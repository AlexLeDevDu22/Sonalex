@file:OptIn(UnstableApi::class)

package com.alexgarin.sonalex.player

import android.content.Intent
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.AppJson
import com.alexgarin.sonalex.core.FavoritesStore
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.ServerFeatures
import com.alexgarin.sonalex.core.SonalexApi
import com.alexgarin.sonalex.widgets.Widgets
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.ToastCenter
import com.alexgarin.sonalex.core.atomicWrite
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.File
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Owns the queue and the ExoPlayer. ExoPlayer's playlist always mirrors the whole queue (same order,
 * media id = queue entry id), so it preloads the next song for gapless transitions, and going back
 * to a previous song replays it from the stream cache without re-downloading it.
 */
object PlayerManager {
    // MARK: Public state

    var queue by mutableStateOf<List<QueueEntry>>(emptyList()); private set
    var index by mutableIntStateOf(0); private set
    var isPlaying by mutableStateOf(false); private set
    var isBuffering by mutableStateOf(false); private set
    var currentTime by mutableDoubleStateOf(0.0); private set
    var duration by mutableDoubleStateOf(0.0); private set
    var shuffle by mutableStateOf(false); private set
    var repeatMode by mutableStateOf(RepeatMode.OFF); private set
    var sourceName by mutableStateOf<String?>(null); private set
    /** Identifies what started the queue (e.g. "station:<artistId>") so its card can show it's playing. */
    var sourceId by mutableStateOf<String?>(null); private set
    /** "Autoplay": when the queue runs out, keep going with similar songs (endless). */
    var autoplay by mutableStateOf(false); private set
    var isLoadingRadio by mutableStateOf(false); private set
    var showNowPlaying by mutableStateOf(false)
    /** Unstable network, and the list has songs not on the device: what to do (asked in a dialog). */
    var offlineChoice by mutableStateOf<OfflineChoice?>(null)
    /**
     * No usable network for a song that isn't on the device: playback waits at the very same spot
     * (paused, a spinner, "No Connection") and picks up by itself once the server answers — it
     * never skips to other songs or jumps elsewhere in the song.
     */
    var waitingForNetwork by mutableStateOf(false); private set
    /** The "No Connection" alert is up. */
    var networkAlert by mutableStateOf(false)
    private var networkWait: Job? = null
    private var decidingFailure = false
    /** The alert was shown for this outage (not again while retrying on a shaky network). */
    private var alertedOutage = false
    var isScrubbing = false

    /** The app's playback volume on this device (shared with the other devices, carried on transfers). */
    var volume by mutableFloatStateOf(1f); private set

    /** Mix: DJ-style transitions rendered by the Sonalex server. */
    var mixEnabled by mutableStateOf(false); private set
    /** 0…1 while the previous song is still blending into the current one, and that song. */
    var mixProgress by mutableStateOf<Double?>(null); internal set
    var mixOutgoing by mutableStateOf<Item?>(null); internal set

    data class OfflineChoice(
        val tracks: List<Item>, val startAt: Int, val shuffle: Boolean?, val source: String?,
        val sourceId: String?, val autoplay: Boolean, val localCount: Int,
    )

    val current: Item? get() = queue.getOrNull(index)?.track
    val currentEntry: QueueEntry? get() = queue.getOrNull(index)
    val upcoming: List<QueueEntry> get() = if (index in queue.indices) queue.subList(index + 1, queue.size) else emptyList()
    /** Songs the user queued by hand: they play before the automatic up-next (always right after the current one). */
    val manualUpcoming: List<QueueEntry> get() = upcoming.filter { it.manual }
    /** What plays on its own after the hand-queued songs: the rest of the playlist/station, autoplay. */
    val autoUpcoming: List<QueueEntry> get() = upcoming.filter { !it.manual }

    /** Index just past the current song and the songs already queued by hand. */
    private val manualQueueEnd: Int
        get() {
            var i = index + 1
            while (i in queue.indices && queue[i].manual) i++
            return i
        }

    // MARK: Connect

    /** Another device plays; this one mirrors it and forwards every action. */
    val isRemote: Boolean get() = ConnectManager.isRemote

    /** A song is loaded in this device's player (it makes or can make sound here). */
    val hasLocalAudio: Boolean get() = (exo.playbackState != Player.STATE_IDLE && exo.mediaItemCount > 0) || MixEngine.active

    val controlledVolume: Double get() = if (isRemote) ConnectManager.activeDevice?.volume ?: 1.0 else volume.toDouble()

    // MARK: Private

    lateinit var exo: ExoPlayer
        private set
    private var originalOrder: List<QueueEntry>? = null
    /** The item currently loaded and its Jellyfin play session (for the play reports). */
    private var loadedEntryId: String? = null
    private var loadedTrackId: String? = null
    private var loadedSession: String = ""
    private var userAdvanced = false
    /** Set while we move ExoPlayer ourselves: its transition callback is ours, not a song change. */
    private var selfSeek = false
    private var failureCount = 0
    private var ignoreTicksUntil = 0L
    private var lastProgressReport = 0L
    private var lastTimeSave = 0L
    private var ticker: Job? = null
    private var remoteBase = 0.0 to 0L
    private var remoteClock: Job? = null
    /** No connection: only songs on this device are played. */
    private var localOnlyMode = false
    /** Connection dropped on a song that isn't downloaded: resume it, where it stopped, once back online. */
    private var pausedForOffline: Pair<Boolean, Double>? = null
    /** The whole queue while it's cut down to the songs on the device (offline): back when online. */
    private var offlineStash: List<QueueEntry>? = null
    /** The last answer to the "unstable network" question, reused for 15 minutes. */
    private var unstableAnswer: Pair<Boolean, Long>? = null
    private var stall: Stall? = null
    private var started = false

    private data class Stall(val entry: String, var position: Double?, var since: Long, var played: Double = 0.0, var strikes: Int = 0)

    private val saveFile: File by lazy { File(App.context.filesDir, "queue.json") }
    private const val TIME_KEY = "player.time"

    // MARK: - Setup

    fun init() {
        if (started) return
        started = true
        volume = App.prefs.getFloat("player.volume", 1f)
        mixEnabled = App.prefs.getBoolean("player.mix", false)
        val loadControl = DefaultLoadControl.Builder()
            // Music: buffer well ahead (the next song too), start fast.
            .setBufferDurationsMs(30_000, 150_000, 1_000, 2_500)
            .setBackBuffer(30_000, true)
            .build()
        exo = ExoPlayer.Builder(App.context, LevelsRenderersFactory(App.context))
            .setMediaSourceFactory(DefaultMediaSourceFactory(SonalexDataSource.Factory()))
            .setLoadControl(loadControl)
            .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build(), true)
            .setHandleAudioBecomingNoisy(true)
            .setWakeMode(C.WAKE_MODE_NETWORK)
            .build()
        exo.volume = volume
        exo.addListener(listener)
        restore()
        App.scope.launch {
            while (isActive) {
                delay(1_000)
                checkPlayback()
                Widgets.tick()
            }
        }
    }

    private val listener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) {
            if (events.containsAny(Player.EVENT_IS_PLAYING_CHANGED, Player.EVENT_PLAYBACK_STATE_CHANGED,
                    Player.EVENT_PLAY_WHEN_READY_CHANGED, Player.EVENT_PLAYBACK_SUPPRESSION_REASON_CHANGED)) {
                updatePlayingState()
            }
        }

        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) = itemChanged(reason)

        override fun onPlaybackStateChanged(state: Int) {
            if (state == Player.STATE_READY) {
                failureCount = 0
                alertedOutage = false
                val d = exo.duration
                if (d != C.TIME_UNSET && d > 0) {
                    val secs = d / 1000.0
                    // Jellyfin's duration is exact; the player's can be an estimate. Online songs:
                    // take the player's only when it's plausible next to the catalog's.
                    if (duration <= 0 || (current?.isExternal == true && abs(secs - duration) < max(20.0, duration * 0.25))) duration = secs
                }
            }
            if (state == Player.STATE_ENDED) queueEnded()
        }

        override fun onPlayerError(error: PlaybackException) {
            PlayerDiagnostics.log("playerError", mapOf("code" to error.errorCodeName, "message" to error.message))
            handleFailure(error)
        }

        override fun onPositionDiscontinuity(oldPosition: Player.PositionInfo, newPosition: Player.PositionInfo, reason: Int) {
            if (!isScrubbing) currentTime = exo.currentPosition / 1000.0
        }
    }

    // MARK: - Media items

    private fun mediaItem(entry: QueueEntry): MediaItem {
        val t = entry.track
        val uri = if (t.isExternal) "sonalex://online/${Uri.encode(t.externalKey)}" else "sonalex://track/${t.id}"
        val art = JellyfinClient.artUrl(t, 300f)?.let { url ->
            OfflineCovers.file(url)?.takeIf { it.exists() }?.let { Uri.fromFile(it).toString() } ?: url
        }
        val meta = MediaMetadata.Builder()
            .setTitle(t.title)
            .setArtist(t.artistLine)
            .setAlbumTitle(t.album)
            .setAlbumArtist(t.albumArtistLine)
            .setArtworkUri(art?.let(Uri::parse))
            .setIsPlayable(true)
            .setIsBrowsable(false)
            .setMediaType(MediaMetadata.MEDIA_TYPE_MUSIC)
            .build()
        return MediaItem.Builder().setMediaId(entry.id).setUri(uri).setMediaMetadata(meta).build()
    }

    /** ExoPlayer's playlist = the queue, current song at `index`, positioned at `atMs`. */
    private fun rebuildPlayer(atMs: Long) = selfSeeking {
        exo.setMediaItems(queue.map(::mediaItem), index.coerceIn(0, max(queue.size - 1, 0)), atMs)
    }

    private inline fun selfSeeking(block: () -> Unit) {
        val was = selfSeek
        selfSeek = true
        try { block() } finally { selfSeek = was }
    }

    /** True when ExoPlayer holds exactly the queue (cheap check before relying on it). */
    private fun playerMatchesQueue(): Boolean {
        if (exo.mediaItemCount != queue.size) return false
        if (queue.isEmpty()) return true
        val i = index
        return exo.getMediaItemAt(i).mediaId == queue[i].id &&
            exo.getMediaItemAt(0).mediaId == queue[0].id && exo.getMediaItemAt(queue.size - 1).mediaId == queue.last().id
    }

    /**
     * Replace the queue around the playing song without interrupting it: everything but the current
     * item is swapped in ExoPlayer, the current one keeps playing.
     */
    private fun applyQueue(newQueue: List<QueueEntry>, newIndex: Int) {
        val cur = currentEntry
        val keep = cur != null && newQueue.getOrNull(newIndex)?.id == cur.id && playerMatchesQueue() && exo.mediaItemCount > 0
        queue = newQueue
        index = newIndex
        if (!keep) {
            if (!isRemote) rebuildPlayer(if (exo.playbackState == Player.STATE_IDLE) (currentTime * 1000).toLong() else exo.currentPosition)
            return
        }
        if (isRemote) return
        val playing = exo.currentMediaItemIndex
        if (playing + 1 < exo.mediaItemCount) exo.removeMediaItems(playing + 1, exo.mediaItemCount)
        if (playing > 0) exo.removeMediaItems(0, playing)
        if (newIndex > 0) exo.addMediaItems(0, newQueue.subList(0, newIndex).map(::mediaItem))
        if (newIndex + 1 < newQueue.size) exo.addMediaItems(newIndex + 1, newQueue.subList(newIndex + 1, newQueue.size).map(::mediaItem))
    }

    // MARK: - Connect

    private fun forward(command: ConnectCommand): Boolean {
        if (!isRemote) return false
        ConnectManager.send(command)
        return true
    }

    fun connectSnapshot(): ConnectState = ConnectState(
        queue = queue, original = originalOrder, index = index, isPlaying = isPlaying, time = currentTime,
        timestamp = System.currentTimeMillis() / 1000.0, duration = duration, shuffle = shuffle, repeatMode = repeatMode,
        autoplay = autoplay, source = sourceName, sourceId = sourceId, volume = volume.toDouble(),
    )

    private fun adopt(s: ConnectState) {
        queue = s.queue
        originalOrder = s.original
        index = s.index.coerceIn(0, max(s.queue.size - 1, 0))
        shuffle = s.shuffle
        repeatMode = s.repeatMode
        autoplay = s.autoplay
        sourceName = s.source
        sourceId = s.sourceId
        duration = s.duration
    }

    /** Mirror the playing device (this one stays silent). */
    fun applyRemote(s: ConnectState) {
        stopLocalAudio()
        adopt(s)
        isPlaying = s.isPlaying
        isBuffering = false
        val now = System.currentTimeMillis()
        remoteBase = (s.time + if (s.isPlaying) max(0.0, now / 1000.0 - s.timestamp) else 0.0) to now
        currentTime = remoteBase.first
        startRemoteClock()
        PlaybackService.refresh()
        persist()
    }

    fun applyRemoteProgress(time: Double?, playing: Boolean?, d: Double?, i: Int?) {
        if (i != null && i in queue.indices) index = i
        if (d != null && d > 0) duration = d
        if (playing != null) isPlaying = playing
        if (time != null) {
            remoteBase = time to System.currentTimeMillis()
            currentTime = time
        }
    }

    /** This device was picked to play: continue exactly where the other one was. */
    fun takeOver(s: ConnectState) {
        stopRemoteClock()
        adopt(s)
        val elapsed = if (s.isPlaying) max(0.0, System.currentTimeMillis() / 1000.0 - s.timestamp) else 0.0
        s.volume?.let { setLocalVolume(it.toFloat()) }  // keep the level the other device played at
        currentTime = s.time + elapsed
        rebuildPlayer((currentTime * 1000).toLong())
        loadCurrent(autoplay = s.isPlaying, at = currentTime)
        persist()
    }

    /** Another device took over playback: stop the sound here, keep the queue. */
    fun releaseToRemote() {
        stopLocalAudio()
        isPlaying = false
    }

    /** The playing device went away: back to a normal, idle local player on the same queue. */
    fun remoteEnded() {
        stopRemoteClock()
        isPlaying = false
        if (queue.isNotEmpty()) rebuildPlayer((currentTime * 1000).toLong())
        persist()
    }

    /** Runs an action received from a remote device. */
    fun execute(command: ConnectCommand) {
        when (command) {
            ConnectCommand.Play -> play()
            ConnectCommand.Pause -> pause()
            ConnectCommand.Toggle -> togglePlayPause()
            ConnectCommand.Next -> next()
            ConnectCommand.Previous -> previous()
            is ConnectCommand.Seek -> seek(command.seconds)
            is ConnectCommand.Jump -> jump(command.entryId)
            is ConnectCommand.PlayTracks -> play(command.tracks, command.startAt, command.shuffle, command.source, command.sourceId, command.autoplay)
            is ConnectCommand.PlayNext -> playNext(command.tracks)
            is ConnectCommand.AddToQueue -> addToQueue(command.tracks)
            is ConnectCommand.Remove -> removeUpcomingIds(command.ids)
            is ConnectCommand.Move -> moveUpcoming(command.from, command.to)
            ConnectCommand.ClearUpcoming -> clearUpcoming()
            ConnectCommand.ToggleShuffle -> toggleShuffle()
            is ConnectCommand.SetRepeat -> setRepeat(command.mode)
            ConnectCommand.ToggleAutoplay -> toggleAutoplay()
            is ConnectCommand.SetVolume -> setVolume(command.level)
        }
    }

    private fun stopLocalAudio() {
        if (MixEngine.active) MixEngine.stop()
        stopTicker()
        if (exo.playbackState == Player.STATE_IDLE && !exo.playWhenReady) return
        reportStoppedIfNeeded()
        exo.playWhenReady = false
        exo.stop()
        loadedEntryId = null
    }

    /** The remote's position moves on its own between progress messages. */
    private fun startRemoteClock() {
        if (remoteClock != null) return
        remoteClock = App.scope.launch {
            while (isActive) {
                delay(250)
                if (!isRemote) continue
                if (isPlaying && !isScrubbing) {
                    val t = remoteBase.first + (System.currentTimeMillis() - remoteBase.second) / 1000.0
                    currentTime = if (duration > 0) min(t, duration) else t
                }
            }
        }
    }

    private fun stopRemoteClock() {
        remoteClock?.cancel()
        remoteClock = null
    }

    /** True when the queue was started from this album / playlist / artist (or its station). */
    fun isQueueSource(item: Item): Boolean {
        val sid = sourceId ?: return false
        if (current == null) return false
        return sid == item.playbackSourceId || (item.isArtist && sid == "station:${item.id}")
    }

    // MARK: - Volume

    /** Sets the volume on the device that plays (forwarded when another device plays). */
    fun setVolume(level: Double) {
        val v = level.coerceIn(0.0, 1.0)
        if (forward(ConnectCommand.SetVolume(v))) return
        setLocalVolume(v.toFloat())
    }

    private fun setLocalVolume(v: Float) {
        if (v == volume) return
        volume = v
        exo.volume = v
        MixEngine.volume = v
        App.prefs.edit().putFloat("player.volume", v).apply()
        ConnectManager.reportVolume(v.toDouble())
    }

    fun setMix(on: Boolean) {
        if (on == mixEnabled) return
        mixEnabled = on
        App.prefs.edit().putBoolean("player.mix", on).apply()
        MixEngine.switchEngine()
    }

    /** Mix mode on this device: the engine plays, ExoPlayer hands over. Not offline (made by the server). */
    val engineMode: Boolean get() = mixEnabled && !isRemote && !localOnlyMode && ServerFeatures.companion

    // MARK: - Public API

    /**
     * Replace the queue and start playing. `shuffle = true` = shuffle button, `false` = play button,
     * `null` = a tap on a track (keeps the current shuffle setting).
     */
    fun play(tracks: List<Item>, startAt: Int = 0, shuffle: Boolean? = null, source: String? = null,
             sourceId: String? = null, autoplay: Boolean = false) {
        if (forward(ConnectCommand.PlayTracks(tracks, startAt, shuffle, source, sourceId, autoplay))) return
        startPlaying(tracks, startAt, shuffle, source, sourceId, autoplay, null)
    }

    /** The answer to the "unstable network" question. */
    fun resolveOfflineChoice(localOnly: Boolean) {
        val c = offlineChoice ?: return
        offlineChoice = null
        unstableAnswer = localOnly to System.currentTimeMillis()
        startPlaying(c.tracks, c.startAt, c.shuffle, c.source, c.sourceId, c.autoplay, localOnly)
    }

    /** On this device (downloaded, or fully cached while it streamed): plays without network. */
    fun isPlayableOffline(track: Item): Boolean =
        !track.isExternal && (OfflineStore.isDownloaded(track) || StreamCache.isComplete(track.id))

    /**
     * `localOnly`: null = decide from the connection. Online: everything, as usual. Offline: only the
     * songs on the device, without trying the network. Unstable: ask (once in a while).
     */
    private fun startPlaying(tracks: List<Item>, startAt: Int, shuffle: Boolean?, source: String?, sourceId: String?,
                             autoplay: Boolean, localOnlyArg: Boolean?) {
        val playable = tracks.filter { it.isSong || it.type == null }
        if (playable.isEmpty()) return
        var localOnly = localOnlyArg
        if (localOnly == null) {
            val localCount = playable.count(::isPlayableOffline)
            localOnly = if (localCount == playable.size) false else when (Connectivity.status) {
                Connectivity.Status.ONLINE -> false
                Connectivity.Status.OFFLINE -> {
                    if (localCount == 0) {
                        ToastCenter.show("No connection, and none of these songs are downloaded", Sym.wifiOff)
                        return
                    }
                    true
                }
                Connectivity.Status.UNSTABLE -> {
                    val answer = unstableAnswer
                    when {
                        localCount == 0 -> false
                        answer != null && System.currentTimeMillis() - answer.second < 15 * 60_000 -> answer.first
                        else -> {
                            offlineChoice = OfflineChoice(tracks, startAt, shuffle, source, sourceId, autoplay, localCount)
                            return
                        }
                    }
                }
            }
        }
        var entries = playable.map { QueueEntry(it) }
        var start = startAt.coerceIn(0, entries.size - 1)
        // startAt refers to the unfiltered list; map it onto the filtered one.
        if (playable.size != tracks.size && startAt in tracks.indices) {
            val i = playable.indexOfFirst { it.id == tracks[startAt].id }
            if (i >= 0) start = i
        }
        val wantShuffle = shuffle ?: this.shuffle
        if (wantShuffle) {
            originalOrder = entries
            if (shuffle == true) {
                // Shuffle button: smart order for the whole list.
                entries = SmartShuffle.order(entries)
            } else {
                // A tap on a song while shuffle is on: that song first, the rest in smart order.
                val first = entries[start]
                entries = listOf(first) + SmartShuffle.order(entries.filter { it.id != first.id })
            }
            start = 0
        } else {
            originalOrder = null
        }
        this.shuffle = wantShuffle
        offlineStash = null
        pausedForOffline = null
        if (localOnly == true) {
            // Only what's on the device; the tapped song, or the first one after it that is.
            val full = entries
            val order = full.subList(start, full.size) + full.subList(0, start)
            val first = order.firstOrNull { isPlayableOffline(it.track) }
            entries = full.filter { isPlayableOffline(it.track) }
            originalOrder = originalOrder?.filter { isPlayableOffline(it.track) }
            start = first?.let { f -> entries.indexOfFirst { it.id == f.id } }?.takeIf { it >= 0 } ?: 0
            offlineStash = full
            ToastCenter.show(if (Connectivity.isOffline) "No connection: playing downloaded songs" else "Playing downloaded songs only", Sym.download)
        }
        queue = entries
        index = start
        sourceName = source
        this.sourceId = sourceId
        RecentSources.played(sourceId)
        this.autoplay = autoplay
        failureCount = 0
        rebuildPlayer(0)
        loadCurrent(autoplay = true)
        persist()
    }

    /**
     * The connection came and went. Offline: the Mix steps aside (made by the server) and the rest of
     * the queue keeps only the songs on the device. Back online: the whole queue again.
     */
    fun connectivityChanged(old: Connectivity.Status, new: Connectivity.Status) {
        if (isRemote) return
        if (new == Connectivity.Status.OFFLINE) {
            if (localOnlyMode) return
            localOnlyMode = true
            val curDownloaded = currentEntry?.let { isPlayableOffline(it.track) } ?: false
            val wasPlaying = isPlaying
            val t = currentTime
            if (MixEngine.active) { MixEngine.stop(); mixProgress = null; mixOutgoing = null }
            if (curDownloaded) {
                // Downloaded: keep the SAME song, now from its file — no gap, no jump.
                if (exo.playerError != null || exo.playbackState == Player.STATE_IDLE) loadCurrent(autoplay = wasPlaying, at = t)
            } else if (currentEntry != null) {
                // Not downloaded and no network: stay ON this song, paused, and resume it exactly
                // where it stopped once back. Never skip to another track by itself.
                waitForNetwork("offline", wasPlaying, t)
            }
            keepOnlyLocalSongs()
        } else if (old == Connectivity.Status.OFFLINE) {
            localOnlyMode = false
            restoreFullQueue()
            if (pausedForOffline != null) resumeAfterNetwork()  // the very same song, where it was
        }
    }

    private fun keepOnlyLocalSongs() {
        if (queue.isEmpty()) return
        val drop = queue.indices.filter { it > index && !isPlayableOffline(queue[it].track) }.map { queue[it].id }.toSet()
        if (drop.isEmpty()) return
        if (offlineStash == null) offlineStash = queue
        originalOrder = originalOrder?.filter { it.id !in drop }
        val cur = currentEntry
        val newQueue = queue.filter { it.id !in drop }
        applyQueue(newQueue, cur?.let { c -> newQueue.indexOfFirst { it.id == c.id } }?.takeIf { it >= 0 } ?: 0)
        queueDidChange()
        persist()
        ToastCenter.show("No connection: up next is limited to downloaded songs", Sym.wifiOff)
    }

    private fun restoreFullQueue() {
        val stash = offlineStash ?: return
        offlineStash = null
        val cur = currentEntry ?: return
        val i = stash.indexOfFirst { it.id == cur.id }
        if (i < 0) return
        // Songs added meanwhile stay, right after the current one.
        val known = stash.map { it.id }.toSet()
        val added = queue.filter { it.id !in known }
        val full = stash.toMutableList().apply { addAll(i + 1, added) }
        applyQueue(full, i)
        queueDidChange()
        persist()
        ToastCenter.show("Back online: the whole queue is back", Sym.wifi)
    }

    fun toggleAutoplay() {
        if (forward(ConnectCommand.ToggleAutoplay)) return
        autoplay = !autoplay
        queueDidChange()
        persist()
    }

    /**
     * An online song was just saved to the library: use the Jellyfin item from now on (favorites,
     * playlists…), without interrupting playback.
     */
    fun replaceTrack(key: String, saved: Item) {
        fun swap(entries: List<QueueEntry>) =
            entries.map { if (it.track.externalKey == key) it.copy(track = saved.completedFrom(it.track)) else it }
        val changed = queue.indices.filter { queue[it].track.externalKey == key && it != index }
        queue = swap(queue)
        originalOrder = originalOrder?.let(::swap)
        if (!isRemote && playerMatchesQueue()) {
            for (i in changed) exo.replaceMediaItem(i, mediaItem(queue[i]))
        }
        persist()
    }

    fun togglePlayPause() {
        if (forward(ConnectCommand.Toggle)) return
        if (waitingForNetwork) return pause()
        if (isPlaying) pause() else play()
    }

    fun play() {
        if (forward(ConnectCommand.Play)) return
        if (current == null) return
        if (waitingForNetwork) {
            // Still no network: keep waiting (the alert again); else go on right away.
            if (Connectivity.isOffline) { networkAlert = true; return }
            return resumeAfterNetwork()
        }
        if (engineMode && MixEngine.active) {
            ConnectManager.claimIfNeeded()
            MixEngine.play()
            return
        }
        if (!playerMatchesQueue()) rebuildPlayer((currentTime * 1000).toLong())
        if (exo.playbackState == Player.STATE_IDLE || exo.playerError != null || loadedEntryId == null) {
            loadCurrent(autoplay = true, at = currentTime)
            return
        }
        ConnectManager.claimIfNeeded()
        PlaybackService.ensureStarted()
        exo.play()
    }

    fun pause() {
        if (forward(ConnectCommand.Pause)) return
        if (waitingForNetwork) {
            endNetworkWait()  // paused by hand: stays here, no automatic restart
            return
        }
        if (MixEngine.active) MixEngine.pause()
        exo.pause()
        persist()
    }

    fun next() {
        if (forward(ConnectCommand.Next)) return
        if (queue.isEmpty()) return
        current?.let { if (duration > 0 && currentTime < duration * 0.8) PlayStats.skipped(it) }
        userAdvanced = true
        val wasPlaying = isPlaying
        if (MixEngine.active) MixEngine.stop()
        if (index + 1 < queue.size) {
            index += 1
            loadCurrent(autoplay = wasPlaying)
        } else {
            index = 0
            loadCurrent(autoplay = repeatMode == RepeatMode.ALL && wasPlaying)
        }
        persist()
    }

    fun previous() {
        if (forward(ConnectCommand.Previous)) return
        if (queue.isEmpty()) return
        if (currentTime > 3 || index == 0) {
            seek(0.0)
            return
        }
        userAdvanced = true
        if (MixEngine.active) MixEngine.stop()
        index -= 1
        loadCurrent(autoplay = isPlaying)
        persist()
    }

    fun seek(seconds: Double) {
        if (isRemote) {
            currentTime = seconds
            remoteBase = seconds to System.currentTimeMillis()
            ConnectManager.send(ConnectCommand.Seek(seconds))
            return
        }
        val t = max(0.0, if (duration > 0) min(seconds, duration - 0.5) else seconds)
        currentTime = t
        ignoreTicksUntil = System.currentTimeMillis() + 400
        if (MixEngine.active) {
            MixEngine.seek(t)
            return
        }
        if (exo.playbackState == Player.STATE_IDLE) {
            loadCurrent(autoplay = false, at = t)
        } else {
            exo.seekTo((t * 1000).toLong())
        }
    }

    fun jump(entryId: String) {
        if (forward(ConnectCommand.Jump(entryId))) return
        val i = queue.indexOfFirst { sameId(it.id, entryId) }
        if (i < 0) return
        userAdvanced = true
        if (MixEngine.active) MixEngine.stop()
        index = i
        loadCurrent(autoplay = true)
        persist()
    }

    fun playNext(tracks: List<Item>) {
        if (forward(ConnectCommand.PlayNext(tracks))) return
        val entries = tracks.filter { it.isSong || it.isExternal }.map { QueueEntry(it, manual = true) }
        if (entries.isEmpty()) return
        if (queue.isEmpty()) { play(tracks); return }
        // Front of the hand-queue: right after the current song.
        insert(entries, index + 1)
    }

    fun addToQueue(tracks: List<Item>) {
        if (forward(ConnectCommand.AddToQueue(tracks))) return
        val entries = tracks.filter { it.isSong || it.isExternal }.map { QueueEntry(it, manual = true) }
        if (entries.isEmpty()) return
        if (queue.isEmpty()) { play(tracks); return }
        // Back of the hand-queue, but still ahead of the automatic up-next.
        insert(entries, manualQueueEnd)
    }

    private fun insert(entries: List<QueueEntry>, at: Int) {
        val pos = at.coerceIn(0, queue.size)
        val inSync = playerMatchesQueue()
        queue = queue.toMutableList().apply { addAll(pos, entries) }
        val orig = originalOrder
        val cur = currentEntry
        if (orig != null && cur != null) {
            val p = orig.indexOfFirst { it.id == cur.id }
            if (p >= 0) originalOrder = orig.toMutableList().apply { addAll(p + 1, entries) }
        }
        if (!isRemote) {
            if (inSync) exo.addMediaItems(pos, entries.map(::mediaItem)) else rebuildPlayer(exo.currentPosition)
        }
        queueDidChange()
        persist()
    }

    /** Offsets are relative to `upcoming`. */
    fun removeUpcoming(offsets: List<Int>) {
        val list = upcoming
        removeUpcomingIds(offsets.filter { it in list.indices }.map { list[it].id })
    }

    fun removeUpcomingIds(ids: List<String>) {
        if (forward(ConnectCommand.Remove(ids))) return
        val doomed = queue.indices.filter { i -> i != index && ids.any { sameId(it, queue[i].id) } }
        if (doomed.isEmpty()) return
        val inSync = playerMatchesQueue()
        val cur = currentEntry
        val newQueue = queue.filterIndexed { i, _ -> i !in doomed }
        originalOrder = originalOrder?.filter { e -> ids.none { sameId(it, e.id) } }
        queue = newQueue
        index = cur?.let { c -> newQueue.indexOfFirst { it.id == c.id } }?.takeIf { it >= 0 } ?: 0
        if (!isRemote) {
            if (inSync) doomed.sortedDescending().forEach { exo.removeMediaItem(it) } else rebuildPlayer(exo.currentPosition)
        }
        queueDidChange()
        persist()
    }

    /** Offsets are relative to `upcoming`; `to` follows Swift's move(fromOffsets:toOffset:). */
    fun moveUpcoming(from: List<Int>, to: Int) {
        if (forward(ConnectCommand.Move(from, to))) return
        if (index !in queue.indices) return
        val up = upcoming.toMutableList()
        // From another device, whose list may be a step behind: out-of-range offsets are ignored.
        val valid = from.filter { it in up.indices }.sorted()
        if (valid.isEmpty()) return
        val dest = to.coerceIn(0, up.size)
        val moving = valid.map { up[it] }
        val before = valid.count { it < dest }
        valid.sortedDescending().forEach { up.removeAt(it) }
        up.addAll(dest - before, moving)
        val head = queue.subList(0, index + 1)
        val inSync = playerMatchesQueue()
        val newQueue = head + up
        if (!isRemote && inSync && valid.size == 1) {
            val absFrom = index + 1 + valid[0]
            val absTo = index + 1 + (dest - before)
            queue = newQueue
            if (absFrom != absTo) exo.moveMediaItem(absFrom, absTo)
        } else {
            applyQueue(newQueue, index)
        }
        queueDidChange()
        persist()
    }

    /** Reorder within the automatic up-next (offsets relative to `autoUpcoming`). */
    fun moveAutoUpcoming(from: Int, to: Int) {
        val base = manualUpcoming.size
        moveUpcoming(listOf(from + base), to + base)
    }

    fun clearUpcoming() {
        if (forward(ConnectCommand.ClearUpcoming)) return
        if (index !in queue.indices) return
        val removed = upcoming.map { it.id }.toSet()
        val inSync = playerMatchesQueue()
        queue = queue.subList(0, index + 1).toList()
        originalOrder = originalOrder?.filter { it.id !in removed }
        if (!isRemote) {
            if (inSync && exo.mediaItemCount > index + 1) exo.removeMediaItems(index + 1, exo.mediaItemCount) else if (!inSync) rebuildPlayer(exo.currentPosition)
        }
        queueDidChange()
        persist()
    }

    /** Clears only the songs queued by hand; the automatic up-next stays. */
    fun clearManualQueue() {
        val ids = manualUpcoming.map { it.id }
        if (ids.isEmpty()) return
        removeUpcomingIds(ids)
    }

    fun toggleShuffle() {
        if (forward(ConnectCommand.ToggleShuffle)) return
        if (queue.isEmpty()) { shuffle = !shuffle; return }
        if (shuffle) {
            val orig = originalOrder
            val cur = currentEntry
            if (orig != null && cur != null) {
                val i = orig.indexOfFirst { it.id == cur.id }.takeIf { it >= 0 } ?: 0
                applyQueue(orig, i)
            }
            originalOrder = null
            shuffle = false
        } else {
            originalOrder = queue
            val head = queue.subList(0, index + 1).toList()
            // The hand-queue keeps its order and its place at the front; only the automatic up-next shuffles.
            applyQueue(head + manualUpcoming + SmartShuffle.order(autoUpcoming), index)
            shuffle = true
        }
        queueDidChange()
        syncFavoriteState()
        persist()
    }

    fun cycleRepeat() = setRepeat(repeatMode.next)

    fun setRepeat(mode: RepeatMode) {
        if (forward(ConnectCommand.SetRepeat(mode))) return
        repeatMode = mode
        exo.repeatMode = when (mode) {
            RepeatMode.OFF -> Player.REPEAT_MODE_OFF
            RepeatMode.ALL -> Player.REPEAT_MODE_ALL
            RepeatMode.ONE -> Player.REPEAT_MODE_ONE
        }
        queueDidChange()
        syncFavoriteState()
        persist()
    }

    fun reset() {
        endNetworkWait()
        stopLocalAudio()
        exo.clearMediaItems()
        isBuffering = false
        mixProgress = null
        mixOutgoing = null
        offlineStash = null
        queue = emptyList()
        originalOrder = null
        index = 0
        currentTime = 0.0
        duration = 0.0
        isPlaying = false
        showNowPlaying = false
        sourceName = null
        sourceId = null
        autoplay = false
        saveFile.delete()
        App.prefs.edit().remove(TIME_KEY).apply()
        PlaybackService.refresh()
    }

    // MARK: - Loading

    /** Starts (or prepares) the song at `index`, from `at` seconds. */
    private fun loadCurrent(autoplay: Boolean, at: Double = 0.0) {
        // Another song chosen (or a retry): no longer waiting for this one.
        if (waitingForNetwork) endNetworkWait()
        if (localOnlyMode) {
            val entry = currentEntry
            if (entry != null && !isPlayableOffline(entry.track)) {
                // No connection: never wait on the network, go to the next song on the device.
                val i = queue.indices.firstOrNull { it > index && isPlayableOffline(queue[it].track) }
                if (i != null) {
                    index = i
                    return loadCurrent(autoplay)
                }
                reportStoppedIfNeeded()
                if (MixEngine.active) MixEngine.stop()
                exo.playWhenReady = false
                exo.stop()
                loadedEntryId = null
                isPlaying = false
                isBuffering = false
                ToastCenter.show("No connection: no more downloaded songs in the queue", Sym.wifiOff)
                return
            }
        }
        val entry = currentEntry ?: run { isPlaying = false; return }
        mixProgress = null
        mixOutgoing = null
        if (MixEngine.active) MixEngine.stop()
        if (!playerMatchesQueue()) rebuildPlayer((at * 1000).toLong())
        reportStoppedIfNeeded()
        currentTime = at
        duration = entry.track.duration
        ignoreTicksUntil = System.currentTimeMillis() + 400
        stall = null
        if (exo.currentMediaItemIndex != index || abs(exo.currentPosition - at * 1000) > 500 || exo.playbackState == Player.STATE_IDLE) {
            selfSeeking { exo.seekTo(index, (at * 1000).toLong()) }
        }
        if (exo.playbackState == Player.STATE_IDLE || exo.playerError != null) exo.prepare()
        markLoaded(entry, at, paused = !autoplay)
        if (autoplay) {
            ListeningHistory.record(entry.track)
            isBuffering = true
            ConnectManager.claimIfNeeded()
            PlaybackService.ensureStarted()
            exo.playWhenReady = true
            // Mix: start right away with the plain player, the Mix engine takes over in sync a few
            // seconds later (no waiting for the server to render).
            if (engineMode && entry.track.duration - at > 10) MixEngine.handOverSoon(entry)
        } else {
            exo.playWhenReady = false
        }
        queueDidChange()
        PlaybackService.refresh()
    }

    /** A new song became the loaded one: Jellyfin play session + report. */
    private fun markLoaded(entry: QueueEntry, at: Double, paused: Boolean) {
        loadedEntryId = entry.id
        loadedTrackId = entry.track.id
        loadedSession = JellyfinClient.newPlaySessionId()
        JellyfinClient.reportStart(entry.track.id, loadedSession, at, paused)
    }

    private fun reportStoppedIfNeeded(finished: Boolean = false) {
        val id = loadedTrackId ?: return
        if (loadedEntryId == null) return
        JellyfinClient.reportStopped(id, loadedSession, if (finished) duration else currentTime)
        loadedEntryId = null
    }

    /** ExoPlayer moved to another item (song ended, or we moved it). */
    private fun itemChanged(reason: Int) {
        if (isRemote || selfSeek) return
        val i = exo.currentMediaItemIndex
        val mediaId = exo.currentMediaItem?.mediaId ?: return
        val auto = reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO || reason == Player.MEDIA_ITEM_TRANSITION_REASON_REPEAT
        if (mediaId == loadedEntryId && reason != Player.MEDIA_ITEM_TRANSITION_REASON_REPEAT) return  // our own seek
        if (auto) {
            val finished = queue.firstOrNull { it.id == loadedEntryId }?.track
            if (finished != null && !userAdvanced) OfflineStore.listenedToEnd(finished)
            reportStoppedIfNeeded(finished = true)
        } else {
            reportStoppedIfNeeded()
        }
        userAdvanced = false
        val qi = if (queue.getOrNull(i)?.id == mediaId) i else queue.indexOfFirst { it.id == mediaId }
        if (qi < 0) return
        index = qi
        val entry = queue[qi]
        currentTime = 0.0
        duration = entry.track.duration
        stall = null
        markLoaded(entry, 0.0, paused = !exo.playWhenReady)
        ListeningHistory.record(entry.track)
        PlayerDiagnostics.log("advanced", mapOf("to" to entry.track.title, "reason" to reason))
        queueDidChange()
        PlaybackService.refresh()
        persist()
        if (engineMode && auto && entry.track.duration > 20) MixEngine.handOverSoon(entry)
    }

    /** The last song of the queue ended (no repeat). */
    private fun queueEnded() {
        if (MixEngine.active) return
        current?.let { OfflineStore.listenedToEnd(it) }
        reportStoppedIfNeeded(finished = true)
        // Autoplay may still be fetching more: give it a moment before calling it the end.
        if (autoplay && isLoadingRadio) return
        exo.playWhenReady = false
        selfSeeking { exo.seekTo(index, 0) }
        currentTime = 0.0
        isPlaying = false
        isBuffering = false
        persist()
        ToastCenter.show("End of the queue", Sym.stop)
    }

    private fun handleFailure(error: PlaybackException) {
        val network = error.errorCode in PlaybackException.ERROR_CODE_IO_UNSPECIFIED..PlaybackException.ERROR_CODE_IO_READ_POSITION_OUT_OF_RANGE
        val entry = currentEntry
        if (entry != null && !isPlayableOffline(entry.track) && (network || Connectivity.status != Connectivity.Status.ONLINE)) {
            // A streamed song failed on the network: most often the connection, not the song.
            // Ask the server; wait right here if it doesn't answer well.
            Connectivity.requestFailed()
            failedOrNoNetwork("playerError") { skipFailed() }
            return
        }
        skipFailed()
    }

    /** The song itself can't play (the server answers fine): the next one. */
    private fun skipFailed() {
        failureCount += 1
        ToastCenter.show("Can’t play this song", Sym.warning)
        if (failureCount >= 3 || queue.size <= 1) {
            exo.playWhenReady = false
            loadedEntryId = null
            isPlaying = false
            isBuffering = false
            return
        }
        index = (index + 1) % queue.size
        loadCurrent(autoplay = true)
    }

    // MARK: - State & clock

    private fun updatePlayingState() {
        if (isRemote) return
        if (waitingForNetwork) {
            // Paused on purpose while the network is gone: keep the spinner, nothing else.
            isPlaying = false
            isBuffering = pausedForOffline?.first ?: false
            return
        }
        if (MixEngine.active) return  // the engine reports its own state
        val state = exo.playbackState
        val wants = exo.playWhenReady && state != Player.STATE_ENDED && state != Player.STATE_IDLE
        val suppressed = exo.playbackSuppressionReason != Player.PLAYBACK_SUPPRESSION_REASON_NONE
        val playing = wants && !suppressed
        val buffering = playing && state == Player.STATE_BUFFERING
        if (buffering != isBuffering) isBuffering = buffering
        if (playing != isPlaying) {
            isPlaying = playing
            loadedTrackId?.let { if (loadedEntryId != null) JellyfinClient.reportProgress(it, loadedSession, currentTime, !playing) }
        }
        ConnectManager.sendProgress(force = true)
        if (playing) startTicker() else stopTicker()
    }

    private fun startTicker() {
        if (ticker != null) return
        ticker = App.scope.launch {
            while (isActive) {
                tick()
                delay(250)
            }
        }
    }

    private fun stopTicker() {
        ticker?.cancel()
        ticker = null
        if (!isRemote && !MixEngine.active && exo.playbackState != Player.STATE_IDLE) currentTime = exo.currentPosition / 1000.0
    }

    private fun tick() {
        if (isScrubbing || System.currentTimeMillis() < ignoreTicksUntil || isRemote || MixEngine.active) return
        val t = exo.currentPosition / 1000.0
        currentTime = t
        val now = System.currentTimeMillis()
        if (now - lastProgressReport > 10_000 && isPlaying) {
            lastProgressReport = now
            loadedTrackId?.let { JellyfinClient.reportProgress(it, loadedSession, t, false) }
        }
        ConnectManager.sendProgress()
        if (now - lastTimeSave > 5_000) {
            lastTimeSave = now
            App.prefs.edit().putFloat(TIME_KEY, t.toFloat()).apply()
        }
    }

    /** Called by the Mix engine while it plays (song time). */
    internal fun engineTime(t: Double, d: Double) {
        if (isScrubbing) return
        currentTime = t
        val track = current
        duration = if (track != null && track.duration > 0) track.duration else if (d > 0) d else duration
        val now = System.currentTimeMillis()
        if (now - lastProgressReport > 10_000 && isPlaying && track != null) {
            lastProgressReport = now
            JellyfinClient.reportProgress(track.id, MixEngine.session, t, false)
        }
        ConnectManager.sendProgress()
        if (now - lastTimeSave > 5_000) {
            lastTimeSave = now
            App.prefs.edit().putFloat(TIME_KEY, t.toFloat()).apply()
        }
    }

    internal fun engineState(playing: Boolean, buffering: Boolean) {
        isBuffering = buffering
        if (playing != isPlaying) isPlaying = playing
        ConnectManager.sendProgress(force = true)
    }

    /** The engine moved on to another song (inside a transition, or a plain start). */
    internal fun engineEntry(entryId: String, outgoing: Item?) {
        val i = queue.indexOfFirst { it.id == entryId }
        if (i < 0) return
        // (the engine reports the play sessions itself)
        current?.let { if (i != index) OfflineStore.listenedToEnd(it) }
        index = i
        mixOutgoing = outgoing
        val track = queue[i].track
        duration = track.duration
        ListeningHistory.record(track)
        // Keep ExoPlayer on the same song (paused) so the notification and a hand-back match.
        if (playerMatchesQueue() && exo.currentMediaItemIndex != i) {
            loadedEntryId = null
            selfSeeking { exo.seekTo(i, 0) }
        }
        queueDidChange()
        PlaybackService.refresh()
        persist()
    }

    internal fun engineFinished() {
        isPlaying = false
        isBuffering = false
        current?.let {
            JellyfinClient.reportStopped(it.id, MixEngine.session, duration)
            OfflineStore.listenedToEnd(it)
        }
        currentTime = 0.0
        mixProgress = null
        mixOutgoing = null
        persist()
        ToastCenter.show("End of the queue", Sym.stop)
    }

    /** The engine took over: ExoPlayer pauses on the same song (silent). */
    internal fun engineTookOver() {
        stopTicker()
        exo.playWhenReady = false
        reportStoppedIfNeeded()
    }

    /** The engine gives the song back to ExoPlayer at song time `t`. */
    internal fun engineGaveBack(entryId: String, t: Double, autoplay: Boolean) {
        val i = queue.indexOfFirst { it.id == entryId }
        if (i >= 0) index = i
        loadCurrent(autoplay = autoplay, at = t)
    }

    /**
     * Every second, whatever went wrong before: music that should play does play. Nothing moves for
     * 12 s although we want to play (stream stuck, server holding the connection…): reload the song
     * where it is. Still nothing 12 s later: next song. Never an endless spinner.
     */
    private fun checkPlayback() {
        if (isRemote || MixEngine.active || waitingForNetwork || decidingFailure) { stall = null; return }
        if (!exo.playWhenReady || isScrubbing || exo.playbackSuppressionReason != Player.PLAYBACK_SUPPRESSION_REASON_NONE) { stall = null; return }
        val entry = currentEntry ?: run { stall = null; return }
        val state = exo.playbackState
        if (state == Player.STATE_ENDED || state == Player.STATE_IDLE) { stall = null; return }
        val position = exo.currentPosition / 1000.0
        val now = System.currentTimeMillis()
        val s = stall
        if (s == null || s.entry != entry.id) {
            stall = Stall(entry.id, position, now)
            return
        }
        val step = s.position?.let { abs(position - it) } ?: 0.0
        if (s.position == null || step > 0.3) {  // moving
            s.position = position
            s.since = now
            if (step < 5) s.played += step
            if (s.played > 3) s.strikes = 0
            return
        }
        if (now - s.since < 12_000) return
        s.strikes += 1
        s.since = now
        s.played = 0.0
        PlayerDiagnostics.log("stalled", mapOf("strikes" to s.strikes, "state" to state))
        val streamed = !isPlayableOffline(entry.track)
        if (s.strikes == 1 && streamed && Connectivity.isOffline) {
            stall = null
            return waitForNetwork("stalled offline", true, position)
        }
        if (s.strikes == 1) {
            loadedEntryId = null
            selfSeeking { exo.seekTo(index, (position * 1000).toLong()) }
            exo.prepare()
            markLoaded(entry, position, paused = false)
            return
        }
        stall = null
        // Still stuck after a fresh stream: the network, or this song? Ask the server.
        if (streamed) return failedOrNoNetwork("stalled") { skipUnplayable() }
        skipUnplayable()
    }

    /** The song itself won't start (the server answers fine): the next one, or stop at the end. */
    private fun skipUnplayable() {
        if (index + 1 < queue.size || repeatMode == RepeatMode.ALL) {
            ToastCenter.show("This song won’t start: skipping to the next one", Sym.forward)
            index = if (index + 1 < queue.size) index + 1 else 0
            loadCurrent(autoplay = true)
            persist()
        } else {
            ToastCenter.show("This song won’t start", Sym.warning)
            reportStoppedIfNeeded()
            exo.playWhenReady = false
            isPlaying = false
            isBuffering = false
        }
    }

    // MARK: - Network loss

    /**
     * A streamed song stalled or failed: probe the server. It answers well → [otherwise] (the song
     * itself is broken). Offline or barely answering → wait for the network on this song.
     */
    private fun failedOrNoNetwork(reason: String, otherwise: () -> Unit) {
        if (decidingFailure || waitingForNetwork) return
        decidingFailure = true
        val t = currentTime
        val wasPlaying = exo.playWhenReady || isPlaying
        isBuffering = true
        App.scope.launch {
            Connectivity.probe()
            decidingFailure = false
            if (Connectivity.status == Connectivity.Status.ONLINE) otherwise() else waitForNetwork(reason, wasPlaying, t)
        }
    }

    /** Pause on this song, where it is, spinner on, "No Connection" up; resume by itself. */
    private fun waitForNetwork(reason: String, wasPlaying: Boolean, t: Double) {
        if (isRemote || currentEntry == null) return
        PlayerDiagnostics.log("waitForNetwork", mapOf("reason" to reason, "t" to t, "wasPlaying" to wasPlaying))
        pausedForOffline = wasPlaying to t
        currentTime = t
        stall = null
        if (MixEngine.active) { MixEngine.stop(); mixProgress = null; mixOutgoing = null }
        reportStoppedIfNeeded()
        waitingForNetwork = true  // first: the player callbacks below keep the spinner
        exo.playWhenReady = false
        exo.stop()  // the stuck stream goes: a fresh one when we're back
        loadedEntryId = null
        isPlaying = false
        isBuffering = wasPlaying  // "waiting", not "paused by you"
        persist()
        if (!alertedOutage) {
            alertedOutage = true
            networkAlert = true
        }
        networkWait?.cancel()
        networkWait = App.scope.launch {
            while (isActive) {
                delay(4_000)
                if (!waitingForNetwork) return@launch
                Connectivity.probe()
                if (Connectivity.status != Connectivity.Status.OFFLINE) {
                    resumeAfterNetwork()
                    return@launch
                }
            }
        }
    }

    /** The server answers again: the same song, from where it stopped. */
    private fun resumeAfterNetwork() {
        val saved = pausedForOffline
        endNetworkWait()
        val (wasPlaying, t) = saved ?: return
        PlayerDiagnostics.log("networkBack", mapOf("t" to t, "wasPlaying" to wasPlaying))
        loadCurrent(autoplay = wasPlaying, at = t)
    }

    private fun endNetworkWait() {
        networkWait?.cancel()
        networkWait = null
        pausedForOffline = null
        if (waitingForNetwork) isBuffering = false
        waitingForNetwork = false
        networkAlert = false
    }

    // MARK: - Up next, autoplay

    /**
     * After any queue / track change: let the server prepare the next online songs, and top the queue
     * up with recommendations when autoplay is on and it's about to run out.
     */
    private fun queueDidChange() {
        ConnectManager.stateDidChange()
        MixEngine.queueChanged()
        val keys = upcoming.take(3).mapNotNull { it.track.externalKey }
        if (keys.isNotEmpty()) SonalexApi.prepare(keys)
        // Endless: as soon as fewer than 5 songs remain, fetch more (never songs already in the
        // queue or heard recently — the server gets your last 150 songs to skip).
        val seed = current ?: return
        if (!autoplay || !ServerFeatures.online || isRemote || isLoadingRadio || upcoming.size >= 5) return
        isLoadingRadio = true
        val inQueue = queue.takeLast(150).map { it.track.title to (it.track.firstArtist?.name ?: it.track.artistLine) }
        val recent = ListeningHistory.recent(150) + inQueue
        App.scope.launch {
            try {
                val more = runCatching { SonalexApi.radio(seed, recent, 25) }.getOrNull() ?: return@launch
                val known = queue.map { ListeningHistory.signature(it.track) }.toMutableSet()
                val entries = more.filter { known.add(ListeningHistory.signature(it)) }.map { QueueEntry(it) }
                if (!autoplay || entries.isEmpty()) return@launch
                val inSync = playerMatchesQueue()
                queue = queue + entries
                originalOrder = originalOrder?.plus(entries)
                if (!isRemote) {
                    if (inSync) exo.addMediaItems(entries.map(::mediaItem)) else rebuildPlayer(exo.currentPosition)
                    // The queue had ended while we were fetching: carry on.
                    if (exo.playbackState == Player.STATE_ENDED) {
                        index += 1
                        loadCurrent(autoplay = true)
                    }
                }
                persist()
            } finally {
                isLoadingRadio = false
            }
        }
    }

    // MARK: - System controls

    /** Mirrors the favorite state onto the notification / Android Auto. */
    fun syncFavoriteState() = PlaybackService.refresh()

    fun isCurrentFavorite(): Boolean = current?.let(FavoritesStore::isFavorite) ?: false

    // MARK: - Persistence (queue survives restarts)

    fun persist() {
        ConnectManager.stateDidChange()
        App.prefs.edit().putFloat(TIME_KEY, currentTime.toFloat()).apply()
        val saved = SavedQueue(queue, index, shuffle, repeatMode, originalOrder, sourceName, sourceId, autoplay)
        // Encoding a long queue + writing it takes a moment: never on the tap's path.
        App.scope.launch(App.diskWriter) {
            runCatching { atomicWrite(saveFile, AppJson.encodeToString(SavedQueue.serializer(), saved).toByteArray()) }
        }
    }

    private fun restore() {
        val saved = runCatching { AppJson.decodeFromString(SavedQueue.serializer(), saveFile.readText()) }.getOrNull() ?: return
        if (saved.index !in saved.queue.indices) return
        queue = saved.queue
        index = saved.index
        shuffle = saved.shuffle
        repeatMode = saved.repeatMode
        originalOrder = saved.original
        sourceName = saved.source
        sourceId = saved.sourceId
        autoplay = saved.autoplay ?: false
        currentTime = App.prefs.getFloat(TIME_KEY, 0f).toDouble()
        duration = queue[index].track.duration
        exo.repeatMode = when (repeatMode) {
            RepeatMode.OFF -> Player.REPEAT_MODE_OFF
            RepeatMode.ALL -> Player.REPEAT_MODE_ALL
            RepeatMode.ONE -> Player.REPEAT_MODE_ONE
        }
        rebuildPlayer((currentTime * 1000).toLong())
    }

    /** Opens the app on Now Playing (notification tap). */
    fun openIntent(): Intent = Intent(App.context, com.alexgarin.sonalex.MainActivity::class.java)
        .setAction("com.alexgarin.sonalex.NOW_PLAYING")
        .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)

    internal fun startServiceIntent() = Intent(App.context, PlaybackService::class.java)

    internal fun startForegroundServiceCompat() {
        runCatching { ContextCompat.startForegroundService(App.context, startServiceIntent()) }
    }
}
