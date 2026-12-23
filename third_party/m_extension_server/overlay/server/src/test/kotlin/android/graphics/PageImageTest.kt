package android.graphics

import java.awt.image.BufferedImage
import java.awt.image.IndexColorModel
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import javax.imageio.ImageIO
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull

/** What extensions do to page images: cut, reorder, combine, recolour and encode them (BUG-6388). */
class PageImageTest {
    private val red = 0xFFFF0000.toInt()
    private val green = 0xFF00FF00.toInt()
    private val blue = 0xFF0000FF.toInt()
    private val white = 0xFFFFFFFF.toInt()
    private val clear = 0

    private val quad = intArrayOf(red, green, blue, white)

    private fun bitmap(
        width: Int,
        vararg colors: Int,
    ) = Bitmap.createBitmap(colors, width, colors.size / width, Bitmap.Config.ARGB_8888)

    private fun blank(
        width: Int,
        height: Int,
    ) = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)

    private fun Bitmap.pixels() = IntArray(width * height).also { getPixels(it, 0, width, 0, 0, width, height) }

    private fun png(image: BufferedImage) = ByteArrayOutputStream().also { ImageIO.write(image, "png", it) }.toByteArray()

    @Test
    fun `a bitmap made from pixels holds exactly those pixels`() {
        assertContentEquals(quad, bitmap(2, *quad).pixels())
    }

    @Test
    fun `offset and stride pick a window out of a larger pixel array`() {
        val rows = intArrayOf(clear, red, green, clear, clear, blue, white, clear)
        assertContentEquals(quad, Bitmap.createBitmap(rows, 1, 4, 2, 2, Bitmap.Config.ARGB_8888).pixels())
    }

    @Test
    fun `too few pixels are refused instead of leaving part of the page empty`() {
        assertFailsWith<ArrayIndexOutOfBoundsException> {
            Bitmap.createBitmap(intArrayOf(red), 2, 2, Bitmap.Config.ARGB_8888)
        }
        assertFailsWith<IllegalArgumentException> {
            Bitmap.createBitmap(intArrayOf(red), 0, 1, Bitmap.Config.ARGB_8888)
        }
    }

    @Test
    fun `setPixels writes only its own area`() {
        val page = bitmap(3, red, red, red, red, red, red)
        page.setPixels(intArrayOf(blue, white), 0, 1, 2, 0, 1, 2)
        assertContentEquals(intArrayOf(red, red, blue, red, red, white), page.pixels())
    }

    @Test
    fun `tiles drawn with reused rects end up in their places`() {
        val page = blank(2, 2)
        val canvas = Canvas(page)
        val src = Rect()
        val dst = Rect()
        // Swap the two columns of the quad.
        for (column in 0..1) {
            src.set(column, 0, column + 1, 2)
            dst.set(1 - column, 0, 2 - column, 2)
            canvas.drawBitmap(bitmap(2, *quad), src, dst, null)
        }
        assertContentEquals(intArrayOf(green, red, white, blue), page.pixels())
    }

    @Test
    fun `no source rect means the whole bitmap`() {
        val page = blank(4, 2)
        Canvas(page).drawBitmap(bitmap(2, red, green), null, Rect(0, 0, 4, 2), null)
        assertContentEquals(intArrayOf(red, red, green, green, red, red, green, green), page.pixels())
    }

    @Test
    fun `a source rect past the edge draws only the part that exists`() {
        val page = blank(4, 1)
        Canvas(page).drawBitmap(bitmap(2, red, green), Rect(1, 0, 3, 1), Rect(0, 0, 4, 1), null)
        assertContentEquals(intArrayOf(green, green, clear, clear), page.pixels())
    }

    @Test
    fun `a float destination places the bitmap like an int one`() {
        val page = blank(4, 1)
        Canvas(page).drawBitmap(bitmap(2, red, green), null, RectF(1f, 0f, 3f, 1f), Paint(Paint.FILTER_BITMAP_FLAG))
        assertContentEquals(intArrayOf(clear, red, green, clear), page.pixels())
    }

    @Test
    fun `a matrix mirrors around the tile centre and then moves the tile`() {
        val page = blank(4, 1)
        val matrix =
            Matrix().apply {
                postScale(-1f, 1f, 1f, 0.5f)
                postTranslate(2f, 0f)
            }
        Canvas(page).drawBitmap(bitmap(2, red, green), matrix, Paint())
        assertContentEquals(intArrayOf(clear, clear, green, red), page.pixels())
    }

    @Test
    fun `a colour matrix inverts the bitmap it is drawn with`() {
        val invert =
            floatArrayOf(-1f, 0f, 0f, 0f, 255f, 0f, -1f, 0f, 0f, 255f, 0f, 0f, -1f, 0f, 255f, 0f, 0f, 0f, 1f, 0f)
        val page = blank(2, 1)
        val paint = Paint().apply { colorFilter = ColorMatrixColorFilter(ColorMatrix(invert)) }
        Canvas(page).drawBitmap(bitmap(2, red, white), 0f, 0f, paint)
        assertContentEquals(intArrayOf(0xFF00FFFF.toInt(), 0xFF000000.toInt()), page.pixels())
    }

    @Test
    fun `restore undoes the clip together with the transform`() {
        val page = blank(3, 1)
        val canvas = Canvas(page)
        assertEquals(3 to 1, canvas.width to canvas.height)
        canvas.save()
        canvas.translate(1f, 0f)
        canvas.clipRect(0f, 0f, 1f, 1f)
        canvas.drawBitmap(bitmap(3, red, red, red), 0f, 0f, null)
        canvas.restore()
        assertContentEquals(intArrayOf(clear, red, clear), page.pixels())
        canvas.drawBitmap(bitmap(3, blue, blue, blue), 0f, 0f, null)
        assertContentEquals(intArrayOf(blue, blue, blue), page.pixels())
    }

    @Test
    fun `palette and grey pages decode to true colour`() {
        val palette = IndexColorModel(1, 2, byteArrayOf(0, -1), byteArrayOf(0, 0), byteArrayOf(0, 0))
        val indexed = BufferedImage(2, 1, BufferedImage.TYPE_BYTE_BINARY, palette).apply { setRGB(1, 0, red) }
        val grey = BufferedImage(1, 1, BufferedImage.TYPE_BYTE_GRAY).apply { raster.setSample(0, 0, 0, 128) }

        val page = assertNotNull(BitmapFactory.decodeStream(ByteArrayInputStream(png(indexed)), null, BitmapFactory.Options()))
        assertContentEquals(intArrayOf(0xFF000000.toInt(), red), page.pixels())
        // An overlay in a colour the palette does not have keeps that colour.
        Canvas(page).drawBitmap(bitmap(1, green), 0f, 0f, null)
        assertContentEquals(intArrayOf(green, red), page.pixels())
        assertContentEquals(intArrayOf(green), Bitmap.createBitmap(page, 0, 0, 1, 1).pixels())

        val greyPage = png(grey).let { BitmapFactory.decodeByteArray(it, 0, it.size) }
        assertContentEquals(intArrayOf(0xFF808080.toInt()), greyPage.pixels())
        assertEquals(Bitmap.Config.ARGB_8888, greyPage.config)
    }

    @Test
    fun `decoding honours the byte range and answers null for something that is no image`() {
        val image = png(bitmap(2, *quad).image)
        val padded = ByteArray(7) + image + ByteArray(5)
        val options = BitmapFactory.Options().apply { inMutable = true }
        assertContentEquals(quad, BitmapFactory.decodeByteArray(padded, 7, image.size, options).pixels())
        assertNull(BitmapFactory.decodeByteArray(ByteArray(64), 0, 64))
    }

    @Test
    fun `a rebuilt page encodes to every format extensions ask for`() {
        val page = bitmap(16, *IntArray(256) { red })
        for (format in listOf(Bitmap.CompressFormat.JPEG, Bitmap.CompressFormat.PNG, Bitmap.CompressFormat.WEBP)) {
            val bytes = ByteArrayOutputStream().also { page.compress(format, 90, it) }.toByteArray()
            val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            assertEquals(16 to 16, decoded.width to decoded.height, "$format")
        }
    }

    @Test
    fun `a rect copies the rect it is given`() {
        val rect = Rect(1, 2, 7, 5)
        assertEquals(rect, Rect(rect))
        assertEquals(6 to 3, rect.width() to rect.height())
        assertEquals(4f to 3.5f, rect.exactCenterX() to rect.exactCenterY())
        rect.inset(1, 1)
        assertEquals(Rect(2, 3, 6, 4), rect)
        assertEquals(true, Rect(3, 0, 3, 9).isEmpty)
    }
}
