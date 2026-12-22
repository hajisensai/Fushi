package app.fushi.reader.widgets

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.ColorFilter
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.GlanceTheme
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.action.actionParametersOf
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.action.ActionCallback
import androidx.glance.appwidget.action.actionRunCallback
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.text.FontFamily
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import app.fushi.reader.R
import kotlin.math.ceil

// Vocabulary of the Day. The "next" button is an ActionCallback that bumps this instance's
// offset in its own Glance state and re-renders; it works without Flutter running.

class VocabWidget : FushiGlanceWidget() {
    override val options: Set<WidgetOption> = setOf(WidgetOption.PRIVACY, WidgetOption.VOCAB_SOURCE)

    @Composable
    override fun Content(context: Context, snapshot: WidgetSnapshot?, cfg: WidgetConfig) {
        val pool = snapshot?.vocab?.filter { cfg.vocabSource == "all" || it.origin == cfg.vocabSource }.orEmpty()
        if (snapshot == null || pool.isEmpty()) {
            MessageHint(snapshot.label("noVocab"), WidgetLinks.VOCAB)
        } else {
            // Stable per day by default (epoch day), advanced by the instance's "next" presses.
            val epochDay = java.util.Calendar.getInstance().let {
                (it.timeInMillis + it.get(java.util.Calendar.ZONE_OFFSET) + it.get(java.util.Calendar.DST_OFFSET)) / 86_400_000L
            }
            val index = Math.floorMod(epochDay + cfg.vocabOffset, pool.size.toLong()).toInt()
            VocabContent(context, snapshot, pool[index], cfg.hideDefinitions(snapshot), pool.size > 1)
        }
    }
}

@Composable
private fun VocabContent(context: Context, s: WidgetSnapshot, v: WidgetVocab, hideDef: Boolean, canCycle: Boolean) {
    val size = sizeClass()
    val ink = GlanceTheme.colors.onSurface
    val termSp = fitSp(v.term, size.innerW, if (size.large) 44 else if (size.innerH >= 100.dp) 34 else 28, 18)
    // Lines are added while they fit, most useful first, so nothing is cut at the bottom edge.
    var left = size.innerH.value - TITLE_HEIGHT.value - lineH(termSp) - 4f
    fun take(text: String, max: Int, sp: Int, gap: Float = 0f): Int {
        if (text.isEmpty()) return 0
        val needed = ceil(GoalsLayoutPolicy.estimateTextWidth(text, sp) * 1.05f / size.innerW.value).toInt()
        val fit = ((left - gap) / lineH(sp)).toInt().coerceIn(0, needed.coerceIn(1, max))
        if (fit > 0) left -= fit * lineH(sp) + gap
        return fit
    }
    val reading = take(v.reading, 1, 13)
    val definition = if (!hideDef) take(v.definition, if (size.tall) 4 else 2, 14, 2f) else 0
    val source = if (!hideDef && size.tall) take(v.source, 1, 12, 6f) else 0
    val sentence = if (!hideDef && size.tall) take(v.sentence, 3, 14, 8f) else 0
    WidgetRoot(url = lookupUrl(v.term)) {
        Column(modifier = GlanceModifier.fillMaxSize()) {
            CardTitle(s.label("vocabTitle"), modifier = GlanceModifier.padding(end = if (canCycle) 32.dp else 0.dp))
            Spacer(GlanceModifier.defaultWeight())
            Text(
                v.term,
                maxLines = 1,
                style = TextStyle(color = ink, fontSize = termSp.sp, fontWeight = FontWeight.Medium, fontFamily = FontFamily.Serif),
            )
            if (reading > 0) Label(v.reading, size = 13)
            if (definition > 0) {
                Gap(2)
                Text(
                    v.definition,
                    maxLines = definition,
                    modifier = GlanceModifier.fillMaxWidth(),
                    style = TextStyle(color = ink, fontSize = 14.sp),
                )
            }
            if (sentence > 0) {
                Gap(8)
                Text(
                    v.sentence,
                    maxLines = sentence,
                    modifier = GlanceModifier.fillMaxWidth(),
                    style = TextStyle(color = GlanceTheme.colors.onSurfaceVariant, fontSize = 14.sp, fontFamily = FontFamily.Serif),
                )
            }
            if (source > 0) {
                Gap(6)
                Label(v.source)
            }
        }
        if (canCycle) NextWordButton(s)
    }
}

/** Top-right corner: a 48dp touch target laid over the card, so the title line stays one line high. */
@Composable
private fun NextWordButton(s: WidgetSnapshot) {
    Box(modifier = GlanceModifier.fillMaxWidth(), contentAlignment = Alignment.TopEnd) {
        Box(
            modifier = GlanceModifier.size(MIN_TOUCH).clickable(actionRunCallback<VocabNextAction>(actionParametersOf())),
            contentAlignment = Alignment.TopEnd,
        ) {
            Box(
                modifier = GlanceModifier.size(28.dp).fill(GlanceTheme.colors.primaryContainer, 14.dp),
                contentAlignment = Alignment.Center,
            ) {
                Image(
                    provider = ImageProvider(R.drawable.ic_widget_next),
                    contentDescription = s.label("nextWord"),
                    colorFilter = ColorFilter.tint(GlanceTheme.colors.onPrimaryContainer),
                    modifier = GlanceModifier.size(20.dp),
                )
            }
        }
    }
}

/** Advances this instance's word by one; resets automatically on the next day (see [WidgetConfig.from]). */
class VocabNextAction : ActionCallback {
    override suspend fun onAction(
        context: Context,
        glanceId: GlanceId,
        parameters: androidx.glance.action.ActionParameters,
    ) {
        updateWidgetPrefs(context, VocabWidget(), glanceId) { p ->
            val today = todayKey()
            val current = if (p[WidgetPrefs.VOCAB_OFFSET_DAY] == today) p[WidgetPrefs.VOCAB_OFFSET] ?: 0 else 0
            p[WidgetPrefs.VOCAB_OFFSET] = current + 1
            p[WidgetPrefs.VOCAB_OFFSET_DAY] = today
        }
    }
}

class VocabReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = VocabWidget()
}
