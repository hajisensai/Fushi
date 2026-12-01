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
///     新加一个 git 入口而不进场景就红；认不出来的注册写法（键名或值来自变量、
///     提到「git 会执行的键」却不是可解析的 `git config` 写入）同样红，不默默漏过。
///  2. 实跑：临时仓库 + linked worktree，装真钩子块、按 setup 注册的原样命令
///     接驱动，FLUTTER_ROOT 指向一份假 SDK——它的启动脚本和自带 dart 都是记录
///     身份与 `GIT_DIR` 的探针。每次 checkout / merge 后入口起的必须是 SDK 自带
///     的 dart 二进制、且看到的 `GIT_DIR` 是 `<unset>`；同一钩子里用户自己的一行
///     （对照组）必须看得到 `GIT_DIR`，证明场景确实带着这些变量。探针不是真
///     SDK，测试本身绝不会把跑测试那台机器的 SDK 写坏。
void main() {
  final Directory repoRoot = Directory('..').absolute;
  String read(String rel) =>
      File('${repoRoot.path}/$rel').readAsStringSync().replaceAll('\r\n', '\n');

  /// setup / bootstrap 往 git config 里注册命令的源文件。
  const List<String> registrationSources = <String>[
    'tool/setup_worktree.ps1',
    'tool/bootstrap.ps1',
    'tool/bootstrap.sh',
    'tool/git_hooks/install.sh',
  ];

  /// 扫全部注册源：git 会执行的键 → 命令，外加认不出来的写法。
  GitConfigScan registeredGitCommands() {
    final GitConfigScan all = GitConfigScan();
    for (final String rel in registrationSources) {
      if (!File('${repoRoot.path}/$rel').existsSync()) continue;
      final GitConfigScan one = scanGitConfigRegistrations(read(rel));
      all.commands.addAll(one.commands);
      all.problems.addAll(one.problems.map((String p) => '$rel: $p'));
    }
    return all;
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

  group('登记面解析器', () {
    test('git config 的各种写入写法都解析得出键与值', () {
      for (final String src in <String>[
        r'& git -C $here config --local merge.x.driver "dart fushi/tool/x.dart %O %A %B"',
        'git config set merge.x.driver "dart fushi/tool/x.dart %O %A %B"',
        'git config set --local --comment c merge.x.driver '
            "'dart fushi/tool/x.dart %O %A %B'",
        'git config --replace-all merge.x.driver \\\n'
            '  "dart fushi/tool/x.dart %O %A %B"',
        '& git config `\n  merge.x.driver "dart fushi/tool/x.dart %O %A %B"',
      ]) {
        final GitConfigScan s = scanGitConfigRegistrations(src);
        expect(s.problems, isEmpty, reason: src);
        expect(s.commands, <String, String>{
          'merge.x.driver': 'dart fushi/tool/x.dart %O %A %B',
        }, reason: src);
      }
    });

    test('只读 / 删除 / 注释 / 无关键不算注册', () {
      final GitConfigScan s = scanGitConfigRegistrations(
        '# git config core.hooksPath .githooks\n'
        'git config --get merge.x.driver\n'
        'git config unset alias.gen\n'
        r'git -C $here config merge.x.name "X merge"'
        '\n'
        'git config core.autocrlf false\n',
      );
      expect(s.problems, isEmpty);
      expect(s.commands, isEmpty);
    });

    test('认不出来的写法判红，不默默漏过', () {
      for (final String src in <String>[
        r'git config alias.gen $cmd',
        r'git config alias.gen "sh $script"',
        r'git config $key "sh tool/git_hooks/x.sh"',
        r"$k = 'alias.gen'",
        'git config',
      ]) {
        expect(
          scanGitConfigRegistrations(src).problems,
          isNotEmpty,
          reason: src,
        );
      }
    });
  });

  test('登记面：git 能跑的入口都在 tool/git_hooks/ 下，且都在实跑场景里', () {
    final GitConfigScan scan = registeredGitCommands();
    expect(
      scan.problems,
      isEmpty,
      reason: '注册源里有认不出来的 git 命令注册写法：键名与值都要写成字面量的 `git config <键> <值>`',
    );
    final Map<String, String> registered = scan.commands;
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
    // 被当合并驱动的 dart 调用时把 theirs 写进 %A。身份逐个写死（不从 $0 推，
    // `bin/dart` 与 `dart-sdk/bin/dart` 的末两段一样，推不出是谁）。
    final String sdk = '$root/sdk';
    const String bundledDart = 'sdk-dart';
    final Map<String, String> probes = <String, String>{
      'bin/dart': 'launcher-dart',
      'bin/flutter': 'launcher-flutter',
      'bin/cache/dart-sdk/bin/dart': bundledDart,
    };
    for (final MapEntry<String, String> p in probes.entries) {
      final String path = '$sdk/${p.key}';
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync('''#!/bin/sh
printf '%s %s %s\\n' ${p.value} "\$(basename "\${1:-none}")" "\${GIT_DIR-<unset>}" >> "\$PROBE_LOG"
case "\${1:-}" in *i18n_merge_driver.dart) cp "\$4" "\$3" ;; esac
exit 0
''');
    }
    // 入口脚本与对照组都直接执行探针（和真 SDK 的二进制一样），POSIX 上要
    // 可执行位（写出来是 0644，直接执行报 126）。经本测试本来就依赖的 sh 去
    // chmod：各平台同一条路径（Windows 的 MSYS sh 凭 shebang 认可执行，chmod
    // 无害），也不用写平台判断——dist 调度按源码里的平台判断把整个文件钉到那个
    // 平台，POSIX 节点就再也跑不到它。
    final ProcessResult chmod = Process.runSync('sh', <String>[
      '-c',
      r'chmod +x "$@"',
      'sh',
      for (final String rel in probes.keys) '$sdk/$rel',
    ]);
    expect(chmod.exitCode, 0, reason: 'chmod +x 探针: ${chmod.stderr}');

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
        registeredGitCommands().commands['merge.fushi-i18n-json.driver']!;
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
        expect(r[0], bundledDart, reason: '$what：对照组该起假 SDK 自带的 dart：$rows');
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
          r[0],
          bundledDart,
          reason:
              '$what：${r[1]} 经 ${r[0]} 起了——入口只许起 SDK 自带的 dart 二进制'
              '（bin/cache/dart-sdk/bin/dart），不起会碰 SDK git 状态的启动脚本：$rows',
        );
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

/// [scanGitConfigRegistrations] 的结果。
class GitConfigScan {
  /// git 会当命令执行的键 → 注册的值。
  final Map<String, String> commands = <String, String>{};

  /// 认不出来的写法（每条带行文本）。
  final List<String> problems = <String>[];
}

/// git 会把值当命令（或命令位置）执行的 config 键。git 的节名与键名不分大小写。
final RegExp _executedKey = RegExp(
  r'(?<![\w.-])(?:merge\.[\w.-]+\.driver'
  r'|filter\.[\w.-]+\.(?:clean|smudge|process)'
  r'|diff\.[\w.-]+\.(?:textconv|command)'
  r'|alias\.[\w.-]+'
  r'|core\.(?:hookspath|sshcommand|fsmonitor|editor|pager|askpass)'
  r'|sequence\.editor|credential\.helper|gpg\.program)(?![\w.-])',
  caseSensitive: false,
);

/// shell / PowerShell 的一个词：去掉引号后的文本，以及它是不是字面量
/// （不含 `$` 展开、命令替换、PowerShell 反引号转义）。
class _Word {
  const _Word(this.text, {required this.literal});
  final String text;
  final bool literal;
}

/// 把一行拆成词。未加引号处的 `#` 开头的词起到行尾都是注释。
List<_Word> _words(String line) {
  final List<_Word> out = <_Word>[];
  int i = 0;
  while (i < line.length) {
    while (i < line.length && (line[i] == ' ' || line[i] == '\t')) {
      i++;
    }
    if (i >= line.length || line[i] == '#') break;
    final StringBuffer text = StringBuffer();
    bool literal = true;
    while (i < line.length && line[i] != ' ' && line[i] != '\t') {
      final String c = line[i];
      if (c == "'") {
        final int end = line.indexOf("'", i + 1);
        final int stop = end < 0 ? line.length : end;
        text.write(line.substring(i + 1, stop));
        if (end < 0) literal = false;
        i = stop + 1;
      } else if (c == '"') {
        final int end = line.indexOf('"', i + 1);
        final int stop = end < 0 ? line.length : end;
        final String seg = line.substring(i + 1, stop);
        if (end < 0 || seg.contains(r'$') || seg.contains('`')) {
          literal = false;
        }
        text.write(seg);
        i = stop + 1;
      } else {
        if (c == r'$' || c == '`' || c == '(' || c == ')') literal = false;
        text.write(c);
        i++;
      }
    }
    out.add(_Word(text.toString(), literal: literal));
  }
  return out;
}

/// 带一个参数的 `git config` 选项（不写成 `--opt=值` 时下一个词是它的参数）。
const Set<String> _configOptionsWithArg = <String>{
  '-f',
  '--file',
  '--blob',
  '--type',
  '--comment',
  '--default',
  '--value',
  '--url',
};

/// 不写入的 `git config` 选项与子命令（读、删、列、改节名、开编辑器）。
final RegExp _configNonWrite = RegExp(
  r'^(?:--get(?:-all|-regexp|-urlmatch|-color|-colorbool)?|--unset(?:-all)?'
  r'|--list|-l|--rename-section|--remove-section|--edit|-e'
  r'|get|unset|list|rename-section|remove-section|edit)$',
);

/// 从 shell / PowerShell 源码里找出所有 `git config` 写入的、git 会执行的键。
///
/// 写法认得：`git [-C <dir>] config [选项] [set] [选项] <键> <值>`，含
/// `--local` / `--replace-all` / `--add` / `--file x` 等选项和新版 `set` 子命令，
/// 续行用 `\`（sh）或反引号（PowerShell）。键名或值不是字面量、或者某行提到
/// git 会执行的键却不是可解析的 `git config` 调用（例如先赋给变量再传），一律记进
/// [GitConfigScan.problems]——宁可红，不默默漏过。
GitConfigScan scanGitConfigRegistrations(String source) {
  final GitConfigScan scan = GitConfigScan();
  final List<String> lines = <String>[];
  final StringBuffer pending = StringBuffer();
  for (final String raw in source.replaceAll('\r\n', '\n').split('\n')) {
    final String trimmed = raw.trimRight();
    if (trimmed.endsWith(r'\') || trimmed.endsWith('`')) {
      pending
        ..write(trimmed.substring(0, trimmed.length - 1))
        ..write(' ');
      continue;
    }
    pending.write(raw);
    lines.add(pending.toString());
    pending.clear();
  }
  if (pending.isNotEmpty) lines.add(pending.toString());

  for (final String line in lines) {
    final List<_Word> words = _words(line);
    final Set<String> handledKeys = <String>{};
    final int gitAt = words.indexWhere(
      (_Word w) => RegExp(r'(?:^|[/\\])git(?:\.exe)?$').hasMatch(w.text),
    );
    final int configAt = gitAt < 0
        ? -1
        : words.indexWhere((_Word w) => w.text == 'config', gitAt + 1);
    if (configAt >= 0) {
      int j = configAt + 1;
      bool write = true;
      bool skipOptions() {
        while (j < words.length && words[j].text.startsWith('-')) {
          final String opt = words[j].text;
          if (_configNonWrite.hasMatch(opt)) write = false;
          j += _configOptionsWithArg.contains(opt) ? 2 : 1;
        }
        return j < words.length;
      }

      if (skipOptions() && words[j].text == 'set') {
        j++;
        skipOptions();
      } else if (j < words.length && _configNonWrite.hasMatch(words[j].text)) {
        write = false;
        j++;
        skipOptions();
      }
      if (j >= words.length || !words[j].literal) {
        if (write) {
          scan.problems.add('认不出 git config 的键名：$line');
        }
      } else {
        final String key = words[j].text;
        handledKeys.add(key.toLowerCase());
        if (write && _isExecutedKey(key)) {
          if (j + 1 >= words.length || !words[j + 1].literal) {
            scan.problems.add('$key 的值不是字面量（来自变量 / 展开），看不出 git 会跑什么：$line');
          } else {
            scan.commands[key] = words[j + 1].text;
          }
        }
      }
    }
    // 兜底：非注释部分提到 git 会执行的键，却不是上面认出的 git config 调用。
    final String code = words.map((_Word w) => w.text).join(' ');
    for (final RegExpMatch m in _executedKey.allMatches(code)) {
      final String key = m.group(0)!.toLowerCase();
      if (!handledKeys.contains(key)) {
        scan.problems.add(
          '提到 git 会执行的键 ${m.group(0)}，但不是可解析的 git config 写入：$line',
        );
      }
    }
  }
  return scan;
}

bool _isExecutedKey(String key) {
  final Match? m = _executedKey.matchAsPrefix(key);
  return m != null && m.end == key.length;
}
