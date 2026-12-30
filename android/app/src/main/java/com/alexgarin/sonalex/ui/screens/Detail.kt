package com.alexgarin.sonalex.ui.screens

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Rect
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.alexgarin.sonalex.core.Community
import com.alexgarin.sonalex.core.FavoritesStore
import com.alexgarin.sonalex.core.Format
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.matches
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.LibrarySync
import com.alexgarin.sonalex.core.PlaylistNames
import com.alexgarin.sonalex.core.PlaylistSharing
import com.alexgarin.sonalex.core.ServerFeatures
import com.alexgarin.sonalex.core.SocialUser
import com.alexgarin.sonalex.core.SonalexApi
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.ToastCenter
import com.alexgarin.sonalex.core.displayTitle
import com.alexgarin.sonalex.player.Connectivity
import com.alexgarin.sonalex.player.OfflineStore
import com.alexgarin.sonalex.player.PlayerManager
import com.alexgarin.sonalex.ui.Accent
import com.alexgarin.sonalex.ui.AppRouter
import com.alexgarin.sonalex.ui.ArtistCircle
import com.alexgarin.sonalex.ui.ArtistHero
import com.alexgarin.sonalex.ui.BarButton
import com.alexgarin.sonalex.ui.ConfirmDialog
import com.alexgarin.sonalex.ui.DetailHeader
import com.alexgarin.sonalex.ui.DetailPage
import com.alexgarin.sonalex.ui.EmptyState
import com.alexgarin.sonalex.ui.Hairline
import com.alexgarin.sonalex.ui.ItemArtwork
import com.alexgarin.sonalex.ui.ItemCard
import com.alexgarin.sonalex.ui.Leading
import com.alexgarin.sonalex.ui.LoadingView
import com.alexgarin.sonalex.ui.MenuAction
import com.alexgarin.sonalex.ui.MenuRequest
import com.alexgarin.sonalex.ui.PlayShuffleButtons
import com.alexgarin.sonalex.ui.PlaylistContext
import com.alexgarin.sonalex.ui.Route
import com.alexgarin.sonalex.ui.SearchField
import com.alexgarin.sonalex.ui.SectionHeader
import com.alexgarin.sonalex.ui.Sheet
import com.alexgarin.sonalex.ui.Shelf
import com.alexgarin.sonalex.ui.SongGridShelf
import com.alexgarin.sonalex.ui.Spinner
import com.alexgarin.sonalex.ui.TextAction
import com.alexgarin.sonalex.ui.TextInputDialog
import com.alexgarin.sonalex.ui.Theme
import com.alexgarin.sonalex.ui.TrackRow
import com.alexgarin.sonalex.ui.Type
import com.alexgarin.sonalex.ui.VersionSwitch
import com.alexgarin.sonalex.ui.bold
import com.alexgarin.sonalex.ui.pressable
import com.alexgarin.sonalex.ui.rememberModel
import com.alexgarin.sonalex.ui.rowClickable
import com.alexgarin.sonalex.ui.semibold
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream

// MARK: - Album

class AlbumModel(val album: Item) {
    var info by mutableStateOf<Item?>(null)
    var tracks by mutableStateOf<List<Item>>(emptyList())
    var more by mutableStateOf<List<Item>>(emptyList())
    var loading by mutableStateOf(true)
    var onlineAlbumId by mutableStateOf<String?>(null)
    val current: Item get() = info ?: album

    suspend fun load() {
        val api = JellyfinClient
        coroutineScope {
            val i = async { runCatching { api.item(album.id) }.getOrNull() }
            val t = async { runCatching { api.albumTracks(album.id) }.getOrNull() }
            info = i.await() ?: info
            tracks = t.await() ?: tracks
        }
        loading = false
        current.firstAlbumArtist?.id?.let { artistId ->
            val albums = runCatching {
                api.items(mapOf("IncludeItemTypes" to "MusicAlbum", "AlbumArtistIds" to artistId, "SortBy" to "ProductionYear,SortName", "SortOrder" to "Descending"))
            }.getOrDefault(emptyList())
            more = albums.filter { it.id != album.id }
        }
        if (ServerFeatures.online && onlineAlbumId == null) {
            onlineAlbumId = runCatching { SonalexApi.resolveAlbum(current.title, current.albumArtistLine) }.getOrNull()
        }
    }
}

@Composable
fun AlbumScreen(album: Item) {
    val model = rememberModel("album") { AlbumModel(album) }
    val player = PlayerManager
    LaunchedEffect(LibrarySync.version) { model.load() }
    val current = model.current
    val discs = model.tracks.groupBy { it.parentIndexNumber ?: 1 }.toSortedMap()
    DetailPage(current.title, onRefresh = { LibrarySync.refreshAll(); model.load() }, trailing = {
        val fav = FavoritesStore.isFavorite(current)
        BarButton(if (fav) Sym.starFill else Sym.star, "Favorite") { FavoritesStore.toggle(current) }
        BarButton(Sym.more, "More") { AppRouter.menu = MenuRequest(current) }
    }) {
        item("header") {
            DetailHeader(art = { ItemArtwork(current, 270f, Modifier.fillMaxSize(), cornerRadius = 10.dp) }) {
                Text(current.title, style = Type.title2.bold(), textAlign = TextAlign.Center)
                Text(current.albumArtistLine, style = Type.title2, color = Accent, textAlign = TextAlign.Center,
                    modifier = Modifier.pressable { current.firstAlbumArtist?.let { AppRouter.open(Route.Artist(Item.artistStub(it))) } })
                val meta = listOfNotNull(current.genres?.firstOrNull()?.uppercase(), current.year?.toString())
                if (meta.isNotEmpty()) Text(meta.joinToString(" · "), style = Type.caption.semibold(), color = Theme.colors.secondaryLabel)
                PlayShuffleButtons(
                    onPlay = { player.play(model.tracks, shuffle = false, source = current.title, sourceId = album.playbackSourceId) },
                    onShuffle = { player.play(model.tracks, shuffle = true, source = current.title, sourceId = album.playbackSourceId) },
                    Modifier.padding(top = 16.dp), ready = model.tracks.isNotEmpty(), enabled = model.loading || model.tracks.isNotEmpty(),
                )
                Spacer(Modifier.height(6.dp))
                VersionSwitch(false, model.onlineAlbumId?.let { Route.OnlineAlbum(it, current.title) })
            }
        }
        if (model.loading && model.tracks.isEmpty()) item { LoadingView() }
        discs.forEach { (disc, discTracks) ->
            if (discs.size > 1) item("disc-$disc") {
                Text("Disc $disc", style = Type.headline, color = Theme.colors.secondaryLabel, modifier = Modifier.padding(start = 20.dp, top = 14.dp, bottom = 4.dp))
            }
            itemsIndexed(discTracks, key = { _, t -> t.id }) { position, track ->
                TrackRow(track, leading = Leading.NUMBER, showArtist = track.artistLine != current.albumArtistLine, number = position + 1,
                    dividerStart = 58.dp) {
                    val i = model.tracks.indexOf(track).coerceAtLeast(0)
                    player.play(model.tracks, startAt = i, source = current.title, sourceId = album.playbackSourceId)
                }
            }
        }
        if (model.tracks.isNotEmpty()) item("footer") {
            val total = model.tracks.sumOf { it.duration }
            Column(Modifier.padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 8.dp)) {
                Format.releaseDate(current)?.let { Text(it, style = Type.footnote, color = Theme.colors.secondaryLabel) }
                Text("${Format.songCount(model.tracks.size)}, ${Format.totalDuration(total)}", style = Type.footnote, color = Theme.colors.secondaryLabel)
            }
        }
        if (model.more.isNotEmpty()) item("more") {
            Box(Modifier.fillMaxWidth().background(Theme.colors.secondaryBackground).padding(vertical = 20.dp)) {
                Shelf("More by ${current.albumArtistLine}") {
                    items(model.more, key = { it.id }) { ItemCard(it, width = 150.dp, subtitle = it.year?.toString() ?: "") }
                }
            }
        }
    }
}

// MARK: - Artist

class ArtistModel(val artist: Item) {
    var info by mutableStateOf<Item?>(null)
    var top by mutableStateOf<List<Item>>(emptyList())
    var albums by mutableStateOf<List<Item>>(emptyList())
    var appearsOn by mutableStateOf<List<Item>>(emptyList())
    var similar by mutableStateOf<List<Item>>(emptyList())
    var listeners by mutableStateOf<String?>(null)
    var loading by mutableStateOf(true)
    val current: Item get() = info ?: artist

    suspend fun load() {
        val api = JellyfinClient
        val id = artist.id
        coroutineScope {
            val i = async { runCatching { api.item(id) }.getOrNull() }
            val t = async { runCatching { api.items(mapOf("ArtistIds" to id, "IncludeItemTypes" to "Audio", "SortBy" to "PlayCount,SortName", "SortOrder" to "Descending", "Limit" to "20")) }.getOrNull() }
            val a = async { runCatching { api.items(mapOf("AlbumArtistIds" to id, "IncludeItemTypes" to "MusicAlbum", "SortBy" to "ProductionYear,PremiereDate,SortName", "SortOrder" to "Descending")) }.getOrNull() }
            val c = async { runCatching { api.items(mapOf("ContributingArtistIds" to id, "IncludeItemTypes" to "MusicAlbum", "SortBy" to "SortName")) }.getOrNull() }
            val s = async { runCatching { api.similar(id) }.getOrNull() }
            info = i.await() ?: info
            top = t.await() ?: emptyList()
            albums = a.await() ?: emptyList()
            val own = albums.map { it.id }.toSet()
            appearsOn = (c.await() ?: emptyList()).filter { it.id !in own }
            similar = (s.await() ?: emptyList()).filter { it.isArtist }
        }
        loading = false
    }
}

@Composable
fun ArtistScreen(artist: Item) {
    val model = rememberModel("artist") { ArtistModel(artist) }
    val scope = rememberCoroutineScope()
    val state = rememberLazyListState()
    val density = androidx.compose.ui.platform.LocalDensity.current
    LaunchedEffect(LibrarySync.version) { model.load() }
    val current = model.current
    LaunchedEffect(current.title, ServerFeatures.online) {
        if (ServerFeatures.online && current.title.isNotEmpty() && model.listeners == null)
            model.listeners = runCatching { SonalexApi.monthlyListeners("name:${current.title}") }.getOrNull()
    }
    fun playAll(shuffle: Boolean) = scope.launch {
        try {
            val songs = JellyfinClient.artistTracks(artist.id)
            PlayerManager.play(songs, shuffle = shuffle, source = current.title, sourceId = artist.playbackSourceId)
        } catch (e: Exception) {
            ToastCenter.error(e)
        }
    }
    DetailPage(current.title, state, titleAfterPx = with(density) { 300.dp.roundToPx() }, transparentBar = true, trailing = {
        val fav = FavoritesStore.isFavorite(current)
        BarButton(if (fav) Sym.starFill else Sym.star, "Favorite") { FavoritesStore.toggle(current) }
        BarButton(Sym.more, "More") { AppRouter.menu = MenuRequest(current) }
    }) {
        item("hero") {
            Column(verticalArrangement = Arrangement.spacedBy(20.dp)) {
                ArtistHero(current.title, 400.dp, model.listeners) { ItemArtwork(current, 420f, Modifier.fillMaxSize(), cornerRadius = 0.dp) }
                if (ServerFeatures.online) VersionSwitch(false, Route.OnlineArtist("name:${current.title}", current.title))
                PlayShuffleButtons({ playAll(false) }, { playAll(true) }, Modifier.padding(horizontal = 20.dp))
            }
        }
        if (model.loading) item { LoadingView() }
        if (model.top.isNotEmpty()) item("top") { Box(Modifier.padding(top = 32.dp)) { SongGridShelf("Top Songs", model.top, source = current.title) } }
        if (model.albums.isNotEmpty()) item("albums") {
            Box(Modifier.padding(top = 32.dp)) { Shelf("Albums") { items(model.albums, key = { it.id }) { ItemCard(it, subtitle = it.year?.toString() ?: "") } } }
        }
        if (model.appearsOn.isNotEmpty()) item("appears") {
            Box(Modifier.padding(top = 32.dp)) { Shelf("Appears On") { items(model.appearsOn, key = { it.id }) { ItemCard(it, width = 150.dp) } } }
        }
        if (model.similar.isNotEmpty()) item("similar") {
            Box(Modifier.padding(top = 32.dp)) { Shelf("Similar Artists") { items(model.similar, key = { it.id }) { ArtistCircle(it, 120.dp) } } }
        }
        current.overview?.takeIf { it.isNotBlank() }?.let { overview ->
            item("about") {
                Column(Modifier.padding(top = 32.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    SectionHeader("About ${current.title}")
                    Text(overview, style = Type.body, color = Theme.colors.secondaryLabel, maxLines = 8, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(horizontal = 20.dp))
                }
            }
        }
    }
}

// MARK: - Playlist

class PlaylistModel(val playlist: Item) {
    var tracks by mutableStateOf<List<Item>>(emptyList())
    var loading by mutableStateOf(true)

    suspend fun load() {
        // At once from the last answer (works offline), then fresh from the server.
        if (tracks.isEmpty()) JellyfinClient.cachedPlaylistTracks(playlist.id)?.let { tracks = it.reversed(); loading = false }
        runCatching { JellyfinClient.playlistTracks(playlist.id) }.getOrNull()?.let {
            // Newest additions on top (Jellyfin returns playlist items oldest-first).
            tracks = it.reversed()
        }
        loading = false
    }
}

@Composable
fun PlaylistScreen(playlist: Item) {
    val model = rememberModel("playlist") { PlaylistModel(playlist) }
    val player = PlayerManager
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var search by rememberSaveable { mutableStateOf("") }
    var addingSongs by remember { mutableStateOf(false) }
    var managingAccess by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    var coverVersion by remember { mutableStateOf(0) }
    LaunchedEffect(LibrarySync.version) { model.load() }

    val title = playlist.displayTitle
    val isMine = PlaylistSharing.isMine(playlist.id)
    val canEdit = PlaylistSharing.canEdit(playlist.id)
    val sharedBy = PlaylistSharing.sharedBy(playlist.id)
    // Offline, only the songs on this device are listed (the others can't play).
    val available = if (Connectivity.isOffline) model.tracks.filter { player.isPlayableOffline(it) } else model.tracks
    // Title, any artist, album; accents and case ignored, words in any order.
    val shown = if (search.isEmpty()) available else available.filter { it.matches(search) }

    val pickCover = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        uri ?: return@rememberLauncherForActivityResult
        scope.launch {
            val jpeg = withContext(Dispatchers.IO) {
                runCatching {
                    context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it) }?.let { squareJpeg(it, 640) }
                }.getOrNull()
            }
            if (jpeg == null) {
                ToastCenter.show("Couldn’t read that image", Sym.warning)
                return@launch
            }
            try {
                PlaylistSharing.setCover(playlist.id, jpeg)
                ToastCenter.show("Cover updated", Sym.photo)
                LibrarySync.refreshAll()
                coverVersion++
            } catch (e: Exception) {
                ToastCenter.error(e)
            }
        }
    }

    fun openMenu() {
        val extras = buildList {
            if (canEdit) {
                add(MenuAction("Add Songs", Sym.plus) { addingSongs = true })
                add(MenuAction("Change Cover…", Sym.photo) {
                    pickCover.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                })
            }
            add(MenuAction("Rename…", Sym.pencil) { renaming = true })
            if (isMine) add(MenuAction("Share…", Sym.people) { managingAccess = true })
        }
        val trailing = if (isMine) listOf(MenuAction("Delete Playlist", Sym.trash, destructive = true) { confirmDelete = true }) else emptyList()
        AppRouter.menu = MenuRequest(playlist, extras = extras, trailingExtras = trailing)
    }

    DetailPage(title, onRefresh = { LibrarySync.refreshAll(); model.load() }, trailing = {
        val offline = OfflineStore.isOffline(playlist)
        BarButton(if (offline) Sym.downloaded else Sym.download, if (offline) "Remove from This Device" else "Download to This Device") {
            OfflineStore.setOffline(playlist, !offline)
        }
        BarButton(Sym.more, "More") { openMenu() }
    }) {
        item("header") {
            DetailHeader(art = {
                androidx.compose.runtime.key(coverVersion) { ItemArtwork(playlist, 270f, Modifier.fillMaxSize(), cornerRadius = 10.dp) }
            }) {
                Text(title, style = Type.title2.bold(), textAlign = TextAlign.Center)
                if (sharedBy != null) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(if (sharedBy.canEdit) Sym.pencil else Sym.eye, null, tint = Theme.colors.secondaryLabel, modifier = Modifier.size(15.dp))
                        Spacer(Modifier.width(5.dp))
                        Text(sharedBy.ownerName?.let { "Shared by $it" } ?: "Shared with you", style = Type.subheadline, color = Theme.colors.secondaryLabel)
                    }
                } else {
                    Text("Playlist", style = Type.title3, color = Theme.colors.secondaryLabel)
                }
                PlayShuffleButtons(
                    onPlay = { player.play(available, shuffle = false, source = title, sourceId = playlist.playbackSourceId) },
                    onShuffle = { player.play(available, shuffle = true, source = title, sourceId = playlist.playbackSourceId) },
                    Modifier.padding(top = 16.dp), ready = available.isNotEmpty(), enabled = model.loading || available.isNotEmpty(),
                )
            }
        }
        if (model.tracks.size > 8) item("search") {
            SearchField(search, { search = it }, "Find in playlist", Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
        }
        if (canEdit) item("add") {
            Row(Modifier.fillMaxWidth().rowClickable { addingSongs = true }.padding(horizontal = 20.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(48.dp).clip(RoundedCornerShape(5.dp)).background(Theme.colors.fill), contentAlignment = Alignment.Center) {
                    Icon(Sym.plus, null, tint = Accent, modifier = Modifier.size(26.dp))
                }
                Spacer(Modifier.width(12.dp))
                Text("Add Songs", style = Type.body, color = Accent)
            }
        }
        when {
            model.loading && model.tracks.isEmpty() -> item { LoadingView() }
            Connectivity.isOffline && available.isEmpty() && model.tracks.isNotEmpty() -> item {
                Text("No connection, and none of these songs is on this device.", style = Type.subheadline,
                    color = Theme.colors.secondaryLabel, textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth().padding(vertical = 30.dp))
            }
            model.tracks.isEmpty() -> item {
                Text("This playlist is empty.", style = Type.subheadline, color = Theme.colors.secondaryLabel, textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth().padding(vertical = 30.dp))
            }
        }
        itemsIndexed(shown, key = { i, t -> "${t.playlistItemId ?: t.id}-$i" }) { i, track ->
            TrackRow(track, playlist = track.playlistItemId?.let { PlaylistContext(playlist.id, it) },
                onRemoved = { scope.launch { model.load() } }, dividerStart = 80.dp) {
                player.play(shown, startAt = i, source = title, sourceId = playlist.playbackSourceId)
            }
        }
        if (shown.isEmpty() && search.isNotEmpty()) item {
            Text("No songs match “$search”.", style = Type.subheadline, color = Theme.colors.secondaryLabel, textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth().padding(vertical = 24.dp))
        }
        if (available.isNotEmpty()) item("footer") {
            Text((if (available.size < model.tracks.size) "Offline · " else "") +
                "${Format.songCount(available.size)}, ${Format.totalDuration(available.sumOf { it.duration })}",
                style = Type.footnote, color = Theme.colors.secondaryLabel, modifier = Modifier.padding(start = 20.dp, top = 16.dp, bottom = 20.dp))
        }
    }

    if (addingSongs) AddSongsSheet(playlist, model.tracks.map { it.id }.toSet(), onAdded = { scope.launch { model.load() } }) { addingSongs = false }
    if (managingAccess) ManageAccessSheet(playlist) { managingAccess = false }
    if (renaming) {
        TextInputDialog("Rename Playlist", initial = title, placeholder = "Name",
            message = "Your own name for this playlist. Its real name on the server (and on Spotify/Deezer) stays the same.",
            onDismiss = { renaming = false }) { name -> scope.launch { PlaylistNames.rename(playlist.id, name) } }
    }
    if (confirmDelete) {
        ConfirmDialog("Delete “$title”?", "Delete Playlist", onDismiss = { confirmDelete = false }) {
            scope.launch {
                try {
                    JellyfinClient.deleteItem(playlist.id)
                    AppRouter.pop()
                } catch (e: Exception) {
                    ToastCenter.error(e)
                }
            }
        }
    }
}

/** Centre-crop to a square and scale to `side`×`side`, as JPEG — matching the auto covers. */
fun squareJpeg(source: Bitmap, side: Int): ByteArray {
    val s = minOf(source.width, source.height)
    val src = Rect((source.width - s) / 2, (source.height - s) / 2, (source.width - s) / 2 + s, (source.height - s) / 2 + s)
    val out = Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888)
    Canvas(out).drawBitmap(source, src, Rect(0, 0, side, side), android.graphics.Paint(android.graphics.Paint.FILTER_BITMAP_FLAG))
    return ByteArrayOutputStream().use { stream ->
        out.compress(Bitmap.CompressFormat.JPEG, 90, stream)
        stream.toByteArray()
    }
}

// MARK: - Manage access (owner only)

/**
 * Share a playlist with other people on the server, each view-only or allowed to edit. The owner
 * stays the owner; a person it's shared with sees it in their own Sonalex library. (It is not
 * pushed back to their real Spotify/Deezer account — those APIs no longer grant write access.)
 */
@Composable
private fun ManageAccessSheet(playlist: Item, onDismiss: () -> Unit) {
    val members = remember { mutableStateMapOf<String, Boolean>() }
    var loading by remember { mutableStateOf(true) }
    val busy = remember { mutableStateMapOf<String, Boolean>() }
    val scope = rememberCoroutineScope()
    val haptics = LocalHapticFeedback.current
    LaunchedEffect(Unit) {
        Community.refreshUsers()
        PlaylistSharing.members(playlist.id).forEach { members[it.id] = it.canEdit }
        loading = false
    }
    fun apply(user: SocialUser, level: Int) {  // 0 none, 1 view, 2 edit
        val currentLevel = members[user.id]?.let { if (it) 2 else 1 } ?: 0
        if (currentLevel == level) return
        busy[user.id] = true
        scope.launch {
            try {
                if (level == 0) {
                    PlaylistSharing.removeShare(playlist.id, user.id)
                    members.remove(user.id)
                } else {
                    PlaylistSharing.setShare(playlist.id, user.id, canEdit = level == 2)
                    members[user.id] = level == 2
                }
                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
            } catch (e: Exception) {
                ToastCenter.error(e)
            } finally {
                busy.remove(user.id)
            }
        }
    }
    Sheet(onDismiss = onDismiss, title = "Share “${playlist.displayTitle}”", trailing = { TextAction("Done", bold = true, onClick = onDismiss) }) {
        Column(Modifier.fillMaxWidth().heightIn(min = 200.dp).padding(bottom = 16.dp)) {
            if (loading) LoadingView()
            else if (Community.friends.isEmpty()) {
                Text("No one else has joined this server yet.", style = Type.body, color = Theme.colors.secondaryLabel, modifier = Modifier.padding(20.dp))
            }
            Community.friends.forEach { user ->
                var open by remember { mutableStateOf(false) }
                Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    com.alexgarin.sonalex.ui.Avatar(user.name, 36.dp)
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        Text(user.name, style = Type.body)
                        members[user.id]?.let { Text(if (it) "Can edit" else "Can view", style = Type.caption, color = Theme.colors.secondaryLabel) }
                    }
                    if (busy[user.id] == true) Spinner()
                    else Box {
                        val label = members[user.id]?.let { if (it) "Can edit" else "Can view" } ?: "No access"
                        Row(Modifier.clip(RoundedCornerShape(8.dp)).background(Theme.colors.fill).pressable { open = true }.padding(horizontal = 10.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            Text(label, style = Type.subheadline, color = Accent)
                            Icon(Sym.chevronDown, null, tint = Accent, modifier = Modifier.size(18.dp))
                        }
                        DropdownMenu(open, { open = false }) {
                            listOf("No access", "Can view", "Can edit").forEachIndexed { i, text ->
                                DropdownMenuItem(text = { Text(text) }, onClick = { open = false; apply(user, i) })
                            }
                        }
                    }
                }
                Hairline(start = 68.dp)
            }
            Text("You stay the owner. People you share with see this playlist in their own library. Give edit access to let them add or remove songs.",
                style = Type.footnote, color = Theme.colors.secondaryLabel, modifier = Modifier.padding(horizontal = 20.dp, vertical = 12.dp))
        }
    }
}

// MARK: - Add songs

/** Pick library songs to add to a playlist: search, select as many as you like, add them all. */
@Composable
private fun AddSongsSheet(playlist: Item, alreadyIn: Set<String>, onAdded: () -> Unit, onDismiss: () -> Unit) {
    var songs by remember { mutableStateOf<List<Item>?>(null) }
    val selected = remember { mutableStateMapOf<String, Boolean>() }
    var query by remember { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(Unit) {
        songs = runCatching {
            JellyfinClient.items(mapOf("IncludeItemTypes" to "Audio", "SortBy" to "DateCreated,SortName", "SortOrder" to "Descending"))
        }.getOrDefault(emptyList())
    }
    val shown = songs?.let { all ->
        val q = query.trim()
        if (q.isEmpty()) all else all.filter { it.matches(q) }
    }
    val count = selected.size
    fun add() {
        saving = true
        // Keep the order of the list (newest first).
        val ids = (songs ?: emptyList()).map { it.id }.filter { it in selected }
        scope.launch {
            try {
                JellyfinClient.addToPlaylist(playlist.id, ids)
                ToastCenter.show("${Format.songCount(ids.size)} added", Sym.addedToPlaylist)
                onAdded()
                onDismiss()
            } catch (e: Exception) {
                ToastCenter.error(e)
            } finally {
                saving = false
            }
        }
    }
    Sheet(onDismiss = onDismiss, title = "Add to “${playlist.displayTitle}”", fullHeight = true,
        leading = { TextAction("Cancel", onClick = onDismiss) },
        trailing = { if (saving) Spinner(Modifier.padding(horizontal = 12.dp)) else TextAction(if (count == 0) "Add" else "Add ($count)", bold = true, enabled = count > 0) { add() } }) {
        SearchField(query, { query = it }, "Search your songs", Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
        if (shown == null) LoadingView()
        else if (shown.isEmpty()) EmptyState("No Results", Sym.search)
        else LazyColumn(Modifier.fillMaxWidth().weight(1f)) {
            items(shown, key = { it.id }) { song ->
                val inPlaylist = song.id in alreadyIn
                val isSelected = inPlaylist || selected[song.id] == true
                Row(
                    Modifier.fillMaxWidth().rowClickable(enabled = !inPlaylist) {
                        if (selected[song.id] == true) selected.remove(song.id) else selected[song.id] = true
                    }.padding(horizontal = 16.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(Modifier.size(24.dp).clip(CircleShape).background(if (isSelected) (if (inPlaylist) Theme.colors.gray2 else Accent) else Theme.colors.fill),
                        contentAlignment = Alignment.Center) {
                        if (isSelected) Icon(Sym.check, null, tint = androidx.compose.ui.graphics.Color.White, modifier = Modifier.size(16.dp))
                    }
                    Spacer(Modifier.width(12.dp))
                    ItemArtwork(song, 44f, Modifier.size(44.dp), cornerRadius = 5.dp)
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        Text(song.title, style = Type.body, maxLines = 1, overflow = TextOverflow.Ellipsis,
                            color = if (inPlaylist) Theme.colors.secondaryLabel else Theme.colors.label)
                        Text(if (inPlaylist) "Already in the playlist" else song.artistLine, style = Type.subheadline,
                            color = Theme.colors.secondaryLabel, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
        if (count > 0) {
            Text("${Format.songCount(count)} selected", style = Type.footnote.semibold(),
                modifier = Modifier.align(Alignment.CenterHorizontally).padding(8.dp).clip(CircleShape).background(Theme.colors.fill).padding(horizontal = 14.dp, vertical = 8.dp))
        }
    }
}
