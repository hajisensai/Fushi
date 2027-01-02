@Tags(<String>['chrome'])
library;

import 'package:flutter_test/flutter_test.dart';

import '../helpers/node_runtime.dart';

/// 词典表格导出到卡片后的层叠：真 Chrome 里跑生产 popup.js（`popup_table_export_cascade_harness.mjs`），
/// 核对词典 CSS 赢过表格默认外观、词典没写时默认外观在、窄卡片在表格容器里横滚。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);

  test(
    'dictionary css beats the default table look on exported cards in Chrome',
    () async {
      final NodeHarnessResult result = await runNodeHarness(
        runtime.requireNode(),
        'test/anki/popup_table_export_cascade_harness.mjs',
        null,
        timeout: const Duration(seconds: 150),
      );
      expect(result.exitCode, 0, reason: '${result.stderr}\n${result.stdout}');
      expect(result.stdout, contains('PASS popup table export cascade'));
    },
    skip: runtime.skipReason,
    timeout: const Timeout(Duration(seconds: 180)),
  );
}
