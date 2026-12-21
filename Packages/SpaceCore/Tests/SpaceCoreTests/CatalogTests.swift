import XCTest
@testable import SpaceCore

/// Validates the real product files shipped in Catalog/Products.
final class CatalogTests: XCTestCase {
    var catalogDirectory: URL {
        // Tests/SpaceCoreTests/CatalogTests.swift → repo root.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Catalog/Products")
    }

    func testAllProductsLoadAndValidate() throws {
        let products = try ProductCatalogLoader.load(directory: catalogDirectory)
        XCTAssertFalse(products.isEmpty)
        XCTAssertEqual(Set(products.map(\.id)).count, products.count, "Product IDs must be unique")
        for p in products {
            XCTAssertEqual(ProductValidator.validate(p).map(\.description), [])
        }
    }

    /// Guards the manufacturer's published dimensions against accidental edits.
    func testMontechXRWoodOfficialDimensions() throws {
        let products = try ProductCatalogLoader.load(directory: catalogDirectory)
        let xr = try XCTUnwrap(products.first { $0.id == "montech-xr-wood-white" })
        XCTAssertEqual(xr.dimensions.width, 230)
        XCTAssertEqual(xr.dimensions.height, 456)
        XCTAssertEqual(xr.dimensions.depth, 475)
        XCTAssertEqual(xr.category, .pcCase)
        XCTAssertEqual(xr.dimensions.volumeLitres, 49.818, accuracy: 0.001)
        // Model has the required visual elements.
        let kinds = Set(xr.appearance.parts.compactMap { xr.appearance.materials[$0.material]?.kind })
        XCTAssertTrue(kinds.isSuperset(of: [.painted, .wood, .glass]))
    }

    func testValidatorRejectsOversizedPart() throws {
        let products = try ProductCatalogLoader.load(directory: catalogDirectory)
        var xr = try XCTUnwrap(products.first)
        xr.appearance.parts[0].max.y += 10_000
        XCTAssertFalse(ProductValidator.validate(xr).isEmpty)
    }

    func testValidatorRejectsUndersizedModel() throws {
        let products = try ProductCatalogLoader.load(directory: catalogDirectory)
        var xr = try XCTUnwrap(products.first)
        xr.appearance.parts.removeAll { $0.name.hasPrefix("Front") }
        XCTAssertFalse(ProductValidator.validate(xr).isEmpty, "model must span the full official depth")
    }

    func testSavedSpaceRoundTrip() throws {
        let report = ClearanceReport(
            faces: [FaceClearance(face: .rear, distance: 120, medianDistance: 125, hitFraction: 1,
                                  nearestClass: .wall, nearestLabel: nil, confidence: .measured)],
            nearestWall: nil, nearestObject: nil,
            support: SupportReport(sampleCount: 5, supportedCount: 5, overhangingCount: 0, sunkCount: 0,
                                   surfaceClass: .floor, maxGap: 2, confidence: .measured),
            intersection: IntersectionReport(intersectingTriangles: 0, classes: [], intersects: false, confidence: .measured),
            trackingReliable: true)
        let assessment = FitEvaluator.assess(report, requirements: .pcCaseDefault)
        let placement = Placement(productID: "montech-xr-wood-white", pose: Pose(position: Vec3(1, 2, 3), yaw: 0.5),
                                  label: "By the desk", snapshot: ClearanceSnapshot(report: report, assessment: assessment))
        let space = SavedSpace(name: "Office", hasRoomModel: true, layouts: [PlacementLayout(name: "Option A", placements: [placement])])
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let decoded = try dec.decode(SavedSpace.self, from: enc.encode(space))
        XCTAssertEqual(decoded.layouts.first?.placements.first?.pose, placement.pose)
        XCTAssertEqual(decoded.layouts.first?.placements.first?.snapshot?.face(.rear)?.distance, 120)
    }

    func testRoomModelObstacles() {
        // A 3 m wide, 2.5 m tall wall centred 1 m behind the origin, facing +Z.
        let wall = RoomModel.Element(kind: .wall, category: "wall",
                                     transform: RigidTransform(column0: .unitX, column1: .unitY, column2: .unitZ,
                                                               translation: Vec3(0, 1250, -1000)),
                                     dimensions: Vec3(3000, 2500, 0), confidence: .high)
        let table = RoomModel.Element(kind: .object, category: "table",
                                      transform: RigidTransform(column0: .unitX, column1: .unitY, column2: .unitZ,
                                                                translation: Vec3(800, 375, -600)),
                                      dimensions: Vec3(1200, 750, 600), confidence: .medium)
        let room = RoomModel(elements: [wall, table])
        let obstacles = room.obstacles()
        XCTAssertEqual(obstacles.count, 2)
        XCTAssertEqual(obstacles[1].classes.first, .table)
        let hit = ObstacleRaycaster.cast(Ray(origin: Vec3(0, 1000, 0), direction: Vec3(0, 0, -1)), into: obstacles, maxDistance: 5000)
        XCTAssertEqual(hit?.distance ?? -1, 1000, accuracy: 0.01)
        XCTAssertEqual(room.floorHeight ?? -1, 0, accuracy: 0.01)
    }

    func testPlacementRanking() {
        func placement(_ verdict: FitVerdict, tightest: Double) -> Placement {
            let report = ClearanceReport(
                faces: [FaceClearance(face: .left, distance: tightest, medianDistance: tightest, hitFraction: 1,
                                      nearestClass: .wall, nearestLabel: nil, confidence: .measured)],
                nearestWall: nil, nearestObject: nil,
                support: SupportReport(sampleCount: 5, supportedCount: 5, overhangingCount: 0, sunkCount: 0,
                                       surfaceClass: .floor, maxGap: 0, confidence: .measured),
                intersection: IntersectionReport(intersectingTriangles: 0, classes: [], intersects: false, confidence: .measured),
                trackingReliable: true)
            var a = FitEvaluator.assess(report, requirements: .none)
            a.verdict = verdict
            return Placement(productID: "x", pose: Pose(position: .zero), label: "\(verdict)-\(tightest)",
                             snapshot: ClearanceSnapshot(report: report, assessment: a))
        }
        let ranked = PlacementRanking.rank([placement(.doesNotFit, tightest: 900), placement(.fits, tightest: 100),
                                            placement(.fits, tightest: 300), placement(.tight, tightest: 500)])
        XCTAssertEqual(ranked.map(\.label), ["fits-300.0", "fits-100.0", "tight-500.0", "doesNotFit-900.0"])
    }
}
