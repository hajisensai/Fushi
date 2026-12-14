package app.fushi.reader

/**
 * 悬浮字幕「浮窗 ↔ 查词窗」会话协议的纯状态机。
 *
 * 悬浮字幕点词由浮窗服务（主进程的 FloatingLyricService）直接拉起 :popup 进程的
 * PopupDictFlutterActivity，查词窗的显示与关闭都发生在另一个进程里，主进程的 Dart
 * （持有播放器的那一侧）原本一无所知，「查词时暂停」因此对悬浮字幕不起作用。这里把
 * 查词窗的生命周期报回来：
 *
 * - [FloatingLyricLookupReporter]：查词窗侧，把 Activity 生命周期翻译成
 *   [FloatingLyricLookupEvent]。
 * - [FloatingLyricLookupSession]：浮窗服务侧，把回报折成恒成对的「显示 / 关闭」
 *   （[Effects.lookupShown] / [Effects.lookupClosed]），再由服务转给 Dart。
 *
 * 与截屏识字的 ScreenOcrSession 同一做法：刻意不碰任何 android.* 类型，决定全在这里，
 * Android 组件只负责接线（广播、Binder），FloatingLyricLookupSessionTest 在 host JVM
 * 上钉住协议。
 */
enum class FloatingLyricLookupEvent {
    /** 查词窗已在前台。 */
    SHOWN,

    /** 查词窗不在了：被关掉、用户离开（回桌面 / 切 app）、或被别的入口复用。 */
    CLOSED,
}

/** 查词窗侧：生命周期 → 回报。所有方法在主线程调用。 */
class FloatingLyricLookupReporter(private val sink: Sink) {
    /** 实际发出回报（定向广播）。[session] 是这条回报所属的会话号，恒非 0。 */
    fun interface Sink {
        fun report(event: FloatingLyricLookupEvent, session: Long)
    }

    /** 当前挂着的会话号；0 = 本窗不是从悬浮字幕打开的（或会话已结束）。 */
    var session: Long = 0L
        private set

    fun onCreate(intentSession: Long) {
        session = intentSession
    }

    /**
     * 本窗被复用。又点了一个字幕上的词（新会话号非 0）是同一次查词的延续：不报关闭，
     * 随后的 onResume 用新会话号再报一次 SHOWN，播放一直按着、中间不会漏出一声。
     * 被别的入口（系统划词 / 悬浮球）复用：悬浮字幕这次查词到此为止。
     */
    fun onNewIntent(intentSession: Long) {
        if (session != 0L && intentSession == 0L) {
            sink.report(FloatingLyricLookupEvent.CLOSED, session)
        }
        session = intentSession
    }

    fun onResume() {
        if (session != 0L) sink.report(FloatingLyricLookupEvent.SHOWN, session)
    }

    /** 关窗（finish）先走 onPause：在这里报 CLOSED 并清会话，onStop 就不会再报一次。 */
    fun onPause(isFinishing: Boolean) {
        if (!isFinishing || session == 0L) return
        sink.report(FloatingLyricLookupEvent.CLOSED, session)
        session = 0L
    }

    /**
     * 不可见了：被别的透明窗压到 paused 后再 finish（不会重走 onPause），或没关窗就
     * 离开了（回桌面 / 切 app / 锁屏）。两种都算这次查词结束——用户已经不在看查词窗，
     * 播放不能一直按着。
     */
    fun onStop() {
        if (session == 0L) return
        sink.report(FloatingLyricLookupEvent.CLOSED, session)
        session = 0L
    }
}

/**
 * 浮窗服务侧：回报 → 恒成对的「显示 / 关闭」。所有方法在主线程调用。
 *
 * [T] 是查词窗的存活令牌类型（生产里是 IBinder；单测用任意对象），状态机只转交不解读。
 */
class FloatingLyricLookupSession<T : Any>(private val effects: Effects<T>) {
    interface Effects<T : Any> {
        /** 盯住查词窗进程（linkToDeath）；令牌已死返回 false。 */
        fun watchLookupToken(token: T): Boolean

        fun unwatchLookupToken()

        /** 查词窗显示出来了（对一次「显示—关闭」只调一次）。 */
        fun lookupShown()

        /** 查词窗不在了（只在 [lookupShown] 之后调，恒成对）。 */
        fun lookupClosed()
    }

    /** 此刻显示着的查词会话号；0 = 没有查词窗开着。 */
    var shownSession: Long = 0L
        private set

    fun onLookupEvent(event: FloatingLyricLookupEvent, session: Long, token: T?) {
        if (session == 0L) return
        when (event) {
            FloatingLyricLookupEvent.SHOWN -> {
                // 先盯住令牌再报显示：收不到进程死亡通知就宁可不按住播放，也不按住了
                // 放不开。
                if (token == null || !effects.watchLookupToken(token)) return
                val wasShown: Boolean = shownSession != 0L
                shownSession = session
                if (!wasShown) effects.lookupShown()
            }
            // 只认当前显示着的那个会话：旧查词窗实例迟到的关闭回报不能把新一次查词放开。
            FloatingLyricLookupEvent.CLOSED -> if (session == shownSession) end()
        }
    }

    /** 查词窗所在进程死了：不会再有关闭回报，这里收场。 */
    fun onLookupProcessDied() = end()

    /** 浮窗服务停了（用户收起悬浮字幕）：之后的回报没人接，这里收场。 */
    fun onOverlayDestroyed() = end()

    private fun end() {
        if (shownSession == 0L) return
        shownSession = 0L
        effects.unwatchLookupToken()
        effects.lookupClosed()
    }
}
