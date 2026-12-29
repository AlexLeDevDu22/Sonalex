package com.alexgarin.sonalex.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.alexgarin.sonalex.player.ConnectManager
import com.alexgarin.sonalex.player.PlayerManager
import kotlinx.serialization.Serializable
import java.util.UUID

@Serializable
data class Session(
    val server: String,
    val token: String,
    val userId: String,
    val userName: String,
    val serverName: String,
    /**
     * Optional fallback address (e.g. a direct `http://<ip>:<port>`) used when the main server
     * can't be reached on a network that blocks the domain (some train / hotel Wi-Fi).
     */
    val altServer: String? = null,
)

object SessionStore {
    private const val KEY = "jm.session"

    var session by mutableStateOf<Session?>(null)
        private set

    /**
     * The base URL requests use right now: normally `session.server`, switched to
     * `session.altServer` when the main one is unreachable on this network, and back on the next
     * network change.
     */
    var activeServer by mutableStateOf<String?>(null)
        private set

    /** Read from the playback threads (data source): plain fields, always in step with the state. */
    @Volatile var currentBase: String? = null
        private set
    @Volatile var currentToken: String? = null
        private set

    fun load() {
        session = App.prefs.getString(KEY, null)?.let { runCatching { AppJson.decodeFromString<Session>(it) }.getOrNull() }
        setActive(session?.server)
        currentToken = session?.token
    }

    private fun setActive(base: String?) {
        activeServer = base
        currentBase = base
    }

    fun signIn(s: Session) {
        session = s
        currentToken = s.token
        setActive(s.server)
        App.prefs.edit().putString(KEY, AppJson.encodeToString(Session.serializer(), s)).apply()
    }

    /** Normalize a user-typed address: trim, default to http:// when no scheme, drop a trailing /. */
    fun normalized(raw: String): String? {
        var s = raw.trim()
        if (s.isEmpty()) return null
        if (!s.contains("://")) s = "http://$s"
        s = s.trimEnd('/')
        return s.ifEmpty { null }
    }

    /** Set (or clear) the fallback address. Persisted with the session. */
    fun setAltServer(raw: String?) {
        val s = session ?: return
        val keepActive = activeServer
        signIn(s.copy(altServer = raw?.let(::normalized)))
        setActive(keepActive)
    }

    /** Switch the base URL requests use (Connectivity, once a fallback answers). */
    fun switchTo(base: String) {
        if (activeServer == base) return
        setActive(base)
        com.alexgarin.sonalex.player.PlayerDiagnostics.log("serverSwitch", mapOf("to" to base))
    }

    /** Back to the configured server (on a network change: leaving a blocking Wi-Fi). */
    fun resetActiveServer() {
        if (activeServer == session?.server) return
        setActive(session?.server)
    }

    fun logout() {
        if (session == null) return
        ConnectManager.stop()
        PlayerManager.reset()
        JellyfinClient.invalidateCache()
        FavoritesStore.reset()
        ListenLater.reset()
        PlaylistNames.reset()
        PlaylistSharing.reset()
        PlaylistStore.reset()
        PlaylistSuggestions.reset()
        MixStore.reset()
        Community.reset()
        ServerFeatures.reset()
        com.alexgarin.sonalex.widgets.Widgets.reset()
        session = null
        currentToken = null
        setActive(null)
        App.prefs.edit().remove(KEY).apply()
    }

    val deviceId: String by lazy {
        val k = "jm.deviceId"
        App.prefs.getString(k, null) ?: UUID.randomUUID().toString().uppercase().also {
            App.prefs.edit().putString(k, it).apply()
        }
    }

    var lastServer: String
        get() = App.prefs.getString("jm.lastServer", "") ?: ""
        set(v) = App.prefs.edit().putString("jm.lastServer", v).apply()

    var lastUser: String
        get() = App.prefs.getString("jm.lastUser", "") ?: ""
        set(v) = App.prefs.edit().putString("jm.lastUser", v).apply()
}
