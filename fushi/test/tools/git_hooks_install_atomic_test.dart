import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show shExecutable;

/// `tool/git_hooks/install.sh` 写的是主 checkout 与所有 worktree 共用的
/// `.git/hooks`：并行的 setup_worktree.ps1 会同时跑它，别的 worktree 的 git 可能
/// 正好在跑被改写的钩子。钉住两条：
///  1. 内容相同就不动文件（不改名、不碰修改时间）；
///  2. 内容不同时先在钩子旁边写私有临时文件，再改名换上——换的是目录项，不是
///     原地截断重写，所以正在跑钩子的 git 读到的要么是旧文件、要么是新文件，
///     不会是半个。验法：给钩子建一个硬链接，原地重写会让硬链接也变成新内容，
///     改名替换则硬链接仍指着旧文件。
void main() {
  final String repoRoot = Directory('..').absolute.path;
  final String installer = File(
    '$repoRoot/tool/git_hooks/install.sh',
  ).readAsStringSync().replaceAll('\r\n', '\n');
  const List<String> hookNames = <String>[
    'post-checkout',
    'post-merge',
    'pre-commit',
    'pre-merge-commit',
  ];

  late Directory tmp;
  late String repo;
  late String hooks;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_hooks_install_');
    repo = '${tmp.path}/repo';
    File('$repo/tool/git_hooks/install.sh')
      ..createSync(recursive: true)
      ..writeAsStringSync(installer);
    final ProcessResult init = Process.runSync('git', <String>[
      'init',
      '-q',
    ], workingDirectory: repo);
    expect(init.exitCode, 0, reason: '${init.stdout}${init.stderr}');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上偶有句柄晚释放；临时目录交给系统清理。
    }
  });

  ProcessResult install() => Process.runSync(shExecutable, <String>[
    'tool/git_hooks/install.sh',
  ], workingDirectory: repo);

  /// 跑一次安装器；钩子目录从它报出的路径取（钩子目录只经 install.sh 碰）。
  void installOk() {
    final ProcessResult r = install();
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    final RegExpMatch? m = RegExp(
      r'^OK (.+)/post-checkout: ',
      multiLine: true,
    ).firstMatch(r.stdout as String);
    expect(m, isNotNull, reason: '安装器没报出 post-checkout 的路径：${r.stdout}');
    hooks = m![1]!;
  }

  List<String> leftovers() => Directory(hooks)
      .listSync()
      .map((FileSystemEntity e) => e.uri.pathSegments.last)
      .where((String n) => n.contains('fushi-tmp'))
      .toList();

  test('钩子文件只经临时文件 + 改名写，安装器里没有对钩子的原地重定向写', () {
    // `> "$f"` / `>> "$f"` / `cat … > "$f"` 都是截断后原地写，并发的 git 会读到半个。
    expect(
      RegExp(r'>>?\s*"\$f"').allMatches(installer).map((Match m) => m[0]),
      isEmpty,
    );
    expect(installer, contains(r'mv -f "$tmp" "$f"'));
  });

  test('内容相同就跳过：不改名、不碰修改时间', () {
    installOk();
    final DateTime old = DateTime(2001, 1, 1);
    final Map<String, String> before = <String, String>{};
    for (final String h in hookNames) {
      final File f = File('$hooks/$h');
      before[h] = f.readAsStringSync();
      f.setLastModifiedSync(old);
    }
    installOk();
    for (final String h in hookNames) {
      final File f = File('$hooks/$h');
      expect(f.readAsStringSync(), before[h], reason: h);
      expect(
        f.lastModifiedSync().isAtSameMomentAs(old),
        isTrue,
        reason: '$h：内容没变却被重写了（${f.lastModifiedSync()}）',
      );
    }
    expect(leftovers(), isEmpty);
  });

  test('内容不同就写临时文件再改名换上：原文件（硬链接）不被原地改写', () {
    installOk();
    final String fresh = File('$hooks/post-checkout').readAsStringSync();
    // 上一版安装器写的块（不清 git 变量），外加用户自己的一行。
    final String begin = RegExp(
      r"^begin='(# >>> fushi gen-i18n[^']*)'$",
      multiLine: true,
    ).firstMatch(installer)![1]!;
    const String end = '# <<< fushi gen-i18n <<<';
    final String legacy =
        '#!/bin/sh\n$begin\n'
        'sh "\$(git rev-parse --show-toplevel)/tool/git_hooks/gen_i18n.sh" '
        'post-checkout "\$@"\n$end\necho user-line\n';
    final File hook = File('$hooks/post-checkout')..writeAsStringSync(legacy);
    final String peer = '${tmp.path}/peer';
    final ProcessResult ln = Process.runSync(shExecutable, <String>[
      '-c',
      r'ln -- "$1" "$2"',
      'sh',
      hook.path,
      peer,
    ]);
    expect(ln.exitCode, 0, reason: '建不了硬链接：${ln.stdout}${ln.stderr}');
    // 前提：两个名字确实是同一个文件（经一个写，另一个看得到）。
    File(peer).writeAsStringSync(legacy);
    expect(hook.readAsStringSync(), legacy);

    installOk();
    final String now = hook.readAsStringSync();
    expect(now, isNot(legacy), reason: '旧块没被换掉');
    expect(now, contains(fresh.split('\n')[1]), reason: now);
    expect(now.trimRight(), endsWith('echo user-line'), reason: now);
    expect(
      File(peer).readAsStringSync(),
      legacy,
      reason: '钩子被原地改写了（硬链接跟着变）：并发跑钩子的 git 可能读到半个文件',
    );
    expect(leftovers(), isEmpty);
    if (!Platform.isWindows) {
      expect(hook.statSync().mode & 0x49, 0x49, reason: '换上的钩子必须可执行');
    }
  });

  test('并发安装：读者只会看到完整的旧钩子或完整的新钩子，最终内容正确、不留临时文件', () async {
    installOk();
    final Map<String, String> want = <String, String>{
      for (final String h in hookNames) h: File('$hooks/$h').readAsStringSync(),
    };
    // 把块换成别的内容（块外用户行保留），让每个安装器都要重写。
    final Map<String, String> stale = <String, String>{
      for (final String h in hookNames)
        h: want[h]!.replaceFirst(RegExp(r'\nfi\n'), '\nfi\n: stale\n'),
    };
    stale.forEach(
      (String h, String t) => File('$hooks/$h').writeAsStringSync(t),
    );
    // 读者与真实场景同形：别的 worktree 里 git 起的 sh 读钩子（MSYS / POSIX 的
    // 文件句柄，改名替换不受它阻挡），读到的每一份都记下来。
    const String sep = '\n@@fushi-read@@\n';
    final String stop = '${tmp.path}/stop';
    final String readsLog = '${tmp.path}/reads';
    final Process reader = await Process.start(shExecutable, <String>[
      '-c',
      r'n=0; while [ ! -e "$2" ] && [ $n -lt 20000 ]; do '
          r'cat "$1" 2>/dev/null; printf "\n@@fushi-read@@\n"; n=$((n+1)); '
          r'done > "$3"',
      'sh',
      '$hooks/post-checkout',
      stop,
      readsLog,
    ]);
    final List<ProcessResult> runs = await Future.wait(<Future<ProcessResult>>[
      for (int i = 0; i < 6; i++)
        Process.run(shExecutable, <String>[
          'tool/git_hooks/install.sh',
        ], workingDirectory: repo),
    ]);
    File(stop).writeAsStringSync('');
    expect(await reader.exitCode, 0);
    for (final ProcessResult r in runs) {
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    }
    final List<String> reads = File(
      readsLog,
    ).readAsStringSync().split(sep).where((String t) => t.isNotEmpty).toList();
    expect(reads, isNotEmpty, reason: '读者一次也没读到钩子');
    for (final String text in reads) {
      expect(
        text == want['post-checkout'] || text == stale['post-checkout'],
        isTrue,
        reason: 'post-checkout：读到了不完整的钩子：\n$text',
      );
    }
    for (final String h in hookNames) {
      expect(File('$hooks/$h').readAsStringSync(), want[h], reason: h);
    }
    expect(leftovers(), isEmpty);
  });
}
