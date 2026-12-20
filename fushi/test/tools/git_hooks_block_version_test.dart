// tests-for-changes: tool/git_hooks/*
// tests-for-changes: tool/git_hooks/block_snapshots/**
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show shExecutable;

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
///  4. 安装器遇到同版本的块照样整段重写（损坏的块靠它修），所以「一个版本号只对应
///     一种正文」必须由机器钉住：install.sh 按版本登记每个钩子块正文的 sha256
///     （`# fushi-hook-block-sha256 <版本> <钩子> <hex>`），本测试按安装器实际写出
///     的块算指纹，与 `block_version` 下登记的比对。改了块正文却没调版本号就红，
///     否则停在旧 ref、同为该版本的安装器会把新正文换回旧正文，`--check` 也看不出。
///  5. 「已登记的行不改不删」同样由机器钉住（dist 节点没有 git 历史，不能读
///     merge-base 比对）：每个已发布版本的块正文按原样存成快照
///     `tool/git_hooks/block_snapshots/v<版本>/<钩子>.block`，只增不改；每行登记的
///     指纹必须等于对应快照的 sha256，每份快照也必须有登记。改 / 删一行登记、改 /
///     删一份快照，任何一边单独动都红。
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
    // 只拷钩子目录下一层的文件（block_snapshots/ 子目录由快照用例另读）。
    for (final File f in Directory(
      '$repoRoot/tool/git_hooks',
    ).listSync().whereType<File>()) {
      File('$repo/tool/git_hooks/${f.uri.pathSegments.last}')
        ..createSync(recursive: true)
        ..writeAsStringSync(f.readAsStringSync().replaceAll('\r\n', '\n'));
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

  ProcessResult run(List<String> args) => Process.runSync(
    shExecutable,
    <String>['tool/git_hooks/install.sh', ...args],
    workingDirectory: repo,
  );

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

  /// 装好的钩子文件里 fushi 块的指纹：开始标记到结束标记（含），去掉版本行，
  /// 每行以 LF 结尾，取 sha256。
  String blockFingerprint(String hookText) {
    final List<String> block = <String>[];
    bool inBlock = false;
    for (final String line in const LineSplitter().convert(hookText)) {
      if (line.startsWith('# >>> fushi ')) inBlock = true;
      if (inBlock && !line.startsWith('# fushi-hook-block-version: ')) {
        block.add('$line\n');
      }
      if (inBlock && line.startsWith('# <<< fushi ')) break;
    }
    expect(block, isNotEmpty, reason: '钩子里没有 fushi 块：$hookText');
    return sha256.convert(utf8.encode(block.join())).toString();
  }

  /// [installerText] 登记的指纹：版本 → 钩子 → sha256。
  Map<int, Map<String, String>> registered(String installerText) {
    final Map<int, Map<String, String>> out = <int, Map<String, String>>{};
    for (final RegExpMatch m in RegExp(
      r'^#\s+fushi-hook-block-sha256 (\d+) (\S+) ([0-9a-f]{64})$',
      multiLine: true,
    ).allMatches(installerText)) {
      final Map<String, String> byHook = out.putIfAbsent(
        int.parse(m[1]!),
        () => <String, String>{},
      );
      expect(
        byHook.containsKey(m[2]),
        isFalse,
        reason: '版本 ${m[1]} 的 ${m[2]} 登记了两次',
      );
      byHook[m[2]!] = m[3]!;
    }
    return out;
  }

  /// 装好的块与登记不符的地方（空 = 相符）。
  List<String> fingerprintProblems(String installerText, String hooks) {
    final int v = int.parse(
      RegExp(
        r'^block_version=(\d+)$',
        multiLine: true,
      ).firstMatch(installerText)!.group(1)!,
    );
    final Map<String, String> want =
        registered(installerText)[v] ?? const <String, String>{};
    final List<String> problems = <String>[];
    for (final String name in hookNames) {
      final String got = blockFingerprint(
        File('$hooks/$name').readAsStringSync(),
      );
      if (want[name] != got) {
        problems.add(
          '$name 的块正文与 block_version=$v 登记的不符：块正文改了就把 '
          'block_version 调到 ${v + 1}，在 install.sh 里新增一行 '
          '`#   fushi-hook-block-sha256 ${v + 1} $name $got`，并把装出来的块正文存成 '
          'tool/git_hooks/block_snapshots/v${v + 1}/$name.block（已登记的行与快照不改不删）',
        );
      }
    }
    return problems;
  }

  /// 快照目录 [dir]（`block_snapshots`）下的块正文：版本 → 钩子 → 正文（LF）。
  Map<int, Map<String, String>> snapshots(Directory dir) {
    final Map<int, Map<String, String>> out = <int, Map<String, String>>{};
    if (!dir.existsSync()) return out;
    for (final FileSystemEntity e in dir.listSync(recursive: true)) {
      if (e is! File) continue;
      final List<String> parts = e.uri.pathSegments;
      final RegExpMatch? v = RegExp(
        r'^v(\d+)$',
      ).firstMatch(parts[parts.length - 2]);
      final RegExpMatch? hook = RegExp(r'^(.+)\.block$').firstMatch(parts.last);
      expect(
        v != null && hook != null,
        isTrue,
        reason: '快照目录里有不认识的文件：${e.path}（只放 v<版本>/<钩子>.block）',
      );
      out.putIfAbsent(int.parse(v![1]!), () => <String, String>{})[hook![1]!] =
          e.readAsStringSync().replaceAll('\r\n', '\n');
    }
    return out;
  }

  /// 登记行与快照对不上的地方（空 = 一一对应且指纹相等）。
  List<String> snapshotProblems(
    Map<int, Map<String, String>> table,
    Map<int, Map<String, String>> snaps,
  ) {
    final List<String> problems = <String>[];
    table.forEach((int v, Map<String, String> byHook) {
      byHook.forEach((String hook, String hex) {
        final String? text = snaps[v]?[hook];
        if (text == null) {
          problems.add('登记了 v$v $hook，却没有快照 block_snapshots/v$v/$hook.block');
        } else if (sha256.convert(utf8.encode(text)).toString() != hex) {
          problems.add('v$v $hook 的登记指纹与快照不符：已登记的行与快照都不许改');
        }
      });
    });
    snaps.forEach((int v, Map<String, String> byHook) {
      for (final String hook in byHook.keys) {
        if (table[v]?[hook] == null) {
          problems.add('快照 block_snapshots/v$v/$hook.block 没有登记行：已登记的行不许删');
        }
      }
    });
    return problems;
  }

  test('已登记的行不改不删：每行登记都有该版本块正文的快照，指纹相等', () {
    final Map<int, Map<String, String>> table = registered(installer);
    final Map<int, Map<String, String>> snaps = snapshots(
      Directory('$repoRoot/tool/git_hooks/block_snapshots'),
    );
    expect(snapshotProblems(table, snaps), isEmpty);
    // 当前版本的每个钩子都登记了、都有快照。
    expect(table[version]?.keys.toSet(), hookNames.toSet());
    // 当前版本的快照就是安装器实际写出的块正文。
    final String hooks = installOk();
    for (final String name in hookNames) {
      expect(
        sha256.convert(utf8.encode(snaps[version]![name]!)).toString(),
        blockFingerprint(File('$hooks/$name').readAsStringSync()),
        reason: '$name：v$version 的快照不是安装器写出的块正文',
      );
    }

    // 自检：改一行登记、删一行登记、改一份快照、删一份快照，都红。
    Map<int, Map<String, String>> copy(Map<int, Map<String, String>> m) =>
        <int, Map<String, String>>{
          for (final MapEntry<int, Map<String, String>> e in m.entries)
            e.key: <String, String>{...e.value},
        };
    final String some = hookNames.first;
    final Map<int, Map<String, String>> editedLine = copy(table);
    editedLine[version]![some] = '0' * 64;
    expect(snapshotProblems(editedLine, snaps), isNotEmpty);
    final Map<int, Map<String, String>> droppedLine = copy(table);
    droppedLine[version]!.remove(some);
    expect(snapshotProblems(droppedLine, snaps), isNotEmpty);
    final Map<int, Map<String, String>> editedSnap = copy(snaps);
    editedSnap[version]![some] = '${editedSnap[version]![some]}# edited\n';
    expect(snapshotProblems(table, editedSnap), isNotEmpty);
    final Map<int, Map<String, String>> droppedSnap = copy(snaps);
    droppedSnap[version]!.remove(some);
    expect(snapshotProblems(table, droppedSnap), isNotEmpty);
  });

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

  test('块正文与 block_version 绑定：写出的正文就是本版本登记的那一份', () {
    final String hooks = installOk();
    expect(fingerprintProblems(installer, hooks), isEmpty);

    // 登记表本身：不登记未来版本；同一钩子的两个版本不登记同一份正文（调了版本号
    // 正文却没变，或把旧版本的行改成了新正文）。
    final Map<int, Map<String, String>> table = registered(installer);
    expect(
      table.keys.where((int v) => v > version),
      isEmpty,
      reason: '登记了比 block_version=$version 新的版本',
    );
    for (final String name in hookNames) {
      final List<String> texts = <String>[
        for (final Map<String, String> byHook in table.values)
          if (byHook[name] != null) byHook[name]!,
      ];
      expect(texts.toSet().length, texts.length, reason: '$name：两个版本登记了同一份正文');
    }
  });

  test('改了块正文却没调 block_version：指纹守卫判红', () {
    // 在临时仓库里的安装器副本上改块正文、不调版本号，再按它装一次。
    final File copy = File('$repo/tool/git_hooks/install.sh');
    final String edited = copy.readAsStringSync().replaceFirst(
      r'if [ -f "\$_fushi_gen_i18n" ]; then',
      '# an edited block\n'
          r'if [ -f "\$_fushi_gen_i18n" ]; then',
    );
    expect(edited, isNot(copy.readAsStringSync()), reason: '没找到可改的块正文');
    copy.writeAsStringSync(edited);
    final String hooks = installOk();
    expect(
      fingerprintProblems(edited, hooks),
      allOf(
        hasLength(2),
        everyElement(contains('block_version 调到 ${version + 1}')),
      ),
      reason: 'gen-i18n 两个钩子的块正文变了，指纹守卫应判红',
    );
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
      (git(<String>['config', '--get', 'merge.fushi-bugs-index.driver']).stdout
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
