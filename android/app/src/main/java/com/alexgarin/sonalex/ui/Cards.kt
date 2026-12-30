@file:OptIn(ExperimentalFoundationApi::class)

package com.alexgarin.sonalex.ui

import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.snapping.rememberSnapFlingBehavior
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyHorizontalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.alexgarin.sonalex.core.Format
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.TileColor
import com.alexgarin.sonalex.core.displayTitle
import com.alexgarin.sonalex.core.route
import com.alexgarin.sonalex.player.PlayerManager
import kotlinx.coroutines.delay
import kotlinx.coroutines.yield

/** Album / playlist tile: square artwork + two lines of text. */
@Composable
fun ItemCard(item: Item, width: Dp? = 170.dp, subtitle: String? = null, modifier: Modifier = Modifier) {
    val active = PlayerManager.isQueueSource(item)
    Column(
        modifier
            .then(if (width != null) Modifier.width(width) else Modifier.fillMaxWidth())
            .pressable(onLongClick = { showMenu(item) }) { item.route?.let(AppRouter::open) },
    ) {
        ItemArtwork(item, (width?.value ?: 180f), Modifier.fillMaxWidth().aspectRatio(1f)
            .shadow(6.dp, RoundedCornerShape(8.dp), ambientColor = Color.Black.copy(alpha = 0.08f), spotColor = Color.Black.copy(alpha = 0.08f)),
            cornerRadius = 8.dp)
        Spacer(Modifier.height(6.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (active) {
                EqualizerBars(PlayerManager.isPlaying, width = 13.dp, height = 10.dp)
                Spacer(Modifier.width(5.dp))
            }
            Text(item.displayTitle, style = Type.subheadline.medium(), color = if (active) Accent else Theme.colors.label,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Text(subtitle ?: defaultSubtitle(item), style = Type.subheadline, color = Theme.colors.secondaryLabel, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

private fun defaultSubtitle(item: Item): String =
    if (item.isPlaylist) item.childCount?.let(Format::songCount) ?: "Playlist" else item.albumArtistLine

@Composable
fun ArtistCircle(artist: Item, size: Dp = 110.dp) {
    val active = PlayerManager.isQueueSource(artist)
    Column(
        Modifier.width(size).pressable(onLongClick = { showMenu(artist) }) { AppRouter.open(Route.Artist(artist)) },
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        ItemArtwork(artist, size.value, Modifier.size(size), circle = true)
        Spacer(Modifier.height(8.dp))
        Text(artist.title, style = Type.subheadline.medium(), color = if (active) Accent else Theme.colors.label,
            maxLines = 1, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center)
    }
}

/** Apple Music "song grid": columns of 4 compact rows that page horizontally. */
@Composable
fun SongGridShelf(title: String, songs: List<Item>, destination: Route? = null, source: String? = null) {
    val rows = songs.size.coerceIn(1, 4)
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        SectionHeader(title, destination)
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val columnWidth = if (maxWidth > 700.dp) 360.dp else maxWidth - 60.dp
            val state = rememberLazyGridState()
            LazyHorizontalGrid(
                rows = GridCells.Fixed(rows),
                state = state,
                flingBehavior = rememberSnapFlingBehavior(state),
                contentPadding = PaddingValues(horizontal = 20.dp),
                horizontalArrangement = Arrangement.spacedBy(14.dp),
                modifier = Modifier.fillMaxWidth().height(62.dp * rows),
            ) {
                itemsIndexed(songs, key = { i, s -> "$i-${s.id}" }) { i, song ->
                    SongCell(song, Modifier.width(columnWidth).height(62.dp), divider = i % 4 != 3 && i != songs.size - 1) {
                        PlayerManager.play(songs, startAt = i, source = source ?: title)
                    }
                }
            }
        }
    }
}

/**
 * The two big grey "Play" / "Shuffle" buttons of album & playlist pages. Instant feedback: the
 * tapped button shows a spinner until the song actually plays. Tapped before the tracks are loaded
 * (`ready == false`), it starts as soon as they arrive instead of ignoring the tap.
 */
@Composable
fun PlayShuffleButtons(onPlay: () -> Unit, onShuffle: () -> Unit, modifier: Modifier = Modifier, ready: Boolean = true, enabled: Boolean = true) {
    var pending by remember { mutableStateOf<Boolean?>(null) }  // true = shuffle, false = play
    var startedAt by remember { mutableLongStateOf(0L) }
    val player = PlayerManager
    LaunchedEffect(ready, pending) {
        val mode = pending ?: return@LaunchedEffect
        if (!ready) return@LaunchedEffect
        yield()  // draw the spinner first, then start the (heavier) queue setup
        if (mode) onShuffle() else onPlay()
    }
    LaunchedEffect(player.isPlaying, player.isBuffering) {
        if (pending != null && System.currentTimeMillis() - startedAt > 150 && player.isPlaying && !player.isBuffering) pending = null
    }
    LaunchedEffect(startedAt) {
        // Never stay stuck: give the buttons back after a while whatever happens.
        if (pending == null) return@LaunchedEffect
        delay(12_000)
        pending = null
    }
    Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        listOf(false, true).forEach { shuffle ->
            val busy = pending == shuffle
            Row(
                Modifier
                    .weight(1f)
                    .height(48.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(Theme.colors.fill)
                    .graphicsLayer { alpha = if (pending != null && !busy) 0.45f else if (enabled) 1f else 0.5f }
                    .pressable(scale = 0.97f, enabled = enabled && pending == null) {
                        pending = shuffle
                        startedAt = System.currentTimeMillis()
                    },
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (busy) Spinner(size = 18.dp, color = Accent) else Icon(if (shuffle) Sym.shuffle else Sym.play, null, tint = Accent, modifier = Modifier.size(22.dp))
                Spacer(Modifier.width(8.dp))
                Text(if (shuffle) "Shuffle" else "Play", style = Type.headline, color = Accent)
            }
        }
    }
}

/** Album / playlist header: artwork above centered text (phone). */
@Composable
fun DetailHeader(art: @Composable () -> Unit, info: @Composable ColumnScope.() -> Unit) {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 14.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(
            Modifier.padding(top = 8.dp, bottom = 16.dp).size(270.dp)
                .shadow(18.dp, RoundedCornerShape(10.dp), ambientColor = Color.Black.copy(alpha = 0.25f), spotColor = Color.Black.copy(alpha = 0.25f)),
        ) { art() }
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp), content = info)
    }
}

/** Artist page header: full-bleed photo with the name over it (Apple Music style). */
@Composable
fun ArtistHero(name: String, height: Dp = 380.dp, caption: String? = null, art: @Composable () -> Unit) {
    Box(Modifier.fillMaxWidth().height(height)) {
        art()
        Box(Modifier.matchParentSize().background(Brush.verticalGradient(0.5f to Color.Transparent, 1f to Color.Black.copy(alpha = 0.55f))))
        Column(Modifier.align(Alignment.BottomStart).padding(horizontal = 20.dp, vertical = 18.dp)) {
            Text(name, style = Type.largeTitle, color = Color.White, maxLines = 2, overflow = TextOverflow.Ellipsis)
            // Monthly listeners.
            if (caption != null) Text(caption, style = Type.subheadline, color = Color.White.copy(alpha = 0.85f), maxLines = 1)
        }
    }
}

/** iOS segmented control. */
@Composable
fun Segmented(options: List<String>, selected: Int, modifier: Modifier = Modifier, onSelect: (Int) -> Unit) {
    BoxWithConstraints(modifier.height(32.dp).clip(RoundedCornerShape(9.dp)).background(Theme.colors.fill).padding(2.dp)) {
        val w = maxWidth / options.size
        val x by animateFloatAsState(selected.toFloat(), spring(dampingRatio = 0.8f, stiffness = 600f), label = "seg")
        Box(Modifier.offset(x = w * x).width(w).fillMaxHeight().shadow(2.dp, RoundedCornerShape(7.dp))
            .clip(RoundedCornerShape(7.dp)).background(if (Theme.colors.isDark) Color(0xFF636366) else Color.White))
        Row(Modifier.fillMaxSize()) {
            options.forEachIndexed { i, label ->
                Box(Modifier.weight(1f).fillMaxSize().pressable(scale = 0.97f) { if (i != selected) onSelect(i) }, contentAlignment = Alignment.Center) {
                    Text(label, style = if (i == selected) Type.footnote.semibold() else Type.footnote, maxLines = 1)
                }
            }
        }
    }
}

/**
 * "My Library | All (online)" on artist and album pages that exist both in the library and online.
 * Hidden when there is no other version.
 */
@Composable
fun VersionSwitch(isOnline: Boolean, other: Route?) {
    other ?: return
    Segmented(listOf("My Library", "All (online)"), if (isOnline) 1 else 0,
        Modifier.padding(horizontal = 20.dp).widthIn(max = 380.dp).fillMaxWidth()) { i ->
        if ((i == 1) != isOnline) AppRouter.replaceTop(other)
    }
}

// MARK: - Genres

@Composable
fun GenreTile(genre: Item, modifier: Modifier = Modifier) {
    val color = TileColor.color(genre.title)
    val darker = Color(color.red * 0.7f, color.green * 0.7f, color.blue * 0.7f)
    Box(
        modifier.height(104.dp).clip(RoundedCornerShape(12.dp)).background(Brush.linearGradient(listOf(color, darker)))
            .pressable { AppRouter.open(Route.Genre(genre)) },
    ) {
        Icon(Sym.note, null, tint = Color.White.copy(alpha = 0.14f),
            modifier = Modifier.align(Alignment.TopEnd).offset(x = 14.dp, y = 4.dp).size(76.dp).graphicsLayer { rotationZ = 18f })
        Text(genre.title, style = Type.headline, color = Color.White, maxLines = 2, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.align(Alignment.BottomStart).padding(12.dp))
    }
}

/** Two columns of genre tiles (not lazy: always a handful). */
@Composable
fun GenreGrid(genres: List<Item>, modifier: Modifier = Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        genres.chunked(2).forEach { pair ->
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                pair.forEach { GenreTile(it, Modifier.weight(1f)) }
                if (pair.size == 1) Spacer(Modifier.weight(1f))
            }
        }
    }
}

/** Album grid (Library › Recently Added, Albums…), not lazy: callers chunk it into rows. */
@Composable
fun AlbumGridRow(items: List<Item>, columns: Int, subtitle: ((Item) -> String?)? = null) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        items.forEach { ItemCard(it, width = null, subtitle = subtitle?.invoke(it), modifier = Modifier.weight(1f)) }
        repeat(columns - items.size) { Spacer(Modifier.weight(1f)) }
    }
}

@Composable
fun gridColumns(minWidth: Dp = 150.dp): Int {
    val width = androidx.compose.ui.platform.LocalConfiguration.current.screenWidthDp.dp - 40.dp
    return ((width + 16.dp) / (minWidth + 16.dp)).toInt().coerceAtLeast(2)
}
