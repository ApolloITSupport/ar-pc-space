import Foundation
import simd
import SpaceCore

// The single boundary between SpaceCore (Double, millimetres) and
// ARKit / RealityKit (Float, metres). Keep all unit conversion here.

extension Vec3 {
    /// From an ARKit/RealityKit position in metres.
    init(metres v: SIMD3<Float>) {
        self.init(Double(v.x) * 1000, Double(v.y) * 1000, Double(v.z) * 1000)
    }

    /// To an ARKit/RealityKit position in metres.
    var metres: SIMD3<Float> {
        SIMD3<Float>(Float(x / 1000), Float(y / 1000), Float(z / 1000))
    }

    /// For unit directions (no scaling).
    var direction: SIMD3<Float> { SIMD3<Float>(Float(x), Float(y), Float(z)) }
}

extension Pose {
    /// World transform (metres) of the product's footprint centre.
    var transform: simd_float4x4 {
        var m = simd_float4x4(simd_quatf(angle: Float(yaw), axis: SIMD3<Float>(0, 1, 0)))
        m.columns.3 = SIMD4<Float>(position.metres, 1)
        return m
    }

    /// Builds a pose from an arbitrary world transform, keeping only the
    /// translation and the rotation about gravity (any tilt is discarded so
    /// products always stand upright).
    init(transform m: simd_float4x4) {
        let t = m.columns.3
        // Project the transform's local +Z (front) onto the horizontal plane.
        let front = SIMD3<Float>(m.columns.2.x, 0, m.columns.2.z)
        let yaw: Double
        if simd_length(front) > 1e-4 {
            yaw = Double(atan2(front.x, front.z))
        } else {
            yaw = 0
        }
        self.init(position: Vec3(metres: SIMD3<Float>(t.x, t.y, t.z)), yaw: yaw)
    }
}

extension RigidTransform {
    /// From a RoomPlan / ARKit transform in metres.
    init(_ m: simd_float4x4) {
        func v(_ c: SIMD4<Float>) -> Vec3 { Vec3(Double(c.x), Double(c.y), Double(c.z)) }
        self.init(column0: v(m.columns.0), column1: v(m.columns.1), column2: v(m.columns.2),
                  translation: Vec3(metres: SIMD3<Float>(m.columns.3.x, m.columns.3.y, m.columns.3.z)))
    }

    var matrix: simd_float4x4 {
        simd_float4x4(columns: (
            SIMD4<Float>(column0.direction, 0),
            SIMD4<Float>(column1.direction, 0),
            SIMD4<Float>(column2.direction, 0),
            SIMD4<Float>(translation.metres, 1)))
    }
}

extension simd_float4x4 {
    var translation: SIMD3<Float> { SIMD3<Float>(columns.3.x, columns.3.y, columns.3.z) }
}

extension Dimensions {
    var metres: SIMD3<Float> {
        SIMD3<Float>(Float(width / 1000), Float(height / 1000), Float(depth / 1000))
    }
}
