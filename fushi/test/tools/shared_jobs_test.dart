// PR 快门由自己的机器代跑的 job：主人这边写的状态，托管那边认不认（shared_jobs.dart
// 与 tool/ci_shard_reuse.py），哪些份值得领，以及 main.yml 里那几步真跑起来漏不漏。
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../tool/local_gate.dart';
import '../../tool/test_flow/git_bash.dart';
import '../../tool/test_flow/shared_jobs.dart';
import '../../tool/test_flow/unit_status.dart';
import '../helpers/workflow_yaml.dart';

void main() {
  final String sha = 'a' * 40;
  final String mainWorkflow = File(
    '../.github/workflows/main.yml',
  ).readAsStringSync();
  final YamlMap workflow = workflowYaml('main.yml');
  final SharedJob plan = SharedJob.affected(mainWorkflow)!;
  final SharedJob packages = SharedJob.packages(mainWorkflow, 'fushi_x')!;
  final SharedJob extension = SharedJob.extension(mainWorkflow)!;
  late Directory dir;
  void git(List<String> args) {
    final ProcessResult r = Process.runSync(
      'git',
      args,
      workingDirectory: dir.path,
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
  }

  Map<String, dynamic> row(
    String name,
    String status, {
    String app = 'github-actions',
    String? head,
    String? conclusion,
  }) => <String, dynamic>{
    'name': name,
    'status': status,
    'conclusion': conclusion,
    'app': app,
    'head_sha': head ?? sha,
  };
  String shard(int i) => 'affected-tests ($i/${plan.total})';

  test('片数与选测参数从被测提交的 main.yml 读；旧提交没有就不代跑', () {
    expect(plan.total, greaterThan(1));
    expect(
      plan.flags,
      allOf(contains('--skip-analyze'), contains('--app-tests-only')),
    );
    expect(packages.parts, <String>['largest', 'second', 'rest']);
    expect(packages.checks.first, 'package-tests (largest)');
    const String old = 'jobs:\n  affected-tests:\n  browser-extension:\n';
    expect(SharedJob.affected(old), isNull);
    expect(SharedJob.packages(old, ''), isNull);
    expect(SharedJob.extension(old), isNull);
    expect(packageListScript(old), isNull);
  });

  test('从 workflow 取出的文字与 YAML 解析的一致', () {
    YamlMap job(String id) => (workflow['jobs'] as YamlMap)[id] as YamlMap;
    final YamlMap run =
        (job(kPackageJob)['steps'] as YamlList).firstWhere(
              (Object? s) => (s! as YamlMap)['name'] == 'Run package tests',
            )
            as YamlMap;
    final String script = workflowText(
      mainWorkflow,
      job: kPackageJob,
      step: 'Run package tests',
      key: 'run',
    )!;
    expect(script.trimRight(), '${run['run']}'.trimRight());
    expect(packageListScript(mainWorkflow), endsWith(script));
    final YamlMap checkout =
        (job(kExtensionJob)['steps'] as YamlList).first as YamlMap;
    expect(
      workflowText(mainWorkflow, job: kExtensionJob, key: 'sparse-checkout'),
      (checkout['with'] as YamlMap)['sparse-checkout'],
    );
  });

  setUp(() {
    // 规范路径：macOS 的临时目录是链接。
    dir = Directory(
      Directory.systemTemp
          .createTempSync('shared_jobs_')
          .resolveSymbolicLinksSync(),
    );
  });
  tearDown(() => dir.deleteSync(recursive: true));
  File file(String path) =>
      File('${dir.path}/$path')..createSync(recursive: true);

  Object written(String context, String inputs, {String by = 'owner'}) =>
      <String, Object>{
        'state': 'success',
        'context': context,
        'description': 'inputs=$inputs x',
        'creator': <String, String>{'login': by},
      };

  // 真跑 main.yml 里 [job] 的步骤 [id]。gh 换成假的：答 [statuses]，null 则失败。
  // [script] 是检出里的 ci_shard_reuse.py：null 用现在这份，'' 没有。
  Map<String, String> step(
    String job,
    String id,
    Map<String, String> env, {
    List<Object>? statuses,
    String? script,
    String group = '',
  }) {
    final YamlMap step =
        ((workflow['jobs'] as YamlMap)[job] as YamlMap)['steps'].firstWhere(
              (Object? s) => (s! as YamlMap)['id'] == id,
            )
            as YamlMap;
    final String run = '${step['run']}'
        .replaceAll(r'${{ matrix.group }}', group)
        .replaceAll(r'${{ matrix.shard }}', group);
    expect(run, isNot(contains(r'${{')));
    file('answer.json').writeAsStringSync(jsonEncode(<Object?>[statuses]));
    // PATH 里的 gh。
    file('bin/gh').writeAsStringSync(
      statuses == null
          ? '#!/bin/sh\nexit 1\n'
          : '#!/bin/sh\ncat "\$RUNNER_TEMP/answer.json"\n',
    );
    final File tool = file('tool/ci_shard_reuse.py');
    if (script == '') {
      tool.deleteSync();
    } else {
      tool.writeAsStringSync(
        script ?? File('../tool/ci_shard_reuse.py').readAsStringSync(),
      );
    }
    final File out = file('out')..writeAsStringSync('');
    final ProcessResult r = Process.runSync(
      resolveBash(),
      <String>[
        '-c',
        'chmod +x bin/gh; export PATH="\$PWD/bin:\$PATH"\nset -e\n$run',
      ],
      workingDirectory: dir.path,
      environment: <String, String>{
        for (final MapEntry<Object?, Object?> e
            in (workflow['env'] as YamlMap).entries)
          '${e.key}': '${e.value}',
        'GITHUB_OUTPUT': out.path,
        'GITHUB_REPOSITORY': 'o/r',
        'HEAD_SHA': sha,
        'RUNNER_TEMP': dir.path,
        ...env,
      },
    );
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    return <String, String>{
      for (final String l in out.readAsLinesSync())
        l.substring(0, l.indexOf('=')): l.substring(l.indexOf('=') + 1),
    };
  }

  // 上一版脚本：参数不认，退出码 2。
  const String older = 'import sys\nsys.exit(2)\n';

  group('plan', () {
    const List<String> changed = <String>['packages/fushi_x/lib/a.dart'];
    final List<Object> green = <Object>[
      written(plan.context(1), plan.inputs(changed)),
      written(packages.context(2), packages.inputs(changed)),
    ];
    Map<String, String> planned({
      List<Object>? statuses,
      String? script,
      String full = 'false',
      String fork = 'false',
      String gpu = 'false',
      String named = 'fushi_x',
    }) {
      file('pr-paths').writeAsStringSync('${changed.join('\n')}\n');
      return step(
        'plan',
        'shared',
        <String, String>{
          'FULL': full,
          'FORK': fork,
          'GPU': gpu,
          'CHANGED_PACKAGES': named,
        },
        statuses: statuses,
        script: script,
      );
    }

    List<String> left(Map<String, String> out, String job) => <String>[
      for (final Object? p in jsonDecode(out['${job}_left']!) as List<Object?>)
        '$p',
    ];

    test('已绿的份不进矩阵', () {
      final Map<String, String> out = planned(statuses: green);
      expect(left(out, 'affected'), <String>[...plan.parts]..removeAt(1));
      expect(out['affected_inputs'], plan.inputs(changed));
      expect(out['affected_total'], '${plan.total}');
      expect(left(out, 'package'), <String>['largest', 'second']);
      expect(out['package_inputs'], packages.inputs(changed));
    });

    test('一份都不漏：没有绿、问不到、旧脚本、报错、fork、全量、对不上时整批都在', () {
      for (final Map<String, String> out in <Map<String, String>>[
        planned(statuses: <Object>[]),
        planned(),
        planned(statuses: green, script: ''),
        planned(statuses: green, script: older),
        planned(statuses: green, fork: 'true'),
        planned(statuses: green, fork: ''),
        planned(statuses: green, full: 'true'),
        planned(
          statuses: <Object>[
            written(plan.context(1), '0' * 16),
            written(packages.context(2), '0' * 16),
            written(
              packages.context(1),
              packages.inputs(changed),
              by: 'github-actions[bot]',
            ),
          ],
        ),
      ]) {
        expect(left(out, 'affected'), plan.parts);
        expect(left(out, 'package'), packages.parts);
        expect(out['affected_total'], '${plan.total}');
      }
    });

    test('要跑 GPU 时只有 affected-tests 不去片；选的包不同，包测试不去组', () {
      final Map<String, String> gpu = planned(statuses: green, gpu: 'true');
      expect(left(gpu, 'affected'), plan.parts);
      expect(left(gpu, 'package'), hasLength(2));
      final Map<String, String> all = planned(statuses: green, named: '');
      expect(left(all, 'affected'), hasLength(plan.total - 1));
      expect(left(all, 'package'), packages.parts);
    });
  });

  test('包测试等到机器后再查一次：只有对得上的绿才停', () {
    final String inputs = packages.inputs(<String>['a']);
    final List<Object> green = <Object>[written(packages.context(1), inputs)];
    String? run(
      List<Object>? statuses, {
      String part = 'second',
      String? asked,
      String? script,
    }) => step(
      kPackageJob,
      'reuse',
      <String, String>{'INPUTS': asked ?? inputs},
      statuses: statuses,
      script: script,
      group: part,
    )['run'];
    expect(run(green), 'false');
    expect(run(green, part: 'rest'), 'true');
    expect(run(<Object>[]), 'true');
    expect(run(null), 'true');
    expect(run(green, asked: '0' * 16), 'true');
    // fork 与全量：plan 没给摘要。
    expect(run(green, asked: ''), 'true');
    expect(run(green, script: ''), 'true');
    expect(run(green, script: older), 'true');
  });

  // 与 actions/checkout 的非 cone 稀疏检出一样写清单。
  void repo() {
    file('tools/browser-extension/a.js').writeAsStringSync('a\n');
    file('tools/popup/é.js').writeAsStringSync('e\n');
    file('fushi/lib/x.dart').writeAsStringSync('x\n');
    file('fushi/pubspec.yaml').writeAsStringSync('x\n');
    git(<String>['init', '-q']);
    git(<String>['add', '-A']);
    final String patterns = workflowText(
      mainWorkflow,
      job: kExtensionJob,
      key: 'sparse-checkout',
    )!;
    file(
      '.git/info/sparse-checkout',
    ).writeAsStringSync('\n${patterns.trimRight()}\n');
  }

  test('扩展检查：检出的文件与内容都没变才停；fork 根本不查', () {
    repo();
    final Directory scratch = Directory('${dir.path}/scratch')..createSync();
    final String files = extensionFiles(dir.path, mainWorkflow, scratch);
    expect(const LineSplitter().convert(files), hasLength(3));
    expect(files, isNot(contains('pubspec')));
    final String inputs = extension.inputs(const LineSplitter().convert(files));
    final List<Object> green = <Object>[written(extension.context(0), inputs)];
    String? run(List<Object>? statuses, {String? script}) => step(
      kExtensionJob,
      'reuse',
      const <String, String>{'FLAGS': ''},
      statuses: statuses,
      script: script,
    )['run'];
    expect(run(green), 'false');
    expect(run(<Object>[]), 'true');
    expect(run(null), 'true');
    expect(run(green, script: ''), 'true');
    expect(run(green, script: older), 'true');
    // 清单外的文件变了不要紧，清单内的变了（base 上动过）就对不上。
    file('fushi/pubspec.yaml').writeAsStringSync('y\n');
    git(<String>['add', 'fushi']);
    expect(run(green), 'false');
    file('fushi/lib/x.dart').writeAsStringSync('y\n');
    git(<String>['add', 'fushi']);
    expect(run(green), 'true');

    final List<YamlMap> steps =
        (((workflow['jobs'] as YamlMap)[kExtensionJob] as YamlMap)['steps']
                as YamlList)
            .cast<YamlMap>();
    expect(
      steps.singleWhere((YamlMap s) => s['id'] == 'reuse')['if'],
      contains('github.event.pull_request.head.repo.fork != true'),
    );
    // 没查（fork）时没有输出，检查照跑。
    for (final YamlMap s in steps.where((YamlMap s) => s['run'] != null)) {
      if (s['id'] == 'reuse') continue;
      expect(s['if'], contains("steps.reuse.outputs.run != 'false'"));
    }
  });

  test('包测试那一步只列不测：三组合起来每个包恰好一次，按读者只列那几份', () {
    file('fushi/tool/ci_package_selection.py').writeAsStringSync(
      File('tool/ci_package_selection.py').readAsStringSync(),
    );
    file('fushi/tool/ci_package_selection_test.py');
    file('fushi/tool/update_video/storyboard_test.py');
    const Map<String, int> sizes = <String, int>{
      'big': 3,
      'mid': 2,
      'one': 1,
      'two': 1,
      'vendored': 9,
    };
    sizes.forEach((String name, int n) {
      for (int i = 0; i < n; i++) {
        file(
          'packages/$name/test/${i}_test.dart',
        ).writeAsStringSync(name == 'big' && i == 1 ? "'../one/x'" : '');
      }
    });
    file('.dart_tool/package_graph.json').writeAsStringSync(
      jsonEncode(<String, Object>{
        'roots': <String>['big', 'mid', 'one', 'two'],
        'packages': <Object>[
          for (final String n in <String>['big', 'mid', 'one', 'two'])
            <String, Object>{
              'name': n,
              'dependencies': n == 'two' ? <String>['one'] : <String>[],
            },
        ],
      }),
    );
    // PATH 里的 dart：跳过名单，别的一律不许跑（那就是真测了）。
    file('bin/dart').writeAsStringSync(
      '#!/bin/sh\n'
      'case "\$1" in *ci_skipped_packages.dart) echo vendored;; *) exit 9;; esac\n',
    );
    git(<String>['init', '-q']);
    git(<String>['add', '-A']);
    git(<String>[
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@t',
      'commit',
      '-q',
      '-m',
      'x',
    ]);
    List<String> listed(String group, String changed) {
      final File list = file('list')..writeAsStringSync('');
      final ProcessResult r = Process.runSync(
        resolveBash(),
        <String>[
          '-c',
          'chmod +x bin/dart; export PATH="\$PWD/bin:\$PATH"\n'
              '${packageListScript(mainWorkflow)}',
        ],
        workingDirectory: dir.path,
        environment: <String, String>{
          'PACKAGE_GROUP': group,
          'CHANGED_PACKAGES': changed,
          kPackageListEnv: 'list',
        },
      );
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      return list.readAsLinesSync().map((String l) => l.trim()).toList();
    }

    expect(listed('largest', ''), <String>['big']);
    expect(listed('second', ''), <String>['mid']);
    expect(listed('rest', ''), <String>['one', 'two']);
    expect(listed('rest', 'one'), <String>['one', 'two']);
    expect(listed('largest', 'one'), <String>['big test/1_test.dart']);
    expect(listed('second', 'one'), isEmpty);
  });

  test('改了哪些包与 plan 同判', () {
    final List<RegExp> every = <RegExp>[RegExp('^native/'), RegExp('^tool/')];
    String? of(List<String> changed) => hostedChangedPackages(changed, every);
    expect(of(<String>['fushi/lib/a.dart']), isNull);
    expect(
      of(<String>['packages/b/lib/a.dart', 'packages/a/x', 'packages/b/y']),
      'a b',
    );
    expect(of(<String>['packages/a/x', 'tool/x']), '');
    expect(of(<String>['packages/README.md']), '');
    expect(of(<String>['packages/A/x']), '');
    expect(hostedChangedPackages(<String>['a'], <RegExp?>[null]), '');
  });

  test('输入摘要与 tool/ci_shard_reuse.py 一致', () {
    // tool/ci_shard_reuse_test.py 里是同一行。
    expect(
      const SharedJob(
        'x',
        parts: <String>['x', '1'],
        checks: <String>[],
        flags: '--gate=0 --list',
      ).inputs(<String>['fushi/lib/é.dart', 'a b.dart', '\u{1f600}', '\uff21']),
      '8bac87cafe0d1872',
    );
  });

  test('写出去的状态，托管那边认；换了改动清单、提交里的片数就不认', () {
    const List<String> changed = <String>['fushi/lib/a.dart', '', 'x y.dart'];
    final String inputs = plan.inputs(changed);
    final List<String> command = plan.statusCommand(
      repo: 'o/r',
      sha: sha,
      index: 2,
      inputs: inputs,
      detail: 'cloud ${'long ' * 60}',
    );
    String field(String name) => command
        .singleWhere((String a) => a.startsWith('$name='))
        .substring(name.length + 1);
    expect(field('state'), 'success');
    expect(field('description').length, lessThanOrEqualTo(kUnitDescriptionMax));
    final Map<String, Object?> written = <String, Object?>{
      'id': 1,
      'state': 'success',
      'context': field('context'),
      'description': field('description'),
      'creator': <String, String>{'login': 'owner'},
    };
    final ProcessResult r = Process.runSync(
      'python3',
      <String>[
        '-c',
        'import json, sys\n'
            'import ci_shard_reuse as r\n'
            'parts, flags, changed, statuses = json.loads(sys.argv[1])\n'
            'd = r.inputs_digest(parts, flags, changed)\n'
            'j = "affected-tests"\n'
            'print(json.dumps([d, sorted(r.done(statuses, j, ${plan.total}, d)), '
            'sorted(r.done(statuses, j, ${plan.total + 1}, d)), '
            'sorted(r.done(statuses, j, ${plan.total}, "0" * 16))]))\n',
        jsonEncode(<Object>[
          plan.parts,
          plan.flags,
          changed,
          <Object>[written],
        ]),
      ],
      environment: <String, String>{'PYTHONPATH': '../tool'},
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(jsonDecode('${r.stdout}'), <Object>[
      inputs,
      <int>[2],
      <int>[],
      <int>[],
    ]);
    final CommitStatus s = CommitStatus.fromJson(written);
    expect(plan.green(<CommitStatus>[s], 2, inputs), isTrue);
    expect(plan.green(<CommitStatus>[s], 1, inputs), isFalse);
    expect(plan.green(<CommitStatus>[s], 2, '0' * 16), isFalse);
  });

  test('只领还在等机器的片；别的提交、别的应用、别的片数不算', () {
    final List<Map<String, dynamic>> checks = <Map<String, dynamic>>[
      row(shard(0), 'in_progress'),
      row(shard(1), 'queued'),
      row(shard(2), 'queued'),
      row(shard(2), 'completed', conclusion: 'success'),
      row(shard(3), 'queued', head: 'b' * 40),
      row(shard(4), 'queued', app: 'other'),
      row('affected-tests (5/99)', 'queued'),
      row('unit-tests (3/${plan.total})', 'queued'),
    ];
    expect(plan.candidates(checks, sha), <int>{1});
    expect(plan.begun(checks, sha), <int>{0, 2});
  });

  test('扩展检查不等测试库：只看它自己是不是还在等机器', () {
    final Map<String, dynamic> library = row('host-test-libs', 'queued');
    expect(extension.candidates(<Map<String, dynamic>>[library], sha), isEmpty);
    expect(
      extension.candidates(<Map<String, dynamic>>[
        library,
        row('browser-extension', 'queued'),
      ], sha),
      <int>{0},
    );
    expect(
      packages.candidates(<Map<String, dynamic>>[
        row('package-tests (rest)', 'queued'),
        row('package-tests (second)', 'in_progress'),
      ], sha),
      <int>{2},
    );
  });

  test('测试库还在排队时分片还没建，整批都可以先跑；主机库开跑就不猜了', () {
    expect(
      plan.candidates(<Map<String, dynamic>>[
        row('plan', 'completed', conclusion: 'success'),
        row('host-test-libs (all)', 'queued'),
        row('host-test-libs', 'queued'),
      ], sha),
      <int>{for (int i = 0; i < plan.total; i++) i},
    );
    expect(
      plan.candidates(<Map<String, dynamic>>[
        row('host-test-libs', 'in_progress'),
      ], sha),
      isEmpty,
    );
  });

  test('托管那边跑全量的 PR 走单元，不走快门分片', () {
    const List<String> none = <String>[];
    const List<String> one = <String>['native/x/src/lib.rs'];
    expect(
      hostedUnitsReason(baseRef: 'develop', labels: none, changed: one),
      isNull,
    );
    expect(
      hostedUnitsReason(baseRef: 'main', labels: none, changed: one),
      isNotNull,
    );
    expect(
      hostedUnitsReason(
        baseRef: 'develop',
        labels: const <String>['full-ci'],
        changed: one,
      ),
      isNotNull,
    );
    expect(
      hostedUnitsReason(baseRef: 'develop', labels: none, changed: none),
      isNotNull,
    );
  });
}
