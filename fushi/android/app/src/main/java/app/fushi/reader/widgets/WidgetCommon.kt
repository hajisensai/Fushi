package app.fushi.reader.widgets

import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.net.Uri
import android.os.Build
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.glance.ColorFilter
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.GlanceTheme
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.LocalContext
import androidx.glance.LocalSize
import androidx.glance.action.Action
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.LinearProgressIndicator
import androidx.glance.appwidget.SizeMode
import androidx.glance.appwidget.action.actionStartActivity
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.provideContent
import androidx.glance.appwidget.state.updateAppWidgetState
import androidx.glance.background
import androidx.glance.color.ColorProvider as DayNightColor
import androidx.glance.currentState
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.layout.width
import androidx.glance.material3.ColorProviders
import androidx.glance.state.GlanceStateDefinition
import androidx.glance.state.PreferencesGlanceStateDefinition
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import app.fushi.reader.R
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

// One visual language for every widget: a neutral card ([WidgetRoot]), a quiet title line
// ([CardTitle]), one big value ([BigText]) and secondary text ([Label]). Only two cards have a color
// of their own: Continue (taken from the cover, WidgetCovers.kt) and reviews due (theme container).
//
// All other colors come from GlanceTheme.colors: Material You dynamic color on Android 12+, Fushi's
// own violet palette below that. A per-widget "light" / "dark" choice swaps in a fixed scheme.

internal const val MAIN_ACTIVITY = "app.fushi.reader.MainActivity"

/** The profile actually rendered by this pinned instance, shared by root and nested tap targets. */
private val LocalPinnedProfile = staticCompositionLocalOf<Int?> { null }

/** Deep link into the app. Same entry as launcher shortcuts: explicit intent to MainActivity. */
@Composable
internal fun openLink(context: Context, url: String): Action {
    val uri = Uri.parse(url)
    // Only destinations the app accepts with a profile get one; anything else opens with the
    // active profile instead of being dropped by the Dart parser (WidgetLinks.PROFILE_SCOPED_ACTIONS).
    val scoped = uri.pathSegments.firstOrNull()?.lowercase(Locale.ROOT) in WidgetLinks.PROFILE_SCOPED_ACTIONS
    val target = LocalPinnedProfile.current?.takeIf { scoped }?.let {
        uri.buildUpon().appendQueryParameter("profile", it.toString()).build()
    } ?: uri
    return actionStartActivity(
        Intent(Intent.ACTION_VIEW, target)
            .setClassName(context.packageName, MAIN_ACTIVITY)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
    )
}

/** The card's Dart-built link; pre-link snapshots fall back to `continue?kind=&id=`. */
internal fun mediaUrl(m: WidgetMedia): String =
    if (m.link.isNotEmpty()) {
        m.link
    } else {
        Uri.Builder().scheme("fushi").authority("widget").appendPath("continue")
            .appendQueryParameter("kind", m.kind).appendQueryParameter("id", m.id).build().toString()
    }

internal fun lookupUrl(word: String): String =
    Uri.Builder().scheme("fushi").authority("widget").appendPath("lookup")
        .appendQueryParameter("word", word).build().toString()

private val DAY_FORMAT = SimpleDateFormat("yyyy-MM-dd", Locale.US)

private fun dayKey(millis: Long): String = synchronized(DAY_FORMAT) { DAY_FORMAT.format(Date(millis)) }

internal fun todayKey(): String = dayKey(System.currentTimeMillis())

/**
 * Whether the snapshot's "today" numbers still describe today.
 *
 * Dart's stat day key honours the user's day-reset hour, so right after midnight the app's day
 * can legitimately still be yesterday. Rule (deliberately simple): fresh when the day equals the
 * device's local date; or when it equals yesterday, it is before 06:00 and the snapshot is less
 * than 12 h old. Anything else is yesterday's data and is shown as zero + "Open Fushi to refresh".
 */
internal fun isFresh(snapshot: WidgetSnapshot, now: Long = System.currentTimeMillis()): Boolean {
    if (snapshot.day == dayKey(now)) return true
    if (snapshot.day != dayKey(now - 24L * 3600_000L)) return false
    val hour = Calendar.getInstance().apply { timeInMillis = now }.get(Calendar.HOUR_OF_DAY)
    return hour < 6 && snapshot.generatedAt > 0 && now - snapshot.generatedAt < 12L * 3600_000L
}

internal fun glyphOf(title: String): String =
    if (title.isEmpty()) "" else String(Character.toChars(title.codePointAt(0)))

/**
 * "Just now" / "5 min ago" / "3 h ago" / "2 d ago": Dart-localized templates from the snapshot
 * (`agoNow` / `agoMinutes` / `agoHours` / `agoDays`), filled at render time.
 */
internal fun ageText(s: WidgetSnapshot): String {
    if (s.generatedAt <= 0) return ""
    val minutes = ((System.currentTimeMillis() - s.generatedAt) / 60_000L).coerceAtLeast(0)
    return when {
        minutes < 1 -> s.label("agoNow")
        minutes < 60 -> s.template("agoMinutes", "n" to minutes.toString())
        minutes < 24 * 60 -> s.template("agoHours", "n" to (minutes / 60).toString())
        else -> s.template("agoDays", "n" to (minutes / (24 * 60)).toString())
    }
}

// ---------------------------------------------------------------------------
// Per-instance configuration (Glance preferences state, keyed by appWidgetId)
// ---------------------------------------------------------------------------

internal object WidgetPrefs {
    val THEME = stringPreferencesKey("theme") // system | light | dark
    val PRIVACY = stringPreferencesKey("privacy") // follow | show | hide
    val VOCAB_SOURCE = stringPreferencesKey("vocab_source") // all | mined | favorite
    val VOCAB_OFFSET = intPreferencesKey("vocab_offset")
    val VOCAB_OFFSET_DAY = stringPreferencesKey("vocab_offset_day")
    /** Pinned profile id (Fushi `profiles.id`); absent = follow the active profile. */
    val PROFILE = intPreferencesKey("profile")
}

/** A per-instance choice on the widget settings screen (besides theme). */
enum class WidgetOption {
    /** Hide titles / definitions (overrides the app default). */
    PRIVACY,

    /** Which saved words the vocabulary widget rotates through. */
    VOCAB_SOURCE,

    /**
     * Pin a profile: only for widgets whose content is profile-scoped (goals, where and which
     * library cards are reviewed), see [WidgetStore.resolveProfile].
     */
    PROFILE,
}

data class WidgetConfig(
    val theme: String = "system",
    val privacy: String = "follow",
    val vocabSource: String = "all",
    val vocabOffset: Int = 0,
    /** Pinned profile; null = follow the active profile. See [WidgetStore.resolveProfile]. */
    val profileId: Int? = null,
) {
    /** Priority: instance choice > app default (snapshot.privacy) > show. */
    fun hideTitles(s: WidgetSnapshot?): Boolean = when (privacy) {
        "hide" -> true
        "show" -> false
        else -> s?.privacyHideTitles ?: false
    }

    fun hideDefinitions(s: WidgetSnapshot?): Boolean = when (privacy) {
        "hide" -> true
        "show" -> false
        else -> s?.privacyHideDefinitions ?: false
    }

    companion object {
        fun from(p: Preferences): WidgetConfig {
            val today = todayKey()
            return WidgetConfig(
                theme = p[WidgetPrefs.THEME] ?: "system",
                privacy = p[WidgetPrefs.PRIVACY] ?: "follow",
                vocabSource = p[WidgetPrefs.VOCAB_SOURCE] ?: "all",
                // The "next" presses are only meaningful for the day they were made.
                vocabOffset = if (p[WidgetPrefs.VOCAB_OFFSET_DAY] == today) p[WidgetPrefs.VOCAB_OFFSET] ?: 0 else 0,
                profileId = p[WidgetPrefs.PROFILE],
            )
        }
    }
}

/** Below Android 12 there is no dynamic color: the app's default violet, light and dark. */
private val FUSHI_LIGHT: ColorScheme = lightColorScheme(
    primary = Color(0xFF5A2FD6),
    onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFFDCCFFF),
    onPrimaryContainer = Color(0xFF24085F),
    secondaryContainer = Color(0xFFECE6F6),
    onSecondaryContainer = Color(0xFF24085F),
    background = Color(0xFFF5F2FA),
    onBackground = Color(0xFF1B1822),
    surface = Color(0xFFFFFFFF),
    onSurface = Color(0xFF1B1822),
    surfaceVariant = Color(0xFFE3DCEF),
    onSurfaceVariant = Color(0xFF5F596D),
    outline = Color(0xFF8D869C),
)

private val FUSHI_DARK: ColorScheme = darkColorScheme(
    primary = Color(0xFFCCB8FF),
    onPrimary = Color(0xFF32108A),
    primaryContainer = Color(0xFF4A31A0),
    onPrimaryContainer = Color(0xFFECE1FF),
    secondaryContainer = Color(0xFF36313F),
    onSecondaryContainer = Color(0xFFECE1FF),
    background = Color(0xFF121016),
    onBackground = Color(0xFFECE8F2),
    surface = Color(0xFF1E1B24),
    onSurface = Color(0xFFECE8F2),
    surfaceVariant = Color(0xFF36313F),
    onSurfaceVariant = Color(0xFFAAA3B7),
    outline = Color(0xFF7D768B),
)

/** The card is `surface`; a fixed dynamic scheme takes the tone the resource palette uses for it. */
private fun schemeFor(context: Context, dark: Boolean): ColorScheme =
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        if (dark) {
            dynamicDarkColorScheme(context).let { it.copy(surface = it.surfaceContainer) }
        } else {
            dynamicLightColorScheme(context).let { it.copy(surface = it.surfaceContainerLowest) }
        }
    } else {
        if (dark) FUSHI_DARK else FUSHI_LIGHT
    }

@Composable
internal fun FushiTheme(mode: String, content: @Composable () -> Unit) {
    val context = LocalContext.current
    if (mode == "light" || mode == "dark") {
        val scheme = remember(mode) { schemeFor(context, mode == "dark") }
        GlanceTheme(colors = ColorProviders(light = scheme, dark = scheme), content = content)
    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        GlanceTheme(content = content)
    } else {
        GlanceTheme(colors = ColorProviders(light = FUSHI_LIGHT, dark = FUSHI_DARK), content = content)
    }
}

// ---------------------------------------------------------------------------
// Sizes
// ---------------------------------------------------------------------------

/** Widths / heights at or below this are one launcher cell ([SizeClass.compact] layouts). */
internal val COMPACT_MAX: Dp = 100.dp

/** The widget's real size and what fits in it. [innerW] / [innerH] are inside the card padding. */
internal class SizeClass(val width: Dp, val height: Dp) {
    val wide: Boolean = width >= 220.dp
    val tall: Boolean = height >= 190.dp
    val compact: Boolean = width <= COMPACT_MAX || height <= COMPACT_MAX
    val roomyCompact: Boolean = width >= 80.dp && height >= 80.dp

    /** Roomy in both directions: show the full layout. */
    val large: Boolean get() = wide && tall

    val innerW: Dp = width - CARD_PADDING * 2
    val innerH: Dp = height - CARD_PADDING * 2
}

@Composable
internal fun sizeClass(): SizeClass = LocalSize.current.let { SizeClass(it.width, it.height) }

/**
 * Base for every Fushi widget: laid out for its exact size (covers, bars and heatmaps are drawn to
 * fill the card, which size buckets cannot do), per-instance preferences state, theme override, and
 * the snapshot collected inside the composition.
 */
abstract class FushiGlanceWidget : GlanceAppWidget() {
    override val sizeMode: SizeMode = SizeMode.Exact
    override val stateDefinition: GlanceStateDefinition<*> = PreferencesGlanceStateDefinition

    /**
     * Per-instance choices this widget honors; [WidgetConfigActivity] offers exactly these. Theme is
     * always offered. [WidgetOption.PROFILE] also decides whether the instance's pinned profile is
     * applied at all ([profileOf]).
     */
    open val options: Set<WidgetOption> = emptySet()

    /** The profile this instance shows: its pinned one if it is profile-scoped, else the active one. */
    fun profileOf(cfg: WidgetConfig): Int? = if (WidgetOption.PROFILE in options) cfg.profileId else null

    /** A deleted pin falls back to the active snapshot and must not switch on tap. */
    fun tapProfileOf(cfg: WidgetConfig, renderedId: Int?): Int? = profileOf(cfg)?.takeIf { it == renderedId }

    /** Extra work before the first frame (e.g. reading AnkiDroid off the main thread). */
    protected open suspend fun prepare(context: Context, id: GlanceId) {}

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        prepare(context, id)
        provideContent {
            val cfg = WidgetConfig.from(currentState<Preferences>())
            FushiTheme(cfg.theme) {
                val snapshot = rememberSnapshot(context, profileOf(cfg))
                val target = tapProfileOf(cfg, snapshot?.profileId)
                CompositionLocalProvider(LocalPinnedProfile provides target) {
                    Content(context, snapshot, cfg)
                }
            }
        }
    }

    @Composable
    abstract fun Content(context: Context, snapshot: WidgetSnapshot?, cfg: WidgetConfig)
}

/** Writes per-instance values into the widget's Glance state and re-renders that instance. */
internal suspend fun updateWidgetPrefs(
    context: Context,
    widget: GlanceAppWidget,
    id: GlanceId,
    block: (androidx.datastore.preferences.core.MutablePreferences) -> Unit,
) {
    updateAppWidgetState(context, PreferencesGlanceStateDefinition, id) { prefs ->
        prefs.toMutablePreferences().also(block)
    }
    widget.update(context, id)
}

/**
 * The current snapshot, re-read whenever Flutter stores a new one. Glance does not call
 * `provideGlance` again for a session that is still running, so widgets must observe the
 * store from inside the composition (see [WidgetStore.changes]).
 */
@Composable
internal fun rememberSnapshot(context: Context, profileId: Int? = null): WidgetSnapshot? {
    val initial = remember(profileId) { WidgetStore.load(context, profileId) }
    val flow = remember(profileId) { WidgetStore.changes(context, profileId) }
    return flow.collectAsState(initial).value
}

// ---------------------------------------------------------------------------
// Shared building blocks
// ---------------------------------------------------------------------------

internal val CARD_PADDING: Dp = 16.dp

/**
 * Rounded color fill. Corner clipping needs Android 12; below that a rounded shape drawable is
 * tinted instead, so chips, bars and cards are not square there.
 */
internal fun GlanceModifier.fill(color: ColorProvider, radius: Dp): GlanceModifier =
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        background(color).cornerRadius(radius)
    } else {
        val shape = when {
            radius < 10.dp -> R.drawable.widget_fill_4
            radius < 18.dp -> R.drawable.widget_fill_12
            else -> R.drawable.widget_fill_24
        }
        background(ImageProvider(shape), colorFilter = ColorFilter.tint(color))
    }

@Composable
internal fun WidgetRoot(
    url: String?,
    action: Action? = null,
    padding: Dp = CARD_PADDING,
    color: ColorProvider = GlanceTheme.colors.surface,
    content: @Composable () -> Unit,
) {
    val context = LocalContext.current
    var modifier: GlanceModifier = GlanceModifier.fillMaxSize()
    modifier = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        modifier.background(color).cornerRadius(android.R.dimen.system_app_widget_background_radius)
    } else {
        modifier.fill(color, 24.dp)
    }
    modifier = modifier.padding(padding)
    if (action != null) modifier = modifier.clickable(action)
    else if (url != null) modifier = modifier.clickable(openLink(context, url))
    Box(modifier = modifier, content = content)
}

/** The quiet first line of every card: small icon + what this card is about. */
@Composable
internal fun CardTitle(
    text: String,
    icon: Int? = null,
    modifier: GlanceModifier = GlanceModifier,
    color: ColorProvider = GlanceTheme.colors.onSurfaceVariant,
) {
    Row(modifier = modifier.height(TITLE_HEIGHT), verticalAlignment = Alignment.CenterVertically) {
        if (icon != null) {
            Image(
                provider = ImageProvider(icon),
                contentDescription = null,
                colorFilter = ColorFilter.tint(color),
                modifier = GlanceModifier.size(18.dp),
            )
            Spacer(GlanceModifier.width(6.dp))
        }
        Text(
            text,
            maxLines = 1,
            style = TextStyle(color = color, fontSize = 13.sp, fontWeight = FontWeight.Medium),
        )
    }
}

internal val TITLE_HEIGHT: Dp = 20.dp

/** The one big value of a card, with an optional small unit after it. */
@Composable
internal fun BigText(
    text: String,
    size: Int,
    unit: String = "",
    color: ColorProvider = GlanceTheme.colors.onSurface,
    unitColor: ColorProvider = GlanceTheme.colors.onSurfaceVariant,
) {
    Row(verticalAlignment = Alignment.Bottom) {
        Text(
            text,
            maxLines = 1,
            style = TextStyle(color = color, fontSize = size.sp, fontWeight = FontWeight.Bold),
        )
        if (unit.isNotEmpty()) {
            Text(
                unit,
                maxLines = 1,
                // Sits on the big text's baseline rather than on its descent.
                modifier = GlanceModifier.padding(start = 4.dp, bottom = (size * 0.13f).dp),
                style = TextStyle(color = unitColor, fontSize = 14.sp, fontWeight = FontWeight.Medium),
            )
        }
    }
}

/** Height a line of [sp] text takes (Glance cannot measure; CJK fallback fonts are the tall ones). */
internal fun lineH(sp: Int): Float = sp * 1.4f

/** Largest size from [max] down to [min] at which [text] fits [width] on one line. */
internal fun fitSp(text: String, width: Dp, max: Int, min: Int): Int {
    var sp = max
    while (sp > min && GoalsLayoutPolicy.estimateTextWidth(text, sp) > width.value) sp--
    return sp
}

@Composable
internal fun Label(
    text: String,
    color: ColorProvider = GlanceTheme.colors.onSurfaceVariant,
    modifier: GlanceModifier = GlanceModifier,
    size: Int = 12,
) = Text(text, modifier = modifier, maxLines = 1, style = TextStyle(color = color, fontSize = size.sp))

@Composable
internal fun Title(text: String, size: Int = 16, maxLines: Int = 2, modifier: GlanceModifier = GlanceModifier) =
    Text(
        text,
        modifier = modifier,
        maxLines = maxLines,
        style = TextStyle(color = GlanceTheme.colors.onSurface, fontSize = size.sp, fontWeight = FontWeight.Bold),
    )

/** The card's main button. The card itself is the tap target, so this carries no action of its own. */
@Composable
internal fun MainButton(
    text: String,
    modifier: GlanceModifier = GlanceModifier,
    height: Dp = 44.dp,
    color: ColorProvider = GlanceTheme.colors.primary,
    onColor: ColorProvider = GlanceTheme.colors.onPrimary,
) {
    Box(
        modifier = modifier.height(height).fill(color, height / 2).padding(horizontal = 18.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text,
            maxLines = 1,
            style = TextStyle(color = onColor, fontSize = 14.sp, fontWeight = FontWeight.Bold),
        )
    }
}

/** Thin progress line in the theme color. */
@Composable
internal fun Bar(
    progress: Float,
    modifier: GlanceModifier,
    color: ColorProvider = GlanceTheme.colors.primary,
) = LinearProgressIndicator(
    progress = progress.coerceIn(0f, 1f),
    modifier = modifier.height(4.dp),
    color = color,
    backgroundColor = GlanceTheme.colors.surfaceVariant,
)

/**
 * Generic "open Fushi" hint: the localized `openToSetUp` label. Before the app has pushed any
 * snapshot ([snapshot] null) a widget may show its own more specific [preLaunch] text instead.
 */
@Composable
internal fun SetupHint(snapshot: WidgetSnapshot?, preLaunch: String? = null, url: String = WidgetLinks.OPEN) {
    MessageHint(if (snapshot == null && preLaunch != null) preLaunch else snapshot.label("openToSetUp"), url)
}

/** A widget-filling empty-state [message] (already localized), tapping through to [url]. */
@Composable
internal fun MessageHint(message: String, url: String = WidgetLinks.OPEN) {
    WidgetRoot(url = url) {
        Column(modifier = GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                message,
                maxLines = 4,
                style = TextStyle(color = GlanceTheme.colors.onSurfaceVariant, fontSize = 14.sp, fontWeight = FontWeight.Medium),
            )
        }
    }
}

@Composable
internal fun StaleHint(snapshot: WidgetSnapshot) {
    Label(snapshot.label("openToRefresh"), GlanceTheme.colors.error, size = 11)
}

/** A progress ring drawn with Canvas (Glance has no arc primitive), tinted with theme colors. */
@Composable
internal fun Ring(
    frac: Float,
    size: Dp,
    color: ColorProvider,
    modifier: GlanceModifier = GlanceModifier,
    px: Int = RING_PX,
) {
    val bitmap = remember(frac, px) { ringBitmap(frac.coerceIn(0f, 1f), px) }
    Image(
        provider = ImageProvider(bitmap),
        contentDescription = null,
        colorFilter = ColorFilter.tint(color),
        modifier = modifier.size(size),
    )
}

internal const val RING_PX = 128

/** White ring on transparent: faint full track + opaque arc; tinted by the caller. */
private fun ringBitmap(frac: Float, px: Int): Bitmap {
    val bmp = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(bmp)
    val strokePx = px * 0.115f
    val inset = strokePx / 2f + 1f
    val rect = RectF(inset, inset, px - inset, px - inset)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = strokePx
        strokeCap = Paint.Cap.ROUND
        color = android.graphics.Color.WHITE
    }
    paint.alpha = 46
    canvas.drawArc(rect, 0f, 360f, false, paint)
    if (frac > 0f) {
        paint.alpha = 255
        canvas.drawArc(rect, -90f, 360f * frac, false, paint)
    }
    return bmp
}

/**
 * Heatmap colors by level: 0 = empty cell, 1..4 = the theme color mixed into it. Mixed separately for
 * day and night, so a night-mode switch recolors the cells without a re-render.
 */
@Composable
internal fun heatColors(): List<ColorProvider> {
    val context = LocalContext.current
    val empty = GlanceTheme.colors.surfaceVariant
    val full = GlanceTheme.colors.primary
    return remember(empty, full) {
        val day = nightContext(context, false)
        val night = nightContext(context, true)
        HEAT_MIX.map { t ->
            DayNightColor(
                day = lerp(empty.getColor(day), full.getColor(day), t),
                night = lerp(empty.getColor(night), full.getColor(night), t),
            )
        }
    }
}

private val HEAT_MIX: List<Float> = listOf(0f, 0.28f, 0.48f, 0.72f, 1f)

private fun nightContext(context: Context, night: Boolean): Context {
    val mode = if (night) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
    val config = Configuration(context.resources.configuration)
    config.uiMode = (config.uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or mode
    return context.createConfigurationContext(config)
}

/** Bucket minutes into 0..4 relative to the busiest day of the series. */
internal fun heatLevel(minutes: Int, peak: Int): Int = when {
    minutes <= 0 -> 0
    peak <= 0 -> 1
    else -> (1 + (minutes.toFloat() / peak * 3.999f).toInt()).coerceIn(1, 4)
}

@Composable
internal fun Gap(h: Int) = Spacer(GlanceModifier.height(h.dp))

internal val MIN_TOUCH: Dp = 48.dp

/** Every placed widget class, for `refreshAll` and the configuration screen. */
internal object WidgetRegistry {
    /**
     * Receiver simple name (manifest `<receiver>`) -> its widget. One entry per receiver: a widget
     * missing here is never refreshed when Flutter pushes a new snapshot.
     */
    private val byReceiver: Map<String, GlanceAppWidget> = linkedMapOf(
        "ContinueReceiver" to ContinueWidget(),
        "TodayReceiver" to TodayWidget(),
        "SrsReceiver" to SrsWidget(),
        "SrsSmallReceiver" to SrsSmallWidget(),
        "ShelfReceiver" to ShelfWidget(),
        "WeekReceiver" to WeekWidget(),
        "ShortcutsReceiver" to ShortcutsWidget(),
        "GoalsReceiver" to GoalsWidget(),
        "StreakReceiver" to StreakWidget(),
        "VocabReceiver" to VocabWidget(),
        "NowPlayingReceiver" to NowPlayingWidget(),
        "DownloadsReceiver" to DownloadsWidget(),
        "OnDeckReceiver" to OnDeckWidget(),
    )

    val all: List<GlanceAppWidget> = byReceiver.values.toList()

    /** Widget instance for an appwidget-provider receiver class name, or null. */
    fun forReceiver(className: String): GlanceAppWidget? = byReceiver[className.substringAfterLast('.')]
}
