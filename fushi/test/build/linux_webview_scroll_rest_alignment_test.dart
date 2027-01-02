// tests-for-changes: packages/flutter_inappwebview_linux/linux/**
// tests-for-changes: fushi/linux/lookup_card/**
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/node_runtime.dart';
import '../helpers/source_guard.dart';

/// issue #6351：Linux 上滚动停在小数位置时整页文字发虚。
///
/// WebKit 2.52 起（WPE / GTK）合成层按小数位置摆放已画好的图块，页面却只读得到整数位置，
/// 所以停下后要把整数位置重新交给合成层（`scroll_rest_alignment_js.h`）。这里在 node 里跑
/// 真脚本，对着按引擎源码写的滚动模型验证；真引擎的像素对照见
/// `tool/reader_pitch_headless/webkitgtk_scroll_rest_probe.py`。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe();
  String read(String path) =>
      File(path).readAsStringSync().replaceAll('\r\n', '\n');

  final String header = read(
    '../packages/flutter_inappwebview_linux/linux/plugin_scripts_js/'
    'scroll_rest_alignment_js.h',
  );

  test('a scroller at rest sits on the pixel grid', () async {
    final String script = header.split('R"JS(')[1].split(')JS"').first;
    final NodeHarnessResult run = await runNodeHarness(
      runtime.requireNode(),
      'test/build/linux_webview_scroll_rest_alignment_test.mjs',
      <String, Object>{'script': script},
      timeout: const Duration(seconds: 30),
    );
    expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
    expect(run.stdout, contains('PASS 6'));
  }, skip: runtime.skipReason);

  test('every Linux web view gets the script in all frames', () {
    final String webView = maskComments(
      read(
        '../packages/flutter_inappwebview_linux/linux/in_app_webview/'
        'in_app_webview.cc',
      ),
    );
    final String install = webView
        .split('void InAppWebView::PrepareAndAddUserScripts() {')[1]
        .split('\n}\n')
        .first;
    final int added = install.indexOf('kScrollRestAlignmentJs');
    expect(added, isNonNegative);
    // 关掉 JS 桥的网页视图也要有：必须在那条提前返回之前装上。
    expect(added, lessThan(install.indexOf('if (!javaScriptBridgeEnabled)')));
    expect(
      install.substring(added, install.indexOf(';', added)),
      allOf(
        contains('UserScriptInjectionTime::atDocumentStart'),
        endsWith('false))'),
      ),
    );

    final String card = maskComments(read('linux/lookup_card/card_overlay.cc'));
    expect(
      card,
      matches(RegExp(r'sources = \{\s*[\w:]*kScrollRestAlignmentJs,')),
    );
    expect(card, contains('WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES'));
  });
}
