import Foundation
import simd

/// A 3 m by 2 m flag held along its hoist, the left edge, simulated as cloth in wind.
///
/// Position-based dynamics in small steps: air pressure and gravity push a
/// grid of points, then threads pull them back to their lengths. The folds are
/// not drawn from a formula, they come out of the wind, so they never repeat.
///
/// Metres and seconds; x runs hoist to fly, y up, z towards the viewer. Row 0 is the top.
final class Cloth {
    static let columns = 73
    static let rows = 49
    static let size = SIMD2<Float>(3, 2)
    static var count: Int { columns * rows }

    private static let longestStep: Float = 1.0 / 720
    private static let clothMass: Float = 0.2 // kg per square metre
    private static let airMass: Float = 0.2 // air that has to move with the cloth
    private static let airDensity: Float = 1.2
    // The wind blows a little upward and the cloth weighs less than real bunting, so the
    // free end rises instead of hanging. More rise than this folds the green over the wheel.
    private static let rise: Float = 0.22 // of the wind's forward speed
    private static let gravity: Float = 9.81 * 0.4

    let positions = UnsafeMutablePointer<SIMD3<Float>>.allocate(capacity: count)
    private let previous = UnsafeMutablePointer<SIMD3<Float>>.allocate(capacity: count)
    private let velocities = UnsafeMutablePointer<SIMD3<Float>>.allocate(capacity: count)
    private let forces = UnsafeMutablePointer<SIMD3<Float>>.allocate(capacity: count)
    private let wind = UnsafeMutablePointer<SIMD3<Float>>.allocate(capacity: count)
    private var time: Float = 0
    private var travelled: Float = 0 // how far the air has blown past, which carries the eddies along
    private var h: Float = longestStep // the current step

    init() {
        let spacing = Self.size / SIMD2(Float(Self.columns - 1), Float(Self.rows - 1))
        for row in 0..<Self.rows {
            for column in 0..<Self.columns {
                let i = row * Self.columns + column
                positions[i] = SIMD3(Float(column) * spacing.x, Self.size.y - Float(row) * spacing.y, 0)
                previous[i] = positions[i]
                velocities[i] = .zero
                forces[i] = .zero
                wind[i] = .zero
            }
        }
    }

    deinit { for p in [positions, previous, velocities, forces, wind] { p.deallocate() } }

    /// `speed` and `height` are the intensities 0...1: how fast the flag moves and how strongly it ripples.
    func advance(by dt: Double, speed: Double, height: Double) {
        // A long stall is skipped rather than caught up with.
        // Time itself runs slower at low speed, so the cloth moves calmly, like a
        // larger flag, where a weaker wind alone would only let it droop.
        let span = Float(min(dt, 1.0 / 20) * (0.25 + 0.40 * speed))
        guard span > 0 else { return }
        blow(span, speed: Float(speed), height: Float(height))
        let steps = (span / Self.longestStep).rounded(.up)
        h = span / steps
        for _ in 0..<Int(steps) {
            pushByAir()
            move()
            rub()
        }
    }

    /// Threads rubbing on each other: neighbours even out their speeds, which
    /// calms fine shivering and leaves the large folds alone.
    private func rub() {
        let width = Self.columns
        for row in 0..<Self.rows {
            for column in 1..<width {
                let i = row * width + column
                let right = column + 1 < width ? i + 1 : i
                let above = row > 0 ? i - width : i
                let below = row + 1 < Self.rows ? i + width : i
                let mean = (velocities[i - 1] + velocities[right] + velocities[above] + velocities[below]) * 0.25
                velocities[i] += (mean - velocities[i]) * 0.12
            }
        }
    }

    /// The wind at every point. It changes slowly, so once per frame is enough.
    private func blow(_ dt: Float, speed: Float, height: Float) {
        time += dt
        let gust = 1 + (0.10 + 0.22 * height) * Noise.at(SIMD3(time * 0.45, 3.1, 7.7))
        let pace = (5 + 2.5 * speed) * gust
        travelled += pace * dt
        let swing = 0.10 + 0.14 * Noise.at(SIMD3(time * 0.17, 9.4, 1.2))
        let eddies = 0.30 + 0.50 * height
        for i in 0..<Self.count {
            let p = positions[i]
            let along = p.x - travelled * 0.62
            let large = Noise.at(SIMD3(along * 0.62, p.y * 0.40, time * 0.35))
            let small = Noise.at(SIMD3(along * 1.5 + 31, p.y * 0.95 + 5, time * 0.6))
            let lift = Noise.at(SIMD3(along * 0.8 + 71, p.y * 0.5, time * 0.4 + 13))
            wind[i] = pace * SIMD3(1, Self.rise + 0.16 * eddies * lift, swing + eddies * (large + 0.40 * small))
        }
    }

    private func pushByAir() {
        let width = Self.columns
        for i in 0..<Self.count { forces[i] = .zero }
        for row in 0..<(Self.rows - 1) {
            for column in 0..<(width - 1) {
                let a = row * width + column, b = a + 1, c = a + width, d = c + 1
                let areaNormal = cross(positions[d] - positions[a], positions[b] - positions[c]) * 0.5
                let area = length(areaNormal)
                guard area > 1e-9 else { continue }
                let normal = areaNormal / area
                let flow = wind[a] - (velocities[a] + velocities[b] + velocities[c] + velocities[d]) * 0.25
                let across = dot(flow, normal)
                let pressure = normal * (across * 1.5)
                let friction = (flow - normal * across) * 0.07
                let force = (pressure + friction) * (0.5 * Self.airDensity * area * length(flow) * 0.25)
                forces[a] += force
                forces[b] += force
                forces[c] += force
                forces[d] += force
            }
        }
    }

    private func move() {
        let (width, rows) = (Self.columns, Self.rows)
        let spacing = Self.size / SIMD2(Float(width - 1), Float(rows - 1))
        let share = spacing.x * spacing.y
        let perMass = 1 / ((Self.clothMass + Self.airMass) * share)
        let gravity = SIMD3<Float>(0, -Self.gravity * Self.clothMass / (Self.clothMass + Self.airMass), 0)
        for row in 0..<rows {
            for column in 1..<width { // column 0 is held
                let i = row * width + column
                // Edge points carry less cloth, and receive less force to match.
                let edge: Float = (column == width - 1 ? 2 : 1) * (row == 0 || row == rows - 1 ? 2 : 1)
                velocities[i] += (forces[i] * (perMass * edge) + gravity) * h
                previous[i] = positions[i]
                positions[i] += velocities[i] * h
            }
        }

        let diagonal = length(spacing)
        for row in 0..<rows {
            for column in 0..<width {
                let i = row * width + column
                if column + 1 < width { pull(i, i + 1, spacing.x, 1, column == 0) }
                if row + 1 < rows, column > 0 { pull(i, i + width, spacing.y, 1, false) }
                if row + 1 < rows, column + 1 < width {
                    pull(i, i + width + 1, diagonal, 0.25, column == 0)
                    pull(i + width, i + 1, diagonal, 0.25, column == 0)
                }
                // Points two and four apart resist creases: the cloth's stiffness. Without
                // the longer ones it buckles into ripples as fine as the grid itself.
                if column + 2 < width { pull(i, i + 2, spacing.x * 2, 0.20, column == 0) }
                if row + 2 < rows, column > 0 { pull(i, i + 2 * width, spacing.y * 2, 0.20, false) }
                if column + 4 < width { pull(i, i + 4, spacing.x * 4, 0.03, column == 0) }
                if row + 4 < rows, column > 0 { pull(i, i + 4 * width, spacing.y * 4, 0.05, false) }
            }
        }
        // No point can be farther from the hoist than its thread is long. One pass of
        // the springs above would let the cloth stretch like rubber without this.
        for row in 0..<rows {
            let tie = positions[row * width]
            for column in 2..<width {
                let i = row * width + column
                let offset = positions[i] - tie
                let limit = Float(column) * spacing.x * 1.004
                let far = length_squared(offset)
                if far > limit * limit { positions[i] = tie + offset * (limit / far.squareRoot()) }
            }
        }
        // The cloth next to the hoist is guided back to its flat place, more loosely
        // further out, so the edge stays straight and the bands leave it level.
        for row in 0..<rows {
            let held = positions[row * width]
            for (column, grip) in [(1, Float(1)), (2, 0.25), (3, 0.08), (4, 0.03)] {
                let i = row * width + column
                positions[i] += (held + SIMD3(Float(column) * spacing.x, 0, 0) - positions[i]) * grip
            }
        }
        for row in 0..<rows {
            for column in 1..<width {
                let i = row * width + column
                var velocity = (positions[i] - previous[i]) / h * 0.9998
                let speed = length(velocity)
                if speed > 30 { velocity *= 30 / speed }
                velocities[i] = velocity
            }
        }
    }

    @inline(__always)
    private func pull(_ a: Int, _ b: Int, _ rest: Float, _ stiffness: Float, _ firstIsTied: Bool) {
        let offset = positions[b] - positions[a]
        let distance = length(offset)
        guard distance > 1e-6 else { return }
        let correction = offset * ((distance - rest) / distance * stiffness)
        if firstIsTied {
            // The lower-left diagonal starts at b's row, and is tied just the same.
            positions[b] -= correction
        } else {
            positions[a] += correction * 0.5
            positions[b] -= correction * 0.5
        }
    }
}

/// Smooth gradient noise, about -1...1.
enum Noise {
    static func at(_ p: SIMD3<Float>) -> Float {
        let cell = p.rounded(.down)
        let f = p - cell
        let u = f * f * f * (f * (f * 6 - 15) + 10)
        let (x, y, z) = (Int32(cell.x), Int32(cell.y), Int32(cell.z))
        @inline(__always) func corner(_ i: Int32, _ j: Int32, _ k: Int32) -> Float {
            var h = UInt32(bitPattern: (x &+ i) &* 374_761_393 &+ (y &+ j) &* 668_265_263 &+ (z &+ k) &* 1_440_662_683)
            h = (h ^ (h >> 13)) &* 1_274_126_177
            h ^= h >> 16
            let d = f - SIMD3(Float(i), Float(j), Float(k))
            return (h & 1 == 0 ? d.x : -d.x) + (h & 2 == 0 ? d.y : -d.y) + (h & 4 == 0 ? d.z : -d.z)
        }
        @inline(__always) func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
        let near = mix(mix(corner(0, 0, 0), corner(1, 0, 0), u.x), mix(corner(0, 1, 0), corner(1, 1, 0), u.x), u.y)
        let far = mix(mix(corner(0, 0, 1), corner(1, 0, 1), u.x), mix(corner(0, 1, 1), corner(1, 1, 1), u.x), u.y)
        return mix(near, far, u.z)
    }
}
