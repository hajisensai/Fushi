// 行为测试：`tool/bug.dart settle` 处理「同一个首父提交带进来的同号 BUG 文档」。
//
// 下面两个路径只是临时 git 仓库里的 fixture（理由见 bug_tool_renumber_scope_test.dart）。
// tests-for-changes-ignore: docs/BUGS.md docs/bugs
//
// 背景（2026-12-25）：集成 PR 一次合十几个分支，develop 首父链上只有一个合并提交，里面的
// 同号文档按首父链全是「同时进来」。旧 settle 遇到一组就整体退出：一次集成留下几十组撞号，
// 索引也停在旧样子。现在沿合并往里看各自分支的先后，引用按写下那一行的提交归属，判不出的
// 那组单独列出来、不挡别的组。
//
// ignore_for_file: always_use_package_imports

import 'dart:io';

import 'package:test/test.dart';

import '../../../tool/bug.dart' as bug;

void main() {
  late List<String> out;
  late List<String> warn;
  final List<Directory> temps = <Directory>[];

  String git(Directory dir, List<String> args, {int exit = 0}) {
    final r = Process.runSync('git', <String>[
      '-c',
      'user.email=fixture@example.com',
      '-c',
      'user.name=fixture',
      '-c',
      'commit.gpgsign=false',
      '-c',
      'maintenance.auto=false',
      ...args,
    ], workingDirectory: dir.path);
    if (r.exitCode != exit) {
      fail('git ${args.join(' ')} → ${r.exitCode}：${r.stdout}${r.stderr}');
    }
    return (r.stdout as String).trim();
  }

  void write(Directory root, String rel, String content) {
    File('${root.path}/$rel')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  String read(Directory root, String rel) =>
      File('${root.path}/$rel').readAsStringSync();

  bool exists(Directory root, String rel) =>
      File('${root.path}/$rel').existsSync();

  void commit(Directory root, String message) {
    git(root, <String>['add', '-A']);
    git(root, <String>['commit', '-qm', message]);
  }

  void repoTest(String description, Future<void> Function() body) {
    test(description, () {
      return bug.runInBugRepoScope(body, logOut: out.add, logWarn: warn.add);
    }, timeout: const Timeout.factor(2));
  }

  Future<int> settle() {
    final root = bug.bugRepoRoot!;
    return bug.runBugCommandIsolated(
      root,
      () => bug.cmdSettle(<String>['--base', 'main']),
    );
  }

  setUp(() {
    out = <String>[];
    warn = <String>[];
  });

  tearDown(() {
    for (final d in temps) {
      try {
        if (d.existsSync()) d.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上 git 句柄偶尔滞留，清理失败不影响断言。
      }
    }
    temps.clear();
  });

  /// main 上的种子：BUG-100，和一个各分支都会往里加行的公共文件（三段隔开，合并不冲突）。
  Directory seedRepo() {
    final root = Directory.systemTemp.createTempSync('bug_integ_');
    temps.add(root);
    git(root, <String>['init', '-q', '-b', 'main', '.']);
    git(root, <String>['config', 'core.autocrlf', 'false']);
    write(
      root,
      'docs/BUGS.md',
      '# Bug 跟踪\n\n<!-- BUGS-INDEX:BEGIN -->\n<!-- BUGS-INDEX:END -->\n',
    );
    write(root, 'docs/bugs/BUG-100-seed.md', '## BUG-100 · 种子\n');
    write(
      root,
      'lib/shared.dart',
      <String>[
        for (final slot in <String>['alpha', 'mid', 'zeta']) ...<String>[
          '// [$slot]',
          for (var i = 0; i < 6; i++) '// $slot 填充 $i',
        ],
        '',
      ].join('\n'),
    );
    bug.bugRepoRoot = root.path;
    commit(root, 'seed');
    return root;
  }

  /// 从 [from] 分出一条分支，两个提交：先登记 BUG-[number]-[slug]，再写引用——公共文件
  /// [slug] 那一段里一行、自己的源文件、带号的测试文件（后两个提交里都没有文档本身）。
  void bugBranch(Directory root, String from, int number, String slug) {
    git(root, <String>['checkout', '-q', '-b', slug, from]);
    write(root, 'docs/bugs/BUG-$number-$slug.md', '''
## BUG-$number · $slug
- **[x] ② 已加自动化测试** — test/${slug}_bug_${number}_test.dart
''');
    commit(root, '$slug doc');
    write(
      root,
      'lib/shared.dart',
      read(
        root,
        'lib/shared.dart',
      ).replaceFirst('// [$slug]', '// [$slug]\n// $slug 的根因（BUG-$number）。'),
    );
    write(root, 'lib/$slug.dart', '// 修 BUG-$number：$slug。\n');
    write(root, 'test/${slug}_bug_${number}_test.dart', '// BUG-$number 守卫\n');
    commit(root, '$slug code');
  }

  /// 集成分支按给定顺序合各分支，再一次性合进 main：首父链上只有这一个提交。
  void integrate(Directory root, String name, List<String> branches) {
    git(root, <String>['checkout', '-q', '-b', name, 'main']);
    for (final b in branches) {
      git(root, <String>['merge', '-q', '--no-ff', '--no-edit', b]);
    }
    git(root, <String>['checkout', '-q', 'main']);
    git(root, <String>['merge', '-q', '--no-ff', '--no-edit', name]);
  }

  void expectBug(Directory root, int number, String slug) {
    final doc = 'docs/bugs/BUG-$number-$slug.md';
    expect(exists(root, doc), isTrue, reason: '$slug 应落在 BUG-$number');
    expect(read(root, doc), startsWith('## BUG-$number · '));
    expect(read(root, doc), contains('test/${slug}_bug_${number}_test.dart'));
    expect(read(root, 'lib/$slug.dart'), '// 修 BUG-$number：$slug。\n');
    expect(
      read(root, 'test/${slug}_bug_${number}_test.dart'),
      '// BUG-$number 守卫\n',
    );
    expect(
      read(root, 'lib/shared.dart'),
      contains('// $slug 的根因（BUG-$number）。\n'),
      reason: '公共文件里 $slug 那一行要跟着 $slug 的号走',
    );
  }

  repoTest('同一集成合并带进两份：先合进集成分支的保留，混在同一个文件里的引用按行分', () async {
    final root = seedRepo();
    bugBranch(root, 'main', 101, 'alpha');
    bugBranch(root, 'main', 101, 'zeta');
    // 先合的 slug 字典序靠后，防「按文件名排」冒充「按进入先后排」。
    integrate(root, 'integ', <String>['zeta', 'alpha']);

    expect(await settle(), 0, reason: warn.join('\n'));

    expectBug(root, 101, 'zeta');
    expectBug(root, 102, 'alpha');
    expect(bug.collidedBugNumbers(), isEmpty);
    expect(bug.cmdCheck(index: true), 0);
  });

  repoTest('同一集成合并带进三份、集成再套一层集成：全部收口', () async {
    final root = seedRepo();
    bugBranch(root, 'main', 101, 'alpha');
    bugBranch(root, 'main', 101, 'mid');
    bugBranch(root, 'main', 101, 'zeta');
    git(root, <String>['checkout', '-q', '-b', 'inner', 'main']);
    git(root, <String>['merge', '-q', '--no-ff', '--no-edit', 'zeta']);
    git(root, <String>['merge', '-q', '--no-ff', '--no-edit', 'alpha']);
    integrate(root, 'outer', <String>['mid', 'inner']);

    expect(await settle(), 0, reason: warn.join('\n'));

    expectBug(root, 101, 'mid');
    expectBug(root, 102, 'zeta');
    expectBug(root, 103, 'alpha');
    expect(bug.cmdCheck(index: true), 0);
  });

  repoTest('撞号之后才改到的行：改旧行跟着旧行走，写明 slug 的跟着文档走', () async {
    final root = seedRepo();
    bugBranch(root, 'main', 101, 'alpha');
    bugBranch(root, 'main', 101, 'zeta');
    integrate(root, 'integ', <String>['zeta', 'alpha']);
    // 直接写在 main 上的提交：这时仓库里两份 101 都在，提交本身说明不了指哪一份。
    write(root, 'lib/alpha.dart', '// 修 BUG-101：alpha，措辞改过。\n');
    write(root, 'docs/notes.md', '见 [alpha](bugs/BUG-101-alpha.md)。\n');
    commit(root, 'reword');

    expect(await settle(), 0, reason: warn.join('\n'));

    expect(read(root, 'lib/alpha.dart'), '// 修 BUG-102：alpha，措辞改过。\n');
    expect(read(root, 'docs/notes.md'), '见 [alpha](bugs/BUG-102-alpha.md)。\n');
    expect(read(root, 'lib/zeta.dart'), '// 修 BUG-101：zeta。\n');
  });

  repoTest('写引用时仓库里只有一份：即使和另一份随同一次集成进来，也归看得见的那份', () async {
    final root = seedRepo();
    bugBranch(root, 'main', 101, 'zeta');
    integrate(root, 'first', <String>['zeta']);
    // follow 从已有 zeta 的 main 分出，引用的是 zeta；alpha 从种子分出，自己取到同一个号。
    git(root, <String>['checkout', '-q', '-b', 'follow', 'main']);
    write(root, 'lib/follow.dart', '// 与 BUG-101 同一机制。\n');
    commit(root, 'follow');
    bugBranch(root, 'main^', 101, 'alpha');
    integrate(root, 'second', <String>['alpha', 'follow']);

    expect(await settle(), 0, reason: warn.join('\n'));

    expect(read(root, 'lib/follow.dart'), '// 与 BUG-101 同一机制。\n');
    expectBug(root, 101, 'zeta');
    expectBug(root, 102, 'alpha');
  });

  repoTest('有一处判不出归谁：那组整组不动并列出行，其余组照收、索引照建、退出码 3', () async {
    final root = seedRepo();
    bugBranch(root, 'main', 101, 'alpha');
    bugBranch(root, 'main', 101, 'zeta');
    git(root, <String>['checkout', '-q', 'main']);
    integrate(root, 'integ', <String>['zeta', 'alpha']);
    write(root, 'docs/notes.md', '标题\n\n另见 BUG-101。\n');
    commit(root, 'which one?');
    bugBranch(root, 'main', 102, 'mid');
    git(root, <String>['checkout', '-q', '-b', 'other', 'mid~2']);
    write(root, 'docs/bugs/BUG-102-other.md', '## BUG-102 · other\n');
    write(root, 'lib/other.dart', '// 修 BUG-102：other。\n');
    commit(root, 'other');
    integrate(root, 'integ2', <String>['other', 'mid']);
    final notes = read(root, 'docs/notes.md');

    expect(await settle(), bug.settleIncompleteExitCode);

    final printed = warn.join('\n');
    expect(printed, contains('docs/notes.md:3: 另见 BUG-101。'));
    expect(printed, contains('BUG-101-alpha.md / BUG-101-zeta.md'));
    expect(printed, isNot(contains('BUG-102 整组未改')));
    expect(read(root, 'docs/notes.md'), notes);
    expectBug(root, 101, 'alpha');
    expectBug(root, 101, 'zeta');
    expect(read(root, 'lib/other.dart'), '// 修 BUG-102：other。\n');
    expectBug(root, 103, 'mid');
    final index = read(root, 'docs/BUGS.md');
    expect(index, contains('(bugs/BUG-103-mid.md)'));
    expect(index, contains('(bugs/BUG-101-alpha.md)'));
    expect(index, contains('(bugs/BUG-101-zeta.md)'));

    // 写明 slug 之后，下一次就收掉。
    write(root, 'docs/notes.md', '标题\n\n另见 BUG-101-zeta。\n');
    commit(root, 'say which');
    warn.clear();
    expect(await settle(), 0, reason: warn.join('\n'));
    expect(read(root, 'docs/notes.md'), '标题\n\n另见 BUG-101-zeta。\n');
    expectBug(root, 101, 'zeta');
    expectBug(root, 104, 'alpha');
  });
}
