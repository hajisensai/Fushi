import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:test/test.dart';

import '../../tool/sched/sched_auto_gate.dart';
import '../../tool/sched/sched_client.dart';
import '../../tool/sched/sched_cloud_box.dart';
import '../../tool/sched/sched_cloud_standing.dart';
import '../../tool/sched/sched_daemon.dart';
import '../../tool/sched/sched_dist_job.dart' show kSchedUnavailableExit;
import '../../tool/sched/sched_entry.dart';
import '../../tool/sched/sched_health.dart';
import '../../tool/sched/sched_launch.dart';
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_peaks.dart' show kSchedPeaksFile;
import '../../tool/sched/sched_node_wary.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/sched/sched_remote.dart';
import '../../tool/sched/sched_remote_cloud.dart'
    show
        CloudLink,
        CloudSchedRemote,
        SchedCloudArrivals,
        kSchedCloudArrival,
        kSchedCloudStart,
        kSchedCloudWakePatience,
        SchedWakeable,
        schedAssistRuns,
        schedCloudConfigPath,
        schedCodexConfigPath;
import '../../tool/sched/sched_remote_nodes.dart';
import '../../tool/sched/sched_work.dart';
import '../../tool/sched/sched_worker_scripts.dart';
import '../../tool/sched/sched_worker_config.dart'
    show DistMemShort, DistWorkerConfig;
import '../../tool/test_flow/heavy_scope_rule.dart';
import '../../tool/test_flow/dist_fault_ledger.dart';
import '../../tool/test_flow/dist_plan.dart'
    show
        DistPlatform,
        distHostPlatform,
        kDistHostExecutables,
        kDistRestartManager,
        kDistSuiteOverheadMs;
import '../../tool/test_flow/heavy_workspace_run.dart';
import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/heavy_history.dart' show heavyPadMb;
import '../../tool/test_flow/dist_snapshot.dart' show GitCheckout;
import '../../tool/test_flow/heavy_commands.dart' show heavyGuestRepo;
import '../../tool/test_flow/heavy_guest_snapshot.dart' show heavyGuestSource;
import '../../tool/test_flow/heavy_project_consent.dart';

// The daemon runs in this process on a private FUSHI_HEAVY_DIR (never the
// machine's real state directory), with an injected placement policy and
// fake remote nodes; clients talk to it over real loopback sockets.
/// 每条都真起一个守护进程，合在一个文件里要近两分钟。
enum SchedDaemonPart {
  /// 本机的槽位与内存、远端余量、连接诊断。
  leases,

  /// 交来的作业，与守护进程换代、收尾。
  jobs,
}

/// 本机的槽位与内存、远端余量、连接诊断。
void main() => schedDaemonTests(SchedDaemonPart.leases);

void schedDaemonTests(SchedDaemonPart part) {
  late Directory tmp;
  final List<SchedDaemon> daemons = <SchedDaemon>[];
  final List<SchedClient> clients = <SchedClient>[];
  final List<Process> children = <Process>[];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('sched_daemon_test');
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
    for (final Process p in children) {
      p.kill();
      await p.exitCode;
    }
    children.clear();
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // A lock still closing on Windows; the OS temp cleaner gets it.
    }
  });

  String configPath() => '${tmp.path}/workers.json';

  Map<String, String> env() => <String, String>{
    'FUSHI_HEAVY_DIR': tmp.path,
    'FUSHI_DIST_CONFIG': configPath(),
    kSchedScopeEnv: kSchedScopeTest,
  };

  Future<SchedDaemon> startDaemon({
    SchedPlaceFn? place,
    SchedEtaFn? eta,
    List<SchedRemote> remotes = const <SchedRemote>[],
    SchedRemotesFn? remotesOf,
    int slots = 1,
    int? budgetMb,
    SchedMemoryProbe? memoryProbe,
    bool compat = true,
    Duration probeEvery = const Duration(hours: 1),
    Duration busyBackoff = kSchedBusyBackoff,
    Duration prepareLeast = kSchedPrepareLeast,
    Duration quarantineFor = kSchedQuarantineFor,
    Duration remoteIdleRelease = kSchedRemoteIdleRelease,
    Duration stalledFor = kSchedStalledFor,
    Duration congestedFor = kSchedCongestedFor,
    Duration? grantTaken,
    List<String> localCaps = const <String>['golden'],
    Set<String> localExes = const <String>{},
    Duration scanEvery = const Duration(milliseconds: 100),
    String stateName = 'sched',
    SchedOfficialScriptsFn? officialScripts,
    String? Function()? stepProcessesWhy,
    void Function(String line)? onLog,
    bool drivesRemotes = true,
    bool released = true,
    SchedAutoGateFn? autoGate,
    Map<String, Object?> config = const <String, Object?>{},
    DateTime Function()? clock,
    Map<String, String> machine = const <String, String>{},
    Duration healthEvery = kSchedHealthEvery,
    SchedHealthSend? healthSend,
  }) async {
    if (remotes.isNotEmpty || remotesOf != null) {
      File(configPath()).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'workers': <Object?>[
            <String, Object?>{
              'name': 'self',
              'kind': 'local',
              'os': 'windows',
              'capabilities': localCaps,
            },
          ],
          ...config,
        }),
      );
    }
    final SchedDaemon d = SchedDaemon(
      stateDir: Directory('${tmp.path}/$stateName'),
      heavyDir: tmp,
      environment: <String, String>{...env(), ...machine},
      healthEvery: healthEvery,
      healthSend: healthSend,
      released: released,
      place: place ?? _GreedyPolicy().call,
      eta: eta ?? _noEta,
      remotes:
          remotesOf ??
          (String _) => <SchedRemoteEntry>[
            for (final SchedRemote r in remotes) _entry(r),
          ],
      localExecutables: () async => localExes,
      localSlots: slots,
      localBudgetMb: budgetMb,
      budgetUnlimited: budgetMb == null,
      memoryProbe: memoryProbe,
      compat: compat,
      scanEvery: scanEvery,
      probeEvery: probeEvery,
      busyBackoff: busyBackoff,
      prepareLeast: prepareLeast,
      // A placement of a test's own goes with batches of its own.
      unitsWhenReady: identical(place, schedPlace)
          ? schedUnitsWhenReady
          : (
              SchedWorld w,
              String task, {
              SchedWorldExtras extras = const SchedWorldExtras(),
            }) =>
                w.running.firstWhere((SchedRunning r) => r.task == task).units,
      quarantineFor: quarantineFor,
      remoteIdleRelease: remoteIdleRelease,
      stalledFor: stalledFor,
      congestedFor: congestedFor,
      // The clients of these tests never say that they took a slot. Where the
      // test moves the clock, by minutes at once, the next look (every 100 ms of
      // real time) would take it back from them, before or after what the test
      // does next: as fast as the machine is (BUG-6921).
      grantTaken:
          grantTaken ??
          (clock == null ? kSchedGrantTaken : const Duration(days: 365)),
      officialScripts: officialScripts,
      autoGate: autoGate,
      clock: clock,
      stepProcessesWhy: stepProcessesWhy ?? () => null,
      onLog: onLog,
      drivesRemotes: drivesRemotes,
    );
    await d.start();
    daemons.add(d);
    return d;
  }

  Future<SchedClient> connect([Map<String, String>? environment]) async {
    final SchedClient c = await SchedClient.connect(
      purpose: 'test',
      environment: environment ?? env(),
    );
    clients.add(c);
    return c;
  }

  /// The journal says how long getting ready from nothing took on each node
  /// (ms); before the daemon starts.
  void measured(Map<String, int> prepareMs) {
    final int us = DateTime.now().microsecondsSinceEpoch;
    File('${tmp.path}/sched/tasks.jsonl')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        <String>[
          for (final MapEntry<String, int> e in prepareMs.entries)
            for (int i = 0; i < 5; i++)
              jsonEncode(<String, Object?>{
                'node': e.key,
                'kind': 'test',
                'queuedUs': us,
                'startedUs': us,
                'endedUs': us,
                'exit': 0,
                'prepareMs': e.value,
                'fresh': true,
              }),
          '',
        ].join('\n'),
      );
  }

  SchedLeaseRequest leaseReq(
    String label, {
    String? runKey,
    Duration? waitMax,
    int bookMb = 1000,
    HeavyKind kind = HeavyKind.test,
    String? urgent,
  }) => SchedLeaseRequest(
    compile: heavyCompileForKind(kind),
    urgent: urgent,
    kind: kind,
    label: label,
    cwd: tmp.path,
    worktreeRoot: null,
    bookMb: bookMb,
    capMb: bookMb,
    worktreeExclusive: false,
    runKey: runKey,
    waitMax: waitMax,
  );

  SchedJobRequest jobReq(
    int units, {
    bool localAllowed = true,
    bool remote = true,
    Duration? maxRun,
    Duration? waitMax,
    String? prepareKey,
    Set<String>? nodes,
    List<SchedUnit>? unitList,
    SchedJobKind kind = SchedJobKind.test,
    SchedWork work = const SchedTestWork(package: 'fushi'),
    SchedPriority priority = SchedPriority.normal,
    int bookMb = 1000,
    int capMb = 1000,
    int weightMs = 1000,
    String? projectRoot,
    SchedSnapshot? snapshot,
    String? urgent,
  }) => SchedJobRequest(
    urgent: urgent,
    kind: kind,
    label: 'job',
    cwd: tmp.path,
    worktreeRoot: projectRoot,
    units:
        unitList ??
        <SchedUnit>[
          for (int i = 0; i < units; i++)
            SchedUnit(id: i, path: 'test/u${i}_test.dart', weightMs: weightMs),
        ],
    work: work,
    localBookMb: bookMb,
    localCapMb: capMb,
    localAllowed: localAllowed,
    worktreeExclusive: false,
    nodes: nodes,
    snapshot: remote
        ? snapshot ??
              SchedSnapshot(
                repoRoot: tmp.path,
                commit: 'c',
                base: 'b',
                tree: 't',
                guest: kind == SchedJobKind.guest,
              )
        : null,
    flutterVersion: '3.50.0',
    prepareKey: prepareKey,
    maxRun: maxRun,
    waitMax: waitMax,
    priority: priority,
  );

  /// Collects a job's events as they come.
  List<SchedJobEvent> collect(SchedJobHandle h) {
    final List<SchedJobEvent> out = <SchedJobEvent>[];
    h.events.listen(out.add);
    return out;
  }

  /// The grant lock files in the heavy directory.
  List<File> grantFiles() => tmp.listSync().whereType<File>().where((File f) {
    final String name = f.uri.pathSegments.last;
    return name.startsWith(kSchedGrantFilePrefix) && name.endsWith('.lock');
  }).toList();

  void budgetTests() {
    test('memory that others took is booked: the run waits, says why, and '
        'starts when it is there', () async {
      int free = 5000;
      final List<String> log = <String>[];
      final SchedDaemon d = await startDaemon(
        slots: 2,
        budgetMb: 10000,
        place: schedPlace,
        memoryProbe: (Set<int> _) => (freeMb: free, heldMb: 0),
        onLog: log.add,
      );
      final SchedClient c = await connect();
      final Future<SchedLease> next = c.lease(leaseReq('test', bookMb: 7680));
      // 10000 - (5000 - 512), in steps of 256.
      await _until(() => d.debugWorld().nodes.first.foreignBookedMb == 5376);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(d.debugWorld().running, isEmpty);
      expect(
        log.where((String l) => l.contains(' event memory ')).single,
        contains('5376 of 10000 MB taken by what is no scheduled run'),
      );
      free = 9000;
      final SchedLease got = await next.timeout(const Duration(seconds: 20));
      await got.release();
    });

    test('what its own runs hold is theirs, not somebody else\'s', () async {
      int free = 9500;
      int held = 0;
      Set<int> asked = <int>{};
      final SchedDaemon d = await startDaemon(
        slots: 2,
        budgetMb: 10000,
        place: schedPlace,
        memoryProbe: (Set<int> holders) {
          asked = holders;
          return (freeMb: free, heldMb: held);
        },
      );
      final SchedClient c = await connect();
      final SchedLease one = await c.lease(leaseReq('one', bookMb: 6000));
      free = 5500;
      held = 4000;
      await _until(() => asked.isNotEmpty);
      expect(asked, <int>{pid}, reason: 'the client that runs it');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(d.debugWorld().nodes.first.foreignBookedMb, lessThan(1024));
      final SchedLease two = await c
          .lease(leaseReq('two', bookMb: 3000))
          .timeout(const Duration(seconds: 20));
      await one.release();
      await two.release();
    });
  }

  if (part == SchedDaemonPart.leases) {
    group(
      'the budget is what this machine really has left (BUG-7006)',
      budgetTests,
    );
  }

  void heldGrantTests() {
    test('a lease its holder still runs counts on the next daemon, compat '
        'off too, until it is released', () async {
      final SchedDaemon d1 = await startDaemon(
        slots: 2,
        budgetMb: 10000,
        place: schedPlace,
      );
      final SchedClient c1 = await connect();
      final SchedLease orphan = await c1.lease(
        leaseReq('orphan', bookMb: 6000),
      );
      expect(grantFiles(), hasLength(1));
      expect(
        schedProcessLocks[schedLockKey(grantFiles().single)],
        isA<SchedGrantHold>(),
        reason: 'the holder, not the daemon, holds it',
      );
      await d1.stop();
      daemons.remove(d1);
      final SchedDaemon d2 = await startDaemon(
        slots: 2,
        budgetMb: 10000,
        place: schedPlace,
        compat: false,
      );
      await _until(() => d2.debugWorld().nodes.first.foreignSlots == 1);
      expect(d2.debugWorld().nodes.first.foreignBookedMb, 6000);
      final SchedClient c2 = await connect();
      final Future<SchedLease> next = c2.lease(leaseReq('next', bookMb: 6000));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(
        d2.debugWorld().running,
        isEmpty,
        reason: '6000 + 6000 > 10000 while the orphan still runs',
      );
      await orphan.release();
      final SchedLease got = await next.timeout(const Duration(seconds: 20));
      expect(d2.debugWorld().nodes.first.foreignSlots, 0);
      expect(grantFiles(), hasLength(1), reason: "only next's own grant");
      await got.release();
      await _until(() => grantFiles().isEmpty);
    });

    test('a grant file nobody holds is deleted, not counted', () async {
      File('${tmp.path}/grant-1x0badf00d-t9.lock').writeAsStringSync('');
      File('${tmp.path}/grant-1x0badf00d-t9.json').writeAsStringSync(
        '{"pid":1,"startedAt":1,"label":"dead","cwd":"","capMb":9000,'
        '"slot":0}',
      );
      final SchedDaemon d = await startDaemon(slots: 2, budgetMb: 10000);
      await _until(() => grantFiles().isEmpty);
      expect(
        File('${tmp.path}/grant-1x0badf00d-t9.json').existsSync(),
        isFalse,
      );
      expect(d.debugWorld().nodes.first.foreignBookedMb, 0);
    });

    test('a grant not taken yet counts while its issuer is alive, compat '
        'off (review of #4694: between the grant message and the '
        "holder's lock a retiring daemon's successor deleted it and booked "
        'it again)', () async {
      final File alive = File('${tmp.path}/grant-7x1234abcd.alive');
      final RandomAccessFile issuer = schedTryLock(alive)!;
      final Object owner = Object();
      schedProcessLocks[schedLockKey(alive)] = owner;
      final File lock = File('${tmp.path}/grant-7x1234abcd-t1.lock')
        ..writeAsStringSync('');
      File('${tmp.path}/grant-7x1234abcd-t1.json').writeAsStringSync(
        '{"pid":7,"startedAt":1,"label":"on its way","cwd":"","capMb":9000,'
        '"slot":0}',
      );
      final SchedDaemon d = await startDaemon(
        slots: 2,
        budgetMb: 10000,
        compat: false,
      );
      await _until(() => d.debugWorld().nodes.first.foreignSlots == 1);
      expect(d.debugWorld().nodes.first.foreignBookedMb, 9000);
      expect(lock.existsSync(), isTrue);
      // The issuer is gone: nobody will take it.
      schedProcessLocks.remove(schedLockKey(alive));
      issuer.closeSync();
      await _until(() => !lock.existsSync() && !alive.existsSync());
      await _until(() => d.debugWorld().nodes.first.foreignSlots == 0);
    });

    test('its health: what goes wrong is on record, the next one goes on '
        'from it, and it is sent until taken', () async {
      DateTime now = DateTime(2026, 12, 31, 12);
      final _PushRemote node = _PushRemote('cloud-1');
      int sends = 0;
      bool taken = false;
      Future<SchedDaemon> start() => startDaemon(
        remotes: <SchedRemote>[node],
        clock: () => now,
        healthEvery: Duration.zero,
        healthSend: () async {
          sends++;
          return taken;
        },
      );
      final File file = File('${tmp.path}/sched/health.json');
      Map<String, Object?> health() =>
          jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      List<String> open() => <String>[
        for (final Object? e in health()['episodes']! as List<Object?>)
          if ((e! as Map<String, Object?>)['endedMs'] == null)
            '${(e as Map<String, Object?>)['rule']} ${e['target']}',
      ];
      Future<void> later(Duration by) async {
        now = now.add(by);
        await _until(() => health()['atMs'] == now.millisecondsSinceEpoch);
      }

      SchedDaemon d = await start();
      await _until(() => node.onPushed != null);
      for (int i = 0; i < kSchedHealthStalls; i++) {
        node.onPushed!(stalled: true);
      }
      // A unit given back as failed where it never was.
      final SchedClient c = await connect();
      final SchedJobHandle h = c.submit(jobReq(4, remote: false));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
      final SchedRunLocal run = ev.whereType<SchedRunLocal>().first;
      expect(h.localBegan(run.task), isTrue);
      final int mine = run.units.first;
      h.more(
        const <SchedUnit>[],
        avoid: <int, String>{for (int i = 0; i < 4; i++) i: 'mac'},
      );
      // Nor does one say so that another scheduler had before: there it was.
      final SchedJobHandle rest = c.submit(
        schedRequestWith(jobReq(4, remote: false), <String, Object?>{
          'soFar': const SchedSoFar().toJson(),
        }),
      );
      collect(rest);
      rest.more(
        const <SchedUnit>[],
        avoid: <int, String>{for (int i = 0; i < 4; i++) i: 'mini'},
      );
      await _until(
        () => d.debugWorld().jobs.any(
          (SchedJob j) => j.avoid.containsKey('mini'),
        ),
      );
      rest.cancel();
      await _until(() => d.debugWorld().jobs.length == 1);
      h.more(const <SchedUnit>[], avoid: <int, String>{mine: 'local'});
      await _until(() => open().length == 2);
      expect(open(), <String>['push-stuck cloud', 'phantom-failure mac']);

      // Its slot, held by a client that has let go of its grant.
      final File g = grantFiles().first;
      (schedProcessLocks[schedLockKey(g)]! as SchedGrantHold).release();
      for (int i = 0; i < 8; i++) {
        await later(const Duration(minutes: 1));
      }
      expect(open(), contains('slot-idle local'));

      // Not taken: later again, not at every look.
      await _until(() => sends > 0);
      final int before = sends;
      await later(const Duration(minutes: 1));
      expect(sends, before);
      taken = true;
      for (int i = 0; i < 40 && sends == before; i++) {
        await later(const Duration(minutes: 1));
      }
      expect(sends, before + 1);

      await d.stop();
      expect(health()['stopped'], isNotNull);
      final Object? source = health()['source'];
      node.onPushed = null;
      d = await start();
      await _until(() => node.onPushed != null);
      expect(health()['source'], source);
      expect(health()['stopped'], isNull);
      expect(open(), contains('push-stuck cloud'));
    });

    test('its health: nothing of a private scheduler, and a record that '
        'cannot be written is in nobody\'s way', () async {
      await startDaemon(
        stateName: 'dev',
        released: false,
        healthEvery: Duration.zero,
      );
      expect(File('${tmp.path}/dev/health.json').existsSync(), isFalse);
      Directory('${tmp.path}/sched/health.json').createSync(recursive: true);
      final List<String> said = <String>[];
      await startDaemon(healthEvery: Duration.zero, onLog: said.add);
      await _until(() => said.any((String l) => l.contains('health.json')));
      final SchedClient c = await connect();
      final SchedJobHandle h = c.submit(jobReq(1, remote: false));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
      expect(said.where((String l) => l.contains('health.json')), hasLength(1));
    });

    test('a grant its holder never took goes with its task', () async {
      final SchedDaemon d = await startDaemon();
      final SchedClient c = await connect();
      final SchedJobHandle h = c.submit(jobReq(1, remote: false));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
      final File g = grantFiles().single;
      expect(schedProcessLocks[schedLockKey(g)], isNull);
      await c.close();
      clients.remove(c);
      await _until(() => d.debugWorld().running.isEmpty);
      await _until(() => grantFiles().isEmpty);
      expect(schedGrantJson(g).existsSync(), isFalse);
    });

    test("a job's local task holds its grant until its localDone", () async {
      final SchedDaemon d = await startDaemon();
      final SchedClient c = await connect();
      final SchedJobHandle h = c.submit(jobReq(1, remote: false));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
      final SchedRunLocal run = ev.whereType<SchedRunLocal>().single;
      expect(h.localBegan(run.task), isTrue);
      expect(grantFiles(), hasLength(1));
      expect(
        schedProcessLocks[schedLockKey(grantFiles().single)],
        isA<SchedGrantHold>(),
      );
      expect(
        d.debugWorld().nodes.first.foreignSlots,
        0,
        reason: "the daemon's own task is not foreign",
      );
      h.localDone(run.task, exitCode: 0);
      await _until(() => grantFiles().isEmpty);
    });
  }

  if (part == SchedDaemonPart.leases) {
    group(
      'grants held by their work (2026-11-30: a daemon that died left its '
      'grants running unseen and the next one granted them again)',
      heldGrantTests,
    );
  }

  // 2026-12-31: a session's job was told that one of its suites cannot run
  // here, left, and was handed the only slot 30 ms later. Nobody ran anything
  // in it, and nobody else got it for 21 minutes.
  void freeSlotTests() {
    /// Another job gets the only slot, and runs.
    Future<void> nextRuns(SchedClient c) async {
      final SchedJobHandle next = c.submit(jobReq(1, remote: false));
      final List<SchedJobEvent> ev = collect(next);
      await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
      final String task = ev.whereType<SchedRunLocal>().single.task;
      expect(next.localBegan(task), isTrue);
      next.localDone(task, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
    }

    test('is free when the job is cancelled, its client still there; also '
        'where the scheduler has cloud machines of its own', () async {
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[_FakeRemote('r1')],
      );
      final SchedClient c = await connect();
      final SchedJobHandle h = c.submit(
        jobReq(
          0,
          nodes: <String>{'local'},
          unitList: const <SchedUnit>[
            SchedUnit(id: 1, path: 'test/a_test.dart', weightMs: 1000),
            SchedUnit(
              id: 2,
              path: 'test/b_test.dart',
              weightMs: 1000,
              capabilities: <String>{'no such thing'},
            ),
          ],
        ),
      );
      final List<SchedJobEvent> ev = <SchedJobEvent>[];
      h.events.listen((SchedJobEvent e) {
        ev.add(e);
        if (e is SchedUnplaceable) h.cancel();
      });
      await _until(() => ev.isNotEmpty);
      await nextRuns(c);
      expect(ev.whereType<SchedRunLocal>(), isEmpty);
      await _until(
        () => d.debugWorld().running.isEmpty && grantFiles().isEmpty,
      );
    });

    test('is free when nobody listens to the job any more', () async {
      await startDaemon();
      final SchedClient c = await connect();
      final Completer<void> got = Completer<void>();
      late final StreamSubscription<SchedJobEvent> sub;
      sub = c.submit(jobReq(1, remote: false)).events.listen((SchedJobEvent e) {
        if (e is SchedRunLocal) got.complete(sub.cancel());
      });
      await got.future;
      await nextRuns(c);
    });

    test('is free after a while when its client says nothing, and the job '
        'ends', () async {
      await startDaemon(grantTaken: const Duration(milliseconds: 300));
      final SchedClient deaf = await connect();
      final SchedJobHandle h = deaf.submit(jobReq(1, remote: false));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedJobEnded>().isNotEmpty);
      expect(
        '${ev.whereType<SchedJobEnded>().single.reason}',
        contains('was not taken'),
      );
      expect(h.localBegan(ev.whereType<SchedRunLocal>().single.task), isFalse);
      await nextRuns(await connect());
    });

    test('one that runs keeps it until it is done, cancelled or not', () async {
      final SchedDaemon d = await startDaemon(
        grantTaken: const Duration(milliseconds: 300),
      );
      final SchedClient c = await connect();
      final SchedJobHandle h = c.submit(jobReq(1, remote: false));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
      final String task = ev.whereType<SchedRunLocal>().single.task;
      expect(h.localBegan(task), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(d.debugWorld().running, hasLength(1));
      h.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(d.debugWorld().running, hasLength(1));
      h.localDone(task);
      await nextRuns(c);
    });
  }

  if (part == SchedDaemonPart.leases) {
    group('a local slot nobody took on', freeSlotTests);

    test(
      'a test of scripts runs beside the only slot, on a light lane',
      () async {
        await startDaemon(place: schedPlace, budgetMb: 12288);
        final SchedClient c = await connect();
        final SchedLease long = await c.lease(leaseReq('long', bookMb: 8192));
        SchedLeaseRequest guest(HeavyNeed n) => SchedLeaseRequest(
          compile: heavyCompileForKind(n.kind),
          kind: n.kind,
          label: 'node --test',
          cwd: tmp.path,
          worktreeRoot: null,
          bookMb: n.bookedMb,
          capMb: n.capMb,
          light: n.light,
          worktreeExclusive: n.worktreeExclusive,
        );
        final SchedLease script = await c
            .lease(guest(heavyWorkspaceNeed(scriptTest: true, takes: null)))
            .timeout(const Duration(seconds: 20));
        expect(script.slot, greaterThanOrEqualTo(kLightSlotBase));
        await script.release();
        await long.release();
      },
    );

    // Review of #4821: on a POSIX machine without perl no step process can
    // start, local or ssh; that is said once for the machine, not as every
    // remote node being unreachable.
    test('a machine that cannot start steps says so at start and in its '
        'status', () async {
      final List<String> logs = <String>[];
      const String why = 'this machine has no perl (test)';
      final SchedDaemon d = await startDaemon(
        stepProcessesWhy: () => why,
        onLog: logs.add,
      );
      final String line = schedNoStepsLine(why)!;
      expect(line, startsWith('this machine cannot start steps: $why'));
      expect(d.statusLines(), contains(line));
      expect(logs.where((String l) => l.endsWith(line)), hasLength(1));

      final SchedDaemon fine = await startDaemon(stateName: 'fine');
      expect(
        fine.statusLines().where((String l) => l.contains('cannot start')),
        isEmpty,
      );
      expect(schedNoStepsLine(null), isNull);
    });
  }

  void leaseTests() {
    test('granted, queued behind, handed on at release', () async {
      final SchedDaemon d = await startDaemon();
      final SchedClient a = await connect();
      final SchedClient b = await connect();
      final SchedLease la = await a.lease(leaseReq('a'));
      expect(la.slot, 0);
      expect(la.childEnvironment[kHeavyLeaseEnv], isNotEmpty);
      final List<SchedQueued> queued = <SchedQueued>[];
      final Future<SchedLease> fb = b.lease(leaseReq('b'), onQueue: queued.add);
      await _until(() => queued.isNotEmpty);
      expect(queued.first.why, contains('local slots busy'));
      expect(queued.first.ahead, 0);
      await la.release(exitCode: 0, peakMb: 700);
      final SchedLease lb = await fb.timeout(const Duration(seconds: 10));
      expect(lb.slot, 0);
      await lb.release(exitCode: 0);
      await _until(() => d.debugWorld().running.isEmpty);
      final List<String> journal = File(
        '${tmp.path}/sched/tasks.jsonl',
      ).readAsLinesSync();
      expect(journal, hasLength(2));
      expect(jsonDecode(journal.first), containsPair('peakMb', 700));
    });

    test('getting ready is measured, from nothing and from another commit '
        'apart, and kept over a restart (BUG-6450)', () async {
      final _FakeCloud one = _FakeCloud('cloud-1')
        ..readyTakes = const Duration(milliseconds: 1500);
      SchedNode at(SchedDaemon d, String node) =>
          d.debugWorld().nodes.firstWhere((SchedNode n) => n.name == node);
      final SchedDaemon d = await startDaemon(
        place: _GreedyPolicy(remoteFirst: true).call,
        remotes: <SchedRemote>[one, _FakeCloud('cloud-2')..away = true],
      );
      final SchedClient c = await SchedClient.connect(
        purpose: 'dist_test$kSchedCloudPurposeSuffix',
        environment: env(),
      );
      clients.add(c);
      Future<void> batch() async {
        collect(c.submit(jobReq(1, localAllowed: false)));
        await _until(() => one.running.isNotEmpty);
        // A suite of 1 s: getting ready does not make the node look slow.
        expect(at(d, 'cloud-1').speed, lessThan(1.4));
        one.finish(0, exitCode: 0);
        await _until(() => one.running.isEmpty);
      }

      await batch();
      expect(at(d, 'cloud-2').freshPrepareMs, inInclusiveRange(1400, 9000));
      expect(at(d, 'cloud-2').prepareMs, isNull);
      one
        ..warmOf = ((int _) => 'another')
        ..readyTakes = const Duration(milliseconds: 100);
      await batch();
      expect(at(d, 'cloud-1').prepareMs, inInclusiveRange(80, 5000));
      await _until(() => d.debugWorld().running.isEmpty);
      await d.stop();
      daemons.remove(d);
      final SchedDaemon next = await startDaemon(
        remotes: <SchedRemote>[_FakeCloud('cloud-3')],
      );
      expect(at(next, 'cloud-3').freshPrepareMs, greaterThanOrEqualTo(1400));
      expect(at(next, 'cloud-3').prepareMs, greaterThanOrEqualTo(80));
    });

    test('a machine long at getting ready keeps nobody waiting: the others '
        'have its units, and the job ends without it (BUG-6865)', () async {
      final _FakeRemote slow = _FakeRemote('slow')
        ..readyTakes = const Duration(seconds: 40);
      // In use by another run until `slow` is at it.
      final _FakeRemote fast = _FakeRemote('fast')
        ..autoFinish = true
        ..elsewhere[0] = 'another run';
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[slow, fast],
      );
      final SchedClient c = await connect();
      await _until(
        () => d.debugWorld().nodes.any(
          (SchedNode n) => n.name == 'fast' && n.busySlots.isNotEmpty,
        ),
      );
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(3, localAllowed: false)),
      );
      await _until(() => d.debugWorld().running.isNotEmpty);
      final SchedRunning at = d.debugWorld().running.single;
      expect((at.node, at.preparing != null), ('slow', true));
      // Long past what it was expected to take.
      d.debugLatePreparing(at.task, const Duration(minutes: 5));
      fast.elsewhere.clear();
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      // It gets ready for whoever comes next (BUG-6949).
      expect(slow.kills, isEmpty);
      expect(slow.runCount, 0);
      expect(fast.batchSizes.fold<int>(0, (int a, int b) => a + b), 3);
    });

    test(
      'a machine whose job is over while it gets ready goes on, and is ready '
      'for the next one (BUG-6949)',
      () async {
        final _FakeRemote one = _FakeRemote('one')
          ..readyTakes = const Duration(seconds: 2);
        one.warmOf = (int _) => one.readied;
        final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[one]);
        final SchedClient c = await connect();
        SchedNode node() =>
            d.debugWorld().nodes.firstWhere((SchedNode n) => n.name == 'one');
        final SchedJobHandle h = c.submit(jobReq(2, localAllowed: false));
        collect(h);
        await _until(() => one.readies.isNotEmpty);
        h.cancel();
        await _until(() => d.debugWorld().jobs.isEmpty);
        final SchedRunning left = d.debugWorld().running.single;
        expect(left.units, isEmpty);
        expect(one.readied, isNull);
        // Whoever is planned for meanwhile counts on what it is getting ready.
        expect(node().warm, <int, String>{0: 'c'});
        await _until(() => d.debugWorld().running.isEmpty);
        expect(one.kills, isEmpty);
        expect((one.runCount, node().healthy), (0, true));
        expect(node().warm, <int, String>{0: 'c'});
        final Map<String, Object?> said =
            jsonDecode(
                  File('${tmp.path}/sched/tasks.jsonl').readAsLinesSync().last,
                )
                as Map<String, Object?>;
        expect(said['outcome'], 'cancelled');
        expect(said['prepareMs'], greaterThanOrEqualTo(1900));
      },
    );

    for (final (String what, Object thrown) in <(String, Object)>[
      (
        'a failure it names',
        const SchedRemoteFailure(SchedRemoteFailureKind.other, 'gone'),
      ),
      ('any other', StateError('gone')),
    ]) {
      test('what goes wrong for a job that is over says nothing of the '
          'machine: $what (BUG-6969)', () async {
        Future<({SchedNode node, String? infra})> after({
          required bool over,
        }) async {
          final String state = over ? 'over' : 'waits';
          final _FakeRemote one = _FakeRemote('one$state')
            ..readyTakes = const Duration(milliseconds: 500)
            ..readyThrows = thrown;
          final SchedDaemon d = await startDaemon(
            stateName: state,
            remotes: <SchedRemote>[one],
          );
          final SchedClient c = await schedConnectAt(
            Directory('${tmp.path}/$state'),
            purpose: 'test',
            distConfig: configPath(),
          );
          clients.add(c);
          SchedNode node() => d.debugWorld().nodes.firstWhere(
            (SchedNode n) => n.name == one.name,
          );
          // Enough of them that the node is given up on.
          for (int i = 0; i < 8 && node().healthy; i++) {
            final int had = one.readies.length;
            final SchedJobHandle h = c.submit(jobReq(1, localAllowed: false));
            collect(h);
            await _until(() => one.readies.length > had);
            if (over) h.cancel();
            await _until(() => d.debugWorld().running.isEmpty);
            h.cancel();
            await _until(() => d.debugWorld().jobs.isEmpty);
          }
          final Map<String, Object?> said =
              jsonDecode(
                    File(
                      '${tmp.path}/$state/tasks.jsonl',
                    ).readAsLinesSync().last,
                  )
                  as Map<String, Object?>;
          return (node: node(), infra: said['infra'] as String?);
        }

        final ({SchedNode node, String? infra}) over = await after(over: true);
        expect(over.infra, startsWith('other: '));
        expect(over.infra, contains('gone'));
        expect(over.node.healthy, isTrue, reason: over.node.unhealthyWhy);
        // The same for a job that waits for it does.
        expect((await after(over: false)).node.healthy, isFalse);
      });
    }

    test('nor does it go on for a daemon that leaves (BUG-6949)', () async {
      final _FakeRemote one = _FakeRemote('one')
        ..readyTakes = const Duration(seconds: 40);
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[one]);
      final SchedClient c = await connect();
      final SchedJobHandle h = c.submit(jobReq(1, localAllowed: false));
      collect(h);
      await _until(() => one.readies.isNotEmpty);
      h.cancel();
      await _until(() => d.debugWorld().jobs.isEmpty);
      expect(one.kills, isEmpty);
      await d.stop();
      daemons.remove(d);
      expect(one.kills, <int>[0]);
    });

    test('a machine made for a session is one like the others, and books what '
        'batches take on the cloud machines (BUG-6949)', () async {
      final String key = schedMemKey(SchedJobKind.test, null);
      File('${tmp.path}/$kSchedPeaksFile').writeAsStringSync(
        <String>[
          for (int i = 0; i < 20; i++)
            jsonEncode(<String, Object?>{
              'node': 'cloud-1',
              'memKey': key,
              'peakMb': 9000,
              'endedUs': DateTime.now().microsecondsSinceEpoch,
            }),
          '',
        ].join('\n'),
      );
      SchedNode here(SchedDaemon d) =>
          d.debugWorld().nodes.firstWhere((SchedNode n) => n.local);
      final SchedDaemon own = await startDaemon(stateName: 'own');
      expect(here(own).attended, isTrue);
      expect(here(own).timePrice, kSchedLocalTimePrice);
      expect(here(own).measuredMb[key], isNull);
      final SchedDaemon made = await startDaemon(
        stateName: 'made',
        budgetMb: 9500,
        machine: const <String, String>{'CLAUDE_CODE_REMOTE': 'true'},
      );
      expect(here(made).attended, isFalse);
      expect(here(made).timePrice, 1);
      // A tenth more than they took, but never more than there is.
      expect(here(made).measuredMb[key], 9500);
    });

    test('an idle cloud machine is kept while they were wanted again after '
        'such lulls (BUG-6949)', () async {
      Future<int> expected({required bool lull}) async {
        final String state = lull ? 'lull' : 'none';
        final int now = DateTime.now().microsecondsSinceEpoch;
        const int minute = 60 * 1000000;
        File('${tmp.path}/$state/tasks.jsonl')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            <String>[
              for (final (int from, int to) in <(int, int)>[
                if (lull) (90, 80),
                (40, 30),
              ])
                jsonEncode(<String, Object?>{
                  'node': 'cloud-1',
                  'kind': 'test',
                  'queuedUs': now - from * minute,
                  'startedUs': now - from * minute,
                  'endedUs': now - to * minute,
                  'exit': 0,
                }),
              '',
            ].join('\n'),
          );
        final _FakeCloud one = _FakeCloud('cloud-1');
        final SchedDaemon d = await startDaemon(
          stateName: state,
          remotes: <SchedRemote>[one],
        );
        d.debugProbeAll();
        await _until(
          () => d.debugWorld().nodes.any(
            (SchedNode n) => n.cloud && n.healthy && n.flutterVersion != null,
          ),
        );
        d.debugProbeAll();
        return one.expected;
      }

      expect(await expected(lull: false), 0);
      expect(await expected(lull: true), greaterThan(0));
    });

    test(
      'a slot that never gets ready is stopped and rests (BUG-6865)',
      () async {
        final _FakeRemote stuck = _FakeRemote('stuck')
          ..readyTakes = const Duration(seconds: 40);
        final SchedDaemon d = await startDaemon(
          remotes: <SchedRemote>[stuck],
          prepareLeast: const Duration(milliseconds: 300),
        );
        final SchedClient c = await connect();
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        // The stop request and the client's receipt of the wire note
        // are separate events. Observe both before asserting the result.
        await _until(
          () => stuck.kills.isNotEmpty && ev.whereType<SchedNote>().isNotEmpty,
        );
        final SchedWorld w = d.debugWorld();
        expect(w.jobs.single.pending, hasLength(1));
        expect(w.jobs.single.running, 0);
        // Over a socket: it comes when it comes.
        await _until(
          () => ev.whereType<SchedNote>().any(
            (SchedNote n) => n.text.contains('go elsewhere'),
          ),
        );
        expect(
          d.statusLines().where((String l) => l.contains('never got ready #1')),
          isNotEmpty,
        );
      },
    );

    test('a native suite is told at once of a cloud machine that is free now, '
        'and of no other', () async {
      measured(<String, int>{'cloud-1': 20000});
      final _FakeCloud one = _FakeCloud('cloud-1')
        ..exes = <String>{'cargo'}
        ..away = true;
      final _FakeRemote other = _FakeRemote('r1')..exes = <String>{'cargo'};
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[one, other],
      );
      final SchedClient c = await SchedClient.connect(
        purpose: 'heavy$kSchedCloudPurposeSuffix',
        environment: env(),
      );
      clients.add(c);
      Future<Set<String>> free() async {
        final Stopwatch sw = Stopwatch()..start();
        final List<Set<String>> where = await c.placeable(
          const SchedPlaceableRequest(
            kind: SchedJobKind.native,
            works: <SchedWork>[
              SchedNativeWork(crate: 'fushi_a', suite: NativeSuite.shards),
            ],
            capMb: 16384,
            flutterVersion: '3.50.0',
          ),
        );
        expect(sw.elapsed, lessThan(const Duration(seconds: 1)));
        return where.single;
      }

      // Not there: nothing to wait for.
      expect(await free(), isEmpty);
      one.away = false;
      d.debugProbeAll();
      await _until(
        () => d
            .debugWorld()
            .nodes
            .where((SchedNode n) => n.capabilities.contains('cargo'))
            .isNotEmpty,
      );
      await _until(
        () => d
            .debugWorld()
            .nodes
            .firstWhere((SchedNode n) => n.cloud)
            .capabilities
            .contains('cargo'),
      );
      expect(await free(), <String>{'cloud-1'});
      for (int i = 0; i < 4; i++) {
        collect(c.submit(jobReq(1, localAllowed: false)));
      }
      await _until(() => one.running.isNotEmpty);
      expect(await free(), isEmpty);
    });

    group('project upload authorization', () {
      String root() => '${tmp.path}/checkout';
      late _FakeCloud cloud;
      late SchedClient client;
      late SchedDaemon daemon;
      late HeavyProjectRecord project;
      late SchedGuestWork work;
      late SchedSnapshot snapshot;
      HeavyProjectStore choices() => HeavyProjectStore(tmp);
      void decide(HeavyProjectChoice choice) =>
          choices().decide(project.code, choice);

      SchedJobRequest request({
        SchedWork? operation,
        SchedJobKind kind = SchedJobKind.guest,
        bool includeRoot = true,
      }) => jobReq(
        1,
        kind: kind,
        work: operation ?? work,
        weightMs: 360000,
        projectRoot: includeRoot ? root() : null,
        snapshot: kind == SchedJobKind.guest
            ? snapshot
            : SchedSnapshot(
                repoRoot: snapshot.repoRoot,
                commit: snapshot.commit,
                tree: snapshot.tree,
                base: snapshot.base,
              ),
      );

      Future<void> prepareProject() async {
        final List<String> log = <String>[];
        final source = await heavyGuestSource(
          root(),
          heavyGuestRepo(
            work.repo,
            projectMarkers: work.verb == 'go-test'
                ? const <String>{'go.mod'}
                : null,
          )!,
          Directory('${tmp.path}/guest'),
          log.add,
          workersConfig: configPath(),
        );
        expect(source, isNotNull, reason: log.join('\n'));
        snapshot = source!.snapshot;
      }

      // A real checkout, consent store, anonymized snapshot and client wire.
      // Only the remote is simulated. No code leaves the test machine.
      Future<void> start({bool go = false}) async {
        File(schedCloudConfigPath(configPath())).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'machines': 1,
            'box': 'https://github.com/example/testbox.git',
            'fireUrl':
                'https://api.anthropic.com/v1/claude_code/routines/t/fire',
            'tokenFile': File('${tmp.path}/token').absolute.path,
          }),
        );
        cloud = _FakeCloud('cloud-1')..autoFinish = true;
        daemon = await startDaemon(
          remotes: <SchedRemote>[cloud],
          place: _GreedyPolicy(remoteFirst: true).call,
        );
        Directory(root()).createSync();
        final String marker = go ? 'go.mod' : 'Cargo.toml';
        File('${root()}/$marker').writeAsStringSync(
          go ? 'module example.invalid/probe\n\ngo 1.23\n' : '[workspace]\n',
        );
        final GitCheckout checkout = GitCheckout(root());
        void ok(ProcessResult result) =>
            expect(result.exitCode, 0, reason: '${result.stderr}');
        ok(await checkout.git(<String>['init', '-q']));
        ok(await checkout.git(<String>['add', '--', marker]));
        ok(
          await checkout.git(<String>[
            '-c',
            'user.name=t',
            '-c',
            'user.email=t@localhost',
            '-c',
            'commit.gpgsign=false',
            'commit',
            '-qm',
            'fixture',
          ]),
        );
        final HeavyProjectCloud pools = HeavyProjectCloud.read(configPath())!;
        project = choices().notice(
          HeavyProject.at(root())!,
          pools,
          go ? 'go test' : 'cargo test',
        )!;
        decide(HeavyProjectChoice.allow);
        work = SchedGuestWork(
          repo: 'project-${go ? 'go' : 'cargo'}-${project.id}',
          dir: '',
          verb: go ? 'go-test' : 'test',
          args: const <String>[],
        );
        await prepareProject();
        client = await SchedClient.connect(
          purpose: 'heavy$kSchedCloudPurposeSuffix',
          environment: env(),
        );
        clients.add(client);
        daemon.debugProbeAll();
        await _until(
          () => daemon.debugWorld().nodes.every((SchedNode n) => n.healthy),
        );
      }

      Future<void> finishHere(
        SchedJobHandle h,
        List<SchedJobEvent> events,
      ) async {
        await _until(
          () =>
              events.whereType<SchedRunLocal>().isNotEmpty ||
              events.whereType<SchedJobDone>().isNotEmpty,
        );
        expect(events.whereType<SchedRemoteStarted>(), isEmpty);
        h.localDone(
          events.whereType<SchedRunLocal>().single.task,
          exitCode: 0,
          ran: const Duration(seconds: 1),
        );
        await _until(() => events.whereType<SchedJobDone>().isNotEmpty);
      }

      test(
        'old delegates, malformed ids and a different work kind are ineligible',
        () {
          const SchedGuestWork work = SchedGuestWork(
            repo: 'project-cargo-0123456789abcdef0123456789abcdef',
            dir: '',
            verb: 'test',
            args: <String>[],
          );
          expect(schedDelegateKnows(81, SchedJobKind.guest, work), isFalse);
          expect(schedDelegateKnows(82, SchedJobKind.guest, work), isTrue);
          expect(schedDelegateKnows(82, SchedJobKind.test, work), isFalse);
          expect(
            schedDelegateKnows(
              82,
              SchedJobKind.guest,
              const SchedGuestWork(
                repo: 'project-cargo-invalid',
                dir: '',
                verb: 'test',
                args: <String>[],
              ),
            ),
            isFalse,
          );
        },
      );

      test(
        'an absent consent, missing checkout or mislabeled store never leaves',
        () async {
          await start();
          decide(HeavyProjectChoice.pending);
          for (final SchedJobRequest r in [
            request(),
            request(includeRoot: false),
            request(
              operation: const SchedGuestWork(
                repo: 'fushi-layout',
                dir: '',
                verb: 'test',
                args: <String>[],
              ),
            ),
            request(
              operation: const SchedTestWork(package: 'fushi'),
              kind: SchedJobKind.test,
            ),
          ]) {
            final SchedJobHandle h = client.submit(r);
            await finishHere(h, collect(h));
          }
          expect(cloud.runCount, 0);
          expect(cloud.prefetched, isEmpty);
        },
      );

      test(
        'revocation while queued sticks to that job, a new one can run remotely',
        () async {
          await start();
          final SchedLease lease = await client.lease(
            leaseReq('occupy local slot'),
          );
          cloud.away = true;
          daemon.debugProbeAll();
          await _until(() => !daemon.debugWorld().nodes.last.healthy);
          final SchedJobHandle h = client.submit(request());
          final List<SchedJobEvent> events = collect(h);
          await _until(
            () => daemon.debugWorld().jobs.any((SchedJob j) => j.remoteAllowed),
          );
          decide(HeavyProjectChoice.local);
          cloud.away = false;
          daemon.debugProbeAll();
          await _until(
            () =>
                daemon.debugWorld().nodes.last.healthy &&
                daemon.debugWorld().jobs.every(
                  (SchedJob j) => !j.remoteAllowed,
                ),
          );
          decide(HeavyProjectChoice.allow);
          await lease.release(exitCode: 0);
          await finishHere(h, events);
          expect(cloud.runCount, 0);
          final SchedJobHandle stale = client.submit(request());
          await finishHere(stale, collect(stale));
          await prepareProject();
          final List<SchedJobEvent> next = collect(client.submit(request()));
          await _until(
            () =>
                next.whereType<SchedJobDone>().isNotEmpty ||
                next.whereType<SchedRunLocal>().isNotEmpty,
          );
          expect(next.whereType<SchedRemoteDone>().single.node, cloud.name);
          expect(cloud.runCount, 1);
          expect(cloud.prefetched, isEmpty);
        },
      );

      test(
        'tool availability is rechecked before the guest upload and '
        'after ready, even with a stale placement or incomplete client',
        () async {
          // The fixture uses a live client, a real temporary checkout, and
          // a deliberately naive policy. No source is sent off this machine.
          await start(go: true);
          Future<Set<String>> candidates() async => (await client.placeable(
            SchedPlaceableRequest(
              kind: SchedJobKind.guest,
              works: <SchedWork>[work],
              capMb: 1000,
            ),
          )).single;
          int ready = 0;
          cloud.readyFault = () {
            ready++;
            return null;
          };
          expect(await candidates(), isEmpty);
          final SchedJobHandle missing = client.submit(request());
          await finishHere(missing, collect(missing));
          expect(
            ready,
            0,
            reason: 'must not reach ready to discover a missing SDK',
          );
          expect(cloud.prefetched, isEmpty);
          cloud.capabilities = const <String>{'guest-go'};
          expect(await candidates(), <String>{cloud.name});
          cloud.readyFault = () {
            ready++;
            cloud.capabilities = const <String>{};
            return null;
          };
          final SchedJobHandle lost = client.submit(request());
          await finishHere(lost, collect(lost));
          expect(ready, 1);
          expect(cloud.runCount, 0);
          expect(
            choices().read(project.id)!.allowed,
            isTrue,
            reason: 'a tool going away is not a change of authorization',
          );
          cloud.readyFault = null;
          cloud.capabilities = const <String>{'guest-go'};
          final List<SchedJobEvent> next = collect(client.submit(request()));
          await _until(
            () =>
                next.whereType<SchedJobDone>().isNotEmpty ||
                next.whereType<SchedRunLocal>().isNotEmpty,
          );
          expect(next.whereType<SchedRemoteDone>().single.node, cloud.name);
          expect(cloud.runCount, 1);
        },
      );

      test(
        'a revocation during ready stops even a warm checkout before run',
        () async {
          await start();
          cloud.readyFault = () {
            decide(HeavyProjectChoice.local);
            return null;
          };
          final SchedJobHandle h = client.submit(request());
          await finishHere(h, collect(h));
          expect(choices().read(project.id)!.allowed, isFalse);
          expect(cloud.runCount, 0);
          expect(cloud.prefetched, isEmpty);
        },
      );
    });

    test('the daemon remembers only current dependencies of a guest worker '
        'and uses the warm machine next time (BUG-6881)', () async {
      Duration past = Duration.zero;
      DateTime clock() => DateTime.now().add(past);
      final _FakeCloud first = _FakeCloud('cloud-1')..clock = clock;
      final _FakeCloud hot = _FakeCloud('cloud-2')..clock = clock;
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        clock: clock,
        remotes: <SchedRemote>[first, hot],
      );
      final SchedClient c = await SchedClient.connect(
        purpose: 'heavy$kSchedCloudPurposeSuffix',
        environment: env(),
      );
      clients.add(c);
      d.debugProbeAll();
      SchedNode view() => d.debugWorld().nodes.last;
      await _until(
        () => d.debugWorld().nodes.every((SchedNode n) => n.healthy),
      );
      Future<void> run(String lock, {bool pin = false}) async {
        final List<SchedJobEvent> events = collect(
          c.submit(
            jobReq(
              1,
              localAllowed: false,
              kind: SchedJobKind.guest,
              weightMs: 360000,
              nodes: pin ? <String>{hot.name} : null,
              work: const SchedGuestWork(
                repo: 'fushi-layout',
                dir: '',
                verb: 'test',
                args: <String>[],
              ),
              prepareKey: 'guest:fushi-layout:$lock',
            ),
          ),
        );
        await _until(() => hot.running.isNotEmpty || first.running.isNotEmpty);
        expect(first.running, isEmpty);
        hot.finish(0, exitCode: 0);
        await _until(() => events.whereType<SchedJobDone>().isNotEmpty);
      }

      await run('a', pin: true);
      final SchedNode old = view();
      expect(old.guestWarm, <String>{'guest:fushi-layout:a'});
      await run('a');
      await run('b', pin: true);
      expect(view().guestWarm, <String>{'guest:fushi-layout:b'});
      expect(old.guestWarm, <String>{
        'guest:fushi-layout:a',
      }, reason: 'snapshots are independent');
      past += const Duration(minutes: 21);
      expect(view().guestWarm, isEmpty);
      await run('c', pin: true);
      expect(view().guestWarm, <String>{'guest:fushi-layout:c'});
      hot.away = true;
      d.debugProbeAll();
      await _until(() => !view().healthy);
      hot.away = false;
      d.debugProbeAll();
      await _until(() => view().healthy);
      expect(view().guestWarm, isEmpty);
    });

    test('a worker is woken only for a guest that actually queues '
        '(BUG-6881)', () async {
      final _FakeCloud cloud = _FakeCloud('cloud-1')..away = true;
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        slots: 1,
        remotes: <SchedRemote>[cloud],
      );
      final SchedClient c = await SchedClient.connect(
        purpose: 'heavy$kSchedCloudPurposeSuffix',
        environment: env(),
      );
      clients.add(c);
      SchedJobHandle submit() => c.submit(
        jobReq(
          1,
          kind: SchedJobKind.guest,
          weightMs: 360000,
          work: const SchedGuestWork(
            repo: 'fushi-layout',
            dir: '',
            verb: 'test',
            args: <String>[],
          ),
          prepareKey: 'guest:fushi-layout:a',
        ),
      );
      final SchedJobHandle first = submit();
      final List<SchedJobEvent> local = collect(first);
      await _until(() => local.whereType<SchedRunLocal>().isNotEmpty);
      expect(cloud.asked, 0);
      final List<SchedJobEvent> waiting = collect(submit());
      await _until(() => cloud.asked > 0);
      expect(waiting.whereType<SchedRunLocal>(), isEmpty);
      cloud.away = false;
      d.debugProbeAll();
      await _until(() => cloud.running.isNotEmpty);
      cloud.finish(0, exitCode: 0);
      first.localDone(
        local.whereType<SchedRunLocal>().single.task,
        exitCode: 0,
        ran: const Duration(seconds: 1),
      );
      await _until(() => waiting.whereType<SchedJobDone>().isNotEmpty);
    });

    test('four runs of another repository at once: this machine takes as many '
        'as it may, a cloud machine that comes takes the next, and when it goes '
        'again its run has its turn here', () async {
      final _FakeCloud one = _FakeCloud('cloud-1')
        ..exes = <String>{'cargo'}
        ..away = true;
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        slots: 4,
        localExes: const <String>{'cargo'},
        remotes: <SchedRemote>[one],
      );
      final SchedClient c = await SchedClient.connect(
        purpose: 'heavy$kSchedCloudPurposeSuffix',
        environment: env(),
      );
      clients.add(c);
      const SchedGuestWork work = SchedGuestWork(
        repo: 'fushi-layout',
        dir: '',
        verb: 'test',
        args: <String>['probe'],
      );
      final List<SchedJobHandle> jobs = <SchedJobHandle>[
        for (int i = 0; i < 4; i++)
          c.submit(
            jobReq(
              1,
              kind: SchedJobKind.guest,
              work: work,
              prepareKey: 'guest:r:l',
              weightMs: 360000,
              unitList: const <SchedUnit>[
                SchedUnit(
                  id: 0,
                  path: 'cargo test probe',
                  weightMs: 360000,
                  capabilities: <String>{'cargo'},
                ),
              ],
            ),
          ),
      ];
      final List<List<SchedJobEvent>> ev = jobs.map(collect).toList();
      final int most = heavyGuestMost(Platform.numberOfProcessors);
      final Set<int> done = <int>{};
      int hereNow() => <int>[
        for (int i = 0; i < 4; i++)
          if (!done.contains(i) && ev[i].whereType<SchedRunLocal>().isNotEmpty)
            i,
      ].length;
      await _until(() => hereNow() == most);
      await _until(
        () => ev
            .expand((List<SchedJobEvent> e) => e.whereType<SchedQueued>())
            .any((SchedQueued q) => q.why?.contains('at once') ?? false),
      );

      // The cloud machine comes: the next one is there, not here.
      one.away = false;
      d.debugProbeAll();
      await _until(() => one.running.isNotEmpty);
      expect(hereNow(), most);
      int away = -1;
      await _until(() {
        away = ev.indexWhere(
          (List<SchedJobEvent> e) =>
              e.whereType<SchedRemoteStarted>().isNotEmpty,
        );
        return away >= 0;
      });

      // It goes while it runs that: no verdict, and the run queues again.
      one
        ..away = true
        ..readyFault = () =>
            SchedRemoteFailure(SchedRemoteFailureKind.gone, 'gone');
      one.running
          .remove(0)!
          .complete(
            const SchedRemoteResult(
              exitCode: 1,
              ran: Duration.zero,
              infra: 'the machine went away',
              infraKind: SchedRemoteFailureKind.gone,
            ),
          );
      await _until(() => ev[away].whereType<SchedRemoteLost>().isNotEmpty);

      // Each that ends lets the next one in, to the last.
      while (done.length < 4) {
        await _until(() => hereNow() > 0);
        expect(hereNow(), lessThanOrEqualTo(most));
        final int i = <int>[
          for (int i = 0; i < 4; i++)
            if (!done.contains(i) &&
                ev[i].whereType<SchedRunLocal>().isNotEmpty)
              i,
        ].first;
        jobs[i].localDone(
          ev[i].whereType<SchedRunLocal>().last.task,
          exitCode: 0,
          ran: const Duration(seconds: 1),
        );
        done.add(i);
        await _until(() => ev[i].whereType<SchedJobDone>().isNotEmpty);
      }
      expect(ev[away].whereType<SchedRunLocal>(), hasLength(1));
    });

    test('a cloud machine is told of work for it that waits or runs there, '
        'and of none (BUG-6491)', () async {
      final _FakeCloud one = _FakeCloud('cloud-1');
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[one],
      );
      d.debugProbeAll();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(one.expected, 0);
      final SchedClient c = await SchedClient.connect(
        purpose: 'dist_test$kSchedCloudPurposeSuffix',
        environment: env(),
      );
      clients.add(c);
      // Two jobs, one place there: one runs, one waits.
      collect(c.submit(jobReq(1, localAllowed: false)));
      collect(c.submit(jobReq(1, localAllowed: false)));
      await _until(() => one.running.isNotEmpty);
      expect(one.expected, greaterThan(0));
      final int before = one.expected;
      d.debugProbeAll();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(one.expected, greaterThan(before));
      final Stopwatch lull = Stopwatch()..start();
      one.finish(0, exitCode: 0);
      await _until(() => one.running.isNotEmpty);
      lull.stop();
      one.finish(0, exitCode: 0);
      await _until(
        () => d.debugWorld().running.isEmpty && d.debugWorld().jobs.isEmpty,
      );
      // It had nothing to do between the two, and is kept for a quarter longer
      // than that (sched_keep.dart): on a busy machine, longer than until the
      // next look.
      await Future<void>.delayed(
        lull.elapsed * 1.25 + const Duration(milliseconds: 1),
      );
      final int idle = one.expected;
      d.debugProbeAll();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(one.expected, idle);
    });

    test('cloud machines are asked for one by one, each counting for the next '
        '(BUG-6451)', () async {
      Future<int> asked(int minutes) async {
        final List<_FakeCloud> nodes = <_FakeCloud>[
          for (int i = 1; i <= 16; i++) _FakeCloud('cloud-$i')..away = true,
        ];
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: nodes,
        );
        final SchedClient c = await SchedClient.connect(
          purpose: 'dist_test$kSchedCloudPurposeSuffix',
          environment: env(),
        );
        clients.add(c);
        collect(
          c.submit(jobReq(minutes, localAllowed: false, weightMs: 60000)),
        );
        await _until(() => nodes.any((_FakeCloud n) => n.asked > 0));
        await Future<void>.delayed(const Duration(milliseconds: 300));
        await d.stop();
        daemons.remove(d);
        return nodes.where((_FakeCloud n) => n.asked > 0).length;
      }

      expect(await asked(1), 1);
      final int some = await asked(60);
      // Nobody measured them: each is taken to need kSchedCloudPrepareMs.
      expect(some, inInclusiveRange(2, 6));
      expect(await asked(400), 16);
    });

    test("a package's small batches do not make a machine look fast, nor "
        'does a slow start make it look slow: the whole suite after them '
        'still has cloud machines asked for (BUG-6502)', () async {
      measured(<String, int>{'cloud-1': 100000});
      final _FakeRemote mac = _FakeRemote('mac');
      final List<_FakeCloud> clouds = <_FakeCloud>[
        for (int i = 1; i <= 16; i++) _FakeCloud('cloud-$i')..away = true,
      ];
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[mac, ...clouds],
      );
      d.debugProbeAll();
      double speed(String node) => d
          .debugWorld()
          .nodes
          .firstWhere((SchedNode n) => n.name == node)
          .speed;
      await _until(() => d.debugWorld().nodes[1].healthy);
      Future<void> batch(
        SchedWork work, {
        required int weightMs,
        required Duration ran,
        bool guessed = false,
      }) async {
        final SchedClient c = await connect();
        final List<SchedJobEvent> ev = collect(
          c.submit(
            jobReq(
              0,
              localAllowed: false,
              work: work,
              unitList: <SchedUnit>[
                SchedUnit(
                  id: 0,
                  path: 'test/a_test.dart',
                  weightMs: weightMs,
                  guessed: guessed,
                ),
              ],
            ),
          ),
        );
        await _until(() => mac.running.isNotEmpty);
        expect(speed('mac'), lessThan(1.5));
        mac.finish(0, exitCode: 0, ran: ran);
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      }

      const SchedWork app = SchedTestWork(package: 'fushi');
      // As a client before the estimates were on one scale sent them.
      for (int i = 0; i < 3; i++) {
        await batch(
          const SchedTestWork(package: 'packages/fushi_anki'),
          weightMs: 180000,
          ran: const Duration(seconds: 5),
        );
      }
      await batch(
        app,
        weightMs: 180000,
        guessed: true,
        ran: const Duration(seconds: 5),
      );
      await batch(app, weightMs: 1600, ran: const Duration(seconds: 67));
      expect(speed('mac'), 1);
      await batch(app, weightMs: 200000, ran: const Duration(seconds: 100));
      expect(speed('mac'), closeTo(0.5, 0.01));

      final SchedClient c = await SchedClient.connect(
        purpose: 'dist_test$kSchedCloudPurposeSuffix',
        environment: env(),
      );
      clients.add(c);
      collect(c.submit(jobReq(1600, localAllowed: false, weightMs: 2947)));
      await _until(
        () => clouds.where((_FakeCloud n) => n.asked > 0).length > 3,
      );
    });

    test('a short batch that is still starting is no load', () async {
      final _FakeRemote mac = _FakeRemote('mac');
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[mac],
      );
      d.debugProbeAll();
      await _until(() => d.debugWorld().nodes.last.healthy);
      collect(
        (await connect()).submit(jobReq(1, localAllowed: false, weightMs: 50)),
      );
      await _until(() => mac.running.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(d.debugWorld().nodes.last.speed, 1);
    });

    test('batches of a job with checkouts of its own run here at once, one '
        'in the worktree; an exclusive one waits for that', () async {
      final SchedDaemon d = await startDaemon(slots: 3, place: schedPlace);
      SchedJobRequest req({required bool exclusive}) => SchedJobRequest(
        kind: exclusive ? SchedJobKind.itest : SchedJobKind.test,
        label: 'job',
        cwd: tmp.path,
        worktreeRoot: tmp.path,
        units: <SchedUnit>[
          for (int i = 0; i < (exclusive ? 1 : 40); i++)
            SchedUnit(id: i, path: 'test/u${i}_test.dart', weightMs: 60000),
        ],
        work: SchedTestWork(package: 'fushi', itest: exclusive),
        localBookMb: 1000,
        localCapMb: 1000,
        worktreeExclusive: true,
        localCopies: !exclusive,
        snapshot: exclusive
            ? null
            : SchedSnapshot(
                repoRoot: tmp.path,
                commit: 'c',
                base: 'b',
                tree: 't',
              ),
      );
      final SchedClient c = await connect();
      final List<SchedJobEvent> tests = collect(
        c.submit(req(exclusive: false)),
      );
      await _until(() => tests.whereType<SchedRunLocal>().length > 1);
      final List<SchedRunning> running = d.debugWorld().running;
      expect(
        running.where((SchedRunning r) => r.worktreeExclusive != null),
        hasLength(1),
      );
      final List<SchedJobEvent> build = collect(c.submit(req(exclusive: true)));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(build.whereType<SchedRunLocal>(), isEmpty);
    });

    test('a node is passed over for what the ledger says only it gets wrong, '
        'not when nobody else may take it (BUG-6864)', () async {
      final DateTime now = DateTime.now();
      File('${tmp.path}/sched/tasks.jsonl')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          '${jsonEncode(<String, Object?>{'node': 'mac', 'kind': 'test', 'units': 40, 'spawnUnits': 30, 'queuedUs': now.microsecondsSinceEpoch, 'startedUs': now.microsecondsSinceEpoch, 'endedUs': now.microsecondsSinceEpoch, 'outcome': 'ok'})}\n',
        );
      appendNodeFaults(
        File('${tmp.path}/$kDistNodeFaultsFile'),
        <DistNodeFault>[
          for (int i = 0; i < 3; i++)
            DistNodeFault(
              atUs: now.microsecondsSinceEpoch,
              commit: 'c$i',
              suite: 'test/u${i}_test.dart',
              node: 'mac',
              kind: 'timeout',
              error: 'x',
              greenOn: const <String>['mini'],
              spawns: true,
            ),
        ],
      );
      final _FakeRemote mac = _FakeRemote('mac');
      final _FakeRemote mini = _FakeRemote('mini');
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[mac, mini],
      );
      d.debugProbeAll();
      await _until(
        () => d.debugWorld().nodes.skip(1).every((SchedNode n) => n.healthy),
      );
      collect(
        (await connect()).submit(
          jobReq(
            0,
            localAllowed: false,
            unitList: const <SchedUnit>[
              SchedUnit(
                id: 7,
                path: 'test/new_test.dart',
                weightMs: 900000,
                spawns: true,
              ),
              SchedUnit(id: 8, path: 'test/u1_test.dart', weightMs: 900000),
              SchedUnit(id: 9, path: 'test/plain_test.dart', weightMs: 900000),
            ],
          ),
        ),
      );
      await _until(() => mini.running.isNotEmpty && mac.running.isNotEmpty);
      final SchedWorld w = d.debugWorld();
      expect(
        w.running.firstWhere((SchedRunning r) => r.node == 'mac').units,
        <int>[9],
      );
      expect(
        (await (await connect()).status()).lines.join('\n'),
        contains('no suites that start processes (3 of 30 wrong on its own'),
      );
    });

    test('a suite kept off a node goes there when the other one is off, or was '
        'full for too long: it always runs (BUG-6864)', () async {
      final DateTime start = DateTime.now();
      Duration later = Duration.zero;
      appendNodeFaults(
        File('${tmp.path}/$kDistNodeFaultsFile'),
        <DistNodeFault>[
          DistNodeFault(
            atUs: start.microsecondsSinceEpoch,
            commit: 'c',
            suite: 'test/u1_test.dart',
            node: 'mac',
            kind: 'timeout',
            error: 'x',
            greenOn: const <String>['mini'],
            spawns: true,
          ),
        ],
      );
      final _FakeRemote mac = _FakeRemote('mac');
      final _FakeRemote mini = _FakeRemote('mini');
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[mac, mini],
        clock: () => DateTime.now().add(later),
      );
      Future<List<SchedJobEvent>> ask(String path) async => collect(
        (await connect()).submit(
          jobReq(
            0,
            localAllowed: false,
            unitList: <SchedUnit>[
              SchedUnit(id: 0, path: path, weightMs: 900000),
            ],
          ),
        ),
      );
      mini.probeGate = Completer<void>();
      d.debugProbeAll();
      await _until(() => d.debugWorld().nodes[1].healthy);
      final List<SchedJobEvent> first = await ask('test/u1_test.dart');
      await _until(() => mac.running.isNotEmpty);
      mac.finish(0, exitCode: 0);
      await _until(() => first.whereType<SchedJobDone>().isNotEmpty);

      mini.probeGate!.complete();
      mini.probeGate = null;
      await _until(() => d.debugWorld().nodes[2].healthy);
      await ask('test/u1_test.dart');
      await _until(() => mini.running.isNotEmpty);
      await ask('test/u1_test.dart');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(mac.running, isEmpty, reason: 'it waits for the other');
      later = kSchedWaryWait;
      d.debugProbeAll();
      await _until(() => mac.running.isNotEmpty);
    });

    test('nor does a batch on this machine', () async {
      final SchedDaemon d = await startDaemon();
      Future<void> batch(SchedWork work, int weightMs, Duration ran) async {
        final SchedClient c = await connect();
        final SchedJobHandle h = c.submit(
          jobReq(1, remote: false, work: work, weightMs: weightMs),
        );
        final List<SchedJobEvent> ev = collect(h);
        await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
        h.localDone(
          ev.whereType<SchedRunLocal>().single.task,
          exitCode: 0,
          ran: ran,
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      }

      const SchedWork app = SchedTestWork(package: 'fushi');
      double speed() => d.debugWorld().nodes.first.speed;
      await batch(app, 1600, const Duration(seconds: 67));
      await batch(
        const SchedTestWork(package: 'packages/fushi_anki'),
        180000,
        const Duration(seconds: 5),
      );
      expect(speed(), 1);
      await batch(app, 100000, const Duration(seconds: 120));
      expect(speed(), closeTo(1.2, 0.01));
    });

    test('a batch with new suites shows a machine to be slow, never fast '
        '(BUG-6921)', () async {
      final SchedDaemon d = await startDaemon();
      double speed() => d.debugWorld().nodes.first.speed;
      Future<void> batch(int guessMs, Duration ran, {int exitCode = 0}) async {
        final SchedClient c = await connect();
        final SchedJobHandle h = c.submit(
          jobReq(
            0,
            remote: false,
            work: const SchedTestWork(package: 'fushi'),
            unitList: <SchedUnit>[
              SchedUnit(
                id: 0,
                path: 'test/a_test.dart',
                weightMs: guessMs,
                guessed: true,
              ),
            ],
          ),
        );
        final List<SchedJobEvent> ev = collect(h);
        await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
        h.localDone(
          ev.whereType<SchedRunLocal>().single.task,
          exitCode: exitCode,
          ran: ran,
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      }

      await batch(1500, const Duration(seconds: 20));
      expect(speed(), 1);
      await batch(1500, const Duration(seconds: 220), exitCode: 1);
      expect(speed(), 1, reason: 'may have hung');
      await batch(1500, const Duration(seconds: 220));
      expect(speed(), closeTo(10, 0.1));
      await batch(1500, const Duration(seconds: 20));
      expect(speed(), closeTo(10, 0.1));
    });

    test('compiling is no load, and what this machine was measured at under '
        'load counts no more once it has rested (BUG-6921)', () async {
      Duration later = Duration.zero;
      final _FakeCloud cloud = _FakeCloud('cloud-1')
        ..away = true
        ..sparing = true
        ..start = const Duration(milliseconds: 210000);
      measured(<String, int>{'cloud-1': 273000});
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[cloud],
        clock: () => DateTime.now().add(later),
      );
      SchedNode here() => d.debugWorld().nodes.first;
      Future<(SchedJobHandle, List<SchedJobEvent>)> submit(int weightMs) async {
        final SchedClient c = await SchedClient.connect(
          purpose: 'dist_test$kSchedCloudPurposeSuffix',
          environment: env(),
        );
        clients.add(c);
        final SchedJobHandle h = c.submit(jobReq(1, weightMs: weightMs));
        return (h, collect(h));
      }

      Future<void> batch(int weightMs, Duration took, Duration tests) async {
        final (SchedJobHandle h, List<SchedJobEvent> ev) = await submit(
          weightMs,
        );
        await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
        later += took;
        h.localDone(
          ev.whereType<SchedRunLocal>().single.task,
          exitCode: 0,
          ran: tests,
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      }

      // 130 s, of which its one suite took 20.
      await batch(
        20000,
        const Duration(seconds: 130),
        const Duration(seconds: 20),
      );
      expect(here().speed, closeTo(1, 0.05));
      expect(here().loadMs, closeTo(110000, 2000));

      // Really slow, and for another while.
      for (int i = 0; i < 2; i++) {
        await batch(
          20000,
          const Duration(seconds: 300),
          const Duration(seconds: 200),
        );
      }
      expect(here().speed, greaterThan(5));

      // Half a minute later it still counts, after more than one no more.
      later += const Duration(seconds: 30);
      expect(here().speed, greaterThan(5));
      later += kSchedRested;
      expect((here().speed, here().loadMs), (1, null));
      final (_, List<SchedJobEvent> ev) = await submit(110000);
      await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
      later += const Duration(seconds: 40);
      d.debugProbeAll();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect((here().speed, cloud.asked), (1, 0));
      // Unless the next batch shows it again.
      later += const Duration(minutes: 20);
      expect(here().speed, greaterThan(5));
    });

    group('jobs that wait 10 min at most, behind a batch that shows this '
        'machine to be overloaded (BUG-6921):', () {
      int ended(List<List<SchedJobEvent>> jobs) => jobs
          .where(
            (List<SchedJobEvent> ev) =>
                ev.whereType<SchedJobEnded>().isNotEmpty,
          )
          .length;

      Future<(SchedDaemon, _FakeCloud, List<List<SchedJobEvent>>)> start({
        required Duration arrives,
        required int? freshMs,
        required Duration waitMax,
        List<int> jobsMs = const <int>[213000, 281000],
        List<_FakeCloud> more = const <_FakeCloud>[],
        Duration? shownAfter,
      }) async {
        Duration later = Duration.zero;
        final _FakeCloud cloud = _FakeCloud('cloud-1');
        // Time passes only as the test says: what the daemon decides here hangs
        // on how long the batch has run, and a slow machine must not add to it.
        final DateTime base = DateTime.now();
        DateTime clock() => base.add(later);
        for (final _FakeCloud c in <_FakeCloud>[cloud, ...more]) {
          c
            ..away = true
            ..sparing = true
            ..start = arrives
            ..clock = clock;
        }
        if (freshMs != null) measured(<String, int>{'cloud-1': freshMs});
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          eta: schedEta,
          remotes: <SchedRemote>[cloud, ...more],
          clock: clock,
        );
        Future<SchedClient> client() async {
          final SchedClient c = await SchedClient.connect(
            purpose: 'dist_test$kSchedCloudPurposeSuffix',
            environment: env(),
          );
          clients.add(c);
          return c;
        }

        List<SchedJobEvent> submit(
          SchedClient c,
          int weightMs, {
          Duration? waitMax,
        }) => collect(
          c.submit(jobReq(10, weightMs: weightMs ~/ 10, waitMax: waitMax)),
        );

        final List<SchedJobEvent> first = submit(await client(), 45000);
        await _until(() => first.whereType<SchedRunLocal>().isNotEmpty);
        expect(cloud.asked, 0);
        if (shownAfter == null) later = const Duration(seconds: 497);
        final List<List<SchedJobEvent>> jobs = <List<SchedJobEvent>>[
          for (final int ms in jobsMs)
            submit(await client(), ms, waitMax: waitMax),
        ];
        await _until(
          () => jobs.every(
            (List<SchedJobEvent> ev) =>
                ev.whereType<SchedQueued>().isNotEmpty ||
                ev.whereType<SchedJobEnded>().isNotEmpty,
          ),
        );
        if (shownAfter != null) {
          // They came while it looked as fast as ever.
          expect((cloud.asked, ended(jobs)), (0, 0));
          later = shownAfter;
          d.debugProbeAll();
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return (d, cloud, jobs);
      }

      test('several that were to wait less, none worth a machine by itself: '
          'as many are asked for as keep them', () async {
        final List<_FakeCloud> more = <_FakeCloud>[
          for (int i = 2; i <= 6; i++) _FakeCloud('cloud-$i'),
        ];
        final (
          _,
          _FakeCloud cloud,
          List<List<SchedJobEvent>> jobs,
        ) = await start(
          arrives: const Duration(milliseconds: 210000),
          freshMs: 150000,
          waitMax: const Duration(minutes: 10),
          jobsMs: List<int>.filled(18, 30000),
          more: more,
          shownAfter: const Duration(seconds: 300),
        );
        expect(
          <_FakeCloud>[cloud, ...more].where((_FakeCloud c) => c.asked > 0),
          hasLength(greaterThan(1)),
        );
        expect(ended(jobs), lessThan(15));
      });

      for (final (String s, int ms, int? freshMs) in <(String, int, int?)>[
        ('S 21 min', 360000, null),
        ('S 8 min', 210000, 273000),
      ]) {
        test('one is asked for and none of them is sent away, $s', () async {
          final (
            _,
            _FakeCloud cloud,
            List<List<SchedJobEvent>> jobs,
          ) = await start(
            arrives: Duration(milliseconds: ms),
            freshMs: freshMs,
            waitMax: const Duration(minutes: 10),
          );
          expect((cloud.asked > 0, ended(jobs)), (true, 0));
        });

        test(
          'who would be gone before it is there keeps none coming, and counts '
          'for the first, $s',
          () async {
            final (
              _,
              _FakeCloud cloud,
              List<List<SchedJobEvent>> jobs,
            ) = await start(
              arrives: Duration(milliseconds: ms),
              freshMs: freshMs,
              waitMax: const Duration(minutes: 3),
              jobsMs: const <int>[20000, 281000],
            );
            // It is sent away in a round of its own.
            await _until(() => ended(jobs) > 0);
            // What stays is half of the batch's job and the 20 s: four minutes
            // at six times what they weigh. With the job that goes, whose kind
            // comes again, it is 32: enough where one is of use in 8 (BUG-7008).
            expect((cloud.asked, ended(jobs)), (ms == 210000 ? 1 : 0, 1));
          },
        );
      }
    });

    group('a cloud machine is asked for before the work is placed, so that '
        'long work is left to it and does not start here first:', () {
      // Nothing but the round itself asks.
      Future<(SchedDaemon, SchedJobHandle, List<SchedJobEvent>)> start(
        _FakeCloud cloud,
        int minutes,
      ) async {
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[cloud],
        );
        d.debugProbeAll();
        await _until(() => cloud.probes > 0 || cloud.away);
        await _until(() => cloud.away || d.debugWorld().nodes.last.healthy);
        final SchedClient c = await SchedClient.connect(
          purpose: 'dist_test$kSchedCloudPurposeSuffix',
          environment: env(),
        );
        clients.add(c);
        final SchedJobHandle h = c.submit(jobReq(minutes, weightMs: 60000));
        return (d, h, collect(h));
      }

      test('new work', () async {
        final _FakeCloud cloud = _FakeCloud('cloud-1')..away = true;
        final (_, _, List<SchedJobEvent> ev) = await start(cloud, 60);
        await _until(() => cloud.asked > 0);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(ev.whereType<SchedRunLocal>(), isEmpty);
      });

      test('work added to a job', () async {
        final _FakeCloud cloud = _FakeCloud('cloud-1')..away = true;
        final (_, SchedJobHandle h, List<SchedJobEvent> ev) = await start(
          cloud,
          1,
        );
        await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
        cloud.asked = 0;
        cloud.asks.clear();
        h.more(<SchedUnit>[
          for (int i = 100; i < 160; i++)
            SchedUnit(id: i, path: 'test/u${i}_test.dart', weightMs: 60000),
        ]);
        h.localDone(ev.whereType<SchedRunLocal>().single.task, exitCode: 0);
        await _until(() => cloud.asked > 0);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(ev.whereType<SchedRunLocal>(), hasLength(1));
      });

      test('work back from a machine that is gone', () async {
        final _FakeCloud cloud = _FakeCloud('cloud-1');
        cloud.readyFault = () {
          cloud
            ..away = true
            ..asked = 0;
          return const SchedRemoteFailure(
            SchedRemoteFailureKind.gone,
            'the cloud machine ended',
          );
        };
        final (_, _, List<SchedJobEvent> ev) = await start(cloud, 60);
        await _until(() => cloud.away);
        await _until(() => cloud.asked > 0);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(ev.whereType<SchedRunLocal>(), isEmpty);
      });
    });

    group('Codex is the reserve of Claude\'s machines:', () {
      List<_FakeCloud> machines(String prefix, int n, {bool away = true}) =>
          <_FakeCloud>[
            for (int i = 1; i <= n; i++) _FakeCloud('$prefix-$i')..away = away,
          ];
      Future<SchedClient> client() async {
        final SchedClient c = await SchedClient.connect(
          purpose: schedPurposeWith(
            'dist_test',
            SchedCloudProvider.values.toSet(),
          ),
          environment: env(),
        );
        clients.add(c);
        return c;
      }

      int asked(List<_FakeCloud> nodes) =>
          nodes.where((_FakeCloud n) => n.asked > 0).length;
      String line(SchedDaemon d, String provider) => d
          .statusLines()
          .singleWhere((String l) => l.startsWith('cloud $provider: '));
      Future<void> settle() =>
          Future<void>.delayed(const Duration(milliseconds: 400));

      // Work for [minutes], of which none may run here.
      SchedJobRequest lots(int minutes) =>
          jobReq(minutes, localAllowed: false, weightMs: 60000);

      test('all sixteen of Claude\'s at work and much more waiting: as many of '
          'Codex\'s as that is worth, and not for a moment\'s rush; little '
          'more waiting: none', () async {
        for (final (int minutes, Matcher asks) in <(int, Matcher)>[
          (120, equals(0)),
          (2000, inInclusiveRange(2, 16)),
        ]) {
          Duration past = Duration.zero;
          DateTime clock() => DateTime.now().add(past);
          final List<_FakeCloud> claude = machines('cloud', 16, away: false);
          final List<_FakeCloud> codex = machines('codex', 16);
          for (final _FakeCloud c in <_FakeCloud>[...claude, ...codex]) {
            c.clock = clock;
          }
          final SchedDaemon d = await startDaemon(
            place: schedPlace,
            remotes: <SchedRemote>[...claude, ...codex],
            clock: clock,
          );
          d.debugProbeAll();
          await _until(
            () => d
                .debugWorld()
                .nodes
                .skip(1)
                .take(16)
                .every((SchedNode n) => n.healthy),
          );
          final SchedClient c = await client();
          collect(c.submit(lots(minutes)));
          await _until(() => claude.any((_FakeCloud n) => n.runCount > 0));
          await settle();
          d.debugProbeAll();
          await settle();
          expect(asked(codex), 0, reason: 'not yet for a minute');
          expect(line(d, 'codex'), contains('in reserve: claude is not out'));
          past += const Duration(seconds: 70);
          d.debugProbeAll();
          await settle();
          expect(asked(codex), asks, reason: '$minutes min');
          expect(
            line(d, 'codex'),
            contains(
              minutes == 120
                  ? 'in reserve'
                  : 'helping claude out (16 of 16 machine(s) in use',
            ),
          );
          expect(line(d, 'claude'), contains('in use, 16/16 machine(s) up'));
          await d.stop();
          daemons.remove(d);
        }
      });

      test('one of Claude\'s can still be had: Codex is not asked for, however '
          'much sooner it would be of use', () async {
        measured(<String, int>{'cloud-1': 1200000, 'codex-1': 10000});
        Duration past = Duration.zero;
        DateTime clock() => DateTime.now().add(past);
        final List<_FakeCloud> claude = machines('cloud', 16);
        final _FakeCloud codex = _FakeCloud('codex-1')
          ..away = true
          ..clock = clock;
        for (final _FakeCloud c in claude) {
          c.clock = clock;
        }
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[...claude, codex],
          clock: clock,
        );
        collect((await client()).submit(lots(60)));
        await _until(() => asked(claude) > 1);
        for (int i = 0; i < 3; i++) {
          past += const Duration(seconds: 70);
          d.debugProbeAll();
          await settle();
        }
        expect(asked(claude), lessThan(16));
        expect(codex.asked, 0);
        expect(line(d, 'codex'), contains('in reserve'));
      });

      test('a short unit can use only Codex despite an online Claude '
          '(BUG-6880)', () async {
        final _FakeCloud primary = _FakeCloud('cloud-1');
        final _FakeCloud reserve = _FakeCloud('codex-1')..away = true;
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[primary, reserve],
        );
        final SchedClient c = await client();
        d.debugProbeAll();
        await _until(() => d.debugWorld().nodes[1].healthy);
        final List<SchedJobEvent> ev = collect(
          c.submit(
            jobReq(
              1,
              localAllowed: false,
              nodes: <String>{'cloud-2', 'codex-1'},
            ),
          ),
        );
        await _until(() => reserve.asked > 0);
        expect(primary.runCount, 0);
        reserve.away = false;
        d.debugProbeAll();
        await _until(() => reserve.running.isNotEmpty);
        reserve.finish(0, exitCode: 0);
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        expect(ev.whereType<SchedRemoteStarted>().single.node, reserve.name);
      });

      test('an unrelated Claude spare or an ineligible first Codex does '
          'not hide a sustained shortage (BUG-6880)', () async {
        Duration past = Duration.zero;
        DateTime clock() => DateTime.now().add(past);
        final List<_FakeCloud> nodes = <_FakeCloud>[
          _FakeCloud('cloud-1'),
          _FakeCloud('cloud-2')..away = true,
          ...machines('codex', 2),
        ];
        for (final _FakeCloud n in nodes) {
          n.clock = clock;
        }
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: nodes,
          clock: clock,
        );
        final SchedClient c = await client();
        d.debugProbeAll();
        await _until(() => d.debugWorld().nodes[1].healthy);
        collect(
          c.submit(
            jobReq(
              300,
              localAllowed: false,
              weightMs: 60000,
              nodes: <String>{'cloud-1', 'codex-2'},
            ),
          ),
        );
        await _until(() => nodes.first.running.isNotEmpty);
        expect(asked(nodes), 0, reason: 'the shortage must last');
        past += const Duration(seconds: 70);
        d.debugProbeAll();
        await _until(() => nodes.last.asked > 0);
        expect(asked(nodes), 1);
        expect(line(d, 'codex'), contains('helping claude out'));
      });

      test('what is up of Codex takes work, what Claude could start now goes '
          'to Claude, and nothing that runs is stopped', () async {
        measured(<String, int>{'cloud-1': 20000, 'codex-1': 20000});
        final _FakeCloud claude = _FakeCloud('cloud-1');
        final _FakeCloud codex = _FakeCloud('codex-1');
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[codex, claude],
        );
        d.debugProbeAll();
        await _until(
          () => d.debugWorld().nodes.skip(1).every((SchedNode n) => n.healthy),
        );
        final SchedClient c = await client();
        collect(c.submit(jobReq(1, localAllowed: false)));
        await _until(() => claude.running.isNotEmpty);
        expect(codex.runCount, 0);
        collect(c.submit(jobReq(1, localAllowed: false)));
        await _until(() => codex.running.isNotEmpty);
        claude.finish(0, exitCode: 0);
        await settle();
        collect(c.submit(jobReq(1, localAllowed: false)));
        await _until(() => claude.runCount == 2);
        expect((codex.running.length, codex.kills.length), (1, 0));
        codex.finish(0, exitCode: 0);
        await settle();
        expect(codex.runCount, 1);
      });

      test('a replacement worker reports its own tools and leaves missing '
          'ones to Codex (BUG-6880)', () async {
        final String old = kDistHostExecutables[0].capability;
        final String missing = kDistHostExecutables[1].capability;
        final String current = kDistHostExecutables[2].capability;
        final _HeartbeatBox box = _HeartbeatBox(tmp)..say('a' * 16, old);
        final CloudSchedRemote primary = CloudSchedRemote(
          link: CloudLink(machine: 1, box: box),
          make: (DistWorkerConfig c) => _FakeRemote(c.name),
          forget: (DistWorkerConfig _) {},
          wake: () async => throw StateError('already up'),
          record: File('${tmp.path}/asked.json'),
          arrivals: SchedCloudArrivals(File('${tmp.path}/arrivals.json')),
          changed: () => DateTime.fromMillisecondsSinceEpoch(0),
        );
        final _FakeCloud reserve = _FakeCloud('codex-1')
          ..away = true
          ..capabilities = <String>{old, missing};
        final SchedRemoteNodeStore record = SchedRemoteNodeStore(
          Directory('${tmp.path}/remote-nodes'),
          node: primary.name,
          address: primary.address,
        );
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[primary, reserve],
        );
        final SchedClient c = await client();
        SchedNode node() => d.debugWorld().nodes.firstWhere(
          (SchedNode n) => n.name == primary.name,
        );
        await _until(() => node().healthy);
        expect(node().capabilities, <String>{old});
        // No gap between the two boots and the 30 min SSH probe is not due.
        box.say('b' * 16, '$current,$missing');
        d.debugProbeAll();
        await _until(() => record.read().state.exes.contains(current));
        expect(node().capabilities, <String>{current, missing});
        expect(record.read().state.exes, <String>{current, missing});
        record.update(
          (SchedRemoteNodeState s) => s.noteLacking(<String>{
            missing,
          }, nowUs: DateTime.now().microsecondsSinceEpoch),
        );
        d.debugProbeAll();
        await _until(() => !node().capabilities.contains(missing));
        expect(node().capabilities, <String>{current});
        expect(
          d.statusLines().singleWhere(
            (String l) => l.startsWith('node ${primary.name}:'),
          ),
          contains('caps $current ('),
        );
        collect(
          c.submit(
            jobReq(
              1,
              localAllowed: false,
              unitList: <SchedUnit>[
                SchedUnit(
                  id: 0,
                  path: 'test/u0_test.dart',
                  weightMs: 1000,
                  capabilities: <String>{old},
                ),
              ],
            ),
          ),
        );
        await _until(() => reserve.asked == 1);
      });

      test('machines that do not come: the others are not all asked for as '
          'well, but as many as were let in, and past that one at a '
          'time', () async {
        DateTime now = DateTime.now();
        DateTime clock() => now;
        final List<_FakeCloud> all = <_FakeCloud>[
          for (int i = 1; i <= 10; i++)
            _FakeCloud('cloud-$i')
              ..clock = clock
              ..away = i > 2,
        ];
        List<String> asked() => <String>[
          for (final _FakeCloud c in all)
            if (c.asked > 0) c.name,
        ];
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: all,
          clock: clock,
          stalledFor: const Duration(hours: 9),
        );
        final SchedClient c = await client();
        // Work for the four that a job names, and later for all of them.
        collect(
          c.submit(
            jobReq(
              40,
              weightMs: 300000,
              localAllowed: false,
              nodes: <String>{'cloud-3', 'cloud-4', 'cloud-5', 'cloud-6'},
            ),
          ),
        );
        await _until(() => asked().length == 4);
        // Over the usual time, not late yet: 2026-12-31 the other eight were
        // asked for here, and none of the twelve came.
        now = now.add(kSchedCloudStart + const Duration(minutes: 1));
        collect(c.submit(jobReq(200, weightMs: 300000, localAllowed: false)));
        await _until(() => asked().length > 4);
        await settle();
        expect(asked(), hasLength(5), reason: '${asked()}');
        // They did not come, nor did the fifth: none for a while.
        now = now.add(kSchedCloudArrival);
        d.debugProbeAll();
        await settle();
        expect(asked(), hasLength(5));
        now = now.add(SchedCloudMiss.passes.rest);
        d.debugProbeAll();
        await _until(() => asked().length == 6);
        await settle();
        expect(asked(), hasLength(6));
        // On record: the next scheduler does not begin anew.
        expect(
          SchedCloudStandings(tmp).of(SchedCloudProvider.claude).ceiling?.most,
          2,
        );
        // It came: there is room for one more than thought.
        all.firstWhere((_FakeCloud c) => c.asks.lastOrNull == now).away = false;
        d.debugProbeAll();
        await _until(
          () =>
              SchedCloudStandings(
                tmp,
              ).of(SchedCloudProvider.claude).ceiling?.most ==
              3,
        );
      });

      test('a retry refusal updates an ongoing outage in status and on disk '
          'without resetting its start (BUG-6884)', () async {
        DateTime now = DateTime.now();
        DateTime clock() => now;
        final _FakeCloud primary = _FakeCloud('cloud-1')
          ..clock = clock
          ..away = true;
        final _FakeCloud reserve = _FakeCloud('codex-1')
          ..clock = clock
          ..away = true;
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[primary, reserve],
          clock: clock,
          stalledFor: const Duration(hours: 1),
        );
        final SchedClient c = await client();
        final SchedJobHandle job = c.submit(
          jobReq(1, localAllowed: false, nodes: <String>{primary.name}),
        );
        collect(job);
        await _until(() => primary.asked == 1);
        now = now.add(kSchedCloudArrival);
        d.debugProbeAll();
        await _until(() => line(d, 'claude').contains('did not come'));
        final int since = now.millisecondsSinceEpoch;
        const String refused = 'the trigger answered 403';
        primary.refuses = refused;
        now = now.add(SchedCloudMiss.passes.rest);
        d.debugProbeAll();
        await _until(() => line(d, 'claude').contains(refused));
        expect(primary.asked, 2);
        expect(
          line(d, 'codex'),
          contains('standing in for claude (cloud-1: $refused)'),
        );
        expect(SchedCloudStandings(tmp).of(SchedCloudProvider.claude).outage, (
          sinceMs: since,
          why: 'cloud-1: $refused',
        ));
        job.cancel();
        await _until(() => d.debugWorld().jobs.isEmpty);
        final int reads = primary.arrivingReads;
        await settle();
        expect(
          primary.arrivingReads,
          reads,
          reason: 'idle ticks do not reread the outage',
        );
      });

      test('Claude is asked for first; refused: Codex is, and this machine '
          'waits for neither once both failed to come', () async {
        final _FakeCloud claude = _FakeCloud('cloud-1')..away = true;
        final _FakeCloud codex = _FakeCloud('codex-1')..away = true;
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[claude, codex],
        );
        final SchedClient c = await client();
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(60, weightMs: 60000)),
        );
        await _until(() => claude.asked > 0);
        await settle();
        expect(codex.asked, 0);
        expect(ev.whereType<SchedRunLocal>(), isEmpty);
        claude.neverCame();
        await _until(() => codex.asked > 0);
        await settle();
        expect(ev.whereType<SchedRunLocal>(), isEmpty, reason: 'on its way');
        expect(
          line(d, 'claude'),
          contains('cloud-1: the trigger answered 401'),
        );
        expect(
          line(d, 'codex'),
          contains(
            'standing in for claude (cloud-1: the trigger answered 401)',
          ),
        );
        codex.neverCame('no login');
        await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
        expect(line(d, 'codex'), contains('codex-1: no login'));
      });

      test('Claude there again: it takes work at once, and Codex goes on '
          'while there is more', () async {
        final _FakeCloud claude = _FakeCloud('cloud-1')..away = true;
        final _FakeCloud codex = _FakeCloud('codex-1');
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[claude, codex],
        );
        d.debugProbeAll();
        final SchedClient c = await client();
        collect(c.submit(jobReq(400, localAllowed: false, weightMs: 60000)));
        await _until(() => claude.asked > 0);
        claude.neverCame();
        await _until(() => codex.running.isNotEmpty);
        // A try at Claude does not take the work away from Codex.
        d.debugProbeAll();
        await settle();
        expect(line(d, 'codex'), contains('standing in'));
        claude.away = false;
        d.debugProbeAll();
        await _until(() => claude.running.isNotEmpty);
        expect(line(d, 'claude'), contains('in use'));
        expect((codex.running.length, codex.kills.length), (1, 0));
        final int batches = codex.runCount;
        codex.finish(0, exitCode: 0);
        await _until(() => codex.runCount > batches);
      });

      test('no Claude configured, or none the job may go to', () async {
        final _FakeCloud only = _FakeCloud('codex-1')..away = true;
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[only],
        );
        collect((await client()).submit(lots(900)));
        await _until(() => only.asked > 0);
        d.debugProbeAll();
        await settle();
        expect(line(d, 'codex'), contains('in use'));
      });

      test('Claude out: as many Codex machines as the work is worth, one of '
          'Claude\'s to find out that it is back', () async {
        final List<_FakeCloud> claude = machines('cloud', 16);
        final List<_FakeCloud> codex = machines('codex', 16);
        await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[...claude, ...codex],
        );
        final SchedClient c = await client();
        // Little work: only the first of Claude's comes.
        collect(c.submit(jobReq(1, localAllowed: false)));
        await _until(() => claude.first.asked > 0);
        claude.first.neverCame();
        await _until(() => codex.first.asked > 0);
        expect(asked(codex), 1);
        collect(c.submit(jobReq(400, localAllowed: false, weightMs: 60000)));
        await _until(() => asked(codex) == 16);
        await settle();
        expect(asked(claude), 1);
      });

      test('a quota spent for an hour: Claude is tried again within half an '
          'hour of its return, by one machine at a time and no more often, '
          'and takes the new work', () async {
        Duration past = Duration.zero;
        DateTime clock() => DateTime.now().add(past);
        final List<_FakeCloud> claude = <_FakeCloud>[
          for (final _FakeCloud c in machines('cloud', 4))
            c
              ..clock = clock
              ..refuses = 'the trigger answered 429',
        ];
        final _FakeCloud codex = _FakeCloud('codex-1')..clock = clock;
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[...claude, codex],
          clock: clock,
        );
        final DateTime start = clock();
        final SchedClient c = await client();
        collect(c.submit(jobReq(900, localAllowed: false, weightMs: 60000)));
        d.debugProbeAll();
        await _until(() => codex.running.isNotEmpty);
        List<DateTime> asks() =>
            <DateTime>[for (final _FakeCloud c in claude) ...c.asks]..sort();
        Future<void> pass() async {
          past += const Duration(minutes: 5);
          d.debugProbeAll();
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }

        while (past < const Duration(hours: 1)) {
          await pass();
        }
        // All that the work was worth at first, together; then to find out.
        final List<DateTime> later = asks().skip(claude.length).toList();
        expect(
          asks()[claude.length - 1].difference(start),
          lessThan(const Duration(minutes: 5)),
        );
        expect(later, hasLength(inInclusiveRange(2, 3)));
        for (int i = 0; i < later.length; i++) {
          expect(
            later[i].difference(asks()[claude.length - 1 + i]),
            greaterThanOrEqualTo(SchedCloudMiss.passes.rest),
          );
        }
        expect(
          claude.where((_FakeCloud c) => c.asked > 1).length,
          later.length,
          reason: 'a different one each time',
        );
        for (final _FakeCloud c in claude) {
          c.refuses = null;
        }
        final int before = asks().length;
        while (asks().length == before) {
          await pass();
          expect(past, lessThanOrEqualTo(const Duration(minutes: 90)));
        }
        expect(
          clock().difference(start),
          greaterThan(const Duration(hours: 1)),
        );
        final _FakeCloud back = claude.firstWhere(
          (_FakeCloud c) => c.asks.isNotEmpty && c.asks.last == asks().last,
        );
        expect(line(d, 'codex'), contains('standing in'));
        back.away = false;
        d.debugProbeAll();
        await _until(() => back.running.isNotEmpty);
        // It is back: the others come as the work needs them, together.
        final DateTime since = clock();
        await _until(
          () => claude.every(
            (_FakeCloud c) =>
                c == back || since.difference(c.asks.last).inMinutes < 1,
          ),
        );
        final int batches = codex.runCount;
        codex.finish(0, exitCode: 0);
        await _until(() => codex.runCount > batches);
      });

      test('what failed a day ago makes no machine queue up', () async {
        final List<_FakeCloud> claude = machines('cloud', 3);
        for (final _FakeCloud c in claude) {
          c
            ..clock = (() => DateTime.now().subtract(const Duration(days: 1)))
            ..neverCame()
            ..clock = DateTime.now;
        }
        final _FakeCloud codex = _FakeCloud('codex-1')..away = true;
        await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[...claude, codex],
        );
        collect(
          (await client()).submit(
            jobReq(900, localAllowed: false, weightMs: 60000),
          ),
        );
        await _until(() => claude.every((_FakeCloud c) => c.asked == 1));
        expect(codex.asked, 0);
      });

      test('whether a machine is on its way is read once a round, not for '
          'every unit that waits', () async {
        final _FakeCloud claude = _FakeCloud('cloud-1')..away = true;
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[claude],
        );
        const int units = 2000;
        collect((await client()).submit(jobReq(units, localAllowed: false)));
        await _until(() => claude.asked > 0);
        await settle();
        final int before = claude.arrivingReads;
        d.debugProbeAll();
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        expect(claude.arrivingReads - before, inInclusiveRange(1, units ~/ 2));
      });

      test(
        'nothing waits: Claude is not tried; Codex is by the same rule',
        () async {
          Duration past = Duration.zero;
          DateTime clock() => DateTime.now().add(past);
          final List<_FakeCloud> all = <_FakeCloud>[
            for (final _FakeCloud c in <_FakeCloud>[
              ...machines('cloud', 2),
              ...machines('codex', 2),
            ])
              c
                ..clock = clock
                ..refuses = 'not now',
          ];
          final SchedDaemon d = await startDaemon(
            place: schedPlace,
            remotes: all,
            clock: clock,
          );
          final SchedClient c = await client();
          final SchedJobHandle h = c.submit(jobReq(1, localAllowed: false));
          collect(h);
          int of(String prefix) => all
              .where((_FakeCloud n) => n.name.startsWith(prefix))
              .fold<int>(0, (int s, _FakeCloud n) => s + n.asked);
          await _until(() => of('codex') == 1);
          await settle();
          expect((of('cloud'), of('codex')), (1, 1));
          past += const Duration(minutes: 21);
          d.debugProbeAll();
          await _until(() => of('cloud') == 2 && of('codex') == 2);
          h.cancel();
          await _until(() => d.debugWorld().jobs.isEmpty);
          past += const Duration(hours: 2);
          d.debugProbeAll();
          await settle();
          expect((of('cloud'), of('codex')), (2, 2));
        },
      );

      test('work only a cloud machine may take is not handed back while one '
          'that was asked for may still come', () async {
        final _FakeCloud claude = _FakeCloud('cloud-1')..away = true;
        final _FakeCloud codex = _FakeCloud('codex-1')..away = true;
        await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[claude, codex],
          stalledFor: const Duration(milliseconds: 700),
          probeEvery: const Duration(milliseconds: 100),
        );
        final List<SchedJobEvent> ev = collect(
          (await client()).submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => claude.asked > 0);
        Future<void> stays() async {
          await Future<void>.delayed(const Duration(milliseconds: 1200));
          expect(ev.whereType<SchedUnplaceable>(), isEmpty);
        }

        await stays();
        claude.neverCame();
        await _until(() => codex.asked > 0);
        await stays();
        codex.neverCame();
        await _until(() => ev.whereType<SchedUnplaceable>().isNotEmpty);
      });

      test('hosted shards count on Codex only while Claude is out or too few '
          'machines, over a restart too', () async {
        final Directory checkout = Directory('${tmp.path}/checkout');
        File(
          '${checkout.path}/fushi/tool/local_gate.dart',
        ).createSync(recursive: true);
        File(schedCloudConfigPath(configPath())).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'machines': 4,
            'box': 'https://example.invalid/box.git',
            'fireUrl':
                'https://api.anthropic.com/v1/claude_code/routines/t/fire',
            'tokenFile': File('${tmp.path}/token').absolute.path,
          }),
        );
        File(schedCodexConfigPath(configPath())).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'machines': 16,
            'box': 'https://github.com/example/ci.git',
            'env': 'asenvcfg_demo',
          }),
        );
        final List<String> logs = <String>[];
        Future<SchedDaemon> start(
          List<SchedRemote> nodes, {
          DateTime Function()? clock,
        }) => startDaemon(
          clock: clock,
          place: schedPlace,
          remotes: nodes,
          onLog: logs.add,
          config: <String, Object?>{
            'autoAssist': <String, Object?>{
              'enabled': true,
              'checkout': checkout.absolute.path,
            },
          },
          autoGate:
              ({
                required Directory logDir,
                required bool Function() idleCapacity,
                required void Function(String line) log,
                required Map<String, String> environment,
              }) => SchedAutoGate(
                logDir: logDir,
                idleCapacity: idleCapacity,
                log: log,
                list: (AutoGateConfig _) async => '[]',
                allowlist: (AutoGateConfig _) async => const <String>[],
                commonDir: (String _) => tmp.path,
              ),
        );
        String? runs() => logs
            .where((String l) => l.contains('auto-gate: on'))
            .map((String l) => RegExp(r'most (\d+) run').firstMatch(l)![1])
            .lastOrNull;

        final _FakeCloud claude = _FakeCloud('cloud-1')..away = true;
        final SchedDaemon d = await start(<SchedRemote>[
          claude,
          _FakeCloud('codex-1')..away = true,
        ]);
        final SchedClient c = await client();
        expect(runs(), '${schedAssistRuns(4)}');
        collect(c.submit(jobReq(1, localAllowed: false)));
        await _until(() => claude.asked > 0);
        claude.neverCame();
        await _until(() => runs() == '${schedAssistRuns(16)}');
        await d.stop();
        daemons.remove(d);
        logs.clear();
        Duration past = Duration.zero;
        DateTime clock() => DateTime.now().add(past);
        final _FakeCloud back = _FakeCloud('cloud-1')
          ..away = true
          ..clock = clock;
        final SchedDaemon next = await start(<SchedRemote>[
          back,
          _FakeCloud('codex-1')
            ..away = true
            ..clock = clock,
        ], clock: clock);
        final SchedClient again = await client();
        expect(runs(), '${schedAssistRuns(16)}');
        back.away = false;
        next.debugProbeAll();
        await _until(() => runs() == '${schedAssistRuns(4)}');
        final SchedJobHandle h = again.submit(lots(900));
        collect(h);
        await _until(() => back.running.isNotEmpty);
        next.debugProbeAll();
        await settle();
        past += const Duration(seconds: 70);
        next.debugProbeAll();
        await _until(() => runs() == '${schedAssistRuns(20)}');
        // Done: only after a while, not with the first moment without.
        h.cancel();
        await _until(() => next.debugWorld().jobs.isEmpty);
        next.debugProbeAll();
        await settle();
        expect(runs(), '${schedAssistRuns(20)}');
        past += const Duration(minutes: 11);
        next.debugProbeAll();
        await _until(() => runs() == '${schedAssistRuns(4)}');
      });
    });

    test(
      'what a node\'s batches take besides their tests is measured, the '
      'cloud machines\' together, and kept over a restart (BUG-6447)',
      () async {
        _FakeCloud cloud(String name) => _FakeCloud(name)
          // A Linux node's last line is not its runner's (BUG-7123).
          ..says.addAll(<String>[
            '{"success":true,"type":"done","time":4000}',
            '{"type":"fushiReads","data":"H4sI"}',
          ]);
        final List<_FakeCloud> nodes = <_FakeCloud>[
          cloud('cloud-1'),
          cloud('cloud-2'),
        ];
        int? overhead(SchedDaemon d, String node) => d
            .debugWorld()
            .nodes
            .firstWhere((SchedNode n) => n.name == node)
            .overheadMs;
        final SchedDaemon d = await startDaemon(
          place: _GreedyPolicy(remoteFirst: true).call,
          remotes: nodes,
        );
        expect(overhead(d, 'cloud-2'), isNull);
        final SchedClient c = await SchedClient.connect(
          purpose: 'dist_test$kSchedCloudPurposeSuffix',
          environment: env(),
        );
        clients.add(c);
        collect(c.submit(jobReq(1, localAllowed: false)));
        _FakeCloud? at() =>
            nodes.where((_FakeCloud n) => n.running.isNotEmpty).firstOrNull;
        await _until(() => at() != null);
        at()!.finish(0, exitCode: 0, ran: const Duration(seconds: 31));
        await _until(() => overhead(d, 'cloud-2') != null);
        expect(overhead(d, 'cloud-1'), 27000);
        expect(overhead(d, 'cloud-2'), 27000);
        expect(overhead(d, kSchedLocalNode), isNull);
        await d.stop();
        daemons.remove(d);
        final SchedDaemon next = await startDaemon(
          remotes: <SchedRemote>[_FakeCloud('cloud-1')],
        );
        expect(overhead(next, 'cloud-1'), 27000);
      },
    );

    test(
      'foreground arrives after idle assistance and takes the freed slot first',
      () async {
        final SchedDaemon d = await startDaemon(place: schedPlace);
        Future<void> checkStage(String stage, bool Function() ready) async {
          try {
            await _until(ready);
          } catch (e) {
            fail('$stage: $e / ${d.statusLines()}');
          }
        }

        final SchedClient foreground = await connect();
        final SchedClient assist = await SchedClient.connect(
          purpose: kSchedAssistPurpose,
          environment: env(),
        );
        clients.add(assist);
        final SchedClient holder = await connect();
        final SchedLease held = await holder.lease(leaseReq('held'));
        final assistance = assist.submit(jobReq(1, remote: false));
        final idle = collect(assistance);
        await checkStage(
          'assist queued',
          () => idle.whereType<SchedQueued>().isNotEmpty,
        );
        final request = foreground.submit(jobReq(5, remote: false));
        final active = collect(request);
        await checkStage(
          'order',
          () =>
              active.whereType<SchedQueued>().isNotEmpty &&
              idle.whereType<SchedQueued>().any((q) => q.ahead == 1),
        );
        expect(active.whereType<SchedQueued>().last.ahead, 0);
        await held.release(exitCode: 0);
        await checkStage(
          'foreground granted',
          () => active.whereType<SchedRunLocal>().isNotEmpty,
        );
        expect(idle.whereType<SchedRunLocal>(), isEmpty);
        request.localDone(
          active.whereType<SchedRunLocal>().single.task,
          exitCode: 0,
        );
        await checkStage(
          'assist resumed',
          () => idle.whereType<SchedRunLocal>().isNotEmpty,
        );
        assistance.localDone(
          idle.whereType<SchedRunLocal>().single.task,
          exitCode: 0,
        );
        await checkStage('grants released', () => grantFiles().isEmpty);
        await assist.close();
        await foreground.close();
        await holder.close();
        await checkStage('released', () => d.debugWorld().running.isEmpty);
      },
    );

    test('a gate job submitted after an ordinary one gets the freed slot '
        'first, and the ordinary one is told the gate is ahead', () async {
      // The real policy: the tests' _GreedyPolicy knows no classes.
      final SchedDaemon d = await startDaemon(place: schedPlace);
      final SchedClient a = await connect();
      final SchedClient b = await connect();
      final SchedLease la = await a.lease(leaseReq('a'));
      final List<SchedJobEvent> normal = collect(
        b.submit(jobReq(1, remote: false, weightMs: 3600000)),
      );
      await _until(() => normal.whereType<SchedQueued>().isNotEmpty);
      final List<SchedJobEvent> gate = collect(
        b.submit(jobReq(1, remote: false, priority: SchedPriority.gate)),
      );
      await _until(() => gate.whereType<SchedQueued>().isNotEmpty);
      expect(gate.whereType<SchedQueued>().last.ahead, 0);
      await _until(
        () => normal.whereType<SchedQueued>().any(
          (SchedQueued q) => q.ahead == 1,
        ),
      );
      expect(
        d.statusLines().where((String l) => l.startsWith('queued #1')).single,
        contains('gate priority'),
      );
      await la.release(exitCode: 0);
      await _until(() => gate.whereType<SchedRunLocal>().isNotEmpty);
      expect(normal.whereType<SchedRunLocal>(), isEmpty);
      await b.close();
      await a.close();
      await _until(() => d.debugWorld().running.isEmpty);
    });

    test('an urgent lease gets the freed slot before the gate, and says why '
        'in --status and the log, queued and running; a gate job that says '
        'so stays the gate\'s', () async {
      final List<String> log = <String>[];
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        onLog: log.add,
      );
      final SchedClient a = await connect();
      final SchedLease held = await a.lease(
        leaseReq('held', kind: HeavyKind.build),
      );
      expect(d.statusLines().join('\n'), isNot(contains('urgent')));
      final List<SchedJobEvent> gate = collect(
        a.submit(
          jobReq(
            1,
            remote: false,
            priority: SchedPriority.gate,
            urgent: 'not for a gate',
          ),
        ),
      );
      await _until(() => gate.whereType<SchedQueued>().isNotEmpty);
      final List<SchedQueued> told = <SchedQueued>[];
      final Future<SchedLease> asked = a.lease(
        leaseReq('fix', kind: HeavyKind.other, urgent: 'every run hangs'),
        onQueue: told.add,
      );
      await _until(() => told.isNotEmpty);
      expect(told.last.ahead, 0);
      List<String> lines(String start) => <String>[
        for (final String l in d.statusLines())
          if (l.startsWith(start)) l,
      ];
      expect(lines('queued #1').single, contains('urgent: every run hangs'));
      expect(lines('queued #2').single, contains('gate priority'));
      expect(lines('urgent work').single, endsWith('owes nothing'));
      expect(log.join('\n'), contains('urgent: every run hangs'));
      await held.release(exitCode: 0);
      final SchedLease got = await asked;
      expect(gate.whereType<SchedRunLocal>(), isEmpty);
      expect(
        lines('running').single,
        allOf(contains('fix'), contains('urgent: every run hangs')),
      );
      // Only the time that passes counts, and none has.
      expect(
        lines('urgent work').single,
        matches(RegExp(r'owes (nothing|\d s on local)$')),
      );
      await got.release(exitCode: 0);
      await _until(() => gate.whereType<SchedRunLocal>().isNotEmpty);
      await a.close();
      await _until(() => d.debugWorld().running.isEmpty);
    });

    test(
      'urgent work that kept somebody out for a quarter of an hour goes '
      'after the others, and is told so, until that is made up for',
      () async {
        Duration gone = Duration.zero;
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          clock: () => DateTime.now().add(gone),
        );
        final SchedClient a = await connect();
        final SchedLease held = await a.lease(
          leaseReq('held', kind: HeavyKind.build),
        );
        SchedJobHandle hour(String? urgent) => a.submit(
          jobReq(1, remote: false, weightMs: 3600000, urgent: urgent),
        );
        final List<SchedJobEvent> normal = collect(hour(null));
        await _until(() => normal.whereType<SchedQueued>().isNotEmpty);
        final SchedJobHandle hangs = hour('every run hangs');
        final List<SchedJobEvent> first = collect(hangs);
        await _until(() => first.whereType<SchedQueued>().isNotEmpty);
        expect(first.whereType<SchedQueued>().last.ahead, 0);
        await held.release(exitCode: 0);
        await _until(() => first.whereType<SchedRunLocal>().isNotEmpty);
        // It runs: a slot nobody takes on is not kept for 20 minutes.
        expect(
          hangs.localBegan(first.whereType<SchedRunLocal>().single.task),
          isTrue,
        );
        final List<SchedJobEvent> next = collect(hour('and so does this'));
        await _until(() => next.whereType<SchedQueued>().isNotEmpty);
        expect(next.whereType<SchedQueued>().last.ahead, 0);
        gone = const Duration(minutes: 20);
        await _until(() => next.whereType<SchedQueued>().last.ahead == 1);
        expect(
          d
              .statusLines()
              .where((String l) => l.startsWith('urgent work'))
              .single,
          contains('owes 20 min on local (the others first)'),
        );
        await a.close();
        await _until(() => d.debugWorld().running.isEmpty);
      },
    );

    test(
      'many small suites are a small job where they were seen to take '
      'minutes only, also by a daemon that just started (BUG-6969)',
      () async {
        // What the scheduler of now weighs 150 suites of 100 ms at.
        const int weightMs = 100 + kDistSuiteOverheadMs;
        Future<bool> small(SchedDaemon d, SchedClient c) async {
          final SchedLease held = await c.lease(
            leaseReq('held', kind: HeavyKind.build),
          );
          final SchedJobHandle h = c.submit(
            jobReq(150, remote: false, weightMs: weightMs),
          );
          final List<SchedJobEvent> ev = collect(h);
          await _until(() => ev.whereType<SchedQueued>().isNotEmpty);
          final bool first = d.statusLines().any(
            (String l) => l.contains('small job, first'),
          );
          h.cancel();
          await _until(() => d.debugWorld().jobs.length == 1);
          await held.release(exitCode: 0);
          return first;
        }

        final SchedDaemon d = await startDaemon(place: schedPlace);
        final SchedClient c = await connect();
        expect(await small(d, c), isFalse, reason: 'nothing measured');
        final SchedJobHandle h = c.submit(
          jobReq(10, remote: false, weightMs: weightMs),
        );
        final List<SchedJobEvent> ev = collect(h);
        await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
        while (ev.whereType<SchedJobDone>().isEmpty) {
          for (final SchedRunLocal r
              in ev.whereType<SchedRunLocal>().toList()) {
            if (d.debugWorld().running.any(
              (SchedRunning t) => t.task == r.task,
            )) {
              h.localDone(
                r.task,
                exitCode: 0,
                ran: Duration(milliseconds: r.units.length * weightMs ~/ 3),
              );
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(await small(d, c), isTrue);
        await c.close();
        // By the journal, for the machine's other daemons too.
        await startDaemon(stateName: 'sched-dev/p', drivesRemotes: false).then((
          SchedDaemon p,
        ) async {
          final SchedClient own = await schedConnectAt(
            Directory('${tmp.path}/sched-dev/p'),
            purpose: 'test',
          );
          clients.add(own);
          expect(await small(p, own), isTrue);
        });
      },
    );

    test('a small job goes before the gate that waits, a big one of the same '
        'checkout behind it; what a small one becomes and what it took '
        'counts', () async {
      final SchedDaemon d = await startDaemon(place: schedPlace);
      final SchedClient a = await connect();
      // A build: no small job, so it counts for nothing.
      final SchedLease la = await a.lease(leaseReq('a', kind: HeavyKind.build));
      final List<SchedJobEvent> gate = collect(
        a.submit(jobReq(1, remote: false, priority: SchedPriority.gate)),
      );
      await _until(() => gate.whereType<SchedQueued>().isNotEmpty);
      final SchedJobHandle small = a.submit(
        jobReq(1, remote: false, weightMs: 240000),
      );
      final List<SchedJobEvent> smallEvents = collect(small);
      final List<SchedJobEvent> second = collect(
        a.submit(jobReq(2, remote: false, weightMs: 60000)),
      );
      await _until(
        () =>
            d
                .statusLines()
                .where((String l) => l.startsWith('queued'))
                .length ==
            3,
      );
      List<String> queued() => <String>[
        for (final String l in d.statusLines())
          if (l.startsWith('queued')) l,
      ];
      expect(queued().first, contains('small job, first'));
      expect(queued()[1], contains('gate priority'));
      expect(queued().last, contains('2 unit(s) pending'));
      expect(queued().last, isNot(contains('small job')));
      await la.release(exitCode: 0);
      await _until(() => smallEvents.whereType<SchedRunLocal>().isNotEmpty);
      expect(gate.whereType<SchedRunLocal>(), isEmpty);
      // Over in no time: the next one is a small job again.
      small.localDone(
        smallEvents.whereType<SchedRunLocal>().single.task,
        exitCode: 0,
      );
      await _until(() => gate.whereType<SchedRunLocal>().isNotEmpty);
      final SchedJobHandle third = a.submit(
        jobReq(1, remote: false, weightMs: 60000),
      );
      collect(third);
      await _until(
        () => queued().any((String l) => l.contains('small job, first')),
      );
      third.more(<SchedUnit>[
        const SchedUnit(id: 9, path: 'test/big_test.dart', weightMs: 3600000),
      ]);
      await _until(
        () => !queued().any((String l) => l.contains('small job, first')),
      );
      expect(second.whereType<SchedRunLocal>(), isEmpty);
      await a.close();
      await _until(() => d.debugWorld().running.isEmpty);
    });

    test(
      'closing the session cancels its queue, lease and remote batches',
      () async {
        final _FakeRemote r1 = _FakeRemote('r1');
        final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
        final SchedClient a = await connect();
        final SchedClient b = await connect();
        await _until(() => r1.probes > 0);
        await _until(() => d.debugWorld().nodes.last.healthy);
        final SchedLease la = await a.lease(leaseReq('a'));
        expect(la.slot, 0);
        final Future<SchedLease> fb = b.lease(leaseReq('b'));
        final SchedJobHandle job = b.submit(jobReq(1, localAllowed: false));
        collect(job);
        await _until(() => r1.running.containsKey(0));
        await _until(
          () => d.debugWorld().jobs.any((SchedJob j) => j.pending.isNotEmpty),
        );
        await b.close();
        await expectLater(fb, throwsA(isA<SchedFailed>()));
        await _until(() => r1.kills.contains(0));
        await _until(
          () => !d.debugWorld().jobs.any((SchedJob j) => j.pending.isNotEmpty),
        );
        await a.close();
        await _until(
          () => d
              .debugWorld()
              .running
              .where((SchedRunning r) => r.node == kSchedLocalNode)
              .isEmpty,
        );
        await _until(() => d.debugWorld().running.isEmpty);
      },
    );

    test(
      'the same run key supersedes the queued run and keeps its place',
      () async {
        final SchedDaemon d = await startDaemon();
        final SchedClient a = await connect();
        final SchedClient b = await connect();
        final SchedClient c = await connect();
        final SchedLease la = await a.lease(leaseReq('a'));
        final Future<SchedLease> fb = b.lease(leaseReq('b', runKey: 'k'));
        await _until(() => d.debugWorld().jobs.length == 2);
        final int bQueued = d
            .debugWorld()
            .jobs
            .firstWhere((SchedJob j) => j.pending.isNotEmpty)
            .submittedUs;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final Future<SchedLease> fc = c.lease(leaseReq('c', runKey: 'k'));
        await expectLater(fb, throwsA(isA<SchedSuperseded>()));
        await _until(() => d.debugWorld().jobs.length == 2);
        final SchedJob cJob = d.debugWorld().jobs.firstWhere(
          (SchedJob j) => j.pending.isNotEmpty,
        );
        expect(cJob.submittedUs, bQueued);
        await la.release();
        expect((await fc.timeout(const Duration(seconds: 10))).slot, 0);
      },
    );

    test(
      'hopeless: predicted too long (gives up now) and limit reached',
      () async {
        Duration? predicted = const Duration(minutes: 10);
        await startDaemon(
          eta:
              (
                SchedWorld w,
                String job, {
                SchedWorldExtras extras = const SchedWorldExtras(),
              }) => predicted,
        );
        final SchedClient a = await connect();
        final SchedClient b = await connect();
        await a.lease(leaseReq('a'));
        Object? err;
        try {
          await b.lease(leaseReq('b', waitMax: const Duration(minutes: 1)));
        } on Object catch (e) {
          err = e;
        }
        expect(err, isA<SchedHopeless>());
        expect((err! as SchedHopeless).eta, isNotNull);
        expect('$err', contains('gives up now'));
        predicted = null;
        try {
          await b.lease(
            leaseReq('b2', waitMax: const Duration(milliseconds: 300)),
          );
          err = null;
        } on Object catch (e) {
          err = e;
        }
        expect(err, isA<SchedHopeless>());
        expect((err! as SchedHopeless).eta, isNull);
        expect('$err', contains('not admitted after'));
      },
    );
  }

  if (part == SchedDaemonPart.leases) {
    group('local leases', leaseTests);
  }

  void jobTests() {
    test('mixed local / remote placement event sequence', () async {
      final _FakeRemote r1 = _FakeRemote('r1');
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final SchedJobHandle h = c.submit(jobReq(3));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
      await _until(() => r1.running.containsKey(0));
      await _until(() => ev.whereType<SchedRemoteLine>().isNotEmpty);
      r1.finish(0, exitCode: 0);
      await _until(() => ev.whereType<SchedRemoteDone>().length == 1);
      await _until(() => r1.running.containsKey(0));
      r1.finish(0, exitCode: 1);
      await _until(() => ev.whereType<SchedRemoteDone>().length == 2);
      final SchedRunLocal local = ev.whereType<SchedRunLocal>().single;
      h.localDone(local.task, exitCode: 0, ran: const Duration(seconds: 1));
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(ev.last, isA<SchedJobDone>());
      final List<int> units = <int>[
        ...local.units,
        for (final SchedRemoteStarted s in ev.whereType<SchedRemoteStarted>())
          ...s.units,
      ]..sort();
      expect(units, <int>[0, 1, 2]);
      expect(
        ev.whereType<SchedRemoteDone>().map((SchedRemoteDone e) => e.exitCode),
        <int>[0, 1],
      );
      expect(local.childEnvironment[kHeavyLeaseEnv], isNotEmpty);
    });

    test('a warm commit read from the machine\'s record is read once per '
        'use: another scheduler here may change it between two reads '
        '(2026-12-08: a placement round threw on the second read)', () async {
      int reads = 0;
      final _FakeRemote r1 = _FakeRemote('r1')
        ..autoFinish = true
        // Warm on every other read, as a record another scheduler rewrites.
        ..warmOf = (int slot) => (reads++).isEven ? 'abcdef0123456789' : null;
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      for (int i = 0; i < 4; i++) {
        d.statusLines();
      }
      final SchedJobHandle h = c.submit(jobReq(1, localAllowed: false));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(ev.whereType<SchedRemoteDone>(), isNotEmpty);
      expect(reads, greaterThan(1));
    });

    test('a remote node books what its tasks book against the budget its '
        'probe gave (2026-12-02: remote tasks booked 0 MB)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 2)..memTotalMb = 16384;
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      expect(
        d.debugWorld().nodes.last.memBudgetMb,
        defaultHeavyBudgetMb(16384),
      );
      SchedJobRequest big() => SchedJobRequest(
        kind: SchedJobKind.test,
        label: 'big',
        cwd: tmp.path,
        worktreeRoot: null,
        units: <SchedUnit>[
          SchedUnit(id: 0, path: 'test/u0_test.dart', weightMs: 1000),
        ],
        work: const SchedTestWork(package: 'fushi'),
        localBookMb: 8192,
        localCapMb: 8192,
        localAllowed: false,
        worktreeExclusive: false,
        snapshot: SchedSnapshot(
          repoRoot: tmp.path,
          commit: 'c',
          base: 'b',
          tree: 't',
        ),
        flutterVersion: '3.50.0',
      );
      final List<SchedJobEvent> a = collect(c.submit(big()));
      final List<SchedJobEvent> b = collect(c.submit(big()));
      await _until(() => r1.running.length == 1);
      expect(
        d.debugWorld().running.single.memMb,
        8192,
        reason: 'a remote task books its job memory',
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(
        r1.running.length,
        1,
        reason: 'the second slot is free but 8192 + 8192 MB exceeds the budget',
      );
      r1.finish(r1.running.keys.single, exitCode: 0);
      await _until(
        () =>
            (a.whereType<SchedJobDone>().isNotEmpty ? 1 : 0) +
                (b.whereType<SchedJobDone>().isNotEmpty ? 1 : 0) ==
            1,
      );
      await _until(() => r1.running.length == 1);
      r1.finish(r1.running.keys.single, exitCode: 0);
      await _until(
        () =>
            a.whereType<SchedJobDone>().isNotEmpty &&
            b.whereType<SchedJobDone>().isNotEmpty,
      );
    });

    // BUG-6427: a change waited for a moment with no remote task at all, and
    // new batches kept being placed meanwhile, so on a busy day it never came.
    group('a changed config takes effect node by node', () {
      late List<SchedRemoteEntry> asked;
      late List<String> log;
      int writes = 0;

      /// What an editor's save of the config is to the daemon.
      void change(List<SchedRemoteEntry> entries) {
        asked = entries;
        File(
          configPath(),
        ).setLastModifiedSync(DateTime(2026, 1, 1, 0, 0, ++writes));
      }

      Future<SchedDaemon> start(List<SchedRemoteEntry> entries) {
        asked = entries;
        log = <String>[];
        return startDaemon(
          remotesOf: (String _) => asked,
          onLog: log.add,
          place: _GreedyPolicy(remoteFirst: true).call,
        );
      }

      int count(String text) =>
          log.where((String l) => l.contains(text)).length;

      SchedNode? node(SchedDaemon d, String name) => d
          .debugWorld()
          .nodes
          .where((SchedNode n) => n.name == name)
          .firstOrNull;

      test('a new node is there while another one works, which keeps its '
          'batch and its locks', () async {
        final _FakeRemote r1 = _FakeRemote('r1');
        final _FakeRemote r2 = _FakeRemote('r2');
        final SchedDaemon d = await start(<SchedRemoteEntry>[_entry(r1)]);
        final SchedClient c = await connect();
        await _until(() => node(d, 'r1')?.healthy ?? false);
        final SchedJobHandle h = c.submit(jobReq(3, localAllowed: false));
        collect(h);
        await _until(() => r1.running.isNotEmpty);

        change(<SchedRemoteEntry>[_entry(r1), _entry(r2)]);
        await _until(() => r2.running.isNotEmpty);
        expect(r1.running, isNotEmpty, reason: 'its batch still runs');
        expect((r1.closes, r1.kills.length), (0, 0));
        // r1 goes on with the last unit.
        r1.finish(0, exitCode: 0);
        await _until(() => r1.runCount == 2);
        // Several ticks later: the one change was told once.
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(count('workers config changed'), 1);
      });

      test('a node whose entry changed ends its batch, takes no new one, and '
          'the new one takes its place', () async {
        final _FakeRemote was = _FakeRemote('r1');
        final _FakeRemote now = _FakeRemote('r1');
        final SchedDaemon d = await start(<SchedRemoteEntry>[
          _entry(was, spec: 'a'),
        ]);
        final SchedClient c = await connect();
        await _until(() => node(d, 'r1')?.healthy ?? false);
        final SchedJobHandle h = c.submit(jobReq(2, localAllowed: false));
        final List<SchedJobEvent> events = collect(h);
        await _until(() => was.running.isNotEmpty);

        change(<SchedRemoteEntry>[_entry(now, spec: 'b')]);
        await _until(() => count('r1: replaced in the config') == 1);
        expect(was.closes, 0);
        expect(
          node(d, 'r1')!.healthy,
          isTrue,
          reason: 'work only it can do waits for the next one',
        );
        was.finish(0, exitCode: 0);
        await _until(() => now.running.isNotEmpty);
        expect((was.runCount, was.closes, was.kills.length), (1, 1, 0));
        now.finish(0, exitCode: 0);
        await _until(() => events.whereType<SchedJobDone>().isNotEmpty);
        expect(now.closes, 0);
      });

      test('a removed node ends its batch and goes; put back before that, it '
          'stays', () async {
        final _FakeRemote r1 = _FakeRemote('r1');
        final SchedDaemon d = await start(<SchedRemoteEntry>[_entry(r1)]);
        final SchedClient c = await connect();
        await _until(() => node(d, 'r1')?.healthy ?? false);
        collect(c.submit(jobReq(1, localAllowed: false)));
        await _until(() => r1.running.isNotEmpty);

        change(const <SchedRemoteEntry>[]);
        await _until(() => node(d, 'r1')?.healthy == false);
        change(<SchedRemoteEntry>[_entry(r1)]);
        await _until(() => node(d, 'r1')!.healthy);
        change(const <SchedRemoteEntry>[]);
        await _until(() => node(d, 'r1')?.healthy == false);
        expect((r1.closes, r1.kills.length), (0, 0));
        r1.finish(0, exitCode: 0);
        await _until(() => node(d, 'r1') == null);
        expect(r1.closes, 1);
      });
    });

    test('a slot only a prefetch locked is released when idle and at exit; '
        'prefetch goes only to nodes that may run the job', () async {
      final _FakeRemote r1 = _FakeRemote('r1');
      final _FakeRemote old = _FakeRemote('old')..flutterVersion = '3.47.6';
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[r1, old],
        remoteIdleRelease: const Duration(milliseconds: 300),
        slots: 1,
      );
      final SchedClient c = await connect();
      await _until(
        () =>
            d.debugWorld().nodes.where((SchedNode n) => n.healthy).length == 3,
      );
      // A job every node may run (old only by its Flutter version not).
      final SchedJobHandle h0 = c.submit(jobReq(1));
      collect(h0);
      // A job pinned to this machine:
      final SchedJobHandle h1 = c.submit(
        SchedJobRequest(
          kind: SchedJobKind.test,
          label: 'pinned',
          cwd: tmp.path,
          worktreeRoot: null,
          units: const <SchedUnit>[
            SchedUnit(id: 0, path: 'test/p_test.dart', weightMs: 1000),
          ],
          work: const SchedTestWork(package: 'fushi'),
          localBookMb: 1000,
          localCapMb: 1000,
          worktreeExclusive: false,
          snapshot: SchedSnapshot(
            repoRoot: tmp.path,
            commit: 'pinned',
            base: 'b',
            tree: 't',
          ),
          flutterVersion: '3.50.0',
          nodes: const <String>{kSchedLocalNode},
        ),
      );
      collect(h1);
      await _until(() => r1.prefetched.isNotEmpty || r1.runCount > 0);
      expect(r1.prefetched, isNot(contains('pinned')));
      expect(old.prefetched, isEmpty, reason: 'Flutter 3.47.6 != 3.50.0');
      // r1 took slot 0 for jobReq's snapshot (prefetch or a batch); once
      // nothing runs there it is let go after the idle time.
      await _until(() => r1.held.isNotEmpty);
      for (final int slot in r1.running.keys.toList()) {
        r1.finish(slot, exitCode: 0);
      }
      await _until(() => r1.releases.isNotEmpty);
      expect(r1.held, isEmpty);
      // A slot locked by a prefetch alone, no task ever on it: idle too.
      r1.held.add(0);
      await _until(() => r1.releases.length >= 2);
      expect(r1.held, isEmpty);
      // And at exit: the node is closed (sched_remote.dart close: every
      // lock, held or still being taken, is let go).
      r1.held.add(0);
      await d.stop();
      expect(r1.closes, 1);
      expect(r1.held, isEmpty);
    });

    test('infra failures move units to another node, then local or '
        'unplaceable', () async {
      final _FakeRemote r1 = _FakeRemote('r1')..autoInfra = 'ssh dropped';
      final _FakeRemote r2 = _FakeRemote('r2')..autoInfra = 'ssh dropped';
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[r1, r2],
        place: _GreedyPolicy(remoteFirst: true).call,
      );
      final SchedClient c = await connect();
      await _until(
        () =>
            d.debugWorld().nodes.where((SchedNode n) => n.healthy).length == 3,
      );
      final SchedJobHandle h = c.submit(jobReq(1));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
      expect(r1.runCount + r2.runCount, 2);
      expect(ev.whereType<SchedNote>().length, greaterThanOrEqualTo(2));
      h.localDone(ev.whereType<SchedRunLocal>().single.task, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);

      final SchedJobHandle h2 = c.submit(jobReq(1, localAllowed: false));
      final List<SchedJobEvent> ev2 = collect(h2);
      await _until(() => ev2.whereType<SchedJobDone>().isNotEmpty);
      final SchedUnplaceable u = ev2.whereType<SchedUnplaceable>().single;
      expect(u.units, <int>[0]);
      expect(u.why, anyOf(contains('r1'), contains('r2')));
      expect(u.noNode, isFalse);
      expect(ev2.whereType<SchedRunLocal>(), isEmpty);
    });

    // 2026-12-31: two cloud machines the snapshot did not get to were enough to
    // keep a suite off all the others, "failed it there"; 130 of them.
    test('what never began on two nodes runs on a third, and only a node it '
        'was not run on for good is left out, with the reason', () async {
      for (final SchedRemoteFailureKind kind in <SchedRemoteFailureKind>[
        SchedRemoteFailureKind.unreachable,
        SchedRemoteFailureKind.other,
        SchedRemoteFailureKind.noEvents,
        SchedRemoteFailureKind.prepare,
      ]) {
        final List<_FakeRemote> bad = <_FakeRemote>[
          // Others each time: how a node fared outlives the scheduler.
          for (final int n in <int>[1, 2])
            _FakeRemote('${kind.name}$n')
              ..readyFault = () => SchedRemoteFailure(kind, 'no room for it'),
        ];
        final _FakeRemote r3 = _FakeRemote('r3')..autoFinish = true;
        final SchedDaemon d = await startDaemon(
          stateName: 'sched',
          remotes: <SchedRemote>[...bad, r3],
          place: _GreedyPolicy(remoteFirst: true).call,
        );
        final SchedClient c = await connect();
        await _until(
          () =>
              d.debugWorld().nodes.where((SchedNode n) => n.healthy).length ==
              4,
        );
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        expect(ev.whereType<SchedUnplaceable>(), isEmpty, reason: kind.name);
        expect(ev.whereType<SchedRemoteDone>().single.node, 'r3');
        await c.close();
        clients.remove(c);
        await d.stop();
        daemons.remove(d);
      }
    });

    test('a snapshot that does not get out counts against no node and no '
        'suite: it is sent again', () async {
      int fails = 6;
      final List<_FakeRemote> all = <_FakeRemote>[
        for (final String n in <String>['r1', 'r2'])
          _FakeRemote(n)
            ..autoFinish = true
            ..readyFault = () => fails-- > 0
                ? const SchedRemoteFailure(
                    SchedRemoteFailureKind.link,
                    'HTTP 408',
                  )
                : null,
      ];
      final SchedDaemon d = await startDaemon(
        remotes: all,
        busyBackoff: const Duration(milliseconds: 50),
        place: _GreedyPolicy(remoteFirst: true).call,
      );
      final SchedClient c = await connect();
      await _until(
        () =>
            d.debugWorld().nodes.where((SchedNode n) => n.healthy).length == 3,
      );
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(3, localAllowed: false)),
      );
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(ev.whereType<SchedUnplaceable>(), isEmpty);
      expect(fails, lessThanOrEqualTo(0));
      expect(
        d.debugWorld().nodes.where((SchedNode n) => n.healthy),
        hasLength(3),
        reason: 'none quarantined',
      );
    });

    test(
      'a suite cut short on two nodes goes to no other, and is said so',
      () async {
        final List<_FakeRemote> all = <_FakeRemote>[
          for (final String n in <String>['r1', 'r2', 'r3'])
            _FakeRemote(n)
              ..says.add('{"type":"start","time":0}')
              ..autoInfra = 'the machine went down',
        ];
        final SchedDaemon d = await startDaemon(
          remotes: all,
          place: _GreedyPolicy(remoteFirst: true).call,
        );
        final SchedClient c = await connect();
        await _until(
          () =>
              d.debugWorld().nodes.where((SchedNode n) => n.healthy).length ==
              4,
        );
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        expect(all.map((_FakeRemote r) => r.runCount), <int>[1, 1, 0]);
        expect(
          ev.whereType<SchedUnplaceable>().single.why,
          allOf(
            contains('r3: avoided (not run there: cut short on r1'),
            contains('the machine went down'),
            isNot(contains('failed it there')),
          ),
        );
      },
    );

    test('a remote slot that keeps answering busy never holds a one-suite '
        'job back from a free local slot (2026-11-30: such a job waited six '
        'minutes for a node another run held)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', platform: DistPlatform.windows);
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[r1],
        place: schedPlace,
        compat: false,
        busyBackoff: const Duration(seconds: 2),
        probeEvery: const Duration(milliseconds: 100),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      // r1 proves itself far faster than this machine.
      final SchedJobHandle warm = c.submit(jobReq(1, localAllowed: false));
      final List<SchedJobEvent> wev = collect(warm);
      await _until(() => r1.running.containsKey(0));
      r1.finish(0, exitCode: 0);
      await _until(() => wev.whereType<SchedJobDone>().isNotEmpty);
      warm.cancel();
      // From now on someone else's run holds r1's slot, for as long as the
      // test lasts.
      int busy = 0;
      r1.readyFault = () {
        busy++;
        return const SchedRemoteFailure(
          SchedRemoteFailureKind.busy,
          'in use by dist_test run X',
        );
      };
      final SchedJobHandle h = c.submit(
        jobReq(
          1,
          unitList: <SchedUnit>[
            const SchedUnit(
              id: 0,
              path: 'test/one_test.dart',
              weightMs: 100000,
            ),
          ],
        ),
      );
      final List<SchedJobEvent> ev = collect(h);
      // The fast node goes first and answers busy once; from then on its
      // slot has no expected end, so it is no reason to wait and the job
      // runs here (it kept being held back for the "soon free" slot and
      // sent there again after every backoff before).
      await _until(
        () => ev.whereType<SchedRunLocal>().isNotEmpty,
        timeout: const Duration(seconds: 5),
      );
      expect(busy, 1);
    });

    // 2026-12-04: this machine's private daemons held the remote slots
    // between their batches and the shared daemon met them busy 471 times,
    // backing off as if another machine's run held them (self-mac ran 2 %
    // of the time). A slot another scheduler here uses is a fact read from
    // the machine's record: placed around, never backed off from.
    test('a slot another scheduler here uses is placed around without a '
        'backoff, and every remote task ends by yielding its slot', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 2)
        ..elsewhere[0] = 'scheduler pid 1 (sched-dev/x)';
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[r1],
        place: schedPlace,
        compat: false,
        // Any backoff would outlast the test.
        busyBackoff: const Duration(hours: 1),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      await _until(() => d.debugWorld().nodes.last.busySlots.contains(0));

      final SchedJobHandle h = c.submit(jobReq(1, localAllowed: false));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => r1.running.isNotEmpty);
      expect(r1.running.keys, <int>[1], reason: 'slot 0 is in use here');
      r1.finish(1, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      await _until(() => r1.yields.contains(1));

      // The other scheduler is done with slot 0; this one claims it in a
      // race it loses once (`taken`): no backoff, the units come back and
      // the slot is used as soon as the record says it is free.
      r1.elsewhere.clear();
      await _until(() => d.debugWorld().nodes.last.busySlots.isEmpty);
      r1.readyScript.add(
        const SchedRemoteFailure(
          SchedRemoteFailureKind.taken,
          'r1#1: in use by scheduler pid 2 (sched-dev/y)',
        ),
      );
      final SchedJobHandle h2 = c.submit(jobReq(2, localAllowed: false));
      final List<SchedJobEvent> ev2 = collect(h2);
      await _until(() {
        for (final int slot in r1.running.keys.toList()) {
          r1.finish(slot, exitCode: 0);
        }
        return ev2.whereType<SchedJobDone>().isNotEmpty;
      });
      expect(r1.readyScript, isEmpty, reason: 'the taken answer was met');
      expect(d.debugWorld().nodes.last.busySlots, isEmpty);
      expect(
        ev2.whereType<SchedNote>().where(
          (SchedNote n) => n.text.contains('go elsewhere'),
        ),
        isEmpty,
        reason: 'taken is no failure the client hears of',
      );
      // Every batch that ran and the one that was taken yielded its slot.
      await _until(() => r1.yields.length == r1.runCount + 1);
    });

    test('the busy backoff doubles for each busy answer in a row, capped', () {
      expect(
        <int>[
          for (int streak = 1; streak <= 6; streak++)
            schedBusyBackoffFactor(streak),
        ],
        <int>[1, 2, 4, 8, 8, 8],
      );
    });

    test(
      'busy, unreachable and prepare failures change the node state',
      () async {
        final _FakeRemote r1 = _FakeRemote('r1');
        final SchedDaemon d = await startDaemon(
          remotes: <SchedRemote>[r1],
          busyBackoff: const Duration(milliseconds: 400),
          probeEvery: const Duration(milliseconds: 300),
        );
        final SchedClient c = await connect();
        await _until(() => d.debugWorld().nodes.last.healthy);
        SchedNode r1Node() => d.debugWorld().nodes.last;

        // busy: the slot counts as taken for the backoff, then is used.
        r1.readyScript.add(
          const SchedRemoteFailure(SchedRemoteFailureKind.busy, 'locked'),
        );
        final SchedJobHandle h = c.submit(jobReq(1, localAllowed: false));
        final List<SchedJobEvent> ev = collect(h);
        // Taken as a node fact, not as a task of ours with an end.
        await _until(() => r1Node().busySlots.contains(0));
        expect(d.debugWorld().running, isEmpty);
        await _until(() => r1.running.containsKey(0));
        r1.finish(0, exitCode: 0);
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        // The journal says busy, not infra, for the slot someone else held
        // (sched_stats.dart counts it apart), and the slot count with it.
        final List<Map<String, Object?>> journal = <Map<String, Object?>>[
          for (final String l in File(
            '${tmp.path}/sched/tasks.jsonl',
          ).readAsLinesSync())
            (jsonDecode(l) as Map<Object?, Object?>).cast<String, Object?>(),
        ];
        expect(journal.map((Map<String, Object?> l) => l['outcome']), <String>[
          'busy',
          'ok',
        ]);
        expect(journal.last['nodeSlots'], 1);
        // Queued from when its unit went back to the queue after busy, not
        // from the job's submission.
        expect(
          journal.last['queuedUs']! as int,
          greaterThanOrEqualTo(journal.first['endedUs']! as int),
        );

        // unreachable: unhealthy until a probe succeeds.
        r1.readyScript.add(
          const SchedRemoteFailure(SchedRemoteFailureKind.unreachable, 'eof'),
        );
        r1.probeGate = Completer<void>();
        final SchedJobHandle h2 = c.submit(jobReq(1, localAllowed: false));
        final List<SchedJobEvent> ev2 = collect(h2);
        await _until(() => !r1Node().healthy);
        expect(r1Node().unhealthyWhy, contains('unreachable'));
        r1.probeGate!.complete();
        r1.probeGate = null;
        await _until(() => r1Node().healthy);
        await _until(() => r1.running.containsKey(0));
        r1.finish(0, exitCode: 0);
        await _until(() => ev2.whereType<SchedJobDone>().isNotEmpty);

        // machine: the node itself refuses every prepare -- quarantined at
        // once, whatever a probe says, instead of tried with each new
        // prepare key (2026-12-02: wight-win, errno 448 in pub get), until
        // its trial batch comes to a verdict (BUG-5975).
        r1.readyScript.add(
          const SchedRemoteFailure(
            SchedRemoteFailureKind.machine,
            'prepare: this machine refuses it: errno = 448',
          ),
        );
        final SchedJobHandle hm = c.submit(jobReq(1, localAllowed: false));
        collect(hm);
        await _until(() => !r1Node().healthy);
        expect(r1Node().unhealthyWhy, contains('errno = 448'));
        expect(r1Node().unhealthyWhy, contains('quarantined'));
        final int probes = r1.probes;
        d.debugProbeAll();
        await _until(() => r1.probes > probes);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(
          r1Node().healthy,
          isFalse,
          reason: 'a probe that answers does not lift a quarantine',
        );
        expect(r1Node().unhealthyWhy, contains('errno = 448'));
        d.debugEndQuarantineRest('r1');
        await _until(() => r1Node().healthy);
        if (r1.running.containsKey(0)) r1.finish(0, exitCode: 0);

        // prepare: the prepare key is avoided on that node.
        r1.readyScript.add(
          const SchedRemoteFailure(SchedRemoteFailureKind.prepare, 'pub get'),
        );
        final SchedJobHandle h3 = c.submit(
          jobReq(1, localAllowed: false, prepareKey: 'pk1'),
        );
        collect(h3);
        await _until(() => r1Node().cannotPrepare.contains('pk1'));
      },
    );

    test('a batch its worker did not sample books nothing: the journal says '
        'why, with no peak, and a later daemon counts none of it '
        '(2026-12-02: self-mac)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)..memTotalMb = 16384;
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      for (int i = 0; i < 6; i++) {
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => r1.running.containsKey(0));
        r1.finish(0, exitCode: 0, peakNone: 'ended before a second look');
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      }
      expect(d.debugWorld().nodes.last.measuredMb, isEmpty);
      final List<Map<String, Object?>> journal = <Map<String, Object?>>[
        for (final String l in File(
          '${tmp.path}/sched/tasks.jsonl',
        ).readAsLinesSync())
          jsonDecode(l) as Map<String, Object?>,
      ];
      expect(journal, hasLength(6));
      for (final Map<String, Object?> line in journal) {
        expect(line.containsKey('peakMb'), isFalse, reason: '$line');
        expect(line['peakNone'], 'ended before a second look');
      }
      await d.stop();
      final SchedDaemon d2 = await startDaemon(remotes: <SchedRemote>[r1]);
      await connect();
      await _until(() => d2.debugWorld().nodes.last.healthy);
      expect(d2.debugWorld().nodes.last.measuredMb, isEmpty);
    });

    test('remote peaks book their node and kind; past its ceiling a batch '
        'is reported and goes elsewhere (2026-12-02)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)..memTotalMb = 16384;
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      SchedNode r1Node() =>
          d.debugWorld().nodes.firstWhere((SchedNode n) => n.name == 'r1');
      expect(r1Node().measuredMb, isEmpty);
      final List<int> peaks = <int>[3000, 3100, 3200, 3300, 3400];
      for (final int peak in peaks) {
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => r1.running.containsKey(0));
        r1.finish(0, exitCode: 0, peakMb: peak);
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      }
      expect(
        r1.memoryAsked.first?.capMb,
        schedRemoteCapMb(1000, 16384),
        reason: 'the ceiling a worker holds the batch to',
      );
      expect(r1Node().measuredMb['test'], 3840, reason: 'p95 + 10%');
      final List<Map<String, Object?>> journal = <Map<String, Object?>>[
        for (final String l in File(
          '${tmp.path}/sched/tasks.jsonl',
        ).readAsLinesSync())
          jsonDecode(l) as Map<String, Object?>,
      ];
      expect(journal.last['peakMb'], 3400);

      // A daemon that starts later books by the journal.
      await d.stop();
      final SchedDaemon d2 = await startDaemon(remotes: <SchedRemote>[r1]);
      // Its remotes come from the config a client's hello names.
      final SchedClient c2 = await connect();
      await _until(() => d2.debugWorld().nodes.last.healthy);
      expect(d2.debugWorld().nodes.last.measuredMb['test'], 3840);

      // Over its ceiling: not a verdict, and not there again. An analyze
      // of one scope: every batch of its key has the same shape.
      const SchedAnalyzeWork whole = SchedAnalyzeWork(
        options: <String>[],
        paths: <String>[],
      );
      final List<SchedJobEvent> ev = collect(
        c2.submit(
          jobReq(
            1,
            localAllowed: false,
            kind: SchedJobKind.analyze,
            work: whole,
          ),
        ),
      );
      await _until(() => r1.running.containsKey(0));
      r1.finish(0, exitCode: 143, overCap: (capMb: 1000, seenMb: 12500));
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(ev.whereType<SchedRemoteDone>(), isEmpty, reason: 'no verdict');
      final Map<String, Object?> last =
          jsonDecode(
                File('${tmp.path}/sched/tasks.jsonl').readAsLinesSync().last,
              )
              as Map<String, Object?>;
      expect('${last['infra']}', contains('memory ceiling'));
      expect(last['peakMb'], 12500);
      expect(last['overCapMb'], 1000);

      // Ended at its ceiling: what it reached is what the key needs there
      // at least -- here past the node's 12288 MB budget, so it cannot run
      // there any more, at once, not after five such runs -- and a daemon
      // that starts later knows it. The tests' key is not touched.
      final String analyzeKey = schedMemKey(
        SchedJobKind.analyze,
        whole.memScope,
      );
      expect(
        d2.debugWorld().nodes.last.measuredMb[analyzeKey],
        greaterThan(12288),
      );
      expect(d2.debugWorld().nodes.last.measuredMb['test'], 3840);
      SchedJob view(SchedJobKind kind, String? scope) => SchedJob(
        id: 'x',
        session: 's',
        kind: kind,
        submittedUs: 0,
        pending: const <SchedUnit>[SchedUnit(id: 0, path: 'x', weightMs: 1)],
        remoteAllowed: true,
        localAllowed: false,
        memMb: 1000,
        capMb: 1000,
        memScope: scope,
        flutterVersion: '3.50.0',
      );
      expect(
        schedFeasibleNodes(
          view(SchedJobKind.analyze, whole.memScope),
          d2.debugWorld().nodes,
        ),
        isNot(contains('r1')),
      );
      expect(
        schedFeasibleNodes(
          view(SchedJobKind.test, null),
          d2.debugWorld().nodes,
        ),
        contains('r1'),
      );
      await d2.stop();
      final SchedDaemon d3 = await startDaemon(remotes: <SchedRemote>[r1]);
      await connect();
      await _until(() => d3.debugWorld().nodes.last.healthy);
      expect(
        d3.debugWorld().nodes.last.measuredMb[analyzeKey],
        greaterThan(12288),
      );
    });

    test('a test batch ended at a node\'s ceiling is one more sample of its '
        'key, never a floor that bars the class there: its key carries the '
        'batch shape, and one fat batch is no measure of the others '
        '(review of #4794)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)..memTotalMb = 16384;
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      SchedNode r1Node() =>
          d.debugWorld().nodes.firstWhere((SchedNode n) => n.name == 'r1');
      const SchedTestWork small = SchedTestWork(
        package: 'fushi',
        memScope: 'small',
      );
      const SchedTestWork large = SchedTestWork(
        package: 'fushi',
        memScope: 'large:j4',
      );
      Future<void> one(SchedTestWork w, {int? peak, int? overSeen}) async {
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false, work: w)),
        );
        await _until(() => r1.running.containsKey(0));
        r1.finish(
          0,
          exitCode: overSeen == null ? 0 : 143,
          peakMb: peak,
          overCap: overSeen == null ? null : (capMb: 1000, seenMb: overSeen),
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      }

      for (int i = 0; i < 20; i++) {
        await one(small, peak: 2000 + i);
      }
      for (int i = 0; i < 5; i++) {
        await one(large, peak: 6000);
      }
      // Each shape books by its own batches.
      expect(r1Node().measuredMb['test:small'], heavyPadMb(2018));
      expect(r1Node().measuredMb['test:large:j4'], heavyPadMb(6000));
      await one(small, overSeen: 12500);
      // One sample among twenty-one: p95 + 10% does not move to it, and
      // nothing holds the key at what that batch reached.
      expect(r1Node().measuredMb['test:small'], lessThan(12288));
      expect(
        schedFeasibleNodes(
          SchedJob(
            id: 'x',
            session: 's',
            kind: SchedJobKind.test,
            submittedUs: 0,
            pending: const <SchedUnit>[
              SchedUnit(id: 0, path: 'x', weightMs: 1),
            ],
            remoteAllowed: true,
            localAllowed: false,
            memMb: 1000,
            capMb: 1000,
            memScope: small.memScope,
            flutterVersion: '3.50.0',
          ),
          d.debugWorld().nodes,
        ),
        contains('r1'),
      );
    });

    test('what remote nodes measured is the machine\'s: a private daemon '
        '(its own state directory and journal) books by what the shared '
        'one measured, and the shared one by what it measures (review of '
        '#4794)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)..memTotalMb = 16384;
      final SchedDaemon shared = await startDaemon(remotes: <SchedRemote>[r1]);
      final SchedClient c = await connect();
      await _until(() => shared.debugWorld().nodes.last.healthy);
      for (final int peak in <int>[3000, 3100, 3200, 3300, 3400]) {
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => r1.running.containsKey(0));
        r1.finish(0, exitCode: 0, peakMb: peak);
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      }
      expect(
        File('${tmp.path}/$kSchedPeaksFile').readAsLinesSync(),
        hasLength(5),
      );
      final SchedDaemon private = await startDaemon(
        remotes: <SchedRemote>[r1],
        stateName: 'sched-dev/abc',
      );
      private.debugUseConfig(configPath());
      private.debugProbeAll();
      await _until(() => private.debugWorld().nodes.last.healthy);
      expect(
        File('${tmp.path}/sched-dev/abc/tasks.jsonl').existsSync(),
        isFalse,
        reason: 'nothing of it comes from its own journal',
      );
      expect(private.debugWorld().nodes.last.measuredMb['test'], 3840);
      // Measured later by the shared daemon: the private one sees it at
      // once, without restarting.
      for (int i = 0; i < 20; i++) {
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => r1.running.containsKey(0));
        r1.finish(0, exitCode: 0, peakMb: 9000);
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      }
      expect(
        private.debugWorld().nodes.last.measuredMb['test'],
        heavyPadMb(9000),
      );
    });

    test('没有机器不算机器坏了：不隔离，也不算那批测试在那里失败过', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)
        ..autoFinish = true
        ..readyScript.addAll(<SchedRemoteFailure>[
          for (int i = 0; i < 4; i++)
            const SchedRemoteFailure(
              SchedRemoteFailureKind.gone,
              'the cloud machine ended',
            ),
        ]);
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[r1],
        probeEvery: const Duration(milliseconds: 50),
      );
      final SchedClient c = await connect();
      for (int job = 0; job < 2; job++) {
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        expect(ev.whereType<SchedUnplaceable>(), isEmpty);
      }
      expect(r1.readyScript, isEmpty);
      expect(r1.runCount, 2);
      expect(d.debugWorld().nodes.last.healthy, isTrue);
    });

    // Review of #4869: every daemon here probed every node on its own and
    // kept its own failure marks; N daemons asked a friend's machine N times
    // a minute and learnt each failure again by sending it work.
    test('a remote node is probed by one scheduler of the machine, the others '
        'read its result; what one learns of it the others know', () async {
      final _FakeRemote a = _FakeRemote('r1', slots: 1)
        ..memTotalMb = 16384
        ..probeGate = Completer<void>();
      final _FakeRemote b = _FakeRemote('r1', slots: 1)..memTotalMb = 16384;
      final SchedDaemon shared = await startDaemon(remotes: <SchedRemote>[a]);
      final SchedClient c = await connect();
      await _until(() => a.probes == 1);
      final SchedDaemon private = await startDaemon(
        remotes: <SchedRemote>[b],
        stateName: 'sched-dev/abc',
      );
      private.debugUseConfig(configPath());
      private.debugProbeAll();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(b.probes, 0, reason: 'the shared daemon probes it right now');
      expect(private.debugWorld().nodes.last.healthy, isFalse);

      a.probeGate!.complete();
      a.probeGate = null;
      await _until(() => private.debugWorld().nodes.last.healthy);
      expect(b.probes, 0, reason: 'it read the shared daemon\'s probe');
      expect(shared.debugWorld().nodes.last.healthy, isTrue);

      // A prepare key the shared daemon failed on r1 is avoided there by
      // the private one too, without sending it work first.
      a.readyScript.add(
        const SchedRemoteFailure(SchedRemoteFailureKind.prepare, 'pub get'),
      );
      collect(c.submit(jobReq(1, localAllowed: false, prepareKey: 'pk1')));
      await _until(
        () => shared.debugWorld().nodes.last.cannotPrepare.contains('pk1'),
      );
      await _until(
        () => private.debugWorld().nodes.last.cannotPrepare.contains('pk1'),
      );
      expect(b.probes, 0);
    });

    // Review of #4869: the daemon's own reason (no develop worker files
    // for a trusted node) was kept from its own probes; with another
    // daemon probing the node it was never learnt, and once learnt never
    // cleared.
    test('a reason of this daemon\'s own counts whoever probes the node, '
        'and goes the moment it does', () async {
      final _FakeRemote a = _FakeRemote('r1', slots: 1)..memTotalMb = 16384;
      final _FakeRemote b = _FakeRemote('r1', slots: 1)
        ..memTotalMb = 16384
        ..ownWhy = 'develop\'s worker scripts not read yet (offline)';
      final SchedDaemon shared = await startDaemon(remotes: <SchedRemote>[a]);
      await connect(); // probes run while there are clients
      await _until(() => shared.debugWorld().nodes.last.healthy);
      final SchedDaemon private = await startDaemon(
        remotes: <SchedRemote>[b],
        stateName: 'sched-dev/abc',
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(b.probes, 0, reason: 'the shared daemon probed it just now');
      final SchedNode seen = private.debugWorld().nodes.last;
      expect(seen.healthy, isFalse);
      expect(seen.unhealthyWhy, contains('worker scripts not read yet'));
      expect(
        shared.debugWorld().nodes.last.healthy,
        isTrue,
        reason: 'no fact of the machine',
      );

      b.ownWhy = null;
      expect(private.debugWorld().nodes.last.healthy, isTrue);
      expect(b.probes, 0);
    });

    // Review of #4869: the verdict was worked out from what the probing
    // daemon had last read, so a machine failure another daemon recorded
    // meanwhile was written back as healthy.
    test('a probe result keeps a quarantine another scheduler recorded '
        'while it ran', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)
        ..memTotalMb = 16384
        ..probeGate = Completer<void>();
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      await connect();
      await _until(() => r1.probes == 1);
      SchedRemoteNodeStore(
        Directory('${tmp.path}/remote-nodes'),
        node: 'r1',
        address: 'fake:r1',
      ).update(
        (SchedRemoteNodeState s) => s.noteInfra(
          'machine: errno = 448 untrusted mount point',
          job: 'another scheduler:s1/j1',
          nowUs: DateTime.now().microsecondsSinceEpoch,
          startedUs: DateTime.now().microsecondsSinceEpoch,
          machine: true,
        ),
      );
      r1.probeGate!.complete();
      r1.probeGate = null;
      await _until(
        () => d.debugWorld().nodes.last.unhealthyWhy != 'not probed yet',
      );
      expect(d.debugWorld().nodes.last.healthy, isFalse);
      expect(d.debugWorld().nodes.last.unhealthyWhy, contains('errno = 448'));
    });

    // Review of #4869: a probe whose result could not be recorded never
    // let the probe lock go, and no scheduler of the machine probed the
    // node again.
    test('a probe result that cannot be recorded still lets the probe lock '
        'go', () async {
      final SchedRemoteNodeStore store = SchedRemoteNodeStore(
        Directory('${tmp.path}/remote-nodes'),
        node: 'r1',
        address: 'fake:r1',
      );
      // Both copies are directories: every write of the record fails.
      final List<Directory> blocks = <Directory>[
        for (final String c in <String>['a', 'b'])
          Directory('${store.dir.path}/${store.key}.$c.json')
            ..createSync(recursive: true),
      ];
      final List<String> logs = <String>[];
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)..memTotalMb = 16384;
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[r1],
        onLog: logs.add,
      );
      await connect();
      await _until(
        () => logs.any((String l) => l.contains('recording its probe failed')),
      );
      await _until(() => store.tryProbe());
      store.probeDone();
      for (final Directory b in blocks) {
        b.deleteSync();
      }
      d.debugProbeAll();
      await _until(() => d.debugWorld().nodes.last.healthy);
    });

    // BUG-5831: a batch whose slot went to another machine between batches,
    // or whose leftovers could not be ended, never got there: no fault of
    // its units. Counted as one, a unit whose only node it is would come
    // back unplaceable.
    for (final ({String what, void Function(_FakeRemote r) arm}) c
        in <({String what, void Function(_FakeRemote r) arm})>[
          (
            what: 'its lock went to another run between batches',
            arm: (_FakeRemote r) => r.notStarted.add(
              'the lock of r1#1 went to another run between batches',
            ),
          ),
          (
            what: 'its leftovers could not be ended',
            arm: (_FakeRemote r) => r.readyScript.add(
              const SchedRemoteFailure(
                SchedRemoteFailureKind.leftovers,
                'take on r1#1: what is left there was not ended',
              ),
            ),
          ),
        ]) {
      test('a batch that never started because ${c.what} rests the slot and '
          'is no fault of its units', () async {
        final _FakeRemote r1 = _FakeRemote('r1', slots: 1)..memTotalMb = 16384;
        final SchedDaemon d = await startDaemon(
          remotes: <SchedRemote>[r1],
          busyBackoff: const Duration(milliseconds: 400),
        );
        final SchedClient c0 = await connect();
        await _until(() => d.debugWorld().nodes.last.healthy);
        // Twice on the only node: were it the units' fault, the second
        // would put them in avoid and the job would end unplaceable.
        c.arm(r1);
        c.arm(r1);
        final List<SchedJobEvent> ev = collect(
          c0.submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => d.debugWorld().nodes.last.busySlots.contains(0));
        await _until(() => r1.running.containsKey(0));
        r1.finish(0, exitCode: 0);
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        expect(ev.whereType<SchedJobEnded>(), isEmpty);
        expect(
          ev.whereType<SchedRemoteDone>().map(
            (SchedRemoteDone e) => e.exitCode,
          ),
          <int>[0],
        );
      });
    }

    // BUG-6497: the merge gate went red round after round on suites that
    // only wight-win failed: its session may not follow a junction, has no
    // DPAPI key, no python3.
    group('a red batch that says only what the node lacks (BUG-6497)', () {
      String error(String text) => jsonEncode(<String, Object?>{
        'testID': 3,
        'error': text,
        'stackTrace': '',
        'isFailure': false,
        'type': 'error',
        'time': 1,
      });
      final String refused = error(
        "Exists failed, path = 'C:\\\\t\\\\a' (OS Error: x, errno = 448)",
      );
      SchedUnit unit(int id, {Set<String> needs = const <String>{}}) =>
          SchedUnit(
            id: id,
            path: 'test/u${id}_test.dart',
            weightMs: 1000,
            capabilities: needs,
          );

      late _FakeRemote bad;
      late _FakeRemote good;
      late SchedDaemon d;
      Future<SchedClient> two() async {
        bad = _FakeRemote('bad', platform: DistPlatform.windows)
          ..memTotalMb = 65536
          // Only it has node: a unit that needs it can only go there.
          ..exes = <String>{'dir-links', 'node'};
        good = _FakeRemote('good', platform: DistPlatform.windows)
          ..memTotalMb = 65536
          ..exes = <String>{'dir-links'}
          ..probeGate = Completer<void>();
        d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[bad, good],
        );
        final SchedClient c = await connect();
        await _until(
          () => d
              .debugWorld()
              .nodes
              .singleWhere((SchedNode x) => x.name == 'bad')
              .healthy,
        );
        return c;
      }

      test('it is no verdict: run elsewhere; the node takes no suite that '
          'needs it any more, and all others', () async {
        final SchedClient c = await two();
        bad.says.add(refused);
        final List<SchedJobEvent> ev = collect(
          c.submit(
            jobReq(0, localAllowed: false, unitList: <SchedUnit>[unit(0)]),
          ),
        );
        await _until(() => bad.running.isNotEmpty);
        bad.finish(0, exitCode: 1);
        await _until(() => ev.whereType<SchedRemoteLost>().isNotEmpty);
        expect(
          ev.whereType<SchedRemoteLost>().single.why,
          allOf(contains('lacks dir-links'), contains('errno = 448')),
        );
        good.probeGate!.complete();
        await _until(() => good.running.isNotEmpty);
        good.finish(0, exitCode: 0);
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        expect(
          ev.whereType<SchedRemoteDone>().map(
            (SchedRemoteDone e) => (e.node, e.exitCode),
          ),
          <(String, int)>[('good', 0)],
        );
        final SchedNode after = d.debugWorld().nodes.singleWhere(
          (SchedNode x) => x.name == 'bad',
        );
        expect(after.healthy, isTrue);
        expect(after.capabilities, <String>{
          'node',
        }, reason: 'its probe said it had dir-links');
        expect(d.statusLines().join('\n'), contains('lacks dir-links'));

        bad.says.clear();
        final List<SchedJobEvent> next = collect(
          c.submit(
            jobReq(
              0,
              localAllowed: false,
              unitList: <SchedUnit>[
                unit(0, needs: const <String>{'dir-links'}),
                unit(1, needs: const <String>{'dir-links'}),
              ],
            ),
          ),
        );
        good.autoFinish = true;
        await _until(() => next.whereType<SchedJobDone>().isNotEmpty);
        expect(bad.runCount, 1);
        final List<SchedJobEvent> plain = collect(
          c.submit(
            jobReq(
              0,
              localAllowed: false,
              unitList: <SchedUnit>[
                unit(0, needs: const <String>{'node'}),
              ],
            ),
          ),
        );
        await _until(() => bad.runCount == 2);
        bad.finish(0, exitCode: 0);
        await _until(() => plain.whereType<SchedJobDone>().isNotEmpty);
      });

      test('red again elsewhere is red, whatever it says', () async {
        final SchedClient c = await two();
        bad.says.add(refused);
        good.says.add(refused);
        good.probeGate!.complete();
        final List<SchedJobEvent> ev = collect(
          c.submit(
            jobReq(0, localAllowed: false, unitList: <SchedUnit>[unit(0)]),
          ),
        );
        _FakeRemote at() => bad.running.isNotEmpty ? bad : good;
        await _until(() => at().running.isNotEmpty);
        final _FakeRemote first = at();
        first.finish(0, exitCode: 1);
        await _until(() => ev.whereType<SchedRemoteLost>().isNotEmpty);
        final _FakeRemote second = first == bad ? good : bad;
        await _until(() => second.running.isNotEmpty);
        second.finish(0, exitCode: 1);
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        expect(
          ev.whereType<SchedRemoteDone>().map(
            (SchedRemoteDone e) => (e.node, e.exitCode),
          ),
          <(String, int)>[(second.name, 1)],
        );
      });

      test(
        'one error of a test\'s own beside it: the verdict stands',
        () async {
          final SchedClient c = await two();
          bad.says.addAll(<String>[refused, error('Expected: true')]);
          final List<SchedJobEvent> ev = collect(
            c.submit(
              jobReq(0, localAllowed: false, unitList: <SchedUnit>[unit(0)]),
            ),
          );
          await _until(() => bad.running.isNotEmpty);
          bad.finish(0, exitCode: 1);
          await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
          expect(ev.whereType<SchedRemoteLost>(), isEmpty);
          expect(ev.whereType<SchedRemoteDone>().single.exitCode, 1);
          good.probeGate!.complete();
        },
      );
    });

    // BUG-6029: wight-win ended every batch in 40 s with no test event --
    // its sqlite3.dll held by a process outside the batch -- and each went
    // down as a verdict: 1017 suites were "new reds" that never started.
    group('a test batch that ran no test (BUG-6029)', () {
      SchedRemoteResult ranNoTest(SchedRemoteFailureKind kind, String why) =>
          SchedRemoteResult(
            exitCode: 1,
            ran: const Duration(seconds: 40),
            infra: why,
            infraKind: kind,
          );

      int quarantineLevel(String node) => SchedRemoteNodeStore(
        Directory('${tmp.path}/remote-nodes'),
        node: node,
        address: 'fake:$node',
      ).read().state.quarantineLevel;

      test('the machine refusing it (a held file): its units run elsewhere, '
          'no red, and the node is quarantined at once', () async {
        final _FakeRemote bad = _FakeRemote('bad', slots: 1)
          ..memTotalMb = 65536;
        for (int i = 0; i < 4; i++) {
          bad.scripted.add(
            ranNoTest(
              SchedRemoteFailureKind.machine,
              'ran no test (no test event, exit 1): the machine refuses it: '
              'Flutter failed to delete file at "C:/w/work/fushi/build/'
              'native_assets/windows/sqlite3.dll". The flutter tool cannot '
              'access the file or directory.',
            ),
          );
        }
        final _FakeRemote good = _FakeRemote('good', slots: 1)
          ..memTotalMb = 65536
          ..autoFinish = true
          ..probeGate = Completer<void>();
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[bad, good],
          quarantineFor: const Duration(hours: 1),
        );
        final SchedClient c = await connect();
        SchedNode node(String n) =>
            d.debugWorld().nodes.singleWhere((SchedNode x) => x.name == n);
        await _until(() => node('bad').healthy);
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(3, localAllowed: false)),
        );
        await _until(() => bad.runCount >= 1 && !node('bad').healthy);
        expect(bad.runCount, 1, reason: 'one refusal is enough');
        expect(node('bad').unhealthyWhy, contains('quarantined'));
        expect(node('bad').unhealthyWhy, contains('sqlite3.dll'));
        expect(quarantineLevel('bad'), 1, reason: 'in the shared record');
        good.probeGate!.complete();
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        expect(bad.runCount, 1, reason: 'nothing more goes to it');
        expect(ev.whereType<SchedJobEnded>(), isEmpty);
        expect(ev.whereType<SchedUnplaceable>(), isEmpty);
        final List<SchedRemoteDone> done = ev
            .whereType<SchedRemoteDone>()
            .toList();
        expect(done, isNotEmpty);
        expect(done.every((SchedRemoteDone e) => e.node == 'good'), isTrue);
        expect(done.every((SchedRemoteDone e) => e.exitCode == 0), isTrue);
        expect(
          ev.whereType<SchedRemoteLost>().single.why,
          contains('machine: ran no test'),
          reason: 'no verdict: its units were given back, not failed',
        );
      });

      test('no word of why: one is no verdict and the units go elsewhere; '
          'two in a row quarantine the node', () async {
        final _FakeRemote bad = _FakeRemote('bad', slots: 1)
          ..memTotalMb = 65536;
        for (int i = 0; i < 4; i++) {
          bad.scripted.add(
            ranNoTest(
              SchedRemoteFailureKind.noEvents,
              'ran no test (no test event, exit 1)',
            ),
          );
        }
        final _FakeRemote good = _FakeRemote('good', slots: 1)
          ..memTotalMb = 65536
          ..autoFinish = true
          ..probeGate = Completer<void>();
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[bad, good],
          quarantineFor: const Duration(hours: 1),
        );
        final SchedClient c = await connect();
        SchedNode node(String n) =>
            d.debugWorld().nodes.singleWhere((SchedNode x) => x.name == n);
        await _until(() => node('bad').healthy);
        final List<SchedJobEvent> a = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => bad.runCount == 1);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(node('bad').healthy, isTrue, reason: 'one may be the job');
        expect(quarantineLevel('bad'), 0);
        final List<SchedJobEvent> b = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => bad.runCount == 2 && !node('bad').healthy);
        expect(node('bad').unhealthyWhy, contains('quarantined'));
        expect(quarantineLevel('bad'), 1);
        good.probeGate!.complete();
        for (final List<SchedJobEvent> ev in <List<SchedJobEvent>>[a, b]) {
          await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
          expect(ev.whereType<SchedJobEnded>(), isEmpty);
          expect(ev.whereType<SchedUnplaceable>(), isEmpty);
          expect(
            ev.whereType<SchedRemoteDone>().map(
              (SchedRemoteDone e) => (e.node, e.exitCode),
            ),
            <(String, int)>[('good', 0)],
          );
        }
        expect(bad.runCount, 2);
      });
    });

    // Review of #4869: a daemon without develop's worker files probed a
    // trusted node anyway (installing none, asking its old scripts what they
    // lack) and wrote that into the machine's record.
    test('a daemon that cannot use a node itself neither probes it nor '
        'writes its record', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)
        ..memTotalMb = 16384
        ..ownWhy = 'develop\'s worker scripts not read yet (offline)';
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      await connect();
      d.debugProbeAll();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(r1.probes, 0);
      final SchedRemoteNodeStore store = SchedRemoteNodeStore(
        Directory('${tmp.path}/remote-nodes'),
        node: 'r1',
        address: 'fake:r1',
      );
      expect(store.read().seq, 0, reason: 'nothing written for the machine');
      expect(store.tryProbe(), isTrue, reason: 'the probe lock never taken');
      store.probeDone();
      expect(d.debugWorld().nodes.last.healthy, isFalse);

      r1.ownWhy = null;
      d.debugProbeAll();
      await _until(() => d.debugWorld().nodes.last.healthy);
      expect(r1.probes, 1);
    });

    // Review of #4872: generation 31 sends every shim step as `as
    // <tenure>`; a daemon of 30 or before sends them bare, which a shim
    // takes on any owner's lock. Sharing a slot record (and so a tenure)
    // with one would undo that, so 31 keeps its records in a directory of
    // its own -- this pins the pair, so the directory never goes back to
    // remote-slots by accident.
    test(
      'generation 31 on keeps the remote slot records in remote-slots-2 '
      'of the heavy directory, apart from the records of 30 and before',
      () async {
        final SchedDaemon d = await startDaemon();
        expect(kSchedGeneration, greaterThanOrEqualTo(31));
        expect(
          d.remoteClaims.dir.path.replaceAll(r'\', '/'),
          '${tmp.path.replaceAll(r'\', '/')}/remote-slots-2',
        );
      },
    );

    test('placeable names the other machines that could run each work at '
        'all, by what the machine measured: a scope ended past a node\'s '
        'budget is not placeable there, one never measured is', () async {
      const SchedAnalyzeWork lib = SchedAnalyzeWork(
        options: <String>[],
        paths: <String>['fushi/lib'],
      );
      const SchedAnalyzeWork tool = SchedAnalyzeWork(
        options: <String>[],
        paths: <String>['fushi/tool'],
      );
      // What some daemon of this machine measured before: lib ended at
      // r1's ceiling once.
      File('${tmp.path}/$kSchedPeaksFile').writeAsStringSync(
        '${jsonEncode(<String, Object?>{'node': 'r1', 'memKey': schedMemKey(SchedJobKind.analyze, lib.memScope), 'peakMb': 13000, 'overCapMb': 12288, 'endedUs': DateTime.now().microsecondsSinceEpoch})}\n',
      );
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)..memTotalMb = 16384;
      final _FakeRemote r2 = _FakeRemote('r2', slots: 1)..memTotalMb = 65536;
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1, r2]);
      final SchedClient c = await connect();
      await _until(
        () =>
            d.debugWorld().nodes.where((SchedNode n) => n.healthy).length == 3,
      );
      expect(
        await c.placeable(
          const SchedPlaceableRequest(
            kind: SchedJobKind.analyze,
            works: <SchedWork>[lib, tool],
            capMb: 16384,
            flutterVersion: '3.50.0',
          ),
        ),
        <Set<String>>[
          <String>{'r2'},
          <String>{'r1', 'r2'},
        ],
      );
      expect(
        await c.placeable(
          const SchedPlaceableRequest(
            kind: SchedJobKind.analyze,
            works: <SchedWork>[tool],
            capMb: 16384,
            flutterVersion: '3.49.0',
          ),
        ),
        <Set<String>>[<String>{}],
        reason: 'another Flutter: nowhere',
      );
      expect(
        await c.placeable(
          const SchedPlaceableRequest(
            kind: SchedJobKind.analyze,
            works: <SchedWork>[tool],
            capMb: 16384,
            flutterVersion: '3.50.0',
            nodes: <String>{'r1'},
          ),
        ),
        <Set<String>>[
          <String>{'r1'},
        ],
        reason: '--workers holds',
      );
    });

    test('placeable waits for the first probe of every remote node: a '
        'daemon just started does not answer "nowhere" for nodes it has not '
        'heard from yet', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)
        ..memTotalMb = 16384
        ..probeGate = Completer<void>();
      await startDaemon(remotes: <SchedRemote>[r1]);
      final SchedClient c = await connect();
      bool answered = false;
      final Future<List<Set<String>>> where = c
          .placeable(
            const SchedPlaceableRequest(
              kind: SchedJobKind.analyze,
              works: <SchedWork>[
                SchedAnalyzeWork(options: <String>[], paths: <String>[]),
              ],
              capMb: 16384,
              flutterVersion: '3.50.0',
            ),
          )
          .whenComplete(() => answered = true);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(answered, isFalse, reason: 'r1 not probed yet');
      r1.probeGate!.complete();
      expect(await where.timeout(const Duration(seconds: 10)), <Set<String>>[
        <String>{'r1'},
      ]);
    });

    test('a batch the machine has no memory for only because other '
        'admitted work holds it is no failure of its units: the node rests '
        'for a backoff, then takes it (2026-12-02)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 2)
        ..memTotalMb = 16384
        // 4000 - 2048 would do; 4000 - 2000 held - 2048 does not.
        ..shortOnce = (
          needMb: 1000,
          availMb: 4000,
          heldMb: 2000,
          floorMb: 2048,
        );
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[r1],
        busyBackoff: const Duration(milliseconds: 600),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => r1.runCount == 1);
      final SchedRemoteMemory asked = r1.memoryAsked.single!;
      expect(
        (asked.capMb, asked.needMb, asked.floorMb),
        (
          schedRemoteCapMb(1000, 16384),
          schedRemoteNeedMb(measuredMb: null, memMb: 1000, capMb: 1000),
          schedRemoteReserveMb(16384),
        ),
      );
      await _until(() => _memRest(d, 'r1') != null);
      expect(r1.running, isEmpty, reason: 'nothing ran');
      expect(ev.whereType<SchedJobDone>(), isEmpty);
      // The backoff over, the same node takes the unit: no avoid.
      await _until(
        () => r1.running.containsKey(0) || r1.running.containsKey(1),
      );
      expect(r1.runCount, 2);
      expect(_memRest(d, 'r1'), isNull);
      r1.finish(r1.running.keys.single, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(ev.whereType<SchedRemoteDone>(), hasLength(1));
      final List<Map<String, Object?>> journal = <Map<String, Object?>>[
        for (final String l in File(
          '${tmp.path}/sched/tasks.jsonl',
        ).readAsLinesSync())
          jsonDecode(l) as Map<String, Object?>,
      ];
      expect(journal.first['outcome'], 'busy', reason: 'not an infra failure');
    });

    test('a node whose batches keep failing -- 3 in a row from 2 jobs, '
        'whatever the kind -- is quarantined for every job; after its rest '
        'one single-unit trial batch goes, and its verdict lifts the '
        'quarantine (BUG-5975: wight-win failed 205 of 207 batches, up to '
        '120 suites each)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 2)..memTotalMb = 65536;
      bool broken = true;
      r1.readyFault = () => broken
          ? const SchedRemoteFailure(
              SchedRemoteFailureKind.other,
              'prepare on r1#1 failed (exit 1): error: no Python 3',
            )
          : null;
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        quarantineFor: const Duration(hours: 1),
      );
      final SchedClient c = await connect();
      SchedNode r1Node() =>
          d.debugWorld().nodes.singleWhere((SchedNode n) => n.name == 'r1');
      await _until(() => r1Node().healthy);
      // Three jobs, one unit each, may run nowhere else: each fails there
      // once (an `other` failure, which no prepare-key rest covers).
      for (int i = 0; i < 3; i++) {
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      }
      expect(r1.runCount, 0, reason: 'every batch failed in ready()');
      expect(r1Node().healthy, isFalse);
      expect(r1Node().unhealthyWhy, contains('quarantined after 3 infra'));
      expect(r1Node().unhealthyWhy, contains('no Python 3'));
      final SchedRemoteNodeState record = SchedRemoteNodeStore(
        Directory('${tmp.path}/remote-nodes'),
        node: 'r1',
        address: 'fake:r1',
      ).read().state;
      expect(record.quarantineLevel, 1, reason: 'in the shared record');
      expect(record.node, 'r1');

      // A fat job now takes no batch there, however long its suites wait.
      final List<SchedJobEvent> big = collect(
        c.submit(jobReq(6, localAllowed: false)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(r1.running, isEmpty);
      expect(
        d.statusLines().join('\n'),
        contains('quarantined after 3 infra failure(s)'),
      );

      // Rest over, but another scheduler's trial is out: it stands while that
      // one runs and is let go once it does not, its file left behind or not
      // (BUG-6929). Two hours off otherwise.
      final SchedRemoteNodeStore shared = SchedRemoteNodeStore(
        Directory('${tmp.path}/remote-nodes'),
        node: 'r1',
        address: 'fake:r1',
      );
      const String issuer = 'grant-1xother.alive';
      final String theirs = schedTrialClaim('s1/j1 on r1#1', issuer: issuer);
      final File alive = File('${tmp.path}/$issuer');
      final RandomAccessFile running = schedTryLock(alive)!;
      // Locks do not conflict within one process: this names another owner.
      schedProcessLocks[schedLockKey(alive)] = running;
      addTearDown(() => schedProcessLocks.remove(schedLockKey(alive)));
      shared.update((SchedRemoteNodeState s) {
        s.quarantineUntilUs = 0;
        expect(
          s.claimTrial(theirs, nowUs: DateTime.now().microsecondsSinceEpoch),
          isTrue,
        );
      });
      broken = false;
      await _until(
        () => (r1Node().unhealthyWhy ?? '').contains('trial batch is out'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(shared.read().state.trialBy, theirs, reason: 'its owner runs');
      expect(r1.running, isEmpty);
      schedProcessLocks.remove(schedLockKey(alive));
      running.closeSync();

      // And the node works again: one trial batch of one unit.
      await _until(() => r1.running.isNotEmpty);
      expect(shared.read().state.trialBy, isNot(theirs));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(r1.batchSizes, <int>[1], reason: 'the trial is one unit');
      expect(r1.running, hasLength(1), reason: 'and the only batch out');
      expect(r1Node().healthy, isFalse, reason: 'its trial is out');
      r1.finish(r1.running.keys.single, exitCode: 0);
      await _until(() => r1Node().healthy && !r1Node().trialOnly);
      await _until(() => r1.running.isNotEmpty);
      expect(r1.batchSizes.skip(1).every((int n) => n >= 1), isTrue);
      while (big.whereType<SchedJobDone>().isEmpty) {
        await _until(
          () =>
              r1.running.isNotEmpty || big.whereType<SchedJobDone>().isNotEmpty,
        );
        for (final int slot in r1.running.keys.toList()) {
          r1.finish(slot, exitCode: 0);
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(r1.batchSizes.skip(1).fold<int>(0, (int a, int b) => a + b), 5);
      expect(
        SchedRemoteNodeStore(
          Directory('${tmp.path}/remote-nodes'),
          node: 'r1',
          address: 'fake:r1',
        ).read().state.quarantineLevel,
        0,
      );
    });

    test('a failed trial batch puts the node back for twice the rest; a '
        'trial that ends with no word on the node (cancelled) lets the '
        'next trial go (BUG-5975)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)..memTotalMb = 65536;
      // Not a prepare failure: that is the snapshot's unless its key
      // prepares elsewhere (the next test).
      r1.readyFault = () => const SchedRemoteFailure(
        SchedRemoteFailureKind.other,
        'no Python 3 on this machine',
      );
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        quarantineFor: const Duration(hours: 1),
        stalledFor: const Duration(milliseconds: 300),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      for (int i = 0; i < 3; i++) {
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false, prepareKey: 'pk$i')),
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      }
      final SchedRemoteNodeStore store = SchedRemoteNodeStore(
        Directory('${tmp.path}/remote-nodes'),
        node: 'r1',
        address: 'fake:r1',
      );
      expect(store.read().state.quarantineLevel, 1);
      final int firstUntil = store.read().state.quarantineUntilUs;
      d.debugEndQuarantineRest('r1');
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false, prepareKey: 'pk9')),
      );
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      final SchedRemoteNodeState after = store.read().state;
      expect(after.quarantineLevel, 2, reason: 'the trial failed');
      expect(
        after.quarantineUntilUs - DateTime.now().microsecondsSinceEpoch,
        greaterThan(const Duration(hours: 1, minutes: 50).inMicroseconds),
        reason: 'twice the first rest',
      );
      expect(after.quarantineUntilUs, greaterThan(firstUntil));

      // A trial that is cancelled says nothing of the node: released.
      r1.readyFault = null;
      d.debugEndQuarantineRest('r1');
      final SchedJobHandle h = c.submit(jobReq(1, localAllowed: false));
      await _until(() => r1.running.isNotEmpty);
      expect(store.read().state.trialBy, isNotNull);
      h.cancel();
      await _until(() => store.read().state.trialBy == null);
      expect(store.read().state.quarantineLevel, 2);
      expect(d.debugWorld().nodes.last.trialOnly, isTrue);
    });

    test('a failed prepare is the snapshot\'s: its key rests on the node, '
        'the node is not quarantined -- unless that key prepares elsewhere '
        '(review of #5028)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)..memTotalMb = 65536;
      r1.readyFault = () => const SchedRemoteFailure(
        SchedRemoteFailureKind.prepare,
        'fushidicts cmake configure failed (exit 1)',
      );
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        quarantineFor: const Duration(hours: 1),
        stalledFor: const Duration(milliseconds: 300),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final SchedRemoteNodeStore store = SchedRemoteNodeStore(
        Directory('${tmp.path}/remote-nodes'),
        node: 'r1',
        address: 'fake:r1',
      );
      // A broken branch: every job of its key fails to prepare, here and
      // (as far as anyone knows) anywhere.
      for (int i = 0; i < 3; i++) {
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false, prepareKey: 'broken')),
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      }
      expect(d.debugWorld().nodes.last.cannotPrepare, contains('broken'));
      expect(store.read().state.infraStreak, 0);
      expect(store.read().state.quarantineLevel, 0);
      expect(d.debugWorld().nodes.last.healthy, isTrue);

      // A key that prepares on another node and fails here: the node's.
      d.debugPrepared('fine', 'r2');
      for (int i = 0; i < 3; i++) {
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false, prepareKey: 'fine')),
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        if (i == 0) {
          // The key rests on the node after its first failure: the next
          // jobs of it would never reach it, so the rest goes.
          expect(store.read().state.infraStreak, 1);
        }
        store.update(
          (SchedRemoteNodeState s) => s.cannotPrepareUntilUs.clear(),
        );
      }
      expect(store.read().state.quarantineLevel, 1);
    });

    test('this machine books a dist_test batch by what batches of its memory '
        'key measured here, not the client\'s ceiling (BUG-5976: 1154 local '
        'batches booked 12288 MB at a median peak of 1-5 GB)', () async {
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        slots: 3,
        budgetMb: 48640,
      );
      final SchedClient c = await connect();
      const SchedTestWork work = SchedTestWork(
        package: 'fushi',
        memScope: 'dir',
      );
      final SchedJobRequest req = SchedJobRequest(
        kind: SchedJobKind.test,
        label: 'dist_test fushi',
        cwd: tmp.path,
        worktreeRoot: null,
        units: const <SchedUnit>[
          SchedUnit(id: 0, path: 'test/u0_test.dart', weightMs: 1000),
        ],
        work: work,
        localBookMb: 12288,
        localCapMb: 12288,
        localAllowed: true,
        worktreeExclusive: false,
        flutterVersion: '3.50.0',
      );
      final String key = schedMemKey(SchedJobKind.test, work.memScope);
      SchedNode local() => d.debugWorld().nodes.first;
      Future<int> runOnce(int peakMb) async {
        final SchedJobHandle h = c.submit(req);
        final List<SchedJobEvent> ev = collect(h);
        await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
        final int booked = d.debugWorld().running.single.memMb;
        h.localDone(
          ev.whereType<SchedRunLocal>().single.task,
          exitCode: 0,
          peakMb: peakMb,
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        h.cancel();
        await _until(() => d.debugWorld().running.isEmpty);
        return booked;
      }

      // Unmeasured: the client's number.
      expect(await runOnce(3000), 12288);
      for (int i = 1; i < 5; i++) {
        await runOnce(3000 + 100 * i);
      }
      // Five measured batches of the key here book it from now on.
      expect(local().measuredMb[key], heavyPadMb(3400));
      expect(await runOnce(3000), heavyPadMb(3400));
      expect(
        File(
          '${tmp.path}/$kSchedPeaksFile',
        ).readAsLinesSync().where((String l) => l.contains('"node":"local"')),
        hasLength(6),
      );
    });
    test(
      'the most units that fit after a memory refusal outlive the fitted '
      'batch that ran; they go once the work that held the memory then '
      'ends (BUG-5978: the next batch went out whole to be refused again)',
      () async {
        final _FakeRemote r1 = _FakeRemote('r1', slots: 2)..memTotalMb = 65536;
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[r1],
        );
        final SchedClient c = await connect();
        await _until(() => d.debugWorld().nodes.last.healthy);
        // Other work holds the machine's memory: a batch running on slot 0.
        final List<SchedJobEvent> holder = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => r1.running.containsKey(0));
        // The worker refuses the next batch: room for 1000 MB only, and the
        // job's need is 1000 MB whatever its size (no measurements), so the
        // most that fit is one unit less than the refused batch.
        r1.shortOnce = (
          needMb: 4000,
          availMb: 5000,
          heldMb: 1000,
          floorMb: 2048,
        );
        final List<SchedJobEvent> ev = collect(
          c.submit(
            jobReq(
              4,
              localAllowed: false,
              unitList: <SchedUnit>[
                for (int i = 0; i < 4; i++)
                  SchedUnit(
                    id: i,
                    path: 'test/w${i}_test.dart',
                    weightMs: 1000,
                  ),
              ],
            ),
          ),
        );
        int? cap() => d
            .debugWorld()
            .jobs
            .where((SchedJob j) => j.pending.isNotEmpty || j.running > 0)
            .map((SchedJob j) => j.memShortUnits['r1'])
            .whereType<int>()
            .firstOrNull;
        await _until(() => cap() != null);
        final int refused = r1.batchSizes[1];
        expect(refused, greaterThanOrEqualTo(2), reason: 'the setup: a batch');
        expect(cap(), lessThan(refused));
        await _until(() => r1.running.containsKey(1));
        final int fitted = r1.batchSizes.last;
        expect(fitted, lessThanOrEqualTo(cap()!));
        r1.finish(1, exitCode: 0);
        await _until(() => r1.running.containsKey(1));
        expect(
          r1.batchSizes.last,
          lessThanOrEqualTo(fitted),
          reason: 'the fitted batch ran: what fit still holds',
        );
        expect(cap(), isNotNull);
        // The batch that held the memory at the refusal ends: whole again.
        r1.finish(0, exitCode: 0);
        await _until(() => holder.whereType<SchedJobDone>().isNotEmpty);
        await _until(() => cap() == null);
        while (ev.whereType<SchedJobDone>().isEmpty) {
          for (final int slot in r1.running.keys.toList()) {
            r1.finish(slot, exitCode: 0);
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      },
    );

    test('a job turned down for memory that a batch here held asks again as '
        'soon as that ends, and not when its rest would be over: the next '
        'batch of the same work had the room again', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 2)..memTotalMb = 65536;
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        busyBackoff: const Duration(minutes: 5),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final List<SchedJobEvent> holder = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => r1.running.containsKey(0));
      // Room for 452 MB, and one unit needs 1000.
      r1.shortOnce = (needMb: 1000, availMb: 3500, heldMb: 1000, floorMb: 2048);
      final List<SchedJobEvent> refused = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => _memRest(d, 'r1') != null);
      expect(r1.runCount, 2);
      expect(r1.running.keys, <int>[0]);
      r1.finish(0, exitCode: 0);
      await _until(() => holder.whereType<SchedJobDone>().isNotEmpty);
      await _until(() => r1.runCount == 3);
      await _until(() => r1.running.isNotEmpty);
      r1.finish(r1.running.keys.single, exitCode: 0);
      await _until(() => refused.whereType<SchedJobDone>().isNotEmpty);
    });

    test('one that lacked more than the batch that ended here had waits for '
        'the rest of its rest: somebody else has that memory', () async {
      Duration gone = Duration.zero;
      final _FakeRemote r1 = _FakeRemote('r1', slots: 2)..memTotalMb = 65536;
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        busyBackoff: const Duration(minutes: 5),
        clock: () => DateTime.now().add(gone),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final List<SchedJobEvent> holder = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => r1.running.containsKey(0));
      final int hadMb = d.debugWorld().running.single.memMb;
      r1.shortOnce = (
        needMb: hadMb + 3000,
        availMb: 5000,
        heldMb: 1000,
        floorMb: 2048,
      );
      final List<SchedJobEvent> refused = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => _memRest(d, 'r1') != null);
      r1.finish(0, exitCode: 0);
      await _until(() => holder.whereType<SchedJobDone>().isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(_memRest(d, 'r1'), isNotNull);
      expect(r1.runCount, 2);
      gone = const Duration(minutes: 5, seconds: 1);
      await _until(() => r1.runCount == 3);
      await _until(() => r1.running.isNotEmpty);
      r1.finish(r1.running.keys.single, exitCode: 0);
      await _until(() => refused.whereType<SchedJobDone>().isNotEmpty);
    });

    test('asking again at once does not start its rests anew: turned down '
        'again, it rests twice as long', () async {
      Duration gone = Duration.zero;
      final _FakeRemote r1 = _FakeRemote('r1', slots: 2)..memTotalMb = 65536;
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        busyBackoff: const Duration(minutes: 5),
        clock: () => DateTime.now().add(gone),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      const DistMemShort short = (
        needMb: 1000,
        availMb: 3500,
        heldMb: 1000,
        floorMb: 2048,
      );
      final List<SchedJobEvent> holder = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => r1.running.containsKey(0));
      r1.shortOnce = short;
      final List<SchedJobEvent> refused = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => _memRest(d, 'r1') != null);
      r1.shortOnce = short;
      r1.finish(0, exitCode: 0);
      await _until(() => holder.whereType<SchedJobDone>().isNotEmpty);
      await _until(() => r1.runCount == 3);
      await _until(() => _memRest(d, 'r1') != null);
      gone = const Duration(minutes: 7);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(r1.runCount, 3);
      gone = const Duration(minutes: 10, seconds: 1);
      await _until(() => r1.runCount == 4);
      await _until(() => r1.running.isNotEmpty);
      r1.finish(r1.running.keys.single, exitCode: 0);
      await _until(() => refused.whereType<SchedJobDone>().isNotEmpty);
    });

    test('the most units that fit after a memory refusal follow the room the '
        'worker measures at later admissions, when what held the memory is no '
        'work of this scheduler (BUG-6441: its end was never seen, and the job '
        'went out one or two suites at a time to its end)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)..memTotalMb = 65536;
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      r1.shortOnce = (needMb: 4000, availMb: 5000, heldMb: 2000, floorMb: 2000);
      final List<SchedJobEvent> ev = collect(
        c.submit(
          jobReq(
            120,
            localAllowed: false,
            unitList: <SchedUnit>[
              for (int i = 0; i < 120; i++)
                SchedUnit(id: i, path: 'test/w${i}_test.dart', weightMs: 8000),
            ],
          ),
        ),
      );
      int? cap() => d.debugWorld().jobs.single.memShortUnits['r1'];
      await _until(() => r1.running.containsKey(0));
      final int refused = r1.batchSizes.first;
      expect(refused, greaterThanOrEqualTo(3), reason: 'the setup: a batch');
      expect(cap(), refused - 1);

      // A worker that says nothing of its room (an older one): the limit
      // stays (BUG-5978).
      r1.finish(0, exitCode: 0);
      await _until(() => r1.running.containsKey(0));
      expect(cap(), refused - 1);

      // Room, but less than the refused batch asked for: still fewer
      // units than were refused.
      r1.finish(0, exitCode: 0, memRoomMb: 3999);
      await _until(() => r1.running.containsKey(0));
      expect(cap(), refused - 1);

      // The memory is back, whoever held it: no limit any more.
      r1.finish(0, exitCode: 0, memRoomMb: 4000);
      await _until(() => r1.running.containsKey(0));
      expect(cap(), isNull);
      expect(
        r1.batchSizes.last,
        greaterThan(refused),
        reason: 'the next batch goes out whole again',
      );
      while (ev.whereType<SchedJobDone>().isEmpty) {
        if (r1.running.isNotEmpty) r1.finish(0, exitCode: 0);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });

    for (final heavyIndex in [0, 9]) {
      test(
        'mixed refusal isolates heavy suite at $heavyIndex without splitting ordinary work',
        () async {
          // #5450: the same AST guard was retried at 13, 12, ... 1 even
          // though its 9216 MB floor alone exceeded the worker's room.
          final r = _FakeRemote('r1', slots: 1)
            ..memTotalMb = 16384
            ..shortOnce = (
              needMb: 9216,
              availMb: 10778,
              heldMb: 0,
              floorMb: 2048,
            );
          final d = await startDaemon(
            place: schedPlace,
            remotes: [r],
            busyBackoff: const Duration(milliseconds: 100),
          );
          final c = await connect();
          await _until(() => d.debugWorld().nodes.last.healthy);
          final events = collect(
            c.submit(
              jobReq(
                13,
                localAllowed: false,
                bookMb: 4096,
                capMb: 12288,
                unitList: [
                  for (int i = 0; i < 13; i++)
                    SchedUnit(
                      id: i,
                      path: 'test/w${i}_test.dart',
                      weightMs: 1200 - i,
                      memHeavy: i == heavyIndex,
                    ),
                ],
              ),
            ),
          );
          // #5454: nine ordinary suites were also limited to one per
          // batch just because a heavy suite was somewhere in the queue.
          while (events.whereType<SchedJobDone>().isEmpty) {
            await _until(
              () =>
                  r.running.isNotEmpty ||
                  events.whereType<SchedJobDone>().isNotEmpty,
            );
            if (r.running.isNotEmpty) r.finish(0, exitCode: 0);
            await Future<void>.delayed(Duration.zero);
          }
          final expected = heavyIndex == 0 ? [13, 1, 12] : [13, 9, 1, 3];
          expect(r.batchSizes, expected);
          for (int i = 0; i < expected.length; i++) {
            if (i == 0 || expected[i] == 1) {
              expect(r.memoryAsked[i]!.needMb, 9216);
            } else {
              expect(r.memoryAsked[i]!.needMb, lessThanOrEqualTo(10778 - 2048));
            }
          }
        },
      );
    }

    // Replay the observed 16 GB worker, then one with too little
    // headroom even for an ordinary batch. Only the former may regroup.
    for (final int available in <int>[10756, 5000]) {
      test(
        'a heavy singleton refusal limits ordinary suites by room ($available MB)',
        () async {
          final _FakeRemote r = _FakeRemote('r1', slots: 1)
            ..memTotalMb = 16384
            ..shortOnce = (
              needMb: 9216,
              availMb: available,
              heldMb: 0,
              floorMb: 2048,
            );
          final _GreedyPolicy single = _GreedyPolicy();
          final SchedDaemon d = await startDaemon(
            place: (w, {extras = const SchedWorldExtras()}) => r.runCount < 2
                ? single.call(w, extras: extras)
                : schedPlace(w, extras: extras),
            remotes: <SchedRemote>[r],
            busyBackoff: const Duration(milliseconds: 100),
          );
          final SchedClient c = await connect();
          await _until(() => d.debugWorld().nodes.last.healthy);
          final List<SchedJobEvent> events = collect(
            c.submit(
              jobReq(
                9,
                localAllowed: false,
                bookMb: 4096,
                capMb: 12288,
                unitList: [
                  for (int i = 0; i < 9; i++)
                    SchedUnit(
                      id: i,
                      path: 'test/w${i}_test.dart',
                      weightMs: i == 0 ? 100000 : 1000,
                      memHeavy: i == 0,
                    ),
                ],
              ),
            ),
          );
          await _until(() => r.running.isNotEmpty);
          expect(r.batchSizes, [1, 1]);
          expect(r.memoryAsked.first!.needMb, 9216);
          expect(r.memoryAsked.last!.needMb, 9216);
          r.finish(0, exitCode: 0);
          await _until(() => r.running.isNotEmpty);
          if (available == 10756) {
            expect(r.batchSizes.last, greaterThan(1));
            expect(
              r.memoryAsked.last!.needMb,
              lessThanOrEqualTo(available - 2048),
            );
          } else {
            expect(r.batchSizes.last, 1);
          }
          while (events.whereType<SchedJobDone>().isEmpty) {
            if (r.running.isNotEmpty) r.finish(0, exitCode: 0);
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          expect(r.batchSizes.skip(1).fold<int>(0, (a, b) => a + b), 9);
          if (available == 5000) expect(r.batchSizes, everyElement(1));
        },
      );
    }

    test('a memory refusal rests the node for the job refused, not for '
        'another job: its batch goes there at once (BUG-5969)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 2)
        ..memTotalMb = 16384
        ..shortOnce = (needMb: 1000, availMb: 2500, heldMb: 0, floorMb: 2048);
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[r1],
        busyBackoff: const Duration(minutes: 5),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final List<SchedJobEvent> first = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => _memRest(d, 'r1') != null);
      expect(r1.runCount, 1);
      expect(r1.running, isEmpty, reason: 'the refused batch did not run');
      final List<SchedJobEvent> second = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => r1.running.isNotEmpty);
      expect(r1.runCount, 2);
      final List<SchedJob> jobs = d.debugWorld().jobs;
      expect(
        jobs.where((SchedJob j) => j.memShortWhy.containsKey('r1')),
        hasLength(1),
        reason: 'only the refused job rests there',
      );
      r1.finish(r1.running.keys.single, exitCode: 0);
      await _until(() => second.whereType<SchedJobDone>().isNotEmpty);
      expect(first.whereType<SchedJobDone>(), isEmpty);
    });

    test('a re-run that only confirms a red is handed back at once where the '
        'one machine for it is off, and queues where that is merely busy; '
        'what has to run waits for it either way (BUG-7094)', () async {
      final _FakeRemote off = _FakeRemote('off')..ownWhy = 'paused';
      final _FakeRemote busy = _FakeRemote('busy', slots: 1)
        ..memTotalMb = 16384
        ..shortOnce = (needMb: 1000, availMb: 2500, heldMb: 900, floorMb: 2048);
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[off, busy],
        busyBackoff: const Duration(minutes: 5),
        stalledFor: const Duration(hours: 9),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      List<SchedJobEvent> ask({required bool confirms, required String node}) =>
          collect(
            c.submit(
              jobReq(
                1,
                localAllowed: false,
                nodes: <String>{node},
                unitList: <SchedUnit>[
                  SchedUnit(
                    id: 0,
                    path: 'test/a_test.dart',
                    weightMs: 1000,
                    confirms: confirms,
                  ),
                ],
              ),
            ),
          );
      final List<SchedJobEvent> needed = ask(confirms: false, node: 'off');
      final List<SchedJobEvent> rerun = ask(confirms: true, node: 'off');
      await _until(() => rerun.whereType<SchedJobDone>().isNotEmpty);
      expect(
        rerun.whereType<SchedUnplaceable>().single.why,
        allOf(contains('off: '), contains('does not wait')),
      );
      expect(needed.whereType<SchedUnplaceable>(), isEmpty);
      // Turned down while another run held the memory there.
      final List<SchedJobEvent> queued = ask(confirms: true, node: 'busy');
      await _until(() => _memRest(d, 'busy') != null);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(queued.whereType<SchedUnplaceable>(), isEmpty);
    });

    test('a batch turned down for memory the machine did not have available '
        'even with nothing else admitted (its owner\'s programs held it) is '
        'still only a rest of the node, never a "cannot": after the backoff '
        'the same node runs it, nothing comes back unplaceable (review of '
        '#4821: a passing shortage ended suites NOT RUN, exit 72)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)
        ..memTotalMb = 16384
        // 2500 - 2048 < 1000 with nothing held: short for now, not for good.
        ..shortOnce = (needMb: 1000, availMb: 2500, heldMb: 0, floorMb: 2048);
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        busyBackoff: const Duration(milliseconds: 300),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => _memRest(d, 'r1') != null);
      expect(r1.runCount, 1);
      final SchedNodeWait w = schedWaits(
        d.debugWorld(),
        d.debugWorld().jobs.single.id,
      ).singleWhere((SchedNodeWait w) => w.node == 'r1');
      expect(w.kind, SchedWaitKind.unavailable, reason: 'a rest, not "cannot"');
      await _until(() => r1.running.isNotEmpty);
      expect(r1.runCount, 2, reason: 'the same node, after the backoff');
      r1.finish(r1.running.keys.single, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(ev.whereType<SchedUnplaceable>(), isEmpty);
      expect(ev.whereType<SchedRemoteDone>().single.exitCode, 0);
    });

    test('a share of the whole RAM is held to what the worker could ever '
        'admit: the node\'s limit, the ceiling and the need asked of it are '
        'never past its RAM less what it keeps free', () async {
      final _FakeRemote r1 = _FakeRemote('r1')
        ..memTotalMb = 16384
        ..memBudgetShare = (num: 1, den: 1);
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final int admissible = 16384 - schedRemoteReserveMb(16384);
      expect(d.debugWorld().nodes.last.memBudgetMb, admissible);
      final List<SchedJobEvent> ev = collect(
        c.submit(
          SchedJobRequest(
            kind: SchedJobKind.test,
            label: 'job',
            cwd: tmp.path,
            worktreeRoot: null,
            units: const <SchedUnit>[
              SchedUnit(id: 0, path: 'test/u0_test.dart', weightMs: 1000),
            ],
            work: const SchedTestWork(package: 'fushi'),
            localBookMb: 16000,
            localCapMb: 16384,
            localAllowed: false,
            worktreeExclusive: false,
            snapshot: SchedSnapshot(
              repoRoot: tmp.path,
              commit: 'c',
              base: 'b',
              tree: 't',
            ),
            flutterVersion: '3.50.0',
          ),
        ),
      );
      await _until(() => r1.running.isNotEmpty);
      final SchedRemoteMemory asked = r1.memoryAsked.single!;
      expect((asked.capMb, asked.needMb), (admissible, admissible));
      r1.finish(r1.running.keys.single, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(schedRemoteLimitMb(16384, share: (num: 1, den: 1)), admissible);
      expect(schedRemoteLimitMb(16384), defaultHeavyBudgetMb(16384));
    });

    test('a node that keeps refusing for what other admitted work holds '
        'is congestion: the unit is not handed back after stalledFor, it '
        'queues on, bounded by congestedFor; a refused batch never ran, so '
        'that clock goes on across the backoffs (BUG-5969)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)
        ..memTotalMb = 16384
        ..shortAlways = (
          needMb: 1000,
          availMb: 4000,
          heldMb: 2000,
          floorMb: 2048,
        );
      // Every backoff (50 ms, doubling to at most 400 ms) is shorter than
      // either bound: only time summed over the backoffs reaches it.
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        busyBackoff: const Duration(milliseconds: 50),
        stalledFor: const Duration(milliseconds: 600),
        congestedFor: const Duration(milliseconds: 3000),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final Stopwatch sw = Stopwatch()..start();
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(
        sw.elapsed,
        greaterThanOrEqualTo(const Duration(milliseconds: 3000)),
        reason: 'not handed back after stalledFor: it was only congested',
      );
      expect(r1.runCount, greaterThan(1), reason: 'a transient refusal');
      final SchedUnplaceable u = ev.whereType<SchedUnplaceable>().single;
      expect(u.why, contains('short of memory'));
      expect(u.why, contains('congested for 3 s'));
      expect(u.stalled, isTrue, reason: 'a wait that ran out, not "cannot"');
    });

    test('a node that refuses with nothing else admitted or running there has '
        'no room for the batch even idle: not congestion, the unit comes '
        'back after stalledFor (BUG-5969)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)
        ..memTotalMb = 16384
        ..shortAlways = (
          needMb: 13056,
          availMb: 11786,
          heldMb: 0,
          floorMb: 2048,
        );
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        busyBackoff: const Duration(milliseconds: 50),
        stalledFor: const Duration(milliseconds: 600),
        congestedFor: const Duration(minutes: 5),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      final SchedUnplaceable u = ev.whereType<SchedUnplaceable>().single;
      expect(u.why, contains('short of memory'));
      expect(u.why, contains('stalled for 0 s'));
      expect(u.stalled, isTrue);
    });

    test('a batch the machine\'s memory ended twice on the same node (OOM '
        'killer, jetsam) stops going there like any other end without a '
        'verdict: with no other node it is handed back', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)..memTotalMb = 16384;
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        busyBackoff: const Duration(milliseconds: 50),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      for (int i = 0; i < 2; i++) {
        await _until(() => r1.running.isNotEmpty);
        r1.finish(r1.running.keys.single, exitCode: 137, killedExit: 137);
        await _until(() => r1.running.isEmpty);
      }
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(r1.runCount, 2);
      expect(ev.whereType<SchedRemoteDone>(), isEmpty);
      expect(
        ev.whereType<SchedUnplaceable>().single.why,
        contains('r1: avoided'),
      );
    });

    test('a batch whose temp directory was removed from outside says so to '
        'the job next to its verdict, which stands (BUG-5973)', () async {
      final _FakeRemote r1 = _FakeRemote('r1');
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => r1.running.isNotEmpty);
      r1.finish(
        r1.running.keys.single,
        exitCode: 1,
        tmpGone: '/tmp/fushi-dist-501-1/tmp-77 (the batch TMPDIR)',
        transcript: 'C:/heavy/dist-batch-logs/x',
      );
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      final String note = ev
          .whereType<SchedNote>()
          .map((SchedNote n) => n.text)
          .singleWhere((String t) => t.contains('temp directory was gone'));
      expect(note, contains('/tmp/fushi-dist-501-1/tmp-77'));
      expect(note, contains('C:/heavy/dist-batch-logs/x'));
      expect(ev.whereType<SchedRemoteDone>().single.exitCode, 1);
    });

    test('maxRun ends the job: remote killed, local told to stop', () async {
      final _FakeRemote r1 = _FakeRemote('r1');
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final SchedJobHandle h = c.submit(
        jobReq(2, maxRun: const Duration(milliseconds: 500)),
      );
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedJobEnded>().isNotEmpty);
      final SchedJobEnded end = ev.whereType<SchedJobEnded>().single;
      expect(end.reason, isA<SchedJobTimedOut>());
      expect(r1.kills, contains(0));
      final SchedRunLocal local = ev.whereType<SchedRunLocal>().single;
      expect(
        ev.whereType<SchedCancelLocal>().map((SchedCancelLocal e) => e.task),
        <String>[local.task],
      );
      h.localDone(local.task);
      await _until(() => d.debugWorld().running.isEmpty);
    });

    test('a red batch during which the kernel\'s OOM killer struck is no '
        'verdict: a memory failure of the node, its peak noted (2026-12-02: '
        'self-linux journaled 14 full analyzes as red, exit 247)', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 2)..memTotalMb = 16384;
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[r1],
        busyBackoff: const Duration(milliseconds: 300),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => r1.running.isNotEmpty);
      r1.finish(
        r1.running.keys.single,
        exitCode: 247,
        peakMb: 11900,
        oomKills: 1,
      );
      await _until(() => _memRest(d, 'r1') != null);
      expect(ev.whereType<SchedRemoteDone>(), isEmpty, reason: 'no verdict');
      expect(_memRest(d, 'r1'), contains('OOM killer'));
      final Map<String, Object?> first =
          jsonDecode(
                File('${tmp.path}/sched/tasks.jsonl').readAsLinesSync().first,
              )
              as Map<String, Object?>;
      expect(first['outcome'], 'busy');
      expect(first['peakMb'], 11900);
      // The rest over, the unit runs again; a green one during which the
      // killer struck elsewhere on the machine stands.
      await _until(() => r1.running.isNotEmpty);
      r1.finish(r1.running.keys.single, exitCode: 0, oomKills: 2);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(ev.whereType<SchedRemoteDone>(), hasLength(1));
    });

    test('a batch a SIGKILL from outside its worker ended is no verdict on '
        'any platform (macOS jetsam leaves no OOM counter); a 1 beside '
        'another slot\'s OOM kill is the command\'s verdict', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 2)..memTotalMb = 16384;
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[r1],
        busyBackoff: const Duration(milliseconds: 300),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => r1.running.isNotEmpty);
      r1.finish(r1.running.keys.single, exitCode: 137, killedExit: 137);
      await _until(() => _memRest(d, 'r1') != null);
      expect(ev.whereType<SchedRemoteDone>(), isEmpty, reason: 'no verdict');
      expect(_memRest(d, 'r1'), contains('SIGKILL'));
      await _until(() => r1.running.isNotEmpty);
      r1.finish(r1.running.keys.single, exitCode: 1, oomKills: 1);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(
        ev.whereType<SchedRemoteDone>().single.exitCode,
        1,
        reason: 'the machine\'s counter is not this batch\'s',
      );
    });

    test(
      'standby workers follow primary workers even when listed first',
      () async {
        final _FakeRemote spare = _FakeRemote('a')..standby = true;
        final _FakeRemote primary = _FakeRemote('z');
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[spare, primary],
        );
        final SchedClient c = await connect();
        await _until(
          () => d.debugWorld().nodes.every((SchedNode n) => n.healthy),
        );
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        await _until(
          () => primary.running.isNotEmpty || spare.running.isNotEmpty,
        );
        expect(spare.running, isEmpty);
        primary.finish(primary.running.keys.single, exitCode: 0);
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      },
    );

    test(
      'dedicated reserve agrees across budget, placement and live heavy admission',
      () async {
        final r = _FakeRemote('dedicated')
          ..memTotalMb = 16384
          ..memIdleMb = 10778
          ..memBudgetShare = (num: 15, den: 16)
          ..dedicatedMemory = true;
        final d = await startDaemon(place: schedPlace, remotes: [r]);
        final c = await connect();
        await _until(() => d.debugWorld().nodes.last.healthy);
        final node = d.debugWorld().nodes.last;
        expect(node.memBudgetMb, 15360);
        expect(node.memRoomMb, 9754);
        expect(
          schedRemoteRoomMb(10778, memTotalMb: 16384, limitMb: 15360),
          8730,
        );
        expect(schedRemoteReserveMb(null, dedicatedMemory: true), 1024);
        expect(schedRemoteReserveMb(8192, dedicatedMemory: true), 1024);
        expect(schedRemoteReserveMb(32768, dedicatedMemory: true), 2048);
        expect(
          schedRemoteRoomMb(
            900,
            memTotalMb: 16384,
            limitMb: 15360,
            dedicatedMemory: true,
          ),
          0,
        );
        final events = collect(
          c.submit(
            jobReq(
              1,
              localAllowed: false,
              bookMb: 4096,
              capMb: 16384,
              unitList: [
                SchedUnit(
                  id: 0,
                  path: 'test/guard_test.dart',
                  weightMs: 1000,
                  memHeavy: true,
                ),
              ],
            ),
          ),
        );
        await _until(() => r.running.isNotEmpty);
        final asked = r.memoryAsked.single!;
        expect(asked.capMb, 15360);
        expect(asked.floorMb, 1024);
        expect(asked.needMb, 9216);
        expect(
          d.statusLines().join(' '),
          contains('dedicated memory, reserve 1024 MB'),
        );
        r.finish(0, exitCode: 0);
        await _until(() => events.whereType<SchedJobDone>().isNotEmpty);
      },
    );

    test('a worker config\'s memBudgetShare sets that node\'s limit and '
        'ceiling', () async {
      final _FakeRemote r1 = _FakeRemote('r1')
        ..memTotalMb = 19925
        ..memBudgetShare = (num: 2, den: 3);
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      expect(d.debugWorld().nodes.last.memBudgetMb, 13056);
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => r1.running.isNotEmpty);
      expect(r1.memoryAsked.single!.capMb, 1000);
      r1.finish(r1.running.keys.single, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(schedRemoteCapMb(16384, 19925, share: (num: 2, den: 3)), 13056);
    });

    test('a slow probe does not hold up placement', () async {
      final _FakeRemote r1 = _FakeRemote('r1')..probeGate = Completer<void>();
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      final SchedClient c = await connect();
      final Stopwatch sw = Stopwatch()..start();
      final SchedLease l = await c
          .lease(leaseReq('a'))
          .timeout(const Duration(seconds: 5));
      expect(sw.elapsed, lessThan(const Duration(seconds: 3)));
      expect(r1.probes, 1);
      expect(d.debugWorld().nodes.last.healthy, isFalse);
      await l.release();
      r1.probeGate!.complete();
    });

    test('more() after the last result reopens the job: one jobDone', () async {
      await startDaemon();
      final SchedClient c = await connect();
      final SchedJobHandle h = c.submit(jobReq(1, remote: false));
      final List<SchedJobEvent> ev = <SchedJobEvent>[];
      final Completer<void> done = Completer<void>();
      bool asked = false;
      h.events.listen((SchedJobEvent e) {
        ev.add(e);
        if (e is SchedJobDone) h.cancel();
        if (e is SchedRunLocal) {
          h.localDone(e.task, exitCode: 1);
          if (!asked) {
            asked = true;
            h.more(<SchedUnit>[
              const SchedUnit(id: 5, path: 'test/r_test.dart', weightMs: 9),
            ]);
          }
        }
      }, onDone: done.complete);
      await done.future.timeout(const Duration(seconds: 10));
      expect(
        ev.whereType<SchedRunLocal>().map((SchedRunLocal e) => e.units),
        <List<int>>[
          <int>[0],
          <int>[5],
        ],
      );
      expect(ev.whereType<SchedJobDone>(), hasLength(1));
      expect(ev[ev.length - 2], isA<SchedJobDone>());
      expect((ev.last as SchedJobEnded).reason, isA<SchedJobCancelled>());
    });

    test('host executables come from the probes, never from the config; '
        'a unit that needs one goes only where it was found', () async {
      // Named through the registry: a program name written here would make
      // the test scan require it of whatever node runs this suite.
      final String exeA = kDistHostExecutables[0].capability;
      final String exeB = kDistHostExecutables[1].capability;
      final _FakeRemote r1 = _FakeRemote('r1')..exes = <String>{exeA};
      // An older shim: no exes line, so none of them.
      final _FakeRemote r2 = _FakeRemote('r2');
      final SchedDaemon d = await startDaemon(
        // r2 first: it would take the unit if capabilities were not looked at.
        remotes: <SchedRemote>[r2, r1],
        place: _GreedyPolicy(remoteFirst: true).call,
        // exeA listed by hand: ignored (this machine's probe found none).
        localCaps: <String>['golden', exeA],
        localExes: <String>{exeB},
        probeEvery: const Duration(milliseconds: 200),
      );
      final SchedClient c = await connect();
      await _until(
        () =>
            d.debugWorld().nodes.where((SchedNode n) => n.healthy).length == 3,
      );
      Set<String> caps(String node) => d
          .debugWorld()
          .nodes
          .firstWhere((SchedNode n) => n.name == node)
          .capabilities;
      expect(caps(kSchedLocalNode), <String>{
        'golden',
        exeB,
        if (d.platform == DistPlatform.windows) kDistRestartManager,
      });
      expect(caps('r1'), <String>{exeA});
      expect(caps('r2'), isEmpty);
      // Only the first probe asks (the Chrome probe is not every minute).
      await _until(() => r1.exeAsks.length >= 3);
      expect(r1.exeAsks.first, isTrue);
      expect(r1.exeAsks.skip(1), everyElement(isFalse));

      final SchedJobHandle h = c.submit(
        jobReq(
          0,
          unitList: <SchedUnit>[
            SchedUnit(
              id: 0,
              path: 'test/u0_test.dart',
              weightMs: 1000,
              capabilities: <String>{exeA},
            ),
          ],
        ),
      );
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => r1.running.containsKey(0));
      expect(r2.runCount, 0);
      r1.finish(0, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
    });

    test('with trusted nodes only, the worker files on develop are read too '
        '(they run them), once, not on every probe', () async {
      int reads = 0;
      final _FakeRemote trusted = _FakeRemote('trusted');
      await startDaemon(
        remotes: <SchedRemote>[trusted],
        probeEvery: const Duration(milliseconds: 100),
        officialScripts: () async {
          reads++;
          return SchedWorkerFiles(version: 'b' * 40);
        },
      );
      await connect();
      await _until(() => trusted.probes >= 3);
      expect(reads, 1);
    });

    test(
      'a node holding a slot is asked to update only once it lets go',
      () async {
        const String develop = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
        int reads = 0;
        final _FakeRemote holding = _FakeRemote('holding')
          ..scripts = const SchedWorkerScripts(
            version: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            autoUpdate: true,
          )
          ..held.add(0);
        await startDaemon(
          remotes: <SchedRemote>[holding],
          probeEvery: const Duration(milliseconds: 100),
          officialScripts: () async {
            reads++;
            return const SchedWorkerFiles(version: develop);
          },
        );
        await connect();
        await _until(() => holding.probes >= 4);
        expect(reads, 1);
        expect(holding.updateAsks, 0);
        holding.held.clear();
        await _until(() => holding.updateAsks == 1);
      },
    );

    test('a shim worker behind develop\'s scripts is asked to update only '
        'when its owner allows it; --status says which', () async {
      const String develop = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      const String old = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      final _FakeRemote allows = _FakeRemote('allows')
        ..scripts = const SchedWorkerScripts(version: old, autoUpdate: true)
        ..scriptsAfterUpdate = const SchedWorkerScripts(
          version: develop,
          autoUpdate: true,
        );
      final _FakeRemote off = _FakeRemote('off')
        ..scripts = const SchedWorkerScripts(version: old);
      final _FakeRemote older = _FakeRemote('older')
        ..scripts = const SchedWorkerScripts();
      final _FakeRemote trusted = _FakeRemote('trusted');
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[allows, off, older, trusted],
        probeEvery: const Duration(milliseconds: 200),
        officialScripts: () async => const SchedWorkerFiles(version: develop),
      );
      await connect();
      await _until(() => allows.updateAsks == 1);
      // Probed again after the update: current now, and asked only once.
      await _until(
        () => d.statusLines().any(
          (String l) =>
              l.startsWith('node allows:') &&
              l.contains('scripts ${develop.substring(0, 10)} current'),
        ),
      );
      await _until(() => off.probes >= 3);
      expect(allows.updateAsks, 1);
      expect(off.updateAsks, 0);
      expect(older.updateAsks, 0);
      expect(trusted.updateAsks, 0);
      String line(String node) =>
          d.statusLines().firstWhere((String l) => l.startsWith('node $node:'));
      expect(line('allows'), contains('auto-update on'));
      expect(
        line('off'),
        allOf(
          contains('behind develop ${develop.substring(0, 10)}'),
          contains('auto-update off'),
          contains('rerun worker_setup --auto-update'),
        ),
      );
      expect(line('older'), contains('scripts predate auto-update'));
      expect(line('trusted'), isNot(contains('scripts')));
    });

    test('a unit no configured node can take comes back with noNode', () async {
      final SchedDaemon d = await startDaemon();
      final DistPlatform elsewhere = DistPlatform.values.firstWhere(
        (DistPlatform p) => p != d.platform,
      );
      final SchedClient c = await connect();
      final SchedJobHandle h = c.submit(
        jobReq(
          0,
          remote: false,
          unitList: <SchedUnit>[
            const SchedUnit(id: 0, path: 'test/u0_test.dart', weightMs: 1000),
            SchedUnit(
              id: 1,
              path: 'test/u1_test.dart',
              weightMs: 1000,
              platforms: <DistPlatform>{elsewhere},
            ),
          ],
        ),
      );
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedRunLocal>().isNotEmpty);
      final SchedUnplaceable u = ev.whereType<SchedUnplaceable>().single;
      expect(u.units, <int>[1]);
      expect(u.why, contains('platform ${d.platform.name}'));
      expect(u.noNode, isTrue);
      expect(u.stalled, isFalse);
      h.localDone(ev.whereType<SchedRunLocal>().single.task, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
    });

    test('a unit whose only possible node failed it comes back instead of '
        'queueing forever', () async {
      // 2026-11-30 live run: a Linux-only unit failed its take on the only
      // Linux node; this machine (another platform) could not take it, so
      // it sat in the queue ("1 suites left") because the never-placeable
      // verdict was cached from before the failure and the re-check
      // ignored platforms.
      final DistPlatform elsewhere = DistPlatform.values.firstWhere(
        (DistPlatform p) => p != distHostPlatform(),
      );
      final _FakeRemote only = _FakeRemote('only', platform: elsewhere)
        ..autoInfra = 'take: PathNotFoundException';
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[only],
        place: schedPlace,
      );
      final SchedClient c = await connect();
      await _until(
        () => d.debugWorld().nodes.every((SchedNode n) => n.healthy),
      );
      final SchedJobHandle h = c.submit(
        jobReq(
          0,
          unitList: <SchedUnit>[
            SchedUnit(
              id: 0,
              path: 'test/only_there_test.dart',
              weightMs: 1000,
              platforms: <DistPlatform>{elsewhere},
            ),
          ],
        ),
      );
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(only.runCount, 1);
      final SchedUnplaceable u = ev.whereType<SchedUnplaceable>().single;
      expect(u.units, <int>[0]);
      expect(u.why, contains('only: avoided'));
      expect(u.noNode, isFalse);
      expect(u.stalled, isFalse, reason: 'no node ever can: at once');
      expect(ev.whereType<SchedRunLocal>(), isEmpty);
    });

    test('a unit kept off by foreign-busy slots is congested and comes back '
        'after congestedFor, not stalledFor; busy is no failure and another '
        'slot is used (BUG-5969)', () async {
      // Busy: slot 0 answers busy, slot 1 of the same node takes the unit;
      // the unit is not avoided there.
      final _FakeRemote two = _FakeRemote('two', slots: 2);
      two.readyScript.add(
        const SchedRemoteFailure(SchedRemoteFailureKind.busy, 'another run'),
      );
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[two],
        stalledFor: const Duration(milliseconds: 300),
        congestedFor: const Duration(milliseconds: 1500),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final SchedJobHandle h = c.submit(jobReq(1, localAllowed: false));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => two.running.containsKey(1));
      expect(d.debugWorld().jobs.single.avoid, isEmpty);
      two.finish(1, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(ev.whereType<SchedUnplaceable>(), isEmpty);

      // Every slot busy with someone else's run, again and again (the
      // backoff runs out, the slot is asked again, busy again): the unit
      // comes back once stalled long enough, not after the first answer.
      for (int i = 0; i < 1000; i++) {
        two.readyScript.add(
          const SchedRemoteFailure(SchedRemoteFailureKind.busy, 'another run'),
        );
      }
      final Stopwatch sw = Stopwatch()..start();
      final SchedJobHandle h2 = c.submit(jobReq(1, localAllowed: false));
      final List<SchedJobEvent> ev2 = collect(h2);
      await _until(() => ev2.whereType<SchedJobDone>().isNotEmpty);
      expect(
        sw.elapsed,
        greaterThanOrEqualTo(const Duration(milliseconds: 1500)),
        reason: 'other runs holding the slots is congestion',
      );
      final SchedUnplaceable u2 = ev2.whereType<SchedUnplaceable>().single;
      expect(u2.why, contains('every slot busy'));
      expect(u2.why, contains('congested for'));
      expect(u2.noNode, isFalse);
    });

    test('a unit whose only node stays unhealthy comes back after '
        'stalledFor', () async {
      final _FakeRemote down = _FakeRemote('down')
        ..probeGate = Completer<void>();
      final SchedDaemon d = await startDaemon(
        remotes: <SchedRemote>[down],
        stalledFor: const Duration(milliseconds: 400),
      );
      final SchedClient c = await connect();
      final SchedJobHandle h = c.submit(jobReq(1, localAllowed: false));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(d.debugWorld().nodes.last.healthy, isFalse);
      final SchedUnplaceable u = ev.whereType<SchedUnplaceable>().single;
      expect(u.why, contains('no node may run it now'));
      expect(u.why, contains('down: unhealthy'));
      expect(u.stalled, isTrue);
      down.probeGate!.complete();
    });

    test('every unit ends, whatever the nodes do (random failure '
        'sequences)', () async {
      // The invariant behind "1 suites left" forever: under any sequence of
      // busy / unreachable / prepare / other failures, on nodes of any
      // platform, a job always ends, and every unit ran or came back.
      const List<SchedRemoteFailureKind> kinds = SchedRemoteFailureKind.values;
      for (int seed = 0; seed < 24; seed++) {
        final Random rnd = Random(seed);
        DistPlatform anyPlatform() =>
            DistPlatform.values[rnd.nextInt(DistPlatform.values.length)];
        final List<_FakeRemote> rs = <_FakeRemote>[
          for (int i = 0; i < 3; i++)
            _FakeRemote(
                'r$i',
                platform: anyPlatform(),
                slots: 1 + rnd.nextInt(2),
              )
              ..autoFinish = true
              ..readyFault = () {
                final int k = rnd.nextInt(kinds.length + 2);
                return k < kinds.length
                    ? SchedRemoteFailure(kinds[k], 'fault $k')
                    : null;
              }
              ..runFault = () => rnd.nextInt(4) == 0 ? 'ssh dropped' : null,
        ];
        final SchedDaemon d = await startDaemon(
          remotes: rs,
          place: schedPlace,
          compat: false,
          busyBackoff: const Duration(milliseconds: 30),
          probeEvery: const Duration(milliseconds: 50),
          stalledFor: const Duration(milliseconds: 300),
        );
        final SchedClient c = await connect();
        final List<SchedUnit> units = <SchedUnit>[
          for (int i = 0; i < 6; i++)
            SchedUnit(
              id: i,
              path: 'test/u${i}_test.dart',
              weightMs: 1000 + i,
              platforms: rnd.nextBool() ? null : <DistPlatform>{anyPlatform()},
            ),
        ];
        final SchedJobHandle h = c.submit(
          jobReq(
            0,
            localAllowed: rnd.nextBool(),
            prepareKey: rnd.nextBool() ? 'pk' : null,
            unitList: units,
          ),
        );
        final Set<int> ended = <int>{};
        final Map<String, List<int>> started = <String, List<int>>{};
        // Every remote batch announced hears how it ended (remoteDone /
        // remoteLost): a client never waits for one that is over.
        final Set<String> open = <String>{};
        final Completer<void> done = Completer<void>();
        h.events.listen((SchedJobEvent e) {
          switch (e) {
            case SchedRunLocal():
              ended.addAll(e.units);
              h.localDone(e.task, exitCode: 0);
            case SchedRemoteStarted():
              started[e.task] = e.units;
              open.add(e.task);
            case SchedRemoteLost():
              expect(open.remove(e.task), isTrue, reason: e.task);
            case SchedRemoteDone():
              expect(open.remove(e.task), isTrue, reason: e.task);
              ended.addAll(started[e.task] ?? const <int>[]);
            case SchedUnplaceable():
              ended.addAll(e.units);
            case SchedJobDone():
              if (!done.isCompleted) done.complete();
            default:
          }
        });
        await done.future.timeout(
          const Duration(seconds: 20),
          onTimeout: () => fail(
            'seed $seed: the job never ended\n${d.statusLines().join('\n')}',
          ),
        );
        expect(ended, <int>{0, 1, 2, 3, 4, 5}, reason: 'seed $seed');
        expect(
          open,
          isEmpty,
          reason: 'seed $seed: remote batches started and never ended',
        );
        await c.close();
        clients.remove(c);
        await d.stop();
        daemons.remove(d);
      }
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('a policy error ends the waiting jobs instead of queueing them '
        'forever', () async {
      await startDaemon(
        place:
            (
              SchedWorld w, {
              SchedWorldExtras extras = const SchedWorldExtras(),
            }) => throw StateError('policy bug'),
      );
      final SchedClient c = await connect();
      final SchedJobHandle h = c.submit(jobReq(1, remote: false));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.whereType<SchedJobEnded>().isNotEmpty);
      expect(
        '${ev.whereType<SchedJobEnded>().single.reason}',
        contains('policy bug'),
      );
      await expectLater(c.lease(leaseReq('l')), throwsA(isA<SchedFailed>()));
    });
  }

  if (part == SchedDaemonPart.jobs) {
    group('jobs', jobTests);
  }

  // Decision infra-sched-remote-limit-vs-admission: the limit came from
  // the RAM, the worker admits by what the machine has available; an
  // unmeasured analyze asked self-mac for its 13056 MB limit against
  // 11.5 GB available idle and was refused every time.
  void roomTests() {
    test('an unmeasured job asks for no more than the room, so the worker '
        'admits it on an idle machine', () async {
      // 16384 MB: limit 12288 (3/4), floor 2048; idle 11500 -> room 9452.
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)
        ..memTotalMb = 16384
        ..memIdleMb = 11500;
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      expect(d.debugWorld().nodes.last.memRoomMb, 9452);
      expect(d.debugWorld().nodes.last.memBudgetMb, 12288);
      final List<SchedJobEvent> ev = collect(
        c.submit(
          jobReq(
            1,
            localAllowed: false,
            kind: SchedJobKind.analyze,
            work: const SchedAnalyzeWork(
              options: <String>[],
              paths: <String>['lib'],
            ),
            // heavy's own booking of an analyze measured on this machine.
            bookMb: 19456,
            capMb: 16384,
          ),
        ),
      );
      await _until(() => r1.running.isNotEmpty);
      final SchedRemoteMemory asked = r1.memoryAsked.single!;
      expect(asked.needMb, 9452, reason: 'held to the room, not the limit');
      expect(asked.capMb, 12288, reason: 'the ceiling stays the limit');
      expect(asked.floorMb, 2048);
      r1.finish(r1.running.keys.single, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
    });

    test(
      'file analysis absorbs probe jitter without reducing the slot booking or OS reserve',
      () async {
        final r = _FakeRemote('r1', slots: 1)..memTotalMb = 16384;
        final d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[r],
        );
        final c = await connect();
        // Probe room, then available RAM reported under the admission lock.
        for (final (room, available, fits) in [
          (9289, 11283, true),
          (9188, 11230, true),
          (9226, 11265, true),
          (9253, 11254, true),
          (9830, 11461, false),
          (9354, 11258, true),
          (9469, 11341, true),
          (9256, 11174, true),
          (4096, 6000, false),
        ]) {
          r.memIdleMb = room + 2048;
          d.debugProbeAll();
          await _until(() => d.debugWorld().nodes.last.memRoomMb == room);
          final ev = collect(
            c.submit(
              jobReq(
                1,
                localAllowed: false,
                kind: SchedJobKind.analyze,
                work: const SchedAnalyzeWork(
                  options: <String>[],
                  paths: <String>['test/a.dart', 'test/b.dart'],
                ),
                bookMb: 19456,
                capMb: 16384,
              ),
            ),
          );
          await _until(() => r.running.isNotEmpty);
          final asked = r.memoryAsked.last!;
          expect(asked.floorMb, 2048);
          expect(asked.capMb, 12288);
          expect(asked.needMb, room == 4096 ? 3968 : room - 192);
          expect(asked.needMb + asked.floorMb <= available, fits);
          expect(d.debugWorld().running.single.memMb, room);
          r.finish(r.running.keys.single, exitCode: 0);
          await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        }
      },
    );

    test(
      'an analyze of a part of the app asks a cloud machine for what one took, '
      'not for all it had free at the probe',
      () async {
        final _FakeCloud r = _FakeCloud('cloud-1')
          ..memTotalMb = 16087
          ..memIdleMb = 15177;
        final SchedDaemon d = await startDaemon(
          place: schedPlace,
          remotes: <SchedRemote>[r],
        );
        final SchedClient c = await SchedClient.connect(
          purpose: 'dist_test$kSchedCloudPurposeSuffix',
          environment: env(),
        );
        clients.add(c);
        final List<SchedJobEvent> ev = collect(
          c.submit(
            jobReq(
              1,
              localAllowed: false,
              kind: SchedJobKind.analyze,
              work: const SchedAnalyzeWork(
                options: <String>[],
                paths: <String>['fushi/lib'],
              ),
              bookMb: 19456,
              capMb: 16384,
            ),
          ),
        );
        await _until(() => r.running.isNotEmpty);
        expect(r.memoryAsked.single!.needMb, kSchedCloudAnalyzeMb);
        expect(d.debugWorld().jobs.single.analyzesTrees, isTrue);
        r.finish(r.running.keys.single, exitCode: 0);
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      },
    );

    test('一台云端机器内存不够，其余的也不再接同一份 analyze；别的份照接', () async {
      _FakeCloud cloud(String name) => _FakeCloud(name)
        ..memTotalMb = 16087
        ..memBudgetShare = (num: 9, den: 10)
        ..dedicatedMemory = true
        ..memIdleMb = 15177;
      final List<_FakeCloud> rs = <_FakeCloud>[
        cloud('cloud-1'),
        cloud('cloud-2'),
      ];
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: rs,
        stalledFor: const Duration(milliseconds: 300),
      );
      final SchedClient c = await SchedClient.connect(
        purpose: 'dist_test$kSchedCloudPurposeSuffix',
        environment: env(),
      );
      clients.add(c);
      const SchedAnalyzeWork whole = SchedAnalyzeWork(
        options: <String>[],
        paths: <String>[],
      );
      const SchedAnalyzeWork lib = SchedAnalyzeWork(
        options: <String>[],
        paths: <String>['fushi/lib'],
      );
      const SchedAnalyzeWork test = SchedAnalyzeWork(
        options: <String>[],
        paths: <String>['fushi/test'],
      );
      List<SchedJobEvent> analyze(SchedAnalyzeWork w) => collect(
        c.submit(
          jobReq(
            1,
            localAllowed: false,
            kind: SchedJobKind.analyze,
            work: w,
            bookMb: 19456,
            capMb: 16384,
          ),
        ),
      );
      final List<SchedJobEvent> ev = analyze(lib);
      await _until(() => rs.any((_FakeCloud r) => r.running.isNotEmpty));
      rs
          .firstWhere((_FakeCloud r) => r.running.isNotEmpty)
          .finish(0, exitCode: 247, killedExit: 247, peakMb: 13357);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(ev.whereType<SchedUnplaceable>(), hasLength(1));
      expect(
        rs.map((_FakeCloud r) => r.runCount),
        unorderedEquals(<int>[0, 1]),
      );
      expect(
        await c.placeable(
          const SchedPlaceableRequest(
            kind: SchedJobKind.analyze,
            works: <SchedWork>[whole, lib, test],
            capMb: 16384,
            flutterVersion: '3.50.0',
          ),
        ),
        <Set<String>>[
          <String>{},
          <String>{},
          <String>{'cloud-1', 'cloud-2'},
        ],
      );

      final List<SchedJobEvent> part = analyze(test);
      await _until(() => rs.any((_FakeCloud r) => r.running.isNotEmpty));
      final _FakeCloud on = rs.firstWhere(
        (_FakeCloud r) => r.running.isNotEmpty,
      );
      expect(on.memoryAsked.last!.needMb, kSchedCloudAnalyzeMb);
      on.finish(0, exitCode: 0);
      await _until(() => part.whereType<SchedJobDone>().isNotEmpty);
      expect(
        d.debugWorld().nodes.where((SchedNode n) => n.healthy),
        isNotEmpty,
      );
    });

    test('a machine with more to run than processors counts as that much '
        'slower, whatever it is that runs', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1);
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
      );
      await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      final double idle = d.debugWorld().nodes.last.speed;
      r1.loadMilli = 2500;
      d.debugProbeAll();
      await _until(() => d.debugWorld().nodes.last.speed > idle);
      expect(d.debugWorld().nodes.last.speed, closeTo(idle * 2.5, 0.001));
      r1.loadMilli = 400;
      d.debugProbeAll();
      await _until(() => d.debugWorld().nodes.last.speed == idle);
    });

    test('a job whose measurement there is past the room waits for the node '
        '(unavailable, not "cannot run"), is never sent there to be '
        'refused, and is handed back after stalledFor', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)
        ..memTotalMb = 16384
        ..memIdleMb = 8000;
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        stalledFor: const Duration(milliseconds: 500),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      // Five runs of 7000 MB measure test batches at 7680 MB there (p95 +
      // 10%): within the limit 12288, past the room 5952.
      r1.memIdleMb = 16000;
      d.debugProbeAll();
      await _until(() => d.debugWorld().nodes.last.memRoomMb == 12288);
      for (int i = 0; i < 5; i++) {
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false, capMb: 16384)),
        );
        await _until(() => r1.running.containsKey(0));
        r1.finish(0, exitCode: 0, peakMb: 7000);
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      }
      r1.memIdleMb = 8000;
      d.debugProbeAll();
      await _until(() => d.debugWorld().nodes.last.memRoomMb == 5952);
      final int runs = r1.runCount;
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false, capMb: 16384)),
      );
      await _until(() => ev.whereType<SchedUnplaceable>().isNotEmpty);
      final SchedUnplaceable u = ev.whereType<SchedUnplaceable>().single;
      expect(u.stalled, isTrue, reason: 'unavailable for now, not never');
      expect(u.why, contains('its room is 5952 MB'));
      expect(r1.runCount, runs, reason: 'nothing was sent to be refused');
    });

    // BUG-6031: self-mac's room 9444 MB, its `test` key measured 9984 MB
    // over batches of every size, a 1-suite batch far less. The node was
    // available (a batch fits the room) yet the policy booked the key's
    // 9984 MB, never fitting "0/9444 MB booked": 3 Mac-only suites of a
    // local_gate waited over an hour.
    test('a job whose key measured past the room but whose batch fits it '
        'runs there, asking its worker for the batch\'s need', () async {
      final int now = DateTime.now().microsecondsSinceEpoch;
      final String key = schedMemKey(SchedJobKind.test, null);
      File('${tmp.path}/$kSchedPeaksFile').writeAsStringSync(
        <String>[
          for (int i = 0; i < 5; i++)
            jsonEncode(<String, Object?>{
              'node': 'r1',
              'memKey': key,
              'peakMb': 9000,
              'units': 4,
              'endedUs': now - 1000 + i,
            }),
          for (int i = 0; i < 5; i++)
            jsonEncode(<String, Object?>{
              'node': 'r1',
              'memKey': key,
              'peakMb': 3000,
              'units': 1,
              'endedUs': now - 500 + i,
            }),
          '',
        ].join('\n'),
      );
      // 16384 MB: limit 12288, floor 2048; idle 11500 -> room 9452.
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)
        ..memTotalMb = 16384
        ..memIdleMb = 11500;
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        stalledFor: const Duration(seconds: 30),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      expect(d.debugWorld().nodes.last.memRoomMb, 9452);
      expect(
        d.debugWorld().nodes.last.measuredMb[key],
        heavyPadMb(9000),
        reason: 'the key, over every size, is past the room',
      );
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false, capMb: 16384)),
      );
      await _until(() => r1.running.isNotEmpty);
      expect(
        r1.memoryAsked.single!.needMb,
        heavyPadMb(3000),
        reason: 'a 1-suite batch needs what 1-suite batches took',
      );
      expect(d.debugWorld().running.single.memMb, 9452);
      r1.finish(r1.running.keys.single, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      expect(ev.whereType<SchedUnplaceable>(), isEmpty);
    });

    test('a node with no room (idle below its floor) gets no batch: an '
        'unmeasured job is not sent with a 0 MB estimate, which the worker '
        'would take for none and admit unchecked', () async {
      // 16384 MB: floor 2048; idle 1500 -> room 0.
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)
        ..memTotalMb = 16384
        ..memIdleMb = 1500;
      final SchedDaemon d = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        stalledFor: const Duration(milliseconds: 500),
      );
      final SchedClient c = await connect();
      await _until(() => d.debugWorld().nodes.last.healthy);
      expect(d.debugWorld().nodes.last.memRoomMb, 0);
      final List<SchedJobEvent> ev = collect(
        c.submit(
          jobReq(
            1,
            localAllowed: false,
            kind: SchedJobKind.analyze,
            work: const SchedAnalyzeWork(
              options: <String>[],
              paths: <String>['lib'],
            ),
            bookMb: 19456,
            capMb: 16384,
          ),
        ),
      );
      await _until(() => ev.whereType<SchedUnplaceable>().isNotEmpty);
      final SchedUnplaceable u = ev.whereType<SchedUnplaceable>().single;
      expect(u.stalled, isTrue, reason: 'unavailable for now, not never');
      expect(u.why, contains('its room is 0 MB'));
      expect(r1.runCount, 0, reason: 'nothing was sent with need 0');
      expect(r1.memoryAsked, isEmpty);
    });
  }

  if (part == SchedDaemonPart.leases) {
    group(
      'a remote node\'s room (what its worker admits with no fushi work '
      'there)',
      roomTests,
    );
  }

  void connectTests() {
    const String token = 'fixture-secret-do-not-log';
    Future<void> fails(String reason) async {
      await expectLater(
        schedConnectAt(tmp, purpose: 'test'),
        throwsA(
          isA<SchedFailed>().having(
            (SchedFailed e) => e.why,
            'why',
            allOf(contains(reason), isNot(contains(token))),
          ),
        ),
      );
    }

    void endpoint(int port) {
      SchedEndpoint(
        port: port,
        pid: pid,
        proto: kSchedProtocol,
        generation: kSchedGeneration,
        token: token,
        hash: 'test',
      ).write(tmp);
    }

    test(
      'missing, incomplete and malformed endpoint; optional reads stay nullable',
      () async {
        final File file = File('${tmp.path}/endpoint.json');
        await fails('missing endpoint.json');
        file.writeAsStringSync('{"token":"$token",');
        await fails('invalid JSON');
        expect(SchedEndpoint.read(tmp), isNull);
        file.writeAsStringSync(jsonEncode(<String, Object?>{'token': token}));
        await fails('invalid fields');
        expect(SchedEndpoint.read(tmp), isNull);
      },
    );

    test('connection refused reports the port', () async {
      final ServerSocket server = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final int port = server.port;
      endpoint(port);
      await server.close();
      await fails('no answer on port $port');
    });

    Future<void> reply(String? line, String why) async {
      final ServerSocket server = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(server.close);
      endpoint(server.port);
      final Future<void> sent = server.first.then<void>((Socket s) async {
        await s.first;
        if (line != null) s.writeln(line);
        await s.close();
      });
      await fails(why);
      await sent;
    }

    test(
      'closed before welcome, invalid response and explicit refusal',
      () async {
        await reply(null, 'closed before');
        await reply('{"token":"$token",', 'FormatException');
        await reply(
          '{"t":"welcome","generation":"$token"}',
          'invalid hello reply',
        );
        await reply(
          jsonEncode(<String, Object?>{
            't': 'refuse',
            'proto': kSchedProtocol,
            'generation': kSchedGeneration,
            'why': 'already retiring $token',
          }),
          'already retiring',
        );
      },
    );

    test('protocol and generation mismatches are distinguishable', () async {
      await reply(
        jsonEncode(<String, Object?>{
          't': 'welcome',
          'generation': kSchedGeneration - 1,
        }),
        'older generation',
      );
      await reply(
        jsonEncode(<String, Object?>{
          't': 'refuse',
          'proto': kSchedProtocol + 1,
          'generation': kSchedGeneration + 1,
        }),
        'protocol',
      );
    });
  }

  if (part == SchedDaemonPart.leases) {
    group(
      'schedConnectAt diagnoses a failed connection (BUG-6452)',
      connectTests,
    );
  }

  // Decision infra-sched-private-daemon-fairness: a private daemon (a
  // checkout whose scheduler is not the released one) drove other machines
  // itself, outside the shared queue's fair order.
  void sharedOnlyTests() {
    test('a private daemon probes no other machine and gives none a job; a '
        'unit only another machine can run is told why', () async {
      // A platform this machine is not: on a Linux host (CI) a Linux-only
      // unit would simply run here and never be unplaceable.
      final DistPlatform elsewhere = DistPlatform.values.firstWhere(
        (DistPlatform p) => p != distHostPlatform(),
      );
      final _FakeRemote r1 = _FakeRemote('r1', platform: elsewhere)
        ..memTotalMb = 16384;
      final SchedDaemon p = await startDaemon(
        place: schedPlace,
        remotes: <SchedRemote>[r1],
        stateName: 'sched-dev/p',
        drivesRemotes: false,
      );
      p.debugUseConfig(configPath());
      final SchedClient c = await schedConnectAt(
        Directory('${tmp.path}/sched-dev/p'),
        purpose: 'test',
        distConfig: configPath(),
      );
      clients.add(c);
      final List<SchedJobEvent> ev = collect(
        c.submit(
          jobReq(
            1,
            unitList: <SchedUnit>[
              SchedUnit(
                id: 0,
                path: 'test/elsewhere_test.dart',
                weightMs: 1000,
                platforms: <DistPlatform>{elsewhere},
              ),
            ],
          ),
        ),
      );
      await _until(() => ev.whereType<SchedUnplaceable>().isNotEmpty);
      final SchedUnplaceable u = ev.whereType<SchedUnplaceable>().single;
      expect(u.stalled, isFalse);
      expect(u.noNode, isFalse, reason: 'the machine exists: not left to CI');
      expect(u.why, contains(kSchedPrivateRemoteWhy));
      expect(r1.probes, 0);
      expect(r1.prefetched, isEmpty);
      expect(
        await c.placeable(
          const SchedPlaceableRequest(
            kind: SchedJobKind.analyze,
            works: <SchedWork>[
              SchedAnalyzeWork(options: <String>[], paths: <String>['lib']),
            ],
            capMb: 1000,
          ),
        ),
        <Set<String>>[<String>{}],
      );
    });

    test('the shared daemon serves a delegating client whatever its '
        'generation, only on the delegate protocol, only its messages; a '
        'private one takes no delegation', () async {
      await startDaemon();
      final SchedDaemon p = await startDaemon(
        stateName: 'sched-dev/p',
        drivesRemotes: false,
      );
      Future<Map<String, Object?>?> hello(
        String state,
        Map<String, Object?> fields, {
        Map<String, Object?>? then,
      }) async {
        final SchedEndpoint ep = SchedEndpoint.read(
          Directory('${tmp.path}/$state'),
        )!;
        final SchedWire w = SchedWire(
          await Socket.connect(InternetAddress.loopbackIPv4, ep.port),
        );
        final StreamIterator<Map<String, Object?>> it =
            StreamIterator<Map<String, Object?>>(w.messages);
        w.send(
          schedMessage('hello', <String, Object?>{
            'proto': kSchedProtocol,
            'token': ep.token,
            'pid': pid,
            'purpose': kSchedDelegatePurpose,
            ...fields,
          }),
        );
        Map<String, Object?>? last = await it.moveNext() ? it.current : null;
        if (then != null && last?['t'] == 'welcome') {
          w.send(then);
          last = await it.moveNext() ? it.current : null;
        }
        await w.close();
        return last;
      }

      final Map<String, Object?>? newer = await hello(
        'sched',
        <String, Object?>{
          'generation': kSchedGeneration + 7,
          'delegate': kSchedDelegateProtocol,
        },
      );
      expect(newer?['t'], 'welcome');
      expect(newer?['delegate'], kSchedDelegateProtocol);
      final Map<String, Object?>? older = await hello(
        'sched',
        <String, Object?>{'generation': 1, 'delegate': kSchedDelegateProtocol},
      );
      expect(older?['t'], 'welcome', reason: 'below the client floor too');
      final Map<String, Object?>? other = await hello(
        'sched',
        <String, Object?>{
          'generation': kSchedGeneration,
          'delegate': kSchedDelegateProtocol + 1,
        },
      );
      expect(other?['t'], 'refuse');
      expect(other?['delegate'], kSchedDelegateProtocol);
      final Map<String, Object?>? leased = await hello(
        'sched',
        <String, Object?>{
          'generation': kSchedGeneration,
          'delegate': kSchedDelegateProtocol,
        },
        then: schedLeaseMessage(
          id: 'l1',
          kind: HeavyKind.test,
          label: 'l',
          cwd: tmp.path,
          worktreeRoot: null,
          bookMb: 100,
          bookMeasured: false,
          capMb: 100,
          light: false,
          worktreeExclusive: false,
          runKey: null,
          waitMax: null,
          via: null,
        ),
      );
      expect(leased?['t'], 'failed', reason: 'a lease is no delegate message');
      final Map<String, Object?>? private = await hello(
        'sched-dev/p',
        <String, Object?>{
          'generation': kSchedGeneration,
          'delegate': kSchedDelegateProtocol,
        },
      );
      expect(private?['t'], 'refuse');
      expect(p.statusLines().first, contains(kSchedPrivateRemoteWhy));
    });

    test(
      'a batch ended at its time limit is over, once, and its job says '
      'whose the time was (2027-01-01: fourteen went on to another machine)',
      () async {
        final _FakeRemote one = _FakeRemote('r1')
          ..says.add('{"type":"start","time":0}')
          ..runFault = () => 'timed out after 10 min and was killed';
        final SchedDaemon d = await startDaemon(
          remotes: <SchedRemote>[one, _FakeRemote('r2')],
          place:
              (
                SchedWorld w, {
                SchedWorldExtras extras = const SchedWorldExtras(),
              }) => <SchedPlacement>[
                for (final SchedPlacement p in schedPlace(w, extras: extras))
                  if (p.node == 'r1') p,
              ],
        );
        final SchedClient c = await connect();
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(2, localAllowed: false)),
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        final int runs = one.runCount;
        expect(
          ev.whereType<SchedRemoteDone>().map((SchedRemoteDone e) => e.infra),
          everyElement('timed out after 10 min and was killed'),
        );
        expect(ev.whereType<SchedRemoteDone>(), hasLength(runs));
        expect(ev.whereType<SchedRemoteLost>(), isEmpty);
        final List<String> status = d.statusLines();
        final int at = status.indexWhere(
          (String l) => l.startsWith('machine time by checkout'),
        );
        expect(at, isNonNegative);
        expect(status[at + 1], contains('machine min ='));
        // Kept as tasks end, not read again for every submission.
        File('${d.stateDir.path}/tasks.jsonl').deleteSync();
        expect(d.statusLines(), contains(status[at + 1]));
      },
    );

    for (final bool hung in <bool>[true, false]) {
      test('a batch ended at its time limit speaks against the machine only if '
          'no test hung ($hung)', () async {
        final _FakeRemote one = _FakeRemote('r1')
          ..says.addAll(<String>[
            '{"type":"start","time":0}',
            '{"suite":{"id":0,"path":"/w/test/u0_test.dart"},'
                '"type":"suite","time":1}',
            '{"test":{"id":1,"name":"waits","suiteID":0},'
                '"type":"testStart","time":${hung ? 2000 : 590000}}',
            '{"testID":1,"result":"error","hidden":false,"skipped":false,'
                '"type":"testDone","time":600000}',
          ])
          ..runFault = () => 'timed out after 10 min and was killed';
        await startDaemon(remotes: <SchedRemote>[one]);
        final SchedClient c = await connect();
        final List<SchedJobEvent> ev = collect(
          c.submit(jobReq(1, localAllowed: false)),
        );
        await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
        expect(one.runCount, 1);
        expect(
          SchedRemoteNodeStore(
            Directory('${tmp.path}/remote-nodes'),
            node: 'r1',
            address: 'fake:r1',
          ).read().state.infraStreak,
          hung ? 0 : 1,
        );
      });
    }

    test('an analyze of the whole app from a change branch ends at once when '
        'its client is too old to ask itself; not a directory, not an '
        'integration branch', () async {
      await startDaemon(remotes: <SchedRemote>[_FakeRemote('r1')]);
      final Directory tree = Directory('${tmp.path}/tree/.git')
        ..createSync(recursive: true);
      Future<List<Map<String, Object?>>> said(
        String branch, {
        int generation = kSchedScopeGeneration - 1,
        List<String> paths = const <String>[],
      }) async {
        File('${tree.path}/HEAD').writeAsStringSync('ref: refs/heads/$branch');
        final SchedEndpoint ep = SchedEndpoint.read(
          Directory('${tmp.path}/sched'),
        )!;
        final SchedWire w = SchedWire(
          await Socket.connect(InternetAddress.loopbackIPv4, ep.port),
        );
        final List<Map<String, Object?>> got = <Map<String, Object?>>[];
        w.messages.listen(got.add);
        w.send(
          schedMessage('hello', <String, Object?>{
            'proto': kSchedProtocol,
            'token': ep.token,
            'pid': pid,
            'purpose': kSchedDelegatePurpose,
            'generation': generation,
            'delegate': kSchedDelegateProtocol,
          }),
        );
        w.send(
          schedSubmitOf(
            'j1',
            jobReq(
              1,
              localAllowed: false,
              kind: SchedJobKind.analyze,
              work: SchedAnalyzeWork(options: const <String>[], paths: paths),
              projectRoot: tree.parent.path,
            ),
            generation: kSchedGeneration,
          ).toJson(),
        );
        await _until(
          () => got.any(
            (Map<String, Object?> m) =>
                m['t'] == 'jobEnded' || m['t'] == 'remoteStarted',
          ),
        );
        await w.close();
        return got;
      }

      final Map<String, Object?> end = (await said('claude/x')).lastWhere(
        (Map<String, Object?> m) => m['t'] == 'jobEnded',
        orElse: () => const <String, Object?>{},
      );
      expect(end['why'], contains('REFUSED: an analyze of the whole app'));
      expect(end['why'], contains('git merge origin/develop'));
      for (final Future<List<Map<String, Object?>>> Function() fine
          in <Future<List<Map<String, Object?>>> Function()>[
            () => said('claude/x', paths: const <String>['lib/src/media']),
            () => said('integ/x'),
            () => said('claude/x', generation: kSchedScopeGeneration),
          ]) {
        expect(
          (await fine()).map((Map<String, Object?> m) => m['t']),
          isNot(contains('jobEnded')),
        );
      }
    });

    test('a checkout that hands over jobs from an older scheduler is told '
        'so, and what to do, with each of them', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1);
      final SchedDaemon d = await startDaemon(remotes: <SchedRemote>[r1]);
      Future<Map<String, Object?>> first(int generation) async {
        final SchedEndpoint ep = SchedEndpoint.read(
          Directory('${tmp.path}/sched'),
        )!;
        final SchedWire w = SchedWire(
          await Socket.connect(InternetAddress.loopbackIPv4, ep.port),
        );
        final StreamIterator<Map<String, Object?>> it =
            StreamIterator<Map<String, Object?>>(w.messages);
        w.send(
          schedMessage('hello', <String, Object?>{
            'proto': kSchedProtocol,
            'token': ep.token,
            'pid': pid,
            'purpose': kSchedDelegatePurpose,
            'generation': generation,
            'delegate': kSchedDelegateProtocol,
          }),
        );
        expect(await it.moveNext(), isTrue);
        expect(it.current['t'], 'welcome');
        w.send(
          schedSubmitOf(
            'j1',
            jobReq(1, localAllowed: false),
            generation: kSchedGeneration,
          ).toJson(),
        );
        expect(await it.moveNext(), isTrue);
        final Map<String, Object?> m = it.current;
        await w.close();
        return m;
      }

      expect(await first(kSchedGeneration - 1), <String, Object?>{
        't': 'note',
        'id': 'j1',
        'text': schedBehindNote(kSchedGeneration - 1),
      });
      expect(
        schedBehindNote(kSchedGeneration - 1),
        contains('git merge origin/develop'),
      );
      expect(
        (await first(kSchedGeneration))['text'],
        isNot(contains('BEHIND')),
      );
      expect(d.statusLines(), isNotEmpty);
    });

    test('a private checkout\'s client hands a job that may go elsewhere to '
        'the shared daemon (which runs it on another machine) and keeps its '
        'leases and its jobs pinned here with its own', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)..memTotalMb = 16384;
      // The toy policy treats the private slot as a full shared machine.
      // Native work has its own lane in the actual placement policy.
      final SchedDaemon shared = await startDaemon(
        remotes: <SchedRemote>[r1],
        place: schedPlace,
      );
      final SchedDaemon p = await startDaemon(
        stateName: 'sched-dev/p',
        drivesRemotes: false,
        slots: 2,
      );
      final SchedClient own = await schedConnectAt(
        Directory('${tmp.path}/sched-dev/p'),
        purpose: 'test',
      );
      int started = 0;
      final SchedClient c = SchedClient.privateScope(
        own: own,
        link: SchedDelegateLink(
          heavyDir: tmp,
          toolDir: tmp.path,
          environment: env(),
          distConfig: configPath(),
          released: (String _) =>
              (generation: kSchedGeneration, behaviourHash: 'x'),
          ensureReleased:
              ({
                required String toolDir,
                required Directory heavyDir,
                required Map<String, String> environment,
                required String? distConfig,
                void Function(String line)? log,
              }) async => started++,
        ),
      );
      clients.add(c);
      // Nothing has connected to the shared daemon yet: the job's delegate
      // session is its first, which starts its probes.
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => r1.running.containsKey(0));
      expect(shared.statusLines().join('\n'), contains(': job on r1#1'));
      final List<SchedJobEvent> fix = collect(
        c.submit(jobReq(1, localAllowed: false, urgent: 'every run hangs')),
      );
      await _until(() => fix.whereType<SchedQueued>().isNotEmpty);
      expect(
        shared.statusLines().where((String l) => l.startsWith('queued #1')),
        <Matcher>[contains('urgent: every run hangs')],
        reason: 'why goes along to the shared daemon',
      );
      expect(p.statusLines().join('\n'), isNot(contains(': job on ')));
      r1.finish(0, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      await _until(() => r1.running.containsKey(0));
      r1.finish(0, exitCode: 0);
      await _until(() => fix.whereType<SchedJobDone>().isNotEmpty);
      expect(started, 0, reason: 'a shared daemon was running');
      final SchedLease l = await c.lease(leaseReq('mine'));
      expect(p.statusLines().join('\n'), contains(': mine on '));
      expect(shared.statusLines().join('\n'), isNot(contains(': mine on ')));
      await l.release();
      final List<SchedJobEvent> here = collect(
        c.submit(jobReq(1, remote: false)),
      );
      await _until(() => here.whereType<SchedRunLocal>().isNotEmpty);
      expect(p.statusLines().join('\n'), contains(': job on '));
      expect(here.whereType<SchedRunLocal>().single.units, <int>[0]);
      // No cloud node is free on the shared daemon. A submitted suite is
      // nonetheless placed by that daemon and handed back for local execution.
      const SchedNativeWork suite = SchedNativeWork(
        crate: 'fushi_a',
        suite: NativeSuite.shards,
      );
      expect(
        await c.placeable(
          const SchedPlaceableRequest(
            kind: SchedJobKind.native,
            works: <SchedWork>[suite],
            capMb: 1000,
            flutterVersion: '3.50.0',
          ),
        ),
        <Set<String>>[<String>{}],
      );
      final List<SchedJobEvent> native = collect(
        c.submit(
          jobReq(
            1,
            kind: SchedJobKind.native,
            work: suite,
            // A cloud slot that was free at placement time is no longer
            // offered. heavy.dart keeps this exact scope across the snapshot.
            nodes: const <String>{kSchedLocalNode, 'cloud-1'},
          ),
        ),
      );
      await _until(
        () => native.any(
          (SchedJobEvent e) =>
              e is SchedRunLocal ||
              e is SchedRemoteStarted ||
              e is SchedJobEnded,
        ),
      );
      expect(
        native.whereType<SchedRunLocal>().single.slot,
        greaterThanOrEqualTo(kNativeSlotBase),
      );
      expect(r1.running, isEmpty);
      expect(
        shared.debugWorld().running.any(
          (SchedRunning run) =>
              run.node == kSchedLocalNode && run.slot >= kNativeSlotBase,
        ),
        isTrue,
      );
    });

    for (final SchedCloudProvider provider in SchedCloudProvider.values) {
      test(
        'a private checkout delegates native and guest work to ${provider.name}',
        () async {
          final _FakeCloud node = _FakeCloud(provider.nodeName(1))
            ..exes = <String>{'cargo'};
          final SchedDaemon shared = await startDaemon(
            remotes: <SchedRemote>[node],
            place: schedPlace,
          );
          await startDaemon(stateName: 'sched-dev/p', drivesRemotes: false);
          final SchedClient c = SchedClient.privateScope(
            own: await schedConnectAt(
              Directory('${tmp.path}/sched-dev/p'),
              purpose: 'test',
            ),
            link: SchedDelegateLink(
              heavyDir: tmp,
              toolDir: tmp.path,
              environment: env(),
              distConfig: configPath(),
              cloudProviders: <SchedCloudProvider>{provider},
              released: (String _) =>
                  (generation: kSchedGeneration, behaviourHash: 'x'),
            ),
          );
          clients.add(c);
          const SchedNativeWork suite = SchedNativeWork(
            crate: 'fushi_a',
            suite: NativeSuite.shards,
          );
          const SchedGuestWork guest = SchedGuestWork(
            repo: 'fushi-layout',
            dir: '',
            verb: 'test',
            args: <String>[],
          );
          // Opening the delegate link starts the shared daemon's probes.
          await c.placeable(
            const SchedPlaceableRequest(
              kind: SchedJobKind.native,
              works: <SchedWork>[suite],
              capMb: 1000,
              flutterVersion: '3.50.0',
            ),
          );
          await _until(
            () => shared.debugWorld().nodes.any(
              (SchedNode n) =>
                  n.cloud && n.healthy && n.capabilities.contains('cargo'),
            ),
          );
          expect(
            (await c.placeable(
              const SchedPlaceableRequest(
                kind: SchedJobKind.native,
                works: <SchedWork>[suite],
                capMb: 1000,
                flutterVersion: '3.50.0',
              ),
            )).single,
            <String>{node.name},
          );
          for (final SchedWork work in <SchedWork>[suite, guest]) {
            final List<SchedJobEvent> ev = collect(
              c.submit(
                jobReq(
                  1,
                  kind: work is SchedGuestWork
                      ? SchedJobKind.guest
                      : SchedJobKind.native,
                  work: work,
                  weightMs: 360000,
                  prepareKey: work is SchedGuestWork
                      ? 'guest:fushi-layout:test'
                      : null,
                ),
              ),
            );
            await _until(
              () =>
                  node.running.isNotEmpty ||
                  ev.whereType<SchedRunLocal>().isNotEmpty,
            );
            expect(ev.whereType<SchedRunLocal>(), isEmpty);
            node.finish(0, exitCode: 0);
            await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
            expect(ev.whereType<SchedRemoteDone>().single.node, node.name);
          }
        },
      );
    }

    test('a private checkout\'s jobs reach the cloud machines when its own '
        'client may use them, and only then (BUG-6499)', () async {
      final _FakeCloud cloud = _FakeCloud('cloud-1')..away = true;
      final _FakeCloud codex = _FakeCloud('codex-1')..away = true;
      await startDaemon(
        remotes: <SchedRemote>[cloud, codex],
        place: schedPlace,
      );
      await startDaemon(stateName: 'sched-dev/p', drivesRemotes: false);
      Future<void> submit(Set<SchedCloudProvider> may) async {
        final SchedClient c = SchedClient.privateScope(
          own: await schedConnectAt(
            Directory('${tmp.path}/sched-dev/p'),
            purpose: 'test',
          ),
          link: SchedDelegateLink(
            heavyDir: tmp,
            toolDir: tmp.path,
            environment: env(),
            distConfig: configPath(),
            cloudProviders: may,
            released: (String _) =>
                (generation: kSchedGeneration, behaviourHash: 'x'),
          ),
        );
        clients.add(c);
        collect(c.submit(jobReq(60, localAllowed: false, weightMs: 60000)));
      }

      await submit(<SchedCloudProvider>{});
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect((cloud.asked, codex.asked), (0, 0));
      await submit(<SchedCloudProvider>{SchedCloudProvider.codex});
      await _until(() => codex.asked > 0);
      expect(cloud.asked, 0);
      await submit(SchedCloudProvider.values.toSet());
      await _until(() => cloud.asked > 0);
    });

    test('a shared scheduler that does not say that it is released is looked '
        'at by the released code before it gets a job (BUG-6971)', () async {
      final _FakeRemote r1 = _FakeRemote('r1');
      SchedDaemon shared = await startDaemon(
        remotes: <SchedRemote>[r1],
        released: false,
      );
      await startDaemon(stateName: 'sched-dev/p', drivesRemotes: false);
      int started = 0;
      final List<String> said = <String>[];
      SchedDelegateLink link({required bool replaces}) => SchedDelegateLink(
        heavyDir: tmp,
        toolDir: tmp.path,
        environment: env(),
        distConfig: configPath(),
        log: said.add,
        released: (String _) =>
            (generation: kSchedGeneration, behaviourHash: 'x'),
        ensureReleased:
            ({
              required String toolDir,
              required Directory heavyDir,
              required Map<String, String> environment,
              required String? distConfig,
              void Function(String line)? log,
            }) async {
              started++;
              if (!replaces) throw StateError('cannot be exported');
              await shared.stop();
              daemons.remove(shared);
              shared = await startDaemon(remotes: <SchedRemote>[r1]);
            },
      );
      // It cannot be started: what the machine has goes on, and it says so.
      final SchedDelegateHello kept = await link(replaces: false).link();
      clients.add(kept.client!);
      expect(started, 1);
      expect(said.join('\n'), contains('cannot be exported'));
      final SchedDelegateHello other = await link(replaces: true).link();
      clients.add(other.client!);
      expect(started, 2);
      final SchedDelegateHello again = await link(replaces: true).link();
      clients.add(again.client!);
      expect(started, 2, reason: 'this one says so');
    });

    test('a shared daemon older than that still takes the jobs, without '
        'the cloud machines it does not know (BUG-6499)', () async {
      // Generation 70 knows Claude's alone, 69 none.
      int generation = 69;
      Set<String> known() => <String>{
        kSchedDelegatePurpose,
        if (generation >= 70) '$kSchedDelegatePurpose$kSchedCloudPurposeSuffix',
      };
      final ServerSocket old = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(old.close);
      final List<Object?> purposes = <Object?>[];
      old.listen((Socket s) {
        final SchedWire w = SchedWire(s);
        w.messages.listen((Map<String, Object?> m) {
          if (m['t'] != 'hello') return;
          purposes.add(m['purpose']);
          w.send(
            known().contains(m['purpose'])
                ? schedMessage('welcome', <String, Object?>{
                    'proto': kSchedProtocol,
                    'generation': generation,
                    'pid': pid,
                    'session': 's1',
                    'hash': 'h',
                    'delegate': kSchedDelegateProtocol,
                  })
                : schedMessage('refuse', <String, Object?>{
                    'proto': kSchedProtocol,
                    'generation': generation,
                    'why': 'newer generation 71: retire this daemon',
                  }),
          );
        });
      });
      Directory('${tmp.path}/sched').createSync(recursive: true);
      File('${tmp.path}/sched/endpoint.json').writeAsStringSync(
        jsonEncode(
          SchedEndpoint(
            port: old.port,
            pid: pid,
            proto: kSchedProtocol,
            generation: 69,
            token: 't',
            hash: 'h',
          ).toJson(),
        ),
      );
      Future<List<Object?>> said() async {
        purposes.clear();
        final SchedDelegateHello hello = await SchedDelegateLink(
          heavyDir: tmp,
          toolDir: null,
          environment: env(),
          distConfig: null,
          cloudProviders: SchedCloudProvider.values.toSet(),
        ).link();
        expect(hello.why, isNull);
        expect(hello.client, isNotNull);
        clients.add(hello.client!);
        return <Object?>[...purposes];
      }

      expect(await said(), <String>[
        'delegate +codex +cloud',
        'delegate +cloud',
        'delegate',
      ]);
      generation = 70;
      expect(await said(), <String>[
        'delegate +codex +cloud',
        'delegate +cloud',
      ]);
    });

    test('no shared daemon: the released one is started first; one that '
        'refuses the delegation leaves the job on this machine, saying '
        'why', () async {
      final _FakeRemote r1 = _FakeRemote('r1', slots: 1)..memTotalMb = 16384;
      await startDaemon(
        stateName: 'sched-dev/p',
        drivesRemotes: false,
        slots: 2,
      );
      Future<SchedClient> client(Future<void> Function() ensure) async {
        final SchedClient own = await schedConnectAt(
          Directory('${tmp.path}/sched-dev/p'),
          purpose: 'test',
        );
        final SchedClient c = SchedClient.privateScope(
          own: own,
          link: SchedDelegateLink(
            heavyDir: tmp,
            toolDir: tmp.path,
            environment: env(),
            distConfig: configPath(),
            released: (String _) =>
                (generation: kSchedGeneration, behaviourHash: 'x'),
            ensureReleased:
                ({
                  required String toolDir,
                  required Directory heavyDir,
                  required Map<String, String> environment,
                  required String? distConfig,
                  void Function(String line)? log,
                }) => ensure(),
          ),
        );
        clients.add(c);
        return c;
      }

      SchedDaemon? shared;
      final SchedClient c = await client(() async {
        shared = await startDaemon(remotes: <SchedRemote>[r1]);
      });
      final List<SchedJobEvent> ev = collect(
        c.submit(jobReq(1, localAllowed: false)),
      );
      await _until(() => r1.running.containsKey(0));
      expect(shared, isNotNull);
      r1.finish(0, exitCode: 0);
      await _until(() => ev.whereType<SchedJobDone>().isNotEmpty);
      await shared!.stop();
      daemons.remove(shared);
      // A shared daemon of the released generation that takes no
      // delegation (as one of generation 38 would): not replaced. It does not
      // say that it is released either, so that code is asked, and leaves it.
      final SchedDaemon old = await startDaemon(drivesRemotes: false);
      int ensured = 0;
      final SchedClient c2 = await client(() async => ensured++);
      final List<SchedJobEvent> here = collect(c2.submit(jobReq(1)));
      await _until(() => here.whereType<SchedRunLocal>().isNotEmpty);
      expect((ensured, old.retiring), (1, false));
      expect(
        here.whereType<SchedNote>().single.text,
        contains('other machines are not used'),
      );
    });
  }

  if (part == SchedDaemonPart.leases) {
    group(
      'other machines take work only from the shared daemon',
      sharedOnlyTests,
    );
  }

  void lifecycleTests() {
    test(
      'holds slot-N.lock for a grant; counts other holders as foreign',
      () async {
        final String? dart = _dartExecutable();
        if (dart == null) {
          markTestSkipped('no dart executable to hold a slot in a child');
          return;
        }
        final SchedDaemon d = await startDaemon(slots: 2, budgetMb: 40000);
        File('${tmp.path}/slot-1.json').writeAsStringSync(
          '{"pid":1,"startedAt":1,"label":"old heavy","cwd":"","capMb":9000}',
        );
        final Process holder = await _hold(
          dart,
          tmp,
          '${tmp.path}/slot-1.lock',
        );
        children.add(holder);
        await _until(() => d.debugWorld().nodes.first.foreignSlots == 1);
        expect(d.debugWorld().nodes.first.foreignBookedMb, 9000);
        // The older tool is journaled for BUG-5648's clean-up condition,
        // once however many scans see it (daemon.log is cut too soon).
        final File journal = File('${tmp.path}/$kSchedTransitionJournal');
        List<Map<String, Object?>> journaled() => <Map<String, Object?>>[
          for (final String l in journal.readAsLinesSync())
            jsonDecode(l) as Map<String, Object?>,
        ];
        expect(journaled(), hasLength(1));
        expect(journaled().single['label'], 'old heavy');
        expect(journaled().single['layer'], 'BUG-5648');
        expect(journaled().single['slot'], 1);
        final SchedClient c = await connect();
        final SchedLease l = await c.lease(leaseReq('a'));
        expect(l.slot, 0);
        expect(await _probe(dart, tmp, '${tmp.path}/slot-0.lock'), 'held');
        final Map<String, Object?> info =
            jsonDecode(File('${tmp.path}/slot-0.json').readAsStringSync())
                as Map<String, Object?>;
        expect(info['capMb'], 1000);
        expect(info['kind'], 'test');
        await l.release();
        await _until(() => d.debugWorld().running.isEmpty);
        expect(await _probe(dart, tmp, '${tmp.path}/slot-0.lock'), 'free');
        expect(
          journaled(),
          hasLength(1),
          reason: "the daemon's own slot is no older tool; the old one once",
        );
        holder.stdin.close();
        await holder.exitCode;
        children.remove(holder);
        await _until(() => d.debugWorld().nodes.first.foreignSlots == 0);
      },
    );

    test('light lanes an older tool holds are taken for the policy too: an '
        'analyze then takes a regular slot (2026-11-30: only the wait '
        'reason counted them)', () async {
      final String? dart = _dartExecutable();
      if (dart == null) {
        markTestSkipped('no dart executable to hold a slot in a child');
        return;
      }
      final SchedDaemon d = await startDaemon(
        slots: 2,
        budgetMb: 40000,
        place: schedPlace,
      );
      for (final int lane in <int>[kLightSlotBase, kLightSlotBase + 1]) {
        final Process holder = await _hold(
          dart,
          tmp,
          '${tmp.path}/slot-$lane.lock',
        );
        children.add(holder);
      }
      await _until(() => d.debugWorld().nodes.first.foreignLanes.length == 2);
      expect(d.debugWorld().nodes.first.foreignSlots, 0);
      final SchedClient c = await connect();
      final SchedLease l = await c.lease(
        SchedLeaseRequest(
          compile: heavyCompileForKind(HeavyKind.analyze),
          kind: HeavyKind.analyze,
          label: 'analyze',
          cwd: tmp.path,
          worktreeRoot: null,
          bookMb: 1000,
          capMb: 1000,
          light: true,
          worktreeExclusive: false,
        ),
      );
      expect(l.slot, lessThan(kLightSlotBase));
      await l.release();
    });

    test('a local slot is taken against what older tools hold now, not the '
        'last scan: one that took memory since does not let a grant past '
        'the budget', () async {
      final String? dart = _dartExecutable();
      if (dart == null) {
        markTestSkipped('no dart executable to hold a slot in a child');
        return;
      }
      // The periodic scan never runs during the test: only the scan at
      // the slot's taking can see the holder.
      final SchedDaemon d = await startDaemon(
        slots: 2,
        budgetMb: 40000,
        place: schedPlace,
        scanEvery: const Duration(hours: 1),
      );
      final SchedClient c = await connect();
      final SchedLease first = await c.lease(leaseReq('first'));
      File('${tmp.path}/slot-1.json').writeAsStringSync(
        '{"pid":1,"startedAt":1,"label":"old heavy","cwd":"","capMb":38000}',
      );
      final Process holder = await _hold(dart, tmp, '${tmp.path}/slot-1.lock');
      children.add(holder);
      expect(d.debugWorld().nodes.first.foreignBookedMb, 0, reason: 'stale');
      await first.release();
      final Future<SchedLease> second = c.lease(
        leaseReq('second', bookMb: 3000),
      );
      await _until(() => d.debugWorld().nodes.first.foreignBookedMb == 38000);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(
        d.debugWorld().running,
        isEmpty,
        reason: '38000 + 3000 > 40000 with the holder seen at the taking',
      );
      holder.stdin.close();
      await holder.exitCode;
      children.remove(holder);
      // Seen gone at the next taking attempt (a round comes with the
      // release of nothing; nudge one with another request).
      final SchedLease third = await c.lease(leaseReq('third', bookMb: 100));
      final SchedLease got = await second.timeout(const Duration(seconds: 20));
      await got.release();
      await third.release();
    });

    test('a client older than the oldest served generation is refused at '
        'hello, told to merge develop', () async {
      await startDaemon();
      final SchedEndpoint ep = SchedEndpoint.read(
        Directory('${tmp.path}/sched'),
      )!;
      Future<Map<String, Object?>> hello(int generation) async {
        final SchedWire w = SchedWire(
          await Socket.connect(InternetAddress.loopbackIPv4, ep.port),
        );
        w.send(
          schedMessage('hello', <String, Object?>{
            'proto': kSchedProtocol,
            'generation': generation,
            'token': ep.token,
            'pid': pid,
            'purpose': 'test',
          }),
        );
        final Map<String, Object?> first = await w.messages.first;
        await w.close();
        return first;
      }

      final Map<String, Object?> old = await hello(
        kSchedOldestClientGeneration - 1,
      );
      expect(old['t'], 'refuse');
      expect(old['why'], contains('merge origin/develop'));
      expect(
        (await hello(kSchedOldestClientGeneration))['t'],
        'welcome',
        reason: 'the floor itself is served',
      );
      expect(kSchedOldestClientGeneration, lessThanOrEqualTo(kSchedGeneration));
    });

    test('a released scheduler makes room for released code only; one that '
        'is not, and a private one, as ever (BUG-6971)', () async {
      Future<String> ask(
        String state,
        int generation, {
        String purpose = kSchedRetire,
      }) async {
        final SchedEndpoint ep = SchedEndpoint.read(
          Directory('${tmp.path}/$state'),
        )!;
        final SchedWire w = SchedWire(
          await Socket.connect(InternetAddress.loopbackIPv4, ep.port),
        );
        w.send(
          schedMessage('hello', <String, Object?>{
            'proto': kSchedProtocol,
            'generation': generation,
            'token': ep.token,
            'pid': pid,
            'purpose': purpose,
          }),
        );
        final Map<String, Object?> m = await w.messages.first;
        await w.close();
        return m['t'] == 'retiring' ? 'retiring' : '${m['why']}';
      }

      final SchedDaemon d = await startDaemon();
      expect(
        SchedEndpoint.read(Directory('${tmp.path}/sched'))!.released,
        isTrue,
      );
      expect(
        await ask('sched', kSchedGeneration + 1),
        allOf(contains('is not released'), contains(kSchedScopeEnv)),
      );
      expect(
        await ask('sched', kSchedGeneration - 1, purpose: kSchedRetireReleased),
        contains('needs generation'),
      );
      expect(d.retiring, isFalse);
      // Still serves.
      final SchedClient c = await connect();
      final SchedLease l = await c.lease(leaseReq('a'));
      await l.release();
      expect(
        await ask('sched', kSchedGeneration + 1, purpose: kSchedRetireReleased),
        'retiring',
      );
      expect(d.retiring, isTrue);

      final SchedDaemon branch = await startDaemon(
        stateName: 'branch',
        released: false,
      );
      expect(await ask('branch', kSchedGeneration + 1), 'retiring');
      expect(branch.retiring, isTrue);
      await startDaemon(stateName: 'sched-dev/p', drivesRemotes: false);
      expect(
        SchedEndpoint.read(Directory('${tmp.path}/sched-dev/p'))!.released,
        isFalse,
        reason: 'the machine\'s is the shared one alone',
      );
      expect(await ask('sched-dev/p', kSchedGeneration + 1), 'retiring');
    });

    test('`sched stop` retires the scheduler of its own checkout', () async {
      final SchedDaemon d = await startDaemon();
      expect(await schedRetireExisting(environment: env()), pid);
      expect(d.retiring, isTrue);
    });

    test('retire hands over: endpoint and daemon.lock go, slots stay '
        'foreign until released', () async {
      final SchedDaemon d1 = await startDaemon(slots: 2);
      final SchedClient a = await connect();
      final SchedLease la = await a.lease(leaseReq('a'));
      final SchedEndpoint ep = SchedEndpoint.read(
        Directory('${tmp.path}/sched'),
      )!;
      final Socket s = await Socket.connect(
        InternetAddress.loopbackIPv4,
        ep.port,
      );
      final SchedWire w = SchedWire(s);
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
      expect(d1.retiring, isTrue);
      expect(File('${tmp.path}/sched/endpoint.json').existsSync(), isFalse);
      final SchedDaemon d2 = await startDaemon(slots: 2);
      await _until(() => d2.debugWorld().nodes.first.foreignSlots == 1);
      final SchedClient b = await connect();
      final SchedLease lb = await b.lease(leaseReq('b'));
      expect(lb.slot, isNot(la.slot));
      await la.release();
      await d1.done.timeout(const Duration(seconds: 10));
      await _until(() => d2.debugWorld().nodes.first.foreignSlots == 0);
      await lb.release();
    });

    /// As a newer released scheduler's client does.
    Future<void> replace(SchedDaemon d) async {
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

    /// What an entry makes of a job: the code of its end, 0 once it ran here.
    Future<int> runs(SchedClient c, SchedJobRequest r) async {
      final SchedJobHandle h = c.submit(r);
      await for (final SchedJobEvent e in h.events) {
        if (e is SchedJobEnded) return kSchedUnavailableExit;
        if (e is SchedRunLocal && h.localBegan(e.task)) {
          h.localDone(e.task, exitCode: 0, ran: Duration.zero);
        }
        if (e is SchedJobDone) {
          h.cancel();
          return 0;
        }
      }
      return kSchedUnavailableExit;
    }

    // 2026-12-31: a scheduler that had been replaced went on with its own queue
    // for 40 minutes, next to the new one's.
    test('what nothing of has begun goes on to the next scheduler, however '
        'often, and keeps its place; what has begun and what an older client '
        'asked for stay', () async {
      final SchedDaemon d1 = await startDaemon();
      final SchedClient a = await connect();
      final SchedLease la = await a.lease(leaseReq('a'));
      // An older client says no `sinceMs`: it would ask again once only.
      final SchedClient b = await connect();
      final Future<int> old = runs(b, jobReq(1));
      SchedDaemon d = d1;
      int dials = 0;
      Future<SchedClient> dial() async {
        dials++;
        // As a client starts one where there is none.
        await _until(() => !d.retiring, what: 'a scheduler');
        return connect();
      }

      final SchedEntry jobs = await SchedEntry.open('job', connect: dial);
      final SchedEntry leases = await SchedEntry.open('lease', connect: dial);
      int bodies = 0;
      final Future<int> job = jobs.runJob((SchedClient c) {
        bodies++;
        return runs(c, jobReq(1));
      });
      final Future<SchedLease> lease = leases.lease(leaseReq('l'));
      // With the one that runs.
      await _until(() => d1.debugWorld().jobs.length == 4, what: 'all asked');
      final Set<int> since = <int>{
        for (final SchedJob j in d1.debugWorld().jobs) j.submittedUs,
      };
      // The last has room for them.
      for (final int slots in <int>[1, 3]) {
        await replace(d);
        d = await startDaemon(slots: slots);
        if (slots > 1) break;
        await _until(
          () => d.debugWorld().jobs.length == 2,
          what: 'both with the next one',
        );
        expect(
          since,
          containsAll(<int>[
            for (final SchedJob j in d.debugWorld().jobs) j.submittedUs,
          ]),
        );
        expect(d1.debugWorld().jobs, hasLength(2), reason: 'the older one\'s');
      }
      expect(await job.timeout(const Duration(seconds: 20)), 0);
      final SchedLease got = await lease.timeout(const Duration(seconds: 20));
      // The job's goes on in the one that asked; nobody starts over.
      expect((bodies, dials), (1, 6));
      await got.release();
      // The older client's is run by the scheduler it asked.
      expect(d1.debugWorld().jobs, hasLength(2));
      await la.release();
      expect(await old.timeout(const Duration(seconds: 20)), 0);
      await d1.done.timeout(const Duration(seconds: 10));
    });

    test('a batch elsewhere ends under a scheduler that is being replaced: the '
        'rest of its job is given back with the machines it failed on, and '
        'the next one keeps it off them', () async {
      final _FakeRemote r1 = _FakeRemote('r1')..memTotalMb = 16384;
      final SchedDaemon d1 = await startDaemon(remotes: <SchedRemote>[r1]);
      Future<(SchedWire, StreamIterator<Map<String, Object?>>)>
      session() async {
        final SchedEndpoint ep = SchedEndpoint.read(
          Directory('${tmp.path}/sched'),
        )!;
        final SchedWire w = SchedWire(
          await Socket.connect(InternetAddress.loopbackIPv4, ep.port),
        );
        addTearDown(w.close);
        final StreamIterator<Map<String, Object?>> in_ =
            StreamIterator<Map<String, Object?>>(w.messages);
        // A delegate may be of any generation, also one without its number yet.
        w.send(
          schedMessage('hello', <String, Object?>{
            'proto': kSchedProtocol,
            'generation': kSchedPartialHandOver,
            'token': ep.token,
            'pid': pid,
            'purpose': kSchedDelegatePurpose,
            'delegate': kSchedDelegateProtocol,
          }),
        );
        expect(await in_.moveNext(), isTrue);
        expect(in_.current['t'], 'welcome');
        return (w, in_);
      }

      final (SchedWire w, StreamIterator<Map<String, Object?>> said) =
          await session();
      final SchedJobRequest asked = jobReq(
        2,
        localAllowed: false,
        maxRun: const Duration(minutes: 30),
      );
      w.send(schedSubmitOf('j1', asked, since: DateTime.now()).toJson());
      await _until(() => r1.running.isNotEmpty, what: 'the batch on r1');
      w.send(
        schedMessage('more', <String, Object?>{
          'id': 'j1',
          'seq': 1,
          'units': const <Object?>[],
          'avoid': <String, String>{'1': 'r2'},
        }),
      );
      await _until(
        () => d1.debugWorld().jobs.single.avoid.containsKey('r2'),
        what: 'r2 avoided',
      );
      await replace(d1);
      final _FakeRemote now1 = _FakeRemote('r1')..memTotalMb = 16384;
      final _FakeRemote now2 = _FakeRemote('r2')..memTotalMb = 16384;
      final SchedDaemon d2 = await startDaemon(
        remotes: <SchedRemote>[now1, now2],
      );
      r1.running
          .remove(0)!
          .complete(
            const SchedRemoteResult(
              exitCode: -1,
              ran: Duration.zero,
              infra: 'the session ended',
              infraKind: SchedRemoteFailureKind.other,
            ),
          );
      Map<String, Object?> end;
      do {
        expect(await said.moveNext(), isTrue);
        end = said.current;
      } while (end['t'] != 'failed');
      expect(r1.runCount, 1, reason: 'nothing more starts there');
      expect((end['retiring'], end['seq']), (true, 1));
      expect(end['left'], unorderedEquals(<int>[0, 1]));
      final SchedSoFar soFar = SchedSoFar.of(end['soFar'])!;
      expect(soFar.begun, isNotNull);
      expect(soFar.avoid[1]!.keys, contains('r2'));
      expect(
        soFar.avoid.values.expand((Map<String, String> on) => on.keys),
        contains('r1'),
      );
      // The next scheduler has it from there.
      final (SchedWire w2, _) = await session();
      w2.send(
        schedSubmitOf(
          'j1',
          schedHandedOn(
            asked,
            SchedFailed(
              '${end['why']}',
              retiring: true,
              left: schedIntList(end['left']),
              heard: 1,
              soFar: soFar,
            ),
            units: <int, SchedUnit>{
              for (final SchedUnit u in asked.units) u.id: u,
            },
            waitMax: null,
          ),
          since: DateTime.now(),
        ).toJson(),
      );
      await _until(() => d2.debugWorld().jobs.isNotEmpty, what: 'the rest');
      final Map<String, Set<int>> avoid = d2.debugWorld().jobs.single.avoid;
      for (final MapEntry<int, Map<String, String>> e in soFar.avoid.entries) {
        for (final String node in e.value.keys) {
          expect(avoid[node], contains(e.key));
        }
      }
    });

    test('a scheduler of before that: it takes what says since when it is '
        'wanted, and that it does not take more for being replaced is no '
        'failure, twice either', () async {
      final ServerSocket old = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(old.close);
      final List<Map<String, Object?>> asked = <Map<String, Object?>>[];
      old.listen((Socket s) {
        final SchedWire w = SchedWire(s);
        w.messages.listen((Map<String, Object?> m) {
          if (m['t'] == 'hello') {
            w.send(
              schedMessage('welcome', <String, Object?>{
                'proto': kSchedProtocol,
                'generation': 103,
                'pid': pid,
                'session': 's1',
                'hash': 'h',
                'delegate': kSchedDelegateProtocol,
              }),
            );
          } else if (m['t'] == 'submit') {
            asked.add(m);
            w.send(
              schedMessage('failed', <String, Object?>{
                'id': m['id'],
                'why': 'the scheduler is retiring',
                'retiring': true,
              }),
            );
          }
        });
      });
      await startDaemon(stateName: 'sched-dev/p', drivesRemotes: false);
      Directory('${tmp.path}/sched').createSync(recursive: true);
      File('${tmp.path}/sched/endpoint.json').writeAsStringSync(
        jsonEncode(
          SchedEndpoint(
            port: old.port,
            pid: pid,
            proto: kSchedProtocol,
            generation: 103,
            token: 't',
            hash: 'h',
          ).toJson(),
        ),
      );
      final _FakeRemote r1 = _FakeRemote('r1')
        ..memTotalMb = 16384
        ..autoFinish = true;
      int dials = 0;
      final SchedEntry e = await SchedEntry.open(
        'job',
        connect: () async {
          if (++dials == 3) {
            await startDaemon(remotes: <SchedRemote>[r1]);
          }
          final SchedClient c = SchedClient.privateScope(
            own: await schedConnectAt(
              Directory('${tmp.path}/sched-dev/p'),
              purpose: 'test',
            ),
            link: SchedDelegateLink(
              heavyDir: tmp,
              toolDir: null,
              environment: env(),
              distConfig: null,
            ),
          );
          clients.add(c);
          return c;
        },
      );
      final int code = await e
          .runJob((SchedClient c) => runs(c, jobReq(1, localAllowed: false)))
          .timeout(const Duration(seconds: 30));
      expect((code, dials, r1.runCount), (0, 3, 1));
      expect(asked, hasLength(2));
      expect(asked.first['sinceMs'], isA<int>());
      expect(asked.last['sinceMs'], asked.first['sinceMs']);
    });

    test('only one daemon holds daemon.lock (in process and across '
        'processes)', () async {
      await startDaemon();
      await expectLater(
        SchedDaemon(
          stateDir: Directory('${tmp.path}/sched'),
          environment: env(),
          place: _GreedyPolicy().call,
          remotes: (String _) => const <SchedRemoteEntry>[],
          localSlots: 1,
        ).start(),
        throwsA(isA<SchedDaemonLocked>()),
      );
      final String? dart = _dartExecutable();
      if (dart == null) return;
      final Directory other = Directory('${tmp.path}/other/sched')
        ..createSync(recursive: true);
      final Process holder = await _hold(
        dart,
        tmp,
        '${other.path}/daemon.lock',
      );
      children.add(holder);
      await expectLater(
        SchedDaemon(
          stateDir: other,
          environment: env(),
          place: _GreedyPolicy().call,
          remotes: (String _) => const <SchedRemoteEntry>[],
          localSlots: 1,
        ).start(),
        throwsA(isA<SchedDaemonLocked>()),
      );
    });

    test('off mode runs everything here at once', () async {
      final SchedClient c = await connect(<String, String>{
        'FUSHI_HEAVY_DIR': tmp.path,
        'FUSHI_HEAVY': 'off',
      });
      expect(c.off, 'FUSHI_HEAVY=off');
      final SchedLease l = await c.lease(leaseReq('a'));
      expect(l.slot, isNull);
      expect(l.skipReason, 'FUSHI_HEAVY=off');
      final SchedJobHandle h = c.submit(jobReq(3));
      final List<SchedJobEvent> ev = collect(h);
      await _until(() => ev.isNotEmpty);
      final SchedRunLocal run = ev.single as SchedRunLocal;
      expect(run.units, <int>[0, 1, 2]);
      h.localDone(run.task, exitCode: 0);
      await _until(() => ev.length == 2);
      expect(ev.last, isA<SchedJobDone>());
    });
  }

  if (part == SchedDaemonPart.jobs) {
    group('transition layer and lifecycle', lifecycleTests);
  }

  if (part == SchedDaemonPart.leases) {
    test(
      'real launch: compiled, detached, outlives its client, stops',
      () async {
        final String? dart = _dartExecutable();
        if (dart == null) {
          markTestSkipped('no dart executable');
          return;
        }
        final Map<String, String> childEnv =
            Map<String, String>.of(Platform.environment)
              ..remove(kHeavyLeaseEnv)
              ..remove('CI')
              ..remove('FUSHI_HEAVY')
              ..[kSchedScopeEnv] = kSchedScopeTest
              ..['FUSHI_HEAVY_DIR'] = tmp.path
              ..['FUSHI_DIST_CONFIG'] = '${tmp.path}/none.json';
        final ProcessResult ensure = await Process.run(
          dart,
          <String>['tool/sched.dart', 'ensure'],
          environment: childEnv,
          includeParentEnvironment: false,
        );
        expect(
          ensure.exitCode,
          0,
          reason: '${ensure.stdout}\n${ensure.stderr}',
        );
        final SchedEndpoint ep = SchedEndpoint.read(
          Directory('${tmp.path}/sched'),
        )!;
        expect('${ensure.stdout}', contains('scheduler pid ${ep.pid}'));
        expect(ep.pid, isNot(pid));
        // The client process is gone; the daemon still answers.
        expect(await schedEndpointAnswers(ep), isTrue);
        expect(
          Directory('${tmp.path}/sched/bin').listSync().whereType<File>().where(
            (File f) => f.path.endsWith('.dill'),
          ),
          hasLength(1),
        );
        // Its resources are bundled next to the kernel (it runs outside every
        // checkout and reads none of their files).
        expect(
          Directory('${tmp.path}/sched/bin')
              .listSync()
              .whereType<Directory>()
              .where((Directory d) => d.path.endsWith('.res')),
          hasLength(1),
        );
        final SchedClient? c = await schedConnectExisting(
          purpose: 'test',
          environment: <String, String>{
            'FUSHI_HEAVY_DIR': tmp.path,
            kSchedScopeEnv: kSchedScopeTest,
          },
        );
        expect(c, isNotNull);
        final List<String> lines = (await c!.status()).lines;
        await c.close();
        // ignore: avoid_print
        print('daemon status: ${lines.join(' | ')}');
        expect(lines.first, contains('in a job: no'));
        final ProcessResult stop = await Process.run(
          dart,
          <String>['tool/sched.dart', 'stop'],
          environment: childEnv,
          includeParentEnvironment: false,
        );
        expect('${stop.stdout}', contains('stopped'), reason: '${stop.stderr}');
        expect(await schedEndpointAnswers(ep), isFalse);
        expect(File('${tmp.path}/sched/endpoint.json').existsSync(), isFalse);
      },
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}

Duration? _noEta(
  SchedWorld world,
  String jobId, {
  SchedWorldExtras extras = const SchedWorldExtras(),
}) => null;

/// Until [cond] holds: as long as the test may take, or [timeout] where that is
/// what is tested. Not ten seconds of a clock: a machine that runs other suites
/// beside this one took longer.
Future<void> _until(
  bool Function() cond, {
  Duration? timeout,
  String what = 'condition',
}) async {
  final Stopwatch sw = Stopwatch()..start();
  while (!cond()) {
    if (timeout != null && sw.elapsed > timeout) {
      fail('$what not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// A plain placement policy for these tests: oldest job first, one unit
/// per batch, first eligible node with a free slot (remote first when
/// [remoteFirst]).
class _GreedyPolicy {
  _GreedyPolicy({this.remoteFirst = false});
  final bool remoteFirst;

  List<SchedPlacement> call(
    SchedWorld w, {
    SchedWorldExtras extras = const SchedWorldExtras(),
  }) {
    final Map<String, Set<int>> busy = <String, Set<int>>{};
    final Map<String, int> booked = <String, int>{};
    for (final SchedRunning r in w.running) {
      (busy[r.node] ??= <int>{}).add(r.slot);
      booked[r.node] = (booked[r.node] ?? 0) + r.memMb;
    }
    // Slots someone else holds are taken like this scheduler's own.
    for (final SchedNode n in w.nodes) {
      (busy[n.name] ??= <int>{}).addAll(n.busySlots);
    }
    final List<SchedNode> nodes = <SchedNode>[
      ...w.nodes.where((SchedNode n) => remoteFirst != n.local),
      ...w.nodes.where((SchedNode n) => remoteFirst == n.local),
    ];
    final List<SchedPlacement> out = <SchedPlacement>[];
    final List<SchedJob> jobs = List<SchedJob>.of(
      w.jobs,
    )..sort((SchedJob a, SchedJob b) => a.submittedUs.compareTo(b.submittedUs));
    for (final SchedJob j in jobs) {
      for (final SchedUnit u in j.pending) {
        for (final SchedNode n in nodes) {
          if (!n.healthy) continue;
          if (j.nodes != null && !j.nodes!.contains(n.name)) continue;
          if (n.local ? !j.localAllowed : !j.remoteAllowed) continue;
          if (j.avoid[n.name]?.contains(u.id) ?? false) continue;
          if (!n.capabilities.containsAll(u.capabilities)) continue;
          if (j.prepareKey != null && n.cannotPrepare.contains(j.prepareKey)) {
            continue;
          }
          if (!n.local && n.flutterVersion == null) continue;
          // Its worker just found the machine short (sched_policy _nodeBar).
          if (j.memShortWhy.containsKey(n.name)) continue;
          final Set<int> used = busy[n.name] ??= <int>{};
          final int taken =
              used.where((int s) => s < kLightSlotBase).length +
              (n.local ? n.foreignSlots : 0);
          if (taken >= n.slots) continue;
          final int mem = j.memMb;
          final int? budget = n.memBudgetMb;
          if (budget != null &&
              (used.isNotEmpty || n.foreignSlots > 0) &&
              (booked[n.name] ?? 0) + n.foreignBookedMb + mem > budget) {
            continue;
          }
          int slot = 0;
          while (used.contains(slot)) {
            slot++;
          }
          used.add(slot);
          booked[n.name] = (booked[n.name] ?? 0) + mem;
          out.add(
            SchedPlacement(
              job: j.id,
              node: n.name,
              slot: slot,
              units: <int>[u.id],
              memMb: mem,
              estMs: u.weightMs,
            ),
          );
          break;
        }
      }
    }
    return out
        .where(
          (SchedPlacement p) =>
              out.indexWhere(
                (SchedPlacement q) =>
                    q.job == p.job && q.units.first == p.units.first,
              ) ==
              out.indexOf(p),
        )
        .toList();
  }
}

/// [r] as a config entry that says [spec] of it.
SchedRemoteEntry _entry(SchedRemote r, {String spec = ''}) =>
    SchedRemoteEntry(name: r.name, spec: spec, make: () => r);

/// Real CloudLink and CloudSchedRemote, with only mailbox I/O in memory.
class _HeartbeatBox extends CloudBox {
  _HeartbeatBox(Directory tmp)
    : super(repo: '${tmp.path}/mailbox', remote: 'origin', scratch: tmp);

  late CloudOut _heartbeat;

  void say(String boot, String exes) {
    _heartbeat = CloudOut(
      boot: boot,
      beat: 1,
      atMs: DateTime.now().millisecondsSinceEpoch,
      hello: <String, String>{'flutter': '3.50.0', 'exes': exes},
    );
  }

  @override
  Future<Map<String, String>> tips() async => <String, String>{
    cloudBranch(1, CloudLeg.outbox): _heartbeat.boot,
  };

  @override
  Future<Map<String, String>> fetch(String branch) async => <String, String>{
    kCloudStateFile: _heartbeat.boot,
  };

  @override
  Future<String> read(String blob) async => _heartbeat.encode();
}

class _FakeCloud extends _FakeRemote implements SchedWakeable {
  _FakeCloud(super.name) : super(platform: DistPlatform.linux);

  @override
  Set<String> capabilities = const <String>{};

  @override
  HeavyBudgetShare get memBudgetShare => (num: 9, den: 10);

  @override
  bool get coming => away && asked > 0 && missed == null;

  @override
  bool sparing = false;

  @override
  bool get there => !away;

  // As CloudSchedRemote has them, by [clock]: refused or late, it is left
  // alone for a while; up, it still counts as arriving for a while.
  bool _within(DateTime? at, Duration d) =>
      at != null && clock().difference(at) < d;
  DateTime? get _lastAsk => asks.isEmpty ? null : asks.last;

  @override
  bool get askable => away && !_within(_lastAsk, kSchedCloudWakePatience);

  /// It was asked for and did not come.
  @override
  SchedCloudMissed? get missed => !away
      ? null
      : _missed ??
            (_lastAsk == null || _within(_lastAsk, kSchedCloudArrival)
                ? null
                : (
                    atMs: _lastAsk!.millisecondsSinceEpoch,
                    why: 'asked for, and it did not come',
                    kind: SchedCloudMiss.passes,
                  ));
  SchedCloudMissed? _missed;

  /// When it was first seen up, and how often [arriving] was asked.
  DateTime? _seen;
  int arrivingReads = 0;

  DateTime Function() clock = DateTime.now;

  /// Set: every ask is refused with it at once.
  String? refuses;

  /// When it was asked for, by [clock].
  final List<DateTime> asks = <DateTime>[];

  void neverCame([String why = 'the trigger answered 401']) => _missed = (
    atMs: clock().millisecondsSinceEpoch,
    why: why,
    kind: SchedCloudMiss.passes,
  );

  /// Times it was told that work for it is there.
  int expected = 0;

  @override
  void expect() => expected++;

  /// Not there until it is asked for, and then on its way.
  bool away = false;
  int asked = 0;

  @override
  Duration start = kSchedCloudStart;

  @override
  Duration? get arriving {
    arrivingReads++;
    if (!away) return _within(_seen, kSchedCloudArrival) ? Duration.zero : null;
    if (_missed != null || !_within(_lastAsk, kSchedCloudArrival)) return null;
    // Over the usual time and not late yet: any moment now.
    return _within(_lastAsk, start) ? start : Duration.zero;
  }

  @override
  Duration? get lateIn {
    if (!away || _missed != null || _lastAsk == null) return null;
    final int left =
        kSchedCloudArrival.inMilliseconds -
        clock().difference(_lastAsk!).inMilliseconds;
    return left > 0 ? Duration(milliseconds: left) : null;
  }

  @override
  void wanted(Duration waiting, {required void Function(String line) log}) {
    asked++;
    asks.add(clock());
    _missed = null;
    _seen = null;
    // The answer takes its time: until then it is on its way.
    if (refuses case final String why) {
      Timer(const Duration(milliseconds: 20), () {
        neverCame(why);
        log(why);
      });
    }
  }

  @override
  Future<SchedProbe> probe({bool executables = false}) async {
    if (away) return const SchedProbe(reachable: false, why: 'not there');
    _seen ??= clock();
    return super.probe(executables: executables);
  }
}

class _PushRemote extends _FakeRemote implements SchedPushes {
  _PushRemote(super.name);

  @override
  void Function({required bool stalled})? onPushed;
}

class _FakeRemote implements SchedRemote {
  _FakeRemote(this.name, {this.platform = DistPlatform.macos, this.slots = 1});

  @override
  final String name;
  @override
  String get address => 'fake:$name';

  /// SchedRemote.ownWhy: this daemon's own reason not to use it.
  @override
  String? ownWhy;
  @override
  final DistPlatform platform;
  @override
  Set<String> get capabilities => const <String>{};
  @override
  final int slots;
  @override
  int? get concurrency => null;
  @override
  bool get runsItests => false;

  /// Each ready() takes the next entry: a failure to throw (none left: ok).
  final List<SchedRemoteFailure> readyScript = <SchedRemoteFailure>[];

  /// Set: every run() comes back at once with this infra failure.
  String? autoInfra;

  /// Asked when [readyScript] is empty: a failure for this ready(), or null.
  SchedRemoteFailure? Function()? readyFault;

  /// Set: ready() throws it once [readyTakes] is over.
  Object? readyThrows;

  /// Asked when [autoInfra] is null: an infra failure for this run(), or
  /// null for a verdict.
  String? Function()? runFault;

  /// Each entry: the next run never starts -- its lock went to another run
  /// between batches (SchedRemoteResult.infraKind busy).
  final List<String> notStarted = <String>[];

  /// Each entry: the next run() comes back at once with this result (a
  /// test batch that ran no test, BUG-6029).
  final List<SchedRemoteResult> scripted = <SchedRemoteResult>[];

  /// run() comes back at once with exit 0 instead of waiting for finish().
  bool autoFinish = false;

  /// Set: probe() waits for it.
  Completer<void>? probeGate;
  int probes = 0;
  int runCount = 0;
  final List<int> kills = <int>[];
  final List<int> releases = <int>[];

  /// The memory argument of every run().
  final List<SchedRemoteMemory?> memoryAsked = <SchedRemoteMemory?>[];

  /// How many units every run() was given.
  final List<int> batchSizes = <int>[];

  @override
  bool dedicatedMemory = false;
  @override
  HeavyBudgetShare memBudgetShare = kHeavyBudgetShare;

  @override
  bool standby = false;

  /// Set: the next run() comes back at once as the worker refusing it for
  /// the machine's memory (then cleared).
  DistMemShort? shortOnce;

  /// Set: every run() comes back so (after [shortOnce]).
  DistMemShort? shortAlways;

  /// What probe() reports.
  String flutterVersion = '3.50.0';
  int? memTotalMb;

  /// What probe() reports as `mem_idle_mb` (SchedProbe.memIdleMb).
  int? memIdleMb;

  /// What it reports as `load_milli` (SchedProbe.loadMilli).
  int? loadMilli;

  /// What probe(executables: true) reports (null: the node cannot say).
  Set<String>? exes;

  /// The executables argument of every probe().
  final List<bool> exeAsks = <bool>[];

  /// What probe() says of its installed worker files (a shim's hello).
  SchedWorkerScripts? scripts;

  /// updateScripts() calls; each sets [scripts] to [scriptsAfterUpdate]
  /// when that is non-null.
  int updateAsks = 0;
  SchedWorkerScripts? scriptsAfterUpdate;

  /// Snapshots prefetch() was asked for; a prefetch takes slot 0's lock.
  final List<String> prefetched = <String>[];
  final Set<int> held = <int>{};
  final Map<int, Completer<SchedRemoteResult>> running =
      <int, Completer<SchedRemoteResult>>{};

  /// What every run() prints besides its start.
  final List<String> says = <String>[];

  void finish(
    int slot, {
    required int exitCode,
    Duration ran = const Duration(milliseconds: 50),
    int? peakMb,
    String? peakNone,
    ({int capMb, int seenMb})? overCap,
    int? oomKills,
    int? killedExit,
    String? tmpGone,
    String? transcript,
    int? memRoomMb,
  }) {
    running
        .remove(slot)!
        .complete(
          SchedRemoteResult(
            exitCode: exitCode,
            ran: ran,
            peakMb: peakMb,
            peakNone: peakNone,
            memRoomMb: memRoomMb,
            overCap: overCap,
            oomKills: oomKills,
            killedExit: killedExit,
            tmpGone: tmpGone,
            transcript: transcript,
          ),
        );
  }

  /// What warmCommit() says, call by call (null: never warm).
  String? Function(int slot)? warmOf;

  /// What every ready() was for.
  final List<String> readies = <String>[];

  /// What the last one was ready with.
  String? readied;

  /// How long ready() is at it.
  Duration? readyTakes;

  @override
  String? warmCommit(int slot) => warmOf?.call(slot);

  @override
  Future<SchedProbe> probe({bool executables = false}) async {
    probes++;
    exeAsks.add(executables);
    final Completer<void>? gate = probeGate;
    if (gate != null) await gate.future;
    return SchedProbe(
      reachable: true,
      flutterVersion: flutterVersion,
      memTotalMb: memTotalMb,
      memIdleMb: memIdleMb,
      loadMilli: loadMilli,
      executables: executables ? exes : null,
      scripts: scripts,
    );
  }

  @override
  Future<String> updateScripts() async {
    updateAsks++;
    if (scriptsAfterUpdate != null) scripts = scriptsAfterUpdate;
    return 'updated';
  }

  @override
  Future<void> ready(
    int slot,
    SchedSnapshot snapshot, {
    required void Function(String line) log,
  }) async {
    if (readyScript.isNotEmpty) throw readyScript.removeAt(0);
    final SchedRemoteFailure? fault = readyFault?.call();
    if (fault != null) throw fault;
    if (readyThrows case final Object thrown) {
      readies.add(snapshot.commit);
      if (readyTakes case final Duration d) await Future<void>.delayed(d);
      Error.throwWithStackTrace(thrown, StackTrace.current);
    }
    readies.add(snapshot.commit);
    if (readyTakes case final Duration d) await Future<void>.delayed(d);
    readied = snapshot.commit;
    held.add(slot);
    log('ready');
  }

  @override
  Future<void> prefetch(
    SchedSnapshot snapshot, {
    required void Function(String line) log,
    bool Function()? wanted,
  }) async {
    prefetched.add(snapshot.commit);
    held.add(0);
  }

  @override
  Set<int> get heldSlots => <int>{...held};

  @override
  Future<SchedRemoteResult> run(
    int slot,
    SchedWork work,
    List<String> units, {
    required Duration timeout,
    required void Function(String line) onLine,
    required void Function(String line) log,
    SchedRemoteMemory? memory,
  }) {
    runCount++;
    memoryAsked.add(memory);
    batchSizes.add(units.length);
    final DistMemShort? short = shortOnce ?? shortAlways;
    if (short != null) {
      shortOnce = null;
      return Future<SchedRemoteResult>.value(
        SchedRemoteResult(
          exitCode: 1,
          ran: Duration.zero,
          infra: 'short of memory',
          memShort: short,
        ),
      );
    }
    if (scripted.isNotEmpty) {
      return Future<SchedRemoteResult>.value(scripted.removeAt(0));
    }
    if (notStarted.isNotEmpty) {
      return Future<SchedRemoteResult>.value(
        SchedRemoteResult(
          exitCode: 1,
          ran: Duration.zero,
          infra: notStarted.removeAt(0),
          infraKind: SchedRemoteFailureKind.busy,
        ),
      );
    }
    final String? infra = autoInfra ?? runFault?.call();
    if (infra != null) {
      says.forEach(onLine);
      return Future<SchedRemoteResult>.value(
        SchedRemoteResult(exitCode: -1, ran: Duration.zero, infra: infra),
      );
    }
    if (autoFinish) {
      return Future<SchedRemoteResult>.value(
        const SchedRemoteResult(exitCode: 0, ran: Duration(milliseconds: 5)),
      );
    }
    final Completer<SchedRemoteResult> c = Completer<SchedRemoteResult>();
    running[slot] = c;
    onLine('{"type":"start","units":${jsonEncode(units)}}');
    says.forEach(onLine);
    return c.future;
  }

  @override
  Future<void> kill(int slot) async {
    kills.add(slot);
    running
        .remove(slot)
        ?.complete(
          const SchedRemoteResult(
            exitCode: -1,
            ran: Duration.zero,
            infra: 'killed',
          ),
        );
  }

  /// What inUseElsewhere reports: slots another scheduler here uses.
  final Map<int, String> elsewhere = <int, String>{};

  @override
  Map<int, String> get inUseElsewhere => <int, String>{...elsewhere};

  /// Slots yieldSlot() was called for, in order.
  final List<int> yields = <int>[];

  @override
  Future<void> yieldSlot(int slot) async => yields.add(slot);

  /// The idleFor of every release().
  final List<Duration?> releaseIdleFor = <Duration?>[];

  @override
  Future<void> release(int slot, {Duration? idleFor}) async {
    releases.add(slot);
    releaseIdleFor.add(idleFor);
    held.remove(slot);
  }

  int closes = 0;

  @override
  Future<void> close() async {
    closes++;
    held.clear();
  }
}

/// The SDK's dart next to the running flutter (FLUTTER_ROOT is set by the
/// flutter tool), or null where it cannot be found.
String? _dartExecutable() {
  final String? root = Platform.environment['FLUTTER_ROOT'];
  if (root == null || root.isEmpty) return null;
  final String exe = Platform.isWindows ? 'dart.exe' : 'dart';
  final File f = File('$root/bin/cache/dart-sdk/bin/$exe');
  return f.existsSync() ? f.path : null;
}

/// A child process holding an exclusive lock on [path] until its stdin
/// closes (an older tool's slot, another daemon's daemon.lock).
Future<Process> _hold(String dart, Directory tmp, String path) async {
  final File script = File('${tmp.path}/hold.dart')
    ..writeAsStringSync(_holdLockScript);
  final Process p = await Process.start(dart, <String>[script.path, path]);
  await p.stdout
      .transform(const SystemEncoding().decoder)
      .firstWhere((String l) => l.contains('locked'))
      .timeout(const Duration(seconds: 60));
  return p;
}

/// Whether another process can lock [path] right now: `held` / `free`.
Future<String> _probe(String dart, Directory tmp, String path) async {
  final File script = File('${tmp.path}/probe.dart')
    ..writeAsStringSync(_probeLockScript);
  final ProcessResult r = await Process.run(dart, <String>[script.path, path]);
  return '${r.stdout}'.trim();
}

/// Waits for the lock: the daemon under test tries the slot files' locks at
/// every scan, and a holder that met one of those tries would end at once.
const String _holdLockScript = '''
import 'dart:io';

void main(List<String> args) {
  final RandomAccessFile f = File(args[0]).openSync(mode: FileMode.append);
  f.lockSync(FileLock.blockingExclusive);
  stdout.writeln('locked');
  stdin.listen((_) {}, onDone: () {
    f.closeSync();
    exit(0);
  });
}
''';

const String _probeLockScript = '''
import 'dart:io';

void main(List<String> args) {
  final RandomAccessFile f = File(args[0]).openSync(mode: FileMode.append);
  try {
    f.lockSync(FileLock.exclusive);
    stdout.writeln('free');
  } on FileSystemException {
    stdout.writeln('held');
  }
  f.closeSync();
}
''';

/// Why some job of [d] rests on [node] after a memory refusal of its batch
/// (SchedJob.memShortWhy), or null when none does.
String? _memRest(SchedDaemon d, String node) {
  for (final SchedJob j in d.debugWorld().jobs) {
    final String? why = j.memShortWhy[node];
    if (why != null) return why;
  }
  return null;
}
