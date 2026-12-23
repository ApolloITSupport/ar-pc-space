import SpaceCore
import SwiftUI

struct ConfidenceBadge: View {
    let confidence: MeasurementConfidence

    var body: some View {
        Text(confidence.shortLabel.uppercased())
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .tracking(0.5)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(Theme.color(for: confidence))
            .background(Theme.color(for: confidence).opacity(0.15), in: Capsule())
            .accessibilityLabel(confidence.shortLabel)
    }
}

/// Large dimension readout, e.g. "W 230 mm / 23 cm".
struct DimensionTile: View {
    let label: String
    let value: Millimetres

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(LengthFormat.mm(value))
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.7)
                .lineLimit(1)
            Text(LengthFormat.cm(value))
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DimensionsRow: View {
    let dimensions: Dimensions

    var body: some View {
        HStack(spacing: 12) {
            DimensionTile(label: "WIDTH", value: dimensions.width)
            DimensionTile(label: "HEIGHT", value: dimensions.height)
            DimensionTile(label: "DEPTH", value: dimensions.depth)
        }
    }
}

/// One-line verdict.
struct VerdictCard: View {
    let assessment: FitAssessment

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: Theme.symbol(for: assessment.verdict))
                .font(.title2)
                .foregroundStyle(Theme.color(for: assessment.verdict))
            VStack(alignment: .leading, spacing: 2) {
                Text(assessment.headline)
                    .font(.headline)
                Text(confidenceText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .animation(.snappy, value: assessment)
    }

    private var confidenceText: String {
        switch assessment.confidence {
        case .measured: return "Based on live LiDAR measurements"
        case .estimated: return "Partly estimated: see the badges below"
        case .notDetected: return "Scan more of the surrounding area"
        case .unavailable: return "Tracking quality too low to measure"
        }
    }
}

/// Why the verdict was given, and what to watch for.
struct VerdictDetails: View {
    let assessment: FitAssessment

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(assessment.reasons, id: \.self) { reason in
                Label(reason, systemImage: "arrow.right.circle")
            }
            ForEach(assessment.caveats, id: \.self) { caveat in
                Label(caveat, systemImage: "info.circle").foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ClearanceRow: View {
    let title: String
    let value: String
    let detail: String?
    let confidence: MeasurementConfidence
    var warning = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.medium))
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(warning ? Theme.estimated : .primary)
            ConfidenceBadge(confidence: confidence)
                .frame(width: 92, alignment: .trailing)
        }
        .padding(.vertical, 4)
    }
}

/// All clearance values from a report, with requirements and confidence.
struct ClearanceList: View {
    let report: ClearanceReport
    let requirements: ClearanceRequirements

    var body: some View {
        VStack(spacing: 2) {
            ForEach(BoxFace.clearanceFaces, id: \.self) { face in
                if let fc = report.face(face) {
                    let required = requirements.value(for: face)
                    ClearanceRow(
                        title: face == .top ? "Space above" : face.displayName,
                        value: LengthFormat.clearance(fc.distance, confidence: fc.confidence),
                        detail: detail(for: fc, required: required),
                        confidence: fc.confidence,
                        warning: (fc.distance ?? .infinity) < required)
                }
            }
            Divider().padding(.vertical, 4)
            if let wall = report.nearestWall {
                ClearanceRow(title: "Nearest wall", value: LengthFormat.clearance(wall.distance, confidence: wall.confidence),
                             detail: wall.face.displayName, confidence: wall.confidence)
            } else {
                ClearanceRow(title: "Nearest wall", value: "Not detected", detail: "Within 3 m of the sides", confidence: .notDetected)
            }
            if let obj = report.nearestObject {
                ClearanceRow(title: "Nearest object", value: LengthFormat.clearance(obj.distance, confidence: obj.confidence),
                             detail: "\(obj.label?.capitalized ?? obj.surfaceClass.displayName) · \(obj.face.displayName)",
                             confidence: obj.confidence)
            } else {
                ClearanceRow(title: "Nearest object", value: "Not detected", detail: nil, confidence: .notDetected)
            }
            ClearanceRow(title: "Support", value: supportText, detail: report.support.surfaceClass?.displayName,
                         confidence: report.support.confidence, warning: !report.support.isFullySupported)
            ClearanceRow(title: "Collision", value: report.intersection.intersects ? "Overlap" : "None found",
                         detail: report.intersection.intersects ? report.intersection.classes.map(\.displayName).joined(separator: ", ") : nil,
                         confidence: report.intersection.confidence, warning: report.intersection.intersects)
        }
    }

    private func detail(for fc: FaceClearance, required: Millimetres) -> String? {
        var parts: [String] = []
        if let cls = fc.nearestClass { parts.append(fc.nearestLabel?.capitalized ?? cls.displayName) }
        if fc.method == .planeFit, let noise = fc.noise {
            parts.append("±\(max(1, Int(noise.rounded()))) mm")
        } else if fc.method == .nearestHit {
            parts.append("nearest point")
        }
        if required > 0 { parts.append("want \(LengthFormat.mm(required))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var supportText: String {
        let s = report.support
        if s.confidence == .notDetected || s.confidence == .unavailable { return "Unknown" }
        if s.isFullySupported { return "Stable" }
        if s.overhangingCount > 0 { return "Overhangs" }
        return "Uneven"
    }
}

/// Warns that a case's size came from the web.
struct UnverifiedSizeLabel: View {
    var body: some View {
        Label("Size found online, may not be accurate", systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(Theme.estimated)
    }
}
