@file:OptIn(ExperimentalFoundationApi::class)

package com.alexgarin.sonalex.ui.screens

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.withInfiniteAnimationFrameMillis
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.basicMarquee
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import com.alexgarin.sonalex.core.Community
import com.alexgarin.sonalex.core.FavoritesStore
import com.alexgarin.sonalex.core.Format
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.LyricLine
import com.alexgarin.sonalex.core.ServerFeatures
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.ToastCenter
import com.alexgarin.sonalex.core.TrackSharer
import com.alexgarin.sonalex.core.artistRoute
import com.alexgarin.sonalex.player.ConnectManager
import com.alexgarin.sonalex.player.MomentFavorite
import com.alexgarin.sonalex.player.PlayerManager
import com.alexgarin.sonalex.player.QueueEntry
import com.alexgarin.sonalex.player.RepeatMode
import com.alexgarin.sonalex.player.SoundLevels
import com.alexgarin.sonalex.ui.Accent
import com.alexgarin.sonalex.ui.AppRouter
import com.alexgarin.sonalex.ui.ArtworkPalette
import com.alexgarin.sonalex.ui.ItemArtwork
import com.alexgarin.sonalex.ui.LocalAppColors
import com.alexgarin.sonalex.ui.DarkColors
import com.alexgarin.sonalex.ui.MenuRequest
import com.alexgarin.sonalex.ui.Sheet
import com.alexgarin.sonalex.ui.Spinner
import com.alexgarin.sonalex.ui.TextAction
import com.alexgarin.sonalex.ui.Theme
import com.alexgarin.sonalex.ui.Type
import com.alexgarin.sonalex.ui.bold
import com.alexgarin.sonalex.ui.pressable
import com.alexgarin.sonalex.ui.semibold
import kotlinx.coroutines.launch
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sin

private enum class Mode { ARTWORK, LYRICS, QUEUE }

/** The full-screen player, sliding up over the app (fullScreenCover on iOS); drag down to close. */
@Composable
fun NowPlayingHost() {
    val player = PlayerManager
    val show = player.showNowPlaying && player.current != null
    BackHandler(show) { player.showNowPlaying = false }
    val view = LocalView.current
    val light = !Theme.colors.isDark
    DisposableEffect(show) {
        val window = (view.context as? Activity)?.window
        val controller = window?.let { WindowCompat.getInsetsController(it, view) }
        // White status / navigation bar icons over the dark player.
        if (show) {
            controller?.isAppearanceLightStatusBars = false
            controller?.isAppearanceLightNavigationBars = false
        }
        onDispose {
            if (show) {
                controller?.isAppearanceLightStatusBars = light
                controller?.isAppearanceLightNavigationBars = light
            }
        }
    }
    LaunchedEffect(player.current == null) { if (player.current == null) player.showNowPlaying = false }
    AnimatedVisibility(
        visible = show,
        enter = slideInVertically(tween(380, easing = FastOutSlowInEasing)) { it },
        exit = slideOutVertically(tween(320, easing = FastOutSlowInEasing)) { it },
    ) {
        CompositionLocalProvider(LocalAppColors provides DarkColors) { NowPlayingScreen() }
    }
}

@Composable
private fun NowPlayingScreen() {
    val player = PlayerManager
    val track = player.current
    val context = LocalContext.current
    var mode by remember { mutableStateOf(Mode.ARTWORK) }
    var palette by remember { mutableStateOf(ArtworkPalette.fallback) }
    val dismissY = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val top = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    LaunchedEffect(track?.id) { palette = ArtworkPalette.load(context, JellyfinClient.artUrl(track, 200f)) }

    val dragToDismiss = Modifier.pointerInput(Unit) {
        detectVerticalDragGestures(
            onDragEnd = {
                scope.launch {
                    if (dismissY.value > with(density) { 140.dp.toPx() }) player.showNowPlaying = false
                    else dismissY.animateTo(0f, spring(dampingRatio = 0.8f))
                }
            },
            onDragCancel = { scope.launch { dismissY.animateTo(0f) } },
        ) { change, dy ->
            val next = (dismissY.value + dy).coerceAtLeast(0f)
            change.consume()
            scope.launch { dismissY.snapTo(next) }
        }
    }

    Box(
        Modifier
            .fillMaxSize()
            .offset { IntOffset(0, dismissY.value.roundToInt()) }
            .clip(RoundedCornerShape(if (dismissY.value > 1f) 24.dp else 0.dp))
            .background(Color.Black),
    ) {
        NowPlayingBackground(palette)
        // The sound itself: around the big cover, else low waves under the lyrics and the queue.
        DisposableEffect(Unit) {
            SoundLevels.shown = true
            onDispose { SoundLevels.shown = false }
        }
        if (mode != Mode.ARTWORK) SoundWaves(palette, player.isPlaying, Modifier.fillMaxSize().graphicsLayer { alpha = 0.6f })
        Column(Modifier.fillMaxSize().padding(top = top, bottom = bottom.coerceAtLeast(12.dp) + 4.dp).padding(horizontal = 28.dp)) {
            // Grabber.
            Box(Modifier.fillMaxWidth().height(24.dp).then(dragToDismiss).pointerInput(Unit) { detectTapGestures { player.showNowPlaying = false } },
                contentAlignment = Alignment.Center) {
                Box(Modifier.size(38.dp, 5.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.4f)))
            }
            if (mode == Mode.ARTWORK) {
                BoxWithConstraints(Modifier.weight(1f).fillMaxWidth().then(dragToDismiss), contentAlignment = Alignment.Center) {
                    // Smaller than the space: the cover bursts out of its frame with the sound.
                    val side = minOf(maxWidth - 60.dp, maxHeight * 0.74f)
                    val rest by animateFloatAsState(if (player.isPlaying) 1f else 0.78f, spring(dampingRatio = 0.62f, stiffness = 180f), label = "aura")
                    SoundAura(palette, player.isPlaying, Modifier.size(side).graphicsLayer { scaleX = rest; scaleY = rest; alpha = ((rest - 0.78f) / 0.22f).coerceIn(0f, 1f) })
                    BigArtwork(track, side)
                }
                TitleRow(track)
                Spacer(Modifier.height(18.dp))
            } else {
                CompactHeader(track, Modifier.then(dragToDismiss).padding(top = 10.dp, bottom = 4.dp)) { mode = Mode.ARTWORK }
                Box(Modifier.weight(1f).fillMaxWidth().padding(horizontal = 0.dp)) {
                    AnimatedContent(mode, transitionSpec = { fadeIn(tween(200)) togetherWith fadeOut(tween(200)) }, label = "mode") { m ->
                        if (m == Mode.LYRICS && track != null) LyricsView(track) else QueueView()
                    }
                }
            }
            Controls(compact = mode == Mode.QUEUE, mode = mode) { target -> mode = if (mode == target) Mode.ARTWORK else target }
        }
    }
}

// MARK: - Background

/** Colors of the artwork, slowly moving (iOS's MeshGradient). */
@Composable
private fun NowPlayingBackground(palette: ArtworkPalette) {
    var time by remember { mutableLongStateOf(0L) }
    LaunchedEffect(Unit) { while (true) withInfiniteAnimationFrameMillis { time = it } }
    val colors = palette.colors.map { animateColorAsState(it, tween(800), label = "bg").value }
    val avg by animateColorAsState(palette.average, tween(800), label = "avg")
    Canvas(Modifier.fillMaxSize()) {
        drawRect(avg)
        val t = time / 1000f
        fun wave(speed: Float, phase: Float, amp: Float) = 0.5f + sin(t * speed + phase) * amp
        // 3×3 control points, the middle ones drifting — each a soft blob of its color.
        val points = listOf(
            Offset(0f, 0f), Offset(wave(0.35f, 0f, 0.2f), 0f), Offset(1f, 0f),
            Offset(0f, wave(0.3f, 1f, 0.2f)), Offset(wave(0.4f, 2f, 0.22f), wave(0.33f, 3f, 0.22f)), Offset(1f, wave(0.28f, 4f, 0.2f)),
            Offset(0f, 1f), Offset(wave(0.32f, 5f, 0.2f), 1f), Offset(1f, 1f),
        )
        val r = maxOf(size.width, size.height) * 0.62f
        points.forEachIndexed { i, p ->
            val c = colors.getOrElse(i) { avg }
            val center = Offset(p.x * size.width, p.y * size.height)
            drawCircle(Brush.radialGradient(listOf(c, c.copy(alpha = 0f)), center, r), r, center)
        }
        drawRect(Color.Black.copy(alpha = 0.12f))
    }
}

// MARK: - Artwork & title

@Composable
private fun BigArtwork(track: Item?, side: Dp) {
    val player = PlayerManager
    val scale by animateFloatAsState(if (player.isPlaying) 1f else 0.78f, spring(dampingRatio = 0.62f, stiffness = 180f), label = "art")
    val elevation by animateDpAsState(// No shadow while playing: it would cut the cover from its own edges.
        if (player.isPlaying) 0.dp else 14.dp, label = "shadow")
    var dragX by remember { mutableFloatStateOf(0f) }
    Box(
        Modifier
            .size(side)
            .graphicsLayer { scaleX = scale; scaleY = scale }
            .shadow(elevation, RoundedCornerShape(12.dp), ambientColor = Color.Black.copy(alpha = 0.4f), spotColor = Color.Black.copy(alpha = 0.4f))
            .pointerInput(Unit) {
                detectHorizontalDragGestures(onDragEnd = {
                    if (dragX < -60.dp.toPx()) player.next() else if (dragX > 60.dp.toPx()) player.previous()
                    dragX = 0f
                }) { _, amount -> dragX += amount }
            },
        contentAlignment = Alignment.Center,
    ) {
        AnimatedContent(track, transitionSpec = { fadeIn(tween(250)) togetherWith fadeOut(tween(250)) }, label = "cover") { t ->
            ItemArtwork(t, 360f, Modifier.fillMaxSize(), cornerRadius = 12.dp, border = false)
        }
        AnimatedVisibility(player.isBuffering, enter = fadeIn(), exit = fadeOut()) {
            Box(Modifier.size(72.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.35f)), contentAlignment = Alignment.Center) {
                Spinner(size = 34.dp, color = Color.White)
            }
        }
    }
}

@Composable
private fun TitleRow(track: Item?) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            if (track != null && MomentFavorite.isMoment(track)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Sym.flame, null, tint = Color(0xFFFF9500), modifier = Modifier.size(14.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("Your Song of the Moment", style = Type.caption.semibold(), color = Color(0xFFFF9500))
                }
            }
            Text(track?.title ?: "", style = Type.title3.bold(), color = Color.White, maxLines = 1, modifier = Modifier.basicMarquee(initialDelayMillis = 2500))
            ArtistLink(track) {
                Text(track?.artistLine ?: "", style = Type.title3, color = Color.White.copy(alpha = 0.6f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            SharedWithLabel(track)
        }
        Spacer(Modifier.width(8.dp))
        if (track != null) TrailingButtons(track)
    }
}

/** Tapping the artist line: one artist → their page; several (featurings) → pick which one. */
@Composable
private fun ArtistLink(track: Item?, label: @Composable () -> Unit) {
    val artists = track?.artistItems ?: track?.albumArtists ?: emptyList()
    var open by remember { mutableStateOf(false) }
    Box {
        Box(Modifier.pressable(scale = 0.98f) {
            if (artists.size > 1) open = true else artists.firstOrNull()?.let { AppRouter.open(artistRoute(it)) }
        }) { label() }
        DropdownMenu(open, { open = false }) {
            artists.forEach { a -> DropdownMenuItem(text = { Text(a.name ?: "") }, onClick = { open = false; AppRouter.open(artistRoute(a)) }) }
        }
    }
}

@Composable
private fun TrailingButtons(track: Item) {
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        val fav = FavoritesStore.isFavorite(track)
        CircleButton(if (fav) Sym.starFill else Sym.star, if (fav) "Remove from Favorites" else "Add to Favorites") { FavoritesStore.toggle(track) }
        CircleButton(Sym.more, "More") { AppRouter.menu = MenuRequest(track) }
    }
}

@Composable
private fun CircleButton(icon: ImageVector, description: String, onClick: () -> Unit) {
    Box(Modifier.size(30.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.15f)).pressable(scale = 0.88f, onClick = onClick),
        contentAlignment = Alignment.Center) {
        Icon(icon, description, tint = Color.White, modifier = Modifier.size(18.dp))
    }
}

@Composable
private fun CompactHeader(track: Item?, modifier: Modifier, onArtwork: () -> Unit) {
    Row(modifier, verticalAlignment = Alignment.CenterVertically) {
        ItemArtwork(track, 64f, Modifier.size(64.dp).shadow(8.dp, RoundedCornerShape(6.dp)).pressable(onClick = onArtwork), cornerRadius = 6.dp)
        Spacer(Modifier.width(14.dp))
        Column(Modifier.weight(1f)) {
            Text(track?.title ?: "", style = Type.headline, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(track?.artistLine ?: "", style = Type.subheadline, color = Color.White.copy(alpha = 0.6f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Spacer(Modifier.width(8.dp))
        if (track != null) TrailingButtons(track)
    }
}

/** "Martin likes it too · in Léa's library": under the title. */
@Composable
private fun SharedWithLabel(track: Item?) {
    var sharers by remember { mutableStateOf<List<TrackSharer>>(emptyList()) }
    LaunchedEffect(track?.id) {
        sharers = emptyList()
        if (track != null) sharers = Community.sharers(track)
    }
    if (sharers.isEmpty()) return
    val liked = sharers.filter { it.liked }.map { it.name }
    val others = sharers.filter { !it.liked }.map { it.name }
    fun list(names: List<String>) = if (names.size <= 2) names.joinToString(" & ") else "${names[0]}, ${names[1]} & ${names.size - 2} more"
    val text = when {
        liked.isNotEmpty() && others.isNotEmpty() -> "${list(liked)} ${if (liked.size == 1) "likes" else "like"} it · ${list(others)} ${if (others.size == 1) "has" else "have"} it"
        liked.isNotEmpty() -> "${list(liked)} ${if (liked.size == 1) "likes" else "like"} it too"
        else -> "Also in ${list(others)}’s library"
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(if (liked.isEmpty()) Sym.people else Sym.starFill, null, tint = Color.White.copy(alpha = 0.7f), modifier = Modifier.size(13.dp))
        Spacer(Modifier.width(5.dp))
        Text(text, style = Type.caption.semibold(), color = Color.White.copy(alpha = 0.7f), maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

// MARK: - Controls

@Composable
private fun Controls(compact: Boolean, mode: Mode, onMode: (Mode) -> Unit) {
    Column {
        RemotePlaybackBadge(Color.White.copy(alpha = 0.85f))
        Spacer(Modifier.height(if (compact) 2.dp else 8.dp))
        Scrubber(compact)
        Row(Modifier.fillMaxWidth().padding(vertical = if (compact) 2.dp else 12.dp), verticalAlignment = Alignment.CenterVertically) {
            if (compact) ModeButton(Sym.lyrics, mode == Mode.LYRICS) { onMode(Mode.LYRICS) }
            TransportControls(compact, Modifier.weight(1f))
            if (compact) ModeButton(Sym.list, mode == Mode.QUEUE) { onMode(Mode.QUEUE) }
        }
        if (!compact) {
            VolumeRow(Modifier.padding(top = 8.dp))
            Row(Modifier.fillMaxWidth().padding(top = 20.dp, start = 20.dp, end = 20.dp), verticalAlignment = Alignment.CenterVertically) {
                ModeButton(Sym.lyrics, mode == Mode.LYRICS) { onMode(Mode.LYRICS) }
                Spacer(Modifier.weight(1f))
                OutputButton()
                DevicePickerButton()
                Spacer(Modifier.weight(1f))
                ModeButton(Sym.list, mode == Mode.QUEUE) { onMode(Mode.QUEUE) }
            }
        }
    }
}

@Composable
private fun ModeButton(icon: ImageVector, active: Boolean, onClick: () -> Unit) {
    Box(Modifier.size(40.dp).clip(CircleShape).background(Color.White.copy(alpha = if (active) 0.9f else 0f)).pressable(scale = 0.88f, onClick = onClick),
        contentAlignment = Alignment.Center) {
        Icon(icon, null, tint = if (active) Color.Black.copy(alpha = 0.75f) else Color.White.copy(alpha = 0.75f), modifier = Modifier.size(22.dp))
    }
}

@Composable
private fun Scrubber(compact: Boolean) {
    val player = PlayerManager
    val duration = player.duration.coerceAtLeast(0.1)
    var dragProgress by remember { mutableStateOf<Float?>(null) }
    var dragStart by remember { mutableFloatStateOf(0f) }
    val haptics = LocalHapticFeedback.current
    // Until the duration is known (0), keep the bar empty instead of pegging it full.
    val progress = dragProgress ?: if (player.duration > 0) (player.currentTime / duration).toFloat().coerceIn(0f, 1f) else 0f
    val active = dragProgress != null
    val barHeight by animateDpAsState(if (active) (if (compact) 9.dp else 11.dp) else (if (compact) 5.dp else 7.dp), label = "bar")
    Column(verticalArrangement = Arrangement.spacedBy(if (compact) 3.dp else 8.dp)) {
        BoxWithConstraints(
            Modifier.fillMaxWidth().height(if (compact) 18.dp else 24.dp).pointerInput(Unit) {
                detectDragGestures(
                    onDragStart = { offset ->
                        dragStart = (offset.x / size.width).coerceIn(0f, 1f)
                        dragProgress = dragStart
                        player.isScrubbing = true
                        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    },
                    onDragEnd = {
                        dragProgress?.let { player.seek(it * duration) }
                        dragProgress = null
                        player.isScrubbing = false
                    },
                    onDragCancel = { dragProgress = null; player.isScrubbing = false },
                ) { change, amount ->
                    change.consume()
                    dragProgress = ((dragProgress ?: dragStart) + amount.x / size.width).coerceIn(0f, 1f)
                }
            }.pointerInput(Unit) {
                detectTapGestures { offset -> player.seek((offset.x / size.width).coerceIn(0f, 1f) * duration) }
            },
            contentAlignment = Alignment.CenterStart,
        ) {
            Box(Modifier.fillMaxWidth().height(barHeight).clip(CircleShape).background(Color.White.copy(alpha = 0.22f)))
            Box(Modifier.fillMaxWidth(progress).height(barHeight).clip(CircleShape).background(Color.White.copy(alpha = if (active) 1f else 0.7f)))
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            val style = (if (compact) Type.caption2 else Type.caption).semibold()
            val tint = Color.White.copy(alpha = if (active) 0.9f else 0.5f)
            Text(Format.time(progress * duration), style = style, color = tint)
            Spacer(Modifier.weight(1f))
            if (player.isBuffering) Spinner(size = 12.dp, color = Color.White)
            Spacer(Modifier.weight(1f))
            Text("-" + Format.time((duration - progress * duration).coerceAtLeast(0.0)), style = style, color = tint)
        }
    }
}

@Composable
private fun TransportControls(compact: Boolean, modifier: Modifier = Modifier) {
    val player = PlayerManager
    val haptics = LocalHapticFeedback.current
    val scale = if (compact) 0.62f else 1f
    Row(modifier, horizontalArrangement = Arrangement.SpaceEvenly, verticalAlignment = Alignment.CenterVertically) {
        TransportButton(Sym.backward, "Previous", 44.dp * scale, if (compact) 50.dp else 76.dp) { player.previous() }
        TransportButton(if (player.isPlaying) Sym.pause else Sym.play, if (player.isPlaying) "Pause" else "Play", 62.dp * scale,
            if (compact) 56.dp else 86.dp) {
            haptics.performHapticFeedback(HapticFeedbackType.LongPress)
            player.togglePlayPause()
        }
        TransportButton(Sym.forward, "Next", 44.dp * scale, if (compact) 50.dp else 76.dp) { player.next() }
    }
}

/** Apple's transport buttons: a soft circle appears behind the symbol while pressed. */
@Composable
private fun TransportButton(icon: ImageVector, description: String, iconSize: Dp, diameter: Dp, onClick: () -> Unit) {
    val interaction = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val s by animateFloatAsState(if (pressed) 0.88f else 1f, spring(dampingRatio = 0.6f), label = "t")
    Box(
        Modifier.size(diameter).graphicsLayer { scaleX = s; scaleY = s }.clip(CircleShape)
            .background(Color.White.copy(alpha = if (pressed) 0.15f else 0f))
            .clickable(interactionSource = interaction, indication = null, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, description, tint = Color.White, modifier = Modifier.size(iconSize))
    }
}

/** The phone's media volume (hardware buttons stay in sync); another device's when it plays. */
@Composable
private fun VolumeRow(modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val audio = remember { context.getSystemService(Context.AUDIO_SERVICE) as AudioManager }
    val max = remember { audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1) }
    var level by remember { mutableFloatStateOf(audio.getStreamVolume(AudioManager.STREAM_MUSIC).toFloat() / max) }
    var dragging by remember { mutableStateOf(false) }
    val remote = ConnectManager.isRemote
    LaunchedEffect(remote) {
        // Follow the hardware buttons (and the other device's volume when it plays).
        while (true) {
            if (!dragging) level = if (remote) PlayerManager.controlledVolume.toFloat() else audio.getStreamVolume(AudioManager.STREAM_MUSIC).toFloat() / max
            kotlinx.coroutines.delay(300)
        }
    }
    fun set(v: Float) {
        level = v.coerceIn(0f, 1f)
        if (remote) PlayerManager.setVolume(level.toDouble())
        else audio.setStreamVolume(AudioManager.STREAM_MUSIC, (level * max).roundToInt(), 0)
    }
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Icon(Sym.volumeLow, null, tint = Color.White.copy(alpha = 0.55f), modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(12.dp))
        BoxWithConstraints(
            Modifier.weight(1f).height(34.dp).pointerInput(remote) {
                detectDragGestures(onDragStart = { dragging = true; set(it.x / size.width) }, onDragEnd = { dragging = false },
                    onDragCancel = { dragging = false }) { change, _ ->
                    change.consume()
                    set(change.position.x / size.width)
                }
            }.pointerInput(remote) { detectTapGestures { set(it.x / size.width) } },
            contentAlignment = Alignment.CenterStart,
        ) {
            Box(Modifier.fillMaxWidth().height(6.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.22f)))
            Box(Modifier.fillMaxWidth(level).height(6.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.85f)))
            Box(Modifier.offset(x = (maxWidth - 14.dp) * level).size(14.dp).clip(CircleShape).background(Color.White))
        }
        Spacer(Modifier.width(12.dp))
        Icon(Sym.volumeHigh, null, tint = Color.White.copy(alpha = 0.55f), modifier = Modifier.size(20.dp))
    }
}

/** The phone's audio output (speaker, Bluetooth, cast): Android's own output switcher. */
@Composable
private fun OutputButton() {
    val context = LocalContext.current
    Box(Modifier.size(44.dp).pressable(scale = 0.88f) { openOutputSwitcher(context) }, contentAlignment = Alignment.Center) {
        Icon(Sym.output, "Audio Output", tint = Color.White.copy(alpha = 0.75f), modifier = Modifier.size(22.dp))
    }
}

fun openOutputSwitcher(context: Context) {
    val tries = buildList {
        if (Build.VERSION.SDK_INT >= 30) add(Intent("com.android.systemui.action.LAUNCH_MEDIA_OUTPUT_DIALOG")
            .setPackage("com.android.systemui").putExtra("package_name", context.packageName))
        if (Build.VERSION.SDK_INT >= 29) add(Intent(Settings.Panel.ACTION_VOLUME))
        add(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
    }
    for (intent in tries) {
        try {
            if (intent.`package` == "com.android.systemui") context.sendBroadcast(intent)
            else context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            return
        } catch (_: Exception) {
        }
    }
}

// MARK: - Devices (Connect)

/** Opens the list of devices to play on (shown only when another device is connected). */
@Composable
private fun DevicePickerButton() {
    var open by remember { mutableStateOf(false) }
    if (!ConnectManager.hasOtherDevices) return
    Box(Modifier.size(44.dp).pressable(scale = 0.88f) { open = true }, contentAlignment = Alignment.Center) {
        Icon(if (ConnectManager.isRemote) Sym.speaker else Sym.devices, "Devices",
            tint = if (ConnectManager.isRemote) Accent else Color.White.copy(alpha = 0.75f), modifier = Modifier.size(22.dp))
    }
    if (open) DevicePickerSheet { open = false }
}

@Composable
private fun DevicePickerSheet(onDismiss: () -> Unit) {
    val connect = ConnectManager
    val context = LocalContext.current
    val sorted = connect.devices.sortedWith(compareBy<ConnectManager.Device> { it.id != connect.myId }.thenBy { it.name })
    CompositionLocalProvider(LocalAppColors provides if (androidx.compose.foundation.isSystemInDarkTheme()) DarkColors else com.alexgarin.sonalex.ui.LightColors) {
        Sheet(onDismiss = onDismiss, title = "Devices", trailing = { TextAction("OK", bold = true, onClick = onDismiss) }) {
            Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 16.dp)) {
                Text("PLAY ON", style = Type.footnote, color = Theme.colors.secondaryLabel, modifier = Modifier.padding(start = 20.dp, top = 8.dp, bottom = 6.dp))
                sorted.forEach { device ->
                    val active = device.id == connect.activeId
                    Row(Modifier.fillMaxWidth().pressable(scale = 0.99f) {
                        if (!active) connect.transfer(device.id)
                        onDismiss()
                    }.padding(horizontal = 20.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(when (device.kind) { "mac" -> Sym.laptop; "tablet" -> Sym.tablet; else -> Sym.phone }, null,
                            tint = if (active) Accent else Theme.colors.label, modifier = Modifier.size(28.dp))
                        Spacer(Modifier.width(14.dp))
                        Column(Modifier.weight(1f)) {
                            Text(if (device.id == connect.myId) "This Device" else device.name, style = Type.body)
                            if (device.id == connect.myId) Text(device.name, style = Type.caption, color = Theme.colors.secondaryLabel)
                            if (active) Row(verticalAlignment = Alignment.CenterVertically) {
                                Icon(Sym.waveform, null, tint = Accent, modifier = Modifier.size(13.dp))
                                Spacer(Modifier.width(4.dp))
                                Text("Now Playing", style = Type.caption.semibold(), color = Accent)
                            }
                        }
                        if (active) Icon(Sym.check, null, tint = Accent)
                    }
                }
                Text("Your devices signed in to Sonalex: playback moves from one to another at the same point in the song, and each one can control the one playing.",
                    style = Type.footnote, color = Theme.colors.secondaryLabel, modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp))
                Text("THIS DEVICE’S AUDIO OUTPUT", style = Type.footnote, color = Theme.colors.secondaryLabel, modifier = Modifier.padding(start = 20.dp, top = 12.dp, bottom = 6.dp))
                Row(Modifier.fillMaxWidth().pressable(scale = 0.99f) { openOutputSwitcher(context) }.padding(horizontal = 20.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Icon(Sym.output, null, tint = Accent, modifier = Modifier.size(26.dp))
                    Spacer(Modifier.width(14.dp))
                    Text("Bluetooth & Speakers", style = Type.body)
                }
            }
        }
    }
}

/** "Playing on MacBook…" pill, shown while this device remote-controls another one. */
@Composable
fun RemotePlaybackBadge(color: Color = Accent) {
    val device = ConnectManager.activeDevice
    if (!ConnectManager.isRemote || device == null) return
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(when (device.kind) { "mac" -> Sym.laptop; "tablet" -> Sym.tablet; else -> Sym.phone }, null, tint = color, modifier = Modifier.size(13.dp))
        Spacer(Modifier.width(4.dp))
        Text("Playing on ${device.name}", style = Type.caption.semibold(), color = color, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

// MARK: - Lyrics

@Composable
private fun LyricsView(track: Item) {
    var lines by remember(track.id) { mutableStateOf<List<LyricLine>?>(null) }
    var loading by remember(track.id) { mutableStateOf(true) }
    LaunchedEffect(track.id) {
        lines = runCatching { JellyfinClient.lyrics(track.id) }.getOrNull()
        loading = false
    }
    val l = lines
    when {
        loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Spinner(color = Color.White) }
        l == null -> Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
            Icon(Sym.lyrics, null, tint = Color.White.copy(alpha = 0.5f), modifier = Modifier.size(40.dp))
            Spacer(Modifier.height(10.dp))
            Text("Lyrics Unavailable", style = Type.title3.semibold(), color = Color.White.copy(alpha = 0.5f))
        }
        l.any { it.start != null } -> SyncedLyrics(l)
        else -> Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(vertical = 20.dp)) {
            // No timestamps for this song: nothing to follow.
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Sym.list, null, tint = Color.White.copy(alpha = 0.5f), modifier = Modifier.size(14.dp))
                Spacer(Modifier.width(6.dp))
                Text("Lyrics not synced", style = Type.caption.semibold(), color = Color.White.copy(alpha = 0.5f))
            }
            Spacer(Modifier.height(20.dp))
            Text(l.mapNotNull { it.text }.joinToString("\n"), fontSize = 22.sp, lineHeight = 34.sp, fontWeight = FontWeight.SemiBold,
                color = Color.White.copy(alpha = 0.9f))
        }
    }
}

@Composable
private fun SyncedLyrics(lines: List<LyricLine>) {
    val player = PlayerManager
    val state = rememberLazyListState()
    var lastUserScroll by remember { mutableLongStateOf(0L) }
    val ticks = ((player.currentTime + 0.25) * 10_000_000).toLong()
    var active = -1
    for ((i, line) in lines.withIndex()) {
        val start = line.start ?: continue
        if (start <= ticks) active = i else break
    }
    val viewportHeight = remember { mutableIntStateOf(0) }
    LaunchedEffect(active) {
        if (active < 0 || System.currentTimeMillis() - lastUserScroll < 3_000) return@LaunchedEffect
        state.animateScrollToItem(active, -(viewportHeight.intValue * 0.25f).roundToInt())
    }
    LazyColumn(
        state = state,
        modifier = Modifier.fillMaxSize().fadingEdges().pointerInput(Unit) {
            awaitPointerEventScopeLoop { lastUserScroll = System.currentTimeMillis() }
        }.androidx_onSize { viewportHeight.intValue = it },
        contentPadding = androidx.compose.foundation.layout.PaddingValues(top = 30.dp, bottom = 300.dp),
        verticalArrangement = Arrangement.spacedBy(26.dp),
    ) {
        itemsIndexed(lines) { i, line ->
            val isActive = i == active
            val alpha by animateFloatAsState(if (isActive) 1f else if (i < active) 0.22f else 0.35f, tween(300), label = "a")
            val scale by animateFloatAsState(if (isActive) 1.06f else 0.86f, spring(dampingRatio = 0.8f), label = "s")
            val text = (line.text ?: "").trim()
            Text(
                text.ifEmpty { "♪" }, fontSize = 30.sp, lineHeight = 36.sp, fontWeight = FontWeight.Bold, color = Color.White.copy(alpha = alpha),
                modifier = Modifier.fillMaxWidth().graphicsLayer {
                    scaleX = scale; scaleY = scale
                    transformOrigin = androidx.compose.ui.graphics.TransformOrigin(0f, 0.5f)
                }.pressable(scale = 0.98f) { line.start?.let { player.seek(it / 10_000_000.0) } },
            )
        }
    }
}

private suspend fun androidx.compose.ui.input.pointer.PointerInputScope.awaitPointerEventScopeLoop(onEvent: () -> Unit) {
    awaitPointerEventScope {
        while (true) {
            awaitPointerEvent(androidx.compose.ui.input.pointer.PointerEventPass.Initial)
            onEvent()
        }
    }
}

private fun Modifier.androidx_onSize(onHeight: (Int) -> Unit): Modifier = this.onSizeChanged { onHeight(it.height) }

/** Content fades out at the top and bottom edges (the iOS lyrics / queue mask). */
private fun Modifier.fadingEdges(): Modifier = this
    .graphicsLayer { compositingStrategy = androidx.compose.ui.graphics.CompositingStrategy.Offscreen }
    .drawWithContent {
        drawContent()
        drawRect(
            Brush.verticalGradient(0f to Color.Transparent, 0.06f to Color.Black, 0.9f to Color.Black, 1f to Color.Transparent),
            blendMode = androidx.compose.ui.graphics.BlendMode.DstIn,
        )
    }

// MARK: - Queue

@Composable
private fun QueueView() {
    val player = PlayerManager
    val manual = player.manualUpcoming
    val auto = player.autoUpcoming
    LazyColumn(Modifier.fillMaxSize().fadingEdges(), contentPadding = androidx.compose.foundation.layout.PaddingValues(bottom = 40.dp)) {
        if (manual.isEmpty()) {
            item("header") { QueueHeader("Up Next", player.sourceName?.let { "Playing from $it" }) }
        } else {
            item("manualHeader") { QueueHeader("Queue", "${manual.size} song${if (manual.size == 1) "" else "s"} you added") }
            itemsIndexed(manual, key = { _, e -> e.id }) { i, entry ->
                QueueRow(entry, onMove = { to -> player.moveUpcoming(listOf(i), to) }, count = manual.size, index = i)
            }
            if (auto.isNotEmpty() || player.isLoadingRadio) item("autoHeader") {
                Row(Modifier.padding(top = 14.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Sym.addToQueue, null, tint = Color.White.copy(alpha = 0.55f), modifier = Modifier.size(14.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(player.sourceName?.let { "Next up · $it" } ?: "Next up", style = Type.subheadline.semibold(), color = Color.White.copy(alpha = 0.55f))
                }
            }
        }
        itemsIndexed(auto, key = { _, e -> e.id }) { i, entry ->
            QueueRow(entry, onMove = { to -> player.moveAutoUpcoming(i, to) }, count = auto.size, index = i)
        }
        if (player.isLoadingRadio) item("radio") {
            Row(Modifier.padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                Spinner(size = 16.dp, color = Color.White)
                Spacer(Modifier.width(10.dp))
                Text("Autoplay: finding songs…", style = Type.subheadline, color = Color.White.copy(alpha = 0.6f))
            }
        } else if (player.upcoming.isEmpty()) item("empty") {
            Text("Nothing up next", style = Type.body, color = Color.White.copy(alpha = 0.5f), modifier = Modifier.padding(vertical = 12.dp))
        }
    }
}

@Composable
private fun QueueHeader(title: String, subtitle: String?) {
    val player = PlayerManager
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, style = Type.headline, color = Color.White)
            if (subtitle != null) Text(subtitle, style = Type.subheadline, color = Color.White.copy(alpha = 0.55f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        QueueToggle(Sym.shuffle, player.shuffle) { player.toggleShuffle() }
        QueueToggle(if (player.repeatMode == RepeatMode.ONE) Sym.repeatOne else Sym.repeat, player.repeatMode != RepeatMode.OFF) { player.cycleRepeat() }
        // Autoplay (∞): endless recommendations once the queue runs out.
        if (ServerFeatures.online) QueueToggle(Sym.infinity, player.autoplay) { player.toggleAutoplay() }
        // Mix: DJ-style transitions between the songs, made by the server.
        if (ServerFeatures.companion) QueueToggle(Sym.wand, player.mixEnabled) {
            player.setMix(!player.mixEnabled)
            ToastCenter.show(if (player.mixEnabled) "Mix on: transitions between songs" else "Mix off", Sym.wand)
        }
        Box {
            Box(Modifier.size(34.dp, 30.dp).pressable { menu = true }, contentAlignment = Alignment.Center) {
                Icon(Sym.more, "More", tint = Color.White, modifier = Modifier.size(20.dp))
            }
            DropdownMenu(menu, { menu = false }) {
                if (player.manualUpcoming.isNotEmpty()) {
                    DropdownMenuItem(text = { Text("Clear Queue") }, leadingIcon = { Icon(Sym.clearQueue, null) },
                        onClick = { menu = false; player.clearManualQueue() })
                }
                DropdownMenuItem(text = { Text("Clear All Up Next", color = Color(0xFFFF3B30)) }, leadingIcon = { Icon(Sym.trash, null, tint = Color(0xFFFF3B30)) },
                    onClick = { menu = false; player.clearUpcoming() })
            }
        }
    }
}

@Composable
private fun QueueToggle(icon: ImageVector, active: Boolean, onClick: () -> Unit) {
    val haptics = LocalHapticFeedback.current
    Box(
        Modifier.padding(start = 6.dp).size(46.dp, 30.dp).clip(CircleShape).background(Color.White.copy(alpha = if (active) 0.9f else 0.15f))
            .pressable(scale = 0.9f) { haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove); onClick() },
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, null, tint = if (active) Color.Black.copy(alpha = 0.8f) else Color.White, modifier = Modifier.size(18.dp))
    }
}

/** A queue row: tap to jump, drag the handle to reorder, swipe left to remove. */
@Composable
private fun QueueRow(entry: QueueEntry, onMove: (Int) -> Unit, count: Int, index: Int) {
    val player = PlayerManager
    var dragY by remember { mutableFloatStateOf(0f) }
    var rowHeight by remember { mutableIntStateOf(1) }
    val haptics = LocalHapticFeedback.current
    com.alexgarin.sonalex.ui.SwipeActions(onSwipeRight = null, onSwipeLeft = { player.removeUpcomingIds(listOf(entry.id)) },
        leftIcon = Sym.removeCircle, leftColor = Color(0xFFFF3B30)) {
        Row(
            Modifier.fillMaxWidth()
                .offset { IntOffset(0, dragY.roundToInt()) }
                .graphicsLayer { if (dragY != 0f) { shadowElevation = 12f } }
                .background(if (dragY != 0f) Color.White.copy(alpha = 0.08f) else Color.Transparent)
                .androidx_onSize { rowHeight = it.coerceAtLeast(1) }
                .pressable(scale = 0.99f) { player.jump(entry.id) }
                .padding(vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            ItemArtwork(entry.track, 44f, Modifier.size(44.dp), cornerRadius = 5.dp)
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(entry.track.title, style = Type.body, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(entry.track.artistLine, style = Type.subheadline, color = Color.White.copy(alpha = 0.55f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (entry.manual) Icon(Sym.playNext, null, tint = Color.White.copy(alpha = 0.4f), modifier = Modifier.size(14.dp))
            Box(
                Modifier.size(40.dp).pointerInput(entry.id, index, count) {
                    detectDragGestures(
                        onDragStart = { haptics.performHapticFeedback(HapticFeedbackType.LongPress) },
                        onDragEnd = {
                            val steps = (dragY / rowHeight).roundToInt()
                            dragY = 0f
                            if (steps != 0) {
                                val target = (index + steps).coerceIn(0, count - 1)
                                // Swift's move(fromOffsets:toOffset:): moving down lands before `to`.
                                onMove(if (target > index) target + 1 else target)
                            }
                        },
                        onDragCancel = { dragY = 0f },
                    ) { change, amount ->
                        change.consume()
                        dragY += amount.y
                    }
                },
                contentAlignment = Alignment.Center,
            ) {
                Icon(Sym.list, "Reorder", tint = Color.White.copy(alpha = 0.5f), modifier = Modifier.size(22.dp))
            }
        }
    }
}
