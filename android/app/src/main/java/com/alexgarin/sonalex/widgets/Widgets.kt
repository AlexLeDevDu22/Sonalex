package com.alexgarin.sonalex.widgets

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.drawable.BitmapDrawable
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import coil.imageLoader
import coil.request.ImageRequest
import coil.request.SuccessResult
import com.alexgarin.sonalex.MainActivity
import com.alexgarin.sonalex.R
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.AppJson
import com.alexgarin.sonalex.core.FavoritesStore
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.OnlineArtist
import com.alexgarin.sonalex.core.ServerFeatures
import com.alexgarin.sonalex.core.SessionStore
import com.alexgarin.sonalex.core.SonalexApi
import com.alexgarin.sonalex.player.ConnectManager
import com.alexgarin.sonalex.player.MomentFavorite
import com.alexgarin.sonalex.player.PlaybackService
import com.alexgarin.sonalex.player.PlayerManager
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import java.io.File
import kotlin.math.abs

// Home Screen widgets, the same as the iOS app's: Now Playing, Song of the Moment, On Repeat, Artist
// of the Day. The pictures (cover, dissolved backdrop, ranks) are painted by WidgetPainter at the
// widget's exact size; texts and buttons are normal views on top.

class NowPlayingWidget : SonalexWidget()
class MomentWidget : SonalexWidget()
class OnRepeatWidget : SonalexWidget()
class ArtistWidget : SonalexWidget()

abstract class SonalexWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) = redraw(ids)
    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) = redraw(intArrayOf(id))
    override fun onDeleted(context: Context, ids: IntArray) = Widgets.countInstalled()

    private fun redraw(ids: IntArray) {
        Widgets.countInstalled()
        val pending = goAsync()
        App.scope.launch {
            try {
                Widgets.draw(this@SonalexWidget::class.java, ids)
            } finally {
                runCatching { pending.finish() }
            }
        }
        Widgets.refreshHome()
    }
}

/** A tap on a widget's button: goes to the player, without opening the app. */
class WidgetButtons : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val command = intent.getStringExtra("command") ?: return
        val pending = goAsync()
        App.scope.launch {
            try {
                Widgets.run(command)
            } finally {
                runCatching { pending.finish() }
            }
        }
    }
}

object Widgets {
    const val OPEN_ARTIST = "com.alexgarin.sonalex.ARTIST"

    @Serializable private data class Song(val item: Item, val plays: Int = 0)
    @Serializable private data class Home(
        val moment: Song? = null, val top: List<Song> = emptyList(), val days: Int = 7, val artist: OnlineArtist? = null,
    )
    @Serializable private data class TopSong(val itemId: String, val plays: Int = 0)
    @Serializable private data class Top(val days: Int = 7, val songs: List<TopSong> = emptyList(), val moment: TopSong? = null)

    private val manager: AppWidgetManager? by lazy { AppWidgetManager.getInstance(App.context) }
    private val file by lazy { File(App.context.filesDir, "widgets.json") }
    private var home: Home? = null

    private suspend fun home(): Home = home ?: withContext(Dispatchers.IO) {
        runCatching { AppJson.decodeFromString(Home.serializer(), file.readText()) }.getOrNull() ?: Home()
    }.also { home = it }

    // MARK: - What's on the Home Screen

    private var nowIds: IntArray? = null
    private var anyInstalled = false

    private fun ids(kind: Class<*>): IntArray =
        runCatching { manager?.getAppWidgetIds(ComponentName(App.context, kind)) }.getOrNull() ?: IntArray(0)

    fun countInstalled() {
        nowIds = ids(NowPlayingWidget::class.java)
        anyInstalled = listOf(NowPlayingWidget::class.java, MomentWidget::class.java, OnRepeatWidget::class.java, ArtistWidget::class.java)
            .any { ids(it).isNotEmpty() }
    }

    // MARK: - Now playing

    private data class Signature(val id: String?, val playing: Boolean, val favorite: Boolean, val device: String?, val art: String?)

    private var drawn: Signature? = null
    private var progressAt = 0L
    private var progressShown = -1

    private fun signature(): Signature {
        val track = PlayerManager.current
        return Signature(track?.id, PlayerManager.isPlaying, PlayerManager.isCurrentFavorite(),
            if (ConnectManager.isRemote) ConnectManager.activeDevice?.name else null, JellyfinClient.artUrl(track, 200f))
    }

    private fun progress(): Int {
        val d = PlayerManager.duration
        return if (d > 0) (PlayerManager.currentTime / d * 1000).toInt().coerceIn(0, 1000) else 0
    }

    /** Every second while the app lives: redraws only what changed; the bar moves every 5 seconds. */
    fun tick() {
        val ids = nowIds ?: run { countInstalled(); nowIds } ?: return
        if (ids.isEmpty()) return
        val now = signature()
        if (now != drawn) {
            val newSong = now.id != drawn?.id
            drawn = now
            App.scope.launch { draw(NowPlayingWidget::class.java, ids) }
            if (newSong) refreshHome()
            return
        }
        val t = System.currentTimeMillis()
        val p = progress()
        if (now.id == null || t - progressAt < 5_000 || abs(p - progressShown) < 3) return
        progressAt = t
        progressShown = p
        for (id in ids) {
            val views = RemoteViews(App.context.packageName, nowLayout(size(id)))
            views.setProgressBar(R.id.w_progress, 1000, p, false)
            runCatching { manager?.partiallyUpdateAppWidget(id, views) }
        }
    }

    // MARK: - Moment, On Repeat, artist of the day

    private var homeJob: Job? = null
    private var homeAt = 0L

    /** At most every 15 minutes (`force`: when the app opens). */
    fun refreshHome(force: Boolean = false) {
        if (SessionStore.session == null || homeJob?.isActive == true) return
        if (!anyInstalled) countInstalled()
        if (!anyInstalled) return
        val now = System.currentTimeMillis()
        if (now - homeAt < if (force) 60_000 else 900_000) return
        homeAt = now
        homeJob = App.scope.launch { loadHome() }
    }

    private suspend fun <T> attempt(block: suspend () -> T): T? = try {
        block()
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        null
    }

    private suspend fun loadHome() {
        val user = SessionStore.session?.userId
        val old = home()
        var next = old
        // Every device's listening when the server knows it, else what was played on this one.
        val top = if (ServerFeatures.accounts) attempt { SonalexApi.fetch<Top>("/api/me/top") } else null
        val local = MomentFavorite.current?.let { Song(it, MomentFavorite.weekCount) }
        if (top == null) {
            next = next.copy(moment = local, top = MomentFavorite.top(5).map { Song(it.first, it.second) }, days = 7)
        } else {
            val wanted = (top.songs.map { it.itemId } + listOfNotNull(top.moment?.itemId)).distinct()
            val items = if (wanted.isEmpty()) emptyList() else attempt { JellyfinClient.items(mapOf("Ids" to wanted.joinToString(","))) }
            if (items != null) {
                val byId = items.associateBy { plain(it.id) }
                next = next.copy(
                    top = top.songs.mapNotNull { s -> byId[plain(s.itemId)]?.let { Song(it, s.plays) } }.take(5), days = top.days,
                    moment = top.moment?.let { m -> byId[plain(m.itemId)]?.let { Song(it, m.plays) } } ?: local,
                )
            }
        }
        if (ServerFeatures.online) attempt { SonalexApi.daily().artist }?.let { next = next.copy(artist = it) }
        // Signed out (or someone else signed in) while it loaded: not theirs to show.
        if (user == null || SessionStore.session?.userId != user) return
        home = next
        if (next == old) return
        withContext(Dispatchers.IO) { runCatching { file.writeText(AppJson.encodeToString(Home.serializer(), next)) } }
        drawHome()
    }

    /** Jellyfin ids come with or without dashes. */
    private fun plain(id: String) = id.replace("-", "").lowercase()

    private suspend fun drawHome() {
        for (kind in listOf(MomentWidget::class.java, OnRepeatWidget::class.java, ArtistWidget::class.java)) draw(kind, ids(kind))
    }

    /** Signed out: nothing of the account stays in the widgets. */
    fun reset() {
        homeJob?.cancel()
        homeAt = 0
        home = Home()
        file.delete()
        App.scope.launch {
            draw(NowPlayingWidget::class.java, ids(NowPlayingWidget::class.java))
            drawHome()
        }
    }

    // MARK: - Buttons

    suspend fun run(command: String) {
        if (SessionStore.session == null) return
        val player = PlayerManager
        // The app may have been started just for this: the playback service has to be there (it goes
        // to the foreground by itself when the music starts).
        val controller = MediaController.Builder(App.context, SessionToken(App.context, ComponentName(App.context, PlaybackService::class.java))).buildAsync()
        try {
            for (i in 0 until 20) { if (controller.isDone) break; delay(100) }
            val wasPlaying = player.isPlaying
            val before = player.current?.id
            var done: () -> Boolean = { true }
            val index = command.substringAfter("top:", "").toIntOrNull()
            when {
                command == "playpause" -> { player.togglePlayPause(); done = { player.isPlaying != wasPlaying } }
                command == "next" -> { player.next(); done = { player.current?.id != before } }
                command == "previous" -> player.previous()
                command == "favorite" -> player.current?.let(FavoritesStore::toggle)
                command == "moment" -> {
                    val song = home().moment ?: return
                    start(listOf(song.item), 0, "Your Song of the Moment")
                    done = { player.isPlaying }
                }
                index != null -> {
                    val songs = home().top.map { it.item }
                    if (index !in songs.indices) return
                    start(songs, index, "On Repeat")
                    done = { player.isPlaying }
                }
                command == "artist" -> {
                    val artist = home().artist ?: return
                    val tracks = attempt { SonalexApi.artistTracks(artist.id) }
                    if (tracks.isNullOrEmpty()) return
                    player.play(tracks.take(60).map { it.item }, shuffle = false, source = artist.name)
                    done = { player.isPlaying }
                }
                else -> return
            }
            for (i in 0 until 50) { delay(100); if (done()) break }
            tick()
        } finally {
            MediaController.releaseFuture(controller)
        }
    }

    private fun start(songs: List<Item>, index: Int, source: String) {
        // Already the current song: go on with it (the button shows "play", it never pauses).
        if (PlayerManager.current?.id == songs[index].id) {
            if (!PlayerManager.isPlaying) PlayerManager.play()
            return
        }
        PlayerManager.play(songs, startAt = index, shuffle = false, source = source, autoplay = true)
    }

    private fun button(command: String): PendingIntent {
        val intent = Intent(App.context, WidgetButtons::class.java).putExtra("command", command)
            .setData(Uri.parse("sonalex-widget:$command")).addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
        return PendingIntent.getBroadcast(App.context, 0, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    private fun page(intent: Intent, code: Int): PendingIntent =
        PendingIntent.getActivity(App.context, code, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    private val homePage: Intent
        get() = Intent(App.context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)

    // MARK: - Drawing

    /** In dp, portrait. */
    private fun size(id: Int): WidgetSize {
        val o = runCatching { manager?.getAppWidgetOptions(id) }.getOrNull()
        val w = o?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH) ?: 0
        val h = o?.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT) ?: 0
        return WidgetSize(if (w > 0) w else 320, if (h > 0) h else 150)
    }

    private fun nowLayout(s: WidgetSize) = when {
        s.small -> R.layout.widget_now_small
        s.large -> R.layout.widget_now_large
        else -> R.layout.widget_now_medium
    }

    suspend fun draw(kind: Class<*>, ids: IntArray) {
        for (id in ids) {
            val s = size(id)
            val views = attempt {
                when (kind) {
                    NowPlayingWidget::class.java -> nowPlaying(s)
                    MomentWidget::class.java -> moment(s)
                    OnRepeatWidget::class.java -> onRepeat(s)
                    else -> artist(s)
                }
            } ?: continue
            runCatching { manager?.updateAppWidget(id, views) }
        }
    }

    private fun views(layout: Int) = RemoteViews(App.context.packageName, layout)

    private fun empty(title: String, detail: String) = views(R.layout.widget_empty).apply {
        setTextViewText(R.id.w_title, title)
        setTextViewText(R.id.w_artist, detail)
        setOnClickPendingIntent(R.id.w_root, page(homePage, 1))
    }

    private suspend fun cover(url: String?): Bitmap? {
        url ?: return null
        val request = ImageRequest.Builder(App.context).data(url).allowHardware(false).size(600).build()
        val result = App.context.imageLoader.execute(request) as? SuccessResult ?: return null
        return (result.drawable as? BitmapDrawable)?.bitmap
    }

    private suspend fun cover(item: Item?) = cover(JellyfinClient.artUrl(item, 200f))

    private suspend fun paint(block: () -> Bitmap): Bitmap = withContext(Dispatchers.Default) { block() }

    private fun RemoteViews.leftPadding(left: Int, other: Int) {
        val d = App.context.resources.displayMetrics.density
        fun px(v: Int) = (v * d).toInt()
        setViewPadding(R.id.w_content, px(left), px(other), px(other), px(other))
    }

    private suspend fun nowPlaying(s: WidgetSize): RemoteViews {
        val track = PlayerManager.current ?: return empty("Nothing playing", "Pick a song in Sonalex and it shows up here.")
        val art = cover(track)
        val back = paint {
            when {
                s.small -> WidgetPainter.full(s, art)
                s.large -> WidgetPainter.top(s, art, 0.68f)
                else -> WidgetPainter.side(s, art)
            }
        }
        val favorite = FavoritesStore.isFavorite(track)
        val device = if (ConnectManager.isRemote) ConnectManager.activeDevice?.name else null
        val tint = WidgetPainter.tint(art)
        return views(nowLayout(s)).apply {
            setImageViewBitmap(R.id.w_back, back)
            setTextViewText(R.id.w_title, track.title)
            setTextViewText(R.id.w_artist, track.artistLine)
            setImageViewResource(R.id.w_play, if (PlayerManager.isPlaying) R.drawable.ic_widget_pause else R.drawable.ic_widget_play)
            setContentDescription(R.id.w_play, if (PlayerManager.isPlaying) "Pause" else "Play")
            setProgressBar(R.id.w_progress, 1000, progress(), false)
            setOnClickPendingIntent(R.id.w_play, button("playpause"))
            if (!s.small) {
                setViewVisibility(R.id.w_device, if (device == null) View.GONE else View.VISIBLE)
                if (device != null) {
                    setTextViewText(R.id.w_device, if (s.large) "Playing on $device" else device)
                    setTextColor(R.id.w_device, tint)
                }
                setImageViewResource(R.id.w_star, if (favorite) R.drawable.ic_star_filled else R.drawable.ic_star_outline)
                setInt(R.id.w_star, "setColorFilter", if (favorite) tint else 0xC0FFFFFF.toInt())
                setContentDescription(R.id.w_star, if (favorite) "Remove from Favorites" else "Add to Favorites")
                setOnClickPendingIntent(R.id.w_star, button("favorite"))
                setOnClickPendingIntent(R.id.w_previous, button("previous"))
                setOnClickPendingIntent(R.id.w_next, button("next"))
                if (!s.large) leftPadding(WidgetPainter.sideWidth(s) + 32, s.pad)
            }
            setOnClickPendingIntent(R.id.w_root, page(PlayerManager.openIntent(), 0))
        }
    }

    private suspend fun moment(s: WidgetSize): RemoteViews {
        val song = home().moment ?: return empty("Song of the Moment", "Listen a little: your favorite of the week lands here.")
        val art = cover(song.item)
        val medium = !s.small && s.w >= 270
        val back = paint { if (medium) WidgetPainter.vinyl(s, art) else WidgetPainter.full(s, art) }
        return views(if (medium) R.layout.widget_moment_medium else R.layout.widget_moment_small).apply {
            setImageViewBitmap(R.id.w_back, back)
            setViewVisibility(R.id.w_plays, if (s.h < 130) View.GONE else View.VISIBLE)
            setTextViewText(R.id.w_plays, if (song.plays > 0) "${song.plays} this week" else "Of the moment")
            setTextViewText(R.id.w_title, song.item.title)
            setTextViewText(R.id.w_artist, song.item.artistLine)
            setOnClickPendingIntent(R.id.w_play, button("moment"))
            setOnClickPendingIntent(R.id.w_root, page(homePage, 1))
            if (medium) leftPadding((WidgetPainter.vinylSide(s) * 1.37f).toInt() + 30, s.pad)
        }
    }

    private val rows = intArrayOf(R.id.w_item0, R.id.w_item1, R.id.w_item2, R.id.w_item3, R.id.w_item4)
    private val titles = intArrayOf(R.id.w_title0, R.id.w_title1, R.id.w_title2, R.id.w_title3, R.id.w_title4)
    private val artists = intArrayOf(R.id.w_artist0, R.id.w_artist1, R.id.w_artist2, R.id.w_artist3, R.id.w_artist4)
    private val counts = intArrayOf(0, R.id.w_count1, R.id.w_count2, R.id.w_count3, R.id.w_count4)

    private suspend fun onRepeat(s: WidgetSize): RemoteViews {
        val h = home()
        if (h.top.isEmpty()) return empty("On Repeat", "The songs you play the most will line up here.")
        val large = s.listed > 0
        val shown = if (large) s.listed + 1 else 4
        val songs = h.top.take(shown)
        val arts = songs.map { cover(it.item) }
        val back = paint { if (large) WidgetPainter.ranking(s, arts) else WidgetPainter.shelf(s, arts) }
        return views(if (large) R.layout.widget_repeat_large else R.layout.widget_repeat_medium).apply {
            setImageViewBitmap(R.id.w_back, back)
            setTextViewText(R.id.w_days, if (h.days == 7) "This week" else "This month")
            if (large) for (i in shown until rows.size) setViewVisibility(rows[i], View.GONE)
            for (i in 0 until shown) {
                val song = songs.getOrNull(i)
                setViewVisibility(rows[i], if (song == null) View.INVISIBLE else View.VISIBLE)
                if (song == null) continue
                setTextViewText(titles[i], song.item.title)
                setTextViewText(artists[i], if (large && i == 0 && song.plays > 1) "${song.item.artistLine} · ${song.plays} plays" else song.item.artistLine)
                if (large && i > 0) setTextViewText(counts[i], "${song.plays}")
                setOnClickPendingIntent(rows[i], button("top:$i"))
            }
            if (large) setOnClickPendingIntent(R.id.w_play, button("top:0"))
            setOnClickPendingIntent(R.id.w_root, page(homePage, 1))
        }
    }

    private suspend fun artist(s: WidgetSize): RemoteViews {
        val a = home().artist ?: return empty("Artist of the Day", "Open Sonalex to meet today's artist.")
        val art = cover(a.image)
        val medium = !s.small && s.w >= 250
        val back = paint { if (medium) WidgetPainter.portrait(s, art) else WidgetPainter.full(s, art) }
        return views(if (medium) R.layout.widget_artist_medium else R.layout.widget_artist_small).apply {
            setImageViewBitmap(R.id.w_back, back)
            setTextViewText(R.id.w_title, a.name)
            if (medium) {
                setTextViewText(R.id.w_artist, a.genres?.firstOrNull()?.replaceFirstChar { it.uppercase() } ?: "")
                setOnClickPendingIntent(R.id.w_play, button("artist"))
                leftPadding((s.w * 0.53f).toInt(), 18)
            }
            val open = homePage.setAction(OPEN_ARTIST).putExtra("id", a.id).putExtra("name", a.name)
            setOnClickPendingIntent(R.id.w_root, page(open, 2))
        }
    }
}
