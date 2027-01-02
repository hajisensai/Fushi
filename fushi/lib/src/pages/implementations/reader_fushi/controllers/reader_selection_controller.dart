import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show FushiRubySpan;
import 'package:flutter/widgets.dart';

import 'package:fushi/src/reader/lyrics_cue_selection.dart';
import 'package:fushi/src/reader/reader_host_hover_lookup.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:fushi/src/reader/reader_source_locator.dart';
import 'package:fushi/src/webview/webview_menu_dismiss_bridge.dart';

/// 选区里夹带的 EPUB 插图（`normOffset` = 图在整书归一化文本坐标里的位置，`-1` = 未知
/// → 兜底挂最前段；`bytes` = 已按需降采样的 PNG/JPEG）。
typedef ReaderSelectionImages = List<({int normOffset, Uint8List bytes})>;

/// 选区菜单打开时一次捕获原始 payload 与收藏 / 批注的正文位置。歌词页无法
/// 确认章内位置时只保留文字与已知的章号，章号也说不清时留空，不能用另一条查词 cue 或
/// 停在后台的正文章号代填。
class ReaderMenuSelection {
  ReaderMenuSelection.body(this.data, int section)
    : sectionIndex = section,
      offset = data.normalizedOffset,
      length = data.normalizedLength,
      canAnnotateInActionBar = true;

  ReaderMenuSelection.lyrics(
    this.data,
    ({int sectionIndex, ({int offset, int length})? span})? position,
  ) : sectionIndex = position?.sectionIndex,
      offset = position?.span?.offset,
      length = position?.span?.length,
      canAnnotateInActionBar = position?.span != null;

  final ReaderSelectionData data;
  final int? sectionIndex;
  final int? offset;
  final int? length;

  /// 正文沿用原有菜单，歌词页只有定位到正文才能添加批注。
  final bool canAnnotateInActionBar;
}

/// 小说阅读器「选区与悬停查词」子域（G6 从阅读器 State 拆出）。
///
/// 页面只做编排（跑 JS、弹查词、写 currentSentence / 查词 cue），这一子域的状态全在这里：
///
/// - **查词选区快照**：一次查词 / 原生选区 / 拖选 payload 解析出来的选区范围、句范围
///   （学习单位口径，收藏与制卡落库用）、音频匹配坐标的选区 / 句范围（有声书 cue 匹配
///   与片段导出用）、句内偏移、所属章号，以及选区里抽出的插图。写点只有
///   [adoptSelectionData]（正文 tap / 原生选区 / 拖选）、[adoptLyricsTap] +
///   [adoptLyricsFragment]（歌词点词）、[clear]（关弹窗），每个写点一次写齐整组并作废
///   上一次选区的插图（TODO-1127 的令牌，[imagesOwner] / [adoptImages]）——「换了选区就
///   清图」不再靠每个调用点记得调一次。全部同步：BUG-4824 要求点词在 `await` 词典查询
///   之前写齐，不出现「新句子 + 旧选区范围」的混合态。
/// - **移动端选区操作条**（BUG-1236 的非模态 OverlayEntry）：[showActionBar] /
///   [takeActionBar] / [removeActionBar]。
/// - **Windows 文字右键菜单单飞门**（TODO-954）：[beginTextContextMenu] /
///   [endTextContextMenu]。
/// - **宿主侧悬停查词**（BUG-2508 / BUG-880）：节流锚 + 最后指针位置。
/// - **滚动关弹窗的指针跟随**（`dismiss_popup_on_scroll`）：barrier 随弹窗卸载后同一根
///   手指剩余的位移经 [PointerRouter] 继续转给正文，未返回前的位移合并成一次。
/// - **正文 WebView 菜单点即关桥**（[menuDismiss]）。
///
/// 三种 view mode（paginated / continuous / vn）共用这一套，没有 mode 分支。
class ReaderSelectionController {
  ReaderSelectionController({
    required Future<void> Function(Offset fingerDelta) forwardScroll,
    required bool Function() isMounted,
  }) : _forwardScroll = forwardScroll,
       _isMounted = isMounted;

  final Future<void> Function(Offset fingerDelta) _forwardScroll;
  final bool Function() _isMounted;

  // ── 查词选区快照 ────────────────────────────────────────────────────

  ({int offset, int length, String text})? _selectionRange;
  ({int offset, int length})? _sentenceRange;
  ({int offset, int length, String text})? _matchableSelectionRange;
  ({int offset, int length})? _matchableSentenceRange;
  LyricsCueSelection? _lyricsSelection;
  int? _sentenceOffset;
  String _rubySentence = '';
  List<FushiRubySpan> _sentenceRuby = const <FushiRubySpan>[];

  List<FushiRubySpan> rubyForSentence(String sentence) =>
      sentence == _rubySentence ? _sentenceRuby : const <FushiRubySpan>[];
  int? _sectionIndex;
  ReaderSelectionImages _images = const <({int normOffset, Uint8List bytes})>[];
  Object _imagesOwner = Object();

  /// 选区范围（学习单位口径，带选中文本）；无选区 / 歌词点词没解出 fragment 时为 null。
  ({int offset, int length, String text})? get selectionRange =>
      _selectionRange;

  /// 句范围（学习单位口径）。
  ({int offset, int length})? get sentenceRange => _sentenceRange;

  /// 音频匹配坐标的选区范围（normalized UTF-16，与字幕 normCharStart/End 同口径）。
  /// 学习单位范围不能与字幕坐标比较，二者分开存。
  ({int offset, int length, String text})? get matchableSelectionRange =>
      _matchableSelectionRange;

  /// 歌词页拖选盖住的 cue；正文选区与歌词点词为 null。非 null 时片段导出只认它。
  LyricsCueSelection? get lyricsSelection => _lyricsSelection;

  /// 音频匹配坐标的句范围。
  ({int offset, int length})? get matchableSentenceRange =>
      _matchableSentenceRange;

  /// 选中词在句子里的偏移（制卡加粗用）。
  int? get sentenceOffset => _sentenceOffset;

  /// BUG-492：选区那一刻的所属章号快照。收藏 / 制卡写入的 `sectionIndex` 必须绑定到
  /// 「选中该句时」渲染的真实章号，有声书连续推进 / 跨章滚动会在选区与写入之间异步改写
  /// 当前章。null = 无快照，消费方回退当前查词章号。
  int? get sectionIndex => _sectionIndex;

  /// 选区抽出的插图；空列表 = 选区无夹图（片段导出与旧版逐字节一致）。
  ReaderSelectionImages get images => _images;

  /// 本次制卡 / 收藏在本章的学习单位范围（句级优先、退到选区），卡片来源链接、制卡
  /// 历史、制卡位置、收藏判定共用这一个口径，见 [readerSourceStudySpan]。
  ({int offset, int length})? get studySpan => readerSourceStudySpan(
    sentence: _sentenceRange,
    selection: _selectionRange,
  );

  /// 音频坐标的制卡范围：优先整句，缺失时用选区。旧 payload 没有匹配坐标时为 null，
  /// 由音频匹配器使用 cue 身份或文本。
  ({int offset, int length})? get matchableSpan {
    final ({int offset, int length})? sentence = _matchableSentenceRange;
    if (sentence != null) return sentence;
    final ({int offset, int length, String text})? selection =
        _matchableSelectionRange;
    if (selection != null) {
      return (offset: selection.offset, length: selection.length);
    }
    return null;
  }

  /// 关弹窗 / 清查词结果：整组清空，并作废在途抽图。
  void clear() {
    _selectionRange = null;
    _sentenceRange = null;
    _matchableSelectionRange = null;
    _matchableSentenceRange = null;
    _lyricsSelection = null;
    _sentenceOffset = null;
    _rubySentence = '';
    _sentenceRuby = const <FushiRubySpan>[];
    _sectionIndex = null;
    _resetImages();
  }

  /// 正文 tap 查词 / 原生选区解析 / 移动端拖选 payload 的唯一写点：一次写齐句偏移、
  /// 音频坐标选区、学习单位坐标的选区 / 句范围与所属章号 [sectionIndex]，并清空上一次
  /// 选区抽出的插图（原生选区路径随后经 [adoptImages] 重新写入）。
  void adoptSelectionData(
    ReaderSelectionData data, {
    required int sectionIndex,
    LyricsCueSelection? lyricsSelection,
  }) {
    _lyricsSelection = lyricsSelection;
    _sentenceOffset = data.sentenceOffset;
    _rubySentence = data.sentence;
    _sentenceRuby = data.sentenceRubySpans;
    _adoptMatchable(data);
    _selectionRange =
        (data.normalizedOffset != null && data.normalizedLength != null)
        ? (
            offset: data.normalizedOffset!,
            length: data.normalizedLength!,
            text: data.text,
          )
        : null;
    _sentenceRange =
        (data.sentenceNormalizedOffset != null &&
            data.sentenceNormalizedLength != null)
        ? (
            offset: data.sentenceNormalizedOffset!,
            length: data.sentenceNormalizedLength!,
          )
        : null;
    _sectionIndex = sectionIndex;
    _resetImages();
  }

  /// 歌词点词的同步段：句偏移与音频坐标取 payload，学习单位范围与章号先清空（歌词文档
  /// 不带学习单位坐标，要等 cue 上下文解出 fragment 再经 [adoptLyricsFragment] 补上）。
  /// 歌词点词不带插图：上一次正文原生选区抽出的图不属于这次查词。
  void adoptLyricsTap(ReaderSelectionData data) {
    _lyricsSelection = null;
    _sentenceOffset = data.sentenceOffset;
    _rubySentence = data.sentence;
    _sentenceRuby = data.sentenceRubySpans;
    _adoptMatchable(data);
    _selectionRange = null;
    _sentenceRange = null;
    _sectionIndex = null;
    _resetImages();
  }

  /// 歌词点词解出 cue fragment 之后：音频坐标改用 fragment 的区间 [audioSpan]，学习
  /// 单位范围取 [studySpan]（换算不出为 null），章号取 fragment 的 [sectionIndex]。
  void adoptLyricsFragment({
    required ({int offset, int length}) audioSpan,
    required String text,
    required ({int offset, int length})? studySpan,
    required int sectionIndex,
  }) {
    _matchableSelectionRange = (
      offset: audioSpan.offset,
      length: audioSpan.length,
      text: text,
    );
    _matchableSentenceRange = audioSpan;
    _selectionRange = studySpan == null
        ? null
        : (offset: studySpan.offset, length: studySpan.length, text: text);
    _sentenceRange = studySpan;
    _sectionIndex = sectionIndex;
  }

  void _adoptMatchable(ReaderSelectionData data) {
    _matchableSelectionRange =
        data.matchableOffset != null && data.matchableLength != null
        ? (
            offset: data.matchableOffset!,
            length: data.matchableLength!,
            text: data.text,
          )
        : null;
    _matchableSentenceRange =
        data.sentenceMatchableOffset != null &&
            data.sentenceMatchableLength != null
        ? (
            offset: data.sentenceMatchableOffset!,
            length: data.sentenceMatchableLength!,
          )
        : null;
  }

  /// 当前这次选区的插图令牌。抽图是异步的（eval + 读文件 + 降采样），发起前取令牌，
  /// 抽完经 [adoptImages] 交回：期间选区被重写或清空（换了令牌）就丢弃结果，否则抽图
  /// 期间的点词 / 关弹窗刚清掉的图会被旧选区的结果盖回来。
  Object get imagesOwner => _imagesOwner;

  /// 抽图结果写回；[owner] 已不是当前令牌时丢弃，返回是否写入。
  bool adoptImages(Object owner, ReaderSelectionImages images) {
    if (!identical(owner, _imagesOwner)) return false;
    _images = images;
    return true;
  }

  void _resetImages() {
    _imagesOwner = Object();
    _images = const <({int normOffset, Uint8List bytes})>[];
  }

  // ── 移动端选区操作条（BUG-1236）────────────────────────────────────

  OverlayEntry? _actionBarEntry;
  ReaderMenuSelection? _actionBarData;

  /// 操作条当前展示的选区；没有操作条时为 null。
  ReaderMenuSelection? get actionBarSelection => _actionBarData;

  /// 展示（或原地刷新）选区操作条。必须是非模态 OverlayEntry：showMenu 会 push 带全屏
  /// ModalBarrier 的 PopupRoute，菜单在场时 WebView 里的选区手柄收不到触摸。
  /// [selection] 与正文位置一并更新；[overlay] 只在第一次插入时求值。
  void showActionBar(
    ReaderMenuSelection selection, {
    required OverlayState? Function() overlay,
    required WidgetBuilder builder,
  }) {
    _actionBarData = selection;
    final OverlayEntry? existing = _actionBarEntry;
    if (existing != null) {
      existing.markNeedsBuild();
      return;
    }
    final OverlayState? target = overlay();
    if (target == null) return;
    final OverlayEntry entry = OverlayEntry(builder: builder);
    _actionBarEntry = entry;
    target.insert(entry);
  }

  /// 用户点了操作条上的动作：取出选区与章号快照并撤掉操作条；没有选区时返回 null、
  /// 什么都不动。
  ReaderMenuSelection? takeActionBar() {
    final ReaderMenuSelection? selection = _actionBarData;
    if (selection == null) return null;
    removeActionBar();
    return selection;
  }

  /// 撤掉操作条（幂等）。
  void removeActionBar() {
    _actionBarEntry
      ?..remove()
      ..dispose();
    _actionBarEntry = null;
    _actionBarData = null;
  }

  // ── Windows 文字右键菜单（TODO-954）────────────────────────────────

  bool _textContextMenuActive = false;

  /// 右键菜单的单飞门：onSecondaryTapDown 不 await 菜单 Future，必须在第一个 JS await
  /// 之前占住，连点右键才不会叠出多个 PopupMenuRoute。已有菜单在途返回 false。
  bool beginTextContextMenu() {
    if (_textContextMenuActive) return false;
    _textContextMenuActive = true;
    return true;
  }

  /// 菜单流程结束（finally 里调）。
  void endTextContextMenu() => _textContextMenuActive = false;

  // ── 宿主侧悬停查词（BUG-2508）──────────────────────────────────────

  /// 宿主腿的门控 + 8px 节流，barrier 与正文 WebView 两个入口共用一把锚，同一位置不会
  /// 被两处各查一次。
  final ReaderHostHoverLookupGate _hoverGate = ReaderHostHoverLookupGate();
  Offset? _lastHoverLocal;

  /// 最后一次落在正文 WebView 盒内的指针位置（WebView 局部 == CSS 视口坐标）。
  /// 由正文 [MouseRegion] 与 dismiss barrier 两个 hover 入口共同维护（[noteHover]）；
  /// 指针真离开正文（含从 barrier 移进弹窗）时 [clearHover]。滚动 / 翻页 / 关弹窗时鼠标没动，
  /// 位置留着，只 [resetHoverAnchor]。Shift 按下沿用它在**静止光标**处直接查词（BUG-880
  /// 视频页同款：hover 只在移动时派发，停着按 Shift 没有事件）。
  Offset? get lastHoverLocal => _lastHoverLocal;

  /// 记下 hover 落点（不判门控）。
  void noteHover(Offset local) => _lastHoverLocal = local;

  /// 宿主腿落点：门开且越过节流阈值才返回 true（并推进锚点）。
  bool shouldHostHoverLookup(
    Offset local, {
    required bool shiftPressed,
    required bool hoverAutoLookup,
  }) => _hoverGate.shouldLookup(
    local,
    shiftPressed: shiftPressed,
    hoverAutoLookup: hoverAutoLookup,
  );

  /// 指针离开正文：清掉最后位置并复位节流锚，下次进入即触发。
  void clearHover() {
    _lastHoverLocal = null;
    _hoverGate.reset();
  }

  /// 鼠标没动、下面的内容换了（滚动 / 翻页 / 换章）或弹窗关了：只复位去重锚，同一点上再按
  /// 查词键会重查；鼠标位置不变。
  void resetHoverAnchor() => _hoverGate.reset();

  /// 查词修饰键按下瞬间在最后指针位置直接查词：返回该位置并同步推进节流锚（紧随的
  /// 微小抖动与同一位置重复按 / 连按不再重复查）；没有记录的位置或当前位置已查过返 null。
  Offset? takeShiftLookupPoint() {
    final Offset? local = _lastHoverLocal;
    if (local == null) return null;
    if (!_hoverGate.shouldLookup(
      local,
      shiftPressed: true,
      hoverAutoLookup: false,
    )) {
      return null;
    }
    return local;
  }

  // ── 滚动关弹窗的指针跟随 ───────────────────────────────────────────

  int? _scrollDismissPointer;
  Offset _scrollDismissPending = Offset.zero;
  bool _scrollDismissFlushing = false;

  /// barrier 沿轴拖动认领了 [pointer]（弹窗随即关闭、barrier 卸载）：之后这根手指的
  /// 移动经 [PointerRouter] 继续转给正文，直到抬起 / 取消；首段位移 [delta] 立即转发。
  void followScrollDismissPointer(int pointer, Offset delta) {
    stopFollowingScrollDismissPointer();
    _scrollDismissPointer = pointer;
    GestureBinding.instance.pointerRouter.addRoute(
      pointer,
      _onScrollDismissFollowEvent,
    );
    _queueScrollDismissForward(delta);
  }

  /// 停止跟随（幂等）。
  void stopFollowingScrollDismissPointer() {
    final int? pointer = _scrollDismissPointer;
    if (pointer == null) return;
    _scrollDismissPointer = null;
    GestureBinding.instance.pointerRouter.removeRoute(
      pointer,
      _onScrollDismissFollowEvent,
    );
  }

  void _onScrollDismissFollowEvent(PointerEvent event) {
    if (event is PointerMoveEvent) {
      _queueScrollDismissForward(event.delta);
    } else if (event is PointerPanZoomUpdateEvent) {
      _queueScrollDismissForward(event.panDelta);
    } else if (event is PointerUpEvent ||
        event is PointerCancelEvent ||
        event is PointerPanZoomEndEvent) {
      stopFollowingScrollDismissPointer();
    }
  }

  /// 上一段转发未返回前的位移合并成一次，避免每个指针事件各发一次 evaluateJavascript。
  void _queueScrollDismissForward(Offset fingerDelta) {
    _scrollDismissPending += fingerDelta;
    if (_scrollDismissFlushing) return;
    unawaited(_flushScrollDismissForward());
  }

  Future<void> _flushScrollDismissForward() async {
    _scrollDismissFlushing = true;
    try {
      while (_isMounted() && _scrollDismissPending != Offset.zero) {
        final Offset d = _scrollDismissPending;
        _scrollDismissPending = Offset.zero;
        await _forwardScroll(d);
      }
    } finally {
      _scrollDismissFlushing = false;
      _scrollDismissPending = Offset.zero;
    }
  }

  // ── WebView 菜单点即关 ─────────────────────────────────────────────

  /// 正文 / 歌词两个 WebView 上方的菜单（文本右键菜单、歌词顶栏「⋯」）点 WebView
  /// 即关（[WebViewMenuDismissBridge]，macOS 上平台视图吞点击）。
  final WebViewMenuDismissBridge menuDismiss = WebViewMenuDismissBridge();

  /// 关书：撤掉操作条、停止指针跟随、脱开菜单桥。
  void dispose() {
    removeActionBar();
    stopFollowingScrollDismissPointer();
    menuDismiss.detach();
  }
}
