import ARKit
import SpaceCore

/// Converts ARKit LiDAR scene-reconstruction meshes into SpaceCore obstacles
/// (world-space millimetre triangles with per-face classification).
enum MeshObstacleExtractor {
    static func obstacle(from anchor: ARMeshAnchor) -> ObstacleMesh {
        let geometry = anchor.geometry
        let transform = anchor.transform

        // Vertices (float3, possibly strided).
        let vertices = geometry.vertices
        let vertexBase = vertices.buffer.contents()
        var world: [Vec3] = []
        world.reserveCapacity(vertices.count)
        for i in 0..<vertices.count {
            let offset = vertices.offset + vertices.stride * i
            let x = vertexBase.load(fromByteOffset: offset, as: Float.self)
            let y = vertexBase.load(fromByteOffset: offset + 4, as: Float.self)
            let z = vertexBase.load(fromByteOffset: offset + 8, as: Float.self)
            let w = transform * SIMD4<Float>(x, y, z, 1)
            world.append(Vec3(metres: SIMD3<Float>(w.x, w.y, w.z)))
        }

        // Faces (triangles; 16- or 32-bit indices).
        let faces = geometry.faces
        let faceBase = faces.buffer.contents()
        let bytesPerIndex = faces.bytesPerIndex
        let perPrimitive = faces.indexCountPerPrimitive
        func index(_ face: Int, _ corner: Int) -> Int {
            let offset = (face * perPrimitive + corner) * bytesPerIndex
            if bytesPerIndex == 4 {
                return Int(faceBase.load(fromByteOffset: offset, as: UInt32.self))
            }
            return Int(faceBase.load(fromByteOffset: offset, as: UInt16.self))
        }

        // Optional per-face classification (meshWithClassification).
        let classification = geometry.classification
        let classBase = classification?.buffer.contents()

        var triangles: [Triangle] = []
        var classes: [SurfaceClass] = []
        triangles.reserveCapacity(faces.count)
        classes.reserveCapacity(faces.count)
        guard perPrimitive == 3 else {
            return ObstacleMesh(id: anchor.identifier.uuidString, source: .lidarMesh, triangles: [], classes: [])
        }
        for f in 0..<faces.count {
            let a = index(f, 0), b = index(f, 1), c = index(f, 2)
            guard a < world.count, b < world.count, c < world.count else { continue }
            triangles.append(Triangle(world[a], world[b], world[c]))
            var cls = SurfaceClass.unclassified
            if let classification, let classBase {
                let raw = classBase.load(fromByteOffset: classification.offset + classification.stride * f, as: UInt8.self)
                cls = surfaceClass(ARMeshClassification(rawValue: Int(raw)) ?? .none)
            }
            classes.append(cls)
        }
        return ObstacleMesh(id: anchor.identifier.uuidString, source: .lidarMesh, triangles: triangles, classes: classes)
    }

    /// A plane ARKit fitted to the LiDAR data (a wall, desk or floor).
    /// Its polygon is flat, so it is a less noisy estimate of the surface than
    /// the raw mesh near it.
    static func obstacle(from plane: ARPlaneAnchor) -> ObstacleMesh {
        let geometry = plane.geometry
        let world = geometry.vertices.map { v -> Vec3 in
            let w = plane.transform * SIMD4<Float>(v, 1)
            return Vec3(metres: SIMD3<Float>(w.x, w.y, w.z))
        }
        let indices = geometry.triangleIndices
        var triangles: [Triangle] = []
        var i = 0
        while i + 2 < indices.count {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            if a < world.count, b < world.count, c < world.count {
                triangles.append(Triangle(world[a], world[b], world[c]))
            }
            i += 3
        }
        let cls: SurfaceClass
        switch plane.classification {
        case .wall: cls = .wall
        case .door: cls = .door
        case .window: cls = .window
        case .floor: cls = .floor
        case .table: cls = .table
        case .seat: cls = .seat
        case .ceiling: cls = .ceiling
        default: cls = .unclassified
        }
        return ObstacleMesh(id: "plane-\(plane.identifier.uuidString)", source: .plane, triangles: triangles, surfaceClass: cls)
    }

    static func surfaceClass(_ c: ARMeshClassification) -> SurfaceClass {
        switch c {
        case .wall: return .wall
        case .floor: return .floor
        case .ceiling: return .ceiling
        case .table: return .table
        case .seat: return .seat
        case .window: return .window
        case .door: return .door
        case .none: return .unclassified
        @unknown default: return .unclassified
        }
    }

    static func surfaceName(_ c: ARPlaneAnchor.Classification) -> String? {
        switch c {
        case .floor: return "Floor"
        case .table: return "Desk / table"
        case .seat: return "Seat"
        case .wall: return "Wall"
        case .ceiling: return "Ceiling"
        case .door: return "Door"
        case .window: return "Window"
        case .none: return nil
        @unknown default: return nil
        }
    }
}
