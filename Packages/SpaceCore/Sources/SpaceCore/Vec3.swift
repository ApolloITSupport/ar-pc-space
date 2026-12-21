import Foundation

/// All internal lengths in SpaceCore are millimetres.
public typealias Millimetres = Double

/// A 3D vector in millimetres (or a unit direction).
///
/// SpaceCore deliberately does not use `simd`, which is unavailable on Linux.
/// The iOS app converts between `Vec3` (mm, Double) and `SIMD3<Float>`
/// (metres, ARKit/RealityKit) at a single boundary (`SIMDBridging.swift`).
///
/// Coordinate convention (same as ARKit): right-handed, +Y up, gravity aligned.
public struct Vec3: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(_ x: Double, _ y: Double, _ z: Double) {
        self.x = x; self.y = y; self.z = z
    }

    public init(x: Double, y: Double, z: Double) {
        self.init(x, y, z)
    }

    public static let zero = Vec3(0, 0, 0)
    public static let unitX = Vec3(1, 0, 0)
    public static let unitY = Vec3(0, 1, 0)
    public static let unitZ = Vec3(0, 0, 1)

    public static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func * (a: Vec3, s: Double) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    public static func * (s: Double, a: Vec3) -> Vec3 { a * s }
    public static func / (a: Vec3, s: Double) -> Vec3 { Vec3(a.x / s, a.y / s, a.z / s) }
    public static prefix func - (a: Vec3) -> Vec3 { Vec3(-a.x, -a.y, -a.z) }
    public static func += (a: inout Vec3, b: Vec3) { a = a + b }
    public static func -= (a: inout Vec3, b: Vec3) { a = a - b }

    public func dot(_ o: Vec3) -> Double { x * o.x + y * o.y + z * o.z }
    public func cross(_ o: Vec3) -> Vec3 {
        Vec3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x)
    }
    public var lengthSquared: Double { dot(self) }
    public var length: Double { lengthSquared.squareRoot() }
    public var normalized: Vec3 {
        let l = length
        return l > 0 ? self / l : .zero
    }
    public func distance(to o: Vec3) -> Double { (self - o).length }

    public static func min(_ a: Vec3, _ b: Vec3) -> Vec3 {
        Vec3(Swift.min(a.x, b.x), Swift.min(a.y, b.y), Swift.min(a.z, b.z))
    }
    public static func max(_ a: Vec3, _ b: Vec3) -> Vec3 {
        Vec3(Swift.max(a.x, b.x), Swift.max(a.y, b.y), Swift.max(a.z, b.z))
    }

    /// Component access by axis index (0 = x, 1 = y, 2 = z).
    public subscript(axis: Int) -> Double {
        get { axis == 0 ? x : (axis == 1 ? y : z) }
        set {
            switch axis {
            case 0: x = newValue
            case 1: y = newValue
            default: z = newValue
            }
        }
    }

    public func isApproximatelyEqual(to o: Vec3, tolerance: Double = 1e-6) -> Bool {
        abs(x - o.x) <= tolerance && abs(y - o.y) <= tolerance && abs(z - o.z) <= tolerance
    }
}

// Encoded compactly as a JSON array `[x, y, z]` so product files stay readable.
extension Vec3: Codable {
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        let x = try c.decode(Double.self)
        let y = try c.decode(Double.self)
        let z = try c.decode(Double.self)
        self.init(x, y, z)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(x)
        try c.encode(y)
        try c.encode(z)
    }
}

extension Vec3: CustomStringConvertible {
    public var description: String {
        String(format: "(%.1f, %.1f, %.1f) mm", x, y, z)
    }
}
