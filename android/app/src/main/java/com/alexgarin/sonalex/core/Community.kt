package com.alexgarin.sonalex.core

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.alexgarin.sonalex.MainActivity
import com.alexgarin.sonalex.R
import com.alexgarin.sonalex.player.MomentFavorite
import com.alexgarin.sonalex.player.PlayerManager
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.net.URLEncoder

// MARK: - Models (Sonalex server, backend/api/community.py)

@Serializable
data class SocialSong(
    val itemId: String? = null,
    val title: String? = null,
    val artist: String? = null,
    val album: String? = null,
    val artId: String? = null,
    val artTag: String? = null,
    val art: String? = null,
    val plays: Int? = null,
    val at: Double? = null,
    /** The viewer's own copy of a friend's song (the same file), to play it. */
    val yourItemId: String? = null,
) {
    val artworkUrl: String?
        get() = artId?.let { JellyfinClient.imageUrl(it, artTag, 60f) } ?: art
}

@Serializable
data class SocialUser(
    val id: String,
    val name: String,
    val provider: String? = null,
    val admin: Boolean? = null,
    val joinedAt: Double? = null,
    val isMe: Boolean? = null,
    val weekMinutes: Int? = null,
    val nowPlaying: SocialSong? = null,
    val moment: SocialSong? = null,
)

@Serializable
data class ListeningStats(
    val plays: Int = 0,
    val minutes: Int = 0,
    val since: Double? = null,
    val periodDays: Int = 14,
    val periodPlays: Int = 0,
    val periodMinutes: Int = 0,
    val byDay: List<Int> = emptyList(),
    val byHour: List<Int> = emptyList(),
    val topSongs: List<SocialSong> = emptyList(),
    val topArtists: List<ArtistCount> = emptyList(),
    val recent: List<SocialSong> = emptyList(),
) {
    @Serializable data class ArtistCount(val name: String, val plays: Int)
}

@Serializable
data class UserProfile(
    val id: String,
    val name: String,
    val provider: String? = null,
    val admin: Boolean? = null,
    val joinedAt: Double? = null,
    val stats: ListeningStats = ListeningStats(),
    val moment: SocialSong? = null,
    val nowPlaying: SocialSong? = null,
    val favorites: Int = 0,
    val library: Int = 0,
)

@Serializable
data class AccessRequest(
    val id: String,
    val name: String,
    val provider: String = "none",
    val deezer: Deezer? = null,
    val createdAt: Double = 0.0,
) {
    @Serializable data class Deezer(val id: String, val name: String)
}

@Serializable
data class MeInfo(
    val id: String,
    val name: String,
    val provider: String? = null,
    val admin: Boolean? = null,
    val visible: Boolean? = null,
    val spotifyConnected: Boolean? = null,
    val deezerName: String? = null,
    val onlyLiked: Boolean? = null,
    val pending: Int? = null,
)

@Serializable data class TrackSharer(val id: String, val name: String, val liked: Boolean = false)

enum class MusicService(val raw: String, val title: String) {
    SPOTIFY("spotify", "Spotify"), DEEZER("deezer", "Deezer"), NONE("none", "None")
}

@Serializable private data class PlaylistNamesResponse(val playlistNames: Map<String, String>? = null)
@Serializable private data class SharedResponse(val shared: Map<String, SharedPlaylistInfo> = emptyMap())
@Serializable private data class SharesResponse(val shares: List<ShareMember> = emptyList())
@Serializable private data class UsersResponse(val users: List<SocialUser> = emptyList())
@Serializable private data class RequestsResponse(val requests: List<AccessRequest> = emptyList())
@Serializable private data class SharersResponse(val users: List<TrackSharer> = emptyList())

// MARK: - Playlist name overrides

/**
 * Personal display names for playlists. A shared/imported playlist (e.g. a Spotify one by someone
 * else) keeps its real name on the server; the user can give it their own name just for themselves.
 */
object PlaylistNames {
    val overrides = mutableStateMapOf<String, String>()

    suspend fun load() {
        val r = runCatching { SonalexApi.fetch<PlaylistNamesResponse>("/api/me/playlist-names") }.getOrNull() ?: return
        overrides.clear()
        overrides.putAll(r.playlistNames ?: emptyMap())
    }

    fun name(id: String): String? = overrides[id]

    fun reset() = overrides.clear()

    suspend fun rename(id: String, name: String?) {
        val clean = (name ?: "").trim()
        if (clean.isEmpty()) overrides.remove(id) else overrides[id] = clean
        runCatching { SonalexApi.send("/api/me/playlist-name", "PUT", mapOf("playlistId" to id, "name" to clean)) }
    }
}

/** What to show for this item: a playlist's personal name override if the user set one, else its real title. */
val Item.displayTitle: String
    get() = if (isPlaylist) PlaylistNames.name(id) ?: title else title

// MARK: - Playlist sharing

@Serializable data class ShareMember(val id: String, val name: String? = null, val canEdit: Boolean = false)
@Serializable data class SharedPlaylistInfo(val owner: String? = null, val ownerName: String? = null, val canEdit: Boolean = false)

/**
 * Playlist sharing between users on the same server. Jellyfin keeps the owner and the access list;
 * Sonalex also remembers, for each playlist shared *with me*, who owns it and whether I may edit it.
 */
object PlaylistSharing {
    /** playlistId → info, for playlists someone else shared with me. */
    val sharedWithMe = mutableStateMapOf<String, SharedPlaylistInfo>()

    suspend fun load() {
        val r = runCatching { SonalexApi.fetch<SharedResponse>("/api/me/shared-playlists") }.getOrNull() ?: return
        sharedWithMe.clear()
        sharedWithMe.putAll(r.shared)
    }

    fun reset() = sharedWithMe.clear()

    /** A playlist in my library is mine unless someone else shared it with me. */
    fun isMine(playlistId: String): Boolean = sharedWithMe[playlistId] == null
    fun sharedBy(playlistId: String): SharedPlaylistInfo? = sharedWithMe[playlistId]
    /** Whether I'm allowed to change this playlist (always, if it's mine). */
    fun canEdit(playlistId: String): Boolean = sharedWithMe[playlistId]?.canEdit ?: true

    suspend fun members(playlistId: String): List<ShareMember> =
        runCatching { SonalexApi.fetch<SharesResponse>("/api/me/playlists/$playlistId/shares").shares }.getOrDefault(emptyList())

    suspend fun setShare(playlistId: String, userId: String, canEdit: Boolean) {
        SonalexApi.send("/api/me/playlists/$playlistId/shares", "PUT", mapOf("userId" to userId, "canEdit" to canEdit))
    }

    suspend fun removeShare(playlistId: String, userId: String) {
        SonalexApi.send("/api/me/playlists/$playlistId/shares/$userId", "DELETE")
    }

    /** Upload a custom cover (JPEG) for a playlist the user owns or may edit. */
    suspend fun setCover(playlistId: String, jpeg: ByteArray) {
        SonalexApi.sendData("/api/me/playlists/$playlistId/cover", jpeg, "image/jpeg")
    }
}

// MARK: - Store

/**
 * The other people on this server (when it has several users): who they are, what they listen to,
 * and — for the server's owner — who's asking to join.
 */
object Community {
    var me by mutableStateOf<MeInfo?>(null); private set
    var users by mutableStateOf<List<SocialUser>>(emptyList()); private set
    var requests by mutableStateOf<List<AccessRequest>>(emptyList()); private set
    /**
     * The viewer's own item id of a song a friend is playing right now → those friends. Lets any
     * library or playlist row light up when someone else is listening to that exact song.
     */
    var listeningByItem by mutableStateOf<Map<String, List<SocialUser>>>(emptyMap()); private set

    private var presenceJob: Job? = null
    private const val SEEN_KEY = "community.seenRequests"

    val isAdmin: Boolean get() = me?.admin == true
    val friends: List<SocialUser> get() = users.filter { it.isMe != true }

    suspend fun refreshMe() {
        if (!ServerFeatures.accounts) return
        me = runCatching { SonalexApi.fetch<MeInfo>("/api/me") }.getOrNull()
        if (isAdmin) {
            Notifier.wantPermission = true
            refreshRequests()
        }
    }

    suspend fun refreshUsers() {
        if (!ServerFeatures.accounts) return
        val r = runCatching { SonalexApi.fetch<UsersResponse>("/api/social/users") }.getOrNull() ?: return
        users = r.users
        val map = HashMap<String, MutableList<SocialUser>>()
        for (u in r.users) if (u.isMe != true) u.nowPlaying?.yourItemId?.let { map.getOrPut(it) { mutableListOf() }.add(u) }
        listeningByItem = map
    }

    /** While the app is in front, keep friends' "now playing" fresh so the live highlights stay current. */
    fun startPresence() {
        if (!ServerFeatures.accounts || presenceJob != null) return
        presenceJob = App.scope.launch {
            while (isActive) {
                refreshUsers()
                delay(30_000)
            }
        }
    }

    fun stopPresence() {
        presenceJob?.cancel()
        presenceJob = null
    }

    /** The owner's pending requests; a notification for each one not seen yet. */
    suspend fun refreshRequests() {
        if (!isAdmin) return
        val r = runCatching { SonalexApi.fetch<RequestsResponse>("/api/admin/requests") }.getOrNull() ?: return
        requests = r.requests
        val seen = (App.prefs.getStringSet(SEEN_KEY, emptySet()) ?: emptySet()).toMutableSet()
        for (request in r.requests) {
            if (request.id !in seen) {
                Notifier.post("New user", "${request.name} wants to join your server", "request-${request.id}")
                seen += request.id
            }
        }
        App.prefs.edit().putStringSet(SEEN_KEY, seen.toList().takeLast(200).toSet()).apply()
    }

    /** A request just arrived (Connect told this device). */
    fun requestArrived() {
        App.scope.launch { refreshRequests() }
    }

    suspend fun approve(request: AccessRequest) {
        SonalexApi.send("/api/admin/requests/${request.id}/approve", "POST", timeout = 60.0)
        requests = requests.filter { it.id != request.id }
        ToastCenter.show("${request.name} can now sign in", Sym.personAdd)
        refreshUsers()
    }

    suspend fun deny(request: AccessRequest) {
        SonalexApi.send("/api/admin/requests/${request.id}/deny", "POST")
        requests = requests.filter { it.id != request.id }
    }

    suspend fun setVisible(visible: Boolean) {
        runCatching { SonalexApi.send("/api/me/visible", "PUT", mapOf("visible" to visible)) }
        refreshMe()
    }

    /** Keep only liked songs (saves space), or sync the whole library. The server re-syncs after. */
    suspend fun setOnlyLiked(onlyLiked: Boolean) {
        runCatching { SonalexApi.send("/api/me/library-scope", "PUT", mapOf("onlyLiked" to onlyLiked)) }
        refreshMe()
    }

    suspend fun profile(userId: String): UserProfile = SonalexApi.fetch("/api/social/users/$userId")

    /** The other users who have this song (one of the user's), and whether they like it. */
    suspend fun sharers(track: Item): List<TrackSharer> {
        if (!ServerFeatures.accounts || track.isExternal) return emptyList()
        return runCatching { SonalexApi.fetch<SharersResponse>("/api/social/track/${track.id}").users }.getOrDefault(emptyList())
    }

    fun reset() {
        stopPresence()
        me = null
        users = emptyList()
        requests = emptyList()
        listeningByItem = emptyMap()
    }

    // MARK: Signing up (no account yet: plain requests to the server's address)

    @Serializable
    data class ServerInfo(
        val signups: Boolean = false,
        val serverName: String? = null,
        val owner: String? = null,
        val providers: Providers = Providers(),
    ) {
        @Serializable data class Providers(val spotify: Boolean = false, val deezer: Boolean = false, val none: Boolean = true)
    }

    @Serializable data class SignUp(val server: String, val id: String, val secret: String, val name: String)
    @Serializable data class RequestStatus(val status: String, val name: String = "")
    @Serializable private data class Created(val id: String, val secret: String, val name: String)

    class SignUpError(message: String) : Exception(message) {
        companion object {
            val notJellyfin get() = SignUpError("No Jellyfin server answers at this address.")
            val noSonalex get() = SignUpError("This Jellyfin server doesn't run the Sonalex server: ask its owner for an account.")
            val closed get() = SignUpError("This server doesn't take new users.")
        }
    }

    private suspend fun call(server: String, path: String, method: String = "GET", body: Any? = null): ByteArray {
        val url = (server + "/sonalex" + path).toHttpUrlOrNull() ?: throw ApiError.BadUrl
        val builder = Request.Builder().url(url)
        if (method != "GET") builder.method(method, jsonOf(body).toString().toRequestBody("application/json".toMediaType()))
        val (code, data) = try {
            Http.client(30.0).fetchBytes(builder.build())
        } catch (e: Exception) {
            throw ApiError.Unreachable
        }
        if (code !in 200..299) {
            val detail = runCatching {
                (AppJson.parseToJsonElement(data.decodeToString()) as? JsonObject)?.get("detail")?.jsonPrimitive?.contentOrNull
            }.getOrNull()
            if (code == 404 && detail == null) throw SignUpError.noSonalex
            throw SignUpError(detail ?: "Server error ($code).")
        }
        return data
    }

    /** Checks the address: a Jellyfin server, with the Sonalex server, that takes new users. */
    suspend fun serverInfo(server: String): ServerInfo {
        val url = "$server/System/Info/Public".toHttpUrlOrNull() ?: throw SignUpError.notJellyfin
        val (code, data) = try {
            Http.client(20.0).fetchBytes(Request.Builder().url(url).build())
        } catch (e: Exception) {
            throw ApiError.Unreachable
        }
        if (code != 200) throw SignUpError.notJellyfin
        // 200 isn't enough: a relay or another app can answer 200. Check it's really Jellyfin.
        val json = runCatching { AppJson.parseToJsonElement(data.decodeToString()) as? JsonObject }.getOrNull()
        fun str(k: String) = json?.get(k)?.jsonPrimitive?.contentOrNull
        val isJellyfin = !str("Version").isNullOrEmpty() || !str("Id").isNullOrEmpty() ||
            str("ProductName")?.contains("jellyfin", ignoreCase = true) == true
        if (!isJellyfin) throw SignUpError.notJellyfin
        val info = AppJson.decodeFromString<ServerInfo>(call(server, "/api/accounts/info").decodeToString())
        if (!info.signups) throw SignUpError.closed
        return info
    }

    suspend fun requestAccount(server: String, name: String, password: String, service: MusicService,
                               deezer: String?, spotifyToken: String? = null): SignUp {
        val body = mutableMapOf<String, Any>("name" to name, "password" to password, "provider" to service.raw)
        if (deezer != null) body["deezer"] = deezer
        if (!spotifyToken.isNullOrEmpty()) body["spotifyToken"] = spotifyToken
        val r = AppJson.decodeFromString<Created>(call(server, "/api/accounts/request", "POST", body).decodeToString())
        return SignUp(server, r.id, r.secret, r.name)
    }

    suspend fun status(signUp: SignUp): RequestStatus {
        val path = "/api/accounts/request/${signUp.id}?secret=${URLEncoder.encode(signUp.secret, "UTF-8")}"
        return AppJson.decodeFromString(call(signUp.server, path).decodeToString())
    }

    /** A request that's still waiting (the app may be closed meanwhile). */
    var pendingSignUp: SignUp?
        get() = App.prefs.getString("community.signUp", null)?.let { runCatching { AppJson.decodeFromString<SignUp>(it) }.getOrNull() }
        set(value) {
            App.prefs.edit().apply {
                if (value == null) remove("community.signUp") else putString("community.signUp", AppJson.encodeToString(SignUp.serializer(), value))
            }.apply()
        }
}

// MARK: - Notifications

/**
 * Local notifications: a new user asking to join (for the owner), an account accepted. Shown while
 * the app runs or plays in the background; a server can't push to a closed app.
 */
object Notifier {
    private const val CHANNEL = "community"

    /** The activity asks for the notification permission (Android 13+) when this turns true. */
    var wantPermission by mutableStateOf(false)

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = App.context.getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Friends & server", NotificationManager.IMPORTANCE_DEFAULT))
        }
    }

    fun post(title: String, body: String, id: String) {
        val ctx = App.context
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return
        ensureChannel()
        val open = PendingIntent.getActivity(ctx, 0, Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val n = NotificationCompat.Builder(ctx, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_sonalex)
            .setContentTitle(title)
            .setContentText(body)
            .setAutoCancel(true)
            .setContentIntent(open)
            .build()
        runCatching { NotificationManagerCompat.from(ctx).notify(id.hashCode(), n) }
    }
}

// MARK: - Reporting what's played

/**
 * Tells the server what this device plays (for the profiles and the owner's stats): each song once
 * it's over, with how long it was heard, and the song of the moment when it changes.
 */
object SocialReporter {
    private var job: Job? = null
    private var current: Item? = null
    /** Where the song was played from ("playlist:…"): the server keeps when each playlist was last used. */
    private var source: String? = null
    private var prefetched: String? = null
    private var listened = 0.0
    private var startedAt = System.currentTimeMillis()
    private const val MOMENT_KEY = "community.sentMoment"

    fun start() {
        if (job != null) return
        job = App.scope.launch {
            while (isActive) {
                delay(5_000)
                tick()
            }
        }
    }

    /** App going to the background: report now. */
    fun flushNow() = tick()

    private fun tick() {
        val player = PlayerManager
        // The device that makes the sound reports it, not the ones controlling it.
        val track = if (player.isRemote) null else player.current
        if (track?.id != current?.id) {
            flush()
            current = track
            source = player.sourceId
            listened = 0.0
            startedAt = System.currentTimeMillis()
        }
        // Ask ahead whether a ★ on this song (or the next) should offer a playlist: instant then.
        if (track != null && track.id != prefetched) {
            prefetched = track.id
            PlaylistSuggestions.prefetch(track)
            PlaylistSuggestions.prefetch(player.upcoming.firstOrNull()?.track)
        }
        if (track != null && player.isPlaying && !player.isBuffering) listened += 5
        if (!ServerFeatures.accounts) return
        reportMoment()
    }

    private fun flush() {
        val track = current ?: return
        MomentFavorite.listened(track, listened)
        if (!ServerFeatures.accounts || listened < 10) return
        val body = mutableMapOf<String, Any>("title" to track.title, "artist" to track.artistLine, "listened" to listened,
            "duration" to track.duration, "at" to startedAt / 1000.0)
        if (!track.isExternal) body["itemId"] = track.id
        source?.let { body["sourceId"] = it }
        track.album?.let { body["album"] = it }
        track.albumId?.let { body["artId"] = it }
        track.albumPrimaryImageTag?.let { body["artTag"] = it }
        track.externalArt?.let { body["art"] = it }
        App.scope.launch { runCatching { SonalexApi.send("/api/me/plays", "POST", body) } }
    }

    private fun reportMoment() {
        val moment = MomentFavorite.current
        if (moment?.id == App.prefs.getString(MOMENT_KEY, null)) return
        App.prefs.edit().putString(MOMENT_KEY, moment?.id).apply()
        val body = mutableMapOf<String, Any>()
        if (moment != null) {
            body["title"] = moment.title
            body["artist"] = moment.artistLine
            if (!moment.isExternal) body["itemId"] = moment.id
            moment.albumId?.let { body["artId"] = it }
            moment.albumPrimaryImageTag?.let { body["artTag"] = it }
            moment.externalArt?.let { body["art"] = it }
        }
        App.scope.launch { runCatching { SonalexApi.send("/api/me/moment", "PUT", body) } }
    }
}

/** Unused helper kept for clarity of JSON booleans in messages. */
internal fun JsonObject.bool(key: String): Boolean? = this[key]?.jsonPrimitive?.booleanOrNull
