// 守卫：一个检查步骤红了，不许把同一 job 里另一个检查的结论一起吞掉；检查红了，
// 不许有任何发布 / 上传 / 部署 / 入库 / 通知的步骤照跑。
//
// 背景（2026-12）：PR #4776 的 ci-config-gate guards job 里「Build the host test
// libraries」因 develop 当时已知的导出缺口红了，排在后面的「Run workflow /
// release-script guard tests」被隐式 success() 整步跳过，它往 main.yml 新加、没登记
// 进 pre-push 账本的步骤一次都没被查到，带着红 CI 合进了 develop。同一个机制在
// main.yml build、build-multiplatform 三个平台 job、发布流水线等处都有。
//
// 默认拒绝（第二轮复审后重写，第三轮复审后收紧声明）：按名字 / 命令认「是不是检查」的表
// 永远认不全（shellcheck、actionlint、新脚本），所以那张表不再决定一步受不受管，只决定它该
// 怎么表态。规则全文在 tool/test_flow/ci_step_independence.dart 文件头，这里是摘要：
// 1. 第一步之后的每一步都显式写状态函数（顶层 && 合取项），不许隐式 success()；
// 2. 跑两个及以上检查的 job，每个检查 `!cancelled() && steps.<依赖>.outcome == 'success'`；
// 3. 检查点名的步骤，若前面还有它没声明依赖的检查，不许挂 success()（publish / deploy / sign
//    结构化放行：验证它们的检查需要它们）；
// 4. 副作用由步骤自己在 env 里声明 FUSHI_CI_EFFECT（publish / deploy / sign / store / cache /
//    notify / report / read / none），声明要对得上它能做的事：持写凭据的非检查步骤不许 none
//    （凭据不只看显式引用：token 可写的 job 里，没写 persist-credentials: false 的 checkout
//    之后的 run 步骤与执行调用方脚本的 action、免 token 名单之外的非本仓 action、
//    toJSON(secrets) / secrets[...]、前面步骤写进 $GITHUB_ENV / $GITHUB_OUTPUT / git config
//    的凭据都算）；
//    跑检查命令的步骤不许声明副作用；cache 只给按输入寻址的缓存入库，点名产出与校验它的检查、
//    `!cancelled()`，产出步骤要看得出写了 path（或 FUSHI_CI_CACHE_PRODUCER 显式写明）；report 只挂 always() / !cancelled() / failure()、没有检查点名它；read 只给
//    持写凭据只用来读的步骤。sign / report / read / diagnostic 在本文件的棘轮快照里逐条登记；
// 5. 有副作用的 job 里检查不许 continue-on-error（除字面量 false 外都算）；
// 6. 检查不许排在同 job 有副作用的步骤之后（验证 publish / deploy / sign 的除外）；
// 7. 有副作用、job 级 always() / !cancelled() 的 job，对每个 needs 证明「上游红了它不跑」：
//    if 的某个顶层合取项每个 || 分支都含 == 'success'、旁边是上游自身 if 某个顶层合取项取反的
//    == 'skipped'（有意跳过），或点名上游
//    上传步骤的 outputs；或逐 artifact 门控下载。needs.<job>.result != 一律红；
// 8. if 里读的 steps.<id> 必须是本 job 前面真有的步骤；
// 9. 发布 / 部署的 job 传递 needs 本 workflow 全部跑检查的 job，或只消费 store artifact；有副作用
//    的 job 不依赖 job 级 continue-on-error 的检查 job（它红了 result 照样是 success）；
// 10. token 能写的 job 至少有一个拿着 token 的 publish / deploy / store / notify / report 步骤，
//    否则权限降到只读。免 token 的 action 名单（kCiTokenFreeActions）也在本文件的棘轮快照里。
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
import '../helpers/workflow_yaml.dart' show YamlMap, actionYaml;

/// 棘轮快照：凭自己一句声明就走出检查规则的步骤（诊断、report、sign、read）逐条登记。
/// 新增一条 = 在这里加一行，评审看得见；删掉的也要从这里删（快照与实际必须完全一致）。
const Set<String> kDeclaredRoleSnapshot = <String>{
  r'actions/native-artifact-store: Restore native artifact (${{ inputs.name }}) [read]',
  // 部署前置门（BUG-6430）：只读线上部署 / 迁移记录与 GitHub compare，不过就拦在迁移与部署之前。
  'leaderboard-worker-deploy.yml/deploy: Refuse to regress production [read]',
  'leaderboard-worker-deploy.yml/deploy: Show deploy target [read]',
  // 全量单测的工作单元（2026-12-09）：分片 job 要写 unit-tests/<i>-of-4，token 因此能写；取钉住的
  // 耗时表、查本单元是否已绿只读（gh api GET）。
  // 汇总中只 GET 本提交的 status，所有分片同一摘要全绿才允许后续写 gate。
  'main.yml/ci-required: Every unit of the full suite is green on this commit [read]',
  'main.yml/unit-tests: Fetch the suite timing table [read]',
  'main.yml/unit-tests: Is this unit already green on the commit [read]',
  'mirror-releases.yml/mirror: Read current R2 ledger [read]',
  'release-desktop.yml/macos: Notarize and staple macOS app [sign]',
  'release-desktop.yml/macos: Sign and notarize macOS dmg [sign]',
  'release-desktop.yml/publish: Debug pulse (publish result) [report]',
  'release-desktop.yml/windows: Debug pulse (run start) [report]',
  'release-desktop.yml/windows: Verify Windows Dart symbols [diagnostic]',
  'release-server.yml/plan: Plan [read]',
  "release-server.yml/plan: Resolve this workflow's commit [read]",
  'release.yml/build: Debug pulse (build failed) [report]',
  'release.yml/build: Debug pulse (run start) [report]',
  'release.yml/build: Verify Android Dart symbols match APKs [diagnostic]',
  'release.yml/publish-android: Debug pulse (publish result) [report]',
};

/// [kCiTokenFreeActions] 的键与「会不会执行调用方给的脚本」标记（棘轮）：往免 token 名单里
/// 加 action、或改它的标记，都要同时改这里，写明理由，过审查。true = 它在工作区里跑
/// 调用方 with 给的脚本，checkout 留下的 token 对它和 run 步骤一样可见。
const Map<String, bool> kTokenFreeActionSnapshot = <String, bool>{
  'actions/checkout@': false,
  'actions/cache@': false,
  'actions/cache/restore@': false,
  'actions/upload-artifact@': false,
  'actions/download-artifact@': false,
  'actions/upload-pages-artifact@': false,
  'actions/setup-java@': false,
  'actions/setup-node@': false,
  'actions/setup-python@': false,
  'dart-lang/setup-dart@': false,
  'subosito/flutter-action@': false,
  'dtolnay/rust-toolchain@': false,
  'Swatinem/rust-cache@': false,
  'taiki-e/install-action@': false,
  'msys2/setup-msys2@': false,
  'reactivecircus/android-emulator-runner@': true,
  'docker/login-action@': false,
};

void main() {
  final String repo = Directory.current.parent.path;
  final Map<String, String> sources = readCiWorkflowSources(repo);
  final Map<String, CiWorkflow> workflows = resolveCiWorkflows(sources);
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
    final Map<String, CiWorkflow> wfs = file == null
        ? workflows
        : resolveCiWorkflows(<String, String>{...sources, file: text!});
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
      // 2026-12-02 第四轮实测：publish 24、cache 42、store 17、deploy 8、notify 6。
      expect(effects[CiEffect.publish], greaterThanOrEqualTo(20));
      expect(effects[CiEffect.cache], greaterThanOrEqualTo(35));
      expect(effects[CiEffect.store], greaterThanOrEqualTo(12));
      expect(effects[CiEffect.deploy], greaterThanOrEqualTo(5));
      expect(effects[CiEffect.notify], greaterThanOrEqualTo(4));
      // 规则 1 在每个 job 和每个 composite 内分别从第二步开始检查。
      // 复用构建按入口计算，composite 内的步骤按定义只计一次，不随调用次数放大。
      for (final CiJob action in actions.values) {
        for (final CiStep s in action.sequence.skip(1)) {
          steps++;
          if (ciStatusOf(s.condition) != CiStatus.implicit) explicit++;
        }
      }
      expect(steps, greaterThanOrEqualTo(800));
      expect(explicit, steps);
      expect(
        actions.keys,
        containsAll(<String>[
          'host-test-libs',
          'native-artifact-store',
          'fetch-vendored-binaries',
          'setup-fushi-native',
          'android-native-libs',
          'build-mihon-windows',
          'build-mihon-macos',
        ]),
      );
    });

    test('fetch-vendored-binaries 只取件不入库；持久保存是调用方点名取件步骤的 cache', () {
      final CiJob fetch = actions['fetch-vendored-binaries']!;
      for (final CiStep s in fetch.sequence) {
        expect(
          ciEffectOf(s, actions: actions),
          isNull,
          reason: '「${s.name}」：composite 里的 success() 只看 composite 自己的前序步骤',
        );
      }
      // A durable fetch inside a composite must pass all three outputs
      // through the action boundary to the caller that owns the cache save.
      Iterable<Map<String, String>> durableOutputs(CiStep step) sync* {
        final String? uses = step.uses;
        if (uses == null || !uses.startsWith('./.github/actions/')) return;
        if (uses == './.github/actions/fetch-vendored-binaries') {
          if (step.inputs['durable'] == 'true') {
            yield const <String, String>{
              'name': 'store-name',
              'path': 'store-path',
              'hit': 'store-hit',
            };
          }
          return;
        }
        final CiJob action = actions[uses.split('/').last]!;
        for (final CiStep inner in action.sequence) {
          for (final Map<String, String> outputs in durableOutputs(inner)) {
            final YamlMap exposed = actionYaml(uses)['outputs'] as YamlMap;
            yield outputs.map((String key, String output) {
              final String ref = '\${{ steps.${inner.id}.outputs.$output }}';
              final String name = exposed.keys.cast<String>().singleWhere(
                (String k) => exposed[k]['value'] == ref,
                orElse: () => fail('$uses 必须透传 $ref'),
              );
              return MapEntry<String, String>(key, name);
            });
          }
        }
      }

      int durable = 0;
      for (final CiWorkflow w in workflows.values) {
        for (final CiJob j in w.jobs) {
          for (final CiStep s in j.sequence) {
            for (final Map<String, String> output in durableOutputs(s)) {
              durable++;
              final Iterable<CiStep> saves = j.sequence.where(
                (CiStep x) =>
                    x.inputs['name'] ==
                    '\${{ steps.${s.id}.outputs.${output["name"]} }}',
              );
              expect(
                saves,
                hasLength(1),
                reason: '${w.file}/${j.id} ${s.name}',
              );
              expect(
                saves.single.inputs['path'],
                '\${{ steps.${s.id}.outputs.${output["path"]} }}',
              );
              expect(ciDeclaredEffectOf(saves.single), CiEffect.cache);
              expect(
                ciConditionConjuncts(saves.single.condition!),
                containsAll(<String>[
                  '!cancelled()',
                  "steps.${s.id}.outcome == 'success'",
                  "steps.${s.id}.outputs.${output['hit']} == 'false'",
                ]),
              );
            }
          }
        }
      }
      expect(durable, greaterThanOrEqualTo(10));
    });

    test('规则 9：发布 / 部署的 job 都有结构上的依据（没有塌）', () {
      final Map<String, CiShippingBasis> basis = <String, CiShippingBasis>{
        for (final CiWorkflow w in workflows.values)
          for (final MapEntry<String, CiShippingBasis> e in ciShippingJobs(
            w,
            actions,
          ).entries)
            '${w.file}/${e.key}': e.value,
      };
      expect(basis.length, greaterThanOrEqualTo(10), reason: '$basis');
      expect(
        basis.values,
        everyElement(isNot(CiShippingBasis.unproven)),
        reason: '$basis',
      );
      // 两种依据都有成批 / 真实实例，判定没有塌成「全放行」。
      expect(
        basis.values.where(
          (CiShippingBasis b) => b == CiShippingBasis.needsAllChecks,
        ),
        hasLength(greaterThanOrEqualTo(8)),
      );
      expect(
        basis.values.where(
          (CiShippingBasis b) => b == CiShippingBasis.artifactsOnly,
        ),
        isNotEmpty,
      );
    });

    test('棘轮：诊断 / report / sign / read 与快照逐条一致', () {
      expect(
        ciDeclaredRoleInventory(workflows, actions),
        kDeclaredRoleSnapshot,
      );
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
          file: '_build-windows.yml',
          text: mutate(
            '_build-windows.yml',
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
          file: '_build-windows.yml',
          text: mutate(
            '_build-windows.yml',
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
            '      - name: Build the host test libraries (native/crates.json)\n'
                "        if: \${{ !cancelled() && steps.vendored.outcome == 'success' }}\n",
            '      - name: Build the host test libraries (native/crates.json)\n'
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
          file: '_build-android.yml',
          text: mutate(
            '_build-android.yml',
            '        id: i18n\n'
                "        if: \${{ !cancelled() && steps.pubget.outcome == 'success' }}\n",
            '        id: i18n\n'
                "        if: \${{ success() && steps.pubget.outcome == 'success' }}\n",
          ),
        ),
        contains('一起跳过'),
      );
      red(
        'M7',
        violationsWith(
          file: '_build-windows.yml',
          text: mutate(
            '_build-windows.yml',
            "        id: native_build\n        if: \${{ !cancelled() && steps.p2p_store.outcome == 'success' }}\n",
            "        id: native_build\n        if: \${{ success() && steps.p2p_store.outcome == 'success' }}\n",
          ),
        ),
        contains('一起跳过'),
      );
    });

    test('M8：交给发布 job 的上传排到检查前面', () {
      final String text = real('_build-android.yml');
      final int at = text.indexOf(
        '      - name: Upload APK artifacts to workflow run\n',
      );
      expect(at, greaterThan(0));
      // 这一步到下一步（或下一个 job）为止。
      final List<String> rest = text.substring(at).split('\n');
      int n = 1;
      while (n < rest.length &&
          (rest[n].startsWith('        ') || rest[n].trim().isEmpty)) {
        n++;
      }
      final String upload = '${rest.take(n).join('\n')}\n';
      const String anchor = '      - name: Verify release APK signing schemes';
      expect(text, contains(anchor));
      red(
        'M8',
        violationsWith(
          file: '_build-android.yml',
          text: text
              .replaceFirst(upload, '')
              .replaceFirst(anchor, '$upload$anchor'),
        ),
        contains('排在有副作用（store）的「Upload APK artifacts'),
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

  group('变异 N1–N18 与 nit（第三至五轮复审）：每个都必须报违规', () {
    void red(String label, List<String> v, Matcher m) {
      expect(v, isNotEmpty, reason: label);
      expect(v, contains(m), reason: '$label\n${v.join('\n')}');
    }

    const String gate =
        "(needs.tests.result == 'success' || (github.event_name == 'workflow_dispatch' && github.event.inputs.skip_tests == 'true' && needs.tests.result == 'skipped'))";

    test('N1 / N1b / N2：publish-android 对 tests 的门控放宽 / 恒真 / 删掉', () {
      red(
        'N1',
        violationsWith(
          file: 'release.yml',
          text: mutate(
            'release.yml',
            gate,
            "needs.tests.result != 'cancelled'",
          ),
        ),
        contains('needs.tests.result !='),
      );
      red(
        'N1b',
        violationsWith(
          file: 'release.yml',
          text: mutate(
            'release.yml',
            gate,
            "(needs.tests.result == 'success' || needs.tests.result != 'success')",
          ),
        ),
        contains('证明不了 tests 红了它不跑'),
      );
      red(
        'N2',
        violationsWith(
          file: 'release.yml',
          text: mutate(
            'release.yml',
            '$gate && ',
            '',
          ).replaceFirst('needs: [build, tests]', 'needs: [build]'),
        ),
        contains('publish-android: 发布 / 部署，却不（传递）needs'),
      );
    });

    test('N3 / N3b：真发布步骤声明 none', () {
      red(
        'N3',
        violationsWith(
          file: 'release-desktop.yml',
          text: mutate(
            'release-desktop.yml',
            "if: \${{ success() && steps.channel.outputs.publish_manifest == 'true' }}\n        shell: bash\n        env:\n          FUSHI_CI_EFFECT: publish\n          GITHUB_TOKEN",
            "if: \${{ always() && steps.channel.outputs.publish_manifest == 'true' }}\n        shell: bash\n        env:\n          FUSHI_CI_EFFECT: none\n          GITHUB_TOKEN",
          ),
        ),
        contains('持有能写的凭据'),
      );
      red(
        'N3b',
        violationsWith(
          file: 'release-desktop.yml',
          text: mutate(
            'release-desktop.yml',
            'shell: bash\n        env:\n          FUSHI_CI_EFFECT: publish\n          GITHUB_TOKEN: \${{ secrets.GITHUB_TOKEN }}\n          REPO',
            'shell: bash\n        env:\n          FUSHI_CI_EFFECT: none\n          GITHUB_TOKEN: \${{ secrets.GITHUB_TOKEN }}\n          REPO',
          ),
        ),
        contains('持有能写的凭据'),
      );
    });

    test('N4：continue-on-error 写成表达式', () {
      red(
        'N4',
        violationsWith(
          file: '_build-windows.yml',
          text: mutate(
            '_build-windows.yml',
            '      - name: Verify installed payload is signed\n',
            '      - name: Verify installed payload is signed\n'
                '        continue-on-error: \${{ true }}\n',
          ),
        ),
        contains('检查「Verify installed payload is signed」是 continue-on-error'),
      );
    });

    test('N5：把检查改声明成诊断（棘轮红）', () {
      final String text = mutate(
        '_build-windows.yml',
        "      - name: Verify installed payload is signed\n        if: \${{ !cancelled() && steps.installer.outcome == 'success' && steps.signcheck.outputs.have == 'true' && inputs.mode == 'release' }}\n        shell: pwsh\n        env:\n          FUSHI_CI_EFFECT: none\n",
        "      - name: Verify installed payload is signed\n        if: \${{ !cancelled() && steps.installer.outcome == 'success' && steps.signcheck.outputs.have == 'true' && inputs.mode == 'release' }}\n        continue-on-error: true\n        shell: pwsh\n        env:\n          FUSHI_CI_ROLE: diagnostic\n          FUSHI_CI_EFFECT: none\n",
      );
      final Map<String, CiWorkflow> wfs = resolveCiWorkflows(<String, String>{
        ...sources,
        '_build-windows.yml': text,
      });
      expect(
        ciDeclaredRoleInventory(wfs, actions).difference(kDeclaredRoleSnapshot),
        <String>{
          'release-desktop.yml/windows: Verify installed payload is signed [diagnostic]',
        },
      );
    });

    test('N6：最后一个检查改声明副作用', () {
      red(
        'N6',
        violationsWith(
          file: 'ci-config-gate.yml',
          text: mutate(
            'ci-config-gate.yml',
            "      - name: Run workflow / release-script guard tests\n        if: \${{ !cancelled() && steps.i18n.outcome == 'success' }}\n",
            '      - name: Run workflow / release-script guard tests\n        if: \${{ success() }}\n        env:\n          FUSHI_CI_EFFECT: notify\n',
          ),
        ),
        contains('跑的是检查命令却声明'),
      );
    });

    test('N7：发布依赖的检查 job 加 job 级 continue-on-error', () {
      red(
        'N7',
        violationsWith(
          file: 'release.yml',
          text: mutate(
            'release.yml',
            '\n  tests:\n',
            '\n  tests:\n    continue-on-error: true\n',
          ),
        ),
        contains('job 级 continue-on-error 的检查 job tests'),
      );
    });

    test('N8：按输入寻址的缓存入库挂回整 job 的 success()', () {
      red(
        'N8',
        violationsWith(
          file: '_build-android.yml',
          text: mutate(
            '_build-android.yml',
            "if: \${{ !cancelled() && steps.torrent_build.outcome == 'success' && steps.torrent_verify.outcome == 'success' &&",
            "if: \${{ success() && steps.torrent_build.outcome == 'success' && steps.torrent_verify.outcome == 'success' &&",
          ),
        ),
        contains('不挂整个 job 的 success()'),
      );
    });

    test('N9：桌面发布的下载不再逐平台门控', () {
      red(
        'N9',
        violationsWith(
          file: 'release-desktop.yml',
          text: mutate(
            'release-desktop.yml',
            "if: \${{ success() && needs.windows.result == 'success' }}",
            'if: \${{ success() }}',
          ),
        ),
        contains('证明不了 windows 红了它不跑'),
      );
    });

    test('N10：composite 里拿 github.token 发布却声明 none', () {
      final String text = realAction('gen-i18n').replaceFirst(
        '  steps:\n',
        '  steps:\n    - name: Sync translations\n      env:\n        FUSHI_CI_EFFECT: none\n        GH_TOKEN: \${{ github.token }}\n      shell: bash\n      run: gh release upload translations x.json --clobber\n',
      );
      red(
        'N10',
        violationsWith(action: 'gen-i18n', actionText: text),
        contains('「Sync translations」持有能写的凭据'),
      );
    });

    // 第四轮复审（N11 / N12 / N14）与 nit 的反例。
    const String pulse = '      - name: Debug pulse (build failed)\n';
    const String persist = '          persist-credentials: false\n';

    test('N11：checkout 持久化的 token + git push 声明 none', () {
      const String push =
          '      - name: Push rolling tag\n'
          r'        if: ${{ always() }}'
          '\n        env:\n          FUSHI_CI_EFFECT: none\n'
          '        run: git push -f origin HEAD:refs/tags/debug\n';
      // 复审原样：build 的 checkout 已不留 token，这一步推不上去（没有凭据），不是漏洞。
      expect(
        violationsWith(
          file: '_build-android.yml',
          text: mutate('_build-android.yml', pulse, '$push$pulse'),
        ),
        isEmpty,
      );
      // checkout 一旦又留下 token（去掉 persist-credentials: false），它就持有凭据。
      final String persisted = mutate(
        '_build-android.yml',
        pulse,
        '$push$pulse',
      ).replaceFirst(persist, '');
      red(
        'N11',
        violationsWith(file: '_build-android.yml', text: persisted),
        allOf(
          contains('「Push rolling tag」持有能写的凭据'),
          contains('persist-credentials: false'),
        ),
      );
    });

    test('N12：actions/github-script 默认拿 job token，声明 none', () {
      red(
        'N12',
        violationsWith(
          file: '_build-android.yml',
          text: mutate(
            '_build-android.yml',
            pulse,
            '      - name: Make release\n'
                r'        if: ${{ always() }}'
                '\n        env:\n          FUSHI_CI_EFFECT: none\n'
                '        uses: actions/github-script@v7\n'
                '        with:\n'
                "          script: github.rest.repos.createRelease({owner:'o',repo:'r',tag_name:'x'})\n"
                '$pulse',
          ),
        ),
        allOf(
          contains('「Make release」持有能写的凭据'),
          contains('actions/github-script@v7 默认拿 job token'),
        ),
      );
    });

    test('N14：放行 skipped 的门控项不是上游自身 if 的取反', () {
      red(
        'N14',
        violationsWith(
          file: 'release.yml',
          text: mutate(
            'release.yml',
            "(github.event_name == 'workflow_dispatch' && github.event.inputs.skip_tests == 'true' && needs.tests.result == 'skipped')",
            "(github.event.inputs.channel != 'formal' && needs.tests.result == 'skipped')",
          ),
        ),
        contains('证明不了 tests 红了它不跑'),
      );
      // 只取上游取反的一半也不行：tests 的 if 是 !(dispatch && skip_tests)。
      red(
        'N14b',
        violationsWith(
          file: 'release.yml',
          text: mutate(
            'release.yml',
            "(github.event_name == 'workflow_dispatch' && github.event.inputs.skip_tests == 'true' && needs.tests.result == 'skipped')",
            "(github.event.inputs.skip_tests == 'true' && needs.tests.result == 'skipped')",
          ),
        ),
        contains('证明不了 tests 红了它不跑'),
      );
    });

    test('最小权限：不用 token 写的 job 拿回写权限就红', () {
      red(
        'N15',
        violationsWith(
          file: 'release-desktop.yml',
          text: mutate(
            'release-desktop.yml',
            '      contents: read\n      actions: read\n    uses: ./.github/workflows/_build-macos.yml\n',
            '      contents: write\n      actions: read\n    uses: ./.github/workflows/_build-macos.yml\n',
          ),
        ),
        contains('权限降到只读'),
      );
      red(
        'N15b',
        violationsWith(
          file: 'release.yml',
          text: mutate(
            'release.yml',
            '    # 最小权限（ci_step_independence 规则 10）：本 job 没有用 token 写的步骤。\n'
                '    permissions:\n'
                '      contents: read\n'
                '      # native-artifact-store 按名字查 / 下载本仓历史 run 的产物。\n'
                '      actions: read\n',
            '',
          ),
        ),
        contains('权限降到只读'),
      );
    });

    test('nit：缓存入库的产出步骤要看得出写了 path', () {
      red(
        'nit-cache',
        violationsWith(
          file: '_build-android.yml',
          text: mutate(
            '_build-android.yml',
            '          # torrent_build 经构建脚本写出 path（脚本里不出现这个路径）。\n'
                '          FUSHI_CI_CACHE_PRODUCER: torrent_build\n',
            '',
          ),
        ),
        contains('点名的产出步骤 torrent_build 看不出写了 with.path'),
      );
    });

    test(
      'N16：store 步骤把 token 写进 \$GITHUB_ENV，后面 gh release upload 声明 none',
      () {
        red(
          'N16',
          violationsWith(
            file: '_build-android.yml',
            text: mutate(
              '_build-android.yml',
              pulse,
              '      - name: Export token\n'
                  r'        if: ${{ success() }}'
                  '\n        env:\n          FUSHI_CI_EFFECT: store\n'
                  r'          T: ${{ github.token }}'
                  '\n'
                  r'        run: echo "GH_TOKEN=$T" >> "$GITHUB_ENV"'
                  '\n      - name: Ship\n'
                  r'        if: ${{ always() }}'
                  '\n        env:\n          FUSHI_CI_EFFECT: none\n'
                  '        run: gh release upload debug x.apk --clobber\n'
                  '$pulse',
            ),
          ),
          allOf(contains('「Ship」持有能写的凭据'), contains('「Export token」把它写进了')),
        );
      },
    );

    test('N17：checkout 留 token 时，emulator-runner 的脚本 git push 声明 none', () {
      final String text = mutate(
        '_build-android.yml',
        pulse,
        '      - name: Emu\n'
            r'        if: ${{ always() }}'
            '\n        env:\n          FUSHI_CI_EFFECT: none\n'
            '        uses: reactivecircus/android-emulator-runner@v2\n'
            '        with:\n'
            '          script: git push -f origin HEAD:refs/tags/debug\n'
            '$pulse',
      ).replaceFirst(persist, '');
      red(
        'N17',
        violationsWith(file: '_build-android.yml', text: text),
        allOf(contains('「Emu」持有能写的凭据'), contains('persist-credentials: false')),
      );
    });

    test('N18：上游合取项 (a || b) 的「取反」写成 !a || b', () {
      final CiJob tests = workflows['release.yml']!.jobs.singleWhere(
        (CiJob j) => j.id == 'tests',
      );
      final String tag = ciConditionConjuncts(tests.condition!).singleWhere(
        (String c) => c.startsWith("(github.event_name != 'release'"),
      );
      final String inner = tag.substring(1, tag.length - 1);
      const String branch =
          "(github.event_name == 'workflow_dispatch' && github.event.inputs.skip_tests == 'true' && needs.tests.result == 'skipped')";
      red(
        'N18',
        violationsWith(
          file: 'release.yml',
          text: mutate(
            'release.yml',
            branch,
            "((!$inner) && needs.tests.result == 'skipped')",
          ),
        ),
        contains('证明不了 tests 红了它不跑'),
      );
      // 真取反 !(a || b) 是有意跳过的证明，照常放行。
      expect(
        violationsWith(
          file: 'release.yml',
          text: mutate(
            'release.yml',
            branch,
            "(!($inner) && needs.tests.result == 'skipped')",
          ),
        ),
        isEmpty,
      );
    });

    test('nit：toJSON(secrets) / secrets[...] 也是凭据', () {
      for (final String expr in <String>[
        r'${{ toJSON(secrets) }}',
        r"${{ secrets[format('{0}_TOKEN', 'NPM')] }}",
      ]) {
        red(
          'nit-secrets $expr',
          violationsWith(
            file: '_build-android.yml',
            text: mutate(
              '_build-android.yml',
              pulse,
              '      - name: Dump config\n'
                  r'        if: ${{ success() }}'
                  '\n        env:\n          FUSHI_CI_EFFECT: none\n'
                  '          ALL: $expr\n'
                  '        run: ./tool/x.sh\n'
                  '$pulse',
            ),
          ),
          contains('「Dump config」持有能写的凭据（$kCiAllSecrets）'),
        );
      }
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

    /// 发布步骤拿着 job token（规则 10：token 能写的 job 至少有一步拿它真写）。
    const Map<String, String> shipWithToken = <String, String>{
      kCiEffectEnv: 'publish',
      'GH_TOKEN': r'${{ github.token }}',
    };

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
        'Verify native libraries in the Windows bundle',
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

    test('规则 4：声明对得上它能做的事（凭据、检查命令、cache、report、read）', () {
      // 持写凭据的非检查步骤不许 none：写类 secret，或 token 可写时的 github.token。
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run(
            'Ship',
            condition: s,
            env: none,
            secrets: <String>{'CLOUDFLARE_API_TOKEN'},
          ),
        ]),
        contains(contains('「Ship」持有能写的凭据')),
      );
      CiStep tokenStep(Map<String, String> env) => CiStep(
        'Ship',
        const <String>['gh release upload v1 x'],
        condition: s,
        env: <String, String>{...env, 'GH_TOKEN': r'${{ github.token }}'},
        ownEnv: <String, String>{...env, 'GH_TOKEN': r'${{ github.token }}'},
      );
      expect(
        ciIndependenceViolations(
          CiJob('w', <CiStep>[run('Set it up', env: none), tokenStep(none)]),
        ),
        contains(contains('「Ship」持有能写的凭据')),
      );
      expect(judge(<CiStep>[run('Set it up'), tokenStep(none)]), isEmpty);
      // 只给布尔值（配没配）的不算凭据。
      expect(
        ciSecretsIn(<String>[
          r"HAS_KEY: ${{ secrets.APPSTORE_API_KEY_ID != '' }}",
          r'KEY: ${{ secrets.APPSTORE_API_PRIVATE_KEY }}',
        ]),
        <String>{'APPSTORE_API_PRIVATE_KEY'},
      );
      // read 只给持写凭据的步骤。
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run(
            'Read ledger',
            condition: s,
            env: fx('read'),
            secrets: <String>{'CLOUDFLARE_API_TOKEN'},
          ),
        ]),
        isEmpty,
      );
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run('Read ledger', condition: s, env: fx('read')),
        ]),
        contains(contains('声明 read，但它不持有能写的凭据')),
      );
      // 跑检查命令的步骤不许声明副作用。
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run(
            'Ship',
            condition: s,
            env: fx('publish'),
            script: const <String>['flutter test', 'bash tool/ship.sh'],
          ),
        ]),
        contains(contains('跑的是检查命令却声明')),
      );
      // cache：只给缓存入库；!cancelled()、点名产出与直接点名产出的检查，都在它前面。
      CiStep save(String condition) => uses(
        './.github/actions/native-artifact-store',
        name: 'Save lib',
        condition: condition,
        inputs: const <String, String>{'mode': 'save', 'path': 'lib/out'},
        env: fx('cache'),
      );
      List<String> cacheJob(List<CiStep> tail) => judge(<CiStep>[
        run('Set it up', id: 'setup'),
        run(
          'Build lib',
          id: 'build',
          condition: ok,
          env: none,
          script: const <String>['make OUT=lib/out'],
        ),
        ...tail,
      ]);
      const String verify =
          r"${{ !cancelled() && steps.build.outcome == 'success' }}";
      expect(
        cacheJob(<CiStep>[
          run('Run lib tests', id: 'libtest', condition: verify),
          save(
            r"${{ !cancelled() && steps.build.outcome == 'success' && steps.libtest.outcome == 'success' }}",
          ),
          run('Run other tests', condition: ok),
        ]),
        isEmpty,
      );
      expect(
        cacheJob(<CiStep>[
          run('Run lib tests', id: 'libtest', condition: verify),
          save(
            r"${{ success() && steps.build.outcome == 'success' && steps.libtest.outcome == 'success' }}",
          ),
        ]),
        contains(contains('不挂整个 job 的 success()')),
      );
      expect(
        cacheJob(<CiStep>[
          run('Run lib tests', id: 'libtest', condition: verify),
          save(r"${{ !cancelled() && steps.build.outcome == 'success' }}"),
        ]),
        contains(contains('没点名校验它产物的检查「Run lib tests」')),
      );
      expect(
        cacheJob(<CiStep>[
          save(r"${{ !cancelled() && steps.build.outcome == 'success' }}"),
          run('Run lib tests', id: 'libtest', condition: verify),
        ]),
        contains(contains('却排在入库之后')),
      );
      expect(
        cacheJob(<CiStep>[save(r'${{ !cancelled() }}')]),
        contains(contains('没点名产出它内容的步骤')),
      );
      expect(
        judge(<CiStep>[
          run('Set it up'),
          run('Save lib', condition: ok, env: fx('cache')),
        ]),
        contains(contains('cache 只给这两种')),
      );
      // report：只挂失败后照跑的状态函数，没有检查点名它。
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Pulse', id: 'pulse', condition: 'always()', env: fx('report')),
        ]),
        isEmpty,
      );
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Pulse', id: 'pulse', condition: s, env: fx('report')),
        ]),
        contains(contains('report 只写本 run 的状态')),
      );
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Pulse', id: 'pulse', condition: 'always()', env: fx('report')),
          run(
            'Run pulse tests',
            condition:
                r"${{ !cancelled() && steps.pulse.outcome == 'success' }}",
          ),
        ]),
        contains(contains('点名了 report 步骤「Pulse」')),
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

    test('规则 7：上游失败时必为假的合取项，或逐 artifact 门控', () {
      List<String> jobWith(String condition) => ciIndependenceViolations(
        CiJob(
          'publish',
          <CiStep>[
            run('Set it up', env: none),
            run('Ship', condition: s, env: shipWithToken),
          ],
          condition: condition,
          needs: const <String>['build', 'tests'],
          permissions: const <String, String>{'contents': 'write'},
        ),
        jobs: <String, CiJob>{
          'tests': CiJob(
            'tests',
            <CiStep>[run('Test', env: none)],
            condition:
                r"${{ !(github.event_name == 'workflow_dispatch' && github.event.inputs.skip_tests == 'true') && github.event_name != 'schedule' }}",
          ),
        },
      );
      expect(
        jobWith(r"${{ always() && needs.build.result == 'success' }}"),
        contains(contains('证明不了 tests')),
      );
      expect(
        jobWith(
          r"${{ !cancelled() && needs.build.result == 'success' && needs.tests.result == 'success' }}",
        ),
        isEmpty,
      );
      // != 证明不了什么：!= 'failure' 在 cancelled 时为真，!= 'cancelled' 在 failure 时为真。
      for (final String loose in <String>[
        "needs.tests.result != 'failure'",
        "needs.tests.result != 'cancelled'",
      ]) {
        expect(
          jobWith(
            "\${{ !cancelled() && needs.build.result == 'success' && $loose }}",
          ),
          allOf(
            contains(contains('needs.tests.result !=')),
            contains(contains('证明不了 tests')),
          ),
          reason: loose,
        );
      }
      // 每个 || 分支都要门控：恒真式红；放行 skipped 的门控项必须是上游 tests 自身 if
      // 某个顶层合取项的取反（证明它是被有意跳过，不是红了）。
      expect(
        jobWith(
          r"${{ !cancelled() && needs.build.result == 'success' && (needs.tests.result == 'success' || needs.build.result == 'success') }}",
        ),
        contains(contains('证明不了 tests')),
      );
      expect(
        jobWith(
          r"${{ !cancelled() && needs.build.result == 'success' && (needs.tests.result == 'success' || (github.event_name == 'workflow_dispatch' && github.event.inputs.skip_tests == 'true' && needs.tests.result == 'skipped')) }}",
        ),
        isEmpty,
      );
      expect(
        jobWith(
          r"${{ !cancelled() && needs.build.result == 'success' && (needs.tests.result == 'success' || (github.event_name == 'schedule' && needs.tests.result == 'skipped')) }}",
        ),
        isEmpty,
      );
      expect(
        jobWith(
          r"${{ !cancelled() && needs.build.result == 'success' && (needs.tests.result == 'success' || !!(github.event_name == 'workflow_dispatch' && github.event.inputs.skip_tests == 'true') && needs.tests.result == 'skipped') }}",
        ),
        isEmpty,
      );
      // 上游合取项是 `a || b` 时，`!a || b` 不是它的取反（N18）；`!(a || b)` 才是。
      List<String> orUpstream(String branch) => ciIndependenceViolations(
        CiJob(
          'publish',
          <CiStep>[
            run('Set it up', env: none),
            run('Ship', condition: s, env: shipWithToken),
          ],
          condition:
              "\${{ !cancelled() && (needs.tests.result == 'success' || ($branch && needs.tests.result == 'skipped')) }}",
          needs: const <String>['tests'],
          permissions: const <String, String>{'contents': 'write'},
        ),
        jobs: <String, CiJob>{
          'tests': CiJob(
            'tests',
            <CiStep>[run('Test', env: none)],
            condition:
                r"${{ (github.event_name != 'release' || startsWith(github.ref, 'refs/tags/v')) && vars.X }}",
          ),
        },
      );
      expect(
        orUpstream(
          "(!github.event_name != 'release' || startsWith(github.ref, 'refs/tags/v'))",
        ),
        contains(contains('证明不了 tests')),
      );
      expect(
        orUpstream(
          "!(github.event_name != 'release' || startsWith(github.ref, 'refs/tags/v'))",
        ),
        isEmpty,
      );
      // 单个操作数前的 ! 照样认。
      expect(orUpstream('!vars.X'), isEmpty);
      // 只取一半、或任意一个输入项（N14）都证明不了。
      for (final String weak in <String>[
        "github.event.inputs.skip_tests == 'true'",
        "github.event.inputs.channel != 'formal'",
        "vars.X == 'true'",
      ]) {
        expect(
          jobWith(
            "\${{ !cancelled() && needs.build.result == 'success' && (needs.tests.result == 'success' || ($weak && needs.tests.result == 'skipped')) }}",
          ),
          contains(contains('证明不了 tests')),
          reason: weak,
        );
      }
      expect(
        jobWith(
          r"${{ !cancelled() && needs.build.result == 'success' && (needs.tests.result == 'success' || needs.tests.result == 'skipped') }}",
        ),
        contains(contains('证明不了 tests')),
      );
      expect(jobWith("github.event_name == 'push'"), isEmpty);
      expect(
        jobWith(r'${{ success() || always() }}'),
        contains(contains('job 的 if')),
      );
      // 点名上游上传步骤的 outputs：上游那一步必须是 success() 的 store。
      List<String> viaOutput(String uploadCondition) {
        final CiJob tests = CiJob(
          'tests',
          <CiStep>[
            run('Set it up', env: none),
            uses(
              'actions/upload-artifact@abc',
              name: 'Upload catalog',
              id: 'up',
              condition: uploadCondition,
              env: fx('store'),
            ),
          ],
          outputs: const <String, String>{
            'catalog':
                r"${{ steps.up.outcome == 'success' && 'uploaded' || '' }}",
          },
        );
        return ciIndependenceViolations(
          CiJob(
            'publish',
            <CiStep>[
              run('Set it up', env: none),
              run('Ship', condition: s, env: shipWithToken),
            ],
            condition:
                r"${{ always() && needs.tests.outputs.catalog == 'uploaded' }}",
            needs: const <String>['tests'],
            permissions: const <String, String>{'contents': 'write'},
          ),
          jobs: <String, CiJob>{'tests': tests},
        );
      }

      expect(viaOutput(s), isEmpty);
      expect(viaOutput(ok), contains(contains('证明不了 tests')));
      // 逐 artifact 门控：每个取上游 artifact 的下载都门控在它上面。
      final CiJob windows = CiJob('windows', <CiStep>[
        run('Set it up', env: none),
        uses(
          'actions/upload-artifact@abc',
          name: 'Upload app',
          condition: s,
          inputs: const <String, String>{'name': 'desktop-artifacts-windows'},
          env: fx('store'),
        ),
      ]);
      List<String> perArtifact(
        String downloadCondition,
      ) => ciIndependenceViolations(
        CiJob(
          'publish',
          <CiStep>[
            run('Set it up', env: none),
            uses(
              'actions/download-artifact@abc',
              name: 'Download Windows',
              condition: downloadCondition,
              inputs: const <String, String>{
                'name': 'desktop-artifacts-windows',
              },
              env: none,
            ),
            run('Ship', condition: s, env: shipWithToken),
          ],
          condition:
              r"${{ always() && (needs.windows.result == 'success' || needs.macos.result == 'success') }}",
          needs: const <String>['windows'],
          permissions: const <String, String>{'contents': 'write'},
        ),
        jobs: <String, CiJob>{'windows': windows},
      );
      expect(
        perArtifact(r"${{ success() && needs.windows.result == 'success' }}"),
        isEmpty,
      );
      expect(perArtifact(s), contains(contains('证明不了 windows')));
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

    test(
      '规则 9：发布 job 传递 needs 全部检查 job，或只消费 store artifact；不靠 job 级 continue-on-error 的检查',
      () {
        List<String> judgeWorkflow(String text) => ciIndependenceViolationsOf(
          <String, CiWorkflow>{'x.yml': parseCiWorkflow('x.yml', text)},
          const <String, CiJob>{},
        );
        String flow({
          String publishNeeds = '[build, tests]',
          bool checkout = true,
          String testsExtra = '',
        }) =>
            """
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
      - name: Run unit tests
        if: \${{ success() }}
        run: flutter test
      - name: Upload app
        if: \${{ success() }}
        env:
          FUSHI_CI_EFFECT: store
        uses: actions/upload-artifact@abc
        with:
          name: app
  tests:
    runs-on: ubuntu-latest
$testsExtra    steps:
      - uses: actions/checkout@abc
      - name: Run other tests
        if: \${{ success() }}
        run: flutter test
  publish:
    needs: $publishNeeds
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
${checkout ? '      - uses: actions/checkout@abc\n        env:\n          FUSHI_CI_EFFECT: none\n' : ''}      - uses: actions/download-artifact@abc
        if: \${{ success() }}
        env:
          FUSHI_CI_EFFECT: none
        with:
          name: app
      - name: Publish
        if: \${{ success() }}
        env:
          FUSHI_CI_EFFECT: publish
          GH_TOKEN: \${{ github.token }}
        run: gh release upload v1 app
""";
        expect(judgeWorkflow(flow()), isEmpty);
        expect(
          judgeWorkflow(flow(publishNeeds: '[build]')),
          contains(
            contains('publish: 发布 / 部署，却不（传递）needs 本 workflow 跑检查的 job tests'),
          ),
        );
        // 不 checkout、只下载 success() 的 store artifact：靠 artifact 把关。
        expect(
          judgeWorkflow(flow(publishNeeds: '[build]', checkout: false)),
          isEmpty,
        );
        expect(
          judgeWorkflow(flow(testsExtra: '    continue-on-error: true\n')),
          contains(contains('job 级 continue-on-error 的检查 job tests')),
        );
        expect(
          judgeWorkflow(
            flow(
              testsExtra:
                  '    continue-on-error: \${{ matrix.experimental }}\n',
            ),
          ),
          contains(contains('job 级 continue-on-error 的检查 job tests')),
        );
      },
    );

    test('规则 4：凭据不只认显式引用（checkout 持久化、非本仓 action、整包 secrets）', () {
      const Map<String, String> write = <String, String>{'contents': 'write'};
      // 有一步真拿 token 发布，规则 10 不报；下面只看被测那一步。
      final CiStep ship = run(
        'Ship',
        condition: s,
        env: <String, String>{
          kCiEffectEnv: 'publish',
          'GH_TOKEN': r'${{ github.token }}',
        },
      );
      List<String> inWriteJob(List<CiStep> steps) => ciIndependenceViolations(
        CiJob('j', <CiStep>[...steps, ship], permissions: write),
      );
      final CiStep persisted = uses(
        'actions/checkout@abc',
        name: 'Checkout',
        env: none,
      );
      final CiStep notPersisted = uses(
        'actions/checkout@abc',
        name: 'Checkout',
        env: none,
        inputs: const <String, String>{'persist-credentials': 'false'},
      );
      final CiStep push = run('Push', condition: s, env: none);
      expect(
        inWriteJob(<CiStep>[persisted, push]),
        contains(
          allOf(
            contains('「Push」持有能写的凭据'),
            contains('persist-credentials: false'),
          ),
        ),
      );
      expect(inWriteJob(<CiStep>[notPersisted, push]), isEmpty);
      // 执行调用方脚本的 action（名单上标 runsCallerScript）和 run 步骤一样看得到
      // checkout 留下的 token；不跑调用方脚本的不受影响。
      final CiStep emu = uses(
        'reactivecircus/android-emulator-runner@v2',
        name: 'Emu',
        condition: s,
        env: none,
        inputs: const <String, String>{'script': 'git push origin HEAD'},
      );
      expect(
        inWriteJob(<CiStep>[persisted, emu]),
        contains(
          allOf(
            contains('「Emu」持有能写的凭据'),
            contains('persist-credentials: false'),
          ),
        ),
      );
      expect(inWriteJob(<CiStep>[notPersisted, emu]), isEmpty);
      expect(
        inWriteJob(<CiStep>[
          persisted,
          uses('actions/setup-java@x', name: 'Java', condition: s, env: none),
        ]),
        isEmpty,
      );
      // 写进 $GITHUB_ENV / $GITHUB_OUTPUT / git config 的凭据，其后每一步都持有。
      for (final String sink in <String>[
        r'echo "GH_TOKEN=$T" >> "$GITHUB_ENV"',
        r'echo "t=${T}" >> $GITHUB_OUTPUT',
        r'"TOKEN=$env:T" | Out-File -Append $env:GITHUB_ENV',
        r'git config --global http.extraheader "AUTHORIZATION: bearer $T"',
        r'git remote set-url origin "https://x:${T}@github.com/o/r.git"',
        r'echo "K=${{ secrets.DEPLOY_KEY }}" >> "$GITHUB_ENV"',
      ]) {
        final List<String> v = inWriteJob(<CiStep>[
          notPersisted,
          run(
            'Export',
            condition: s,
            env: <String, String>{
              kCiEffectEnv: 'store',
              'T': r'${{ github.token }}',
            },
            script: <String>[sink],
          ),
          run('Later', condition: s, env: none),
        ]);
        expect(
          v,
          contains(
            allOf(contains('「Later」持有能写的凭据'), contains('「Export」把它写进了')),
          ),
          reason: sink,
        );
      }
      // 只用凭据、不往外写的步骤不传给后面（gh 读 GH_TOKEN，写进 output 的是别的值）。
      expect(
        inWriteJob(<CiStep>[
          notPersisted,
          run(
            'Resolve',
            condition: s,
            env: <String, String>{
              kCiEffectEnv: 'read',
              'GH_TOKEN': r'${{ github.token }}',
            },
            script: const <String>[
              r'sha="$(gh api repos/o/r/commits/HEAD --jq .sha)"',
              r'echo "sha=$sha" >> "$GITHUB_OUTPUT"',
            ],
          ),
          run('Later', condition: s, env: none),
        ]),
        isEmpty,
      );
      // 只读 job 里留下的 token 写不了东西。
      expect(judge(<CiStep>[persisted, push]), isEmpty);
      // 不在免 token 名单里的 action 默认拿 job token。
      expect(
        inWriteJob(<CiStep>[
          notPersisted,
          uses(
            'actions/github-script@v7',
            name: 'Script',
            condition: s,
            env: none,
          ),
        ]),
        contains(contains('actions/github-script@v7 默认拿 job token')),
      );
      expect(
        inWriteJob(<CiStep>[
          notPersisted,
          uses('actions/setup-java@x', name: 'Java', condition: s, env: none),
        ]),
        isEmpty,
      );
      // 整包 / 动态下标的 secrets 也是凭据；存在性判断与普通文字不是。
      expect(ciSecretsIn(<String>[r'${{ toJSON(secrets) }}']), <String>{
        kCiAllSecrets,
      });
      expect(ciSecretsIn(<String>[r"${{ secrets['DEPLOY_KEY'] }}"]), <String>{
        kCiAllSecrets,
      });
      expect(ciSecretsIn(<String>['echo "(no secrets)"']), isEmpty);
      expect(ciSecretsIn(<String>[r"${{ secrets.X != '' }}"]), isEmpty);
      expect(
        judge(<CiStep>[
          run('Set it up', env: none),
          run(
            'Dump',
            condition: s,
            env: none,
            secrets: const <String>{kCiAllSecrets},
          ),
        ]),
        contains(contains('「Dump」持有能写的凭据（$kCiAllSecrets）')),
      );
    });

    test('规则 4：免 token 的 action 名单是棘轮（加一个要改快照、过审查）', () {
      expect(<String, bool>{
        for (final MapEntry<String, CiTokenFreeAction> e
            in kCiTokenFreeActions.entries)
          e.key: e.value.runsCallerScript,
      }, kTokenFreeActionSnapshot);
    });

    test('规则 10：token 能写的 job 至少有一步拿着 token 真写', () {
      List<String> job(List<CiStep> steps, Map<String, String>? perms) =>
          ciIndependenceViolations(CiJob('j', steps, permissions: perms));
      final List<CiStep> buildOnly = <CiStep>[
        run('Set it up', env: none),
        uses(
          'actions/upload-artifact@x',
          name: 'Upload',
          condition: s,
          env: fx('store'),
        ),
      ];
      // upload-artifact 不用 job token：写权限多余。
      expect(
        job(buildOnly, const <String, String>{'contents': 'write'}),
        contains(contains('权限降到只读')),
      );
      expect(job(buildOnly, null), contains(contains('权限降到只读')));
      expect(
        job(buildOnly, const <String, String>{'contents': 'read'}),
        isEmpty,
      );
      expect(
        job(
          <CiStep>[
            run('Set it up', env: none),
            run(
              'Report',
              condition: r'${{ failure() }}',
              env: <String, String>{
                kCiEffectEnv: 'report',
                'GH_TOKEN': r'${{ github.token }}',
              },
            ),
          ],
          const <String, String>{'contents': 'write'},
        ),
        isEmpty,
      );
    });

    test('规则 4：缓存入库点名的产出步骤看得出写了 path，或显式写明', () {
      List<String> save(
        String path, {
        Map<String, String> extra = const <String, String>{},
      }) => judge(<CiStep>[
        run('Set it up', id: 'setup', env: none),
        run(
          'Build',
          id: 'b',
          condition: ok,
          env: none,
          script: const <String>['cargo build --out-dir out/lib'],
        ),
        uses(
          './.github/actions/native-artifact-store',
          name: 'Save',
          condition: r"${{ !cancelled() && steps.b.outcome == 'success' }}",
          inputs: <String, String>{'mode': 'save', 'name': 'n', 'path': path},
          env: <String, String>{...fx('cache'), ...extra},
        ),
      ]);
      expect(save('out/lib'), isEmpty);
      expect(save('./out/lib'), isEmpty);
      expect(save(r'out\lib'), isEmpty);
      expect(
        save('elsewhere/lib'),
        contains(contains('点名的产出步骤 b 看不出写了 with.path')),
      );
      expect(
        save(
          'elsewhere/lib',
          extra: const <String, String>{kCiCacheProducerEnv: 'b'},
        ),
        isEmpty,
      );
      expect(
        save(
          'out/lib',
          extra: const <String, String>{kCiCacheProducerEnv: 'zz'},
        ),
        contains(contains('写了 zz，但它不是 if 里点名的产出步骤')),
      );
    });

    test('continue-on-error：除字面量 false 外都当可能为真（步骤级与 job 级）', () {
      final CiWorkflow w = parseCiWorkflow('x.yml', r"""
name: x
on:
  push:
jobs:
  a:
    runs-on: ubuntu-latest
    continue-on-error: ${{ matrix.experimental }}
    steps:
      - name: Lit true
        continue-on-error: true
        run: 'true'
      - name: Expr
        continue-on-error: ${{ true }}
        run: 'true'
      - name: Lit false
        continue-on-error: false
        run: 'true'
      - name: Quoted false
        continue-on-error: 'false'
        run: 'true'
      - name: Absent
        run: 'true'
  b:
    runs-on: ubuntu-latest
    continue-on-error: false
    steps:
      - run: 'true'
""");
      final CiJob a = w.jobs.first;
      expect(a.continueOnError, isTrue);
      expect(w.jobs.last.continueOnError, isFalse);
      expect(
        <String, bool>{
          for (final CiStep x in a.sequence) x.name: x.continueOnError,
        },
        <String, bool>{
          'Lit true': true,
          'Expr': true,
          'Lit false': false,
          'Quoted false': false,
          'Absent': false,
        },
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
