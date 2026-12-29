import SwiftUI

/// The visualizer behind Now Playing: three waves of light along the bottom edge, in the cover's
/// colors, drawn by the real spectrum of the song (playing here, or on the device being
/// controlled). Same formula as the Mac's lock screen (`waveAt` in LockScreenShader). A narrow
/// screen squeezes waves into peaks: there the sound glows around the cover instead (`SoundAura`).
struct SoundWaves: View {
    let palette: ArtworkPalette
    let playing: Bool
    /// The big cover is shown (on a narrow screen, with its aura: no waves).
    let artwork: Bool

    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = WaveMotion()

    var body: some View {
        let tints = WaveMotion.tints(palette, in: environment)
        TimelineView(.animation(minimumInterval: 1 / 60)) { timeline in
            Canvas { context, size in
                if artwork, size.width <= 900 { return }
                motion.step(timeline.date.timeIntervalSinceReferenceDate, playing: playing,
                            still: reduceMotion, tints: tints)
                context.blendMode = .screen
                for r in 0..<3 { draw(r, in: &context, size: size) }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .ignoresSafeArea()
    }

    private func draw(_ r: Int, in context: inout GraphicsContext, size: CGSize) {
        let steps = 72
        // Narrow (lyrics, queue): a short stretch, one low wide swell.
        let span = size.width > 900 ? 1 : 0.34
        let reach = size.width > 900 ? 1.3 : 0.6
        var crest = Path()
        var top = size.height
        for i in 0...steps {
            let x = Double(i) / Double(steps)
            let y = size.height * (1 - motion.height(at: x, wave: r, span: span, reach: reach))
            top = min(top, y)
            let point = CGPoint(x: size.width * x, y: y)
            if i == 0 { crest.move(to: point) } else { crest.addLine(to: point) }
        }
        var body = crest
        body.addLine(to: CGPoint(x: size.width, y: size.height))
        body.addLine(to: CGPoint(x: 0, y: size.height))
        body.closeSubpath()

        let tint = motion.tint(r)
        let strength = 0.75 + 0.125 * Double(r)
        context.fill(body, with: .linearGradient(
            Gradient(stops: [
                .init(color: tint.opacity(0.36 * strength), location: 0),
                .init(color: tint.opacity(0.14 * strength), location: 0.5),
                .init(color: tint.opacity(0.05 * strength), location: 1),
            ]),
            startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: size.height)))
        // The crest: a fine bright line with a faint halo.
        let round = { (width: CGFloat) in StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
        context.stroke(crest, with: .color(tint.opacity(0.10 * strength)), style: round(5))
        context.stroke(crest, with: .color(tint.opacity(0.55 * strength)), style: round(1.6))
    }
}

/// The visualizer of a narrow screen: three thin veils of light around the cover that swell with the
/// spectrum, the bass wandering around it. Laid behind the cover, larger than it.
struct SoundAura: View {
    let palette: ArtworkPalette
    let playing: Bool
    /// The cover's side.
    let side: CGFloat

    /// How far the light can go past the cover.
    private static let room: CGFloat = 110

    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = WaveMotion()

    var body: some View {
        let tints = WaveMotion.tints(palette, in: environment)
        let full = side + 2 * Self.room
        TimelineView(.animation(minimumInterval: 1 / 60)) { timeline in
            Canvas { context, size in
                motion.step(timeline.date.timeIntervalSinceReferenceDate, playing: playing,
                            still: reduceMotion, tints: tints)
                context.blendMode = .screen
                for r in 0..<3 { draw(r, in: &context, size: size) }
            }
        }
        .frame(width: full, height: full)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draw(_ r: Int, in context: inout GraphicsContext, size: CGSize) {
        let steps = 120
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let half = Double(side) / 2
        var path = Path()
        for i in 0..<steps {
            let angle: Double = Double(i) / Double(steps) * 2 * Double.pi
            let c = cos(angle), s = sin(angle)
            // The cover's own shape (a square with soft corners), pushed outwards by the sound.
            let corner: Double = pow(pow(abs(c), 12) + pow(abs(s), 12), 1.0 / 12)
            let radius: Double = half / corner + motion.push(at: angle, wave: r) * Double(Self.room)
            let point = CGPoint(x: center.x + CGFloat(c * radius), y: center.y + CGFloat(s * radius))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()

        let tint = motion.tint(r)
        context.fill(path, with: .radialGradient(
            Gradient(colors: [tint.opacity(0.26), tint.opacity(0.08)]),
            center: center, startRadius: side * 0.48, endRadius: side / 2 + Self.room))
        context.stroke(path, with: .color(tint.opacity(0.10)), style: StrokeStyle(lineWidth: 5, lineJoin: .round))
        context.stroke(path, with: .color(tint.opacity(0.50)), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
    }
}

/// The waves' state from one frame to the next: eased levels, drift and colors.
@MainActor
private final class WaveMotion {
    private var levels = [Double](repeating: 0, count: AmbilightAudioSink.spectrumBands)
    /// The levels blended with their neighbours: swells, no teeth.
    private var soft = [Double](repeating: 0, count: AmbilightAudioSink.spectrumBands)
    private static let blend = (0...8).map { exp(-Double($0 * $0) / 18) }
    private var colors: [SIMD3<Double>] = []
    private var phase = 0.0
    private var energy = 0.0
    private var last = 0.0

    func step(_ t: TimeInterval, playing: Bool, still: Bool, tints: [SIMD3<Double>]) {
        let dt = last == 0 ? 1.0 / 60 : min(max(t - last, 0), 0.1)
        last = t
        let count = levels.count
        var target = [Double](repeating: 0, count: count)
        if playing, !still {
            if let heard = AmbilightAudioSink.shared.spectrum(localDelay: EqualizerBars.outputDelay), heard.count == count {
                target = heard
            } else {
                // Playing somewhere we can't hear: a quiet swell.
                for j in 0..<count {
                    let bar = Double(j)
                    let swell: Double = 0.8 + 0.2 * sin(t * 1.3 + bar * 0.3)
                    target[j] = 0.28 * exp(-bar / 18) * swell
                }
            }
        }
        for j in 0..<count {
            let v = min(max(target[j], 0), 1)
            levels[j] += (v - levels[j]) * (1 - exp(-(v > levels[j] ? 13 : 4.5) * dt))
        }
        for j in 0..<count {
            var sum = 0.0
            var weights = 0.0
            for d in -8...8 {
                let w = Self.blend[abs(d)]
                sum += levels[min(abs(j + d), count - 1)] * w
                weights += w
            }
            soft[j] = sum / weights
        }
        energy += (levels.reduce(0, +) / Double(count) - energy) * (1 - exp(-4 * dt))
        phase += dt * (still ? 0.1 : 0.4 + energy * 1.2)
        if colors.count != tints.count { colors = tints }
        for i in tints.indices { colors[i] += (tints[i] - colors[i]) * (1 - exp(-3 * dt)) }
    }

    /// Three colors of the cover, bright enough to glow (the palette is darkened for the text).
    static func tints(_ palette: ArtworkPalette, in environment: EnvironmentValues) -> [SIMD3<Double>] {
        [2, 6, 4].map { i in
            let c = (i < palette.colors.count ? palette.colors[i] : palette.average).resolve(in: environment)
            let rgb = SIMD3(Double(c.red), Double(c.green), Double(c.blue))
            return rgb * (0.92 / max(rgb.max(), 0.08))
        }
    }

    /// How far (0…1) the aura goes past the cover in a direction: two swells of bass facing each
    /// other, turning slowly, the highs between them.
    func push(at angle: Double, wave r: Int) -> Double {
        let fr = Double(r)
        let drift: Double = phase * (0.10 + 0.04 * fr) * (r == 1 ? -1.0 : 1.0)
        let place: Double = 0.5 - 0.5 * cos(2 * angle + 2.1 * fr + drift)
        let sway: Double = 0.5 + 0.5 * sin(3 * angle + phase * 0.4 + fr * 2.1)
        return 0.04 + 0.04 * sway + spectrum(place * 0.8) * (0.85 - 0.15 * fr)
    }

    func tint(_ r: Int) -> Color {
        guard r < colors.count else { return .white }
        let c = colors[r]
        return Color(red: c.x, green: c.y, blue: c.z)
    }

    /// Height (0…1 of the view) of a wave at `x`: the bass makes the big swell, which wanders along
    /// the edge, the highs the ripples on its sides.
    func height(at x: Double, wave r: Int, span: Double, reach: Double) -> Double {
        let fr = Double(r)
        let stretch: Double = x * span * (0.85 + 0.22 * fr)
        let drift: Double = phase * (0.013 + 0.006 * fr) * (r == 1 ? -1.0 : 1.0)
        let turn: Double = stretch + 0.31 * fr + drift
        let place: Double = 0.5 - 0.5 * cos(turn * 2 * Double.pi)
        let level = spectrum(place * 0.86)
        let angle: Double = x * (5 + 2 * fr) + phase * (0.35 + 0.1 * fr) + fr * 2.1
        let sway: Double = 0.5 + 0.5 * sin(angle)
        let swell: Double = reach * level * (0.34 - 0.06 * fr) * (0.82 + 0.18 * sway)
        return 0.030 + 0.018 * sway + swell
    }

    private func spectrum(_ x: Double) -> Double {
        let p = min(max(x, 0), 1) * (Double(levels.count - 1) - 0.01)
        let i = Int(p)
        return soft[i] + (soft[i + 1] - soft[i]) * (p - Double(i))
    }
}
