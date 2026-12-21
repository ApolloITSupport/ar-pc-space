import Foundation

/// Formats millimetre values for display. The app always shows millimetres and
/// centimetres; values are never converted to imperial internally.
public enum LengthFormat {
    /// "475 mm". `step` rounds to a coarser increment (e.g. 5 mm for sensor
    /// values, so the display does not imply more precision than LiDAR has).
    public static func mm(_ value: Millimetres, step: Double = 1) -> String {
        let rounded = (value / step).rounded() * step
        return "\(Int(rounded)) mm"
    }

    /// "47.5 cm".
    public static func cm(_ value: Millimetres, step: Double = 1) -> String {
        let rounded = (value / step).rounded() * step
        let cm = rounded / 10
        if cm.rounded() == cm { return "\(Int(cm)) cm" }
        return String(format: "%.1f cm", cm)
    }

    /// "475 mm · 47.5 cm".
    public static func both(_ value: Millimetres, step: Double = 1) -> String {
        "\(mm(value, step: step)) · \(cm(value, step: step))"
    }

    /// Sensor-derived distance with a confidence marker: estimated values get
    /// a leading "≈", and values are rounded to 5 mm.
    public static func clearance(_ value: Millimetres?, confidence: MeasurementConfidence) -> String {
        switch confidence {
        case .measured:
            return value.map { mm($0, step: 5) } ?? "—"
        case .estimated:
            return value.map { "≈ " + mm($0, step: 5) } ?? "—"
        case .notDetected:
            return "Not detected"
        case .unavailable:
            return "—"
        }
    }

    /// "230 × 456 × 475 mm" (W × H × D).
    public static func dimensions(_ d: Dimensions) -> String {
        "\(Int(d.width.rounded())) × \(Int(d.height.rounded())) × \(Int(d.depth.rounded())) mm"
    }
}
