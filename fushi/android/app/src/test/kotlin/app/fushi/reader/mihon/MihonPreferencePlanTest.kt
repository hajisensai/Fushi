package app.fushi.reader.mihon

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** 反馈 Njruv6JSaL：偏好桥请求的写入拆分（快照 vs 这次改的那一项）。 */
class MihonPreferencePlanTest {
    private fun context(changed: String?): Map<String, Any?> = buildMap {
        put("key", MihonPreferencePlan.CONTEXT_KEY)
        put("sourceId", "42")
        if (changed != null) put("changedPreferenceKey", changed)
    }

    private val provider: Map<String, Any?> = mapOf(
        "key" to "debrid_provider",
        "listPreference" to mapOf(
            "title" to "Debrid Provider",
            "valueIndex" to 2,
            "entries" to listOf("None", "RealDebrid", "TorBox"),
            "entryValues" to listOf("none", "realdebrid", "torbox"),
        ),
    )

    private fun token(value: String): Map<String, Any?> = mapOf(
        "key" to "token",
        "editTextPreference" to mapOf("title" to "Token", "value" to value),
    )

    @Test
    fun setPreferenceSplitsChangedKeyFromSnapshot() {
        val plan = MihonPreferencePlan.of(listOf(context("token"), provider, token("abc")))
        assertEquals(listOf<Pair<String, Any>>("debrid_provider" to "torbox"), plan.snapshot)
        assertEquals("token" to "abc", plan.changed)
    }

    @Test
    fun plainRequestWritesWholeSnapshotAndChangesNothing() {
        val plan = MihonPreferencePlan.of(listOf(context(null), provider, token("abc")))
        assertEquals(
            listOf<Pair<String, Any>>("debrid_provider" to "torbox", "token" to "abc"),
            plan.snapshot,
        )
        assertNull(plan.changed)
    }
}
