package app.fushi.reader

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ScreenOcrFrameSlotTest {
    @Test
    fun queuedCallbackAfterDrainingLatestImageDoesNotDropTheFrame() {
        val released = mutableListOf<String>()
        val slot = ScreenOcrFrameSlot<String> { released.add(it) }
        assertFalse(slot.offer(null))
        assertTrue(slot.offer("first"))
        assertFalse(slot.offer(null))
        assertEquals("first", slot.current())
        assertTrue(released.isEmpty())
        assertTrue(slot.offer("newer"))
        assertEquals(listOf("first"), released)
        assertFalse(slot.offer(null))
        assertEquals("newer", slot.current())
        slot.clear()
        slot.clear()
        assertNull(slot.current())
        assertEquals(listOf("first", "newer"), released)
    }
}
