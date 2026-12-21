import XCTest
@testable import SpaceCore

/// Builds synthetic "rooms" from triangles and checks the engine's numbers.
final class ClearanceEngineTests: XCTestCase {
    let xr = Dimensions(width: 230, height: 456, depth: 475)

    /// A large horizontal quad at height `y`.
    func floor(y: Double = 0, size: Double = 4000, source: ObstacleSource = .lidarMesh, cls: SurfaceClass = .floor) -> ObstacleMesh {
        let s = size / 2
        let a = Vec3(-s, y, -s), b = Vec3(s, y, -s), c = Vec3(s, y, s), d = Vec3(-s, y, s)
        return ObstacleMesh(id: "floor-\(y)", source: source, triangles: [Triangle(a, b, c), Triangle(a, c, d)], surfaceClass: cls)
    }

    /// A vertical wall in the plane z = `z`, facing either way.
    func wallZ(_ z: Double, source: ObstacleSource = .lidarMesh) -> ObstacleMesh {
        let a = Vec3(-2000, 0, z), b = Vec3(2000, 0, z), c = Vec3(2000, 2500, z), d = Vec3(-2000, 2500, z)
        return ObstacleMesh(id: "wallZ\(z)", source: source, triangles: [Triangle(a, b, c), Triangle(a, c, d)], surfaceClass: .wall)
    }

    func wallX(_ x: Double, source: ObstacleSource = .lidarMesh) -> ObstacleMesh {
        let a = Vec3(x, 0, -2000), b = Vec3(x, 0, 2000), c = Vec3(x, 2500, 2000), d = Vec3(x, 2500, -2000)
        return ObstacleMesh(id: "wallX\(x)", source: source, triangles: [Triangle(a, b, c), Triangle(a, c, d)], surfaceClass: .wall)
    }

    func testRearAndSideClearancesAreExact() {
        // Case on the floor at the origin facing +Z. Rear face is at z = -237.5.
        // Put a wall at z = -337.5 → 100 mm behind; right wall 300 mm away.
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        let obstacles = [floor(), wallZ(-337.5), wallX(115 + 300)]
        let report = ClearanceEngine().evaluate(box: box, obstacles: obstacles, trackingReliable: true)

        let rear = try! XCTUnwrap(report.face(.rear))
        XCTAssertEqual(rear.distance ?? -1, 100, accuracy: 0.01)
        XCTAssertEqual(rear.confidence, .measured)
        XCTAssertEqual(rear.nearestClass, .wall)

        let right = try! XCTUnwrap(report.face(.right))
        XCTAssertEqual(right.distance ?? -1, 300, accuracy: 0.01)

        XCTAssertEqual(report.face(.left)?.confidence, .notDetected)
        XCTAssertEqual(report.face(.top)?.confidence, .notDetected)
        XCTAssertEqual(report.nearestWall?.distance ?? -1, 100, accuracy: 0.01)
        XCTAssertEqual(report.nearestWall?.face, .rear)

        XCTAssertTrue(report.support.isFullySupported)
        XCTAssertEqual(report.support.surfaceClass, .floor)
        XCTAssertFalse(report.intersection.intersects)
        XCTAssertEqual(report.intersection.confidence, .measured)
    }

    func testRotatedCaseMeasuresAlongItsOwnAxes() {
        // Rotated 90°: local front (+Z) points to world +X. A wall at
        // x = 237.5 + 80 is therefore 80 mm in front of the case.
        let box = OrientedBox(pose: Pose(position: .zero, yaw: .pi / 2), dimensions: xr)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [floor(), wallX(237.5 + 80)], trackingReliable: true)
        XCTAssertEqual(report.face(.front)?.distance ?? -1, 80, accuracy: 0.01)
        XCTAssertEqual(report.face(.right)?.confidence, .notDetected)
    }

    func testSpaceAboveUnderDesk() {
        // Case under a desk top whose underside is at 720 mm.
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [floor(), floor(y: 720, size: 1200, cls: .table)], trackingReliable: true)
        XCTAssertEqual(report.face(.top)?.distance ?? -1, 720 - 456, accuracy: 0.01)
        XCTAssertEqual(report.face(.top)?.nearestClass, .table)
        // Space above is not a "nearest object" (that is horizontal only).
        XCTAssertNil(report.nearestObject)
    }

    func testCollisionWithWallIsDetected() {
        // Wall cuts through the back of the case.
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [floor(), wallZ(-150)], trackingReliable: true)
        // Single big triangles (2) are below the LiDAR collision threshold,
        // so use a RoomPlan-sourced wall too to check both paths.
        XCTAssertFalse(report.intersection.intersects, "two LiDAR triangles are treated as noise")

        let dense = denseWall(z: -150)
        let r2 = ClearanceEngine().evaluate(box: box, obstacles: [floor(), dense], trackingReliable: true)
        XCTAssertTrue(r2.intersection.intersects)
        XCTAssertEqual(r2.intersection.confidence, .measured)

        let r3 = ClearanceEngine().evaluate(box: box, obstacles: [floor(), wallZ(-150, source: .roomPlan(.high))], trackingReliable: true)
        XCTAssertTrue(r3.intersection.intersects)
        XCTAssertEqual(r3.intersection.confidence, .estimated)
    }

    func testFloorUnderCaseIsNotACollision() {
        // Floor slightly above the base (tracking noise of 15 mm).
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [denseFloor(y: 15)], trackingReliable: true)
        XCTAssertFalse(report.intersection.intersects)
        XCTAssertTrue(report.support.isFullySupported)
    }

    func testOverhangingDeskEdge() {
        // Desk top 600 mm deep spanning z ∈ [-300, 300] at y = 0, x ∈ [-1000, 1000].
        // Case moved forward so its front half hangs off.
        let desk = ObstacleMesh(id: "desk", source: .lidarMesh, triangles: [
            Triangle(Vec3(-1000, 0, -300), Vec3(1000, 0, -300), Vec3(1000, 0, 300)),
            Triangle(Vec3(-1000, 0, -300), Vec3(1000, 0, 300), Vec3(-1000, 0, 300)),
        ], surfaceClass: .table)
        let lowerFloor = floor(y: -740)
        let box = OrientedBox(pose: Pose(position: Vec3(0, 0, 250)), dimensions: xr)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [desk, lowerFloor], trackingReliable: true)
        XCTAssertEqual(report.support.overhangingCount, 2)
        let fit = FitEvaluator.assess(report, requirements: .none)
        XCTAssertEqual(fit.verdict, .doesNotFit)
    }

    func testRoomPlanSourceIsOnlyEstimated() {
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        let report = ClearanceEngine().evaluate(
            box: box, obstacles: [floor(source: .roomPlan(.high)), wallZ(-337.5, source: .roomPlan(.high))],
            trackingReliable: true)
        XCTAssertEqual(report.face(.rear)?.confidence, .estimated)
        XCTAssertEqual(report.face(.rear)?.distance ?? -1, 100, accuracy: 0.01)
    }

    func testLongRangeIsDowngraded() {
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [floor(), wallZ(-237.5 - 2800)], trackingReliable: true)
        XCTAssertEqual(report.face(.rear)?.confidence, .estimated)
    }

    func testTrackingLostMakesEverythingUnavailable() {
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [floor(), wallZ(-337.5)], trackingReliable: false)
        XCTAssertEqual(report.face(.rear)?.confidence, .estimated)
        XCTAssertEqual(report.face(.left)?.confidence, .unavailable)
        XCTAssertEqual(FitEvaluator.assess(report, requirements: .pcCaseDefault).verdict, .unknown)
    }

    func testFitVerdicts() {
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        // Rear 60 mm < 100 mm wanted → tight.
        let tight = ClearanceEngine().evaluate(box: box, obstacles: [floor(), wallZ(-297.5)], trackingReliable: true)
        let a = FitEvaluator.assess(tight, requirements: .pcCaseDefault)
        XCTAssertEqual(a.verdict, .tight)
        XCTAssertEqual(a.headline, "Fits, but tight")

        // Rear 150 mm → fits (other directions not detected → caveats only).
        let ok = ClearanceEngine().evaluate(box: box, obstacles: [floor(), wallZ(-387.5)], trackingReliable: true)
        let b = FitEvaluator.assess(ok, requirements: .pcCaseDefault)
        XCTAssertEqual(b.verdict, .fits)
        XCTAssertEqual(b.confidence, .measured)
        XCTAssertFalse(b.caveats.isEmpty)
    }

    func testVirtualItemsAreObstacles() {
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        let other = OrientedBox(pose: Pose(position: Vec3(115 + 50 + 115, 0, 0)), dimensions: xr)
        let id = UUID()
        let report = ClearanceEngine().evaluate(
            box: box, obstacles: [floor(), .box(other, id: id.uuidString, source: .virtualItem(id), surfaceClass: .virtualItem)],
            trackingReliable: true)
        XCTAssertEqual(report.face(.right)?.distance ?? -1, 50, accuracy: 0.01)
        XCTAssertEqual(report.nearestObject?.surfaceClass, .virtualItem)
    }

    func testNoScanDataIsNotClaimedAsClear() {
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [], trackingReliable: true)
        XCTAssertEqual(report.intersection.confidence, .notDetected)
        XCTAssertEqual(FitEvaluator.assess(report, requirements: .pcCaseDefault).verdict, .unknown)
    }

    // MARK: helpers

    /// A wall tessellated into 50 mm triangles, like a LiDAR mesh.
    func denseWall(z: Double) -> ObstacleMesh {
        var tris: [Triangle] = []
        let step = 50.0
        var x = -500.0
        while x < 500 {
            var y = 0.0
            while y < 1000 {
                let a = Vec3(x, y, z), b = Vec3(x + step, y, z), c = Vec3(x + step, y + step, z), d = Vec3(x, y + step, z)
                tris.append(Triangle(a, b, c)); tris.append(Triangle(a, c, d))
                y += step
            }
            x += step
        }
        return ObstacleMesh(id: "dense-wall", source: .lidarMesh, triangles: tris, surfaceClass: .wall)
    }

    func denseFloor(y: Double) -> ObstacleMesh {
        var tris: [Triangle] = []
        let step = 50.0
        var x = -600.0
        while x < 600 {
            var z = -600.0
            while z < 600 {
                let a = Vec3(x, y, z), b = Vec3(x + step, y, z), c = Vec3(x + step, y, z + step), d = Vec3(x, y, z + step)
                tris.append(Triangle(a, b, c)); tris.append(Triangle(a, c, d))
                z += step
            }
            x += step
        }
        return ObstacleMesh(id: "dense-floor", source: .lidarMesh, triangles: tris, surfaceClass: .floor)
    }
}
