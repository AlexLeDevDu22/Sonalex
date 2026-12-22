import AppKit
import ObjectiveC

/// The menu bar icon of the Mac app: a small player (cover, title, ⏮ ⏯ ⏭, where it plays) that
/// shows up once the window is closed — the app keeps running, the music goes on and Atoll stays
/// connected. While the window is open the icon is hidden (the app itself is there). Quit from
/// the icon or ⌘Q. Also runs the lock screen player (LockScreenPlayer.swift).
@MainActor
@objc(SonalexMenuBarPlugin)
final class MenuBarPlugin: NSObject, MenuBarBridge {
    private var item: NSStatusItem?
    private let popover = NSPopover()
    private let model = MenuBarModel()
    private var handler: ((String) -> Void)?
    private var lockScreen: LockScreenPlayer?
    private var visibilityTimer: Timer?

    func start(_ handler: @escaping (String) -> Void) {
        guard item == nil else { return }
        self.handler = handler
        keepRunningWithoutWindows()
        takeOverURLs()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.icon(playing: false)
        item.button?.target = self
        item.button?.action = #selector(clicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.isVisible = false
        self.item = item

        popover.behavior = .transient
        popover.animates = true
        // AppKit only: in a Catalyst app SwiftUI is the iPad one (no NSHostingView), so a plug-in
        // that uses SwiftUI's AppKit side doesn't even load.
        popover.contentViewController = PlayerPopoverController(model: model) { [weak self] in
            self?.send($0)
        }

        watchWindows()
        lockScreen = LockScreenPlayer(model: model) { [weak self] in self?.send($0) }
    }

    func update(_ info: [String: Any]) {
        let wasPlaying = model.isPlaying
        model.apply(info)
        if wasPlaying != model.isPlaying || item?.button?.image == nil {
            item?.button?.image = Self.icon(playing: model.isPlaying)
        }
        item?.button?.toolTip = model.title.isEmpty ? "Sonalex" : "\(model.title) — \(model.artist)"
        lockScreen?.trackChanged()
    }

    func setBandsProvider(_ provider: @escaping () -> [NSNumber]) {
        model.engine.provider = provider
    }

    // MARK: Shown only while the window is closed

    /// The icon stands in for the app when it has no window: it appears when the last window is
    /// closed (not quit) and goes away as soon as a window is back. A minimized or hidden window
    /// still counts as open.
    private func watchWindows() {
        let center = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                     NSApplication.didBecomeActiveNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // willClose fires before the window is gone: look again right after.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.refreshVisibility() } }
            }
        }
        // Catalyst creates / drops its windows on its own schedule: a cheap check catches the rest.
        visibilityTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshVisibility() }
        }
        refreshVisibility()
    }

    private func refreshVisibility() {
        guard let item else { return }
        let hasWindow = NSApp.isHidden || NSApp.windows.contains { w in
            // The app's own windows are titled; the popover, the status item and the lock screen
            // player are not.
            w.styleMask.contains(.titled) && (w.isVisible || w.isMiniaturized)
        }
        if item.isVisible == hasWindow {
            if hasWindow, popover.isShown { popover.performClose(nil) }
            item.isVisible = !hasWindow
        }
    }

    // MARK: Clicks

    @objc private func clicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        func entry(_ title: String, _ command: String, _ key: String = "") -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: #selector(menuCommand(_:)), keyEquivalent: key)
            entry.target = self
            entry.representedObject = command
            return entry
        }
        if !model.title.isEmpty {
            let now = NSMenuItem(title: "\(model.title) — \(model.artist)", action: nil, keyEquivalent: "")
            now.isEnabled = false
            menu.addItem(now)
            menu.addItem(.separator())
        }
        menu.addItem(entry(model.isPlaying ? "Pause" : "Play", "playpause"))
        menu.addItem(entry("Next", "next"))
        menu.addItem(entry("Previous", "previous"))
        if model.devices.count > 1 {
            let playOn = NSMenuItem(title: "Play On", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for device in model.devices {
                let e = entry(device.isThisDevice ? "\(device.name) (This Mac)" : device.name, device.transferCommand)
                e.image = NSImage(systemSymbolName: device.systemImage, accessibilityDescription: nil)
                e.state = device.isPlaying ? .on : .off
                sub.addItem(e)
            }
            playOn.submenu = sub
            menu.addItem(.separator())
            menu.addItem(playOn)
        }
        menu.addItem(.separator())
        menu.addItem(entry("Open Sonalex", "window"))
        menu.addItem(entry("Quit Sonalex", "quit", "q"))
        item?.menu = menu
        item?.button?.performClick(nil)
        item?.menu = nil  // left click keeps opening the player
    }

    @objc private func menuCommand(_ sender: NSMenuItem) {
        (sender.representedObject as? String).map(send)
    }

    private func send(_ command: String) {
        switch command {
        case "window":
            popover.performClose(nil)
            NSApp.activate(ignoringOtherApps: true)
            handler?("window")
        case "quit":
            NSApp.terminate(nil)
        default:
            handler?(command)
        }
    }

    // MARK: sonalex:// links (Atoll…)

    private var otherApp: NSRunningApplication?
    private var activatedAt = Date.distantPast

    /// sonalex://pause from Atoll used to reopen the window: the link went through SwiftUI, which
    /// needs a window to hand it to (and macOS brought the app forward). Taken here instead: the
    /// command runs with no window, and the app that was in front stays there.
    private func takeOverURLs() {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self, let app else { return }
                if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                    self.activatedAt = Date()
                } else {
                    self.otherApp = app
                }
            }
        }
    }

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        // Both schemes: sonalex:// (current) and musique:// (set up before the new name). Only
        // musique:// was accepted here, so sonalex:// links from Atoll were silently dropped.
        guard let link = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: link), url.scheme == "sonalex" || url.scheme == "musique" else { return }
        let command = url.host ?? ""
        handler?(link)
        guard command != "open" else { return }
        // Brought forward just for this link: give the front back to where the user was.
        let previous = otherApp
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, NSApp.isActive, Date().timeIntervalSince(self.activatedAt) < 1.5 else { return }
                previous?.activate()
            }
        }
    }

    private static func icon(playing: Bool) -> NSImage? {
        let image = NSImage(systemSymbolName: playing ? "music.note" : "music.note.list",
                            accessibilityDescription: "Sonalex")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        image?.isTemplate = true
        return image
    }

    /// Closing the window must not quit the app (the music and Atoll's link go on): the Mac app's
    /// delegate (UIKit's) is told to answer "no" to "terminate after last window closed".
    private func keepRunningWithoutWindows() {
        guard let delegate = NSApp.delegate else { return }
        let cls: AnyClass = type(of: delegate)
        let sel = #selector(NSApplicationDelegate.applicationShouldTerminateAfterLastWindowClosed(_:))
        let block: @convention(block) (AnyObject, NSApplication) -> Bool = { _, _ in false }
        let imp = imp_implementationWithBlock(block)
        if !class_addMethod(cls, sel, imp, "B@:@") {
            class_replaceMethod(cls, sel, imp, "B@:@")
        }
    }
}

// MARK: - Model

struct PlayDevice: Identifiable, Hashable {
    let id: String
    let name: String
    let kind: String
    let isPlaying: Bool
    let isThisDevice: Bool

    var systemImage: String {
        switch kind {
        case "mac": "laptopcomputer"
        case "tablet": "ipad"
        default: "iphone"
        }
    }

    var transferCommand: String {
        "transfer?device=" + (id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? id)
    }
}

/// What plays, shared by the popover and the lock screen player. Plain AppKit: views register
/// with `observe` and redraw themselves.
@MainActor
final class MenuBarModel {
    private(set) var title = ""
    private(set) var artist = ""
    private(set) var album = ""
    private(set) var isPlaying = false
    private(set) var duration: Double = 0
    private(set) var artwork: ArtworkSet?
    /// Colors of the cover (vivid first), for the lock screen player.
    private(set) var palette: [NSColor] = Palette.fallback
    private(set) var devices: [PlayDevice] = []
    /// Elapsed time at `elapsedAt` (the bar moves on its own while playing).
    private(set) var elapsed: Double = 0
    private(set) var elapsedAt = Date()
    let engine = VisualizerEngine()
    private var artworkURL = ""
    private var listeners: [UUID: () -> Void] = [:]

    @discardableResult
    func observe(_ listener: @escaping () -> Void) -> UUID {
        let id = UUID()
        listeners[id] = listener
        return id
    }

    func stopObserving(_ id: UUID) { listeners[id] = nil }

    private func changed() { listeners.values.forEach { $0() } }

    func apply(_ info: [String: Any]) {
        title = info["title"] as? String ?? ""
        artist = info["artist"] as? String ?? ""
        album = info["album"] as? String ?? ""
        isPlaying = info["isPlaying"] as? Bool ?? false
        duration = info["duration"] as? Double ?? 0
        elapsed = info["elapsed"] as? Double ?? 0
        elapsedAt = Date()
        devices = (info["devices"] as? [[String: Any]] ?? []).compactMap { d in
            guard let id = d["id"] as? String else { return nil }
            return PlayDevice(id: id, name: d["name"] as? String ?? "Device", kind: d["kind"] as? String ?? "",
                              isPlaying: d["isPlaying"] as? Bool ?? false, isThisDevice: d["isThisDevice"] as? Bool ?? false)
        }
        let url = info["artworkURL"] as? String ?? ""
        if url != artworkURL {
            artworkURL = url
            artwork = nil
            palette = Palette.fallback
            if let u = URL(string: url), !url.isEmpty { load(u, key: url) }
        }
        changed()
    }

    /// The cover, plus what the lock screen needs from it (blurred backdrop, glow, colors), made
    /// once off the main thread.
    private func load(_ url: URL, key: String) {
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data, let image = NSImage(data: data),
                  let set = ArtworkSet(image) else { return }
            let colors = Palette.colors(of: set.cover)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.artworkURL == key else { return }
                    self.artwork = set
                    self.palette = colors
                    self.changed()
                }
            }
        }.resume()
    }

    func position(at date: Date) -> Double {
        guard duration > 0 else { return 0 }
        let t = elapsed + (isPlaying ? date.timeIntervalSince(elapsedAt) : 0)
        return min(max(t, 0), duration)
    }

    static func format(_ t: Double) -> String {
        let s = Int(max(t, 0).rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Small AppKit pieces

/// A button that runs a closure, answers the first click (windows that never become key) and
/// dims while pressed.
final class ActionButton: NSButton {
    var onClick: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        target = self
        action = #selector(fire)
        isBordered = false
        setButtonType(.momentaryChange)
        wantsLayer = true
        focusRingType = .none
    }

    required init?(coder: NSCoder) { fatalError() }

    convenience init(onClick: @escaping () -> Void) {
        self.init(frame: .zero)
        self.onClick = onClick
    }

    @objc private func fire() { onClick() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        press(true)
        super.mouseDown(with: event)  // tracks until mouse up
        press(false)
    }

    private func press(_ down: Bool) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            animator().alphaValue = down ? 0.55 : 1
        }
    }
}

func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .semibold) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: weight))
}

@MainActor
func label(_ font: NSFont, color: NSColor = .labelColor, lines: Int = 1) -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.font = font
    field.textColor = color
    field.maximumNumberOfLines = lines
    field.lineBreakMode = .byTruncatingTail
    field.cell?.truncatesLastVisibleLine = true
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
}

/// A thin rounded progress bar.
final class ProgressBar: NSView {
    var fraction: Double = 0 { didSet { needsDisplay = true } }
    var tint: NSColor = .systemRed { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 4) }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.height / 2
        NSColor.secondaryLabelColor.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).fill()
        var fill = bounds
        fill.size.width = bounds.width * min(max(fraction, 0), 1)
        tint.setFill()
        NSBezierPath(roundedRect: fill, xRadius: r, yRadius: r).fill()
    }
}

// MARK: - Popover

/// The small player under the menu bar icon: cover, title, progress, ⏮ ⏯ ⏭, where it plays.
final class PlayerPopoverController: NSViewController {
    private let model: MenuBarModel
    private let send: (String) -> Void
    private let cover = NSImageView()
    private let titleLabel = label(.systemFont(ofSize: 13, weight: .semibold), lines: 2)
    private let artistLabel = label(.systemFont(ofSize: 12), color: .secondaryLabelColor)
    private let progress = ProgressBar()
    private let elapsedLabel = label(.monospacedDigitSystemFont(ofSize: 10, weight: .regular), color: .secondaryLabelColor)
    private let remainingLabel = label(.monospacedDigitSystemFont(ofSize: 10, weight: .regular), color: .secondaryLabelColor)
    private lazy var progressRow = NSStackView()
    private let playButton = ActionButton(frame: .zero)
    private var transportButtons: [ActionButton] = []
    private lazy var transport = NSStackView()
    private let devicesRow = NSStackView()
    private var timer: Timer?

    init(model: MenuBarModel, send: @escaping (String) -> Void) {
        self.model = model
        self.send = send
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        cover.imageScaling = .scaleProportionallyUpOrDown
        cover.wantsLayer = true
        cover.layer?.cornerRadius = 8
        cover.layer?.cornerCurve = .continuous
        cover.layer?.masksToBounds = true
        cover.layer?.backgroundColor = NSColor.secondaryLabelColor.withAlphaComponent(0.15).cgColor
        cover.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([cover.widthAnchor.constraint(equalToConstant: 64),
                                     cover.heightAnchor.constraint(equalToConstant: 64)])

        let text = NSStackView(views: [titleLabel, artistLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        let header = NSStackView(views: [cover, text])
        header.spacing = 12
        header.alignment = .centerY

        let times = NSStackView(views: [elapsedLabel, NSView(), remainingLabel])
        progressRow.orientation = .vertical
        progressRow.spacing = 4
        progressRow.addArrangedSubview(progress)
        progressRow.addArrangedSubview(times)
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.heightAnchor.constraint(equalToConstant: 4).isActive = true
        progress.widthAnchor.constraint(equalTo: progressRow.widthAnchor).isActive = true
        times.widthAnchor.constraint(equalTo: progressRow.widthAnchor).isActive = true

        func control(_ name: String, _ size: CGFloat, _ command: String) -> ActionButton {
            let b = ActionButton { [weak self] in self?.send(command) }
            b.image = symbol(name, size: size)
            b.contentTintColor = .labelColor
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 40).isActive = true
            b.heightAnchor.constraint(equalToConstant: 40).isActive = true
            return b
        }
        playButton.onClick = { [weak self] in self?.send("playpause") }
        playButton.contentTintColor = .labelColor
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.widthAnchor.constraint(equalToConstant: 40).isActive = true
        playButton.heightAnchor.constraint(equalToConstant: 40).isActive = true
        transportButtons = [control("backward.fill", 18, "previous"), playButton, control("forward.fill", 18, "next")]
        transport.setViews(transportButtons, in: .center)
        transport.spacing = 34

        devicesRow.spacing = 6

        let separator = NSBox()
        separator.boxType = .separator
        let open = NSButton(title: "Open Sonalex", target: self, action: #selector(openApp))
        let quit = NSButton(title: "Quit", target: self, action: #selector(quitApp))
        for b in [open, quit] {
            b.isBordered = false
            b.contentTintColor = .controlAccentColor
            b.font = .systemFont(ofSize: 13)
        }
        let footer = NSStackView(views: [open, NSView(), quit])

        let stack = NSStackView(views: [header, progressRow, transport, devicesRow, separator, footer])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in [header, progressRow, separator, footer] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        }
        stack.widthAnchor.constraint(equalToConstant: 300).isActive = true

        view = stack
        model.observe { [weak self] in self?.reload() }
        reload()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickProgress() }
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        timer?.invalidate()
        timer = nil
    }

    private func reload() {
        cover.image = model.artwork?.cover ?? symbol("music.note", size: 22, weight: .regular)
        cover.contentTintColor = .secondaryLabelColor
        titleLabel.stringValue = model.title.isEmpty ? "Nothing Playing" : model.title
        artistLabel.stringValue = model.artist
        artistLabel.isHidden = model.artist.isEmpty
        progressRow.isHidden = model.duration <= 0
        playButton.image = symbol(model.isPlaying ? "pause.fill" : "play.fill", size: 28)
        transportButtons.forEach { $0.isEnabled = !model.title.isEmpty }

        // Where it plays: one click moves the music (e.g. from the iPhone to this Mac).
        devicesRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        devicesRow.isHidden = model.devices.count < 2
        for device in model.devices where model.devices.count > 1 {
            let b = ActionButton { [weak self] in self?.send(device.transferCommand) }
            b.title = device.name
            b.image = symbol(device.systemImage, size: 11, weight: .medium)
            b.imagePosition = .imageLeading
            b.font = .systemFont(ofSize: 11, weight: .medium)
            b.lineBreakMode = .byTruncatingTail
            b.contentTintColor = device.isPlaying ? .white : .labelColor
            b.attributedTitle = NSAttributedString(string: device.name, attributes: [
                .foregroundColor: device.isPlaying ? NSColor.white : NSColor.labelColor,
                .font: NSFont.systemFont(ofSize: 11, weight: .medium)])
            b.layer?.cornerRadius = 11
            b.layer?.backgroundColor = (device.isPlaying ? NSColor.systemRed.withAlphaComponent(0.85)
                                                         : NSColor.secondaryLabelColor.withAlphaComponent(0.15)).cgColor
            b.toolTip = device.isPlaying ? "Playing here" : "Play on \(device.name)"
            b.translatesAutoresizingMaskIntoConstraints = false
            b.heightAnchor.constraint(equalToConstant: 22).isActive = true
            b.widthAnchor.constraint(lessThanOrEqualToConstant: 130).isActive = true
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: b.intrinsicContentSize.width + 18).isActive = true
            devicesRow.addArrangedSubview(b)
        }
        tickProgress()
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
    }

    private func tickProgress() {
        guard model.duration > 0 else { return }
        let t = model.position(at: Date())
        progress.fraction = t / model.duration
        elapsedLabel.stringValue = MenuBarModel.format(t)
        remainingLabel.stringValue = "-" + MenuBarModel.format(model.duration - t)
    }

    @objc private func openApp() { send("window") }
    @objc private func quitApp() { send("quit") }
}
