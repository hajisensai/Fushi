import 'package:flutter/foundation.dart';

import 'package:fushi/src/web_browser/data/web_browser_site_settings.dart';
import 'package:fushi/src/webview/webview_escape_policy.dart';

/// 网站设置里「弹出式窗口」一档对应的离开条件（BUG-6142）。与设计系统无关。
///
/// * 阻止 → [WebViewEscapePermission.never]；
/// * 允许 → [WebViewEscapePermission.always]（含没有手势的 `window.open`，与 Chrome 的站点例外
///   一致——iOS / macOS 例外，见 [webViewJavaScriptCanOpenWindowsAutomatically]）；
/// * 没记住（默认）→ [WebViewEscapePermission.userActivation]：浏览器的弹窗拦截。
///
/// app 内浏览器标签页与网页视频播放页共用这一份（两处读同一张网站设置）。
WebViewEscapePermission webBrowserPopupPermission(
  WebBrowserPermissionDecision decision,
) => switch (decision) {
  WebBrowserPermissionDecision.block => WebViewEscapePermission.never,
  WebBrowserPermissionDecision.allow => WebViewEscapePermission.always,
  WebBrowserPermissionDecision.ask => WebViewEscapePermission.userActivation,
};

/// 一次新窗口请求的处置。
enum WebBrowserNewWindowVerdict {
  /// 开。
  open,

  /// 不开，静默（网站设置里明确「阻止」：用户已经做过决定）。
  decline,

  /// 不开，并提示「已拦截弹出式窗口」、给出「允许此站」（默认档下被弹窗拦截拦下的）。
  declineAndNotify,
}

/// 浏览器类 WebView 的新窗口判据：[decision] 是该站点的弹窗设置，[hasGesture] 是
/// `CreateWindowAction.hasGesture`。
WebBrowserNewWindowVerdict webBrowserNewWindowVerdict({
  required WebBrowserPermissionDecision decision,
  required bool? hasGesture,
  TargetPlatform? platform,
}) {
  final bool open = webViewMayEscape(
    permission: webBrowserPopupPermission(decision),
    activation: webViewPlatformActivation(
      hasGesture: hasGesture,
      request: WebViewEscapeRequest.newWindow,
      platform: platform,
    ),
  );
  if (open) return WebBrowserNewWindowVerdict.open;
  return decision == WebBrowserPermissionDecision.ask
      ? WebBrowserNewWindowVerdict.declineAndNotify
      : WebBrowserNewWindowVerdict.decline;
}
