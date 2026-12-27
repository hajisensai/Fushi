// tests-for-changes: tool/publish_official_manifest*
// 官网更新清单的发布规则（包先就位、不倒退、说不清就不动旧清单）：跑脚本自己的 Node 测试。
import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('tool/publish_official_manifest.test.mjs', () async {
    final ProcessResult result = await Process.run(
      'node',
      <String>[
        '--test',
        '--test-reporter=tap',
        'tool/publish_official_manifest.test.mjs',
      ],
      workingDirectory: '..',
      runInShell: Platform.isWindows,
    );
    final String out = '${result.stdout}\n${result.stderr}';
    expect(result.exitCode, 0, reason: out);
    final RegExpMatch? pass = RegExp(
      r'^# pass (\d+)$',
      multiLine: true,
    ).firstMatch('${result.stdout}');
    // Zero executed tests would also exit 0.
    expect(int.parse(pass!.group(1)!), greaterThanOrEqualTo(10), reason: out);
  });
}
