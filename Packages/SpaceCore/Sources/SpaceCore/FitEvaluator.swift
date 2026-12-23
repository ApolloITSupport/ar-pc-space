import Foundation

/// Minimum clearance the user wants on each face (airflow, cables, access).
public struct ClearanceRequirements: Codable, Sendable, Hashable {
    public var left: Millimetres
    public var right: Millimetres
    public var front: Millimetres
    public var rear: Millimetres
    public var top: Millimetres

    public init(left: Millimetres, right: Millimetres, front: Millimetres, rear: Millimetres, top: Millimetres) {
        self.left = left; self.right = right; self.front = front; self.rear = rear; self.top = top
    }

    /// Sensible defaults for a desktop PC: room for rear cables and exhaust,
    /// front intake and top exhaust. Users can change these in Settings.
    public static let pcCaseDefault = ClearanceRequirements(left: 10, right: 10, front: 50, rear: 100, top: 50)
    public static let none = ClearanceRequirements(left: 0, right: 0, front: 0, rear: 0, top: 0)

    public func value(for face: BoxFace) -> Millimetres {
        switch face {
        case .left: return left
        case .right: return right
        case .front: return front
        case .rear: return rear
        case .top: return top
        case .bottom: return 0
        }
    }

    public mutating func set(_ value: Millimetres, for face: BoxFace) {
        switch face {
        case .left: left = value
        case .right: right = value
        case .front: front = value
        case .rear: rear = value
        case .top: top = value
        case .bottom: break
        }
    }
}

public enum FitVerdict: String, Codable, Sendable, Hashable {
    /// No collision, supported, every requirement met.
    case fits
    /// Physically fits, but one or more requirements are not met.
    case tight
    /// Collides with something or overhangs a surface edge.
    case doesNotFit
    /// Not enough reliable data to say.
    case unknown
}

public struct FitAssessment: Codable, Sendable, Hashable {
    public var verdict: FitVerdict
    /// The weakest confidence of the evidence used.
    public var confidence: MeasurementConfidence
    public var headline: String
    public var reasons: [String]
    /// Caveats that do not change the verdict (e.g. unscanned directions).
    public var caveats: [String]
}

public enum FitEvaluator {
    public static func assess(_ report: ClearanceReport, requirements: ClearanceRequirements) -> FitAssessment {
        var reasons: [String] = []
        var caveats: [String] = []
        var verdict = FitVerdict.fits
        var confidence = MeasurementConfidence.measured

        func lower(_ c: MeasurementConfidence) {
            // Only measured/estimated mix into the overall confidence; a missing
            // direction is reported as a caveat instead.
            if c == .estimated, confidence == .measured { confidence = .estimated }
        }

        guard report.trackingReliable else {
            return FitAssessment(verdict: .unknown, confidence: .unavailable,
                                 headline: "Tracking limited",
                                 reasons: ["Hold the phone steady and move slowly so AR tracking can recover."],
                                 caveats: [])
        }

        // 1. Collision with real or virtual geometry.
        if report.intersection.intersects {
            verdict = .doesNotFit
            let what = report.intersection.classes.map(\.displayName).joined(separator: ", ")
            reasons.append("Overlaps detected geometry\(what.isEmpty ? "" : " (\(what))").")
            lower(report.intersection.confidence)
        } else if report.intersection.confidence == .notDetected {
            caveats.append("No scanned geometry around the case yet: scan the area to check for collisions.")
        } else {
            lower(report.intersection.confidence)
        }

        // 2. Support underneath.
        let s = report.support
        switch s.confidence {
        case .notDetected, .unavailable:
            caveats.append("No surface detected under the case.")
            if verdict == .fits { verdict = .unknown }
        default:
            lower(s.confidence)
            if s.overhangingCount >= 2 {
                verdict = .doesNotFit
                reasons.append("Overhangs the edge of the \(s.surfaceClass?.displayName.lowercased() ?? "surface") (\(s.overhangingCount) of \(s.sampleCount) support points unsupported).")
            } else if s.overhangingCount == 1 {
                if verdict == .fits { verdict = .tight }
                reasons.append("One corner is at or past the surface edge.")
            }
            if s.sunkCount >= 2 {
                caveats.append("The surface under the case looks uneven or the case is sunk into it: re-place it on the surface.")
            }
        }

        // 3. Required clearances per face.
        var unseen: [String] = []
        for fc in report.faces {
            let required = requirements.value(for: fc.face)
            switch fc.confidence {
            case .measured, .estimated:
                lower(fc.confidence)
                if let d = fc.distance, d < required {
                    if verdict == .fits { verdict = .tight }
                    reasons.append("\(fc.face.displayName): \(LengthFormat.mm(d, step: 5)) clearance, \(LengthFormat.mm(required)) wanted.")
                }
            case .notDetected:
                unseen.append(fc.face.displayName.lowercased())
            case .unavailable:
                caveats.append("\(fc.face.displayName): unavailable.")
            }
        }

        if !unseen.isEmpty {
            caveats.append("Nothing detected: \(unseen.joined(separator: ", ")). These sides may not be scanned yet.")
        }

        // 4. Items left out because the surface is assumed to be cleared.
        var toClear: [String] = []
        if report.ignoredInFootprint == true { toClear.append("where the case stands") }
        for fc in report.ignoredFaces ?? [] {
            if let d = fc.distance, d < requirements.value(for: fc.face) { toClear.append(fc.face.displayName.lowercased()) }
        }
        if !toClear.isEmpty {
            caveats.insert("Assumes you clear items: \(toClear.joined(separator: ", ")). If one is fixed in place, turn off \u{201C}Assume items are cleared\u{201D}.", at: 0)
        }

        let headline: String
        switch verdict {
        case .fits:
            headline = (confidence == .measured ? "Fits" : "Appears to fit") + (toClear.isEmpty ? "" : " once cleared")
        case .tight:
            headline = "Fits, but tight"
        case .doesNotFit:
            headline = "Does not fit"
        case .unknown:
            headline = "Not enough data"
            confidence = .notDetected
        }
        return FitAssessment(verdict: verdict, confidence: confidence, headline: headline, reasons: reasons, caveats: caveats)
    }
}
