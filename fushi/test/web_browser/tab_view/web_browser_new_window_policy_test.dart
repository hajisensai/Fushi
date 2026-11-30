import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/web_browser/data/web_browser_site_settings.dart';
import 'package:fushi/src/web_browser/tab_view/web_browser_new_window_policy.dart';

/// BUG-5637：app 内浏览器把没有手势的 `window.open` 当成用户开新标签（默认「没记住」被当允许）；
/// 「阻止」在 iOS / macOS / Windows / Linux 上答 false，插件缺省行为是在当前视图打开那个地址。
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

  test('默认（没记住）：上报手势的平台只开用户手势发起的新窗口', () {
    for (final TargetPlatform platform in reporting) {
      expect(
        webBrowserAllowsNewWindow(
          decision: WebBrowserPermissionDecision.ask,
          hasGesture: true,
          platform: platform,
        ),
        isTrue,
        reason: '$platform: 点链接 / 点击里的 window.open',
      );
      for (final bool? gesture in <bool?>[false, null]) {
        expect(
          webBrowserAllowsNewWindow(
            decision: WebBrowserPermissionDecision.ask,
            hasGesture: gesture,
            platform: platform,
          ),
          isFalse,
          reason: '$platform: 没有手势（$gesture）= 弹窗，拦下',
        );
      }
    }
  });

  test('iOS / macOS 不上报手势：WebKit 自己拦没有手势的，能到这里的照开', () {
    for (final TargetPlatform platform in apple) {
      expect(webBrowserJavaScriptOpensWindowsAutomatically(platform), isFalse);
      expect(
        webBrowserAllowsNewWindow(
          decision: WebBrowserPermissionDecision.ask,
          hasGesture: null,
          platform: platform,
        ),
        isTrue,
      );
    }
    for (final TargetPlatform platform in reporting) {
      expect(webBrowserJavaScriptOpensWindowsAutomatically(platform), isTrue);
    }
  });

  test('允许 / 阻止：站点设置说了算', () {
    for (final TargetPlatform platform in <TargetPlatform>[
      ...reporting,
      ...apple,
    ]) {
      for (final bool? gesture in <bool?>[true, false, null]) {
        expect(
          webBrowserAllowsNewWindow(
            decision: WebBrowserPermissionDecision.allow,
            hasGesture: gesture,
            platform: platform,
          ),
          isTrue,
        );
        expect(
          webBrowserAllowsNewWindow(
            decision: WebBrowserPermissionDecision.block,
            hasGesture: gesture,
            platform: platform,
          ),
          isFalse,
        );
      }
    }
  });

  test('标签页接线：onCreateWindow 走判据、拦下时按平台回答，设置按平台开关自动开窗', () {
    final String src = File(
      'lib/src/web_browser/tab_view/web_browser_tab_view.dart',
    ).readAsStringSync();
    final int start = src.indexOf('Future<bool> _onCreateWindow(');
    expect(start, isNonNegative);
    final String body = src.substring(start, src.indexOf('openTab(', start));
    expect(body, contains('webBrowserAllowsNewWindow('));
    expect(body, contains('hasGesture: action.hasGesture'));
    // 不开时的应答见 webview_new_window_decline_guard_test.dart（BUG-5639）。
    expect(
      body,
      contains('return declineWebViewNewWindow(controller, action);'),
    );
    expect(body, isNot(contains('return false;')));
    expect(
      src,
      contains(
        'javaScriptCanOpenWindowsAutomatically:\n'
        '          webBrowserJavaScriptOpensWindowsAutomatically(_platform),',
      ),
    );
    expect(src, isNot(contains('javaScriptCanOpenWindowsAutomatically: true')));
  });
}
