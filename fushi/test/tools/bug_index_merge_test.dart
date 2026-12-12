// docs/BUGS.md 的合并驱动（`tool/bug.dart merge-index`，`.gitattributes` 的
// `merge=fushi-bugs-index`）。
//
// 背景（PR #4759 复审）：索引是生成物，以前按 `merge=union` 逐行并集合并——两边各加一条
// bug 时两边的「共 N 条」计数行都留下（develop 上一度攒到 16 行），两边都带进同一条时
// 那一行重复（BUG-5653 两行）。合并驱动按索引行的键（文件名）三方合并，计数行与行序
// 重新生成：合并结果与在合并后的 docs/bugs/ 上 reindex 逐字节相同（`check --index` 通过）。
//
// 下面的临时 git 仓库只是 fixture，守的是 `tool/bug.dart`。
// tests-for-changes-ignore: docs/BUGS.md docs/bugs
//
// ignore_for_file: always_use_package_imports

import 'dart:io';

import 'package:test/test.dart';

import '../../../tool/bug.dart' as bug;

const String _shell =
    '# Bug 跟踪\n\n---\n\n'
    '<!-- BUGS-INDEX:BEGIN -->\n<!-- BUGS-INDEX:END -->\n';

String _row(int n, String slug, {bool fixed = false, String? title}) =>
    '| [BUG-${n.toString().padLeft(3, '0')}](bugs/BUG-${n.toString().padLeft(3, '0')}-$slug.md)'
    ' | ${fixed ? '✅' : '🚧'} | 🚧 | ${title ?? slug} |';

/// 一份 docs/BUGS.md：头部 [header]（默认 `# Bug 跟踪`）+ 按给定顺序的索引行 + 任意
/// 多余的计数行（模拟按行合并留下的残渣）。
String _doc(
  List<String> rows, {
  String header = '# Bug 跟踪',
  List<int> extraCounts = const <int>[],
}) =>
    '$header\n\n---\n\n<!-- BUGS-INDEX:BEGIN -->\n\n'
    '${<String>[for (final int c in extraCounts) '> 共 $c 条。点号进各自文件。'].join('\n')}'
    '${extraCounts.isEmpty ? '' : '\n'}'
    '> 共 ${rows.length} 条。点号进各自文件。\n\n'
    '| BUG | 修复 | 测试 | 标题 |\n|---|:--:|:--:|---|\n'
    '${rows.join('\n')}\n\n<!-- BUGS-INDEX:END -->\n';

bug.TextMergeResult _noTextMerge(String o, String a, String b) =>
    throw StateError('marker 之外两边都改了才该走到这里');

bug.BugIndexMergeResult _merge(String base, String ours, String theirs) =>
    bug.mergeBugIndex(base, ours, theirs, mergeText: _noTextMerge)!;

/// 索引区里的表行（按出现顺序）。
List<String> _rows(String text) =>
    text.split('\n').where((String l) => l.startsWith('| [BUG-')).toList();

/// 索引区里的计数行。
List<String> _counts(String text) =>
    text.split('\n').where((String l) => l.startsWith('> 共 ')).toList();

void main() {
  group('mergeBugIndex：按索引行三方合并', () {
    test('两边各加一条：计数行只有一行且等于行数，行按号降序', () {
      final String base = _doc(<String>[_row(1, 'a')]);
      final String ours = _doc(<String>[_row(2, 'b'), _row(1, 'a')]);
      final String theirs = _doc(<String>[_row(3, 'c'), _row(1, 'a')]);
      final bug.BugIndexMergeResult r = _merge(base, ours, theirs);
      expect(r.conflicts, isEmpty);
      expect(r.outsideConflicted, isFalse);
      expect(_counts(r.text), <String>['> 共 3 条。点号进各自文件。']);
      expect(_rows(r.text), <String>[_row(3, 'c'), _row(2, 'b'), _row(1, 'a')]);
    });

    test('两边都带进同一条（各自还加了别的）：那一行只留一份', () {
      // BUG-5653 的形状：分支加了 X，集成分支先合过它，两边再合到一起时 X 在两边都是新增。
      final String base = _doc(<String>[_row(1, 'a')]);
      final String ours = _doc(<String>[
        _row(5, 'x'),
        _row(2, 'b'),
        _row(1, 'a'),
      ]);
      final String theirs = _doc(<String>[
        _row(6, 'y'),
        _row(5, 'x'),
        _row(1, 'a'),
      ]);
      final bug.BugIndexMergeResult r = _merge(base, ours, theirs);
      expect(r.conflicts, isEmpty);
      expect(_rows(r.text), <String>[
        _row(6, 'y'),
        _row(5, 'x'),
        _row(2, 'b'),
        _row(1, 'a'),
      ]);
      expect(_counts(r.text), hasLength(1));
    });

    test('一边改状态、一边加行：两处改动都在；改号（删旧键加新键）照样收进来', () {
      final String base = _doc(<String>[_row(2, 'b'), _row(1, 'a')]);
      final String ours = _doc(<String>[
        _row(2, 'b'),
        _row(1, 'a', fixed: true),
      ]);
      final String theirs = _doc(<String>[
        _row(7, 'b'),
        _row(3, 'c'),
        _row(1, 'a'),
      ]);
      final bug.BugIndexMergeResult r = _merge(base, ours, theirs);
      expect(r.conflicts, isEmpty);
      expect(_rows(r.text), <String>[
        _row(7, 'b'),
        _row(3, 'c'),
        _row(1, 'a', fixed: true),
      ]);
    });

    test('上一轮按行合并留下的多余计数行与重复行在合并里一并清掉', () {
      final String base = _doc(<String>[_row(1, 'a')]);
      final String ours = _doc(
        <String>[_row(2, 'b'), _row(2, 'b'), _row(1, 'a')],
        extraCounts: <int>[9, 4],
      );
      final String theirs = _doc(<String>[_row(1, 'a')]);
      final bug.BugIndexMergeResult r = _merge(base, ours, theirs);
      expect(_counts(r.text), <String>['> 共 2 条。点号进各自文件。']);
      expect(_rows(r.text), <String>[_row(2, 'b'), _row(1, 'a')]);
    });

    test('同号撞号的两份按文件名排，与 reindex 同序', () {
      final String base = _doc(<String>[]);
      final String ours = _doc(<String>[_row(4, 'zeta')]);
      final String theirs = _doc(<String>[_row(4, 'alpha')]);
      expect(_rows(_merge(base, ours, theirs).text), <String>[
        _row(4, 'alpha'),
        _row(4, 'zeta'),
      ]);
    });

    test('两边把同一行改得不一样（含一删一改）：记冲突、两边都留在冲突块里', () {
      final String base = _doc(<String>[_row(2, 'b'), _row(1, 'a')]);
      final String ours = _doc(<String>[
        _row(2, 'b', title: 'mine'),
        _row(1, 'a', fixed: true),
      ]);
      final String theirs = _doc(<String>[_row(2, 'b', title: 'theirs')]);
      final bug.BugIndexMergeResult r = _merge(base, ours, theirs);
      expect(r.conflicts, <String>['BUG-001-a.md', 'BUG-002-b.md']);
      expect(
        r.text,
        contains(
          '<<<<<<< ours\n${_row(2, 'b', title: 'mine')}\n=======\n'
          '${_row(2, 'b', title: 'theirs')}\n>>>>>>> theirs',
        ),
      );
      expect(
        r.text,
        contains(
          '<<<<<<< ours\n${_row(1, 'a', fixed: true)}\n=======\n>>>>>>> theirs',
        ),
      );
    });

    test('头部约定一边改、索引另一边改：各取改了的那边；两边都改交给文本三方合并', () {
      final String base = _doc(<String>[_row(1, 'a')]);
      final String ours = _doc(<String>[_row(1, 'a')], header: '# Bug 跟踪（新约定）');
      final String theirs = _doc(<String>[_row(2, 'b'), _row(1, 'a')]);
      final bug.BugIndexMergeResult r = _merge(base, ours, theirs);
      expect(r.text, startsWith('# Bug 跟踪（新约定）\n'));
      expect(_rows(r.text), <String>[_row(2, 'b'), _row(1, 'a')]);

      final List<(String, String, String)> seen = <(String, String, String)>[];
      final bug.BugIndexMergeResult both = bug.mergeBugIndex(
        base,
        ours,
        _doc(<String>[_row(1, 'a')], header: '# Bug 跟踪（另一版）'),
        mergeText: (String o, String a, String b) {
          seen.add((o, a, b));
          return (text: a, conflicted: true);
        },
      )!;
      expect(seen, hasLength(1));
      expect(both.outsideConflicted, isTrue);
    });

    test('有一边拆不开（缺 marker / 已带冲突标记）：返回 null，交回按行合并', () {
      final String ok = _doc(<String>[_row(1, 'a')]);
      expect(
        bug.mergeBugIndex(ok, '# 没有 marker\n', ok, mergeText: _noTextMerge),
        isNull,
      );
      expect(
        bug.mergeBugIndex(
          ok,
          ok.replaceFirst(
            '# Bug 跟踪',
            '<<<<<<< ours\n# Bug\n=======\n# B\n>>>>>>> theirs',
          ),
          ok,
          mergeText: _noTextMerge,
        ),
        isNull,
      );
    });
  });

  group('真 git 仓库：驱动接上后合并结果与 reindex 逐字节相同', () {
    // 与 tool/git_hooks/install.sh 注册的命令同形：经入口脚本（它先清掉 git 传给
    // 驱动的 GIT_DIR 等变量、只起 SDK 自带的 dart），不直接 `dart tool/bug.dart`
    // （守卫 fushi/test/tools/git_entry_env_test.dart）。
    final String entry = File(
      '../tool/git_hooks/bugs_index_merge_driver.sh',
    ).absolute.path.replaceAll('\\', '/');

    /// 种子 BUG-001；feature 加 BUG-003 / BUG-004（两边计数不同），main 加 BUG-002 并把 BUG-001 标修复，各自
    /// reindex 后提交，再在 main 上合 feature。返回合并退出码与仓库根。
    (int, Directory) mergeWith(String attributes) {
      final Directory root = Directory.systemTemp.createTempSync(
        'bug_index_merge_',
      );
      addTearDown(() {
        try {
          root.deleteSync(recursive: true);
        } on FileSystemException {
          // Windows 上 git 进程句柄偶尔滞留，清理失败不影响断言。
        }
      });
      void write(String rel, String content) {
        final File f = File('${root.path}/$rel');
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(content);
      }

      ProcessResult git(List<String> args) => Process.runSync('git', <String>[
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@t',
        '-c',
        'commit.gpgsign=false',
        ...args,
      ], workingDirectory: root.path);

      void reindex() => bug.runInBugRepoScope(
        () {
          bug.bugRepoRoot = root.path;
          bug.cmdReindex();
        },
        logOut: (_) {},
        logWarn: (_) {},
      );

      String doc(int n, String title, {bool fixed = false}) =>
          '## BUG-${n.toString().padLeft(3, '0')} · $title\n'
          '- **[${fixed ? 'x' : ' '}] ① ${fixed ? '已修复' : '未修复'}** —\n';

      expect(git(<String>['init', '-q', '-b', 'main']).exitCode, 0);
      git(<String>['config', 'core.autocrlf', 'false']);
      git(<String>[
        'config',
        'merge.fushi-bugs-index.driver',
        'sh "$entry" %O %A %B',
      ]);
      write('.gitattributes', attributes);
      write('docs/BUGS.md', _shell);
      write('docs/bugs/BUG-001-seed.md', doc(1, '种子'));
      reindex();
      git(<String>['add', '-A']);
      git(<String>['commit', '-qm', 'seed']);

      git(<String>['checkout', '-q', '-b', 'feature']);
      write('docs/bugs/BUG-003-theirs.md', doc(3, '他们的'));
      write('docs/bugs/BUG-004-theirs2.md', doc(4, '他们的二'));
      reindex();
      git(<String>['add', '-A']);
      git(<String>['commit', '-qm', 'theirs']);

      git(<String>['checkout', '-q', 'main']);
      write('docs/bugs/BUG-002-mine.md', doc(2, '我的'));
      write('docs/bugs/BUG-001-seed.md', doc(1, '种子', fixed: true));
      reindex();
      git(<String>['add', '-A']);
      git(<String>['commit', '-qm', 'ours']);

      final ProcessResult merge = git(<String>[
        'merge',
        '--no-edit',
        '-q',
        'feature',
      ]);
      return (merge.exitCode, root);
    }

    int check(Directory root) => bug.runInBugRepoScope(
      () {
        bug.bugRepoRoot = root.path;
        return bug.cmdCheck(index: true);
      },
      logOut: (_) {},
      logWarn: (_) {},
    );

    test('merge=fushi-bugs-index：无冲突，索引与 reindex 一致', () {
      final (int exitCode, Directory root) = mergeWith(
        'docs/BUGS.md merge=fushi-bugs-index\n',
      );
      expect(exitCode, 0);
      final String index = File('${root.path}/docs/BUGS.md').readAsStringSync();
      expect(_counts(index), <String>['> 共 4 条。点号进各自文件。']);
      expect(check(root), 0, reason: '合并结果必须等于在合并后的 docs/bugs/ 上 reindex');
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('对照：merge=union 按行并集，两边的计数行都留下、索引与 reindex 不一致', () {
      final (int exitCode, Directory root) = mergeWith(
        'docs/BUGS.md merge=union\n',
      );
      expect(exitCode, 0);
      final String index = File('${root.path}/docs/BUGS.md').readAsStringSync();
      expect(_counts(index), hasLength(2));
      expect(check(root), 1);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
