package app.fushi.reader.widgets

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.GlanceModifier
import androidx.glance.GlanceTheme
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.layout.Alignment
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.width
import androidx.glance.semantics.contentDescription
import androidx.glance.semantics.semantics
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import app.fushi.reader.R

// Widgets in this file: Downloads and On deck (media-server items). Both only render the snapshot
// Flutter pushes (`downloads` / `onDeck` blocks, docs/agent/android-widgets.md).


/** While tasks run the app pushes every ~5 s; a snapshot older than this is shown "as of <age>". */
private const val DOWNLOADS_STALE_MS = 90_000L

// ---------------------------------------------------------------------------
// Downloads
// ---------------------------------------------------------------------------

class DownloadsWidget : FushiGlanceWidget() {
    override val options: Set<WidgetOption> = setOf(WidgetOption.PRIVACY)

    @Composable
    override fun Content(context: Context, snapshot: WidgetSnapshot?, cfg: WidgetConfig) {
        val d = snapshot?.downloads
        if (snapshot == null || d == null || d.count <= 0) {
            MessageHint(snapshot.label("noDownloads"), WidgetLinks.DOWNLOADS)
        } else {
            DownloadsContent(context, snapshot, d, cfg.hideTitles(snapshot))
        }
    }
}

@Composable
private fun DownloadsContent(context: Context, s: WidgetSnapshot, d: WidgetDownloads, hide: Boolean) {
    val size = sizeClass()
    // The app stops pushing when it dies: running tasks with an old snapshot show its age instead
    // of a speed that is no longer true.
    val stale = d.running > 0 && s.generatedAt > 0 && System.currentTimeMillis() - s.generatedAt > DOWNLOADS_STALE_MS
    val title = s.label("downloadsTitle")
    val rows = if (size.tall) d.tasks else emptyList()
    WidgetRoot(url = WidgetLinks.DOWNLOADS) {
        Column(modifier = GlanceModifier.fillMaxSize()) {
            Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                CardTitle(title, R.drawable.ic_widget_download, GlanceModifier.defaultWeight())
                Label(
                    if (d.running > 0) s.template("downloadsActive", "n" to d.running.toString()) else "${d.count}",
                    size = 12,
                )
            }
            // Short card: the value sits at the bottom, like on every other card. Tall: the tasks do.
            if (rows.isEmpty()) Spacer(GlanceModifier.defaultWeight()) else Gap(6)
            BigText(d.percent?.let { "$it%" } ?: "…", if (size.innerH >= 100.dp) 40 else 28)
            val sub = when {
                stale -> s.template("updatedAgo", "age" to ageText(s))
                d.speed.isNotEmpty() -> d.speed
                else -> ""
            }
            if (sub.isNotEmpty()) Label(sub, if (stale) GlanceTheme.colors.error else GlanceTheme.colors.onSurfaceVariant, size = 13)
            if (d.percent != null) {
                Gap(6)
                Bar(
                    d.percent / 100f,
                    GlanceModifier.fillMaxWidth().semantics { contentDescription = "$title ${d.percent}%" },
                )
            }
            if (rows.isNotEmpty()) {
                Gap(12)
                Column(modifier = GlanceModifier.fillMaxWidth()) {
                    rows.forEachIndexed { index, task ->
                        if (index > 0) Gap(8)
                        DownloadRow(s, task, index + 1, hide, stale)
                    }
                }
            }
        }
    }
}

@Composable
private fun DownloadRow(s: WidgetSnapshot, task: WidgetDownloadTask, number: Int, hide: Boolean, stale: Boolean) {
    val stateLabel = when (task.state) {
        "queued" -> s.label("downloadQueued")
        "paused" -> s.label("downloadPaused")
        "failed" -> s.label("downloadFailed")
        else -> if (stale) "" else task.speed
    }
    val name = if (hide) "${s.label("downloadsTitle")} $number" else task.title
    val color: ColorProvider = if (task.state == "failed") GlanceTheme.colors.error else GlanceTheme.colors.onSurface
    Column(modifier = GlanceModifier.fillMaxWidth()) {
        Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                name,
                maxLines = 1,
                modifier = GlanceModifier.defaultWeight(),
                style = TextStyle(color = color, fontSize = 13.sp, fontWeight = FontWeight.Medium),
            )
            Spacer(GlanceModifier.width(6.dp))
            Label(
                listOfNotNull(task.percent?.let { "$it%" }, stateLabel.ifEmpty { null }).joinToString(" · "),
                size = 11,
            )
        }
        if (task.percent != null && task.state != "failed") {
            Gap(4)
            Bar(
                task.percent / 100f,
                GlanceModifier.fillMaxWidth().semantics { contentDescription = "$name ${task.percent}%" },
                if (task.state == "paused") GlanceTheme.colors.outline else GlanceTheme.colors.primary,
            )
        }
    }
}

class DownloadsReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = DownloadsWidget()
}

// ---------------------------------------------------------------------------
// On deck (media servers)
// ---------------------------------------------------------------------------

class OnDeckWidget : FushiGlanceWidget() {
    override val options: Set<WidgetOption> = setOf(WidgetOption.PRIVACY)

    @Composable
    override fun Content(context: Context, snapshot: WidgetSnapshot?, cfg: WidgetConfig) {
        val deck = snapshot?.onDeck
        val hide = cfg.hideTitles(snapshot)
        val items = deck?.items.orEmpty().take(4)
        if (snapshot == null || deck == null || deck.state != "ok" || items.isEmpty()) {
            val message = when (deck?.state) {
                "off" -> snapshot.label("onDeckOff")
                "ok" -> snapshot.label("onDeckEmpty")
                else -> snapshot.label("onDeckNoServers")
            }
            MessageHint(message)
        } else {
            OnDeckContent(context, snapshot, items, hide)
        }
    }
}

@Composable
private fun OnDeckContent(context: Context, s: WidgetSnapshot, items: List<WidgetOnDeckItem>, hide: Boolean) {
    val size = sizeClass()
    WidgetRoot(url = null) {
        Column(modifier = GlanceModifier.fillMaxSize()) {
            CardTitle(s.label("onDeckTitle"), R.drawable.ic_widget_video)
            Gap(8)
            val room = size.innerH - TITLE_HEIGHT - 8.dp
            if (size.tall) {
                // List layout: one row per item with a small cover, progress and server name.
                val rows = items.take(((room.value + ROW_GAP) / (ROW_COVER_H + ROW_GAP)).toInt().coerceIn(1, 4))
                Column(modifier = GlanceModifier.fillMaxWidth().defaultWeight()) {
                    rows.forEachIndexed { index, item ->
                        if (index > 0) Gap(ROW_GAP)
                        OnDeckRow(context, s, item, hide)
                    }
                }
            } else {
                // Compact layout: covers side by side (fewer on a narrow widget), title underneath.
                CoverRow(
                    context = context,
                    items = items.map { CoverCell(it.asMedia(), if (hide) s.kindLabel(it.kind) else it.title, "", it.link) },
                    hide = hide,
                    width = size.innerW,
                    height = room,
                    target = if (size.wide) 4 else 2,
                )
            }
        }
    }
}

private const val ROW_COVER_H = 52
private const val ROW_GAP = 10

@Composable
private fun OnDeckRow(
    context: Context,
    s: WidgetSnapshot,
    item: WidgetOnDeckItem,
    hide: Boolean,
) {
    val kind = s.kindLabel(item.kind)
    val title = if (hide) kind else item.title
    val detail = if (hide) "" else listOf(item.subtitle, item.server).filter { it.isNotEmpty() }.joinToString(" · ")
    Row(
        modifier = GlanceModifier.fillMaxWidth().clickable(openLink(context, item.link)),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Cover(item.asMedia(), 37.dp, ROW_COVER_H.dp, hide)
        Spacer(GlanceModifier.width(12.dp))
        Column(modifier = GlanceModifier.defaultWeight()) {
            Text(
                title,
                maxLines = 1,
                style = TextStyle(color = GlanceTheme.colors.onSurface, fontSize = 14.sp, fontWeight = FontWeight.Medium),
            )
            if (detail.isNotEmpty()) Label(detail)
            if (item.progress > 0f) {
                Spacer(GlanceModifier.height(3.dp))
                Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Bar(
                        item.progress,
                        GlanceModifier.defaultWeight().semantics { contentDescription = "$title ${item.position}" },
                    )
                    Spacer(GlanceModifier.width(6.dp))
                    Label(item.position, size = 11)
                }
            }
        }
    }
}

class OnDeckReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = OnDeckWidget()
}
