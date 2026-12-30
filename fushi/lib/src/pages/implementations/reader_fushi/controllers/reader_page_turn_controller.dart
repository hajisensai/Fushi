import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:fushi/src/reader/page_curl/page_curl.dart';
import 'package:fushi/src/reader/reader_pagination_scripts.dart';

/// 小说阅读器「翻页输入与动画」子域（G6 从阅读器 State 拆出）。
///
/// 持有翻页这件事跨输入源、跨章节导航存活的全部页面侧状态；页面（chrome / webview /
/// navigation / caret / page_curl 各 part）只做编排（真正翻页、跨章、截图、驱动卷页）：
///
/// - **输入节流**（TODO-737）：滚轮 / 音量键翻页 / 连续滚轮跨章共用的翻页节流时间戳
///   （[acceptPageTurnInput]，唯一真相源）与音量键句子导航自带的节流
///   （[acceptVolumeSentenceStep]，HBK-AUDIT-120），都是「读 throttleMs 即生效、无残留
///   timer」的时间戳语义；横向触控板惯性聚合闸（[wheelGate]，BUG-1342 / BUG-1745）。
/// - **在飞翻页意图队列**（BUG-2424）：换章加载 / 恢复在飞期间到达的翻页输入存成意图
///   （[enqueue]），content-ready 之后重放（[takeQueued]，防重入闸 [beginReplay] /
///   [endReplay]）。
/// - **导航来源与跨章收尾**：本次导航是否由翻页触发（[markPageTurnNavigation]），
///   [beginNavigation] 一次消费它——非翻页导航作废积压意图、翻页跨章挂起正文淡入
///   （[chapterFadeInPending]）与墨水屏计页（[takeEinkTurnPending]）；阅读方向
///   （[advanceDirection]，两路预热按它走）。
/// - **翻页动画开关**：上次看到的 `_pageTurnMotionEnabled`（[adoptPageTurnMotion]）。
/// - **连续模式跨章快照**（BUG-2015）：截图在途闸（[beginSnapshotCapture]）与旧视口快照
///   （[transitionSnapshot]，换下 / 丢弃时一律 evict）。
/// - **手柄 A 长按**（caret 激活 / 长按）：500ms 计时与「长按已触发」旗。
/// - **仿真翻页**（卷页）：首次用到时创建的 [curl]、覆盖层量视口用的 [curlOverlayKey]
///   与当前这次 JS 转发的卷页手势（[curlDrag]）。
///
/// 三种 view mode 共用节流 / 队列 / 导航来源（mode 差异在页面的 `_paginate` 与 JS 引擎
/// 里）；卷页只在 paginated 下启用（判据在页面 `_pageCurlEnabled`），跨章快照只在
/// continuous 下截取（判据在页面 `_prepareContinuousChapterTransition`）。
final class ReaderPageTurnController {
  /// [now] 是节流用的时钟（默认墙钟）。
  ReaderPageTurnController({
    required PageCurlController Function() createCurl,
    DateTime Function() now = DateTime.now,
  }) : _createCurl = createCurl,
       _now = now;

  final PageCurlController Function() _createCurl;
  final DateTime Function() _now;

  // ── 输入节流 ─────────────────────────────────────────────────────

  DateTime? _lastPageTurnInputAt;
  DateTime? _lastVolumeSentenceStepAt;

  /// BUG-1342：macOS 横向触控板的一次物理滑动会产生持续 1s+ 的 wheel tick。此 gate
  /// 跨 WebView 文档 / 章节导航持续存在，把一次惯性流聚合成一次翻页（BUG-1745：判据是
  /// 输入设备而不是轴，纵向触摸板双指滑同样聚合；鼠标滚轮不经它）。
  final ReaderWheelGestureGate wheelGate = ReaderWheelGestureGate();

  /// TODO-737：翻页输入节流闸门（滚轮翻页 / 音量键翻页 / 连续滚轮跨章共用这一个时间戳）。
  ///
  /// [throttleMs] `<= 0` 不节流、也不 stamp（键盘 / 手柄 / 积压重放）。距上一次被接受的
  /// 输入不足 [throttleMs] 返回 false（丢弃）；否则这一次输入被**接受**、占掉一个翻页
  /// 配额，此刻就 stamp——哪怕它接着要进队列等重放（BUG-2424：不 stamp 的话，加载期内
  /// 的每一个 tick 都会被接受入队，落定后一次性连翻）。
  bool acceptPageTurnInput(int throttleMs) {
    if (throttleMs <= 0) return true;
    final DateTime now = _now();
    final DateTime? last = _lastPageTurnInputAt;
    if (last != null && now.difference(last).inMilliseconds < throttleMs) {
      return false;
    }
    _lastPageTurnInputAt = now;
    return true;
  }

  /// 音量键句子导航分支自带的节流（HBK-AUDIT-120 的时间戳语义，与翻页节流不混）。
  /// [speedMs] `<= 0` 关闭节流；被接受时 stamp。
  bool acceptVolumeSentenceStep(int speedMs) {
    if (speedMs <= 0) return true;
    final DateTime now = _now();
    final DateTime? last = _lastVolumeSentenceStepAt;
    if (last != null && now.difference(last).inMilliseconds < speedMs) {
      return false;
    }
    _lastVolumeSentenceStepAt = now;
    return true;
  }

  // ── 在飞翻页意图队列 ─────────────────────────────────────────────

  /// BUG-2424：存的是「翻页意图」而非「跨章意图」，重放走完整 `_paginate`，故刚落地新章
  /// 的章首插图页会被正常翻过去而不是被越过。
  final ReaderPageTurnQueue _queue = ReaderPageTurnQueue();
  bool _replaying = false;

  /// 换章加载 / 恢复在飞期间到达的翻页输入：存下意图，等 content-ready 后重放。
  void enqueue(ReaderNavigationDirection direction) => _queue.push(direction);

  /// 取出一条积压意图（没有返回 null）。
  ReaderNavigationDirection? takeQueued() => _queue.consume();

  /// 重放的重入闸：重放在 await 翻页期间可能被另一个 content-ready 完成点再次调用，两个
  /// 循环同时消费同一个队列会让意图乱序落到不同章上。已在重放返回 false。
  bool beginReplay() {
    if (_replaying) return false;
    _replaying = true;
    return true;
  }

  /// 放开重放闸（重放的 finally 里调）。
  void endReplay() => _replaying = false;

  // ── 导航来源与跨章收尾 ───────────────────────────────────────────

  bool _navigationFromPageTurn = false;
  bool _einkTurnPending = false;
  bool _chapterFadeInPending = false;
  int _advanceDirection = 1;

  /// TODO-perf（跨章·图片）阅读方向（PR#469 审查）：+1 / -1。预热必须跟着用户读的方向
  /// 走，写死 `+1` 会在倒着翻章时预热**刚离开的那一章**。由 [beginNavigation] /
  /// [enterSeamlessSection] 按目标章与当前章的相对位置更新；同章重恢复不改方向。
  int get advanceDirection => _advanceDirection;

  /// BUG-2424：下一次导航由翻页（`_handlePageTurnLimit`）触发。[beginNavigation] 消费并
  /// 复位。
  void markPageTurnNavigation() => _navigationFromPageTurn = true;

  /// 一次导航开始（`_beginNavigation`，所有导航都经过它）：
  ///
  /// - 换章时采样阅读方向（同章重恢复——换字号 / 重排版 / 保不动点——不改方向）；
  /// - 非翻页导航（目录 / 书签 / 搜索 / 内链跳转）作废积压的翻页意图——用户已显式换了
  ///   目的地；翻页触发的导航必须**保留**队列（排队正发生在它开启的在飞窗口里）；
  /// - 翻页跨章：落定后正文整体淡入（[chapterFadeInEnabled] = 翻页模式 + 有翻页动画，
  ///   `readerChapterFadeInEnabled`；只在翻页触发的导航上求值，它要读页面的 context），
  ///   墨水屏等新章恢复完才计这一页；
  /// - 「由翻页触发」消费一次即复位（下一次导航默认按非翻页处理）。
  void beginNavigation({
    required int fromChapter,
    required int toChapter,
    required bool Function() chapterFadeInEnabled,
  }) {
    if (toChapter != fromChapter) {
      _advanceDirection = toChapter > fromChapter ? 1 : -1;
    }
    final bool fromPageTurn = _navigationFromPageTurn;
    _navigationFromPageTurn = false;
    if (!fromPageTurn) _queue.clear();
    _chapterFadeInPending = fromPageTurn && chapterFadeInEnabled();
    _einkTurnPending = fromPageTurn;
  }

  /// 连续模式无缝换章（文档内晋升到相邻章，不经 `_beginNavigation`）：采样阅读方向，
  /// 积压意图作废（它们描述的边界已经不存在）。
  void enterSeamlessSection({
    required int fromChapter,
    required int toChapter,
  }) {
    _advanceDirection = toChapter > fromChapter ? 1 : -1;
    _queue.clear();
  }

  /// 墨水屏「每 N 页全刷」：翻页触发的跨章要等新章恢复完（正文画上屏）才计这一页。
  /// 返回本次恢复是否要计页，并清掉挂起旗。
  bool takeEinkTurnPending() {
    final bool pending = _einkTurnPending;
    _einkTurnPending = false;
    return pending;
  }

  /// 翻页动画（跨章）：本次导航落定后正文是否整体淡入。
  bool get chapterFadeInPending => _chapterFadeInPending;

  /// 淡入结束（`AnimatedOpacity.onEnd`）。
  void endChapterFadeIn() => _chapterFadeInPending = false;

  /// 换章遮罩没有淡出时长（墨水屏 / 减弱动态效果）：内容就绪即收尾，不等 `onEnd`——
  /// 零时长的 `onEnd` 在构建途中同步触发，那时不能再标脏页面。
  void finishChapterTransitionWithoutFade() {
    endChapterFadeIn();
    discardTransitionSnapshot();
  }

  // ── 翻页动画开关 ─────────────────────────────────────────────────

  bool? _pageTurnMotion;

  /// 记下本帧的翻页动画开关（系统「减弱动态效果」/ 墨水屏会把效果降级成「无」），返回
  /// 是否要热下发：首次只记录（install 时的完整配置已带当前值），之后变了才返回 true。
  bool adoptPageTurnMotion(bool enabled) {
    final bool? previous = _pageTurnMotion;
    _pageTurnMotion = enabled;
    return previous != null && previous != enabled;
  }

  // ── 连续模式跨章快照（BUG-2015） ─────────────────────────────────

  MemoryImage? _snapshot;
  bool _snapshotCaptureInFlight = false;

  /// 连续模式跨章前捕获的旧视口：加载期间继续展示，目标章就绪后淡出。只跨一次章节
  /// 导航存活；不用于分页 / 手动跳转，也不落盘。
  MemoryImage? get transitionSnapshot => _snapshot;

  /// 截图在途闸：已有截图在途返回 false（这次跨章不进行）。
  bool beginSnapshotCapture() {
    if (_snapshotCaptureInFlight) return false;
    _snapshotCaptureInFlight = true;
    return true;
  }

  /// 放开截图在途闸（截图的 finally 里调）。
  void endSnapshotCapture() => _snapshotCaptureInFlight = false;

  /// 换上新快照，旧的 evict。
  void adoptTransitionSnapshot(MemoryImage snapshot) {
    final MemoryImage? previous = _snapshot;
    _snapshot = snapshot;
    if (previous != null && !identical(previous, snapshot)) {
      unawaited(previous.evict());
    }
  }

  /// 丢掉当前快照并 evict（淡出结束 / 拿到快照却没进导航 / 页面销毁）。
  void discardTransitionSnapshot() {
    final MemoryImage? snapshot = _snapshot;
    _snapshot = null;
    if (snapshot != null) unawaited(snapshot.evict());
  }

  // ── 手柄 A 长按 ─────────────────────────────────────────────────

  Timer? _gamepadAHoldTimer;
  bool _gamepadALongFired = false;

  /// 一次在这里按下的 A 还没收尾（计时中 / 长按已触发）：即使光标中途离开，它的
  /// repeat / release 也归这里处理。
  bool get gamepadAPressInFlight =>
      _gamepadAHoldTimer != null || _gamepadALongFired;

  /// A 按下：500ms 后算长按，置「长按已触发」并调 [onLongPress]。计时已在跑（重复的
  /// KeyDown）时什么都不做。
  void beginGamepadAHold(VoidCallback onLongPress) {
    if (_gamepadAHoldTimer != null) return;
    _gamepadALongFired = false;
    _gamepadAHoldTimer = Timer(const Duration(milliseconds: 500), () {
      _gamepadAHoldTimer = null;
      _gamepadALongFired = true;
      onLongPress();
    });
  }

  /// A 松开：返回这次是否已按长按处理过，并复位。
  bool endGamepadAHold() {
    final bool longFired = _gamepadALongFired;
    clearGamepadAHold();
    return longFired;
  }

  /// 取消长按计时并复位（松开 / 页面销毁）。
  void clearGamepadAHold() {
    _gamepadAHoldTimer?.cancel();
    _gamepadAHoldTimer = null;
    _gamepadALongFired = false;
  }

  // ── 仿真翻页（卷页） ─────────────────────────────────────────────

  PageCurlController? _curl;
  PageCurlDrag? _curlDrag;

  /// 卷页覆盖层的 key：按它量视口尺寸（[curlSize]）。
  final GlobalKey curlOverlayKey = GlobalKey(
    debugLabel: 'reader_page_curl_overlay',
  );

  /// 卷页控制器：首次用到时创建。
  PageCurlController get curl => _curl ??= _createCurl();

  /// 卷页覆盖层此刻的尺寸（还没布局为 [Size.zero]）。
  Size get curlSize {
    final RenderObject? box = curlOverlayKey.currentContext?.findRenderObject();
    if (box is RenderBox && box.hasSize) return box.size;
    return Size.zero;
  }

  /// 当前这次 JS 转发的卷页手势（`onPageCurlDrag` start → end / cancel）。
  PageCurlDrag? get curlDrag => _curlDrag;

  /// 新手势开始：上一次手势的 end / cancel 丢了也不让它继续占着会话。
  void cancelCurlDrag() {
    _curlDrag?.cancel();
    _curlDrag = null;
  }

  /// 记下新手势的句柄（之后的 move / end / cancel 只交给它）。
  void adoptCurlDrag(PageCurlDrag drag) => _curlDrag = drag;

  /// 手势收尾（end / cancel）：交出句柄并清掉。
  PageCurlDrag? takeCurlDrag() {
    final PageCurlDrag? drag = _curlDrag;
    _curlDrag = null;
    return drag;
  }

  /// 页面销毁：丢手势、释放卷页、取消手柄长按计时、evict 跨章快照。
  void dispose() {
    _curlDrag = null;
    _curl?.dispose();
    _curl = null;
    clearGamepadAHold();
    discardTransitionSnapshot();
  }
}
