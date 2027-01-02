@Tags(<String>['chrome'])
library;

import 'package:flutter_test/flutter_test.dart';

import '../helpers/node_runtime.dart';

/// 查词弹窗吸顶层与坐标换算：真 Chrome 里跑生产 popup.js（`popup_sticky_header_hit_harness.mjs`），核对滚动、
/// 缩放、跳转条 / 搜索条、旧 WebKit 坐标与网页自带 zoom 下词典标题的命中区。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);

  test(
    'dictionary titles stay clickable under the sticky bars in Chrome',
    () async {
      final NodeHarnessResult result = await runNodeHarness(
        runtime.requireNode(),
        'test/dictionary/popup_sticky_header_hit_harness.mjs',
        null,
        timeout: const Duration(seconds: 150),
      );
      expect(result.exitCode, 0, reason: '${result.stderr}\n${result.stdout}');
      expect(result.stdout, contains('PASS popup sticky header hit'));
    },
    skip: runtime.skipReason,
    timeout: const Timeout(Duration(seconds: 180)),
  );
}
