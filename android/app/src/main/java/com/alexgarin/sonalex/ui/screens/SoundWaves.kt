package com.alexgarin.sonalex.ui.screens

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
import androidx.compose.ui.graphics.Path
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

/**
 * The visualizer behind Now Playing: three waves of light along the bottom edge, in the cover's
 * colors, drawn by the real spectrum of the song (playing here, or on the device being controlled).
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
 * Around the big cover: three thin veils of light that swell with the spectrum, the bass wandering
 * around it (waves would be squeezed into peaks by a phone's width). Drawn past its own bounds.
 */
@Composable
fun SoundAura(palette: ArtworkPalette, playing: Boolean, modifier: Modifier = Modifier) {
    val motion = rememberWaveMotion(palette, playing)
    Canvas(modifier) {
        if (motion.frame >= 0) for (r in 0 until 3) veil(motion, r)
    }
}

@Composable
private fun rememberWaveMotion(palette: ArtworkPalette, playing: Boolean): WaveMotion {
    val motion = remember { WaveMotion() }
    val isPlaying by rememberUpdatedState(playing)
    val tints by rememberUpdatedState(remember(palette) { tints(palette) })
    LaunchedEffect(Unit) { while (true) withInfiniteAnimationFrameMillis { motion.step(it, isPlaying, tints) } }
    return motion
}

private fun DrawScope.veil(motion: WaveMotion, r: Int) {
    val steps = 120
    val half = size.width / 2
    val room = 110.dp.toPx()
    val path = motion.crests[r].apply { rewind() }
    for (i in 0 until steps) {
        val angle = i / steps.toFloat() * 2 * PI.toFloat()
        val c = cos(angle)
        val s = sin(angle)
        // The cover's own shape (a square with soft corners), pushed outwards by the sound.
        val corner = (abs(c).pow(12) + abs(s).pow(12)).pow(1f / 12)
        val radius = half / corner + motion.push(angle, r) * room
        val x = center.x + c * radius
        val y = center.y + s * radius
        if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
    }
    path.close()
    val tint = motion.colors[r]
    val reach = half + room
    drawPath(
        path,
        Brush.radialGradient(half * 0.96f / reach to tint.copy(alpha = 0.26f), 1f to tint.copy(alpha = 0.08f), center = center, radius = reach),
        blendMode = BlendMode.Screen,
    )
    drawPath(path, tint.copy(alpha = 0.10f), style = Stroke(5.dp.toPx(), join = StrokeJoin.Round), blendMode = BlendMode.Screen)
    drawPath(path, tint.copy(alpha = 0.50f), style = Stroke(1.4.dp.toPx(), join = StrokeJoin.Round), blendMode = BlendMode.Screen)
}

private fun DrawScope.wave(motion: WaveMotion, r: Int) {
    val steps = 72
    // A narrow screen shows a short stretch: one low wide swell, not peaks.
    val wide = size.width > size.height
    val span = if (wide) 1f else 0.34f
    val reach = if (wide) 1.3f else 0.6f
    val crest = motion.crests[r].apply { rewind() }
    var top = size.height
    for (i in 0..steps) {
        val x = i / steps.toFloat()
        val y = size.height * (1 - motion.height(x, r, span, reach))
        if (y < top) top = y
        if (i == 0) crest.moveTo(0f, y) else crest.lineTo(size.width * x, y)
    }
    val body = motion.bodies[r].apply {
        rewind()
        addPath(crest)
        lineTo(size.width, size.height)
        lineTo(0f, size.height)
        close()
    }
    val tint = motion.colors[r]
    val strength = 0.75f + 0.125f * r
    drawPath(
        body,
        Brush.verticalGradient(
            0f to tint.copy(alpha = 0.36f * strength), 0.5f to tint.copy(alpha = 0.14f * strength),
            1f to tint.copy(alpha = 0.05f * strength), startY = top, endY = size.height,
        ),
        blendMode = BlendMode.Screen,
    )
    // The crest: a fine bright line with a faint halo.
    for ((width, alpha) in CREST) {
        drawPath(crest, tint.copy(alpha = alpha * strength),
            style = Stroke(width.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round), blendMode = BlendMode.Screen)
    }
}

private val CREST = listOf(5f to 0.10f, 1.6f to 0.55f)

private val BLEND = FloatArray(9) { exp(-it * it / 18f) }

/** Three colors of the cover, bright enough to glow (the palette is darkened for the text). */
private fun tints(palette: ArtworkPalette): List<Color> = listOf(2, 6, 4).map { i ->
    val c = palette.colors.getOrElse(i) { palette.average }
    val k = 0.92f / maxOf(c.red, c.green, c.blue, 0.08f)
    Color((c.red * k).coerceIn(0f, 1f), (c.green * k).coerceIn(0f, 1f), (c.blue * k).coerceIn(0f, 1f))
}

/** The waves' state from one frame to the next: eased levels, drift and colors. */
private class WaveMotion {
    /** The last frame computed: reading it redraws. */
    var frame by mutableLongStateOf(0L)
        private set
    val crests = List(3) { Path() }
    val bodies = List(3) { Path() }
    var colors = List(3) { Color.Gray }
        private set
    private val levels = FloatArray(SoundLevels.BARS)
    /** The levels blended with their neighbours: swells, no teeth. */
    private val soft = FloatArray(SoundLevels.BARS)
    private var phase = 0f
    private var energy = 0f
    private var last = 0L

    fun step(ms: Long, playing: Boolean, tints: List<Color>) {
        val dt = if (last == 0L) 1f / 60 else ((ms - last) / 1000f).coerceIn(0f, 0.1f)
        last = ms
        val heard = if (playing) SoundLevels.spectrum() else null
        for (j in levels.indices) {
            val v = when {
                !playing -> 0f
                heard != null -> heard[j].coerceIn(0f, 1f)
                // Playing somewhere we can't hear: a quiet swell.
                else -> 0.28f * exp(-j / 18f) * (0.8f + 0.2f * sin(ms / 1000.0 * 1.3 + j * 0.3).toFloat())
            }
            levels[j] += (v - levels[j]) * (1 - exp(-(if (v > levels[j]) 13f else 4.5f) * dt))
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
        phase += dt * (0.4f + energy * 1.2f)
        colors = colors.mapIndexed { i, c -> lerp(c, tints[i], 1 - exp(-3 * dt)) }
        frame = ms
    }

    /**
     * How far (0…1) the aura goes past the cover in a direction: two swells of bass facing each
     * other, turning slowly, the highs between them.
     */
    fun push(angle: Float, r: Int): Float {
        val drift = phase * (0.10f + 0.04f * r) * (if (r == 1) -1 else 1)
        val place = 0.5f - 0.5f * cos(2 * angle + 2.1f * r + drift)
        val sway = 0.5f + 0.5f * sin(3 * angle + phase * 0.4f + r * 2.1f)
        return 0.04f + 0.04f * sway + spectrum(place * 0.8f) * (0.85f - 0.15f * r)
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
        return 0.030f + 0.018f * sway + reach * level * (0.34f - 0.06f * r) * (0.82f + 0.18f * sway)
    }

    private fun spectrum(x: Float): Float {
        val p = x.coerceIn(0f, 1f) * (levels.size - 1 - 0.01f)
        val i = p.toInt()
        return soft[i] + (soft[i + 1] - soft[i]) * (p - i)
    }
}
