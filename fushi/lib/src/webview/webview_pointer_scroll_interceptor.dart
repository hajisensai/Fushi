import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/widgets.dart'
    show BuildContext, StatelessWidget, Widget;
import 'package:flutter_inappwebview_linux/flutter_inappwebview_linux.dart'
    show LinuxWebViewPointerScrollInterceptor;
import 'package:flutter_inappwebview_windows/flutter_inappwebview_windows.dart'
    show WebViewPointerScrollInterceptor;

/// 在指针先经过 Flutter 的桌面 WebView 平台（Windows WebView2 / Linux WPE）上，
/// 允许宿主在 WebView 转发 [PointerScrollEvent] 之前按绑定拦截滚轮快捷键。
///
/// Windows WebView2 的 `SendMouseInput`（`COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS`）
/// 协议层不含 Alt 位，指针停在弹窗内时 `Alt+滚轮` 会丢修饰键；Linux 侧同步拦截
/// 以避免与 WPE 内层 `popup.js` 双触发，并覆盖沙箱 `<iframe>` 释义。
///
/// 纯输入路由包装，与设计系统无关。
class WebViewPointerScrollInterceptScope extends StatelessWidget {
  const WebViewPointerScrollInterceptScope({
    super.key,
    required this.onPointerScroll,
    required this.child,
  });

  /// 返回 `true` 表示本次滚轮已被宿主消费，内层 WebView 不再向原生视图转发。
  final bool Function(PointerScrollEvent event) onPointerScroll;
  final Widget child;

  @override
  Widget build(BuildContext context) => WebViewPointerScrollInterceptor(
    onPointerScroll: onPointerScroll,
    child: LinuxWebViewPointerScrollInterceptor(
      onPointerScroll: onPointerScroll,
      child: child,
    ),
  );
}
