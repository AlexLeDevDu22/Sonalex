package com.alexgarin.sonalex.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.alexgarin.sonalex.player.Connectivity
import com.alexgarin.sonalex.ui.Route
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.net.URLEncoder

// MARK: - Online catalog models (served by the Sonalex server)

@Serializable
data class OnlineRef(val id: String? = null, val name: String)

@Serializable
data class OnlineAlbumRef(val id: String? = null, val name: String? = null, val image: String? = null)

@Serializable
data class OnlineTrack(
    val key: String,
    val title: String,
    val artists: List<OnlineRef> = emptyList(),
    val album: OnlineAlbumRef? = null,
    val durationMs: Int? = null,
    val explicit: Boolean? = null,
    val trackNumber: Int? = null,
    val discNumber: Int? = null,
    val year: Int? = null,
    /** The downloaded copy, when the song is already in the library. */
    val jellyfin: Item? = null,
) {
    /** What the player and lists use: the local Jellyfin item when downloaded, else a streamable item. */
    val item: Item
        get() {
            jellyfin?.let { local ->
                // Songs downloaded by the sync carry no track number tag: use the catalog's.
                return local.copy(indexNumber = local.indexNumber ?: trackNumber, parentIndexNumber = local.parentIndexNumber ?: discNumber)
            }
            val refs = artists.map { NameId(name = it.name, id = it.id ?: "name:${it.name}") }
            return Item(id = key, name = title, type = ItemKind.SONG, album = album?.name, albumId = album?.id,
                albumArtist = artists.firstOrNull()?.name, albumArtists = refs.take(1), artistItems = refs,
                runTimeTicks = durationMs?.let { it.toLong() * 10_000 }, productionYear = year,
                indexNumber = trackNumber, parentIndexNumber = discNumber, externalArt = album?.image, externalKey = key)
        }
}

@Serializable
data class OnlineAlbum(
    val id: String,
    val name: String,
    val artist: String? = null,
    val artistId: String? = null,
    val image: String? = null,
    val year: Int? = null,
    val type: String? = null,
    val totalTracks: Int? = null,
)

@Serializable
data class OnlineArtist(val id: String, val name: String, val image: String? = null, val genres: List<String>? = null)

@Serializable
data class SongCredits(
    val found: Boolean = false,
    val source: String? = null,
    val url: String? = null,
    val releaseDate: String? = null,
    val album: String? = null,
    val sections: List<Section> = emptyList(),
) {
    @Serializable data class Person(val name: String, val image: String? = null)
    @Serializable data class Section(val role: String, val people: List<Person> = emptyList())
}

@Serializable
data class DailyPicks(
    val date: String = "",
    val artist: OnlineArtist? = null,
    val discover: OnlineArtist? = null,
    val because: String? = null,
)

@Serializable
data class OnlinePlaylist(
    val id: String,
    val name: String,
    val owner: String? = null,
    val image: String? = null,
    val totalTracks: Int? = null,
    val description: String? = null,
)

@Serializable
data class OnlineSearch(
    val tracks: List<OnlineTrack> = emptyList(),
    val artists: List<OnlineArtist> = emptyList(),
    val albums: List<OnlineAlbum> = emptyList(),
    val playlists: List<OnlinePlaylist>? = null,
) {
    val isEmpty: Boolean get() = tracks.isEmpty() && artists.isEmpty() && albums.isEmpty() && playlists.isNullOrEmpty()
}

@Serializable data class OnlinePlaylistPage(val playlist: OnlinePlaylist, val tracks: List<OnlineTrack> = emptyList())

@Serializable
data class OnlineArtistPage(
    val artist: OnlineArtist,
    val top: List<OnlineTrack> = emptyList(),
    val albums: List<OnlineAlbum> = emptyList(),
    val singles: List<OnlineAlbum> = emptyList(),
)

@Serializable data class OnlineAlbumPage(val album: OnlineAlbum, val tracks: List<OnlineTrack> = emptyList())

/** Page to open for one of an item's artists (library or online). */
fun artistRoute(ref: NameId): Route =
    if (ref.isOnline) Route.OnlineArtist(ref.id, ref.name ?: "") else Route.Artist(Item.artistStub(ref))

/** Album page for a song, library or online (Spotify albums only). */
val Item.albumRoute: Route?
    get() {
        albumStub?.let { return Route.Album(it) }
        val id = albumId
        if (isExternal && id != null && id.startsWith("sp:")) return Route.OnlineAlbum(id, album ?: "")
        return null
    }

val Item.route: Route?
    get() = when (type) {
        ItemKind.ALBUM -> Route.Album(this)
        ItemKind.ARTIST -> Route.Artist(this)
        ItemKind.PLAYLIST -> Route.Playlist(this)
        ItemKind.GENRE -> Route.Genre(this)
        else -> null
    }

// MARK: - Server features

/**
 * What the Sonalex server next to this Jellyfin offers. Sonalex works with any Jellyfin server; the
 * optional server (reached at the Jellyfin address + /sonalex) adds the Mix, Connect and, if its
 * owner turned them on, the online catalog and the Spotify/Deezer sync. Remembered, so the right
 * screens show at once, even offline.
 */
object ServerFeatures {
    private const val KEY = "server.features"

    /** The Sonalex server answers: Mix and Connect. */
    var companion by mutableStateOf(false); private set
    /** Search, play and save songs that aren't in the library. */
    var online by mutableStateOf(false); private set
    /** Playlists and favorites follow a Spotify/Deezer account. */
    var spotifySync by mutableStateOf(false); private set
    /** Several users on this server: friends, profiles, access requests. */
    var accounts by mutableStateOf(false); private set

    fun load() {
        val saved = App.prefs.getString(KEY, null)?.let {
            runCatching { AppJson.decodeFromString(MapSerializer(String.serializer(), Boolean.serializer()), it) }.getOrNull()
        } ?: emptyMap()
        companion = saved["companion"] ?: false
        online = saved["online"] ?: false
        spotifySync = saved["spotifySync"] ?: false
        accounts = saved["accounts"] ?: false
    }

    @Serializable private data class Features(val online: Boolean? = null, val spotifySync: Boolean? = null, val accounts: Boolean? = null)
    @Serializable private data class Health(val ok: Boolean = false, val features: Features? = null)

    /** Asks the server (at login, at launch). A network failure keeps what was known. */
    suspend fun refresh() {
        val base = SessionStore.activeServer ?: SessionStore.session?.server ?: return
        val url = "$base/sonalex/api/health".toHttpUrlOrNull() ?: return
        val (code, data) = try {
            Http.client(8.0).fetchBytes(Request.Builder().url(url).build())
        } catch (_: Exception) {
            return
        }
        val health = if (code == 200) runCatching { AppJson.decodeFromString<Health>(data.decodeToString()) }.getOrNull() else null
        companion = health?.ok == true
        // A server from before the modules existed had them all.
        online = companion && (health?.features?.let { it.online ?: false } ?: true)
        spotifySync = companion && (health?.features?.let { it.spotifySync ?: false } ?: true)
        accounts = companion && (health?.features?.accounts ?: false)
        App.prefs.edit().putString(KEY, AppJson.encodeToString(MapSerializer(String.serializer(), Boolean.serializer()),
            mapOf("companion" to companion, "online" to online, "spotifySync" to spotifySync, "accounts" to accounts))).apply()
        if (accounts) Community.refreshMe()
    }

    fun reset() {
        companion = false; online = false; spotifySync = false; accounts = false
        App.prefs.edit().remove(KEY).apply()
    }
}

// MARK: - Client

/** The Sonalex server, reached through the Jellyfin address at /sonalex (same port). */
object SonalexApi {
    private val searchCache = HashMap<String, OnlineSearch>()
    private val artistTracksCache = HashMap<String, List<OnlineTrack>>()
    private val JSON_TYPE = "application/json".toMediaType()

    private val session: Session? get() = SessionStore.session
    private val base: String? get() = (SessionStore.activeServer ?: session?.server)?.let { "$it/sonalex" }

    suspend fun request(path: String, query: Map<String, String> = emptyMap(), method: String = "GET", body: Any? = null,
                        timeout: Double = 20.0): ByteArray {
        val s = session ?: throw ApiError.NotLoggedIn
        val b = base ?: throw ApiError.NotLoggedIn
        val url = (b + path).toHttpUrlOrNull()?.newBuilder()?.apply { query.forEach { (k, v) -> addQueryParameter(k, v) } }?.build()
            ?: throw ApiError.BadUrl
        val builder = Request.Builder().url(url).header("Authorization", JellyfinClient.authHeader(s.token))
        if (method != "GET") {
            val payload = if (body != null) jsonOf(body).toString().toRequestBody(JSON_TYPE)
            else if (method == "DELETE") null else ByteArray(0).toRequestBody(null)
            builder.method(method, payload)
        }
        return perform(builder.build(), timeout)
    }

    private suspend fun perform(req: Request, timeout: Double): ByteArray {
        val (code, data) = try {
            Http.client(timeout).fetchBytes(req)
        } catch (e: IOException) {
            Connectivity.requestFailed()
            throw ApiError.Unreachable
        }
        if (code !in 200..299) {
            val detail = runCatching {
                (AppJson.parseToJsonElement(data.decodeToString()) as? JsonObject)?.get("detail")?.jsonPrimitive?.content
            }.getOrNull()
            throw ApiError.Server(detail ?: "Sonalex server error ($code).")
        }
        return data
    }

    /** For the screens of several users. */
    suspend fun send(path: String, method: String, body: Any? = null, timeout: Double = 20.0): ByteArray =
        request(path, method = method, body = body, timeout = timeout)

    /** POST raw bytes (e.g. a custom playlist cover) with an explicit content type. */
    suspend fun sendData(path: String, data: ByteArray, contentType: String, method: String = "POST", timeout: Double = 60.0): ByteArray {
        val s = session ?: throw ApiError.NotLoggedIn
        val url = ((base ?: throw ApiError.NotLoggedIn) + path).toHttpUrlOrNull() ?: throw ApiError.BadUrl
        val req = Request.Builder().url(url).header("Authorization", JellyfinClient.authHeader(s.token))
            .method(method, data.toRequestBody(contentType.toMediaType())).build()
        return perform(req, timeout)
    }

    suspend inline fun <reified T> fetch(path: String, query: Map<String, String> = emptyMap(), timeout: Double = 20.0): T {
        val data = request(path, query, timeout = timeout)
        return io { AppJson.decodeFromString<T>(data.decodeToString()) }
    }

    // MARK: Catalog

    suspend fun search(q: String): OnlineSearch {
        val key = q.lowercase()
        searchCache[key]?.let { return it }
        val r: OnlineSearch = fetch("/api/search", mapOf("q" to q, "limit" to "20"))
        if (searchCache.size > 200) searchCache.clear()  // every keystroke of a search lands here
        searchCache[key] = r
        return r
    }

    /** The file of a Mix piece (a path returned by /api/mix/segment). */
    fun mixStreamUrl(path: String): String? {
        val s = session ?: return null
        val url = ((base ?: return null) + path).toHttpUrlOrNull() ?: return null
        return url.newBuilder().addQueryParameter("ApiKey", s.token).build().toString()
    }

    /** The online (Spotify) id of a library album, if it exists there. */
    suspend fun resolveAlbum(title: String, artist: String): String? {
        return fetch<ResolvedId>("/api/resolve/album", mapOf("title" to title, "artist" to artist)).id
    }

    /** Who made a song (producers, writers, engineers, label…), from Genius via the server. */
    suspend fun credits(title: String, artist: String): SongCredits =
        fetch("/api/credits", mapOf("title" to title, "artist" to artist), timeout = 30.0)

    /** Artist of the day (from the library) and one to discover, chosen by the server. */
    suspend fun daily(): DailyPicks = fetch("/api/daily", timeout = 40.0)

    /** An id as one URL path segment ("name:AC/DC" must not become two segments). */
    fun segment(id: String): String = URLEncoder.encode(id, "UTF-8").replace("+", "%20")

    suspend fun artist(id: String): OnlineArtistPage = fetch("/api/artist/${segment(id)}")

    @Serializable private data class ListenersResponse(val monthlyListeners: Long? = null)

    /** "28,610,995 monthly listeners" (Spotify); null when unknown or without the online module. */
    suspend fun monthlyListeners(id: String): String? {
        val r: ListenersResponse = fetch("/api/artist/${segment(id)}/listeners")
        val count = r.monthlyListeners?.takeIf { it > 0 } ?: return null
        return String.format(java.util.Locale.US, "%,d", count) + if (count == 1L) " monthly listener" else " monthly listeners"
    }

    /** Every track of an artist (top tracks first), cached for the session. */
    suspend fun artistTracks(id: String): List<OnlineTrack> {
        artistTracksCache[id]?.let { return it }
        val r: TracksResponse = fetch("/api/artist/${segment(id)}/tracks", timeout = 60.0)
        artistTracksCache[id] = r.tracks
        return r.tracks
    }

    suspend fun album(id: String): OnlineAlbumPage = fetch("/api/album/${segment(id)}")

    suspend fun playlist(id: String): OnlinePlaylistPage = fetch("/api/playlist/$id", timeout = 40.0)

    suspend fun lyrics(key: String): List<LyricLine>? {
        val r: LyricsResponse = fetch("/api/lyrics/$key")
        return r.lyrics?.takeIf { it.isNotEmpty() }
    }

    // MARK: Playback

    fun streamUrl(key: String, base: String? = this.base, token: String? = session?.token): String? {
        val b = base ?: return null
        val t = token ?: return null
        val url = "$b/api/stream/$key".toHttpUrlOrNull() ?: return null
        return url.newBuilder().addQueryParameter("ApiKey", t).build().toString()
    }

    @kotlinx.serialization.Serializable
    data class PlaylistsContaining(val playlistIds: List<String> = emptyList())

    /** The user's playlists that already have this song (a friend's copy of it counts too). */
    suspend fun playlistsContaining(itemId: String): Set<String> =
        fetch<PlaylistsContaining>("/api/me/playlists/containing/$itemId", timeout = 30.0).playlistIds.toSet()

    @kotlinx.serialization.Serializable
    data class RecentPlaylists(val recent: Map<String, Double> = emptyMap())

    /** When each playlist was last used (played from, added to) on any of the user's devices (ms). */
    suspend fun recentPlaylists(): Map<String, Long> =
        fetch<RecentPlaylists>("/api/me/playlists/recent", timeout = 15.0).recent.mapValues { (it.value * 1000).toLong() }

    /** Playlists that already hold most of this song's main artist's songs (asked on ★). */
    suspend fun playlistSuggestions(itemId: String): PlaylistSuggestion =
        fetch("/api/me/playlist-suggestions/$itemId", timeout = 60.0)

    /**
     * Tells the server a playlist changed so it updates Spotify right away. Fire-and-forget: never
     * fails the edit (the server also catches up every 5 min and at night).
     */
    fun syncPlaylist(jellyfinPlaylistId: String) {
        if (!ServerFeatures.spotifySync) return
        App.scope.launch { runCatching { request("/api/sync/playlist/$jellyfinPlaylistId", method = "POST", timeout = 10.0) } }
    }

    /** Player debug events (see PlayerDiagnostics). */
    fun sendDiagnostics(events: List<Map<String, Any?>>) {
        if (!ServerFeatures.companion || events.isEmpty()) return
        App.scope.launch { runCatching { request("/api/debug/player", method = "POST", body = mapOf("events" to events), timeout = 10.0) } }
    }

    /** Lets the server find and download the next songs before they're needed. */
    fun prepare(keys: List<String>) {
        if (!ServerFeatures.online || keys.isEmpty()) return
        App.scope.launch { runCatching { request("/api/prepare", method = "POST", body = mapOf("keys" to keys)) } }
    }

    /** Songs to play after `seed` (Last.fm + Deezer + your library), skipping `recent`. */
    suspend fun radio(seed: Item, recent: List<Pair<String, String>>, limit: Int = 20): List<Item> {
        val body = mapOf(
            "seed" to mapOf("title" to seed.title, "artist" to (seed.firstArtist?.name ?: seed.artistLine), "key" to (seed.externalKey ?: "")),
            "recent" to recent.map { mapOf("title" to it.first, "artist" to it.second) },
            "limit" to limit,
        )
        val data = request("/api/radio", method = "POST", body = body, timeout = 40.0)
        return io { AppJson.decodeFromString<TracksResponse>(data.decodeToString()).tracks.map { it.item } }
    }

    // MARK: Library

    /** Downloads an online song into the Jellyfin library (as a favorite and/or into a playlist). */
    suspend fun save(key: String, favorite: Boolean, playlistId: String? = null): Item {
        val body = mutableMapOf<String, Any>("favorite" to favorite)
        if (playlistId != null) body["playlistId"] = playlistId
        val data = request("/api/save/$key", method = "POST", body = body, timeout = 180.0)
        JellyfinClient.invalidateCache()
        return io { AppJson.decodeFromString<SavedResponse>(data.decodeToString()).jellyfin }
    }
}

@Serializable internal data class ResolvedId(val id: String? = null)
@Serializable internal data class TracksResponse(val tracks: List<OnlineTrack> = emptyList())
@Serializable internal data class SavedResponse(val jellyfin: Item)
