import Foundation
import RealityKit
import SpaceCore
import UIKit

/// Renders a saved RoomPlan scan (RoomModel) as simple 3D geometry, using the
/// same triangles that the clearance engine measures against.
@MainActor
enum RoomEntityFactory {
    static func makeRoom(_ room: RoomModel) -> Entity {
        let root = Entity()
        root.name = "room"
        for element in room.elements where element.kind != .opening {
            guard let mesh = mesh(from: element.triangles) else { continue }
            let entity = ModelEntity(mesh: mesh, materials: [material(for: element)])
            entity.name = "\(element.kind.rawValue):\(element.category)"
            entity.generateCollisionShapes(recursive: false)
            root.addChild(entity)
        }
        return root
    }

    static func mesh(from triangles: [Triangle]) -> MeshResource? {
        guard !triangles.isEmpty else { return nil }
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        positions.reserveCapacity(triangles.count * 3)
        for t in triangles {
            let n = t.normal.direction
            for v in [t.a, t.b, t.c] {
                indices.append(UInt32(positions.count))
                positions.append(v.metres)
                normals.append(n)
            }
        }
        var descriptor = MeshDescriptor(name: "room-element")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(normals)
        descriptor.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [descriptor])
    }

    static func material(for element: RoomModel.Element) -> RealityKit.Material {
        var m = PhysicallyBasedMaterial()
        m.faceCulling = .none
        m.roughness = .init(floatLiteral: 0.9)
        let style: (UIColor, Float)
        switch element.kind {
        case .wall: style = (UIColor(white: 0.78, alpha: 1), 0.55)
        case .floor: style = (UIColor(white: 0.32, alpha: 1), 1)
        case .door: style = (UIColor(red: 0.55, green: 0.42, blue: 0.3, alpha: 1), 0.7)
        case .window: style = (UIColor(red: 0.5, green: 0.7, blue: 0.9, alpha: 1), 0.4)
        case .opening: style = (.clear, 0)
        case .object:
            switch element.surfaceClass {
            case .table: style = (UIColor(red: 0.62, green: 0.5, blue: 0.4, alpha: 1), 0.9)
            case .seat: style = (UIColor(red: 0.4, green: 0.45, blue: 0.6, alpha: 1), 0.9)
            default: style = (UIColor(white: 0.55, alpha: 1), 0.85)
            }
        }
        let (color, opacity) = style
        // Low confidence elements are shown fainter.
        let confidenceFactor: Float = element.confidence == .low ? 0.6 : 1
        m.baseColor = .init(tint: color)
        if opacity * confidenceFactor < 0.999 {
            m.blending = .transparent(opacity: .init(floatLiteral: opacity * confidenceFactor))
        }
        return m
    }
}
