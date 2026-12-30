package com.alexgarin.sonalex.ui.screens

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.alexgarin.sonalex.core.Format
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.OnlineAlbum
import com.alexgarin.sonalex.core.OnlineAlbumPage
import com.alexgarin.sonalex.core.OnlineArtist
import com.alexgarin.sonalex.core.OnlineArtistPage
import com.alexgarin.sonalex.core.OnlinePlaylist
import com.alexgarin.sonalex.core.OnlinePlaylistPage
import com.alexgarin.sonalex.core.OnlineTrack
import com.alexgarin.sonalex.core.SonalexApi
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.folded
import com.alexgarin.sonalex.player.PlayerManager
import com.alexgarin.sonalex.ui.Accent
import com.alexgarin.sonalex.ui.AppRouter
import com.alexgarin.sonalex.ui.ArtistHero
import com.alexgarin.sonalex.ui.Artwork
import com.alexgarin.sonalex.ui.DetailHeader
import com.alexgarin.sonalex.ui.DetailPage
import com.alexgarin.sonalex.ui.EmptyState
import com.alexgarin.sonalex.ui.Leading
import com.alexgarin.sonalex.ui.LoadingView
import com.alexgarin.sonalex.ui.PlayShuffleButtons
import com.alexgarin.sonalex.ui.Route
import com.alexgarin.sonalex.ui.SectionHeader
import com.alexgarin.sonalex.ui.Shelf
import com.alexgarin.sonalex.ui.Theme
import com.alexgarin.sonalex.ui.TrackRow
import com.alexgarin.sonalex.ui.Type
import com.alexgarin.sonalex.ui.VersionSwitch
import com.alexgarin.sonalex.ui.bold
import com.alexgarin.sonalex.ui.medium
import com.alexgarin.sonalex.ui.pressable
import com.alexgarin.sonalex.ui.rememberModel
import com.alexgarin.sonalex.ui.semibold
import kotlinx.coroutines.launch

// MARK: - Cards

@Composable
fun OnlineArtistCircle(artist: OnlineArtist, size: Dp = 104.dp) {
    Column(Modifier.width(size).pressable { AppRouter.open(Route.OnlineArtist(artist.id, artist.name)) },
        horizontalAlignment = Alignment.CenterHorizontally) {
        Artwork(artist.image, Modifier.size(size), circle = true, artistName = artist.name, points = size.value)
        Spacer(Modifier.height(8.dp))
        Text(artist.name, style = Type.subheadline.medium(), maxLines = 1, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center)
    }
}

@Composable
fun OnlineAlbumCard(album: OnlineAlbum, width: Dp = 150.dp) {
    val kind = if (album.type == "single") (if ((album.totalTracks ?: 1) > 3) "EP" else "Single") else "Album"
    Column(Modifier.width(width).pressable { AppRouter.open(Route.OnlineAlbum(album.id, album.name)) }) {
        Artwork(album.image, Modifier.size(width), cornerRadius = 8.dp, points = width.value)
        Spacer(Modifier.height(6.dp))
        Text(album.name, style = Type.subheadline.medium(), maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(listOfNotNull(kind, album.year?.toString()).joinToString(" · "), style = Type.subheadline, color = Theme.colors.secondaryLabel, maxLines = 1)
    }
}

@Composable
fun OnlinePlaylistCard(playlist: OnlinePlaylist, width: Dp = 150.dp) {
    Column(Modifier.width(width).pressable { AppRouter.open(Route.OnlinePlaylist(playlist.id, playlist.name)) }) {
        Artwork(playlist.image, Modifier.size(width), cornerRadius = 8.dp, placeholder = Sym.noteList, points = width.value)
        Spacer(Modifier.height(6.dp))
        Text(playlist.name, style = Type.subheadline.medium(), maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(playlist.owner ?: "Playlist", style = Type.subheadline, color = Theme.colors.secondaryLabel, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

// MARK: - Library match

object NameMatch {
    /** Case, accents and punctuation ignored; "(feat. …)" / "- Remastered" dropped. */
    fun key(s: String?): String {
        var t = (s ?: "").folded()
        t = t.replace(Regex("\\s*[(\\[][^)\\]]*[)\\]]"), "")
        t = t.replace(Regex("\\s+-\\s+.*$"), "")
        return t.filter { it.isLetterOrDigit() }
    }

    /** The library artist with this name, if any. */
    suspend fun libraryArtist(name: String): Item? =
        runCatching { JellyfinClient.search(name) }.getOrNull()?.artists?.firstOrNull { key(it.title) == key(name) }

    /** The library album with this title by this artist, if any. */
    suspend fun libraryAlbum(title: String, artist: String?): Item? =
        runCatching { JellyfinClient.search(title) }.getOrNull()?.albums?.firstOrNull { album ->
            key(album.title) == key(title) && (artist == null || key(album.albumArtistLine).contains(key(artist)) || key(artist).contains(key(album.albumArtistLine)))
        }
}

// MARK: - Online artist

class OnlineArtistModel(val artistId: String) {
    var page by mutableStateOf<OnlineArtistPage?>(null)
    var error by mutableStateOf<String?>(null)
    var localArtist by mutableStateOf<Item?>(null)
    var listeners by mutableStateOf<String?>(null)
    var starting by mutableStateOf(false)
}

/** An artist from the online catalog: downloaded songs play from the library, the others stream. */
@Composable
fun OnlineArtistScreen(artistId: String, name: String) {
    val model = rememberModel("onlineArtist") { OnlineArtistModel(artistId) }
    val scope = rememberCoroutineScope()
    val state = rememberLazyListState()
    val density = LocalDensity.current
    val player = PlayerManager
    LaunchedEffect(Unit) {
        if (model.page == null) try { model.page = SonalexApi.artist(artistId) } catch (e: Exception) { model.error = e.message }
    }
    LaunchedEffect(Unit) {
        if (model.listeners == null) model.listeners = runCatching { SonalexApi.monthlyListeners(artistId) }.getOrNull()
    }
    val displayName = model.page?.artist?.name ?: name
    LaunchedEffect(displayName) { model.localArtist = NameMatch.libraryArtist(displayName) }

    /** The rest of the artist's songs follow, if the user is still listening to this artist. */
    fun appendRest(top: List<OnlineTrack>, shuffled: Boolean) {
        val known = top.map { it.key }.toSet()
        scope.launch {
            val all = runCatching { SonalexApi.artistTracks(artistId) }.getOrNull() ?: return@launch
            val rest = all.filter { it.key !in known }.map { it.item }
            if (player.sourceName != displayName || rest.isEmpty()) return@launch
            player.addToQueue(if (shuffled) rest.shuffled() else rest)
        }
    }
    fun playAll(shuffle: Boolean) {
        val page = model.page ?: return
        if (page.top.isNotEmpty()) {
            player.play(page.top.map { it.item }, shuffle = shuffle, source = displayName)
            appendRest(page.top, shuffle)
            return
        }
        model.starting = true
        scope.launch {
            try {
                val all = runCatching { SonalexApi.artistTracks(artistId) }.getOrNull()
                if (!all.isNullOrEmpty()) player.play(all.map { it.item }, shuffle = shuffle, source = displayName)
            } finally {
                model.starting = false
            }
        }
    }

    DetailPage(displayName, state, titleAfterPx = with(density) { 280.dp.roundToPx() }, transparentBar = true) {
        item("hero") {
            Column(verticalArrangement = Arrangement.spacedBy(20.dp)) {
                ArtistHero(displayName, 380.dp, model.listeners) {
                    Artwork(model.page?.artist?.image, Modifier.fillMaxSize(), cornerRadius = 0.dp, placeholder = Sym.mic,
                        artistName = displayName, points = 420f, border = false)
                }
                VersionSwitch(true, model.localArtist?.let { Route.Artist(it) })
            }
        }
        val page = model.page
        when {
            page != null -> {
                item("buttons") { PlayShuffleButtons({ playAll(false) }, { playAll(true) }, Modifier.padding(20.dp), enabled = !model.starting) }
                if (page.top.isNotEmpty()) {
                    item("popular") { SectionHeader("Popular Songs", modifier = Modifier.padding(top = 8.dp, bottom = 4.dp)) }
                    itemsIndexed(page.top, key = { _, t -> t.key }) { i, track ->
                        TrackRow(track.item, showArtist = false, showDownloaded = true, dividerStart = 80.dp) {
                            player.play(page.top.map { it.item }, startAt = i, source = displayName)
                            appendRest(page.top, false)
                        }
                    }
                }
                if (page.albums.isNotEmpty()) item("albums") {
                    Box(Modifier.padding(top = 28.dp)) { Shelf("Albums") { items(page.albums, key = { it.id }) { OnlineAlbumCard(it) } } }
                }
                if (page.singles.isNotEmpty()) item("singles") {
                    Box(Modifier.padding(top = 28.dp)) { Shelf("Singles & EPs") { items(page.singles, key = { it.id }) { OnlineAlbumCard(it) } } }
                }
            }
            model.error != null -> item { EmptyState("Artist Unavailable", Sym.wifiOff, model.error) }
            else -> item { LoadingView() }
        }
    }
}

// MARK: - Online album

/** An album from the online catalog. Playing from here plays this album only. */
@Composable
fun OnlineAlbumScreen(albumId: String, name: String) {
    val model = rememberModel("onlineAlbum") { OnlineAlbumModel() }
    val player = PlayerManager
    LaunchedEffect(Unit) {
        if (model.page == null) try { model.page = SonalexApi.album(albumId) } catch (e: Exception) { model.error = e.message }
    }
    LaunchedEffect(model.page?.album?.id) {
        val album = model.page?.album ?: return@LaunchedEffect
        model.local = NameMatch.libraryAlbum(album.name, album.artist)
    }
    val page = model.page
    DetailPage(page?.album?.name ?: name) {
        item("header") {
            DetailHeader(art = { Artwork(page?.album?.image, Modifier.fillMaxSize(), cornerRadius = 10.dp, points = 270f) }) {
                Text(page?.album?.name ?: name, style = Type.title2.bold(), textAlign = TextAlign.Center)
                page?.album?.let { album ->
                    Text(album.artist ?: "", style = Type.title2, color = Accent, textAlign = TextAlign.Center,
                        modifier = Modifier.pressable { album.artistId?.let { AppRouter.open(Route.OnlineArtist(it, album.artist ?: "")) } })
                    val kind = if (album.type == "single") "SINGLE" else "ALBUM"
                    Text(listOfNotNull(kind, album.year?.toString()).joinToString(" · "), style = Type.caption.semibold(), color = Theme.colors.secondaryLabel)
                }
                PlayShuffleButtons({ page?.let { player.play(it.tracks.map { t -> t.item }, shuffle = false, source = it.album.name) } },
                    { page?.let { player.play(it.tracks.map { t -> t.item }, shuffle = true, source = it.album.name) } },
                    Modifier.padding(top = 16.dp), ready = page != null)
                Spacer(Modifier.height(6.dp))
                VersionSwitch(true, model.local?.let { Route.Album(it) })
            }
        }
        when {
            page != null -> {
                val items = page.tracks.map { it.item }
                val albumArtist = page.album.artist ?: ""
                itemsIndexed(items, key = { i, t -> "${t.id}-$i" }) { i, item ->
                    TrackRow(item, leading = Leading.NUMBER, showArtist = item.artistLine != albumArtist, showDownloaded = true, number = i + 1, dividerStart = 58.dp) {
                        player.play(items, startAt = i, source = page.album.name)
                    }
                }
                item("footer") {
                    Text("${Format.songCount(items.size)}, ${Format.totalDuration(items.sumOf { it.duration })}", style = Type.footnote,
                        color = Theme.colors.secondaryLabel, modifier = Modifier.padding(start = 20.dp, top = 16.dp, bottom = 20.dp))
                }
            }
            model.error != null -> item { EmptyState("Album Unavailable", Sym.wifiOff, model.error) }
            else -> item { LoadingView() }
        }
    }
}

// MARK: - Online playlist

/** A public Spotify playlist. Playing from here plays this playlist only. */
@Composable
fun OnlinePlaylistScreen(playlistId: String, name: String) {
    val model = rememberModel("onlinePlaylist") { OnlinePlaylistModel() }
    val player = PlayerManager
    LaunchedEffect(Unit) {
        if (model.page == null) try { model.page = SonalexApi.playlist(playlistId) } catch (e: Exception) { model.error = e.message }
    }
    val page = model.page
    DetailPage(page?.playlist?.name ?: name) {
        item("header") {
            DetailHeader(art = { Artwork(page?.playlist?.image, Modifier.fillMaxSize(), cornerRadius = 10.dp, placeholder = Sym.noteList, points = 270f) }) {
                Text(page?.playlist?.name ?: name, style = Type.title2.bold(), textAlign = TextAlign.Center)
                Text(listOfNotNull("Playlist", page?.playlist?.owner).filter { it.isNotEmpty() }.joinToString(" · "), style = Type.title3,
                    color = Theme.colors.secondaryLabel)
                PlayShuffleButtons({ page?.let { player.play(it.tracks.map { t -> t.item }, shuffle = false, source = it.playlist.name, sourceId = "onlinePlaylist:$playlistId") } },
                    { page?.let { player.play(it.tracks.map { t -> t.item }, shuffle = true, source = it.playlist.name, sourceId = "onlinePlaylist:$playlistId") } },
                    Modifier.padding(top = 16.dp), ready = page != null)
            }
        }
        when {
            page != null -> {
                val items = page.tracks.map { it.item }
                itemsIndexed(items, key = { i, t -> "${t.id}-$i" }) { i, item ->
                    TrackRow(item, showDownloaded = true, dividerStart = 80.dp) { player.play(items, startAt = i, source = page.playlist.name, sourceId = "onlinePlaylist:$playlistId") }
                }
                item("footer") {
                    Text("${Format.songCount(items.size)}, ${Format.totalDuration(items.sumOf { it.duration })}", style = Type.footnote,
                        color = Theme.colors.secondaryLabel, modifier = Modifier.padding(start = 20.dp, top = 16.dp, bottom = 20.dp))
                }
            }
            model.error != null -> item { EmptyState("Playlist Unavailable", Sym.wifiOff, model.error) }
            else -> item { LoadingView() }
        }
    }
}

class OnlineAlbumModel {
    var page by mutableStateOf<OnlineAlbumPage?>(null)
    var error by mutableStateOf<String?>(null)
    var local by mutableStateOf<Item?>(null)
}

class OnlinePlaylistModel {
    var page by mutableStateOf<OnlinePlaylistPage?>(null)
    var error by mutableStateOf<String?>(null)
}
