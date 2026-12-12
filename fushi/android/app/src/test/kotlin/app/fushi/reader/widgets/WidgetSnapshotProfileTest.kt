package app.fushi.reader.widgets

import org.json.JSONObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

/**
 * A widget pinned to a profile reads that profile's `blocks` in place of the profile-scoped
 * top-level keys (Dart computes them with the same function as the top level). These pin the
 * selection and fallback rules (same as the Apple widgets' `pinned(to:)`).
 */
class WidgetSnapshotProfileTest {
    private val snapshot = JSONObject(
        """
        {
          "day": "2026-10-23",
          "profile": {"id": 1, "name": "Japanese", "multi": true},
          "shelf": [{"id": "b1"}],
          "goals": [{"id": "total"}],
          "srs": {"provider": "fushi", "due": 5},
          "rollover": {"at": 5000, "day": "2026-10-24", "goals": [{"id": "total"}]},
          "profiles": [
            {"id": 1, "name": "Japanese"},
            {"id": 2, "name": "Chinese", "blocks": {
              "goals": [{"id": "reading"}],
              "srs": {"provider": "anki", "due": 0},
              "rollover": {"at": 5000, "day": "2026-10-24", "goals": [{"id": "reading"}]}
            }}
          ]
        }
        """.trimIndent(),
    )

    @Test
    fun followingTheActiveProfileKeepsTheTopLevel() {
        assertSame(snapshot, WidgetStore.resolveProfile(snapshot, null))
        assertSame(snapshot, WidgetStore.resolveProfile(snapshot, 1), "active profile has no blocks")
    }

    @Test
    fun aMissingProfileFallsBackToTheActiveOne() {
        assertSame(snapshot, WidgetStore.resolveProfile(snapshot, 99))
        val single = JSONObject("""{"goals": [{"id": "total"}]}""")
        assertSame(single, WidgetStore.resolveProfile(single, 2), "no profiles list")
    }

    @Test
    fun aPinnedProfileReplacesItsBlocksAndName() {
        val out = WidgetStore.resolveProfile(snapshot, 2)
        assertEquals("reading", out.getJSONArray("goals").getJSONObject(0).getString("id"))
        assertEquals("anki", out.getJSONObject("srs").getString("provider"))
        assertEquals("Chinese", out.getJSONObject("profile").getString("name"))
        assertEquals(2, out.getJSONObject("profile").getInt("id"))
        // Shared library blocks stay as they are.
        assertEquals("b1", out.getJSONArray("shelf").getJSONObject(0).getString("id"))
        // The input is not modified.
        assertEquals("total", snapshot.getJSONArray("goals").getJSONObject(0).getString("id"))
    }

    @Test
    fun thePinnedProfilesOwnRolloverIsUsedAtMidnight() {
        val out = WidgetStore.resolveRollover(WidgetStore.resolveProfile(snapshot, 2), now = 6000)
        assertEquals("2026-10-24", out.getString("day"))
        assertEquals("reading", out.getJSONArray("goals").getJSONObject(0).getString("id"))
    }

    @Test
    fun onlyATapOnAnActuallyRenderedPinSwitchesProfiles() {
        val pinned = WidgetConfig(profileId = 2)
        val review = SrsSmallWidget()
        val rendered = WidgetStore.resolveProfile(snapshot, 2).getJSONObject("profile").getInt("id")
        assertEquals(2, review.tapProfileOf(pinned, rendered))
        assertEquals(1, TodayWidget().tapProfileOf(WidgetConfig(profileId = 1), 1))
        assertNull(review.tapProfileOf(WidgetConfig(), 1))
        assertNull(review.tapProfileOf(pinned, 1), "deleted pin has fallen back to active")
        assertNull(review.tapProfileOf(pinned, null), "no snapshot")
        assertNull(ShelfWidget().tapProfileOf(pinned, rendered))
    }

    @Test
    fun theProfileChoiceIsDeclaredByTheWidgetAndHonoredOnlyThere() {
        // The settings screen offers what the widget declares; the 1x1 review widget inherits the
        // review widget's choice instead of needing its own entry in a receiver-name list.
        assertTrue(WidgetOption.PROFILE in SrsSmallWidget().options)
        assertTrue(WidgetOption.PROFILE in StreakWidget().options)
        assertFalse(WidgetOption.PROFILE in ShelfWidget().options)
        // A pin left on a widget that is not profile-scoped is ignored (it shows the active profile).
        val pinned = WidgetConfig(profileId = 2)
        assertEquals(2, SrsSmallWidget().profileOf(pinned))
        assertNull(VocabWidget().profileOf(pinned))
    }
}
