import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_inappwebview_windows/flutter_inappwebview_windows.dart'
    show WindowsInAppWebViewController;

/// `onCreateWindow` 不开新窗口时的唯一应答（BUG-5639）。与设计系统无关。
///
/// 插件的两种答案在各端都不等于「不开」：
/// * `false`：Android 丢掉这次请求；iOS / macOS / Windows / Linux 走缺省行为——把请求的地址
///   **载进打开方自己**（卡面、阅读器、浏览器标签页被整页换走）。
/// * `true`（「宿主已处理」）：插件等宿主用这个 `windowId` 建窗口 WebView。Windows 上 WebView2
///   把打开方的 `window.open` 一直挂着，直到请求的 deferral 完成；不建窗就只有打开方销毁时才完成，
///   页面脚本卡死在那一句上。
///
/// 所以：Android 答 `false`；Windows 先 [WindowsInAppWebViewController.declineNewWindow]（立即
/// 完成请求，`window.open` 返回 null）再答 `true`；其余平台答 `true`。凡不开窗的 `onCreateWindow`
/// 都必须经它应答（`webview_new_window_decline_guard_test.dart`）。
///
/// [platform] 只给测试用；缺省取 [defaultTargetPlatform]。
Future<bool> declineWebViewNewWindow(
  InAppWebViewController controller,
  CreateWindowAction action, {
  TargetPlatform? platform,
}) async {
  switch (platform ?? defaultTargetPlatform) {
    case TargetPlatform.android:
      return false;
    case TargetPlatform.windows:
      final PlatformInAppWebViewController impl = controller.platform;
      if (impl is WindowsInAppWebViewController) {
        await impl.declineNewWindow(action.windowId);
      }
      return true;
    case TargetPlatform.iOS:
    case TargetPlatform.macOS:
    case TargetPlatform.linux:
    case TargetPlatform.fuchsia:
      return true;
  }
}
