import Foundation
import SpaceCore

/// Loads product definitions from the bundled `Products` folder (copied from
/// `Catalog/Products` at build time). Products are data, not code: adding a
/// case means adding a JSON file (and optionally a USDZ) to that folder.
@MainActor
final class CatalogStore: ObservableObject {
    @Published private(set) var products: [ProductSpec] = []
    /// Folder for cases the user found online, next to the saved spaces.
    private let addedURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Cases", isDirectory: true)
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
            var all = try ProductCatalogLoader.load(directory: dir)
            var valid: [ProductSpec] = []
            var errors: [String] = []
            if FileManager.default.fileExists(atPath: addedURL.path) {
                // A damaged file here must not hide the bundled cases.
                do {
                    all += try ProductCatalogLoader.load(directory: addedURL)
                } catch {
                    errors.append("Could not load the cases you added: \(error.localizedDescription)")
                }
            }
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

    func add(_ product: ProductSpec) throws {
        try FileManager.default.createDirectory(at: addedURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(product).write(to: addedFile(product), options: .atomic)
        products.append(product)
    }

    /// Deletes a case the user added. Bundled products cannot be deleted.
    func delete(_ product: ProductSpec) {
        guard product.dimensionsUnverified == true else { return }
        do {
            try FileManager.default.removeItem(at: addedFile(product))
            products.removeAll { $0.id == product.id }
        } catch {
            loadErrors.append("Could not delete \(product.displayName): \(error.localizedDescription)")
        }
    }

    private func addedFile(_ product: ProductSpec) -> URL { addedURL.appendingPathComponent("\(product.id).json") }

    func product(id: String) -> ProductSpec? { products.first { $0.id == id } }

    var defaultProduct: ProductSpec? { products.first { $0.category == .pcCase } ?? products.first }

    /// URL of a bundled asset referenced by a product (e.g. a USDZ model).
    func assetURL(named name: String) -> URL? {
        Bundle.main.url(forResource: "Products", withExtension: nil)?.appendingPathComponent(name)
    }
}
