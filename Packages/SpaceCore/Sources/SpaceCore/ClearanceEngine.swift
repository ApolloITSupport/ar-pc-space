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
    public var samplesPerAxis: Int = 5
    /// Lowest ray height above the base on vertical faces. Rays closer to the
    /// floor skim its noisy LiDAR mesh and the rounded floor/wall junction.
    public var minRayHeightAboveBase: Millimetres = 60
    /// Ignore hits on surfaces the ray meets at more than ~70° from their
    /// normal (grazing hits on noisy geometry).
    public var minIncidenceCosine: Double = 0.34
    /// A ray's hit on an ARKit-fitted plane is used instead of the mesh hit
    /// when both are within this distance (the plane is less noisy).
    public var planeAgreementTolerance: Millimetres = 50
    /// Saved-room geometry this close in front of live LiDAR geometry is the
    /// same surface, so the live measurement is used.
    public var roomPlanAgreementTolerance: Millimetres = 150
    /// Hits within this distance of the nearest one form the "nearest
    /// surface" that is plane-fitted.
    public var nearestSurfaceBand: Millimetres = 60
    /// Maximum RMS residual of a plane fit before falling back to the raw
    /// nearest hit (the nearest surface is then not planar, e.g. clutter).
    public var maxPlaneFitResidual: Millimetres = 12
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
    /// An unclassified upright surface reaching this far above the product is
    /// a wall or tall furniture, not a loose item such as a monitor.
    public var fixedHeightAboveTop: Millimetres = 200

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
    /// Raw nearest single ray hit (before noise filtering).
    public var closestHit: Millimetres?
    /// How `distance` was derived.
    public var method: DistanceMethod?
    /// RMS residual of the plane fit (noise estimate), mm.
    public var noise: Millimetres?
    /// Point on the face where `distance` applies (the closest point of the
    /// measured surface), in the product's local frame (origin at the centre
    /// of the footprint), for drawing the guide in the right place.
    public var measuredAt: Vec3?

    public enum DistanceMethod: String, Codable, Sendable, Hashable {
        /// Least-squares plane through the nearest surface's ray hits,
        /// evaluated at the closest point of the face. Averages sensor noise.
        case planeFit
        /// Nearest single hit (too few hits, or non-planar surroundings).
        case nearestHit
    }

    public init(face: BoxFace, distance: Millimetres?, medianDistance: Millimetres?, hitFraction: Double,
                nearestClass: SurfaceClass?, nearestLabel: String?, confidence: MeasurementConfidence,
                closestHit: Millimetres? = nil, method: DistanceMethod? = nil, noise: Millimetres? = nil,
                measuredAt: Vec3? = nil) {
        self.measuredAt = measuredAt
        self.closestHit = closestHit
        self.method = method
        self.noise = noise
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
    /// Loose items left out because the surface is assumed to be cleared:
    /// their distance per face, and whether any stand where the product goes.
    public var ignoredFaces: [FaceClearance]? = nil
    public var ignoredInFootprint: Bool? = nil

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

    /// `surfaces` are large horizontal planes (desk, floor, shelf). They span
    /// the gaps items leave in the mesh, so the surface is known under them.
    /// `assumeCleared` leaves loose items out and reports what was ignored.
    public func evaluate(box: OrientedBox, obstacles: [ObstacleMesh], surfaces: [ObstacleMesh] = [],
                         assumeCleared: Bool = false, trackingReliable: Bool) -> ClearanceReport {
        guard assumeCleared else {
            return evaluateAll(box: box, obstacles: obstacles, surfaces: surfaces, trackingReliable: trackingReliable)
        }
        let (fixed, loose) = splitLooseItems(obstacles, box: box)
        var report = evaluateAll(box: box, obstacles: fixed, surfaces: surfaces, trackingReliable: trackingReliable)
        let ignored = evaluateAll(box: box, obstacles: loose, surfaces: [], trackingReliable: trackingReliable)
        report.ignoredFaces = ignored.faces.filter { $0.distance != nil }
        report.ignoredInFootprint = ignored.intersection.intersects
        return report
    }

    /// Loose = scanned geometry that is not a wall, floor or ceiling and is
    /// between the surface and the product's top. Anything higher (a shelf)
    /// stays, as do upright surfaces that carry on well past the top: ARKit
    /// often leaves walls unlabelled.
    func splitLooseItems(_ obstacles: [ObstacleMesh], box: OrientedBox) -> (fixed: [ObstacleMesh], loose: [ObstacleMesh]) {
        let low = box.pose.position.y + configuration.supportTolerance
        let top = box.pose.position.y + box.dimensions.height
        let search = box.worldBounds.expanded(by: configuration.maxRange)
        let tall = top + configuration.fixedHeightAboveTop
        func column(_ t: Triangle) -> SIMD2<Int>? {
            guard abs(t.normal.y) < 0.5 else { return nil }
            let c = t.bounds.center
            return SIMD2(Int((c.x / 100).rounded(.down)), Int((c.z / 100).rounded(.down)))
        }
        // 100 mm floor cells (and neighbours, for noise) with a tall upright surface.
        var tallColumns = Set<SIMD2<Int>>()
        for mesh in obstacles where mesh.source == .lidarMesh && mesh.bounds.max.y > tall && mesh.bounds.intersects(search) {
            for (tri, cls) in zip(mesh.triangles, mesh.classes) where cls.isObjectLike && tri.bounds.max.y > tall {
                guard let c = column(tri) else { continue }
                for dx in -1...1 { for dz in -1...1 { tallColumns.insert(SIMD2(c.x + dx, c.y + dz)) } }
            }
        }
        var fixed: [ObstacleMesh] = [], loose: [ObstacleMesh] = []
        for mesh in obstacles where !mesh.triangles.isEmpty && mesh.bounds.intersects(search) {
            let isTallPlane = mesh.source == .plane && mesh.bounds.max.y > tall
            guard mesh.source.isMeasuredSensorData, !isTallPlane else { fixed.append(mesh); continue }
            let isLoose = zip(mesh.triangles, mesh.classes).map { tri, cls in
                cls.isObjectLike && tri.bounds.max.y > low && tri.bounds.min.y < top
                    && !(column(tri).map(tallColumns.contains) ?? false)
            }
            guard isLoose.contains(true) else { fixed.append(mesh); continue }
            func part(_ wanted: Bool) -> ObstacleMesh {
                let kept = mesh.triangles.indices.filter { isLoose[$0] == wanted }
                return ObstacleMesh(id: mesh.id, source: mesh.source, triangles: kept.map { mesh.triangles[$0] },
                                    classes: kept.map { mesh.classes[$0] }, label: mesh.label)
            }
            fixed.append(part(false))
            loose.append(part(true))
        }
        return (fixed, loose)
    }

    private func evaluateAll(box: OrientedBox, obstacles: [ObstacleMesh], surfaces: [ObstacleMesh],
                             trackingReliable: Bool) -> ClearanceReport {
        let cfg = configuration
        // Cull meshes far away from the box once, up front.
        let searchBounds = box.worldBounds.expanded(by: cfg.maxRange)
        let nearby = obstacles.filter { !$0.triangles.isEmpty && $0.bounds.intersects(searchBounds) }

        var faces: [FaceClearance] = []
        var nearestWall: NearestFeature?
        var nearestObject: NearestFeature?

        // Planes are matched against mesh hits per ray; the rest are cast normally.
        let planes = nearby.filter { $0.source == .plane }
        let others = nearby.filter { $0.source != .plane }

        for face in BoxFace.clearanceFaces {
            let normal = box.worldNormal(of: face)
            let samples = box.faceSamplesLocal(face, perAxis: cfg.samplesPerAxis, inset: cfg.faceInset,
                                               bottomInset: cfg.minRayHeightAboveBase)
            // Each hit with its position on the face (box-local), for fitting.
            var hits: [(hit: ObstacleHit, distance: Double, sample: Vec3)] = []
            for s in samples {
                let origin = box.toWorld(boxLocal: s) + normal * cfg.rayStartOffset
                let ray = Ray(origin: origin, direction: normal)
                guard let hit = castPreferringPlanes(ray, others: others, planes: planes) else { continue }
                let d = hit.distance + cfg.rayStartOffset
                hits.append((hit, d, s))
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

            let fraction = samples.isEmpty ? 0 : Double(hits.count) / Double(samples.count)
            guard let nearest = hits.min(by: { $0.distance < $1.distance }) else {
                faces.append(FaceClearance(face: face, distance: nil, medianDistance: nil, hitFraction: 0,
                                           nearestClass: nil, nearestLabel: nil,
                                           confidence: trackingReliable ? .notDetected : .unavailable))
                continue
            }
            let sorted = hits.map(\.distance).sorted()
            let median = sorted[sorted.count / 2]

            // Robust distance: fit a plane to the nearest surface's hits.
            let band = hits.filter { $0.distance <= nearest.distance + cfg.nearestSurfaceBand }
            var distance = nearest.distance
            var method = FaceClearance.DistanceMethod.nearestHit
            var noise: Double?
            var measuredAt = nearest.sample
            if let fit = Self.fitPlane(band.map { (Self.faceCoordinates($0.sample, face: face), $0.distance) }),
               fit.rms <= cfg.maxPlaneFitResidual {
                // Closest point of the fitted surface, only where it was hit:
                // extending a small item's slope along the face invents gaps.
                let predicted = band.map { ($0.sample, fit.predict(Self.faceCoordinates($0.sample, face: face))) }
                if let best = predicted.min(by: { $0.1 < $1.1 }) {
                    distance = max(0, best.1)
                    measuredAt = best.0
                }
                method = .planeFit
                noise = fit.rms
            }
            // Distances to wall/object features use the same refinement when
            // the nearest surface is the feature.
            if face != .top, method == .planeFit {
                if nearest.hit.surfaceClass.isWallLike, nearestWall?.face == face {
                    nearestWall?.distance = distance
                }
                if nearest.hit.surfaceClass.isObjectLike, nearestObject?.face == face {
                    nearestObject?.distance = distance
                }
            }
            faces.append(FaceClearance(
                face: face, distance: distance, medianDistance: median, hitFraction: fraction,
                nearestClass: nearest.hit.surfaceClass, nearestLabel: nearest.hit.label,
                confidence: Self.confidence(for: nearest.hit.source, distance: distance, hitFraction: fraction,
                                            cfg: cfg, tracking: trackingReliable),
                closestHit: nearest.distance, method: method, noise: noise,
                measuredAt: measuredAt + Vec3(0, box.dimensions.height / 2, 0)))
        }

        return ClearanceReport(
            faces: faces,
            nearestWall: nearestWall,
            nearestObject: nearestObject,
            support: support(box: box, obstacles: nearby, surfaces: surfaces, tracking: trackingReliable),
            intersection: intersection(box: box, obstacles: nearby, surfaces: surfaces, tracking: trackingReliable),
            trackingReliable: trackingReliable)
    }

    static func confidence(for source: ObstacleSource, distance: Double, hitFraction: Double,
                           cfg: ClearanceConfiguration, tracking: Bool) -> MeasurementConfidence {
        switch source {
        case .lidarMesh, .plane:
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

    /// Casts a ray, using an ARKit plane hit in place of the mesh hit when
    /// they agree (the plane is the flatter estimate of the same wall), but
    /// keeping a nearer mesh hit when something stands in front of the plane.
    public func castPreferringPlanes(_ ray: Ray, others: [ObstacleMesh], planes: [ObstacleMesh]) -> ObstacleHit? {
        let cfg = configuration
        func isSavedRoom(_ m: ObstacleMesh) -> Bool { if case .roomPlan = m.source { return true } else { return false } }
        let live = castLive(ray, others: others.filter { !isSavedRoom($0) }, planes: planes)
        let saved = ObstacleRaycaster.cast(ray, into: others.filter(isSavedRoom), maxDistance: cfg.maxRange,
                                           minIncidenceCosine: cfg.minIncidenceCosine)
        guard let live, let saved else { return live ?? saved }
        return saved.distance < live.distance - cfg.roomPlanAgreementTolerance ? saved : live
    }

    private func castLive(_ ray: Ray, others: [ObstacleMesh], planes: [ObstacleMesh]) -> ObstacleHit? {
        let cfg = configuration
        let meshHit = ObstacleRaycaster.cast(ray, into: others, maxDistance: cfg.maxRange,
                                             minIncidenceCosine: cfg.minIncidenceCosine)
        guard !planes.isEmpty,
              let planeHit = ObstacleRaycaster.cast(ray, into: planes, maxDistance: cfg.maxRange,
                                                    minIncidenceCosine: cfg.minIncidenceCosine) else { return meshHit }
        guard let meshHit else { return planeHit }
        if abs(meshHit.distance - planeHit.distance) <= cfg.planeAgreementTolerance { return planeHit }
        return meshHit.distance < planeHit.distance ? meshHit : planeHit
    }

    /// 2D coordinates of a box-local sample within its face plane.
    static func faceCoordinates(_ p: Vec3, face: BoxFace) -> (Double, Double) {
        switch face {
        case .left, .right: return (p.z, p.y)
        case .front, .rear: return (p.x, p.y)
        case .top, .bottom: return (p.x, p.z)
        }
    }

    struct PlaneFit {
        var a: Double, b: Double, c: Double
        var rms: Double
        func predict(_ uv: (Double, Double)) -> Double { a + b * uv.0 + c * uv.1 }
    }

    /// Least-squares fit of distance = a + b·u + c·v. Needs ≥ 4 points that
    /// are not all on one line.
    static func fitPlane(_ points: [((Double, Double), Double)]) -> PlaneFit? {
        guard points.count >= 4 else { return nil }
        let n = Double(points.count)
        // Centre u, v for numerical stability.
        let mu = points.map { $0.0.0 }.reduce(0, +) / n
        let mv = points.map { $0.0.1 }.reduce(0, +) / n
        var suu = 0.0, svv = 0.0, suv = 0.0, sud = 0.0, svd = 0.0, sd = 0.0
        for ((u0, v0), d) in points {
            let u = u0 - mu, v = v0 - mv
            suu += u * u; svv += v * v; suv += u * v; sud += u * d; svd += v * d; sd += d
        }
        let det = suu * svv - suv * suv
        guard det > 1e-6 * max(1, suu * svv) else { return nil }
        let b = (sud * svv - svd * suv) / det
        let c = (svd * suu - sud * suv) / det
        let aCentred = sd / n
        let a = aCentred - b * mu - c * mv
        var sse = 0.0
        for ((u, v), d) in points {
            let r = d - (a + b * u + c * v)
            sse += r * r
        }
        return PlaneFit(a: a, b: b, c: c, rms: (sse / n).squareRoot())
    }

    func support(box: OrientedBox, obstacles: [ObstacleMesh], surfaces: [ObstacleMesh], tracking: Bool) -> SupportReport {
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
            switch $0.source {
            case .virtualItem, .plane: return false
            default: return true
            }
        } + surfaces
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

    func intersection(box: OrientedBox, obstacles: [ObstacleMesh], surfaces: [ObstacleMesh], tracking: Bool) -> IntersectionReport {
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
        // A large surface crossing the product is a shelf, even when its mesh
        // was left out as loose. One plane triangle is enough evidence.
        for mesh in obstacles.filter({ $0.source != .plane }) + surfaces where mesh.bounds.intersects(worldBox) {
            for (i, tri) in mesh.triangles.enumerated() where tri.bounds.intersects(worldBox) {
                let local = Triangle(
                    box.toBoxLocal(tri.a) - Vec3(0, centerShiftY, 0),
                    box.toBoxLocal(tri.b) - Vec3(0, centerShiftY, 0),
                    box.toBoxLocal(tri.c) - Vec3(0, centerShiftY, 0))
                if local.overlapsCenteredBox(halfExtents: shrunkHalf) {
                    if mesh.source == .lidarMesh { lidarCount += 1 } else { otherCount += 1 }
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
