import AppKit
import simd
import UniformTypeIdentifiers

/// A picture's pixels, rows counted from the top.
private struct Pixels {
    struct Colour {
        let r, g, b: Int
        func near(_ c: CGColor, _ slack: Int) -> Bool {
            zip([r, g, b], c.components!).allSatisfy { abs($0 - Int(($1 * 255).rounded())) <= slack }
        }
    }
    let width, height: Int
    private let bytes: [UInt8]

    init(_ image: CGImage) {
        let ctx = FlagRenderer.context(CGSize(width: image.width, height: image.height), 1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        (width, height) = (image.width, image.height)
        let packed = UnsafeRawBufferPointer(start: ctx.data!, count: ctx.bytesPerRow * image.height)
        let rowBytes = ctx.bytesPerRow
        bytes = (0..<image.height).flatMap { packed[($0 * rowBytes)..<($0 * rowBytes + image.width * 4)] }
    }

    subscript(x: Int, y: Int) -> Colour {
        let i = (y * width + x) * 4
        return Colour(r: Int(bytes[i]), g: Int(bytes[i + 1]), b: Int(bytes[i + 2]))
    }
}

/// The command-line modes the build and the tests use; none of them shows the menu bar item.
enum Tools {
    static func run(_ arguments: [String]) -> Int32? {
        guard let mode = arguments.first else { return nil }
        switch (mode, arguments.dropFirst().first) {
        case ("--self-test", _): return selfTest()
        case ("--load", _):
            let sampler = LoadSampler()
            Thread.sleep(forTimeInterval: 2)
            let load = sampler.sample()
            print(String(format: "cpu %.1f%%\ngpu %@\nmemory %.1f%%", load.cpu * 100,
                         load.gpu.map { String(format: "%.1f%%", $0 * 100) } ?? "not reported", load.memory * 100))
            return 0
        case ("--preview", let path?): return write(preview(), path)
        case ("--flat", let path?): return write(FlagRenderer(flagHeight: FlagSpec.width, scale: 1).drawFlat(), path)
        case ("--picture", let path?): return picture(Double(arguments.dropFirst(2).first ?? "") ?? 23).map { write($0, path) } ?? 1
        case ("--preview-window", let path?): return previewWindow().map { write($0, path) } ?? 1
        case ("--iconset", let path?): return iconset(path)
        default: return nil // e.g. arguments macOS adds at launch
        }
    }

    private static func selfTest() -> Int32 {
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print("\(ok ? "ok  " : "FAIL") \(what)")
            if !ok { failures += 1 }
        }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
        let load = Load(cpu: 0.2, memory: 0.7, gpu: 0.6)
        check(near(Drive(source: .cpu, response: .direct).intensity(for: load), 0.2), "cpu, direct")
        check(near(Drive(source: .cpu, response: .inverse).intensity(for: load), 0.8), "cpu, inverse")
        check(near(Drive(source: .memory, response: .direct).intensity(for: load), 0.7), "memory, direct")
        check(near(Drive(source: .memory, response: .inverse).intensity(for: load), 0.3), "memory, inverse")
        check(near(Drive(source: .compute, response: .direct).intensity(for: load), 0.4), "cpu and gpu combined is their average")
        check(near(Drive(source: .compute, response: .direct).intensity(for: Load(cpu: 0.2, memory: 0)), 0.2), "combined without a gpu is cpu")
        check(near(Drive(source: .higher, response: .direct).intensity(for: load), 0.7), "higher of the two")
        check(near(Drive(source: .steady, response: .inverse).intensity(for: load), 0.5), "steady ignores load")
        check(Drive(source: .cpu, response: .direct).intensity(for: Load(cpu: 1.4, memory: 0)) == 1, "clamped to 1")

        var wave = Wave(speed: 0, height: 0)
        for _ in 0..<240 { wave.advance(by: 1.0 / 24, speed: 1, height: 1) }
        check(wave.speed > 0.99 && wave.height > 0.99, "eases to the target")
        check(near(Wave(speed: 1, height: 0).cyclesPerSecond, Wave.fastest), "full intensity is the fastest wave")
        var before = wave
        before.advance(by: 1.0 / 24, speed: 0, height: 1)
        let step = (before.phase - wave.phase + 1).truncatingRemainder(dividingBy: 1)
        check(step < 0.08, "a sudden drop in load does not jump the wave")
        check(Wave(speed: 0, height: 0).frameInterval > Wave(speed: 1, height: 0).frameInterval, "a slow wave draws fewer frames")

        check([0, 0.074, 0.7, 0.999, 1].map(AppDelegate.padded) == ["00%", "07%", "70%", "100", "100"], "percentages keep one width")

        let cloth = Cloth()
        for _ in 0..<600 { cloth.advance(by: 1.0 / 60, speed: 1, height: 1) }
        let points = (0..<Cloth.count).map { cloth.positions[$0] }
        check(points.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }, "the cloth survives ten seconds of full wind")
        let reach = points.indices.map { simd_distance(points[$0], points[$0 - $0 % Cloth.columns]) / Cloth.size.x }.max()!
        check(reach > 0.7 && reach < 1.01, "the cloth flies and does not stretch")
        for _ in 0..<12 { cloth.advance(by: 1.0 / 60, speed: 0, height: 0) }
        let moved = points.indices.map { simd_distance(points[$0], cloth.positions[$0]) }.max()!
        check(moved > 0.02, "the cloth keeps moving")
        let level = (0..<Cloth.rows).allSatisfy { row in
            let edge = cloth.positions[row * Cloth.columns], next = cloth.positions[row * Cloth.columns + 1]
            return edge.x == 0 && edge.z == 0 && abs(next.y - edge.y) < 1e-4
        }
        let breeze = Cloth()
        var height: Float = 0
        for i in 0..<1800 {
            breeze.advance(by: 1.0 / 60, speed: 0.7, height: 0.3)
            guard i >= 600 else { continue }
            height += (0..<Cloth.rows).map { breeze.positions[($0 + 1) * Cloth.columns - 1].y }.reduce(0, +) / Float(Cloth.rows) / 1200
        }
        check(height > Cloth.size.y / 2, String(format: "the wind lifts the free end: %+.2f m", height - Cloth.size.y / 2))
        check(level, "the left edge is straight and the bands leave it level")

        func hex(_ c: CGColor) -> String { c.components!.prefix(3).map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined() }
        print("     saffron \(hex(FlagSpec.saffron)) white \(hex(FlagSpec.white)) green \(hex(FlagSpec.green)) navy \(hex(FlagSpec.navy))")
        let pixels = Pixels(FlagRenderer(flagHeight: FlagSpec.width, scale: 1).drawFlat())
        check(pixels.width == 3600 && pixels.height == 2400, "the flag is 3:2")
        let hoist = (0..<2400).map { pixels[100, $0] }
        let bands = [FlagSpec.saffron, FlagSpec.white, FlagSpec.green].map { c in hoist.filter { $0.near(c, 1) }.count }
        check(bands == [800, 800, 800], "three equal bands, saffron on top: \(bands)")
        // Read the wheel back off the picture, along rays from the centre: 1 pixel is 1 mm.
        func navy(_ radius: Double, _ degrees: Double) -> Bool {
            let a = degrees * .pi / 180
            return pixels[Int(1800 + radius * cos(a)), Int(1200 - radius * sin(a))].near(FlagSpec.navy, 90)
        }
        func edges(_ degrees: Double, from start: Int, to end: Int) -> [Int] {
            (start..<end).filter { navy(Double($0) + 0.5, degrees) != navy(Double($0) - 0.5, degrees) }
        }
        func match(_ found: [Int], _ wanted: [Int]) -> Bool { found.count == wanted.count && zip(found, wanted).allSatisfy { abs($0 - $1) <= 1 } }
        let gaps = (0..<24).allSatisfy { match(edges(Double($0) * 15 + 7.5, from: 0, to: 400), [64, 306, 370]) }
        check(gaps, "hub 2L, bumps to L and rim J are right in all 24 gaps")
        check((0..<24).allSatisfy { match(edges(Double($0) * 15 + 4, from: 200, to: 400), [320, 370]) }, "the rim is K to J")
        func turns(_ radius: Double) -> (count: Int, width: Double) {
            let steps = 72000
            let hits = (0..<steps).map { navy(radius, Double($0) * 360 / Double(steps)) }
            let starts = hits.indices.filter { hits[$0] && !hits[($0 + steps - 1) % steps] }.count
            return (starts, Double(hits.filter { $0 }.count) / Double(steps) * 2 * .pi * radius / Double(max(starts, 1)))
        }
        let (inner, widest) = (turns(68), turns(128))
        check(inner.count == 24 && widest.count == 24, "24 spokes")
        check(abs(inner.width - 9) < 1 && abs(widest.width - 24) < 1, String(format: "spokes are N at the hub and 3N at 4L: %.1f and %.1f mm", inner.width, widest.width))

        // The window: cloth hanging flat has to show the same colours after all the lighting.
        if let scene = FlagScene(), let picture = scene.snapshot(Cloth(), width: 960, height: 640, time: 0, dark: false) {
            let shown = Pixels(picture)
            for (name, colour, y) in [("saffron", FlagSpec.saffron, 1.667), ("white", FlagSpec.white, 1.0), ("green", FlagSpec.green, 0.333)] {
                var sum = [0, 0, 0], count = 0
                for px in 560..<700 { // clear of the wheel, averaged over the weave
                    for dy in -20...20 {
                        let p = shown[px + (name == "white" ? 60 : 0), Int(320 - (y - 1.03) * 213.3) + dy]
                        sum = [sum[0] + p.r, sum[1] + p.g, sum[2] + p.b]
                        count += 1
                    }
                }
                let mean = Pixels.Colour(r: sum[0] / count, g: sum[1] / count, b: sum[2] / count)
                check(mean.near(colour, 4), "\(name) in the window is \(String(format: "%02X%02X%02X", mean.r, mean.g, mean.b))")
            }
        }

        let suite = "org.lonkar.zenda.self-test"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        check(Settings(defaults: defaults).speed == Drive(source: .memory, response: .direct), "default speed follows memory")
        check(Settings(defaults: defaults).height == Drive(source: .compute, response: .direct), "default ripples follow cpu and gpu")
        Settings(defaults: defaults).height = Drive(source: .higher, response: .inverse)
        check(Settings(defaults: defaults).height == Drive(source: .higher, response: .inverse), "a choice is remembered")
        defaults.set("junk", forKey: "speedSource")
        check(Settings(defaults: defaults).speed.source == .memory, "an unknown stored value falls back")
        defaults.removePersistentDomain(forName: suite)
        return failures == 0 ? 0 : 1
    }

    /// Calm, middling and strong waves at four phases, large and at menu bar size, on light and dark.
    private static func preview() -> CGImage {
        let large = FlagRenderer(flagHeight: 80, scale: 2)
        let small = FlagRenderer()
        let cell = CGSize(width: 150, height: 120)
        let ctx = FlagRenderer.context(CGSize(width: cell.width * 8, height: cell.height * 3 + 50), 2)
        ctx.scaleBy(x: 2, y: 2)
        for side in 0..<2 {
            let grey: CGFloat = side == 0 ? 0.93 : 0.13
            ctx.setFillColor(CGColor(srgbRed: grey, green: grey, blue: grey, alpha: 1))
            ctx.fill(CGRect(x: CGFloat(side) * cell.width * 4, y: 0, width: cell.width * 4, height: cell.height * 3 + 50))
            for phase in 0..<4 {
                let x = (CGFloat(side * 4 + phase) * cell.width + 15).rounded()
                for height in 0..<3 {
                    let (p, h) = (Double(phase) / 4, Double(height) / 2)
                    ctx.draw(large.render(phase: p, height: h),
                             in: CGRect(origin: CGPoint(x: x, y: CGFloat(height) * cell.height + 50 + 6), size: large.canvas))
                    ctx.draw(small.render(phase: p, height: h),
                             in: CGRect(origin: CGPoint(x: x + CGFloat(height) * 40, y: 14), size: small.canvas))
                }
            }
        }
        return ctx.makeImage()!
    }

    /// The window as it looks some seconds into an ordinary day's load, for the README.
    private static func picture(_ seconds: Double) -> CGImage? {
        let cloth = Cloth()
        for _ in 0..<Int(seconds * 60) { cloth.advance(by: 1.0 / 60, speed: 0.7, height: 0.35) }
        return FlagScene()?.snapshot(cloth, width: 1440, height: 960, time: 40, dark: false)
    }

    /// The window's drawing: calm, middling and strong, light above dark, some seconds apart.
    private static func previewWindow() -> CGImage? {
        guard let scene = FlagScene() else { return nil }
        let (width, height) = (960, 640)
        let ctx = FlagRenderer.context(CGSize(width: width * 3, height: height * 2), 1)
        for column in 0..<3 {
            let cloth = Cloth()
            let strength = Double(column) / 2
            for row in [1, 0] {
                for _ in 0..<300 { cloth.advance(by: 1.0 / 60, speed: strength, height: strength) }
                guard let image = scene.snapshot(cloth, width: width, height: height, time: Double(column * 40), dark: row == 0)
                else { return nil }
                ctx.draw(image, in: CGRect(x: column * width, y: row * height, width: width, height: height))
            }
        }
        return ctx.makeImage()
    }

    private static func iconset(_ directory: String) -> Int32 {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let side = CGFloat(points * scale)
                let ctx = FlagRenderer.context(CGSize(width: side, height: side), 1)
                let plate = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: side * 0.1, dy: side * 0.1)
                ctx.addPath(CGPath(roundedRect: plate, cornerWidth: side * 0.18, cornerHeight: side * 0.18, transform: nil))
                ctx.setFillColor(CGColor(srgbRed: 0.86, green: 0.91, blue: 0.96, alpha: 1))
                ctx.fillPath()
                let flag = FlagRenderer(flagHeight: (side * 0.4).rounded(), scale: 1)
                let size = flag.canvas
                ctx.draw(flag.render(phase: 0.1, height: 0.8),
                         in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                guard write(ctx.makeImage()!, directory + "/" + name) == 0 else { return 1 }
            }
        }
        return 0
    }

    private static func write(_ image: CGImage, _ path: String) -> Int32 {
        guard let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return 1 }
        CGImageDestinationAddImage(out, image, nil)
        return CGImageDestinationFinalize(out) ? 0 : 1
    }
}
