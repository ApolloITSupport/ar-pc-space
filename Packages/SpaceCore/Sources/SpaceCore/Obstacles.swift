import Foundation

/// What a piece of real-world geometry is believed to be.
/// Mirrors `ARMeshClassification` plus RoomPlan categories.
public enum SurfaceClass: String, Codable, Sendable, Hashable, CaseIterable {
    case wall, floor, ceiling, table, seat, door, window, object, unclassified, virtualItem

    public var displayName: String {
        switch self {
        case .wall: return "Wall"
        case .floor: return "Floor"
        case .ceiling: return "Ceiling"
        case .table: return "Desk / table"
        case .seat: return "Seat"
        case .door: return "Door"
        case .window: return "Window"
        case .object: return "Object"
        case .unclassified: return "Surface"
        case .virtualItem: return "Placed item"
        }
    }

    /// Walls and wall-like boundaries.
    public var isWallLike: Bool { self == .wall || self == .door || self == .window }
    /// Anything that is not structure (wall/floor/ceiling).
    public var isObjectLike: Bool {
        switch self {
        case .table, .seat, .object, .unclassified, .virtualItem: return true
        default: return false
        }
    }
}

/// RoomPlan's confidence for a detected element.
public enum RoomConfidence: String, Codable, Sendable, Hashable {
    case high, medium, low
}

/// Where geometry came from. This drives whether a value derived from it can
/// be shown as *measured* or only as *estimated*.
public enum ObstacleSource: Hashable, Sendable, Codable {
    /// Live LiDAR scene-reconstruction mesh (ARKit `ARMeshAnchor`).
    case lidarMesh
    /// A plane ARKit fitted to LiDAR data (e.g. a wall). Flatter and less
    /// noisy than the raw mesh, so preferred where it agrees with the mesh.
    case plane
    /// A RoomPlan parametric element (walls are planes, furniture is boxes).
    case roomPlan(RoomConfidence)
    /// Another virtual product placed by the user.
    case virtualItem(UUID)

    public var isMeasuredSensorData: Bool {
        switch self {
        case .lidarMesh, .plane: return true
        default: return false
        }
    }

    public var displayName: String {
        switch self {
        case .lidarMesh: return "LiDAR mesh"
        case .plane: return "LiDAR plane"
        case .roomPlan(let c): return "Room scan (\(c.rawValue) confidence)"
        case .virtualItem: return "Placed item"
        }
    }
}

/// A batch of triangles from one source (e.g. one ARMeshAnchor or one RoomPlan
/// element) in world millimetres.
public struct ObstacleMesh: Sendable {
    public let id: String
    public let source: ObstacleSource
    public let triangles: [Triangle]
    /// One class per triangle (same count as `triangles`).
    public let classes: [SurfaceClass]
    /// Optional human label, e.g. "storage" for a RoomPlan object.
    public let label: String?
    public let bounds: AABB

    public init(id: String, source: ObstacleSource, triangles: [Triangle], classes: [SurfaceClass], label: String? = nil) {
        precondition(triangles.count == classes.count, "One class per triangle")
        self.id = id
        self.source = source
        self.triangles = triangles
        self.classes = classes
        self.label = label
        var b = AABB.empty
        for t in triangles { b.expand(t.bounds) }
        self.bounds = b
    }

    public init(id: String, source: ObstacleSource, triangles: [Triangle], surfaceClass: SurfaceClass, label: String? = nil) {
        self.init(id: id, source: source, triangles: triangles,
                  classes: Array(repeating: surfaceClass, count: triangles.count), label: label)
    }

    /// The 12 triangles of an oriented box, e.g. another placed product.
    public static func box(_ box: OrientedBox, id: String, source: ObstacleSource, surfaceClass: SurfaceClass, label: String? = nil) -> ObstacleMesh {
        let h = box.halfExtents
        func p(_ sx: Double, _ sy: Double, _ sz: Double) -> Vec3 {
            box.toWorld(boxLocal: Vec3(sx * h.x, sy * h.y, sz * h.z))
        }
        let tris = boxTriangles(p)
        return ObstacleMesh(id: id, source: source, triangles: tris, surfaceClass: surfaceClass, label: label)
    }

    /// Triangulates a box given a corner function taking signs (±1, ±1, ±1).
    public static func boxTriangles(_ p: (Double, Double, Double) -> Vec3) -> [Triangle] {
        let c000 = p(-1, -1, -1), c100 = p(1, -1, -1), c010 = p(-1, 1, -1), c110 = p(1, 1, -1)
        let c001 = p(-1, -1, 1), c101 = p(1, -1, 1), c011 = p(-1, 1, 1), c111 = p(1, 1, 1)
        return [
            // -Z
            Triangle(c000, c010, c110), Triangle(c000, c110, c100),
            // +Z
            Triangle(c001, c101, c111), Triangle(c001, c111, c011),
            // -X
            Triangle(c000, c001, c011), Triangle(c000, c011, c010),
            // +X
            Triangle(c100, c110, c111), Triangle(c100, c111, c101),
            // -Y
            Triangle(c000, c100, c101), Triangle(c000, c101, c001),
            // +Y
            Triangle(c010, c011, c111), Triangle(c010, c111, c110),
        ]
    }
}

/// Result of casting a ray into a set of obstacle meshes.
public struct ObstacleHit: Sendable {
    public let distance: Double
    public let point: Vec3
    public let normal: Vec3
    public let surfaceClass: SurfaceClass
    public let source: ObstacleSource
    public let label: String?
}

public enum ObstacleRaycaster {
    /// Nearest hit along `ray` within `maxDistance`, or nil.
    ///
    /// `minIncidenceCosine` ignores triangles the ray only grazes (|cos| of
    /// the angle between ray and surface normal below the threshold). Grazing
    /// hits on noisy LiDAR surfaces, such as a bumpy floor under a horizontal
    /// ray, are not real obstructions.
    public static func cast(_ ray: Ray, into meshes: [ObstacleMesh], maxDistance: Double,
                            minIncidenceCosine: Double = 0) -> ObstacleHit? {
        var best: ObstacleHit?
        var bestT = maxDistance
        for mesh in meshes {
            guard !mesh.triangles.isEmpty,
                  let entry = mesh.bounds.expanded(by: 1).intersect(ray, maxDistance: bestT),
                  entry <= bestT else { continue }
            for (i, tri) in mesh.triangles.enumerated() {
                if let t = tri.intersect(ray, maxDistance: bestT) {
                    let normal = tri.normal
                    if minIncidenceCosine > 0, abs(normal.dot(ray.direction)) < minIncidenceCosine { continue }
                    bestT = t
                    best = ObstacleHit(distance: t, point: ray.point(at: t), normal: normal,
                                       surfaceClass: mesh.classes[i], source: mesh.source, label: mesh.label)
                }
            }
        }
        return best
    }
}
