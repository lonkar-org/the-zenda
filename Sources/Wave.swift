import Foundation

/// Turns the load into a position in the wave, smoothly.
struct Wave {
    static let slowest = 0.15 // cycles per second
    static let fastest = 0.8
    private static let easing = 0.8 // seconds; keeps a load spike from snapping the cloth

    private(set) var phase = 0.0 // 0..<1
    private(set) var speed: Double
    private(set) var height: Double

    /// Intensities are 0...1.
    init(speed: Double, height: Double) {
        self.speed = speed
        self.height = height
    }

    var cyclesPerSecond: Double { Self.slowest + (Self.fastest - Self.slowest) * speed }

    /// The phase accumulates, so a change of speed never makes the wave jump.
    mutating func advance(by dt: Double, speed targetSpeed: Double, height targetHeight: Double) {
        let step = 1 - exp(-dt / Self.easing)
        speed += (targetSpeed - speed) * step
        height += (targetHeight - height) * step
        phase = (phase + cyclesPerSecond * dt).truncatingRemainder(dividingBy: 1)
    }

    /// Time until the next distinct frame, capped at 24 fps: a slow wave wakes the CPU less.
    var frameInterval: Double { max(1.0 / 24, 1 / (cyclesPerSecond * Double(FlagRenderer.phases))) }
}
