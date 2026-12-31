// PR 快门分片由自己的机器代跑：主人这边写的状态，托管那边认不认（affected_status.dart
// 与 tool/ci_shard_reuse.py），以及哪些片值得领。
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../tool/local_gate.dart';
import '../../tool/test_flow/affected_status.dart';
import '../../tool/test_flow/unit_status.dart';
import '../helpers/workflow_yaml.dart';

void main() {
  final String sha = 'a' * 40;
  final AffectedPlan plan = AffectedPlan.parse(
    File('../.github/workflows/main.yml').readAsStringSync(),
  )!;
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
      containsAll(<String>['--skip-analyze', '--app-tests-only']),
    );
    expect(AffectedPlan.parse('jobs:\n  affected-tests:\n'), isNull);
  });

  // 真跑 main.yml plan 的那一步。gh 换成假的：答 [statuses]，null 则失败。
  Map<String, String> planned({
    required bool gpu,
    required bool script,
    List<Object>? statuses,
  }) {
    final YamlMap workflow = workflowYaml('main.yml');
    final YamlMap step =
        ((workflow['jobs'] as YamlMap)['plan'] as YamlMap)['steps'].firstWhere(
              (Object? s) => (s! as YamlMap)['id'] == 'affected',
            )
            as YamlMap;
    final Directory dir = Directory.systemTemp.createTempSync('affected_plan_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File file(String path) =>
        File('${dir.path}/$path')..createSync(recursive: true);
    file('pr-paths').writeAsStringSync('fushi/lib/a.dart\n');
    file('answer.json').writeAsStringSync(jsonEncode(<Object?>[statuses]));
    // PATH 里的 gh。
    file('bin/gh').writeAsStringSync(
      statuses == null
          ? '#!/bin/sh\nexit 1\n'
          : '#!/bin/sh\ncat "\$RUNNER_TEMP/answer.json"\n',
    );
    if (script) {
      File(
        '../tool/ci_shard_reuse.py',
      ).copySync(file('tool/ci_shard_reuse.py').path);
    }
    final ProcessResult r = Process.runSync(
      'bash',
      <String>[
        '-c',
        'chmod +x bin/gh; export PATH="\$PWD/bin:\$PATH"\n${step['run']}',
      ],
      workingDirectory: dir.path,
      environment: <String, String>{
        'AFFECTED_SHARDS': '${(workflow['env'] as YamlMap)['AFFECTED_SHARDS']}',
        'FLAGS': '${(workflow['env'] as YamlMap)['AFFECTED_FLAGS']}',
        'GPU': '$gpu',
        'GITHUB_OUTPUT': file('out').path,
        'GITHUB_REPOSITORY': 'o/r',
        'HEAD_SHA': sha,
        'RUNNER_TEMP': dir.path,
      },
    );
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    return <String, String>{
      for (final String l in file('out').readAsLinesSync())
        l.substring(0, l.indexOf('=')): l.substring(l.indexOf('=') + 1),
    };
  }

  test('plan 一片都不漏：没有可认的绿、问不到、旧提交、要跑 GPU 时整批都在', () {
    final List<int> all = <int>[for (int i = 0; i < plan.total; i++) i];
    final Object green = <String, Object>{
      'state': 'success',
      'context': plan.context(1),
      'description': 'inputs=${plan.inputs(<String>['fushi/lib/a.dart'])} x',
      'creator': <String, String>{'login': 'owner'},
    };
    for (final Map<String, String> out in <Map<String, String>>[
      planned(gpu: false, script: true, statuses: <Object>[]),
      planned(gpu: false, script: true),
      planned(gpu: false, script: false, statuses: <Object>[green]),
      planned(gpu: true, script: true, statuses: <Object>[green]),
    ]) {
      expect(jsonDecode(out['shards']!), all);
      expect(out['total'], '${plan.total}');
    }
    expect(
      jsonDecode(
        planned(gpu: false, script: true, statuses: <Object>[green])['shards']!,
      ),
      <int>[...all]..remove(1),
    );
  });

  test('输入摘要与 tool/ci_shard_reuse.py 一致', () {
    // tool/ci_shard_reuse_test.py 里是同一行。
    expect(
      const AffectedPlan(
        1,
        <String>['--gate=0', '--list'],
      ).inputs(<String>['fushi/lib/é.dart', 'a b.dart', '\u{1f600}', '\uff21']),
      'db1041c61af0e2e1',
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
            'flags, changed, statuses = json.loads(sys.argv[1])\n'
            'd = r.inputs_digest(flags, changed)\n'
            'print(json.dumps([d, sorted(r.done(statuses, ${plan.total}, d)), '
            'sorted(r.done(statuses, ${plan.total + 1}, d)), '
            'sorted(r.done(statuses, ${plan.total}, "0" * 16))]))\n',
        jsonEncode(<Object>[
          plan.flags.join(' '),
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
    expect(affectedCandidates(plan, checks, sha), <int>{1});
    expect(plan.begun(checks, sha), <int>{0, 2});
  });

  test('测试库还在排队时分片还没建，整批都可以先跑；主机库开跑就不猜了', () {
    expect(
      affectedCandidates(plan, <Map<String, dynamic>>[
        row('plan', 'completed', conclusion: 'success'),
        row('host-test-libs (all)', 'queued'),
        row('host-test-libs', 'queued'),
      ], sha),
      <int>{for (int i = 0; i < plan.total; i++) i},
    );
    expect(
      affectedCandidates(plan, <Map<String, dynamic>>[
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
