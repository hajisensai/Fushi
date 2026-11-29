// 对齐守卫：CI 上「每推必跑」的 job 与 tool/pre_push_check.dart 的步骤一一对账。
//
// 背景（2026-11-29）：#4648 合入后 develop 的 Rust format 红——rust-format.yml 的门
// 本机没有任何一步在跑，也没有地方写着「这条没接」。现在每个进 PR 就跑的 job、每个
// `run:` 步骤都必须在账本（tool/test_flow/pre_push_ci_gates.dart）里有去处：本机跑
// （对应 pre_push_check 的哪一步）、纯准备步骤、或留在 CI 并写明原因。
//
// 红了怎么办：
// - 「没登记」：workflow 加了 job / 步骤。能在本机跑就接进 pre_push_check 并登记
//   成 local，否则登记 ciOnly 并写原因。
// - 「登记了不存在的」：workflow 删了或改了名，把账本对应行一起改掉。
//
// 路径写全（../.github/…）：ci-config-gate.yml 按这个字样挑守着 workflow 的测试。
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart';
import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/pre_push_ci_gates.dart';

void main() {
  final String repo = Directory.current.parent.path;
  final Map<String, CiWorkflow> workflows = readCiWorkflows(repo);
  final String prePush = File('tool/pre_push_check.dart').readAsStringSync();

  /// `<workflow>/<job>` -> 它的 `run:` 步骤名，只收每推必跑的 workflow。
  final Map<String, List<String>> ci = <String, List<String>>{
    for (final CiWorkflow w in workflows.values)
      if (w.runsOnEveryPush)
        for (final CiJob j in w.jobs)
          '${w.file}/${j.id}': <String>[for (final CiStep s in j.steps) s.name],
  };

  test('读 workflow 的那一层没有塌：../.github/workflows 下每推必跑的 job 都读出来了', () {
    expect(workflows.length, greaterThan(30));
    expect(ci.length, greaterThanOrEqualTo(35), reason: '实测 39 个 job');
    for (final String known in <String>[
      'main.yml/build',
      'main.yml/affected-tests',
      'rust-format.yml/format',
      'dart-format.yml/format',
      'history-guard.yml/no-old-history',
    ]) {
      expect(ci, contains(known));
      expect(ci[known], isNotEmpty, reason: '$known 的步骤没读出来');
    }
    // 只在 PR 关闭时跑的不算每推必跑。
    expect(ci.keys.where((String k) => k.startsWith('cache-cleanup')), isEmpty);
    // 没读出任何 run 步骤的 job 只能是调用别的 workflow / 纯 uses 的。
    final int withSteps = ci.values
        .where((List<String> s) => s.isNotEmpty)
        .length;
    expect(withSteps, greaterThanOrEqualTo(33));
  });

  test('每个每推必跑的 job 都在账本里，账本里没有不存在的 job', () {
    final Set<String> ledger = <String>{
      ...kPrGateSteps.keys,
      ...kCiOnlyJobs.keys,
    };
    expect(
      kPrGateSteps.keys.toSet().intersection(kCiOnlyJobs.keys.toSet()),
      isEmpty,
      reason: '同一个 job 既逐步登记又整个登记成只在 CI',
    );
    expect(
      ci.keys.toSet().difference(ledger),
      isEmpty,
      reason: '没登记的 job：接进 pre_push_check（local），或写明为什么只能在 CI 跑',
    );
    expect(
      ledger.difference(ci.keys.toSet()),
      isEmpty,
      reason: '登记了不存在（或不再每推必跑）的 job',
    );
  });

  test('逐步登记的 job：workflow 里的每个 run 步骤恰好登记一次', () {
    for (final MapEntry<String, Map<String, GateCoverage>> job
        in kPrGateSteps.entries) {
      final List<String> steps = ci[job.key] ?? const <String>[];
      expect(
        steps.toSet().difference(job.value.keys.toSet()),
        isEmpty,
        reason: '${job.key} 有没登记的步骤',
      );
      expect(
        job.value.keys.toSet().difference(steps.toSet()),
        isEmpty,
        reason: '${job.key} 登记了不存在的步骤',
      );
      expect(steps.toSet().length, steps.length, reason: '${job.key} 步骤重名');
      expect(
        job.value.values.any((GateCoverage c) => c.gate != null),
        isTrue,
        reason: '${job.key} 没有任何本机步骤，应登记在 kCiOnlyJobs',
      );
    }
  });

  test('留在 CI 的都写了原因', () {
    for (final MapEntry<String, String> e in kCiOnlyJobs.entries) {
      expect(e.value.trim().length, greaterThan(15), reason: e.key);
    }
    for (final MapEntry<String, Map<String, GateCoverage>> job
        in kPrGateSteps.entries) {
      for (final MapEntry<String, GateCoverage> step in job.value.entries) {
        if (step.value.gate != null || step.value.isSetup) continue;
        expect(
          step.value.reason!.trim().length,
          greaterThan(15),
          reason: '${job.key} / ${step.key}',
        );
      }
    }
  });

  test('每个本机门都对得上 CI 步骤，pre_push_check 里都有它的那一步', () {
    final Set<LocalGate> referenced = <LocalGate>{
      for (final Map<String, GateCoverage> job in kPrGateSteps.values)
        for (final GateCoverage c in job.values) ?c.gate,
    };
    expect(
      LocalGate.values.toSet().difference(referenced),
      isEmpty,
      reason: '有本机门不对应任何 CI 步骤',
    );
    for (final LocalGate gate in LocalGate.values) {
      // appTests / packageTests / analyze / JS 是 pre_push_check 自己选的步骤，
      // 其余由 localGatesDue 按 workflow 的路径过滤触发：都必须在源码里出现。
      const Map<LocalGate, String> ownSelection = <LocalGate, String>{
        LocalGate.appTests: "'app tests ",
        LocalGate.packageTests: "'package tests (packages/",
        LocalGate.jsBehaviorTests: "'JS behavior tests (test/js)'",
        LocalGate.extensionJsTests: "'browser-extension JS tests'",
        LocalGate.flutterAnalyze: "'flutter analyze (fushi/)'",
        LocalGate.packageAnalyze: "'dart analyze (packages/",
      };
      expect(
        prePush,
        contains(ownSelection[gate] ?? 'LocalGate.${gate.name}'),
        reason: '${gate.name} 登记成本机门，pre_push_check.dart 里却没有这一步',
      );
    }
  });

  test('跑「步骤自己的命令」的门：命令能从 workflow 读出来，也能在本机起', () {
    for (final LocalGate gate in <LocalGate>[
      LocalGate.rustFormat,
      LocalGate.dartFormat,
      LocalGate.shallowFetchGuard,
      LocalGate.claudeHookTests,
      LocalGate.releasePolicy,
      LocalGate.toolPythonTests,
      LocalGate.fsrsRustTests,
    ]) {
      final List<String> commands = ciCommandsOf(gate, workflows);
      expect(commands, isNotEmpty, reason: '${gate.name}：workflow 里读不出命令');
      for (final String line in commands) {
        final List<String>? argv = localArgvOfCiCommand(
          line,
          repo,
          bash: () => 'bash',
        );
        expect(argv, isNotNull, reason: '${gate.name}：本机起不了「$line」');
        expect(
          argv!.skip(1).where((String a) => a.contains('*')),
          isEmpty,
          reason: '$line 的通配没展开',
        );
      }
    }
    expect(ciCommandsOf(LocalGate.rustFormat, workflows), <String>[
      'bash tool/rust_format.sh check',
    ]);
    expect(
      localArgvOfCiCommand(
        'node --test tool/claude_hooks/*.test.mjs',
        repo,
      )!.length,
      // node --test + 每个 *.test.mjs（实测 3 个）。
      greaterThanOrEqualTo(4),
      reason: 'claude hook 测试的枚举塌了',
    );
    // 管道 / shell 结构不当成一条命令硬跑。
    expect(localArgvOfCiCommand('a | b', repo), isNull);
    expect(localArgvOfCiCommand(r'bash "$x"', repo), isNull);
    expect(ciConfigGuardPattern(workflows), isNotNull);
  });

  test('本机门按 workflow 自己的路径过滤触发', () {
    Set<LocalGate> due(List<String> changed) =>
        localGatesDue(changed, workflows);
    // 2026-11-29 那次红：只改了一个 .rs。
    final Set<LocalGate> rust = due(<String>[
      'native/fushi_fsrs/src/browse.rs',
    ]);
    expect(rust, contains(LocalGate.rustFormat));
    expect(rust, contains(LocalGate.fsrsRustTests));
    expect(rust, contains(LocalGate.oldHistoryGuard));
    expect(rust, isNot(contains(LocalGate.dartFormat)));

    final Set<LocalGate> dart = due(<String>['fushi/lib/main.dart']);
    expect(dart, contains(LocalGate.dartFormat));
    expect(dart, contains(LocalGate.fushiLintsGate));
    expect(dart, contains(LocalGate.goldenTests));
    expect(dart, isNot(contains(LocalGate.rustFormat)));

    final Set<LocalGate> tooling = due(<String>['tool/rust_format.sh']);
    expect(tooling, contains(LocalGate.rustFormat));
    expect(tooling, contains(LocalGate.ciConfigGuardTests));
    expect(tooling, contains(LocalGate.claudeHookTests));

    // 只改文档：只剩没有路径过滤的门。
    expect(due(<String>['docs/agent/build.md']), <LocalGate>{
      LocalGate.oldHistoryGuard,
      LocalGate.shallowFetchGuard,
    });
  });

  test('路径过滤的语义：** 跨目录、* 不跨、! 取反、后面的规则说了算', () {
    expect(
      ciPathFilterMatches(<String>['native/**.rs'], 'native/a/b.rs'),
      isTrue,
    );
    expect(
      ciPathFilterMatches(<String>['native/**.rs'], 'fushi/a.rs'),
      isFalse,
    );
    expect(ciPathFilterMatches(<String>['**.dart'], 'a/b/c.dart'), isTrue);
    expect(
      ciPathFilterMatches(<String>[
        'packages/*/tool/**',
      ], 'packages/x/tool/a.sh'),
      isTrue,
    );
    expect(
      ciPathFilterMatches(<String>[
        'packages/*/tool/**',
      ], 'packages/x/y/tool/a.sh'),
      isFalse,
    );
    expect(ciPathFilterMatches(<String>['a/**/b.txt'], 'a/b.txt'), isTrue);
    expect(
      ciPathFilterMatches(<String>['docs/**', '!docs/keep.md'], 'docs/keep.md'),
      isFalse,
    );
    expect(ciPathFilterMatches(<String>['**/*.md'], 'docs/x.md'), isTrue);
  });

  // 第 ② 条：每个带租约的步骤自己一个 job、自己的内存上限。
  test('pre_push_check 只有一处起进程，带租约的步骤都把自己的 job 交给它', () {
    expect(
      'Process.start('.allMatches(prePush).length,
      1,
      reason:
          '起进程只走 _spawn：别处直接 Process.start 的子进程不进步骤的 job，'
          '既不受该步骤的内存上限约束，步骤结束时也不会被收掉',
    );
    final List<String> leased = prePush.split('gate.run(').skip(1).toList();
    expect(leased.length, greaterThanOrEqualTo(5));
    for (final String call in leased) {
      // 步骤体的形参就是它的 job；形参之后要真的把它交出去（step: step / 传给
      // _spawn），否则子进程还是只在工具的 job 里。
      final String head = call.substring(0, call.length.clamp(0, 900));
      final int param = head.indexOf('HeavyStepJob? step');
      expect(param, isNonNegative, reason: '有带租约的步骤没接自己的 job：$head');
      expect(
        RegExp(r'\bstep\b').hasMatch(head.substring(param + 18)),
        isTrue,
        reason: '步骤拿到了 job 却没交给子进程：$head',
      );
    }
    // 整棵树的上限装得下每一种步骤自己的上限（不再让 analyze 跑在测试的上限下）。
    for (final HeavyKind kind in kPrePushStepKinds) {
      expect(
        prePushCheckCapMb(parallel: false),
        greaterThanOrEqualTo(heavyNeedFor(kind).capMb),
      );
    }
    for (final Match m in RegExp(
      r'gate\.run\(\s*HeavyKind\.(\w+)',
    ).allMatches(prePush)) {
      expect(
        kPrePushStepKinds.map((HeavyKind k) => k.name),
        contains(m.group(1)),
        reason: 'pre_push_check 用了 kPrePushStepKinds 之外的步骤种类',
      );
    }
  });
}
