package app.fushi.reader.widgets

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.min
import androidx.compose.ui.unit.sp
import androidx.glance.GlanceModifier
import androidx.glance.GlanceTheme
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.LocalContext
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.layout.Alignment
import androidx.glance.layout.Column
import androidx.glance.layout.ContentScale
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.width
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import app.fushi.reader.R
import kotlin.math.roundToInt

// Widgets in this file: Continue learning and Library shelf. Shared helpers live in
// WidgetCommon.kt; the other widgets are in WidgetsToday.kt / SrsWidget.kt / VocabWidget.kt /
// ShortcutsWidget.kt.

// ---------------------------------------------------------------------------
// Continue learning
// ---------------------------------------------------------------------------

class ContinueWidget : FushiGlanceWidget() {
    override val options: Set<WidgetOption> = setOf(WidgetOption.PRIVACY)

    @Composable
    override fun Content(context: Context, snapshot: WidgetSnapshot?, cfg: WidgetConfig) {
        val item = snapshot?.continueItem
        val hide = cfg.hideTitles(snapshot)
        if (snapshot == null || item == null) {
            SetupHint(snapshot, "Open a book, manga or video in Fushi to continue here")
        } else {
            ContinueContent(snapshot, item, hide)
        }
    }
}

private val WHITE: ColorProvider = ColorProvider(Color.White)
private val WHITE_SUB: ColorProvider = ColorProvider(Color.White.copy(alpha = 0.85f))

/**
 * The only card colored by its content: dark ground taken from the cover, white text, the cover
 * upright beside it. Without a cover the ground comes from the title, which also fills the cover's
 * place. The colors are fixed, so it looks the same in the light and the dark theme.
 */
@Composable
private fun ContinueContent(snapshot: WidgetSnapshot, item: WidgetMedia, hide: Boolean) {
    val size = sizeClass()
    val kindLabel = snapshot.kindLabel(item.kind)
    // Privacy: the kind label stands in for the title, and there is no cover (nor its color).
    val title = if (hide) kindLabel else item.title
    val ground = remember(item.cover, title, hide) {
        (if (hide) null else WidgetCovers.cardColor(item.cover)) ?: WidgetCovers.titleColor(title)
    }
    val aspect = remember(item.cover, hide) {
        (if (hide) null else WidgetCovers.aspect(item.cover)) ?: WidgetCovers.BOOK_ASPECT
    }
    WidgetRoot(url = mediaUrl(item), color = ColorProvider(Color(ground))) {
        if (!size.wide && size.tall) {
            // Narrow and tall: the cover above the text.
            val coverH = min(size.innerH - 104.dp, size.innerW / aspect)
            Column(modifier = GlanceModifier.fillMaxSize()) {
                Cover(item, coverH * aspect, coverH, hide, blockColor = WidgetCovers.lighten(ground))
                Spacer(GlanceModifier.height(10.dp))
                ContinueText(snapshot, item, title, hide, size.innerW, size.innerH - coverH - 10.dp, ground)
            }
        } else {
            val coverH = min(min(size.innerH, 240.dp), size.innerW * (if (size.wide) 0.4f else 0.36f) / aspect)
            val coverW = coverH * aspect
            Row(modifier = GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                Cover(item, coverW, coverH, hide, blockColor = WidgetCovers.lighten(ground))
                Spacer(GlanceModifier.width(16.dp))
                ContinueText(snapshot, item, title, hide, size.innerW - coverW - 16.dp, size.innerH, ground)
            }
        }
    }
}

/** Text side of the card in a [w] x [h] area; lines are dropped (never cut) as it gets shorter. */
@Composable
private fun ContinueText(
    snapshot: WidgetSnapshot,
    item: WidgetMedia,
    title: String,
    hide: Boolean,
    w: Dp,
    h: Dp,
    ground: Int,
) {
    // Rounded, like the Continue cards in the app, so the widget and the app agree. Started but
    // under 1% must not read "0%".
    val percent = (item.progress * 100).roundToInt().let { if (it == 0 && item.progress > 0f) 1 else it }
    val position = item.position.ifEmpty { "$percent%" }
    val hero = h >= 170.dp && w >= 130.dp
    val titleSp = if (hero) 24 else if (h >= 100.dp) 18 else 16
    val overline = if (hide) snapshot.label("resume") else "${snapshot.label("resume")} · ${snapshot.kindLabel(item.kind)}"
    // Time to finish: only present when Dart could estimate it honestly.
    val details = listOf(if (hide) "" else item.subtitle, item.remaining).filter { it.isNotEmpty() }
    val oneLine = details.joinToString(" · ")
    val split = details.size > 1 && GoalsLayoutPolicy.estimateTextWidth(oneLine, 12) > w.value

    // Height left for the optional lines once overline, one title line and the wave are placed.
    var left = h.value - lineH(12) - lineH(titleSp) - WidgetCovers.WAVE_HEIGHT - lineH(12) - 4f
    if (hero) left -= 58f
    val detailLines = (if (split) 2 else if (oneLine.isEmpty()) 0 else 1).coerceAtMost((left / lineH(12)).toInt().coerceAtLeast(0))
    left -= detailLines * lineH(12)
    val titleLines = 1 + (left / lineH(titleSp)).toInt().coerceIn(0, if (hero) 2 else 1)
    left -= (titleLines - 1) * lineH(titleSp)
    val showLast = item.lastActive.isNotEmpty() && left >= lineH(12) + 6f

    Column(modifier = GlanceModifier.fillMaxSize()) {
        Label(overline, WHITE_SUB)
        Text(
            title,
            maxLines = titleLines,
            style = TextStyle(color = WHITE, fontSize = titleSp.sp, fontWeight = FontWeight.Bold),
        )
        if (detailLines == 2) {
            details.forEach { Label(it, WHITE_SUB) }
        } else if (detailLines == 1) {
            // No room for both: the time left says more than the author does.
            Label(if (split) details.last() else oneLine, WHITE_SUB)
        }
        if (showLast) Label(item.lastActive, WHITE_SUB)
        Spacer(GlanceModifier.defaultWeight())
        ContinueProgress(item.progress, position, w)
        if (hero) {
            Spacer(GlanceModifier.height(12.dp))
            MainButton(snapshot.label("resume"), color = WHITE, onColor = ColorProvider(Color(ground)))
        }
    }
}

/** Own column: Glance silently drops children past ten in one. */
@Composable
private fun ContinueProgress(progress: Float, position: String, w: Dp) {
    val density = coverDensity(LocalContext.current)
    val wave = remember(progress, w) { WidgetCovers.wave(progress, (w.value * density).roundToInt(), density) }
    Column(modifier = GlanceModifier.fillMaxWidth()) {
        Text(position, maxLines = 1, style = TextStyle(color = WHITE, fontSize = 12.sp, fontWeight = FontWeight.Bold))
        Spacer(GlanceModifier.height(3.dp))
        Image(
            provider = ImageProvider(wave),
            contentDescription = null,
            contentScale = ContentScale.FillBounds,
            modifier = GlanceModifier.fillMaxWidth().height(WidgetCovers.WAVE_HEIGHT.dp),
        )
    }
}

class ContinueReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = ContinueWidget()
}

// ---------------------------------------------------------------------------
// Library shelf
// ---------------------------------------------------------------------------

class ShelfWidget : FushiGlanceWidget() {
    override val options: Set<WidgetOption> = setOf(WidgetOption.PRIVACY)

    @Composable
    override fun Content(context: Context, snapshot: WidgetSnapshot?, cfg: WidgetConfig) {
        val hide = cfg.hideTitles(snapshot)
        val items = snapshot?.shelf.orEmpty().take(4)
        if (snapshot == null || items.isEmpty()) {
            SetupHint(snapshot, "Open something in Fushi to fill your shelf")
        } else {
            ShelfContent(context, snapshot, items, hide)
        }
    }
}

@Composable
private fun ShelfContent(context: Context, snapshot: WidgetSnapshot, items: List<WidgetMedia>, hide: Boolean) {
    val size = sizeClass()
    WidgetRoot(url = null) {
        Column(modifier = GlanceModifier.fillMaxSize()) {
            CardTitle(snapshot.label("recent"), R.drawable.ic_widget_books)
            Spacer(GlanceModifier.height(8.dp))
            CoverRow(
                context = context,
                items = items.map { CoverCell(it, if (hide) snapshot.kindLabel(it.kind) else it.title, if (hide) "" else it.remaining, mediaUrl(it)) },
                hide = hide,
                width = size.innerW,
                height = size.innerH - TITLE_HEIGHT - 8.dp,
                target = if (size.wide) 4 else 2,
            )
        }
    }
}

/** One cover of a [CoverRow]: [note] is a second, quieter line shown where there is room. */
internal class CoverCell(val media: WidgetMedia, val title: String, val note: String, val url: String)

/**
 * Covers standing side by side with their title underneath, [target] places wide (fewer on a narrow
 * widget instead of squeezing them), all at the same book ratio so they line up.
 */
@Composable
internal fun CoverRow(context: Context, items: List<CoverCell>, hide: Boolean, width: Dp, height: Dp, target: Int) {
    val cellW = (width - COVER_GAP * (target - 1)) / target
    val textH = (lineH(12) + 4f).dp
    val noteH = lineH(11).dp
    val fullH = cellW / WidgetCovers.BOOK_ASPECT
    val notes = height >= fullH + textH + noteH
    val coverH = min(height - textH - (if (notes) noteH else 0.dp), fullH)
    val shown = items.take(target)
    Row(modifier = GlanceModifier.fillMaxWidth()) {
        shown.forEachIndexed { index, cell ->
            if (index > 0) Spacer(GlanceModifier.width(COVER_GAP))
            Column(modifier = GlanceModifier.defaultWeight().clickable(openLink(context, cell.url))) {
                Cover(cell.media, coverH * WidgetCovers.BOOK_ASPECT, coverH, hide)
                Spacer(GlanceModifier.height(4.dp))
                Text(
                    cell.title,
                    maxLines = 1,
                    style = TextStyle(color = GlanceTheme.colors.onSurface, fontSize = 12.sp, fontWeight = FontWeight.Medium),
                )
                if (notes && cell.note.isNotEmpty()) Label(cell.note, size = 11)
            }
        }
        // Keep covers a constant width when fewer than the target are available.
        repeat((target - shown.size).coerceAtLeast(0)) {
            Spacer(GlanceModifier.width(COVER_GAP))
            Spacer(GlanceModifier.defaultWeight())
        }
    }
}

private val COVER_GAP: Dp = 12.dp

class ShelfReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = ShelfWidget()
}
