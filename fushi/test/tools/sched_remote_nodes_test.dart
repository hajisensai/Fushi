// The quarantine kept in a remote node's machine record
// (tool/sched/sched_remote_nodes.dart, BUG-5975): what puts a node in, how
// long it rests, its single trial batch, and what lifts it.
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_machine_record.dart';
import '../../tool/sched/sched_remote_nodes.dart';

const int _min = 60 * 1000000;

void main() {
  test('three infra failures in a row from two jobs quarantine the node; '
      'from one job they do not (one job\'s broken suites are not the '
      'node\'s)', () {
    final SchedRemoteNodeState one = SchedRemoteNodeState();
    for (int i = 0; i < 5; i++) {
      expect(
        one.noteInfra('other: hang', job: 'j1', nowUs: 0, startedUs: 0),
        isFalse,
      );
    }
    expect(one.quarantineAt(0), isNull);
    expect(one.infraStreak, 5);

    final SchedRemoteNodeState s = SchedRemoteNodeState();
    expect(
      s.noteInfra('prepare: no Python 3', job: 'j1', nowUs: 0, startedUs: 0),
      isFalse,
    );
    expect(
      s.noteInfra('prepare: no Python 3', job: 'j1', nowUs: 0, startedUs: 0),
      isFalse,
    );
    expect(
      s.noteInfra('prepare: no Python 3', job: 'j2', nowUs: 0, startedUs: 0),
      isTrue,
    );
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
      s.noteInfra(
        'machine: errno = 448',
        job: 'j',
        nowUs: 0,
        startedUs: 0,
        machine: true,
      ),
      isTrue,
    );
    expect(s.quarantineAt(0)?.state, SchedQuarantineState.resting);
  });

  test('after the rest one trial batch may go, for one scheduler only; a '
      'failure while quarantined doubles the rest up to the cap; a verdict '
      'lifts it all', () {
    final SchedRemoteNodeState s = SchedRemoteNodeState();
    for (final String j in <String>['a', 'b', 'c']) {
      s.noteInfra('prepare: cmake', job: j, nowUs: 0, startedUs: 0);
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
    expect(
      s.noteInfra('prepare: cmake', job: 'd', nowUs: end, startedUs: end),
      isTrue,
    );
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
    s.noteInfra('machine', job: 'a', nowUs: 0, startedUs: 0, machine: true);
    final int end = s.quarantineUntilUs;
    expect(s.claimTrial('gone', nowUs: end), isTrue);
    final int later = end + kSchedQuarantineTrialFor.inMicroseconds;
    expect(s.quarantineAt(later - 1)?.state, SchedQuarantineState.trialOut);
    expect(s.quarantineAt(later)?.state, SchedQuarantineState.trialOpen);
    expect(s.claimTrial('next', nowUs: later), isTrue);
  });

  test('a trial whose scheduler is gone is let go at once; one whose '
      'scheduler runs, or that names none, stands (BUG-6929)', () {
    final SchedRemoteNodeState s = SchedRemoteNodeState();
    s.noteInfra('machine', job: 'a', nowUs: 0, startedUs: 0, machine: true);
    final int end = s.quarantineUntilUs;
    const String issuer = 'grant-18940xab12.alive';
    final String by = schedTrialClaim('/h/sched:s1/j1 on r1#1', issuer: issuer);
    expect(schedTrialIssuer(by), issuer);
    expect(s.claimTrial(by, nowUs: end), isTrue);
    expect(s.dropDeadTrial((_) => true, nowUs: end), isFalse);
    expect(s.quarantineAt(end)?.state, SchedQuarantineState.trialOut);
    final List<String> asked = <String>[];
    bool gone(String name) {
      asked.add(name);
      return false;
    }

    expect(s.dropDeadTrial(gone, nowUs: end), isTrue);
    expect(asked, <String>[issuer]);
    expect(s.quarantineAt(end)?.state, SchedQuarantineState.trialOpen);
    expect(s.quarantineLevel, 1, reason: 'still on trial, not cleared');
    // An older scheduler's claim names no file: only its time ends it.
    expect(s.claimTrial('/h/sched:s2/j1 on r1#1', nowUs: end), isTrue);
    expect(s.dropDeadTrial(gone, nowUs: end), isFalse);
    expect(s.quarantineAt(end)?.state, SchedQuarantineState.trialOut);
  });

  // BUG-6497: what a batch showed the node to lack stands a day, in the
  // health record older schedulers never rewrite.
  test('a lack a batch showed is kept with the node\'s health for a day', () {
    final SchedRemoteNodeState s = SchedRemoteNodeState()
      ..noteLacking(<String>{'dir-links'}, nowUs: 0)
      ..noteLacking(<String>{'dpapi'}, nowUs: _min);
    expect(s.toJson(), isNot(contains('lackingUntilUs')));
    final SchedRemoteNodeState back = SchedRemoteNodeState.fromJson(
      s.toJson(),
      health: s.healthToJson(),
    );
    final int day = kSchedLackingFor.inMicroseconds;
    expect(back.lackingAt(day - 1), <String>{'dir-links', 'dpapi'});
    expect(back.lackingAt(day), <String>{'dpapi'});
    expect(back.lackingAt(day + _min), isEmpty);
    expect(back.quarantineAt(0), isNull, reason: 'it works otherwise');
  });

  // BUG-6029: a test batch that ran no test is no verdict; two in a row
  // since a verdict say the node, whatever the jobs (the 3-from-2-jobs rule
  // of other infra failures does not wait for them).
  test('test batches that ran no test: the second in a row quarantines, a '
      'verdict between starts over', () {
    final SchedRemoteNodeState s = SchedRemoteNodeState();
    expect(
      s.noteInfra(
        'noEvents: x',
        job: 'a',
        nowUs: 0,
        startedUs: 0,
        noEvents: true,
      ),
      isFalse,
    );
    expect(s.noEventsStreak, 1);
    expect(s.noteVerdict(), isTrue);
    expect(s.noEventsStreak, 0);
    expect(
      s.noteInfra(
        'noEvents: x',
        job: 'a',
        nowUs: 1,
        startedUs: 1,
        noEvents: true,
      ),
      isFalse,
    );
    expect(
      s.noteInfra(
        'noEvents: y',
        job: 'a',
        nowUs: 2,
        startedUs: 2,
        noEvents: true,
      ),
      isTrue,
      reason: 'the same job twice: still the node',
    );
    expect(s.quarantineLevel, 1);
    final SchedRemoteNodeState back = SchedRemoteNodeState.fromJson(
      s.toJson(),
      health: s.healthToJson(),
    );
    expect(back.noEventsStreak, 2, reason: 'kept in the shared record');
    expect(kSchedNoEventsQuarantineAfter, 2);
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
      (SchedRemoteNodeState s) => s.noteInfra(
        'machine',
        job: 'x',
        nowUs: 5,
        startedUs: 5,
        machine: true,
      ),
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

  test('batches out together that fail together quarantine the node once: '
      'only a batch sent since -- the trial -- doubles the rest', () {
    final SchedRemoteNodeState s = SchedRemoteNodeState();
    // Six batches (four slots, analyze, a build) sent at 0, all failing at 1.
    final List<bool> closed = <bool>[
      for (int i = 0; i < 6; i++)
        s.noteInfra('unreachable: x', job: 'j$i', nowUs: 1, startedUs: 0),
    ];
    expect(closed, <bool>[false, false, true, false, false, false]);
    expect(s.quarantineLevel, 1);
    expect(s.infraStreak, 6);
    expect(s.quarantineUntilUs - 1, kSchedQuarantineFor.inMicroseconds);
    // One more from that moment, reported late: still nothing more.
    final int end = s.quarantineUntilUs;
    expect(
      s.noteInfra('unreachable: x', job: 'j6', nowUs: end + 5, startedUs: 0),
      isFalse,
    );
    expect(s.quarantineLevel, 1);
    // The trial, sent after the quarantine took effect, fails: doubled.
    expect(s.claimTrial('t', nowUs: end), isTrue);
    expect(
      s.noteInfra('unreachable: x', job: 'j7', nowUs: end + 9, startedUs: end),
      isTrue,
    );
    expect(s.quarantineLevel, 2);
    expect(
      s.quarantineUntilUs - (end + 9),
      2 * kSchedQuarantineFor.inMicroseconds,
    );
  });

  test('the health has a record of its own: an older daemon that rewrites '
      'the node\'s record with the keys it knows leaves the quarantine; '
      'keys a newer one wrote are kept by this one', () {
    final Directory tmp = Directory.systemTemp.createTempSync('sched_nodes');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // A lock still closing on Windows.
      }
    });
    SchedRemoteNodeStore store() =>
        SchedRemoteNodeStore(tmp, node: 'self-mac', address: 'me@mac');
    store().update(
      (SchedRemoteNodeState s) => s
        ..unhealthyWhy = null
        ..probedUs = 1
        ..noteInfra('machine', job: 'x', nowUs: 5, startedUs: 5, machine: true),
    );
    // A generation 37 daemon: reads the node's record, writes back only
    // the keys it knows (no quarantine keys at all).
    final SchedMachineRecord main = SchedMachineRecord(
      '${tmp.path}/${store().key}',
    );
    final Map<String, Object?> seen = Map<String, Object?>.of(
      main.read()!.data! as Map<String, Object?>,
    );
    for (final String k in <String>[
      'infraStreak',
      'infraWhy',
      'infraJobs',
      'quarantineLevel',
      'quarantineSinceUs',
      'quarantineUntilUs',
      'trialUntilUs',
      'trialBy',
    ]) {
      expect(seen.containsKey(k), isFalse, reason: 'kept apart: $k');
    }
    main.write(<String, Object?>{...seen, 'probedUs': 2});
    final SchedRemoteNodeState after = store().read().state;
    expect(after.quarantineLevel, 1);
    expect(after.probedUs, 2);

    // A newer generation's keys, in either record, are written back.
    main.write(<String, Object?>{
      ...main.read()!.data! as Map<String, Object?>,
      'futureKey': <int>[1, 2],
    });
    final SchedMachineRecord health = SchedMachineRecord(
      '${tmp.path}/${store().key}$kSchedNodeHealthStem',
    );
    health.write(<String, Object?>{
      ...health.read()!.data! as Map<String, Object?>,
      'futureHealth': 'x',
    });
    store().update((SchedRemoteNodeState s) => s.probedUs = 3);
    expect((main.read()!.data! as Map)['futureKey'], <int>[1, 2]);
    expect((health.read()!.data! as Map)['futureHealth'], 'x');
    expect(store().read().state.probedUs, 3);
    expect(schedNodeHealthNow(tmp, nowUs: 6).keys, <String>['self-mac']);
  });

  test('a record written before the health had its own keeps its '
      'quarantine', () {
    final SchedRemoteNodeState s = SchedRemoteNodeState.fromJson(
      <String, Object?>{'quarantineLevel': 2, 'quarantineUntilUs': 9},
    );
    expect(s.quarantineLevel, 2);
    expect(s.quarantineAt(1)?.state, SchedQuarantineState.resting);
  });

  test('schedKeepUnknown keeps only what the writer does not know', () {
    expect(
      schedKeepUnknown(
        <String, Object?>{'a': 1, 'new': 2},
        <String, Object?>{'a': 3, 'b': null},
      ),
      <String, Object?>{'new': 2, 'a': 3, 'b': null},
    );
    expect(schedKeepUnknown(null, <String, Object?>{'a': 1}), {'a': 1});
  });
}
