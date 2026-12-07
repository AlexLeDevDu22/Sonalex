package com.alexgarin.sonalex.player

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.Http
import com.alexgarin.sonalex.core.SessionStore
import com.alexgarin.sonalex.core.fetchBytes
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Request

/**
 * Can we reach the server right now? Online, unstable (answers, but slowly or not always), or offline
 * (no network, or the server doesn't answer). Decides whether playback sticks to the songs on this
 * device, so it's kept fresh: on every network change, every minute, and whenever a request fails.
 */
object Connectivity {
    enum class Status { ONLINE, UNSTABLE, OFFLINE }

    var status by mutableStateOf(Status.ONLINE)
        private set
    val isOffline: Boolean get() = status == Status.OFFLINE

    /** On a metered network (mobile data): automatic downloads wait for Wi-Fi. */
    val isMetered: Boolean
        get() = runCatching {
            (App.context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager).isActiveNetworkMetered
        }.getOrDefault(true)

    private var pathOK = true
    /** Last probes: answer time in seconds, null = no answer. */
    private val results = ArrayList<Double?>()
    private var lastProbe = 0L
    private var probing: Job? = null
    private var offlineGrace: Job? = null
    private var started = false
    private var lastNetwork: Network? = null

    fun start() {
        if (!started) {
            started = true
            val cm = App.context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            runCatching {
                cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) {
                        App.scope.launch {
                            val changed = lastNetwork != null && lastNetwork != network
                            lastNetwork = network
                            pathChanged(true, changed)
                        }
                    }

                    override fun onLost(network: Network) {
                        App.scope.launch { if (lastNetwork == network) pathChanged(false, true) }
                    }

                    override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {}
                })
            }
            App.scope.launch {
                while (isActive) {
                    delay(60_000)
                    probe()
                }
            }
        }
        App.scope.launch { probe() }
    }

    /** A request just failed for a network reason: look again (at most every 5 s). */
    fun requestFailed() {
        if (System.currentTimeMillis() - lastProbe < 5_000) return
        App.scope.launch { probe() }
    }

    private fun pathChanged(ok: Boolean, newNetwork: Boolean) {
        pathOK = ok
        offlineGrace?.cancel()
        offlineGrace = null
        if (ok) {
            // New network: start again from the configured server (the block may be gone now).
            if (newNetwork) SessionStore.resetActiveServer()
            App.scope.launch { probe() }
        } else {
            // A drop is very often a brief hand-off (Wi-Fi ⇄ mobile, a tunnel, a lift): don't call
            // it offline at once, or playback reacts to every hiccup.
            results.clear()
            offlineGrace = App.scope.launch {
                delay(3_000)
                if (pathOK) probe() else set(Status.OFFLINE)
            }
        }
    }

    suspend fun probe() {
        probing?.let { it.join(); return }
        val job = App.scope.launch { runProbe() }
        probing = job
        job.join()
        probing = null
    }

    private suspend fun runProbe() {
        if (!pathOK) { set(Status.OFFLINE); return }
        val base = SessionStore.activeServer ?: return
        // Three chances before calling it offline: a slow or hairpinned link drops the odd request.
        var took = ping(base) ?: ping(base) ?: ping(base)
        // Main address unreachable though the network is up (e.g. a train Wi-Fi that blocks the
        // domain): try the saved fallback address and keep using it if it answers.
        val alt = SessionStore.session?.altServer
        if (took == null && !alt.isNullOrEmpty() && SessionStore.activeServer != alt) {
            val t = ping(alt) ?: ping(alt)
            if (t != null) {
                SessionStore.switchTo(alt)
                took = t
            }
        }
        lastProbe = System.currentTimeMillis()
        results.add(took)
        while (results.size > 3) results.removeAt(0)
        if (took == null) { set(Status.OFFLINE); return }
        if (status == Status.OFFLINE) { results.clear(); results.add(took) }  // just back: older failures don't count
        val recentFailure = results.dropLast(1).any { it == null }
        set(if (took > 2.5 || recentFailure) Status.UNSTABLE else Status.ONLINE)
    }

    private suspend fun ping(base: String): Double? {
        val url = "$base/System/Ping".toHttpUrlOrNull() ?: return null
        val started = System.nanoTime()
        return try {
            val (code, _) = Http.client(6.0).fetchBytes(Request.Builder().url(url).build())
            if (code == 200) (System.nanoTime() - started) / 1e9 else null
        } catch (_: Exception) {
            null
        }
    }

    private fun set(new: Status) {
        if (new == status) return
        val old = status
        status = new
        PlayerDiagnostics.log("connectivity", mapOf("from" to old.name.lowercase(), "to" to new.name.lowercase()))
        PlayerManager.connectivityChanged(old, new)
    }
}
