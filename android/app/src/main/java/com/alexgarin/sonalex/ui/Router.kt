package com.alexgarin.sonalex.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.SnapshotStateList
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.player.PlayerManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

sealed interface Route {
    data class Album(val item: Item) : Route
    data class Artist(val item: Item) : Route
    data class Playlist(val item: Item) : Route
    data class Genre(val item: Item) : Route
    data object Playlists : Route
    data object Artists : Route
    data object Albums : Route
    data object Songs : Route
    data object Favorites : Route
    data object Downloaded : Route
    data object Genres : Route
    data class OnlineArtist(val id: String, val name: String) : Route
    data class OnlineAlbum(val id: String, val name: String) : Route
    data class OnlinePlaylist(val id: String, val name: String) : Route
    data object Friends : Route
    data object AccessRequests : Route
    data class Friend(val id: String, val name: String) : Route
}

enum class AppTab { HOME, NEW, LIBRARY, SEARCH }

/**
 * One page on a tab's stack. Keeps the page's models (its loaded data) while it's on the stack, so
 * coming back to it shows it as it was — like a page kept alive under an iOS NavigationStack.
 */
class NavEntry(val route: Route?) {
    val id: Long = nextId++
    val models = HashMap<String, Any>()
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    fun dispose() {
        scope.cancel()
        models.values.forEach { (it as? AutoCloseable)?.close() }
        models.clear()
    }

    companion object {
        private var nextId = 1L
    }
}

val LocalNavEntry = compositionLocalOf<NavEntry> { error("No NavEntry") }

/** A page model kept with the page (created once per stack entry). */
@Composable
inline fun <reified T : Any> rememberModel(key: String = T::class.java.name, crossinline create: (CoroutineScope) -> T): T {
    val entry = LocalNavEntry.current
    @Suppress("UNCHECKED_CAST")
    return entry.models.getOrPut(key) { create(entry.scope) } as T
}

/** What the "…" / long-press action sheet is about (+ page-specific actions shown first / last). */
data class MenuRequest(
    val item: Item,
    val playlist: PlaylistContext? = null,
    val onRemoved: (() -> Unit)? = null,
    val extras: List<MenuAction> = emptyList(),
    val trailingExtras: List<MenuAction> = emptyList(),
)

/** One line of an action sheet. */
data class MenuAction(
    val title: String,
    val icon: androidx.compose.ui.graphics.vector.ImageVector,
    val destructive: Boolean = false,
    val action: () -> Unit,
)

data class PlaylistContext(val playlistId: String, val entryId: String)

object AppRouter {
    var tab by mutableStateOf(AppTab.HOME)
        private set
    /** Pushed pages per tab (the tab's root page is `roots[tab]`). */
    val stacks: Map<AppTab, SnapshotStateList<NavEntry>> = AppTab.entries.associateWith { mutableStateListOf() }
    val roots: Map<AppTab, NavEntry> = AppTab.entries.associateWith { NavEntry(null) }
    /** Bumped when the active tab is tapped again on its root: the root scrolls to the top. */
    var scrollToTop by mutableStateOf(0)
        private set

    /** Item whose tracks should be added to a playlist (drives the picker sheet). */
    var addToPlaylist by mutableStateOf<Item?>(null)
    /** Song whose credits sheet is open. */
    var credits by mutableStateOf<Item?>(null)
    /** The action sheet ("…" button, long press). */
    var menu by mutableStateOf<MenuRequest?>(null)

    /** Direction of the last navigation (true = push), for the page transition. */
    var lastWasPush = true
        private set

    val currentStack: SnapshotStateList<NavEntry> get() = stacks.getValue(tab)

    fun select(newTab: AppTab) {
        if (newTab == tab) {
            // Tap on the active tab pops to root (or scrolls the root to the top).
            if (currentStack.isEmpty()) scrollToTop++ else popToRoot(newTab)
            return
        }
        tab = newTab
    }

    /** Push a page on the visible tab, closing the Now Playing screen if needed. */
    fun open(route: Route) {
        if (PlayerManager.showNowPlaying) {
            PlayerManager.showNowPlaying = false
            App.scope.launch {
                delay(350)
                push(route)
            }
        } else {
            push(route)
        }
    }

    private fun push(route: Route) {
        lastWasPush = true
        currentStack.add(NavEntry(route))
    }

    /** Back: pops the visible tab. False when already at the root. */
    fun pop(): Boolean {
        val stack = currentStack
        if (stack.isEmpty()) return false
        lastWasPush = false
        stack.removeAt(stack.lastIndex).let { entry -> App.scope.launch { delay(500); entry.dispose() } }
        return true
    }

    fun popToRoot(t: AppTab = tab) {
        val stack = stacks.getValue(t)
        if (stack.isEmpty()) return
        lastWasPush = false
        val removed = stack.toList()
        stack.clear()
        App.scope.launch { delay(500); removed.forEach { it.dispose() } }
    }

    /** Swaps the visible page for another one (library ↔ online version), without stacking. */
    fun replaceTop(route: Route) {
        val stack = currentStack
        lastWasPush = true
        if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex).dispose()
        stack.add(NavEntry(route))
    }

    fun reset() {
        AppTab.entries.forEach { t ->
            stacks.getValue(t).forEach { it.dispose() }
            stacks.getValue(t).clear()
            roots.getValue(t).models.clear()
        }
        tab = AppTab.HOME
        addToPlaylist = null
        credits = null
        menu = null
    }
}
