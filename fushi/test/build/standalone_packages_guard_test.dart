// tests-for-changes: **/pubspec.yaml
// tests-for-changes: **/pubspec.lock
// tests-for-changes: packages/*/*
// 守卫：packages/ 下每个包要么参加根 pub workspace 的统一求解，要么登记在
// tool/pub_get_standalone.sh 里各自求解——没有第三种状态；各自求解的包在每个
// 「装依赖」的入口都真的被解析。
//
// 背景：packages/fushi_lints（analyzer 插件）要的 analyzer 大版本由分析服务器定，
// 应用侧代码生成器（drift_dev 一族）要的由它们各自定，放进同一次求解会互相卡死
// （2026-11-28：fushi_lints 要 analyzer 14，fushi_core 钉的 drift_dev 2.34.5 要
// analyzer 13，整个 workspace 无解）。所以它退出 workspace，有自己入库的 lock。
// 退出之后最容易坏的是「某个入口忘了解析它」：门 / 包测试在那条路上找不到依赖。
//
// 纯 dart:io，不依赖 Flutter 运行时。

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/ci_step_independence.dart';
import '../../tool/test_flow/ci_workflows.dart';
import '../../tool/test_flow/git_bash.dart';
import '../helpers/workflow_yaml.dart' show ciRepoRoot;
import '../helpers/workspace_pubspec.dart';

const String _script = 'tool/pub_get_standalone.sh';

/// 会「装依赖」的入口：每个都必须调 [_script]（清单只在脚本里写一次）。
const Map<String, String> _resolvers = <String, String>{
  'tool/bootstrap.ps1': 'Windows 本机 bootstrap（tool/setup_worktree.ps1 调它）',
  'tool/bootstrap.sh': 'Linux / macOS 本机 bootstrap',
  'pubspec.yaml': 'melos bootstrap 的 post 钩子',
  'fushi/tool/dist_test/worker_prepare.sh': 'dist worker 的 prepare',
  'packages/fushi_lints/tool/ci_gate.sh': 'CI 上 fushi_lints 门的入口',
  // 快门的 affected-tests 跑 pre_push_check，它要 `gate.dart --list-mounts`。
  '.github/workflows/main.yml': 'CI 快门的受影响测试（pre_push_check 列 fushi_lints 挂载点）',
  // 格式化器按「文件属于哪个包」取语言版本：各自求解的包没解析时，它只找得到根
  // package_config，把文件算给根包 fushi_workspace、按根包的语言版本排版，和本机
  // （bootstrap 解析过）排出来的不是同一种风格。
  '.github/workflows/history-guard.yml':
      'CI 的 dart format 门（tool/dart_format.sh）',
  'tool/analyze_standalone.sh': 'CI 上各自求解的包的 analyze（main.yml 快门等）',
};

/// 跑 `tool/analyze_standalone.sh` 的 CI 步骤：workflow → 这一步是不是快门步骤（本 workflow
/// 跑了它就跑、红了就红，判据见 [_gateStepProblem]）。
/// 各自求解的包不在 `fushi/` 的 `flutter analyze` 里，插件包自己也不在挂载点分析里（2026-12：
/// fushi_lints/lib 的 analyze 红一路带进 develop，PR 上没有任何一步报）。
const Map<String, bool> _analyzeSteps = <String, bool>{
  // PR 快门：每条碰 fushi/ 或 packages/ 的 PR 都跑，不看 packages/ 有没有改动。
  '.github/workflows/main.yml': true,
  // 改 tool/** 的 PR（tool/barrel_imports、tool/symindex 不触发 main.yml）。
  '.github/workflows/ci-config-gate.yml': true,
  // 合并后的 develop 与直推（只在 checks 那一片跑）。
  '.github/workflows/release.yml': false,
};

/// 一行是不是在**调** [_script]：命令位置（行首、workflow 步骤的 `run:` 之后，或
/// `&&` 之后）上的 `bash` / PowerShell 的 `& $gitBash`，紧跟脚本路径。报错文字、
/// 注释、echo 里提到这个文件名的不算（tool/bootstrap.ps1 的 throw 文字里就有它）。
final RegExp _call = RegExp(
  r'(?:^(?:run:)?|&&)\s*(?:bash|&\s*\$gitBash)\s+"?[^\s"]*tool/pub_get_standalone\.sh'
  r'(?=["\s]|$)',
);

bool _callsScript(String line) => _call.hasMatch(line.trim());

/// [_script] 里 `standalone_packages=( … )` 列出的仓库相对路径。
List<String> _standalone(String script) {
  final RegExpMatch? block = RegExp(
    r'^standalone_packages=\(\n((?:.*\n)*?)\)$',
    multiLine: true,
  ).firstMatch(script);
  if (block == null) fail('$_script 里找不到 standalone_packages=( … ) 清单');
  return <String>[
    for (final String line in block[1]!.split('\n'))
      if (line.trim().isNotEmpty && !line.trim().startsWith('#')) line.trim(),
  ];
}

/// 一个依赖条件：本步骤要的准备步骤成功了（`steps.<id>.outcome == 'success'`）。
final RegExp _dependency = RegExp(
  r"^steps\.[A-Za-z0-9_-]+\.outcome == 'success'$",
);

/// 快门步骤 [step] 哪里会让它「不一定跑 / 红了也不算红」；null = 没有。
///
/// 快门步骤不带 `continue-on-error:`；`if:` 只许写「前面的步骤红了也跑」（`!cancelled()` /
/// `always()`）加它要的准备步骤成功：不挂计划 / 事件 / 路径条件，本 workflow 跑了它就跑。
/// 不写 `if:` 也不行——那是隐式 `success()`，同 job 前面任何一个检查红了它就被跳过、结论
/// 不存在（ci_step_independence.dart 规则 1、2；这一步当初不写 if 合进 develop，被那条守卫
/// 判红，2026-12-03）。
String? _gateStepProblem(CiStep step) {
  if (step.continueOnError) return 'continue-on-error';
  final String? condition = step.condition;
  if (condition == null || ciStatusOf(condition) != CiStatus.runs) {
    return 'if 不是「!cancelled() / always() && 依赖步骤成功」：$condition';
  }
  for (final String part in ciConditionConjuncts(condition)) {
    if (part == '!cancelled()' || part == 'always()') continue;
    // 同一命令分配给静态矩阵里唯一的一片，整轮仍必跑一次。
    // 两个相互矛盾的片号不能逐项放行，必须确认完整选择条件。
    if (step.singleLaneConditions.contains(part) && step.selection == null) {
      continue;
    }
    if (!_dependency.hasMatch(part)) return 'if 带了依赖以外的条件：$part';
  }
  return null;
}

/// [workflow] 里跑 `tool/analyze_standalone.sh` 的步骤。
List<CiStep> _analyzeStepsOf(CiWorkflow workflow) => <CiStep>[
  for (final CiJob job in workflow.jobs)
    for (final CiStep s in job.steps)
      if (s.commands.contains('bash tool/analyze_standalone.sh')) s,
];

void main() {
  // 测试的 cwd 是 fushi/，仓库根在上一级。
  String read(String repoPath) =>
      File('../$repoPath').readAsStringSync().replaceAll('\r\n', '\n');

  // 路径照测试的 cwd 写全（../tool/…）：ci-config-gate.yml 按这个字样挑「守着根 tool/
  // 脚本」的测试，改那个脚本的 PR 才会跑到本文件。
  final List<String> standalone = _standalone(
    File(
      '../tool/pub_get_standalone.sh',
    ).readAsStringSync().replaceAll('\r\n', '\n'),
  );
  final WorkspacePubspec workspace = WorkspacePubspec.load();

  test('每个带 pubspec 的包（packages/ 下全部 + tool/dart_format.sh 排版范围内全部）：'
      'workspace 成员，或登记为各自求解，二者恰居其一', () {
    // 排版范围取自 tool/dart_format.sh 的 out_of_scope 清单（只写一次）：范围内
    // 第三种状态的包（有 pubspec、没人解析）会被格式化器算给根包，本机解析过它的
    // 人和 CI 排出两种风格（2026-11-29：tool/symindex、tool/barrel_imports）。
    final RegExpMatch? scope = RegExp(
      r'^out_of_scope=\(\n((?:.*\n)*?)\)$',
      multiLine: true,
    ).firstMatch(read('tool/dart_format.sh'));
    expect(
      scope,
      isNotNull,
      reason: 'tool/dart_format.sh 里找不到 out_of_scope 清单',
    );
    final List<String> excludes = <String>[
      for (final String line in scope![1]!.split('\n'))
        if (line.trim().isNotEmpty) line.trim().replaceAll("'", ''),
    ];
    expect(excludes, isNotEmpty);
    final ProcessResult tracked = Process.runSync('git', <String>[
      'ls-files',
      '--',
      '**/pubspec.yaml',
      ...excludes,
    ], workingDirectory: '..');
    expect(tracked.exitCode, 0, reason: '${tracked.stderr}');
    final List<String> inFormatScope = <String>[
      for (final String line in (tracked.stdout as String).split('\n'))
        if (line.trim().isNotEmpty)
          line.trim().substring(0, line.trim().length - '/pubspec.yaml'.length),
    ];
    expect(inFormatScope, contains('tool/symindex'), reason: '排版范围的枚举塌了');
    final List<String> packages = <String>{
      for (final FileSystemEntity e in Directory('../packages').listSync())
        if (e is Directory && File('${e.path}/pubspec.yaml').existsSync())
          'packages/${e.uri.pathSegments.lastWhere((String s) => s.isNotEmpty)}',
      ...inFormatScope,
    }.toList()..sort();
    expect(packages.length, greaterThanOrEqualTo(20), reason: '枚举塌了：实测 27 个包');
    expect(standalone, isNotEmpty);
    expect(packages, containsAll(standalone), reason: '登记了不存在的包');

    for (final String package in packages) {
      final String pubspec = read('$package/pubspec.yaml');
      final bool member = workspace.members.contains(package);
      final bool resolvesInWorkspace = RegExp(
        r'^resolution:\s*workspace\s*$',
        multiLine: true,
      ).hasMatch(pubspec);
      if (standalone.contains(package)) {
        expect(member, isFalse, reason: '$package 登记为各自求解，却还列在根 workspace 里');
        expect(
          resolvesInWorkspace,
          isFalse,
          reason: '$package 登记为各自求解，pubspec 却写着 resolution: workspace',
        );
      } else {
        expect(
          member && resolvesInWorkspace,
          isTrue,
          reason:
              '$package 既不是完整的 workspace 成员（根 pubspec 的 workspace: 列表 + '
              '自己的 resolution: workspace），也没登记在 $_script：它的依赖没人解析',
        );
      }
    }
  });

  test('各自求解的包的 pubspec.lock 入库', () {
    for (final String package in standalone) {
      final ProcessResult tracked = Process.runSync('git', <String>[
        'ls-files',
        '--error-unmatch',
        '$package/pubspec.lock',
      ], workingDirectory: '..');
      expect(
        tracked.exitCode,
        0,
        reason:
            '$package/pubspec.lock 没被 git 追踪（.gitignore 的 packages/*/pubspec.lock '
            '要给它开例外）：不入库的话 CI 每次全新解析，门与包测试跑的版本没人钉',
      );
    }
  });

  // 用真脚本、在一个临时仓库里跑：自检写在脚本里，只查脚本文本抓不到「判错了目录」。
  test('tool/dart_format.sh 自检：范围内有包没解析就拒绝，不拿别的包的语言版本排版', () {
    final Directory repo = Directory.systemTemp.createTempSync(
      'fushi_dart_format_selfcheck_',
    );
    addTearDown(() => repo.deleteSync(recursive: true));
    void write(String path, String text) => File('${repo.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    ProcessResult git(List<String> args) =>
        Process.runSync('git', args, workingDirectory: repo.path);

    write('tool/dart_format.sh', read('tool/dart_format.sh'));
    write('pubspec.yaml', 'name: root\nworkspace:\n  - member\n');
    write('member/pubspec.yaml', 'name: member\nresolution: workspace\n');
    write('member/lib/a.dart', 'void a() {}\n');
    write('alone/pubspec.yaml', 'name: alone\n');
    write('alone/lib/b.dart', 'void b() {}\n');
    // 范围外的包没解析不算数。
    write('third_party/vendored/pubspec.yaml', 'name: vendored\n');
    expect(git(<String>['init', '-q']).exitCode, 0);
    expect(git(<String>['add', '-A']).exitCode, 0);

    const String config = '{"configVersion": 2, "packages": []}';
    ProcessResult check() => Process.runSync(resolveBash(), <String>[
      'tool/dart_format.sh',
      'check',
    ], workingDirectory: repo.path);

    final ProcessResult nothingResolved = check();
    expect(nothingResolved.exitCode, 2, reason: '${nothingResolved.stderr}');
    final String refused = '${nothingResolved.stderr}';
    expect(refused, contains('package not resolved: . '));
    expect(refused, contains('package not resolved: member '));
    expect(refused, contains('package not resolved: alone '));
    expect(refused, isNot(contains('third_party')));

    // 根解析了：成员跟着算解析，各自求解的那个还没有。
    write('.dart_tool/package_config.json', config);
    final ProcessResult standaloneMissing = check();
    expect(standaloneMissing.exitCode, 2);
    expect(
      '${standaloneMissing.stderr}',
      contains('package not resolved: alone '),
    );
    expect('${standaloneMissing.stderr}', isNot(contains('member')));

    write('alone/.dart_tool/package_config.json', config);
    final ProcessResult resolved = check();
    expect(
      '${resolved.stderr}',
      isNot(contains('package not resolved')),
      reason: '都解析了还拒绝',
    );
  });

  test('调用形状：命令位置上的 bash / Git Bash，提到文件名的文字不算', () {
    for (final String line in <String>[
      'bash tool/pub_get_standalone.sh',
      '  bash tool/pub_get_standalone.sh --enforce-lockfile',
      r'bash "$here/../../../tool/pub_get_standalone.sh" --enforce-lockfile',
      r'    & $gitBash tool/pub_get_standalone.sh',
      '        run: bash tool/pub_get_standalone.sh --enforce-lockfile',
      r'"$py" tool/x.py fetch && bash tool/pub_get_standalone.sh && bash ci/y.sh',
    ]) {
      expect(_callsScript(line), isTrue, reason: line);
    }
    for (final String line in <String>[
      r'    throw "tool/pub_get_standalone.sh failed (bash: $gitBash, exit 1)."',
      '# bash tool/pub_get_standalone.sh',
      '      # run: bash tool/pub_get_standalone.sh',
      '      # （tool/pub_get_standalone.sh）同样在这里各自解析。',
      'echo "run: bash tool/pub_get_standalone.sh"',
      'bash tool/other.sh # 不是 tool/pub_get_standalone.sh',
      'bash tool/pub_get_standalone.sh.bak',
    ]) {
      expect(_callsScript(line), isFalse, reason: line);
    }
  });

  test('各自求解的包的 analyze 进 CI：清单经 --list 取自 $_script，快门无条件跑', () {
    final ProcessResult listed = Process.runSync(resolveBash(), <String>[
      _script,
      '--list',
    ], workingDirectory: '..');
    expect(listed.exitCode, 0, reason: '${listed.stderr}');
    expect(
      <String>[
        for (final String line in (listed.stdout as String).split('\n'))
          if (line.trim().isNotEmpty) line.trim(),
      ],
      standalone,
      reason: '$_script --list 与 standalone_packages 清单不一致',
    );

    final String analyze = read('tool/analyze_standalone.sh');
    expect(
      analyze,
      contains('tool/pub_get_standalone.sh" --list'),
      reason: 'tool/analyze_standalone.sh 要从 $_script --list 取清单，不另抄一份',
    );
    expect(analyze, contains('analyze --fatal-infos'));

    final Map<String, CiWorkflow> workflows = readCiWorkflows(ciRepoRoot);
    for (final MapEntry<String, bool> e in _analyzeSteps.entries) {
      final List<CiStep> steps = _analyzeStepsOf(
        workflows[e.key.split('/').last]!,
      );
      expect(
        steps,
        hasLength(1),
        reason: '${e.key} 要恰好有一个跑 tool/analyze_standalone.sh 的步骤',
      );
      if (!e.value) continue;
      expect(
        _gateStepProblem(steps.single),
        isNull,
        reason:
            '${e.key} 里跑 tool/analyze_standalone.sh 的步骤不是快门步骤：if 只许写'
            "`\${{ !cancelled() && steps.<准备步骤>.outcome == 'success' }}`，"
            '不许 continue-on-error',
      );
    }
  });

  test('判据自检：快门步骤只许「红了也跑 + 准备步骤成功」，别的条件都不许', () {
    String? problemOf(String keys, {String strategy = ''}) {
      final CiWorkflow w = parseCiWorkflow(
        'x.yml',
        'on: pull_request\n'
            'jobs:\n'
            '  j:\n'
            '    runs-on: ubuntu-latest\n'
            '$strategy'
            '    steps:\n'
            '    - uses: actions/checkout@v6\n'
            '      id: checkout\n'
            '    - name: Analyze\n'
            '$keys'
            '      run: bash tool/analyze_standalone.sh\n',
      );
      return _gateStepProblem(_analyzeStepsOf(w).single);
    }

    const String matrix =
        '    strategy:\n      fail-fast: false\n      matrix:\n        shard: [0, 1]\n';
    const String once = '      if: \${{ !cancelled() && matrix.shard == 0 }}\n';
    expect(problemOf(once), isNotNull);
    expect(problemOf(once, strategy: matrix), isNull);
    expect(
      problemOf(once.replaceFirst('== 0', '== 2'), strategy: matrix),
      isNotNull,
    );
    expect(
      problemOf(
        once.replaceFirst('== 0', '== 0 && matrix.shard == 1'),
        strategy: matrix,
      ),
      isNotNull,
    );

    for (final String ok in <String>[
      "      if: \${{ !cancelled() && steps.checkout.outcome == 'success' }}\n",
      '      if: \${{ always() }}\n',
    ]) {
      expect(problemOf(ok), isNull, reason: ok);
    }
    for (final String bad in <String>[
      // 不写 if = 隐式 success()：前面的检查红了它就被跳过。
      '',
      '      if: \${{ success() }}\n',
      "      if: github.event_name == 'push'\n",
      "      if: \${{ !cancelled() && github.event_name == 'push' }}\n",
      "      if: \${{ !cancelled() && steps.plan.outputs.packages == 'true' }}\n",
      "      if: \${{ !cancelled() && steps.checkout.outcome == 'success' }}\n"
          '      continue-on-error: true\n',
    ]) {
      expect(problemOf(bad), isNotNull, reason: bad);
    }
  });

  test('$_script --print-dart：设了 FLUTTER_ROOT、PATH 上没有 flutter 也选中 SDK 自带的 dart', () {
    final Directory sdk = Directory.systemTemp.createTempSync('fushi_fake_sdk');
    addTearDown(() => sdk.deleteSync(recursive: true));
    final File dart = File('${sdk.path}/bin/dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
    if (!Platform.isWindows) {
      expect(Process.runSync('chmod', <String>['+x', dart.path]).exitCode, 0);
    }
    final String bash = Platform.isWindows
        ? resolveBash()
        : (Process.runSync('sh', <String>['-c', 'command -v bash']).stdout
                  as String)
              .trim();
    // PATH 只剩 bash 自己所在的目录（Windows：Git 的 bin/，没有 flutter），选择只能靠 FLUTTER_ROOT。
    final String path = Platform.isWindows
        ? File(bash).parent.path
        : '/usr/bin:/bin';
    // 脚本先认本 checkout 的 SDK 条目记录（<脚本>/../.dart_tool/fushi_flutter_root，
    // flutter_sdk_store.dart 写）：跑一份放在临时「仓库」里的副本，记录由本用例控制，
    // 不受真 checkout 的条目影响。
    final String repo = '${sdk.path}/repo';
    File(
      '../$_script',
    ).copySync((File('$repo/$_script')..createSync(recursive: true)).path);
    String printDart() {
      // Windows 上 FLUTTER_ROOT 是反斜杠路径（CI 的 flutter-action、bootstrap.ps1 都这么设），POSIX 上
      // 是正斜杠路径：两种都得原样认出来（2026-12：`${FLUTTER_ROOT//\//}` 把 POSIX 路径的 / 全删了）。
      final ProcessResult printed = Process.runSync(
        bash,
        <String>['$repo/$_script'.replaceAll(r'\', '/'), '--print-dart'],
        workingDirectory: repo,
        environment: <String, String>{'FLUTTER_ROOT': sdk.path, 'PATH': path},
      );
      expect(printed.exitCode, 0, reason: '${printed.stderr}');
      return (printed.stdout as String).trim();
    }

    final String fromRoot = '${sdk.path.replaceAll(r'\', '/')}/bin/dart';
    expect(printDart(), fromRoot, reason: '没有条目记录：选 FLUTTER_ROOT 的 dart');

    // 记录指向完整条目（清单最后写）：条目的 dart 胜过 FLUTTER_ROOT。
    final String entry = '${sdk.path.replaceAll(r'\', '/')}/entry';
    final File entryDart = File('$entry/bin/dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
    if (!Platform.isWindows) {
      expect(
        Process.runSync('chmod', <String>['+x', entryDart.path]).exitCode,
        0,
      );
    }
    File('$repo/.dart_tool/fushi_flutter_root')
      ..createSync(recursive: true)
      ..writeAsStringSync('$entry\n');
    expect(printDart(), fromRoot, reason: '条目没有清单（没建完）：不认，落回 FLUTTER_ROOT');
    File('$entry/bin/cache/fushi-sdk-entry.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    expect(printDart(), '$entry/bin/dart', reason: '完整条目优先于 FLUTTER_ROOT');

    // SDK 里有自带的 dart 就用它：启动器要先抢整份 SDK 的启动锁，抢不到会一声不吭地一直等（BUG-7125）。
    final File bundled =
        File(
            '$entry/bin/cache/dart-sdk/bin/dart${Platform.isWindows ? '.exe' : ''}',
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('#!/bin/sh\n');
    if (!Platform.isWindows) {
      Process.runSync('chmod', <String>['+x', bundled.path]);
    }
    File('../tool/git_hooks/git_env.sh').copySync(
      (File(
        '$repo/tool/git_hooks/git_env.sh',
      )..createSync(recursive: true)).path,
    );
    expect(printDart(), bundled.path, reason: '条目自带的 dart 胜过它的启动器');

    final String analyze = read('tool/analyze_standalone.sh');
    expect(
      analyze,
      contains('tool/pub_get_standalone.sh" --print-dart'),
      reason:
          'tool/analyze_standalone.sh 要经 $_script --print-dart 取 dart，SDK 选择不另抄一份',
    );
    expect(analyze, isNot(contains('FLUTTER_ROOT')));
  });

  test('每个装依赖的入口都调 $_script', () {
    for (final MapEntry<String, String> e in _resolvers.entries) {
      expect(
        read(e.key).split('\n').any(_callsScript),
        isTrue,
        reason: '${e.key}（${e.value}）没有调 $_script：这条路上各自求解的包没被解析',
      );
    }
  });
}
