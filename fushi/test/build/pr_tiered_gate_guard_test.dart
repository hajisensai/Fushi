import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart';
import '../../tool/test_flow/unit_status.dart';
import '../helpers/native_registry.dart'
    show resolvePython3, workflowPathFilters;
import '../helpers/workflow_yaml.dart';

/// PR 主门分层（.github/workflows/main.yml 的 plan job）：PR 上默认只跑快门
/// （analyze + 受影响测试），全量按需 / 合并后跑。这里钉住让这个取舍成立的几条不变量。
void main() {
  late String mainWorkflow;
  late String releaseWorkflow;

  setUpAll(() {
    mainWorkflow = File('../.github/workflows/main.yml').readAsStringSync();
    releaseWorkflow = File(
      '../.github/workflows/release.yml',
    ).readAsStringSync();
  });

  /// main.yml 的 build job 调复用构建 `_build-android.yml`（mode: pr）：它的步骤按调用处的
  /// mode 展开（workflow_yaml.dart），不在 main.yml 正文里。
  List<YamlMap> buildSteps() => workflowDirectSteps('main.yml', 'build');
  String buildR8() =>
      buildSteps().singleWhere((YamlMap s) => s['id'] == 'r8')['run'] as String;

  /// 复用构建的原文：R8 门的 `pattern='…'` 在整份文件里只有这一行（下面断言），按原文取
  /// pattern 与按 main.yml 原文取 plan 的 pattern 同一口径。
  String androidBuildText() {
    final String text = File(
      '../.github/workflows/_build-android.yml',
    ).readAsStringSync();
    expect("pattern='".allMatches(text), hasLength(1));
    return text;
  }

  /// R8 门的 pattern 正文（不含引号）；同时确认它就是 r8 步骤里那一行。
  String buildR8Pattern() {
    final String pattern = RegExp(
      r"pattern='([^']+)'",
    ).firstMatch(androidBuildText())![1]!;
    expect(buildR8(), contains("pattern='$pattern'"));
    return pattern;
  }

  /// [step] 在 PR 构建里的选择条件（去掉复用构建自己的 mode 比较）。
  List<String> buildSelection(YamlMap step) =>
      ciConditionConjuncts(ciConditionSelection(step['if'] as String?) ?? '')
        ..remove("inputs.mode == 'pr'");

  /// main.yml 里 [jobName] 的步骤 [stepName]（`uses:` 步骤也在内）。
  CiStep stepOf(String jobName, String stepName) {
    final CiWorkflow w = parseCiWorkflow('main.yml', mainWorkflow);
    final CiJob j = w.jobs.singleWhere((CiJob j) => j.id == jobName);
    final Iterable<CiStep> hits = j.sequence.where(
      (CiStep s) => s.name == stepName,
    );
    expect(hits, hasLength(1), reason: '$jobName 缺步骤 $stepName');
    return hits.single;
  }

  /// `  <name>:` 开头到下一个顶层 job 之间的文本。
  String job(String name) {
    final int start = mainWorkflow.indexOf('\n  $name:\n');
    expect(start, greaterThanOrEqualTo(0), reason: 'main.yml 缺少 job $name');
    final Match? next = RegExp(
      r'\n  [a-z][a-z0-9-]*:\n',
    ).firstMatch(mainWorkflow.substring(start + 1));
    return next == null
        ? mainWorkflow.substring(start)
        : mainWorkflow.substring(start, start + 1 + next.start);
  }

  /// [text] 里 `pattern='^(...)'` 的各个备选分支。
  List<String> alternatives(String text) {
    final Match? m = RegExp(r"pattern='\^\((.+)\)'").firstMatch(text);
    expect(m, isNotNull, reason: '找不到 pattern= 行');
    // 只在顶层的 | 处切：`(json|py)` 这种分组里的不算。
    final List<String> out = <String>[];
    final StringBuffer cur = StringBuffer();
    int depth = 0;
    for (final String ch in m!.group(1)!.split('')) {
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
      job('unit-tests'),
      contains(
        "needs.plan.outputs.full == 'true' && needs.plan.outputs.relevant == 'true'",
      ),
    );
    expect(
      job('affected-tests'),
      contains("needs.plan.outputs.full == 'false'"),
    );
    for (final String name in <String>['unit-tests', 'affected-tests']) {
      expect(job(name), contains('needs: [plan, '), reason: name);
    }
  });

  test('多片受影响测试与全量 / 包测试一律共享主机测试库，失败或取消不放行', () {
    expect(
      job('host-test-libs'),
      contains(
        "if: needs.plan.outputs.relevant == 'true' && needs.plan.outputs.host_ready != 'true'",
      ),
    );
    final String affected = job('affected-tests');
    expect(
      affected,
      contains(
        r"""!cancelled() && needs.plan.result == 'success' &&
          needs.plan.outputs.full == 'false' && needs.plan.outputs.relevant == 'true' &&
          (needs.host-test-libs.result == 'success' ||
           (needs.host-test-libs.result == 'skipped' && needs.plan.outputs.host_ready == 'true'))""",
      ),
    );
    expect(affected, contains('from-artifact: host-test-libs-linux-x64'));
    expect(affected, isNot(contains("rust-cache: 'true'")));
    expect(affected, contains("steps.hostlibs.outcome == 'success'"));
  });

  test('PR 分流只决定任务位置，两路失败都阻止 build 通过', () {
    final YamlMap build = workflowYaml('main.yml')['jobs']['build'] as YamlMap;
    expect(build['strategy']['fail-fast'], isFalse);
    expect(
      build['strategy']['matrix']['part'],
      r"""${{ fromJSON(needs.plan.outputs.split_android == 'true' && '["analysis","android"]' || '["combined"]') }}""",
    );
    expect(build['with']['part'], r'${{ matrix.part }}');
    expect(build.containsKey('continue-on-error'), isFalse);
    final List<YamlMap> steps = buildSteps();
    final YamlMap r8 = steps.singleWhere((YamlMap step) => step['id'] == 'r8');
    expect(
      buildSelection(r8),
      unorderedEquals(<String>[
        "github.event_name == 'pull_request'",
        "inputs.part != 'analysis'",
      ]),
    );
    for (final String name in <String>[
      'Run dart analyze',
      'Analyze the standalone packages (not workspace members)',
      'fushi_lints gate (plugin-loaded sentinel + allowance ratchet)',
      'Analyze packages that mount fushi_lints',
    ]) {
      expect(
        buildSelection(steps.namedStep(name)),
        contains("inputs.part != 'android'"),
        reason: name,
      );
    }
    final YamlMap gradle = steps.namedStep('Cache Gradle caches');
    expect(steps.indexOf(r8), lessThan(steps.indexOf(gradle)));
    expect(
      gradle['if'],
      contains(
        "github.event_name != 'pull_request' || steps.r8.outputs.needed == 'true'",
      ),
    );
    final String plan = job('plan');
    expect('gh api --paginate'.allMatches(plan), hasLength(1));
    expect(r'cat "$RUNNER_TEMP/pr-paths"'.allMatches(plan), hasLength(2));
    expect(plan, contains('echo "split_android=true"'));
  });

  test('plan 判不出来时一律跑全量（fail safe）', () {
    final String plan = job('plan');
    // 非 PR 事件、进 main、标签、清单取不到 / 为空 / 可能被截断。
    for (final String guard in <String>[
      r'[ "$EVENT_NAME" = "pull_request" ] || full ',
      r'[ "$BASE_REF" = "develop" ] || full ',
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

  test('选测看不全的改动仍只跑快门：开全部包测试、日志写明，不自动跑全量', () {
    // 2026-12-31：合并不等 CI，16 片单测在 PR 上只会挤占 develop 全量的机器；全量由合并后的
    // release.yml 跑，full-ci 标签提前打开。本机门（外部 PR）仍按同一个 pattern 跑全量。
    final String plan = job('plan');
    // shell 的 then 分支：从这条 if 到它自己的 elif。
    final String? hit = RegExp(
      r'if hit="\$\(grep -m1 -P "\$pattern"[\s\S]*?\n *elif ',
    ).stringMatch(plan);
    expect(hit, isNotNull, reason: 'plan 缺全量 pattern 的命中分支');
    expect(hit, isNot(contains('full "changed')));
    expect(hit, contains('every_package=true'));
    expect(hit, contains('title=Beyond the fast gate::'));
    expect(
      plan,
      contains(r'if [ "$every_package" = true ] || grep -qE "$all_packages"'),
    );
  });

  test('仅主机测试和 Jammy 工具链变更不编 APK，Android 源码只编 APK', () {
    RegExp trigger(String name) =>
        RegExp(RegExp(r"pattern='([^']+)'").firstMatch(job(name))![1]!);
    final RegExp plan = trigger('plan');
    final RegExp r8 = RegExp(buildR8Pattern());
    for (final String dir in <String>['host-test-libs', 'jammy-gcc14']) {
      final String path = '.github/actions/$dir/action.yml';
      expect(plan.hasMatch(path), isTrue, reason: path);
      expect(r8.hasMatch(path), isFalse, reason: path);
      expect(
        workflowSteps(
          'main.yml',
          'build',
        ).any((YamlMap s) => s['uses'] == './.github/actions/$dir'),
        isFalse,
        reason: dir,
      );
    }
    for (final String path in <String>[
      '.github/actions/host-test-libs-android/action.yml',
      '.github/actions/android-native-libs/action.yml',
      '.github/actions/native-store-names/names.sh',
      '.github/actions/new-action/action.yml',
      '.github/workflows/main.yml',
      '.github/workflows/_build-android.yml',
      'tool/native_crates.py',
      'native/crates.json',
      'ci/apply-patches.sh',
      'ci/ensure_android_ndk.sh',
      'ci/patches/hosted/example-1.0.0/lib/a.dart',
      'ci/new_script.sh',
      'pubspec.lock',
    ]) {
      expect(plan.hasMatch(path), isTrue, reason: path);
      expect(r8.hasMatch(path), isTrue, reason: path);
    }
    for (final String path in <String>[
      'fushi/android/app/build.gradle',
      'packages/example/android/src/Main.kt',
    ]) {
      expect(plan.hasMatch(path), isFalse, reason: path);
      expect(r8.hasMatch(path), isTrue, reason: path);
    }
  });

  test('进不了应用测试进程的脚本、数据和文档不触发全量', () {
    final RegExp plan = RegExp(
      RegExp(r"pattern='([^']+)'").firstMatch(job('plan'))![1]!,
    );
    final RegExp r8 = RegExp(buildR8Pattern());
    for (final String path in <String>[
      'ci/ios_sdk.py',
      'ci/ios_sdk_test.py',
      'ci/comprehensive-test.ps1',
      'ci/emulator-test.sh',
      'ci/lib/provision-ankidroid.sh',
      'tool/feedback_link.mjs',
      'tool/bug.dart',
      'fushi/tool/dist_test/worker_run.sh',
      'fushi/tool/test_flow/suite_timings.json',
      'native/fushi_fsrs/README.md',
      'docs/agent/fast-workflow.md',
    ]) {
      expect(plan.hasMatch(path), isFalse, reason: path);
      expect(r8.hasMatch(path), isFalse, reason: path);
    }
    for (final String path in <String>[
      'fushi/tool/flutter_test_failures.dart',
      'fushi/tool/test_flow/suite_timings.dart',
      'tool/native_crates.py',
      'tool/vendored_binaries.json',
    ]) {
      expect(plan.hasMatch(path), isTrue, reason: path);
    }
    // 包测试会读这几棵树（AnkiDroid 通道源码、原生构建脚本），不跑全量时也要跑全部包。
    expect(job('plan'), contains("all_packages='^(fushi/android/|tool/|ci/)'"));
    expect(job('plan'), contains(r'grep -qE "$all_packages" <<<'));
  });

  test('仓库级 cargo 配置：PR 与合并后都有编 arm64 的门', () {
    // native-fsrs-gate 的 Android job 不编 arm64，理由是同一改动下 main.yml / release.yml 会编；
    // 它监听的输入另外两处必须也监听，否则只改这一个文件时没有任何一处编 arm64。
    const String path = '.cargo/config.toml';
    expect(File('../$path').existsSync(), isTrue);
    expect(
      File('../.github/workflows/native-fsrs-gate.yml').readAsStringSync(),
      contains("- '$path'"),
    );
    expect(
      workflowPathFilters('main.yml').expand((List<String> l) => l),
      contains(path),
    );
    final YamlMap push = workflowYaml('release.yml')['on']['push'] as YamlMap;
    expect(push['paths'], contains(path));
    expect(RegExp(buildR8Pattern()).hasMatch(path), isTrue);
    expect(
      RegExp(
        RegExp(r"pattern='([^']+)'").firstMatch(job('plan'))![1]!,
      ).hasMatch(path),
      isTrue,
    );
  });

  test('plan 的全量 pattern 加 apk_only 盖住 R8 门 pattern', () {
    // build job 的 R8 / JVM 步骤按 steps.r8 的 pattern 决定跑不跑；R8 门命中的改动面（原生 / 插件 /
    // pubspec）选测看不全，必须判全量。只有 Android 源码例外：它进不了 flutter_tester，由 Android job
    // 与点名它的守卫覆盖（选得中每一个：fast_gate_selection_premise_guard_test.dart），登记在
    // apk_only，只拆出 Android job、不跑九片。
    final List<String> plan = alternatives(job('plan'));
    final List<String> apkOnly = RegExp(
      r"apk_only='\^\((.+)\)'",
    ).firstMatch(job('plan'))![1]!.split('|');
    buildR8Pattern(); // 原文里唯一的 pattern 行就是 r8 步骤那一行
    final List<String> r8 = alternatives(androidBuildText());
    expect(r8.length, greaterThanOrEqualTo(8), reason: 'R8 pattern 解析塌了');
    for (final String alt in r8) {
      expect(
        <String>[...plan, ...apkOnly],
        contains(alt),
        reason: 'plan pattern 缺 R8 门的分支 $alt',
      );
    }
    expect(apkOnly, <String>['fushi/android/', 'packages/[^/]+/android/']);
    expect(plan.toSet().intersection(apkOnly.toSet()), isEmpty);
    expect(r8, contains(r'native/(?![^/]+/tests/.*[.](rs|cpp)$|.*[.]md$)'));
    expect(job('plan'), contains(r'grep -m1 -P "$pattern"'));
    expect(buildR8(), contains(r'grep -qP "$pattern"'));
    expect(job('plan'), contains('previous_filename'));
    // 选测看不见影响面的测试基础设施：改了就全量。
    for (final String alt in <String>[
      r'fushi/tool/(?!dist_test/|test_flow/suite_timings[.]json$)',
      r'fushi/dart_test\.yaml$',
      r'fushi/test/flutter_test_config\.dart$',
    ]) {
      expect(plan, contains(alt));
    }
  });

  test('包测试及其专用准备步骤在 packages 没改动时跳过，改了就跑', () {
    // 看步骤 if 的「选择」部分（CiStep.selection）：`!cancelled()` /
    // `steps.<id>.outcome == 'success'` 只是 job 内的先后依赖
    // （tool/test_flow/ci_step_independence.dart），不改变这一步在哪些 PR 上跑。
    const String gate = "needs.plan.outputs.packages == 'true'";
    for (final String step in <String>[
      // 包测试要的 Rust 库是 host-test-libs job 编好的 artifact（只下载，不挂门）；挂门的是只为包测试
      // 服务的准备步骤与包测试本身。
      'Restore RWKV weights cache',
      'Fetch RWKV weights (pinned URL, SHA-256 checked)',
      'Run package tests',
    ]) {
      expect(
        stepOf('package-tests', step).selection,
        gate,
        reason: '$step 没挂 packages 门（或多挂了别的选择条件）',
      );
    }
    expect(job('plan'), contains("grep -qE '^packages/'"));
    final YamlMap call = workflowYaml('main.yml')['jobs']['build'] as YamlMap;
    expect(
      call['with']['packages'],
      r"${{ needs.plan.outputs.packages == 'true' }}",
    );
    expect(
      buildSelection(
        buildSteps().namedStep('Analyze packages that mount fushi_lints'),
      ),
      <String>['inputs.packages', "inputs.part != 'android'"],
    );
    expect(buildSelection(buildSteps().namedStep('Run dart analyze')), <String>[
      "inputs.part != 'android'",
    ]);
    // test/js alone does not trigger the Flutter build. Run it on the
    // existing Node runner, independent of the Dart plan and native jobs.
    const String js = 'Run JS behavior tests (jsdom)';
    final CiJob node = parseCiWorkflow(
      'main.yml',
      mainWorkflow,
    ).jobs.singleWhere((CiJob j) => j.id == 'browser-extension');
    // Only the PR-title / body edits that BUG-6000 skips everywhere.
    expect(
      node.condition,
      r"${{ github.event.action != 'closed' && (github.event.action != 'edited' || github.event.changes.base != null) }}",
    );
    expect(node.needs, isEmpty);
    expect(node.sequence.first.inputs['persist-credentials'], 'false');
    // 稀疏检出漏了整棵树时，按目录枚举的守卫会静默少查一组文件。
    // 对照实际 YAML，跨包查询必须同时读 pubspec 与 lib，不能只列当前包名。
    final YamlMap checkout =
        workflowDirectSteps('main.yml', node.id).first['with'] as YamlMap;
    expect(checkout['sparse-checkout-cone-mode'], isFalse);
    final List<String> roots = const LineSplitter().convert(
      checkout['sparse-checkout'] as String,
    );
    expect(
      roots,
      containsAll(<String>[
        '/.gitignore',
        '/fushi/.gitignore',
        '/test/js/',
        '/tools/browser-extension/',
        '/tools/popup/',
        '/tool/reader_pitch_headless/',
        for (final String dir in [
          'assets',
          'i18n_src',
          'integration_test',
          'lib',
          'test/pages',
          'test_driver',
          'tool',
        ])
          '/fushi/$dir/',
        for (final String group in ['packages', 'third_party']) ...[
          '/$group/*/pubspec.yaml',
          '/$group/*/lib/',
        ],
      ]),
    );
    expect(
      roots.where((String root) => root.trimLeft().startsWith('!')),
      isEmpty,
    );
    final CiStep tests = stepOf(node.id, js);
    expect(tests.selection, isNull);
    expect(tests.script.join('\n'), contains('npm test'));
    expect(job(node.id), contains('working-directory: test/js'));
    expect(
      buildSteps().any((YamlMap s) => s['name'] == js),
      isFalse,
      reason: 'jsdom 跑在 browser-extension，不进 Flutter 构建',
    );
  });

  test('PR 包测试三组互补，在全局选测后才按同一提交分配', () {
    // plan 给的是还要跑的组；「一组都不漏」在 shared_jobs_test.dart 里实跑那一步。
    expect(
      workflowJob('main.yml', 'package-tests')['strategy']['matrix']['group'],
      r'${{ fromJSON(needs.plan.outputs.package_groups) }}',
    );
    expect(
      jsonDecode(
        '${(workflowYaml('main.yml')['env'] as YamlMap)['PACKAGE_GROUPS']}',
      ),
      <String>['largest', 'second', 'rest'],
    );
    final String script = job('package-tests');
    expect(script, contains(r'PACKAGE_GROUP: ${{ matrix.group }}'));
    expect(script, contains('git ls-tree -rz --name-only HEAD -- packages/'));
    final String code = workflowRuns(
      'main.yml',
      'package-tests',
    ).split("python3 -c '\n").last.split("\n' ").first;
    final List<String> python = resolvePython3();
    ProcessResult ranked(List<String> files) {
      final String input = jsonEncode(files.join('\x00'));
      return Process.runSync(python.first, <String>[
        ...python.skip(1),
        '-c',
        'import io,sys\nsys.stdin=io.TextIOWrapper(io.BytesIO($input.encode()))\n$code',
        'vendor',
      ]);
    }

    final List<String> paths = <String>[
      'packages/b/test/sub/y_test.dart',
      'packages/a/test/x_test.dart',
      'packages/b/test/helper.dart',
      'packages/b/lib/z_test.dart',
      'packages/vendor/test/x_test.dart',
      'packages/vendor/test/y_test.dart',
    ];
    expect(ranked(paths).stdout.toString().trim(), 'a b');
    paths.add('packages/b/test/z_test.dart');
    expect(ranked(paths).stdout.toString().trim(), 'b a');
    expect(ranked(<String>[]).exitCode, isNot(0));
    expect(script, contains(r'read -r largest second <<< "$ranked"'));
    expect(
      script,
      contains(r'if [[ "$name" == "$largest" ]]; then group=largest; fi'),
    );
    expect(
      script,
      contains(r'if [[ "$name" == "$second" ]]; then group=second; fi'),
    );
    final int assigned = script.indexOf(
      r'if [[ "$group" != "$PACKAGE_GROUP" ]]',
    );
    expect(
      script.indexOf(r'matched=$((matched + 1))'),
      greaterThanOrEqualTo(0),
    );
    expect(assigned, greaterThan(script.indexOf(r'matched=$((matched + 1))')));
    expect(
      assigned,
      lessThan(
        script.indexOf('dart ../../fushi/tool/flutter_test_failures.dart'),
      ),
    );
    expect(script, contains(r'[ "$matched" -eq 0 ]'));
    expect(script, contains(r'[ "$ran" -ne "$assigned" ]'));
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
        )
        // 参数只在 workflow 顶上写一次，代跑的一方也读那里。
        .replaceFirst(
          r'$AFFECTED_FLAGS',
          '${(workflowYaml('main.yml')['env'] as YamlMap)['AFFECTED_FLAGS']}',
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
    final String plan = job('plan');
    expect(plan, contains(r'gpu: ${{ steps.gpu.outputs.run }}'));
    expect(plan, contains('id: gpu\n'));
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
        stepOf(jobName, step).selection,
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

  test('合并后的全量兜底还在：release.yml 在 develop 的 push 上跑 9 片单测', () {
    // 快门选不到只经传递依赖受影响的测试；这条兜底没了，分层就是在裸奔。
    expect(workflowYaml('release.yml')['on']['push']['branches'], <String>[
      'main',
      'develop',
    ]);
    expect(
      releaseWorkflow,
      contains(
        'dart run tool/flutter_test_failures.dart '
        r'--file-shard=${{ matrix.part }}/9',
      ),
    );
  });

  // main.yml 的汇总 job ci-required（2026-12-07）：托管 CI 的一个结论，合并任务读它作参考（develop
  // ruleset 必过的是 commit status gate，托管侧由下面的 gate-status 在它绿后写，docs/agent/rules-detail.md「合并走集成 PR」）。
  // 每个未取消的 run 都要聚合；取消后不能有状态写入。
  group('必过检查 ci-required', () {
    const String reviewEvent =
        "github.event.action != 'closed' && (github.event.action != 'edited' || github.event.changes.base != null)";

    test('BUG-6000 最上层改投 develop 补跑整串，改标题或正文不抢槽、不签发 gate', () {
      final YamlMap workflow = workflowYaml('main.yml');
      final YamlMap jobs = workflow['jobs'] as YamlMap;
      final YamlMap triggers = workflow['on'] as YamlMap;
      expect(triggers['pull_request']['branches'], ['main', 'develop']);
      expect(triggers['pull_request']['types'], <String>[
        'opened',
        'synchronize',
        'reopened',
        'edited',
        'closed',
      ]);
      expect(triggers.containsKey('workflow_dispatch'), isTrue);
      expect(
        (workflow['concurrency'] as YamlMap)['group'],
        r"${{ github.workflow }}-${{ github.event.action == 'edited' && github.event.changes.base == null && github.run_id || github.event.pull_request.number || github.ref }}",
      );
      for (final String root in <String>['plan', 'browser-extension']) {
        expect(jobs[root]['if'], '\${{ $reviewEvent }}', reason: root);
      }
      expect(
        jobs['merge-permission']['if'],
        "\${{ github.event_name == 'pull_request' && $reviewEvent }}",
      );
      // 纯改标题时 plan 被跳过，必须没有写状态的机会。
      expect(jobs['host-test-libs']['needs'], ['plan']);
      expect(
        jobs['ci-required']['if'],
        contains("needs.plan.result == 'success'"),
      );
    });

    test('main.yml 不挂 workflow 级 paths：每个 PR 都建 run，必过检查不会永远等上报', () {
      final YamlMap triggers = workflowYaml('main.yml')['on'] as YamlMap;
      for (final YamlMap event in triggers.values.whereType<YamlMap>()) {
        for (final String key in <String>['paths', 'paths-ignore']) {
          expect(
            event.containsKey(key),
            isFalse,
            reason:
                '被 paths 过滤掉的 PR 根本不建 run，ci-required 永远停在等待上报、PR 合不进去；'
                '输入清单放进 plan 的 FUSHI_PATH_FILTER',
          );
        }
      }
      expect(triggers['pull_request']['branches'], <String>['main', 'develop']);
    });

    test('plan 的 relevant 判定 fail safe，且是 plan 的第一步', () {
      final String plan = job('plan');
      expect(
        plan,
        contains('relevant: \${{ steps.relevant.outputs.relevant }}'),
      );
      expect(
        plan.indexOf('id: relevant'),
        lessThan(plan.indexOf('id: decide')),
      );
      expect(plan, contains('FUSHI_PATH_FILTER: |'));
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
          job(name),
          contains("needs.plan.outputs.relevant == 'true'"),
          reason: name,
        );
      }
    });

    test('只在 PR 取消时停止汇总，正常失败时仍汇总并只认 success / skipped', () {
      final YamlMap jobs = workflowYaml('main.yml')['jobs'] as YamlMap;
      final List<String> ids = jobs.keys.cast<String>().toList();
      expect(ids, contains('ci-required'));
      final String gate = job('ci-required');
      final Set<String> needed = (jobs['ci-required']['needs'] as YamlList)
          .cast<String>()
          .toSet();
      expect(
        needed,
        <String>{...ids}..remove('ci-required'),
        reason: '新加的 job 不进 needs，它红了 ci-required 照样绿',
      );
      expect(
        job('ci-failure'),
        contains("(!cancelled() || github.event_name != 'pull_request')"),
      );
      expect(job('ci-failure'), contains('permissions: {}'));
      expect(job('ci-failure'), contains('exit 1'));
      expect(gate, contains("needs.ci-failure.result == 'skipped'"));
      expect(ids, isNot(contains('gate-status')));
      final CiStep aggregate = stepOf(
        'ci-required',
        'Every job of this workflow passed or was skipped by plan',
      );
      expect(aggregate.id, 'aggregate');
      expect(aggregate.condition, isNull);
      expect(aggregate.continueOnError, isFalse);
      for (final String id in needed) {
        expect(
          aggregate.env['RESULT_${id.replaceAll('-', '_')}'],
          '\${{ needs.$id.result }}',
        );
      }
      expect(aggregate.env.containsKey('GH_TOKEN'), isFalse);
      expect(gate, isNot(contains('toJSON(needs)')));
      expect(
        gate
            .substring(gate.indexOf('    steps:'))
            .replaceFirst(
              r'UNIT_COUNT: ${{ needs.unit-tests.outputs.shard_count }}',
              '',
            ),
        isNot(contains('.outputs.')),
      );
      expect(gate, contains('results.get("plan") != "success"'));
      expect(gate, contains('results.get("merge-permission") != "success"'));
      expect(gate, contains('result not in ("success", "skipped")'));
      expect(gate, contains('sys.exit(1)'));
    });
    test('所有相关 PR 均在 plan 命中且上传成功后替代独立备库', () {
      final CiStep warm = stepOf(
        'plan',
        'Share a verified host cache hit across test jobs',
      );
      expect(warm.id, 'warm');
      expect(
        warm.condition,
        isNot(contains("steps.decide.outputs.packages == 'true'")),
      );
      final CiStep checkout = stepOf(
        'plan',
        'Check out timing and host cache inputs',
      );
      expect(
        checkout.condition,
        contains(
          "steps.decide.outputs.full == 'true' || steps.relevant.outputs.relevant == 'true'",
        ),
      );
      expect(
        warm.condition,
        contains("steps.relevant.outputs.relevant == 'true'"),
      );
      // 几乎所有 PR 都来自 fork：这里跳过它们，每个 PR 就多排一次队（中位 34 分钟）去还原同一份缓存。
      expect(warm.condition, isNot(contains('fork')));
      expect(checkout.condition, isNot(contains('fork')));
      final YamlMap producer = workflowJob('main.yml', 'host-test-libs');
      expect(producer['strategy']['fail-fast'], isFalse);
      expect(
        producer['strategy']['matrix']['libraries'],
        r'''${{ fromJSON(needs.plan.outputs.host_split == 'true' && '["audit-cpp","rust"]' || '["all"]') }}''',
      );
      expect(
        workflowJob('main.yml', 'plan')['outputs']['host_split'],
        r"${{ steps.warm.outputs.can-split == 'true' && steps.warm.outputs.restored-artifact != 'true' }}",
      );
      expect(
        workflowDirectSteps('main.yml', 'host-test-libs').namedStep(
          'Build the host test libraries (native/crates.json)',
        )['with']['build-part'],
        r'${{ matrix.libraries }}',
      );
      final List<YamlMap> hostSteps = actionDirectSteps(
        './.github/actions/host-test-libs',
        null,
      );
      YamlMap host(String id) => hostSteps.singleWhere((s) => s['id'] == id);
      expect(
        host('upload')['with']['name'],
        r"${{ inputs.build-part == 'audit-cpp' && format('{0}-audit-cpp', inputs.upload-artifact) || inputs.upload-artifact }}",
      );
      expect(
        host('paired')['with']['name'],
        r'${{ inputs.from-artifact }}-audit-cpp',
      );
      expect(host('paired')['if'], contains("inputs.fetch-parts == 'true'"));
      expect(host('fetch')['with']['name'], r'${{ inputs.from-artifact }}');
      expect(
        hostSteps.indexOf(host('paired')),
        lessThan(hostSteps.indexOf(host('fetch'))),
      );
      expect(host('verify')['env']['PART'], r'${{ inputs.build-part }}');
      expect(
        host('verify')['run'],
        contains(r'cache_manifest.py verify-part "$PLATFORM" "$PART"'),
      );
      expect(host('fetch')['if'], contains('success()'));
      expect(
        host('verify')['if'],
        contains("steps.fetch.outcome == 'success'"),
      );
      for (final id in ['unit-tests', 'package-tests', 'affected-tests']) {
        final use = workflowDirectSteps(
          'main.yml',
          id,
        ).singleWhere((s) => s['uses'] == './.github/actions/host-test-libs');
        expect(
          use['with']['fetch-parts'],
          r'${{ needs.plan.outputs.host_split }}',
        );
      }
      expect(warm.inputs['restore-only'], 'true');
      expect(warm.inputs['upload-artifact'], 'host-test-libs-linux-x64');
      expect(
        job('plan'),
        contains(r'host_ready: ${{ steps.warm.outputs.restored-artifact }}'),
      );
      expect(
        job('host-test-libs'),
        contains("needs.plan.outputs.host_ready != 'true'"),
      );
      for (final String id in <String>[
        'unit-tests',
        'package-tests',
        'affected-tests',
      ]) {
        final String consumer = job(id);
        expect(
          consumer,
          contains("!cancelled() && needs.plan.result == 'success'"),
          reason: id,
        );
        expect(
          consumer,
          contains(
            "needs.host-test-libs.result == 'skipped' && needs.plan.outputs.host_ready == 'true'",
          ),
          reason: id,
        );
        expect(
          consumer,
          contains('from-artifact: host-test-libs-linux-x64'),
          reason: id,
        );
      }
      expect(
        job('ci-required'),
        contains(
          "needs.host-test-libs.result == 'skipped' && needs.plan.outputs.host_ready == 'true'",
        ),
      );
      expect(
        job('ci-required'),
        contains(
          "needs.host-test-libs.result == 'skipped' && needs.plan.outputs.relevant != 'true'",
        ),
      );
    });

    test('主机测试库和所有消费者使用同一提交，不能把基线的 ABI 交给旧绑定', () {
      final CiWorkflow wf = parseCiWorkflow('main.yml', mainWorkflow);
      for (final String id in <String>[
        'plan',
        'host-test-libs',
        'unit-tests',
        'affected-tests',
        'package-tests',
      ]) {
        final CiJob target = wf.jobs.singleWhere((CiJob j) => j.id == id);
        // 工作区那一份（不带 path）；带 path 的是旁路检出（如旧 PR 头缺 Flutter
        // 安装器时从 workflow_sha 取 .ci-toolchain），不进工作区、不碰绑定。
        final CiStep checkout = target.sequence.singleWhere(
          (CiStep step) =>
              (step.uses?.startsWith('actions/checkout@') ?? false) &&
              step.inputs['path'] == null,
        );
        expect(
          checkout.inputs['ref'],
          r"${{ github.event.pull_request.head.repo.fork != true && github.event.pull_request.head.sha || '' }}",
          reason: id,
        );
        expect(checkout.inputs['persist-credentials'], 'false', reason: id);
        expect(
          target.sequence.any(
            (CiStep step) => step.uses == './.github/actions/host-test-libs',
          ),
          isTrue,
          reason: id,
        );
      }
    });

    test(
      'analysis and Android verification never wait for host test libraries',
      () {
        expect(job('build'), contains('    needs: [plan]'));
        expect(
          workflowSteps(
            'main.yml',
            'build',
          ).any((YamlMap s) => s['uses'] == './.github/actions/host-test-libs'),
          isFalse,
        );
        final String pkg = job('package-tests');
        expect(pkg, contains('    needs: [plan, host-test-libs]'));
        expect(
          pkg,
          contains(
            "needs.plan.outputs.relevant == 'true' && needs.plan.outputs.packages == 'true'",
          ),
        );
        expect(job('host-test-libs'), contains('    needs: [plan]'));
      },
    );

    test('ci-required 同机写 gate，不检出代码，只允许汇总成功后写入', () {
      final String g = job('ci-required');
      final CiJob summary = parseCiWorkflow(
        'main.yml',
        mainWorkflow,
      ).jobs.singleWhere((CiJob j) => j.id == 'ci-required');
      expect(summary.sequence.map((CiStep s) => s.id), <String>[
        'aggregate',
        'units-green',
        'gate-status',
      ]);
      expect(summary.sequence.every((CiStep s) => s.uses == null), isTrue);
      expect(g, contains('permissions:\n      statuses: write\n    steps:'));
      expect(
        g,
        contains(
          r"if: ${{ success() && steps.aggregate.outcome == 'success' && steps.units-green.outcome == 'success' && github.event.pull_request.head.repo.fork != true }}",
        ),
      );
      expect(summary.sequence.last.env['GH_TOKEN'], r'${{ github.token }}');
      expect(g, contains('statuses: write'));
      expect(
        g,
        contains(
          r'HEAD_SHA: ${{ github.event.pull_request.head.sha || github.sha }}',
        ),
      );
      expect(g, contains('-f state=success -f context=gate'));
      // gate 只写 success：写 pending / failure 会盖掉本机门先到的绿。
      expect(
        RegExp(r'state=(?!success)').hasMatch(g),
        isFalse,
        reason: 'gate-status 只许写 state=success',
      );
    });
  });

  // 全量单测的工作单元与本机门分摊（2026-12-09，fushi/tool/test_flow/unit_status.dart）：
  // 单元状态只写 success、两边按同一张钉住的表分片、gate 只在每个单元同一 digest 全绿时写。
  group('全量单测的工作单元', () {
    const String headSha =
        r'HEAD_SHA: ${{ github.event.pull_request.head.sha || github.sha }}';

    test('plan 只读选一次表，下载、查绿和报绿共用同一快照', () {
      final String plan = job('plan');
      expect(plan, contains('statuses: read'));
      expect(plan, isNot(contains('statuses: write')));
      expect(plan, contains(headSha));
      expect(
        plan,
        contains(r'PICKED: ${{ steps.suite_timings.outputs.artifact }}'),
      );
      expect(plan, contains("head.repo.fork == true && '--read-only'"));
      expect(
        plan,
        contains(r'unit_status_ci.dart resolve "--picked=$PICKED" $READ_ONLY'),
      );
      expect(plan, contains(r'table: ${{ steps.resolve.outputs.table }}'));
      final String unit = job('unit-tests');
      expect(unit, contains('    needs: [plan, host-test-libs]'));
      expect(unit, contains('statuses: write'));
      expect(
        unit,
        contains(r'SUITE_TIMINGS: ${{ needs.plan.outputs.suite_timings }}'),
      );
      expect(
        r'TABLE: ${{ needs.plan.outputs.table }}'.allMatches(unit),
        hasLength(2),
      );
      expect(job('ci-required'), contains('needs.unit-tests.result'));
    });

    test('分片：先查单元、绿了跳过；测头提交；跑绿才写 success', () {
      final String unit = job('unit-tests');
      // 检出 PR 头提交（status 挂在头提交上，本机门测的也是它），fork 照旧；不留凭据。
      expect(
        unit,
        contains(
          r'ref: ${{ github.event.pull_request.head.repo.fork != true && '
          "github.event.pull_request.head.sha || '' }}",
        ),
      );
      expect(unit, contains('persist-credentials: false'));
      final CiStep check = stepOf(
        'unit-tests',
        'Is this unit already green on the commit',
      );
      expect(
        check.script.join('\n'),
        contains(
          'tool/unit_status_ci.dart check --file-shard=\${{ matrix.shard }}/\${{ strategy.job-total }}',
        ),
      );
      final CiStep run = stepOf(
        'unit-tests',
        r'Run unit tests (main app, file shard ${{ matrix.shard }}/${{ strategy.job-total }})',
      );
      expect(run.condition, contains("steps.unit.outputs.run == 'true'"));
      // 准备步骤在单元已绿时省掉（除非第 0 片还要跑 GPU 测试，由 --setup-anyway 并进 setup）。
      for (final String step in <String>[
        'Provide baked-in secret stubs',
        'Flutter pub get',
        'Generate i18n',
      ]) {
        expect(
          stepOf('unit-tests', step).condition,
          contains("steps.unit.outputs.setup == 'true'"),
          reason: step,
        );
      }
      final CiStep post = stepOf(
        'unit-tests',
        'Mark this unit green on the commit',
      );
      expect(post.condition, contains("steps.tests.outcome == 'success'"));
      expect(post.condition, contains('success()'));
      expect(
        post.condition,
        contains('github.event.pull_request.head.repo.fork != true'),
      );
      expect(
        post.script.join('\n'),
        contains(
          'tool/unit_status_ci.dart post --file-shard=\${{ matrix.shard }}/\${{ strategy.job-total }}',
        ),
      );
      expect(post.script.join('\n'), contains(r'"--digest=$DIGEST"'));
      // 单元只经 unit_status_ci.dart 写（它只写 success）；workflow 里不手写 unit-tests/ 的 status。
      expect(
        RegExp(r'context=unit-tests').hasMatch(mainWorkflow),
        isFalse,
        reason: '单元 status 只许经 unit_status_ci.dart 写 success',
      );
      expect(
        job('unit-tests'),
        contains(r'shard_count: ${{ strategy.job-total }}'),
      );
      expect(
        mainWorkflow,
        contains(
          'shard: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]',
        ),
      );
    });

    test('ci-required 无检出，汇总后按当前提交核对分片，再写 gate', () {
      final String summary = job('ci-required');
      expect(mainWorkflow, isNot(contains('\n  units-green:\n')));
      expect(summary, isNot(contains('actions/checkout')));
      expect(
        summary,
        contains('permissions:\n      statuses: write\n    steps:'),
      );
      final CiJob gate = parseCiWorkflow(
        'main.yml',
        mainWorkflow,
      ).jobs.singleWhere((CiJob j) => j.id == 'ci-required');
      expect(gate.sequence.map((CiStep step) => step.id), <String>[
        'aggregate',
        'units-green',
        'gate-status',
      ]);
      final CiStep verify = gate.sequence[1];
      expect(verify.continueOnError, isFalse);
      expect(verify.env['FUSHI_CI_EFFECT'], 'read');
      expect(verify.env['GH_TOKEN'], r'${{ github.token }}');
      expect(
        verify.condition,
        contains("steps.aggregate.outcome == 'success'"),
      );
      expect(
        verify.condition,
        contains('github.event.pull_request.head.repo.fork != true'),
      );
      expect(
        verify.env['HEAD_SHA'],
        r'${{ github.event.pull_request.head.sha || github.sha }}',
      );
      expect(verify.env['UNIT_RESULT'], r'${{ needs.unit-tests.result }}');
      expect(
        verify.env['UNIT_COUNT'],
        r'${{ needs.unit-tests.outputs.shard_count }}',
      );
      final String body = verify.script.join('\n');
      expect(body, contains('set -euo pipefail'));
      expect(
        body,
        contains(
          r'gh api --paginate "repos/$GITHUB_REPOSITORY/commits/$HEAD_SHA/statuses?per_page=100"',
        ),
      );
      expect(
        body,
        contains(r'if [[ "$UNIT_RESULT" == skipped ]]; then exit 0; fi'),
      );
      expect(body, contains(r'[[ "$UNIT_RESULT" == success ]]'));
      expect(
        gate.sequence.last.condition,
        contains("steps.units-green.outcome == 'success'"),
      );
      expect(
        gate.sequence.last.condition,
        contains("steps.aggregate.outcome == 'success'"),
      );
    });

    test('托管内联核验与 fullyGreenDigest 对缺片、混表、重复、失败的判断一致', () {
      final String script = job('ci-required').split('id: units-green').last;
      final String code = script
          .split("python3 -c '\n")
          .last
          .split("\n        '")
          .first
          .split('\n')
          .map((String line) => line.substring(8))
          .join('\n');
      final List<String> python = resolvePython3();
      bool accepts(String input, String count) {
        final ProcessResult result = Process.runSync(
          python.first,
          <String>[
            ...python.skip(1),
            '-c',
            'import io,sys\nsys.stdin=io.StringIO(${jsonEncode(input)})\n$code',
          ],
          environment: <String, String>{'UNIT_COUNT': count},
        );
        return result.exitCode == 0;
      }

      String status(
        int i, {
        String digest = '0123456789abcdef',
        String state = 'success',
      }) => jsonEncode(<String, Object>{
        'id': i + 1,
        'context': 'unit-tests/$i-of-2',
        'state': state,
        'description': 'digest=$digest table=checked-in hosted',
      });
      final String a = status(0);
      final String b = status(1);
      final String other = status(1, digest: 'fedcba9876543210');
      for (final List<String> rows in <List<String>>[
        <String>[],
        [a],
        [a, a],
        [a, other],
        [a, status(1, state: 'failure')],
        [a, status(1, digest: '0123456789abcdef0')],
        [a, b],
        [a, other, b],
        [a, b, status(1, state: 'failure')],
        [jsonEncode(a), jsonEncode(b)],
      ]) {
        final String lines = rows.join('\n');
        expect(
          accepts(lines, '2'),
          fullyGreenDigest(parseStatusLines(lines), total: 2) != null,
          reason: lines,
        );
      }
      for (final String count in <String>['', '0', '-1', '3', '2x']) {
        expect(accepts('$a\n$b', count), isFalse);
      }
      expect(accepts('$a\n$b\n{}', '2'), isFalse);
    });
  });
}
