/// 漫画阅读器的卷页翻页（L4 拆漫画页 State 第三轮）。
///
/// 原先是 `manga_fushi/page_curl.part.dart` 里的 `_MangaPageCurlHost` 与
/// `_MangaPageCurl` 扩展，加 State 上的 `_pageCurl` / `_pageCurlDrag` /
/// `_pageCurlOverlayKey` 三个字段；现整块收进 [MangaPageCurlController]，它自己就是
/// [PageCurlHost]：预览 = JS 只把 strip 瞬时挪到相邻跨页（`__mangaCurlPreview`，不碰
/// CURRENT 与翻页副作用），提交 = 导航器推进当前跨页 + OCR + 进度
/// （[MangaReaderNavigator.commitSpread]）。几何与动画在 `reader/page_curl/page_curl.dart`。
library;

import 'dart:ui' as ui show Image;

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_swipe_thresholds.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_navigator.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_settings_controller.dart';
import 'package:fushi/src/reader/page_curl/page_curl.dart';
import 'package:fushi/src/reader/page_turn_animation.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:material_ui/material_ui.dart';

/// 卷页控制器向页面要的东西：当前 WebView 控制器、页面还在不在，以及手势开始时
/// 把焦点收回正文。
abstract interface class MangaPageCurlHost {
  /// 页面还挂着（`State.mounted`）。
  bool get curlHostAlive;

  /// 当前 WebView 控制器（未建 / 已释放时为 null）。
  InAppWebViewController? get curlHostWebView;

  /// 卷页手势开始：焦点收回正文（[FocusReclaimCause.gesture]）。
  void curlHostReclaimFocusForGesture();
}

/// 卷页翻页：首次用到时建 [PageCurlController]，覆盖层按 [_overlayKey] 量视口尺寸。
class MangaPageCurlController implements PageCurlHost {
  MangaPageCurlController({
    required MangaPageCurlHost host,
    required MangaReaderNavigator navigator,
    required MangaReaderSettingsController settings,
  }) : _host = host,
       _nav = navigator,
       _settings = settings;

  final MangaPageCurlHost _host;
  final MangaReaderNavigator _nav;
  final MangaReaderSettingsController _settings;

  PageCurlController? _curl;

  /// 当前这次 JS 转发的卷页手势（`onPageCurlDrag` start → end / cancel）。
  PageCurlDrag? _drag;
  final GlobalKey _overlayKey = GlobalKey(
    debugLabel: 'manga_page_curl_overlay',
  );

  /// 预览的目标跨页（没有预览时为 null）。
  int? _previewTarget;

  void dispose() {
    _drag = null;
    _curl?.dispose();
    _curl = null;
  }

  /// 当前是否用卷页：分页模式（条漫没有页可翻）且实际效果为卷页（墨水屏 / 减弱
  /// 动态效果已在 [MangaReaderSettingsController.effectivePageAnimation] 降级）。
  bool get enabled =>
      !_nav.mode.isContinuous &&
      _settings.effectivePageAnimation == PageTurnAnimation.curl;

  /// 右开（日漫默认）：书脊在右，卷页整体镜像。
  bool get _mirror => _settings.spreadDirection == 'rtl';

  PageCurlController _ensure() {
    return _curl ??= PageCurlController(
      host: this,
      duration: () => _settings.pageAnimationSpeed.curlDuration,
      // 漫画自己的「滑动翻页灵敏度」（R721ZgWVSB），与手势 JS 同一份阈值。
      commitThresholds: () {
        final MangaSwipeThresholds t = mangaSwipeThresholds(
          _settings.swipeSensitivity,
        );
        return (
          commitFraction: t.followCommitFraction,
          flingVelocity: t.followFlingVelocity,
        );
      },
    );
  }

  Size get _size {
    final RenderObject? box = _overlayKey.currentContext?.findRenderObject();
    if (box is RenderBox && box.hasSize) return box.size;
    return Size.zero;
  }

  /// 点按 / 按键 / 滚轮翻页的卷页入口（翻页队列里的一步，
  /// [MangaReaderNavigator.applyTurnStepStages] 已确认相邻跨页存在）。
  Future<void> turn({required bool forward}) {
    return _ensure().turn(size: _size, forward: forward, mirror: _mirror);
  }

  /// JS 手势转发的卷页跟手（`onPageCurlDrag`）：phase, x, y, vx, startX, startY，
  /// 全是视口比例（vx 为每毫秒的视口宽比例）。
  ///
  /// JS 发出 'start' 后就吞掉了 onMangaTurn，所以每一次 start 都要接住：卷页不可用 /
  /// 窗口重载 / 换章中 / 已有卷页会话时句柄按普通滑动处理（松手经 [swipeTurn] 走
  /// [MangaReaderNavigator.turn] 入队），后续事件只交给它。
  void onDrag(List<dynamic> args) {
    if (args.isEmpty) return;
    final String phase = args[0] as String;
    double arg(int i) =>
        i < args.length && args[i] is num ? (args[i] as num).toDouble() : 0;
    final Size size = _size;
    final Offset position = Offset(arg(1) * size.width, arg(2) * size.height);
    switch (phase) {
      case 'start':
        _host.curlHostReclaimFocusForGesture();
        // 上一次手势的 end / cancel 丢了：不让它继续占着会话。
        _drag?.cancel();
        final Offset start = Offset(arg(4) * size.width, arg(5) * size.height);
        // 页序语义：从左往右读时往左拖 = 下一页；右开时相反（与 JS 的
        // `swipeRight === IS_RTL` 同一镜像）。
        final bool leftIsNext = !_mirror;
        final bool movedLeft = position.dx < start.dx;
        final PageCurlDrag drag = _ensure().dragStart(
          position: start,
          size: size,
          forward: movedLeft == leftIsNext,
          mirror: _mirror,
          allowCurl: enabled,
        );
        _drag = drag;
        drag.update(position);
      case 'move':
        _drag?.update(position);
      case 'end':
        final PageCurlDrag? drag = _drag;
        _drag = null;
        drag?.end(position, arg(3) * size.width);
      case 'cancel':
        final PageCurlDrag? drag = _drag;
        _drag = null;
        drag?.cancel();
    }
  }

  /// 卷页覆盖层（与 WebView 同框，不吃指针）。
  Widget buildOverlay() {
    return PageCurlOverlay(
      key: _overlayKey,
      controller: _ensure(),
      // 漫画纸张是白纸：纸背面不跟阅读器底色（深色底下卷起来仍是纸）。
      paperColor: const Color(0xFFF7F5F0),
    );
  }

  // ── PageCurlHost ─────────────────────────────────────────────────────

  @override
  bool get canCurl =>
      _nav.spreads.isNotEmpty &&
      !_nav.window.navigating &&
      !_nav.switchingChapter;

  @override
  Future<ui.Image?> capturePage() =>
      capturePageCurlWebView(_host.curlHostWebView);

  /// 正在显示的跨页（往回翻时是预览中的上一跨页）的页图：只卷页图，黑边不卷。
  /// 双页（两张页图并排）时只翻外侧那一页，靠里那页是对面页。
  @override
  Future<PageCurlPaper?> paperRect() async {
    final InAppWebViewController? controller = _host.curlHostWebView;
    final Size size = _size;
    if (controller == null || size.isEmpty) return null;
    final int spread = _previewTarget ?? _nav.currentSpread;
    final Object? raw = await controller.evaluateJavascript(
      source: mangaCurlPaperRectInvocation(spread),
    );
    return mangaCurlPaperFrom(raw, size, mirror: _mirror);
  }

  @override
  Future<bool> previewNeighbour({required bool forward}) async {
    if (_nav.spreads.isEmpty ||
        _nav.window.navigating ||
        _nav.switchingChapter) {
      return false;
    }
    final int from = _nav.currentSpread;
    final int target = (from + (forward ? 1 : -1))
        .clamp(0, _nav.spreads.length - 1)
        .toInt();
    // 到章首 / 章末：不卷页，交回普通翻页（换章）。
    if (target == from) return false;
    final InAppWebViewController? controller = _host.curlHostWebView;
    if (controller == null) return false;
    try {
      // 只挪 strip 的像素位置：不改 CURRENT / PAGE_HALF，不跑任何翻页副作用
      // （TURN_SERIAL / 重试失败页 / 闪屏 / 换页复位缩放）——那些只在提交时由
      // [MangaReaderNavigator.commitSpread] 的 `__mangaApplyTranslate` 跑一次。目标
      // 跨页不在已加载窗口里时返回 false，交回普通翻页（重载窗口）。
      final Object? placed = await controller.evaluateJavascript(
        source: mangaCurlPreviewInvocation(target),
      );
      if (placed != true) return false;
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaPageCurl.preview', e, stack);
      return false;
    }
    _previewTarget = target;
    return true;
  }

  @override
  Future<void> revertPreview() async {
    if (_previewTarget == null) return;
    _previewTarget = null;
    try {
      await _host.curlHostWebView?.evaluateJavascript(
        source: kMangaCurlRevertInvocation,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaPageCurl.revert', e, stack);
    }
  }

  @override
  Future<void> commitTurn({required bool forward}) async {
    final int? target = _previewTarget;
    _previewTarget = null;
    if (target == null || !_host.curlHostAlive) return;
    await _nav.commitSpread(target);
  }

  @override
  Future<void> fallbackTurn({required bool forward}) async {
    if (!_host.curlHostAlive) return;
    await _nav.applyTurnStepStages(forward ? 1 : -1, allowCurl: false);
  }

  /// 与 onMangaTurn 同一个入口 [MangaReaderNavigator.turn]：进翻页队列串行，窗口
  /// 重载期间排队，换章装载期间按 BUG-3221 丢弃——与不开卷页时一致。
  @override
  Future<void> swipeTurn({required bool forward}) async {
    if (!_host.curlHostAlive) return;
    await _nav.turn(forward ? 'next' : 'prev');
  }

  @override
  Future<void> waitForPaint() =>
      waitPageCurlWebViewPaint(_host.curlHostWebView);
}

/// 卷页预览：strip 瞬时挪到目标跨页、不记任何翻页账（返回 true = 已落位）。
String mangaCurlPreviewInvocation(int target) =>
    '!!(window.__mangaCurlPreview && window.__mangaCurlPreview($target));';

/// 卷页纸面：跨页 [spread] 里每张页图在视口里的矩形（视口比例 `[[l, t, r, b], ...]`，
/// 从左到右）或 null。
String mangaCurlPaperRectInvocation(int spread) =>
    '(window.__mangaCurlPaperRect ? window.__mangaCurlPaperRect($spread) : null);';

/// 把 [mangaCurlPaperRectInvocation] 的返回值换算成卷页纸面；形状不对返回 null
/// （卷页退回整个视口当纸面）。
///
/// - 一张页图（单页 / 宽页独占）：纸就是它。
/// - 两张并排（双页）：外侧那张是纸、靠里那张是对面页——从左往右读外侧是右页，
///   右开（[mirror]）外侧是左页。
PageCurlPaper? mangaCurlPaperFrom(
  Object? raw,
  Size size, {
  required bool mirror,
}) {
  if (raw is! List || raw.isEmpty || raw.length > 2) return null;
  final List<Rect> rects = <Rect>[];
  for (final Object? e in raw) {
    final Rect? rect = mangaCurlRectFrom(e, size);
    if (rect == null) return null;
    rects.add(rect);
  }
  if (rects.length == 1) return PageCurlPaper(rects.single);
  rects.sort((Rect a, Rect b) => a.left.compareTo(b.left));
  final Rect left = rects.first;
  final Rect right = rects.last;
  return mirror
      ? PageCurlPaper(left, facing: right)
      : PageCurlPaper(right, facing: left);
}

/// 一个视口比例 `[l, t, r, b]` 换算成覆盖层坐标；形状不对 / 为空返回 null。
Rect? mangaCurlRectFrom(Object? raw, Size size) {
  if (raw is! List || raw.length != 4) return null;
  final List<double> v = <double>[];
  for (final Object? e in raw) {
    if (e is! num || !e.isFinite) return null;
    v.add(e.toDouble());
  }
  final Rect rect = Rect.fromLTRB(
    v[0] * size.width,
    v[1] * size.height,
    v[2] * size.width,
    v[3] * size.height,
  );
  return rect.isEmpty ? null : rect;
}

/// 撤销卷页预览：strip 挪回 CURRENT。
const String kMangaCurlRevertInvocation =
    'window.__mangaCurlRevert && window.__mangaCurlRevert();';
