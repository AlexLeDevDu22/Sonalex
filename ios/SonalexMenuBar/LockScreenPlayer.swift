import AppKit
import CoreImage
import Metal
import QuartzCore

// The full-screen player on the Mac's lock screen: a living backdrop made of the cover itself that
// moves with the music (the real sound, from this Mac or from the iPhone through Connect) as much
// as the song calls for, the big cover, the title, the synced lyrics sung word by word (a smooth
// fill for calm songs, punching words for rap), the progress, the controls and where it plays. It
// covers the whole screen (macOS's own clock and Now Playing widget included: it draws its own
// clock) but the bottom, where macOS's login (avatar, password) shows through. Shown when the Mac
// locks, gone when it unlocks. Settings → Lock Screen Player (on by default).
//
// macOS has no public way to draw on the lock screen. Like Atoll / SkyLightWindow, the windows are
// moved into a SkyLight space at the "notification center at screen lock" level (private API,
// loaded at run time: if it's missing on some macOS, the player just doesn't appear). The player
// never becomes the key window, so typing the password is untouched.
//
// AppKit + Core Animation + Metal only: in a Catalyst app SwiftUI is the iPad one, without
// NSHostingView — a plug-in using it doesn't load at all.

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
    private var stageView: LockStageView?
    private var controlsView: LockControlsView?
    private var locked = false
    private var asleep = false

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
            MainActor.assumeIsolated { self?.setAsleep(true) }
        }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setAsleep(false) }
        }
    }

    /// Something started playing while locked (e.g. from the iPhone): show it.
    func trackChanged() {
        if locked, stage == nil { show() }
        if model.title.isEmpty { hide() }
    }

    private func setAsleep(_ value: Bool) {
        asleep = value
        stageView?.paused = value
    }

    private func didLock() {
        send("diag:locked")
        locked = true
        setAsleep(false)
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
        let stageView = LockStageView(model: model, layout: layout, screen: screen, report: send)
        stageView.paused = asleep
        stage.contentView = stageView

        // Only the controls take clicks: everything else lets the lock screen have them.
        let rect = layout.controlsRect
        let controlsFrame = NSRect(x: screen.frame.minX + rect.minX,
                                   y: screen.frame.minY + layout.size.height - rect.maxY,
                                   width: rect.width, height: rect.height)
        let controls = LockScreenWindow(frame: controlsFrame, interactive: true)
        let controlsView = LockControlsView(size: rect.size, model: model, send: send)
        controls.contentView = controlsView
        stageView.controlsWindow = controls

        stage.alphaValue = 0
        controls.alphaValue = 0
        for window in [stage, controls] {
            space.adopt(window)
            window.orderFrontRegardless()
        }
        send("diag:lockScreen shown")
        self.stage = stage
        self.controls = controls
        self.stageView = stageView
        self.controlsView = controlsView
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.8
            stage.animator().alphaValue = 1
        }
    }

    private func hide() {
        let windows = [stage, controls].compactMap { $0 }
        stageView?.stop()
        controlsView?.stop()
        stage = nil
        controls = nil
        stageView = nil
        controlsView = nil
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

// MARK: - Layout

/// Where things go, in the screen's top-left coordinates: the clock top left, the big cover on the
/// left, the title / lyrics / progress / controls in a column on its right. Everything stays above
/// the bottom quarter, where macOS shows the login (avatar, name, password): the stage fades out
/// there, so it's always visible.
struct LockLayout {
    let size: CGSize

    var cover: CGFloat { min(size.height * 0.54, size.width * 0.35) }
    var coverCenter: CGPoint { CGPoint(x: size.width * 0.31, y: size.height * 0.44) }
    var coverRect: CGRect {
        CGRect(x: coverCenter.x - cover / 2, y: coverCenter.y - cover / 2, width: cover, height: cover)
    }
    var columnRect: CGRect {
        let x = coverRect.maxX + size.width * 0.06
        return CGRect(x: x, y: coverRect.minY, width: min(size.width - x - size.width * 0.055, 780), height: cover)
    }
    /// The controls and devices, at the bottom of the column (their own clickable window).
    var controlsHeight: CGFloat { 112 }
    var controlsRect: CGRect {
        CGRect(x: columnRect.minX - 10, y: coverRect.maxY - controlsHeight, width: columnRect.width + 20,
               height: controlsHeight)
    }
    var clockOrigin: CGPoint { CGPoint(x: size.width * 0.055, y: size.height * 0.04) }
    /// Below this the stage fades out: macOS's login (avatar, name, password) shows through.
    var loginFadeStart: CGFloat { max(coverRect.maxY + 10, size.height * 0.72) }
    var loginFadeEnd: CGFloat { loginFadeStart + size.height * 0.06 }
}

// MARK: - Audio → motion

/// Turns the live bands and spectrum into smooth motion: eased levels, beats (spectral flux of the
/// lows), voice onsets (flux of the mids), ripples on beats, a flow phase that speeds up with the
/// music, and what the song is like (average energy, beats per second). Stepped once per frame.
@MainActor
final class VisualizerEngine {
    var provider: () -> [NSNumber] = { [] }
    var spectrumProvider: () -> [NSNumber] = { [] }
    static let barCount = 48
    static let rippleLife: TimeInterval = 1.8

    private(set) var bands: [Double] = [0, 0, 0, 0]
    private(set) var spectrum = [Double](repeating: 0, count: VisualizerEngine.barCount)
    private(set) var beat: Double = 0
    private(set) var phase: Double = 0
    private(set) var energy: Double = 0
    private(set) var ripples: [(start: TimeInterval, strength: Double)] = []
    /// Real audio is reaching this Mac (else a calm synthetic motion while playing).
    private(set) var live = false
    private var lastStep: TimeInterval = 0
    private var lastBeat: TimeInterval = 0
    private var bassAverage: Double = 0
    private var previous = [Double](repeating: 0, count: VisualizerEngine.barCount)
    private var previousVocal = [Double](repeating: 0, count: 23)
    private var fluxMean: Double = 0
    private var fluxVariance: Double = 0
    private var vocalMean: Double = 0
    private var vocalVariance: Double = 0
    private var lastOnset: TimeInterval = 0
    /// A syllable-like attack in the voice band (≈ 250 Hz – 4 kHz) this frame: the lyrics snap
    /// their words to these.
    private(set) var onset = false
    /// Over the last ~10 s: how loud, and how many beats per second.
    private(set) var averageEnergy: Double = 0
    private(set) var beatRate: Double = 0
    private var songStart: TimeInterval = 0

    /// Starts measuring a new song.
    func newSong(at t: TimeInterval) {
        songStart = t
        averageEnergy = 0
        beatRate = 0
        ripples.removeAll()
    }

    /// The song's own mood from its sound, once ~8 s of it were heard (nil before / without audio).
    func measuredMood(at t: TimeInterval) -> SongMood? {
        guard live, t - songStart > 8 else { return nil }
        if averageEnergy < 0.26 && beatRate < 0.9 { return .calm }
        if beatRate > 1.7 && averageEnergy > 0.42 { return .dance }
        return .pop
    }

    /// How strongly the visuals follow the beats: the mood's, nudged by what's heard.
    func drive(for mood: SongMood?, at t: TimeInterval) -> Double {
        let base = (mood ?? measuredMood(at: t) ?? .pop).drive
        guard live, t - songStart > 4 else { return base }
        let heard = min(1, averageEnergy * 0.9 + min(beatRate / 2.2, 1) * 0.5)
        return min(1, max(0, base * 0.65 + heard * 0.35))
    }

    func step(_ t: TimeInterval, playing: Bool) {
        let dt = lastStep == 0 ? 1.0 / 60 : min(max(t - lastStep, 0), 0.1)
        lastStep = t
        var bandTarget = provider().map(\.doubleValue)
        var spectrumTarget = spectrumProvider().map(\.doubleValue)
        live = bandTarget.count == 4 || spectrumTarget.count == Self.barCount
        if bandTarget.count != 4 {
            bandTarget = playing
                ? [0.38 + 0.16 * sin(t * 2.2), 0.30 + 0.12 * sin(t * 1.4 + 1),
                   0.24 + 0.10 * sin(t * 1.8 + 2), 0.18 + 0.08 * sin(t * 2.7 + 3)]
                : [0, 0, 0, 0]
        }
        for i in 0..<4 {
            let rise = bandTarget[i] > bands[i]
            bands[i] += (min(max(bandTarget[i], 0), 1) - bands[i]) * (1 - exp(-(rise ? 24 : 7) * dt))
        }
        let hasSpectrum = spectrumTarget.count == Self.barCount
        if !hasSpectrum {
            // No real spectrum (e.g. an older iPhone build plays): the 4 bands spread over the bars.
            let n = Self.barCount
            spectrumTarget = (0..<n).map { j in
                let x = Double(j) / Double(n - 1) * 3
                let i = min(Int(x), 2)
                let f = x - Double(i)
                let s = f * f * (3 - 2 * f)
                let base = bands[i] * (1 - s) + bands[i + 1] * s
                let shimmer = 0.75 + 0.25 * sin(phase * 3.1 + Double(j) * 0.9) * sin(phase * 1.7 + Double(j) * 0.37)
                return min(1, base * shimmer)
            }
        }
        for j in 0..<Self.barCount {
            let v = min(max(spectrumTarget[j], 0), 1)
            spectrum[j] += (v - spectrum[j]) * (1 - exp(-(v > spectrum[j] ? 30 : 10) * dt))
        }

        // Beats: a jump of the lows above their recent behaviour (spectral flux), else the bass band.
        var isBeat = false
        if hasSpectrum {
            var flux = 0.0
            for j in 0..<12 { flux += max(0, spectrumTarget[j] - previous[j]) }
            previous = spectrumTarget
            let a = 1 - exp(-dt / 0.6)
            let delta = flux - fluxMean
            fluxMean += delta * a
            fluxVariance += (delta * delta - fluxVariance) * a
            isBeat = flux > fluxMean + 1.6 * fluxVariance.squareRoot() + 0.05

            var vocal = 0.0
            for j in 14...36 { vocal += max(0, spectrumTarget[j] - previousVocal[j - 14]) }
            for j in 14...36 { previousVocal[j - 14] = spectrumTarget[j] }
            let b = 1 - exp(-dt / 0.4)
            let dv = vocal - vocalMean
            vocalMean += dv * b
            vocalVariance += (dv * dv - vocalVariance) * b
            onset = playing && vocal > vocalMean + 1.3 * vocalVariance.squareRoot() + 0.04 && t - lastOnset > 0.09
            if onset { lastOnset = t }
        } else {
            bassAverage += (bands[0] - bassAverage) * (1 - exp(-1.6 * dt))
            isBeat = bands[0] > bassAverage * 1.22 + 0.06
            onset = false
        }
        var fired = false
        if playing, isBeat, t - lastBeat > 0.24 {
            lastBeat = t
            fired = true
            beat = 1
            ripples.append((t, min(1, 0.45 + bands[0])))
            if ripples.count > 4 { ripples.removeFirst(ripples.count - 4) }
        }
        beat *= exp(-5.0 * dt)
        ripples.removeAll { t - $0.start > Self.rippleLife }
        let level = spectrum.reduce(0, +) / Double(Self.barCount) * 0.6 + bands.reduce(0, +) / 4 * 0.6
        energy += (min(level, 1) - energy) * (1 - exp(-4 * dt))
        if playing {
            let a = 1 - exp(-dt / 10)
            averageEnergy += (energy - averageEnergy) * a
            beatRate += ((fired ? 1 / dt : 0) - beatRate) * a
        }
        phase += dt * (0.4 + energy * 1.2)
    }
}

// MARK: - Cover images

/// The cover and what the lock screen makes of it, prepared once per song (off the main thread).
struct ArtworkSet: @unchecked Sendable {
    let cover: NSImage
    let coverImage: CGImage
    /// Small, blurred and saturated: the backdrop when Metal isn't available.
    let backdrop: CGImage?

    private static let context = CIContext()

    init?(_ image: NSImage) {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let cover = Self.draw(source, side: 800) else { return nil }
        self.cover = image
        coverImage = cover
        if let small = Self.draw(source, side: 256) {
            let ci = CIImage(cgImage: small)
            let soft = ci.clampedToExtent()
                .applyingGaussianBlur(sigma: 14)
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.3])
                .cropped(to: ci.extent)
            backdrop = Self.context.createCGImage(soft, from: ci.extent)
        } else {
            backdrop = nil
        }
    }

    /// The image in a square of `side` pixels (filled, centered).
    static func draw(_ image: CGImage, side: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let scale = CGFloat(side) / max(min(w, h), 1)
        let size = CGSize(width: w * scale, height: h * scale)
        context.draw(image, in: CGRect(x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2,
                                       width: size.width, height: size.height))
        return context.makeImage()
    }
}

// MARK: - Cover colors

enum Palette {
    static let fallback: [NSColor] = [NSColor(srgbRed: 0.49, green: 0.36, blue: 1.0, alpha: 1),
                                      NSColor(srgbRed: 0.98, green: 0.30, blue: 0.55, alpha: 1),
                                      NSColor(srgbRed: 0.20, green: 0.60, blue: 1.0, alpha: 1),
                                      NSColor(srgbRed: 0.69, green: 0.47, blue: 1.0, alpha: 1),
                                      NSColor(srgbRed: 0.30, green: 0.20, blue: 0.80, alpha: 1)]

    /// 5 colors of the cover for the visualizer: its most vivid distinct hues first, then its
    /// dominant color, lifted so they glow on black. A grey cover gets a soft tint of its own grey.
    static func colors(of image: CGImage) -> [NSColor] {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return fallback }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var candidates: [(h: Double, s: Double, b: Double, score: Double)] = []
        var sum = (r: 0.0, g: 0.0, b: 0.0)
        for p in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[p]) / 255, g = Double(pixels[p + 1]) / 255, b = Double(pixels[p + 2]) / 255
            sum = (sum.r + r, sum.g + g, sum.b + b)
            let c = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
            c.getHue(&h, saturation: &s, brightness: &v, alpha: nil)
            candidates.append((Double(h), Double(s), Double(v), Double(s) * (0.35 + Double(v))))
        }
        var picked: [(h: Double, s: Double, b: Double)] = []
        for c in candidates.sorted(by: { $0.score > $1.score }) where c.s > 0.2 && c.b > 0.15 {
            if picked.contains(where: { min(abs($0.h - c.h), 1 - abs($0.h - c.h)) < 0.07 }) { continue }
            picked.append((c.h, c.s, c.b))
            if picked.count == 4 { break }
        }
        let count = Double(side * side)
        let dominant = NSColor(srgbRed: sum.r / count, green: sum.g / count, blue: sum.b / count, alpha: 1)
        var dh: CGFloat = 0, ds: CGFloat = 0, db: CGFloat = 0
        dominant.getHue(&dh, saturation: &ds, brightness: &db, alpha: nil)
        guard !picked.isEmpty else {
            // Black & white cover: its grey, warmed by the app's violet.
            return fallback.map { $0.blended(withFraction: 0.45, of: NSColor(white: max(db, 0.6), alpha: 1)) ?? $0 }
        }
        var colors = picked.map {
            NSColor(hue: $0.h, saturation: min(1, max($0.s, 0.45) * 1.12), brightness: max($0.b, 0.80), alpha: 1)
        }
        colors.append(NSColor(hue: dh, saturation: min(1, max(ds, 0.35) * 1.1), brightness: max(db, 0.6), alpha: 1))
        // Fewer than 5 vivid hues: neighbours of the first one.
        var shift = 0.06
        while colors.count < 5 {
            let base = picked[0]
            colors.append(NSColor(hue: (base.h + shift + 1).truncatingRemainder(dividingBy: 1),
                                  saturation: min(1, max(base.s, 0.45)), brightness: 0.9, alpha: 1))
            shift = shift > 0 ? -shift : -shift + 0.06
        }
        return Array(colors.prefix(5))
    }
}

// MARK: - GPU visualizer

/// Draws `lockStageShaderSource` into a CAMetalLayer, with the blurred cover as its texture. The
/// pipeline is compiled once per run.
@MainActor
final class StageRenderer {
    struct Failure: Error, CustomStringConvertible { let description: String }

    let layer = CAMetalLayer()
    let renderScale: CGFloat
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private static var compiled: (device: MTLDevice, pipeline: MTLRenderPipelineState)?

    init(size: CGSize, renderScale: CGFloat) throws {
        let device: MTLDevice
        let pipeline: MTLRenderPipelineState
        if let compiled = Self.compiled {
            device = compiled.device
            pipeline = compiled.pipeline
        } else {
            guard let d = MTLCreateSystemDefaultDevice() else { throw Failure(description: "no Metal device") }
            let library = try d.makeLibrary(source: lockStageShaderSource, options: nil)
            guard let vertex = library.makeFunction(name: "stage_vertex"),
                  let fragment = library.makeFunction(name: "stage_fragment") else {
                throw Failure(description: "shader functions missing")
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try d.makeRenderPipelineState(descriptor: descriptor)
            device = d
            Self.compiled = (d, pipeline)
        }
        guard let queue = device.makeCommandQueue() else { throw Failure(description: "no command queue") }
        self.queue = queue
        self.pipeline = pipeline
        self.renderScale = renderScale
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = false
        layer.maximumDrawableCount = 3
        layer.frame = CGRect(origin: .zero, size: size)
        layer.contentsScale = renderScale
        layer.drawableSize = CGSize(width: (size.width * renderScale).rounded(), height: (size.height * renderScale).rounded())
    }

    var drawableSize: CGSize { layer.drawableSize }

    private var art: MTLTexture?
    private var artKey: CGImage?

    /// The blurred cover the background is made of (a 1×1 grey without one: the palette is used).
    func setArtwork(_ image: CGImage?) {
        guard image !== artKey || art == nil else { return }
        artKey = image
        let side = image == nil ? 1 : 128
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: side, height: side,
                                                                  mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = layer.device?.makeTexture(descriptor: descriptor) else { return }
        var pixels = [UInt8](repeating: 128, count: side * side * 4)
        if let image, let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                              bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.interpolationQuality = .high
            // A bitmap context keeps the top row first in memory, like a Metal texture: no flip.
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        texture.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, withBytes: pixels,
                        bytesPerRow: side * 4)
        art = texture
    }

    func draw(uniforms: [Float]) {
        guard let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        uniforms.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        if art == nil { setArtwork(nil) }
        encoder.setFragmentTexture(art, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}

// MARK: - Stage (everything but the controls; never takes clicks)

/// How the line being sung is shown.
private enum LyricStyle {
    /// A smooth fill, word after word (calm songs).
    case sweep
    /// Words light up one by one with a small lift.
    case pop
    /// Each word punches in — bigger, glowing — snapped to the attacks of the voice (rap).
    case punch

    init(_ mood: SongMood) {
        switch mood {
        case .calm: self = .sweep
        case .pop, .dance: self = .pop
        case .punch: self = .punch
        }
    }
}

/// A lyric line laid out word by word (our own wrapping: the fill and the punches know where every
/// word is, on every line of it).
private final class LyricRow {
    let container = CALayer()
    var words: [CATextLayer] = []
    var texts: [NSAttributedString] = []
    /// Syllables of each word: how long it takes to sing, roughly.
    var weights: [Double] = []
    var height: CGFloat = 0
    /// From the top of the stack.
    var top: CGFloat = 0
    // While it's the line being sung:
    var lit: [CATextLayer] = []
    var masks: [CAGradientLayer] = []
    var onsets: [Double] = []
    var ends: [Double] = []
    var current = -1
    var style = LyricStyle.pop
}

/// The visualizer (GPU, or the blurred cover if Metal isn't there) with Core Animation layers on
/// top, stepped by the display link. Layers use AppKit's bottom-left coordinates: `flip` turns the
/// layout's top-left rects into them. The mouse is read each frame (the window takes no events).
final class LockStageView: NSView {
    private let model: MenuBarModel
    private let geo: LockLayout
    private let scale: CGFloat
    private let screenFrame: CGRect
    private let report: (String) -> Void
    weak var controlsWindow: NSWindow?
    private let root = CALayer()

    private var renderer: StageRenderer?
    private let fallback = CALayer()
    private let fallbackDim = CALayer()
    private let fallbackFade = CAGradientLayer()
    private var uniforms = [Float](repeating: 0, count: LockStageUniform.count)

    private let clockLayer = CATextLayer()
    private let dateLayer = CATextLayer()

    private let coverFrame = CALayer()      // shadow, scale
    private let coverClip = CALayer()       // rounded corners
    private let coverGradient = CAGradientLayer()
    private let coverNote = CALayer()
    private let coverImage = CALayer()

    private let badgeLayer = CATextLayer()
    private let titleLayer = CATextLayer()
    private let artistLayer = CATextLayer()

    private let lyricsContainer = CALayer()
    private let lyricsStack = CALayer()
    private var rows: [LyricRow] = []
    private var lyricsStackHeight: CGFloat = 0
    private var lyricsKey = ""
    private var activeLyric = Int.min

    private let infoLayer = CALayer()       // the album, when there are no lyrics
    private var infoKey = ""

    private let track = CALayer()
    private let trackFill = CAGradientLayer()
    private let elapsedLayer = CATextLayer()
    private let remainingLayer = CATextLayer()

    private var link: CADisplayLink?
    private var observer: UUID?
    private var shownArtwork: CGImage?
    private var songId = ""
    private var region = CGRect.zero        // lyrics / album area (top-left)
    private var restScale: CGFloat = 0.95
    private var drive: Double = 0.4
    private var lastTimes = ""
    private var lastClock = ""
    private var mouse = CGPoint.zero
    private var lastMouseMove: TimeInterval = 0
    private var mouseActive: Double = 0
    private var reveal: Double = 0
    private var controlsAlpha: CGFloat = 0
    private var started: TimeInterval = 0
    var paused = false { didSet { link?.isPaused = paused } }

    private static let upcomingOpacity: [Float] = [0.5, 0.32, 0.2, 0.12]
    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("jmm")
        return f
    }()
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return f
    }()

    init(model: MenuBarModel, layout: LockLayout, screen: NSScreen, report: @escaping (String) -> Void) {
        self.model = model
        self.geo = layout
        self.scale = screen.backingScaleFactor
        self.screenFrame = screen.frame
        self.report = report
        super.init(frame: CGRect(origin: .zero, size: layout.size))
        // Layer-hosting: the tree is ours, AppKit doesn't touch it.
        layer = root
        wantsLayer = true
        root.frame = bounds
        root.contentsScale = scale
        do {
            // Soft light needs no Retina resolution (and keeps the GPU cool); the crisp parts are
            // layers on top.
            let r = try StageRenderer(size: layout.size, renderScale: min(scale, 1.0))
            renderer = r
            root.addSublayer(r.layer)
            report("diag:lockScreen visualizer metal")
        } catch {
            let message = String(describing: error).replacingOccurrences(of: "\n", with: " ")
            report("diag:lockScreen visualizer fallback: " + String(message.prefix(900)))
            fallback.frame = bounds
            fallback.contentsGravity = .resizeAspectFill
            fallback.masksToBounds = true
            fallbackDim.frame = bounds
            fallbackDim.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor
            let container = CALayer()
            container.frame = bounds
            container.addSublayer(fallback)
            container.addSublayer(fallbackDim)
            // Same fade at the bottom as the shader: the login shows through.
            fallbackFade.frame = bounds
            fallbackFade.colors = [NSColor.black, .black, NSColor.black.withAlphaComponent(0.18)].map(\.cgColor)
            let h = layout.size.height
            fallbackFade.locations = [0, NSNumber(value: Double(layout.loginFadeStart / h)),
                                      NSNumber(value: Double(min(layout.loginFadeEnd / h, 1)))]
            fallbackFade.startPoint = CGPoint(x: 0.5, y: 1)
            fallbackFade.endPoint = CGPoint(x: 0.5, y: 0)
            container.mask = fallbackFade
            root.addSublayer(container)
        }
        build()
        observer = model.observe { [weak self] in self?.reload() }
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    func stop() {
        link?.invalidate()
        link = nil
        if let observer { model.stopObserving(observer) }
        observer = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, link == nil else { return }
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        link.isPaused = paused
        self.link = link
    }

    /// A top-left rect of the layout in the layers' bottom-left coordinates.
    private func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: geo.size.height - r.maxY, width: r.width, height: r.height)
    }

    private func text(_ string: String, _ font: NSFont, _ color: NSColor = .white, kern: CGFloat = 0) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .kern: kern])
    }

    private func lineHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) + 2 }

    private func textLayer(_ l: CATextLayer, shadow: Bool = true) {
        l.contentsScale = scale
        l.truncationMode = .end
        l.isWrapped = false
        if shadow {
            l.shadowColor = NSColor.black.cgColor
            l.shadowOpacity = 0.45
            l.shadowRadius = 10
            l.shadowOffset = CGSize(width: 0, height: -2)
        }
        root.addSublayer(l)
    }

    /// The glow of sung words: the cover's first color, lifted.
    private var accent: NSColor { model.palette[0].blended(withFraction: 0.3, of: .white) ?? .white }

    private func build() {
        let c = geo.cover
        let r = c * 0.05

        textLayer(clockLayer)
        textLayer(dateLayer)

        // The cover (flat: no tilt, no reflection over it).
        let coverRect = flip(geo.coverRect)
        coverFrame.bounds = CGRect(x: 0, y: 0, width: c, height: c)
        coverFrame.position = CGPoint(x: coverRect.midX, y: coverRect.midY)
        coverFrame.shadowColor = NSColor.black.cgColor
        coverFrame.shadowOpacity = 0.55
        coverFrame.shadowRadius = c * 0.08
        coverFrame.shadowOffset = CGSize(width: 0, height: -c * 0.04)
        coverFrame.shadowPath = CGPath(roundedRect: coverFrame.bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        coverClip.frame = coverFrame.bounds
        coverClip.cornerRadius = r
        coverClip.cornerCurve = .continuous
        coverClip.masksToBounds = true
        coverClip.borderWidth = 1
        coverClip.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        coverGradient.frame = coverClip.bounds
        coverGradient.startPoint = CGPoint(x: 0, y: 1)
        coverGradient.endPoint = CGPoint(x: 1, y: 0)
        let note = c * 0.3
        coverNote.frame = CGRect(x: (c - note) / 2, y: (c - note) / 2, width: note, height: note)
        coverNote.contentsGravity = .resizeAspect
        coverNote.contents = tinted(symbol("music.note", size: note, weight: .medium), .white.withAlphaComponent(0.8))
        coverImage.frame = coverClip.bounds
        coverImage.contentsGravity = .resizeAspectFill
        [coverGradient, coverNote, coverImage].forEach(coverClip.addSublayer)
        coverFrame.addSublayer(coverClip)
        root.addSublayer(coverFrame)

        textLayer(badgeLayer, shadow: false)
        textLayer(titleLayer)
        textLayer(artistLayer)

        // Lyrics: a stack that slides, faded at the top and bottom of its area.
        lyricsContainer.masksToBounds = true
        let fade = CAGradientLayer()
        fade.colors = [NSColor.clear, .black, .black, .clear].map(\.cgColor)
        fade.locations = [0, 0.14, 0.82, 1]
        fade.startPoint = CGPoint(x: 0.5, y: 1)
        fade.endPoint = CGPoint(x: 0.5, y: 0)
        lyricsContainer.mask = fade
        lyricsContainer.addSublayer(lyricsStack)
        root.addSublayer(lyricsContainer)
        root.addSublayer(infoLayer)

        track.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
        track.cornerRadius = 2.5
        trackFill.startPoint = CGPoint(x: 0, y: 0.5)
        trackFill.endPoint = CGPoint(x: 1, y: 0.5)
        trackFill.cornerRadius = 2.5
        trackFill.shadowOpacity = 0.6
        trackFill.shadowRadius = 6
        trackFill.shadowOffset = .zero
        track.addSublayer(trackFill)
        root.addSublayer(track)
        textLayer(elapsedLayer, shadow: false)
        textLayer(remainingLayer, shadow: false)
        remainingLayer.alignmentMode = .right
    }

    // MARK: Content

    /// Song, cover, colors or lyrics changed.
    private func reload() {
        if model.id != songId {
            songId = model.id
            model.engine.newSong(at: CACurrentMediaTime())
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let palette = model.palette
        coverGradient.colors = palette.prefix(3).map(\.cgColor)
        trackFill.colors = [palette[0].cgColor, palette[1].cgColor]
        trackFill.shadowColor = palette[0].cgColor

        let art = model.artwork
        if art?.coverImage !== shownArtwork {
            shownArtwork = art?.coverImage
            for l in [coverImage, fallback] {
                let fade = CATransition()
                fade.duration = 0.9
                fade.type = .fade
                l.add(fade, forKey: "fade")
            }
            coverImage.contents = art?.coverImage
            fallback.contents = art?.backdrop
            renderer?.setArtwork(art?.backdrop)
        }
        layoutColumn()
        CATransaction.commit()
    }

    /// The column, top to bottom: "Playing on …", title, artist; the lyrics (or the album); and
    /// from the bottom: the controls' window, the progress.
    private func layoutColumn() {
        let col = geo.columnRect
        let width = col.width
        var y = col.minY

        if let remote = model.remoteDevice {
            badgeLayer.isHidden = false
            let font = NSFont.systemFont(ofSize: 12, weight: .bold)
            badgeLayer.string = text("PLAYING ON \(remote.name.uppercased())", font, accent, kern: 1.4)
            badgeLayer.frame = flip(CGRect(x: col.minX, y: y, width: width, height: lineHeight(font)))
            y += lineHeight(font) + 8
        } else {
            badgeLayer.isHidden = true
        }

        let hasLyrics = !model.lyrics.isEmpty
        let titleFont = NSFont.systemFont(ofSize: min(geo.cover * 0.11, 64), weight: .heavy)
        let title = text(model.title, titleFont)
        let needed = ceil(title.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        let lines: CGFloat = !hasLyrics && needed > lineHeight(titleFont) * 1.4 ? 2 : 1
        titleLayer.string = title
        titleLayer.isWrapped = lines > 1
        titleLayer.frame = flip(CGRect(x: col.minX, y: y, width: width, height: lineHeight(titleFont) * lines))
        y += lineHeight(titleFont) * lines + 2

        let artistFont = NSFont.systemFont(ofSize: titleFont.pointSize * 0.46, weight: .semibold)
        artistLayer.string = text(model.artist, artistFont, NSColor.white.withAlphaComponent(0.78))
        artistLayer.frame = flip(CGRect(x: col.minX, y: y, width: width, height: lineHeight(artistFont)))
        y += lineHeight(artistFont)

        let trackY = geo.controlsRect.minY - 40
        let hasProgress = model.duration > 0
        track.isHidden = !hasProgress
        elapsedLayer.isHidden = !hasProgress
        remainingLayer.isHidden = !hasProgress
        track.frame = flip(CGRect(x: col.minX, y: trackY, width: width, height: 5))
        let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        elapsedLayer.frame = flip(CGRect(x: col.minX, y: trackY + 11, width: width, height: lineHeight(timeFont)))
        remainingLayer.frame = elapsedLayer.frame

        region = CGRect(x: col.minX, y: y + 18, width: width, height: max(0, trackY - 20 - (y + 18)))
        lyricsContainer.frame = flip(region)
        lyricsContainer.mask?.frame = lyricsContainer.bounds
        infoLayer.frame = flip(region)
        lyricsContainer.isHidden = !hasLyrics
        infoLayer.isHidden = hasLyrics
        if hasLyrics {
            buildLyrics()
        } else {
            rows.forEach { $0.container.removeFromSuperlayer() }
            rows = []
            lyricsKey = ""
            buildInfo()
        }
    }

    // MARK: Lyrics

    private var lyricFont: NSFont { NSFont.systemFont(ofSize: min(geo.cover * 0.068, 38), weight: .bold) }

    /// Syllables, roughly: groups of vowels (French and English alike), at least one.
    private static func syllables(_ word: String) -> Double {
        let vowels = Set("aeiouyàâäéèêëîïôöùûüœæ")
        var count = 0
        var inVowel = false
        for ch in word.lowercased() {
            let v = vowels.contains(ch)
            if v && !inVowel { count += 1 }
            inVowel = v
        }
        return Double(max(count, 1))
    }

    private func buildLyrics() {
        let key = "\(model.id)|\(model.lyrics.count)|\(Int(region.width))|\(Int(region.height))"
        guard key != lyricsKey else { return }
        lyricsKey = key
        rows.forEach { $0.container.removeFromSuperlayer() }
        rows = []
        activeLyric = Int.min
        let width = region.width
        let font = lyricFont
        let lh = lineHeight(font)
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        var top: CGFloat = 0
        for line in model.lyrics {
            let row = LyricRow()
            var words = line.text.split(separator: " ").map(String.init)
            if words.isEmpty { words = ["♪"] }
            // Our own wrapping: word frames, top-left within the line.
            var frames: [CGRect] = []
            var x: CGFloat = 0
            var lineIndex: CGFloat = 0
            for word in words {
                let string = text(word, font)
                let w = ceil(string.size().width) + 2
                if x > 0 && x + w > width {
                    lineIndex += 1
                    x = 0
                }
                frames.append(CGRect(x: x, y: lineIndex * lh, width: min(w, width), height: lh))
                row.texts.append(string)
                row.weights.append(Self.syllables(word))
                x += w + space
            }
            row.height = (lineIndex + 1) * lh
            row.top = top
            row.container.anchorPoint = CGPoint(x: 0, y: 0.5)
            row.container.frame = CGRect(x: 0, y: 0, width: width, height: row.height)
            for (i, f) in frames.enumerated() {
                let l = CATextLayer()
                l.contentsScale = scale
                l.string = row.texts[i]
                l.frame = CGRect(x: f.minX, y: row.height - f.maxY, width: f.width, height: f.height)
                row.container.addSublayer(l)
                row.words.append(l)
            }
            lyricsStack.addSublayer(row.container)
            rows.append(row)
            top += row.height + 16
        }
        lyricsStackHeight = max(top - 16, 1)
        lyricsStack.frame = CGRect(x: 0, y: 0, width: width, height: lyricsStackHeight)
        for row in rows {
            row.container.frame = CGRect(x: 0, y: lyricsStackHeight - row.top - row.height, width: width, height: row.height)
        }
        place(active: -1, animated: false)
    }

    /// The style for the coming line: the genre's mood, else what the sound says.
    private func currentStyle() -> LyricStyle {
        LyricStyle(model.genreMood ?? model.engine.measuredMood(at: CACurrentMediaTime()) ?? .pop)
    }

    /// Slides the stack so the line being sung sits a third of the way down, dims the others, and
    /// prepares the new line's words (bright copies, timing).
    private func place(active: Int, animated: Bool) {
        guard !rows.isEmpty else { return }
        if activeLyric >= 0, activeLyric < rows.count, activeLyric != active { deactivate(rows[activeLyric]) }
        activeLyric = active
        let anchor = min(max(active, 0), rows.count - 1)
        let stackTop = region.height * 0.30 - rows[anchor].top
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.7)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1))
        lyricsStack.position = CGPoint(x: region.width / 2, y: region.height - stackTop - lyricsStackHeight / 2)
        for (i, row) in rows.enumerated() {
            let d = i - active
            let opacity: Float
            if active < 0 {
                opacity = i == 0 ? 0.5 : 0.28
            } else if d == 0 {
                opacity = 1
            } else if d > 0 {
                opacity = Self.upcomingOpacity[min(d - 1, 3)]
            } else {
                opacity = 0.16
            }
            row.container.opacity = opacity
            row.container.transform = d == 0 ? CATransform3DIdentity : CATransform3DMakeScale(0.93, 0.93, 1)
        }
        CATransaction.commit()
        if active >= 0 { activate(active) }
    }

    private func activate(_ index: Int) {
        let lyrics = model.lyrics
        guard index < rows.count, index < lyrics.count else { return }
        let row = rows[index]
        row.style = currentStyle()
        // When each word is sung: the line's time spread over its syllables. Rap is dense, ballads
        // stretch over the whole gap to the next line.
        let start = lyrics[index].time
        let next = index + 1 < lyrics.count ? lyrics[index + 1].time : start + 5
        let available = max(0.3, next - start)
        let pace: (perSyllable: Double, minShare: Double)
        switch row.style {
        case .punch: pace = (0.16, 0.55)
        case .pop: pace = (0.22, 0.6)
        case .sweep: pace = (0.32, 0.85)
        }
        let total = max(row.weights.reduce(0, +), 1)
        let duration = min(available * 0.94, max(total * pace.perSyllable, available * pace.minShare))
        var cumulative = 0.0
        row.onsets = []
        row.ends = []
        for w in row.weights {
            row.onsets.append(start + duration * cumulative / total)
            cumulative += w
            row.ends.append(start + duration * cumulative / total)
        }
        row.current = -1

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let glow = accent.cgColor
        for (i, word) in row.words.enumerated() {
            word.opacity = row.style == .sweep ? 0.36 : 0.32
            let lit = CATextLayer()
            lit.contentsScale = scale
            lit.string = row.texts[i]
            lit.frame = word.frame
            lit.shadowColor = glow
            lit.shadowOffset = .zero
            lit.shadowRadius = row.style == .sweep ? 6 : 9
            lit.shadowOpacity = row.style == .sweep ? 0.45 : 0.6
            if row.style == .sweep {
                let mask = CAGradientLayer()
                mask.frame = lit.bounds
                mask.startPoint = CGPoint(x: 0, y: 0.5)
                mask.endPoint = CGPoint(x: 1, y: 0.5)
                mask.colors = [NSColor.black, .black, .clear].map(\.cgColor)
                mask.locations = [0, 0, 0.01]
                lit.mask = mask
                row.masks.append(mask)
            } else {
                lit.opacity = 0
            }
            row.container.addSublayer(lit)
            row.lit.append(lit)
        }
        CATransaction.commit()
    }

    /// The line is over: back to plain words (dimmed with the line).
    private func deactivate(_ row: LyricRow) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        row.lit.forEach { $0.removeFromSuperlayer() }
        row.lit = []
        row.masks = []
        row.onsets = []
        row.ends = []
        row.current = -1
        row.words.forEach { $0.opacity = 1 }
        CATransaction.commit()
    }

    /// One more word sung (pop / punch).
    private func light(_ row: LyricRow, _ k: Int) {
        guard k < row.lit.count else { return }
        let lit = row.lit[k]
        lit.opacity = 1
        row.words[k].opacity = 0
        let appear = CABasicAnimation(keyPath: "opacity")
        appear.fromValue = 0
        appear.toValue = 1
        appear.duration = row.style == .punch ? 0.05 : 0.14
        lit.add(appear, forKey: "appear")
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        let lift = CAKeyframeAnimation(keyPath: "transform.translation.y")
        let flash = CAKeyframeAnimation(keyPath: "shadowRadius")
        if row.style == .punch {
            pop.values = [1.0, 1.42, 0.95, 1.04, 1.0]
            pop.keyTimes = [0, 0.12, 0.4, 0.7, 1]
            pop.duration = 0.45
            lift.values = [0, 7, -1, 0]
            lift.keyTimes = [0, 0.15, 0.5, 1]
            lift.duration = 0.4
            flash.values = [28, 9]
            flash.duration = 0.5
        } else {
            pop.values = [1.0, 1.12, 1.0]
            pop.keyTimes = [0, 0.35, 1]
            pop.duration = 0.32
            lift.values = [0, 3, 0]
            lift.keyTimes = [0, 0.35, 1]
            lift.duration = 0.32
            flash.values = [16, 9]
            flash.duration = 0.4
        }
        pop.timingFunction = CAMediaTimingFunction(name: .easeOut)
        lit.add(pop, forKey: "pop")
        lit.add(lift, forKey: "lift")
        lit.add(flash, forKey: "flash")
    }

    /// The line being sung, this frame.
    private func singing(_ row: LyricRow, at position: Double, onset: Bool) {
        switch row.style {
        case .sweep:
            for (k, mask) in row.masks.enumerated() {
                let f = min(max((position - row.onsets[k]) / max(row.ends[k] - row.onsets[k], 0.05), 0), 1)
                // A soft edge that sweeps from before the word to past it.
                let e = f * 1.2 - 0.1
                mask.locations = [0, NSNumber(value: max(e - 0.1, 0)), NSNumber(value: max(e + 0.1, 0.0001))]
            }
        case .pop, .punch:
            var due = -1
            for (k, t) in row.onsets.enumerated() where t <= position + 0.04 { due = k }
            guard due > row.current else {
                // A voice attack just before the next word's time: take it now, on the beat.
                if onset, row.current + 1 < row.onsets.count, position >= row.onsets[row.current + 1] - 0.16 {
                    row.current += 1
                    light(row, row.current)
                }
                return
            }
            if due - row.current > 2 {
                // Far behind (a seek, a lock mid-line): catch up without a burst of animations.
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for k in (row.current + 1)..<min(due, row.lit.count) {
                    row.lit[k].opacity = 1
                    row.words[k].opacity = 0
                }
                CATransaction.commit()
                row.current = due - 1
            }
            // Rap: wait for the voice's attack (up to 0.12 s late) so the word lands on it.
            if row.style == .punch, !onset, position < row.onsets[row.current + 1] + 0.12 { return }
            row.current += 1
            light(row, row.current)
        }
    }

    /// No synced lyrics: the album (never what's next: no spoilers).
    private func buildInfo() {
        let key = "\(model.album)|\(Int(region.width))"
        guard key != infoKey else { return }
        infoKey = key
        infoLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        guard !model.album.isEmpty else { return }
        let font = NSFont.systemFont(ofSize: min(geo.cover * 0.045, 22), weight: .medium)
        let height = lineHeight(font)
        guard height + 6 <= region.height else { return }
        let l = CATextLayer()
        l.contentsScale = scale
        l.truncationMode = .end
        l.string = text(model.album, font, NSColor.white.withAlphaComponent(0.55))
        l.frame = CGRect(x: 0, y: region.height - 6 - height, width: region.width, height: height)
        l.shadowColor = NSColor.black.cgColor
        l.shadowOpacity = 0.4
        l.shadowRadius = 8
        l.shadowOffset = .zero
        infoLayer.addSublayer(l)
    }

    // MARK: Frame

    @objc private func tick(_ link: CADisplayLink) {
        let t = CACurrentMediaTime()
        if started == 0 { started = t; lastMouseMove = t }
        let engine = model.engine
        engine.step(t, playing: model.isPlaying)
        let dt = 1.0 / 60
        let bass = CGFloat(engine.bands[0])
        let beat = CGFloat(engine.beat)
        let now = Date()
        let position = model.position(at: now)
        drive += (engine.drive(for: model.genreMood, at: t) - drive) * (1 - exp(-dt / 2))

        // The mouse (read, not received: the stage takes no events) and the keyboard.
        let m = NSEvent.mouseLocation
        let point = CGPoint(x: m.x - screenFrame.minX, y: screenFrame.maxY - m.y)
        if hypot(point.x - mouse.x, point.y - mouse.y) > 0.5 { lastMouseMove = t }
        mouse = point
        mouseActive += ((t - lastMouseMove < 2.5 ? 1 : 0) - mouseActive) * (1 - exp(-dt * 3))
        let sinceKey = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
        let revealTarget: Double = sinceKey < 10 || point.y > geo.loginFadeStart ? 1 : 0
        reveal += (revealTarget - reveal) * (1 - exp(-dt * (revealTarget > reveal ? 8 : 1.5)))

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let clock = Self.clockFormatter.string(from: now)
        if clock != lastClock {
            lastClock = clock
            let font = NSFont.systemFont(ofSize: min(geo.size.height * 0.07, 84), weight: .thin)
            clockLayer.string = text(clock, font, NSColor.white.withAlphaComponent(0.9))
            let o = geo.clockOrigin
            clockLayer.frame = flip(CGRect(x: o.x, y: o.y, width: geo.size.width * 0.3, height: lineHeight(font)))
            let dateFont = NSFont.systemFont(ofSize: min(geo.size.height * 0.019, 19), weight: .semibold)
            dateLayer.string = text(Self.dateFormatter.string(from: now), dateFont, NSColor.white.withAlphaComponent(0.65))
            dateLayer.frame = flip(CGRect(x: o.x + 3, y: o.y + lineHeight(font) - 6, width: geo.size.width * 0.3,
                                          height: lineHeight(dateFont)))
        }

        // The cover: a little smaller when paused, breathing with the bass as much as the song hits.
        restScale += ((model.isPlaying ? 1 : 0.95) - restScale) * 0.08
        let breath = model.isPlaying ? (bass * 0.008 + bass * 0.022 * CGFloat(drive) + beat * 0.012 * CGFloat(drive)) : 0
        let coverScale = restScale + breath
        coverFrame.transform = CATransform3DMakeScale(coverScale, coverScale, 1)

        // Lyrics.
        if !rows.isEmpty {
            let lyrics = model.lyrics
            var active = -1
            for (i, line) in lyrics.enumerated() where line.time <= position + 0.12 { active = i }
            if active != activeLyric {
                CATransaction.commit()
                place(active: active, animated: activeLyric != Int.min)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
            }
            if active >= 0, active < rows.count { singing(rows[active], at: position, onset: engine.onset) }
        }

        if model.duration > 0 {
            var fill = track.bounds
            fill.size.width = track.bounds.width * CGFloat(position / max(model.duration, 1))
            trackFill.frame = fill
            let times = MenuBarModel.format(position) + "|" + MenuBarModel.format(model.duration - position)
            if times != lastTimes {
                lastTimes = times
                let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
                let color = NSColor.white.withAlphaComponent(0.6)
                elapsedLayer.string = text(MenuBarModel.format(position), font, color)
                remainingLayer.string = text("-" + MenuBarModel.format(model.duration - position), font, color)
            }
        }
        CATransaction.commit()

        // The controls show while the mouse moves (and while paused).
        let wantControls: CGFloat = (t - lastMouseMove < 4.5 || !model.isPlaying) ? 1 : 0
        var alpha = controlsAlpha + (wantControls - controlsAlpha) * 0.12
        if abs(alpha - wantControls) < 0.01 { alpha = wantControls }
        if alpha != controlsAlpha {
            controlsAlpha = alpha
            controlsWindow?.alphaValue = alpha
        }

        render(t: t, engine: engine, coverScale: coverScale)
    }

    private func render(t: TimeInterval, engine: VisualizerEngine, coverScale: CGFloat) {
        guard let renderer else {
            fallbackDim.opacity = Float(1 - engine.beat * 0.15 * drive)
            return
        }
        let ps = renderer.renderScale
        let size = renderer.drawableSize
        let U = LockStageUniform.self
        uniforms[U.resolution] = Float(size.width)
        uniforms[U.resolution + 1] = Float(size.height)
        uniforms[U.time] = Float(t.truncatingRemainder(dividingBy: 3600))
        uniforms[U.energy] = Float(engine.energy)
        for i in 0..<4 { uniforms[U.bands + i] = Float(engine.bands[i]) }
        uniforms[U.beat] = Float(engine.beat)
        uniforms[U.playing] = Float(min(max((restScale - 0.95) / 0.05, 0), 1))
        uniforms[U.mouse] = Float(mouse.x * ps)
        uniforms[U.mouse + 1] = Float(mouse.y * ps)
        uniforms[U.mouseActive] = Float(mouseActive)
        uniforms[U.pointScale] = Float(ps)
        let side = geo.cover * coverScale
        let center = geo.coverCenter
        uniforms[U.cover] = Float((center.x - side / 2) * ps)
        uniforms[U.cover + 1] = Float((center.y - side / 2) * ps)
        uniforms[U.cover + 2] = Float(side * ps)
        uniforms[U.cover + 3] = Float(side * ps)
        uniforms[U.coverRadius] = Float(side * 0.05 * ps)
        uniforms[U.reveal] = Float(reveal)
        uniforms[U.phase] = Float(engine.phase.truncatingRemainder(dividingBy: 10_000))
        uniforms[U.drive] = Float(drive)
        uniforms[U.hasCover] = model.artwork?.backdrop == nil ? 0 : 1
        uniforms[U.fadeStart] = Float(geo.loginFadeStart * ps)
        uniforms[U.fadeEnd] = Float(geo.loginFadeEnd * ps)
        let palette = model.palette
        for i in 0..<5 {
            var r: CGFloat = 0.5, g: CGFloat = 0.4, b: CGFloat = 1
            palette[i % palette.count].usingColorSpace(.sRGB)?.getRed(&r, green: &g, blue: &b, alpha: nil)
            uniforms[U.palette + i * 4] = Float(r)
            uniforms[U.palette + i * 4 + 1] = Float(g)
            uniforms[U.palette + i * 4 + 2] = Float(b)
            uniforms[U.palette + i * 4 + 3] = 1
        }
        // Rings only for songs that hit.
        let ripples = drive > 0.45 ? Array(engine.ripples.suffix(4)) : []
        for i in 0..<4 {
            if i < ripples.count {
                uniforms[U.rippleAges + i] = Float((t - ripples[i].start) / VisualizerEngine.rippleLife)
                uniforms[U.rippleStrengths + i] = Float(ripples[i].strength)
            } else {
                uniforms[U.rippleAges + i] = -1
                uniforms[U.rippleStrengths + i] = 0
            }
        }
        renderer.draw(uniforms: uniforms)
    }
}

/// A symbol image drawn in one color (CALayer contents can't be tinted).
private func tinted(_ image: NSImage?, _ color: NSColor) -> CGImage? {
    guard let image else { return nil }
    let result = NSImage(size: image.size, flipped: false) { rect in
        image.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        return true
    }
    return result.cgImage(forProposedRect: nil, context: nil, hints: nil)
}

// MARK: - Controls (the only part that takes clicks)

/// shuffle · ⏮ ⏯ ⏭ · repeat, favorite, and the devices to play on, in their own small window at
/// the bottom of the column.
final class LockControlsView: NSView {
    private let model: MenuBarModel
    private let send: (String) -> Void
    private var buttons: [String: ActionButton] = [:]
    private var chips: [ActionButton] = []
    private var chipsKey = ""
    private var observer: UUID?
    private var reportedClick = false

    override var isFlipped: Bool { true }

    init(size: CGSize, model: MenuBarModel, send: @escaping (String) -> Void) {
        self.model = model
        self.send = send
        super.init(frame: CGRect(origin: .zero, size: size))
        var x: CGFloat = 10
        let row: [(command: String, diameter: CGFloat)] = [("shuffle", 40), ("previous", 50), ("playpause", 64),
                                                           ("next", 50), ("repeat", 40)]
        for item in row {
            let b = ActionButton { [weak self] in self?.click(item.command) }
            b.frame = CGRect(x: x, y: (64 - item.diameter) / 2, width: item.diameter, height: item.diameter)
            b.imagePosition = .imageOnly
            b.layer?.cornerRadius = item.diameter / 2
            b.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
            addSubview(b)
            buttons[item.command] = b
            x += item.diameter + 16
        }
        let favorite = ActionButton { [weak self] in self?.click("favorite") }
        favorite.frame = CGRect(x: max(x + 8, size.width - 10 - 40), y: 12, width: 40, height: 40)
        favorite.imagePosition = .imageOnly
        favorite.layer?.cornerRadius = 20
        favorite.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        addSubview(favorite)
        buttons["favorite"] = favorite
        observer = model.observe { [weak self] in self?.reload() }
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    func stop() {
        if let observer { model.stopObserving(observer) }
        observer = nil
    }

    private func click(_ command: String) {
        if !reportedClick {
            reportedClick = true
            send("diag:lockScreen click works")
        }
        send(command)
    }

    private func style(_ b: ActionButton?, symbolName: String, size: CGFloat, filled: Bool = false, active: Bool = false) {
        guard let b else { return }
        b.image = symbol(symbolName, size: size, weight: .bold)
        let accent = model.palette[0].blended(withFraction: 0.25, of: .white) ?? .white
        b.contentTintColor = filled ? .black : active ? accent : NSColor.white.withAlphaComponent(0.85)
        b.layer?.backgroundColor = (filled ? NSColor.white : NSColor.white.withAlphaComponent(active ? 0.2 : 0.1)).cgColor
        b.layer?.borderWidth = filled ? 0 : 1
        b.isEnabled = !model.title.isEmpty
    }

    private func reload() {
        style(buttons["shuffle"], symbolName: "shuffle", size: 15, active: model.shuffle)
        style(buttons["previous"], symbolName: "backward.fill", size: 19)
        style(buttons["playpause"], symbolName: model.isPlaying ? "pause.fill" : "play.fill", size: 25, filled: true)
        style(buttons["next"], symbolName: "forward.fill", size: 19)
        style(buttons["repeat"], symbolName: model.repeatMode == "one" ? "repeat.1" : "repeat", size: 15,
              active: model.repeatMode != "off")
        style(buttons["favorite"], symbolName: model.isFavorite ? "star.fill" : "star", size: 16, active: model.isFavorite)

        let key = model.devices.map { "\($0.id)|\($0.name)|\($0.isPlaying)" }.joined(separator: ",")
        guard key != chipsKey else { return }
        chipsKey = key
        chips.forEach { $0.removeFromSuperview() }
        chips = []
        guard model.devices.count > 1 else { return }
        var x: CGFloat = 10
        for device in model.devices {
            let b = ActionButton { [weak self] in self?.click(device.transferCommand) }
            let color: NSColor = device.isPlaying ? .black : .white
            b.image = symbol(device.isPlaying ? "speaker.wave.2.fill" : device.systemImage, size: 12, weight: .semibold)
            b.imagePosition = .imageLeading
            b.contentTintColor = color
            b.attributedTitle = NSAttributedString(string: " " + device.displayName, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: color])
            b.lineBreakMode = .byTruncatingTail
            let width = min(b.intrinsicContentSize.width + 26, 190)
            guard x + width <= bounds.width - 10 else { break }
            b.frame = CGRect(x: x, y: 78, width: width, height: 30)
            b.layer?.cornerRadius = 15
            b.layer?.backgroundColor = (device.isPlaying ? NSColor.white : NSColor.white.withAlphaComponent(0.12)).cgColor
            b.layer?.borderWidth = device.isPlaying ? 0 : 1
            b.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
            addSubview(b)
            chips.append(b)
            x += width + 8
        }
    }
}
