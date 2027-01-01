@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/node_runtime.dart';

/// 弹窗跳转条（反馈 MDu3nqGVHc）：真 Chrome 里跑生产 popup.js / popup.css
/// 与扩展的 content.css（`popup_nav_buttons_harness.mjs`），核对画在卡片外侧的
/// 摆放、落点、可点状态、直接选词典与触底加载后继续跟到底。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);

  test(
    'popup jump buttons stay outside the card and land as designed in Chrome',
    () async {
      final String node = runtime.requireNode();
      final Process process = await Process.start(node, <String>[
        'test/dictionary/popup_nav_buttons_harness.mjs',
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
      expect(out.toString(), contains('PASS popup nav buttons'));
    },
    skip: runtime.skipReason,
    timeout: const Timeout(Duration(seconds: 220)),
  );
}
