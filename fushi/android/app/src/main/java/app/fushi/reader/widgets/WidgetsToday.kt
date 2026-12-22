package app.fushi.reader.widgets

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.GlanceModifier
import androidx.glance.GlanceTheme
import androidx.glance.unit.ColorProvider
import androidx.glance.LocalSize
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
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.layout.width
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextAlign
import androidx.glance.text.TextStyle
import app.fushi.reader.R
import kotlin.math.roundToInt

// Immersion dashboard (Today), daily goals, streak + calendar, weekly progress.

// ---------------------------------------------------------------------------
// Daily Immersion Dashboard (keeps the TodayWidget / TodayReceiver class names so already
// placed widgets survive the upgrade)
// ---------------------------------------------------------------------------

class TodayWidget : FushiGlanceWidget() {
    override val options: Set<WidgetOption> = setOf(WidgetOption.PROFILE)

    @Composable
    override fun Content(context: Context, snapshot: WidgetSnapshot?, cfg: WidgetConfig) {
        if (snapshot == null) SetupHint(null)
        else TodayContent(context, snapshot)
    }
}

private fun categoryVisible(s: WidgetSnapshot, id: String): Boolean = when (id) {
    "reading" -> s.moduleBooks || s.moduleManga
    "listening" -> s.moduleMusic
    "watching" -> s.moduleVideo
    "games" -> s.moduleGames
    else -> true
}

@Composable
private fun CategoryRow(context: Context, cat: WidgetCategory, ms: Long, time: String, total: Long, withBar: Boolean) {
    var modifier = GlanceModifier.fillMaxWidth().padding(vertical = 3.dp)
    if (cat.link.isNotEmpty()) modifier = modifier.clickable(openLink(context, cat.link))
    Row(modifier = modifier, verticalAlignment = Alignment.CenterVertically) {
        Text(
            cat.label,
            maxLines = 1,
            modifier = GlanceModifier.defaultWeight(),
            style = TextStyle(color = GlanceTheme.colors.onSurface, fontSize = 13.sp),
        )
        if (withBar) {
            Bar(if (total > 0) ms.toFloat() / total else 0f, GlanceModifier.width(72.dp))
            Spacer(GlanceModifier.width(8.dp))
        }
        Text(
            time,
            maxLines = 1,
            style = TextStyle(color = GlanceTheme.colors.onSurfaceVariant, fontSize = 13.sp, fontWeight = FontWeight.Medium),
        )
    }
}

@Composable
private fun TodayContent(context: Context, s: WidgetSnapshot) {
    val size = sizeClass()
    val fresh = isFresh(s)
    val zero = s.label("zeroTime")
    val total = if (fresh) s.todayTotalMs else 0L
    val totalText = if (fresh) s.todayTime.ifEmpty { zero } else zero
    val hasTimeGoal = s.goalMs > 0
    val goalFrac = if (!fresh) 0f else if (hasTimeGoal) s.goalFrac else s.todayGoal
    val showGoal = hasTimeGoal || s.todayGoal > 0f
    val all = s.categories.filter { categoryVisible(s, it.id) }
    // Narrow widgets hide zero categories, and only list any when tall: the total stays readable.
    val cats = if (size.wide) all else if (size.tall) all.filter { fresh && it.ms > 0 } else emptyList()
    val streakText = s.label("streak") + " " + s.streak

    val title = s.withProfile(s.label("today"))
    val goalText = when {
        !showGoal -> ""
        hasTimeGoal -> "${(goalFrac * 100).roundToInt()}% · ${s.goalTime}"
        else -> "${s.label("goal")} ${(goalFrac * 100).roundToInt()}%"
    }
    // Without a goal the streak takes its place under the total.
    val note = goalText.ifEmpty { streakText }

    WidgetRoot(url = WidgetLinks.STATS) {
        if (size.wide && !size.tall) {
            Row(modifier = GlanceModifier.fillMaxSize()) {
                Column(modifier = GlanceModifier.defaultWeight().fillMaxHeight()) {
                    CardTitle(title, R.drawable.ic_widget_goal)
                    Spacer(GlanceModifier.defaultWeight())
                    BigText(totalText, fitSp(totalText, size.innerW / 2 - 8.dp, if (size.innerH >= 100.dp) 38 else 28, 18))
                    if (!fresh) StaleHint(s) else Label(note, size = 13)
                    if (showGoal) {
                        Gap(6)
                        Bar(goalFrac, GlanceModifier.fillMaxWidth())
                    }
                }
                Spacer(GlanceModifier.width(20.dp))
                Column(modifier = GlanceModifier.defaultWeight().fillMaxHeight(), verticalAlignment = Alignment.CenterVertically) {
                    cats.forEach { CategoryRow(context, it, if (fresh) it.ms else 0L, if (fresh) it.time else zero, total, false) }
                }
            }
        } else if (size.wide) {
            Column(modifier = GlanceModifier.fillMaxSize()) {
                Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    if (showGoal) {
                        Box(contentAlignment = Alignment.Center) {
                            Ring(goalFrac, 84.dp, GlanceTheme.colors.primary, px = ringBitmapPx(84f))
                            Text(
                                "${(goalFrac * 100).roundToInt()}%",
                                maxLines = 1,
                                style = TextStyle(color = GlanceTheme.colors.onSurface, fontSize = 17.sp, fontWeight = FontWeight.Bold),
                            )
                        }
                        Spacer(GlanceModifier.width(16.dp))
                    }
                    Column(modifier = GlanceModifier.defaultWeight()) {
                        CardTitle(title, if (showGoal) null else R.drawable.ic_widget_goal)
                        val room = size.innerW - (if (showGoal) 100.dp else 0.dp)
                        BigText(totalText, fitSp(totalText, room, 42, 22))
                        val line = listOf(if (hasTimeGoal) s.label("goal") + " " + s.goalTime else "", streakText)
                        if (!fresh) StaleHint(s) else Label(line.filter { it.isNotEmpty() }.joinToString(" · "), size = 13)
                    }
                }
                Column(modifier = GlanceModifier.fillMaxWidth().defaultWeight().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    cats.forEach { CategoryRow(context, it, if (fresh) it.ms else 0L, if (fresh) it.time else zero, total, true) }
                }
            }
        } else {
            Column(modifier = GlanceModifier.fillMaxSize()) {
                CardTitle(title, R.drawable.ic_widget_goal)
                Spacer(GlanceModifier.defaultWeight())
                BigText(totalText, fitSp(totalText, size.innerW, if (size.innerH >= 100.dp) 38 else 28, 18))
                if (!fresh) StaleHint(s) else Label(note, size = 13)
                if (showGoal) {
                    Gap(6)
                    Bar(goalFrac, GlanceModifier.fillMaxWidth())
                }
                Column(modifier = GlanceModifier.fillMaxWidth().padding(top = if (cats.isEmpty()) 0.dp else 8.dp)) {
                    cats.forEach { CategoryRow(context, it, it.ms, it.time, total, false) }
                }
            }
        }
    }
}

class TodayReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = TodayWidget()
}

// ---------------------------------------------------------------------------
// Learning goals: layout adapts to the widget's real size (GoalsLayoutPolicy)
// ---------------------------------------------------------------------------

class GoalsWidget : FushiGlanceWidget() {
    override val options: Set<WidgetOption> = setOf(WidgetOption.PROFILE)

    @Composable
    override fun Content(context: Context, snapshot: WidgetSnapshot?, cfg: WidgetConfig) {
        if (snapshot == null) {
            SetupHint(null)
        } else if (snapshot.goals.isEmpty()) {
            MessageHint(snapshot.label("noGoals"), WidgetLinks.SETTINGS_WIDGETS)
        } else {
            GoalsContent(snapshot)
        }
    }
}

/** Ring tint: the theme color, muted on a rest day (a reached goal shows a check mark in the ring). */
@Composable
private fun goalRingColor(goal: WidgetGoal, fresh: Boolean): ColorProvider = when {
    fresh && goal.restDay -> GlanceTheme.colors.outline
    else -> GlanceTheme.colors.primary
}

@Composable
private fun goalStatusColor(goal: WidgetGoal): ColorProvider =
    if (goal.reached) GlanceTheme.colors.primary else GlanceTheme.colors.onSurfaceVariant

/** Ring capped at 100 %, a check mark once reached, otherwise the floored percent. */
@Composable
private fun GoalRing(goal: WidgetGoal, fresh: Boolean, size: Dp, textSp: Int, px: Int = RING_PX) {
    val reached = fresh && goal.reached
    Box(contentAlignment = Alignment.Center) {
        Ring(if (fresh) goal.frac else 0f, size, goalRingColor(goal, fresh), px = px)
        Text(
            if (reached) "✓" else "${if (fresh) goal.pct else 0}%",
            maxLines = 1,
            style = TextStyle(
                color = if (fresh && goal.restDay) GlanceTheme.colors.onSurfaceVariant else GlanceTheme.colors.onSurface,
                fontSize = (if (reached) textSp + 3 else textSp).sp,
                fontWeight = FontWeight.Bold,
            ),
        )
    }
}

private fun goalCompact(goal: WidgetGoal, fresh: Boolean): String =
    if (fresh) goal.compact else "– / ${goal.targetShort}"

/**
 * Language; metric · period; value / target; status, sized by the caller. Weekly / monthly goals put
 * today's share in the status line ("12 / 20 today · On track", [GoalsLayoutPolicy.statusText]),
 * picked to fit [textW] (dp available for the lines). Same four lines, so row heights are unchanged.
 */
@Composable
private fun GoalLines(
    goal: WidgetGoal,
    fresh: Boolean,
    align: TextAlign,
    languageSp: Int,
    captionSp: Int,
    captionLines: Int,
    valueSp: Int,
    statusSp: Int,
    textW: Float,
) {
    val line = if (align == TextAlign.Center) GlanceModifier.fillMaxWidth() else GlanceModifier
    if (goal.language.isNotEmpty()) {
        Text(
            goal.language,
            modifier = line,
            maxLines = 1,
            style = TextStyle(color = GlanceTheme.colors.onSurfaceVariant, fontSize = languageSp.sp, textAlign = align),
        )
    }
    Text(
        goal.caption,
        modifier = line,
        maxLines = captionLines,
        style = TextStyle(color = GlanceTheme.colors.onSurface, fontSize = captionSp.sp, fontWeight = FontWeight.Medium, textAlign = align),
    )
    Text(
        goalCompact(goal, fresh),
        modifier = line,
        maxLines = 1,
        style = TextStyle(color = GlanceTheme.colors.onSurface, fontSize = valueSp.sp, fontWeight = FontWeight.Bold, textAlign = align),
    )
    val status = GoalsLayoutPolicy.statusText(goal, textW, statusSp)
    if (fresh && status.isNotEmpty()) {
        Text(
            status,
            modifier = line,
            maxLines = 1,
            style = TextStyle(color = goalStatusColor(goal), fontSize = statusSp.sp, textAlign = align),
        )
    }
}

/** Big ring + large text for a single goal, sized by [GoalsLayoutPolicy.heroSpec]. */
@Composable
private fun GoalHero(goal: WidgetGoal, fresh: Boolean, spec: GoalsHeroSpec, innerW: Float) {
    if (spec.sideBySide) {
        Row(modifier = GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
            GoalRing(goal, fresh, spec.ring.dp, spec.ringSp, spec.ringPx)
            Spacer(GlanceModifier.width(14.dp))
            Column(modifier = GlanceModifier.defaultWeight()) {
                GoalLines(
                    goal, fresh, TextAlign.Start, spec.languageSp, spec.captionSp, 2, spec.valueSp, spec.statusSp,
                    innerW - spec.ring - 14f,
                )
            }
        }
    } else {
        Column(
            modifier = GlanceModifier.fillMaxSize(),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            GoalRing(goal, fresh, spec.ring.dp, spec.ringSp, spec.ringPx)
            Gap(4)
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                GoalLines(
                    goal, fresh, TextAlign.Center, spec.languageSp, spec.captionSp, 2, spec.valueSp, spec.statusSp,
                    innerW,
                )
            }
        }
    }
}

/**
 * Grid cell sized by [tier]: ring left of language; metric · period; value / target; status. When
 * [stacked] (tall, narrow cell) the ring sits above the centred lines.
 */
@Composable
private fun GoalGridCell(
    goal: WidgetGoal,
    fresh: Boolean,
    tier: GoalsTier,
    stacked: Boolean,
    cellW: Float,
    modifier: GlanceModifier,
) {
    if (stacked) {
        Column(
            modifier = modifier,
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            GoalRing(goal, fresh, tier.ring.dp, tier.ringSp, tier.ringPx)
            Gap(GoalsTier.STACK_GAP.toInt())
            GoalLines(
                goal, fresh, TextAlign.Center, tier.languageSp, tier.captionSp, 1, tier.valueSp, tier.statusSp, cellW,
            )
        }
        return
    }
    Row(modifier = modifier, verticalAlignment = Alignment.CenterVertically) {
        GoalRing(goal, fresh, tier.ring.dp, tier.ringSp, tier.ringPx)
        Spacer(GlanceModifier.width(GoalsTier.RING_GAP.dp))
        Column(modifier = GlanceModifier.defaultWeight()) {
            GoalLines(
                goal, fresh, TextAlign.Start, tier.languageSp, tier.captionSp, 1, tier.valueSp, tier.statusSp,
                cellW - tier.ring - GoalsTier.RING_GAP,
            )
        }
    }
}

/** Compact row: small ring; language; metric · period; "value / target  status" on one line. */
@Composable
private fun GoalListRow(
    goal: WidgetGoal,
    fresh: Boolean,
    showReachedStatus: Boolean,
    textW: Float,
    modifier: GlanceModifier,
) {
    val compact = goalCompact(goal, fresh)
    // Today's share sits after the value on the same line: only the width left of it counts.
    val status = GoalsLayoutPolicy.statusText(
        goal,
        textW - GoalsLayoutPolicy.estimateTextWidth(compact, 12) - 6f,
        11,
    )
    Row(modifier = modifier, verticalAlignment = Alignment.CenterVertically) {
        GoalRing(goal, fresh, 32.dp, 9)
        Spacer(GlanceModifier.width(8.dp))
        Column(modifier = GlanceModifier.defaultWeight()) {
            if (goal.language.isNotEmpty()) Label(goal.language, size = 11)
            Text(
                goal.caption,
                maxLines = 1,
                style = TextStyle(color = GlanceTheme.colors.onSurface, fontSize = 12.sp, fontWeight = FontWeight.Medium),
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    compact,
                    maxLines = 1,
                    style = TextStyle(color = GlanceTheme.colors.onSurface, fontSize = 12.sp, fontWeight = FontWeight.Bold),
                )
                if (fresh && status.isNotEmpty() && (goal.splits || showReachedStatus || !goal.reached)) {
                    Spacer(GlanceModifier.width(6.dp))
                    Label(status, goalStatusColor(goal), size = 11)
                }
            }
        }
    }
}

@Composable
private fun GoalsContent(s: WidgetSnapshot) {
    // The policy's numbers include 12dp of padding per side; the card uses CARD_PADDING.
    val size = LocalSize.current.let {
        val more = CARD_PADDING * 2 - GoalsLayoutPolicy.PADDING.dp
        DpSize(it.width - more, it.height - more)
    }
    val fresh = isFresh(s)
    val layout = GoalsLayoutPolicy.decide(size.width.value, size.height.value, s.goals.size)
    val goals = s.goals.take(layout.visible)
    val reachedStatus = GoalsLayoutPolicy.listShowsReachedStatus(size.width.value, layout.columns)
    val cellW = GoalsLayoutPolicy.cellWidth(size.width.value, layout.columns)
    val listTextW = GoalsLayoutPolicy.listTextWidth(size.width.value, layout.columns)
    val title = if (GoalsLayoutPolicy.allDaily(s.goals.map { it.period })) {
        s.label("goalsTitle")
    } else {
        s.label("goalsTitleMixed")
    }
    WidgetRoot(url = WidgetLinks.STATS) {
        Column(modifier = GlanceModifier.fillMaxSize()) {
            Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                CardTitle(title, R.drawable.ic_widget_goal, GlanceModifier.defaultWeight())
                if (!fresh) StaleHint(s)
            }
            Gap(4)
            when (layout.mode) {
                GoalsMode.HERO -> {
                    val spec = GoalsLayoutPolicy.heroSpec(size.width.value, size.height.value)
                    Box(modifier = GlanceModifier.fillMaxWidth().defaultWeight()) {
                        GoalHero(goals.first(), fresh, spec, size.width.value - GoalsLayoutPolicy.PADDING)
                    }
                }
                GoalsMode.GRID, GoalsMode.LIST -> {
                    // Compact rows on a tall widget stay centred; bigger tiers share the height evenly.
                    val fill = layout.tier != GoalsTier.COMPACT
                    Column(
                        modifier = GlanceModifier.fillMaxWidth().defaultWeight(),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        goals.chunked(layout.columns).forEachIndexed { i, chunk ->
                            // Row gap as padding, not Spacer siblings: Glance caps a Column at 10 children.
                            val gap = if (i > 0) GoalsLayoutPolicy.ROW_GAP.dp else 0.dp
                            val rowModifier = GlanceModifier.fillMaxWidth().padding(top = gap)
                            Row(
                                modifier = if (fill) rowModifier.defaultWeight() else rowModifier,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                chunk.forEachIndexed { j, goal ->
                                    if (j > 0) Spacer(GlanceModifier.width(GoalsLayoutPolicy.COLUMN_GAP.dp))
                                    val cell = GlanceModifier.defaultWeight()
                                    if (layout.mode == GoalsMode.GRID) {
                                        GoalGridCell(goal, fresh, layout.tier, layout.stacked, cellW, cell)
                                    } else {
                                        GoalListRow(goal, fresh, reachedStatus, listTextW, cell)
                                    }
                                }
                                // Keep cell widths constant on a short last row.
                                repeat(layout.columns - chunk.size) {
                                    Spacer(GlanceModifier.width(GoalsLayoutPolicy.COLUMN_GAP.dp))
                                    Spacer(GlanceModifier.defaultWeight())
                                }
                            }
                        }
                    }
                }
            }
            if (layout.more > 0) {
                Label(
                    s.template("goalsMore", "n" to layout.more.toString()),
                    GlanceTheme.colors.primary,
                    GlanceModifier.fillMaxWidth(),
                    11,
                )
            }
        }
    }
}

class GoalsReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = GoalsWidget()
}

// ---------------------------------------------------------------------------
// Learning Streak & Activity Calendar
// ---------------------------------------------------------------------------

class StreakWidget : FushiGlanceWidget() {
    override val options: Set<WidgetOption> = setOf(WidgetOption.PROFILE)

    @Composable
    override fun Content(context: Context, snapshot: WidgetSnapshot?, cfg: WidgetConfig) {
        if (snapshot == null) SetupHint(null)
        else StreakContent(snapshot)
    }
}

@Composable
private fun WeekDots(s: WidgetSnapshot, dot: Dp) {
    val week = s.streakWeek
    Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        for (i in 0 until 7) {
            val active = week.getOrElse(i) { false }
            val isToday = i == 6
            Column(modifier = GlanceModifier.defaultWeight(), horizontalAlignment = Alignment.CenterHorizontally) {
                Box(
                    modifier = GlanceModifier.size(dot).fill(
                        if (active) GlanceTheme.colors.primary else GlanceTheme.colors.surfaceVariant,
                        dot / 2,
                    ),
                ) {}
                Gap(3)
                Text(
                    s.weekDays.getOrElse(i) { "" },
                    maxLines = 1,
                    style = TextStyle(
                        color = if (isToday) GlanceTheme.colors.onSurface else GlanceTheme.colors.onSurfaceVariant,
                        fontSize = 11.sp,
                        fontWeight = if (isToday) FontWeight.Bold else FontWeight.Normal,
                    ),
                )
            }
        }
    }
}

/**
 * 5 rows x 7 columns, one row per week (oldest first), columns start on the user's week start
 * day. Today sits in the last row at [todayColumn] (`WidgetSnapshot.monthTodayColumn`); the
 * cells after it are this week's remaining days and stay empty.
 */
@Composable
internal fun Heatmap(minutes: List<Int>, cell: Dp, gap: Dp = 4.dp, todayColumn: Int = 6) {
    val data = if (minutes.size >= 35) minutes.takeLast(35) else List(35 - minutes.size) { 0 } + minutes
    val todayCell = 28 + todayColumn.coerceIn(0, 6)
    val peak = data.maxOrNull() ?: 0
    val colors = heatColors()
    Column(modifier = GlanceModifier.fillMaxWidth()) {
        for (r in 0 until 5) {
            if (r > 0) Spacer(GlanceModifier.height(gap))
            // Glance caps a Row / Column at 10 children: the gaps are padding on a wrapper
            // box, not Spacer siblings (7 cells + 6 spacers would be silently truncated).
            Row(modifier = GlanceModifier.fillMaxWidth()) {
                for (c in 0 until 7) {
                    Box(modifier = GlanceModifier.defaultWeight().padding(start = if (c > 0) gap else 0.dp)) {
                        // Grid cell -> days before today; future days of this week stay blank.
                        val ago = todayCell - (r * 7 + c)
                        if (ago >= 0) {
                            Box(
                                modifier = GlanceModifier.fillMaxWidth().height(cell)
                                    .fill(colors[heatLevel(data[34 - ago], peak)], 4.dp),
                            ) {}
                        } else {
                            Spacer(GlanceModifier.fillMaxWidth().height(cell))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun StreakContent(s: WidgetSnapshot) {
    val size = sizeClass()
    val longest = s.label("longest") + " " + s.streakLongest
    val srs = s.streakSrsCurrent?.let { s.label("streakSrs") + " " + it }
    // Today's share of the time goal says whether the streak is safe; without one, the record.
    val goal = if (isFresh(s) && s.goalMs > 0) "${s.label("today")} ${(s.goalFrac * 100).roundToInt()}%" else null
    val notes = listOfNotNull(goal, longest, srs)
    val bigSp = if (size.innerH >= 100.dp) 48 else 36
    WidgetRoot(url = WidgetLinks.STATS) {
        if (size.wide && !size.tall) {
            Row(modifier = GlanceModifier.fillMaxSize()) {
                Column(modifier = GlanceModifier.defaultWeight().fillMaxHeight()) {
                    CardTitle(s.label("streak"), R.drawable.ic_widget_streak)
                    Spacer(GlanceModifier.defaultWeight())
                    BigText(s.streak.toString(), bigSp, s.label("streakDays"))
                    Label(notes.first(), size = 13)
                }
                Spacer(GlanceModifier.width(16.dp))
                Column(modifier = GlanceModifier.defaultWeight().fillMaxHeight(), horizontalAlignment = Alignment.End) {
                    notes.drop(1).forEach { Label(it) }
                    Spacer(GlanceModifier.defaultWeight())
                    WeekDots(s, 16.dp)
                }
            }
        } else {
            // Title, count and first note always; dots, then the calendar, then further notes.
            var left = size.innerH.value - TITLE_HEIGHT.value - lineH(bigSp) - lineH(13)
            val dots = left >= DOTS_H
            if (dots) left -= DOTS_H
            val calendar = size.tall && s.monthMinutes.isNotEmpty() && left >= CALENDAR_MIN_H
            val cell = ((left - 12f - 4 * 4f) / 5f).coerceIn(8f, 22f)
            if (calendar) left -= cell * 5 + 12f + 4 * 4f
            // Wide enough: the other notes go beside the title on one line, else under the first one.
            val header = if (size.innerW >= 260.dp) notes.drop(1).joinToString(" · ") else ""
            val more = if (header.isNotEmpty()) emptyList() else notes.drop(1).take((left / lineH(13)).toInt().coerceAtLeast(0))
            Column(modifier = GlanceModifier.fillMaxSize()) {
                Row(modifier = GlanceModifier.fillMaxWidth()) {
                    CardTitle(s.label("streak"), R.drawable.ic_widget_streak, GlanceModifier.defaultWeight())
                    if (header.isNotEmpty()) Label(header)
                }
                Spacer(GlanceModifier.defaultWeight())
                BigText(s.streak.toString(), bigSp, s.label("streakDays"))
                Column { (listOf(notes.first()) + more).forEach { Label(it, size = 13) } }
                if (dots) {
                    Gap(10)
                    WeekDots(s, if (size.wide) 16.dp else 12.dp)
                }
                if (calendar) {
                    Gap(12)
                    Heatmap(s.monthMinutes, cell.dp, todayColumn = s.monthTodayColumn)
                }
            }
        }
    }
}

/** [WeekDots] with the gap above it. */
private const val DOTS_H = 45f

/** Gap + five rows of the smallest cells. */
private const val CALENDAR_MIN_H = 70f

class StreakReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = StreakWidget()
}

// ---------------------------------------------------------------------------
// Weekly & Monthly Progress (keeps WeekWidget / WeekReceiver)
// ---------------------------------------------------------------------------

class WeekWidget : FushiGlanceWidget() {
    override val options: Set<WidgetOption> = setOf(WidgetOption.PROFILE)

    @Composable
    override fun Content(context: Context, snapshot: WidgetSnapshot?, cfg: WidgetConfig) {
        if (snapshot == null || snapshot.weekMinutes.isEmpty()) SetupHint(snapshot)
        else WeekContent(snapshot)
    }
}

@Composable
private fun DeltaText(s: WidgetSnapshot) {
    val d = s.weekDeltaPct ?: return
    val text = (if (d > 0) "+" else "") + d + "%"
    Text(
        text,
        maxLines = 1,
        style = TextStyle(
            color = if (d >= 0) GlanceTheme.colors.primary else GlanceTheme.colors.error,
            fontSize = 12.sp,
            fontWeight = FontWeight.Bold,
        ),
    )
}

/** Seven bars filling [height] (day letters included); today in the theme color. */
@Composable
private fun WeekBars(s: WidgetSnapshot, height: Dp, modifier: GlanceModifier) {
    val peak = (s.weekMinutes.maxOrNull() ?: 0).coerceAtLeast(1)
    val last = s.weekMinutes.lastIndex
    val barMin = 6.dp
    val barMax = maxOf(height - (lineH(11) + 4f).dp, barMin)
    Row(modifier = modifier, verticalAlignment = Alignment.Bottom) {
        s.weekMinutes.forEachIndexed { i, minutes ->
            Column(modifier = GlanceModifier.defaultWeight(), horizontalAlignment = Alignment.CenterHorizontally) {
                Box(
                    modifier = GlanceModifier.width(BAR_W).height(barMin + (barMax - barMin) * (minutes.toFloat() / peak)).fill(
                        if (i == last) GlanceTheme.colors.primary else GlanceTheme.colors.primaryContainer,
                        // Half the shorter side: rounder than that is not drawn on every launcher.
                        minOf(BAR_W, barMin + (barMax - barMin) * (minutes.toFloat() / peak)) / 2,
                    ),
                ) {}
                Gap(4)
                Text(
                    s.weekDays.getOrElse(i) { "" },
                    maxLines = 1,
                    style = TextStyle(
                        color = if (i == last) GlanceTheme.colors.onSurface else GlanceTheme.colors.onSurfaceVariant,
                        fontSize = 11.sp,
                        fontWeight = if (i == last) FontWeight.Bold else FontWeight.Normal,
                    ),
                )
            }
        }
    }
}

private val BAR_W: Dp = 14.dp

@Composable
private fun WeekContent(s: WidgetSnapshot) {
    val size = sizeClass()
    val extras = buildList {
        s.weekGoalDays?.let { add(s.label("weekGoalDays") + " " + it + "/7") }
        s.weekReviews?.let { add(s.label("weekReviews") + " " + it) }
    }
    val versus = if (s.weekPrevTime.isEmpty()) "" else s.label("vsLastWeek") + " " + s.weekPrevTime
    WidgetRoot(url = WidgetLinks.STATS) {
        if (size.wide && !size.tall) {
            Row(modifier = GlanceModifier.fillMaxSize()) {
                Column(modifier = GlanceModifier.defaultWeight().fillMaxHeight()) {
                    CardTitle(s.label("weekly"), R.drawable.ic_widget_stats)
                    Spacer(GlanceModifier.defaultWeight())
                    BigText(s.weekTime, fitSp(s.weekTime, size.innerW / 2 - 10.dp, if (size.innerH >= 100.dp) 36 else 26, 18))
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        DeltaText(s)
                        if (s.weekDeltaPct != null) Spacer(GlanceModifier.width(6.dp))
                        Label(versus)
                    }
                    if (size.innerH >= 100.dp) extras.forEach { Label(it) }
                }
                Spacer(GlanceModifier.width(20.dp))
                WeekBars(s, size.innerH, GlanceModifier.defaultWeight().fillMaxHeight())
            }
        } else {
            val bigSp = fitSp(s.weekTime, size.innerW, if (size.large) 40 else 26, 18)
            val showExtras = size.wide && extras.isNotEmpty()
            var bars = size.innerH.value - TITLE_HEIGHT.value - lineH(bigSp) - 12f
            if (showExtras) bars -= lineH(12)
            // The calendar (caption + 5 rows) only joins when the bars stay readable above it.
            val calendarH = 12f + lineH(12) + 4f + 5 * MONTH_CELL + 4 * 3f
            val calendar = size.large && s.monthMinutes.isNotEmpty() && bars - calendarH >= 64f
            if (calendar) bars -= calendarH
            Column(modifier = GlanceModifier.fillMaxSize()) {
                Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    CardTitle(s.label("weekly"), R.drawable.ic_widget_stats, GlanceModifier.defaultWeight())
                    DeltaText(s)
                    if (size.wide && versus.isNotEmpty()) {
                        Spacer(GlanceModifier.width(6.dp))
                        Label(versus)
                    }
                }
                BigText(s.weekTime, bigSp)
                if (showExtras) Label(extras.joinToString(" · "))
                Spacer(GlanceModifier.defaultWeight())
                WeekBars(s, bars.coerceAtMost(180f).dp, GlanceModifier.fillMaxWidth())
                if (calendar) {
                    Gap(12)
                    Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Label(s.label("recentDays"), modifier = GlanceModifier.defaultWeight())
                        if (s.monthTime.isNotEmpty()) Label(s.monthTime)
                    }
                    Gap(4)
                    Heatmap(s.monthMinutes, MONTH_CELL.dp, 3.dp, todayColumn = s.monthTodayColumn)
                }
            }
        }
    }
}

private const val MONTH_CELL = 11

class WeekReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = WeekWidget()
}
