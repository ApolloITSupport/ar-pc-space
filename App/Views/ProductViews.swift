import Combine
import RealityKit
import SpaceCore
import SwiftUI
import UIKit

// MARK: - 3D preview

/// Interactive non-AR turntable preview of a product, with dimension guides.
@MainActor
final class ModelPreviewController: NSObject {
    let arView = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
    private let pivot = Entity()
    private let camera = PerspectiveCamera()
    private var yaw: Float = -0.6
    private var autoRotate = true
    private var subscription: Cancellable?

    init(product: ProductSpec, assetURL: URL?) {
        super.init()
        arView.environment.background = .color(UIColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1))
        let anchor = AnchorEntity(world: .zero)
        arView.scene.addAnchor(anchor)
        pivot.addChild(ProductEntityFactory.makeModel(for: product, assetURL: assetURL))
        pivot.addChild(MeasurementGuides.dimensionGuides(for: product.dimensions))
        anchor.addChild(pivot)

        let floorMaterial = UnlitMaterial(color: UIColor(white: 0.12, alpha: 1))
        let floor = ModelEntity(mesh: .generatePlane(width: 1.4, depth: 1.4, cornerRadius: 0.7), materials: [floorMaterial])
        anchor.addChild(floor)

        let key = DirectionalLight()
        key.light.intensity = 3000
        key.orientation = simd_quatf(angle: -.pi / 4, axis: SIMD3<Float>(1, 0.4, 0))
        anchor.addChild(key)
        let fill = PointLight()
        fill.light.intensity = 8000
        fill.position = SIMD3<Float>(-0.8, 0.9, 0.9)
        anchor.addChild(fill)

        let h = Float(product.dimensions.height / 1000)
        let size = max(h, Float(product.dimensions.depth / 1000))
        camera.camera.fieldOfViewInDegrees = 35
        let cameraAnchor = AnchorEntity(world: .zero)
        cameraAnchor.addChild(camera)
        arView.scene.addAnchor(cameraAnchor)
        camera.look(at: SIMD3<Float>(0, h * 0.55, 0), from: SIMD3<Float>(0, h * 0.95, size * 3.1), relativeTo: nil)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        arView.addGestureRecognizer(pan)

        subscription = arView.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.autoRotate { self.yaw += Float(event.deltaTime) * 0.35 }
                self.pivot.orientation = simd_quatf(angle: self.yaw, axis: SIMD3<Float>(0, 1, 0))
                MeasurementGuides.orientBillboards(in: self.arView.scene, cameraPosition: self.camera.position(relativeTo: nil))
            }
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        autoRotate = false
        yaw += Float(g.translation(in: arView).x) * 0.01
        g.setTranslation(.zero, in: arView)
    }
}

struct ModelPreviewView: UIViewRepresentable {
    let product: ProductSpec
    let assetURL: URL?

    final class Coordinator { var controller: ModelPreviewController? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ARView {
        let controller = ModelPreviewController(product: product, assetURL: assetURL)
        context.coordinator.controller = controller
        return controller.arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {}
}

// MARK: - Technical drawing

/// Front and side elevations drawn to scale from the product's parts, with
/// dimension annotations. Serves as the product image: it is generated from
/// the same data as the 3D model, so it is exact.
struct ElevationDrawing: View {
    let product: ProductSpec

    var body: some View {
        Canvas { context, size in
            let d = product.dimensions
            let gap: CGFloat = 46
            let margin: CGFloat = 34
            let totalWidthMM = d.width + d.depth
            let scale = min((size.width - gap - margin * 2) / totalWidthMM, (size.height - margin * 2) / d.height)
            let baseY = size.height - margin
            let frontOriginX = (size.width - (totalWidthMM * scale + gap)) / 2
            let sideOriginX = frontOriginX + d.width * scale + gap

            func color(for part: ModelPart) -> Color {
                guard let m = product.appearance.materials[part.material] else { return .gray }
                return Color(hex: m.color).opacity(max(0.25, m.opacity))
            }

            // Front view: X across, Y up. Draw back-to-front by Z.
            for part in product.appearance.parts.sorted(by: { $0.max.z < $1.max.z }) {
                let rect = CGRect(x: frontOriginX + (part.min.x + d.width / 2) * scale,
                                  y: baseY - part.max.y * scale,
                                  width: part.size.x * scale, height: part.size.y * scale)
                context.fill(Path(rect), with: .color(color(for: part)))
            }
            // Side view (from the right): Z across (front on the left), Y up.
            for part in product.appearance.parts.sorted(by: { $0.max.x < $1.max.x }) {
                let rect = CGRect(x: sideOriginX + (d.depth / 2 - part.max.z) * scale,
                                  y: baseY - part.max.y * scale,
                                  width: part.size.z * scale, height: part.size.y * scale)
                context.fill(Path(rect), with: .color(color(for: part)))
            }

            let stroke = GraphicsContext.Shading.color(.white.opacity(0.7))
            func dimension(from a: CGPoint, to b: CGPoint, label: String, offset: CGPoint) {
                var p = Path()
                p.move(to: a); p.addLine(to: b)
                context.stroke(p, with: stroke, lineWidth: 1)
                let mid = CGPoint(x: (a.x + b.x) / 2 + offset.x, y: (a.y + b.y) / 2 + offset.y)
                context.draw(Text(label).font(.caption2.weight(.semibold)).foregroundColor(.white), at: mid)
            }
            let topY = baseY - d.height * scale - 14
            dimension(from: CGPoint(x: frontOriginX, y: topY), to: CGPoint(x: frontOriginX + d.width * scale, y: topY),
                      label: LengthFormat.mm(d.width), offset: CGPoint(x: 0, y: -10))
            dimension(from: CGPoint(x: sideOriginX, y: topY), to: CGPoint(x: sideOriginX + d.depth * scale, y: topY),
                      label: LengthFormat.mm(d.depth), offset: CGPoint(x: 0, y: -10))
            let hx = sideOriginX + d.depth * scale + 12
            dimension(from: CGPoint(x: hx, y: baseY), to: CGPoint(x: hx, y: baseY - d.height * scale),
                      label: LengthFormat.mm(d.height), offset: CGPoint(x: 0, y: 0))
            context.draw(Text("FRONT").font(.caption2).foregroundColor(.secondary),
                         at: CGPoint(x: frontOriginX + d.width * scale / 2, y: baseY + 14))
            context.draw(Text("SIDE").font(.caption2).foregroundColor(.secondary),
                         at: CGPoint(x: sideOriginX + d.depth * scale / 2, y: baseY + 14))
        }
        .accessibilityLabel("Front and side drawing, \(LengthFormat.dimensions(product.dimensions))")
    }
}

// MARK: - Catalogue

struct ProductCatalogView: View {
    @EnvironmentObject private var catalog: CatalogStore
    @State private var search = ""
    @State private var findingOnline = false

    private var query: String { search.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        List {
            if !query.isEmpty {
                Button {
                    findingOnline = true
                } label: {
                    Label("Find \"\(query)\" online", systemImage: "globe")
                }
            }
            ForEach(ProductCategory.allCases, id: \.self) { category in
                let products = catalog.products.filter {
                    $0.category == category && (query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query))
                }
                if !products.isEmpty {
                    Section(category.displayName) {
                        ForEach(products) { product in
                            NavigationLink(value: product) {
                                HStack(spacing: 14) {
                                    ElevationDrawing(product: product)
                                        .frame(width: 84, height: 64)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(product.displayName).font(.headline)
                                        Text(LengthFormat.dimensions(product.dimensions)).font(.subheadline).foregroundStyle(.secondary)
                                        Text(String(format: "%.1f L · footprint %.0f cm²", product.dimensions.volumeLitres, product.dimensions.footprintAreaCm2))
                                            .font(.caption).foregroundStyle(.secondary)
                                        if product.dimensionsUnverified == true { UnverifiedSizeLabel() }
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .deleteDisabled(product.dimensionsUnverified != true)
                        }
                        .onDelete { $0.map { products[$0] }.forEach(catalog.delete) }
                    }
                }
            }
            if !catalog.loadErrors.isEmpty {
                Section("Catalogue problems") {
                    ForEach(catalog.loadErrors, id: \.self) { Text($0).font(.caption).foregroundStyle(Theme.danger) }
                }
            }
            Section {
                Text("Case not listed? Search for its name, then find it online. Swipe left on a case you added to delete it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("PC Cases")
        .searchable(text: $search, prompt: "Search for a case")
        .sheet(isPresented: $findingOnline, onDismiss: { search = "" }) { CaseSearchView(query: query) }
    }
}

struct ProductDetailView: View {
    let product: ProductSpec
    @EnvironmentObject private var catalog: CatalogStore
    @State private var showAR = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ModelPreviewView(product: product,
                                 assetURL: product.appearance.usdzAsset.flatMap { catalog.assetURL(named: $0) })
                    .frame(height: 360)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(alignment: .bottomLeading) {
                        Text("Drag to rotate · true proportions")
                            .font(.caption2).foregroundStyle(.secondary).padding(12)
                    }

                VStack(alignment: .leading, spacing: 4) {
                    if !product.manufacturer.isEmpty {
                        Text(product.manufacturer.uppercased())
                            .font(.caption.weight(.bold)).tracking(1).foregroundStyle(Theme.accent)
                    }
                    Text(product.shortName).font(.largeTitle.weight(.bold))
                }

                Button {
                    showAR = true
                } label: {
                    Label("Place in my room", systemImage: "arkit").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                VStack(alignment: .leading, spacing: 12) {
                    Text("Physical dimensions").font(.headline)
                    DimensionsRow(dimensions: product.dimensions)
                    if product.dimensionsUnverified == true { UnverifiedSizeLabel() }
                    if let note = product.dimensionNotes {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .card()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Drawing").font(.headline)
                    ElevationDrawing(product: product).frame(height: 220)
                }
                .card()

                if !product.specifications.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Specifications").font(.headline).padding(.bottom, 8)
                        ForEach(product.specifications, id: \.label) { spec in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(spec.label).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(spec.value).multilineTextAlignment(.trailing)
                                }
                                .font(.subheadline)
                                if let note = spec.note {
                                    Text(note).font(.caption2).foregroundStyle(Theme.estimated)
                                }
                            }
                            .padding(.vertical, 8)
                            Divider()
                        }
                    }
                    .card()
                }

                if let notes = product.appearance.notes {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("About the 3D model").font(.headline)
                        Text(notes).font(.footnote).foregroundStyle(.secondary)
                    }
                    .card()
                }

                if !product.sources.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sources").font(.headline)
                        ForEach(product.sources, id: \.url) { source in
                            Button {
                                if let url = URL(string: source.url) { openURL(url) }
                            } label: {
                                Label(source.title, systemImage: "link").font(.footnote)
                            }
                        }
                    }
                    .card()
                }
            }
            .padding()
        }
        .background(Theme.background)
        .navigationTitle(product.shortName)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showAR) {
            ARPlacementScreen(context: ARLaunchContext(initialProductID: product.id))
        }
    }
}
