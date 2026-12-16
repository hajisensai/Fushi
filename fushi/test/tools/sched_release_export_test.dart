// BUG-6219：已发布调度器的导出（`schedExportReleased`）。
//
// 导出用私有 index 装 tool/ 子树自己的路径（`sched.dart`，不是 `fushi/tool/sched.dart`）。
// `git checkout-index -a` 只写「当前目录在仓库里的路径」之下的条目，所以从 tool/ 目录里
// 执行时一条也匹配不上、退出码还是 0：导出目录里只有 `.complete` 和 package_config，
// 没有调度器，之后每次起共用守护进程都报读不到 `tool/sched.dart`。这里在真 git 仓库上
// 钉住：导出目录里有调度器；只有标记没有调度器的目录不算导出、会被重新导出。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/sched/sched_launch.dart';

void _git(Directory repo, List<String> args) {
  final ProcessResult r = Process.runSync('git', <String>[
    '-c',
    'user.name=test',
    '-c',
    'user.email=test@example.invalid',
    '-c',
    'commit.gpgsign=false',
    ...args,
  ], workingDirectory: repo.path);
  if (r.exitCode != 0) {
    fail('git ${args.join(' ')}: ${r.stderr}');
  }
}

void main() {
  late Directory tmp;
  late Directory repo;
  late Directory toolDir;
  late Directory heavyDir;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_sched_release_');
    repo = Directory('${tmp.path}/repo')..createSync();
    toolDir = Directory('${repo.path}/fushi/tool')..createSync(recursive: true);
    heavyDir = Directory('${tmp.path}/heavy')..createSync();
    File('${toolDir.path}/sched.dart').writeAsStringSync('void main() {}\n');
    Directory('${toolDir.path}/sched').createSync();
    File(
      '${toolDir.path}/sched/sched_generation.json',
    ).writeAsStringSync('{"generation": 1}\n');
    // 工作区的 package_config：导出时改写成绝对路径放进导出目录。
    File('${repo.path}/.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages": []}\n');
    _git(repo, <String>['init', '-q']);
    _git(repo, <String>['add', 'fushi/tool']);
    _git(repo, <String>['commit', '-q', '-m', 'tool']);
    // 导出读的是 origin/develop：指到刚才那个提交。
    _git(repo, <String>['update-ref', 'refs/remotes/origin/develop', 'HEAD']);
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('导出目录里有 tool/ 子树的全部文件', () {
    final ({Directory root, Directory releasedDir, String tree}) out =
        schedExportReleased(toolDir: toolDir.path, heavyDir: heavyDir);
    expect(schedReleaseExported(out.root), isTrue);
    expect(File('${out.root.path}/tool/sched.dart').existsSync(), isTrue);
    expect(
      File('${out.root.path}/tool/sched/sched_generation.json').existsSync(),
      isTrue,
    );
    expect(File('${out.root.path}/.complete').readAsStringSync(), out.tree);
    expect(
      File('${out.root.path}/.dart_tool/package_config.json').existsSync(),
      isTrue,
    );
    // 用的是私有 index：仓库自己的 index 和工作区没被动过。
    final ProcessResult status = Process.runSync('git', <String>[
      'status',
      '--porcelain',
      '--untracked-files=no',
    ], workingDirectory: repo.path);
    expect('${status.stdout}'.trim(), isEmpty);
  });

  test('只有标记、没有调度器的目录不算导出，会被重新导出', () {
    final ({Directory root, Directory releasedDir, String tree}) first =
        schedExportReleased(toolDir: toolDir.path, heavyDir: heavyDir);
    Directory('${first.root.path}/tool').deleteSync(recursive: true);
    expect(schedReleaseExported(first.root), isFalse);

    final ({Directory root, Directory releasedDir, String tree}) again =
        schedExportReleased(toolDir: toolDir.path, heavyDir: heavyDir);
    expect(again.root.path, first.root.path);
    expect(schedReleaseExported(again.root), isTrue);
  });

  test('已有完整导出时不重新导出', () {
    final ({Directory root, Directory releasedDir, String tree}) first =
        schedExportReleased(toolDir: toolDir.path, heavyDir: heavyDir);
    final File marker = File('${first.root.path}/tool/kept.txt')
      ..writeAsStringSync('kept');
    schedExportReleased(toolDir: toolDir.path, heavyDir: heavyDir);
    expect(marker.existsSync(), isTrue);
  });
}
