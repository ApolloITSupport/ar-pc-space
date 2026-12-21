import CoreGraphics
import RealityKit
import UIKit

/// Procedurally generated wood-grain texture (no bundled image assets needed,
/// and no third-party imagery). Deterministic so it looks the same every run.
@MainActor
enum WoodTexture {
    private static var cache: [String: TextureResource] = [:]

    static func texture(baseHex: String) -> TextureResource? {
        if let t = cache[baseHex] { return t }
        guard let image = makeImage(baseHex: baseHex) else { return nil }
        // Synchronous API (deprecated on iOS 18 in favour of an async
        // initialiser, but still supported and simpler at model-build time).
        let texture = try? TextureResource.generate(from: image, options: .init(semantic: .color))
        if let texture { cache[baseHex] = texture }
        return texture
    }

    static func makeImage(baseHex: String, width: Int = 256, height: Int = 1024) -> CGImage? {
        let (r, g, b) = rgb(hex: baseHex)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(red: r, green: g, blue: b, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        var seed: UInt64 = 0x9E3779B97F4A7C15
        func random() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }

        // Vertical grain lines with gentle waves and varying darkness.
        let lines = 70
        for _ in 0..<lines {
            let x0 = random() * Double(width)
            let amplitude = 2 + random() * 6
            let frequency = 0.004 + random() * 0.01
            let phase = random() * .pi * 2
            let darkness = 0.06 + random() * 0.16
            let lineWidth = 0.6 + random() * 2.2
            ctx.setStrokeColor(red: r * (1 - darkness), green: g * (1 - darkness), blue: b * (1 - darkness), alpha: 0.85)
            ctx.setLineWidth(lineWidth)
            ctx.beginPath()
            var first = true
            var y = 0.0
            while y <= Double(height) {
                let x = x0 + sin(y * frequency + phase) * amplitude + sin(y * frequency * 3.1) * amplitude * 0.3
                if first { ctx.move(to: CGPoint(x: x, y: y)); first = false } else { ctx.addLine(to: CGPoint(x: x, y: y)) }
                y += 8
            }
            ctx.strokePath()
        }
        // A few lighter streaks.
        for _ in 0..<20 {
            let x = random() * Double(width)
            ctx.setFillColor(red: min(1, r * 1.12), green: min(1, g * 1.1), blue: min(1, b * 1.08), alpha: 0.18)
            ctx.fill(CGRect(x: x, y: 0, width: 1 + random() * 4, height: Double(height)))
        }
        return ctx.makeImage()
    }

    private static func rgb(hex: String) -> (CGFloat, CGFloat, CGFloat) {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return (0.66, 0.46, 0.29) }
        return (CGFloat((v >> 16) & 0xFF) / 255, CGFloat((v >> 8) & 0xFF) / 255, CGFloat(v & 0xFF) / 255)
    }
}

extension UIColor {
    convenience init(hex: String, alpha: CGFloat = 1) {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt32(s, radix: 16) ?? 0xFFFFFF
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: alpha)
    }
}
