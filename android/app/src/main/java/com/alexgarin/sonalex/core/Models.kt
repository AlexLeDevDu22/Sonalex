@file:OptIn(ExperimentalSerializationApi::class)

package com.alexgarin.sonalex.core

import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNames

/**
 * JSON for everything: Jellyfin speaks PascalCase ("AlbumArtist"), the Sonalex server and the iOS
 * app camelCase ("albumArtist"). Every model property is camelCase with its PascalCase name as an
 * alternative (@JsonNames), so both decode — exactly what the iOS decoder does (first letter
 * lowercased). Encoding writes camelCase and leaves nulls out, like Swift's Codable: queues and
 * Connect messages are interchangeable between the Android and iOS apps.
 */
val AppJson = Json {
    ignoreUnknownKeys = true
    isLenient = true
    coerceInputValues = true
    explicitNulls = false
    encodeDefaults = true
}

@Serializable
data class NameId(
    @JsonNames("Name") val name: String? = null,
    @JsonNames("Id") val id: String,
)

@Serializable
data class UserData(
    @JsonNames("IsFavorite") val isFavorite: Boolean? = null,
    @JsonNames("PlayCount") val playCount: Int? = null,
    @JsonNames("LastPlayedDate") val lastPlayedDate: String? = null,
    @JsonNames("Played") val played: Boolean? = null,
)

/** A Jellyfin `BaseItemDto` (song, album, artist, playlist, genre…), trimmed to what the app uses. */
@Serializable
data class Item(
    @JsonNames("Id") val id: String,
    @JsonNames("Name") val name: String? = null,
    @JsonNames("Type") val type: String? = null,
    @JsonNames("Album") val album: String? = null,
    @JsonNames("AlbumId") val albumId: String? = null,
    @JsonNames("AlbumArtist") val albumArtist: String? = null,
    @JsonNames("AlbumArtists") val albumArtists: List<NameId>? = null,
    @JsonNames("ArtistItems") val artistItems: List<NameId>? = null,
    @JsonNames("AlbumPrimaryImageTag") val albumPrimaryImageTag: String? = null,
    @JsonNames("ImageTags") val imageTags: Map<String, String>? = null,
    @JsonNames("BackdropImageTags") val backdropImageTags: List<String>? = null,
    @JsonNames("RunTimeTicks") val runTimeTicks: Long? = null,
    @JsonNames("ProductionYear") val productionYear: Int? = null,
    @JsonNames("PremiereDate") val premiereDate: String? = null,
    @JsonNames("DateCreated") val dateCreated: String? = null,
    @JsonNames("IndexNumber") val indexNumber: Int? = null,
    @JsonNames("ParentIndexNumber") val parentIndexNumber: Int? = null,
    @JsonNames("ChildCount") val childCount: Int? = null,
    @JsonNames("SongCount") val songCount: Int? = null,
    @JsonNames("AlbumCount") val albumCount: Int? = null,
    @JsonNames("Genres") val genres: List<String>? = null,
    @JsonNames("Overview") val overview: String? = null,
    @JsonNames("UserData") val userData: UserData? = null,
    @JsonNames("PlaylistItemId") val playlistItemId: String? = null,
    @JsonNames("Container") val container: String? = null,
    @JsonNames("HasLyrics") val hasLyrics: Boolean? = null,
    /** Online (not downloaded) songs: cover URL and the Sonalex API key ("sp:…" / "dz:…"). */
    val externalArt: String? = null,
    val externalKey: String? = null,
) {
    val title: String get() = name ?: ""

    /**
     * Just saved from an online song: Jellyfin may not have read its artists or cover yet. What's
     * missing stays as it was online.
     */
    fun completedFrom(online: Item): Item = copy(
        name = name?.ifEmpty { null } ?: online.name,
        artistItems = artistItems?.ifEmpty { null } ?: online.artistItems,
        albumArtists = albumArtists?.ifEmpty { null } ?: online.albumArtists,
        albumArtist = albumArtist?.ifEmpty { null } ?: online.albumArtist,
        album = album?.ifEmpty { null } ?: online.album,
        runTimeTicks = runTimeTicks?.takeIf { it > 0 } ?: online.runTimeTicks,
        externalArt = if (albumPrimaryImageTag == null && imageTags?.get("Primary") == null) online.externalArt else externalArt,
    )

    /** Streamed from the online catalog rather than played from Jellyfin. */
    val isExternal: Boolean get() = externalKey != null

    val isSong: Boolean get() = type == ItemKind.SONG
    val isAlbum: Boolean get() = type == ItemKind.ALBUM
    val isArtist: Boolean get() = type == ItemKind.ARTIST
    val isPlaylist: Boolean get() = type == ItemKind.PLAYLIST
    val isGenre: Boolean get() = type == ItemKind.GENRE

    /** "Artist A, Artist B" for songs, album artist for albums. */
    val artistLine: String
        get() {
            artistItems?.mapNotNull { it.name }?.takeIf { it.isNotEmpty() }?.let { return it.joinToString(", ") }
            if (!albumArtist.isNullOrEmpty()) return albumArtist
            albumArtists?.mapNotNull { it.name }?.takeIf { it.isNotEmpty() }?.let { return it.joinToString(", ") }
            return ""
        }

    val albumArtistLine: String get() = if (!albumArtist.isNullOrEmpty()) albumArtist else artistLine

    /** Seconds. */
    val duration: Double get() = (runTimeTicks ?: 0L) / 10_000_000.0

    val isFavoriteOnServer: Boolean get() = userData?.isFavorite ?: false

    val year: Int?
        get() = productionYear ?: premiereDate?.take(4)?.toIntOrNull()

    val firstArtist: NameId? get() = artistItems?.firstOrNull() ?: albumArtists?.firstOrNull()
    val firstAlbumArtist: NameId? get() = albumArtists?.firstOrNull() ?: artistItems?.firstOrNull()

    /** Lightweight album reference built from a song, enough to open the album page. */
    val albumStub: Item?
        get() {
            val id = albumId ?: return null
            if (isExternal) return null
            return Item(id = id, name = album, type = ItemKind.ALBUM, albumArtist = albumArtist,
                albumArtists = albumArtists, imageTags = albumPrimaryImageTag?.let { mapOf("Primary" to it) })
        }

    /** Matches `PlayerManager.sourceId` when this album / playlist / artist / genre is what's playing. */
    val playbackSourceId: String?
        get() = when (type) {
            ItemKind.ALBUM -> "album:$id"
            ItemKind.PLAYLIST -> "playlist:$id"
            ItemKind.ARTIST -> "artist:$id"
            ItemKind.GENRE -> "genre:$id"
            else -> null
        }

    val collectionSubtitle: String
        get() = when (type) {
            ItemKind.ALBUM -> listOf("Album", albumArtistLine).filter { it.isNotEmpty() }.joinToString(" · ")
            ItemKind.PLAYLIST -> childCount?.let { "Playlist · " + Format.songCount(it) } ?: "Playlist"
            ItemKind.ARTIST -> "Artist"
            else -> artistLine
        }

    companion object {
        fun artistStub(ref: NameId) = Item(id = ref.id, name = ref.name, type = ItemKind.ARTIST)
    }
}

object ItemKind {
    const val SONG = "Audio"
    const val ALBUM = "MusicAlbum"
    const val ARTIST = "MusicArtist"
    const val PLAYLIST = "Playlist"
    const val GENRE = "MusicGenre"
}

@Serializable
data class ItemsResult(
    @JsonNames("Items") val items: List<Item> = emptyList(),
    @JsonNames("TotalRecordCount") val totalRecordCount: Int? = null,
)

@Serializable
data class LyricLine(
    @JsonNames("Text") val text: String? = null,
    /** Ticks (100 ns). */
    @JsonNames("Start") val start: Long? = null,
)

@Serializable
data class LyricsResponse(
    @JsonNames("Lyrics") val lyrics: List<LyricLine>? = null,
)

/** Artists coming from the online catalog ("sp:…" / "name:…") open the online artist page. */
val NameId.isOnline: Boolean get() = id.startsWith("sp:") || id.startsWith("name:")

// MARK: - Find in a list

/** For searching: no accents, no case, punctuation as spaces ("Beyoncé" ~ "beyonce", "AC/DC" ~ "ac dc"). */
val String.searchFolded: String
    get() {
        val noAccents = java.text.Normalizer.normalize(this, java.text.Normalizer.Form.NFD).replace(Regex("\\p{Mn}+"), "")
        return noAccents.lowercase().replace(Regex("[^\\p{L}\\p{N}]+"), " ").trim()
    }

/** Everything a search in a list looks at: title, every artist, album artist, album. */
val Item.searchText: String
    get() = (listOf(title, artistLine, album ?: "", albumArtist ?: "") +
        (artistItems ?: emptyList()).mapNotNull { it.name } + (albumArtists ?: emptyList()).mapNotNull { it.name })
        .joinToString(" ").searchFolded

/** True when every word of the query is in the title, an artist or the album, in any order. */
fun Item.matches(query: String): Boolean {
    val words = query.searchFolded.split(" ").filter { it.isNotEmpty() }
    if (words.isEmpty()) return true
    val haystack = searchText
    return words.all { haystack.contains(it) }
}
