import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/webview/webview_escape_policy.dart';

/// 外部 PR #4689：「无用户操作不得让页面离开 WebView」的单一判据。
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

  test('平台上报了手势就照用（导航与新窗口都一样）', () {
    for (final TargetPlatform p in <TargetPlatform>[...reporting, ...apple]) {
      for (final WebViewEscapeRequest r in WebViewEscapeRequest.values) {
        expect(
          webViewPlatformActivation(hasGesture: true, request: r, platform: p),
          WebViewActivation.verified,
        );
        expect(
          webViewPlatformActivation(hasGesture: false, request: r, platform: p),
          WebViewActivation.absent,
        );
      }
    }
  });

  test('没上报（null）：只有 iOS / macOS 的新窗口算已确认（WebKit 先筛过）', () {
    for (final TargetPlatform p in apple) {
      expect(
        webViewPlatformActivation(
          hasGesture: null,
          request: WebViewEscapeRequest.newWindow,
          platform: p,
        ),
        WebViewActivation.verified,
      );
      expect(webViewJavaScriptCanOpenWindowsAutomatically(p), isFalse);
      // WebKit 不筛脚本导航：location= / <meta refresh> 不能借平台不上报混过去。
      expect(
        webViewPlatformActivation(
          hasGesture: null,
          request: WebViewEscapeRequest.navigation,
          platform: p,
        ),
        WebViewActivation.absent,
      );
    }
    for (final TargetPlatform p in reporting) {
      for (final WebViewEscapeRequest r in WebViewEscapeRequest.values) {
        expect(
          webViewPlatformActivation(hasGesture: null, request: r, platform: p),
          WebViewActivation.absent,
          reason: '$p $r',
        );
      }
      expect(webViewJavaScriptCanOpenWindowsAutomatically(p), isTrue);
    }
  });

  test('三档离开条件', () {
    for (final WebViewActivation a in WebViewActivation.values) {
      expect(
        webViewMayEscape(
          permission: WebViewEscapePermission.never,
          activation: a,
        ),
        isFalse,
      );
      expect(
        webViewMayEscape(
          permission: WebViewEscapePermission.always,
          activation: a,
        ),
        isTrue,
      );
    }
    expect(
      webViewMayEscape(
        permission: WebViewEscapePermission.userActivation,
        activation: WebViewActivation.verified,
      ),
      isTrue,
    );
    expect(
      webViewMayEscape(
        permission: WebViewEscapePermission.userActivation,
        activation: WebViewActivation.absent,
      ),
      isFalse,
    );
  });
}
