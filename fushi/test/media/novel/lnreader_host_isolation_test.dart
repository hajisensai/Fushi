@Tags(<String>['chrome'])
library;

import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/novel/online/lnreader_runtime.dart';

import '../../helpers/node_runtime.dart';

/// BUG-5636：LNReader 插件绕过取数桥的本机地址拦截。
///
/// * 真实 Chrome 载入生产宿主页（生产 CSP）跑插件能做的每一种出网：表单提交（含 `<base>`）、
///   fetch / XHR / beacon / WebSocket / EventSource / 图片 / iframe / worker，本机「服务」一个请求
///   都收不到；修复前的 CSP 下表单 POST 照样打到（非空测）；顶层 `location =` CSP 管不了（所以要宿主
///   取消导航）。跑手：lnreader_host_csp_harness.mjs。
/// * 宿主导航判据：宿主页加载完之后一律取消。
/// * 源码守卫：运行时真的开了导航拦截、接了判据、`window.open` 不开窗。
void main() {
  final NodeTestRuntime browserRuntime = NodeTestRuntime.probe(
    needsChrome: true,
  );

  test('CSP 封死表单提交与 <base>，其余仍是 default-src none', () {
    expect(lnReaderHostCsp, startsWith("default-src 'none';"));
    expect(lnReaderHostCsp, contains("form-action 'none'"));
    expect(lnReaderHostCsp, contains("base-uri 'none'"));
    expect(lnReaderHostHtml, contains('content="$lnReaderHostCsp"'));
  });

  test('宿主页加载完之前放行（它自己），之后的导航一律取消（有没有手势都一样）', () {
    for (final bool? gesture in <bool?>[null, false, true]) {
      expect(
        lnReaderHostNavigationPolicy(
          hostDocumentLoaded: false,
          hasGesture: gesture,
        ),
        NavigationActionPolicy.ALLOW,
      );
      expect(
        lnReaderHostNavigationPolicy(
          hostDocumentLoaded: true,
          hasGesture: gesture,
        ),
        NavigationActionPolicy.CANCEL,
        reason: 'hasGesture=$gesture',
      );
    }
  });

  test('运行时接线：导航拦截打开、判据接上、onLoadStop 先置位、window.open 不开窗', () {
    final String src = File(
      'lib/src/media/novel/online/lnreader_runtime.dart',
    ).readAsStringSync();
    expect(src, contains('useShouldOverrideUrlLoading: true'));
    expect(src, contains('data: lnReaderHostHtml,'));
    expect(
      src,
      matches(
        RegExp(
          r'shouldOverrideUrlLoading:\s*\(InAppWebViewController _, NavigationAction action\) '
          r'async =>\s*lnReaderHostNavigationPolicy\(\s*hostDocumentLoaded: hostDocumentLoaded,'
          r'\s*hasGesture: action\.hasGesture,',
        ),
      ),
      reason: 'shouldOverrideUrlLoading 必须走判据',
    );
    // 不开窗只经 declineWebViewNewWindow 应答（BUG-5963，见
    // webview_new_window_decline_guard_test.dart）。
    expect(
      src,
      matches(
        RegExp(
          r'onCreateWindow:\s*\(InAppWebViewController c, CreateWindowAction a\) =>'
          r'\s*declineWebViewNewWindow\(c, a\),',
        ),
      ),
    );
    final int loadStop = src.indexOf(
      'onLoadStop: (InAppWebViewController controller, WebUri? url) async {',
    );
    expect(loadStop, isNonNegative);
    final String head = src.substring(loadStop, loadStop + 200);
    expect(
      head.indexOf('hostDocumentLoaded = true;'),
      lessThan(head.indexOf('if (loaded.isCompleted) return;')),
      reason: '插件代码只在宿主页加载完后进来，此后不再放行任何导航',
    );
  });

  test(
    '真实 Chrome：生产 CSP 下插件的表单 / 抓取 / 子资源都打不到本机服务',
    skip: browserRuntime.skipReason,
    () async {
      final String node = browserRuntime.requireNode();
      final NodeHarnessResult result = await runNodeHarness(
        node,
        'test/media/novel/lnreader_host_csp_harness.mjs',
        <String, Object>{
          'html': lnReaderHostHtml,
          'csp': lnReaderHostCsp,
          'oldCsp':
              "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'",
        },
        timeout: const Duration(seconds: 80),
      );
      expect(
        result.exitCode,
        0,
        reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
      );
      expect(result.stdout, contains('"ok":true'));
      expect(result.stdout, isNot(contains('"passed":0')));
    },
    timeout: const Timeout(Duration(seconds: 100)),
  );
}
