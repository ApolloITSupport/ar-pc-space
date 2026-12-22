import Foundation
import SpaceCore

/// User preferences, persisted in UserDefaults.
@MainActor
final class SettingsStore: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var requirements: ClearanceRequirements { didSet { save() } }
    /// Real-world objects hide the virtual model where they are in front of it.
    @Published var occlusionEnabled: Bool { didSet { save() } }
    /// Show the LiDAR mesh as a wireframe.
    @Published var showMesh: Bool { didSet { save() } }
    /// Dimension lines and labels around the model.
    @Published var showDimensionGuides: Bool { didSet { save() } }
    /// Clearance lines from each face to the nearest obstruction.
    @Published var showClearanceGuides: Bool { didSet { save() } }
    /// Square products up with walls and snap them to wall gaps while moving.
    @Published var snappingEnabled: Bool { didSet { save() } }
    /// Judge the fit as if loose items on the desk were already gone.
    @Published var assumeCleared: Bool { didSet { save() } }

    private struct Stored: Codable {
        var requirements: ClearanceRequirements
        var occlusionEnabled: Bool
        var showMesh: Bool
        var showDimensionGuides: Bool
        var showClearanceGuides: Bool
        var snappingEnabled: Bool?
        var assumeCleared: Bool?
    }

    private static let key = "settings.v1"

    init() {
        let stored = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        requirements = stored?.requirements ?? .pcCaseDefault
        occlusionEnabled = stored?.occlusionEnabled ?? true
        showMesh = stored?.showMesh ?? false
        showDimensionGuides = stored?.showDimensionGuides ?? true
        showClearanceGuides = stored?.showClearanceGuides ?? true
        snappingEnabled = stored?.snappingEnabled ?? true
        assumeCleared = stored?.assumeCleared ?? true
    }

    private func save() {
        let s = Stored(requirements: requirements, occlusionEnabled: occlusionEnabled, showMesh: showMesh,
                       showDimensionGuides: showDimensionGuides, showClearanceGuides: showClearanceGuides,
                       snappingEnabled: snappingEnabled, assumeCleared: assumeCleared)
        if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: Self.key) }
    }

    func resetRequirements() { requirements = .pcCaseDefault }
}
