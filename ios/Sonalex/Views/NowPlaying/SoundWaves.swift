import SwiftUI

/// The visualizer behind Now Playing: three waves of light along the bottom edge, in the colors
/// of the cover's own bottom edge, drawn by the real spectrum of the song (playing here, or on the device being
/// controlled). Same formula as the Mac's lock screen (`waveAt` in LockScreenShader). A narrow
/// screen squeezes waves into peaks: there only the cover bursts (`SoundAura`).
struct SoundWaves: View {
    let palette: ArtworkPalette
    let playing: Bool
    /// The big cover is shown (on a narrow screen, with its aura: no waves).
    let artwork: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = WaveMotion()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { timeline in
            Canvas { context, size in
                if artwork, size.width <= 900 { return }
                motion.step(timeline.date.timeIntervalSinceReferenceDate, playing: playing,
                            still: reduceMotion, palette: palette)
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
        let reach = size.width > 900 ? 1.3 : 0.75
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

        // The cover's bottom edge, spread over the width; fading towards the bottom of the screen.
        let strength = 0.75 + 0.125 * Double(r)
        let ink = GraphicsContext.Shading.linearGradient(
            Gradient(colors: motion.rim), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
        context.drawLayer { layer in
            layer.fill(body, with: ink)
            layer.blendMode = .destinationIn
            layer.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(stops: [
                    .init(color: .black.opacity(0.42 * strength), location: 0),
                    .init(color: .black.opacity(0.16 * strength), location: 0.5),
                    .init(color: .black.opacity(0.05 * strength), location: 1),
                ]),
                startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: size.height)))
        }
        // The crest: a fine bright line with a faint halo.
        let round = { (width: CGFloat) in StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
        var line = context
        line.opacity = 0.12 * strength
        line.stroke(crest, with: ink, style: round(5))
        line.opacity = 0.60 * strength
        line.stroke(crest, with: ink, style: round(1.6))
    }
}

/// The big cover bursting out of its frame with the sound: its own edge pixels stretched outwards, in
/// a shape that jumps on the beats. The picture itself never zooms. Laid behind the cover, larger.
struct SoundAura: View {
    let palette: ArtworkPalette
    let playing: Bool
    /// The cover's side.
    let side: CGFloat
    /// How far it can go below the cover, towards the title (a part of the side).
    var below: Double = 0.21

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = WaveMotion()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { timeline in
            Canvas { context, size in
                motion.step(timeline.date.timeIntervalSinceReferenceDate, playing: playing,
                            still: reduceMotion, palette: palette)
                let now = motion.spread.map { context.resolve(Image(uiImage: $0)) }
                let before = motion.before.map { context.resolve(Image(uiImage: $0)) }
                let frame = CGRect(origin: .zero, size: size)
                for r in [2, 1, 0] {
                    let veil: Double = r == 0 ? 1 : (r == 1 ? 0.55 : 0.28)
                    var shaped = context
                    shaped.clip(to: shape(r, size: size))
                    if let before {
                        shaped.opacity = veil * (1 - motion.arrived)
                        shaped.draw(before, in: frame)
                    }
                    if let now {
                        shaped.opacity = before == nil ? veil : veil * motion.arrived
                        shaped.draw(now, in: frame)
                    }
                }
            }
        }
        // The stretched picture is twice the cover: its center half lands exactly on it.
        .frame(width: side * 2, height: side * 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func shape(_ r: Int, size: CGSize) -> Path {
        let steps = 240
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let full = Double(side)
        var path = Path()
        for i in 0..<steps {
            let angle: Double = Double(i) / Double(steps) * 2 * Double.pi
            let c = cos(angle), s = sin(angle)
            // The cover's own square, pushed outwards by the sound; less towards the title.
            let corner: Double = pow(pow(abs(c), 40) + pow(abs(s), 40), 1.0 / 40)
            let vertical: Double = s > 0 ? below : 0.36
            let room: Double = full * (0.36 * c * c + vertical * s * s)
            let radius: Double = full / 2 / corner + motion.push(at: angle, wave: r) * room
            let point = CGPoint(x: center.x + CGFloat(c * radius), y: center.y + CGFloat(s * radius))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// The waves' state from one frame to the next: eased levels, beats, drift and colors.
@MainActor
private final class WaveMotion {
    private var levels = [Double](repeating: 0, count: AmbilightAudioSink.spectrumBands)
    /// The levels blended with their neighbours: swells, no teeth.
    private var soft = [Double](repeating: 0, count: AmbilightAudioSink.spectrumBands)
    private static let blend = (0...8).map { exp(-Double($0 * $0) / 12) }
    /// The cover's bottom edge.
    private var colors: [SIMD3<Double>] = []
    /// The stretched cover, and the previous song's while it fades out.
    private(set) var spread: UIImage?
    private(set) var before: UIImage?
    private(set) var arrived = 1.0
    // Beats: a jump of the lows above their recent behaviour, thrown into a loose spring.
    private var previous = [Double](repeating: 0, count: 12)
    private var fluxMean = 0.0
    private var fluxVariance = 0.0
    private var lastBeat = 0.0
    private var beat = 0.0
    private var burst = 0.0
    private var speed = 0.0
    private var phase = 0.0
    private var energy = 0.0
    private var last = 0.0

    func step(_ t: TimeInterval, playing: Bool, still: Bool, palette: ArtworkPalette) {
        let dt = last == 0 ? 1.0 / 60 : min(max(t - last, 0), 0.1)
        last = t
        let count = levels.count
        var target = [Double](repeating: 0, count: count)
        if playing, !still {
            if let heard = AmbilightAudioSink.shared.spectrum(localDelay: EqualizerBars.outputDelay), heard.count == count {
                // Contrast: what's steady stays low, what hits jumps out.
                target = heard.map { min(1, 1.2 * pow(min(max($0, 0), 1), 1.4)) }
                kick(t, dt, heard)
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
            levels[j] += (v - levels[j]) * (1 - exp(-(v > levels[j] ? 38 : 8) * dt))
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
        beat *= exp(-7 * dt)
        let h = min(dt, 1.0 / 30)
        let pull: Double = (beat - burst) * 700 - speed * 22
        speed += pull * h
        burst += speed * h
        phase += dt * (still ? 0.1 : 0.4 + energy * 1.6 + beat * 2)
        if colors.count != palette.rim.count { colors = palette.rim }
        for i in colors.indices { colors[i] += (palette.rim[i] - colors[i]) * (1 - exp(-3 * dt)) }
        if palette.spread !== spread {
            before = spread
            spread = palette.spread
            arrived = 0
        }
        arrived = min(1, arrived + dt / 0.3)
        if arrived == 1 { before = nil }
    }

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

    var rim: [Color] { colors.map { Color(red: $0.x, green: $0.y, blue: $0.z) } }

    /// How far (0…1) the cover bursts out in a direction: the whole edge on the beats, the bass in
    /// big swells, the highs in the ripples between them.
    func push(at angle: Double, wave r: Int) -> Double {
        let fr = Double(r)
        let drift: Double = phase * (0.16 + 0.05 * fr) * (r == 1 ? -1.0 : 1.0)
        let place: Double = 0.5 - 0.5 * cos((2 + fr) * angle + 2.1 * fr + drift)
        let sway: Double = 0.5 + 0.5 * sin(3 * angle + phase * 0.5 + fr * 2.1)
        let hit: Double = burst * (0.34 + 0.07 * fr)
        let level: Double = spectrum(place * 0.8) * (0.60 + 0.16 * fr)
        return min(max(0.03 + 0.03 * sway + hit + level, 0.01), 1.15)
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
        let force: Double = level * (0.44 - 0.07 * fr) + max(burst, 0) * 0.07
        let swell: Double = reach * force * (0.82 + 0.18 * sway)
        return 0.030 + 0.018 * sway + swell
    }

    private func spectrum(_ x: Double) -> Double {
        let p = min(max(x, 0), 1) * (Double(levels.count - 1) - 0.01)
        let i = Int(p)
        return soft[i] + (soft[i + 1] - soft[i]) * (p - Double(i))
    }
}
