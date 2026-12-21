import XCTest
@testable import SpaceCore

final class GeometryTests: XCTestCase {
    func testPoseRoundTrip() {
        let pose = Pose(position: Vec3(100, 20, -300), yaw: 0.7)
        let p = Vec3(12, 34, -56)
        XCTAssertTrue(pose.toLocal(pose.toWorld(p)).isApproximatelyEqual(to: p, tolerance: 1e-9))
    }

    func testYawMatchesSimdRotationConvention() {
        // A +90° rotation about +Y maps local +X to world -Z (right-handed).
        let pose = Pose(position: .zero, yaw: .pi / 2)
        XCTAssertTrue(pose.rotate(.unitX).isApproximatelyEqual(to: Vec3(0, 0, -1), tolerance: 1e-9))
        XCTAssertTrue(pose.rotate(.unitZ).isApproximatelyEqual(to: Vec3(1, 0, 0), tolerance: 1e-9))
    }

    func testRayTriangleHit() {
        let tri = Triangle(Vec3(-10, -10, 100), Vec3(10, -10, 100), Vec3(0, 10, 100))
        let ray = Ray(origin: .zero, direction: .unitZ)
        XCTAssertEqual(tri.intersect(ray, maxDistance: 1000) ?? -1, 100, accuracy: 1e-9)
        XCTAssertNil(tri.intersect(ray, maxDistance: 50))
        XCTAssertNil(tri.intersect(Ray(origin: Vec3(50, 0, 0), direction: .unitZ), maxDistance: 1000))
    }

    func testTriangleBoxOverlap() {
        let h = Vec3(10, 10, 10)
        XCTAssertTrue(Triangle(Vec3(-5, 0, 0), Vec3(5, 0, 0), Vec3(0, 5, 0)).overlapsCenteredBox(halfExtents: h))
        XCTAssertFalse(Triangle(Vec3(20, 0, 0), Vec3(30, 0, 0), Vec3(25, 5, 0)).overlapsCenteredBox(halfExtents: h))
        // Large triangle slicing through the box without any vertex inside.
        XCTAssertTrue(Triangle(Vec3(-100, -100, 0), Vec3(100, -100, 0), Vec3(0, 100, 0)).overlapsCenteredBox(halfExtents: h))
        // Large triangle in a plane just outside the box.
        XCTAssertFalse(Triangle(Vec3(-100, -100, 11), Vec3(100, -100, 11), Vec3(0, 100, 11)).overlapsCenteredBox(halfExtents: h))
    }

    func testAABBSlab() {
        let box = AABB(min: Vec3(-1, -1, 10), max: Vec3(1, 1, 12))
        XCTAssertEqual(box.intersect(Ray(origin: .zero, direction: .unitZ), maxDistance: 100) ?? -1, 10, accuracy: 1e-9)
        XCTAssertNil(box.intersect(Ray(origin: .zero, direction: .unitX), maxDistance: 100))
    }

    func testOrientedBoxFaceSamplesLieOnFaces() {
        let box = OrientedBox(pose: Pose(position: .zero, yaw: 0.3), dimensions: Dimensions(width: 230, height: 456, depth: 475))
        for face in BoxFace.allCases {
            let samples = box.faceSamplesLocal(face, perAxis: 3, inset: 10)
            XCTAssertEqual(samples.count, 9)
            let n = face.localNormal
            for s in samples {
                XCTAssertEqual(s.dot(n), box.halfExtents.dot(Vec3(abs(n.x), abs(n.y), abs(n.z))), accuracy: 1e-9)
            }
        }
    }

    func testLengthFormatting() {
        XCTAssertEqual(LengthFormat.mm(475), "475 mm")
        XCTAssertEqual(LengthFormat.cm(475), "47.5 cm")
        XCTAssertEqual(LengthFormat.cm(230), "23 cm")
        XCTAssertEqual(LengthFormat.mm(312.4, step: 5), "310 mm")
        XCTAssertEqual(LengthFormat.dimensions(Dimensions(width: 230, height: 456, depth: 475)), "230 × 456 × 475 mm")
        XCTAssertEqual(LengthFormat.clearance(312, confidence: .estimated), "≈ 310 mm")
        XCTAssertEqual(LengthFormat.clearance(nil, confidence: .notDetected), "Not detected")
    }
}
