import 'dart:io';

import 'package:test/test.dart';

String _read(String path) => File(path).readAsStringSync();

/// The literal argument of the one `put_AdditionalBrowserArguments(...)` call in
/// [source] (comments around it do not count).
String _browserArguments(String source) {
  final List<RegExpMatch> calls = RegExp(
    r'put_AdditionalBrowserArguments\(([\s\S]*?)\);',
  ).allMatches(source).toList();
  expect(
    calls,
    hasLength(1),
    reason: 'each popup environment sets its browser arguments exactly once',
  );
  return calls.single.group(1)!;
}

const String _isolationOff = '--disable-features=IsolateSandboxedIframes';

/// BUG-6035 源码接线守卫：承载查词弹窗的两个 WebView2 环境都必须关掉 Chromium 的
/// IsolateSandboxedIframes。
///
/// 根因：带脚本的词典条目挂在 `<iframe sandbox="allow-scripts" srcdoc>` 里，图片与
/// 样式表是 `image://` / `dictmedia://`，由 WebResourceRequested 供字节。
/// IsolateSandboxedIframes 把这类 frame（sandbox 且无 allow-same-origin）放进独立
/// 渲染进程，WebView2 对那个进程发出的自定义 scheme 请求根本不触发
/// WebResourceRequested（实测：注册成 CoreWebView2CustomSchemeRegistration 也一样），
/// 于是条目里的图标、外字、词典样式表在 Windows 上全部裂掉。
///
/// 关掉的只是额外的进程拆分；网页沙箱本身（不透明源、sandbox 标志、frame 的 CSP、
/// 桥锁）一项不变，Android WebView 与 WKWebView 本来就没有这层进程拆分。
void main() {
  test('in-app default WebView2 environment keeps sandboxed iframes in the '
      'process that serves image:// and dictmedia://', () {
    final String fork = _read(
      '../packages/flutter_inappwebview_windows/windows/in_app_webview/'
      'in_app_webview.cpp',
    );
    expect(
      _browserArguments(fork),
      contains(_isolationOff),
      reason:
          'without it every image / stylesheet inside a scripted dictionary '
          'entry (sandboxed srcdoc iframe) fails on Windows (BUG-6035)',
    );
  });

  test(
    'global lookup overlay WebView2 environment carries the same switch',
    () {
      final String overlay = _read('windows/runner/global_lookup_window.cpp');
      expect(
        _browserArguments(overlay),
        contains(_isolationOff),
        reason:
            'the overlay popup mounts the same sandboxed iframes as the in-app '
            'popup (BUG-6035)',
      );
    },
  );

  test('the switch only exists for sandboxed frames that load dictionary '
      'media through the custom schemes', () {
    // 若沙箱不再经 image:// / dictmedia:// 取媒体（或不再用不透明源沙箱），上面的开关
    // 就失去理由，应当连同这个守卫一起删掉，而不是留着白白丢掉进程隔离。
    final String popup = _read('assets/popup/popup.js');
    expect(popup, contains("frame.setAttribute('sandbox', 'allow-scripts');"));
    final RegExpMatch? csp = RegExp(
      r'const DICT_SANDBOX_CSP = ([\s\S]*?);\n',
    ).firstMatch(popup);
    expect(csp, isNotNull);
    expect(csp!.group(1), contains('img-src image: dictmedia:'));
  });
}
