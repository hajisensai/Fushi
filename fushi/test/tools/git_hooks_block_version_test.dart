// tests-for-changes: tool/git_hooks/*
import 'dart:io';

import 'package:test/test.dart';

/// BUG-5789：`tool/git_hooks/install.sh` 把 fushi 块写进主 checkout 与所有
/// worktree 共用的 hooks 目录，停在旧 ref 上的 worktree 跑 setup 会用那个 ref 的
/// 安装器把块原地换回旧版。钉住三条：
///  1. 每个块带版本行（`# fushi-hook-block-version: N`，紧跟开始标记），值就是
///     install.sh 的 `block_version`；
///  2. 安装器遇到比自己新的块原样保留，不降级；
///  3. 版本出现之前的安装器不受控（同一对标记之间整段替换），所以每次
///     checkout / merge 时由刚 checkout 出来的 `gen_i18n.sh` 跑只读的
///     `install.sh --check`，块缺失或旧于本 checkout 就在钩子输出里说清怎么恢复。
///     `--check` 不写钩子、不写 git 配置。
void main() {
  final String repoRoot = Directory('..').absolute.path;
  final String installer = File(
    '$repoRoot/tool/git_hooks/install.sh',
  ).readAsStringSync().replaceAll('\r\n', '\n');
  final int version = int.parse(
    RegExp(
      r'^block_version=(\d+)$',
      multiLine: true,
    ).firstMatch(installer)!.group(1)!,
  );
  const List<String> hookNames = <String>[
    'post-checkout',
    'post-merge',
    'pre-commit',
    'pre-merge-commit',
  ];

  late Directory tmp;
  late String repo;

  ProcessResult git(List<String> args) => Process.runSync('git', <String>[
    '-c',
    'user.name=t',
    '-c',
    'user.email=t@t',
    '-c',
    'commit.gpgsign=false',
    '-c',
    'core.autocrlf=false',
    ...args,
  ], workingDirectory: repo);

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_hook_version_');
    repo = '${tmp.path}/repo'.replaceAll('\\', '/');
    for (final FileSystemEntity f in Directory(
      '$repoRoot/tool/git_hooks',
    ).listSync()) {
      if (f is File) {
        File('$repo/tool/git_hooks/${f.uri.pathSegments.last}')
          ..createSync(recursive: true)
          ..writeAsStringSync(f.readAsStringSync().replaceAll('\r\n', '\n'));
      }
    }
    final ProcessResult init = git(<String>['init', '-q', '-b', 'main']);
    expect(init.exitCode, 0, reason: '${init.stdout}${init.stderr}');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上偶有句柄晚释放；临时目录交给系统清理。
    }
  });

  ProcessResult run(List<String> args) => Process.runSync('sh', <String>[
    'tool/git_hooks/install.sh',
    ...args,
  ], workingDirectory: repo);

  /// 跑一次安装器，返回钩子目录（从它报出的路径取：钩子目录只经 install.sh 碰）。
  String installOk() {
    final ProcessResult r = run(const <String>[]);
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    final RegExpMatch? m = RegExp(
      r'^OK (.+)/post-checkout: ',
      multiLine: true,
    ).firstMatch(r.stdout as String);
    expect(m, isNotNull, reason: '安装器没报出 post-checkout 的路径：${r.stdout}');
    return m![1]!;
  }

  String versionLine(int v) => '# fushi-hook-block-version: $v';

  test('每个块紧跟开始标记带版本行，值就是 block_version', () {
    final String hooks = installOk();
    for (final String name in hookNames) {
      final List<String> lines = File('$hooks/$name').readAsLinesSync();
      final int begin = lines.indexWhere(
        (String l) => l.startsWith('# >>> fushi '),
      );
      expect(begin, greaterThan(0), reason: '$name 没有 fushi 块');
      expect(lines[begin + 1], versionLine(version), reason: name);
    }
    final ProcessResult check = run(<String>['--check']);
    expect(check.exitCode, 0, reason: '${check.stdout}${check.stderr}');
    expect(check.stdout as String, isNot(contains('STALE')));
  });

  test('比本 checkout 新的块原样保留，不降级', () {
    final String hooks = installOk();
    final Map<String, String> newer = <String, String>{};
    for (final String name in hookNames) {
      final File f = File('$hooks/$name');
      final String text = f
          .readAsStringSync()
          .replaceFirst(versionLine(version), versionLine(version + 1))
          .replaceFirst('_fushi_', '# a newer block\n_fushi_');
      f.writeAsStringSync(text);
      newer[name] = text;
    }
    final ProcessResult r = run(const <String>[]);
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    for (final String name in hookNames) {
      expect(
        File('$hooks/$name').readAsStringSync(),
        newer[name],
        reason: '$name：较新的块（v${version + 1}）被旧安装器换掉了\n${r.stdout}',
      );
    }
    expect(r.stdout as String, contains('is newer than this checkout'));
  });

  test('--check 只读：认出缺失 / 无版本 / 旧版本的块，退出 3，不写钩子与配置', () {
    // 全新仓库：没有钩子，也没注册合并驱动。
    final ProcessResult fresh = run(<String>['--check']);
    expect(fresh.exitCode, 3, reason: '${fresh.stdout}${fresh.stderr}');
    expect(
      RegExp(
        r'^STALE ',
        multiLine: true,
      ).allMatches(fresh.stdout as String).length,
      hookNames.length,
      reason: '${fresh.stdout}',
    );
    expect(
      (git(<String>['config', '--get', 'merge.fushi-i18n-json.driver']).stdout
              as String)
          .trim(),
      isEmpty,
      reason: '--check 写了 git 配置',
    );

    final String hooks = installOk();
    // 版本出现之前的安装器写的块：同一对标记，没有版本行。
    final File postCheckout = File('$hooks/post-checkout');
    final String legacy = postCheckout.readAsStringSync().replaceFirst(
      '${versionLine(version)}\n',
      '',
    );
    postCheckout.writeAsStringSync(legacy);
    final DateTime mtime = postCheckout.lastModifiedSync();
    final ProcessResult stale = run(<String>['--check']);
    expect(stale.exitCode, 3, reason: '${stale.stdout}${stale.stderr}');
    expect(
      stale.stdout as String,
      contains(
        'post-checkout: fushi gen-i18n block v1, this checkout writes v$version',
      ),
    );
    expect(postCheckout.readAsStringSync(), legacy, reason: '--check 改写了钩子');
    expect(postCheckout.lastModifiedSync(), mtime);

    installOk();
    expect(run(<String>['--check']).exitCode, 0, reason: '重装后块应是最新');
  });

  test('checkout 后被旧安装器降级的块：gen_i18n.sh 在钩子输出里给出恢复命令', () {
    final String hooks = installOk();
    File('$repo/x').writeAsStringSync('x\n');
    expect(git(<String>['add', '-A']).exitCode, 0);
    expect(git(<String>['commit', '-q', '-m', 'x']).exitCode, 0);

    // 当前块：checkout 不提示。
    final ProcessResult clean = git(<String>['checkout', '-q', '-b', 'a']);
    expect(clean.exitCode, 0, reason: '${clean.stdout}${clean.stderr}');
    expect(clean.stderr as String, isNot(contains('install.sh')));

    // 旧安装器把 post-checkout 的块换成无版本的旧块。
    final File postCheckout = File('$hooks/post-checkout');
    postCheckout.writeAsStringSync(
      postCheckout.readAsStringSync().replaceFirst(
        '${versionLine(version)}\n',
        '',
      ),
    );
    final ProcessResult hinted = git(<String>['checkout', '-q', '-b', 'b']);
    expect(hinted.exitCode, 0, reason: '${hinted.stdout}${hinted.stderr}');
    expect(
      hinted.stderr as String,
      allOf(
        contains('Restore them: sh tool/git_hooks/install.sh'),
        contains('post-checkout: fushi gen-i18n block v1'),
      ),
      reason: '钩子块被降级后 checkout 没给出恢复提示：${hinted.stderr}',
    );
  });
}
