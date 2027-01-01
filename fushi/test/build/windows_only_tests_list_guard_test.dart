import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show resolveBash;

/// CI 的 Dart 测试都在 Linux 上跑，只许在 Windows 上跑的用例只有 Windows job 的
/// run_windows_only_tests.sh 会执行。它以前只认文件头 `@TestOn('windows')`，逐条加
/// `testOn:` / `skip:` 的用例在 CI 上零执行，还看着像通过了。
void main() {
  final String repoRoot = Directory.current.parent.path;
  const String script = '.github/scripts/windows_only_tests.sh';

  Future<bool> matches(String source) async {
    final Process p = await Process.start(resolveBash(), <String>[
      script,
      '--match',
    ], workingDirectory: repoRoot);
    final Future<String> err = p.stderr.transform(utf8.decoder).join();
    final Future<void> out = p.stdout.drain<void>();
    p.stdin.write(source);
    await p.stdin.close();
    final int code = await p.exitCode;
    await out;
    expect(code, lessThan(2), reason: await err);
    return code == 0;
  }

  test('整条用例在 Linux 上被门挡掉的写法都认', () async {
    for (final String source in <String>[
      "// 头\n@TestOn('windows')\nlibrary;\n",
      "@TestOn('windows || mac-os')\nlibrary;\n",
      "  test('x', () {\n  }, testOn: 'windows');\n",
      "  test(\n    'x',\n    () {},\n    testOn: 'windows || mac-os',\n  );\n",
      "  test('x', () {\n  }, skip: !Platform.isWindows);\n",
      "  group('x', skip: !Platform.isWindows, () {});\n",
      "  }, skip: !(Platform.isWindows || Platform.isMacOS));\n",
      "    skip: Platform.isWindows\n        ? false\n        : 'no',\n",
      "  }, skip: Platform.isWindows ? null : 'no');\n",
      "    if (!Platform.isWindows) return;\n",
      "    if (!Platform.isWindows) {\n      markTestSkipped('no');\n",
    ]) {
      expect(await matches(source), isTrue, reason: source);
    }
  });

  test('Linux 也跑的、注释里和字符串里的不认', () async {
    for (final String source in <String>[
      "@TestOn('!windows')\nlibrary;\n",
      "@TestOn('linux || windows')\nlibrary;\n",
      "  }, testOn: '!windows');\n",
      "  }, testOn: 'windows || linux || mac-os');\n",
      "  }, skip: Platform.isWindows ? 'no' : false);\n",
      "  }, skip: !(Platform.isWindows || Platform.isLinux));\n",
      "  // }, testOn: 'windows');\n",
      "  scan(\"test('x', () {}, testOn: 'windows');\");\n",
      "    if (Platform.isWindows) return;\n",
      "void main() {}\n",
    ]) {
      expect(await matches(source), isFalse, reason: source);
    }
  });

  test('真实清单含文件头与逐条加门两类；触发判据用同一份', () {
    final ProcessResult r = Process.runSync(
      resolveBash(),
      <String>[script, '--list'],
      workingDirectory: repoRoot,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final List<String> files = const LineSplitter().convert('${r.stdout}');
    expect(
      files,
      containsAll(<String>[
        'fushi/test/tools/heavy_step_job_test.dart',
        'fushi/test/ops/ctl_library_routes_test.dart',
      ]),
    );
    expect(
      File(
        '$repoRoot/.github/scripts/run_windows_only_tests.sh',
      ).readAsStringSync(),
      contains('bash $script --list'),
    );
    final String workflow = File(
      '$repoRoot/.github/workflows/build-multiplatform.yml',
    ).readAsStringSync();
    expect(workflow, contains('bash $script --match <<< "\$content"'));
    // changes job 是稀疏检出：脚本不在清单里就读不到。
    expect(workflow, contains('            /$script\n'));
  });
}
