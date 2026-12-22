package app.fushi.reader.widgets

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.ColorFilter
import androidx.glance.GlanceModifier
import androidx.glance.GlanceTheme
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.LocalSize
import androidx.glance.action.Action
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxHeight
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import app.fushi.reader.R

// Quick Actions grid (keeps ShortcutsWidget / ShortcutsReceiver).

class ShortcutsWidget : FushiGlanceWidget() {
    @Composable
    override fun Content(context: Context, snapshot: WidgetSnapshot?, cfg: WidgetConfig) {
        ShortcutsContent(context, snapshot)
    }
}

private class ShortcutEntry(val label: String, val icon: Int, val action: Action)

@Composable
private fun ShortcutsContent(context: Context, s: WidgetSnapshot?) {
    val size = LocalSize.current
    val wide = size.width >= 220.dp
    // Before the first snapshot arrives every action is shown; afterwards modules the user
    // turned off in Fushi drop out. Order = priority when the widget is too small for all.
    val entries = buildList {
        if (s == null || s.moduleSrs || s.srsProvider == "anki") {
            add(ShortcutEntry(s.label("review"), R.drawable.ic_widget_review, reviewAction(context, s)))
        }
        if (s?.moduleBooks != false) add(ShortcutEntry(s.label("books"), R.drawable.ic_widget_books, openLink(context, WidgetLinks.TAB_BOOKS)))
        if (s?.moduleVideo != false) add(ShortcutEntry(s.label("video"), R.drawable.ic_widget_video, openLink(context, WidgetLinks.TAB_VIDEO)))
        if (s?.moduleLookup != false) {
            add(ShortcutEntry(s.label("lookup"), R.drawable.ic_widget_lookup, openLink(context, WidgetLinks.TAB_DICTIONARIES)))
            add(ShortcutEntry(s.label("vocab"), R.drawable.ic_widget_vocab, openLink(context, WidgetLinks.VOCAB)))
        }
        add(ShortcutEntry(s.label("stats"), R.drawable.ic_widget_stats, openLink(context, WidgetLinks.STATS)))
        add(ShortcutEntry(s.label("settings"), R.drawable.ic_widget_settings, openLink(context, WidgetLinks.SETTINGS_WIDGETS)))
    }
    val cols = if (wide) (if (size.height < 90.dp) 5 else 4) else 2
    val rows = when {
        size.height < 90.dp -> 1
        size.height < 190.dp -> 2
        else -> if (wide) 3 else 4
    }
    // Labels under the icons only where each row is tall enough to hold them.
    val labels = size.height >= 190.dp
    val shown = entries.take(cols * rows)
    // Every tile carries half the gap on each side, so all of them come out the same size.
    val pad = if (size.height < 90.dp) 8.dp else 12.dp
    WidgetRoot(url = null, padding = pad - TILE_GAP / 2) {
        Column(modifier = GlanceModifier.fillMaxSize()) {
            shown.chunked(cols).forEachIndexed { row, chunk ->
                Row(modifier = GlanceModifier.fillMaxWidth().defaultWeight()) {
                    chunk.forEachIndexed { col, entry ->
                        // The first action is the main one: filled with the theme color.
                        Box(modifier = GlanceModifier.defaultWeight().fillMaxHeight().padding(TILE_GAP / 2)) {
                            ShortcutTile(entry, primary = row == 0 && col == 0, label = labels)
                        }
                    }
                    repeat(cols - chunk.size) { Spacer(GlanceModifier.defaultWeight()) }
                }
            }
        }
    }
}

private val TILE_GAP: Dp = 8.dp

@Composable
private fun ShortcutTile(entry: ShortcutEntry, primary: Boolean, label: Boolean) {
    val fg = if (primary) GlanceTheme.colors.onPrimary else GlanceTheme.colors.onPrimaryContainer
    Column(
        modifier = GlanceModifier.fillMaxSize()
            .fill(if (primary) GlanceTheme.colors.primary else GlanceTheme.colors.primaryContainer, 20.dp)
            .clickable(entry.action),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Image(
            provider = ImageProvider(entry.icon),
            contentDescription = entry.label,
            colorFilter = ColorFilter.tint(fg),
            modifier = GlanceModifier.size(24.dp),
        )
        if (label) {
            Text(
                entry.label,
                maxLines = 1,
                modifier = GlanceModifier.padding(horizontal = 4.dp),
                style = TextStyle(color = fg, fontSize = 11.sp, fontWeight = FontWeight.Medium),
            )
        }
    }
}

class ShortcutsReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = ShortcutsWidget()
}
