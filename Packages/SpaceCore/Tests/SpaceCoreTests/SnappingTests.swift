import XCTest
@testable import SpaceCore

final class SnappingTests: XCTestCase {
    let xr = Dimensions(width: 230, height: 456, depth: 475)
    let req = ClearanceRequirements.pcCaseDefault // rear 100, sides 10
    let snapper = PlacementSnapper()
    /// Wall along the X axis at z = 0; the room is at +Z.
    let rearWall = SnapWall(id: "rear", point: Vec3(0, 1200, 0), normal: Vec3(0, 0, -1), halfLength: 1500)
    /// Wall along the Z axis at x = 0; the room is at +X.
    let sideWall = SnapWall(id: "side", point: Vec3(0, 1200, 1000), normal: Vec3(1, 0, 0), halfLength: 1500)

    func degrees(_ d: Double) -> Double { d * .pi / 180 }

    func rearGap(_ pose: Pose) -> Double {
        // With yaw 0 the rear face is at z = position.z − depth/2.
        pose.position.z - xr.depth / 2
    }

    func testSlightlySkewedCaseSquaresUpAndSnapsToRearClearance() {
        let pose = Pose(position: Vec3(500, 0, xr.depth / 2 + 120), yaw: degrees(3))
        let result = snapper.snap(pose, dimensions: xr, walls: [rearWall], requirements: req)
        XCTAssertTrue(result.yawSnapped)
        XCTAssertEqual(result.pose.yaw, 0, accuracy: 1e-9)
        XCTAssertEqual(rearGap(result.pose), 100, accuracy: 1e-6)
        XCTAssertEqual(result.faces.map(\.face), [.rear])
        XCTAssertEqual(result.pose.position.x, 500, accuracy: 1e-9, "snapping must only move towards the wall")
    }

    func testCloseToWallSnapsFlush() {
        let pose = Pose(position: Vec3(0, 0, xr.depth / 2 + 20), yaw: 0)
        let result = snapper.snap(pose, dimensions: xr, walls: [rearWall], requirements: req)
        XCTAssertEqual(rearGap(result.pose), 0, accuracy: 1e-6)
    }

    func testStronglyRotatedCaseIsLeftAlone() {
        let pose = Pose(position: Vec3(0, 0, xr.depth / 2 + 110), yaw: degrees(20))
        let result = snapper.snap(pose, dimensions: xr, walls: [rearWall], requirements: req)
        XCTAssertFalse(result.didSnap)
        XCTAssertEqual(result.pose, pose)
    }

    func testFarFromWallOnlySquaresRotation() {
        let pose = Pose(position: Vec3(0, 0, xr.depth / 2 + 400), yaw: degrees(-4))
        let result = snapper.snap(pose, dimensions: xr, walls: [rearWall], requirements: req)
        XCTAssertTrue(result.yawSnapped)
        XCTAssertTrue(result.faces.isEmpty)
        XCTAssertEqual(rearGap(result.pose), 400, accuracy: 1e-6)
    }

    func testSquaresToSideOnOrientationToo() {
        // Turned ~90°: a side faces the wall. Snaps to exactly 90°.
        let pose = Pose(position: Vec3(0, 0, 600), yaw: degrees(87))
        let (snapped, did) = snapper.snapYaw(pose, dimensions: xr, walls: [rearWall])
        XCTAssertTrue(did)
        XCTAssertEqual(snapped.yaw, degrees(90), accuracy: 1e-9)
    }

    func testCornerSnapsBothWalls() {
        let pose = Pose(position: Vec3(xr.width / 2 + 25, 0, xr.depth / 2 + 90), yaw: degrees(2))
        let result = snapper.snap(pose, dimensions: xr, walls: [rearWall, sideWall], requirements: req)
        XCTAssertEqual(result.pose.yaw, 0, accuracy: 1e-9)
        XCTAssertEqual(rearGap(result.pose), 100, accuracy: 1e-6)
        XCTAssertEqual(result.pose.position.x - xr.width / 2, 10, accuracy: 1e-6, "left side snaps to its 10 mm requirement")
        XCTAssertEqual(Set(result.faces.map(\.face)), [.rear, .left])
    }

    func testWallBesideTheCaseIsIgnored() {
        let shortWall = SnapWall(id: "short", point: Vec3(3000, 1200, 0), normal: Vec3(0, 0, 1), halfLength: 300)
        let pose = Pose(position: Vec3(0, 0, xr.depth / 2 + 110), yaw: degrees(2))
        let result = snapper.snap(pose, dimensions: xr, walls: [shortWall], requirements: req)
        XCTAssertFalse(result.didSnap)
    }

    func testWallNormalSignDoesNotMatter() {
        let flipped = SnapWall(id: "rear", point: Vec3(0, 1200, 0), normal: Vec3(0, 0, 1), halfLength: 1500)
        let pose = Pose(position: Vec3(0, 0, xr.depth / 2 + 120), yaw: 0)
        let result = snapper.snap(pose, dimensions: xr, walls: [flipped], requirements: req)
        XCTAssertEqual(rearGap(result.pose), 100, accuracy: 1e-6)
    }

    /// The guide is drawn where the clearance was measured: for a skewed
    /// case that is the corner nearest the wall.
    func testMeasuredAtIsTheClosestCorner() {
        let yaw = degrees(8)
        let box = OrientedBox(pose: Pose(position: .zero, yaw: yaw), dimensions: xr)
        let wall = ObstacleMesh.box(OrientedBox(pose: Pose(position: Vec3(0, 0, -600)),
                                                dimensions: Dimensions(width: 3000, height: 2400, depth: 100)),
                                    id: "wall", source: .lidarMesh, surfaceClass: .wall, label: nil)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [wall], trackingReliable: true)
        let at = report.face(.rear)?.measuredAt
        XCTAssertNotNil(at)
        // Rotating +8° about Y moves local +X towards −Z, so the right-hand
        // rear corner (+X) is the one nearest the wall at −Z.
        XCTAssertGreaterThan(at?.x ?? 0, 0)
        XCTAssertEqual(at?.z ?? 0, -xr.depth / 2, accuracy: 1e-6)
        XCTAssertGreaterThanOrEqual(at?.y ?? 0, 60 - 1e-6, "measured above the minimum ray height")
    }
}
