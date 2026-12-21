import Foundation
import RealityKit
import SpaceCore
import UIKit

/// Marks entities that should always turn to face the camera (labels).
/// iOS 18 has BillboardComponent; this keeps iOS 17 support.
struct BillboardMarker: Component {}

/// Builds the AR measurement overlays: dimension lines with labels around the
/// product, and clearance lines from each face to the nearest obstruction.
/// All geometry is expressed in the product's local frame (metres).
@MainActor
enum MeasurementGuides {
    static let dimensionGuidesName = "dimensionGuides"
    static let clearanceGuidesName = "clearanceGuides"
    static let envelopeName = "envelopeOutline"
    static let rotationRingName = "rotationRing"

    private static let lineThickness: Float = 0.003
    private static let offset: Float = 0.045

    // MARK: Dimension guides

    static func dimensionGuides(for d: Dimensions) -> Entity {
        let root = Entity()
        root.name = dimensionGuidesName
        let w = Float(d.width / 1000), h = Float(d.height / 1000), dep = Float(d.depth / 1000)
        let color = UIColor.white

        // Width: along the top front edge.
        let wy = h + offset, wz = dep / 2
        root.addChild(dimensionLine(from: [-w / 2, wy, wz], to: [w / 2, wy, wz], tickAxis: [0, 1, 0], color: color))
        root.addChild(label("W  \(LengthFormat.mm(d.width))  ·  \(LengthFormat.cm(d.width))",
                            at: [0, wy + 0.035, wz], color: color))

        // Height: vertical at the front right corner.
        let hx = w / 2 + offset
        root.addChild(dimensionLine(from: [hx, 0, dep / 2], to: [hx, h, dep / 2], tickAxis: [1, 0, 0], color: color))
        root.addChild(label("H  \(LengthFormat.mm(d.height))  ·  \(LengthFormat.cm(d.height))",
                            at: [hx + 0.11, h / 2, dep / 2], color: color))

        // Depth: along the top right edge.
        root.addChild(dimensionLine(from: [hx, wy, -dep / 2], to: [hx, wy, dep / 2], tickAxis: [0, 1, 0], color: color))
        root.addChild(label("D  \(LengthFormat.mm(d.depth))  ·  \(LengthFormat.cm(d.depth))",
                            at: [hx, wy + 0.035, 0], color: color))
        return root
    }

    /// Thin outline of the exact bounding envelope.
    static func envelopeOutline(for d: Dimensions, color: UIColor) -> Entity {
        let root = Entity()
        root.name = envelopeName
        let w = Float(d.width / 1000) / 2, h = Float(d.height / 1000), z = Float(d.depth / 1000) / 2
        let corners: [SIMD3<Float>] = [
            [-w, 0, -z], [w, 0, -z], [w, 0, z], [-w, 0, z],
            [-w, h, -z], [w, h, -z], [w, h, z], [-w, h, z],
        ]
        let edges = [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5), (5, 6), (6, 7), (7, 4), (0, 4), (1, 5), (2, 6), (3, 7)]
        for (a, b) in edges {
            root.addChild(line(from: corners[a], to: corners[b], thickness: 0.002, color: color))
        }
        return root
    }

    // MARK: Rotation ring

    /// A flat ring on the floor around the selected product: drag on or
    /// around it to turn the product. Brighter while rotating.
    static func rotationRing(for d: Dimensions, active: Bool) -> Entity {
        let halfDiagonal = Float((d.width * d.width + d.depth * d.depth).squareRoot() / 2000)
        let inner = halfDiagonal + 0.06
        let outer = inner + (active ? 0.014 : 0.008)
        let segments = 96
        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        for i in 0..<segments {
            let a = Float(i) / Float(segments) * 2 * .pi
            let dir = SIMD3<Float>(sin(a), 0, cos(a))
            positions.append(dir * inner + SIMD3<Float>(0, 0.003, 0))
            positions.append(dir * outer + SIMD3<Float>(0, 0.003, 0))
        }
        for i in 0..<segments {
            let a = UInt32(2 * i), b = a + 1
            let c = UInt32(2 * ((i + 1) % segments)), e = c + 1
            // Both windings so the ring shows from above and below.
            indices += [a, c, b, b, c, e, a, b, c, b, e, c]
        }
        var descriptor = MeshDescriptor(name: "rotationRing")
        descriptor.positions = MeshBuffer(positions)
        descriptor.primitives = .triangles(indices)
        let color = UIColor(red: 0.98, green: 0.72, blue: 0.42, alpha: 1)
        var material = UnlitMaterial(color: color)
        material.blending = .transparent(opacity: .init(floatLiteral: active ? 0.9 : 0.45))
        let root = Entity()
        root.name = rotationRingName
        if let mesh = try? MeshResource.generate(from: [descriptor]) {
            root.addChild(ModelEntity(mesh: mesh, materials: [material]))
        }
        // A small notch in front shows which way the front faces.
        let notch = ModelEntity(mesh: .generateBox(width: 0.03, height: 0.004, depth: 0.03, cornerRadius: 0.004),
                                materials: [material])
        notch.position = SIMD3<Float>(0, 0.003, (inner + outer) / 2)
        root.addChild(notch)
        return root
    }

    // MARK: Clearance guides

    static func clearanceGuides(report: ClearanceReport, dimensions d: Dimensions) -> Entity {
        let root = Entity()
        root.name = clearanceGuidesName
        let half = SIMD3<Float>(Float(d.width / 2000), Float(d.height / 2000), Float(d.depth / 2000))
        for fc in report.faces {
            guard let distance = fc.distance, fc.confidence == .measured || fc.confidence == .estimated else { continue }
            let n = fc.face.localNormal.direction
            // Drawn from where the clearance was measured (for a skewed wall,
            // the nearest corner); face centre for older saved results.
            let start = fc.measuredAt?.metres ?? SIMD3<Float>(n.x * half.x, half.y + n.y * half.y, n.z * half.z)
            let end = start + n * Float(distance / 1000)
            let color: UIColor = fc.confidence == .measured
                ? UIColor(red: 0.30, green: 0.85, blue: 0.55, alpha: 1)
                : UIColor(red: 1.0, green: 0.74, blue: 0.25, alpha: 1)
            root.addChild(line(from: start, to: end, thickness: 0.004, color: color))
            root.addChild(endCap(at: end, normal: n, color: color))
            let mid = (start + end) / 2 + SIMD3<Float>(0, 0.03, 0)
            let text = LengthFormat.clearance(distance, confidence: fc.confidence)
            root.addChild(label(text, at: mid, color: color, fontSize: 0.03))
        }
        return root
    }

    // MARK: Primitives

    static func line(from a: SIMD3<Float>, to b: SIMD3<Float>, thickness: Float, color: UIColor) -> ModelEntity {
        let v = b - a
        let length = max(simd_length(v), 0.0001)
        let mesh = MeshResource.generateBox(width: thickness, height: thickness, depth: length)
        let entity = ModelEntity(mesh: mesh, materials: [UnlitMaterial(color: color)])
        entity.position = (a + b) / 2
        entity.orientation = simd_quatf(from: SIMD3<Float>(0, 0, 1), to: simd_normalize(v))
        return entity
    }

    static func dimensionLine(from a: SIMD3<Float>, to b: SIMD3<Float>, tickAxis: SIMD3<Float>, color: UIColor) -> Entity {
        let e = Entity()
        e.addChild(line(from: a, to: b, thickness: lineThickness, color: color))
        let t = tickAxis * 0.025
        e.addChild(line(from: a - t, to: a + t, thickness: lineThickness, color: color))
        e.addChild(line(from: b - t, to: b + t, thickness: lineThickness, color: color))
        return e
    }

    static func endCap(at p: SIMD3<Float>, normal: SIMD3<Float>, color: UIColor) -> ModelEntity {
        let mesh = MeshResource.generateBox(width: 0.04, height: 0.04, depth: 0.002)
        let entity = ModelEntity(mesh: mesh, materials: [UnlitMaterial(color: color.withAlphaComponent(0.9))])
        entity.position = p
        entity.orientation = simd_quatf(from: SIMD3<Float>(0, 0, 1), to: normal)
        return entity
    }

    /// A camera-facing text label on a dark rounded plate.
    static func label(_ text: String, at position: SIMD3<Float>, color: UIColor, fontSize: CGFloat = 0.032) -> Entity {
        let pivot = Entity()
        pivot.position = position
        pivot.components.set(BillboardMarker())

        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let mesh = MeshResource.generateText(text, extrusionDepth: 0.0005, font: font,
                                             containerFrame: .zero, alignment: .center, lineBreakMode: .byWordWrapping)
        let textEntity = ModelEntity(mesh: mesh, materials: [UnlitMaterial(color: color)])
        let bounds = mesh.bounds
        textEntity.position = SIMD3<Float>(-bounds.center.x, -bounds.center.y, 0.001)

        let padding: Float = Float(fontSize) * 0.45
        let plate = ModelEntity(
            mesh: .generatePlane(width: bounds.extents.x + padding * 2, height: bounds.extents.y + padding * 2,
                                 cornerRadius: padding),
            materials: [UnlitMaterial(color: UIColor(white: 0.05, alpha: 0.78))])
        if var m = plate.model?.materials.first as? UnlitMaterial {
            m.blending = .transparent(opacity: .init(floatLiteral: 0.78))
            plate.model?.materials = [m]
        }
        pivot.addChild(plate)
        pivot.addChild(textEntity)
        return pivot
    }

    /// Turns every billboard label under `root` to face the camera.
    static func orientBillboards(in scene: RealityKit.Scene, cameraPosition: SIMD3<Float>) {
        let query = EntityQuery(where: .has(BillboardMarker.self))
        for entity in scene.performQuery(query) {
            let p = entity.position(relativeTo: nil)
            var dir = cameraPosition - p
            dir.y = 0 // keep labels upright
            guard simd_length(dir) > 0.001 else { continue }
            let yaw = atan2(dir.x, dir.z)
            entity.setOrientation(simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0)), relativeTo: nil)
        }
    }
}
