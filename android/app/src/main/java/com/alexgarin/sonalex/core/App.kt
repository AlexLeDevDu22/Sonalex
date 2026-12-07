package com.alexgarin.sonalex.core

import android.annotation.SuppressLint
import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import java.util.concurrent.Executors

/**
 * Process-wide context and scopes. Every store of the app lives on the main thread (like the iOS
 * app's @MainActor stores); network and disk work hop to IO and come back.
 */
@SuppressLint("StaticFieldLeak")
object App {
    lateinit var context: Context
        private set

    /** Main-thread scope for the app's stores: lives as long as the process. */
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    /** Serial background writer (queue, indexes…): saves land in order, the last one wins. */
    val diskWriter = Executors.newSingleThreadExecutor { r -> Thread(r, "sonalex-disk").apply { priority = Thread.MIN_PRIORITY } }
        .asCoroutineDispatcher()

    val prefs: SharedPreferences by lazy { context.getSharedPreferences("sonalex", Context.MODE_PRIVATE) }

    fun init(context: Context) {
        this.context = context.applicationContext
    }

    /** "Pixel 8 Pro" — what Jellyfin's dashboard shows for this device. */
    val deviceModel: String
        get() {
            val manufacturer = Build.MANUFACTURER.replaceFirstChar { it.uppercase() }
            val model = Build.MODEL
            return if (model.startsWith(manufacturer, ignoreCase = true)) model else "$manufacturer $model"
        }

    val isTablet: Boolean
        get() = context.resources.configuration.smallestScreenWidthDp >= 600
}

/** HTTP header values must be ASCII: names like "Pixel de Léa" are folded. */
fun String.asciiHeader(): String =
    folded().map { if (it.code in 0x20..0x7e && it != '"') it else ' ' }.joinToString("").trim()
