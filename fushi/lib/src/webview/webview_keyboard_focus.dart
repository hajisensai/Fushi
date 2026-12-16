import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_inappwebview_linux/flutter_inappwebview_linux.dart'
    show LinuxInAppWebViewController;
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart'
    show ChannelController, InternalChannelController;

/// 控制器 method channel 上「把键盘焦点交进网页」的方法名。Windows / Android / macOS
/// 三处原生实现答的都是它，见各自的补丁说明。
const String kMoveFocusIntoWebViewMethod = 'moveFocusIntoWebView';

/// 把系统键盘焦点交进 [controller] 的 WebView：等于用户点了一下网页，此后按键进网页
/// DOM（之前在网页里聚焦过的元素拿到键）。与设计系统无关。
///
/// 只给「Flutter 持焦时由快捷键在网页里打开了要打字的输入框」用（查词弹窗的内容内
/// 搜索，[DictionaryPopupWebViewState.openFind]）：JS 里的 `input.focus()` 只挪 DOM 焦点，
/// 系统焦点还在 Flutter 视图上，打的字全落在 Flutter。反方向（从原生表面收回）只走
/// `PageFocusOwnership` / `NativeSurfaceFocusArbiter`，不在这里。
///
/// 各平台怎么交（BUG-6225）：
/// * Windows：WebView2 `MoveFocus(PROGRAMMATIC)`（packages/flutter_inappwebview_windows/PATCHES.md）。
/// * Android：`webView.requestFocus()` + `showSoftInput`（third_party/flutter_inappwebview_android/
///   PATCHES.md）；原生焦点一变，引擎发 `viewFocused`，Flutter 焦点与输入法 client 随之
///   交给平台视图（同文件「Platform view focus」，BUG-6227）。
/// * macOS：`window.makeFirstResponder(webView)`（ci/patches/hosted/flutter_inappwebview_macos-1.1.2/）。
/// * Linux：按键经 Flutter 转发给 WPE，只有平台视图持 Flutter 焦点时才进网页，所以是一次
///   Flutter 焦点请求（packages/flutter_inappwebview_linux/UPSTREAM.md），不走 channel。
/// * iOS：WKWebView 不允许脚本聚焦在没有用户手势时弹键盘，原生侧没有公开 API 能补，
///   channel 上答 notImplemented，返回 false（用户点一下输入框即可打字）。
///
/// 返回是否真的交出去了。
Future<bool> moveKeyboardFocusIntoWebView(
  InAppWebViewController controller,
) async {
  final PlatformInAppWebViewController impl = controller.platform;
  if (impl is LinuxInAppWebViewController) {
    return impl.moveFocusIntoWebView();
  }
  if (impl is! ChannelController) return false;
  final MethodChannel? channel = (impl as ChannelController).channel;
  if (channel == null) return false;
  // 没有原生实现的平台（iOS）答 notImplemented，在 Dart 侧就是 MissingPluginException：
  // 这是「本平台交不了」的正式答复，不是故障。
  try {
    return await channel.invokeMethod<bool>(kMoveFocusIntoWebViewMethod) ??
        false;
  } on MissingPluginException {
    return false;
  }
}
