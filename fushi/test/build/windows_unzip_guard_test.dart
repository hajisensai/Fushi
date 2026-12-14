// tests-for-changes: .github/actions/**
// tests-for-changes: .github/workflows/**

import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart' as ci;

/// BUG-6148：20261207 起的 GitHub Windows 镜像（windows-2022 / windows-2025-vs2026）PATH 上
/// 没有 `unzip` 了（actions/runner-images#15504）。在 Windows job 上要它的：
/// `subosito/flutter-action`（setup.sh 解 Flutter SDK，缺了 exit 127）、`run:` 里直接调
/// `unzip` 的步骤、调 `unzip` 的本地 composite action（`native-artifact-store` 缺了会把恢复
/// 当成「没命中」静默从源码重编）。临时兼容层是 `../.github/actions/ensure-unzip`（文件头写明
/// 清理条件），这里守它不被漏掉：
///  1. 要 unzip 的本地 composite action（`run:` 里调 `unzip`、用 flutter-action，或经另一个
///     要 unzip 的本地 composite）自己在第一次要之前先跑 ensure-unzip（调用方不必记得，
///     Linux / macOS 上它是空步）；
///  2. 可能跑在 Windows 上的 workflow job（`runs-on` 含 windows，或是表达式、看不出来），
///     第一次要 unzip 之前先跑 ensure-unzip——直接跑，或经一个先跑了它的本地 composite
///     （如 `setup-fushi-flutter`：它在 flutter-action 之前跑 ensure-unzip）。
/// composite 的判定按调用关系传递：`uses: ./.github/actions/<名>` 这一步要不要 unzip、有没有
/// 先装好，取决于那个 action 自己的步骤序列。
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

  const String localPrefix = './.github/actions/';

  /// 一段步骤序列对 unzip 的净效果：先装好（[_Unzip.ensures]）、先要（[_Unzip.needs]，
  /// [_Unzip] 里带第一个要它的步骤名），或都不碰（null）。本地 composite 按 [actions] 递归展开。
  _Unzip? effect(List<ci.CiStep> sequence, Map<String, ci.CiJob> actions) {
    for (final ci.CiStep s in sequence) {
      final String? uses = s.uses;
      if (uses == ensure) return const _Unzip.ensures();
      if (runsUnzip(s) ||
          (uses?.startsWith('subosito/flutter-action@') ?? false)) {
        return _Unzip.needs(uses ?? s.name);
      }
      if (uses != null && uses.startsWith(localPrefix)) {
        final ci.CiJob? local = actions[uses.substring(localPrefix.length)];
        if (local == null) continue;
        final _Unzip? inner = effect(local.sequence, actions);
        if (inner == null) continue;
        return inner.ensured ? inner : _Unzip.needs('$uses → ${inner.step}');
      }
    }
    return null;
  }

  bool mayRunOnWindows(ci.CiJob j) {
    final String? on = j.runsOn;
    if (on == null) return false;
    return on.toLowerCase().contains('windows') || on.contains(r'${{');
  }

  List<String> compositeViolations(Map<String, ci.CiJob> actions) => <String>[
    for (final MapEntry<String, ci.CiJob> a in actions.entries)
      if (a.key != 'ensure-unzip')
        if (effect(a.value.sequence, actions) case _Unzip(
          ensured: false,
          :final String step,
        ))
          '.github/actions/${a.key}: 「$step」要 unzip，之前没有 uses: $ensure',
  ];

  List<String> workflowViolations(
    Map<String, ci.CiWorkflow> workflows,
    Map<String, ci.CiJob> actions,
  ) => <String>[
    for (final ci.CiWorkflow w in workflows.values)
      for (final ci.CiJob j in w.jobs)
        if (mayRunOnWindows(j))
          if (effect(j.sequence, actions) case _Unzip(
            ensured: false,
            :final String step,
          ))
            '.github/workflows/${w.file} 的 ${j.id}（runs-on: ${j.runsOn}）：'
                '「$step」要 unzip，之前没有 uses: $ensure',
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
      containsAll(<String>[
        'native-artifact-store',
        'setup-fushi-anki-sync',
        'setup-fushi-flutter',
      ]),
      reason: '已知要 unzip 的 action 不在了：规则对着空集合',
    );
    for (final String name in <String>[
      'native-artifact-store',
      'setup-fushi-anki-sync',
      'setup-fushi-flutter',
    ]) {
      expect(
        effect(actions[name]!.sequence, actions)?.ensured,
        isTrue,
        reason: '$name 要先跑 ensure-unzip',
      );
    }
    expect(compositeViolations(actions), isEmpty);
  });

  test('可能跑在 Windows 上的 job 先跑 ensure-unzip，再用 flutter-action / unzip', () {
    final Map<String, ci.CiWorkflow> workflows = ci.readCiWorkflows(repo);
    final Map<String, ci.CiJob> actions = ci.readCiCompositeActions(repo);
    final List<String> covered = <String>[
      for (final ci.CiWorkflow w in workflows.values)
        for (final ci.CiJob j in w.jobs)
          if (mayRunOnWindows(j) &&
              (effect(j.sequence, actions)?.ensured ?? false))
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
    expect(workflowViolations(workflows, actions), isEmpty);
  });

  test('变异：拿掉 ensure-unzip 两条规则都会红；经 composite 的间接引用按调用关系判', () {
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
    }, const <String, ci.CiJob>{});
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
      }, const <String, ci.CiJob>{}),
      isEmpty,
    );

    // 经本地 composite：先装好的 composite 让后面的 flutter-action 合规；自己要 unzip
    // 却没装的 composite 让调用它的 job 和它自己都红。
    const String viaComposite = '''
name: t
on: pull_request
jobs:
  good:
    runs-on: windows-2022
    steps:
      - uses: ./.github/actions/setup-ok
      - uses: subosito/flutter-action@1a449444c387b1966244ae4d4f8c696479add0b2 # v2.23.0
  bad:
    runs-on: windows-2022
    steps:
      - uses: ./.github/actions/setup-bad
''';
    const String setupOk = '''
name: ok
runs:
  using: composite
  steps:
    - uses: ./.github/actions/ensure-unzip
    - uses: subosito/flutter-action@1a449444c387b1966244ae4d4f8c696479add0b2 # v2.23.0
''';
    const String setupBad = '''
name: bad
runs:
  using: composite
  steps:
    - uses: subosito/flutter-action@1a449444c387b1966244ae4d4f8c696479add0b2 # v2.23.0
''';
    final Map<String, ci.CiJob> localActions = <String, ci.CiJob>{
      'setup-ok': ci.parseCiCompositeAction('setup-ok', setupOk),
      'setup-bad': ci.parseCiCompositeAction('setup-bad', setupBad),
    };
    final List<String> viaBad = workflowViolations(<String, ci.CiWorkflow>{
      't.yml': ci.parseCiWorkflow('t.yml', viaComposite),
    }, localActions);
    expect(viaBad, hasLength(1));
    expect(viaBad.single, contains(' bad（'));
    expect(compositeViolations(localActions), hasLength(1));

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

/// 一段步骤序列对 unzip 的净效果（见 `effect`）。
final class _Unzip {
  const _Unzip.ensures() : ensured = true, step = '';
  const _Unzip.needs(this.step) : ensured = false;

  final bool ensured;

  /// 第一个要 unzip 的步骤（[ensured] 为 false 时）。
  final String step;
}
