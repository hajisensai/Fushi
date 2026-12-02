// 守卫：烘进包里的密钥（`*_secret.dart`）不入库，且 git 本身拒收。
//
// 起因（2026-12-02）：真值以前放在「入库占位 + 本机 `git update-index
// --skip-worktree`」里。skip-worktree 只是本 worktree index 里的一个标志：
// 2026-12-01 合并 #4668 时 tool/setup_worktree.ps1 在后台跑、前台同时 `git merge`，
// 两边并发写 index，标志被冲掉；真值从此是普通的本地修改，`git add -u && git commit`
// 就把日志上传 token 提交进了 develop（28ddd5347e）。Google OAuth secret 早在
// 5fd180a60b（同为合并提交）就这样进了库。
//
// 现在的结构：真值文件 `fushi/lib/**/*_secret.dart` 被 .gitignore 忽略、从不入库；
// 入库的只有同目录的 `*_secret.example.dart`（全空值），缺文件时
// fushi/tool/gen_i18n.dart 经 fushi/tool/baked_secrets.dart 从模板生成。规则只有一份
// tool/git_hooks/secret_guard.sh：本机 pre-commit / pre-merge-commit 钩子跑 staged
// 模式，history-guard.yml 跑 tree 模式。本测试在临时仓里真跑这个脚本与钩子，
// 每条规则都有一个「该红」的用例（变异实测：删掉脚本里任一条规则，对应用例变红）。
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/baked_secrets.dart';

/// 仓库根（本测试从 `fushi/` 下跑）。
final Directory _repo = Directory.current.parent;

/// Git Bash on Windows (never the WSL `bash.exe` System32 may put first),
/// `bash` elsewhere.
String _bash() {
  if (!Platform.isWindows) return 'bash';
  final String exec =
      '${Process.runSync('git', <String>['--exec-path']).stdout}'.trim();
  final String root = File(exec).parent.parent.parent.path;
  return '$root/bin/bash.exe';
}

ProcessResult _git(Directory dir, List<String> args) =>
    Process.runSync('git', args, workingDirectory: dir.path);

void _ok(ProcessResult r, String what) {
  expect(r.exitCode, 0, reason: '$what 失败：\n${r.stdout}\n${r.stderr}');
}

/// 一个带 secret_guard.sh / install.sh、.gitignore 规则与一个空模板的临时仓。
Directory _scratchRepo() {
  final Directory dir = Directory.systemTemp.createTempSync('secret_guard_');
  addTearDown(() => dir.deleteSync(recursive: true));
  _ok(_git(dir, <String>['init', '-q', '-b', 'main']), 'git init');
  _ok(_git(dir, <String>['config', 'user.email', 't@example.com']), 'config');
  _ok(_git(dir, <String>['config', 'user.name', 't']), 'config');
  _ok(_git(dir, <String>['config', 'core.autocrlf', 'false']), 'config');
  Directory('${dir.path}/tool/git_hooks').createSync(recursive: true);
  for (final String name in <String>['secret_guard.sh', 'install.sh']) {
    File(
      '${_repo.path}/tool/git_hooks/$name',
    ).copySync('${dir.path}/tool/git_hooks/$name');
  }
  File('${dir.path}/.gitignore').writeAsStringSync(_ignoreRule());
  Directory('${dir.path}/fushi/lib/x').createSync(recursive: true);
  File(
    '${dir.path}/fushi/lib/x/demo_secret.example.dart',
  ).writeAsStringSync(
    "// 模板：真值放 'demo_secret.dart'（注释里的引号不算）。\n"
    "const String kDemoKey = '';\n",
  );
  _ok(_git(dir, <String>['add', '.']), 'git add');
  _ok(_git(dir, <String>['commit', '-q', '-m', 'init']), 'git commit');
  return dir;
}

/// 本仓 .gitignore 里管密钥文件的那一行（临时仓用同一行，而不是另写一份）。
String _ignoreRule() {
  final String line = File('${_repo.path}/.gitignore')
      .readAsLinesSync()
      .singleWhere(
        (String l) => l.trim() == '/fushi/lib/**/*_secret.dart',
        orElse: () => fail('.gitignore 里没有 /fushi/lib/**/*_secret.dart 这一行'),
      );
  return '$line\n';
}

int _guard(Directory dir, String mode) => Process.runSync(_bash(), <String>[
  'tool/git_hooks/secret_guard.sh',
  mode,
], workingDirectory: dir.path).exitCode;

/// 运行时拼出来的假 Google secret（源码里不出现完整形态，免得本文件自己被扫中）。
final String _fakeGoogleSecret = 'GOCSPX-${'a1B2' * 7}';

void main() {
  group('本仓现状', () {
    test('没有被跟踪的 *_secret.dart，模板全空，目标全被忽略（secret_guard.sh tree）', () {
      final ProcessResult r = Process.runSync(_bash(), <String>[
        'tool/git_hooks/secret_guard.sh',
        'tree',
      ], workingDirectory: _repo.path);
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    });

    test('lib 里 import 的每个 *_secret.dart 都有入库模板（否则 fresh clone 编不过）', () {
      final RegExp import = RegExp(
        r"""^import 'package:fushi/(src/[^']*_secret)\.dart';""",
        multiLine: true,
      );
      final Set<String> imported = <String>{};
      for (final FileSystemEntity e in Directory(
        'lib',
      ).listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        for (final RegExpMatch m in import.allMatches(e.readAsStringSync())) {
          imported.add(m.group(1)!);
        }
      }
      expect(imported, isNotEmpty, reason: '一个 *_secret.dart 的 import 都没扫到，守卫空转');
      final List<String> missing = <String>[
        for (final String path in imported)
          if (!File('lib/${path}.example.dart').existsSync())
            'lib/$path.dart 缺模板 lib/$path.example.dart',
      ];
      expect(missing, isEmpty, reason: missing.join('\n'));
    });

    test('fushi/tool/gen_i18n.dart 每次都从模板补齐缺失的密钥文件', () {
      final String gen = File('tool/gen_i18n.dart').readAsStringSync();
      expect(gen, contains("import 'baked_secrets.dart';"));
      expect(gen, contains('ensureBakedSecretFiles(app)'));
    });

    test('history-guard.yml 用 tree 模式跑同一个脚本', () {
      final String wf = File(
        '${_repo.path}/.github/workflows/history-guard.yml',
      ).readAsStringSync();
      expect(wf, contains('run: bash tool/git_hooks/secret_guard.sh tree'));
    });

    test('install.sh 把 staged 模式装进 pre-commit 与 pre-merge-commit', () {
      final String install = File(
        '${_repo.path}/tool/git_hooks/install.sh',
      ).readAsStringSync();
      expect(install, contains('for name in pre-commit pre-merge-commit; do'));
      expect(install, contains(r'bash "\$_fushi_secret_guard" staged || exit 1'));
    });

    test('setup_worktree.ps1 不再用 skip-worktree 藏真值', () {
      final String setup = File(
        '${_repo.path}/tool/setup_worktree.ps1',
      ).readAsStringSync();
      expect(setup, isNot(contains('update-index --skip-worktree')));
      expect(setup, contains('check-ignore'));
    });
  });

  group('ensureBakedSecretFiles', () {
    test('缺文件时从模板生成，已有文件（本机真值）不动', () {
      final Directory app = Directory.systemTemp.createTempSync('baked_app_');
      addTearDown(() => app.deleteSync(recursive: true));
      Directory('${app.path}/lib/a').createSync(recursive: true);
      File(
        '${app.path}/lib/a/one_secret.example.dart',
      ).writeAsStringSync("const String kOne = '';\n");
      File(
        '${app.path}/lib/a/two_secret.example.dart',
      ).writeAsStringSync("const String kTwo = '';\n");
      final File keep = File('${app.path}/lib/a/two_secret.dart')
        ..writeAsStringSync("const String kTwo = 'local-real';\n");

      final List<File> written = ensureBakedSecretFiles(app);
      expect(written.map((File f) => f.uri.pathSegments.last), <String>[
        'one_secret.dart',
      ]);
      final String one = File(
        '${app.path}/lib/a/one_secret.dart',
      ).readAsStringSync();
      expect(one, startsWith('// Generated from one_secret.example.dart'));
      expect(one, endsWith("const String kOne = '';\n"));
      expect(keep.readAsStringSync(), "const String kTwo = 'local-real';\n");
      expect(ensureBakedSecretFiles(app), isEmpty, reason: '第二次应是空操作');
    });
  });

  group('secret_guard.sh（临时仓里真跑）', () {
    test('干净仓：staged / tree 都绿', () {
      final Directory dir = _scratchRepo();
      expect(_guard(dir, 'tree'), 0);
      expect(_guard(dir, 'staged'), 0);
    });

    test('git add -f 一个 *_secret.dart：两种模式都红', () {
      final Directory dir = _scratchRepo();
      File(
        '${dir.path}/fushi/lib/x/demo_secret.dart',
      ).writeAsStringSync("const String kDemoKey = 'real';\n");
      _ok(
        _git(dir, <String>['add', 'fushi/lib/x/demo_secret.dart']).exitCode != 0
            ? _git(dir, <String>['add', '-f', 'fushi/lib/x/demo_secret.dart'])
            : fail('.gitignore 没挡住 git add'),
        'git add -f',
      );
      expect(_guard(dir, 'staged'), 1);
      expect(_guard(dir, 'tree'), 1);
    });

    test('模板写进非空值：红', () {
      final Directory dir = _scratchRepo();
      File(
        '${dir.path}/fushi/lib/x/demo_secret.example.dart',
      ).writeAsStringSync("const String kDemoKey = 'real';\n");
      _ok(_git(dir, <String>['add', '.']), 'git add');
      expect(_guard(dir, 'staged'), 1);
      expect(_guard(dir, 'tree'), 1);
    });

    test('模板的目标路径没被 .gitignore 盖住：红', () {
      final Directory dir = _scratchRepo();
      File('${dir.path}/.gitignore').writeAsStringSync('');
      Directory('${dir.path}/packages/p/lib').createSync(recursive: true);
      File(
        '${dir.path}/packages/p/lib/other_secret.example.dart',
      ).writeAsStringSync("const String kOther = '';\n");
      _ok(_git(dir, <String>['add', '.']), 'git add');
      expect(_guard(dir, 'staged'), 1);
    });

    test('任何文件里出现 Google OAuth client secret：红', () {
      final Directory dir = _scratchRepo();
      File(
        '${dir.path}/notes.md',
      ).writeAsStringSync('leaked: $_fakeGoogleSecret\n');
      _ok(_git(dir, <String>['add', 'notes.md']), 'git add');
      expect(_guard(dir, 'staged'), 1);
      expect(_guard(dir, 'tree'), 1);
    });

    test('装上钩子后，带真值的普通提交与合并提交都被 git 拒绝', () {
      final Directory dir = _scratchRepo();
      // 先（钩子还没装时）造一条带进密钥文件的 side 分支，给下面的自动合并用。
      _ok(_git(dir, <String>['checkout', '-q', '-b', 'side']), 'checkout');
      File(
        '${dir.path}/fushi/lib/x/side_secret.dart',
      ).writeAsStringSync("const String kSide = 'real';
");
      _ok(
        _git(dir, <String>['add', '-f', 'fushi/lib/x/side_secret.dart']),
        'git add -f',
      );
      _ok(_git(dir, <String>['commit', '-q', '-m', 'side']), 'commit side');
      _ok(_git(dir, <String>['checkout', '-q', 'main']), 'checkout main');
      File('${dir.path}/main.txt').writeAsStringSync('main
');
      _ok(_git(dir, <String>['add', 'main.txt']), 'git add');
      _ok(_git(dir, <String>['commit', '-q', '-m', 'main']), 'commit main');

      final ProcessResult install = Process.runSync(_bash(), <String>[
        'tool/git_hooks/install.sh',
      ], workingDirectory: dir.path);
      _ok(install, 'install.sh');

      // 普通提交（2026-12-01 那次是冲突合并后 `git add -u && git commit`，走 pre-commit）。
      File(
        '${dir.path}/fushi/lib/x/demo_secret.dart',
      ).writeAsStringSync("const String kDemoKey = 'real';
");
      _ok(
        _git(dir, <String>['add', '-f', 'fushi/lib/x/demo_secret.dart']),
        'git add -f',
      );
      final ProcessResult commit = _git(dir, <String>[
        'commit',
        '-q',
        '-m',
        'leak',
      ]);
      expect(commit.exitCode, isNot(0), reason: 'pre-commit 没拦住');
      expect('${commit.stderr}', contains('secret guard (staged)'));
      _ok(
        _git(dir, <String>[
          'rm',
          '-q',
          '--cached',
          'fushi/lib/x/demo_secret.dart',
        ]),
        'git rm --cached',
      );

      // 自动提交的合并走 pre-merge-commit。
      final ProcessResult merge = _git(dir, <String>[
        'merge',
        '--no-ff',
        '-m',
        'merge side',
        'side',
      ]);
      expect(merge.exitCode, isNot(0), reason: 'pre-merge-commit 没拦住');
      expect(
        _git(dir, <String>[
          'rev-parse',
          '-q',
          '--verify',
          'MERGE_HEAD',
        ]).exitCode,
        0,
        reason: '合并应停在未提交状态',
      );
    });
  });
}
