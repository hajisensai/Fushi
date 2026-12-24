// Contract of tool/test_flow/cloud_credit.dart: a unit a cloud machine ran
// counts as the hosted shard's result only when its event logs show that every
// test ran to its end and well, but for what GitHub's own shard skips too.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/cloud_credit.dart';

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

  test('other machines are not judged here, nor a batch that ran again', () {
    batch(<Map<String, Object?>>[testDone(skipped: true)], node: 'local');
    expect(credit().ran, isFalse);
    expect(credit().why, isEmpty);
    batch(<Map<String, Object?>>[], outcome: 'infra');
    expect(credit().ran, isFalse);
    expect(credit().why, isEmpty);
  });
}
