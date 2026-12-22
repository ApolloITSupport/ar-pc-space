import QuickLook
import SpaceCore
import SwiftUI

struct SavedSpacesView: View {
    @EnvironmentObject private var spaces: SpaceStore

    var body: some View {
        List {
            if spaces.spaces.isEmpty {
                ContentUnavailableView("No saved spaces",
                                       systemImage: "square.dashed",
                                       description: Text("Scan a room, or save a placement from live AR."))
            }
            ForEach(spaces.spaces) { space in
                NavigationLink(value: space.id) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(space.name).font(.headline)
                        Text(space.summary ?? "").font(.subheadline).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            if space.hasRoomModel { tag("Room scan", "cube.transparent") }
                            if space.hasWorldMap { tag("AR map", "location.viewfinder") }
                            tag("\(space.allPlacements.count) placements", "shippingbox")
                        }
                        Text(space.updatedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
            .onDelete { offsets in
                offsets.map { spaces.spaces[$0] }.forEach(spaces.delete)
            }
        }
        .navigationTitle("Saved Spaces")
    }

    private func tag(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Theme.card, in: Capsule())
    }
}

struct SpaceDetailView: View {
    let spaceID: UUID
    @EnvironmentObject private var spaces: SpaceStore
    @EnvironmentObject private var catalog: CatalogStore
    @State private var arContext: ARLaunchContext?
    @State private var showAR = false
    @State private var usdzURL: URL?
    @State private var renaming = false
    @State private var newName = ""

    private var space: SavedSpace? { spaces.space(id: spaceID) }

    var body: some View {
        Group {
            if let space {
                content(space)
            } else {
                ContentUnavailableView("Space not found", systemImage: "questionmark.folder")
            }
        }
        .navigationTitle(space?.name ?? "Space")
        .fullScreenCover(isPresented: $showAR) {
            if let arContext { ARPlacementScreen(context: arContext) }
        }
        .quickLookPreview($usdzURL)
        .alert("Rename space", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { spaces.rename(spaceID, to: newName) }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func content(_ space: SavedSpace) -> some View {
        let room = spaces.roomModel(for: space.id)
        List {
            Section {
                if let room {
                    LabeledContent("Walls", value: "\(room.count(of: .wall))")
                    LabeledContent("Doors / windows", value: "\(room.count(of: .door)) / \(room.count(of: .window))")
                    LabeledContent("Objects", value: "\(room.count(of: .object))")
                    let size = room.bounds.size
                    LabeledContent("Extent", value: "\(LengthFormat.cm(size.x)) × \(LengthFormat.cm(size.z))")
                } else {
                    Text("No RoomPlan model: this space was saved from live AR.").foregroundStyle(.secondary)
                }
                LabeledContent("AR relocalisation", value: space.hasWorldMap ? "Available" : "Not available")
            } header: {
                Text("Environment")
            }

            Section("Layouts") {
                ForEach(space.layouts) { layout in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(layout.name).font(.headline)
                            Spacer()
                            Text("\(layout.placements.count) item(s)").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(layout.placements) { p in
                            PlacementSummaryRow(placement: p, productName: catalog.product(id: p.productID)?.shortName ?? p.productID)
                        }
                        HStack {
                            if let room {
                                NavigationLink {
                                    VirtualRoomView(space: space, layout: layout, room: room)
                                } label: {
                                    Label("3D room", systemImage: "cube")
                                }
                                .buttonStyle(.bordered)
                            }
                            if space.hasWorldMap {
                                Button {
                                    openAR(space: space, layout: layout, room: room)
                                } label: {
                                    Label("Open in AR", systemImage: "arkit")
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onDelete { offsets in
                    offsets.map { space.layouts[$0].id }.forEach { spaces.deleteLayout($0, in: space.id) }
                }
                Button {
                    spaces.upsert(layout: PlacementLayout(name: "Option \(space.layouts.count + 1)"), in: space.id)
                } label: {
                    Label("New layout", systemImage: "plus")
                }
            }

            if space.allPlacements.count > 1 {
                Section {
                    NavigationLink {
                        CompareView(space: space)
                    } label: {
                        Label("Compare placements", systemImage: "chart.bar.xaxis")
                    }
                }
            }

            Section {
                if space.hasUSDZ {
                    Button {
                        usdzURL = spaces.usdzURL(for: space.id)
                    } label: {
                        Label("View RoomPlan model (USDZ)", systemImage: "arkit")
                    }
                }
                Button {
                    newName = space.name
                    renaming = true
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
            }
        }
    }

    private func openAR(space: SavedSpace, layout: PlacementLayout, room: RoomModel?) {
        guard let map = spaces.worldMap(for: space.id) else { return }
        arContext = ARLaunchContext(spaceID: space.id, worldMap: map, roomModel: room,
                                    placements: layout.placements)
        showAR = true
    }
}

struct PlacementSummaryRow: View {
    let placement: Placement
    let productName: String

    var body: some View {
        HStack(alignment: .top) {
            if let s = placement.snapshot {
                Image(systemName: Theme.symbol(for: s.verdict)).foregroundStyle(Theme.color(for: s.verdict))
            } else {
                Image(systemName: "circle.dashed").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(productName).font(.subheadline.weight(.medium))
                if let s = placement.snapshot {
                    Text("\(s.headline) · \(s.overallConfidence.shortLabel.lowercased())")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(BoxFace.clearanceFaces.compactMap { f in
                        s.face(f).map { "\(short(f)) \(LengthFormat.clearance($0.distance, confidence: $0.confidence))" }
                    }.joined(separator: "  "))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                } else {
                    Text("Not measured").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func short(_ f: BoxFace) -> String {
        switch f {
        case .left: return "L"
        case .right: return "R"
        case .front: return "F"
        case .rear: return "B"
        case .top: return "T"
        case .bottom: return "—"
        }
    }
}

/// Side-by-side comparison of every saved placement in a space.
struct CompareView: View {
    let space: SavedSpace
    @EnvironmentObject private var catalog: CatalogStore

    private var rows: [(layout: String, placement: Placement)] {
        // Layouts saved by older versions can share placement ids.
        let lookup = Dictionary(space.allPlacements.map { ($0.placement.id, $0.layout.name) }, uniquingKeysWith: { first, _ in first })
        return PlacementRanking.rank(space.allPlacements.map(\.placement)).map { (lookup[$0.id] ?? "", $0) }
    }

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Text("Rank").bold()
                    Text("Placement").bold()
                    Text("Result").bold()
                    ForEach(BoxFace.clearanceFaces, id: \.self) { Text($0 == .top ? "Above" : $0.displayName).bold() }
                }
                .font(.caption)
                Divider()
                ForEach(Array(rows.enumerated()), id: \.element.placement.id) { index, row in
                    GridRow {
                        Text("\(index + 1)").font(.title3.weight(.bold)).foregroundStyle(index == 0 ? Theme.accent : .primary)
                        VStack(alignment: .leading) {
                            Text(row.layout).font(.subheadline.weight(.semibold))
                            Text(catalog.product(id: row.placement.productID)?.shortName ?? row.placement.productID)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let s = row.placement.snapshot {
                            Label(s.headline, systemImage: Theme.symbol(for: s.verdict))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.color(for: s.verdict))
                            ForEach(BoxFace.clearanceFaces, id: \.self) { f in
                                let v = s.face(f)
                                Text(LengthFormat.clearance(v?.distance, confidence: v?.confidence ?? .unavailable))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Theme.color(for: v?.confidence ?? .unavailable))
                            }
                        } else {
                            Text("Not measured").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Compare")
        .safeAreaInset(edge: .bottom) {
            Text("Ranked by fit, then confidence, then the tightest side clearance. Green = measured, amber = estimated.")
                .font(.caption2).foregroundStyle(.secondary).padding()
        }
    }
}
