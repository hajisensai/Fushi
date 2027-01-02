import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:test/test.dart';

import '../../tool/sched/sched_client.dart';
import '../../tool/sched/sched_compile.dart';
import '../../tool/sched/sched_daemon.dart';
import '../../tool/sched/sched_jobserver.dart';
import '../../tool/sched/sched_launch.dart';
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/sched/sched_remote.dart' show SchedRemoteEntry;
import '../../tool/test_flow/dist_plan.dart' show DistPlatform;
import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/heavy_commands.dart';
import '../../tool/test_flow/heavy_compile.dart';

/// Tokens that are only counted. [out] is what its cargo holds.
class _Jobs implements SchedJobserver {
  int inside = 0;
  int out = 0;
  bool closed = false;

  /// As cargo: takes tokens until it has [n].
  void use(int n) {
    final int more = min(n - out, inside);
    inside -= more;
    out += more;
  }

  @override
  Map<String, String> get environment => const <String, String>{'JOBS': 'x'};
  @override
  int count() => inside;
  @override
  void give(int n) => inside += n;
  @override
  int take(int n) {
    final int got = min(n, inside);
    inside -= got;
    return got;
  }

  @override
  void close() => closed = true;
}

/// Compiles as cargo does, in Python: one compiler that needs no token and as
/// many beside it as it gets tokens for. Writes `+` and `-` for each to the
/// log.
const String _fakeCargo = r'''
import os, re, sys, threading, time
log, count, seconds = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
auth = re.search(r"jobserver-auth=(\S+)", os.environ.get("CARGO_MAKEFLAGS", ""))
if auth is None: # No jobserver: its own, of CARGO_BUILD_JOBS.
    jobs, put = os.pipe()
    os.write(put, b"+" * (int(os.environ["CARGO_BUILD_JOBS"]) - 1))
elif auth.group(1).startswith("fifo:"): jobs = put = os.open(auth.group(1)[5:], os.O_RDWR)
else: jobs, put = map(int, auth.group(1).split(","))
out = os.open(log, os.O_WRONLY | os.O_APPEND | os.O_CREAT)
left = threading.Semaphore(count)
done = threading.Semaphore(0)
def compiler():
    os.write(out, b"+\n"); time.sleep(seconds); os.write(out, b"-\n"); done.release()
def worker():
    # The token first: what waits for one can still be done without it.
    while True:
        token = os.read(jobs, 1)
        more = left.acquire(blocking=False)
        if more: compiler()
        os.write(put, token)
        if not more: return
for _ in range(min(count, 16)): threading.Thread(target=worker, daemon=True).start()
while left.acquire(blocking=False): compiler()
for _ in range(count): done.acquire()
''';

/// Takes the lock of the file a script has open as 9, as
/// tool/dist_test/worker_slot.sh does: macOS has no flock(1). A script whose
/// lock fails ends, it does not go on without one.
const String _lock9 =
    r'''perl -e 'use Fcntl qw(:flock); open(my $f, ">>&=", 9) or exit 2; '''
    r'''exit(flock($f, LOCK_EX) ? 0 : 1)' || exit 9''';

/// As ninja: [CMAKE_BUILD_PARALLEL_LEVEL] compilers all the time.
const String _fakeNinja = r'''
import os, sys, time
n = int(os.environ["CMAKE_BUILD_PARALLEL_LEVEL"])
out = os.open(sys.argv[1], os.O_WRONLY | os.O_APPEND | os.O_CREAT)
os.write(out, b"+\n" * n); time.sleep(float(sys.argv[3])); os.write(out, b"-\n" * n)
''';

/// The most compilers of [log] at work at once, and how many ran.
({int most, int ran}) _read(File log) {
  int now = 0;
  int most = 0;
  int ran = 0;
  if (!log.existsSync()) return (most: 0, ran: 0);
  for (final String l in log.readAsLinesSync()) {
    now += l == '+' ? 1 : -1;
    if (l == '+') ran++;
    most = max(most, now);
  }
  return (most: most, ran: ran);
}

Future<void> _until(bool Function() yes, {int seconds = 30}) async {
  final Stopwatch sw = Stopwatch()..start();
  while (!yes()) {
    if (sw.elapsed.inSeconds > seconds) fail('waited $seconds s');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// What a test run's own surroundings say (CI, a dist worker, the scheduler it
/// is a run of) is not said of the compiles started here.
const Map<String, String> _asked = <String, String>{
  'CI': '',
  'DIST_CHECKOUT': '',
  'FUSHI_HEAVY': '',
  kSchedCompileThreadsEnv: '',
};

/// The environment of what [lease] lets run.
Map<String, String> _in(
  SchedLease lease, [
  Map<String, String> more = const <String, String>{},
]) => <String, String>{..._asked, ...lease.childEnvironment, ...more};

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('sched_compile'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // A lock still closing on Windows.
    }
  });

  group('the threads of a machine', () {
    late Map<String, _Jobs> jobs;
    DateTime now = DateTime(2026);
    SchedCompilePool pool({String tag = 'a', int threads = 4}) =>
        SchedCompilePool(
          threads: threads,
          heavyDir: tmp,
          stateDir: tmp,
          tag: tag,
          open: (String id) => jobs['$tag$id'] = _Jobs(),
          clock: () => now,
        );
    setUp(() => jobs = <String, _Jobs>{});

    void ticks(SchedCompilePool p, int n, void Function() work) {
      for (int i = 0; i < n; i++) {
        now = now.add(const Duration(milliseconds: 500));
        work();
        p.tick();
        work();
      }
    }

    test('one compile has them all from the start', () {
      final SchedCompilePool p = pool();
      p.start('1', HeavyCompile.jobserver);
      expect(jobs['a1']!.inside, 3, reason: 'and one that is its own');
      expect(p.spare, 0);
      p.close();
      final SchedCompilePool q = pool();
      expect(
        q.start('1', HeavyCompile.fixed)['CMAKE_BUILD_PARALLEL_LEVEL'],
        '4',
      );
      q.close();
    });

    test('none is lent what other work has booked, and a compile starts all '
        'the same', () {
      final SchedCompilePool p = pool(threads: 8)..kept = 3;
      p.start('1', HeavyCompile.jobserver);
      expect(jobs['a1']!.inside, 4, reason: 'and one that is its own');
      p.kept = 0;
      jobs['a1']!.use(4);
      p.tick();
      expect(jobs['a1']!.inside, 3, reason: 'that work is over');
      p.kept = 99;
      expect(
        p.start('2', HeavyCompile.fixed)['CARGO_BUILD_JOBS'],
        '1',
        reason: 'it never waits for other work',
      );
      p.close();
    });

    test('two never have more than there are, and who links leaves its '
        'threads to who compiles', () {
      final SchedCompilePool p = pool();
      p.start('1', HeavyCompile.jobserver);
      jobs['a1']!.use(3);
      p.tick(need: 1);
      expect(p.spare, 0, reason: 'three compilers out: none can be taken');
      jobs['a1']!
        ..out = 2
        ..inside = 1;
      expect(p.tick(need: 1), isTrue);
      p.start('2', HeavyCompile.jobserver);
      int most = 0;
      int wants1 = 2;
      void work() {
        jobs['a1']!.use(wants1);
        jobs['a2']!.use(3);
        most = max(most, 2 + jobs['a1']!.out + jobs['a2']!.out);
      }

      ticks(p, 5, work);
      expect(jobs['a2']!.out, 0);
      // One is over: it goes to who has less.
      jobs['a1']!
        ..out = 1
        ..inside = 1;
      wants1 = 1;
      ticks(p, 5, work);
      expect(jobs['a2']!.out, 1);
      // 1 links: all but its own go to 2.
      jobs['a1']!
        ..inside += jobs['a1']!.out
        ..out = 0;
      wants1 = 0;
      ticks(p, 20, work);
      expect(jobs['a2']!.out, 2);
      expect(most, 4);
      p.close();
    });

    test('what a killed compile had comes back, tokens it never returned '
        'included', () {
      final SchedCompilePool p = pool();
      p.start('1', HeavyCompile.jobserver);
      jobs['a1']!.use(3);
      p.end('1');
      expect(jobs['a1']!.closed, isTrue);
      p.look();
      expect(p.spare, 4);
      p.close();
    });

    test('several schedulers share them; one that is gone leaves its own', () {
      final SchedCompilePool a = pool();
      final SchedCompilePool b = pool(tag: 'b');
      a.start('1', HeavyCompile.jobserver);
      b.look();
      expect(b.spare, 0);
      expect(b.others, 4);
      // b has something to compile, a does not use what it was given.
      b.tick(need: 1);
      for (int i = 0; i < 4; i++) {
        now = now.add(const Duration(milliseconds: 500));
        a.tick();
      }
      b.look();
      expect(b.spare, greaterThan(0));
      a.close();
      b.look();
      expect(b.spare, 4);
      b.close();
    });

    test('a build that queued for its slot does not wait: it owes the thread '
        'and gets no more', () {
      final SchedCompilePool p = pool(threads: 2);
      p.start('1', HeavyCompile.fixed);
      final Map<String, String> env = p.start('2', HeavyCompile.shared);
      expect(p.spare, -1);
      expect(jobs['a2']!.inside, 0);
      expect(
        env.containsKey(kSchedCompileThreadsEnv),
        isFalse,
        reason: 'the libraries it prepares ask for their own',
      );
      expect(p.ownOf('2'), 0);
      p.close();
    });
  });

  group('real jobservers', () {
    test('give, take, count', () {
      final SchedJobserver j = schedOpenJobserver(tmp, 'x$pid');
      j.give(3);
      expect(j.count(), 3);
      expect(j.take(2), 2);
      expect(j.take(5), 1);
      expect(j.count(), 0);
      expect(j.take(1), 0);
      expect(j.environment.keys, <String>['CARGO_MAKEFLAGS']);
      j.close();
    });
  });

  group('every category is decided', () {
    // A kind that is not counted compiles beside the machine's limit, and one
    // that never waits is how it was lost before (2026-12-31).
    test('by kind', () {
      expect(
        <HeavyKind, HeavyCompile?>{
          for (final HeavyKind k in HeavyKind.values) k: heavyCompileForKind(k),
        },
        <HeavyKind, HeavyCompile?>{
          HeavyKind.native: HeavyCompile.jobserver,
          HeavyKind.build: HeavyCompile.shared,
          HeavyKind.guest: HeavyCompile.shared,
          // No compilers of C, C++ or Rust; slots and memory hold them.
          HeavyKind.test: null,
          HeavyKind.analyze: null,
          HeavyKind.other: null,
        },
      );
    });

    test('native scripts: only the one whose parts ask for themselves starts '
        'without a thread', () {
      for (final HeavyScript s in kHeavyScripts) {
        if (s.kind != HeavyKind.native) {
          expect(s.compile, isNull, reason: s.path);
          continue;
        }
        final HeavyCompile? how = heavyCompileOf(
          <String>[
            s.path.endsWith('.ps1') ? 'powershell' : 'bash',
            if (s.path.endsWith('.ps1')) '-File',
            '../${s.path}',
          ],
          HeavyKind.native,
          exists: (String f) => File(f).existsSync(),
        );
        expect(how, isNotNull, reason: s.path);
        expect(
          how == HeavyCompile.coordinator,
          s.path.startsWith('tool/native_libs.'),
          reason: s.path,
        );
      }
      for (final String f in <String>['native_libs.sh', 'native_libs.ps1']) {
        expect(
          File('../tool/$f').readAsStringSync(),
          contains('compile_slot.py'),
          reason: '$f starts compiles and holds no thread itself',
        );
      }
    });

    test('what a cargo built may run for good: nobody waits for its '
        'thread', () {
      HeavyCompile? of(List<String> argv) => heavyCompileOf(
        argv,
        classifyHeavyCommand(argv).kind,
        exists: (String _) => false,
      );
      expect(of(<String>['cargo', 'run']), HeavyCompile.shared);
      expect(
        of(<String>['cargo', '+nightly', 'r', '--release']),
        HeavyCompile.shared,
      );
      expect(of(<String>['cargo', 'build']), HeavyCompile.jobserver);
    });

    test('a number typed is held to the threads there are', () {
      expect(
        heavyCompileArgv(<String>['cmake', '--build', 'b', '-j', '64'], 3),
        containsAllInOrder(<String>['-j', '3']),
      );
      expect(
        heavyCompileArgv(<String>['ninja', '-C', 'b'], 3),
        containsAllInOrder(<String>['-j', '3']),
      );
      expect(heavyCompileArgv(<String>['cargo', 'build'], 3), <String>[
        'cargo',
        'build',
      ]);
    });
  });

  group('placement', () {
    SchedNode local({int? threads = 4, int others = 0, int foreignMb = 0}) =>
        SchedNode(
          name: kSchedLocalNode,
          platform: DistPlatform.linux,
          capabilities: const <String>{},
          slots: 1,
          lightSlots: 0,
          memBudgetMb: 10000,
          foreignSlots: 1,
          foreignBookedMb: foreignMb,
          compileThreads: threads,
          compileOthers: others,
        );
    SchedJob compile(
      String id, {
      HeavyCompile how = HeavyCompile.jobserver,
      int memMb = 3000,
      int threads = 1,
    }) => SchedJob(
      id: id,
      session: id,
      kind: SchedJobKind.native,
      submittedUs: 0,
      pending: const <SchedUnit>[SchedUnit(id: 0, path: '', weightMs: 1000)],
      localAllowed: true,
      memMb: how == HeavyCompile.coordinator ? 0 : memMb,
      threads: threads,
      capMb: 16384,
      light: true,
      compile: how,
    );
    List<String> placed(SchedNode n, List<SchedJob> jobs) => <String>[
      for (final SchedPlacement p in schedPlace(
        SchedWorld(
          nowUs: 0,
          nodes: <SchedNode>[n],
          jobs: jobs,
          running: const <SchedRunning>[],
        ),
      ))
        p.job,
    ];

    test('the first compile starts with nothing free: every slot, all the '
        'memory and every thread taken', () {
      expect(
        placed(local(others: 4, foreignMb: 10000), <SchedJob>[
          compile('A'),
          compile('B'),
        ]),
        <String>['A'],
      );
    });

    test('as many as there are threads and memory', () {
      final List<SchedJob> jobs = <SchedJob>[
        for (final String id in <String>['A', 'B', 'C', 'D', 'E']) compile(id),
      ];
      expect(placed(local(threads: 2), jobs), hasLength(2));
      expect(placed(local(threads: 16), jobs), hasLength(3), reason: '3x3 GB');
      expect(placed(local(threads: 4, others: 3), jobs), hasLength(1));
    });

    test('threads are wanted for a compile that only they keep waiting', () {
      int need(int memMb, {int threads = 1, bool compiles = true}) =>
          schedCompileNeed(
            SchedWorld(
              nowUs: 0,
              nodes: <SchedNode>[local()],
              jobs: <SchedJob>[compile('A', memMb: memMb, threads: threads)],
              running: <SchedRunning>[
                if (compiles)
                  SchedRunning(
                    task: 't',
                    job: 'R',
                    node: kSchedLocalNode,
                    slot: kNativeSlotBase,
                    units: const <int>[0],
                    memMb: 8000,
                    startedUs: 0,
                    estMs: 1000,
                    light: true,
                    threads: 1,
                  ),
              ],
            ),
          );
      expect(need(1000), 1);
      expect(need(1000, threads: 2), 2);
      expect(need(3000), 0, reason: 'a thread alone does not start it');
      expect(need(3000, compiles: false), 1, reason: 'the first one does');
    });

    test('one that runs two cargos needs two threads', () {
      expect(
        placed(local(), <SchedJob>[
          compile('A', threads: 2),
          compile('B', threads: 2),
          compile('C'),
        ]),
        <String>['A', 'B'],
      );
      expect(
        placed(local(threads: 3), <SchedJob>[
          compile('A', threads: 2),
          compile('B', threads: 2),
          compile('C'),
        ]),
        <String>['A', 'C'],
      );
    });

    test('what only starts compiles is never held back', () {
      expect(
        placed(local(others: 4), <SchedJob>[
          compile('A'),
          compile('L', how: HeavyCompile.coordinator),
          compile('M', how: HeavyCompile.coordinator),
        ]),
        unorderedEquals(<String>['A', 'L', 'M']),
      );
    });
  });

  group('on a machine of 4 threads', () {
    late SchedDaemon daemon;
    late File log;
    final List<Process> children = <Process>[];
    final List<SchedClient> clients = <SchedClient>[];
    final String slot = File('../tool/compile_slot.py').absolute.path;

    Map<String, String> env() => <String, String>{
      'FUSHI_HEAVY_DIR': tmp.path,
      'FUSHI_DIST_CONFIG': '${tmp.path}/none.json',
      kSchedScopeEnv: kSchedScopeTest,
    };

    /// [released]: as the machine's own, which a client takes as it is. It
    /// would have any other retire and start a real one in its place.
    Future<SchedDaemon> start(
      String state, {
      int? budgetMb = 60000,
      bool released = false,
    }) async {
      final SchedDaemon d = SchedDaemon(
        stateDir: Directory('${tmp.path}/$state'),
        heavyDir: tmp,
        environment: env(),
        released: true,
        place: schedPlace,
        eta: schedEta,
        remotes: (String _) => const <SchedRemoteEntry>[],
        localExecutables: () async => const <String>{},
        localSlots: 1,
        localBudgetMb: budgetMb,
        compileThreads: 4,
        scanEvery: const Duration(milliseconds: 100),
        probeEvery: const Duration(hours: 1),
        stepProcessesWhy: () => null,
        // Only one that does is a released one (SchedDaemon.released).
        drivesRemotes: released,
      );
      await d.start();
      return d;
    }

    setUp(() async {
      File('${tmp.path}/cargo.py').writeAsStringSync(_fakeCargo);
      File('${tmp.path}/ninja.py').writeAsStringSync(_fakeNinja);
      log = File('${tmp.path}/log');
      daemon = await start('sched');
    });
    tearDown(() async {
      for (final Process p in children) {
        p.kill(ProcessSignal.sigkill);
      }
      children.clear();
      for (final SchedClient c in clients) {
        await c.close();
      }
      clients.clear();
      await daemon.stop();
    });

    Future<SchedLease> lease(
      HeavyKind kind, {
      HeavyCompile? compile,
      bool said = true,
      int bookMb = 0,
      SchedClient? on,
    }) async {
      final SchedClient c =
          on ??
          await schedConnectAt(Directory('${tmp.path}/sched'), purpose: 'test');
      if (on == null) clients.add(c);
      return c.lease(
        SchedLeaseRequest(
          kind: kind,
          label: kind.name,
          cwd: tmp.path,
          worktreeRoot: null,
          bookMb: bookMb,
          capMb: 16384,
          light: kind == HeavyKind.native,
          worktreeExclusive: false,
          compile: said ? compile ?? heavyCompileForKind(kind) : null,
        ),
      );
    }

    /// One library of the run [of] (tool/compile_slot.py), as native_libs.sh
    /// starts it.
    Future<Process> library(
      SchedLease of, {
      String how = 'jobserver',
      int compilers = 12,
      double seconds = 0.15,
      int cargos = 1,
      File? out,
      List<String> before = const <String>[],
      Map<String, String> env = const <String, String>{},
    }) async {
      final Process p = await Process.start(
        'python3',
        <String>[
          slot,
          '--label',
          'native/${children.length}',
          '--how',
          how,
          '--cargos',
          '$cargos',
          '--',
          ...before,
          'python3',
          '${tmp.path}/${how == 'fixed' ? 'ninja' : 'cargo'}.py',
          (out ?? log).path,
          '$compilers',
          '$seconds',
        ],
        workingDirectory: tmp.path,
        environment: _in(of, env),
      );
      p.stdout.drain<void>();
      p.stderr.transform(utf8.decoder).listen(printOnFailure);
      children.add(p);
      return p;
    }

    int running() => daemon.debugWorld().running.length;

    test('two checkouts that prepare seven libraries each stay within it, '
        'and all are built', () async {
      final List<SchedLease> runs = <SchedLease>[
        await lease(HeavyKind.native, compile: HeavyCompile.coordinator),
        await lease(HeavyKind.native, compile: HeavyCompile.coordinator),
      ];
      final List<Process> all = <Process>[
        for (int i = 0; i < 14; i++)
          await library(
            runs[i % 2],
            how: i % 7 == 0 ? 'fixed' : 'jobserver',
            compilers: 6,
          ),
      ];
      for (final Process p in all) {
        expect(await p.exitCode, 0);
      }
      final ({int most, int ran}) r = _read(log);
      expect(r.ran, greaterThanOrEqualTo(12 * 6));
      expect(r.most, lessThanOrEqualTo(4));
      expect(r.most, greaterThanOrEqualTo(3), reason: 'and use it');
      expect(running(), 2);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('one alone has the whole machine', () async {
      final SchedLease run = await lease(
        HeavyKind.native,
        compile: HeavyCompile.coordinator,
      );
      expect(await (await library(run, compilers: 16)).exitCode, 0);
      expect(_read(log), (most: 4, ran: 16));
      log.deleteSync();
      // A cargo typed by hand is the lease itself.
      final SchedLease typed = await lease(HeavyKind.native);
      expect(typed.childEnvironment['CARGO_MAKEFLAGS'], contains('fifo:'));
      expect(typed.childEnvironment[kSchedCompileThreadsEnv], '1');
      await _until(() => daemon.statusLines().join().contains('4 of 4 thread'));
    });

    test('memory holds back all but the first', () async {
      await daemon.stop();
      daemon = await start('sched', budgetMb: 3000);
      final SchedLease run = await lease(
        HeavyKind.native,
        compile: HeavyCompile.coordinator,
      );
      final List<Process> all = <Process>[
        for (int i = 0; i < 3; i++) await library(run, compilers: 1),
      ];
      for (final Process p in all) {
        expect(await p.exitCode, 0);
      }
      expect(_read(log), (most: 1, ran: 3), reason: '2 GB each, 3 there');
    });

    test('one that is killed gives back what it had', () async {
      final SchedLease run = await lease(
        HeavyKind.native,
        compile: HeavyCompile.coordinator,
      );
      final Process hog = await library(run, compilers: 400, seconds: 30);
      await _until(() => _read(log).most == 4);
      final File after = File('${tmp.path}/after');
      final Process next = await library(run, compilers: 12, out: after);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(_read(after).ran, 0, reason: 'no thread: it waits');
      hog.kill(ProcessSignal.sigkill);
      expect(await next.exitCode, 0);
      expect(_read(after), (most: 4, ran: 12));
      // What the slot's own process left (nobody could end it).
      await Process.run('pkill', <String>['-f', '${tmp.path}/cargo.py']);
    });

    test('who holds what others wait for gets its thread: a key lock under a '
        'test that has the only slot and all the memory', () async {
      await daemon.stop();
      daemon = await start('sched', budgetMb: 10000);
      // Another checkout compiles the machine full.
      final SchedLease other = await lease(
        HeavyKind.native,
        compile: HeavyCompile.coordinator,
      );
      await library(other, compilers: 40, seconds: 0.1);
      await _until(() => _read(log).most == 4);
      // A test run has the only slot and prepares a library of its own; a
      // second one waits for the slot.
      final SchedLease test = await lease(HeavyKind.test, bookMb: 9000);
      unawaited(
        lease(
          HeavyKind.test,
          bookMb: 9000,
        ).then<void>((_) {}, onError: (Object _) {}),
      );
      // Two of its processes need the same key: one compiles holding the
      // lock, the other waits for the lock and holds no thread meanwhile.
      const String locked =
          'exec 9>"\$0"; $_lock9; '
          r'[ -e "$0.done" ] || "$@"; touch "$0.done"';
      final File mine = File('${tmp.path}/mine');
      final List<Process> two = <Process>[
        for (int i = 0; i < 2; i++)
          await Process.start('bash', <String>[
            '-c', locked, '${tmp.path}/key', //
            'python3', slot, '--label', 'native/k', '--how', 'jobserver',
            '--', 'python3', '${tmp.path}/cargo.py', mine.path, '6', '0.1',
          ], environment: _in(test)),
      ];
      children.addAll(two);
      for (final Process p in two) {
        expect(await p.exitCode.timeout(const Duration(seconds: 60)), 0);
      }
      expect(_read(mine).ran, 6, reason: 'built once');
      await test.release();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a compile inside one that has threads asks for none', () async {
      final SchedLease typed = await lease(HeavyKind.native);
      expect(schedCompileStepOf(typed.childEnvironment), isNull);
      expect(await (await library(typed, compilers: 8)).exitCode, 0);
      expect(_read(log).most, 4);
      expect(running(), 1);
    });

    test('a cargo inside a run that is none takes its own', () async {
      final SchedLease gate = await lease(HeavyKind.other);
      final SchedClient step = await SchedClient.connect(
        purpose: 'heavy cargo',
        environment: <String, String>{...env(), ...gate.childEnvironment},
        compiles: true,
      );
      clients.add(step);
      expect(step.off, isNull);
      final SchedLease l = await lease(HeavyKind.native, on: step);
      expect(l.childEnvironment[kSchedCompileThreadsEnv], '1');
      final SchedClient plain = await SchedClient.connect(
        purpose: 'heavy flutter',
        environment: <String, String>{...env(), ...gate.childEnvironment},
      );
      expect(plain.off, isNotNull);
    });

    test('a scheduler that retires still serves the steps of what it '
        'started', () async {
      final SchedLease run = await lease(
        HeavyKind.native,
        compile: HeavyCompile.coordinator,
      );
      expect(await schedRetireExisting(environment: env()), isNotNull);
      expect(await (await library(run, compilers: 4)).exitCode, 0);
      expect(_read(log).ran, 4);
    });

    test('two schedulers together stay within it, but for the first of '
        'each', () async {
      final SchedDaemon branch = await start('sched-dev/p');
      addTearDown(branch.stop);
      final SchedClient there = await schedConnectAt(
        Directory('${tmp.path}/sched-dev/p'),
        purpose: 'test',
      );
      clients.add(there);
      final List<SchedLease> runs = <SchedLease>[
        await lease(HeavyKind.native, compile: HeavyCompile.coordinator),
        await lease(
          HeavyKind.native,
          compile: HeavyCompile.coordinator,
          on: there,
        ),
      ];
      final List<Process> all = <Process>[
        for (int i = 0; i < 6; i++) await library(runs[i % 2]),
      ];
      for (final Process p in all) {
        expect(await p.exitCode, 0);
      }
      expect(_read(log).ran, 6 * 12);
      expect(_read(log).most, lessThanOrEqualTo(5));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('without a scheduler the command just runs, also where one is named '
        'that nothing here asks', () async {
      Future<(int, String)> threads(Map<String, String> env) async {
        final ProcessResult r = await Process.run(
          'python3',
          <String>[
            slot, '--label', 'x', '--how', 'fixed', '--', //
            'bash', '-c', r'echo "${FUSHI_COMPILE_THREADS:-all}"',
          ],
          environment: <String, String>{..._asked, ...env},
        );
        return (r.exitCode, '${r.stdout}'.trim());
      }

      final Map<String, String> gone = <String, String>{
        kSchedCompileEnv: '1:1:96:abcdefgh',
        kSchedCompileStateEnv: '${tmp.path}/none',
      };
      expect(await threads(const <String, String>{kSchedCompileEnv: ''}), (
        0,
        'all',
      ));
      for (final Map<String, String> off in const <Map<String, String>>[
        <String, String>{'CI': 'true'},
        <String, String>{'FUSHI_HEAVY': 'off'},
        <String, String>{'DIST_CHECKOUT': '/x'},
      ]) {
        expect(await threads(<String, String>{...gone, ...off}), (0, 'all'));
        if (off.containsKey('DIST_CHECKOUT')) continue;
        expect(
          schedCompileStepOf(<String, String>{...gone, ...off}),
          isNull,
          reason: '$off',
        );
      }
      expect(schedCompileStepOf(gone), isNotNull);
      expect(await threads(gone), (0, '1'), reason: 'it is gone: one thread');
    });

    test('a scheduler that dies leaves its waiting compiles to the next one, '
        'or to each other, one at a time', () async {
      final SchedLease run = await lease(
        HeavyKind.native,
        compile: HeavyCompile.coordinator,
      );
      final File hog = File('${tmp.path}/hog');
      await library(run, compilers: 400, seconds: 30, out: hog);
      await _until(() => _read(hog).most == 4);
      final List<Process> left = <Process>[
        for (int i = 0; i < 3; i++) await library(run, compilers: 3),
        await library(run, how: 'fixed', seconds: 0.3),
      ];
      await _until(() => running() == 2 && daemon.debugWorld().jobs.length > 4);
      // As killed: what it published stays and nothing answers there.
      final File endpoint = File('${tmp.path}/sched/endpoint.json');
      final String said = endpoint.readAsStringSync();
      await daemon.stop();
      endpoint.writeAsStringSync(said);
      for (final Process p in left) {
        expect(await p.exitCode.timeout(const Duration(seconds: 60)), 0);
      }
      expect(_read(log), (most: 1, ran: 10));
      // With a next one there, its threads are what a compile gets.
      log.deleteSync();
      daemon = await start('sched');
      expect(await (await library(run, compilers: 12)).exitCode, 0);
      expect(_read(log), (most: 4, ran: 12));
      await Process.run('pkill', <String>['-f', '${tmp.path}/cargo.py']);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a cargo whose run lost its scheduler asks the one there is '
        'now', () async {
      final SchedLease gate = await lease(HeavyKind.other);
      await daemon.stop();
      daemon = await start('sched', released: true);
      final List<String> said = <String>[];
      final SchedClient step = await SchedClient.connect(
        purpose: 'heavy cargo',
        environment: <String, String>{...env(), ...gate.childEnvironment},
        log: said.add,
        compiles: true,
      );
      clients.add(step);
      expect(step.off, isNull);
      final SchedLease l = await lease(HeavyKind.native, on: step);
      expect(l.childEnvironment[kSchedCompileThreadsEnv], '1');
      expect(said, <Matcher>[contains('is gone')], reason: 'and none started');
      expect(running(), 1);
    });

    test('something silent on the port of a scheduler that is gone holds '
        'nobody up', () async {
      final ServerSocket silent = await ServerSocket.bind('127.0.0.1', 0);
      addTearDown(silent.close);
      silent.listen((_) {});
      final Process p = await Process.start(
        'python3',
        <String>[
          '-c',
          'import sys; sys.path.insert(0, "${File(slot).parent.path}"); '
              'sys.dont_write_bytecode = True; import compile_slot as c; '
              'c.HELLO_SECONDS = 0.5; sys.exit(c.main(sys.argv[1:]))',
          '--label', 'x', '--how', 'fixed', '--', 'echo', 'ran', //
        ],
        environment: <String, String>{
          ..._asked,
          kSchedCompileEnv: '${silent.port}:1:96:abcdefgh',
          kSchedCompileStateEnv: '${tmp.path}/none',
        },
      );
      children.add(p);
      expect(await p.exitCode.timeout(const Duration(seconds: 20)), 0);
      expect(await p.stdout.transform(utf8.decoder).join(), 'ran\n');
    });

    test('an older client that waits inside for a library another one '
        'compiles does not keep that one waiting', () async {
      // tool/native_libs.sh from before generation 96: one lease for all, no
      // word on how it compiles, and in it a wait for a source key's lock.
      await daemon.stop();
      daemon = await start('sched', budgetMb: 6000);
      final SchedLease old = await lease(
        HeavyKind.native,
        said: false,
        bookMb: 4096,
      );
      expect(old.childEnvironment[kSchedCompileThreadsEnv], isNull);
      expect(
        old.childEnvironment['CMAKE_BUILD_PARALLEL_LEVEL'],
        isNull,
        reason: 'its C++ libraries are not held to one compiler',
      );
      final SchedLease run = await lease(
        HeavyKind.native,
        compile: HeavyCompile.coordinator,
      );
      final String key = '${tmp.path}/key';
      // The new one has the key's lock before it asks for its thread.
      final Process mine = await Process.start('bash', <String>[
        '-c', 'exec 9>"\$0"; $_lock9; touch "\$0.had"; "\$@"', key, //
        'python3', slot, '--label', 'native/k', '--how', 'jobserver', '--',
        'python3', '${tmp.path}/cargo.py', log.path, '12', '0.1',
      ], environment: _in(run));
      children.add(mine);
      await _until(() => File('$key.had').existsSync());
      final Process theirs = await Process.start('bash', <String>[
        '-c', 'exec 9>"\$0"; $_lock9', key, //
      ], environment: _in(old));
      children.add(theirs);
      expect(await theirs.exitCode.timeout(const Duration(seconds: 30)), 0);
      expect(await mine.exitCode, 0);
      expect(_read(log).ran, 12);
      await old.release();
      // And one of them starts whatever compiles, as it always did.
      await library(run, compilers: 400, seconds: 30);
      await _until(() => _read(log).ran >= 16);
      await (await lease(
        HeavyKind.native,
        said: false,
        bookMb: 4096,
      )).release();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('what a run had built at once is no measure of one cargo', () async {
      Future<void> ended(SchedLease l, int peakMb) => l.release(
        exitCode: 0,
        peakMb: peakMb,
        ran: const Duration(seconds: 60),
      );
      for (int i = 0; i < 6; i++) {
        await ended(
          await lease(HeavyKind.native, compile: HeavyCompile.coordinator),
          14000,
        );
        await ended(await lease(HeavyKind.native, said: false), 15000);
      }
      final SchedLease cargo = await lease(HeavyKind.native, bookMb: 4096);
      expect(
        <int>[
          for (final SchedRunning r in daemon.debugWorld().running) r.memMb,
        ],
        <int>[4096],
      );
      await ended(cargo, 1000);
      for (int i = 0; i < 5; i++) {
        await ended(await lease(HeavyKind.native, bookMb: 4096), 1000);
      }
      await lease(HeavyKind.native, bookMb: 4096);
      expect(
        daemon.debugWorld().running.single.memMb,
        lessThan(2000),
        reason: 'its own runs are',
      );
    });

    test('a library that runs two cargos has a thread and memory for '
        'each', () async {
      final SchedLease run = await lease(
        HeavyKind.native,
        compile: HeavyCompile.coordinator,
      );
      final List<Process> all = <Process>[
        await library(run, compilers: 400, seconds: 30, cargos: 2),
      ];
      await _until(() => _read(log).ran >= 3);
      final SchedRunning two = daemon.debugWorld().running.singleWhere(
        (SchedRunning r) => r.threads > 0,
      );
      expect((two.threads, two.memMb), (2, 4096));
      // The cargo here runs one compiler without a token, and the second one
      // would run one, too: only two tokens are out.
      expect(_read(log).most, 3);
      expect(all, hasLength(1));
    });

    test('a compile that lacks memory takes no threads from the one that '
        'has it', () async {
      await daemon.stop();
      daemon = await start('sched', budgetMb: 3000);
      final SchedLease run = await lease(
        HeavyKind.native,
        compile: HeavyCompile.coordinator,
      );
      final Process first = await library(run, compilers: 24, seconds: 0.2);
      await _until(() => _read(log).most == 4);
      final File other = File('${tmp.path}/other');
      final Process second = await library(run, compilers: 1, out: other);
      expect(await first.exitCode, 0);
      expect(await second.exitCode, 0);
      // 24 compilers of 0.2 s, 4 at a time all along: all four may end before
      // the next begin, so not at every step, but within any few.
      const int few = 12;
      final List<int> atWork = <int>[];
      for (final String l in log.readAsLinesSync()) {
        atWork.add((atWork.lastOrNull ?? 0) + (l == '+' ? 1 : -1));
      }
      expect(atWork, hasLength(48));
      for (int i = 0; i + few <= atWork.length; i++) {
        expect(
          atWork.sublist(i, i + few).reduce(max),
          4,
          reason: 'steps $i to ${i + few} of $atWork',
        );
      }
    });

    test('an old make takes the flags cargo hands on', () async {
      final SchedLease run = await lease(
        HeavyKind.native,
        compile: HeavyCompile.coordinator,
      );
      File('${tmp.path}/Makefile').writeAsStringSync(
        'all: a b\na b:\n\t@echo + >> ${log.path}; echo - >> ${log.path}\n',
      );
      const String script = r'MAKEFLAGS="$CARGO_MAKEFLAGS" make -C "$0"';
      final Process viaSlot = await Process.start('python3', <String>[
        slot, '--label', 'x', '--how', 'jobserver', '--', //
        'bash', '-c', script, tmp.path,
      ], environment: _in(run));
      viaSlot.stderr.transform(utf8.decoder).listen(printOnFailure);
      children.add(viaSlot);
      expect(await viaSlot.exitCode, 0);
      // The same of a cargo typed by hand, which heavy.dart starts.
      final SchedLease typed = await lease(HeavyKind.native);
      final Map<String, String> handed = schedHandOnJobserver(
        typed.childEnvironment,
      );
      expect(handed['CARGO_MAKEFLAGS'], isNot(contains('fifo:')));
      final Process direct = await Process.start('bash', <String>[
        '-c',
        script,
        tmp.path,
      ], environment: handed);
      direct.stderr.transform(utf8.decoder).listen(printOnFailure);
      expect(await direct.exitCode, 0);
      expect(_read(log).ran, 4);
    }, skip: _none('make'));

    test('pipes of a scheduler that was killed go when the next one starts, '
        'those of one that runs stay', () async {
      final Directory jobs = Directory('${tmp.path}/sched/jobs')
        ..createSync(recursive: true);
      final File dead = File('${jobs.path}/jobs-1x0123abcd-t1.fifo')
        ..writeAsStringSync('');
      await lease(HeavyKind.native);
      final Set<String> mine = <String>{
        for (final FileSystemEntity e in jobs.listSync())
          if (e.path != dead.path) e.path,
      };
      expect(mine, hasLength(1));
      // It retires and what it started runs on.
      expect(await schedRetireExisting(environment: env()), isNotNull);
      final SchedDaemon before = daemon;
      daemon = await start('sched');
      expect(<String>{
        for (final FileSystemEntity e in jobs.listSync()) e.path,
      }, mine);
      await before.stop();
      expect(jobs.listSync(), isEmpty);
    });

    test('Windows counts a compile in the structure heavy_job.dart '
        'reads', () async {
      final ProcessResult r = await Process.run('python3', <String>[
        '-c',
        'import sys, ctypes; sys.dont_write_bytecode = True; '
            'sys.path.insert(0, "${File(slot).parent.path}"); '
            'import compile_slot as c; e = c.job_limits(); '
            'print(ctypes.sizeof(e), e.JobMemoryLimit.offset, '
            'e.PeakJobMemoryUsed.offset, '
            'type(e().BasicLimitInformation).LimitFlags.offset)',
      ]);
      expect('${r.stdout}'.trim(), '144 120 136 16', reason: '${r.stderr}');
    });

    test('a real cargo takes what the jobserver has and no more', () async {
      final Directory ws = Directory('${tmp.path}/ws')..createSync();
      File(
        '${ws.path}/Cargo.toml',
      ).writeAsStringSync('[workspace]\nresolver = "2"\nmembers = ["c*"]\n');
      for (int i = 0; i < 8; i++) {
        File('${ws.path}/c$i/src/lib.rs')
          ..createSync(recursive: true)
          ..writeAsStringSync('');
        File('${ws.path}/c$i/Cargo.toml').writeAsStringSync(
          '[package]\nname = "c$i"\nversion = "0.1.0"\nedition = "2021"\n',
        );
      }
      final File rustc = File('${ws.path}/rustc.sh')
        ..writeAsStringSync(
          '#!/bin/bash\n'
          r'case "$*" in *"--crate-name c"*) echo + >> "$LOG"; sleep 0.3; '
          r'"$@"; r=$?; echo - >> "$LOG"; exit $r;; esac; exec "$@"'
          '\n',
        );
      Process.runSync('chmod', <String>['+x', rustc.path]);
      final SchedLease first = await lease(HeavyKind.native);
      final SchedLease typed = await lease(HeavyKind.native);
      await first.release();
      final ProcessResult r = await Process.run(
        'cargo',
        <String>['build', '--offline', '-j', '8'],
        workingDirectory: ws.path,
        environment: <String, String>{
          ...typed.childEnvironment,
          'RUSTC_WRAPPER': rustc.path,
          'LOG': log.path,
        },
      );
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(_read(log).ran, 8);
      expect(_read(log).most, inInclusiveRange(2, 4));
    }, skip: _none('cargo'));
  }, skip: Platform.isWindows ? 'fifo, flock(2) and python3' : null);
}

String? _none(String tool) {
  try {
    return Process.runSync(tool, <String>['--version']).exitCode == 0
        ? null
        : 'no $tool';
  } on ProcessException {
    return 'no $tool';
  }
}
