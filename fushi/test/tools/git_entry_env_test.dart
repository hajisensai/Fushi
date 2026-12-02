import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// 本仓交给 git 去跑的脚本（post-checkout / post-merge 钩子、合并驱动）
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
///  1. 登记面：扫描面从 `git ls-files` 派生（全部受跟踪的脚本 / 配置 / 代码，见
///     [_scanSurface]），不手列文件。其中每一处 git 配置写入——持久的
///     `git config`、单次的 `git -c`、Dart / JS / Python / Rust 参数表与
///     PowerShell `@( … )` 数组里的 `'config', 键, 值` 与 `'-c', '键=值'`、
///     `GIT_CONFIG_KEY_<n>` 环境注入——只要键不在一份很短的无害白名单
///     （[_inertKey]）里，就当成 git 会执行的命令：值必须整串就是
///     `sh tool/git_hooks/<入口>.sh [%O %A %B]`（[_entryCommand]），且入口在下面
///     的实跑场景里。`include.path` / `includeIf.*.path`、`GIT_CONFIG_GLOBAL` 这类
///     引入别的配置文件的写法一律红（被引入的文件里能定义驱动 / 别名，扫描看
///     不到）；键名、值或 git 的子命令认不出来（变量、PowerShell `@` 展开）同样
///     红。钩子只许 `tool/git_hooks/install.sh` 装：别的文件里取了 git 目录
///     （`--git-dir` / `--git-common-dir` / `--absolute-git-dir` / `--git-path`、
///     `.git` 路径）又出现 `hooks` 路径段，或把 git 目录与 hooks / config 拼成
///     路径，就红（[findGitDirWrites]）。新出现的执行类键、新的注册源都默认变红，
///     而不是默认放行；逐文件核过的例外按「键 + 值的形状」/ 行原文登记。
///  2. 实跑：临时仓库 + linked worktree，装真钩子块（预先放着上一版不清变量的
///     块，验 install.sh 原地升级且幂等）、按 install.sh 注册的原样命令接两个合并
///     驱动，FLUTTER_ROOT 指向一份假 SDK——它的启动脚本和自带 dart 都是记录
///     身份与 `GIT_DIR` 的探针。每次 checkout / merge 后入口起的必须是 SDK 自带
///     的 dart 二进制、且看到的 `GIT_DIR` 是 `<unset>`；checkout 到 gen_i18n.sh
///     还是旧版（不清变量、经启动脚本起 Dart）的提交时，旧脚本看到的也必须是
///     `<unset>`——变量由所有 worktree 共用的钩子块自己清。同一钩子里用户自己的
///     一行（对照组）必须看得到 `GIT_DIR`，证明场景确实带着这些变量。探针不是
///     真 SDK，测试本身绝不会把跑测试那台机器的 SDK 写坏。
void main() {
  final Directory repoRoot = Directory('..').absolute;
  String read(String rel) =>
      File('${repoRoot.path}/$rel').readAsStringSync().replaceAll('\r\n', '\n');

  /// 扫全部受跟踪文件：git 会执行的写入 → 命令，外加认不出来 / 不许的写法。
  GitConfigVerdict registeredGitCommands() {
    final GitConfigVerdict all = GitConfigVerdict();
    for (final String rel in _scanSurface(repoRoot.path)) {
      final String? text = _readText(File('${repoRoot.path}/$rel'));
      if (text == null) continue;
      all.scannedFiles.add(rel);
      final GitConfigVerdict one = judgeGitConfigWrites(
        scanGitConfigRegistrations(text),
        reviewed: _reviewedNonCommandWrites[rel] ?? const <String, RegExp>{},
      );
      one.commands.forEach((String key, String value) {
        all.commands.putIfAbsent(key, () => value);
        all.sources.putIfAbsent(key, () => rel);
      });
      final Map<String, String> opaque =
          _reviewedOpaqueGitCalls[rel] ?? const <String, String>{};
      all.problems.addAll(
        one.problems
            .where(
              (String p) =>
                  !opaque.keys.any((String l) => p.trimRight().endsWith(l)),
            )
            .map((String p) => '$rel: $p'),
      );
      if (rel != 'tool/git_hooks/install.sh') {
        final Map<String, String> ok =
            _reviewedGitDirLines[rel] ?? const <String, String>{};
        all.problems.addAll(
          findGitDirWrites(text)
              .where((String l) => !ok.containsKey(l))
              .map(
                (String l) =>
                    '$rel: 直接碰了 git 钩子目录 / 配置文件（钩子只许 tool/git_hooks/install.sh 装，'
                    '配置只许经 git config 写）：$l',
              ),
        );
      }
    }
    return all;
  }

  /// install.sh 写进钩子块、由钩子调用的脚本。install.sh 是唯一装钩子的地方：
  /// [findGitDirWrites] 按机制（取 git 目录 + 出现 `hooks` 路径段 / 把 git 目录
  /// 与 hooks、config 拼成路径）扫全部受跟踪文件，核过的行逐条登记在
  /// [_reviewedGitDirLines]。它是源码扫描：`git rev-parse` 的输出经过别的进程、
  /// 文件中转后再拼路径的写法看不到——钩子块本身先清变量再调脚本（实跑 ④）兜住
  /// 这类漏网的后果。
  Set<String> hookScripts() {
    final String installer = read('tool/git_hooks/install.sh');
    return RegExp(
        r'tool/git_hooks/([\w.-]+\.sh)',
      ).allMatches(installer).map((RegExpMatch m) => m.group(1)!).toSet()
      ..remove('install.sh');
  }

  /// 实跑场景覆盖到的 git 入口脚本。新入口要先在下面加场景再加进这里。
  const Set<String> covered = <String>{
    'gen_i18n.sh',
    'i18n_merge_driver.sh',
    'bugs_index_merge_driver.sh',
  };

  /// tool/git_hooks/ 下不是 git 入口的脚本：安装器与入口共用的库 / 起 Dart 的
  /// 公共跑法（入口经它们起 Dart，实跑场景随入口一起覆盖到）。
  const Set<String> helpers = <String>{
    'install.sh',
    'git_env.sh',
    'run_repo_dart.sh',
  };

  group('登记面解析器', () {
    Map<String, String> commandsOf(String src) =>
        judgeGitConfigWrites(scanGitConfigRegistrations(src)).commands;
    List<String> problemsOf(String src) =>
        judgeGitConfigWrites(scanGitConfigRegistrations(src)).problems;

    test('git config 的各种写入写法都解析得出键与值', () {
      for (final String src in <String>[
        r'& git -C $here config --local merge.x.driver "dart fushi/tool/x.dart %O %A %B"',
        'git config set merge.x.driver "dart fushi/tool/x.dart %O %A %B"',
        'git config set --local --comment c merge.x.driver '
            "'dart fushi/tool/x.dart %O %A %B'",
        'git config --replace-all merge.x.driver \\\n'
            '  "dart fushi/tool/x.dart %O %A %B"',
        '& git config `\n  merge.x.driver "dart fushi/tool/x.dart %O %A %B"',
        'cd x && git config merge.x.driver "dart fushi/tool/x.dart %O %A %B"',
        'git -c merge.x.driver="dart fushi/tool/x.dart %O %A %B" merge y',
        "_git(repo, <String>['config', 'merge.x.driver', "
            "'dart fushi/tool/x.dart %O %A %B']);",
        "Process.run('git', <String>[\n  '-c',\n"
            "  'merge.x.driver=dart fushi/tool/x.dart %O %A %B',\n  'merge',\n]);",
        "\$env:GIT_CONFIG_COUNT = '1'\n"
            "\$env:GIT_CONFIG_KEY_0 = 'merge.x.driver'\n"
            "\$env:GIT_CONFIG_VALUE_0 = 'dart fushi/tool/x.dart %O %A %B'\n",
        // PowerShell 的 @( … ) 数组参数（本仓 build.ps1 / build_runtime.ps1 在用）。
        "Invoke-Checked git @('-C', \$Src, 'config', 'merge.x.driver', "
            "'dart fushi/tool/x.dart %O %A %B')",
        "& git @('-C',\$here,'config','merge.x.driver',"
            "'dart fushi/tool/x.dart %O %A %B')",
        "Run-Native git @(\n  '-C'\n  \$Src\n  'config'\n  'merge.x.driver'\n"
            "  'dart fushi/tool/x.dart %O %A %B'\n)",
        "& \$gitExe @('config', 'merge.x.driver', "
            "'dart fushi/tool/x.dart %O %A %B')",
        "Invoke-Git @('-C', \$self, 'config', 'merge.x.driver', "
            "'dart fushi/tool/x.dart %O %A %B')",
        // 名字带 git 的调用 / 第一个参数是 git 可执行文件 / Rust。
        "_gitRun(<String>['config', 'merge.x.driver', "
            "'dart fushi/tool/x.dart %O %A %B']);",
        "runProcess(gitExe, <String>['config', 'merge.x.driver', "
            "'dart fushi/tool/x.dart %O %A %B']);",
        'Command::new("git").current_dir(&dir).args(["config", '
            '"merge.x.driver", "dart fushi/tool/x.dart %O %A %B"])',
        'Command::new("git").args(&["-c", '
            '"merge.x.driver=dart fushi/tool/x.dart %O %A %B", "merge"])',
        // Python 名字带 git 的变参包装（tool/native_crates_test.py 的
        // self.git、tool/gen_dev_activity_svg_test.py 的 _git(repo, …)）。
        'self.git("config", "merge.x.driver", '
            '"dart fushi/tool/x.dart %O %A %B")',
        '_git(repo, "config", "merge.x.driver", '
            '"dart fushi/tool/x.dart %O %A %B", when="x")',
        'git(\n    "-c",\n    "merge.x.driver=dart fushi/tool/x.dart %O %A %B",\n'
            '    "merge",\n)',
      ]) {
        final GitConfigVerdict v = judgeGitConfigWrites(
          scanGitConfigRegistrations(src),
        );
        expect(v.problems, isEmpty, reason: src);
        expect(v.commands, <String, String>{
          'merge.x.driver': 'dart fushi/tool/x.dart %O %A %B',
        }, reason: src);
      }
    });

    test('白名单外的键默认当成会执行，不靠执行键清单认', () {
      for (final MapEntry<String, String> e in <String, String>{
        'git config mergetool.x.cmd "dart foo.dart"': 'mergetool.x.cmd',
        'git config credential.https://example.com.helper "dart foo.dart"':
            'credential.https://example.com.helper',
        'git config pull.rebase true': 'pull.rebase',
        'git config alias.x "!dart foo.dart"': 'alias.x',
      }.entries) {
        expect(commandsOf(e.key).keys, <String>[e.value], reason: e.key);
      }
    });

    test('只读 / 删除 / 注释 / 白名单键 / 非 git 的同名参数不算注册', () {
      for (final String src in <String>[
        '# git config core.hooksPath .githooks',
        '// git config core.hooksPath .githooks',
        'git config --get merge.x.driver',
        'git config unset alias.gen',
        r'git -C $here config merge.x.name "X merge"',
        'git config core.autocrlf false',
        r'git config user.email "$EMAIL"',
        "git -c core.autocrlf=false -c 'user.name=t' commit -m x",
        "_git(repo, <String>['config', 'user.email', 'a@b']);",
        "p.join(home, 'config', 'shortcuts.vdf')",
        "Process.run('ffmpeg', <String>['-i', a, '-c', 'copy', out]);",
        "<String>['-c', 'copy']",
        "runFushiServerCli(<String>['-c', config.path, 'init'])",
        "Process.runSync('git', ['ls-files', '-i', '-c', '--exclude-standard']);",
        "Process.runSync(bash, <String>['-c', 'chmod +x \"\\\$1\"', '-', f]);",
        "Invoke-Checked git @('-C', \$Src, 'checkout', '-q', \$Rev)",
        "Run-Native cmake @('-c', 'x=y')",
        "& git @('ls-files', '-c')",
        'Command::new("ffmpeg").args(["-i", a, "-c", "copy", out])',
        '-e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory '
            "-e GIT_CONFIG_VALUE_0='*'",
        'self.git("config", "user.email", "t@example.invalid")',
        '_git(repo, "commit", "-qm", "base", when="2026-08-10")',
        'def git(self, *args: str) -> str:',
        'def _git(repo: str, *args: str, when: str = "") -> None:',
        r"throw ProcessException('git', args, '${r.stderr}', r.exitCode);",
        'print(*args)',
        "Process.run('dart', args)",
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
        expect(commandsOf(src), isEmpty, reason: src);
      }
    });

    test('认不出来或引入别的配置文件的写法判红，不默默漏过', () {
      for (final String src in <String>[
        r'git config alias.gen $cmd',
        r'git config alias.gen "sh $script"',
        r'git config $key "sh tool/git_hooks/x.sh"',
        r'git config @args',
        r'& git @gitArgs',
        r'git $args',
        r'git "$@"',
        r'& git $(Get-Args)',
        r"$a = @('config', 'merge.x.driver', 'dart x'); & git @a",
        "Invoke-Checked git @('config', \$key, 'dart x')",
        'git config',
        'git config include.path ../tool/fushi.gitconfig',
        'git config includeIf.gitdir:~/w/.path x.gitconfig',
        r'git -c "alias.x=$cmd" x',
        'git --config-env=alias.x=CMD x',
        "_git(repo, <String>['config', key, value]);",
        r"_git(repo, <String>['-c', 'alias.x=${cmd}', 'x']);",
        r'$env:GIT_CONFIG_KEY_0 = $key',
        'export GIT_CONFIG_GLOBAL=tool/fushi.gitconfig',
        "export GIT_CONFIG_PARAMETERS=\"'alias.x=!dart'\"",
        // 与 shell 的 `git $args` 同一类：git 的参数来自变量 / 展开。
        "Process.runSync('git', args, workingDirectory: d);",
        "Process.runSync(\n  'git',\n  args,\n  stdoutEncoding: null,\n);",
        "spawnSync('git', args)",
        'runProcess(gitExe, args)',
        'subprocess.run(["git"] + args, cwd=repo)',
        'subprocess.run(["git", "-C", d] + list(args))',
        'run(["git", *args], self.tmp)',
        "Process.run('git', <String>['-C', d, ...rest]);",
        'self.git(*args)',
        '_git(repo, *args)',
        '_git(repo, "config", key, "dart x")',
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
    });

    test('直接碰钩子目录 / git 配置文件判红（按机制：取 git 目录再拼 hooks / config）', () {
      for (final String src in <String>[
        r'hooks=$(git rev-parse --git-path hooks)',
        'cp x .git/hooks/post-merge',
        'printf x >> .git/config',
        "git(<String>['rev-parse', '--git-path', 'hooks']);",
        r'cp x "$(git rev-parse --git-dir)/hooks/post-merge"',
        r'cp x "$(git rev-parse --git-common-dir)/hooks/post-merge"',
        r'printf x >> "$(git rev-parse --absolute-git-dir)/config"',
        // 取目录与拼路径分在两行、经过变量（tool/symindex/refresh.ps1 的写法）。
        "\$commonDir = (& git rev-parse --git-common-dir).Trim()\n"
            "Copy-Item x (Join-Path \$commonDir 'hooks/post-merge')",
        "final String gitDir = run(<String>['rev-parse', '--absolute-git-dir']);\n"
            "File(p.join(gitDir, 'hooks', 'post-merge')).writeAsStringSync(x);",
        "common=\$(git rev-parse --git-common-dir)\nd=\"\$common\"\n"
            "cp x \"\$d/hooks/post-merge\"",
        "File(p.join(gitDir, 'config')).writeAsStringSync(x);",
        r'Add-Content (Join-Path $gitDir "config") x',
      ]) {
        expect(findGitDirWrites(src), isNotEmpty, reason: src);
      }
      for (final String src in <String>[
        '# git rev-parse --git-path hooks',
        "expect(installer, contains('--git-path hooks'));",
        "git(<String>['rev-parse', '--git-path', 'shallow']);",
        r'common=$(git rev-parse --git-common-dir); echo "$common/info"',
        "git config merge.x.name y\ngit rev-parse --git-dir",
        "Process.run('git', <String>['config', 'user.name', 'x']);",
        "subprocess.run([\"git\", \"config\", \"user.name\", \"x\"])",
        "d=\$(git rev-parse --git-dir)\nls .dart_tool/hooks_runner/shared",
        // 不取 git 目录的文件里出现 hooks 路径段（如 Claude 钩子目录）不算。
        "cp x .claude/hooks/y.mjs",
      ]) {
        expect(findGitDirWrites(src), isEmpty, reason: src);
      }
    });

    test('入口命令整串锚定：不许在入口后面链别的命令', () {
      for (final String ok in <String>[
        'sh tool/git_hooks/i18n_merge_driver.sh %O %A %B',
        'sh tool/git_hooks/gen_i18n.sh',
      ]) {
        expect(_entryCommand.hasMatch(ok), isTrue, reason: ok);
      }
      for (final String bad in <String>[
        'sh tool/git_hooks/i18n_merge_driver.sh %O && dart x',
        'sh tool/git_hooks/gen_i18n.sh; dart x',
        'sh tool/git_hooks/gen_i18n.sh | dart x',
        r'sh tool/git_hooks/gen_i18n.sh $(dart x)',
        'sh tool/git_hooks/gen_i18n.sh\ndart x',
        'dart fushi/tool/i18n_merge_driver.dart %O %A %B',
      ]) {
        expect(_entryCommand.hasMatch(bad), isFalse, reason: bad);
      }
    });

    test('逐文件例外按「键 + 值的形状」放行，同键改成别的值照样当命令', () {
      final Map<String, RegExp> reviewed = <String, RegExp>{
        'merge.fushi-i18n-json.driver': RegExp(r'^sh "\$entry" %O %A %B$'),
      };
      GitConfigVerdict judge(String src) => judgeGitConfigWrites(
        scanGitConfigRegistrations(src),
        reviewed: reviewed,
      );
      final GitConfigVerdict ok = judge(
        "git(<String>['config', 'merge.fushi-i18n-json.driver', "
        "'sh \"\$entry\" %O %A %B']);",
      );
      expect(ok.commands, isEmpty);
      expect(ok.problems, isEmpty);
      final GitConfigVerdict changed = judge(
        "git(<String>['config', 'merge.fushi-i18n-json.driver', "
        "'dart fushi/tool/i18n_merge_driver.dart %O %A %B']);",
      );
      expect(changed.commands.keys, <String>['merge.fushi-i18n-json.driver']);
    });
  });

  test('登记面：git 能跑的入口都在 tool/git_hooks/ 下，且都在实跑场景里', () {
    final GitConfigVerdict scan = registeredGitCommands();
    expect(
      scan.scannedFiles,
      containsAll(<String>[
        'tool/setup_worktree.ps1',
        'tool/bootstrap.sh',
        'tool/git_hooks/install.sh',
        '.github/workflows/release-desktop.yml',
      ]),
      reason: '扫描面（git ls-files 派生）没覆盖到已知的 git 配置写入源',
    );
    expect(
      scan.problems,
      isEmpty,
      reason:
          '受跟踪文件里有认不出来或不许的 git 配置写法：键名与值都要写成字面量；'
          '真的不会让 git 执行任何东西的键加进 _inertKey，单个文件里的特例加进 '
          '_reviewedNonCommandWrites 并写明理由：\n${scan.problems.join('\n')}',
    );
    final Map<String, String> registered = scan.commands;
    for (final String key in <String>[
      'merge.fushi-i18n-json.driver',
      'merge.fushi-bugs-index.driver',
    ]) {
      expect(
        scan.sources[key],
        'tool/git_hooks/install.sh',
        reason: '解析器没认出 install.sh 注册的合并驱动 $key，登记面扫描失效',
      );
    }
    final Set<String> entries = <String>{...hookScripts()};
    for (final MapEntry<String, String> e in registered.entries) {
      final RegExpMatch? m = _entryCommand.firstMatch(e.value);
      expect(
        m,
        isNotNull,
        reason:
            '${scan.sources[e.key]}：${e.key} 写成「${e.value}」。不在无害白名单里的键都当作 '
            'git 会执行的命令，必须整串就是 `sh tool/git_hooks/<入口>.sh [%O %A %B …]`'
            '（不许再用 ; && | 链别的命令），入口先 '
            'fushi_drop_git_env 再起 Dart（直接 dart / flutter 会把共用 SDK 的版本缓存写坏）；'
            '确实不执行任何东西的键加进 _inertKey',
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
      onDisk.difference(helpers),
      covered,
      reason: 'tool/git_hooks/ 下的脚本除 helpers 外都是 git 入口，都要有实跑场景',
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
case "\${1:-}" in
  *i18n_merge_driver.dart) cp "\$4" "\$3" ;;
  *bug.dart) cp "\$5" "\$4" ;;
esac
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
      'tool/bug.dart',
    ]) {
      File('$main/$rel')
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() {}\n');
    }
    File('$main/.gitattributes').writeAsStringSync(
      '*.i18n.json merge=fushi-i18n-json\n*.bugs merge=fushi-bugs-index\n',
    );
    File('$main/s.i18n.json').writeAsStringSync('{\n  "a": "base"\n}\n');
    File('$main/b.bugs').writeAsStringSync('base\n');

    ok(main, <String>['init', '-q', '-b', 'main']);
    ok(main, <String>['config', 'core.autocrlf', 'false']);

    // 钩子目录（主 checkout 与所有 worktree 共用）预先放着上一版 install.sh 写的块
    // ——它不清变量、直接调「刚 checkout 出来那棵树」里的 gen_i18n.sh——和用户自己
    // 的一行（对照组：直接起「SDK 的 dart」，留在块后照常跑，必须看得到 GIT_DIR）。
    // 重跑 install.sh（setup_worktree.ps1 / bootstrap.sh 每次都跑）必须把旧块原地
    // 换成新块，且幂等。
    final String installer = read('tool/git_hooks/install.sh');
    String marker(String name) => RegExp(
      "^$name='([^']+)'\$",
      multiLine: true,
    ).firstMatch(installer)!.group(1)!;
    final String begin = marker('begin');
    final String end = marker('end');
    final ProcessResult hooksDir = git(main, <String>[
      'rev-parse',
      '--path-format=absolute',
      '--git-path',
      'hooks',
    ]);
    final String hooks = (hooksDir.stdout as String).trim();
    const String controlLine =
        '"\$FLUTTER_ROOT/bin/cache/dart-sdk/bin/dart" control';
    String legacyCall(String hook) => '  sh "\$_fushi_gen_i18n" $hook "\$@"\n';
    const List<String> hookNames = <String>['post-checkout', 'post-merge'];
    for (final String hook in hookNames) {
      File('$hooks/$hook')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '#!/bin/sh\n$begin\n'
          '_fushi_gen_i18n="\$(git rev-parse --show-toplevel 2>/dev/null)'
          '/tool/git_hooks/gen_i18n.sh"\n'
          'if [ -f "\$_fushi_gen_i18n" ]; then\n${legacyCall(hook)}fi\n'
          '$end\n$controlLine\n',
        );
    }
    Map<String, String> installHooks() {
      final ProcessResult r = Process.runSync('sh', <String>[
        'tool/git_hooks/install.sh',
      ], workingDirectory: main);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      return <String, String>{
        for (final String hook in hookNames)
          hook: File('$hooks/$hook').readAsStringSync(),
      };
    }

    final Map<String, String> installed = installHooks();
    for (final String hook in hookNames) {
      final String text = installed[hook]!;
      expect(
        begin.allMatches(text).length,
        1,
        reason: '$hook：fushi 块必须原地替换、只留一份：\n$text',
      );
      expect(
        text,
        isNot(contains(legacyCall(hook))),
        reason: '$hook：旧版钩子块（不清变量直接调脚本）没被换掉：\n$text',
      );
      expect(
        text.trimRight(),
        endsWith(controlLine),
        reason: '$hook：块外用户自己的行必须原样保留：\n$text',
      );
    }
    expect(installHooks(), installed, reason: '重跑 install.sh 必须幂等');

    // 合并驱动：install.sh 在临时仓库里写的 git config，必须就是登记面从本仓源码里
    // 读出的注册命令（整串是 tool/git_hooks/ 的入口）。命令若不经入口（例如直接
    // `dart …`），下面的合并会带着 GIT_DIR 起本机真 SDK 的启动脚本、把它写坏——
    // 先拦下，不跑。
    final Map<String, String> registered = registeredGitCommands().commands;
    for (final String key in <String>[
      'merge.fushi-i18n-json.driver',
      'merge.fushi-bugs-index.driver',
    ]) {
      final String driver = registered[key]!;
      expect(
        _entryCommand.hasMatch(driver),
        isTrue,
        reason: '合并驱动注册命令必须整串是 tool/git_hooks/ 入口脚本：$key = $driver',
      );
      final ProcessResult got = git(main, <String>['config', '--get', key]);
      expect(
        (got.stdout as String).trim(),
        driver,
        reason: '$key：install.sh 没按登记写',
      );
    }

    ok(main, <String>['add', '-A']);
    ok(main, <String>['commit', '-q', '-m', 'base']);
    ok(main, <String>['branch', 'side']);
    ok(main, <String>['branch', 'theirs']);
    // 上一版的 gen_i18n.sh（BUG-5749 修复前 71d205e412 起的提交）：不清变量，经
    // SDK 启动脚本起 Dart。审查旧 PR 分支时 checkout 到这样的提交是常事。
    ok(main, <String>['checkout', '-q', '-b', 'legacy']);
    File(
      '$main/tool/git_hooks/gen_i18n.sh',
    ).writeAsStringSync('#!/bin/sh\n"\$FLUTTER_ROOT/bin/dart" legacy-gen\n');
    ok(main, <String>['commit', '-q', '-am', 'legacy gen_i18n.sh']);
    ok(main, <String>['checkout', '-q', 'theirs']);
    File('$main/s.i18n.json').writeAsStringSync('{\n  "a": "theirs"\n}\n');
    File('$main/b.bugs').writeAsStringSync('theirs\n');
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

    void expectControl(String what, List<List<String>> rows) {
      final List<List<String>> control = rows
          .where((List<String> r) => r[1] == 'control')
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
    }

    void expectClean(String what, List<List<String>> rows, Set<String> want) {
      expectControl(what, rows);
      final List<List<String>> entry = rows
          .where((List<String> r) => r[1] != 'control')
          .toList();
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

    // ③ 合并：两边改同一行 i18n json 与 b.bugs，按行必冲突——两个合并驱动都走；
    // 合并完 post-merge。
    File('$wt/s.i18n.json').writeAsStringSync('{\n  "a": "ours"\n}\n');
    File('$wt/b.bugs').writeAsStringSync('ours\n');
    ok(wt, <String>['commit', '-q', '-am', 'ours']);
    expectClean(
      'merge（合并驱动 + post-merge）',
      run(
        'merge',
        () => ok(wt, <String>['merge', '--no-ff', '--no-edit', 'theirs']),
      ),
      <String>{
        'i18n_merge_driver.dart',
        'bug.dart',
        'patched_pub.dart',
        'gen_i18n.dart',
      },
    );
    expect(
      File('$wt/s.i18n.json').readAsStringSync(),
      '{\n  "a": "theirs"\n}\n',
      reason: 'i18n 合并驱动（探针）的结果没落到工作区，驱动没按注册命令跑通',
    );
    expect(
      File('$wt/b.bugs').readAsStringSync(),
      'theirs\n',
      reason: 'BUGS.md 合并驱动（探针）的结果没落到工作区，驱动没按注册命令跑通',
    );

    // ④ checkout 到 gen_i18n.sh 还是旧版（不清变量、经启动脚本起 Dart）的提交：
    // 钩子块调的是那棵树里的旧脚本，变量只能由所有 worktree 共用的钩子块自己清。
    final List<List<String>> legacyRows = run(
      'checkout（旧版 gen_i18n.sh）',
      () => ok(wt, <String>['checkout', '-q', 'legacy']),
    );
    expectControl('checkout（旧版 gen_i18n.sh）', legacyRows);
    final List<List<String>> legacy = legacyRows
        .where((List<String> r) => r[1] == 'legacy-gen')
        .toList();
    expect(legacy, isNotEmpty, reason: '钩子块没调到旧版 gen_i18n.sh：$legacyRows');
    for (final List<String> r in legacy) {
      expect(
        r.sublist(2).join(' '),
        '<unset>',
        reason:
            '钩子块调旧版 gen_i18n.sh 前没清 git 的仓库局部变量：旧脚本经 SDK 启动脚本'
            '起 Dart，会把共用 SDK 的 flutter.version.json 写坏（BUG-5749）：$legacyRows',
      );
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}

/// 白名单外键（git 会执行的命令）唯一允许的值：整串就是 `sh tool/git_hooks/<入口>.sh`，
/// 后面只许跟 git 的占位符（`%O %A %B` 等）。不许链别的命令（`; dart x`、`&& dart x`），
/// 链上去的命令同样带着 GIT_DIR 起来。
final RegExp _entryCommand = RegExp(
  r'^sh tool/git_hooks/([\w.-]+\.sh)(?: %[OABLPSXY])*$',
);

/// 会被执行、能起 git 的文本格式：脚本、workflow、构建脚本、Dart / JS / Python /
/// Rust 代码。另加无扩展名但带 shebang 的脚本（[_readText] 判）。
final RegExp _scriptFile = RegExp(
  r'(?:\.(?:dart|sh|bash|zsh|ps1|psm1|bat|cmd|yml|yaml|mjs|cjs|js|ts|py|rb|rs'
  r'|gradle|kts|toml)|(?:^|/)(?:Dockerfile|Makefile)|(?:^|/)[^/.]+)$',
);

/// 登记面的扫描面：全部受跟踪的脚本 / 配置 / 代码文件（[_scriptFile]），从
/// `git ls-files` 派生，不手列。只排除文档（不执行）和本文件（解析器的正反例
/// 都写在这里）。
List<String> _scanSurface(String repoRoot) {
  final ProcessResult r = Process.runSync(
    'git',
    <String>['ls-files', '-z'],
    workingDirectory: repoRoot,
    stdoutEncoding: utf8,
  );
  expect(r.exitCode, 0, reason: 'git ls-files 失败：${r.stderr}');
  final List<String> files = (r.stdout as String)
      .split('\u0000')
      .where((String p) => p.isNotEmpty)
      .where((String p) => !p.startsWith('docs/') && _scriptFile.hasMatch(p))
      .where((String p) => p != 'fushi/test/tools/git_entry_env_test.dart')
      .toList();
  expect(files, isNotEmpty, reason: 'git ls-files 没列出任何文件，扫描面为空');
  return files;
}

/// 读成文本；二进制（含 NUL）、超大文件、不带 shebang 的无扩展名文件返回 null。
String? _readText(File f) {
  if (!f.existsSync() || f.lengthSync() > 4 * 1024 * 1024) return null;
  final List<int> bytes = f.readAsBytesSync();
  if (bytes.contains(0)) return null;
  final String name = f.uri.pathSegments.last;
  final bool bare =
      !name.contains('.') && name != 'Dockerfile' && name != 'Makefile';
  if (bare && !(bytes.length > 2 && bytes[0] == 0x23 && bytes[1] == 0x21)) {
    return null;
  }
  return utf8.decode(bytes, allowMalformed: true).replaceAll('\r\n', '\n');
}

/// 逐条核过的白名单外写入：文件 → 键（小写）→ 值原文必须符合的形状。只放单个
/// 文件里的特例（每条写明为什么不会把 Dart 带着 git 的变量起在本仓 / 共用 SDK
/// 上）；通用的无害键进 [_inertKey]。按「键 + 值的形状」放行，不按整键放行：同一
/// 个键将来改成别的值（例如直接 `dart …`）照样判红。
final Map<String, Map<String, RegExp>> _reviewedNonCommandWrites =
    <String, Map<String, RegExp>>{
      // `git -c core.hooksPath=<临时仓库>/no-hooks commit`：指向不存在的目录，
      // 作用是关掉钩子，不会让 git 执行任何东西。
      'fushi/test/build/release_sequence_floor_guard_test.dart':
          <String, RegExp>{
            'core.hookspath': RegExp(r'^\$\{repo\.path\}/no-hooks$'),
          },
      // 临时仓库夹具：驱动注册成 `sh "$entry" %O %A %B`，`entry` 是本仓
      // tool/git_hooks/i18n_merge_driver.sh 的绝对路径——经的正是本文件实跑
      // 场景覆盖的入口脚本，只是路径换成绝对路径。
      'fushi/test/tools/i18n_sync_ops_test.dart': <String, RegExp>{
        'merge.fushi-i18n-json.driver': RegExp(r'^sh "\$entry" %O %A %B$'),
      },
      // 同上：`entry` 是本仓 tool/git_hooks/bugs_index_merge_driver.sh 的绝对路径。
      'fushi/test/tools/bug_index_merge_test.dart': <String, RegExp>{
        'merge.fushi-bugs-index.driver': RegExp(r'^sh "\$entry" %O %A %B$'),
      },
    };

/// 逐文件核过的「参数看不出来」的 git 调用（文件 → 行原文 → 调用点写法）：只放把
/// 参数原样转给 git 的包装本体（与 shell 的 `git "$@"` 转发同一类）。登记的前提是
/// 包装名字带 git，它的调用点（值里写的写法）照常由名字带 git 的调用规则按参数表
/// 扫描；名字不带 git 的包装先改名，不登记（否则调用点整段扫不到）。行原文是
/// 报错里的行（多行调用压成一行）。
const Map<String, Map<String, String>>
_reviewedOpaqueGitCalls = <String, Map<String, String>>{
  'fushi/test/build/native_license_symlink_test.dart': <String, String>{
    '...args,': '转发本体；调用点 _git(dir, <String>[…])',
  },
  'fushi/test/build/release_sequence_floor_guard_test.dart': <String, String>{
    "Process.runSync( 'git', args,": '转发本体；调用点 _git(repo, <String>[…])',
  },
  'fushi/test/build/standalone_packages_guard_test.dart': <String, String>{
    "Process.runSync('git', args, workingDirectory: repo.path);":
        '转发本体；调用点 git(<String>[…])',
  },
  'fushi/test/build/vendored_binaries_manifest_guard_test.dart':
      <String, String>{
        "Process.runSync( 'git', args,": '转发本体；调用点 git(<String>[…])',
      },
  'fushi/test/tools/bug_index_merge_test.dart': <String, String>{
    '...args,': '转发本体；调用点 git(<String>[…])',
  },
  'fushi/test/tools/bug_tool_number_pool_test.dart': <String, String>{
    "Process.runSync('git', args, workingDirectory: dir.path);":
        '转发本体；调用点 git(dir, <String>[…])',
  },
  'fushi/test/tools/bug_tool_renumber_scope_test.dart': <String, String>{
    "Process.runSync('git', args, workingDirectory: dir.path);":
        '转发本体；调用点 git(dir, <String>[…])',
  },
  'fushi/test/tools/dist_snapshot_test.dart': <String, String>{
    "Process.run( 'git', args,": '转发本体；调用点 _git(repo, <String>[…])',
  },
  'fushi/test/tools/feedback_mark_released_script_test.dart': <String, String>{
    "Process.run( 'git', args,": '转发本体；调用点 _git(<String>[…])',
  },
  'fushi/test/tools/heavy_entry_test.dart': <String, String>{
    "Process.runSync( 'git', args,": '转发本体；调用点 git(<String>[…])',
  },
  'fushi/test/tools/heavy_result_cache_test.dart': <String, String>{
    '...args,': '转发本体；调用点 _git(repo, <String>[…])',
  },
  'fushi/test/tools/i18n_sync_ops_test.dart': <String, String>{
    '...args,': '转发本体；调用点 git(<String>[…])',
  },
  'fushi/test/tools/sched_dist_job_test.dart': <String, String>{
    "Process.run('git', <String>['-C', repo, ...args]);":
        '转发本体；调用点 git(<String>[…])',
  },
  'fushi/test/tools/sched_worker_config_test.dart': <String, String>{
    '...args,': '转发本体；调用点 git(<String>[…])',
  },
  'fushi/test/tools/settings_catalog_publish_script_test.dart':
      <String, String>{
        "Process.run( 'git', args,": '转发本体；调用点 git(<String>[…])',
      },
  'fushi/test/tools/update_manifest_publish_race_test.dart': <String, String>{
    "Process.run( 'git', args,": '转发本体；调用点 _git(cwd, <String>[…])',
  },
  'fushi/tool/sched/sched_dist_job.dart': <String, String>{
    "<String>['-C', repoRoot, ...args],": '转发本体；调用点 git(<String>[…])',
  },
  'fushi/tool/test_flow/dist_snapshot.dart': <String, String>{
    "=> Process.run( 'git', args,":
        '转发本体；调用点 gitIn(root) 得到的 GitRunner，调用点 git(<String>[…])',
  },
  'packages/fushi_anki/tool/gen_fushi_card_template_history.dart':
      <String, String>{
        "Process.runSync( 'git', args,":
            '转发本体；调用点 _gitRun(…) / _gitText(<String>[…])',
      },
  'packages/fushi_lints/lib/src/gate/base_ledger.dart': <String, String>{
    "Process.runSync( 'git', args,": '转发本体；调用点 ledgerAt 里的局部 git(<String>[…])',
  },
  'packages/fushi_lints/test/resolve_base_test.dart': <String, String>{
    '...args,': '转发本体；调用点 git(dir, <String>[…])',
  },
  'packages/fushi_lints/tool/gate.dart': <String, String>{
    "Process.runSync('git', args, workingDirectory: repoRoot.path).exitCode == 0;":
        '转发本体；调用点 _git(repoRoot, <String>[…])',
  },
  'tool/bug.dart': <String, String>{
    "Process.start( 'git', args,": '转发本体；调用点 runGit(<String>[…])',
  },
  'tool/gen_debug_pulse.py': <String, String>{
    '["git", "-C", self.repo_dir, *args],': '转发本体；调用点 self._git([…])',
  },
  'tool/gen_debug_pulse_test.py': <String, String>{
    '["git", "-C", repo, *args], check=True, env=env,':
        '转发本体；调用点 _git(repo, "…", …)',
  },
  'tool/gen_dev_activity_svg.py': <String, String>{
    '["git"] + args,': '转发本体；调用点 _run_git([…], repo_root)',
  },
  'tool/gen_dev_activity_svg_test.py': <String, String>{
    '["git"] + list(args),': '转发本体；调用点 _git(repo, "…", …)',
  },
  'tool/native_crates.py': <String, String>{
    'proc = subprocess.run(["git", "-C", str(root), *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE)':
        '转发本体；调用点 _git(root, "…", …)',
  },
  'tool/native_crates_test.py': <String, String>{
    '& git @Arguments 2>&1 | Out-Null':
        '转发本体；调用点 Invoke-Git @(…)（PowerShell 数组参数）',
    'return run(["git", *args], self.tmp).stdout.decode()':
        '转发本体；调用点 self.git("…", …)',
  },
  'tool/server_release_plan_test.py': <String, String>{
    '["git", "-C", root, *args], capture_output=True, text=True':
        '转发本体；调用点 git("…", …)',
  },
  'tool/symindex/build.py': <String, String>{
    "return subprocess.run(['git', '-C', str(repo), *args], capture_output=True, text=True, encoding='utf-8', check=True).stdout.strip()":
        "转发本体；调用点 git(repo, '…', …)",
  },
  'tool/symindex/symdb.py': <String, String>{
    "return subprocess.run(['git', '-C', str(repo), *args], capture_output=True, text=True, encoding='utf-8', errors='replace')":
        "转发本体；调用点 git(repo, '…', …)",
    'r = git(repo, *args)': "转发本体；调用点 git_paths(repo, '…', …)",
  },
  'tool/symindex/symdb_test.py': <String, String>{
    "return subprocess.run(['git', '-C', str(repo), *args], capture_output=True, text=True, check=True).stdout.strip()":
        "转发本体；调用点 git(repo, '…', …)",
  },
};

/// 写进去不会让 git 执行任何东西的配置键（git 的节名与键名不分大小写）。不在
/// 这里的键一律当成 git 会执行的命令——宁可误判成要进场景，也不默默放行。只放
/// 取值是名字 / 开关 / 数字的键，值会被当命令或路径执行的键一个都不许进。
final RegExp _inertKey = RegExp(
  r'^(?:user\.(?:name|email)|commit\.gpgsign|safe\.directory'
  r'|core\.(?:autocrlf|symlinks|trustctime|longpaths|quotepath)'
  r'|http\.(?:lowspeedlimit|lowspeedtime)|receive\.autogc'
  r'|protocol\.file\.allow|uploadpack\.allowreachablesha1inwant'
  r'|merge\.\S+\.name)$',
  caseSensitive: false,
);

/// 引入别的配置文件的键：被引入的文件里能定义驱动 / 别名，扫描看不到。
final RegExp _includeKey = RegExp(
  r'^include(?:if\..+)?\.path$',
  caseSensitive: false,
);

/// 长得像 git 配置键（`节.键`、`节.子节.键`）。
final RegExp _gitKeyShape = RegExp(r'^[A-Za-z][\w-]*\.\S+$');

/// 一处 git 配置写入（持久 `git config`、单次 `git -c` 或环境注入）。
class GitConfigWrite {
  const GitConfigWrite(this.key, this.value, this.line, {this.rawValue});

  /// 原样的键名。
  final String key;

  /// 写入的值；不是字面量（来自变量 / 展开）时为 null。
  final String? value;

  /// 出处行文本。
  final String line;

  /// 值在源码里的原文（去掉外层引号，展开不求值）；没有值时为 null。逐文件核过
  /// 的例外按它的形状判（[_reviewedNonCommandWrites]），不按整键放行。
  final String? rawValue;
}

/// [scanGitConfigRegistrations] 的结果：认出来的写入，外加认不出来的写法。
class GitConfigScan {
  final List<GitConfigWrite> writes = <GitConfigWrite>[];
  final List<String> problems = <String>[];
}

/// [judgeGitConfigWrites] 的结果。
class GitConfigVerdict {
  /// 白名单外（当作 git 会执行）的键 → 值。
  final Map<String, String> commands = <String, String>{};

  /// 键 → 首次出现的文件（只在扫全仓时填）。
  final Map<String, String> sources = <String, String>{};

  /// 认不出来 / 不许的写法（每条带行文本）。
  final List<String> problems = <String>[];

  /// 实际扫过的文件（只在扫全仓时填）。
  final List<String> scannedFiles = <String>[];
}

/// 按键判写入：引入配置文件的键判红；无害白名单（含 [reviewed] 里逐文件核过的
/// 键）放行；其余都当成 git 会执行的命令，值必须是字面量。
GitConfigVerdict judgeGitConfigWrites(
  GitConfigScan scan, {
  Map<String, RegExp> reviewed = const <String, RegExp>{},
}) {
  final GitConfigVerdict v = GitConfigVerdict()..problems.addAll(scan.problems);
  for (final GitConfigWrite w in scan.writes) {
    if (_includeKey.hasMatch(w.key)) {
      v.problems.add('${w.key} 引入别的配置文件，里面能定义驱动 / 别名而扫描看不到：${w.line}');
    } else if (_inertKey.hasMatch(w.key) ||
        (reviewed[w.key.toLowerCase()]?.hasMatch(w.rawValue ?? '') ?? false)) {
      continue;
    } else if (w.value == null) {
      v.problems.add(
        '${w.key} 不在无害白名单里（当作 git 会执行的命令），值却不是字面量，'
        '看不出 git 会跑什么：${w.line}',
      );
    } else {
      v.commands[w.key] = w.value!;
    }
  }
  return v;
}

/// shell / PowerShell 的一个词：去掉引号后的文本，以及它是不是字面量
/// （不含 `$` 展开、命令替换、PowerShell 反引号转义与 `@` 展开）。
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
    bool literal = line[i] != '@';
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

/// 拼好续行（sh 的 `\`、PowerShell 的反引号）后的逻辑行；`//` 开头的行
/// （Dart / JS 注释）不算。
List<String> _logicalLines(String source) {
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
  return lines.where((String l) => !l.trimLeft().startsWith('//')).toList();
}

/// 带一个参数的 git 全局选项（不写成 `--opt=值` 时下一个词是它的参数）。
const Set<String> _gitGlobalOptionsWithArg = <String>{
  '-C',
  '-c',
  '--git-dir',
  '--work-tree',
  '--namespace',
  '--super-prefix',
  '--config-env',
  '--list-cmds',
  '--attr-source',
};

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

final RegExp _gitWord = RegExp(r'(?:^|[/\\])git(?:\.exe)?$');

/// `git -c 键=值` 的一个参数 → 写入。键名不是字面量时记成问题。
void _addInline(
  String text, {
  required bool literal,
  required String line,
  required GitConfigScan scan,
}) {
  final int eq = text.indexOf('=');
  final String key = eq < 0 ? text : text.substring(0, eq);
  if (!_gitKeyShape.hasMatch(key) || RegExp(r'[$`{}()@]').hasMatch(key)) {
    scan.problems.add('认不出 git -c 的键名：$line');
    return;
  }
  final String raw = eq < 0 ? 'true' : text.substring(eq + 1);
  scan.writes.add(
    GitConfigWrite(key, literal ? raw : null, line, rawValue: raw),
  );
}

/// 一行 shell / PowerShell / workflow 命令里的每个 `git …` 调用：全局 `-c`
/// 与 `git config` 写入。
void _scanShellLine(String line, GitConfigScan scan) {
  if (!line.contains('git')) return;
  final List<_Word> words = _words(line);
  for (int gitAt = 0; gitAt < words.length; gitAt++) {
    if (!_gitWord.hasMatch(words[gitAt].text)) continue;
    int j = gitAt + 1;
    while (j < words.length && words[j].text.startsWith('-')) {
      final String opt = words[j].text;
      final int eq = opt.indexOf('=');
      final String name = eq < 0 ? opt : opt.substring(0, eq);
      if (name == '--config-env') {
        scan.problems.add('git --config-env 的值来自环境变量，看不出 git 会跑什么：$line');
      }
      if (opt == '-c') {
        if (j + 1 >= words.length) {
          scan.problems.add('认不出 git -c 的键名：$line');
        } else {
          _addInline(
            words[j + 1].text,
            literal: words[j + 1].literal,
            line: line,
            scan: scan,
          );
        }
      }
      j += eq < 0 && _gitGlobalOptionsWithArg.contains(opt) ? 2 : 1;
    }
    if (j < words.length && words[j].text.startsWith('@')) {
      // PowerShell：`git @( … )` 是字面量数组，由 [_scanArgLists] 按参数表读；
      // `git @args` 是变量展开（splat），看不出内容。
      if (!words[j].text.startsWith('@(')) {
        scan.problems.add('git 的参数来自 PowerShell 的 @ 展开，看不出 git 会跑什么：$line');
      }
      continue;
    }
    if (j < words.length && words[j].text.startsWith(r'$')) {
      // 子命令位置是变量 / 展开（`git $args`、`git "$@"`、`git $(…)`）：同样看不出
      // git 会跑什么（可能就是 `config …`）。
      scan.problems.add('git 的子命令来自变量 / 展开，看不出 git 会跑什么：$line');
      continue;
    }
    if (j >= words.length || words[j].text != 'config') continue;
    j++;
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
    if (!write) continue;
    if (j >= words.length || !words[j].literal) {
      scan.problems.add('认不出 git config 的键名：$line');
      continue;
    }
    final bool hasValue = j + 1 < words.length;
    scan.writes.add(
      GitConfigWrite(
        words[j].text,
        hasValue && words[j + 1].literal ? words[j + 1].text : null,
        line,
        rawValue: hasValue ? words[j + 1].text : null,
      ),
    );
  }
}

/// Dart / JS 参数表里的一个元素。
class _Element {
  const _Element(this.text, {required this.literal, this.start = -1});
  final String text;
  final bool literal;

  /// 在源码里的起始偏移（只有参数表元素有）。
  final int start;
}

/// 从 [start] 起读参数表的后续元素（逗号分隔，到 `]` / `)` 为止），最多 [max] 个。
/// [newlineSeparates]：PowerShell 的 `@( … )` 数组里换行也分隔元素。
List<_Element> _elementsFrom(
  String src,
  int start,
  int max, {
  bool newlineSeparates = false,
}) {
  final List<_Element> out = <_Element>[];
  int i = start;
  while (out.length < max && i < src.length) {
    while (i < src.length && ' \t\n,'.contains(src[i])) {
      i++;
    }
    if (i < src.length - 1 && src.startsWith('//', i)) {
      final int nl = src.indexOf('\n', i);
      i = nl < 0 ? src.length : nl;
      continue;
    }
    if (i >= src.length || src[i] == ']' || src[i] == ')') break;
    final int elStart = i;
    final bool raw =
        src[i] == 'r' && i + 1 < src.length && "'\"".contains(src[i + 1]);
    final int q = raw ? i + 1 : i;
    if ("'\"".contains(src[q])) {
      final String quote = src[q];
      int k = q + 1;
      while (k < src.length && src[k] != quote && src[k] != '\n') {
        if (!raw && src[k] == r'\') k++;
        k++;
      }
      final String text = src.substring(q + 1, k < src.length ? k : src.length);
      i = k + 1;
      // 紧跟的不是分隔符（例如字符串相加、方法调用）就不是单纯的字面量。
      int after = i;
      bool newline = false;
      while (after < src.length && ' \t\r\n'.contains(src[after])) {
        if (src[after] == '\n') newline = true;
        after++;
      }
      final bool plain =
          after >= src.length ||
          ',])'.contains(src[after]) ||
          (newlineSeparates && newline);
      out.add(
        _Element(
          text,
          literal: plain && (raw || !text.contains(r'$')),
          start: elStart,
        ),
      );
      i = after;
    } else {
      int depth = 0;
      final int s = i;
      while (i < src.length) {
        final String c = src[i];
        if ('([{'.contains(c)) depth++;
        if (')]}'.contains(c)) {
          if (depth == 0) break;
          depth--;
        }
        if (c == ',' && depth == 0) break;
        if (c == '\n' && depth == 0 && newlineSeparates) break;
        i++;
      }
      out.add(
        _Element(src.substring(s, i).trim(), literal: false, start: elStart),
      );
    }
  }
  return out;
}

/// 参数表直接交给 git 的调用写法：名字里带 git 的调用（`git(…[`、
/// `_git(repo, <String>[`、`runGit(const [`、`_gitRun([`）、第一个参数是 git
/// 或名字带 git 的变量（`Process.run('git', <String>[`、`runProcess(gitExe, [`）、
/// Rust 的 `Command::new("git")….args([` / `.args(&[`。
final RegExp _gitCallBeforeList = RegExp(
  r'''(?:^|[^\w])\w*[gG]it\w*\s*\(\s*(?:[^()\[\];,]*,\s*)?(?:const\s*)?(?:<String>\s*)?$'''
  r'''|['"]git(?:\.exe)?['"]\s*,\s*(?:const\s*)?(?:<String>\s*)?$'''
  r'''|\(\s*\w*[gG]it\w*\s*,\s*(?:const\s*)?(?:<String>\s*)?$'''
  r'''|Command::new\(\s*"git(?:\.exe)?"\s*\)[^;]*\.args\(\s*&?\s*(?:vec!\s*)?$''',
);

/// PowerShell 把 `@( … )` 数组交给 git 的写法：`git @(`、`& git @(`、
/// `Invoke-Checked git @(`、`& $gitExe @(`、名字带 Git 的包装函数
/// `Invoke-Git @(`（`@(` 之前紧挨着的命令词）。
final RegExp _psGitBeforeArray = RegExp(
  r'''(?:^|[\s&;|({])(?:[^\s'"]*[/\\])?'''
  r'''(?:git(?:\.exe)?|\$\w*[gG]it\w*|[\w-]*[gG]it[\w-]*)['"]?\s+$''',
);

/// [at] 处的元素是不是 git 命令行里子命令或全局选项的位置：所在参数表交给
/// git（表前紧挨着 git 调用，或表的第一个元素就是 `'git'`），且它前面只有 git
/// 的全局选项（`git ls-files -c` 的 `-c` 是子命令选项，不算）。
bool _atGitTopLevel(String src, int at) {
  final int open = _gitListOpen(src, at);
  if (open < 0) return false;
  final List<_Element> before = _elementsFrom(
    src,
    open + 1,
    64,
    newlineSeparates: _isPsArray(src, open),
  ).where((_Element e) => e.start < at).toList();
  int j = 0;
  if (before.isNotEmpty &&
      RegExp(r'^git(?:\.exe)?$').hasMatch(before.first.text)) {
    j = 1;
  }
  while (j < before.length) {
    final _Element e = before[j];
    if (e.literal && !e.text.startsWith('-')) return false;
    j += e.literal && _gitGlobalOptionsWithArg.contains(e.text) ? 2 : 1;
  }
  return j == before.length;
}

/// [open] 处的 `(` 是不是 PowerShell 的 `@( … )` 数组（元素可以换行分隔）。
bool _isPsArray(String src, int open) =>
    src[open] == '(' && open > 0 && src[open - 1] == '@';

/// [s] 处的元素是不是字符串字面量（含 Dart 的 `r'…'`）。
bool _quotedAt(String src, int s) =>
    "'\"".contains(src[s]) ||
    (src[s] == 'r' && s + 1 < src.length && "'\"".contains(src[s + 1]));

/// 名字带 git 的调用名紧挨在 `(` 前（`self.git(`、`_git(`、`runGit(`）。
final RegExp _gitCallName = RegExp(r'(?:^|[^\w])\w*[gG]it\w*\s*$');

/// 函数定义（`def git(self, *args)`、`fn git(`、`function git(`）的形参表不是调用。
final RegExp _definitionName = RegExp(r'\b(?:def|fn|function)\s+\w+\s*$');

/// [open] 处的 `(` 是不是名字带 git 的变参调用的实参表、[at] 落在 git 收到的
/// 参数里：Python `self.git("config", …)`、`_git(repo, "config", …)` 这类包装
/// 把实参原样转给 git（本仓 tool/native_crates_test.py、
/// tool/gen_dev_activity_svg_test.py 在用）。[at] 之前最多一个非字符串的首参
/// （仓库 / 目录），再多就认不出哪个是 git 的参数。
bool _gitVariadicCall(String src, int open, int at) {
  final String before = src.substring(open < 200 ? 0 : open - 200, open);
  if (!_gitCallName.hasMatch(before) || _definitionName.hasMatch(before)) {
    return false;
  }
  final List<_Element> lead = _elementsFrom(
    src,
    open + 1,
    64,
  ).where((_Element e) => e.start < at).toList();
  return lead.length <= 1 &&
      lead.every((_Element e) => !_quotedAt(src, e.start));
}

/// [at] 所在参数表的开括号偏移（Dart / JS / Python / Rust 的 `[`、PowerShell
/// `@(` 的 `(`、名字带 git 的变参调用的 `(`）；表不是交给 git 的就返回 -1。
int _gitListOpen(String src, int at) {
  int depth = 0;
  int open = -1;
  for (int i = at - 1; i >= 0 && at - i < 2000; i--) {
    final String c = src[i];
    if (c == ']' || c == ')') depth++;
    if (c == '(' && depth == 0 && i > 0 && src[i - 1] == '@') {
      final String before = src.substring(i < 201 ? 0 : i - 201, i - 1);
      return _psGitBeforeArray.hasMatch(before) ? i : -1;
    }
    if (c == '(' && depth == 0) {
      return _gitVariadicCall(src, i, at) ? i : -1;
    }
    if (c == '(' || c == '{' || c == ';') {
      if (depth == 0) break;
      depth--;
    }
    if (c == '[') {
      if (depth == 0) {
        open = i;
        break;
      }
      depth--;
    }
  }
  if (open < 0) return -1;
  final String before = src.substring(open < 200 ? 0 : open - 200, open);
  if (_gitCallBeforeList.hasMatch(before) ||
      RegExp(
        r'''^\s*['"]git(?:\.exe)?['"]\s*,''',
      ).hasMatch(src.substring(open + 1, at))) {
    return open;
  }
  return -1;
}

String _lineAt(String src, int at) {
  final int s = src.lastIndexOf('\n', at) + 1;
  final int e = src.indexOf('\n', at);
  return src.substring(s, e < 0 ? src.length : e).trim();
}

/// Dart / JS / Python / Rust 参数表里交给 git 的 `'config', 键, 值`、
/// `'-c', '键=值'` 与 `'--config-env', …`（见 [_atGitTopLevel]）。同名参数交给
/// 别的程序（ffmpeg 的 `-c copy`、fushi_server 的 `-c <配置文件>`）或落在子命令
/// 之后（`git ls-files -c`）都不算。
void _scanArgLists(String src, GitConfigScan scan) {
  // PowerShell 的 `@( … )` 数组元素也可以换行分隔（不写逗号）。
  for (final RegExpMatch m in RegExp(
    r'''(['"])(config|-c|--config-env)\1(?=[ \t]*(?:,|\r?\n))''',
  ).allMatches(src)) {
    final String line = _lineAt(src, m.start);
    if (line.startsWith('//') || !_atGitTopLevel(src, m.start)) continue;
    final List<_Element> els = _elementsFrom(
      src,
      m.end,
      8,
      newlineSeparates: _isPsArray(src, _gitListOpen(src, m.start)),
    );
    switch (m.group(2)) {
      case '--config-env':
        scan.problems.add('git --config-env 的值来自环境变量，看不出 git 会跑什么：$line');
      case '-c':
        if (els.isEmpty) {
          scan.problems.add('认不出 git -c 的键名：$line');
        } else {
          _addInline(
            els.first.text,
            literal: els.first.literal,
            line: line,
            scan: scan,
          );
        }
      case 'config':
        _scanConfigElements(els, line: line, scan: scan);
    }
  }
}

/// git 的整份参数表来自变量：`Process.runSync('git', args)`、
/// `spawnSync('git', args)`、`runProcess(gitExe, args)`、Python 的
/// `["git"] + args` / `["git", "-C", d] + args`。`ProcessException('git', args, …)`
/// 只是报错对象，不起进程。
final RegExp _gitArgsFromVariable = RegExp(
  r'''(?<!ProcessException)\(\s*(?:['"]git(?:\.exe)?['"]|\w*[gG]it(?:Exe|Executable|Bin)\b)\s*,\s*(?:\.\.\.|\*)?(?=[A-Za-z_][\w.]*\s*[,)])'''
  r'''|\[\s*['"]git(?:\.exe)?['"][^\[\]\n]*\]\s*\+\s*(?=\S)''',
);

/// 参数表里在 git 子命令位置之前的展开：`["git", *args]`、`['git', ...rest]`、
/// `self.git(*args)`、`_git(repo, *args)`（Dart 的 `...` / `...?`、Python 的 `*`）。
final RegExp _spreadElement = RegExp(
  r'(?<=[(\[,]\s*)(?:\*|\.\.\.\??)(?=[A-Za-z_])',
);

/// 把 [from] 所在行起到 [to] 所在行止的源码压成一行（报错定位与逐文件核过的
/// 例外都按它认）。
String _spanLine(String src, int from, int to) {
  final int s = src.lastIndexOf('\n', from) + 1;
  final int e = src.indexOf('\n', to);
  return src
      .substring(s, e < 0 ? src.length : e)
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Dart / JS / Python 里 git 收到的参数来自变量 / 展开：与 shell 的 `git $args`、
/// PowerShell 的 `git @args` 同一类，看不出 git 会跑什么（可能就是 `config …`），
/// 一律判红。转发参数的包装本体逐条核过后登记进 [_reviewedOpaqueGitCalls]，它的
/// 调用点（名字带 git 的调用）照常按参数表扫。
void _scanOpaqueArgSources(String src, GitConfigScan scan) {
  for (final RegExpMatch m in _gitArgsFromVariable.allMatches(src)) {
    final String line = _spanLine(src, m.start, m.end);
    if (line.startsWith('//') || line.startsWith('#')) continue;
    scan.problems.add('git 的参数来自变量 / 展开，看不出 git 会跑什么：$line');
  }
  for (final RegExpMatch m in _spreadElement.allMatches(src)) {
    final String line = _lineAt(src, m.start);
    if (line.startsWith('//') || line.startsWith('#')) continue;
    if (!_atGitTopLevel(src, m.start)) continue;
    scan.problems.add('git 的参数来自变量 / 展开，看不出 git 会跑什么：$line');
  }
}

/// 参数表里 `'config'` 之后的元素：`[选项…] [set] 键 值`。
void _scanConfigElements(
  List<_Element> els, {
  required String line,
  required GitConfigScan scan,
}) {
  int j = 0;
  bool write = true;
  while (j < els.length && els[j].literal && els[j].text.startsWith('-')) {
    if (_configNonWrite.hasMatch(els[j].text)) write = false;
    j += _configOptionsWithArg.contains(els[j].text) ? 2 : 1;
  }
  if (j < els.length && els[j].literal && els[j].text == 'set') {
    j++;
  } else if (j < els.length &&
      els[j].literal &&
      _configNonWrite.hasMatch(els[j].text)) {
    write = false;
  }
  if (!write) return;
  if (j >= els.length ||
      !els[j].literal ||
      !_gitKeyShape.hasMatch(els[j].text)) {
    scan.problems.add('认不出 git config 的键名：$line');
    return;
  }
  final _Element key = els[j];
  final bool hasValue = j + 1 < els.length;
  scan.writes.add(
    GitConfigWrite(
      key.text,
      hasValue && els[j + 1].literal ? els[j + 1].text : null,
      line,
      rawValue: hasValue ? els[j + 1].text : null,
    ),
  );
}

/// 读赋值右边的一个值：带引号就到配对引号，否则到空白 / 分隔符。
_Element _assignedValue(String src, int at) {
  if (at >= src.length) return const _Element('', literal: false);
  final String c = src[at];
  if (c == "'" || c == '"') {
    final int end = src.indexOf(c, at + 1);
    final String text = src.substring(at + 1, end < 0 ? src.length : end);
    return _Element(
      text,
      literal: end >= 0 && (c == "'" || !RegExp(r'[$`]').hasMatch(text)),
    );
  }
  final Match? m = RegExp(r'''[^\s,;)}'"]*''').matchAsPrefix(src, at);
  final String text = m?.group(0) ?? '';
  return _Element(
    text,
    literal: text.isNotEmpty && !RegExp(r'[$`(]').hasMatch(text),
  );
}

/// 环境注入：`GIT_CONFIG_KEY_<n>` / `GIT_CONFIG_VALUE_<n>` 写入，以及
/// `GIT_CONFIG_GLOBAL` / `GIT_CONFIG_SYSTEM` / `GIT_CONFIG_PARAMETERS` 这类
/// 换配置文件、塞整串配置的赋值（一律判红）。
void _scanEnvInjection(String src, GitConfigScan scan) {
  final RegExp assign = RegExp(
    r'''GIT_CONFIG_(KEY|VALUE|GLOBAL|SYSTEM|PARAMETERS)(?:_(\d+))?['"]?\s*[:=]\s*''',
  );
  final List<(String, int, _Element, String)> keys =
      <(String, int, _Element, String)>[];
  final Map<String, List<(int, _Element)>> values =
      <String, List<(int, _Element)>>{};
  for (final RegExpMatch m in assign.allMatches(src)) {
    final String line = _lineAt(src, m.start);
    if (line.startsWith('//') || line.startsWith('#')) continue;
    final _Element v = _assignedValue(src, m.end);
    switch (m.group(1)) {
      case 'KEY':
        keys.add((m.group(2) ?? '', m.start, v, line));
      case 'VALUE':
        values.putIfAbsent(m.group(2) ?? '', () => <(int, _Element)>[]).add((
          m.start,
          v,
        ));
      default:
        scan.problems.add(
          'GIT_CONFIG_${m.group(1)} 换掉 / 塞进整份 git 配置，扫描看不到里面定义了什么：$line',
        );
    }
  }
  for (final (String n, int at, _Element key, String line) in keys) {
    if (!key.literal || !_gitKeyShape.hasMatch(key.text)) {
      scan.problems.add('认不出 GIT_CONFIG_KEY_$n 的键名：$line');
      continue;
    }
    final List<(int, _Element)> vs = values[n] ?? <(int, _Element)>[];
    final (int, _Element)? v = vs
        .where(((int, _Element) e) => e.$1 > at)
        .firstOrNull;
    scan.writes.add(
      GitConfigWrite(
        key.text,
        v != null && v.$2.literal ? v.$2.text : null,
        line,
        rawValue: v?.$2.text,
      ),
    );
  }
}

/// 从源码里找出所有 git 配置写入：shell / PowerShell / workflow 的
/// `git [全局选项] config …` 与 `git -c 键=值`（续行用 `\` 或反引号）、Dart / JS
/// 参数表里的 `'config', 键, 值` 与 `'-c', '键=值'`、`GIT_CONFIG_KEY_<n>` 环境
/// 注入。键名不是字面量、或换掉整份配置的写法记进 [GitConfigScan.problems]——
/// 宁可红，不默默漏过。键算不算「会执行」由 [judgeGitConfigWrites] 判。
GitConfigScan scanGitConfigRegistrations(String source) {
  final GitConfigScan scan = GitConfigScan();
  // 通篇不提 git 的文件起不了 git，也写不了 GIT_CONFIG_*。
  if (!RegExp('git', caseSensitive: false).hasMatch(source)) return scan;
  for (final String line in _logicalLines(source)) {
    _scanShellLine(line, scan);
  }
  _scanArgLists(source, scan);
  _scanOpaqueArgSources(source, scan);
  _scanEnvInjection(source, scan);
  return scan;
}

/// 取 git 目录的写法：`git rev-parse` 的 `--git-dir` / `--git-common-dir` /
/// `--absolute-git-dir` / `--git-path`，或字面量的 `.git` 路径段。
final RegExp _gitDirAccess = RegExp(
  r'''--(?:git-dir|git-common-dir|absolute-git-dir|git-path)\b'''
  r'''|(?:^|[\s'"/\\(=$])\.git(?=[/\\'"\s)]|$)''',
  multiLine: true,
);

/// 钩子目录 / git 配置文件的路径段：`/hooks`、`\hooks`、`'hooks'`、`"hooks/`，
/// `/config`、`'config'` 只在路径拼接里算（[_gitDirFileLine]）。
final RegExp _hooksSegment = RegExp(
  r'''[/\\]hooks(?=[/\\'"\s)]|$)|['"]hooks(?=['"/\\])''',
  multiLine: true,
);

/// 一行里把 git 目录和 `hooks` / `config` 拼成路径：`$dir/config`、
/// `Join-Path $dir 'config'`、`p.join(gitDir, 'config')`、`.git/config`。
final RegExp _gitDirFileLine = RegExp(
  r'''\.git[/\\]+(?:hooks|config)\b'''
  r'''|(?:^|[\s(])--git-path\s+['"]?(?:hooks|config)\b'''
  r'''|['"]--git-path['"]\s*,\s*['"](?:hooks|config)\b'''
  r'''|[\w$]*[gG]it\w*[)}]*[/\\](?:hooks|config)\b'''
  r'''|(?:git-dir|git-common-dir|absolute-git-dir)['"]?\)['"]?[/\\](?:hooks|config)\b'''
  r'''|(?<![\w'"])\w*[gG]it\w*\s*,\s*['"](?:hooks|config)['"/\\]'''
  r'''|\$\w*[gG]it\w*\s+['"](?:hooks|config)['"/\\]''',
);

/// 逐文件核过、确实不装钩子 / 不改 git 配置文件的行（文件 → 去掉首尾空白的
/// 行原文 → 理由）。`--git-dir` / `--git-common-dir` 取目录再拼 `hooks` /
/// `config` 是本仓真实在用的写法，判据按机制，个别核过的放这里。
const Map<String, Map<String, String>> _reviewedGitDirLines =
    <String, Map<String, String>>{};

/// 直接碰 git 钩子目录或 git 配置文件的地方（绕过 `git config` 与 install.sh）：
///  - 同一文件里既取了 git 目录（[_gitDirAccess]），又出现 `hooks` 路径段
///    （[_hooksSegment]）——取目录再拼钩子路径，不管中间经过几个变量；
///  - 一行里把 git 目录与 `hooks` / `config` 拼成路径（[_gitDirFileLine]）。
/// 注释行不算。返回命中的行（去掉首尾空白）。
List<String> findGitDirWrites(String source) {
  final List<String> hits = <String>[];
  final List<String> code = _logicalLines(source)
      .map((String l) => l.trim())
      .where((String l) => l.isNotEmpty && !l.startsWith('#'))
      .toList();
  final bool takesGitDir = code.any(_gitDirAccess.hasMatch);
  for (final String line in code) {
    if ((takesGitDir && _hooksSegment.hasMatch(line)) ||
        _gitDirFileLine.hasMatch(line)) {
      hits.add(line);
    }
  }
  return hits;
}
