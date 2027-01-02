// tests-for-changes: fushi/tool/sched/**
//
// A checkout's worktree lock as something a run is admitted by, like a slot
// and memory: while somebody the scheduler did not start holds it, a run that
// takes it waits without a slot, and gives one back that it was given all the
// same. 2027-01-01 a 3 minute test had the only slot for an hour, waiting for
// the lock.
@TestOn('vm')
@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_client.dart';
import '../../tool/sched/sched_daemon.dart';
import '../../tool/sched/sched_entry.dart';
import '../../tool/sched/sched_launch.dart';
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/sched/sched_remote.dart';
import '../../tool/sched/sched_work.dart';
import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/heavy_job.dart';

/// The SDK's own dart: under `flutter test` the running program is the tester,
/// which runs no script.
final String _dart = switch (Platform.environment['FLUTTER_ROOT']) {
  final String root =>
    '$root/bin/cache/dart-sdk/bin/dart${Platform.isWindows ? '.exe' : ''}',
  null => Platform.resolvedExecutable,
};

Future<void> _until(bool Function() ok, {String what = 'condition'}) async {
  final Stopwatch sw = Stopwatch()..start();
  while (!ok()) {
    if (sw.elapsed > const Duration(seconds: 20)) {
      fail('timed out waiting for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late Directory tmp;
  late String root;
  final List<SchedDaemon> daemons = <SchedDaemon>[];
  final List<SchedClient> clients = <SchedClient>[];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('sched_worktree_lock_test');
    root = '${tmp.path}/wt';
    Directory(root).createSync();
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
      // A lock still closing on Windows; the OS temp cleaner gets it.
    }
  });

  Future<SchedDaemon> startDaemon({bool shared = false}) async {
    final SchedDaemon d = SchedDaemon(
      stateDir: Directory('${tmp.path}/sched'),
      heavyDir: tmp,
      environment: <String, String>{
        'FUSHI_HEAVY_DIR': tmp.path,
        'FUSHI_DIST_CONFIG': '${tmp.path}/none.json',
      },
      place: schedPlace,
      remotes: (String _) => const <SchedRemoteEntry>[],
      localSlots: 1,
      localBudgetMb: 40000,
      localExecutables: () async => const <String>{},
      scanEvery: const Duration(milliseconds: 50),
      // A checkout's own: its clients are of this very code.
      drivesRemotes: shared,
    );
    await d.start();
    daemons.add(d);
    return d;
  }

  Future<SchedClient> connect() async {
    final SchedClient c = await schedConnectAt(
      Directory('${tmp.path}/sched'),
      purpose: 'test',
      own: true,
    );
    clients.add(c);
    return c;
  }

  SchedLeaseRequest lease(
    String label, {
    bool writes = false,
    bool locks = true,
    Duration? waitMax,
  }) => SchedLeaseRequest(
    kind: HeavyKind.test,
    label: label,
    cwd: root,
    worktreeRoot: root,
    bookMb: 1000,
    capMb: 1000,
    worktreeExclusive: writes,
    locksWorktree: writes && locks,
    waitMax: waitMax,
    compile: null,
  );

  SchedJobRequest job({bool copies = false}) => SchedJobRequest(
    kind: SchedJobKind.test,
    label: 'job',
    cwd: root,
    worktreeRoot: root,
    units: const <SchedUnit>[
      SchedUnit(id: 7, path: 'test/a_test.dart', weightMs: 1000),
    ],
    work: const SchedTestWork(package: 'fushi'),
    localBookMb: 1000,
    localCapMb: 1000,
    worktreeExclusive: true,
    localCopies: copies,
    locksWorktree: true,
  );

  Future<HeavyWorktreeLock> take() =>
      takeHeavyWorktreeLock(root, 'somebody', log: (_) {});

  test('a run whose worktree is locked gets no slot; another one has it, and '
      'the first starts once the lock is free', () async {
    final HeavyWorktreeLock lock = await take();
    final SchedDaemon d = await startDaemon();
    final SchedClient c = await connect();
    final List<String> why = <String>[];
    bool started = false;
    final Future<SchedLease> waits = c.lease(
      lease('writes', writes: true),
      onQueue: (SchedQueued q) => why.add('${q.why}'),
    )..then((_) => started = true).ignore();
    await _until(() => why.isNotEmpty, what: 'why it waits');
    expect(why.last, contains('this worktree already has a run going'));
    final SchedLease other = await c.lease(lease('other'));
    expect(started, isFalse);
    await other.release();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(started, isFalse);
    expect(d.debugWorld().running, isEmpty);
    lock.release();
    await (await waits.timeout(const Duration(seconds: 20))).release();
  });

  test(
    'of a holder that died it is free, also for the next scheduler',
    () async {
      final File script = File('${tmp.path}/hold.dart')
        ..writeAsStringSync('''
import 'dart:io';
void main(List<String> a) async {
  final RandomAccessFile f = File(a.single).openSync(mode: FileMode.append);
  f.lockSync(FileLock.exclusive);
  print('held');
  await stdin.drain<void>();
}
''');
      Directory('$root/.codex-test/heavy').createSync(recursive: true);
      final Process holder = await Process.start(_dart, <String>[
        script.path,
        '$root/.codex-test/heavy/worktree.lock',
      ]);
      addTearDown(holder.kill);
      await holder.stdout
          .transform(utf8.decoder)
          .firstWhere((String s) => s.contains('held'));
      final SchedDaemon first = await startDaemon();
      final Future<SchedLease> early = (await connect()).lease(
        lease('writes', writes: true),
      );
      unawaited(early.then((_) {}, onError: (Object _) {}));
      await _until(
        () => first.debugWorld().nodes.single.lockedWorktrees.isNotEmpty,
        what: 'the lock seen',
      );
      expect(first.debugWorld().running, isEmpty);
      await first.stop();
      final SchedDaemon next = await startDaemon();
      final Future<SchedLease> again = (await connect()).lease(
        lease('writes', writes: true),
      );
      await _until(
        () => next.debugWorld().jobs.isNotEmpty,
        what: 'the request',
      );
      expect(next.debugWorld().running, isEmpty);
      holder.kill(ProcessSignal.sigkill);
      await holder.exitCode;
      await (await again.timeout(const Duration(seconds: 20))).release();
    },
  );

  test(
    'the child of who holds it starts at once: that one waits for it',
    () async {
      final HeavyWorktreeLock lock = await take();
      addTearDown(lock.release);
      await startDaemon();
      final SchedLease l = await (await connect())
          .lease(lease('nested', writes: true, locks: false))
          .timeout(const Duration(seconds: 20));
      await l.release();
    },
  );

  test('who finds it taken after the grant gives the slot back and asks '
      'again', () async {
    final HeavyWorktreeLock lock = await take();
    final SchedDaemon d = await startDaemon();
    final SchedEntry entry = await SchedEntry.open('test', connect: connect);
    // Not held back: the grant came before the lock was taken.
    bool held = false;
    final Future<SchedHeld> mine = entry.holdHere(
      lease('writes', writes: true, locks: false),
      log: (_) {},
    )..then((_) => held = true).ignore();
    await _until(() => d.debugWorld().running.isNotEmpty, what: 'the grant');
    final SchedLease other = await (await connect())
        .lease(lease('other'))
        .timeout(const Duration(seconds: 20));
    expect(held, isFalse);
    lock.release();
    await other.release();
    final SchedHeld got = await mine.timeout(const Duration(seconds: 20));
    expect(got.holdsWorktreeLock, isTrue);
    await got.release();
    await entry.close();
  }, skip: Platform.environment['CI'] == 'true' ? 'no worktree lock' : false);

  test('the shared scheduler takes a slot back from another checkout\'s '
      'client too', () async {
    await startDaemon(shared: true);
    final SchedEndpoint ep = SchedEndpoint.read(
      Directory('${tmp.path}/sched'),
    )!;
    final SchedWire w = SchedWire(
      await Socket.connect(InternetAddress.loopbackIPv4, ep.port),
    );
    addTearDown(w.close);
    final StreamIterator<Map<String, Object?>> it =
        StreamIterator<Map<String, Object?>>(w.messages);
    Future<Map<String, Object?>> next(String type) async {
      while (await it.moveNext()) {
        final Map<String, Object?> m = it.current;
        if (m['t'] == type) return m;
        if (m['t'] == 'failed' || m['t'] == 'jobEnded') fail('$m');
      }
      fail('closed before $type');
    }

    w.send(
      schedMessage('hello', <String, Object?>{
        'proto': kSchedProtocol,
        'token': ep.token,
        'pid': pid,
        'purpose': kSchedDelegatePurpose,
        'generation': kSchedGeneration,
        'delegate': kSchedDelegateProtocol,
      }),
    );
    await next('welcome');
    w.send(schedSubmitOf('j', job()).toJson());
    final Map<String, Object?> first = await next('runLocal');
    w.send(
      schedMessage('giveBack', <String, Object?>{
        'id': 'j',
        'task': first['task'],
      }),
    );
    final Map<String, Object?> again = await next('runLocal');
    expect(again['task'], isNot(first['task']));
    expect(again['units'], first['units']);
  });

  for (final bool none in <bool>[false, true]) {
    test(
      'a batch given back waits without a slot and comes again'
      '${none ? '; its job has no checkouts of its own any more' : ''}',
      () async {
        final SchedDaemon d = await startDaemon();
        final SchedClient c = await connect();
        final SchedJobHandle h = c.submit(job(copies: true));
        final List<SchedRunLocal> runs = <SchedRunLocal>[];
        bool done = false;
        h.events.listen((SchedJobEvent e) {
          if (e is SchedRunLocal) runs.add(e);
          if (e is SchedJobDone) done = true;
        });
        await _until(() => runs.length == 1, what: 'the first grant');
        final HeavyWorktreeLock lock = await take();
        expect(h.localBegan(runs.single.task), isTrue);
        expect(h.giveBack(runs.single.task, noCopies: none), isTrue);
        await _until(() => d.debugWorld().running.isEmpty, what: 'the slot');
        await (await c.lease(lease('other'))).release();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(runs, hasLength(1));
        lock.release();
        await _until(() => runs.length == 2, what: 'the second grant');
        expect(runs.last.units, <int>[7]);
        expect(done, isFalse, reason: 'it came to no result');
        expect(
          d.debugWorld().jobs.single.localCopies,
          none ? isNull : isNotNull,
        );
        h.localBegan(runs.last.task);
        h.localDone(
          runs.last.task,
          exitCode: 0,
          ran: const Duration(seconds: 1),
        );
        await _until(() => done, what: 'the result');
        h.cancel();
      },
    );
  }
}
