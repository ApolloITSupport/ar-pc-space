import Foundation
import RealityKit
import SpaceCore
import UIKit

/// Builds a RealityKit entity for a product at exact 1:1 scale.
///
/// The entity's origin is the centre of the product's footprint, +Z is the
/// front. Scale is fixed at 1 and is never changed anywhere in the app.
@MainActor
enum ProductEntityFactory {
    static let modelName = "productModel"

    /// Builds the visual model (no guides). If the product references a USDZ
    /// asset whose bounds match the official dimensions it is used; otherwise
    /// the parametric parts from the JSON are built.
    static func makeModel(for product: ProductSpec, assetURL: URL? = nil) -> Entity {
        if let url = assetURL, let usdz = loadValidatedUSDZ(url: url, product: product) {
            usdz.name = modelName
            return usdz
        }
        return makeParametricModel(for: product)
    }

    static func makeParametricModel(for product: ProductSpec) -> Entity {
        let root = Entity()
        root.name = modelName
        var materialCache: [String: RealityKit.Material] = [:]
        for part in product.appearance.parts {
            guard let spec = product.appearance.materials[part.material] else { continue }
            let material: RealityKit.Material
            if let cached = materialCache[part.material] {
                material = cached
            } else {
                material = makeMaterial(spec)
                materialCache[part.material] = material
            }
            let size = part.size
            let radius = Float((part.cornerRadius ?? 0) / 1000)
            let mesh = MeshResource.generateBox(width: Float(size.x / 1000), height: Float(size.y / 1000),
                                                depth: Float(size.z / 1000), cornerRadius: radius)
            let entity = ModelEntity(mesh: mesh, materials: [material])
            entity.name = part.name
            entity.position = part.center.metres
            root.addChild(entity)
        }
        return root
    }

    static func makeMaterial(_ spec: MaterialSpec) -> RealityKit.Material {
        var m = PhysicallyBasedMaterial()
        let color = UIColor(hex: spec.color)
        switch spec.kind {
        case .wood:
            if let texture = WoodTexture.texture(baseHex: spec.color) {
                m.baseColor = .init(tint: .white, texture: .init(texture))
            } else {
                m.baseColor = .init(tint: color)
            }
        case .light:
            m.baseColor = .init(tint: color)
            m.emissiveColor = .init(color: UIColor(red: 0.85, green: 0.9, blue: 1.0, alpha: 1))
            m.emissiveIntensity = 0.35
        default:
            m.baseColor = .init(tint: color)
        }
        m.roughness = PhysicallyBasedMaterial.Roughness(floatLiteral: Float(spec.roughness))
        m.metallic = PhysicallyBasedMaterial.Metallic(floatLiteral: Float(spec.metallic))
        if spec.opacity < 0.999 {
            m.blending = .transparent(opacity: PhysicallyBasedMaterial.Opacity(floatLiteral: Float(spec.opacity)))
            m.faceCulling = .none
        }
        if spec.kind == .glass {
            m.clearcoat = .init(floatLiteral: 1)
            m.clearcoatRoughness = .init(floatLiteral: 0.05)
        }
        return m
    }

    /// Loads a USDZ and accepts it only if its bounds match the official
    /// dimensions within 1%. The app never rescales a model to make it fit.
    static func loadValidatedUSDZ(url: URL, product: ProductSpec) -> Entity? {
        guard let entity = try? Entity.load(contentsOf: url) else { return nil }
        let bounds = entity.visualBounds(relativeTo: nil)
        let size = bounds.extents
        let expected = product.dimensions.metres
        let tolerance: Float = 0.01
        guard abs(size.x - expected.x) <= expected.x * tolerance,
              abs(size.y - expected.y) <= expected.y * tolerance,
              abs(size.z - expected.z) <= expected.z * tolerance else {
            print("USDZ \(url.lastPathComponent) bounds \(size) do not match official dimensions \(expected); using parametric model")
            return nil
        }
        // Re-centre so the origin is the footprint centre.
        let wrapper = Entity()
        entity.position = SIMD3<Float>(-bounds.center.x, -bounds.min.y, -bounds.center.z)
        wrapper.addChild(entity)
        return wrapper
    }

    /// Collision shape covering the product envelope (for tap selection).
    static func envelopeCollision(for product: ProductSpec) -> CollisionComponent {
        let size = product.dimensions.metres
        let shape = ShapeResource.generateBox(size: size).offsetBy(translation: SIMD3<Float>(0, size.y / 2, 0))
        return CollisionComponent(shapes: [shape])
    }
}
