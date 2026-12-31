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
fifo = re.search(r"jobserver-auth=fifo:(\S+)", os.environ["CARGO_MAKEFLAGS"]).group(1)
jobs = os.open(fifo, os.O_RDWR)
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
        os.write(jobs, token)
        if not more: return
for _ in range(min(count, 16)): threading.Thread(target=worker, daemon=True).start()
while left.acquire(blocking=False): compiler()
for _ in range(count): done.acquire()
''';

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
        p.tick(waiting: false);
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

    test('two never have more than there are, and who links leaves its '
        'threads to who compiles', () {
      final SchedCompilePool p = pool();
      p.start('1', HeavyCompile.jobserver);
      jobs['a1']!.use(3);
      p.tick(waiting: true);
      expect(p.spare, 0, reason: 'three compilers out: none can be taken');
      jobs['a1']!
        ..out = 2
        ..inside = 1;
      expect(p.tick(waiting: true), isTrue);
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
      b.tick(waiting: true);
      for (int i = 0; i < 4; i++) {
        now = now.add(const Duration(milliseconds: 500));
        a.tick(waiting: false);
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
    SchedJob compile(String id, {HeavyCompile how = HeavyCompile.jobserver}) =>
        SchedJob(
          id: id,
          session: id,
          kind: SchedJobKind.native,
          submittedUs: 0,
          pending: const <SchedUnit>[
            SchedUnit(id: 0, path: '', weightMs: 1000),
          ],
          localAllowed: true,
          memMb: how == HeavyCompile.coordinator ? 0 : 3000,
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
    };

    Future<SchedDaemon> start(String state, {int? budgetMb = 60000}) async {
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
        drivesRemotes: false,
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
          compile: compile,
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
      File? out,
      List<String> before = const <String>[],
    }) async {
      final Process p = await Process.start(
        'python3',
        <String>[
          slot,
          '--label',
          'native/${children.length}',
          '--how',
          how,
          '--',
          ...before,
          'python3',
          '${tmp.path}/${how == 'fixed' ? 'ninja' : 'cargo'}.py',
          (out ?? log).path,
          '$compilers',
          '$seconds',
        ],
        workingDirectory: tmp.path,
        environment: of.childEnvironment,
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
          r'exec 9>"$0"; flock 9; [ -e "$0.done" ] || "$@"; touch "$0.done"';
      final File mine = File('${tmp.path}/mine');
      final List<Process> two = <Process>[
        for (int i = 0; i < 2; i++)
          await Process.start('bash', <String>[
            '-c', locked, '${tmp.path}/key', //
            'python3', slot, '--label', 'native/k', '--how', 'jobserver',
            '--', 'python3', '${tmp.path}/cargo.py', mine.path, '6', '0.1',
          ], environment: test.childEnvironment),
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

    test('without a scheduler the command just runs; with one that is gone '
        'it does not', () async {
      Future<ProcessResult> plain(Map<String, String> env) => Process.run(
        'python3',
        <String>[slot, '--label', 'x', '--how', 'fixed', '--', 'echo', 'ran'],
        environment: env,
      );
      final ProcessResult free = await plain(const <String, String>{
        kSchedCompileEnv: '',
      });
      expect((free.exitCode, '${free.stdout}'.trim()), (0, 'ran'));
      final ProcessResult gone = await plain(const <String, String>{
        kSchedCompileEnv: '1:1:95:abcdefgh',
      });
      expect((gone.exitCode, '${gone.stdout}'), (71, ''));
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
    }, skip: _noCargo());
  }, skip: Platform.isWindows ? 'fifo, flock and python3' : null);
}

String? _noCargo() {
  try {
    return Process.runSync('cargo', <String>['--version']).exitCode == 0
        ? null
        : 'no cargo';
  } on ProcessException {
    return 'no cargo';
  }
}
