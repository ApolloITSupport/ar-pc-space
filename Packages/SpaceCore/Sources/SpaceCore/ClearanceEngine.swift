import Foundation

/// How much a value can be trusted. The UI shows this next to every number.
public enum MeasurementConfidence: String, Codable, Sendable, Hashable, Comparable {
    /// Derived from live LiDAR geometry, with good ray agreement, at a
    /// distance where the sensor is reliable, while tracking is normal.
    case measured
    /// Derived from approximations (RoomPlan boxes, few agreeing rays,
    /// long range, or degraded tracking).
    case estimated
    /// No geometry was found. The space may be clear, or simply unscanned.
    case notDetected
    /// Could not be evaluated (e.g. tracking lost).
    case unavailable

    private var rank: Int {
        switch self {
        case .measured: return 0
        case .estimated: return 1
        case .notDetected: return 2
        case .unavailable: return 3
        }
    }

    public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }

    public var shortLabel: String {
        switch self {
        case .measured: return "Measured"
        case .estimated: return "Estimated"
        case .notDetected: return "Not detected"
        case .unavailable: return "Unavailable"
        }
    }
}

public struct ClearanceConfiguration: Sendable, Hashable {
    /// Rays per face = samplesPerAxis².
    public var samplesPerAxis: Int = 3
    /// Rays start this far inside the face edges.
    public var faceInset: Millimetres = 15
    /// Rays start this far outside the face, so the face itself is not hit.
    public var rayStartOffset: Millimetres = 2
    /// Furthest distance searched.
    public var maxRange: Millimetres = 3000
    /// Beyond this distance LiDAR-derived values are downgraded to estimated.
    /// (The LiDAR scanner's useful range is about 5 m, but mesh quality falls
    /// off well before that.)
    public var reliableLidarRange: Millimetres = 2500
    /// Fraction of a face's rays that must hit for a "measured" value.
    public var minHitFractionForMeasured: Double = 0.34
    /// Intersection test shrinks the box by this much on the sides/top...
    public var intersectionSideTolerance: Millimetres = 12
    /// ...and raises the bottom by this much, so the supporting surface and its
    /// LiDAR noise (typically ±1–2 cm) are not reported as a collision.
    public var intersectionBottomTolerance: Millimetres = 30
    /// LiDAR triangles needed inside the box before reporting a collision.
    public var minLidarTrianglesForCollision: Int = 4
    /// Vertical tolerance for "resting on a surface".
    public var supportTolerance: Millimetres = 25

    public init() {}
}

/// Clearance on one face of the product.
public struct FaceClearance: Sendable, Hashable, Codable {
    public var face: BoxFace
    /// Nearest obstruction distance from the face, if any was found.
    public var distance: Millimetres?
    /// Median of the rays that hit (less sensitive to single noisy triangles).
    public var medianDistance: Millimetres?
    public var hitFraction: Double
    public var nearestClass: SurfaceClass?
    public var nearestLabel: String?
    public var confidence: MeasurementConfidence

    public init(face: BoxFace, distance: Millimetres?, medianDistance: Millimetres?, hitFraction: Double,
                nearestClass: SurfaceClass?, nearestLabel: String?, confidence: MeasurementConfidence) {
        self.face = face
        self.distance = distance
        self.medianDistance = medianDistance
        self.hitFraction = hitFraction
        self.nearestClass = nearestClass
        self.nearestLabel = nearestLabel
        self.confidence = confidence
    }
}

public struct NearestFeature: Sendable, Hashable, Codable {
    public var distance: Millimetres
    public var face: BoxFace
    public var surfaceClass: SurfaceClass
    public var label: String?
    public var confidence: MeasurementConfidence
}

public struct SupportReport: Sendable, Hashable, Codable {
    /// Sample points under the footprint (4 corners + centre).
    public var sampleCount: Int
    /// Samples resting on a surface within tolerance.
    public var supportedCount: Int
    /// Samples with a surface found well below (overhanging an edge).
    public var overhangingCount: Int
    /// Samples where the surface is above the base (product sunk into it).
    public var sunkCount: Int
    public var surfaceClass: SurfaceClass?
    /// Largest gap found below the base, mm.
    public var maxGap: Millimetres?
    public var confidence: MeasurementConfidence

    public var isFullySupported: Bool { supportedCount == sampleCount }
}

public struct IntersectionReport: Sendable, Hashable, Codable {
    public var intersectingTriangles: Int
    public var classes: [SurfaceClass]
    public var intersects: Bool
    public var confidence: MeasurementConfidence
}

public struct ClearanceReport: Sendable, Hashable, Codable {
    public var faces: [FaceClearance]
    public var nearestWall: NearestFeature?
    public var nearestObject: NearestFeature?
    public var support: SupportReport
    public var intersection: IntersectionReport
    public var trackingReliable: Bool

    public func face(_ f: BoxFace) -> FaceClearance? { faces.first { $0.face == f } }
}

/// Computes clearances around an oriented box against scanned geometry by
/// casting rays outward from each face. Pure and deterministic, so it is
/// unit-tested without a device.
public struct ClearanceEngine: Sendable {
    public var configuration: ClearanceConfiguration

    public init(configuration: ClearanceConfiguration = .init()) {
        self.configuration = configuration
    }

    public func evaluate(box: OrientedBox, obstacles: [ObstacleMesh], trackingReliable: Bool) -> ClearanceReport {
        let cfg = configuration
        // Cull meshes far away from the box once, up front.
        let searchBounds = box.worldBounds.expanded(by: cfg.maxRange)
        let nearby = obstacles.filter { !$0.triangles.isEmpty && $0.bounds.intersects(searchBounds) }

        var faces: [FaceClearance] = []
        var nearestWall: NearestFeature?
        var nearestObject: NearestFeature?

        for face in BoxFace.clearanceFaces {
            let normal = box.worldNormal(of: face)
            var hits: [ObstacleHit] = []
            let samples = box.faceSamplesLocal(face, perAxis: cfg.samplesPerAxis, inset: cfg.faceInset)
            for s in samples {
                let origin = box.toWorld(boxLocal: s) + normal * cfg.rayStartOffset
                let ray = Ray(origin: origin, direction: normal)
                if let hit = ObstacleRaycaster.cast(ray, into: nearby, maxDistance: cfg.maxRange) {
                    hits.append(hit)
                    let d = hit.distance + cfg.rayStartOffset
                    let conf = Self.confidence(for: hit.source, distance: d, hitFraction: 1, cfg: cfg, tracking: trackingReliable)
                    if face != .top {
                        if hit.surfaceClass.isWallLike, d < (nearestWall?.distance ?? .infinity) {
                            nearestWall = NearestFeature(distance: d, face: face, surfaceClass: hit.surfaceClass, label: hit.label, confidence: conf)
                        }
                        if hit.surfaceClass.isObjectLike, d < (nearestObject?.distance ?? .infinity) {
                            nearestObject = NearestFeature(distance: d, face: face, surfaceClass: hit.surfaceClass, label: hit.label, confidence: conf)
                        }
                    }
                }
            }

            let fraction = samples.isEmpty ? 0 : Double(hits.count) / Double(samples.count)
            if let nearest = hits.min(by: { $0.distance < $1.distance }) {
                let distances = hits.map { $0.distance + cfg.rayStartOffset }.sorted()
                let median = distances[distances.count / 2]
                let minD = nearest.distance + cfg.rayStartOffset
                faces.append(FaceClearance(
                    face: face, distance: minD, medianDistance: median, hitFraction: fraction,
                    nearestClass: nearest.surfaceClass, nearestLabel: nearest.label,
                    confidence: Self.confidence(for: nearest.source, distance: minD, hitFraction: fraction, cfg: cfg, tracking: trackingReliable)))
            } else {
                faces.append(FaceClearance(face: face, distance: nil, medianDistance: nil, hitFraction: 0,
                                           nearestClass: nil, nearestLabel: nil,
                                           confidence: trackingReliable ? .notDetected : .unavailable))
            }
        }

        return ClearanceReport(
            faces: faces,
            nearestWall: nearestWall,
            nearestObject: nearestObject,
            support: support(box: box, obstacles: nearby, tracking: trackingReliable),
            intersection: intersection(box: box, obstacles: nearby, tracking: trackingReliable),
            trackingReliable: trackingReliable)
    }

    static func confidence(for source: ObstacleSource, distance: Double, hitFraction: Double,
                           cfg: ClearanceConfiguration, tracking: Bool) -> MeasurementConfidence {
        switch source {
        case .lidarMesh:
            if tracking, distance <= cfg.reliableLidarRange, hitFraction >= cfg.minHitFractionForMeasured {
                return .measured
            }
            return .estimated
        case .roomPlan:
            return .estimated
        case .virtualItem:
            // Distance to another virtual product is exact geometry, but the
            // products themselves are only as well placed as tracking allows.
            return tracking ? .measured : .estimated
        }
    }

    func support(box: OrientedBox, obstacles: [ObstacleMesh], tracking: Bool) -> SupportReport {
        let cfg = configuration
        let h = box.halfExtents
        let inset = 10.0
        let points = [
            Vec3(-(h.x - inset), 0, -(h.z - inset)), Vec3(h.x - inset, 0, -(h.z - inset)),
            Vec3(-(h.x - inset), 0, h.z - inset), Vec3(h.x - inset, 0, h.z - inset), .zero,
        ]
        // Start rays a little above the base so a surface the product has sunk
        // into (by tracking noise) is still found.
        let lift = cfg.supportTolerance + 10
        var supported = 0, overhang = 0, sunk = 0, anyHit = 0, lidarHits = 0
        var classes: [SurfaceClass: Int] = [:]
        var maxGap: Double?
        let ignoreVirtual = obstacles.filter {
            if case .virtualItem = $0.source { return false }
            return true
        }
        for p in points {
            let origin = box.pose.toWorld(p) + Vec3(0, lift, 0)
            let ray = Ray(origin: origin, direction: Vec3(0, -1, 0))
            guard let hit = ObstacleRaycaster.cast(ray, into: ignoreVirtual, maxDistance: 2000 + lift) else { continue }
            anyHit += 1
            if hit.source.isMeasuredSensorData { lidarHits += 1 }
            let gap = hit.distance - lift
            maxGap = Swift.max(maxGap ?? -.infinity, gap)
            if abs(gap) <= cfg.supportTolerance {
                supported += 1
                classes[hit.surfaceClass, default: 0] += 1
            } else if gap > cfg.supportTolerance {
                overhang += 1
            } else {
                sunk += 1
            }
        }
        let dominant = classes.max { $0.value < $1.value }?.key
        let confidence: MeasurementConfidence
        if anyHit == 0 {
            confidence = tracking ? .notDetected : .unavailable
        } else if tracking && lidarHits == anyHit {
            confidence = .measured
        } else {
            confidence = .estimated
        }
        return SupportReport(sampleCount: points.count, supportedCount: supported, overhangingCount: overhang,
                             sunkCount: sunk, surfaceClass: dominant, maxGap: maxGap, confidence: confidence)
    }

    func intersection(box: OrientedBox, obstacles: [ObstacleMesh], tracking: Bool) -> IntersectionReport {
        let cfg = configuration
        let h = box.halfExtents
        // Shrunken box, raised off the supporting surface.
        let bottomRaise = cfg.intersectionBottomTolerance
        let shrunkHalf = Vec3(
            Swift.max(1, h.x - cfg.intersectionSideTolerance),
            Swift.max(1, h.y - (bottomRaise + cfg.intersectionSideTolerance) / 2),
            Swift.max(1, h.z - cfg.intersectionSideTolerance))
        let centerShiftY = (bottomRaise - cfg.intersectionSideTolerance) / 2
        let worldBox = box.worldBounds

        var lidarCount = 0, otherCount = 0
        var classes = Set<SurfaceClass>()
        for mesh in obstacles where mesh.bounds.intersects(worldBox) {
            for (i, tri) in mesh.triangles.enumerated() where tri.bounds.intersects(worldBox) {
                let local = Triangle(
                    box.toBoxLocal(tri.a) - Vec3(0, centerShiftY, 0),
                    box.toBoxLocal(tri.b) - Vec3(0, centerShiftY, 0),
                    box.toBoxLocal(tri.c) - Vec3(0, centerShiftY, 0))
                if local.overlapsCenteredBox(halfExtents: shrunkHalf) {
                    if mesh.source.isMeasuredSensorData { lidarCount += 1 } else { otherCount += 1 }
                    classes.insert(mesh.classes[i])
                }
            }
        }
        let lidarIntersects = lidarCount >= cfg.minLidarTrianglesForCollision
        let otherIntersects = otherCount > 0
        // "No collision" is only a measurement if LiDAR geometry actually covers
        // the space around the product; otherwise the area may be unscanned.
        let scanBounds = worldBox.expanded(by: 300)
        let lidarCoversArea = obstacles.contains { $0.source.isMeasuredSensorData && $0.bounds.intersects(scanBounds) }
        let confidence: MeasurementConfidence
        if !tracking {
            confidence = .unavailable
        } else if lidarIntersects {
            confidence = .measured
        } else if otherIntersects {
            confidence = .estimated
        } else if lidarCoversArea {
            confidence = .measured
        } else if !obstacles.isEmpty {
            confidence = .estimated
        } else {
            confidence = .notDetected
        }
        return IntersectionReport(intersectingTriangles: lidarCount + otherCount,
                                  classes: classes.sorted { $0.rawValue < $1.rawValue },
                                  intersects: lidarIntersects || otherIntersects,
                                  confidence: confidence)
    }
}
