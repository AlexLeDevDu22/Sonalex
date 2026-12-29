package com.alexgarin.sonalex.player

import android.content.Context
import android.os.SystemClock
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.ForwardingAudioSink
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.log10
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * The real spectrum of what is playing, for the visualizer (iOS's AmbilightAudioSink): 48 bars from
 * 40 Hz to 16 kHz, 0…1, timed on what the ears hear. Read on its way to the speaker, no permission
 * needed. Only computed while someone looks at it.
 */
object SoundLevels {
    const val BARS = 48

    /** Now Playing is on screen. */
    @Volatile var shown = false
    /** Another device may be showing this one's sound. */
    @Volatile var shared = false
    val wanted: Boolean get() = shown || shared

    /** The players making sound now: two while the Mix engine takes over from the plain one. */
    internal val playing = CopyOnWriteArrayList<LevelsSink>()

    private var remote: FloatArray? = null
    private var remoteAt = 0L

    /** The bars to show now; null when nothing is heard. */
    fun spectrum(): FloatArray? {
        if (ConnectManager.isRemote) {
            return remote?.takeIf { SystemClock.elapsedRealtime() - remoteAt < 400 }
        }
        return playing.asReversed().firstNotNullOfOrNull { it.heard() }
    }

    /** From the device that plays (~20×/s). */
    fun pushRemote(levels: FloatArray) {
        if (levels.size != BARS) return
        remote = levels
        remoteAt = SystemClock.elapsedRealtime()
    }

    /** Bass, low mids, high mids, treble: what the other devices' small bars show. */
    fun bands(spectrum: FloatArray): List<Float> = listOf(0 to 11, 11 to 22, 22 to 33, 33 to 48).map { (a, b) ->
        var sum = 0f
        for (i in a until b) sum += spectrum[i]
        sum / (b - a)
    }
}

/** The usual players' parts, with the sound also measured on its way out. */
@OptIn(UnstableApi::class)
class LevelsRenderersFactory(context: Context) : DefaultRenderersFactory(context) {
    override fun buildAudioSink(context: Context, enableFloatOutput: Boolean, enableAudioTrackPlaybackParams: Boolean): AudioSink? =
        super.buildAudioSink(context, enableFloatOutput, enableAudioTrackPlaybackParams)?.let { LevelsSink(it) }
}

@OptIn(UnstableApi::class)
class LevelsSink(sink: AudioSink) : ForwardingAudioSink(sink) {
    private class Frame(val timeUs: Long, val levels: FloatArray)

    private val frames = ArrayDeque<Frame>()
    private val analyzer = SpectrumAnalyzer()
    private var rate = 44_100
    private var channels = 2
    private var encoding = C.ENCODING_INVALID
    private var lastBufferUs = Long.MIN_VALUE
    // What the ears hear: the sink's own clock, carried on between two readings.
    @Volatile private var heardUs = Long.MIN_VALUE
    @Volatile private var heardAt = 0L

    override fun configure(inputFormat: Format, specifiedBufferSize: Int, outputChannels: IntArray?) {
        super.configure(inputFormat, specifiedBufferSize, outputChannels)
        rate = inputFormat.sampleRate.coerceAtLeast(1)
        channels = inputFormat.channelCount.coerceAtLeast(1)
        encoding = inputFormat.pcmEncoding
    }

    override fun play() {
        super.play()
        SoundLevels.playing.addIfAbsent(this)
    }

    override fun pause() {
        super.pause()
        SoundLevels.playing.remove(this)
        heardUs = Long.MIN_VALUE
    }

    override fun handleBuffer(buffer: ByteBuffer, presentationTimeUs: Long, encodedAccessUnitCount: Int): Boolean {
        // The same buffer comes back until it's all taken: measured once.
        if (SoundLevels.wanted && presentationTimeUs != lastBufferUs) {
            lastBufferUs = presentationTimeUs
            measure(buffer, presentationTimeUs)
        }
        return super.handleBuffer(buffer, presentationTimeUs, encodedAccessUnitCount)
    }

    override fun getCurrentPositionUs(sourceEnded: Boolean): Long {
        val us = super.getCurrentPositionUs(sourceEnded)
        if (us != AudioSink.CURRENT_POSITION_NOT_SET) {
            heardAt = SystemClock.elapsedRealtime()
            heardUs = us
        }
        return us
    }

    override fun flush() { super.flush(); clear() }

    override fun reset() {
        super.reset()
        SoundLevels.playing.remove(this)
        clear()
    }

    private fun clear() {
        synchronized(frames) { frames.clear() }
        lastBufferUs = Long.MIN_VALUE
        heardUs = Long.MIN_VALUE
    }

    private fun measure(buffer: ByteBuffer, startUs: Long) {
        val pcm = buffer.duplicate().order(ByteOrder.nativeOrder())
        val sample = when (encoding) {
            C.ENCODING_PCM_16BIT -> 2
            C.ENCODING_PCM_FLOAT -> 4
            else -> return
        }
        val count = pcm.remaining() / (sample * channels)
        for (i in 0 until count) {
            var sum = 0f
            for (c in 0 until channels) sum += if (sample == 2) pcm.short / 32768f else pcm.float
            val levels = analyzer.feed(sum / channels, rate) ?: continue
            val at = startUs + (i + 1) * 1_000_000L / rate
            synchronized(frames) {
                frames.addLast(Frame(at, levels))
                while (frames.size > 400) frames.removeFirst()
            }
        }
    }

    fun heard(): FloatArray? {
        val base = heardUs
        if (base == Long.MIN_VALUE) return null
        val late = SystemClock.elapsedRealtime() - heardAt
        if (late > 1_500) return null
        val now = base + late * 1000
        synchronized(frames) {
            // The last frame already heard; the older ones are over.
            while (frames.size > 1 && frames[1].timeUs <= now) frames.removeFirst()
            val a = frames.firstOrNull() ?: return null
            if (kotlin.math.abs(now - a.timeUs) > 400_000) return null
            val b = frames.getOrNull(1) ?: return a.levels
            val f = ((now - a.timeUs).toFloat() / (b.timeUs - a.timeUs).coerceAtLeast(1)).coerceIn(0f, 1f)
            return FloatArray(SoundLevels.BARS) { a.levels[it] + (b.levels[it] - a.levels[it]) * f }
        }
    }
}

/**
 * An FFT of the last 2048 samples every 512, folded into log-spaced bars. Same measure as iOS: the
 * levels follow the loudest bar (ceiling sinking 5 dB/s) so quiet and loud songs both fill the
 * height, and a +4.5 dB/octave tilt lets the highs show next to the bass.
 */
private class SpectrumAnalyzer {
    private val ring = FloatArray(SIZE)
    private var position = 0
    private var pending = 0
    private val window = FloatArray(SIZE) { (0.5 - 0.5 * cos(2 * PI * it / SIZE)).toFloat() }
    private val cosines = FloatArray(SIZE / 2) { cos(2 * PI * it / SIZE).toFloat() }
    private val sines = FloatArray(SIZE / 2) { -sin(2 * PI * it / SIZE).toFloat() }
    private val re = FloatArray(SIZE)
    private val im = FloatArray(SIZE)
    private val dbs = DoubleArray(SoundLevels.BARS)
    private val levels = FloatArray(SoundLevels.BARS)
    private var ceiling = -30.0

    /** One more sample; the levels every [HOP] samples, else null. */
    fun feed(x: Float, rate: Int): FloatArray? {
        ring[position] = x
        position = (position + 1) % SIZE
        if (++pending < HOP) return null
        pending = 0
        analyse(rate)
        return levels.copyOf()
    }

    private fun analyse(rate: Int) {
        for (k in 0 until SIZE) {
            re[k] = ring[(position + k) % SIZE] * window[k]
            im[k] = 0f
        }
        fft()
        val binHz = rate.toDouble() / SIZE
        val dt = HOP.toDouble() / rate
        val bars = SoundLevels.BARS
        var loudest = -120.0
        for (b in 0 until bars) {
            val lo = 40 * 400.0.pow(b.toDouble() / bars)
            val hi = 40 * 400.0.pow((b + 1.0) / bars)
            val i0 = max(1, (lo / binHz).toInt())
            val i1 = min(SIZE / 2 - 1, max(i0, (hi / binHz).toInt()))
            var e = 0.0
            for (k in i0..i1) e += re[k] * re[k] + im[k] * im[k]
            val db = 10 * log10(e / (i1 - i0 + 1) + 1e-12) + 4.5 * log2(sqrt(lo * hi) / 100)
            dbs[b] = db
            loudest = max(loudest, db)
        }
        ceiling = max(loudest, ceiling - 5 * dt)
        for (b in 0 until bars) {
            val v = ((dbs[b] - (ceiling - 48)) / 48).coerceIn(0.0, 1.0).pow(1.8)
            // Quick to rise, slower to fall: hits stand out, nothing flickers.
            val tau = if (v > levels[b]) 0.03 else 0.16
            levels[b] += ((v - levels[b]) * (1 - exp(-dt / tau))).toFloat()
        }
    }

    /** In place, radix 2. */
    private fun fft() {
        var j = 0
        for (i in 1 until SIZE) {
            var bit = SIZE shr 1
            while (j and bit != 0) { j = j xor bit; bit = bit shr 1 }
            j = j or bit
            if (i < j) {
                val r = re[i]; re[i] = re[j]; re[j] = r
                val m = im[i]; im[i] = im[j]; im[j] = m
            }
        }
        var length = 2
        while (length <= SIZE) {
            val half = length / 2
            val stride = SIZE / length
            var start = 0
            while (start < SIZE) {
                for (k in 0 until half) {
                    val wr = cosines[k * stride]
                    val wi = sines[k * stride]
                    val a = start + k
                    val b = a + half
                    val tr = re[b] * wr - im[b] * wi
                    val ti = re[b] * wi + im[b] * wr
                    re[b] = re[a] - tr
                    im[b] = im[a] - ti
                    re[a] += tr
                    im[a] += ti
                }
                start += length
            }
            length *= 2
        }
    }

    private companion object {
        const val SIZE = 2048
        const val HOP = 512
    }
}
