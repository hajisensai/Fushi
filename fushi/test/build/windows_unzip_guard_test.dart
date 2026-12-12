// tests-for-changes: .github/actions/**
// tests-for-changes: .github/workflows/**

import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart' as ci;

/// BUG-6044：20261207 起的 GitHub Windows 镜像（windows-2022 / windows-2025-vs2026）PATH 上
/// 没有 `unzip` 了（actions/runner-images#15504）。在 Windows job 上要它的：
/// `subosito/flutter-action`（setup.sh 解 Flutter SDK，缺了 exit 127）、`run:` 里直接调
/// `unzip` 的步骤、调 `unzip` 的本地 composite action（`native-artifact-store` 缺了会把恢复
/// 当成「没命中」静默从源码重编）。临时兼容层是 `../.github/actions/ensure-unzip`（文件头写明
/// 清理条件），这里守它不被漏掉：
///  1. 调 `unzip` 的本地 composite action 自己在第一次调用之前先跑 ensure-unzip（调用方不必
///     记得，Linux / macOS 上它是空步）；
///  2. 可能跑在 Windows 上的 workflow job（`runs-on` 含 windows，或是表达式、看不出来），
///     第一次用 flutter-action 或在 `run:` 里调 `unzip` 之前先跑 ensure-unzip。
/// 每条规则对一份合成的 workflow / action 各做一次变异，确认判定真的会红。
void main() {
  /// 测试 cwd 恒为 `fushi/`。
  const String repo = '..';
  const String ensure = './.github/actions/ensure-unzip';
  final RegExp callsUnzip = RegExp(r'(^|[\s;&|(`$])unzip(\s|$)');

  bool runsUnzip(ci.CiStep s) =>
      s.isRun &&
      s.script.any(
        (String l) => !l.trimLeft().startsWith('#') && callsUnzip.hasMatch(l),
      );

  bool needsUnzip(ci.CiStep s) =>
      runsUnzip(s) || (s.uses?.startsWith('subosito/flutter-action@') ?? false);

  bool mayRunOnWindows(ci.CiJob j) {
    final String? on = j.runsOn;
    if (on == null) return false;
    return on.toLowerCase().contains('windows') || on.contains(r'${{');
  }

  /// [job] 里第一个要 unzip 的步骤（[needs] 判定）之前有没有 ensure-unzip；没有要 unzip 的步骤
  /// 返回 null，否则返回第一个违规步骤的名字（合规为空串）。
  String? violation(ci.CiJob job, bool Function(ci.CiStep) needs) {
    for (final ci.CiStep s in job.sequence) {
      if (s.uses == ensure) return '';
      if (needs(s)) return s.uses ?? s.name;
    }
    return null;
  }

  List<String> compositeViolations(Map<String, ci.CiJob> actions) => <String>[
    for (final MapEntry<String, ci.CiJob> a in actions.entries)
      if (a.key != 'ensure-unzip')
        if (violation(a.value, runsUnzip) case final String v when v.isNotEmpty)
          '.github/actions/${a.key}: 「$v」调 unzip，之前没有 uses: $ensure',
  ];

  List<String> workflowViolations(
    Map<String, ci.CiWorkflow> workflows,
  ) => <String>[
    for (final ci.CiWorkflow w in workflows.values)
      for (final ci.CiJob j in w.jobs)
        if (mayRunOnWindows(j))
          if (violation(j, needsUnzip) case final String v when v.isNotEmpty)
            '.github/workflows/${w.file} 的 ${j.id}（runs-on: ${j.runsOn}）：'
                '「$v」要 unzip，之前没有 uses: $ensure',
  ];

  test('ensure-unzip 只在 Windows 上、PATH 上没有 unzip 时才装，版本钉死', () {
    final ci.CiJob action = ci.readCiCompositeActions(repo)['ensure-unzip']!;
    final ci.CiStep step = action.sequence.single;
    expect(step.condition, contains("runner.os == 'Windows'"));
    final String script = step.script.join('\n');
    expect(script, contains('command -v unzip'));
    expect(
      script,
      matches(RegExp(r'choco install unzip --version \d+(\.\d+)+ ')),
      reason: '版本要钉死：没钉的 choco install 拿到哪一版取决于社区源当天的状态',
    );
  });

  test('调 unzip 的本地 composite action 先跑 ensure-unzip', () {
    final Map<String, ci.CiJob> actions = ci.readCiCompositeActions(repo);
    expect(
      actions.keys,
      containsAll(<String>['native-artifact-store', 'setup-fushi-anki-sync']),
      reason: '已知调 unzip 的两个 action 不在了：规则对着空集合',
    );
    expect(compositeViolations(actions), isEmpty);
  });

  test('可能跑在 Windows 上的 job 先跑 ensure-unzip，再用 flutter-action / unzip', () {
    final Map<String, ci.CiWorkflow> workflows = ci.readCiWorkflows(repo);
    final List<String> covered = <String>[
      for (final ci.CiWorkflow w in workflows.values)
        for (final ci.CiJob j in w.jobs)
          if (mayRunOnWindows(j) && violation(j, needsUnzip) == '')
            '${w.file}/${j.id}',
    ];
    // 规模哨兵：判定写坏（比如 runs-on 读不到）会让下面的断言对着空集合恒绿。
    expect(
      covered,
      containsAll(<String>[
        'build-multiplatform.yml/windows',
        'golden-tests.yml/goldens',
        'release-desktop.yml/windows',
        'release-server.yml/windows',
      ]),
    );
    expect(workflowViolations(workflows), isEmpty);
  });

  test('变异：拿掉 ensure-unzip 两条规则都会红', () {
    const String workflow = '''
name: t
on: pull_request
jobs:
  win:
    runs-on: windows-2022
    steps:
      - uses: actions/checkout@v6
      - uses: subosito/flutter-action@1a449444c387b1966244ae4d4f8c696479add0b2 # v2.23.0
        if: \${{ success() }}
  direct:
    runs-on: \${{ matrix.os }}
    steps:
      - name: Unpack
        run: |
          curl -o a.zip https://example.invalid/a.zip
          unzip -q a.zip -d out
  linux:
    runs-on: ubuntu-latest
    steps:
      - uses: subosito/flutter-action@1a449444c387b1966244ae4d4f8c696479add0b2 # v2.23.0
''';
    final ci.CiWorkflow w = ci.parseCiWorkflow('t.yml', workflow);
    final List<String> bad = workflowViolations(<String, ci.CiWorkflow>{
      't.yml': w,
    });
    expect(bad, hasLength(2));
    expect(bad.join('\n'), allOf(contains(' win（'), contains(' direct（')));

    const String fixed = '''
name: t
on: pull_request
jobs:
  win:
    runs-on: windows-2022
    steps:
      - uses: actions/checkout@v6
      - uses: ./.github/actions/ensure-unzip
        if: \${{ success() }}
      - uses: subosito/flutter-action@1a449444c387b1966244ae4d4f8c696479add0b2 # v2.23.0
        if: \${{ success() }}
''';
    expect(
      workflowViolations(<String, ci.CiWorkflow>{
        't.yml': ci.parseCiWorkflow('t.yml', fixed),
      }),
      isEmpty,
    );

    const String action = '''
name: a
runs:
  using: composite
  steps:
    - name: Unpack
      shell: bash
      run: unzip -q "\$zip" -d "\$dest"
''';
    expect(
      compositeViolations(<String, ci.CiJob>{
        'a': ci.parseCiCompositeAction('a', action),
      }),
      hasLength(1),
    );
  });
}
