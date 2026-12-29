package com.alexgarin.sonalex

import android.Manifest
import android.content.ComponentName
import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.lifecycle.lifecycleScope
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.alexgarin.sonalex.core.PlaylistStore
import com.alexgarin.sonalex.core.Community
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.Notifier
import com.alexgarin.sonalex.core.PlaylistNames
import com.alexgarin.sonalex.core.PlaylistSharing
import com.alexgarin.sonalex.core.ServerFeatures
import com.alexgarin.sonalex.core.SessionStore
import com.alexgarin.sonalex.core.SocialReporter
import com.alexgarin.sonalex.core.SpotifyConnect
import com.alexgarin.sonalex.player.ConnectManager
import com.alexgarin.sonalex.player.Connectivity
import com.alexgarin.sonalex.player.OfflineStore
import com.alexgarin.sonalex.player.PlaybackService
import com.alexgarin.sonalex.player.PlayerManager
import com.alexgarin.sonalex.ui.AppRouter
import com.alexgarin.sonalex.ui.MainScaffold
import com.alexgarin.sonalex.ui.Route
import com.alexgarin.sonalex.ui.SonalexTheme
import com.alexgarin.sonalex.ui.screens.LoginScreen
import com.alexgarin.sonalex.widgets.Widgets
import com.google.common.util.concurrent.ListenableFuture
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private var controller: ListenableFuture<MediaController>? = null

    private val notificationPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) {}

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 29) window.isNavigationBarContrastEnforced = false
        handle(intent)
        setContent {
            SonalexTheme { Root() }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    private fun handle(intent: Intent?) {
        intent ?: return
        if (intent.action == "com.alexgarin.sonalex.NOW_PLAYING" && PlayerManager.current != null) PlayerManager.showNowPlaying = true
        if (intent.action == Widgets.OPEN_ARTIST) {
            val id = intent.getStringExtra("id")
            if (!id.isNullOrEmpty()) AppRouter.open(Route.OnlineArtist(id, intent.getStringExtra("name") ?: ""))
        }
        val data = intent.data
        if (data != null && data.scheme == "sonalex" && data.host == "spotify-callback") SpotifyConnect.handleCallback(data)
    }

    override fun onStart() {
        super.onStart()
        // Keeps the playback service bound while the app is on screen (it runs on its own while playing).
        controller = MediaController.Builder(this, SessionToken(this, ComponentName(this, PlaybackService::class.java))).buildAsync()
    }

    override fun onResume() {
        super.onResume()
        if (SessionStore.session != null) lifecycleScope.launch { PlaylistStore.refresh() }
        // Back from the Spotify page without signing in: give up waiting.
        if (SpotifyConnect.isWaiting) lifecycleScope.launch {
            delay(1_500)
            if (SpotifyConnect.isWaiting) SpotifyConnect.cancel()
        }
    }

    override fun onStop() {
        controller?.let { MediaController.releaseFuture(it) }
        controller = null
        super.onStop()
    }

    @Composable
    private fun Root() {
        val session = SessionStore.session
        Crossfade(targetState = session == null, animationSpec = tween(300), label = "root") { signedOut ->
            if (signedOut) LoginScreen() else MainScaffold()
        }
        // Everything that follows a signed-in user (like the iOS RootView's .task).
        LaunchedEffect(session?.userId) {
            if (session == null) {
                AppRouter.reset()
                return@LaunchedEffect
            }
            Connectivity.start()
            SocialReporter.start()
            ServerFeatures.refresh()
            Widgets.refreshHome(force = true)
            // The playlists: shown at once from the cache everywhere, refreshed (and the server's
            // "last used" dates for sorting) in the background.
            launch { PlaylistStore.refresh(force = true) }
            Community.startPresence()
            ConnectManager.start()
            PlaylistNames.load()
            PlaylistSharing.load()
            JellyfinClient.privatizeExistingPlaylists()
            // Songs on this device: offline playlists follow their changes, automatic downloads.
            OfflineStore.syncPlaylists()
            OfflineStore.autoSync()
        }
        LaunchedEffect(Notifier.wantPermission) {
            if (Notifier.wantPermission && Build.VERSION.SDK_INT >= 33) {
                notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
    }
}
