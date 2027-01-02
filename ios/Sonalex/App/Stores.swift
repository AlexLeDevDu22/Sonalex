import Observation
import SwiftUI
import UIKit

// MARK: - Background-safe writes

/// Runs a short server write (favourite, add-to-playlist, save) under a UIKit background-task
/// assertion, so it still finishes when the app is sent to the background right after the tap.
/// iOS grants ~30 s — ample for a POST. A hard force-quit still cuts it short; the save of an
/// *online* song is safe there anyway, since the Pi applies the favourite / playlist itself once
/// the request reaches it (saver.save), independently of the app staying alive.
@MainActor
func withBackgroundWrite(_ name: String, _ job: @escaping () async -> Void) {
    #if targetEnvironment(macCatalyst)
    Task { await job() }
    #else
    var id: UIBackgroundTaskIdentifier = .invalid
    let end = { if id != .invalid { UIApplication.shared.endBackgroundTask(id); id = .invalid } }
    id = UIApplication.shared.beginBackgroundTask(withName: name) { MainActor.assumeIsolated(end) }
    Task { await job(); end() }
    #endif
}

// MARK: - Images

/// Memory cache on top of URLCache (disk). Decodes off the main thread so scrolling stays smooth.
@MainActor
final class ImageCache {
    static let shared = ImageCache()

    private let memory: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 400
        return c
    }()
    private var inflight: [URL: Task<(image: UIImage?, missing: Bool), Never>] = [:]
    /// URLs the server says truly have no image (404/403), e.g. an artist without a Jellyfin photo:
    /// remembered so we don't keep asking. A network error or timeout is NOT remembered — it gets
    /// retried, so a cover that failed once on a flaky/hairpin connection fills in on its own the
    /// next time a view asks for it.
    private var failed: Set<URL> = []

    func cached(_ url: URL?) -> UIImage? {
        guard let url else { return nil }
        return memory.object(forKey: url as NSURL)
    }

    func image(for url: URL) async -> UIImage? {
        if let hit = memory.object(forKey: url as NSURL) { return hit }
        if failed.contains(url) { return nil }
        if let task = inflight[url] { return await task.value.image }
        // .utility: byPreparingForDisplay hops to a default-QoS thread, a higher QoS here is a
        // priority inversion (Xcode warns about it).
        let task = Task.detached(priority: .utility) { () -> (image: UIImage?, missing: Bool) in
            // Cover of a downloaded song: from the device (instant, works offline).
            if let local = OfflineCovers.file(for: url), let data = try? Data(contentsOf: local),
               let image = UIImage(data: data) {
                return (await image.byPreparingForDisplay() ?? image, false)
            }
            // Two tries: a transient failure on a slow connection shouldn't blank the cover for good.
            for attempt in 0..<2 {
                guard let result = try? await URLSession.shared.data(from: url) else {
                    if attempt == 0 { try? await Task.sleep(nanoseconds: 400_000_000); continue }
                    return (nil, false)  // network error / timeout: transient, retry later
                }
                let code = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200, let image = UIImage(data: result.0) {
                    return (await image.byPreparingForDisplay() ?? image, false)
                }
                if (400..<500).contains(code) { return (nil, true) }  // really absent (e.g. no photo)
                if attempt == 0 { try? await Task.sleep(nanoseconds: 400_000_000); continue }
                return (nil, false)  // 5xx or garbled body: treat as transient
            }
            return (nil, false)
        }
        inflight[url] = task
        let result = await task.value
        inflight[url] = nil
        if let image = result.image { memory.setObject(image, forKey: url as NSURL) }
        else if result.missing { failed.insert(url) }
        return result.image
    }
}

// MARK: - Toast (Apple-style HUD)

@Observable
@MainActor
final class ToastCenter {
    static let shared = ToastCenter()

    struct Toast: Equatable {
        let id = UUID()
        let message: String
        let systemImage: String
    }

    private(set) var toast: Toast?
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    func show(_ message: String, systemImage: String = "checkmark") {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(duration: 0.35)) { toast = Toast(message: message, systemImage: systemImage) }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { self.toast = nil }
        }
    }

    func error(_ error: Error) {
        show(error.localizedDescription, systemImage: "exclamationmark.triangle.fill")
    }
}

// MARK: - Favorites

/// Local overrides so a star toggles instantly everywhere, before the server confirms.
@Observable
@MainActor
final class FavoritesStore {
    static let shared = FavoritesStore()

    private var overrides: [String: Bool] = [:]

    func isFavorite(_ item: Item) -> Bool {
        overrides[item.id] ?? item.isFavoriteOnServer
    }

    func toggle(_ item: Item) {
        if let key = item.externalKey {
            saveOnline(item, key: key)
            return
        }
        let newValue = !isFavorite(item)
        overrides[item.id] = newValue
        PlayerManager.shared.syncRemoteCommandState()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if newValue {
            ListenLater.shared.remove(item.id)  // a favourite doesn't belong in "Listen Later"
            // Most of this artist's songs are in "Rap FR"? Offer to add it there too.
            PlaylistSuggestions.shared.favorited(item)
        }
        withBackgroundWrite("favorite") {
            do {
                do {
                    try await JellyfinClient.shared.setFavorite(item.id, newValue)
                    ConnectManager.shared.sendFavorite(ids: [item.id], value: newValue)
                } catch APIError.http(404) {
                    // A friend's song (shared playlist): not in this library. The server favorites
                    // the user's own copy, filing it into their library first if needed.
                    struct R: Decodable { var itemId: String? }
                    let data = try await SonalexAPI.shared.send("/api/me/favorite/\(item.id)", method: "POST",
                                                                body: ["favorite": newValue], timeout: 120)
                    let own = (try? JellyfinClient.decoder.decode(R.self, from: data))?.itemId
                    if let own { self.overrides[own] = newValue }
                    ConnectManager.shared.sendFavorite(ids: [item.id] + (own.map { [$0] } ?? []), value: newValue)
                    JellyfinClient.shared.invalidateCache()
                }
            } catch {
                self.overrides[item.id] = !newValue
                ToastCenter.shared.error(error)
            }
        }
    }

    /// Favorite changed on another device (Musique Connect).
    func applyRemote(ids: [String], value: Bool) {
        for id in ids { overrides[id] = value }
        PlayerManager.shared.syncRemoteCommandState()
    }

    /// Liking an online song downloads it into the library (then it's a normal favorite).
    private func saveOnline(_ item: Item, key: String) {
        guard overrides[item.id] != true else { return }
        overrides[item.id] = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        ToastCenter.shared.show("Adding to your library…", systemImage: "arrow.down.circle")
        withBackgroundWrite("saveOnline") {
            do {
                let saved = try await SonalexAPI.shared.save(key, favorite: true)
                self.overrides[saved.id] = true
                ListenLater.shared.remove(saved.id)
                ConnectManager.shared.sendFavorite(ids: [saved.id, item.id], value: true)
                PlayerManager.shared.replaceTrack(key: key, with: saved)
                PlayerManager.shared.syncRemoteCommandState()
                ToastCenter.shared.show("Added to Favorites", systemImage: "star.fill")
                PlaylistSuggestions.shared.favorited(saved)
            } catch {
                self.overrides[item.id] = nil
                ToastCenter.shared.error(error)
            }
        }
    }

    func reset() { overrides = [:] }
}

// MARK: - Listen Later

/// A light, self-tending playlist: quickly stash songs/albums/playlists to hear later. It only
/// holds songs that aren't in your favourites — favouriting one removes it from here automatically.
@Observable
@MainActor
final class ListenLater {
    static let shared = ListenLater()
    static let name = "Listen Later"
    private var cachedId: String?

    /// The "Listen Later" playlist, found by name (or created, private, on demand).
    func playlistId(create: Bool = true) async -> String? {
        if let id = cachedId { return id }
        if let known = PlaylistStore.shared.playlists.first(where: { $0.title == Self.name }) {
            cachedId = known.id
            return known.id
        }
        let lists = (try? await JellyfinClient.shared.items(
            ["IncludeItemTypes": "Playlist", "SortBy": "SortName"], cacheable: false)) ?? []
        if let existing = lists.first(where: { $0.title == Self.name }) {
            cachedId = existing.id
            return existing.id
        }
        guard create else { return nil }
        cachedId = try? await JellyfinClient.shared.createPlaylist(name: Self.name, ids: [])
        return cachedId
    }

    /// Stash a song / album / playlist for later — skipping anything already in favourites.
    func add(_ item: Item) {
        withBackgroundWrite("listenLater.add") {
            do {
                let tracks = try await JellyfinClient.shared.tracks(for: item)
                let ids = tracks.filter { !$0.isExternal && !FavoritesStore.shared.isFavorite($0) }.map(\.id)
                guard !ids.isEmpty else {
                    ToastCenter.shared.show("Already in your favorites", systemImage: "star.fill")
                    return
                }
                guard let id = await self.playlistId() else { return }
                try await JellyfinClient.shared.addToPlaylist(id, ids: ids)
                ToastCenter.shared.show("Added to Listen Later", systemImage: "clock")
            } catch {
                ToastCenter.shared.error(error)
            }
        }
    }

    /// Drop a track from Listen Later once it becomes a favourite (nothing if it isn't there).
    func remove(_ trackId: String) {
        withBackgroundWrite("listenLater.remove") {
            guard let id = await self.playlistId(create: false),
                  let entry = (try? await JellyfinClient.shared.playlistTracks(id))?.first(where: { $0.id == trackId }),
                  let entryId = entry.playlistItemId else { return }
            try? await JellyfinClient.shared.removeFromPlaylist(id, entryIds: [entryId])
        }
    }

    func reset() { cachedId = nil }
}

// MARK: - Environment for presented screens

extension View {
    /// Every shared store, applied *outside* the whole presented content (overlays included):
    /// sheets and full-screen covers don't reliably inherit them, notably on the Mac.
    func appEnvironment() -> some View {
        self
            .environment(SessionStore.shared)
            .environment(PlayerManager.shared)
            .environment(AppRouter.shared)
            .environment(FavoritesStore.shared)
            .environment(ToastCenter.shared)
    }
}

// MARK: - Navigation

enum AppTab: Hashable {
    case home, new, library, search
    /// The page of an extension, when one has a tab.
    case extensionPage
    /// The Mac window (sidebar layout) uses a single navigation stack.
    case mac
}

enum Route: Hashable {
    case album(Item)
    case artist(Item)
    case playlist(Item)
    case genre(Item)
    case playlists, artists, albums, songs, favorites, downloaded, genres
    case onlineArtist(id: String, name: String)
    case onlineAlbum(id: String, name: String)
    case onlinePlaylist(id: String, name: String)
    case friends, accessRequests
    case friend(id: String, name: String)
    case extensions
    case extensionDetail(String)
    case extensionPage(extension: String, page: String)
}

@Observable
@MainActor
final class AppRouter {
    static let shared = AppRouter()

    var tab: AppTab = .home
    var paths: [AppTab: [Route]] = [:]
    /// Item whose tracks should be added to a playlist (drives the picker sheet).
    var addToPlaylist: Item?
    /// Song whose credits sheet is open.
    var credits: Item?

    func binding(for tab: AppTab) -> Binding<[Route]> {
        Binding(get: { self.paths[tab] ?? [] }, set: { newValue in
            // Written by NavigationStack itself (link tapped, back button, or reverting a push).
            NavDiagnostics.log("stackSetPath", ["tab": "\(tab)", "from": Self.describe(self.paths[tab] ?? []),
                                                "to": Self.describe(newValue)])
            self.paths[tab] = newValue
        })
    }

    var tabSelection: Binding<AppTab> {
        Binding(get: { self.tab }, set: { newTab in
            if newTab == self.tab { self.paths[newTab] = [] } // tap on the active tab pops to root
            self.tab = newTab
        })
    }

    static func describe(_ path: [Route]) -> String {
        path.map { route -> String in
            switch route {
            case .album(let i): "album:\(i.title)"
            case .artist(let i): "artist:\(i.title)"
            case .playlist(let i): "playlist:\(i.title)"
            case .genre(let i): "genre:\(i.title)"
            case .onlineArtist(_, let n): "onlineArtist:\(n)"
            case .onlineAlbum(_, let n): "onlineAlbum:\(n)"
            case .onlinePlaylist(_, let n): "onlinePlaylist:\(n)"
            case .friend(_, let n): "friend:\(n)"
            default: "\(route)"
            }
        }.joined(separator: " > ")
    }

    /// Swaps the visible page for another one (library ↔ online version), without stacking.
    func replaceTop(_ route: Route) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            var path = paths[tab] ?? []
            if !path.isEmpty { path.removeLast() }
            path.append(route)
            paths[tab] = path
        }
    }

    /// Push a page on the visible tab, closing the Now Playing screen if needed.
    func open(_ route: Route) {
        NavDiagnostics.log("open", ["route": Self.describe([route]), "tab": "\(tab)",
                                    "path": Self.describe(paths[tab] ?? []),
                                    "showNowPlaying": PlayerManager.shared.showNowPlaying])
        defer {
            let after = Self.describe(paths[tab] ?? [])
            Task { @MainActor in
                // What the stack holds a moment later (a revert would show here).
                try? await Task.sleep(for: .milliseconds(600))
                NavDiagnostics.log("afterOpen", ["tab": "\(self.tab)", "pathRightAfter": after,
                                                 "pathNow": Self.describe(self.paths[self.tab] ?? [])])
            }
        }
        let player = PlayerManager.shared
        if player.showNowPlaying {
            player.showNowPlaying = false
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                self.paths[self.tab, default: []].append(route)
            }
        } else {
            paths[tab, default: []].append(route)
        }
    }
}
