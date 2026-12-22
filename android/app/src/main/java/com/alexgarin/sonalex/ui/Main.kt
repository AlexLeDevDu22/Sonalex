package com.alexgarin.sonalex.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.alexgarin.sonalex.core.PlaylistSuggestions
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.player.ConnectManager
import com.alexgarin.sonalex.player.PlayerManager
import com.alexgarin.sonalex.ui.screens.AlbumScreen
import com.alexgarin.sonalex.ui.screens.AlbumsScreen
import com.alexgarin.sonalex.ui.screens.AccessRequestsScreen
import com.alexgarin.sonalex.ui.screens.ArtistScreen
import com.alexgarin.sonalex.ui.screens.ArtistsScreen
import com.alexgarin.sonalex.ui.screens.DownloadedScreen
import com.alexgarin.sonalex.ui.screens.FavoritesScreen
import com.alexgarin.sonalex.ui.screens.FriendProfileScreen
import com.alexgarin.sonalex.ui.screens.FriendsScreen
import com.alexgarin.sonalex.ui.screens.GenreScreen
import com.alexgarin.sonalex.ui.screens.GenresScreen
import com.alexgarin.sonalex.ui.screens.HomeScreen
import com.alexgarin.sonalex.ui.screens.LibraryScreen
import com.alexgarin.sonalex.ui.screens.NewScreen
import com.alexgarin.sonalex.ui.screens.NowPlayingHost
import com.alexgarin.sonalex.ui.screens.OnlineAlbumScreen
import com.alexgarin.sonalex.ui.screens.OnlineArtistScreen
import com.alexgarin.sonalex.ui.screens.OnlinePlaylistScreen
import com.alexgarin.sonalex.ui.screens.PlaylistScreen
import com.alexgarin.sonalex.ui.screens.PlaylistsScreen
import com.alexgarin.sonalex.ui.screens.RemotePlaybackBadge
import com.alexgarin.sonalex.ui.screens.SearchScreen
import com.alexgarin.sonalex.ui.screens.SongsScreen
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt

private data class TabPage(val tab: AppTab, val entry: NavEntry)

/** The signed-in app: one page stack per tab, the mini player over the tab bar, overlays. */
@Composable
fun MainScaffold() {
    val navBottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val hasPlayer = PlayerManager.current != null
    val bottomInset = 50.dp + navBottom + if (hasPlayer) 70.dp else 0.dp

    BackHandler(enabled = !PlayerManager.showNowPlaying && AppRouter.currentStack.isNotEmpty()) { AppRouter.pop() }

    Box(Modifier.fillMaxSize().background(Theme.colors.background)) {
        CompositionLocalProvider(LocalBottomInset provides bottomInset) { TabsHost() }
        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth()) {
            AnimatedVisibility(
                visible = hasPlayer,
                enter = slideInVertically { it } + fadeIn(),
                exit = slideOutVertically { it } + fadeOut(),
            ) {
                MiniPlayer(Modifier.padding(start = 10.dp, end = 10.dp, bottom = 8.dp))
            }
            TabBar()
        }
        NowPlayingHost()
        AppRouter.menu?.let { ItemMenuSheet(it) { AppRouter.menu = null } }
        AppRouter.addToPlaylist?.let { AddToPlaylistSheet(it) { AppRouter.addToPlaylist = null } }
        AppRouter.credits?.let { CreditsSheet(it) { AppRouter.credits = null } }
        PlayerManager.offlineChoice?.let { OfflineChoiceDialog(it) }
        PlaylistSuggestions.offer?.let { PlaylistSuggestionDialog(it) }
        if (PlayerManager.networkAlert) NetworkLostDialog()
        ToastOverlay()
    }
}

@Composable
private fun TabsHost() {
    val holder = rememberSaveableStateHolder()
    val tab = AppRouter.tab
    val stack = AppRouter.stacks.getValue(tab)
    val top = stack.lastOrNull() ?: AppRouter.roots.getValue(tab)
    // Forget the saved state (scroll positions…) of pages that left their stack.
    val alive = AppTab.entries.flatMap { t -> listOf(AppRouter.roots.getValue(t).id) + AppRouter.stacks.getValue(t).map { it.id } }.toSet()
    val known = remember { HashSet<Long>() }
    LaunchedEffect(alive) {
        known.filter { it !in alive }.forEach { holder.removeState(it); known.remove(it) }
        known.addAll(alive)
    }
    AnimatedContent(
        targetState = TabPage(tab, top),
        transitionSpec = {
            when {
                initialState.tab != targetState.tab -> EnterTransition.None togetherWith ExitTransition.None
                AppRouter.lastWasPush -> (slideInHorizontally(tween(380, easing = FastOutSlowInEasing)) { it } togetherWith
                    slideOutHorizontally(tween(380, easing = FastOutSlowInEasing)) { -it / 3 } + fadeOut(tween(380), targetAlpha = 0.6f))
                    .apply { targetContentZIndex = 1f }
                else -> (slideInHorizontally(tween(340, easing = FastOutSlowInEasing)) { -it / 3 } togetherWith
                    slideOutHorizontally(tween(340, easing = FastOutSlowInEasing)) { it })
                    .apply { targetContentZIndex = -1f }
            }
        },
        contentKey = { it.entry.id },
        label = "pages",
    ) { page ->
        holder.SaveableStateProvider(page.entry.id) {
            CompositionLocalProvider(LocalNavEntry provides page.entry) {
                Box(Modifier.fillMaxSize().background(Theme.colors.background)) {
                    PageContent(page.tab, page.entry.route)
                }
            }
        }
    }
}

@Composable
private fun PageContent(tab: AppTab, route: Route?) {
    when (route) {
        null -> when (tab) {
            AppTab.HOME -> HomeScreen()
            AppTab.NEW -> NewScreen()
            AppTab.LIBRARY -> LibraryScreen()
            AppTab.SEARCH -> SearchScreen()
        }
        is Route.Album -> AlbumScreen(route.item)
        is Route.Artist -> ArtistScreen(route.item)
        is Route.Playlist -> PlaylistScreen(route.item)
        is Route.Genre -> GenreScreen(route.item)
        Route.Playlists -> PlaylistsScreen()
        Route.Artists -> ArtistsScreen()
        Route.Albums -> AlbumsScreen()
        Route.Songs -> SongsScreen()
        Route.Favorites -> FavoritesScreen()
        Route.Downloaded -> DownloadedScreen()
        Route.Genres -> GenresScreen()
        is Route.OnlineArtist -> OnlineArtistScreen(route.id, route.name)
        is Route.OnlineAlbum -> OnlineAlbumScreen(route.id, route.name)
        is Route.OnlinePlaylist -> OnlinePlaylistScreen(route.id, route.name)
        Route.Friends -> FriendsScreen()
        Route.AccessRequests -> AccessRequestsScreen()
        is Route.Friend -> FriendProfileScreen(route.id, route.name)
    }
}

// MARK: - Tab bar

@Composable
private fun TabBar() {
    val navBottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    Column(Modifier.fillMaxWidth().background(Theme.colors.bar)) {
        Hairline()
        Row(Modifier.fillMaxWidth().height(50.dp)) {
            val tabs = listOf(
                Triple(AppTab.HOME, "Home", Sym.home), Triple(AppTab.NEW, "New", Sym.grid),
                Triple(AppTab.LIBRARY, "Library", Sym.library), Triple(AppTab.SEARCH, "Search", Sym.search),
            )
            tabs.forEach { (tab, label, icon) ->
                val selected = AppRouter.tab == tab
                Column(
                    Modifier.weight(1f).fillMaxSize().pressable(scale = 0.92f) { AppRouter.select(tab) },
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = androidx.compose.foundation.layout.Arrangement.Center,
                ) {
                    Icon(icon, label, tint = if (selected) Accent else Theme.colors.gray2, modifier = Modifier.size(26.dp))
                    Text(label, fontSize = 10.sp, color = if (selected) Accent else Theme.colors.gray2, maxLines = 1)
                }
            }
        }
        Spacer(Modifier.height(navBottom))
    }
}

// MARK: - Mini player

@Composable
private fun MiniPlayer(modifier: Modifier = Modifier) {
    val player = PlayerManager
    val track = player.current
    val dragX = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    val haptics = LocalHapticFeedback.current
    val threshold = 60f * androidx.compose.ui.platform.LocalDensity.current.density
    var armed by remember { mutableStateOf(false) }
    LaunchedEffect(track?.id) { if (track != null) haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove) }

    fun rubber(x: Float): Float {
        val limit = threshold * 1.6f
        val s = x * 0.75f
        return if (abs(s) <= limit) s else (if (s < 0) -1 else 1) * (limit + (abs(s) - limit) * 0.2f)
    }

    Box(
        modifier
            .fillMaxWidth()
            .height(60.dp)
            .shadow(16.dp, RoundedCornerShape(16.dp), ambientColor = Color.Black.copy(alpha = 0.18f), spotColor = Color.Black.copy(alpha = 0.18f))
            .clip(RoundedCornerShape(16.dp))
            .background(Theme.colors.bar)
            .pointerInput(track?.id) {
                var total = androidx.compose.ui.geometry.Offset.Zero
                detectDragGestures(
                    onDragStart = { total = androidx.compose.ui.geometry.Offset.Zero },
                    onDragEnd = {
                        val w = total.x
                        val h = total.y
                        when {
                            track == null -> {}
                            h < -30 && abs(w) < 40 -> player.showNowPlaying = true
                            w < -threshold -> player.next()
                            w > threshold -> player.previous()
                        }
                        armed = false
                        scope.launch { dragX.animateTo(0f, spring(dampingRatio = 0.72f, stiffness = 400f)) }
                    },
                    onDragCancel = { scope.launch { dragX.animateTo(0f) } },
                ) { change, amount ->
                    change.consume()
                    total += amount
                    // Horizontal intent only — vertical drags open Now Playing.
                    val x = if (abs(total.x) > abs(total.y)) rubber(total.x) else 0f
                    scope.launch { dragX.snapTo(x) }
                    val nowArmed = abs(total.x) >= threshold && abs(total.x) > abs(total.y)
                    if (nowArmed != armed) {
                        armed = nowArmed
                        if (nowArmed) haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    }
                }
            }
            .pressable(scale = 0.98f) { if (track != null) player.showNowPlaying = true },
    ) {
        // Behind the content: the skip hint that grows as you drag.
        val p = (abs(dragX.value) / threshold).coerceIn(0f, 1f)
        Icon(if (dragX.value > 0) Sym.backward else Sym.forward, null, tint = Theme.colors.label.copy(alpha = p * 0.9f),
            modifier = Modifier.align(if (dragX.value > 0) Alignment.CenterStart else Alignment.CenterEnd)
                .padding(horizontal = 18.dp).size(22.dp).graphicsLayer { val s = 0.6f + 0.6f * p; scaleX = s; scaleY = s })
        Row(
            Modifier.fillMaxSize()
                .offset { IntOffset(dragX.value.roundToInt(), 0) }
                .graphicsLayer { rotationZ = dragX.value * 0.012f }
                .padding(start = 8.dp, end = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(44.dp)) {
                ItemArtwork(track, 44f, Modifier.fillMaxSize(), cornerRadius = 7.dp)
                if (player.isBuffering && track != null) {
                    Box(Modifier.fillMaxSize().clip(RoundedCornerShape(7.dp)).background(Color.Black.copy(alpha = 0.35f)), contentAlignment = Alignment.Center) {
                        Spinner(size = 16.dp, color = Color.White)
                    }
                }
            }
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(track?.title ?: "Not Playing", style = Type.subheadline.semibold(), maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (ConnectManager.isRemote) RemotePlaybackBadge()
                else track?.artistLine?.takeIf { it.isNotEmpty() }?.let {
                    Text(it, style = Type.footnote, color = Theme.colors.secondaryLabel, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            Box(Modifier.size(42.dp).pressable(scale = 0.85f, enabled = track != null) { player.togglePlayPause() }, contentAlignment = Alignment.Center) {
                Icon(if (player.isPlaying) Sym.pause else Sym.play, if (player.isPlaying) "Pause" else "Play", modifier = Modifier.size(30.dp))
            }
            Box(Modifier.size(42.dp).pressable(scale = 0.85f, enabled = track != null) { player.next() }, contentAlignment = Alignment.Center) {
                Icon(Sym.forward, "Next", modifier = Modifier.size(28.dp))
            }
        }
    }
}
