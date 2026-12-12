package app.fushi.reader.mihon

import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import androidx.preference.CheckBoxPreference
import androidx.preference.EditTextPreference
import androidx.preference.ListPreference
import androidx.preference.MultiSelectListPreference
import androidx.preference.Preference
import androidx.preference.PreferenceGroup
import androidx.preference.PreferenceManager
import androidx.preference.PreferenceScreen
import androidx.preference.SwitchPreferenceCompat
import androidx.preference.TwoStatePreference
import eu.kanade.tachiyomi.animesource.AnimeSource
import eu.kanade.tachiyomi.animesource.ConfigurableAnimeSource
import eu.kanade.tachiyomi.source.ConfigurableSource
import mextensionserver.impl.HostPreferenceSnapshot

/**
 * Android 原生宿主这一侧的源偏好桥。
 *
 * 源偏好的唯一真值是 Fushi 的 Drift `manga_source_preferences`，每次桥请求带整份快照；源自己的
 * SharedPreferences（`source_<id>`）只是扩展读写的缓存。快照写进缓存的规则与桌面 sidecar 是
 * **同一份代码**：`HostPreferenceSnapshot`（vendored overlay，`build.gradle`
 * `prepareAniyomiSourceApi` 共编进来）——库里的值相对台账变了才写，扩展在上次库变化之后自己写的
 * 值（规范化、刷新 token、缓存）保留；同一份快照随每次请求（含逐张页图）重复到达时只做比较、不落盘。
 */
internal object MihonPreferenceBridge {
    /**
     * 偏好屏：读回全部偏好；`setPreference*` 时先让这次改的那一项经偏好对象落地。
     *
     * 前置条件：快照已由 [applySnapshot] 写好（`MihonChannelHandler.invoke` 在分派任何方法之前做）。
     * 偏好对象挂进 screen 时读一次持久值，快照必须先于 `setupPreferenceScreen` 落进 store
     * （反馈 Njruv6JSaL，旧顺序 setup 在前，回传的永远是上一拍的值）。
     */
    fun applyAndRead(
        app: Application,
        source: ConfigurableSource,
        values: List<Map<String, Any?>>,
    ): List<Map<String, Any?>> = applyAndRead(
        app,
        sourceId = source.id,
        setup = source::setupPreferenceScreen,
        values = values,
    )

    /** Aniyomi 的可配置源：同一套偏好屏 / SharedPreferences 约定，只是接口不同。 */
    fun applyAndRead(
        app: Application,
        source: ConfigurableAnimeSource,
        values: List<Map<String, Any?>>,
    ): List<Map<String, Any?>> = applyAndRead(
        app,
        sourceId = (source as AnimeSource).id,
        setup = source::setupPreferenceScreen,
        values = values,
    )

    private fun applyAndRead(
        app: Application,
        sourceId: Long,
        setup: (PreferenceScreen) -> Unit,
        values: List<Map<String, Any?>>,
    ): List<Map<String, Any?>> {
        val changed = MihonPreferencePlan.of(values).changed ?: return readScreen(app, sourceId, setup)
        val screen = buildScreen(app, sourceId, setup)
        screen.findPreference<Preference>(changed.first)?.let { preference ->
            applyChange(preference, changed.second)
        }
        // 重新建一遍再读：listener 拒收时可能已自己规整并持久化（桌面 sidecar 同一假设），
        // 读回的只认 store 里的真值。
        return readScreen(app, sourceId, setup)
    }

    /** 每个带源上下文的请求（列表 / 搜索 / 取流 / 页图 / 偏好屏…）先让源读到库里的快照。 */
    fun applySnapshot(
        app: Application,
        source: ConfigurableSource,
        values: List<Map<String, Any?>>,
    ) {
        applySnapshot(source.getSourcePreferences(), ledger(app, source.id), values)
    }

    fun applySnapshot(
        app: Application,
        source: ConfigurableAnimeSource,
        values: List<Map<String, Any?>>,
    ) {
        applySnapshot(source.getSourcePreferences(), ledger(app, (source as AnimeSource).id), values)
    }

    /**
     * 快照按台账写进 [store]。「这次改的那一项」不在快照里（[MihonPreferencePlan.snapshot]），
     * 它只经偏好对象落地，与桌面 `MihonInvoker.applyPreferences(skipPreferenceKey)` 同一语义。
     */
    internal fun applySnapshot(
        store: SharedPreferences,
        ledger: SharedPreferences,
        values: List<Map<String, Any?>>,
    ) {
        val plan = MihonPreferencePlan.of(values)
        if (plan.snapshot.isEmpty()) return
        val snapshot = HostPreferenceSnapshot(preferences = store, ledger = ledger)
        plan.snapshot.forEach { (key, value) -> snapshot.offer(key, value) }
        snapshot.commit()
    }

    /**
     * 清除来源数据：源的 store 与台账一起清。只清 store 的话，之后库里恰好重复清除前的值时
     * 台账会当它「已写过」而跳过，扩展就读不到（与桌面 `SourceDataHandler` 同一理由）。
     */
    fun clear(app: Application, sourceId: Long, store: SharedPreferences) {
        store.edit().clear().commit()
        ledger(app, sourceId).edit().clear().commit()
    }

    private fun ledger(app: Application, sourceId: Long): SharedPreferences =
        app.getSharedPreferences(HostPreferenceSnapshot.ledgerName(sourceId), Context.MODE_PRIVATE)

    private fun buildScreen(
        app: Application,
        sourceId: Long,
        setup: (PreferenceScreen) -> Unit,
    ): PreferenceScreen {
        val manager = PreferenceManager(app).apply {
            sharedPreferencesName = "source_$sourceId"
        }
        val screen = manager.createPreferenceScreen(app)
        setup(screen)
        return screen
    }

    private fun readScreen(
        app: Application,
        sourceId: Long,
        setup: (PreferenceScreen) -> Unit,
    ): List<Map<String, Any?>> = flatten(buildScreen(app, sourceId, setup)).map { preference ->
        serialize(preference)
    }

    /**
     * 用户在偏好屏上改了一项：先问 change listener，收下才经偏好对象自己的 setter 保存
     * （setter 经 PreferenceManager 持久化，对象与 store 同步）。与桌面
     * `MihonInvoker.applyPreferenceChange` 同一语义。
     */
    private fun applyChange(preference: Preference, value: Any) {
        if (!preference.callChangeListener(value)) return
        when (preference) {
            is EditTextPreference -> (value as? String)?.let { preference.text = it }
            is ListPreference -> (value as? String)?.let { preference.value = it }
            is MultiSelectListPreference -> (value as? Set<*>)?.let { set ->
                preference.values = set.filterIsInstance<String>().toSet()
            }
            is TwoStatePreference -> (value as? Boolean)?.let { preference.isChecked = it }
        }
    }

    private fun flatten(group: PreferenceGroup): List<Preference> = buildList {
        for (index in 0 until group.preferenceCount) {
            val preference = group.getPreference(index)
            if (preference is PreferenceGroup) {
                addAll(flatten(preference))
            } else {
                add(preference)
            }
        }
    }

    private fun serialize(preference: Preference): Map<String, Any?> {
        val key = preference.key.orEmpty()
        val common = mutableMapOf<String, Any?>(
            "title" to (preference.title?.toString() ?: key),
            "summary" to (preference.summary?.toString() ?: ""),
        )
        val payloadKey = when (preference) {
            is CheckBoxPreference -> {
                common["value"] = preference.isChecked
                "checkBoxPreference"
            }
            is SwitchPreferenceCompat -> {
                common["value"] = preference.isChecked
                "switchPreferenceCompat"
            }
            is EditTextPreference -> {
                common["value"] = preference.text.orEmpty()
                "editTextPreference"
            }
            is ListPreference -> {
                common["entries"] = preference.entries.orEmpty().map { it.toString() }
                common["entryValues"] = preference.entryValues.orEmpty().map { it.toString() }
                common["valueIndex"] = preference.findIndexOfValue(preference.value).coerceAtLeast(0)
                "listPreference"
            }
            is MultiSelectListPreference -> {
                common["entries"] = preference.entries.orEmpty().map { it.toString() }
                common["entryValues"] = preference.entryValues.orEmpty().map { it.toString() }
                common["values"] = preference.values.toList()
                "multiSelectListPreference"
            }
            else -> "unsupportedPreference"
        }
        return mapOf("key" to key, payloadKey to common)
    }
}
