import AppKit
import SwiftUI

// The big player on the Mac's lock screen: the cover, title and artist in large, a visualizer that
// moves with the music (the live bands of this Mac's audio, or the iPhone's through Connect), the
// controls and where it plays. Shown when the Mac locks, gone when it unlocks. Settings → Lock
// Screen Player (on by default).
//
// macOS has no public way to draw on the lock screen. Like Atoll / SkyLightWindow, the windows are
// moved into a SkyLight space at the "notification center at screen lock" level (private API,
// loaded at run time: if it's missing on some macOS, the player just doesn't appear). The login
// area (clock at the top, password at the bottom) is left clear, and the player never becomes the
// key window, so typing the password is untouched.

// MARK: - SkyLight

@MainActor
private final class LockScreenSpace {
    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SpaceSetAbsoluteLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindowsAndRemoveFromSpaces = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

    /// kSLSSpaceAbsoluteLevelNotificationCenterAtScreenLock: above the lock screen (300).
    private static let level: Int32 = 400

    private let connection: Int32
    private let space: Int32
    private let addWindows: AddWindowsAndRemoveFromSpaces

    private init(connection: Int32, space: Int32, addWindows: AddWindowsAndRemoveFromSpaces) {
        self.connection = connection
        self.space = space
        self.addWindows = addWindows
    }

    static let shared: LockScreenSpace? = {
        #if !SONALEX_LOCK_SCREEN
        // Builds for the Mac App Store (Release) leave the private API out: no lock screen player.
        return nil
        #else
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW),
              let mainConnection = dlsym(lib, "SLSMainConnectionID"),
              let create = dlsym(lib, "SLSSpaceCreate"),
              let setLevel = dlsym(lib, "SLSSpaceSetAbsoluteLevel"),
              let show = dlsym(lib, "SLSShowSpaces"),
              let add = dlsym(lib, "SLSSpaceAddWindowsAndRemoveFromSpaces") else {
            NSLog("[Sonalex] lock screen player unavailable: SkyLight symbols missing")
            return nil
        }
        let connection = unsafeBitCast(mainConnection, to: MainConnectionID.self)()
        let space = unsafeBitCast(create, to: SpaceCreate.self)(connection, 1, 0)
        guard space != 0 else { return nil }
        _ = unsafeBitCast(setLevel, to: SpaceSetAbsoluteLevel.self)(connection, space, level)
        _ = unsafeBitCast(show, to: ShowSpaces.self)(connection, [space] as CFArray)
        return LockScreenSpace(connection: connection, space: space,
                               addWindows: unsafeBitCast(add, to: AddWindowsAndRemoveFromSpaces.self))
        #endif
    }()

    func adopt(_ window: NSWindow) {
        _ = addWindows(connection, space, [window.windowNumber] as CFArray, 7)
    }
}

// MARK: - Controller

@MainActor
final class LockScreenPlayer {
    private let model: MenuBarModel
    private let send: (String) -> Void
    private var stage: LockScreenWindow?
    private var controls: LockScreenWindow?
    private var locked = false

    init(model: MenuBarModel, send: @escaping (String) -> Void) {
        self.model = model
        self.send = send
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didLock() }
        }
        distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didUnlock() }
        }
        // Screen off while locked: no need to draw at 60 fps.
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.lockScreenAsleep = true }
        }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.lockScreenAsleep = false }
        }
    }

    /// Something started playing while locked (e.g. from the iPhone): show it.
    func trackChanged() {
        if locked, stage == nil { show() }
        if model.title.isEmpty { hide() }
    }

    private func didLock() {
        send("diag:locked")
        locked = true
        model.lockScreenAsleep = false
        show()
    }

    private func didUnlock() {
        locked = false
        hide()
    }

    private func show() {
        guard locked, stage == nil else { return }
        // Why it doesn't show goes to the Pi's player-debug.log (nothing to see on a locked Mac).
        guard MacPlayerSettings.lockScreenEnabled else { return send("diag:lockScreen off in settings") }
        guard !model.title.isEmpty else { return send("diag:lockScreen nothing playing") }
        guard let space = LockScreenSpace.shared else {
            #if SONALEX_LOCK_SCREEN
            return send("diag:lockScreen SkyLight unavailable")
            #else
            return send("diag:lockScreen not in this build (Release)")
            #endif
        }
        guard let screen = NSScreen.screens.first else { return send("diag:lockScreen no screen") }
        let layout = LockLayout(size: screen.frame.size)

        let stage = LockScreenWindow(frame: screen.frame, interactive: false)
        stage.contentView = NSHostingView(rootView: LockStageView(model: model, layout: layout))

        // Only the controls take clicks: everything else lets the lock screen have them.
        let rect = layout.controlsRect
        let controlsFrame = NSRect(x: screen.frame.minX + rect.minX,
                                   y: screen.frame.minY + layout.size.height - rect.maxY,
                                   width: rect.width, height: rect.height)
        let controls = LockScreenWindow(frame: controlsFrame, interactive: true)
        controls.contentView = FirstMouseHostingView(rootView: LockControlsView(model: model, send: send))

        for window in [stage, controls] {
            window.alphaValue = 0
            space.adopt(window)
            window.orderFrontRegardless()
        }
        send("diag:lockScreen shown")
        self.stage = stage
        self.controls = controls
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.6
            stage.animator().alphaValue = 1
            controls.animator().alphaValue = 1
        }
    }

    private func hide() {
        let windows = [stage, controls].compactMap { $0 }
        stage = nil
        controls = nil
        guard !windows.isEmpty else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            windows.forEach { $0.animator().alphaValue = 0 }
        } completionHandler: {
            DispatchQueue.main.async { windows.forEach { $0.orderOut(nil) } }
        }
    }
}

/// A borderless, see-through panel that can show without a login, never takes the keyboard and
/// never activates the app (the password field keeps the focus).
private final class LockScreenWindow: NSPanel {
    convenience init(frame: NSRect, interactive: Bool) {
        self.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                  backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        level = NSWindow.Level(rawValue: Int(Int32.max - 2))
        collectionBehavior = [.fullScreenAuxiliary, .stationary, .canJoinAllSpaces, .ignoresCycle]
        canBecomeVisibleWithoutLogin = true
        ignoresMouseEvents = !interactive
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Buttons answer the first click (the window is never key).
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Layout

/// Where things go, in the screen's top-left coordinates. The middle band (≈ 28–72 % of the height)
/// is the player's: the clock sits above it and the user / password below.
struct LockLayout {
    let size: CGSize

    var cover: CGFloat { min(size.height * 0.30, 400) }
    var gap: CGFloat { cover * 0.18 }
    var infoWidth: CGFloat { min(max(size.width * 0.30, 320), 480) }
    var totalWidth: CGFloat { cover + gap + infoWidth }
    var originX: CGFloat { (size.width - totalWidth) / 2 }
    var centerY: CGFloat { size.height * 0.5 }

    var coverRect: CGRect { CGRect(x: originX, y: centerY - cover / 2, width: cover, height: cover) }
    var infoRect: CGRect { CGRect(x: originX + cover + gap, y: centerY - cover / 2, width: infoWidth, height: cover) }
    /// The controls and devices, at the bottom of the info column (its own clickable window).
    var controlsHeight: CGFloat { 104 }
    var controlsRect: CGRect {
        CGRect(x: infoRect.minX - 10, y: infoRect.maxY - controlsHeight, width: infoWidth + 20, height: controlsHeight)
    }
}

// MARK: - Audio → motion

/// Turns the 4 live bands into smooth motion: eased levels, a bass "beat" pulse, ripples on beats
/// and a spectrum of `barCount` bars. Stepped once per frame by the stage.
@MainActor
final class VisualizerEngine {
    var provider: () -> [NSNumber] = { [] }
    static let barCount = 40

    private(set) var bands: [Double] = [0, 0, 0, 0]
    private(set) var bars = [Double](repeating: 0, count: VisualizerEngine.barCount)
    private(set) var beat: Double = 0
    private(set) var phase: Double = 0
    private(set) var ripples: [(start: TimeInterval, strength: Double)] = []
    private var lastStep: TimeInterval = 0
    private var bassAverage: Double = 0
    private var lastBeat: TimeInterval = 0

    var energy: Double { bands.reduce(0, +) / 4 }

    func step(_ t: TimeInterval, playing: Bool) {
        let dt = lastStep == 0 ? 1.0 / 60 : min(max(t - lastStep, 0), 0.1)
        lastStep = t
        var target = provider().map(\.doubleValue)
        if target.count != 4 {
            // No live audio reaching this Mac: a calm, musical drift while playing, still when paused.
            target = playing
                ? [0.38 + 0.16 * sin(t * 2.2), 0.30 + 0.12 * sin(t * 1.4 + 1),
                   0.24 + 0.10 * sin(t * 1.8 + 2), 0.18 + 0.08 * sin(t * 2.7 + 3)]
                : [0, 0, 0, 0]
        }
        for i in 0..<4 {
            let rise = target[i] > bands[i]
            bands[i] += (min(max(target[i], 0), 1) - bands[i]) * (1 - exp(-(rise ? 22 : 6) * dt))
        }
        // A beat: the bass jumps above its recent average.
        bassAverage += (bands[0] - bassAverage) * (1 - exp(-1.6 * dt))
        if playing, bands[0] > bassAverage * 1.22 + 0.06, t - lastBeat > 0.3 {
            lastBeat = t
            beat = 1
            ripples.append((t, min(1, 0.4 + bands[0])))
        }
        beat *= exp(-5.5 * dt)
        ripples.removeAll { t - $0.start > LockStageView.rippleLife }
        phase += dt * (0.5 + energy * 1.6)

        // Spectrum: the 4 bands spread over the bars (smooth curve), with a shimmer per bar.
        let n = Self.barCount
        for j in 0..<n {
            let x = Double(j) / Double(n - 1) * 3
            let i = min(Int(x), 2)
            let f = x - Double(i)
            let s = f * f * (3 - 2 * f)
            let base = bands[i] * (1 - s) + bands[i + 1] * s
            let shimmer = 0.78 + 0.22 * sin(phase * 3.1 + Double(j) * 0.9) * sin(phase * 1.7 + Double(j) * 0.37)
            let value = min(1, base * shimmer * (1.15 - 0.25 * Double(j) / Double(n)))
            bars[j] += (value - bars[j]) * (1 - exp(-(value > bars[j] ? 26 : 8) * dt))
        }
    }
}

// MARK: - Cover colors

enum Palette {
    static let fallback: [Color] = [Color(red: 0.98, green: 0.24, blue: 0.42),
                                    Color(red: 0.55, green: 0.30, blue: 0.95),
                                    Color(red: 0.20, green: 0.55, blue: 1.0)]

    /// Up to 3 vivid colors of the image (most saturated first), from a 12×12 sample.
    static func colors(of image: NSImage) -> [Color] {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return fallback }
        let side = 12
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return fallback }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var candidates: [(h: Double, s: Double, b: Double, score: Double)] = []
        for p in stride(from: 0, to: pixels.count, by: 4) {
            let c = NSColor(srgbRed: CGFloat(pixels[p]) / 255, green: CGFloat(pixels[p + 1]) / 255,
                            blue: CGFloat(pixels[p + 2]) / 255, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
            c.getHue(&h, saturation: &s, brightness: &b, alpha: nil)
            candidates.append((Double(h), Double(s), Double(b), Double(s) * (0.35 + Double(b))))
        }
        var picked: [(h: Double, s: Double, b: Double)] = []
        for c in candidates.sorted(by: { $0.score > $1.score }) {
            // Distinct hues only.
            if picked.contains(where: { min(abs($0.h - c.h), 1 - abs($0.h - c.h)) < 0.08 }) { continue }
            picked.append((c.h, c.s, c.b))
            if picked.count == 3 { break }
        }
        guard !picked.isEmpty else { return fallback }
        // Lifted so they glow on a dark backdrop (a grey cover still gets a soft tint).
        var colors = picked.map { Color(hue: $0.h, saturation: min(1, max($0.s, 0.35) * 1.15), brightness: max($0.b, 0.75)) }
        while colors.count < 3 { colors.append(fallback[colors.count]) }
        return colors
    }
}

// MARK: - Stage (everything but the controls; never takes clicks)

struct LockStageView: View {
    @ObservedObject var model: MenuBarModel
    let layout: LockLayout
    static let rippleLife: TimeInterval = 1.6

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: model.lockScreenAsleep)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let engine = model.engine
            let _ = engine.step(t, playing: model.isPlaying)
            ZStack(alignment: .topLeading) {
                backdrop(engine)
                waves(engine, t: t)
                cover(engine, t: t)
                info(engine, date: context.date)
            }
            .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
    }

    /// The cover, blurred and tinted, across the middle band; fades out before the clock and the
    /// password so they stay readable.
    private func backdrop(_ engine: VisualizerEngine) -> some View {
        let h = layout.size.height
        return ZStack {
            if let art = model.artwork {
                Image(nsImage: art)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: layout.size.width, height: h)
                    .blur(radius: 70)
                    .saturation(1.3)
                    .opacity(0.75)
            }
            LinearGradient(colors: [model.palette[0].opacity(0.35), .black.opacity(0.35), model.palette[1].opacity(0.35)],
                           startPoint: .leading, endPoint: .trailing)
            Color.black.opacity(0.28 - engine.beat * 0.08)
        }
        .frame(width: layout.size.width, height: h)
        .clipped()
        .mask(
            LinearGradient(stops: [.init(color: .clear, location: 0.20), .init(color: .black, location: 0.34),
                                   .init(color: .black, location: 0.66), .init(color: .clear, location: 0.79)],
                           startPoint: .top, endPoint: .bottom)
        )
        .animation(.easeInOut(duration: 0.8), value: model.artwork)
    }

    /// Soft flowing light behind everything: three waves, each following a part of the sound.
    private func waves(_ engine: VisualizerEngine, t: TimeInterval) -> some View {
        Canvas { ctx, size in
            ctx.blendMode = .plusLighter
            let mid = layout.centerY
            for k in 0..<3 {
                let level = engine.bands[k] * 0.7 + engine.bands[k + 1] * 0.3
                let amp = layout.cover * (0.10 + level * 0.42)
                let freq = 1.6 + Double(k) * 0.7
                let speed = 0.35 + Double(k) * 0.18
                var path = Path()
                let steps = 120
                for s in 0...steps {
                    let x = size.width * CGFloat(s) / CGFloat(steps)
                    let u = Double(s) / Double(steps)
                    let envelope = sin(u * .pi)  // calm at the edges
                    let y = mid + CGFloat(sin(u * freq * 2 * .pi + engine.phase * speed * 4 + Double(k) * 2.1)
                                          * envelope) * amp
                    if s == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
                let color = model.palette[k % model.palette.count]
                ctx.stroke(path, with: .color(color.opacity(0.18 + level * 0.35)),
                           style: StrokeStyle(lineWidth: 2 + level * 5, lineCap: .round, lineJoin: .round))
            }
        }
        .blur(radius: 6)
        .frame(width: layout.size.width, height: layout.size.height)
        .mask(
            LinearGradient(stops: [.init(color: .clear, location: 0.24), .init(color: .black, location: 0.38),
                                   .init(color: .black, location: 0.62), .init(color: .clear, location: 0.76)],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    /// The cover: it breathes with the bass, glows in its own colors, and sends a ripple on beats.
    private func cover(_ engine: VisualizerEngine, t: TimeInterval) -> some View {
        let c = layout.cover
        let r = c * 0.07
        let bass = engine.bands[0]
        return ZStack {
            // Glow
            Group {
                if let art = model.artwork {
                    Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                } else {
                    model.palette[0]
                }
            }
            .frame(width: c, height: c)
            .clipShape(RoundedRectangle(cornerRadius: r, style: .continuous))
            .blur(radius: c * 0.14)
            .scaleEffect(1.06 + bass * 0.10 + engine.beat * 0.05)
            .opacity(0.55 + bass * 0.4)

            // Ripples
            ForEach(Array(engine.ripples.enumerated()), id: \.offset) { index, ripple in
                let age = (t - ripple.start) / Self.rippleLife
                RoundedRectangle(cornerRadius: r * (1 + age), style: .continuous)
                    .stroke(model.palette[index % model.palette.count].opacity((1 - age) * 0.75 * ripple.strength),
                            lineWidth: 2.5 * (1 - age) + 0.5)
                    .frame(width: c, height: c)
                    .scaleEffect(1.02 + age * 0.38)
            }

            // Cover
            Group {
                if let art = model.artwork {
                    Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(colors: model.palette, startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(systemName: "music.note").font(.system(size: c * 0.3, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                    }
                }
            }
            .frame(width: c, height: c)
            .clipShape(RoundedRectangle(cornerRadius: r, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: c * 0.08, y: c * 0.04)
            .scaleEffect(model.isPlaying ? 1 + bass * 0.022 + engine.beat * 0.012 : 0.94)
            .animation(.spring(response: 0.5, dampingFraction: 0.75), value: model.isPlaying)
        }
        .frame(width: c, height: c)
        .offset(x: layout.coverRect.minX, y: layout.coverRect.minY)
    }

    /// Title, artist, album, the spectrum and the progress (the controls are below, in their window).
    private func info(_ engine: VisualizerEngine, date: Date) -> some View {
        let c = layout.cover
        let position = model.position(at: date)
        return VStack(alignment: .leading, spacing: 0) {
            Text(model.title)
                .font(.system(size: min(c * 0.115, 44), weight: .bold))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            Text(model.artist)
                .font(.system(size: min(c * 0.07, 26), weight: .semibold))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)
                .padding(.top, 4)
            if !model.album.isEmpty {
                Text(model.album)
                    .font(.system(size: min(c * 0.05, 18), weight: .regular))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .padding(.top, 2)
            }
            Spacer(minLength: 8)
            spectrum(engine, height: min(c * 0.16, 56))
            if model.duration > 0 {
                VStack(spacing: 5) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.18))
                            Capsule()
                                .fill(LinearGradient(colors: [model.palette[0], model.palette[1]], startPoint: .leading, endPoint: .trailing))
                                .frame(width: geo.size.width * position / max(model.duration, 1))
                                .shadow(color: model.palette[0].opacity(0.6), radius: 4)
                        }
                    }
                    .frame(height: 4)
                    HStack {
                        Text(MenuBarModel.format(position))
                        Spacer()
                        Text("-" + MenuBarModel.format(model.duration - position))
                    }
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
                }
                .padding(.top, 10)
            }
            Color.clear.frame(height: layout.controlsHeight + 6)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
        .frame(width: layout.infoWidth, height: c, alignment: .topLeading)
        .offset(x: layout.infoRect.minX, y: layout.infoRect.minY)
    }

    /// Bars in the cover's colors, with a faint reflection.
    private func spectrum(_ engine: VisualizerEngine, height: CGFloat) -> some View {
        Canvas { ctx, size in
            let n = engine.bars.count
            let gap: CGFloat = 3
            let w = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
            let baseline = size.height * 0.78
            let gradient = Gradient(colors: model.palette)
            for (j, v) in engine.bars.enumerated() {
                let x = CGFloat(j) * (w + gap)
                let barHeight = max(3, baseline * CGFloat(v))
                let bar = Path(roundedRect: CGRect(x: x, y: baseline - barHeight, width: w, height: barHeight),
                               cornerRadius: w / 2)
                ctx.fill(bar, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: 0),
                                                    endPoint: CGPoint(x: size.width, y: 0)))
                let reflection = Path(roundedRect: CGRect(x: x, y: baseline + 2, width: w,
                                                          height: min(barHeight * 0.3, size.height - baseline - 2)),
                                      cornerRadius: w / 2)
                ctx.fill(reflection, with: .color(.white.opacity(0.12)))
            }
        }
        .frame(height: height)
        .opacity(model.isPlaying ? 1 : 0.35)
    }
}

// MARK: - Controls (the only part that takes clicks)

struct LockControlsView: View {
    @ObservedObject var model: MenuBarModel
    let send: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 18) {
                button("backward.fill", size: 20, diameter: 46) { send("previous") }
                button(model.isPlaying ? "pause.fill" : "play.fill", size: 26, diameter: 58, filled: true) { send("playpause") }
                button("forward.fill", size: 20, diameter: 46) { send("next") }
            }
            if model.devices.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.devices) { device in
                            Button { send(device.transferCommand) } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: device.isPlaying ? "speaker.wave.2.fill" : device.systemImage)
                                    Text(device.isThisDevice ? "This Mac" : device.name).lineLimit(1)
                                }
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(device.isPlaying ? Color.white : Color.white.opacity(0.14)))
                                .overlay(Capsule().strokeBorder(.white.opacity(device.isPlaying ? 0 : 0.18), lineWidth: 1))
                                .foregroundStyle(device.isPlaying ? Color.black : Color.white)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeInOut(duration: 0.2), value: model.devices)
    }

    private func button(_ symbol: String, size: CGFloat, diameter: CGFloat, filled: Bool = false,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(filled ? Color.black : Color.white)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(filled ? Color.white : Color.white.opacity(0.14)))
                .overlay(Circle().strokeBorder(.white.opacity(filled ? 0 : 0.18), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(LockPressStyle())
        .disabled(model.title.isEmpty)
    }
}

private struct LockPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}
