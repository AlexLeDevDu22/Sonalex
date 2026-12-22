import Foundation
import Observation

// MARK: - The user's playlists, at once

/// The user's playlists (their own and the ones shared with them), shown at once from the last
/// answer kept on the device — offline too — and refreshed in the background. Sorted by when
/// each was last used on ANY of the user's devices (listened to, added to): the server keeps
/// that (`/api/me/playlists/recent`), this device adds its own moves right away.
@MainActor
@Observable
final class PlaylistStore {
    static let shared = PlaylistStore()

    /// Newest first, as Jellyfin gives them.
    private(set) var playlists: [Item] = []
    /// Something was shown (cached or fresh): no spinner needed.
    private(set) var loaded = false
    @ObservationIgnored private var used: [String: Date]
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var lastRefresh = Date.distantPast

    static let query = ["IncludeItemTypes": "Playlist", "SortBy": "DateCreated,SortName", "SortOrder": "Descending"]
    private static let usedKey = "playlists.lastUsed"

    private init() {
        let saved = UserDefaults.standard.dictionary(forKey: Self.usedKey) as? [String: Double] ?? [:]
        used = saved.mapValues { Date(timeIntervalSince1970: $0) }
        if let cached = JellyfinClient.shared.cachedItems(Self.query) {
            playlists = cached
            loaded = true
        }
    }

    /// Fresh list and recents from the server (at most every 20 s unless `force`).
    func refresh(force: Bool = false) async {
        if let refreshing { await refreshing.value; return }
        if playlists.isEmpty, let cached = JellyfinClient.shared.cachedItems(Self.query) {
            playlists = cached
            loaded = true
        }
        guard force || Date().timeIntervalSince(lastRefresh) > 20 else { return }
        let task = Task {
            if let fresh = try? await JellyfinClient.shared.items(Self.query, cacheable: false) {
                playlists = fresh
            }
            loaded = true
            lastRefresh = Date()
            if ServerFeatures.shared.companion, let recent = try? await SonalexAPI.shared.recentPlaylists() {
                for (id, date) in recent {
                    let k = Self.key(id)
                    if date > (used[k] ?? .distantPast) { used[k] = date }
                }
                saveUsed()
            }
        }
        refreshing = task
        await task.value
        refreshing = nil
    }

    /// A playlist was created, deleted, renamed or got songs: refresh (and it's the latest used).
    func changed(_ playlistId: String?) {
        if let playlistId { touch(playlistId) }
        Task { await refresh(force: true) }
    }

    /// Deleted here: gone from the list at once.
    func removed(_ playlistId: String) {
        playlists.removeAll { $0.id == playlistId }
    }

    /// Used just now on this device (the server learns it from the add / the play report).
    func touch(_ playlistId: String) {
        used[Self.key(playlistId)] = Date()
        saveUsed()
    }

    func lastUsed(_ playlist: Item) -> Date? {
        let local = playlist.playbackSourceId.flatMap { RecentSources.shared.lastPlayed[$0] }
        let anywhere = used[Self.key(playlist.id)]
        switch (local, anywhere) {
        case let (a?, b?): return max(a, b)
        default: return local ?? anywhere
        }
    }

    /// Most recently used first (on any device); never used keep their order, after.
    func sortedByUse(_ items: [Item]) -> [Item] {
        items.enumerated().sorted { a, b in
            switch (lastUsed(a.element), lastUsed(b.element)) {
            case let (x?, y?): return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    func reset() {
        playlists = []
        loaded = false
        used = [:]
        lastRefresh = .distantPast
        UserDefaults.standard.removeObject(forKey: Self.usedKey)
    }

    private static func key(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }

    private func saveUsed() {
        UserDefaults.standard.set(used.mapValues { $0.timeIntervalSince1970 }, forKey: Self.usedKey)
    }
}

// MARK: - "Add to …?" after a favorite

/// When a song is added to the favorites: if most of its main artist's other songs are already in
/// one or more playlists, offer to add it there too. Asked ahead (when the song starts playing,
/// and for the next one), so the question shows at once when ★ is tapped.
@MainActor
@Observable
final class PlaylistSuggestions {
    static let shared = PlaylistSuggestions()

    struct Offer: Identifiable {
        let id = UUID()
        let song: Item
        let artist: String
        let playlists: [SonalexAPI.PlaylistSuggestion.Playlist]
    }

    /// The question on screen (nil: none).
    var offer: Offer?

    @ObservationIgnored private var answers: [String: SonalexAPI.PlaylistSuggestion] = [:]
    @ObservationIgnored private var asking: [String: Task<SonalexAPI.PlaylistSuggestion?, Never>] = [:]
    /// Songs already asked about: never twice.
    @ObservationIgnored private var asked: Set<String> = []

    /// Look ahead for a song that may be favorited soon (the one playing, the next one).
    func prefetch(_ song: Item?) {
        guard let song, song.isSong, !song.isExternal, !FavoritesStore.shared.isFavorite(song) else { return }
        startFetch(song)
    }

    private func startFetch(_ song: Item) {
        guard ServerFeatures.shared.companion, answers[song.id] == nil, asking[song.id] == nil,
              !Connectivity.shared.isOffline else { return }
        asking[song.id] = Task { [weak self] in
            let answer = try? await SonalexAPI.shared.playlistSuggestions(song.id)
            guard let self else { return answer }
            if let answer { self.answers[song.id] = answer }
            self.asking[song.id] = nil
            if self.answers.count > 200 { self.answers.removeAll() }
            return answer
        }
    }

    /// Just favorited: ask, if there's something to offer (at once when it was fetched ahead).
    func favorited(_ song: Item) {
        guard song.isSong, !song.isExternal, ServerFeatures.shared.companion, !asked.contains(song.id) else { return }
        Task {
            var answer = answers[song.id]
            if answer == nil {
                if asking[song.id] == nil { startFetch(song) }
                if let task = asking[song.id] { answer = await task.value }
                answer = answer ?? answers[song.id]
            }
            guard let answer, !answer.playlists.isEmpty, offer == nil,
                  FavoritesStore.shared.isFavorite(song) else { return }
            asked.insert(song.id)
            offer = Offer(song: song, artist: answer.artist?.name ?? song.firstArtist?.name ?? "",
                          playlists: answer.playlists)
        }
    }

    func accept(_ playlist: SonalexAPI.PlaylistSuggestion.Playlist, of offer: Offer) {
        self.offer = nil
        answers[offer.song.id] = nil
        withBackgroundWrite("suggestedPlaylist") {
            do {
                try await JellyfinClient.shared.addToPlaylist(playlist.id, ids: [offer.song.id])
                ToastCenter.shared.show("Added to “\(playlist.name)”", systemImage: "text.badge.checkmark")
            } catch {
                ToastCenter.shared.error(error)
            }
        }
    }

    /// The song was added to a playlist some other way: what was fetched is stale.
    func forget(_ songId: String) { answers[songId] = nil }

    func reset() {
        answers = [:]
        asking = [:]
        asked = []
        offer = nil
    }
}
