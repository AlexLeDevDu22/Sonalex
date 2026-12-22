import AppKit
import CoreImage
import QuartzCore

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
//
// AppKit + Core Animation only: in a Catalyst app SwiftUI is the iPad one, without NSHostingView —
// a plug-in using it doesn't load at all.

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
        let stageView = LockStageView(model: model, layout: layout, scale: screen.backingScaleFactor)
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

        for window in [stage, controls] {
            window.alphaValue = 0
            space.adopt(window)
            window.orderFrontRegardless()
        }
        send("diag:lockScreen shown")
        self.stage = stage
        self.controls = controls
        self.stageView = stageView
        self.controlsView = controlsView
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.6
            stage.animator().alphaValue = 1
            controls.animator().alphaValue = 1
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
    static let rippleLife: TimeInterval = 1.6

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
        ripples.removeAll { t - $0.start > Self.rippleLife }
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

// MARK: - Cover images

/// The cover and what the lock screen makes of it, prepared once per song (off the main thread).
struct ArtworkSet: @unchecked Sendable {
    let cover: NSImage
    let coverImage: CGImage
    /// Small, blurred and saturated: stretched across the screen behind everything.
    let backdrop: CGImage?
    /// The rounded cover blurred inside a canvas 1.5× its size: the glow around it.
    let glow: CGImage?
    static let glowScale: CGFloat = 1.5

    private static let context = CIContext()

    init?(_ image: NSImage) {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let cover = Self.draw(source, side: 600) else { return nil }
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

        let side = 300, art: CGFloat = 200
        let rect = CGRect(x: (CGFloat(side) - art) / 2, y: (CGFloat(side) - art) / 2, width: art, height: art)
        if let canvas = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            canvas.addPath(CGPath(roundedRect: rect, cornerWidth: art * 0.07, cornerHeight: art * 0.07, transform: nil))
            canvas.clip()
            canvas.draw(Self.draw(source, side: 200) ?? source, in: rect)
            if let drawn = canvas.makeImage() {
                let ci = CIImage(cgImage: drawn)
                glow = Self.context.createCGImage(ci.applyingGaussianBlur(sigma: 20), from: ci.extent)
            } else {
                glow = nil
            }
        } else {
            glow = nil
        }

    }

    /// The image in a square of `side` pixels (filled, centered).
    private static func draw(_ image: CGImage, side: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let scale = CGFloat(side) / min(w, h)
        let size = CGSize(width: w * scale, height: h * scale)
        context.draw(image, in: CGRect(x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2,
                                       width: size.width, height: size.height))
        return context.makeImage()
    }
}

// MARK: - Cover colors

enum Palette {
    static let fallback: [NSColor] = [NSColor(srgbRed: 0.98, green: 0.24, blue: 0.42, alpha: 1),
                                      NSColor(srgbRed: 0.55, green: 0.30, blue: 0.95, alpha: 1),
                                      NSColor(srgbRed: 0.20, green: 0.55, blue: 1.0, alpha: 1)]

    /// Up to 3 vivid colors of the image (most saturated first), from a 12×12 sample.
    static func colors(of image: NSImage) -> [NSColor] {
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
        var colors = picked.map {
            NSColor(hue: $0.h, saturation: min(1, max($0.s, 0.35) * 1.15), brightness: max($0.b, 0.75), alpha: 1)
        }
        while colors.count < 3 { colors.append(fallback[colors.count]) }
        return colors
    }
}

// MARK: - Stage (everything but the controls; never takes clicks)

/// Drawn with Core Animation layers, stepped by the display link. The layer tree uses AppKit's
/// bottom-left coordinates: `flip` turns the layout's top-left rects into them.
final class LockStageView: NSView {
    private let model: MenuBarModel
    private let geo: LockLayout
    private let scale: CGFloat
    private let root = CALayer()

    private let backdrop = CALayer()
    private let backdropImage = CALayer()
    private let backdropTint = CAGradientLayer()
    private let backdropDim = CALayer()

    private let wavesGroup = CALayer()
    private var waves: [CAShapeLayer] = []

    private let glow = CALayer()
    private var ripples: [CAShapeLayer] = []
    private let coverFrame = CALayer()     // shadow + scale
    private let coverClip = CALayer()      // rounded corners
    private let coverGradient = CAGradientLayer()
    private let coverNote = CALayer()
    private let coverImage = CALayer()

    private let titleLayer = CATextLayer()
    private let artistLayer = CATextLayer()
    private let albumLayer = CATextLayer()

    private let spectrum = CALayer()
    private let spectrumFill = CAGradientLayer()
    private let spectrumMask = CALayer()
    private var bars: [CALayer] = []
    private var reflections: [CALayer] = []

    private let track = CALayer()
    private let trackFill = CAGradientLayer()
    private let elapsedLayer = CATextLayer()
    private let remainingLayer = CATextLayer()

    private var link: CADisplayLink?
    private var observer: UUID?
    private var shownArtwork: CGImage?
    private var restScale: CGFloat = 0.94
    private var lastTimes = ""
    var paused = false { didSet { link?.isPaused = paused } }

    init(model: MenuBarModel, layout: LockLayout, scale: CGFloat) {
        self.model = model
        self.geo = layout
        self.scale = scale
        super.init(frame: CGRect(origin: .zero, size: layout.size))
        // Layer-hosting: the tree is ours, AppKit doesn't touch it.
        layer = root
        wantsLayer = true
        layerUsesCoreImageFilters = true
        root.frame = bounds
        root.contentsScale = scale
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

    /// A vertical fade mask, from top-left fractions of the height (clear → opaque → clear).
    private func fadeMask(_ stops: [Double]) -> CAGradientLayer {
        let mask = CAGradientLayer()
        mask.frame = bounds
        mask.colors = [NSColor.clear, .black, .black, .clear].map(\.cgColor)
        mask.locations = stops.map { NSNumber(value: $0) }
        mask.startPoint = CGPoint(x: 0.5, y: 1)  // top
        mask.endPoint = CGPoint(x: 0.5, y: 0)
        return mask
    }

    private func build() {
        let c = geo.cover
        let r = c * 0.07

        // Backdrop: the cover blurred across the middle band, fading before the clock / password.
        backdrop.frame = bounds
        for l in [backdropImage, backdropDim] { l.frame = bounds }
        backdropTint.frame = bounds
        backdropImage.contentsGravity = .resizeAspectFill
        backdropImage.masksToBounds = true
        backdropImage.opacity = 0.75
        backdropTint.startPoint = CGPoint(x: 0, y: 0.5)
        backdropTint.endPoint = CGPoint(x: 1, y: 0.5)
        backdropDim.backgroundColor = NSColor.black.cgColor
        [backdropImage, backdropTint, backdropDim].forEach(backdrop.addSublayer)
        backdrop.mask = fadeMask([0.20, 0.34, 0.66, 0.79])
        root.addSublayer(backdrop)

        // Flowing light: three waves, each following a part of the sound.
        wavesGroup.frame = bounds
        for _ in 0..<3 {
            let wave = CAShapeLayer()
            wave.frame = bounds
            wave.fillColor = nil
            wave.lineCap = .round
            wave.lineJoin = .round
            wavesGroup.addSublayer(wave)
            waves.append(wave)
        }
        if let blur = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 6]) {
            wavesGroup.filters = [blur]
        }
        wavesGroup.mask = fadeMask([0.24, 0.38, 0.62, 0.76])
        root.addSublayer(wavesGroup)

        // The cover: glow, ripples on beats, the cover itself.
        let coverRect = flip(geo.coverRect)
        let g = ArtworkSet.glowScale
        glow.bounds = CGRect(x: 0, y: 0, width: c * g, height: c * g)
        glow.position = CGPoint(x: coverRect.midX, y: coverRect.midY)
        root.addSublayer(glow)
        for _ in 0..<8 {
            let ring = CAShapeLayer()
            ring.bounds = CGRect(x: 0, y: 0, width: c, height: c)
            ring.position = glow.position
            ring.fillColor = nil
            ring.isHidden = true
            root.addSublayer(ring)
            ripples.append(ring)
        }
        coverFrame.bounds = CGRect(x: 0, y: 0, width: c, height: c)
        coverFrame.position = glow.position
        coverFrame.shadowColor = NSColor.black.cgColor
        coverFrame.shadowOpacity = 0.45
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

        // Text
        let texts: [(CATextLayer, CATextLayerAlignmentMode)] = [(titleLayer, .left), (artistLayer, .left), (albumLayer, .left),
                                                                (elapsedLayer, .left), (remainingLayer, .right)]
        for (l, alignment) in texts {
            l.contentsScale = scale
            l.alignmentMode = alignment
            l.truncationMode = .end
            l.shadowColor = NSColor.black.cgColor
            l.shadowOpacity = 0.35
            l.shadowRadius = 8
            l.shadowOffset = CGSize(width: 0, height: -2)
            root.addSublayer(l)
        }
        titleLayer.isWrapped = true

        // Spectrum: white bars as the mask of a gradient in the cover's colors.
        spectrumFill.startPoint = CGPoint(x: 0, y: 0.5)
        spectrumFill.endPoint = CGPoint(x: 1, y: 0.5)
        spectrumFill.mask = spectrumMask
        spectrum.addSublayer(spectrumFill)
        for _ in 0..<VisualizerEngine.barCount {
            let bar = CALayer()
            bar.backgroundColor = NSColor.white.cgColor
            spectrumMask.addSublayer(bar)
            bars.append(bar)
            let reflection = CALayer()
            reflection.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
            spectrum.addSublayer(reflection)
            reflections.append(reflection)
        }
        root.addSublayer(spectrum)

        // Progress
        track.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
        track.cornerRadius = 2
        trackFill.startPoint = CGPoint(x: 0, y: 0.5)
        trackFill.endPoint = CGPoint(x: 1, y: 0.5)
        trackFill.cornerRadius = 2
        trackFill.shadowOpacity = 0.6
        trackFill.shadowRadius = 4
        trackFill.shadowOffset = .zero
        track.addSublayer(trackFill)
        root.addSublayer(track)
    }

    /// Song, cover or colors changed.
    private func reload() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let palette = model.palette
        let colors = palette.map(\.cgColor)
        backdropTint.colors = [palette[0].withAlphaComponent(0.35), NSColor.black.withAlphaComponent(0.35),
                               palette[1].withAlphaComponent(0.35)].map(\.cgColor)
        coverGradient.colors = colors
        spectrumFill.colors = colors
        trackFill.colors = [colors[0], colors[1]]
        trackFill.shadowColor = colors[0]

        let art = model.artwork
        if art?.coverImage !== shownArtwork {
            shownArtwork = art?.coverImage
            for l in [backdropImage, coverImage, glow] {
                let fade = CATransition()
                fade.duration = 0.8
                fade.type = .fade
                l.add(fade, forKey: "fade")
            }
            backdropImage.contents = art?.backdrop
            coverImage.contents = art?.coverImage
            glow.contents = art?.glow
        }
        layoutInfo()
        CATransaction.commit()
    }

    /// The info column, top to bottom: title (1–2 lines), artist, album… and from the bottom:
    /// the controls' window, the progress, the spectrum.
    private func layoutInfo() {
        let c = geo.cover
        let info = geo.infoRect
        let width = info.width

        var bottom = info.maxY - (geo.controlsHeight + 6)
        let hasProgress = model.duration > 0
        track.isHidden = !hasProgress
        elapsedLayer.isHidden = !hasProgress
        remainingLayer.isHidden = !hasProgress
        if hasProgress {
            let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            let timeHeight = ceil(timeFont.ascender - timeFont.descender) + 2
            let times = CGRect(x: info.minX, y: bottom - timeHeight, width: width, height: timeHeight)
            elapsedLayer.frame = flip(times)
            remainingLayer.frame = flip(times)
            track.frame = flip(CGRect(x: info.minX, y: times.minY - 5 - 4, width: width, height: 4))
            bottom = times.minY - 9 - 10
        }
        let spectrumHeight = min(c * 0.16, 56)
        spectrum.frame = flip(CGRect(x: info.minX, y: bottom - spectrumHeight, width: width, height: spectrumHeight))
        spectrumFill.frame = spectrum.bounds
        spectrumMask.frame = spectrum.bounds
        let textBottom = bottom - spectrumHeight - 8

        func text(_ string: String, _ font: NSFont, _ alpha: CGFloat) -> NSAttributedString {
            NSAttributedString(string: string, attributes: [.font: font,
                                                            .foregroundColor: NSColor.white.withAlphaComponent(alpha)])
        }
        func lineHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) }

        let titleFont = NSFont.systemFont(ofSize: min(c * 0.115, 44), weight: .bold)
        let artistFont = NSFont.systemFont(ofSize: min(c * 0.07, 26), weight: .semibold)
        let albumFont = NSFont.systemFont(ofSize: min(c * 0.05, 18), weight: .regular)
        let artistHeight = lineHeight(artistFont)
        let albumHeight = model.album.isEmpty ? 0 : lineHeight(albumFont) + 2
        let title = text(model.title, titleFont, 1)
        let needed = ceil(title.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        let room = textBottom - info.minY - artistHeight - 4 - albumHeight
        let lines: CGFloat = needed > lineHeight(titleFont) * 1.5 && room >= lineHeight(titleFont) * 2 ? 2 : 1
        let titleHeight = lineHeight(titleFont) * lines

        titleLayer.string = title
        titleLayer.isWrapped = lines > 1
        titleLayer.frame = flip(CGRect(x: info.minX, y: info.minY, width: width, height: titleHeight))
        artistLayer.string = text(model.artist, artistFont, 0.78)
        artistLayer.frame = flip(CGRect(x: info.minX, y: info.minY + titleHeight + 4, width: width, height: artistHeight))
        albumLayer.string = text(model.album, albumFont, 0.5)
        albumLayer.isHidden = model.album.isEmpty
        albumLayer.frame = flip(CGRect(x: info.minX, y: info.minY + titleHeight + 4 + artistHeight + 2,
                                       width: width, height: max(albumHeight - 2, 0)))
        lastTimes = ""
    }

    @objc private func tick(_ link: CADisplayLink) {
        let t = CACurrentMediaTime()
        let engine = model.engine
        engine.step(t, playing: model.isPlaying)
        let c = geo.cover
        let r = c * 0.07
        let bands = engine.bands
        let bass = CGFloat(bands[0])
        let beat = CGFloat(engine.beat)
        let palette = model.palette

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        backdropDim.opacity = Float(0.28 - beat * 0.08)

        // Waves across the screen, calm at the edges.
        let mid = geo.size.height - geo.centerY
        let w = geo.size.width
        for (k, wave) in waves.enumerated() {
            let level = bands[k] * 0.7 + bands[k + 1] * 0.3
            let amp = Double(c) * (0.10 + level * 0.42)
            let freq = 1.6 + Double(k) * 0.7
            let speed = 0.35 + Double(k) * 0.18
            let path = CGMutablePath()
            let steps = 120
            for s in 0...steps {
                let u = Double(s) / Double(steps)
                let y = Double(mid) + sin(u * freq * 2 * .pi + engine.phase * speed * 4 + Double(k) * 2.1) * sin(u * .pi) * amp
                let p = CGPoint(x: w * CGFloat(u), y: CGFloat(y))
                if s == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            wave.path = path
            wave.strokeColor = palette[k % palette.count].withAlphaComponent(0.18 + level * 0.35).cgColor
            wave.lineWidth = 2 + level * 5
        }

        // Glow breathing with the bass.
        let glowScale = 1.06 + bass * 0.10 + beat * 0.05
        glow.transform = CATransform3DMakeScale(glowScale, glowScale, 1)
        glow.opacity = Float(0.55 + bass * 0.4)

        // Ripples on beats.
        for (i, ring) in ripples.enumerated() {
            guard i < engine.ripples.count else { ring.isHidden = true; continue }
            let ripple = engine.ripples[i]
            let age = CGFloat((t - ripple.start) / VisualizerEngine.rippleLife)
            let s = 1.02 + age * 0.38
            ring.isHidden = false
            ring.path = CGPath(roundedRect: ring.bounds, cornerWidth: r * (1 + age), cornerHeight: r * (1 + age), transform: nil)
            ring.strokeColor = palette[i % palette.count]
                .withAlphaComponent((1 - age) * 0.75 * CGFloat(ripple.strength)).cgColor
            ring.lineWidth = (2.5 * (1 - age) + 0.5) / s
            ring.transform = CATransform3DMakeScale(s, s, 1)
        }

        // The cover: a little smaller when paused (eased), breathing while playing.
        restScale += ((model.isPlaying ? 1 : 0.94) - restScale) * 0.12
        let coverScale = restScale + (model.isPlaying ? bass * 0.022 + beat * 0.012 : 0)
        coverFrame.transform = CATransform3DMakeScale(coverScale, coverScale, 1)

        // Spectrum with its reflection.
        let n = bars.count
        let gap: CGFloat = 3
        let size = spectrum.bounds.size
        let barWidth = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
        let baseline = size.height * 0.22  // from the bottom
        for (j, value) in engine.bars.enumerated() {
            let x = CGFloat(j) * (barWidth + gap)
            let h = max(3, (size.height - baseline) * CGFloat(value))
            bars[j].frame = CGRect(x: x, y: baseline, width: barWidth, height: h)
            bars[j].cornerRadius = barWidth / 2
            let rh = max(0, min(h * 0.3, baseline - 2))
            reflections[j].frame = CGRect(x: x, y: baseline - 2 - rh, width: barWidth, height: rh)
            reflections[j].cornerRadius = barWidth / 2
        }
        spectrum.opacity = model.isPlaying ? 1 : 0.35

        // Progress.
        if model.duration > 0 {
            let position = model.position(at: Date())
            var fill = track.bounds
            fill.size.width = track.bounds.width * CGFloat(position / max(model.duration, 1))
            trackFill.frame = fill
            let times = MenuBarModel.format(position) + "|" + MenuBarModel.format(model.duration - position)
            if times != lastTimes {
                lastTimes = times
                let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                let attributes: [NSAttributedString.Key: Any] = [.font: font,
                                                                 .foregroundColor: NSColor.white.withAlphaComponent(0.6)]
                elapsedLayer.string = NSAttributedString(string: MenuBarModel.format(position), attributes: attributes)
                remainingLayer.string = NSAttributedString(string: "-" + MenuBarModel.format(model.duration - position),
                                                           attributes: attributes)
            }
        }
        CATransaction.commit()
    }
}

/// A symbol image drawn in one color (CALayer contents can't be tinted).
private func tinted(_ image: NSImage?, _ color: NSColor) -> CGImage? {
    guard let image else { return nil }
    let size = image.size
    let result = NSImage(size: size, flipped: false) { rect in
        image.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        return true
    }
    return result.cgImage(forProposedRect: nil, context: nil, hints: nil)
}

// MARK: - Controls (the only part that takes clicks)

/// ⏮ ⏯ ⏭ and the devices to play on, in their own small window at the bottom of the info column.
final class LockControlsView: NSView {
    private let model: MenuBarModel
    private let send: (String) -> Void
    private var transport: [ActionButton] = []
    private var playButton: ActionButton?
    private var chips: [ActionButton] = []
    private var observer: UUID?

    override var isFlipped: Bool { true }

    init(size: CGSize, model: MenuBarModel, send: @escaping (String) -> Void) {
        self.model = model
        self.send = send
        super.init(frame: CGRect(origin: .zero, size: size))
        var x: CGFloat = 10
        for (name, symbolSize, diameter, filled, command) in [
            ("backward.fill", 20.0, 46.0, false, "previous"),
            ("play.fill", 26.0, 58.0, true, "playpause"),
            ("forward.fill", 20.0, 46.0, false, "next"),
        ] as [(String, CGFloat, CGFloat, Bool, String)] {
            let b = ActionButton { [weak self] in self?.send(command) }
            b.frame = CGRect(x: x, y: (58 - diameter) / 2, width: diameter, height: diameter)
            b.image = symbol(name, size: symbolSize, weight: .bold)
            b.imagePosition = .imageOnly
            b.contentTintColor = filled ? .black : .white
            b.layer?.cornerRadius = diameter / 2
            b.layer?.backgroundColor = (filled ? NSColor.white : NSColor.white.withAlphaComponent(0.14)).cgColor
            b.layer?.borderWidth = filled ? 0 : 1
            b.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
            addSubview(b)
            transport.append(b)
            if command == "playpause" { playButton = b }
            x += diameter + 18
        }
        observer = model.observe { [weak self] in self?.reload() }
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    func stop() {
        if let observer { model.stopObserving(observer) }
        observer = nil
    }

    private func reload() {
        playButton?.image = symbol(model.isPlaying ? "pause.fill" : "play.fill", size: 26, weight: .bold)
        transport.forEach { $0.isEnabled = !model.title.isEmpty }

        chips.forEach { $0.removeFromSuperview() }
        chips = []
        guard model.devices.count > 1 else { return }
        var x: CGFloat = 10
        for device in model.devices {
            let b = ActionButton { [weak self] in self?.send(device.transferCommand) }
            let color: NSColor = device.isPlaying ? .black : .white
            b.image = symbol(device.isPlaying ? "speaker.wave.2.fill" : device.systemImage, size: 12, weight: .semibold)
            b.imagePosition = .imageLeading
            b.contentTintColor = color
            b.attributedTitle = NSAttributedString(string: " " + (device.isThisDevice ? "This Mac" : device.name), attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: color])
            b.lineBreakMode = .byTruncatingTail
            let width = min(b.intrinsicContentSize.width + 24, 180)
            guard x + width <= bounds.width - 10 else { break }
            b.frame = CGRect(x: x, y: 70, width: width, height: 28)
            b.layer?.cornerRadius = 14
            b.layer?.backgroundColor = (device.isPlaying ? NSColor.white : NSColor.white.withAlphaComponent(0.14)).cgColor
            b.layer?.borderWidth = device.isPlaying ? 0 : 1
            b.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
            addSubview(b)
            chips.append(b)
            x += width + 8
        }
    }
}
