// 守卫：一个检查步骤红了，不许把同一 job 里另一个检查的结论一起吞掉；检查红了，
// 不许有任何发布 / 上传 / 部署 / 入库 / 通知的步骤照跑。
//
// 背景（2026-12）：PR #4776 的 ci-config-gate guards job 里「Build the host test
// libraries」因 develop 当时已知的导出缺口红了，排在后面的「Run workflow /
// release-script guard tests」被隐式 success() 整步跳过，它往 main.yml 新加、没登记
// 进 pre-push 账本的步骤一次都没被查到，带着红 CI 合进了 develop。同一个机制在
// main.yml build、build-multiplatform 三个平台 job、发布流水线等处都有。
//
// 默认拒绝（第二轮复审后重写）：按名字 / 命令认「是不是检查」的表永远认不全（shellcheck、
// actionlint、新脚本），所以那张表不再决定一步受不受管，只决定它该怎么表态：
// 1. 每个 job / composite action 里，第一步之后的每一步都显式写状态函数（顶层 && 合取项），
//    不许隐式 success()；状态函数出现在 || / !( ) 里或写两个都红；
// 2. 跑两个及以上检查的 job，每个检查 `!cancelled() && steps.<依赖>.outcome == 'success'`；
// 3. 检查点名（直接或经它点名的步骤间接）的步骤，若前面还有它没声明依赖的检查，不许挂
//    success()（显式也不行）；唯一结构化放行：声明为 publish / deploy 的步骤（部署后冒烟）；
// 4. 副作用由步骤自己在 env 里声明 FUSHI_CI_EFFECT（publish / deploy / store / notify / none）：
//    job 能写（token 有写权限或读了能写的 secret）的非检查步骤、composite action 的非检查
//    步骤、用写类 action 的步骤、调用里面有副作用的 composite 的步骤都必须声明；在失败后照跑的
//    步骤只能声明 none；声明了副作用的步骤 if 顶层必须有 success()（或只在 failure() 跑的回滚）；
// 5. 有副作用的 job 里检查不许 continue-on-error（除非本 job 每个副作用都点名它）；只报告不
//    挡路的步骤声明 FUSHI_CI_ROLE: diagnostic；
// 6. 检查不许排在同 job 有副作用的步骤之后（点名 publish / deploy 步骤的部署后验证除外）；
// 7. 有副作用、job 级 always() / !cancelled() 的 job，每个 needs 都写进 if 的顶层合取项；
// 8. if 里读的 steps.<id> 必须是本 job 前面真有的步骤。
//
// 红了怎么办：照报错改那一步的 if / env；不要给步骤改名、把命令包进脚本或乱声明 none 绕过
// 判定器（声明是给审查看的契约，写错就是撒谎）。
//
// 路径写全（../.github/…）：ci-config-gate.yml 按这个字样挑守着 workflow 的测试。
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/ci_step_independence.dart';
import '../../tool/test_flow/ci_workflows.dart';
import '../../tool/test_flow/pre_push_ci_gates.dart';

void main() {
  final String repo = Directory.current.parent.path;
  final Map<String, CiWorkflow> workflows = readCiWorkflows(repo);
  final Map<String, CiJob> actions = readCiCompositeActions(repo);

  int checksOf(CiJob job) => job.sequence
      .where((CiStep s) => isCiCheckStep(s, actions: actions))
      .length;

  String real(String file) => File(
    '../.github/workflows/$file',
  ).readAsStringSync().replaceAll('\r\n', '\n');

  String realAction(String name) => File(
    '../.github/actions/$name/action.yml',
  ).readAsStringSync().replaceAll('\r\n', '\n');

  /// [file] 的真文本把 [from] 换成 [to]（[from] 必须原样在文本里）。
  String mutate(String file, String from, String to) {
    final String text = real(file);
    expect(text, contains(from), reason: '$file 里找不到变异锚点：$from');
    return text.replaceFirst(from, to);
  }

  /// 全部真 workflow 与 composite action，其中 [file] 换成 [text]、[action] 换成
  /// [actionText]，的全部违规。
  List<String> violationsWith({
    String? file,
    String? text,
    String? action,
    String? actionText,
  }) {
    final Map<String, CiWorkflow> wfs = Map<String, CiWorkflow>.of(workflows);
    if (file != null) wfs[file] = parseCiWorkflow(file, text!);
    final Map<String, CiJob> acts = Map<String, CiJob>.of(actions);
    if (action != null) {
      acts[action] = parseCiCompositeAction(action, actionText!);
    }
    return ciIndependenceViolationsOf(wfs, acts);
  }

  group('真 workflow 与 composite action', () {
    test('../.github/workflows 与 ../.github/actions 下零违规', () {
      expect(ciIndependenceViolationsOf(workflows, actions), isEmpty);
    });

    test('没有塌：认得出成批的多检查 job、声明的副作用与 composite action', () {
      final List<String> multi = <String>[
        for (final CiWorkflow w in workflows.values)
          for (final CiJob j in w.jobs)
            if (checksOf(j) >= 2) '${w.file}/${j.id}',
      ];
      expect(multi.length, greaterThanOrEqualTo(20), reason: '$multi');
      for (final String known in <String>[
        'ci-config-gate.yml/guards',
        'main.yml/build',
        'main.yml/affected-tests',
        'build-multiplatform.yml/windows',
        'build-multiplatform.yml/macos',
        'build-multiplatform.yml/linux-server',
        'server-gate.yml/server',
        'release.yml/tests',
        'release-desktop.yml/windows',
      ]) {
        expect(multi, contains(known));
      }
      final Map<CiEffect, int> effects = <CiEffect, int>{};
      int steps = 0;
      int explicit = 0;
      for (final CiWorkflow w in workflows.values) {
        for (final CiJob j in w.jobs) {
          for (int i = 0; i < j.sequence.length; i++) {
            final CiStep s = j.sequence[i];
            final CiEffect? e = ciEffectOf(s, actions: actions);
            if (e != null) effects[e] = (effects[e] ?? 0) + 1;
            if (i > 0) {
              steps++;
              if (ciStatusOf(s.condition) != CiStatus.implicit) explicit++;
            }
          }
        }
      }
      // 2026-12-02 第三轮实测：发布 / 部署 / 入库 / 通知四类都有成批实例。
      expect(effects[CiEffect.publish], greaterThanOrEqualTo(20));
      expect(effects[CiEffect.store], greaterThanOrEqualTo(30));
      expect(effects[CiEffect.deploy], greaterThanOrEqualTo(5));
      expect(effects[CiEffect.notify], greaterThanOrEqualTo(4));
      // 第一步之后的步骤全部显式表态（规则 1 的真实覆盖面，约 900 步）。
      expect(steps, greaterThanOrEqualTo(800));
      expect(explicit, steps);
      expect(
        actions.keys,
        containsAll(<String>[
          'host-test-libs',
          'native-artifact-store',
          'fetch-vendored-binaries',
        ]),
      );
    });

    test('fetch-vendored-binaries 只取件不入库；持久保存是调用方排在 job 末尾的独立步骤', () {
      final CiJob fetch = actions['fetch-vendored-binaries']!;
      for (final CiStep s in fetch.sequence) {
        expect(
          ciEffectOf(s, actions: actions),
          isNull,
          reason: '「${s.name}」：composite 里的 success() 只看 composite 自己的前序步骤',
        );
      }
      int durable = 0;
      for (final CiWorkflow w in workflows.values) {
        for (final CiJob j in w.jobs) {
          for (final CiStep s in j.sequence) {
            if (s.uses != './.github/actions/fetch-vendored-binaries' ||
                s.inputs['durable'] != 'true') {
              continue;
            }
            durable++;
            final Iterable<CiStep> saves = j.sequence.where(
              (CiStep x) =>
                  x.inputs['name'] ==
                  '\${{ steps.${s.id}.outputs.store-name }}',
            );
            expect(saves, hasLength(1), reason: '${w.file}/${j.id} ${s.name}');
            expect(ciDeclaredEffectOf(saves.single), CiEffect.store);
            expect(
              ciConditionConjuncts(saves.single.condition!),
              contains('success()'),
            );
          }
        }
      }
      expect(durable, greaterThanOrEqualTo(10));
    });

    test('发布 job 显式依赖本平台构建与 tests job', () {
      CiJob job(String file, String id) =>
          workflows[file]!.jobs.singleWhere((CiJob j) => j.id == id);
      final CiJob android = job('release.yml', 'publish-android');
      expect(android.needs, containsAll(<String>['build', 'tests']));
      expect(android.condition, contains("needs.build.result == 'success'"));
      expect(android.condition, contains("needs.tests.result == 'success'"));
      final CiJob catalog = job('release.yml', 'publish-settings-catalog');
      expect(catalog.needs, contains('tests'));
      // 设置目录 artifact 只在 checks 分片 analyze + 包测试都绿之后上传。
      final List<CiStep> tests = job('release.yml', 'tests').sequence;
      final int upload = tests.indexWhere(
        (CiStep s) => s.name == 'Upload settings catalog',
      );
      final int packages = tests.indexWhere(
        (CiStep s) => s.name == 'Run package tests',
      );
      expect(packages, greaterThanOrEqualTo(0));
      expect(upload, greaterThan(packages));
      expect(
        ciConditionConjuncts(tests[upload].condition!),
        contains('success()'),
      );
      final CiJob desktop = job('release-desktop.yml', 'publish');
      for (final String need in <String>['windows', 'macos', 'ios', 'linux']) {
        expect(desktop.condition, contains('needs.$need.result'));
      }
    });
  });

  group('变异（复审 M1–M6 与本轮新增）：每个都必须报违规', () {
    void red(String label, List<String> v, Matcher m) {
      expect(v, isNotEmpty, reason: label);
      expect(v, contains(m), reason: '$label\n${v.join('\n')}');
    }

    const String policy = '      - name: Validate unified release policy\n';

    test('M1 / M1b / M1c：插一个没写 if 的未知 / 已知检查', () {
      for (final List<String> c in <List<String>>[
        <String>['M1', 'Lint workflows', 'actionlint'],
        <String>['M1b', 'Foo unit tests', 'python3 tool/foo_test.py'],
        <String>['M1c', 'Shellcheck scripts', 'shellcheck tool/x.sh'],
        // 名字、命令都不在检查表里的检查：默认拒绝照样红。
        <String>['M1d', 'Tidy scripts', 'bash tool/tidy.sh'],
      ]) {
        red(
          c[0],
          violationsWith(
            file: 'ci-config-gate.yml',
            text: mutate(
              'ci-config-gate.yml',
              policy,
              '      - name: ${c[1]}\n        run: ${c[2]}\n$policy',
            ),
          ),
          contains('「${c[1]}」挂在隐式 success()'),
        );
      }
    });

    const String publishStep =
        '      - name: Publish desktop channel release\n'
        "        if: \${{ success() && steps.channel.outputs.publish_managed_release == 'true' }}\n"
        '        env:\n'
        '          FUSHI_CI_EFFECT: publish\n';

    test('M2a / M2b：换个名字、换个脚本发布，在失败后照跑', () {
      red(
        'M2a',
        violationsWith(
          file: 'release-desktop.yml',
          text: mutate(
            'release-desktop.yml',
            publishStep,
            '      - name: Upload desktop channel release\n'
                "        if: \${{ always() && steps.channel.outputs.publish_managed_release == 'true' }}\n"
                '        run: bash tool/ship_release.sh\n'
                '$publishStep',
          ),
        ),
        contains('「Upload desktop channel release」没在自己的 env 里声明'),
      );
      red(
        'M2b',
        violationsWith(
          file: 'release-desktop.yml',
          text: mutate(
            'release-desktop.yml',
            publishStep,
            '      - name: Ship it\n'
                '        id: shipit\n'
                "        if: \${{ !cancelled() && steps.channel.outputs.publish_managed_release == 'true' }}\n"
                '        run: bash tool/ship_release.sh\n'
                '$publishStep',
          ),
        ),
        contains('「Ship it」没在自己的 env 里声明'),
      );
      // 声明了副作用却 always()。
      red(
        'M2a′',
        violationsWith(
          file: 'release-desktop.yml',
          text: mutate(
            'release-desktop.yml',
            publishStep,
            publishStep.replaceFirst('success()', 'always()'),
          ),
        ),
        contains('在前面失败后照跑'),
      );
    });

    test('M2c：状态函数藏进 ||', () {
      red(
        'M2c',
        violationsWith(
          file: 'release-desktop.yml',
          text: mutate(
            'release-desktop.yml',
            publishStep,
            publishStep.replaceFirst(
              "\${{ success() && steps.channel.outputs.publish_managed_release == 'true' }}",
              r'${{ success() || always() }}',
            ),
          ),
        ),
        contains('状态函数不是顶层 && 合取项'),
      );
    });

    test('M3a / M3b：composite action 里藏一个副作用', () {
      const String anchor = '  steps:\n';
      for (final List<String> c in <List<String>>[
        <String>['M3a', 'bash tool/sync_translations_remote.sh'],
        <String>['M3b', 'gh release upload i18n strings.json --clobber'],
      ]) {
        final String text = realAction('gen-i18n');
        expect(text, contains(anchor));
        red(
          c[0],
          violationsWith(
            action: 'gen-i18n',
            actionText: text.replaceFirst(
              anchor,
              '$anchor    - name: Refresh translations\n'
              '      shell: bash\n'
              '      run: ${c[1]}\n',
            ),
          ),
          contains('「Refresh translations」没在自己的 env 里声明'),
        );
      }
      // fetch-vendored-binaries 把入库塞回去：调用方（!cancelled()）跟着红。
      final String fetch = realAction('fetch-vendored-binaries');
      red(
        'M3c',
        violationsWith(
          action: 'fetch-vendored-binaries',
          actionText:
              '$fetch\n'
              '    - name: Save vendored binaries to native artifact store\n'
              "      if: \${{ success() && inputs.durable == 'true' }}\n"
              '      env:\n'
              '        FUSHI_CI_EFFECT: store\n'
              '      uses: ./.github/actions/native-artifact-store\n'
              '      with:\n'
              '        mode: save\n'
              '        name: x\n'
              '        path: y\n',
        ),
        contains('composite action 里有声明 store'),
      );
    });

    test('M5：有副作用的 job 里给检查加 continue-on-error', () {
      red(
        'M5',
        violationsWith(
          file: 'release-desktop.yml',
          text: mutate(
            'release-desktop.yml',
            '      - name: Verify installed payload is signed\n',
            '      - name: Verify installed payload is signed\n'
                '        continue-on-error: true\n',
          ),
        ),
        contains('检查「Verify installed payload is signed」是 continue-on-error'),
      );
      // 诊断步骤去掉声明就回到「continue-on-error 的检查」。
      red(
        'M5b',
        violationsWith(
          file: 'release-desktop.yml',
          text: mutate(
            'release-desktop.yml',
            '          FUSHI_CI_ROLE: diagnostic\n',
            '',
          ),
        ),
        contains('检查「Verify Windows Dart symbols」是 continue-on-error'),
      );
    });

    test('M6 / M6b / M7：被检查点名的准备步骤挂显式 success()', () {
      red(
        'M6',
        violationsWith(
          file: 'ci-config-gate.yml',
          text: mutate(
            'ci-config-gate.yml',
            "      - name: Build the host test libraries (native/crates.json)\n"
                "        if: \${{ !cancelled() && steps.vendored.outcome == 'success' }}\n",
            "      - name: Build the host test libraries (native/crates.json)\n"
                '        id: hostlibs\n'
                r'        if: ${{ success() }}'
                '\n',
          ),
        ),
        contains('一起跳过'),
      );
      red(
        'M6b',
        violationsWith(
          file: 'main.yml',
          text: mutate(
            'main.yml',
            '      id: i18n\n'
                "      if: \${{ !cancelled() && steps.pubget.outcome == 'success' }}\n",
            '      id: i18n\n'
                "      if: \${{ success() && steps.pubget.outcome == 'success' }}\n",
          ),
        ),
        contains('一起跳过'),
      );
      red(
        'M7',
        violationsWith(
          file: 'build-multiplatform.yml',
          text: mutate(
            'build-multiplatform.yml',
            "        if: \${{ !cancelled() && steps.mihon_runtime_store.outcome == 'success' && steps.mihon_runtime_store.outputs.hit != 'true' }}\n",
            "        if: \${{ success() && steps.mihon_runtime_store.outputs.hit != 'true' }}\n",
          ),
        ),
        contains('一起跳过'),
      );
    });

    test('M8：入库排到检查前面', () {
      final String text = real('release.yml');
      final int at = text.indexOf(
        '    - name: Save vendored binaries to native artifact store\n',
      );
      expect(at, greaterThan(0));
      // 这一步到下一步（或下一个 job）为止。
      final List<String> rest = text.substring(at).split('\n');
      int n = 1;
      while (n < rest.length &&
          (rest[n].startsWith('      ') || rest[n].trim().isEmpty)) {
        n++;
      }
      final String save = '${rest.take(n).join('\n')}\n';
      const String anchor = '    - name: Verify release APK signing schemes';
      expect(text, contains(anchor));
      red(
        'M8',
        violationsWith(
          file: 'release.yml',
          text: text
              .replaceFirst(save, '')
              .replaceFirst(anchor, '$save$anchor'),
        ),
        contains('排在有副作用（store）的「Save vendored binaries'),
      );
    });

    test('M9：发布 job 用 !cancelled() 却不写某个 needs 的 result', () {
      red(
        'M9',
        violationsWith(
          file: 'release.yml',
          text: mutate(
            'release.yml',
            "(needs.tests.result == 'success' || (github.event_name == 'workflow_dispatch' && github.event.inputs.skip_tests == 'true' && needs.tests.result == 'skipped')) && ",
            '',
          ),
        ),
        contains('needs.tests.result'),
      );
    });

    test('M10：job 级 env 整片声明 none', () {
      red(
        'M10',
        violationsWith(
          file: 'release-desktop.yml',
          text: mutate(
            'release-desktop.yml',
            '    runs-on: ubuntu-latest\n    timeout-minutes: 30\n    permissions:\n      contents: write\n',
            '    runs-on: ubuntu-latest\n    timeout-minutes: 30\n    env:\n      FUSHI_CI_EFFECT: none\n    permissions:\n      contents: write\n',
          ),
        ),
        contains('job / workflow 级 env 写了 FUSHI_CI_EFFECT'),
      );
    });
  });

  group('判定器', () {
    CiStep run(
      String name, {
      String? id,
      String? condition,
      bool coe = false,
      List<String> script = const <String>['true'],
      Map<String, String> env = const <String, String>{},
      Set<String> secrets = const <String>{},
    }) => CiStep(
      name,
      script,
      id: id,
      condition: condition,
      continueOnError: coe,
      env: env,
      ownEnv: env,
      secrets: secrets,
    );

    CiStep uses(
      String uses, {
      String? name,
      String? id,
      String? condition,
      Map<String, String> inputs = const <String, String>{},
      Map<String, String> env = const <String, String>{},
    }) => CiStep(
      name ?? 'uses: $uses',
      const <String>[],
      uses: uses,
      id: id,
      condition: condition,
      inputs: inputs,
      env: env,
      ownEnv: env,
    );

    const Map<String, String> none = <String, String>{kCiEffectEnv: 'none'};
    Map<String, String> fx(String kind) => <String, String>{kCiEffectEnv: kind};

    /// 只读 job（显式 contents: read）。
    List<String> judge(List<CiStep> steps) => ciIndependenceViolations(
      CiJob(
        'j',
        steps,
        permissions: const <String, String>{'contents': 'read'},
      ),
    );

    const String ok =
        r"${{ !cancelled() && steps.setup.outcome == 'success' }}";
    const String s = r'${{ success() }}';

    test('按步骤名认检查：检查动词开头、「… and run / verify」、检查词；准备动词开头的不算', () {
      for (final String name in <String>[
        'Run dart analyze',
        'Verify fushi_p2p is in the Windows bundle',
        'Check rustfmt',
        'Analyze fushi_server',
        'Validate unified release policy',
        'Smoke-load the fushi_rwkv DLL',
        'Reject pre-rewrite history',
        'cargo test --release (fushi_compute)',
        'cargo check (iOS umbrella, host)',
        'fushi_lints gate (plugin-loaded sentinel)',
        'Golden tests live under test/goldens',
        'Bundle fushi_p2p into fushi_server and run its FFI tests (Linux)',
        'Build headless fushi_server (Linux) and smoke --help',
        'Build + run teardown test (MSVC x64)',
        'Subtitle native parity (arm64 digests)',
        'Runtime stages of both Dockerfiles match',
        'Compose files parse',
        'Patched packages diagnostic (links current, pub cache untouched)',
        'Flutter GPU tests',
      ]) {
        expect(isCiCheckStep(run(name)), isTrue, reason: name);
      }
      for (final String name in <String>[
        'Build the host test libraries (native/crates.json)',
        'Fetch the host test libraries (native/crates.json)',
        'Cache Rust build (fushi_compute tests)',
        'Configure fushidicts tests (MSVC)',
        'Decide fast gate vs full suite',
        'Fetch RWKV weights (pinned URL, SHA-256 checked)',
        'Check out the PR merge commit and its base parent',
        'Flutter pub get',
        'Show complete failed-test diagnostics',
        'Upload test event log',
      ]) {
        expect(isCiCheckStep(run(name)), isFalse, reason: name);
      }
      // 声明了诊断角色 / 副作用的不算检查。
      expect(
        isCiCheckStep(
          run(
            'Verify symbols',
            env: <String, String>{kCiRoleEnv: 'diagnostic'},
          ),
        ),
        isFalse,
      );
      expect(
        isCiCheckStep(run('Verify and ship', env: fx('publish'))),
        isFalse,
      );
    });

    test('按命令认检查：构建步骤里夹着的校验也是检查，提到校验字样的参数不算', () {
      for (final List<String> script in <List<String>>[
        <String>[
          'cargo build --release -p fushi_p2p',
          'bash native/fushi_p2p/verify_abi.sh target/libfushi_p2p.so nm',
        ],
        <String>['powershell -File tools/build_distribution.ps1 -RunTests'],
        <String>['flutter test test/goldens --no-pub'],
        <String>['dart format --set-exit-if-changed lib'],
        <String>['npm test'],
        <String>['codesign --verify --strict build/Fushi.app'],
        <String>['shellcheck tool/*.sh'],
        <String>['actionlint'],
      ]) {
        expect(
          isCiCheckStep(run('Build it', script: script)),
          isTrue,
          reason: '$script',
        );
      }
      for (final List<String> script in <List<String>>[
        <String>['npm ci --no-audit'],
        <String>['flutter build macos --release --no-codesign -v'],
        <String>['echo "run: flutter test later"'],
      ]) {
        expect(
          isCiCheckStep(run('Build it', script: script)),
          isFalse,
          reason: '$script',
        );
      }
    });

    test('ciStatusOf：只认顶层合取项里的一个状态函数', () {
      expect(ciStatusOf(null), CiStatus.implicit);
      expect(ciStatusOf("matrix.os == 'linux'"), CiStatus.implicit);
      expect(ciStatusOf(r'${{ success() && a }}'), CiStatus.success);
      expect(ciStatusOf(r'${{ !cancelled() && a }}'), CiStatus.runs);
      expect(ciStatusOf('always() && a'), CiStatus.runs);
      expect(
        ciStatusOf("failure() && steps.x.outcome == 'failure'"),
        CiStatus.failure,
      );
      expect(ciStatusOf(r'${{ success() || always() }}'), isNull);
      expect(ciStatusOf(r'${{ a && (success() || b) }}'), isNull);
      expect(ciStatusOf(r'${{ !(failure()) }}'), isNull);
      expect(ciStatusOf(r'${{ success() && always() }}'), isNull);
      // 引号里的字样不算。
      expect(ciStatusOf("a == 'success()'"), CiStatus.implicit);
    });

    test('规则 1：第一步之后隐式 success() 一律红（不管是不是检查）', () {
      expect(
        judge(<CiStep>[run('Set it up'), run('Do b', condition: s)]),
        isEmpty,
      );
      expect(
        judge(<CiStep>[run('Set it up'), run('Tidy scripts')]),
        contains(contains('「Tidy scripts」挂在隐式 success()')),
      );
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run('Do b', condition: "github.event_name == 'push'"),
        ]),
        contains(contains('「Do b」挂在隐式 success()')),
      );
    });

    test('规则 2：多检查 job 里每个检查 !cancelled() 并点名依赖', () {
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Run a tests', condition: ok),
          run('Run b tests', condition: ok),
        ]),
        isEmpty,
      );
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Run a tests', condition: ok),
          run(
            'Run b tests',
            condition: r"${{ success() && steps.setup.outcome == 'success' }}",
          ),
        ]),
        contains(contains('「Run b tests」没有显式依赖条件')),
      );
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Run a tests', condition: ok),
          run('Run b tests', condition: r'${{ !cancelled() }}', env: none),
        ]),
        contains(contains('「Run b tests」的 if 没点名')),
      );
    });

    test('规则 3：被检查点名的步骤挂显式 success() 也算吞；部署后冒烟结构化放行', () {
      List<CiStep> withMiddle(String middle, {Map<String, String>? env}) =>
          <CiStep>[
            run('Set it up', id: 'setup'),
            run('Run a tests', condition: ok),
            run('Build b', id: 'b', condition: middle, env: env ?? none),
            run(
              'Run b tests',
              condition: r"${{ !cancelled() && steps.b.outcome == 'success' }}",
            ),
          ];
      expect(
        judge(withMiddle(s)),
        contains(allOf(contains('「Run a tests」红了'), contains('「Run b tests」'))),
      );
      expect(judge(withMiddle(ok)), isEmpty);
      // 部署：冒烟需要部署，部署需要前面全部。
      expect(
        ciIndependenceViolations(
          CiJob(
            'deploy',
            permissions: const <String, String>{'contents': 'read'},
            <CiStep>[
              run('Set it up', id: 'setup'),
              run('Run a tests', condition: ok),
              run('Deploy', id: 'deploy', condition: s, env: fx('deploy')),
              run(
                'Smoke test',
                condition:
                    r"${{ !cancelled() && steps.deploy.outcome == 'success' }}",
                env: none,
              ),
            ],
          ),
        ),
        isEmpty,
      );
      // 声明成 store 的中间步骤不放行。
      expect(
        judge(withMiddle(s, env: fx('store'))),
        contains(contains('一起跳过')),
      );
    });

    test('规则 4：谁必须声明 FUSHI_CI_EFFECT', () {
      // token 有写权限的 job：非检查步骤都要声明。
      final List<CiStep> plain = <CiStep>[
        run('Set it up'),
        run('Ship', condition: s),
      ];
      expect(
        ciIndependenceViolations(
          CiJob(
            'w',
            plain,
            permissions: const <String, String>{'contents': 'write'},
          ),
        ),
        contains(contains('「Ship」没在自己的 env 里声明')),
      );
      // 没写 permissions = 仓库默认 write。
      expect(
        ciIndependenceViolations(CiJob('w', plain)),
        contains(contains('仓库默认 write')),
      );
      expect(judge(plain), isEmpty);
      // 读了能写的 secret。
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run('Ship', condition: s, secrets: <String>{'CLOUDFLARE_API_TOKEN'}),
        ]),
        contains(contains('CLOUDFLARE_API_TOKEN')),
      );
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run('Build', condition: s, secrets: <String>{'TMDB_API_KEY'}),
        ]),
        isEmpty,
      );
      // 失败后照跑的非检查步骤（只读 job 也要），只能是 none。
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run('Collect logs', condition: 'always()'),
        ]),
        contains(contains('「Collect logs」没在自己的 env 里声明')),
      );
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run('Collect logs', condition: 'always()', env: none),
        ]),
        isEmpty,
      );
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run('Collect logs', condition: 'always()', env: fx('notify')),
        ]),
        contains(contains('在前面失败后照跑')),
      );
      // 写类 action。
      expect(
        judge(<CiStep>[
          run('Set it up'),
          uses('actions/upload-artifact@abc', condition: s),
        ]),
        contains(contains('会写到 job 之外')),
      );
      expect(
        judge(<CiStep>[
          run('Set it up'),
          uses('softprops/action-gh-release@abc', condition: s, env: none),
        ]),
        contains(contains('本身就是发布')),
      );
      // 不认识的值。
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run('X', condition: s, env: fx('ship')),
        ]),
        contains(contains('不是 publish')),
      );
      // 声明了副作用就必须顶层 success()。
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run(
            'Ship',
            condition: "github.ref == 'refs/heads/main'",
            env: fx('publish'),
          ),
        ]),
        contains(contains('没把 success() 写成 if 的顶层合取项')),
      );
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run('Roll back', condition: 'failure()', env: fx('deploy')),
        ]),
        isEmpty,
      );
    });

    test('规则 4：composite action 的非检查步骤必须声明；调用方继承里面的副作用', () {
      final Map<String, CiJob> acts = <String, CiJob>{
        'store': parseCiCompositeAction('store', r'''
name: store
inputs:
  mode:
    description: restore / save / verify
    default: restore
runs:
  using: composite
  steps:
    - name: Restore
      if: ${{ inputs.mode == 'restore' }}
      env:
        FUSHI_CI_EFFECT: none
      shell: bash
      run: bash tool/fetch.sh
    - name: Check the archive
      if: ${{ success() && inputs.mode == 'verify' }}
      shell: bash
      run: bash tool/verify_archive.sh
    - name: Push
      if: ${{ success() && inputs.mode == 'push' }}
      env:
        FUSHI_CI_EFFECT: store
      shell: bash
      run: gh release upload store x.tar.gz
'''),
      };
      expect(ciIndependenceViolations(acts['store']!, actions: acts), isEmpty);
      expect(acts['store']!.inputDefaults['mode'], 'restore');
      CiStep call(String? mode, {Map<String, String>? env, String? c}) => uses(
        './.github/actions/store',
        condition: c ?? s,
        inputs: <String, String>{if (mode != null) 'mode': mode},
        env: env ?? const <String, String>{},
      );
      expect(isCiCheckStep(call('verify'), actions: acts), isTrue);
      expect(ciEffectOf(call('verify'), actions: acts), isNull);
      expect(ciEffectOf(call('push'), actions: acts), CiEffect.store);
      List<String> calling(CiStep step) => ciIndependenceViolations(
        CiJob(
          'j',
          <CiStep>[run('Set it up', id: 'setup'), step],
          permissions: const <String, String>{'contents': 'read'},
        ),
        actions: acts,
      );
      expect(calling(call('push')), contains(contains('里有声明 store')));
      expect(
        calling(call('push', env: none)),
        contains(contains('声明 FUSHI_CI_EFFECT: none')),
      );
      expect(calling(call('push', env: fx('store'))), isEmpty);
      expect(
        calling(call('push', env: fx('store'), c: ok)),
        contains(contains('在前面失败后照跑')),
      );
      // composite 里没声明的非检查步骤。
      final CiJob bare = parseCiCompositeAction('bare', r'''
name: bare
runs:
  using: composite
  steps:
    - name: Sync
      shell: bash
      run: bash tool/sync.sh
''');
      expect(
        ciIndependenceViolations(bare),
        contains(contains('composite action 的步骤以调用方的权限运行')),
      );
    });

    test('规则 5：有副作用的 job 里 continue-on-error 的检查；诊断声明', () {
      List<CiStep> job(CiStep middle) => <CiStep>[
        run('Set it up', id: 'setup'),
        middle,
        run('Run b tests', condition: ok),
        run('Ship', condition: s, env: fx('store')),
      ];
      expect(
        judge(job(run('Run a tests', id: 'a', condition: ok, coe: true))),
        contains(contains('是 continue-on-error')),
      );
      expect(
        judge(
          job(
            run(
              'Verify symbols',
              condition: ok,
              coe: true,
              env: <String, String>{
                kCiEffectEnv: 'none',
                kCiRoleEnv: 'diagnostic',
              },
            ),
          ),
        ),
        isEmpty,
      );
      expect(
        judge(
          job(
            run(
              'Verify symbols',
              condition: ok,
              env: <String, String>{
                kCiEffectEnv: 'none',
                kCiRoleEnv: 'diagnostic',
              },
            ),
          ),
        ),
        contains(contains('没写 continue-on-error: true')),
      );
      // 每个副作用都点名它：它红了照样挡住。
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Run a tests', id: 'a', condition: ok, coe: true),
          run('Run b tests', condition: ok),
          run(
            'Ship',
            condition: r"${{ success() && steps.a.outcome == 'success' }}",
            env: fx('store'),
          ),
        ]),
        isEmpty,
      );
    });

    test('规则 6：检查不许排在同 job 的副作用之后（部署后验证除外）', () {
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Save', condition: s, env: fx('store')),
          run('Run a tests', condition: ok),
        ]),
        contains(contains('排在有副作用（store）的「Save」之后')),
      );
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Deploy', id: 'deploy', condition: s, env: fx('deploy')),
          run(
            'Smoke test',
            condition:
                r"${{ !cancelled() && steps.deploy.outcome == 'success' }}",
          ),
        ]),
        isEmpty,
      );
    });

    test('规则 7：有副作用的 job 在上游失败后照跑，就逐个写 needs.<job>.result', () {
      List<String> jobWith(String condition) => ciIndependenceViolations(
        CiJob(
          'publish',
          <CiStep>[
            run('Set it up', env: none),
            run('Ship', condition: s, env: fx('publish')),
          ],
          condition: condition,
          needs: const <String>['build', 'tests'],
          permissions: const <String, String>{'contents': 'write'},
        ),
      );
      expect(
        jobWith(r"${{ always() && needs.build.result == 'success' }}"),
        contains(contains('needs.tests.result')),
      );
      expect(
        jobWith(
          r"${{ !cancelled() && needs.build.result == 'success' && needs.tests.result != 'failure' }}",
        ),
        isEmpty,
      );
      expect(jobWith("github.event_name == 'push'"), isEmpty);
      expect(
        jobWith(r'${{ success() || always() }}'),
        contains(contains('job 的 if')),
      );
      // job / workflow 级 env 不许声明。
      expect(
        ciIndependenceViolations(
          const CiJob(
            'x',
            <CiStep>[],
            scopeEnv: <String, String>{kCiEffectEnv: 'none'},
          ),
        ),
        contains(contains('job / workflow 级 env')),
      );
    });

    test('规则 8：if 读了本 job 前面没有的 steps.<id>（笔误 / 排在后面）就红', () {
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run(
            'Run a tests',
            condition:
                r"${{ !cancelled() && steps.stup.outcome == 'success' }}",
            env: none,
          ),
        ]),
        contains(contains('steps.stup')),
      );
    });

    test('交给发布 job 的 artifact 不能声明 none', () {
      final CiWorkflow w = parseCiWorkflow('x.yml', r'''
name: x
on:
  push:
permissions:
  contents: read
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@abc
      - name: Upload app
        if: ${{ success() }}
        env:
          FUSHI_CI_EFFECT: none
        uses: actions/upload-artifact@abc
        with:
          name: desktop-artifacts-macos
      - name: Upload logs
        if: ${{ always() }}
        env:
          FUSHI_CI_EFFECT: none
        uses: actions/upload-artifact@abc
        with:
          name: build-logs
  publish:
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
      - uses: actions/download-artifact@abc
        with:
          pattern: desktop-artifacts-*
      - name: Publish
        if: ${{ success() }}
        env:
          FUSHI_CI_EFFECT: publish
        run: gh release upload v1 *.dmg
''');
      final List<String> v = ciIndependenceViolationsOf(<String, CiWorkflow>{
        'x.yml': w,
      }, const <String, CiJob>{});
      expect(v, contains(contains('「Upload app」声明 FUSHI_CI_EFFECT: none')));
      expect(v.where((String x) => x.contains('Upload logs')), isEmpty);
    });
  });

  group('读 workflow 的那一层', () {
    test(
      'ciConditionSelection 去掉 !cancelled() / always() / success() / steps.<id>.outcome == success',
      () {
        expect(
          ciConditionSelection(
            r"${{ !cancelled() && steps.i18n.outcome == 'success' }}",
          ),
          isNull,
        );
        expect(
          ciConditionSelection(
            r"${{ !cancelled() && needs.plan.outputs.packages == 'true' && steps.hostlibs.outcome == 'success' }}",
          ),
          "needs.plan.outputs.packages == 'true'",
        );
        expect(
          ciConditionSelection(
            r"${{ success() && github.event_name == 'release' }}",
          ),
          "github.event_name == 'release'",
        );
        expect(ciConditionConjuncts("a == 'x && y' && b"), <String>[
          "a == 'x && y'",
          'b',
        ]);
        expect(ciConditionSelection('failure()'), 'failure()');
        expect(ciConditionSelection(null), isNull);
      },
    );

    test('只带先后依赖的步骤本机照样能重现它的命令；带选择条件的不能', () {
      expect(
        ciStepNotReproducible(
          const CiStep('a', <String>[
            'x',
          ], condition: r"${{ success() && steps.i18n.outcome == 'success' }}"),
        ),
        isNull,
      );
      expect(
        ciStepNotReproducible(
          const CiStep(
            'a',
            <String>['x'],
            condition:
                r"${{ !cancelled() && matrix.os == 'linux' && steps.i18n.outcome == 'success' }}",
          ),
        ),
        contains("matrix.os == 'linux'"),
      );
    });

    test(
      '读出 uses 步骤、id、with、continue-on-error、自己的 env、secret、job 的 if / needs / permissions',
      () {
        final CiWorkflow w = parseCiWorkflow('x.yml', '''
name: x
on:
  pull_request:
permissions:
  contents: read
env:
  TOKEN: \${{ secrets.WORKFLOW_SECRET }}
jobs:
  j:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@abc # v6
        id: checkout
      - name: Save
        uses: ./.github/actions/save
        continue-on-error: true
        env:
          FUSHI_CI_EFFECT: store
        with:
          mode: save # 入库
          key: \${{ secrets.STEP_SECRET }}
      - name: Run tests
        if: \${{ !cancelled() && steps.checkout.outcome == 'success' }}
        run: npm test
  k:
    needs: [j]
    if: \${{ always() && needs.j.result == 'success' }}
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
      - run: echo
  l:
    needs: j
    runs-on: ubuntu-latest
    permissions: write-all
    steps:
      - run: echo
''');
        final CiJob j = w.jobs.first;
        expect(j.sequence.map((CiStep s) => s.name), <String>[
          'uses: actions/checkout@abc',
          'Save',
          'Run tests',
        ]);
        expect(j.sequence.first.id, 'checkout');
        expect(j.sequence[1].continueOnError, isTrue);
        expect(j.sequence[1].isRun, isFalse);
        expect(j.sequence[1].inputs['mode'], 'save');
        expect(j.sequence[1].ownEnv, <String, String>{kCiEffectEnv: 'store'});
        expect(j.sequence[1].secrets, <String>{
          'STEP_SECRET',
          'WORKFLOW_SECRET',
        });
        expect(j.sequence[2].ownEnv, isEmpty);
        expect(j.permissions, <String, String>{'contents': 'read'});
        expect(j.tokenWrites, isFalse);
        expect(j.scopeEnv.keys, contains('TOKEN'));
        final CiJob k = w.jobs[1];
        expect(k.needs, <String>['j']);
        expect(k.condition, contains('needs.j.result'));
        expect(k.tokenWrites, isTrue);
        final CiJob l = w.jobs[2];
        expect(l.needs, <String>['j']);
        expect(l.permissions, <String, String>{'*': 'write-all'});
        expect(l.tokenWrites, isTrue);
        expect(j.steps.map((CiStep s) => s.name), <String>['Run tests']);
      },
    );
  });
}
