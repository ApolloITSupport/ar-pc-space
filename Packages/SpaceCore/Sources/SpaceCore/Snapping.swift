import Foundation

/// A detected wall used for snapping: a vertical plane, millimetres.
public struct SnapWall: Sendable, Hashable {
    public var id: String
    /// Any point on the wall (normally the centre of the detected plane).
    public var point: Vec3
    /// Horizontal unit normal. Either side; it is oriented towards the
    /// product when snapping.
    public var normal: Vec3
    /// Half the detected length of the wall along the floor.
    public var halfLength: Double

    public init(id: String, point: Vec3, normal: Vec3, halfLength: Double) {
        self.id = id
        self.point = point
        let flat = Vec3(normal.x, 0, normal.z)
        self.normal = flat.length > 1e-9 ? flat.normalized : Vec3(0, 0, 1)
        self.halfLength = halfLength
    }

    /// Yaw at which a product's local +Z (its front) points along `normal`.
    var yawAlongNormal: Double { atan2(normal.x, normal.z) }
}

/// What a snap did, for haptics and on-screen feedback.
public struct SnapResult: Sendable, Equatable {
    public struct FaceSnap: Sendable, Equatable {
        public var face: BoxFace
        public var wallID: String
        /// Gap between the face and the wall after snapping.
        public var gap: Millimetres
    }

    public var pose: Pose
    /// The yaw was squared up with a wall.
    public var yawSnapped: Bool
    public var faces: [FaceSnap]

    public var didSnap: Bool { yawSnapped || !faces.isEmpty }
}

/// Snaps a product's pose to nearby walls: squares its rotation with the
/// wall, and pulls a face to the wall's gap target (flush, or the face's
/// required clearance) when it is dragged close to one.
///
/// Pure geometry on detected planes, so the same snapping is unit-tested
/// without a device.
public struct PlacementSnapper: Sendable {
    /// Rotation within this of a wall-square orientation snaps to it.
    public var yawThreshold: Double = 5 * .pi / 180
    /// A face within this of a gap target snaps to it.
    public var distanceThreshold: Millimetres = 40
    /// Walls further than this from the nearest face do not affect rotation.
    public var yawInfluenceRange: Millimetres = 800
    /// A face must be within this angle of facing the wall to snap to it.
    public var faceAlignmentTolerance: Double = 3 * .pi / 180
    /// How far past a wall's detected ends it still counts.
    public var lateralMargin: Millimetres = 300

    public init() {}

    /// Snaps yaw only (used while rotating).
    public func snapYaw(_ pose: Pose, dimensions: Dimensions, walls: [SnapWall]) -> (pose: Pose, snapped: Bool) {
        let box = OrientedBox(pose: pose, dimensions: dimensions)
        let maxHalf = max(dimensions.width, dimensions.depth) / 2
        var best: (delta: Double, yaw: Double, distance: Double)?
        for wall in walls {
            guard let (distance, _) = orientedDistance(of: box.center, to: wall),
                  distance - maxHalf <= yawInfluenceRange else { continue }
            let target = nearestSquareYaw(to: pose.yaw, base: wall.yawAlongNormal)
            let delta = abs(Self.angleDifference(pose.yaw, target))
            guard delta <= yawThreshold else { continue }
            // Prefer the nearest wall; it is the one the user is lining up with.
            if best == nil || distance < best!.distance { best = (delta, target, distance) }
        }
        guard let best else { return (pose, false) }
        var snapped = pose
        snapped.yaw = best.yaw
        return (snapped.normalized, true)
    }

    /// Snaps yaw and then position (used while moving).
    public func snap(_ pose: Pose, dimensions: Dimensions, walls: [SnapWall],
                     requirements: ClearanceRequirements) -> SnapResult {
        let (yawPose, yawSnapped) = snapYaw(pose, dimensions: dimensions, walls: walls)
        var result = SnapResult(pose: yawPose, yawSnapped: yawSnapped, faces: [])

        struct Candidate { var face: BoxFace; var wall: SnapWall; var normal: Vec3; var delta: Double; var gap: Double }
        var candidates: [Candidate] = []
        let box = OrientedBox(pose: yawPose, dimensions: dimensions)
        for face in BoxFace.horizontalFaces {
            let faceNormal = box.worldNormal(of: face)
            let halfExtent = (face == .left || face == .right) ? dimensions.width / 2 : dimensions.depth / 2
            for wall in walls {
                guard let (centreDistance, n) = orientedDistance(of: box.center, to: wall) else { continue }
                // The face must point at the wall (opposite to the wall's room-side normal).
                guard faceNormal.dot(n) <= -cos(faceAlignmentTolerance) else { continue }
                let gap = centreDistance - halfExtent
                let targets = [0, requirements.value(for: face)]
                guard let target = targets.min(by: { abs(gap - $0) < abs(gap - $1) }),
                      abs(gap - target) <= distanceThreshold else { continue }
                candidates.append(Candidate(face: face, wall: wall, normal: n, delta: target - gap, gap: target))
            }
        }
        // Apply the smallest moves first; at most one per direction, so a
        // corner snaps on both walls but opposite walls never fight.
        var position = yawPose.position
        var used: [Vec3] = []
        for c in candidates.sorted(by: { abs($0.delta) < abs($1.delta) }) {
            guard !used.contains(where: { abs($0.dot(c.normal)) > 0.5 }) else { continue }
            position = position + c.normal * c.delta
            used.append(c.normal)
            result.faces.append(.init(face: c.face, wallID: c.wall.id, gap: c.gap))
        }
        result.pose.position = position
        return result
    }

    /// Distance from a point to the wall plane, with the wall normal turned
    /// to face the point; nil when the point is beside the wall's extent.
    func orientedDistance(of point: Vec3, to wall: SnapWall) -> (Double, Vec3)? {
        let offset = Vec3(point.x - wall.point.x, 0, point.z - wall.point.z)
        var n = wall.normal
        var d = offset.dot(n)
        if d < 0 { n = n * -1; d = -d }
        let lateral = (offset - n * offset.dot(n)).length
        guard lateral <= wall.halfLength + lateralMargin else { return nil }
        return (d, n)
    }

    /// The orientation base + k·90° nearest to `yaw`.
    func nearestSquareYaw(to yaw: Double, base: Double) -> Double {
        let quarter = Double.pi / 2
        let k = (Self.angleDifference(yaw, base) / quarter).rounded()
        return base + k * quarter
    }

    /// Signed smallest difference a − b, in (−π, π].
    static func angleDifference(_ a: Double, _ b: Double) -> Double {
        var d = (a - b).truncatingRemainder(dividingBy: 2 * .pi)
        if d <= -.pi { d += 2 * .pi }
        if d > .pi { d -= 2 * .pi }
        return d
    }
}
