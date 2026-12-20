import 'dart:convert';

import 'package:flutter/foundation.dart' show immutable;
import 'package:fushi/src/reader/continuous_chapter_turn_resistance.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

/// BUG-1140 第二阶段①：阅读器引擎 JS 的**每次导航参数**。
///
/// 背景：此前整份引擎脚本（selection + 三种 shell + caret + furigana + 手势，压缩后
/// 仍 ~145K 字符）在 Dart 侧把 `insets / pageWidth / progress / charOffset / fragment /
/// sasayakiCues …` 逐个**插值进源码**，于是每次跨章都是一份**全新的字符串**：既要过一次
/// platform channel，又要让 WebView 的 JS 引擎从零解析编译（`evaluateJavascript` 的字符串
/// 没有 V8 code cache）。实测 `evalSetupScript` 中位数 24ms，与章节体量无关 = 纯固定开销。
///
/// 修法：引擎源码变成**零插值的静态源码**（`assets/reader_engine/*.js`，按 mode memoize，
/// 见 `ReaderEngineBundle`），只暴露一个 `window.__fushiEngine.install(C)`；本类就是那个
/// `C`——每次导航只下发这一小份 JSON，引擎在**运行时读取**它。
///
/// 因此本类是「per-nav 参数」的唯一真相源：**任何随导航/设置变化的值都必须落在这里**，
/// 不得回到脚本源码里插值（否则引擎不再静态，缓存与编译复用同时失效）。守卫见
/// `test/reader/reader_engine_static_source_guard_test.dart`。
@immutable
class ReaderEngineConfig {
  const ReaderEngineConfig({
    required this.navigationGeneration,
    required this.viewMode,
    required this.vnClickAdvance,
    required this.scanNonJapaneseText,
    required this.hoverAutoLookup,
    this.hoverKey = 'shiftKey',
    this.hostHoverLookup = false,
    required this.highlightOnTap,
    required this.showChrome,
    required this.debugLogging,
    required this.swipeDistThreshold,
    required this.swipeFastDistThreshold,
    required this.swipeFastVelocity,
    required this.wheelGestureQuietMs,
    required this.continuousTurnPullPx,
    required this.continuousTurnPinMidGesture,
    this.pageTurnAnimation = 'none',
    this.pageTurnDurationMs = 0,
    this.pageTurnFollowDrag = false,
    this.swipeLeftIsForward,
    required this.furiganaMode,
    required this.caretColor,
    required this.caretInsetTop,
    required this.caretInsetBottom,
    required this.initialProgress,
    required this.initialCharOffset,
    required this.initialCharOffsetEnd,
    required this.initialFragment,
    required this.chromeTopInset,
    required this.chromeBottomInset,
    this.chromeLeftInset = 0,
    this.chromeRightInset = 0,
    required this.dartPageWidth,
    required this.dartPageHeight,
    required this.marginTop,
    required this.marginBottom,
    required this.marginLeft,
    required this.marginRight,
    required this.blurImages,
    required this.revealedKeys,
    required this.perfTraceEnabled,
    required this.vnRevealSpeed,
    required this.vnScreenMode,
    required this.vnSentencesPerScreen,
    required this.vnPreserveDialogue,
    required this.vnMergeCrossScreenSentenceAudioCues,
    this.sentenceAudioCuesJson,
    this.audiobookLineAlignFollow = false,
    this.audiobookPageLineAdvance = false,
    this.seamlessChapters = false,
    this.seamlessChapterIndex = -1,
    this.seamlessChapterOrder = const <ReaderSeamlessChapterEntry>[],
    this.textMapTotals,
  });

  /// Immutable token identifying the document/navigation that owns this
  /// config. Restore callbacks must echo it so a late callback from a replaced
  /// document cannot complete or mutate the active navigation.
  final int navigationGeneration;

  // ── 视图模式 / 手势 ────────────────────────────────────────────────
  /// 选哪个 mode 模块（[ReaderViewMode.storedName] = JS 的 `C.viewMode`）。
  final ReaderViewMode viewMode;
  final bool vnClickAdvance;
  final bool scanNonJapaneseText;
  final bool hoverAutoLookup;

  /// 悬停查词按住的键在 `MouseEvent` 上的字段名（[HoverLookupModifier.jsEventFlag]）。
  final String hoverKey;

  /// BUG-2508：true = 宿主（Flutter）侧接管 Shift-悬停 / 纯悬停查词，文档内的
  /// mousemove 腿整条关掉（只有 macOS，判据 `hostOwnsWebViewHoverLookup`）；
  /// false = 维持 JS 腿（Windows / Android / iOS / Linux）。
  final bool hostHoverLookup;
  final bool highlightOnTap;
  final bool showChrome;
  final bool debugLogging;
  final int swipeDistThreshold;
  final int swipeFastDistThreshold;

  /// 「快速短滑」的速度门（px/s）。与两个距离阈值同源于
  /// [ReaderSettings.swipePageTurnDistThresholds]，随灵敏度一起缩放。
  final int swipeFastVelocity;
  final int wheelGestureQuietMs;

  // ── 连续模式切章阻尼（只连续 shell 的触摸控制器读，反馈 R7k887yaJI）────────
  /// 正文贴在章首 / 章末后，手指还要沿同方向拉动的距离（CSS px），取自
  /// [ContinuousChapterTurnResistance.pullPx]。
  final int continuousTurnPullPx;

  /// 同一手势中途滚到边界后继续推是否也算（[ContinuousChapterTurnResistance.pinMidGesture]）。
  final bool continuousTurnPinMidGesture;

  // ── 翻页动画（只分页 shell 读，见 assets/reader_engine/part_page_turn.js）──────────
  /// 实际播放的效果 key（`none` / `slide` / `cover` / `fade`），Dart 侧已按墨水屏与
  /// 系统「减弱动态效果」降级（`effectivePageTurnAnimation`）。
  final String pageTurnAnimation;

  /// 一次完整翻页动画的毫秒数（速度档，取自 `PageTurnAnimationSpeed` 的
  /// FushiMotion token）。缺省 0 = 不播动画（与缺省效果 `none` 一致，不另立兜底时长）。
  final int pageTurnDurationMs;

  /// 拖动跟手开关（JS 侧再按效果是否有位移判一次）。
  final bool pageTurnFollowDrag;

  /// 左滑是否前进（与 Dart onSwipe 的 `swipeLeftIsForward` 同一判据）。跟手据此判断
  /// 手指往哪边拖是「下一页」（章首 / 章末阻尼、松手接力方向）。null = 不下发，JS 按
  /// 阅读方向推断。
  final bool? swipeLeftIsForward;

  /// `off` / `toggle` / `hidden` / `dimmed`（`ReaderSettings.furiganaMode` 的
  /// 值域）。JS 侧现已不按它分支（隐藏 / 淡显都由 CSS 承担），仍随 config 下发
  /// 供探针 / 日志读。
  final String furiganaMode;

  // ── caret ─────────────────────────────────────────────────────────
  final String caretColor;
  final double caretInsetTop;
  final double caretInsetBottom;

  // ── 恢复锚（三选一，优先级 fragment > charOffset > progress）────────
  final double initialProgress;
  final int initialCharOffset;
  final int initialCharOffsetEnd;
  final String? initialFragment;

  // ── 版面几何 ──────────────────────────────────────────────────────
  final double chromeTopInset;
  final double chromeBottomInset;
  final double chromeLeftInset;
  final double chromeRightInset;
  final double? dartPageWidth;
  final double? dartPageHeight;
  final double marginTop;
  final double marginBottom;
  final double marginLeft;
  final double marginRight;

  // ── 图片 ──────────────────────────────────────────────────────────
  final bool blurImages;
  final List<String> revealedKeys;

  // ── 诊断 ──────────────────────────────────────────────────────────
  final bool perfTraceEnabled;

  // ── VN shell ──────────────────────────────────────────────────────
  final int vnRevealSpeed;
  final String vnScreenMode;
  final int vnSentencesPerScreen;
  final bool vnPreserveDialogue;
  final bool vnMergeCrossScreenSentenceAudioCues;

  /// 有声书 sasayaki cue 列表，**已经是 JSON 文本**（`_prepareSasayakiCuesJson` 的
  /// 产物）。原样嵌进 config 字面量，避免「解码再编码」多走一遍。`null` = 本章无 cue。
  final String? sentenceAudioCuesJson;

  /// 连续模式有声书跟读是否用「整行对齐」（反馈 tUJsiLpL9d 方案 B，偏好
  /// `audiobook_scroll_follow` == `line_align`）：整句在屏内不滚，否则把句首所在行的
  /// 行框起始边滚到正文起始边。false = 旧的「离屏边 15% 就滚」。只连续 shell 读，可热更新。
  final bool audiobookLineAlignFollow;

  /// 分页模式有声书跟读是否「按行推进」（拍板 WAOxWX1qp3，偏好
  /// `audiobook_page_split_follow` == `line_advance`）：当前句没有整句落在本页时只让出
  /// 装得下它的行数，不翻整页。只分页 shell 读，可热更新。
  final bool audiobookPageLineAdvance;

  // ── 连续模式章节无缝衔接（反馈 R7k887yaJI ③，只连续 shell 读）────────────
  /// 是否在本文档里挂邻章（`reader_seamless_chapters_script.dart`）。只在「连续模式 +
  /// 开关开 + 非双页文档」时为 true（[readerSeamlessChaptersActive]）；false 时 JS 侧
  /// 模块整段不装，连续 shell 行为与没有这项功能时逐字一致。
  final bool seamlessChapters;

  /// 本文档加载的章号（JS 侧活动章的初值）。
  final int seamlessChapterIndex;

  /// 阅读序里的章节（去掉被图片合并吸收的单图章）及其文档 URL。
  final List<ReaderSeamlessChapterEntry> seamlessChapterOrder;

  // ── 章节坐标映射表对账 ────────────────────────────────────────────
  /// 这份文档的章节坐标映射表（`ChapterTextMap`，Rust 清洗链产出下发 HTML 的同一次调用
  /// 生成）的两个总数。引擎里每条自建的正文遍历（install 时的文档序列、VN 的
  /// contentStream）建好时各重数一遍，与这里不一致就发 `onTextMapMismatch`：映射表与运行
  /// 时 DOM 失步会让有声书 / 收藏 / 统计的坐标换算一起错，必须看得见。null = 这份文档
  /// 没有映射表（不对账）。
  final ({int studyUnits, int matchableLength})? textMapTotals;

  /// 除 [sasayakiCuesJson] 外的全部字段（它是已编码的 JSON 片段，见 [toJsLiteral]）。
  Map<String, Object?> toJson() => <String, Object?>{
    'navigationGeneration': navigationGeneration,
    'viewMode': viewMode.storedName,
    'vnClickAdvance': vnClickAdvance,
    'scanNonJapaneseText': scanNonJapaneseText,
    'hoverAutoLookup': hoverAutoLookup,
    'hoverKey': hoverKey,
    'hostHoverLookup': hostHoverLookup,
    'highlightOnTap': highlightOnTap,
    'showChrome': showChrome,
    'debugLogging': debugLogging,
    'swipeDistThreshold': swipeDistThreshold,
    'swipeFastDistThreshold': swipeFastDistThreshold,
    'swipeFastVelocity': swipeFastVelocity,
    'wheelGestureQuietMs': wheelGestureQuietMs,
    'continuousTurnPullPx': continuousTurnPullPx,
    'continuousTurnPinMidGesture': continuousTurnPinMidGesture,
    'pageTurnAnimation': pageTurnAnimation,
    'pageTurnDurationMs': pageTurnDurationMs,
    'pageTurnFollowDrag': pageTurnFollowDrag,
    if (swipeLeftIsForward != null) 'swipeLeftIsForward': swipeLeftIsForward,
    'furiganaMode': furiganaMode,
    'caretColor': caretColor,
    'caretInsetTop': caretInsetTop,
    'caretInsetBottom': caretInsetBottom,
    'initialProgress': initialProgress,
    'initialCharOffset': initialCharOffset,
    'initialCharOffsetEnd': initialCharOffsetEnd,
    'initialFragment': initialFragment,
    'chromeTopInset': chromeTopInset,
    'chromeBottomInset': chromeBottomInset,
    'chromeLeftInset': chromeLeftInset,
    'chromeRightInset': chromeRightInset,
    // B4：向下取整（绝不向上 round）避免在非整数 DPR 屏幕上 --page-width /
    // --reader-viewport-height 比真实视口多出 0.5px 导致末字被裁切。
    'dartPageWidth': dartPageWidth?.floor(),
    'dartPageHeight': dartPageHeight?.floor(),
    'marginTop': marginTop,
    'marginBottom': marginBottom,
    'marginLeft': marginLeft,
    'marginRight': marginRight,
    'blurImages': blurImages,
    'revealedKeys': revealedKeys,
    'perfTraceEnabled': perfTraceEnabled,
    'vnRevealSpeed': vnRevealSpeed,
    'vnScreenMode': vnScreenMode,
    'vnSentencesPerScreen': vnSentencesPerScreen,
    'vnPreserveDialogue': vnPreserveDialogue,
    'vnMergeCrossScreenSentenceAudioCues': vnMergeCrossScreenSentenceAudioCues,
    'audiobookLineAlignFollow': audiobookLineAlignFollow,
    'audiobookPageLineAdvance': audiobookPageLineAdvance,
    'seamlessChapters': seamlessChapters,
    'seamlessChapterIndex': seamlessChapterIndex,
    'seamlessChapterOrder': <Map<String, Object?>>[
      for (final ReaderSeamlessChapterEntry e in seamlessChapterOrder)
        <String, Object?>{'index': e.index, 'url': e.url},
    ],
    'textMap': switch (textMapTotals) {
      null => null,
      final ({int studyUnits, int matchableLength}) t => <String, Object?>{
        'studyUnits': t.studyUnits,
        'matchableLength': t.matchableLength,
      },
    },
  };

  /// 运行时可**热更新**的那一小份（BUG-2471）：`window.__fushiEngine.updateLive(patch)`
  /// 把 patch 合并进已 install 的 `C`（`window.__fushiReaderConfig` 与 install 闭包里的
  /// `C` 是同一个对象），并按需重算已物化的派生值（四个边距 → `--reader-margin-*`
  /// 像素变量、`window.scanNonJapaneseText`）。
  ///
  /// 背景：BUG-1812 把边距百分比从 CSS 的 `vh/vw` 搬进 `C`，由引擎在 install 时物化成
  /// `documentElement` 上的内联像素变量；此后「改边距」走的仍是只换 CSS 的
  /// `onSettingsChangedLive`，新样式表里的 `var(--reader-margin-top, Xvh)` 回退值被
  /// 停在旧值的内联变量遮住——改完没反应，要翻章 / 重开书才见效。滑动灵敏度阈值、
  /// 滚轮静默窗、扫描非日文这些同样只在 install 时读一次。这里就是它们的热更新通道：
  /// 设置一变，Dart 侧（`_applyStylesLive`）先下发这份 patch，再换 CSS + 重锚。
  ///
  /// 只放「引擎运行时按值读取、不需要重跑 install」的键；需要整章重载的
  /// （view / writing mode、模糊图）仍走 `notifyReaderLayoutChanged`。
  static String liveUpdateInvocation({
    required double marginTop,
    required double marginBottom,
    required double marginLeft,
    required double marginRight,
    required int swipeDistThreshold,
    required int swipeFastDistThreshold,
    required int swipeFastVelocity,
    required int wheelGestureQuietMs,
    required bool scanNonJapaneseText,
    String? pageTurnAnimation,
    int? pageTurnDurationMs,
    bool? pageTurnFollowDrag,
    bool? swipeLeftIsForward,
    int? continuousTurnPullPx,
    bool? continuousTurnPinMidGesture,
    bool? audiobookLineAlignFollow,
    bool? audiobookPageLineAdvance,
  }) {
    final String patch = jsonEncode(<String, Object?>{
      'marginTop': marginTop,
      'marginBottom': marginBottom,
      'marginLeft': marginLeft,
      'marginRight': marginRight,
      'swipeDistThreshold': swipeDistThreshold,
      'swipeFastDistThreshold': swipeFastDistThreshold,
      'swipeFastVelocity': swipeFastVelocity,
      'wheelGestureQuietMs': wheelGestureQuietMs,
      'scanNonJapaneseText': scanNonJapaneseText,
      if (pageTurnAnimation != null) 'pageTurnAnimation': pageTurnAnimation,
      if (pageTurnDurationMs != null) 'pageTurnDurationMs': pageTurnDurationMs,
      if (pageTurnFollowDrag != null) 'pageTurnFollowDrag': pageTurnFollowDrag,
      if (swipeLeftIsForward != null) 'swipeLeftIsForward': swipeLeftIsForward,
      if (continuousTurnPullPx != null)
        'continuousTurnPullPx': continuousTurnPullPx,
      if (continuousTurnPinMidGesture != null)
        'continuousTurnPinMidGesture': continuousTurnPinMidGesture,
      if (audiobookLineAlignFollow != null)
        'audiobookLineAlignFollow': audiobookLineAlignFollow,
      if (audiobookPageLineAdvance != null)
        'audiobookPageLineAdvance': audiobookPageLineAdvance,
    });
    return '(window.__fushiEngine && window.__fushiEngine.updateLive) '
        '? window.__fushiEngine.updateLive($patch) : false;';
  }

  /// 可直接嵌进 JS 的对象字面量。
  ///
  /// [sasayakiCuesJson] 本身已是合法 JSON（数组）文本，直接拼进来；其余字段走
  /// [jsonEncode]。这样避免 `jsonDecode` 一遍再 `jsonEncode` 一遍（cue 列表按章可达数千条）。
  String toJsLiteral() {
    final String head = jsonEncode(toJson());
    assert(head.startsWith('{') && head.endsWith('}'));
    final String body = head.substring(1, head.length - 1);
    final String cues = sentenceAudioCuesJson ?? 'null';
    return '{$body,"sentenceAudioCues":$cues}';
  }
}

/// 无缝衔接章序里的一项：章号 + 该章文档 URL（与 `loadUrl` 用的同一个）。
@immutable
class ReaderSeamlessChapterEntry {
  const ReaderSeamlessChapterEntry({required this.index, required this.url});

  final int index;
  final String url;
}

/// 本次文档是否启用章节无缝衔接（反馈 R7k887yaJI ③）。三个条件缺一不可：
/// 连续模式（翻页 / VN 不挂邻章）、用户开了开关、当前不是双页图片文档（spread 是
/// 独立文档，没有正文引擎）。
bool readerSeamlessChaptersActive({
  required bool continuousMode,
  required bool settingEnabled,
  required bool spreadDocument,
}) => continuousMode && settingEnabled && !spreadDocument;

/// 阅读序：全书章号去掉被「图片合并」吸收的单图章（它们的图已内联到宿主文本章顶部，
/// 与 `_resolveNavChapter` 同口径）。[isAbsorbed] 为 null 表示没有合并。
List<ReaderSeamlessChapterEntry> readerSeamlessChapterOrder({
  required int chapterCount,
  required String Function(int index) urlOf,
  bool Function(int index)? isAbsorbed,
}) => <ReaderSeamlessChapterEntry>[
  for (int i = 0; i < chapterCount; i++)
    if (isAbsorbed == null || !isAbsorbed(i))
      ReaderSeamlessChapterEntry(index: i, url: urlOf(i)),
];

/// 网页小说书阅读中途 spine 末尾长出新章（novel-d6）：把 [appended]（只含新章）
/// 接到已装文档的阅读序末尾（`window.__fushiSeamless.extendOrder`）。阅读序只在
/// 装页时随配置下发一次，不补这一步时，正读着原来末章的文档不知道后面还有章。
/// 本文档没装无缝模块（非连续模式 / 开关关）时是空操作。
String readerSeamlessExtendOrderInvocation(
  List<ReaderSeamlessChapterEntry> appended,
) {
  final String entries = jsonEncode(<Map<String, Object?>>[
    for (final ReaderSeamlessChapterEntry e in appended)
      <String, Object?>{'index': e.index, 'url': e.url},
  ]);
  return 'window.__fushiSeamless && '
      'window.__fushiSeamless.extendOrder($entries);';
}
