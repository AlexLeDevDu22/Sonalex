package com.alexgarin.sonalex.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.LibrarySync
import com.alexgarin.sonalex.core.OnlineArtist
import com.alexgarin.sonalex.core.OnlineSearch
import com.alexgarin.sonalex.core.ServerFeatures
import com.alexgarin.sonalex.core.SonalexApi
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.folded
import com.alexgarin.sonalex.player.PlayerManager
import com.alexgarin.sonalex.ui.Accent
import com.alexgarin.sonalex.ui.AppRouter
import com.alexgarin.sonalex.ui.Artwork
import com.alexgarin.sonalex.ui.CollectionRow
import com.alexgarin.sonalex.ui.EmptyState
import com.alexgarin.sonalex.ui.GenreGrid
import com.alexgarin.sonalex.ui.Hairline
import com.alexgarin.sonalex.ui.HorizontalShelf
import com.alexgarin.sonalex.ui.ItemArtwork
import com.alexgarin.sonalex.ui.RootPage
import com.alexgarin.sonalex.ui.Route
import com.alexgarin.sonalex.ui.SearchField
import com.alexgarin.sonalex.ui.Segmented
import com.alexgarin.sonalex.ui.Spinner
import com.alexgarin.sonalex.ui.TextAction
import com.alexgarin.sonalex.ui.Theme
import com.alexgarin.sonalex.ui.TrackRow
import com.alexgarin.sonalex.ui.Type
import com.alexgarin.sonalex.ui.bold
import com.alexgarin.sonalex.ui.rowClickable
import com.alexgarin.sonalex.ui.semibold
import com.alexgarin.sonalex.ui.showMenu
import kotlinx.coroutines.delay

private const val RECENT_KEY = "search.recent"
private const val SOURCE_KEY = "search.source"

@Composable
fun SearchScreen() {
    var query by rememberSaveable { mutableStateOf("") }
    var nonce by remember { mutableIntStateOf(0) }
    var searching by remember { mutableStateOf(false) }
    var results by remember { mutableStateOf(JellyfinClient.SearchResults()) }
    var online by remember { mutableStateOf(OnlineSearch()) }
    var onlineError by remember { mutableStateOf<String?>(null) }
    var genres by remember { mutableStateOf<List<Item>>(emptyList()) }
    /** "online" = the server's online catalog (streamed if not downloaded), "library" = Jellyfin only. */
    var source by remember { mutableStateOf(App.prefs.getString(SOURCE_KEY, "online") ?: "online") }
    var recentRaw by remember { mutableStateOf(App.prefs.getString(RECENT_KEY, "") ?: "") }
    val recent = recentRaw.split("\n").filter { it.isNotEmpty() }
    val focus = LocalFocusManager.current
    val state = rememberLazyListState()
    val searchesOnline = source == "online" && ServerFeatures.online

    fun rememberTerm(term: String) {
        val t = term.trim()
        if (t.isEmpty()) return
        val list = listOf(t) + recent.filter { !it.equals(t, ignoreCase = true) }
        recentRaw = list.take(8).joinToString("\n")
        App.prefs.edit().putString(RECENT_KEY, recentRaw).apply()
    }

    LaunchedEffect(LibrarySync.version) { runCatching { JellyfinClient.genres() }.getOrNull()?.let { genres = it } }
    LaunchedEffect(query, source, nonce) {
        val term = query.trim()
        if (term.isEmpty()) { results = JellyfinClient.SearchResults(); return@LaunchedEffect }
        // A new search: the previous results go at once and the loader shows until the new ones
        // arrive, so it's clear the server is working (the online catalog can take a few seconds).
        searching = true
        onlineError = null
        online = OnlineSearch()
        results = JellyfinClient.SearchResults()
        delay(280)
        if (searchesOnline) {
            try {
                val r = SonalexApi.search(term)
                onlineError = null
                online = r
                // Results stayed on screen a moment: get the first online songs ready on the server.
                delay(1200)
                SonalexApi.prepare(r.tracks.filter { it.jellyfin == null }.take(2).map { it.key })
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                onlineError = e.message
            } finally {
                searching = false
            }
            return@LaunchedEffect
        }
        try {
            results = JellyfinClient.search(term)
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            // A flaky link drops the odd request: one quiet retry before leaving the old results.
            delay(400)
            runCatching { JellyfinClient.search(term) }.getOrNull()?.let { results = it }
        } finally {
            searching = false
        }
    }

    RootPage("Search", state, trailing = { ProfileButton() }) {
        item("field") {
            Column(Modifier.padding(horizontal = 16.dp, vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SearchField(query, { query = it }, "Artists, albums, songs…", onSubmit = { rememberTerm(query); nonce++; focus.clearFocus() })
                // Without the online catalog on the server, the library is the only place to search.
                if (ServerFeatures.online && query.isNotBlank()) {
                    Segmented(listOf("Online", "Library"), if (source == "online") 0 else 1, Modifier.fillMaxWidth()) {
                        source = if (it == 0) "online" else "library"
                        App.prefs.edit().putString(SOURCE_KEY, source).apply()
                    }
                }
            }
        }
        when {
            query.isBlank() -> browse(recent, genres, onPick = { query = it }, onClear = {
                recentRaw = ""
                App.prefs.edit().putString(RECENT_KEY, "").apply()
            })
            searchesOnline -> onlineResults(query, online, searching, onlineError) { rememberTerm(query) }
            else -> libraryResults(query, results, searching) { rememberTerm(query) }
        }
    }
}

// MARK: - Browse (empty query)

private fun LazyListScope.browse(recent: List<String>, genres: List<Item>, onPick: (String) -> Unit, onClear: () -> Unit) {
    if (recent.isNotEmpty()) {
        item("recentHeader") {
            Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 12.dp, top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Recent Searches", style = Type.title3.bold(), modifier = Modifier.weight(1f))
                TextAction("Clear", onClick = onClear)
            }
        }
        items(recent, key = { "recent-$it" }) { term ->
            Column(Modifier.fillMaxWidth().rowClickable { onPick(term) }.padding(horizontal = 20.dp)) {
                Row(Modifier.padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Sym.history, null, tint = Theme.colors.secondaryLabel, modifier = Modifier.size(20.dp))
                    Spacer(Modifier.width(10.dp))
                    Text(term, style = Type.body, color = Accent)
                }
                Hairline()
            }
        }
    }
    if (genres.isNotEmpty()) {
        item("genresHeader") { Text("Browse Categories", style = Type.title2.bold(), modifier = Modifier.padding(start = 20.dp, top = 24.dp, bottom = 12.dp)) }
        item("genres") { GenreGrid(genres, Modifier.padding(horizontal = 20.dp)) }
    }
}

private fun LazyListScope.sectionTitle(text: String) {
    item("title-$text") { Text(text, style = Type.title3.bold(), modifier = Modifier.padding(start = 20.dp, top = 18.dp, bottom = 6.dp)) }
}

// MARK: - Library results

private fun LazyListScope.libraryResults(query: String, results: JellyfinClient.SearchResults, searching: Boolean, remember: () -> Unit) {
    if (results.isEmpty) {
        item("empty") {
            if (searching) Box(Modifier.fillMaxWidth().padding(vertical = 40.dp), contentAlignment = Alignment.Center) { Spinner() }
            else EmptyState("No Results for “$query”", Sym.search, "Check the spelling or try a new search.")
        }
        return
    }
    if (results.artists.isNotEmpty()) {
        sectionTitle("Artists")
        items(results.artists.take(5), key = { "ar-${it.id}" }) { artist ->
            Column(Modifier.fillMaxWidth().rowClickable(onLongClick = { showMenu(artist) }) {
                remember()
                AppRouter.open(Route.Artist(artist))
            }) {
                Row(Modifier.padding(horizontal = 20.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    ItemArtwork(artist, 52f, Modifier.size(52.dp), circle = true)
                    Spacer(Modifier.width(14.dp))
                    Column {
                        Text(artist.title, style = Type.body, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text("Artist", style = Type.subheadline, color = Theme.colors.secondaryLabel)
                    }
                }
                Hairline(start = 86.dp)
            }
        }
    }
    if (results.songs.isNotEmpty()) {
        sectionTitle("Songs")
        val songs = results.songs.take(8)
        itemsIndexed(songs, key = { _, s -> "s-${s.id}" }) { i, song ->
            TrackRow(song, dividerStart = 80.dp) {
                remember()
                PlayerManager.play(songs, startAt = i, source = "Search")
            }
        }
    }
    if (results.albums.isNotEmpty()) {
        sectionTitle("Albums")
        items(results.albums.take(6), key = { "al-${it.id}" }) { album ->
            CollectionRow(album, album.collectionSubtitle) { remember(); AppRouter.open(Route.Album(album)) }
        }
    }
    if (results.playlists.isNotEmpty()) {
        sectionTitle("Playlists")
        items(results.playlists.take(5), key = { "pl-${it.id}" }) { pl ->
            CollectionRow(pl, pl.collectionSubtitle) { remember(); AppRouter.open(Route.Playlist(pl)) }
        }
    }
}

// MARK: - Online results (catalog, downloaded songs marked)

private fun LazyListScope.onlineResults(query: String, online: OnlineSearch, searching: Boolean, error: String?, remember: () -> Unit) {
    if (online.isEmpty) {
        item("empty") {
            when {
                searching -> Box(Modifier.fillMaxWidth().padding(vertical = 40.dp), contentAlignment = Alignment.Center) { Spinner() }
                error != null -> EmptyState("Online Search Unavailable", Sym.wifiOff, error)
                else -> EmptyState("No Results for “$query”", Sym.search, "Check the spelling or try a new search.")
            }
        }
        return
    }
    topArtist(online.artists, query)?.let { top ->
        sectionTitle("Top Result")
        item("top") {
            Row(Modifier.fillMaxWidth().rowClickable { remember(); AppRouter.open(Route.OnlineArtist(top.id, top.name)) }
                .padding(horizontal = 20.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Artwork(top.image, Modifier.size(72.dp), circle = true, artistName = top.name, points = 72f)
                Spacer(Modifier.width(14.dp))
                Column(Modifier.weight(1f)) {
                    Text(top.name, style = Type.title3.semibold(), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text("Artist", style = Type.subheadline, color = Theme.colors.secondaryLabel)
                }
                Icon(Sym.chevronRight, null, tint = Theme.colors.tertiaryLabel)
            }
        }
    }
    if (online.tracks.isNotEmpty()) {
        sectionTitle("Songs")
        items(online.tracks.take(12), key = { "t-${it.key}" }) { track ->
            val item = track.item
            TrackRow(item, showDownloaded = true, dividerStart = 80.dp) {
                remember()
                // A song picked from search: it plays, then recommendations follow, endlessly.
                PlayerManager.play(listOf(item), source = "Search", autoplay = true)
            }
        }
    }
    if (online.artists.isNotEmpty()) {
        sectionTitle("Artists")
        item("artists") { HorizontalShelf(spacing = 16.dp) { items(online.artists.take(12), key = { it.id }) { OnlineArtistCircle(it) } } }
    }
    online.playlists?.takeIf { it.isNotEmpty() }?.let { playlists ->
        sectionTitle("Playlists")
        item("playlists") { HorizontalShelf { items(playlists.take(16), key = { it.id }) { OnlinePlaylistCard(it) } } }
    }
    if (online.albums.isNotEmpty()) {
        sectionTitle("Albums")
        item("albums") { HorizontalShelf { items(online.albums.take(16), key = { it.id }) { OnlineAlbumCard(it) } } }
    }
}

/** The first artist, when the query is basically their name. */
private fun topArtist(artists: List<OnlineArtist>, query: String): OnlineArtist? {
    val a = artists.firstOrNull() ?: return null
    val q = query.folded().trim()
    val n = a.name.folded()
    return if (n.startsWith(q) || q.startsWith(n)) a else null
}

