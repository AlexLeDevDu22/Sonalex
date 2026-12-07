@file:OptIn(UnstableApi::class)

package com.alexgarin.sonalex.player

import android.net.Uri
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.FileDataSource
import androidx.media3.datasource.TransferListener
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import com.alexgarin.sonalex.core.App
import com.alexgarin.sonalex.core.Http
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.SessionStore
import com.alexgarin.sonalex.core.SonalexApi
import java.io.File
import java.io.IOException

/**
 * Where a queued song really comes from, decided when ExoPlayer opens it (so a song downloaded in
 * the meantime, or a switch to the fallback address, is taken into account):
 *
 *  - `sonalex://track/<id>`: the downloaded file if there is one; else the original file from
 *    Jellyfin, through the stream cache (recorded while it plays: replays are instant, and going
 *    back to a song never re-downloads it).
 *  - `sonalex://online/<key>`: an online song, streamed by the Sonalex server.
 *  - anything else (http, file…): as is.
 */
class SonalexDataSource(
    private val file: DataSource.Factory,
    private val cached: CacheDataSource.Factory,
    private val http: DataSource.Factory,
    private val other: DataSource.Factory,
) : DataSource {
    private var delegate: DataSource? = null
    private val listeners = ArrayList<TransferListener>()

    override fun addTransferListener(transferListener: TransferListener) {
        listeners += transferListener
    }

    override fun open(dataSpec: DataSpec): Long {
        val uri = dataSpec.uri
        val (source, spec) = when {
            uri.scheme == "sonalex" && uri.host == "track" -> {
                val id = uri.lastPathSegment ?: throw IOException("No track id")
                val local = OfflineStore.localPath(id)
                if (local != null && File(local).exists()) {
                    file.createDataSource() to dataSpec.buildUpon().setUri(Uri.fromFile(File(local))).build()
                } else {
                    val url = JellyfinClient.fileUrl(id, SessionStore.currentBase, SessionStore.currentToken)
                        ?: throw IOException("Not signed in")
                    cached.createDataSource() to dataSpec.buildUpon().setUri(Uri.parse(url)).setKey(StreamCache.key(id)).build()
                }
            }
            uri.scheme == "sonalex" && uri.host == "online" -> {
                val key = uri.lastPathSegment ?: throw IOException("No key")
                val base = SessionStore.currentBase?.let { "$it/sonalex" }
                val url = SonalexApi.streamUrl(key, base, SessionStore.currentToken) ?: throw IOException("Not signed in")
                http.createDataSource() to dataSpec.buildUpon().setUri(Uri.parse(url)).build()
            }
            else -> other.createDataSource() to dataSpec
        }
        listeners.forEach(source::addTransferListener)
        delegate = source
        return source.open(spec)
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int =
        delegate?.read(buffer, offset, length) ?: throw IOException("Not opened")

    override fun getUri(): Uri? = delegate?.uri

    override fun getResponseHeaders(): Map<String, List<String>> = delegate?.responseHeaders ?: emptyMap()

    override fun close() {
        try {
            delegate?.close()
        } finally {
            delegate = null
        }
    }

    class Factory : DataSource.Factory {
        private val httpFactory = OkHttpDataSource.Factory(Http.client).setUserAgent("Sonalex Android")
        private val fileFactory = FileDataSource.Factory()
        private val cacheFactory = CacheDataSource.Factory()
            .setCache(StreamCache.cache)
            .setUpstreamDataSourceFactory(httpFactory)
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
        private val otherFactory = DefaultDataSource.Factory(App.context, httpFactory)

        override fun createDataSource(): DataSource = SonalexDataSource(fileFactory, cacheFactory, httpFactory, otherFactory)
    }
}
