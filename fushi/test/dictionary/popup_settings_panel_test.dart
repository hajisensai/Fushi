@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/node_runtime.dart';

/// 弹窗里整页打开的「弹窗设置」、长按 / 右键「＋」菜单与放不下时的第二排：真 Chrome 里跑生产
/// popup.js / popup.css 与扩展的 content.css（`popup_settings_panel_harness.mjs`）。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);

  test(
    'popup settings panel, mine menu and second row work in Chrome',
    () async {
      final String node = runtime.requireNode();
      final Process process = await Process.start(node, <String>[
        'test/dictionary/popup_settings_panel_harness.mjs',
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
      expect(out.toString(), contains('PASS popup settings panel'));
    },
    skip: runtime.skipReason,
    timeout: const Timeout(Duration(seconds: 220)),
  );
}
