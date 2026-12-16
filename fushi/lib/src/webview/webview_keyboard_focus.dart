import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_inappwebview_windows/flutter_inappwebview_windows.dart'
    show WindowsInAppWebViewController;

/// 把系统键盘焦点交进 [controller] 的 WebView：等于用户点了一下网页，此后按键进网页
/// DOM（之前在网页里聚焦过的元素拿到键）。与设计系统无关。
///
/// 只给「Flutter 持焦时由快捷键在网页里打开了要打字的输入框」用（查词弹窗的内容内
/// 搜索，[DictionaryPopupWebViewState.openFind]）：JS 里的 `input.focus()` 只挪 DOM 焦点，
/// 系统焦点还在 Flutter 视图上，打的字全落在 Flutter。反方向（从原生表面收回）只走
/// `PageFocusOwnership` / `NativeSurfaceFocusArbiter`，不在这里。
///
/// * Windows：fork 的 `WindowsInAppWebViewController.moveFocusIntoWebView`
///   （WebView2 `MoveFocus(PROGRAMMATIC)`，packages/flutter_inappwebview_windows/PATCHES.md）。
///   fork 不转发键盘，Flutter 的平台视图焦点也不挪 Win32 焦点（BUG-3858），没有别的路。
/// * 其余平台：插件 6.1.x 没有把焦点交给 WebView 的 API，返回 false，只剩网页自己的
///   `focus()`（用户点一下输入框即可打字）。
///
/// 返回是否真的交出去了。[platform] 只给测试用；缺省取 [defaultTargetPlatform]。
Future<bool> moveKeyboardFocusIntoWebView(
  InAppWebViewController controller, {
  TargetPlatform? platform,
}) async {
  switch (platform ?? defaultTargetPlatform) {
    case TargetPlatform.windows:
      final PlatformInAppWebViewController impl = controller.platform;
      if (impl is WindowsInAppWebViewController) {
        return impl.moveFocusIntoWebView();
      }
      return false;
    case TargetPlatform.android:
    case TargetPlatform.iOS:
    case TargetPlatform.macOS:
    case TargetPlatform.linux:
    case TargetPlatform.fuchsia:
      return false;
  }
}
