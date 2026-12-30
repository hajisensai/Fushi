import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/epub/epub_book.dart';

import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/lyrics_cue_text.dart';
import 'package:fushi/src/media/audiobook/lyrics_cue_window_slide.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_illustrations.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_player_contract.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_theme_host.dart';
import 'package:fushi/src/media/audiobook/visualizer/audiobook_lyric_timeline.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_font.dart';
import 'package:fushi/src/reader/reader_js_event.dart';
import 'package:fushi/src/reader/reader_js_router.dart';
import 'package:fushi/src/webview/webview_death_guard.dart';
import 'package:fushi/src/webview/webview_menu_dismiss_bridge.dart';

/// 歌词模式进入时选出的初始 cue 窗口（整书 cue 优先、播放句居中，至多
/// [kLyricsModeMaxInitialCues] 句；没有整书 cue 的书用当前章 cue）。
class LyricsCueWindow {
  const LyricsCueWindow({
    required this.cues,
    required this.currentIndex,
    required this.indexOffset,
    required this.usesAllBookCues,
  });

  final List<AudioCue> cues;
  final int currentIndex;
  final int indexOffset;
  final bool usesAllBookCues;

  static LyricsCueWindow select({
    required List<AudioCue> allBookCues,
    required List<AudioCue> chapterCues,
    required int allBookIndex,
    required int chapterIndex,
    int maxCues = kLyricsModeMaxInitialCues,
  }) {
    if (allBookCues.isEmpty) {
      final int safeChapterIndex = _clampIndex(
        chapterIndex,
        chapterCues.length,
      );
      return LyricsCueWindow(
        cues: chapterCues,
        currentIndex: safeChapterIndex,
        indexOffset: 0,
        usesAllBookCues: false,
      );
    }

    final int safeAllBookIndex = _clampIndex(allBookIndex, allBookCues.length);
    if (allBookCues.length <= maxCues) {
      return LyricsCueWindow(
        cues: allBookCues,
        currentIndex: safeAllBookIndex,
        indexOffset: 0,
        usesAllBookCues: true,
      );
    }

    final int half = maxCues ~/ 2;
    int start = safeAllBookIndex - half;
    if (start < 0) start = 0;
    int end = start + maxCues;
    if (end > allBookCues.length) {
      end = allBookCues.length;
      start = end - maxCues;
      if (start < 0) start = 0;
    }

    return LyricsCueWindow(
      cues: allBookCues.sublist(start, end),
      currentIndex: safeAllBookIndex - start,
      indexOffset: start,
      usesAllBookCues: true,
    );
  }

  static int _clampIndex(int index, int length) {
    if (length <= 0) return 0;
    if (index < 0) return 0;
    if (index >= length) return length - 1;
    return index;
  }
}

/// 播到某一章（spine 下标）时说话人的头像：时间轴 agents 下标 → 图。
typedef AudiobookAvatarsOf = Map<int, ImageProvider> Function(int section);

/// 小说阅读器「歌词模式」子域（G6 从阅读器 State 拆出）。
///
/// 歌词模式是独立模式（2026-11-10）：有自己的 WebView、自己的阅读位置与统计（单元 =
/// 当前句）。正文 WebView 停在进歌词那一刻，退出时一次性对齐到当前句。本对象持有歌词
/// 模式的全部页面侧状态，页面（`lyrics.part.dart`）只做编排（装文档、推 cue、喂账本）：
///
/// - **模式**（[mode]）：[enter] / [leave] 是唯一写点；切换在途（[transitioning]）、
///   BUG-785 的跨会话待恢复意图（[pendingRestore] / [takePendingRestore]）、首次进入
///   提示的一次性待弹旗（[armHintOnReady] / [takeHintOnReady]）。
/// - **歌词 WebView**：BUG-3913 起整页存活期间复用同一个实例——[attachWebView] 记下
///   实例并挂菜单关闭桥与 JS router；退出时按 [webViewKey] 停到屏外（[parkedSize]）。
///   [controller] 只在歌词模式里非 null：所有往歌词文档推 cue / 主题 / caret 的路径都
///   经它，停放期间自然全部短路。renderer 死亡由 [deathGuard] 换代重建。
/// - **文档代次**：[beginDocumentLoad] 铸新装载代次与文档 id（旧文档事件一律丢弃）；
///   `loadData` 在途代次（[isCurrentDocumentUrl] 放行导航）、幂等 finalize 的在途代次
///   （[beginFinalizing] / [endFinalizing]）、就绪（[pageReady]）。
/// - **cue 窗口**：初始窗口（[adoptWindow]）、滑动窗口原地补装（[adoptSlice]）、JS 手动
///   浏览态（[jsBrowsing]）。
/// - **阅读位置**：当前句去重落定（[settle]）与章内位置（[readingPoint]）。
/// - **插图**：探测代次（[beginIllustrationProbe]）、插图状态机（[illustrations]）、
///   「弹出停留」（[beginIllustrationStay] / [endIllustrationStay]）。
/// - 覆盖层给的歌词 HTML 主题（[htmlTheme]）、路由外层的主题宿主（[themeHost]）、按 cue
///   反查 EPUB 原文的解析器（[cueTextResolverFor]）。
final class ReaderLyricsController {
  ReaderLyricsController({
    required ReaderJsEventSink onJsEvent,
    required VoidCallback onWebViewRetired,
    required VoidCallback afterWebViewRebuild,
  }) : _onWebViewRetired = onWebViewRetired,
       jsRouter = ReaderJsRouter(ReaderJsSurface.lyrics, onEvent: onJsEvent) {
    deathGuard = WebViewDeathGuard(
      surface: 'reader_fushi_lyrics',
      flushBeforeRebuild: () async {
        retireDocument();
        _webViewController = null;
        _onWebViewRetired();
      },
      afterRebuild: afterWebViewRebuild,
    );
  }

  final VoidCallback _onWebViewRetired;

  // ── 模式 ──────────────────────────────────────────────────────────

  bool _mode = false;
  bool _transitioning = false;
  bool _pendingHintOnReady = false;

  /// 是否在歌词模式。
  bool get mode => _mode;

  /// 进入歌词模式：歌词 WebView 从此挂在覆盖层（第一次进入后恒真，见
  /// [webViewRetained]），文档就绪前透明，当前句去重从头算。
  void enter() {
    _webViewRetained = true;
    _pageReady = false;
    _settledCue = null;
    _mode = true;
  }

  /// 离开歌词模式（歌词 WebView 停到屏外，[controller] 随之为 null）。
  void leave() {
    _mode = false;
    hideVisualizer();
  }

  /// 切换在途（偏好落库 / 配置切换的 await 期间），重入的切换直接丢弃。
  bool get transitioning => _transitioning;
  void beginTransition() => _transitioning = true;
  void endTransition() => _transitioning = false;

  /// BUG-785：「上次退出时在歌词模式」的待恢复意图。fresh open 仍先以正文加载，等
  /// EPUB 内容就绪 + 有声书已挂载后再切歌词。一次性，经 [takePendingRestore] 消费。
  bool pendingRestore = false;

  /// 消费待恢复意图：返回此前是否有意图，并清掉它。
  bool takePendingRestore() {
    final bool pending = pendingRestore;
    pendingRestore = false;
    return pending;
  }

  /// 首次进入歌词模式的提示对话框：进入时挂旗，歌词文档真正就绪时消费一次。
  void armHintOnReady() => _pendingHintOnReady = true;

  /// 消费首次提示旗：返回此前是否挂着，并清掉它。
  bool takeHintOnReady() {
    final bool pending = _pendingHintOnReady;
    _pendingHintOnReady = false;
    return pending;
  }

  /// 页面外的歌词主题宿主（路由 builder 包的那层）。歌词模式下查词弹窗跟随它的封面
  /// 取色 scheme；监听由页面挂摘。
  LyricsThemeHostState? themeHost;

  // ── 歌词 WebView ─────────────────────────────────────────────────

  InAppWebViewController? _webViewController;
  bool _webViewRetained = false;
  Size? _parkedSize;

  /// 歌词 WebView 上方菜单（歌词顶栏「⋯」）点 WebView 即关。
  final WebViewMenuDismissBridge menuDismiss = WebViewMenuDismissBridge();

  /// 歌词 WebView 的 JS 事件落地点（铸文档 id、剥信封、丢过期文档的事件）。
  final ReaderJsRouter jsRouter;

  /// 歌词 WebView 的 renderer 死亡处置：歌词文档无状态，换 epoch key 后新 WebView 的
  /// `onWebViewCreated` 重新装载；flush 只作废报废的 controller 与就绪标志。
  late final WebViewDeathGuard deathGuard;

  /// 歌词 WebView 的 RenderBox 钥匙，也是它在「覆盖层 ↔ 屏外停放」之间搬家的身份
  /// （BUG-3913）。
  final GlobalKey webViewKey = GlobalKey(debugLabel: 'reader_lyrics_webview');

  /// 记下（新建 / 换代后的）歌词 WebView 实例，并挂菜单关闭桥与 JS router。
  void attachWebView(InAppWebViewController controller) {
    _webViewController = controller;
    menuDismiss.attach(controller);
    jsRouter.attach(controller);
  }

  /// 歌词 WebView 实例已创建（不论是否在歌词模式）。
  bool get hasWebView => _webViewController != null;

  /// 歌词 WebView 实例的平台视图 id（停放中也有）。
  Object? get webViewId => _webViewController?.getViewId();

  /// 当前可交互的歌词文档控制器：只在歌词模式里非 null。
  InAppWebViewController? get controller => _mode ? _webViewController : null;

  /// 歌词 WebView 已经挂上过（第一次进入歌词模式之后恒真）：此后不在歌词模式时它停在
  /// 屏外，不卸载。
  bool get webViewRetained => _webViewRetained;

  /// 离开覆盖层那一刻歌词 WebView 的尺寸：停放时按它摆。
  Size? get parkedSize => _parkedSize;

  /// 量下离开覆盖层前的尺寸（停到屏外时按同一尺寸摆，不触发 Windows 侧重新下发尺寸）。
  void park(Size size) => _parkedSize = size;

  // ── 文档代次 ─────────────────────────────────────────────────────

  bool _pageReady = false;
  int _loadGeneration = 0;
  int? _finalizingGeneration;
  int? _documentLoadGeneration;

  /// 歌词文档已就绪（就绪前歌词层透明）。
  bool get pageReady => _pageReady;
  void markPageReady() => _pageReady = true;

  /// 当前装载代次（换文档 / 退出 / renderer 死亡都会推进）。
  int get loadGeneration => _loadGeneration;

  /// [generation] 是否仍是当前装载代次。
  bool isCurrentLoad(int generation) => generation == _loadGeneration;

  /// 开始装载一份新歌词文档：推进装载代次、铸新文档 id（上一份文档的事件从此丢弃），
  /// 就绪复位，JS 从跟随态起步。
  ({int loadGeneration, int documentId}) beginDocumentLoad() {
    final int loadGeneration = ++_loadGeneration;
    final int documentId = jsRouter.beginDocument();
    _pageReady = false;
    jsBrowsing = false;
    return (loadGeneration: loadGeneration, documentId: documentId);
  }

  /// 当前文档作废（退出歌词 / renderer 死亡）：推进装载代次、退役文档 id，在途的
  /// `loadData` / finalize 一并作废，就绪复位。
  void retireDocument() {
    ++_loadGeneration;
    jsRouter.retireDocument();
    _finalizingGeneration = null;
    _documentLoadGeneration = null;
    _pageReady = false;
  }

  /// `loadData` 即将以 [generation] 发出：此后该代次的文档 URL 才放行导航。
  void beginDocumentRequest(int generation) =>
      _documentLoadGeneration = generation;

  /// [generation] 的 `loadData` 已结束（装好 / 抛错 / 主框架加载失败）。
  void endDocumentRequest(int generation) {
    if (_documentLoadGeneration == generation) _documentLoadGeneration = null;
  }

  /// 主框架加载失败：失败的正是当前在途的那份文档时，结束它的在途登记。
  void noteDocumentLoadFailed(String raw) {
    final int? failed = documentGenerationFromUrl(raw);
    if (failed != null &&
        failed == _documentLoadGeneration &&
        failed == _loadGeneration) {
      _documentLoadGeneration = null;
    }
  }

  /// 幂等 finalize 开始：同一代次已在 finalize 时返回 false（调用方放弃）。
  bool beginFinalizing(int generation) {
    if (_finalizingGeneration == generation) return false;
    _finalizingGeneration = generation;
    return true;
  }

  void endFinalizing(int generation) {
    if (_finalizingGeneration == generation) _finalizingGeneration = null;
  }

  /// 歌词文档 URL（`https://fushi.local/lyrics?generation=N`）里的装载代次。
  static int? documentGenerationFromUrl(String? raw) {
    final Uri? uri = raw == null ? null : Uri.tryParse(raw);
    if (uri == null ||
        !uri.isScheme('https') ||
        uri.host != 'fushi.local' ||
        uri.path != '/lyrics') {
      return null;
    }
    return int.tryParse(uri.queryParameters['generation'] ?? '');
  }

  /// [raw] 是否就是当前在途装载的那份歌词文档（`shouldOverrideUrlLoading` 只放行它）。
  bool isCurrentDocumentUrl(String raw) {
    final int? generation = documentGenerationFromUrl(raw);
    return _mode &&
        generation != null &&
        generation == _documentLoadGeneration &&
        generation == _loadGeneration;
  }

  // ── cue 窗口 ─────────────────────────────────────────────────────

  /// 进歌词时的入场句下标（整书 cue 上按播放位置解析，BUG-872）。
  int entryCueIndex = 0;

  List<AudioCue> _cueList = const <AudioCue>[];
  int _cueIndexOffset = 0;
  bool _cueWindowUsesAllBookCues = false;

  /// 歌词文档里已装的那段 cue。
  List<AudioCue> get cueList => _cueList;

  /// [cueList] 首句在整书 cue 里的下标（章 cue 窗口恒 0）。
  int get cueIndexOffset => _cueIndexOffset;

  /// [cueList] 是整书 cue 的一段（否则是装载时那一章的 cue）。
  bool get cueWindowUsesAllBookCues => _cueWindowUsesAllBookCues;

  /// 歌词文档 JS 侧的手动浏览态（`onLyricsBrowse` 回报，每份文档从 false 起）。与
  /// 「跟随音频」开关一起决定滑动窗口的锚点：跟随中锚播放句，浏览中锚视口中线句。
  bool jsBrowsing = false;

  /// 采用一份初始窗口（整页装载歌词文档时）。
  void adoptWindow(LyricsCueWindow window) {
    _cueList = window.cues;
    _cueIndexOffset = window.indexOffset;
    _cueWindowUsesAllBookCues = window.usesAllBookCues;
  }

  /// 滑动窗口原地补装 / 裁剪之后的整书 cue 片段（仍是整书 cue 窗口）。
  void adoptSlice(List<AudioCue> cues, int indexOffset) {
    _cueList = cues;
    _cueIndexOffset = indexOffset;
  }

  // ── 阅读位置 ─────────────────────────────────────────────────────

  ({int chapter, int offset})? _readingPoint;
  AudioCue? _settledCue;

  /// 歌词模式的阅读位置：当前句所在章 + 章内学习单位偏移（只知道章时偏移为 -1）。
  /// 不在歌词模式时为 null。
  ({int chapter, int offset})? get readingPoint => _readingPoint;

  /// 把 [cue] 记为已落定的当前句；同一句已落定过时返回 false（控制器每次通知都会走到
  /// 落定路径，同一句只落定一次）。
  bool settle(AudioCue cue) {
    if (identical(cue, _settledCue)) return false;
    _settledCue = cue;
    return true;
  }

  /// 当前句的阅读位置（章 + 章内偏移，只知道章时 [offset] 传 -1）。
  void setReadingPoint(int chapter, int offset) =>
      _readingPoint = (chapter: chapter, offset: offset);

  // ── 全屏歌词动画 ─────────────────────────────────────────────────

  bool _visualizerOn = false;
  AudiobookSpeakerIndex? _speakers;
  AudiobookAvatarsOf? _avatarsOf;
  LyricVisualizerFont? _visualizerFont;
  Map<int, ImageProvider> _avatars = const <int, ImageProvider>{};
  AudiobookLyricTimeline? _visualizerTimeline;
  List<AudioCue>? _visualizerCues;
  List<LyricsIllustration>? _visualizerIllustrations;

  /// 全屏歌词动画在场（歌词 WebView 停在屏外）。不落库：每次进歌词模式从歌词页开始。
  bool get visualizerShown => _mode && _visualizerOn;

  /// 查词弹窗开着时，把点在弹窗外的落点交给动画判断点中了哪个字。
  final LyricVisualizerLookupLink visualizerLookup =
      LyricVisualizerLookupLink();

  /// 当前时间轴这一章里说话人的头像（agents 下标 → 图），随 [visualizerTimelineFor] 换章更新。
  Map<int, ImageProvider> get visualizerAvatars => _avatars;

  /// 动画里歌词的字体（正文字体，见 [showVisualizer]）；null = 跟界面字体。
  LyricVisualizerFont? get visualizerFont => _visualizerFont;

  /// 打开全屏歌词动画。[speakers] 是这本书选角表的索引（没做过选角为 null），每次打开重读，
  /// 刚标完的选角当场生效。[font] 是这本书的正文字体。
  void showVisualizer(
    AudiobookSpeakerIndex? speakers, [
    AudiobookAvatarsOf? avatarsOf,
    LyricVisualizerFont? font,
  ]) {
    _visualizerFont = font;
    _speakers = speakers;
    _avatarsOf = avatarsOf;
    _visualizerTimeline = null;
    _visualizerOn = true;
  }

  /// 关掉动画并丢掉时间轴。
  void hideVisualizer() {
    _visualizerOn = false;
    _speakers = null;
    _avatarsOf = null;
    _avatars = const <int, ImageProvider>{};
    _visualizerTimeline = null;
    _visualizerCues = null;
    _visualizerIllustrations = null;
  }

  /// 当前句（[cues] 下标 [current]）所在窗口的动画时间轴：只在换了 cue 列表、插图表装好或
  /// 当前句走出窗口时重建，其余返回同一个对象（样式按对象同一性决定要不要重排）。
  AudiobookLyricTimeline visualizerTimelineFor({
    required List<AudioCue> cues,
    required int current,
    required int? Function(AudioCue cue) chapterOf,
    required String Function(AudioCue cue) textOf,
    required int Function(AudioCue cue) globalMsOf,
    LyricsBookPosition? Function(AudioCue cue)? positionOf,
  }) {
    final List<LyricsIllustration> items =
        _illustrations?.items ?? const <LyricsIllustration>[];
    final AudiobookLyricTimeline? cached = _visualizerTimeline;
    if (cached != null &&
        identical(cues, _visualizerCues) &&
        identical(items, _visualizerIllustrations) &&
        cached.covers(current)) {
      return cached;
    }
    final ({int start, int end}) window = audiobookVisualizerWindow(
      count: cues.length,
      current: current,
      chapterOf: (int i) => chapterOf(cues[i]),
    );
    _visualizerCues = cues;
    _visualizerIllustrations = items;
    int? chapter;
    for (int i = window.start; i < window.end && chapter == null; i++) {
      chapter = chapterOf(cues[i]);
    }
    _avatars = _avatarsOf?.call(chapter ?? 0) ?? const <int, ImageProvider>{};
    return _visualizerTimeline = buildAudiobookLyricTimeline(
      cues: cues,
      start: window.start,
      end: window.end,
      textOf: textOf,
      globalMsOf: globalMsOf,
      speakers: _speakers,
      illustrations: items,
      positionOf: positionOf,
    );
  }

  // ── 退出 ─────────────────────────────────────────────────────────

  /// 退出歌词模式时复位全部歌词侧状态：文档作废、插图丢弃（在途探测作废、停留收尾）、
  /// 首次提示旗与 cue 窗口清空、当前句去重复位；返回退出前的阅读位置（随即清空），
  /// 页面按它把正文对齐到当前句。
  ({int chapter, int offset})? resetForExit() {
    retireDocument();
    ++_illustrationGeneration;
    endIllustrationStay();
    _illustrations = null;
    _pendingHintOnReady = false;
    _cueIndexOffset = 0;
    _cueWindowUsesAllBookCues = false;
    _cueList = const <AudioCue>[];
    final ({int chapter, int offset})? readingPoint = _readingPoint;
    _readingPoint = null;
    _settledCue = null;
    return readingPoint;
  }

  // ── 主题 / 原文解析 ──────────────────────────────────────────────

  LyricsHtmlTheme? _htmlTheme;

  /// 覆盖层外观给出的歌词 HTML 主题（设计系统 / 封面取色变化时热更）。
  LyricsHtmlTheme? get htmlTheme => _htmlTheme;

  /// 采用新主题；与当前相同时返回 false（不必下发）。
  bool adoptHtmlTheme(LyricsHtmlTheme theme) {
    if (theme == _htmlTheme) return false;
    _htmlTheme = theme;
    return true;
  }

  LyricsCueTextResolver? _cueTextResolver;

  /// 按 cue 反查 EPUB 原文的解析器，与 [book] 同生命周期：它自带三章 LRU 缓存，每次
  /// 查词都 new 一个等于每次查词整章重解析 DOM。
  LyricsCueTextResolver cueTextResolverFor(EpubBook book) {
    final LyricsCueTextResolver? cached = _cueTextResolver;
    if (cached != null && identical(cached.book, book)) return cached;
    return _cueTextResolver = LyricsCueTextResolver(book);
  }

  // ── 插图 ─────────────────────────────────────────────────────────

  LyricsIllustrationController? _illustrations;
  int _illustrationGeneration = 0;
  ({int jumpSerial, int audioMs})? _lastIllustrationObservation;
  ({AudiobookPlayerController ctrl, LyricsIllustrationController ill})? _stay;

  /// 歌词模式的书中插图状态（进歌词模式时异步探测装入，退出时丢弃）；null = 不在
  /// 歌词模式 / 还没探测完 / 这本书没有可显示的插图。
  LyricsIllustrationController? get illustrations => _illustrations;

  /// 开始一轮插图探测：推进探测代次（在途的旧探测作废）、收掉停留、丢弃旧插图。
  int beginIllustrationProbe() {
    final int generation = ++_illustrationGeneration;
    endIllustrationStay();
    _illustrations = null;
    return generation;
  }

  /// [generation] 是否仍是当前探测代次。
  bool isCurrentIllustrationProbe(int generation) =>
      generation == _illustrationGeneration;

  /// 探测完成，装入插图状态机。
  void adoptIllustrations(LyricsIllustrationController illustrations) =>
      _illustrations = illustrations;

  /// 记下这一次喂插图状态机时的（控制器跳转序号, 音频位置），返回上一次的（判「连续
  /// 播放」用）。
  ({int jumpSerial, int audioMs})? swapIllustrationObservation(
    ({int jumpSerial, int audioMs})? next,
  ) {
    final ({int jumpSerial, int audioMs})? last = _lastIllustrationObservation;
    _lastIllustrationObservation = next;
    return last;
  }

  /// 「弹出停留」：按「图片暂停」秒数停在刚走过的插图上。控制器（停留结束 / 用户按播放
  /// 或暂停）与插图状态机（用户手动关卡）两头都听，任一头先到就收尾。
  void beginIllustrationStay(
    AudiobookPlayerController ctrl,
    LyricsIllustrationController illustrations,
  ) {
    endIllustrationStay();
    ctrl.triggerImagePause();
    // 「图片暂停」关着（0 秒）/ 阅读器不可见时控制器不停：卡照样弹出、不停留，
    // 由状态机的展示时长计时自动收起（lyricsIllustrationCardDisplayDuration）。
    if (!ctrl.isImagePaused) return;
    // 停留接管卡的收起：停留结束（[_onIllustrationStayChanged]）再收。
    illustrations.holdCardOpen();
    _stay = (ctrl: ctrl, ill: illustrations);
    ctrl.addListener(_onIllustrationStayChanged);
    illustrations.addListener(_onIllustrationStayChanged);
  }

  void _onIllustrationStayChanged() {
    final ({AudiobookPlayerController ctrl, LyricsIllustrationController ill})?
    stay = _stay;
    if (stay == null) return;
    if (!stay.ctrl.isImagePaused) {
      // 停留结束（到点自动续播 / 用户按了播放或暂停）：收起插图卡，插图位留着
      // 缩略图 + 红点，还能点开看。
      endIllustrationStay();
      stay.ill.closeCard();
      return;
    }
    if (!stay.ill.cardVisible) {
      // 用户手动关了卡：立刻结束停留、继续播放（play 会成对作废停留计时器）。
      endIllustrationStay();
      unawaited(stay.ctrl.play());
    }
  }

  /// 收掉「弹出停留」挂在控制器 / 插图状态机上的监听（控制器比本页活得久）。
  void endIllustrationStay() {
    final ({AudiobookPlayerController ctrl, LyricsIllustrationController ill})?
    stay = _stay;
    if (stay == null) return;
    _stay = null;
    stay.ctrl.removeListener(_onIllustrationStayChanged);
    stay.ill.removeListener(_onIllustrationStayChanged);
  }

  /// 随页面一起撤：菜单关闭桥、挂在会话控制器上的停留监听。
  void dispose() {
    menuDismiss.detach();
    endIllustrationStay();
  }
}
