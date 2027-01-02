import 'dart:async';

import 'package:flutter/gestures.dart'
    show PointerEnterEvent, PointerEvent, PointerHoverEvent;

import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebViewController;
import 'package:fushi/src/media/manga/reader/page/manga_reader_input.dart'
    show mangaBarrierTapClosesPopup;
import 'package:fushi/src/reader/reader_host_hover_lookup.dart'
    show readerHostHoverPointInside;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:material_ui/material_ui.dart';

/// barrier 转发向页面要的东西：页面还在不在、当前 WebView 控制器、悬停查词的修饰键
/// 是否按住，以及「关掉查词弹窗栈」。
abstract interface class MangaBarrierHost {
  /// 页面还挂着（`State.mounted`）。
  bool get barrierHostAlive;

  /// 当前 WebView 控制器（未建 / 已释放时为 null）。
  InAppWebViewController? get barrierHostWebView;

  /// 本章生效的「悬停即查词」偏好（不必按修饰键）。
  bool get barrierHostLookupOnHover;

  /// 悬停查词的修饰键（`HoverLookupModifier`）此刻按着。
  bool get barrierHostHoverModifierPressed;

  /// 关掉整个查词弹窗栈（默认「点空白关栈」）。
  void barrierHostClearPopups();
}

/// 查词弹窗开着时，全屏 dismiss barrier 盖在 WebView 之上：把 barrier 上的点按 / 悬停
/// 换算成 WebView 局部（CSS）坐标转给覆盖层，让「点另一个字换词 / 按住修饰键悬停连查」
/// 与弹窗没开时一致（BUG-2553）。
///
/// barrier 收到的是**全局**指针坐标；WebView 在页面 Stack 里可能被 chrome / 安全区挤过，
/// 原点 ≠ barrier 原点，必须用 WebView 自己的 RenderBox 逆映。[hostKey] 挂在死亡守卫
/// （`WebViewDeathGuard`）的重建子树**外面**：GlobalKey 若挂在重建子树里，重建时元素
/// 会被 reparent 复用，WebView 就不是新的了。
class MangaBarrierForwarder {
  MangaBarrierForwarder({required MangaBarrierHost host}) : _host = host;

  final MangaBarrierHost _host;

  /// 挂在 WebView 宿主子树上的 key（页面 build 用它包 WebView）。
  final GlobalKey hostKey = GlobalKey(debugLabel: 'manga_webview_host');

  static const double _kHoverThresholdSq = 16;

  double _hoverLastDx = -1;
  double _hoverLastDy = -1;
  Offset? _lastHoverLocal;

  /// 最后一次落在正文 WebView 盒内的局部（CSS）坐标；由弹窗 barrier 与 macOS
  /// 正文 [MouseRegion] 共同维护，移出（含移进弹窗）/ 非 macOS 关弹窗时 [clearHover]；翻页 /
  /// macOS 关弹窗时鼠标没动，只 [resetHoverAnchor]。
  Offset? get lastHoverLocal => _lastHoverLocal;

  /// barrier 全局坐标 → WebView 局部（CSS）坐标；WebView 不在树上 / 未布局时返回
  /// null（调用方退回默认「点空白关栈」）。逻辑像素与 CSS 像素同尺度，不乘 DPR，
  /// 与阅读器 `onDismissBarrierTap` 同口径。
  RenderBox? get viewport {
    final RenderObject? obj = hostKey.currentContext?.findRenderObject();
    if (obj is! RenderBox || !obj.attached || !obj.hasSize) return null;
    return obj;
  }

  Offset? _webViewLocalFromGlobal(Offset globalPos) =>
      viewport?.globalToLocal(globalPos);

  /// 弹窗开着时点 barrier 不再一律清栈，而是把点击转发到覆盖层选字：
  ///   • 命中新字（'hit'）→ JS fire onTextSelected → `processMangaSelection` 里
  ///     `prunePopupStack(0)` 复用热槽无缝换词，与阅读器/fushi.moe 同交互；
  ///   • 再点同一个字（'same'，JS 已按开关语义清掉选区）或点空白（'miss'）→ 关栈。
  /// WebView 不可用时退回默认清栈（不应发生：barrier 在屏说明 WebView 也在树上）。
  void tap(Offset globalPos) {
    final Offset? local = _webViewLocalFromGlobal(globalPos);
    final InAppWebViewController? controller = _host.barrierHostWebView;
    if (local == null || controller == null) {
      _host.barrierHostClearPopups();
      return;
    }
    unawaited(_forwardTap(controller, local));
  }

  Future<void> _forwardTap(
    InAppWebViewController controller,
    Offset local,
  ) async {
    Object? raw;
    try {
      raw = await controller.evaluateJavascript(
        source:
            'window.__mangaBarrierTapAt ? '
            'window.__mangaBarrierTapAt(${local.dx}, ${local.dy}) : "miss"',
      );
    } catch (e, stack) {
      // 半销毁 WebView 上 evaluateJavascript 会抛（BUG-005 同根因）：按旧语义关栈。
      ErrorLogService.instance.log('MangaFushiPage.barrierTap', e, stack);
    }
    if (!_host.barrierHostAlive) return;
    if (mangaBarrierTapClosesPopup(raw)) _host.barrierHostClearPopups();
  }

  /// 鼠标没动、下面换了页，或弹窗关了：只复位去重锚，同一点上再按查词键会重查。
  void resetHoverAnchor() {
    _hoverLastDx = -1;
    _hoverLastDy = -1;
  }

  /// 鼠标离开正文（移进弹窗 / 移出窗口）/ 非宿主悬停平台关弹窗：清最后位置并复位去重锚。
  void clearHover() {
    _lastHoverLocal = null;
    resetHoverAnchor();
  }

  void _dispatchHoverAt(Offset local) {
    final InAppWebViewController? controller = _host.barrierHostWebView;
    if (controller == null) return;
    unawaited(
      controller
          .evaluateJavascript(
            source:
                'window.__mangaBarrierHoverAt && '
                'window.__mangaBarrierHoverAt(${local.dx}, ${local.dy});',
          )
          .catchError((Object e, StackTrace stack) {
            ErrorLogService.instance.log(
              'MangaFushiPage.barrierHover',
              e,
              stack,
            );
            return null;
          }),
    );
  }

  void _hoverLocal(Offset local) {
    _lastHoverLocal = local;
    if (!_host.barrierHostLookupOnHover &&
        !_host.barrierHostHoverModifierPressed) {
      resetHoverAnchor();
      return;
    }
    final double dx = local.dx - _hoverLastDx;
    final double dy = local.dy - _hoverLastDy;
    if (_hoverLastDx >= 0 && dx * dx + dy * dy < _kHoverThresholdSq) return;
    _hoverLastDx = local.dx;
    _hoverLastDy = local.dy;
    _dispatchHoverAt(local);
  }

  /// macOS 宿主侧正文悬停入口（[MouseRegion.onHover]）：[local] 已是 WebView 局部
  /// CSS 坐标，与 barrier 入口共用最后位置和 4px 节流锚。
  void noteHostHover(Offset local) => _hoverLocal(local);

  /// 桌面 Shift 悬停连查：弹窗一开 barrier 就挡住了 WebView DOM 自己的 mousemove
  /// 监听，这里是唯一还能接 hover 的入口。4px 平方阈值与漫画 JS 腿一致，避免每像素抖动
  /// 都 eval 一次；未按修饰键时仍记住最后坐标，供静止光标按修饰键就地查词（Issue #6274）。
  void hover(PointerHoverEvent event) {
    final Offset? local = _pageLocal(event);
    if (local == null) {
      clearHover();
      return;
    }
    _hoverLocal(local);
  }

  /// barrier 在静止的鼠标底下出现、或弹窗从鼠标底下关掉：记下位置，不查词。
  void enter(PointerEnterEvent event) {
    final Offset? local = _pageLocal(event);
    if (local != null) _lastHoverLocal = local;
  }

  /// macOS 正文 [MouseRegion.onEnter]：记下位置，不查词。
  void noteHostEnter(Offset local) => _lastHoverLocal = local;

  /// barrier 落点换成 WebView 局部坐标；WebView 不在 / 落在盒外返回 null。
  Offset? _pageLocal(PointerEvent event) {
    final RenderBox? box = viewport;
    if (box == null) return null;
    final Offset local = box.globalToLocal(event.position);
    return readerHostHoverPointInside(local, box.size) ? local : null;
  }

  /// 查词修饰键按下瞬间取宿主记住的最后指针位置并推进节流锚；无记录或同一位置（4px 内）
  /// 已查过返回 null，保证重复按 / 连按不重复查。
  Offset? takeShiftLookupPoint() {
    final Offset? local = _lastHoverLocal;
    if (local == null) return null;
    final double dx = local.dx - _hoverLastDx;
    final double dy = local.dy - _hoverLastDy;
    if (_hoverLastDx >= 0 && dx * dx + dy * dy < _kHoverThresholdSq) {
      return null;
    }
    _hoverLastDx = local.dx;
    _hoverLastDy = local.dy;
    return local;
  }

  /// 在宿主记住的最后位置就地查一次；若发起查词返回 true，未发起返回 false。
  bool triggerHostHoverLookup() {
    final Offset? local = takeShiftLookupPoint();
    if (local == null) return false;
    _dispatchHoverAt(local);
    return true;
  }
}
