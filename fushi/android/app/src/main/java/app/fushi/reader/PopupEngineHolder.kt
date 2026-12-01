package app.fushi.reader

import android.content.Context
import android.os.Handler
import android.os.Looper
import app.fushi.reader.constants.FushiEngineChannels
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

/**
 * Builds and caches one warm FlutterEngine running the `popupMain` Dart
 * entrypoint inside the :popup process. External dictionary lookups
 * (PROCESS_TEXT / SEND / TRANSLATE / fushi://lookup) reuse this engine so
 * the nested-capable Flutter popup (PopupDictionaryPage) replaces the old
 * native WebView popup.
 *
 * The `/popup` channel handler is registered BEFORE the Dart entrypoint is
 * executed because Dart's PopupChannel.init polls `getInitialProcessText` as
 * soon as the engine boots; registering after the entrypoint runs would lose
 * the first word.
 */
object PopupEngineHolder {
    const val ENGINE_ID: String = "fushi_popup_engine"
    private const val ENTRYPOINT: String = "popupMain"

    @Volatile
    private var pendingText: String = ""

    @Volatile
    private var pendingSourceTextCollapsed: Boolean = false

    /**
     * Character index of the tapped word inside [pendingText], or -1 when the
     * caller has no per-character hit (e.g. a whole-sentence PROCESS_TEXT from
     * the system text-selection menu). The floating lyric/subtitle strip taps a
     * specific glyph and ships its index here so the Dart popup can segment the
     * tapped word instead of always searching from the sentence head.
     */
    @Volatile
    private var pendingCharIndex: Int = -1

    /**
     * On-screen rectangle (physical px: left, top, right, bottom) of the tapped
     * glyph, or null when the caller supplied no anchor (TODO-872). Only the
     * floating lyric/subtitle strip ships an anchor; system PROCESS_TEXT /
     * fushi://lookup leave it null so the Dart popup keeps its default
     * top-center placement.
     */
    @Volatile
    private var pendingAnchor: IntArray? = null

    /**
     * On-screen rectangle (physical px: left, top, right, bottom) of the whole
     * subtitle window, or null when the caller supplied none (TODO-708 P1). Only
     * the floating lyric/subtitle strip ships it; the Dart popup avoids this
     * superset so the card never covers any glyph in the strip.
     */
    @Volatile
    private var pendingSubtitle: IntArray? = null

    /**
     * 截屏识字（BUG-3487）：被点字所在 text block 的全文与本行在块里的起点。Dart 查词窗
     * 据此截出整句作制卡 `{sentence}`；null = 入口没给（回落为整行）。
     */
    class SourceBlock(val text: String, val offset: Int, val cardImage: CardImage? = null)

    /** 截屏识字制卡带图（反馈 Gz7z6Y6Mbr）：定格帧文件 + 文本块 / 被点行像素框。 */
    class CardImage(val path: String, val block: IntArray, val line: IntArray)

    @Volatile
    private var pendingSourceBlock: SourceBlock? = null

    /**
     * BUG-1757：关闭回调必须记住**是谁注册的**。
     *
     * 本 holder 是 object 单例，而 [PopupDictFlutterActivity] 会被反复创建/销毁。旧实现
     * 是裸的 `onFinish` 字段 + `setOnFinish(null)`，任何实例都能清掉任何实例注册的回调。
     * Android 的生命周期顺序是「新实例 onCreate → 旧实例 onDestroy」，于是「关掉一个查词
     * 窗、紧接着查下一个词」这条最常见的连续查词路径必然踩中：新窗在 onCreate 里注册了
     * 自己的 finish，旧窗随后在 onDestroy 里把它清成 null。此后新窗调 finishPopup 时
     * `onFinish` 是 null、静默什么都不做，而 Dart 侧 `_close()` 已经把 `_isClosing` 锁死
     * ——窗口留在屏幕上、外观毫无变化、X / 点外面 / 横滑 / 系统返回全部静默早退，
     * 用户侧就是「查词弹窗关不掉」，里面的原生 WebView 还活着所以内容仍能滚一点。
     *
     * owner 与 callback 合成**一个**字段而不是两个 `@Volatile`：两个字段无法原子更新，
     * 读到「新 owner + 旧 callback」的撕裂状态同样会关错窗。
     */
    private class FinishHandler(val owner: Any, val callback: () -> Unit)

    @Volatile
    private var finishHandler: FinishHandler? = null

    @Volatile
    private var channel: MethodChannel? = null

    fun setPendingText(
        text: String,
        charIndex: Int = -1,
        anchor: IntArray? = null,
        subtitle: IntArray? = null,
        sourceBlock: SourceBlock? = null,
        sourceTextCollapsed: Boolean = false,
    ) {
        pendingText = text
        pendingCharIndex = charIndex
        pendingAnchor = anchor
        pendingSubtitle = subtitle
        pendingSourceBlock = sourceBlock
        pendingSourceTextCollapsed = sourceTextCollapsed
    }

    /**
     * 注册「关闭当前查词窗」回调。[owner] 是注册方（Activity 实例），[clearOnFinish]
     * 据它判断该不该注销。
     */
    fun setOnFinish(owner: Any, callback: () -> Unit) {
        finishHandler = FinishHandler(owner, callback)
    }

    /**
     * 注销 [owner] 注册的回调——**当前回调不属于它就什么都不做**（BUG-1757：旧 Activity
     * 的 onDestroy 晚于新 Activity 的 onCreate，绝不能清掉新窗刚注册的那个）。
     *
     * 没有「无条件清空」的入口是有意的：那个入口存在多久，这个竞态就存在多久。
     */
    fun clearOnFinish(owner: Any) {
        if (finishHandler?.owner !== owner) return
        finishHandler = null
    }

    /** Returns true when the engine had to be created now (cold start). */
    @Synchronized
    fun ensureEngine(context: Context): Boolean {
        val cache = FlutterEngineCache.getInstance()
        if (cache.get(ENGINE_ID) != null) return false

        // BUG-2790：本引擎缓存复用、关窗只 detach。热槽 WebView 若是老式 Hybrid
        // Composition，raster 线程会并进 platform 线程；detach 时 Rasterizer::Teardown 先
        // reset surface，~GPUSurfaceGLImpeller 不清当前上下文（flutter#174495），下一个
        // Activity 挂回后每帧 EGL_BAD_ACCESS。根因修在 Dart 侧：popupMain 让查词 WebView
        // 走 TLHC（dictionaryPopupWebViewUsesHybridComposition = false），线程不合并，这条
        // 析构路径不出现。引擎与主进程一样用 Impeller（全线 Impeller，不留 Skia 回退），
        // 不再给它关 Impeller。
        val engine = FlutterEngine(
            context.applicationContext,
            null,
            false,
        )
        FloatingDictPluginRegistrant.registerPlugins(engine)
        // 本引擎该有的 app 通道由通道清单生成的 PopupEngine 接口约束（BUG-865 / BUG-3663
        // 那类副引擎漏注册写不出来）。
        val appContext = context.applicationContext
        FushiEngineChannels.bindPopupEngine(
            engine,
            object : SecondaryEngineChannelBindings(appContext), FushiEngineChannels.PopupEngine {
                override fun selectionActionsHandler(
                    engine: FlutterEngine,
                    channel: MethodChannel,
                ): MethodChannel.MethodCallHandler = SelectionActionChannel.handler(appContext)

                override fun popupHandler(
                    engine: FlutterEngine,
                    channel: MethodChannel,
                ): MethodChannel.MethodCallHandler = popupChannelHandler(channel)
            },
        )

        val bundlePath = FlutterInjector.instance().flutterLoader().findAppBundlePath()
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(bundlePath, ENTRYPOINT)
        )
        cache.put(ENGINE_ID, engine)
        return true
    }

    /** `:popup` 引擎上 popup 通道（由生成代码按清单名创建）的 handler。 */
    private fun popupChannelHandler(ch: MethodChannel): MethodChannel.MethodCallHandler {
        channel = ch
        return MethodChannel.MethodCallHandler { call, result ->
            when (call.method) {
                "getInitialProcessText" -> {
                    val map = HashMap<String, Any>()
                    map["text"] = pendingText
                    map["charIndex"] = pendingCharIndex
                    map["sourceTextCollapsed"] = pendingSourceTextCollapsed
                    putAnchor(map, pendingAnchor)
                    putSubtitle(map, pendingSubtitle)
                    putSourceBlock(map, pendingSourceBlock)
                    result.success(map)
                }
                "finishPopup" -> {
                    // BUG-1757：把「有没有人真的接下这次关闭」回给 Dart。没人接时 Dart
                    // 侧必须解开 _isClosing，否则窗口留在屏上而所有关闭入口永久早退。
                    val handler = finishHandler
                    result.success(handler != null)
                    handler?.callback?.invoke()
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Warm-reuse / onNewIntent path: push a new term into the running Dart app.
     *
     * [allowBlank]：悬浮球「查词 / 剪贴板查词」是**有意**打开一个空查词窗（只有搜索栏）。
     * 默认仍丢弃空词（系统 PROCESS_TEXT 偶发空选区不该清掉当前结果）；只有显式要求
     * 空窗的入口（[PopupDictFlutterActivity.EXTRA_OPEN_SEARCH] / EXTRA_READ_CLIPBOARD
     * 且剪贴板为空）才把空词推过去，让热引擎上的 Dart 侧清掉上一次的词和锚点。
     */
    fun pushProcessText(
        text: String,
        charIndex: Int = -1,
        anchor: IntArray? = null,
        subtitle: IntArray? = null,
        sourceBlock: SourceBlock? = null,
        allowBlank: Boolean = false,
        sourceTextCollapsed: Boolean = false,
    ) {
        if (text.isBlank() && !allowBlank) return
        pendingText = text
        pendingCharIndex = charIndex
        pendingAnchor = anchor
        pendingSubtitle = subtitle
        pendingSourceBlock = sourceBlock
        pendingSourceTextCollapsed = sourceTextCollapsed
        val ch = channel ?: return
        val args = HashMap<String, Any>()
        args["text"] = text
        args["charIndex"] = charIndex
        args["sourceTextCollapsed"] = sourceTextCollapsed
        putAnchor(args, anchor)
        putSubtitle(args, subtitle)
        putSourceBlock(args, sourceBlock)
        Handler(Looper.getMainLooper()).post { ch.invokeMethod("onNewProcessText", args) }
    }

    /**
     * Encode the tapped-glyph anchor rectangle (physical px) into the channel
     * payload as a 4-element [left, top, right, bottom] int list, or omit the
     * key entirely when there is no anchor — the Dart side reads a missing
     * "anchor" as null and keeps the default top-center placement (TODO-872).
     */
    private fun putAnchor(map: HashMap<String, Any>, anchor: IntArray?) {
        if (anchor == null || anchor.size != 4) return
        map["anchor"] = listOf(anchor[0], anchor[1], anchor[2], anchor[3])
    }

    /**
     * Encode the whole subtitle-window rectangle (physical px) into the channel
     * payload as a 4-element [left, top, right, bottom] int list, or omit the key
     * entirely when there is none - the Dart side reads a missing "subtitle" as
     * null and avoids only the tapped glyph (TODO-708 P1).
     */
    private fun putSubtitle(map: HashMap<String, Any>, subtitle: IntArray?) {
        if (subtitle == null || subtitle.size != 4) return
        map["subtitle"] = listOf(subtitle[0], subtitle[1], subtitle[2], subtitle[3])
    }

    /**
     * BUG-3487：所属块全文与本行起点写进载荷（键 `sourceBlock` / `sourceBlockOffset`），
     * 没有就整个省略——Dart 侧读不到即回落为整行句子。
     */
    private fun putSourceBlock(map: HashMap<String, Any>, sourceBlock: SourceBlock?) {
        if (sourceBlock == null) return
        map["sourceBlock"] = sourceBlock.text
        map["sourceBlockOffset"] = sourceBlock.offset
        val image = sourceBlock.cardImage ?: return
        map["cardImagePath"] = image.path
        map["cardImageBlock"] = image.block.toList()
        map["cardImageLine"] = image.line.toList()
    }
}
