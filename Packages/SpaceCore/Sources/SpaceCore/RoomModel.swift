import Foundation

/// A lightweight, platform-independent copy of a RoomPlan `CapturedRoom`,
/// in millimetres. Saved alongside the raw RoomPlan JSON so saved spaces can be
/// re-opened, rendered and measured without re-scanning.
public struct RoomModel: Codable, Sendable, Hashable {
    public enum ElementKind: String, Codable, Sendable {
        case wall, door, window, opening, floor, object
    }

    public struct Element: Codable, Sendable, Hashable, Identifiable {
        public var id: UUID
        public var kind: ElementKind
        /// RoomPlan category name, e.g. "table", "storage", "wall".
        public var category: String
        public var transform: RigidTransform
        /// Width (local X), height (local Y), depth (local Z), mm.
        public var dimensions: Vec3
        /// Optional polygon outline in the element's local space (mm) for
        /// non-rectangular surfaces (RoomPlan `polygonCorners`).
        public var polygon: [Vec3]?
        public var confidence: RoomConfidence

        public init(id: UUID = UUID(), kind: ElementKind, category: String, transform: RigidTransform,
                    dimensions: Vec3, polygon: [Vec3]? = nil, confidence: RoomConfidence) {
            self.id = id; self.kind = kind; self.category = category; self.transform = transform
            self.dimensions = dimensions; self.polygon = polygon; self.confidence = confidence
        }

        public var surfaceClass: SurfaceClass {
            switch kind {
            case .wall: return .wall
            case .door: return .door
            case .window: return .window
            case .opening: return .unclassified
            case .floor: return .floor
            case .object:
                switch category.lowercased() {
                case "table": return .table
                case "chair", "sofa", "bed": return .seat
                default: return .object
                }
            }
        }

        /// World-space triangles for rendering and measurement.
        public var triangles: [Triangle] {
            switch kind {
            case .object:
                let h = dimensions * 0.5
                return ObstacleMesh.boxTriangles { sx, sy, sz in
                    transform.apply(Vec3(sx * h.x, sy * h.y, sz * h.z))
                }
            case .wall, .door, .window, .opening, .floor:
                if let poly = polygon, poly.count >= 3 {
                    // Fan triangulation (RoomPlan polygons are convex in practice).
                    var tris: [Triangle] = []
                    let p0 = transform.apply(poly[0])
                    for i in 1..<(poly.count - 1) {
                        tris.append(Triangle(p0, transform.apply(poly[i]), transform.apply(poly[i + 1])))
                    }
                    return tris
                }
                // Rectangle in the local XY plane, centred at the origin.
                let w = dimensions.x / 2, hh = dimensions.y / 2
                let a = transform.apply(Vec3(-w, -hh, 0)), b = transform.apply(Vec3(w, -hh, 0))
                let c = transform.apply(Vec3(w, hh, 0)), d = transform.apply(Vec3(-w, hh, 0))
                return [Triangle(a, b, c), Triangle(a, c, d)]
            }
        }
    }

    public var elements: [Element]
    public var capturedAt: Date

    public init(elements: [Element], capturedAt: Date = Date()) {
        self.elements = elements
        self.capturedAt = capturedAt
    }

    public func count(of kind: ElementKind) -> Int { elements.filter { $0.kind == kind }.count }

    public var bounds: AABB {
        var b = AABB.empty
        for e in elements { for t in e.triangles { b.expand(t.bounds) } }
        return b
    }

    /// Obstacles for the clearance engine. Openings are not barriers.
    public func obstacles() -> [ObstacleMesh] {
        elements.filter { $0.kind != .opening }.map { e in
            ObstacleMesh(id: "room-\(e.id.uuidString)", source: .roomPlan(e.confidence),
                         triangles: e.triangles, surfaceClass: e.surfaceClass,
                         label: e.kind == .object ? e.category : nil)
        }
    }

    /// Lowest floor height, mm (used to put products on the floor by default).
    public var floorHeight: Double? {
        let floors = elements.filter { $0.kind == .floor }
        if !floors.isEmpty { return floors.map { $0.transform.translation.y }.min() }
        let walls = elements.filter { $0.kind == .wall }
        guard !walls.isEmpty else { return nil }
        return walls.map { $0.transform.translation.y - $0.dimensions.y / 2 }.min()
    }
}
