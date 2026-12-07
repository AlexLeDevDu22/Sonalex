package com.alexgarin.sonalex.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.alexgarin.sonalex.core.AppInfo
import com.alexgarin.sonalex.core.Community
import com.alexgarin.sonalex.core.Format
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.ServerFeatures
import com.alexgarin.sonalex.core.SessionStore
import com.alexgarin.sonalex.core.SonalexApi
import com.alexgarin.sonalex.core.SpotifyConnect
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.ToastCenter
import com.alexgarin.sonalex.core.openUrl
import com.alexgarin.sonalex.player.ConnectManager
import com.alexgarin.sonalex.player.OfflineStore
import com.alexgarin.sonalex.ui.Accent
import com.alexgarin.sonalex.ui.AccentButton
import com.alexgarin.sonalex.ui.AppRouter
import com.alexgarin.sonalex.ui.AppTextField
import com.alexgarin.sonalex.ui.Avatar
import com.alexgarin.sonalex.ui.BarButton
import com.alexgarin.sonalex.ui.ConfirmDialog
import com.alexgarin.sonalex.ui.GroupedRow
import com.alexgarin.sonalex.ui.GroupedSection
import com.alexgarin.sonalex.ui.Route
import com.alexgarin.sonalex.ui.Segmented
import com.alexgarin.sonalex.ui.Sheet
import com.alexgarin.sonalex.ui.TextAction
import com.alexgarin.sonalex.ui.TextInputDialog
import com.alexgarin.sonalex.ui.Theme
import com.alexgarin.sonalex.ui.Type
import com.alexgarin.sonalex.ui.pressable
import kotlinx.coroutines.launch

/** The avatar at the top right: the account menu, with a red dot when someone asks to join. */
@Composable
fun ProfileButton() {
    var open by remember { mutableStateOf(false) }
    val name = SessionStore.session?.userName ?: "?"
    Box(Modifier.padding(horizontal = 8.dp).pressable(scale = 0.9f) { open = true }) {
        Avatar(name, 32.dp)
        if (Community.isAdmin && Community.requests.isNotEmpty()) {
            Box(Modifier.align(Alignment.TopEnd).offset(x = 2.dp, y = (-2).dp).size(11.dp).clip(CircleShape)
                .background(Color(0xFFFF3B30)).border(2.dp, Theme.colors.background, CircleShape))
        }
    }
    if (open) ProfileSheet { open = false }
}

@Composable
private fun ProfileSheet(onDismiss: () -> Unit) {
    val s = SessionStore.session
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var renaming by remember { mutableStateOf(false) }
    var downloads by remember { mutableStateOf(false) }
    var service by remember { mutableStateOf(false) }
    var confirmSignOut by remember { mutableStateOf(false) }
    Sheet(onDismiss = onDismiss, title = s?.let { "${it.userName} · ${it.serverName}" }, trailing = { TextAction("Done", bold = true, onClick = onDismiss) }) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 16.dp)) {
            if (s != null) {
                GroupedSection {
                    GroupedRow("Name of This Device…", icon = Sym.pencil, value = ConnectManager.deviceName) { renaming = true }
                    GroupedRow("Downloads…", icon = Sym.download) { downloads = true }
                    if (ServerFeatures.accounts) {
                        GroupedRow("Friends", icon = Sym.people) { onDismiss(); AppRouter.open(Route.Friends) }
                        if (Community.isAdmin) {
                            GroupedRow(if (Community.requests.isEmpty()) "Access Requests" else "Access Requests (${Community.requests.size})",
                                icon = Sym.requests) { onDismiss(); AppRouter.open(Route.AccessRequests) }
                        }
                        if (ServerFeatures.spotifySync) GroupedRow("Music Service…", icon = Sym.library) { service = true }
                    }
                    GroupedRow("Sign Out", icon = Sym.logout, color = Color(0xFFFF3B30), showDivider = false) { confirmSignOut = true }
                }
            }
            GroupedSection("${AppInfo.NAME} ${AppInfo.version}") {
                if (!ServerFeatures.companion) {
                    GroupedRow("Add the Sonalex Server (Mix…)", icon = Sym.wand) { openUrl(context, AppInfo.SERVER_GUIDE) }
                }
                GroupedRow("Project on GitHub", icon = Sym.code) { openUrl(context, AppInfo.REPOSITORY) }
                GroupedRow("Privacy", icon = Sym.hand, showDivider = false) { openUrl(context, AppInfo.PRIVACY) }
            }
        }
    }
    if (renaming) {
        TextInputDialog("Name of This Device", initial = ConnectManager.deviceName, placeholder = ConnectManager.defaultDeviceName,
            message = "The name your other devices see when choosing where to play. Leave empty for the automatic name.",
            onDismiss = { renaming = false }) { ConnectManager.rename(it) }
    }
    if (downloads) DownloadsSettingsSheet { downloads = false }
    if (service) MusicServiceSheet { service = false }
    if (confirmSignOut) {
        ConfirmDialog("Sign out of ${s?.serverName ?: "the server"}?", "Sign Out", onDismiss = { confirmSignOut = false }) {
            onDismiss()
            scope.launch {
                JellyfinClient.logoutRemote()
                SessionStore.logout()
            }
        }
    }
}

// MARK: - Downloads

@Composable
fun DownloadsSettingsSheet(onDismiss: () -> Unit) {
    val store = OfflineStore
    var confirmRemove by remember { mutableStateOf(false) }
    Sheet(onDismiss = onDismiss, title = "Downloads", trailing = { TextAction("OK", bold = true, onClick = onDismiss) }) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 16.dp)) {
            GroupedSection(footer = "The favorites you play the most and rarely skip are kept on this device (over Wi-Fi), as well as the ones you listen to all the way through — without downloading them again. They start instantly, even offline.") {
                GroupedRow("Automatic Downloads", trailing = {
                    Switch(store.autoEnabled, { store.setAuto(it) }, colors = SwitchDefaults.colors(checkedTrackColor = Color(0xFF34C759)))
                })
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Maximum Space", style = Type.body)
                    val options = listOf(1.0, 2.0, 5.0, 10.0, 20.0)
                    Segmented(options.map { "${it.toInt()} GB" }, options.indexOf(store.limitGB).coerceAtLeast(0), Modifier.fillMaxWidth()) {
                        store.setLimit(options[it])
                    }
                }
            }
            GroupedSection("On This Device") {
                GroupedRow("Songs", value = "${store.entries.size}")
                GroupedRow("Storage Used", value = Format.bytes(store.usedBytes))
                if (store.downloading.isNotEmpty()) GroupedRow("In Progress", value = "${store.downloading.size}")
                GroupedRow("Remove All from This Device", color = Color(0xFFFF3B30), showDivider = false) { confirmRemove = true }
            }
        }
    }
    if (confirmRemove) {
        ConfirmDialog("Remove all downloaded songs from this device?", "Remove All",
            message = "They stay in your library on the server.", onDismiss = { confirmRemove = false }) { store.removeAll() }
    }
}

// MARK: - Music service

/** Connect Spotify (sign in) or a public Deezer profile: their songs come into the library. */
@Composable
fun MusicServiceSheet(onDismiss: () -> Unit) {
    val community = Community
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var deezer by remember { mutableStateOf("") }
    var working by remember { mutableStateOf(false) }
    var visible by remember { mutableStateOf(true) }
    var onlyLiked by remember { mutableStateOf(true) }
    var altServer by remember { mutableStateOf("") }
    LaunchedEffect(Unit) {
        community.refreshMe()
        visible = community.me?.visible ?: true
        onlyLiked = community.me?.onlyLiked ?: true
        altServer = SessionStore.session?.altServer ?: ""
    }
    fun run(action: suspend () -> Unit) {
        working = true
        scope.launch {
            try {
                action()
                community.refreshMe()
            } catch (e: Exception) {
                ToastCenter.error(e)
            } finally {
                working = false
            }
        }
    }
    val me = community.me
    val connected = when (me?.provider) {
        "spotify" -> if (me.spotifyConnected == true) "Spotify" else "Spotify (sign in needed)"
        "deezer" -> "Deezer" + (me.deezerName?.let { " · $it" } ?: "")
        else -> "Nothing"
    }
    Sheet(onDismiss = onDismiss, title = "Music Service", trailing = { TextAction("Done", bold = true, onClick = onDismiss) }, fullHeight = true) {
        Column(Modifier.verticalScroll(rememberScrollState()).imePadding().padding(bottom = 24.dp)) {
            GroupedSection(footer = "Your liked songs and playlists come into your library on this server, every night (and now, after connecting). Songs a friend already has are shared, not downloaded again.") {
                GroupedRow("Connected", value = connected, showDivider = false)
            }
            GroupedSection("Spotify") {
                GroupedRow(if (me?.spotifyConnected == true) "Reconnect Spotify" else "Connect Spotify", icon = Sym.link, showDivider = false) {
                    if (!working) run {
                        val name = SpotifyConnect.connect(context)
                        ToastCenter.show("Connected to $name", Sym.check)
                    }
                }
            }
            GroupedSection("Deezer", "Your profile must be public (Deezer → Settings → Privacy). Deezer is read only: what you change here doesn't go back to Deezer.") {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    AppTextField(deezer, { deezer = it }, "Deezer profile link", keyboard = KeyboardType.Uri)
                    AccentButton("Use This Profile", Modifier.fillMaxWidth(), filled = false, enabled = deezer.isNotBlank() && !working) {
                        run {
                            SonalexApi.send("/api/me/deezer", "PUT", mapOf("profile" to deezer), timeout = 30.0)
                            ToastCenter.show("Deezer profile connected", Sym.check)
                        }
                    }
                }
            }
            if (me?.provider != null && me.provider != "none") {
                GroupedSection(footer = "On, only your liked songs (and the liked tracks of your playlists) are kept, to save space. Off, your whole library comes in — every saved song and every playlist. Changing this re-syncs now.") {
                    GroupedRow("Only Liked Songs", trailing = {
                        Switch(onlyLiked, { value ->
                            onlyLiked = value
                            scope.launch {
                                community.setOnlyLiked(value)
                                ToastCenter.show(if (value) "Keeping only liked songs" else "Syncing your whole library…", Sym.sync)
                            }
                        }, colors = SwitchDefaults.colors(checkedTrackColor = Color(0xFF34C759)))
                    }, showDivider = false)
                }
                GroupedSection {
                    GroupedRow("Sync Now", icon = Sym.sync, showDivider = false) {
                        run {
                            SonalexApi.send("/api/me/sync", "POST")
                            ToastCenter.show("Sync started", Sym.sync)
                        }
                    }
                }
            }
            GroupedSection(footer = "Friends on this server see your profile, what you listen to and your favorites.") {
                GroupedRow("Show Me to Friends", trailing = {
                    Switch(visible, { value -> visible = value; scope.launch { community.setVisible(value) } },
                        colors = SwitchDefaults.colors(checkedTrackColor = Color(0xFF34C759)))
                }, showDivider = false)
            }
            GroupedSection("Fallback Address", "Used automatically when the main address can't be reached on a network that blocks it (some train or hotel Wi-Fi). Enter a direct address that still works there — usually your server's IP, e.g. http://123.45.67.89:8096. The app switches to it until you change network, then goes back on its own.") {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    AppTextField(altServer, { altServer = it }, "http://123.45.67.89:8096", keyboard = KeyboardType.Uri,
                        onDone = { SessionStore.setAltServer(altServer) })
                    AccentButton("Save Fallback Address", Modifier.fillMaxWidth(), filled = false,
                        enabled = altServer != (SessionStore.session?.altServer ?: "")) {
                        SessionStore.setAltServer(altServer)
                        ToastCenter.show("Fallback address saved", Sym.check)
                    }
                }
            }
        }
    }
}
