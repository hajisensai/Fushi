// 守卫：一个检查步骤红了，不许把同一 job 里另一个检查的结论一起吞掉；检查红了，
// 不许有任何发布 / 上传 / 部署 / 入缓存的步骤照跑。
//
// 背景（2026-12）：PR #4776 的 ci-config-gate guards job 里「Build the host test
// libraries」因 develop 当时已知的导出缺口红了，排在后面的「Run workflow /
// release-script guard tests」被隐式 success() 整步跳过，它往 main.yml 新加、没登记
// 进 pre-push 账本的步骤一次都没被查到，带着红 CI 合进了 develop。同一个机制在
// main.yml build、build-multiplatform 三个平台 job、发布流水线等处都有。
//
// 规则与判定器在 tool/test_flow/ci_step_independence.dart（文件头逐条写着），对全部
// workflow 的全部 job 和 .github/actions/* 的 composite action 一视同仁，没有豁免表：
// 1. 跑两个及以上检查的 job，每个检查的 if 是 `${{ !cancelled() &&
//    steps.<它要的步骤>.outcome == 'success' }}`（显式点名数据依赖）；
// 2. 检查不能经由挂在隐式 success() 上的中间步骤被别的检查连带跳过；
// 3. 有副作用的步骤（发布 / 上传 release / 部署 / 写持久缓存或制品库 / 交给发布
//    job 的 artifact）显式写 `${{ success() && … }}`，或只在 failure() 跑（回滚）；
// 4. 在失败后照跑、又不是检查的步骤，必须有后面的步骤点名依赖它，或只是记录本次
//    运行（上传 artifact / 打印 / 摘要）；
// 5. if 里读的 steps.<id> 必须是本 job 前面真有的步骤。
// 「是不是检查 / 副作用」按步骤实际跑的命令认（verify_abi.sh、-RunTests、
// flutter test、gh release、wrangler deploy …），名字只是补充。
//
// 红了怎么办：照报错改那一步的 if（只点名它真正读到产物的步骤）；不要给步骤改名
// 或把命令包进脚本绕过判定器。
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

  /// [file] 的真文本里步骤 [stepName] 的 `if:` 行换成 [condition]（null = 删掉，
  /// 回到隐式 success()）。
  String withIf(String file, String stepName, String? condition) {
    final List<String> lines = File(
      '../.github/workflows/$file',
    ).readAsStringSync().replaceAll('\r\n', '\n').split('\n');
    final int at = lines.indexWhere(
      (String l) => l.trim() == '- name: $stepName',
    );
    expect(at, greaterThanOrEqualTo(0), reason: '$file 缺步骤 $stepName');
    final int dash = lines[at].indexOf('-');
    for (int i = at + 1; i < lines.length; i++) {
      final String l = lines[i];
      if (l.trim().isEmpty || l.trimLeft().startsWith('#')) continue;
      final int indent = l.length - l.trimLeft().length;
      if (indent <= dash) break;
      if (indent == dash + 2 && l.trimLeft().startsWith('if:')) {
        if (condition == null) {
          lines.removeAt(i);
        } else {
          lines[i] = '${' ' * indent}if: $condition';
        }
        return lines.join('\n');
      }
    }
    fail('$file 的「$stepName」本来就没有 if');
  }

  List<String> violationsIn(String file, String text) {
    final CiWorkflow w = parseCiWorkflow(file, text);
    return <String>[
      for (final CiJob j in w.jobs)
        ...ciIndependenceViolations(
          j,
          actions: actions,
          published: ciPublishedArtifacts(w, actions),
        ),
    ];
  }

  group('真 workflow 与 composite action', () {
    test('../.github/workflows 与 ../.github/actions 下零违规', () {
      expect(ciIndependenceViolationsOf(workflows, actions), isEmpty);
    });

    test('没有塌：判定器认得出成批的多检查 job、副作用步骤与 composite action', () {
      final List<String> multi = <String>[
        for (final CiWorkflow w in workflows.values)
          for (final CiJob j in w.jobs)
            if (checksOf(j) >= 2) '${w.file}/${j.id}',
      ];
      // 2026-12-02 第二轮实测：发布流水线计入、按命令认检查后 multi 明显多于第一轮的
      // 16 个 job / 86 个检查。
      expect(multi.length, greaterThanOrEqualTo(20), reason: '$multi');
      expect(
        multi
            .map((String k) {
              final List<String> p = k.split('/');
              return checksOf(
                workflows[p[0]]!.jobs.singleWhere((CiJob j) => j.id == p[1]),
              );
            })
            .reduce((int a, int b) => a + b),
        greaterThanOrEqualTo(100),
      );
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
        'release-desktop.yml/macos',
      ]) {
        expect(multi, contains(known));
      }
      int sideEffects = 0;
      for (final CiWorkflow w in workflows.values) {
        final List<RegExp> published = ciPublishedArtifacts(w, actions);
        for (final CiJob j in w.jobs) {
          sideEffects += j.sequence
              .where(
                (CiStep s) => isCiSideEffectStep(
                  s,
                  actions: actions,
                  published: published,
                ),
              )
              .length;
        }
      }
      expect(sideEffects, greaterThanOrEqualTo(40));
      expect(
        actions.keys,
        containsAll(<String>['host-test-libs', 'native-artifact-store']),
      );
      expect(actions['host-test-libs']!.sequence, isNotEmpty);
    });

    test('变异：删掉 / 改坏真 workflow 上一个检查的显式依赖就红', () {
      // #4776 的原样：守卫步骤回到隐式 success()，主机库构建一红它就被跳过。
      expect(
        violationsIn(
          'ci-config-gate.yml',
          withIf(
            'ci-config-gate.yml',
            'Run workflow / release-script guard tests',
            null,
          ),
        ),
        contains(contains('Run workflow / release-script guard tests')),
      );
      // analyze 红了吞掉 JS 测试。
      expect(
        violationsIn(
          'main.yml',
          withIf('main.yml', 'Run JS behavior tests (jsdom)', null),
        ),
        contains(contains('Run JS behavior tests (jsdom)')),
      );
      // 中间的准备步骤回到隐式 success()：「Patched packages diagnostic」一红，
      // i18n 不生成，analyze 跟着被跳过——检查本身的 if 再显式也没用。
      expect(
        violationsIn('main.yml', withIf('main.yml', 'Generate i18n', null)),
        contains(
          allOf(
            contains('Patched packages diagnostic'),
            contains('Run dart analyze'),
          ),
        ),
      );
      // 平台构建 job：整包构建回到隐式 success()，前面任一 FFI 测试红就吞掉整包校验。
      expect(
        violationsIn(
          'build-multiplatform.yml',
          withIf('build-multiplatform.yml', 'Build Windows (debug)', null),
        ),
        contains(contains('Verify fushi_p2p is in the Windows bundle')),
      );
    });

    test('变异：发布 / 交给发布 job 的 artifact 在检查红了之后照跑、或没显式 success() 就红', () {
      // 发到 GitHub Release 的 softprops 步骤。
      const String softprops = 'Upload APKs to GitHub Release event';
      expect(
        violationsIn(
          'release.yml',
          withIf(
            'release.yml',
            softprops,
            r"${{ always() && github.event_name == 'release' }}",
          ),
        ),
        contains(allOf(contains(softprops), contains('照跑'))),
      );
      expect(
        violationsIn(
          'release.yml',
          withIf(
            'release.yml',
            softprops,
            r"${{ github.event_name == 'release' }}",
          ),
        ),
        contains(allOf(contains(softprops), contains('没显式写 success()'))),
      );
      // publish job 按 desktop-artifacts-* 下载：macOS 一红（公证 / dmg 校验）还上传
      // 的话，红的产物会被发出去。
      expect(
        violationsIn(
          'release-desktop.yml',
          withIf(
            'release-desktop.yml',
            'Upload macOS app artifact',
            'always()',
          ),
        ),
        contains(contains('Upload macOS app artifact')),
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
    }) => CiStep(
      name,
      script,
      id: id,
      condition: condition,
      continueOnError: coe,
    );

    CiStep uses(
      String uses, {
      String? name,
      String? condition,
      Map<String, String> inputs = const <String, String>{},
    }) => CiStep(
      name ?? 'uses: $uses',
      const <String>[],
      uses: uses,
      condition: condition,
      inputs: inputs,
    );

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
        'Build fushidicts tests (MSVC)',
        'Configure fushidicts tests (MSVC)',
        'Decide fast gate vs full suite',
        'Decide whether the Android release verify build is needed',
        'Fetch RWKV weights (pinned URL, SHA-256 checked)',
        'Check out the PR merge commit and its base parent',
        'Patched pub packages + Flutter SDK patches (before pub get)',
        'Flutter pub get',
        'Show complete failed-test diagnostics',
        'Upload test event log',
      ]) {
        expect(isCiCheckStep(run(name)), isFalse, reason: name);
      }
    });

    test('按命令认检查：构建步骤里夹着的校验也是检查，提到校验字样的参数不算', () {
      for (final List<String> script in <List<String>>[
        <String>[
          'cargo build --release -p fushi_p2p',
          'bash native/fushi_p2p/verify_abi.sh target/libfushi_p2p.so nm',
        ],
        <String>[
          'powershell -File native/galgame_hook/tools/build_distribution.ps1 -RunTests',
        ],
        <String>['flutter test test/goldens --no-pub'],
        <String>['dart format --set-exit-if-changed lib'],
        <String>['npm test'],
        <String>['codesign --verify --strict build/Fushi.app'],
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
      expect(isCiCheckStep(uses('./.github/actions/x')), isFalse);
    });

    test('composite action：按调用传的 inputs 认出里面能跑到的检查 / 副作用', () {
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
      shell: bash
      run: bash tool/fetch.sh
    - name: Check the archive
      if: ${{ inputs.mode == 'verify' }}
      shell: bash
      run: bash tool/verify_archive.sh
    - name: Push
      if: ${{ inputs.mode == 'push' }}
      shell: bash
      run: gh release upload store x.tar.gz
'''),
      };
      expect(acts['store']!.inputDefaults['mode'], 'restore');
      CiStep call(String? mode) => uses(
        './.github/actions/store',
        inputs: <String, String>{if (mode != null) 'mode': mode},
      );
      expect(isCiCheckStep(call(null), actions: acts), isFalse);
      expect(isCiCheckStep(call('verify'), actions: acts), isTrue);
      expect(isCiSideEffectStep(call('verify'), actions: acts), isFalse);
      expect(isCiSideEffectStep(call('push'), actions: acts), isTrue);
      // 制品库的 save 按约定就是副作用（后面的运行从它恢复）。
      expect(
        isCiSideEffectStep(
          uses(
            './.github/actions/native-artifact-store',
            inputs: <String, String>{'mode': 'save'},
          ),
        ),
        isTrue,
      );
      expect(
        isCiSideEffectStep(
          uses(
            './.github/actions/native-artifact-store',
            inputs: <String, String>{'mode': 'restore'},
          ),
        ),
        isFalse,
      );
    });

    test('认副作用：发布 / 推送 / 部署命令与 action；状态汇报与提示文字不算', () {
      for (final List<String> script in <List<String>>[
        <String>[r'gh release upload "$TAG" build/*.apk --clobber'],
        <String>['git push origin HEAD:main'],
        <String>['npx wrangler deploy'],
        <String>['bash tool/release/bump_rolling_release_tag.sh'],
        <String>['xcrun notarytool submit build/Fushi.dmg --wait'],
      ]) {
        expect(
          isCiSideEffectStep(run('Do it', script: script)),
          isTrue,
          reason: '$script',
        );
      }
      for (final List<String> script in <List<String>>[
        <String>['bash tool/ci/publish_debug_pulse.sh started'],
        <String>['echo "then run: gh workflow run release.yml"'],
        <String>[r'gh release view "$TAG"'],
      ]) {
        expect(
          isCiSideEffectStep(run('Do it', script: script)),
          isFalse,
          reason: '$script',
        );
      }
      expect(
        isCiSideEffectStep(uses('softprops/action-gh-release@abc')),
        isTrue,
      );
      expect(isCiSideEffectStep(uses('actions/cache/save@abc')), isTrue);
      expect(isCiSideEffectStep(uses('actions/cache@abc')), isFalse);
    });

    test('交给发布 job 的 artifact 是副作用：按发布 job 下载的 name / pattern 认', () {
      final CiWorkflow w = parseCiWorkflow('x.yml', r'''
name: x
on:
  push:
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Upload app
        uses: actions/upload-artifact@abc
        with:
          name: desktop-artifacts-macos
      - name: Upload logs
        uses: actions/upload-artifact@abc
        with:
          name: build-logs
  publish:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/download-artifact@abc
        with:
          pattern: desktop-artifacts-*
      - name: Publish
        if: ${{ success() }}
        run: gh release upload v1 *.dmg
''');
      final List<RegExp> published = ciPublishedArtifacts(
        w,
        const <String, CiJob>{},
      );
      final List<CiStep> build = w.jobs.first.sequence;
      expect(isCiSideEffectStep(build[0], published: published), isTrue);
      expect(isCiSideEffectStep(build[1], published: published), isFalse);
      // 下载不写 name / pattern = 全部 artifact。
      final CiWorkflow all = parseCiWorkflow('y.yml', r'''
name: y
on:
  push:
jobs:
  publish:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/download-artifact@abc
      - name: Publish
        if: ${{ success() }}
        run: gh release upload v1 *.dmg
''');
      expect(
        isCiSideEffectStep(
          build[1],
          published: ciPublishedArtifacts(all, const <String, CiJob>{}),
        ),
        isTrue,
      );
    });

    List<String> judge(List<CiStep> steps) =>
        ciIndependenceViolations(CiJob('j', steps));

    const String ok =
        r"${{ !cancelled() && steps.setup.outcome == 'success' }}";

    test('合规：每个检查显式点名依赖、在前面失败后照跑', () {
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Run a tests', condition: ok),
          run('Run b tests', condition: ok),
        ]),
        isEmpty,
      );
      // 只有一个检查的 job 本身就独立，不要求写。
      expect(judge(<CiStep>[run('Set it up'), run('Run a tests')]), isEmpty);
    });

    test('变异：隐式 success() / 显式 success() / 没点名依赖 都红', () {
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Run a tests', condition: ok),
          run('Run b tests'),
        ]),
        contains(contains('「Run b tests」没有显式依赖条件')),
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
          run('Run b tests', condition: r'${{ !cancelled() }}'),
        ]),
        contains(contains('「Run b tests」的 if 没点名')),
      );
    });

    test('变异：检查依赖的中间准备步骤挂在隐式 success() 上就红，改成 !cancelled() 就绿', () {
      List<CiStep> withMiddle(String? middle) => <CiStep>[
        run('Set it up', id: 'setup'),
        run('Run a tests', condition: ok),
        run('Build b', id: 'b', condition: middle),
        run(
          'Run b tests',
          condition: r"${{ !cancelled() && steps.b.outcome == 'success' }}",
        ),
      ];
      expect(
        judge(withMiddle(null)),
        contains(allOf(contains('「Run a tests」红了'), contains('「Run b tests」'))),
      );
      expect(
        judge(
          withMiddle(
            r"${{ !cancelled() && steps.setup.outcome == 'success' }}",
          ),
        ),
        isEmpty,
      );
    });

    test('显式声明依赖另一个检查可以；continue-on-error 的检查不吞别人', () {
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Verify the compiler', id: 'cxx', condition: ok),
          run(
            'Run ctest',
            condition: r"${{ !cancelled() && steps.cxx.outcome == 'success' }}",
          ),
        ]),
        isEmpty,
      );
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Run a tests', condition: ok, coe: true),
          run('Build b', id: 'b'),
          run(
            'Run b tests',
            condition: r"${{ !cancelled() && steps.b.outcome == 'success' }}",
          ),
        ]),
        isEmpty,
      );
    });

    test(
      '副作用步骤：显式 success() 才绿；always() / !cancelled() / 隐式都红；只在 failure() 跑的回滚可以',
      () {
        List<CiStep> publishing(String? condition) => <CiStep>[
          run('Set it up', id: 'setup'),
          run('Run a tests', condition: ok),
          run('Run b tests', condition: ok),
          run(
            'Publish',
            condition: condition,
            script: const <String>['gh release upload v1 app.apk'],
          ),
        ];
        expect(
          judge(
            publishing(r"${{ success() && github.ref == 'refs/heads/main' }}"),
          ),
          isEmpty,
        );
        expect(judge(publishing(r'${{ failure() }}')), isEmpty);
        expect(
          judge(publishing(null)),
          contains(contains('「Publish」没显式写 success()')),
        );
        expect(
          judge(publishing("github.ref == 'refs/heads/main'")),
          contains(contains('「Publish」没显式写 success()')),
        );
        for (final String c in <String>[
          'always()',
          r"${{ !cancelled() && steps.setup.outcome == 'success' }}",
        ]) {
          expect(
            judge(publishing(c)),
            contains(contains('「Publish」在前面失败后照跑')),
            reason: c,
          );
        }
        // 又校验又发布（公证：提交后查票据）按副作用管：不许在红了之后跑。
        expect(
          judge(<CiStep>[
            run('Set it up', id: 'setup'),
            run('Run a tests', condition: ok),
            run(
              'Notarize',
              condition: ok,
              script: const <String>[
                'xcrun notarytool submit app.dmg --wait',
                'spctl -a -vv app.app',
              ],
            ),
          ]),
          contains(contains('「Notarize」在前面失败后照跑')),
        );
      },
    );

    test('失败后照跑的非检查步骤：后面有人点名它、或只是记录本次运行，才可以', () {
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Prepare b', id: 'b', condition: ok),
          run(
            'Run b tests',
            condition: r"${{ !cancelled() && steps.b.outcome == 'success' }}",
          ),
          run('Show diagnostics', condition: 'always()'),
          uses('actions/upload-artifact@abc', condition: 'always()'),
        ]),
        isEmpty,
      );
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run('Prepare b', id: 'b', condition: ok),
          run('Run b tests', condition: ok),
        ]),
        contains(contains('「Prepare b」在前面失败后照跑')),
      );
    });

    test('变异：if 读了本 job 前面没有的 steps.<id>（笔误 / 排在后面）就红', () {
      expect(
        judge(<CiStep>[
          run('Set it up', id: 'setup'),
          run(
            'Run a tests',
            condition:
                r"${{ !cancelled() && steps.stup.outcome == 'success' }}",
          ),
        ]),
        contains(contains('steps.stup')),
      );
      expect(
        judge(<CiStep>[
          run('Run a tests', condition: "steps.later.outputs.x == 'true'"),
          run('Set it up', id: 'later'),
        ]),
        contains(contains('steps.later')),
      );
    });
  });

  group('if 的「选择」与「先后依赖」分开读', () {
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
            r"${{ !cancelled() && steps.pubget.outcome == 'success' && (github.event_name != 'pull_request' || steps.r8.outputs.needed == 'true') }}",
          ),
          "(github.event_name != 'pull_request' || steps.r8.outputs.needed == 'true')",
        );
        expect(
          ciConditionSelection(
            r"${{ success() && github.event_name == 'release' }}",
          ),
          "github.event_name == 'release'",
        );
        // 引号里的 && 不切。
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
          const CiStep(
            'a',
            <String>['x'],
            condition:
                r"${{ !cancelled() && steps.i18n.outcome == 'success' }}",
          ),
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

    test('读 workflow 的那一层读出 uses 步骤、id、with 与 continue-on-error', () {
      final CiJob j = parseCiWorkflow('x.yml', '''
name: x
on:
  pull_request:
jobs:
  j:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@abc # v6
        id: checkout
      - name: Save
        uses: ./.github/actions/save
        continue-on-error: true
        with:
          mode: save # 入库
      - name: Run tests
        if: \${{ !cancelled() && steps.checkout.outcome == 'success' }}
        run: npm test
''').jobs.single;
      expect(j.sequence.map((CiStep s) => s.name), <String>[
        'uses: actions/checkout@abc',
        'Save',
        'Run tests',
      ]);
      expect(j.sequence.first.id, 'checkout');
      expect(j.sequence[1].continueOnError, isTrue);
      expect(j.sequence[1].isRun, isFalse);
      expect(j.sequence[1].inputs, <String, String>{'mode': 'save'});
      expect(j.steps.map((CiStep s) => s.name), <String>['Run tests']);
    });
  });
}
