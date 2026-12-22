@file:Suppress("DEPRECATION")

package com.alexgarin.sonalex.core

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ArrowCircleDown
import androidx.compose.material.icons.rounded.*
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.vector.ImageVector
import com.alexgarin.sonalex.player.ConnectManager
import com.alexgarin.sonalex.player.PlayerManager
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** The iOS app's SF Symbols, as Material rounded icons. */
object Sym {
    val play = Icons.Rounded.PlayArrow
    val pause = Icons.Rounded.Pause
    val forward = Icons.Rounded.FastForward
    val backward = Icons.Rounded.FastRewind
    val shuffle = Icons.Rounded.Shuffle
    val repeat = Icons.Rounded.Repeat
    val repeatOne = Icons.Rounded.RepeatOne
    val star = Icons.Rounded.StarBorder
    val starFill = Icons.Rounded.Star
    val more = Icons.Rounded.MoreHoriz
    val plus = Icons.Rounded.Add
    val trash = Icons.Rounded.Delete
    val check = Icons.Rounded.Check
    val close = Icons.Rounded.Close
    val download = Icons.Outlined.ArrowCircleDown
    val downloaded = Icons.Rounded.DownloadForOffline
    val removeCircle = Icons.Rounded.RemoveCircleOutline
    val playNext = Icons.Rounded.QueuePlayNext
    val addToQueue = Icons.Rounded.QueueMusic
    val addToPlaylist = Icons.Rounded.PlaylistAdd
    val addedToPlaylist = Icons.Rounded.PlaylistAddCheck
    val clock = Icons.Rounded.Schedule
    val note = Icons.Rounded.MusicNote
    val noteList = Icons.Rounded.QueueMusic
    val mic = Icons.Rounded.Mic
    val album = Icons.Rounded.Album
    val library = Icons.Rounded.LibraryMusic
    val genres = Icons.Rounded.Piano
    val home = Icons.Rounded.Home
    val grid = Icons.Rounded.GridView
    val search = Icons.Rounded.Search
    val people = Icons.Rounded.People
    val personAdd = Icons.Rounded.PersonAdd
    val person = Icons.Rounded.Person
    val lyrics = Icons.Rounded.FormatQuote
    val list = Icons.Rounded.List
    val wand = Icons.Rounded.AutoAwesome
    val infinity = Icons.Rounded.AllInclusive
    val station = Icons.Rounded.Sensors
    val waveform = Icons.Rounded.GraphicEq
    val flame = Icons.Rounded.LocalFireDepartment
    val crown = Icons.Rounded.WorkspacePremium
    val headphones = Icons.Rounded.Headphones
    val playCircle = Icons.Rounded.PlayCircle
    val playCircleOutline = Icons.Rounded.PlayCircleOutline
    val pauseCircle = Icons.Rounded.PauseCircle
    val chart = Icons.Rounded.BarChart
    val history = Icons.Rounded.History
    val wifiOff = Icons.Rounded.WifiOff
    val wifi = Icons.Rounded.Wifi
    val warning = Icons.Rounded.Warning
    val error = Icons.Rounded.Error
    val stop = Icons.Rounded.StopCircle
    val photo = Icons.Rounded.Photo
    val pencil = Icons.Rounded.Edit
    val eye = Icons.Rounded.Visibility
    val link = Icons.Rounded.Link
    val sync = Icons.Rounded.Sync
    val settings = Icons.Rounded.Settings
    val chevronRight = Icons.Rounded.ChevronRight
    val chevronDown = Icons.Rounded.KeyboardArrowDown
    val back = Icons.Rounded.ArrowBackIosNew
    val volumeLow = Icons.Rounded.VolumeMute
    val volumeHigh = Icons.Rounded.VolumeUp
    val devices = Icons.Rounded.Devices
    val speaker = Icons.Rounded.Speaker
    val output = Icons.Rounded.SpeakerGroup
    val phone = Icons.Rounded.Smartphone
    val laptop = Icons.Rounded.Laptop
    val tablet = Icons.Rounded.Tablet
    val server = Icons.Rounded.Dns
    val lock = Icons.Rounded.Lock
    val seal = Icons.Rounded.Verified
    val code = Icons.Rounded.Code
    val hand = Icons.Rounded.PanTool
    val sort = Icons.Rounded.SwapVert
    val personOff = Icons.Rounded.PersonOff
    val logout = Icons.Rounded.Logout
    val arrowRight = Icons.Rounded.ArrowForward
    val clearQueue = Icons.Rounded.PlaylistRemove
    val requests = Icons.Rounded.PersonAddAlt
    val refresh = Icons.Rounded.Refresh
    val external = Icons.Rounded.OpenInNew
}

// MARK: - Toast (Apple-style HUD)

object ToastCenter {
    data class Toast(val id: Long, val message: String, val icon: ImageVector)

    var toast by mutableStateOf<Toast?>(null)
        private set
    private var hideJob: Job? = null
    private var counter = 0L

    fun show(message: String, icon: ImageVector = Sym.check) {
        if (com.alexgarin.sonalex.BuildConfig.DEBUG) android.util.Log.i("SonalexToast", message)
        toast = Toast(++counter, message, icon)
        hideJob?.cancel()
        hideJob = App.scope.launch {
            delay(1600)
            toast = null
        }
    }

    fun error(e: Throwable) {
        val message = when (e) {
            is java.io.IOException -> ApiError.Unreachable.message
            else -> e.message
        } ?: "Something went wrong."
        show(message, Sym.warning)
    }
}

/** A short server write (favourite, add-to-playlist, save) that must finish even if the app leaves. */
fun backgroundWrite(job: suspend () -> Unit) {
    App.scope.launch { job() }
}

// MARK: - Favorites

/** Local overrides so a star toggles instantly everywhere, before the server confirms. */
object FavoritesStore {
    private val overrides = mutableStateMapOf<String, Boolean>()

    fun isFavorite(item: Item): Boolean = overrides[item.id] ?: item.isFavoriteOnServer

    fun toggle(item: Item) {
        item.externalKey?.let { saveOnline(item, it); return }
        val newValue = !isFavorite(item)
        overrides[item.id] = newValue
        PlayerManager.syncFavoriteState()
        if (newValue) {
            ListenLater.remove(item.id)  // a favourite doesn't belong in "Listen Later"
            PlaylistSuggestions.favorited(item)  // "Add to …?" when the artist's songs are in a playlist
        }
        backgroundWrite {
            try {
                try {
                    JellyfinClient.setFavorite(item.id, newValue)
                    ConnectManager.sendFavorite(listOf(item.id), newValue)
                } catch (e: ApiError.Http) {
                    if (e.code != 404) throw e
                    // A friend's song (shared playlist): not in this library. The server favorites
                    // the user's own copy, filing it into their library first if needed.
                    val data = SonalexApi.send("/api/me/favorite/${item.id}", "POST", mapOf("favorite" to newValue), timeout = 120.0)
                    val own = runCatching {
                        (AppJson.parseToJsonElement(data.decodeToString()) as kotlinx.serialization.json.JsonObject)["itemId"]
                            ?.let { (it as? kotlinx.serialization.json.JsonPrimitive)?.takeIf { p -> p.isString }?.content }
                    }.getOrNull()
                    if (own != null) overrides[own] = newValue
                    ConnectManager.sendFavorite(listOfNotNull(item.id, own), newValue)
                    JellyfinClient.invalidateCache()
                }
            } catch (e: Exception) {
                overrides[item.id] = !newValue
                PlayerManager.syncFavoriteState()
                ToastCenter.error(e)
            }
        }
    }

    /** Favorite changed on another device (Connect). */
    fun applyRemote(ids: List<String>, value: Boolean) {
        for (id in ids) overrides[id] = value
        PlayerManager.syncFavoriteState()
    }

    /** Liking an online song downloads it into the library (then it's a normal favorite). */
    private fun saveOnline(item: Item, key: String) {
        if (overrides[item.id] == true) return
        overrides[item.id] = true
        ToastCenter.show("Adding to your library…", Sym.download)
        backgroundWrite {
            try {
                val saved = SonalexApi.save(key, favorite = true)
                overrides[saved.id] = true
                ListenLater.remove(saved.id)
                ConnectManager.sendFavorite(listOf(saved.id, item.id), true)
                PlayerManager.replaceTrack(key, saved)
                PlayerManager.syncFavoriteState()
                ToastCenter.show("Added to Favorites", Sym.starFill)
                PlaylistSuggestions.favorited(saved)
            } catch (e: Exception) {
                overrides.remove(item.id)
                ToastCenter.error(e)
            }
        }
    }

    fun reset() = overrides.clear()
}

// MARK: - Listen Later

/**
 * A light, self-tending playlist: quickly stash songs/albums/playlists to hear later. It only holds
 * songs that aren't in your favourites — favouriting one removes it from here automatically.
 */
object ListenLater {
    const val NAME = "Listen Later"
    private var cachedId: String? = null

    /** The "Listen Later" playlist, found by name (or created, private, on demand). */
    suspend fun playlistId(create: Boolean = true): String? {
        cachedId?.let { return it }
        // Known playlists first (no request), the server only if it isn't there.
        PlaylistStore.playlists.firstOrNull { it.title == NAME }?.let { cachedId = it.id; return it.id }
        val lists = runCatching {
            JellyfinClient.items(mapOf("IncludeItemTypes" to "Playlist", "SortBy" to "SortName"), cacheable = false)
        }.getOrDefault(emptyList())
        lists.firstOrNull { it.title == NAME }?.let { cachedId = it.id; return it.id }
        if (!create) return null
        cachedId = runCatching { JellyfinClient.createPlaylist(NAME, emptyList()) }.getOrNull()
        return cachedId
    }

    /** Stash a song / album / playlist for later — skipping anything already in favourites. */
    fun add(item: Item) {
        backgroundWrite {
            try {
                val tracks = JellyfinClient.tracks(item)
                val ids = tracks.filter { !it.isExternal && !FavoritesStore.isFavorite(it) }.map { it.id }
                if (ids.isEmpty()) {
                    ToastCenter.show("Already in your favorites", Sym.starFill)
                    return@backgroundWrite
                }
                val id = playlistId() ?: return@backgroundWrite
                JellyfinClient.addToPlaylist(id, ids)
                ToastCenter.show("Added to Listen Later", Sym.clock)
            } catch (e: Exception) {
                ToastCenter.error(e)
            }
        }
    }

    /** Drop a track from Listen Later once it becomes a favourite (nothing if it isn't there). */
    fun remove(trackId: String) {
        backgroundWrite {
            val id = playlistId(create = false) ?: return@backgroundWrite
            val entry = runCatching { JellyfinClient.playlistTracks(id) }.getOrNull()?.firstOrNull { it.id == trackId } ?: return@backgroundWrite
            val entryId = entry.playlistItemId ?: return@backgroundWrite
            runCatching { JellyfinClient.removeFromPlaylist(id, listOf(entryId)) }
        }
    }

    fun reset() {
        cachedId = null
    }
}
