package com.alexgarin.sonalex.ui.screens

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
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
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.alexgarin.sonalex.core.AccessRequest
import com.alexgarin.sonalex.core.Community
import com.alexgarin.sonalex.core.Format
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.ServerFeatures
import com.alexgarin.sonalex.core.SocialSong
import com.alexgarin.sonalex.core.SocialUser
import com.alexgarin.sonalex.core.SonalexApi
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.ToastCenter
import com.alexgarin.sonalex.core.UserProfile
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.player.PlayerManager
import com.alexgarin.sonalex.ui.Accent
import com.alexgarin.sonalex.ui.AppRouter
import com.alexgarin.sonalex.ui.Artwork
import com.alexgarin.sonalex.ui.Avatar
import com.alexgarin.sonalex.ui.BarButton
import com.alexgarin.sonalex.ui.EmptyState
import com.alexgarin.sonalex.ui.Hairline
import com.alexgarin.sonalex.ui.LoadingView
import com.alexgarin.sonalex.ui.RootPage
import com.alexgarin.sonalex.ui.Route
import com.alexgarin.sonalex.ui.Shelf
import com.alexgarin.sonalex.ui.Spinner
import com.alexgarin.sonalex.ui.Theme
import com.alexgarin.sonalex.ui.Type
import com.alexgarin.sonalex.ui.avatarColor
import com.alexgarin.sonalex.ui.bold
import com.alexgarin.sonalex.ui.medium
import com.alexgarin.sonalex.ui.pressable
import com.alexgarin.sonalex.ui.rowClickable
import com.alexgarin.sonalex.ui.semibold
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/** On Home: only the friends listening right now (hidden when nobody is), with their song. */
@Composable
fun FriendsShelf() {
    // Who's listening changes all the time: keep it fresh while Home is on screen.
    LaunchedEffect(Unit) {
        while (true) {
            Community.refreshUsers()
            kotlinx.coroutines.delay(30_000)
        }
    }
    val listening = Community.friends.filter { it.nowPlaying != null }
    if (!ServerFeatures.accounts || listening.isEmpty()) return
    Box(Modifier.padding(top = 12.dp, bottom = 22.dp)) {
        Shelf("Listening Now", Route.Friends) {
            items(listening, key = { it.id }) { user ->
                Column(Modifier.width(92.dp).pressable { AppRouter.open(Route.Friend(user.id, user.name)) },
                    horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Box {
                        Avatar(user.name, 72.dp)
                        Box(Modifier.align(Alignment.BottomEnd).size(22.dp).clip(CircleShape).background(Accent), contentAlignment = Alignment.Center) {
                            Icon(Sym.waveform, null, tint = Color.White, modifier = Modifier.size(13.dp))
                        }
                    }
                    Text(user.name, style = Type.subheadline.medium(), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(user.nowPlaying?.title ?: " ", style = Type.caption, color = Theme.colors.secondaryLabel,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}

// MARK: - Friends

/** Everyone on the server: who's listening right now, their song of the moment, their week. */
@Composable
fun FriendsScreen() {
    var loaded by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        Community.refreshMe()
        Community.refreshUsers()
        Community.refreshRequests()
        loaded = true
    }
    RootPage("Friends", back = true, onRefresh = { Community.refreshUsers() }, trailing = {
        Community.me?.let { me ->
            // Your own profile and stats, one tap from the top-right.
            Box(Modifier.padding(horizontal = 8.dp).pressable { AppRouter.open(Route.Friend(me.id, me.name)) }) { Avatar(me.name, 30.dp) }
        }
    }) {
        if (Community.isAdmin && Community.requests.isNotEmpty()) item("requests") {
            Row(Modifier.fillMaxWidth().rowClickable { AppRouter.open(Route.AccessRequests) }.padding(20.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Sym.requests, null, tint = Accent)
                Spacer(Modifier.width(10.dp))
                Text("${Community.requests.size} waiting to join", style = Type.body, color = Accent, modifier = Modifier.weight(1f))
                Icon(Sym.chevronRight, null, tint = Theme.colors.tertiaryLabel)
            }
        }
        if (!loaded) item { LoadingView() }
        items(Community.users, key = { it.id }) { user -> FriendRow(user) }
        if (loaded && Community.users.size <= 1) item {
            Text("Nobody else on this server yet. Friends join from the app: “Create an Account”.", style = Type.footnote,
                color = Theme.colors.secondaryLabel, modifier = Modifier.padding(20.dp))
        }
    }
}

@Composable
private fun FriendRow(user: SocialUser) {
    Column(Modifier.fillMaxWidth().rowClickable { AppRouter.open(Route.Friend(user.id, user.name)) }) {
        Row(Modifier.padding(horizontal = 20.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Avatar(user.name)
            Spacer(Modifier.width(14.dp))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(if (user.isMe == true) "${user.name} (you)" else user.name, style = Type.headline)
                    if (user.admin == true) { Spacer(Modifier.width(6.dp)); Icon(Sym.crown, null, tint = Color(0xFFFF9500), modifier = Modifier.size(14.dp)) }
                }
                val now = user.nowPlaying
                val moment = user.moment
                when {
                    now != null -> IconLine(Sym.waveform, "${now.title ?: ""} — ${now.artist ?: ""}", Accent)
                    moment != null -> IconLine(Sym.flame, "${moment.title ?: ""} — ${moment.artist ?: ""}", Color(0xFFFF9500))
                    else -> Text("${Format.minutes(user.weekMinutes ?: 0)} this week", style = Type.subheadline, color = Theme.colors.secondaryLabel)
                }
            }
            Icon(Sym.chevronRight, null, tint = Theme.colors.tertiaryLabel)
        }
        Hairline(start = 78.dp)
    }
}

@Composable
private fun IconLine(icon: ImageVector, text: String, color: Color) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = color, modifier = Modifier.size(15.dp))
        Spacer(Modifier.width(5.dp))
        Text(text, style = Type.subheadline, color = color, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

// MARK: - Profile

@Composable
fun FriendProfileScreen(userId: String, name: String) {
    var profile by remember { mutableStateOf<UserProfile?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(userId) {
        try { profile = Community.profile(userId) } catch (e: Exception) { error = e.message }
    }
    RootPage(name, back = true) {
        val p = profile
        when {
            p != null -> item { ProfileContent(p) }
            error != null -> item { EmptyState("Profile Unavailable", Sym.personOff, error) }
            else -> item { LoadingView() }
        }
    }
}

@Composable
private fun ProfileContent(p: UserProfile) {
    val s = p.stats
    Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(26.dp)) {
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Avatar(p.name, 96.dp, Modifier.shadow(18.dp, CircleShape, ambientColor = avatarColor(p.name).copy(alpha = 0.4f), spotColor = avatarColor(p.name).copy(alpha = 0.4f)))
            Text(p.name, style = Type.title.bold())
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                p.provider?.takeIf { it != "none" }?.let {
                    Icon(Sym.library, null, tint = Theme.colors.secondaryLabel, modifier = Modifier.size(15.dp))
                    Text(it.replaceFirstChar { c -> c.uppercase() }, style = Type.subheadline, color = Theme.colors.secondaryLabel)
                }
                p.joinedAt?.let {
                    Text("Since ${SimpleDateFormat("MMMM yyyy", Locale.US).format(Date((it * 1000).toLong()))}", style = Type.subheadline, color = Theme.colors.secondaryLabel)
                }
            }
        }
        p.nowPlaying?.let { now -> Card("Listening Now", Sym.waveform, Accent) { SocialSongRow(now) } }
        p.moment?.let { m -> Card("Song of the Moment", Sym.flame, Color(0xFFFF9500)) { SocialSongRow(m) } }
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Tile(Format.minutes(s.periodMinutes), "listened in ${s.periodDays} days", Sym.headphones, Modifier.weight(1f))
                Tile("${s.periodPlays}", "songs played", Sym.playCircleOutline, Modifier.weight(1f))
            }
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Tile("${p.library}", "songs in the library", Sym.library, Modifier.weight(1f))
                Tile("${p.favorites}", "favorites", Sym.starFill, Modifier.weight(1f))
            }
        }
        if (s.byDay.any { it > 0 }) {
            Card("Last Two Weeks", Sym.chart, Accent) {
                BarChart(s.byDay, Modifier.fillMaxWidth().height(150.dp), labels = mapOf(0 to dayLabel(13), 7 to dayLabel(6), 13 to dayLabel(0)))
            }
            Card("When ${p.name} Listens", Sym.clock, Accent) {
                BarChart(s.byHour, Modifier.fillMaxWidth().height(110.dp), labels = listOf(0, 6, 12, 18, 23).associateWith { "$it" }, radius = 2f)
            }
        }
        if (s.topSongs.isNotEmpty()) Card("Top Songs", Sym.note, Accent) {
            s.topSongs.take(8).forEachIndexed { i, song ->
                SocialSongRow(song, song.plays?.let { "$it×" })
                if (i < minOf(s.topSongs.size, 8) - 1) Hairline()
            }
        }
        if (s.topArtists.isNotEmpty()) Card("Top Artists", Sym.mic, Accent) {
            s.topArtists.forEachIndexed { i, artist ->
                Row(Modifier.padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("${i + 1}", style = Type.headline, color = Theme.colors.secondaryLabel, modifier = Modifier.width(24.dp))
                    Text(artist.name, style = Type.body, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text("${artist.plays}×", style = Type.caption, color = Theme.colors.secondaryLabel)
                }
            }
        }
        if (s.recent.isNotEmpty()) Card("Lately", Sym.history, Accent) {
            s.recent.take(8).forEach { song -> SocialSongRow(song, song.at?.let { Format.relative(it) }) }
        }
        Text("${Format.minutes(s.minutes)} listened on Sonalex, ${s.plays} songs.", style = Type.footnote, color = Theme.colors.secondaryLabel,
            modifier = Modifier.fillMaxWidth(), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
    }
}

private fun dayLabel(daysAgo: Int): String {
    val c = Calendar.getInstance().apply { add(Calendar.DAY_OF_YEAR, -daysAgo) }
    return SimpleDateFormat("d MMM", Locale.US).format(c.time)
}

@Composable
private fun BarChart(values: List<Int>, modifier: Modifier, labels: Map<Int, String>, radius: Float = 4f) {
    val max = (values.maxOrNull() ?: 0).coerceAtLeast(1)
    val labelColor = Theme.colors.secondaryLabel
    Column(modifier) {
        Canvas(Modifier.fillMaxWidth().weight(1f)) {
            val n = values.size.coerceAtLeast(1)
            val slot = size.width / n
            val barW = slot * 0.7f
            values.forEachIndexed { i, v ->
                val h = size.height * v / max
                if (h <= 0f) return@forEachIndexed
                drawRoundRect(
                    Brush.verticalGradient(listOf(Accent, Accent.copy(alpha = 0.6f)), startY = size.height - h, endY = size.height),
                    Offset(i * slot + (slot - barW) / 2, size.height - h), Size(barW, h), CornerRadius(radius * density, radius * density),
                )
            }
        }
        Box(Modifier.fillMaxWidth().height(18.dp)) {
            androidx.compose.foundation.layout.BoxWithConstraints(Modifier.fillMaxWidth()) {
                val slot = maxWidth / values.size.coerceAtLeast(1)
                labels.forEach { (i, text) ->
                    Text(text, style = Type.caption2, color = labelColor, maxLines = 1,
                        modifier = Modifier.offset(x = (slot * i).coerceAtMost(maxWidth - 40.dp)).padding(top = 4.dp))
                }
            }
        }
    }
}

@Composable
private fun Tile(value: String, label: String, icon: ImageVector, modifier: Modifier = Modifier) {
    Column(modifier.clip(RoundedCornerShape(16.dp)).background(Theme.colors.secondaryGroupedBackground).padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Icon(icon, null, tint = Accent, modifier = Modifier.size(22.dp))
        Text(value, style = Type.title2.bold(), maxLines = 1)
        Text(label, style = Type.caption, color = Theme.colors.secondaryLabel)
    }
}

@Composable
private fun Card(title: String, icon: ImageVector, tint: Color, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(Theme.colors.secondaryGroupedBackground).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(icon, null, tint = tint, modifier = Modifier.size(17.dp))
            Spacer(Modifier.width(6.dp))
            Text(title, style = Type.subheadline.semibold(), color = tint)
        }
        content()
    }
}

/** A song of a friend; playing it plays the viewer's own copy when they have one, else the online one. */
@Composable
private fun SocialSongRow(song: SocialSong, detail: String? = null) {
    var working by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    fun act(use: (Item) -> Unit) {
        if (working) return
        working = true
        scope.launch {
            try {
                song.yourItemId?.let { id -> runCatching { JellyfinClient.item(id) }.getOrNull() }?.let { use(it); return@launch }
                if (!ServerFeatures.online) {
                    ToastCenter.show("“${song.title ?: "This song"}” isn't in your library", Sym.error)
                    return@launch
                }
                val query = listOfNotNull(song.title, song.artist).joinToString(" ")
                val track = runCatching { SonalexApi.search(query) }.getOrNull()?.tracks?.firstOrNull()
                if (track != null) use(track.item) else ToastCenter.show("Couldn't find “${song.title ?: ""}” online", Sym.search)
            } finally {
                working = false
            }
        }
    }
    Row(
        Modifier.fillMaxWidth().pressable(scale = 0.99f, onLongClick = { act { com.alexgarin.sonalex.ui.showMenu(it) } }) {
            act { PlayerManager.play(listOf(it), autoplay = it.isExternal) }
        }.padding(vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Artwork(song.artworkUrl, Modifier.size(46.dp), cornerRadius = 6.dp, points = 46f)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(song.title ?: "", style = Type.body, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(song.artist ?: "", style = Type.subheadline, color = Theme.colors.secondaryLabel, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (detail != null) { Text(detail, style = Type.caption, color = Theme.colors.secondaryLabel); Spacer(Modifier.width(8.dp)) }
        if (working) Spinner(size = 16.dp)
        // Filled when the viewer already has the song; outlined when it would stream from the catalog.
        else Icon(if (song.yourItemId != null) Sym.playCircle else Sym.playCircleOutline, null, tint = Accent, modifier = Modifier.size(24.dp))
    }
}

// MARK: - Access requests (server's owner)

@Composable
fun AccessRequestsScreen() {
    var working by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(Unit) { Community.refreshRequests() }
    fun decide(request: AccessRequest, accept: Boolean) {
        working = request.id
        scope.launch {
            try {
                if (accept) Community.approve(request) else Community.deny(request)
            } catch (e: Exception) {
                ToastCenter.error(e)
            } finally {
                working = null
            }
        }
    }
    RootPage("Access Requests", back = true, onRefresh = { Community.refreshRequests() }) {
        if (Community.requests.isEmpty()) item {
            EmptyState("No Requests", Sym.requests, "When friends create an account from the app, they show up here (and you get a notification).")
        }
        items(Community.requests, key = { it.id }) { request ->
            Column {
                Row(Modifier.padding(horizontal = 20.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Avatar(request.name)
                    Spacer(Modifier.width(14.dp))
                    Column(Modifier.weight(1f)) {
                        Text(request.name, style = Type.headline)
                        Text(listOfNotNull(if (request.provider == "none") "No music service" else request.provider.replaceFirstChar { it.uppercase() },
                            request.deezer?.name, Format.relative(request.createdAt)).joinToString(" · "),
                            style = Type.caption, color = Theme.colors.secondaryLabel)
                    }
                    if (working == request.id) Spinner()
                    else {
                        Box(Modifier.size(36.dp).clip(CircleShape).background(Color(0xFFFF3B30).copy(alpha = 0.15f)).pressable { decide(request, false) },
                            contentAlignment = Alignment.Center) { Icon(Sym.close, "Deny", tint = Color(0xFFFF3B30), modifier = Modifier.size(20.dp)) }
                        Spacer(Modifier.width(10.dp))
                        Box(Modifier.size(36.dp).clip(CircleShape).background(Accent).pressable { decide(request, true) },
                            contentAlignment = Alignment.Center) { Icon(Sym.check, "Accept", tint = Color.White, modifier = Modifier.size(20.dp)) }
                    }
                }
                Hairline(start = 78.dp)
            }
        }
    }
}
