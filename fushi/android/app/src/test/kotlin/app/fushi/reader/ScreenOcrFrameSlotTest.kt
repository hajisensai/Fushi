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

    /** BUG-7062：画面一直在动（游戏）时，定格之后还会到几帧；占着槽不还，下一次截屏就再也等不到帧。 */
    @Test
    fun framesArrivingAfterTheFreezeAreHandedBackSoTheNextCaptureGetsNewOnes() {
        val released = mutableListOf<String>()
        val slot = ScreenOcrFrameSlot<String> { released.add(it) }
        slot.start()
        assertTrue(slot.offer("frozen"))
        assertTrue(slot.stop())
        assertFalse(slot.stop())
        assertFalse(slot.offer("late-1"))
        assertFalse(slot.offer("late-2"))
        assertEquals("frozen", slot.current())
        assertEquals(listOf("late-1", "late-2"), released)
        slot.clear()

        slot.start()
        assertTrue(slot.offer("second"))
        assertEquals("second", slot.current())
    }
}
