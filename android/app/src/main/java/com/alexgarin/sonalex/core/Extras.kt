package com.alexgarin.sonalex.core

import android.net.Uri
import android.util.Base64
import androidx.browser.customtabs.CustomTabsIntent
import android.content.Context
import android.content.Intent
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Request
import java.security.MessageDigest
import java.security.SecureRandom

/** Where the project lives: shown on the login screen and in the profile menu. */
object AppInfo {
    const val NAME = "Sonalex"
    const val REPOSITORY = "https://github.com/AlexLeDevDu22/sonalex"
    const val SERVER_GUIDE = "https://github.com/AlexLeDevDu22/sonalex#the-sonalex-server-optional"
    const val PRIVACY = "https://github.com/AlexLeDevDu22/sonalex/blob/main/PRIVACY.md"
    const val JELLYFIN = "https://jellyfin.org"
    val version: String get() = com.alexgarin.sonalex.BuildConfig.VERSION_NAME.removeSuffix("-debug")
}

fun openUrl(context: Context, url: String) {
    runCatching {
        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }
}

// MARK: - Artist photos

/**
 * Artist photos missing from Jellyfin are looked up on Deezer's public API (no key needed).
 * Results — including "not found" — are remembered on disk so each artist is searched once.
 */
object ArtistImages {
    private const val STORE_KEY = "jm.deezerArtistPictures"
    /** Normalized artist name → Deezer 1000×1000 picture URL, or "" when Deezer has none. */
    private val known: MutableMap<String, String> by lazy {
        App.prefs.getString(STORE_KEY, null)?.let {
            runCatching { AppJson.decodeFromString(MapSerializer(String.serializer(), String.serializer()), it).toMutableMap() }.getOrNull()
        } ?: mutableMapOf()
    }
    private val inflight = HashMap<String, Deferred<String>>()

    suspend fun url(name: String, points: Float): String? {
        val key = normalize(name)
        if (key.isEmpty()) return null
        val picture = known[key] ?: inflight[key]?.await() ?: run {
            val task = App.scope.async { search(name) }
            inflight[key] = task
            val p = task.await()
            inflight.remove(key)
            known[key] = p
            App.prefs.edit().putString(STORE_KEY, AppJson.encodeToString(MapSerializer(String.serializer(), String.serializer()), known)).apply()
            p
        }
        if (picture.isEmpty()) return null
        // Deezer serves any square size from the same path.
        val px = if (points * 3 > 500) 1000 else 500
        return picture.replace("1000x1000", "${px}x$px")
    }

    private suspend fun search(name: String): String {
        val url = "https://api.deezer.com/search/artist".toHttpUrlOrNull()?.newBuilder()
            ?.addQueryParameter("q", name)?.addQueryParameter("limit", "5")?.build() ?: return ""
        val data = runCatching { Http.client(15.0).fetchBytes(Request.Builder().url(url).build()).second }.getOrNull() ?: return ""
        val artists = runCatching { (AppJson.parseToJsonElement(data.decodeToString()) as JsonObject)["data"] as? JsonArray }.getOrNull() ?: return ""
        val wanted = normalize(name)
        // Only trust an exact (accent/case-insensitive) name match, never a "close enough" artist.
        for (a in artists) {
            val o = a as? JsonObject ?: continue
            if (normalize(o["name"]?.jsonPrimitive?.contentOrNull ?: "") != wanted) continue
            val picture = o["picture_xl"]?.jsonPrimitive?.contentOrNull ?: return ""
            return if (picture.contains("/artist//")) "" else picture  // Deezer's blank placeholder
        }
        return ""
    }

    fun normalize(name: String): String {
        var s = name.folded()
        if (s.startsWith("the ")) s = s.drop(4)
        return s.filter { it.isLetterOrDigit() }
    }
}

// MARK: - Mixes & stations

/**
 * Mixes and stations are built ahead of time, so tapping their card plays instantly. Each time one
 * is used, a fresh version is prepared in the background for the next tap.
 */
object MixStore {
    const val FAVORITES = "mix:favorites"
    const val DISCOVERY = "mix:discovery"
    fun station(artistId: String) = "station:$artistId"

    private val ready = HashMap<String, List<Item>>()
    private val building = HashMap<String, Deferred<List<Item>>>()

    /** Tracks for a mix id ("mix:favorites", "mix:discovery", "station:<artistId>"). */
    suspend fun tracks(id: String): List<Item> {
        try {
            ready.remove(id)?.let { return it }
            building.remove(id)?.let { return it.await() }  // take it over: its result is ours
            return build(id)
        } finally {
            prepare(id)
        }
    }

    /** Builds `id` in the background unless it's already ready or being built. */
    fun prepare(id: String) {
        if (ready[id] != null || building[id] != null) return
        val task = App.scope.async { build(id) }
        building[id] = task
        App.scope.launch {
            val tracks = runCatching { task.await() }.getOrNull()
            // Only if nobody took this build over in the meantime.
            if (building[id] !== task) return@launch
            building.remove(id)
            if (!tracks.isNullOrEmpty()) ready[id] = tracks
        }
    }

    fun reset() {
        ready.clear()
        building.values.forEach { it.cancel() }
        building.clear()
    }

    private suspend fun build(id: String): List<Item> = when {
        id == FAVORITES -> JellyfinClient.items(mapOf("IncludeItemTypes" to "Audio", "Filters" to "IsFavorite")).shuffled()
        id == DISCOVERY -> JellyfinClient.items(mapOf("IncludeItemTypes" to "Audio", "SortBy" to "Random", "Limit" to "100"), cacheable = false)
        id.startsWith("station:") -> JellyfinClient.artistStation(id.removePrefix("station:"))
        else -> emptyList()
    }
}

// MARK: - Spotify

/**
 * Connects the user's Spotify account to their library on the server: Spotify's own sign-in page
 * (Authorization Code with PKCE, through the server owner's Spotify app: no secret on the phone),
 * then the server keeps the token and syncs likes and playlists. The page opens in a browser tab
 * and comes back through the sonalex://spotify-callback link (MainActivity).
 */
object SpotifyConnect {
    @Serializable private data class Config(val clientId: String, val redirectUri: String, val scopes: String)
    @Serializable private data class Connected(val id: String = "", val name: String = "Spotify")

    private var pending: CompletableDeferred<Uri>? = null

    /** The browser came back to the app with the sign-in result. */
    fun handleCallback(uri: Uri) {
        pending?.complete(uri)
    }

    /** Returns the Spotify account's name. */
    suspend fun connect(context: Context): String {
        val config: Config = SonalexApi.fetch("/api/me/spotify")
        val verifier = randomString(64)
        val state = randomString(16)
        val url = Uri.parse("https://accounts.spotify.com/authorize").buildUpon()
            .appendQueryParameter("client_id", config.clientId)
            .appendQueryParameter("response_type", "code")
            .appendQueryParameter("redirect_uri", config.redirectUri)
            .appendQueryParameter("code_challenge_method", "S256")
            .appendQueryParameter("code_challenge", challenge(verifier))
            .appendQueryParameter("scope", config.scopes)
            .appendQueryParameter("state", state)
            .build()
        val waiter = CompletableDeferred<Uri>()
        pending = waiter
        try {
            CustomTabsIntent.Builder().build().launchUrl(context, url)
        } catch (_: Exception) {
            openUrl(context, url.toString())
        }
        val callback = waiter.await()
        pending = null
        callback.getQueryParameter("error")?.let {
            throw Exception(if (it == "access_denied") "Spotify sign-in refused." else "Spotify: $it")
        }
        if (callback.getQueryParameter("state") != state) throw Exception("Spotify sign-in cancelled.")
        val code = callback.getQueryParameter("code") ?: throw Exception("Spotify sign-in cancelled.")
        val data = SonalexApi.send("/api/me/spotify", "POST",
            mapOf("code" to code, "verifier" to verifier, "redirectUri" to config.redirectUri), timeout = 40.0)
        return runCatching { AppJson.decodeFromString<Connected>(data.decodeToString()).name }.getOrDefault("Spotify")
    }

    /** Called when the user leaves the sign-in page without finishing. */
    fun cancel() {
        pending?.completeExceptionally(Exception("Spotify sign-in cancelled."))
        pending = null
    }

    val isWaiting: Boolean get() = pending != null

    private fun randomString(length: Int): String {
        val chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        val rnd = SecureRandom()
        return (0 until length).map { chars[rnd.nextInt(chars.length)] }.joinToString("")
    }

    private fun challenge(verifier: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray())
        return Base64.encodeToString(digest, Base64.NO_WRAP or Base64.URL_SAFE or Base64.NO_PADDING)
    }
}
