package com.alexgarin.sonalex.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.alexgarin.sonalex.player.Connectivity
import com.alexgarin.sonalex.player.RecentSources
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer

// MARK: - The user's playlists, at once

/**
 * The user's playlists (their own and the ones shared with them), shown at once from the last
 * answer kept on the device — offline too — and refreshed in the background. Sorted by when each
 * was last used on ANY of the user's devices (listened to, added to): the server keeps that
 * (`/api/me/playlists/recent`), this device adds its own moves right away. Same as iOS.
 */
object PlaylistStore {
    /** Newest first, as Jellyfin gives them. */
    var playlists by mutableStateOf<List<Item>>(emptyList()); private set
    /** Something was shown (cached or fresh): no spinner needed. */
    var loaded by mutableStateOf(false); private set
    /** Bumped when the last-use dates change (recomposes sorted lists). */
    var version by mutableStateOf(0); private set

    val query = mapOf("IncludeItemTypes" to "Playlist", "SortBy" to "DateCreated,SortName", "SortOrder" to "Descending")
    private const val USED_KEY = "playlists.lastUsed"
    private val used = HashMap<String, Long>()
    private var usedLoaded = false
    private var refreshing: Deferred<Unit>? = null
    private var lastRefresh = 0L

    private fun ensureUsed() {
        if (usedLoaded) return
        usedLoaded = true
        App.prefs.getString(USED_KEY, null)?.let { text ->
            runCatching { AppJson.decodeFromString(MapSerializer(String.serializer(), Long.serializer()), text) }
                .getOrNull()?.let { used.putAll(it) }
        }
    }

    private fun saveUsed() {
        val snapshot = HashMap(used)
        App.prefs.edit().putString(USED_KEY, AppJson.encodeToString(MapSerializer(String.serializer(), Long.serializer()), snapshot)).apply()
        version++
    }

    /** Fresh list and recents from the server (at most every 20 s unless [force]). */
    suspend fun refresh(force: Boolean = false) {
        refreshing?.let { it.await(); return }
        if (playlists.isEmpty()) JellyfinClient.cachedItems(query)?.let { playlists = it; loaded = true }
        if (!force && System.currentTimeMillis() - lastRefresh < 20_000) return
        val task = App.scope.async {
            runCatching { JellyfinClient.items(query, cacheable = false) }.getOrNull()?.let { playlists = it }
            loaded = true
            lastRefresh = System.currentTimeMillis()
            if (ServerFeatures.companion) {
                runCatching { SonalexApi.recentPlaylists() }.getOrNull()?.let { recent ->
                    ensureUsed()
                    for ((id, at) in recent) if (at > (used[key(id)] ?: 0L)) used[key(id)] = at
                    saveUsed()
                }
            }
        }
        refreshing = task
        try { task.await() } finally { refreshing = null }
    }

    /** A playlist was created, deleted or got songs: refresh (and it's the latest used). */
    fun changed(playlistId: String?) {
        playlistId?.let { touch(it) }
        App.scope.launch { refresh(force = true) }
    }

    /** Deleted here: gone from the list at once. */
    fun removed(playlistId: String) {
        playlists = playlists.filter { it.id != playlistId }
    }

    fun touch(playlistId: String) {
        ensureUsed()
        used[key(playlistId)] = System.currentTimeMillis()
        saveUsed()
    }

    fun lastUsed(playlist: Item): Long? {
        ensureUsed()
        val local = playlist.playbackSourceId?.let { RecentSources.lastPlayed[it] }
        val anywhere = used[key(playlist.id)]
        return listOfNotNull(local, anywhere).maxOrNull()
    }

    /** Most recently used first (on any device); never used keep their order, after. */
    fun sortedByUse(items: List<Item>): List<Item> = items.withIndex().sortedWith { a, b ->
        val da = lastUsed(a.value)
        val db = lastUsed(b.value)
        when {
            da != null && db != null -> db.compareTo(da)
            da != null -> -1
            db != null -> 1
            else -> a.index.compareTo(b.index)
        }
    }.map { it.value }

    fun reset() {
        playlists = emptyList()
        loaded = false
        used.clear()
        lastRefresh = 0L
        App.prefs.edit().remove(USED_KEY).apply()
    }

    private fun key(id: String) = id.replace("-", "").lowercase()
}

// MARK: - "Add to …?" after a favorite

@Serializable
data class PlaylistSuggestion(val artist: Artist? = null, val playlists: List<Playlist> = emptyList()) {
    @Serializable data class Artist(val id: String, val name: String? = null)
    @Serializable data class Playlist(val id: String, val name: String = "", val count: Int = 0, val total: Int = 0)
}

/**
 * When a song is added to the favorites: if most of its main artist's other songs are already in
 * one or more playlists, offer to add it there too. Asked ahead (when the song starts playing, and
 * for the next one), so the question shows at once when ★ is tapped.
 */
object PlaylistSuggestions {
    data class Offer(val song: Item, val artist: String, val playlists: List<PlaylistSuggestion.Playlist>)

    /** The question on screen (null: none). */
    var offer by mutableStateOf<Offer?>(null)

    private val answers = HashMap<String, PlaylistSuggestion>()
    private val asking = HashMap<String, Deferred<PlaylistSuggestion?>>()
    private val asked = HashSet<String>()

    /** Look ahead for a song that may be favorited soon (the one playing, the next one). */
    fun prefetch(song: Item?) {
        song ?: return
        if (!song.isSong || song.isExternal || FavoritesStore.isFavorite(song)) return
        startFetch(song)
    }

    private fun startFetch(song: Item) {
        if (!ServerFeatures.companion || answers.containsKey(song.id) || asking.containsKey(song.id) || Connectivity.isOffline) return
        val task = CompletableDeferred<PlaylistSuggestion?>()
        asking[song.id] = task
        App.scope.launch {
            val answer = runCatching { SonalexApi.playlistSuggestions(song.id) }.getOrNull()
            if (answer != null) answers[song.id] = answer
            asking.remove(song.id)
            if (answers.size > 200) answers.clear()
            task.complete(answer)
        }
    }

    /** Just favorited: ask, if there's something to offer (at once when it was fetched ahead). */
    fun favorited(song: Item) {
        if (!song.isSong || song.isExternal || !ServerFeatures.companion || song.id in asked) return
        App.scope.launch {
            var answer = answers[song.id]
            if (answer == null) {
                if (!asking.containsKey(song.id)) startFetch(song)
                answer = asking[song.id]?.await() ?: answers[song.id]
            }
            if (answer == null || answer.playlists.isEmpty() || offer != null || !FavoritesStore.isFavorite(song)) return@launch
            asked += song.id
            offer = Offer(song, answer.artist?.name ?: song.firstArtist?.name ?: "", answer.playlists)
        }
    }

    fun accept(playlist: PlaylistSuggestion.Playlist, offer: Offer) {
        this.offer = null
        answers.remove(offer.song.id)
        backgroundWrite {
            try {
                JellyfinClient.addToPlaylist(playlist.id, listOf(offer.song.id))
                ToastCenter.show("Added to “${playlist.name}”")
            } catch (e: Exception) {
                ToastCenter.error(e)
            }
        }
    }

    /** The song was added to a playlist some other way: what was fetched is stale. */
    fun forget(songId: String) { answers.remove(songId) }

    fun reset() {
        answers.clear()
        asking.clear()
        asked.clear()
        offer = null
    }
}
