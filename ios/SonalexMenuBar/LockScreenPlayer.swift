import AppKit
import CoreImage
import IOKit.pwr_mgt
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
    private var awake: LockScreenWindow?
    private let screenKeeper = ScreenKeeper()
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
        updateKeeper()
    }

    /// Holds the screen on while the player is on the lock screen, if the button says so.
    private func updateKeeper() {
        screenKeeper.active = stage != nil && !asleep && MacPlayerSettings.lockScreenStaysOn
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

        let stage = LockScreenWindow(frame: screen.frame, interactive: false)
        let stageView = LockStageView(model: model, screen: screen, report: send)
        stageView.paused = asleep
        stage.contentView = stageView

        // Only the controls take clicks: everything else lets the lock screen have them. Their
        // window follows the layout (lyrics arriving move the cover to the left, and so on).
        let layout = stageView.geo
        let controls = LockScreenWindow(frame: Self.windowFrame(layout.controlsRect, on: screen), interactive: true)
        let controlsView = LockControlsView(layout: layout, model: model, send: send)
        controls.contentView = controlsView
        stageView.controlsWindow = controls
        stageView.onLayout = { [weak controls, weak controlsView, weak stageView] layout in
            stageView?.awakeWindow?.setFrame(LockScreenPlayer.windowFrame(layout.awakeRect, on: screen), display: true)
            controls?.setFrame(LockScreenPlayer.windowFrame(layout.controlsRect, on: screen), display: true)
            controlsView?.apply(layout)
        }

        // Top right: keep the screen on.
        let awake = LockScreenWindow(frame: Self.windowFrame(layout.awakeRect, on: screen), interactive: true)
        awake.contentView = LockAwakeView(layout: layout) { [weak self] in
            guard let self else { return }
            MacPlayerSettings.lockScreenStaysOn.toggle()
            self.send("diag:lockScreen stays on: \(MacPlayerSettings.lockScreenStaysOn)")
            self.updateKeeper()
        }
        stageView.awakeWindow = awake

        stage.alphaValue = 0
        controls.alphaValue = 0
        awake.alphaValue = 0
        for window in [stage, controls, awake] {
            space.adopt(window)
            window.orderFrontRegardless()
        }
        send("diag:lockScreen shown")
        self.stage = stage
        self.controls = controls
        self.stageView = stageView
        self.controlsView = controlsView
        self.awake = awake
        screenKeeper.isPlaying = { [weak self] in self?.model.isPlaying ?? false }
        updateKeeper()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.8
            stage.animator().alphaValue = 1
        }
    }

    private func hide() {
        let windows = [stage, controls, awake].compactMap { $0 }
        stageView?.stop()
        controlsView?.stop()
        stage = nil
        controls = nil
        stageView = nil
        controlsView = nil
        awake = nil
        updateKeeper()
        guard !windows.isEmpty else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            windows.forEach { $0.animator().alphaValue = 0 }
        } completionHandler: {
            DispatchQueue.main.async { windows.forEach { $0.orderOut(nil) } }
        }
    }
}

/// Keeps the display on while it's active: a locked Mac turns it off after a few seconds. Lets go when
/// the music has been paused for 5 minutes. Closing the lid or the sleep key still work.
@MainActor
private final class ScreenKeeper {
    var isPlaying: () -> Bool = { false }
    var active = false {
        didSet {
            guard active != oldValue else { return }
            if active { start() } else { stop() }
        }
    }

    private var timer: Timer?
    private var assertion = IOPMAssertionID(0)
    private var activity = IOPMAssertionID(0)
    private var holding = false
    private var lastPlaying = Date()

    private func start() {
        lastPlaying = Date()
        pulse()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pulse() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        release()
    }

    private func pulse() {
        if isPlaying() { lastPlaying = Date() }
        guard Date().timeIntervalSince(lastPlaying) < 300 else { return release() }
        let name = "Sonalex lock screen player" as CFString
        if !holding {
            holding = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString,
                                                  IOPMAssertionLevel(kIOPMAssertionLevelOn), name, &assertion) == kIOReturnSuccess
        }
        // The lock screen has its own, much shorter delay: as if someone was there, again and again.
        IOPMAssertionDeclareUserActivity(name, kIOPMUserActiveLocal, &activity)
    }

    private func release() {
        if holding { IOPMAssertionRelease(assertion) }
        holding = false
        if activity != 0 { IOPMAssertionRelease(activity) }
        activity = 0
    }
}

extension LockScreenPlayer {
    /// A top-left rect of the layout as a window frame on this screen.
    static func windowFrame(_ r: CGRect, on screen: NSScreen) -> NSRect {
        NSRect(x: screen.frame.minX + r.minX, y: screen.frame.minY + screen.frame.height - r.maxY,
               width: r.width, height: r.height)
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

/// Where macOS draws the login on the lock screen, in the screen's top-left coordinates. Measured
/// on photos of the real lock screen (macOS on a 1470 × 956 MacBook Air, two photos agreeing within
/// half a point): fixed sizes, centered, at a fixed distance from the bottom of the screen. The
/// stage covers everything but these shapes.
///
/// If macOS ever moves them: `defaults write com.alexgarin.sonalex lockScreenLoginX -float 2` (to
/// the right) and `lockScreenLoginY -float 2` (up), in points.
struct LoginSpot: Equatable {
    /// The round profile picture (48 pt).
    let avatar: CGPoint
    static let avatarRadius: CGFloat = 24
    /// The password field (160 × 29, fully rounded). The user's name is there until a key is pressed.
    let field: CGRect
    /// The line under the field ("Touch ID or Enter Password"). The "?" beside the field stays covered.
    let hint: CGRect
    /// The photos put everything this much too low: set by eye on the real lock screen.
    private static let lift: CGFloat = 1

    init(size: CGSize) {
        let defaults = UserDefaults.standard
        let x = size.width / 2 + CGFloat(defaults.double(forKey: "lockScreenLoginX"))
        let bottom = size.height - Self.lift - CGFloat(defaults.double(forKey: "lockScreenLoginY"))
        avatar = CGPoint(x: x, y: bottom - 140.3)
        field = CGRect(x: x - 80, y: bottom - 90.4 - 14.5, width: 160, height: 29)
        hint = CGRect(x: x - 84, y: bottom - 60.5 - 9, width: 168, height: 18)
    }

    /// Nothing of ours goes in there.
    var top: CGFloat { avatar.y - Self.avatarRadius - 20 }
    var left: CGFloat { hint.minX }
    var right: CGFloat { field.maxX + 32 }
    /// The mouse in there opens the password field's hole.
    var zone: CGRect { CGRect(x: avatar.x - 150, y: top, width: 300, height: hint.maxY + 24 - top) }
}

/// Where everything goes, in the screen's top-left coordinates, worked out from the screen itself
/// (a 13" MacBook up to an ultrawide display: one design unit `k`, no fixed sizes) and from what
/// there is to show. The whole screen is used, around macOS's login (`LoginSpot`, bottom center):
/// - with synced lyrics: the cover on the left, as big as the login lets it be, with the title,
///   progress and controls right under it; the lyrics on the right; the clock bottom right, on the
///   same line as the controls and the login;
/// - without lyrics (or on a tall screen): the cover and all of it centered above the login.
struct LockLayout: Equatable {
    let size: CGSize
    let login: LoginSpot
    /// Cover on the left, lyrics on the right.
    let split: Bool
    /// The playlist's name under the artist.
    let playlist: Bool
    /// "Playing on …" under the artist.
    let remote: Bool
    /// The devices to play on, under the controls.
    let devices: Bool
    /// The design unit: 1 on a 14" MacBook Pro (1512 × 982 points).
    let k: CGFloat
    let coverRect: CGRect
    let lyricsRect: CGRect
    /// The clock's right edge and top (it sits bottom right).
    let clockRight: CGFloat
    let clockTop: CGFloat
    let titleSize: CGFloat
    let artistSize: CGFloat
    let playlistSize: CGFloat
    let badgeSize: CGFloat
    let timeSize: CGFloat
    let lyricSize: CGFloat
    let clockSize: CGFloat
    let dateSize: CGFloat

    /// The height a line of text of this size takes.
    static func lh(_ size: CGFloat) -> CGFloat { ceil(size * 1.22) + 2 }

    init(size: CGSize, lyrics: Bool, playlist: Bool, remote: Bool, devices: Bool) {
        self.size = size
        self.playlist = playlist
        self.remote = remote
        self.devices = devices
        let login = LoginSpot(size: size)
        self.login = login
        let w = size.width, h = size.height
        let k = min(max(min(w / 1512, h / 982), 0.8), 1.6)
        self.k = k
        let top = max(h * 0.07, 40)
        let bottom = h - top
        let side = max(w * 0.065, 56 * k)
        let contentHeight = bottom - top
        // Ultrawide: the content keeps sensible proportions, centered.
        let contentWidth = min(w - 2 * side, contentHeight * 2)
        let x0 = (w - contentWidth) / 2
        let split = lyrics && contentWidth / contentHeight > 1.2
        self.split = split
        titleSize = 30 * k
        artistSize = 22 * k
        playlistSize = 15 * k
        badgeSize = 11.5 * k
        timeSize = 12 * k
        lyricSize = min(max(contentHeight * 0.058, 28), 68)
        clockSize = 60 * k
        dateSize = 15 * k

        let lh = Self.lh
        var info = 28 * k + lh(titleSize) + 2 * k + lh(artistSize)
        if playlist { info += 6 * k + lh(playlistSize) }
        if remote { info += 6 * k + lh(badgeSize) }
        info += 24 * k + 5 * k + 9 * k + lh(timeSize) + 14 * k + 58 * k
        if devices { info += 14 * k + 30 * k }

        // Beside the login the block can go down to the bottom margin; centered, it stops above it.
        let room = (split ? bottom : login.top - 4 * k) - top
        let widest = split ? min(contentWidth * 0.42, login.left - 32 * k - x0) : contentWidth * 0.55
        let s = max(floor(min(room - info, widest)), 160)
        let blockTop = top + max(0, room - s - info) / 2
        let coverX = split ? x0 : (w - s) / 2
        coverRect = CGRect(x: coverX, y: blockTop, width: s, height: s)

        let blockBottom = split ? blockTop + s + info : bottom
        clockRight = split ? x0 + contentWidth : w - side
        clockTop = blockBottom - lh(clockSize) - lh(dateSize) + 8 * k

        let lyricsX = coverX + s + min(max(contentWidth * 0.07, 48 * k), 130 * k)
        var lyricsBottom = clockTop - 20 * k
        if lyricsX < login.right { lyricsBottom = min(lyricsBottom, login.top - 8 * k) }
        lyricsRect = CGRect(x: lyricsX, y: blockTop, width: max(0, x0 + contentWidth - lyricsX),
                            height: max(0, lyricsBottom - blockTop))
    }

    // The block under the cover, top to bottom.
    var titleY: CGFloat { coverRect.maxY + 28 * k }
    var artistY: CGFloat { titleY + Self.lh(titleSize) + 2 * k }
    var playlistY: CGFloat { artistY + Self.lh(artistSize) + 6 * k }
    private var textBottom: CGFloat { playlist ? playlistY + Self.lh(playlistSize) : artistY + Self.lh(artistSize) }
    var badgeY: CGFloat { textBottom + 6 * k }
    var progressY: CGFloat { (remote ? badgeY + Self.lh(badgeSize) : textBottom) + 24 * k }
    var timesY: CGFloat { progressY + 14 * k }
    /// The transport row (58k tall).
    var transportY: CGFloat { timesY + Self.lh(timeSize) + 14 * k }
    /// The device chips (30k tall).
    var devicesY: CGFloat { transportY + 72 * k }
    var infoBottom: CGFloat { devices ? devicesY + 30 * k : transportY + 58 * k }

    /// The "Keep Screen On" button, top right, above everything (its own clickable window).
    var awakeRect: CGRect {
        let width = 190 * k, height = 30 * k
        let top = max(size.height * 0.07, 40)
        return CGRect(x: clockRight - width, y: max(top - height - 8 * k, 6), width: width, height: height)
    }

    /// The clickable window: from the title row (the star) to the end of the block.
    var controlsRect: CGRect {
        CGRect(x: coverRect.minX - 12 * k, y: titleY - 6 * k, width: coverRect.width + 24 * k,
               height: infoBottom - titleY + 12 * k)
    }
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
    /// The cover with its edges stretched outwards, for the GPU.
    let spread: CGImage?
    /// Small, blurred and saturated: the backdrop when Metal isn't available.
    let backdrop: CGImage?

    private static let context = CIContext()

    init?(_ image: NSImage) {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let cover = Self.draw(source, side: 800) else { return nil }
        self.cover = image
        coverImage = cover
        spread = CoverSpread.image(cover)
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
    private var sharp: MTLTexture?
    /// The song before's, while its cover is still there.
    private var past: MTLTexture?
    private var pastSharp: MTLTexture?
    private var artKey: CGImage?

    /// The blurred cover the background is made of, and the cover with its edges stretched (a 1×1 grey
    /// without one: the palette is used).
    func setArtwork(_ image: CGImage?, spread: CGImage?) {
        guard image !== artKey || art == nil else { return }
        artKey = image
        past = art
        pastSharp = sharp
        art = texture(image, side: 128)
        sharp = texture(spread, side: CoverSpread.side * 2)
    }

    private func texture(_ image: CGImage?, side wanted: Int) -> MTLTexture? {
        let side = image == nil ? 1 : wanted
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: side, height: side,
                                                                  mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = layer.device?.makeTexture(descriptor: descriptor) else { return nil }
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
        return texture
    }

    func draw(uniforms: [Float], pushes: [Float]) {
        guard let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        uniforms.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        pushes.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        if art == nil { setArtwork(nil, spread: nil) }
        encoder.setFragmentTexture(art, index: 0)
        encoder.setFragmentTexture(sharp, index: 1)
        encoder.setFragmentTexture(past ?? art, index: 2)
        encoder.setFragmentTexture(pastSharp ?? sharp, index: 3)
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
    /// Each word punches in — bigger, flashing — snapped to the attacks of the voice (rap).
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
    /// An instrumental break (an empty line): three breathing dots.
    var isBreak = false
    var blur: CGFloat = -1
    // While it's the line being sung:
    var lit: [CATextLayer] = []
    var masks: [CAGradientLayer] = []
    var onsets: [Double] = []
    var ends: [Double] = []
    var current = -1
    var style = LyricStyle.pop
}

/// The backdrop (GPU, or the blurred cover if Metal isn't there) with Core Animation layers on top,
/// stepped by the display link. Layers use AppKit's bottom-left coordinates: `flip` turns the
/// layout's top-left rects into them. The mouse is read each frame (the window takes no events).
final class LockStageView: NSView {
    private let model: MenuBarModel
    private(set) var geo: LockLayout
    private let scale: CGFloat
    private let screenFrame: CGRect
    private let report: (String) -> Void
    weak var controlsWindow: NSWindow?
    weak var awakeWindow: NSWindow?
    /// The layout changed (lyrics arrived, another device plays…): the controls follow.
    var onLayout: ((LockLayout) -> Void)?
    private let root = CALayer()

    private var renderer: StageRenderer?
    private let fallback = CALayer()
    private let fallbackDim = CALayer()
    private let fallbackHoles = CAShapeLayer()
    private var uniforms = [Float](repeating: 0, count: LockStageUniform.count)
    private static let blend = (0...8).map { exp(-Double($0 * $0) / 12) }

    private let clockLayer = CATextLayer()
    private let dateLayer = CATextLayer()

    // Around the login: a ring on the profile picture's edge, the user's name while the field's
    // hole is closed, a hairline around the field while it's open.
    private let avatarRing = CAShapeLayer()
    private let fieldRing = CAShapeLayer()
    private let nameLayer = CATextLayer()

    private let coverFrame = CALayer()      // shadow, scale
    private let coverClip = CALayer()       // rounded corners
    private let coverGradient = CAGradientLayer()
    private let coverNote = CALayer()
    private let coverImage = CALayer()
    private let coverMask = CAShapeLayer()
    /// The song before's cover, under the one opening in it.
    private let oldCover = CALayer()
    private let oldMask = CAShapeLayer()

    private let titleLayer = CATextLayer()
    private let artistLayer = CATextLayer()
    private let badgeLayer = CATextLayer()
    private let playlistLayer = CATextLayer()
    private let playlistIcon = CALayer()

    private let lyricsContainer = CALayer()
    private let lyricsStack = CALayer()
    private let lyricsFade = CAGradientLayer()
    private var rows: [LyricRow] = []
    private var lyricsStackHeight: CGFloat = 0
    private var lyricsKey = ""
    private var activeLyric = Int.min

    private let track = CALayer()
    private let trackFill = CALayer()
    private let elapsedLayer = CATextLayer()
    private let remainingLayer = CATextLayer()

    private var link: CADisplayLink?
    private var observer: UUID?
    private var shownArtwork: CGImage?
    private var songId = ""
    private var noteSide: CGFloat = 0
    private var restScale: CGFloat = 0.92
    /// The cover's outline (the same as in the app).
    private let pulse = CoverPulse(bands: VisualizerEngine.barCount)
    private var coverOpening = CoverOpening()
    private var shownSong = ""
    private var drive: Double = 0.4
    private var lastTimes = ""
    private var lastClock = ""
    private var mouse = CGPoint.zero
    private var lastMouseMove: TimeInterval = 0
    private var mouseMoved = false
    private var reveal: Double = 0
    private var controlsAlpha: CGFloat = 0
    private var started: TimeInterval = 0
    /// The password field's hole stays open until then (the screen just woke up).
    private var openUntil: TimeInterval = 0
    private var reportedKey = false
    var paused = false {
        didSet {
            link?.isPaused = paused
            if oldValue && !paused { openUntil = CACurrentMediaTime() + 15 }
        }
    }

    private static let upcomingOpacity: [Float] = [0.42, 0.3, 0.2, 0.12]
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
    private static let ease = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)

    init(model: MenuBarModel, screen: NSScreen, report: @escaping (String) -> Void) {
        self.model = model
        self.geo = LockLayout(size: screen.frame.size, lyrics: !model.lyrics.isEmpty, playlist: !model.playlist.isEmpty,
                              remote: model.remoteDevice != nil, devices: model.devices.count > 1)
        self.scale = screen.backingScaleFactor
        self.screenFrame = screen.frame
        self.report = report
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
        // Layer-hosting: the tree is ours, AppKit doesn't touch it.
        layer = root
        wantsLayer = true
        layerUsesCoreImageFilters = true  // the soft blur of the lyrics that aren't sung
        root.frame = bounds
        root.contentsScale = scale
        do {
            // Soft light needs no Retina resolution (and keeps the GPU cool); the crisp parts are
            // layers on top.
            let r = try StageRenderer(size: geo.size, renderScale: min(scale, 1.0))
            renderer = r
            root.addSublayer(r.layer)
            report("diag:lockScreen visualizer metal \(Int(geo.size.width))x\(Int(geo.size.height))@\(Int(scale))")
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
            // Same holes as the shader, always open: the login shows through.
            fallbackHoles.frame = bounds
            fallbackHoles.fillRule = .evenOdd
            container.mask = fallbackHoles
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

    private func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont { .systemFont(ofSize: size, weight: weight) }

    private func rounded(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    private func textLayer(_ l: CATextLayer, shadow: Bool = true) {
        l.contentsScale = scale
        l.truncationMode = .end
        l.isWrapped = false
        if shadow {
            l.shadowColor = NSColor.black.cgColor
            l.shadowOpacity = 0.25
            l.shadowRadius = 14
            l.shadowOffset = .zero
        }
        root.addSublayer(l)
    }

    /// The color of what's on: the cover's first color, lifted.
    private var accent: NSColor { model.palette[0].blended(withFraction: 0.3, of: .white) ?? .white }

    private func build() {
        textLayer(clockLayer)
        textLayer(dateLayer)
        clockLayer.alignmentMode = .right
        dateLayer.alignmentMode = .right

        textLayer(nameLayer)
        nameLayer.alignmentMode = .center
        for ring in [avatarRing, fieldRing] {
            ring.frame = bounds
            ring.contentsScale = scale
            ring.fillColor = nil
            root.addSublayer(ring)
        }
        avatarRing.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        avatarRing.lineWidth = 3
        fieldRing.strokeColor = NSColor.white.withAlphaComponent(0.28).cgColor
        fieldRing.lineWidth = 1
        fieldRing.opacity = 0

        // The cover: flat, big, a soft deep shadow, a hairline edge. Nothing ever goes over it.
        coverFrame.shadowColor = NSColor.black.cgColor
        coverFrame.shadowOpacity = 0.55
        coverClip.cornerCurve = .continuous
        coverClip.masksToBounds = true
        coverClip.borderWidth = 1
        coverClip.borderColor = NSColor.white.withAlphaComponent(0.1).cgColor
        coverGradient.startPoint = CGPoint(x: 0, y: 1)
        coverGradient.endPoint = CGPoint(x: 1, y: 0)
        coverNote.contentsGravity = .resizeAspect
        coverImage.contentsGravity = .resizeAspectFill
        [coverGradient, coverNote, coverImage].forEach(coverClip.addSublayer)
        oldCover.contentsGravity = .resizeAspectFill
        oldCover.masksToBounds = true
        oldCover.isHidden = true
        oldCover.mask = oldMask
        coverFrame.addSublayer(oldCover)
        coverFrame.addSublayer(coverClip)
        root.addSublayer(coverFrame)

        textLayer(titleLayer)
        textLayer(artistLayer)
        textLayer(badgeLayer, shadow: false)
        textLayer(playlistLayer, shadow: false)
        playlistIcon.contentsGravity = .resizeAspect
        root.addSublayer(playlistIcon)

        // Lyrics: a stack that slides, faded at the top and bottom of its area.
        lyricsContainer.masksToBounds = true
        lyricsFade.colors = [NSColor.clear, .black, .black, .clear].map(\.cgColor)
        lyricsFade.locations = [0, 0.12, 0.82, 1]
        lyricsFade.startPoint = CGPoint(x: 0.5, y: 1)
        lyricsFade.endPoint = CGPoint(x: 0.5, y: 0)
        lyricsContainer.mask = lyricsFade
        lyricsContainer.addSublayer(lyricsStack)
        root.addSublayer(lyricsContainer)

        track.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
        trackFill.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
        track.addSublayer(trackFill)
        root.addSublayer(track)
        textLayer(elapsedLayer, shadow: false)
        textLayer(remainingLayer, shadow: false)
        remainingLayer.alignmentMode = .right
    }

    // MARK: Content

    /// Song, cover, colors, lyrics or devices changed.
    private func reload() {
        if model.id != songId {
            songId = model.id
            model.engine.newSong(at: CACurrentMediaTime())
        }
        let next = LockLayout(size: geo.size, lyrics: !model.lyrics.isEmpty, playlist: !model.playlist.isEmpty,
                              remote: model.remoteDevice != nil, devices: model.devices.count > 1)
        let moved = next != geo
        geo = next

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        coverGradient.colors = model.palette.prefix(3).map(\.cgColor)
        let art = model.artwork
        if art?.coverImage !== shownArtwork {
            // Another song: its cover opens in the middle of the old one. The same song with another
            // picture (an online song just saved): nothing to show.
            let song = model.title + "\n" + model.artist
            if shownArtwork != nil, art != nil, song != shownSong {
                if coverOpening.done || coverOpening.eased > 0.5 { oldCover.contents = shownArtwork }
                coverOpening.start()
            } else {
                coverOpening.finish()
            }
            shownSong = song
            shownArtwork = art?.coverImage
            let fade = CATransition()
            fade.duration = 0.9
            fade.type = .fade
            fallback.add(fade, forKey: "fade")
            coverImage.contents = art?.coverImage
            fallback.contents = art?.backdrop
            renderer?.setArtwork(art?.backdrop, spread: art?.spread)
        }
        CATransaction.commit()

        applyLayout(animated: moved && started > 0)
        if moved { onLayout?(geo) }
        if geo.split {
            buildLyrics()
        } else if !rows.isEmpty {
            clearLyrics()
        }
    }

    /// Puts every layer where the layout says (gliding there when the layout changes on screen).
    private func applyLayout(animated: Bool) {
        let g = geo
        let k = g.k
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.7)
        CATransaction.setAnimationTimingFunction(Self.ease)

        let side = g.coverRect.width
        let radius = side * 0.03
        let cover = flip(g.coverRect)
        coverFrame.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        coverFrame.position = CGPoint(x: cover.midX, y: cover.midY)
        coverFrame.shadowRadius = side * 0.07
        coverFrame.shadowOffset = CGSize(width: 0, height: -side * 0.045)
        coverFrame.shadowPath = CGPath(roundedRect: coverFrame.bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        coverClip.frame = coverFrame.bounds
        coverClip.cornerRadius = radius
        coverGradient.frame = coverClip.bounds
        let note = side * 0.3
        coverNote.frame = CGRect(x: (side - note) / 2, y: (side - note) / 2, width: note, height: note)
        if note != noteSide {
            noteSide = note
            coverNote.contents = tinted(symbol("music.note", size: note, weight: .medium), .white.withAlphaComponent(0.8))
        }
        coverImage.frame = coverClip.bounds
        oldCover.frame = coverFrame.bounds
        coverMask.frame = coverFrame.bounds
        oldMask.frame = coverFrame.bounds

        // Title, artist, "Playing on …": under the cover, left with lyrics, centered without. The
        // star sits at the end of the title row (in the controls' window).
        let star = 34 * k
        let align: CATextLayerAlignmentMode = g.split ? .left : .center
        let textX = g.split ? g.coverRect.minX : g.coverRect.minX + star
        let textWidth = max(0, side - (g.split ? star : 2 * star))
        for l in [titleLayer, artistLayer, badgeLayer] { l.alignmentMode = align }
        titleLayer.string = text(model.title, font(g.titleSize, .bold))
        titleLayer.frame = flip(CGRect(x: textX, y: g.titleY, width: textWidth, height: LockLayout.lh(g.titleSize)))
        artistLayer.string = text(model.artist, font(g.artistSize, .medium), NSColor.white.withAlphaComponent(0.62))
        artistLayer.frame = flip(CGRect(x: textX, y: g.artistY, width: textWidth, height: LockLayout.lh(g.artistSize)))
        // The playlist: its icon and its name, together (centered together without lyrics).
        playlistLayer.isHidden = !g.playlist
        playlistIcon.isHidden = !g.playlist
        if g.playlist {
            let color = NSColor.white.withAlphaComponent(0.55)
            let name = text(model.playlist, font(g.playlistSize, .medium), color)
            let icon = g.playlistSize * 1.1
            let gap = 6 * k
            let height = LockLayout.lh(g.playlistSize)
            let width = min(ceil(name.size().width) + 2, max(0, textWidth - icon - gap))
            let x = g.split ? textX : textX + (textWidth - icon - gap - width) / 2
            playlistIcon.contentsScale = scale
            playlistIcon.contents = tinted(symbol("music.note.list", size: g.playlistSize, weight: .medium), color)
            playlistIcon.frame = flip(CGRect(x: x, y: g.playlistY + (height - icon) / 2, width: icon, height: icon))
            playlistLayer.alignmentMode = .left
            playlistLayer.string = name
            playlistLayer.frame = flip(CGRect(x: x + icon + gap, y: g.playlistY, width: width, height: height))
        }
        if let remote = model.remoteDevice {
            badgeLayer.isHidden = false
            badgeLayer.string = text("PLAYING ON \(remote.name.uppercased())", font(g.badgeSize, .heavy), accent, kern: 1.2 * k)
            badgeLayer.frame = flip(CGRect(x: textX, y: g.badgeY, width: textWidth, height: LockLayout.lh(g.badgeSize)))
        } else {
            badgeLayer.isHidden = true
        }

        let hasProgress = model.duration > 0
        track.isHidden = !hasProgress
        elapsedLayer.isHidden = !hasProgress
        remainingLayer.isHidden = !hasProgress
        track.frame = flip(CGRect(x: g.coverRect.minX, y: g.progressY, width: side, height: 5 * k))
        track.cornerRadius = 2.5 * k
        trackFill.cornerRadius = 2.5 * k
        elapsedLayer.frame = flip(CGRect(x: g.coverRect.minX, y: g.timesY, width: side, height: LockLayout.lh(g.timeSize)))
        remainingLayer.frame = elapsedLayer.frame
        lastTimes = ""
        lastClock = ""

        lyricsContainer.isHidden = !g.split
        lyricsContainer.frame = flip(g.lyricsRect)
        lyricsFade.frame = lyricsContainer.bounds

        // The login: the ring straddles the picture's edge (it hides the hole's), the name sits
        // where macOS writes it.
        let login = g.login
        let r = LoginSpot.avatarRadius + 0.5
        let avatar = flip(CGRect(x: login.avatar.x - r, y: login.avatar.y - r, width: 2 * r, height: 2 * r))
        avatarRing.path = CGPath(ellipseIn: avatar, transform: nil)
        let field = flip(login.field)
        let edge = field.insetBy(dx: -0.8, dy: -0.8)
        fieldRing.path = CGPath(roundedRect: edge, cornerWidth: edge.height / 2, cornerHeight: edge.height / 2, transform: nil)
        nameLayer.string = text(NSFullUserName(), font(15, .semibold), NSColor.white.withAlphaComponent(0.92))
        let nameHeight = LockLayout.lh(15)
        nameLayer.frame = flip(CGRect(x: login.avatar.x - 150, y: login.field.midY - 1 - nameHeight / 2,
                                      width: 300, height: nameHeight))
        if renderer == nil {
            let holes = CGMutablePath()
            holes.addRect(bounds)
            holes.addEllipse(in: avatar.insetBy(dx: 1, dy: 1))
            holes.addRoundedRect(in: field, cornerWidth: field.height / 2, cornerHeight: field.height / 2)
            fallbackHoles.path = holes
        }
        CATransaction.commit()
    }

    // MARK: Lyrics

    private var lyricFont: NSFont { font(geo.lyricSize, .bold) }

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

    private func clearLyrics() {
        rows.forEach { $0.container.removeFromSuperlayer() }
        rows = []
        lyricsKey = ""
        activeLyric = Int.min
    }

    /// The narrowest width that doesn't take more lines than the full one: a long line breaks into
    /// even halves, never with a word left alone at the end.
    private static func balancedWidth(_ widths: [CGFloat], space: CGFloat, width: CGFloat) -> CGFloat {
        func lines(_ limit: CGFloat) -> Int {
            var count = 1
            var x: CGFloat = 0
            for w in widths {
                if x > 0 && x + w > limit {
                    count += 1
                    x = 0
                }
                x += w + space
            }
            return count
        }
        let count = lines(width)
        guard count > 1 else { return width }
        var low = widths.max() ?? width
        var high = width
        guard low < high else { return width }
        while high - low > 2 {
            let middle = (low + high) / 2
            if lines(middle) <= count { high = middle } else { low = middle }
        }
        return high
    }

    private func buildLyrics() {
        let region = geo.lyricsRect
        let key = "\(model.id)|\(model.lyrics.count)|\(Int(region.width))|\(Int(region.height))|\(Int(geo.lyricSize))"
        guard key != lyricsKey else { return }
        clearLyrics()
        lyricsKey = key
        let width = region.width
        let font = lyricFont
        // Tight lines like Apple Music; each word's layer is tall enough for its descenders.
        let pitch = ceil(geo.lyricSize * 1.18)
        let wordHeight = ceil(font.ascender - font.descender) + 4
        let lineGap = geo.lyricSize * 0.5
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        var top: CGFloat = 0
        for line in model.lyrics {
            let row = LyricRow()
            var words = line.text.split(separator: " ").map(String.init)
            if words.isEmpty || words == ["♪"] {
                row.isBreak = true
                words = ["•  •  •"]
            }
            // Our own wrapping: word frames, top-left within the line.
            let strings = words.map { text($0, font) }
            let widths = strings.map { ceil($0.size().width) + 2 }
            let limit = Self.balancedWidth(widths, space: space, width: width)
            var frames: [CGRect] = []
            var x: CGFloat = 0
            var lineIndex: CGFloat = 0
            for (n, word) in words.enumerated() {
                let string = strings[n]
                let w = widths[n]
                if x > 0 && x + w > limit {
                    lineIndex += 1
                    x = 0
                }
                frames.append(CGRect(x: x, y: lineIndex * pitch, width: min(w, width), height: wordHeight))
                row.texts.append(string)
                row.weights.append(Self.syllables(word))
                x += w + space
            }
            row.height = lineIndex * pitch + wordHeight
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
            top += row.height + lineGap
        }
        lyricsStackHeight = max(top - lineGap, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lyricsStack.frame = CGRect(x: 0, y: 0, width: width, height: lyricsStackHeight)
        for row in rows {
            row.container.frame = CGRect(x: 0, y: lyricsStackHeight - row.top - row.height, width: width, height: row.height)
        }
        CATransaction.commit()
        place(active: -1, animated: false)
    }

    /// The style for the coming line: the genre's mood, else what the sound says.
    private func currentStyle() -> LyricStyle {
        LyricStyle(model.genreMood ?? model.engine.measuredMood(at: CACurrentMediaTime()) ?? .pop)
    }

    /// Slides the stack so the line being sung sits under the top third, dims (and softly blurs)
    /// the others more the farther they are, and prepares the new line's words.
    private func place(active: Int, animated: Bool) {
        guard !rows.isEmpty else { return }
        if activeLyric >= 0, activeLyric < rows.count, activeLyric != active { deactivate(rows[activeLyric]) }
        activeLyric = active
        let region = geo.lyricsRect
        let anchor = min(max(active, 0), rows.count - 1)
        let stackTop = region.height * 0.30 - rows[anchor].top
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.75)
        CATransaction.setAnimationTimingFunction(Self.ease)
        lyricsStack.position = CGPoint(x: region.width / 2, y: region.height - stackTop - lyricsStackHeight / 2)
        for (i, row) in rows.enumerated() {
            let d = active < 0 ? i + 1 : i - active
            let opacity: Float
            if d == 0 {
                opacity = 1
            } else if d > 0 {
                opacity = d > 6 ? 0 : Self.upcomingOpacity[min(d - 1, 3)]
            } else {
                opacity = d < -3 ? 0 : 0.2
            }
            row.container.opacity = opacity
            // Out of focus with distance, like Apple Music (only the few that show).
            let blur: CGFloat = d == 0 || opacity == 0 ? 0 : min(CGFloat(abs(d)), 3) * 1.1 * geo.k
            if blur != row.blur {
                row.blur = blur
                if blur > 0, let filter = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: blur]) {
                    row.container.filters = [filter]
                } else {
                    row.container.filters = nil
                }
            }
        }
        CATransaction.commit()
        if active >= 0 { activate(active) }
    }

    private func activate(_ index: Int) {
        let lyrics = model.lyrics
        guard index < rows.count, index < lyrics.count else { return }
        let row = rows[index]
        row.style = currentStyle()
        if row.isBreak {
            // An instrumental break: the dots breathe until the voice comes back.
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 0.3
            breathe.toValue = 1
            breathe.duration = 1.1
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            row.words.first?.add(breathe, forKey: "breathe")
            return
        }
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
        for (i, word) in row.words.enumerated() {
            word.opacity = 0.36
            let lit = CATextLayer()
            lit.contentsScale = scale
            lit.string = row.texts[i]
            lit.frame = word.frame
            lit.shadowColor = NSColor.white.cgColor
            lit.shadowOffset = .zero
            lit.shadowRadius = 8 * geo.k
            lit.shadowOpacity = 0.32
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
        row.words.first?.removeAnimation(forKey: "breathe")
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
        appear.duration = row.style == .punch ? 0.04 : 0.14
        lit.add(appear, forKey: "appear")
        let unit = geo.k
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        let lift = CAKeyframeAnimation(keyPath: "transform.translation.y")
        let flash = CAKeyframeAnimation(keyPath: "shadowRadius")
        let glow = CAKeyframeAnimation(keyPath: "shadowOpacity")
        if row.style == .punch {
            // The word lands hard: big, a flash of light, a small bounce back.
            pop.values = [1.0, 1.28, 0.97, 1.02, 1.0]
            pop.keyTimes = [0, 0.12, 0.42, 0.72, 1]
            pop.duration = 0.42
            lift.values = [0, 5 * unit, -1, 0]
            lift.keyTimes = [0, 0.15, 0.5, 1]
            lift.duration = 0.38
            flash.values = [26 * unit, 8 * unit]
            flash.duration = 0.5
            glow.values = [0.95, 0.32]
            glow.duration = 0.5
        } else {
            pop.values = [1.0, 1.08, 1.0]
            pop.keyTimes = [0, 0.35, 1]
            pop.duration = 0.3
            lift.values = [0, 2.5 * unit, 0]
            lift.keyTimes = [0, 0.35, 1]
            lift.duration = 0.3
            flash.values = [16 * unit, 8 * unit]
            flash.duration = 0.4
            glow.values = [0.6, 0.32]
            glow.duration = 0.4
        }
        pop.timingFunction = CAMediaTimingFunction(name: .easeOut)
        lit.add(pop, forKey: "pop")
        lit.add(lift, forKey: "lift")
        lit.add(flash, forKey: "flash")
        lit.add(glow, forKey: "glow")
    }

    /// The line being sung, this frame.
    private func singing(_ row: LyricRow, at position: Double, onset: Bool) {
        guard !row.isBreak, !row.onsets.isEmpty else { return }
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

    // MARK: Frame

    @objc private func tick(_ link: CADisplayLink) {
        let t = CACurrentMediaTime()
        if started == 0 { started = t; lastMouseMove = t }
        let g = geo
        let engine = model.engine
        engine.step(t, playing: model.isPlaying)
        let dt = 1.0 / 60
        let now = Date()
        let position = model.position(at: now)
        drive += (engine.drive(for: model.genreMood, at: t) - drive) * (1 - exp(-dt / 2))

        // The mouse (read, not received: the stage takes no events) and the keyboard. The password
        // field's hole opens as soon as a key is pressed or the mouse comes near it, and for a
        // while after the screen wakes up; the rest of the time the name is there.
        let m = NSEvent.mouseLocation
        let point = CGPoint(x: m.x - screenFrame.minX, y: screenFrame.maxY - m.y)
        if t == started { mouse = point }  // where it was when locking isn't a move
        if hypot(point.x - mouse.x, point.y - mouse.y) > 0.5 { lastMouseMove = t; mouseMoved = true }
        mouse = point
        let sinceKey = min(CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown),
                           CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .flagsChanged))
        // Not the shortcut that locked the Mac.
        let typed = sinceKey < 45 && sinceKey < t - started - 1
        if typed, !reportedKey {
            reportedKey = true
            report("diag:lockScreen key opens the login")
        }
        let near = mouseMoved && t - lastMouseMove < 20 && g.login.zone.contains(point)
        let opening = typed || near || t < openUntil
        reveal += ((opening ? 1 : 0) - reveal) * (1 - exp(-dt * (opening ? 14 : 3)))

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        nameLayer.opacity = Float(max(0, 1 - reveal * 1.6))
        fieldRing.opacity = Float(reveal)

        // The clock, bottom right: the date small above the time.
        let clock = Self.clockFormatter.string(from: now)
        if clock != lastClock {
            lastClock = clock
            let width = g.size.width * 0.4
            dateLayer.string = text(Self.dateFormatter.string(from: now), font(g.dateSize, .semibold),
                                    NSColor.white.withAlphaComponent(0.72))
            dateLayer.frame = flip(CGRect(x: g.clockRight - width, y: g.clockTop, width: width, height: LockLayout.lh(g.dateSize)))
            clockLayer.string = text(clock, rounded(g.clockSize, .semibold), NSColor.white.withAlphaComponent(0.94))
            clockLayer.frame = flip(CGRect(x: g.clockRight - width + 2, y: g.clockTop + LockLayout.lh(g.dateSize) - 2 * g.k,
                                           width: width, height: LockLayout.lh(g.clockSize)))
        }

        // The cover: a little smaller when paused (like Apple Music). Playing, the picture stays
        // still and its edges burst out of the frame (the shader's part).
        restScale += ((model.isPlaying ? 1 : 0.92) - restScale) * 0.07
        let coverScale = restScale
        if renderer != nil {
            // No shadow, no hairline while playing: it would cut the cover from its own edges.
            let paused = min(max((1 - restScale) / 0.08, 0), 1)
            coverFrame.shadowOpacity = Float(0.55 * paused)
            coverClip.borderWidth = paused
        }
        coverFrame.transform = CATransform3DMakeScale(coverScale, coverScale, 1)
        shapeCover(t, engine)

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
            fill.size.width = track.bounds.width * CGFloat(min(max(position / max(model.duration, 1), 0), 1))
            trackFill.frame = fill
            let times = MenuBarModel.format(position) + "|" + MenuBarModel.format(model.duration - position)
            if times != lastTimes {
                lastTimes = times
                let f = NSFont.monospacedDigitSystemFont(ofSize: g.timeSize, weight: .semibold)
                let color = NSColor.white.withAlphaComponent(0.55)
                elapsedLayer.string = text(MenuBarModel.format(position), f, color)
                remainingLayer.string = text("-" + MenuBarModel.format(model.duration - position), f, color)
            }
        }
        CATransaction.commit()

        // The controls: bright while the mouse moves (and while paused), quiet otherwise — never
        // gone, so the picture stays whole.
        let wantControls: CGFloat = (t - lastMouseMove < 4.5 || !model.isPlaying) ? 1 : 0.5
        var alpha = controlsAlpha + (wantControls - controlsAlpha) * 0.1
        if abs(alpha - wantControls) < 0.01 { alpha = wantControls }
        if alpha != controlsAlpha {
            controlsAlpha = alpha
            controlsWindow?.alphaValue = alpha
            awakeWindow?.alphaValue = alpha
        }

        render(t: t, engine: engine, coverScale: coverScale)
    }

    /// The cover cropped by its living outline; what goes past the picture is the shader's part.
    private func shapeCover(_ t: TimeInterval, _ engine: VisualizerEngine) {
        let dt = pulse.step(t, heard: engine.spectrum, playing: model.isPlaying)
        coverOpening.step(dt, mix: nil)
        oldCover.isHidden = coverOpening.done
        if pulse.resting, coverOpening.done {
            if coverClip.mask != nil { coverClip.mask = nil }
            return
        }
        if coverClip.mask == nil { coverClip.mask = coverMask }
        let side = Double(coverFrame.bounds.width)
        let center = CGPoint(x: side / 2, y: side / 2)
        let room = coverRoom(side)
        coverMask.path = pulse.outline(0, center: center, side: side, room: room, scale: coverOpening.scale,
                                       waves: coverOpening.waves, flipped: true)
        if !coverOpening.done {
            oldMask.path = pulse.outline(0, center: center, side: side, room: room, scale: coverOpening.oldScale,
                                         waves: coverOpening.oldWaves, flipped: true)
        }
    }

    /// Less towards the title and the lyrics. Same numbers as in the shader.
    private func coverRoom(_ side: Double) -> CoverPulse.Room {
        var room = CoverPulse.Room(left: 0.48, right: 0.48, up: 0.34, down: 30 / max(side, 1))
        if geo.split { room.right = min(0.48, Double(geo.lyricsRect.minX - geo.coverRect.maxX) * 0.85 / max(side, 1)) }
        return room
    }

    private func render(t: TimeInterval, engine: VisualizerEngine, coverScale: CGFloat) {
        guard let renderer else {
            fallbackDim.opacity = Float(1 - engine.beat * 0.1 * drive)
            return
        }
        let g = geo
        let ps = renderer.renderScale
        let size = renderer.drawableSize
        let U = LockStageUniform.self
        uniforms[U.resolution] = Float(size.width)
        uniforms[U.resolution + 1] = Float(size.height)
        uniforms[U.time] = Float(t.truncatingRemainder(dividingBy: 3600))
        uniforms[U.energy] = Float(engine.energy)
        for i in 0..<4 { uniforms[U.bands + i] = Float(engine.bands[i]) }
        // Contrast (what's steady stays low, what hits jumps out), up at once, down a little slower.
        // Each bar is blended with its neighbours: the waves are swells, without teeth.
        let bars = engine.spectrum.count
        for i in 0..<bars where U.spectrum + i < uniforms.count {
            var sum = 0.0
            var weights = 0.0
            for d in -8...8 {
                let w = Self.blend[abs(d)]
                sum += engine.spectrum[min(abs(i + d), bars - 1)] * w
                weights += w
            }
            let v = Float(min(1, 1.2 * pow(max(sum / weights, 0), 1.4)))
            let old = uniforms[U.spectrum + i]
            uniforms[U.spectrum + i] = old + (v - old) * (v > old ? 0.32 : 0.09)
        }
        uniforms[U.beat] = Float(engine.beat)
        uniforms[U.burst] = Float(pulse.burst)
        uniforms[U.open] = Float(pulse.open)
        uniforms[U.arrived] = Float(coverOpening.eased)
        uniforms[U.opening] = Float(coverOpening.scale)
        uniforms[U.opening + 1] = Float(coverOpening.waves)
        uniforms[U.before] = Float(coverOpening.oldScale)
        uniforms[U.before + 1] = Float(coverOpening.oldWaves)
        for r in 0..<CoverPulse.rings { uniforms[U.squareness + r] = Float(pulse.squareness[r]) }
        // Ten turns of the 1.3 × phase it's used in: no jump.
        uniforms[U.pulsePhase] = Float(pulse.phase.truncatingRemainder(dividingBy: 20 * Double.pi))
        uniforms[U.playing] = Float(min(max((restScale - 0.92) / 0.08, 0), 1))
        uniforms[U.mouse] = Float(mouse.x * ps)
        uniforms[U.mouse + 1] = Float(mouse.y * ps)
        uniforms[U.mouseActive] = 0
        uniforms[U.pointScale] = Float(ps)
        let side = g.coverRect.width * coverScale
        let center = CGPoint(x: g.coverRect.midX, y: g.coverRect.midY)
        uniforms[U.cover] = Float((center.x - side / 2) * ps)
        uniforms[U.cover + 1] = Float((center.y - side / 2) * ps)
        uniforms[U.cover + 2] = Float(side * ps)
        uniforms[U.cover + 3] = Float(side * ps)
        uniforms[U.coverRadius] = Float(side * 0.03 * ps)
        uniforms[U.reveal] = Float(reveal)
        uniforms[U.phase] = Float(engine.phase.truncatingRemainder(dividingBy: 10_000))
        uniforms[U.drive] = Float(drive)
        uniforms[U.hasCover] = model.artwork?.backdrop == nil ? 0 : 1
        // The holes: a hair inside the picture (under its ring), a hair around the field.
        let login = g.login
        let holes: [(Int, [CGFloat])] = [
            (U.avatar, [login.avatar.x, login.avatar.y, LoginSpot.avatarRadius - 0.6]),
            (U.field, [login.field.midX, login.field.midY, login.field.width / 2 + 0.2, login.field.height / 2 + 0.1]),
            (U.hint, [login.hint.midX, login.hint.midY, login.hint.width / 2, login.hint.height / 2]),
        ]
        for (index, values) in holes {
            for (i, value) in values.enumerated() { uniforms[index + i] = Float(value * ps) }
        }
        uniforms[U.lyricsX] = g.split ? Float(g.lyricsRect.minX * ps) : 0
        let palette = model.palette
        for i in 0..<5 {
            var r: CGFloat = 0.5, gr: CGFloat = 0.4, b: CGFloat = 1
            palette[i % palette.count].usingColorSpace(.sRGB)?.getRed(&r, green: &gr, blue: &b, alpha: nil)
            uniforms[U.palette + i * 4] = Float(r)
            uniforms[U.palette + i * 4 + 1] = Float(gr)
            uniforms[U.palette + i * 4 + 2] = Float(b)
            uniforms[U.palette + i * 4 + 3] = 1
        }
        renderer.draw(uniforms: uniforms, pushes: pulse.pushes.flatMap { $0.map(Float.init) })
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

/// "Keep Screen On", top right: white once it's on. Remembered from one lock to the next.
private final class LockAwakeView: NSView {
    private let geo: LockLayout
    private let toggle: () -> Void
    private var button: ActionButton?

    override var isFlipped: Bool { true }

    init(layout: LockLayout, toggle: @escaping () -> Void) {
        geo = layout
        self.toggle = toggle
        super.init(frame: CGRect(origin: .zero, size: layout.awakeRect.size))
        let b = ActionButton { [weak self] in
            self?.toggle()
            self?.reload()
        }
        b.imagePosition = .imageOnly
        b.imageScaling = .scaleNone
        addSubview(b)
        button = b
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func reload() {
        guard let b = button else { return }
        let k = geo.k
        let on = MacPlayerSettings.lockScreenStaysOn
        let color: NSColor = on ? .black : NSColor.white.withAlphaComponent(0.88)
        let title = on ? "Screen Stays On" : "Keep Screen On"
        // Icon and text as one centered picture: NSButton puts its icon against the edge, where the
        // pill's round end cuts it.
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12 * k, weight: .semibold), .foregroundColor: color])
        let icon = symbol(on ? "sun.max.fill" : "sun.max", size: 12 * k, weight: .semibold)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12 * k, weight: .semibold)
                .applying(.init(paletteColors: [color])))
        let iconSize = icon?.size ?? .zero
        let textSize = text.size()
        let gap = 6 * k
        let content = NSSize(width: ceil(iconSize.width + gap + textSize.width),
                             height: ceil(max(iconSize.height, textSize.height)))
        b.image = NSImage(size: content, flipped: false) { rect in
            icon?.draw(in: NSRect(x: 0, y: (rect.height - iconSize.height) / 2, width: iconSize.width, height: iconSize.height))
            text.draw(at: NSPoint(x: iconSize.width + gap, y: (rect.height - textSize.height) / 2))
            return true
        }
        b.setAccessibilityLabel(title)
        b.layer?.cornerRadius = 15 * k
        b.layer?.backgroundColor = NSColor.white.withAlphaComponent(on ? 0.95 : 0.13).cgColor
        let width = min(content.width + 28 * k, bounds.width)
        b.frame = CGRect(x: bounds.width - width, y: 0, width: width, height: 30 * k)
    }
}

/// The star at the end of the title row, shuffle · ⏮ ⏯ ⏭ · repeat spread across the cover's width
/// (plain glyphs, no circles), and the devices to play on — in their own small window over the
/// block under the cover. Placed from the same layout as the stage.
final class LockControlsView: NSView {
    private let model: MenuBarModel
    private let send: (String) -> Void
    private var geo: LockLayout
    private var buttons: [String: ActionButton] = [:]
    private var chips: [ActionButton] = []
    private var chipsKey = ""
    private var observer: UUID?
    private var reportedClick = false

    override var isFlipped: Bool { true }

    init(layout: LockLayout, model: MenuBarModel, send: @escaping (String) -> Void) {
        self.model = model
        self.send = send
        self.geo = layout
        super.init(frame: CGRect(origin: .zero, size: layout.controlsRect.size))
        for command in ["favorite", "shuffle", "previous", "playpause", "next", "repeat"] {
            let b = ActionButton { [weak self] in self?.click(command) }
            b.imagePosition = .imageOnly
            b.imageScaling = .scaleNone
            addSubview(b)
            buttons[command] = b
        }
        apply(layout)
        observer = model.observe { [weak self] in self?.reload() }
    }

    required init?(coder: NSCoder) { fatalError() }

    func stop() {
        if let observer { model.stopObserving(observer) }
        observer = nil
    }

    /// Places everything for this layout (the window itself is moved by the controller).
    func apply(_ layout: LockLayout) {
        geo = layout
        setFrameSize(layout.controlsRect.size)
        let k = layout.k
        let origin = layout.controlsRect.origin
        let cover = layout.coverRect
        let row = layout.transportY + 29 * k
        func place(_ name: String, x: CGFloat, y: CGFloat, side: CGFloat) {
            buttons[name]?.frame = CGRect(x: x - origin.x - side / 2, y: y - origin.y - side / 2, width: side, height: side)
        }
        place("playpause", x: cover.midX, y: row, side: 60 * k)
        place("previous", x: cover.midX - cover.width * 0.22, y: row, side: 50 * k)
        place("next", x: cover.midX + cover.width * 0.22, y: row, side: 50 * k)
        place("shuffle", x: cover.minX + 10 * k, y: row, side: 38 * k)
        place("repeat", x: cover.maxX - 10 * k, y: row, side: 38 * k)
        place("favorite", x: cover.maxX - 11 * k, y: layout.titleY + LockLayout.lh(layout.titleSize) / 2, side: 36 * k)
        chipsKey = ""
        reload()
    }

    private func click(_ command: String) {
        if !reportedClick {
            reportedClick = true
            send("diag:lockScreen click works")
        }
        send(command)
    }

    private func style(_ name: String, _ symbolName: String, size: CGFloat, color: NSColor) {
        guard let b = buttons[name] else { return }
        b.image = symbol(symbolName, size: size, weight: .semibold)
        b.contentTintColor = color
        b.isEnabled = !model.title.isEmpty
    }

    private func reload() {
        let k = geo.k
        let accent = model.palette[0].blended(withFraction: 0.3, of: .white) ?? .white
        let bright = NSColor.white.withAlphaComponent(0.95)
        let dim = NSColor.white.withAlphaComponent(0.5)
        style("shuffle", "shuffle", size: 16 * k, color: model.shuffle ? accent : dim)
        style("previous", "backward.fill", size: 24 * k, color: bright)
        style("playpause", model.isPlaying ? "pause.fill" : "play.fill", size: 32 * k, color: bright)
        style("next", "forward.fill", size: 24 * k, color: bright)
        style("repeat", model.repeatMode == "one" ? "repeat.1" : "repeat", size: 16 * k,
              color: model.repeatMode != "off" ? accent : dim)
        style("favorite", model.isFavorite ? "star.fill" : "star", size: 19 * k,
              color: model.isFavorite ? accent : NSColor.white.withAlphaComponent(0.7))

        let key = model.devices.map { "\($0.id)|\($0.name)|\($0.isPlaying)" }.joined(separator: ",")
            + "|\(geo.split)|\(Int(geo.coverRect.width))"
        guard key != chipsKey else { return }
        chipsKey = key
        chips.forEach { $0.removeFromSuperview() }
        chips = []
        guard geo.devices, model.devices.count > 1 else { return }
        let font = NSFont.systemFont(ofSize: 12 * k, weight: .semibold)
        let gap = 8 * k
        var fitted: [(ActionButton, CGFloat)] = []
        var total: CGFloat = 0
        for device in model.devices {
            let b = ActionButton { [weak self] in self?.click(device.transferCommand) }
            let color: NSColor = device.isPlaying ? .black : NSColor.white.withAlphaComponent(0.88)
            b.image = symbol(device.isPlaying ? "speaker.wave.2.fill" : device.systemImage, size: 11 * k, weight: .semibold)
            b.imagePosition = .imageLeading
            b.contentTintColor = color
            b.attributedTitle = NSAttributedString(string: " " + device.displayName,
                                                   attributes: [.font: font, .foregroundColor: color])
            b.lineBreakMode = .byTruncatingTail
            b.layer?.cornerRadius = 15 * k
            b.layer?.backgroundColor = (device.isPlaying ? NSColor.white.withAlphaComponent(0.95)
                                                         : NSColor.white.withAlphaComponent(0.13)).cgColor
            let width = min(b.intrinsicContentSize.width + 24 * k, 200 * k)
            let next = total + (fitted.isEmpty ? 0 : gap) + width
            guard next <= geo.coverRect.width else { break }
            total = next
            fitted.append((b, width))
        }
        let origin = geo.controlsRect.origin
        var x = (geo.split ? geo.coverRect.minX : geo.coverRect.midX - total / 2) - origin.x
        let y = geo.devicesY - origin.y
        for (b, width) in fitted {
            b.frame = CGRect(x: x, y: y, width: width, height: 30 * k)
            addSubview(b)
            chips.append(b)
            x += width + gap
        }
    }
}
