// tests-for-changes: fushi/tool/sched/**
//
// Processors booked like memory (#qKNzIwCwrb): what a run takes of them by its
// last runs, what the machine is busy with beside, and what starts next to it.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_client.dart';
import '../../tool/sched/sched_cpu.dart';
import '../../tool/sched/sched_daemon.dart';
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/sched/sched_remote.dart';
import '../../tool/test_flow/dist_plan.dart' show DistPlatform;
import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/heavy_history.dart';
import '../../tool/test_flow/heavy_replay.dart';
import '../../tool/test_flow/heavy_workspace_run.dart';

const int _now = 1000000000;

SchedNode _here({int cores = 16, int others = 0, double speed = 1}) =>
    SchedNode(
      name: kSchedLocalNode,
      platform: DistPlatform.windows,
      capabilities: const <String>{},
      slots: 4,
      lightSlots: 2,
      memBudgetMb: 60000,
      cpuMilli: cores * 1000,
      cpuOthersMilli: others * 1000,
      speed: speed,
    );

SchedNode _there() => const SchedNode(
  name: 'there',
  flutterVersion: 'v',
  platform: DistPlatform.linux,
  capabilities: <String>{},
  slots: 2,
  lightSlots: 0,
  memBudgetMb: 60000,
  speed: 3,
);

SchedJob _job(
  String id,
  int cores, {
  bool light = false,
  bool remote = false,
  SchedJobKind kind = SchedJobKind.other,
  int at = 0,
  int? blockedSinceUs,
  int weightMs = 60000,
}) => SchedJob(
  id: id,
  session: 's$id',
  kind: kind,
  submittedUs: _now - 1000 + at,
  blockedSinceUs: blockedSinceUs,
  pending: <SchedUnit>[SchedUnit(id: 1, path: 'x', weightMs: weightMs)],
  running: 0,
  runningSpeculative: 0,
  localAllowed: true,
  remoteAllowed: remote,
  memMb: 1000,
  capMb: 4000,
  cpuMilli: cores * 1000,
  light: light,
  flutterVersion: 'v',
);

SchedRunning _run(String job, int slot, int cores, {bool light = false}) =>
    SchedRunning(
      task: 't$job',
      job: job,
      node: kSchedLocalNode,
      slot: slot,
      units: const <int>[1],
      memMb: 1000,
      cpuMilli: cores * 1000,
      startedUs: _now,
      estMs: 60000,
      light: light,
    );

List<String> _placed(
  List<SchedNode> nodes,
  List<SchedJob> jobs, [
  List<SchedRunning> running = const <SchedRunning>[],
]) => <String>[
  for (final SchedPlacement p in schedPlace(
    SchedWorld(nowUs: _now, nodes: nodes, jobs: jobs, running: running),
  ))
    '${p.job}@${p.node}',
];

void main() {
  group('what starts', () {
    test('a run whose cores others have waits beside a free slot, one that '
        'fits starts', () {
      final List<SchedRunning> busy = <SchedRunning>[_run('X', 0, 12)];
      expect(
        _placed(<SchedNode>[_here()], <SchedJob>[_job('A', 15)], busy),
        isEmpty,
      );
      expect(
        _placed(<SchedNode>[_here()], <SchedJob>[_job('A', 4)], busy),
        <String>['A@$kSchedLocalNode'],
      );
    });

    test('what runs in a light lane, and what is no run of ours, counts '
        'too', () {
      expect(
        _placed(<SchedNode>[_here()], <SchedJob>[_job('A', 8)], <SchedRunning>[
          _run('L', kLightSlotBase, 12, light: true),
        ]),
        isEmpty,
      );
      expect(
        _placed(
          <SchedNode>[_here(others: 10)],
          <SchedJob>[_job('A', 4)],
          <SchedRunning>[_run('X', 0, 4)],
        ),
        isEmpty,
      );
    });

    test('with none of our work there one starts however busy it is, and '
        'however many it asks for', () {
      expect(
        _placed(<SchedNode>[_here(others: 16)], <SchedJob>[_job('A', 99)]),
        <String>['A@$kSchedLocalNode'],
      );
    });

    test('one whose worktree somebody else has locked keeps no cores free, '
        'however long it waits', () {
      const SchedWorktree wt = SchedWorktree.fromKey('/wt');
      List<String> placed({required bool locked}) => _placed(
        <SchedNode>[
          SchedNode(
            name: kSchedLocalNode,
            platform: DistPlatform.windows,
            capabilities: const <String>{},
            slots: 4,
            lightSlots: 2,
            memBudgetMb: 60000,
            cpuMilli: 16000,
            lockedWorktrees: <SchedWorktree>{if (locked) wt},
          ),
        ],
        <SchedJob>[
          SchedJob(
            id: 'big',
            session: 'big',
            kind: SchedJobKind.other,
            submittedUs: 1,
            blockedSinceUs: 1,
            pending: const <SchedUnit>[
              SchedUnit(id: 1, path: 'x', weightMs: 60000),
            ],
            running: 0,
            runningSpeculative: 0,
            localAllowed: true,
            remoteAllowed: false,
            memMb: 1000,
            capMb: 4000,
            cpuMilli: 15000,
            worktreeExclusive: wt,
            locksWorktree: true,
          ),
          _job('small', 4),
        ],
        <SchedRunning>[_run('X', 0, 4)],
      );
      expect(placed(locked: false), isEmpty, reason: 'it is kept free');
      expect(placed(locked: true), <String>['small@$kSchedLocalNode']);
    });

    test('two that ask for all of it do not start together', () {
      expect(
        _placed(
          <SchedNode>[_here()],
          <SchedJob>[_job('A', 15), _job('B', 15, at: 1)],
        ),
        <String>['A@$kSchedLocalNode'],
      );
    });

    test('a machine full of compiles leaves a test to one that is slower when '
        'both are idle', () {
      final List<SchedJob> jobs = <SchedJob>[
        _job('T', 5, kind: SchedJobKind.test, remote: true, weightMs: 30000),
      ];
      expect(_placed(<SchedNode>[_here(), _there()], jobs), <String>[
        'T@$kSchedLocalNode',
      ]);
      expect(
        _placed(
          <SchedNode>[_here(), _there()],
          jobs,
          <SchedRunning>[
            SchedRunning(
              task: 'c',
              job: 'C',
              node: kSchedLocalNode,
              slot: kNativeSlotBase,
              units: const <int>[1],
              memMb: 1000,
              cpuMilli: 16000,
              startedUs: _now,
              estMs: 600000,
              light: true,
            ),
          ],
        ),
        <String>['T@there'],
      );
    });
  });

  group('what a tool asks for', () {
    int? ask(String command, {Map<String, String> files = const {}}) {
      final Directory dir = Directory.systemTemp.createTempSync('cpu_ask');
      addTearDown(() => dir.deleteSync(recursive: true));
      files.forEach(
        (String name, String text) =>
            File('${dir.path}/$name').writeAsStringSync(text),
      );
      final int? milli = heavyCpuAsk(
        command.split(' '),
        cwd: dir.path,
        cores: 16,
      );
      return milli == null ? null : milli ~/ 1000;
    }

    test('as many as it starts', () {
      expect(ask('node --test'), 15);
      expect(ask('node --test a.test.mjs b.test.mjs'), 2);
      expect(ask('node --test tests/*.mjs'), 15);
      expect(ask('node --test --test-concurrency=3'), 3);
      expect(ask('npx vitest run'), 15);
      expect(ask('npx vitest run --maxWorkers=2'), 2);
      expect(ask('npx vitest run --maxWorkers=50%'), 8);
      expect(ask('npx vitest run --no-file-parallelism'), 1);
      expect(ask('npx jest -w 4'), 4);
      expect(ask('npx jest -i'), 1);
      expect(ask('python -m pytest -n auto'), 16);
      expect(ask('python -m pytest'), 1);
      expect(ask('python tool/x.py'), isNull);
    });

    test('of a task of package.json what it runs', () {
      const Map<String, String> files = <String, String>{
        'package.json': '{"scripts": {"test": "vitest run", "lint": "x"}}',
      };
      expect(ask('npm test', files: files), 15);
      expect(ask('npm run test -- --maxWorkers=3', files: files), 3);
      expect(ask('npm run lint', files: files), isNull);
      expect(ask('npm test'), isNull);
    });
  });

  group('the measure', () {
    test('is what the machine was busy with between two looks', () {
      DateTime now = DateTime(2027);
      SchedCpuTimes times = (busy: 0, all: 0);
      final SchedCpuMeter m = SchedCpuMeter(
        8,
        times: () => times,
        window: const Duration(seconds: 2),
        clock: () => now,
      );
      expect(m.look(0), isNull);
      now = now.add(const Duration(seconds: 2));
      times = (busy: 50, all: 100);
      expect(m.look(0)?.busy, 4000);
      now = now.add(const Duration(seconds: 1));
      times = (busy: 150, all: 200);
      expect(m.look(0)?.busy, 6000, reason: 'half a window counts half');
    });

    test('a run that just ended is not taken for somebody else\'s, who is '
        'there is', () {
      DateTime now = DateTime(2027);
      SchedCpuTimes times = (busy: 0, all: 0);
      final SchedCpuMeter m = SchedCpuMeter(
        16,
        times: () => times,
        clock: () => now,
      );
      SchedCpuLook? after2s(int cores, int booked) {
        now = now.add(const Duration(seconds: 2));
        times = (busy: times.busy + cores, all: times.all + 16);
        return m.look(booked * 1000);
      }

      m.look(12000);
      for (int i = 0; i < 20; i++) {
        after2s(12, 12);
      }
      expect(after2s(10, 4)?.others, 0, reason: 'it ended in between');
      expect(after2s(4, 4)?.others, 0);
      for (int i = 0; i < 20; i++) {
        after2s(9, 4);
      }
      expect(after2s(9, 4)?.others, closeTo(5000, 100));
    });

    test('reads /proc/stat, waiting for a disk is idle', () {
      expect(
        schedLinuxCpuTimes('cpu  10 0 20 60 10 0 0 0 0 0\ncpu0 1 1 1 1\n'),
        (busy: 30, all: 100),
      );
    });

    test('this very machine says it', () async {
      final SchedCpuMeter m = SchedCpuMeter(Platform.numberOfProcessors);
      m.look(0);
      final Stopwatch sw = Stopwatch()..start();
      int n = 0;
      while (sw.elapsedMilliseconds < 400) {
        n++;
      }
      expect(n, isPositive);
      expect(
        m.look(0)?.busy,
        inInclusiveRange(1, Platform.numberOfProcessors * 1000),
      );
    });

    test('books what nine of ten of the last runs kept busy', () {
      final Directory dir = Directory.systemTemp.createTempSync('cpu_book');
      addTearDown(() => dir.deleteSync(recursive: true));
      final SchedCpuBook book = SchedCpuBook(dir);
      for (int i = 1; i <= 10; i++) {
        SchedCpuBook(dir).note(
          'k',
          cpu: Duration(seconds: i * 10),
          ran: const Duration(seconds: 10),
        );
      }
      book.refresh();
      expect(book.of('k'), 9000);
      expect(book.of('other'), isNull);
    });
  });

  group('the scheduler', () {
    late Directory tmp;
    SchedDaemon? daemon;
    final List<SchedClient> clients = <SchedClient>[];
    int busy = 0;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('sched_cpu');
      busy = 0;
    });
    tearDown(() async {
      for (final SchedClient c in clients) {
        await c.close();
      }
      clients.clear();
      await daemon?.stop();
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // A lock still closing on Windows.
      }
    });

    Future<SchedClient> start() async {
      daemon = SchedDaemon(
        stateDir: Directory('${tmp.path}/sched'),
        heavyDir: tmp,
        environment: <String, String>{
          'FUSHI_HEAVY_DIR': tmp.path,
          'FUSHI_DIST_CONFIG': '${tmp.path}/none.json',
        },
        place: schedPlace,
        remotes: (String _) => const <SchedRemoteEntry>[],
        localSlots: 3,
        localBudgetMb: 60000,
        localExecutables: () async => const <String>{},
        scanEvery: const Duration(milliseconds: 50),
        drivesRemotes: false,
        cores: 16,
        cpuBusy: () => busy,
      );
      await daemon!.start();
      final SchedClient c = await schedConnectAt(
        Directory('${tmp.path}/sched'),
        purpose: 'test',
        own: true,
      );
      clients.add(c);
      return c;
    }

    Future<SchedLease> lease(
      SchedClient c,
      String key, {
      int? ask,
      bool light = false,
      HeavyKind kind = HeavyKind.other,
      HeavyCompile? compile,
    }) => c.lease(
      SchedLeaseRequest(
        kind: kind,
        label: key,
        cwd: tmp.path,
        worktreeRoot: tmp.path,
        bookMb: 1000,
        capMb: 1000,
        worktreeExclusive: false,
        light: light,
        cpuKey: key,
        cpuMilli: ask,
        compile: compile,
      ),
    );

    int booked() => daemon!.debugWorld().running.single.cpuMilli;

    test('books what its tool asks for, then what its last run took, also of '
        'a light one', () async {
      final SchedClient c = await start();
      final SchedLease first = await lease(c, 'vitest', ask: 15000);
      expect(booked(), 15000);
      bool second = false;
      final Future<SchedLease> waits = lease(c, 'light', ask: 4000, light: true)
        ..then((_) => second = true).ignore();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(second, isFalse, reason: '15 of 16 cores are taken');
      await first.release(
        exitCode: 0,
        ran: const Duration(seconds: 10),
        cpu: const Duration(seconds: 30),
      );
      await (await waits).release(exitCode: 0);
      final SchedLease again = await lease(c, 'vitest', ask: 15000);
      expect(booked(), 3000);
      await again.release(exitCode: 0);
      final SchedLease small = await lease(c, 'vitest', ask: 2000);
      expect(booked(), 2000, reason: 'it starts no more than that');
      await small.release(exitCode: 0);
    });

    test('what others keep busy holds a second run off until they are '
        'done', () async {
      busy = 15000;
      final SchedClient c = await start();
      final SchedLease one = await lease(c, 'one', ask: 1000);
      bool second = false;
      final Future<SchedLease> waits = lease(c, 'two', ask: 4000)
        ..then((_) => second = true).ignore();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(second, isFalse);
      busy = 1000;
      await (await waits.timeout(const Duration(seconds: 20))).release();
      await one.release();
    });

    test('this machine counts as slower by what is asked of it, whoever '
        'asks', () async {
      final SchedClient c = await start();
      double speed() => daemon!
          .debugWorld()
          .nodes
          .singleWhere((SchedNode n) => n.local)
          .speed;
      final double idle = speed();
      final SchedLease one = await lease(c, 'one', ask: 16000);
      // All of it booked, and eight cores more that are not ours.
      busy = 24000;
      final Stopwatch sw = Stopwatch()..start();
      while (speed() == idle && sw.elapsed.inSeconds < 20) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(speed(), closeTo(idle * 1.5, 0.001));
      await one.release();
    });

    test('a run that had to share the processors is not booked lower for '
        'it', () async {
      busy = 16000;
      final SchedClient c = await start();
      final SchedLease one = await lease(c, 'k', ask: 8000);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await one.release(
        exitCode: 0,
        ran: const Duration(seconds: 10),
        cpu: const Duration(seconds: 20),
      );
      final SchedLease again = await lease(c, 'k', ask: 8000);
      expect(booked(), 8000);
      await again.release();
    });

    test('a compile starts beside a full machine: its caller may hold what '
        'others wait for', () async {
      final SchedClient c = await start();
      final SchedLease one = await lease(c, 'all', ask: 16000);
      final SchedLease cargo = await lease(
        c,
        'cargo',
        kind: HeavyKind.native,
        light: true,
        compile: HeavyCompile.fixed,
      ).timeout(const Duration(seconds: 20));
      expect(
        cargo.childEnvironment['CARGO_BUILD_JOBS'],
        '1',
        reason: 'the other threads are taken',
      );
      await cargo.release();
      await one.release();
    });
  });

  test('a replay by cores lets no more start than there are; by slots and '
      'memory alone it does', () {
    final DateTime t0 = DateTime.utc(2027);
    final List<HeavyHistoryEntry> runs = <HeavyHistoryEntry>[
      for (int i = 0; i < 4; i++)
        HeavyHistoryEntry(
          at: t0.add(Duration(seconds: 100 + i)),
          kind: 'other',
          label: 'node --test',
          where: HeavyRanWhere.here,
          queued: Duration.zero,
          ran: const Duration(seconds: 100),
          exitCode: 0,
          bookMb: 1000,
          cpu: const Duration(seconds: 800),
        ),
    ];
    int most(bool byCores) {
      int m = 0;
      final HeavyReplay r = replayHeavyHistory(
        runs,
        slots: 4,
        budgetMb: 60000,
        cores: 16,
        byCores: byCores,
        load: (int milli, Duration _) => m = milli > m ? milli : m,
      );
      expect(r, hasLength(4));
      return m;
    }

    expect(most(false), 32000);
    expect(most(true), 16000);
  });
}
