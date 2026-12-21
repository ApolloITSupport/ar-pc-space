import ARKit

/// User-facing summary of ARKit tracking quality. Measurements are only shown
/// as reliable while `isReliable` is true.
struct TrackingStatus: Equatable {
    enum Level: Equatable { case good, limited, unavailable }

    var level: Level
    var title: String
    var detail: String?

    var isReliable: Bool { level == .good }

    static let initial = TrackingStatus(level: .unavailable, title: "Starting AR…", detail: nil)

    init(level: Level, title: String, detail: String?) {
        self.level = level
        self.title = title
        self.detail = detail
    }

    init(_ state: ARCamera.TrackingState) {
        switch state {
        case .normal:
            self.init(level: .good, title: "Tracking good", detail: nil)
        case .notAvailable:
            self.init(level: .unavailable, title: "Tracking unavailable", detail: "Measurements paused.")
        case .limited(let reason):
            switch reason {
            case .initializing:
                self.init(level: .limited, title: "Initialising", detail: "Move the phone slowly to scan the room.")
            case .excessiveMotion:
                self.init(level: .limited, title: "Moving too fast", detail: "Slow down: measurements paused.")
            case .insufficientFeatures:
                self.init(level: .limited, title: "Not enough detail", detail: "Add light or point at textured surfaces.")
            case .relocalizing:
                self.init(level: .limited, title: "Relocalising", detail: "Point the phone at the area you scanned before.")
            @unknown default:
                self.init(level: .limited, title: "Tracking limited", detail: "Measurements paused.")
            }
        }
    }
}

extension ARFrame.WorldMappingStatus {
    var displayName: String {
        switch self {
        case .notAvailable: return "Map: none"
        case .limited: return "Map: limited"
        case .extending: return "Map: extending"
        case .mapped: return "Map: good"
        @unknown default: return "Map: unknown"
        }
    }

    /// Whether a saved world map is likely to relocalise later.
    var isGoodForSaving: Bool { self == .mapped || self == .extending }
}
