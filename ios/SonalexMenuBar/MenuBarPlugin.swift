import AppKit
import ObjectiveC
import SwiftUI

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
        popover.contentViewController = NSHostingController(rootView: MenuBarView(model: model) { [weak self] in
            self?.send($0)
        })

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

@MainActor
final class MenuBarModel: ObservableObject {
    @Published var title = ""
    @Published var artist = ""
    @Published var album = ""
    @Published var isPlaying = false
    @Published var duration: Double = 0
    @Published var artwork: NSImage?
    /// Colors of the cover (vivid first), for the lock screen player.
    @Published var palette: [Color] = Palette.fallback
    @Published var devices: [PlayDevice] = []
    /// The screen went to sleep while locked: the lock screen player stops drawing.
    @Published var lockScreenAsleep = false
    /// Elapsed time at `elapsedAt` (the bar moves on its own while playing).
    @Published var elapsed: Double = 0
    @Published var elapsedAt = Date()
    let engine = VisualizerEngine()
    private var artworkURL = ""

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
        guard url != artworkURL else { return }
        artworkURL = url
        artwork = nil
        palette = Palette.fallback
        guard let u = URL(string: url) else { return }
        URLSession.shared.dataTask(with: u) { [weak self] data, _, _ in
            guard let data, let image = NSImage(data: data) else { return }
            let colors = Palette.colors(of: image)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.artworkURL == url else { return }
                    self.artwork = image
                    self.palette = colors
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

// MARK: - Popover

struct MenuBarView: View {
    @ObservedObject var model: MenuBarModel
    let send: (String) -> Void

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Group {
                    if let art = model.artwork {
                        Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        ZStack {
                            Color.secondary.opacity(0.15)
                            Image(systemName: "music.note").font(.title2).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 4, y: 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text(model.title.isEmpty ? "Nothing Playing" : model.title)
                        .font(.headline)
                        .lineLimit(2)
                    if !model.artist.isEmpty {
                        Text(model.artist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }

            if model.duration > 0 {
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    let t = model.position(at: context.date)
                    VStack(spacing: 4) {
                        ProgressView(value: t, total: model.duration)
                            .progressViewStyle(.linear)
                            .tint(.red)
                        HStack {
                            Text(MenuBarModel.format(t))
                            Spacer()
                            Text("-" + MenuBarModel.format(model.duration - t))
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 34) {
                control("backward.fill", size: 18) { send("previous") }
                control(model.isPlaying ? "pause.fill" : "play.fill", size: 28) { send("playpause") }
                control("forward.fill", size: 18) { send("next") }
            }
            .disabled(model.title.isEmpty)

            if model.devices.count > 1 {
                // Where it plays: one tap moves the music (e.g. from the iPhone to this Mac).
                HStack(spacing: 6) {
                    ForEach(model.devices) { device in
                        Button { send(device.transferCommand) } label: {
                            Label(device.name, systemImage: device.systemImage)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(device.isPlaying ? Color.red.opacity(0.85) : Color.secondary.opacity(0.15)))
                                .foregroundStyle(device.isPlaying ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .help(device.isPlaying ? "Playing here" : "Play on \(device.name)")
                    }
                }
                .frame(maxWidth: .infinity)
            }

            Divider()

            HStack {
                Button("Open Sonalex") { send("window") }
                Spacer()
                Button("Quit") { send("quit") }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .padding(16)
        .frame(width: 300)
    }

    private func control(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
