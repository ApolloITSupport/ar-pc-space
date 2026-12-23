import Foundation

/// A case size read from web page text.
public struct FoundDimensions: Hashable, Sendable {
    public var dimensions: Dimensions
    /// The page said which number is which. If not, the smallest is taken as
    /// the width, and height and depth may be swapped.
    public var isLabelled: Bool
}

/// Finds PC case sizes such as "475 (L) × 230 (W) × 456 (H) mm" in text.
/// shortcut: only reads sizes written as A × B × C, not three separate table
/// rows; the user can type those in.
public enum DimensionFinder {
    public static let plausible: ClosedRange<Millimetres> = 90...900

    private static let axis = "(length|depth|width|height|[LDWH])(?![a-z])"
    private static let regex: NSRegularExpression = {
        let s = "[ \\t\\u00A0]*"
        let unit = "(mm|cm|inches|inch|in|\"|”|″)"
        // The last lookahead leaves an "(H x W x D)" legend for `order(in:)`.
        let item = "(?:\\b\(axis)\(s)[:.]?\(s))?(?<![\\d.,])(\\d{1,4}(?:[.,]\\d{1,2})?)\(s)\(unit)?\(s)(?:\\(?\(axis)\\)?(?!\\s*[x×✕*/]\\s*[a-z]))?\(s)\(unit)?"
        return try! NSRegularExpression(pattern: [item, item, item].joined(separator: "\(s)[x×✕*]\(s)"),
                                        options: .caseInsensitive)
    }()
    private static let orderRegex = try! NSRegularExpression(
        pattern: "\\b([LDWH])[a-z]*\\s*[x×✕*/]\\s*([LDWH])[a-z]*\\s*[x×✕*/]\\s*([LDWH])[a-z]*\\b", options: .caseInsensitive)

    /// Best guesses first: labelled sizes, then the ones seen most often.
    public static func find(in text: String) -> [FoundDimensions] {
        let ns = text as NSString
        var counts: [FoundDimensions: Int] = [:]
        var order: [FoundDimensions] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let found = parse(match, in: ns) else { continue }
            if counts[found] == nil { order.append(found) }
            counts[found, default: 0] += 1
        }
        return order.enumerated().sorted { a, b in
            if a.element.isLabelled != b.element.isLabelled { return a.element.isLabelled }
            let (ca, cb) = (counts[a.element]!, counts[b.element]!)
            return ca == cb ? a.offset < b.offset : ca > cb
        }.map(\.element)
    }

    private static func parse(_ m: NSTextCheckingResult, in text: NSString) -> FoundDimensions? {
        func group(_ i: Int) -> String? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : text.substring(with: r)
        }
        // Five groups per number: label, value, unit, label, unit.
        let values = (0..<3).compactMap { group($0 * 5 + 2).flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) } }
        guard values.count == 3 else { return nil }

        let start = max(0, m.range.location - 60)
        let line = text.substring(with: NSRange(location: start, length: m.range.location - start))
        let before = line.components(separatedBy: .newlines).suffix(2).joined(separator: " ")
        // The shipping box is bigger than the case.
        if before.range(of: "\\b(carton|packag\\w*|shipping|box)\\b[^,;]*$", options: [.regularExpression, .caseInsensitive]) != nil {
            return nil
        }

        let scale: Double
        switch (0..<3).compactMap({ group($0 * 5 + 5) ?? group($0 * 5 + 3) }).last?.lowercased() {
        case "mm": scale = 1
        case "cm": scale = 10
        case nil:
            guard values.allSatisfy({ $0 >= plausible.lowerBound }) else { return nil }
            scale = 1
        default: scale = 25.4
        }
        let mm = values.map { ($0 * scale).rounded() }
        guard mm.allSatisfy(plausible.contains) else { return nil }

        var axes = (0..<3).compactMap { (group($0 * 5 + 1) ?? group($0 * 5 + 4))?.prefix(1).uppercased() }
        if axes.count != 3 {
            let end = m.range.location + m.range.length
            let after = text.substring(with: NSRange(location: end, length: min(40, text.length - end)))
            axes = order(in: after, anchored: true) ?? order(in: before, anchored: false) ?? []
        }
        let names = axes.map { $0 == "L" ? "D" : $0 }
        if let w = names.firstIndex(of: "W"), let h = names.firstIndex(of: "H"), let d = names.firstIndex(of: "D") {
            return FoundDimensions(dimensions: Dimensions(width: mm[w], height: mm[h], depth: mm[d]), isLabelled: true)
        }
        let w = mm.firstIndex(of: mm.min()!)!
        let rest = mm.indices.filter { $0 != w }
        // "W × H × D" puts height first; "D × W × H" puts it last.
        let (h, d) = w == 0 ? (rest[0], rest[1]) : (rest[1], rest[0])
        return FoundDimensions(dimensions: Dimensions(width: mm[w], height: mm[h], depth: mm[d]), isLabelled: false)
    }

    /// Letters of an "L × W × H" legend: right after the size, or the last one before it.
    private static func order(in text: String, anchored: Bool) -> [String]? {
        let ns = text as NSString
        let matches = orderRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard let m = anchored ? matches.first(where: { $0.range.location <= 3 }) : matches.last else { return nil }
        return (1...3).map { ns.substring(with: m.range(at: $0)).uppercased() }
    }
}
