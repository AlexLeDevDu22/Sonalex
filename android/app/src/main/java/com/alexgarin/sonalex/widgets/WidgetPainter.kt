package com.alexgarin.sonalex.widgets

import android.content.res.Resources
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.SweepGradient
import android.graphics.Typeface
import kotlin.math.max
import kotlin.math.min

/** A widget's size on the Home Screen, in dp. */
data class WidgetSize(val w: Int, val h: Int) {
    val large get() = h >= 250 && w >= 220
    val small get() = w < 240 && !large
    /** Around the content; tighter on a very low widget. */
    val pad get() = if (h < 130) 10 else 16
    /** Songs listed under the first one of On Repeat (0: too low for a list, a row of covers instead). */
    val listed get() = ((h - 138) / 40).coerceIn(0, 4).let { if (it < 2) 0 else it }
}

/** The pictures behind the widgets' texts, at their exact size, corners included. All sizes in dp. */
object WidgetPainter {
    private const val VIOLET = 0xFFB8A1FF.toInt()
    private val smooth get() = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)

    private fun page(s: WidgetSize, draw: Canvas.() -> Unit): Bitmap {
        val density = Resources.getSystem().displayMetrics.density
        val scale = min(density, 1000f / max(s.w, s.h))
        val inside = Bitmap.createBitmap((s.w * scale).toInt().coerceAtLeast(1), (s.h * scale).toInt().coerceAtLeast(1), Bitmap.Config.ARGB_8888)
        Canvas(inside).apply { scale(scale, scale); draw() }
        val out = Bitmap.createBitmap(inside.width, inside.height, Bitmap.Config.ARGB_8888)
        val paint = smooth.apply { shader = BitmapShader(inside, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP) }
        val r = 22f * scale
        Canvas(out).drawRoundRect(0f, 0f, out.width.toFloat(), out.height.toFloat(), r, r, paint)
        return out
    }

    // MARK: Pieces

    /** Fills `r`, cropped around the center (or the top). */
    private fun Canvas.picture(b: Bitmap?, r: RectF, radius: Float = 0f, shadow: Boolean = false, top: Boolean = false) {
        if (shadow) {
            // Stacked translucent outlines: a soft shadow without a software blur.
            val p = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(16, 0, 0, 0) }
            for (i in 1..8) drawRoundRect(r.left - i, r.top - i + 4, r.right + i, r.bottom + i + 4, radius + i, radius + i, p)
        }
        val paint = smooth
        if (b == null) {
            paint.shader = LinearGradient(r.left, r.top, r.right, r.bottom, 0xFF7C5CFF.toInt(), 0xFF45298C.toInt(), Shader.TileMode.CLAMP)
        } else {
            val scale = max(r.width() / b.width, r.height() / b.height)
            val m = Matrix()
            m.setScale(scale, scale)
            m.postTranslate(r.centerX() - b.width * scale / 2, if (top) r.top else r.centerY() - b.height * scale / 2)
            paint.shader = BitmapShader(b, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply { setLocalMatrix(m) }
        }
        drawRoundRect(r, radius, radius, paint)
    }

    /** The cover dissolved into fields of color, like the lock screen of the Mac. */
    private fun Canvas.backdrop(s: WidgetSize, b: Bitmap?) {
        val r = RectF(0f, 0f, s.w.toFloat(), s.h.toFloat())
        val paint = smooth
        if (b == null) {
            paint.shader = LinearGradient(0f, 0f, r.right, r.bottom, 0xFF402C7A.toInt(), 0xFF17122B.toInt(), Shader.TileMode.CLAMP)
            drawRect(r, paint)
        } else {
            val soft = blurred(b)
            val saturate = ColorMatrix().apply { setSaturation(1.6f) }
            saturate.postConcat(ColorMatrix().apply { setScale(0.52f, 0.52f, 0.52f, 1f) })
            paint.colorFilter = ColorMatrixColorFilter(saturate)
            val side = max(r.width(), r.height()) * 1.15f
            drawBitmap(soft, null, RectF(r.centerX() - side / 2, r.centerY() - side / 2, r.centerX() + side / 2, r.centerY() + side / 2), paint)
        }
        val veil = Paint().apply { shader = LinearGradient(0f, 0f, r.right, r.bottom, 0x05000000, 0x52000000, Shader.TileMode.CLAMP) }
        drawRect(r, veil)
    }

    private fun blurred(b: Bitmap): Bitmap {
        val n = 48
        var px = IntArray(n * n)
        Bitmap.createScaledBitmap(Bitmap.createScaledBitmap(b, 144, 144, true), n, n, true).getPixels(px, 0, n, 0, 0, n, n)
        val radius = 6
        repeat(3) {
            for (vertical in listOf(false, true)) {
                val out = IntArray(n * n)
                for (y in 0 until n) for (x in 0 until n) {
                    var r = 0; var g = 0; var bl = 0
                    for (k in -radius..radius) {
                        val c = if (vertical) px[(y + k).coerceIn(0, n - 1) * n + x] else px[y * n + (x + k).coerceIn(0, n - 1)]
                        r += Color.red(c); g += Color.green(c); bl += Color.blue(c)
                    }
                    val d = 2 * radius + 1
                    out[y * n + x] = Color.rgb(r / d, g / d, bl / d)
                }
                px = out
            }
        }
        return Bitmap.createBitmap(px, n, n, Bitmap.Config.ARGB_8888)
    }

    /** The picture in `r`, fading out from `from` to its end (downwards, or to the right). */
    private fun Canvas.melting(b: Bitmap?, r: RectF, from: Float, sideways: Boolean = false) {
        val layer = saveLayer(r, null)
        picture(b, r, top = sideways)
        val fade = Paint().apply {
            xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_IN)
            shader = LinearGradient(r.left, r.top, if (sideways) r.right else r.left, if (sideways) r.top else r.bottom,
                intArrayOf(Color.BLACK, Color.BLACK, Color.TRANSPARENT), floatArrayOf(0f, from, 0.97f), Shader.TileMode.CLAMP)
        }
        drawPaint(fade)  // the whole layer: a rect's own soft edge would leave a hairline
        restoreToCount(layer)
    }

    private fun Canvas.rank(n: Int, x: Float, baseline: Float, size: Float) {
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.create("sans-serif-black", Typeface.NORMAL)
            textSize = size
            shader = LinearGradient(0f, baseline - size * 0.72f, 0f, baseline, Color.WHITE, 0x66FFFFFF, Shader.TileMode.CLAMP)
        }
        drawText("$n", x, baseline, p)
    }

    // MARK: Widgets

    /** The cover, edge to edge, darker under the text. */
    fun full(s: WidgetSize, art: Bitmap?) = page(s) {
        val h = s.h.toFloat()
        picture(art, RectF(0f, 0f, s.w.toFloat(), h))
        val dark = Paint().apply {
            shader = LinearGradient(0f, 0f, 0f, h, intArrayOf(0, 0, 0x9E000000.toInt(), 0xC7000000.toInt()), floatArrayOf(0f, 0.35f, 0.76f, 1f), Shader.TileMode.CLAMP)
        }
        drawRect(0f, 0f, s.w.toFloat(), h, dark)
    }

    fun sideWidth(s: WidgetSize) = min(s.h - 2 * s.pad, (s.w * 0.42f).toInt())

    /** A square cover on the left. */
    fun side(s: WidgetSize, art: Bitmap?) = page(s) {
        backdrop(s, art)
        val side = sideWidth(s).toFloat()
        val y = (s.h - side) / 2
        picture(art, RectF(16f, y, 16f + side, y + side), 12f, shadow = true)
    }

    /** The cover on the upper part, melting into its own colors. */
    fun top(s: WidgetSize, art: Bitmap?, part: Float) = page(s) {
        backdrop(s, art)
        melting(art, RectF(0f, 0f, s.w.toFloat(), s.h * part), 0.55f)
    }

    fun vinylSide(s: WidgetSize) = min((s.h - 2 * s.pad).toFloat(), s.w * 0.36f)

    /** The record, half out of its sleeve. */
    fun vinyl(s: WidgetSize, art: Bitmap?) = page(s) {
        backdrop(s, art)
        val side = vinylSide(s)
        val y = (s.h - side) / 2
        val r = side * 0.46f
        val cx = 16f + side * 0.45f + r
        val cy = s.h / 2f
        val p = smooth
        p.color = 0xFF17171A.toInt()
        drawCircle(cx, cy, r, p)
        p.style = Paint.Style.STROKE
        p.strokeWidth = 0.7f
        p.color = 0x14FFFFFF
        for (i in 0 until 9) drawCircle(cx, cy, r * (0.42f + i * 0.063f), p)
        p.style = Paint.Style.FILL
        p.color = Color.BLACK
        p.shader = SweepGradient(cx, cy, intArrayOf(0, 0, 0x33FFFFFF, 0, 0, 0x33FFFFFF, 0, 0), floatArrayOf(0f, 0.05f, 0.13f, 0.22f, 0.55f, 0.63f, 0.72f, 1f))
        drawCircle(cx, cy, r, p)
        val label = r * 0.36f
        picture(art, RectF(cx - label, cy - label, cx + label, cy + label), label)
        picture(art, RectF(16f, y, 16f + side, y + side), 10f, shadow = true)
    }

    /** Four covers in a row, their rank tucked behind them. */
    fun shelf(s: WidgetSize, arts: List<Bitmap?>) = page(s) {
        backdrop(s, arts.firstOrNull())
        val column = (s.w - 28f) / 4
        // Between the header and the two lines of text at the bottom.
        val height = max(30f, s.h - 42f - 14f - 32f)
        val width = min(column - 26f, height)
        val y = 42f + height - min(height, width * 1.12f)  // right above the titles
        arts.forEachIndexed { i, art ->
            val x = 14f + i * column
            val r = RectF(x + 22f, y, x + 22f + width, y + min(height, width * 1.12f))
            rank(i + 1, x - 1f, r.bottom - 2f, min(width, 62f) * 0.95f)
            picture(art, r, 9f, shadow = true)
        }
    }

    /** The first song's cover on top, then the four others in a list. */
    fun ranking(s: WidgetSize, arts: List<Bitmap?>) = page(s) {
        backdrop(s, arts.firstOrNull())
        val first = s.h - 18f - s.listed * 40f  // where the list starts
        melting(arts.firstOrNull(), RectF(0f, 0f, s.w.toFloat(), first + 6f), 0.42f)
        val dark = Paint().apply { shader = LinearGradient(0f, 0f, 0f, 60f, 0x5A000000, 0, Shader.TileMode.CLAMP) }
        drawRect(0f, 0f, s.w.toFloat(), 60f, dark)
        rank(1, 16f, first - 14f, 62f)
        val number = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.create("sans-serif-black", Typeface.NORMAL)
            textSize = 15f
            textAlign = Paint.Align.CENTER
            color = 0xA6FFFFFF.toInt()
        }
        arts.drop(1).take(s.listed).forEachIndexed { i, art ->
            val y = first + i * 40f
            drawText("${i + 2}", 26f, y + 25.5f, number)
            picture(art, RectF(43f, y + 3f, 77f, y + 37f), 7f)
        }
    }

    /** The artist on the left, melting to the right. */
    fun portrait(s: WidgetSize, art: Bitmap?) = page(s) {
        backdrop(s, art)
        melting(art, RectF(0f, 0f, s.w * 0.6f, s.h.toFloat()), 0.55f, sideways = true)
    }

    /** The liveliest color of the cover, lifted; the app's violet for a black and white one. */
    fun tint(b: Bitmap?): Int {
        b ?: return VIOLET
        val n = 16
        val px = IntArray(n * n)
        Bitmap.createScaledBitmap(b, n, n, true).getPixels(px, 0, n, 0, 0, n, n)
        val hsv = FloatArray(3)
        var best = 0f
        var hue = 0f
        var saturation = 0f
        for (c in px) {
            Color.colorToHSV(c, hsv)
            val score = hsv[1] * (0.35f + hsv[2])
            if (score > best) { best = score; hue = hsv[0]; saturation = hsv[1] }
        }
        return if (saturation > 0.2f) Color.HSVToColor(floatArrayOf(hue, min(saturation, 0.55f), 1f)) else VIOLET
    }
}
