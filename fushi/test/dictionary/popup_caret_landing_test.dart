@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/node_runtime.dart';

/// 选词光标进查词弹窗后停在哪：真 Chrome 里跑生产 popup.js / popup.css / caret.js
/// （`popup_caret_landing_harness.mjs`）。手机触控板停在制卡按钮（＋ / ✓），没有制卡按钮
/// 或键盘 / 手柄打开时停在默认位置。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);

  test(
    'the caret lands where the popup opener asked, in Chrome',
    () async {
      final String node = runtime.requireNode();
      final Process process = await Process.start(node, <String>[
        'test/dictionary/popup_caret_landing_harness.mjs',
      ]);
      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      final Future<void> outDone = process.stdout
          .transform(utf8.decoder)
          .forEach(out.write);
      final Future<void> errDone = process.stderr
          .transform(utf8.decoder)
          .forEach(err.write);
      final int? exitCode = await process.exitCode
          .then<int?>((int code) => code)
          .timeout(
            const Duration(seconds: 180),
            onTimeout: () {
              killProcessTree(process);
              return null;
            },
          );
      await Future.wait(<Future<void>>[
        outDone,
        errDone,
      ]).timeout(const Duration(seconds: 5), onTimeout: () => <void>[]);
      expect(
        exitCode,
        0,
        reason:
            '${exitCode == null ? 'node killed after 180 s\n' : ''}$out\n$err',
      );
      expect(out.toString(), contains('PASS popup caret landing'));
    },
    skip: runtime.skipReason,
    timeout: const Timeout(Duration(seconds: 220)),
  );
}
