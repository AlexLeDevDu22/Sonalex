import CoreGraphics
import Foundation

/// The living cover: its outline follows the sound. Shared by the app's Now Playing and the Mac's lock
/// screen; same formula on Android (`CoverPulse.kt`).
///
/// - the sound pushes it out of its frame in slow, wide waves that leap on the beats;
/// - a silence pulls it in, smaller than the cover, which is cropped; it springs back with the sound;
/// - a new song's cover opens in the middle of the old one, with that same living outline, until it
///   has covered it: the transition is the visualizer itself.
/// The picture never zooms: only its outline moves.
final class CoverPulse {
    /// How far the waves can go on each side of the cover (parts of its side).
    struct Room {
        var left = 0.48, right = 0.48, up = 0.48, down = 0.24
    }

    static let rings = 3
    /// Directions measured around the cover, clockwise from the right.
    static let directions = 120
    /// How visible each ring is: the cover's own, then two veils.
    static let veils: [Double] = [1, 0.55, 0.28]

    /// The spectrum, eased and blended with its neighbours: swells, no teeth.
    private(set) var soft: [Double]
    /// The beat on a loose spring.
    private(set) var burst = 0.0
    private(set) var phase = 0.0
    /// 1: the cover is whole (a little more when it springs back); 0: pulled in by a silence.
    private(set) var open = 1.0
    /// How far (0…1) each ring goes out, direction after direction.
    private(set) var pushes = [[Double]](repeating: [Double](repeating: 0, count: directions), count: rings)
    /// How square each ring is.
    private(set) var squareness = [Double](repeating: 30, count: rings)
    /// 0: paused, the cover is at rest.
    private(set) var awake = 0.0

    private var levels: [Double]
    private var openSpeed = 0.0
    private var loud = 0.0
    /// How loud the song has been lately: a silence is a silence compared to it.
    private var usual = 0.05
    private var energy = 0.0
    private var beat = 0.0
    private var burstSpeed = 0.0
    private var previous = [Double](repeating: 0, count: 12)
    private var fluxMean = 0.0
    private var fluxVariance = 0.0
    private var lastBeat = 0.0
    private var last = 0.0
    private static let blend = (0...10).map { exp(-Double($0 * $0) / 24) }
    private static let around = (0...7).map { exp(-Double($0 * $0) / 18) }

    init(bands: Int) {
        levels = [Double](repeating: 0, count: bands)
        soft = levels
    }

    /// Nothing moves any more: no need to draw again.
    var resting: Bool { awake < 0.004 && abs(open - 1) < 0.004 }

    /// - Parameter heard: the spectrum (0…1); nil when it plays somewhere we can't hear.
    /// - Returns: the time since the last step.
    @discardableResult
    func step(_ t: TimeInterval, heard: [Double]?, playing: Bool) -> Double {
        let dt = last == 0 ? 1.0 / 60 : min(max(t - last, 0), 0.1)
        last = t
        let count = levels.count
        var target = [Double](repeating: 0, count: count)
        var wanted = 1.0
        if playing {
            if let heard, heard.count == count {
                // Contrast: what's steady stays low, what hits jumps out.
                target = heard.map { min(1, 1.2 * pow(min(max($0, 0), 1), 1.4)) }
                kick(t, dt, heard)
                wanted = opening(heard, dt)
            } else {
                // Playing somewhere we can't hear: a quiet swell.
                for j in 0..<count {
                    let bar = Double(j)
                    let swell: Double = 0.8 + 0.2 * sin(t * 1.3 + bar * 0.3)
                    target[j] = 0.28 * exp(-bar / 18) * swell
                }
            }
        }
        awake += ((playing ? 1 : 0) - awake) * (1 - exp(-7 * dt))
        for j in 0..<count { levels[j] += (target[j] - levels[j]) * (1 - exp(-(target[j] > levels[j] ? 16 : 5) * dt)) }
        for j in 0..<count {
            var sum = 0.0
            var weights = 0.0
            for d in -10...10 {
                let w = Self.blend[abs(d)]
                sum += levels[min(abs(j + d), count - 1)] * w
                weights += w
            }
            soft[j] = sum / weights
        }
        energy += (levels.reduce(0, +) / Double(count) - energy) * (1 - exp(-4 * dt))
        beat *= exp(-5 * dt)
        spring(dt, towards: wanted)
        phase += dt * (0.5 + energy * 1.4 + beat * 1.2)
        for r in 0..<Self.rings { measure(r) }
        return dt
    }

    private func spring(_ dt: Double, towards wanted: Double) {
        // In small steps: a spring blows up on a slow frame.
        let steps = max(1, Int((dt * 120).rounded(.up)))
        let h = dt / Double(steps)
        for _ in 0..<steps {
            let pull: Double = (beat - burst) * 320 - burstSpeed * 20
            burstSpeed += pull * h
            burst += burstSpeed * h
            // Out with a bounce, in without.
            let out = wanted > open
            let k: Double = out ? 170 : 55
            let damping: Double = 2 * k.squareRoot() * (out ? 0.5 : 0.95)
            openSpeed += ((wanted - open) * k - openSpeed * damping) * h
            open += openSpeed * h
        }
    }

    /// How open the cover should be: whole with the sound, pulled in by a silence.
    private func opening(_ heard: [Double], _ dt: Double) -> Double {
        let level = heard.reduce(0, +) / Double(heard.count)
        loud += (level - loud) * (1 - exp(-(level > loud ? 25 : 9) * dt))
        usual = max(usual * exp(-dt / 10), loud, 0.05)
        let x = min(max((loud / usual - 0.28) / 0.32, 0), 1)
        return x * x * (3 - 2 * x)
    }

    /// A beat: a jump of the lows above their recent behaviour.
    private func kick(_ t: TimeInterval, _ dt: Double, _ heard: [Double]) {
        guard dt > 0 else { return }
        var flux = 0.0
        for j in previous.indices {
            flux += max(0, heard[j] - previous[j])
            previous[j] = heard[j]
        }
        let a = 1 - exp(-dt / 0.6)
        let delta = flux - fluxMean
        fluxMean += delta * a
        fluxVariance += (delta * delta - fluxVariance) * a
        if flux > fluxMean + 1.5 * fluxVariance.squareRoot() + 0.04, t - lastBeat > 0.22 {
            lastBeat = t
            beat = 1
        }
    }

    private func measure(_ r: Int) {
        let n = Self.directions
        let whole = min(max(open, 0), 1)
        let strength = whole * whole * awake
        var raw = [Double](repeating: 0, count: n)
        for i in 0..<n { raw[i] = push(Double(i) / Double(n) * 2 * Double.pi, r) * strength }
        var mean = 0.0
        for i in 0..<n {
            var sum = 0.0
            var weights = 0.0
            for d in -7...7 {
                let w = Self.around[abs(d)]
                sum += raw[(i + d + n) % n] * w
                weights += w
            }
            pushes[r][i] = sum / weights
            mean += sum / weights / Double(n)
        }
        // A square at rest, rounder as it swells or is pulled in.
        squareness[r] = 5 + 25 * whole * exp(-mean * 5)
    }

    private func push(_ angle: Double, _ r: Int) -> Double {
        let fr = Double(r)
        let lobes: Double = r == 0 ? 2 : 3
        let drift: Double = phase * (0.22 + 0.06 * fr) * (r == 1 ? -1 : 1)
        let place: Double = 0.5 - 0.5 * cos(lobes * angle + 2.1 * fr + drift)
        let turn: Double = r == 1 ? 4 * angle + 0.7 * phase : 3 * angle - 0.9 * phase
        let wave: Double = 0.5 + 0.5 * sin(turn + 1.7 * fr)
        let hit: Double = max(burst, -0.1) * (0.46 + 0.08 * fr)
        let level: Double = spectrum(place * 0.7) * (0.95 + 0.15 * fr)
        let bounce: Double = max(open - 1, 0) * 0.8
        let v: Double = 0.03 + (hit + level) * (0.45 + 0.9 * wave) + bounce
        return 1.1 * tanh(max(v, 0.01) / 1.1)
    }

    func spectrum(_ x: Double) -> Double {
        let p = min(max(x, 0), 1) * (Double(soft.count - 1) - 0.01)
        let i = Int(p)
        return soft[i] + (soft[i + 1] - soft[i]) * (p - Double(i))
    }

    /// The outline of a ring around `center` (y downwards, or upwards with `flipped`).
    /// - Parameters:
    ///   - scale: how far a new cover has opened (1: entirely).
    ///   - waves: how strong the waves are (1: as the sound is). They stay inside the stretched picture.
    func outline(_ r: Int, center: CGPoint, side: Double, room: Room, scale: Double = 1, waves: Double = 1,
                 flipped: Bool = false) -> CGPath {
        let path = CGMutablePath()
        let steps = Self.directions * 2
        for i in 0..<steps {
            let angle: Double = Double(i) / Double(steps) * 2 * Double.pi
            let c = cos(angle), s = sin(angle)
            let next = pushes[r][((i + 1) / 2) % Self.directions]
            let push: Double = (pushes[r][i / 2] + next) / 2
            let reach: Double = (c > 0 ? room.right : room.left) * c * c + (s > 0 ? room.down : room.up) * s * s
            let radius: Double = (frame(c, s, angle, r) * side / 2 + min(push * waves, 1.03) * reach * side) * scale
            let point = CGPoint(x: center.x + c * radius, y: center.y + (flipped ? -s : s) * radius)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }

    /// The cover's own edge in a direction (1: the middle of a side), pulled in by a silence.
    private func frame(_ c: Double, _ s: Double, _ angle: Double, _ r: Int) -> Double {
        let n = squareness[r]
        let corner: Double = pow(pow(abs(c), n) + pow(abs(s), n), 1 / n)
        let whole = min(max(open, 0), 1)
        let calm: Double = 1 + (1 - whole) * 0.035 * sin(3 * angle + phase * 1.3 + Double(r))
        return (0.66 + 0.34 * whole) * calm / corner
    }
}

/// A new song's cover opening in the middle of the previous one's.
struct CoverOpening {
    /// 0…1, linear.
    private(set) var progress = 1.0

    var done: Bool { progress >= 1 }
    /// Slow start and end.
    var eased: Double { progress * progress * (3 - 2 * progress) }

    /// The new cover: how far it has opened, its waves (livelier on the way).
    var scale: Double { eased }
    var waves: Double { 1 + 1.2 * sin(Double.pi * eased) }
    /// The old one: its waves die down, it backs away a little.
    var oldScale: Double { 1 - 0.14 * eased }
    var oldWaves: Double { 1 - eased }

    mutating func start() { progress = 0 }
    mutating func finish() { progress = 1 }

    /// - Parameter mix: how far Sonalex Mix is between the two songs: the cover follows it.
    mutating func step(_ dt: Double, mix: Double?) {
        guard !done else { return }
        if let mix {
            progress += (min(mix, 0.995) - progress) * (1 - exp(-8 * dt))
        } else {
            progress = min(1, progress + dt / 0.95)
        }
    }
}
