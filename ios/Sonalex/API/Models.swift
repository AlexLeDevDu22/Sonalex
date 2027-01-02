import Foundation

struct NameId: Codable, Hashable {
    var name: String?
    var id: String
}

struct UserData: Codable, Hashable {
    var isFavorite: Bool?
    var playCount: Int?
    var lastPlayedDate: String?
    var played: Bool?
}

/// A Jellyfin `BaseItemDto` (song, album, artist, playlist, genre…), trimmed to what the app uses.
struct Item: Codable, Identifiable, Hashable {
    var id: String
    var name: String?
    var type: String?
    var album: String?
    var albumId: String?
    var albumArtist: String?
    var albumArtists: [NameId]?
    var artistItems: [NameId]?
    var albumPrimaryImageTag: String?
    var imageTags: [String: String]?
    var backdropImageTags: [String]?
    var runTimeTicks: Int64?
    var productionYear: Int?
    var premiereDate: String?
    var dateCreated: String?
    var indexNumber: Int?
    var parentIndexNumber: Int?
    var childCount: Int?
    var songCount: Int?
    var albumCount: Int?
    var genres: [String]?
    var overview: String?
    var userData: UserData?
    var playlistItemId: String?
    var container: String?
    var hasLyrics: Bool?
    /// Online (not downloaded) songs: cover URL and the Musique API key ("sp:…" / "dz:…").
    var externalArt: String? = nil
    var externalKey: String? = nil
}

struct ItemsResult: Decodable {
    var items: [Item]
    var totalRecordCount: Int?
}

struct LyricLine: Decodable, Hashable {
    var text: String?
    var start: Int64?
}

struct LyricsResponse: Decodable {
    var lyrics: [LyricLine]?
}

enum ItemKind {
    static let song = "Audio"
    static let album = "MusicAlbum"
    static let artist = "MusicArtist"
    static let playlist = "Playlist"
    static let genre = "MusicGenre"
}

extension Item {
    var title: String { name ?? "" }

    /// Streamed from the online catalog rather than played from Jellyfin.
    var isExternal: Bool { externalKey != nil }

    var isSong: Bool { type == ItemKind.song }
    var isAlbum: Bool { type == ItemKind.album }
    var isArtist: Bool { type == ItemKind.artist }
    var isPlaylist: Bool { type == ItemKind.playlist }

    /// "Artist A, Artist B" for songs, album artist for albums.
    var artistLine: String {
        if let names = artistItems?.compactMap(\.name), !names.isEmpty { return names.joined(separator: ", ") }
        if let a = albumArtist, !a.isEmpty { return a }
        if let names = albumArtists?.compactMap(\.name), !names.isEmpty { return names.joined(separator: ", ") }
        return ""
    }

    var albumArtistLine: String {
        if let a = albumArtist, !a.isEmpty { return a }
        return artistLine
    }

    var duration: TimeInterval { Double(runTimeTicks ?? 0) / 10_000_000 }

    var isFavoriteOnServer: Bool { userData?.isFavorite ?? false }

    var year: Int? {
        if let productionYear { return productionYear }
        if let premiereDate, let y = Int(premiereDate.prefix(4)) { return y }
        return nil
    }

    /// Just saved from an online song: Jellyfin may not have read its artists or cover yet. What's
    /// missing stays as it was online.
    func completed(from online: Item) -> Item {
        var item = self
        if (item.name ?? "").isEmpty { item.name = online.name }
        if item.artistItems?.isEmpty != false { item.artistItems = online.artistItems }
        if item.albumArtists?.isEmpty != false { item.albumArtists = online.albumArtists }
        if (item.albumArtist ?? "").isEmpty { item.albumArtist = online.albumArtist }
        if (item.album ?? "").isEmpty { item.album = online.album }
        if (item.runTimeTicks ?? 0) == 0 { item.runTimeTicks = online.runTimeTicks }
        if item.albumPrimaryImageTag == nil, item.imageTags?["Primary"] == nil { item.externalArt = online.externalArt }
        return item
    }

    var firstArtist: NameId? { artistItems?.first ?? albumArtists?.first }
    var firstAlbumArtist: NameId? { albumArtists?.first ?? artistItems?.first }

    /// Lightweight album reference built from a song, enough to navigate to the album page.
    var albumStub: Item? {
        guard let albumId, !isExternal else { return nil }
        return Item(id: albumId, name: album, type: ItemKind.album, albumArtist: albumArtist,
                    albumArtists: albumArtists,
                    imageTags: albumPrimaryImageTag.map { ["Primary": $0] })
    }

    static func artistStub(_ ref: NameId) -> Item {
        Item(id: ref.id, name: ref.name, type: ItemKind.artist)
    }
}

// MARK: - Find in a list

extension String {
    /// For searching: no accents, no case, punctuation as spaces ("Beyoncé" ~ "beyonce",
    /// "AC/DC" ~ "ac dc", "Tyler, The Creator" ~ "tyler the creator").
    var searchFolded: String {
        let folded = folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        let spaced = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(spaced).split(separator: " ").joined(separator: " ")
    }
}

extension Item {
    /// Everything a search in a list looks at: title, every artist, album artist, album.
    var searchText: String {
        var parts = [title, artistLine, album ?? "", albumArtist ?? ""]
        parts += (artistItems ?? []).compactMap(\.name)
        parts += (albumArtists ?? []).compactMap(\.name)
        return parts.joined(separator: " ").searchFolded
    }

    /// True when every word of the query is in the title, an artist or the album, in any order
    /// ("durk drake" finds "Laugh Now Cry Later" by Drake feat. Lil Durk).
    func matches(_ query: String) -> Bool {
        let words = query.searchFolded.split(separator: " ")
        guard !words.isEmpty else { return true }
        let haystack = searchText
        return words.allSatisfy { haystack.contains($0) }
    }
}
