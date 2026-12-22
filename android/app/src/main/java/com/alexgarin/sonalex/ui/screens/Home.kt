package com.alexgarin.sonalex.ui.screens

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.alexgarin.sonalex.core.PlaylistStore
import com.alexgarin.sonalex.core.DailyPicks
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.LibrarySync
import com.alexgarin.sonalex.core.MixStore
import com.alexgarin.sonalex.core.NameId
import com.alexgarin.sonalex.core.OnlineArtist
import com.alexgarin.sonalex.core.ServerFeatures
import com.alexgarin.sonalex.core.SonalexApi
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.ToastCenter
import com.alexgarin.sonalex.player.MomentFavorite
import com.alexgarin.sonalex.player.PlayerManager
import com.alexgarin.sonalex.player.RecentSources
import com.alexgarin.sonalex.ui.Accent
import com.alexgarin.sonalex.ui.AppRouter
import com.alexgarin.sonalex.ui.ArtistCircle
import com.alexgarin.sonalex.ui.Artwork
import com.alexgarin.sonalex.ui.ArtworkPalette
import com.alexgarin.sonalex.ui.EmptyState
import com.alexgarin.sonalex.ui.EqualizerBars
import com.alexgarin.sonalex.ui.HorizontalShelf
import com.alexgarin.sonalex.ui.ItemArtwork
import com.alexgarin.sonalex.ui.ItemCard
import com.alexgarin.sonalex.ui.LoadingView
import com.alexgarin.sonalex.ui.MomentBadge
import com.alexgarin.sonalex.ui.MomentGradient
import com.alexgarin.sonalex.ui.RootPage
import com.alexgarin.sonalex.ui.Route
import com.alexgarin.sonalex.ui.SectionHeader
import com.alexgarin.sonalex.ui.Shelf
import com.alexgarin.sonalex.ui.SongGridShelf
import com.alexgarin.sonalex.ui.Spinner
import com.alexgarin.sonalex.ui.Theme
import com.alexgarin.sonalex.ui.Type
import com.alexgarin.sonalex.ui.bold
import com.alexgarin.sonalex.ui.heavy
import com.alexgarin.sonalex.ui.pressable
import com.alexgarin.sonalex.ui.rememberModel
import com.alexgarin.sonalex.ui.showMenu
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch

class HomeModel(private val scope: CoroutineScope) {
    var recentAlbums by mutableStateOf<List<Item>>(emptyList())
    var mostPlayed by mutableStateOf<List<Item>>(emptyList())
    var playlists by mutableStateOf<List<Item>>(emptyList())
    var latest by mutableStateOf<List<Item>>(emptyList())
    var rediscover by mutableStateOf<List<Item>>(emptyList())
    var topArtists by mutableStateOf<List<Item>>(emptyList())
    var favoriteSample by mutableStateOf<List<Item>>(emptyList())
    /** Artist of the day / to discover (from the server; null until it answers, or without the catalog). */
    var daily by mutableStateOf<DailyPicks?>(null)
    var loaded by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    suspend fun load() {
        // In parallel, never holding Home back.
        if (ServerFeatures.online) scope.launch { runCatching { SonalexApi.daily() }.getOrNull()?.let { daily = it } } else daily = null
        val api = JellyfinClient
        try {
            coroutineScope {
                val played = async { api.items(mapOf("IncludeItemTypes" to "Audio", "SortBy" to "DatePlayed", "SortOrder" to "Descending", "Filters" to "IsPlayed", "Limit" to "200")) }
                val most = async { api.items(mapOf("IncludeItemTypes" to "Audio", "SortBy" to "PlayCount,SortName", "SortOrder" to "Descending", "Filters" to "IsPlayed", "Limit" to "24")) }
                val lists = async { api.items(mapOf("IncludeItemTypes" to "Playlist", "SortBy" to "DateCreated", "SortOrder" to "Descending", "Limit" to "20")) }
                val newest = async { api.items(mapOf("IncludeItemTypes" to "MusicAlbum", "SortBy" to "DateCreated,SortName", "SortOrder" to "Descending", "Limit" to "20")) }
                val random = async { api.items(mapOf("IncludeItemTypes" to "MusicAlbum", "SortBy" to "Random", "Limit" to "20")) }
                val favs = async { api.items(mapOf("IncludeItemTypes" to "Audio", "Filters" to "IsFavorite", "SortBy" to "Random", "Limit" to "12")) }
                val p = played.await(); val m = most.await()
                val seen = HashSet<String>()
                recentAlbums = p.mapNotNull { it.albumStub?.takeIf { a -> seen.add(a.id) } }.take(16)
                val scores = LinkedHashMap<String, Pair<NameId, Int>>()
                for (song in p + m) for (ref in song.artistItems ?: emptyList()) {
                    val prev = scores[ref.id]
                    scores[ref.id] = (prev?.first ?: ref) to ((prev?.second ?: 0) + 1 + (song.userData?.playCount ?: 0))
                }
                topArtists = scores.values.sortedByDescending { it.second }.take(12).map { Item.artistStub(it.first) }
                mostPlayed = m
                playlists = lists.await()
                latest = newest.await()
                rediscover = random.await()
                favoriteSample = favs.await()
            }
            loaded = true
            error = null
            // Get every card's queue ready now, so a tap plays instantly.
            if (favoriteSample.isNotEmpty()) MixStore.prepare(MixStore.FAVORITES)
            MixStore.prepare(MixStore.DISCOVERY)
            topArtists.take(5).forEach { MixStore.prepare(MixStore.station(it.id)) }
        } catch (e: Exception) {
            if (!loaded) error = e.message
        }
    }
}

/** The public (Spotify) version of a library album: every track, downloaded or not. */
fun publicAlbumId(album: Item): String = "name:${album.title}|${album.firstAlbumArtist?.name ?: album.albumArtistLine}"

@Composable
fun HomeScreen() {
    val model = rememberModel { HomeModel(it) }
    LaunchedEffect(LibrarySync.version) { model.load() }
    RootPage("Home", trailing = { ProfileButton() }, onRefresh = { LibrarySync.refreshAll(); model.load() }) {
        val error = model.error
        when {
            error != null && !model.loaded -> item { ErrorState(error) { model.load() } }
            !model.loaded -> item { LoadingView(Modifier.padding(top = 80.dp)) }
            else -> {
                MomentFavorite.current?.let { moment -> item("moment") { MomentFavoriteCard(moment, MomentFavorite.weekCount) } }
                item("friends") { FriendsShelf() }
                if (model.playlists.isNotEmpty()) item("playlists") {
                    Section { Shelf("Your Playlists", Route.Playlists) { items(PlaylistStore.sortedByUse(model.playlists).also { PlaylistStore.version }, key = { it.id }) { ItemCard(it) } } }
                }
                model.daily?.takeIf { it.artist != null }?.let { picks -> item("daily") { Section { DailyArtistsSection(picks) } } }
                item("picks") { Section { TopPicks(model) } }
                if (model.recentAlbums.isNotEmpty()) item("recent") {
                    Section { Shelf("Recently Played") { items(model.recentAlbums, key = { it.id }) { ItemCard(it) } } }
                }
                if (model.mostPlayed.isNotEmpty()) item("most") { Section { SongGridShelf("Most Played", model.mostPlayed) } }
                if (model.topArtists.isNotEmpty()) item("artists") {
                    Section { Shelf("Your Artists") { items(model.topArtists, key = { it.id }) { ArtistCircle(it) } } }
                }
                if (model.latest.isNotEmpty()) item("latest") {
                    Section { Shelf("Recently Added", Route.Albums) { items(model.latest, key = { it.id }) { ItemCard(it) } } }
                }
                if (model.rediscover.size > 4) item("rediscover") {
                    Section { Shelf("Rediscover") { items(model.rediscover.drop(4), key = { it.id }) { ItemCard(it) } } }
                }
            }
        }
    }
}

/** 34 pt between Home's sections, like the iOS LazyVStack(spacing: 34). */
@Composable
private fun Section(content: @Composable () -> Unit) {
    Box(Modifier.padding(top = 12.dp, bottom = 22.dp)) { content() }
}

@Composable
fun ErrorState(message: String, retry: suspend () -> Unit) {
    val offline = com.alexgarin.sonalex.player.Connectivity.isOffline
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    EmptyState(if (offline) "No Connection" else "Couldn’t Load", if (offline) Sym.wifiOff else Sym.warning,
        if (offline) "Your downloaded songs are still available on this device." else message, Modifier.padding(top = 60.dp)) {
        if (offline && com.alexgarin.sonalex.player.OfflineStore.entries.isNotEmpty()) {
            com.alexgarin.sonalex.ui.AccentButton("Downloaded Songs", icon = Sym.download) { AppRouter.open(Route.Downloaded) }
            Spacer(Modifier.height(10.dp))
        }
        com.alexgarin.sonalex.ui.AccentButton("Try Again", filled = !offline) { scope.launch { retry() } }
    }
}

// MARK: - Top picks

@Composable
private fun TopPicks(model: HomeModel) {
    val player = PlayerManager
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        SectionHeader("Top Picks for You")
        HorizontalShelf {
            if (model.favoriteSample.isNotEmpty()) item("favMix") {
                TopPickCard("Personal Mix", "Favorites Mix", "Your favorite songs, shuffled", collage = model.favoriteSample, sourceId = MixStore.FAVORITES) {
                    runCatching { MixStore.tracks(MixStore.FAVORITES) }.onSuccess { player.play(it, shuffle = false, source = "Favorites Mix", sourceId = MixStore.FAVORITES) }
                        .onFailure { ToastCenter.error(it) }
                }
            }
            items(model.topArtists.take(5), key = { "station-${it.id}" }) { artist ->
                TopPickCard("Station", "Station ${artist.title}", "All of ${artist.title}, even what you don’t have", artwork = artist,
                    sourceId = "station:${artist.id}") { playStation(artist) }
            }
            item("discovery") {
                TopPickCard("Personal Mix", "Discovery Mix", "Random songs from your library", collage = model.rediscover.take(4), sourceId = MixStore.DISCOVERY) {
                    runCatching { MixStore.tracks(MixStore.DISCOVERY) }.onSuccess { player.play(it, shuffle = false, source = "Discovery Mix", sourceId = MixStore.DISCOVERY) }
                        .onFailure { ToastCenter.error(it) }
                }
            }
            items(model.rediscover.take(4), key = { "re-${it.id}" }) { album ->
                TopPickCard("Rediscover", album.title, album.albumArtistLine, artwork = album, sourceId = "album:${publicAlbumId(album)}") {
                    playPublicAlbum(album)
                }
            }
        }
    }
}

/** Discovery: the artist's public catalog (online songs stream), and their public page. */
private suspend fun playStation(artist: Item) {
    if (!ServerFeatures.online) {
        runCatching { MixStore.tracks(MixStore.station(artist.id)) }
            .onSuccess { PlayerManager.play(it, shuffle = false, source = "Station ${artist.title}", sourceId = "station:${artist.id}") }
            .onFailure { ToastCenter.error(it) }
        return
    }
    val id = "name:${artist.title}"
    AppRouter.open(Route.OnlineArtist(id, artist.title))
    try {
        val tracks = SonalexApi.artistTracks(id)
        if (tracks.isEmpty()) return
        PlayerManager.play(tracks.map { it.item }, shuffle = true, source = "Station ${artist.title}", sourceId = "station:${artist.id}")
    } catch (e: Exception) {
        ToastCenter.error(e)
    }
}

private suspend fun playPublicAlbum(album: Item) {
    if (!ServerFeatures.online) {
        AppRouter.open(Route.Album(album))
        return
    }
    val id = publicAlbumId(album)
    AppRouter.open(Route.OnlineAlbum(id, album.title))
    try {
        val page = SonalexApi.album(id)
        if (page.tracks.isEmpty()) return
        PlayerManager.play(page.tracks.map { it.item }, shuffle = false, source = album.title, sourceId = "album:$id")
    } catch (e: Exception) {
        ToastCenter.error(e)
    }
}

/**
 * Tall "Top Picks" card: artwork on top, a color band taken from the artwork below. Playable cards
 * (mixes, stations) play on a tap anywhere and show a visualizer while playing.
 */
@Composable
fun TopPickCard(
    caption: String, title: String, subtitle: String, artwork: Item? = null, collage: List<Item> = emptyList(),
    sourceId: String? = null, action: (suspend () -> Unit)? = null,
) {
    val player = PlayerManager
    val context = LocalContext.current
    var band by remember { mutableStateOf(Color(0.25f, 0.25f, 0.25f)) }
    var starting by remember { mutableStateOf(false) }
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    val active = sourceId != null && player.sourceId == sourceId && player.current != null
    val playing = active && player.isPlaying
    val bandColor by animateColorAsState(if (active) Accent else band, tween(400), label = "band")
    val width = 250.dp
    LaunchedEffect(artwork?.id ?: collage.firstOrNull()?.id) {
        band = ArtworkPalette.load(context, JellyfinClient.artUrl(artwork ?: collage.firstOrNull(), 100f)).average
    }
    Column(
        Modifier
            .width(width)
            .shadow(10.dp, RoundedCornerShape(14.dp), ambientColor = Color.Black.copy(alpha = 0.12f), spotColor = Color.Black.copy(alpha = 0.12f))
            .clip(RoundedCornerShape(14.dp))
            .then(if (active) Modifier.border(2.dp, Color.White.copy(alpha = 0.55f), RoundedCornerShape(14.dp)) else Modifier)
            .pressable(enabled = action != null) {
                if (active) { player.togglePlayPause(); return@pressable }
                if (starting || action == null) return@pressable
                starting = true
                scope.launch { try { action() } finally { starting = false } }
            },
    ) {
        Box(Modifier.size(width)) {
            if (collage.isNotEmpty()) {
                Column {
                    for (r in 0 until 2) Row {
                        for (c in 0 until 2) ItemArtwork(collage[(r * 2 + c) % collage.size], width.value / 2, Modifier.size(width / 2), cornerRadius = 0.dp)
                    }
                }
            } else {
                ItemArtwork(artwork, width.value, Modifier.fillMaxSize(), cornerRadius = 0.dp)
            }
            if (action != null) {
                Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = if (active) 0.45f else 0.05f),
                    Color.Black.copy(alpha = if (active) 0.55f else 0.3f)))), contentAlignment = Alignment.Center) {
                    Box(Modifier.size(76.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.22f)), contentAlignment = Alignment.Center) {
                        when {
                            starting -> Spinner(size = 30.dp, color = Color.White)
                            playing -> EqualizerBars(true, color = Color.White, width = 40.dp, height = 32.dp)
                            else -> Icon(Sym.play, "Play", tint = Color.White, modifier = Modifier.size(44.dp))
                        }
                    }
                }
            }
        }
        Column(Modifier.fillMaxWidth().background(bandColor).padding(14.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (active) {
                    EqualizerBars(playing, color = Color.White, width = 13.dp, height = 10.dp)
                    Spacer(Modifier.width(6.dp))
                }
                Text((if (active) (if (playing) "Now Playing" else "Paused") else caption).uppercase(), style = Type.caption2.bold(),
                    color = Color.White.copy(alpha = if (active) 0.95f else 0.7f))
            }
            Text(title, style = Type.headline, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(subtitle, style = Type.subheadline, color = Color.White.copy(alpha = 0.75f), maxLines = 2, minLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
}

// MARK: - Artist of the day / to discover

/**
 * Two big cards: today's artist (someone from your library, with their full public page) and an
 * artist of the same style you have nothing of. Picked by the server, the same all day.
 */
@Composable
private fun DailyArtistsSection(picks: DailyPicks) {
    val artist = picks.artist ?: return
    var starting by remember { mutableStateOf<String?>(null) }
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    fun play(a: OnlineArtist) {
        starting = a.id
        scope.launch {
            try {
                val tracks = SonalexApi.artistTracks(a.id)
                if (tracks.isNotEmpty()) PlayerManager.play(tracks.take(60).map { it.item }, shuffle = false, source = a.name)
            } catch (e: Exception) {
                ToastCenter.error(e)
            } finally {
                starting = null
            }
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        SectionHeader("For You Today")
        HorizontalShelf {
            item { DailyCard(artist, "ARTIST OF THE DAY", artist.genres?.firstOrNull()?.replaceFirstChar { it.uppercase() } ?: "In your library", starting == artist.id) { play(artist) } }
            picks.discover?.let { d ->
                item { DailyCard(d, "TO DISCOVER", picks.because?.let { "In the vein of $it" } ?: "New to you", starting == d.id) { play(d) } }
            }
        }
    }
}

@Composable
private fun DailyCard(artist: OnlineArtist, caption: String, subtitle: String, starting: Boolean, onPlay: () -> Unit) {
    Box(
        Modifier.size(300.dp)
            .shadow(10.dp, RoundedCornerShape(14.dp), ambientColor = Color.Black.copy(alpha = 0.18f), spotColor = Color.Black.copy(alpha = 0.18f))
            .clip(RoundedCornerShape(14.dp))
            .pressable(scale = 0.97f) { AppRouter.open(Route.OnlineArtist(artist.id, artist.name)) },
    ) {
        Artwork(artist.image, Modifier.fillMaxSize(), cornerRadius = 0.dp, placeholder = Sym.mic, artistName = artist.name, points = 340f, border = false)
        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0.5f to Color.Transparent, 1f to Color.Black.copy(alpha = 0.75f))))
        Row(Modifier.align(Alignment.BottomStart).fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.Bottom) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(caption, style = Type.caption.heavy(), color = Accent)
                Text(artist.name, style = Type.title.bold(), color = Color.White, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(subtitle, style = Type.subheadline, color = Color.White.copy(alpha = 0.8f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Spacer(Modifier.width(8.dp))
            Box(Modifier.size(46.dp).clip(CircleShape).background(Accent).pressable(scale = 0.9f, enabled = !starting, onClick = onPlay),
                contentAlignment = Alignment.Center) {
                if (starting) Spinner(size = 18.dp, color = Color.White) else Icon(Sym.play, "Play", tint = Color.White, modifier = Modifier.size(26.dp))
            }
        }
    }
}

// MARK: - Favourite of the moment

/** The song you've been picking the most lately, put forward at the top of Home. */
@Composable
private fun MomentFavoriteCard(track: Item, count: Int) {
    val player = PlayerManager
    val isCurrent = player.current?.id == track.id
    Row(
        Modifier
            .padding(horizontal = 20.dp, vertical = 8.dp)
            .fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .background(Brush.linearGradient(listOf(Color(0xFFFF9500).copy(alpha = 0.22f), Color(0xFFFF2D55).copy(alpha = 0.14f), Color.Transparent)))
            .border(1.dp, Color(0xFFFF9500).copy(alpha = 0.25f), RoundedCornerShape(18.dp))
            .pressable(scale = 0.98f, onLongClick = { showMenu(track) }) {
                if (isCurrent) player.togglePlayPause() else player.play(listOf(track), source = "Your Song of the Moment", autoplay = true)
            }
            .padding(14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        ItemArtwork(track, 110f, Modifier.size(110.dp).shadow(10.dp, RoundedCornerShape(10.dp)), cornerRadius = 10.dp)
        Spacer(Modifier.width(16.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                MomentBadge()
                Spacer(Modifier.width(4.dp))
                Text("YOUR SONG OF THE MOMENT", style = Type.caption.bold(), color = Color(0xFFFF6A3D), maxLines = 1)
            }
            Text(track.title, style = Type.title3.bold(), maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(track.artistLine, style = Type.subheadline, color = Theme.colors.secondaryLabel, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (count > 1) Text("Played $count times this week", style = Type.caption, color = Theme.colors.tertiaryLabel)
        }
        Spacer(Modifier.width(8.dp))
        Box(Modifier.size(40.dp).clip(CircleShape).background(MomentGradient), contentAlignment = Alignment.Center) {
            Icon(if (isCurrent && player.isPlaying) Sym.pause else Sym.play, null, tint = Color.White, modifier = Modifier.size(24.dp))
        }
    }
}
