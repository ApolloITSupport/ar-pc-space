import Foundation

/// Compact record of the clearance result at the moment a placement was saved,
/// so different placements can be compared later without re-measuring.
public struct ClearanceSnapshot: Codable, Sendable, Hashable {
    public struct Face: Codable, Sendable, Hashable {
        public var face: BoxFace
        public var distance: Millimetres?
        public var confidence: MeasurementConfidence
    }

    public var faces: [Face]
    public var verdict: FitVerdict
    public var headline: String
    public var overallConfidence: MeasurementConfidence
    public var capturedAt: Date

    public init(report: ClearanceReport, assessment: FitAssessment, capturedAt: Date = Date()) {
        faces = report.faces.map { Face(face: $0.face, distance: $0.distance, confidence: $0.confidence) }
        verdict = assessment.verdict
        headline = assessment.headline
        overallConfidence = assessment.confidence
        self.capturedAt = capturedAt
    }

    public func face(_ f: BoxFace) -> Face? { faces.first { $0.face == f } }

    /// Smallest horizontal clearance (used to rank placements).
    public var tightestHorizontal: Millimetres? {
        faces.filter { BoxFace.horizontalFaces.contains($0.face) }.compactMap(\.distance).min()
    }
}

/// One product placed at a pose, in the coordinate space of its saved space.
public struct Placement: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var productID: String
    public var pose: Pose
    public var label: String
    public var createdAt: Date
    public var snapshot: ClearanceSnapshot?

    public init(id: UUID = UUID(), productID: String, pose: Pose, label: String,
                createdAt: Date = Date(), snapshot: ClearanceSnapshot? = nil) {
        self.id = id; self.productID = productID; self.pose = pose; self.label = label
        self.createdAt = createdAt; self.snapshot = snapshot
    }
}

/// A named arrangement of placements (e.g. "Under desk, left").
public struct PlacementLayout: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var placements: [Placement]
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, placements: [Placement] = [], createdAt: Date = Date()) {
        self.id = id; self.name = name; self.placements = placements
        self.createdAt = createdAt; self.updatedAt = createdAt
    }
}

/// A scanned environment. Files on disk (see SpaceStore in the app):
///   space.json            this struct
///   room-model.json       RoomModel (if scanned with RoomPlan)
///   captured-room.json    raw RoomPlan CapturedRoom (archival)
///   room.usdz             RoomPlan USDZ export
///   world.arworldmap      ARKit world map for relocalisation
public struct SavedSpace: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date
    public var hasRoomModel: Bool
    public var hasWorldMap: Bool
    public var hasUSDZ: Bool
    public var summary: String?
    public var layouts: [PlacementLayout]

    public init(id: UUID = UUID(), name: String, createdAt: Date = Date(), hasRoomModel: Bool = false,
                hasWorldMap: Bool = false, hasUSDZ: Bool = false, summary: String? = nil, layouts: [PlacementLayout] = []) {
        self.id = id; self.name = name; self.createdAt = createdAt; self.updatedAt = createdAt
        self.hasRoomModel = hasRoomModel; self.hasWorldMap = hasWorldMap; self.hasUSDZ = hasUSDZ
        self.summary = summary; self.layouts = layouts
    }

    public var allPlacements: [(layout: PlacementLayout, placement: Placement)] {
        layouts.flatMap { l in l.placements.map { (l, $0) } }
    }
}

public enum PlacementRanking {
    /// Orders placements best-first: verdict, then confidence, then the
    /// tightest horizontal clearance (larger is better).
    public static func rank(_ items: [Placement]) -> [Placement] {
        func verdictScore(_ v: FitVerdict?) -> Int {
            switch v {
            case .fits: return 0
            case .tight: return 1
            case .unknown, .none: return 2
            case .doesNotFit: return 3
            }
        }
        return items.sorted { a, b in
            let va = verdictScore(a.snapshot?.verdict), vb = verdictScore(b.snapshot?.verdict)
            if va != vb { return va < vb }
            let ca = a.snapshot?.overallConfidence ?? .unavailable, cb = b.snapshot?.overallConfidence ?? .unavailable
            if ca != cb { return ca < cb }
            return (a.snapshot?.tightestHorizontal ?? -1) > (b.snapshot?.tightestHorizontal ?? -1)
        }
    }
}
