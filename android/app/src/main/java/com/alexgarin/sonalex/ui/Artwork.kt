package com.alexgarin.sonalex.ui

import android.content.Context
import android.graphics.Bitmap
import androidx.compose.animation.core.withInfiniteAnimationFrameMillis
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import coil.imageLoader
import coil.request.ImageRequest
import coil.request.SuccessResult
import coil.size.Size as CoilSize
import com.alexgarin.sonalex.core.ArtistImages
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.Sym
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/** Square artwork with placeholder, fade-in and memory/disk cache. Fills its frame. */
@Composable
fun Artwork(
    url: String?,
    modifier: Modifier = Modifier,
    cornerRadius: Dp = 8.dp,
    circle: Boolean = false,
    placeholder: ImageVector = if (circle) Sym.mic else Sym.note,
    /** For artists: if Jellyfin has no photo, fall back on Deezer. */
    artistName: String? = null,
    points: Float = 100f,
    border: Boolean = true,
) {
    val shape: Shape = if (circle) CircleShape else RoundedCornerShape(cornerRadius)
    val context = LocalContext.current
    var fallback by remember(url, artistName) { mutableStateOf<String?>(null) }
    var loaded by remember(url, artistName) { mutableStateOf(false) }
    var failed by remember(url, artistName) { mutableStateOf(url == null) }
    LaunchedEffect(failed, artistName) {
        if (failed && artistName != null && fallback == null) fallback = ArtistImages.url(artistName, points)
    }
    val model = fallback ?: url
    Box(
        modifier
            .clip(shape)
            .background(Theme.colors.gray5)
            .then(if (border) Modifier.border(0.5.dp, Theme.colors.label.copy(alpha = 0.07f), shape) else Modifier),
        contentAlignment = Alignment.Center,
    ) {
        if (!loaded) {
            Icon(placeholder, null, tint = Theme.colors.gray2, modifier = Modifier.fillMaxSize(0.36f))
        }
        if (model != null) {
            AsyncImage(
                model = remember(model) { ImageRequest.Builder(context).data(model).crossfade(200).build() },
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
                onSuccess = { loaded = true },
                onError = { if (model == url) failed = true },
            )
        }
    }
}

/** Artwork of any item; songs use their album cover. */
@Composable
fun ItemArtwork(item: Item?, points: Float, modifier: Modifier = Modifier, cornerRadius: Dp = 8.dp, circle: Boolean = false, border: Boolean = true) {
    Artwork(
        url = JellyfinClient.artUrl(item, points),
        modifier = modifier,
        cornerRadius = cornerRadius,
        circle = circle,
        placeholder = when {
            item == null -> Sym.note
            item.isArtist -> Sym.mic
            item.isPlaylist -> Sym.noteList
            else -> Sym.note
        },
        artistName = if (item?.isArtist == true) item.name else null,
        points = points,
        border = border,
    )
}

/** 3×3 colors sampled from the artwork: the animated background behind Now Playing. */
@Immutable
data class ArtworkPalette(
    val colors: List<Color>,
    val average: Color,
    /** The cover's bottom edge, left to right, bright enough to glow. */
    val rim: List<Color> = List(RIM) { Color(0.6f, 0.6f, 0.6f) },
) {
    companion object {
        const val RIM = 8
        val fallback = ArtworkPalette(List(9) { Color(0.22f, 0.22f, 0.22f) }, Color(0.22f, 0.22f, 0.22f))

        suspend fun load(context: Context, url: String?): ArtworkPalette {
            url ?: return fallback
            val request = ImageRequest.Builder(context).data(url).allowHardware(false).size(CoilSize(64, 64)).build()
            val result = context.imageLoader.execute(request) as? SuccessResult ?: return fallback
            val bitmap = (result.drawable as? android.graphics.drawable.BitmapDrawable)?.bitmap ?: return fallback
            return withContext(Dispatchers.Default) { compute(bitmap) }
        }

        fun compute(source: Bitmap): ArtworkPalette {
            val small = Bitmap.createScaledBitmap(source, 3, 3, true)
            val colors = ArrayList<Color>(9)
            var sr = 0.0; var sg = 0.0; var sb = 0.0
            for (y in 0 until 3) for (x in 0 until 3) {
                val p = small.getPixel(x, y)
                var r = ((p shr 16) and 0xff) / 255.0
                var g = ((p shr 8) and 0xff) / 255.0
                var b = (p and 0xff) / 255.0
                sr += r; sg += g; sb += b
                // Keep white text readable: cap brightness, add a touch of saturation.
                val lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                val target = min(lum, 0.42) / max(lum, 0.001)
                r *= target; g *= target; b *= target
                val gray = (r + g + b) / 3
                r = gray + (r - gray) * 1.25; g = gray + (g - gray) * 1.25; b = gray + (b - gray) * 1.25
                colors += Color(r.coerceIn(0.0, 1.0).toFloat(), g.coerceIn(0.0, 1.0).toFloat(), b.coerceIn(0.0, 1.0).toFloat())
            }
            val avg = Color((sr / 9 * 0.8).toFloat(), (sg / 9 * 0.8).toFloat(), (sb / 9 * 0.8).toFloat())
            val square = pixels(source)
            return ArtworkPalette(colors, avg, rim(square))
        }

        private const val SIDE = 64

        /** The cover as SIDE × SIDE pixels, cropped like on screen. */
        private fun pixels(source: Bitmap): IntArray {
            val s = min(source.width, source.height)
            val crop = Bitmap.createBitmap(source, (source.width - s) / 2, (source.height - s) / 2, s, s)
            return IntArray(SIDE * SIDE).also { Bitmap.createScaledBitmap(crop, SIDE, SIDE, true).getPixels(it, 0, SIDE, 0, 0, SIDE, SIDE) }
        }

        /** The cover at the center (half the width), its edge pixels stretched outwards all around. */
        fun spread(source: Bitmap): ImageBitmap = spread(pixels(source))

        /** Same as iOS's `ArtworkPalette.stretched`. */
        private fun spread(px: IntArray): ImageBitmap {
            val n = SIDE
            val m = n / 2
            val total = n + 2 * m
            fun channel(p: Int, c: Int) = ((p shr (16 - 8 * c)) and 0xff) / 255f
            val mean = FloatArray(3) { c -> px.fold(0f) { a, p -> a + channel(p, c) } / px.size }
            val top = max(mean.max(), 0.02f)
            val out = IntArray(total * total)
            val a = FloatArray(3)
            val b = FloatArray(3)
            for (y in 0 until total) for (x in 0 until total) {
                val sx = (x - m).coerceIn(0, n - 1)
                val sy = (y - m).coerceIn(0, n - 1)
                val dx = abs(x - m - sx).toFloat()
                val dy = abs(y - m - sy).toFloat()
                if (dx == 0f && dy == 0f) { out[y * total + x] = px[sy * n + sx]; continue }
                // The further out, the softer along the edge: no streaks.
                val far = kotlin.math.hypot(dx, dy) / m
                val w = (far * m * 0.35f).toInt()
                a.fill(0f); b.fill(0f)
                for (k in -w..w) {
                    val p = px[(sy + k).coerceIn(0, n - 1) * n + sx]
                    val q = px[sy * n + (sx + k).coerceIn(0, n - 1)]
                    for (c in 0 until 3) { a[c] += channel(p, c); b[c] += channel(q, c) }
                }
                val side = dx / (dx + dy)
                for (c in 0 until 3) a[c] = (a[c] * side + b[c] * (1 - side)) / (2 * w + 1)
                // A black edge would vanish on the backdrop: it lights up as it goes out.
                val f = min(far, 1f)
                val lift = max(0f, 0.42f * f * f * (3 - 2 * f) - a.max())
                var rgb = 0xff
                for (c in 0 until 3) rgb = (rgb shl 8) or ((a[c] + mean[c] / top * lift).coerceIn(0f, 1f) * 255).toInt()
                out[y * total + x] = rgb
            }
            return Bitmap.createBitmap(out, total, total, Bitmap.Config.ARGB_8888).asImageBitmap()
        }

        private fun rim(px: IntArray): List<Color> = List(RIM) { i ->
            val c = FloatArray(3)
            val w = SIDE / RIM
            for (y in SIDE - 4 until SIDE) for (x in i * w until (i + 1) * w) {
                val p = px[y * SIDE + x]
                for (k in 0 until 3) c[k] += ((p shr (16 - 8 * k)) and 0xff) / 255f / (4 * w)
            }
            val lift = max(1f, 0.72f / max(c.max(), 0.05f))
            val grey = max(0f, 0.45f - c.max() * lift)
            Color((c[0] * lift + grey).coerceIn(0f, 1f), (c[1] * lift + grey).coerceIn(0f, 1f), (c[2] * lift + grey).coerceIn(0f, 1f))
        }
    }
}

/** "Now playing" bars: four bars bouncing while the song plays, at rest when paused. */
@Composable
fun EqualizerBars(animating: Boolean, modifier: Modifier = Modifier, color: Color = Accent, width: Dp = 18.dp, height: Dp = 14.dp) {
    var time by remember { mutableLongStateOf(0L) }
    LaunchedEffect(animating) {
        if (!animating) return@LaunchedEffect
        while (true) withInfiniteAnimationFrameMillis { time = it }
    }
    val resting = floatArrayOf(0.45f, 0.8f, 0.6f, 0.35f)
    Canvas(modifier.size(width, height)) {
        val barW = size.width * 3f / 18f
        val gap = (size.width - barW * 4) / 3
        val t = time / 1000.0
        for (i in 0 until 4) {
            val h = if (animating) (0.3 + 0.7 * abs(sin(t * (5.5 + i * 1.3) + i * 1.7))).toFloat() else resting[i]
            val barH = size.height * h
            drawRoundRect(color, Offset(i * (barW + gap), size.height - barH), Size(barW, barH), CornerRadius(barW / 3))
        }
    }
}
