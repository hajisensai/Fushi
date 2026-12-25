import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show resolveBash;

/// 每台 worker 上测试写出的文件权限一样，不随机器自己的 umask 变（BUG-6870）：
/// codex 的云端机器以 umask 077 启动，`chmod +x` 只给了属主可执行位，
/// git_hooks_install_atomic_test 只在那里红。
void main() {
  // 真正干活的脚本都 source worker_proc.sh；云端机器自己的 checkout 走 env.sh。
  const List<String> entries = <String>[
    'tool/dist_test/worker_proc.sh',
    '../tool/cloud_units/env.sh',
  ];

  for (final String entry in entries) {
    test('$entry：umask 077 的机器上也按 022 写文件', () {
      final ProcessResult r = Process.runSync(resolveBash(), <String>[
        '-c',
        'umask 077; . "\$1" > /dev/null; umask',
        'bash',
        entry,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect((r.stdout as String).trim(), '0022');
    });
  }

  test('每个在 checkout 上干活的 worker 脚本都 source worker_proc.sh', () {
    for (final String name in <String>[
      'prepare',
      'run',
      'analyze',
      'build',
      'native',
      'watch',
    ]) {
      expect(
        File('tool/dist_test/worker_$name.sh').readAsStringSync(),
        matches(RegExp(r'^\. "\$\w+/worker_proc\.sh"', multiLine: true)),
        reason: name,
      );
    }
  });
}
