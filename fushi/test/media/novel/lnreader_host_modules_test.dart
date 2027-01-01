import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/node_runtime.dart';

/// 官方插件索引用到的每个 `require` 模块，宿主都要给得出来：缺一个，整个插件就装不上
/// （`Module not available in Fushi LNReader host: @libs/pluginError`，v3.0.0 里 46 个插件用它）。
/// 在 node 里真跑 lnreader_libs.js + lnreader_host.js。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe();

  test(
    '宿主提供插件用到的全部模块，pluginError 的错误分类与上游一致',
    skip: runtime.skipReason,
    () async {
      final NodeHarnessResult result = await runNodeHarness(
        runtime.requireNode(),
        'test/media/novel/lnreader_host_modules_harness.mjs',
        <String, String>{
          'libs': File('assets/lnreader/lnreader_libs.js').readAsStringSync(),
          'host': File('assets/lnreader/lnreader_host.js').readAsStringSync(),
        },
        timeout: const Duration(seconds: 25),
      );
      expect(
        result.exitCode,
        0,
        reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
      );
      expect(result.stdout, contains('MODULES_OK'));
    },
  );
}
