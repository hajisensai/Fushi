import 'dart:io';

import 'package:test/test.dart';

/// 本仓交给 git 去跑的脚本（post-checkout / post-merge 钩子、i18n 合并驱动）
/// 起任何 Dart / Flutter 之前必须先清掉 git 导出的仓库局部变量（BUG-5537、
/// BUG-5749）。
///
/// 机制：linked worktree 里 git 给钩子、合并驱动导出绝对路径的 `GIT_DIR`
/// （git 2.55 实测：`git checkout` / `switch` 的 post-checkout、post-merge、合并
/// 驱动都有；`git worktree add` 的 post-checkout 与主 checkout 没有）。Flutter SDK
/// 的启动脚本（`bin/dart`、`bin/flutter` 及 `.bat`）用
/// `git -C $FLUTTER_ROOT rev-parse HEAD` 校验工具快照，继承了 `GIT_DIR` 就读到
/// 本仓 HEAD，判定 SDK 变了：删 `bin/cache/flutter.version.json`、重建工具，
/// 重建时的 app-jit 训练运行再按本仓 git 算出版本号写回（3.50.0 →「2.9.1」、
/// frameworkRevision = 本仓提交、仓库地址 = 本仓），同机所有 worktree 随即拒用
/// 这份共用 SDK。2026-12-02 用 SDK 副本实测复现：钩子在新 worktree 里
/// `git checkout` 后，副本的 flutter_tools.stamp 变成临时仓库的 HEAD、
/// frameworkVersion 变成临时仓库 tag 推出的 `2.9.2-0.0.pre-1`。
///
/// 这里分两层钉死整类：
///  1. 登记面：git 能跑的入口只有 `tool/git_hooks/` 下的脚本（钩子块调用的、
///     setup 注册成驱动 / 过滤器 / 别名的），且每一个都在下面的实跑场景里。
///     新加一个 git 入口而不进场景就红。
///  2. 实跑：临时仓库 + linked worktree，装真钩子块、按 setup 注册的原样命令
///     接驱动，FLUTTER_ROOT 指向一份假 SDK——它的启动脚本和自带 dart 都是记录
///     `GIT_DIR` 的探针。每次 checkout / merge 后探针看到的必须是 `<unset>`；
///     同一钩子里用户自己的一行（对照组）必须看得到 `GIT_DIR`，证明场景确实
///     带着这些变量。探针不是真 SDK，测试本身绝不会把跑测试那台机器的 SDK
///     写坏。
void main() {
  final Directory repoRoot = Directory('..').absolute;
  String read(String rel) =>
      File('${repoRoot.path}/$rel').readAsStringSync().replaceAll('\r\n', '\n');

  /// setup / bootstrap 往 git config 里注册的、由 git 执行的命令
  /// （key → 命令）。
  Map<String, String> registeredGitCommands() {
    final RegExp config = RegExp(
      r'''config\s+((?:merge\.[\w.-]+\.driver)|(?:filter\.[\w.-]+\.(?:clean|smudge|process))|(?:diff\.[\w.-]+\.(?:textconv|command))|(?:alias\.[\w.-]+)|core\.hooksPath|core\.sshCommand|core\.fsmonitor|core\.editor|sequence\.editor)\s+["']([^"']+)["']''',
    );
    final Map<String, String> out = <String, String>{};
    for (final String rel in <String>[
      'tool/setup_worktree.ps1',
      'tool/bootstrap.ps1',
      'tool/bootstrap.sh',
      'tool/git_hooks/install.sh',
    ]) {
      if (!File('${repoRoot.path}/$rel').existsSync()) continue;
      for (final RegExpMatch m in config.allMatches(read(rel))) {
        out[m.group(1)!] = m.group(2)!;
      }
    }
    return out;
  }

  /// install.sh 写进钩子块、由钩子调用的脚本。
  Set<String> hookScripts() {
    final String installer = read('tool/git_hooks/install.sh');
    return RegExp(
        r'tool/git_hooks/([\w.-]+\.sh)',
      ).allMatches(installer).map((RegExpMatch m) => m.group(1)!).toSet()
      ..remove('install.sh');
  }

  /// 实跑场景覆盖到的 git 入口脚本。新入口要先在下面加场景再加进这里。
  const Set<String> covered = <String>{'gen_i18n.sh', 'i18n_merge_driver.sh'};

  test('登记面：git 能跑的入口都在 tool/git_hooks/ 下，且都在实跑场景里', () {
    final Map<String, String> registered = registeredGitCommands();
    expect(
      registered.keys,
      contains('merge.fushi-i18n-json.driver'),
      reason: '解析器没认出 setup_worktree.ps1 注册的 i18n 合并驱动，登记面扫描失效',
    );
    final Set<String> entries = <String>{...hookScripts()};
    for (final MapEntry<String, String> e in registered.entries) {
      final RegExpMatch? m = RegExp(
        r'^sh tool/git_hooks/([\w.-]+\.sh)(?:\s|$)',
      ).firstMatch(e.value);
      expect(
        m,
        isNotNull,
        reason:
            '${e.key} 注册成「${e.value}」：git 跑的命令必须经 tool/git_hooks/ 下的 sh 入口，'
            '入口先 fushi_drop_git_env 再起 Dart（直接 dart / flutter 会把共用 SDK 的版本缓存写坏）',
      );
      entries.add(m!.group(1)!);
    }
    expect(entries, contains('gen_i18n.sh'), reason: '钩子块调用的脚本没认出来');
    expect(
      entries,
      covered,
      reason: 'git 入口与实跑场景不一致：新入口要在本文件加实跑场景，删掉的入口从 covered 里去掉',
    );
    final Set<String> onDisk = Directory('${repoRoot.path}/tool/git_hooks')
        .listSync()
        .whereType<File>()
        .map((File f) => f.uri.pathSegments.last)
        .where((String n) => n.endsWith('.sh'))
        .toSet();
    expect(
      onDisk.difference(<String>{'install.sh', 'git_env.sh'}),
      covered,
      reason: 'tool/git_hooks/ 下的脚本除安装器与 git_env.sh 外都是 git 入口，都要有实跑场景',
    );
  });

  test('实跑：linked worktree 里 checkout / merge / 合并驱动起的 Dart 都看不到 GIT_DIR', () {
    final Directory tmp = Directory.systemTemp.createTempSync('git_entry_env_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final String root = tmp.path.replaceAll('\\', '/');
    final String log = '$root/probe.log';

    // 假 SDK：启动脚本与自带 dart 都是探针，记下 `<身份> <参数1> <GIT_DIR>`；
    // 被当合并驱动的 dart 调用时把 theirs 写进 %A。
    final String sdk = '$root/sdk';
    const String probe = r'''#!/bin/sh
printf '%s %s %s\n' "$(basename "$(dirname "$0")")/$(basename "$0")" "$(basename "${1:-none}")" "${GIT_DIR-<unset>}" >> "$PROBE_LOG"
case "${1:-}" in *i18n_merge_driver.dart) cp "$4" "$3" ;; esac
exit 0
''';
    for (final String rel in <String>[
      'bin/dart',
      'bin/flutter',
      'bin/cache/dart-sdk/bin/dart',
    ]) {
      File('$sdk/$rel')
        ..createSync(recursive: true)
        ..writeAsStringSync(probe);
    }

    final Map<String, String> env = <String, String>{
      'PROBE_LOG': log,
      'FLUTTER_ROOT': sdk,
    };
    ProcessResult git(String cwd, List<String> args) => Process.runSync(
      'git',
      <String>[
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@t',
        '-c',
        'commit.gpgsign=false',
        ...args,
      ],
      workingDirectory: cwd,
      environment: env,
    );
    void ok(String cwd, List<String> args) {
      final ProcessResult r = git(cwd, args);
      expect(
        r.exitCode,
        0,
        reason: 'git ${args.join(' ')}: ${r.stdout}${r.stderr}',
      );
    }

    // 仓库布局的最小复制：真 tool/git_hooks/*.sh，Dart 工具只占位（探针替它们跑）。
    final String main = '$root/main';
    for (final FileSystemEntity f in Directory(
      '${repoRoot.path}/tool/git_hooks',
    ).listSync()) {
      if (f is File && f.path.endsWith('.sh')) {
        File('$main/tool/git_hooks/${f.uri.pathSegments.last}')
          ..createSync(recursive: true)
          ..writeAsStringSync(f.readAsStringSync().replaceAll('\r\n', '\n'));
      }
    }
    for (final String rel in <String>[
      'fushi/tool/gen_i18n.dart',
      'fushi/tool/patched_pub.dart',
      'fushi/tool/i18n_merge_driver.dart',
    ]) {
      File('$main/$rel')
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() {}\n');
    }
    File(
      '$main/.gitattributes',
    ).writeAsStringSync('*.i18n.json merge=fushi-i18n-json\n');
    File('$main/s.i18n.json').writeAsStringSync('{\n  "a": "base"\n}\n');

    ok(main, <String>['init', '-q', '-b', 'main']);
    ok(main, <String>['config', 'core.autocrlf', 'false']);
    // 驱动按 setup_worktree.ps1 注册的原样命令接上。
    final String driver =
        registeredGitCommands()['merge.fushi-i18n-json.driver']!;
    // 注册命令若不经入口脚本（例如直接 `dart …`），下面的合并会带着 GIT_DIR 起
    // 本机真 SDK 的启动脚本、把它写坏——先拦下，不跑。
    expect(
      driver,
      startsWith('sh tool/git_hooks/'),
      reason: '合并驱动注册命令必须经 tool/git_hooks/ 入口脚本：$driver',
    );
    ok(main, <String>['config', 'merge.fushi-i18n-json.driver', driver]);

    // 对照组：用户钩子里自己的一行，直接起「SDK 的 dart」。install.sh 把 fushi 块
    // 插在 shebang 之后，这一行留在块后照常跑——它必须看得到 GIT_DIR。
    final ProcessResult hooksDir = git(main, <String>[
      'rev-parse',
      '--path-format=absolute',
      '--git-path',
      'hooks',
    ]);
    final String hooks = (hooksDir.stdout as String).trim();
    for (final String hook in <String>['post-checkout', 'post-merge']) {
      File('$hooks/$hook')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '#!/bin/sh\n"\$FLUTTER_ROOT/bin/cache/dart-sdk/bin/dart" control\n',
        );
    }
    final ProcessResult install = Process.runSync('sh', <String>[
      'tool/git_hooks/install.sh',
    ], workingDirectory: main);
    expect(install.exitCode, 0, reason: '${install.stdout}${install.stderr}');

    ok(main, <String>['add', '-A']);
    ok(main, <String>['commit', '-q', '-m', 'base']);
    ok(main, <String>['branch', 'side']);
    ok(main, <String>['branch', 'theirs']);
    ok(main, <String>['checkout', '-q', 'theirs']);
    File('$main/s.i18n.json').writeAsStringSync('{\n  "a": "theirs"\n}\n');
    ok(main, <String>['commit', '-q', '-am', 'theirs']);
    ok(main, <String>['checkout', '-q', 'main']);

    final String wt = '$root/wt';
    ok(main, <String>['worktree', 'add', '-q', '-b', 'work', wt]);

    List<List<String>> run(String what, void Function() action) {
      final File record = File(log);
      if (record.existsSync()) record.deleteSync();
      action();
      expect(record.existsSync(), isTrue, reason: '$what：没有任何探针被调用');
      return record
          .readAsLinesSync()
          .where((String l) => l.trim().isNotEmpty)
          .map((String l) => l.split(' '))
          .toList();
    }

    void expectClean(String what, List<List<String>> rows, Set<String> want) {
      final List<List<String>> control = rows
          .where((List<String> r) => r[1] == 'control')
          .toList();
      final List<List<String>> entry = rows
          .where((List<String> r) => r[1] != 'control')
          .toList();
      expect(control, isNotEmpty, reason: '$what：对照组没跑，测不到东西：$rows');
      for (final List<String> r in control) {
        expect(
          r.sublist(2).join(' '),
          isNot('<unset>'),
          reason: '$what：对照组必须看得到 git 导出的 GIT_DIR，否则场景没带变量：$rows',
        );
      }
      expect(
        entry.map((List<String> r) => r[1]).toSet(),
        containsAll(want),
        reason: '$what：入口脚本该起的 Dart 没起：$rows',
      );
      for (final List<String> r in entry) {
        expect(
          r.sublist(2).join(' '),
          '<unset>',
          reason:
              '$what：${r[0]} ${r[1]} 带着 git 的 GIT_DIR 起了——Flutter 启动脚本会把本仓 '
              'HEAD 当成 SDK 版本、写坏共用 SDK 的 flutter.version.json（BUG-5749）：$rows',
        );
      }
    }

    // ① 没 pub get 过的新 worktree 里切提交：钩子只建补丁包链接。
    expectClean(
      'checkout（未解析的 worktree）',
      run('checkout', () => ok(wt, <String>['checkout', '-q', 'side'])),
      <String>{'patched_pub.dart'},
    );

    // ② pub get 过（package_config 记着 flutterRoot）：建链接 + 生成。
    File('$wt/.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '{\n  "configVersion": 2,\n  "packages": [],\n'
        '  "flutterRoot": "${Uri.file(sdk)}"\n}\n',
      );
    expectClean(
      'checkout（已解析的 worktree）',
      run('checkout', () => ok(wt, <String>['checkout', '-q', 'work'])),
      <String>{'patched_pub.dart', 'gen_i18n.dart'},
    );

    // ③ 合并：两边改同一行 i18n json，按行必冲突——走合并驱动；合并完 post-merge。
    File('$wt/s.i18n.json').writeAsStringSync('{\n  "a": "ours"\n}\n');
    ok(wt, <String>['commit', '-q', '-am', 'ours']);
    expectClean(
      'merge（合并驱动 + post-merge）',
      run(
        'merge',
        () => ok(wt, <String>['merge', '--no-ff', '--no-edit', 'theirs']),
      ),
      <String>{'i18n_merge_driver.dart', 'patched_pub.dart', 'gen_i18n.dart'},
    );
    expect(
      File('$wt/s.i18n.json').readAsStringSync(),
      '{\n  "a": "theirs"\n}\n',
      reason: '合并驱动（探针）的结果没落到工作区，驱动没按注册命令跑通',
    );
  }, timeout: const Timeout(Duration(minutes: 3)));
}
