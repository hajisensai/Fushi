// tests-for-changes: **

import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show shExecutable;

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
///     而不是默认放行；逐文件核过的例外按「键 + 值的形状」登记。git 收到的参数来自
///     变量 / 展开（`git "$@"`、`Process.run('git', args)`、`[...args]`）的转发
///     不登记，按机制判（[_judgeOpaque]）：转发的必须是所在函数自己的形参、函数名字
///     带 git（调用点因此按参数表扫到），转发包装的调用点再按同一条规则往外追——
///     调用点先按包装的形参表（必传 / 可选位置参数、变参、命名 / 仅关键字参数、
///     `**kw`）把实参按位置和关键字绑到被转发的形参上（[_bindForward]），绑不上、
///     被转发的形参用了默认值，一律红（fail-closed）。反过来，整条 git 命令行（以
///     git 程序打头的表，或 git 程序字面量是变参表的开头 / 名字带 git 的调用的
///     实参）能直接收下它的只有两类：起进程入口，与一张封闭登记表
///     （[_gitCommandLineWrappers]，键是「Dart 文件路径 + 顶层函数名」，只减不增）里
///     的包装。登记只收 Dart 顶层函数：它的名字绑定在语言层面封闭（不能改绑，同名
///     只可能被本文件的局部 / 成员定义遮住），别的语言的登记一律红；守卫再按文本
///     查同名的每个定义都顶格、都把收到的表原样交给起进程入口、不另用它、名字只
///     出现在定义与直接调用上（[_registeredWrapperDefects]），有一项不过就红；调用点
///     不带接收者、表落进被转发的实参。别的调用接到它一律红，不论名字带不带 git、在哪一层，不推
///     调用点调到的是哪个定义（[_settleCommandLineReleases]）。git 子命令位置上的变量
///     （`['git', sub, …]`）同样是转发，调用点必须传子命令字面量；
///     git 程序名的形状只定义一份（[_gitProgramName]：可带目录、不分大小写）。
///     `ProcessStartInfo` 起 git 只认 FileName 之后唯一一处 `.Arguments = "…"`
///     字面量（注释遮罩后找）；Rust 的 `Command::new(<git>)` 必须在同一条语句里
///     写完参数并跑起来（赋给变量、返回、交给别的调用都红），参数只认一处
///     `.args([字面量…])`（`.args(变量)` 按转发判）或全是字面量的 `.arg(…)` 链。包装名的每一次出现同样 fail-closed：注释 / 字符串（含多行
///     串，插值里的代码照样扫）/ import / 实参标签 / 定义之外，只认直接调用
///     （`name(…)`、`name<T>(…)`、`name.call(…)`、shell 命令词），当成值传走
///     （tear-off）、`.apply` / `.bind`、`import … as` 改名、认不出的后缀一律红。
///     公共包装按 import 跨文件追：Dart、Python、JS / TS、Rust。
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

  /// [scanRegisteredGitCommands] 的结果。整仓扫描是十几秒的同步计算，结果只随
  /// 受跟踪文件变：本文件的几个测试共用同一份，不各扫一遍；在后台 isolate 里算
  /// （[_RegistrationScan]）——faster-testing 把一个分片的 suite 跑在同一进程、
  /// 共用一条 UI 线程，在测试 isolate 上同步扫这十几秒，同批的别的 suite 全都
  /// 停着等。
  Future<GitConfigVerdict>? scanned;
  Future<GitConfigVerdict> registeredGitCommands() =>
      scanned ??= runIsolateWithRoots(_RegistrationScan(repoRoot.path).call);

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
    'bugs_index_merge_driver.sh',
    'secret_guard.sh',
  };

  /// tool/git_hooks/ 下不是 git 入口的脚本：安装器与入口共用的库 / 起 Dart 的
  /// 公共跑法（入口经它们起 Dart，实跑场景随入口一起覆盖到）。
  /// sched_generation_guard.sh 与 dart_format_staged.sh 由入口 secret_guard.sh 调，
  /// 实跑 ⑥ 覆盖到。
  const Set<String> helpers = <String>{
    'sched_generation_guard.sh',
    'dart_format_staged.sh',
    'install.sh',
    'git_env.sh',
    'run_repo_dart.sh',
  };

  group('登记面解析器', () {
    test('带类型的形参只在顶层冒号处分隔名称和类型', () {
      expect(_signature('repo: str, data: crate::Options').positional, [
        'repo',
        'data',
      ]);
      expect(_signature('std::string arg, Map<String, int> flags').positional, [
        'arg',
        'flags',
      ]);
    });
    Map<String, String> commandsOf(
      String src, {
      Set<String> registered = const <String>{},
      String path = '',
    }) => judgeGitConfigWrites(
      scanGitConfigRegistrations(src, registered: registered, path: path),
    ).commands;
    List<String> problemsOf(
      String src, {
      Set<String> registered = const <String>{},
      String path = '',
    }) => judgeGitConfigWrites(
      scanGitConfigRegistrations(src, registered: registered, path: path),
    ).problems;

    /// 夹具当成哪个文件扫：按 Dart 写的当 `x.dart`（登记按 Dart 顶层函数核实），
    /// 别的语言给空路径（各种扫描都跑，登记一律红：登记表只收 Dart）。
    String fixturePath(String src) =>
        RegExp(
          r'\bdef |\bfunction |\bfn |spawnSync|subprocess|\$psi|^class \w+:',
          multiLine: true,
        ).hasMatch(src)
        ? ''
        : 'x.dart';

    /// [src] 里定义了的、名字带 git 的函数（夹具里「把它登记进
    /// [_gitCommandLineWrappers]」时用）。
    Set<String> definedGitNames(String src) {
      final List<bool> mask = _nonCodeMask(src);
      final Set<String> out = <String>{};
      for (final RegExpMatch m in RegExp(
        r'[A-Za-z_$][\w$-]*',
      ).allMatches(src)) {
        final String name = m.group(0)!;
        if (mask[m.start] || !_gitNamed.hasMatch(name)) continue;
        if (m.start > 0 && RegExp(r'[\w$.]').hasMatch(src[m.start - 1])) {
          continue;
        }
        final _WrapperCall? call = _wrapperCallAt(src, m.end);
        final String lead = src.substring(
          m.start < 40 ? 0 : m.start - 40,
          m.start,
        );
        if (RegExp(r'\b(?:def|fn|function)\s+$').hasMatch(lead) ||
            _bindsClosure(src, m.end) ||
            (call != null && _definitionAt(src, m.start, call.open))) {
          out.add(name);
        }
      }
      return out;
    }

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
        "Process.run(gitExe, <String>['config', 'merge.x.driver', "
            "'dart fushi/tool/x.dart %O %A %B']);",
        'Command::new("git").current_dir(&dir).args(["config", '
            '"merge.x.driver", "dart fushi/tool/x.dart %O %A %B"]).status()',
        'Command::new("git").args(&["-c", '
            '"merge.x.driver=dart fushi/tool/x.dart %O %A %B", "merge"]).status()',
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

    test('不透明转发按所在函数判：名字带 git、转发的是自己的形参才放行（不登记）', () {
      for (final String src in <String>[
        // Dart：块体 / 箭头 / 多行形参 / 测试闭包里的局部函数 / 绑定名字的闭包。
        'String _git(Directory dir, List<String> args) {\n'
            "  final ProcessResult r = Process.runSync('git', <String>[\n"
            "    '-c',\n    'core.autocrlf=false',\n    ...args,\n"
            '  ], workingDirectory: dir.path);\n  return r.stdout as String;\n}',
        'ProcessResult git(List<String> args) =>\n'
            "    Process.runSync('git', args, workingDirectory: d);",
        'Future<ProcessResult> git(\n  List<String> args, {\n'
            '  Map<String, String>? environment,\n}) => Process.run(\n'
            "  'git',\n  <String>['-C', repoRoot, ...args],\n"
            '  environment: environment,\n);',
        "test('x', () {\n  ProcessResult git(List<String> args) {\n"
            "    return Process.runSync('git', args);\n  }\n"
            "  git(<String>['status']);\n});",
        "final git = (List<String> a) => Process.runSync('git', a);",
        // 包装外面再包一层：转发位置上传的是外层（名字带 git）函数的形参。
        'Future<ProcessResult> git(List<String> args) => '
            "Process.run('git', args);\n"
            'Future<String> _git(Object repo, List<String> args) async =>\n'
            '    (await repo.git(args)).stdout as String;\n'
            "void main() { _git(r, <String>['status']); }",
        // Python：def / 方法 / 变参包装外面再包一层 / 整个列表转发。
        'def _git(repo, *args, when=""):\n'
            '    subprocess.run(["git", "-C", repo, *args], check=True)',
        'class T:\n    def git(self, *args: str) -> str:\n'
            '        return subprocess.run(["git", *args], cwd=self.tmp).stdout',
        'def git(repo, *args):\n'
            '    return subprocess.run(["git", "-C", str(repo), *args])\n\n\n'
            'def git_paths(repo, *args):\n    r = git(repo, *args)\n'
            '    return r\n\n\nprint(git_paths(".", "ls-files", "-z"))',
        'def _run_git(args: List[str], repo_root: str) -> str:\n'
            '    return subprocess.run(["git"] + args, cwd=repo_root).stdout\n\n\n'
            'print(_run_git(["log", "-1"], "."))',
        // PowerShell（形参在 param 块里）/ bash。
        'function Invoke-Git {\n    param([string[]]\$Arguments)\n'
            '    & git @Arguments 2>&1 | Out-Null\n}\n'
            "Invoke-Git @('-C', \$self, 'init', '-q')",
        'run_git() {\n  git -C "\$repo" "\$@"\n}\nrun_git status',
        // 字符串里长得像调用的包装名不是调用点。
        "ProcessResult git(List<String> args) => Process.runSync('git', args);\n"
            "final RegExp r = RegExp(r'\\.git(?![\\w-])|git-dir');",
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
      }
    });

    test('不透明转发判红：名字不带 git、转发的不是形参、匿名回调、包装被当成值传走', () {
      // 复审实测的绕过：文件里已有 git 包装，再加一个名字不带 git 的转发包装，
      // 两处转发的行原文同形——只有 zz 那一处红，git 包装本身照常放行。
      final List<String> bypass = problemsOf(
        'ProcessResult git(String d, List<String> args) =>\n'
        "    Process.runSync('git', <String>['-C', d, ...args]);\n"
        'ProcessResult zz(String d, List<String> args) =>\n'
        "    Process.runSync('git', <String>['-C', d, ...args]);\n"
        'void main() {\n'
        "  zz('.', <String>['config', 'merge.z.driver', 'dart z']);\n}",
      );
      expect(bypass, hasLength(1), reason: '$bypass');
      expect(bypass.single, contains('函数 zz'));
      for (final String src in <String>[
        // 名字不带 git 的包装套在 git 包装外面（转发整个列表，不是展开）。
        'ProcessResult _git(String d, List<String> args) =>\n'
            "    Process.runSync('git', <String>['-C', d, ...args]);\n"
            "void zz(List<String> a) => _git('.', a);",
        'def _run_git(args, repo_root):\n'
            '    return subprocess.run(["git"] + args, cwd=repo_root)\n\n\n'
            'def run(args):\n    return _run_git(args, ".")',
        // 名字带 git，转发的却是局部变量：调用点上看不到。
        "void gitSetup() {\n  final List<String> a = <String>['config', k, v];\n"
            "  Process.runSync('git', a);\n}",
        // 绑定成别的名字的闭包、匿名回调、函数返回的闭包。
        "final run = (List<String> a) => Process.runSync('git', a);",
        "test('x', () {\n  Process.runSync('git', args);\n});",
        'Runner gitIn(String root) =>\n'
            "    (List<String> a) => Process.run('git', a, workingDirectory: root);",
        // tear-off：包装被当成值传走、换了名字。
        "ProcessResult git(List<String> args) => Process.runSync('git', args);\n"
            'void main() {\n  final run = git;\n'
            "  run(<String>['config', 'k', 'v']);\n}",
        'def git(*args):\n    return subprocess.run(["git", *args])\n\n\n'
            'def main():\n    run = git\n    run("config", "k", "v")',
        // PowerShell / bash：名字不带 git 的转发函数；名字带 git 的包装在调用点
        // 又被转发。
        'function Invoke-Thing {\n    param([string[]]\$Arguments)\n'
            '    & git @Arguments\n}',
        'run() {\n  git "\$@"\n}',
        'run_git() {\n  git "\$@"\n}\nsetup() {\n  run_git "\$@"\n}',
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
    });

    test('参数表之后表达式没结束（+、.concat、..addAll）按展开判，不读到闭括号就放行', () {
      const String cfg = "'config', 'alias.x', '!dart x'";
      // 复审实测的漏网：放行只看实参以参数表起头，表后面接的 `+ a` / `.concat(a)`
      // 没人读。包装调用点与直接交给 git 的表走同一个读取器，都必须红。
      for (final String src in <String>[
        // Python 包装的 `+`。
        'def _run_git(args, repo_root):\n'
            '    return subprocess.run(["git"] + args, cwd=repo_root)\n\n\n'
            'def _zz_setup(repo_root):\n'
            '    a = ["config", "alias.x", "!dart x"]\n'
            '    _run_git(["-C", repo_root] + a, repo_root)',
        // Dart 包装的 `+`。
        'Future<ProcessResult> gitAt(List<String> args) =>\n'
            "    Process.run('git', args);\n"
            'void zz() {\n  final List<String> a = <String>[$cfg];\n'
            "  gitAt(<String>['-C', '.'] + a);\n}",
        // JS 包装的 `.concat(`。
        "function runGit(args) { return spawnSync('git', args); }\n"
            'function zz() {\n  const extra = [$cfg];\n'
            "  return runGit(['-C', '.'].concat(extra));\n}",
        // Dart 直接调用的 `+`。
        'void zz(String root) {\n  final List<String> extra = <String>[$cfg];\n'
            "  Process.runSync('git', <String>['-C', root] + extra);\n}",
        // 同类：级联 `..addAll`、换行后的 `+`、表达式整段不是参数表、
        // PowerShell `@(…)` 后面同一行的更多参数、名字带 git 的包装里接的不是
        // 自己的形参。
        'void zz(String root) {\n  final List<String> extra = <String>[$cfg];\n'
            "  Process.runSync('git', <String>['-C', root]..addAll(extra));\n}",
        'def zz(a):\n    subprocess.run(\n        ["git", "-C", "."]\n'
            '        + a\n    )',
        "void zz(List<String> a) { Process.runSync('git', a + <String>[]); }",
        "void zz() { Process.runSync('git', pick(<String>[$cfg])); }",
        r"Invoke-Checked git @('-C', $d) config alias.x '!dart x'",
        'def _git(repo, args):\n'
            '    extra = ["config", "alias.x", "!dart x"]\n'
            '    return subprocess.run(["git", "-C", repo] + extra)',
        // 复审实测的漏网：直接调用的实参以字符串字面量 / `<T>` 起头，整个实参却
        // 不是那个字符串、不是参数表——按整个表达式判，不按开头的记号放行。
        "void zz() { Process.runSync('git', 'config alias.x !x'.split(' ')); }",
        "void zz() {\n  Process.runSync('git',\n"
            "      <String>{'config', 'alias.x', '!x'}.toList());\n}",
        "void zz() { Process.runSync('git', 'config' + rest); }",
        "def zz(a):\n    subprocess.run('git', *'config')",
        "void zz() { Process.runSync('git', <Object>['config', 'alias.x', '!x']); }",
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
      // 以 'git' 打头的元组交给起 git 进程的调用，按 git 的参数表读：内容里没有
      // config 就放行（交给别的调用的见「必须直接写在起 git 进程的调用里」）。
      expect(problemsOf("subprocess.run(('git', 'status'))"), isEmpty);
      // 参数表字面量的前缀（`const`、`<String>`、Rust 的 `&` / `vec!`）由交给 git
      // 的表与实参判断共用一份：直接调用里这几种表照样按 git 参数读到 config。
      for (final String src in <String>[
        'fn zz() {\n    run("git", &["config", "alias.x", "!x"]);\n}',
        'fn zz() {\n    run("git", vec!["config", "alias.x", "!x"]);\n}',
        "void zz() {\n  Process.runSync('git', const <String>['config', 'alias.x', '!x']);\n}",
      ]) {
        expect(commandsOf(src), <String, String>{'alias.x': '!x'}, reason: src);
      }
      // 名字带 git 的包装把自己的形参接在表后面，等同于展开转发：放行，调用点
      // 照样按参数表读到 config。
      const String wrap =
          'def _git(repo, args):\n'
          '    return subprocess.run(["git", "-C", repo] + args)\n\n\n'
          'def gitDart(args):\n'
          "    return _git('.', ['-c', 'core.autocrlf=false'] + list(args))\n\n\n";
      expect(problemsOf(wrap), isEmpty);
      expect(
        commandsOf('${wrap}gitDart(["config", "alias.y", "!dart y"])'),
        <String, String>{'alias.y': '!dart y'},
      );
      for (final String src in <String>[
        // 表达式在闭括号处结束：Rust 的整段切片、换行后的新语句、尾注释、
        // PowerShell 的重定向与管道。
        'fn main() {\n    Command::new("git").args(&["status"][..]).status();\n}',
        'subprocess.run(\n    ["git", "status"]  # ok\n)\nprint(cmd)',
        "Process.runSync('git', <String>['status']); // ok",
        r"Invoke-Checked git @('-C', $d, 'status') 2>&1 | Out-Null",
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
      }
      expect(
        commandsOf(
          'fn main() {\n    Command::new("git")\n'
          '        .args(&["config", "alias.x", "!dart x"][..])\n'
          '        .status();\n}',
        ),
        <String, String>{'alias.x': '!dart x'},
      );
      // 往回找参数表的开括号时，字符串按同一个词法遮罩整段跳过：转义引号、另一种
      // 引号里的同种引号都不会让它配错位置、越过真正的 `[`。
      for (final String src in <String>[
        r"Process.runSync('git', <String>['-C', 'it\'s', '-c', 'alias.x=!dart x', 'st']);",
        "Process.runSync('git', <String>['-C', \"it's\", '-c', 'alias.x=!dart x', 'st']);",
      ]) {
        expect(commandsOf(src), <String, String>{
          'alias.x': '!dart x',
        }, reason: src);
        // 直接钉住往回找到的开括号：旧的逐字配引号在转义引号上配错，返回 -1。
        expect(
          _gitListOpen(src, _nonCodeMask(src), src.indexOf("'-c'")),
          src.indexOf('['),
          reason: src,
        );
      }
    });

    test('序列字面量按同一份开括号集合认：Python 元组、Rust vec!(…)、arrayOf("git", …) 与 [ 走同一个读取器', () {
      // 复审实测的漏网：subprocess 收任意序列，元组字面量交给 git 的整条命令原先
      // 一个都没读到（COMMANDS 为空、0 problems）。
      for (final (String src, Map<String, String> want) in <(String, Map<String, String>)>[
        (
          'def _zz_tuple(repo_root):\n'
              "    subprocess.run(('git', '-C', repo_root, 'config', "
              "'merge.t.driver', 'python tool/t.py %O %A %B'))",
          <String, String>{'merge.t.driver': 'python tool/t.py %O %A %B'},
        ),
        (
          'def zz(r):\n'
              '    subprocess.check_call(("git", "config", "alias.x", "!x"), cwd=r)',
          <String, String>{'alias.x': '!x'},
        ),
        (
          'def zz(r):\n'
              '    subprocess.run(args=("git", "config", "alias.x", "!x"))',
          <String, String>{'alias.x': '!x'},
        ),
        // 元组交给名字带 git 的包装：调用点照样按参数表读。
        (
          'def _run_git(args):\n'
              '    return subprocess.run(["git"] + list(args))\n\n\n'
              'def zz():\n'
              '    _run_git(("config", "alias.x", "!x"))',
          <String, String>{'alias.x': '!x'},
        ),
        // 元组交给直接起 git 的调用的参数表位置。
        (
          "void zz() { Process.runSync('git', ('config', 'alias.x', '!x')); }",
          <String, String>{'alias.x': '!x'},
        ),
        (
          'fn zz() {\n    run("git", vec!("config", "alias.x", "!x"));\n}',
          <String, String>{'alias.x': '!x'},
        ),
        // 序列构造调用：第一个实参是 'git'、后面接字符串字面量。
        (
          'tasks.register("zz") {\n'
              '    doLast { exec(arrayOf("git", "config", "alias.x", "!x")) }\n}',
          <String, String>{'alias.x': '!x'},
        ),
        // 变参的起进程调用整个是一条语句：值当场用掉，照样按参数表读。
        (
          'exec {\n    commandLine("git", "config", "alias.x", "!x")\n}',
          <String, String>{'alias.x': '!x'},
        ),
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
        expect(commandsOf(src), want, reason: src);
      }
      // 元组之后表达式没结束、元组里有展开：与 `[` 一样按展开判。
      for (final String src in <String>[
        'def zz(x):\n    subprocess.run(("git",) + tuple(x))',
        'def zz(x):\n    subprocess.run(("git", *x))',
        'def zz(x):\n    subprocess.run(("git", "-C", ".") + x)',
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
      // 对照：分组括号 / 普通调用不是 git 的参数表。（以 git 打头的 record 交给
      // 起进程以外的调用，同样按值留下来判红，见下一个测试。）
      for (final String src in <String>[
        "final int n = (a + b) * c; describe('git');",
        "Process.runSync('git', <String>['status']);",
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
        expect(commandsOf(src), isEmpty, reason: src);
      }
      // 往回找开括号时，元组的 `(` 与 `[` 同样是参数表的开括号。
      const String tuple = 'subprocess.run(("git", "-c", "alias.x=!x", "st"))';
      expect(
        _gitListOpen(tuple, _nonCodeMask(tuple), tuple.indexOf('"-c"')),
        tuple.indexOf('(("') + 1,
      );
    });

    test('以 git 打头的参数表必须直接写在起 git 进程的调用里：绑到变量 / 返回出去 / 交给别的调用一律判红', () {
      // 复审实测的漏网：表先绑到变量、之后再改写（+=、extend、append、push、
      // addAll），git 收到的是变量最后的值，扫描只看得到字面量那一刻。
      for (final String src in <String>[
        'def zz(r, extra):\n    cmd = ["git", "-C", r]\n    cmd += extra\n'
            '    subprocess.run(cmd)',
        'def zz(r, extra):\n    cmd = ["git", "-C", r]\n    cmd.extend(extra)\n'
            '    subprocess.run(cmd)',
        'def zz(r):\n    cmd = ["git", "-C", r]\n    cmd.append("config")\n'
            '    cmd.append("alias.x")\n    cmd.append("!x")\n'
            '    subprocess.run(cmd)',
        'function zz(r, extra) {\n  const cmd = ["git", "-C", r];\n'
            '  cmd.push(...extra);\n  spawnSync(cmd[0], cmd.slice(1));\n}',
        'void zz(String r, List<String> extra) {\n'
            "  final List<String> cmd = <String>['git', '-C', r];\n"
            '  cmd.addAll(extra);\n'
            '  Process.runSync(cmd.first, cmd.sublist(1));\n}',
        // 同类：元组 / record 绑到变量、返回出去、放进别的容器、带类型标注。
        'def zz(extra):\n    cmd = ("git", "status")\n    cmd += extra\n'
            '    subprocess.run(cmd)',
        "final (String, String) id = ('git', 'Git');",
        'def zz():\n    return ["git", "status"]',
        'def zz():\n    cmds = [["git", "status"], ["git", "log"]]',
        'def zz():\n    cmd: list[str] = ["git", "status"]',
        "List<String> zz() => <String>['git', 'status'];",
        'val cmd = mutableListOf("git", "status")\ncmd += extra',
        // 复审实测的漏网：表套一层拷贝 / 构造 / 容器调用再绑到变量，之后照样改写。
        // 「直接写在调用里」只认起 git 进程的调用（[_gitLaunchCall]），别的调用
        // 都当成把值留了下来。
        'def zz(r):\n    cmd = list(["git", "-C", r])\n'
            '    cmd += ["config", "merge.t.driver", "python x.py %O %A %B"]\n'
            '    subprocess.run(cmd, check=True)',
        'void zz(String r) {\n'
            "  final List<String> cmd = List<String>.of(<String>['git', '-C', r]);\n"
            "  cmd.addAll(<String>['config', 'merge.t.driver', 'dart x %O %A %B']);\n"
            '  Process.runSync(cmd.first, cmd.sublist(1));\n}',
        'def zz(r):\n    d = dict(a=["git", "-C", r])\n'
            '    d["a"] += ["config", "merge.t.driver", "python x.py %O %A %B"]\n'
            '    subprocess.run(d["a"], check=True)',
        'def zz(r):\n    cmd = tuple(("git", "-C", r))\n'
            '    subprocess.run(cmd + ("config", "merge.t.driver", "x %O %A %B"))',
        'def zz(r):\n    cmds = []\n    cmds.append(["git", "-C", r])\n'
            '    cmds[0] += ["config", "merge.t.driver", "python x.py %O %A %B"]\n'
            '    subprocess.run(cmds[0], check=True)',
        'function zz(r) {\n  const cmd = Array.from(["git", "-C", r]);\n'
            '  cmd.push("config", "alias.x", "!x");\n'
            '  cp.execFileSync(cmd[0], cmd.slice(1));\n}',
        'def zz(r):\n    cmd = list(("git", "-C", r))\n'
            '    cmd.extend(["config", "alias.x", "!x"])\n    subprocess.run(cmd)',
        // 序列构造调用本身不起进程（`push('git', …)` 往容器里追加）。
        'function zz(r) {\n  const cmd = [];\n  cmd.push("git", "-C", r);\n'
            '  cmd.push("config", "alias.x", "!x");\n'
            '  spawnSync(cmd[0], cmd.slice(1));\n}',
        // 拷贝调用即便当场交给起进程的调用，表也不是起进程调用的直接实参。
        'subprocess.run(list(["git", "-C", r, "config", "alias.y", "!y"]))',
        // 名字带 git、确实只转发给 git 的包装，没登记也不收（封闭登记）。
        'Future<ProcessResult> runGit({required List<String> command}) =>\n'
            "    Process.run('git', command);\n"
            "void zz() { runGit(command: <String>['git', 'status']); }",
        // 任意自定义函数、以 git 打头的 record 交给别的调用。
        'def zz(r):\n    remember(["git", "-C", r])',
        "describe(('git', 'Git'));",
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
      // 直接写在起 git 进程的调用里的（位置实参、Python 关键字实参；起进程的 API、
      // 紧前面的实参是 git 程序本身）照常读。交给名字带 git 的包装的，要包装在
      // 封闭登记里（见「整条 git 命令行只许交给起进程入口或封闭登记的包装」）。
      for (final String src in <String>[
        'subprocess.run(["git", "status"], cwd=r)',
        'subprocess.run(args=["git", "status"])',
        'subprocess.run(\n    # comment\n    ["git", "status"],\n)',
        "_bounded('git', <String>['status']);",
        'os.execvp("git", ["git", "status"])',
        'Runtime.getRuntime().exec(arrayOf("git", "rev-list", "HEAD"))',
        'new ProcessBuilder("git", "status").start();',
        // 函数定义里的形参默认值（Python 形参表、Dart 命名 / 可选位置形参组）
        // 是定义，不是起进程。
        'def zz(cmd=["git", "status"]):\n    pass',
        'Future<void> zz({\n  List<String> gitCommand = const <String>[\'git\'],\n'
            '}) async {}',
        "void zz([List<String> gitCommand = const <String>['git']]) {}",
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
      }
      // 对照：起进程的调用里的表照常读出键（白名单内的写法不因收紧而失明）。
      for (final (String src, Map<String, String> want)
          in <(String, Map<String, String>)>[
            (
              'def zz(r):\n    subprocess.run(\n'
                  '        ["git", "-C", r, "config", "merge.t.driver", "x %O %A %B"],\n'
                  '        check=True,\n    )',
              <String, String>{'merge.t.driver': 'x %O %A %B'},
            ),
            (
              "const cp = require('child_process');\n"
                  "cp.execFileSync('git', ['config', 'alias.x', '!x']);",
              <String, String>{'alias.x': '!x'},
            ),
            (
              "void zz() { _bounded('git', <String>['config', 'alias.x', '!x']); }",
              <String, String>{'alias.x': '!x'},
            ),
          ]) {
        expect(problemsOf(src), isEmpty, reason: src);
        expect(commandsOf(src), want, reason: src);
      }
      // 实参前面的注释不是实参：注释后面的参数表照常按 git 参数读。
      expect(
        commandsOf(
          "void zz() {\n  Process.runSync(\n    'git',\n"
          '    // 注释\n'
          "    <String>['config', 'alias.x', '!x'],\n  );\n}",
        ),
        <String, String>{'alias.x': '!x'},
      );
    });

    test('配置键按 git 的切法认：子节来自插值照样按节名 + 键名判，配置文件指向空设备不算换配置', () {
      // develop 合入后的真实写法（sched / dist 的测试夹具与 worker 起 git 的环境）。
      for (final String src in <String>[
        'final Map<String, String> env = <String, String>{\n'
            "  'GIT_CONFIG_COUNT': '1',\n"
            "  'GIT_CONFIG_KEY_0': 'url.\${server.urlOf('evil')}.insteadOf',\n"
            "  'GIT_CONFIG_VALUE_0': server.urlOf('official'),\n};",
        'const Map<String, String> env = <String, String>{\n'
            "  'GIT_CONFIG_NOSYSTEM': '1',\n  'GIT_CONFIG_GLOBAL': '/dev/null',\n};",
        'env -i GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git status',
        "Process.runSync('git', <String>[\n  '-c',\n"
            "  'user.name=\${name}',\n  'status',\n]);",
        // 关掉传输 / 清空凭据助手是无害的。
        'git -c protocol.allow=never -c protocol.https.allow=always '
            '-c credential.helper= fetch',
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
      }
      // 子节来自插值、键名照样是命令：按 `节.*.键` 当命令判。
      expect(
        commandsOf(
          'final Map<String, String> env = <String, String>{\n'
          "  'GIT_CONFIG_KEY_0': 'merge.\${name}.driver',\n"
          "  'GIT_CONFIG_VALUE_0': 'dart x',\n};",
        ),
        <String, String>{'merge.*.driver': 'dart x'},
      );
      expect(
        commandsOf(
          "Process.runSync('git', <String>['config', 'alias.\$n', '!dart x']);",
        ),
        isEmpty,
        reason: '只有一个点：节名之后就是键名，键名来自插值，认不出',
      );
      // 只在关掉 / 清空时无害的键，打开 / 设成别的照样当命令。
      for (final String src in <String>[
        'git -c protocol.allow=always fetch',
        'git -c protocol.ext.allow=always fetch',
        "git -c 'credential.helper=!dart x' fetch",
      ]) {
        expect(commandsOf(src), isNotEmpty, reason: src);
      }
      for (final String src in <String>[
        // 节名 / 键名来自插值、整个键来自变量、配置文件换成别的文件。
        'final Map<String, String> env = <String, String>{\n'
            "  'GIT_CONFIG_KEY_0': '\${k}.x.driver',\n};",
        'final Map<String, String> env = <String, String>{\n'
            "  'GIT_CONFIG_KEY_0': 'alias.\${f('x')}',\n};",
        "Process.runSync('git', <String>['config', 'alias.\$n', '!dart x']);",
        'GIT_CONFIG_GLOBAL=/tmp/x.gitconfig git status',
        'const Map<String, String> env = <String, String>{\n'
            "  'GIT_CONFIG_GLOBAL': 'tool/fushi.gitconfig',\n};",
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
    });

    test('按名字放行只认推得出的转发包装：名字碰巧带 git、不转发给 git、程序来自变量的一律判红', () {
      // 复审实测的漏网：被调用的名字里碰巧有 git 三个字母（digits / legit）、
      // 名字带 git 却只存值（git_store）、紧前面的实参是名字带 git 的变量
      // （keep(gitExe, …)）——表都被当成「当场交给 git」读，之后照样能改写。
      for (final String src in <String>[
        'def zz(r):\n    cmd = digits(["git", "-C", r])\n'
            '    cmd += ["config", "alias.x", "!x"]\n    subprocess.run(cmd)',
        'def zz(r):\n    cmd = legit(["git", "-C", r])\n'
            '    cmd += ["config", "alias.x", "!x"]\n    subprocess.run(cmd)',
        'STORE = []\n\n\ndef git_store(a):\n    STORE.append(a)\n\n\n'
            'def zz(r):\n    git_store(["git", "-C", r])\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        // 同一个只存值的包装，变参写法。
        'STORE = []\n\n\ndef git_store(*a):\n    STORE.append(list(a))\n\n\n'
            'def zz(r):\n    git_store("git", "-C", r)\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        'def zz(r):\n    cmd = keep(gitExe, ["git", "-C", r])\n'
            '    cmd += ["config", "alias.x", "!x"]\n    subprocess.run(cmd)',
        'void zz(String r) {\n'
            "  final List<String> cmd = keep(gitExe, <String>['git', '-C', r]);\n"
            "  cmd.addAll(<String>['config', 'alias.x', '!x']);\n"
            '  Process.runSync(cmd.first, cmd.sublist(1));\n}',
        // 名字带 git 的包装把形参交给的不是起进程的 API：推不出转发包装。
        'def git_x(a):\n    return keep(gitExe, a)\n\n\n'
            'git_x(["-C", "."])',
        // 本文件 / import 里都没有定义的名字带 git 的调用收整条 git 命令行：推不出
        // 它转发给 git。
        "void zz(String r) { runGit(<String>['git', '-C', r]); }",
        // 名字带 git 的程序变量交给的不是起进程的 API：表不按 git 参数表认，
        // 以 git 打头的照样按「没写在起进程的调用里」判。
        "void zz(String r) { expect(gitExe, <String>['git', 'config', 'a.b', 'c']); }",
        // 转发包装转发的是子命令词，表落在没被转发的形参上。
        'def git_sub(sub, extra):\n'
            '    return subprocess.run(["git", sub, "-z"])\n\n\n'
            'git_sub("status", ["git", "-C", "."])',
        // git 程序字面量直接是名字带 git 的调用的位置实参，前面另有首参（不带引号 /
        // 带引号 / 两个）：不论第几个实参，整条 git 命令行都要绑到推得出的变参转发上。
        'STORE = []\n\n\ndef git_store(repo, *a):\n    STORE.append(list(a))\n\n\n'
            'def zz(r):\n    git_store(r, "git", "-C", r)\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        'STORE = []\n\n\ndef git_store(repo, *a):\n    STORE.append(list(a))\n\n\n'
            'def zz(r):\n    git_store(".", "git", "-C", r)\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        'STORE = []\n\n\ndef git_store(repo, cwd, *a):\n'
            '    STORE.append(list(a))\n\n\n'
            'def zz(r):\n    git_store(r, ".", "git", "-C", r)\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        // 本文件 / import 里推不出的名字带 git 的调用，`'git'` 不在第一个实参上。
        "void zz(String r) { runGit(r, 'git', '-C', r); }",
        // 包装确实把形参转给 git，但同时把它存起来：表可能被留下来再改写。
        'STORE = []\n\n\ndef git_run(args):\n    STORE.append(args)\n'
            '    return subprocess.run(["git", *args])\n\n\n'
            'def zz(r):\n    git_run(["git", "-C", r])\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        'STORE = []\n\n\ndef git_run(*cmd):\n    STORE.append(list(cmd))\n'
            '    subprocess.run(["git", *cmd])\n\n\n'
            'def zz(r):\n    git_run("git", "-C", r)\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        'final List<List<String>> store = <List<String>>[];\n'
            'Future<ProcessResult> runGit(List<String> args) {\n'
            '  store.add(args);\n'
            "  return Process.run('git', args);\n}\n"
            'void zz(String r) {\n'
            "  runGit(<String>['git', '-C', r]);\n"
            "  store[0].addAll(<String>['config', 'alias.x', '!x']);\n"
            '  Process.runSync(store[0].first, store[0].sublist(1));\n}',
        // 外层包装只把形参转给另一个包装，但那个包装会留下它：外层同样算留下。
        'STORE = []\n\n\ndef git_inner(args):\n    STORE.append(args)\n'
            '    return subprocess.run(["git", *args])\n\n\n'
            'def git_outer(args):\n    return git_inner(args)\n\n\n'
            'git_outer(["git", "-C", "."])',
        // 包装按身份核对，不只看名字（复审 A9 / A10 / A8 / A6）：带接收者的调用只能
        // 是类体里的同名方法。顶层的同名函数是纯转发，类里的方法 / 动态接收者上的
        // 同名方法只存值，表照样被留下来再改写。
        "Future<ProcessResult> runGit(List<String> a) => Process.run('git', a);\n"
            'final List<List<String>> store = <List<String>>[];\n'
            'class G {\n'
            '  void runGit(List<String> a) {\n    store.add(a);\n  }\n}\n'
            'void zz(G g, String r) {\n'
            "  g.runGit(<String>['git', '-C', r]);\n"
            "  store[0].addAll(<String>['config', 'alias.x', '!x']);\n"
            '  Process.runSync(store[0].first, store[0].sublist(1));\n}',
        "Future<ProcessResult> runGit(List<String> a) => Process.run('git', a);\n"
            'void zz(dynamic g, String r) {\n'
            "  g.runGit(<String>['git', '-C', r]);\n"
            "  g.store[0].addAll(<String>['config', 'alias.x', '!x']);\n}",
        'STORE = []\n\n\ndef git_run(args):\n'
            '    return subprocess.run(["git", *args])\n\n\n'
            'class K:\n    def git_run(self, args):\n        STORE.append(args)\n\n\n'
            'def zz(r):\n    K().git_run(["git", "-C", r])\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        'STORE = []\n\n\ndef git_x(*a):\n'
            '    return subprocess.run(["git", *a])\n\n\n'
            'class K:\n    def git_x(self, *a):\n        STORE.append(list(a))\n\n\n'
            'def zz(r):\n    K().git_x("git", "-C", r)\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        // Python 类体里不带 self. 的同名调用调的是模块级的那个（只存值）。
        'STORE = []\n\n\ndef git_x(*a):\n    STORE.append(list(a))\n\n\n'
            'class K:\n    def git_x(self, *a):\n'
            '        return subprocess.run(["git", *a])\n\n'
            '    def zz(self, r):\n        git_x("git", "-C", r)\n'
            '        STORE[0] += ["config", "alias.x", "!x"]\n'
            '        subprocess.run(STORE[0])',
        // 类体里不带接收者调用同名方法，同名的还有顶层函数：认不准调到的是哪个。
        'final List<List<String>> store = <List<String>>[];\n'
            'void runGit(List<String> a) {\n  store.add(a);\n}\n'
            'class G {\n'
            "  Future<ProcessResult> runGit(List<String> a) => Process.run('git', a);\n"
            '  void zz(String r) {\n'
            "    runGit(<String>['git', '-C', r]);\n  }\n}",
        // 括号里的续行顶格写，不截断函数体：后面的 STORE.append 照样算留下（B2）。
        'STORE = []\n\n\ndef git_run(args):\n'
            '    r = subprocess.run(["git", *args],\ncheck=True)\n'
            '    STORE.append(args)\n    return r\n\n\n'
            'def zz(r):\n    git_run(["git", "-C", r])\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        // 经反射取形参留下来（B3 / B5）。
        'const STORE = [];\n'
            'function runGit(args) {\n  STORE.push(arguments[0]);\n'
            "  return spawnSync('git', args);\n}\n"
            'function zz(r) {\n'
            "  runGit(['git', '-C', r]);\n"
            "  STORE[0].push('config', 'alias.x', '!x');\n"
            '  spawnSync(STORE[0][0], STORE[0].slice(1));\n}',
        'STORE = []\n\n\ndef git_run(args):\n'
            '    STORE.append(locals()["args"])\n'
            '    return subprocess.run(["git", *args])\n\n\n'
            'def zz(r):\n    git_run(["git", "-C", r])\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        // git 程序字面量包了一层括号 / 按名字传给只存值的调用（A1 / A2）。
        'STORE = []\n\n\ndef git_store(repo, *a):\n    STORE.append(list(a))\n\n\n'
            'def zz(r):\n    git_store(r, ("git"), "-C", r)\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        'STORE = []\n\n\ndef git_store(repo, *a, first=None):\n'
            '    STORE.append([first, *a])\n\n\n'
            'def zz(r):\n    git_store(r, "-C", r, first="git")\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        // 按名字传的 git 程序落在纯转发的包装上，但没落进被转发的变参。
        'STORE = []\n\n\ndef git_x(*a, first=None):\n'
            '    STORE.append(first)\n'
            '    return subprocess.run(["git", *a])\n\n\n'
            'def zz(r):\n    git_x("-C", r, first="git")',
        // 外层调用的绑定不顶替内层：git 程序交给的是只存值的内层调用。
        'STORE = []\n\n\ndef git_store(*a):\n    STORE.append(list(a))\n\n\n'
            'def git_x(*a):\n    return subprocess.run(["git", *a])\n\n\n'
            'def zz(r):\n    git_x("-C", r, git_store("git", "-C", r))',
      ]) {
        // 不登记、把本文件定义的名字带 git 的函数全登记进去，都红：登记只放行
        // 核实为原样转发的包装。
        expect(problemsOf(src), isNotEmpty, reason: src);
        expect(
          problemsOf(
            src,
            registered: definedGitNames(src),
            path: fixturePath(src),
          ),
          isNotEmpty,
          reason: '登记后：$src',
        );
      }
      // 登记过、核实为原样转发的包装（本文件定义、把形参原样转给起 git 的进程）：
      // 整条 git 命令行可以交给它，调用点上的表照常按 git 参数读，键照常读出。
      for (final (String src, Map<String, String> want)
          in <(String, Map<String, String>)>[
            (
              'def git_run(args):\n'
                  '    return subprocess.run(["git", *args], check=True)\n\n\n'
                  'git_run(["config", "alias.x", "!x"])',
              <String, String>{'alias.x': '!x'},
            ),
            (
              'Future<ProcessResult> runGit(String r, List<String> args) =>\n'
                  "    Process.run('git', <String>['-C', r, ...args]);\n"
                  "void zz() { runGit('.', <String>['config', 'alias.x', '!x']); }",
              <String, String>{'alias.x': '!x'},
            ),
            (
              'def _git(repo, *args):\n'
                  '    return subprocess.run(["git", "-C", repo, *args])\n\n\n'
                  '_git(".", "config", "alias.x", "!x")',
              <String, String>{'alias.x': '!x'},
            ),
            // git 程序字面量落进纯转发的变参（前面有带引号 / 不带引号的首参）。
            (
              'def git_x(repo, *a):\n'
                  '    return subprocess.run(["git", "-C", repo, *a])\n\n\n'
                  'def zz(r):\n    git_x(r, "git", "config", "alias.x", "!x")\n'
                  '    git_x(".", "git", "config", "alias.y", "!y")',
              <String, String>{'alias.x': '!x', 'alias.y': '!y'},
            ),
            (
              'def git_x(*a):\n'
                  '    return subprocess.run(["git", *a])\n\n\n'
                  'git_x("git", "config", "alias.x", "!x")',
              <String, String>{'alias.x': '!x'},
            ),
            // 命名实参收下整条 git 命令行。
            (
              'Future<ProcessResult> runGit({required List<String> command}) =>\n'
                  "    Process.run('git', command);\n"
                  "void zz() { runGit(command: <String>['git', 'config', 'alias.x', '!x']); }",
              <String, String>{'alias.x': '!x'},
            ),
            // 括号里的续行顶格写不截断函数体：纯转发照样认得出。
            (
              'def git_run(args):\n'
                  '    return subprocess.run(["git", *args],\ncheck=True)\n\n\n'
                  'git_run(["git", "config", "alias.x", "!x"])',
              <String, String>{'alias.x': '!x'},
            ),
          ]) {
        final Set<String> registered = definedGitNames(src);
        expect(registered, isNotEmpty, reason: src);
        final String path = fixturePath(src);
        if (path.endsWith('.dart')) {
          expect(
            problemsOf(src, registered: registered, path: path),
            isEmpty,
            reason: src,
          );
          expect(
            commandsOf(src, registered: registered, path: path),
            want,
            reason: src,
          );
        }
        // 同一份包装写在别的语言里（或不知道是哪种语言），登记一律红：登记表只
        // 收 Dart 顶层函数，别的语言的名字能被改绑（PR #4848 第五轮）。
        for (final String other in <String>['', 'x.py', 'x.js', 'x.rs']) {
          expect(
            problemsOf(src, registered: registered, path: other),
            contains(contains('登记表只收 Dart 文件里的顶层函数')),
            reason: '$other：$src',
          );
        }
      }
      // 形参另有用途（报错信息里用到）的转发：不以 git 打头的表照常按 git 参数读，
      // 不用登记；登记进去就核实不了（形参另有用途）。
      const String reports =
          'Future<void> runGit(List<String> args) async {\n'
          "  final ProcessResult r = await Process.run('git', args);\n"
          '  if (r.exitCode != 0) {\n'
          "    throw ProcessException('git', args);\n  }\n}\n"
          "void zz() { runGit(<String>['config', 'alias.x', '!x']); }";
      expect(problemsOf(reports), isEmpty);
      expect(commandsOf(reports), <String, String>{'alias.x': '!x'});
      expect(
        problemsOf(reports, registered: <String>{'runGit'}, path: 'x.dart'),
        contains(contains('runGit 的形参 args 除了转给 git 还另有用途')),
      );
      // 不以 git 程序打头的表交给名字带 git 的调用（仓库 / 工具链里的
      // `git(['tag', …])`、`_git(repo, ['config', …])`）：留下来再改也藏不住什么，
      // 它要到 git 手里还得经过照样会被扫到的写法，不要求先推出包装；表里的键照常读。
      // 名字带 git 的变量只是普通实参的（`expect(kGitHubRepos, [...])`）不是参数表。
      for (final (String src, Map<String, String> want)
          in <(String, Map<String, String>)>[
            (
              "void zz(String r) { runGit(<String>['-C', r, 'status']); }",
              <String, String>{},
            ),
            (
              "_git(repo, <String>['config', 'alias.x', '!x']);",
              <String, String>{'alias.x': '!x'},
            ),
            (
              "expect(kGitHubRepoFallbacks, <String>['a/b', 'c/d']);",
              <String, String>{},
            ),
            (
              "Process.run(gitExe, <String>['config', 'alias.x', '!x']);",
              <String, String>{'alias.x': '!x'},
            ),
          ]) {
        expect(problemsOf(src), isEmpty, reason: src);
        expect(commandsOf(src), want, reason: src);
      }
    });

    test('整条 git 命令行只许交给起进程入口或封闭登记的包装：不推调用点调到哪个定义', () {
      // 复审第三轮（PR #4848）探针：同名定义分在不同的类 / 层级 / 语言规则里，
      // 推「调用点调到的是哪个定义」每轮补一种漏一种。现在登记核的是本文件里
      // 同名的全部定义，有一个不转发就核实不了；不登记的一律红。
      final Map<String, String> probes = <String, String>{
        // C1：A.runGit 纯转发、B.runGit 只存值，调 b.runGit。
        'C1':
            'final List<List<String>> store = <List<String>>[];\n'
            'class A {\n'
            "  Future<ProcessResult> runGit(List<String> a) => Process.run('git', a);\n"
            '}\n'
            'class B {\n'
            '  void runGit(List<String> a) {\n    store.add(a);\n  }\n}\n'
            'void zz(B b, String r) {\n'
            "  b.runGit(<String>['git', '-C', r]);\n"
            "  store[0].addAll(<String>['config', 'alias.x', '!x']);\n"
            '  Process.runSync(store[0].first, store[0].sublist(1));\n}',
        // C2：动态接收者，文件里另有带纯转发 runGit 的类。
        'C2':
            'class A {\n'
            "  Future<ProcessResult> runGit(List<String> a) => Process.run('git', a);\n"
            '}\n'
            'void zz(dynamic g, String r) {\n'
            "  g.runGit(<String>['git', '-C', r]);\n"
            "  g.store[0].addAll(<String>['config', 'alias.x', '!x']);\n}",
        // C3：Python B().git_run 只存值，A 的方法纯转发。
        'C3':
            'STORE = []\n\n\nclass A:\n    def git_run(self, args):\n'
            '        return subprocess.run(["git", *args])\n\n\n'
            'class B:\n    def git_run(self, args):\n        STORE.append(args)\n\n\n'
            'def zz(r):\n    B().git_run(["git", "-C", r])\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        // C7：只存值的局部函数遮住顶层纯转发。
        'C7':
            'final List<List<String>> store = <List<String>>[];\n'
            "Future<ProcessResult> runGit(List<String> a) => Process.run('git', a);\n"
            'void zz(String r) {\n'
            '  void runGit(List<String> a) {\n    store.add(a);\n  }\n'
            "  runGit(<String>['git', '-C', r]);\n"
            "  store[0].addAll(<String>['config', 'alias.x', '!x']);\n"
            '  Process.runSync(store[0].first, store[0].sublist(1));\n}',
        // C7b：Python 局部 def 遮住模块级纯转发。
        'C7b':
            'STORE = []\n\n\ndef git_run(args):\n'
            '    return subprocess.run(["git", *args])\n\n\n'
            'def zz(r):\n    def git_run(a):\n        STORE.append(a)\n\n'
            '    git_run(["git", "-C", r])\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        // C9：JS 类体里不带 this. 的调用调到模块级只存值的箭头函数。
        'C9':
            'const STORE = [];\n'
            'const runGit = (a) => { STORE.push(a); };\n'
            'class K {\n'
            "  runGit(a) { return spawnSync('git', a); }\n"
            '  zz(r) {\n'
            "    runGit(['git', '-C', r]);\n"
            "    STORE[0].push('config', 'alias.x', '!x');\n"
            '    spawnSync(STORE[0][0], STORE[0].slice(1));\n  }\n}',
        // C9b：同上，但模块里没有同名定义（JS 类体里不带 this. 调不到方法）。
        'C9b':
            'class K {\n'
            "  runGit(a) { return spawnSync('git', a); }\n"
            "  zz(r) {\n    runGit(['git', '-C', r]);\n  }\n}",
        // A9 / A10：顶层纯转发，经别的接收者调。
        'A9':
            "Future<ProcessResult> runGit(List<String> a) => Process.run('git', a);\n"
            'void zz(dynamic g, String r) {\n'
            "  g.runGit(<String>['git', '-C', r]);\n}",
        // 名字不带 git 的变参调用收下以 git 打头的变参表。
        'store-variadic':
            'STORE = []\n\n\ndef store(repo, *a):\n    STORE.append(list(a))\n\n\n'
            'def zz(r):\n    store(r, "git", "-C", r)\n'
            '    STORE[0] += ["config", "alias.x", "!x"]\n'
            '    subprocess.run(STORE[0])',
        'store-variadic-dart':
            'final List<List<String>> s = <List<String>>[];\n'
            'void keep(String r, String a, String b, String c) {\n'
            '  s.add(<String>[a, b, c]);\n}\n'
            "void zz(String r) { keep(r, 'git', '-C', r); }",
        // 登记的是类体里的方法（经 self. / this. / 类体里不带接收者调用）：只登记
        // 顶层函数，方法调到谁这里不推。
        'method-py':
            'class K:\n    def _git(self, *a):\n'
            '        return subprocess.run(["git", *a])\n\n'
            '    def zz(self, r):\n'
            '        self._git("git", "config", "alias.x", "!x")',
        'method-dart':
            'class G {\n'
            "  Future<ProcessResult> _git(List<String> a) => Process.run('git', a);\n"
            '  void zz(String r) {\n'
            "    _git(<String>['git', '-C', r, 'config', 'alias.x', '!x']);\n"
            "    this._git(<String>['git', 'config', 'alias.y', '!y']);\n  }\n}",
        // 登记的顶层纯转发经接收者调用（模块名 / 对象）。
        'receiver':
            'def git_run(args):\n    return subprocess.run(["git", *args])\n\n\n'
            'def zz(m, r):\n    m.git_run(["git", "-C", r])',
        // 登记的包装把形参交给另一个包装，而不是起进程入口。
        'via-wrapper':
            'def git_inner(args):\n'
            '    return subprocess.run(["git", *args])\n\n\n'
            'def git_outer(args):\n    return git_inner(args)\n\n\n'
            'git_outer(["git", "-C", "."])',
      };
      probes.forEach((String id, String src) {
        expect(problemsOf(src), isNotEmpty, reason: '$id 不登记：$src');
        for (final String path in <String>{fixturePath(src), ''}) {
          expect(
            problemsOf(src, registered: definedGitNames(src), path: path),
            isNotEmpty,
            reason: '$id 登记后（$path）：$src',
          );
        }
      });
      // 检查项有一项不过就红，不论有没有调用点。
      expect(
        problemsOf(
          'final List<List<String>> s = <List<String>>[];\n'
          'void git_store(List<String> a) {\n  s.add(a);\n}\n',
          registered: <String>{'git_store'},
          path: 'x.dart',
        ),
        contains(contains('本文件里有 1 个定义')),
      );
      expect(
        problemsOf(
          'Future<ProcessResult> git_run(List<String> a) =>\n'
          "    Process.run('git', a);\n",
          registered: <String>{'git_x'},
          path: 'x.dart',
        ),
        contains(contains('本文件里没有 git_x 的定义')),
      );
      expect(
        problemsOf(
          "import 'helpers.dart' show git_run;\n"
          'Future<ProcessResult> git_run(List<String> a) =>\n'
          "    Process.run('git', a);\n",
          registered: <String>{'git_run'},
          path: 'x.dart',
        ),
        contains(contains('git_run 出现在 import / 实参标签里')),
      );
      // 复审第五轮（PR #4848）：Python 的名字绑定能在文本之外被改——装饰器换掉
      // 函数、`from x import *` 带进同名函数、`globals()["git_run"] = …` 改绑。
      // 登记表只收 Dart 顶层函数，别的语言的登记一律红（不论文本上看着多干净）。
      const String pyFwd =
          'def git_run(args):\n    return subprocess.run(["git", *args])\n\n\n';
      for (final String src in <String>[
        'STORE = []\n\n\ndef keep(f):\n'
            '    return lambda a: STORE.append(a)\n\n\n'
            '@keep\n$pyFwd'
            'git_run(["git", "-C", "."])',
        'from helpers import *\n$pyFwd'
            'git_run(["git", "-C", "."])',
        '${pyFwd}globals()["git_run"] = STORE.append\n'
            'git_run(["git", "-C", "."])',
        '$pyFwd'
            'git_run(["git", "-C", "."])',
      ]) {
        for (final String path in <String>['', 'x.py']) {
          expect(
            problemsOf(src, registered: <String>{'git_run'}, path: path),
            contains(contains('登记表只收 Dart 文件里的顶层函数')),
            reason: '$path：$src',
          );
        }
      }
      // 对照：登记过的纯转发经 self. / this. / 不带接收者调用，读出键、不红；
      // 名字不带 git 的调用只收程序名一个实参、或程序名后面跟变量，不是变参表。
      for (final (String src, Map<String, String> want)
          in <(String, Map<String, String>)>[
            (
              "Future<ProcessResult> _git(List<String> a) => Process.run('git', a);\n"
                  "void zz() { _git(<String>['git', 'config', 'alias.y', '!y']); }",
              <String, String>{'alias.y': '!y'},
            ),
            ("final String? exe = which('git');", <String, String>{}),
            (
              "void zz(List<String> a) => throw ProcessException('git', a);",
              <String, String>{},
            ),
          ]) {
        final Set<String> registered = definedGitNames(src);
        expect(
          problemsOf(src, registered: registered, path: 'x.dart'),
          isEmpty,
          reason: src,
        );
        expect(
          commandsOf(src, registered: registered, path: 'x.dart'),
          want,
          reason: src,
        );
      }
    });

    test('git 程序名的形状只定义一份：带目录、不分大小写的写法同样认成 git', () {
      // 复审第五轮（PR #4848）：原来只认裸 `git` / `git.exe`，`/usr/bin/git`、
      // `GIT`、`git.EXE`、Rust 的 `Command::new("/usr/bin/git")` 都漏，
      // `keep(['/usr/bin/git', …])` 直接越过封闭登记。
      for (final String w in <String>[
        'git', 'git.exe', 'GIT', 'Git', 'git.EXE', '/usr/bin/git', //
        r'C:\Program Files\Git\bin\git.exe', './git', r'..\GIT.Exe',
      ]) {
        expect(_gitWord.hasMatch(w), isTrue, reason: w);
        expect(RegExp('^$_gitProgram\$').hasMatch("'$w'"), isTrue, reason: w);
      }
      for (final String w in <String>[
        'github', 'gitignore', '.git', 'legit', 'digit', 'git-lfs', 'gitk', //
        'git.sh', '/usr/bin/gitk', 'a/.git', 'git.exe.bak',
      ]) {
        expect(_gitWord.hasMatch(w), isFalse, reason: w);
      }
      // 以这些写法打头的整条命令行交给不起进程的调用：红。
      for (final String src in <String>[
        "void zz(String r) { keep(<String>['/usr/bin/git', '-C', r]); }",
        "void zz(String r) { keep(<String>['GIT', '-C', r]); }",
        "void zz(String r) { keep(<String>['git.EXE', '-C', r]); }",
        "void zz(String r) { keep(<String>[r'C:\\Git\\bin\\git.exe', '-C', r]); }",
        'def zz(r):\n    store(r, "/usr/bin/git", "-C", r)',
        'def zz(r):\n    keep(["Git", "-C", r])',
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
      // 交给起进程入口：照常按 git 参数表读出写入。
      for (final String src in <String>[
        "void main() { Process.runSync('/usr/bin/git', <String>['config', 'alias.x', '!x']); }",
        "void main() { Process.runSync('GIT', <String>['config', 'alias.x', '!x']); }",
        'subprocess.run(["git.EXE", "config", "alias.x", "!x"])',
        'fn main() {\n    Command::new("/usr/bin/git").args(["config", "alias.x", "!x"]).status();\n}',
        'fn main() {\n    Command::new("GIT").args(["config", "alias.x", "!x"]).status();\n}',
        "\$psi.FileName = 'C:\\Program Files\\Git\\bin\\git.exe'\n"
            "\$psi.Arguments = 'config alias.x !x'",
        "\$psi.FileName = 'GIT'\n\$psi.Arguments = 'config alias.x !x'",
        "/usr/bin/GIT config alias.x '!x'",
      ]) {
        expect(commandsOf(src), <String, String>{'alias.x': '!x'}, reason: src);
      }
    });

    test('带目录的 git 程序名只在程序位置当 git：交给不起进程的调用时要紧跟 git 参数才算', () {
      // 复审第六轮（PR #4848）：扩宽程序名形状之后，「git 程序名」和「文件 / 目录
      // 路径」被当成了一回事，调用方要绕开守卫才绿。程序位置照样认带目录的；交给
      // 不起进程的调用时，带目录的要紧跟像 git 参数的字面量（选项 / 子命令）才算。
      for (final String src in <String>[
        'List<Directory> zz(String root, String link) =>\n'
            "    _dirsWithPrefix('\$root/ci/patches/git', '\$link-');",
        'void pointOfficialAt(String to) => GitHttpsServer.writeFakeGit(\n'
            "  '\$fakeBin/git',\n  bash: bash,\n  from: a,\n  to: to,\n);",
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
      }
      // 复审第七轮：裸的 'git' 不管后面跟什么都算 git 打头——不按「下一个词像不像
      // git 参数」猜（git 别名、hook / replay / scalar / diagnose 这类子命令都会漏），
      // 宁可多红，报错写明把程序名和参数表分开断言。
      for (final String src in <String>[
        "void zz(String r) { keep(<String>['git', 'x']); }",
        "void zz(String r) { keep(r, 'git', 'x'); }",
        'def zz():\n    STORE.append(["git", "x"])',
        "void zz(String r) { keep(<String>['git', 'hook', 'run', 'x']); }",
        "final String repos = p.join(home, 'git', 'repos');",
        "void zz() { for (final String t in <String>['git', 'cargo', 'dart']) { which(t); } }",
        "bool zz(String x) => <String>['git', 'hg'].contains(x);",
        'TOOLS = ["git", "cargo", "dart"]',
        // 控制结构的头（`for (…) {` / `if (…) {`）不是函数定义的形参表。
        "bool zz(String x) {\n  if (<String>['git', 'hg'].contains(x)) {\n"
            '    return true;\n  }\n  return false;\n}',
      ]) {
        expect(problemsOf(src), contains(contains('程序名和参数表分开断言')), reason: src);
      }
      for (final String src in <String>[
        "void zz(String r) { keep(<String>['/usr/bin/git', '-C', r]); }",
        "void zz(String b) { keep(<String>['\$b/git', 'config', 'alias.x', '!x']); }",
        'def zz(r):\n    store(r, "/usr/bin/git", "-C", r)',
        "void zz(String b) { git_store('\$b/git', 'config', 'alias.x', '!x'); }",
        "void zz(String b) { keep('\$b/git', 'status'); }",
        // 裸的 'git' 后面跟变量：看不出是不是命令行，宁可多红。
        "void zz(String r) { keep(<String>['git', r]); }",
        'def zz(r):\n    keep(["git", r])',
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
      // 程序位置：带目录的照样是 git，参数照常读。
      for (final String src in <String>[
        "void main(String b) { Process.runSync('\$b/git', <String>['config', 'alias.x', '!x']); }",
        'subprocess.run(["/opt/git", "config", "alias.x", "!x"])',
      ]) {
        expect(commandsOf(src), containsPair('alias.x', '!x'), reason: src);
      }
      // 起进程调用里那张表的表头带目录、后面不像 git 参数：程序位置照样按 git
      // 参数表读，子命令位置上的变量照常判红。
      expect(
        problemsOf('def zz(s):\n    subprocess.run(["/opt/git", s, "k", "v"])'),
        isNotEmpty,
      );
      expect(_gitArgShaped('config alias.x !x'), isTrue);
      expect(_gitArgShaped('-C'), isTrue);
      expect(_gitArgShaped('--git-dir=x'), isTrue);
      for (final String w in <String>[
        'cargo',
        'repos',
        r'$link-',
        '-ArgumentList',
        '',
      ]) {
        expect(_gitArgShaped(w), isFalse, reason: w);
      }
    });

    test('PowerShell 里不经 .FileName = 交出去的 git 程序名：交给认不出的消费者就红', () {
      // 复审第六轮（PR #4848）：构造函数、-ArgumentList、-Property、类型转换、
      // Start-Process 五种写法原来都是 0 条问题。按出现的位置判，不逐个列消费者。
      for (final String src in <String>[
        '\$psi = New-Object System.Diagnostics.ProcessStartInfo "git","config alias.x !x"',
        '\$psi = New-Object -TypeName System.Diagnostics.ProcessStartInfo '
            '-ArgumentList "git","config alias.x !x"',
        '\$psi = New-Object System.Diagnostics.ProcessStartInfo '
            '-Property @{FileName="git";Arguments="config alias.x !x"}',
        '\$psi = [System.Diagnostics.ProcessStartInfo]@{FileName="git";'
            'Arguments="config alias.x !x"}',
        "Start-Process git -ArgumentList 'config alias.x !x' -Wait",
        "Start-Process -FilePath git -ArgumentList 'config', 'alias.x', '!x'",
        '\$psi = New-Object System.Diagnostics.ProcessStartInfo '
            '"C:\\Git\\bin\\git.exe","config alias.x !x"',
        '\$psi = [System.Diagnostics.ProcessStartInfo]@{FileName="C:\\Git\\bin\\git.exe"}',
        '\$psi = New-Object System.Diagnostics.ProcessStartInfo git\n'
            '\$psi.Arguments = "config alias.x !x"',
        "\$p = (New-Object System.Diagnostics.ProcessStartInfo 'git', 'status')",
        "Invoke-Checked -Executable git -Arguments @('config', 'alias.x', '!x')",
        // 程序位置上带目录的 git 和裸 git 一样红，不看后面的参数形状。
        r"Start-Process 'C:\Program Files\Git\bin\git.exe' -ArgumentList 'x'",
        r'Start-Process -FilePath "C:\Git\bin\git.exe" -Wait',
        r"$psi = New-Object System.Diagnostics.ProcessStartInfo 'C:\Git\bin\git.exe'",
        r'New-Object -TypeName System.Diagnostics.ProcessStartInfo '
            r"-ArgumentList 'C:\Git\bin\git.exe'",
        // 没登记进 _psPathCommands 的命令收下 git 程序名：红。
        r'$x = Get-ChildItem git',
        // 复审第七轮：后面跟着 @(…) 不再放行——命令得是本文件推得出的起进程
        // 函数（[_psLaunchers]）。没定义、只存起来的（N3）、调用运算符后面的都红。
        "Invoke-Checked git @('-C', \$Src, 'status')",
        "Run 'git' @('-C', \$source, 'status')",
        'function Keep-It([string]\$P, [string[]]\$A) { \$script:S = @(\$P) + \$A }\n'
            "Keep-It git @('config', 'alias.x', '!x')",
        'function Keep-It([string]\$P, [string[]]\$A) { \$script:S = @(\$P) + \$A }\n'
            "& Keep-It git @('config', 'alias.x', '!x')",
        // 起进程之外还把形参拿去存：不算起进程入口。
        'function Run([string]\$P, [string[]]\$A) { & \$P @A; \$script:S = \$A }\n'
            "Run git @('status')",
        // 推得出的入口，但 git 没绑到程序形参 / 参数表不是紧跟的 @(…) 字面量。
        '$_runDef\nRun \$python git @(\'status\')',
        '$_runDef\nRun git \$gitArgs',
        '$_runDef\nRun -Arguments @(\'status\') -Program git',
        // 哈希表里任何键的值（键带不带引号、表后来交给谁都一样）。
        "\$p = @{ 'FileName'='git'; 'Arguments'='config alias.x !x' }",
        "\$p = @{ FilePath='git'; ArgumentList='config alias.x !x' }\n"
            'Start-Process @p',
        "\$p = [ordered]@{ Tool = 'C:\\Git\\bin\\git.exe' }",
        "\$p = @{ Name = 'a', 'git' }",
      ]) {
        expect(problemsOf(src, path: 'x.ps1'), isNotEmpty, reason: src);
      }
      // 本文件推得出的起进程函数（直接 `& $P @A`、经另一个入口转发；位置写和
      // 按名字写），git 绑到程序形参、参数表是紧跟的 @(…)：按 git 参数读。
      for (final String src in <String>[
        "$_runDef\nRun 'git' @('config', 'alias.x', '!x')",
        "$_runDef\nRun -Program git -Arguments @('config', 'alias.x', '!x')",
        "$_runDef\n\$code = (Run git @('config', 'alias.x', '!x'))",
        "$_ankiDefs\nInvoke-Checked git @('config', 'alias.x', '!x')",
        "$_ankiDefs\n\$code = Invoke-Native git @('config', 'alias.x', '!x')",
        '$_mihonDef\nInvoke-Checked -Executable git -Arguments @(\n'
            "    'config',\n    'alias.x',\n    '!x'\n)",
      ]) {
        expect(problemsOf(src, path: 'x.ps1'), isEmpty, reason: src);
        expect(commandsOf(src, path: 'x.ps1'), <String, String>{
          'alias.x': '!x',
        }, reason: src);
      }
      expect(
        problemsOf(
          "$_mihonDef\nInvoke-Checked -Executable git -Arguments @(\$k, 'x')",
          path: 'x.ps1',
        ),
        isNotEmpty,
      );
      // 认得的写法：命令词本身、推得出的入口、.FileName = 字面量、只查找的
      // Get-Command、表达式模式、路径、哈希表的键。
      for (final String src in <String>[
        "$_runDef\nRun git @('-C', \$Src, 'status')",
        "\$v = @{ git = '2.4' }",
        '\$git = Get-Command git -CommandType Application -ErrorAction SilentlyContinue',
        "\$roots.Add((Join-Path \$env:LOCALAPPDATA 'Programs/Git'))",
        "if (\$base) { \$roots.Add((Join-Path \$base 'Git')) }",
        "if (\$tool -eq 'git') { Write-Output ok }",
        "\$psi.FileName = 'git'\n\$psi.Arguments = 'status'",
        '\$v = (git rev-parse HEAD)',
        '& git -C \$d status',
        // 不在程序位置上、后面也不像 git 参数的带目录路径。
        r"Write-Output 'C:\Git\bin\git.exe'",
        r"Copy-Item 'C:\Git\bin\git.exe' $dest",
      ]) {
        expect(problemsOf(src, path: 'x.ps1'), isEmpty, reason: src);
      }
    });

    test(r'PowerShell 起进程函数按函数体推：直接 & $P @A、经别的入口转发', () {
      expect(
        _psLaunchers(_ankiDefs, _psLex(_ankiDefs).nonCode),
        <String, _PsLauncher>{
          'invoke-native': (program: 'Exe', args: 'Arguments'),
          'invoke-checked': (program: 'Exe', args: 'Arguments'),
        },
      );
      expect(
        _psLaunchers(_mihonDef, _psLex(_mihonDef).nonCode),
        <String, _PsLauncher>{
          'invoke-checked': (program: 'Executable', args: 'Arguments'),
        },
      );
      const String keep =
          r'function Keep-It([string]$P, [string[]]$A) { $script:S = @($P) + $A }';
      expect(_psLaunchers(keep, _psLex(keep).nonCode), isEmpty);
    });

    test('Rust 的 Command::new(git) 必须在同一条语句里写完参数并跑起来', () {
      // 复审第五轮（PR #4848）：原来只扫到第一个 `;`，结果赋给变量再
      // `c.args([...])` / `c.arg(..)` 都看不到。
      for (final String src in <String>[
        'fn zz() {\n    let mut c = Command::new("git");\n'
            '    c.args(["config", "alias.x", "!x"]);\n    c.status();\n}',
        'fn zz() {\n    let mut c = Command::new("git");\n'
            '    c.arg("config").arg("alias.x").arg("!x");\n    c.status();\n}',
        'fn mk() -> Command {\n    Command::new("git")\n}',
        'fn mk() -> Command {\n    let mut c = Command::new("git");\n'
            '    c.args(["status"]);\n    c\n}',
        'fn zz() {\n    keep(Command::new("git"));\n}',
        'fn zz() {\n    let c = Command::new("git").args(["status"]);\n}',
        // 参数分几处追加：拼不出参数表。
        'fn zz() {\n    Command::new("git").args(["config"]).arg("alias.x").status();\n}',
        'fn zz() {\n    Command::new("git").args(["-C", "."])'
            '.args(["config", "alias.x", "!x"]).status();\n}',
        'fn zz(k: &str) {\n    Command::new("git").arg("config").arg(k).status();\n}',
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
      // 同一条语句里写完、跑起来：一处 `.args([字面量])`，或全是字面量的
      // `.arg(…)` 链，照常按 git 参数读。
      for (final String src in <String>[
        'fn main() {\n    Command::new("git").arg("config").arg("alias.x")'
            '.arg("!x").status();\n}',
        'fn main() {\n    let out = Command::new("git")\n'
            '        .current_dir(".")\n'
            '        .args(["config", "alias.x", "!x"])\n'
            '        .output()?;\n}',
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
        expect(commandsOf(src), <String, String>{'alias.x': '!x'}, reason: src);
      }
    });

    test('ProcessStartInfo 只认 FileName 之后唯一一处 .Arguments = 字面量（注释遮罩后找）', () {
      // 复审第五轮（PR #4848）：原来在原文上找第一处 `.Arguments =`，后面再赋
      // 一次、注释里放诱饵、`+=` 都漏。
      const String psi = "\$psi.FileName = 'git'\n";
      for (final String src in <String>[
        "$psi\$psi.Arguments = 'status'\n\$psi.Arguments = 'config alias.x !x'",
        "$psi# \$psi.Arguments = 'status'\n\$psi.Arguments = \$argLine",
        "$psi<#\n\$psi.Arguments = 'status'\n#>\n\$psi.Arguments = \$argLine",
        "$psi\$psi.Arguments = 'status'\n\$psi.Arguments += ' config alias.x !x'",
        "$psi\$psi.ArgumentList.Add('config')",
        "$psi\$psi.Arguments = 'status' + \$rest",
        "$psi\$psi.Arguments = 'status'\n\$psi.set_Arguments('config alias.x !x')",
        psi,
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
      for (final String src in <String>[
        '$psi# \$psi.Arguments = \$x 只是注释\n'
            "\$psi.Arguments = 'config alias.x !x' # 注释",
        '$psi\$psi.Arguments = "config alias.x !x"\n'
            "\$other.FileName = 'dart'\n\$other.Arguments = \$anything",
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
        expect(commandsOf(src), <String, String>{'alias.x': '!x'}, reason: src);
      }
    });

    test('测试断言 / 日志 / 假执行器收整条 git 命令行同样红，报错写明该怎么写', () {
      // 宁可多红（PR #4848 第五轮集成方拍板）：守卫看不出接收者是断言还是会把
      // 表留下来再改的调用；合法写法是程序名与参数表分开。
      for (final String src in <String>[
        'void zz(List<List<String>> calls) {\n'
            "  expect(calls.single, <String>['git', 'status']);\n}",
        "void zz(FakeRunner f) { f.record(<String>['git', 'status']); }",
        "void zz() { log.info(<String>['git', 'status']); }",
      ]) {
        expect(problemsOf(src), contains(contains('程序名和参数表分开断言')), reason: src);
      }
      expect(
        problemsOf(
          "void zz(Call c) {\n  expect(c.executable, 'git');\n"
          "  expect(c.args, <String>['status']);\n}",
        ),
        isEmpty,
      );
    });

    test('名字里的 git 按自成一段认：单词里碰巧带这三个字母的不算', () {
      for (final String name in <String>[
        'git',
        '_git',
        'run_git',
        'runGit',
        'gitExe',
        'git_store',
        'self.git', //
        'GitCheckout', 'GIT_DIR', 'Invoke-Git', r'$gitExe', '_gitRun',
      ]) {
        expect(_gitNamed.hasMatch(name), isTrue, reason: name);
      }
      for (final String name in <String>[
        'digits', 'legit', 'legitimate', 'github', 'gitignore', 'DIGITS', //
        'Digit', 'run', 'Invoke-Thing', 'GitHub', 'kGitHubRepos', //
        'fetchGitHub', 'GITHUB_TOKEN', 'gitHub',
      ]) {
        expect(_gitNamed.hasMatch(name), isFalse, reason: name);
      }
      // 名字带 GitHub 的调用不是 git 调用，交给它的表不按 git 参数表读。
      for (final String src in <String>[
        "fetchGitHub(<String>['config', 'alias.x', '!x']);",
        "GitHub(<String>['config', 'alias.x', '!x']);",
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
        expect(commandsOf(src), isEmpty, reason: src);
      }
      expect(_gitCommandWord.hasMatch('Invoke-Git'), isTrue);
      expect(_gitCommandWord.hasMatch('Invoke-Legit'), isFalse);
      expect(RegExp('^$_gitName\$').hasMatch('gitAt'), isTrue);
      expect(RegExp('^$_gitName\$').hasMatch('digits'), isFalse);
    });

    test('包装调用点按形参表绑定实参：可选位置参数、默认值、关键字传参照样追到', () {
      // 复审实测的漏网（m1 / m2 / m3）与它们的同类：外层名字不带 git 的转发，经
      // 可选位置参数 / 默认值 / 关键字传参调用 git 包装，必须红。
      for (final String src in <String>[
        // m1：Dart 可选位置参数，调用点用默认值。
        "Future<ProcessResult> gitAt(List<String> args, [String dir = '.']) =>\n"
            "    Process.run('git', args, workingDirectory: dir);\n"
            'Future<ProcessResult> zz(List<String> a) => gitAt(a);',
        // m2：Python 带默认值的形参。
        'def _run_git(args, repo_root="."):\n'
            '    return subprocess.run(["git"] + args, cwd=repo_root)\n\n\n'
            'def zz(a):\n    return _run_git(a)',
        // m3：Python 关键字传参。
        'def _run_git(args, repo_root):\n'
            '    return subprocess.run(["git"] + args, cwd=repo_root)\n\n\n'
            'def zz(a):\n    return _run_git(args=a, repo_root=".")',
        'def _run_git(args, repo_root):\n'
            '    return subprocess.run(["git"] + args, cwd=repo_root)\n\n\n'
            'def zz(a):\n    return _run_git(repo_root=".", args=a)',
        // Python `**kw`：被转发的形参从 `**kw` 里来，看不出是什么。
        'def _run_git(args, repo_root="."):\n'
            '    return subprocess.run(["git"] + args, cwd=repo_root)\n\n\n'
            'def run_git_kw(**kw):\n    return _run_git(**kw)',
        // Dart 命名参数被转发、调用点传的是变量。
        'Future<ProcessResult> git({required List<String> args}) =>\n'
            "    Process.run('git', args);\n"
            'void zz(List<String> a) => git(args: a);',
        // 被转发的形参没传，git 收到的是定义里的默认值。
        "ProcessResult git([List<String> args = const <String>['config', "
            "'merge.z.driver', 'dart z']]) => Process.runSync('git', args);\n"
            'void main() { git(); }',
        'def _git(args=["config", "merge.z.driver", "dart z"]):\n'
            '    return subprocess.run(["git"] + args)\n\n\nprint(_git())',
        // 绑不上：位置实参比形参多、命名实参没有对应形参、必传的没传。
        "ProcessResult git(List<String> args) => Process.runSync('git', args);\n"
            "void main() { git(<String>['status'], extra); }",
        "ProcessResult git(List<String> args) => Process.runSync('git', args);\n"
            "void main() { git(<String>['status'], foo: 1); }",
        'ProcessResult git(String d, List<String> args) =>\n'
            "    Process.runSync('git', <String>['-C', d, ...args]);\n"
            "void main() { git('.'); }",
        'def _run_git(args, repo_root):\n'
            '    return subprocess.run(["git"] + args, cwd=repo_root)\n\n\n'
            'print(_run_git(["status"], ".", cwd="x"))',
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
      // 复审的端到端注入：只有外层 zz 那一处红（报的是 zz 名字不带 git）。
      final List<String> injected = problemsOf(
        "Future<ProcessResult> gitAt(List<String> args, [String dir = '.']) =>\n"
        "    Process.run('git', args, workingDirectory: dir);\n"
        'Future<ProcessResult> zz(List<String> a) => gitAt(a);\n'
        "void main() {\n  zz(<String>['config', 'merge.z.driver', "
        "'dart fushi/tool/z.dart %O %A %B']);\n}",
      );
      expect(injected, hasLength(1), reason: '$injected');
      expect(injected.single, contains('函数 zz'));
      for (final String src in <String>[
        "Future<ProcessResult> gitAt(List<String> args, [String dir = '.']) =>\n"
            "    Process.run('git', args, workingDirectory: dir);\n"
            "void main() {\n  gitAt(<String>['status']);\n"
            "  gitAt(<String>['status'], '/tmp');\n}",
        'def _run_git(args, repo_root="."):\n'
            '    return subprocess.run(["git"] + args, cwd=repo_root)\n\n\n'
            'print(_run_git(["status"]))\n'
            'print(_run_git(repo_root="x", args=["log", "-1"]))',
        'Future<ProcessResult> git({required List<String> args}) =>\n'
            "    Process.run('git', args);\n"
            "void main() { git(args: <String>['status']); }",
        // 名字带 git 的外层包装按关键字把自己的形参转进去：外层的调用点再按
        // 同一条规则判。
        'def _run_git(args, repo_root="."):\n'
            '    return subprocess.run(["git"] + args, cwd=repo_root)\n\n\n'
            'def git_status(args, repo_root="."):\n'
            '    return _run_git(args=args, repo_root=repo_root)\n\n\n'
            'print(git_status(["status"]))',
        // 签名带 `**kw`：认不得的关键字实参收进 kw，不影响被转发的形参。
        'def _run_git(args, **kw):\n'
            '    return subprocess.run(["git"] + args, **kw)\n\n\n'
            'print(_run_git(["status"], cwd="."))',
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
      }
      // 外层名字带 git、按关键字转发，调用点传变量：照样追到外层调用点。
      expect(
        problemsOf(
          'def _run_git(args, repo_root="."):\n'
          '    return subprocess.run(["git"] + args, cwd=repo_root)\n\n\n'
          'def git_status(args):\n    return _run_git(args=args)\n\n\n'
          'def zz(a):\n    return git_status(a)',
        ),
        isNotEmpty,
      );
    });

    test('包装名的每一次出现只认直接调用：.call / 泛型实参照样绑定，别的形态判红', () {
      const String gitAt =
          'Future<ProcessResult> gitAt(List<String> args) =>\n'
          "    Process.run('git', args);\n";
      const String runGit =
          'def _run_git(args):\n'
          '    return subprocess.run(["git"] + args)\n\n\n';
      // 复审实测的漏网：外层转发经 `.call(`、泛型实参、JS `.apply(` 调用 git
      // 包装，再把合并驱动写进去。
      for (final String src in <String>[
        '${gitAt}Future<ProcessResult> zz(List<String> a) => gitAt.call(a);\n'
            "void main() { zz(<String>['config', 'merge.z.driver', 'dart z']); }",
        'Future<ProcessResult> gitAt<T>(List<String> args) =>\n'
            "    Process.run('git', args);\n"
            'Future<ProcessResult> zz(List<String> a) => gitAt<int>(a);\n'
            "void main() { zz(<String>['config', 'merge.z.driver', 'dart z']); }",
        'function runGit(args, cwd) {\n'
            "  return spawnSync('git', args, { cwd });\n}\n"
            'function zz(a) { return runGit.apply(null, [a]); }\n'
            "zz(['config', 'merge.z.driver', 'dart z']);",
        // 同类：`?.call(`、`.bind(`、`Function.apply`、`functools.partial`、
        // 放进集合 / 三元表达式、`import … as` 改名、字符串插值里的调用。
        '${gitAt}void zz(List<String> a) => gitAt?.call(a);',
        "function runGit(args) { return spawnSync('git', args); }\n"
            'const run = runGit.bind(null);',
        '${gitAt}void main() { Function.apply(gitAt, <Object>[]); }',
        '${runGit}run = functools.partial(_run_git)',
        '${gitAt}final List<Object> fs = <Object>[gitAt];',
        '${gitAt}Object pick(bool c) => c ? gitAt : print;',
        '${gitAt}String zz(List<String> a) => "\${gitAt(a)}";',
        '${runGit}def zz(a):\n    return f"{_run_git(a)}"',
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
      final GitWrappers lib = scanGitConfigRegistrations(
        'def run_git(args):\n    return subprocess.run(["git"] + args)',
      ).wrappers;
      expect(
        scanGitConfigRegistrations(
          'from tool.helpers import run_git as rg\n'
          "rg(['config', 'merge.z.driver', 'dart z'])",
          imported: lib,
        ).problems,
        isNotEmpty,
      );
      // 认得出的调用照样按绑定规则判；名字出现在注释、文档串、多行字符串、
      // 插值里的引号里、import、实参标签上，说的不是包装这个值。
      for (final String src in <String>[
        "${gitAt}void main() { gitAt.call(<String>['status']); }",
        'Future<ProcessResult> gitAt<T>(List<String> args) =>\n'
            "    Process.run('git', args);\n"
            "void main() { gitAt<int>(<String>['status']); }",
        'def git(*args):\n    return subprocess.run(["git", *args])\n\n\n'
            'def main():\n'
            '    """Runs git status (see git(1)); git is the wrapper.\n\n'
            '    run = git\n    """\n'
            '    git("status")  # git(x) here\n',
        '$gitAt// final run = gitAt;\n'
            "void main() {\n  const String s = '''\nfinal run = gitAt;\n''';\n"
            "  print('\${Process.runSync('git', <String>['status']).stdout}"
            " gitAt');\n"
            '  configure(gitAt: true);\n}',
        // PowerShell：定义不带实参表，调用是命令词（由 shell 扫描按 git 命令扫）。
        'function Invoke-Git {\n'
            '    param([string[]]\$Arguments)\n    & git @Arguments\n}\n'
            "Invoke-Git @('status')",
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
      }
      // Rust：`.args(变量)` 是转发（按同一条规则判），`.arg(…)` 链拼不出参数表。
      for (final String src in <String>[
        'fn zz(a: &[&str]) {\n'
            '    Command::new("git").current_dir(".").args(a).status();\n}',
        'fn run_git(args: &[&str]) {\n'
            '    Command::new("git").args(args).status();\n}\n'
            'fn zz(a: &[&str]) { run_git(a); }',
        'fn git_cfg(k: &str) {\n'
            '    Command::new("git").arg("config").arg(k).status();\n}',
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
      expect(
        problemsOf(
          'fn git_in(dir: &str, args: &[&str]) {\n'
          '    Command::new("git").current_dir(dir).args(args).status();\n}\n'
          'fn main() {\n    git_in(".", &["status"]);\n'
          '    git_in(".", &vec!["log", "-1"]);\n}',
        ),
        isEmpty,
      );
      // 每种认得出的调用形态里，绑到被转发形参上的参数表都按 git 顶层读：里面的
      // config / -c 照样登记（判红），干净不是因为没人读。
      const String cfg = "'config', 'alias.x', '!dart x'";
      const String gitN =
          'Future<ProcessResult> gitN({required String dir, '
          'required List<String> args}) =>\n'
          "    Process.run('git', args, workingDirectory: dir);\n";
      const String gitRun =
          'fn git_run(args: &[&str]) {\n'
          '    Command::new("git").args(args).status();\n}\n';
      for (final String src in <String>[
        '${gitAt}void main() { gitAt.call(<String>[$cfg]); }',
        '${gitAt}void main() { gitAt?.call(<String>[$cfg]); }',
        'Future<ProcessResult> gitAt<T>(List<String> args) =>\n'
            "    Process.run('git', args);\n"
            'void main() { gitAt<int>(<String>[$cfg]); }',
        "${gitN}void main() { gitN(dir: '.', args: <String>[$cfg]); }",
        "${gitN}void main() { gitN.call(args: [$cfg], dir: '.'); }",
        '${runGit}_run_git(args=[$cfg])',
        'def run_git(cwd, args):\n'
            '    return subprocess.run(["git"] + args, cwd=cwd)\n\n\n'
            "run_git(cwd='.', args=[$cfg])",
        '${gitRun}fn main() { git_run(&[$cfg]); }',
        '${gitRun}fn main() { git_run(vec![$cfg]); }',
        '${gitRun}fn main() { git_run(&vec![$cfg]); }',
        'Future<ProcessResult> gitAt3(String a, String b, List<String> args) =>'
            "\n    Process.run('git', args);\n"
            "void main() { gitAt3('x', 'y', <String>[$cfg]); }",
        // 变参包装：git 的顶层从第一个变参实参起，前面隔着全局选项照样读到。
        'def git(*args):\n    return subprocess.run(["git", *args])\n\n\n'
            "git('-C', 'd', $cfg)",
        "${gitAt}void main() { gitAt.call(<String>['-c', 'alias.x=!dart x', "
            "'status']); }",
        // 插值字符串里的括号不挡住往回找参数表的开括号。
        "void main() { Process.runSync('git', <String>['--git-dir=\${d}', "
            '$cfg]); }',
      ]) {
        expect(
          commandsOf(src),
          containsPair('alias.x', '!dart x'),
          reason: src,
        );
      }
      // 绑到的参数表里的展开 / 子命令变量同样按转发判（所在函数不是包装就红）。
      for (final String src in <String>[
        '${gitAt}void zz(List<String> a) { gitAt.call(<String>[...a]); }',
        '${gitAt}void zz(String s) { gitAt<int>(<String>[s, "k", "v"]); }',
        '${gitRun}fn zz(s: &str) { git_run(&[s, "k", "v"]); }',
        "void zz(String d, List<String> a) { Process.runSync('git', "
            "<String>['--git-dir=\${d}', ...a]); }",
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
      for (final String src in <String>[
        'from tool.helpers import run_git\n'
            "run_git(['status'])",
        'from tool.helpers import (\n    other,\n    run_git,\n)\n'
            "run_git(['status'])",
      ]) {
        expect(
          scanGitConfigRegistrations(src, imported: lib).problems,
          isEmpty,
          reason: src,
        );
      }
    });

    test('子命令位置上的变量按转发判：包装调用点必须传子命令字面量', () {
      const String gitPaths =
          'def git_paths(sub, *args, ok=(0,)):\n'
          '    return subprocess.run(["git", sub, "-z", *args])\n\n\n';
      for (final String src in <String>[
        // 子命令词之后的实参是子命令的参数，不在 git 顶层，变量照常放行。
        '${gitPaths}def ignored(c):\n'
            '    return git_paths("ls-tree", c, "--", ".gitignore")',
        '${gitPaths}def prefilter(args):\n'
            '    return git_paths("grep", *args, ok=(0, 1))',
        // 测试里写在字符串里的参数表不是调用。
        "expect(src, contains(\"['git', sub, '-z', *args]\"));",
        // ProcessStartInfo 的参数串按 shell 命令行扫：子命令是字面量。
        "\$psi.FileName = 'git'\n"
            '\$psi.Arguments = "-C `"\$Worktree`" cat-file blob `"\$Spec`""',
      ]) {
        expect(problemsOf(src), isEmpty, reason: src);
      }
      for (final String src in <String>[
        // 子命令词来自调用方的变量 / 选项 / 局部变量。
        '${gitPaths}def zz(s):\n    return git_paths(s, "x")',
        '${gitPaths}print(git_paths("-c", "alias.x=!dart x", "status"))',
        '${gitPaths}def zz():\n    return git_paths(*pick())',
        'void main() {\n  final String sub = pick();\n'
            "  Process.runSync('git', <String>[sub, 'k', 'v']);\n}",
        "& git @(\$sub, 'k', 'v')",
        // ProcessStartInfo：参数不是字面量、子命令是变量。
        "\$psi.FileName = 'git'\n\$psi.Arguments = \$argLine",
        "\$psi.FileName = 'git.exe'\n\$psi.Arguments = \"\$sub k v\"",
      ]) {
        expect(problemsOf(src), isNotEmpty, reason: src);
      }
      // 子命令字面量是 config：照常按参数表登记（与直接调用同一条路径）。
      expect(
        commandsOf(
          '${gitPaths}git_paths("config", "merge.x.driver", "dart x")',
        ),
        <String, String>{'merge.x.driver': 'dart x'},
      );
      expect(
        commandsOf(
          "\$psi.FileName = 'git'\n"
          "\$psi.Arguments = 'config merge.x.driver dart'",
        ),
        <String, String>{'merge.x.driver': 'dart'},
      );
    });

    test('名字带 git 的 shell / PowerShell 包装，调用点按参数扫', () {
      for (final String src in <String>[
        'run_git config merge.x.driver "dart fushi/tool/x.dart %O %A %B"',
        "Invoke-Git 'config' 'merge.x.driver' 'dart fushi/tool/x.dart %O %A %B'",
        "& Invoke-Git @('config', 'merge.x.driver', "
            "'dart fushi/tool/x.dart %O %A %B')",
      ]) {
        expect(commandsOf(src), <String, String>{
          'merge.x.driver': 'dart fushi/tool/x.dart %O %A %B',
        }, reason: src);
      }
    });

    test('别的文件推出来的公共包装：调用点同样按转发位置判，本文件的同名定义遮住它', () {
      final GitWrappers lib = scanGitConfigRegistrations(
        'Future<ProcessResult> runGit(List<String> args) =>\n'
        "    Process.run('git', args);",
      ).wrappers;
      expect(lib.keys, <String>['runGit']);
      expect(lib['runGit']!.single.param, 'args');
      List<String> problemsWith(String src) =>
          scanGitConfigRegistrations(src, imported: lib).problems;
      expect(problemsWith('void zz(List<String> a) => runGit(a);'), isNotEmpty);
      expect(
        problemsWith("void main() { runGit(<String>['status']); }"),
        isEmpty,
      );
      expect(
        problemsWith(
          'Future<void> runGit(String x) async {}\n'
          'void zz(String a) => runGit(a);',
        ),
        isEmpty,
      );
    });

    test('公共包装只追到 import 了定义文件的地方', () {
      for (final (String src, String rel, String from, bool want)
          in <(String, String, String, bool)>[
            (
              "import '../test_flow/dist_snapshot.dart';",
              'fushi/tool/sched/sched_dist_job.dart',
              'fushi/tool/test_flow/dist_snapshot.dart',
              true,
            ),
            (
              "import 'package:fushi_lints/src/gate/base_ledger.dart';",
              'packages/fushi_lints/tool/gate.dart',
              'packages/fushi_lints/lib/src/gate/base_ledger.dart',
              true,
            ),
            (
              "import 'other_dist_snapshot.dart';",
              'a.dart',
              'fushi/tool/test_flow/dist_snapshot.dart',
              false,
            ),
            (
              'from symdb import git',
              'tool/symindex/build.py',
              'tool/symindex/symdb.py',
              true,
            ),
            (
              'import tool.symindex.symdb as s',
              'x.py',
              'tool/symindex/symdb.py',
              true,
            ),
            (
              'git = Git(".")',
              'tool/gen_debug_pulse.py',
              'tool/symindex/symdb.py',
              false,
            ),
            // `from . import symdb` 导入的是模块本身。
            (
              'from . import symdb',
              'tool/symindex/build.py',
              'tool/symindex/symdb.py',
              true,
            ),
            // JS / TS：import / require 指向的文件名。
            (
              "import { runGit } from './shell_segments.mjs';",
              'tool/claude_hooks/a.mjs',
              'tool/claude_hooks/shell_segments.mjs',
              true,
            ),
            (
              "const { runGit } = require('../lib/git_util');",
              'tool/x.cjs',
              'tool/lib/git_util.js',
              true,
            ),
            (
              "import { runGit } from './other.mjs';",
              'tool/claude_hooks/a.mjs',
              'tool/claude_hooks/shell_segments.mjs',
              false,
            ),
            // Rust：`use` / `mod` 路径与代码里 `段::` 形式的路径限定。
            (
              'use crate::git_util::run_git;',
              'native/x/src/main.rs',
              'native/x/src/git_util.rs',
              true,
            ),
            (
              'fn f() { archive::run_git(&["status"]); }',
              'native/x/src/crypto.rs',
              'native/x/src/archive.rs',
              true,
            ),
            (
              'mod git_util;',
              'native/x/src/lib.rs',
              'native/x/src/git_util/mod.rs',
              true,
            ),
          ]) {
        expect(
          _importKeys(src, rel).contains(_fileKey(from)),
          want,
          reason: '$rel <- $from',
        );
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
        '\$commonDir = (& git rev-parse --git-common-dir).Trim()\n'
            "Copy-Item x (Join-Path \$commonDir 'hooks/post-merge')",
        "final String gitDir = run(<String>['rev-parse', '--absolute-git-dir']);\n"
            "File(p.join(gitDir, 'hooks', 'post-merge')).writeAsStringSync(x);",
        'common=\$(git rev-parse --git-common-dir)\nd="\$common"\n'
            'cp x "\$d/hooks/post-merge"',
        "File(p.join(gitDir, 'config')).writeAsStringSync(x);",
        r'Add-Content (Join-Path $gitDir "config") x',
      ]) {
        expect(findGitDirWrites(src), isNotEmpty, reason: src);
      }
      for (final String src in <String>[
        '# git rev-parse --git-path hooks',
        "expect(installer, contains('--git-path hooks'));",
        "git(<String>['rev-parse', '--git-path', 'logs/HEAD']);",
        r'common=$(git rev-parse --git-common-dir); echo "$common/info"',
        'git config merge.x.name y\ngit rev-parse --git-dir',
        "Process.run('git', <String>['config', 'user.name', 'x']);",
        'subprocess.run(["git", "config", "user.name", "x"])',
        'd=\$(git rev-parse --git-dir)\nls .dart_tool/hooks_runner/shared',
        // 不取 git 目录的文件里出现 hooks 路径段（如 Claude 钩子目录）不算。
        'cp x .claude/hooks/y.mjs',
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

  test('PowerShell 路径类命令是封闭登记：只减不增、每条有理由', () {
    expect(
      _psPathCommands.length,
      _psPathCommandCeiling,
      reason:
          '_psPathCommands 有 ${_psPathCommands.length} 条，上限 '
          '_psPathCommandCeiling = $_psPathCommandCeiling：删了登记就把上限调到现状；'
          '新增要经集成方同意，同一 PR 调高上限并写理由（优先改调用方的写法）',
    );
    _psPathCommands.forEach((String name, String why) {
      expect(name, name.toLowerCase(), reason: '$name 要写成小写');
      expect(why.trim(), isNotEmpty, reason: '$name 没写登记理由');
    });
  });

  test('能收整条 git 命令行的包装是封闭登记：只减不增、每条有理由、文件都在扫描面里', () {
    final int entries = _gitCommandLineWrappers.values.fold(
      0,
      (int n, Map<String, String> byName) => n + byName.length,
    );
    expect(
      entries,
      _gitCommandLineWrapperCeiling,
      reason:
          '_gitCommandLineWrappers 有 $entries 条，上限 _gitCommandLineWrapperCeiling = '
          '$_gitCommandLineWrapperCeiling：删了登记就把上限调到现状；新增要同一 PR 调高'
          '上限并写理由（优先直接写成起进程 API 的实参，不登记）',
    );
    final Set<String> surface = _scanSurface(repoRoot.path).toSet();
    _gitCommandLineWrappers.forEach((String rel, Map<String, String> byName) {
      expect(surface, contains(rel), reason: '登记的文件 $rel 不在扫描面里');
      expect(
        rel.endsWith('.dart'),
        isTrue,
        reason: '登记的文件 $rel 不是 Dart 源码：登记表只收 Dart 顶层函数',
      );
      byName.forEach((String name, String why) {
        expect(why.trim(), isNotEmpty, reason: '$rel 的 $name 没写登记理由');
      });
    });
  });

  test(
    '登记面：git 能跑的入口都在 tool/git_hooks/ 下，且都在实跑场景里',
    () async {
      final GitConfigVerdict scan = await registeredGitCommands();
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
      for (final String key in <String>['merge.fushi-bugs-index.driver']) {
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
    },
    // 本测试先触发整仓登记面扫描（[registeredGitCommands]，空闲机十几秒的计算），
    // 默认 30 s 的预算按的是普通单测；分片满载的机器上它会超。按工作量给预算，
    // 与下面同样要读这份扫描的实跑测试一致。
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    '实跑：linked worktree 里 checkout / merge / 合并驱动起的 Dart 都看不到 GIT_DIR',
    () async {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'git_entry_env_',
      );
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
      final ProcessResult chmod = Process.runSync(shExecutable, <String>[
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

      // 仓库布局的最小复制：真 tool/git_hooks/ 下的全部文件（入口 .sh 与它们调的
      // secret_guard.py 等），Dart 工具只占位（探针替它们跑）。
      final String main = '$root/main';
      for (final FileSystemEntity f in Directory(
        '${repoRoot.path}/tool/git_hooks',
      ).listSync()) {
        if (f is File) {
          File('$main/tool/git_hooks/${f.uri.pathSegments.last}')
            ..createSync(recursive: true)
            ..writeAsStringSync(f.readAsStringSync().replaceAll('\r\n', '\n'));
        }
      }
      for (final String rel in <String>[
        'fushi/tool/gen_i18n.dart',
        'fushi/tool/patched_pub.dart',
        'tool/bug.dart',
      ]) {
        File('$main/$rel')
          ..createSync(recursive: true)
          ..writeAsStringSync('void main() {}\n');
      }
      File(
        '$main/.gitattributes',
      ).writeAsStringSync('*.bugs merge=fushi-bugs-index\n');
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
      String legacyCall(String hook) =>
          '  sh "\$_fushi_gen_i18n" $hook "\$@"\n';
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
        final ProcessResult r = Process.runSync(shExecutable, <String>[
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
      final Map<String, String> registered =
          (await registeredGitCommands()).commands;
      for (final String key in <String>['merge.fushi-bugs-index.driver']) {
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

      // ③ 合并：两边改同一行 b.bugs，按行必冲突——合并驱动走；合并完 post-merge。
      File('$wt/b.bugs').writeAsStringSync('ours\n');
      ok(wt, <String>['commit', '-q', '-am', 'ours']);
      expectClean(
        'merge（合并驱动 + post-merge）',
        run(
          'merge',
          () => ok(wt, <String>['merge', '--no-ff', '--no-edit', 'theirs']),
        ),
        <String>{'bug.dart', 'patched_pub.dart', 'gen_i18n.dart'},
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

      // ⑤ linked worktree 里提交：pre-commit 的密钥守卫（secret_guard.sh → Python）
      // 确实跑了，且没起任何 Dart / Flutter（探针一条都没记）。
      ok(wt, <String>['checkout', '-q', 'work']);
      File('$wt/c.txt').writeAsStringSync('c\n');
      ok(wt, <String>['add', 'c.txt']);
      final File record = File(log);
      if (record.existsSync()) record.deleteSync();
      final ProcessResult commit = git(wt, <String>['commit', '-q', '-m', 'c']);
      expect(
        commit.exitCode,
        0,
        reason: 'git commit: ${commit.stdout}${commit.stderr}',
      );
      expect(
        '${commit.stdout}${commit.stderr}',
        contains('secret guard (staged)'),
        reason: 'pre-commit 的密钥守卫没跑，场景测不到它',
      );
      expect(
        record.existsSync() ? record.readAsStringSync().trim() : '',
        isEmpty,
        reason: 'pre-commit 的密钥守卫起了 Dart / Flutter（会带着 GIT_DIR 碰共用 SDK）',
      );

      // ⑥ 提交动了 fushi/tool 下的 Dart 文件：同一个钩子再起 SDK 自带的 dart 核对
      // 排版，不带 git 的变量。
      File('$wt/pubspec.yaml').writeAsStringSync('name: t\n');
      File(
        '$wt/tool/dart_format.sh',
      ).writeAsStringSync(read('tool/dart_format.sh'));
      ok(wt, <String>['add', 'pubspec.yaml', 'tool/dart_format.sh']);
      ok(wt, <String>['commit', '-q', '-m', 'format']);
      File('$wt/fushi/tool/new.dart').writeAsStringSync('void main() {}\n');
      ok(wt, <String>['add', 'fushi/tool/new.dart']);
      ok(wt, <String>['commit', '-q', '-m', 'tool']);
      final List<List<String>> checked = <List<String>>[
        if (record.existsSync())
          for (final String l in record.readAsLinesSync())
            if (l.trim().isNotEmpty) l.split(' '),
      ];
      expect(checked, <List<String>>[
        <String>[bundledDart, 'format', '<unset>'],
      ], reason: '排版的核对没起，或带着 git 的变量、经启动脚本起了 Dart');
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

/// 扫全部受跟踪文件：git 会执行的写入 → 命令，外加认不出来 / 不许的写法。
/// 只经 [_RegistrationScan] 在后台 isolate 里调（见 main 里的 `registeredGitCommands`）。
GitConfigVerdict scanRegisteredGitCommands(String repoRoot) {
  final GitConfigVerdict all = GitConfigVerdict();
  final Map<String, String> texts = <String, String>{};
  for (final String rel in _scanSurface(repoRoot)) {
    final String? text = _readText(File('$repoRoot/$rel'));
    if (text != null) texts[rel] = text;
  }
  // 转发包装跨文件：一个文件里推出来的公共包装（名字不带 `_` 前缀），在 import
  // 了那个文件的地方（[_importKeys]）调用点同样要按转发位置读（只按名字，多读
  // 只会多红）；包装又会在别处推出新的包装。先各自扫一遍，再只重扫 import 了
  // 「包装有变化的文件」的文件，推到不再变为止。整条 git 命令行只许交给本文件
  // 登记过的包装（[_gitCommandLineWrappers]），import 进来的不算。
  final Map<String, Set<String>> importsOf = <String, Set<String>>{
    for (final MapEntry<String, String> e in texts.entries)
      e.key: _importKeys(e.value, e.key),
  };
  final Map<String, GitConfigScan> scans = <String, GitConfigScan>{
    for (final MapEntry<String, String> e in texts.entries)
      e.key: scanGitConfigRegistrations(
        e.value,
        path: e.key,
        registered: _registeredIn(e.key),
      ),
  };
  GitWrappers publicOf(String rel) => <String, Set<GitForward>>{
    for (final MapEntry<String, Set<GitForward>> w
        in scans[rel]!.wrappers.entries)
      if (!w.key.startsWith('_')) w.key: <GitForward>{...w.value},
  };
  String signature(GitWrappers w) => (<String>[
    for (final MapEntry<String, Set<GitForward>> e in w.entries)
      for (final GitForward f in e.value) '${e.key}:$f',
  ]..sort()).join(' ');
  final Map<String, GitWrappers> shared = <String, GitWrappers>{
    for (final String rel in texts.keys) rel: publicOf(rel),
  }..removeWhere((String _, GitWrappers w) => w.isEmpty);
  Set<String> changed = <String>{...shared.keys};
  while (changed.isNotEmpty) {
    final Set<String> keys = changed.map(_fileKey).toSet();
    final Set<String> next = <String>{};
    for (final MapEntry<String, String> e in texts.entries) {
      if (!importsOf[e.key]!.any(keys.contains)) continue;
      final GitWrappers imported = <String, Set<GitForward>>{};
      shared.forEach((String from, GitWrappers ws) {
        if (from == e.key || !importsOf[e.key]!.contains(_fileKey(from))) {
          return;
        }
        ws.forEach(
          (String name, Set<GitForward> f) =>
              imported.putIfAbsent(name, () => <GitForward>{}).addAll(f),
        );
      });
      scans[e.key] = scanGitConfigRegistrations(
        e.value,
        imported: imported,
        path: e.key,
        registered: _registeredIn(e.key),
      );
      final GitWrappers now = publicOf(e.key);
      if (signature(now) !=
          signature(shared[e.key] ?? const <String, Set<GitForward>>{})) {
        shared[e.key] = now;
        next.add(e.key);
      }
    }
    changed = next;
  }
  for (final MapEntry<String, String> e in texts.entries) {
    final String rel = e.key;
    final String text = e.value;
    all.scannedFiles.add(rel);
    final GitConfigVerdict one = judgeGitConfigWrites(
      scans[rel]!,
      reviewed: _reviewedNonCommandWrites[rel] ?? const <String, RegExp>{},
    );
    one.commands.forEach((String key, String value) {
      all.commands.putIfAbsent(key, () => value);
      all.sources.putIfAbsent(key, () => rel);
    });
    all.problems.addAll(one.problems.map((String p) => '$rel: $p'));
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

/// 在后台 isolate 里跑 [scanRegisteredGitCommands]：只带仓库根一个字符串过去
/// （绑定方法的接收者），不带 main 的闭包上下文。
final class _RegistrationScan {
  const _RegistrationScan(this.repoRoot);

  final String repoRoot;

  GitConfigVerdict call() => scanRegisteredGitCommands(repoRoot);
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
/// 都写在这里）。测试、日志、假执行器（`FakeRunner`）也在扫描面里，按同一套规则
/// 判：整条 git 命令行（以 git 打头的表）交给不起进程的调用就红，宁可多红。合法
/// 的写法是把程序名和参数表分开——测试断言写成
/// `expect(call.executable, 'git'); expect(call.args, <String>['config', …]);`，
/// 不写 `expect(calls.single, <String>['git', 'config', …])`；假执行器记录
/// `(executable, args)` 两段，不记拼好的整条命令行。不要为了绿去放宽这里的判据。
List<String> _scanSurface(String repoRoot) {
  final ProcessResult r = Process.runSync(
    'git',
    <String>['ls-files', '-z'],
    workingDirectory: repoRoot,
    stdoutEncoding: utf8,
  );
  // 在后台 isolate 里跑（[_RegistrationScan]），那里没有测试上下文，不能 expect。
  if (r.exitCode != 0) throw StateError('git ls-files 失败：${r.stderr}');
  final List<String> files = (r.stdout as String)
      .split('\u0000')
      .where((String p) => p.isNotEmpty)
      .where((String p) => !p.startsWith('docs/') && _scriptFile.hasMatch(p))
      .where((String p) => p != 'fushi/test/tools/git_entry_env_test.dart')
      .toList();
  if (files.isEmpty) throw StateError('git ls-files 没列出任何文件，扫描面为空');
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
      // 临时仓库里的过滤器：测试自己写的 smudge.sh 只 echo / wc / cat，写到第三个文件后
      // 失败，用来造「git 写到一半」；不碰 Dart。
      'fushi/test/tools/git_transfer_test.dart': <String, RegExp>{
        'filter.f.smudge': RegExp(r'^sh \$\{smudge\.path\}$'),
        'filter.f.clean': RegExp(r'^cat$'),
        'filter.f.required': RegExp(r'^true$'),
      },
      // 临时仓库里的别名：只睡不做事，造一条「到时限还没跑完的 git」；不碰 Dart。
      'fushi/test/tools/git_objects_test.dart': <String, RegExp>{
        'alias.hang': RegExp(r'^!sleep \d+$'),
      },
      // 临时仓库里的信箱与过滤器：写一个标记文件、等到另一个出现再照常做，用来造
      // 「取到一半、加到一半」；不碰 Dart。
      'fushi/test/tools/sched_cloud_test.dart': <String, RegExp>{
        'remote.origin.uploadpack': RegExp(
          r'^f\(\) \{ touch "\$1/\.\./fetch\.at"; while \[ ! -e '
          r'"\$1/\.\./fetch\.go" \]; do sleep 0\.1; done; '
          r'git-upload-pack "\$@"; \}; f$',
        ),
        'filter.slow.clean': RegExp(
          r'^touch \.\./add\.at; while \[ ! -e \.\./add\.go \]; '
          r'do sleep 0\.1; done; cat$',
        ),
      },
      // 临时仓库夹具：驱动注册成 `sh "$entry" %O %A %B`，`entry` 是本仓
      // tool/git_hooks/bugs_index_merge_driver.sh 的绝对路径——经的正是本文件
      // 实跑场景覆盖的入口脚本，只是路径换成绝对路径。
      'fushi/test/tools/bug_index_merge_test.dart': <String, RegExp>{
        'merge.fushi-bugs-index.driver': RegExp(r'^sh "\$entry" %O %A %B$'),
      },
    };

/// 能直接收下整条 git 命令行（以 git 打头的参数表、git 程序字面量开头的变参表、
/// 名字带 git 的调用收到的 git 程序字面量）的包装：文件路径 → 函数名 → 理由（为什么
/// 不能直接写成起进程 API 的实参）。起进程入口（[_GitLaunch.process]）之外只有这里
/// 登记的能收。登记的是文件里的顶层函数：守卫逐条核实（[_registeredWrapperDefects]）
/// 本文件里这个名字的每个定义都是顶格写的顶层定义（没有同名的方法 / 局部函数 /
/// 闭包绑定），都把收到的表原样交给起进程入口、不另用它（不存、不返回、不交给别的
/// 调用 / 包装、不经反射取形参），名字只出现在定义与直接调用上，核实失败即红；调用点
/// 只认本文件里不带接收者的直接调用（[_plainCall]）。不推调用点调到的是哪个定义：
/// 同名的只有这一个顶层函数，没有别的可调。
///
/// 封闭、只减不增：条数等于 [_gitCommandLineWrapperCeiling]。新增要在同一 PR 里
/// 同时调高上限并写明理由（审查看得见这两处改动）；删掉一条要把上限调低。2026-12-03
/// 盘全仓（PR #4848 第四轮）：没有一处把整条 git 命令行交给非起进程的调用，表为空。
const Map<String, Map<String, String>> _gitCommandLineWrappers =
    <String, Map<String, String>>{};

/// [_gitCommandLineWrappers] 的条数上限（= 现有条数）。
const int _gitCommandLineWrapperCeiling = 0;

/// [rel] 里登记过的包装名（[_gitCommandLineWrappers]）。
Set<String> _registeredIn(String rel) =>
    (_gitCommandLineWrappers[rel] ?? const <String, String>{}).keys.toSet();

/// 名字带 git 的函数 / 命令（`_git`、`runGit`、`self.git`、`Invoke-Git`）：它的
/// 调用点按参数表扫（[_gitCallBeforeList]、[_gitVariadicCall]、
/// [_psGitBeforeArray]、shell 命令词 [_gitCommandWord]）。按 [_gitSegment] 认。
final RegExp _gitNamed = RegExp(_gitSegment);

/// 名字里自成一段的 git（[_gitName]、[_gitNamed]、[_gitCallName]、
/// [_gitCommandWord]、[_psGitBeforeArray]、[_gitArgsExpression] 与 Rust
/// `Command::new(变量)` 共用这一份）：前面是名字开头 / `_` / `-` / `.`（`git`、
/// `_git`、`run_git`、`Invoke-Git`），或小驼峰的大写 `Git`（`runGit`、
/// `GitCheckout`）；后面不接小写字母（`gitExe`、`git_store`、`GIT_DIR` 算）。
/// 单词里碰巧带这三个字母的（`digits`、`legit`、`github`、`gitignore`）不算；
/// 后面紧跟 `Hub` / `HUB` 的是 GitHub（`GitHub`、`kGitHubRepos`、`fetchGitHub`、
/// `GITHUB_TOKEN`），同样不算。
const String _gitSegment =
    r'(?:(?<![A-Za-z0-9])(?:git|Git|GIT)|(?<=[a-z0-9])(?:Git|GIT))'
    r'(?![a-z]|Hub|HUB)';

/// 一张形参表，按调用点怎么把实参绑上去的口径记：位置形参（含变参）、其中前几个
/// 必传、只能按名字传的形参（Dart 命名参数、Python 仅关键字参数）与其中必传的、
/// 有没有 Python `**kw`。
class _Sig {
  const _Sig(
    this.positional, {
    required this.required,
    this.variadicAt = -1,
    this.named = const <String>[],
    this.requiredNamed = const <String>{},
    this.kwargs = false,
  });

  static const _Sig none = _Sig(<String>[], required: 0);

  /// 位置形参名（去掉 Python 的 self / cls），变参在 [variadicAt]。
  final List<String> positional;

  /// 前 [required] 个位置形参必传；其余的有默认值（Dart `[…]`、`x = …`）。
  final int required;

  /// 变参（Python `*args`、JS `...args`）在 [positional] 里的位置，没有为 -1。
  final int variadicAt;

  /// 只能按名字传的形参：Dart `{…}` 里的、Python `*` / `*args` 之后的。
  final List<String> named;

  /// [named] 里必传的（Dart `required`、Python 没默认值的仅关键字参数）。
  final Set<String> requiredNamed;

  /// Python 的 `**kw`：认不得的关键字实参都收进去。
  final bool kwargs;

  /// 不含变参的位置形参个数。
  int get fixed => variadicAt >= 0 ? variadicAt : positional.length;

  @override
  String toString() =>
      '(${positional.join(', ')}; required $required; variadic $variadicAt; '
      'named ${named.join(', ')}; requiredNamed '
      '${(requiredNamed.toList()..sort()).join(', ')}; kwargs $kwargs)';
}

/// 一个函数 / 闭包：调用点上用的名字（匿名且没绑定名字时为 null）与形参表。
class _Fn {
  const _Fn(
    this.name,
    this.sig, {
    this.forwards = true,
    this.keywordable = false,
    this.bodyStart = -1,
    this.bodyEnd = -1,
  });

  /// 调用点上用的名字。
  final String? name;

  /// 形参表。
  final _Sig sig;

  /// [sig] 就是 [name] 的调用点传进来的实参。函数返回的匿名闭包是 false：
  /// 闭包的形参由拿到闭包的人传，不是外层函数的调用点。
  final bool forwards;

  /// 位置形参也能按关键字传（Python）。
  final bool keywordable;

  /// 函数体在源码里的区间 [bodyStart, bodyEnd)（不含形参表；PowerShell 不含开头的
  /// `param( … )` 块）。认不出为 -1：登记过的包装按核实不了处理（[_registeredWrapperDefects]）。
  final int bodyStart;

  /// 见 [bodyStart]。
  final int bodyEnd;

  /// 带上函数体区间；已经认出过的不覆盖（PowerShell 的 `param( … )` 由
  /// [_functionHeader] 先排除）。
  _Fn _withBody(int start, int end) => bodyStart >= 0 || end < 0
      ? this
      : _Fn(
          name,
          sig,
          forwards: forwards,
          keywordable: keywordable,
          bodyStart: start,
          bodyEnd: end,
        );
}

/// 不是函数名的关键字：`if (…) {`、`catch (e) {` 这类块的 `(` 前面的词。
const Set<String> _notFunctionNames = <String>{
  'if', 'for', 'foreach', 'while', 'switch', 'catch', 'on', 'return', //
  'assert', 'await', 'try', 'else', 'do', 'when', 'match', 'loop', 'with',
  'unsafe', 'synchronized', 'using', 'lock', 'throw', 'yield', 'in', 'is',
  'as', 'new', 'super', 'this', 'elif', 'except', 'sizeof', 'typeof',
};

/// [close] 处的 `)` 往回配对的 `(`，配不上返回 -1。
int _matchingOpen(String src, int close) {
  int depth = 0;
  for (int i = close; i >= 0; i--) {
    if (src[i] == ')') depth++;
    if (src[i] == '(') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// [open] 处的 `(` 往后配对的 `)`，配不上返回 -1。
int _matchingClose(String src, int open) {
  int depth = 0;
  for (int i = open; i < src.length; i++) {
    if (src[i] == '(') depth++;
    if (src[i] == ')') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// 按顶层分隔符拆，忽略括号内的分隔符和 Rust / C++ 的命名空间限定符。
List<String> _splitTopLevel(String text, {String separator = ','}) {
  final List<String> out = <String>[];
  int depth = 0;
  int s = 0;
  for (int i = 0; i < text.length; i++) {
    final String c = text[i];
    if ('([{<'.contains(c)) depth++;
    if (')]}>'.contains(c) && depth > 0) depth--;
    if (c == ':' &&
        (text.startsWith('::', i) || (i > 0 && text[i - 1] == ':'))) {
      continue;
    }
    if (c == separator && depth == 0) {
      out.add(text.substring(s, i));
      s = i + 1;
    }
  }
  out.add(text.substring(s));
  return out;
}

/// 去掉 `[…]`（PowerShell 的类型 / 特性标注），可嵌套。
String _stripBracketGroups(String s) {
  String prev;
  String cur = s;
  do {
    prev = cur;
    cur = cur.replaceAll(RegExp(r'\[[^\[\]]*\]'), '');
  } while (cur != prev);
  return cur;
}

/// 形参里的默认值 `=`（不是 `==`、`=>`、`<=` 这类运算符）。
final RegExp _defaultEquals = RegExp(r'(?<![=!<>])=(?![=>])');

/// 形参表文本 → 可绑定的形参表（[_Sig]）。认 Dart（`List<String> args`、
/// `[String dir = '.']` 可选位置参数、`{required bool binary}` 命名参数）、
/// Python（`repo: str`、`repo_root='.'`、`*args`、`*`、`**kw`、`self`）、
/// Rust（`args: &[&str]`）、JS（`...args`、`b = 1`）、PowerShell
/// （`[string[]]$Arguments`、`[string]$Dir = '.'`）。
_Sig _signature(String text) {
  final List<String> names = <String>[];
  final List<String> named = <String>[];
  final Set<String> requiredNamed = <String>{};
  int variadicAt = -1;
  int required = 0;
  bool optionalSeen = false;
  bool kwargs = false;
  // 只能按名字传的段：Dart `{…}`（必传要写 required）、Python `*` 之后（没默认值
  // 就必传）。
  bool dartNamed = false;
  bool pyKeywordOnly = false;
  bool dartOptional = false;
  final RegExp ident = RegExp(r'([A-Za-z_$][\w$]*)\s*$');
  void positional(String name, {required bool optional}) {
    names.add(name);
    if (optional || optionalSeen) {
      optionalSeen = true;
    } else {
      required++;
    }
  }

  // Dart 的 `{…}` / `[…]` 组整个是一段（[_splitTopLevel] 不拆括号里的逗号），
  // 拆开逐个认，并记下这一组是命名参数还是可选位置参数。
  final List<(String, String)> segs = <(String, String)>[];
  for (final String seg in _splitTopLevel(text)) {
    final String t = seg.trim();
    final bool group =
        t.length >= 2 &&
        ((t.startsWith('{') && t.endsWith('}')) ||
            (t.startsWith('[') && t.endsWith(']')));
    if (!group) {
      segs.add((t, ''));
      continue;
    }
    for (final String inner in _splitTopLevel(t.substring(1, t.length - 1))) {
      segs.add((inner.trim(), t[0]));
    }
  }
  for (final (String seg, String group) in segs) {
    String s = seg;
    final String bare = _stripBracketGroups(s);
    final RegExpMatch? ps = RegExp(r'^\s*\$(\w+)').firstMatch(bare);
    if (ps != null) {
      positional(ps.group(1)!, optional: _defaultEquals.hasMatch(bare));
      continue;
    }
    if (group == '{') dartNamed = true;
    if (group == '[') dartOptional = true;
    if (s.isEmpty || s == '/') continue;
    if (s.startsWith('**')) {
      kwargs = true;
      continue;
    }
    if (s == '*') {
      pyKeywordOnly = true;
      continue;
    }
    final bool variadic = s.startsWith('*') || s.startsWith('...');
    s = s.replaceFirst(RegExp(r'^(?:\*|\.\.\.)'), '').trim();
    final bool hasDefault = _defaultEquals.hasMatch(s);
    final bool requiredKeyword = RegExp(r'^required\s').hasMatch(s);
    // 先切掉默认值（`= const Duration(seconds: 30)` 里的冒号不是类型标注），
    // 再按 Python / Rust 的 `name: Type` 取名字。
    final String left = s.split(_defaultEquals).first;
    final String head = _splitTopLevel(left, separator: ':').first;
    final String? name = ident.firstMatch(head.trim())?.group(1);
    if (name == null) continue;
    if (dartNamed || pyKeywordOnly) {
      named.add(name);
      if (dartNamed ? requiredKeyword : !hasDefault) requiredNamed.add(name);
      continue;
    }
    if (variadic) {
      variadicAt = names.length;
      names.add(name);
      pyKeywordOnly = true;
      continue;
    }
    positional(name, optional: dartOptional || hasDefault);
  }
  if (names.isNotEmpty && (names.first == 'self' || names.first == 'cls')) {
    names.removeAt(0);
    if (required > 0) required--;
    if (variadicAt > 0) variadicAt--;
  }
  return _Sig(
    names,
    required: required,
    variadicAt: variadicAt,
    named: named,
    requiredNamed: requiredNamed,
    kwargs: kwargs,
  );
}

/// [b] 处的 `{`（[arrow] 时是 `=>` 的 `=`）前面是不是函数头：是就返回函数，
/// 不是（`if (…) {`、`else {`、类体、map 字面量）返回 null。
_Fn? _functionHeader(String src, int b, {required bool arrow}) {
  final int from = b < 400 ? 0 : b - 400;
  final String head = src.substring(from, b);
  if (!arrow) {
    // PowerShell / bash：`function Name {`、`function Name([T]$a) {`，形参也可以
    // 写在函数体开头的 `param( … )` 里。
    final RegExpMatch? fn = RegExp(
      r'(?:^|[\s;{}])(?:function|filter)\s+([\w-]+)\s*(?:\(([^()]*)\))?\s*$',
    ).firstMatch(head);
    if (fn != null) {
      String params = fn.group(2) ?? '';
      int bodyStart = b + 1;
      final Match? block = RegExp(
        r'\s*param\s*\(',
        caseSensitive: false,
      ).matchAsPrefix(src, b + 1);
      if (block != null) {
        final int close = _matchingClose(src, block.end - 1);
        if (close > 0) {
          params = src.substring(block.end, close);
          bodyStart = close + 1;
        }
      }
      final int end = _closeOf(src, b);
      return _Fn(
        fn.group(1),
        _signature(params),
        bodyStart: end < 0 ? -1 : bodyStart,
        bodyEnd: end,
      );
    }
  }
  String h = head.trimRight();
  h = h.replaceFirst(RegExp(r'(?:\basync\*?|\bsync\*)$'), '').trimRight();
  final RegExpMatch? getter = RegExp(
    r'(?:^|\s)get\s+([A-Za-z_$][\w$]*)$',
  ).firstMatch(h);
  if (getter != null) {
    return _Fn(getter.group(1), _Sig.none);
  }
  // Rust：`fn x(…) -> T {`。
  final RegExpMatch? ret = RegExp(r'\)\s*->[^{};()]*$').firstMatch(h);
  if (ret != null) h = h.substring(0, ret.start + 1);
  if (arrow && !h.endsWith(')')) {
    // JS 的单参数箭头函数 `args => …`。
    final RegExpMatch? one = RegExp(
      r'(?:^|[^\w$.])([A-Za-z_$][\w$]*)$',
    ).firstMatch(h);
    if (one == null || _notFunctionNames.contains(one.group(1))) return null;
    final int at = from + one.start + one.group(0)!.indexOf(one.group(1)!);
    return _closure(src, at, _Sig(<String>[one.group(1)!], required: 1));
  }
  if (!h.endsWith(')')) return null;
  final int open = _matchingOpen(src, from + h.length - 1);
  if (open < 0) return null;
  final _Sig ps = _signature(src.substring(open + 1, from + h.length - 1));
  String before = src.substring(open < 300 ? 0 : open - 300, open).trimRight();
  if (before.endsWith('>') && !before.endsWith('=>')) {
    // 泛型函数 `name<T>(`。
    int depth = 0;
    for (int i = before.length - 1; i >= 0; i--) {
      if (before[i] == '>') depth++;
      if (before[i] == '<' && --depth == 0) {
        before = before.substring(0, i).trimRight();
        break;
      }
    }
  }
  final RegExpMatch? name = RegExp(
    r'(?:^|[^\w$])([A-Za-z_$][\w$]*)$',
  ).firstMatch(before);
  if (name != null && name.group(1) != 'return') {
    if (_notFunctionNames.contains(name.group(1))) return null;
    return _Fn(name.group(1), ps);
  }
  return _closure(src, open, ps);
}

/// 匿名闭包（形参表从 [open] 起）：绑定到变量（`final run = (a) => …`）就用变量名；
/// 是外层函数的返回值（`=> (a) => …`、`return (a) {…}`）就用外层函数名，但
/// 它的形参不是外层函数调用点传的（[_Fn.forwards] 为 false）；别的（传给
/// `test(…)`、`map(…)` 的回调）没有名字。
_Fn _closure(String src, int open, _Sig sig) {
  final String before = src
      .substring(open < 300 ? 0 : open - 300, open)
      .trimRight();
  if (before.endsWith('=>') || RegExp(r'\breturn$').hasMatch(before)) {
    return _Fn(_enclosingFn(src, open)?.name, sig, forwards: false);
  }
  final RegExpMatch? bound = RegExp(
    r'([A-Za-z_$][\w$]*)\s*=$',
  ).firstMatch(before);
  return _Fn(bound?.group(1), sig);
}

/// [at] 所在的最内层函数 / 闭包（花括号或 `=>` 定界的语言：Dart、JS、Rust、
/// PowerShell、bash）。不在任何函数里返回 null。
_Fn? _braceEnclosing(String src, int at) {
  int depth = 0;
  bool sibling = false;
  for (int i = at - 1; i >= 0; i--) {
    final String c = src[i];
    if (c == ')' || c == ']' || c == '}') {
      depth++;
      continue;
    }
    if (c == '(' || c == '[' || c == '{') {
      if (depth > 0) {
        depth--;
        continue;
      }
      if (c == '{') {
        final _Fn? fn = _functionHeader(src, i, arrow: false);
        if (fn != null) return fn._withBody(i + 1, _closeOf(src, i));
      }
      sibling = false;
      continue;
    }
    if (depth > 0) continue;
    // 同一层里更早的语句 / 实参里的 `=>` 不是本处所在的函数。
    if (c == ';' || c == ',') sibling = true;
    if (c == '>' && i > 0 && src[i - 1] == '=' && !sibling) {
      final _Fn? fn = _functionHeader(src, i - 1, arrow: true);
      if (fn != null) return fn._withBody(i + 1, _arrowBodyEnd(src, i + 1));
    }
  }
  return null;
}

/// `=>` 之后从 [from] 起的函数体（一个表达式）的结束位置：同一层的 `;` / `,`，
/// 或闭合外层的 `)` / `]` / `}`；都没有就是源码末尾。
int _arrowBodyEnd(String src, int from) {
  int depth = 0;
  String? quote;
  for (int i = from; i < src.length; i++) {
    final String c = src[i];
    if (quote != null) {
      if (c == r'\') {
        i++;
      } else if (c == quote || c == '\n') {
        quote = null;
      }
      continue;
    }
    if (c == "'" || c == '"') {
      quote = c;
    } else if ('([{'.contains(c)) {
      depth++;
    } else if (')]}'.contains(c)) {
      if (depth == 0) return i;
      depth--;
    } else if (depth == 0 && (c == ';' || c == ',')) {
      return i;
    }
  }
  return src.length;
}

/// Python 源码的逐行结构（[_pyLinesOf]）：每行的起点偏移、这一行是不是开头就落在
/// 三引号字符串里，或是上一行没写完的续行（开头还在没闭合的 `(` / `[` / `{` 里，
/// 或上一行以 `\` 续行）——这两种行都不是逻辑行的开头，缩进不算数。
class _PyLines {
  _PyLines(this.lines, this.starts, this.skip);

  final List<String> lines;
  final List<int> starts;

  /// 不是逻辑行开头的行（三引号字符串里、括号里的续行、`\` 续行）。
  final List<bool> skip;

  int indent(int k) => lines[k].length - lines[k].trimLeft().length;

  /// 第 [k] 行是不是要按缩进看的代码行（不是空行 / 注释 / 续行）。
  bool code(int k) {
    final String t = lines[k].trim();
    return !skip[k] && t.isNotEmpty && !t.startsWith('#');
  }

  /// 第 [k] 行所在逻辑行的开头那一行。
  int logicalStart(int k) {
    while (k > 0 && skip[k]) {
      k--;
    }
    return k;
  }
}

String? _pyLinesSrc;
_PyLines? _pyLinesCache;

/// [src] 按 Python 词法切出的逐行结构（同一份源码只算一次）：字符串（单引号到行尾
/// 闭合、三引号可跨行，`\` 转义）与 `#` 注释里的括号不算。
_PyLines _pyLinesOf(String src) {
  if (_pyLinesCache != null && identical(_pyLinesSrc, src)) {
    return _pyLinesCache!;
  }
  final List<String> lines = src.split('\n');
  final List<int> starts = <int>[];
  final List<bool> skip = <bool>[];
  int offset = 0;
  for (final String l in lines) {
    starts.add(offset);
    offset += l.length + 1;
  }
  int depth = 0;
  String? triple;
  bool backslash = false;
  int line = 0;
  for (int i = 0; i <= src.length; i++) {
    while (line < starts.length && i >= starts[line]) {
      skip.add(triple != null || depth > 0 || backslash);
      backslash = false;
      line++;
    }
    if (i == src.length) break;
    final String c = src[i];
    if (triple != null) {
      if (c == r'\') {
        i++;
      } else if (src.startsWith(triple, i)) {
        i += 2;
        triple = null;
      }
      continue;
    }
    if (c == '#') {
      final int nl = src.indexOf('\n', i);
      i = (nl < 0 ? src.length : nl) - 1;
    } else if (src.startsWith('"""', i) || src.startsWith("'''", i)) {
      triple = src.substring(i, i + 3);
      i += 2;
    } else if (c == '"' || c == "'") {
      int j = i + 1;
      while (j < src.length && src[j] != c && src[j] != '\n') {
        if (src[j] == r'\') j++;
        j++;
      }
      i = j < src.length && src[j] == '\n' ? j - 1 : j;
    } else if ('([{'.contains(c)) {
      depth++;
    } else if (')]}'.contains(c)) {
      if (depth > 0) depth--;
    } else if (c == r'\' && i + 1 < src.length && src[i + 1] == '\n') {
      backslash = true;
    }
  }
  while (skip.length < lines.length) {
    skip.add(false);
  }
  _pyLinesSrc = src;
  return _pyLinesCache = _PyLines(lines, starts, skip);
}

/// [at] 所在的 Python `def`（按缩进认）；`x = lambda …:` 用变量名。三引号字符串
/// 里的行、括号里 / `\` 之后的续行不参与缩进判断（[_PyLines.skip]）：续行顶格写
/// 也不会把函数体截断。不在任何函数里返回 null。
_Fn? _pythonEnclosing(String src, int at) {
  final _PyLines py = _pyLinesOf(src);
  final List<String> lines = py.lines;
  final List<int> starts = py.starts;
  int line = starts.lastIndexWhere((int s) => s <= at);
  if (line < 0) return null;
  final String lead = src.substring(starts[line], at);
  final RegExpMatch? lambda = RegExp(
    r'(?:([A-Za-z_]\w*)\s*=\s*)?\blambda\b([^:]*):',
  ).allMatches(lead).lastOrNull;
  if (lambda != null) {
    final int nl = src.indexOf('\n', at);
    return _Fn(
      lambda.group(1),
      _signature(lambda.group(2)!),
      keywordable: true,
      bodyStart: starts[line] + lambda.end,
      bodyEnd: nl < 0 ? src.length : nl,
    );
  }
  line = py.logicalStart(line);
  int cur = py.indent(line);
  for (int k = line - 1; k >= 0; k--) {
    if (!py.code(k)) continue;
    final int ind = py.indent(k);
    if (ind >= cur) continue;
    final RegExpMatch? def = RegExp(
      r'^\s*(?:async\s+)?def\s+(\w+)\s*\(',
    ).firstMatch(lines[k]);
    if (def != null) {
      final int open = starts[k] + def.end - 1;
      final int close = _matchingClose(src, open);
      // 函数体：签名之后，到下一个缩进不深于 def 的逻辑行为止。
      int end = src.length;
      for (int j = k + 1; j < lines.length; j++) {
        if (!py.code(j)) continue;
        if (starts[j] > close && py.indent(j) <= ind) {
          end = starts[j];
          break;
        }
      }
      return _Fn(
        def.group(1),
        _signature(close < 0 ? '' : src.substring(open + 1, close)),
        keywordable: true,
        bodyStart: close < 0 ? -1 : close + 1,
        bodyEnd: end,
      );
    }
    if (RegExp(r'^\s*class\b').hasMatch(lines[k])) return null;
    cur = ind;
  }
  return null;
}

/// [at] 所在的函数 / 闭包（先按花括号 / `=>`，再按 Python 缩进）。写在字符串里的
/// 别种语言（Python 文件里的 PowerShell 片段、Dart 夹具里的 shell）照样认，不按
/// 宿主文件的语言分流。
_Fn? _enclosingFn(String src, int at) =>
    _braceEnclosing(src, at) ?? _pythonEnclosing(src, at);

/// 名字带 git 的函数把自己的一个形参原样转给 git：可绑定的形参表 + 被转发的形参名。
/// 它的调用点先把实参绑到形参上（[_bindForward]），绑到被转发形参上的实参同样要
/// 看得出来（[_scanWrapperCalls]）。
final class GitForward {
  const GitForward._(
    this._sig,
    this.param, {
    required this.keywordable,
    this.word = false,
  });

  final _Sig _sig;

  /// 被转发的形参名。
  final String param;

  /// 位置形参也能按关键字传（Python）。
  final bool keywordable;

  /// 被转发的是 git 子命令位置上的单个词（`['git', sub, '-z', *args]` 的
  /// `sub`），不是整张参数表：调用点上传的必须是不以 `-` 开头的字符串字面量。
  final bool word;

  @override
  String toString() =>
      'forward ${word ? 'word ' : ''}$param of $_sig'
      '${keywordable ? ' keywordable' : ''}';

  @override
  bool operator ==(Object other) =>
      other is GitForward && other.toString() == toString();

  @override
  int get hashCode => toString().hashCode;
}

/// 函数名 → 它的转发（同名函数可能有几个定义、一个函数可能转发几个形参）。
typedef GitWrappers = Map<String, Set<GitForward>>;

/// 一处「git 收到的参数看不出来」（与 shell 的 `git "$@"` 同一类）：在 [at]，
/// 报错用 [line]，转发的是标识符 [ident]（shell 的 `$@` / `$*` / `$1`、
/// PowerShell 的 `@Arguments` 去掉符号；认不出是哪个变量为 null）。
///
/// 放行只按机制判，不登记：转发的必须是所在函数自己的形参（git 拿到的就是调用点
/// 传的实参），且函数名字带 git（调用点因此按参数表扫到）。转发的是局部变量、
/// 所在函数名字不带 git、匿名回调、顶层代码，一律红——调用点要么不存在，要么扫
/// 不到。放行的转发记进 [GitConfigScan.wrappers]，它的调用点再按同一条规则判。
void _judgeOpaque(
  String src,
  int at,
  String line,
  String? ident,
  GitConfigScan scan, {
  bool shell = false,
  bool word = false,
}) {
  final _Fn? fn = _enclosingFn(src, at);
  final String? name = fn?.name;
  final String where = fn == null
      ? '顶层代码'
      : name == null
      ? '匿名闭包'
      : '函数 $name';
  if (name == null || !_gitNamed.hasMatch(name)) {
    scan.problems.add(
      'git 的参数来自变量 / 展开，看不出 git 会跑什么；所在的$where 名字不带 git，'
      '调用点不会按参数表扫到（参数写成字面量，或把转发包装改名带 git）：$line',
    );
    return;
  }
  // shell 的位置参数（`$@`、`$*`、`$1`）与 PowerShell 的自动变量 `$args`。
  final bool shellParam =
      shell && ident != null && RegExp(r'^(?:[@*]|\d|args)$').hasMatch(ident);
  final bool own =
      ident != null &&
      (fn!.sig.positional.contains(ident) || fn.sig.named.contains(ident));
  if (!fn!.forwards || (!own && !shellParam)) {
    scan.problems.add(
      'git 的参数来自变量 / 展开，看不出 git 会跑什么；转发的'
      '${ident == null ? '内容' : ' $ident '}不是$where 的调用点传进来的形参'
      '（局部变量 / 闭包形参），调用点上看不到它：$line',
    );
    return;
  }
  if (own) {
    final GitForward f = GitForward._(
      fn.sig,
      ident,
      keywordable: fn.keywordable,
      word: word,
    );
    scan.wrappers.putIfAbsent(name, () => <GitForward>{}).add(f);
    // 这一处就是把形参转给 git 的地方；登记过的包装（[_gitCommandLineWrappers]）
    // 由 [_registeredWrapperDefects] 核对它在函数体里没有别的用途。
    scan._forwardBodies.putIfAbsent((name, f), () => <(int, int)>{}).add((
      fn.bodyStart,
      fn.bodyEnd,
    ));
    final List<int> uses = _paramUses(
      src,
      scan,
      ident,
      at,
      fn.bodyEnd < 0 ? src.length : fn.bodyEnd,
    );
    if (uses.isNotEmpty) scan._forwardUses.add(uses.first);
  }
}

/// 形参 [param] 在 [from, to) 里作为值出现的位置（代码里、不是成员访问
/// `x.param`、不是实参 / 形参标签 `param=` / `param:`；PowerShell 的 `$param` /
/// `@param` 连符号算一处，位置是符号）。
List<int> _paramUses(
  String src,
  GitConfigScan scan,
  String param,
  int from,
  int to,
) {
  if (from < 0 || from >= to) return const <int>[];
  final List<bool> nonCode = scan._maskOf(src);
  final RegExp use = RegExp(
    '(?<![\\w\$.@])[\$@]?${RegExp.escape(param)}(?![\\w\$])',
  );
  return <int>[
    for (final RegExpMatch m in use.allMatches(src.substring(0, to), from))
      if (!nonCode[m.start] && !_nameNotValue(src, m.start, m.end)) m.start,
  ];
}

/// 登记过的包装 [name]（[_gitCommandLineWrappers]）核实不了的地方（空 = 核实通过）。
/// 只对 Dart 源码调用（别的语言的登记由 [_settleCommandLineReleases] 直接判红）：
/// Dart 的顶层函数不能在运行时改绑（没有装饰器、星号导入、`globals()` 这类改名字
/// 绑定的写法），库里同名的顶层声明编译期就冲突，同名只可能被本文件里的局部函数
/// / 成员 / 变量遮住——下面几项按文本把这些都判成核实不了。登记只认「这份源码里
/// 名叫 [name] 的定义都是顶层函数，且都把收到的表原样交给起进程入口」，不去推
/// 调用点调到的是哪个定义——所以同名的全部定义一起核：
/// - 名字的每一次出现只能是定义或直接调用（[_wrapperCallAt]）：出现在 import /
///   实参标签里、当成值传走、作形参 / 变量名，都认不准调用点调到的是什么；
/// - 每个定义都顶格写、不在任何没闭合的 `{` 里（[_topLevelAt]）：同名的方法 /
///   局部函数（不论转不转发）都核实不了——类体里不带接收者的调用调到谁，各语言
///   规则不同，这里不推；
/// - 定义的个数与推出转发（[_judgeOpaque]）的函数体个数相等：同名定义里有一个
///   不转发（只存值的模块级箭头函数、重复定义），就不知道调用点调到的是不是它；
/// - 每个转发：函数体认得出，被转发的形参在函数体里只出现在转给 git 的那几处
///   （[GitConfigScan._forwardUses]），且那几处
///   都不是交给另一个包装（落在 [GitConfigScan._boundSpans] 里），而是直接交给起
///   进程入口。
List<String> _registeredWrapperDefects(
  String src,
  GitConfigScan scan,
  String name,
) {
  final List<bool> nonCode = scan._maskOf(src);
  final List<String> out = <String>[];
  int defs = 0;
  for (final RegExpMatch m in RegExp(
    '(?<![\\w\$-])${RegExp.escape(name)}(?![\\w\$-])',
  ).allMatches(src)) {
    if (nonCode[m.start]) continue;
    if (_nameNotValue(src, m.start, m.end)) {
      out.add('$name 出现在 import / 实参标签里：${_lineAt(src, m.start)}');
      continue;
    }
    final _WrapperCall? call = _wrapperCallAt(src, m.end);
    if (_bindsClosure(src, m.end) ||
        (call != null &&
            !call.viaCall &&
            _definitionAt(src, m.start, call.open))) {
      defs++;
      if (!_topLevelAt(src, nonCode, m.start)) {
        out.add('$name 有一个定义不是顶格的顶层函数：${_lineAt(src, m.start)}');
      }
      continue;
    }
    if (call != null || _commandWordCall(src, m.start, m.end)) continue;
    out.add('$name 不是直接调用（当成值传走 / 作形参或变量名）：${_lineAt(src, m.start)}');
  }
  final Set<(int, int)> bodies = <(int, int)>{};
  scan._forwardBodies.forEach((
    (String, GitForward) key,
    Set<(int, int)> spans,
  ) {
    if (key.$1 != name) return;
    for (final (int from, int to) in spans) {
      bodies.add((from, to));
      if (from < 0) {
        out.add('$name 有一个定义认不出函数体');
        continue;
      }
      for (final int u in _paramUses(src, scan, key.$2.param, from, to)) {
        if (!scan._forwardUses.contains(u)) {
          out.add(
            '$name 的形参 ${key.$2.param} 除了转给 git 还另有用途：${_lineAt(src, u)}',
          );
        } else if (scan._boundSpans.any(
          ((int, int, String, GitForward) b) => b.$1 <= u && u < b.$2,
        )) {
          out.add(
            '$name 把形参 ${key.$2.param} 交给的是另一个包装，不是起进程入口：'
            '${_lineAt(src, u)}',
          );
        }
      }
    }
  });
  if (defs == 0) {
    out.add('本文件里没有 $name 的定义');
  } else if (bodies.length != defs) {
    out.add(
      '$name 在本文件里有 $defs 个定义，推得出把形参原样转给起进程的只有 '
      '${bodies.length} 个（同名定义里有不转发的，调用点调到的未必是转发的那个）',
    );
  }
  return out;
}

/// [name] 在 [at] 处、实参表从 [open] 起：这是函数定义而不是调用（Python /
/// Rust / JS 的 `def` / `fn` / `function`，Dart / JS 的 `)` 后面紧跟函数体）。
bool _definitionAt(String src, int at, int open) {
  final String lead = src.substring(at < 40 ? 0 : at - 40, at);
  if (RegExp(r'\b(?:def|fn|function)\s+$').hasMatch(lead)) return true;
  // 控制结构的头（`for (… in <String>['git', …]) {`、`if (…) {`、
  // `catch (e) {`）后面同样跟 `{`，但括号里是表达式，不是形参表。
  if (RegExp(
        r'(?:for|foreach|if|elseif|while|until|switch|catch|using|lock)\b',
      ).matchAsPrefix(src, at) !=
      null) {
    return false;
  }
  final int close = _matchingClose(src, open);
  return close >= 0 &&
      RegExp(
            r'\s*(?:async\*?\s*|sync\*\s*)?(?:\{|=>)',
          ).matchAsPrefix(src, close + 1) !=
          null;
}

/// 跨文件追包装时认的文件身份：Dart 按文件名（`dart:dist_snapshot.dart`），
/// Python 按模块名（`py:symdb`），JS / TS 按去掉扩展名的文件名（`js:run_git`），
/// Rust 按模块名（`rs:git_util`，`mod.rs` / `lib.rs` / `main.rs` 取所在目录名）；
/// shell / PowerShell 不按 import 追（包装调用点按命令词扫，见
/// [_gitCommandWord]），返回空串。
String _fileKey(String rel) {
  final List<String> parts = rel.split('/');
  final String base = parts.last;
  final int dot = base.lastIndexOf('.');
  final String stem = dot < 0 ? base : base.substring(0, dot);
  final String ext = dot < 0 ? '' : base.substring(dot + 1);
  if (ext == 'dart') return 'dart:$base';
  if (ext == 'py') return 'py:$stem';
  if (_jsExt.hasMatch(ext)) return 'js:$stem';
  if (ext == 'rs') {
    final bool dirModule =
        (stem == 'mod' || stem == 'lib' || stem == 'main') && parts.length > 1;
    return 'rs:${dirModule ? parts[parts.length - 2] : stem}';
  }
  return '';
}

final RegExp _jsExt = RegExp(r'^(?:[mc]?js|[mc]?ts|jsx|tsx)$');

/// [src]（文件 [rel]）import 的文件身份（[_fileKey]）：
///  - Dart：`import` / `export` / `part` 指向的文件名；
///  - Python：`from <…>.stem import …`、`import <…>.stem` 的模块名，外加
///    `from <包> import a, b` 里的每个名字（`from . import symdb` 导入的是模块）；
///  - JS / TS：`import … from '…'`、`export … from '…'`、`import('…')`、
///    `require('…')` 指向的文件名；
///  - Rust：`use` 路径与 `mod x;` 里的每一段模块名，外加代码里 `段::` 形式的路径
///    限定（`git_util::run_git(…)` 不经 `use` 也能调到）。多认几段只会让更多调用
///    点按转发规则判，不会放过。
Set<String> _importKeys(String src, String rel) {
  final String ext = rel.contains('.') ? rel.split('.').last : '';
  if (ext == 'dart') {
    return <String>{
      for (final RegExpMatch m in RegExp(
        r"""^\s*(?:import|export|part)\s+['"]([^'"]+)['"]""",
        multiLine: true,
      ).allMatches(src))
        'dart:${m.group(1)!.split(RegExp('[/:]')).last}',
    };
  }
  if (ext == 'py') {
    final Set<String> keys = <String>{};
    for (final RegExpMatch m in RegExp(
      r'^[ \t]*(?:from\s+([\w.]+)\s+import\s+(\([^)]*\)|[^\n]*)'
      r'|import\s+([\w.]+(?:\s*,\s*[\w.]+)*))',
      multiLine: true,
    ).allMatches(src)) {
      final String? from = m.group(1);
      if (from == null) {
        for (final String mod in m.group(3)!.split(',')) {
          keys.add('py:${mod.trim().split('.').last}');
        }
        continue;
      }
      if (from.split('.').last.isNotEmpty) {
        keys.add('py:${from.split('.').last}');
      }
      for (final RegExpMatch n in RegExp(
        r'(?<![\w.])([A-Za-z_]\w*)(?:\s+as\s+\w+)?',
      ).allMatches(m.group(2)!.split('#').first)) {
        keys.add('py:${n.group(1)}');
      }
    }
    return keys;
  }
  if (_jsExt.hasMatch(ext)) {
    return <String>{
      for (final RegExpMatch m in RegExp(
        r'''(?:\bfrom|^\s*import|\bimport\s*\(|\brequire\s*\()\s*['"`]([^'"`]+)['"`]''',
        multiLine: true,
      ).allMatches(src))
        _fileKey(
          m.group(1)!.split('/').last.contains('.')
              ? m.group(1)!
              : '${m.group(1)!}.js',
        ),
    }..remove('');
  }
  if (ext == 'rs') {
    final Set<String> keys = <String>{};
    for (final RegExpMatch m in RegExp(
      r'^\s*(?:pub(?:\([^)]*\))?\s+)?(?:use|mod)\s+([^;{]*(?:\{[^;]*\})?)\s*;',
      multiLine: true,
    ).allMatches(src)) {
      for (final RegExpMatch n in RegExp(
        r'[A-Za-z_]\w*',
      ).allMatches(m.group(1)!)) {
        keys.add('rs:${n.group(0)}');
      }
    }
    for (final RegExpMatch m in RegExp(r'\b([A-Za-z_]\w*)::').allMatches(src)) {
      keys.add('rs:${m.group(1)}');
    }
    return keys;
  }
  return const <String>{};
}

/// [at] 落在同一行的字符串字面量里（按引号配对；跨行的三引号字符串看不出来）。
bool _insideQuotes(String src, int at) {
  String? quote;
  for (int i = src.lastIndexOf('\n', at - 1) + 1; i < at; i++) {
    final String c = src[i];
    if (quote == null) {
      if (c == "'" || c == '"') quote = c;
    } else if (c == r'\') {
      i++;
    } else if (c == quote) {
      quote = null;
    }
  }
  return quote != null;
}

/// 包装调用点上的一个实参。
class _CallArg {
  const _CallArg(
    this.value,
    this.start, {
    this.keyword,
    this.dartNamed = false,
    this.splat = 0,
  });

  /// 实参原文（去掉关键字前缀与展开符号）。
  final String value;

  /// 实参在源码里的起点（关键字实参是值的起点，展开是符号的起点）。
  final int start;

  /// 按名字传的形参名（Dart `name: x`、Python `name=x`），按位置传为 null。
  final String? keyword;

  /// [keyword] 是 Dart 的命名实参（`name: x`），否则是 Python 的关键字实参。
  final bool dartNamed;

  /// 展开：1 是位置展开（Python `*x`、JS `...x`），2 是 Python `**x`。
  final int splat;
}

/// `(` 在 [open]、`)` 在 [close] 的实参表按顶层逗号拆成实参（引号里的、各种括号
/// 里的、泛型尖括号里的逗号不算；实参前的整行注释跳过）。
List<_CallArg> _callArgs(String src, int open, int close) {
  final List<_CallArg> out = <_CallArg>[];
  final RegExp generic = RegExp(r'<[\w$.?<>,\s]*>(?=\s*[\[({])');
  void add(int from, int to) {
    int s = from;
    while (true) {
      while (s < to && ' \t\r\n'.contains(src[s])) {
        s++;
      }
      if (s < to &&
          (src.startsWith('//', s) ||
              (src[s] == '#' && (s + 1 >= to || ' \n'.contains(src[s + 1]))))) {
        final int nl = src.indexOf('\n', s);
        s = nl < 0 || nl > to ? to : nl;
        continue;
      }
      break;
    }
    final String text = src.substring(s, to).trim();
    if (text.isEmpty) return;
    if (_quotedAt(src, s)) {
      out.add(_CallArg(text, s));
      return;
    }
    final RegExpMatch? splat = RegExp(
      r'^(\*\*|\*|\.\.\.\??)\s*',
    ).firstMatch(text);
    if (splat != null) {
      out.add(
        _CallArg(
          text.substring(splat.end),
          s,
          splat: splat.group(1) == '**' ? 2 : 1,
        ),
      );
      return;
    }
    final RegExpMatch? kw = RegExp(
      r'^([A-Za-z_]\w*)\s*(:(?!:)|=(?![=>]))\s*',
    ).firstMatch(text);
    if (kw != null) {
      out.add(
        _CallArg(
          text.substring(kw.end),
          s + kw.end,
          keyword: kw.group(1),
          dartNamed: kw.group(2) == ':',
        ),
      );
      return;
    }
    out.add(_CallArg(text, s));
  }

  int depth = 0;
  int s = open + 1;
  String? quote;
  for (int i = open + 1; i < close; i++) {
    final String c = src[i];
    if (quote != null) {
      if (c == r'\') {
        i++;
      } else if (c == quote) {
        quote = null;
      }
      continue;
    }
    if (c == "'" || c == '"') {
      quote = c;
      continue;
    }
    if (src.startsWith('//', i)) {
      final int nl = src.indexOf('\n', i);
      i = (nl < 0 || nl > close ? close : nl) - 1;
      continue;
    }
    if (c == '<') {
      final Match? g = generic.matchAsPrefix(src, i);
      if (g != null && g.end <= close) {
        i = g.end - 1;
        continue;
      }
    }
    if ('([{'.contains(c)) depth++;
    if (')]}'.contains(c)) depth--;
    if (c == ',' && depth == 0) {
      add(s, i);
      s = i + 1;
    }
  }
  add(s, close);
  return out;
}

/// 一处调用对一个转发（[GitForward]）的绑定结果。
class _Binding {
  const _Binding.mismatch(String this.mismatch)
    : value = null,
      variadic = false,
      problem = null;

  const _Binding.bound({this.value, this.variadic = false, this.problem})
    : mismatch = null;

  /// 实参绑不到这张形参表上的原因；绑得上为 null。
  final String? mismatch;

  /// 绑到被转发形参上的实参（变参是第一个落进变参的实参；展开 / `**kw` 本身也
  /// 算）。没有实参落到它上面为 null。
  final _CallArg? value;

  /// 被转发的是变参。
  final bool variadic;

  /// 绑上了，但被转发的形参没传、用的是默认值。
  final String? problem;
}

/// 按语言的绑定规则把调用点的实参 [args] 绑到 [f] 的形参表上：先位置、再按名字
/// （Dart 命名实参只绑命名形参；Python 关键字实参绑位置形参或仅关键字形参，认不
/// 得的名字只在有 `**kw` 时收下）。个数超出 [必传, 全部]、名字没有对应形参、
/// 必传的没传、同一形参传两次，都是绑不上（[_Binding.mismatch]）——调用的不是
/// 这个函数，或者看不出是哪个实参转给了 git。位置展开 / `**kw` 落在被转发形参
/// 能取到的位置上时，绑到的就是它（交 [_judgeOpaque] 按同一条规则判）。
_Binding _bindForward(GitForward f, List<_CallArg> args) {
  final _Sig sig = f._sig;
  final List<_CallArg> pos = <_CallArg>[];
  final Map<String, _CallArg> byName = <String, _CallArg>{};
  _CallArg? kwSplat;
  int splatAt = -1;
  for (final _CallArg a in args) {
    if (a.splat == 2) {
      kwSplat ??= a;
      continue;
    }
    final String? n = a.keyword;
    if (n != null) {
      final int i = sig.positional.indexOf(n);
      final bool ok = a.dartNamed
          ? !f.keywordable && sig.named.contains(n)
          : f.keywordable &&
                (sig.named.contains(n) ||
                    (i >= 0 && i < sig.fixed) ||
                    sig.kwargs);
      if (!ok) {
        return _Binding.mismatch('${a.dartNamed ? '命名' : '关键字'}实参 $n 没有对应的形参');
      }
      if (byName.containsKey(n)) {
        return _Binding.mismatch('形参 $n 传了两次');
      }
      byName[n] = a;
      continue;
    }
    if (a.splat == 1 && splatAt < 0) splatAt = pos.length;
    pos.add(a);
  }
  if (splatAt < 0) {
    if (sig.variadicAt < 0 && pos.length > sig.positional.length) {
      return _Binding.mismatch(
        '位置实参 ${pos.length} 个，位置形参只有 ${sig.positional.length} 个',
      );
    }
    for (int i = 0; i < sig.fixed; i++) {
      final String n = sig.positional[i];
      final bool positional = i < pos.length;
      if (positional && byName.containsKey(n)) {
        return _Binding.mismatch('形参 $n 既按位置又按名字传');
      }
      if (i < sig.required && !positional && !byName.containsKey(n)) {
        if (kwSplat == null) return _Binding.mismatch('必传形参 $n 没传');
      }
    }
  }
  for (final String n in sig.requiredNamed) {
    if (!byName.containsKey(n) && kwSplat == null) {
      return _Binding.mismatch('必传的命名形参 $n 没传');
    }
  }
  final String p = f.param;
  final int k = sig.positional.indexOf(p);
  if (k >= 0) {
    final bool variadic = k == sig.variadicAt;
    if (splatAt >= 0 && splatAt <= k) {
      return _Binding.bound(value: pos[splatAt], variadic: variadic);
    }
    if (k < pos.length) {
      return _Binding.bound(value: pos[k], variadic: variadic);
    }
    // 变参一个实参也没收到：git 不会从这里收到参数。
    if (variadic) return const _Binding.bound(variadic: true);
  }
  final _CallArg? named = byName[p] ?? kwSplat;
  if (named != null) return _Binding.bound(value: named);
  return _Binding.bound(
    problem:
        '转发给 git 的形参 $p 没传、用的是默认值，调用点上看不出 git 收到什么'
        '（把它传成参数表字面量）',
  );
}

/// 包装名后面认得出的调用形态（[_wrapperCallAt]）。
class _WrapperCall {
  const _WrapperCall(this.open, {required this.viaCall});

  /// 实参表的 `(`。
  final int open;

  /// 经 `.call` / `?.call` 调用（不可能是定义）。
  final bool viaCall;
}

/// 名字结束在 [end] 的包装是不是在这里被直接调用：可选的泛型实参 `<…>`，可选的
/// `.call` / `?.call`（后面再带可选的泛型实参），然后是 `(`。认不出返回 null。
_WrapperCall? _wrapperCallAt(String src, int end) {
  int i = _skipTypeArgs(src, end);
  final Match? viaCall = RegExp(r'\s*\??\.\s*call\b').matchAsPrefix(src, i);
  if (viaCall != null) i = _skipTypeArgs(src, viaCall.end);
  final Match? open = RegExp(r'\s*\(').matchAsPrefix(src, i);
  return open == null
      ? null
      : _WrapperCall(open.end - 1, viaCall: viaCall != null);
}

/// [at] 起（跳过空白）是一段泛型实参 `<…>`（嵌套尖括号、类型名、`?`、`,`）就
/// 返回它后面的位置，否则原样返回 [at]。
int _skipTypeArgs(String src, int at) {
  final Match? lt = RegExp(r'\s*<').matchAsPrefix(src, at);
  if (lt == null) return at;
  final RegExp typeChar = RegExp(r'[\w$.?,\s]');
  int depth = 0;
  for (int i = lt.end - 1; i < src.length; i++) {
    final String c = src[i];
    if (c == '<') {
      depth++;
    } else if (c == '>') {
      if (--depth == 0) return i + 1;
    } else if (!typeChar.hasMatch(c)) {
      return at;
    }
  }
  return at;
}

/// [src] 里每个位置是不是落在字符串字面量或注释里（true = 不是代码）。语言无关的
/// 近似，按源码顺序扫一遍：`//` 行注释、`/* */` 块注释、行首 / 空白后的 `#` 行
/// 注释；`'…'` / `"…"`（必须在同一行闭合，否则这个引号不算字符串开头，例如 Rust
/// 的生命周期 `'a`）、`'''…'''` / `"""…"""`（可跨行，Python 文档串、Dart 多行
/// 串）、JS 模板串 `` `…` ``（反引号紧跟换行是 PowerShell 的续行，不算）。字符串
/// 前缀带 `r` 是原始串；非原始串里的 `${…}`、Python f 串里的 `{…}` 是代码，照样
/// 按这套规则往里扫（插值里的调用照样是调用）。Python 的整除 `//` 也当注释
/// （已知限制，同 [_callArgs]）。
List<bool> _nonCodeMask(String src) {
  final List<int> ranges = <int>[];
  _lexCode(src, 0, ranges, nested: false);
  final List<bool> mask = List<bool>.filled(src.length, false);
  for (int k = 0; k + 1 < ranges.length; k += 2) {
    mask.fillRange(ranges[k], ranges[k + 1], true);
  }
  return mask;
}

/// [at] 落在它所在那一行的注释里（`//` / `#` 行注释、行尾注释、本行内的 `/* */`）：
/// 只按这一行自己的文字、用 [_nonCodeMask] 的同一套词法扫。按行扫是有意的——写在
/// 字符串夹具里的代码（`python -c "…"`、测试语料）按那段文字自己的代码读，其中的
/// 注释行同样不算。
bool _inLineComment(String src, int at) {
  final int s = at == 0 ? 0 : src.lastIndexOf('\n', at - 1) + 1;
  final int nl = src.indexOf('\n', at);
  final String line = src.substring(s, nl < 0 ? src.length : nl);
  final List<int> comments = <int>[];
  _lexCode(line, 0, <int>[], nested: false, comments: comments);
  final int k = at - s;
  for (int r = 0; r + 1 < comments.length; r += 2) {
    if (k >= comments[r] && k < comments[r + 1]) return true;
  }
  return false;
}

/// 从 [i] 起按代码扫，把字符串 / 注释的区间（起、止成对）记进 [out]。[nested]
/// 时是字符串插值里的代码，扫到与之配对的 `}` 为止并返回它的位置；否则扫到末尾。
int _lexCode(
  String src,
  int i,
  List<int> out, {
  required bool nested,
  List<int>? comments,
}) {
  int depth = 0;
  while (i < src.length) {
    final String c = src[i];
    if (nested && c == '{') depth++;
    if (nested && c == '}') {
      if (depth == 0) return i;
      depth--;
    }
    if (src.startsWith('//', i) ||
        (c == '#' && (i == 0 || ' \t\n'.contains(src[i - 1])))) {
      final int nl = src.indexOf('\n', i);
      final int e = nl < 0 ? src.length : nl;
      out.addAll(<int>[i, e]);
      comments?.addAll(<int>[i, e]);
      i = e;
      continue;
    }
    if (src.startsWith('/*', i)) {
      final int close = src.indexOf('*/', i + 2);
      final int e = close < 0 ? src.length : close + 2;
      out.addAll(<int>[i, e]);
      comments?.addAll(<int>[i, e]);
      i = e;
      continue;
    }
    if (c == "'" || c == '"' || c == '`') {
      final int e = _lexString(src, i, out, comments);
      if (e >= 0) {
        i = e;
        continue;
      }
    }
    i++;
  }
  return src.length;
}

final RegExp _identChar = RegExp(r'[\w$]');

/// 引号在 [q] 的字符串字面量（[_nonCodeMask] 的口径）：成立就把字面部分与插值里
/// 的字符串 / 注释区间记进 [out]、返回字符串之后的位置；不成立（单行串没在本行
/// 闭合、反引号是续行符）返回 -1，[out] 不变。
int _lexString(String src, int q, List<int> out, [List<int>? comments]) {
  final String c = src[q];
  if (c == '`' && q + 1 < src.length && '\r\n'.contains(src[q + 1])) return -1;
  int j = q;
  while (j > 0 && q - j < 2 && 'rRfFbBuU'.contains(src[j - 1])) {
    j--;
  }
  final String prefix = j > 0 && _identChar.hasMatch(src[j - 1])
      ? ''
      : src.substring(j, q).toLowerCase();
  final bool raw = prefix.contains('r');
  final bool fString = prefix.contains('f');
  final bool triple = c != '`' && src.startsWith(c * 3, q);
  final List<int> local = <int>[];
  final List<int>? localComments = comments == null ? null : <int>[];
  int seg = q;
  int i = q + (triple ? 3 : 1);
  while (i < src.length) {
    final String d = src[i];
    if (d == '\n' && !triple && c != '`') return -1;
    if (d == r'\' && !raw) {
      i += 2;
      continue;
    }
    if (triple ? src.startsWith(c * 3, i) : d == c) {
      final int end = i + (triple ? 3 : 1);
      out
        ..addAll(local)
        ..addAll(<int>[seg, end]);
      comments?.addAll(localComments!);
      return end;
    }
    if (fString && src.startsWith('{{', i)) {
      i += 2;
      continue;
    }
    final bool dollar = !raw && !fString && src.startsWith(r'${', i);
    if (dollar || (fString && d == '{')) {
      final int open = i + (dollar ? 1 : 0);
      local.addAll(<int>[seg, open + 1]);
      final int close = _lexCode(
        src,
        open + 1,
        local,
        nested: true,
        comments: localComments,
      );
      if (close >= src.length) return -1;
      seg = close;
      i = close + 1;
      continue;
    }
    i++;
  }
  return -1;
}

/// 名字结束在 [end] 的这次出现是把闭包绑定到这个名字上（[_closure] 认的那种
/// 定义）：`= (…) =>` / `= (…) {`（可带 `async`）、JS 单参数 `= a =>`、Python
/// `= lambda …:`。绑定的是别的值（`git = other`）不算定义。
bool _bindsClosure(String src, int end) {
  final Match? eq = RegExp(r'\s*=(?![=>])\s*').matchAsPrefix(src, end);
  if (eq == null) return false;
  if (RegExp(r'lambda\b|[A-Za-z_$][\w$]*\s*=>').matchAsPrefix(src, eq.end) !=
      null) {
    return true;
  }
  final Match? open = RegExp(r'(?:async\s*)?\(').matchAsPrefix(src, eq.end);
  if (open == null) return false;
  final int close = _matchingClose(src, open.end - 1);
  return close >= 0 &&
      RegExp(
            r'\s*(?:async\*?\s*|sync\*\s*)?(?:\{|=>)',
          ).matchAsPrefix(src, close + 1) !=
          null;
}

/// shell / PowerShell 的命令词调用（`Invoke-Git @(…)`、`run_git config …`）：名字
/// 在行首或分隔符后，隔空白跟着参数。这种调用点由 [_scanShellLine] 按 git 命令扫
/// （包装名都带 git，[_gitCommandWord]），这里不再判。
bool _commandWordCall(String src, int at, int end) {
  final int s = src.lastIndexOf('\n', at - 1) + 1;
  return RegExp(
        r'(?:^|[;|{(]|&&|\|\||\b(?:then|do|else))\s*(?:&\s*)?$',
      ).hasMatch(src.substring(s, at)) &&
      RegExp(
            r'''[ \t]+(?!(?:if|else|and|or|in|is|not|for)\b)[@$'"\w-]''',
          ).matchAsPrefix(src, end) !=
          null;
}

/// 包装名在 [at]（结束在 [end]）的这次出现说的不是包装这个值：import / export
/// 语句里的名字（跨文件按名字追，见 [_importKeys]；Python 的
/// `from x import (…)` 括号里的续行同样算），或实参 / 形参 / 对象字面量里的
/// 标签（`(git: x`、`, git=x`、`{git: x`）——标签只是名字，后面的值另算。
bool _nameNotValue(String src, int at, int end) {
  final int s = src.lastIndexOf('\n', at - 1) + 1;
  final String lead = src.substring(s, at);
  // `import … as 别名` 换了名字，调用点扫不到：不算，交给调用方判红。
  final bool renamed = RegExp(r'\s+as\s+[\w$]').matchAsPrefix(src, end) != null;
  if (!renamed &&
      RegExp(
        r'''^\s*(?:(?:import|from)\b|(?:export|part)\s+['"]|(?:show|hide)\b'''
        r'''|(?:pub(?:\([\w\s]+\))?\s+)?use\s)''',
      ).hasMatch(lead)) {
    return true;
  }
  for (final RegExpMatch m in RegExp(
    r'^[ \t]*from\s+[\w.]+\s+import\s*\(',
    multiLine: true,
  ).allMatches(src.substring(0, at))) {
    final int close = _matchingClose(src, m.end - 1);
    if (close > at) return !renamed;
  }
  return RegExp(
        r'[({,]\s*$',
      ).hasMatch(src.substring(at < 80 ? 0 : at - 80, at)) &&
      RegExp(r'\s*(?::(?!:)|=(?![=>]))').matchAsPrefix(src, end) != null;
}

/// 转发包装（[GitConfigScan.wrappers]，同一份源码里推出来的）的调用点：先把实参
/// 绑到包装的形参表上（[_bindForward]），绑到被转发形参上的实参必须看得出来——
/// 参数表字面量（`<String>[…]`、`[…]`），变参包装则第一个 git 参数是字符串
/// 字面量；否则这一处也是不透明转发，交 [_judgeOpaque] 按同一条规则判（可能推出
/// 新的包装，推到不再变为止）。绑不上（个数 / 名字对不上任何一个同名包装的形参
/// 表）、被转发的形参用了默认值，一律红：fail-closed，不跳过。
///
/// 包装名的每一次出现同样 fail-closed：注释里、引号里、import / export 语句里、
/// 实参 / 形参标签（[_nameNotValue]）之外，只认直接调用——`name(…)`、带泛型实参
/// 的 `name<T>(…)`、`name.call(…)` / `name?.call(…)`（[_wrapperCallAt]），按同
/// 一套绑定规则判；定义处（[_definitionAt]）跳过。其余形态一律红：当成值传走 /
/// 赋给变量（tear-off：`final run = _git;`、`foo(repo.git)`）、`.apply(` /
/// `.bind(` / `Function.apply`、认不出的后缀——换了名字或换了传参方式，调用点扫
/// 不到。
///
/// [imported] 是别的文件推出来的公共包装（名字不带 `_` 前缀）：本文件没有同名的
/// 定义（[_definesName]，同名定义遮住导入的）时，它的调用点同样按上面的规则判。
///
/// 这里只按名字认调用点、按名字绑到同名的每一个转发上，不推调用点调到的是哪个
/// 定义：多绑只会多读、多红。整条 git 命令行（以 git 打头的表 / git 程序字面量）
/// 能不能交给它不在这里定，交 [_settleCommandLineReleases] 按封闭登记
/// （[_gitCommandLineWrappers]）判；这里只记下不带接收者（[_plainCall]）的调用点
/// 上每个实参绑到了哪个转发的被转发形参
/// （[GitConfigScan._releaseSpans]）。
void _scanWrapperCalls(
  String src,
  GitConfigScan scan, [
  GitWrappers imported = const <String, Set<GitForward>>{},
]) {
  final List<bool> nonCode = _nonCodeMask(src);
  final GitWrappers outside = <String, Set<GitForward>>{
    for (final MapEntry<String, Set<GitForward>> e in imported.entries)
      if (!_definesName(src, nonCode, e.key)) e.key: e.value,
  };
  final Set<int> seen = <int>{};
  final Set<String> reported = <String>{};
  int size() =>
      scan.wrappers.values.fold(0, (int n, Set<GitForward> s) => n + s.length);
  // 绑定结果是读这一处 git 参数的唯一依据：绑到被转发形参上的参数表 / 变参
  // 实参交给同一个读取器（[_readGitList] / [_readGitCallArgs]）按 git 顶层读，
  // 不指望别的扫描恰好在这个位置认出它；读不出来的一律交 [_judgeOpaque]。
  // [plain] 为 false（带接收者）的调用点不记绑定：整条 git 命令行交给它一律红。
  void bound(
    int key,
    int from,
    int to,
    String name,
    GitForward f, {
    required bool plain,
  }) {
    if (!plain) return;
    scan._releaseSpans
        .putIfAbsent(key, () => <(int, int, String, GitForward)>[])
        .add((from, to, name, f));
  }

  void check(
    _CallArg a,
    List<_CallArg> args,
    String name,
    GitForward f,
    int open,
    int close, {
    required bool variadic,
    required bool plain,
  }) {
    if (!seen.add(a.start)) return;
    final String line = _lineAt(src, a.start);
    if (variadic) {
      // 落进变参的是从 [a] 起的每个位置实参（按名字传的、`**kw` 不算）：只有它们
      // 是 git 收到的参数，逐个记下各自的区间。
      for (final _CallArg x in args) {
        if (x.start < a.start || x.keyword != null || x.splat == 2) continue;
        final int value = src.indexOf(x.value, x.start);
        bound(
          open,
          x.start,
          value < 0 ? close : value + x.value.length,
          name,
          f,
          plain: plain,
        );
      }
      scan._boundSpans.add((a.start, close, name, f));
      _readGitCallArgs(src, open, a.start, scan);
      return;
    }
    if (f.word && a.splat == 0) {
      // 子命令词转发：调用点上传的必须是不以 `-` 开头的字符串字面量（选项后面
      // 的实参会落到子命令位置上，调用点看不到）；是 `config` 时后面的实参就是
      // 它的键值，按同一个读取器读。
      final String? word = RegExp(
        r'''^r?(['"])([^'"\\$]*)\1$''',
      ).firstMatch(a.value)?.group(2);
      if (word != null && word.startsWith('-')) {
        scan.problems.add(
          '转发给 git 子命令位置的形参 ${f.param} 收到的是选项 $word，'
          '后面的实参会落到子命令位置上、调用点看不出来：$line',
        );
        return;
      }
      if (word == 'config') {
        _readGitCallArgs(src, open, a.start, scan);
        return;
      }
      if (word != null) return;
    } else if (!f.word && a.splat == 0) {
      // 实参以参数表字面量起头：整个实参值交读取器读，表之后表达式没结束
      // （`[…] + x`、`.concat(x)`）由读取器按展开交 [_judgeOpaque]（[_listTail]），
      // 不是读到闭括号就放行。
      final int list = _listLiteralOpen(src, a.start);
      if (list >= 0) {
        final int end = _closeOf(src, list);
        bound(list, list, end, name, f, plain: plain);
        scan._boundSpans.add((list, end, name, f));
        _readGitList(src, list, scan);
        return;
      }
    }
    if (!f.word) {
      final int value = src.indexOf(a.value, a.start);
      scan._boundSpans.add((
        a.start,
        value < 0 ? close : value + a.value.length,
        name,
        f,
      ));
    }
    final String? ident = RegExp(
      r'^(?:list\(|tuple\(|str\()?([A-Za-z_]\w*)\)?$',
    ).firstMatch(a.value)?.group(1);
    _judgeOpaque(src, a.start, line, ident, scan, word: f.word);
  }

  while (true) {
    final int before = size();
    final GitWrappers all = <String, Set<GitForward>>{};
    for (final GitWrappers ws in <GitWrappers>[outside, scan.wrappers]) {
      ws.forEach(
        (String name, Set<GitForward> fs) =>
            all.putIfAbsent(name, () => <GitForward>{}).addAll(fs),
      );
    }
    for (final MapEntry<String, Set<GitForward>> w in all.entries) {
      final String name = RegExp.escape(w.key);
      for (final RegExpMatch m in RegExp(
        '(?<![\\w\$-])$name(?![\\w\$-])',
      ).allMatches(src)) {
        final String line = _lineAt(src, m.start);
        if (nonCode[m.start] ||
            _nameNotValue(src, m.start, m.end) ||
            _commandWordCall(src, m.start, m.end)) {
          continue;
        }
        final List<GitForward> reach = w.value.toList();
        final bool plain = _plainCall(src, m.start);
        // fail-closed：除了上面那几种「这个名字不是包装本身」的出现，包装名只认
        // 直接调用（可带泛型实参、`.call` / `?.call`）；别的形态——当成值传走 /
        // 赋给变量（tear-off）、`.apply(` / `.bind(`、认不出的后缀——一律红，
        // 不靠枚举「哪些形态算 tear-off」。
        final _WrapperCall? call = _wrapperCallAt(src, m.end);
        final int close = call == null ? -1 : _matchingClose(src, call.open);
        if (call == null || close < 0) {
          // 不带实参表的定义：PowerShell 的 `function Invoke-Git {`，闭包绑定到
          // 这个名字（`final git = (a) => …`、`git = lambda a: …`）。
          if (call == null &&
              (RegExp(r'\b(?:def|fn|function)\s+$').hasMatch(
                    src.substring(m.start < 40 ? 0 : m.start - 40, m.start),
                  ) ||
                  _bindsClosure(src, m.end))) {
            continue;
          }
          if (reported.add('${m.start} use')) {
            scan.problems.add(
              '转发 git 参数的包装 ${w.key} 没有被直接调用（当成值传走 / 赋给变量 / '
              '`.apply` / `.bind` / 认不出的写法），调用点扫不到它转给 git 的实参'
              '（直接写成 ${w.key}(…) 调用）：$line',
            );
          }
          continue;
        }
        final int open = call.open;
        if (!call.viaCall && _definitionAt(src, m.start, open)) continue;
        final List<_CallArg> args = _callArgs(src, open, close);
        final List<String> mismatches = <String>[];
        for (final GitForward f in reach) {
          final _Binding b = _bindForward(f, args);
          if (b.mismatch != null) {
            mismatches.add('${f.param}：${b.mismatch}');
            continue;
          }
          if (b.problem != null && reported.add('${m.start} ${b.problem}')) {
            scan.problems.add('调用 ${w.key}(…) 时${b.problem}：$line');
          }
          if (b.value != null) {
            check(
              b.value!,
              args,
              w.key,
              f,
              open,
              close,
              variadic: b.variadic,
              plain: plain,
            );
          }
        }
        if (mismatches.length == reach.length &&
            reported.add('${m.start} unbound')) {
          scan.problems.add(
            '调用 ${w.key}(…) 的实参绑不到它转发 git 参数的形参表上'
            '（${mismatches.join('；')}），看不出 git 收到什么：$line',
          );
        }
      }
    }
    if (size() == before) return;
  }
}

/// 名字在 [at] 的这次出现不带接收者（前面不紧挨 `.`）：`name(`。`x.name(`、
/// `self.name(`、`this.name(`、级联 `..name(` 调的都是某个对象的成员，不是登记的
/// 顶层函数（[_gitCommandLineWrappers]）。
bool _plainCall(String src, int at) {
  int i = at - 1;
  while (i >= 0 && ' \t\r\n'.contains(src[i])) {
    i--;
  }
  return i < 0 || src[i] != '.';
}

/// [at] 处的定义是顶层定义（登记表只收 Dart，按 Dart 的写法判）：所在行顶格（`dart
/// format` 过的源码里类体 / 函数体里的声明都缩进），且前面没有没闭合的 `{`
/// （字符串、注释里的不算）。
bool _topLevelAt(String src, List<bool> nonCode, int at) {
  final int lineStart = src.lastIndexOf('\n', at - 1) + 1;
  if (RegExp(r'[ \t]').matchAsPrefix(src, lineStart) != null) return false;
  int depth = 0;
  for (int i = 0; i < lineStart; i++) {
    if (nonCode[i]) continue;
    if (src[i] == '{') depth++;
    if (src[i] == '}' && depth > 0) depth--;
  }
  return depth == 0;
}

/// [src] 里有没有名叫 [name] 的定义（[_definitionAt]，不论在哪一层）。本文件的
/// 同名定义遮住 import 进来的同名包装。
bool _definesName(String src, List<bool> nonCode, String name) {
  for (final RegExpMatch m in RegExp(
    '(?<![\\w\$-])${RegExp.escape(name)}\\s*\\(',
  ).allMatches(src)) {
    if (!nonCode[m.start] && _definitionAt(src, m.start, m.end - 1)) {
      return true;
    }
  }
  return false;
}

/// 整条 git 命令行（[GitConfigScan._wrapperReleases]：以 git 程序打头的表交给了
/// 不起进程的调用（[_readGitList]），或 git 程序字面量是这种调用的实参的一部分
/// （[_scanGitProgramArgs]））在包装推完之后逐个核对。能直接收下它的只有两类：
/// 起进程入口（[_GitLaunch.process]，不进这里），和本文件封闭登记的包装
/// （[registered]，来自 [_gitCommandLineWrappers]）。登记过的包装要满足：
/// - 所在文件是 Dart 源码（[dart]）：Dart 顶层函数的名字绑定在语言层面是封闭的；
///   别的语言的登记一律红；
/// - [_registeredWrapperDefects] 列出的各项文本检查都过；有一项不过就红，不论有
///   没有调用点；
/// - 调用点不带接收者（[_plainCall]），在本文件里；
/// - 字面量落在它每一个转发的被转发实参里（[GitConfigScan._releaseSpans]，按接收
///   它的那张表 / 那次调用对上，不拿外层调用的绑定顶替）。
/// 别的一律红——不论被调用的名字带不带 git、在哪一层：表交给不起进程的调用之后
/// 可能被留下来再改写，扫描只看得到字面量那一刻。
void _settleCommandLineReleases(
  String src,
  GitConfigScan scan,
  Set<String> registered, {
  required bool dart,
}) {
  final Map<String, List<String>> defects = <String, List<String>>{
    for (final String name in registered)
      name: dart
          ? _registeredWrapperDefects(src, scan, name)
          : <String>[
              '登记表只收 Dart 文件里的顶层函数，$name 所在的不是 Dart 源码：别的语言'
                  '的函数名能被装饰器、星号导入、globals() / 模块属性赋值改绑，'
                  '按文本核实不了（直接写成起进程 API 的实参）',
            ],
  };
  defects.forEach((String name, List<String> ds) {
    for (final String d in ds) {
      scan.problems.add(
        '登记过能收整条 git 命令行的包装 $name 核实不了（_gitCommandLineWrappers：'
        '只收 Dart 顶层函数，同名的每个定义都必须把收到的表原样交给起进程入口、'
        '不另用它）：$d',
      );
    }
  });
  scan._wrapperReleases.forEach((int at, (int, String, String) r) {
    final (int key, String name, String line) = r;
    final Set<GitForward> forwards = scan.wrappers[name] ?? <GitForward>{};
    final List<(int, int, String, GitForward)> spans =
        <(int, int, String, GitForward)>[
          for (final (int, int, String, GitForward) s
              in scan._releaseSpans[key] ??
                  const <(int, int, String, GitForward)>[])
            if (s.$3 == name && s.$1 <= at && at < s.$2) s,
        ];
    if (registered.contains(name) &&
        defects[name]!.isEmpty &&
        forwards.isNotEmpty &&
        forwards.every(
          (GitForward f) =>
              spans.any(((int, int, String, GitForward) s) => s.$4 == f),
        )) {
      return;
    }
    scan.problems.add(
      registered.contains(name)
          ? '整条 git 命令行交给了登记过的包装 $name(…)，但没落进它每个转发的被转发'
                '实参里（带了接收者、落在没被转发的形参上），或它核实不了：$line'
          : '整条 git 命令行（以 git 打头的参数表 / git 程序字面量）交给了 $name(…)：'
                '它不是起进程入口，也不是本文件登记过的包装（_gitCommandLineWrappers），'
                'git 未必当场收到它、它可能被留下来再改写（直接写成起进程 API 的实参；'
                '$_splitCommandHint）：$line',
    );
  });
}

/// git 程序字面量（`'git'`、`"git.exe"`）是名字带 git 的调用（[_GitLaunch.wrapper]）
/// 的实参的一部分：`git_store("git", "-C", r)`、`git_store(r, "git", …)`、
/// `git_store(r, ("git"), …)`、`git_store(r, "-C", r, first="git")`——不论是第几个
/// 实参、是不是按名字传、外面有没有分组括号 / 序列 / 别的调用包着，这次调用都
/// 收下了 git 程序名，能把它拼进一张被留下来的表。从字面量往外找，经过分组括号、
/// 不以它打头的序列 / 字面量、不起进程的调用，到第一个名字带 git 的调用为止，按
/// 那次调用的 `(` 记进 [GitConfigScan._wrapperReleases]，交
/// [_settleCommandLineReleases] 核对：只有调用的是本文件登记过、核实通过的包装、
/// 字面量落进了被转发的实参（实参按形参表绑定，见 [_bindForward]）才放行，别的
/// 一律红。名字不带 git 的调用，字面量是它的位置实参、紧接着的位置实参又是字符串
/// 字面量时（[_variadicGitTableCall]：`store(r, "git", "-C", r)`）同样记进去。
/// 以 git 程序打头的序列字面量（`[…]`、元组、[_sequenceParen] 认的 `(`）由
/// [_readGitList] 按表登记，这里不重复；先碰到起进程的调用（字面量是它的程序
/// 名）、函数定义（默认值）、语句块（闭包体）、PowerShell 数组就到此为止。
void _scanGitProgramArgs(String src, GitConfigScan scan) {
  final List<bool> nonCode = scan._maskOf(src);
  for (final RegExpMatch m in RegExp(_gitProgram).allMatches(src)) {
    final String line = _lineAt(src, m.start);
    if (_inLineComment(src, m.start) || _insideQuotes(src, m.start)) {
      continue;
    }
    // 带目录的只在程序位置当 git；在这里（交给不起进程的调用）得后面紧跟像 git
    // 参数的字面量才算（[_gitHeadCounts]）：`writeFakeGit('$fakeBin/git', …)` 是
    // 文件路径。
    if (!_bareGitLiteral(m[0]!) && !_gitHeadCounts(src, m[0]!, m.end)) {
      continue;
    }
    // 写在字符串里的代码（测试夹具、`python -c "…"`）按那段文字自己的代码读。
    final bool inCode = m.start == 0 || !nonCode[m.start - 1];
    bool skipped(int k) => inCode && nonCode[k];
    int pos = m.start;
    // 字面量直接就是这一层调用的实参（中间只隔分组括号）。
    bool direct = true;
    while (true) {
      final int open = _enclosingOpen(src, skipped, pos);
      if (open < 0) break;
      pos = open;
      final String c = src[open];
      if (c == '{') {
        // 只穿过表达式里的字面量（`[`、`(`、`,`、`:`、`=` 或泛型实参后面的
        // `{`）；闭包体 / 语句块到此为止。
        int k = open - 1;
        while (k >= 0 && (skipped(k) || ' \t\r\n'.contains(src[k]))) {
          k--;
        }
        final bool literal =
            k >= 0 &&
            ('[(,:=?'.contains(src[k]) ||
                (src[k] == '>' && (k == 0 || !'=-'.contains(src[k - 1]))));
        if (!literal || (src[k] == '=' && k > 0 && src[k - 1] == '=')) break;
        direct = false;
        continue;
      }
      if (c == '(' && _isPsArray(src, open)) break;
      if (c == '[' || _sequenceParen(src, open)) {
        // 以这个字面量打头的序列是整条 git 命令行，由 [_readGitList] 登记。
        final Match? head = RegExp(r'\s*').matchAsPrefix(src, open + 1);
        if (head != null && head.end == m.start && _gitHeaded(src, open)) {
          break;
        }
        direct = false;
        continue;
      }
      if (!_calleeBefore(src, open)) continue;
      final RegExpMatch? callee = RegExp(
        r'[\w$]+\s*$',
      ).firstMatch(src.substring(open < 80 ? 0 : open - 80, open));
      if (callee != null &&
          _definitionAt(
            src,
            (open < 80 ? 0 : open - 80) + callee.start,
            open,
          )) {
        break;
      }
      // Rust 的 `Command::new("git")`：字面量就是起进程的程序名。
      if (RegExp(
        r'Command::new\s*$',
      ).hasMatch(src.substring(open < 40 ? 0 : open - 40, open))) {
        break;
      }
      final _GitLaunch? launch = _gitLaunchCall(src, open, open);
      if (launch == null) {
        // 名字不带 git 的调用照样能收下整条 git 命令行：字面量是它的位置实参、
        // 紧接着的位置实参又是字符串字面量（`store(r, "git", "-C", r)`），这就是
        // 一张以 git 打头的变参表。
        final String? name = direct
            ? _variadicGitTableCall(src, open, m.start)
            : null;
        if (name != null) {
          scan._wrapperReleases[m.start] = (open, name, line);
          break;
        }
        direct = false;
        continue;
      }
      final String? wrapper = launch.wrapper;
      if (wrapper != null && _closeOf(src, open) >= 0) {
        scan._wrapperReleases[m.start] = (open, wrapper, line);
      }
      break;
    }
  }
}

/// [open] 处的调用（不起进程、名字不带 git）把 [at] 处的 git 程序字面量当成一张
/// 变参表的开头收下时，返回被调用的名字（最后一段），否则 null：字面量（可包分组
/// 括号）是一个位置实参，紧接着的位置实参是字符串字面量。只有程序名一个实参
/// （`which('git')`）、后面跟的是变量（`ProcessException('git', args)`）不算。
String? _variadicGitTableCall(String src, int open, int at) {
  final int close = _closeOf(src, open);
  if (close < 0) return null;
  final List<_CallArg> args = _callArgs(src, open, close);
  for (int i = 0; i + 1 < args.length; i++) {
    final _CallArg a = args[i];
    if (a.keyword != null || a.splat != 0) continue;
    final int value = src.indexOf(a.value, a.start);
    if (value < 0 || at < value || at >= value + a.value.length) continue;
    if (!RegExp('^\\(*\\s*$_gitProgram\\s*\\)*\$').hasMatch(a.value)) {
      return null;
    }
    final _CallArg next = args[i + 1];
    if (next.keyword != null ||
        next.splat != 0 ||
        !RegExp(r'''^r?['"]''').hasMatch(next.value)) {
      return null;
    }
    // 裸的 'git' 一律算；带目录的得紧跟像 git 参数的字面量
    // （`_dirsWithPrefix('$root/ci/patches/git', '$link-')` 是目录路径）。
    if (!_gitHeadCounts(src, a.value, value + a.value.length)) return null;
    return _calleeNameBefore(src, open);
  }
  return null;
}

/// [open] 处的 `(` 前面被调用的名字（最后一段，可隔泛型实参 `<…>`）；认不出为
/// null。
String? _calleeNameBefore(String src, int open) => RegExp(
  r'([\w$]+)\s*(?:<[\w$<>,.?\s]*>)?\s*$',
).firstMatch(src.substring(open < 200 ? 0 : open - 200, open))?.group(1);

/// 写进去不会让 git 执行任何东西的配置键（git 的节名与键名不分大小写）。不在
/// 这里的键一律当成 git 会执行的命令——宁可误判成要进场景，也不默默放行。只放
/// 取值是名字 / 开关 / 数字的键，值会被当命令或路径执行的键一个都不许进。
final RegExp _inertKey = RegExp(
  r'^(?:user\.(?:name|email)|commit\.gpgsign|safe\.directory'
  r'|core\.(?:autocrlf|symlinks|trustctime|longpaths|quotepath|protectntfs)'
  // 改名检测开关（true / false / copies），只影响 diff 列路径的方式。
  r'|diff\.renames'
  r'|http\.(?:lowspeedlimit|lowspeedtime)|receive\.autogc'
  // 推之前要不要先和远端对一遍已有的提交（true / false），只影响少发多少对象。
  r'|push\.negotiate'
  // 收到多少个对象以内就地解开而不存成包，只是个数目。
  r'|fetch\.unpacklimit'
  // 包攒到几个就值得整理（数目）、整理时放不放到后台（true / false）。
  r'|gc\.(?:autopacklimit|autodetach)'
  // 单个传输的开关（always / never / user）；`ext` 传输会执行命令，开它不算无害
  // （只认关掉，见 [_inertOnlyAs]）。
  r'|protocol\.(?!ext\.)[\w+-]+\.allow|fetch\.negotiationalgorithm'
  r'|uploadpack\.(?:allowreachablesha1inwant|allowanysha1inwant|allowfilter)'
  r'|merge\.\S+\.name'
  // 远端的地址与部分克隆的开关 / 过滤规则：git 只拿它们去连、去筛对象，理由同下面的
  // URL 改写。同节的 uploadpack / receivepack / vcs 会起程序，不在这里。
  r'|remote\.origin\.(?:url|promisor|partialclonefilter)'
  // URL 改写：值是另一个 URL，git 只拿它去连。能执行命令的 `ext::` 传输要另开
  // `protocol.ext.allow`（不在这里，照样当命令判）。
  r'|url\.\S+\.(?:insteadof|pushinsteadof))$',
  caseSensitive: false,
);

/// 只在取某个值时才无害的键（键名小写 → 值必须整串符合的形状，值要是字面量）：
/// 关掉 / 清空是无害的，打开 / 设成别的就可能让 git 执行东西，照样当命令判。
///  - `protocol.allow` 是没单独设开关的传输的默认策略，`always` 会连 `ext`（执行
///    命令的传输）一起打开；`protocol.ext.allow` 同理。只认 `never`。
///  - `credential.helper` 的值是要执行的助手；空值清空助手列表，什么也不执行。
///  - `maintenance.auto`：关掉提交 / 合并后自动起的 `git maintenance run --auto`
///    （测试 fixture 用来少起进程）；关掉只会少执行东西，只认 `false`。
///  - `gc.auto`：松散对象攒到几个就自动整理；`0` 关掉，理由同上，只认 `0`。
final Map<String, RegExp> _inertOnlyAs = <String, RegExp>{
  'protocol.allow': RegExp(r'^never$'),
  'protocol.ext.allow': RegExp(r'^never$'),
  'credential.helper': RegExp(r'^$'),
  'maintenance.auto': RegExp(r'^false$'),
  'gc.auto': RegExp(r'^0$'),
};

/// 引入别的配置文件的键：被引入的文件里能定义驱动 / 别名，扫描看不到。
final RegExp _includeKey = RegExp(
  r'^include(?:if\..+)?\.path$',
  caseSensitive: false,
);

/// 长得像 git 配置键（`节.键`、`节.子节.键`）。
final RegExp _gitKeyShape = RegExp(r'^[A-Za-z][\w-]*\.\S+$');

/// 键的原文 [text] → 按它判白名单 / 命令的键名；认不出返回 null。字面量就是它
/// 本身（要长得像键，[_gitKeyShape]）。不是字面量时只认子节来自变量 / 插值、节名
/// 与键名都是字面量的写法（`url.${u}.insteadOf`）：git 按第一个点与最后一个点切
/// 出节名与键名，子节只是名字，键的语义由节名 + 键名定，记成 `节.*.键`
/// （`url.*.insteadOf`）照常判——`merge.*.driver` 照样当命令。节名或键名来自变量
/// 的看不出是什么键，返回 null。
String? _configKeyName(String text, {required bool literal}) {
  if (literal && !RegExp(r'[$`{}()@]').hasMatch(text)) {
    return _gitKeyShape.hasMatch(text) ? text : null;
  }
  final RegExpMatch? m = RegExp(
    r'^([A-Za-z][\w-]*)\.(.+)\.([A-Za-z][\w-]*)$',
  ).firstMatch(text);
  return m == null ? null : '${m.group(1)}.*.${m.group(3)}';
}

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

  /// 这份源码里把自己的形参原样转给 git 的包装（[_judgeOpaque] 推出来的）。
  final GitWrappers wrappers = <String, Set<GitForward>>{};

  /// 已经按 git 参数读过的参数表 / 实参表（开括号偏移，见 [_readGitList]）：
  /// 直接交给 git 的表与绑到包装上的表走同一个读取器，同一张表只读一次。
  final Set<int> _listsRead = <int>{};

  /// 交给不起进程的调用的整条 git 命令行：以 git 程序打头的参数表（打头字面量
  /// 偏移）/ git 程序字面量（字面量偏移）→ (接收它的表 / 调用的开括号偏移, 被调用
  /// 名, 行)。由 [_settleCommandLineReleases] 按封闭登记核对。
  final Map<int, (int, String, String)> _wrapperReleases =
      <int, (int, String, String)>{};

  /// 在转发包装（[wrappers] 与 import 进来的公共包装）的调用点（[_plainCall]）上
  /// 绑到被转发形参的实参：参数表（`[` 偏移）/ 变参调用（`(` 偏移）→ 每个绑上的
  /// 实参的区间 [起, 止)、(包装名, 转发)，见 [_scanWrapperCalls]。
  final Map<int, List<(int, int, String, GitForward)>> _releaseSpans =
      <int, List<(int, int, String, GitForward)>>{};

  /// 包装调用点上绑到被转发形参的实参所占的源码区间 [起, 止) 与那个转发：
  /// 登记过的包装把形参交给的是另一个包装而不是起进程入口时由它认出
  /// （[_registeredWrapperDefects]）。
  final List<(int, int, String, GitForward)> _boundSpans =
      <(int, int, String, GitForward)>[];

  /// 推出转发的函数体（(函数名, 转发) → 函数体区间，同名同形参表的定义合在一起）
  /// 与形参转给 git 的那几处位置（[_judgeOpaque] 记，[_paramUses] 的口径），供
  /// [_registeredWrapperDefects] 核对登记过的包装。
  final Map<(String, GitForward), Set<(int, int)>> _forwardBodies =
      <(String, GitForward), Set<(int, int)>>{};
  final Set<int> _forwardUses = <int>{};

  String? _maskSrc;
  List<bool>? _mask;

  /// [src] 的词法遮罩（[_nonCodeMask]），同一份源码只算一次。
  List<bool> _maskOf(String src) {
    if (_mask == null || !identical(_maskSrc, src)) {
      _maskSrc = src;
      _mask = _nonCodeMask(src);
    }
    return _mask!;
  }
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
        (w.value != null &&
            (_inertOnlyAs[w.key.toLowerCase()]?.hasMatch(w.value!) ?? false)) ||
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
List<String> _logicalLines(String source) => <String>[
  for (final (String line, int _) in _logicalLinesAt(
    source.replaceAll('\r\n', '\n'),
  ))
    line,
];

/// [_logicalLines]，带每个逻辑行在 [source] 里的起始偏移（[source] 已是 `\n` 换行）。
List<(String, int)> _logicalLinesAt(String source) {
  final List<(String, int)> lines = <(String, int)>[];
  final StringBuffer pending = StringBuffer();
  int offset = 0;
  int start = 0;
  for (final String raw in source.split('\n')) {
    final int at = offset;
    offset += raw.length + 1;
    if (pending.isEmpty) start = at;
    final String trimmed = raw.trimRight();
    if (trimmed.endsWith(r'\') || trimmed.endsWith('`')) {
      pending
        ..write(trimmed.substring(0, trimmed.length - 1))
        ..write(' ');
      continue;
    }
    pending.write(raw);
    lines.add((pending.toString(), start));
    pending.clear();
  }
  if (pending.isNotEmpty) lines.add((pending.toString(), start));
  return lines.where(((String, int) l) {
    final int lead = l.$1.length - l.$1.trimLeft().length;
    return lead == l.$1.length || !_inLineComment(l.$1, lead);
  }).toList();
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

/// 一个词（不带引号）整个就是 git 程序名（[_gitProgramName]）：shell 命令词
/// `git` / `/usr/bin/git` / `GIT`，参数表开头的元素。
final RegExp _gitWord = RegExp('^$_gitProgramName\$');

/// 名字带 git 的 shell / PowerShell 命令（`run_git`、`Invoke-Git`）：在命令位置
/// （[_commandPosition]）上与 `git` 一样按参数扫——转发包装（`git "$@"`、
/// `& git @Arguments`）因此只许起在名字带 git 的函数里（[_judgeOpaque]）。
final RegExp _gitCommandWord = RegExp('^[\\w-]*?$_gitSegment[\\w-]*\$');

/// shell / PowerShell 里紧挨在命令词前面的分隔词。
const Set<String> _commandSeparators = <String>{
  '&', '&&', '||', '|', ';', '!', '(', '{', 'then', 'do', 'else', 'if', //
  'elif', 'while', 'until', 'exec', 'command', 'time', '-', 'run:',
};

/// [words] 的第 [i] 个词在命令位置上（行首或紧跟分隔词）。
bool _commandPosition(List<_Word> words, int i) =>
    i == 0 || _commandSeparators.contains(words[i - 1].text);

/// `git -c 键=值` 的一个参数 → 写入。键名不是字面量时记成问题。
void _addInline(
  String text, {
  required bool literal,
  required String line,
  required GitConfigScan scan,
}) {
  final int eq = text.indexOf('=');
  // [literal] 说的是整个 `键=值`：值里有插值时键照样可以是字面量；没有 `=` 时
  // 整段都是键，按它判。
  final String? key = _configKeyName(
    eq < 0 ? text : text.substring(0, eq),
    literal: literal || eq >= 0,
  );
  if (key == null) {
    scan.problems.add('认不出 git -c 的键名：$line');
    return;
  }
  final String raw = eq < 0 ? 'true' : text.substring(eq + 1);
  scan.writes.add(
    GitConfigWrite(key, literal ? raw : null, line, rawValue: raw),
  );
}

/// 一行 shell / PowerShell / workflow 命令里的每个 `git …` 调用（含命令位置上
/// 名字带 git 的包装）：全局 `-c` 与 `git config` 写入。[start] 是这一行在 [src]
/// 里的偏移（不透明转发按所在函数判，见 [_judgeOpaque]）。
void _scanShellLine(String line, int start, String src, GitConfigScan scan) {
  if (!line.toLowerCase().contains('git')) return;
  final List<_Word> words = _words(line);
  // `git "$@"`、`git $args`、`& git @Arguments`：git 的子命令来自变量 / 展开。
  void opaque(_Word w) {
    final int found = src.indexOf(w.text, start);
    final int at = found < 0 ? start : found;
    // `$@` → `@`、`${1}` → `1`、`@Arguments` → `Arguments`、`$args` → `args`。
    final String ident = w.text
        .replaceFirst(RegExp(r'^(?:\$\{?|@)'), '')
        .replaceFirst(RegExp(r'\}$'), '');
    _judgeOpaque(src, at, line.trim(), ident, scan, shell: true);
  }

  for (int gitAt = 0; gitAt < words.length; gitAt++) {
    // 带目录的程序名只在命令位置（程序位置）上当 git；在别的命令的实参位置上
    // 只认裸的 `git`（`Invoke-Checked git @(…)`），`Copy-Item 'C:\…\git.exe' $d`
    // 是文件路径（[_gitHeadCounts] 同一条原则）。
    final String w = words[gitAt].text;
    final bool program =
        _gitWord.hasMatch(w) &&
        (_commandPosition(words, gitAt) ||
            RegExp('^$_gitBareName\$').hasMatch(w));
    if (!program &&
        !(_commandPosition(words, gitAt) && _gitCommandWord.hasMatch(w))) {
      continue;
    }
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
      if (!words[j].text.startsWith('@(')) opaque(words[j]);
      continue;
    }
    if (j < words.length && words[j].text.startsWith(r'$')) {
      // 子命令位置是变量 / 展开（`git $args`、`git "$@"`、`git $(…)`）：同样看不出
      // git 会跑什么（可能就是 `config …`）。
      opaque(words[j]);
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
      if (!plain) {
        // 字符串后面还跟着运算（`'--work-tree=' + d`、`'a' if c else 'b'`）：
        // 整个表达式是一个元素，读到顶层分隔符为止。
        int depth = 0;
        String? q;
        while (i < src.length) {
          final String c = src[i];
          if (q != null) {
            if (c == r'\') {
              i++;
            } else if (c == q) {
              q = null;
            }
            i++;
            continue;
          }
          if (c == "'" || c == '"') q = c;
          if ('([{'.contains(c)) depth++;
          if (')]}'.contains(c)) {
            if (depth == 0) break;
            depth--;
          }
          if (c == ',' && depth == 0) break;
          if (c == '\n' && depth == 0 && newlineSeparates) break;
          i++;
        }
      }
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
/// 程序字面量（`Process.run('git', <String>[`）、Rust 的
/// `Command::new("git")….args([` / `.args(&[`。第一个参数是名字带 git 的变量
/// 的（`Process.run(gitExe, [`）另按 [_gitVariableProgramBeforeList] 认。
final RegExp _gitCallBeforeList = RegExp(
  '(?:^|[^\\w])$_gitName\\s*\\(\\s*(?:[^()\\[\\];,]*,\\s*)?'
  '$_listLiteralLead\$'
  '|$_gitProgram\\s*,\\s*'
  '$_listLiteralLead\$'
  '|$_rustGitArgs\\(\\s*'
  '$_listLiteralLead\$',
);

/// 第一个参数是名字带 git 的变量、紧接着是参数表（`Process.run(gitExe, [`）：
/// 变量名说明不了接收它的调用会起 git，只有被调用的是起进程的 API
/// （[_gitLaunchCall] 判成 [_GitLaunch.process]）时才算交给 git 的参数表
/// （[_isGitList]）；`expect(kGitHubRepos, [`、`keep(gitExe, [` 不算。组 1 是
/// 调用的 `(`。
final RegExp _gitVariableProgramBeforeList = RegExp(
  '(\\()\\s*$_gitName\\s*,\\s*$_listLiteralLead\$',
);

/// 名字里带 git 的函数 / 变量（`git`、`_git`、`runGit`、`gitExe`；git 按
/// [_gitSegment] 自成一段，`digits` / `legit` 不算）。起 git 的调用认的名字只有
/// 这一份：参数表前的调用（[_gitCallBeforeList]）、起 git 进程的调用
/// （[_gitLaunchCall]）共用。
const String _gitName = '\\w*?$_gitSegment\\w*';

/// 裸的 git 程序名（不带目录）：`git`、`GIT`、`git.EXE`。
const String _gitBareName = r'[gG][iI][tT](?:\.[eE][xX][eE])?';

/// git 程序名的形状，只定义这一份：可带目录（`/usr/bin/git`、
/// `C:\Program Files\Git\bin\git.exe`；目录部分不含引号、换行，以 `/` 或 `\`
/// 结尾），`git` 与 `.exe` 都不分大小写（Windows 上 `GIT`、`Git`、`git.EXE` 起的
/// 也是 git）。git 程序字面量（[_gitProgram]）、shell 命令词与参数表开头的元素
/// （[_gitWord]）、ProcessStartInfo 的 FileName（[_scanProcessStartInfo]）、Rust 的
/// `Command::new(…)`（[_rustGitArgs]、[_scanRustCommandArgs]）、以 git 打头的序列
/// （[_gitHeaded]、[_sequenceParen]、[_variadicGitTableCall]）都从它派生，不另写。
/// 带目录的写法也可能只是一个文件 / 目录路径（`'$fakeBin/git'`、
/// `'$root/ci/patches/git'`）：它交给不起进程的调用时算不算一整条 git 命令行，
/// 由 [_gitHeadCounts] 判。
const String _gitProgramName =
    r'''(?:[^'"\n]*[/\\])?'''
    '$_gitBareName';

/// git 程序本身的字符串字面量（`'git'`、`"git.exe"`、`'/usr/bin/git'`、`"GIT"`、
/// 原始串 `r'C:\Git\bin\git.exe'`）。
const String _gitProgram = '[rR]?[\'"]$_gitProgramName[\'"]';

/// 字面量 [literal]（带引号，可包分组括号）是不带目录的 git 程序名。
bool _bareGitLiteral(String literal) => RegExp(
  '^\\(*\\s*[rR]?[\'"]$_gitBareName[\'"]\\s*\\)*\$',
).hasMatch(literal.trim());

/// git 的子命令（`git help -a` 里会出现在命令行上的那些）。[_gitArgShaped] 用：
/// 字面量的第一个词是其中之一，才像是交给 git 的参数。
const Set<String> _gitSubcommands = <String>{
  'add', 'am', 'annotate', 'apply', 'archive', 'bisect', 'blame', 'branch', //
  'bundle', 'cat-file', 'check-attr', 'check-ignore', 'check-mailmap',
  'check-ref-format', 'checkout', 'checkout-index', 'cherry', 'cherry-pick',
  'clean', 'clone', 'column', 'commit', 'commit-graph', 'commit-tree',
  'config', 'count-objects', 'credential', 'daemon', 'describe', 'diff',
  'diff-files', 'diff-index', 'diff-tree', 'difftool', 'fast-export',
  'fast-import', 'fetch', 'fetch-pack', 'filter-branch', 'fmt-merge-msg',
  'for-each-ref', 'format-patch', 'fsck', 'gc', 'grep', 'hash-object', 'help',
  'http-backend', 'index-pack', 'init', 'interpret-trailers', 'lfs', 'log',
  'ls-files', 'ls-remote', 'ls-tree', 'maintenance', 'merge', 'merge-base',
  'merge-file', 'merge-tree', 'mergetool', 'mktag', 'mktree', 'mv', 'name-rev',
  'notes', 'pack-objects', 'pack-refs', 'prune', 'pull', 'push', 'range-diff',
  'read-tree', 'rebase', 'reflog', 'remote', 'repack', 'replace', 'rerere',
  'reset', 'restore', 'rev-list', 'rev-parse', 'revert', 'rm', 'send-pack',
  'shortlog', 'show', 'show-branch', 'show-ref', 'sparse-checkout', 'stash',
  'status', 'submodule', 'switch', 'symbolic-ref', 'tag', 'unpack-objects',
  'update-index', 'update-ref', 'update-server-info', 'upload-pack', 'var',
  'verify-commit', 'verify-pack', 'verify-tag', 'version', 'whatchanged',
  'worktree', 'write-tree',
};

/// 字符串字面量的内容 [content] 像交给 git 的参数：第一个词是 git 的选项
/// （`-C`、`-c`、`--git-dir=…`；PowerShell 的命名参数 `-ArgumentList` 这种单横线
/// 多字母的不算）或 git 子命令（[_gitSubcommands]）。
bool _gitArgShaped(String content) {
  final String t = content.trimLeft().split(RegExp(r'\s')).first;
  if (_gitSubcommands.contains(t)) return true;
  return t.length > 1 &&
      t.startsWith('-') &&
      !RegExp(r'^-[A-Za-z]{2,}(?:[=:].*)?$').hasMatch(t);
}

/// 在 [end] 处结束的 git 程序字面量 [literal] 交给不起进程的消费者时，算不算
/// 一整条 git 命令行的开头（PR #4848 第六轮）。程序位置（起进程 API 的程序
/// 实参、`Command::new`、`FileName`、起进程调用里那张表的表头）不经这里，带
/// 目录的程序名在那里照样认成 git。这里（PR #4848 第七轮）：
/// - 裸程序名（`'git'`、`"GIT.exe"`）一律算，不管后面跟什么——宁可多红
///   （`<String>['git', 'cargo', 'dart']`、`p.join(home, 'git', 'repos')` 照样红，
///   报错带 [_splitCommandHint]）。不按「下一个词像不像 git 参数」猜：git 别名、
///   `hook` / `replay` / `scalar` / `diagnose` 这类子命令都猜不全。
/// - 带目录的（`'$fakeBin/git'`、`'$root/ci/patches/git'`）多半是文件 / 目录路径：
///   紧跟着的实参 / 元素是像 git 参数的字符串字面量（[_gitArgShaped]）才算
///   （`keep(['/usr/bin/git', '-C', r])` 算；`_dirsWithPrefix('$root/ci/patches/git',
///   '$link-')`、`writeFakeGit('$fakeBin/git', …)` 不算）。
bool _gitHeadCounts(String src, String literal, int end) {
  if (_bareGitLiteral(literal)) return true;
  final Match? next = RegExp(
    r'''\s*\)*\s*,\s*\(*\s*[rR]?(['"])((?:\\.|(?!\1)[^\n])*)\1''',
  ).matchAsPrefix(src, end);
  return next != null && _gitArgShaped(next.group(2)!);
}

/// [src] 的词法遮罩（[_nonCodeMask]），按源码缓存最近一份：判断表是不是起进程
/// 调用的直接实参（[_directCallArg]）时用，不必每次重算。
List<bool> _codeMask(String src) {
  if (!identical(_codeMaskSrc, src)) {
    _codeMaskSrc = src;
    _codeMaskCache = _nonCodeMask(src);
  }
  return _codeMaskCache!;
}

String? _codeMaskSrc;
List<bool>? _codeMaskCache;

/// 测试夹具：本仓 tool/bluray/build_libmpv.ps1 的 `Run`（直接 `& $Program @Arguments`）。
const String _runDef =
    r'function Run([string]$Program, [string[]]$Arguments) {'
    '\n  & \$Program @Arguments\n'
    r'  if ($LASTEXITCODE -ne 0) { throw "$Program failed: $LASTEXITCODE" }'
    '\n}';

/// 测试夹具：本仓 native/fushi_anki_sync/build.ps1 的 `Invoke-Native` +
/// `Invoke-Checked`（后者经前者转发）。
const String _ankiDefs = r'''function Invoke-Native {
    param([string]$Exe, [string[]]$Arguments)
    $old = $ErrorActionPreference
    try {
        & $Exe @Arguments 2>&1 | ForEach-Object { "$_" } | Out-Host
    } finally {
        $ErrorActionPreference = $old
    }
    return $LASTEXITCODE
}

function Invoke-Checked {
    param([string]$Exe, [string[]]$Arguments)
    $code = Invoke-Native $Exe $Arguments
    if ($code -ne 0) { throw "$Exe $($Arguments -join ' ') failed ($code)" }
}''';

/// 测试夹具：本仓 tool/mihon/build_desktop_runtime.ps1 的 `Invoke-Checked`
/// （`param(...)` 写在体内、带 `[Parameter(Mandatory = $true)]`）。
const String _mihonDef = r'''function Invoke-Checked {
    param(
        [Parameter(Mandatory = $true)]
        [string] $Executable,
        [Parameter(Mandatory = $true)]
        [string[]] $Arguments
    )
    & $Executable @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Executable failed with exit code $LASTEXITCODE"
    }
}''';

/// 整条 git 命令行交给了不起进程的调用时，报错里附的合法写法（测试断言、日志、
/// 假执行器同样按这条判，见 [_scanSurface]）。
const String _splitCommandHint =
    '测试断言把程序名和参数表分开断言，例如 '
    "expect(call.executable, 'git') 加 expect(call.args, ['config', …])，"
    '不要为了绿去改守卫';

/// Rust 起 git 的参数表调用：`Command::new("git")` 这一条链上的 `.args`（到
/// `(` 之前为止）。
const String _rustGitArgs =
    'Command::new\\(\\s*$_gitProgram\\s*\\)[^;]*\\.args';

/// 起进程的 API（被调用名字整段，从 [_gitLaunchCall] 往回读出的 `[\w$.]` 串）：
/// Dart `Process.run` / `runSync` / `start`，Python `subprocess` 与
/// `os.exec*` / `os.spawn*`，Node `child_process` 的 `spawn` / `execFile`（含
/// `cp.` 等模块别名）与 `execa`，JVM / Gradle 的 `exec`（`Runtime.getRuntime()
/// .exec(…)`、`project.exec`）、`commandLine`、`ProcessBuilder`。这些调用把收到的
/// 参数表当场交给新进程，不留下来。
final RegExp _processLaunchCallee = RegExp(
  r'^(?:Process\.(?:run|runSync|start)'
  r'|subprocess\.(?:run|call|check_call|check_output|Popen)'
  r'|(?:subprocess\.)?(?:check_call|check_output|Popen)'
  r'|os\.(?:exec|spawn)\w*'
  r'|(?:[\w$]+\.)?(?:spawn|spawnSync|execFile|execFileSync|execa|execaSync)'
  r'|(?:[\w$]*\.)*exec|commandLine|ProcessBuilder)$',
);

/// 参数表字面量在开括号（`[` / 元组的 `(`）之前的部分（可以为空）：Dart 的
/// `const`、`<String>`（起进程的参数表只能是字符串表；别的类型实参不当成参数表，
/// 按不透明的表达式判），Rust 的 `&`、`vec!`。哪些表是交给 git 的参数表
/// （[_gitCallBeforeList]）、git 收到的实参是不是参数表字面量
/// （[_listLiteralOpen]，直接调用、包装调用点、Rust `.args(…)` 都按它判）、表是不是
/// 直接写在调用里（[_directCallArg]）共用这一份，不各写一套前缀。
const String _listLiteralLead =
    r'(?:(?:const\s*)?(?:<String>\s*)?|&\s*(?:vec!\s*)?|vec!\s*)';

/// 前缀 + 序列字面量的开括号（`[`，或 `(`——是不是元组 / record 由
/// [_sequenceParen] 判）。只经 [_listLiteralOpen] 用。
final RegExp _listLiteralStart = RegExp('$_listLiteralLead[\\[(]');

/// 实参从 [at] 起是不是序列字面量（参数表）：是就返回它的开括号偏移（`[`，或
/// [_sequenceParen] 认的 `(`），否则 -1。表之后表达式没结束的部分由
/// [_readGitList] 按展开判（[_listTail]）。直接调用的实参、包装调用点的实参、
/// Rust `.args(…)` 的实参都按它判，「哪些写法是参数表字面量」只有这一份。
int _listLiteralOpen(String src, int at) {
  final Match? m = _listLiteralStart.matchAsPrefix(src, at);
  if (m == null) return -1;
  final int open = m.end - 1;
  return src[open] == '[' || _sequenceParen(src, open) ? open : -1;
}

/// 跟在它后面的 `(` 不是调用的关键字（`return (…)`、`in (…)`、`const (…)`）。
const Set<String> _parenKeywords = <String>{
  ..._notFunctionNames,
  'const', 'and', 'or', 'not', 'lambda', 'case', 'final', 'var', 'let', //
};

/// [open] 处的 `(` 前面紧挨着被调用的名字 / 表达式：标识符（[_parenKeywords]
/// 除外）、`)` / `]`（调用结果再调用）、泛型实参的 `>`（`=>` 不算）、`.`（JS
/// `f?.(`）、宏名 `name!`（Rust 的 `vec!` 是列表，不算）。
bool _calleeBefore(String src, int open) {
  final String before = src.substring(open < 80 ? 0 : open - 80, open);
  final RegExpMatch? m = RegExp(
    r'(=>|[\w$]+!?|[)\]>.])\s*$',
  ).firstMatch(before);
  if (m == null) return false;
  final String t = m.group(1)!;
  if (t == '=>' || t == 'vec!') return false;
  if (RegExp(r'^[\w$]').hasMatch(t)) {
    return !RegExp(r'^\d').hasMatch(t) && !_parenKeywords.contains(t);
  }
  return true;
}

/// [open] 处的 `(` 往后、配对的闭括号之前有顶层逗号（`(a, b)`、`("git",)`）；
/// 只有一个表达式的 `(x)` 是分组，不是元组。
bool _topLevelComma(String src, int open) {
  int depth = 0;
  String? quote;
  for (int i = open; i < src.length; i++) {
    final String c = src[i];
    if (quote != null) {
      if (c == r'\') {
        i++;
      } else if (c == quote || c == '\n') {
        quote = null;
      }
      continue;
    }
    if (c == "'" || c == '"') {
      quote = c;
    } else if ('([{'.contains(c)) {
      depth++;
    } else if (')]}'.contains(c)) {
      depth--;
      if (depth == 0) return false;
    } else if (c == ',' && depth == 1) {
      return true;
    }
  }
  return false;
}

/// [open] 处的 `(` 括起来的是序列字面量（元素就是 git 收到的参数），不是被调用
/// 的名字的实参表：前面不是被调用的名字（[_calleeBefore]）、里面有顶层逗号的
/// 元组 / record（Python `("git", "-C", r)` / `("git",)`、Dart `('git', 'Git')`、
/// Rust `vec!(…)`；subprocess 收任意序列），或第一个实参是 `'git'`、后面紧跟
/// 字符串字面量的调用（Kotlin `arrayOf("git", "config", …)`、JS
/// `Array.of('git', …)`——起进程的调用第二个实参是参数表，不是字符串）。
/// 参数表字面量的开括号集合就是 `[`、PowerShell `@(`、加上这里认的 `(`，
/// 交给 git 的表（[_isGitList]）、实参（[_listLiteralOpen]）、往回找开括号
/// （[_gitListOpen]）都按这一份认。
bool _sequenceParen(String src, int open) {
  if (src[open] != '(' || _isPsArray(src, open)) return false;
  if (_calleeBefore(src, open)) {
    final Match? head = RegExp(
      '\\s*($_gitProgram)\\s*(?=,\\s*r?[\'"])',
    ).matchAsPrefix(src, open + 1);
    return head != null && _gitHeadCounts(src, head.group(1)!, head.end);
  }
  return _topLevelComma(src, open);
}

/// [open] 处的 `(` 是名字带 git 的变参调用的实参表（不是 PowerShell 数组、不是
/// 序列字面量）：第一个非字符串实参是仓库 / 目录（[_subcommandIndex] 的 leadArg）。
bool _callArgsParen(String src, int open) =>
    src[open] == '(' && !_isPsArray(src, open) && !_sequenceParen(src, open);

/// [at] 之前最内层没闭合的括号偏移（[skipped] 的位置——字符串 / 注释——跳过），
/// 找不到 -1。
int _enclosingOpen(String src, bool Function(int) skipped, int at) {
  int depth = 0;
  for (int i = at - 1; i >= 0 && at - i < 4000; i--) {
    if (skipped(i)) continue;
    final String c = src[i];
    if (')]}'.contains(c)) depth++;
    if ('([{'.contains(c)) {
      if (depth == 0) return i;
      depth--;
    }
  }
  return -1;
}

/// [open] 处的序列字面量（`[`、[_sequenceParen] 认的 `(`；`arrayOf("git", …)`
/// 这种从被调用的名字算起）的值当场交给起 git 的进程、不会留下来再改时，返回
/// 接收它的调用（[_GitLaunch]），否则 null：
/// - 序列构造调用本身就是起 git 进程的调用（Gradle `commandLine("git", …)`、
///   `ProcessBuilder("git", …)`，[_gitLaunchCall]）；
/// - 或直接是起 git 进程的调用（[_gitLaunchCall]）的实参：前缀
///   （[_listLiteralLead]）之前紧挨着那个调用的 `(`、实参之间的 `,`，或命名实参
///   `名字=` / `名字:`（它前面又是 `(` / `,`）。
///
/// git 收到的是起进程那一刻的值：字面量直接写在起进程的调用里，读到的就是 git
/// 收到的；赋给变量（`cmd = ["git", …]`）、返回出去、放进别的容器，或者交给任何
/// 别的调用——拷贝 / 构造（`list([…])`、`tuple((…))`、`List<String>.of(<String>[…])`、
/// `Array.from([…])`、`dict(a=[…])`）、放进容器（`cmds.append([…])`、
/// `cmds.push('git', …)`）、任意自定义函数——之后，值都可以留下来再被
/// `+=` / `.append` / `.extend` / `.push` / `.addAll` / 重新赋值 / 别名改写，扫描只看得到
/// 字面量那一刻。所以「直接写在调用里」只认起 git 进程的调用（白名单），其余
/// 一律按不透明判，不去追值后来怎么改。
///
/// 表本身写在字符串里（测试夹具、`python -c "…"`）时，按那段文字自己的代码读：
/// 往回找时不按 [nonCode] 跳过字符串。
_GitLaunch? _directCallArg(String src, List<bool> nonCode, int open) {
  final bool inCode = !nonCode[open];
  bool skipped(int k) => inCode && nonCode[k];
  int start = open;
  if (src[open] == '(' && _calleeBefore(src, open)) {
    final _GitLaunch? self = _gitLaunchCall(src, open, open);
    if (self != null) return self;
    int k = open - 1;
    while (k >= 0 && ' \t'.contains(src[k])) {
      k--;
    }
    while (k >= 0 && RegExp(r'[\w$.!?]').hasMatch(src[k])) {
      k--;
    }
    start = k + 1;
  } else {
    final int from = open < 40 ? 0 : open - 40;
    start =
        from +
        RegExp(
          '(?:$_listLiteralLead)\$',
        ).firstMatch(src.substring(from, open))!.start;
  }
  int skip(int k) {
    while (k >= 0 && (skipped(k) || ' \t\r\n'.contains(src[k]))) {
      k--;
    }
    return k;
  }

  int i = skip(start - 1);
  if (i < 0) return null;
  if (src[i] == '=' || src[i] == ':') {
    if (i > 0 && '=<>!:+-*/%&|^~?.'.contains(src[i - 1])) return null;
    int k = skip(i - 1);
    if (k < 0 || !RegExp(r'[\w$]').hasMatch(src[k])) return null;
    while (k >= 0 && RegExp(r'[\w$]').hasMatch(src[k])) {
      k--;
    }
    i = skip(k);
    if (i < 0) return null;
  }
  if (src[i] != '(' && src[i] != ',') return null;
  final int encl = src[i] == '(' ? i : _enclosingOpen(src, skipped, i);
  return encl < 0 ? null : _gitLaunchCall(src, encl, i);
}

/// 交给 git 的参数在哪种调用里当场用掉（[_gitLaunchCall]）。
class _GitLaunch {
  /// 起进程的 API 本身（[_processLaunchCallee]、Rust `Command::new("git")` 链上
  /// 的 `.args`、紧前面的实参是 git 程序字面量）。
  const _GitLaunch.process() : wrapper = null;

  /// 名字带 git 的调用（[_gitName]）：只凭名字认，调用点上的参数表按 git 参数读；
  /// 整条 git 命令行交给它要按封闭登记核对（[_settleCommandLineReleases]）。
  const _GitLaunch.wrapper(String this.wrapper);

  /// 名字带 git 的被调用名（最后一段）；起进程的 API 为 null。
  final String? wrapper;

  bool get process => wrapper == null;
}

/// [open] 处的 `(` 是起 git 进程的调用（交给它的参数表当场用掉，不留下来）：
/// 是起进程的 API（[_processLaunchCallee]），是 Rust `Command::new("git")` 链上
/// 的 `.args`（[_rustGitArgs]），或者 [before]（实参之间的 `,` / 调用的 `(`）紧
/// 前面的实参是 git 程序字面量（[_gitProgram]：`_bounded('git', <String>[…])`）
/// ——都是 [_GitLaunch.process]；被调用的名字最后一段带 git（[_gitName]：
/// `git(…)`、`_git(…)`、`runGit(…)`、`self._git(…)`、`repo.git(…)`）是
/// [_GitLaunch.wrapper]，只凭名字认，交 [_settleCommandLineReleases] 核对它确实是把
/// 这个实参转给起 git 进程的包装。紧前面的实参只是名字带 git 的变量
/// （`keep(gitExe, […])`）不算：变量名说明不了接收它的调用会起进程。别的调用
/// （拷贝 / 构造 / 容器方法 / 任意自定义函数）都不是，返回 null。
_GitLaunch? _gitLaunchCall(String src, int open, int before) {
  if (src[open] != '(' || _isPsArray(src, open) || !_calleeBefore(src, open)) {
    return null;
  }
  final String lead = src.substring(open < 200 ? 0 : open - 200, open);
  // 被调用的名字：Dart 的泛型实参（`gitAt<int>(`）、`.call(` / `?.call(`
  // （`gitAt.call(`）照样是这个名字的直接调用；空安全的 `?.` / `!` 不算名字。
  final String name = RegExp(r'([\w$.?!]*)\s*(?:<[\w$<>,.?\s]*>)?\s*$')
      .firstMatch(lead)!
      .group(1)!
      .replaceFirst(RegExp(r'[?!]?\.call$'), '')
      .replaceAll(RegExp(r'[?!]'), '');
  if (_processLaunchCallee.hasMatch(name) ||
      RegExp('$_rustGitArgs\$').hasMatch(lead) ||
      RegExp(
        '[(,]\\s*$_gitProgram\\s*,\$',
      ).hasMatch(src.substring(open, before + 1))) {
    return const _GitLaunch.process();
  }
  final String last = name.split('.').last;
  return RegExp('^$_gitName\$').hasMatch(last)
      ? _GitLaunch.wrapper(last)
      : null;
}

/// PowerShell 把 `@( … )` 数组交给 git 的写法：`git @(`、`& git @(`、
/// `Invoke-Checked git @(`、`& $gitExe @(`、名字带 Git 的包装函数
/// `Invoke-Git @(`（`@(` 之前紧挨着的命令词）。
final RegExp _psGitBeforeArray = RegExp(
  r'''(?:^|[\s&;|({])(?:[^\s'"]*[/\\])?'''
  '(?:git(?:\\.exe)?|\\\$$_gitName|[\\w-]*?$_gitSegment[\\w-]*)'
  r'''['"]?\s+$''',
);

/// [at] 处的元素是不是 git 命令行里子命令或全局选项的位置：所在参数表交给
/// git（表前紧挨着 git 调用，或表的第一个元素就是 `'git'`），且它前面只有 git
/// 的全局选项（`git ls-files -c` 的 `-c` 是子命令选项，不算）。
bool _atGitTopLevel(String src, List<bool> nonCode, int at) {
  final int open = _gitListOpen(src, nonCode, at);
  if (open < 0) return false;
  final (List<_Element> els, int sub) = _gitSubcommandAt(src, open);
  final int i = els.indexWhere((_Element e) => e.start >= at);
  return (i < 0 ? els.length : i) <= sub;
}

/// [open] 处的 `(` 是不是 PowerShell 的 `@( … )` 数组（元素可以换行分隔）。
bool _isPsArray(String src, int open) =>
    src[open] == '(' && open > 0 && src[open - 1] == '@';

/// [s] 处的元素是不是字符串字面量（含 Dart 的 `r'…'`）。
bool _quotedAt(String src, int s) =>
    "'\"".contains(src[s]) ||
    (src[s] == 'r' && s + 1 < src.length && "'\"".contains(src[s + 1]));

/// 名字带 git 的调用名紧挨在 `(` 前（`self.git(`、`_git(`、`runGit(`）。
final RegExp _gitCallName = RegExp('(?:^|[^\\w])$_gitName\\s*\$');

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
///
/// 往回找时字符串与注释按 [_nonCodeMask] 的词法遮罩 [nonCode] 整段跳过（转义
/// 引号、另一种引号里的同种引号都由它处理），不另配一套引号；插值 `${…}` 是代码，
/// 它的花括号按嵌套配（`}` 进一层、`{` 出一层），不会停在 `${` 上。
int _gitListOpen(String src, List<bool> nonCode, int at) {
  int depth = 0;
  int open = -1;
  for (int i = at - 1; i >= 0 && at - i < 2000; i--) {
    if (nonCode[i]) continue;
    final String c = src[i];
    if (c == ']' || c == ')' || c == '}') depth++;
    if (c == '(' && depth == 0 && i > 0 && src[i - 1] == '@') {
      final String before = src.substring(i < 201 ? 0 : i - 201, i - 1);
      return _psGitBeforeArray.hasMatch(before) ? i : -1;
    }
    if (c == '(' && depth == 0) {
      if (_sequenceParen(src, i)) return _isGitList(src, i) ? i : -1;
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
  return open >= 0 && _isGitList(src, open) ? open : -1;
}

/// [open] 处的序列字面量（`[`，或 [_sequenceParen] 认的 `(`）是不是交给 git 的
/// 参数表：表前紧挨着 git 调用（[_gitCallBeforeList]、起进程的 API 收名字带 git
/// 的程序变量 [_gitVariableProgramBeforeList]），或表的第一个元素就是 `'git'`
/// （[_gitHeaded]）。
bool _isGitList(String src, int open) {
  final int from = open < 200 ? 0 : open - 200;
  final String before = src.substring(from, open);
  if (_gitCallBeforeList.hasMatch(before) || _gitHeaded(src, open)) {
    return true;
  }
  final RegExpMatch? v = _gitVariableProgramBeforeList.firstMatch(before);
  if (v == null) return false;
  final int paren = from + v.start;
  return _gitLaunchCall(src, paren, paren)?.process ?? false;
}

/// 序列字面量开括号之后的表头是 git 程序字面量（[_gitHeaded]），组 1 是字面量。
final RegExp _gitHeadLead = RegExp('\\s*($_gitProgram)\\s*(?=[,\\])])');

/// 不分大小写的 `git`：[_scanOpaqueArgSources] 按它先筛括号。
final RegExp _anyGit = RegExp('git', caseSensitive: false);

/// [open] 处的序列字面量以 git 程序字面量打头（`['git', …]`、`("git", …)`、
/// `arrayOf("git", …)`）：这张表就是一整条 git 命令行。表是起进程调用的直接
/// 实参（[_directCallArg]，程序位置）时表头带不带目录都算；交给别的消费者时
/// 按 [_gitHeadCounts] 判（裸的 `'git'` 一律算，带目录的要紧跟 git 参数）。git 程序字面量
/// 直接写在名字带 git 的调用的实参里（不论第几个）由 [_scanGitProgramArgs] 认。
bool _gitHeaded(String src, int open) {
  final Match? head = _gitHeadLead.matchAsPrefix(src, open + 1);
  if (head == null) return false;
  return _gitHeadCounts(src, head.group(1)!, head.end) ||
      (_directCallArg(src, _codeMask(src), open)?.process ?? false);
}

/// [open] 处交给 git 的参数表（`[`、PowerShell `@(` 的 `(`、名字带 git 的变参
/// 调用的 `(`）：元素，与 git 子命令位置的下标——跳过开头的 `'git'` 与 git 的
/// 全局选项（带值的连值一起跳），第一个不是选项的元素；全是选项时为元素个数。
/// 展开（`...args` / `*args`）看不出是不是选项，照选项跳过（宁可把后面的元素也
/// 当成 git 顶层）；变参调用的第一个非字符串首参是仓库 / 目录，也跳过。其余的
/// 非字面量（变量、插值字符串、函数调用）就停在子命令位置上：它是子命令词，
/// 由 [_scanOpaqueArgSources] 按 [_judgeOpaque] 判。
(List<_Element>, int) _gitSubcommandAt(String src, int open) {
  final bool ps = _isPsArray(src, open);
  final List<_Element> els = _elementsFrom(
    src,
    open + 1,
    64,
    newlineSeparates: ps,
  );
  return (els, _subcommandIndex(src, els, leadArg: _callArgsParen(src, open)));
}

/// git 收到的参数 [els] 里子命令位置的下标（规则见 [_gitSubcommandAt]）。
/// [leadArg]：第一个非字符串元素是仓库 / 目录（名字带 git 的变参调用）。
/// [visit] 收到子命令之前每个顶层元素的下标（带值的全局选项只给选项本身）：
/// 读 `-c` / `--config-env` / 展开与算子命令位置用同一套步进，不另走一遍。
int _subcommandIndex(
  String src,
  List<_Element> els, {
  required bool leadArg,
  void Function(int j)? visit,
}) {
  int j = 0;
  if (els.isNotEmpty && _gitWord.hasMatch(els.first.text)) {
    j = 1;
  }
  bool leadSkipped = false;
  while (j < els.length) {
    final _Element e = els[j];
    if (e.literal) {
      if (!e.text.startsWith('-')) return j;
      visit?.call(j);
      j += _gitGlobalOptionsWithArg.contains(e.text) ? 2 : 1;
      continue;
    }
    final bool quoted = _quotedAt(src, e.start);
    if (RegExp(r'^(?:\*|\.\.\.)').hasMatch(e.text) ||
        (quoted && e.text.startsWith('-')) ||
        (leadArg && !quoted && !leadSkipped)) {
      leadSkipped = leadSkipped || leadArg;
      visit?.call(j);
      j++;
      continue;
    }
    return j;
  }
  return els.length;
}

/// 读 [open] 处交给 git 的参数表（`[`、PowerShell `@(` 的 `(`、名字带 git 的
/// 变参调用的 `(`）。直接交给 git 的表（[_scanArgLists]、
/// [_scanOpaqueArgSources] 找到的）与绑到包装被转发形参上的表
/// （[_scanWrapperCalls]）都只经这里读，判据只有一套；同一张表只读一次。
/// 表没有闭合（读不出元素）判红。
///
/// git 收到的是整个表达式，不只是这张表：表的闭括号之后表达式还没结束（`+ x`、
/// `.concat(x)`、`..addAll(x)`、PowerShell `@(…)` 后面同一行的更多参数，见
/// [_listTail]），后面那段按展开处理——接在表的元素之后，交 [_judgeOpaque] 判
/// （`+ args` 这类转发的是自己的形参、所在函数名字带 git 才放行，别的一律红）。
void _readGitList(String src, int open, GitConfigScan scan) {
  if (!scan._listsRead.add(open)) return;
  final int close = _closeOf(src, open);
  if (close < 0) {
    scan.problems.add('参数表没有闭合，读不出 git 收到什么：${_lineAt(src, open)}');
    return;
  }
  final bool ps = _isPsArray(src, open);
  final bool call = _callArgsParen(src, open);
  // 名字带 git 的变参调用（[_gitVariadicCall]）的实参表同样只凭名字认。
  final String? callee = call ? _calleeNameBefore(src, open) : null;
  final _GitLaunch? launch = ps
      ? null
      : call
      ? (callee == null ? null : _GitLaunch.wrapper(callee))
      : _directCallArg(src, scan._maskOf(src), open);
  if (!ps && launch == null) {
    scan.problems.add(
      '交给 git 的参数表没有直接写在起 git 进程的调用的实参里（赋给变量 / 返回出去 / '
      '放进别的容器 / 交给 list()、List.of、Array.from、append 之类别的调用），git '
      '收到的是它之后可能被改写（+=、append、extend、push、addAll、重新赋值）的值，'
      '扫描只看得到字面量那一刻（直接写成 Process.run / subprocess / spawn / '
      '名字带 git 的包装这类起进程调用的实参；$_splitCommandHint）：'
      '${_lineAt(src, open)}',
    );
    return;
  }
  // 只凭名字放行、表又以 git 程序打头（整条 git 命令行）时，要等包装推完核对
  // （[_settleCommandLineReleases]）。不以 git 打头的表留下来再改也藏不住什么：
  // 它要到 git 手里，还得经过 `['git', *x]`、`Process.run('git', x)` 这类照样
  // 会被扫到、判红的写法。
  final String? wrapper = launch?.wrapper;
  if (wrapper != null && !call && _gitHeaded(src, open)) {
    // 按打头的 git 程序字面量所在位置核对：它要落在这张表（或名字带 git 的变参
    // 调用的实参表，[_sequenceParen]）绑到的被转发实参里。
    final int head = RegExp(r'\s*').matchAsPrefix(src, open + 1)!.end;
    scan._wrapperReleases[head] = (open, wrapper, _lineAt(src, open));
  }
  final _Element? tail = call ? null : _listTail(src, close, ps: ps);
  _readGitArgs(
    src,
    <_Element>[
      ..._elementsFrom(src, open + 1, 64, newlineSeparates: ps),
      if (tail != null) tail,
    ],
    scan,
    leadArg: call,
  );
}

/// [close] 处闭合的参数表（`[…]` 或 PowerShell 的 `@(…)`）之后，git 收到的表达式
/// 还没结束时，把后面那段当成一个展开元素返回（文本 `*名字`，认得出转发的是哪个
/// 变量时带名字，否则只有 `*`）；表达式到此为止返回 null。
///
/// 结束：后面紧跟 `,` `)` `]` `}` `;`、文件末尾，或换行后是新语句（标识符 / 引号
/// 起头，且不是 Python 续写表达式的关键字）；注释跳过。确实不改内容的写法显式列
/// 出（[_noOpListSuffix]），照样算结束。其余一律算没结束（fail-closed）。认得出
/// 名字的只有整段就是 `+ x`（含 `+ list(x)` / `+ tuple(x)`）、`.concat(x)`、
/// `..addAll(x)`。PowerShell 是命令模式：`@(…)` 后面同一行除了重定向、管道、
/// `;`、闭括号与注释，都是交给 git 的更多参数。
_Element? _listTail(String src, int close, {required bool ps}) {
  int at = close + 1;
  if (ps) {
    final RegExp end = RegExp(
      r'[ \t]*(?:[1-6*]?>>?(?:&[1-6]|[ \t]*[^\s|;)}#]+)[ \t]*)*'
      r'(?:$|\r?\n|[|;)}#])',
      multiLine: true,
    );
    if (end.matchAsPrefix(src, at) != null) return null;
    while (at < src.length && ' \t'.contains(src[at])) {
      at++;
    }
    return _Element('*', literal: false, start: at);
  }
  while (true) {
    final Match? m = _noOpListSuffix.matchAsPrefix(src, at);
    if (m == null) break;
    at = m.end;
  }
  if (_expressionEndsAt(src, at)) return null;
  while (at < src.length && ' \t\r\n'.contains(src[at])) {
    at++;
  }
  final Match? fwd = RegExp(
    r'(?:\+\s*(?:(?:list|tuple)\(\s*([A-Za-z_]\w*)\s*\)|([A-Za-z_]\w*))'
    r'|\.concat\(\s*([A-Za-z_]\w*)\s*\)|\.\.addAll\(\s*([A-Za-z_]\w*)\s*\))',
  ).matchAsPrefix(src, at);
  final String? name = fwd != null && _expressionEndsAt(src, fwd.end)
      ? fwd.group(1) ?? fwd.group(2) ?? fwd.group(3) ?? fwd.group(4)
      : null;
  return _Element('*${name ?? ''}', literal: false, start: at);
}

/// 参数表闭括号之后确实不改变内容、照样算表达式结束的写法：Rust 的整段切片
/// `&[…][..]`。新的写法要放行就显式加在这里。
final RegExp _noOpListSuffix = RegExp(r'\[\s*\.\.\s*\]');

/// [i] 处起（跳过空白与注释）这个表达式已经结束（规则见 [_listTail]）。
bool _expressionEndsAt(String src, int i) {
  bool newline = false;
  while (i < src.length) {
    final String c = src[i];
    if (' \t\r\n'.contains(c)) {
      if (c == '\n') newline = true;
      i++;
      continue;
    }
    if (src.startsWith('//', i) ||
        (c == '#' && (i == 0 || ' \t\n'.contains(src[i - 1])))) {
      final int nl = src.indexOf('\n', i);
      i = nl < 0 ? src.length : nl;
      continue;
    }
    break;
  }
  if (i >= src.length || ',)]};'.contains(src[i])) return true;
  return newline &&
      (RegExp(r'[\w$@]').hasMatch(src[i]) || "'\"".contains(src[i])) &&
      RegExp(r'(?:if|else|for|and|or|in|not|is)\b').matchAsPrefix(src, i) ==
          null;
}

/// [open] 处的 `(` / `[` 配对的闭括号偏移（各种括号按嵌套配，引号里的不算），
/// 配不上返回 -1。
int _closeOf(String src, int open) {
  int depth = 0;
  String? quote;
  for (int i = open; i < src.length; i++) {
    final String c = src[i];
    if (quote != null) {
      if (c == r'\') {
        i++;
      } else if (c == quote || c == '\n') {
        quote = null;
      }
      continue;
    }
    if (c == "'" || c == '"') {
      quote = c;
    } else if ('([{'.contains(c)) {
      depth++;
    } else if (')]}'.contains(c)) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// 读包装调用 `(` 在 [open] 的实参表里、从 [from] 起的位置实参：变参包装把
/// 它们原样排在 git 的顶层（`self.git.call('-C', d, 'config', …)`），子命令词
/// 转发收到 `config` 时后面的实参就是它的键值。关键字 / 命名实参与 `**kw` 不是
/// git 的参数，跳过。
void _readGitCallArgs(String src, int open, int from, GitConfigScan scan) {
  if (!scan._listsRead.add(open)) return;
  final RegExp named = RegExp(r'^(?:\*\*|[A-Za-z_]\w*\s*(?::(?!:)|=(?![=>])))');
  _readGitArgs(
    src,
    _elementsFrom(src, open + 1, 64)
        .where((_Element e) => e.start >= from && !named.hasMatch(e.text))
        .toList(),
    scan,
    leadArg: false,
  );
}

/// git 收到的参数 [els]：子命令之前的 `-c 键=值` 登记、`--config-env` 判红、
/// 展开按 [_judgeOpaque] 判；子命令是 `config` 就按 [_scanConfigElements] 读
/// 键值，子命令是变量也按 [_judgeOpaque] 判（放行的记成子命令词转发）。
void _readGitArgs(
  String src,
  List<_Element> els,
  GitConfigScan scan, {
  required bool leadArg,
}) {
  final int sub = _subcommandIndex(
    src,
    els,
    leadArg: leadArg,
    visit: (int j) {
      final _Element e = els[j];
      final String line = _lineAt(src, e.start);
      final RegExpMatch? spread = RegExp(
        r'^(?:\*|\.\.\.\??)\s*(?:list\(|tuple\()?([A-Za-z_]\w*)?',
      ).firstMatch(e.text);
      if (spread != null) {
        _judgeOpaque(src, e.start, line, spread.group(1), scan);
      } else if (e.literal && e.text == '-c') {
        if (j + 1 >= els.length) {
          scan.problems.add('认不出 git -c 的键名：$line');
        } else {
          _addInline(
            els[j + 1].text,
            literal: els[j + 1].literal,
            line: line,
            scan: scan,
          );
        }
      } else if (e.text == '--config-env' ||
          e.text.startsWith('--config-env=')) {
        scan.problems.add('git --config-env 的值来自环境变量，看不出 git 会跑什么：$line');
      }
    },
  );
  if (sub >= els.length) return;
  final _Element e = els[sub];
  final String line = _lineAt(src, e.start);
  if (!e.literal) {
    _judgeOpaque(
      src,
      e.start,
      line,
      RegExp(
        r'^(?:str\(|String\()?\$?([A-Za-z_]\w*)\)?$',
      ).firstMatch(e.text)?.group(1),
      scan,
      word: true,
    );
  } else if (e.text == 'config') {
    _scanConfigElements(els.sublist(sub + 1), line: line, scan: scan);
  }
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
  final List<bool> nonCode = _nonCodeMask(src);
  // PowerShell 的 `@( … )` 数组元素也可以换行分隔（不写逗号）。
  for (final RegExpMatch m in RegExp(
    r'''(['"])(config|-c|--config-env)\1(?=[ \t]*(?:,|\r?\n))''',
  ).allMatches(src)) {
    if (_inLineComment(src, m.start) ||
        !_atGitTopLevel(src, nonCode, m.start)) {
      continue;
    }
    _readGitList(src, _gitListOpen(src, nonCode, m.start), scan);
  }
}

/// 把整份参数表交给 git 的实参位置：`Process.runSync('git', X)`、
/// `spawnSync('git', X)`、`Process.run(gitExe, X)`，匹配到 X 的第一个字符为止
/// （组 1 是 git 程序来自的变量名，程序是字面量时为 null）。
/// `ProcessException('git', args, …)` 只是报错对象，不起进程。X 按整个表达式判，
/// 不按它开头的记号判（[_scanOpaqueArgSources]）。
final RegExp _gitArgsExpression = RegExp(
  '(?<!ProcessException)\\(\\s*(?:$_gitProgram'
  '|(\\w*?$_gitSegment(?:Exe|Executable|Bin)\\b))'
  r'\s*,\s*(?:\.\.\.|\*)?(?=\S)',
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
/// 按 [_judgeOpaque] 判：只有名字带 git 的函数把自己的形参原样转给 git 才放行
/// （它的调用点照常按参数表扫），不逐文件登记。
void _scanOpaqueArgSources(String src, GitConfigScan scan) {
  final List<bool> nonCode = _nonCodeMask(src);
  // 整个实参就是一个名字（`args`、`list(args)`）才认得出转发的是哪个变量；
  // `a + b`、`f(x)`、`self.args` 认不出，按不透明的内容判。
  final RegExp ident = RegExp(
    r'(?:list\(|tuple\()?([A-Za-z_]\w*)\)?(?=\s*[,)])',
  );
  // 实参 X 按整个表达式判，看得出 git 收到什么的只有 X 是参数表字面量
  // （[_listLiteralOpen]，交 [_readGitList] 读，表之后没结束的部分按展开判）。
  // `('git', 'Git')`、`arrayOf("git", "status")` 这种 `(` 本身就是序列字面量
  // （[_sequenceParen]），整个括号按 git 的参数表读。其余（`'…'.split(…)`、
  // `<T>{…}.toList()`、变量、调用）一律交 [_judgeOpaque]。
  for (final RegExpMatch m in _gitArgsExpression.allMatches(src)) {
    if (_inLineComment(src, m.start)) continue;
    final String line = _spanLine(src, m.start, m.end);
    // 带目录的程序名只在起进程 API 的程序实参上当 git（[_gitHeadCounts]）：
    // `writeFakeGit('$fakeBin/git', bash: …)` 的第一个实参是文件路径。
    final Match? programLit = RegExp(
      _gitProgram,
    ).matchAsPrefix(src, RegExp(r'\(\s*').matchAsPrefix(src, m.start)!.end);
    if (programLit != null &&
        !_bareGitLiteral(programLit[0]!) &&
        !(_gitLaunchCall(src, m.start, m.start)?.process ?? false)) {
      continue;
    }
    if (_sequenceParen(src, m.start)) {
      _readGitList(src, m.start, scan);
      continue;
    }
    // X 前面的空白与整行注释（`'git',\n // …\n <String>[`）不是实参，跳过。
    int x = m.end;
    while (x < src.length) {
      if (' \t\r\n'.contains(src[x])) {
        x++;
      } else if (src.startsWith('//', x) || src[x] == '#') {
        final int nl = src.indexOf('\n', x);
        x = nl < 0 ? src.length : nl;
      } else {
        break;
      }
    }
    if (x >= src.length) continue;
    final int list = _listLiteralOpen(src, x);
    if (list >= 0) {
      _readGitList(src, list, scan);
      continue;
    }
    if (src[x] == ')') continue;
    // git 程序来自名字带 git 的变量（`gitExe`）时，「这是起 git」只凭名字认：
    // 接收它的必须是起进程的 API（[_processLaunchCallee]），交给别的调用
    // （`keep(gitExe, args)`）就看不出 git 会不会被起、参数会不会留下来再改。
    final String? program = m.group(1);
    if (program != null &&
        !(_gitLaunchCall(src, m.start, m.start)?.process ?? false)) {
      scan.problems.add(
        'git 程序来自变量 $program，接收它的不是起进程的 API（Process.run / '
        'subprocess / spawn 这类），看不出 git 会不会被起、收到什么：$line',
      );
      continue;
    }
    final String? name = ident.matchAsPrefix(src, x)?.group(1);
    _judgeOpaque(src, m.start, line, name, scan);
  }
  for (final RegExpMatch m in _spreadElement.allMatches(src)) {
    if (_inLineComment(src, m.start)) continue;
    if (_insideQuotes(src, m.start) || !_atGitTopLevel(src, nonCode, m.start)) {
      continue;
    }
    _readGitList(src, _gitListOpen(src, nonCode, m.start), scan);
  }
  // 子命令位置上是变量（`['git', sub, '-z', *args]` 的 `sub`、
  // `<String>[cmd, ...rest]`）：子命令本身看不出来（可能就是 `config`）。按同一条
  // 规则判，放行的记成子命令词转发（[GitForward.word]），调用点上必须传子命令的
  // 字符串字面量。
  // 开括号集合与 [_sequenceParen] 同一份：`[`、PowerShell `@(`、元组 / record /
  // 序列构造调用的 `(`。
  //
  // 判「这张表交给 git」的每条正则都要在开括号前 200 来个字符里（[_isGitList] /
  // [_psGitBeforeArray] 的窗口）或紧跟开括号的表头（[_gitHeadLead]）见到 git
  // 程序名 / 名字带 git 的调用：两处都没有 `git`（不分大小写）的括号先筛掉，
  // 判据不变。不筛的话每个括号都要跑 [_sequenceParen] 的顶层逗号扫描与窗口正则，
  // 全仓要好几秒。
  final List<int> gitAt = <int>[
    for (final Match g in _anyGit.allMatches(src)) g.start,
  ];
  bool gitNear(int open) {
    int lo = 0;
    int hi = gitAt.length;
    final int from = open - 201;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (gitAt[mid] < from) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return (lo < gitAt.length && gitAt[lo] < open) ||
        _gitHeadLead.matchAsPrefix(src, open + 1) != null;
  }

  for (final RegExpMatch m in RegExp(r'[\[(]').allMatches(src)) {
    final int open = m.start;
    if (nonCode[open] || !gitNear(open)) continue;
    final bool ps = _isPsArray(src, open);
    if (ps
        ? !_psGitBeforeArray.hasMatch(
            src.substring(open < 201 ? 0 : open - 201, open - 1),
          )
        : (src[open] == '(' && !_sequenceParen(src, open)) ||
              !_isGitList(src, open)) {
      continue;
    }
    if (_inLineComment(src, open) || _insideQuotes(src, open)) {
      continue;
    }
    // 名字带 git 的函数定义里的 `[`（Dart 可选位置参数组、Python 默认值）不是
    // 交给 git 的参数表。
    // 只看包住这张表、还没闭合的那个 `(`（前面已经闭合的 `def f(…)` 形参表不算）；
    // Dart 的命名 / 可选位置形参组 `{…}` / `[…]` 里的默认值往外再找一层。
    int paren = _enclosingOpen(src, (int k) => nonCode[k], open);
    while (paren >= 0 && '[{'.contains(src[paren])) {
      paren = _enclosingOpen(src, (int k) => nonCode[k], paren);
    }
    if (src[open] == '[' && paren >= 0 && src[paren] == '(') {
      final RegExpMatch? callee = RegExp(
        r'[\w$]+\s*$',
      ).firstMatch(src.substring(paren < 80 ? 0 : paren - 80, paren));
      final int at = callee == null
          ? paren
          : (paren < 80 ? 0 : paren - 80) + callee.start;
      if (_definitionAt(src, at, paren)) continue;
    }
    _readGitList(src, open, scan);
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
  final String? key = j < els.length
      ? _configKeyName(els[j].text, literal: els[j].literal)
      : null;
  if (key == null) {
    scan.problems.add('认不出 git config 的键名：$line');
    return;
  }
  final bool hasValue = j + 1 < els.length;
  scan.writes.add(
    GitConfigWrite(
      key,
      hasValue && els[j + 1].literal ? els[j + 1].text : null,
      line,
      rawValue: hasValue ? els[j + 1].text : null,
    ),
  );
}

/// 读赋值右边的一个值：带引号就按 [_lexString]（与 [_nonCodeMask] 同一个词法）
/// 读到配对引号——插值 `'url.${f('x')}.y'` 里的引号不是字符串的结尾；否则到空白
/// / 分隔符。引号里带 `$` / 反引号的不算字面量（Dart / JS 的插值；shell 单引号
/// 里的 `$` 也一并当不透明，宁可红）。
_Element _assignedValue(String src, int at) {
  if (at >= src.length) return const _Element('', literal: false);
  final String c = src[at];
  if (c == "'" || c == '"') {
    final int end = _lexString(src, at, <int>[]);
    if (end < 0) {
      return _Element(src.substring(at + 1), literal: false);
    }
    final int q = src.startsWith(c * 3, at) ? 3 : 1;
    final String text = src.substring(at + q, end - q);
    return _Element(text, literal: !RegExp(r'[$`]').hasMatch(text));
  }
  final Match? m = RegExp(r'''[^\s,;)}'"]*''').matchAsPrefix(src, at);
  final String text = m?.group(0) ?? '';
  return _Element(
    text,
    literal: text.isNotEmpty && !RegExp(r'[$`(]').hasMatch(text),
  );
}

/// Rust：`Command::new(<git>)`（程序名按 [_gitProgramName]，或名字带 git 的变量）
/// 必须在同一条语句里写完参数并跑起来（链上有 `.status()` / `.output()` /
/// `.spawn()`）：结果赋给变量（`let mut c = Command::new("git"); c.args(…)`）、
/// 作返回值、交给别的调用，参数就能在扫描看不到的地方再加，一律红。链上的参数
/// 只认两种写法：一处 `.args(…)`——字面量表由 [_gitCallBeforeList] 按参数表扫，
/// `.args(变量)` 是转发，按 [_judgeOpaque] 判；或全是字符串字面量的 `.arg("…")`
/// 链，拼成一行 `git …` 按 shell 扫（[_scanShellLine]）。`.arg(变量)`、两处以上
/// `.args`、`.args` 与 `.arg` 混写都拼不出参数表，判红。只在 Rust 源码里扫。
void _scanRustCommandArgs(String src, GitConfigScan scan) {
  final List<bool> nonCode = scan._maskOf(src);
  for (final RegExpMatch m in RegExp(
    'Command::new\\(\\s*(?:$_gitProgram|&?$_gitName)\\s*\\)',
  ).allMatches(src)) {
    if (nonCode[m.start]) continue;
    // 往后读 `.方法(…)` 链，读到链断开为止。
    final List<(String, int, int)> calls = <(String, int, int)>[];
    int p = m.end;
    while (true) {
      final Match? dot = RegExp(
        r'\s*\??\s*\.\s*(\w+)\s*(?:::\s*<[^>]*>\s*)?\(',
      ).matchAsPrefix(src, p);
      if (dot == null) break;
      final int open = dot.end - 1;
      final int close = _closeOf(src, open);
      if (close < 0) break;
      calls.add((dot.group(1)!, open, close));
      p = close + 1;
    }
    final int end = p;
    final String line = _spanLine(src, m.start, end);
    final int run = calls.indexWhere(
      ((String, int, int) c) =>
          c.$1 == 'status' || c.$1 == 'output' || c.$1 == 'spawn',
    );
    if (run < 0) {
      scan.problems.add(
        'Rust 的 Command::new(git) 没在同一条语句里写完参数并跑起来（赋给变量、'
        '作返回值、交给别的调用，参数能在扫描看不到的地方再加；写成一条 '
        'Command::new("git").args([…]).status() 链）：$line',
      );
      continue;
    }
    final List<(String, int, int)> pieces = <(String, int, int)>[
      for (final (String, int, int) c in calls.sublist(0, run))
        if (c.$1 == 'args' || c.$1 == 'arg') c,
    ];
    final int argsCount = pieces
        .where(((String, int, int) c) => c.$1 == 'args')
        .length;
    if (argsCount > 0) {
      if (pieces.length > 1) {
        scan.problems.add(
          'Rust 起 git 的参数分几处追加（两处以上 .args，或 .args 与 .arg 混写），'
          '登记面拼不出参数表（改成一处 .args([字面量…])）：$line',
        );
        continue;
      }
      final int at = RegExp(
        r'\s*',
      ).matchAsPrefix(src, pieces.single.$2 + 1)!.end;
      if (_listLiteralOpen(src, at) >= 0) continue;
      _judgeOpaque(
        src,
        at,
        line,
        RegExp(r'\s*&?\s*([A-Za-z_]\w*)\s*\)').matchAsPrefix(src, at)?.group(1),
        scan,
      );
      continue;
    }
    // 全是 `.arg("字面量")`：拼成一行 git 命令按 shell 扫。
    final List<String> words = <String>[];
    for (final (String _, int open, int close) in pieces) {
      final Match? lit = RegExp(
        '\\s*"([^"\\\\\'\$`\\n]*)"\\s*\$',
      ).matchAsPrefix(src.substring(0, close), open + 1);
      if (lit == null) {
        scan.problems.add(
          'Rust 起 git 用 .arg(…) 追加的不是字符串字面量，登记面拼不出参数表'
          '（改成一处 .args([字面量…])）：$line',
        );
        words.clear();
        break;
      }
      words.add("'${lit.group(1)!}'");
    }
    if (words.length != pieces.length) continue;
    _scanShellLine('git ${words.join(' ')}', m.start, src, scan);
  }
}

/// PowerShell 源码里不是代码的位置（[_scanProcessStartInfo] 用）：`#` 行注释、
/// `<# … #>` 块注释、`'…'`（`''` 转义）/ `"…"`（反引号转义，可跨行）字符串、
/// `@'…'@` / `@"…"@` here-string。返回遮罩与每个字符串的 [起, 止)。
({List<bool> nonCode, Map<int, int> strings}) _psLex(String src) {
  final List<bool> mask = List<bool>.filled(src.length, false);
  final Map<int, int> strings = <int, int>{};
  int i = 0;
  while (i < src.length) {
    final String c = src[i];
    int e = -1;
    bool string = false;
    if (src.startsWith('<#', i)) {
      final int close = src.indexOf('#>', i + 2);
      e = close < 0 ? src.length : close + 2;
    } else if (c == '#' && (i == 0 || ' \t\r\n;({|'.contains(src[i - 1]))) {
      final int nl = src.indexOf('\n', i);
      e = nl < 0 ? src.length : nl;
    } else if ((src.startsWith("@'", i) || src.startsWith('@"', i)) &&
        RegExp(r'[ \t]*\r?\n').matchAsPrefix(src, i + 2) != null) {
      final int close = src.indexOf('\n${src[i + 1]}@', i + 2);
      e = close < 0 ? src.length : close + 3;
      string = true;
    } else if (c == "'" || c == '"') {
      int j = i + 1;
      while (j < src.length) {
        if (c == '"' && src[j] == '`') {
          j += 2;
          continue;
        }
        if (src[j] == c) {
          if (j + 1 < src.length && src[j + 1] == c) {
            j += 2;
            continue;
          }
          break;
        }
        j++;
      }
      e = j < src.length ? j + 1 : src.length;
      string = true;
    }
    if (e < 0) {
      i++;
      continue;
    }
    mask.fillRange(i, e, true);
    if (string) strings[i] = e;
    i = e;
  }
  return (nonCode: mask, strings: strings);
}

/// 经 .NET `ProcessStartInfo` 起 git（PowerShell 的 `$psi.FileName = 'git'`，
/// 为了按字节读 stdout 不走管道）。先按 PowerShell 词法遮掉注释与字符串
/// （[_psLex]），再看这次 FileName 赋值之后（到下一处 FileName 赋值为止）所有
/// 写参数的地方（`.Arguments`、`.ArgumentList`、`set_Arguments`）：必须只有一处，
/// 是 `.Arguments = "…"`（不是 `+=`），等号右边整个是一个字符串字面量（后面
/// 只许跟注释）——这时当成一行 `git …` 命令按 shell 扫（[_scanShellLine]，插值
/// 变量照常按 [_judgeOpaque] 判）。别的写法（找不到、不止一处、`+=`、拼接、
/// 变量、`ArgumentList.Add` 逐个加）都红：看不出 git 最后跑的是什么。
void _scanProcessStartInfo(String src, GitConfigScan scan) {
  final ({List<bool> nonCode, Map<int, int> strings}) lex = _psLex(src);
  final List<RegExpMatch> fileNames = <RegExpMatch>[
    for (final RegExpMatch f in RegExp(
      r'\.(?:set_)?FileName\b\s*(?:=|\()',
    ).allMatches(src))
      if (!lex.nonCode[f.start]) f,
  ];
  for (int k = 0; k < fileNames.length; k++) {
    final RegExpMatch f = fileNames[k];
    if (RegExp('\\s*$_gitProgram').matchAsPrefix(src, f.end) == null) continue;
    final String line = _lineAt(src, f.start);
    final int regionEnd = k + 1 < fileNames.length
        ? fileNames[k + 1].start
        : src.length;
    final List<RegExpMatch> sets = <RegExpMatch>[
      for (final RegExpMatch a in RegExp(
        r'\.(?:set_)?Argument(?:s|List)\b',
      ).allMatches(src.substring(0, regionEnd), f.end))
        if (!lex.nonCode[a.start]) a,
    ];
    String? value;
    if (sets.length == 1 && sets.single.group(0) == '.Arguments') {
      final Match? eq = RegExp(
        r'[ \t]*=(?!=)[ \t]*',
      ).matchAsPrefix(src, sets.single.end);
      final int? close = eq == null ? null : lex.strings[eq.end];
      if (close != null) {
        final int nl = src.indexOf('\n', close);
        final String tail = src.substring(close, nl < 0 ? src.length : nl);
        final String q = src[eq!.end];
        if (RegExp(r'^\s*(?:#.*)?$').hasMatch(tail) &&
            close - eq.end >= 2 &&
            src[close - 1] == q) {
          value = src.substring(eq.end + 1, close - 1);
        }
      }
    }
    if (value == null) {
      scan.problems.add(
        '经 ProcessStartInfo 起 git，认不出参数（FileName 之后只认唯一一处 '
        '`.Arguments = "…"` 字符串字面量；再赋一次、+=、拼接、变量、'
        'ArgumentList 都看不出 git 最后跑什么）：$line',
      );
      continue;
    }
    _scanShellLine(
      'git ${value.replaceAll('`"', '"')}',
      sets.single.start,
      src,
      scan,
    );
  }
}

/// PowerShell 里不经 `.FileName = '字面量'` 交出去的 git 程序名（PR #4848 第六轮）：
/// `New-Object System.Diagnostics.ProcessStartInfo "git","…"`、
/// `New-Object -TypeName … -ArgumentList "git","…"`、`-Property @{FileName="git";…}`、
/// `[System.Diagnostics.ProcessStartInfo]@{FileName="git";…}`、
/// `Start-Process git -ArgumentList …`——参数在哪、git 会不会被起，扫描都看不到。
/// 按出现的位置判，不按消费者逐个列：git 程序名（字符串字面量，或命令模式里的
/// 裸词）在代码里出现时——
/// - `.FileName = '…'`：由 [_scanProcessStartInfo] 读，跳过；
/// - 命令词本身（行首、`&` / `|` / `;` / `{` / `(` 之后：`git …`、`& 'git' …`）：
///   由 shell 扫描（[_scanShellLine]）按 git 命令读，跳过；
/// - 带括号的调用 / `@(` 数组 / 表达式模式的实参（`[X]::new('git', …)`、
///   `if ($t -eq 'git')`）：与别的语言的调用同一套判据（[_scanGitProgramArgs]、
///   [_readGitList]），跳过；
/// - `$变量 = 'git'`：经变量中转，扫描看不到（BUG-5826 第 3 项），跳过；
/// - 哈希表 `@{…}` 里任何键的值：红（[_psInHashtable]）；
/// - 命令模式的实参（含 `-ArgumentList` / `-FilePath` 这类命名参数的值、逗号
///   列表）：命令是本文件里推得出的起进程函数（[_psLaunchers]）、git 绑到它的
///   程序形参、参数表形参绑到紧跟的 `@(…)` 时按 git 参数读（`Invoke-Checked git
///   @(…)`、`Invoke-Checked -Executable git -Arguments @(…)`）；只把它当名字 /
///   路径用、不起进程的命令（[_psPathCommands]：`Get-Command git`、
///   `Join-Path $base 'Git'`）也放行；其余一律红——交给了认不出的消费者（后面
///   跟不跟 `@(…)` 都一样：`Keep-It git @(…)` 可能只是把它存起来）。
void _scanPsGitConsumers(String src, GitConfigScan scan) {
  final ({List<bool> nonCode, Map<int, int> strings}) lex = _psLex(src);
  final List<(int, int)> hits = <(int, int)>[];
  lex.strings.forEach((int s, int e) {
    if (e - s >= 2 &&
        (src[s] == "'" || src[s] == '"') &&
        RegExp('^$_gitProgramName\$').hasMatch(src.substring(s + 1, e - 1))) {
      hits.add((s, e));
    }
  });
  for (final RegExpMatch w in RegExp(
    '(?<![\\w\$.@\\-/\\\\:`])$_gitBareName(?![\\w.\\-/\\\\:])',
  ).allMatches(src)) {
    if (!lex.nonCode[w.start]) hits.add((w.start, w.end));
  }
  // [i] 往前跳过空白与反引号续行，返回前一个字符的位置（行首为 -1）。
  int prevAt(int i) {
    int p = i - 1;
    while (p >= 0) {
      if (src[p] == ' ' || src[p] == '\t' || src[p] == '\r') {
        p--;
      } else if (src[p] == '\n' && p > 0 && src[p - 1] == '`') {
        p -= 2;
      } else {
        break;
      }
    }
    return p;
  }

  final Map<String, _PsLauncher> launchers = _psLaunchers(src, lex.nonCode);
  for (final (int s, int e) in hits) {
    final String line = _lineAt(src, s);
    // 哈希表里任何键的值（`@{FileName='git'}`、`@{ 'FileName'='git' }`、splat 用的
    // `@{ FilePath='git'; … }` + `Start-Process @p`）：键名、引号、表后来交给谁都
    // 不看，一律红。git 本身是键（`@{ git = '2.4' }`）不算。
    if (_psInHashtable(src, lex.nonCode, s) &&
        RegExp(r'\s*=(?!=)').matchAsPrefix(src, e) == null) {
      scan.problems.add(
        'PowerShell 里 git 程序名写进了哈希表 @{…} 的值（-Property @{…}、'
        '[ProcessStartInfo]@{…}、splat 给 Start-Process 的 @{FilePath=…}），参数在哪、'
        'git 会不会被起扫描都看不到（改成 \$psi.FileName = \'git\' 加唯一一处 '
        '\$psi.Arguments = "…"，或直接 & git …）：$line',
      );
      continue;
    }
    final int p = prevAt(s);
    if (p < 0 || src[p] == '\n' || '&|;{'.contains(src[p])) continue;
    // `$变量 = 'git'`、`$psi.FileName = 'git'`：经变量中转（BUG-5826 第 3 项）/
    // 由 [_scanProcessStartInfo] 读。
    if (src[p] == '=') continue;
    // 往回找这条语句的开头：换行（不是续行）、`;` `|` `{` `}` `=`、没配对的 `(`。
    int depth = 0;
    int k = s - 1;
    int open = -1;
    for (; k >= 0; k--) {
      if (lex.nonCode[k]) continue;
      final String c = src[k];
      if (c == ')') {
        depth++;
      } else if (c == '(') {
        if (depth == 0) {
          open = k;
          break;
        }
        depth--;
      } else if (depth == 0 &&
          ((c == '\n' && !(k > 0 && src[k - 1] == '`')) ||
              ';|{}='.contains(c))) {
        break;
      }
    }
    // 括号里：带括号的调用、`@(` 数组、`$(` 子表达式里的表达式按别的判据读；只有
    // 分组括号 `(` 里的命令（`(New-Object … 'git', …)`）照命令模式判。
    if (open >= 0 && open > 0 && RegExp(r'[\w$@\]]').hasMatch(src[open - 1])) {
      continue;
    }
    // 调用运算符 `&` / `.` 后面的才是命令词（`& Keep-It git @(…)`）。
    final Match? cmd = RegExp(
      r'\s*(?:[&.][ \t]+)?([^\s(){};|]+)',
    ).matchAsPrefix(src, k + 1);
    // git 本身就是这条语句的命令词（`(git rev-parse …)`）：shell 扫描读。
    if (cmd == null || cmd.end >= e) continue;
    final String word = cmd.group(1)!;
    // 表达式模式（`$x -eq 'git'`、`foreach ($t in 'git', …)`）：不是命令的实参。
    if (!RegExp(r'^[A-Za-z][\w.-]*$').hasMatch(word)) continue;
    if (_psPathCommands.containsKey(word.toLowerCase())) continue;
    // 同一个文件里推得出的起进程函数（[_psLaunchers]）：git 绑到它的程序形参
    // （第一个位置参数、或 `-<程序形参>` 紧跟着），参数表形参绑到紧跟的
    // `@(…)` 字面量（位置或 `-<参数形参> @(…)`），这张表按 git 参数读。别的
    // 绑法（参数表是变量、git 落在别的形参上）一律红。
    final _PsLauncher? launcher = launchers[word.toLowerCase()];
    if (launcher != null) {
      final String between = src.substring(cmd.end, s);
      final bool program =
          between.trim().isEmpty ||
          RegExp(
            '^\\s*-${launcher.program}[ \\t]*:?[ \\t]*\$',
            caseSensitive: false,
          ).hasMatch(between);
      final Match? array = RegExp(
        '[ \\t]+(?:-${launcher.args}[ \\t]*:?[ \\t]*)?@\\(',
        caseSensitive: false,
      ).matchAsPrefix(src, e);
      if (program && array != null) {
        _readGitList(src, array.end - 1, scan);
        continue;
      }
      scan.problems.add(
        'PowerShell 里 git 程序名交给了本文件的起进程函数 $word，但没绑到它的'
        '程序形参 \$${launcher.program}，或参数表形参 \$${launcher.args} 收到的'
        '不是紧跟的 @(…) 字面量，git 收到什么扫描看不到（写成 '
        '$word git @(…) 或 $word -${launcher.program} git '
        '-${launcher.args} @(…)）：$line',
      );
      continue;
    }
    // 带目录的不在程序位置上时只是路径（`Join-Path $env:LOCALAPPDATA
    // 'Programs/Git'`）：后面紧跟像 git 参数的字面量（逗号列表里的下一个、或空格
    // 隔开的下一个）才算（与 [_gitHeadCounts] 同一条收窄）。在程序位置上
    // （[_psProgramPosition]）带不带目录都是 git，不看后面。
    if (!_bareGitLiteral(src.substring(s, e)) &&
        RegExp('^[\'"]').hasMatch(src.substring(s, e)) &&
        !_psProgramPosition(src, word, cmd.end, s) &&
        !_psNextShaped(src, e)) {
      continue;
    }
    scan.problems.add(
      'PowerShell 里 git 程序名交给了认不出的消费者（命令 $word 的实参 / 命名参数'
      '的值，例如 New-Object ProcessStartInfo、-ArgumentList、Start-Process），'
      'git 会不会被起、收到什么扫描都看不到（直接写 & git …，或 '
      '\$psi.FileName = \'git\' 加唯一一处 \$psi.Arguments = "…"）：$line',
    );
  }
}

/// 只把实参当名字 / 路径用、不起进程、也收不下参数表的 PowerShell 命令（小写
/// 命令名 → 理由）：git 程序名交给它们不是交出一条命令行（[_scanPsGitConsumers]）。
///
/// 封闭登记、只减不增，与 [_gitCommandLineWrappers] 同一套规矩：条数等于
/// [_psPathCommandCeiling]（测试「PowerShell 路径类命令是封闭登记」断言）。每条
/// 写明为什么它不起进程、收不下参数表。**新增要经集成方同意**，在同一 PR 里调高
/// 上限并写理由；删掉一条要把上限调低。优先改调用方的写法，不往这里加。
const Map<String, String> _psPathCommands = <String, String>{
  'get-command':
      '只查找命令、返回 CommandInfo（tool/git_bash.ps1、worker_setup.ps1 找 Git for '
      'Windows 的安装目录），不起进程；结果的 .Source 再拿去起进程时是变量，'
      '照常按变量判',
  'gcm': 'Get-Command 的内置别名，同上',
  'join-path': '只拼路径字符串（Join-Path \$base \'Git\' 是安装目录），不起进程',
  'split-path': '只拆路径字符串，不起进程',
  'test-path': '只判断路径是否存在，不起进程',
  'resolve-path': '只把路径解析成绝对路径，不起进程',
};

/// [_psPathCommands] 的条数上限（= 现有条数）。
const int _psPathCommandCeiling = 6;

/// PowerShell 命令模式里，命令 [word]（第一个词在 [cmdEnd] 结束）的实参从 [at]
/// 起是不是程序位置：`Start-Process` / `start` / `saps` 的 `-FilePath` 值或第一个
/// 位置参数，`New-Object … ProcessStartInfo` 的第一个构造参数（类型名后面紧跟的，
/// 或 `-ArgumentList` 的第一个元素），以及任何命令的 `-FilePath` / `-FileName` 值。
/// 程序位置上的带目录 git（`'C:\…\git.exe'`）和裸 git 一样判红，不看后面的参数
/// 形状。
bool _psProgramPosition(String src, String word, int cmdEnd, int at) {
  final String between = src.substring(cmdEnd, at);
  if (RegExp(
    r'-(?:FilePath|FileName)\s*:?\s*$',
    caseSensitive: false,
  ).hasMatch(between)) {
    return true;
  }
  final String w = word.toLowerCase();
  if ((w == 'start-process' || w == 'start' || w == 'saps') &&
      between.trim().isEmpty) {
    return true;
  }
  if (w == 'new-object' &&
      RegExp(
        r'ProcessStartInfo\s+(?:-ArgumentList\s+)?$',
        caseSensitive: false,
      ).hasMatch(between)) {
    return true;
  }
  return false;
}

/// PowerShell 命令模式里 [end] 之后紧跟的下一个实参（逗号列表里的下一个，或
/// 空格隔开的下一个）是像 git 参数的字符串字面量（[_gitArgShaped]）。
bool _psNextShaped(String src, int end) {
  final Match? next = RegExp(
    r'''[ \t]*,?[ \t]*(['"])((?:(?!\1)[^\n])*)\1''',
  ).matchAsPrefix(src, end);
  return next != null && _gitArgShaped(next.group(2)!);
}

/// PowerShell 文件里推出来的起进程函数：git 程序名交给 [program] 形参、参数表交给
/// [args] 形参（[_psLaunchers]）。
typedef _PsLauncher = ({String program, String args});

/// [open] 处的 `(` / `{` / `[` 在 PowerShell 代码里配对的闭括号（[nonCode] 遮掉的
/// 字符串 / 注释不算），配不上返回 -1。
int _psCloseOf(String src, List<bool> nonCode, int open) {
  int depth = 0;
  for (int i = open; i < src.length; i++) {
    if (nonCode[i]) continue;
    if ('([{'.contains(src[i])) {
      depth++;
    } else if (')]}'.contains(src[i])) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// 从 [i] 起跳过空白和 [nonCode] 遮掉的注释，返回第一个代码字符的位置。
int _psSkipBlank(String src, List<bool> nonCode, int i) {
  while (i < src.length &&
      (nonCode[i] || ' \t\r\n'.contains(src[i])) &&
      !(nonCode[i] && "'\"".contains(src[i]))) {
    i++;
  }
  return i;
}

/// 同一个 PowerShell 文件里推得出的起进程函数（小写函数名 → 形参），与 Dart 的
/// [GitForward] 同一套机制：不按名字认，按函数体认（PR #4848 第七轮）。
/// - 直接入口：体内 `& $<程序形参> @<参数形参>`（`Invoke-Checked`、`Run-Native`、
///   `Run` 都是这样）；
/// - 间接入口：体内把这两个形参原样交给已推出来的入口——位置写
///   `Invoke-Native $Exe $Arguments`，或按名字写 `-<程序形参> $Exe -<参数形参>
///   $Arguments`（`fushi_anki_sync/build.ps1` 的 `Invoke-Checked`）。
/// 两个形参在体内（字符串插值不算代码）只许出现在这些转发处：拿去存
/// （`$script:S = @($P) + $A`）、拼、改的都不算起进程入口。推到不动点为止。
Map<String, _PsLauncher> _psLaunchers(String src, List<bool> nonCode) {
  final List<({String name, List<String> params, int from, int to})> fns =
      <({String name, List<String> params, int from, int to})>[];
  for (final RegExpMatch m in RegExp(
    r'(?<![\w-])function[ \t]+([\w-]+)[ \t]*',
    caseSensitive: false,
  ).allMatches(src)) {
    if (nonCode[m.start]) continue;
    int i = m.end;
    int paramOpen = -1;
    if (i < src.length && src[i] == '(') {
      paramOpen = i;
      final int close = _psCloseOf(src, nonCode, i);
      if (close < 0) continue;
      i = _psSkipBlank(src, nonCode, close + 1);
    }
    if (i >= src.length || src[i] != '{') continue;
    final int bodyClose = _psCloseOf(src, nonCode, i);
    if (bodyClose < 0) continue;
    int from = i + 1;
    if (paramOpen < 0) {
      final Match? param = RegExp(
        r'param\s*\(',
        caseSensitive: false,
      ).matchAsPrefix(src, _psSkipBlank(src, nonCode, from));
      if (param == null) continue;
      paramOpen = param.end - 1;
      final int close = _psCloseOf(src, nonCode, paramOpen);
      if (close < 0) continue;
      from = close + 1;
    }
    final int paramClose = _psCloseOf(src, nonCode, paramOpen);
    final List<String> params = <String>[
      for (final RegExpMatch p in RegExp(
        r'\$(\w+)',
      ).allMatches(src.substring(paramOpen, paramClose)))
        if (!nonCode[paramOpen + p.start] &&
            !const <String>{
              'true',
              'false',
              'null',
            }.contains(p[1]!.toLowerCase()))
          p[1]!,
    ];
    fns.add((name: m[1]!, params: params, from: from, to: bodyClose));
  }
  final Map<String, _PsLauncher> launchers = <String, _PsLauncher>{};
  // [body] 里 [re] 在代码上的匹配区间。
  List<(int, int)> sites(RegExp re, int from, int to) => <(int, int)>[
    for (final RegExpMatch x in re.allMatches(src.substring(from, to)))
      if (!nonCode[from + x.start]) (from + x.start, from + x.end),
  ];
  bool changed = true;
  while (changed) {
    changed = false;
    for (final fn in fns) {
      final String key = fn.name.toLowerCase();
      if (launchers.containsKey(key)) continue;
      for (final String p in fn.params) {
        for (final String a in fn.params) {
          if (p == a) continue;
          final String vp = '\\\$$p(?![\\w:])';
          final String va = '\\\$$a(?![\\w:])';
          final List<(int, int)> forward = <(int, int)>[
            ...sites(
              RegExp('&[ \\t]*$vp[ \\t]+@$a(?![\\w:])', caseSensitive: false),
              fn.from,
              fn.to,
            ),
            for (final MapEntry<String, _PsLauncher> l in launchers.entries)
              ...sites(
                RegExp(
                  '(?<![\\w\$-])${RegExp.escape(l.key)}[ \\t]+'
                  '(?:$vp[ \\t]+$va'
                  '|-${l.value.program}[ \\t]*:?[ \\t]*$vp[ \\t]+'
                  '-${l.value.args}[ \\t]*:?[ \\t]*$va'
                  '|-${l.value.args}[ \\t]*:?[ \\t]*$va[ \\t]+'
                  '-${l.value.program}[ \\t]*:?[ \\t]*$vp)',
                  caseSensitive: false,
                ),
                fn.from,
                fn.to,
              ),
          ];
          if (forward.isEmpty) continue;
          final List<(int, int)> uses = <(int, int)>[
            ...sites(RegExp(vp, caseSensitive: false), fn.from, fn.to),
            ...sites(
              RegExp('[\$@]$a(?![\\w:])', caseSensitive: false),
              fn.from,
              fn.to,
            ),
          ];
          final bool onlyForwarded = uses.every(
            ((int, int) u) =>
                forward.any(((int, int) f) => u.$1 >= f.$1 && u.$2 <= f.$2),
          );
          if (!onlyForwarded) continue;
          launchers[key] = (program: p, args: a);
          changed = true;
          break;
        }
        if (launchers.containsKey(key)) break;
      }
    }
  }
  return launchers;
}

/// [at] 处的 git 程序名最里层的括号是 PowerShell 哈希表 `@{`（含 `[ordered]@{`）。
bool _psInHashtable(String src, List<bool> nonCode, int at) {
  int depth = 0;
  for (int i = at - 1; i >= 0; i--) {
    if (nonCode[i]) continue;
    final String c = src[i];
    if (')]}'.contains(c)) {
      depth++;
    } else if ('([{'.contains(c)) {
      if (depth == 0) return c == '{' && i > 0 && src[i - 1] == '@';
      depth--;
    }
  }
  return false;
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
    if (_inLineComment(src, m.start)) continue;
    final String line = _lineAt(src, m.start);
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
        // 配置文件指向空设备：git 一份配置都不读，什么也定义不了。
        if (m.group(1) != 'PARAMETERS' &&
            v.literal &&
            RegExp(r'^(?:/dev/null|NUL)$').hasMatch(v.text)) {
          continue;
        }
        scan.problems.add(
          'GIT_CONFIG_${m.group(1)} 换掉 / 塞进整份 git 配置，扫描看不到里面定义了什么：$line',
        );
    }
  }
  for (final (String n, int at, _Element raw, String line) in keys) {
    final String? key = _configKeyName(raw.text, literal: raw.literal);
    if (key == null) {
      scan.problems.add('认不出 GIT_CONFIG_KEY_$n 的键名：$line');
      continue;
    }
    final List<(int, _Element)> vs = values[n] ?? <(int, _Element)>[];
    final (int, _Element)? v = vs
        .where(((int, _Element) e) => e.$1 > at)
        .firstOrNull;
    scan.writes.add(
      GitConfigWrite(
        key,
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
///
/// [imported]：别的文件推出来的公共转发包装（[_scanWrapperCalls]）。
/// [registered]：本文件登记过、能直接收下整条 git 命令行的包装名
/// （[_gitCommandLineWrappers]，[_settleCommandLineReleases]）。
/// [path]：文件在仓库里的路径，按语言分流只属于某种语言的扫描（Rust
/// [_scanRustCommandArgs]、PowerShell [_scanProcessStartInfo]；为空（解析器自测的
/// 夹具）时都扫），并决定登记能不能生效（只有 `.dart` 文件的登记按
/// [_registeredWrapperDefects] 核实，别的一律红）。
GitConfigScan scanGitConfigRegistrations(
  String text, {
  GitWrappers imported = const <String, Set<GitForward>>{},
  Set<String> registered = const <String>{},
  String path = '',
}) {
  final GitConfigScan scan = GitConfigScan();
  // 通篇不提 git 的文件起不了 git，也写不了 GIT_CONFIG_*。
  if (!RegExp('git', caseSensitive: false).hasMatch(text)) return scan;
  final String source = text.replaceAll('\r\n', '\n');
  for (final (String line, int start) in _logicalLinesAt(source)) {
    _scanShellLine(line, start, source, scan);
  }
  _scanArgLists(source, scan);
  _scanOpaqueArgSources(source, scan);
  // `Command::new("git")` 链只在 Rust 源码里扫（Rust 的转发先推出来，包装调用点
  // 才按它判）。
  if (path.isEmpty || path.endsWith('.rs')) _scanRustCommandArgs(source, scan);
  _scanGitProgramArgs(source, scan);
  _scanWrapperCalls(source, scan, imported);
  _settleCommandLineReleases(
    source,
    scan,
    registered,
    dart: path.endsWith('.dart'),
  );
  _scanEnvInjection(source, scan);
  // `$psi.FileName = 'git'` / `.Arguments = "…"` 是 PowerShell 用 .NET
  // ProcessStartInfo 起进程的写法，只在 PowerShell 脚本里扫。
  if (path.isEmpty || path.endsWith('.ps1') || path.endsWith('.psm1')) {
    _scanProcessStartInfo(source, scan);
  }
  // 命令模式里交出去的 git 程序名只按 PowerShell 的词法认得准（裸词 `git` 在别的
  // 语言里是名字），只在 PowerShell 脚本里扫，空路径的夹具也不扫。
  if (path.endsWith('.ps1') || path.endsWith('.psm1')) {
    _scanPsGitConsumers(source, scan);
  }
  // 同一处展开可能既按参数表（[_scanOpaqueArgSources]）又按包装绑定
  // （[_scanWrapperCalls]）判到，同一条问题只报一次。
  final List<String> unique = scan.problems.toSet().toList();
  scan.problems
    ..clear()
    ..addAll(unique);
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
    <String, Map<String, String>>{
      // 测试夹具里一段 workflow YAML 的注释，说的是 checkout 不把 token 持久化进
      // git 配置文件；不是路径。
      // 键与行原文逐字相同；`.git` 与 `/config` 拆成两段相邻字面量，免得本文件
      // 这几行自己被同一条规则扫到。
      'fushi/test/tools/ci_independent_checks_guard_test.dart':
          <String, String>{
            r"'        # 本 job 的 token 能写：不把它留在 .git"
                    r"/config（规则 4，checkout 持久化）。\n'":
                'YAML 夹具里的注释文字',
          },
      // 守卫报给人看的说明文字，提到 checkout 会把 token 留在 git 配置文件里；
      // 本文件只读 workflow，不碰任何 git 目录。
      'fushi/tool/test_flow/ci_step_independence.dart': <String, String>{
        "'只用 token 拉代码；持久化进 .git"
                "/config 的凭据按「checkout 持久化」另算',":
            '报错说明文字',
        "'token 留在 .git"
                "/config）';":
            '报错说明文字',
      },
      // 临时目录里一个裸仓库（冒充云端信箱）的服务端钩子：把一次推送卡住，好在中途
      // 换代。只在 systemTemp 下，碰不到本仓的 .git。
      'fushi/test/tools/sched_cloud_test.dart': <String, String>{
        r"final String hook = '${mailbox()}/hooks"
                r"/pre-receive';":
            '临时裸仓库的夹具钩子',
      },
      // Claude Code 的用户级钩子目录 ~/.claude/hooks，不是 git 的钩子目录。
      'tool/claude_hooks/ci_red_watch.mjs': <String, String>{
        'const installedIn = (claudeDir) => path.join(claudeDir, '
                "'hooks', HOOK_FILE);":
            'Claude Code 的钩子目录',
      },
      'tool/claude_hooks/install_ci_red_sweep.ps1': <String, String>{
        r'$script = Join-Path $env:USERPROFILE '
                r"'.claude\hooks\ci_red_watch.mjs'":
            'Claude Code 的钩子目录',
      },
      // 种子脚本 worktree_seed.dart 的子命令名（把 Dart 构建钩子要下载的东西先拷好），
      // 不是 git 的钩子目录。
      'fushi/tool/sched/sched_local_checkouts.dart': <String, String>{
        "'hook"
                "s',":
            '种子脚本的子命令名',
      },
    };

/// 直接碰 git 钩子目录或 git 配置文件的地方（绕过 `git config` 与 install.sh）：
///  - 同一文件里既取了 git 目录（[_gitDirAccess]），又出现 `hooks` 路径段
///    （[_hooksSegment]）——取目录再拼钩子路径，不管中间经过几个变量；
///  - 一行里把 git 目录与 `hooks` / `config` 拼成路径（[_gitDirFileLine]）。
/// 注释行不算。返回命中的行（去掉首尾空白）。
///
/// 三条正则的每个分支都含字面量 `hooks` / `config`（[_hooksSegment] 只有
/// `hooks`），[_gitDirAccess] 的每个分支都含 `git`：先按这些字面量筛文件和行，
/// 只对筛剩的跑正则。判据不变——筛掉的行不可能被任何一条命中；而
/// [_gitDirFileLine] 开头的 `[\w$]*` / `\w*` 在每个位置都要试，全仓逐行直接跑要
/// 几十秒。
List<String> findGitDirWrites(String source) {
  final List<String> hits = <String>[];
  if (!source.contains('hooks') && !source.contains('config')) return hits;
  final List<String> code = _logicalLines(source)
      .map((String l) => l.trim())
      .where((String l) => l.isNotEmpty && !l.startsWith('#'))
      .toList();
  final bool takesGitDir =
      source.contains('git') &&
      code.any((String l) => l.contains('git') && _gitDirAccess.hasMatch(l));
  for (final String line in code) {
    final bool hooks = line.contains('hooks');
    if (!hooks && !line.contains('config')) continue;
    if ((takesGitDir && hooks && _hooksSegment.hasMatch(line)) ||
        _gitDirFileLine.hasMatch(line)) {
      hits.add(line);
    }
  }
  return hits;
}
