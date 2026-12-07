@file:OptIn(UnstableApi::class)

package com.alexgarin.sonalex.player

import android.app.PendingIntent
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.CommandButton
import androidx.media3.session.DefaultMediaNotificationProvider
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaLibraryService
import androidx.media3.session.MediaSession
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionResult
import com.alexgarin.sonalex.R
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.FavoritesStore
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.SessionStore
import com.alexgarin.sonalex.core.displayTitle
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture
import kotlinx.coroutines.launch

/**
 * The media session: notification, lock screen, headphones / Bluetooth buttons and Android Auto.
 * Its player is the app's ExoPlayer, wrapped so every action goes through PlayerManager (queue
 * logic, Connect forwarding) instead of straight to ExoPlayer.
 */
class PlaybackService : MediaLibraryService() {
    private var session: MediaLibrarySession? = null

    override fun onCreate() {
        super.onCreate()
        PlayerManager.init()
        val open = PendingIntent.getActivity(this, 0, PlayerManager.openIntent(),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val s = MediaLibrarySession.Builder(this, SessionPlayer(PlayerManager.exo), LibraryCallback())
            .setSessionActivity(open)
            .build()
        session = s
        instance = this
        setMediaNotificationProvider(DefaultMediaNotificationProvider.Builder(this).build().apply {
            setSmallIcon(R.drawable.ic_stat_sonalex)
        })
        updateLayout()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaLibrarySession? = session

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Swiped away while paused: nothing to keep alive.
        if (!PlayerManager.isPlaying) {
            PlayerManager.persist()
            stopSelf()
        }
    }

    override fun onDestroy() {
        instance = null
        session?.release()  // the player itself belongs to PlayerManager
        session = null
        super.onDestroy()
    }

    /** The favourite button on the notification / Android Auto follows the current song. */
    fun updateLayout() {
        val s = session ?: return
        val fav = PlayerManager.isCurrentFavorite()
        val button = CommandButton.Builder()
            .setDisplayName(if (fav) "Remove from Favorites" else "Add to Favorites")
            .setIconResId(if (fav) R.drawable.ic_star_filled else R.drawable.ic_star_outline)
            .setSessionCommand(FAVORITE)
            .build()
        val shuffleButton = CommandButton.Builder()
            .setDisplayName("Shuffle")
            .setIconResId(if (PlayerManager.shuffle) R.drawable.ic_shuffle_on else R.drawable.ic_shuffle)
            .setSessionCommand(SHUFFLE)
            .build()
        s.setCustomLayout(ImmutableList.of(button, shuffleButton))
    }

    companion object {
        private val FAVORITE = SessionCommand("sonalex.FAVORITE", Bundle.EMPTY)
        private val SHUFFLE = SessionCommand("sonalex.SHUFFLE", Bundle.EMPTY)
        private var instance: PlaybackService? = null

        /** Current song / favourite / shuffle changed. */
        fun refresh() {
            instance?.updateLayout()
        }

        /** Make sure the service runs (it then goes to the foreground on its own while playing). */
        fun ensureStarted() {
            if (instance != null) return
            runCatching { App.context.startService(Intent(App.context, PlaybackService::class.java)) }
        }
    }

    // MARK: - Player seen by the session

    private class SessionPlayer(exo: ExoPlayer) : ForwardingPlayer(exo) {
        override fun play() = PlayerManager.play()
        override fun pause() = PlayerManager.pause()
        override fun setPlayWhenReady(playWhenReady: Boolean) = if (playWhenReady) PlayerManager.play() else PlayerManager.pause()
        override fun prepare() {
            if (PlayerManager.queue.isNotEmpty() && PlayerManager.exo.playbackState == Player.STATE_IDLE) super.prepare()
        }
        override fun seekToNext() = PlayerManager.next()
        override fun seekToNextMediaItem() = PlayerManager.next()
        override fun seekToPrevious() = PlayerManager.previous()
        override fun seekToPreviousMediaItem() = PlayerManager.previous()
        override fun seekTo(positionMs: Long) = PlayerManager.seek(positionMs / 1000.0)
        override fun seekTo(mediaItemIndex: Int, positionMs: Long) {
            val entry = PlayerManager.queue.getOrNull(mediaItemIndex) ?: return
            if (mediaItemIndex == PlayerManager.index) PlayerManager.seek(positionMs / 1000.0) else PlayerManager.jump(entry.id)
        }
        override fun seekToDefaultPosition(mediaItemIndex: Int) = seekTo(mediaItemIndex, 0)
        override fun setShuffleModeEnabled(shuffleModeEnabled: Boolean) {
            if (shuffleModeEnabled != PlayerManager.shuffle) PlayerManager.toggleShuffle()
        }
        override fun getShuffleModeEnabled(): Boolean = PlayerManager.shuffle
        override fun setRepeatMode(repeatMode: Int) = PlayerManager.setRepeat(when (repeatMode) {
            Player.REPEAT_MODE_ONE -> RepeatMode.ONE
            Player.REPEAT_MODE_ALL -> RepeatMode.ALL
            else -> RepeatMode.OFF
        })
        override fun stop() = PlayerManager.pause()
        // The queue only changes through PlayerManager (Android Auto picks go through onSetMediaItems).
        override fun setMediaItems(mediaItems: MutableList<MediaItem>) {}
        override fun setMediaItems(mediaItems: MutableList<MediaItem>, resetPosition: Boolean) {}
        override fun setMediaItems(mediaItems: MutableList<MediaItem>, startIndex: Int, startPositionMs: Long) {}
        override fun setMediaItem(mediaItem: MediaItem) {}
        override fun addMediaItems(mediaItems: MutableList<MediaItem>) {}
        override fun addMediaItems(index: Int, mediaItems: MutableList<MediaItem>) {}
    }

    // MARK: - Session callback (commands + Android Auto library)

    private inner class LibraryCallback : MediaLibrarySession.Callback {
        override fun onConnect(session: MediaSession, controller: MediaSession.ControllerInfo): MediaSession.ConnectionResult {
            val commands = MediaSession.ConnectionResult.DEFAULT_SESSION_AND_LIBRARY_COMMANDS.buildUpon()
                .add(FAVORITE).add(SHUFFLE).build()
            return MediaSession.ConnectionResult.AcceptedResultBuilder(session).setAvailableSessionCommands(commands).build()
        }

        override fun onCustomCommand(session: MediaSession, controller: MediaSession.ControllerInfo,
                                     customCommand: SessionCommand, args: Bundle): ListenableFuture<SessionResult> {
            when (customCommand.customAction) {
                FAVORITE.customAction -> PlayerManager.current?.let { FavoritesStore.toggle(it) }
                SHUFFLE.customAction -> PlayerManager.toggleShuffle()
            }
            updateLayout()
            return Futures.immediateFuture(SessionResult(SessionResult.RESULT_SUCCESS))
        }

        override fun onGetLibraryRoot(session: MediaLibrarySession, browser: MediaSession.ControllerInfo,
                                      params: LibraryParams?): ListenableFuture<LibraryResult<MediaItem>> =
            Futures.immediateFuture(LibraryResult.ofItem(folder(ROOT, "Sonalex"), params))

        override fun onGetItem(session: MediaLibrarySession, browser: MediaSession.ControllerInfo,
                               mediaId: String): ListenableFuture<LibraryResult<MediaItem>> =
            Futures.immediateFuture(LibraryResult.ofItem(folder(mediaId, mediaId), null))

        override fun onGetChildren(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, parentId: String,
                                   page: Int, pageSize: Int, params: LibraryParams?): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> {
            val future = SettableFuture.create<LibraryResult<ImmutableList<MediaItem>>>()
            App.scope.launch {
                val children = runCatching { AutoLibrary.children(parentId) }.getOrDefault(emptyList())
                val from = (page * pageSize).coerceAtMost(children.size)
                val to = if (pageSize <= 0) children.size else (from + pageSize).coerceAtMost(children.size)
                future.set(LibraryResult.ofItemList(ImmutableList.copyOf(children.subList(from, to)), params))
            }
            return future
        }

        override fun onSetMediaItems(mediaSession: MediaSession, controller: MediaSession.ControllerInfo, mediaItems: MutableList<MediaItem>,
                                     startIndex: Int, startPositionMs: Long): ListenableFuture<MediaSession.MediaItemsWithStartPosition> {
            val future = SettableFuture.create<MediaSession.MediaItemsWithStartPosition>()
            App.scope.launch {
                val picked = mediaItems.getOrNull(startIndex.coerceAtLeast(0)) ?: mediaItems.firstOrNull()
                if (picked != null) runCatching { AutoLibrary.play(picked.mediaId) }
                val exo = PlayerManager.exo
                val items = (0 until exo.mediaItemCount).map { exo.getMediaItemAt(it) }
                future.set(MediaSession.MediaItemsWithStartPosition(items, PlayerManager.index, (PlayerManager.currentTime * 1000).toLong()))
            }
            return future
        }

        override fun onAddMediaItems(mediaSession: MediaSession, controller: MediaSession.ControllerInfo,
                                     mediaItems: MutableList<MediaItem>): ListenableFuture<MutableList<MediaItem>> {
            val future = SettableFuture.create<MutableList<MediaItem>>()
            App.scope.launch {
                mediaItems.firstOrNull()?.let { runCatching { AutoLibrary.play(it.mediaId) } }
                future.set(mediaItems)
            }
            return future
        }

        override fun onPlaybackResumption(mediaSession: MediaSession, controller: MediaSession.ControllerInfo):
            ListenableFuture<MediaSession.MediaItemsWithStartPosition> {
            val exo = PlayerManager.exo
            val items = (0 until exo.mediaItemCount).map { exo.getMediaItemAt(it) }
            return Futures.immediateFuture(MediaSession.MediaItemsWithStartPosition(items, PlayerManager.index,
                (PlayerManager.currentTime * 1000).toLong()))
        }
    }
}

// MARK: - Android Auto browse tree

internal const val ROOT = "root"

internal fun folder(id: String, title: String, artwork: String? = null, subtitle: String? = null): MediaItem =
    MediaItem.Builder().setMediaId(id).setMediaMetadata(
        MediaMetadata.Builder().setTitle(title).setSubtitle(subtitle).setArtworkUri(artwork?.let(Uri::parse))
            .setIsBrowsable(true).setIsPlayable(false).setMediaType(MediaMetadata.MEDIA_TYPE_FOLDER_MIXED).build(),
    ).build()

internal fun playable(id: String, item: Item): MediaItem =
    MediaItem.Builder().setMediaId(id).setMediaMetadata(
        MediaMetadata.Builder().setTitle(item.displayTitle).setArtist(item.artistLine).setAlbumTitle(item.album)
            .setArtworkUri(JellyfinClient.artUrl(item, 160f)?.let(Uri::parse))
            .setIsBrowsable(false).setIsPlayable(true).setMediaType(MediaMetadata.MEDIA_TYPE_MUSIC).build(),
    ).build()

/**
 * What Android Auto shows (the same tabs as CarPlay on iOS): recent albums, playlists, albums,
 * artists, favorites. Ids: "<kind>:<id>" for folders, "<container>|<songId>" for songs to play.
 */
internal object AutoLibrary {
    private val cache = HashMap<String, List<Item>>()

    suspend fun children(parentId: String): List<MediaItem> {
        if (SessionStore.session == null) return emptyList()
        val api = JellyfinClient
        return when {
            parentId == ROOT -> listOf(
                folder("recent", "Recently Played"), folder("playlists", "Playlists"), folder("albums", "Albums"),
                folder("artists", "Artists"), folder("favorites", "Favorites"),
            )
            parentId == "recent" -> {
                val played = api.items(mapOf("IncludeItemTypes" to "Audio", "SortBy" to "DatePlayed", "SortOrder" to "Descending",
                    "Filters" to "IsPlayed", "Limit" to "200"))
                val seen = HashSet<String>()
                played.mapNotNull { it.albumStub?.takeIf { a -> seen.add(a.id) } }.take(30)
                    .map { folder("al:${it.id}", it.title, api.artUrl(it, 160f), it.albumArtistLine) }
            }
            parentId == "playlists" -> RecentSources.sorted(api.items(mapOf("IncludeItemTypes" to "Playlist", "SortBy" to "SortName")))
                .map { folder("pl:${it.id}", it.displayTitle, api.artUrl(it, 160f)) }
            parentId == "albums" -> api.items(mapOf("IncludeItemTypes" to "MusicAlbum", "SortBy" to "DateCreated,SortName",
                "SortOrder" to "Descending", "Limit" to "200"))
                .map { folder("al:${it.id}", it.title, api.artUrl(it, 160f), it.albumArtistLine) }
            parentId == "artists" -> api.albumArtists(mapOf("Limit" to "300"))
                .map { folder("ar:${it.id}", it.title, api.artUrl(it, 160f)) }
            parentId == "favorites" -> songs(parentId).map { playable("favorites|${it.id}", it) }
            parentId.startsWith("ar:") -> api.items(mapOf("AlbumArtistIds" to parentId.removePrefix("ar:"), "IncludeItemTypes" to "MusicAlbum",
                "SortBy" to "ProductionYear,SortName", "SortOrder" to "Descending"))
                .map { folder("al:${it.id}", it.title, api.artUrl(it, 160f), it.year?.toString()) }
            parentId.startsWith("al:") || parentId.startsWith("pl:") -> songs(parentId).map { playable("$parentId|${it.id}", it) }
            else -> emptyList()
        }
    }

    private suspend fun songs(container: String): List<Item> {
        val api = JellyfinClient
        val list = when {
            container == "favorites" -> api.items(mapOf("IncludeItemTypes" to "Audio", "Filters" to "IsFavorite",
                "SortBy" to "DateCreated,SortName", "SortOrder" to "Descending"), cacheable = false)
            container.startsWith("al:") -> api.albumTracks(container.removePrefix("al:"))
            container.startsWith("pl:") -> api.playlistTracks(container.removePrefix("pl:")).reversed()
            else -> emptyList()
        }
        cache[container] = list
        return list
    }

    /** A song picked in the car: its list plays from it. */
    suspend fun play(mediaId: String) {
        val (container, songId) = mediaId.split("|").let { if (it.size == 2) it[0] to it[1] else return }
        val list = cache[container] ?: songs(container)
        val start = list.indexOfFirst { it.id == songId }.coerceAtLeast(0)
        val sourceId = when {
            container.startsWith("al:") -> "album:${container.removePrefix("al:")}"
            container.startsWith("pl:") -> "playlist:${container.removePrefix("pl:")}"
            else -> null
        }
        PlayerManager.play(list, startAt = start, source = if (container == "favorites") "Favorites" else null, sourceId = sourceId)
    }
}
