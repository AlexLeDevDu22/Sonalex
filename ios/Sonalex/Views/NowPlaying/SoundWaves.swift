import SwiftUI

/// The visualizer behind Now Playing: three waves of light along the bottom edge, in the colors
/// of the cover's own bottom edge, drawn by the real spectrum of the song (playing here, or on the device being
/// controlled). Same formula as the Mac's lock screen (`waveAt` in LockScreenShader). A narrow
/// screen squeezes waves into peaks: there only the cover bursts (`LivingCover`).
struct SoundWaves: View {
    let palette: ArtworkPalette
    let playing: Bool
    /// The big cover is shown (on a narrow screen, bursting: no waves).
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

/// The big cover, alive: its outline follows the sound (`CoverPulse`). It bursts out of its frame, its
/// own edge pixels stretched outwards; a silence crops it; a new song opens in the middle of the old
/// one. Fills its frame, and draws past it.
struct LivingCover: View {
    let track: Item?
    /// The place in the queue: another one is another song, even with the same cover. The same one
    /// with another item (an online song just saved) isn't.
    let entry: UUID?
    /// Sonalex Mix: the song going out, and how far between the two.
    let outgoing: Item?
    let progress: Double?
    let playing: Bool
    /// How far it can go below the cover, towards the title (a part of the side).
    var below: Double = 0.24

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = CoverMotion()
    /// No cover to draw (not loaded yet, or none): the usual placeholder.
    @State private var empty = true
    /// Paused and at rest: nothing to draw again.
    @State private var asleep = false
    @State private var shown = 0

    private struct Song: Hashable { var entry: UUID?; var url: URL? }
    private struct Wake: Hashable { var playing: Bool; var shown: Int }

    var body: some View {
        let url = JellyfinClient.shared.artURL(track, points: 360)
        GeometryReader { geo in
            let side = geo.size.width
            ZStack {
                if empty { ArtworkView(item: track, points: 360, cornerRadius: 12, border: false) }
                TimelineView(.animation(minimumInterval: 1 / 60, paused: asleep)) { timeline in
                    Canvas { context, size in
                        motion.step(timeline.date.timeIntervalSinceReferenceDate, playing: playing,
                                    still: reduceMotion, mix: progress)
                        motion.draw(in: context, size: size, side: side, below: below, still: reduceMotion)
                    }
                }
                // The stretched picture is twice the cover: its center half lands exactly on it.
                .frame(width: side * 2, height: side * 2)
                .allowsHitTesting(false)
            }
            .frame(width: side, height: side)
        }
        .contentShape(Rectangle())
        .accessibilityHidden(true)
        .task(id: Song(entry: entry, url: url)) { await load(url) }
        .task(id: Wake(playing: playing, shown: shown)) {
            asleep = false
            guard !playing else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { asleep = true }
        }
    }

    private func load(_ url: URL?) async {
        if motion.isEmpty, progress != nil, let outgoing {
            // Opened in the middle of a Mix: the old cover is still there.
            motion.show(await CoverPicture.load(JellyfinClient.shared.artURL(outgoing, points: 360)), entry: nil)
        }
        let picture = await CoverPicture.load(url)
        guard !Task.isCancelled else { return }
        motion.show(picture, entry: entry)
        empty = picture == nil
        shown += 1
    }
}

/// A cover ready to be drawn.
private struct CoverPicture {
    /// Cropped to a square.
    let cover: UIImage
    /// Small: the cover at the center, its edge pixels stretched outwards.
    let spread: UIImage?

    @MainActor
    static func load(_ url: URL?) async -> CoverPicture? {
        guard let url, let image = await ImageCache.shared.image(for: url), let cg = image.cgImage else { return nil }
        return await Task.detached(priority: .userInitiated) {
            let side = min(cg.width, cg.height)
            let square = cg.cropping(to: CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2, width: side, height: side))
            return CoverPicture(cover: UIImage(cgImage: square ?? cg), spread: CoverSpread.image(cg).map { UIImage(cgImage: $0) })
        }.value
    }
}

@MainActor
private final class CoverMotion {
    private let pulse = CoverPulse(bands: AudioSink.spectrumBands)
    private var opening = CoverOpening()
    private var now: CoverPicture?
    private var before: CoverPicture?
    private var entry: UUID?

    var isEmpty: Bool { now == nil }

    func show(_ picture: CoverPicture?, entry new: UUID?) {
        defer { entry = new }
        guard let picture, now != nil, entry != new else {
            // The first cover, the same song with another picture, or nothing to open.
            now = picture
            if picture == nil || entry != new { before = nil; opening.finish() }
            return
        }
        // Skipped while the last one was hardly there: the older one stays behind.
        if before == nil || opening.eased > 0.5 { before = now }
        now = picture
        opening.start()
    }

    func step(_ t: TimeInterval, playing: Bool, still: Bool, mix: Double?) {
        let moving = playing && !still
        let heard = moving ? AudioSink.shared.spectrum(localDelay: EqualizerBars.outputDelay) : nil
        let dt = pulse.step(t, heard: heard, playing: moving)
        opening.step(dt, mix: mix)
        if opening.done { before = nil }
    }

    func draw(in context: GraphicsContext, size: CGSize, side: CGFloat, below: Double, still: Bool) {
        let room = CoverPulse.Room(down: below)
        if still {
            // Reduce Motion: a plain crossfade.
            if let before { draw(before, in: context, size: size, side: side, room: room) }
            if let now { draw(now, in: context, size: size, side: side, room: room, opacity: opening.scale) }
            return
        }
        if let before {
            draw(before, in: context, size: size, side: side, room: room, scale: opening.oldScale, waves: opening.oldWaves)
        }
        if let now {
            draw(now, in: context, size: size, side: side, room: room, scale: opening.scale, waves: opening.waves)
        }
    }

    private func draw(_ picture: CoverPicture, in context: GraphicsContext, size: CGSize, side: CGFloat,
                      room: CoverPulse.Room, scale: Double = 1, waves: Double = 1, opacity: Double = 1) {
        guard scale > 0.001, side > 0 else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let square = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
        let cover = context.resolve(Image(uiImage: picture.cover))
        let spread = picture.spread.map { context.resolve(Image(uiImage: $0).interpolation(.high)) }
        // At rest the veils are exactly under the cover: only its own ring.
        let rings = pulse.resting ? [0] : [2, 1, 0]
        for r in rings {
            var shaped = context
            shaped.clip(to: Path(pulse.outline(r, center: center, side: side, room: room, scale: scale, waves: waves)))
            shaped.opacity = CoverPulse.veils[r] * opacity
            if let spread { shaped.draw(spread, in: CGRect(origin: .zero, size: size)) }
            shaped.draw(cover, in: square)
        }
    }
}

/// The waves' state from one frame to the next: the sound, and the colors easing to the new song's.
@MainActor
private final class WaveMotion {
    private let pulse = CoverPulse(bands: AudioSink.spectrumBands)
    /// The cover's bottom edge.
    private var colors: [SIMD3<Double>] = []

    func step(_ t: TimeInterval, playing: Bool, still: Bool, palette: ArtworkPalette) {
        let moving = playing && !still
        let heard = moving ? AudioSink.shared.spectrum(localDelay: EqualizerBars.outputDelay) : nil
        let dt = pulse.step(t, heard: heard, playing: moving)
        if colors.count != palette.rim.count { colors = palette.rim }
        for i in colors.indices { colors[i] += (palette.rim[i] - colors[i]) * (1 - exp(-3 * dt)) }
    }

    var rim: [Color] { colors.map { Color(red: $0.x, green: $0.y, blue: $0.z) } }

    /// Height (0…1 of the view) of a wave at `x`: the bass makes the big swell, which wanders along
    /// the edge, the highs the ripples on its sides.
    func height(at x: Double, wave r: Int, span: Double, reach: Double) -> Double {
        let fr = Double(r)
        let phase = pulse.phase
        let stretch: Double = x * span * (0.85 + 0.22 * fr)
        let drift: Double = phase * (0.018 + 0.007 * fr) * (r == 1 ? -1.0 : 1.0)
        let turn: Double = stretch + 0.31 * fr + drift
        let place: Double = 0.5 - 0.5 * cos(turn * 2 * Double.pi)
        let level = pulse.spectrum(place * 0.86)
        let angle: Double = x * (4 + 1.5 * fr) + phase * (0.45 + 0.12 * fr) + fr * 2.1
        let sway: Double = 0.5 + 0.5 * sin(angle)
        let force: Double = level * (0.54 - 0.08 * fr) + max(pulse.burst, 0) * 0.10
        let swell: Double = reach * force * (0.70 + 0.30 * sway)
        return 0.030 + 0.018 * sway + swell
    }
}
