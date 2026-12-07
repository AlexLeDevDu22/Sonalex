package com.alexgarin.sonalex.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.Format
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.ItemsResult
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.LibrarySync
import com.alexgarin.sonalex.core.PlaylistSharing
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.ToastCenter
import com.alexgarin.sonalex.core.displayTitle
import com.alexgarin.sonalex.core.folded
import com.alexgarin.sonalex.player.OfflineStore
import com.alexgarin.sonalex.player.PlayerManager
import com.alexgarin.sonalex.player.RecentSources
import com.alexgarin.sonalex.ui.Accent
import com.alexgarin.sonalex.ui.AlbumGridRow
import com.alexgarin.sonalex.ui.AppRouter
import com.alexgarin.sonalex.ui.BarButton
import com.alexgarin.sonalex.ui.CollectionRow
import com.alexgarin.sonalex.ui.ConfirmDialog
import com.alexgarin.sonalex.ui.EmptyState
import com.alexgarin.sonalex.ui.GenreGrid
import com.alexgarin.sonalex.ui.Hairline
import com.alexgarin.sonalex.ui.ItemArtwork
import com.alexgarin.sonalex.ui.ItemCard
import com.alexgarin.sonalex.ui.LoadingView
import com.alexgarin.sonalex.ui.PlayShuffleButtons
import com.alexgarin.sonalex.ui.RootPage
import com.alexgarin.sonalex.ui.Route
import com.alexgarin.sonalex.ui.SearchField
import com.alexgarin.sonalex.ui.SectionHeader
import com.alexgarin.sonalex.ui.Shelf
import com.alexgarin.sonalex.ui.SongGridShelf
import com.alexgarin.sonalex.ui.Spinner
import com.alexgarin.sonalex.ui.TextInputDialog
import com.alexgarin.sonalex.ui.Theme
import com.alexgarin.sonalex.ui.TrackRow
import com.alexgarin.sonalex.ui.Type
import com.alexgarin.sonalex.ui.ArtistCircle
import com.alexgarin.sonalex.ui.gridColumns
import com.alexgarin.sonalex.ui.pressable
import com.alexgarin.sonalex.ui.rememberModel
import com.alexgarin.sonalex.ui.rowClickable
import com.alexgarin.sonalex.ui.semibold
import com.alexgarin.sonalex.ui.showMenu
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch

// MARK: - Paging

/** Loads a long `/Items` list page by page as the user scrolls. */
class PagedItems(var query: Map<String, String>, private val cacheable: Boolean = true) {
    var items by mutableStateOf<List<Item>>(emptyList()); private set
    var total by mutableStateOf<Int?>(null); private set
    var loadedOnce by mutableStateOf(false); private set
    private var loading = false
    /** Server-side filter (`searchTerm`); empty = no filter. */
    var search = ""
    private val pageSize = 100
    private var generation = 0

    val hasMore: Boolean get() = total?.let { items.size < it } ?: !loadedOnce

    private val fullQuery: Map<String, String>
        get() = if (search.isEmpty()) query else query + ("searchTerm" to search)

    /** Reloads the first page (keeps showing the old items until it arrives). */
    suspend fun reload() {
        val gen = ++generation
        loading = true
        try {
            val page = runCatching {
                JellyfinClient.page(fullQuery + mapOf("StartIndex" to "0", "Limit" to "$pageSize"), cacheable)
            }.getOrNull() ?: return
            if (gen != generation) return
            items = page.items
            total = page.totalRecordCount ?: page.items.size
            loadedOnce = true
        } finally {
            if (gen == generation) loading = false
        }
    }

    /** Fetches the next page when the list nears its end. */
    fun loadMore(scope: CoroutineScope, lastVisible: Int) {
        if (!hasMore || loading || !loadedOnce || lastVisible < items.size - 20) return
        val gen = generation
        loading = true
        scope.launch {
            try {
                val page: ItemsResult = runCatching {
                    JellyfinClient.page(fullQuery + mapOf("StartIndex" to "${items.size}", "Limit" to "$pageSize"), cacheable)
                }.getOrNull() ?: return@launch
                if (gen != generation) return@launch
                val known = items.map { it.id }.toHashSet()
                items = items + page.items.filter { it.id !in known }
                page.totalRecordCount?.let { total = it }
                if (page.items.isEmpty()) total = items.size
            } finally {
                if (gen == generation) loading = false
            }
        }
    }

    /** The whole list (for Play / Shuffle), served from cache after the first time. */
    suspend fun all(): List<Item> {
        val t = total
        if (t != null && items.size >= t) return items
        return JellyfinClient.items(fullQuery, cacheable)
    }
}

/** Calls `onNear` with the last visible index whenever the list scrolls. */
@Composable
fun LoadMoreEffect(state: LazyListState, onNear: (Int) -> Unit) {
    LaunchedEffect(state) {
        snapshotFlow { state.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0 }.distinctUntilChanged().collect(onNear)
    }
}

// MARK: - Library tab

@Composable
fun LibraryScreen() {
    var recent by remember { mutableStateOf<List<Item>>(emptyList()) }
    LaunchedEffect(LibrarySync.version) {
        runCatching {
            JellyfinClient.items(mapOf("IncludeItemTypes" to "MusicAlbum", "SortBy" to "DateCreated,SortName", "SortOrder" to "Descending", "Limit" to "20"))
        }.getOrNull()?.let { recent = it }
    }
    val entries = listOf(
        Triple("Playlists", Sym.noteList, Route.Playlists), Triple("Artists", Sym.mic, Route.Artists),
        Triple("Albums", Sym.album, Route.Albums), Triple("Songs", Sym.note, Route.Songs),
        Triple("Favorites", Sym.star, Route.Favorites), Triple("Downloaded", Sym.download, Route.Downloaded),
        Triple("Genres", Sym.genres, Route.Genres),
    )
    val columns = gridColumns()
    RootPage("Library", trailing = { ProfileButton() }, onRefresh = { LibrarySync.refreshAll() }) {
        items(entries, key = { it.first }) { (title, icon, route) ->
            Column(Modifier.fillMaxWidth().rowClickable { AppRouter.open(route) }.padding(horizontal = 20.dp)) {
                Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(icon, null, tint = Accent, modifier = Modifier.width(30.dp).size(24.dp))
                    Spacer(Modifier.width(14.dp))
                    Text(title, style = Type.title3, modifier = Modifier.weight(1f))
                    Icon(Sym.chevronRight, null, tint = Theme.colors.tertiaryLabel, modifier = Modifier.size(22.dp))
                }
                Hairline(start = 44.dp)
            }
        }
        if (recent.isNotEmpty()) {
            item("recentTitle") {
                Text("Recently Added", style = Type.title2.semibold(), modifier = Modifier.padding(start = 20.dp, top = 28.dp, bottom = 12.dp))
            }
            items(recent.chunked(columns), key = { row -> "r-" + row.first().id }) { row ->
                Box(Modifier.padding(bottom = 20.dp)) { AlbumGridRow(row, columns) }
            }
        }
    }
}

// MARK: - Playlists

@Composable
fun PlaylistsScreen() {
    var playlists by remember { mutableStateOf<List<Item>?>(null) }
    var showNew by remember { mutableStateOf(false) }
    var toDelete by remember { mutableStateOf<Item?>(null) }
    val scope = rememberCoroutineScope()
    suspend fun load() {
        playlists = runCatching {
            JellyfinClient.items(mapOf("IncludeItemTypes" to "Playlist", "SortBy" to "DateCreated,SortName", "SortOrder" to "Descending"), cacheable = false)
        }.getOrNull() ?: playlists ?: emptyList()
    }
    LaunchedEffect(LibrarySync.version) { load() }
    RootPage("Playlists", back = true, onRefresh = { LibrarySync.refreshAll(); load() }) {
        item("new") {
            Row(Modifier.fillMaxWidth().rowClickable { showNew = true }.padding(horizontal = 20.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(56.dp).clip(RoundedCornerShape(6.dp)).background(Theme.colors.fill), contentAlignment = Alignment.Center) {
                    Icon(Sym.plus, null, tint = Accent, modifier = Modifier.size(28.dp))
                }
                Spacer(Modifier.width(14.dp))
                Text("New Playlist…", style = Type.body, color = Accent)
            }
        }
        val list = playlists
        if (list == null) item { LoadingView() }
        else {
            // Yours first (most recently played on top), then the ones friends shared with you.
            val sorted = RecentSources.sorted(list)
            val organized = sorted.filter { PlaylistSharing.isMine(it.id) } + sorted.filter { !PlaylistSharing.isMine(it.id) }
            items(organized, key = { it.id }) { pl ->
                val shared = PlaylistSharing.sharedBy(pl.id)
                val subtitle = shared?.let { s -> s.ownerName?.let { "Shared by $it" } ?: "Shared with you" } ?: pl.childCount?.let(Format::songCount)
                CollectionRow(pl, subtitle) { AppRouter.open(Route.Playlist(pl)) }
            }
        }
    }
    if (showNew) {
        TextInputDialog("New Playlist", placeholder = "Title", confirm = "Create", onDismiss = { showNew = false }) { raw ->
            val name = raw.trim()
            if (name.isEmpty()) return@TextInputDialog
            scope.launch {
                try {
                    JellyfinClient.createPlaylist(name, emptyList())
                    ToastCenter.show("Playlist Created", Sym.noteList)
                    load()
                } catch (e: Exception) {
                    ToastCenter.error(e)
                }
            }
        }
    }
    toDelete?.let { pl ->
        ConfirmDialog("Delete “${pl.displayTitle}”?", "Delete Playlist", onDismiss = { toDelete = null }) {
            scope.launch {
                try {
                    JellyfinClient.deleteItem(pl.id)
                    playlists = playlists?.filter { it.id != pl.id }
                } catch (e: Exception) {
                    ToastCenter.error(e)
                }
            }
        }
    }
}

// MARK: - Artists

@Composable
fun ArtistsScreen() {
    var artists by remember { mutableStateOf<List<Item>?>(null) }
    var filter by rememberSaveable { mutableStateOf("") }
    LaunchedEffect(LibrarySync.version) { runCatching { JellyfinClient.albumArtists() }.getOrNull()?.let { artists = it } ?: run { if (artists == null) artists = emptyList() } }
    val sections = remember(artists, filter) {
        val list = (artists ?: emptyList()).let { a -> if (filter.isEmpty()) a else a.filter { it.title.contains(filter, ignoreCase = true) } }
        list.groupBy { item ->
            val first = item.title.folded().take(1).uppercase()
            if (first.firstOrNull()?.isLetter() == true) first else "#"
        }.toSortedMap(compareBy<String> { it == "#" }.thenBy { it })
    }
    RootPage("Artists", back = true, onRefresh = { LibrarySync.refreshAll() }) {
        item("search") { SearchField(filter, { filter = it }, "Search artists", Modifier.padding(horizontal = 16.dp, vertical = 6.dp)) }
        if (artists == null) item { LoadingView() }
        sections.forEach { (letter, list) ->
            item("h-$letter") {
                Text(letter, style = Type.subheadline.semibold(), color = Theme.colors.secondaryLabel,
                    modifier = Modifier.fillMaxWidth().background(Theme.colors.secondaryBackground).padding(horizontal = 20.dp, vertical = 4.dp))
            }
            items(list, key = { it.id }) { artist ->
                Column(Modifier.fillMaxWidth().rowClickable(onLongClick = { showMenu(artist) }) { AppRouter.open(Route.Artist(artist)) }) {
                    Row(Modifier.padding(horizontal = 20.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        ItemArtwork(artist, 48f, Modifier.size(48.dp), circle = true)
                        Spacer(Modifier.width(14.dp))
                        Text(artist.title, style = Type.body, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Hairline(start = 82.dp)
                }
            }
        }
    }
}

// MARK: - Albums

private enum class AlbumSort(val label: String, val query: Map<String, String>) {
    TITLE("Title", mapOf("SortBy" to "SortName", "SortOrder" to "Ascending")),
    ARTIST("Artist", mapOf("SortBy" to "AlbumArtist,SortName", "SortOrder" to "Ascending")),
    RECENT("Recently Added", mapOf("SortBy" to "DateCreated,SortName", "SortOrder" to "Descending")),
    YEAR("Year", mapOf("SortBy" to "ProductionYear,PremiereDate,SortName", "SortOrder" to "Descending")),
}

@Composable
fun AlbumsScreen() {
    var sort by remember { mutableStateOf(AlbumSort.entries.firstOrNull { it.name == App.prefs.getString("albums.sort", null) } ?: AlbumSort.RECENT) }
    var filter by rememberSaveable { mutableStateOf("") }
    var sortMenu by remember { mutableStateOf(false) }
    val pager = rememberModel { PagedItems(mapOf("IncludeItemTypes" to "MusicAlbum")) }
    val scope = rememberCoroutineScope()
    val state = rememberLazyListState()
    val columns = gridColumns()
    LaunchedEffect(LibrarySync.version, sort, filter) {
        if (pager.search != filter) delay(300)
        pager.query = mapOf("IncludeItemTypes" to "MusicAlbum") + sort.query
        pager.search = filter
        pager.reload()
    }
    LoadMoreEffect(state) { last -> pager.loadMore(scope, (last - 2) * columns) }
    RootPage("Albums", state, back = true, onRefresh = { LibrarySync.refreshAll(); pager.reload() }, trailing = {
        Box {
            BarButton(Sym.sort, "Sort") { sortMenu = true }
            DropdownMenu(sortMenu, { sortMenu = false }) {
                AlbumSort.entries.forEach { s ->
                    DropdownMenuItem(text = { Text(s.label) }, onClick = {
                        sort = s
                        App.prefs.edit().putString("albums.sort", s.name).apply()
                        sortMenu = false
                    }, trailingIcon = { if (s == sort) Icon(Sym.check, null, tint = Accent) })
                }
            }
        }
    }) {
        item("search") { SearchField(filter, { filter = it }, "Search albums", Modifier.padding(horizontal = 16.dp, vertical = 6.dp)) }
        if (!pager.loadedOnce) item { LoadingView() }
        items(pager.items.chunked(columns), key = { row -> "a-" + row.first().id }) { row ->
            Box(Modifier.padding(top = 12.dp, bottom = 8.dp)) { AlbumGridRow(row, columns) }
        }
        if (pager.hasMore && pager.loadedOnce) item { Box(Modifier.fillMaxWidth().padding(20.dp), contentAlignment = Alignment.Center) { Spinner() } }
    }
}

// MARK: - Songs & favorites

@Composable
fun SongsScreen() = SongListScreen("Songs", mapOf("IncludeItemTypes" to "Audio", "SortBy" to "DateCreated,SortName", "SortOrder" to "Descending"))

@Composable
fun FavoritesScreen() = SongListScreen("Favorites",
    mapOf("IncludeItemTypes" to "Audio", "Filters" to "IsFavorite", "SortBy" to "DateCreated,SortName", "SortOrder" to "Descending"),
    cacheable = false, emptyMessage = "Tap ☆ on a song to add it to your favorites.")

@Composable
fun SongListScreen(title: String, query: Map<String, String>, cacheable: Boolean = true, emptyMessage: String = "No songs.") {
    val pager = rememberModel(title) { PagedItems(query, cacheable) }
    var filter by rememberSaveable { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    val state = rememberLazyListState()
    val player = PlayerManager
    LaunchedEffect(LibrarySync.version, filter) {
        if (pager.search != filter) delay(300)
        pager.search = filter
        pager.reload()
    }
    LoadMoreEffect(state) { pager.loadMore(scope, it) }
    fun playAll(shuffle: Boolean) = scope.launch {
        try { player.play(pager.all(), shuffle = shuffle, source = title) } catch (e: Exception) { ToastCenter.error(e) }
    }
    RootPage(title, state, back = true, onRefresh = { LibrarySync.refreshAll(); pager.reload() }) {
        item("search") { SearchField(filter, { filter = it }, "Search", Modifier.padding(horizontal = 16.dp, vertical = 6.dp)) }
        if (pager.items.isNotEmpty()) item("buttons") {
            Column(Modifier.padding(horizontal = 20.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                PlayShuffleButtons(onPlay = { playAll(false) }, onShuffle = { playAll(true) })
                pager.total?.let { Text(Format.songCount(it), style = Type.footnote, color = Theme.colors.secondaryLabel) }
            }
        }
        when {
            !pager.loadedOnce -> item { LoadingView() }
            pager.items.isEmpty() -> item {
                if (filter.isEmpty()) EmptyState(title, Sym.note, emptyMessage) else EmptyState("No Results for “$filter”", Sym.search, "Check the spelling or try a new search.")
            }
        }
        itemsIndexed(pager.items, key = { _, s -> s.id }) { _, song ->
            TrackRow(song, dividerStart = 80.dp) {
                // Plays the whole list starting at `song`, not just the pages loaded so far.
                scope.launch {
                    val all = runCatching { pager.all() }.getOrDefault(pager.items)
                    player.play(all, startAt = all.indexOfFirst { it.id == song.id }.coerceAtLeast(0), source = title)
                }
            }
        }
        if (pager.hasMore && pager.loadedOnce) item { Box(Modifier.fillMaxWidth().padding(20.dp), contentAlignment = Alignment.Center) { Spinner() } }
    }
}

// MARK: - Downloaded

/** Songs kept on this device, newest first. Works offline: the list comes from the device's own index. */
@Composable
fun DownloadedScreen() {
    var filter by rememberSaveable { mutableStateOf("") }
    var settings by remember { mutableStateOf(false) }
    val store = OfflineStore
    val player = PlayerManager
    LaunchedEffect(Unit) { store.fillMissingItems() }
    val songs = store.songs.let { all ->
        if (filter.isEmpty()) all else all.filter { it.title.contains(filter, true) || it.artistLine.contains(filter, true) }
    }
    RootPage("Downloaded", back = true, trailing = { BarButton(Sym.settings, "Download Settings") { settings = true } }) {
        item("search") { SearchField(filter, { filter = it }, "Search", Modifier.padding(horizontal = 16.dp, vertical = 6.dp)) }
        if (songs.isNotEmpty()) item("buttons") {
            Column(Modifier.padding(horizontal = 20.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                PlayShuffleButtons(onPlay = { player.play(songs, shuffle = false, source = "Downloaded", sourceId = "downloaded") },
                    onShuffle = { player.play(songs, shuffle = true, source = "Downloaded", sourceId = "downloaded") })
                Text("${Format.songCount(songs.size)} · ${Format.bytes(store.usedBytes)}", style = Type.footnote, color = Theme.colors.secondaryLabel)
            }
        }
        itemsIndexed(songs, key = { _, s -> s.id }) { i, song ->
            TrackRow(song, dividerStart = 80.dp) { player.play(songs, startAt = i, source = "Downloaded", sourceId = "downloaded") }
        }
        if (store.downloading.isNotEmpty()) item("progress") {
            Row(Modifier.padding(20.dp), verticalAlignment = Alignment.CenterVertically) {
                Spinner(size = 14.dp)
                Spacer(Modifier.width(8.dp))
                Text("Downloading ${store.downloading.size}…", style = Type.footnote, color = Theme.colors.secondaryLabel)
            }
        }
        if (songs.isEmpty() && store.downloading.isEmpty()) item {
            if (filter.isEmpty()) EmptyState("Downloaded", Sym.download,
                "Download a song, an album or a playlist from its “…” menu. Your most played favorites show up here on their own.")
            else EmptyState("No Results for “$filter”", Sym.search)
        }
    }
    if (settings) DownloadsSettingsSheet { settings = false }
}

// MARK: - Genres

@Composable
fun GenresScreen() {
    var genres by remember { mutableStateOf<List<Item>?>(null) }
    LaunchedEffect(LibrarySync.version) { genres = runCatching { JellyfinClient.genres() }.getOrNull() ?: genres ?: emptyList() }
    RootPage("Genres", back = true, onRefresh = { LibrarySync.refreshAll() }) {
        val g = genres
        if (g == null) item { LoadingView() } else item { GenreGrid(g, Modifier.padding(20.dp)) }
    }
}

@Composable
fun GenreScreen(genre: Item) {
    var albums by remember { mutableStateOf<List<Item>?>(null) }
    val scope = rememberCoroutineScope()
    val columns = gridColumns()
    LaunchedEffect(LibrarySync.version) {
        albums = runCatching {
            JellyfinClient.items(mapOf("IncludeItemTypes" to "MusicAlbum", "GenreIds" to genre.id, "SortBy" to "SortName"))
        }.getOrNull() ?: albums ?: emptyList()
    }
    fun play(shuffle: Boolean) = scope.launch {
        try {
            val songs = JellyfinClient.items(mapOf("IncludeItemTypes" to "Audio", "GenreIds" to genre.id, "SortBy" to "Album,ParentIndexNumber,IndexNumber"))
            PlayerManager.play(songs, shuffle = shuffle, source = genre.title, sourceId = genre.playbackSourceId)
        } catch (e: Exception) {
            ToastCenter.error(e)
        }
    }
    RootPage(genre.title, back = true) {
        item("buttons") { PlayShuffleButtons({ play(false) }, { play(true) }, Modifier.padding(20.dp)) }
        val a = albums
        if (a == null) item { LoadingView() }
        else items(a.chunked(columns), key = { row -> "g-" + row.first().id }) { row ->
            Box(Modifier.padding(bottom = 20.dp)) { AlbumGridRow(row, columns) }
        }
    }
}

// MARK: - New tab

class NewModel {
    var hero by mutableStateOf<List<Item>>(emptyList())
    var albums by mutableStateOf<List<Item>>(emptyList())
    var songs by mutableStateOf<List<Item>>(emptyList())
    var artists by mutableStateOf<List<Item>>(emptyList())
    var genres by mutableStateOf<List<Item>>(emptyList())
    var loaded by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    suspend fun load() {
        val api = JellyfinClient
        try {
            coroutineScope {
                val a = async { api.items(mapOf("IncludeItemTypes" to "MusicAlbum", "SortBy" to "DateCreated,SortName", "SortOrder" to "Descending", "Limit" to "30")) }
                val s = async { api.items(mapOf("IncludeItemTypes" to "Audio", "SortBy" to "DateCreated,SortName", "SortOrder" to "Descending", "Limit" to "24")) }
                val ar = async { api.albumArtists(mapOf("SortBy" to "Random", "Limit" to "14")) }
                val g = async { api.genres() }
                val albumsResult = a.await()
                hero = albumsResult.take(6)
                albums = albumsResult.drop(6)
                songs = s.await()
                artists = ar.await()
                genres = g.await()
            }
            loaded = true
            error = null
        } catch (e: Exception) {
            if (!loaded) error = e.message
        }
    }
}


@Composable
fun NewScreen() {
    val model = rememberModel("new") { NewModel() }
    LaunchedEffect(LibrarySync.version) { model.load() }
    RootPage("New", trailing = { ProfileButton() }, onRefresh = { LibrarySync.refreshAll(); model.load() }) {
        val error = model.error
        when {
            error != null && !model.loaded -> item { ErrorState(error) { model.load() } }
            !model.loaded -> item { LoadingView(Modifier.padding(top = 80.dp)) }
            else -> {
                item("hero") { Box(Modifier.padding(top = 8.dp, bottom = 22.dp)) { HeroCarousel(model.hero) } }
                if (model.songs.isNotEmpty()) item("songs") { Box(Modifier.padding(vertical = 12.dp)) { SongGridShelf("New Songs", model.songs, Route.Songs) } }
                if (model.albums.isNotEmpty()) item("albums") {
                    Box(Modifier.padding(vertical = 12.dp)) { Shelf("Recent Albums", Route.Albums) { items(model.albums, key = { it.id }) { ItemCard(it) } } }
                }
                if (model.artists.isNotEmpty()) item("artists") {
                    Box(Modifier.padding(vertical = 12.dp)) { Shelf("Artists to Discover", Route.Artists) { items(model.artists, key = { it.id }) { ArtistCircle(it) } } }
                }
                if (model.genres.isNotEmpty()) item("genres") {
                    Column(Modifier.padding(vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        SectionHeader("Browse by Genre", Route.Genres)
                        GenreGrid(model.genres.take(8), Modifier.padding(horizontal = 20.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun HeroCarousel(albums: List<Item>) {
    val width = androidx.compose.ui.platform.LocalConfiguration.current.screenWidthDp.dp - 40.dp
    com.alexgarin.sonalex.ui.HorizontalShelf(spacing = 12.dp) {
        items(albums, key = { it.id }) { album ->
            Column(Modifier.width(width).pressable(scale = 0.98f, onLongClick = { showMenu(album) }) { AppRouter.open(Route.Album(album)) },
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Column {
                    Text("RECENTLY ADDED", style = Type.caption2.semibold(), color = Theme.colors.secondaryLabel)
                    Text(album.title, style = Type.title3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(album.albumArtistLine, style = Type.title3, color = Theme.colors.secondaryLabel, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                Box(Modifier.fillMaxWidth().aspectRatio(16f / 10f).clip(RoundedCornerShape(12.dp)), contentAlignment = Alignment.Center) {
                    // Blurred cover behind (Android 12+), its average color otherwise.
                    ItemArtwork(album, 120f, Modifier.fillMaxWidth().aspectRatio(1f)
                        .then(if (android.os.Build.VERSION.SDK_INT >= 31) Modifier.blur(28.dp) else Modifier), cornerRadius = 0.dp)
                    Box(Modifier.matchParentSize().background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.15f), Color.Black.copy(alpha = 0.25f)))))
                    ItemArtwork(album, 200f, Modifier.padding(vertical = 22.dp).aspectRatio(1f), cornerRadius = 8.dp)
                }
            }
        }
    }
}
