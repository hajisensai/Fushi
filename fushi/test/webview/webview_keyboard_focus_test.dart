// BUG-6225：「把键盘焦点交进网页」的统一入口 [moveKeyboardFocusIntoWebView]。
//
// * 走控制器自己的 method channel 调 `moveFocusIntoWebView`（Windows / Android / macOS
//   的原生实现都答这个名字），iOS 这类没有实现的平台答 notImplemented → false。
// * Linux 的按键经 Flutter 转发，交焦点是一次 Flutter 焦点请求，不走 channel。
// * 契约守卫：三处原生实现里确实有同名方法——改名或漏接任一处，这里先红。

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    hide AndroidInAppWebViewController;
import 'package:flutter_inappwebview_android/flutter_inappwebview_android.dart';
import 'package:flutter_inappwebview_linux/flutter_inappwebview_linux.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/webview/webview_keyboard_focus.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const int viewId = 4242;
  const MethodChannel viewChannel = MethodChannel(
    'com.pichillilorenzo/flutter_inappwebview_$viewId',
  );

  InAppWebViewController androidController() =>
      InAppWebViewController.fromPlatform(
        platform: AndroidInAppWebViewController(
          PlatformInAppWebViewControllerCreationParams(id: viewId),
        ),
      );

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(viewChannel, null);
  });

  test('channel platforms call moveFocusIntoWebView on the view channel and '
      'report the native answer', () async {
    final List<String> calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(viewChannel, (MethodCall call) async {
          calls.add(call.method);
          return call.method == kMoveFocusIntoWebViewMethod ? true : null;
        });
    expect(await moveKeyboardFocusIntoWebView(androidController()), isTrue);
    expect(calls, <String>[kMoveFocusIntoWebViewMethod]);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          viewChannel,
          (MethodCall call) async => false,
        );
    expect(
      await moveKeyboardFocusIntoWebView(androidController()),
      isFalse,
      reason: 'the native side refused (e.g. the view is detached)',
    );
  });

  test('a platform without a native implementation answers notImplemented: '
      'false, not an error', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          viewChannel,
          (MethodCall call) async =>
              throw MissingPluginException('notImplemented'),
        );
    expect(await moveKeyboardFocusIntoWebView(androidController()), isFalse);
  });

  test(
    'Linux gives the platform view Flutter focus instead of a channel call',
    () async {
      final List<String> channelCalls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(viewChannel, (MethodCall call) async {
            channelCalls.add(call.method);
            return null;
          });
      final LinuxInAppWebViewController linux = LinuxInAppWebViewController(
        PlatformInAppWebViewControllerCreationParams(id: viewId),
      );
      final InAppWebViewController controller =
          InAppWebViewController.fromPlatform(platform: linux);

      expect(
        await moveKeyboardFocusIntoWebView(controller),
        isFalse,
        reason: 'no platform view (headless / disposed): nothing to focus',
      );

      int requests = 0;
      linux.fushiKeyboardFocusRequester = () => requests++;
      expect(await moveKeyboardFocusIntoWebView(controller), isTrue);
      expect(requests, 1);
      expect(channelCalls, isNot(contains(kMoveFocusIntoWebViewMethod)));
    },
  );

  test('every native implementation answers the same method name', () {
    final String repo = Directory.current.parent.path;
    const List<String> natives = <String>[
      // Windows fork（WebView2 MoveFocus）。
      'packages/flutter_inappwebview_windows/windows/in_app_webview/webview_channel_delegate.cpp',
      // Android fork（requestFocus + showSoftInput）。
      'third_party/flutter_inappwebview_android/android/src/main/java/com/pichillilorenzo/'
          'flutter_inappwebview_android/webview/WebViewChannelDelegate.java',
      // macOS 覆盖补丁（makeFirstResponder）。
      'ci/patches/hosted/flutter_inappwebview_macos-1.1.2/macos/Classes/InAppWebView/'
          'WebViewChannelDelegate.swift',
    ];
    for (final String relative in natives) {
      final String source = File('$repo/$relative').readAsStringSync();
      expect(
        source,
        contains(kMoveFocusIntoWebViewMethod),
        reason: '$relative must answer "$kMoveFocusIntoWebViewMethod"',
      );
    }
  });
}
