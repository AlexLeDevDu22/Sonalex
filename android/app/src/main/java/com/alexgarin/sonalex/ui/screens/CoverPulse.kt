package com.alexgarin.sonalex.ui.screens

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tanh

/**
 * The living cover: its outline follows the sound. Same formula as iOS's `CoverPulse`.
 *
 * - the sound pushes it out of its frame in slow, wide waves that leap on the beats;
 * - a silence pulls it in, smaller than the cover, which is cropped; it springs back with the sound;
 * - a new song's cover opens in the middle of the old one, with that same living outline, until it
 *   has covered it: the transition is the visualizer itself.
 * The picture never zooms: only its outline moves.
 */
class CoverPulse(private val bands: Int) {
    /** The spectrum, eased and blended with its neighbours: swells, no teeth. */
    val soft = FloatArray(bands)
    /** The beat on a loose spring. */
    var burst = 0f
        private set
    var phase = 0f
        private set
    /** 1: the cover is whole (a little more when it springs back); 0: pulled in by a silence. */
    var open = 1f
        private set
    /** 0: paused, the cover is at rest. */
    private var awake = 0f
    /** How far (0…1) each ring goes out, direction after direction. */
    private val pushes = Array(RINGS) { FloatArray(DIRECTIONS) }
    /** How square each ring is. */
    private val squareness = FloatArray(RINGS) { 30f }
    private val raw = FloatArray(DIRECTIONS)
    private val levels = FloatArray(bands)
    private var openSpeed = 0f
    private var loud = 0f
    /** How loud the song has been lately: a silence is a silence compared to it. */
    private var usual = 0.05f
    private var energy = 0f
    private var beat = 0f
    private var burstSpeed = 0f
    private val previous = FloatArray(12)
    private var fluxMean = 0f
    private var fluxVariance = 0f
    private var lastBeat = 0L
    private var last = 0L

    /** Nothing moves any more: no need to draw again. */
    val resting: Boolean get() = awake < 0.004f && abs(open - 1) < 0.004f

    /** [heard]: the spectrum (0…1); null when it plays somewhere we can't hear. Returns the time passed. */
    fun step(ms: Long, heard: FloatArray?, playing: Boolean): Float {
        val dt = if (last == 0L) 1f / 60 else ((ms - last) / 1000f).coerceIn(0f, 0.1f)
        last = ms
        var wanted = 1f
        if (playing && heard != null) {
            kick(ms, dt, heard)
            wanted = opening(heard, dt)
        }
        for (j in levels.indices) {
            val v = when {
                !playing -> 0f
                // Contrast: what's steady stays low, what hits jumps out.
                heard != null -> (1.2f * heard[j].coerceIn(0f, 1f).pow(1.4f)).coerceAtMost(1f)
                // Playing somewhere we can't hear: a quiet swell.
                else -> 0.28f * exp(-j / 18f) * (0.8f + 0.2f * sin(ms / 1000.0 * 1.3 + j * 0.3).toFloat())
            }
            levels[j] += (v - levels[j]) * (1 - exp(-(if (v > levels[j]) 22f else 5f) * dt))
        }
        awake += ((if (playing) 1f else 0f) - awake) * (1 - exp(-7 * dt))
        for (j in soft.indices) {
            var sum = 0f
            var weights = 0f
            for (d in -10..10) {
                val w = BLEND[abs(d)]
                sum += levels[abs(j + d).coerceAtMost(bands - 1)] * w
                weights += w
            }
            soft[j] = sum / weights
        }
        energy += (levels.average().toFloat() - energy) * (1 - exp(-4 * dt))
        beat *= exp(-5 * dt)
        spring(dt, wanted)
        phase += dt * (0.5f + energy * 1.4f + beat * 1.2f)
        for (r in 0 until RINGS) measure(r)
        return dt
    }

    private fun spring(dt: Float, wanted: Float) {
        // In small steps: a spring blows up on a slow frame.
        val steps = ceil(dt * 120).toInt().coerceAtLeast(1)
        val h = dt / steps
        repeat(steps) {
            burstSpeed += ((beat - burst) * 320 - burstSpeed * 20) * h
            burst += burstSpeed * h
            // Out with a bounce, in without.
            val out = wanted > open
            val k = if (out) 170f else 55f
            openSpeed += ((wanted - open) * k - openSpeed * 2 * sqrt(k) * (if (out) 0.5f else 0.95f)) * h
            open += openSpeed * h
        }
    }

    /** How open the cover should be: whole with the sound, pulled in by a silence. */
    private fun opening(heard: FloatArray, dt: Float): Float {
        val level = heard.average().toFloat()
        loud += (level - loud) * (1 - exp(-(if (level > loud) 25f else 9f) * dt))
        usual = maxOf(usual * exp(-dt / 10), loud, 0.05f)
        val x = ((loud / usual - 0.28f) / 0.32f).coerceIn(0f, 1f)
        return x * x * (3 - 2 * x)
    }

    /** A beat: a jump of the lows above their recent behaviour. */
    private fun kick(ms: Long, dt: Float, heard: FloatArray) {
        if (dt <= 0) return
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

    private fun measure(r: Int) {
        val whole = open.coerceIn(0f, 1f)
        val strength = whole * whole * awake
        for (i in raw.indices) raw[i] = push(i * 2 * PI.toFloat() / DIRECTIONS, r) * strength
        var mean = 0f
        for (i in raw.indices) {
            var sum = 0f
            var weights = 0f
            for (d in -7..7) {
                val w = AROUND[abs(d)]
                sum += raw[(i + d + DIRECTIONS) % DIRECTIONS] * w
                weights += w
            }
            pushes[r][i] = sum / weights
            mean += sum / weights / DIRECTIONS
        }
        // A square at rest, rounder as it swells or is pulled in.
        squareness[r] = 5 + 25 * whole * exp(-mean * 5)
    }

    private fun push(angle: Float, r: Int): Float {
        val drift = phase * (0.22f + 0.06f * r) * (if (r == 1) -1 else 1)
        val place = 0.5f - 0.5f * cos((if (r == 0) 2 else 3) * angle + 2.1f * r + drift)
        val turn = if (r == 1) 4 * angle + 0.7f * phase else 3 * angle - 0.9f * phase
        val wave = 0.5f + 0.5f * sin(turn + 1.7f * r)
        val hit = burst.coerceAtLeast(-0.1f) * (0.46f + 0.08f * r)
        val level = spectrum(place * 0.7f) * (0.95f + 0.15f * r)
        val v = 0.03f + (hit + level) * (0.45f + 0.9f * wave) + (open - 1).coerceAtLeast(0f) * 0.8f
        return 1.1f * tanh(v.coerceAtLeast(0.01f) / 1.1f)
    }

    fun spectrum(x: Float): Float {
        val p = x.coerceIn(0f, 1f) * (bands - 1 - 0.01f)
        val i = p.toInt()
        return soft[i] + (soft[i + 1] - soft[i]) * (p - i)
    }

    /**
     * The outline of a ring around [center], into [path]. [down]: how far it can go below the cover.
     * [scale]: how far a new cover has opened (1: entirely). [waves]: how strong the waves are.
     */
    fun outline(path: Path, r: Int, center: Offset, side: Float, down: Float, scale: Float = 1f, waves: Float = 1f) {
        path.rewind()
        val whole = open.coerceIn(0f, 1f)
        val n = squareness[r]
        val steps = DIRECTIONS * 2
        for (i in 0 until steps) {
            val angle = i * 2 * PI.toFloat() / steps
            val c = cos(angle)
            val s = sin(angle)
            val push = (pushes[r][i / 2] + pushes[r][(i + 1) / 2 % DIRECTIONS]) / 2
            val reach = ROOM * c * c + (if (s > 0) down else ROOM) * s * s
            // The cover's own edge, pulled in by a silence.
            val corner = (abs(c).pow(n) + abs(s).pow(n)).pow(1 / n)
            val calm = 1 + (1 - whole) * 0.035f * sin(3 * angle + phase * 1.3f + r)
            val frame = (0.66f + 0.34f * whole) * calm / corner / 2
            val radius = (frame + (push * waves).coerceAtMost(1.03f) * reach) * side * scale
            if (i == 0) path.moveTo(center.x + c * radius, center.y + s * radius)
            else path.lineTo(center.x + c * radius, center.y + s * radius)
        }
        path.close()
    }

    companion object {
        const val RINGS = 3
        private const val DIRECTIONS = 120
        private const val ROOM = 0.48f
        private val BLEND = FloatArray(11) { exp(-it * it / 24f) }
        private val AROUND = FloatArray(8) { exp(-it * it / 18f) }
    }
}

/** A new song's cover opening in the middle of the previous one's. */
class CoverOpening {
    /** 0…1, linear. */
    var progress = 1f
        private set
    val done: Boolean get() = progress >= 1f
    /** Slow start and end. */
    val eased: Float get() = progress * progress * (3 - 2 * progress)
    /** The new cover: its waves, livelier on the way. */
    val waves: Float get() = 1 + 1.2f * sin(PI.toFloat() * eased)
    /** The old one: its waves die down, it backs away a little. */
    val oldScale: Float get() = 1 - 0.14f * eased
    val oldWaves: Float get() = 1 - eased

    fun start() { progress = 0f }
    fun finish() { progress = 1f }

    /** [mix]: how far Sonalex Mix is between the two songs: the cover follows it. */
    fun step(dt: Float, mix: Float?) {
        if (done) return
        progress = if (mix != null) progress + (mix.coerceIn(0f, 0.995f) - progress) * (1 - exp(-8 * dt))
        else (progress + dt / 0.95f).coerceAtMost(1f)
    }
}
