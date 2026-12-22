import Foundation
import ARKit
import SpaceCore

/// Persists saved spaces under Documents/Spaces/<uuid>/ (visible in the Files
/// app because UIFileSharingEnabled is on, so scans can be backed up).
@MainActor
final class SpaceStore: ObservableObject {
    @Published private(set) var spaces: [SavedSpace] = []
    @Published var lastError: String?

    private let fm = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    enum FileName {
        static let space = "space.json"
        static let roomModel = "room-model.json"
        static let capturedRoom = "captured-room.json"
        static let usdz = "room.usdz"
        static let worldMap = "world.arworldmap"
    }

    init() { reload() }

    var rootURL: URL {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("Spaces", isDirectory: true)
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    func directory(for id: UUID) -> URL {
        let url = rootURL.appendingPathComponent(id.uuidString, isDirectory: true)
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    func reload() {
        let dirs = (try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil)) ?? []
        spaces = dirs.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(FileName.space)) else { return nil }
            return try? decoder.decode(SavedSpace.self, from: data)
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func space(id: UUID) -> SavedSpace? { spaces.first { $0.id == id } }

    func save(_ space: SavedSpace) {
        var s = space
        s.updatedAt = Date()
        lastError = nil
        do {
            let data = try encoder.encode(s)
            try data.write(to: directory(for: s.id).appendingPathComponent(FileName.space), options: .atomic)
            if let i = spaces.firstIndex(where: { $0.id == s.id }) { spaces[i] = s } else { spaces.insert(s, at: 0) }
            spaces.sort { $0.updatedAt > $1.updatedAt }
        } catch {
            lastError = "Could not save space: \(error.localizedDescription)"
        }
    }

    func delete(_ space: SavedSpace) {
        try? fm.removeItem(at: rootURL.appendingPathComponent(space.id.uuidString, isDirectory: true))
        spaces.removeAll { $0.id == space.id }
    }

    // MARK: Room model

    func saveRoomModel(_ model: RoomModel, for id: UUID) throws {
        try encoder.encode(model).write(to: directory(for: id).appendingPathComponent(FileName.roomModel), options: .atomic)
    }

    func roomModel(for id: UUID) -> RoomModel? {
        guard let data = try? Data(contentsOf: directory(for: id).appendingPathComponent(FileName.roomModel)) else { return nil }
        return try? decoder.decode(RoomModel.self, from: data)
    }

    func usdzURL(for id: UUID) -> URL? {
        let url = directory(for: id).appendingPathComponent(FileName.usdz)
        return fm.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: World map (AR relocalisation)

    func saveWorldMap(_ map: ARWorldMap, for id: UUID) throws {
        let data = try NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true)
        try data.write(to: directory(for: id).appendingPathComponent(FileName.worldMap), options: .atomic)
    }

    func worldMap(for id: UUID) -> ARWorldMap? {
        guard let data = try? Data(contentsOf: directory(for: id).appendingPathComponent(FileName.worldMap)) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data)
    }

    // MARK: Layout helpers

    /// Adds or replaces a layout in a space and saves it.
    func upsert(layout: PlacementLayout, in spaceID: UUID) {
        guard var s = space(id: spaceID) else { return }
        var l = layout
        l.updatedAt = Date()
        if let i = s.layouts.firstIndex(where: { $0.id == l.id }) { s.layouts[i] = l } else { s.layouts.append(l) }
        save(s)
    }

    func deleteLayout(_ layoutID: UUID, in spaceID: UUID) {
        guard var s = space(id: spaceID) else { return }
        s.layouts.removeAll { $0.id == layoutID }
        save(s)
    }

    func rename(_ spaceID: UUID, to name: String) {
        guard var s = space(id: spaceID) else { return }
        s.name = name
        save(s)
    }
}
