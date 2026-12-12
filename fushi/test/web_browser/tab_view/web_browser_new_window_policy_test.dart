import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/web_browser/data/web_browser_site_settings.dart';
import 'package:fushi/src/web_browser/tab_view/web_browser_new_window_policy.dart';
import 'package:fushi/src/webview/webview_escape_policy.dart';

/// BUG-5637：app 内浏览器把没有手势的 `window.open` 当成用户开新标签（默认「没记住」被当允许）；
/// 「阻止」在 iOS / macOS / Windows / Linux 上答 false，插件缺省行为是在当前视图打开那个地址。
/// 判据收进 `webview_escape_policy.dart`（单一实现），浏览器标签页与网页视频播放页共用
/// [webBrowserNewWindowVerdict]；接线由 `webview_escape_policy_guard_test.dart` 守。
void main() {
  const List<TargetPlatform> reporting = <TargetPlatform>[
    TargetPlatform.android,
    TargetPlatform.windows,
    TargetPlatform.linux,
  ];
  const List<TargetPlatform> apple = <TargetPlatform>[
    TargetPlatform.iOS,
    TargetPlatform.macOS,
  ];

  WebBrowserNewWindowVerdict verdict(
    WebBrowserPermissionDecision decision,
    bool? gesture,
    TargetPlatform platform,
  ) => webBrowserNewWindowVerdict(
    decision: decision,
    hasGesture: gesture,
    platform: platform,
  );

  test('网站设置三档对应离开条件', () {
    expect(
      webBrowserPopupPermission(WebBrowserPermissionDecision.block),
      WebViewEscapePermission.never,
    );
    expect(
      webBrowserPopupPermission(WebBrowserPermissionDecision.allow),
      WebViewEscapePermission.always,
    );
    expect(
      webBrowserPopupPermission(WebBrowserPermissionDecision.ask),
      WebViewEscapePermission.userActivation,
    );
  });

  test('默认（没记住）：上报手势的平台只开用户手势发起的，拦下的要提示', () {
    for (final TargetPlatform platform in reporting) {
      expect(
        verdict(WebBrowserPermissionDecision.ask, true, platform),
        WebBrowserNewWindowVerdict.open,
        reason: '$platform: 点链接 / 点击里的 window.open',
      );
      for (final bool? gesture in <bool?>[false, null]) {
        expect(
          verdict(WebBrowserPermissionDecision.ask, gesture, platform),
          WebBrowserNewWindowVerdict.declineAndNotify,
          reason: '$platform: 没有手势（$gesture）= 弹窗，拦下并提示「允许此站」',
        );
      }
    }
  });

  test('iOS / macOS 不上报手势：WebKit 自己拦没有手势的，能到这里的照开', () {
    for (final TargetPlatform platform in apple) {
      expect(webViewJavaScriptCanOpenWindowsAutomatically(platform), isFalse);
      expect(
        verdict(WebBrowserPermissionDecision.ask, null, platform),
        WebBrowserNewWindowVerdict.open,
      );
    }
    for (final TargetPlatform platform in reporting) {
      expect(webViewJavaScriptCanOpenWindowsAutomatically(platform), isTrue);
    }
  });

  test('允许 / 阻止：站点设置说了算；阻止是用户的决定，不再提示', () {
    for (final TargetPlatform platform in <TargetPlatform>[
      ...reporting,
      ...apple,
    ]) {
      for (final bool? gesture in <bool?>[true, false, null]) {
        expect(
          verdict(WebBrowserPermissionDecision.allow, gesture, platform),
          WebBrowserNewWindowVerdict.open,
        );
        expect(
          verdict(WebBrowserPermissionDecision.block, gesture, platform),
          WebBrowserNewWindowVerdict.decline,
        );
      }
    }
  });
}
