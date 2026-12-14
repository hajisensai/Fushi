/// WebView 里的页面「离开这个视图」——拉起外部应用 / 系统浏览器、开新窗口 / 新标签页——的
/// **唯一**判据。与设计系统无关。
///
/// 起因（外部 PR #4689）：EPUB 阅读器、LNReader 插件运行时、app 内浏览器各自判「这次请求有没有
/// 用户操作撑腰」，口径不一：阅读器把平台没上报手势当成没有，浏览器在 iOS / macOS 上把它当成有
/// （WebKit 的弹窗拦截已先筛过），插件运行时干脆一律不放。三处各写一份，第四处 WebView 就会照
/// 其中一份抄、或者干脆不判。现在：
///
/// * 每个显示不可信内容的 WebView 只声明「这里谁能让页面离开」（[WebViewEscapePermission]）；
/// * 请求背后的用户激活证据只由 [webViewPlatformActivation]（平台回调的 `hasGesture`）或页内网关
///   （`WebViewBridgeGate.activation` 已核过的调用 → [WebViewActivation.verified]）给出；
/// * 放不放只由 [webViewMayEscape] 判；不放的新窗口一律经 `declineWebViewNewWindow` 应答。
///
/// 守卫 `webview_escape_policy_guard_test.dart` 盘点 `fushi/lib` 里每个 WebView：没登记的新
/// WebView、登记为不可信内容却不经本文件判据 / 不经 decline 应答的，都判红。
library;

import 'package:flutter/foundation.dart';

/// 一个 WebView（或网站设置里的一档）允许页面离开视图的条件。
enum WebViewEscapePermission {
  /// 从不：页面背后没有用户（无头插件运行时），或这一类请求被明确阻止。
  never,

  /// 只有带用户激活的请求（真实点击 / 按键，平台或页内网关确认过）。
  userActivation,

  /// 照放（用户在网站设置里明确允许了这个站点）。
  always,
}

/// 请求的种类：两种请求能拿到的激活证据不同（见 [webViewPlatformActivation]）。
enum WebViewEscapeRequest {
  /// 主框架导航（`shouldOverrideUrlLoading`），包括交系统打开的外链。
  navigation,

  /// 新窗口（`onCreateWindow`：`window.open` / `target=_blank`）。
  newWindow,
}

/// 一次请求背后的用户激活证据。
enum WebViewActivation {
  /// 平台上报了用户手势，或页内网关核过一次 trusted 激活。
  verified,

  /// 没有证据（平台说没有手势、平台不上报且没有别的筛子，或请求来自页面脚本）。
  absent,
}

/// 平台回调里的 `hasGesture`（`NavigationAction.hasGesture` / `CreateWindowAction.hasGesture`）
/// 折算成激活证据。
///
/// * Android / Windows / Linux 上报 `true` / `false`，照用。
/// * iOS / macOS 恒为 null。导航按「没有证据」算（WebKit 不筛脚本导航）；新窗口按「已确认」
///   算——前提是该 WebView 的 `javaScriptCanOpenWindowsAutomatically` 取
///   [webViewJavaScriptCanOpenWindowsAutomatically]（iOS / macOS 上为 false），WebKit 自己的
///   弹窗拦截已先丢掉没有用户手势的 `window.open`，能到 `onCreateWindow` 的都是用户手势。
/// * 其余平台的 null 按「没有证据」算。
///
/// [platform] 只给测试用；缺省取 [defaultTargetPlatform]。
WebViewActivation webViewPlatformActivation({
  required bool? hasGesture,
  required WebViewEscapeRequest request,
  TargetPlatform? platform,
}) {
  if (hasGesture != null) {
    return hasGesture ? WebViewActivation.verified : WebViewActivation.absent;
  }
  if (request == WebViewEscapeRequest.newWindow &&
      _webKitFiltersGesturelessPopups(platform ?? defaultTargetPlatform)) {
    return WebViewActivation.verified;
  }
  return WebViewActivation.absent;
}

/// 这次请求能不能让页面离开视图。
bool webViewMayEscape({
  required WebViewEscapePermission permission,
  required WebViewActivation activation,
}) => switch (permission) {
  WebViewEscapePermission.never => false,
  WebViewEscapePermission.always => true,
  WebViewEscapePermission.userActivation =>
    activation == WebViewActivation.verified,
};

/// `InAppWebViewSettings.javaScriptCanOpenWindowsAutomatically` 的取值：凡是按
/// [webViewMayEscape] 判新窗口的 WebView 都必须用它。
///
/// iOS / macOS 不上报手势，关掉它让 WebKit 只放行用户手势里的 `window.open`（这是
/// [webViewPlatformActivation] 把那两端新窗口的 null 算作已确认的前提；代价是「允许」的站点在
/// 那两端也开不了没有手势的弹窗）。其余平台照开，由上报的手势判（「允许」的站点没有手势也能开）。
bool webViewJavaScriptCanOpenWindowsAutomatically(TargetPlatform platform) =>
    !_webKitFiltersGesturelessPopups(platform);

bool _webKitFiltersGesturelessPopups(TargetPlatform platform) =>
    platform == TargetPlatform.iOS || platform == TargetPlatform.macOS;
