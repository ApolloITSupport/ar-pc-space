import Foundation

public enum ProductCategory: String, Codable, Sendable, Hashable, CaseIterable {
    case pcCase, monitor, desk, peripheral, other

    public var displayName: String {
        switch self {
        case .pcCase: return "PC cases"
        case .monitor: return "Monitors"
        case .desk: return "Desks"
        case .peripheral: return "Peripherals"
        case .other: return "Other"
        }
    }
}

/// A material used by the parametric 3D model.
public struct MaterialSpec: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable {
        /// Painted steel / plastic.
        case painted
        /// Procedural wood grain.
        case wood
        /// Tinted tempered glass.
        case glass
        /// Perforated mesh (semi-transparent).
        case mesh
        /// Fans / lighting (slightly emissive).
        case light
    }

    public var kind: Kind
    /// sRGB hex, e.g. "#F2F2F0".
    public var color: String
    public var roughness: Double
    public var metallic: Double
    /// 1 = opaque.
    public var opacity: Double

    public init(kind: Kind, color: String, roughness: Double = 0.5, metallic: Double = 0, opacity: Double = 1) {
        self.kind = kind; self.color = color; self.roughness = roughness; self.metallic = metallic; self.opacity = opacity
    }
}

/// One box-shaped part of a parametric model, in product-local millimetres.
/// Origin: centre of the footprint (floor level); +X right, +Y up, +Z front.
public struct ModelPart: Codable, Sendable, Hashable {
    public var name: String
    public var material: String
    public var min: Vec3
    public var max: Vec3
    public var cornerRadius: Millimetres?

    public init(name: String, material: String, min: Vec3, max: Vec3, cornerRadius: Millimetres? = nil) {
        self.name = name; self.material = material; self.min = min; self.max = max; self.cornerRadius = cornerRadius
    }

    public var size: Vec3 { max - min }
    public var center: Vec3 { (min + max) * 0.5 }
}

public struct ProductAppearance: Codable, Sendable, Hashable {
    /// Optional USDZ file name bundled next to the JSON. If present, the app
    /// uses it instead of the parametric parts (after checking its bounds).
    public var usdzAsset: String?
    public var materials: [String: MaterialSpec]
    public var parts: [ModelPart]
    /// How the visual details were derived (dimensions are always official).
    public var notes: String?
}

public struct SourceReference: Codable, Sendable, Hashable {
    public var title: String
    public var url: String

    public init(title: String, url: String) {
        self.title = title; self.url = url
    }
}

public struct SpecEntry: Codable, Sendable, Hashable {
    public var label: String
    public var value: String
    public var note: String?
}

/// A product the user can place. Specifications live in JSON files under
/// `Catalog/Products/`, separate from application code.
public struct ProductSpec: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var manufacturer: String
    public var model: String
    public var variant: String?
    public var category: ProductCategory
    /// Official outer envelope. Source of truth for all measurements.
    public var dimensions: Dimensions
    public var dimensionNotes: String?
    /// True when the size came from a web page the user picked, not from the
    /// checked catalogue.
    public var dimensionsUnverified: Bool?
    public var specifications: [SpecEntry]
    public var sources: [SourceReference]
    public var productURL: String?
    public var appearance: ProductAppearance
    public var defaultClearance: ClearanceRequirements?

    public var displayName: String {
        [manufacturer, model, variant].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    public var shortName: String {
        [model, variant].compactMap { $0 }.joined(separator: " ")
    }
}

extension ProductSpec {
    /// A plain, correctly sized box for a case whose size was found online.
    public static func unverifiedCase(name: String, dimensions d: Dimensions, source: SourceReference?) -> ProductSpec {
        let x = d.width / 2, z = d.depth / 2, front = z - 12
        return ProductSpec(
            id: "online-\(UUID().uuidString)", manufacturer: "", model: name, category: .pcCase, dimensions: d,
            dimensionNotes: "Size found online, so it may not be accurate. Check it against the maker's page before relying on the fit.",
            dimensionsUnverified: true, specifications: [], sources: source.map { [$0] } ?? [],
            appearance: ProductAppearance(
                materials: ["body": MaterialSpec(kind: .painted, color: "#3A3A3E"),
                            "front": MaterialSpec(kind: .painted, color: "#1E1E21", roughness: 0.7)],
                parts: [ModelPart(name: "Body", material: "body", min: Vec3(-x, 0, -z), max: Vec3(x, d.height, front)),
                        ModelPart(name: "Front panel", material: "front", min: Vec3(-x, 0, front), max: Vec3(x, d.height, z))],
                notes: "A plain box at the size you confirmed, with a darker front. It doesn't show what this case looks like."))
    }
}

public struct CatalogValidationError: Error, CustomStringConvertible, Sendable {
    public var productID: String
    public var message: String
    public var description: String { "\(productID): \(message)" }
}

public enum ProductValidator {
    /// Validates that the model is a faithful 1:1 representation of the
    /// published dimensions: every part lies within the envelope and the
    /// union of all parts spans the envelope exactly.
    public static func validate(_ p: ProductSpec, tolerance: Double = 0.5) -> [CatalogValidationError] {
        var errors: [CatalogValidationError] = []
        func fail(_ m: String) { errors.append(CatalogValidationError(productID: p.id, message: m)) }

        let d = p.dimensions
        if d.width <= 0 || d.height <= 0 || d.depth <= 0 { fail("Dimensions must be positive") }
        if p.appearance.parts.isEmpty && p.appearance.usdzAsset == nil { fail("No geometry: parts or usdzAsset required") }

        let envelope = AABB(min: Vec3(-d.width / 2, 0, -d.depth / 2), max: Vec3(d.width / 2, d.height, d.depth / 2))
        var union = AABB.empty
        for part in p.appearance.parts {
            if part.min.x >= part.max.x || part.min.y >= part.max.y || part.min.z >= part.max.z {
                fail("Part '\(part.name)' has non-positive size")
            }
            if !envelope.contains(part.min, tolerance: tolerance) || !envelope.contains(part.max, tolerance: tolerance) {
                fail("Part '\(part.name)' extends outside the official envelope")
            }
            if p.appearance.materials[part.material] == nil {
                fail("Part '\(part.name)' uses unknown material '\(part.material)'")
            }
            union.expand(part.min)
            union.expand(part.max)
        }
        if !p.appearance.parts.isEmpty && !union.min.isApproximatelyEqual(to: envelope.min, tolerance: tolerance) ||
            !p.appearance.parts.isEmpty && !union.max.isApproximatelyEqual(to: envelope.max, tolerance: tolerance) {
            fail("Parts span \(union.size) but official envelope is \(envelope.size)")
        }
        return errors
    }
}

/// Loads every `*.json` product file in a directory.
public enum ProductCatalogLoader {
    public static func load(directory: URL) throws -> [ProductSpec] {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let decoder = JSONDecoder()
        return try files.map { try decoder.decode(ProductSpec.self, from: Data(contentsOf: $0)) }
    }
}
