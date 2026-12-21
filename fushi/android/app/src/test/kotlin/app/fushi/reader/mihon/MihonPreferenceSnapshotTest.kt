package app.fushi.reader.mihon

import android.content.SharedPreferences
import mextensionserver.impl.HostPreferenceSnapshot
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull

/**
 * M2a：Android 原生宿主写源偏好快照走与桌面 sidecar 同一份 `HostPreferenceSnapshot` 台账。
 *
 * 旧实现（BUG-3520 记下的两端语义差异）每次请求、每张页图都把整份快照无条件 `commit()`：扩展在两次
 * 设置之间自己写的同键值被下一次请求盖回，热路径上每次一次同步写盘。
 */
class MihonPreferenceSnapshotTest {
    private val store = MemoryPreferences()
    private val ledger = MemoryPreferences()

    private fun context(changed: String? = null): Map<String, Any?> = buildMap {
        put("key", MihonPreferencePlan.CONTEXT_KEY)
        put("sourceId", "42")
        if (changed != null) put("changedPreferenceKey", changed)
    }

    private fun token(value: String): Map<String, Any?> = mapOf(
        "key" to "token",
        "editTextPreference" to mapOf("title" to "Token", "value" to value),
    )

    private fun apply(vararg entries: Map<String, Any?>) {
        MihonPreferenceBridge.applySnapshot(store, ledger, listOf(context(), *entries))
    }

    @Test
    fun clearByIdRemovesStoreAndLedgerWithoutLoadingAnExtension() {
        apply(token("abc"))
        val stores = mapOf("source_42" to store, "source_42_fushi_host_snapshot" to ledger)
        HostPreferenceSnapshot.clearById(42L) { stores.getValue(it) }
        assertNull(store.getString("token", null))
        assertNull(ledger.getString("token", null))
        apply(token("abc"))
        assertEquals("abc", store.getString("token", null))
    }

    @Test
    fun repeatedSnapshotIsAPureComparisonWithoutDiskWrites() {
        apply(token("abc"))
        assertEquals("abc", store.getString("token", null))
        val storeCommits = store.commits
        val ledgerCommits = ledger.commits

        apply(token("abc"))
        apply(token("abc"))

        assertEquals(storeCommits, store.commits)
        assertEquals(ledgerCommits, ledger.commits)
    }

    @Test
    fun valueTheExtensionWroteSurvivesUntilTheDatabaseChanges() {
        apply(token("abc"))
        store.edit().putString("token", "refreshed-by-extension").commit()

        apply(token("abc"))
        assertEquals("refreshed-by-extension", store.getString("token", null))

        apply(token("from-database"))
        assertEquals("from-database", store.getString("token", null))
    }

    @Test
    fun changedKeyIsLeftToThePreferenceObject() {
        MihonPreferenceBridge.applySnapshot(store, ledger, listOf(context(changed = "token"), token("typed")))
        assertFalse(store.contains("token"))
        assertNull(ledger.getString("token", null))
    }

    @Test
    fun ledgerNeverHoldsThePlainValue() {
        apply(token("hunter2-secret"))
        assertEquals(HostPreferenceSnapshot.fingerprint("hunter2-secret"), ledger.getString("token", null))
    }

    @Test
    fun valuesKeepTheTypesTheSourceReadsBack() {
        assertEquals(true, HostPreferenceSnapshot.valueOf(mapOf("checkBoxPreference" to mapOf("value" to true))))
        assertEquals(false, HostPreferenceSnapshot.valueOf(mapOf("switchPreferenceCompat" to mapOf("value" to false))))
        assertEquals("", HostPreferenceSnapshot.valueOf(token("")))
        assertEquals(
            setOf("a", "b"),
            HostPreferenceSnapshot.valueOf(mapOf("multiSelectListPreference" to mapOf("values" to listOf("a", "b")))),
        )
        // 越界 / 缺 entryValues 的列表项没有可用值，不写（不猜第 0 项）。
        assertNull(
            HostPreferenceSnapshot.valueOf(
                mapOf("listPreference" to mapOf("valueIndex" to 5, "entryValues" to listOf("x"))),
            ),
        )
        assertNull(HostPreferenceSnapshot.valueOf(mapOf("unsupportedPreference" to mapOf("title" to "?"))))
    }
}

/** 内存里的 SharedPreferences，数 commit 次数（单测不跑 Robolectric）。 */
private class MemoryPreferences : SharedPreferences {
    private val values = mutableMapOf<String, Any?>()
    var commits = 0
        private set

    override fun getAll(): MutableMap<String, *> = values.toMutableMap()

    override fun getString(key: String?, defValue: String?): String? = values[key] as? String ?: defValue

    @Suppress("UNCHECKED_CAST")
    override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? =
        (values[key] as? Set<String>)?.toMutableSet() ?: defValues

    override fun getInt(key: String?, defValue: Int): Int = values[key] as? Int ?: defValue

    override fun getLong(key: String?, defValue: Long): Long = values[key] as? Long ?: defValue

    override fun getFloat(key: String?, defValue: Float): Float = values[key] as? Float ?: defValue

    override fun getBoolean(key: String?, defValue: Boolean): Boolean = values[key] as? Boolean ?: defValue

    override fun contains(key: String?): Boolean = values.containsKey(key)

    override fun edit(): SharedPreferences.Editor = Editor()

    override fun registerOnSharedPreferenceChangeListener(
        listener: SharedPreferences.OnSharedPreferenceChangeListener?,
    ) = Unit

    override fun unregisterOnSharedPreferenceChangeListener(
        listener: SharedPreferences.OnSharedPreferenceChangeListener?,
    ) = Unit

    private inner class Editor : SharedPreferences.Editor {
        private val pending = mutableMapOf<String, Any?>()
        private var clear = false

        private fun put(key: String?, value: Any?): SharedPreferences.Editor {
            pending[key!!] = value
            return this
        }

        override fun putString(key: String?, value: String?) = put(key, value)

        override fun putStringSet(key: String?, values: MutableSet<String>?) = put(key, values?.toSet())

        override fun putInt(key: String?, value: Int) = put(key, value)

        override fun putLong(key: String?, value: Long) = put(key, value)

        override fun putFloat(key: String?, value: Float) = put(key, value)

        override fun putBoolean(key: String?, value: Boolean) = put(key, value)

        override fun remove(key: String?) = put(key, null)

        override fun clear(): SharedPreferences.Editor {
            clear = true
            return this
        }

        override fun commit(): Boolean {
            commits++
            if (clear) values.clear()
            pending.forEach { (key, value) -> if (value == null) values.remove(key) else values[key] = value }
            return true
        }

        override fun apply() {
            commit()
        }
    }
}
