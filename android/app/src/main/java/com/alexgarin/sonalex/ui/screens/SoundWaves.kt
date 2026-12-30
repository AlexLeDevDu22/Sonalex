package com.alexgarin.sonalex.ui.screens

import android.graphics.Matrix
import androidx.compose.animation.core.withInfiniteAnimationFrameMillis
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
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
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.unit.dp
import com.alexgarin.sonalex.player.SoundLevels
import com.alexgarin.sonalex.ui.ArtworkPalette
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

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

/**
 * The big cover bursting out of its frame with the sound: its own edge pixels stretched outwards, in
 * a shape that jumps on the beats. The picture itself never zooms. Laid behind the cover, drawn past
 * its own bounds.
 */
@Composable
fun SoundAura(palette: ArtworkPalette, playing: Boolean, modifier: Modifier = Modifier) {
    val motion = rememberWaveMotion(palette, playing)
    Canvas(modifier) {
        if (motion.frame >= 0) for (r in 2 downTo 0) burst(motion, r)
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

private val VEIL = floatArrayOf(1f, 0.55f, 0.28f)

private fun DrawScope.burst(motion: WaveMotion, r: Int) {
    val steps = 240
    val half = size.width / 2
    val path = motion.crests[r].apply { rewind() }
    for (i in 0 until steps) {
        val angle = i / steps.toFloat() * 2 * PI.toFloat()
        val c = cos(angle)
        val s = sin(angle)
        // The cover's own square, pushed outwards by the sound; less towards the title.
        val corner = (abs(c).pow(40) + abs(s).pow(40)).pow(1f / 40)
        val room = size.width * (0.36f * c * c + (if (s > 0) 0.21f else 0.36f) * s * s)
        val radius = half / corner + motion.push(angle, r) * room
        val x = center.x + c * radius
        val y = center.y + s * radius
        if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
    }
    path.close()
    motion.before?.let { drawPath(path, stretched(it), alpha = VEIL[r] * (1 - motion.arrived)) }
    motion.spread?.let { drawPath(path, stretched(it), alpha = VEIL[r] * if (motion.before == null) 1f else motion.arrived) }
}

/** The stretched cover as paint: its center half lands exactly on the cover. */
private fun DrawScope.stretched(image: ImageBitmap): Brush {
    val scale = size.width * 2 / image.width
    return ShaderBrush(ImageShader(image).apply {
        setLocalMatrix(Matrix().apply { setScale(scale, scale); postTranslate(-size.width / 2, -size.height / 2) })
    })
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

private val BLEND = FloatArray(9) { exp(-it * it / 12f) }

/** The waves' state from one frame to the next: eased levels, drift and colors. */
private class WaveMotion {
    /** The last frame computed: reading it redraws. */
    var frame by mutableLongStateOf(0L)
        private set
    val crests = List(3) { Path() }
    val bodies = List(3) { Path() }
    /** The cover's bottom edge. */
    var colors = List(ArtworkPalette.RIM) { Color.Gray }
        private set
    /** The stretched cover, and the previous song's while it fades out. */
    var spread: ImageBitmap? = null
        private set
    var before: ImageBitmap? = null
        private set
    var arrived = 1f
        private set
    private val levels = FloatArray(SoundLevels.BARS)
    /** The levels blended with their neighbours: swells, no teeth. */
    private val soft = FloatArray(SoundLevels.BARS)
    private var phase = 0f
    private var energy = 0f
    private var last = 0L
    // Beats: a jump of the lows above their recent behaviour, thrown into a loose spring.
    private val previous = FloatArray(12)
    private var fluxMean = 0f
    private var fluxVariance = 0f
    private var lastBeat = 0L
    private var beat = 0f
    private var burst = 0f
    private var speed = 0f

    fun step(ms: Long, playing: Boolean, palette: ArtworkPalette) {
        val dt = if (last == 0L) 1f / 60 else ((ms - last) / 1000f).coerceIn(0f, 0.1f)
        last = ms
        val heard = if (playing) SoundLevels.spectrum() else null
        for (j in levels.indices) {
            val v = when {
                !playing -> 0f
                // Contrast: what's steady stays low, what hits jumps out.
                heard != null -> (1.2f * heard[j].coerceIn(0f, 1f).pow(1.4f)).coerceAtMost(1f)
                // Playing somewhere we can't hear: a quiet swell.
                else -> 0.28f * exp(-j / 18f) * (0.8f + 0.2f * sin(ms / 1000.0 * 1.3 + j * 0.3).toFloat())
            }
            levels[j] += (v - levels[j]) * (1 - exp(-(if (v > levels[j]) 38f else 8f) * dt))
        }
        for (j in soft.indices) {
            var sum = 0f
            var weights = 0f
            for (d in -8..8) {
                val w = BLEND[abs(d)]
                sum += levels[abs(j + d).coerceAtMost(levels.size - 1)] * w
                weights += w
            }
            soft[j] = sum / weights
        }
        energy += (levels.average().toFloat() - energy) * (1 - exp(-4 * dt))
        kick(ms, dt, heard)
        phase += dt * (0.4f + energy * 1.6f + beat * 2f)
        colors = colors.mapIndexed { i, c -> lerp(c, palette.rim[i], 1 - exp(-3 * dt)) }
        if (palette.spread !== spread) {
            before = spread
            spread = palette.spread
            arrived = 0f
        }
        arrived = (arrived + dt / 0.3f).coerceAtMost(1f)
        if (arrived == 1f) before = null
        frame = ms
    }

    private fun kick(ms: Long, dt: Float, heard: FloatArray?) {
        if (heard != null && dt > 0) {
            var flux = 0f
            for (j in previous.indices) { flux += maxOf(0f, heard[j] - previous[j]); previous[j] = heard[j] }
            val a = 1 - exp(-dt / 0.6f)
            val delta = flux - fluxMean
            fluxMean += delta * a
            fluxVariance += (delta * delta - fluxVariance) * a
            if (flux > fluxMean + 1.5f * sqrt(fluxVariance) + 0.04f && ms - lastBeat > 220) {
                lastBeat = ms
                beat = 1f
            }
        }
        beat *= exp(-7 * dt)
        val h = dt.coerceAtMost(1f / 30)
        speed += ((beat - burst) * 700 - speed * 22) * h
        burst += speed * h
    }

    /**
     * How far (0…1) the cover bursts out in a direction: the whole edge on the beats, the bass in
     * big swells, the highs in the ripples between them.
     */
    fun push(angle: Float, r: Int): Float {
        val drift = phase * (0.16f + 0.05f * r) * (if (r == 1) -1 else 1)
        val place = 0.5f - 0.5f * cos((2 + r) * angle + 2.1f * r + drift)
        val sway = 0.5f + 0.5f * sin(3 * angle + phase * 0.5f + r * 2.1f)
        val v = 0.03f + 0.03f * sway + burst * (0.34f + 0.07f * r) + spectrum(place * 0.8f) * (0.60f + 0.16f * r)
        return v.coerceIn(0.01f, 1.15f)
    }

    /**
     * Height (0…1 of the view) of a wave at [x]: the bass makes the big swell, which wanders along
     * the edge, the highs the ripples on its sides.
     */
    fun height(x: Float, r: Int, span: Float, reach: Float): Float {
        val turn = x * span * (0.85f + 0.22f * r) + 0.31f * r + phase * (0.013f + 0.006f * r) * (if (r == 1) -1 else 1)
        val place = 0.5f - 0.5f * cos(turn * 2 * PI.toFloat())
        val level = spectrum(place * 0.86f)
        val sway = 0.5f + 0.5f * sin(x * (5 + 2 * r) + phase * (0.35f + 0.1f * r) + r * 2.1f)
        return 0.030f + 0.018f * sway + reach * (level * (0.44f - 0.07f * r) + burst.coerceAtLeast(0f) * 0.07f) * (0.82f + 0.18f * sway)
    }

    private fun spectrum(x: Float): Float {
        val p = x.coerceIn(0f, 1f) * (levels.size - 1 - 0.01f)
        val i = p.toInt()
        return soft[i] + (soft[i + 1] - soft[i]) * (p - i)
    }
}
