// tests-for-changes: fushi/lib/**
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
// tool/git_hooks/secret_guard.py（入口 secret_guard.sh）：本机 pre-commit /
// pre-merge-commit 钩子跑 staged 模式，history-guard.yml 跑 ci 模式（全树 + PR /
// push 范围内的每个提交），pre-push 门对 merge base 跑同一个 ci。本测试在临时仓里
// 真跑这个脚本与钩子，每条规则都有一个「该红」的用例（变异实测：删掉脚本里任一条
// 规则，对应用例变红）。
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../tool/baked_secrets.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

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
  for (final String name in <String>[
    'secret_guard.sh',
    'secret_guard.py',
    'install.sh',
  ]) {
    File(
      '${_repo.path}/tool/git_hooks/$name',
    ).copySync('${dir.path}/tool/git_hooks/$name');
  }
  File('${dir.path}/.gitignore').writeAsStringSync(_ignoreRule());
  Directory('${dir.path}/fushi/lib/x').createSync(recursive: true);
  File('${dir.path}/fushi/lib/x/demo_secret.example.dart').writeAsStringSync(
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

/// 跑一次守卫；返回退出码与合在一起的输出（本机写 stderr，GitHub Actions 里写
/// stdout 的 `::error`，两处都看）。
({int code, String out}) _run(Directory dir, List<String> args) {
  final ProcessResult r = Process.runSync(_bash(), <String>[
    'tool/git_hooks/secret_guard.sh',
    ...args,
  ], workingDirectory: dir.path);
  return (code: r.exitCode, out: '${r.stdout}\n${r.stderr}');
}

/// [from]（`lib/…` 下的文件）里的指令 URI [uri] 指向的 `lib/…` 路径；指向包外
/// （`dart:`、别的包）给 null。
String? _libPathOf(String from, String uri) {
  const String pkg = 'package:fushi/';
  if (uri.startsWith(pkg)) return 'lib/${uri.substring(pkg.length)}';
  if (uri.contains(':')) return null;
  final String dir = p.posix.dirname(from.replaceAll(r'\', '/'));
  return p.posix.normalize(p.posix.join(dir, uri));
}

int _guard(Directory dir, String mode) => _run(dir, <String>[mode]).code;

/// 写文件、stage、提交（钩子没装，造历史用）。
String _commitFile(Directory dir, String path, String content, String msg) {
  final File f = File('${dir.path}/$path');
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(content);
  _ok(_git(dir, <String>['add', '-f', path]), 'git add -f $path');
  _ok(_git(dir, <String>['commit', '-q', '-m', msg]), 'commit $msg');
  return '${_git(dir, <String>['rev-parse', 'HEAD']).stdout}'.trim();
}

String _head(Directory dir) =>
    '${_git(dir, <String>['rev-parse', 'HEAD']).stdout}'.trim();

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
      // 按语法树取 import / export 指令（含条件导入的各分支 URI），注释掉的指令不算；
      // `package:fushi/…` 与相对路径都解析成 lib 下的路径再判。
      final Set<String> imported = <String>{};
      for (final SourceFile e in dartSourcesUnder('lib')) {
        for (final NamespaceDirective d
            in e.unit.directives.whereType<NamespaceDirective>()) {
          for (final String? uri in <String?>[
            d.uri.stringValue,
            for (final Configuration c in d.configurations) c.uri.stringValue,
          ]) {
            final String? lib = uri == null ? null : _libPathOf(e.path, uri);
            if (lib != null && lib.endsWith('_secret.dart')) {
              imported.add(lib.substring(0, lib.length - '.dart'.length));
            }
          }
        }
      }
      expect(
        imported,
        isNotEmpty,
        reason: '一个 *_secret.dart 的 import 都没扫到，守卫空转',
      );
      final List<String> missing = <String>[
        for (final String path in imported)
          if (!File('$path.example.dart').existsSync())
            '$path.dart 缺模板 $path.example.dart',
      ];
      expect(missing, isEmpty, reason: missing.join('\n'));
    });

    test('fushi/tool/gen_i18n.dart 每次都从模板补齐缺失的密钥文件', () {
      final String gen = File('tool/gen_i18n.dart').readAsStringSync();
      expect(gen, contains("import 'baked_secrets.dart';"));
      expect(gen, contains('ensureBakedSecretFiles(app)'));
    });

    test('history-guard.yml 用 ci 模式（全树 + 本次推送 / PR 的每个提交）跑同一个脚本', () {
      final String wf = File(
        '${_repo.path}/.github/workflows/history-guard.yml',
      ).readAsStringSync();
      expect(
        wf,
        contains(r'run: bash tool/git_hooks/secret_guard.sh ci "$BASE_SHA"'),
      );
      expect(
        wf,
        contains(
          r'BASE_SHA: ${{ github.event.pull_request.base.sha || github.event.before }}',
        ),
      );
    });

    test('install.sh 把 staged 模式装进 pre-commit 与 pre-merge-commit', () {
      final String install = File(
        '${_repo.path}/tool/git_hooks/install.sh',
      ).readAsStringSync();
      expect(install, contains('for name in pre-commit pre-merge-commit; do'));
      expect(
        install,
        contains(r'bash "\$_fushi_secret_guard" staged || exit 1'),
      );
    });

    test('setup_worktree.ps1 不再用 skip-worktree 藏真值，只清旧标记', () {
      final String setup = File(
        '${_repo.path}/tool/setup_worktree.ps1',
      ).readAsStringSync();
      // 只许出现「清掉」旧标记（--no-skip-worktree），不许再设。
      expect(
        RegExp(r'update-index\s+--skip-worktree').hasMatch(setup),
        isFalse,
      );
      expect(setup, contains('update-index --no-skip-worktree'));
      expect(setup, contains('check-ignore'));
      expect(setup, contains('fushi-baked-secrets'), reason: '清标记前要先备份真值');
      // 每个 worktree 各存一份备份，谁也不覆盖谁。
      expect(setup, contains("'by-worktree'"));
      // 顺序：先把工作区写回入库内容、核对，最后才清标记——任何一步失败都不会留下
      // 「没有标记 + 真值」。
      final int restore = setup.indexOf('Write-IndexBlob -Worktree');
      final int clear = setup.indexOf('update-index --no-skip-worktree');
      expect(restore, greaterThan(0));
      expect(clear, greaterThan(restore));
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

    test('git add -f 一个 *_secret.dart：两种模式都红（内容空也红）', () {
      final Directory dir = _scratchRepo();
      // 内容故意不碰别的规则：只靠「不许跟踪 *_secret.dart」这一条判红。
      File(
        '${dir.path}/fushi/lib/x/demo_secret.dart',
      ).writeAsStringSync('// nothing yet\n');
      _ok(
        _git(dir, <String>['add', 'fushi/lib/x/demo_secret.dart']).exitCode != 0
            ? _git(dir, <String>['add', '-f', 'fushi/lib/x/demo_secret.dart'])
            : fail('.gitignore 没挡住 git add'),
        'git add -f',
      );
      expect(_guard(dir, 'staged'), 1);
      expect(_guard(dir, 'tree'), 1);
    });

    test('模板写进非空值（不是 const String 声明也算）：红', () {
      final Directory dir = _scratchRepo();
      // 不用 `const String kX = '...'`：那会同时撞上「给模板常量赋值」一条，
      // 这里只验「模板里不许有非空字符串」。
      File(
        '${dir.path}/fushi/lib/x/demo_secret.example.dart',
      ).writeAsStringSync(
        "const String kDemoKey = '';\n"
        "const List<String> kDemoList = <String>['real'];\n",
      );
      _ok(_git(dir, <String>['add', '.']), 'git add');
      final ({int code, String out}) r = _run(dir, <String>['staged']);
      expect(r.code, 1);
      expect(r.out, contains('demo_secret.example.dart:2'));
      expect(_guard(dir, 'tree'), 1);
    });

    test('模板不在 fushi/lib 下（.gitignore 规则照常在）：红', () {
      final Directory dir = _scratchRepo();
      Directory('${dir.path}/packages/p/lib').createSync(recursive: true);
      File(
        '${dir.path}/packages/p/lib/other_secret.example.dart',
      ).writeAsStringSync("const String kOther = '';\n");
      _ok(_git(dir, <String>['add', '.']), 'git add');
      expect(_guard(dir, 'staged'), 1);
      expect(_guard(dir, 'tree'), 1);
    });

    test('.gitignore 早已没有规则，这次只新增一个 fushi/lib 下的模板：红', () {
      final Directory dir = _scratchRepo();
      // 规则先在一个（没装钩子的）提交里被删掉；本次 staged 只有新模板。
      _commitFile(dir, '.gitignore', '# emptied\n', 'drop rule');
      File(
        '${dir.path}/fushi/lib/x/more_secret.example.dart',
      ).writeAsStringSync("const String kMore = '';\n");
      _ok(
        _git(dir, <String>['add', 'fushi/lib/x/more_secret.example.dart']),
        'git add',
      );
      final ({int code, String out}) r = _run(dir, <String>['staged']);
      expect(r.code, 1);
      expect(r.out, contains('more_secret.example.dart'));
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

    test('改名绕过：别的文件名里给模板常量赋非空值：红（相邻字符串拼接也算）', () {
      final Directory dir = _scratchRepo();
      File(
        '${dir.path}/fushi/lib/x/demo_secrets.dart',
      ).writeAsStringSync("const String kDemoKey = 'real';\n");
      File('${dir.path}/fushi/lib/x/logic.dart').writeAsStringSync(
        "final int a = 1;\nconst String kDemoKey = 're' 'al';\n",
      );
      _ok(_git(dir, <String>['add', '.']), 'git add');
      final ({int code, String out}) staged = _run(dir, <String>['staged']);
      expect(staged.code, 1);
      expect(staged.out, contains('fushi/lib/x/demo_secrets.dart:1'));
      expect(staged.out, contains('fushi/lib/x/logic.dart:2'));
      expect(_guard(dir, 'tree'), 1);
    });

    test('模板常量赋空值、比较、注释里提到：绿', () {
      final Directory dir = _scratchRepo();
      File('${dir.path}/fushi/lib/x/use.dart').writeAsStringSync(
        "// kDemoKey = 'documented here';\n"
        "const String kDemoKey = '';\n"
        "bool has() => kDemoKey == 'x' || kDemoKey.isNotEmpty;\n",
      );
      _ok(_git(dir, <String>['add', '.']), 'git add');
      final ({int code, String out}) r = _run(dir, <String>['staged']);
      expect(r.code, 0, reason: r.out);
      expect(_guard(dir, 'tree'), 0);
    });

    test("模板里 ''' 多行字符串藏值：红，报文件里的真实行号", () {
      final Directory dir = _scratchRepo();
      File(
        '${dir.path}/fushi/lib/x/demo_secret.example.dart',
      ).writeAsStringSync(
        '// line 1\n'
        '/* line 2\n'
        '   line 3 */\n'
        "const String kDemoKey = '''\n"
        "real''';\n",
      );
      _ok(_git(dir, <String>['add', '.']), 'git add');
      final ({int code, String out}) r = _run(dir, <String>['staged']);
      expect(r.code, 1);
      expect(r.out, contains('fushi/lib/x/demo_secret.example.dart:4'));
    });

    test('模板的 /// 注释里写真值：红；普通说明文字：绿', () {
      final Directory dir = _scratchRepo();
      final File tpl = File('${dir.path}/fushi/lib/x/demo_secret.example.dart');
      tpl.writeAsStringSync(
        '/// Fill in from the provider console, e.g. https://example.com/keys.\n'
        "const String kDemoKey = '';\n",
      );
      _ok(_git(dir, <String>['add', '.']), 'git add');
      expect(_guard(dir, 'staged'), 0);
      tpl.writeAsStringSync(
        '/// key: ab12cd34ef56gh78ij90\n'
        "const String kDemoKey = '';\n",
      );
      _ok(_git(dir, <String>['add', '.']), 'git add');
      final ({int code, String out}) r = _run(dir, <String>['staged']);
      expect(r.code, 1);
      expect(r.out, contains('demo_secret.example.dart:1'));
    });

    test('.gitignore 规则按 index 判：删规则并 stage 红，只改工作树不算', () {
      final Directory dir = _scratchRepo();
      final File ignore = File('${dir.path}/.gitignore');
      ignore.writeAsStringSync('# emptied\n');
      expect(_guard(dir, 'staged'), 0, reason: '没 stage 的工作树改动不进提交');
      expect(_guard(dir, 'tree'), 0, reason: 'tree 读 index 里的 .gitignore');
      _ok(_git(dir, <String>['add', '.gitignore']), 'git add');
      expect(_guard(dir, 'staged'), 1);
      expect(_guard(dir, 'tree'), 1);
    });

    test('range / ci：提交过又删掉的真值，树是干净的但历史里有：红', () {
      final Directory dir = _scratchRepo();
      final String base = _head(dir);
      _commitFile(
        dir,
        'fushi/lib/x/demo_secret.dart',
        "const String kDemoKey = 'real';\n",
        'leak',
      );
      _ok(
        _git(dir, <String>[
          'rm',
          '-q',
          '--cached',
          'fushi/lib/x/demo_secret.dart',
        ]),
        'git rm --cached',
      );
      _ok(_git(dir, <String>['commit', '-q', '-m', 'unleak']), 'commit');
      expect(_guard(dir, 'tree'), 0);
      final ({int code, String out}) range = _run(dir, <String>[
        'range',
        base,
        'HEAD',
      ]);
      expect(range.code, 1);
      expect(range.out, contains('fushi/lib/x/demo_secret.dart'));
      expect(_run(dir, <String>['ci', base]).code, 1);
      // 推新分支时 github.event.before 是全零：只能查全树。
      expect(_run(dir, <String>['ci', '0' * 40]).code, 0);
      expect(_run(dir, <String>['range', _head(dir), 'HEAD']).code, 0);
    });

    test('range 里的合并：并入基线分支不算新内容，冲突解决写进的新值照样红', () {
      final Directory dir = _scratchRepo();
      // dev 上（基线，不在被查范围内）已经有一个违规文件。
      _ok(_git(dir, <String>['checkout', '-q', '-b', 'dev']), 'checkout dev');
      _commitFile(
        dir,
        'fushi/lib/x/legacy_secret.dart',
        '// nothing\n',
        'dev legacy',
      );
      _commitFile(dir, 'shared.txt', 'dev\n', 'dev shared');
      _ok(_git(dir, <String>['checkout', '-q', 'main']), 'checkout main');
      final String base = _head(dir);
      _ok(_git(dir, <String>['checkout', '-q', '-b', 'feature']), 'feature');
      _commitFile(dir, 'feature.txt', 'f\n', 'feature work');
      // 「Merge dev into feature」：结果里的 legacy_secret.dart 等于第二父。
      _ok(
        _git(dir, <String>['merge', '-q', '--no-ff', '-m', 'merge dev', 'dev']),
        'merge dev',
      );
      final ({int code, String out}) clean = _run(dir, <String>[
        'range',
        'dev',
        'HEAD',
      ]);
      expect(clean.code, 0, reason: clean.out);

      // 冲突合并，解决时把真值写进了一个与两父都不同的文件（28ddd5347e 的形态）。
      _ok(_git(dir, <String>['checkout', '-q', '-b', 'side', base]), 'side');
      _commitFile(dir, 'shared.txt', 'side\n', 'side shared');
      _ok(_git(dir, <String>['checkout', '-q', 'feature']), 'feature');
      final String before = _head(dir);
      expect(
        _git(dir, <String>['merge', '-q', 'side']).exitCode,
        isNot(0),
        reason: '应当冲突',
      );
      File('${dir.path}/shared.txt').writeAsStringSync('resolved\n');
      File(
        '${dir.path}/fushi/lib/x/demo_secret.example.dart',
      ).writeAsStringSync("const String kDemoKey = '';\n");
      File(
        '${dir.path}/fushi/lib/x/logic.dart',
      ).writeAsStringSync("const String kDemoKey = 'resolved-real';\n");
      _ok(_git(dir, <String>['add', '-A']), 'git add');
      _ok(_git(dir, <String>['commit', '-q', '-m', 'merge side']), 'commit');
      final ({int code, String out}) red = _run(dir, <String>[
        'range',
        before,
        'HEAD',
      ]);
      expect(red.code, 1);
      expect(red.out, contains('fushi/lib/x/logic.dart:1'));
    });

    test('range：改一个基线里早已违规的文件，不把旧违规算成这个提交的', () {
      final Directory dir = _scratchRepo();
      _commitFile(
        dir,
        'fushi/lib/x/old.dart',
        "const String kDemoKey = 'old-real';\n",
        'old leak (already public)',
      );
      final String base = _head(dir);
      _commitFile(
        dir,
        'fushi/lib/x/old.dart',
        "const String kDemoKey = 'old-real';\nfinal int touched = 1;\n",
        'touch',
      );
      final ({int code, String out}) r = _run(dir, <String>[
        'range',
        base,
        'HEAD',
      ]);
      expect(r.code, 0, reason: r.out);
      _commitFile(
        dir,
        'fushi/lib/x/old.dart',
        "const String kDemoKey = 'new-real';\n",
        'change value',
      );
      expect(_run(dir, <String>['range', base, 'HEAD']).code, 1);
    });

    test('ci：BASE 不是本仓的提交（force push 后的 before）判红，不退回只查树', () {
      final Directory dir = _scratchRepo();
      final ({int code, String out}) r = _run(dir, <String>['ci', 'ab' * 20]);
      expect(r.code, 1);
      expect(r.out, contains('is not a commit'));
      expect(_run(dir, <String>['ci', '']).code, 0);
    });

    test('本机真值出现在任何被跟踪文件里（yaml、换了常量名）：红，且不打印真值', () {
      final Directory dir = _scratchRepo();
      final String value = 'local-${'x9' * 6}';
      File(
        '${dir.path}/fushi/lib/x/demo_secret.dart',
      ).writeAsStringSync("const String kDemoKey = '$value';\n");
      File('${dir.path}/config.yaml').writeAsStringSync('a: 1\nkey: $value\n');
      File('${dir.path}/fushi/lib/x/other.dart').writeAsStringSync(
        "const Map<String, String> m = <String, String>{'k': '$value'};\n",
      );
      _ok(_git(dir, <String>['add', 'config.yaml', 'fushi/lib']), 'git add');
      final ({int code, String out}) r = _run(dir, <String>['staged']);
      expect(r.code, 1);
      expect(r.out, contains('config.yaml:2'));
      expect(r.out, contains('fushi/lib/x/other.dart:1'));
      expect(r.out, isNot(contains(value)));
      expect(_guard(dir, 'tree'), 1);
    });

    test('模板注释里纯 a-f 的 32 位十六进制串：红', () {
      final Directory dir = _scratchRepo();
      File(
        '${dir.path}/fushi/lib/x/demo_secret.example.dart',
      ).writeAsStringSync(
        '// ${'abcdef' * 6}\n'
        "const String kDemoKey = '';\n",
      );
      _ok(_git(dir, <String>['add', '.']), 'git add');
      expect(_guard(dir, 'staged'), 1);
    });

    test('blob:none 部分克隆里 range 照样读得到改动的 blob', () {
      final Directory dir = _scratchRepo();
      final String base = _head(dir);
      _commitFile(
        dir,
        'fushi/lib/x/logic.dart',
        "const String kDemoKey = 'partial-real';\n",
        'leak',
      );
      _ok(
        _git(dir, <String>['config', 'uploadpack.allowFilter', 'true']),
        'config',
      );
      _ok(
        _git(dir, <String>['config', 'uploadpack.allowAnySHA1InWant', 'true']),
        'config',
      );
      final Directory clone = Directory.systemTemp.createTempSync('sg_part_');
      addTearDown(() => clone.deleteSync(recursive: true));
      _ok(
        Process.runSync('git', <String>[
          'clone',
          '-q',
          '--no-local',
          '--filter=blob:none',
          '--no-checkout',
          dir.uri.toString(),
          '${clone.path}/c',
        ]),
        'partial clone',
      );
      final Directory c = Directory('${clone.path}/c');
      _ok(_git(c, <String>['checkout', '-q', 'main']), 'checkout');
      final ({int code, String out}) r = _run(c, <String>[
        'range',
        base,
        'HEAD',
      ]);
      expect(r.code, 1, reason: r.out);
      expect(r.out, contains('fushi/lib/x/logic.dart:1'));
    });

    test('中文、空格、引号、制表符文件名里的真值：staged / tree / range 都红', () {
      // 守卫曾用不带 -z 的 git grep 预过滤：core.quotePath 把这类路径加引号转义，
      // 与真实路径对不上，文件被当成「没命中」跳过（失效放行）。路径直接写进 index
      // （--cacheinfo），NTFS 不允许的字符（双引号、制表符）也能在 Windows 上测。
      final Directory dir = _scratchRepo();
      // Git for Windows 默认拒绝 NTFS 存不下的路径；这里只进 index、不落盘。
      _ok(_git(dir, <String>['config', 'core.protectNTFS', 'false']), 'config');
      final String base = _head(dir);
      String blob(String content) {
        final File tmp = File('${dir.path}/blob.tmp')
          ..writeAsStringSync(content);
        final ProcessResult r = _git(dir, <String>[
          'hash-object',
          '-w',
          'blob.tmp',
        ]);
        _ok(r, 'hash-object');
        tmp.deleteSync();
        return '${r.stdout}'.trim();
      }

      final Map<String, String> files = <String, String>{
        'fushi/lib/x/配置.dart': "const String kDemoKey = 'zh-real';\n",
        'docs/with space "quoted".md': 'leak: $_fakeGoogleSecret\n',
        'docs/tab\there.md': 'leak: $_fakeGoogleSecret\n',
      };
      for (final MapEntry<String, String> e in files.entries) {
        _ok(
          _git(dir, <String>[
            'update-index',
            '--add',
            '--cacheinfo',
            '100644,${blob(e.value)},${e.key}',
          ]),
          'update-index ${e.key}',
        );
      }
      for (final String mode in <String>['staged', 'tree']) {
        final ({int code, String out}) r = _run(dir, <String>[mode]);
        expect(r.code, 1, reason: '$mode\n${r.out}');
        expect(r.out, contains('配置.dart:1'), reason: mode);
        expect(r.out, contains('with space "quoted".md:1'), reason: mode);
        expect(r.out, contains('tab\there.md:1'), reason: mode);
      }
      _ok(_git(dir, <String>['commit', '-q', '-m', 'odd names']), 'commit');
      final ({int code, String out}) range = _run(dir, <String>[
        'range',
        base,
        'HEAD',
      ]);
      expect(range.code, 1);
      expect(range.out, contains('配置.dart:1'));
      expect(range.out, contains('tab\there.md:1'));
    });

    test(
      'promisor-only clone batches historical blobs and rejects a reverted value',
      () {
        final Directory dir = _scratchRepo();
        final String base = _git(dir, <String>[
          'rev-parse',
          'HEAD',
        ]).stdout.toString().trim();
        _ok(
          _git(dir, <String>['config', 'uploadpack.allowFilter', 'true']),
          'enable filtering',
        );
        _ok(
          _git(dir, <String>[
            'config',
            'uploadpack.allowAnySHA1InWant',
            'true',
          ]),
          'enable blob requests',
        );
        for (int i = 0; i < 4; i++) {
          File(p.join(dir.path, 'sample.dart')).writeAsStringSync(
            i == 1
                ? "const String kDemoKey = 'fixture';\n"
                : '// revision $i\n',
          );
          _ok(_git(dir, <String>['add', 'sample.dart']), 'stage');
          _ok(_git(dir, <String>['commit', '-qm', 'revision $i']), 'commit');
        }
        final Directory clone = Directory.systemTemp.createTempSync(
          'guard_partial_',
        );
        addTearDown(() => clone.deleteSync(recursive: true));
        _ok(
          _git(dir, <String>[
            'clone',
            '--filter=blob:none',
            dir.uri.toString(),
            clone.path,
          ]),
          'partial clone',
        );
        _git(clone, <String>['config', '--unset', 'extensions.partialclone']);
        expect(
          _git(clone, <String>[
            'config',
            '--get',
            'extensions.partialclone',
          ]).exitCode,
          1,
        );
        final File trace = File(p.join(clone.path, '.git', 'trace.json'));
        final ProcessResult result = Process.runSync(
          _bash(),
          <String>['tool/git_hooks/secret_guard.sh', 'ci', base],
          workingDirectory: clone.path,
          environment: <String, String>{
            'GIT_TRACE2_EVENT': trace.path.replaceAll('\\', '/'),
          },
        );
        expect(result.exitCode, 1);
        expect('${result.stdout}${result.stderr}', contains('sample.dart:1'));
        final int fetches = trace.readAsLinesSync().where((String line) {
          final Map<String, dynamic> event =
              jsonDecode(line) as Map<String, dynamic>;
          return event['event'] == 'cmd_name' && event['name'] == 'fetch';
        }).length;
        expect(fetches, 1);
      },
    );

    test('取路径的 git 调用只经 git_paths()（强制 -z），源码里没有别的入口', () {
      final String src = File(
        '${_repo.path}/tool/git_hooks/secret_guard.py',
      ).readAsStringSync();
      const String pathCommands =
          'ls-files|ls-tree|diff-tree|diff-index|diff|grep|log|show|status';
      // git('<取路径的子命令>', ...) 与 ['git', '<取路径的子命令>', ...] 都不许出现。
      final List<String> bypass = <String>[
        for (final RegExpMatch m in RegExp(
          "(?:\\bgit\\(\\s*|\\[\\s*'git'\\s*,\\s*)'($pathCommands)'",
        ).allMatches(src))
          m.group(0)!,
      ];
      expect(bypass, isEmpty, reason: '应改用 git_paths()：$bypass');
      // -z 只在 git_paths() 里出现一次。
      expect("'-z'".allMatches(src).length, 1);
      expect(src, contains("['git', sub, '-z', *args]"));
      // git() 遇到取路径的子命令直接报错，运行期也绕不过去。
      expect(src, contains('names paths: use git_paths()'));
    });

    test('用法错误：64', () {
      final Directory dir = _scratchRepo();
      expect(_run(dir, <String>['bogus']).code, 64);
      expect(_run(dir, <String>['range', 'HEAD']).code, 64);
    });

    test('装上钩子后，带真值的普通提交与合并提交都被 git 拒绝', () {
      final Directory dir = _scratchRepo();
      // 先（钩子还没装时）造一条带进密钥文件的 side 分支，给下面的自动合并用。
      _ok(_git(dir, <String>['checkout', '-q', '-b', 'side']), 'checkout');
      File(
        '${dir.path}/fushi/lib/x/side_secret.dart',
      ).writeAsStringSync("const String kSide = 'real';\n");
      _ok(
        _git(dir, <String>['add', '-f', 'fushi/lib/x/side_secret.dart']),
        'git add -f',
      );
      _ok(_git(dir, <String>['commit', '-q', '-m', 'side']), 'commit side');
      _ok(_git(dir, <String>['checkout', '-q', 'main']), 'checkout main');
      File('${dir.path}/main.txt').writeAsStringSync('main\n');
      _ok(_git(dir, <String>['add', 'main.txt']), 'git add');
      _ok(_git(dir, <String>['commit', '-q', '-m', 'main']), 'commit main');

      final ProcessResult install = Process.runSync(_bash(), <String>[
        'tool/git_hooks/install.sh',
      ], workingDirectory: dir.path);
      _ok(install, 'install.sh');

      // 普通提交（2026-12-01 那次是冲突合并后 `git add -u && git commit`，走 pre-commit）。
      File(
        '${dir.path}/fushi/lib/x/demo_secret.dart',
      ).writeAsStringSync("const String kDemoKey = 'real';\n");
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
      expect(
        '${commit.stdout}\n${commit.stderr}',
        contains('demo_secret.dart'),
      );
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
