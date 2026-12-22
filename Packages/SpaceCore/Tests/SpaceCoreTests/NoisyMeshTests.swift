import XCTest
@testable import SpaceCore

/// Synthetic LiDAR-like meshes: small triangles with vertex jitter, like
/// ARKit scene reconstruction (typical noise ±1–2 cm).
final class NoisyMeshTests: XCTestCase {
    let xr = Dimensions(width: 230, height: 456, depth: 475)

    struct RNG {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        mutating func jitter(_ amplitude: Double) -> Double { (next() * 2 - 1) * amplitude }
    }

    /// Grid mesh: `point(u, v)` maps grid coordinates (mm) to a world point;
    /// `noise` is added along `noiseAxis`.
    func grid(id: String, cls: SurfaceClass, uRange: ClosedRange<Double>, vRange: ClosedRange<Double>, step: Double = 30,
              noise: Double, noiseAxis: Vec3, seed: UInt64, point: (Double, Double) -> Vec3) -> ObstacleMesh {
        var rng = RNG(state: seed)
        let nu = Int((uRange.upperBound - uRange.lowerBound) / step), nv = Int((vRange.upperBound - vRange.lowerBound) / step)
        var verts: [[Vec3]] = []
        for i in 0...nu {
            var row: [Vec3] = []
            for j in 0...nv {
                let u = uRange.lowerBound + Double(i) * step, v = vRange.lowerBound + Double(j) * step
                row.append(point(u, v) + noiseAxis * rng.jitter(noise))
            }
            verts.append(row)
        }
        var tris: [Triangle] = []
        for i in 0..<nu { for j in 0..<nv {
            tris.append(Triangle(verts[i][j], verts[i + 1][j], verts[i + 1][j + 1]))
            tris.append(Triangle(verts[i][j], verts[i + 1][j + 1], verts[i][j + 1]))
        } }
        return ObstacleMesh(id: id, source: .lidarMesh, triangles: tris, surfaceClass: cls)
    }

    func noisyFloor(noise: Double = 20) -> ObstacleMesh {
        grid(id: "floor", cls: .floor, uRange: -1500...1500, vRange: -1500...1500, noise: noise, noiseAxis: .unitY, seed: 7) { u, v in
            Vec3(u, 0, v)
        }
    }

    /// Wall in the plane z = `z` (behind the case), noisy along Z.
    func noisyRearWall(z: Double, noise: Double = 15) -> ObstacleMesh {
        grid(id: "wall", cls: .wall, uRange: -1500...1500, vRange: 0...2400, noise: noise, noiseAxis: .unitZ, seed: 11) { u, v in
            Vec3(u, v, z)
        }
    }

    /// Bug 1: rays near the base must not hit a bumpy floor and report tiny
    /// side clearances.
    func testBumpyFloorDoesNotCreateFakeClearances() {
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [noisyFloor()], trackingReliable: true)
        for face in BoxFace.horizontalFaces {
            XCTAssertNil(report.face(face)?.distance, "\(face) should see nothing, got \(String(describing: report.face(face)?.distance))")
        }
        XCTAssertNil(report.nearestObject)
    }

    /// Bug 2: a noisy wall 100 mm behind the case must read ≈ 100 mm, not the
    /// most pessimistic noise sample.
    func testNoisyWallDistanceIsAccurate() {
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [noisyFloor(), noisyRearWall(z: -237.5 - 100)],
                                                trackingReliable: true)
        let rear = report.face(.rear)
        XCTAssertEqual(rear?.distance ?? -1, 100, accuracy: 6)
        XCTAssertEqual(rear?.confidence, .measured)
        XCTAssertEqual(report.nearestWall?.distance ?? -1, 100, accuracy: 6)
    }

    /// A wall at an angle: clearance is the gap at the closest corner.
    func testAngledWallUsesClosestEdge() {
        // Case rotated 8° relative to a clean wall 150 mm behind its centre line.
        let yaw = 8.0 * .pi / 180
        let box = OrientedBox(pose: Pose(position: .zero, yaw: yaw), dimensions: xr)
        let wall = noisyRearWall(z: -400, noise: 10)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [noisyFloor(), wall], trackingReliable: true)
        // Exact closest gap from the rear face's sampled region to the wall.
        let samples = box.faceSamplesLocal(.rear, perAxis: 5, inset: ClearanceConfiguration().faceInset)
        let n = box.worldNormal(of: .rear)
        let exact = samples.map { s -> Double in
            let p = box.toWorld(boxLocal: s)
            return (p.z - (-400)) / -n.z
        }.min()!
        XCTAssertEqual(report.face(.rear)?.distance ?? -1, exact, accuracy: 8)
    }

    /// An object in front of the wall must not be averaged away.
    func testSmallObjectInFrontOfWallIsKept() {
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        // A 100 mm wide post 40 mm behind the case's right half, wall 300 mm behind.
        let post = ObstacleMesh.box(OrientedBox(pose: Pose(position: Vec3(60, 0, -237.5 - 40 - 50)),
                                                dimensions: Dimensions(width: 100, height: 800, depth: 100)),
                                    id: "post", source: .lidarMesh, surfaceClass: .object)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [noisyFloor(), noisyRearWall(z: -237.5 - 300), post],
                                                trackingReliable: true)
        XCTAssertEqual(report.face(.rear)?.distance ?? -1, 40, accuracy: 3)
        XCTAssertEqual(report.face(.rear)?.nearestClass, .object)
    }

    /// Wall planes fitted by ARKit are preferred over the bumpier mesh.
    func testPlaneAnchorRefinesWallDistance() {
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        let z = -237.5 - 120
        let plane = ObstacleMesh(id: "plane", source: .plane, triangles: [
            Triangle(Vec3(-1500, 0, z), Vec3(1500, 0, z), Vec3(1500, 2400, z)),
            Triangle(Vec3(-1500, 0, z), Vec3(1500, 2400, z), Vec3(-1500, 2400, z)),
        ], surfaceClass: .wall)
        let report = ClearanceEngine().evaluate(box: box, obstacles: [noisyFloor(), noisyRearWall(z: z, noise: 25), plane],
                                                trackingReliable: true)
        XCTAssertEqual(report.face(.rear)?.distance ?? -1, 120, accuracy: 1)
        XCTAssertEqual(report.face(.rear)?.confidence, .measured)
    }

    /// A skewed item beside only the front of the case: the fit must not be
    /// extended along the whole side, where there is nothing.
    func testShortSkewedItemIsNotExtrapolated() {
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        // Face runs z 100...240, from 100 mm away at z = 100 to 140 mm at z = 240.
        let item = grid(id: "item", cls: .object, uRange: 100...240, vRange: 0...456, step: 20, noise: 0, noiseAxis: .unitX, seed: 1) { u, v in
            Vec3(115 + 100 + (u - 100) * 40 / 140, v, u)
        }
        let right = ClearanceEngine().evaluate(box: box, obstacles: [item], trackingReliable: true).face(.right)
        XCTAssertEqual(right?.distance ?? -1, 104, accuracy: 6)
    }

    /// A saved room's approximate wall must not replace the live LiDAR wall.
    func testLiveWallBeatsSavedRoomWall() {
        let box = OrientedBox(pose: Pose(position: .zero), dimensions: xr)
        let saved = ObstacleMesh(id: "saved", source: .roomPlan(.high), triangles: noisyRearWall(z: -237.5 - 60, noise: 0).triangles, surfaceClass: .wall)
        let rear = ClearanceEngine().evaluate(box: box, obstacles: [noisyRearWall(z: -237.5 - 100, noise: 0), saved],
                                              trackingReliable: true).face(.rear)
        XCTAssertEqual(rear?.distance ?? -1, 100, accuracy: 0.01)
        XCTAssertEqual(rear?.confidence, .measured)
    }
}
