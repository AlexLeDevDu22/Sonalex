import CoreImage
import Foundation
import UIKit
import WidgetKit

/// Feeds the widgets (SonalexWidgets): what plays now, the song of the moment, the songs on repeat
/// and the artist of the day — as files in the App Group — and runs their buttons.
@MainActor
final class WidgetPublisher {
    static let shared = WidgetPublisher()

    private var pending: Task<Void, Never>?
    private var shown: WidgetNowPlaying?
    private var started = false

    /// Called when the app starts, in the background too (a widget's button).
    func start() {
        guard !started else { return }
        started = true
        shown = WidgetStore.readNow()
        WidgetCommands.run = { command in await WidgetPublisher.shared.run(command) }
    }

    // MARK: Now playing

    /// Something may have changed in the player. Cheap: grouped, and the widgets are only redrawn
    /// when what they show really changed (their progress moves by itself).
    func refresh() {
        guard WidgetStore.directory != nil, pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            self?.pending = nil
            await self?.publishNow()
        }
    }

    private func publishNow() async {
        let player = PlayerManager.shared
        guard let track = player.current else {
            guard shown != nil else { return }
            shown = nil
            WidgetStore.write(now: nil)
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetKinds.nowPlaying)
            return
        }
        let picture = await self.picture(for: track)
        guard player.current?.id == track.id else { return refresh() }  // skipped meanwhile
        let connect = ConnectManager.shared
        let device = connect.isRemote ? connect.activeDevice : nil
        let now = WidgetNowPlaying(
            song: WidgetSong(id: track.id, title: track.title, artist: track.artistLine, picture: picture),
            isPlaying: player.isPlaying, elapsed: player.currentTime,
            duration: player.duration > 0 ? player.duration : track.duration, updatedAt: Date(),
            isFavorite: FavoritesStore.shared.isFavorite(track),
            device: device?.name, deviceSymbol: device?.systemImage)
        guard differs(now, from: shown) else { return }
        shown = now
        WidgetStore.write(now: now)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetKinds.nowPlaying)
        refreshHome()
    }

    private func differs(_ a: WidgetNowPlaying, from old: WidgetNowPlaying?) -> Bool {
        guard let b = old else { return true }
        guard a.song == b.song, a.isPlaying == b.isPlaying, a.isFavorite == b.isFavorite, a.device == b.device,
              abs(a.duration - b.duration) < 1.5 else { return true }
        // A seek, or a wait for the network: the widget's own progress is off.
        let expected = b.isPlaying ? b.elapsed + a.updatedAt.timeIntervalSince(b.updatedAt) : b.elapsed
        return abs(a.elapsed - expected) > 2.5
    }

    // MARK: Moment, On Repeat, artist of the day

    /// The songs behind the widgets, to play them from a button (the app may just have started).
    private struct Playable: Codable {
        var moment: Item?
        var top: [Item] = []
        var artist: OnlineArtist?

        private enum CodingKeys: String, CodingKey { case moment, top, artistId, artistName }

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            moment = try c.decodeIfPresent(Item.self, forKey: .moment)
            top = try c.decodeIfPresent([Item].self, forKey: .top) ?? []
            if let id = try c.decodeIfPresent(String.self, forKey: .artistId) {
                artist = OnlineArtist(id: id, name: try c.decodeIfPresent(String.self, forKey: .artistName) ?? "")
            }
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(moment, forKey: .moment)
            try c.encode(top, forKey: .top)
            try c.encodeIfPresent(artist?.id, forKey: .artistId)
            try c.encodeIfPresent(artist?.name, forKey: .artistName)
        }
    }

    private static let playableKey = "widgets.playable"
    private lazy var playable: Playable = UserDefaults.standard.data(forKey: Self.playableKey)
        .flatMap { try? JSONDecoder().decode(Playable.self, from: $0) } ?? Playable()
    private var homeTask: Task<Void, Never>?
    private var homeAt = Date.distantPast

    private struct Top: Decodable {
        struct Song: Decodable { var itemId: String; var plays: Int }
        var days: Int
        var songs: [Song]
        var moment: Song?
    }

    /// At most every 15 minutes (`force`: when the app opens).
    func refreshHome(force: Bool = false) {
        guard WidgetStore.directory != nil, SessionStore.shared.session != nil, homeTask == nil,
              Date().timeIntervalSince(homeAt) > (force ? 60 : 900) else { return }
        homeAt = Date()
        homeTask = Task { [weak self] in
            await self?.publishHome()
            self?.homeTask = nil
        }
    }

    private func publishHome() async {
        let userId = SessionStore.shared.session?.userId
        let old = WidgetStore.readHome() ?? WidgetHome()
        var home = old
        var songs = playable

        // Every device's listening when the server knows it, else what was played on this one.
        let local = MomentFavorite.shared
        var ranked: [(item: Item, plays: Int)] = []
        var moment: (item: Item, plays: Int)? = local.current.map { (item: $0, plays: local.weekCount) }
        home.days = 7
        if ServerFeatures.shared.accounts, let top: Top = try? await SonalexAPI.shared.fetch("/api/me/top") {
            let ids = top.songs.map(\.itemId) + (top.moment.map { [$0.itemId] } ?? [])
            guard !ids.isEmpty else { return await publishArtist(home, songs, old: old, userId: userId) }
            guard let items = try? await JellyfinClient.shared.items(["Ids": ids.joined(separator: ",")]) else { return }
            let byId = Dictionary(items.map { (Self.plain($0.id), $0) }, uniquingKeysWith: { a, _ in a })
            ranked = top.songs.compactMap { s -> (item: Item, plays: Int)? in
                byId[Self.plain(s.itemId)].map { (item: $0, plays: s.plays) }
            }
            home.days = top.days
            if let m = top.moment, let item = byId[Self.plain(m.itemId)] { moment = (item: item, plays: m.plays) }
        } else {
            ranked = local.top(limit: 10)
        }
        songs.top = ranked.prefix(5).map(\.item)
        home.top = []
        for r in ranked.prefix(5) { home.top.append(await song(r.item, plays: r.plays)) }
        songs.moment = moment?.item
        home.moment = nil
        if let moment { home.moment = await song(moment.item, plays: moment.plays) }
        await publishArtist(home, songs, old: old, userId: userId)
    }

    private func publishArtist(_ base: WidgetHome, _ basePlayable: Playable, old: WidgetHome, userId: String?) async {
        var home = base
        var songs = basePlayable
        if ServerFeatures.shared.online, let artist = (try? await SonalexAPI.shared.daily())?.artist {
            let picture = await self.picture(artist.image.flatMap(URL.init(string:)))
            home.artist = WidgetArtist(id: artist.id, name: artist.name, genre: artist.genres?.first?.capitalized,
                                       picture: picture)
            songs.artist = artist
        }
        // Signed out (or someone else signed in) while it loaded: not theirs to show.
        guard let userId, SessionStore.shared.session?.userId == userId else { return }
        playable = songs
        UserDefaults.standard.set(try? JSONEncoder().encode(songs), forKey: Self.playableKey)
        guard home != old else { return }
        WidgetStore.write(home: home)
        cleanPictures(home)
        for kind in [WidgetKinds.moment, WidgetKinds.onRepeat, WidgetKinds.artist] {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
    }

    /// Jellyfin ids come with or without dashes.
    private static func plain(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }

    private func song(_ item: Item, plays: Int) async -> WidgetSong {
        WidgetSong(id: item.id, title: item.title, artist: item.artistLine, picture: await picture(for: item), plays: plays)
    }

    /// Signed out: nothing of the account stays in the widgets.
    func reset() {
        homeTask?.cancel()
        homeTask = nil
        homeAt = .distantPast
        shown = nil
        playable = Playable()
        UserDefaults.standard.removeObject(forKey: Self.playableKey)
        guard WidgetStore.directory != nil else { return }
        WidgetStore.write(now: nil)
        WidgetStore.write(home: nil)
        pictures = [:]
        if let dir = WidgetStore.pictures {
            for file in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                try? FileManager.default.removeItem(at: file)
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: Buttons

    private func run(_ command: String) async {
        guard SessionStore.shared.session != nil else { return }
        let player = PlayerManager.shared
        let wasPlaying = player.isPlaying
        let before = player.current?.id
        let parts = command.split(separator: ":", maxSplits: 1).map(String.init)
        var done: () -> Bool = { true }
        switch parts.first ?? "" {
        case "playpause":
            player.togglePlayPause()
            done = { player.isPlaying != wasPlaying }
        case "next":
            player.next()
            done = { player.current?.id != before }
        case "previous":
            player.previous()
        case "favorite":
            if let track = player.current { FavoritesStore.shared.toggle(track) }
        case "moment":
            guard let song = playable.moment else { return }
            start([song], at: 0, source: "Your Song of the Moment", autoplay: true)
            done = { player.isPlaying }
        case "top":
            guard let i = parts.last.flatMap(Int.init), playable.top.indices.contains(i) else { return }
            start(playable.top, at: i, source: "On Repeat", autoplay: true)
            done = { player.isPlaying }
        case "artist":
            guard let artist = playable.artist else { return }
            guard let tracks = try? await SonalexAPI.shared.artistTracks(artist.id), !tracks.isEmpty else { return }
            player.play(tracks.prefix(60).map(\.item), shuffle: false, source: artist.name)
            done = { player.isPlaying }
        default:
            return
        }
        // The widget is redrawn when this returns: leave the player the time to get there (and the
        // app, started in the background just for this, the time to make sound).
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(100))
            if done() { break }
        }
        await publishNow()
    }

    private func start(_ songs: [Item], at index: Int, source: String, autoplay: Bool) {
        let player = PlayerManager.shared
        // Already the current song: go on with it (the button shows "play", it never pauses).
        if player.current?.id == songs[index].id {
            if !player.isPlaying { player.togglePlayPause() }
            return
        }
        player.play(songs, startAt: index, shuffle: false, source: source, autoplay: autoplay)
    }

    // MARK: Pictures

    /// By cover URL, for this run (the files stay from one run to the next).
    private var pictures: [String: WidgetPicture] = [:]

    private func picture(for item: Item) async -> WidgetPicture? {
        await picture(JellyfinClient.shared.artURL(item, points: 200))
    }

    private func picture(_ url: URL?) async -> WidgetPicture? {
        guard let url, let dir = WidgetStore.pictures else { return nil }
        // The same cover whatever address the server is reached at.
        let key = Self.hash(url.host.map { url.absoluteString.replacingOccurrences(of: $0, with: "") } ?? url.absoluteString)
        if let known = pictures[key], FileManager.default.fileExists(atPath: dir.appendingPathComponent(known.cover).path) {
            return known
        }
        guard let cg = await ImageCache.shared.image(for: url)?.cgImage else { return nil }
        let made = await Task.detached(priority: .utility) { WidgetPainter.make(cg, name: key, in: dir) }.value
        if let made { pictures[key] = made }
        return made
    }

    /// The same from one run to the next (Swift's own hash isn't).
    private static func hash(_ s: String) -> String {
        let h = s.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        return String(h, radix: 36)
    }

    /// Drops the pictures no widget shows any more, except those of the last hour (a widget may
    /// still be drawing from them).
    private func cleanPictures(_ home: WidgetHome) {
        guard let dir = WidgetStore.pictures else { return }
        let used = [shown?.song.picture, home.moment?.picture, home.artist?.picture] + home.top.map(\.picture)
        let keep = Set(used.compactMap { $0 }.flatMap { [$0.cover, $0.backdrop] })
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where !keep.contains(file.lastPathComponent) {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, Date().timeIntervalSince(date) > 3600 { try? FileManager.default.removeItem(at: file) }
        }
    }
}

/// Makes a cover's files, off the main thread: the cover itself, and the backdrop — the same
/// picture dissolved into fields of color, like the lock screen's.
private enum WidgetPainter {
    private static let context = CIContext()

    static func make(_ source: CGImage, name: String, in dir: URL) -> WidgetPicture? {
        guard let cover = square(source, side: 500), let small = square(source, side: 96),
              let coverData = UIImage(cgImage: cover).jpegData(compressionQuality: 0.88) else { return nil }
        let ci = CIImage(cgImage: small)
        let soft = ci.clampedToExtent()
            .applyingGaussianBlur(sigma: 13)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.6, kCIInputBrightnessKey: -0.06])
            .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -1.0])
            .cropped(to: ci.extent)
        guard let backdrop = context.createCGImage(soft, from: ci.extent),
              let backdropData = UIImage(cgImage: backdrop).jpegData(compressionQuality: 0.95) else { return nil }
        let picture = WidgetPicture(cover: "\(name).jpg", backdrop: "\(name)-back.jpg", tint: tint(small))
        do {
            try coverData.write(to: dir.appendingPathComponent(picture.cover), options: .atomic)
            try backdropData.write(to: dir.appendingPathComponent(picture.backdrop), options: .atomic)
        } catch { return nil }
        return picture
    }

    private static func bitmap(_ side: Int) -> CGContext? {
        CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func square(_ image: CGImage, side: Int) -> CGImage? {
        guard let c = bitmap(side) else { return nil }
        c.interpolationQuality = .high
        let scale = CGFloat(side) / CGFloat(max(min(image.width, image.height), 1))
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        c.draw(image, in: CGRect(x: (CGFloat(side) - w) / 2, y: (CGFloat(side) - h) / 2, width: w, height: h))
        return c.makeImage()
    }

    /// The liveliest color of the cover, lifted; the app's violet for a black and white one.
    private static func tint(_ image: CGImage) -> WidgetTint {
        let side = 16
        guard let c = bitmap(side) else { return WidgetTint(r: 0.72, g: 0.63, b: 1) }
        c.interpolationQuality = .medium
        c.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = c.data else { return WidgetTint(r: 0.72, g: 0.63, b: 1) }
        let p = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        var best = (score: 0.0, hue: CGFloat(0), saturation: CGFloat(0))
        for i in 0..<(side * side) {
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
            UIColor(red: CGFloat(p[i * 4]) / 255, green: CGFloat(p[i * 4 + 1]) / 255, blue: CGFloat(p[i * 4 + 2]) / 255,
                    alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: nil)
            let score = Double(s) * (0.35 + Double(b))
            if score > best.score { best = (score, h, s) }
        }
        guard best.saturation > 0.2 else { return WidgetTint(r: 0.72, g: 0.63, b: 1) }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        UIColor(hue: best.hue, saturation: min(best.saturation, 0.55), brightness: 1, alpha: 1)
            .getRed(&r, green: &g, blue: &b, alpha: nil)
        return WidgetTint(r: Double(r), g: Double(g), b: Double(b))
    }
}
