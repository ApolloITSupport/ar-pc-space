import Foundation

// MARK: - Axis-aligned bounding box

public struct AABB: Hashable, Sendable, Codable {
    public var min: Vec3
    public var max: Vec3

    public init(min: Vec3, max: Vec3) {
        self.min = min
        self.max = max
    }

    /// An "empty" box that any `expand` call will replace.
    public static let empty = AABB(
        min: Vec3(.infinity, .infinity, .infinity),
        max: Vec3(-.infinity, -.infinity, -.infinity)
    )

    public var isEmpty: Bool { min.x > max.x || min.y > max.y || min.z > max.z }
    public var size: Vec3 { isEmpty ? .zero : max - min }
    public var center: Vec3 { (min + max) * 0.5 }

    public mutating func expand(_ p: Vec3) {
        min = Vec3.min(min, p)
        max = Vec3.max(max, p)
    }

    public mutating func expand(_ b: AABB) {
        guard !b.isEmpty else { return }
        expand(b.min)
        expand(b.max)
    }

    public func expanded(by margin: Double) -> AABB {
        AABB(min: min - Vec3(margin, margin, margin), max: max + Vec3(margin, margin, margin))
    }

    public func contains(_ p: Vec3, tolerance: Double = 0) -> Bool {
        p.x >= min.x - tolerance && p.x <= max.x + tolerance &&
        p.y >= min.y - tolerance && p.y <= max.y + tolerance &&
        p.z >= min.z - tolerance && p.z <= max.z + tolerance
    }

    public func intersects(_ o: AABB) -> Bool {
        !(o.min.x > max.x || o.max.x < min.x ||
          o.min.y > max.y || o.max.y < min.y ||
          o.min.z > max.z || o.max.z < min.z)
    }

    /// Slab test. Returns the entry distance along the ray if the ray hits the
    /// box within `maxDistance` (0 when the origin is inside).
    public func intersect(_ ray: Ray, maxDistance: Double) -> Double? {
        var tMin = 0.0
        var tMax = maxDistance
        for axis in 0..<3 {
            let o = ray.origin[axis]
            let d = ray.direction[axis]
            let lo = min[axis]
            let hi = max[axis]
            if abs(d) < 1e-12 {
                if o < lo || o > hi { return nil }
            } else {
                var t1 = (lo - o) / d
                var t2 = (hi - o) / d
                if t1 > t2 { swap(&t1, &t2) }
                tMin = Swift.max(tMin, t1)
                tMax = Swift.min(tMax, t2)
                if tMin > tMax { return nil }
            }
        }
        return tMin
    }
}

// MARK: - Ray & triangle

public struct Ray: Sendable {
    public var origin: Vec3
    /// Unit direction.
    public var direction: Vec3

    public init(origin: Vec3, direction: Vec3) {
        self.origin = origin
        self.direction = direction.normalized
    }

    public func point(at t: Double) -> Vec3 { origin + direction * t }
}

public struct Triangle: Hashable, Sendable, Codable {
    public var a: Vec3
    public var b: Vec3
    public var c: Vec3

    public init(_ a: Vec3, _ b: Vec3, _ c: Vec3) {
        self.a = a; self.b = b; self.c = c
    }

    public var normal: Vec3 { (b - a).cross(c - a).normalized }
    public var area: Double { (b - a).cross(c - a).length * 0.5 }

    public var bounds: AABB {
        var box = AABB.empty
        box.expand(a); box.expand(b); box.expand(c)
        return box
    }

    /// Möller–Trumbore ray/triangle intersection (double sided).
    /// Returns the hit distance along the ray, if any.
    public func intersect(_ ray: Ray, maxDistance: Double) -> Double? {
        let e1 = b - a
        let e2 = c - a
        let p = ray.direction.cross(e2)
        let det = e1.dot(p)
        if abs(det) < 1e-12 { return nil }
        let invDet = 1.0 / det
        let s = ray.origin - a
        let u = s.dot(p) * invDet
        if u < 0 || u > 1 { return nil }
        let q = s.cross(e1)
        let v = ray.direction.dot(q) * invDet
        if v < 0 || u + v > 1 { return nil }
        let t = e2.dot(q) * invDet
        return (t >= 0 && t <= maxDistance) ? t : nil
    }

    /// Separating-axis test against an axis-aligned box centred at the origin
    /// with the given half extents (Akenine-Möller). The triangle must already be
    /// expressed in the box's local frame.
    public func overlapsCenteredBox(halfExtents h: Vec3) -> Bool {
        let v0 = a, v1 = b, v2 = c
        let f0 = v1 - v0, f1 = v2 - v1, f2 = v0 - v2
        let axesU = [Vec3.unitX, Vec3.unitY, Vec3.unitZ]

        // 9 cross-product axes.
        for u in axesU {
            for f in [f0, f1, f2] {
                let axis = u.cross(f)
                if axis.lengthSquared < 1e-18 { continue }
                let p0 = v0.dot(axis), p1 = v1.dot(axis), p2 = v2.dot(axis)
                let r = h.x * abs(axesU[0].dot(axis)) + h.y * abs(axesU[1].dot(axis)) + h.z * abs(axesU[2].dot(axis))
                if Swift.max(p0, p1, p2) < -r || Swift.min(p0, p1, p2) > r { return false }
            }
        }
        // 3 box face normals.
        for axis in 0..<3 {
            let lo = Swift.min(v0[axis], v1[axis], v2[axis])
            let hi = Swift.max(v0[axis], v1[axis], v2[axis])
            if lo > h[axis] || hi < -h[axis] { return false }
        }
        // Triangle normal.
        let n = f0.cross(f1)
        if n.lengthSquared > 1e-18 {
            let d = n.dot(v0)
            let r = h.x * abs(n.x) + h.y * abs(n.y) + h.z * abs(n.z)
            if abs(d) > r { return false }
        }
        return true
    }
}

// MARK: - Pose of an upright object

/// Pose of an upright object standing on a surface.
///
/// Products are only ever rotated about the gravity (Y) axis: a PC case never
/// needs to be tilted, and restricting rotation prevents accidental tilting
/// gestures. `position` is the centre of the object's footprint (its bottom
/// face), in world millimetres.
public struct Pose: Hashable, Sendable, Codable {
    public var position: Vec3
    /// Rotation about +Y in radians (counter-clockwise seen from above).
    public var yaw: Double

    public init(position: Vec3, yaw: Double = 0) {
        self.position = position
        self.yaw = yaw
    }

    /// Rotates a vector from local to world orientation (no translation).
    public func rotate(_ v: Vec3) -> Vec3 {
        let c = cos(yaw), s = sin(yaw)
        return Vec3(c * v.x + s * v.z, v.y, -s * v.x + c * v.z)
    }

    /// Rotates a vector from world to local orientation (no translation).
    public func inverseRotate(_ v: Vec3) -> Vec3 {
        let c = cos(yaw), s = sin(yaw)
        return Vec3(c * v.x - s * v.z, v.y, s * v.x + c * v.z)
    }

    /// Local (relative to footprint centre) → world.
    public func toWorld(_ local: Vec3) -> Vec3 { position + rotate(local) }
    /// World → local (relative to footprint centre).
    public func toLocal(_ world: Vec3) -> Vec3 { inverseRotate(world - position) }

    /// Normalises yaw into (-π, π].
    public var normalized: Pose {
        var y = yaw.truncatingRemainder(dividingBy: 2 * .pi)
        if y <= -.pi { y += 2 * .pi }
        if y > .pi { y -= 2 * .pi }
        return Pose(position: position, yaw: y)
    }
}

// MARK: - Product dimensions & oriented box

/// Physical outer envelope of a product, millimetres.
public struct Dimensions: Hashable, Sendable, Codable {
    /// Side-to-side, local X.
    public var width: Millimetres
    /// Floor to top, local Y.
    public var height: Millimetres
    /// Front to back, local Z.
    public var depth: Millimetres

    public init(width: Millimetres, height: Millimetres, depth: Millimetres) {
        self.width = width; self.height = height; self.depth = depth
    }

    public var halfExtents: Vec3 { Vec3(width / 2, height / 2, depth / 2) }
    public var volumeLitres: Double { width * height * depth / 1_000_000 }
    public var footprintAreaCm2: Double { width * depth / 100 }
}

/// Faces of an upright box in its local frame.
///
/// Local frame: +X = the product's right-hand side as seen from the front,
/// +Y = up, +Z = the front panel. (The "left side" glass panel of a typical
/// case is therefore at -X.)
public enum BoxFace: String, CaseIterable, Codable, Sendable, Hashable {
    case left, right, front, rear, top, bottom

    public var localNormal: Vec3 {
        switch self {
        case .left: return Vec3(-1, 0, 0)
        case .right: return Vec3(1, 0, 0)
        case .front: return Vec3(0, 0, 1)
        case .rear: return Vec3(0, 0, -1)
        case .top: return Vec3(0, 1, 0)
        case .bottom: return Vec3(0, -1, 0)
        }
    }

    public var displayName: String {
        switch self {
        case .left: return "Left side"
        case .right: return "Right side"
        case .front: return "Front"
        case .rear: return "Rear"
        case .top: return "Above"
        case .bottom: return "Below"
        }
    }

    /// Faces whose clearance is measured (everything but the supporting face).
    public static let clearanceFaces: [BoxFace] = [.left, .right, .front, .rear, .top]
    public static let horizontalFaces: [BoxFace] = [.left, .right, .front, .rear]
}

/// A yaw-rotated box: the space a product occupies in the world.
public struct OrientedBox: Hashable, Sendable {
    public var pose: Pose
    public var dimensions: Dimensions

    public init(pose: Pose, dimensions: Dimensions) {
        self.pose = pose
        self.dimensions = dimensions
    }

    public var halfExtents: Vec3 { dimensions.halfExtents }
    /// World-space centre of the box.
    public var center: Vec3 { pose.toWorld(Vec3(0, dimensions.height / 2, 0)) }

    /// Box-centred local coordinates of a world point.
    public func toBoxLocal(_ world: Vec3) -> Vec3 {
        pose.toLocal(world) - Vec3(0, dimensions.height / 2, 0)
    }

    public func toWorld(boxLocal: Vec3) -> Vec3 {
        pose.toWorld(boxLocal + Vec3(0, dimensions.height / 2, 0))
    }

    public func worldNormal(of face: BoxFace) -> Vec3 { pose.rotate(face.localNormal) }

    public var corners: [Vec3] {
        let h = halfExtents
        var result: [Vec3] = []
        for sx in [-1.0, 1.0] { for sy in [-1.0, 1.0] { for sz in [-1.0, 1.0] {
            result.append(toWorld(boxLocal: Vec3(sx * h.x, sy * h.y, sz * h.z)))
        } } }
        return result
    }

    public var worldBounds: AABB {
        var b = AABB.empty
        for c in corners { b.expand(c) }
        return b
    }

    public func contains(_ world: Vec3, tolerance: Double = 0) -> Bool {
        let p = toBoxLocal(world)
        let h = halfExtents
        return abs(p.x) <= h.x + tolerance && abs(p.y) <= h.y + tolerance && abs(p.z) <= h.z + tolerance
    }

    /// Box-local centre of a face.
    public func faceCenterLocal(_ face: BoxFace) -> Vec3 {
        let n = face.localNormal
        let h = halfExtents
        return Vec3(n.x * h.x, n.y * h.y, n.z * h.z)
    }

    /// Evenly spaced sample points on a face (box-local), inset from the edges.
    /// `bottomInset` (if given) replaces `inset` at the bottom edge of
    /// vertical faces, keeping samples clear of the supporting surface.
    public func faceSamplesLocal(_ face: BoxFace, perAxis: Int, inset: Double, bottomInset: Double? = nil) -> [Vec3] {
        let n = face.localNormal
        let h = halfExtents
        // The two in-plane axes.
        let axes: (Int, Int)
        switch face {
        case .left, .right: axes = (2, 1)
        case .front, .rear: axes = (0, 1)
        case .top, .bottom: axes = (0, 2)
        }
        let count = Swift.max(1, perAxis)
        var samples: [Vec3] = []
        for i in 0..<count {
            for j in 0..<count {
                var p = Vec3(n.x * h.x, n.y * h.y, n.z * h.z)
                let t0 = count == 1 ? 0.5 : Double(i) / Double(count - 1)
                let t1 = count == 1 ? 0.5 : Double(j) / Double(count - 1)
                let lo0 = -h[axes.0] + inset, hi0 = h[axes.0] - inset
                // axes.1 is Y for vertical faces: apply the bottom inset there.
                let bottom = (axes.1 == 1 ? (bottomInset ?? inset) : inset)
                let lo1 = -h[axes.1] + bottom, hi1 = h[axes.1] - inset
                p[axes.0] = lo0 <= hi0 ? lo0 + (hi0 - lo0) * t0 : 0
                p[axes.1] = lo1 <= hi1 ? lo1 + (hi1 - lo1) * t1 : (lo1 + hi1) / 2
                samples.append(p)
            }
        }
        return samples
    }
}

// MARK: - Rigid transform (column-major 4×4, translation in mm)

/// A general rigid transform used to store RoomPlan geometry. Rotation is a
/// 3×3 matrix (columns), translation is millimetres.
public struct RigidTransform: Hashable, Sendable, Codable {
    public var column0: Vec3
    public var column1: Vec3
    public var column2: Vec3
    public var translation: Vec3

    public init(column0: Vec3, column1: Vec3, column2: Vec3, translation: Vec3) {
        self.column0 = column0
        self.column1 = column1
        self.column2 = column2
        self.translation = translation
    }

    public static let identity = RigidTransform(column0: .unitX, column1: .unitY, column2: .unitZ, translation: .zero)

    public func apply(_ p: Vec3) -> Vec3 {
        column0 * p.x + column1 * p.y + column2 * p.z + translation
    }

    public func applyDirection(_ d: Vec3) -> Vec3 {
        column0 * d.x + column1 * d.y + column2 * d.z
    }
}
