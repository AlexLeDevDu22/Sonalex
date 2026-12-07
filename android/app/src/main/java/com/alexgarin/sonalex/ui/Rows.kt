package com.alexgarin.sonalex.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import com.alexgarin.sonalex.core.Community
import com.alexgarin.sonalex.core.FavoritesStore
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.ToastCenter
import com.alexgarin.sonalex.core.displayTitle
import com.alexgarin.sonalex.player.MomentFavorite
import com.alexgarin.sonalex.player.OfflineStore
import com.alexgarin.sonalex.player.PlayerManager
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sign

enum class Leading { NUMBER, ARTWORK, NONE }

/** Opens the action sheet for an item (the "…" button and long presses). */
fun showMenu(item: Item, playlist: PlaylistContext? = null, onRemoved: (() -> Unit)? = null) {
    AppRouter.menu = MenuRequest(item, playlist, onRemoved)
}

/** A song row. Album pages show the track number, other lists show the artwork. */
@Composable
fun TrackRow(
    track: Item,
    modifier: Modifier = Modifier,
    leading: Leading = Leading.ARTWORK,
    showArtist: Boolean = true,
    playlist: PlaylistContext? = null,
    onRemoved: (() -> Unit)? = null,
    /** In online lists: mark songs already downloaded in the library. */
    showDownloaded: Boolean = false,
    /** Position shown in the number column (album pages), whatever the file's tags say. */
    number: Int? = null,
    dividerStart: Dp? = null,
    horizontalPadding: Dp = 20.dp,
    onClick: () -> Unit,
) {
    val player = PlayerManager
    val isCurrent = player.current?.id == track.id
    SwipeActions(
        onSwipeRight = {
            player.playNext(listOf(track))
            ToastCenter.show("Playing Next", Sym.playNext)
        },
        onSwipeLeft = {
            player.addToQueue(listOf(track))
            ToastCenter.show("Added to Queue", Sym.addToQueue)
        },
    ) {
        Column(modifier.fillMaxWidth().background(Theme.colors.background)) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .rowClickable(onLongClick = { showMenu(track, playlist, onRemoved) }) {
                        MomentFavorite.picked(track)
                        onClick()
                    }
                    .heightIn(min = if (leading == Leading.ARTWORK) 60.dp else 52.dp)
                    .padding(start = horizontalPadding, end = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                when (leading) {
                    Leading.NUMBER -> Box(Modifier.width(26.dp), contentAlignment = Alignment.Center) {
                        when {
                            isCurrent && player.isBuffering -> Spinner(size = 16.dp)
                            isCurrent -> EqualizerBars(player.isPlaying)
                            else -> Text((number ?: track.indexNumber)?.toString() ?: "", style = Type.body, color = Theme.colors.secondaryLabel)
                        }
                    }
                    Leading.ARTWORK -> Box(Modifier.size(48.dp)) {
                        ItemArtwork(track, 48f, Modifier.fillMaxSize(), cornerRadius = 5.dp)
                        if (isCurrent) PlayingOverlay()
                    }
                    Leading.NONE -> {}
                }
                if (leading != Leading.NONE) Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f).padding(vertical = 6.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(track.title, style = Type.body, color = if (isCurrent) Accent else Theme.colors.label, maxLines = 1,
                            overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                        if (MomentFavorite.isMoment(track)) { Spacer(Modifier.width(5.dp)); MomentBadge() }
                    }
                    if (showArtist && track.artistLine.isNotEmpty()) {
                        Text(track.artistLine, style = Type.subheadline, color = Theme.colors.secondaryLabel, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
                Spacer(Modifier.width(4.dp))
                FriendListeningBadge(track.id)
                when {
                    OfflineStore.isDownloaded(track) -> Icon(Sym.downloaded, "On this device", tint = Accent, modifier = Modifier.padding(start = 4.dp).size(15.dp))
                    track.id in OfflineStore.downloading -> Spinner(Modifier.padding(start = 4.dp), size = 13.dp)
                    showDownloaded && !track.isExternal -> Icon(Sym.download, "In library", tint = Theme.colors.secondaryLabel, modifier = Modifier.padding(start = 4.dp).size(15.dp))
                }
                if (FavoritesStore.isFavorite(track)) {
                    Icon(Sym.starFill, "Favorite", tint = Accent, modifier = Modifier.padding(start = 4.dp).size(13.dp))
                }
                Box(Modifier.size(36.dp, 44.dp).pressable(scale = 0.85f) { showMenu(track, playlist, onRemoved) }, contentAlignment = Alignment.Center) {
                    Icon(Sym.more, "More", tint = Theme.colors.label, modifier = Modifier.size(22.dp))
                }
            }
            if (dividerStart != null) Hairline(start = dividerStart)
        }
    }
}

/**
 * Row swipe actions (UITableView full swipe): drag right → Play Next (indigo), drag left → Add to
 * Queue (orange). The row follows the finger; past the threshold it triggers on release.
 */
@Composable
fun SwipeActions(
    onSwipeRight: (() -> Unit)?,
    onSwipeLeft: (() -> Unit)?,
    rightIcon: ImageVector = Sym.playNext,
    rightColor: Color = Color(0xFF5856D6),
    leftIcon: ImageVector = Sym.addToQueue,
    leftColor: Color = Color(0xFFFF9500),
    content: @Composable () -> Unit,
) {
    val offset = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val threshold = with(density) { 88.dp.toPx() }
    val haptics = LocalHapticFeedback.current
    Box(
        Modifier.pointerInput(onSwipeLeft != null, onSwipeRight != null) {
            var armed = false
            detectHorizontalDragGestures(
                onDragEnd = {
                    val v = offset.value
                    if (v > threshold) onSwipeRight?.invoke() else if (v < -threshold) onSwipeLeft?.invoke()
                    armed = false
                    scope.launch { offset.animateTo(0f, spring(dampingRatio = 0.75f, stiffness = 500f)) }
                },
                onDragCancel = { scope.launch { offset.animateTo(0f) } },
            ) { change, delta ->
                val next = offset.value + delta
                if ((next > 0 && onSwipeRight == null) || (next < 0 && onSwipeLeft == null)) return@detectHorizontalDragGestures
                change.consume()
                // Rubber band past the threshold.
                val limited = if (abs(next) > threshold * 1.4f) sign(next) * (threshold * 1.4f + (abs(next) - threshold * 1.4f) * 0.25f) else next
                scope.launch { offset.snapTo(limited) }
                val nowArmed = abs(limited) > threshold
                if (nowArmed != armed) {
                    armed = nowArmed
                    if (nowArmed) haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                }
            }
        },
    ) {
        val v = offset.value
        if (v != 0f) {
            Box(Modifier.matchParentSize().background(if (v > 0) rightColor else leftColor)) {
                val armed = abs(v) > threshold
                Icon(
                    if (v > 0) rightIcon else leftIcon, null, tint = Color.White,
                    modifier = Modifier
                        .align(if (v > 0) Alignment.CenterStart else Alignment.CenterEnd)
                        .padding(horizontal = 24.dp)
                        .size(26.dp)
                        .graphicsLayer { val s = if (armed) 1.15f else 0.9f; scaleX = s; scaleY = s },
                )
            }
        }
        Box(Modifier.offset { IntOffset(v.roundToInt(), 0) }) { content() }
    }
}

/** A small live badge on a song row: a friend on the server is listening to this exact song now. */
@Composable
fun FriendListeningBadge(trackId: String) {
    val who = Community.listeningByItem[trackId] ?: emptyList()
    AnimatedVisibility(visible = who.isNotEmpty(), enter = scaleIn() + fadeIn(), exit = scaleOut() + fadeOut()) {
        val first = who.firstOrNull() ?: return@AnimatedVisibility
        Row(
            Modifier.padding(start = 4.dp).clip(CircleShape).background(Accent.copy(alpha = 0.14f)).padding(horizontal = 6.dp, vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            EqualizerBars(true, color = Accent, width = 14.dp, height = 11.dp)
            Spacer(Modifier.width(4.dp))
            Text(if (who.size > 1) "${who.size}" else first.name.take(1), style = Type.caption2.bold(), color = Accent)
        }
    }
}

/** Compact row used inside the horizontal "song grids" (Most Played, New Songs…). */
@Composable
fun SongCell(track: Item, modifier: Modifier = Modifier, divider: Boolean = true, onClick: () -> Unit) {
    val isCurrent = PlayerManager.current?.id == track.id
    Column(modifier) {
        Row(
            Modifier
                .fillMaxWidth()
                .weight(1f)
                .rowClickable(onLongClick = { showMenu(track) }) {
                    MomentFavorite.picked(track)
                    onClick()
                },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(50.dp)) {
                ItemArtwork(track, 50f, Modifier.fillMaxSize(), cornerRadius = 5.dp)
                if (isCurrent) PlayingOverlay()
            }
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(track.title, style = Type.body, color = if (isCurrent) Accent else Theme.colors.label, maxLines = 1,
                        overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                    if (MomentFavorite.isMoment(track)) { Spacer(Modifier.width(5.dp)); MomentBadge() }
                }
                Text(listOf(track.artistLine, track.album ?: "").filter { it.isNotEmpty() }.joinToString(" · "),
                    style = Type.subheadline, color = Theme.colors.secondaryLabel, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Box(Modifier.size(32.dp, 44.dp).pressable(scale = 0.85f) { showMenu(track) }, contentAlignment = Alignment.Center) {
                Icon(Sym.more, "More", tint = Theme.colors.label, modifier = Modifier.size(20.dp))
            }
        }
        if (divider) Hairline(start = 62.dp) else Spacer(Modifier.size(0.5.dp))
    }
}

/** Library-style row for albums / playlists / artists in vertical lists. */
@Composable
fun CollectionRow(item: Item, subtitle: String?, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val active = PlayerManager.isQueueSource(item)
    Column(modifier.fillMaxWidth()) {
        Row(
            Modifier
                .fillMaxWidth()
                .rowClickable(onLongClick = { showMenu(item) }, onClick = onClick)
                .padding(horizontal = 20.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            ItemArtwork(item, 56f, Modifier.size(56.dp), cornerRadius = 6.dp, circle = item.isArtist)
            Spacer(Modifier.width(14.dp))
            Column(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (active) {
                        EqualizerBars(PlayerManager.isPlaying, width = 13.dp, height = 10.dp)
                        Spacer(Modifier.width(6.dp))
                    }
                    Text(item.displayTitle, style = Type.body, color = if (active) Accent else Theme.colors.label, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (!subtitle.isNullOrEmpty()) {
                    Text(subtitle, style = Type.subheadline, color = Theme.colors.secondaryLabel, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            Icon(Sym.chevronRight, null, tint = Theme.colors.tertiaryLabel, modifier = Modifier.size(22.dp))
        }
        Hairline(start = 90.dp)
    }
}

/** Over the artwork of the song that's playing: equalizer, or a spinner while it loads. */
@Composable
fun PlayingOverlay(cornerRadius: Dp = 5.dp) {
    Box(Modifier.fillMaxSize().clip(RoundedCornerShape(cornerRadius)).background(Color.Black.copy(alpha = 0.35f)), contentAlignment = Alignment.Center) {
        if (PlayerManager.isBuffering) Spinner(size = 16.dp, color = Color.White)
        else EqualizerBars(PlayerManager.isPlaying, color = Color.White)
    }
}

/** Small flame next to the favourite of the moment. */
@Composable
fun MomentBadge() {
    Icon(Sym.flame, "Song of the Moment", tint = Color(0xFFFF7A3D), modifier = Modifier.size(13.dp))
}

val MomentGradient = Brush.linearGradient(listOf(Color(0xFFFF9500), Color(0xFFFF2D55)))
