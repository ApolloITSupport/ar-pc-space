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
    /// The space this session shares coordinates with, so it is safe to save
    /// into: set once relocalised or first saved, cleared by Recalibrate.
    @Published var savedSpaceID: UUID?
    /// Point-to-point measuring mode (for checking LiDAR against a tape).
    @Published var isMeasuring = false { didSet { if !isMeasuring { clearMeasurement() } } }
    @Published private(set) var measurePointCount = 0
    @Published private(set) var measuredDistanceMM: Double?
    /// A point is being captured (depth sampled over a few frames).
    @Published private(set) var isCapturingPoint = false
    /// Tape-measure comparisons the user entered.
    @Published private(set) var accuracyLog: [AccuracyEntry] = []
    struct AccuracyEntry: Identifiable {
        let id = UUID()
        let appMM: Double
        let tapeMM: Double
        let cameraDistanceMM: Double
        let sources: String
        let tracking: String
        var errorMM: Double { appMM - tapeMM }
    }
    /// Live distance from the first point to the surface under the crosshair.
    @Published private(set) var liveMeasureMM: Double?
    /// What the current gesture is doing, for on-screen hints.
    enum Interaction { case moving, rotating }
    @Published private(set) var interaction: Interaction?
    /// Describes the active snap ("Square to wall · Rear 100 mm").
    @Published private(set) var snapStatus: String?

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
    /// Large horizontal planes (desk, floor, shelf).
    private var surfaceCache: [UUID: ObstacleMesh] = [:]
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
    private var dragMode: DragMode?
    private var twistYaw: Double = 0
    private var twistPosition = Vec3.zero
    private var isTwisting = false
    private var reanchorTask: Task<Void, Never>?
    private let snapper = PlacementSnapper()
    private var measurePreview: SIMD3<Float>?
    private var measureSources: [String] = []
    private var pointCapture: PointCapture?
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
        // Per-frame LiDAR depth: used by the Measure tool, which is more
        // precise than the fused mesh at edges and on small objects.
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            config.frameSemantics.insert(.smoothedSceneDepth)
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
        surfaceCache.removeAll()
        dirtyMeshes.removeAll()
        isMeasuring = false
        pendingRestore.removeAll()
        roomObstacles.removeAll()
        relocalization = .notApplicable
        savedSpaceID = nil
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
        if pointCapture != nil { continuePointCapture() }
        if isMeasuring, pointCapture == nil, measurePoints.count == 1, frameCounter % 3 == 0 { updateMeasurePreview() }
        // Live values while dragging; slower when idle.
        if timeSinceEvaluation >= (interaction != nil ? 0.15 : 0.25) {
            timeSinceEvaluation = 0
            evaluateSelected()
        }
    }

    private var screenCenter: CGPoint { CGPoint(x: arView.bounds.midX, y: arView.bounds.midY) }

    private func raycastHorizontal(_ point: CGPoint) -> ARRaycastResult? {
        let hits = arView.raycast(from: point, allowing: .existingPlaneGeometry, alignment: .horizontal)
        if let r = supportHit(hits) { return r }
        // An estimated plane may be the top of an item, so only use one when
        // items count as part of the scene (or there is no LiDAR).
        if hasLiDAR && settings.assumeCleared { return nil }
        return arView.raycast(from: point, allowing: .estimatedPlane, alignment: .horizontal).first
    }

    /// First hit on a plane big enough to stand the case on: skips the tops of
    /// boxes, books and similar items, so the desk under them is found.
    private func supportHit(_ hits: [ARRaycastResult]) -> ARRaycastResult? {
        guard settings.assumeCleared else { return hits.first }
        return hits.first { ($0.anchor as? ARPlaneAnchor).map(Self.isSupportSurface) ?? false }
    }

    /// shortcut: size alone separates desks from item tops, so a printer lid
    /// or monitor riser over 0.15 m² counts; revisit if that comes up.
    private static func isSupportSurface(_ plane: ARPlaneAnchor) -> Bool {
        plane.planeExtent.width * plane.planeExtent.height >= 0.15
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
        var position = hit.worldTransform.translation
        position.y = refinedSurfaceHeight(at: position, hit: hit)
        var pose = Pose(position: Vec3(metres: position), yaw: yawFacingCamera(from: position))
        if settings.snappingEnabled {
            let walls = snapWalls(baseY: position.y, height: Float(product.dimensions.height / 1000))
            pose = snapper.snapYaw(pose, dimensions: product.dimensions, walls: walls).pose
        }
        addItem(product: product, pose: pose, id: UUID())
        isPlacing = false
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// Height of the supporting surface. An estimated-plane hit can be a few
    /// centimetres off; a detected horizontal plane under the same point is
    /// fitted to far more LiDAR data, so use its height when there is one.
    private func refinedSurfaceHeight(at p: SIMD3<Float>, hit: ARRaycastResult) -> Float {
        if hit.anchor is ARPlaneAnchor { return p.y }
        guard let frame = arView.session.currentFrame else { return p.y }
        var best: Float?
        for case let plane as ARPlaneAnchor in frame.anchors where plane.alignment == .horizontal {
            let local = simd_inverse(plane.transform) * SIMD4<Float>(p, 1)
            let ext = plane.planeExtent
            let c = plane.center
            guard abs(local.x - c.x) <= ext.width / 2, abs(local.z - c.z) <= ext.height / 2 else { continue }
            let y = plane.transform.columns.3.y
            guard abs(y - p.y) < 0.08 else { continue }
            if best == nil || abs(y - p.y) < abs(best! - p.y) { best = y }
        }
        return best ?? p.y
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
        for name in [MeasurementGuides.dimensionGuidesName, MeasurementGuides.envelopeName, MeasurementGuides.rotationRingName] {
            item.root.children.first { $0.name == name }?.removeFromParent()
        }
        let selected = item.id == selectedID
        if selected {
            item.root.addChild(MeasurementGuides.rotationRing(for: item.product.dimensions,
                                                              active: interaction == .rotating))
        }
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
        scheduleReanchor(item)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// Rotates the selected item so its rear faces the nearest detected wall,
    /// and moves it so the rear clearance equals the configured requirement.
    func alignSelectedToWall() {
        guard let id = selectedID, let item = placed[id] else { return }
        let p = item.pose.position.metres
        var best: (distance: Float, normal: SIMD3<Float>)?
        for wall in snapWalls(baseY: p.y, height: Float(item.product.dimensions.height / 1000)) {
            var n = wall.normal.direction
            let offset = p - wall.point.metres
            var d = simd_dot(offset, n)
            if d < 0 { n = -n; d = -d }
            // Ignore walls that end far to the side of the item.
            let beside = offset - n * d
            guard simd_length(SIMD2(beside.x, beside.z)) <= Float(wall.halfLength / 1000) + 0.5, d < 2.0 else { continue }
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

    /// What a one-finger drag is doing.
    private enum DragMode {
        /// Moving on the horizontal plane through the touched point, keeping
        /// the finger's offset from the footprint centre.
        case move(offset: SIMD3<Float>, planeY: Float)
        /// Turning: the finger's screen angle around the item's on-screen
        /// centre drives the yaw. Screen space stays stable even when a desk
        /// is seen almost edge-on, where floor-plane angles jump wildly.
        case rotate(lastScreenAngle: CGFloat, yaw: Double)
    }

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

    /// Where the camera ray through a screen point meets the horizontal plane
    /// at height `y`. Nil when the ray is nearly parallel to the plane (a
    /// desk seen edge-on) or the point is unreasonably far away: those are
    /// the cases that used to fling the item off screen.
    private func pointOnHorizontalPlane(_ screen: CGPoint, y: Float) -> SIMD3<Float>? {
        guard let ray = arView.ray(through: screen), abs(ray.direction.y) > 0.08 else { return nil }
        let t = (y - ray.origin.y) / ray.direction.y
        guard t > 0, t < 5 else { return nil }
        return ray.origin + ray.direction * t
    }

    /// Screen angle of a touch around the item's projected centre.
    private func screenAngle(_ point: CGPoint, around item: PlacedItem) -> CGFloat? {
        let c = item.box.center.metres
        guard let centre = arView.project(c) else { return nil }
        let dx = point.x - centre.x, dy = point.y - centre.y
        guard dx * dx + dy * dy > 400 else { return nil } // 20 pt dead zone
        return atan2(dy, dx)
    }

    /// Whether a floor point lies on the item's footprint, with a margin so a
    /// slightly missed touch still grabs it.
    private func footprintContains(_ item: PlacedItem, _ p: SIMD3<Float>, margin: Double) -> Bool {
        let local = item.pose.toLocal(Vec3(metres: p))
        let d = item.product.dimensions
        return abs(local.x) <= d.width / 2 + margin && abs(local.z) <= d.depth / 2 + margin
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard !isPlacing, !isMeasuring, !isTwisting, let id = selectedID, placed[id] != nil else { return }
        let point = g.location(in: arView)
        switch g.state {
        case .began:
            if let touched = itemID(at: point), touched != id { selectedID = touched }
            guard let item = placed[selectedID ?? id] else { return }
            let base = item.pose.position.metres
            let onModel = itemID(at: point) == item.id
            // The touched height, not the base: a ray through the top of the
            // case may only reach the desk far behind it, or never.
            let planeY = onModel ? (arView.hitTest(point).first?.position.y ?? base.y) : base.y
            let floor = pointOnHorizontalPlane(point, y: planeY)
            // Touching the case (or right at its base) moves it; touching
            // anywhere else, including the ring, turns it.
            if onModel || floor.map({ footprintContains(item, $0, margin: 30) }) == true {
                guard let floor else { return } // seen exactly edge-on
                dragMode = .move(offset: base - floor, planeY: planeY)
                interaction = .moving
            } else if let angle = screenAngle(point, around: item) {
                dragMode = .rotate(lastScreenAngle: angle, yaw: item.pose.yaw)
                interaction = .rotating
            } else {
                return
            }
            refreshGuides(item)
        case .changed:
            guard let mode = dragMode, let item = placed[selectedID ?? id] else { return }
            switch mode {
            case .move(let offset, let planeY):
                // Height stays on the surface the item stands on while
                // dragging: following whatever is under the finger dropped
                // the case off the desk whenever the finger passed its edge.
                guard let floor = pointOnHorizontalPlane(point, y: planeY) else { return }
                var pose = item.pose
                let target = floor + offset
                // Ignore single-frame jumps (tracking hiccups).
                guard simd_distance(target, pose.position.metres) < 0.5 else { return }
                pose.position = Vec3(metres: target)
                applySnapped(pose, to: item, moving: true)
            case .rotate(let last, var yaw):
                guard let angle = screenAngle(point, around: item) else { return }
                var delta = angle - last
                if delta > .pi { delta -= 2 * .pi }
                if delta < -.pi { delta += 2 * .pi }
                // Clockwise on screen is clockwise seen from above (negative yaw).
                yaw -= Double(delta)
                dragMode = .rotate(lastScreenAngle: angle, yaw: yaw)
                var pose = item.pose
                pose.yaw = yaw
                applySnapped(pose, to: item, moving: false)
            }
        case .ended, .cancelled, .failed:
            let wasMoving: Bool
            if case .move = dragMode { wasMoving = true } else { wasMoving = false }
            dragMode = nil
            interaction = nil
            clearSnapStatusSoon()
            if let item = placed[selectedID ?? id] {
                if wasMoving { settleOnSurface(item) }
                reanchor(item)
                refreshGuides(item)
            }
            timeSinceEvaluation = 1
        default:
            break
        }
    }

    @objc private func handleRotation(_ g: UIRotationGestureRecognizer) {
        guard !isMeasuring, let id = selectedID, let item = placed[id] else { return }
        switch g.state {
        case .began:
            // A twist takes over from any one-finger drag that started with
            // the first finger, so the case never moves while twisting.
            isTwisting = true
            dragMode = nil
            twistYaw = item.pose.yaw
            twistPosition = item.pose.position
            interaction = .rotating
            refreshGuides(item)
        case .changed:
            twistYaw -= Double(g.rotation)
            g.rotation = 0
            var pose = item.pose
            pose.position = twistPosition
            pose.yaw = twistYaw
            applySnapped(pose, to: item, moving: false)
        case .ended, .cancelled, .failed:
            isTwisting = false
            interaction = nil
            clearSnapStatusSoon()
            reanchor(item)
            refreshGuides(item)
            timeSinceEvaluation = 1
        default:
            break
        }
    }

    /// After a move, put the item on the surface under its centre: so it
    /// drops onto the floor when dragged off a desk, or sits on the desk when
    /// it sank a little. Uses the LiDAR mesh as well as planes, because desk
    /// planes are often only partly detected.
    private func settleOnSurface(_ item: PlacedItem) {
        processDirtyMeshes()
        let base = item.pose.position
        let origin = base + Vec3(0, 100, 0)
        let down = Ray(origin: origin, direction: Vec3(0, -1, 0))
        var candidates: [Double] = []
        if let hit = ObstacleRaycaster.cast(down, into: Array(meshCache.values), maxDistance: 2500) {
            // Mesh above the base may be an item, which must not lift the case.
            candidates.append(settings.assumeCleared ? min(hit.point.y, base.y) : hit.point.y)
        }
        let query = ARRaycastQuery(origin: origin.metres, direction: SIMD3<Float>(0, -1, 0),
                                   allowing: .existingPlaneGeometry, alignment: .horizontal)
        if let hit = supportHit(arView.session.raycast(query)) {
            candidates.append(Double(hit.worldTransform.translation.y) * 1000)
        }
        // The highest surface under the centre is what it stands on.
        guard let surface = candidates.max(), abs(surface - base.y) > 40 else { return }
        var pose = item.pose
        pose.position.y = surface
        setWorldPose(item, pose)
        toast = surface < base.y ? "Moved down onto the surface below." : "Lifted onto the surface."
    }

    // MARK: Snapping

    /// Walls ARKit has fitted to the LiDAR data, as snapping targets. Only
    /// planes that overlap the product's height range count, so a wall
    /// cabinet above a desk does not grab a case standing below it.
    private func snapWalls(baseY: Float, height: Float) -> [SnapWall] {
        guard let frame = arView.session.currentFrame else { return [] }
        var walls: [SnapWall] = []
        for case let plane as ARPlaneAnchor in frame.anchors where plane.alignment == .vertical {
            switch plane.classification {
            case .wall, .door, .window, .none: break
            default: continue
            }
            var normal = SIMD3<Float>(plane.transform.columns.1.x, 0, plane.transform.columns.1.z)
            guard simd_length(normal) > 0.5 else { continue }
            normal = simd_normalize(normal)
            let tangent = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), normal))
            let world = plane.geometry.vertices.map { v -> SIMD3<Float> in
                let w = plane.transform * SIMD4<Float>(v, 1)
                return SIMD3<Float>(w.x, w.y, w.z)
            }
            guard let first = world.first else { continue }
            var minY = first.y, maxY = first.y, minT = Float.infinity, maxT = -Float.infinity
            for w in world {
                minY = min(minY, w.y); maxY = max(maxY, w.y)
                let t = simd_dot(w - first, tangent)
                minT = min(minT, t); maxT = max(maxT, t)
            }
            guard maxT - minT >= 0.25, maxY - minY >= 0.25,
                  minY < baseY + height, maxY > baseY + 0.05 else { continue }
            // A short unclassified plane is probably a monitor or box.
            if settings.assumeCleared, case .none = plane.classification,
               maxY < baseY + height + Float(engine.configuration.fixedHeightAboveTop / 1000) { continue }
            let mid = first + tangent * ((minT + maxT) / 2)
            walls.append(SnapWall(id: plane.identifier.uuidString,
                                  point: Vec3(metres: SIMD3<Float>(mid.x, (minY + maxY) / 2, mid.z)),
                                  normal: Vec3(Double(normal.x), 0, Double(normal.z)),
                                  halfLength: Double(maxT - minT) * 500))
        }
        return walls
    }

    /// Applies a pose from a gesture, snapped to nearby walls when enabled.
    private func applySnapped(_ raw: Pose, to item: PlacedItem, moving: Bool) {
        guard settings.snappingEnabled else {
            setWorldPose(item, raw)
            snapStatus = nil
            return
        }
        let d = item.product.dimensions
        let walls = snapWalls(baseY: raw.position.metres.y, height: Float(d.height / 1000))
        let pose: Pose
        var status: String?
        if moving {
            let result = snapper.snap(raw, dimensions: d, walls: walls, requirements: settings.requirements)
            pose = result.pose
            var parts: [String] = []
            if result.yawSnapped { parts.append("Square to wall") }
            for f in result.faces {
                parts.append("\(f.face.displayName) \(f.gap == 0 ? "flush" : LengthFormat.mm(f.gap))")
            }
            status = parts.isEmpty ? nil : parts.joined(separator: " · ")
        } else {
            let (snapped, did) = snapper.snapYaw(raw, dimensions: d, walls: walls)
            pose = snapped
            status = did ? "Square to wall" : nil
        }
        setWorldPose(item, pose)
        if status != snapStatus {
            if status != nil { UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.7) }
            snapStatus = status
        }
    }

    private func clearSnapStatusSoon() {
        let status = snapStatus
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard let self, self.interaction == nil, self.snapStatus == status else { return }
            self.snapStatus = nil
        }
    }

    // MARK: Fine adjustment

    /// Moves the selected item along its own axes (+x = towards its right
    /// side, +z = towards its front), in millimetres.
    func nudgeSelected(rightMM: Double, frontMM: Double) {
        guard let id = selectedID, let item = placed[id] else { return }
        var pose = item.pose
        pose.position = pose.toWorld(Vec3(rightMM, 0, frontMM))
        setWorldPose(item, pose)
        scheduleReanchor(item)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// Re-anchor once the user stops tapping, instead of once per tap.
    private func scheduleReanchor(_ item: PlacedItem) {
        reanchorTask?.cancel()
        let id = item.id
        reanchorTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, let item = self.placed[id] else { return }
            self.reanchor(item)
        }
        timeSinceEvaluation = 1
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

    /// Adds a point at the crosshair in the middle of the screen: steadier
    /// and more precise than tapping with a finger.
    func addMeasurePointAtCrosshair() { addMeasurePoint(at: screenCenter) }

    private func updateMeasurePreview() {
        guard measurePoints.count == 1, let first = measurePoints.first,
              let p = surfacePoint(at: screenCenter) else {
            if measurePreview != nil { measurePreview = nil; liveMeasureMM = nil; rebuildMeasurement() }
            return
        }
        if let old = measurePreview, simd_distance(old, p) < 0.0005 { return }
        measurePreview = p
        liveMeasureMM = Double(simd_distance(first, p)) * 1000
        rebuildMeasurement()
    }

    /// Starts capturing a point: LiDAR depth under the screen point is
    /// sampled over the next frames and combined, which averages out the
    /// sensor's per-frame noise.
    private func addMeasurePoint(at point: CGPoint) {
        guard pointCapture == nil else { return }
        processDirtyMeshes()
        pointCapture = PointCapture(screen: point)
        isCapturingPoint = true
    }

    private struct PointCapture {
        let screen: CGPoint
        var samples: [SIMD3<Float>] = []
        var frames = 0
    }

    /// Called every frame while a point is being captured.
    private func continuePointCapture() {
        guard var capture = pointCapture else { return }
        capture.frames += 1
        if let frame = arView.session.currentFrame, let p = depthPoint(at: capture.screen, frame: frame) {
            capture.samples.append(p)
        }
        pointCapture = capture
        guard capture.samples.count >= 12 || capture.frames >= 30 else { return }
        pointCapture = nil
        isCapturingPoint = false

        var result: SIMD3<Float>?
        var source = "mesh"
        if capture.samples.count >= 4 {
            // Per-axis median: robust to a stray frame.
            func median(_ v: [Float]) -> Float { let s = v.sorted(); return s[s.count / 2] }
            let depth = SIMD3<Float>(median(capture.samples.map(\.x)), median(capture.samples.map(\.y)),
                                     median(capture.samples.map(\.z)))
            result = depth
            source = "LiDAR depth"
            // A detected plane at the same spot is fitted to far more data:
            // prefer it when it agrees with the depth reading.
            if let ray = arView.ray(through: capture.screen),
               let planeHit = ObstacleRaycaster.cast(
                   Ray(origin: Vec3(metres: ray.origin),
                       direction: Vec3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z))),
                   into: Array(planeCache.values), maxDistance: 6000),
               simd_distance(planeHit.point.metres, depth) < 0.02 {
                result = planeHit.point.metres
                source = "wall plane"
            }
        }
        if result == nil { result = surfacePoint(at: capture.screen) }
        guard let p = result else {
            toast = "No surface there yet. Scan it first, from 0.5–1.5 m away."
            return
        }
        if measurePoints.count >= 2 { measurePoints.removeAll(); measureSources.removeAll() }
        measurePoints.append(p)
        measureSources.append(source)
        measurePointCount = measurePoints.count
        measurePreview = nil
        liveMeasureMM = nil
        rebuildMeasurement()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// World point from the LiDAR depth map under a screen point: the median
    /// of the high-confidence depth pixels in a small patch, unprojected with
    /// the camera intrinsics.
    private func depthPoint(at screen: CGPoint, frame: ARFrame) -> SIMD3<Float>? {
        guard let depthData = frame.smoothedSceneDepth ?? frame.sceneDepth else { return nil }
        let depthMap = depthData.depthMap
        let viewSize = arView.bounds.size
        guard viewSize.width > 0, viewSize.height > 0 else { return nil }
        let orientation = arView.window?.windowScene?.interfaceOrientation ?? .portrait
        let toImage = frame.displayTransform(for: orientation, viewportSize: viewSize).inverted()
        let n = CGPoint(x: screen.x / viewSize.width, y: screen.y / viewSize.height).applying(toImage)
        guard (0...1).contains(n.x), (0...1).contains(n.y) else { return nil }

        let width = CVPixelBufferGetWidth(depthMap), height = CVPixelBufferGetHeight(depthMap)
        let u = Float(n.x) * Float(width), v = Float(n.y) * Float(height)
        let cx = Int(u), cy = Int(v)

        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        guard let depthBase = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let depthRow = CVPixelBufferGetBytesPerRow(depthMap)

        var confidenceBase: UnsafeMutableRawPointer?
        var confidenceRow = 0
        let confidenceMap = depthData.confidenceMap
        if let confidenceMap {
            CVPixelBufferLockBaseAddress(confidenceMap, .readOnly)
            confidenceBase = CVPixelBufferGetBaseAddress(confidenceMap)
            confidenceRow = CVPixelBufferGetBytesPerRow(confidenceMap)
        }
        defer { if let confidenceMap { CVPixelBufferUnlockBaseAddress(confidenceMap, .readOnly) } }

        var depths: [Float] = []
        for y in max(0, cy - 2)...min(height - 1, cy + 2) {
            for x in max(0, cx - 2)...min(width - 1, cx + 2) {
                if let confidenceBase {
                    let c = confidenceBase.advanced(by: y * confidenceRow + x).load(as: UInt8.self)
                    guard c >= UInt8(ARConfidenceLevel.high.rawValue) else { continue }
                }
                let d = depthBase.advanced(by: y * depthRow + x * MemoryLayout<Float32>.size).load(as: Float32.self)
                if d.isFinite, d > 0.1, d < 5 { depths.append(d) }
            }
        }
        guard depths.count >= 5 else { return nil }
        let d = depths.sorted()[depths.count / 2]

        // Intrinsics are for the captured image; scale them to the depth map.
        let k = frame.camera.intrinsics
        let res = frame.camera.imageResolution
        let sx = Float(width) / Float(res.width), sy = Float(height) / Float(res.height)
        let fx = k[0][0] * sx, fy = k[1][1] * sy, ox = k[2][0] * sx, oy = k[2][1] * sy
        // Camera space: x right, y up, looking down −z (image y points down).
        let local = SIMD4<Float>((u - ox) * d / fx, -(v - oy) * d / fy, -d, 1)
        let world = frame.camera.transform * local
        return SIMD3<Float>(world.x, world.y, world.z)
    }

    // MARK: Accuracy log

    /// Records a tape-measure comparison for the current measurement.
    func logTapeMeasurement(_ tapeMM: Double) {
        guard let app = measuredDistanceMM, measurePoints.count == 2 else { return }
        let cam = arView.cameraTransform.translation
        let mid = (measurePoints[0] + measurePoints[1]) / 2
        accuracyLog.append(AccuracyEntry(appMM: app, tapeMM: tapeMM,
                                         cameraDistanceMM: Double(simd_distance(cam, mid)) * 1000,
                                         sources: measureSources.joined(separator: " → "),
                                         tracking: tracking.title))
    }

    func clearAccuracyLog() { accuracyLog.removeAll() }

    /// Plain-text summary to paste into a message.
    var accuracyReport: String {
        var lines = ["PC Space accuracy check (\(accuracyLog.count) measurements)"]
        for (i, e) in accuracyLog.enumerated() {
            lines.append(String(format: "%d. app %.0f mm, tape %.0f mm, error %+.0f mm, from %.1f m, %@, %@",
                                i + 1, e.appMM, e.tapeMM, e.errorMM, e.cameraDistanceMM / 1000, e.sources, e.tracking))
        }
        if !accuracyLog.isEmpty {
            let errors = accuracyLog.map(\.errorMM)
            let mean = errors.reduce(0, +) / Double(errors.count)
            let meanAbs = errors.map(abs).reduce(0, +) / Double(errors.count)
            lines.append(String(format: "Mean error %+.1f mm, mean absolute error %.1f mm", mean, meanAbs))
        }
        if let r = report {
            lines.append("Clearances: " + r.faces.map { f in
                "\(f.face.rawValue) \(f.distance.map { String(format: "%.0f", $0) } ?? "-") (\(f.confidence.rawValue))"
            }.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }

    func clearMeasurement() {
        measurePoints.removeAll()
        measureSources.removeAll()
        pointCapture = nil
        isCapturingPoint = false
        measurePreview = nil
        liveMeasureMM = nil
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
            if let first = measurePoints.first, let preview = measurePreview {
                measureAnchor.addChild(MeasurementGuides.line(from: first, to: preview, thickness: 0.002,
                                                              color: color.withAlphaComponent(0.7)))
                let dot = ModelEntity(mesh: .generateSphere(radius: 0.004), materials: [UnlitMaterial(color: .white)])
                dot.position = preview
                measureAnchor.addChild(dot)
            }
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
        let surfaces = Array(surfaceCache.values)
        let assumeCleared = settings.assumeCleared
        let engine = engine
        let requirements = settings.requirements
        Task.detached(priority: .userInitiated) { [weak self] in
            let report = engine.evaluate(box: box, obstacles: obstacles, surfaces: surfaces,
                                         assumeCleared: assumeCleared, trackingReliable: reliable)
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
        guard settings.showClearanceGuides, item.id == selectedID else { return }
        item.root.addChild(MeasurementGuides.clearanceGuides(report: report, dimensions: item.product.dimensions))
    }

    /// Synchronous evaluation of any item (used when saving).
    private func snapshot(for item: PlacedItem) -> ClearanceSnapshot? {
        guard canMeasure else { return nil }
        let report = engine.evaluate(box: item.box, obstacles: obstacles(excluding: item.id), surfaces: Array(surfaceCache.values),
                                     assumeCleared: settings.assumeCleared, trackingReliable: tracking.isReliable)
        return ClearanceSnapshot(report: report, assessment: FitEvaluator.assess(report, requirements: settings.requirements))
    }

    // MARK: Saving

    func currentPlacements() -> [Placement] {
        order.compactMap { id in
            guard let item = placed[id] else { return nil }
            // New id: every AR save makes a new layout, and ids are unique per space.
            return Placement(productID: item.product.id, pose: item.pose.normalized,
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
        guard hasLiDAR else { return }
        if plane.alignment == .horizontal {
            surfaceCache[plane.identifier] = Self.isSupportSurface(plane) ? MeshObstacleExtractor.obstacle(from: plane) : nil
            return
        }
        switch plane.classification {
        case .wall, .door, .window, .none: planeCache[plane.identifier] = MeshObstacleExtractor.obstacle(from: plane)
        default: planeCache[plane.identifier] = nil
        }
    }

    fileprivate func handleFrame(tracking state: ARCamera.TrackingState, mapping status: ARFrame.WorldMappingStatus) {
        let newTracking = TrackingStatus(state)
        if newTracking != tracking { tracking = newTracking }
        if status != mapping { mapping = status }

        if case .normal = state {
            if context.worldMap != nil, relocalization == .relocalizing {
                relocalization = .relocalized
                savedSpaceID = context.spaceID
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
                surfaceCache[anchor.identifier] = nil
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
