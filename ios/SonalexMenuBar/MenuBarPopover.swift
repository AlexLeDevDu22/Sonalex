import AppKit

// The model shared by the menu bar popover and the lock screen player, the small AppKit pieces
// they use, and the popover itself. AppKit only: in a Catalyst app SwiftUI is the iPad one (no
// NSHostingView), so a plug-in that uses SwiftUI's AppKit side doesn't even load.

/// The app's accent (the violet of the logo).
let sonalexAccent = NSColor(srgbRed: 0.486, green: 0.361, blue: 1.0, alpha: 1)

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

    var displayName: String { isThisDevice ? "This Mac" : name }

    var transferCommand: String {
        "transfer?device=" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id)
    }
}

/// How a song feels, for the lock screen: how much the visuals move and how the lyrics are sung.
/// From its genres when Jellyfin has them; the sound itself refines it (VisualizerEngine).
enum SongMood: Equatable {
    /// Ballads, acoustic, jazz, soul, classical…: a smooth karaoke fill, soft visuals.
    case calm
    /// Most songs: words light up one by one.
    case pop
    /// Rap, hip-hop, trap, drill…: each word punches in, on the beat of the voice.
    case punch
    /// Electronic, dance…: words light up, visuals follow the kicks.
    case dance

    /// nil: the genres don't tell (or there are none, e.g. an online song).
    static func from(genres: [String]) -> SongMood? {
        let g = genres.joined(separator: " ").lowercased()
        guard !g.isEmpty else { return nil }
        func has(_ words: [String]) -> Bool { words.contains { g.contains($0) } }
        if has(["rap", "hip hop", "hip-hop", "hiphop", "trap", "drill", "grime", "boom bap", "gangsta"]) { return .punch }
        if has(["electro", "dance", "house", "techno", "edm", "trance", "dubstep", "drum", "bass music", "club",
                "afro", "reggaeton", "dancehall", "amapiano"]) { return .dance }
        if has(["rock", "metal", "punk", "funk", "disco", "grunge"]) { return .pop }
        if has(["ballad", "acoustic", "classical", "classique", "ambient", "jazz", "soul", "folk", "piano", "chill",
                "lo-fi", "lofi", "soundtrack", "bossa", "blues", "gospel", "new age", "lounge", "singer-songwriter",
                "chanson", "opera", "orchestral", "instrumental"]) { return .calm }
        return .pop
    }

    /// How strongly the visuals follow the beats (0 calm … 1 energetic), before the sound refines it.
    var drive: Double {
        switch self {
        case .calm: 0.12
        case .pop: 0.45
        case .punch: 0.7
        case .dance: 0.85
        }
    }
}

struct SyncedLine: Hashable {
    let time: Double
    let text: String
}

/// What plays, shared by the popover and the lock screen player. Views register with `observe`
/// and redraw themselves.
@MainActor
final class MenuBarModel {
    private(set) var id = ""
    private(set) var title = ""
    private(set) var artist = ""
    private(set) var album = ""
    /// The playlist the song comes from ("" when none).
    private(set) var playlist = ""
    private(set) var isPlaying = false
    private(set) var duration: Double = 0
    private(set) var shuffle = false
    /// "off", "all" or "one".
    private(set) var repeatMode = "off"
    /// Volume of the device that plays (0…1).
    private(set) var volume: Double = 1
    private(set) var isFavorite = false
    private(set) var genres: [String] = []
    /// From the genres (nil when they don't tell: the sound decides).
    private(set) var genreMood: SongMood?
    /// Synced lyrics of the current song (empty when it has none / not loaded yet).
    private(set) var lyrics: [SyncedLine] = []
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

    /// The device that plays when it isn't this Mac (e.g. the iPhone), for "Playing on …".
    var remoteDevice: PlayDevice? { devices.first { $0.isPlaying && !$0.isThisDevice } }

    @discardableResult
    func observe(_ listener: @escaping () -> Void) -> UUID {
        let id = UUID()
        listeners[id] = listener
        return id
    }

    func stopObserving(_ id: UUID) { listeners[id] = nil }

    private func changed() { listeners.values.forEach { $0() } }

    func apply(_ info: [String: Any]) {
        id = info["id"] as? String ?? ""
        title = info["title"] as? String ?? ""
        artist = info["artist"] as? String ?? ""
        album = info["album"] as? String ?? ""
        playlist = info["playlist"] as? String ?? ""
        isPlaying = info["isPlaying"] as? Bool ?? false
        duration = info["duration"] as? Double ?? 0
        elapsed = info["elapsed"] as? Double ?? 0
        elapsedAt = Date()
        shuffle = info["shuffle"] as? Bool ?? false
        repeatMode = info["repeat"] as? String ?? "off"
        volume = info["volume"] as? Double ?? 1
        isFavorite = info["isFavorite"] as? Bool ?? false
        let newGenres = info["genres"] as? [String] ?? []
        if newGenres != genres || genreMood == nil && !newGenres.isEmpty {
            genres = newGenres
            genreMood = SongMood.from(genres: newGenres)
        }
        var lines: [SyncedLine] = []
        if info["lyricsId"] as? String == id {
            for l in info["lyrics"] as? [[String: Any]] ?? [] {
                if let t = l["t"] as? Double, let x = l["x"] as? String { lines.append(SyncedLine(time: t, text: x)) }
            }
        }
        lyrics = lines
        devices = (info["devices"] as? [[String: Any]] ?? []).compactMap { d in
            guard let id = d["id"] as? String else { return nil }
            return PlayDevice(id: id, name: d["name"] as? String ?? "Device", kind: d["kind"] as? String ?? "",
                              isPlaying: d["isPlaying"] as? Bool ?? false, isThisDevice: d["isThisDevice"] as? Bool ?? false)
        }
        let url = info["artworkURL"] as? String ?? ""
        if url != artworkURL {
            artworkURL = url
            // The previous cover stays until this one is there: the new one opens in it.
            if let u = URL(string: url), !url.isEmpty { load(u, key: url) } else { forgetArtwork() }
        }
        changed()
    }

    private func forgetArtwork() {
        artwork = nil
        palette = Palette.fallback
    }

    /// The cover, plus what the lock screen needs from it (blurred backdrop, colors), made once
    /// off the main thread.
    private func load(_ url: URL, key: String) {
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data, let image = NSImage(data: data), let set = ArtworkSet(image) else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.artworkURL == key else { return }
                        self.forgetArtwork()
                        self.changed()
                    }
                }
                return
            }
            let colors = Palette.colors(of: set.coverImage)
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

@MainActor
private func sectionHeader(_ text: String) -> NSTextField {
    let field = label(.systemFont(ofSize: 10, weight: .semibold), color: .tertiaryLabelColor)
    field.attributedStringValue = NSAttributedString(string: text.uppercased(), attributes: [
        .kern: 0.8, .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.tertiaryLabelColor])
    return field
}

/// A progress bar you can click or drag to move in the song. Thicker, with a knob, under the mouse.
final class SeekBar: NSView {
    var fraction: Double = 0 { didSet { needsDisplay = true } }
    var tint: NSColor = sonalexAccent
    /// While dragging: the position it would go to (nil once released).
    var onScrub: (Double?) -> Void = { _ in }
    var onSeek: (Double) -> Void = { _ in }
    private var dragging = false
    private var dragFraction: Double = 0
    private var hovering = false { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 14) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    private func fraction(of event: NSEvent) -> Double {
        let x = convert(event.locationInWindow, from: nil).x
        return min(max(Double(x / max(bounds.width, 1)), 0), 1)
    }

    override func mouseDown(with event: NSEvent) {
        dragging = true
        dragFraction = fraction(of: event)
        onScrub(dragFraction)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        dragFraction = fraction(of: event)
        onScrub(dragFraction)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        dragFraction = fraction(of: event)
        dragging = false
        onScrub(nil)
        onSeek(dragFraction)
        fraction = dragFraction
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = hovering || dragging
        let h: CGFloat = active ? 6 : 4
        let track = NSRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
        NSColor.secondaryLabelColor.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: track, xRadius: h / 2, yRadius: h / 2).fill()
        let f = dragging ? dragFraction : fraction
        var fill = track
        fill.size.width = max(h, track.width * CGFloat(min(max(f, 0), 1)))
        (active ? tint : NSColor.labelColor.withAlphaComponent(0.75)).setFill()
        NSBezierPath(roundedRect: fill, xRadius: h / 2, yRadius: h / 2).fill()
        if active {
            let knob: CGFloat = 12
            let x = min(max(fill.maxX - knob / 2, 0), bounds.width - knob)
            let rect = NSRect(x: x, y: (bounds.height - knob) / 2, width: knob, height: knob)
            NSColor.white.setFill()
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 3
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            shadow.set()
            NSBezierPath(ovalIn: rect).fill()
        }
    }
}

/// A clickable row (a device): highlights under the mouse.
final class HoverRow: NSView {
    private let onClick: () -> Void
    var highlighted = false { didSet { refresh() } }
    private var hovering = false { didSet { refresh() } }

    init(onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    private func refresh() {
        let color: NSColor = highlighted ? sonalexAccent.withAlphaComponent(0.16)
            : hovering ? NSColor.labelColor.withAlphaComponent(0.08) : .clear
        layer?.backgroundColor = color.cgColor
    }
}

// MARK: - Popover

/// The player under the menu bar icon: cover, title, favorite, a progress bar you can drag,
/// shuffle · ⏮ ⏯ ⏭ · repeat, the volume, where it plays, and a live spectrum (no Up Next: no spoilers).
final class PlayerPopoverController: NSViewController {
    private let model: MenuBarModel
    private let send: (String) -> Void
    private static let width: CGFloat = 340

    private let cover = NSImageView()
    private let titleLabel = label(.systemFont(ofSize: 14, weight: .semibold), lines: 2)
    private let artistLabel = label(.systemFont(ofSize: 12), color: .secondaryLabelColor)
    private let albumLabel = label(.systemFont(ofSize: 11), color: .tertiaryLabelColor)
    private let remoteLabel = label(.systemFont(ofSize: 11, weight: .medium), color: sonalexAccent)
    private let favoriteButton = ActionButton(frame: .zero)
    private let seekBar = SeekBar()
    private let elapsedLabel = label(.monospacedDigitSystemFont(ofSize: 10, weight: .medium), color: .secondaryLabelColor)
    private let remainingLabel = label(.monospacedDigitSystemFont(ofSize: 10, weight: .medium), color: .secondaryLabelColor)
    private let progressRow = NSStackView()
    private let shuffleButton = ActionButton(frame: .zero)
    private let previousButton = ActionButton(frame: .zero)
    private let playButton = ActionButton(frame: .zero)
    private let nextButton = ActionButton(frame: .zero)
    private let repeatButton = ActionButton(frame: .zero)
    private let volumeSlider = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let volumeRow = NSStackView()
    private let devicesSection = NSStackView()
    private let spectrumView = MiniSpectrumView()
    private var scrubbing: Double?
    private var volumeEditedAt = Date.distantPast
    private var volumeSentAt = Date.distantPast
    private var devicesSignature = ""
    private var timer: Timer?

    init(model: MenuBarModel, send: @escaping (String) -> Void) {
        self.model = model
        self.send = send
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        // Header: cover, title / artist / album, favorite.
        cover.imageScaling = .scaleProportionallyUpOrDown
        cover.wantsLayer = true
        cover.layer?.cornerRadius = 10
        cover.layer?.cornerCurve = .continuous
        cover.layer?.masksToBounds = true
        cover.layer?.backgroundColor = NSColor.secondaryLabelColor.withAlphaComponent(0.15).cgColor
        size(cover, 84, 84)

        let text = NSStackView(views: [titleLabel, artistLabel, albumLabel, remoteLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setCustomSpacing(6, after: albumLabel)

        favoriteButton.onClick = { [weak self] in self?.send("favorite") }
        size(favoriteButton, 28, 28)
        let favoriteColumn = NSStackView(views: [favoriteButton, NSView()])
        favoriteColumn.orientation = .vertical

        let header = NSStackView(views: [cover, text, favoriteColumn])
        header.spacing = 12
        header.alignment = .centerY

        // Progress: drag to move in the song.
        seekBar.translatesAutoresizingMaskIntoConstraints = false
        seekBar.heightAnchor.constraint(equalToConstant: 14).isActive = true
        seekBar.onScrub = { [weak self] f in
            self?.scrubbing = f
            self?.tickProgress()
        }
        seekBar.onSeek = { [weak self] f in
            guard let self, self.model.duration > 0 else { return }
            self.send("seek?position=\(String(format: "%.1f", f * self.model.duration))")
        }
        let times = NSStackView(views: [elapsedLabel, NSView(), remainingLabel])
        progressRow.orientation = .vertical
        progressRow.spacing = 2
        progressRow.addArrangedSubview(seekBar)
        progressRow.addArrangedSubview(times)
        seekBar.widthAnchor.constraint(equalTo: progressRow.widthAnchor).isActive = true
        times.widthAnchor.constraint(equalTo: progressRow.widthAnchor).isActive = true

        // Transport: shuffle · ⏮ ⏯ ⏭ · repeat.
        shuffleButton.onClick = { [weak self] in self?.send("shuffle") }
        previousButton.onClick = { [weak self] in self?.send("previous") }
        playButton.onClick = { [weak self] in self?.send("playpause") }
        nextButton.onClick = { [weak self] in self?.send("next") }
        repeatButton.onClick = { [weak self] in self?.send("repeat") }
        previousButton.image = symbol("backward.fill", size: 20)
        nextButton.image = symbol("forward.fill", size: 20)
        for b in [shuffleButton, repeatButton] { size(b, 32, 32) }
        for b in [previousButton, nextButton] {
            size(b, 40, 40)
            b.contentTintColor = .labelColor
        }
        size(playButton, 48, 48)
        playButton.layer?.cornerRadius = 24
        playButton.layer?.backgroundColor = sonalexAccent.cgColor
        playButton.contentTintColor = .white
        playButton.toolTip = "Play / Pause"
        shuffleButton.toolTip = "Shuffle"
        repeatButton.toolTip = "Repeat"
        let transport = NSStackView(views: [shuffleButton, previousButton, playButton, nextButton, repeatButton])
        transport.spacing = 18
        transport.alignment = .centerY

        // Volume of the device that plays.
        volumeSlider.target = self
        volumeSlider.action = #selector(volumeChanged)
        volumeSlider.isContinuous = true
        volumeSlider.controlSize = .small
        let low = NSImageView(image: symbol("speaker.fill", size: 10, weight: .regular) ?? NSImage())
        let high = NSImageView(image: symbol("speaker.wave.3.fill", size: 10, weight: .regular) ?? NSImage())
        for v in [low, high] { v.contentTintColor = .secondaryLabelColor }
        volumeRow.setViews([low, volumeSlider, high], in: .leading)
        volumeRow.spacing = 8
        volumeSlider.widthAnchor.constraint(equalTo: volumeRow.widthAnchor, constant: -48).isActive = true

        for section in [devicesSection] {
            section.orientation = .vertical
            section.alignment = .leading
            section.spacing = 1
        }

        let separator = NSBox()
        separator.boxType = .separator
        let open = NSButton(title: "Open Sonalex", target: self, action: #selector(openApp))
        let quit = NSButton(title: "Quit", target: self, action: #selector(quitApp))
        for b in [open, quit] {
            b.isBordered = false
            b.contentTintColor = sonalexAccent
            b.font = .systemFont(ofSize: 13, weight: .medium)
        }
        let footer = NSStackView(views: [open, NSView(), quit])

        let stack = NSStackView(views: [header, spectrumView, progressRow, transport, volumeRow, devicesSection,
                                        separator, footer])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.setCustomSpacing(8, after: progressRow)
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 12, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in [header, spectrumView, progressRow, volumeRow, devicesSection, separator, footer] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        }
        stack.widthAnchor.constraint(equalToConstant: Self.width).isActive = true

        view = stack
        model.observe { [weak self] in self?.reload() }
        reload()
    }

    private func size(_ view: NSView, _ width: CGFloat, _ height: CGFloat) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: width).isActive = true
        view.heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickProgress() }
        }
        spectrumView.start()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        timer?.invalidate()
        timer = nil
        spectrumView.stop()
    }

    private func reload() {
        guard isViewLoaded else { return }
        let hasSong = !model.title.isEmpty
        cover.image = model.artwork?.cover ?? symbol("music.note", size: 26, weight: .regular)
        cover.contentTintColor = .secondaryLabelColor
        titleLabel.stringValue = hasSong ? model.title : "Nothing Playing"
        artistLabel.stringValue = model.artist
        artistLabel.isHidden = model.artist.isEmpty
        albumLabel.stringValue = model.album
        albumLabel.isHidden = model.album.isEmpty
        if let remote = model.remoteDevice {
            remoteLabel.stringValue = "Playing on \(remote.name)"
            remoteLabel.isHidden = false
        } else {
            remoteLabel.isHidden = true
        }
        favoriteButton.isHidden = !hasSong
        favoriteButton.image = symbol(model.isFavorite ? "star.fill" : "star", size: 15)
        favoriteButton.contentTintColor = model.isFavorite ? sonalexAccent : .secondaryLabelColor
        favoriteButton.toolTip = model.isFavorite ? "Remove from Favorites" : "Add to Favorites"

        progressRow.isHidden = model.duration <= 0
        playButton.image = symbol(model.isPlaying ? "pause.fill" : "play.fill", size: 20, weight: .bold)
        shuffleButton.image = symbol("shuffle", size: 14)
        shuffleButton.contentTintColor = model.shuffle ? sonalexAccent : .secondaryLabelColor
        repeatButton.image = symbol(model.repeatMode == "one" ? "repeat.1" : "repeat", size: 14)
        repeatButton.contentTintColor = model.repeatMode == "off" ? .secondaryLabelColor : sonalexAccent
        for b in [shuffleButton, previousButton, playButton, nextButton, repeatButton] { b.isEnabled = hasSong }
        // Don't fight the slider while it's being moved.
        if Date().timeIntervalSince(volumeEditedAt) > 1.5 { volumeSlider.doubleValue = model.volume }
        volumeRow.isHidden = !hasSong

        reloadDevices()
        spectrumView.model = model
        spectrumView.isHidden = !hasSong
        tickProgress()
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
    }

    /// Where it plays: one click moves the music (e.g. from the iPhone to this Mac).
    private func reloadDevices() {
        let signature = model.devices.map { "\($0.id)|\($0.name)|\($0.isPlaying)" }.joined(separator: ",")
        guard signature != devicesSignature else { return }
        devicesSignature = signature
        devicesSection.arrangedSubviews.forEach { $0.removeFromSuperview() }
        devicesSection.isHidden = model.devices.count < 2
        guard model.devices.count > 1 else { return }
        devicesSection.addArrangedSubview(sectionHeader("Play On"))
        for device in model.devices {
            let row = HoverRow { [weak self] in self?.send(device.transferCommand) }
            row.highlighted = device.isPlaying
            let icon = NSImageView(image: symbol(device.systemImage, size: 13, weight: .regular) ?? NSImage())
            icon.contentTintColor = device.isPlaying ? sonalexAccent : .secondaryLabelColor
            let name = label(.systemFont(ofSize: 13, weight: device.isPlaying ? .semibold : .regular))
            name.stringValue = device.displayName
            let state = NSImageView(image: symbol(device.isPlaying ? "speaker.wave.2.fill" : "circle", size: 11,
                                                  weight: .medium) ?? NSImage())
            state.contentTintColor = device.isPlaying ? sonalexAccent : NSColor.tertiaryLabelColor.withAlphaComponent(0.5)
            state.isHidden = !device.isPlaying
            addRow(row, to: devicesSection, views: [icon, name, NSView(), state])
            row.toolTip = device.isPlaying ? "Playing here" : "Play on \(device.displayName)"
        }
    }

    private func addRow(_ row: HoverRow, to section: NSStackView, views: [NSView]) {
        let line = NSStackView(views: views)
        line.spacing = 8
        line.alignment = .centerY
        line.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(line)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 8),
            line.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -8),
            line.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            row.heightAnchor.constraint(equalToConstant: 28),
        ])
        section.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
    }

    private func tickProgress() {
        guard model.duration > 0 else { return }
        let t = scrubbing.map { $0 * model.duration } ?? model.position(at: Date())
        if scrubbing == nil { seekBar.fraction = t / model.duration }
        elapsedLabel.stringValue = MenuBarModel.format(t)
        remainingLabel.stringValue = "-" + MenuBarModel.format(model.duration - t)
    }

    @objc private func volumeChanged() {
        volumeEditedAt = Date()
        let released = NSApp.currentEvent?.type == .leftMouseUp
        // ~12 updates per second while dragging, and the final value on release.
        guard released || Date().timeIntervalSince(volumeSentAt) > 0.08 else { return }
        volumeSentAt = Date()
        send("volume?level=\(String(format: "%.2f", volumeSlider.doubleValue))")
    }

    @objc private func openApp() { send("window") }
    @objc private func quitApp() { send("quit") }
}

/// The live spectrum of what plays (this Mac's audio, or the iPhone's through Connect), in the
/// cover's colors: mirrored bars that move with the music while the popover is open.
final class MiniSpectrumView: NSView {
    weak var model: MenuBarModel?
    private let fill = CAGradientLayer()
    private let bars = CALayer()
    private var barLayers: [CALayer] = []
    private var timer: Timer?
    private static let count = 32

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fill.startPoint = CGPoint(x: 0, y: 0.5)
        fill.endPoint = CGPoint(x: 1, y: 0.5)
        fill.mask = bars
        layer?.addSublayer(fill)
        for _ in 0..<Self.count {
            let bar = CALayer()
            bar.backgroundColor = NSColor.white.cgColor
            bars.addSublayer(bar)
            barLayers.append(bar)
        }
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 34).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.frame = bounds
        bars.frame = bounds
        CATransaction.commit()
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func step() {
        guard let model else { return }
        let engine = model.engine
        engine.step(CACurrentMediaTime(), playing: model.isPlaying)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.colors = model.palette.prefix(3).map(\.cgColor)
        let n = Self.count
        let gap: CGFloat = 3
        let w = (bounds.width - gap * CGFloat(n - 1)) / CGFloat(n)
        let spectrum = engine.spectrum
        for (i, bar) in barLayers.enumerated() {
            // Mirrored: the bass in the middle, the highs at both ends.
            let fromCenter = abs(Double(i) - Double(n - 1) / 2) / (Double(n) / 2)
            let j = min(Int(fromCenter * Double(spectrum.count - 1) * 0.85), spectrum.count - 1)
            let v = model.isPlaying ? spectrum[j] : 0
            let h = max(3, bounds.height * CGFloat(v))
            bar.frame = CGRect(x: CGFloat(i) * (w + gap), y: (bounds.height - h) / 2, width: w, height: h)
            bar.cornerRadius = w / 2
        }
        CATransaction.commit()
    }
}
