@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/node_runtime.dart';

/// 词条头一行 + 「⋯」菜单：真 Chrome 里跑生产 popup.js / popup.css 与扩展的 content.css
/// （`popup_entry_head_harness.mjs`），核对按钮归属、吸顶收缩、三档去向、菜单与宿主焦点。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);

  test(
    'entry head row, tiers and overflow menu behave as designed in Chrome',
    () async {
      final String node = runtime.requireNode();
      final Process process = await Process.start(node, <String>[
        'test/dictionary/popup_entry_head_harness.mjs',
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
            // 失败行在 stderr：放最前，CI 摘要截断时先丢的是逐条 ok。
            '${exitCode == null ? 'node killed after 180 s\n' : ''}$err\n$out',
      );
      expect(out.toString(), contains('PASS popup entry head'));
    },
    skip: runtime.skipReason,
    timeout: const Timeout(Duration(seconds: 220)),
  );
}
