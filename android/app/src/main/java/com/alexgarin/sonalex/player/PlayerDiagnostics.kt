package com.alexgarin.sonalex.player

import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.SonalexApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/**
 * Player events sent to the server (backend/…/logs/player-debug.log), to see what really happens on
 * the device instead of guessing. Tiny and batched; never blocks playback.
 */
object PlayerDiagnostics {
    private val pending = ArrayList<Map<String, Any?>>()
    private var flushJob: Job? = null

    fun log(event: String, info: Map<String, Any?> = emptyMap()) {
        val player = PlayerManager
        val entry = HashMap<String, Any?>()
        entry["event"] = event
        entry["at"] = System.currentTimeMillis() / 1000.0
        entry["t"] = (player.currentTime * 10).roundToInt() / 10.0
        entry["duration"] = (player.duration * 10).roundToInt() / 10.0
        entry["track"] = player.current?.title ?: ""
        entry["online"] = player.current?.isExternal ?: false
        entry["index"] = player.index
        entry["queue"] = player.queue.size
        entry["device"] = "android"
        entry.putAll(info)
        if (com.alexgarin.sonalex.BuildConfig.DEBUG) android.util.Log.i("SonalexPlayer", "$event $info")
        App.scope.launch {
            pending.add(entry)
            if (pending.size > 200) pending.subList(0, pending.size - 200).clear()
            flushJob?.cancel()
            flushJob = App.scope.launch {
                delay(2_000)
                val batch = ArrayList(pending)
                pending.clear()
                SonalexApi.sendDiagnostics(batch)
            }
        }
    }
}
