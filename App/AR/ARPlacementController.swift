import ARKit
import Combine
import RealityKit
import SpaceCore
import SwiftUI
import UIKit

/// Where an AR session was launched from.
struct ARLaunchContext {
    /// Saved space to relocalise into (nil = fresh session).
    var spaceID: UUID?
    var layoutID: UUID?
    var worldMap: ARWorldMap?
    var roomModel: RoomModel?
    var placements: [Placement] = []
    /// Product to place first in a fresh session.
    var initialProductID: String?
}

/// Owns the ARView and the live AR session: LiDAR scene reconstruction,
/// placement, gestures, measurement overlays and clearance evaluation.
@MainActor
final class ARPlacementController: NSObject, ObservableObject {
    struct ItemInfo: Identifiable, Equatable {
        let id: UUID
        let productID: String
        let name: String
    }

    enum RelocalizationState: Equatable { case notApplicable, relocalizing, relocalized, failed }

    // MARK: Published state

    @Published private(set) var tracking = TrackingStatus.initial
    @Published private(set) var mapping: ARFrame.WorldMappingStatus = .notAvailable
    @Published private(set) var meshTriangleCount = 0
    @Published private(set) var reticleSurface: String?
    @Published private(set) var reticleFound = false
    @Published private(set) var items: [ItemInfo] = []
    @Published var selectedID: UUID? { didSet { if oldValue != selectedID { selectionChanged() } } }
    @Published private(set) var report: ClearanceReport?
    @Published private(set) var assessment: FitAssessment?
    @Published private(set) var driftMM: Double = 0
    @Published var isPlacing = true
    @Published var pendingProduct: ProductSpec? { didSet { rebuildReticle() } }
    @Published private(set) var relocalization: RelocalizationState = .notApplicable
    @Published var toast: String?
    /// Point-to-point measuring mode (for checking LiDAR against a tape).
    @Published var isMeasuring = false { didSet { if !isMeasuring { clearMeasurement() } } }
    @Published private(set) var measurePointCount = 0
    @Published private(set) var measuredDistanceMM: Double?

    // MARK: Dependencies

    let arView: ARView
    let hasLiDAR = DeviceCapabilities.hasLiDAR
    let context: ARLaunchContext
    private let catalog: CatalogStore
    private let settings: SettingsStore
    private let engine = ClearanceEngine()

    // MARK: Internal state

    @MainActor
    private final class PlacedItem {
        let id: UUID
        let product: ProductSpec
        var anchor: ARAnchor
        let anchorEntity: AnchorEntity
        let root: Entity
        var anchorTransformAtPlacement: simd_float4x4

        init(id: UUID, product: ProductSpec, anchor: ARAnchor, anchorEntity: AnchorEntity, root: Entity) {
            self.id = id
            self.product = product
            self.anchor = anchor
            self.anchorEntity = anchorEntity
            self.root = root
            self.anchorTransformAtPlacement = anchor.transform
        }

        var pose: Pose { Pose(transform: root.transformMatrix(relativeTo: nil)) }
        var box: OrientedBox { OrientedBox(pose: pose, dimensions: product.dimensions) }
    }

    private var placed: [UUID: PlacedItem] = [:]
    private var order: [UUID] = []
    /// New anchor id → item id, waiting for ARKit to add the anchor.
    private var pendingReanchors: [UUID: UUID] = [:]
    private var meshCache: [UUID: ObstacleMesh] = [:]
    /// Vertical planes ARKit fitted to LiDAR data (walls).
    private var planeCache: [UUID: ObstacleMesh] = [:]
    private let measureAnchor = AnchorEntity(world: .zero)
    private var measurePoints: [SIMD3<Float>] = []
    private var dirtyMeshes: [UUID: ARMeshAnchor] = [:]
    private var roomObstacles: [ObstacleMesh] = []
    private var pendingRestore: [Placement] = []
    private let reticleAnchor = AnchorEntity(world: .zero)
    private var updateSubscription: Cancellable?
    private var settingsSubscription: AnyCancellable?
    private var timeSinceEvaluation: TimeInterval = 0
    private var frameCounter = 0
    private var isEvaluating = false
    private var dragOffset: SIMD3<Float>?
    private var sawRelocalizing = false
    private var started = false
    private var lastAppliedSettings: (Bool, Bool, Bool, Bool)?

    init(catalog: CatalogStore, settings: SettingsStore, context: ARLaunchContext) {
        self.catalog = catalog
        self.settings = settings
        self.context = context
        self.arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        super.init()
        arView.session.delegate = self
        arView.renderOptions.insert(.disableMotionBlur)
        arView.scene.addAnchor(reticleAnchor)
        arView.scene.addAnchor(measureAnchor)
        roomObstacles = context.roomModel?.obstacles() ?? []
        pendingRestore = context.placements
        if let id = context.initialProductID, let p = catalog.product(id: id) {
            pendingProduct = p
        } else {
            pendingProduct = catalog.defaultProduct
        }
        rebuildReticle()
        if !pendingRestore.isEmpty { isPlacing = false }

        updateSubscription = arView.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            MainActor.assumeIsolated {
                self?.onUpdate(deltaTime: event.deltaTime)
            }
        }
        settingsSubscription = settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.applySettings() }
            }
    }

    // MARK: Session lifecycle

    func start() {
        guard !started else { return }
        started = true
        runSession(reset: false)
        applySettings()
    }

    func pause() {
        arView.session.pause()
        started = false
    }

    private func runSession(reset: Bool) {
        guard ARWorldTrackingConfiguration.isSupported else {
            tracking = TrackingStatus(level: .unavailable, title: "AR not supported", detail: "This device cannot run world tracking.")
            return
        }
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal, .vertical]
        config.environmentTexturing = .automatic
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            config.sceneReconstruction = .meshWithClassification
        } else if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }
        if !reset, let map = context.worldMap {
            config.initialWorldMap = map
            relocalization = .relocalizing
        }
        var options: ARSession.RunOptions = []
        if reset { options = [.resetTracking, .removeExistingAnchors, .resetSceneReconstruction] }
        arView.session.run(config, options: options)
    }

    /// Recalibrate: restart tracking from scratch. Placed items are removed
    /// because their positions are meaningless in a new coordinate system.
    func recalibrate() {
        removeAll()
        meshCache.removeAll()
        planeCache.removeAll()
        dirtyMeshes.removeAll()
        isMeasuring = false
        pendingRestore.removeAll()
        roomObstacles.removeAll()
        relocalization = .notApplicable
        runSession(reset: true)
        isPlacing = true
        toast = "AR session reset. Scan the area again, then place the case."
    }

    private func applySettings() {
        let current = (settings.occlusionEnabled, settings.showMesh, settings.showDimensionGuides, settings.showClearanceGuides)
        if let last = lastAppliedSettings, last == current { return }
        lastAppliedSettings = current
        if hasLiDAR && settings.occlusionEnabled {
            arView.environment.sceneUnderstanding.options.insert(.occlusion)
        } else {
            arView.environment.sceneUnderstanding.options.remove(.occlusion)
        }
        if hasLiDAR && settings.showMesh {
            arView.debugOptions.insert(.showSceneUnderstanding)
        } else {
            arView.debugOptions.remove(.showSceneUnderstanding)
        }
        for item in placed.values { refreshGuides(item) }
    }

    // MARK: Per-frame update

    private func onUpdate(deltaTime: TimeInterval) {
        frameCounter += 1
        MeasurementGuides.orientBillboards(in: arView.scene, cameraPosition: arView.cameraTransform.translation)
        if isPlacing { updateReticle() } else if reticleAnchor.isEnabled { reticleAnchor.isEnabled = false }
        timeSinceEvaluation += deltaTime
        if timeSinceEvaluation >= 0.25 {
            timeSinceEvaluation = 0
            evaluateSelected()
        }
    }

    private var screenCenter: CGPoint { CGPoint(x: arView.bounds.midX, y: arView.bounds.midY) }

    private func raycastHorizontal(_ point: CGPoint) -> ARRaycastResult? {
        if let r = arView.raycast(from: point, allowing: .existingPlaneGeometry, alignment: .horizontal).first { return r }
        return arView.raycast(from: point, allowing: .estimatedPlane, alignment: .horizontal).first
    }

    private func yawFacingCamera(from position: SIMD3<Float>) -> Double {
        let cam = arView.cameraTransform.translation
        let dir = SIMD3<Float>(cam.x - position.x, 0, cam.z - position.z)
        guard simd_length(dir) > 0.01 else { return 0 }
        return Double(atan2(dir.x, dir.z))
    }

    private func updateReticle() {
        guard let hit = raycastHorizontal(screenCenter) else {
            reticleAnchor.isEnabled = false
            if reticleFound { reticleFound = false }
            if reticleSurface != nil { reticleSurface = nil }
            return
        }
        let position = hit.worldTransform.translation
        reticleAnchor.isEnabled = true
        reticleAnchor.transform = Transform(matrix: Pose(position: Vec3(metres: position),
                                                         yaw: yawFacingCamera(from: position)).transform)
        if !reticleFound { reticleFound = true }
        if frameCounter % 8 == 0 {
            let name = surfaceName(for: hit, at: position)
            if name != reticleSurface { reticleSurface = name }
        }
    }

    /// Names the surface under the reticle using plane classification, or the
    /// LiDAR mesh classification just below the point.
    private func surfaceName(for hit: ARRaycastResult, at position: SIMD3<Float>) -> String {
        if let plane = hit.anchor as? ARPlaneAnchor, let name = MeshObstacleExtractor.surfaceName(plane.classification) {
            return name
        }
        let origin = Vec3(metres: position) + Vec3(0, 50, 0)
        if let meshHit = ObstacleRaycaster.cast(Ray(origin: origin, direction: Vec3(0, -1, 0)),
                                                into: Array(meshCache.values), maxDistance: 150),
           meshHit.surfaceClass != .unclassified {
            return meshHit.surfaceClass.displayName
        }
        return "Surface"
    }

    private func rebuildReticle() {
        for child in Array(reticleAnchor.children) { child.removeFromParent() }
        guard let product = pendingProduct else { return }
        let d = product.dimensions.metres
        var footprintMaterial = UnlitMaterial(color: UIColor(red: 0.98, green: 0.72, blue: 0.42, alpha: 1))
        footprintMaterial.blending = .transparent(opacity: .init(floatLiteral: 0.28))
        let footprint = ModelEntity(mesh: .generatePlane(width: d.x, depth: d.z, cornerRadius: 0.004),
                                    materials: [footprintMaterial])
        footprint.position.y = 0.002
        reticleAnchor.addChild(footprint)
        reticleAnchor.addChild(MeasurementGuides.envelopeOutline(
            for: product.dimensions, color: UIColor(red: 0.98, green: 0.72, blue: 0.42, alpha: 0.9)))
        // Arrow-like marker showing which way the front faces.
        let marker = ModelEntity(mesh: .generateBox(width: 0.06, height: 0.004, depth: 0.02),
                                 materials: [UnlitMaterial(color: .white)])
        marker.position = SIMD3<Float>(0, 0.004, d.z / 2 + 0.03)
        reticleAnchor.addChild(marker)
    }

    // MARK: Placement

    func placePending(at point: CGPoint? = nil) {
        guard let product = pendingProduct else { return }
        guard let hit = raycastHorizontal(point ?? screenCenter) else {
            toast = "No surface found. Move the phone slowly over the floor or desk until the footprint appears."
            return
        }
        let position = hit.worldTransform.translation
        let pose = Pose(position: Vec3(metres: position), yaw: yawFacingCamera(from: position))
        addItem(product: product, pose: pose, id: UUID())
        isPlacing = false
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func addItem(product: ProductSpec, pose: Pose, id: UUID) {
        let anchor = ARAnchor(name: "product:\(product.id)", transform: pose.transform)
        arView.session.add(anchor: anchor)
        let anchorEntity = AnchorEntity(anchor: anchor)
        let root = Entity()
        root.name = "item:\(id.uuidString)"
        let asset = product.appearance.usdzAsset.flatMap { catalog.assetURL(named: $0) }
        root.addChild(ProductEntityFactory.makeModel(for: product, assetURL: asset))
        root.components.set(ProductEntityFactory.envelopeCollision(for: product))
        anchorEntity.addChild(root)
        arView.scene.addAnchor(anchorEntity)

        let item = PlacedItem(id: id, product: product, anchor: anchor, anchorEntity: anchorEntity, root: root)
        placed[id] = item
        order.append(id)
        refreshGuides(item)
        refreshItems()
        selectedID = id
    }

    private func refreshItems() {
        items = order.compactMap { id in
            placed[id].map { ItemInfo(id: id, productID: $0.product.id, name: $0.product.shortName) }
        }
    }

    private func refreshGuides(_ item: PlacedItem) {
        for name in [MeasurementGuides.dimensionGuidesName, MeasurementGuides.envelopeName] {
            item.root.children.first { $0.name == name }?.removeFromParent()
        }
        let selected = item.id == selectedID
        let outlineColor = selected ? UIColor(red: 0.98, green: 0.72, blue: 0.42, alpha: 1) : UIColor(white: 1, alpha: 0.5)
        item.root.addChild(MeasurementGuides.envelopeOutline(for: item.product.dimensions, color: outlineColor))
        if settings.showDimensionGuides && selected {
            item.root.addChild(MeasurementGuides.dimensionGuides(for: item.product.dimensions))
        }
        if !(settings.showClearanceGuides && selected) {
            item.root.children.first { $0.name == MeasurementGuides.clearanceGuidesName }?.removeFromParent()
        }
    }

    private func selectionChanged() {
        report = nil
        assessment = nil
        driftMM = 0
        for item in placed.values { refreshGuides(item) }
        timeSinceEvaluation = 1 // evaluate on next frame
    }

    func removeSelected() {
        guard let id = selectedID, let item = placed[id] else { return }
        arView.session.remove(anchor: item.anchor)
        item.anchorEntity.removeFromParent()
        placed[id] = nil
        order.removeAll { $0 == id }
        refreshItems()
        selectedID = order.last
        if order.isEmpty { isPlacing = true }
    }

    /// Removes every placed item and returns to placement mode.
    func removeAll() {
        for item in placed.values {
            arView.session.remove(anchor: item.anchor)
            item.anchorEntity.removeFromParent()
        }
        placed.removeAll()
        order.removeAll()
        pendingReanchors.removeAll()
        refreshItems()
        selectedID = nil
        report = nil
        assessment = nil
        isPlacing = true
    }

    /// Reset placement: put the selected product back under the reticle.
    func resetPlacement() {
        if let id = selectedID, let item = placed[id] {
            pendingProduct = item.product
            removeSelected()
        }
        isPlacing = true
    }

    func startAdding(_ product: ProductSpec) {
        pendingProduct = product
        isPlacing = true
    }

    // MARK: Moving & rotating

    private func setWorldPose(_ item: PlacedItem, _ pose: Pose) {
        item.root.setTransformMatrix(pose.normalized.transform, relativeTo: nil)
    }

    /// After a move, create a fresh ARAnchor at the new pose so ARKit keeps the
    /// item locked to the real world as its map is refined (drift correction).
    private func reanchor(_ item: PlacedItem) {
        let anchor = ARAnchor(name: item.anchor.name ?? "product", transform: item.pose.transform)
        pendingReanchors[anchor.identifier] = item.id
        arView.session.add(anchor: anchor)
    }

    private func completeReanchor(itemID: UUID, newAnchor: ARAnchor) {
        guard let item = placed[itemID] else { return }
        let world = item.root.transformMatrix(relativeTo: nil)
        arView.session.remove(anchor: item.anchor)
        item.anchor = newAnchor
        item.anchorTransformAtPlacement = newAnchor.transform
        item.anchorEntity.reanchor(.anchor(identifier: newAnchor.identifier), preservingWorldTransform: false)
        item.anchorEntity.setTransformMatrix(newAnchor.transform, relativeTo: nil)
        item.root.setTransformMatrix(world, relativeTo: nil)
        if itemID == selectedID { driftMM = 0 }
    }

    func rotateSelected(byDegrees degrees: Double) {
        guard let id = selectedID, let item = placed[id] else { return }
        var pose = item.pose
        pose.yaw += degrees * .pi / 180
        setWorldPose(item, pose)
        reanchor(item)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// Rotates the selected item so its rear faces the nearest detected wall,
    /// and moves it so the rear clearance equals the configured requirement.
    func alignSelectedToWall() {
        guard let id = selectedID, let item = placed[id], let frame = arView.session.currentFrame else { return }
        let p = item.pose.position.metres
        var best: (distance: Float, normal: SIMD3<Float>)?
        for case let plane as ARPlaneAnchor in frame.anchors where plane.alignment == .vertical {
            var n = SIMD3<Float>(plane.transform.columns.1.x, 0, plane.transform.columns.1.z)
            guard simd_length(n) > 0.5 else { continue }
            n = simd_normalize(n)
            let center = (plane.transform * SIMD4<Float>(plane.center, 1))
            let c = SIMD3<Float>(center.x, center.y, center.z)
            var d = simd_dot(p - c, n)
            if d < 0 { n = -n; d = -d }
            // Ignore planes whose extent is far to the side of the item.
            let lateral = simd_length((p - c) - n * simd_dot(p - c, n))
            let halfExtent = max(plane.planeExtent.width, plane.planeExtent.height) / 2 + 0.5
            guard lateral <= halfExtent, d < 2.0 else { continue }
            if best == nil || d < best!.distance { best = (d, n) }
        }
        guard let wall = best else {
            toast = "No wall detected nearby. Scan the wall behind the case first."
            return
        }
        let depth = Float(item.product.dimensions.depth / 1000)
        let rearGap = wall.distance - depth / 2
        let wanted = Float(settings.requirements.rear / 1000)
        var newPosition = p - wall.normal * (rearGap - wanted)
        newPosition.y = p.y
        let pose = Pose(position: Vec3(metres: newPosition), yaw: Double(atan2(wall.normal.x, wall.normal.z)))
        setWorldPose(item, pose)
        reanchor(item)
        toast = "Rear aligned to wall with \(LengthFormat.mm(settings.requirements.rear)) gap (wall position from plane detection, check the measured value)."
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: Gestures

    func installGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        let rotate = UIRotationGestureRecognizer(target: self, action: #selector(handleRotation(_:)))
        pan.delegate = self
        rotate.delegate = self
        // Deliberately no pinch recogniser: products always stay at 1:1 scale.
        [tap, pan, rotate].forEach { arView.addGestureRecognizer($0) }
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        let point = g.location(in: arView)
        if isMeasuring {
            addMeasurePoint(at: point)
            return
        }
        if let id = itemID(at: point) {
            selectedID = id
            isPlacing = false
            return
        }
        if isPlacing { placePending(at: point) }
    }

    private func itemID(at point: CGPoint) -> UUID? {
        var entity = arView.entity(at: point)
        while let e = entity {
            if e.name.hasPrefix("item:"), let id = UUID(uuidString: String(e.name.dropFirst(5))) { return id }
            entity = e.parent
        }
        return nil
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard !isPlacing, let id = selectedID, placed[id] != nil else { return }
        let point = g.location(in: arView)
        switch g.state {
        case .began:
            if let touched = itemID(at: point), touched != id { selectedID = touched }
            guard let target = placed[selectedID ?? id], let hit = raycastHorizontal(point) else { return }
            dragOffset = target.pose.position.metres - hit.worldTransform.translation
            dragOffset?.y = 0
        case .changed:
            guard let offset = dragOffset, let hit = raycastHorizontal(point),
                  let target = placed[selectedID ?? id] else { return }
            var p = hit.worldTransform.translation + offset
            // Height follows the surface under the finger (floor ↔ desk).
            p.y = hit.worldTransform.translation.y
            var pose = target.pose
            pose.position = Vec3(metres: p)
            setWorldPose(target, pose)
        case .ended, .cancelled, .failed:
            dragOffset = nil
            if let target = placed[selectedID ?? id] { reanchor(target) }
        default:
            break
        }
    }

    @objc private func handleRotation(_ g: UIRotationGestureRecognizer) {
        guard let id = selectedID, let item = placed[id] else { return }
        switch g.state {
        case .changed:
            var pose = item.pose
            pose.yaw -= Double(g.rotation)
            g.rotation = 0
            setWorldPose(item, pose)
        case .ended, .cancelled:
            reanchor(item)
        default:
            break
        }
    }

    // MARK: Measure tool

    /// World point on the LiDAR geometry under a screen point: the same mesh
    /// and planes the clearance engine measures against, so comparing this
    /// with a tape measure validates the clearance values directly.
    private func surfacePoint(at point: CGPoint) -> SIMD3<Float>? {
        if let ray = arView.ray(through: point) {
            let r = Ray(origin: Vec3(metres: ray.origin),
                        direction: Vec3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z)))
            let engine = ClearanceEngine()
            if let hit = engine.castPreferringPlanes(r, others: Array(meshCache.values), planes: Array(planeCache.values)) {
                return hit.point.metres
            }
        }
        return arView.raycast(from: point, allowing: .estimatedPlane, alignment: .any).first?.worldTransform.translation
    }

    private func addMeasurePoint(at point: CGPoint) {
        processDirtyMeshes()
        guard let p = surfacePoint(at: point) else {
            toast = "No surface there yet. Scan it first."
            return
        }
        if measurePoints.count >= 2 { measurePoints.removeAll() }
        measurePoints.append(p)
        measurePointCount = measurePoints.count
        rebuildMeasurement()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func clearMeasurement() {
        measurePoints.removeAll()
        measurePointCount = 0
        measuredDistanceMM = nil
        rebuildMeasurement()
    }

    private func rebuildMeasurement() {
        for child in Array(measureAnchor.children) { child.removeFromParent() }
        let color = UIColor(red: 0.98, green: 0.72, blue: 0.42, alpha: 1)
        for p in measurePoints {
            let dot = ModelEntity(mesh: .generateSphere(radius: 0.006), materials: [UnlitMaterial(color: color)])
            dot.position = p
            measureAnchor.addChild(dot)
        }
        guard measurePoints.count == 2 else {
            measuredDistanceMM = nil
            return
        }
        let a = measurePoints[0], b = measurePoints[1]
        let mm = Double(simd_distance(a, b)) * 1000
        measuredDistanceMM = mm
        measureAnchor.addChild(MeasurementGuides.line(from: a, to: b, thickness: 0.003, color: color))
        measureAnchor.addChild(MeasurementGuides.label(LengthFormat.mm(mm), at: (a + b) / 2 + SIMD3<Float>(0, 0.03, 0),
                                                       color: .white))
    }

    // MARK: Clearance evaluation

    private func obstacles(excluding itemID: UUID) -> [ObstacleMesh] {
        var result = Array(meshCache.values) + Array(planeCache.values) + roomObstacles
        for other in placed.values where other.id != itemID {
            result.append(.box(other.box, id: other.id.uuidString, source: .virtualItem(other.id),
                               surfaceClass: .virtualItem, label: other.product.shortName))
        }
        return result
    }

    private func processDirtyMeshes() {
        guard !dirtyMeshes.isEmpty else { return }
        for (id, anchor) in dirtyMeshes {
            meshCache[id] = MeshObstacleExtractor.obstacle(from: anchor)
        }
        dirtyMeshes.removeAll()
        meshTriangleCount = meshCache.values.reduce(0) { $0 + $1.triangles.count }
    }

    var canMeasure: Bool { hasLiDAR || !roomObstacles.isEmpty }

    private func evaluateSelected() {
        processDirtyMeshes()
        guard !isEvaluating, canMeasure, let id = selectedID, let item = placed[id] else { return }
        isEvaluating = true
        let box = item.box
        let obstacles = obstacles(excluding: id)
        let reliable = tracking.isReliable
        let engine = engine
        let requirements = settings.requirements
        Task.detached(priority: .userInitiated) { [weak self] in
            let report = engine.evaluate(box: box, obstacles: obstacles, trackingReliable: reliable)
            let assessment = FitEvaluator.assess(report, requirements: requirements)
            await MainActor.run {
                guard let self else { return }
                self.isEvaluating = false
                guard self.selectedID == id, let item = self.placed[id] else { return }
                self.report = report
                self.assessment = assessment
                self.updateClearanceGuides(item, report: report)
            }
        }
    }

    private func updateClearanceGuides(_ item: PlacedItem, report: ClearanceReport) {
        item.root.children.first { $0.name == MeasurementGuides.clearanceGuidesName }?.removeFromParent()
        guard settings.showClearanceGuides, item.id == selectedID, dragOffset == nil else { return }
        item.root.addChild(MeasurementGuides.clearanceGuides(report: report, dimensions: item.product.dimensions))
    }

    /// Synchronous evaluation of any item (used when saving).
    private func snapshot(for item: PlacedItem) -> ClearanceSnapshot? {
        guard canMeasure else { return nil }
        let report = engine.evaluate(box: item.box, obstacles: obstacles(excluding: item.id), trackingReliable: tracking.isReliable)
        return ClearanceSnapshot(report: report, assessment: FitEvaluator.assess(report, requirements: settings.requirements))
    }

    // MARK: Saving

    func currentPlacements() -> [Placement] {
        order.compactMap { id in
            guard let item = placed[id] else { return nil }
            return Placement(id: id, productID: item.product.id, pose: item.pose.normalized,
                             label: item.product.shortName, snapshot: snapshot(for: item))
        }
    }

    func captureWorldMap() async throws -> ARWorldMap {
        try await withCheckedThrowingContinuation { continuation in
            arView.session.getCurrentWorldMap { map, error in
                if let map {
                    continuation.resume(returning: map)
                } else {
                    continuation.resume(throwing: error ?? CocoaError(.featureUnsupported))
                }
            }
        }
    }

    // MARK: Restore

    private func restorePendingPlacements() {
        guard !pendingRestore.isEmpty else { return }
        for p in pendingRestore {
            guard let product = catalog.product(id: p.productID) else { continue }
            addItem(product: product, pose: p.pose, id: p.id)
        }
        pendingRestore.removeAll()
        isPlacing = false
        toast = "Saved placements restored. Check they line up with the room before trusting measurements."
    }

    fileprivate func updatePlane(_ plane: ARPlaneAnchor) {
        // Only vertical planes: horizontal surfaces are handled by the mesh
        // and placement raycasts.
        guard hasLiDAR, plane.alignment == .vertical else { return }
        switch plane.classification {
        case .wall, .door, .window, .none: planeCache[plane.identifier] = MeshObstacleExtractor.obstacle(from: plane)
        default: planeCache[plane.identifier] = nil
        }
    }

    fileprivate func handleFrame(tracking state: ARCamera.TrackingState, mapping status: ARFrame.WorldMappingStatus) {
        let newTracking = TrackingStatus(state)
        if newTracking != tracking { tracking = newTracking }
        if status != mapping { mapping = status }

        if case .limited(.relocalizing) = state { sawRelocalizing = true }
        if case .normal = state {
            if context.worldMap != nil, relocalization == .relocalizing {
                relocalization = .relocalized
                restorePendingPlacements()
            } else if context.worldMap == nil, !pendingRestore.isEmpty {
                restorePendingPlacements()
            }
        }
    }
}

// MARK: - ARSessionDelegate

extension ARPlacementController: ARSessionDelegate {
    // ARKit calls these on the main queue (the session's default delegate queue).

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let state = frame.camera.trackingState
        let mapping = frame.worldMappingStatus
        MainActor.assumeIsolated {
            handleFrame(tracking: state, mapping: mapping)
        }
    }

    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        MainActor.assumeIsolated {
            for anchor in anchors {
                if let mesh = anchor as? ARMeshAnchor {
                    dirtyMeshes[mesh.identifier] = mesh
                } else if let plane = anchor as? ARPlaneAnchor {
                    updatePlane(plane)
                } else if let itemID = pendingReanchors.removeValue(forKey: anchor.identifier) {
                    completeReanchor(itemID: itemID, newAnchor: anchor)
                }
            }
        }
    }

    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        MainActor.assumeIsolated {
            for anchor in anchors {
                if let mesh = anchor as? ARMeshAnchor {
                    dirtyMeshes[mesh.identifier] = mesh
                } else if let plane = anchor as? ARPlaneAnchor {
                    updatePlane(plane)
                } else if let id = selectedID, let item = placed[id], item.anchor.identifier == anchor.identifier {
                    // ARKit moved our anchor while refining its map: report the
                    // correction so the user knows tracking drift was corrected.
                    let moved = simd_distance(anchor.transform.translation, item.anchorTransformAtPlacement.translation)
                    driftMM = Double(moved) * 1000
                }
            }
        }
    }

    nonisolated func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        MainActor.assumeIsolated {
            for anchor in anchors {
                meshCache[anchor.identifier] = nil
                dirtyMeshes[anchor.identifier] = nil
                planeCache[anchor.identifier] = nil
            }
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let message = error.localizedDescription
        MainActor.assumeIsolated {
            if context.worldMap != nil, relocalization == .relocalizing { relocalization = .failed }
            toast = "AR session error: \(message). Try Recalibrate."
        }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated {
            toast = "AR interrupted. Measurements paused."
        }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        MainActor.assumeIsolated {
            toast = "AR resumed. Point at the same area so tracking can relocalise."
        }
    }

    nonisolated func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }
}

// MARK: - Gesture delegate

extension ARPlacementController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Allow dragging and twisting at the same time.
        true
    }
}
