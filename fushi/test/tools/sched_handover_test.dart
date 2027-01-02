// tests-for-changes: fushi/tool/**
//
// Generation handover & cross-generation local admission invariants (#6341):
// 1. A retiring daemon places nothing more of a job that has begun, lets what
//    runs of it end, and gives the rest back with what the next one has to know
//    of it; the client has the next one do that, in the same job. Here: local
//    batches through real daemons, remote ones through scripted clients, and
//    what the next daemon makes of it. A daemon with remote batches in flight:
//    sched_daemon_test.dart. Older clients (< kSchedPartialHandOver) keep
//    finishing on the retiring daemon.
// 2. Coexisting generations share local booked memory, live OS free memory
//    (even before the first periodic tick on a fresh daemon), distinct grant
//    files sharing a slot index, and worktree exclusivity atomically under
//    admission.lock.
@TestOn('vm')
@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_client.dart';
import '../../tool/sched/sched_daemon.dart';
import '../../tool/sched/sched_dist_job.dart' show kSchedUnavailableExit;
import '../../tool/sched/sched_entry.dart';
import '../../tool/sched/sched_launch.dart';
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/sched/sched_remote.dart';
import '../../tool/sched/sched_work.dart';
import '../../tool/test_flow/heavy_budget.dart';

Future<void> _until(
  bool Function() ok, {
  Duration limit = const Duration(seconds: 10),
  String what = 'condition',
}) async {
  final Stopwatch sw = Stopwatch()..start();
  while (!ok()) {
    if (sw.elapsed > limit) fail('timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// Policy that places at most one unit per batch on the first free local slot,
/// so tests can retire a daemon deterministically between batch 1 and the
/// remaining pending units.
List<SchedPlacement> _oneUnitLocalPolicy(
  SchedWorld world, {
  SchedWorldExtras extras = const SchedWorldExtras(),
}) {
  final SchedNode local = world.nodes.firstWhere((SchedNode n) => n.local);
  final Set<int> used = <int>{
    for (final SchedRunning r in world.running)
      if (r.node == kSchedLocalNode) r.slot,
  };
  final List<SchedPlacement> out = <SchedPlacement>[];
  for (final SchedJob j in world.jobs) {
    if (!j.localAllowed || j.pending.isEmpty) continue;
    int? slot;
    for (int i = 0; i < local.slots - local.foreignSlots; i++) {
      if (!used.contains(i)) {
        slot = i;
        break;
      }
    }
    if (slot == null) break;
    used.add(slot);
    final SchedUnit u = j.pending.first;
    out.add(
      SchedPlacement(
        job: j.id,
        node: kSchedLocalNode,
        slot: slot,
        units: <int>[u.id],
        memMb: j.memMb,
        estMs: u.weightMs,
        light: false,
      ),
    );
  }
  return out;
}

void main() {
  late Directory tmp;
  final List<SchedDaemon> daemons = <SchedDaemon>[];
  final List<SchedClient> clients = <SchedClient>[];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('sched_handover_test_');
  });

  tearDown(() async {
    for (final SchedClient c in clients) {
      await c.close();
    }
    clients.clear();
    for (final SchedDaemon d in daemons) {
      await d.stop();
    }
    daemons.clear();
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Temp cleanup on platforms with delayed handle release.
    }
  });

  Map<String, String> env() => <String, String>{
    'FUSHI_HEAVY_DIR': tmp.path,
    'FUSHI_DIST_CONFIG': '${tmp.path}/none.json',
  };

  Future<SchedDaemon> startDaemon({
    SchedPlaceFn place = schedPlace,
    int slots = 2,
    int? budgetMb = 10000,
    SchedMemoryProbe? memoryProbe,
    bool compat = true,
    Duration scanEvery = const Duration(milliseconds: 50),
    void Function(String)? onLog,
    // As a checkout's own one, whose clients are of this very code: of a
    // shared one's that is only known by a number, which this has not yet.
    bool drivesRemotes = true,
  }) async {
    final SchedDaemon d = SchedDaemon(
      stateDir: Directory('${tmp.path}/sched'),
      heavyDir: tmp,
      environment: env(),
      place: place,
      remotes: (String _) => const <SchedRemoteEntry>[],
      localSlots: slots,
      localBudgetMb: budgetMb,
      memoryProbe: memoryProbe,
      compat: compat,
      localExecutables: () async => const <String>{},
      scanEvery: scanEvery,
      onLog: onLog,
      drivesRemotes: drivesRemotes,
    );
    await d.start();
    daemons.add(d);
    return d;
  }

  Future<SchedClient> connect() async {
    final SchedClient c = await schedConnectAt(
      Directory('${tmp.path}/sched'),
      purpose: 'test',
    );
    clients.add(c);
    return c;
  }

  Future<void> retire(SchedDaemon d) async {
    final SchedEndpoint ep = SchedEndpoint.read(
      Directory('${tmp.path}/sched'),
    )!;
    final SchedWire w = SchedWire(
      await Socket.connect(InternetAddress.loopbackIPv4, ep.port),
    );
    w.send(
      schedMessage('hello', <String, Object?>{
        'proto': kSchedProtocol,
        'generation': kSchedGeneration + 1,
        'token': ep.token,
        'pid': pid,
        'purpose': kSchedRetireReleased,
      }),
    );
    expect((await w.messages.first)['t'], 'retiring');
    await w.close();
    expect(d.retiring, isTrue);
  }

  SchedLeaseRequest leaseReq(
    String label, {
    int bookMb = 6000,
    String? worktreeRoot,
    bool worktreeExclusive = false,
  }) => SchedLeaseRequest(
    kind: HeavyKind.test,
    label: label,
    cwd: worktreeRoot ?? tmp.path,
    worktreeRoot: worktreeRoot,
    bookMb: bookMb,
    capMb: bookMb,
    worktreeExclusive: worktreeExclusive,
    compile: null,
  );

  SchedJobRequest multiUnitJob(int count, {int bookMb = 2000}) =>
      SchedJobRequest(
        kind: SchedJobKind.test,
        label: 'multi-$count',
        cwd: tmp.path,
        worktreeRoot: tmp.path,
        units: <SchedUnit>[
          for (int i = 0; i < count; i++)
            SchedUnit(id: i, path: 'test/u$i.dart', weightMs: 1000),
        ],
        work: const SchedTestWork(package: 'fushi'),
        localBookMb: bookMb,
        localCapMb: bookMb,
        localAllowed: true,
        worktreeExclusive: false,
      );

  group('partial handover of remaining unstarted batches on retire', () {
    test(
      'retiring daemon stops starting remaining batches, drains only in-flight '
      'batch, and hands remaining units to successor across generations',
      () async {
        final SchedDaemon d1 = await startDaemon(
          place: _oneUnitLocalPolicy,
          drivesRemotes: false,
          slots: 1,
        );
        SchedDaemon current = d1;
        int dials = 0;
        Future<SchedClient> dial() async {
          dials++;
          await _until(() => !current.retiring, what: 'successor daemon');
          return connect();
        }

        final SchedEntry entry = await SchedEntry.open('job', connect: dial);
        final List<int> executedUnits = <int>[];
        final List<String> taskIds = <String>[];
        final Map<int, Completer<void>> gates = <int, Completer<void>>{
          0: Completer<void>(),
          1: Completer<void>(),
          2: Completer<void>(),
        };

        int bodyCalls = 0;
        final Future<int> result = entry.runJob((SchedClient c) async {
          bodyCalls++;
          final SchedJobHandle h = c.submit(multiUnitJob(3));
          await for (final SchedJobEvent e in h.events) {
            if (e is SchedJobEnded) return kSchedUnavailableExit;
            if (e is SchedRunLocal && h.localBegan(e.task)) {
              taskIds.add(e.task);
              executedUnits.addAll(e.units);
              final int u = e.units.single;
              unawaited(
                gates[u]!.future.then(
                  (_) => h.localDone(e.task, exitCode: 0, ran: Duration.zero),
                ),
              );
            }
            if (e is SchedJobDone) {
              h.cancel();
              return 0;
            }
          }
          return kSchedUnavailableExit;
        });

        // Batch 1 (unit 0) starts on d1; units 1 and 2 remain pending.
        await _until(
          () => executedUnits.contains(0),
          what: 'unit 0 started on d1',
        );
        final int origSubmittedUs = d1.debugWorld().jobs.single.submittedUs;
        expect(d1.debugWorld().jobs.single.pending.length, 2);

        // Retire d1 while unit 0 is still running, and start d2.
        await retire(d1);
        final SchedDaemon d2 = current = await startDaemon(
          place: _oneUnitLocalPolicy,
          drivesRemotes: false,
          slots: 1,
        );

        // Finish unit 0 on d1: d1 must NOT start unit 1 itself; it hands
        // [1, 2] over to d2 and exits.
        gates[0]!.complete();
        await d1.done.timeout(const Duration(seconds: 10));

        await _until(
          () => executedUnits.contains(1),
          what: 'unit 1 started on d2',
        );
        expect(
          d2.debugWorld().jobs.single.submittedUs,
          origSubmittedUs,
          reason: 'queue timestamp preserved across partial handover',
        );
        expect(d2.debugWorld().jobs.single.pending.map((u) => u.id), <int>[2]);

        // Retire d2 while unit 1 is running, and start d3.
        await retire(d2);
        current = await startDaemon(
          drivesRemotes: false,
          place: _oneUnitLocalPolicy,
          slots: 1,
        );
        gates[1]!.complete();
        await d2.done.timeout(const Duration(seconds: 10));

        await _until(
          () => executedUnits.contains(2),
          what: 'unit 2 started on d3',
        );
        gates[2]!.complete();

        expect(await result.timeout(const Duration(seconds: 10)), 0);
        expect(executedUnits, <int>[
          0,
          1,
          2,
        ], reason: 'each unit ran exactly once with zero duplicates');
        expect(
          bodyCalls,
          1,
          reason: 'job continued seamlessly without restarting from scratch',
        );
        expect(dials, 3);
        expect(
          taskIds.toSet(),
          hasLength(3),
          reason: 'task IDs stay unique across handover rounds',
        );
      },
    );

    test('older client generation (< partial handover) keeps running remaining '
        'batches on the retiring daemon', () async {
      final SchedDaemon d1 = await startDaemon(
        place: _oneUnitLocalPolicy,
        drivesRemotes: false,
        slots: 1,
      );
      final SchedEndpoint ep = SchedEndpoint.read(
        Directory('${tmp.path}/sched'),
      )!;
      final SchedWire w = SchedWire(
        await Socket.connect(InternetAddress.loopbackIPv4, ep.port),
      );
      addTearDown(w.close);
      final StreamIterator<Map<String, Object?>> msgs =
          StreamIterator<Map<String, Object?>>(w.messages);
      Future<Map<String, Object?>> nextMsg() async {
        expect(await msgs.moveNext(), isTrue);
        return msgs.current;
      }

      w.send(
        schedMessage('hello', <String, Object?>{
          'proto': kSchedProtocol,
          'generation': 122,
          'token': ep.token,
          'pid': pid,
          'purpose': 'test',
        }),
      );
      expect((await nextMsg())['t'], 'welcome');
      w.send(
        schedSubmitOf(
          'j1',
          multiUnitJob(2),
          generation: 122,
          since: DateTime.now(),
        ).toJson(),
      );
      final Map<String, Object?> first = await nextMsg();
      expect(first['t'], 'runLocal');
      expect(first['units'], <int>[0]);

      await retire(d1);

      w.send(
        schedMessage('localDone', <String, Object?>{
          'id': 'j1',
          'task': first['task'],
          'exitCode': 0,
          'ranMs': 1,
        }),
      );
      final Map<String, Object?> second = await nextMsg();
      expect(
        second['t'],
        'runLocal',
        reason: 'gen 122 client receives remaining batch on retiring daemon',
      );
      expect(second['units'], <int>[1]);
      w.send(
        schedMessage('localDone', <String, Object?>{
          'id': 'j1',
          'task': second['task'],
          'exitCode': 0,
          'ranMs': 1,
        }),
      );
      expect((await nextMsg())['t'], 'jobDone');
      w.send(schedMessage('cancel', <String, Object?>{'id': 'j1'}));
      await msgs.cancel();
      await d1.done.timeout(const Duration(seconds: 10));
    });

    // A lease of a later hour, an unlucky queue: none of it is the job's time.
    test('the time limit counts from the first batch, under whichever '
        'scheduler, and not from when it was asked for', () async {
      final SchedDaemon d = await startDaemon(slots: 1);
      final SchedClient c = await connect();
      final SchedLease busy = await c.lease(leaseReq('busy'));
      SchedJobRequest rest(DateTime? begun) =>
          schedRequestWith(multiUnitJob(1), <String, Object?>{
            'maxRunMs': const Duration(minutes: 30).inMilliseconds,
            'waitMaxMs': 0,
            'soFar': SchedSoFar(begun: begun).toJson(),
          });
      final DateTime now = DateTime.now();
      final SchedJobHandle over = c.submit(
        rest(now.subtract(const Duration(minutes: 31))),
      );
      expect(
        ((await over.events.firstWhere((SchedJobEvent e) => e is SchedJobEnded))
                as SchedJobEnded)
            .reason,
        isA<SchedJobTimedOut>().having(
          (SchedJobTimedOut e) => e.limit,
          'limit',
          const Duration(minutes: 30),
        ),
      );
      // It has begun: no wait to start is too long for it.
      final SchedJobHandle going = c.submit(
        rest(now.subtract(const Duration(minutes: 10))),
      );
      final List<SchedJobEvent> said = <SchedJobEvent>[];
      going.events.listen(said.add);
      await _until(
        () => d.debugWorld().jobs.any((SchedJob j) => j.memMb == 2000),
        what: 'the rest of it in line',
      );
      await busy.release();
      await _until(
        () => said.whereType<SchedRunLocal>().isNotEmpty,
        what: 'the rest of it running',
      );
      expect(said.whereType<SchedJobEnded>(), isEmpty);
      going.cancel();
    });

    test('what a retiring scheduler says of a job is what the next one is '
        'asked: what is left, where it may not go, since when it runs; what '
        'was added while it was given back is in it', () async {
      final List<_Scripted> all = <_Scripted>[];
      final SchedEntry entry = await SchedEntry.open(
        'job',
        connect: () async {
          all.add(_Scripted());
          return all.last;
        },
      );
      final List<SchedJobEvent> said = <SchedJobEvent>[];
      final Future<int> code = entry.runJob((SchedClient c) async {
        final SchedJobHandle h = c.submit(
          schedRequestWith(multiUnitJob(3), <String, Object?>{
            'maxRunMs': const Duration(minutes: 60).inMilliseconds,
          }),
        );
        await for (final SchedJobEvent e in h.events) {
          said.add(e);
          // As sched_dist_job.dart does for a batch without a verdict.
          if (e is SchedRemoteDone && e.infra != null) {
            h.more(
              <SchedUnit>[
                const SchedUnit(id: 0, path: 'test/u0.dart', weightMs: 1000),
              ],
              avoid: <int, String>{0: e.node},
            );
          }
          if (e is SchedJobDone) return 0;
          if (e is SchedJobEnded) return kSchedUnavailableExit;
        }
        return kSchedUnavailableExit;
      });
      final DateTime begun = DateTime.fromMillisecondsSinceEpoch(1798720000000);
      await _until(() => all.single.jobs.isNotEmpty, what: 'asked');
      // Both at once: the client hears of the batch when the job is gone.
      all.single.jobs.single
        ..batch('t1', <int>[0], node: 'bad', infra: 'cut short')
        ..end(
          SchedFailed(
            'the scheduler is retiring',
            retiring: true,
            left: const <int>[1, 2],
            soFar: SchedSoFar(
              begun: begun,
              avoid: const <int, Map<String, String>>{
                2: <String, String>{'worse': 'it lacks the tools'},
              },
            ),
          ),
        );
      await _until(() => all.length == 2 && all[1].jobs.isNotEmpty, what: '2');
      void same(SchedJobRequest r) {
        expect(r.units.map((SchedUnit u) => u.id), <int>[1, 2, 0]);
        expect(r.soFar!.begun, begun);
        expect(r.soFar!.avoid, <int, Map<String, String>>{
          2: <String, String>{'worse': 'it lacks the tools'},
          0: <String, String>{'bad': kSchedAvoidAsked},
        });
        expect(r.maxRun, const Duration(minutes: 60));
      }

      same(all[1].jobs.single.request);
      // That one is being replaced as well, and takes nothing on.
      all[1].jobs.single.end(
        const SchedFailed('the scheduler is retiring', retiring: true),
      );
      await _until(() => all.length == 3 && all[2].jobs.isNotEmpty, what: '3');
      same(all[2].jobs.single.request);
      all[2].jobs.single
        ..batch('t1', <int>[0, 1, 2], node: 'good')
        ..stream.add(const SchedJobDone());
      expect(await code.timeout(const Duration(seconds: 10)), 0);
      expect(
        said.whereType<SchedRemoteDone>().map((SchedRemoteDone e) => e.task),
        <String>['t1', 'h2-t1'],
      );
    });

    test('a job is given up under the next scheduler as under the first: its '
        'batch here is told to stop, and its slot is free again', () async {
      SchedDaemon d = await startDaemon(
        drivesRemotes: false,
        place: _oneUnitLocalPolicy,
        slots: 1,
      );
      final SchedEntry entry = await SchedEntry.open(
        'job',
        connect: () async {
          await _until(() => !d.retiring, what: 'successor daemon');
          return connect();
        },
      );
      final List<SchedJobEvent> said = <SchedJobEvent>[];
      late SchedJobHandle h;
      final Future<int> over = entry.runJob((SchedClient c) async {
        h = c.submit(multiUnitJob(2));
        await for (final SchedJobEvent e in h.events) {
          said.add(e);
          if (e is SchedRunLocal) h.localBegan(e.task);
          if (e is SchedCancelLocal) h.localDone(e.task);
          if (e is SchedJobEnded) return 1;
        }
        return 2;
      });
      List<SchedRunLocal> runs() => said.whereType<SchedRunLocal>().toList();
      await _until(() => runs().length == 1, what: 'the first batch');
      final SchedDaemon old = d;
      await retire(old);
      d = await startDaemon(
        drivesRemotes: false,
        place: _oneUnitLocalPolicy,
        slots: 1,
      );
      h.localDone(runs().single.task, exitCode: 0, ran: Duration.zero);
      await _until(() => runs().length == 2, what: 'the second batch');
      h.cancel();
      expect(await over.timeout(const Duration(seconds: 10)), 1);
      expect(
        said.whereType<SchedCancelLocal>().map((SchedCancelLocal e) => e.task),
        <String>[runs().last.task],
      );
      expect(
        said.whereType<SchedJobEnded>().single.reason,
        isA<SchedJobCancelled>(),
      );
      await _until(() => d.debugWorld().running.isEmpty, what: 'a free slot');
    });

    test(
      'a job is not done while its client, busy with an event, adds to it',
      () async {
        await startDaemon(slots: 1, drivesRemotes: false);
        final SchedEntry entry = await SchedEntry.open('job', connect: connect);
        final List<String> said = <String>[];
        expect(
          await entry.runJob((SchedClient c) async {
            final SchedJobHandle h = c.submit(multiUnitJob(1));
            await for (final SchedJobEvent e in h.events) {
              if (e is SchedRunLocal && h.localBegan(e.task)) {
                said.add('run ${e.units}');
                h.localDone(e.task, exitCode: 0, ran: Duration.zero);
                if (said.length == 1) {
                  // The scheduler takes it for done meanwhile.
                  await Future<void>.delayed(const Duration(milliseconds: 500));
                  h.more(<SchedUnit>[
                    const SchedUnit(
                      id: 7,
                      path: 'test/u7.dart',
                      weightMs: 1000,
                    ),
                  ]);
                }
              }
              if (e is SchedJobDone) {
                said.add('done');
                h.cancel();
                return 0;
              }
            }
            return kSchedUnavailableExit;
          }),
          0,
        );
        expect(said, <String>['run [0]', 'run [7]', 'done']);
      },
    );

    test(
      'an event is given to who listens when it is taken, not before',
      () async {
        final StreamController<SchedJobEvent> from =
            StreamController<SchedJobEvent>();
        final List<String> out = <String>[];
        bool stale = false;
        final SchedEventRelay relay = SchedEventRelay(onCancel: () {});
        // As _DaemonJob leaves out what is no longer so.
        relay.attach(
          from.stream.where((SchedJobEvent e) => !(stale && e is SchedJobDone)),
          relay.add,
        );
        from
          ..add(const SchedNote('a'))
          ..add(const SchedJobDone());
        await pumpEventQueue();
        final StreamSubscription<SchedJobEvent> sub = relay.events.listen(null);
        sub.onData((SchedJobEvent e) {
          out.add('${e.runtimeType}');
          if (e is SchedNote) sub.pause();
        });
        await pumpEventQueue();
        expect(out, <String>['SchedNote']);
        stale = true;
        sub.resume();
        await pumpEventQueue();
        expect(out, <String>['SchedNote']);
        from.add(const SchedJobEnded(SchedJobCancelled()));
        await pumpEventQueue();
        expect((out.last, relay.over), ('SchedJobEnded', true));
        await sub.cancel();
      },
    );
  });

  group('cross-generation local memory & worktree admission', () {
    test('local admission refreshes live memory before granting a queued run '
        'when free memory dropped after admission', () async {
      int freeMb = 10000;
      final SchedDaemon d = await startDaemon(
        slots: 1,
        budgetMb: 10000,
        memoryProbe: (Set<int> _) => (freeMb: freeMb, heldMb: 0),
        scanEvery: const Duration(hours: 1),
      );
      final SchedClient c = await connect();
      final SchedLease first = await c.lease(leaseReq('first', bookMb: 6000));
      // Second lease is admitted while freeMb is still high (10000 MB),
      // waiting only on the single slot.
      final Future<SchedLease> second = c.lease(
        leaseReq('second', bookMb: 6000),
      );
      await _until(
        () => d.debugWorld().jobs.length == 2,
        what: 'second lease queued',
      );
      // External memory drops before the first lease finishes (and before
      // any periodic scan tick).
      freeMb = 4000;
      await first.release();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(
        d.debugWorld().running,
        isEmpty,
        reason:
            'freeMb=4000 leaves ~6400 MB taken by others; 6400 + 6000 > 10000',
      );
      // Close client cleanly so the queued future rejects inside catchError.
      final Future<Object?> rejected = second.then<Object?>(
        (SchedLease l) => l,
        onError: (Object e) => e,
      );
      await c.close();
      clients.remove(c);
      expect(await rejected, isA<SchedFailed>());
    });

    test('retiring and successor daemons share local memory budget atomically '
        'even with compat off', () async {
      final SchedDaemon d1 = await startDaemon(
        slots: 2,
        budgetMb: 10000,
        compat: false,
      );
      final SchedClient c1 = await connect();
      final SchedLease l1 = await c1.lease(leaseReq('old-gen', bookMb: 6000));
      await retire(d1);

      final SchedDaemon d2 = await startDaemon(
        slots: 2,
        budgetMb: 10000,
        compat: false,
      );
      final SchedClient c2 = await connect();
      final Future<SchedLease> l2 = c2.lease(leaseReq('new-gen', bookMb: 6000));
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(
        d2.debugWorld().running,
        isEmpty,
        reason: '6000 (d1) + 6000 (d2) > 10000 even with compat off',
      );
      await l1.release();
      await d1.done.timeout(const Duration(seconds: 10));
      final SchedLease got = await l2.timeout(const Duration(seconds: 10));
      expect(d2.debugWorld().nodes.first.foreignBookedMb, 0);
      await got.release();
    });

    test(
      'two distinct active grant files sharing a slot index are both counted '
      'against memory budget and slots',
      () async {
        final File aAlive = File('${tmp.path}/grant-101xaaaaaaaa.alive');
        final File bAlive = File('${tmp.path}/grant-102xbbbbbbbb.alive');
        final RandomAccessFile aLock = schedTryLock(aAlive)!;
        final RandomAccessFile bLock = schedTryLock(bAlive)!;
        final Object ownerA = Object();
        final Object ownerB = Object();
        schedProcessLocks[schedLockKey(aAlive)] = ownerA;
        schedProcessLocks[schedLockKey(bAlive)] = ownerB;
        bool bClosed = false;
        addTearDown(() {
          schedProcessLocks.remove(schedLockKey(aAlive));
          schedProcessLocks.remove(schedLockKey(bAlive));
          aLock.closeSync();
          if (!bClosed) bLock.closeSync();
        });

        File('${tmp.path}/grant-101xaaaaaaaa-t1.lock').writeAsStringSync('');
        File('${tmp.path}/grant-101xaaaaaaaa-t1.json').writeAsStringSync(
          '{"pid":101,"startedAt":1,"label":"sched: a","cwd":"","capMb":4000,'
          '"slot":0}',
        );
        File('${tmp.path}/grant-102xbbbbbbbb-t1.lock').writeAsStringSync('');
        File('${tmp.path}/grant-102xbbbbbbbb-t1.json').writeAsStringSync(
          '{"pid":102,"startedAt":1,"label":"sched: b","cwd":"","capMb":4000,'
          '"slot":0}',
        );

        final SchedDaemon d = await startDaemon(
          slots: 3,
          budgetMb: 10000,
          compat: false,
        );
        await _until(() => d.debugWorld().nodes.first.foreignBookedMb == 8000);
        expect(d.debugWorld().nodes.first.foreignSlots, 2);

        final SchedClient c = await connect();
        final Future<SchedLease> blocked = c.lease(
          leaseReq('third', bookMb: 4000),
        );
        await Future<void>.delayed(const Duration(milliseconds: 250));
        expect(
          d.debugWorld().running,
          isEmpty,
          reason: '8000 + 4000 > 10000 across two foreign grants',
        );

        // Release one issuer: 4000 remains, so 4000 + 4000 <= 10000 fits.
        schedProcessLocks.remove(schedLockKey(bAlive));
        bClosed = true;
        bLock.closeSync();
        final SchedLease got = await blocked.timeout(
          const Duration(seconds: 10),
        );
        await got.release();
      },
    );

    test('successor daemon respects worktree exclusivity held by a retiring '
        'daemon even with spare slots and memory', () async {
      final String wt = '${tmp.path}/wt-a';
      Directory(wt).createSync(recursive: true);

      final SchedDaemon d1 = await startDaemon(
        slots: 2,
        budgetMb: 20000,
        compat: false,
      );
      final SchedClient c1 = await connect();
      final SchedLease l1 = await c1.lease(
        leaseReq(
          'old-wt',
          bookMb: 4000,
          worktreeRoot: wt,
          worktreeExclusive: true,
        ),
      );
      await retire(d1);

      final SchedDaemon d2 = await startDaemon(
        slots: 2,
        budgetMb: 20000,
        compat: false,
      );
      final SchedClient c2 = await connect();
      final Future<SchedLease> l2 = c2.lease(
        leaseReq(
          'new-wt',
          bookMb: 4000,
          worktreeRoot: wt,
          worktreeExclusive: true,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(
        d2.debugWorld().running,
        isEmpty,
        reason: 'same worktree is already held exclusively by retiring daemon',
      );

      await l1.release();
      await d1.done.timeout(const Duration(seconds: 10));
      final SchedLease got = await l2.timeout(const Duration(seconds: 10));
      await got.release();
    });
  });
}

/// A client whose scheduler a test speaks for.
class _Scripted implements SchedClient {
  final List<_ScriptedJob> jobs = <_ScriptedJob>[];

  @override
  String? get off => null;
  @override
  bool get lost => false;
  @override
  bool handedOver = false;
  @override
  set since(DateTime? at) {}

  @override
  SchedJobHandle submit(SchedJobRequest request) {
    final _ScriptedJob job = _ScriptedJob(request);
    jobs.add(job);
    return job;
  }

  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ScriptedJob implements SchedJobHandle {
  _ScriptedJob(this.request);
  final SchedJobRequest request;
  final StreamController<SchedJobEvent> stream =
      StreamController<SchedJobEvent>();

  @override
  String get id => 'j';
  @override
  Stream<SchedJobEvent> get events => stream.stream;

  void batch(
    String task,
    List<int> units, {
    required String node,
    String? infra,
  }) => stream
    ..add(SchedRemoteStarted(task: task, node: node, slot: 0, units: units))
    ..add(
      SchedRemoteDone(
        task: task,
        node: node,
        exitCode: 0,
        ran: Duration.zero,
        infra: infra,
      ),
    );

  void end(Exception why) => stream.add(SchedJobEnded(why));

  // Too late for the scheduler: it has given the job back.
  @override
  void more(List<SchedUnit> units, {Map<int, String> avoid = const {}}) {}
  @override
  void cancel() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
