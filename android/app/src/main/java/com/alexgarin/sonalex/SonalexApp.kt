package com.alexgarin.sonalex

import android.app.Application
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import coil.ImageLoader
import coil.ImageLoaderFactory
import coil.disk.DiskCache
import coil.intercept.Interceptor
import coil.memory.MemoryCache
import coil.request.ImageResult
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.Community
import com.alexgarin.sonalex.core.Http
import com.alexgarin.sonalex.core.ServerFeatures
import com.alexgarin.sonalex.core.SessionStore
import com.alexgarin.sonalex.core.SocialReporter
import com.alexgarin.sonalex.player.ConnectManager
import com.alexgarin.sonalex.player.MomentFavorite
import com.alexgarin.sonalex.player.OfflineCovers
import com.alexgarin.sonalex.player.OfflineStore
import com.alexgarin.sonalex.player.PlayerManager
import com.alexgarin.sonalex.widgets.Widgets
import kotlinx.coroutines.launch

class SonalexApp : Application(), ImageLoaderFactory {
    override fun onCreate() {
        super.onCreate()
        App.init(this)
        SessionStore.load()
        ServerFeatures.load()
        OfflineStore.load()
        MomentFavorite.load()
        PlayerManager.init()

        // Back to the app: anyone asking to join meanwhile? Keep friends' presence live too.
        ProcessLifecycleOwner.get().lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) {
                if (SessionStore.session == null) return
                App.scope.launch { Community.refreshRequests() }
                Community.startPresence()
                ConnectManager.checkConnection()
                Widgets.refreshHome(force = true)
            }

            override fun onStop(owner: LifecycleOwner) {
                Community.stopPresence()
                SocialReporter.flushNow()
                PlayerManager.persist()
            }
        })
    }

    /** Artwork: OkHttp's pool, 1 GB on disk (covers carry their tag: cached for good), offline covers first. */
    override fun newImageLoader(): ImageLoader = ImageLoader.Builder(this)
        .okHttpClient(Http.client)
        .memoryCache { MemoryCache.Builder(this).maxSizePercent(0.2).build() }
        .diskCache { DiskCache.Builder().directory(cacheDir.resolve("images")).maxSizeBytes(1L shl 30).build() }
        .respectCacheHeaders(false)
        .components { add(OfflineCoverInterceptor()) }
        .build()

    /** Cover of a downloaded song: from the device (instant, works offline). */
    private class OfflineCoverInterceptor : Interceptor {
        override suspend fun intercept(chain: Interceptor.Chain): ImageResult {
            val data = chain.request.data
            if (data is String) {
                val file = OfflineCovers.file(data)
                if (file != null && file.exists()) return chain.proceed(chain.request.newBuilder().data(file).build())
            }
            return chain.proceed(chain.request)
        }
    }
}
