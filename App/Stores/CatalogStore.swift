import Foundation
import SpaceCore

/// Loads product definitions from the bundled `Products` folder (copied from
/// `Catalog/Products` at build time). Products are data, not code: adding a
/// case means adding a JSON file (and optionally a USDZ) to that folder.
@MainActor
final class CatalogStore: ObservableObject {
    @Published private(set) var products: [ProductSpec] = []
    @Published private(set) var loadErrors: [String] = []

    init(bundle: Bundle = .main) {
        load(bundle: bundle)
    }

    func load(bundle: Bundle) {
        guard let dir = bundle.url(forResource: "Products", withExtension: nil) else {
            loadErrors = ["Products folder missing from app bundle"]
            return
        }
        do {
            let all = try ProductCatalogLoader.load(directory: dir)
            var valid: [ProductSpec] = []
            var errors: [String] = []
            for p in all {
                let problems = ProductValidator.validate(p)
                if problems.isEmpty { valid.append(p) } else { errors += problems.map(\.description) }
            }
            products = valid
            loadErrors = errors
        } catch {
            loadErrors = ["Could not load products: \(error.localizedDescription)"]
        }
    }

    func product(id: String) -> ProductSpec? { products.first { $0.id == id } }

    var defaultProduct: ProductSpec? { products.first { $0.category == .pcCase } ?? products.first }

    /// URL of a bundled asset referenced by a product (e.g. a USDZ model).
    func assetURL(named name: String) -> URL? {
        Bundle.main.url(forResource: "Products", withExtension: nil)?.appendingPathComponent(name)
    }
}
