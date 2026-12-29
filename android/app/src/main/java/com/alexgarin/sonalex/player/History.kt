package com.alexgarin.sonalex.player

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.AppJson
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.atomicWrite
import com.alexgarin.sonalex.core.folded
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import java.io.File
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import kotlin.math.abs
import kotlin.math.min
import kotlin.math.pow
import kotlin.random.Random

private fun dataFile(name: String) = File(App.context.filesDir, name)

private fun <T> loadJson(file: File, read: (String) -> T): T? = runCatching { read(file.readText()) }.getOrNull()

private fun saveJson(file: File, text: () -> String) {
    App.scope.launch(App.diskWriter) { runCatching { atomicWrite(file, text().toByteArray()) } }
}

// MARK: - Listening history

/**
 * What you listened to and when, kept on the phone (last 2000 plays). Feeds the smart shuffle and
 * keeps recommendations from repeating songs.
 */
object ListeningHistory {
    @Serializable
    data class Play(val signature: String, val title: String, val artist: String, val date: Long)

    private val file by lazy { dataFile("history.json") }
    private val plays: MutableList<Play> by lazy {
        (loadJson(file) { AppJson.decodeFromString(ListSerializer(Play.serializer()), it) } ?: emptyList()).toMutableList()
            .also { list -> list.forEach { lastBySignature[it.signature] = it.date } }
    }
    private val lastBySignature = HashMap<String, Long>()

    /** Same song whatever its source (library, Spotify, Deezer): normalized title + main artist. */
    fun signature(item: Item): String = signature(item.title, item.firstArtist?.name ?: item.artistLine)

    fun signature(title: String, artist: String): String {
        fun norm(s: String): String {
            var t = s.folded()
            val cut = t.indexOfFirst { it == '(' || it == '[' }
            if (cut >= 0) t = t.substring(0, cut)
            val dash = t.indexOf(" - ")
            if (dash >= 0) t = t.substring(0, dash)
            return t.filter { it.isLetterOrDigit() }
        }
        val main = artist.split(',', '&').firstOrNull() ?: artist
        return norm(title) + "|" + norm(main)
    }

    fun record(item: Item) {
        val list = plays
        val sig = signature(item)
        val now = System.currentTimeMillis()
        // Ignore the same song re-recorded within a minute (seek back, repeat-one…).
        lastBySignature[sig]?.let { if (now - it < 60_000) return }
        val play = Play(sig, item.title, item.firstArtist?.name ?: item.artistLine, now)
        list.add(play)
        lastBySignature[sig] = now
        if (list.size > 2000) list.subList(0, list.size - 2000).clear()
        val snapshot = list.toList()
        saveJson(file) { AppJson.encodeToString(ListSerializer(Play.serializer()), snapshot) }
    }

    /** Most recent of: our own history, Jellyfin's "last played" for library songs (epoch ms). */
    fun lastPlayed(item: Item): Long? {
        plays  // make sure the history is loaded
        val own = lastBySignature[signature(item)]
        val server = item.userData?.lastPlayedDate?.let(::parseDate)
        return when {
            own != null && server != null -> maxOf(own, server)
            else -> own ?: server
        }
    }

    /** The last `count` distinct songs heard, newest first (sent to the server to avoid repeats). */
    fun recent(count: Int): List<Pair<String, String>> {
        val seen = HashSet<String>()
        val out = ArrayList<Pair<String, String>>()
        for (p in plays.asReversed()) {
            if (!seen.add(p.signature)) continue
            out += p.title to p.artist
            if (out.size >= count) break
        }
        return out
    }

    /** Jellyfin's dates ("2026-12-06T22:15:33.1234567Z"): fraction trimmed to milliseconds. */
    fun parseDate(raw: String): Long? {
        var s = raw.trim()
        val dot = s.indexOf('.')
        if (dot >= 0) {
            var end = dot + 1
            while (end < s.length && s[end].isDigit()) end++
            val fraction = s.substring(dot + 1, end).padEnd(3, '0').take(3)
            s = s.substring(0, dot) + "." + fraction + s.substring(end)
        } else {
            val tPos = s.indexOf('T')
            if (tPos >= 0) {
                var end = tPos + 1
                while (end < s.length && (s[end].isDigit() || s[end] == ':')) end++
                s = s.substring(0, end) + ".000" + s.substring(end)
            }
        }
        if (s.endsWith("Z")) s = s.dropLast(1) + "+0000"
        else s = s.replace(Regex("([+-]\\d{2}):(\\d{2})$"), "$1$2")
        return runCatching {
            SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ", Locale.US).apply { timeZone = TimeZone.getTimeZone("UTC") }.parse(s)?.time
        }.getOrNull()
    }
}

/**
 * Shuffle that feels random but plays well: songs you haven't heard for a long time come first more
 * often, songs heard in the last hours go to the end, and the same artist is spread out instead of
 * playing back to back.
 */
object SmartShuffle {
    fun order(entries: List<QueueEntry>): List<QueueEntry> {
        if (entries.size <= 2) return entries.shuffled()
        val now = System.currentTimeMillis()
        // Weighted random order (Efraimidis–Spirakis): key = u^(1/weight), highest first.
        val keyed = entries.map { entry ->
            val last = ListeningHistory.lastPlayed(entry.track)
            val weight = if (last != null) {
                val hours = (now - last) / 3_600_000.0
                if (hours < 3) 0.02 else 1 + min(hours / 24, 60.0) / 6
            } else 6.0
            entry to Random.nextDouble(0.0001, 1.0).pow(1 / weight)
        }
        val ordered = keyed.sortedByDescending { it.second }.map { it.first }.toMutableList()

        // Spread artists: if a song has the same main artist as the previous one, swap in the next
        // song (within a few places) by someone else.
        fun artist(e: QueueEntry) = (e.track.firstArtist?.name ?: e.track.artistLine).lowercase()
        if (ordered.size > 3) {
            for (i in 1 until ordered.size) {
                if (artist(ordered[i]) != artist(ordered[i - 1])) continue
                val limit = min(ordered.size, i + 6)
                val j = (i + 1 until limit).firstOrNull { artist(ordered[it]) != artist(ordered[i - 1]) } ?: continue
                val tmp = ordered[i]; ordered[i] = ordered[j]; ordered[j] = tmp
            }
        }
        return ordered
    }
}

// MARK: - Play statistics

/** How often each song is listened to the end and skipped: feeds the automatic downloads. */
object PlayStats {
    @Serializable private data class Counts(val completed: Int = 0, val skipped: Int = 0, val last: Long = 0)

    private val file by lazy { dataFile("playstats.json") }
    private val counts: MutableMap<String, Counts> by lazy {
        (loadJson(file) { AppJson.decodeFromString(MapSerializer(String.serializer(), Counts.serializer()), it) } ?: emptyMap()).toMutableMap()
    }

    fun completed(track: Item) = update(track) { it.copy(completed = it.completed + 1, last = System.currentTimeMillis()) }
    fun skipped(track: Item) = update(track) { it.copy(skipped = it.skipped + 1) }

    /** Listened often, rarely skipped (Jellyfin's play count counts too). */
    fun score(track: Item): Double {
        val c = counts[track.id] ?: Counts()
        val plays = maxOf(c.completed, track.userData?.playCount ?: 0).toDouble()
        val skipRate = c.skipped.toDouble() / maxOf(1, c.completed + c.skipped)
        val recent = if (c.last > System.currentTimeMillis() - 30L * 86_400_000) 2.0 else 0.0
        return plays * (1 - skipRate) - c.skipped + recent
    }

    fun skipRate(track: Item): Double {
        val c = counts[track.id] ?: Counts()
        return c.skipped.toDouble() / maxOf(1, c.completed + c.skipped)
    }

    private fun update(track: Item, change: (Counts) -> Counts) {
        if (track.isExternal) return
        counts[track.id] = change(counts[track.id] ?: Counts())
        val snapshot = HashMap(counts)
        saveJson(file) { AppJson.encodeToString(MapSerializer(String.serializer(), Counts.serializer()), snapshot) }
    }
}

// MARK: - Favourite of the moment

/**
 * The song you've really been listening to the most lately. Only actual listens count (at least
 * 30 s, or half the song): tapping a song that doesn't start, or tapping it three times in a row,
 * counts for nothing, and the same song counts at most once every 10 minutes. Recent listens weigh
 * more (half-life ~5 days), and a song added to the library lately gets a small boost.
 */
object MomentFavorite {
    @Serializable private data class Listens(val item: Item, val dates: List<Long>)

    /** v2: older builds counted taps, not listens — that history is dropped. */
    private val file by lazy { dataFile("moment-v2.json") }
    private var listens: Map<String, Listens> = emptyMap()
    var current by mutableStateOf<Item?>(null); private set
    /** Times it was listened to over the last 7 days. */
    var weekCount by mutableIntStateOf(0); private set
    private var loaded = false

    fun load() {
        if (loaded) return
        loaded = true
        dataFile("moment.json").delete()
        listens = loadJson(file) { AppJson.decodeFromString(MapSerializer(String.serializer(), Listens.serializer()), it) } ?: emptyMap()
        recompute()
    }

    /** A tap on a song: no longer counted by itself (the listen that follows is). */
    @Suppress("UNUSED_PARAMETER")
    fun picked(track: Item) {}

    /** A song stopped being the current one after `seconds` of real playback. */
    fun listened(track: Item, seconds: Double) {
        load()
        if (!(track.isSong || track.type == null)) return
        val needed = if (track.duration > 0) min(30.0, track.duration * 0.5) else 30.0
        if (seconds < needed) return
        val now = System.currentTimeMillis()
        val l = listens[track.id] ?: Listens(track, emptyList())
        l.dates.lastOrNull()?.let { if (now - it < 600_000) return }
        val cutoff = now - 30L * 86_400_000
        val updated = listens.toMutableMap()
        updated[track.id] = Listens(track, l.dates.filter { it > cutoff } + now)
        listens = updated.filterValues { v -> v.dates.any { it > cutoff } }
        val snapshot = listens
        saveJson(file) { AppJson.encodeToString(MapSerializer(String.serializer(), Listens.serializer()), snapshot) }
        recompute()
    }

    fun isMoment(item: Item): Boolean = current?.id == item.id

    /** The songs listened to the most on this device over the last 7 days (widgets, without the server's history). */
    fun top(limit: Int): List<Pair<Item, Int>> {
        load()
        val since = System.currentTimeMillis() - 7L * 86_400_000
        return listens.values.map { l -> l.item to l.dates.count { it > since } }
            .filter { it.second > 0 }.sortedByDescending { it.second }.take(limit)
    }

    private fun addedRecently(item: Item, now: Long): Boolean {
        val raw = item.dateCreated ?: return false
        val date = runCatching { java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.US).parse(raw.take(10))?.time }.getOrNull() ?: return false
        return now - date < 21L * 86_400_000
    }

    private fun recompute() {
        val now = System.currentTimeMillis()
        fun score(l: Listens): Double {
            val base = l.dates.sumOf { 0.5.pow((now - it) / (5.0 * 86_400_000)) }
            return if (addedRecently(l.item, now)) base * 1.25 else base
        }
        // At least 3 listens over two weeks, and clearly ahead of the runner-up.
        val ranked = listens.values
            .filter { l -> l.dates.count { now - it < 14L * 86_400_000 } >= 3 }
            .map { it to score(it) }
            .sortedByDescending { it.second }
        val best = ranked.firstOrNull()
        val cur = current
        if (best != null && best.second >= 2.5 && (ranked.size < 2 || best.second >= ranked[1].second * 1.15)) {
            if (current?.id != best.first.item.id) current = best.first.item
            weekCount = best.first.dates.count { now - it < 7L * 86_400_000 }
        } else if (cur != null && listens[cur.id] != null &&
            (ranked.firstOrNull { it.first.item.id == cur.id }?.second ?: 0.0).let { s -> s >= 2.5 && s >= (ranked.firstOrNull()?.second ?: 0.0) * 0.9 }) {
            weekCount = listens.getValue(cur.id).dates.count { now - it < 7L * 86_400_000 }
        } else {
            current = null
            weekCount = 0
        }
    }
}

// MARK: - Recently played sources (playlists sorted by last listen)

object RecentSources {
    private val file by lazy { dataFile("recent-sources.json") }
    val lastPlayed = mutableStateMapOf<String, Long>()
    private var loaded = false

    private fun ensure() {
        if (loaded) return
        loaded = true
        loadJson(file) { AppJson.decodeFromString(MapSerializer(String.serializer(), Long.serializer()), it) }?.let { lastPlayed.putAll(it) }
    }

    fun played(sourceId: String?) {
        sourceId ?: return
        ensure()
        lastPlayed[sourceId] = System.currentTimeMillis()
        val snapshot = HashMap(lastPlayed)
        saveJson(file) { AppJson.encodeToString(MapSerializer(String.serializer(), Long.serializer()), snapshot) }
    }

    /** Most recently listened first; never listened keep their order, after. */
    fun sorted(items: List<Item>): List<Item> {
        ensure()
        return items.withIndex().sortedWith { a, b ->
            val da = a.value.playbackSourceId?.let { lastPlayed[it] }
            val db = b.value.playbackSourceId?.let { lastPlayed[it] }
            when {
                da != null && db != null -> db.compareTo(da)
                da != null -> -1
                db != null -> 1
                else -> a.index.compareTo(b.index)
            }
        }.map { it.value }
    }
}

internal fun approxEqual(a: Double, b: Double, tolerance: Double) = abs(a - b) < tolerance
