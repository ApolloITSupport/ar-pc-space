import XCTest
@testable import SpaceCore

/// A desk that still has things on it, judged as if it were cleared.
final class ClearedSurfaceTests: XCTestCase {
    let xr = Dimensions(width: 230, height: 456, depth: 475)
    var box: OrientedBox { OrientedBox(pose: Pose(position: .zero), dimensions: xr) }

    func quad(y: Double, half: Double, cls: SurfaceClass, source: ObstacleSource) -> ObstacleMesh {
        let a = Vec3(-half, y, -half), b = Vec3(half, y, -half), c = Vec3(half, y, half), d = Vec3(-half, y, half)
        return ObstacleMesh(id: "quad\(y)", source: source, triangles: [Triangle(a, b, c), Triangle(a, c, d)], surfaceClass: cls)
    }

    func item(x: Double, height: Double, cls: SurfaceClass = .unclassified) -> ObstacleMesh {
        .box(OrientedBox(pose: Pose(position: Vec3(x, 0, 0)), dimensions: Dimensions(width: 200, height: height, depth: 300)),
             id: "item\(x)", source: .lidarMesh, surfaceClass: cls)
    }

    /// Desk plane at 0, but the mesh only sees the floor 720 mm below: the
    /// items hide the desk from the scanner.
    var desk: ObstacleMesh { quad(y: 0, half: 700, cls: .table, source: .plane) }
    var floor: ObstacleMesh { quad(y: -720, half: 3000, cls: .floor, source: .lidarMesh) }
    /// Wall 150 mm to the right of the case.
    var wall: ObstacleMesh {
        .box(OrientedBox(pose: Pose(position: Vec3(315, -720, 0)), dimensions: Dimensions(width: 100, height: 2400, depth: 3000)),
             id: "wall", source: .lidarMesh, surfaceClass: .wall)
    }

    func evaluate(_ extra: [ObstacleMesh], surfaces: [ObstacleMesh]? = nil, cleared: Bool = true) -> ClearanceReport {
        ClearanceEngine().evaluate(box: box, obstacles: [floor, wall] + extra, surfaces: surfaces ?? [desk],
                                   assumeCleared: cleared, trackingReliable: true)
    }

    func testItemsAreIgnoredButReported() {
        // One item where the case goes, one 5 mm from its left side.
        let items = [item(x: 0, height: 200), item(x: -220, height: 300)]
        let report = evaluate(items)
        XCTAssertFalse(report.intersection.intersects)
        XCTAssertTrue(report.support.isFullySupported, "the desk plane is known under the items")
        XCTAssertNil(report.face(.left)?.distance)
        XCTAssertEqual(report.face(.right)?.distance ?? -1, 150, accuracy: 0.01, "walls still count")

        let fit = FitEvaluator.assess(report, requirements: .pcCaseDefault)
        XCTAssertEqual(fit.verdict, .fits)
        XCTAssertTrue(fit.headline.hasSuffix("once cleared"))
        XCTAssertTrue(fit.caveats[0].contains("left side"))

        let asIs = evaluate(items, cleared: false)
        XCTAssertTrue(asIs.intersection.intersects)
        XCTAssertEqual(asIs.face(.left)?.distance ?? -1, 5, accuracy: 0.01)
    }

    func testShelfTooLowStillBlocks() {
        let shelf = quad(y: 400, half: 500, cls: .unclassified, source: .lidarMesh)
        let plane = quad(y: 400, half: 500, cls: .unclassified, source: .plane)
        let report = evaluate([shelf], surfaces: [desk, plane])
        XCTAssertEqual(FitEvaluator.assess(report, requirements: .pcCaseDefault).verdict, .doesNotFit)
    }

    func testShelfAboveIsStillMeasured() {
        let report = evaluate([quad(y: 500, half: 500, cls: .unclassified, source: .lidarMesh)])
        XCTAssertEqual(report.face(.top)?.distance ?? -1, 44, accuracy: 0.01)
    }

    func testCaseLargerThanDeskStillOverhangs() {
        let report = evaluate([], surfaces: [quad(y: 0, half: 200, cls: .table, source: .plane)])
        XCTAssertEqual(FitEvaluator.assess(report, requirements: .pcCaseDefault).verdict, .doesNotFit)
    }

    func testUnclassifiedPlaneCountsOnlyWhenTall() {
        func plane(top: Double) -> ObstacleMesh {
            let a = Vec3(-200, 0, -300), b = Vec3(-200, 0, 300), c = Vec3(-200, top, 300), d = Vec3(-200, top, -300)
            return ObstacleMesh(id: "p", source: .plane, triangles: [Triangle(a, b, c), Triangle(a, c, d)], surfaceClass: .unclassified)
        }
        XCTAssertNil(evaluate([plane(top: 500)]).face(.left)?.distance, "monitor")
        XCTAssertEqual(evaluate([plane(top: 1800)]).face(.left)?.distance ?? -1, 85, accuracy: 0.01, "wardrobe")
    }

    /// ARKit often fails to label a wall. It runs up past the case, unlike a
    /// monitor, so it must not be treated as something you can clear away.
    func testUnlabelledMeshWallStillCounts() {
        func mesh(top: Double) -> ObstacleMesh {
            var tris: [Triangle] = []
            for z in stride(from: -400.0, to: 400, by: 50) { for y in stride(from: 0.0, to: top, by: 50) {
                let a = Vec3(-175, y, z), b = Vec3(-175, y, z + 50), c = Vec3(-175, y + 50, z + 50), d = Vec3(-175, y + 50, z)
                tris += [Triangle(a, b, c), Triangle(a, c, d)]
            } }
            return ObstacleMesh(id: "m", source: .lidarMesh, triangles: tris, surfaceClass: .unclassified)
        }
        XCTAssertEqual(evaluate([mesh(top: 2000)]).face(.left)?.distance ?? -1, 60, accuracy: 0.01)
        XCTAssertNil(evaluate([mesh(top: 500)]).face(.left)?.distance, "monitor")
    }
}
