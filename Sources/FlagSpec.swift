import CoreGraphics
import Foundation

/// The National Flag of India as the Bureau of Indian Standards specifies it:
/// IS 1:1968 (second revision) with Amendments 1 to 4. Both flags are drawn from this.
/// https://law.resource.org/pub/in/bis/S12/is.1.1968.pdf
///
/// Lengths are the millimetres of flag size 2, 3600 x 2400; the other sizes are
/// the same drawing scaled, but for rounding in the smallest.
enum FlagSpec {
    // Clause 2.1 and 2.2, Table 5: 3:2, three panels of equal width.
    static let length: CGFloat = 3600
    static let width: CGFloat = 2400

    // Table 6 and Figure 4. The letters are the standard's own.
    enum Chakra {
        static let J: CGFloat = 740 // outside diameter
        static let K: CGFloat = 640 // diameter inside the rim, where the spokes end in a point
        static let L: CGFloat = 64 // outside edge to the top of a bump; the hub is 2L across
        static let N: CGFloat = 8 // spoke width at the hub; 3N at its widest, on a circle 4L across
        static let spokes = 24
    }

    /// A colour as the standard's note to clause 3.1.2.2 gives it: measured from the flag
    /// presented to the Constituent Assembly on 22 July 1947, under illuminant C.
    struct Measured {
        let x, y, brightness: Double
    }
    static let measuredSaffron = Measured(x: 0.538, y: 0.360, brightness: 21.5)
    static let measuredWhite = Measured(x: 0.313, y: 0.319, brightness: 72.6)
    static let measuredGreen = Measured(x: 0.288, y: 0.395, brightness: 8.9)

    static let saffron = screenColour(measuredSaffron)
    static let white = screenColour(measuredWhite)
    static let green = screenColour(measuredGreen)
    /// The standard asks for "navy blue" and gives no figures for it, only a sealed
    /// sample. This is the plain definition of navy on screens, #000080.
    static let navy = CGColor(srgbRed: 0, green: 0, blue: 128.0 / 255, alpha: 1)

    /// Linear sRGB of a measured colour: adapted from illuminant C to the screen's D65
    /// (Bradford), with the flag's white cloth as bright as the screen's white can show
    /// it. All colours share that one scale, so their relative brightness is as measured.
    static func linear(_ c: Measured) -> [Double] {
        let white = adapted(measuredWhite).max()!
        return adapted(c).map { $0 / white }
    }

    private static func adapted(_ c: Measured) -> [Double] {
        func times(_ m: [[Double]], _ v: [Double]) -> [Double] { m.map { $0[0] * v[0] + $0[1] * v[1] + $0[2] * v[2] } }
        func xyz(_ x: Double, _ y: Double, _ brightness: Double) -> [Double] {
            [x * brightness / y, brightness, (1 - x - y) * brightness / y]
        }
        let bradford = [[0.8951, 0.2664, -0.1614], [-0.7502, 1.7135, 0.0367], [0.0389, -0.0685, 1.0296]]
        let back = [[0.9869929, -0.1470543, 0.1599627], [0.4323053, 0.5183603, 0.0492912], [-0.0085287, 0.0400428, 0.9684867]]
        let toRGB = [[3.2404542, -1.5371385, -0.4985314], [-0.9692660, 1.8760108, 0.0415560], [0.0556434, -0.2040259, 1.0572252]]
        let c65 = times(bradford, xyz(0.3127, 0.3290, 1)), c31 = times(bradford, xyz(0.31006, 0.31616, 1))
        let cone = times(bradford, xyz(c.x, c.y, c.brightness))
        return times(toRGB, times(back, (0..<3).map { cone[$0] * c65[$0] / c31[$0] }))
    }

    private static func screenColour(_ c: Measured) -> CGColor {
        let v = linear(c).map { CGFloat($0 <= 0.0031308 ? 12.92 * max($0, 0) : 1.055 * pow(min($0, 1), 1 / 2.4) - 0.055) }
        return CGColor(srgbRed: v[0], green: v[1], blue: v[2], alpha: 1)
    }

    /// Draws the flat flag into a rectangle of 3:2, origin at the bottom left.
    static func draw(in ctx: CGContext, height: CGFloat) {
        ctx.saveGState()
        ctx.scaleBy(x: height / width, y: height / width)
        for (i, colour) in [green, white, saffron].enumerated() {
            ctx.setFillColor(colour)
            ctx.fill(CGRect(x: 0, y: CGFloat(i) * width / 3, width: length, height: width / 3))
        }
        ctx.translateBy(x: length / 2, y: width / 2)
        ctx.setFillColor(navy)
        ctx.addPath(chakra)
        ctx.fillPath()
        ctx.restoreGState()
    }

    /// Figure 4, centred on the origin: one outline, filled, so no overlap is drawn twice.
    static let chakra: CGPath = {
        typealias C = Chakra
        func circle(_ diameter: CGFloat) -> CGPath {
            CGPath(ellipseIn: CGRect(x: -diameter / 2, y: -diameter / 2, width: diameter, height: diameter), transform: nil)
        }
        var shape = circle(C.J).subtracting(circle(C.K)).union(circle(2 * C.L))
        let bump = C.L - (C.J - C.K) / 2 // what L reaches beyond the rim, and so the bump's radius
        let spoke = CGMutablePath()
        spoke.addLines(between: [
            CGPoint(x: 0, y: -C.N / 2), CGPoint(x: C.L, y: -C.N / 2), CGPoint(x: 2 * C.L, y: -1.5 * C.N), CGPoint(x: C.K / 2, y: 0),
            CGPoint(x: 2 * C.L, y: 1.5 * C.N), CGPoint(x: C.L, y: C.N / 2), CGPoint(x: 0, y: C.N / 2)])
        spoke.closeSubpath()
        for i in 0..<C.spokes {
            let turn = 2 * CGFloat.pi / CGFloat(C.spokes)
            let along = CGAffineTransform(rotationAngle: CGFloat(i) * turn)
            let between = CGAffineTransform(rotationAngle: (CGFloat(i) + 0.5) * turn)
            shape = shape.union(spoke.copy(using: [along])!)
            let dot = CGRect(x: C.K / 2 - bump, y: -bump, width: 2 * bump, height: 2 * bump)
            shape = shape.union(CGPath(ellipseIn: dot, transform: [between]))
        }
        return shape
    }()
}
