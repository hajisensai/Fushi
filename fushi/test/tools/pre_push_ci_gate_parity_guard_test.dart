// tests-for-changes: tools/browser-extension/**
// 对齐守卫：CI 上「每推必跑」的 job 与 tool/pre_push_check.dart 的步骤一一对账。
//
// 背景（2026-11-29）：#4648 合入后 develop 的 Rust format 红——Rust 格式检查的门
// 本机没有任何一步在跑，也没有地方写着「这条没接」。现在每个进 PR 就跑的 job、每个
// `run:` 步骤都必须在账本（tool/test_flow/pre_push_ci_gates.dart）里有去处：本机跑
// （对应 pre_push_check 的哪一步）、纯准备步骤、或留在 CI 并写明原因。
//
// 守三层：
// 1. 账本 ↔ workflow：job / 步骤不多不少；每库一份的 native-*-gate.yml 按 job 形状
//    归类，账本里不出现任何原生库名（库清单只在 native/crates.json）。
// 2. 本机门 ↔ 它的 CI 步骤：跑「步骤自己的命令」的门，命令、目录、环境都读自
//    workflow，且都在本机可重现的范围内。
// 3. 门 ↔ 执行：哪些门会跑是数据（tool/test_flow/pre_push_gate_plan.dart），用记录
//    型 runner 实跑 runGates，被调度的门与实际执行的门逐一相等——不靠 grep 源码。
//
// 红了怎么办：
// - 「没登记」：workflow 加了 job / 步骤。能在本机跑就接进 pre_push_check 并登记
//   成 local，否则登记 ciOnly 并写原因。
// - 「登记了不存在的」：workflow 删了或改了名，把账本对应行一起改掉。
// - 「本机重现不了」：步骤加了 `if:` / CI 现算的 env / 管道：给它写专门的门，或把
//   判据收进一个入库脚本让步骤只剩一条命令。
//
// 路径写全（../.github/…）：ci-config-gate.yml 按这个字样挑守着 workflow 的测试。
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        AwaitExpression,
        Comment,
        Expression,
        FormalParameter,
        FunctionExpression,
        MethodInvocation,
        NamedType,
        PrefixedIdentifier,
        PropertyAccess,
        SimpleIdentifier,
        TypeAnnotation;
import 'package:test/test.dart';

import '../../tool/ci_config_candidates.dart' show ciConfigCandidates;
import '../../tool/test_flow/ci_workflows.dart';
import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/pre_push_ci_gates.dart';
import '../../tool/test_flow/pre_push_gate_plan.dart';
import '../../tool/test_flow/pre_push_selection.dart';
import '../../tool/test_flow/regex_ledger_monotonic.dart' as regex_guard;
import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_mask.dart';
import '../helpers/workflow_yaml.dart';

void main() {
  final String repo = Directory.current.parent.path;
  final Map<String, CiWorkflow> workflows = readCiWorkflows(repo);
  final DartSource prePushAst = DartSource.file('tool/pre_push_check.dart');
  final String prePush = File('tool/pre_push_check.dart').readAsStringSync();

  /// `<workflow>/<job>` -> job，只收每推必跑的 workflow。
  final Map<String, CiJob> ci = <String, CiJob>{
    for (final CiWorkflow w in workflows.values)
      if (w.runsOnEveryPush)
        for (final CiJob j in w.jobs) '${w.file}/${j.id}': j,
  };
  JobCoverage? coverage(String key) =>
      coverageOfJob(key.split('/').first, ci[key]!);

  /// `<workflow>/<job>` -> 逐步登记的 job 的账。
  final Map<String, Map<String, GateCoverage>> stepLedger =
      <String, Map<String, GateCoverage>>{
        for (final String key in ci.keys) key: ?coverage(key)?.steps,
      };

  CiStep stepOf(String jobKey, String name) =>
      ci[jobKey]!.steps.singleWhere((CiStep s) => s.name == name);

  test('历史检查共享检出，密钥扫描独立执行，快速判定覆盖判据的完整相对依赖', () {
    final CiStep secrets = stepOf(
      'history-guard.yml/no-old-history',
      'Reject tracked baked-in secrets',
    );
    expect(
      secrets.condition,
      contains("!cancelled() && steps.range.outcome == 'success'"),
    );
    const String key = 'history-guard.yml/no-old-history';
    expect(
      ci.keys.where((String k) => k.startsWith('history-guard.yml/')),
      <String>[key],
    );
    expect(
      stepOf(key, 'Compare regex guard inputs').condition,
      contains("!cancelled() && steps.range.outcome == 'success'"),
    );
    for (final MapEntry<String, String> check in const <String, String>{
      'Reject pre-rewrite history': 'history_checkout',
      'Reject scripts that would truncate a full clone': 'shallow_sdk',
      'Patched pub packages + Flutter SDK patches (before pub get)': 'flutter',
      'Flutter pub get': 'patches',
      'Check dart format': 'standalone',
      'Check rustfmt': 'rust',
      'Regex ledger only grows with the criterion': 'i18n',
    }.entries) {
      expect(
        stepOf(key, check.key).condition,
        contains("!cancelled() && steps.${check.value}.outcome == 'success'"),
        reason: check.key,
      );
    }
    final String diff = stepOf(
      key,
      'Compare regex guard inputs',
    ).script.join(' ');
    expect(diff, contains(r'git merge-base "$BASE_SHA" HEAD'));
    expect(diff, contains(r'git diff --quiet --no-renames "$base" HEAD --'));
    final Iterable<String> inputs = <String>[
      regex_guard.ledgerFile,
      regex_guard.guardFile,
      ...regex_guard
          .judgeClosure((String path) => File('../$path').readAsStringSync())
          .keys,
    ];
    final List<String> paths = diff
        .split(RegExp(r'\s+'))
        .where((String word) => word.startsWith('fushi/'))
        .toList();
    for (final String input in inputs) {
      expect(
        paths.any(
          (String path) =>
              path.endsWith('/') ? input.startsWith(path) : input == path,
        ),
        isTrue,
        reason: input,
      );
    }
  });

  group('读 workflow 的那一层', () {
    test('只有矩阵每个分支都恰好调度一次，才能在本机无条件重现分析', () {
      final Map<String, String> sources = readCiWorkflowSources(repo);
      final String main = sources['main.yml']!;
      String? selection(String caller) {
        final CiWorkflow workflow = resolveCiWorkflows(<String, String>{
          ...sources,
          'main.yml': caller,
        })['main.yml']!;
        return workflow.jobs
            .singleWhere((CiJob j) => j.id == 'build')
            .steps
            .singleWhere((CiStep s) => s.name == 'Run dart analyze')
            .selection;
      }

      expect(selection(main), isNull);
      for (final String changed in <String>[
        main.replaceFirst('["analysis","android"]', '["android"]'),
        main.replaceFirst('["combined"]', '["analysis","combined"]'),
        main.replaceFirst(r'part: ${{ matrix.part }}', 'part: android'),
        main.replaceFirst(
          r'        part: ${{ fromJSON',
          '        extra: [1, 2]\n'
              r'        part: ${{ fromJSON',
        ),
      ]) {
        expect(selection(changed), "inputs.part != 'android'");
      }
    });

    test('没有塌：../.github/workflows 下每推必跑的 job 都读出来了', () {
      expect(workflows.length, greaterThan(30));
      expect(ci.length, greaterThanOrEqualTo(34), reason: '实测 36 个 job');
      for (final String known in <String>[
        'main.yml/build',
        'main.yml/affected-tests',
        'history-guard.yml/no-old-history',
      ]) {
        expect(ci, contains(known));
        expect(ci[known]!.steps, isNotEmpty, reason: '$known 的步骤没读出来');
      }
      // 只在 PR 关闭时跑的不算每推必跑。
      expect(
        ci.keys.where((String k) => k.startsWith('cache-cleanup')),
        isEmpty,
      );
      // 没读出任何 run 步骤的 job 只能是调用别的 workflow / 纯 uses 的。
      final int withSteps = ci.values
          .where((CiJob j) => j.steps.isNotEmpty)
          .length;
      expect(withSteps, greaterThanOrEqualTo(33));
    });

    test('裸 checkout 的 CI 读取器与 YAML 的复用构建调用逐个对齐', () {
      int calls = 0;
      final Set<YamlMap> declared = Set<YamlMap>.identity();
      final Set<YamlMap> selected = Set<YamlMap>.identity();
      for (final CiWorkflow workflow in workflows.values) {
        final YamlMap jobs = workflowYaml(workflow.file)['jobs'] as YamlMap;
        for (final String id in jobs.keys.cast<String>()) {
          final YamlMap caller = jobs[id] as YamlMap;
          if (caller['uses'] == null) continue;
          calls++;
          final CiJob job = workflow.jobs.singleWhere((CiJob j) => j.id == id);
          final String location = '${workflow.file}/$id';
          expect(
            job.runsOn,
            workflowJob(workflow.file, id)['runs-on'],
            reason: location,
          );
          expect(
            job.permissions,
            caller['permissions'] ?? workflowYaml(workflow.file)['permissions'],
            reason: location,
          );
          expect(job.condition, caller['if'], reason: location);
          final List<YamlMap> direct = workflowDirectSteps(workflow.file, id);
          declared.addAll(
            (workflowJob(workflow.file, id)['steps'] as YamlList? ?? YamlList())
                .cast<YamlMap>(),
          );
          selected.addAll(direct);
          expect(
            job.sequence.map((CiStep step) => step.uses),
            direct.map((YamlMap step) => step['uses']),
            reason: location,
          );
          expect(
            job.sequence.map((CiStep step) => step.id),
            direct.map((YamlMap step) => step['id']),
            reason: location,
          );
        }
      }
      expect(calls, greaterThanOrEqualTo(9));
      // mode 拼错时，两套读取器都可能排除同一步。每个步骤至少要有一个真实入口。
      expect(
        declared
            .difference(selected)
            .map((YamlMap step) => step['name'] ?? step['uses'] ?? step['run']),
        isEmpty,
      );
    });

    test('步骤在哪个目录、什么 shell / env / 条件下跑都读得出来（真 workflow 上的实例）', () {
      // job 的 defaults.run 传给没自己写的步骤。
      for (final CiStep s in ci['leaderboard-worker.yml/test']!.steps) {
        expect(s.workingDirectory, 'services/leaderboard', reason: s.name);
        expect(s.shell, 'bash', reason: s.name);
      }
      // 步骤自己的 working-directory。
      expect(
        stepOf('golden-tests.yml/goldens', 'Run golden tests').workingDirectory,
        'fushi',
      );
      expect(ci['golden-tests.yml/goldens']!.runsOn, 'windows-latest');
      // CI 现算的 env。
      final CiStep lints = stepOf(
        'main.yml/build',
        'fushi_lints gate (plugin-loaded sentinel + allowance ratchet)',
      );
      expect(ciComputedEnvOf(lints), <String>{'BASE_SHA'});
      // 带条件的步骤。
      expect(
        stepOf('main.yml/package-tests', 'Run package tests').condition,
        contains('needs.plan.outputs.packages'),
      );
      // 只带先后依赖（显式 success()，ci_step_independence 规则 1）= 没有选择条件。
      expect(
        stepOf('history-guard.yml/no-old-history', 'Check rustfmt').selection,
        null,
      );
    });

    test('本守卫所在的那步不因前面的主机库构建红而被跳过', () {
      // PR #4776：guards job 的主机库构建红了，后面的守卫步骤整步跳过，它往 main.yml
      // 新加、没登记进账本的步骤一次都没被本守卫查到，随合并进了 develop。守卫步骤
      // 必须在前面有步骤失败时照跑（`!cancelled()`），只认 pub get / i18n 准备好了没有。
      final String? condition = stepOf(
        'ci-config-gate.yml/guards',
        'Run workflow / release-script guard tests',
      ).condition;
      expect(condition, isNotNull);
      expect(condition, contains('!cancelled()'));
      expect(condition, isNot(contains('success()')));
    });

    test('只有单轴静态矩阵中恰好一份的检查才能当作本机单次执行', () {
      CiStep step(String axis, {String condition = 'matrix.shard == 0'}) =>
          parseCiWorkflow('x.yml', '''
name: sample
on:
  pull_request:
jobs:
  tests:
    runs-on: ubuntu-latest
    strategy:
      fail-fast: false
      matrix:
        $axis
    steps:
      - name: test
        if: !cancelled() && $condition
        run: python3 sample.py
''').jobs.single.steps.single;
      const String pair = 'shard: [0, 1]';
      expect(step(pair).selection, isNull);
      for (final String axis in <String>[
        'shard: [1, 2]',
        'shard: [0, 0]',
        'shard: [0, 01]',
        'other: [0, 1]',
        '$pair\n        os: [linux, macos]',
        '$pair\n        exclude:\n          - shard: 0',
        r'shard: ${{ fromJson(needs.plan.outputs.shards) }}',
      ]) {
        expect(ciStepNotReproducible(step(axis)), isNotNull, reason: axis);
      }
      expect(
        step(
          pair,
          condition: 'matrix.shard == 0 && github.event_name == \'push\'',
        ).selection,
        isNotNull,
      );
    });

    test('env / defaults 的作用域：workflow < job < 步骤，后者覆盖前者', () {
      final CiWorkflow w = parseCiWorkflow('x.yml', '''
name: x
on:
  pull_request:
env:
  A: workflow
  B: workflow
defaults:
  run:
    shell: bash
    working-directory: top
jobs:
  one:
    runs-on: ubuntu-latest
    env:
      B: job
      C: \${{ secrets.TOKEN }}
    defaults:
      run:
        working-directory: job-dir
    steps:
      - uses: actions/checkout@v4
      - name: plain
        run: echo plain
      - name: own
        if: matrix.name == 'linux'
        shell: pwsh
        working-directory: step-dir
        env:
          A: step
        run: |
          set -euo pipefail
          # 注释不算命令
          bash tool/a.sh
  two:
    runs-on: \${{ matrix.os }}
    steps:
      - run: echo two
''');
      final CiJob one = w.jobs.first;
      expect(one.runsOn, 'ubuntu-latest');
      final CiStep plain = one.steps.first;
      expect(plain.workingDirectory, 'job-dir');
      expect(plain.shell, 'bash');
      expect(plain.condition, isNull);
      expect(plain.env, <String, String>{
        'A': 'workflow',
        'B': 'job',
        'C': r'${{ secrets.TOKEN }}',
      });
      final CiStep own = one.steps.last;
      expect(own.workingDirectory, 'step-dir');
      expect(own.shell, 'pwsh');
      expect(own.condition, "matrix.name == 'linux'");
      expect(own.env['A'], 'step');
      expect(own.commands, <String>['bash tool/a.sh']);
      final CiJob two = w.jobs.last;
      expect(two.runsOn, r'${{ matrix.os }}');
      expect(two.steps.single.workingDirectory, 'top');
      expect(two.steps.single.env, <String, String>{
        'A': 'workflow',
        'B': 'workflow',
      });
    });
  });

  group('账本 ↔ workflow', () {
    test('每个每推必跑的 job 都在账本里，账本里没有不存在的 job', () {
      expect(
        kPrGateSteps.keys.toSet().intersection(kCiOnlyJobs.keys.toSet()),
        isEmpty,
        reason: '同一个 job 既逐步登记又整个登记成只在 CI',
      );
      expect(
        <String>[
          for (final String key in ci.keys)
            if (coverage(key) == null) key,
        ],
        isEmpty,
        reason:
            '没登记的 job：接进 pre_push_check（local），或写明为什么只能在 CI 跑'
            '（native-*-gate.yml 的 job 按形状归类，见 kNativeGateJobShapes）',
      );
      expect(
        <String>{
          ...kPrGateSteps.keys,
          ...kCiOnlyJobs.keys,
        }.difference(ci.keys.toSet()),
        isEmpty,
        reason: '登记了不存在（或不再每推必跑）的 job',
      );
    });

    test('逐步登记的 job：workflow 里的每个 run 步骤恰好登记一次', () {
      expect(stepLedger.length, greaterThanOrEqualTo(10));
      for (final MapEntry<String, Map<String, GateCoverage>> job
          in stepLedger.entries) {
        final List<String> steps = <String>[
          for (final CiStep s in ci[job.key]!.steps) s.name,
        ];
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
      for (final String key in ci.keys) {
        final JobCoverage c = coverage(key)!;
        if (c.steps == null) {
          expect(c.reason!.trim().length, greaterThan(15), reason: key);
          continue;
        }
        for (final MapEntry<String, GateCoverage> step in c.steps!.entries) {
          if (step.value.gate != null || step.value.isSetup) continue;
          expect(
            step.value.reason!.trim().length,
            greaterThan(15),
            reason: '$key / ${step.key}',
          );
        }
      }
    });
  });

  // 每库一份的 native gate：账本不逐库手列（tool/native_crates.py 的手写接线棘轮只许
  // 缩），按 job 形状归类；quick profile 的测试步骤 = 本机门，对所有带这种步骤的库生效。
  group('native-*-gate.yml 按形状归类', () {
    final Map<String, CiJob> native = <String, CiJob>{
      for (final MapEntry<String, CiJob> e in ci.entries)
        if (kNativeGateWorkflow.hasMatch(e.key.split('/').first))
          e.key: e.value,
    };
    final List<Object?> registry =
        (jsonDecode(File('$repo/native/crates.json').readAsStringSync())
                as Map<String, Object?>)['crates']!
            as List<Object?>;
    final Map<String, String> languageOf = <String, String>{
      for (final Object? c in registry)
        (c! as Map<String, Object?>)['name']! as String:
            (c as Map<String, Object?>)['language']! as String,
    };

    test('这一族读得出来，登记表也读得出来', () {
      expect(native.length, greaterThanOrEqualTo(15), reason: '实测 19 个 job');
      expect(languageOf.length, greaterThanOrEqualTo(8));
    });

    test('账本源码里不出现任何原生库名（清单只在 native/crates.json）', () {
      for (final String file in <String>[
        'tool/test_flow/pre_push_ci_gates.dart',
        'tool/test_flow/pre_push_gate_plan.dart',
        'tool/pre_push_check.dart',
      ]) {
        final String code = maskComments(File(file).readAsStringSync());
        for (final String crate in languageOf.keys) {
          expect(
            RegExp(
              '(?<![A-Za-z0-9_])${RegExp.escape(crate)}(?![A-Za-z0-9_])',
            ).hasMatch(code),
            isFalse,
            reason:
                '$file 点了原生库 $crate 的名：native gate 按 job 形状归类，'
                '不逐库手列（否则 tool/native_crates.py check 的接线棘轮红）',
          );
          expect(
            code.contains(crate.replaceAll('_', '-')),
            isFalse,
            reason: '$file 点了原生库 $crate 的名（连字符形态）',
          );
        }
      }
      expect(
        kPrGateSteps.keys.where(
          (String k) => kNativeGateWorkflow.hasMatch(k.split('/').first),
        ),
        isEmpty,
        reason: 'native gate 的 job 不逐步手列：步骤按 nativeGateStepCoverage 的形状归类',
      );
    });

    test('quick profile 的测试步骤是本机门，测的库在登记表里且是 Rust', () {
      final List<String> crates = <String>[
        for (final CiJob j in native.values)
          for (final CiStep s in j.steps) ?quickRustTestCrateOf(s),
      ];
      expect(
        crates,
        isNotEmpty,
        reason: '没有任何 native gate 用 tool/rust_test.sh',
      );
      for (final String crate in crates) {
        expect(languageOf[crate], 'rust', reason: '$crate 不在登记表里或不是 Rust');
      }
      // 这些步骤都归到同一个本机门，本机可重现。
      final List<CiGateStep> local = ciStepsOf(
        LocalGate.nativeQuickRustTests,
        workflows,
      );
      expect(<String>[
        for (final CiGateStep s in local) ?quickRustTestCrateOf(s.step),
      ], crates);
    });

    test('下一个库的 PR 门改成 quick profile 时本机自动接上，不用改账本', () {
      const CiJob moved = CiJob('rust-tests', <CiStep>[
        CiStep('cargo test (some_new_lib, quick profile)', <String>[
          'set -euo pipefail',
          'bash tool/rust_test.sh some_new_lib',
        ]),
        CiStep('cargo test --features x', <String>[
          'bash tool/rust_test.sh some_new_lib --features x',
        ]),
      ]);
      final JobCoverage c = coverageOfJob('native-new-lib-gate.yml', moved)!;
      expect(
        c.steps!['cargo test (some_new_lib, quick profile)']!.gate,
        LocalGate.nativeQuickRustTests,
      );
      expect(c.steps!['cargo test --features x']!.reason, isNotNull);
      // 这种 job 里多出一个不认识的步骤：不在账里（守卫的「没登记的步骤」会红）。
      const CiJob extra = CiJob('rust-tests', <CiStep>[
        CiStep('quick', <String>['bash tool/rust_test.sh some_new_lib']),
        CiStep('something else', <String>['cargo clippy']),
      ]);
      expect(
        coverageOfJob('native-new-lib-gate.yml', extra)!.steps!.keys,
        <String>['quick'],
      );
      // 不是 native gate 的 workflow 不吃这套形状规则。
      expect(coverageOfJob('other.yml', moved), isNull);
    });

    test('形状规则认内容不只认名字；没有死规则；单独登记的与形状规则不重叠', () {
      // 名字像、内容不是：不放行。
      const CiJob renamed = CiJob('rust-tests', <CiStep>[
        CiStep('lint', <String>['cargo clippy --all-targets']),
      ]);
      expect(coverageOfJob('native-new-lib-gate.yml', renamed), isNull);
      const CiJob android = CiJob('android', <CiStep>[
        CiStep('build', <String>['bash native/x/build_android_so.sh']),
      ]);
      expect(
        coverageOfJob('native-new-lib-gate.yml', android)!.reason,
        isNotNull,
      );

      for (final NativeGateJobShape shape in kNativeGateJobShapes) {
        expect(
          native.values.where(shape.matches),
          isNotEmpty,
          reason: '形状规则 ${shape.jobId} 不再对得上任何 job，删掉它',
        );
        expect(shape.reason.trim().length, greaterThan(15));
      }
      for (final String key in kCiOnlyJobs.keys) {
        final CiJob? job = native[key];
        if (job == null) continue;
        expect(
          kNativeGateJobShapes.where((NativeGateJobShape s) => s.matches(job)),
          isEmpty,
          reason: '$key 已经被形状规则归类，不用单独登记',
        );
        expect(
          job.steps.where((CiStep s) => nativeGateStepCoverage(s) != null),
          isEmpty,
          reason: '$key 有 quick profile 的测试步骤，却整个登记成只在 CI',
        );
      }
    });
  });

  group('本机门 ↔ 它的 CI 步骤', () {
    final List<CiGateStep> all = ciGateSteps(workflows);

    test('每个本机门都对得上 CI 步骤', () {
      expect(
        LocalGate.values.toSet().difference(<LocalGate>{
          for (final CiGateStep s in all) s.coverage.gate!,
        }),
        isEmpty,
        reason: '有本机门不对应任何 CI 步骤',
      );
    });

    test('跑「步骤自己的命令」的门：命令、目录、环境都读自 workflow，本机可重现', () {
      int lines = 0;
      for (final LocalGate gate in LocalGate.values) {
        if (runOf(gate) != GateRun.ciCommands) continue;
        final List<CiGateStep> steps = ciStepsOf(gate, workflows);
        expect(steps, isNotEmpty, reason: '${gate.name}：没有 CI 步骤');
        for (final CiGateStep s in steps) {
          final String where = '${gate.name} ← ${s.workflow} / ${s.step.name}';
          expect(
            ciStepNotReproducible(s.step, provided: providedEnvOf(gate)),
            isNull,
            reason: '$where：本机重现不了这一步。给它写专门的门，或把判据收进入库脚本',
          );
          expect(
            ciComputedEnvOf(s.step),
            providedEnvOf(gate).intersection(ciComputedEnvOf(s.step)),
          );
          final String cwd = localDirOfCiStep(s.step, repo);
          expect(Directory(cwd).existsSync(), isTrue, reason: '$where：目录不存在');
          expect(s.step.commands, isNotEmpty, reason: where);
          final Map<String, String> env = localEnvOfCiStep(
            s.step,
            provided: <String, String>{
              for (final String name in providedEnvOf(gate)) name: 'value',
            },
          );
          for (final String line in s.step.commands) {
            lines++;
            final List<String>? argv = localArgvOfCiCommand(
              line,
              cwd,
              bash: () => 'bash',
              env: env,
            );
            expect(argv, isNotNull, reason: '$where：本机起不了「$line」');
            expect(
              argv!.skip(1).where((String a) => a.contains('*')),
              isEmpty,
              reason: '$where：$line 的通配没展开',
            );
            expect(argv.length, greaterThan(1), reason: '$where：$line');
          }
        }
      }
      expect(lines, greaterThanOrEqualTo(14), reason: '实测 16 条命令');
      // 具体钉几条：命令只在 workflow 里写一次。
      expect(ciCommandsOf(LocalGate.rustFormat, workflows), <String>[
        'bash tool/rust_format.sh check',
      ]);
      expect(ciCommandsOf(LocalGate.oldHistoryGuard, workflows), <String>[
        'bash tool/history_guard.sh',
      ]);
      expect(
        ciCommandsOf(LocalGate.leaderboardWorkerTests, workflows),
        <String>['npm ci --no-audit --no-fund --ignore-scripts', 'npm test'],
      );
      expect(ciCommandsOf(LocalGate.extensionMirror, workflows), <String>[
        'node tools/browser-extension/scripts/sync-mirrors.mjs --check',
      ]);
    });

    test('命令行 → 本机 argv：通配按步骤目录展开，变量只从步骤的 env 取，shell 结构不硬跑', () {
      expect(
        localArgvOfCiCommand(
          'node --test tool/claude_hooks/*.test.mjs',
          repo,
        )!.length,
        // node --test + 每个 *.test.mjs（实测 3 个）。
        greaterThanOrEqualTo(4),
        reason: 'claude hook 测试的枚举塌了',
      );
      // 不带目录的通配在步骤自己的目录里展开，展开结果不带前缀。
      final List<String> extension = localArgvOfCiCommand(
        'node --test *.test.js',
        '$repo/tools/browser-extension',
      )!;
      expect(extension.length, greaterThanOrEqualTo(4));
      expect(extension.skip(2).every((String f) => !f.contains('/')), isTrue);
      expect(
        localArgvOfCiCommand(
          r'bash packages/fushi_lints/tool/ci_gate.sh "$BASE_SHA" --only=x',
          repo,
          bash: () => 'bash',
          env: <String, String>{'BASE_SHA': 'abc123'},
        ),
        <String>[
          'bash',
          'packages/fushi_lints/tool/ci_gate.sh',
          'abc123',
          '--only=x',
        ],
      );
      // 步骤的 env 里没有的变量、管道、其它 shell 结构：不当成一条命令硬跑。
      expect(localArgvOfCiCommand(r'bash "$x"', repo), isNull);
      expect(localArgvOfCiCommand('a | b', repo), isNull);
      expect(localArgvOfCiCommand(r'bash a.sh "${x}/y"', repo), isNull);
      expect(localArgvOfCiCommand('unknown-tool --flag', repo), isNull);
    });

    test('重现不了的步骤报得出原因：if / CI 现算的 env / 不认识的 shell', () {
      expect(ciStepNotReproducible(const CiStep('a', <String>['x'])), isNull);
      expect(
        ciStepNotReproducible(
          const CiStep('a', <String>['x'], condition: 'failure()'),
        ),
        contains('if: failure()'),
      );
      expect(
        ciStepNotReproducible(const CiStep('a', <String>['x'], shell: 'cmd')),
        contains('cmd'),
      );
      const CiStep computed = CiStep(
        'a',
        <String>['x'],
        env: <String, String>{'T': r'${{ secrets.T }}', 'PLAIN': '1'},
      );
      expect(ciStepNotReproducible(computed), contains('T'));
      expect(ciStepNotReproducible(computed, provided: <String>{'T'}), isNull);
      expect(
        localEnvOfCiStep(computed, provided: <String, String>{'T': 'local'}),
        <String, String>{'PLAIN': '1', 'T': 'local'},
      );
      expect(
        localDirOfCiStep(
          const CiStep('a', <String>['x'], workingDirectory: 'fushi'),
          '/r',
        ),
        '/r/fushi',
      );
    });

    test('跑「步骤那一条 flutter 命令」的门：恰好一条 flutter test / analyze，本机可重现', () {
      for (final LocalGate gate in LocalGate.values) {
        if (runOf(gate) != GateRun.ciFlutterCommand) continue;
        final List<CiGateStep> steps = ciStepsOf(gate, workflows);
        expect(steps, isNotEmpty, reason: gate.name);
        for (final CiGateStep s in steps) {
          final String where = '${gate.name} ← ${s.workflow} / ${s.step.name}';
          expect(ciStepNotReproducible(s.step), isNull, reason: where);
          expect(s.step.commands, hasLength(1), reason: where);
          final String line = s.step.commands.single;
          expect(
            flutterArgsOfCiCommand(line, 'test') ??
                flutterArgsOfCiCommand(line, 'analyze'),
            isNotNull,
            reason: '$where：「$line」不是一条 flutter test / analyze',
          );
          expect(
            Directory(localDirOfCiStep(s.step, repo)).existsSync(),
            isTrue,
            reason: where,
          );
        }
      }
      expect(
        flutterArgsOfCiCommand(
          ciCommandsOf(LocalGate.goldenTests, workflows).single,
          'test',
        ),
        containsAll(<String>['--tags', 'golden', 'test/goldens']),
      );
      expect(flutterArgsOfCiCommand('flutter test a | tee x', 'test'), isNull);
      expect(flutterArgsOfCiCommand('dart test a', 'test'), isNull);
    });

    test('步骤的修饰只用在读得懂它的门上', () {
      for (final CiGateStep s in all) {
        final String where = '${s.workflow} / ${s.step.name}';
        if (s.coverage.hostBound) {
          expect(
            runOf(s.coverage.gate!),
            GateRun.ciFlutterCommand,
            reason: '$where：hostBound 只有 ciFlutterCommand 的门会看',
          );
          expect(s.job.runsOn, isNotNull, reason: where);
          expect(s.job.runsOn!.contains(r'${{'), isFalse, reason: where);
        }
        if (s.coverage.onlyWithout != null) {
          expect(runOf(s.coverage.gate!), GateRun.ciCommands, reason: where);
        }
        if (s.coverage.provisionsPackageTests) {
          // 包测试要的输入（RWKV 权重）：本机在包测试前照 workflow 的命令行取，
          // 步骤的 if 只读 CI 的 plan，由本机选包代替。
          expect(s.coverage.gate, LocalGate.packageTests, reason: where);
          expect(
            ciStepNotReproducible(s.step, conditionIsLocalSelection: true),
            isNull,
            reason: where,
          );
          expect(s.step.commands, isNotEmpty, reason: where);
          for (final String line in s.step.commands) {
            expect(
              localArgvOfCiCommand(
                line,
                localDirOfCiStep(s.step, repo),
                bash: () => 'bash',
                env: localEnvOfCiStep(s.step),
              ),
              isNotNull,
              reason: '$where：本机起不了「$line」',
            );
          }
        }
        final String? wider = s.coverage.coveredBy;
        if (wider != null) {
          expect(
            ciStepsOf(
              s.coverage.gate!,
              workflows,
            ).where((CiGateStep o) => o.workflow == wider),
            isNotEmpty,
            reason: '$where：coveredBy 指向的 $wider 里没有同一个门的步骤',
          );
        }
      }
      expect(ciJobRunsOnThisHost('windows-latest', os: 'windows'), isTrue);
      expect(ciJobRunsOnThisHost('windows-latest', os: 'macos'), isFalse);
      expect(ciJobRunsOnThisHost('ubuntu-24.04-arm', os: 'linux'), isTrue);
      expect(ciJobRunsOnThisHost(r'${{ matrix.os }}', os: 'macos'), isTrue);
      final RegExp guardPattern = ciConfigGuardPattern(workflows)!;
      // 入口切到共享 YAML 读取器后，测试本身不一定再出现工作流路径。
      for (final String helper in ['workflow_yaml', 'native_registry']) {
        expect(
          guardPattern.hasMatch("import '../helpers/$helper.dart';"),
          isTrue,
          reason: 'ci-config-gate 必须选中通过 $helper 读取工作流的守卫',
        );
      }
      // fushi_rwkv 的端到端测试缺权重判红、不 skip：本机跑包测试前必须有取权重的步骤。
      expect(<String>[
        for (final CiGateStep s in all)
          if (s.coverage.provisionsPackageTests) s.step.name,
      ], contains(startsWith('Fetch RWKV weights')));
    });

    test('CI config and pre-push distinguish root tools from local imports', () {
      const String file = 'fushi/test/tools/example_test.dart';
      const String local = "import '../../tool/test_flow/example.dart';";
      bool selected(String test, {String? helper = ''}) {
        final Map<String, String?> sources = <String, String?>{
          file: test,
          'fushi/tool/test_flow/example.dart': helper,
        };
        return ciConfigCandidates(<String>[
          file,
        ], (String path) => sources[path]).isNotEmpty;
      }

      expect(selected(local), isFalse);
      expect(selected("import '../../../tool/bug.dart';"), isTrue);
      expect(selected('$local\n// ../tool/release.sh'), isTrue);
      expect(selected('$local\n// .github/workflows/main.yml'), isTrue);
      expect(
        selected('$local\n// tests-for-changes: tool/hidden_task_action.ps1'),
        isTrue,
      );
      expect(selected(local, helper: "File('../tool/run.sh');"), isTrue);
      expect(
        selected(local, helper: '// tests-for-changes: .github/**'),
        isTrue,
      );
      expect(selected(local, helper: null), isTrue);
      expect(
        selected(
          "import '../../tool/test_flow/example.dart' if (dart.library.io) 'extra.dart';",
        ),
        isTrue,
      );
      final String script = stepOf(
        'ci-config-gate.yml/guards',
        'Run workflow / release-script guard tests',
      ).script.join('\n');
      final strategy = workflowJob('ci-config-gate.yml', 'guards')['strategy'];
      expect(strategy['fail-fast'], isFalse);
      expect(strategy['matrix']['shard'], <int>[0, 1]);
      const split =
          r'dart tool/test_file_shard.dart --from-stdin --file-shard=${{ matrix.shard }}/${{ strategy.job-total }}';
      expect(script, contains(split));
      expect(
        script,
        contains(
          r'< "$RUNNER_TEMP/ci-guards.txt" > "$RUNNER_TEMP/ci-guard-shard.txt"',
        ),
      );
      expect(
        script,
        contains(r'mapfile -t files < "$RUNNER_TEMP/ci-guard-shard.txt"'),
      );
      expect(script, contains(r'flutter test --no-pub "${files[@]}"'));
      expect(
        script.indexOf(r'"${#files[@]}" -lt 40'),
        inInclusiveRange(0, script.indexOf(split) - 1),
      );
      for (final String name in stepLedger['ci-config-gate.yml/guards']!.keys) {
        final String? condition = stepOf(
          'ci-config-gate.yml/guards',
          name,
        ).condition;
        if (stepLedger['ci-config-gate.yml/guards']![name]!.isSetup ||
            name == 'Run workflow / release-script guard tests') {
          expect(condition, isNot(contains('matrix.shard')));
        } else {
          expect(condition, contains('matrix.shard == 0'), reason: name);
        }
      }
      expect(script, contains('dart tool/ci_config_candidates.dart'));
      expect(script, contains('set -euo pipefail'));
      expect(prePush, contains('selectCiConfigGuards('));
    });

    test('单独分析的包：本机与 CI 用同一条 --list-mounts 命令列，不手抄名单', () {
      // CI 的步骤真的用这条命令列挂载点（本机 pre_push_check 跑的就是它）。
      final String command = 'dart ${kListLintMountsArgs.join(' ')}';
      final List<CiGateStep> analyze = <CiGateStep>[
        for (final CiGateStep s in all)
          if (s.coverage.gate == LocalGate.packageAnalyze) s,
      ];
      expect(analyze, isNotEmpty);
      expect(
        analyze.any(
          (CiGateStep s) =>
              s.step.commands.any((String l) => l.contains(command)),
        ),
        isTrue,
        reason:
            'packageAnalyze 的 CI 步骤不再用「$command」列挂载点：'
            '同步改 pre_push_selection.dart 的 kListLintMountsArgs',
      );
      // 全部挂载点交给一次 dart analyze：分析服务每起一次都要重载整个 workspace 与
      // 插件（实测每包约 5 分钟），逐包循环起会把 build job 拖过 120 分钟上限。
      for (final CiGateStep s in analyze) {
        final List<String> lines = s.step.commands;
        final int at = lines.indexWhere(
          (String l) =>
              RegExp(r'(?:^|[(&;])\s*dart analyze\b').hasMatch(l.trimLeft()),
        );
        if (at < 0) continue;
        expect(
          lines
              .skip(at + 1)
              .any((String l) => RegExp(r'^\s*done\b').hasMatch(l)),
          isFalse,
          reason: '${s.step.name} 在循环里逐包起 dart analyze：改成一次带上全部目录',
        );
      }
      // 列表的解析：只取 packages/<名>，fushi/ 归 flutter analyze。
      expect(
        separatelyAnalyzedPackagesOf(
          'fushi\npackages/fushi_core\r\npackages/fushi_rwkv\n\n',
        ),
        <String>{'fushi_core', 'fushi_rwkv'},
      );
      // 本机没有第二份手抄名单。
      expect(
        File('tool/test_flow/pre_push_selection.dart').readAsStringSync(),
        isNot(contains('kSeparatelyAnalyzedPackages')),
      );
    });

    test('本机门按 workflow 自己的路径过滤触发', () {
      Set<LocalGate> due(List<String> changed) =>
          localGatesDue(changed, workflows);
      // 2026-11-29 那次红：只改了一个 .rs。它所在的库的 quick 测试门也到期。
      final String quickCrate = <String>[
        for (final CiGateStep s in ciStepsOf(
          LocalGate.nativeQuickRustTests,
          workflows,
        ))
          ?quickRustTestCrateOf(s.step),
      ].first;
      final List<String> rustChange = <String>['native/$quickCrate/src/lib.rs'];
      final Set<LocalGate> rust = due(rustChange);
      expect(rust, contains(LocalGate.rustFormat));
      expect(rust, contains(LocalGate.nativeQuickRustTests));
      expect(rust, contains(LocalGate.oldHistoryGuard));
      expect(rust, isNot(contains(LocalGate.leaderboardWorkerTests)));
      // 只跑被这次改动触发的那个库的命令，不是所有库的。
      expect(
        <String>[
          for (final CiGateStep s in ciStepsOf(
            LocalGate.nativeQuickRustTests,
            workflows,
            changed: rustChange,
          ))
            ...s.step.commands,
        ],
        <String>['bash tool/rust_test.sh $quickCrate'],
      );
      expect(
        ciStepsOf(
          LocalGate.nativeQuickRustTests,
          workflows,
          changed: <String>['fushi/lib/main.dart'],
        ),
        isEmpty,
      );

      final Set<LocalGate> dart = due(<String>['fushi/lib/main.dart']);
      expect(dart, contains(LocalGate.dartFormat));
      expect(dart, contains(LocalGate.fushiLintsGate));
      expect(dart, contains(LocalGate.goldenTests));
      expect(dart, isNot(contains(LocalGate.nativeQuickRustTests)));

      final Set<LocalGate> tooling = due(<String>['tool/rust_format.sh']);
      expect(tooling, contains(LocalGate.rustFormat));
      expect(tooling, contains(LocalGate.ciConfigGuardTests));
      expect(tooling, contains(LocalGate.claudeHookTests));

      // 只改扩展真源 / 只改随包镜像：镜像一致性检查都到期（PR #4776 的尖端只改了镜像，
      // 检查挂在被跳过的 build job 里没跑；main.yml 以前也不认 tools/**）。
      for (final String extension in <String>[
        'tools/browser-extension/subtitle-panel.js',
        'fushi/assets/browser_extension/subtitle-panel.js',
      ]) {
        expect(
          due(<String>[extension]),
          contains(LocalGate.extensionMirror),
          reason: '$extension 改了，镜像检查却不到期',
        );
      }

      // 只改文档：只剩没有路径过滤的门（history-guard.yml，两个格式检查也在里面）。
      expect(due(<String>['docs/agent/build.md']), <LocalGate>{
        LocalGate.oldHistoryGuard,
        LocalGate.shallowFetchGuard,
        LocalGate.trackedSecretsGuard,
        LocalGate.regexLedgerMonotonic,
        LocalGate.dartFormat,
        LocalGate.rustFormat,
      });
    });

    test('被更宽的 workflow 盖住的步骤：两边都到期时只跑宽的那一步', () {
      List<String> lintsFor(List<String> changed) => <String>[
        for (final CiGateStep s in ciStepsOf(
          LocalGate.fushiLintsGate,
          workflows,
          changed: changed,
        ))
          s.workflow,
      ];
      // 改 app：main.yml 与（若也触发）server-gate.yml 里只留 main.yml 的整门。
      expect(lintsFor(<String>['packages/fushi_server/lib/a.dart']).toSet(), {
        if (workflows['main.yml']!.triggeredBy(<String>[
          'packages/fushi_server/lib/a.dart',
        ]))
          'main.yml'
        else
          'server-gate.yml',
      });
      expect(lintsFor(<String>['fushi/lib/main.dart']), <String>['main.yml']);
    });
  });

  group('门 ↔ 执行（tool/test_flow/pre_push_gate_plan.dart）', () {
    const List<bool> yesNo = <bool>[true, false];
    final List<OwnSelection> selections = <OwnSelection>[
      for (final bool a in yesNo)
        for (final bool p in yesNo)
          for (final bool pa in yesNo)
            for (final bool js in yesNo)
              for (final bool an in yesNo)
                OwnSelection(
                  appTests: a,
                  packageTests: p,
                  packageAnalyze: pa,
                  jsSuites: js,
                  analyze: an,
                ),
    ];
    final List<Set<LocalGate>> dues = <Set<LocalGate>>[
      <LocalGate>{},
      LocalGate.values.toSet(),
      for (final List<String> changed in <List<String>>[
        <String>['fushi/lib/main.dart'],
        <String>['native/x/src/lib.rs'],
        <String>['tool/rust_format.sh'],
        <String>['docs/agent/build.md'],
        <String>['services/leaderboard/src/index.js'],
        <String>['.github/workflows/main.yml'],
      ])
        localGatesDue(changed, workflows),
      // 每个门单独到期。
      for (final LocalGate g in LocalGate.values) <LocalGate>{g},
    ];

    test('每个门有且只有一种跑法；不是步骤的门只有并进别的门的那一种', () {
      for (final LocalGate gate in LocalGate.values) {
        // laneOf / runOf / scheduledGates 是穷尽 switch：少一个门编不过。这里只钉
        // 「并进选择」的门确实不会被调度。
        laneOf(gate);
        if (runOf(gate) != GateRun.inSelection) continue;
        for (final OwnSelection own in selections) {
          expect(
            scheduledGates(LocalGate.values.toSet(), own),
            isNot(contains(gate)),
          );
        }
      }
      expect(
        LocalGate.values.where(
          (LocalGate g) => runOf(g) == GateRun.inSelection,
        ),
        <LocalGate>[LocalGate.ciConfigGuardTests],
      );
    });

    test('到期的门不会被悄悄丢掉：跟 workflow 走的门，到期就调度', () {
      const OwnSelection nothing = OwnSelection(
        appTests: false,
        packageTests: false,
        packageAnalyze: false,
        jsSuites: false,
        analyze: true,
      );
      const Set<LocalGate> ownDecided = <LocalGate>{
        LocalGate.appTests,
        LocalGate.packageTests,
        LocalGate.packageAnalyze,
        LocalGate.jsBehaviorTests,
        LocalGate.extensionJsTests,
        LocalGate.flutterAnalyze,
        LocalGate.ciConfigGuardTests,
      };
      for (final LocalGate gate in LocalGate.values) {
        final Set<LocalGate> scheduled = scheduledGates(<LocalGate>{
          gate,
        }, nothing);
        if (ownDecided.contains(gate)) continue;
        expect(scheduled, contains(gate), reason: '${gate.name} 到期却没被调度');
        expect(
          scheduledGates(<LocalGate>{}, nothing),
          isNot(contains(gate)),
          reason: '${gate.name} 没到期却被调度',
        );
      }
      // 自己选的那几个：有活就跑，与 workflow 是否到期无关。
      const OwnSelection everything = OwnSelection(
        appTests: true,
        packageTests: true,
        packageAnalyze: true,
        jsSuites: true,
        analyze: true,
      );
      expect(
        scheduledGates(<LocalGate>{}, everything),
        ownDecided.difference(<LocalGate>{LocalGate.ciConfigGuardTests}),
      );
      // --skip-analyze：整条 analyze 道不跑，别的道一个不少。
      const OwnSelection noAnalyze = OwnSelection(
        appTests: true,
        packageTests: true,
        packageAnalyze: true,
        jsSuites: true,
        analyze: false,
      );
      final Set<LocalGate> skipped = scheduledGates(
        LocalGate.values.toSet(),
        noAnalyze,
      );
      expect(
        skipped.where((LocalGate g) => laneOf(g) == GateLane.analyze),
        isEmpty,
      );
      expect(skipped, <LocalGate>{
        for (final LocalGate g in LocalGate.values)
          if (laneOf(g) != GateLane.analyze && runOf(g) != GateRun.inSelection)
            g,
      });
    });

    test('runGates：被调度的门逐一执行、各一次；便宜的门在前，测试道先于 analyze 道', () async {
      int runs = 0;
      for (final Set<LocalGate> due in dues) {
        for (final OwnSelection own in selections) {
          final Set<LocalGate> scheduled = scheduledGates(due, own);
          for (final bool parallel in yesNo) {
            final List<LocalGate> started = <LocalGate>[];
            final List<LocalGate> results = await runGates<LocalGate>(
              scheduled,
              parallel: parallel,
              run: (LocalGate g) async {
                started.add(g);
                // 让出一拍：并行的两条道真的交错。
                await Future<void>.delayed(Duration.zero);
                return <LocalGate>[g];
              },
            );
            runs++;
            expect(started, hasLength(scheduled.length));
            expect(started.toSet(), scheduled, reason: '调度了却没执行 / 执行了没调度的');
            expect(results.toSet(), scheduled);
            expect(results, hasLength(scheduled.length));
            // 结果的顺序：cheap → test → analyze，道内按 LocalGate 的声明顺序。
            expect(results, <LocalGate>[
              for (final GateLane lane in GateLane.values)
                for (final LocalGate g in LocalGate.values)
                  if (laneOf(g) == lane && scheduled.contains(g)) g,
            ]);
            // 便宜的门全部先于别的道开始。
            final int firstHeavy = started.indexWhere(
              (LocalGate g) => laneOf(g) != GateLane.cheap,
            );
            if (firstHeavy >= 0) {
              expect(
                started
                    .skip(firstHeavy)
                    .where((LocalGate g) => laneOf(g) == GateLane.cheap),
                isEmpty,
              );
            }
            if (!parallel) expect(started, results);
          }
        }
      }
      expect(runs, greaterThan(1000));
    });

    test('runGates：某个门返回多步 / 零步都原样带回；不是步骤的门拒绝调度', () async {
      expect(
        await runGates<String>(
          <LocalGate>{LocalGate.appTests, LocalGate.rustFormat},
          parallel: false,
          run: (LocalGate g) async => g == LocalGate.appTests
              ? <String>['batch 1', 'batch 2']
              : <String>[],
        ),
        <String>['batch 1', 'batch 2'],
      );
      expect(
        () => runGates<String>(
          <LocalGate>{LocalGate.ciConfigGuardTests},
          parallel: false,
          run: (LocalGate g) async => <String>[],
        ),
        throwsArgumentError,
      );
    });

    test('pre_push_check 的步骤只有一个来源：runGates', () {
      // 行为由上面的用例守；这里只钉 main() 没有绕过计划的第二条路（上一版的洞：
      // 步骤是 main() 里各自带 `if (due.contains(...))` 的闭包，删掉调用它们的那一
      // 行，八个便宜门全不跑而守卫照绿）。
      expect(callsNamed(prePushAst.unit, 'runGates'), hasLength(1));
      expect(callsNamed(prePushAst.unit, 'scheduledGates'), hasLength(1));
      final List<MethodInvocation> stepAdds = <MethodInvocation>[
        for (final MethodInvocation call in nodesOf<MethodInvocation>(
          prePushAst.unit,
        ))
          if ((call.methodName.name == 'add' ||
                  call.methodName.name == 'addAll') &&
              receiverOf(call) is SimpleIdentifier &&
              (receiverOf(call)! as SimpleIdentifier).name == 'steps')
            call,
      ];
      expect(
        stepAdds,
        hasLength(3),
        reason:
            'steps 只进三样东西：toolchain 自检、原生库核对（跑测试的门之前，'
            'test_flow/host_native_libs.dart），和 runGates 的结果',
      );
      expect(
        stepAdds.any((MethodInvocation call) {
          if (call.methodName.name != 'addAll') return false;
          if (call.argumentList.arguments.length != 1) return false;
          final Expression arg =
              call.argumentList.arguments.single.argumentExpression;
          return arg is AwaitExpression &&
              arg.expression is MethodInvocation &&
              (arg.expression as MethodInvocation).methodName.name ==
                  'runGates';
        }),
        isTrue,
      );
      // 原生库核对不是门，是跑测试前的前提：只看计划里有没有加载 prebuilt 的门。
      expect(
        countExpressions(prePushAst.unit, 'scheduled.any(loadsHostNativeLibs)'),
        greaterThan(0),
      );
      final List<MethodInvocation> dueContains = <MethodInvocation>[
        for (final MethodInvocation call in nodesOf<MethodInvocation>(
          prePushAst.unit,
        ))
          if (call.methodName.name == 'contains' &&
              receiverOf(call) is SimpleIdentifier &&
              (receiverOf(call)! as SimpleIdentifier).name == 'due')
            call,
      ];
      expect(
        dueContains,
        hasLength(2),
        reason:
            'main() 里不再按门各写一个 `if (due.contains(...))`：到期与否只在 '
            'scheduledGates 里判。留下的两处是「ci-config 守卫并进 app 测试选择」'
            '和「取这个门被触发的那些 CI 步骤」',
      );
    });
  });

  group('路径过滤', () {
    test('语义：** 跨目录、* 不跨、! 取反、后面的规则说了算', () {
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
        ciPathFilterMatches(<String>[
          'docs/**',
          '!docs/keep.md',
        ], 'docs/keep.md'),
        isFalse,
      );
      expect(ciPathFilterMatches(<String>['**/*.md'], 'docs/x.md'), isTrue);
    });
  });

  // 每个带租约的步骤自己一个 job、自己的内存上限。
  test('pre_push_check 只有一处起进程，带租约的步骤都把自己的进程组交给它', () {
    // 直接 Process.start 在 tool/ 里整体禁止（step_processes_guard_test.dart）；
    // 这里管 pre_push_check 自己：起进程只走 _spawn 里那一处 steps.start。
    final List<MethodInvocation> startCalls = <MethodInvocation>[
      for (final MethodInvocation call in nodesOf<MethodInvocation>(
        prePushAst.unit,
      ))
        if (call.methodName.name == 'start' &&
            receiverOf(call) is SimpleIdentifier &&
            const <String>{
              'Process',
              'step',
              'steps',
            }.contains((receiverOf(call)! as SimpleIdentifier).name))
          call,
    ];
    expect(
      startCalls,
      hasLength(1),
      reason:
          '起进程只走 _spawn：别处起的子进程不进步骤的 StepProcesses，'
          '既不受该步骤的内存上限约束，步骤结束时也不会被收掉',
    );
    final List<MethodInvocation> gateRuns = <MethodInvocation>[
      for (final MethodInvocation call in nodesOf<MethodInvocation>(
        prePushAst.unit,
      ))
        if (call.methodName.name == 'run' &&
            receiverOf(call) is SimpleIdentifier &&
            (receiverOf(call)! as SimpleIdentifier).name == 'gate')
          call,
    ];
    expect(gateRuns.length, greaterThanOrEqualTo(5));
    for (final MethodInvocation call in gateRuns) {
      // 步骤体的形参就是它的 StepProcesses；形参之后要真的把它交出去
      // （steps: steps / 传给 _spawn），否则子进程不归这个步骤。
      expect(
        call.argumentList.arguments.length,
        greaterThanOrEqualTo(3),
        reason: 'gate.run 调用缺少步骤体：${call.toSource()}',
      );
      final Expression bodyArg =
          call.argumentList.arguments[2].argumentExpression;
      expect(
        bodyArg,
        isA<FunctionExpression>(),
        reason: '有带租约的步骤没用闭包接自己的进程组：${call.toSource()}',
      );
      final FunctionExpression fn = bodyArg as FunctionExpression;
      final bool hasStepProcessesParam =
          fn.parameters?.parameters.any((FormalParameter param) {
            final TypeAnnotation? type = param.type;
            return param.name?.lexeme == 'steps' &&
                type is NamedType &&
                type.name.lexeme == 'StepProcesses';
          }) ??
          false;
      expect(
        hasStepProcessesParam,
        isTrue,
        reason: '有带租约的步骤没接自己的进程组：${call.toSource()}',
      );
      final bool passesSteps = nodesOf<SimpleIdentifier>(fn.body).any(
        (SimpleIdentifier id) =>
            id.thisOrAncestorOfType<Comment>() == null && id.name == 'steps',
      );
      expect(passesSteps, isTrue, reason: '步骤拿到了进程组却没交给子进程：${call.toSource()}');
    }
    // 整棵树的上限装得下每一种步骤自己的上限（不再让 analyze 跑在测试的上限下）。
    for (final HeavyKind kind in kPrePushStepKinds) {
      expect(
        prePushCheckCapMb(parallel: false),
        greaterThanOrEqualTo(heavyNeedFor(kind).capMb),
      );
    }
    final Set<String> kinds = <String>{
      for (final HeavyKind k in kPrePushStepKinds) k.name,
    };
    for (final MethodInvocation call in gateRuns) {
      final Expression kindArg =
          call.argumentList.arguments.first.argumentExpression;
      final String? kindName = switch (kindArg) {
        PrefixedIdentifier(
          prefix: SimpleIdentifier(name: 'HeavyKind'),
          :final SimpleIdentifier identifier,
        ) =>
          identifier.name,
        PropertyAccess(:final SimpleIdentifier propertyName)
            when receiverOf(kindArg) is SimpleIdentifier &&
                (receiverOf(kindArg)! as SimpleIdentifier).name ==
                    'HeavyKind' =>
          propertyName.name,
        _ => null,
      };
      if (kindName != null) {
        expect(
          kinds,
          contains(kindName),
          reason: 'pre_push_check 用了 kPrePushStepKinds 之外的步骤种类',
        );
      }
    }
    // 经 leaseKindOf 定租约的门也只用这些种类。
    for (final LocalGate gate in LocalGate.values) {
      final HeavyKind? kind = leaseKindOf(gate);
      if (kind != null) expect(kPrePushStepKinds, contains(kind));
    }
  });
}
