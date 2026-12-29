package com.alexgarin.sonalex.player

import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.AppJson
import com.alexgarin.sonalex.core.Community
import com.alexgarin.sonalex.core.FavoritesStore
import com.alexgarin.sonalex.core.Http
import com.alexgarin.sonalex.core.ServerFeatures
import com.alexgarin.sonalex.core.SessionStore
import com.alexgarin.sonalex.core.jsonOf
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlin.math.roundToInt

/**
 * "Sonalex Connect": every device of the account stays connected to the server; one device plays,
 * the others show what it plays and control it. Playback can be moved from one to another — between
 * Android phones, iPhones and Macs alike (same messages as the iOS app).
 */
object ConnectManager {
    @Serializable
    data class Device(val id: String, val name: String, val kind: String = "phone", val volume: Double? = null)

    var devices by mutableStateOf<List<Device>>(emptyList()); private set
    var activeId by mutableStateOf<String?>(null); private set
    var connected by mutableStateOf(false); private set

    val myId: String get() = SessionStore.deviceId

    /** Another device is playing: this one is a remote control. */
    val isRemote: Boolean get() = activeId != null && activeId != myId
    val activeDevice: Device? get() = devices.firstOrNull { it.id == activeId }
    val hasOtherDevices: Boolean get() = devices.any { it.id != myId }

    val deviceKind: String get() = if (App.isTablet) "tablet" else "phone"

    private const val NAME_KEY = "connect.deviceName"

    /** Name shown to the other devices: the one set in the app, else the phone's own name. */
    val deviceName: String
        get() = App.prefs.getString(NAME_KEY, null)?.trim()?.takeIf { it.isNotEmpty() } ?: defaultDeviceName

    val defaultDeviceName: String
        get() {
            val system = runCatching { Settings.Global.getString(App.context.contentResolver, Settings.Global.DEVICE_NAME) }.getOrNull()
            if (!system.isNullOrBlank()) return system
            val user = SessionStore.session?.userName?.replaceFirstChar { it.uppercase() }
            return if (user != null) "$user’s ${App.deviceModel}" else App.deviceModel
        }

    /** Renames this device (empty = back to the automatic name) and tells the other devices. */
    fun rename(name: String) {
        val trimmed = name.trim()
        App.prefs.edit().apply { if (trimmed.isEmpty()) remove(NAME_KEY) else putString(NAME_KEY, trimmed) }.apply()
        socket?.close(1001, null)  // the loop reconnects with the new name
    }

    private val client: OkHttpClient by lazy {
        // Pings every 10 s: a socket that died silently (phone asleep, network change) fails fast.
        Http.client.newBuilder().pingInterval(10, TimeUnit.SECONDS).readTimeout(0, TimeUnit.MILLISECONDS).build()
    }
    private var socket: WebSocket? = null
    private var loop: Job? = null
    private var levels: Job? = null
    private var stateJob: Job? = null
    private var graceJob: Job? = null
    private var lastProgress = 0L
    private var justConnected = false
    private var wakeRequested = false
    private var lastForcedReconnect = 0L

    // MARK: Lifecycle

    fun start() {
        if (loop != null) return
        loop = App.scope.launch { run() }
        levels = App.scope.launch { shareLevels() }
    }

    /** App back to the front, network change: if the link may have broken, reconnect now. */
    fun checkConnection() {
        if (loop == null) { start(); return }
        if (!connected) reconnectNow()
    }

    private fun reconnectNow() {
        // Never more than one forced reconnect every 10 s.
        if (System.currentTimeMillis() - lastForcedReconnect < 10_000 && connected) return
        lastForcedReconnect = System.currentTimeMillis()
        wakeRequested = true
        socket?.cancel()
    }

    fun stop() {
        loop?.cancel()
        loop = null
        levels?.cancel()
        SoundLevels.shared = false
        socket?.close(1001, null)
        socket = null
        val wasRemote = isRemote
        connected = false
        devices = emptyList()
        activeId = null
        if (wasRemote) PlayerManager.remoteEnded()
    }

    /** Visualizer: while this device plays, its bars ~20×/s so the others show the same. */
    private suspend fun shareLevels() {
        while (App.scope.isActive) {
            val share = connected && activeId == myId && hasOtherDevices && PlayerManager.isPlaying
            SoundLevels.shared = share
            if (!share) { delay(1_000); continue }
            delay(50)
            val spectrum = SoundLevels.spectrum() ?: continue
            fun short(v: Float) = (v * 100).roundToInt() / 100.0
            send(mapOf("type" to "viz", "b" to SoundLevels.bands(spectrum).map(::short), "s" to spectrum.map(::short)))
        }
    }

    private suspend fun run() {
        var backoff = 1.0
        while (App.scope.isActive) {
            // No Sonalex server next to this Jellyfin: no Connect (checked again now and then).
            val s = SessionStore.session
            val base = SessionStore.activeServer ?: s?.server
            if (!ServerFeatures.companion || s == null || base == null) {
                delay(3_000)
                continue
            }
            val url = "$base/sonalex/api/connect".toHttpUrlOrNull()?.newBuilder()
                ?.addQueryParameter("ApiKey", s.token)
                ?.addQueryParameter("deviceId", myId)
                ?.addQueryParameter("name", deviceName)
                ?.addQueryParameter("kind", deviceKind)
                ?.addQueryParameter("volume", String.format(Locale.US, "%.2f", PlayerManager.volume))
                ?.build() ?: return
            val closed = CompletableDeferred<Unit>()
            val ws = client.newWebSocket(Request.Builder().url(url).build(), object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) {
                    App.scope.launch {
                        if (socket !== webSocket) return@launch
                        connected = true
                        graceJob?.cancel()
                        justConnected = true
                        backoff = 1.0
                    }
                }

                override fun onMessage(webSocket: WebSocket, text: String) {
                    App.scope.launch { if (socket === webSocket) handle(text) }
                }

                override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                    webSocket.close(1000, null)
                    closed.complete(Unit)
                }

                override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                    closed.complete(Unit)
                }

                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                    closed.complete(Unit)
                }
            })
            socket = ws
            closed.await()
            if (socket === ws) socket = null
            connected = false
            // Keep showing the other device for a few seconds: a quick reconnect must not make the
            // interface flip to "paused" and back.
            graceJob?.cancel()
            graceJob = App.scope.launch {
                delay(6_000)
                if (connected) return@launch
                val wasRemote = isRemote
                devices = emptyList()
                activeId = null
                if (wasRemote) PlayerManager.remoteEnded()
            }
            // Wait before retrying — unless something asked to reconnect right away.
            withTimeoutOrNull(if (wakeRequested) 200L else (backoff * 1000).toLong()) {
                while (!wakeRequested) delay(250)
            }
            if (wakeRequested) {
                wakeRequested = false
                backoff = 1.0
            } else {
                backoff = minOf(backoff * 2, 15.0)
            }
        }
    }

    // MARK: Incoming

    private fun handle(text: String) {
        val msg = runCatching { AppJson.parseToJsonElement(text).jsonObject }.getOrNull() ?: return
        val type = msg["type"]?.jsonPrimitive?.contentOrNull ?: return
        val player = PlayerManager
        when (type) {
            "devices" -> {
                val wasRemote = isRemote
                devices = runCatching { AppJson.decodeFromJsonElement(ListSerializer(Device.serializer()), msg["devices"]!!) }.getOrDefault(emptyList())
                val newActive = msg["active"]?.jsonPrimitive?.contentOrNull
                // Don't lose our own "active" status to a listing sent before our claim was seen.
                if (!(activeId == myId && newActive == null)) activeId = newActive
                // Only one device may make sound: if another one started playing while we were away
                // (asleep, offline…), it wins and this one stops.
                if (activeId != null && activeId != myId && player.hasLocalAudio) player.releaseToRemote()
                // Back online with a song loaded here and nobody else playing: we're the playing
                // device again (the server may have forgotten after a restart).
                if (justConnected) {
                    justConnected = false
                    if (newActive == null && player.hasLocalAudio && (activeId == myId || player.isPlaying)) claimIfNeeded(force = true)
                }
                if (wasRemote && !isRemote) player.remoteEnded()
            }
            "state" -> {
                msg["from"]?.jsonPrimitive?.contentOrNull?.let { if (it != myId) activeId = it }
                if (isRemote) decodeState(msg["state"])?.let(player::applyRemote)
            }
            "progress" -> {
                if (!isRemote) return
                player.applyRemoteProgress(
                    msg["time"]?.jsonPrimitive?.doubleOrNull, msg["isPlaying"]?.jsonPrimitive?.booleanOrNull,
                    msg["duration"]?.jsonPrimitive?.doubleOrNull, msg["index"]?.jsonPrimitive?.intOrNull,
                )
            }
            "viz" -> {
                if (!isRemote) return
                runCatching { msg["s"]!!.jsonArray.map { it.jsonPrimitive.content.toFloat() } }.getOrNull()
                    ?.let { SoundLevels.pushRemote(it.toFloatArray()) }
            }
            "command" -> {
                if (isRemote) return
                ConnectCommand.fromJson(msg["command"])?.let(player::execute)
            }
            "takeover" -> {
                activeId = myId
                decodeState(msg["state"])?.let(player::takeOver)
            }
            "release" -> {
                if (activeId == myId) activeId = null
                player.releaseToRemote()
            }
            // Someone asks to join the server (this user is its owner).
            "accountRequest" -> Community.requestArrived()
            "favorite" -> {
                // Another device (un)favorited a song: show it here at once.
                val ids = runCatching { msg["ids"]!!.jsonArray.mapNotNull { it.jsonPrimitive.contentOrNull } }.getOrNull() ?: return
                val value = msg["value"]?.jsonPrimitive?.booleanOrNull ?: return
                FavoritesStore.applyRemote(ids, value)
            }
        }
    }

    private fun decodeState(element: JsonElement?): ConnectState? =
        element?.let { runCatching { AppJson.decodeFromJsonElement(ConnectState.serializer(), it) }.getOrNull() }

    // MARK: Outgoing

    private fun send(msg: Map<String, Any?>) {
        if (!connected) return
        socket?.send(jsonOf(msg).toString())
    }

    /** This device starts making sound: it becomes the playing device (the previous one stops). */
    fun claimIfNeeded(force: Boolean = false) {
        if (!connected || (!force && activeId == myId)) return
        activeId = myId
        send(mapOf("type" to "claim"))
        stateDidChange()
    }

    /** Queue / track changed on the playing device: share it (debounced). */
    fun stateDidChange() {
        if (!connected || activeId != myId) return
        stateJob?.cancel()
        stateJob = App.scope.launch {
            delay(250)
            val state = AppJson.encodeToJsonElement(ConnectState.serializer(), PlayerManager.connectSnapshot())
            send(mapOf("type" to "state", "state" to state))
        }
    }

    /** Position / play-pause on the playing device (immediately on changes, else every few seconds). */
    fun sendProgress(force: Boolean = false) {
        if (!connected || activeId != myId || !hasOtherDevices) return
        val now = System.currentTimeMillis()
        if (!force && now - lastProgress < 4_000) return
        lastProgress = now
        val p = PlayerManager
        send(mapOf("type" to "progress", "time" to p.currentTime, "isPlaying" to p.isPlaying, "duration" to p.duration, "index" to p.index))
    }

    /** This device's playback volume changed: the others show it. */
    fun reportVolume(level: Double) {
        send(mapOf("type" to "volume", "level" to (level * 100).roundToInt() / 100.0))
    }

    /** Tells the other devices a song's favorite state changed. */
    fun sendFavorite(ids: List<String>, value: Boolean) {
        send(mapOf("type" to "favorite", "ids" to ids, "value" to value))
    }

    fun send(command: ConnectCommand) {
        send(mapOf("type" to "command", "command" to command.toJson()))
    }

    /** Move playback to another device (or to this one). */
    fun transfer(deviceId: String) {
        send(mapOf("type" to "transfer", "to" to deviceId))
    }
}

/** Unused parse guard for objects (kept small). */
private fun JsonElement?.obj(): JsonObject? = this as? JsonObject
