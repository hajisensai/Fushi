import 'package:flutter/foundation.dart';

import 'package:fushi/src/web_browser/data/web_browser_site_settings.dart';

/// app 内浏览器的新窗口（`window.open` / `target=_blank`）判据（BUG-5637）。
///
/// 网站设置里「弹出式窗口」三档：
/// * 阻止 → 不开；
/// * 允许 → 照开（含没有手势的 `window.open`，与 Chrome 的站点例外一致——但见
///   [webBrowserJavaScriptOpensWindowsAutomatically]：iOS / macOS 上没有手势的那种 WebKit 自己就拦了）；
/// * 没记住（默认）→ 只有平台确认是用户手势发起的才开，就是浏览器的弹窗拦截。
///
/// [hasGesture]：Android（`onCreateWindow` 的 `isUserGesture`）/ Windows（`IsUserInitiated`）/
/// Linux（`webkit_navigation_action_is_user_gesture`）上报；iOS / macOS 恒为 null，那两端由
/// WebKit 自己的弹窗拦截（`javaScriptCanOpenWindowsAutomatically: false`）先筛掉没有手势的请求，
/// 能到这里的都是用户手势。其它平台拿到 null 按「没有手势」处理。
bool webBrowserAllowsNewWindow({
  required WebBrowserPermissionDecision decision,
  required bool? hasGesture,
  required TargetPlatform platform,
}) => switch (decision) {
  WebBrowserPermissionDecision.block => false,
  WebBrowserPermissionDecision.allow => true,
  WebBrowserPermissionDecision.ask =>
    hasGesture ?? _webKitFiltersGesturelessPopups(platform),
};

/// `InAppWebViewSettings.javaScriptCanOpenWindowsAutomatically`：iOS / macOS 不上报手势，关掉它让
/// WebKit 只放行用户手势里的 `window.open`；其余平台照开，由 [webBrowserAllowsNewWindow] 按上报的
/// 手势判（这样「允许」的站点没有手势也能开）。
bool webBrowserJavaScriptOpensWindowsAutomatically(TargetPlatform platform) =>
    !_webKitFiltersGesturelessPopups(platform);

bool _webKitFiltersGesturelessPopups(TargetPlatform platform) =>
    platform == TargetPlatform.iOS || platform == TargetPlatform.macOS;
