package com.alexgarin.sonalex.core

import androidx.compose.ui.graphics.Color
import java.text.Normalizer
import java.text.SimpleDateFormat
import java.util.Locale
import kotlin.math.roundToInt

object Format {
    fun time(seconds: Double): String {
        if (!seconds.isFinite() || seconds < 0) return "0:00"
        val s = seconds.toInt()
        return if (s >= 3600) String.format(Locale.US, "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        else String.format(Locale.US, "%d:%02d", s / 60, s % 60)
    }

    fun totalDuration(seconds: Double): String {
        val minutes = (seconds / 60).roundToInt()
        if (minutes >= 60) {
            val h = minutes / 60
            val m = minutes % 60
            return if (m == 0) "$h h" else "$h hr $m min"
        }
        return if (minutes <= 1) "1 minute" else "$minutes minutes"
    }

    fun songCount(n: Int): String = if (n == 1) "1 song" else "$n songs"

    fun releaseDate(item: Item): String? {
        val raw = item.premiereDate ?: item.dateCreated ?: return item.year?.toString()
        return try {
            val date = SimpleDateFormat("yyyy-MM-dd", Locale.US).parse(raw.take(10)) ?: return item.year?.toString()
            SimpleDateFormat("d MMMM yyyy", Locale.US).format(date)
        } catch (_: Exception) {
            item.year?.toString()
        }
    }

    fun bytes(count: Long): String {
        if (count < 1024) return "$count bytes"
        val units = listOf("KB", "MB", "GB", "TB")
        var v = count.toDouble() / 1024
        var i = 0
        while (v >= 1024 && i < units.lastIndex) {
            v /= 1024; i++
        }
        return if (v >= 100) "${v.roundToInt()} ${units[i]}" else String.format(Locale.US, "%.1f %s", v, units[i])
    }

    fun minutes(m: Int): String = if (m >= 60) "${m / 60} hr ${m % 60} min" else "$m min"

    /** "3 minutes ago", "yesterday"… */
    fun relative(epochSeconds: Double): String {
        val delta = (System.currentTimeMillis() / 1000.0 - epochSeconds).coerceAtLeast(0.0)
        return when {
            delta < 60 -> "now"
            delta < 3600 -> "${(delta / 60).toInt()} min ago"
            delta < 86400 -> "${(delta / 3600).toInt()} hr ago"
            delta < 2 * 86400 -> "yesterday"
            delta < 7 * 86400 -> "${(delta / 86400).toInt()} days ago"
            delta < 30 * 86400 -> "${(delta / (7 * 86400)).toInt()} wk ago"
            else -> SimpleDateFormat("d MMM yyyy", Locale.US).format(java.util.Date((epochSeconds * 1000).toLong()))
        }
    }
}

/** Case and accents folded ("Éric" → "eric"). */
fun String.folded(): String =
    Normalizer.normalize(this, Normalizer.Form.NFD).replace(Regex("\\p{Mn}+"), "").lowercase(Locale.ROOT)

/** Deterministic pleasant color for tiles without artwork (genres…). */
object TileColor {
    private val palette = listOf(
        Color(0.93f, 0.27f, 0.36f), Color(0.98f, 0.55f, 0.20f),
        Color(0.36f, 0.42f, 0.94f), Color(0.18f, 0.67f, 0.58f),
        Color(0.62f, 0.35f, 0.85f), Color(0.18f, 0.55f, 0.86f),
        Color(0.85f, 0.30f, 0.62f), Color(0.40f, 0.62f, 0.25f),
        Color(0.78f, 0.45f, 0.25f), Color(0.30f, 0.35f, 0.50f),
    )

    fun color(key: String): Color {
        var hash = 5381UL
        for (b in key.toByteArray(Charsets.UTF_8)) hash = hash * 33UL + b.toUByte().toULong()
        return palette[(hash % palette.size.toULong()).toInt()]
    }
}
