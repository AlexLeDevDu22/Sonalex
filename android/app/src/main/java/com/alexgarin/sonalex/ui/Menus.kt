package com.alexgarin.sonalex.ui

import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.Icons
import androidx.compose.ui.draw.alpha
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.Format
import com.alexgarin.sonalex.core.FavoritesStore
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.ItemKind
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.ListenLater
import com.alexgarin.sonalex.core.MixStore
import com.alexgarin.sonalex.core.PlaylistStore
import com.alexgarin.sonalex.core.PlaylistSuggestions
import com.alexgarin.sonalex.core.ServerFeatures
import com.alexgarin.sonalex.core.SongCredits
import com.alexgarin.sonalex.core.SonalexApi
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.ToastCenter
import com.alexgarin.sonalex.core.albumRoute
import com.alexgarin.sonalex.core.artistRoute
import com.alexgarin.sonalex.core.backgroundWrite
import com.alexgarin.sonalex.core.displayTitle
import com.alexgarin.sonalex.core.openUrl
import com.alexgarin.sonalex.player.ListeningHistory
import com.alexgarin.sonalex.player.OfflineStore
import com.alexgarin.sonalex.player.PlayerManager
import com.alexgarin.sonalex.player.RecentSources
import kotlinx.coroutines.launch

private val Destructive = Color(0xFFFF3B30)

/** Runs `body` with every playable track behind the item (one request for albums/playlists). */
private fun withTracks(item: Item, body: (List<Item>) -> Unit) {
    if (item.isSong || item.isExternal) { body(listOf(item)); return }
    App.scope.launch {
        try {
            body(JellyfinClient.tracks(item))
        } catch (e: Exception) {
            ToastCenter.error(e)
        }
    }
}

/** The actions for an item — the same list as the iOS context menu (ItemMenu). */
fun menuSections(request: MenuRequest): List<List<MenuAction>> {
    val item = request.item
    val player = PlayerManager
    val sections = ArrayList<List<MenuAction>>()
    if (request.extras.isNotEmpty()) sections += request.extras

    if (!item.isSong && !item.isExternal) {
        sections += listOf(
            MenuAction("Play", Sym.play) { withTracks(item) { player.play(it, source = item.displayTitle, sourceId = item.playbackSourceId) } },
            MenuAction("Shuffle", Sym.shuffle) { withTracks(item) { player.play(it, shuffle = true, source = item.displayTitle, sourceId = item.playbackSourceId) } },
        )
    }
    sections += listOf(
        MenuAction("Play Next", Sym.playNext) { withTracks(item) { player.playNext(it); ToastCenter.show("Playing Next", Sym.playNext) } },
        MenuAction("Add to Queue", Sym.addToQueue) { withTracks(item) { player.addToQueue(it); ToastCenter.show("Added to Queue", Sym.addToQueue) } },
    )

    val library = ArrayList<MenuAction>()
    if (!item.isArtist) {
        library += MenuAction("Add to a Playlist…", Sym.addToPlaylist) { AppRouter.addToPlaylist = item }
        library += MenuAction("Listen Later", Sym.clock) { ListenLater.add(item) }
    }
    if (!item.isExternal && (item.isSong || item.isAlbum || item.isPlaylist)) {
        val here = if (item.isPlaylist) OfflineStore.isOffline(item) else item.isSong && OfflineStore.isDownloaded(item)
        library += MenuAction(if (here) "Remove from This Device" else "Download to This Device", if (here) Sym.removeCircle else Sym.download) {
            when {
                item.isPlaylist -> OfflineStore.setOffline(item, !here)
                here -> OfflineStore.remove(listOf(item))
                else -> withTracks(item) { OfflineStore.download(it) }
            }
        }
        if (item.isAlbum) library += MenuAction("Remove Album from This Device", Sym.removeCircle) { withTracks(item) { OfflineStore.remove(it) } }
    }
    if (!item.isPlaylist) {
        val fav = FavoritesStore.isFavorite(item)
        library += MenuAction(if (fav) "Remove from Favorites" else "Add to Favorites", if (fav) Sym.star else Sym.starFill) { FavoritesStore.toggle(item) }
    }
    if (item.isSong || item.isArtist || item.isAlbum) {
        library += MenuAction("Create Station", Sym.station) {
            App.scope.launch {
                try {
                    if (item.isSong && ServerFeatures.online) {
                        // Endless station: this song, then recommendations that keep coming.
                        val next = SonalexApi.radio(item, ListeningHistory.recent(150), 25)
                        player.play(listOf(item) + next, shuffle = false, source = "Station ${item.title}", autoplay = true)
                        return@launch
                    }
                    val mix = if (item.isArtist) MixStore.tracks(MixStore.station(item.id)) else JellyfinClient.instantMix(item.id)
                    player.play(mix, shuffle = false, source = "Station ${item.title}", sourceId = if (item.isArtist) "station:${item.id}" else null)
                } catch (e: Exception) {
                    ToastCenter.error(e)
                }
            }
        }
    }
    if (library.isNotEmpty()) sections += library

    val go = ArrayList<MenuAction>()
    if (item.isSong) item.albumRoute?.let { route -> go += MenuAction("Go to Album", Sym.album) { AppRouter.open(route) } }
    val artists = if (item.isSong) item.artistItems ?: emptyList() else item.albumArtists ?: emptyList()
    if (artists.size > 1) {
        artists.forEach { a -> go += MenuAction("Go to ${a.name ?: "Artist"}", Sym.mic) { AppRouter.open(artistRoute(a)) } }
    } else if (item.isSong || item.isAlbum) {
        (if (item.isSong) item.firstArtist else item.firstAlbumArtist)?.let { a ->
            go += MenuAction("Go to Artist", Sym.mic) { AppRouter.open(artistRoute(a)) }
        }
    }
    if (item.isSong && ServerFeatures.online) go += MenuAction("Credits", Sym.people) { AppRouter.credits = item }
    if (go.isNotEmpty()) sections += go

    request.playlist?.let { ctx ->
        sections += listOf(MenuAction("Remove from Playlist", Sym.removeCircle, destructive = true) {
            App.scope.launch {
                try {
                    JellyfinClient.removeFromPlaylist(ctx.playlistId, listOf(ctx.entryId))
                    request.onRemoved?.invoke()
                    ToastCenter.show("Removed from Playlist", Sym.removeCircle)
                } catch (e: Exception) {
                    ToastCenter.error(e)
                }
            }
        })
    }
    if (request.trailingExtras.isNotEmpty()) sections += request.trailingExtras
    return sections
}

/** The action sheet: item header, then grouped actions (iOS context menu, as a bottom sheet). */
@Composable
fun ItemMenuSheet(request: MenuRequest, onDismiss: () -> Unit) {
    val item = request.item
    val sections = menuSections(request)
    Sheet(onDismiss = onDismiss) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            ItemArtwork(item, 52f, Modifier.size(52.dp), cornerRadius = 6.dp, circle = item.isArtist)
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(item.displayTitle, style = Type.headline, maxLines = 2, overflow = TextOverflow.Ellipsis)
                val sub = if (item.isSong) item.artistLine else item.collectionSubtitle
                if (sub.isNotEmpty()) Text(sub, style = Type.subheadline, color = Theme.colors.secondaryLabel, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 6.dp)) {
            sections.forEach { section ->
                Column(Modifier.fillMaxWidth().padding(vertical = 5.dp).clip(RoundedCornerShape(12.dp)).background(Theme.colors.secondaryBackground)) {
                    section.forEachIndexed { i, action ->
                        Row(
                            Modifier.fillMaxWidth().rowClickable {
                                onDismiss()
                                action.action()
                            }.heightIn(min = 48.dp).padding(horizontal = 16.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(action.title, style = Type.body, color = if (action.destructive) Destructive else Theme.colors.label,
                                modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Icon(action.icon, null, tint = if (action.destructive) Destructive else Theme.colors.label, modifier = Modifier.size(22.dp))
                        }
                        if (i < section.lastIndex) Hairline(start = 16.dp)
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
        }
    }
}

// MARK: - Add to a playlist

/** Sheet listing playlists to add a song / album / playlist to. */
@Composable
fun AddToPlaylistSheet(item: Item, onDismiss: () -> Unit) {
    var showNew by remember { mutableStateOf(false) }
    // Playlists that already have this song: shown with a check, and not added to again.
    var already by remember { mutableStateOf<Set<String>>(emptySet()) }
    // At once from the cache (offline too), then refreshed; the latest used on any device first.
    LaunchedEffect(Unit) { PlaylistStore.refresh() }
    val playlists = if (PlaylistStore.loaded) PlaylistStore.sortedByUse(PlaylistStore.playlists).also { PlaylistStore.version } else null
    LaunchedEffect(Unit) {
        // A song from the library: where is it already? (the server also refuses repeats).
        if (item.isSong && !item.isExternal && ServerFeatures.companion) {
            already = runCatching { SonalexApi.playlistsContaining(item.id) }.getOrDefault(emptySet())
        }
    }
    fun add(playlist: Item) {
        val key = item.externalKey
        onDismiss()
        if (key != null) {
            saveOnline(key, playlist)
            return
        }
        backgroundWrite {
            try {
                val ids = JellyfinClient.tracks(item).map { it.id }
                JellyfinClient.addToPlaylist(playlist.id, ids)
                ids.forEach(PlaylistSuggestions::forget)
                ToastCenter.show("Added to “${playlist.displayTitle}”", Sym.addedToPlaylist)
            } catch (e: Exception) {
                ToastCenter.error(e)
            }
        }
    }
    Sheet(onDismiss = onDismiss, title = "Add to a Playlist", leading = { TextAction("Cancel", onClick = onDismiss) }, fullHeight = true) {
        LazyColumn(Modifier.fillMaxWidth()) {
            item {
                Row(Modifier.fillMaxWidth().rowClickable { showNew = true }.padding(horizontal = 20.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(56.dp).clip(RoundedCornerShape(6.dp)).background(Theme.colors.fill), contentAlignment = Alignment.Center) {
                        Icon(Sym.plus, null, tint = Accent, modifier = Modifier.size(28.dp))
                    }
                    Spacer(Modifier.width(14.dp))
                    Text("New Playlist…", style = Type.body, color = Accent)
                }
            }
            val list = playlists
            if (list == null) item { LoadingView() }
            else items(list, key = { it.id }) { pl ->
                val added = pl.id in already
                Row(Modifier.fillMaxWidth()
                    .rowClickable {
                        if (added) ToastCenter.show("Already in “${pl.displayTitle}”", Sym.check) else add(pl)
                    }
                    .alpha(if (added) 0.75f else 1f)
                    .padding(horizontal = 20.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    ItemArtwork(pl, 56f, Modifier.size(56.dp), cornerRadius = 6.dp)
                    Spacer(Modifier.width(14.dp))
                    Column(Modifier.weight(1f)) {
                        Text(pl.displayTitle, style = Type.body, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (added) Text("Already added", style = Type.subheadline, color = Accent)
                        else pl.childCount?.let { Text(Format.songCount(it), style = Type.subheadline, color = Theme.colors.secondaryLabel) }
                    }
                    if (added) Icon(Icons.Rounded.CheckCircle, null, tint = Accent, modifier = Modifier.size(24.dp))
                }
            }
        }
    }
    if (showNew) {
        TextInputDialog(title = "New Playlist", placeholder = "Title", confirm = "Create", onDismiss = { showNew = false }) { raw ->
            val name = raw.trim()
            if (name.isEmpty()) return@TextInputDialog
            App.scope.launch {
                try {
                    val key = item.externalKey
                    if (key != null) {
                        // New playlist, then the online song is downloaded straight into it.
                        val id = JellyfinClient.createPlaylist(name, emptyList()) ?: return@launch
                        onDismiss()
                        saveOnline(key, Item(id = id, name = name, type = ItemKind.PLAYLIST))
                        return@launch
                    }
                    val ids = JellyfinClient.tracks(item).map { it.id }
                    JellyfinClient.createPlaylist(name, ids)
                    ToastCenter.show("Playlist Created", Sym.noteList)
                    onDismiss()
                } catch (e: Exception) {
                    ToastCenter.error(e)
                }
            }
        }
    }
}

/** Online song: downloaded into the library and added to the playlist (takes a few seconds). */
private fun saveOnline(key: String, playlist: Item) {
    ToastCenter.show("Adding to “${playlist.displayTitle}”…", Sym.download)
    backgroundWrite {
        try {
            val saved = SonalexApi.save(key, favorite = false, playlistId = playlist.id)
            PlayerManager.replaceTrack(key, saved)
            ToastCenter.show("Added to “${playlist.displayTitle}”", Sym.addedToPlaylist)
        } catch (e: Exception) {
            ToastCenter.error(e)
        }
    }
}

// MARK: - Credits

/** "Credits": who performs, produced, wrote, mixed… a song (from Genius, through the server). */
@Composable
fun CreditsSheet(track: Item, onDismiss: () -> Unit) {
    var credits by remember { mutableStateOf<SongCredits?>(null) }
    var failed by remember { mutableStateOf(false) }
    val context = LocalContext.current
    LaunchedEffect(track.id) {
        try {
            credits = SonalexApi.credits(track.title, track.firstArtist?.name ?: track.artistLine)
        } catch (e: Exception) {
            failed = true
        }
    }
    Sheet(onDismiss = onDismiss, title = "Credits", trailing = { TextAction("OK", bold = true, onClick = onDismiss) }) {
        LazyColumn(Modifier.fillMaxWidth().heightIn(min = 300.dp)) {
            item {
                Row(Modifier.padding(horizontal = 20.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    ItemArtwork(track, 64f, Modifier.size(64.dp), cornerRadius = 6.dp)
                    Spacer(Modifier.width(14.dp))
                    Column {
                        Text(track.title, style = Type.headline, maxLines = 2)
                        Text(track.artistLine, style = Type.subheadline, color = Theme.colors.secondaryLabel, maxLines = 1)
                        val line = listOfNotNull(credits?.album, credits?.releaseDate).joinToString(" · ")
                        if (line.isNotEmpty()) Text(line, style = Type.caption, color = Theme.colors.tertiaryLabel, maxLines = 1)
                    }
                }
            }
            val c = credits
            when {
                c == null && !failed -> item { LoadingView() }
                failed || c == null || !c.found || c.sections.isEmpty() -> item {
                    EmptyState("No Credits", Sym.personOff,
                        if (failed) "The server isn’t responding right now." else "No credits found for this song.")
                }
                else -> {
                    c.sections.forEach { section ->
                        item {
                            Text(section.role.uppercase(), style = Type.footnote, color = Theme.colors.secondaryLabel,
                                modifier = Modifier.padding(start = 20.dp, top = 16.dp, bottom = 6.dp))
                        }
                        items(section.people) { person ->
                            Row(Modifier.padding(horizontal = 20.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                                Box(Modifier.size(36.dp).clip(CircleShape).background(Theme.colors.fill), contentAlignment = Alignment.Center) {
                                    Text(person.name.take(1).uppercase(), style = Type.subheadline.semibold(), color = Theme.colors.secondaryLabel)
                                    if (!person.image.isNullOrEmpty()) {
                                        AsyncImage(person.image, null, Modifier.size(36.dp).clip(CircleShape),
                                            contentScale = androidx.compose.ui.layout.ContentScale.Crop)
                                    }
                                }
                                Spacer(Modifier.width(12.dp))
                                Text(person.name, style = Type.body)
                            }
                        }
                    }
                    c.url?.let { url ->
                        item {
                            Row(Modifier.fillMaxWidth().rowClickable { openUrl(context, url) }.padding(horizontal = 20.dp, vertical = 14.dp),
                                verticalAlignment = Alignment.CenterVertically) {
                                Icon(Sym.external, null, tint = Accent, modifier = Modifier.size(20.dp))
                                Spacer(Modifier.width(10.dp))
                                Text("View on Genius", style = Type.body, color = Accent)
                            }
                            Text("Credits provided by Genius.", style = Type.footnote, color = Theme.colors.secondaryLabel,
                                modifier = Modifier.padding(horizontal = 20.dp))
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Unstable network

/** Unstable network and songs not on the device: play only the downloaded ones, or try all? */
/** After ★: most of this artist's songs are already in these playlists — add this one there too? */
@Composable
fun PlaylistSuggestionDialog(offer: PlaylistSuggestions.Offer) {
    val single = offer.playlists.singleOrNull()
    AlertDialog(
        onDismissRequest = { PlaylistSuggestions.offer = null },
        containerColor = Theme.colors.elevated,
        title = { Text(single?.let { "Add to “${it.name}”?" } ?: "Add to a Playlist?", style = Type.headline) },
        text = {
            val names = offer.playlists.joinToString(", ") { "“${it.name}”" }
            val who = offer.artist.ifEmpty { "this artist" }
            Text("Most of $who’s songs are in $names.", style = Type.subheadline)
        },
        confirmButton = {
            Column(horizontalAlignment = Alignment.End) {
                for (pl in offer.playlists) {
                    TextButton(onClick = { PlaylistSuggestions.accept(pl, offer) }) {
                        Text(if (single != null) "Add" else "Add to “${pl.name}”", color = Accent, fontWeight = FontWeight.SemiBold)
                    }
                }
                TextButton(onClick = { PlaylistSuggestions.offer = null }) { Text("Not Now", color = Accent) }
            }
        },
    )
}

/** The network dropped while a streamed song played: it waits, paused, right where it was. */
@Composable
fun NetworkLostDialog() {
    AlertDialog(
        onDismissRequest = { PlayerManager.networkAlert = false },
        containerColor = Theme.colors.elevated,
        title = { Text("No Connection", style = Type.headline) },
        text = { Text("Playback is paused and picks up right where it stopped as soon as the connection is back.", style = Type.subheadline) },
        confirmButton = { TextButton(onClick = { PlayerManager.networkAlert = false }) { Text("OK", color = Accent, fontWeight = FontWeight.SemiBold) } },
    )
}

@Composable
fun OfflineChoiceDialog(choice: PlayerManager.OfflineChoice) {
    AlertDialog(
        onDismissRequest = { PlayerManager.offlineChoice = null },
        containerColor = Theme.colors.elevated,
        title = { Text("Unstable Connection", style = Type.headline) },
        text = { Text("The network is responding poorly. Play only the songs on this device, or try to load everything?", style = Type.subheadline) },
        confirmButton = {
            Column(horizontalAlignment = Alignment.End) {
                TextButton(onClick = { PlayerManager.resolveOfflineChoice(localOnly = true) }) {
                    Text("Downloaded Songs (${choice.localCount})", color = Accent, fontWeight = FontWeight.SemiBold)
                }
                TextButton(onClick = { PlayerManager.resolveOfflineChoice(localOnly = false) }) { Text("Try Everything", color = Accent) }
                TextButton(onClick = { PlayerManager.offlineChoice = null }) { Text("Cancel", color = Accent) }
            }
        },
    )
}
