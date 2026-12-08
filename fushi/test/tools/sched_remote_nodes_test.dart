// The quarantine kept in a remote node's machine record
// (tool/sched/sched_remote_nodes.dart, BUG-5975): what puts a node in, how
// long it rests, its single trial batch, and what lifts it.
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_remote_nodes.dart';

const int _min = 60 * 1000000;

void main() {
  test('three infra failures in a row from two jobs quarantine the node; '
      'from one job they do not (one job\'s broken suites are not the '
      'node\'s)', () {
    final SchedRemoteNodeState one = SchedRemoteNodeState();
    for (int i = 0; i < 5; i++) {
      expect(one.noteInfra('other: hang', job: 'j1', nowUs: 0), isFalse);
    }
    expect(one.quarantineAt(0), isNull);
    expect(one.infraStreak, 5);

    final SchedRemoteNodeState s = SchedRemoteNodeState();
    expect(s.noteInfra('prepare: no Python 3', job: 'j1', nowUs: 0), isFalse);
    expect(s.noteInfra('prepare: no Python 3', job: 'j1', nowUs: 0), isFalse);
    expect(s.noteInfra('prepare: no Python 3', job: 'j2', nowUs: 0), isTrue);
    final SchedQuarantine q = s.quarantineAt(1)!;
    expect(q.state, SchedQuarantineState.resting);
    expect(q.closed, isTrue);
    expect(q.why, contains('quarantined after 3 infra failure(s) in a row'));
    expect(q.why, contains('no Python 3'));
    expect(s.quarantineUntilUs, kSchedQuarantineFor.inMicroseconds);
  });

  test('a machine failure quarantines at once', () {
    final SchedRemoteNodeState s = SchedRemoteNodeState();
    expect(
      s.noteInfra('machine: errno = 448', job: 'j', nowUs: 0, machine: true),
      isTrue,
    );
    expect(s.quarantineAt(0)?.state, SchedQuarantineState.resting);
  });

  test('after the rest one trial batch may go, for one scheduler only; a '
      'failure while quarantined doubles the rest up to the cap; a verdict '
      'lifts it all', () {
    final SchedRemoteNodeState s = SchedRemoteNodeState();
    for (final String j in <String>['a', 'b', 'c']) {
      s.noteInfra('prepare: cmake', job: j, nowUs: 0);
    }
    final int end = s.quarantineUntilUs;
    expect(s.claimTrial('x', nowUs: end - 1), isFalse, reason: 'resting');
    expect(s.quarantineAt(end)?.state, SchedQuarantineState.trialOpen);
    expect(s.quarantineAt(end)?.closed, isFalse);
    expect(s.claimTrial('x', nowUs: end), isTrue);
    expect(s.claimTrial('y', nowUs: end), isFalse, reason: 'one trial out');
    expect(s.quarantineAt(end)?.state, SchedQuarantineState.trialOut);
    // Released by someone else: no effect; by its holder: open again.
    s.releaseTrial('y');
    expect(s.trialBy, 'x');
    s.releaseTrial('x');
    expect(s.quarantineAt(end)?.state, SchedQuarantineState.trialOpen);
    expect(s.claimTrial('x', nowUs: end), isTrue);
    // The trial failed: twice the rest.
    expect(s.noteInfra('prepare: cmake', job: 'd', nowUs: end), isTrue);
    expect(s.quarantineLevel, 2);
    expect(s.quarantineUntilUs - end, 2 * kSchedQuarantineFor.inMicroseconds);
    expect(s.trialBy, isNull);
    expect(s.noteVerdict(), isTrue);
    expect(s.quarantineAt(end), isNull);
    expect((s.infraStreak, s.quarantineLevel), (0, 0));
    expect(s.infraJobs, isEmpty);
    expect(s.noteVerdict(), isFalse, reason: 'nothing left to lift');
  });

  test('a trial whose scheduler never reports back stops holding the node '
      'after kSchedQuarantineTrialFor', () {
    final SchedRemoteNodeState s = SchedRemoteNodeState();
    s.noteInfra('machine', job: 'a', nowUs: 0, machine: true);
    final int end = s.quarantineUntilUs;
    expect(s.claimTrial('gone', nowUs: end), isTrue);
    final int later = end + kSchedQuarantineTrialFor.inMicroseconds;
    expect(s.quarantineAt(later - 1)?.state, SchedQuarantineState.trialOut);
    expect(s.quarantineAt(later)?.state, SchedQuarantineState.trialOpen);
    expect(s.claimTrial('next', nowUs: later), isTrue);
  });

  test('the rest doubles per quarantine in a row up to the cap', () {
    expect(schedQuarantineFor(1), kSchedQuarantineFor);
    expect(schedQuarantineFor(2), kSchedQuarantineFor * 2);
    expect(schedQuarantineFor(4), kSchedQuarantineFor * 8);
    expect(schedQuarantineFor(30), kSchedQuarantineMax);
    expect(
      schedQuarantineFor(2, base: const Duration(minutes: 1)).inMicroseconds,
      2 * _min,
    );
  });

  test('the record keeps the quarantine across schedulers and ignores the '
      'machine-failure keys of older records', () {
    final Directory tmp = Directory.systemTemp.createTempSync('sched_nodes');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // A lock still closing on Windows.
      }
    });
    final SchedRemoteNodeStore a = SchedRemoteNodeStore(
      tmp,
      node: 'wight-win',
      address: 'me@w',
    );
    a.update(
      (SchedRemoteNodeState s) =>
          s.noteInfra('machine', job: 'x', nowUs: 5, machine: true),
    );
    final SchedRemoteNodeState read = SchedRemoteNodeStore(
      tmp,
      node: 'wight-win',
      address: 'me@w',
    ).read().state;
    expect(read.quarantineLevel, 1);
    expect(read.infraWhy, 'machine');
    expect(read.node, 'wight-win');
    final Map<String, String> now = schedNodeHealthNow(tmp, nowUs: 6);
    expect(now.keys, <String>['wight-win']);
    expect(now['wight-win'], contains('quarantined after 1 infra failure'));
    final SchedRemoteNodeState old =
        SchedRemoteNodeState.fromJson(<String, Object?>{
          'unhealthyWhy': null,
          'probedUs': 1,
          'machineWhy': 'errno = 448',
          'machineUntilUs': 1 << 60,
        });
    expect(old.quarantineAt(2), isNull);
  });
}
