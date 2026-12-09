package app.fushi.reader.widgets

import org.json.JSONObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertSame

/**
 * The time-dependent parts of the shared widget snapshot (`srs.timeline`, `rollover`) are resolved
 * natively at render time without recomputing anything: these pin the selection rules (same as the
 * Apple widgets' `resolved(at:)`).
 */
class WidgetSnapshotTimeTest {
    private val snapshot = JSONObject(
        """
        {
          "day": "2026-10-23",
          "today": {"time": "40m", "streak": 3},
          "streak": {"current": 3},
          "srs": {"due": 5, "timeline": [
            {"at": 1000, "due": 5}, {"at": 2000, "due": 7}, {"at": 3000, "due": 12}
          ]},
          "rollover": {
            "at": 5000, "day": "2026-10-24",
            "today": {"time": "0m", "streak": 3}, "streak": {"current": 3},
            "heatmap": {"levels": [0]}
          }
        }
        """.trimIndent(),
    )

    @Test
    fun dueFollowsTheTimelineStepAtRenderTime() {
        val srs = snapshot.getJSONObject("srs")
        assertEquals(5, WidgetStore.srsAt(srs, 999).due)
        assertEquals(5, WidgetStore.srsAt(srs, 1500).due)
        assertEquals(7, WidgetStore.srsAt(srs, 2000).due)
        assertEquals(12, WidgetStore.srsAt(srs, 99_999).due)
    }

    @Test
    fun noTimelineFallsBackToDue() {
        assertEquals(4, WidgetStore.srsAt(JSONObject("""{"due": 4}"""), 10).due)
        assertEquals(0, WidgetStore.srsAt(null, 10).due)
    }

    @Test
    fun estimateComesFromTheSameStepAsTheDueCount() {
        val srs = JSONObject(
            """
            {"due": 3, "etaShort": "2m", "etaLong": "~2 min", "timeline": [
              {"at": 1000, "due": 3, "etaShort": "2m", "etaLong": "~2 min"},
              {"at": 2000, "due": 40, "etaShort": "25m", "etaLong": "~25 min"},
              {"at": 3000, "due": 41}
            ]}
            """.trimIndent(),
        )
        // No step passed yet: the srs-level values.
        assertEquals(SrsAt(3, "2m", "~2 min"), WidgetStore.srsAt(srs, 999))
        assertEquals(SrsAt(40, "25m", "~25 min"), WidgetStore.srsAt(srs, 2500))
        // A step without an estimate has none; the previous step's estimate is not carried over.
        assertEquals(SrsAt(41, "", ""), WidgetStore.srsAt(srs, 3000))
    }

    @Test
    fun nothingDueHasNoEstimate() {
        val srs = JSONObject("""{"due": 0, "etaShort": "1m", "etaLong": "~1 min"}""")
        assertEquals(SrsAt(0, "", ""), WidgetStore.srsAt(srs, 10))
    }

    @Test
    fun rolloverIsAppliedOnlyAfterItsBoundary() {
        assertSame(snapshot, WidgetStore.resolveRollover(snapshot, 4999))
        val next = WidgetStore.resolveRollover(snapshot, 5000)
        assertEquals("2026-10-24", next.getString("day"))
        assertEquals("0m", next.getJSONObject("today").getString("time"))
        assertFalse(next.has("rollover"))
        // The source snapshot is left untouched (it is re-read on every render).
        assertEquals("2026-10-23", snapshot.getString("day"))
    }
}
