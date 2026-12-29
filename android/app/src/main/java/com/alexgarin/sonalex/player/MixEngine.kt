@file:OptIn(UnstableApi::class)

package com.alexgarin.sonalex.player

import android.media.MediaCodecList
import android.net.Uri
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.AppJson
import com.alexgarin.sonalex.core.Http
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.SonalexApi
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import okhttp3.Request
import java.io.File
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * Mix mode playback: the Sonalex server renders each song as gapless *pieces* (the song, with the
 * DJ transition from the previous one at its start; see backend/api/automix.py). A second ExoPlayer
 * plays them back to back (gapless). PlayerManager stays the source of truth for the queue; the
 * engine takes a song over from the plain player a few seconds after it starts (so playback is
 * instant), crossfading in sync, and reports song time, song changes and its state back.
 */
object MixEngine {
    /** The engine plays (ExoPlayer stays paused on the same song). */
    var active = false
        private set
    var volume: Float = 1f
        set(value) {
            field = value
            if (!fading) engine?.volume = value
        }
    /** Jellyfin play session of the song the engine plays. */
    var session: String = JellyfinClient.newPlaySessionId()
        private set

    private data class Spec(val entryId: String, val prevId: String?, val start: Double, val until: Double?, val nextId: String?)

    private class Piece(
        val entryId: String,
        val file: File,
        val xStart: Double,          // song time = piece time − xStart
        val outgoingUntil: Double,   // piece time until which the previous song is still heard
        val outgoing: Item?,
        val endsAt: Double,          // song time at the end of the piece
        val cut: Double,             // song time where it hands over to the next song
        val duration: Double,        // the song's duration
        val plannedNextId: String?,
        val specKey: String,
    ) {
        /** The previous song's time and duration when this piece starts (it is still heard first). */
        var outgoingFrom = 0.0
        var outgoingDuration = 0.0
        /** Piece length in seconds (the song time at its end, in piece time). */
        val length: Double get() = max(0.5, endsAt + xStart)
    }

    @Serializable
    private data class SegmentInfo(
        val ok: Boolean = false, val reason: String? = null, val id: String? = null, val url: String? = null,
        val xStart: Double? = null, val outgoingUntil: Double? = null, val endsAt: Double? = null, val cut: Double? = null,
        val duration: Double? = null,
    )

    @Serializable private data class Meta(val xStart: Double, val outgoingUntil: Double)

    private class Unavailable(reason: String) : Exception(reason)

    private var engine: ExoPlayer? = null
    /** Scheduled in the engine player (same order as its items); downloaded but not scheduled yet. */
    private val pieces = ArrayList<Piece>()
    private val ready = ArrayList<Piece>()
    private var requesting = false
    private var requestStarted = 0L
    private var failures = 0
    private var retryAfter = 0L
    private var generation = 0
    private var requestGen = 0
    private var lastRequested: Triple<String, Double, String?>? = null
    private var ticker: Job? = null
    private var wantsToPlay = false
    private var currentEntryId: String? = null
    private var lastSongTime = 0.0
    private var lastState: Pair<Boolean, Boolean>? = null
    private var fading = false
    /** Taking over from the plain player: the first piece, waiting for its moment. */
    private var takeover: Job? = null
    /** How far ahead the engine takes over from the plain player (grows when it came too late). */
    private var handOverLead = FIRST_LEAD
    private var unavailableUntil = 0L
    private const val FIRST_LEAD = 3.0
    private const val SCHEDULE_LEAD = 8.0

    private val cacheDir: File by lazy { File(App.context.cacheDir, "mix").apply { mkdirs(); clean(this) } }

    private fun player(): ExoPlayer = engine ?: ExoPlayer.Builder(App.context, LevelsRenderersFactory(App.context))
        .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build(), false)
        .setHandleAudioBecomingNoisy(true)
        .setWakeMode(C.WAKE_MODE_LOCAL)
        .build()
        .also { p ->
            p.volume = volume
            p.addListener(object : Player.Listener {
                override fun onPlaybackStateChanged(state: Int) = tick()
                override fun onIsPlayingChanged(isPlaying: Boolean) = tick()
            })
            engine = p
        }

    private fun key(entryId: String?): String? {
        val entry = PlayerManager.queue.firstOrNull { it.id == entryId } ?: return null
        return entry.track.externalKey ?: entry.track.id
    }

    /** The song a transition goes to (none with repeat-one or at the end of the queue). */
    private fun transitionTarget(after: String): QueueEntry? {
        val m = PlayerManager
        if (m.repeatMode == RepeatMode.ONE) return null
        val i = m.queue.indexOfFirst { it.id == after }
        if (i < 0) return null
        if (i + 1 < m.queue.size) return m.queue[i + 1]
        return if (m.repeatMode == RepeatMode.ALL) m.queue.firstOrNull() else null
    }

    // MARK: - Control (called by PlayerManager)

    fun play() {
        if (!active) return
        wantsToPlay = true
        engine?.play()
        report(true, buffering = pieces.isEmpty())
    }

    fun pause() {
        wantsToPlay = false
        engine?.pause()
        if (active) report(false, buffering = false)
    }

    fun stop() {
        resetPlayback()
        active = false
        wantsToPlay = false
        ticker?.cancel()
        ticker = null
        engine?.stop()
        engine?.clearMediaItems()
        PlayerManager.mixProgress = null
        PlayerManager.mixOutgoing = null
    }

    /** A seek while the engine plays: the plain player takes the song back there, then the engine again. */
    fun seek(seconds: Double) {
        val entry = currentEntryId ?: return
        val playing = wantsToPlay
        stop()
        PlayerManager.engineGaveBack(entry, seconds, playing)
    }

    /**
     * The queue changed: pieces downloaded but not scheduled yet (and any on the way) may lead to
     * the old next song — drop them and ask again. What is already scheduled plays as planned.
     */
    fun queueChanged() {
        if (!active) return
        requestGen++
        requesting = false
        lastRequested = null
        ready.clear()
        tick()
    }

    /** Mix toggled: carry on with the other player at the same place. */
    fun switchEngine() {
        val m = PlayerManager
        if (m.mixEnabled) {
            val entry = m.currentEntry ?: return
            if (m.isPlaying && !active) handOverSoon(entry)
        } else if (active) {
            handBack()
        }
    }

    /**
     * The server renders the pieces in ALAC, which many Android devices can't decode: they would
     * play in silence. There, the plain player keeps the song.
     */
    private val playable: Boolean by lazy {
        val ok = runCatching {
            MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.any { c ->
                !c.isEncoder && c.supportedTypes.any { it.equals("audio/alac", ignoreCase = true) }
            }
        }.getOrDefault(false)
        if (!ok) PlayerDiagnostics.log("mixNotPlayable", mapOf("missing" to "alac"))
        ok
    }

    /** ExoPlayer just started `entry`: take over in sync a few seconds later. */
    fun handOverSoon(entry: QueueEntry) {
        if (!playable) return
        if (!PlayerManager.engineMode || active || System.currentTimeMillis() < unavailableUntil) return
        takeover?.cancel()
        val at = PlayerManager.currentTime + handOverLead
        if (entry.track.duration > 0 && at + 15 > entry.track.duration) return
        val gen = ++generation
        takeover = App.scope.launch {
            val spec = Spec(entry.id, null, at, at + 20, transitionTarget(entry.id)?.id)
            val piece = try {
                fetch(spec)
            } catch (e: Exception) {
                if (gen != generation) return@launch
                handOverLead = min(handOverLead + 3, 12.0)
                if (e !is Unavailable) unavailableUntil = System.currentTimeMillis() + 60_000
                PlayerDiagnostics.log("handoffFailed", mapOf("error" to e.message))
                return@launch
            }
            if (gen != generation) return@launch
            alignAndStart(entry, piece, at, gen)
        }
    }

    /** Waits until the plain player reaches `at`, starts the piece there and crossfades. */
    private suspend fun alignAndStart(entry: QueueEntry, piece: Piece, at: Double, gen: Int) {
        val m = PlayerManager
        val exo = m.exo
        val p = player()
        resetPlayback(keepGeneration = true)
        p.setMediaItem(MediaItem.fromUri(Uri.fromFile(piece.file)))
        p.prepare()
        p.playWhenReady = false
        p.volume = 0f
        fading = true
        // Ready before the moment it must be heard, else give up for this song (no gap either way).
        while (p.playbackState != Player.STATE_READY) {
            if (gen != generation || m.currentEntry?.id != entry.id || !m.engineMode) { abortTakeover(); return }
            if (exo.currentPosition / 1000.0 > at - 0.3) { abortTakeover(late = true); return }
            delay(20)
        }
        while (exo.currentPosition / 1000.0 < at - 0.04) {
            if (gen != generation || m.currentEntry?.id != entry.id || !exo.isPlaying) { abortTakeover(); return }
            delay(5)
        }
        // Start where the plain player is now (it may be a few ms past `at`).
        val drift = ((exo.currentPosition / 1000.0) - at).coerceAtLeast(0.0)
        if (drift > 0.02) p.seekTo(((drift) * 1000).toLong())
        pieces += piece
        currentEntryId = entry.id
        lastSongTime = at
        active = true
        wantsToPlay = true
        session = JellyfinClient.newPlaySessionId()
        JellyfinClient.reportStart(entry.track.id, session, at, false)
        p.play()
        startTicker()
        // Equal power: the two players hold the same music at the same place.
        crossfade(150) { f ->
            p.volume = volume * sin(f * PI / 2).toFloat()
            exo.volume = volume * cos(f * PI / 2).toFloat()
        }
        fading = false
        p.volume = volume
        m.engineTookOver()
        exo.volume = volume
        handOverLead = FIRST_LEAD
        PlayerDiagnostics.log("handoffToEngine", mapOf("at" to at))
        tick()
    }

    private fun abortTakeover(late: Boolean = false) {
        fading = false
        engine?.stop()
        engine?.clearMediaItems()
        PlayerManager.exo.volume = volume
        if (late) handOverLead = min(handOverLead + 3, 12.0)
    }

    /** The plain player takes the song back (Mix turned off, or the server can't follow). */
    private fun handBack() {
        val entry = currentEntryId ?: run { stop(); return }
        val m = PlayerManager
        val t = lastSongTime
        val playing = wantsToPlay
        val p = engine
        val outgoing = p
        App.scope.launch {
            m.engineGaveBack(entry, t + 0.15, playing)
            val exo = m.exo
            exo.volume = 0f
            // Wait for the plain player to sound, then crossfade.
            var waited = 0
            while (!exo.isPlaying && waited < 3000) { delay(20); waited += 20 }
            crossfade(150) { f ->
                outgoing?.volume = volume * cos(f * PI / 2).toFloat()
                exo.volume = volume * sin(f * PI / 2).toFloat()
            }
            exo.volume = volume
            stop()
        }
        active = false  // PlayerManager drives ExoPlayer again from now on
    }

    private suspend fun crossfade(ms: Long, step: (Double) -> Unit) {
        val started = System.nanoTime()
        while (true) {
            val f = ((System.nanoTime() - started) / 1e6 / ms).coerceIn(0.0, 1.0)
            step(f)
            if (f >= 1.0) break
            delay(10)
        }
    }

    // MARK: - Pieces

    private fun request(spec: Spec) {
        // A request stuck for 45 s (network): forget it, ask again.
        if (requesting && System.currentTimeMillis() - requestStarted < 45_000) return
        if (System.currentTimeMillis() < retryAfter) return
        requesting = true
        requestStarted = System.currentTimeMillis()
        val gen = generation
        val rgen = requestGen
        App.scope.launch {
            try {
                val piece = fetch(spec)
                if (gen != generation || rgen != requestGen) return@launch
                requesting = false
                failures = 0
                // A retried request whose first try came back too: keep it once.
                if ((pieces + ready).any { it.specKey == piece.specKey }) return@launch
                ready += piece
                tick()
            } catch (e: Exception) {
                if (gen != generation || rgen != requestGen) return@launch
                requesting = false
                failures++
                PlayerDiagnostics.log("mixPieceFailed", mapOf("error" to e.message, "failures" to failures))
                // One more try a second later; after that, the plain player carries on with the song.
                retryAfter = System.currentTimeMillis() + 1_000
                if (failures >= 2) giveUp(spec)
            }
        }
    }

    private suspend fun fetch(spec: Spec): Piece {
        val songKey = key(spec.entryId) ?: throw Unavailable("song removed from the queue")
        val query = mutableMapOf("key" to songKey, "start" to spec.start.toString())
        key(spec.prevId)?.let { query["prev"] = it }
        key(spec.nextId)?.let { query["next"] = it }
        spec.until?.let { query["until"] = it.toString() }
        val info: SegmentInfo = SonalexApi.fetch("/api/mix/segment", query, timeout = 240.0)
        val id = info.id
        val path = info.url
        if (!info.ok || id == null || path == null) throw Unavailable(info.reason ?: "?")
        val url = SonalexApi.mixStreamUrl(path) ?: throw Unavailable("no url")
        val local = File(cacheDir, "$id.m4a")
        var xStart = info.xStart ?: 0.0
        var outgoingUntil = info.outgoingUntil ?: 0.0
        val saved = App.prefs.getString("mix.meta.$id", null)?.let { runCatching { AppJson.decodeFromString(Meta.serializer(), it) }.getOrNull() }
        if (local.exists() && saved != null) {
            xStart = saved.xStart
            outgoingUntil = saved.outgoingUntil
        } else {
            val headers = withContext(Dispatchers.IO) {
                Http.client(240.0).newCall(Request.Builder().url(url).build()).execute().use { r ->
                    if (r.code != 200) throw Exception("Mix file: ${r.code}")
                    val tmp = File(cacheDir, "$id.part")
                    tmp.outputStream().use { out -> r.body?.byteStream()?.copyTo(out) }
                    local.delete()
                    tmp.renameTo(local)
                    r.headers
                }
            }
            // The song's real start in the piece, measured by the server when it aligned the beats.
            headers["X-Segment-xStart"]?.toDoubleOrNull()?.let { xStart = it }
            headers["X-Segment-outgoingUntil"]?.toDoubleOrNull()?.let { outgoingUntil = it }
            App.prefs.edit().putString("mix.meta.$id", AppJson.encodeToString(Meta.serializer(), Meta(xStart, outgoingUntil))).apply()
        }
        val outgoing = spec.prevId?.let { prev -> PlayerManager.queue.firstOrNull { it.id == prev }?.track }
        return Piece(spec.entryId, local, xStart, if (spec.prevId == null) 0.0 else outgoingUntil, outgoing,
            info.endsAt ?: 0.0, info.cut ?: info.duration ?: 0.0, info.duration ?: 0.0, spec.nextId,
            "${spec.entryId}|${spec.start}|${spec.prevId ?: ""}")
    }

    /** What to fetch after the last scheduled piece. */
    private fun following(last: Piece): Spec? {
        val spec = followingSpec(last) ?: return null
        val r = lastRequested
        if (requesting && r != null && r.first == spec.entryId && r.second == spec.start && r.third == spec.prevId) return spec
        lastRequested = Triple(spec.entryId, spec.start, spec.prevId)
        return spec
    }

    private fun followingSpec(last: Piece): Spec? {
        // More of the same song (the server recomputes the cut if the next song changed).
        if (last.endsAt < last.cut - 0.01) {
            return Spec(last.entryId, null, last.endsAt, last.endsAt + 60, transitionTarget(last.entryId)?.id)
        }
        val target = transitionTarget(last.entryId)
        if (last.cut < last.duration - 0.05) {  // this piece ends on a planned transition
            if (target != null && target.id == last.plannedNextId) {
                return Spec(target.id, last.entryId, 0.0, 60.0, transitionTarget(target.id)?.id)
            }
            // The next song changed after the cut was planned: the rest of this song, then a plain start.
            return Spec(last.entryId, null, last.endsAt, null, null)
        }
        if (PlayerManager.repeatMode == RepeatMode.ONE) return Spec(last.entryId, null, 0.0, 20.0, null)
        target ?: return null
        return Spec(target.id, null, 0.0, 20.0, transitionTarget(target.id)?.id)
    }

    /** The server can't make what comes next: hand the song over to the plain player. */
    private fun giveUp(spec: Spec) {
        PlayerDiagnostics.log("mixGiveUp", mapOf("entry" to spec.entryId))
        failures = 0
        unavailableUntil = System.currentTimeMillis() + 120_000
        if (active) handBack() else stop()
    }

    // MARK: - Clock

    private fun startTicker() {
        if (ticker != null) return
        ticker = App.scope.launch {
            while (isActive) {
                tick()
                delay(100)
            }
        }
    }

    private fun tick() {
        if (!active) return
        val p = engine ?: return
        val idx = p.currentMediaItemIndex
        // Drop what already played (both in the player and our list).
        if (idx > 0 && pieces.size > idx) {
            p.removeMediaItems(0, idx)
            repeat(idx) { pieces.removeAt(0) }
        }
        val piece = pieces.firstOrNull() ?: return
        val pieceTime = p.currentPosition / 1000.0
        val songTime = max(0.0, pieceTime - piece.xStart)
        if (piece.entryId != currentEntryId && (pieceTime >= max(0.0, piece.xStart) || piece.outgoing == null)) {
            currentEntryId = piece.entryId
            PlayerDiagnostics.log("mixEntry", mapOf("transition" to (piece.outgoing != null)))
            val previous = PlayerManager.current
            if (previous != null && previous.id != PlayerManager.queue.firstOrNull { it.id == piece.entryId }?.track?.id) {
                JellyfinClient.reportStopped(previous.id, session, PlayerManager.duration)
            }
            session = JellyfinClient.newPlaySessionId()
            PlayerManager.queue.firstOrNull { it.id == piece.entryId }?.let { JellyfinClient.reportStart(it.track.id, session, 0.0, false) }
            PlayerManager.engineEntry(piece.entryId, piece.outgoing)
        }
        if (piece.entryId != currentEntryId) {
            // The new song hasn't come in yet: the previous one goes on (gliding into it).
            PlayerManager.engineTime(min(piece.outgoingFrom + pieceTime, piece.outgoingDuration), piece.outgoingDuration)
            PlayerManager.mixProgress = null
        } else {
            lastSongTime = songTime
            PlayerManager.engineTime(songTime, piece.duration)
            // Both songs heard: from the new one's first sample to the end of the old one.
            val span = piece.outgoingUntil - max(0.0, piece.xStart)
            PlayerManager.mixProgress = if (piece.outgoing != null && span > 0.5 && pieceTime < piece.outgoingUntil)
                ((pieceTime - max(0.0, piece.xStart)) / span).coerceIn(0.0, 1.0) else null
            if (PlayerManager.mixProgress == null) PlayerManager.mixOutgoing = null
        }
        // Next ~8 s: hand the next downloaded piece to the player.
        val leftInCurrent = max(0.0, piece.length - pieceTime)
        val scheduledAhead = leftInCurrent + pieces.drop(1).sumOf { it.length }
        if (ready.isNotEmpty() && scheduledAhead < SCHEDULE_LEAD) {
            val next = ready.removeAt(0)
            val before = pieces.last()
            if (before.entryId != next.entryId) {
                next.outgoingFrom = before.endsAt
                next.outgoingDuration = before.duration
            }
            p.addMediaItem(MediaItem.fromUri(Uri.fromFile(next.file)))
            pieces += next
        }
        // Keep ~45 s downloaded ahead: fetch what follows the last piece (scheduled or waiting).
        val remaining = scheduledAhead + ready.sumOf { it.length }
        val last = ready.lastOrNull() ?: pieces.last()
        if (remaining < 45) {
            val spec = following(last)
            if (spec != null) {
                if (!requesting || System.currentTimeMillis() - requestStarted > 45_000) request(spec)
            } else if (p.playbackState == Player.STATE_ENDED && !requesting && ready.isEmpty()) {
                finish()
                return
            }
        }
        // Ran out before the next piece arrived (slow network): buffering.
        val starving = wantsToPlay && (p.playbackState == Player.STATE_ENDED || p.playbackState == Player.STATE_BUFFERING)
        if (p.playbackState == Player.STATE_ENDED && pieces.size == 1 && ready.isNotEmpty()) {
            // Whatever was ready comes in now.
            tick()
        }
        report(wantsToPlay, starving)
    }

    private fun finish() {
        stop()
        PlayerManager.engineFinished()
    }

    private fun report(playing: Boolean, buffering: Boolean) {
        val state = playing to buffering
        if (state == lastState) return
        lastState = state
        PlayerManager.engineState(playing, buffering)
    }

    private fun resetPlayback(keepGeneration: Boolean = false) {
        if (!keepGeneration) generation++
        requesting = false
        requestGen++
        failures = 0
        retryAfter = 0
        pieces.clear()
        ready.clear()
        lastState = null
        lastRequested = null
        fading = false
        engine?.volume = volume
    }

    /** Keeps the most recent pieces only (~1 GB at most). */
    private fun clean(dir: File) {
        val files = dir.listFiles()?.sortedByDescending { it.lastModified() } ?: return
        var total = 0L
        for (f in files) {
            total += f.length()
            if (total > (1L shl 30)) {
                f.delete()
                App.prefs.edit().remove("mix.meta.${f.nameWithoutExtension}").apply()
            }
        }
    }
}
