// Contract of tool/test_flow/cloud_credit.dart: a unit a cloud machine ran
// counts as the hosted shard's result only when its event logs show that every
// test ran to its end and well, but for what GitHub's own shard skips too.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/local_gate.dart'
    show gateChildEnvironment, gateCloudEnvironment;
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_policy.dart' show schedRemoteCandidates;
import '../../tool/test_flow/cloud_credit.dart';
import '../../tool/test_flow/dist_plan.dart' show DistPlatform;

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('cloud_credit'));
  tearDown(() => dir.deleteSync(recursive: true));

  const String suite = 'test/a_test.dart';
  Map<String, Object?> testDone({
    String result = 'success',
    bool skipped = false,
  }) => <String, Object?>{
    'type': 'testDone',
    'testID': 1,
    'result': result,
    'skipped': skipped,
    'hidden': false,
  };
  const Map<String, Object?> runDone = <String, Object?>{
    'type': 'done',
    'success': true,
  };

  void batch(
    List<Map<String, Object?>> tail, {
    String node = 'cloud-1',
    String outcome = 'ok',
    List<String> paths = const <String>[suite],
  }) {
    File('${dir.path}/batches.jsonl').writeAsStringSync(
      '${jsonEncode(<String, Object?>{'batch': 1, 'node': node, 'purpose': 'first', 'paths': paths, 'exitCode': 0, 'outcome': outcome})}\n',
    );
    File('${dir.path}/batch-1.$node.jsonl').writeAsStringSync(
      <Map<String, Object?>>[
        <String, Object?>{'type': 'start'},
        <String, Object?>{
          'type': 'suite',
          'suite': <String, Object?>{'id': 0, 'path': '/w/fushi/$suite'},
        },
        <String, Object?>{
          'type': 'testStart',
          'test': <String, Object?>{'id': 1, 'suiteID': 0, 'name': 'needs X'},
        },
        ...tail,
      ].map(jsonEncode).join('\n'),
    );
  }

  CloudCredit credit([Map<String, Set<String>>? hosted]) =>
      cloudCredit(dir, skippedByHosted: hosted);

  test('each provider shares its own measurements and checks every suite', () {
    for (final SchedCloudProvider provider in SchedCloudProvider.values) {
      final String node = provider.nodeName(16);
      expect(SchedCloudProvider.ofNode(node), provider);
      expect(schedMeasuredAs(node), provider.prefix);
      batch([testDone(), runDone], node: node);
      expect(credit().ran, isTrue);
      expect(credit().why, isEmpty);
      expect(cloudUnproven(dir, skippedByHosted: null).used, isTrue);
      batch([testDone(skipped: true), runDone], node: node);
      expect(credit().why.single, contains('was skipped'));
      expect(cloudUnproven(dir, skippedByHosted: null).why.keys, [suite]);
      batch([testDone()], node: node);
      expect(credit().why.single, contains('cut off'));
      File('${dir.path}/batch-1.$node.jsonl').deleteSync();
      expect(credit().why.single, contains('no event log'));
      expect(cloudUnproven(dir, skippedByHosted: null).why.keys, [suite]);
      expect(cloudAnalyzeUnproven(node, 0, ''), isNotNull);
      expect(cloudAnalyzeUnproven(node, 1, 'No issues found!'), isNotNull);
      expect(cloudAnalyzeUnproven(node, 0, 'No issues found!'), isNull);
    }
    for (final String other in [
      'codex',
      'codex-0',
      'codex-01',
      'cloud-1-old',
      'ssh-codex-1',
    ]) {
      expect(SchedCloudProvider.ofNode(other), isNull);
      expect(schedMeasuredAs(other), other);
    }
  });

  test('old gates only authorize Claude and new gates opt in per provider', () {
    const String claude = 'cloud-1';
    const String codex = 'codex-1';
    final List<SchedNode> nodes = [
      for (final String name in [claude, codex])
        SchedNode(
          name: name,
          platform: DistPlatform.linux,
          capabilities: const {},
          slots: 1,
          cloud: true,
          flutterVersion: '1.0.0',
        ),
    ];
    Set<String> candidates(String purpose) => schedRemoteCandidates(
      SchedJob(
        id: 'j',
        session: 's',
        kind: SchedJobKind.test,
        submittedUs: 0,
        pending: const [SchedUnit(id: 0, path: suite, weightMs: 1)],
        memMb: 100,
        capMb: 100,
        flutterVersion: '1.0.0',
        remoteAllowed: true,
        cloudProviders: schedCloudProviders(purpose),
      ),
      nodes,
    );

    expect(candidates(schedPurpose('dist_test', const {})), {claude, codex});
    expect(candidates(schedPurpose('dist_test', {kSchedPriorityEnv: 'gate'})), {
      claude,
    });
    for (final bool assist in [false, true]) {
      final String base = assist ? kSchedAssistPurpose : 'dist_test';
      expect(candidates('$base +cloud'), {claude});
      expect(
        candidates(schedPurpose(base, gateChildEnvironment(null))),
        isEmpty,
      );
      for (final Set<String> allowed in <Set<String>>[
        {},
        {claude},
        {codex},
        {claude, codex},
      ]) {
        final Map<String, String> env = gateChildEnvironment(
          gateCloudEnvironment(assist, allowed),
        );
        final String purpose = schedPurpose(base, env);
        expect(schedAssists(purpose), assist);
        expect(candidates(purpose), allowed);
        // A pre-Codex client won't see the opt-in.
        env.remove(kSchedGateCodexEnv);
        env[kSchedPriorityEnv] = 'normal';
        expect(
          candidates(schedPurpose(base, env)),
          allowed.intersection({claude}),
        );
      }
    }
  });

  test('everything ran and passed: it counts', () {
    batch(<Map<String, Object?>>[testDone(), runDone]);
    expect(credit().ran, isTrue);
    expect(credit().why, isEmpty);
  });

  test('a skipped test counts only when GitHub skips that very test', () {
    batch(<Map<String, Object?>>[testDone(skipped: true), runDone]);
    expect(credit().why.single, contains('"needs X" was skipped'));
    expect(credit(const <String, Set<String>>{}).why, hasLength(1));
    expect(
      credit(const <String, Set<String>>{
        suite: <String>{'another'},
      }).why,
      hasLength(1),
    );
    expect(
      credit(const <String, Set<String>>{
        suite: <String>{'needs X'},
      }).why,
      isEmpty,
    );
  });

  test(
    'cut off, failed, never ended, a suite missing, no log: not counted',
    () {
      batch(<Map<String, Object?>>[testDone()]);
      expect(credit().why.single, contains('cut off'));
      batch(<Map<String, Object?>>[testDone(result: 'error'), runDone]);
      expect(credit().why.single, contains('ended as error'));
      batch(<Map<String, Object?>>[runDone]);
      expect(credit().why, contains(contains('never ended')));
      batch(
        <Map<String, Object?>>[testDone(), runDone],
        paths: <String>[suite, 'test/b_test.dart'],
      );
      expect(credit().why.single, contains('test/b_test.dart: not in'));
      File('${dir.path}/batch-1.cloud-1.jsonl').deleteSync();
      expect(credit().why.single, contains('no event log'));
      File('${dir.path}/batches.jsonl').deleteSync();
      expect(credit().why, isNotEmpty);
    },
  );

  group('合并门：云端只能报绿，证不了的单独列出来重跑', () {
    void run(List<(String, String, String, List<Map<String, Object?>>)> list) {
      final StringBuffer journal = StringBuffer();
      for (int i = 0; i < list.length; i++) {
        final (String node, String outcome, String purpose, events) = list[i];
        journal.writeln(
          jsonEncode(<String, Object?>{
            'batch': i,
            'node': node,
            'purpose': purpose,
            'paths': <String>[suite, 'test/b_test.dart'],
            'exitCode': outcome == 'ok' ? 0 : 1,
            'outcome': outcome,
          }),
        );
        File('${dir.path}/batch-$i.$node.jsonl').writeAsStringSync(
          <Map<String, Object?>>[
            <String, Object?>{'type': 'start'},
            for (final (int id, String path) in <(int, String)>[
              (0, suite),
              (1, 'test/b_test.dart'),
            ]) ...<Map<String, Object?>>[
              <String, Object?>{
                'type': 'suite',
                'suite': <String, Object?>{'id': id, 'path': '/w/fushi/$path'},
              },
              <String, Object?>{
                'type': 'testStart',
                'test': <String, Object?>{'id': id, 'suiteID': id, 'name': 't'},
              },
            ],
            ...events,
          ].map(jsonEncode).join('\n'),
        );
      }
      File('${dir.path}/batches.jsonl').writeAsStringSync('$journal');
    }

    Map<String, Object?> ends(
      int id, {
      String result = 'success',
      bool skipped = false,
    }) => <String, Object?>{
      'type': 'testDone',
      'testID': id,
      'result': result,
      'skipped': skipped,
      'hidden': false,
    };
    Map<String, Object?> done({bool success = true}) => <String, Object?>{
      'type': 'done',
      'success': success,
    };
    CloudUnproven read() => cloudUnproven(dir, skippedByHosted: null);

    test('全过：没有要重跑的', () {
      run([
        ('cloud-1', 'ok', 'first', [ends(0), ends(1), done()]),
      ]);
      expect(read().used, isTrue);
      expect(read().ran, isTrue);
      expect(read().why, isEmpty);
    });

    test('红的一批里只重跑红的和跳过的，过了的算数', () {
      run([
        (
          'cloud-1',
          'failed',
          'first',
          [ends(0, result: 'failure'), ends(1), done(success: false)],
        ),
      ]);
      expect(read().why.keys, <String>[suite]);
      run([
        ('cloud-1', 'ok', 'first', [ends(0), ends(1, skipped: true), done()]),
      ]);
      expect(read().why.keys, <String>['test/b_test.dart']);
    });

    test('日志没到结尾或没有日志：整批重跑', () {
      run([
        ('cloud-1', 'ok', 'first', [ends(0), ends(1)]),
      ]);
      expect(read().why, hasLength(2));
      File('${dir.path}/batch-0.cloud-1.jsonl').deleteSync();
      expect(read().why, hasLength(2));
    });

    test('别的机器后来的绿洗不掉云端的红、跳过；复核不算，没跑成的只记下用过云端', () {
      const List<Map<String, Object?>> none = <Map<String, Object?>>[];
      // One file on two platforms: the journal has it twice.
      run([
        (
          'cloud-1',
          'failed',
          'first',
          [ends(0, result: 'failure'), ends(1), done(success: false)],
        ),
        ('mac', 'ok', 'first', [ends(0), ends(1), done()]),
        ('cloud-2', 'ok', 'first', [ends(0), ends(1), done()]),
      ]);
      expect(read().why.keys, <String>[suite]);
      run([
        ('cloud-1', 'ok', 'first', [ends(0, skipped: true), ends(1), done()]),
        ('mac', 'ok', 'first', [ends(0), ends(1), done()]),
      ]);
      expect(read().why.keys, <String>[suite]);
      run([('cloud-1', 'infra', 'first', none), ('mac', 'ok', 'retry', none)]);
      expect(read().ran, isFalse);
      expect(read().why, isEmpty);
      run([
        ('cloud-1', 'failed', 'first', none),
        ('local', 'ok', 'rerun', none),
      ]);
      expect(read().why, hasLength(2));
      run([('cloud-1', 'infra', 'first', none)]);
      expect(read().used, isTrue);
      expect(read().ran, isFalse);
      run([('mac', 'failed', 'first', none)]);
      expect(read().used, isFalse);
      expect(read().why, isEmpty);
    });

    test('日志里结束了一条没见过开头的测试：这批一个都不算', () {
      run([
        ('cloud-1', 'failed', 'first', [ends(0), ends(1), ends(9), done()]),
      ]);
      expect(read().why, hasLength(2));
    });

    test('记录有一行读不了：记下来，由合并门全部重跑', () {
      run([
        ('cloud-1', 'ok', 'first', [ends(0), ends(1), done()]),
      ]);
      expect(read().unreadable, isFalse);
      File(
        '${dir.path}/batches.jsonl',
      ).writeAsStringSync('{"batch": 1, "node": "clo');
      expect(read().used, isTrue);
      expect(read().unreadable, isTrue);
    });

    test('analyze：云端要有分析器自己的「没有问题」，红或被内存杀掉都重跑', () {
      const String clean = 'No issues found! (ran in 300s)\n';
      expect(cloudAnalyzeUnproven('cloud-1', 0, clean), isNull);
      expect(cloudAnalyzeUnproven('cloud-1', 0, ''), isNotNull);
      expect(cloudAnalyzeUnproven('cloud-1', 1, '2 issues found.'), isNotNull);
      expect(cloudAnalyzeUnproven('cloud-1', 247, ''), isNotNull);
      expect(cloudAnalyzeUnproven('local', 1, '2 issues found.'), isNull);
      expect(cloudAnalyzeUnproven('wight-mac', 1, ''), isNull);
    });
  });

  group('发包分片：谁跑的都要看原始日志，有一处不对就不算', () {
    ({Set<String> passed, int ran, List<String> why}) proof([
      Map<String, Set<String>>? hosted,
    ]) => provenGreen(
      dir,
      nodes: const <String>{'cloud-1', 'self-linux'},
      skippedByHosted: hosted,
    );
    void refused(String why) {
      expect(proof().why.join(), contains(why));
      expect(proof().passed, isEmpty);
    }

    test('绿的算，自己的 Linux 机器也一样要有日志', () {
      for (final String node in <String>['cloud-1', 'self-linux']) {
        batch(<Map<String, Object?>>[testDone(), runDone], node: node);
        expect(proof().why, isEmpty);
        expect(proof().passed, <String>{suite});
        expect(proof().ran, 1);
        batch(<Map<String, Object?>>[testDone()], node: node);
        refused('cut off');
        File('${dir.path}/batch-1.$node.jsonl').deleteSync();
        refused('no event log');
      }
    });

    test('别的机器、红过一次、重跑才绿、什么都没跑、记录读不了：不算', () {
      batch(<Map<String, Object?>>[testDone(), runDone], node: 'local');
      refused('local');
      batch(<Map<String, Object?>>[testDone(), runDone], outcome: 'failed');
      refused('red on');
      final File journal = File('${dir.path}/batches.jsonl');
      batch(<Map<String, Object?>>[testDone(), runDone]);
      final String green = journal.readAsStringSync();
      for (final String more in <String>[
        green.replaceFirst('"ok"', '"failed"'),
        green.replaceFirst('"first"', '"rerun"'),
        '{"batch": 2, "nod',
      ]) {
        journal.writeAsStringSync('$green$more');
        expect(proof().why, isNotEmpty, reason: more);
      }
      journal.writeAsStringSync(green.replaceFirst('"ok"', '"infra"'));
      refused('nothing ran');
      journal.deleteSync();
      refused('nothing ran');
    });

    test('跳过的只认 GitHub 自己也跳过的那几条，跳过的不计进执行数', () {
      batch(<Map<String, Object?>>[testDone(skipped: true), runDone]);
      refused('was skipped');
      final ({Set<String> passed, int ran, List<String> why}) known = proof(
        const <String, Set<String>>{
          suite: <String>{'needs X'},
        },
      );
      expect(known.passed, <String>{suite});
      expect(known.ran, 0);
    });
  });

  test('other machines are not judged here, nor a batch that ran again', () {
    batch(<Map<String, Object?>>[testDone(skipped: true)], node: 'local');
    expect(credit().ran, isFalse);
    expect(credit().why, isEmpty);
    batch(<Map<String, Object?>>[], outcome: 'infra');
    expect(credit().ran, isFalse);
    expect(credit().why, isEmpty);
  });
}
