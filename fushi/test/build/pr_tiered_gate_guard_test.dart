import 'dart:io';

import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

import '../../tool/test_flow/ci_workflows.dart';

/// PR 主门分层（.github/workflows/main.yml 的 plan job）：PR 上默认只跑快门
/// （analyze + 受影响测试），全量按需 / 合并后跑。这里钉住让这个取舍成立的几条不变量。
void main() {
  const String mainFile = 'main.yml';
  final YamlMap workflow = workflowYaml(mainFile);
  final YamlMap jobs = workflow['jobs'] as YamlMap;
  final String mainWorkflow = workflowRuns(mainFile);
  YamlMap stepOf(String jobName, String stepName) =>
      workflowDirectSteps(mainFile, jobName).namedStep(stepName);
  String job(String name) => workflowRuns(mainFile, name);
  YamlMap planStep(String id) => workflowDirectSteps(
    mainFile,
    'plan',
  ).singleWhere((YamlMap s) => s['id'] == id);
  const String headSha =
      r'${{ github.event.pull_request.head.sha || github.sha }}';

  /// [text] 里 `pattern='^(...)'` 的各个备选分支。
  List<String> alternatives(String text) {
    const String prefix = "pattern='^(";
    final String line = text
        .split('\n')
        .map((String l) => l.trim())
        .singleWhere((String l) => l.startsWith(prefix));
    expect(line, endsWith(")'"));
    final String branches = line.substring(prefix.length, line.length - 2);
    // 只在顶层的 | 处切：`(json|py)` 这种分组里的不算。
    final List<String> out = <String>[];
    final StringBuffer cur = StringBuffer();
    int depth = 0;
    for (final String ch in branches.split('')) {
      if (ch == '(') depth++;
      if (ch == ')') depth--;
      if (ch == '|' && depth == 0) {
        out.add(cur.toString());
        cur.clear();
      } else {
        cur.write(ch);
      }
    }
    out.add(cur.toString());
    return out;
  }

  test('全量与快门互斥：unit-tests 只在 full 时跑，affected-tests 只在非 full 时跑', () {
    expect(
      jobs['unit-tests']['if'],
      startsWith("needs.plan.outputs.full == 'true'"),
    );
    expect(
      jobs['affected-tests']['if'],
      contains("needs.plan.outputs.full == 'false'"),
    );
    for (final String name in <String>['unit-tests', 'affected-tests']) {
      expect((jobs[name]['needs'] as YamlList).first, 'plan', reason: name);
    }
  });

  test('单消费者就地备库，多消费者共享，失败或取消不放行', () {
    expect(
      jobs['host-test-libs']['if'],
      "needs.plan.outputs.relevant == 'true' && (needs.plan.outputs.full == 'true' || needs.plan.outputs.packages == 'true')",
    );
    expect(
      (jobs['affected-tests']['if'] as String).split(RegExp(r'\s+')).join(' '),
      r"${{ !cancelled() && needs.plan.result == 'success' && needs.plan.outputs.full == 'false' && needs.plan.outputs.relevant == 'true' && ((needs.plan.outputs.packages == 'false' && needs.host-test-libs.result == 'skipped') || (needs.plan.outputs.packages == 'true' && needs.host-test-libs.result == 'success')) }}",
    );
    final List<YamlMap> steps = workflowDirectSteps(mainFile, 'affected-tests');
    expect(
      steps.singleWhere(
        (YamlMap s) => s['id'] == 'hostlibs',
      )['with']['from-artifact'],
      r"${{ needs.host-test-libs.result == 'success' && 'host-test-libs-linux-x64' || '' }}",
    );
    expect(
      steps.any(
        (YamlMap s) =>
            s['if'].toString().contains("steps.hostlibs.outcome == 'success'"),
      ),
      isTrue,
    );
  });

  test('plan 判不出来时一律跑全量（fail safe）', () {
    final String plan = job('plan');
    // 非 PR 事件、进 main、fork、标签、清单取不到 / 为空 / 可能被截断。
    for (final String guard in <String>[
      r'[ "$EVENT_NAME" = "pull_request" ] || full ',
      r'[ "$BASE_REF" = "develop" ] || full ',
      r'[ "$IS_FORK" != "true" ] || full ',
      r'[ "$HAS_FULL_LABEL" != "true" ] || full ',
      'full "could not list the changed files of this PR"',
      r'[ -n "$changed" ] || full ',
      '-lt 3000 ] || full ',
    ]) {
      expect(plan, contains(guard));
    }
    // full() 同时打开包测试（全量 = 主应用单测 + 包测试都跑）。
    final RegExpMatch? fullFn = RegExp(
      r'full\(\) \{[\s\S]*?exit 0',
    ).firstMatch(plan);
    expect(fullFn, isNotNull, reason: 'plan 缺 full() 函数');
    expect(fullFn![0], contains('echo "full=true"'));
    expect(fullFn[0], contains('echo "packages=true"'));
  });

  test('plan 的全量 pattern 是 R8 门 pattern 的超集', () {
    // build job 的 R8 / JVM 步骤按 steps.r8 的 pattern 决定跑不跑；R8 门命中的改动面（Android / 原生 /
    // 插件 / pubspec）选测看不全，必须判全量。（Android 的 .so 由同一个门下的 android-native-libs 备，
    // 不再依赖 packages 输出。）
    final List<String> plan = alternatives(job('plan'));
    final List<String> r8 = alternatives(
      workflowDirectSteps(
            'main.yml',
            'build',
          ).singleWhere((YamlMap s) => s['id'] == 'r8')['run']
          as String,
    );
    expect(r8.length, greaterThanOrEqualTo(8), reason: 'R8 pattern 解析塌了');
    for (final String alt in r8) {
      expect(plan, contains(alt), reason: 'plan pattern 缺 R8 门的分支 $alt');
    }
    expect(r8, contains(r'native/(?![^/]+/tests/.*[.](rs|cpp)$)'));
    expect(job('plan'), contains(r'grep -m1 -P "$pattern"'));
    expect(job('build'), contains(r'grep -qP "$pattern"'));
    expect(job('plan'), contains('previous_filename'));
    // 选测看不见影响面的测试基础设施：改了就全量。
    for (final String alt in <String>[
      'fushi/tool/',
      r'fushi/dart_test\.yaml$',
      r'fushi/test/flutter_test_config\.dart$',
      r'docs/agent/fast-workflow\.md$',
    ]) {
      expect(plan, contains(alt));
    }
  });

  test('包测试及其专用准备步骤在 packages 没改动时跳过，改了就跑', () {
    // 看步骤 if 的「选择」部分（CiStep.selection）：`!cancelled()` /
    // `steps.<id>.outcome == 'success'` 只是 job 内的先后依赖
    // （tool/test_flow/ci_step_independence.dart），不改变这一步在哪些 PR 上跑。
    final YamlMap call = workflowYaml('main.yml')['jobs']['build'] as YamlMap;
    expect(
      call['with']['packages'],
      r"${{ needs.plan.outputs.packages == 'true' }}",
    );
    final List<YamlMap> build = workflowDirectSteps('main.yml', 'build');
    List<String> selection(String name) {
      final String? gate = ciConditionSelection(
        build.namedStep(name)['if'] as String?,
      );
      return ciConditionConjuncts(gate ?? '')..remove("inputs.mode == 'pr'");
    }

    for (final String step in <String>[
      // 包测试要的 Rust 库是 host-test-libs job 编好的 artifact（只下载，不挂门）；挂门的是只为包测试
      // 服务的准备步骤与包测试本身。
      'Restore RWKV weights cache',
      'Fetch RWKV weights (pinned URL, SHA-256 checked)',
      'Run package tests',
    ]) {
      expect(
        ciConditionConjuncts(
          ciConditionSelection(
                stepOf('package-tests', step)['if'] as String?,
              ) ??
              '',
        ),
        ["needs.plan.outputs.packages == 'true'"],
        reason: '$step 没挂 packages 门（或多挂了别的选择条件）',
      );
    }
    expect(selection('Analyze packages that mount fushi_lints'), [
      'inputs.packages',
    ]);
    expect(job('plan'), contains("grep -qE '^packages/'"));
    // analyze 与 JS 测试不挂门：每个 PR 都跑。
    for (final String step in <String>[
      'Run dart analyze',
      'Run JS behavior tests (jsdom)',
    ]) {
      expect(selection(step), isEmpty, reason: step);
    }
  });

  test('PR 和发布的包测试由本地选测同一份排除表驱动', () {
    for (final String script in <String>[
      job('package-tests'),
      workflowRuns('release.yml', 'tests'),
    ]) {
      expect(
        script,
        contains(r'skip="$(dart fushi/tool/ci_skipped_packages.dart)"'),
      );
    }
  });

  test('快门用本地预检同一份选测，且放开 hub 上限', () {
    final String affected = job('affected-tests');
    final String line = affected
        .split('\n')
        .firstWhere(
          (String l) => l.contains('tool/pre_push_check.dart'),
          orElse: () => '',
        );
    for (final String flag in <String>[
      '--gate=0',
      '--skip-analyze',
      '--app-tests-only',
      '--hub-limit=1000000',
      '--files-from=',
    ]) {
      expect(line, contains(flag));
    }
    // --wide / --quick 会换掉选测规则；--list 只列不跑。
    for (final String flag in <String>['--wide', '--quick', '--list']) {
      expect(line, isNot(contains(flag)));
    }
    final String tool = File('tool/pre_push_check.dart').readAsStringSync();
    expect(tool, contains("args.contains('--app-tests-only')"));
  });

  test('Flutter GPU 测试只在相关改动时跑（拍板 pr4211-ci-mesa=b），全量 / 快门各挂一处', () {
    // 每次都 apt 装 mesa 跑 lavapipe 只增加开销与外部软件源依赖；但相关改动时必须真跑，
    // 全量模式（改 pubspec / 本 workflow 等）下 affected-tests 不跑，所以第 0 片那一步也要挂同一个门。
    final String plan = planStep('gpu')['run'] as String;
    expect(jobs['plan']['outputs']['gpu'], r'${{ steps.gpu.outputs.run }}');
    for (final String guard in <String>[
      r'[ "$EVENT_NAME" = "pull_request" ] || run true ',
      'run true "could not list the changed files of this PR"',
      r'[ -n "$changed" ] || run true ',
      '-lt 3000 ] || run true ',
    ]) {
      expect(plan, contains(guard), reason: 'gpu 判定缺 fail safe：$guard');
    }
    for (final String alt in <String>[
      'shaders/',
      'hook/',
      'lib/src/media/music/lyrics/visualizer/',
      'test/media/music/visualizer/',
      r'pubspec\.lock$',
      r'\.github/workflows/(main|_build-android)\.yml$',
    ]) {
      expect(plan, contains(alt), reason: 'gpu 判定缺路径 $alt');
    }
    const String gate = "needs.plan.outputs.gpu == 'true'";
    final Map<String, String> steps = <String, String>{
      'unit-tests': 'Flutter GPU tests',
      'affected-tests': 'Flutter GPU tests (when GPU rendering changed)',
    };
    steps.forEach((String jobName, String step) {
      expect(
        ciConditionSelection(stepOf(jobName, step)['if'] as String?),
        contains(gate),
        reason: '$jobName 的 $step 没挂 gpu 门',
      );
    });
    // mesa 只在这两步里装：别处再出现就是又加回了无条件的那一步。
    expect(
      'mesa-vulkan-drivers'.allMatches(mainWorkflow).length,
      2,
      reason: 'mesa 安装只应出现在两个挂了 gpu 门的步骤里',
    );
  });

  test('合并后的全量兜底还在：release.yml 在 develop 的 push 上跑 4 片单测', () {
    // 快门选不到只经传递依赖受影响的测试；这条兜底没了，分层就是在裸奔。
    expect(workflowYaml('release.yml')['on']['push']['branches'], [
      'main',
      'develop',
    ]);
    expect(
      workflowRuns('release.yml', 'tests'),
      contains(
        'dart run tool/flutter_test_failures.dart '
        r'--file-shard=${{ matrix.part }}/4',
      ),
    );
  });

  // main.yml 的汇总 job ci-required（2026-12-07）：托管 CI 的一个结论，合并任务读它作参考（develop
  // ruleset 必过的是 commit status gate，托管侧由下面的 gate-status 在它绿后写，docs/agent/rules-detail.md「合并走集成 PR」）。
  // 每个未取消的 run 都要聚合；取消后不能有状态写入。
  group('必过检查 ci-required', () {
    const String reviewEvent =
        "github.event.action != 'edited' || github.event.changes.base != null";

    test('BUG-6000 最上层改投 develop 补跑整串，改标题或正文不抢槽、不签发 gate', () {
      final YamlMap triggers = workflow['on'] as YamlMap;
      expect(triggers['pull_request']['branches'], ['main', 'develop']);
      expect(triggers['pull_request']['types'], <String>[
        'opened',
        'synchronize',
        'reopened',
        'edited',
      ]);
      expect(triggers.containsKey('workflow_dispatch'), isTrue);
      expect(
        (workflow['concurrency'] as YamlMap)['group'],
        r"${{ github.workflow }}-${{ github.event.action == 'edited' && github.event.changes.base == null && github.run_id || github.ref }}",
      );
      for (final String root in <String>['plan', 'browser-extension']) {
        expect(jobs[root]['if'], '\${{ $reviewEvent }}', reason: root);
      }
      expect(
        jobs['merge-permission']['if'],
        "\${{ github.event_name == 'pull_request' && ($reviewEvent) }}",
      );
      // 纯改标题时 plan 被跳过，必须没有写状态的机会。
      expect(jobs['host-test-libs']['needs'], ['plan']);
      expect(
        jobs['ci-required']['if'],
        contains("needs.plan.result == 'success'"),
      );
    });

    test('main.yml 不挂 workflow 级 paths：每个 PR 都建 run，必过检查不会永远等上报', () {
      final YamlMap triggers = workflow['on'] as YamlMap;
      for (final YamlMap event in triggers.values.whereType<YamlMap>()) {
        expect(event.containsKey('paths'), isFalse);
        expect(event.containsKey('paths-ignore'), isFalse);
      }
      expect(triggers['pull_request']['branches'], ['main', 'develop']);
    });

    test('plan 的 relevant 判定 fail safe，且是 plan 的第一步', () {
      final YamlMap relevant = planStep('relevant');
      final String plan = relevant['run'] as String;
      expect(
        jobs['plan']['outputs']['relevant'],
        r'${{ steps.relevant.outputs.relevant }}',
      );
      final List<YamlMap> steps = workflowDirectSteps(mainFile, 'plan');
      expect(steps.first, relevant);
      expect(steps.indexOf(planStep('decide')), greaterThan(0));
      expect(relevant['env']['FUSHI_PATH_FILTER'], isNotEmpty);
      for (final String guard in <String>[
        r'[ "$EVENT_NAME" = "pull_request" ] || relevant true ',
        'relevant true "could not list the changed files of this PR"',
        r'[ -n "$changed" ] || relevant true ',
        '-lt 3000 ] || relevant true ',
        r'*) relevant true "path matcher failed',
      ]) {
        expect(plan, contains(guard));
      }
    });

    test('干活的 job 在改动不碰本 workflow 时跳过', () {
      for (final String name in <String>[
        'build',
        'host-test-libs',
        'package-tests',
        'unit-tests',
        'affected-tests',
      ]) {
        expect(
          jobs[name]['if'],
          contains("needs.plan.outputs.relevant == 'true'"),
          reason: name,
        );
      }
    });

    test('只在 PR 取消时停止汇总，正常失败时仍汇总并只认 success / skipped', () {
      final YamlMap summary = jobs['ci-required'] as YamlMap;
      final YamlMap failed = jobs['ci-failure'] as YamlMap;
      final Set<String> upstream = jobs.keys.cast<String>().toSet()
        ..remove('ci-required');
      expect(summary['needs'], unorderedEquals(upstream));
      expect(
        failed['needs'],
        unorderedEquals(upstream.difference({'ci-failure'})),
      );
      expect(failed['permissions'], isEmpty);
      expect(
        failed['if'],
        contains("!cancelled() || github.event_name != 'pull_request'"),
      );
      for (final String status in ['failure', 'cancelled']) {
        final String condition = "contains(needs.*.result, '$status')";
        expect(failed['if'], contains(condition));
        expect(summary['if'], contains(condition));
      }
      expect(job('ci-failure'), contains('exit 1'));
      expect(summary['if'], contains("needs.ci-failure.result == 'skipped'"));
      expect(summary['if'], contains('!cancelled()'));
      final YamlMap aggregate = workflowDirectSteps(
        mainFile,
        'ci-required',
      ).first;
      expect(aggregate['id'], 'aggregate');
      expect(aggregate['if'], isNull);
      expect(aggregate['continue-on-error'], isNot(true));
      for (final String id in upstream) {
        expect(
          aggregate['env']['RESULT_${id.replaceAll('-', '_')}'],
          '\${{ needs.$id.result }}',
        );
      }
      expect(aggregate['env']['GH_TOKEN'], isNull);
      final String run = aggregate['run'] as String;
      expect(run, contains('result not in ("success", "skipped")'));
      expect(run, contains('results.get("merge-permission") != "success"'));
      expect(run, contains('sys.exit(1)'));
    });

    test('应用分析与 Android 验证独立于包测试', () {
      expect(jobs['build']['needs'], ['plan']);
      expect(jobs['package-tests']['needs'], ['plan', 'host-test-libs']);
      expect(
        jobs['package-tests']['if'],
        contains("needs.plan.outputs.packages == 'true'"),
      );
      expect(jobs['host-test-libs']['needs'], ['plan']);
      expect(job('package-tests'), contains('tool/ci_package_selection.py'));
      expect(
        workflowDirectSteps(
          mainFile,
          'build',
        ).any((YamlMap s) => s['uses'] == './.github/actions/host-test-libs'),
        isFalse,
      );
    });

    test('ci-required 同机写 gate，不检出代码，只允许汇总成功后写入', () {
      final List<YamlMap> steps = workflowDirectSteps(mainFile, 'ci-required');
      expect(steps.map((YamlMap s) => s['id']), ['aggregate', 'gate-status']);
      expect(steps.every((YamlMap s) => s['uses'] == null), isTrue);
      expect(jobs['ci-required']['permissions'], {'statuses': 'write'});
      expect(
        steps.last['if'],
        r"${{ success() && steps.aggregate.outcome == 'success' && github.event.pull_request.head.repo.fork != true }}",
      );
      expect(steps.last['env']['GH_TOKEN'], r'${{ github.token }}');
      expect(steps.last['env']['HEAD_SHA'], headSha);
      final String script = steps.last['run'] as String;
      expect(script, contains('-f state=success -f context=gate'));
      expect(RegExp(r'state=(?!success)').hasMatch(script), isFalse);
    });
  });

  group('全量单测的工作单元', () {
    test('unit-plan 钉表，各分片按它取表；只在全量时跑，进 ci-required', () {
      final YamlMap plan = jobs['unit-plan'] as YamlMap;
      expect(plan['needs'], ['plan']);
      expect(
        plan['if'],
        "needs.plan.outputs.full == 'true' && needs.plan.outputs.relevant == 'true'",
      );
      expect(plan['permissions']['statuses'], 'write');
      final YamlMap pin = stepOf(
        'unit-plan',
        "Pin the timing table of this commit's units",
      );
      expect(pin['run'], contains('dart fushi/tool/unit_status_ci.dart pin '));
      expect(pin['env']['PICKED'], r'${{ needs.plan.outputs.suite_timings }}');
      expect(pin['env']['HEAD_SHA'], headSha);
      expect(jobs['unit-tests']['needs'], [
        'plan',
        'host-test-libs',
        'unit-plan',
      ]);
      expect(
        stepOf(
          'unit-tests',
          'Fetch the suite timing table',
        )['env']['SUITE_TIMINGS'],
        r'${{ needs.unit-plan.outputs.suite_timings }}',
      );
      expect(
        jobs['unit-tests'].toString(),
        isNot(contains('needs.plan.outputs.suite_timings')),
      );
    });

    test('分片：先查单元、绿了跳过；测头提交；跑绿才写 success', () {
      final YamlMap checkout = workflowDirectSteps(
        mainFile,
        'unit-tests',
      ).first;
      expect(checkout['uses'], startsWith('actions/checkout@'));
      expect(
        checkout['with']['ref'],
        r"${{ github.event.pull_request.head.repo.fork != true && github.event.pull_request.head.sha || '' }}",
      );
      expect(checkout['with']['persist-credentials'], isFalse);
      final YamlMap check = stepOf(
        'unit-tests',
        'Is this unit already green on the commit',
      );
      expect(
        check['run'],
        contains(
          'tool/unit_status_ci.dart check --file-shard=\${{ matrix.shard }}/\${{ strategy.job-total }}',
        ),
      );
      final YamlMap run = stepOf(
        'unit-tests',
        r'Run unit tests (main app, file shard ${{ matrix.shard }}/${{ strategy.job-total }})',
      );
      expect(run['if'], contains("steps.unit.outputs.run == 'true'"));
      // 准备步骤在单元已绿时省掉（除非第 0 片还要跑 GPU 测试，由 --setup-anyway 并进 setup）。
      for (final String step in <String>[
        'Provide baked-in secret stubs',
        'Flutter pub get',
        'Generate i18n',
      ]) {
        expect(
          stepOf('unit-tests', step)['if'],
          contains("steps.unit.outputs.setup == 'true'"),
          reason: step,
        );
      }
      final YamlMap post = stepOf(
        'unit-tests',
        'Mark this unit green on the commit',
      );
      expect(post['if'], contains("steps.tests.outcome == 'success'"));
      expect(post['if'], contains('success()'));
      expect(
        post['if'],
        contains('github.event.pull_request.head.repo.fork != true'),
      );
      expect(
        post['run'],
        contains(
          'tool/unit_status_ci.dart post --file-shard=\${{ matrix.shard }}/\${{ strategy.job-total }}',
        ),
      );
      expect(post['run'], contains(r'"--digest=$DIGEST"'));
      // 单元只经 unit_status_ci.dart 写（它只写 success）；workflow 里不手写 unit-tests/ 的 status。
      expect(
        RegExp(r'context=unit-tests').hasMatch(mainWorkflow),
        isFalse,
        reason: '单元 status 只许经 unit_status_ci.dart 写 success',
      );
      // 分片数只在矩阵写一次：--file-shard 分母取 strategy.job-total，units-green 从 workflow
      // 读矩阵（parseUnitShardCount），不再另写一个总数。
      expect(
        job('units-green'),
        contains(
          'unit_status_ci.dart gate --workflow=.github/workflows/main.yml',
        ),
      );
      expect(job('units-green'), isNot(contains('--total=')));
      expect(jobs['unit-tests']['strategy']['matrix']['shard'], [
        0,
        1,
        2,
        3,
        4,
        5,
      ]);
    });

    test('units-green：按 status 核每个单元同一 digest 全绿，进 ci-required，gate 才能写', () {
      final YamlMap unit = jobs['units-green'] as YamlMap;
      expect(unit['needs'], ['plan', 'unit-tests']);
      expect(
        unit['if'],
        contains(
          r"${{ success() && github.event.pull_request.head.repo.fork != true && needs.plan.outputs.full == 'true' && needs.plan.outputs.relevant == 'true' }}",
        ),
      );
      expect(unit['permissions']['statuses'], 'read');
      expect((unit['permissions'] as YamlMap).values, isNot(contains('write')));
      final YamlMap step = stepOf(
        'units-green',
        'Every unit of the full suite is green on this commit',
      );
      expect(step['env']['HEAD_SHA'], headSha);
      expect(
        step['run'],
        contains(
          'dart fushi/tool/unit_status_ci.dart gate '
          '--workflow=.github/workflows/main.yml',
        ),
      );
      // 它红 -> ci-required 红 -> gate-status 不写 gate。
      expect(jobs['ci-required']['needs'], contains('units-green'));
      expect(
        workflowDirectSteps(mainFile, 'ci-required').last['if'],
        contains("steps.aggregate.outcome == 'success'"),
      );
    });
  });
}
