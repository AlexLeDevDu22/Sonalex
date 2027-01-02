package com.alexgarin.sonalex.ui.screens

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Matrix
import android.graphics.drawable.BitmapDrawable
import androidx.compose.animation.core.withInfiniteAnimationFrameMillis
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.ImageShader
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import coil.imageLoader
import coil.request.ImageRequest
import coil.request.SuccessResult
import com.alexgarin.sonalex.core.Item
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.player.SoundLevels
import com.alexgarin.sonalex.ui.ArtworkPalette
import com.alexgarin.sonalex.ui.ItemArtwork
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.sin
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * The visualizer behind Now Playing: three waves of light along the bottom edge, in the colors
 * of the cover's own bottom edge, drawn by the real spectrum of the song (playing here, or on the device being controlled).
 * Same formula as iOS's SoundWaves and the Mac's lock screen.
 */
@Composable
fun SoundWaves(palette: ArtworkPalette, playing: Boolean, modifier: Modifier = Modifier) {
    val motion = rememberWaveMotion(palette, playing)
    Canvas(modifier) {
        if (motion.frame >= 0) for (r in 0 until 3) wave(motion, r)
    }
}

@Composable
private fun rememberWaveMotion(palette: ArtworkPalette, playing: Boolean): WaveMotion {
    val motion = remember { WaveMotion() }
    val isPlaying by rememberUpdatedState(playing)
    val cover by rememberUpdatedState(palette)
    LaunchedEffect(Unit) { while (true) withInfiniteAnimationFrameMillis { motion.step(it, isPlaying, cover) } }
    return motion
}

/**
 * The big cover, alive: its outline follows the sound ([CoverPulse]). It bursts out of its frame, its
 * own edge pixels stretched outwards; a silence crops it; a new song opens in the middle of the old
 * one. Fills its bounds, and draws past them.
 */
@Composable
fun LivingCover(track: Item?, entry: String?, outgoing: Item?, progress: Double?, playing: Boolean, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val motion = remember { CoverMotion() }
    val url = JellyfinClient.artUrl(track, 360f)
    // No cover to draw (not loaded yet, or none): the usual placeholder.
    var empty by remember { mutableStateOf(true) }
    var shown by remember { mutableIntStateOf(0) }
    val mix by rememberUpdatedState(progress?.toFloat())
    val goingOut by rememberUpdatedState(outgoing)
    LaunchedEffect(entry, url) {
        val out = goingOut
        // Opened in the middle of a Mix: the old cover is still there.
        if (motion.isEmpty && mix != null && out != null) motion.show(CoverPicture.load(context, JellyfinClient.artUrl(out, 360f)), null)
        val picture = CoverPicture.load(context, url)
        motion.show(picture, entry)
        empty = picture == null
        shown++
    }
    LaunchedEffect(playing, shown) {
        // Paused and at rest: nothing to draw again.
        val start = withFrameMillis { it }
        var now = start
        while (playing || now - start < 2000) now = withInfiniteAnimationFrameMillis { motion.step(it, playing, mix); it }
    }
    Box(modifier) {
        if (empty) ItemArtwork(track, 360f, Modifier.fillMaxSize(), cornerRadius = 12.dp, border = false)
        Canvas(Modifier.fillMaxSize()) { if (motion.frame >= 0) with(motion) { draw() } }
    }
}

/** A cover ready to be drawn, and its edge pixels stretched outwards (twice as large, the cover at the center). */
private class CoverPicture(val cover: Bitmap, val spread: ImageBitmap) {
    private val coverShader = ImageShader(cover.asImageBitmap())
    private val spreadShader = ImageShader(spread)
    private val matrix = Matrix()

    fun paint(size: Float): Brush {
        val small = minOf(cover.width, cover.height)
        val scale = size / small
        matrix.setScale(scale, scale)
        matrix.postTranslate(-(cover.width - small) / 2f * scale, -(cover.height - small) / 2f * scale)
        coverShader.setLocalMatrix(matrix)
        return ShaderBrush(coverShader)
    }

    fun paintAround(size: Float): Brush {
        val scale = size * 2 / spread.width
        matrix.setScale(scale, scale)
        matrix.postTranslate(-size / 2, -size / 2)
        spreadShader.setLocalMatrix(matrix)
        return ShaderBrush(spreadShader)
    }

    companion object {
        suspend fun load(context: Context, url: String?): CoverPicture? {
            url ?: return null
            val request = ImageRequest.Builder(context).data(url).allowHardware(false).size(1080, 1080).build()
            val result = context.imageLoader.execute(request) as? SuccessResult ?: return null
            val bitmap = (result.drawable as? BitmapDrawable)?.bitmap ?: return null
            return withContext(Dispatchers.Default) { CoverPicture(bitmap, ArtworkPalette.spread(bitmap)) }
        }
    }
}

private val VEIL = floatArrayOf(1f, 0.55f, 0.28f)

private class CoverMotion {
    /** The last frame computed: reading it redraws. */
    var frame by mutableLongStateOf(0L)
        private set
    private val pulse = CoverPulse(SoundLevels.BARS)
    private val opening = CoverOpening()
    private var now: CoverPicture? = null
    private var before: CoverPicture? = null
    private var entry: String? = null
    private val path = Path()

    val isEmpty: Boolean get() = now == null

    fun show(picture: CoverPicture?, new: String?) {
        if (picture == null || now == null || entry == new) {
            // The first cover, the same song with another picture, or nothing to open.
            if (picture == null || entry != new) { before = null; opening.finish() }
        } else {
            // Skipped while the last one was hardly there: the older one stays behind.
            if (before == null || opening.eased > 0.5f) before = now
            opening.start()
        }
        now = picture
        entry = new
    }

    fun step(ms: Long, playing: Boolean, mix: Float?) {
        val dt = pulse.step(ms, if (playing) SoundLevels.spectrum() else null, playing)
        opening.step(dt, mix)
        if (opening.done) before = null
        frame = ms
    }

    fun DrawScope.draw() {
        before?.let { draw(it, opening.oldScale, opening.oldWaves) }
        now?.let { draw(it, opening.eased, opening.waves) }
    }

    private fun DrawScope.draw(picture: CoverPicture, scale: Float, waves: Float) {
        if (scale <= 0.001f) return
        val around = picture.paintAround(size.width)
        val cover = picture.paint(size.width)
        // At rest the veils are exactly under the cover: only its own ring.
        for (r in (if (pulse.resting) 0 else CoverPulse.RINGS - 1) downTo 0) {
            pulse.outline(path, r, center, size.width, 0.24f, scale, waves)
            drawPath(path, around, alpha = VEIL[r])
            clipRect { drawPath(path, cover, alpha = VEIL[r]) }
        }
    }
}

private fun DrawScope.wave(motion: WaveMotion, r: Int) {
    val steps = 72
    // A narrow screen shows a short stretch: one low wide swell, not peaks.
    val wide = size.width > size.height
    val span = if (wide) 1f else 0.34f
    val reach = if (wide) 1.3f else 0.75f
    val crest = motion.crests[r].apply { rewind() }
    for (i in 0..steps) {
        val x = i / steps.toFloat()
        val y = size.height * (1 - motion.height(x, r, span, reach))
        if (i == 0) crest.moveTo(0f, y) else crest.lineTo(size.width * x, y)
    }
    val body = motion.bodies[r].apply {
        rewind()
        addPath(crest)
        lineTo(size.width, size.height)
        lineTo(0f, size.height)
        close()
    }
    // The cover's bottom edge, spread over the width.
    val strength = 0.75f + 0.125f * r
    fun ink(alpha: Float) = Brush.horizontalGradient(motion.colors.map { it.copy(alpha = alpha * strength) })
    drawPath(body, ink(0.24f), blendMode = BlendMode.Screen)
    // The crest: a fine bright line with a faint halo.
    for ((width, alpha) in CREST) {
        drawPath(crest, ink(alpha), style = Stroke(width.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round),
            blendMode = BlendMode.Screen)
    }
}

private val CREST = listOf(5f to 0.10f, 1.6f to 0.55f)

/** The waves' state from one frame to the next: the sound, and the colors easing to the new song's. */
private class WaveMotion {
    /** The last frame computed: reading it redraws. */
    var frame by mutableLongStateOf(0L)
        private set
    val crests = List(3) { Path() }
    val bodies = List(3) { Path() }
    /** The cover's bottom edge. */
    var colors = List(ArtworkPalette.RIM) { Color.Gray }
        private set
    private val pulse = CoverPulse(SoundLevels.BARS)

    fun step(ms: Long, playing: Boolean, palette: ArtworkPalette) {
        val dt = pulse.step(ms, if (playing) SoundLevels.spectrum() else null, playing)
        colors = colors.mapIndexed { i, c -> lerp(c, palette.rim[i], 1 - exp(-3 * dt)) }
        frame = ms
    }

    /**
     * Height (0…1 of the view) of a wave at [x]: the bass makes the big swell, which wanders along
     * the edge, the highs the ripples on its sides.
     */
    fun height(x: Float, r: Int, span: Float, reach: Float): Float {
        val phase = pulse.phase
        val turn = x * span * (0.85f + 0.22f * r) + 0.31f * r + phase * (0.018f + 0.007f * r) * (if (r == 1) -1 else 1)
        val place = 0.5f - 0.5f * cos(turn * 2 * PI.toFloat())
        val level = pulse.spectrum(place * 0.86f)
        val sway = 0.5f + 0.5f * sin(x * (4 + 1.5f * r) + phase * (0.45f + 0.12f * r) + r * 2.1f)
        return 0.030f + 0.018f * sway +
            reach * (level * (0.54f - 0.08f * r) + pulse.burst.coerceAtLeast(0f) * 0.10f) * (0.70f + 0.30f * sway)
    }
}
