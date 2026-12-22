import AppKit
import CoreImage
import Metal
import QuartzCore

// The full-screen player on the Mac's lock screen: a live visualizer in the cover's colors (the
// real spectrum of the music, from this Mac or from the iPhone through Connect), the big cover that
// leans toward the mouse, the title, the synced lyrics, the progress, the controls and where it
// plays. It covers the whole screen (macOS's own clock and Now Playing widget included: it draws
// its own clock); the login area at the bottom shows through as soon as you type. Shown when the
// Mac locks, gone when it unlocks. Settings → Lock Screen Player (on by default).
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
/// left, the title / lyrics / progress / controls in a column on its right. The login area (avatar,
/// password) macOS keeps at the bottom center stays clear of text.
struct LockLayout {
    let size: CGSize

    var cover: CGFloat { min(size.height * 0.50, size.width * 0.33) }
    var coverCenter: CGPoint { CGPoint(x: size.width * 0.31, y: size.height * 0.47) }
    var coverRect: CGRect {
        CGRect(x: coverCenter.x - cover / 2, y: coverCenter.y - cover / 2, width: cover, height: cover)
    }
    var columnRect: CGRect {
        let x = coverRect.maxX + size.width * 0.065
        return CGRect(x: x, y: coverRect.minY, width: min(size.width - x - size.width * 0.06, 760), height: cover)
    }
    /// The controls and devices, at the bottom of the column (their own clickable window).
    var controlsHeight: CGFloat { 112 }
    var controlsRect: CGRect {
        CGRect(x: columnRect.minX - 10, y: coverRect.maxY - controlsHeight, width: columnRect.width + 20,
               height: controlsHeight)
    }
    var clockOrigin: CGPoint { CGPoint(x: size.width * 0.06, y: size.height * 0.06) }
    /// macOS's login area: avatar, name, password.
    var loginCenter: CGPoint { CGPoint(x: size.width / 2, y: size.height * 0.87) }
    var loginRadii: CGSize { CGSize(width: 260, height: size.height * 0.16) }
}

// MARK: - Audio → motion

/// Turns the live bands and spectrum into smooth motion: eased levels, beats (spectral flux of the
/// lows), ripples on beats, a flow phase that speeds up with the music. Stepped once per frame.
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
    private var fluxMean: Double = 0
    private var fluxVariance: Double = 0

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
        } else {
            bassAverage += (bands[0] - bassAverage) * (1 - exp(-1.6 * dt))
            isBeat = bands[0] > bassAverage * 1.22 + 0.06
        }
        if playing, isBeat, t - lastBeat > 0.24 {
            lastBeat = t
            beat = 1
            ripples.append((t, min(1, 0.45 + bands[0])))
            if ripples.count > 4 { ripples.removeFirst(ripples.count - 4) }
        }
        beat *= exp(-5.0 * dt)
        ripples.removeAll { t - $0.start > Self.rippleLife }
        let level = spectrum.reduce(0, +) / Double(Self.barCount) * 0.6 + bands.reduce(0, +) / 4 * 0.6
        energy += (min(level, 1) - energy) * (1 - exp(-4 * dt))
        phase += dt * (0.5 + energy * 2.2)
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

/// Draws `lockStageShaderSource` into a CAMetalLayer. The pipeline is compiled once per run.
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

    func draw(uniforms: [Float], spectrum: [Float]) {
        guard let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        uniforms.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        spectrum.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}

// MARK: - Stage (everything but the controls; never takes clicks)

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
    private var uniforms = [Float](repeating: 0, count: LockStageUniform.count)

    private let clockLayer = CATextLayer()
    private let dateLayer = CATextLayer()

    private let coverFrame = CALayer()      // shadow, scale, tilt
    private let coverClip = CALayer()       // rounded corners
    private let coverGradient = CAGradientLayer()
    private let coverNote = CALayer()
    private let coverImage = CALayer()
    private let coverShine = CAGradientLayer()

    private let badgeLayer = CATextLayer()
    private let titleLayer = CATextLayer()
    private let artistLayer = CATextLayer()

    private let lyricsContainer = CALayer()
    private let lyricsStack = CALayer()
    private var lyricLayers: [CATextLayer] = []
    private var lyricTops: [CGFloat] = []
    private var lyricHeights: [CGFloat] = []
    private var lyricTexts: [NSAttributedString] = []
    private var lyricsStackHeight: CGFloat = 0
    private let sweepLayer = CATextLayer()
    private let sweepMask = CAGradientLayer()
    private var lyricsKey = ""
    private var activeLyric = Int.min

    private let infoLayer = CALayer()       // album + up next, when there are no lyrics
    private var infoKey = ""

    private let track = CALayer()
    private let trackFill = CAGradientLayer()
    private let elapsedLayer = CATextLayer()
    private let remainingLayer = CATextLayer()

    private var link: CADisplayLink?
    private var observer: UUID?
    private var shownArtwork: CGImage?
    private var region = CGRect.zero        // lyrics / info area (top-left)
    private var restScale: CGFloat = 0.94
    private var lastTimes = ""
    private var lastClock = ""
    private var mouse = CGPoint.zero
    private var lastMouseMove: TimeInterval = 0
    private var mouseActive: Double = 0
    private var swirl: Double = 0
    private var reveal: Double = 0
    private var tilt = CGPoint.zero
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
        root.backgroundColor = NSColor.black.cgColor
        do {
            // Half the Retina resolution is plenty for soft light (and keeps the GPU cool); the
            // crisp parts are layers on top.
            let r = try StageRenderer(size: layout.size, renderScale: min(scale, 1.25))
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
            fallbackDim.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
            root.addSublayer(fallback)
            root.addSublayer(fallbackDim)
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

    private func build() {
        let c = geo.cover
        let r = c * 0.06

        // Clock (macOS's own is under the stage).
        textLayer(clockLayer)
        textLayer(dateLayer)

        // The cover.
        let coverRect = flip(geo.coverRect)
        coverFrame.bounds = CGRect(x: 0, y: 0, width: c, height: c)
        coverFrame.position = CGPoint(x: coverRect.midX, y: coverRect.midY)
        coverFrame.shadowColor = NSColor.black.cgColor
        coverFrame.shadowOpacity = 0.55
        coverFrame.shadowRadius = c * 0.09
        coverFrame.shadowOffset = CGSize(width: 0, height: -c * 0.045)
        coverFrame.shadowPath = CGPath(roundedRect: coverFrame.bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        coverClip.frame = coverFrame.bounds
        coverClip.cornerRadius = r
        coverClip.cornerCurve = .continuous
        coverClip.masksToBounds = true
        coverClip.borderWidth = 1
        coverClip.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        coverGradient.frame = coverClip.bounds
        coverGradient.startPoint = CGPoint(x: 0, y: 1)
        coverGradient.endPoint = CGPoint(x: 1, y: 0)
        let note = c * 0.3
        coverNote.frame = CGRect(x: (c - note) / 2, y: (c - note) / 2, width: note, height: note)
        coverNote.contentsGravity = .resizeAspect
        coverNote.contents = tinted(symbol("music.note", size: note, weight: .medium), .white.withAlphaComponent(0.8))
        coverImage.frame = coverClip.bounds
        coverImage.contentsGravity = .resizeAspectFill
        // A soft reflection that follows the mouse across the cover.
        coverShine.type = .radial
        coverShine.colors = [NSColor.white.withAlphaComponent(0.42).cgColor, NSColor.white.withAlphaComponent(0).cgColor]
        coverShine.startPoint = CGPoint(x: 0.5, y: 0.5)
        coverShine.endPoint = CGPoint(x: 1, y: 1)
        coverShine.bounds = CGRect(x: 0, y: 0, width: c * 1.6, height: c * 1.6)
        coverShine.opacity = 0
        [coverGradient, coverNote, coverImage, coverShine].forEach(coverClip.addSublayer)
        coverFrame.addSublayer(coverClip)
        root.addSublayer(coverFrame)

        // Column text.
        textLayer(badgeLayer, shadow: false)
        textLayer(titleLayer)
        textLayer(artistLayer)

        // Lyrics: a stack that slides, faded at the top and bottom of its area.
        lyricsContainer.masksToBounds = true
        let fade = CAGradientLayer()
        fade.colors = [NSColor.clear, .black, .black, .clear].map(\.cgColor)
        fade.locations = [0, 0.16, 0.80, 1]
        fade.startPoint = CGPoint(x: 0.5, y: 1)
        fade.endPoint = CGPoint(x: 0.5, y: 0)
        lyricsContainer.mask = fade
        lyricsContainer.addSublayer(lyricsStack)
        sweepLayer.contentsScale = scale
        sweepLayer.isWrapped = true
        sweepLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
        sweepLayer.shadowOpacity = 0.9
        sweepLayer.shadowOffset = .zero
        sweepMask.startPoint = CGPoint(x: 0, y: 0.5)
        sweepMask.endPoint = CGPoint(x: 1, y: 0.5)
        sweepMask.colors = [NSColor.black, .black, .clear].map(\.cgColor)
        sweepLayer.mask = sweepMask
        root.addSublayer(lyricsContainer)
        root.addSublayer(infoLayer)

        // Progress.
        track.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
        track.cornerRadius = 2.5
        trackFill.startPoint = CGPoint(x: 0, y: 0.5)
        trackFill.endPoint = CGPoint(x: 1, y: 0.5)
        trackFill.cornerRadius = 2.5
        trackFill.shadowOpacity = 0.7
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let palette = model.palette
        coverGradient.colors = palette.prefix(3).map(\.cgColor)
        trackFill.colors = [palette[0].cgColor, palette[1].cgColor]
        trackFill.shadowColor = palette[0].cgColor
        sweepLayer.shadowColor = palette[0].cgColor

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
        }
        layoutColumn()
        CATransaction.commit()
    }

    /// The column, top to bottom: "Playing on …", title, artist; the lyrics (or album + Up Next);
    /// and from the bottom: the controls' window, the progress.
    private func layoutColumn() {
        let col = geo.columnRect
        let width = col.width
        var y = col.minY

        if let remote = model.remoteDevice {
            badgeLayer.isHidden = false
            let font = NSFont.systemFont(ofSize: 12, weight: .bold)
            badgeLayer.string = text("PLAYING ON \(remote.name.uppercased())", font,
                                     model.palette[0].blended(withFraction: 0.35, of: .white) ?? .white, kern: 1.4)
            badgeLayer.frame = flip(CGRect(x: col.minX, y: y, width: width, height: lineHeight(font)))
            y += lineHeight(font) + 8
        } else {
            badgeLayer.isHidden = true
        }

        let hasLyrics = !model.lyrics.isEmpty
        let titleFont = NSFont.systemFont(ofSize: min(geo.cover * 0.115, 64), weight: .heavy)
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

        // Progress just above the controls.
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
        if hasLyrics { buildLyrics() } else { buildInfo() }
    }

    private var lyricFont: NSFont { NSFont.systemFont(ofSize: min(geo.cover * 0.066, 34), weight: .bold) }

    private func buildLyrics() {
        let key = "\(model.id)|\(model.lyrics.count)|\(Int(region.width))|\(Int(region.height))"
        guard key != lyricsKey else { return }
        lyricsKey = key
        lyricLayers.forEach { $0.removeFromSuperlayer() }
        lyricLayers = []
        lyricTops = []
        lyricHeights = []
        lyricTexts = []
        activeLyric = Int.min
        let width = region.width
        var top: CGFloat = 0
        for line in model.lyrics {
            let string = text(line.text.isEmpty ? "♪" : line.text, lyricFont)
            let h = ceil(string.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading]).height) + 4
            let l = CATextLayer()
            l.contentsScale = scale
            l.isWrapped = true
            l.string = string
            l.anchorPoint = CGPoint(x: 0, y: 0.5)
            lyricsStack.addSublayer(l)
            lyricLayers.append(l)
            lyricTexts.append(string)
            lyricTops.append(top)
            lyricHeights.append(h)
            top += h + 16
        }
        lyricsStackHeight = max(top - 16, 1)
        lyricsStack.frame = CGRect(x: 0, y: 0, width: width, height: lyricsStackHeight)
        for (i, l) in lyricLayers.enumerated() {
            l.frame = CGRect(x: 0, y: lyricsStackHeight - lyricTops[i] - lyricHeights[i], width: width, height: lyricHeights[i])
        }
        sweepLayer.removeFromSuperlayer()
        lyricsStack.addSublayer(sweepLayer)
        place(active: -1, animated: false)
    }

    /// Slides the stack so the line being sung sits a third of the way down, and dims the others.
    private func place(active: Int, animated: Bool) {
        guard !lyricLayers.isEmpty else { return }
        activeLyric = active
        let anchor = max(active, 0)
        let targetTop = region.height * 0.30
        let stackTop = targetTop - lyricTops[anchor]   // from the top of the area
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.7)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1))
        lyricsStack.position = CGPoint(x: region.width / 2,
                                       y: region.height - stackTop - lyricsStackHeight / 2)
        for (i, l) in lyricLayers.enumerated() {
            let d = i - active
            let opacity: Float
            if active < 0 {
                opacity = i == 0 ? 0.55 : 0.3
            } else if d == 0 {
                opacity = 0.42  // the bright copy (sweepLayer) fills it as it's sung
            } else if d > 0 {
                opacity = Self.upcomingOpacity[min(d - 1, 3)]
            } else {
                opacity = 0.16
            }
            l.opacity = opacity
            l.transform = d == 0 ? CATransform3DIdentity : CATransform3DMakeScale(0.94, 0.94, 1)
        }
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if active >= 0 {
            sweepLayer.isHidden = false
            sweepLayer.string = lyricTexts[active]
            sweepLayer.frame = lyricLayers[active].frame
            sweepMask.frame = sweepLayer.bounds
            sweepMask.locations = [0, 0, 0.08]
        } else {
            sweepLayer.isHidden = true
        }
        CATransaction.commit()
    }

    /// No synced lyrics: the album and what's next.
    private func buildInfo() {
        let key = "\(model.album)|\(model.upNext.prefix(3).map(\.id).joined())|\(Int(region.width))"
        guard key != infoKey else { return }
        infoKey = key
        infoLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let width = region.width
        var top: CGFloat = 6
        func add(_ string: NSAttributedString, _ height: CGFloat, gap: CGFloat) {
            guard top + height <= region.height else { return }
            let l = CATextLayer()
            l.contentsScale = scale
            l.truncationMode = .end
            l.string = string
            l.frame = CGRect(x: 0, y: region.height - top - height, width: width, height: height)
            l.shadowColor = NSColor.black.cgColor
            l.shadowOpacity = 0.4
            l.shadowRadius = 8
            l.shadowOffset = .zero
            infoLayer.addSublayer(l)
            top += height + gap
        }
        if !model.album.isEmpty {
            let font = NSFont.systemFont(ofSize: min(geo.cover * 0.045, 22), weight: .medium)
            add(text(model.album, font, NSColor.white.withAlphaComponent(0.55)), lineHeight(font), gap: 26)
        }
        let entries = model.upNext.prefix(3)
        if !entries.isEmpty {
            let header = NSFont.systemFont(ofSize: 12, weight: .bold)
            add(text("UP NEXT", header, NSColor.white.withAlphaComponent(0.45), kern: 1.4), lineHeight(header), gap: 8)
            let font = NSFont.systemFont(ofSize: min(geo.cover * 0.04, 19), weight: .semibold)
            for e in entries {
                let line = NSMutableAttributedString(attributedString: text(e.title, font, NSColor.white.withAlphaComponent(0.82)))
                if !e.artist.isEmpty {
                    line.append(text("  " + e.artist, NSFont.systemFont(ofSize: font.pointSize, weight: .regular),
                                     NSColor.white.withAlphaComponent(0.45)))
                }
                add(line, lineHeight(font), gap: 6)
            }
        }
    }

    // MARK: Frame

    @objc private func tick(_ link: CADisplayLink) {
        let t = CACurrentMediaTime()
        if started == 0 { started = t; lastMouseMove = t }
        let engine = model.engine
        engine.step(t, playing: model.isPlaying)
        let dt = 1.0 / 60
        let c = geo.cover
        let bass = CGFloat(engine.bands[0])
        let beat = CGFloat(engine.beat)
        let now = Date()
        let position = model.position(at: now)

        // The mouse (read, not received: the stage takes no events) and the keyboard.
        let m = NSEvent.mouseLocation
        let point = CGPoint(x: m.x - screenFrame.minX, y: screenFrame.maxY - m.y)
        let moved = hypot(point.x - mouse.x, point.y - mouse.y)
        if moved > 0.5 { lastMouseMove = t }
        swirl += ((mouseActive > 0.1 ? min(Double(moved) / 30, 1.2) : 0) - swirl) * 0.08
        mouse = point
        mouseActive += ((t - lastMouseMove < 2.5 ? 1 : 0) - mouseActive) * (1 - exp(-dt * 3))
        let sinceKey = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
        let nearLogin = hypot((point.x - geo.loginCenter.x) / geo.loginRadii.width,
                              (point.y - geo.loginCenter.y) / geo.loginRadii.height) < 1.2
        let revealTarget = sinceKey < 8 ? 1.0 : (nearLogin && mouseActive > 0.5 ? 0.7 : 0)
        reveal += (revealTarget - reveal) * (1 - exp(-dt * (revealTarget > reveal ? 8 : 1.5)))

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // Clock.
        let clock = Self.clockFormatter.string(from: now)
        if clock != lastClock {
            lastClock = clock
            let font = NSFont.systemFont(ofSize: min(geo.size.height * 0.10, 112), weight: .thin)
            clockLayer.string = text(clock, font, NSColor.white.withAlphaComponent(0.92))
            let o = geo.clockOrigin
            clockLayer.frame = flip(CGRect(x: o.x, y: o.y, width: geo.size.width * 0.4, height: lineHeight(font)))
            let dateFont = NSFont.systemFont(ofSize: min(geo.size.height * 0.022, 22), weight: .semibold)
            dateLayer.string = text(Self.dateFormatter.string(from: now), dateFont, NSColor.white.withAlphaComponent(0.7))
            dateLayer.frame = flip(CGRect(x: o.x + 4, y: o.y + lineHeight(font) - 4, width: geo.size.width * 0.4,
                                          height: lineHeight(dateFont)))
        }

        // The cover: breathes with the bass, a little smaller when paused, leans toward the mouse.
        restScale += ((model.isPlaying ? 1 : 0.94) - restScale) * 0.1
        let coverScale = restScale + (model.isPlaying ? bass * 0.03 + beat * 0.015 : 0)
        let center = geo.coverCenter
        let target = CGPoint(x: (point.x - center.x) / geo.size.width * CGFloat(mouseActive) + CGFloat(sin(t * 0.37)) * 0.025,
                             y: (point.y - center.y) / geo.size.height * CGFloat(mouseActive) + CGFloat(cos(t * 0.29)) * 0.02)
        tilt.x += (target.x - tilt.x) * 0.08
        tilt.y += (target.y - tilt.y) * 0.08
        var transform = CATransform3DIdentity
        transform.m34 = -1 / 1500
        transform = CATransform3DRotate(transform, tilt.x * 0.55, 0, 1, 0)
        transform = CATransform3DRotate(transform, tilt.y * 0.55, 1, 0, 0)
        transform = CATransform3DScale(transform, coverScale, coverScale, 1)
        coverFrame.transform = transform
        let local = CGPoint(x: point.x - geo.coverRect.minX, y: geo.coverRect.maxY - point.y)
        coverShine.position = CGPoint(x: min(max(local.x, -c * 0.3), c * 1.3), y: min(max(local.y, -c * 0.3), c * 1.3))
        coverShine.opacity = Float(0.08 + mouseActive * 0.32)

        // Lyrics: the line being sung, filled from left to right as it goes.
        if !lyricLayers.isEmpty {
            let lyrics = model.lyrics
            var active = -1
            for (i, line) in lyrics.enumerated() where line.time <= position + 0.15 { active = i }
            if active != activeLyric {
                CATransaction.commit()
                place(active: active, animated: activeLyric != Int.min)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
            }
            if active >= 0 {
                let start = lyrics[active].time
                let end = active + 1 < lyrics.count ? lyrics[active + 1].time : start + 4
                let p = min(max((position - start) / min(max(end - start - 0.2, 0.4), 8), 0), 1)
                sweepMask.locations = [0, NSNumber(value: p), NSNumber(value: min(p + 0.08, 1))]
                sweepLayer.shadowRadius = 6 + bass * 16
            }
        }

        // Progress.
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
        let alpha = controlsAlpha + (wantControls - controlsAlpha) * 0.12
        if abs(alpha - controlsAlpha) > 0.002 || (alpha != wantControls && abs(alpha - wantControls) < 0.01) {
            controlsAlpha = abs(alpha - wantControls) < 0.01 ? wantControls : alpha
            controlsWindow?.alphaValue = controlsAlpha
        }

        render(t: t, engine: engine, coverScale: coverScale)
    }

    private func render(t: TimeInterval, engine: VisualizerEngine, coverScale: CGFloat) {
        guard let renderer else {
            fallbackDim.opacity = Float(1 - engine.beat * 0.25)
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
        uniforms[U.playing] = Float(min(max((restScale - 0.94) / 0.06, 0), 1))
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
        uniforms[U.coverRadius] = Float(side * 0.06 * ps)
        uniforms[U.reveal] = Float(reveal)
        uniforms[U.phase] = Float(engine.phase.truncatingRemainder(dividingBy: 10_000))
        uniforms[U.swirl] = Float(swirl)
        uniforms[U.loginCenter] = Float(geo.loginCenter.x * ps)
        uniforms[U.loginCenter + 1] = Float(geo.loginCenter.y * ps)
        uniforms[U.loginRadii] = Float(geo.loginRadii.width * ps)
        uniforms[U.loginRadii + 1] = Float(geo.loginRadii.height * ps)
        let palette = model.palette
        for i in 0..<5 {
            var r: CGFloat = 0.5, g: CGFloat = 0.4, b: CGFloat = 1
            palette[i % palette.count].usingColorSpace(.sRGB)?.getRed(&r, green: &g, blue: &b, alpha: nil)
            uniforms[U.palette + i * 4] = Float(r)
            uniforms[U.palette + i * 4 + 1] = Float(g)
            uniforms[U.palette + i * 4 + 2] = Float(b)
            uniforms[U.palette + i * 4 + 3] = 1
        }
        let ripples = engine.ripples.suffix(4)
        for i in 0..<4 {
            if i < ripples.count {
                let ripple = ripples[ripples.startIndex + i]
                uniforms[U.rippleAges + i] = Float((t - ripple.start) / VisualizerEngine.rippleLife)
                uniforms[U.rippleStrengths + i] = Float(ripple.strength)
            } else {
                uniforms[U.rippleAges + i] = -1
                uniforms[U.rippleStrengths + i] = 0
            }
        }
        renderer.draw(uniforms: uniforms, spectrum: engine.spectrum.map { Float($0) })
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
