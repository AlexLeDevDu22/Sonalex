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
        item.button?.image = Self.icon()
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
        model.apply(info)
        if item?.button?.image == nil { item?.button?.image = Self.icon() }
        item?.button?.toolTip = model.title.isEmpty ? "Sonalex" : "\(model.title) — \(model.artist)"
        lockScreen?.trackChanged()
    }

    func setBandsProvider(_ provider: @escaping () -> [NSNumber]) {
        model.engine.provider = provider
    }

    func setSpectrumProvider(_ provider: @escaping () -> [NSNumber]) {
        model.engine.spectrumProvider = provider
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
        if !model.title.isEmpty {
            menu.addItem(.separator())
            let shuffle = entry("Shuffle", "shuffle")
            shuffle.state = model.shuffle ? .on : .off
            menu.addItem(shuffle)
            let repeating = entry(model.repeatMode == "one" ? "Repeat One" : "Repeat", "repeat")
            repeating.state = model.repeatMode == "off" ? .off : .on
            menu.addItem(repeating)
            menu.addItem(entry(model.isFavorite ? "Remove from Favorites" : "Add to Favorites", "favorite"))
        }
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
        guard !["open", "home", "artist"].contains(command) else { return }  // these show the app
        // Brought forward just for this link: give the front back to where the user was.
        let previous = otherApp
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, NSApp.isActive, Date().timeIntervalSince(self.activatedAt) < 1.5 else { return }
                previous?.activate()
            }
        }
    }

    /// The note of the app's logo (docs/app-store/tools/make_icon.py, same shapes): a beamed double
    /// note whose beam ripples like a sound wave. A template image, so it follows the menu bar.
    private static func icon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            // The logo's coordinates (0…1 of the icon, y down); the note spans x 0.251…0.730,
            // y 0.240…0.751: fitted 16 pt tall, centered.
            let height: CGFloat = 16
            let k = height / 0.511
            let transform = NSAffineTransform()
            transform.translateX(by: size.width / 2, yBy: size.height / 2)
            transform.scale(by: k)
            transform.translateX(by: -0.4905, yBy: -0.4955)
            transform.concat()
            NSColor.black.setFill()

            let stemW: CGFloat = 0.055
            let leftX: CGFloat = 0.435, rightX: CGFloat = 0.725
            let beamY0: CGFloat = 0.30, beamY1: CGFloat = 0.245, beamH: CGFloat = 0.085
            // The beam: a thick wave from one stem to the other.
            let beam = NSBezierPath()
            var top: [NSPoint] = []
            let n = 40
            for i in 0...n {
                let t = CGFloat(i) / CGFloat(n)
                let x = leftX - stemW + t * (rightX - leftX + stemW)
                let y = beamY0 + (beamY1 - beamY0) * t + sin(t * .pi * 2) * 0.018
                top.append(NSPoint(x: x, y: y))
            }
            beam.move(to: top[0])
            top.dropFirst().forEach { beam.line(to: $0) }
            top.reversed().forEach { beam.line(to: NSPoint(x: $0.x, y: $0.y + beamH)) }
            beam.close()
            beam.fill()
            // Stems and heads (ellipses tilted 22°, rising to the right).
            for (x, yTop) in [(leftX, beamY0), (rightX, beamY1)] {
                NSBezierPath(rect: NSRect(x: x - stemW, y: yTop + beamH * 0.5, width: stemW, height: 0.66 - yTop - beamH * 0.5)).fill()
                let center = NSPoint(x: x - stemW * 0.5 - 0.062, y: 0.675)
                let head = NSBezierPath(ovalIn: NSRect(x: -0.098, y: -0.072, width: 0.196, height: 0.144))
                // y points down here: -22° turns it counter-clockwise on screen, like the logo's.
                head.transform(using: AffineTransform(rotationByDegrees: -22))
                head.transform(using: AffineTransform(translationByX: center.x, byY: center.y))
                head.fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Sonalex"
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

