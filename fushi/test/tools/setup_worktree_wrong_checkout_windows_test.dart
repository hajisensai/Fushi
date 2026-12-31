// tests-for-changes: tool/setup_worktree.ps1

@TestOn('windows')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// BUG-6897：`tool/setup_worktree.ps1` 初始化的是当前目录所在的检出。用另一个检出里的脚本
/// 启动时必须报错退出，不能把当前目录初始化一遍再打印「就绪」。
void main() {
  late Directory tmp;

  Directory checkout(String name) {
    final Directory dir = Directory(p.join(tmp.path, name))..createSync();
    final ProcessResult init = Process.runSync('git', <String>[
      'init',
      '-q',
      dir.path,
    ]);
    expect(init.exitCode, 0, reason: '${init.stderr}');
    final File script = File(p.join(dir.path, 'tool', 'setup_worktree.ps1'));
    script.parent.createSync();
    File('../tool/setup_worktree.ps1').copySync(script.path);
    return dir;
  }

  ({int code, String output}) run(Directory cwd, Directory owner) {
    final ProcessResult r = Process.runSync('powershell', <String>[
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      p.join(owner.path, 'tool', 'setup_worktree.ps1'),
      '-SkipBootstrap',
    ], workingDirectory: cwd.path);
    return (
      code: r.exitCode,
      output: '${r.stdout}${r.stderr}'.replaceAll(RegExp(r'\s'), ''),
    );
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('setup_worktree_owner_');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  // PowerShell 的报错带出抛出那一行的源码。只认里面的 ASCII 变量名：中文按系统代码页输出，
  // 各机器解码不同；报错还会按窗口宽度折行，所以先去掉空白。
  final Matcher refused = contains(r'$own');

  test('用别的检出的脚本启动：报错退出', () {
    final Directory here = checkout('here');
    final Directory other = checkout('other');
    final ({int code, String output}) r = run(here, other);
    expect(r.code, isNot(0), reason: r.output);
    expect(r.output, refused);
  });

  test('用自己的脚本启动（含从子目录）：不因归属检查被拒', () {
    final Directory here = checkout('here');
    final Directory sub = Directory(p.join(here.path, 'sub'))..createSync();
    for (final Directory cwd in <Directory>[here, sub]) {
      final ({int code, String output}) r = run(cwd, here);
      expect(r.output, isNot(refused), reason: r.output);
    }
  });
}
