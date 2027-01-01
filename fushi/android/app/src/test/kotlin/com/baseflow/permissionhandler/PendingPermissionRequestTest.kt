package com.baseflow.permissionhandler

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** permission_handler 补丁（ci/patches/hosted/permission_handler_android-10.2.1）：BUG-7056。 */
class PendingPermissionRequestTest {
    private val storage = 210
    private val install = 212
    private val dialog = 24

    private val answers = mutableListOf<Map<Int, Int>>()
    private val pending = PendingPermissionRequest()

    private fun begin() = pending.begin { answers.add(HashMap(it)) }

    /** 系统设置页开着时 Activity 重建：结果落到一个从没发过请求的新实例上。 */
    @Test
    fun resultWithoutRequestIsIgnored() {
        val manager = PermissionManager()
        // 209 在旧代码里不读 SDK 版本，直接走到空回调。
        assertFalse(manager.onActivityResult(209, 0, null))
        assertFalse(manager.onActivityResult(storage, 0, null))
        assertFalse(manager.onRequestPermissionsResult(dialog, arrayOf(), intArrayOf()))
    }

    @Test
    fun answersOnceAfterEveryAwaitedResult() {
        begin()
        pending.await(storage)
        pending.await(install)
        pending.completeIfSettled()
        assertTrue(answers.isEmpty())

        pending.results()[1] = 1
        pending.received(storage)
        assertTrue(answers.isEmpty())
        pending.results()[2] = 0
        pending.received(install)
        assertEquals(listOf(mapOf(1 to 1, 2 to 0)), answers)

        // 同一个结果再来一次：没有人在等。
        assertFalse(pending.isAwaiting(install))
        pending.received(install)
        assertEquals(1, answers.size)
    }

    @Test
    fun nothingToAskAnswersImmediately() {
        begin()
        pending.results()[1] = 1
        pending.completeIfSettled()
        assertEquals(listOf(mapOf(1 to 1)), answers)
    }

    @Test
    fun abandonedRequestNeverAnswers() {
        begin()
        pending.await(storage)
        pending.abandon()
        assertFalse(pending.isAwaiting(storage))
        pending.completeIfSettled()
        assertTrue(answers.isEmpty())
    }

    @Test
    fun newRequestDropsCodesOfTheOldOne() {
        begin()
        pending.await(storage)
        begin()
        pending.await(install)
        assertFalse(pending.isAwaiting(storage))
        assertTrue(pending.isAwaiting(install))
    }
}
