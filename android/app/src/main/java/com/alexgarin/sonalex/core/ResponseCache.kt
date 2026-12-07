package com.alexgarin.sonalex.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import java.io.File
import java.util.Calendar

/**
 * API responses kept in memory and on disk, so the library shows up instantly on launch.
 * Entries fetched before the last nightly backend update are still served, but revalidated in the
 * background (see JellyfinClient.send). Thread-safe: disk reads happen off the main thread.
 */
object ResponseCache {
    class Entry(val data: ByteArray, val date: Long)

    private val memory = HashMap<String, Entry>()
    /** Key → fetch time (ms) of everything on disk, so targeted invalidation reaches entries not loaded yet. */
    private val index = HashMap<String, Long>()
    private val dir: File by lazy { File(App.context.cacheDir, "api").apply { mkdirs() } }
    private val indexFile: File get() = File(dir, "index.json")
    private var loaded = false

    @Synchronized
    private fun ensureLoaded() {
        if (loaded) return
        loaded = true
        runCatching {
            val saved = AppJson.decodeFromString(MapSerializer(String.serializer(), Long.serializer()), indexFile.readText())
            index.putAll(saved)
        }
    }

    @Synchronized
    fun get(key: String): Entry? {
        ensureLoaded()
        memory[key]?.let { return it }
        val date = index[key] ?: return null
        val data = runCatching { fileFor(key).readBytes() }.getOrNull() ?: return null
        return Entry(data, date).also { memory[key] = it }
    }

    @Synchronized
    fun set(key: String, data: ByteArray) {
        ensureLoaded()
        val now = System.currentTimeMillis()
        memory[key] = Entry(data, now)
        index[key] = now
        val file = fileFor(key)
        App.scope.launch(App.diskWriter) { runCatching { atomicWrite(file, data) } }
        saveIndex()
    }

    @Synchronized
    fun removeAll() {
        memory.clear()
        index.clear()
        loaded = true
        // Synchronous so a write issued right after can't be wiped by a late cleanup.
        dir.listFiles()?.forEach { it.delete() }
    }

    /** Drops every entry whose URL contains `fragment` (e.g. "Playlist" after editing a playlist). */
    @Synchronized
    fun remove(matching: String) {
        ensureLoaded()
        val doomed = index.keys.filter { it.contains(matching) } + memory.keys.filter { it.contains(matching) }
        if (doomed.isEmpty()) return
        for (key in doomed.toSet()) {
            memory.remove(key)
            index.remove(key)
            fileFor(key).delete()
        }
        saveIndex()
    }

    private fun saveIndex() {
        val snapshot = HashMap(index)
        val file = indexFile
        App.scope.launch(App.diskWriter) {
            runCatching {
                atomicWrite(file, AppJson.encodeToString(MapSerializer(String.serializer(), Long.serializer()), snapshot).toByteArray())
            }
        }
    }

    /** FNV-1a: stable, short file names derived from the request URL. */
    private fun fileFor(key: String): File {
        var hash = 0xcbf29ce484222325UL
        for (b in key.toByteArray(Charsets.UTF_8)) {
            hash = hash xor b.toUByte().toULong()
            hash *= 0x100000001b3UL
        }
        return File(dir, hash.toString(16) + ".json")
    }
}

fun atomicWrite(file: File, data: ByteArray) {
    file.parentFile?.mkdirs()
    val tmp = File(file.parentFile, file.name + ".tmp")
    tmp.writeBytes(data)
    if (!tmp.renameTo(file)) {
        file.delete()
        tmp.renameTo(file)
    }
}

/** Bumped when fresh library data arrives; screens reload when it changes (see LibraryTask). */
object LibrarySync {
    var version by mutableIntStateOf(0)
        private set
    private var bumpJob: Job? = null

    /** Pull-to-refresh: forget everything and reload visible screens from the server. */
    fun refreshAll() {
        ResponseCache.removeAll()
        version += 1
    }

    /** Background revalidations finish one by one; reload screens once they settle. */
    fun scheduleBump() {
        bumpJob?.cancel()
        bumpJob = App.scope.launch {
            delay(800)
            version += 1
        }
    }

    /**
     * The backend updates the music every night at midnight: anything fetched before the last
     * 00:30 is revalidated (so at least one check per day).
     */
    fun lastBoundary(now: Long = System.currentTimeMillis()): Long {
        val c = Calendar.getInstance().apply {
            timeInMillis = now
            set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 30); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
        }
        val today = c.timeInMillis
        return if (now >= today) today else today - 86_400_000L
    }
}

suspend fun <T> io(block: suspend () -> T): T = withContext(kotlinx.coroutines.Dispatchers.IO) { block() }
