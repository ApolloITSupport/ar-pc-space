import Combine
import RealityKit
import SpaceCore
import SwiftUI
import UIKit

/// Places products into a *saved* RoomPlan scan without re-scanning: the room
/// is rendered in 3D (non-AR) and clearances are computed against the saved
/// room geometry. Because RoomPlan approximates furniture as boxes, values
/// here are estimates; use live AR for measured values.
@MainActor
final class VirtualRoomController: NSObject, ObservableObject, UIGestureRecognizerDelegate {
    struct ItemInfo: Identifiable, Equatable { let id: UUID; let name: String; let productID: String }

    @Published private(set) var items: [ItemInfo] = []
    @Published var selectedID: UUID? { didSet { if oldValue != selectedID { refreshAll() } } }
    @Published private(set) var report: ClearanceReport?
    @Published private(set) var assessment: FitAssessment?
    @Published var isPlacing = false
    @Published var pendingProduct: ProductSpec?
    @Published var toast: String?

    let arView = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
    let room: RoomModel
    private let roomObstacles: [ObstacleMesh]
    private let catalog: CatalogStore
    private let settings: SettingsStore
    private let engine = ClearanceEngine()
    private let worldAnchor = AnchorEntity(world: .zero)
    private let camera = PerspectiveCamera()

    private struct Item { let product: ProductSpec; let entity: Entity; var pose: Pose }
    private var placed: [UUID: Item] = [:]
    private var order: [UUID] = []

    private var target: SIMD3<Float> = .zero
    private var azimuth: Float = 0.6
    private var elevation: Float = 0.75
    private var distance: Float = 4
    private var dragging = false
    private var dragOffset: Vec3 = .zero
    private var updateSubscription: Cancellable?

    init(room: RoomModel, placements: [Placement], catalog: CatalogStore, settings: SettingsStore) {
        self.room = room
        self.roomObstacles = room.obstacles()
        self.catalog = catalog
        self.settings = settings
        super.init()

        arView.environment.background = .color(UIColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1))
        arView.scene.addAnchor(worldAnchor)
        worldAnchor.addChild(RoomEntityFactory.makeRoom(room))

        let light = DirectionalLight()
        light.light.intensity = 2500
        light.shadow = DirectionalLightComponent.Shadow(maximumDistance: 12, depthBias: 2)
        light.orientation = simd_quatf(angle: -.pi / 3, axis: SIMD3<Float>(1, 0.3, 0))
        worldAnchor.addChild(light)
        let fill = PointLight()
        fill.light.intensity = 30000
        fill.light.attenuationRadius = 20
        fill.position = SIMD3<Float>(0, 2.4, 0)
        worldAnchor.addChild(fill)

        camera.camera.fieldOfViewInDegrees = 55
        let cameraAnchor = AnchorEntity(world: .zero)
        cameraAnchor.addChild(camera)
        arView.scene.addAnchor(cameraAnchor)

        let bounds = room.bounds
        if !bounds.isEmpty {
            let c = bounds.center
            target = Vec3(c.x, room.floorHeight ?? bounds.min.y, c.z).metres
            let size = bounds.size
            distance = Float(max(size.x, size.z) / 1000) * 1.1 + 1
        }
        updateCamera()

        for p in placements {
            if let product = catalog.product(id: p.productID) { addItem(product: product, pose: p.pose, id: p.id) }
        }
        pendingProduct = catalog.defaultProduct
        if placements.isEmpty { isPlacing = true }

        updateSubscription = arView.scene.subscribe(to: SceneEvents.Update.self) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                MeasurementGuides.orientBillboards(in: self.arView.scene, cameraPosition: self.camera.position(relativeTo: nil))
            }
        }
        installGestures()
        selectedID = order.first
    }

    // MARK: Camera

    private func updateCamera() {
        let eye = target + distance * SIMD3<Float>(cos(elevation) * sin(azimuth), sin(elevation), cos(elevation) * cos(azimuth))
        camera.look(at: target, from: eye, relativeTo: nil)
    }

    // MARK: Items

    private func addItem(product: ProductSpec, pose: Pose, id: UUID) {
        let entity = Entity()
        entity.name = "item:\(id.uuidString)"
        let asset = product.appearance.usdzAsset.flatMap { catalog.assetURL(named: $0) }
        entity.addChild(ProductEntityFactory.makeModel(for: product, assetURL: asset))
        entity.components.set(ProductEntityFactory.envelopeCollision(for: product))
        entity.setTransformMatrix(pose.transform, relativeTo: nil)
        worldAnchor.addChild(entity)
        placed[id] = Item(product: product, entity: entity, pose: pose)
        order.append(id)
        items = order.compactMap { i in placed[i].map { ItemInfo(id: i, name: $0.product.shortName, productID: $0.product.id) } }
    }

    private func setPose(_ id: UUID, _ pose: Pose) {
        guard var item = placed[id] else { return }
        item.pose = pose.normalized
        item.entity.setTransformMatrix(item.pose.transform, relativeTo: nil)
        placed[id] = item
    }

    private func surfaceHit(at point: CGPoint) -> ObstacleHit? {
        guard let ray = arView.ray(through: point) else { return nil }
        let r = Ray(origin: Vec3(metres: ray.origin), direction: Vec3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z)))
        // Look through walls: from outside the room they are in front of the floor.
        let surfaces = roomObstacles.filter { !($0.classes.first?.isWallLike ?? false) }
        guard let hit = ObstacleRaycaster.cast(r, into: surfaces, maxDistance: 50_000), abs(hit.normal.y) > 0.7 else { return nil }
        return hit
    }

    func place(at point: CGPoint) {
        guard let product = pendingProduct else { return }
        guard let hit = surfaceHit(at: point) else {
            toast = "Tap on the floor or the top of a piece of furniture."
            return
        }
        let id = UUID()
        // Face the camera.
        let cam = Vec3(metres: camera.position(relativeTo: nil))
        let yaw = atan2(cam.x - hit.point.x, cam.z - hit.point.z)
        addItem(product: product, pose: Pose(position: hit.point, yaw: yaw), id: id)
        isPlacing = false
        toast = nil
        selectedID = id
        refreshAll()
    }

    func rotateSelected(byDegrees degrees: Double) {
        guard let id = selectedID, var pose = placed[id]?.pose else { return }
        pose.yaw += degrees * .pi / 180
        setPose(id, pose)
        refreshAll()
    }

    func removeSelected() {
        guard let id = selectedID, let item = placed[id] else { return }
        item.entity.removeFromParent()
        placed[id] = nil
        order.removeAll { $0 == id }
        items.removeAll { $0.id == id }
        selectedID = order.last
        if order.isEmpty { isPlacing = true; report = nil; assessment = nil }
    }

    // MARK: Evaluation & guides

    private func obstacles(excluding id: UUID) -> [ObstacleMesh] {
        var result = roomObstacles
        for (otherID, other) in placed where otherID != id {
            result.append(.box(OrientedBox(pose: other.pose, dimensions: other.product.dimensions),
                               id: otherID.uuidString, source: .virtualItem(otherID), surfaceClass: .virtualItem,
                               label: other.product.shortName))
        }
        return result
    }

    private func evaluate(_ id: UUID) -> ClearanceReport? {
        guard let item = placed[id] else { return nil }
        return engine.evaluate(box: OrientedBox(pose: item.pose, dimensions: item.product.dimensions),
                               obstacles: obstacles(excluding: id), trackingReliable: true)
    }

    private func refreshAll() {
        for (id, item) in placed {
            for name in [MeasurementGuides.dimensionGuidesName, MeasurementGuides.clearanceGuidesName, MeasurementGuides.envelopeName] {
                item.entity.children.first { $0.name == name }?.removeFromParent()
            }
            let selected = id == selectedID
            item.entity.addChild(MeasurementGuides.envelopeOutline(
                for: item.product.dimensions,
                color: selected ? UIColor(red: 0.98, green: 0.72, blue: 0.42, alpha: 1) : UIColor(white: 1, alpha: 0.4)))
            if selected && settings.showDimensionGuides {
                item.entity.addChild(MeasurementGuides.dimensionGuides(for: item.product.dimensions))
            }
        }
        guard let id = selectedID, let item = placed[id], let report = evaluate(id) else {
            report = nil; assessment = nil
            return
        }
        self.report = report
        self.assessment = FitEvaluator.assess(report, requirements: settings.requirements)
        if settings.showClearanceGuides && !dragging {
            item.entity.addChild(MeasurementGuides.clearanceGuides(report: report, dimensions: item.product.dimensions))
        }
    }

    func currentPlacements() -> [Placement] {
        order.compactMap { id in
            guard let item = placed[id] else { return nil }
            let snapshot = evaluate(id).map {
                ClearanceSnapshot(report: $0, assessment: FitEvaluator.assess($0, requirements: settings.requirements))
            }
            return Placement(id: id, productID: item.product.id, pose: item.pose, label: item.product.shortName, snapshot: snapshot)
        }
    }

    // MARK: Gestures

    private func installGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        let rotate = UIRotationGestureRecognizer(target: self, action: #selector(handleRotate(_:)))
        pinch.delegate = self
        rotate.delegate = self
        [tap, pan, pinch, rotate].forEach { arView.addGestureRecognizer($0) }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    private func itemID(at point: CGPoint) -> UUID? {
        var entity = arView.entity(at: point)
        while let e = entity {
            if e.name.hasPrefix("item:"), let id = UUID(uuidString: String(e.name.dropFirst(5))) { return id }
            entity = e.parent
        }
        return nil
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        let point = g.location(in: arView)
        if let id = itemID(at: point) {
            selectedID = id
        } else if isPlacing {
            place(at: point)
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let point = g.location(in: arView)
        switch g.state {
        case .began:
            if let id = itemID(at: point), let hit = surfaceHit(at: point), let pose = placed[id]?.pose {
                selectedID = id
                dragging = true
                dragOffset = pose.position - hit.point
                dragOffset.y = 0
            } else {
                dragging = false
            }
        case .changed:
            if dragging, let id = selectedID, var pose = placed[id]?.pose {
                guard let hit = surfaceHit(at: point) else { return }
                pose.position = hit.point + dragOffset
                pose.position.y = hit.point.y
                setPose(id, pose)
            } else {
                let t = g.translation(in: arView)
                azimuth -= Float(t.x) * 0.008
                elevation = min(1.45, max(0.08, elevation + Float(t.y) * 0.006))
                g.setTranslation(.zero, in: arView)
                updateCamera()
            }
        case .ended, .cancelled:
            if dragging { dragging = false; refreshAll() }
        default:
            break
        }
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        // Zooms the *camera*; products are never scaled.
        guard g.state == .changed else { return }
        distance = min(15, max(0.6, distance / Float(g.scale)))
        g.scale = 1
        updateCamera()
    }

    @objc private func handleRotate(_ g: UIRotationGestureRecognizer) {
        guard let id = selectedID, var pose = placed[id]?.pose else { return }
        switch g.state {
        case .changed:
            pose.yaw -= Double(g.rotation)
            g.rotation = 0
            setPose(id, pose)
        case .ended, .cancelled:
            refreshAll()
        default:
            break
        }
    }
}

private struct VirtualRoomContainer: UIViewRepresentable {
    let controller: VirtualRoomController
    func makeUIView(context: Context) -> ARView { controller.arView }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

struct VirtualRoomView: View {
    let space: SavedSpace
    let layout: PlacementLayout
    let room: RoomModel

    @EnvironmentObject private var catalog: CatalogStore
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VirtualRoomSessionView(space: space, layout: layout, room: room, catalog: catalog, settings: settings)
    }
}

private struct VirtualRoomSessionView: View {
    let space: SavedSpace
    let layout: PlacementLayout
    @StateObject private var controller: VirtualRoomController
    @ObservedObject private var settings: SettingsStore
    @EnvironmentObject private var catalog: CatalogStore
    @EnvironmentObject private var spaces: SpaceStore
    @State private var savedMessage: String?

    init(space: SavedSpace, layout: PlacementLayout, room: RoomModel, catalog: CatalogStore, settings: SettingsStore) {
        self.space = space
        self.layout = layout
        _controller = StateObject(wrappedValue: VirtualRoomController(room: room, placements: layout.placements,
                                                                      catalog: catalog, settings: settings))
        _settings = ObservedObject(wrappedValue: settings)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VirtualRoomContainer(controller: controller)
                .ignoresSafeArea(edges: .bottom)

            VStack(alignment: .leading, spacing: 12) {
                if let message = controller.toast ?? savedMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
                if controller.isPlacing {
                    Label("Tap the floor or a furniture top to place \(controller.pendingProduct?.shortName ?? "the product")",
                          systemImage: "hand.tap")
                        .font(.subheadline.weight(.medium))
                } else if let assessment = controller.assessment, let report = controller.report {
                    VerdictCard(assessment: assessment, compact: true)
                    DisclosureGroup("Clearances") {
                        ClearanceList(report: report, requirements: settings.requirements)
                    }
                    .font(.subheadline)
                }
                HStack(spacing: 8) {
                    small("rotate.left") { controller.rotateSelected(byDegrees: 15) }
                    small("rotate.right") { controller.rotateSelected(byDegrees: -15) }
                    small("arrow.clockwise") { controller.rotateSelected(byDegrees: -90) }
                    small("trash") { controller.removeSelected() }
                    Menu {
                        ForEach(catalog.products) { p in
                            Button("Add \(p.displayName)") { controller.pendingProduct = p; controller.isPlacing = true }
                        }
                    } label: { icon("plus") }
                    Button {
                        var updated = layout
                        updated.placements = controller.currentPlacements()
                        spaces.upsert(layout: updated, in: space.id)
                        controller.toast = nil
                        savedMessage = spaces.lastError ?? "Saved to \(layout.name)."
                    } label: { icon("square.and.arrow.down") }
                }
            }
            .padding(16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(12)
        }
        .navigationTitle(layout.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Text("Estimated").font(.caption.weight(.bold)).foregroundStyle(Theme.estimated)
            }
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func small(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { icon(name) }
    }
}
