import 'dart:async' show unawaited;

import 'package:flutter/gestures.dart'
    show
        PointerDeviceKind,
        PointerEnterEvent,
        PointerExitEvent,
        PointerHoverEvent;
import 'package:flutter/widgets.dart';

/// 鼠标来到 WebView 上的 [local]（WebView 局部坐标 == CSS 视口坐标）。
String hoverPointerEnteredJs(Offset local) =>
    'window.__fushiHoverPointerEntered && '
    'window.__fushiHoverPointerEntered(${local.dx}, ${local.dy});';

/// 鼠标已不在 WebView 上（被遮罩 / 弹窗 / 工具栏盖住，或出了窗口）。
const String kHoverPointerLeftJs =
    'window.__fushiHoverPointerLeft && window.__fushiHoverPointerLeft();';

/// 复位悬停查词的去重锚（弹窗关了），鼠标位置不动。
const String kResetHoverAnchorJs =
    'window.__fushiResetHoverAnchor && window.__fushiResetHoverAnchor();';

/// 一块 WebView 上「鼠标此刻是否直接压在它上面、压在哪一点」的唯一记录，并报给页内的悬停
/// 查词状态机（小说 / 歌词 `selection.js`、漫画覆盖层、SRS 卡面与网页标签页脚本，三份同名
/// 入口）。页面持有它，[WebViewHoverPresence] 喂事件。
///
/// 页内自己看不全：Windows 的 WebView2 是 Flutter 纹理，hover 由插件逐个转发，离开时什么都
/// 不发，DOM 没有 `mouseleave`；弹窗从静止的鼠标底下关掉、或换了一份新文档（翻章）时，各
/// 平台都不补 `mousemove`。Flutter 的命中测试知道上面盖了什么、撤走了什么，以它为准。
///
/// 只报位置、不查词：查词仍由页内那条腿按修饰键触发，一平台一条腿（BUG-2031）不变。宿主腿
/// 平台（`hostOwnsWebViewHoverLookup`，macOS）位置归宿主自己，不喂本类。
class WebViewHoverTracker {
  WebViewHoverTracker(this._evaluate);

  /// 在这块 WebView 里执行一段脚本；WebView 不在时由调用方 no-op。
  final Future<void> Function(String source) _evaluate;

  Offset? _pointer;

  void entered(Offset local) {
    _pointer = local;
    unawaited(_evaluate(hoverPointerEnteredJs(local)));
  }

  /// 移动由页内 `mousemove` 自己记；这里只留给 [documentReady]。
  void moved(Offset local) => _pointer = local;

  void left() {
    _pointer = null;
    unawaited(_evaluate(kHoverPointerLeftJs));
  }

  /// 换了一份新文档：旧文档记的位置随它没了，鼠标还压在上面就补报一次。
  void documentReady() {
    final Offset? pointer = _pointer;
    if (pointer != null) unawaited(_evaluate(hoverPointerEnteredJs(pointer)));
  }
}

/// 紧包一块 WebView，把鼠标的进 / 动 / 出交给 [tracker]。
///
/// 不画东西、不改命中结果，与设计系统无关。
class WebViewHoverPresence extends StatelessWidget {
  const WebViewHoverPresence({
    required this.tracker,
    required this.child,
    super.key,
  });

  final WebViewHoverTracker tracker;
  final Widget child;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (PointerEnterEvent event) {
      if (event.kind == PointerDeviceKind.mouse) {
        tracker.entered(event.localPosition);
      }
    },
    onHover: (PointerHoverEvent event) {
      if (event.kind == PointerDeviceKind.mouse) {
        tracker.moved(event.localPosition);
      }
    },
    onExit: (PointerExitEvent event) {
      if (event.kind == PointerDeviceKind.mouse) tracker.left();
    },
    child: child,
  );
}
