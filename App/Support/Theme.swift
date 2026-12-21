import SwiftUI
import SpaceCore

enum Theme {
    static let accent = Color(red: 0.98, green: 0.72, blue: 0.42)       // warm wood
    static let background = Color(red: 0.04, green: 0.04, blue: 0.05)
    static let card = Color.white.opacity(0.06)
    static let cardStroke = Color.white.opacity(0.08)
    static let measured = Color(red: 0.30, green: 0.85, blue: 0.55)
    static let estimated = Color(red: 1.0, green: 0.74, blue: 0.25)
    static let unknown = Color.white.opacity(0.45)
    static let danger = Color(red: 1.0, green: 0.38, blue: 0.35)

    static func color(for confidence: MeasurementConfidence) -> Color {
        switch confidence {
        case .measured: return measured
        case .estimated: return estimated
        case .notDetected, .unavailable: return unknown
        }
    }

    static func color(for verdict: FitVerdict) -> Color {
        switch verdict {
        case .fits: return measured
        case .tight: return estimated
        case .doesNotFit: return danger
        case .unknown: return unknown
        }
    }

    static func symbol(for verdict: FitVerdict) -> String {
        switch verdict {
        case .fits: return "checkmark.seal.fill"
        case .tight: return "exclamationmark.triangle.fill"
        case .doesNotFit: return "xmark.octagon.fill"
        case .unknown: return "questionmark.circle.fill"
        }
    }
}

struct CardBackground: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.cardStroke))
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View { modifier(CardBackground(padding: padding)) }
}

extension Color {
    /// "#RRGGBB" → Color.
    init(hex: String) {
        let (r, g, b) = Color.rgb(hex: hex)
        self.init(red: r, green: g, blue: b)
    }

    static func rgb(hex: String) -> (Double, Double, Double) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return (1, 1, 1) }
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }
}
