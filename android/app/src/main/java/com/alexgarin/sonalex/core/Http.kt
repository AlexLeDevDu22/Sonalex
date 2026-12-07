package com.alexgarin.sonalex.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import okhttp3.Call
import okhttp3.Callback
import okhttp3.ConnectionPool
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

sealed class ApiError(message: String) : Exception(message) {
    data object NotLoggedIn : ApiError("Not signed in.")
    data object Unauthorized : ApiError("Your session expired, please sign in again.")
    data object BadUrl : ApiError("Invalid server address.")
    data object Unreachable : ApiError("Can’t reach the server. Check the address and that you’re on the right network.")
    data object BadCredentials : ApiError("Wrong username or password.")
    data object NotJellyfin : ApiError("This address doesn’t look like a Jellyfin server. Check it (e.g. https://jellyfin.example.com).")
    class Http(val code: Int) : ApiError("Server error ($code).")
    /** The Sonalex server's own message ("detail"). */
    class Server(message: String) : ApiError(message)
}

/** One OkHttp stack for the whole app (API, images, streaming, Connect). */
object Http {
    val client: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .writeTimeout(30, TimeUnit.SECONDS)
        .connectionPool(ConnectionPool(8, 5, TimeUnit.MINUTES))
        .retryOnConnectionFailure(true)
        .build()

    private val withTimeout = mutableMapOf<Long, OkHttpClient>()

    /** Same pool, a whole-call timeout of `seconds` (what URLRequest.timeoutInterval did). */
    @Synchronized
    fun client(seconds: Double): OkHttpClient {
        val ms = (seconds * 1000).toLong()
        return withTimeout.getOrPut(ms) {
            client.newBuilder().callTimeout(ms, TimeUnit.MILLISECONDS).readTimeout(ms, TimeUnit.MILLISECONDS).build()
        }
    }
}

/** Runs the call off the main thread; cancelling the coroutine cancels the request. */
suspend fun OkHttpClient.await(request: Request): Response = withContext(Dispatchers.IO) {
    suspendCancellableCoroutine { cont ->
        val call = newCall(request)
        cont.invokeOnCancellation { call.cancel() }
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) {
                if (cont.isActive) cont.resumeWithException(e)
            }

            override fun onResponse(call: Call, response: Response) {
                if (cont.isActive) cont.resume(response) else response.close()
            }
        })
    }
}

/** Status code and body, read off the main thread. */
suspend fun OkHttpClient.fetchBytes(request: Request): Pair<Int, ByteArray> = withContext(Dispatchers.IO) {
    await(request).use { r -> r.code to (r.body?.bytes() ?: ByteArray(0)) }
}
