import Foundation
import Observation
import SwiftUI
import UIKit

/// A running extension: its background script, its open pages, and everything they may ask the app.
/// Each message of a script lands in `handle`, which checks the permission before doing anything.
@Observable
@MainActor
final class ExtensionHost: Identifiable {
    struct PageState: Equatable { var title: String; var icon: String; var visible: Bool }
    struct ButtonState: Equatable { var title: String; var icon: String; var visible: Bool; var active = false }
    struct LogLine: Identifiable { let id = UUID(); let date = Date(); let level: String; let text: String }

    let package: ExtensionPackage
    var manifest: ExtensionManifest { package.manifest }
    nonisolated let id: String

    // What the extension adds to the app, as its script last set it.
    private(set) var pages: [String: PageState] = [:]
    private(set) var buttons: [String: ButtonState] = [:]
    private(set) var hiddenSections: Set<String> = []
    private(set) var glow: [Color]?
    private(set) var logs: [LogLine] = []

    @ObservationIgnored private(set) var granted: Set<ExtensionPermission>
    @ObservationIgnored private let data: ExtensionData
    @ObservationIgnored private let network: ExtensionNetwork
    @ObservationIgnored private var worker: ExtensionWorker?
    @ObservationIgnored private var clients: [Int: WeakClient] = [:]
    @ObservationIgnored private var state: [String: Any] = [:]
    /// Songs, albums… already given to the scripts, by id: they only hand ids back.
    @ObservationIgnored private var known: [String: Item] = [:]
    @ObservationIgnored private var calls: [String: (client: Int, id: Any)] = [:]
    /// Pages on screen: the same one can be both in its tab and opened from the library.
    @ObservationIgnored private var openPages: [String: Int] = [:]
    @ObservationIgnored private var levelTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var budget = (second: 0, used: 0)
    @ObservationIgnored private let sideloaded: Bool

    private static var lastClientId = 0
    static func newClientId() -> Int {
        lastClientId += 1
        return lastClientId
    }

    private final class WeakClient {
        weak var client: ExtensionClient?
        init(_ client: ExtensionClient) { self.client = client }
    }

    init(package: ExtensionPackage, record: ExtensionRecord) {
        self.package = package
        id = package.manifest.id
        sideloaded = record.source != nil
        granted = Set(package.manifest.knownPermissions).subtracting(record.refused.compactMap(ExtensionPermission.init(rawValue:)))
        data = ExtensionData(id: package.manifest.id)
        network = ExtensionNetwork(name: package.manifest.name, version: package.manifest.version)
        network.rules = Self.rules(package.manifest, record)
        for page in manifest.contributes?.pages ?? [] {
            pages[page.id] = PageState(title: page.title, icon: page.icon ?? "puzzlepiece.extension", visible: page.visible ?? true)
        }
        for button in manifest.contributes?.playerButtons ?? [] {
            buttons[button.id] = ButtonState(title: button.title, icon: button.icon, visible: button.visible ?? true)
        }
        hiddenSections = Set((manifest.contributes?.sections ?? []).filter { $0.visible == false }.map(\.id))
    }

    private static func rules(_ manifest: ExtensionManifest, _ record: ExtensionRecord) -> [String] {
        (manifest.hosts ?? []).filter { !record.refused.contains("host:" + $0) } + record.hosts
    }

    /// The user gave or took back a permission.
    func apply(_ record: ExtensionRecord) {
        granted = Set(manifest.knownPermissions).subtracting(record.refused.compactMap(ExtensionPermission.init(rawValue:)))
        network.rules = Self.rules(manifest, record)
        if !granted.contains(.audioLevels) { for id in Array(levelTasks.keys) { stopLevels(id) } }
        if granted.contains(.playerRead) { playerChanged() }
    }

    // MARK: - Lifecycle

    func start() {
        network.onChannel = { [weak self] id, event in
            guard let self else { return }
            var event = event
            event["id"] = id
            // "b12-1", "p15-3": the client that opened it.
            let client = id.dropFirst().prefix { $0 != "-" }
            self.send("channel", event, to: Int(client))
        }
        network.onServices = { [weak self] type, names in
            self?.send("services", ["type": type, "services": names.map { ["name": $0] }])
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .sonalexPlayerChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.playerChanged() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.send("active", true) }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.send("active", false) }
        })
        guard let file = manifest.background, let source = package.text(file) else { return }
        let clientId = Self.newClientId()
        let worker = ExtensionWorker(clientId: clientId, name: id) { [weak self] message in
            Task { @MainActor in self?.receive(message, from: clientId) }
        }
        self.worker = worker
        clients[clientId] = WeakClient(worker)
        worker.start(prelude: ExtensionScript.prelude(info: info(kind: "background", client: clientId), post: "__post", timer: "__timer"),
                     source: source, file: file, inspectable: sideloaded)
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        worker?.stop()
        worker = nil
        for id in Array(levelTasks.keys) { stopLevels(id) }
        network.stop()
        clients = [:]
        glow = nil
    }

    /// Stuck in an endless loop for that long (see `ExtensionStore.watch`).
    var busySeconds: TimeInterval { worker?.busySeconds() ?? 0 }

    func networkChanged(online: Bool, wifi: Bool) {
        network.networkChanged()
        send("network", ["online": online, "wifi": wifi])
    }

    // MARK: - Clients

    /// What a script knows at its first line.
    func info(kind: String, client: Int, item: Item? = nil) -> [String: Any] {
        var info: [String: Any] = [
            "id": id, "name": manifest.name, "version": manifest.version, "api": sonalexExtensionAPI,
            "appVersion": AppInfo.version, "platform": ExtensionStore.platform, "kind": kind, "client": client,
            "language": Locale.preferredLanguages.first ?? "en", "device": UIDevice.current.model, "state": state,
        ]
        // The page was opened about this item: seeing it goes with being there.
        if let item { info["item"] = describe(item) }
        return info
    }

    func connect(_ client: ExtensionClient) { clients[client.clientId] = WeakClient(client) }

    func disconnect(_ clientId: Int) {
        guard clients.removeValue(forKey: clientId) != nil else { return }
        stopLevels(clientId)
        network.close(prefix: "p\(clientId)-")
    }

    /// On screen or not: a page stays loaded behind its tab.
    func pageVisible(_ page: String, _ visible: Bool) {
        let before = openPages[page] ?? 0
        let now = max(0, before + (visible ? 1 : -1))
        openPages[page] = now
        if before == 0, now == 1 { send("pageOpen", ["id": page]) }
        if before == 1, now == 0 { send("pageClose", ["id": page]) }
    }

    func send(_ event: String, _ value: Any, to client: Int? = nil, except: Int? = nil) {
        let message = Self.encode(["ev": event, "v": value])
        for (id, box) in clients where (client == nil || client == id) && id != except {
            box.client?.deliver(message)
        }
    }

    private static func encode(_ value: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value) else {
            return "{\"ev\":\"error\",\"v\":null}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Messages

    func receive(_ json: String, from clientId: Int) {
        guard clients[clientId] != nil,
              let message = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let method = message["m"] as? String else { return }
        let args = message["a"] as? [String: Any] ?? [:]
        // A runaway script can't drown the app.
        let now = Int(Date().timeIntervalSince1970)
        if budget.second != now { budget = (now, 0) }
        budget.used += 1
        guard let call = message["id"] else {
            if method == "log", budget.used < 400 { log(args["level"] as? String ?? "log", args["text"] as? String ?? "") }
            return
        }
        guard budget.used < 1000 else {
            reply(clientId, call, error: ExtensionError("Too many calls.", code: "busy"))
            return
        }
        if method == "runtime.call" {
            // Answered later by the background script.
            guard let worker, clientId != worker.clientId else {
                reply(clientId, call, error: ExtensionError("This extension has no background script to call."))
                return
            }
            let token = UUID().uuidString
            calls[token] = (clientId, call)
            send("call", ["token": token, "name": args["name"] as? String ?? "", "args": args["args"] as? [Any] ?? []], to: worker.clientId)
            return
        }
        Task {
            do {
                reply(clientId, call, value: try await handle(method, args, from: clientId))
            } catch {
                reply(clientId, call, error: error)
            }
        }
    }

    private func reply(_ client: Int, _ call: Any, value: Any?) {
        clients[client]?.client?.deliver(Self.encode(["r": call, "v": value ?? NSNull()]))
    }

    private func reply(_ client: Int, _ call: Any, error: Error) {
        var message: [String: Any] = ["r": call, "e": error.localizedDescription]
        if let code = (error as? ExtensionError)?.code { message["c"] = code }
        clients[client]?.client?.deliver(Self.encode(message))
    }

    func log(_ level: String, _ text: String) {
        logs.append(LogLine(level: level, text: String(text.prefix(4000))))
        if logs.count > 200 { logs.removeFirst(logs.count - 200) }
    }

    private func need(_ permission: ExtensionPermission) throws {
        guard granted.contains(permission) else {
            throw ExtensionError("\(manifest.name) doesn’t have the “\(permission.rawValue)” permission.", code: "permission")
        }
    }

    // MARK: - What scripts can ask

    private func handle(_ method: String, _ args: [String: Any], from client: Int) async throws -> Any? {
        let player = PlayerManager.shared
        let api = JellyfinClient.shared
        switch method {

        // Player
        case "player.get":
            try need(.playerRead)
            return playerState()
        case "player.queue":
            try need(.playerRead)
            return player.upcoming.prefix(100).map { describe($0.track) }
        case "player.artwork":
            try need(.playerRead)
            return await artwork(player.current, size: args["size"] as? Double)
        case "player.command":
            try need(.playerControl)
            command(args)
            return nil
        case "player.playItems":
            try need(.playerControl)
            let tracks = try await tracks(args)
            guard !tracks.isEmpty else { throw ExtensionError("Nothing to play.") }
            player.play(tracks, startAt: min(max(args["startAt"] as? Int ?? 0, 0), tracks.count - 1),
                        shuffle: args["shuffle"] as? Bool, source: args["title"] as? String ?? manifest.name)
            return nil
        case "player.enqueue":
            try need(.playerControl)
            let tracks = try await tracks(args)
            if args["next"] as? Bool == true { player.playNext(tracks) } else { player.addToQueue(tracks) }
            return nil

        // Library
        case "library.search":
            try need(.libraryRead)
            let r = try await api.search(args["text"] as? String ?? "")
            return ["songs": r.songs.map(describe), "albums": r.albums.map(describe),
                    "artists": r.artists.map(describe), "playlists": r.playlists.map(describe)]
        case "library.list":
            try need(.libraryRead)
            return try await list(args)
        case "library.get":
            try need(.libraryRead)
            return describe(try await item(args["id"]))
        case "library.tracks":
            try need(.libraryRead)
            return try await api.tracks(for: try await item(args["id"])).map(describe)
        case "library.lyrics":
            try need(.libraryRead)
            let lines = try await api.lyrics(try Self.itemId(args["id"])) ?? []
            return lines.map { line -> [String: Any] in
                ["text": line.text ?? "", "start": line.start.map { Double($0) / 10_000_000 } ?? NSNull()]
            }
        case "library.artwork":
            try need(.libraryRead)
            return await artwork(try await item(args["id"]), size: args["size"] as? Double)
        case "library.setFavorite":
            try need(.libraryWrite)
            let item = try await item(args["id"])
            let favorite = args["favorite"] as? Bool ?? true
            if FavoritesStore.shared.isFavorite(item) != favorite { FavoritesStore.shared.toggle(item) }
            return nil
        case "library.createPlaylist":
            try need(.libraryWrite)
            guard let name = args["name"] as? String, !name.isEmpty else { throw ExtensionError("A playlist needs a name.") }
            return try await api.createPlaylist(name: name, ids: try Self.itemIds(args["ids"]))
        case "library.addToPlaylist":
            try need(.libraryWrite)
            try await api.addToPlaylist(try Self.itemId(args["playlistId"]), ids: try Self.itemIds(args["ids"]))
            return nil

        // Sound
        case "audio.levels":
            if args["on"] as? Bool == true {
                try need(.audioLevels)
                startLevels(client, fps: args["fps"] as? Double ?? 30)
            } else {
                stopLevels(client)
            }
            return nil
        case "audio.pipe":
            try need(.audioStream)
            try network.pipe(id: try channel(args, client), args)
            return nil
        case "audio.stopPipe":
            network.stopPipe(id: try channel(args, client))
            return nil

        // Network
        case "net.fetch": return try await network.fetch(args)
        case "net.events":
            try network.openStream(id: try channel(args, client), args)
            return nil
        case "net.socket":
            try network.openSocket(id: try channel(args, client), args)
            return nil
        case "net.send":
            try await network.send(id: try channel(args, client), args)
            return nil
        case "net.close":
            network.close(id: try channel(args, client))
            return nil
        case "net.hasHost":
            guard let url = (args["url"] as? String).flatMap(URL.init(string:)) else { return false }
            return ExtensionHosts.allows(url, rules: network.rules)
        case "net.requestHost": return try await requestHost(args)
        case "net.browse":
            let type = try service(args)
            network.browse(type: type, on: args["on"] as? Bool ?? true)
            return nil
        case "net.resolve":
            return await network.resolve(type: try service(args), name: args["name"] as? String ?? "")

        // Its own data
        case "storage.get": return data.value(try key(args))
        case "storage.set":
            try data.set(try key(args), args["value"])
            return nil
        case "secrets.get": return data.secret(try key(args))
        case "secrets.set":
            data.setSecret(try key(args), args["value"] as? String)
            return nil
        case "settings.get": return settings()
        case "settings.set":
            setSetting(try key(args), args["value"] ?? NSNull())
            return nil

        // Interface
        case "ui.setPage", "ui.setButton", "ui.setSection": return try setContribution(method, args)
        case "ui.glow":
            // No colors: the cover's.
            let colors = (args["colors"] as? [String] ?? []).prefix(12).compactMap { Color(extensionHex: $0) }
            glow = args["on"] as? Bool == true ? Array(colors) : nil
            return nil
        case "ui.toast":
            ToastCenter.shared.show(String((args["text"] as? String ?? "").prefix(200)),
                                    systemImage: args["icon"] as? String ?? manifest.icon?.symbol ?? "puzzlepiece.extension")
            return nil
        case "ui.haptic":
            haptic(args["kind"] as? String ?? "light")
            return nil
        case "ui.confirm": return await ExtensionDialogs.confirm(manifest.name, args)
        case "ui.prompt": return await ExtensionDialogs.prompt(manifest.name, args)
        case "ui.openPage":
            guard let page = args["id"] as? String, pages[page] != nil else { throw ExtensionError("There’s no such page.") }
            AppRouter.shared.open(.extensionPage(extension: id, page: page))
            return nil
        case "ui.open":
            try await open(args)
            return nil
        case "ui.openURL":
            guard let url = (args["url"] as? String).flatMap(URL.init(string:)) else { throw ExtensionError("This address isn’t valid.") }
            return try await openInBrowser(url)

        // Between its scripts
        case "runtime.send":
            send("message", args["message"] ?? NSNull(), except: client)
            return nil
        case "runtime.reply":
            guard client == worker?.clientId, let token = args["token"] as? String, let call = calls.removeValue(forKey: token) else { return nil }
            if let error = args["error"] as? String {
                reply(call.client, call.id, error: ExtensionError(error))
            } else {
                reply(call.client, call.id, value: args["value"])
            }
            return nil
        case "state.set":
            let patch = args["patch"] as? [String: Any] ?? [:]
            state.merge(patch) { _, new in new }
            send("state", patch, except: client)
            return nil
        case "page.height":
            (clients[client]?.client as? ExtensionPageController)?.setHeight(args["height"] as? Double ?? 0)
            return nil
        default:
            throw ExtensionError("“\(method)” doesn’t exist in this version of Sonalex.", code: "unknown")
        }
    }

    // MARK: - Arguments

    /// A connection belongs to the script that opened it.
    private func channel(_ args: [String: Any], _ client: Int) throws -> String {
        guard let id = args["id"] as? String, id.hasPrefix("b\(client)-") || id.hasPrefix("p\(client)-") else {
            throw ExtensionError("This connection doesn’t exist.")
        }
        return id
    }

    private func key(_ args: [String: Any]) throws -> String {
        guard let key = args["key"] as? String, !key.isEmpty, key.count <= 200 else { throw ExtensionError("A key is missing.") }
        return key
    }

    private func service(_ args: [String: Any]) throws -> String {
        guard let type = args["type"] as? String, (manifest.bonjour ?? []).contains(type) else {
            throw ExtensionError("This service isn’t in the manifest (“bonjour”).", code: "permission")
        }
        return type
    }

    /// Ids end up in addresses on the user's server: only what ids are made of.
    private static func itemId(_ value: Any?) throws -> String {
        guard let id = value as? String, id.wholeMatch(of: #/[A-Za-z0-9_-]{1,64}/#) != nil else { throw ExtensionError("This id isn’t valid.") }
        return id
    }

    private static func itemIds(_ value: Any?) throws -> [String] { try (value as? [Any] ?? []).prefix(1000).map(itemId) }

    private func item(_ value: Any?) async throws -> Item {
        if let id = value as? String, let item = known[id] { return item }
        let item = try await JellyfinClient.shared.item(try Self.itemId(value))
        known[item.id] = item
        return item
    }

    private func tracks(_ args: [String: Any]) async throws -> [Item] {
        var tracks: [Item] = []
        for id in (args["ids"] as? [Any] ?? []).prefix(500) {
            tracks += try await JellyfinClient.shared.tracks(for: try await item(id))
        }
        return tracks
    }

    /// A song, album, artist or playlist as the scripts see it: never an address of the server.
    func describe(_ item: Item) -> [String: Any] {
        if known.count > 5000 { known.removeAll() }
        known[item.id] = item
        let type = switch item.type {
        case ItemKind.song: "song"
        case ItemKind.album: "album"
        case ItemKind.artist: "artist"
        case ItemKind.playlist: "playlist"
        case ItemKind.genre: "genre"
        default: "other"
        }
        var d: [String: Any] = [
            "id": item.id, "type": type, "title": item.title, "artist": item.artistLine,
            "artists": (item.artistItems ?? item.albumArtists ?? []).map { ["id": $0.id, "name": $0.name ?? ""] },
            "favorite": FavoritesStore.shared.isFavorite(item), "online": item.isExternal,
        ]
        if item.isSong {
            d["duration"] = item.duration
            d["album"] = ["id": item.albumId ?? "", "title": item.album ?? ""]
        }
        if let year = item.year { d["year"] = year }
        if let genres = item.genres { d["genres"] = genres }
        if let plays = item.userData?.playCount { d["plays"] = plays }
        if let track = item.indexNumber { d["track"] = track }
        if let count = item.childCount { d["count"] = count }
        return d
    }

    // MARK: - Player

    private func playerState() -> [String: Any] {
        let p = PlayerManager.shared
        let mode = switch p.repeatMode { case .off: "off"; case .all: "all"; case .one: "one" }
        return ["track": p.current.map(describe) ?? NSNull(), "playing": p.isPlaying, "buffering": p.isBuffering,
                "position": p.currentTime, "duration": p.duration, "shuffle": p.shuffle, "repeat": mode,
                "volume": p.controlledVolume, "remote": p.isRemote, "source": p.sourceName ?? NSNull()]
    }

    private func playerChanged() {
        guard granted.contains(.playerRead), !clients.isEmpty else { return }
        send("player", playerState())
    }

    private func command(_ args: [String: Any]) {
        let p = PlayerManager.shared
        let value = args["value"] as? Double
        switch args["do"] as? String {
        case "play": p.play()
        case "pause": p.pause()
        case "toggle": p.togglePlayPause()
        case "next": p.next()
        case "previous": p.previous()
        case "seek": if let value, value.isFinite { p.seek(to: value) }
        case "volume": if let value { p.setVolume(min(max(value, 0), 1)) }
        case "shuffle": if p.shuffle != (value == 1) { p.toggleShuffle() }
        case "repeat": p.setRepeat(args["mode"] as? String == "one" ? .one : args["mode"] as? String == "all" ? .all : .off)
        default: break
        }
    }

    /// A cover as a `data:` URL: the scripts never get the server's address nor its token.
    private func artwork(_ item: Item?, size: Double?) async -> Any? {
        let side = min(max(size ?? 300, 32), 1000)
        guard let item, let url = JellyfinClient.shared.artURL(item, points: side / 3),
              let image = await ImageCache.shared.image(for: url) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let area = CGSize(width: side, height: side)
        let jpeg = UIGraphicsImageRenderer(size: area, format: format)
            .jpegData(withCompressionQuality: 0.8) { _ in image.draw(in: CGRect(origin: .zero, size: area)) }
        return "data:image/jpeg;base64," + jpeg.base64EncodedString()
    }

    private func list(_ args: [String: Any]) async throws -> [[String: Any]] {
        let types = ["song": "Audio", "album": "MusicAlbum", "artist": "MusicArtist", "playlist": "Playlist", "genre": "MusicGenre"]
        let sorts = ["name": "SortName", "added": "DateCreated,SortName", "played": "DatePlayed,SortName",
                     "plays": "PlayCount,SortName", "year": "ProductionYear,SortName", "random": "Random"]
        guard let type = types[args["type"] as? String ?? "song"] else { throw ExtensionError("This type doesn’t exist.") }
        let sort = args["sort"] as? String ?? "name"
        var q = ["IncludeItemTypes": type, "SortBy": sorts[sort] ?? "SortName",
                 "SortOrder": args["descending"] as? Bool ?? (sort != "name") ? "Descending" : "Ascending",
                 "Limit": "\(min(max(args["limit"] as? Int ?? 50, 1), 500))", "StartIndex": "\(max(args["offset"] as? Int ?? 0, 0))"]
        if args["favorites"] as? Bool == true { q["Filters"] = "IsFavorite" }
        if let artist = args["artistId"] { q["ArtistIds"] = try Self.itemId(artist) }
        if let genre = args["genreId"] { q["GenreIds"] = try Self.itemId(genre) }
        if let album = args["albumId"] { q["AlbumIds"] = try Self.itemId(album) }
        let items = type == "MusicArtist"
            ? try await JellyfinClient.shared.albumArtists(q.filter { $0.key != "IncludeItemTypes" })
            : try await JellyfinClient.shared.items(q)
        return items.map(describe)
    }

    // MARK: - Sound

    private func startLevels(_ client: Int, fps: Double) {
        stopLevels(client)
        let pause = 1000 / min(max(fps, 1), 60)
        levelTasks[client] = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(Int(pause)))
                guard let self, !Task.isCancelled else { return }
                let delay = EqualizerBars.outputDelay
                guard let bands = AudioSink.shared.bands(localDelay: delay) else { continue }
                let round = { (v: Double) in (v * 1000).rounded() / 1000 }
                let meter = AudioSink.shared.meter()
                self.send("levels", ["bands": bands.map(round), "level": round(meter.0), "bass": round(meter.1),
                                     "spectrum": (AudioSink.shared.spectrum(localDelay: delay) ?? []).map(round)], to: client)
            }
        }
    }

    private func stopLevels(_ client: Int) { levelTasks.removeValue(forKey: client)?.cancel() }

    // MARK: - Network

    /// "Allow X to connect to…?", remembered when accepted.
    private func requestHost(_ args: [String: Any]) async throws -> Bool {
        guard let url = (args["url"] as? String).flatMap(URL.init(string:)), let origin = ExtensionHosts.origin(of: url) else {
            throw ExtensionError("This address isn’t valid.")
        }
        if ExtensionHosts.allows(url, rules: network.rules) { return true }
        guard (manifest.hosts ?? []).contains("ask"), network.rules.contains("ask") else {
            throw ExtensionError("The manifest doesn’t have the “ask” host.", code: "permission")
        }
        guard await ExtensionDialogs.allow("Let \(manifest.name) connect to \(url.host() ?? origin)?",
                                           "It will be able to send and receive data there.\n\(origin)") else { return false }
        ExtensionStore.shared.allow(host: origin, for: id)
        return true
    }

    /// An address holds data too: one the extension may not reach by itself opens only if the user
    /// agrees, having read it.
    @discardableResult
    func openInBrowser(_ url: URL) async throws -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw ExtensionError("Only web addresses can be opened.") }
        guard UIApplication.shared.applicationState == .active else { throw ExtensionError("The app isn’t on screen.") }
        if !ExtensionHosts.allows(url, rules: network.rules) {
            guard await ExtensionDialogs.allow("Open \(url.host() ?? "this page") in the browser?",
                                               "\(manifest.name) asks for it.\n\(url.absoluteString.prefix(300))") else { return false }
        }
        return await UIApplication.shared.open(url)
    }

    // MARK: - Interface

    private func setContribution(_ method: String, _ args: [String: Any]) throws -> Any? {
        guard let target = args["id"] as? String else { throw ExtensionError("An id is missing.") }
        switch method {
        case "ui.setPage":
            guard var page = pages[target] else { throw ExtensionError("There’s no such page.") }
            if let title = args["title"] as? String { page.title = String(title.prefix(40)) }
            if let icon = args["icon"] as? String { page.icon = icon }
            if let visible = args["visible"] as? Bool { page.visible = visible }
            if pages[target] != page { pages[target] = page }
        case "ui.setButton":
            guard var button = buttons[target], let declared = manifest.contributes?.playerButtons?.first(where: { $0.id == target }) else {
                throw ExtensionError("There’s no such button.")
            }
            if let active = args["active"] as? Bool {
                button.active = active
                button.icon = active ? declared.activeIcon ?? declared.icon : declared.icon
            }
            if let title = args["title"] as? String { button.title = String(title.prefix(40)) }
            if let icon = args["icon"] as? String { button.icon = icon }
            if let visible = args["visible"] as? Bool { button.visible = visible }
            if buttons[target] != button { buttons[target] = button }
        default:
            if let visible = args["visible"] as? Bool {
                if visible { hiddenSections.remove(target) } else { hiddenSections.insert(target) }
            }
        }
        return nil
    }

    private func haptic(_ kind: String) {
        switch kind {
        case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
        case "warning": UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case "error": UINotificationFeedbackGenerator().notificationOccurred(.error)
        case "selection": UISelectionFeedbackGenerator().selectionChanged()
        case "medium": UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case "heavy": UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        default: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    /// Opens the app's own page about something.
    private func open(_ args: [String: Any]) async throws {
        let item: Item
        if let id = args["id"] as? String {
            item = try await self.item(id)
        } else if let name = args["artist"] as? String, ServerFeatures.shared.online {
            AppRouter.shared.open(.onlineArtist(id: "name:" + name, name: name))
            return
        } else {
            throw ExtensionError("An id is missing.")
        }
        switch item.type {
        case ItemKind.album: AppRouter.shared.open(.album(item))
        case ItemKind.artist: AppRouter.shared.open(.artist(item))
        case ItemKind.playlist: AppRouter.shared.open(.playlist(item))
        case ItemKind.genre: AppRouter.shared.open(.genre(item))
        default: if let route = item.albumRoute { AppRouter.shared.open(route) }
        }
    }

    func tapped(button: String) { send("button", ["id": button]) }

    func tapped(menuItem: String, item: Item) { send("menu", ["id": menuItem, "item": describe(item)]) }

    // MARK: - Settings (the form of the manifest, drawn by the app)

    func settings() -> [String: Any] {
        var values: [String: Any] = [:]
        for setting in manifest.contributes?.settings ?? [] {
            values[setting.key] = setting.type == "secret"
                ? data.secret("setting." + setting.key) ?? ""
                : data.value("setting." + setting.key) ?? setting.value?.any ?? NSNull()
        }
        return values
    }

    func setSetting(_ key: String, _ value: Any) {
        guard let setting = manifest.contributes?.settings?.first(where: { $0.key == key }) else { return }
        if setting.type == "secret" {
            data.setSecret("setting." + key, value as? String)
        } else {
            try? data.set("setting." + key, value)
        }
        send("settings", settings())
    }
}

extension Color {
    /// "#7c5cff"
    init?(extensionHex hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let v = UInt32(text, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}

// MARK: - Dialogs

/// Questions asked for an extension: always with its name, above whatever is on screen.
@MainActor
enum ExtensionDialogs {
    private static var top: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.windows.first { $0.isKeyWindow }
        var controller = window?.rootViewController
        while let next = controller?.presentedViewController, !next.isBeingDismissed { controller = next }
        return controller is UIAlertController ? nil : controller
    }

    static func allow(_ title: String, _ message: String) async -> Bool {
        await ask(title, message, ok: "Allow", cancel: "Don’t Allow", destructive: false, field: nil) != nil
    }

    static func confirm(_ name: String, _ args: [String: Any]) async -> Bool {
        await ask(text(args["title"]) ?? name, message(name, args), ok: text(args["ok"]) ?? "OK", cancel: text(args["cancel"]) ?? "Cancel",
                  destructive: args["destructive"] as? Bool ?? false, field: nil) != nil
    }

    static func prompt(_ name: String, _ args: [String: Any]) async -> String? {
        await ask(text(args["title"]) ?? name, message(name, args), ok: text(args["ok"]) ?? "OK", cancel: text(args["cancel"]) ?? "Cancel",
                  destructive: false, field: (text(args["placeholder"]) ?? "", text(args["value"]) ?? ""))
    }

    private static func text(_ value: Any?) -> String? { (value as? String).map { String($0.prefix(300)) } }

    /// Says who is asking: an extension must not pass for the app.
    private static func message(_ name: String, _ args: [String: Any]) -> String {
        [text(args["message"]), "Extension: \(name)"].compactMap { $0 }.joined(separator: "\n\n")
    }

    private static func ask(_ title: String, _ message: String, ok: String, cancel: String, destructive: Bool,
                            field: (placeholder: String, value: String)?) async -> String? {
        guard let top else { return nil }
        return await withCheckedContinuation { done in
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            if let field {
                alert.addTextField {
                    $0.placeholder = field.placeholder
                    $0.text = field.value
                    $0.autocapitalizationType = .none
                    $0.autocorrectionType = .no
                }
            }
            alert.addAction(UIAlertAction(title: cancel, style: .cancel) { _ in done.resume(returning: nil) })
            alert.addAction(UIAlertAction(title: ok, style: destructive ? .destructive : .default) { _ in
                done.resume(returning: alert.textFields?.first?.text ?? "")
            })
            top.present(alert, animated: true)
        }
    }
}
