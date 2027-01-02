// tests-for-changes: fushi/tool/sched/**
//
// Issue #6340: when a newer released scheduler generation is registered,
// non-leading clients (`SchedDelegateLink._open`, `schedConnectAsClient`)
// must trigger `schedEnsureReleased` instead of staying on the older released
// daemon until it idles out — without dropping in-flight or queued work,
// without looping, and without swallowing start failures.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_client.dart';
import '../../tool/sched/sched_daemon.dart';
import '../../tool/sched/sched_entry.dart';
import '../../tool/sched/sched_launch.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/sched/sched_remote.dart';
import '../../tool/test_flow/heavy_budget.dart' show HeavyKind;

/// Minimal loopback daemon stub speaking the scheduler wire protocol.
class _FakeDaemon {
  _FakeDaemon._(
    this.server,
    this.stateDir,
    this.generation,
    this.token,
    this.released,
  );

  final ServerSocket server;
  final Directory stateDir;
  final int generation;
  final String token;
  final bool released;

  final List<Map<String, Object?>> hellos = <Map<String, Object?>>[];
  final List<Map<String, Object?>> leases = <Map<String, Object?>>[];
  final List<SchedWire> _wires = <SchedWire>[];
  bool _retiring = false;
  int _seq = 0;

  static Future<_FakeDaemon> start({
    required Directory stateDir,
    required int generation,
    bool released = true,
  }) async {
    stateDir.createSync(recursive: true);
    final ServerSocket server = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final String token = 'tok-$generation-${server.port}';
    final _FakeDaemon d = _FakeDaemon._(
      server,
      stateDir,
      generation,
      token,
      released,
    );
    SchedEndpoint(
      port: server.port,
      pid: pid,
      proto: kSchedProtocol,
      generation: generation,
      token: token,
      hash: 'h-$generation',
      released: released,
    ).write(stateDir);
    server.listen(d._accept);
    return d;
  }

  void _accept(Socket socket) {
    final SchedWire wire = SchedWire(socket);
    _wires.add(wire);
    wire.messages.listen((Map<String, Object?> m) {
      switch (m['t']) {
        case 'hello':
          _onHello(wire, m);
        case 'status':
          wire.send(
            schedMessage('statusReply', <String, Object?>{
              'id': m['id'],
              'lines': <String>['gen:$generation'],
            }),
          );
        case 'lease':
          leases.add(m);
          wire.send(
            schedMessage('granted', <String, Object?>{
              'id': m['id'],
              'slot': 0,
              'waitedMs': 0,
              'env': <String, String>{},
            }),
          );
      }
    });
  }

  void _onHello(SchedWire wire, Map<String, Object?> m) {
    hellos.add(m);
    if (m['token'] != token) {
      wire.send(
        schedMessage('refuse', <String, Object?>{
          'why': 'bad token',
          'proto': kSchedProtocol,
          'generation': generation,
        }),
      );
      unawaited(wire.close());
      return;
    }
    if (m['purpose'] case kSchedRetire || kSchedRetireReleased) {
      _retiring = true;
      SchedEndpoint.deleteIfOurs(stateDir, token);
      wire.send(schedMessage('retiring', <String, Object?>{'pid': pid}));
      unawaited(wire.close());
      return;
    }
    if (_retiring) {
      wire.send(
        schedMessage('refuse', <String, Object?>{
          'why': 'retiring',
          'proto': kSchedProtocol,
          'generation': generation,
        }),
      );
      unawaited(wire.close());
      return;
    }
    final bool delegated = schedDelegates(m['purpose']);
    final int clientGen = m['generation'] is int ? m['generation']! as int : 0;
    if (!delegated && clientGen > generation) {
      wire.send(
        schedMessage('refuse', <String, Object?>{
          'why': 'newer generation $clientGen: retire this daemon',
          'proto': kSchedProtocol,
          'generation': generation,
        }),
      );
      unawaited(wire.close());
      return;
    }
    wire.send(
      schedMessage('welcome', <String, Object?>{
        'proto': kSchedProtocol,
        'generation': generation,
        'pid': pid,
        'session': 's${++_seq}',
        'hash': 'h-$generation',
        if (delegated) 'delegate': kSchedDelegateProtocol,
      }),
    );
  }

  Future<void> close() async {
    SchedEndpoint.deleteIfOurs(stateDir, token);
    for (final SchedWire w in _wires) {
      await w.close();
    }
    await server.close();
  }
}

void _git(Directory repo, List<String> args) {
  final Map<String, String> env = <String, String>{
    for (final MapEntry<String, String> e in Platform.environment.entries)
      if (!e.key.startsWith('GIT_')) e.key: e.value,
  };
  final ProcessResult r = Process.runSync(
    'git',
    <String>[
      '-c',
      'user.name=test',
      '-c',
      'user.email=test@example.invalid',
      '-c',
      'commit.gpgsign=false',
      ...args,
    ],
    workingDirectory: repo.path,
    environment: env,
    includeParentEnvironment: false,
  );
  expect(r.exitCode, 0, reason: 'git ${args.join(' ')}: ${r.stderr}');
}

/// Initializes a minimal git repo at [root] whose `origin/develop` records
/// [generation] in `fushi/tool/sched/sched_generation.json`.
String _makeReleasedRepo(Directory root, int generation) {
  final String toolDir = '${root.path}/fushi/tool';
  File('$toolDir/$kSchedGenerationFile')
    ..createSync(recursive: true)
    ..writeAsStringSync(
      '${jsonEncode(<String, Object?>{'generation': generation, 'behaviourHash': 'h-$generation'})}\n',
    );
  _git(root, <String>['init', '-q']);
  _git(root, <String>['add', 'fushi']);
  _git(root, <String>['commit', '-q', '-m', 'gen $generation']);
  _git(root, <String>['update-ref', 'refs/remotes/origin/develop', 'HEAD']);
  return toolDir;
}

Future<void> _sendRetireReleased(Directory stateDir, int generation) async {
  final SchedEndpoint ep = SchedEndpoint.readRequired(stateDir);
  final SchedWire wire = SchedWire(
    await Socket.connect(InternetAddress.loopbackIPv4, ep.port),
  );
  wire.send(
    schedMessage('hello', <String, Object?>{
      'proto': kSchedProtocol,
      'generation': generation,
      'token': ep.token,
      'pid': pid,
      'purpose': kSchedRetireReleased,
    }),
  );
  final Map<String, Object?> reply = await wire.messages.first;
  await wire.close();
  expect(reply['t'], 'retiring');
}

void main() {
  late Directory tmp;
  late Directory sharedState;
  final List<_FakeDaemon> fakes = <_FakeDaemon>[];
  final List<SchedDaemon> realDaemons = <SchedDaemon>[];
  final List<SchedClient> clients = <SchedClient>[];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('sched_client_upgrade_');
    sharedState = Directory('${tmp.path}/sched');
  });

  tearDown(() async {
    for (final SchedClient c in clients) {
      await c.close();
    }
    clients.clear();
    for (final SchedDaemon d in realDaemons) {
      await d.stop();
    }
    realDaemons.clear();
    for (final _FakeDaemon d in fakes) {
      await d.close();
    }
    fakes.clear();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<_FakeDaemon> startFake({
    required int generation,
    bool released = true,
  }) async {
    final _FakeDaemon d = await _FakeDaemon.start(
      stateDir: sharedState,
      generation: generation,
      released: released,
    );
    fakes.add(d);
    return d;
  }

  SchedScope clientScope({SchedReleased? released}) => SchedScope(
    stateDir: sharedState,
    heavyDir: tmp,
    shared: true,
    leads: false,
    why: 'formerly released checkout',
    released: released,
  );

  SchedLeaseRequest leaseReq(String label) => SchedLeaseRequest(
    kind: HeavyKind.test,
    label: label,
    cwd: tmp.path,
    worktreeRoot: null,
    bookMb: 1000,
    capMb: 1000,
    worktreeExclusive: false,
    compile: null,
  );

  group('SchedDelegateLink', () {
    test('upgrades a released older-generation shared daemon when a newer '
        'released generation is registered', () async {
      final _FakeDaemon oldDaemon = await startFake(
        generation: kSchedGeneration - 1,
        released: true,
      );
      _FakeDaemon? newDaemon;
      int ensured = 0;
      final List<String> logs = <String>[];

      final SchedDelegateHello hello = await SchedDelegateLink(
        heavyDir: tmp,
        toolDir: tmp.path,
        environment: const <String, String>{},
        distConfig: null,
        log: logs.add,
        released: (String _) =>
            (generation: kSchedGeneration, behaviourHash: 'new-hash'),
        ensureReleased:
            ({
              required String toolDir,
              required Directory heavyDir,
              required Map<String, String> environment,
              required String? distConfig,
              void Function(String line)? log,
            }) async {
              ensured++;
              await oldDaemon.close();
              newDaemon = await startFake(
                generation: kSchedGeneration,
                released: true,
              );
            },
      ).link();
      if (hello.client != null) clients.add(hello.client!);

      expect(ensured, 1, reason: 'must launch the newer registered generation');
      expect(hello.client, isNotNull);
      expect(hello.generation, kSchedGeneration);
      expect(newDaemon, isNotNull);
      expect(oldDaemon.hellos, isEmpty);
      expect(logs.join('\n'), contains('older than the released generation'));
    });

    test('does not call ensureReleased when the running released daemon is '
        'already at or newer than the registered generation', () async {
      for (final int runningGen in <int>[
        kSchedGeneration,
        kSchedGeneration + 2,
      ]) {
        final _FakeDaemon running = await startFake(
          generation: runningGen,
          released: true,
        );
        int ensured = 0;
        final SchedDelegateHello hello = await SchedDelegateLink(
          heavyDir: tmp,
          toolDir: tmp.path,
          environment: const <String, String>{},
          distConfig: null,
          released: (String _) =>
              (generation: kSchedGeneration, behaviourHash: 'h'),
          ensureReleased:
              ({
                required String toolDir,
                required Directory heavyDir,
                required Map<String, String> environment,
                required String? distConfig,
                void Function(String line)? log,
              }) async => ensured++,
        ).link();
        if (hello.client != null) clients.add(hello.client!);
        expect(ensured, 0, reason: 'runningGen=$runningGen');
        expect(hello.generation, runningGen);
        await running.close();
      }
    });

    test('does not loop when ensureReleased leaves the old generation running, '
        'falls back with a logged error when it fails while old daemon lives, '
        'and reports the error when nothing answers', () async {
      final _FakeDaemon oldDaemon = await startFake(
        generation: kSchedGeneration - 1,
        released: true,
      );

      // 1. ensureReleased succeeds without replacing the old daemon: no loop.
      int ensuredNoOp = 0;
      final SchedDelegateHello keptNoOp = await SchedDelegateLink(
        heavyDir: tmp,
        toolDir: tmp.path,
        environment: const <String, String>{},
        distConfig: null,
        released: (String _) =>
            (generation: kSchedGeneration, behaviourHash: 'h'),
        ensureReleased:
            ({
              required String toolDir,
              required Directory heavyDir,
              required Map<String, String> environment,
              required String? distConfig,
              void Function(String line)? log,
            }) async => ensuredNoOp++,
      ).link();
      if (keptNoOp.client != null) clients.add(keptNoOp.client!);
      expect(ensuredNoOp, 1);
      expect(keptNoOp.client, isNotNull);
      expect(keptNoOp.generation, kSchedGeneration - 1);

      // 2. ensureReleased throws while old daemon is still healthy: log + keep.
      int ensuredFailAlive = 0;
      final List<String> logs = <String>[];
      final SchedDelegateHello keptOnError = await SchedDelegateLink(
        heavyDir: tmp,
        toolDir: tmp.path,
        environment: const <String, String>{},
        distConfig: null,
        log: logs.add,
        released: (String _) =>
            (generation: kSchedGeneration, behaviourHash: 'h'),
        ensureReleased:
            ({
              required String toolDir,
              required Directory heavyDir,
              required Map<String, String> environment,
              required String? distConfig,
              void Function(String line)? log,
            }) async {
              ensuredFailAlive++;
              throw StateError('export failed');
            },
      ).link();
      if (keptOnError.client != null) clients.add(keptOnError.client!);
      expect(ensuredFailAlive, 1);
      expect(keptOnError.client, isNotNull);
      expect(keptOnError.generation, kSchedGeneration - 1);
      expect(logs.join('\n'), contains('export failed'));

      // 3. ensureReleased throws after retiring / with no answering daemon:
      //    surface the start error instead of swallowing it or retrying twice.
      int ensuredFailGone = 0;
      final SchedDelegateHello failed = await SchedDelegateLink(
        heavyDir: tmp,
        toolDir: tmp.path,
        environment: const <String, String>{},
        distConfig: null,
        released: (String _) =>
            (generation: kSchedGeneration, behaviourHash: 'h'),
        ensureReleased:
            ({
              required String toolDir,
              required Directory heavyDir,
              required Map<String, String> environment,
              required String? distConfig,
              void Function(String line)? log,
            }) async {
              ensuredFailGone++;
              await oldDaemon.close();
              throw StateError('compile failed');
            },
      ).link();
      expect(ensuredFailGone, 1);
      expect(failed.client, isNull);
      expect(failed.why, contains('compile failed'));
    });

    test('honors FUSHI_CLOUD_BASE from environment when reading registered '
        'generation', () async {
      final String wtTool = _makeReleasedRepo(
        Directory('${tmp.path}/wt')..createSync(),
        kSchedGeneration,
      );
      _makeReleasedRepo(
        Directory('${tmp.path}/base/seed')..createSync(recursive: true),
        kSchedGeneration + 1,
      );
      final Map<String, String> env = <String, String>{
        kSchedDeployedBaseEnv: '${tmp.path}/base',
      };
      expect(
        schedReadReleased(wtTool, environment: env)?.generation,
        kSchedGeneration + 1,
      );

      final _FakeDaemon oldDaemon = await startFake(
        generation: kSchedGeneration,
        released: true,
      );
      int ensured = 0;
      final SchedDelegateHello hello = await SchedDelegateLink(
        heavyDir: tmp,
        toolDir: wtTool,
        environment: env,
        distConfig: null,
        ensureReleased:
            ({
              required String toolDir,
              required Directory heavyDir,
              required Map<String, String> environment,
              required String? distConfig,
              void Function(String line)? log,
            }) async {
              ensured++;
              await oldDaemon.close();
              await startFake(generation: kSchedGeneration + 1, released: true);
            },
      ).link();
      if (hello.client != null) clients.add(hello.client!);
      expect(ensured, 1);
      expect(hello.generation, kSchedGeneration + 1);
    });
  });

  group('schedConnectAsClient', () {
    test('upgrades a released older-generation shared daemon when registered '
        'generation is higher, retiring smoothly without dropping in-flight '
        'or queued work', () async {
      final SchedDaemon oldDaemon = SchedDaemon(
        stateDir: sharedState..createSync(recursive: true),
        heavyDir: tmp,
        environment: <String, String>{'FUSHI_HEAVY_DIR': tmp.path},
        place: schedPlace,
        remotes: (String _) => const <SchedRemoteEntry>[],
        localExecutables: () async => const <String>{},
        localSlots: 1,
        budgetUnlimited: true,
        released: true,
        stepProcessesWhy: () => null,
      );
      await oldDaemon.start();
      realDaemons.add(oldDaemon);

      // 1. Client A holds an in-flight lease on the old daemon.
      final SchedClient clientA = await schedConnectAt(
        sharedState,
        purpose: 'in-flight',
      );
      clients.add(clientA);
      final SchedLease inFlight = await clientA.lease(leaseReq('in-flight'));

      // 2. Client B queues a lease behind Client A on the old daemon (via
      //    SchedEntry so it sends sinceMs and reconnects on retiring handover).
      int registeredGen = kSchedGeneration;
      _FakeDaemon? newDaemon;
      int ensured = 0;
      Future<void> upgrade({
        required String toolDir,
        required Directory heavyDir,
        required Map<String, String> environment,
        required String? distConfig,
        void Function(String line)? log,
      }) async {
        ensured++;
        await _sendRetireReleased(sharedState, kSchedGeneration + 1);
        newDaemon = await startFake(
          generation: kSchedGeneration + 1,
          released: true,
        );
      }

      final SchedEntry entryB = await SchedEntry.open(
        'queued',
        connect: () => schedConnectAsClient(
          state: sharedState,
          scope: clientScope(
            released: (generation: registeredGen, behaviourHash: 'h'),
          ),
          toolDir: tmp.path,
          purpose: 'queued',
          env: const <String, String>{},
          distConfig: null,
          ensureReleased: upgrade,
        ),
      );
      final Completer<void> queued = Completer<void>();
      final Future<SchedLease> queuedLease = entryB.lease(
        leaseReq('queued'),
        onQueue: (SchedQueued _) {
          if (!queued.isCompleted) queued.complete();
        },
      );
      await queued.future.timeout(const Duration(seconds: 10));
      expect(ensured, 0, reason: 'old daemon matched registered generation');

      // 3. A newer generation is now registered; only an old checkout
      //    (gen kSchedGeneration, scope.leads == false) connects.
      registeredGen = kSchedGeneration + 1;
      final List<String> logs = <String>[];
      final SchedClient clientC = await schedConnectAsClient(
        state: sharedState,
        scope: clientScope(
          released: (generation: registeredGen, behaviourHash: 'h-new'),
        ),
        toolDir: tmp.path,
        purpose: 'old-checkout',
        env: const <String, String>{},
        distConfig: null,
        log: logs.add,
        ensureReleased: upgrade,
      );
      clients.add(clientC);

      expect(ensured, 1, reason: 'must launch the newer registered generation');
      expect((await clientC.status()).lines, <String>[
        'gen:${kSchedGeneration + 1}',
      ]);
      expect(oldDaemon.retiring, isTrue);
      expect(logs.join('\n'), contains('older than the released generation'));

      // Client B's queued lease was handed over (not dropped) to the new gen.
      final SchedLease handedLease = await queuedLease.timeout(
        const Duration(seconds: 10),
      );
      expect(
        newDaemon!.leases.map((Map<String, Object?> m) => m['label']),
        <Object?>['queued'],
      );
      await handedLease.release();
      await entryB.close();

      // Client A's in-flight lease stayed alive on the retiring daemon until
      // released, and the old daemon exits cleanly once it finishes.
      expect(clientA.lost, isFalse);
      await inFlight.release();
      await oldDaemon.done.timeout(const Duration(seconds: 10));
      realDaemons.remove(oldDaemon);
    });

    test('does not call ensureReleased when running released daemon is at or '
        'above registered generation', () async {
      for (final int runningGen in <int>[
        kSchedGeneration,
        kSchedGeneration + 2,
      ]) {
        final _FakeDaemon running = await startFake(
          generation: runningGen,
          released: true,
        );
        int ensured = 0;
        final SchedClient client = await schedConnectAsClient(
          state: sharedState,
          scope: clientScope(
            released: (generation: kSchedGeneration, behaviourHash: 'h'),
          ),
          toolDir: tmp.path,
          purpose: 'test',
          env: const <String, String>{},
          distConfig: null,
          ensureReleased:
              ({
                required String toolDir,
                required Directory heavyDir,
                required Map<String, String> environment,
                required String? distConfig,
                void Function(String line)? log,
              }) async => ensured++,
        );
        clients.add(client);
        expect(ensured, 0, reason: 'runningGen=$runningGen');
        expect((await client.status()).lines, <String>['gen:$runningGen']);
        await running.close();
      }
    });

    test('does not loop when ensureReleased leaves old daemon, falls back with '
        'logged error when old daemon stays healthy, and throws when nothing '
        'compatible answers', () async {
      final _FakeDaemon oldDaemon = await startFake(
        generation: kSchedGeneration,
        released: true,
      );
      final SchedScope scope = clientScope(
        released: (generation: kSchedGeneration + 1, behaviourHash: 'h-new'),
      );

      // 1. ensureReleased leaves the old generation running: called once, no loop.
      int ensuredNoOp = 0;
      final SchedClient kept = await schedConnectAsClient(
        state: sharedState,
        scope: scope,
        toolDir: tmp.path,
        purpose: 'test',
        env: const <String, String>{},
        distConfig: null,
        ensureReleased:
            ({
              required String toolDir,
              required Directory heavyDir,
              required Map<String, String> environment,
              required String? distConfig,
              void Function(String line)? log,
            }) async => ensuredNoOp++,
      );
      clients.add(kept);
      expect(ensuredNoOp, 1);
      expect((await kept.status()).lines, <String>['gen:$kSchedGeneration']);

      // 2. ensureReleased throws while old compatible daemon is still healthy:
      //    log the error and fall back so work is not dropped.
      int ensuredFailAlive = 0;
      final List<String> logs = <String>[];
      final SchedClient fallback = await schedConnectAsClient(
        state: sharedState,
        scope: scope,
        toolDir: tmp.path,
        purpose: 'test',
        env: const <String, String>{},
        distConfig: null,
        log: logs.add,
        ensureReleased:
            ({
              required String toolDir,
              required Directory heavyDir,
              required Map<String, String> environment,
              required String? distConfig,
              void Function(String line)? log,
            }) async {
              ensuredFailAlive++;
              throw StateError('export broken');
            },
      );
      clients.add(fallback);
      expect(ensuredFailAlive, 1);
      expect((await fallback.status()).lines, <String>[
        'gen:$kSchedGeneration',
      ]);
      expect(logs.join('\n'), contains('export broken'));

      // 3. ensureReleased throws and no daemon answers: throws with the cause.
      await oldDaemon.close();
      int ensuredFailNone = 0;
      await expectLater(
        schedConnectAsClient(
          state: sharedState,
          scope: scope,
          toolDir: tmp.path,
          purpose: 'test',
          env: const <String, String>{},
          distConfig: null,
          ensureReleased:
              ({
                required String toolDir,
                required Directory heavyDir,
                required Map<String, String> environment,
                required String? distConfig,
                void Function(String line)? log,
              }) async {
                ensuredFailNone++;
                throw StateError('compile broken');
              },
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('compile broken'),
          ),
        ),
      );
      expect(ensuredFailNone, 1);

      // 4. ensureReleased throws while running daemon is older than this
      //    client's kSchedGeneration: incompatible, must throw with the cause.
      final _FakeDaemon tooOld = await startFake(
        generation: kSchedGeneration - 1,
        released: true,
      );
      int ensuredFailTooOld = 0;
      await expectLater(
        schedConnectAsClient(
          state: sharedState,
          scope: scope,
          toolDir: tmp.path,
          purpose: 'test',
          env: const <String, String>{},
          distConfig: null,
          ensureReleased:
              ({
                required String toolDir,
                required Directory heavyDir,
                required Map<String, String> environment,
                required String? distConfig,
                void Function(String line)? log,
              }) async {
                ensuredFailTooOld++;
                throw StateError('newer failed to boot');
              },
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            allOf(
              contains('newer failed to boot'),
              contains('older generation'),
            ),
          ),
        ),
      );
      expect(ensuredFailTooOld, 1);
      await tooOld.close();
    });
  });

  test('schedScope records the newest released generation on the returned '
      'scope for client connections', () {
    const SchedReleased newer = (
      generation: kSchedGeneration + 1,
      behaviourHash: 'h-next',
    );
    final SchedScope s = schedScope(
      environment: const <String, String>{
        'HOME': '/home/u',
        'LOCALAPPDATA': r'C:\L',
      },
      toolDir: r'D:\wt\fushi\tool',
      released: (String _) => <SchedReleasedSource>[
        (record: newer, toolDir: r'D:\wt\fushi\tool'),
      ],
      formerly: (String _) => <SchedReleased>[
        newer,
        (generation: kSchedGeneration, behaviourHash: 'h-mine'),
      ],
      behaviourHash: (String _) => 'h-mine',
    );
    expect((s.shared, s.leads, s.released), (true, false, newer));
  });
}
