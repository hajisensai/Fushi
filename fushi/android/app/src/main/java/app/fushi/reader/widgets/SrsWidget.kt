package app.fushi.reader.widgets

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import androidx.compose.runtime.Composable
import androidx.compose.runtime.produceState
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.datastore.preferences.core.Preferences
import androidx.glance.ColorFilter
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.GlanceTheme
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.action.Action
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.action.actionStartActivity
import androidx.glance.appwidget.state.getAppWidgetState
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxHeight
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.layout.width
import androidx.glance.semantics.contentDescription
import androidx.glance.semantics.semantics
import androidx.glance.state.PreferencesGlanceStateDefinition
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextAlign
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import app.fushi.reader.AnkiDroidTarget
import app.fushi.reader.AnkiUris
import app.fushi.reader.R
import com.ichi2.anki.FlashCardsContract
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.text.NumberFormat
import java.util.Locale

// ---------------------------------------------------------------------------
// AnkiDroid due counts, read live and natively (no Flutter involved)
// ---------------------------------------------------------------------------

internal data class AnkiDue(
    val status: Status,
    val learn: Int = 0,
    val review: Int = 0,
    val new: Int = 0,
    val packageName: String = "",
) {
    enum class Status { OK, NOT_INSTALLED, NO_PERMISSION, ERROR }

    val total: Int get() = learn + review + new

    companion object {
        /**
         * Reads AnkiDroid's deck list (`content://<authority>/decks`) and sums the
         * `deck_count` column ([FlashCardsContract.Deck.DECK_COUNTS]), a JSON array
         * `[learn, review, new]`, over top-level decks only: a parent deck's counts already
         * include its children ("A" contains "A::B"). Must run off the main thread.
         *
         * The provider authority / permission are resolved like [app.fushi.reader.DirectAnkiProvider]
         * does (AnkiDroidTarget): parallel builds carry a package suffix in both. [hint] is the
         * package Dart reported; it wins when its provider is installed.
         */
        fun read(context: Context, hint: String): AnkiDue {
            return try {
                val pm = context.packageManager
                val pkg = hint.takeIf {
                    it.isNotEmpty() && pm.resolveContentProvider(AnkiDroidTarget.authorityFor(it), 0) != null
                } ?: AnkiDroidTarget.resolve(context)?.packageName
                ?: return AnkiDue(Status.NOT_INSTALLED)
                val permission = AnkiDroidTarget.permissionFor(pkg)
                if (context.checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) {
                    return AnkiDue(Status.NO_PERMISSION, packageName = pkg)
                }
                val uri = AnkiUris.decksForPackage(pkg)
                var learn = 0
                var review = 0
                var new = 0
                val cursor = context.contentResolver.query(uri, null, null, null, null)
                    ?: return AnkiDue(Status.ERROR, packageName = pkg)
                cursor.use { c ->
                    val nameIdx = c.getColumnIndex(FlashCardsContract.Deck.DECK_NAME)
                    val countIdx = c.getColumnIndex(FlashCardsContract.Deck.DECK_COUNTS)
                    if (nameIdx < 0 || countIdx < 0) return AnkiDue(Status.ERROR, packageName = pkg)
                    while (c.moveToNext()) {
                        if (c.getString(nameIdx).orEmpty().contains("::")) continue
                        val counts = org.json.JSONArray(c.getString(countIdx) ?: continue)
                        learn += counts.optInt(0)
                        review += counts.optInt(1)
                        new += counts.optInt(2)
                    }
                }
                AnkiDue(Status.OK, learn, review, new, pkg)
            } catch (_: SecurityException) {
                AnkiDue(Status.NO_PERMISSION)
            } catch (_: Throwable) {
                AnkiDue(Status.ERROR)
            }
        }
    }
}

/** Launch intent for the installed AnkiDroid, or null (handled natively, not via Flutter). */
private fun ankiLaunchAction(context: Context, packageName: String): Action? {
    if (packageName.isEmpty()) return null
    val intent = context.packageManager.getLaunchIntentForPackage(packageName) ?: return null
    return actionStartActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}

/** Action for a "review" entry given the snapshot's provider; null = no sensible action. */
@Composable
internal fun reviewAction(context: Context, s: WidgetSnapshot?): Action = when (s?.srsProvider) {
    "fushi" -> openLink(context, WidgetLinks.SRS)
    "anki" -> ankiLaunchAction(context, s.ankiPackage.ifEmpty { AnkiDroidTarget.resolve(context)?.packageName.orEmpty() })
        ?: openLink(context, WidgetLinks.SETTINGS_CARDS)
    else -> openLink(context, WidgetLinks.SETTINGS_CARDS)
}

// ---------------------------------------------------------------------------
// Spaced-Repetition Dashboard (keeps SrsWidget / SrsReceiver)
// ---------------------------------------------------------------------------

/**
 * Cards due. Placed at one cell (or resized down to one, see `widget_srs_info.xml`) it draws the
 * compact layout: the count, the estimated time to finish, nothing else ([SizeClass.compact]).
 */
open class SrsWidget : FushiGlanceWidget() {
    override val options: Set<WidgetOption> = setOf(WidgetOption.PROFILE)

    private var initialAnki: AnkiDue? = null

    override suspend fun prepare(context: Context, id: GlanceId) {
        val profileId = try {
            profileOf(WidgetConfig.from(getAppWidgetState<Preferences>(context, PreferencesGlanceStateDefinition, id)))
        } catch (_: Exception) {
            null
        }
        val s = WidgetStore.load(context, profileId)
        initialAnki = if (s?.srsProvider == "anki") {
            withContext(Dispatchers.IO) { AnkiDue.read(context, s.ankiPackage) }
        } else {
            null
        }
    }

    @Composable
    override fun Content(context: Context, snapshot: WidgetSnapshot?, cfg: WidgetConfig) {
        if (snapshot == null) {
            if (sizeClass().compact) {
                CompactMessage("Open Fushi", openLink(context, WidgetLinks.OPEN))
            } else {
                SetupHint(null)
            }
            return
        }
        val first = initialAnki
        when (snapshot.srsProvider) {
            "fushi" -> FushiSrs(context, snapshot)
            "anki" -> {
                // Re-read whenever Flutter pushes a new snapshot (e.g. the package changed);
                // the first frame uses the value read in prepare().
                val anki = produceState(first, snapshot.generatedAt, snapshot.ankiPackage) {
                    value = withContext(Dispatchers.IO) { AnkiDue.read(context, snapshot.ankiPackage) }
                }.value
                AnkiSrs(context, snapshot, anki)
            }
            else -> NoneSrs(snapshot)
        }
    }
}

/**
 * The 1x1 "Cards due (small)" picker entry: the same widget as [SrsWidget], offered at one cell
 * (`widget_srs_small_info.xml`). A separate class only because a provider is one class per entry.
 */
class SrsSmallWidget : SrsWidget()

/** The reviews card is the only one filled with the theme color; its text uses the matching ink. */
@Composable
private fun srsInk(): ColorProvider = GlanceTheme.colors.onPrimaryContainer

@Composable
private fun SrsRoot(action: Action?, padding: Dp = CARD_PADDING, content: @Composable () -> Unit) =
    WidgetRoot(url = null, action = action, padding = padding, color = GlanceTheme.colors.primaryContainer, content = content)

private class SrsStat(val label: String, val value: Int)

@Composable
private fun StatRow(stat: SrsStat) {
    Row(modifier = GlanceModifier.fillMaxWidth().height(STAT_ROW_H.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(
            stat.label,
            maxLines = 1,
            modifier = GlanceModifier.defaultWeight(),
            style = TextStyle(color = srsInk(), fontSize = 14.sp),
        )
        Text(
            stat.value.toString(),
            maxLines = 1,
            style = TextStyle(color = srsInk(), fontSize = 14.sp, fontWeight = FontWeight.Bold),
        )
    }
}

private const val STAT_ROW_H = 24

@Composable
private fun CaughtUp(s: WidgetSnapshot?) {
    Image(
        provider = ImageProvider(R.drawable.ic_widget_check),
        contentDescription = null,
        colorFilter = ColorFilter.tint(srsInk()),
        modifier = GlanceModifier.size(32.dp),
    )
    Gap(4)
    Text(
        s.label("srsDone"),
        maxLines = 2,
        style = TextStyle(color = srsInk(), fontSize = 18.sp, fontWeight = FontWeight.Bold),
    )
}

/**
 * The card above one cell: the count as large as fits, "Due · time to finish" under it and the main
 * button. [stats] (new / learning / review, in that order) and [extra] only appear where there is room.
 */
@Composable
private fun DueCard(
    s: WidgetSnapshot,
    title: String,
    due: Int,
    etaLong: String,
    stats: List<SrsStat>,
    extra: List<SrsStat>,
    updated: String,
    button: String,
    action: Action,
) {
    val size = sizeClass()
    val ink = srsInk()
    val caption = listOf(s.label("srsDue"), etaLong).filter { it.isNotEmpty() }.joinToString(" · ")
    val captionModifier =
        if (etaLong.isEmpty()) GlanceModifier else GlanceModifier.semantics { contentDescription = etaDescription(s, "", etaLong) }
    SrsRoot(action) {
        if (due <= 0) {
            Column(modifier = GlanceModifier.fillMaxSize()) {
                CardTitle(title, R.drawable.ic_widget_review, color = ink)
                Spacer(GlanceModifier.defaultWeight())
                CaughtUp(s)
                if (updated.isNotEmpty() && size.tall) Label(updated, ink)
            }
        } else if (size.wide && !size.tall) {
            Row(modifier = GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = GlanceModifier.defaultWeight().fillMaxHeight()) {
                    CardTitle(title, R.drawable.ic_widget_review, color = ink)
                    Spacer(GlanceModifier.defaultWeight())
                    BigText(due.toString(), if (size.innerH >= 104.dp) 48 else 32, color = ink)
                    Label(caption, ink, captionModifier, 13)
                    if (size.innerH >= 104.dp) Label(stats.joinToString(" · ") { "${it.label} ${it.value}" }, ink)
                }
                Spacer(GlanceModifier.width(12.dp))
                MainButton(button, height = 48.dp)
            }
        } else if (size.tall) {
            // Title, count, caption and button first; the breakdown takes what is left.
            val bigSp = if (size.innerH >= 230.dp) 72 else 56
            val rows = ((size.innerH.value - TITLE_HEIGHT.value - lineH(bigSp) - lineH(13) - 48f - 16f) / STAT_ROW_H)
                .toInt().coerceAtLeast(0)
            val breakdown = when {
                rows >= stats.size + extra.size -> stats + extra
                rows >= stats.size -> stats
                else -> emptyList()
            }
            Column(modifier = GlanceModifier.fillMaxSize()) {
                Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    CardTitle(title, R.drawable.ic_widget_review, GlanceModifier.defaultWeight(), ink)
                    if (size.wide && updated.isNotEmpty()) Label(updated, ink)
                }
                Gap(4)
                BigText(due.toString(), bigSp, color = ink)
                Label(caption, ink, captionModifier, 13)
                Spacer(GlanceModifier.defaultWeight())
                Column(modifier = GlanceModifier.fillMaxWidth()) { breakdown.forEach { StatRow(it) } }
                Gap(8)
                MainButton(button, GlanceModifier.fillMaxWidth(), 48.dp)
            }
        } else {
            Column(modifier = GlanceModifier.fillMaxSize()) {
                CardTitle(title, R.drawable.ic_widget_review, color = ink)
                Spacer(GlanceModifier.defaultWeight())
                Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Column(modifier = GlanceModifier.defaultWeight()) {
                        val room = size.innerW - 48.dp
                        BigText(due.toString(), fitSp(due.toString(), room, if (size.innerH >= 104.dp) 48 else 34, 24), color = ink)
                    }
                    PlayDisc(button)
                }
                Label(caption, ink, captionModifier, 13)
            }
        }
    }
}

/** Main button of a card too narrow for its text; same tap target as the card. */
@Composable
private fun PlayDisc(description: String) {
    Box(
        modifier = GlanceModifier.size(40.dp).fill(GlanceTheme.colors.primary, 20.dp),
        contentAlignment = Alignment.Center,
    ) {
        Image(
            provider = ImageProvider(R.drawable.ic_widget_play),
            contentDescription = description,
            colorFilter = ColorFilter.tint(GlanceTheme.colors.onPrimary),
            modifier = GlanceModifier.size(24.dp),
        )
    }
}

// ---------------------------------------------------------------------------
// One-cell layout
// ---------------------------------------------------------------------------

private val COMPACT_PADDING: Dp = 6.dp

/**
 * Count text for one cell: exact up to 999, then the locale's short compact form ("1.2K",
 * "1.2万") so it stays one readable line; the exact count goes to the content description.
 */
private fun compactCount(value: Int): String =
    if (value < 1000) {
        value.toString()
    } else {
        android.icu.text.CompactDecimalFormat
            .getInstance(Locale.getDefault(), android.icu.text.CompactDecimalFormat.CompactStyle.SHORT)
            .apply { maximumSignificantDigits = 2 }
            .format(value.toLong())
    }

/** Font for the one-cell count: smaller cells and longer strings get a smaller size. */
private fun compactCountSize(text: String, roomy: Boolean): TextUnit {
    val base = if (roomy) 34f else 26f
    val scale = when {
        text.length <= 2 -> 1f
        text.length == 3 -> 0.85f
        else -> 0.7f
    }
    return (base * scale).sp
}

/**
 * The one-cell layout: the count centered and, under it, a pill with the estimated time to
 * finish ([etaShort]; empty = no pill). Nothing due -> a check mark with the "all caught up" label.
 * One row high but several cells wide: the same line laid out sideways, with the main button.
 */
@Composable
private fun CompactDue(s: WidgetSnapshot, due: Int, etaShort: String, etaLong: String, button: String, action: Action) {
    val size = sizeClass()
    val ink = srsInk()
    if (size.wide && due > 0) {
        SrsRoot(action, padding = 0.dp) {
            Row(
                modifier = GlanceModifier.fillMaxSize().padding(horizontal = CARD_PADDING),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                BigText(due.toString(), if (size.height >= 64.dp) 36 else 26, color = ink)
                Spacer(GlanceModifier.width(12.dp))
                Column(modifier = GlanceModifier.defaultWeight()) {
                    Text(
                        s.label("srsDue"),
                        maxLines = 1,
                        style = TextStyle(color = ink, fontSize = 14.sp, fontWeight = FontWeight.Bold),
                    )
                    if (etaLong.isNotEmpty()) {
                        Label(etaLong, ink, GlanceModifier.semantics { contentDescription = etaDescription(s, "", etaLong) })
                    }
                }
                MainButton(button, height = if (size.height >= 64.dp) 44.dp else 36.dp)
            }
        }
        return
    }
    SrsRoot(action, padding = COMPACT_PADDING) {
        Column(
            modifier = GlanceModifier.fillMaxSize(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            if (due > 0) {
                val text = compactCount(due)
                val exact = NumberFormat.getIntegerInstance().format(due.toLong())
                val dueLabel = s.label("srsDue")
                Text(
                    text,
                    maxLines = 1,
                    modifier = GlanceModifier.semantics { contentDescription = "$exact $dueLabel" },
                    style = TextStyle(
                        color = srsInk(),
                        fontSize = compactCountSize(text, size.roomyCompact),
                        fontWeight = FontWeight.Bold,
                        textAlign = TextAlign.Center,
                    ),
                )
                if (etaShort.isNotEmpty()) {
                    Gap(2)
                    EtaPill(s, etaShort, etaLong, withIcon = size.roomyCompact)
                }
            } else {
                Image(
                    provider = ImageProvider(R.drawable.ic_widget_check),
                    contentDescription = null,
                    colorFilter = ColorFilter.tint(srsInk()),
                    modifier = GlanceModifier.size(if (size.roomyCompact) 28.dp else 22.dp),
                )
                Gap(2)
                Text(
                    s.label("srsDone"),
                    maxLines = 2,
                    style = TextStyle(
                        color = srsInk(),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Medium,
                        textAlign = TextAlign.Center,
                    ),
                )
            }
        }
    }
}

/** Accessibility text for an estimate: "<hint>: <long form>". */
private fun etaDescription(s: WidgetSnapshot, etaShort: String, etaLong: String): String =
    "${s.label("srsEtaHint")}: ${etaLong.ifEmpty { etaShort }}"

/** Primary pill with a clock and the compact estimate; the clock is dropped in tight cells. */
@Composable
private fun EtaPill(s: WidgetSnapshot, etaShort: String, etaLong: String, withIcon: Boolean) {
    Row(
        modifier = GlanceModifier.fill(GlanceTheme.colors.primary, 10.dp)
            .padding(horizontal = if (withIcon) 7.dp else 6.dp, vertical = 2.dp)
            .semantics { contentDescription = etaDescription(s, etaShort, etaLong) },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (withIcon) {
            ClockIcon(GlanceTheme.colors.onPrimary, 11.dp)
            Spacer(GlanceModifier.width(3.dp))
        }
        Text(
            etaShort,
            maxLines = 1,
            style = TextStyle(color = GlanceTheme.colors.onPrimary, fontSize = 11.sp, fontWeight = FontWeight.Bold),
        )
    }
}

@Composable
private fun ClockIcon(color: ColorProvider, size: Dp) = Image(
    provider = ImageProvider(R.drawable.ic_widget_timer),
    contentDescription = null,
    colorFilter = ColorFilter.tint(color),
    modifier = GlanceModifier.size(size),
)

/** One-cell text state (setup / AnkiDroid errors): short, centered, up to three lines. */
@Composable
private fun CompactMessage(text: String, action: Action) {
    SrsRoot(action, padding = COMPACT_PADDING) {
        Column(
            modifier = GlanceModifier.fillMaxSize(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(
                text,
                maxLines = 3,
                style = TextStyle(
                    color = srsInk(),
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    textAlign = TextAlign.Center,
                ),
            )
        }
    }
}

// ---------------------------------------------------------------------------
// Providers
// ---------------------------------------------------------------------------

@Composable
private fun FushiSrs(context: Context, s: WidgetSnapshot) {
    val size = sizeClass()
    val due = s.srsDue
    if (size.compact) {
        CompactDue(s, due, s.srsEtaShort, s.srsEtaLong, s.label("reviewNow"), openLink(context, WidgetLinks.SRS))
        return
    }
    val age = ageText(s)
    DueCard(
        s = s,
        title = s.withProfile(s.srsLabel.ifEmpty { s.label("srsDue") }),
        due = due,
        etaLong = s.srsEtaLong,
        stats = listOf(
            SrsStat(s.label("srsNew"), s.srsNew),
            SrsStat(s.label("srsLearn"), s.srsLearn),
            SrsStat(s.label("review"), s.srsReview),
        ),
        extra = listOf(
            SrsStat(s.label("reviewedToday"), s.srsReviewedToday),
            SrsStat(s.label("dueTomorrow"), s.srsDueTomorrow),
        ),
        updated = if (age.isEmpty()) "" else s.template("updatedAgo", "age" to age),
        button = s.label("reviewNow"),
        action = openLink(context, WidgetLinks.SRS),
    )
}

@Composable
private fun AnkiSrs(context: Context, s: WidgetSnapshot, anki: AnkiDue?) {
    val size = sizeClass()
    if (size.compact) {
        CompactAnki(context, s, anki)
        return
    }
    val title = s.withProfile(s.srsLabel.ifEmpty { "AnkiDroid" })
    when (anki?.status) {
        AnkiDue.Status.OK -> {
            val launch = ankiLaunchAction(context, anki.packageName)
            // Launching is handled natively; with no launch intent the tap opens card settings.
            DueCard(
                s = s,
                title = title,
                due = anki.total,
                etaLong = "",
                stats = listOf(
                    SrsStat(s.label("srsNew"), anki.new),
                    SrsStat(s.label("srsLearn"), anki.learn),
                    SrsStat(s.label("review"), anki.review),
                ),
                extra = emptyList(),
                updated = "",
                button = s.label("openAnki"),
                action = launch ?: openLink(context, WidgetLinks.SETTINGS_CARDS),
            )
        }
        AnkiDue.Status.NOT_INSTALLED -> MessageState(title, context.getString(R.string.widget_anki_missing), null, WidgetLinks.SETTINGS_CARDS, context)
        AnkiDue.Status.NO_PERMISSION -> MessageState(
            title,
            s.label("ankiPermission"),
            null,
            WidgetLinks.SETTINGS_CARDS,
            context,
        )
        else -> MessageState(title, context.getString(R.string.widget_anki_unavailable), null, WidgetLinks.SETTINGS_CARDS, context)
    }
}

/**
 * AnkiDroid at one cell: the total due only. Its provider API has no answer history, so there is
 * no time estimate and no pill.
 */
@Composable
private fun CompactAnki(context: Context, s: WidgetSnapshot, anki: AnkiDue?) {
    val settings = openLink(context, WidgetLinks.SETTINGS_CARDS)
    when (anki?.status) {
        AnkiDue.Status.OK ->
            CompactDue(s, anki.total, "", "", s.label("openAnki"), ankiLaunchAction(context, anki.packageName) ?: settings)
        AnkiDue.Status.NOT_INSTALLED -> CompactMessage(context.getString(R.string.widget_anki_missing_short), settings)
        AnkiDue.Status.NO_PERMISSION -> CompactMessage(context.getString(R.string.widget_anki_permission_short), settings)
        else -> CompactMessage(context.getString(R.string.widget_anki_unavailable_short), settings)
    }
}

@Composable
private fun NoneSrs(s: WidgetSnapshot) {
    val context = androidx.glance.LocalContext.current
    if (sizeClass().compact) {
        CompactMessage(s.label("srsSetup"), openLink(context, WidgetLinks.SETTINGS_CARDS))
        return
    }
    MessageState(
        s.label("srsDue"),
        s.label("srsSetup"),
        null,
        WidgetLinks.SETTINGS_CARDS,
        context,
    )
}

@Composable
private fun MessageState(title: String, message: String, action: Action?, url: String, context: Context) {
    SrsRoot(action ?: openLink(context, url)) {
        Column(modifier = GlanceModifier.fillMaxSize()) {
            CardTitle(title, R.drawable.ic_widget_review, color = srsInk())
            Spacer(GlanceModifier.defaultWeight())
            Text(
                message,
                maxLines = 4,
                modifier = GlanceModifier.fillMaxWidth(),
                style = TextStyle(color = srsInk(), fontSize = 16.sp, fontWeight = FontWeight.Bold),
            )
        }
    }
}

class SrsReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = SrsWidget()
}

class SrsSmallReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = SrsSmallWidget()
}
