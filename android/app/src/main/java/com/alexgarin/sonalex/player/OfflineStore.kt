@file:OptIn(UnstableApi::class)

package com.alexgarin.sonalex.player

import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.ContentMetadata
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.AppJson
import com.alexgarin.sonalex.core.FavoritesStore
import com.alexgarin.sonalex.core.Format
import com.alexgarin.sonalex.core.Http
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.ToastCenter
import com.alexgarin.sonalex.core.atomicWrite
import com.alexgarin.sonalex.core.await
import com.alexgarin.sonalex.core.fetchBytes
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import okhttp3.Request
import java.io.File

// MARK: - Songs on this device

/**
 * Songs kept on this device: downloaded by hand (a song, an album, a playlist kept in sync),
 * automatically (favourites listened to the most and rarely skipped, within a size limit, on Wi-Fi),
 * or kept after being listened to the end (no new download: the file was cached while it streamed).
 * Played from here instantly, even offline.
 */
object OfflineStore {
    @Serializable
    data class Entry(
        val file: String,
        val bytes: Long,
        val added: Long,
        val manual: Boolean,
        val title: String,
        /** The song itself, to list downloads even offline. */
        val item: Item? = null,
    )

    val entries = mutableStateMapOf<String, Entry>()  // Jellyfin item id → file
    val downloading = mutableStateListOf<String>()
    val offlinePlaylists = mutableStateListOf<String>()

    /** Read from the playback threads: item id → absolute file path. */
    @Volatile private var files: Map<String, String> = emptyMap()

    private val queue = ArrayList<Pair<Item, Boolean>>()
    private var working = false
    private val playlistTracks = HashMap<String, Set<String>>()

    val dir: File by lazy { File(App.context.filesDir, "Offline").apply { mkdirs() } }
    private val indexFile get() = File(dir, "index.json")

    var autoEnabled by mutableStateOf(true)
        private set
    var limitGB by mutableDoubleStateOf(2.0)
        private set

    fun setAuto(on: Boolean) {
        autoEnabled = on
        App.prefs.edit().putBoolean("offline.auto", on).apply()
        if (on) App.scope.launch { autoSync() }
    }

    fun setLimit(gb: Double) {
        limitGB = gb
        App.prefs.edit().putFloat("offline.limitGB", gb.toFloat()).apply()
        App.scope.launch { autoSync() }
    }

    val usedBytes: Long get() = entries.values.sumOf { it.bytes }

    fun load() {
        autoEnabled = App.prefs.getBoolean("offline.auto", true)
        limitGB = App.prefs.getFloat("offline.limitGB", 2f).toDouble()
        offlinePlaylists.clear()
        offlinePlaylists.addAll(App.prefs.getStringSet("offline.playlists", emptySet()) ?: emptySet())
        OfflineCovers.dir.mkdirs()
        val saved = runCatching {
            AppJson.decodeFromString(MapSerializer(String.serializer(), Entry.serializer()), indexFile.readText())
        }.getOrNull() ?: emptyMap()
        entries.clear()
        entries.putAll(saved.filter { File(dir, it.value.file).exists() })
        refreshFiles()
    }

    private fun refreshFiles() {
        files = entries.mapValues { File(dir, it.value.file).absolutePath }
    }

    // MARK: Lookup

    fun isDownloaded(item: Item): Boolean = !item.isExternal && entries[item.id] != null

    /** Thread-safe (used by the data source while it opens a track). */
    fun localPath(itemId: String): String? = files[itemId]

    fun localFile(item: Item): File? = entries[item.id]?.let { File(dir, it.file) }

    fun isOffline(playlist: Item): Boolean = playlist.id in offlinePlaylists

    /** Songs on this device, most recently added first. */
    val songs: List<Item>
        get() = entries.values.sortedByDescending { it.added }.mapNotNull { it.item }

    /** Older entries without the song are filled in from Jellyfin once; covers kept with them. */
    suspend fun fillMissingItems() {
        val missing = entries.filter { it.value.item == null }.keys.toList()
        if (missing.isNotEmpty()) {
            for (chunk in missing.chunked(100)) {
                val items = runCatching {
                    JellyfinClient.items(mapOf("Ids" to chunk.joinToString(","), "IncludeItemTypes" to "Audio"), cacheable = false)
                }.getOrNull() ?: break
                for (item in items) entries[item.id]?.let { entries[item.id] = it.copy(item = item) }
            }
            save()
        }
        for (item in songs) saveCover(item)
    }

    /** The song's cover, kept with it (see OfflineCovers). Songs of an album share one file. */
    private suspend fun saveCover(track: Item) {
        val url = JellyfinClient.artUrl(track, 200f) ?: return
        val dest = OfflineCovers.file(url) ?: return
        if (dest.exists()) return
        val (code, data) = runCatching { Http.client(30.0).fetchBytes(Request.Builder().url(url).build()) }.getOrNull() ?: return
        if (code != 200 || data.size < 100) return
        withContext(Dispatchers.IO) { runCatching { atomicWrite(dest, data) } }
    }

    /** Covers no song on this device uses any more. */
    private fun removeUnusedCovers() {
        val used = entries.values.mapNotNull { e -> e.item?.let { JellyfinClient.artUrl(it, 200f) }?.let(OfflineCovers::file)?.name }.toSet()
        App.scope.launch(Dispatchers.IO) {
            OfflineCovers.dir.listFiles()?.forEach { if (it.name !in used) it.delete() }
        }
    }

    // MARK: Manual downloads

    fun download(items: List<Item>) {
        val songs = items.filter { it.isSong && !it.isExternal && entries[it.id] == null }
        for (song in songs) if (queue.none { it.first.id == song.id }) queue += song to true
        // Already here automatically: now kept for good.
        for (item in items) entries[item.id]?.let { if (!it.manual) entries[item.id] = it.copy(manual = true) }
        save()
        if (songs.isNotEmpty()) ToastCenter.show("Downloading ${Format.songCount(songs.size)}…", Sym.download)
        work()
    }

    fun remove(items: List<Item>) = removeIds(items.map { it.id })

    private fun removeIds(ids: List<String>) {
        for (id in ids) entries.remove(id)?.let { File(dir, it.file).delete() }
        save()
        removeUnusedCovers()
    }

    fun setOffline(playlist: Item, on: Boolean) {
        if (on) { if (playlist.id !in offlinePlaylists) offlinePlaylists.add(playlist.id) } else offlinePlaylists.remove(playlist.id)
        App.prefs.edit().putStringSet("offline.playlists", offlinePlaylists.toSet()).apply()
        App.scope.launch {
            val tracks = runCatching { JellyfinClient.tracks(playlist) }.getOrNull() ?: return@launch
            if (on) download(tracks)
            else remove(tracks.filter { entries[it.id]?.manual == true && !inOtherOfflinePlaylist(it) })
        }
    }

    private fun inOtherOfflinePlaylist(track: Item): Boolean =
        playlistTracks.any { (id, set) -> id in offlinePlaylists && track.id in set }

    /** Offline playlists follow their changes (new songs downloaded). */
    suspend fun syncPlaylists() {
        for (id in offlinePlaylists.toList()) {
            val tracks = runCatching { JellyfinClient.playlistTracks(id) }.getOrNull() ?: continue
            playlistTracks[id] = tracks.map { it.id }.toSet()
            download(tracks)
        }
    }

    fun removeAll() {
        for (e in entries.values) File(dir, e.file).delete()
        entries.clear()
        removeUnusedCovers()
        offlinePlaylists.clear()
        App.prefs.edit().putStringSet("offline.playlists", emptySet()).apply()
        save()
    }

    // MARK: Automatic downloads

    private val limitBytes: Long get() = (limitGB * 1_073_741_824).toLong()

    /** Favourites, best score first (listened often, rarely skipped), as much as the limit holds. */
    suspend fun autoSync() {
        if (!autoEnabled) return
        val favs = runCatching {
            JellyfinClient.items(mapOf("IncludeItemTypes" to "Audio", "Filters" to "IsFavorite", "Limit" to "3000"), cacheable = false)
        }.getOrNull() ?: return
        val ranked = favs.filter { !it.isExternal && PlayStats.skipRate(it) < 0.5 }.sortedByDescending { PlayStats.score(it) }
        val manualBytes = entries.values.filter { it.manual }.sumOf { it.bytes }
        var budget = limitBytes - manualBytes
        val wanted = HashSet<String>()
        for (track in ranked) {
            val size = entries[track.id]?.bytes ?: (track.duration * 20_000).toLong()  // ≤ 160 kbit/s
            if (budget - size <= 0) break
            budget -= size
            wanted += track.id
        }
        // Automatic songs that fell out of the selection make room.
        removeIds(entries.filter { !it.value.manual && it.key !in wanted }.keys.toList())
        for (track in ranked) {
            if (track.id in wanted && entries[track.id] == null && queue.none { it.first.id == track.id }) queue += track to false
        }
        work()
    }

    /**
     * A song was listened to the end: if it's a favourite worth keeping, keep the copy cached while
     * it streamed (no new download).
     */
    fun listenedToEnd(track: Item) {
        PlayStats.completed(track)
        if (!autoEnabled || track.isExternal || entries[track.id] != null) return
        if (!FavoritesStore.isFavorite(track) || PlayStats.skipRate(track) >= 0.5) return
        if (!StreamCache.isComplete(track.id)) return
        App.scope.launch {
            val name = "${track.id}.audio"
            val dest = File(dir, name)
            val size = withContext(Dispatchers.IO) { StreamCache.copyTo(track.id, dest) } ?: return@launch
            if (usedBytes + size > limitBytes) { dest.delete(); return@launch }
            entries[track.id] = Entry(name, size, System.currentTimeMillis(), false, track.title, track)
            save()
            saveCover(track)
        }
    }

    // MARK: Worker

    private fun work() {
        if (working || queue.isEmpty()) return
        working = true
        App.scope.launch {
            while (queue.isNotEmpty()) {
                val (track, manual) = queue.removeAt(0)
                if (entries[track.id] != null) continue
                // Automatic downloads: Wi-Fi only.
                if (!manual && Connectivity.isMetered) continue
                downloading.add(track.id)
                fetch(track, manual)
                downloading.remove(track.id)
            }
            working = false
        }
    }

    private suspend fun fetch(track: Item, manual: Boolean) {
        // The original when it's already light (many are ~130 kbit/s), else compact AAC 160 kbit/s.
        val original = JellyfinClient.fileUrl(track.id)
        var heavy = false
        if (original != null && track.duration > 0) {
            val head = runCatching {
                Http.client(30.0).await(Request.Builder().url(original).head().build()).use { it.header("Content-Length")?.toLongOrNull() }
            }.getOrNull()
            if (head != null && head > 0) heavy = head * 8 / track.duration > 200_000
        }
        val compact = JellyfinClient.compactFileUrl(track.id)
        val candidates = if (heavy) listOfNotNull(compact, original) else listOfNotNull(original)
        for (url in candidates) {
            val name = "${track.id}.audio"
            val dest = File(dir, name)
            val ok = withContext(Dispatchers.IO) {
                runCatching {
                    Http.client(600.0).newCall(Request.Builder().url(url).build()).execute().use { r ->
                        if (r.code != 200) return@use false
                        val tmp = File(dir, "$name.part")
                        tmp.outputStream().use { out -> r.body?.byteStream()?.copyTo(out) }
                        if (tmp.length() < 10_000) { tmp.delete(); return@use false }
                        dest.delete()
                        tmp.renameTo(dest)
                    }
                }.getOrDefault(false)
            }
            if (!ok) continue
            entries[track.id] = Entry(name, dest.length(), System.currentTimeMillis(), manual, track.title, track)
            save()
            saveCover(track)
            return
        }
    }

    private fun save() {
        refreshFiles()
        val snapshot = HashMap(entries)
        App.scope.launch(App.diskWriter) {
            runCatching {
                atomicWrite(indexFile, AppJson.encodeToString(MapSerializer(String.serializer(), Entry.serializer()), snapshot).toByteArray())
            }
        }
    }
}

// MARK: - Covers of the songs on this device

/**
 * Covers of the downloaded songs, saved next to them: lists, the player and the notification show
 * them instantly, even offline. The image loader looks here before going to the network.
 */
object OfflineCovers {
    val dir: File by lazy { File(App.context.filesDir, "Offline/Covers") }

    /**
     * One file per picture whatever size is asked: `…/Items/<id>/Images/Primary?tag=<tag>` →
     * `<id>-<tag>.jpg` (a new cover on Jellyfin has a new tag, so it's fetched again).
     */
    fun file(url: String): File? {
        val uri = Uri.parse(url)
        val parts = uri.pathSegments ?: return null
        val i = parts.lastIndexOf("Items")
        if (i < 0 || parts.size <= i + 3 || parts[i + 2] != "Images" || parts[i + 3] != "Primary") return null
        val tag = uri.getQueryParameter("tag") ?: ""
        return File(dir, "${parts[i + 1]}-$tag.jpg")
    }
}

// MARK: - Stream cache (what was just listened to)

/**
 * Songs recorded while they streamed (ExoPlayer's cache): replays and going back start instantly,
 * and a song listened to the end can be kept offline without downloading it again. ~600 MB, least
 * recently used out.
 */
object StreamCache {
    val cache: SimpleCache by lazy {
        SimpleCache(File(App.context.cacheDir, "stream"), LeastRecentlyUsedCacheEvictor(600L shl 20),
            StandaloneDatabaseProvider(App.context))
    }

    fun key(trackId: String) = "jf:$trackId"

    /** The whole file is in the cache: plays without network. */
    fun isComplete(trackId: String): Boolean = runCatching {
        val key = key(trackId)
        val length = ContentMetadata.getContentLength(cache.getContentMetadata(key))
        length > 0 && cache.isCached(key, 0, length)
    }.getOrDefault(false)

    /** Copies a complete cached file to `dest`; its size, or null. */
    fun copyTo(trackId: String, dest: File): Long? = runCatching {
        val key = key(trackId)
        val source = CacheDataSource.Factory().setCache(cache).setUpstreamDataSourceFactory(null).createDataSource()
        val spec = DataSpec.Builder().setUri(Uri.parse("sonalex://track/$trackId")).setKey(key).build()
        val tmp = File(dest.parentFile, dest.name + ".part")
        source.open(spec)
        try {
            tmp.outputStream().use { out ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = source.read(buf, 0, buf.size)
                    if (n < 0) break
                    out.write(buf, 0, n)
                }
            }
        } finally {
            source.close()
        }
        if (tmp.length() < 10_000) { tmp.delete(); return null }
        dest.delete()
        tmp.renameTo(dest)
        dest.length()
    }.getOrNull()
}
