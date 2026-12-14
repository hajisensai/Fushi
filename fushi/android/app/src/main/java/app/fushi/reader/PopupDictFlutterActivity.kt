package app.fushi.reader

import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Binder
import android.os.Build
import android.os.Bundle
import android.webkit.WebView
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode

/**
 * Transparent FlutterActivity (in the :popup process) that hosts the warm
 * popup engine and renders the nested-capable Flutter PopupDictionaryPage for
 * external dictionary lookups: the PROCESS_TEXT / SEND / TRANSLATE /
 * fushi://lookup entry points.
 */
class PopupDictFlutterActivity : FlutterActivity() {
    companion object {
        /**
         * Intent extra carrying the tapped glyph index from the floating
         * lyric/subtitle strip. Shared with FloatingLyricService so the two
         * sides cannot drift apart on a magic string.
         */
        const val EXTRA_CHAR_INDEX: String = "charIndex"

        /** Initial source visibility for this request only; never changes mining context. */
        const val EXTRA_SOURCE_TEXT_COLLAPSED: String = "sourceTextCollapsed"

        /**
         * Intent extras carrying the tapped glyph's on-screen rectangle (physical
         * px) from the floating lyric/subtitle strip (TODO-872). Defined here, the
         * single owner of the popup intent contract, so FloatingLyricService and
         * this activity cannot drift on a magic string. Their absence means "no
         * anchor" → the Dart popup keeps its default top-center placement, which
         * is exactly what every non-floating entry (system PROCESS_TEXT /
         * fushi://lookup) wants.
         */
        const val EXTRA_ANCHOR_LEFT: String = "anchorLeft"
        const val EXTRA_ANCHOR_TOP: String = "anchorTop"
        const val EXTRA_ANCHOR_RIGHT: String = "anchorRight"
        const val EXTRA_ANCHOR_BOTTOM: String = "anchorBottom"

        /**
         * Intent extras carrying the whole subtitle-window rectangle (physical px)
         * from the floating lyric/subtitle strip (TODO-708 P1). The Dart popup
         * avoids this superset so the lookup card never covers any glyph in the
         * strip - not just the tapped one. Absent -> Dart avoids only the glyph
         * anchor above, preserving the TODO-872 single-glyph behaviour.
         */
        const val EXTRA_SUBTITLE_LEFT: String = "subtitleLeft"
        const val EXTRA_SUBTITLE_TOP: String = "subtitleTop"
        const val EXTRA_SUBTITLE_RIGHT: String = "subtitleRight"
        const val EXTRA_SUBTITLE_BOTTOM: String = "subtitleBottom"

        /**
         * 截屏识字（BUG-3487）：被点字所在 ML Kit text block 的全文（块内各行按 `\n`
         * 拼接）与 EXTRA_PROCESS_TEXT 那一行在块里的起始 UTF-16 偏移。Dart 查词窗据此截出
         * 含被点字的整句作制卡 `{sentence}`；竖排 / 折行长句不再只剩被点的那一行。
         * 缺省（旧入口 / 悬浮字幕 / 系统划词）时句子回落为整行，行为同 BUG-2900。
         */
        const val EXTRA_SOURCE_BLOCK: String = "sourceBlock"
        const val EXTRA_SOURCE_BLOCK_OFFSET: String = "sourceBlockOffset"

        /**
         * 截屏识字制卡带图（反馈 Gz7z6Y6Mbr）：定格帧在 app 缓存里的文件路径（大图不走
         * Intent，`:popup` 进程按路径读），以及所点文本块 / 被点行在那张图里的像素框
         * （各 4 个 int：left, top, right, bottom）。「截屏识字制卡带图」关着时不带。
         */
        const val EXTRA_CARD_IMAGE_PATH: String = "cardImagePath"
        const val EXTRA_CARD_IMAGE_BLOCK: String = "cardImageBlock"
        const val EXTRA_CARD_IMAGE_LINE: String = "cardImageLine"

        /**
         * 悬浮球「剪贴板查词」：activity 拿到窗口焦点后**自己**读剪贴板再查。
         * Android 10+ 只有前台且有输入焦点的 app 能读剪贴板，后台的悬浮球服务读不到，
         * 所以不能由服务读好再塞进 EXTRA_PROCESS_TEXT。剪贴板为空时留一个只有搜索栏
         * 的空查词窗。
         */
        const val EXTRA_READ_CLIPBOARD: String = "readClipboard"

        /**
         * 悬浮球「查词」：有意打开空查词窗（只有搜索栏）。冷引擎靠空的 pendingText
         * 天然成立；热引擎要把空词显式推给 Dart（见 [PopupEngineHolder.pushProcessText]
         * 的 allowBlank），否则窗里还是上一次的词。
         */
        const val EXTRA_OPEN_SEARCH: String = "openSearch"

        /**
         * 截屏识字的查词会话号（BUG-2901，Long，非 0 才算）。带它的查词窗在显示 / 被关掉 /
         * 用户离开时把会话号经定向广播回报给 [ScreenOcrService]，让选取层先隐藏、关窗后
         * 恢复，同一张截图可以接着点字查词。
         */
        const val EXTRA_SCREEN_OCR_SESSION: String = "screenOcrSession"

        /**
         * 悬浮字幕点词的会话号（非 0）。带了它，本窗把「显示出来了 / 不在了」报回主进程的
         * [FloatingLyricService]，由它转给 Dart 按「查词时暂停」按住 / 放开播放。别的入口
         * 不带，什么都不报。
         */
        const val EXTRA_FLOATING_LYRIC_SESSION: String = "floatingLyricSession"

        @Volatile
        private var webViewDataDirConfigured = false

        /**
         * The popup Flutter engine renders dictionary entries in a
         * flutter_inappwebview WebView inside the :popup process. Android forbids
         * two processes sharing one WebView data directory (crbug.com/558377), so
         * the :popup process must use a distinct suffix before any WebView is
         * created. Must run before the engine renders, hence the first line of
         * onCreate.
         */
        private fun configureWebViewDataDir() {
            if (webViewDataDirConfigured) return
            webViewDataDirConfigured = true
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                try {
                    WebView.setDataDirectorySuffix("popup")
                } catch (e: IllegalStateException) {
                    // WebView was already initialised in this process, so the
                    // suffix can no longer be set; the process keeps its first one.
                }
            }
        }
    }

    private var engineWasCold: Boolean = false

    /** 本次 intent 是否还欠一次「读剪贴板」（拿到焦点后消费，每个 intent 只读一次）。 */
    private var clipboardReadPending: Boolean = false

    /**
     * 截屏识字会话的回报取舍（SHOWN / CLOSED / LEFT 何时报、报给哪个会话）全在纯状态机
     * [ScreenOcrLookupReporter] 里（JVM 单测钉住），本窗只把生命周期喂给它、把回报发出去。
     */
    private val screenOcrReporter: ScreenOcrLookupReporter =
        ScreenOcrLookupReporter { event, session -> reportScreenOcr(event, session) }

    /** 交给 [ScreenOcrService] 的存活令牌：本进程一死，对方经 linkToDeath 收尾。 */
    private val screenOcrToken: Binder = Binder()

    /**
     * 悬浮字幕查词会话的回报取舍同样在纯状态机里（[FloatingLyricLookupReporter]，JVM 单测
     * 钉住）。存活令牌与截屏识字共用 [screenOcrToken]：它代表的是「本进程还活着」。
     */
    private val floatingLyricReporter: FloatingLyricLookupReporter =
        FloatingLyricLookupReporter { event, session -> reportFloatingLyric(event, session) }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Give the :popup WebView its own data directory before anything in this
        // process touches WebView (the engine renders entries via inappwebview).
        configureWebViewDataDir()
        // Set the term BEFORE ensureEngine: a cold start executes the Dart
        // entrypoint inside ensureEngine and Dart immediately polls
        // getInitialProcessText.
        val text: String = extractProcessText(intent).orEmpty()
        val charIndex: Int = extractCharIndex(intent)
        val anchor: IntArray? = extractAnchorRect(intent)
        val subtitle: IntArray? = extractSubtitleRect(intent)
        val sourceBlock: PopupEngineHolder.SourceBlock? = extractSourceBlock(intent)
        PopupEngineHolder.setPendingText(
            text, charIndex, anchor, subtitle, sourceBlock,
            sourceTextCollapsed = intent?.getBooleanExtra(EXTRA_SOURCE_TEXT_COLLAPSED, false) == true,
        )
        engineWasCold = PopupEngineHolder.ensureEngine(this)
        PopupEngineHolder.setOnFinish(this) { runOnUiThread { finish() } }
        super.onCreate(savedInstanceState)
        // 查词弹窗是独立 :popup 进程、独立 window，绝不继承 MainActivity 的高刷偏好；
        // 不主动请求就被系统按默认策略压到 60Hz，滚动列表明显卡顿。安全 no-op 退化。
        HighRefreshRate.applyToActivity(this)
        clipboardReadPending = intent?.getBooleanExtra(EXTRA_READ_CLIPBOARD, false) == true
        screenOcrReporter.onCreate(extractScreenOcrSession(intent))
        floatingLyricReporter.onCreate(extractFloatingLyricSession(intent))
        if (!engineWasCold) {
            // Warm reuse: Dart is already mounted and won't re-poll
            // getInitialProcessText, so push the new term explicitly.
            PopupEngineHolder.pushProcessText(
                text, charIndex, anchor, subtitle, sourceBlock,
                sourceTextCollapsed = intent?.getBooleanExtra(EXTRA_SOURCE_TEXT_COLLAPSED, false) == true,
            )
            // 悬浮球空查词窗：热引擎上把空词也推过去，清掉上一次的词。剪贴板查词等拿到
            // 焦点读完剪贴板再决定推什么，避免先清空再填词闪一下。
            if (text.isBlank() && !clipboardReadPending && wantsEmptySearch(intent)) {
                PopupEngineHolder.pushProcessText(
                    "", allowBlank = true,
                    sourceTextCollapsed = intent?.getBooleanExtra(EXTRA_SOURCE_TEXT_COLLAPSED, false) == true,
                )
            }
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) consumeClipboardRequest()
    }

    override fun getCachedEngineId(): String = PopupEngineHolder.ENGINE_ID

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun getBackgroundMode(): BackgroundMode = BackgroundMode.transparent

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        // 别的入口（悬浮字幕点字 / 系统划词）复用了本窗：原来那张截图的会话到此为止。
        screenOcrReporter.onNewIntent(extractScreenOcrSession(intent))
        floatingLyricReporter.onNewIntent(extractFloatingLyricSession(intent))
        val text: String = extractProcessText(intent).orEmpty()
        PopupEngineHolder.pushProcessText(
            text,
            extractCharIndex(intent),
            extractAnchorRect(intent),
            extractSubtitleRect(intent),
            extractSourceBlock(intent),
            sourceTextCollapsed = intent.getBooleanExtra(EXTRA_SOURCE_TEXT_COLLAPSED, false),
        )
        clipboardReadPending = intent.getBooleanExtra(EXTRA_READ_CLIPBOARD, false)
        if (text.isBlank() && !clipboardReadPending && wantsEmptySearch(intent)) {
            PopupEngineHolder.pushProcessText(
                "", allowBlank = true,
                sourceTextCollapsed = intent.getBooleanExtra(EXTRA_SOURCE_TEXT_COLLAPSED, false),
            )
        }
        // singleTop 复用时窗口可能一直有焦点，onWindowFocusChanged 不会再来。
        if (hasWindowFocus()) consumeClipboardRequest()
    }

    private fun wantsEmptySearch(intent: Intent?): Boolean =
        intent?.getBooleanExtra(EXTRA_OPEN_SEARCH, false) == true ||
            intent?.getBooleanExtra(EXTRA_READ_CLIPBOARD, false) == true

    /**
     * 读剪贴板并推给 Dart。冷引擎同样走 pushProcessText：它先更新 pendingText（Dart
     * 还没轮询 getInitialProcessText 时直接拿到），再发 onNewProcessText（Dart 侧
     * PopupChannel.init 先挂 handler 再轮询；更早到达的消息由 Flutter ChannelBuffers
     * 暂存到 handler 挂上为止）。两条都到时只是同一个词查两次，结果一致。
     */
    private fun consumeClipboardRequest() {
        if (!clipboardReadPending) return
        clipboardReadPending = false
        val clip: String = readClipboardText().trim()
        if (clip.isNotEmpty()) {
            PopupEngineHolder.pushProcessText(
                clip,
                sourceTextCollapsed = intent?.getBooleanExtra(EXTRA_SOURCE_TEXT_COLLAPSED, false) == true,
            )
        } else {
            PopupEngineHolder.pushProcessText(
                "", allowBlank = true,
                sourceTextCollapsed = intent?.getBooleanExtra(EXTRA_SOURCE_TEXT_COLLAPSED, false) == true,
            )
        }
    }

    private fun readClipboardText(): String {
        return try {
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                ?: return ""
            val clip = cm.primaryClip ?: return ""
            if (clip.itemCount <= 0) return ""
            clip.getItemAt(0).coerceToText(this)?.toString().orEmpty()
        } catch (e: SecurityException) {
            // 没拿到焦点 / ROM 额外限制：当作空剪贴板，留空查词窗让用户手输。
            ""
        }
    }

    override fun onResume() {
        super.onResume()
        // 查词窗已在前台：选取层这时才隐藏（拉起失败时它留着，用户还能再点）。
        screenOcrReporter.onResume()
        floatingLyricReporter.onResume()
    }

    override fun onPause() {
        super.onPause()
        // 用户关掉了查词窗（关闭键 / 点卡外 / 横滑 / 返回都走 finish）：恢复选取层。
        screenOcrReporter.onPause(isFinishing)
        floatingLyricReporter.onPause(isFinishing)
    }

    override fun onStop() {
        super.onStop()
        // 已被别的透明窗压到 paused 再关掉时，finish 不会再走一次 onPause：在这里补报 CLOSED。
        // 没关窗却不可见了（回桌面 / 切 app / 锁屏）：截图已过时，整条流程收尾。
        screenOcrReporter.onStop(isFinishing)
        floatingLyricReporter.onStop()
    }

    private fun extractScreenOcrSession(intent: Intent?): Long =
        intent?.getLongExtra(EXTRA_SCREEN_OCR_SESSION, 0L) ?: 0L

    /** 回报给主进程的 [ScreenOcrService]；定向本包，对方接收端不导出。 */
    private fun reportScreenOcr(event: ScreenOcrLookupEvent, session: Long) {
        val action: String = when (event) {
            ScreenOcrLookupEvent.SHOWN -> ScreenOcrService.ACTION_LOOKUP_SHOWN
            ScreenOcrLookupEvent.CLOSED -> ScreenOcrService.ACTION_LOOKUP_CLOSED
            ScreenOcrLookupEvent.LEFT -> ScreenOcrService.ACTION_LOOKUP_LEFT
        }
        sendBroadcast(
            Intent(action)
                .setPackage(packageName)
                .putExtra(ScreenOcrService.EXTRA_SESSION, session)
                .putExtras(
                    Bundle().apply {
                        putBinder(ScreenOcrService.EXTRA_LOOKUP_TOKEN, screenOcrToken)
                    },
                ),
        )
    }

    private fun extractFloatingLyricSession(intent: Intent?): Long =
        intent?.getLongExtra(EXTRA_FLOATING_LYRIC_SESSION, 0L) ?: 0L

    /** 回报给主进程的 [FloatingLyricService]；定向本包，对方接收端不导出。 */
    private fun reportFloatingLyric(event: FloatingLyricLookupEvent, session: Long) {
        val action: String = when (event) {
            FloatingLyricLookupEvent.SHOWN -> FloatingLyricService.ACTION_LOOKUP_SHOWN
            FloatingLyricLookupEvent.CLOSED -> FloatingLyricService.ACTION_LOOKUP_CLOSED
        }
        sendBroadcast(
            Intent(action)
                .setPackage(packageName)
                .putExtra(FloatingLyricService.EXTRA_LOOKUP_SESSION, session)
                .putExtras(
                    Bundle().apply {
                        putBinder(FloatingLyricService.EXTRA_LOOKUP_TOKEN, screenOcrToken)
                    },
                ),
        )
    }

    override fun onDestroy() {
        // BUG-1757：只注销**自己**注册的那个回调。旧实例的 onDestroy 晚于新实例的
        // onCreate，无条件清空会把新查词窗刚注册的 finish 清掉，之后那个窗就再也
        // 关不掉了（连续查词必踩）。
        PopupEngineHolder.clearOnFinish(this)
        super.onDestroy()
    }

    private fun extractProcessText(intent: Intent?): String? {
        if (intent == null) return null
        intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()?.let { return it }
        intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.let { return it }
        intent.data?.let { uri ->
            // BUG-1666: the manifest registers scheme "fushi" for this VIEW
            // intent-filter; "hibiki" is the pre-rename residue kept for any
            // legacy link still in the wild. Matching only "hibiki" meant a
            // fushi://lookup?word=… deep link opened an EMPTY popup.
            if ((uri.scheme == "fushi" || uri.scheme == "hibiki") && uri.host == "lookup") {
                uri.getQueryParameter("word")?.trim()?.takeIf { it.isNotEmpty() }
                    ?.let { return it }
            }
        }
        return null
    }

    /**
     * Index of the tapped glyph inside the process text, supplied by the
     * floating lyric/subtitle strip (FloatingLyricService.handleTap). Whole-
     * sentence system lookups (PROCESS_TEXT / SEND / TRANSLATE) carry no index,
     * so the default -1 makes the Dart popup search the full text — preserving
     * the existing system-menu behaviour.
     */
    private fun extractCharIndex(intent: Intent?): Int {
        return intent?.getIntExtra(EXTRA_CHAR_INDEX, -1) ?: -1
    }

    /**
     * 截屏识字带来的所属块全文与本行在块里的起点（BUG-3487），没有就是 null。偏移越界
     * 的载荷一律当作没有，Dart 侧回落为整行句子。
     */
    private fun extractSourceBlock(intent: Intent?): PopupEngineHolder.SourceBlock? {
        if (intent == null) return null
        val block: String = intent.getStringExtra(EXTRA_SOURCE_BLOCK) ?: return null
        val offset: Int = intent.getIntExtra(EXTRA_SOURCE_BLOCK_OFFSET, -1)
        if (offset < 0 || offset > block.length) return null
        val imagePath: String? = intent.getStringExtra(EXTRA_CARD_IMAGE_PATH)
        val imageBlock: IntArray? = intent.getIntArrayExtra(EXTRA_CARD_IMAGE_BLOCK)
        val imageLine: IntArray? = intent.getIntArrayExtra(EXTRA_CARD_IMAGE_LINE)
        val cardImage: PopupEngineHolder.CardImage? =
            if (imagePath.isNullOrEmpty() || imageBlock?.size != 4 || imageLine?.size != 4) {
                null
            } else {
                PopupEngineHolder.CardImage(imagePath, imageBlock, imageLine)
            }
        return PopupEngineHolder.SourceBlock(block, offset, cardImage)
    }

    /**
     * Tapped-glyph anchor rectangle (physical px: left, top, right, bottom) from
     * the floating lyric/subtitle strip (TODO-872), or {@code null} when the
     * intent carries no anchor (system PROCESS_TEXT / fushi://lookup) — letting
     * the Dart popup keep its default top-center placement. All four extras must
     * be present; a partial set is treated as no anchor.
     */
    private fun extractAnchorRect(intent: Intent?): IntArray? {
        if (intent == null) return null
        if (!intent.hasExtra(EXTRA_ANCHOR_LEFT) ||
            !intent.hasExtra(EXTRA_ANCHOR_TOP) ||
            !intent.hasExtra(EXTRA_ANCHOR_RIGHT) ||
            !intent.hasExtra(EXTRA_ANCHOR_BOTTOM)
        ) {
            return null
        }
        return intArrayOf(
            intent.getIntExtra(EXTRA_ANCHOR_LEFT, 0),
            intent.getIntExtra(EXTRA_ANCHOR_TOP, 0),
            intent.getIntExtra(EXTRA_ANCHOR_RIGHT, 0),
            intent.getIntExtra(EXTRA_ANCHOR_BOTTOM, 0),
        )
    }

    /**
     * Whole subtitle-window rectangle (physical px: left, top, right, bottom) from
     * the floating lyric/subtitle strip (TODO-708 P1), or {@code null} when the
     * intent carries no subtitle rect (system PROCESS_TEXT / fushi://lookup, or an
     * overlay not yet laid out). The Dart popup avoids this superset so the card
     * never covers any glyph in the strip. All four extras must be present; a
     * partial set is treated as absent.
     */
    private fun extractSubtitleRect(intent: Intent?): IntArray? {
        if (intent == null) return null
        if (!intent.hasExtra(EXTRA_SUBTITLE_LEFT) ||
            !intent.hasExtra(EXTRA_SUBTITLE_TOP) ||
            !intent.hasExtra(EXTRA_SUBTITLE_RIGHT) ||
            !intent.hasExtra(EXTRA_SUBTITLE_BOTTOM)
        ) {
            return null
        }
        return intArrayOf(
            intent.getIntExtra(EXTRA_SUBTITLE_LEFT, 0),
            intent.getIntExtra(EXTRA_SUBTITLE_TOP, 0),
            intent.getIntExtra(EXTRA_SUBTITLE_RIGHT, 0),
            intent.getIntExtra(EXTRA_SUBTITLE_BOTTOM, 0),
        )
    }
}
