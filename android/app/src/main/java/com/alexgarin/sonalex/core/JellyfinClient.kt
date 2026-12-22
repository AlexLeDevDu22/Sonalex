package com.alexgarin.sonalex.core

import com.alexgarin.sonalex.player.Connectivity
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNames
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.util.UUID

private val JSON_TYPE = "application/json".toMediaType()

/** A JSON body from plain Kotlin values (strings, numbers, booleans, lists, maps, nulls). */
fun jsonOf(value: Any?): JsonElement = when (value) {
    null -> kotlinx.serialization.json.JsonNull
    is JsonElement -> value
    is String -> JsonPrimitive(value)
    is Number -> JsonPrimitive(value)
    is Boolean -> JsonPrimitive(value)
    is Map<*, *> -> JsonObject(value.entries.associate { (k, v) -> k.toString() to jsonOf(v) })
    is Iterable<*> -> JsonArray(value.map(::jsonOf))
    is Array<*> -> JsonArray(value.map(::jsonOf))
    else -> JsonPrimitive(value.toString())
}

object JellyfinClient {
    const val CLIENT = "Sonalex"
    const val VERSION = "1.0.0"
    const val FIELDS = "Genres,DateCreated,ChildCount"

    /** Identical GETs issued at the same time share one network request (main thread only). */
    private val inflight = HashMap<String, Deferred<ByteArray>>()

    private val session: Session? get() = SessionStore.session
    /** The configured server, or the fallback address when the main one is unreachable here. */
    private val activeBase: String? get() = SessionStore.activeServer ?: session?.server
    private val userId: String get() = session?.userId ?: ""

    fun invalidateCache() = ResponseCache.removeAll()

    // MARK: - Plumbing

    fun authHeader(token: String?): String {
        var h = "MediaBrowser Client=\"$CLIENT\", Device=\"${App.deviceModel.asciiHeader()}\", " +
            "DeviceId=\"${SessionStore.deviceId}\", Version=\"$VERSION\""
        if (token != null) h += ", Token=\"$token\""
        return h
    }

    private fun makeUrl(path: String, query: Map<String, String>): HttpUrl {
        val base = activeBase ?: throw ApiError.NotLoggedIn
        val url = (base + path).toHttpUrlOrNull() ?: throw ApiError.BadUrl
        if (query.isEmpty()) return url
        // Sorted: the URL is also the cache key.
        return url.newBuilder().apply { query.toSortedMap().forEach { (k, v) -> addQueryParameter(k, v) } }.build()
    }

    /**
     * `invalidates`: for writes, which cached responses become stale — "" = all, a fragment = URLs
     * containing it, null = none.
     */
    suspend fun send(
        path: String, method: String = "GET", query: Map<String, String> = emptyMap(),
        body: Any? = null, cacheable: Boolean = true, invalidates: String? = "",
    ): ByteArray {
        val url = makeUrl(path, query)
        val builder = Request.Builder().url(url).header("Authorization", authHeader(session?.token))
        if (method != "GET") {
            val payload = if (body != null) jsonOf(body).toString().toRequestBody(JSON_TYPE)
            else if (method == "DELETE") null else ByteArray(0).toRequestBody(null)
            builder.method(method, payload)
            // No connection: fail at once instead of waiting for the timeout.
            if (Connectivity.isOffline) throw ApiError.Unreachable
            val data = perform(builder.build())
            if (invalidates != null) {
                if (invalidates.isEmpty()) ResponseCache.removeAll() else ResponseCache.remove(invalidates)
            }
            return data
        }
        val req = builder.build()
        val key = url.toString()
        if (!cacheable) {
            // Always fetched fresh, but the last answer is kept: offline, the page still opens
            // (a downloaded playlist must play without any network).
            if (Connectivity.isOffline) io { ResponseCache.get(key) }?.let { return it.data }
            return try {
                perform(req).also { data -> io { ResponseCache.set(key, data) } }
            } catch (e: ApiError.Unreachable) {
                io { ResponseCache.get(key) }?.data ?: throw e
            }
        }
        io { ResponseCache.get(key) }?.let { hit ->
            // Stale-while-revalidate: answer now, refresh in the background once per day.
            if (hit.date < LibrarySync.lastBoundary() && inflight[key] == null) revalidate(key, req)
            return hit.data
        }
        inflight[key]?.let { return it.await() }
        val task = CompletableDeferred<ByteArray>()
        inflight[key] = task
        try {
            val data = perform(req)
            io { ResponseCache.set(key, data) }
            task.complete(data)
            return data
        } catch (e: Throwable) {
            task.completeExceptionally(e)
            throw e
        } finally {
            inflight.remove(key)
        }
    }

    private fun revalidate(key: String, req: Request) {
        val task = App.scope.async { perform(req) }
        inflight[key] = task
        App.scope.launch {
            try {
                val data = task.await()
                io { ResponseCache.set(key, data) }
                LibrarySync.scheduleBump()
            } catch (_: Throwable) {
            } finally {
                if (inflight[key] === task) inflight.remove(key)
            }
        }
    }

    private suspend fun perform(req: Request, timeoutSeconds: Double = 20.0): ByteArray {
        val (code, data) = try {
            Http.client(timeoutSeconds).fetchBytes(req)
        } catch (e: IOException) {
            Connectivity.requestFailed()
            throw ApiError.Unreachable
        }
        if (code == 401) {
            SessionStore.logout()
            throw ApiError.Unauthorized
        }
        if (code !in 200..299) throw ApiError.Http(code)
        return data
    }

    /** The last answer kept for this GET, without touching the network (null: never fetched).
     *  Screens show it at once, then the fresh answer when it comes. */
    private suspend inline fun <reified T> peek(path: String, query: Map<String, String>): T? {
        val url = runCatching { makeUrl(path, query) }.getOrNull() ?: return null
        val hit = io { ResponseCache.get(url.toString()) } ?: return null
        return runCatching { io { AppJson.decodeFromString<T>(hit.data.decodeToString()) } }.getOrNull()
    }

    private suspend inline fun <reified T> get(path: String, query: Map<String, String> = emptyMap(), cacheable: Boolean = true): T {
        val data = send(path, query = query, cacheable = cacheable)
        return io { AppJson.decodeFromString<T>(data.decodeToString()) }
    }

    // MARK: - Auth

    fun normalize(server: String): String {
        var s = server.trim()
        if (!s.lowercase().startsWith("http://") && !s.lowercase().startsWith("https://")) s = "http://$s"
        return s.trimEnd('/')
    }

    @Serializable
    private data class PublicInfo(
        @JsonNames("ServerName") val serverName: String? = null,
        @JsonNames("Version") val version: String? = null,
        @JsonNames("Id") val id: String? = null,
        @JsonNames("ProductName") val productName: String? = null,
    )

    @Serializable
    private data class AuthUser(@JsonNames("Id") val id: String, @JsonNames("Name") val name: String)

    @Serializable
    private data class AuthResult(@JsonNames("AccessToken") val accessToken: String, @JsonNames("User") val user: AuthUser)

    suspend fun login(server: String, username: String, password: String): Session {
        val base = normalize(server)
        val infoUrl = "$base/System/Info/Public".toHttpUrlOrNull() ?: throw ApiError.BadUrl
        val authUrl = "$base/Users/AuthenticateByName".toHttpUrlOrNull() ?: throw ApiError.BadUrl

        val info: PublicInfo
        try {
            val (code, data) = Http.client(20.0).fetchBytes(Request.Builder().url(infoUrl).build())
            // Reachable but not Jellyfin (a relay, another app, a login page…): say so.
            if (code != 200) throw ApiError.NotJellyfin
            info = runCatching { AppJson.decodeFromString<PublicInfo>(data.decodeToString()) }.getOrNull()
                ?: throw ApiError.NotJellyfin
        } catch (e: ApiError) {
            throw e
        } catch (e: Exception) {
            throw ApiError.Unreachable
        }
        // A real Jellyfin server identifies itself here (version / id / "Jellyfin Server").
        val looksJellyfin = !info.version.isNullOrEmpty() || !info.id.isNullOrEmpty() ||
            info.productName?.contains("jellyfin", ignoreCase = true) == true
        if (!looksJellyfin) throw ApiError.NotJellyfin

        val body = buildJsonObject { put("Username", username); put("Pw", password) }.toString().toRequestBody(JSON_TYPE)
        val req = Request.Builder().url(authUrl).post(body).header("Authorization", authHeader(null)).build()
        val (code, data) = try {
            Http.client(20.0).fetchBytes(req)
        } catch (e: Exception) {
            throw ApiError.Unreachable
        }
        if (code == 401) throw ApiError.BadCredentials
        if (code != 200) throw ApiError.Http(code)
        val auth = AppJson.decodeFromString<AuthResult>(data.decodeToString())
        return Session(server = base, token = auth.accessToken, userId = auth.user.id, userName = auth.user.name,
            serverName = info.serverName ?: "Jellyfin")
    }

    suspend fun logoutRemote() {
        runCatching { send("/Sessions/Logout", method = "POST", invalidates = null) }
    }

    // MARK: - Images & streaming

    private val sizes = listOf(120, 300, 600, 1000)

    /** `points` is the on-screen size in dp; the request is scaled for a ~3x display (like iOS). */
    fun imageUrl(id: String, tag: String?, points: Float, type: String = "Primary"): String? {
        val s = session ?: return null
        val want = (points * 3).toInt()
        val px = sizes.firstOrNull { it >= want } ?: sizes.last()
        val url = "${activeBase ?: s.server}/Items/$id/Images/$type".toHttpUrlOrNull() ?: return null
        return url.newBuilder()
            .addQueryParameter("fillWidth", "$px")
            .addQueryParameter("fillHeight", "$px")
            .addQueryParameter("quality", "90")
            .apply { if (tag != null) addQueryParameter("tag", tag) }
            .build().toString()
    }

    /** Best artwork for any item; songs use their album cover. */
    fun artUrl(item: Item?, points: Float): String? {
        item ?: return null
        item.externalArt?.let { return it }
        if (item.isSong && item.albumId != null && item.albumPrimaryImageTag != null) {
            return imageUrl(item.albumId, item.albumPrimaryImageTag, points)
        }
        item.imageTags?.get("Primary")?.let { return imageUrl(item.id, it, points) }
        if (item.albumId != null && item.albumPrimaryImageTag != null) return imageUrl(item.albumId, item.albumPrimaryImageTag, points)
        item.backdropImageTags?.firstOrNull()?.let { return imageUrl(item.id, it, points, "Backdrop") }
        // Artist references coming from songs carry no tag: try anyway, the artwork view handles a 404.
        if (item.isArtist) return imageUrl(item.id, null, points)
        return null
    }

    /** Transcoding fallback (HLS/AAC) for formats the phone can't decode. */
    fun streamUrl(item: Item, playSessionId: String): String? {
        val s = session ?: return null
        val url = "${activeBase ?: s.server}/Audio/${item.id}/universal".toHttpUrlOrNull() ?: return null
        return url.newBuilder()
            .addQueryParameter("UserId", s.userId)
            .addQueryParameter("DeviceId", SessionStore.deviceId)
            .addQueryParameter("ApiKey", s.token)
            .addQueryParameter("PlaySessionId", playSessionId)
            .addQueryParameter("MaxStreamingBitrate", "140000000")
            .addQueryParameter("Container", "mp3,aac,m4a|aac,m4b|aac,flac,ogg,opus,webm|opus,wav")
            .addQueryParameter("TranscodingContainer", "ts")
            .addQueryParameter("TranscodingProtocol", "hls")
            .addQueryParameter("AudioCodec", "aac")
            .build().toString()
    }

    /** The song's own file (direct, no transcoding): cached while it plays. */
    fun fileUrl(itemId: String, base: String? = activeBase, token: String? = session?.token): String? {
        base ?: return null
        token ?: return null
        val url = "$base/Audio/$itemId/stream".toHttpUrlOrNull() ?: return null
        return url.newBuilder().addQueryParameter("static", "true").addQueryParameter("ApiKey", token).build().toString()
    }

    /** Compact copy for downloads of heavy files: AAC 160 kbit/s. */
    fun compactFileUrl(itemId: String): String? {
        val s = session ?: return null
        val url = "${activeBase ?: s.server}/Audio/$itemId/stream.m4a".toHttpUrlOrNull() ?: return null
        return url.newBuilder()
            .addQueryParameter("audioCodec", "aac")
            .addQueryParameter("audioBitRate", "160000")
            .addQueryParameter("audioChannels", "2")
            .addQueryParameter("ApiKey", s.token)
            .build().toString()
    }

    // MARK: - Library

    suspend fun items(q: Map<String, String>, cacheable: Boolean = true): List<Item> = page(q, cacheable).items

    /** One page of `/Items`; pass `StartIndex` / `Limit` in `q` and read `totalRecordCount`. */
    suspend fun page(q: Map<String, String>, cacheable: Boolean = true): ItemsResult =
        get("/Items", pageQuery(q), cacheable)

    private fun pageQuery(q: Map<String, String>): Map<String, String> {
        val query = mutableMapOf(
            "userId" to userId, "Recursive" to "true", "Fields" to FIELDS, "ImageTypeLimit" to "1",
            "EnableImageTypes" to "Primary,Backdrop",
            "EnableTotalRecordCount" to if (q["StartIndex"] == null) "false" else "true",
        )
        query.putAll(q)
        return query
    }

    /** `page(q)`'s last answer, at once (null: never fetched on this device). */
    suspend fun cachedPage(q: Map<String, String>): ItemsResult? = peek("/Items", pageQuery(q))

    suspend fun cachedItems(q: Map<String, String>): List<Item>? = cachedPage(q)?.items

    /** `playlistTracks(id)`'s last answer, at once (offline too). */
    suspend fun cachedPlaylistTracks(playlistId: String): List<Item>? =
        peek<ItemsResult>("/Playlists/$playlistId/Items", mapOf("userId" to userId, "Fields" to FIELDS))?.items

    suspend fun item(id: String): Item = get("/Items/$id", mapOf("userId" to userId))

    suspend fun albumTracks(albumId: String): List<Item> =
        items(mapOf("ParentId" to albumId, "IncludeItemTypes" to "Audio", "SortBy" to "ParentIndexNumber,IndexNumber,SortName"))

    suspend fun playlistTracks(playlistId: String, cacheable: Boolean = false): List<Item> =
        get<ItemsResult>("/Playlists/$playlistId/Items", mapOf("userId" to userId, "Fields" to FIELDS), cacheable).items

    /** A station is the artist only: all their tracks, shuffled. */
    suspend fun artistStation(artistId: String): List<Item> = artistTracks(artistId).shuffled()

    suspend fun artistTracks(artistId: String): List<Item> =
        items(mapOf("ArtistIds" to artistId, "IncludeItemTypes" to "Audio", "SortBy" to "Album,ParentIndexNumber,IndexNumber,SortName"))

    suspend fun albumArtists(q: Map<String, String> = emptyMap()): List<Item> {
        // No ChildCount: unused for artists, and it makes Jellyfin take ~25 s for the whole list.
        val query = mutableMapOf("userId" to userId, "SortBy" to "SortName", "Fields" to "Genres,DateCreated")
        query.putAll(q)
        return get<ItemsResult>("/Artists/AlbumArtists", query).items
    }

    suspend fun instantMix(id: String): List<Item> =
        get<ItemsResult>("/Items/$id/InstantMix", mapOf("userId" to userId, "Limit" to "80", "Fields" to FIELDS), cacheable = false).items

    suspend fun similar(id: String, limit: Int = 12): List<Item> =
        get<ItemsResult>("/Items/$id/Similar", mapOf("userId" to userId, "Limit" to "$limit", "Fields" to FIELDS)).items

    suspend fun genres(): List<Item> = get<ItemsResult>("/MusicGenres", mapOf("userId" to userId, "SortBy" to "SortName")).items

    suspend fun lyrics(id: String): List<LyricLine>? {
        if (id.contains(":")) return SonalexApi.lyrics(id)
        return try {
            val r: LyricsResponse = get("/Audio/$id/Lyrics")
            r.lyrics?.takeIf { it.isNotEmpty() }
        } catch (e: ApiError.Http) {
            if (e.code == 404) null else throw e
        }
    }

    data class SearchResults(
        val artists: List<Item> = emptyList(),
        val albums: List<Item> = emptyList(),
        val songs: List<Item> = emptyList(),
        val playlists: List<Item> = emptyList(),
    ) {
        val isEmpty: Boolean get() = artists.isEmpty() && albums.isEmpty() && songs.isEmpty() && playlists.isEmpty()
    }

    suspend fun search(term: String): SearchResults = coroutineScope {
        val artists = async { get<ItemsResult>("/Artists", mapOf("userId" to userId, "searchTerm" to term, "Limit" to "20", "Fields" to FIELDS)) }
        val albums = async { items(mapOf("searchTerm" to term, "IncludeItemTypes" to "MusicAlbum", "Limit" to "24")) }
        val songs = async { items(mapOf("searchTerm" to term, "IncludeItemTypes" to "Audio", "Limit" to "60")) }
        val playlists = async { items(mapOf("searchTerm" to term, "IncludeItemTypes" to "Playlist", "Limit" to "20")) }
        SearchResults(artists.await().items, albums.await(), favoritesFirst(songs.await(), term), playlists.await())
    }

    /**
     * Order song hits: an exact title match first, then favourites, then the rest — keeping the
     * server's relevance order within each group (a stable sort).
     */
    fun favoritesFirst(songs: List<Item>, term: String): List<Item> {
        val q = term.trim().lowercase()
        fun rank(s: Item): Int = when {
            q.isNotEmpty() && s.title.lowercase() == q -> 0
            s.isFavoriteOnServer -> 1
            else -> 2
        }
        return songs.sortedBy(::rank)  // sortedBy is stable
    }

    /** Every playable track behind an item. */
    suspend fun tracks(item: Item): List<Item> = when (item.type) {
        ItemKind.SONG -> listOf(item)
        ItemKind.ALBUM -> albumTracks(item.id)
        ItemKind.PLAYLIST -> playlistTracks(item.id)
        ItemKind.ARTIST -> artistTracks(item.id)
        ItemKind.GENRE -> items(mapOf("GenreIds" to item.id, "IncludeItemTypes" to "Audio", "SortBy" to "Random", "Limit" to "300"), cacheable = false)
        else -> if (item.type == null && item.externalKey != null) listOf(item) else emptyList()
    }

    // MARK: - Mutations

    suspend fun setFavorite(id: String, fav: Boolean) {
        send("/UserFavoriteItems/$id", method = if (fav) "POST" else "DELETE", query = mapOf("userId" to userId), invalidates = "IsFavorite")
    }

    @Serializable
    private data class Created(@JsonNames("Id") val id: String? = null)

    suspend fun createPlaylist(name: String, ids: List<String>): String? {
        // IsPublic:false keeps a new playlist private to its owner — Jellyfin otherwise makes
        // playlists visible to every user on the server.
        val data = send("/Playlists", method = "POST",
            body = mapOf("Name" to name, "Ids" to ids, "UserId" to userId, "MediaType" to "Audio", "IsPublic" to false),
            invalidates = null)
        val id = runCatching { AppJson.decodeFromString<Created>(data.decodeToString()).id }.getOrNull()
        if (id != null) SonalexApi.syncPlaylist(id)
        PlaylistStore.changed(id)
        return id
    }

    /**
     * One-time cleanup: playlists created before private-by-default were public (visible to every
     * user on the server). Flip the signed-in user's own playlists to private; updating one they
     * don't own just fails and is ignored.
     */
    suspend fun privatizeExistingPlaylists() {
        val key = "jm.privatizedPlaylists.$userId"
        if (App.prefs.getBoolean(key, false)) return
        val playlists = runCatching { items(mapOf("IncludeItemTypes" to "Playlist", "SortBy" to "SortName"), cacheable = false) }.getOrNull() ?: return
        for (pl in playlists) {
            runCatching { send("/Playlists/${pl.id}", method = "POST", body = mapOf("Name" to pl.title, "IsPublic" to false), invalidates = null) }
        }
        App.prefs.edit().putBoolean(key, true).apply()
    }

    suspend fun addToPlaylist(playlistId: String, ids: List<String>) {
        // Only this playlist's songs are stale (the others stay cached, for offline).
        send("/Playlists/$playlistId/Items", method = "POST",
            query = mapOf("ids" to ids.joinToString(","), "userId" to userId), invalidates = "/Playlists/$playlistId/")
        SonalexApi.syncPlaylist(playlistId)
        PlaylistStore.changed(playlistId)
    }

    suspend fun removeFromPlaylist(playlistId: String, entryIds: List<String>) {
        send("/Playlists/$playlistId/Items", method = "DELETE", query = mapOf("entryIds" to entryIds.joinToString(",")),
            invalidates = "/Playlists/$playlistId/")
        SonalexApi.syncPlaylist(playlistId)
        PlaylistStore.changed(null)
    }

    /** Only used for playlists. */
    suspend fun deleteItem(id: String) {
        send("/Items/$id", method = "DELETE", invalidates = "/Playlists/$id/")
        SonalexApi.syncPlaylist(id)
        PlaylistStore.removed(id)
        PlaylistStore.changed(null)
    }

    // MARK: - Playback reporting (feeds "recently played" & play counts)

    private fun report(path: String, itemId: String, sid: String, seconds: Double, paused: Boolean) {
        if (itemId.contains(":")) return  // online songs aren't Jellyfin items
        val body = mapOf(
            "ItemId" to itemId, "PlaySessionId" to sid,
            "PositionTicks" to (seconds.coerceAtLeast(0.0) * 10_000_000).toLong(),
            "IsPaused" to paused, "CanSeek" to true, "PlayMethod" to "DirectPlay",
        )
        App.scope.launch { runCatching { send(path, method = "POST", body = body, cacheable = false, invalidates = null) } }
    }

    fun reportStart(id: String, sid: String, seconds: Double, paused: Boolean) = report("/Sessions/Playing", id, sid, seconds, paused)
    fun reportProgress(id: String, sid: String, seconds: Double, paused: Boolean) = report("/Sessions/Playing/Progress", id, sid, seconds, paused)
    fun reportStopped(id: String, sid: String, seconds: Double) = report("/Sessions/Playing/Stopped", id, sid, seconds, false)

    fun newPlaySessionId(): String = UUID.randomUUID().toString().replace("-", "")
}
