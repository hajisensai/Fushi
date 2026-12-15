package app.fushi.reader

import app.fushi.reader.FloatingLyricLookupEvent.CLOSED
import app.fushi.reader.FloatingLyricLookupEvent.SHOWN
import kotlin.test.Test
import kotlin.test.assertEquals

/** 悬浮字幕「浮窗 ↔ 查词窗」会话协议的两台纯状态机。 */
class FloatingLyricLookupSessionTest {
    // ── 查词窗侧：生命周期 → 回报 ───────────────────────────────────────────────

    private sealed interface Step {
        data class Create(val session: Long) : Step
        data class NewIntent(val session: Long) : Step
        object Resume : Step
        data class Pause(val finishing: Boolean) : Step
        object Stop : Step
    }

    private fun report(vararg steps: Step): List<Pair<FloatingLyricLookupEvent, Long>> {
        val sent = mutableListOf<Pair<FloatingLyricLookupEvent, Long>>()
        val reporter = FloatingLyricLookupReporter { event, session -> sent += event to session }
        for (step in steps) {
            when (step) {
                is Step.Create -> reporter.onCreate(step.session)
                is Step.NewIntent -> reporter.onNewIntent(step.session)
                Step.Resume -> reporter.onResume()
                is Step.Pause -> reporter.onPause(step.finishing)
                Step.Stop -> reporter.onStop()
            }
        }
        return sent
    }

    @Test
    fun reporterStaysSilentForOtherEntries() {
        assertEquals(
            emptyList(),
            report(Step.Create(0), Step.Resume, Step.Pause(true), Step.Stop),
        )
    }

    @Test
    fun reporterReportsShownThenExactlyOneClosed() {
        // 正常关窗：onPause(finishing) 报 CLOSED，onStop 不重复。
        assertEquals(
            listOf(SHOWN to 7L, CLOSED to 7L),
            report(Step.Create(7), Step.Resume, Step.Pause(true), Step.Stop),
        )
        // 被透明窗压到 paused 后再 finish：onStop 补报。
        assertEquals(
            listOf(SHOWN to 7L, CLOSED to 7L),
            report(Step.Create(7), Step.Resume, Step.Pause(false), Step.Stop),
        )
    }

    @Test
    fun reporterDoesNotReportShownAgainAfterLeaving() {
        // 回桌面（onStop 报 CLOSED）再切回查词窗：这次查词已经结束，不再按住播放。
        assertEquals(
            listOf(SHOWN to 7L, CLOSED to 7L),
            report(Step.Create(7), Step.Resume, Step.Pause(false), Step.Stop, Step.Resume),
        )
    }

    @Test
    fun reporterHandsOverToTheNextLyricTapWithoutClosing() {
        // 连点两个词：singleTop 复用走 onPause → onNewIntent → onResume，中间不报关闭。
        assertEquals(
            listOf(SHOWN to 7L, SHOWN to 8L, CLOSED to 8L),
            report(
                Step.Create(7), Step.Resume,
                Step.Pause(false), Step.NewIntent(8), Step.Resume,
                Step.Pause(true), Step.Stop,
            ),
        )
    }

    @Test
    fun reporterClosesWhenAnotherEntryReusesTheWindow() {
        assertEquals(
            listOf(SHOWN to 7L, CLOSED to 7L),
            report(
                Step.Create(7), Step.Resume,
                Step.Pause(false), Step.NewIntent(0), Step.Resume,
                Step.Pause(true), Step.Stop,
            ),
        )
    }

    // ── 浮窗服务侧：回报 → 恒成对的显示 / 关闭 ─────────────────────────────────

    private class Host(var tokenAlive: Boolean = true) : FloatingLyricLookupSession.Effects<String> {
        val log = mutableListOf<String>()
        var watched: String? = null

        override fun watchLookupToken(token: String): Boolean {
            if (!tokenAlive) return false
            watched = token
            return true
        }

        override fun unwatchLookupToken() {
            watched = null
        }

        override fun lookupShown() {
            log += "shown"
        }

        override fun lookupClosed() {
            log += "closed"
        }
    }

    @Test
    fun sessionPairsShownWithClosed() {
        val host = Host()
        val session = FloatingLyricLookupSession(host)
        session.onLookupEvent(SHOWN, 7, "popup")
        // 同一窗 onPause(false) → onResume 再报一次 SHOWN：不重复。
        session.onLookupEvent(SHOWN, 7, "popup")
        session.onLookupEvent(CLOSED, 7, null)
        // 迟到的重复关闭不再报。
        session.onLookupEvent(CLOSED, 7, null)
        assertEquals(listOf("shown", "closed"), host.log)
        assertEquals(null, host.watched)
    }

    @Test
    fun sessionKeepsHoldingAcrossConsecutiveTaps() {
        val host = Host()
        val session = FloatingLyricLookupSession(host)
        session.onLookupEvent(SHOWN, 7, "popup")
        session.onLookupEvent(SHOWN, 8, "popup")
        // 旧会话迟到的关闭回报不能放开新一次查词。
        session.onLookupEvent(CLOSED, 7, null)
        assertEquals(listOf("shown"), host.log)
        session.onLookupEvent(CLOSED, 8, null)
        assertEquals(listOf("shown", "closed"), host.log)
    }

    @Test
    fun sessionDoesNotHoldWithoutALiveToken() {
        val host = Host(tokenAlive = false)
        val session = FloatingLyricLookupSession(host)
        session.onLookupEvent(SHOWN, 7, "popup")
        session.onLookupEvent(SHOWN, 7, null)
        session.onLookupEvent(CLOSED, 7, null)
        assertEquals(emptyList(), host.log)
    }

    @Test
    fun sessionClosesWhenPopupProcessDiesOrOverlayStops() {
        val died = Host()
        FloatingLyricLookupSession(died).apply {
            onLookupEvent(SHOWN, 7, "popup")
            onLookupProcessDied()
            onLookupProcessDied()
        }
        assertEquals(listOf("shown", "closed"), died.log)

        val stopped = Host()
        FloatingLyricLookupSession(stopped).apply {
            onLookupEvent(SHOWN, 7, "popup")
            onOverlayDestroyed()
        }
        assertEquals(listOf("shown", "closed"), stopped.log)

        // 没有查词窗开着时收场什么都不报。
        val idle = Host()
        FloatingLyricLookupSession(idle).onOverlayDestroyed()
        assertEquals(emptyList(), idle.log)
    }

    @Test
    fun sessionIgnoresEventsWithoutASessionId() {
        val host = Host()
        val session = FloatingLyricLookupSession(host)
        session.onLookupEvent(SHOWN, 0, "popup")
        session.onLookupEvent(CLOSED, 0, null)
        assertEquals(emptyList(), host.log)
    }
}
