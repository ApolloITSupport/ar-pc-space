import XCTest
@testable import SpaceCore

final class DimensionFinderTests: XCTestCase {
    private let xr = Dimensions(width: 230, height: 456, depth: 475)

    func testReadsCommonFormats() {
        for text in ["Dimensions 475 (L) × 230 (W) × 456 (H) mm",
                     "475mm (L) x 230mm (W) x 456mm (H)",
                     "Case (L x W x H): 475 x 230 x 456 mm",
                     "Dimensions (LxWxH)\n475 x 230 x 456 mm",
                     "456 x 230 x 475 mm (H x W x D)",
                     "D475 x W230 x H456 mm",
                     "Depth 47.5 x Width 23 x Height 45.6 cm",
                     "Size: 47,5 cm x 23 cm x 45,6 cm (Length x Width x Height)"] {
            let found = DimensionFinder.find(in: text).first
            XCTAssertEqual(found?.dimensions, xr, text)
            XCTAssertEqual(found?.isLabelled, true, text)
        }
    }

    func testInches() {
        let d = DimensionFinder.find(in: "18.7\" x 9.06\" x 17.95\" (L x W x H)").first?.dimensions
        XCTAssertEqual(d?.depth ?? 0, 475, accuracy: 1)
        XCTAssertEqual(d?.width ?? 0, 230, accuracy: 1)
        XCTAssertEqual(d?.height ?? 0, 456, accuracy: 1)
    }

    func testUnlabelledTakesSmallestAsWidth() {
        let found = DimensionFinder.find(in: "475 mm x 230 mm x 456 mm")
        XCTAssertEqual(found, [FoundDimensions(dimensions: xr, isLabelled: false)])
    }

    func testIgnoresCartonsAndOtherNumbers() {
        XCTAssertEqual(DimensionFinder.find(in: "Carton 555 x 290 x 515 mm"), [])
        XCTAssertEqual(DimensionFinder.find(in: "Fans 120 x 120 x 25 mm, motherboard 305 x 244 mm, 1920 x 1080 x 60"), [])
        let page = "Product 475 x 230 x 456 mm (LxWxH)\nPackage 555 x 290 x 515 mm (LxWxH)"
        XCTAssertEqual(DimensionFinder.find(in: page).map(\.dimensions), [xr])
    }

    func testMostRepeatedFirst() {
        let page = "400 x 210 x 450 mm. 475 x 230 x 456 mm. 475 x 230 x 456 mm."
        XCTAssertEqual(DimensionFinder.find(in: page).first?.dimensions, xr)
    }

    func testFoundCaseIsValidAndSurvivesSaving() throws {
        let p = ProductSpec.unverifiedCase(name: "Some Case", dimensions: xr, source: SourceReference(title: "Page", url: "https://example.com"))
        XCTAssertEqual(ProductValidator.validate(p).map(\.description), [])
        XCTAssertEqual(p.displayName, "Some Case")
        let back = try JSONDecoder().decode(ProductSpec.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back, p)
        XCTAssertEqual(back.dimensionsUnverified, true)
    }
}
