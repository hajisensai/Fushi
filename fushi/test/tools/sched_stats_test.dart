// The per-node part of `heavy.dart --stats` (tool/sched/sched_stats.dart):
// outcomes from one definition (busy apart, older lines classified the same
// way), occupancy over the window with records and the node's slots, queue
// times without speculative copies.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_stats.dart';

const int _s = 1000000;

/// A journal line as sched_daemon.dart _journal writes it.
Map<String, Object?> _line(
  String node, {
  required int queued,
  required int started,
  required int ended,
  String? outcome,
  int slot = 0,
  int? nodeSlots,
  int? exit,
  String? infra,
  bool killed = false,
  bool speculative = false,
}) => <String, Object?>{
  'node': node,
  'kind': 'test',
  'slot': slot,
  'queuedUs': queued * _s,
  'startedUs': started * _s,
  'endedUs': ended * _s,
  if (outcome != null) 'outcome': outcome,
  if (nodeSlots != null) 'nodeSlots': nodeSlots,
  if (exit != null) 'exit': exit,
  if (infra != null) 'infra': infra,
  if (killed) 'killed': true,
  if (speculative) 'speculative': true,
};

SchedTaskRecord _rec(Map<String, Object?> j) => SchedTaskRecord.fromJson(j)!;

void main() {
  test('what a batch was at before its first test is none of what its tests '
      'took (BUG-6921)', () {
    String start(int id, String name, int ms) => jsonEncode(<String, Object?>{
      'test': <String, Object?>{'id': id, 'name': name, 'suiteID': id},
      'type': 'testStart',
      'time': ms,
    });
    String done(int ms) => jsonEncode(<String, Object?>{
      'success': true,
      'type': 'done',
      'time': ms,
    });
    const Duration ran = Duration(seconds: 160);
    final List<String> run = <String>[
      'Resolving dependencies',
      start(1, 'loading /r/fushi/test/a_test.dart', 0),
      start(2, 'a "testStart" of its own', 103000),
      start(3, 'b', 110000),
      done(140000),
    ];
    expect(run.map(schedFirstTestMs).nonNulls.first, 103000);
    expect(schedFirstTestMs('{"testStart"'), isNull);
    expect(schedBatchTested(ran, run), const Duration(seconds: 37));
    expect(
      schedBatchTested(ran, <String>[...run, ...run]),
      const Duration(seconds: 74),
      reason: 'a batch in two runs of the runner',
    );
    // None of its suites loaded.
    expect(schedBatchTested(ran, <String>[run[1], done(81000)]), Duration.zero);
    expect(schedBatchTested(ran, run.sublist(0, 3)), ran, reason: 'cut off');
  });

  test('a batch\'s own time is its runner\'s, whatever the node says after it '
      '(BUG-7123)', () {
    SchedRunnerClock fed(List<String> lines) {
      final SchedRunnerClock c = SchedRunnerClock();
      lines.forEach(c.add);
      return c;
    }

    List<String> run(int first, int done) => <String>[
      '{"protocolVersion":"0.1.1","type":"start","time":0}',
      '{"test":{"id":1,"name":"loading a"},"type":"testStart","time":1}',
      '{"test":{"id":2,"name":"b"},"type":"testStart","time":$first}',
      '{"test":{"id":2},"messageType":"print","message":"\\"type\\":\\"done\\"",'
          '"type":"print","time":$first}',
      '{"success":true,"type":"done","time":$done}',
    ];
    const Duration ran = Duration(seconds: 90);
    const String reads = '{"type":"fushiReads","data":"H4sI"}';
    final SchedRunnerClock one = fed(<String>[...run(12000, 40000), reads]);
    expect(one.overheadMs(ran), 50000);
    expect(one.loadMs, 12000);
    final SchedRunnerClock two = fed(<String>[
      ...run(12000, 40000),
      ...run(3000, 20000),
      reads,
    ]);
    expect(two.overheadMs(ran), 30000, reason: 'every run of the runner');
    expect(two.loadMs, 15000);
    expect(
      fed(<String>[
        ...run(12000, 40000),
        ...run(3000, 20000).take(3),
      ]).overheadMs(ran),
      isNull,
      reason: 'cut off in its second run',
    );
    expect(fed(<String>[reads]).overheadMs(ran), isNull);
    expect(one.overheadMs(const Duration(seconds: 30)), isNull);
  });

  group('SchedTaskOutcome.of', () {
    test('stopped wins, then busy, then infra, then the exit code', () {
      expect(
        SchedTaskOutcome.of(
          stopped: SchedTaskOutcome.speculativeLost,
          busy: true,
          infra: 'killed',
          exitCode: 1,
        ),
        SchedTaskOutcome.speculativeLost,
      );
      expect(
        SchedTaskOutcome.of(busy: true, infra: 'busy: locked'),
        SchedTaskOutcome.busy,
      );
      expect(
        SchedTaskOutcome.of(infra: 'unreachable: eof', exitCode: 0),
        SchedTaskOutcome.infra,
      );
      expect(SchedTaskOutcome.of(exitCode: 0), SchedTaskOutcome.ok);
      expect(SchedTaskOutcome.of(exitCode: 3), SchedTaskOutcome.red);
      expect(SchedTaskOutcome.of(), SchedTaskOutcome.infra);
    });

    test('wire names round-trip', () {
      for (final SchedTaskOutcome o in SchedTaskOutcome.values) {
        expect(SchedTaskOutcome.fromWire(o.wire), o);
      }
      expect(SchedTaskOutcome.speculativeLost.wire, 'speculative-lost');
    });
  });

  group('records', () {
    test('the journaled outcome is taken as written', () {
      expect(
        _rec(
          _line(
            'r1',
            queued: 0,
            started: 1,
            ended: 2,
            outcome: 'cancelled',
            exit: 0,
          ),
        ).outcome,
        SchedTaskOutcome.cancelled,
      );
    });

    test('older lines without outcome: busy infra is busy, killed copies '
        'lost, killed others cancelled', () {
      SchedTaskOutcome legacy(Map<String, Object?> j) => _rec(j).outcome;
      expect(
        legacy(
          _line(
            'self-mac',
            queued: 0,
            started: 1,
            ended: 2,
            infra: 'busy: self-mac#2: busy: in use by dist_test run x',
          ),
        ),
        SchedTaskOutcome.busy,
      );
      expect(
        legacy(
          _line(
            'r1',
            queued: 0,
            started: 1,
            ended: 2,
            infra: 'killed',
            killed: true,
            speculative: true,
          ),
        ),
        SchedTaskOutcome.speculativeLost,
      );
      expect(
        legacy(
          _line(
            'local',
            queued: 0,
            started: 1,
            ended: 2,
            infra: 'client gone',
            killed: true,
          ),
        ),
        SchedTaskOutcome.cancelled,
      );
      expect(
        legacy(
          _line('r1', queued: 0, started: 1, ended: 2, infra: 'other: push'),
        ),
        SchedTaskOutcome.infra,
      );
      expect(
        legacy(_line('r1', queued: 0, started: 1, ended: 2, exit: 1)),
        SchedTaskOutcome.red,
      );
    });

    test('readSchedTasks skips bad lines and keeps those ended since', () {
      final Directory tmp = Directory.systemTemp.createTempSync('sched_stats');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final File f = File('${tmp.path}/tasks.jsonl')
        ..writeAsStringSync(
          '${jsonEncode(_line('a', queued: 0, started: 1, ended: 5, exit: 0))}\n'
          'not json\n'
          '${jsonEncode(_line('b', queued: 0, started: 1, ended: 50, exit: 0))}\n',
        );
      final List<SchedTaskRecord> got = readSchedTasks(
        f,
        since: DateTime.fromMicrosecondsSinceEpoch(10 * _s),
      );
      expect(got.map((SchedTaskRecord r) => r.node), <String>['b']);
    });
  });

  group('schedNodeStats', () {
    final DateTime weekAgo = DateTime.fromMicrosecondsSinceEpoch(0);
    final DateTime now = DateTime.fromMicrosecondsSinceEpoch(100000 * _s);

    test('occupancy is run time over the window with records x slots', () {
      // Records span 1000 s .. 2000 s; local ran 500 s on 2 slots
      // (0.25), r1 1000 s on 1 slot (1.0).
      final List<SchedTaskRecord> tasks = <SchedTaskRecord>[
        _rec(
          _line(
            'local',
            queued: 1000,
            started: 1000,
            ended: 1300,
            outcome: 'ok',
            nodeSlots: 2,
          ),
        ),
        _rec(
          _line(
            'local',
            queued: 1000,
            started: 1500,
            ended: 1700,
            outcome: 'red',
            slot: 1,
            nodeSlots: 2,
          ),
        ),
        _rec(
          _line(
            'r1',
            queued: 1000,
            started: 1000,
            ended: 2000,
            outcome: 'ok',
            nodeSlots: 1,
          ),
        ),
      ];
      final ({int fromUs, int toUs})? w = schedStatsWindow(
        tasks,
        since: weekAgo,
        until: now,
      );
      expect(w, (fromUs: 1000 * _s, toUs: 2000 * _s));
      final List<SchedNodeStats> s = schedNodeStats(
        tasks,
        since: weekAgo,
        until: now,
      );
      expect(s.map((SchedNodeStats n) => n.node), <String>['local', 'r1']);
      expect(s.first.slots, 2);
      expect(s.first.occupancy, closeTo(0.25, 1e-9));
      expect(s.first.byOutcome, <SchedTaskOutcome, int>{
        SchedTaskOutcome.ok: 1,
        SchedTaskOutcome.red: 1,
      });
      expect(s.last.occupancy, closeTo(1.0, 1e-9));
    });

    test('the window is clipped to --stats=N days, and so is run time', () {
      final List<SchedTaskRecord> tasks = <SchedTaskRecord>[
        _rec(
          _line(
            'r1',
            queued: 0,
            started: 0,
            ended: 1000,
            outcome: 'ok',
            nodeSlots: 1,
          ),
        ),
        _rec(
          _line(
            'r1',
            queued: 1900,
            started: 1900,
            ended: 2000,
            outcome: 'ok',
            nodeSlots: 1,
          ),
        ),
      ];
      final List<SchedNodeStats> s = schedNodeStats(
        tasks,
        since: DateTime.fromMicrosecondsSinceEpoch(500 * _s),
        until: now,
      );
      // Window 500 .. 2000 = 1500 s; in it 500 + 100 s ran.
      expect(s.single.occupancy, closeTo(600 / 1500, 1e-9));
    });

    test('busy tasks are counted apart: no batch, no occupancy, no queue '
        'time; speculative copies leave the queue times alone', () {
      final List<SchedTaskRecord> tasks = <SchedTaskRecord>[
        for (int i = 0; i < 22; i++)
          _rec(
            _line(
              'self-mac',
              queued: 0,
              started: 100 + i,
              ended: 101 + i,
              outcome: 'busy',
              nodeSlots: 2,
            ),
          ),
        _rec(
          _line(
            'self-mac',
            queued: 100,
            started: 110,
            ended: 200,
            outcome: 'ok',
            nodeSlots: 2,
          ),
        ),
        _rec(
          _line(
            'self-mac',
            queued: 0,
            started: 190,
            ended: 200,
            outcome: 'speculative-lost',
            slot: 1,
            nodeSlots: 2,
            speculative: true,
          ),
        ),
      ];
      final SchedNodeStats s = schedNodeStats(
        tasks,
        since: weekAgo,
        until: now,
      ).single;
      expect(s.busy, 22);
      expect(s.batches, 2);
      expect(s.byOutcome[SchedTaskOutcome.busy], isNull);
      expect(s.queuedP50, 10);
      expect(s.queuedP90, 10);
      // Window 100 .. 200 = 100 s, 2 slots; ran 90 + 10 s.
      expect(s.occupancy, closeTo(100 / 200, 1e-9));
      final String text = renderSchedNodeStats(
        tasks,
        since: weekAgo,
        until: now,
      );
      expect(text, contains('2 batch(es) (1 ok, 1 speculative-lost)'));
      expect(text, contains('22 busy'));
      expect(text, isNot(contains('infra')));
    });

    test('a batch its worker refused for memory is counted apart from a slot '
        'held by another run, and what the node records hold against a node '
        'now is shown (BUG-5977: 979 refusals read as slot clashes)', () {
      final List<SchedTaskRecord> tasks = <SchedTaskRecord>[
        _rec(_line('r1', queued: 0, started: 1, ended: 5, exit: 0)),
        for (int i = 0; i < 3; i++)
          _rec(
            _line(
              'r1',
              queued: 0,
              started: 1,
              ended: 2,
              outcome: 'busy',
              infra:
                  'memory: the machine has 9000 MB available, 0 MB of it '
                  'held for other admitted work, and keeps 2048 MB free',
            ),
          ),
        _rec(
          _line(
            'r1',
            queued: 0,
            started: 1,
            ended: 2,
            outcome: 'busy',
            infra: 'busy: r1#1: busy: in use by dist_test run x',
          ),
        ),
      ];
      final SchedNodeStats s = schedNodeStats(
        tasks,
        since: weekAgo,
        until: now,
      ).single;
      expect((s.busy, s.memoryRefused), (4, 3));
      final String text = renderSchedNodeStats(
        tasks,
        since: weekAgo,
        until: now,
        health: const <String, String>{
          'r2': 'quarantined after 3 infra failure(s) in a row',
        },
      );
      expect(text, contains('; 1 busy (slot held by another run, never ran)'));
      expect(text, contains('; 3 refused for memory by its worker'));
      expect(
        text,
        contains('r2           now: quarantined after 3 infra failure(s)'),
      );
    });

    test('older lines without nodeSlots: the highest regular slot seen', () {
      final SchedNodeStats s = schedNodeStats(
        <SchedTaskRecord>[
          _rec(_line('local', queued: 0, started: 0, ended: 10, exit: 0)),
          _rec(
            _line('local', queued: 0, started: 0, ended: 10, exit: 0, slot: 2),
          ),
          // A light slot is not a regular one.
          _rec(
            _line(
              'local',
              queued: 0,
              started: 0,
              ended: 10,
              exit: 0,
              slot: 100,
            ),
          ),
        ],
        since: weekAgo,
        until: now,
      ).single;
      expect(s.slots, 3);
      expect(s.occupancy, closeTo(30 / (10 * 3), 1e-9));
    });

    test('nothing on record', () {
      expect(
        renderSchedNodeStats(
          const <SchedTaskRecord>[],
          since: weekAgo,
          until: now,
        ),
        contains('no finished task'),
      );
    });
  });

  test('a node books a memory key by p95 + 10% of its measured peaks, '
      'rounded up to 256 MB, once it has enough of them -- the same rule as '
      'this machine\'s', () {
    expect(
      schedMeasuredBookMb(<int>[
        for (int i = 1; i < kSchedMeasuredMinSamples; i++) 1000,
      ]),
      isNull,
    );
    expect(schedMeasuredBookMb(<int>[3000, 3100, 3200, 3300, 3400]), 3840);
    // Only the most recent kSchedMeasuredMaxSamples count.
    expect(
      schedMeasuredBookMb(<int>[
        for (int i = 0; i < kSchedMeasuredMaxSamples; i++) 20000,
        for (int i = 0; i < kSchedMeasuredMaxSamples; i++) 5000,
      ]),
      5632,
    );
    final SchedTaskRecord? r = SchedTaskRecord.fromJson(<String, Object?>{
      'node': 'self-linux',
      'kind': 'analyze',
      'queuedUs': 1,
      'startedUs': 2,
      'endedUs': 3,
      'outcome': 'ok',
      'peakMb': 9876,
    });
    expect(r!.peakMb, 9876);
    // Not sampled is no sample: a worker's `peakNone`, or a peak of 0.
    for (final Map<String, Object?> unsampled in <Map<String, Object?>>[
      <String, Object?>{'peakNone': 'ended before a second look'},
      <String, Object?>{'peakMb': 0},
    ]) {
      final SchedTaskRecord? u = SchedTaskRecord.fromJson(<String, Object?>{
        'node': 'self-mac',
        'kind': 'test',
        'queuedUs': 1,
        'startedUs': 2,
        'endedUs': 3,
        'outcome': 'ok',
        ...unsampled,
      });
      expect(u!.peakMb, isNull, reason: '$unsampled');
    }
    expect(
      SchedTaskRecord.fromJson(<String, Object?>{
        'node': 'self-mac',
        'kind': 'test',
        'queuedUs': 1,
        'startedUs': 2,
        'endedUs': 3,
        'outcome': 'ok',
        'peakNone': 'ended before a second look',
      })!.peakNone,
      'ended before a second look',
    );
  });
}
