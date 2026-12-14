import AppKit

/// Draws the flag of India, flat or waving.
///
/// What the flag looks like is FlagSpec's business. The wave only moves the cloth
/// and darkens the side turned from the light; it never tints it.
final class FlagRenderer {
    static let phases = 32
    static let heights = 12

    /// Flag height in points. The canvas adds room above and below for the wave.
    let flagHeight: CGFloat
    let scale: CGFloat
    private var flagWidth: CGFloat { flagHeight * 1.5 }
    private var maxAmplitude: CGFloat { flagHeight * 0.12 }
    var canvas: CGSize { CGSize(width: flagWidth, height: (flagHeight + 2 * maxAmplitude).rounded(.up)) }

    private lazy var columns: [CGImage] = {
        let flat = drawFlat()
        return (0..<flat.width).compactMap { flat.cropping(to: CGRect(x: $0, y: 0, width: 1, height: flat.height)) }
    }()
    private var cache: [Int: CGImage] = [:]

    // 18 points is 36 or 18 pixels: whole pixels for each of the three bands.
    init(flagHeight: CGFloat = 18, scale: CGFloat = 2) {
        self.flagHeight = flagHeight
        self.scale = scale
    }

    /// The cached frame for a phase step (0..<phases) and height step (0...heights).
    func frame(phase: Int, height: Int) -> CGImage {
        let key = height * Self.phases + phase
        if let hit = cache[key] { return hit }
        let image = render(phase: Double(phase) / Double(Self.phases), height: Double(height) / Double(Self.heights))
        cache[key] = image
        return image
    }

    /// One frame. `phase` is a fraction of a cycle, `height` 0...1.
    func render(phase: Double, height: Double) -> CGImage {
        let ctx = Self.context(canvas, scale)
        let pixelHeight = flagHeight * scale
        let midline = (canvas.height * scale - pixelHeight) / 2
        // A little movement is left at 0, so a calm flag still looks like cloth.
        let amplitude = Double(maxAmplitude * scale) * (0.2 + 0.8 * height)
        ctx.interpolationQuality = .high
        for (x, column) in columns.enumerated() {
            let u = Double(x) / Double(columns.count)
            let angle = 2 * Double.pi * (1.15 * u - phase)
            let slack = 0.3 + 0.7 * u // the hoist side is tied, the fly side is free
            let rect = CGRect(x: CGFloat(x), y: midline + CGFloat(amplitude * slack * sin(angle)),
                              width: 1, height: pixelHeight)
            ctx.setBlendMode(.normal)
            ctx.draw(column, in: rect)
            // Cloth facing the light keeps its true colour, the far side is darker.
            let slope = cos(angle) * slack * (0.35 + 0.65 * height)
            ctx.setBlendMode(.sourceAtop)
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.36 * max(-slope, 0)))
            ctx.fill(rect.insetBy(dx: 0, dy: -1))
        }
        return ctx.makeImage()!
    }

    func drawFlat() -> CGImage {
        let size = CGSize(width: flagWidth, height: flagHeight)
        let ctx = Self.context(size, scale)
        ctx.scaleBy(x: scale, y: scale)
        FlagSpec.draw(in: ctx, height: flagHeight)
        return ctx.makeImage()!
    }

    static func context(_ size: CGSize, _ scale: CGFloat) -> CGContext {
        CGContext(data: nil, width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded()),
                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
}
