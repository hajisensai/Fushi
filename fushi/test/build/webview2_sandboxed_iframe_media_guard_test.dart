import 'dart:io';

import 'package:test/test.dart';

String _read(String path) => File(path).readAsStringSync();

/// Source without `//` comments, so prose that names an API does not count as
/// calling it.
String _code(String source) => source
    .split('\n')
    .map((String line) {
      final int comment = line.indexOf('//');
      return comment < 0 ? line : line.substring(0, comment);
    })
    .join('\n');

const String _sourceKindsFilter =
    'AddWebResourceRequestedFilterWithRequestSourceKinds(';
const String _legacyFilter = 'AddWebResourceRequestedFilter(';

/// Every WebResourceRequested filter in [code] must be the request-source-kind
/// one; the legacy filter may only appear as the fallback for runtimes without
/// ICoreWebView2_22, after the `_22` filter in the same block.
void _expectSourceKindsFilter(String code, String where) {
  expect(
    code,
    contains(_sourceKindsFilter),
    reason:
        '$where must add its WebResourceRequested filter with request source '
        'kinds: the legacy filter never matches requests from out-of-process '
        'iframes, which is where the sandboxed dictionary iframes run '
        '(BUG-6035)',
  );
  expect(
    RegExp(
      r'AddWebResourceRequestedFilterWithRequestSourceKinds\(\s*'
      r'L"\*",\s*COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL,\s*'
      r'COREWEBVIEW2_WEB_RESOURCE_REQUEST_SOURCE_KINDS_DOCUMENT\)',
    ).hasMatch(code),
    isTrue,
    reason:
        '$where filters every URI and context for DOCUMENT sources (page and '
        'all its iframes); not ALL, which would also route the environment\'s '
        'service / shared worker requests to every WebView',
  );
  final int modern = code.indexOf(_sourceKindsFilter);
  final List<int> legacy = RegExp(
    RegExp.escape(_legacyFilter),
  ).allMatches(code).map((RegExpMatch m) => m.start).toList();
  expect(
    legacy.length,
    lessThanOrEqualTo(1),
    reason: '$where keeps at most the one legacy fallback',
  );
  for (final int at in legacy) {
    expect(
      at,
      greaterThan(modern),
      reason:
          '$where may use the legacy filter only as the fallback when '
          'ICoreWebView2_22 is unavailable',
    );
    expect(
      code.substring(modern, at),
      contains('else'),
      reason: '$where: the legacy filter must sit in the fallback branch',
    );
  }
}

/// BUG-6035 源码接线守卫：承载查词弹窗的两个 WebView2 都必须用带请求来源类型的过滤器
/// 订阅 WebResourceRequested，并保留沙箱 iframe 的进程隔离。
///
/// 根因：带脚本的词典条目挂在 `<iframe sandbox="allow-scripts" srcdoc>` 里，Chromium 的
/// IsolateSandboxedIframes 把它放进独立渲染进程；旧接口 `AddWebResourceRequestedFilter`
/// 对进程外 iframe 的请求一律不触发（实测 0 次，任何时刻都一样），条目里的 image:// /
/// dictmedia:// 全部失败。ICoreWebView2_22 的
/// `AddWebResourceRequestedFilterWithRequestSourceKinds(..., DOCUMENT)` 覆盖页面的所有
/// frame。用户拍板保留进程隔离，所以这里同时守住「不关 IsolateSandboxedIframes」。
void main() {
  final String fork = _code(
    _read(
      '../packages/flutter_inappwebview_windows/windows/in_app_webview/'
      'in_app_webview.cpp',
    ),
  );
  final String overlay = _code(
    _read('windows/runner/global_lookup_window.cpp'),
  );

  test('in-app fork WebView subscribes with request source kinds', () {
    _expectSourceKindsFilter(fork, 'in_app_webview.cpp');
  });

  test(
    'global lookup overlay WebView subscribes with request source kinds',
    () {
      _expectSourceKindsFilter(overlay, 'global_lookup_window.cpp');
    },
  );

  test('sandboxed iframes keep their own renderer process', () {
    for (final String code in <String>[fork, overlay]) {
      expect(
        code,
        isNot(contains('IsolateSandboxedIframes')),
        reason:
            'process isolation of the dictionary sandbox stays on '
            '(BUG-6035 decision); fix media routing, not isolation',
      );
    }
  });
}
