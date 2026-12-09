// tests-for-changes: fushi/lib/**
// BUG-5963：`onCreateWindow` 不开窗时没有平台无关的字面答案——`false` 在 Android 以外把地址载进
// 打开方自己，`true` 在 Windows 上把打开方的 `window.open` 挂到它销毁为止。凡不开窗的应答都必须经
// [declineWebViewNewWindow]；只有真用 `windowId` 建窗口 WebView 的处理器可以答 `true`。
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/webview/webview_new_window.dart';

/// 处理器体里允许出现 `return true` 的文件：它们在同一处理器里用 `windowId` 建窗口 WebView。
const Set<String> _windowCreatingHandlers = <String>{
  'lib/src/media/music/apple_music/apple_music_web_login_page.dart',
  'lib/src/web_browser/tab_view/web_browser_tab_view.dart',
};

/// 处理器委托出去的方法（`Future<bool> _onCreateWindow(...) async {`）也一并检查。
final RegExp _delegateMethod = RegExp(
  r'Future<bool>\s+_?\w*[cC]reateWindow\w*\s*\([^)]*\)\s*async\s*\{',
);

/// 从 `onCreateWindow:` 起取处理器体（到括号配平的下一个顶层逗号为止）。
String _handlerBody(String source, int start) {
  int depth = 0;
  for (int i = start; i < source.length; i++) {
    final String c = source[i];
    if (c == '(' || c == '{' || c == '[') depth++;
    if (c == ')' || c == '}' || c == ']') {
      if (depth == 0) return source.substring(start, i);
      depth--;
    }
    if (c == ',' && depth == 0) return source.substring(start, i);
  }
  return source.substring(start);
}

void main() {
  group('declineWebViewNewWindow', () {
    final CreateWindowAction action = CreateWindowAction(
      windowId: 7,
      request: URLRequest(url: WebUri('https://example.com/')),
      isForMainFrame: true,
    );

    test('Android 答 false（插件丢掉请求），WebKit 平台答 true（不载进打开方）', () async {
      // controller 只在 Windows 分支用到；其余分支不碰它。
      final InAppWebViewController controller =
          InAppWebViewController.fromPlatform(
            platform: _NoopPlatformController(),
          );
      expect(
        await declineWebViewNewWindow(
          controller,
          action,
          platform: TargetPlatform.android,
        ),
        isFalse,
      );
      for (final TargetPlatform p in <TargetPlatform>[
        TargetPlatform.iOS,
        TargetPlatform.macOS,
        TargetPlatform.linux,
      ]) {
        expect(
          await declineWebViewNewWindow(controller, action, platform: p),
          isTrue,
          reason: '$p',
        );
      }
    });
  });

  test('fushi/lib 里每个 onCreateWindow 处理器：不开窗只经 declineWebViewNewWindow', () {
    final List<String> offenders = <String>[];
    int handlers = 0;
    for (final FileSystemEntity e in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String rel = e.path.replaceAll(r'\', '/');
      final String source = e.readAsStringSync();
      final List<(int, int)> spans = <(int, int)>[
        for (final Match m in RegExp(r'onCreateWindow:').allMatches(source))
          (m.start, m.end),
        for (final Match m in _delegateMethod.allMatches(source))
          (m.start, m.end),
      ];
      for (final (int at, int bodyStart) in spans) {
        handlers++;
        final String body = _handlerBody(source, bodyStart);
        final String where =
            '$rel:${source.substring(0, at).split('\n').length}';
        final String compact = body.replaceAll(RegExp(r'\s+'), ' ');
        // 字面答案：箭头直接给 true / false、Future.value(字面量)、return false。
        if (RegExp(r'=>\s*(true|false)\b').hasMatch(compact) ||
            RegExp(
              r'Future<bool>\.value\(\s*(true|false)\s*\)',
            ).hasMatch(compact) ||
            RegExp(r'return\s+false\s*;').hasMatch(compact)) {
          offenders.add('$where: literal answer');
          continue;
        }
        if (RegExp(r'return\s+true\s*;').hasMatch(compact) &&
            !_windowCreatingHandlers.contains(rel)) {
          offenders.add('$where: returns true without creating a window');
        }
      }
    }
    expect(handlers, greaterThan(0), reason: '应能找到 onCreateWindow 处理器');
    expect(offenders, isEmpty);
  });
}

/// [InAppWebViewController.fromPlatform] 需要一个平台控制器；本测试的分支都不调用它。
class _NoopPlatformController extends PlatformInAppWebViewController {
  _NoopPlatformController()
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 'noop'),
      );
}
