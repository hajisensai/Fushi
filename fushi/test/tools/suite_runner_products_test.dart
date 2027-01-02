// tests-for-changes: fushi/tool/test_flow/suite_*
@TestOn('linux')
@Timeout(Duration(minutes: 8))
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_result_cache.dart' show heavyWorkingTree;
import '../../tool/test_flow/suite_inputs.dart';
import '../../tool/test_flow/suite_reads.dart';
import '../helpers/sdk_dart_executable.dart';

/// 守卫：真的在本检出里跑一遍 `dart test`，它读到的每个未跟踪文件都要说得清由什么生成
/// （suite_inputs.dart `kDerivedFiles`）。`dart test` 把自己的构建钩子、编译缓存也跑在被记录的
/// 进程里；其中一样没登记，纯 Dart 包的绿结果就全都不记，而且没有别的测试会红（BUG-7122）。
/// 升级 Dart 后它多留了一种文件，这里报出路径。
///
/// 每种包各一个：有构建钩子的、没有的、依赖自成一份的。
void main() {
  const Map<String, String> packages = <String, String>{
    'packages/fushi_core': 'test/failure_shape_boundaries_test.dart',
    'packages/fushi_isolate_reply': 'test/isolate_reply_test.dart',
    'packages/fushi_lints': 'test/plugin_server_override_test.dart',
  };

  final String root = Directory.current.parent.path;
  late SuiteInputs inputs;

  setUpAll(() async {
    final Directory tmp = Directory.systemTemp.createTempSync('suite_tree_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final String tree = (await heavyWorkingTree(root, scratch: tmp))!;
    final ProcessResult listing = await Process.run(
      'git',
      <String>['ls-tree', '-r', '-t', '-z', '--full-tree', tree],
      workingDirectory: root,
      stdoutEncoding: utf8,
    );
    inputs = (await SuiteInputs.of(
      CheckoutContent.parse('${listing.stdout}', root: root, tree: tree),
    ))!;
  });

  packages.forEach((String package, String suite) {
    test('dart test in $package', () async {
      // Twice: the second finds what the first made.
      for (int run = 0; run < 2; run++) {
        final SuiteReadsRecorder r = (await SuiteReadsRecorder.begin(
          root,
          dart: true,
        ))!;
        r.started();
        final ProcessResult ran = await Process.run(
          sdkDartExecutable(),
          <String>['test', suite],
          workingDirectory: '$root/$package',
          // Not as a child of what this very run is recorded by.
          includeParentEnvironment: false,
          environment: <String, String>{
            for (final MapEntry<String, String> e
                in Platform.environment.entries)
              if (!e.key.startsWith('FUSHI_READS_')) e.key: e.value,
            ...r.environment,
          },
        );
        final List<SuiteReads> reads = splitSuiteReads(await r.finish()).reads;
        expect(ran.exitCode, 0, reason: '${ran.stdout}${ran.stderr}');
        expect(reads, hasLength(1));
        expect(reads.single.of(SuiteLook.read), isNotEmpty);
        // Throws SuiteUnkeyed with the path nobody knows the origin of.
        expect(inputs.observe(reads.single).questions, isNotEmpty);
      }
    });
  });
}
