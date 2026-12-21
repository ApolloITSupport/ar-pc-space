import SpaceCore
import SwiftUI

enum Route: Hashable {
    case products
    case spaces
    case settings
}

struct HomeView: View {
    @EnvironmentObject private var catalog: CatalogStore
    @EnvironmentObject private var spaces: SpaceStore
    @State private var path = NavigationPath()
    @State private var showAR = false
    @State private var showScan = false

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header

                    Button { showAR = true } label: {
                        HomeCard(title: "Start AR placement",
                                 subtitle: "Place a full-size \(catalog.defaultProduct?.shortName ?? "case") in your room",
                                 symbol: "arkit", prominent: true)
                    }
                    .buttonStyle(.plain)

                    Button { showScan = true } label: {
                        HomeCard(title: "Scan a room",
                                 subtitle: DeviceCapabilities.supportsRoomPlan ? "Capture walls, desk and furniture with LiDAR" : "Requires LiDAR",
                                 symbol: "cube.transparent", prominent: false)
                    }
                    .buttonStyle(.plain)
                    .disabled(!DeviceCapabilities.supportsRoomPlan)

                    HStack(spacing: 16) {
                        NavigationLink(value: Route.spaces) {
                            HomeCard(title: "Saved spaces", subtitle: "\(spaces.spaces.count) saved", symbol: "square.stack.3d.up", prominent: false)
                        }
                        NavigationLink(value: Route.products) {
                            HomeCard(title: "PC cases", subtitle: "\(catalog.products.count) in catalogue", symbol: "pc", prominent: false)
                        }
                    }
                    .buttonStyle(.plain)

                    if let product = catalog.defaultProduct {
                        NavigationLink(value: product) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("CURRENT PRODUCT").font(.caption.weight(.bold)).tracking(1).foregroundStyle(Theme.accent)
                                Text(product.displayName).font(.headline)
                                DimensionsRow(dimensions: product.dimensions)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .card()
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
            .background(Theme.background)
            .navigationTitle("")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: Route.settings) { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .products: ProductCatalogView()
                case .spaces: SavedSpacesView()
                case .settings: SettingsView()
                }
            }
            .navigationDestination(for: ProductSpec.self) { ProductDetailView(product: $0) }
            .navigationDestination(for: UUID.self) { SpaceDetailView(spaceID: $0) }
        }
        .fullScreenCover(isPresented: $showAR) {
            ARPlacementScreen(context: ARLaunchContext(initialProductID: catalog.defaultProduct?.id))
        }
        .fullScreenCover(isPresented: $showScan) {
            RoomScanScreen { id in
                path.append(Route.spaces)
                path.append(id)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("PC Space")
                .font(.system(size: 40, weight: .bold, design: .rounded))
            Text("See exactly how much room your next PC case needs.")
                .font(.title3)
                .foregroundStyle(.secondary)
            Label(DeviceCapabilities.summary,
                  systemImage: DeviceCapabilities.hasLiDAR ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.footnote.weight(.medium))
                .foregroundStyle(DeviceCapabilities.hasLiDAR ? Theme.measured : Theme.estimated)
                .padding(.top, 4)
        }
        .padding(.vertical, 12)
    }
}

struct HomeCard: View {
    let title: String
    let subtitle: String
    let symbol: String
    let prominent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: prominent ? 30 : 24, weight: .semibold))
                .foregroundStyle(prominent ? .black : Theme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(prominent ? .title2.weight(.bold) : .headline)
                Text(subtitle).font(.subheadline).foregroundStyle(prominent ? .black.opacity(0.7) : .secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: prominent ? 150 : 120, alignment: .topLeading)
        .padding(18)
        .foregroundStyle(prominent ? .black : .white)
        .background {
            if prominent {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(LinearGradient(colors: [Theme.accent, Color(red: 0.9, green: 0.55, blue: 0.3)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            } else {
                RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Theme.card)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Theme.cardStroke))
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        Form {
            Section {
                ForEach(BoxFace.clearanceFaces, id: \.self) { face in
                    Stepper(value: Binding(
                        get: { settings.requirements.value(for: face) },
                        set: { settings.requirements.set($0, for: face) }), in: 0...500, step: 10) {
                        HStack {
                            Text(face == .top ? "Above" : face.displayName)
                            Spacer()
                            Text(LengthFormat.mm(settings.requirements.value(for: face)))
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                Button("Restore defaults") { settings.resetRequirements() }
            } header: {
                Text("Wanted clearance")
            } footer: {
                Text("Used for the fit verdict: room for airflow, cables and access. Rear defaults to 100 mm for cables and exhaust.")
            }

            Section("AR display") {
                Toggle("Occlusion by real objects", isOn: $settings.occlusionEnabled)
                Toggle("Show LiDAR mesh", isOn: $settings.showMesh)
                Toggle("Dimension guides", isOn: $settings.showDimensionGuides)
                Toggle("Clearance guides", isOn: $settings.showClearanceGuides)
            }

            Section("This device") {
                LabeledContent("World tracking", value: DeviceCapabilities.supportsWorldTracking ? "Yes" : "No")
                LabeledContent("LiDAR scene mesh", value: DeviceCapabilities.hasLiDAR ? "Yes" : "No")
                LabeledContent("Mesh classification", value: DeviceCapabilities.supportsMeshClassification ? "Yes" : "No")
                LabeledContent("RoomPlan", value: DeviceCapabilities.supportsRoomPlan ? "Yes" : "No")
            }

            Section("Accuracy") {
                Text("The case is always shown at true 1:1 scale and cannot be resized. Measured values come from the live LiDAR mesh within 2.5 m while tracking is good; typical error is around ±1–2 cm. Estimated values come from RoomPlan's simplified room model, long range, partial coverage or degraded tracking. Nothing hidden from the sensor (inside walls, behind furniture, under cloth) can be detected.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Settings")
    }
}
