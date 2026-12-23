// tests-for-changes: packages/flutter_inappwebview_linux/linux/**
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// BUG-6372 守卫：Linux WebView 的事件声明了就得有人发。
///
/// `WebViewChannelDelegate` 里的事件方法与 Dart 侧的接收分支都齐全、只差原生没有调用点时，
/// 编译、静态检查和 app 都不会报错，页面只是永远收不到这个事件（`onReceivedHttpError`
/// 就这样一直没发过）。这里数每个事件方法在 delegate 之外的调用点；[knownUnsent] 是存量，
/// 只减不增：接上一个就从表里删掉。
void main() {
  const Set<String> knownUnsent = <String>{
    'onContentSizeChanged',
    'onFaviconChanged',
    'onScrollChanged',
    'onZoomScaleChanged',
    // WebKit 没有改写任意 http(s) 响应的公开 API。
    'shouldInterceptRequest',
  };

  final Directory root = Directory(
    '../packages/flutter_inappwebview_linux/linux',
  );
  const String delegate = 'in_app_webview/webview_channel_delegate';

  String code(File file) => file
      .readAsStringSync()
      .replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '')
      .replaceAll(RegExp(r'//[^\n]*'), '');

  test('every declared webview event has a native call site', () {
    final Set<String> declared =
        RegExp(r'\bvoid\s+((?:on|should)[A-Z]\w*)\s*\(')
            .allMatches(code(File('${root.path}/$delegate.h')))
            .map((RegExpMatch m) => m[1]!)
            .toSet();
    expect(declared.length, greaterThan(20), reason: '没解析到事件声明');

    final String callers = root
        .listSync(recursive: true)
        .whereType<File>()
        .where(
          (File f) =>
              f.path.endsWith('.cc') &&
              !f.path.replaceAll(r'\', '/').endsWith('$delegate.cc'),
        )
        .map(code)
        .join('\n');
    final Set<String> unsent = declared
        .where(
          (String name) => !RegExp('(?:->|\\.)$name\\s*\\(').hasMatch(callers),
        )
        .toSet();

    expect(unsent, knownUnsent);
  });
}
