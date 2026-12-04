package app.fushi.reader.widgets

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.Intent
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import android.widget.TextView
import androidx.datastore.preferences.core.Preferences
import androidx.glance.appwidget.GlanceAppWidgetManager
import androidx.glance.appwidget.state.getAppWidgetState
import androidx.glance.state.PreferencesGlanceStateDefinition
import app.fushi.reader.R
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * Per-widget settings, shown when a widget is added and from "Reconfigure" on Android 12+.
 * Plain Views, no Flutter. Values go into the instance's Glance preferences state
 * ([WidgetPrefs]) keyed by appWidgetId, so every placed widget is independent.
 * Text follows the app language through the snapshot's `labels` (the `config*` keys, see
 * Dart `kWidgetLabelKeys`); before the app has published a snapshot it falls back to the
 * English `strings.xml`.
 */
class WidgetConfigActivity : Activity() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var appWidgetId = AppWidgetManager.INVALID_APPWIDGET_ID

    private lateinit var themeGroup: RadioGroup
    private var privacy: RadioGroup? = null
    private var vocabSource: RadioGroup? = null
    private var profile: RadioGroup? = null
    private var snapshot: WidgetSnapshot? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Back / cancel must leave the host with RESULT_CANCELED so it drops a half-added widget.
        setResult(RESULT_CANCELED)
        appWidgetId = intent?.extras?.getInt(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
            ?: AppWidgetManager.INVALID_APPWIDGET_ID
        if (appWidgetId == AppWidgetManager.INVALID_APPWIDGET_ID) {
            finish()
            return
        }
        val provider = AppWidgetManager.getInstance(this).getAppWidgetInfo(appWidgetId)?.provider?.className.orEmpty()
        val widget = WidgetRegistry.forReceiver(provider)
        val isVocab = provider.endsWith("VocabReceiver")
        val hasPrivacy = isVocab || provider.endsWith("ContinueReceiver") || provider.endsWith("ShelfReceiver") ||
            provider.endsWith("NowPlayingReceiver") ||
            provider.endsWith("DownloadsReceiver") || provider.endsWith("OnDeckReceiver")
        // Only widgets whose content depends on the profile (goals, where cards are reviewed) get a
        // profile choice; the shelf / vocab / media widgets show the one shared library.
        val profileScoped = PROFILE_SCOPED_RECEIVERS.any { provider.endsWith(it) }
        snapshot = WidgetStore.load(this)
        val profiles = if (profileScoped) snapshot?.profiles.orEmpty() else emptyList()

        scope.launch {
            val current = try {
                val id = GlanceAppWidgetManager(this@WidgetConfigActivity).getGlanceIdBy(appWidgetId)
                WidgetConfig.from(getAppWidgetState<Preferences>(this@WidgetConfigActivity, PreferencesGlanceStateDefinition, id))
            } catch (_: Throwable) {
                WidgetConfig()
            }
            build(current, hasPrivacy, isVocab, profiles) { save(widget) }
        }
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    private fun heading(text: String): TextView = TextView(this).apply {
        this.text = text
        textSize = 14f
        setPadding(0, dp(20), 0, dp(4))
    }

    /** App-language text for snapshot label [key]; the English resource [fallback] until a snapshot exists. */
    private fun tr(key: String, fallback: Int): String = snapshot?.label(key, getString(fallback)) ?: getString(fallback)

    /** Options are (stored value, shown text). */
    private fun group(options: List<Pair<String, String>>, selected: String): RadioGroup = RadioGroup(this).apply {
        orientation = RadioGroup.VERTICAL
        options.forEach { (value, label) ->
            addView(
                RadioButton(this@WidgetConfigActivity).apply {
                    id = View.generateViewId()
                    text = label
                    tag = value
                    minHeight = dp(48)
                    isChecked = value == selected
                },
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
    }

    private fun RadioGroup.value(default: String): String =
        findViewById<RadioButton>(checkedRadioButtonId)?.tag as? String ?: default

    private fun build(
        current: WidgetConfig,
        hasPrivacy: Boolean,
        isVocab: Boolean,
        profiles: List<WidgetProfileOption>,
        onSave: () -> Unit,
    ) {
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), dp(24), dp(24), dp(24))
        }
        column.addView(TextView(this).apply {
            text = tr("configTitle", R.string.widget_config_title)
            textSize = 22f
        })
        column.addView(heading(tr("configTheme", R.string.widget_config_theme)))
        themeGroup = group(
            listOf(
                "system" to tr("configThemeSystem", R.string.widget_config_theme_system),
                "light" to tr("configThemeLight", R.string.widget_config_theme_light),
                "dark" to tr("configThemeDark", R.string.widget_config_theme_dark),
            ),
            current.theme,
        )
        column.addView(themeGroup)
        if (hasPrivacy) {
            column.addView(heading(tr("configPrivacy", R.string.widget_config_privacy)))
            privacy = group(
                listOf(
                    "follow" to tr("configPrivacyFollow", R.string.widget_config_privacy_follow),
                    "show" to tr("configPrivacyShow", R.string.widget_config_privacy_show),
                    "hide" to tr("configPrivacyHide", R.string.widget_config_privacy_hide),
                ),
                current.privacy,
            ).also { column.addView(it) }
        }
        // A single profile has nothing to choose; a pinned profile that was deleted shows as
        // "follow" (the widget already falls back to the active profile).
        if (profiles.size > 1) {
            column.addView(heading(tr("configProfile", R.string.widget_config_profile)))
            val pinned = current.profileId?.takeIf { id -> profiles.any { it.id == id } }
            profile = group(
                listOf(FOLLOW_PROFILE to tr("configProfileFollow", R.string.widget_config_profile_follow)) +
                    profiles.map { it.id.toString() to it.name },
                pinned?.toString() ?: FOLLOW_PROFILE,
            ).also { column.addView(it) }
        }
        if (isVocab) {
            column.addView(heading(tr("configVocabSource", R.string.widget_config_vocab_source)))
            vocabSource = group(
                listOf(
                    "all" to tr("configVocabAll", R.string.widget_config_vocab_all),
                    "mined" to tr("configVocabMined", R.string.widget_config_vocab_mined),
                    "favorite" to tr("configVocabFavorite", R.string.widget_config_vocab_favorite),
                ),
                current.vocabSource,
            ).also { column.addView(it) }
        }
        column.addView(
            Button(this).apply {
                text = tr("configSave", R.string.widget_config_save)
                minHeight = dp(48)
                setOnClickListener { onSave() }
            },
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                topMargin = dp(24)
            },
        )
        setContentView(ScrollView(this).apply { addView(column) })
    }

    private fun save(widget: androidx.glance.appwidget.GlanceAppWidget?) {
        val themeValue = themeGroup.value("system")
        val privacyValue = privacy?.value("follow")
        val sourceValue = vocabSource?.value("all")
        val profileValue = profile?.value(FOLLOW_PROFILE)
        scope.launch {
            try {
                val id = GlanceAppWidgetManager(this@WidgetConfigActivity).getGlanceIdBy(appWidgetId)
                updateWidgetPrefs(this@WidgetConfigActivity, widget ?: WidgetRegistry.all.first(), id) { p ->
                    p[WidgetPrefs.THEME] = themeValue
                    if (privacyValue != null) p[WidgetPrefs.PRIVACY] = privacyValue
                    if (profileValue != null) {
                        val id = profileValue.toIntOrNull()
                        if (id == null) p.remove(WidgetPrefs.PROFILE) else p[WidgetPrefs.PROFILE] = id
                    }
                    if (sourceValue != null) {
                        p[WidgetPrefs.VOCAB_SOURCE] = sourceValue
                        // A different pool makes the old "next" offset meaningless.
                        p[WidgetPrefs.VOCAB_OFFSET] = 0
                    }
                }
            } catch (_: Throwable) {
                // Saving failed (e.g. widget removed meanwhile): still close cleanly.
            }
            setResult(RESULT_OK, Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, appWidgetId))
            finish()
        }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    private companion object {
        const val FOLLOW_PROFILE = "follow"

        /** Widgets that show goals or review counts (the profile-scoped snapshot blocks). */
        val PROFILE_SCOPED_RECEIVERS = listOf(
            "TodayReceiver", "GoalsReceiver", "WeekReceiver", "StreakReceiver", "SrsReceiver",
        )
    }
}
