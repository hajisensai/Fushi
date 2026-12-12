package app.fushi.reader.widgets

import android.content.Context
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import org.json.JSONObject
import java.io.File

/**
 * One media entry shown by the Continue and Shelf widgets.
 *
 * [kind] is `book`, `manga`, `video` or `game`; [id] is the Dart-side stable id. [link] is the
 * deep link Dart built for the card (`continue` for local items, `server` for media-server items,
 * a `tab/...` link for interconnect remote items); empty in pre-link snapshots, where
 * [mediaUrl] rebuilds the `continue` link from [kind] / [id].
 */
data class WidgetMedia(
    val kind: String,
    val id: String,
    val title: String,
    val subtitle: String,
    val progress: Float,
    val cover: String?,
    /** Reading position text ("45%"), empty when unknown (v2). */
    val position: String = "",
    /** Relative "last active" text ("2 h ago"), empty when unknown (v2). */
    val lastActive: String = "",
    /** Pre-formatted time to finish ("≈2h 10m left"), empty when it cannot be estimated. */
    val remaining: String = "",
    val link: String = "",
)

/** One task row of the Downloads widget. [state] is active | queued | paused | failed. */
data class WidgetDownloadTask(
    val id: String,
    val title: String,
    val state: String,
    /** 0..100, null = unknown. */
    val percent: Int?,
    val speed: String,
)

/** The `downloads` block: counts, overall percent / speed and the top tasks. */
data class WidgetDownloads(
    /** Unfinished tasks (running, queued, paused, failed). */
    val count: Int = 0,
    /** Active + queued: the app keeps pushing while this is > 0. */
    val running: Int = 0,
    val percent: Int? = null,
    val speed: String = "",
    val tasks: List<WidgetDownloadTask> = emptyList(),
)

/** One in-progress media-server item of the On deck widget. */
data class WidgetOnDeckItem(
    /** `video` or `audiobook`. */
    val kind: String,
    val title: String,
    val subtitle: String,
    val server: String,
    val progress: Float,
    val position: String,
    val cover: String?,
    val lastActive: String,
    /** `fushi://widget/server?...` deep link built by Dart. */
    val link: String,
) {
    /** Adapter for the shared [Cover] composable. */
    fun asMedia() = WidgetMedia(kind = kind, id = link, title = title, subtitle = subtitle, progress = progress, cover = cover)
}

/** `state` is none (no media server) | off (servers exist, opt-in off) | ok. */
data class WidgetOnDeck(val state: String = "none", val items: List<WidgetOnDeckItem> = emptyList())

/** One immersion category row (reading / listening / watching / games) of `today.categories`. */
data class WidgetCategory(val id: String, val label: String, val ms: Long, val time: String, val link: String)

/**
 * One configured goal of `goals`. [label] / [value] / [target] / [frac] / [done] are the v1 fields;
 * the rest are the compact v2 fields computed by the app (`_goalsJson` in `widget_snapshot.dart`):
 * language and metric apart, value / target without repeated units, state and status text. An
 * older snapshot without them falls back to the v1 fields (see [WidgetStore] parsing).
 */
data class WidgetGoal(
    val id: String,
    val label: String,
    val value: String,
    val target: String,
    val frac: Float,
    val done: Boolean,
    /** `daily` | `weekly` | `monthly`. */
    val period: String = "daily",
    /** Language name, "All languages", or empty for language-less metrics (cards mined, reviews). */
    val language: String = "",
    /** "Characters · Week" (daily goals: the metric alone). */
    val caption: String = label,
    /** "14.8K / 10K". */
    val compact: String = "$value / $target",
    val targetShort: String = target,
    /** notStarted | inProgress | completed | exceeded | restDay. */
    val state: String = if (done) "completed" else "inProgress",
    /** "Completed" / "400 left" / "+4.8K" / "Rest day". */
    val status: String = "",
    /** Floored percent, 100 only when reached. */
    val pct: Int = (frac * 100).toInt().coerceIn(0, if (done) 100 else 99),
    /** v3: weekly / monthly goal split across its active days ("today's share"). */
    val splits: Boolean = false,
    /** v3: "12 / 20 today · On track" / "Rest day · 40 behind" / "Week done"; empty for daily goals. */
    val todayLine: String = "",
    /** v3: [todayLine] without the pace ("12 / 20 today" / "Rest day" / "Week done"). */
    val todayShort: String = "",
) {
    val reached: Boolean get() = state == "completed" || state == "exceeded"
    val restDay: Boolean get() = state == "restDay"
}

/** One vocabulary card of `vocab`. [origin] is `mined` or `favorite`. */
data class WidgetVocab(
    val term: String,
    val reading: String,
    val definition: String,
    val sentence: String,
    val source: String,
    val origin: String,
)

/**
 * The `nowPlaying` block: current (or last played) song / audiobook. Position is a sample taken at
 * [updatedAt]; while [playing] the widget extrapolates `positionMs + (now - updatedAt)` at render time.
 * [kind] is `music` or `audiobook`; [skipSeconds] (audiobook) is 0 for sentence skipping.
 */
data class WidgetNowPlaying(
    val kind: String,
    val title: String,
    val subtitle: String,
    val cover: String?,
    val positionMs: Long,
    val durationMs: Long,
    val playing: Boolean,
    val updatedAt: Long,
    val link: String,
    val canSkipTrack: Boolean,
    val skipSeconds: Int,
)

/** `srs` values at one render instant ([WidgetStore.srsAt]); the estimate is empty when nothing is due. */
internal data class SrsAt(val due: Int, val etaShort: String, val etaLong: String) {
    companion object {
        val NONE: SrsAt = SrsAt(0, "", "")

        /** [block] is the `srs` object or one `timeline` step; [due] is its already-resolved count. */
        fun of(block: JSONObject, due: Int): SrsAt {
            val count = due.coerceAtLeast(0)
            if (count == 0) return SrsAt(0, "", "")
            return SrsAt(count, block.optString("etaShort"), block.optString("etaLong"))
        }
    }
}

/** One entry of `profiles`: what the per-widget profile choice lists. */
data class WidgetProfileOption(val id: Int, val name: String)

data class WidgetSnapshot(
    /** Stat day key (yyyy-MM-dd) the today numbers were computed for. */
    val day: String,
    val labels: Map<String, String>,
    val moduleBooks: Boolean,
    val moduleManga: Boolean,
    val moduleVideo: Boolean,
    val moduleLookup: Boolean,
    val continueItem: WidgetMedia?,
    val shelf: List<WidgetMedia>,
    val todayTime: String,
    val todayChars: String,
    val todayGoal: Float,
    val weekTime: String,
    val weekChars: String,
    val streak: Int,
    val weekMinutes: List<Int>,
    /** Single-letter weekday labels for [weekMinutes], oldest first. */
    val weekDays: List<String>,
    val srsEnabled: Boolean,
    val srsDue: Int,
    // ---- v2 (all optional; missing -> default / null / empty) ----
    val generatedAt: Long = 0L,
    val moduleSrs: Boolean = true,
    val moduleMusic: Boolean = true,
    val moduleGames: Boolean = true,
    val privacyHideTitles: Boolean = false,
    val privacyHideDefinitions: Boolean = false,
    val privacyHideProfile: Boolean = false,
    /**
     * Name of the profile this snapshot shows (the active one, or the one the widget instance
     * pinned, see [WidgetStore.resolveProfile]); shown only when the user has more than one profile.
     */
    val profileName: String = "",
    /** The id after resolveProfile, not the possibly stale id saved in the launcher. */
    val profileId: Int? = null,
    val profileMulti: Boolean = false,
    /** Every profile (active first) for the per-widget profile choice; empty with a single profile. */
    val profiles: List<WidgetProfileOption> = emptyList(),
    val todayTotalMs: Long = 0L,
    val categories: List<WidgetCategory> = emptyList(),
    /** 0 = no time goal configured. */
    val goalMs: Long = 0L,
    val goalTime: String = "",
    val goalFrac: Float = 0f,
    val goals: List<WidgetGoal> = emptyList(),
    val weekPrevTime: String = "",
    val weekDeltaPct: Int? = null,
    val weekReviews: Int? = null,
    val weekGoalDays: Int? = null,
    val monthMinutes: List<Int> = emptyList(),
    /**
     * Column of today in the month heatmap's last row (0 = first day of the user's week,
     * `stats_week_start`). Snapshots without `firstWeekday` keep the old unaligned grid (6).
     */
    val monthTodayColumn: Int = 6,
    val monthTime: String = "",
    val monthActiveDays: Int = 0,
    val streakLongest: Int = 0,
    val streakSrsCurrent: Int? = null,
    val streakSrsLongest: Int? = null,
    val streakWeek: List<Boolean> = emptyList(),
    /** `fushi`, `anki` or `none`. */
    val srsProvider: String = "none",
    val srsLabel: String = "",
    val srsNew: Int = 0,
    val srsLearn: Int = 0,
    val srsReview: Int = 0,
    val srsReviewedToday: Int = 0,
    val srsDueTomorrow: Int = 0,
    /**
     * Estimated time to finish [srsDue] (Fushi provider only), already localized: compact
     * (`12m`, `2h45`) for one cell, long (`~12 min`) for larger layouts. Empty = no estimate.
     */
    val srsEtaShort: String = "",
    val srsEtaLong: String = "",
    val ankiPackage: String = "",
    val vocab: List<WidgetVocab> = emptyList(),
    val nowPlaying: WidgetNowPlaying? = null,
    val downloads: WidgetDownloads = WidgetDownloads(),
    val onDeck: WidgetOnDeck = WidgetOnDeck(),
) {
    /**
     * "[title] · <profile>" when the user has several profiles (so numbers can't be mistaken for
     * another profile's) unless the app-level "hide profile name" privacy setting is on.
     */
    fun withProfile(title: String): String =
        if (profileMulti && !privacyHideProfile && profileName.isNotBlank()) "$title · $profileName" else title
}

/**
 * Widget text for a `labels` [key]: what the app pushed in its current language, else the app's
 * own English for that key ([WIDGET_LABEL_FALLBACKS], e.g. before Fushi has ever run). Works on a
 * null snapshot, so call sites never spell out an English fallback of their own.
 */
internal fun WidgetSnapshot?.label(key: String): String =
    this?.labels?.get(key)?.takeIf { it.isNotEmpty() } ?: WIDGET_LABEL_FALLBACKS[key] ?: key

/** A templated [label] (`{n}` / `{age}` placeholders) filled at display time. */
internal fun WidgetSnapshot?.template(key: String, vararg values: Pair<String, String>): String {
    var text = label(key)
    for ((name, value) in values) text = text.replace("{$name}", value)
    return text
}

/** `kind_<kind>` label (Books, Manga, ...); a kind the app has no label for shows capitalized. */
internal fun WidgetSnapshot?.kindLabel(kind: String): String {
    val key = "kind_$kind"
    return this?.labels?.get(key)?.takeIf { it.isNotEmpty() } ?: WIDGET_LABEL_FALLBACKS[key]
        ?: kind.replaceFirstChar { it.uppercase() }
}

/**
 * The app's English text for every widget label key (`buildWidgetLabels()` in
 * `lib/src/platform/widget_snapshot_labels.dart`), shown until the app has pushed its own labels.
 * Generated: test/platform/home_widgets/widget_native_text_guard_test.dart rewrites the block
 * below (`FUSHI_WRITE_WIDGET_LABELS=1 flutter test <that file>`) and fails when it is stale.
 */
// BEGIN GENERATED widget label fallbacks
internal val WIDGET_LABEL_FALLBACKS: Map<String, String> = mapOf(
    "activeDays" to "Active days",
    "agoDays" to "{n} d ago",
    "agoHours" to "{n} h ago",
    "agoMinutes" to "{n} min ago",
    "agoNow" to "Just now",
    "allCaughtUp" to "All caught up",
    "ankiPermission" to "AnkiDroid permission needed",
    "books" to "Books",
    "configPrivacy" to "Privacy (titles and definitions)",
    "configPrivacyFollow" to "Follow app setting",
    "configPrivacyHide" to "Hide",
    "configPrivacyShow" to "Show",
    "configProfile" to "Profile (goals and reviews)",
    "configProfileFollow" to "Follow the active profile",
    "configSave" to "Save",
    "configTheme" to "Theme",
    "configThemeDark" to "Dark",
    "configThemeLight" to "Light",
    "configThemeSystem" to "System",
    "configTitle" to "Widget settings",
    "configVocabAll" to "All saved words",
    "configVocabFavorite" to "Favorites",
    "configVocabMined" to "Mined from reading",
    "configVocabSource" to "Vocabulary source",
    "continueEmpty" to "Nothing in progress",
    "dashboardTitle" to "Today's immersion",
    "downloadFailed" to "Failed",
    "downloadPaused" to "Paused",
    "downloadQueued" to "Queued",
    "downloadsActive" to "{n} active",
    "downloadsTitle" to "Downloads",
    "dueTomorrow" to "Due tomorrow",
    "games" to "Games",
    "goal" to "Goal",
    "goalsMore" to "+{n} more",
    "goalsTitle" to "Daily goals",
    "goalsTitleMixed" to "Goals",
    "kind_audiobook" to "Audiobook",
    "kind_book" to "Books",
    "kind_game" to "Games",
    "kind_manga" to "Manga",
    "kind_music" to "Music",
    "kind_video" to "Video",
    "listening" to "Listening",
    "longest" to "Longest",
    "lookUp" to "Look up",
    "lookup" to "Lookup",
    "lookupCamera" to "Camera",
    "lookupClipboard" to "Clipboard",
    "lookupHint" to "Type or paste",
    "manga" to "Manga",
    "next" to "Next",
    "nextWord" to "Next word",
    "noDownloads" to "No active downloads",
    "noGoals" to "Set goals in Fushi",
    "noVocab" to "No vocabulary yet",
    "nothingPlaying" to "Nothing playing",
    "nowPlaying" to "Now playing",
    "ofGoal" to "of goal",
    "onDeckEmpty" to "Nothing in progress",
    "onDeckNoServers" to "No media servers",
    "onDeckOff" to "Server items are off: enable them in the media server settings",
    "onDeckTitle" to "On deck",
    "openAnki" to "Open AnkiDroid",
    "openToRefresh" to "Open Fushi to refresh",
    "openToSetUp" to "Open Fushi to set up",
    "pause" to "Pause",
    "play" to "Play",
    "previous" to "Previous",
    "providerAnki" to "AnkiDroid",
    "providerFushi" to "Fushi SRS",
    "reading" to "Reading",
    "recent" to "Recent",
    "recentDays" to "Last 35 days",
    "recentHeatmapDays" to "Last 112 days",
    "resume" to "Continue",
    "review" to "Review",
    "reviewNow" to "Review now",
    "reviewedToday" to "Reviewed today",
    "settings" to "Settings",
    "skipBack" to "Back {n} s",
    "skipForward" to "Forward {n} s",
    "srsDone" to "Done for today",
    "srsDue" to "Due",
    "srsEtaHint" to "Estimated time to finish",
    "srsLearn" to "Learning",
    "srsNew" to "New",
    "srsOff" to "Review is off",
    "srsSetup" to "Choose a review app",
    "stats" to "Statistics",
    "streak" to "Streak",
    "streakDays" to "days",
    "streakSrs" to "Review streak",
    "thisMonth" to "This month",
    "today" to "Today",
    "updatedAgo" to "Updated {age}",
    "video" to "Video",
    "vocab" to "Vocabulary",
    "vocabTitle" to "Vocabulary of the day",
    "vsLastWeek" to "vs last week",
    "watching" to "Watching",
    "weekGoalDays" to "Goal days",
    "weekReviews" to "Reviews",
    "weekly" to "This week",
    "zeroTime" to "0 min",
)
// END GENERATED widget label fallbacks

/**
 * Persists the snapshot Flutter pushes through [WidgetChannel] and parses it for
 * the Glance widgets. The widgets run in the app process, so they read the same
 * app-private files (covers) Flutter wrote; only a small JSON blob is stored here.
 */
object WidgetStore {
    private const val PREFS = "fushi_widget_snapshot"
    private const val KEY = "snapshot"

    fun save(context: Context, json: String) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY, json).apply()
    }

    /**
     * The stored snapshot as [profileId] sees it (null = follow the active profile), with the
     * midnight rollover applied when its time has passed.
     */
    fun load(context: Context, profileId: Int? = null, now: Long = System.currentTimeMillis()): WidgetSnapshot? {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, null) ?: return null
        return try {
            parse(resolveRollover(resolveProfile(JSONObject(raw), profileId), now), now)
        } catch (_: Exception) {
            null
        }
    }

    /**
     * A widget pinned to a profile other than the active one: replace the profile-scoped top-level
     * keys with that profile's `blocks` (Dart computed them with the same function as the top level),
     * and its name. Runs before [resolveRollover] because `rollover` is one of those keys. Null, the
     * active profile (no `blocks`), or a profile that no longer exists all keep the active one.
     * Same rule as the Apple widgets' `pinned(to:)`.
     */
    internal fun resolveProfile(o: JSONObject, profileId: Int?): JSONObject {
        if (profileId == null) return o
        val list = o.optJSONArray("profiles") ?: return o
        val entry = (0 until list.length())
            .mapNotNull { list.optJSONObject(it) }
            .firstOrNull { it.optInt("id", Int.MIN_VALUE) == profileId } ?: return o
        val blocks = entry.optJSONObject("blocks") ?: return o
        val out = JSONObject(o.toString())
        blocks.keys().forEach { key -> out.put(key, blocks.get(key)) }
        (out.optJSONObject("profile") ?: JSONObject().also { out.put("profile", it) })
            .put("name", entry.optString("name"))
            .put("id", profileId)
        return out
    }

    /**
     * Once the next stat-day boundary (`rollover.at`) has passed, swap in the day-dependent blocks
     * Dart pre-computed for that day (today zeroed, streak kept or broken, week / month shifted).
     * Same rule as the Apple widgets' `resolved(at:)`; nothing is computed here.
     */
    internal fun resolveRollover(o: JSONObject, now: Long): JSONObject {
        val r = o.optJSONObject("rollover") ?: return o
        if (now < r.optLong("at", Long.MAX_VALUE)) return o
        val out = JSONObject(o.toString())
        for (key in arrayOf("day", "today", "goals", "week", "month", "streak", "heatmap")) {
            if (r.has(key)) out.put(key, r.get(key))
        }
        out.remove("rollover")
        return out
    }

    /** One `goals` entry; v2 fields fall back to the v1 ones when an older app wrote the snapshot. */
    internal fun parseGoal(it: JSONObject): WidgetGoal {
        val base = WidgetGoal(
            id = it.optString("id"),
            label = it.optString("label"),
            value = it.optString("value"),
            target = it.optString("target"),
            frac = it.optDouble("frac", 0.0).toFloat().coerceIn(0f, 1f),
            done = it.optBoolean("done", false),
        )
        fun text(key: String, fallback: String): String = it.optString(key).ifEmpty { fallback }
        return base.copy(
            period = text("period", base.period),
            language = it.optString("language"),
            caption = text("caption", base.caption),
            compact = text("compact", base.compact),
            targetShort = text("targetShort", base.targetShort),
            state = text("state", base.state),
            status = it.optString("status"),
            pct = if (it.has("pct")) it.optInt("pct", base.pct).coerceIn(0, 100) else base.pct,
            splits = it.optBoolean("splits", false),
            todayLine = it.optString("todayLine"),
            todayShort = it.optString("todayShort"),
        )
    }

    /**
     * The `srs` values that ripen without the app, resolved for [now] in one pass so the due count
     * and its time estimate always come from the same step: the last `srs.timeline` step with
     * `at <= now`, or the `srs` block itself when no step has passed (or there is no timeline).
     * A step without `due` keeps the previous count; a step without `etaShort` / `etaLong` has no
     * estimate (Dart omits it when that step's due is 0 or the estimate is off).
     */
    internal fun srsAt(srs: JSONObject?, now: Long): SrsAt {
        if (srs == null) return SrsAt.NONE
        var current: SrsAt = SrsAt.of(srs, srs.optInt("due", 0))
        val steps = srs.optJSONArray("timeline") ?: return current
        for (i in 0 until steps.length()) {
            val step = steps.optJSONObject(i) ?: continue
            if (step.optLong("at", Long.MAX_VALUE) > now) break
            current = SrsAt.of(step, step.optInt("due", current.due))
        }
        return current
    }

    /**
     * Emits the parsed snapshot every time Flutter stores a new one. The widgets collect this
     * inside their composition: Glance keeps a session (and its composition) alive after an
     * update and does not call `provideGlance` again for it, so data read once in
     * `provideGlance` would stay stale until the session ends.
     */
    fun changes(context: Context, profileId: Int? = null): Flow<WidgetSnapshot?> = callbackFlow {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val listener = SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
            if (key == KEY) trySend(load(context, profileId))
        }
        prefs.registerOnSharedPreferenceChangeListener(listener)
        awaitClose { prefs.unregisterOnSharedPreferenceChangeListener(listener) }
    }.distinctUntilChanged()

    private fun JSONObject.ints(key: String): List<Int> {
        val a = optJSONArray(key) ?: return emptyList()
        return List(a.length()) { a.optInt(it) }
    }

    private fun JSONObject.intOrNull(key: String): Int? = if (has(key) && !isNull(key)) optInt(key) else null

    /**
     * Column of today (0..6, counted from the week start) for a heatmap block that carries
     * `minutes` (oldest -> today), `firstWeekday` (ISO weekday of `minutes[0]`) and
     * `weekStart` (ISO weekday the user's week starts on; absent = Monday). Without
     * `firstWeekday` the grid stays unaligned with today in the last cell (6), as before.
     */
    internal fun heatmapTodayColumn(block: JSONObject?): Int {
        if (block == null || !block.has("firstWeekday")) return 6
        val count = block.optJSONArray("minutes")?.length() ?: 0
        if (count <= 0) return 6
        val first = block.optInt("firstWeekday", 1).coerceIn(1, 7)
        val weekStart = block.optInt("weekStart", 1).coerceIn(1, 7)
        val todayWeekday = (first - 1 + count - 1) % 7 + 1
        return Math.floorMod(todayWeekday - weekStart, 7)
    }

    private fun parse(o: JSONObject, now: Long): WidgetSnapshot {
        val labels = HashMap<String, String>()
        o.optJSONObject("labels")?.let { l -> l.keys().forEach { k -> labels[k] = l.optString(k) } }
        val modules = o.optJSONObject("modules")
        val privacy = o.optJSONObject("privacy")
        val today = o.optJSONObject("today")
        val week = o.optJSONObject("week")
        val month = o.optJSONObject("month")
        val streak = o.optJSONObject("streak")
        val srs = o.optJSONObject("srs")
        val srsNow: SrsAt = srsAt(srs, now)
        val shelf = ArrayList<WidgetMedia>()
        o.optJSONArray("shelf")?.let { a ->
            for (i in 0 until a.length()) a.optJSONObject(i)?.let { shelf.add(media(it)) }
        }
        val days = ArrayList<String>()
        week?.optJSONArray("days")?.let { a -> for (i in 0 until a.length()) days.add(a.optString(i)) }
        val categories = ArrayList<WidgetCategory>()
        today?.optJSONArray("categories")?.let { a ->
            for (i in 0 until a.length()) a.optJSONObject(i)?.let {
                categories.add(
                    WidgetCategory(
                        id = it.optString("id"),
                        label = it.optString("label"),
                        ms = it.optLong("ms", 0L).coerceAtLeast(0L),
                        time = it.optString("time"),
                        link = it.optString("link"),
                    ),
                )
            }
        }
        val goals = ArrayList<WidgetGoal>()
        o.optJSONArray("goals")?.let { a ->
            for (i in 0 until a.length()) a.optJSONObject(i)?.let {
                goals.add(parseGoal(it))
            }
        }
        val streakWeek = ArrayList<Boolean>()
        streak?.optJSONArray("week")?.let { a -> for (i in 0 until a.length()) streakWeek.add(a.optBoolean(i)) }
        val vocab = ArrayList<WidgetVocab>()
        o.optJSONArray("vocab")?.let { a ->
            for (i in 0 until a.length()) a.optJSONObject(i)?.let {
                val term = it.optString("term")
                if (term.isNotEmpty()) {
                    vocab.add(
                        WidgetVocab(
                            term = term,
                            reading = it.optString("reading"),
                            definition = it.optString("definition"),
                            sentence = it.optString("sentence"),
                            source = it.optString("source"),
                            origin = it.optString("origin"),
                        ),
                    )
                }
            }
        }
        val srsEnabled = srs?.optBoolean("enabled", false) ?: false
        val downloads = o.optJSONObject("downloads")?.let { d ->
            val tasks = ArrayList<WidgetDownloadTask>()
            d.optJSONArray("tasks")?.let { a ->
                for (i in 0 until a.length()) a.optJSONObject(i)?.let {
                    tasks.add(
                        WidgetDownloadTask(
                            id = it.optString("id"),
                            title = it.optString("title"),
                            state = it.optString("state"),
                            percent = it.intOrNull("percent")?.coerceIn(0, 100),
                            speed = it.optString("speed"),
                        ),
                    )
                }
            }
            WidgetDownloads(
                count = d.optInt("count", 0),
                running = d.optInt("running", 0),
                percent = d.intOrNull("percent")?.coerceIn(0, 100),
                speed = d.optString("speed"),
                tasks = tasks,
            )
        } ?: WidgetDownloads()
        val onDeck = o.optJSONObject("onDeck")?.let { d ->
            val items = ArrayList<WidgetOnDeckItem>()
            d.optJSONArray("items")?.let { a ->
                for (i in 0 until a.length()) a.optJSONObject(i)?.let {
                    items.add(
                        WidgetOnDeckItem(
                            kind = it.optString("kind"),
                            title = it.optString("title"),
                            subtitle = it.optString("subtitle"),
                            server = it.optString("server"),
                            progress = it.optDouble("progress", 0.0).toFloat().coerceIn(0f, 1f),
                            position = it.optString("position"),
                            cover = it.optString("cover").takeIf { c -> c.isNotEmpty() },
                            lastActive = it.optString("lastActive"),
                            link = it.optString("link"),
                        ),
                    )
                }
            }
            WidgetOnDeck(state = d.optString("state").ifEmpty { "none" }, items = items)
        } ?: WidgetOnDeck()
        return WidgetSnapshot(
            day = o.optString("day"),
            labels = labels,
            moduleBooks = modules?.optBoolean("books", true) ?: true,
            moduleManga = modules?.optBoolean("manga", true) ?: true,
            moduleVideo = modules?.optBoolean("video", true) ?: true,
            moduleLookup = modules?.optBoolean("lookup", true) ?: true,
            continueItem = o.optJSONObject("continue")?.let { media(it) },
            shelf = shelf,
            todayTime = today?.optString("time").orEmpty(),
            todayChars = today?.optString("chars").orEmpty(),
            todayGoal = (today?.optDouble("goal", 0.0) ?: 0.0).toFloat().coerceIn(0f, 1f),
            weekTime = week?.optString("time").orEmpty(),
            weekChars = week?.optString("chars").orEmpty(),
            streak = today?.optInt("streak", 0) ?: streak?.optInt("current", 0) ?: 0,
            weekMinutes = week?.ints("minutes").orEmpty(),
            weekDays = days,
            srsEnabled = srsEnabled,
            // Reviews keep ripening without the app: pick the pre-computed step for now.
            srsDue = srsNow.due,
            generatedAt = o.optLong("generatedAt", 0L),
            moduleSrs = modules?.optBoolean("srs", true) ?: true,
            moduleMusic = modules?.optBoolean("music", true) ?: true,
            moduleGames = modules?.optBoolean("games", true) ?: true,
            privacyHideTitles = privacy?.optBoolean("hideTitles", false) ?: false,
            privacyHideDefinitions = privacy?.optBoolean("hideDefinitions", false) ?: false,
            privacyHideProfile = privacy?.optBoolean("hideProfile", false) ?: false,
            profileName = o.optJSONObject("profile")?.optString("name").orEmpty(),
            profileId = o.optJSONObject("profile")?.intOrNull("id"),
            profiles = o.optJSONArray("profiles")?.let { a ->
                (0 until a.length()).mapNotNull { i ->
                    a.optJSONObject(i)?.takeIf { it.has("id") }?.let {
                        WidgetProfileOption(it.optInt("id"), it.optString("name"))
                    }
                }
            } ?: emptyList(),
            profileMulti = o.optJSONObject("profile")?.optBoolean("multi", false) ?: false,
            todayTotalMs = today?.optLong("totalMs", 0L)?.coerceAtLeast(0L) ?: 0L,
            categories = categories,
            goalMs = today?.optLong("goalMs", 0L)?.coerceAtLeast(0L) ?: 0L,
            goalTime = today?.optString("goalTime").orEmpty(),
            goalFrac = (today?.optDouble("goalFrac", 0.0) ?: 0.0).toFloat().coerceIn(0f, 1f),
            goals = goals,
            weekPrevTime = week?.optString("prevTime").orEmpty(),
            weekDeltaPct = week?.intOrNull("deltaPct"),
            weekReviews = week?.intOrNull("reviews"),
            weekGoalDays = week?.intOrNull("goalDays"),
            monthMinutes = month?.ints("minutes").orEmpty(),
            monthTodayColumn = heatmapTodayColumn(month),
            monthTime = month?.optString("time").orEmpty(),
            monthActiveDays = month?.optInt("activeDays", 0) ?: 0,
            streakLongest = streak?.optInt("longest", 0) ?: 0,
            streakSrsCurrent = streak?.intOrNull("srsCurrent"),
            streakSrsLongest = streak?.intOrNull("srsLongest"),
            streakWeek = streakWeek,
            // v1 snapshots carry no provider: derive it from the legacy enabled flag.
            srsProvider = srs?.optString("provider")?.takeIf { it.isNotEmpty() }
                ?: if (srsEnabled) "fushi" else "none",
            srsLabel = srs?.optString("label").orEmpty(),
            srsNew = srs?.optInt("new", 0) ?: 0,
            srsLearn = srs?.optInt("learn", 0) ?: 0,
            srsReview = srs?.optInt("review", 0) ?: 0,
            srsReviewedToday = srs?.optInt("reviewedToday", 0) ?: 0,
            srsDueTomorrow = srs?.optInt("dueTomorrow", 0) ?: 0,
            srsEtaShort = srsNow.etaShort,
            srsEtaLong = srsNow.etaLong,
            ankiPackage = srs?.optString("ankiPackage").orEmpty(),
            vocab = vocab,
            downloads = downloads,
            onDeck = onDeck,
            nowPlaying = o.optJSONObject("nowPlaying")?.let { nowPlaying(it) },
        )
    }

    private fun nowPlaying(o: JSONObject): WidgetNowPlaying? {
        val title = o.optString("title")
        if (title.isEmpty()) return null
        return WidgetNowPlaying(
            kind = o.optString("kind", "music"),
            title = title,
            subtitle = o.optString("subtitle"),
            cover = o.optString("cover").takeIf { it.isNotEmpty() },
            positionMs = o.optLong("positionMs", 0L).coerceAtLeast(0L),
            durationMs = o.optLong("durationMs", 0L).coerceAtLeast(0L),
            playing = o.optBoolean("playing", false),
            updatedAt = o.optLong("updatedAt", 0L),
            link = o.optString("link").ifEmpty { WidgetLinks.OPEN },
            canSkipTrack = o.optBoolean("canSkipTrack", false),
            skipSeconds = o.optInt("skipSeconds", 0).coerceAtLeast(0),
        )
    }

    private fun media(o: JSONObject) = WidgetMedia(
        kind = o.optString("kind"),
        id = o.optString("id"),
        title = o.optString("title"),
        subtitle = o.optString("subtitle"),
        progress = o.optDouble("progress", 0.0).toFloat().coerceIn(0f, 1f),
        cover = o.optString("cover").takeIf { it.isNotEmpty() },
        position = o.optString("position"),
        lastActive = o.optString("lastActive"),
        remaining = o.optString("remaining"),
        link = o.optString("link"),
    )
}

/** Loads a cover file down-sampled so the RemoteViews bitmap stays far below the binder limit. */
object WidgetBitmaps {
    fun load(path: String?, maxEdge: Int): Bitmap? {
        if (path.isNullOrEmpty()) return null
        return try {
            val file = File(path)
            if (!file.isFile) return null
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            var sample = 1
            while (bounds.outWidth / (sample * 2) >= maxEdge && bounds.outHeight / (sample * 2) >= maxEdge) {
                sample *= 2
            }
            BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })
        } catch (_: Throwable) {
            null
        }
    }
}
