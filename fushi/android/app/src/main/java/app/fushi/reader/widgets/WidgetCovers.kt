package app.fushi.reader.widgets

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.util.LruCache
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.graphics.ColorUtils
import androidx.glance.ColorFilter
import androidx.glance.GlanceModifier
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.LocalContext
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.ContentScale
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.layout.width
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import app.fushi.reader.R
import java.io.File
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

// Covers of the media widgets: drawn upright at exactly the size they are shown at, with the
// corners already in the bitmap (corner clipping only exists on Android 12+), plus the card color
// taken from the cover and the stand-in for media without one.

internal object WidgetCovers {
    /** Shared across the sizes / instances rendered in one go, so a cover travels only once per parcel. */
    private val bitmaps = object : LruCache<String, Bitmap>(8 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap): Int = value.byteCount
    }
    private val colors = LruCache<String, Int>(64)

    private fun key(path: String): String = path + "|" + File(path).lastModified()

    private fun bounds(path: String?): BitmapFactory.Options? {
        if (path.isNullOrEmpty()) return null
        return try {
            if (!File(path).isFile) return null
            BitmapFactory.Options().apply { inJustDecodeBounds = true }
                .also { BitmapFactory.decodeFile(path, it) }
                .takeIf { it.outWidth > 0 && it.outHeight > 0 }
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * Width / height the cover is shown at: its own ratio, limited to [MIN_ASPECT]..[MAX_ASPECT]
     * (video stills are cropped to a square instead of eating the text). Null = no usable cover.
     */
    fun aspect(path: String?): Float? =
        bounds(path)?.let { (it.outWidth.toFloat() / it.outHeight).coerceIn(MIN_ASPECT, MAX_ASPECT) }

    /** The cover center-cropped to [wPx] x [hPx] with rounded corners; [spine] adds a book's fold. */
    fun load(path: String?, wPx: Int, hPx: Int, radiusPx: Float, spine: Boolean): Bitmap? {
        val b = bounds(path) ?: return null
        val w = wPx.coerceIn(1, MAX_EDGE)
        val h = hPx.coerceIn(1, MAX_EDGE)
        val key = "${key(path!!)}|$w|$h|$radiusPx|$spine"
        bitmaps.get(key)?.let { return it }
        return try {
            var sample = 1
            while (b.outWidth / (sample * 2) >= w && b.outHeight / (sample * 2) >= h) sample *= 2
            val src = BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
            val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val scale = max(w.toFloat() / src.width, h.toFloat() / src.height)
            val shader = BitmapShader(src, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply {
                setLocalMatrix(
                    Matrix().apply {
                        setScale(scale, scale)
                        postTranslate((w - src.width * scale) / 2f, (h - src.height * scale) / 2f)
                    },
                )
            }
            val canvas = Canvas(out)
            val rect = RectF(0f, 0f, w.toFloat(), h.toFloat())
            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
            paint.shader = shader
            canvas.drawRoundRect(rect, radiusPx, radiusPx, paint)
            if (spine) {
                paint.shader = LinearGradient(
                    0f, 0f, w * 0.09f, 0f,
                    intArrayOf(0x44000000, 0x33FFFFFF, 0x22000000, 0x00000000),
                    floatArrayOf(0f, 0.28f, 0.55f, 1f),
                    Shader.TileMode.CLAMP,
                )
                canvas.drawRoundRect(rect, radiusPx, radiusPx, paint)
            }
            out.also { bitmaps.put(key, it) }
        } catch (_: Throwable) {
            null
        }
    }

    /** Dark card color taken from the cover (white text on it stays readable); null = no cover. */
    fun cardColor(path: String?): Int? {
        val b = bounds(path) ?: return null
        val key = key(path!!)
        colors.get(key)?.let { return it }
        return try {
            var sample = 1
            while (min(b.outWidth, b.outHeight) / (sample * 2) >= 32) sample *= 2
            val src = BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
            val small = Bitmap.createScaledBitmap(src, 32, 32, true)
            val px = IntArray(32 * 32)
            small.getPixels(px, 0, 32, 0, 0, 32, 32)
            cardColor(px).also { colors.put(key, it) }
        } catch (_: Throwable) {
            null
        }
    }

    /** The cover's strongest hue, darkened; covers without one (black and white) give a plain slate. */
    private fun cardColor(pixels: IntArray): Int {
        val weight = FloatArray(HUE_BINS)
        val hue = FloatArray(HUE_BINS)
        val sat = FloatArray(HUE_BINS)
        val hsl = FloatArray(3)
        for (p in pixels) {
            ColorUtils.colorToHSL(p, hsl)
            // Vivid mid-tones count, near-white / near-black / grey do not.
            val w = hsl[1] * (1f - abs(2f * hsl[2] - 1f))
            if (w < 0.08f) continue
            val i = (hsl[0] / 360f * HUE_BINS).toInt().coerceIn(0, HUE_BINS - 1)
            weight[i] += w
            hue[i] += w * hsl[0]
            sat[i] += w * hsl[1]
        }
        val best = weight.indices.maxByOrNull { weight[it] } ?: 0
        if (weight[best] < pixels.size * 0.01f) return darkCard(220f, 0.12f)
        return darkCard(hue[best] / weight[best], sat[best] / weight[best])
    }

    private fun darkCard(hue: Float, saturation: Float): Int {
        val hsl = floatArrayOf(hue, saturation.coerceIn(0.1f, 0.6f), 0.3f)
        var color = ColorUtils.HSLToColor(hsl)
        // Same perceived darkness for every hue: 7:1 against white.
        while (ColorUtils.calculateLuminance(color) > 0.10 && hsl[2] > 0.1f) {
            hsl[2] -= 0.01f
            color = ColorUtils.HSLToColor(hsl)
        }
        return color
    }

    /** Stable card color for media without a cover, from its title. */
    fun titleColor(title: String): Int = darkCard(Math.floorMod(title.hashCode(), 12) * 30f + 10f, 0.42f)

    /** The block the title sits on when there is no cover: one step lighter than its card. */
    fun lighten(color: Int): Int = ColorUtils.blendARGB(color, android.graphics.Color.WHITE, 0.16f)

    /** Wavy played part + flat rest, white. [wPx] should be the width it is shown at. */
    fun wave(frac: Float, wPx: Int, density: Float): Bitmap {
        val w = wPx.coerceIn(8, MAX_EDGE * 2)
        val h = (WAVE_HEIGHT * density).roundToInt()
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val stroke = 4f * density
        val mid = h / 2f
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = stroke
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
            color = android.graphics.Color.WHITE
        }
        val start = stroke / 2f
        val end = w - stroke / 2f
        val x = start + (end - start) * frac.coerceIn(0f, 1f)
        val gap = 8f * density
        val restFrom = if (frac > 0f) x + gap else start
        if (restFrom < end) {
            paint.alpha = 69
            canvas.drawLine(restFrom, mid, end, mid, paint)
            paint.alpha = 255
        }
        if (frac > 0f) {
            val path = Path().apply { moveTo(start, mid) }
            var px = start
            while (px < x) {
                path.lineTo(px, mid + 2.4f * density * sin((px - start) / density / 5f))
                px += density
            }
            path.lineTo(max(x, start + 0.1f), mid + 2.4f * density * sin((x - start) / density / 5f))
            canvas.drawPath(path, paint)
        }
        return bmp
    }

    const val MIN_ASPECT = 0.6f
    const val MAX_ASPECT = 1f
    /** Usual book cover ratio, used for the stand-in block. */
    const val BOOK_ASPECT = 0.703f
    const val WAVE_HEIGHT = 10
    private const val MAX_EDGE = 640
    private const val HUE_BINS = 24
}

private fun kindIcon(kind: String): Int = when (kind) {
    "video" -> R.drawable.ic_widget_video
    "manga" -> R.drawable.ic_widget_manga
    "music", "audiobook", "game" -> R.drawable.ic_widget_play
    else -> R.drawable.ic_widget_books
}

/**
 * An upright cover of exactly [width] x [height]. Without a cover the title is set on a color block
 * ([blockColor], default derived from the title); [hidden] (privacy) shows the kind's icon instead.
 */
@Composable
internal fun Cover(
    media: WidgetMedia,
    width: Dp,
    height: Dp,
    hidden: Boolean = false,
    radius: Dp = if (height >= 80.dp) 6.dp else 4.dp,
    blockColor: Int? = null,
) {
    val context = LocalContext.current
    val density = coverDensity(context)
    val spine = media.kind == "book" || media.kind == "manga"
    val bitmap = remember(media.cover, width, height, hidden) {
        if (hidden) {
            null
        } else {
            WidgetCovers.load(
                media.cover,
                (width.value * density).roundToInt(),
                (height.value * density).roundToInt(),
                radius.value * density,
                spine,
            )
        }
    }
    val box = GlanceModifier.width(width).height(height)
    if (bitmap != null) {
        Image(
            provider = ImageProvider(bitmap),
            contentDescription = media.title,
            contentScale = ContentScale.FillBounds,
            modifier = box,
        )
        return
    }
    val block = blockColor ?: WidgetCovers.titleColor(if (hidden) media.kind else media.title)
    val small = width < 48.dp
    Box(
        modifier = box.fill(ColorProvider(Color(block)), radius),
        contentAlignment = if (hidden) Alignment.Center else Alignment.TopStart,
    ) {
        if (hidden) {
            Image(
                provider = ImageProvider(kindIcon(media.kind)),
                contentDescription = null,
                colorFilter = ColorFilter.tint(ColorProvider(Color.White)),
                modifier = GlanceModifier.size(if (small) 18.dp else 26.dp),
            )
        } else {
            val sp = if (small) 9 else if (width < 72.dp) 11 else if (width < 90.dp) 14 else 17
            Text(
                media.title,
                maxLines = ((height.value - 8f) / (sp * 1.45f)).toInt().coerceIn(1, 6),
                modifier = GlanceModifier.fillMaxSize().padding(if (small) 4.dp else 7.dp),
                style = TextStyle(color = ColorProvider(Color.White), fontSize = sp.sp, fontWeight = FontWeight.Bold),
            )
        }
    }
}

/** Bitmap pixels per dp: the screen's own density, capped so big covers stay small in the parcel. */
internal fun coverDensity(context: Context): Float = context.resources.displayMetrics.density.coerceIn(1f, 2.75f)
