// 守卫：一个检查步骤红了，不许把同一 job 里另一个检查的结论一起吞掉。
//
// 背景（2026-12）：PR #4776 的 ci-config-gate guards job 里「Build the host test
// libraries」因 develop 当时已知的导出缺口红了，排在后面的「Run workflow /
// release-script guard tests」被隐式 success() 整步跳过，它往 main.yml 新加、没登记
// 进 pre-push 账本的步骤一次都没被查到，带着红 CI 合进了 develop。同一个机制在
// main.yml build（analyze 红了包测试 / R8 校验 / JS 测试全跳）、build-multiplatform
// 三个平台 job（第一个 FFI 测试红了后面十几个校验全跳）等处都有。
//
// 规则与判定器在 tool/test_flow/ci_step_independence.dart：跑两个及以上检查的 job，
// 每个检查步骤的 if 必须是 `${{ !cancelled() && steps.<它要的步骤>.outcome ==
// 'success' }}` 形式（显式点名数据依赖），且不能经由挂在隐式 success() 上的中间
// 步骤被别的检查连带跳过；if 里读的 steps.<id> 必须是本 job 前面真有的步骤。
//
// 红了怎么办：照报错把那一步的 if 改成显式依赖（只点名它真正读到产物的步骤）；
// 中间被它依赖的准备步骤也改成 `!cancelled() && …`。不要给步骤改名绕过判定器，
// 也不要把 PR 门 job 加进 kCiPipelineJobs。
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

  CiJob jobOf(String key) {
    final List<String> parts = key.split('/');
    return workflows[parts[0]]!.jobs.singleWhere((CiJob j) => j.id == parts[1]);
  }

  int checksOf(CiJob job) => job.sequence.where(isCiCheckStep).length;

  /// 把 [file] 的真文本里步骤 [stepName] 的 `if:` 行删掉（变成隐式 success()）。
  String withoutIf(String file, String stepName) {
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
        lines.removeAt(i);
        return lines.join('\n');
      }
    }
    fail('$file 的「$stepName」本来就没有 if');
  }

  List<String> violationsIn(String file, String text) => <String>[
    for (final CiJob j in parseCiWorkflow(file, text).jobs)
      ...ciIndependenceViolations(file, j),
  ];

  group('真 workflow', () {
    test('../.github/workflows 下没有一个检查会被别的检查连带跳过', () {
      expect(ciIndependenceViolationsOf(workflows), isEmpty);
    });

    test('没有塌：判定器在真 workflow 上认得出成批的多检查 job', () {
      final List<String> multi = <String>[
        for (final CiWorkflow w in workflows.values)
          for (final CiJob j in w.jobs)
            if (!kCiPipelineJobs.containsKey('${w.file}/${j.id}') &&
                checksOf(j) >= 2)
              '${w.file}/${j.id}',
      ];
      // 2026-12-02 实测 16 个 job、86 个检查步骤。
      expect(multi.length, greaterThanOrEqualTo(14), reason: '$multi');
      expect(
        multi
            .map((String k) => checksOf(jobOf(k)))
            .reduce((int a, int b) => a + b),
        greaterThanOrEqualTo(75),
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
      ]) {
        expect(multi, contains(known));
      }
    });

    test('PR 门不许豁免：kCiPipelineJobs 只收不跑在 PR 上的发布 / 部署 job，且都还存在', () {
      kCiPipelineJobs.forEach((String key, String reason) {
        final String file = key.split('/').first;
        expect(workflows, contains(file), reason: key);
        expect(
          workflows[file]!.pullRequest,
          isFalse,
          reason: '$key 跑在 PR 上：PR 门的检查必须互相独立，不能豁免',
        );
        expect(
          checksOf(jobOf(key)),
          greaterThanOrEqualTo(2),
          reason: '$key 已不是多检查 job：删掉这条死豁免',
        );
        expect(reason.trim(), isNotEmpty);
      });
    });

    test('变异：删掉真 workflow 上一个检查的显式依赖就红', () {
      // #4776 的原样：守卫步骤回到隐式 success()，主机库构建一红它就被跳过。
      expect(
        violationsIn(
          'ci-config-gate.yml',
          withoutIf(
            'ci-config-gate.yml',
            'Run workflow / release-script guard tests',
          ),
        ),
        contains(contains('Run workflow / release-script guard tests')),
      );
      // analyze 红了吞掉 JS 测试。
      expect(
        violationsIn(
          'main.yml',
          withoutIf('main.yml', 'Run JS behavior tests (jsdom)'),
        ),
        contains(contains('Run JS behavior tests (jsdom)')),
      );
      // 中间的准备步骤回到隐式 success()：「Patched packages diagnostic」一红，
      // i18n 不生成，analyze 跟着被跳过——检查本身的 if 再显式也没用。
      expect(
        violationsIn('main.yml', withoutIf('main.yml', 'Generate i18n')),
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
          withoutIf('build-multiplatform.yml', 'Build Windows (debug)'),
        ),
        contains(contains('Verify fushi_p2p is in the Windows bundle')),
      );
    });
  });

  group('判定器', () {
    CiStep run(
      String name, {
      String? id,
      String? condition,
      bool coe = false,
    }) => CiStep(
      name,
      const <String>['true'],
      id: id,
      condition: condition,
      continueOnError: coe,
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
      // 没名字的步骤按命令认；uses 步骤不算。
      expect(
        isCiCheckStep(const CiStep('run: npm test', <String>['npm test'])),
        isTrue,
      );
      expect(
        isCiCheckStep(
          const CiStep('run: npm ci', <String>['npm ci --no-audit']),
        ),
        isFalse,
      );
      expect(
        isCiCheckStep(
          const CiStep(
            'uses: ./.github/actions/x',
            <String>[],
            uses: './.github/actions/x',
          ),
        ),
        isFalse,
      );
    });

    List<String> judge(List<CiStep> steps) =>
        ciIndependenceViolations('x.yml', CiJob('j', steps));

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

    test('发布 / 部署 job 豁免链式检查，但 steps.<id> 笔误照样查', () {
      final String key = kCiPipelineJobs.keys.first;
      final List<String> parts = key.split('/');
      final CiJob chained = CiJob(parts[1], <CiStep>[
        run('Run a tests'),
        run('Run b tests', condition: "steps.nope.outputs.x == 'true'"),
      ]);
      expect(ciIndependenceViolations(parts[0], chained), <Matcher>[
        contains('steps.nope'),
      ]);
    });
  });

  group('if 的「选择」与「先后依赖」分开读', () {
    test(
      'ciConditionSelection 去掉 !cancelled() / always() / steps.<id>.outcome == success',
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

    test('读 workflow 的那一层读出 uses 步骤、id 与 continue-on-error', () {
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
      expect(j.steps.map((CiStep s) => s.name), <String>['Run tests']);
    });
  });
}
