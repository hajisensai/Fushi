// Guards tool/sched/sched_dist_job.dart (the client-side job executor) with
// an in-memory scheduler client that plays scripted events, and
// tool/sched/sched_local_runner.dart with one real `dart test` process.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_client.dart';
import '../../tool/sched/sched_dist_job.dart';
import '../../tool/sched/sched_local_checkouts.dart';
import '../../tool/sched/sched_local_runner.dart';
import '../../tool/sched/sched_local_task.dart';
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_work.dart';
import '../../tool/test_flow/dist_node_fault.dart';
import '../../tool/test_flow/dist_plan.dart';
import '../../tool/test_flow/git_bash.dart';
import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/heavy_exit_codes.dart' show kHeavyRedExit;
import '../../tool/test_flow/heavy_job.dart';
import '../../tool/test_flow/hosted_queue.dart';
import '../../tool/local_gate.dart' show GateVerdict, verdictFromReds;
import '../../tool/test_flow/local_gate_baseline.dart';
import '../../tool/test_flow/suite_reads.dart' show kSuiteReadsEvent;
import '../../tool/test_flow/suite_results.dart' show SuiteMemory;
import '../../tool/test_flow/suite_timings.dart' show kSuiteTimingsPath;
import '../helpers/real_until.dart';
import '../helpers/suite_checkout.dart';

// ------------------------------------------------------------ fake client

class FakeHandle implements SchedJobHandle {
  FakeHandle(this.request, this.id);

  final SchedJobRequest request;
  @override
  final String id;
  final StreamController<SchedJobEvent> _events =
      StreamController<SchedJobEvent>();
  final List<({String task, int? exitCode})> localDones =
      <({String task, int? exitCode})>[];
  final List<({List<SchedUnit> units, Map<int, String> avoid})> mores =
      <({List<SchedUnit> units, Map<int, String> avoid})>[];
  bool cancelled = false;

  void Function(String task, int? exitCode)? onLocalDone;
  void Function(List<SchedUnit> units, Map<int, String> avoid)? onMore;

  void emit(SchedJobEvent e) {
    if (!_events.isClosed) _events.add(e);
  }

  /// Plays one remote batch of [units] on [node] whose suites [red] fail.
  void remoteBatch(
    String task,
    String node,
    List<int> units, {
    Set<String> red = const <String>{},
    List<String> extraLines = const <String>[],
  }) {
    final List<String> files = <String>[for (final int u in units) pathOf(u)];
    emit(SchedRemoteStarted(task: task, node: node, slot: 0, units: units));
    for (final String l in <String>[
      ...suiteEvents(files, red: red),
      ...extraLines,
    ]) {
      emit(SchedRemoteLine(task, l));
    }
    emit(
      SchedRemoteDone(
        task: task,
        node: node,
        exitCode: files.any(red.contains) ? 1 : 0,
        ran: const Duration(seconds: 3),
      ),
    );
  }

  String pathOf(int unit) {
    for (final SchedUnit u in <SchedUnit>[
      ...request.units,
      for (final ({List<SchedUnit> units, Map<int, String> avoid}) m in mores)
        ...m.units,
    ]) {
      if (u.id == unit) return u.path;
    }
    throw StateError('no unit $unit');
  }

  List<int> get unitIds => <int>[for (final SchedUnit u in request.units) u.id];

  int idOf(String path) =>
      request.units.firstWhere((SchedUnit u) => u.path == path).id;

  @override
  Stream<SchedJobEvent> get events => _events.stream;

  @override
  bool localBegan(String task) => true;

  /// Null: a scheduler from before kSchedGiveBackGeneration.
  void Function(String task, bool noCopies)? onGiveBack;

  @override
  bool giveBack(String task, {bool noCopies = false}) {
    onGiveBack?.call(task, noCopies);
    return onGiveBack != null;
  }

  @override
  void localDone(
    String task, {
    int? exitCode,
    Duration? ran,
    int? peakMb,
    Duration? cpu,
    String? infra,
  }) {
    localDones.add((task: task, exitCode: exitCode));
    onLocalDone?.call(task, exitCode);
  }

  @override
  void more(List<SchedUnit> units, {Map<int, String> avoid = const {}}) {
    mores.add((units: units, avoid: avoid));
    onMore?.call(units, avoid);
  }

  @override
  void cancel() {
    cancelled = true;
    unawaited(_events.close());
  }

  /// Ends the event stream without a SchedJobEnded (the scheduler went
  /// quiet about the job).
  void close() => unawaited(_events.close());
}

class FakeClient implements SchedClient {
  FakeClient(this.onSubmit);

  final void Function(FakeHandle handle) onSubmit;
  final List<FakeHandle> handles = <FakeHandle>[];

  @override
  String? get off => null;

  @override
  bool get lost => false;

  @override
  set since(DateTime? at) {}

  @override
  bool get handedOver => false;

  @override
  Future<SchedLease> lease(
    SchedLeaseRequest request, {
    void Function(SchedQueued update)? onQueue,
  }) => throw UnimplementedError();

  @override
  SchedJobHandle submit(SchedJobRequest request) {
    final FakeHandle h = FakeHandle(request, 'job${handles.length + 1}');
    handles.add(h);
    onSubmit(h);
    return h;
  }

  @override
  Future<SchedStatus> status() async => const SchedStatus(<String>[]);

  @override
  Future<List<Set<String>>> placeable(SchedPlaceableRequest request) =>
      throw UnimplementedError();

  @override
  Future<void> close() async {}
}

// ------------------------------------------------------------ fake local

class FakeLocalBatch implements SchedLocalBatch {
  final Completer<SchedLocalRun> _done = Completer<SchedLocalRun>();
  @override
  Future<SchedLocalRun> get done => _done.future;
  bool cancelledHere = false;

  @override
  Future<void> cancel() async {
    cancelledHere = true;
    if (!_done.isCompleted) {
      _done.complete(
        const SchedLocalRun(
          exitCode: -1,
          lines: <String>[],
          cancelled: true,
          infraError: 'cancelled',
        ),
      );
    }
  }
}

class FakeLocal implements SchedLocalExecutor {
  FakeLocal({
    this.red = const <String>{},
    this.hang = false,
    this.infra,
    this.coverage,
    this.prepareError,
    this.abortAfter,
    this.stalled = false,
    this.gone,
    this.goneTimes = 1,
    this.infraAfterTests = false,
  });

  /// With [infra]: its tests had reported by then.
  final bool infraAfterTests;

  /// The test process of this suite dies before it loads, in so many batches
  /// (the others go on).
  final String? gone;
  final int goneTimes;

  final Set<String> red;

  /// Every batch's runner dies (exit 255) after reporting this many suites:
  /// no done event, the rest never started (BUG-6030).
  final int? abortAfter;
  final bool stalled;

  /// Batches run until cancelled.
  final bool hang;

  /// Every batch ends with this infrastructure error.
  final String? infra;

  /// lcov per batch.
  final String? coverage;
  final String? prepareError;
  int prepares = 0;
  final List<SchedLocalBatchRequest> started = <SchedLocalBatchRequest>[];
  void Function(SchedLocalBatchRequest request)? onStart;

  /// What getting ready does first, under that bound on the worktree lock.
  Future<void> Function(Duration? lockWaitMax)? onPrepare;

  /// prepare() waits for this when set.
  Completer<void>? prepareGate;

  @override
  Future<String?> prepare(
    void Function(String line) log, {
    Duration? lockWaitMax,
  }) async {
    prepares++;
    await onPrepare?.call(lockWaitMax);
    await prepareGate?.future;
    return prepareError;
  }

  @override
  SchedLocalBatch start(SchedLocalBatchRequest request) {
    started.add(request);
    final FakeLocalBatch b = FakeLocalBatch();
    final bool diesHere =
        gone != null &&
        started.length <= goneTimes &&
        request.files.any((String f) => f.endsWith(gone!));
    if (!hang) {
      scheduleMicrotask(() {
        if (b._done.isCompleted) return;
        b._done.complete(
          SchedLocalRun(
            exitCode: diesHere
                ? 1
                : abortAfter != null
                ? 255
                : infra != null || request.files.any(red.contains)
                ? 1
                : 0,
            lines: diesHere
                ? goneEvents(request.files, gone!)
                : stalled
                ? stalledEvents(request.files, red)
                : infra != null
                ? (infraAfterTests
                      ? (suiteEvents(request.files, red: red)..removeLast())
                      : const <String>[])
                : abortAfter != null
                ? (suiteEvents(
                    request.files.take(abortAfter!).toList(),
                    red: red,
                  )..removeLast())
                : suiteEvents(request.files, red: red),
            infraError: infra,
            coverage: coverage == null ? const <String>[] : <String>[coverage!],
            peakMb: 321,
          ),
        );
      });
    }
    onStart?.call(request);
    return b;
  }
}

/// One checkout for local batches that find the worktree taken, or none.
class FakeCopies implements SchedLocalCopies {
  FakeCopies(
    this.executor, {
    this.error,
    this.hang = false,
    this.ready = true,
    this.frees = true,
  });

  /// The worktree is free once one was asked for.
  final bool frees;

  /// Free as it is, without getting one ready first.
  final bool ready;

  final FakeLocal? executor;
  final String? error;

  /// Getting it ready takes until it is stopped.
  final bool hang;
  void Function()? onNone;
  bool asked = false;
  bool stopped = false;
  int released = 0;

  @override
  Future<({SchedLocalCheckout checkout, SchedLocalExecutor executor})?> take({
    required Map<String, String> environment,
    required void Function(Future<void> Function() stop) running,
    required void Function(String line) log,
    bool onlyReady = false,
  }) async {
    if (onlyReady && !ready) return null;
    asked = true;
    if (hang) {
      final Completer<void> end = Completer<void>();
      running(() async {
        stopped = true;
        end.complete();
      });
      await end.future;
      throw const SchedCheckoutError('ended');
    }
    if (executor == null) {
      if (frees) onNone?.call();
      if (error != null) throw SchedCheckoutError(error!);
      return null;
    }
    return (
      checkout: SchedLocalCheckout(0, '/own/0', () => released++),
      executor: executor!,
    );
  }
}

// ------------------------------------------------------------ helpers

/// Events of [files] where the process of [gone] died before it loaded.
List<String> goneEvents(List<String> files, String gone) => <String>[
  '{"type":"start"}',
  for (int i = 0; i < files.length; i++) ...<String>[
    jsonEncode(<String, Object?>{
      'type': 'suite',
      'suite': <String, Object?>{'id': i, 'path': files[i]},
    }),
    if (files[i].endsWith(gone)) ...<String>[
      jsonEncode(<String, Object?>{
        'type': 'testStart',
        'test': <String, Object?>{
          'id': 100 + i,
          'name': 'loading ${files[i]}',
          'suiteID': i,
        },
      }),
      jsonEncode(<String, Object?>{
        'type': 'error',
        'testID': 100 + i,
        'error':
            'Failed to load "${files[i]}": '
            'Connection closed before test suite loaded.',
        'isFailure': false,
      }),
      '{"type":"testDone","testID":${100 + i},"result":"error","hidden":false,"skipped":false}',
    ] else ...<String>[
      '{"type":"group","group":{"suiteID":$i,"parentID":null,"testCount":1}}',
      jsonEncode(<String, Object?>{
        'type': 'testStart',
        'test': <String, Object?>{'id': 100 + i, 'name': 'works', 'suiteID': i},
      }),
      '{"type":"testDone","testID":${100 + i},"result":"success","hidden":false,"skipped":false}',
    ],
  ],
  '{"type":"done","success":false}',
];

/// `flutter test --reporter json` events of [files], one test each.
List<String> suiteEvents(
  List<String> files, {
  Set<String> red = const <String>{},
}) {
  final List<String> out = <String>[
    jsonEncode(<String, Object?>{'type': 'start', 'protocolVersion': '0.1.1'}),
  ];
  for (int i = 0; i < files.length; i++) {
    final String f = files[i];
    final int test = 100 + i;
    out
      ..add(
        jsonEncode(<String, Object?>{
          'type': 'suite',
          'suite': <String, Object?>{'id': i, 'platform': 'vm', 'path': f},
        }),
      )
      ..add(
        jsonEncode(<String, Object?>{
          'type': 'testStart',
          'test': <String, Object?>{'id': test, 'name': 'works', 'suiteID': i},
        }),
      );
    if (red.contains(f)) {
      out.add(
        jsonEncode(<String, Object?>{
          'type': 'error',
          'testID': test,
          'error': 'boom in $f',
          'stackTrace': '',
          'isFailure': true,
        }),
      );
    }
    out.add(
      jsonEncode(<String, Object?>{
        'type': 'testDone',
        'testID': test,
        'result': red.contains(f) ? 'failure' : 'success',
        'hidden': false,
        'skipped': false,
      }),
    );
  }
  out.add(
    jsonEncode(<String, Object?>{
      'type': 'done',
      'success': !files.any(red.contains),
    }),
  );
  return out;
}

/// Two complete suites, a hung loader, and one file never launched.
List<String> stalledEvents(List<String> files, Set<String> red) {
  final List<String> events = suiteEvents(files.take(2).toList(), red: red)
    ..removeLast();
  for (int i = 1; i >= 0; i--) {
    events.insert(
      2 + i * 3,
      jsonEncode({
        'type': 'group',
        'group': {'suiteID': i, 'parentID': null, 'testCount': 1},
      }),
    );
  }
  return events
    ..add(
      jsonEncode({
        'type': 'suite',
        'suite': {'id': 2, 'platform': 'vm', 'path': files[2]},
      }),
    )
    ..add(
      jsonEncode({
        'type': 'testStart',
        'test': {'id': 102, 'name': 'loading ${files[2]}', 'suiteID': 2},
      }),
    )
    ..add(
      jsonEncode({
        'type': 'error',
        'testID': 102,
        'isFailure': false,
        'error': 'loader stalled',
        'stackTrace': '',
      }),
    );
}

String coverageLine(String lcov) => jsonEncode(<String, Object?>{
  'type': 'fushiCoverage',
  'lcov': base64.encode(utf8.encode(lcov)),
});

late Directory tmp;
late String repo;

/// A checkout with `packages/demo` (a Flutter package: coverage allowed)
/// holding [suites] plus a Linux-only suite when [linux].
void makeRepo({bool linux = false}) {
  final Directory pkg = Directory('$repo/packages/demo/test')
    ..createSync(recursive: true);
  File('$repo/packages/demo/pubspec.yaml').writeAsStringSync(
    'name: demo\ndependencies:\n  flutter:\n    sdk: flutter\n',
  );
  for (final String n in <String>['a', 'b', 'c', 'd']) {
    File(
      '${pkg.path}/${n}_test.dart',
    ).writeAsStringSync('void main() {}\n// $n\n');
  }
  if (linux) {
    File(
      '${pkg.path}/l_test.dart',
    ).writeAsStringSync("@TestOn('linux')\nlibrary;\nvoid main() {}\n");
  }
}

SchedTestJobSpec spec({
  bool watchGreen = false,
  bool assistHosted = false,
  bool remote = true,
  bool coverage = false,
  bool noLocal = false,
  bool worktreeOnly = false,
  Set<String>? nodes,
}) => SchedTestJobSpec(
  worktreeOnly: worktreeOnly,
  assistHosted: assistHosted,
  watchGreen: watchGreen,
  repoRoot: repo,
  package: 'packages/demo',
  remoteAllowed: remote,
  coverage: coverage,
  coverageOut: '$repo/out/lcov.info',
  noLocal: noLocal,
  nodes: nodes,
  localBookMb: 4000,
  localCapMb: 8000,
  label: 'flutter test (demo)',
  outputDir: '$repo/run',
);

Future<SchedJobSource?> fakeSource(
  String root,
  void Function(String line) log,
) async {
  log('snapshot c0ffee (fake)');
  return SchedJobSource(
    snapshot: SchedSnapshot(
      repoRoot: root,
      commit: 'c0ffee0000000000000000000000000000000000',
      base: 'base',
      tree: 'tree',
    ),
    flutterVersion: '3.50.0',
  );
}

/// The job's printed lines (stdout and stderr together, in order).
final List<String> printed = <String>[];

Future<int> runTest(
  FakeClient client,
  SchedTestJobSpec s, {
  SchedLocalExecutor? local,
  Map<String, DistPlatform> platforms = const <String, DistPlatform>{},
  File? faults,
}) => runSchedTestJob(
  client,
  s,
  platforms: platforms,
  faults: faults,
  out: printed.add,
  err: printed.add,
  local: local ?? FakeLocal(),
  source: fakeSource,
).timeout(const Duration(seconds: 20));

List<Map<String, Object?>> batches() => <Map<String, Object?>>[
  for (final String l in File('$repo/run/batches.jsonl').readAsLinesSync())
    jsonDecode(l) as Map<String, Object?>,
];

String runLog() => File('$repo/run/run.log').readAsStringSync();

/// What a local run of [repo] that writes its build/ gets in its
/// environment: the worktree lock's holder, unless this test runs where no
/// worktree lock is taken (CI, FUSHI_HEAVY=off).
String? lockHolderFor(String root) =>
    heavyWorktreeLockSkipReason(Platform.environment, root) == null
    ? root
    : null;

void main() {
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('sched_dist_job_');
    repo = tmp.path.replaceAll(r'\', '/');
    printed.clear();
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // A process still closing a file: the temp dir only costs disk.
    }
  });

  group('test plan', () {
    test("a suite's weight is its measured time, or a guess on the same scale "
        'that says it is one (BUG-6502)', () {
      makeRepo();
      File('$repo/fushi/$kSuiteTimingsPath')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'suites': <String, int>{
              'test/known_test.dart': 1000,
              'test/other_test.dart': 3000,
            },
          }),
        );
      for (final String name in <String>['known', 'new']) {
        File('$repo/fushi/test/${name}_test.dart')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('void main() {}\n');
      }
      Map<String, (int, bool)> weights(String package) => <String, (int, bool)>{
        for (final DistUnit u in planSchedTest(
          SchedTestJobSpec(
            repoRoot: repo,
            package: package,
            localBookMb: 4000,
            localCapMb: 8000,
            label: 'flutter test',
            outputDir: '$repo/run',
          ),
        ).units)
          u.path: (u.weightMs, u.guessed),
      };
      expect(weights('fushi'), <String, (int, bool)>{
        'test/known_test.dart': (1000 + kDistSuiteOverheadMs, false),
        'test/new_test.dart': (2000 + kDistSuiteOverheadMs, true),
      });
      expect(weights('packages/demo').values.toSet(), <(int, bool)>{
        (2000 + kDistSuiteOverheadMs, true),
      });
    });

    test('--as-hosted: a suite of Windows and macOS once, on Linux', () {
      makeRepo();
      File('$repo/packages/demo/test/p_test.dart').writeAsStringSync(
        'final bool w = Platform.isWindows || Platform.isMacOS;\n'
        'void main() {}\n',
      );
      List<Set<DistPlatform>?> where({required bool asHosted}) =>
          <Set<DistPlatform>?>[
            for (final DistUnit u in planSchedTest(
              SchedTestJobSpec(
                repoRoot: repo,
                package: 'packages/demo',
                asHosted: asHosted,
                paths: const <String>['test/p_test.dart'],
                localBookMb: 4000,
                localCapMb: 8000,
                label: 'flutter test (demo)',
              ),
            ).units)
              u.platforms,
          ];
      expect(where(asHosted: false), hasLength(2));
      expect(where(asHosted: true), <Set<DistPlatform>>[
        <DistPlatform>{DistPlatform.linux},
      ]);
    });

    test('a suite --exclude-tags leaves nothing of is not planned '
        '(2026-12-09: the golden suites "produced no events" and failed '
        'their batch)', () {
      makeRepo();
      File('$repo/packages/demo/test/g_test.dart').writeAsStringSync(
        // Split so the golden-location guard's grep does not take this
        // test file for a golden suite.
        '@Ta'
        "gs(<String>['gold"
        "en'])\nlibrary;\nvoid main() {}\n",
      );
      SchedTestPlan plan(List<String> flutterArgs) => planSchedTest(
        SchedTestJobSpec(
          repoRoot: repo,
          package: 'packages/demo',
          flutterArgs: flutterArgs,
          localBookMb: 4000,
          localCapMb: 8000,
          label: 'flutter test (demo)',
          outputDir: '$repo/run',
        ),
      );
      final SchedTestPlan excluding = plan(<String>[
        '--exclude-tags',
        'golden',
      ]);
      expect(excluding.excluded, <String>['test/g_test.dart']);
      expect(
        excluding.units.map((DistUnit u) => u.path),
        isNot(contains('test/g_test.dart')),
      );
      expect(excluding.units, hasLength(4));
      final SchedTestPlan all = plan(const <String>[]);
      expect(all.excluded, isEmpty);
      expect(
        all.units.map((DistUnit u) => u.path),
        contains('test/g_test.dart'),
      );
    });
  });

  group('test jobs', () {
    test('a batch ended at its limit: the suite that hung is red and not run '
        'again, those without a turn are (2027-01-01: three machines, ten '
        'minutes each)', () async {
      makeRepo();
      Map<String, Object?> test_(
        int id,
        int suite,
        int ms,
      ) => <String, Object?>{
        'type': 'testStart',
        'test': <String, Object?>{'id': id, 'name': 'waits', 'suiteID': suite},
        'time': ms,
      };
      final FakeClient client = FakeClient((FakeHandle h) {
        h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
          h
            ..remoteBatch('t2', 'cloud-2', <int>[
              for (final SchedUnit u in units) u.id,
            ])
            ..emit(const SchedJobDone());
        };
        h.emit(
          SchedRemoteStarted(
            task: 't1',
            node: 'cloud-1',
            slot: 0,
            units: h.unitIds,
          ),
        );
        for (final Map<String, Object?> e in <Map<String, Object?>>[
          <String, Object?>{'type': 'start', 'time': 0},
          <String, Object?>{
            'type': 'suite',
            'suite': <String, Object?>{'id': 0, 'path': '/w/test/a_test.dart'},
            'time': 1,
          },
          test_(1, 0, 35000),
          <String, Object?>{
            'type': 'testDone',
            'testID': 1,
            'result': 'error',
            'hidden': false,
            'skipped': false,
            'time': 609000,
          },
        ]) {
          h.emit(SchedRemoteLine('t1', jsonEncode(e)));
        }
        h
          ..emit(
            const SchedRemoteDone(
              task: 't1',
              node: 'cloud-1',
              exitCode: 143,
              ran: Duration(minutes: 10),
              infra: 'timed out after 10 min and was killed',
            ),
          )
          ..emit(const SchedJobDone());
      });
      expect(await runTest(client, spec()), kHeavyRedExit);
      final FakeHandle h = client.handles.single;
      expect(
        <String>[
          for (final ({List<SchedUnit> units, Map<int, String> avoid}) m
              in h.mores)
            for (final SchedUnit u in m.units) u.path,
        ],
        <String>['test/b_test.dart', 'test/c_test.dart', 'test/d_test.dart'],
        reason: 'not the one that hung',
      );
      expect(runLog(), contains('test/a_test.dart HUNG at "waits"'));
      expect(printed.join('\n'), contains('It hung: still running after'));
    });

    test('code that does not compile ends the job at the first suite that '
        'says so; a gate waits for every suite (2027-01-01: 389 machine '
        'minutes for one line)', () async {
      makeRepo();
      String failed(String suite) => jsonEncode(<String, Object?>{
        'type': 'error',
        'testID': 1,
        'isFailure': false,
        'error':
            'Failed to load "/w/$suite":\nCompilation failed for '
            "testPath=/w/$suite: lib/x.dart:7:3: Error: Expected ';'.\n",
      });
      FakeClient client() => FakeClient((FakeHandle h) {
        final List<int> ids = h.unitIds;
        for (int i = 0; i < 2; i++) {
          h.emit(
            SchedRemoteStarted(
              task: 't$i',
              node: 'cloud-$i',
              slot: 0,
              units: ids.skip(i * 2).take(2).toList(),
            ),
          );
        }
        h
          ..emit(SchedRemoteLine('t0', failed('test/a_test.dart')))
          ..emit(SchedRemoteLine('t1', failed('test/c_test.dart')));
      });
      final FakeClient c = client();
      expect(await runTest(c, spec()), kHeavyRedExit);
      expect(c.handles.single.cancelled, isTrue, reason: 'nothing runs on');
      expect(
        printed.last,
        allOf(
          startsWith('DIST TEST VERDICT: FAILED - the code does not compile'),
          contains("lib/x.dart:7:3: Error: Expected ';'."),
          contains('stopped after 0 of 4'),
        ),
      );
      expect(batches().map((Map<String, Object?> b) => b['outcome']), <String>[
        'lost',
        'lost',
      ]);

      final FakeClient gate = client();
      await expectLater(
        runSchedTestJob(
          gate,
          SchedTestJobSpec(
            repoRoot: repo,
            package: 'packages/demo',
            localBookMb: 4000,
            localCapMb: 8000,
            label: 'flutter test (demo)',
            outputDir: '$repo/run',
            priority: SchedPriority.gate,
          ),
          out: printed.add,
          err: printed.add,
          local: FakeLocal(),
          source: fakeSource,
        ).timeout(const Duration(milliseconds: 300)),
        throwsA(isA<TimeoutException>()),
      );
      expect(gate.handles.single.cancelled, isFalse);
      gate.handles.single.emit(const SchedJobEnded(SchedJobCancelled()));
    });

    test('local batches are worktree-exclusive, held under the worktree '
        'lock (2026-11-30: they were neither)', () async {
      makeRepo();
      final List<bool> lockedDuring = <bool>[];
      final FakeLocal local = FakeLocal()
        ..onStart = (SchedLocalBatchRequest r) {
          // The lock is ours while the batch runs: another holder would
          // have to wait.
          lockedDuring.add(
            File('$repo/.codex-test/heavy/worktree.lock').existsSync(),
          );
        };
      final FakeClient client = FakeClient((FakeHandle h) {
        h.onLocalDone = (String task, int? code) =>
            h.emit(const SchedJobDone());
        h.emit(
          SchedRunLocal(
            task: 't1',
            units: h.unitIds,
            slot: 0,
            childEnvironment: const <String, String>{'FUSHI_HEAVY_LEASE': '1'},
          ),
        );
      });
      expect(await runTest(client, spec(remote: false), local: local), 0);
      final FakeHandle h = client.handles.single;
      expect(h.request.worktreeExclusive, isTrue);
      expect(h.request.worktreeRoot, repo);
      final Map<String, String> env = local.started.single.environment;
      expect(env['FUSHI_HEAVY_LEASE'], '1');
      expect(env[kHeavyWorktreeLockEnv], lockHolderFor(repo));
      if (lockHolderFor(repo) != null) expect(lockedDuring, <bool>[true]);
    });

    group('a local batch that finds the worktree taken', () {
      late FakeLocal here;
      late FakeCopies copies;
      late FakeHandle handle;

      /// Ends the other run.
      late void Function() free;

      /// One local batch with the worktree held by another run.
      Future<int> run(
        FakeCopies from, {
        bool held = true,
        SchedTestJobSpec? s,
        void Function(FakeHandle h)? then,
      }) async {
        makeRepo();
        here = FakeLocal();
        copies = from;
        if (held) {
          final HeavyWorktreeLock lock = await takeHeavyWorktreeLock(
            repo,
            'another run',
          );
          addTearDown(lock.release);
          // Only one that waits for it sees this.
          free = lock.release;
          from.onNone = free;
        }
        return runSchedTestJob(
          FakeClient((FakeHandle h) {
            handle = h;
            h.onLocalDone = (String task, int? code) =>
                h.emit(const SchedJobDone());
            h.emit(
              SchedRunLocal(
                task: 't1',
                units: h.unitIds,
                slot: 0,
                childEnvironment: const <String, String>{'G': '1'},
              ),
            );
            then?.call(h);
          }),
          s ?? spec(),
          out: printed.add,
          err: printed.add,
          local: here,
          copies: from,
          source: fakeSource,
        ).timeout(const Duration(seconds: 20));
      }

      bool locks() {
        if (lockHolderFor(repo) != null) return true;
        markTestSkipped('no worktree lock here (CI / FUSHI_HEAVY=off)');
        return false;
      }

      test('runs in a checkout of its own', () async {
        if (!locks()) return;
        final FakeLocal apart = FakeLocal();
        expect(await run(FakeCopies(apart)), 0);
        expect(handle.request.localCopies, isTrue);
        expect(here.started, isEmpty);
        expect(apart.started.single.environment, <String, String>{'G': '1'});
        expect(copies.released, 1);
        expect(runLog(), contains('in /own/0'));
      });

      test('and one that does not runs in it', () async {
        if (!locks()) return;
        final FakeLocal apart = FakeLocal();
        expect(await run(FakeCopies(apart), held: false), 0);
        expect(here.started, hasLength(1));
        expect(apart.started, isEmpty);
      });

      test('which it soon is no longer, runs in it when a checkout would '
          'have to be got ready first', () async {
        if (!locks()) return;
        final FakeCopies cold = FakeCopies(FakeLocal(), ready: false);
        expect(
          await run(
            cold,
            then: (_) => Timer(const Duration(seconds: 2), () => free()),
          ),
          0,
        );
        expect(cold.asked, isFalse);
        expect(here.started, hasLength(1));
      });

      test('waits for the worktree when there is none, or none can be got '
          'ready', () async {
        if (!locks()) return;
        expect(await run(FakeCopies(null)), 0);
        expect(here.started, hasLength(1));
        printed.clear();
        expect(await run(FakeCopies(null, error: 'no pub get')), 0);
        expect(here.started, hasLength(1));
        expect(printed.join('\n'), contains('no pub get'));
      });

      test('gives its slot back instead, and runs once it has one again '
          '(BUG-7129)', () async {
        if (!locks()) return;
        final List<bool> given = <bool>[];
        void back(FakeHandle h) => h.onGiveBack = (String task, bool no) {
          given.add(no);
          // What the scheduler waits for.
          free();
          h.emit(
            SchedRunLocal(
              task: 't2',
              units: h.unitIds,
              slot: 0,
              childEnvironment: const <String, String>{},
            ),
          );
        };
        // It can have no checkout of its own; it has to be in the worktree.
        expect(
          await run(
            FakeCopies(null, error: 'no pub get', frees: false),
            then: back,
          ),
          0,
        );
        expect(
          await run(
            FakeCopies(FakeLocal()),
            s: spec(worktreeOnly: true),
            then: back,
          ),
          0,
        );
        expect(given, <bool>[true, true]);
        expect(here.started, hasLength(1));
        expect(handle.localDones.single.task, 't2');
      });

      test('also while its native libraries wait for the worktree', () async {
        if (!locks()) return;
        final List<Duration?> asked = <Duration?>[];
        bool taken = true;
        expect(
          await run(
            FakeCopies(FakeLocal()),
            then: (FakeHandle h) {
              here.onPrepare = (Duration? most) async {
                asked.add(most);
                if (taken) throw HeavyWaitTimeout('still busy');
              };
              h.onGiveBack = (String task, bool no) {
                expect(no, isFalse);
                taken = false;
                h.emit(
                  SchedRunLocal(
                    task: 't2',
                    units: h.unitIds,
                    slot: 0,
                    childEnvironment: const <String, String>{},
                  ),
                );
              };
            },
          ),
          0,
        );
        expect(asked, <Duration?>[
          kHeavyWorktreeLockBrief,
          kHeavyWorktreeLockBrief,
        ]);
        expect(handle.localDones.single.task, 't2');
      });

      test('a stop ends the preparation of its checkout', () async {
        if (!locks()) return;
        final FakeCopies preparing = FakeCopies(FakeLocal(), hang: true);
        final Future<int> code = run(
          preparing,
          then: (FakeHandle h) {
            h.onLocalDone = (String task, int? code) =>
                h.emit(const SchedJobEnded(SchedJobTimedOut(Duration.zero)));
            unawaited(() async {
              while (!preparing.asked) {
                await Future<void>.delayed(const Duration(milliseconds: 10));
              }
              h.emit(const SchedCancelLocal('t1'));
            }());
          },
        );
        expect(await code, 124);
        expect(preparing.stopped, isTrue);
        expect(here.started, isEmpty);
        expect(handle.localDones.single.exitCode, isNull);
      });

      test('is not asked of a job that has to run in it', () async {
        if (!locks()) return;
        for (final SchedTestJobSpec s in <SchedTestJobSpec>[
          spec(remote: false),
          spec(worktreeOnly: true),
        ]) {
          expect(await run(FakeCopies(FakeLocal()), held: false, s: s), 0);
          expect(handle.request.localCopies, isFalse);
        }
      });
    });

    test('the job judges build/ writers by the one HeavyNeed table', () {
      for (final SchedJobKind k in SchedJobKind.values) {
        final HeavyKind hk = switch (k) {
          SchedJobKind.test || SchedJobKind.itest => HeavyKind.test,
          SchedJobKind.analyze => HeavyKind.analyze,
          SchedJobKind.build => HeavyKind.build,
          SchedJobKind.native => HeavyKind.native,
          SchedJobKind.guest => HeavyKind.guest,
          SchedJobKind.other => HeavyKind.other,
        };
        expect(
          schedJobWritesWorktree(k),
          heavyNeedFor(hk).worktreeExclusive,
          reason: '$k',
        );
      }
      expect(schedJobWritesWorktree(SchedJobKind.itest), isTrue);
      expect(schedJobWritesWorktree(SchedJobKind.analyze), isFalse);
    });

    test('all local: one batch here, native prep once, green', () async {
      makeRepo();
      final FakeLocal local = FakeLocal();
      final FakeClient client = FakeClient((FakeHandle h) {
        h.onLocalDone = (String task, int? code) =>
            h.emit(const SchedJobDone());
        h.emit(const SchedQueued(ahead: 2, why: '3 slots busy'));
        h.emit(const SchedQueued(ahead: 2, why: '3 slots busy'));
        h.emit(
          SchedRunLocal(
            task: 't1',
            units: h.unitIds,
            slot: 0,
            childEnvironment: const <String, String>{'FUSHI_HEAVY_LEASE': '1'},
          ),
        );
      });
      final int code = await runTest(client, spec(remote: false), local: local);
      expect(code, 0);
      expect(printed.last, startsWith('DIST TEST VERDICT: PASSED - 4 of 4'));
      expect(printed.last, contains('on 1 worker(s)'));
      expect(
        printed.where((String l) => l.startsWith('queued: ')).length,
        1,
        reason: 'an unchanged queue position is said once',
      );
      final FakeHandle h = client.handles.single;
      expect(h.request.snapshot, isNull, reason: 'not offloadable: no snap');
      expect(h.request.kind, SchedJobKind.test);
      expect(h.request.localAllowed, isTrue);
      expect(h.request.units.map((SchedUnit u) => u.path), <String>[
        'test/a_test.dart',
        'test/b_test.dart',
        'test/c_test.dart',
        'test/d_test.dart',
      ]);
      expect(local.prepares, 1);
      expect(local.started.single.environment['FUSHI_HEAVY_LEASE'], '1');
      expect(h.localDones.single, (task: 't1', exitCode: 0));
      expect(h.cancelled, isTrue, reason: 'the client ends the job');
      final List<Map<String, Object?>> b = batches();
      expect(b, hasLength(1));
      expect(b.single['node'], kSchedLocalNode);
      expect(b.single['units'], 4);
      expect(b.single['outcome'], 'ok');
      expect(b.single['exitCode'], 0);
      expect(b.single['peakMb'], 321);
      expect(b.single['start'], isA<String>());
      expect(b.single['end'], isA<String>());
      expect(runLog(), contains('DIST TEST VERDICT: PASSED'));
      expect(runLog(), contains('queued: 2 job(s) ahead (3 slots busy)'));
      expect(File('$repo/run/summary.md').existsSync(), isTrue);
      expect(File('$repo/run/batch-1.local.jsonl').existsSync(), isTrue);
    });

    test('all remote: snapshot shipped, nothing runs here', () async {
      makeRepo();
      final FakeLocal local = FakeLocal();
      final FakeClient client = FakeClient((FakeHandle h) {
        h.emit(const SchedNote('pushing snapshot to self-mac'));
        h.remoteBatch('r1', 'self-mac', h.unitIds.sublist(0, 2));
        h.remoteBatch('r2', 'self-mac', h.unitIds.sublist(2));
        h.emit(const SchedJobDone());
      });
      final int code = await runTest(client, spec(), local: local);
      expect(code, 0);
      expect(printed.last, contains('PASSED - 4 of 4 suites, 4 tests ran'));
      final FakeHandle h = client.handles.single;
      expect(h.request.snapshot!.commit, startsWith('c0ffee'));
      expect(h.request.flutterVersion, '3.50.0');
      expect(h.request.prepareKey, 'tree:tree');
      expect((h.request.work as SchedTestWork).package, 'packages/demo');
      expect(local.prepares, 0);
      expect(local.started, isEmpty);
      expect(runLog(), contains('pushing snapshot to self-mac'));
      expect(batches().map((Map<String, Object?> b) => b['node']), <String>[
        'self-mac',
        'self-mac',
      ]);
      expect(File('$repo/run/batch-2.self-mac.jsonl').existsSync(), isTrue);
      expect(File('$repo/run/timings.self-mac.json').existsSync(), isTrue);
    });

    test('mixed: local and remote batches make one verdict', () async {
      makeRepo();
      final FakeClient client = FakeClient((FakeHandle h) {
        h.emit(
          SchedRunLocal(
            task: 't1',
            units: h.unitIds.sublist(0, 2),
            slot: 1,
            childEnvironment: const <String, String>{},
          ),
        );
        h.remoteBatch('r1', 'self-linux', h.unitIds.sublist(2));
        h.onLocalDone = (_, _) => h.emit(const SchedJobDone());
      });
      final int code = await runTest(client, spec());
      expect(code, 0);
      expect(printed.last, contains('4 of 4 suites, 4 tests ran on 2 worker'));
      expect(
        batches().map((Map<String, Object?> b) => b['node']).toSet(),
        <String>{'local', 'self-linux'},
      );
    });

    test('a local batch the scheduler takes back is cancelled', () async {
      makeRepo();
      final FakeLocal local = FakeLocal(hang: true);
      late FakeHandle handle;
      local.onStart = (SchedLocalBatchRequest r) {
        // The copy elsewhere wins: stop the local one, deliver the remote.
        scheduleMicrotask(() {
          handle.emit(SchedCancelLocal(r.task));
          handle.remoteBatch('r2', 'self-mac', handle.unitIds.sublist(0, 2));
          handle.emit(const SchedJobDone());
        });
      };
      final FakeClient client = FakeClient((FakeHandle h) {
        handle = h;
        h.remoteBatch('r1', 'self-mac', h.unitIds.sublist(2));
        h.emit(
          SchedRunLocal(
            task: 't1',
            units: h.unitIds.sublist(0, 2),
            slot: 0,
            childEnvironment: const <String, String>{},
          ),
        );
      });
      final int code = await runTest(client, spec(), local: local);
      expect(code, 0, reason: printed.join('\n'));
      expect(client.handles.single.localDones.single, (
        task: 't1',
        exitCode: null,
      ));
      expect(
        batches().map((Map<String, Object?> b) => b['outcome']),
        containsAll(<String>['cancelled', 'ok']),
      );
      expect(runLog(), contains('stopped by the scheduler'));
    });

    test(
      'only the helper yields when the matching hosted test step starts',
      () async {
        makeRepo();
        final local = FakeLocal(hang: true);
        local.onStart = (_) {
          File('$repo/run/$kHostedStartedFile').writeAsStringSync('started');
        };
        final client = FakeClient((h) {
          h.emit(
            SchedRunLocal(
              task: 't1',
              units: h.unitIds,
              slot: 0,
              childEnvironment: const {},
            ),
          );
        });
        expect(
          await runTest(client, spec(assistHosted: true), local: local),
          kSchedSupersededExit,
        );
        expect(
          printed.last,
          'DIST TEST VERDICT: NOT RUN - $kHostedYieldReason',
        );
        expect(client.handles.single.cancelled, isTrue);
        expect(batches().single['outcome'], 'cancelled');
      },
    );

    test(
      'a full unit ignores a running shard, and releases only on the green signal',
      () async {
        makeRepo();
        final local = FakeLocal(hang: true);
        local.onStart = (_) {
          File('$repo/run/$kGreenUnitFile').writeAsStringSync('green');
        };
        final client = FakeClient((h) {
          File('$repo/run/$kHostedStartedFile').writeAsStringSync('started');
          h.emit(
            SchedRunLocal(
              task: 't1',
              units: h.unitIds,
              slot: 0,
              childEnvironment: const {},
            ),
          );
        });
        expect(
          await runTest(client, spec(watchGreen: true), local: local),
          kSchedSupersededExit,
        );
        expect(printed.last, 'DIST TEST VERDICT: NOT RUN - $kGreenUnitReason');
        expect(client.handles.single.cancelled, isTrue);
        expect(batches().single['outcome'], 'cancelled');
      },
    );

    test(
      'moved head cancels an active gate unit with no green credit',
      () async {
        makeRepo();
        final local = FakeLocal(hang: true);
        local.onStart = (_) {
          File('$repo/run/$kMovedUnitFile').writeAsStringSync('started');
        };
        final client = FakeClient((h) {
          h.emit(
            SchedRunLocal(
              task: 't1',
              units: h.unitIds,
              slot: 0,
              childEnvironment: const {},
            ),
          );
        });
        expect(
          await runTest(client, spec(watchGreen: true), local: local),
          kSchedSupersededExit,
        );
        expect(printed.last, 'DIST TEST VERDICT: NOT RUN - $kMovedUnitReason');
        expect(client.handles.single.cancelled, isTrue);
        expect(batches().single['outcome'], 'cancelled');
      },
    );

    test('normal runs ignore hosted copy signals', () async {
      makeRepo();
      final client = FakeClient((h) {
        File('$repo/run/$kMovedUnitFile').writeAsStringSync('started');
        File('$repo/run/$kGreenUnitFile').writeAsStringSync('green');
        File('$repo/run/$kHostedStartedFile').writeAsStringSync('started');
        h.remoteBatch('t1', 'self-linux', h.unitIds);
        h.emit(const SchedJobDone());
      });
      expect(await runTest(client, spec()), 0);
    });

    test(
      'hosted assistance stops pending work without converting a failure to success',
      () async {
        makeRepo();
        final client = FakeClient((FakeHandle h) {
          h.remoteBatch(
            'r1',
            'self-mac',
            [h.idOf('test/c_test.dart')],
            red: {'test/c_test.dart'},
          );
          // No job-done event. Three suites are still queued.
        });
        expect(await runTest(client, spec(assistHosted: true)), 1);
        expect(client.handles.single.cancelled, isTrue);
        expect(client.handles.single.mores, isEmpty);
        expect(batches().single['outcome'], 'failed');
        expect(runLog(), contains('no unit credit'));
        expect(printed.last, contains('FAILED'));
      },
    );

    test('remote lines become batch results; red suites are listed', () async {
      makeRepo();
      final FakeClient client = FakeClient((FakeHandle h) {
        h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
          h.emit(
            SchedUnplaceable(
              units: <int>[for (final SchedUnit u in units) u.id],
              why: 'no other machine',
            ),
          );
        };
        h.remoteBatch(
          'r1',
          'self-mac',
          h.unitIds,
          red: <String>{'test/c_test.dart'},
        );
        h.emit(const SchedJobDone());
      });
      final int code = await runTest(client, spec());
      expect(code, 1);
      expect(
        printed.last,
        'DIST TEST VERDICT: FAILED - 1 of 1 batch(es) failed '
        '(tests completed: 4)',
      );
      final String summary = File('$repo/run/summary.md').readAsStringSync();
      expect(summary, contains('### batch 1 on self-mac'));
      expect(summary, contains('boom in test/c_test.dart'));
      expect(summary, contains('not re-run: no other machine may run it'));
      expect(
        printed.join('\n'),
        contains('Flutter test failures:'),
        reason: 'the failure details go to stderr as before',
      );
      expect(batches().single['outcome'], 'failed');
    });

    test('unplaceable: not run (exit 72, not red), Linux-only with no node: '
        'CI', () async {
      makeRepo(linux: true);
      final FakeClient client = FakeClient((FakeHandle h) {
        final int linux = h.idOf('test/l_test.dart');
        final int d = h.idOf('test/d_test.dart');
        h.emit(
          SchedUnplaceable(
            units: <int>[linux],
            why: 'no linux node',
            noNode: true,
          ),
        );
        h.emit(SchedUnplaceable(units: <int>[d], why: 'every node failed it'));
        h.remoteBatch('r1', 'self-mac', <int>[
          for (final int id in h.unitIds)
            if (id != linux && id != d) id,
        ]);
        h.emit(const SchedJobDone());
      });
      final int code = await runTest(client, spec());
      expect(code, kSchedUnplaceableExit);
      expect(
        printed.last,
        'DIST TEST VERDICT: NOT RUN - no node can run 1 of 4 suite(s) '
        '(the other 3 passed): every node failed it',
      );
      final FakeHandle h = client.handles.single;
      expect(
        h.request.units
            .firstWhere((SchedUnit u) => u.path == 'test/l_test.dart')
            .platforms,
        <DistPlatform>{DistPlatform.linux},
      );
      expect(runLog(), contains('NO WORKER CAN RUN: test/d_test.dart'));
      expect(runLog(), contains('left to CI'));
    });

    group('a suite with a Windows test and no Windows machine', () {
      const String why = 'no windows node';
      late List<SchedUnit> asked;

      /// What the run comes to when Linux says [onLinux] of the suite: green,
      /// red, or null, no machine either.
      Future<int> run(
        String source, {
        required bool? onLinux,
        bool noNode = true,
      }) {
        makeRepo();
        File('$repo/packages/demo/test/w_test.dart').writeAsStringSync(source);
        asked = <SchedUnit>[];
        return runTest(
          FakeClient((FakeHandle h) {
            final int w = h.idOf('test/w_test.dart');
            bool tried = false;
            h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
              final List<int> ids = <int>[
                for (final SchedUnit u in units) u.id,
              ];
              if (ids.isEmpty) return;
              if (tried || onLinux == null) {
                if (!tried) asked.addAll(units);
                tried = true;
                h.emit(
                  SchedUnplaceable(units: ids, why: 'no linux', noNode: true),
                );
                return;
              }
              tried = true;
              asked.addAll(units);
              h.remoteBatch(
                'r2',
                'cloud-1',
                ids,
                red: <String>{if (!onLinux) 'test/w_test.dart'},
              );
            };
            h.emit(SchedUnplaceable(units: <int>[w], why: why, noNode: noNode));
            h.remoteBatch('r1', 'cloud-1', <int>[
              for (final int id in h.unitIds)
                if (id != w) id,
            ]);
            h.emit(const SchedJobDone());
          }),
          spec(),
        );
      }

      const String mixed =
          "import 'dart:io';\nvoid main() { if (Platform.isWindows) {} }\n";

      test('runs on Linux for its others; green there is still not run on '
          'Windows', () async {
        expect(await run(mixed, onLinux: true), kSchedUnplaceableExit);
        expect(asked.single.path, 'test/w_test.dart');
        expect(asked.single.platforms, <DistPlatform>{DistPlatform.linux});
        expect(
          printed.last,
          'DIST TEST VERDICT: NOT RUN - no node can run 1 of 6 suite(s) '
          '(the other 5 passed): $why',
        );
        expect(
          runLog(),
          contains('NO WORKER CAN RUN: test/w_test.dart needs windows'),
        );
      });

      test('a red there is a red', () async {
        expect(await run(mixed, onLinux: false), 1);
        expect(printed.last, contains('FAILED'));
        expect(
          File('$repo/run/summary.md').readAsStringSync(),
          contains('boom in test/w_test.dart'),
        );
      });

      test('no Linux machine either: as before, and the run ends', () async {
        expect(await run(mixed, onLinux: null), kSchedUnplaceableExit);
        expect(asked, hasLength(1));
        expect(printed.last, contains('no node can run 1 of 5 suite(s)'));
        expect(runLog(), isNot(contains('left to CI')));
      });

      test('not asked of Linux: a file Linux does not load, and one a Windows '
          'machine exists for', () async {
        expect(
          await run(
            "@TestOn('windows')\nlibrary;\nvoid main() {}\n",
            onLinux: true,
          ),
          kSchedUnplaceableExit,
        );
        expect(asked, isEmpty);
        expect(
          await run(mixed, onLinux: true, noNode: false),
          kSchedUnplaceableExit,
        );
        expect(asked, isEmpty);
      });
    });

    test('a Linux-only suite whose Linux node exists but was barred for '
        'this run (Flutter mismatch / no snapshot / --workers) is not run: '
        'red, never left to CI', () async {
      makeRepo(linux: true);
      final FakeClient client = FakeClient((FakeHandle h) {
        final int linux = h.idOf('test/l_test.dart');
        h.emit(
          SchedUnplaceable(
            units: <int>[linux],
            why: 'linux: Flutter 3.49.0, job needs 3.50.0',
          ),
        );
        h.remoteBatch('r1', 'self-mac', <int>[
          for (final int id in h.unitIds)
            if (id != linux) id,
        ]);
        h.emit(const SchedJobDone());
      });
      expect(await runTest(client, spec()), kSchedUnplaceableExit);
      expect(printed.last, contains('NOT RUN - no node can run 1 of'));
      expect(printed.last, contains('linux: Flutter 3.49.0'));
      expect(runLog(), contains('NO WORKER CAN RUN: test/l_test.dart'));
      expect(runLog(), isNot(contains('left to CI')));
    });

    test('a test job whose every suite no node can run ends at once, not '
        'run, with why per node and its own exit code (2026-12-02: a '
        'macOS-only suite with both macs out queued on)', () async {
      makeRepo();
      const String why =
          'test/a_test.dart: no node can run it (local: platform windows; '
          'self-mac: its limit 13056 MB < the 14080 MB this needs)';
      final FakeClient client = FakeClient((FakeHandle h) {
        h.emit(SchedUnplaceable(units: h.unitIds, why: why));
        h.emit(const SchedJobDone());
      });
      expect(await runTest(client, spec()), kSchedUnplaceableExit);
      expect(
        printed.last,
        startsWith('DIST TEST VERDICT: NOT RUN - no node can run '),
      );
      expect(printed.last, contains('self-mac: its limit 13056 MB'));
      expect(kSchedUnplaceableExit, isNot(1));
    });

    test('suites no node was available for during stalledFor (a worker '
        'short of memory for now, a node down) are a wait that ran out: not '
        'run, exit 75 -- not 72, which says no node ever can (review of '
        '#4821)', () async {
      makeRepo();
      const String why =
          'test/a_test.dart: no node may run it now (self-mac: short of '
          'memory: 7680 MB needed, 8608 MB available), stalled for 600 s in '
          'total';
      final FakeClient client = FakeClient((FakeHandle h) {
        final int a = h.idOf('test/a_test.dart');
        h.emit(SchedUnplaceable(units: <int>[a], why: why, stalled: true));
        h.remoteBatch('r1', 'self-mac', <int>[
          for (final int id in h.unitIds)
            if (id != a) id,
        ]);
        h.emit(const SchedJobDone());
      });
      expect(await runTest(client, spec()), kSchedHopelessExit);
      expect(
        printed.last,
        'DIST TEST VERDICT: NOT RUN - no node was available for 1 of 4 '
        'suite(s) (the other 3 passed): $why',
      );
      expect(runLog(), contains('NO WORKER AVAILABLE: test/a_test.dart'));
    });

    test('a suite no node can ever run beside one that only stalled: 72, '
        'running it again would not help the first', () async {
      makeRepo();
      final FakeClient client = FakeClient((FakeHandle h) {
        final int a = h.idOf('test/a_test.dart');
        final int b = h.idOf('test/b_test.dart');
        h.emit(
          SchedUnplaceable(
            units: <int>[a],
            why: 'stalled for 600 s in total',
            stalled: true,
          ),
        );
        h.emit(SchedUnplaceable(units: <int>[b], why: 'self-mac: its limit'));
        h.remoteBatch('r1', 'self-mac', <int>[
          for (final int id in h.unitIds)
            if (id != a && id != b) id,
        ]);
        h.emit(const SchedJobDone());
      });
      expect(await runTest(client, spec()), kSchedUnplaceableExit);
      expect(printed.last, contains('NOT RUN - no node can run 2 of 4'));
    });

    test('a red batch beside a suite no node can run is red (1): the red '
        'verdict stands', () async {
      makeRepo();
      final FakeClient client = FakeClient((FakeHandle h) {
        h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
          h.emit(
            SchedUnplaceable(
              units: <int>[for (final SchedUnit u in units) u.id],
              why: 'no other machine',
            ),
          );
        };
        final List<int> ids = h.unitIds;
        h.emit(SchedUnplaceable(units: <int>[ids.first], why: 'nowhere'));
        h.remoteBatch(
          'r1',
          'self-mac',
          ids.sublist(1),
          red: <String>{h.pathOf(ids.last)},
        );
        h.emit(const SchedJobDone());
      });
      expect(await runTest(client, spec()), 1);
      expect(printed.last, contains('VERDICT: FAILED'));
    });

    test('Linux-only suite left to CI keeps the run green', () async {
      makeRepo(linux: true);
      final FakeClient client = FakeClient((FakeHandle h) {
        final int linux = h.idOf('test/l_test.dart');
        h.emit(
          SchedUnplaceable(units: <int>[linux], why: 'no linux', noNode: true),
        );
        h.remoteBatch('r1', 'self-mac', <int>[
          for (final int id in h.unitIds)
            if (id != linux) id,
        ]);
        h.emit(const SchedJobDone());
      });
      expect(await runTest(client, spec()), 0);
      expect(printed.last, contains('PASSED - 4 of 4 suites'));
      expect(printed.last, contains('left to CI'));
    });

    test(
      'a red suite is re-run on another node (avoid), verdict stays',
      () async {
        makeRepo();
        final FakeClient client = FakeClient((FakeHandle h) {
          h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
            h.remoteBatch('r2', 'self-linux', <int>[
              for (final SchedUnit u in units) u.id,
            ]);
            h.emit(const SchedJobDone());
          };
          h.remoteBatch(
            'r1',
            'self-mac',
            h.unitIds,
            red: <String>{'test/b_test.dart'},
          );
          // Crosses the re-run request on the wire: must not end the job.
          h.emit(const SchedJobDone());
        });
        final int code = await runTest(client, spec());
        expect(code, 1, reason: 'the verdict comes from the first run');
        final FakeHandle h = client.handles.single;
        final ({List<SchedUnit> units, Map<int, String> avoid}) more =
            h.mores.single;
        expect(more.units.single.path, 'test/b_test.dart');
        expect(more.units.single.id, isNot(h.idOf('test/b_test.dart')));
        expect(more.units.single.confirms, isTrue);
        expect(h.request.units.where((SchedUnit u) => u.confirms), isEmpty);
        expect(more.avoid, <int, String>{more.units.single.id: 'self-mac'});
        final String summary = File('$repo/run/summary.md').readAsStringSync();
        expect(
          summary,
          contains(
            '| `test/b_test.dart` | self-mac | self-linux | only red on '
            'self-mac |',
          ),
        );
        expect(File('$repo/run/rerun-2.self-linux.jsonl').existsSync(), isTrue);
        expect(
          batches().map((Map<String, Object?> b) => b['purpose']),
          <String>['first', 'rerun'],
        );
      },
    );

    test('each red is asked about again as soon as its own re-run is back, not '
        'when everyone\'s is (BUG-7126)', () async {
      makeRepo();
      int? held;
      int of(FakeHandle h, int id) => h.mores
          .expand(
            (({List<SchedUnit> units, Map<int, String> avoid}) m) => m.units,
          )
          .where((SchedUnit u) => u.path == h.pathOf(id))
          .length;
      final FakeClient client = FakeClient((FakeHandle h) {
        int n = 0;
        h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
          for (final SchedUnit u in units) {
            if (u.path == 'test/a_test.dart' && held == null) {
              held = u.id; // a slow machine has this one
              continue;
            }
            h.remoteBatch('again${n++}', kSchedLocalNode, <int>[u.id]);
            if (u.path == 'test/b_test.dart' && of(h, u.id) == 3) {
              h.remoteBatch('slow', kSchedLocalNode, <int>[held!]);
            }
          }
        };
        h.remoteBatch(
          'r1',
          'twin',
          h.unitIds,
          red: <String>{'test/a_test.dart', 'test/b_test.dart'},
        );
      });
      expect(
        await runTest(
          client,
          spec(),
          platforms: <String, DistPlatform>{'twin': distHostPlatform()},
        ),
        1,
      );
      expect(
        File('$repo/run/summary.md').readAsStringSync(),
        allOf(contains('test/a_test.dart'), contains('test/b_test.dart')),
      );
      expect(printed.join('\n'), contains("every red is its machine's own"));
    });

    test('says once next to none of its suites waits for a machine, whatever '
        'is still running (BUG-7126)', () async {
      makeRepo();
      final File said = File('$repo/run/$kHandedOutFile');
      final List<bool> there = <bool>[];
      final FakeClient client = FakeClient((FakeHandle h) {
        Future<void> play() async {
          final List<int> ids = h.unitIds;
          h.emit(
            SchedRemoteStarted(
              task: 'r1',
              node: 'self-mac',
              slot: 0,
              units: ids.take(2).toList(),
            ),
          );
          await Future<void>.delayed(Duration.zero);
          there.add(said.existsSync());
          h.emit(
            SchedRemoteStarted(
              task: 'r2',
              node: 'self-mac',
              slot: 1,
              units: ids.skip(2).toList(),
            ),
          );
          await Future<void>.delayed(Duration.zero);
          there.add(said.existsSync());
          h.emit(const SchedRemoteLost(task: 'r1', node: 'self-mac', why: 'x'));
          h.emit(const SchedRemoteLost(task: 'r2', node: 'self-mac', why: 'x'));
          h.remoteBatch('r3', 'self-mac', ids);
          h.emit(const SchedJobDone());
        }

        unawaited(play());
      });
      expect(await runTest(client, spec()), 0);
      expect(there, <bool>[false, true]);
    });

    // BUG-6868. `twin` is another machine of this platform, `other` one of
    // another; what a node says of the suite is scripted run by run.
    group('whose red is it', () {
      const String suite = 'test/b_test.dart';
      final DistPlatform here = distHostPlatform();
      final Map<String, DistPlatform> platforms = <String, DistPlatform>{
        'twin': here,
        'other': DistPlatform.values.firstWhere((DistPlatform p) => p != here),
      };
      late File ledger;
      setUp(() => ledger = File('$repo/heavy/$kDistNodeFaultsFile'));

      /// The suite is red on [redOn] first; a re-run goes to the first of
      /// [says] it may go to. Each entry: how its next runs there end.
      Future<({GateRed red, GateVerdict gate, List<String> ran})> judge(
        String redOn,
        Map<String, List<String>> says,
      ) async {
        makeRepo();
        int n = 0;
        final List<String> ran = <String>[];
        final Map<int, Set<String>> avoided = <int, Set<String>>{};
        final FakeClient client = FakeClient((FakeHandle h) {
          h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
            for (final MapEntry<int, String> e in avoid.entries) {
              (avoided[e.key] ??= <String>{}).add(e.value);
            }
            for (final SchedUnit u in units) {
              final String? node = says.keys
                  .where(
                    (String n) =>
                        !(avoided[u.id] ?? const <String>{}).contains(n) &&
                        (u.platforms?.contains(platforms[n] ?? here) ?? true),
                  )
                  .firstOrNull;
              if (node == null) {
                h.emit(SchedUnplaceable(units: <int>[u.id], why: 'nobody'));
                continue;
              }
              ran.add(node);
              final String end = says[node]!.isEmpty
                  ? 'green'
                  : says[node]!.removeAt(0);
              final String task = 'again${n++}';
              if (end == 'infra' || end == 'broken') {
                h.emit(
                  SchedRemoteStarted(
                    task: task,
                    node: node,
                    slot: 0,
                    units: <int>[u.id],
                  ),
                );
                if (end == 'broken') {
                  final List<String> lines = suiteEvents(
                    <String>[suite],
                    red: <String>{suite},
                  );
                  for (final String l in lines.take(lines.length - 1)) {
                    h.emit(SchedRemoteLine(task, l));
                  }
                }
                if (end == 'broken') {
                  // The daemon moves its unit on by itself.
                  h.emit(SchedRemoteLost(task: task, node: node, why: 'gone'));
                  h.remoteBatch('$task again', node, <int>[u.id]);
                } else {
                  h.emit(
                    SchedRemoteDone(
                      task: task,
                      node: node,
                      exitCode: 255,
                      ran: const Duration(seconds: 1),
                    ),
                  );
                }
              } else {
                h.remoteBatch(
                  task,
                  node,
                  <int>[u.id],
                  red: <String>{if (end == 'red') suite},
                );
              }
            }
            h.emit(const SchedJobDone());
          };
          h.remoteBatch('r1', redOn, h.unitIds, red: <String>{suite});
          h.emit(const SchedJobDone());
        });
        expect(
          await runTest(client, spec(), platforms: platforms, faults: ledger),
          1,
          reason: 'the run itself stays red',
        );
        final GateDistRun run = readGateDistRun(
          Directory('$repo/run'),
          filtered: false,
        );
        final List<GateRed> reds = classifyTestReds(
          item: 'tests',
          head: run,
          base: const <String, GateDistRun?>{},
          absentAtBase: const <String>{},
        );
        return (
          red: reds.single,
          gate: verdictFromReds(reds, ran: '4'),
          ran: ran,
        );
      }

      List<DistNodeFault> written() => readNodeFaults(ledger, sinceUs: 0);

      test('red on one machine, green three times on the other of its '
          'platform: that machine\'s, listed and on the books', () async {
        final r = await judge('twin', <String, List<String>>{
          'other': <String>[],
          kSchedLocalNode: <String>[],
        });
        expect(r.ran, <String>[
          for (int i = 0; i < 3; i++) kSchedLocalNode,
        ], reason: 'only its own platform counts');
        expect(r.red.kind, GateRedKind.machine);
        expect(r.red.why, allOf(contains('only on twin'), contains('boom')));
        expect(r.gate.ok, isTrue);
        expect(r.gate.summary, contains("1 suite(s) twin's own fault"));
        expect(printed.join('\n'), contains('MACHINE FAULT - only on twin'));
        expect(printed.last, contains("every red is its machine's own"));
        final DistNodeFault f = written().single;
        expect(
          (f.suite, f.node, f.greenOn.length),
          ('packages/demo/$suite', 'twin', 3),
        );
      });

      test('red again at any try is red at once', () async {
        for (final int greens in <int>[0, 1, 2]) {
          tmp.listSync().forEach(
            (FileSystemEntity e) => e.deleteSync(recursive: true),
          );
          final r = await judge('twin', <String, List<String>>{
            kSchedLocalNode: <String>[
              for (int i = 0; i < greens; i++) 'green',
              'red',
            ],
          });
          expect(r.ran, hasLength(greens + 1));
          expect(r.red.kind, GateRedKind.fresh);
          expect(r.gate.ok, isFalse);
          expect(written(), isEmpty);
        }
      });

      test('no other machine of its platform: red, whatever another platform '
          'says', () async {
        final r = await judge('twin', <String, List<String>>{
          'other': <String>[],
        });
        expect(r.ran, <String>['other']);
        expect(r.red.kind, GateRedKind.fresh);
        expect(printed.join('\n'), contains('RED - assertion on twin'));
      });

      test('red here: first anywhere, then only its platform counts', () async {
        final r = await judge(kSchedLocalNode, <String, List<String>>{
          'other': <String>[],
          'twin': <String>[],
        });
        expect(r.ran, <String>['other', 'twin', 'twin', 'twin']);
        expect(r.red.kind, GateRedKind.machine);
      });

      test('red here, green on the other platform and red on the twin: only '
          'this platform has it, a real red', () async {
        final r = await judge(kSchedLocalNode, <String, List<String>>{
          'other': <String>[],
          'twin': <String>['red'],
        });
        expect(r.ran, <String>['other', 'twin']);
        expect(r.gate.ok, isFalse);
      });

      test(
        'a re-run that broke off after the test had failed is red',
        () async {
          final r = await judge('twin', <String, List<String>>{
            kSchedLocalNode: <String>['green', 'broken'],
          });
          expect(r.ran, hasLength(2), reason: 'nothing more to ask');
          expect(r.red.kind, GateRedKind.fresh);
          expect(r.gate.ok, isFalse);
          expect(written(), isEmpty);
        },
      );

      test('a re-run here that is ended after the test had failed is red, not '
          'a re-run that came to nothing', () async {
        makeRepo();
        final FakeClient client = FakeClient((FakeHandle h) {
          h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
            if (units.isEmpty) return;
            h.onLocalDone = (String _, int? _) => h.emit(const SchedJobDone());
            h.emit(
              SchedRunLocal(
                task: 't1',
                units: <int>[for (final SchedUnit u in units) u.id],
                slot: 0,
                childEnvironment: const <String, String>{},
              ),
            );
          };
          h.remoteBatch('r1', 'twin', h.unitIds, red: <String>{suite});
          h.emit(const SchedJobDone());
        });
        final FakeLocal local = FakeLocal(
          infra: 'ended at its limit',
          infraAfterTests: true,
          red: <String>{suite},
        );
        expect(
          await runTest(
            client,
            spec(),
            local: local,
            platforms: platforms,
            faults: ledger,
          ),
          1,
        );
        expect(local.started, hasLength(1), reason: 'nothing more to ask');
        expect(printed.join('\n'), contains('(red on twin): redOnBoth'));
        expect(printed.join('\n'), contains('red on twin and again on local'));
        expect(written(), isEmpty);
      });

      test(
        'a first run lost after the test had failed speaks against it too',
        () async {
          makeRepo();
          int n = 0;
          final FakeClient client = FakeClient((FakeHandle h) {
            h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
              for (final SchedUnit u in units) {
                h.remoteBatch('again${n++}', kSchedLocalNode, <int>[u.id]);
              }
              h.emit(const SchedJobDone());
            };
            h.emit(
              SchedRemoteStarted(
                task: 'r0',
                node: 'other',
                slot: 0,
                units: h.unitIds,
              ),
            );
            final List<String> lines = suiteEvents(
              <String>[suite],
              red: <String>{suite},
            );
            for (final String l in lines.take(lines.length - 1)) {
              h.emit(SchedRemoteLine('r0', l));
            }
            h
              ..emit(
                const SchedRemoteLost(task: 'r0', node: 'other', why: 'gone'),
              )
              ..remoteBatch('r1', 'twin', h.unitIds, red: <String>{suite})
              ..emit(const SchedJobDone());
          });
          expect(
            await runTest(client, spec(), platforms: platforms, faults: ledger),
            1,
          );
          expect(written(), isEmpty);
          expect(
            classifyTestReds(
              item: 'tests',
              head: readGateDistRun(Directory('$repo/run'), filtered: false),
              base: const <String, GateDistRun?>{},
              absentAtBase: const <String>{},
            ).single.why,
            isNot(contains('only on')),
          );
        },
      );

      test(
        'a re-run that came to nothing is no green, and two end it',
        () async {
          final one = await judge('twin', <String, List<String>>{
            kSchedLocalNode: <String>['infra'],
          });
          expect(one.ran, hasLength(4));
          expect(one.red.kind, GateRedKind.machine);
          tmp.listSync().forEach(
            (FileSystemEntity e) => e.deleteSync(recursive: true),
          );
          final two = await judge('twin', <String, List<String>>{
            kSchedLocalNode: <String>['green', 'infra', 'infra'],
          });
          expect(two.ran, hasLength(3));
          expect(two.red.kind, GateRedKind.fresh);
        },
      );
    });

    test('a suite that starts processes, itself or by a helper, says so to the '
        'scheduler', () async {
      makeRepo();
      final Directory tests = Directory('$repo/packages/demo/test');
      File('${tests.path}/a_test.dart').writeAsStringSync(
        "import 'dart:io';\nvoid main() => Process.runSync('git', []);\n",
      );
      File('${tests.path}/helpers/run.dart')
        ..parent.createSync()
        ..writeAsStringSync("void run() => Process.start('git', []);\n");
      File('${tests.path}/b_test.dart').writeAsStringSync(
        "import 'helpers/run.dart';\nvoid main() => run();\n",
      );
      File('${tests.path}/c_test.dart').writeAsStringSync(
        "import 'helpers/gone.dart';\nvoid main() {} // window chrome\n",
      );
      final FakeClient client = FakeClient((FakeHandle h) {
        h.remoteBatch('r1', 'self-mac', h.unitIds);
        h.emit(const SchedJobDone());
      });
      expect(await runTest(client, spec()), 0);
      expect(
        <String>[
          for (final SchedUnit u in client.handles.single.request.units)
            if (u.spawns) u.path,
        ]..sort(),
        <String>['test/a_test.dart', 'test/b_test.dart'],
      );
    });

    test('a local batch with no fair run is retried elsewhere', () async {
      makeRepo();
      final FakeLocal local = FakeLocal(infra: 'timed out after 10 min');
      final FakeClient client = FakeClient((FakeHandle h) {
        h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
          expect(avoid.values.toSet(), <String>{kSchedLocalNode});
          h.remoteBatch('r1', 'self-mac', <int>[
            for (final SchedUnit u in units) u.id,
          ]);
          h.emit(const SchedJobDone());
        };
        h.emit(
          SchedRunLocal(
            task: 't1',
            units: h.unitIds,
            slot: 0,
            childEnvironment: const <String, String>{},
          ),
        );
      });
      expect(await runTest(client, spec(), local: local), 0);
      expect(printed.last, contains('PASSED - 4 of 4'));
      expect(runLog(), contains('requeued on another node: timed out'));
      expect(batches().map((Map<String, Object?> b) => b['outcome']), <String>[
        'infra',
        'ok',
      ]);
    });

    group('a batch the scheduler took back (BUG-6446)', () {
      void lose(FakeHandle h, String task, String node, List<int> units) {
        h
          ..emit(
            SchedRemoteStarted(task: task, node: node, slot: 0, units: units),
          )
          ..emit(
            SchedRemoteLost(task: task, node: node, why: 'busy: held by a run'),
          );
      }

      test('and then green elsewhere is owed nothing, however often', () async {
        makeRepo();
        final FakeClient client = FakeClient((FakeHandle h) {
          final List<int> ids = h.unitIds;
          lose(h, 't1', 'self-mac', ids);
          lose(h, 't2', 'self-linux', ids.sublist(0, 2));
          h
            ..remoteBatch('t3', 'cloud-1', ids.sublist(0, 3))
            ..remoteBatch('t4', 'cloud-2', ids.sublist(3))
            ..emit(const SchedJobDone());
        });
        expect(await runTest(client, spec()), 0);
        final gate = readGateDistRun(Directory('$repo/run'), filtered: false);
        expect(gate.suites, hasLength(4));
        expect(gate.unretried, isEmpty);
        expect(gate.noFairRun, isEmpty);
      });

      test('stays owed where it never came back, or came back red', () async {
        makeRepo();
        final FakeClient client = FakeClient((FakeHandle h) {
          final List<int> ids = h.unitIds;
          lose(h, 't1', 'self-mac', ids);
          h.remoteBatch(
            't2',
            'cloud-1',
            ids.sublist(0, 2),
            red: <String>{h.pathOf(ids[1])},
          );
          h.emit(SchedUnplaceable(units: ids.sublist(2), why: 'nobody left'));
          h.onMore = (List<SchedUnit> units, Map<int, String> avoid) => h.emit(
            SchedUnplaceable(
              units: <int>[for (final SchedUnit u in units) u.id],
              why: 'nobody',
            ),
          );
        });
        expect(await runTest(client, spec()), isNot(0));
        final List<String> paths = <String>[
          for (final SchedUnit u in client.handles.single.request.units) u.path,
        ];
        final gate = readGateDistRun(Directory('$repo/run'), filtered: false);
        expect(gate.unretried, paths.sublist(1).toSet());
        expect(gate.noFairRun, paths.sublist(2).toSet());
      });

      test(
        'then come to nothing here and green on its retry is settled',
        () async {
          makeRepo();
          final FakeClient client = FakeClient((FakeHandle h) {
            lose(h, 't1', 'self-mac', h.unitIds);
            h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
              final List<int> again = <int>[
                for (final SchedUnit u in units) u.id,
              ];
              lose(h, 't3', 'self-linux', again);
              h
                ..remoteBatch('t4', 'cloud-1', again)
                ..emit(const SchedJobDone());
            };
            h.emit(
              SchedRunLocal(
                task: 't2',
                units: h.unitIds,
                slot: 0,
                childEnvironment: const <String, String>{},
              ),
            );
          });
          expect(
            await runTest(client, spec(), local: FakeLocal(infra: 'timed out')),
            0,
          );
          final gate = readGateDistRun(Directory('$repo/run'), filtered: false);
          expect(gate.unretried, isEmpty);
        },
      );
    });

    for (final bool coverage in <bool>[false, true]) {
      test(
        'loader stall retries only unfinished suites unless collecting coverage ($coverage)',
        () async {
          makeRepo();
          final FakeLocal local = FakeLocal(
            stalled: true,
            infra: 'suite load stalled (test/c_test.dart) and was killed',
          );
          final FakeClient client = FakeClient((FakeHandle h) {
            h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
              expect(
                units.map((SchedUnit u) => u.path),
                unorderedEquals(
                  local.started.single.files.skip(coverage ? 0 : 2),
                ),
              );
              for (final SchedUnit u in units) {
                h.remoteBatch('r${u.id}', 'self-mac', <int>[u.id]);
              }
              h.emit(const SchedJobDone());
            };
            h.emit(
              SchedRunLocal(
                task: 't1',
                units: h.unitIds,
                slot: 0,
                childEnvironment: const <String, String>{},
              ),
            );
          });
          expect(
            await runTest(client, spec(coverage: coverage), local: local),
            0,
          );
          expect(printed.last, contains('PASSED - 4 of 4 suites, 4 tests'));
          expect(batches().first['outcome'], 'infra');
          expect(
            batches().where(
              (Map<String, Object?> b) => b['purpose'] == 'recovered',
            ),
            hasLength(coverage ? 0 : 1),
          );
          final gate = readGateDistRun(Directory('$repo/run'), filtered: false);
          expect(gate.noFairRun, isEmpty);
          expect(gate.suites.keys, unorderedEquals(local.started.single.files));
        },
      );
    }

    for (final String failure in <String>[
      'real error',
      'retry unavailable',
      'retry red',
    ]) {
      test('no recovered credit for a load stall with $failure', () async {
        makeRepo();
        final FakeLocal local = FakeLocal(
          stalled: true,
          red: failure == 'real error'
              ? const <String>{
                  'test/a_test.dart',
                  'test/b_test.dart',
                  'test/c_test.dart',
                  'test/d_test.dart',
                }
              : const <String>{},
          infra: 'suite load stalled (test/c_test.dart) and was killed',
        );
        final FakeClient client = FakeClient((FakeHandle h) {
          h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
            if (h.mores.length > 1) {
              for (final SchedUnit u in units) {
                h.emit(
                  SchedUnplaceable(
                    units: <int>[u.id],
                    why: 'no classification worker',
                  ),
                );
              }
              return;
            }
            if (failure == 'real error') {
              fail('a real error must not be retried to green');
            }
            expect(units, hasLength(2));
            h.remoteBatch('r1', 'self-mac', <int>[units.first.id]);
            if (failure == 'retry unavailable') {
              h.emit(
                SchedUnplaceable(
                  units: <int>[units.last.id],
                  why: 'no retry worker',
                ),
              );
            } else {
              h.remoteBatch(
                'r2',
                'self-mac',
                <int>[units.last.id],
                red: <String>{units.last.path},
              );
            }
            h.emit(const SchedJobDone());
          };
          h.emit(
            SchedRunLocal(
              task: 't1',
              units: h.unitIds,
              slot: 0,
              childEnvironment: const <String, String>{},
            ),
          );
        });
        expect(await runTest(client, spec(), local: local), isNot(0));
        expect(
          batches().where(
            (Map<String, Object?> b) => b['purpose'] == 'recovered',
          ),
          isEmpty,
        );
        final gate = readGateDistRun(Directory('$repo/run'), filtered: false);
        expect(gate.noFairRun, containsAll(local.started.single.files.take(2)));
      });
    }

    for (final bool again in <bool>[false, true]) {
      test('a suite whose test process died before it loaded is run once more, '
          'on this node too, by itself (${again ? 'dies again: red' : 'green'}) '
          '(BUG-6861)', () async {
        makeRepo();
        final FakeLocal local = FakeLocal(
          gone: 'c_test.dart',
          goneTimes: again ? 2 : 1,
        );
        final FakeClient client = FakeClient((FakeHandle h) {
          h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
            expect(units.map((SchedUnit u) => u.path), <String>[
              'test/c_test.dart',
            ]);
            expect(avoid, isEmpty);
            h.emit(
              SchedRunLocal(
                task: 't2',
                units: <int>[for (final SchedUnit u in units) u.id],
                slot: 0,
                childEnvironment: const <String, String>{},
              ),
            );
          };
          h.onLocalDone = (String task, int? _) {
            if (task == 't2') h.emit(const SchedJobDone());
          };
          h.emit(
            SchedRunLocal(
              task: 't1',
              units: h.unitIds,
              slot: 0,
              childEnvironment: const <String, String>{},
            ),
          );
        });
        expect(
          await runTest(client, spec(), local: local),
          again ? kHeavyRedExit : 0,
        );
        expect(client.handles.single.mores, hasLength(1), reason: 'only once');
        final gate = readGateDistRun(Directory('$repo/run'), filtered: false);
        if (again) {
          expect(printed.last, startsWith('DIST TEST VERDICT: FAILED - '));
          expect(gate.noFairRun, contains('test/c_test.dart'));
        } else {
          expect(printed.last, contains('PASSED - 4 of 4 suites, 4 tests'));
          expect(gate.noFairRun, isEmpty);
          expect(gate.unretried, isEmpty);
        }
      });
    }

    test('a coverage batch ended at its time limit runs again whole: its '
        'coverage was never written', () async {
      makeRepo();
      final FakeLocal local = FakeLocal(
        infra: 'timed out after 10 min',
        infraAfterTests: true,
      );
      final FakeClient client = FakeClient((FakeHandle h) {
        h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
          expect(
            units.map((SchedUnit u) => u.path),
            unorderedEquals(local.started.single.files),
          );
          h
            ..remoteBatch('r1', 'self-mac', <int>[
              for (final SchedUnit u in units) u.id,
            ])
            ..emit(const SchedJobDone());
        };
        h.emit(
          SchedRunLocal(
            task: 't1',
            units: h.unitIds,
            slot: 0,
            childEnvironment: const <String, String>{},
          ),
        );
      });
      expect(await runTest(client, spec(coverage: true), local: local), 0);
      expect(client.handles.single.mores, hasLength(1));
    });

    /// Batch [task] of [ids] on [node], ended at its limit when only the first
    /// suite was through.
    void endedBatch(FakeHandle h, String task, String node, List<int> ids) {
      h.emit(SchedRemoteStarted(task: task, node: node, slot: 0, units: ids));
      for (final Map<String, Object?> e in <Map<String, Object?>>[
        <String, Object?>{'type': 'start', 'time': 0},
        <String, Object?>{
          'type': 'suite',
          'suite': <String, Object?>{'id': 0, 'path': h.pathOf(ids.first)},
          'time': 1,
        },
        <String, Object?>{
          'type': 'group',
          'group': <String, Object?>{
            'id': 50,
            'suiteID': 0,
            'parentID': null,
            'testCount': 1,
          },
          'time': 1,
        },
        <String, Object?>{
          'type': 'testStart',
          'test': <String, Object?>{'id': 1, 'name': 'works', 'suiteID': 0},
          'time': 2,
        },
        <String, Object?>{
          'type': 'testDone',
          'testID': 1,
          'result': 'success',
          'hidden': false,
          'skipped': false,
          'time': 3,
        },
        <String, Object?>{'type': 'done', 'success': false, 'time': 600000},
      ]) {
        h.emit(SchedRemoteLine(task, jsonEncode(e)));
      }
      h.emit(
        SchedRemoteDone(
          task: task,
          node: node,
          exitCode: 143,
          ran: const Duration(minutes: 10),
          infra: 'timed out after 10 min and was killed',
        ),
      );
    }

    test('a retry ended at its limit hands the batch held for it on to the '
        'next one', () async {
      makeRepo();
      final FakeLocal local = FakeLocal(
        stalled: true,
        infra: 'suite load stalled (test/c_test.dart) and was killed',
      );
      final FakeClient client = FakeClient((FakeHandle h) {
        h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
          final List<int> ids = <int>[for (final SchedUnit u in units) u.id];
          if (h.mores.length == 1) {
            expect(ids, hasLength(2));
            endedBatch(h, 'r1', 'self-mac', ids);
            return;
          }
          expect(ids, hasLength(1));
          expect(avoid, <int, String>{ids.single: 'self-mac'});
          h
            ..remoteBatch('r2', 'cloud-2', ids)
            ..emit(const SchedJobDone());
        };
        h.emit(
          SchedRunLocal(
            task: 't1',
            units: h.unitIds,
            slot: 0,
            childEnvironment: const <String, String>{},
          ),
        );
      });
      expect(await runTest(client, spec(), local: local), 0);
      expect(printed.last, contains('PASSED - 4 of 4 suites, 4 tests'));
      expect(
        batches().where(
          (Map<String, Object?> b) => b['purpose'] == 'recovered',
        ),
        hasLength(1),
      );
    });

    test(
      'a re-run without a turn in its batch is still the re-run of its red',
      () async {
        makeRepo();
        final Set<String> red = <String>{
          'test/a_test.dart',
          'test/b_test.dart',
        };
        final FakeClient client = FakeClient((FakeHandle h) {
          h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
            final List<int> ids = <int>[for (final SchedUnit u in units) u.id];
            if (ids.isEmpty) return;
            switch (h.mores.where((m) => m.units.isNotEmpty).length) {
              case 1:
                expect(ids, hasLength(2));
                endedBatch(h, 'r1', 'cloud-2', ids);
              case 2:
                expect(ids, hasLength(1));
                h.remoteBatch('r2', 'cloud-3', ids, red: red);
              default:
                h.emit(SchedUnplaceable(units: ids, why: 'no more machines'));
            }
          };
          h.remoteBatch('t1', 'cloud-1', h.unitIds, red: red);
        });
        expect(await runTest(client, spec()), kHeavyRedExit);
        expect(
          runLog(),
          contains('re-run of test/b_test.dart (red on cloud-1): redOnBoth'),
        );
        expect(
          batches().where((Map<String, Object?> b) => b['purpose'] == 'retry'),
          isEmpty,
        );
      },
    );

    test('a batch that timed out goes to another node, whatever its suites '
        'say of their test process', () async {
      makeRepo();
      final FakeLocal local = FakeLocal(
        gone: 'c_test.dart',
        infra: 'timed out after 10 min',
      );
      final FakeClient client = FakeClient((FakeHandle h) {
        h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
          expect(avoid, <int, String>{
            for (final SchedUnit u in units) u.id: kSchedLocalNode,
          });
          h.remoteBatch('r1', 'self-mac', <int>[
            for (final SchedUnit u in units) u.id,
          ]);
          h.emit(const SchedJobDone());
        };
        h.emit(
          SchedRunLocal(
            task: 't1',
            units: h.unitIds,
            slot: 0,
            childEnvironment: const <String, String>{},
          ),
        );
      });
      expect(await runTest(client, spec(), local: local), 0);
      expect(client.handles.single.mores, hasLength(1));
    });

    test('a local batch whose runner died before its done is retried '
        'elsewhere, its unstarted suites no red (BUG-6030)', () async {
      makeRepo();
      final FakeLocal local = FakeLocal(abortAfter: 2);
      final FakeClient client = FakeClient((FakeHandle h) {
        h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
          expect(units.length, 4, reason: 'the whole batch, once more');
          expect(avoid.values.toSet(), <String>{kSchedLocalNode});
          h.remoteBatch('r1', 'self-mac', <int>[
            for (final SchedUnit u in units) u.id,
          ]);
          h.emit(const SchedJobDone());
        };
        h.emit(
          SchedRunLocal(
            task: 't1',
            units: h.unitIds,
            slot: 0,
            childEnvironment: const <String, String>{},
          ),
        );
      });
      expect(await runTest(client, spec(), local: local), 0);
      expect(printed.last, contains('PASSED - 4 of 4'));
      expect(
        runLog(),
        contains('requeued on another node: the test runner exited 255'),
      );
      expect(batches().map((Map<String, Object?> b) => b['outcome']), <String>[
        'infra',
        'ok',
      ]);
    });

    // BUG-6986: exit 0 and a green done, not a word of two suites. It went
    // down as red with no re-run ("which test failed is not known").
    /// Batch [task] of [ids] on [node], only [told] of its suites reported.
    void quietBatch(
      FakeHandle h,
      String task,
      String node,
      List<int> ids, {
      required int told,
    }) {
      h.emit(SchedRemoteStarted(task: task, node: node, slot: 0, units: ids));
      for (final String l in suiteEvents(<String>[
        for (final int u in ids.take(told)) h.pathOf(u),
      ])) {
        h.emit(SchedRemoteLine(task, l));
      }
      h.emit(
        SchedRemoteDone(
          task: task,
          node: node,
          exitCode: 0,
          ran: const Duration(seconds: 3),
        ),
      );
    }

    test('a batch that reported success without a word of some suites goes to '
        'another node by itself (BUG-6986)', () async {
      makeRepo();
      final FakeClient client = FakeClient((FakeHandle h) {
        h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
          expect(units.length, 4, reason: 'the whole batch, once more');
          expect(avoid.values.toSet(), <String>{'self-mac'});
          h.remoteBatch('r2', 'self-linux', <int>[
            for (final SchedUnit u in units) u.id,
          ]);
          h.emit(const SchedJobDone());
        };
        quietBatch(h, 'r1', 'self-mac', h.unitIds, told: 2);
      });
      expect(await runTest(client, spec()), 0);
      expect(printed.last, contains('PASSED - 4 of 4'));
      expect(runLog(), contains('requeued on another node: 2 suite(s)'));
      expect(batches().map((Map<String, Object?> b) => b['outcome']), <String>[
        'infra',
        'ok',
      ]);
    });

    test('unreported on the other node too, or a test red there: never green, '
        'no third run (BUG-6986)', () async {
      for (final bool red in <bool>[false, true]) {
        makeRepo();
        int asked = 0;
        final FakeClient client = FakeClient((FakeHandle h) {
          h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
            if (units.isEmpty) return;
            final List<int> ids = <int>[for (final SchedUnit u in units) u.id];
            if (++asked > 1) {
              // The look at whose red it is: nobody can take it.
              h.emit(SchedUnplaceable(units: ids, why: 'none'));
              return;
            }
            red
                ? h.remoteBatch(
                    'r2',
                    'self-linux',
                    ids,
                    red: <String>{h.pathOf(ids.last)},
                  )
                : quietBatch(h, 'r2', 'self-linux', ids, told: 2);
            h.emit(const SchedJobDone());
          };
          quietBatch(h, 'r1', 'self-mac', h.unitIds, told: 2);
        });
        expect(await runTest(client, spec()), 1);
        expect(printed.last, contains('FAILED'));
        if (!red) expect(asked, 1);
      }
    });

    test('a batch whose runner dies again on its retry has no fair run: red '
        '(not PASSED), retried only once, no suite a "never started" red, '
        'the gate sees every suite without a fair run (BUG-6030)', () async {
      makeRepo();
      final FakeLocal local = FakeLocal(abortAfter: 2);
      final FakeClient client = FakeClient((FakeHandle h) {
        h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
          final List<int> ids = <int>[for (final SchedUnit u in units) u.id];
          final List<String> files = <String>[
            for (final int u in ids) h.pathOf(u),
          ];
          // The same suite takes the runner down there too.
          h.emit(
            SchedRemoteStarted(
              task: 'r1',
              node: 'self-mac',
              slot: 0,
              units: ids,
            ),
          );
          for (final String l in suiteEvents(
            files.take(2).toList(),
          )..removeLast()) {
            h.emit(SchedRemoteLine('r1', l));
          }
          h.emit(
            const SchedRemoteDone(
              task: 'r1',
              node: 'self-mac',
              exitCode: 255,
              ran: Duration(seconds: 3),
            ),
          );
          h.emit(const SchedJobDone());
        };
        h.emit(
          SchedRunLocal(
            task: 't1',
            units: h.unitIds,
            slot: 0,
            childEnvironment: const <String, String>{},
          ),
        );
      });
      expect(await runTest(client, spec(), local: local), kHeavyRedExit);
      expect(printed.last, startsWith('DIST TEST VERDICT: FAILED - '));
      expect(printed.last, contains('1 of 1 batch(es) failed'));
      expect(
        runLog(),
        contains('requeued on another node: the test runner exited 255'),
      );
      expect(client.handles.single.mores, hasLength(1), reason: 'one retry');
      expect(batches().map((Map<String, Object?> b) => b['outcome']), <String>[
        'infra',
        'infra',
      ]);
      // Every batch journalled `infra`: the gate reads those suites as
      // without a fair run, never as red (local_gate_baseline_test.dart
      // "infra" journal -> noFairRun).
    });

    test('a batch whose runner died with no other node for its retry stays '
        'red: no fair run, not PASSED (BUG-6030)', () async {
      makeRepo();
      final FakeLocal local = FakeLocal(abortAfter: 2);
      final FakeClient client = FakeClient((FakeHandle h) {
        h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
          h.emit(
            SchedUnplaceable(
              units: <int>[for (final SchedUnit u in units) u.id],
              why: 'no other node',
            ),
          );
          h.emit(const SchedJobDone());
        };
        h.emit(
          SchedRunLocal(
            task: 't1',
            units: h.unitIds,
            slot: 0,
            childEnvironment: const <String, String>{},
          ),
        );
      });
      expect(await runTest(client, spec(), local: local), kHeavyRedExit);
      expect(printed.last, startsWith('DIST TEST VERDICT: FAILED - '));
      expect(runLog(), contains('no other node for its retry'));
      expect(batches().single['outcome'], 'infra');
    });

    test('coverage from every batch is merged into one lcov', () async {
      makeRepo();
      const String lcovA = 'SF:lib/a.dart\nDA:1,1\nDA:2,0\nend_of_record\n';
      const String lcovB =
          'SF:/w/checkout/packages/demo/lib/a.dart\nDA:2,3\nend_of_record\n'
          'SF:/elsewhere/lib/x.dart\nDA:1,1\nend_of_record\n';
      final FakeLocal local = FakeLocal(coverage: lcovA);
      final FakeClient client = FakeClient((FakeHandle h) {
        h.emit(
          SchedRunLocal(
            task: 't1',
            units: h.unitIds.sublist(0, 2),
            slot: 0,
            childEnvironment: const <String, String>{},
          ),
        );
        h.remoteBatch(
          'r1',
          'self-mac',
          h.unitIds.sublist(2),
          extraLines: <String>[coverageLine(lcovB)],
        );
        h.onLocalDone = (_, _) => h.emit(const SchedJobDone());
      });
      expect(await runTest(client, spec(coverage: true), local: local), 0);
      expect(
        File('$repo/out/lcov.info').readAsStringSync(),
        'SF:lib/a.dart\nDA:1,1\nDA:2,3\nLF:2\nLH:2\nend_of_record\n',
      );
      expect(runLog(), contains('DIST COVERAGE:'));
      expect(runLog(), contains('1 records outside packages/demo/lib dropped'));
      expect(
        (client.handles.single.request.work as SchedTestWork).coverage,
        isTrue,
      );
    });

    for (final ({Exception reason, int code, String text}) c
        in <({Exception reason, int code, String text})>[
          (
            reason: const SchedHopeless(Duration(minutes: 12), Duration.zero),
            code: 75,
            text: 'NOT RUN - gives up now: predicted to wait about 12 more min',
          ),
          (
            reason: const SchedHopeless(null, Duration(seconds: 30)),
            code: 75,
            text: 'NOT RUN - not admitted after 30 s',
          ),
          (
            reason: const SchedSuperseded(),
            code: kSchedSupersededExit,
            text: 'NOT RUN - superseded by a newer run of the same command',
          ),
          (
            reason: const SchedJobTimedOut(Duration(minutes: 5)),
            code: 124,
            text: 'FAILED - over the 5 min limit',
          ),
        ]) {
      test('ended: ${c.reason.runtimeType} -> ${c.code}', () async {
        makeRepo();
        final FakeLocal local = FakeLocal(hang: true);
        final FakeClient client = FakeClient((FakeHandle h) {
          h.emit(
            SchedRunLocal(
              task: 't1',
              units: h.unitIds,
              slot: 0,
              childEnvironment: const <String, String>{},
            ),
          );
          local.onStart = (_) =>
              scheduleMicrotask(() => h.emit(SchedJobEnded(c.reason)));
        });
        expect(await runTest(client, spec(), local: local), c.code);
        expect(printed.last, 'DIST TEST VERDICT: ${c.text}');
        expect(client.handles.single.localDones.single.exitCode, isNull);
        expect(batches().single['outcome'], 'cancelled');
        expect(runLog(), contains(c.text));
      });
    }

    group('a stop reaches a local task in every phase (2026-11-30: only a '
        'running one)', () {
      test('while it prepares: it never starts', () async {
        makeRepo();
        final FakeLocal local = FakeLocal()..prepareGate = Completer<void>();
        final FakeClient client = FakeClient((FakeHandle h) {
          h.onLocalDone = (String task, int? code) =>
              h.emit(const SchedJobEnded(SchedJobTimedOut(Duration.zero)));
          h.emit(
            SchedRunLocal(
              task: 't1',
              units: h.unitIds,
              slot: 0,
              childEnvironment: const <String, String>{},
            ),
          );
          // The scheduler takes it back (its maxRun, a speculative win)
          // before prepare is done.
          h.emit(const SchedCancelLocal('t1'));
          // Prepare ends only once the stop has reached the task: the
          // stream may deliver the cancel after any number of microtasks.
          unawaited(() async {
            while (!File('$repo/run/run.log').existsSync() ||
                !runLog().contains('stopped by the scheduler')) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            local.prepareGate!.complete();
          }());
        });
        expect(await runTest(client, spec(), local: local), 124);
        expect(local.started, isEmpty);
        expect(client.handles.single.localDones.single.exitCode, isNull);
        expect(runLog(), contains('stopped by the scheduler (preparing)'));
      });

      test('while it waits for the worktree lock: the wait ends, it never '
          'starts', () async {
        makeRepo();
        if (lockHolderFor(repo) == null) {
          markTestSkipped('no worktree lock here (CI / FUSHI_HEAVY=off)');
          return;
        }
        final HeavyWorktreeLock held = await takeHeavyWorktreeLock(
          repo,
          'another run',
        );
        addTearDown(held.release);
        final FakeLocal local = FakeLocal();
        late final FakeHandle handle;
        final FakeClient client = FakeClient((FakeHandle h) {
          handle = h;
          h.onLocalDone = (String task, int? code) =>
              h.emit(const SchedJobEnded(SchedJobTimedOut(Duration.zero)));
          h.emit(
            SchedRunLocal(
              task: 't1',
              units: h.unitIds,
              slot: 0,
              childEnvironment: const <String, String>{},
            ),
          );
        });
        final Future<int> code = runTest(client, spec(), local: local);
        // Waiting for the lock another run holds.
        await untilReal(
          () => runLog().contains('waiting for it'),
          what: "runLog().contains('waiting for it')",
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
        handle.emit(const SchedCancelLocal('t1'));
        expect(await code.timeout(const Duration(seconds: 20)), 124);
        expect(local.started, isEmpty);
        expect(handle.localDones.single.exitCode, isNull);
        expect(runLog(), contains('stopped by the scheduler (waitingLock)'));
      });

      test("the job's own end stops a task still preparing", () async {
        makeRepo();
        final FakeLocal local = FakeLocal()..prepareGate = Completer<void>();
        final FakeClient client = FakeClient((FakeHandle h) {
          h.emit(
            SchedRunLocal(
              task: 't1',
              units: h.unitIds,
              slot: 0,
              childEnvironment: const <String, String>{},
            ),
          );
          h.emit(const SchedJobEnded(SchedSuperseded()));
          scheduleMicrotask(() => local.prepareGate!.complete());
        });
        expect(
          await runTest(client, spec(), local: local),
          kSchedSupersededExit,
        );
        expect(local.started, isEmpty);
        expect(client.handles.single.localDones.single.exitCode, isNull);
      });
    });

    test('a usage error is refused before submitting', () async {
      makeRepo();
      final FakeClient client = FakeClient((_) => fail('submitted'));
      final int code = await runSchedTestJob(
        client,
        SchedTestJobSpec(
          repoRoot: repo,
          package: 'packages/demo',
          paths: const <String>['lib'],
          localBookMb: 1,
          localCapMb: 1,
          label: 'x',
          outputDir: '$repo/run',
        ),
        out: printed.add,
        err: printed.add,
        local: FakeLocal(),
        source: fakeSource,
      );
      expect(code, 64);
      expect(printed.last, contains('only paths under test/'));
    });
  });

  group('suites with a green that holds', () {
    late SuiteCheckout checkout;
    late Directory store;

    setUp(() {
      checkout = SuiteCheckout(Directory(repo));
      makeRepo();
      store = Directory('${tmp.path}/suites');
    });

    /// Runs the four suites on a node; the units it was given, by path.
    Future<({int code, List<String> given, String verdict})> go({
      Set<String> red = const <String>{},
      bool record = true,
      String? snapshotTree,
      void Function(SuiteMemory m)? then,
    }) async {
      final SuiteMemory memory = await checkout.memory(
        store,
        package: 'packages/demo',
      );
      final List<String> given = <String>[];
      final FakeClient client = FakeClient((FakeHandle h) {
        given.addAll(h.request.units.map((SchedUnit u) => u.path));
        h.onMore = (List<SchedUnit> units, Map<int, String> avoid) {
          // Green on the other machine: the red was the first one's own.
          h.remoteBatch('t2', 'm2', <int>[
            for (final SchedUnit u in units) u.id,
          ]);
        };
        h.remoteBatch(
          't1',
          'm1',
          h.unitIds,
          red: red,
          extraLines: <String>[
            if (record)
              suiteReadsLine(
                <String>[
                  'P\t1\tdocs/note.md\n',
                  for (final String p in given)
                    'L\tx\nT\tfile:///n/packages/demo/$p\nR\t1\n',
                ].join(),
              ),
          ],
        );
      });
      printed.clear();
      final int code = await runSchedTestJob(
        client,
        spec(),
        out: printed.add,
        err: printed.add,
        local: FakeLocal(),
        source: (String root, void Function(String line) log) async =>
            SchedJobSource(
              snapshot: SchedSnapshot(
                repoRoot: root,
                commit: 'c0ffee0000000000000000000000000000000000',
                base: 'base',
                tree: snapshotTree ?? memory.tree,
              ),
              flutterVersion: '3.50.0',
            ),
        memory: memory,
      ).timeout(const Duration(seconds: 20));
      then?.call(memory);
      memory.remember();
      return (code: code, given: given, verdict: printed.last);
    }

    test('are not submitted; the verdict says how many ran', () async {
      final ({int code, List<String> given, String verdict}) first = await go();
      expect(first.code, 0);
      expect(first.given, hasLength(4));
      expect(first.verdict, isNot(contains('from cache')));
      expect(runLog(), isNot(contains(kSuiteReadsEvent)));

      checkout.write('packages/demo/test/b_test.dart', '// edited\n');
      final ({int code, List<String> given, String verdict}) second =
          await go();
      expect(second.code, 0);
      expect(second.given, <String>['test/b_test.dart']);
      expect(
        second.verdict,
        startsWith('DIST TEST VERDICT: PASSED - 4 of 4 suites, 4 tests ran'),
      );
      expect(
        second.verdict,
        endsWith('; 3 suite(s) from cache (3 tests), 1 suite(s) run (1 tests)'),
      );

      final ({int code, List<String> given, String verdict}) third = await go();
      expect(third.code, 0);
      expect(third.given, isEmpty, reason: 'nothing to submit');
      expect(third.verdict, contains('PASSED - 4 of 4 suites, 4 tests'));
      expect(third.verdict, contains('4 suite(s) from cache'));

      checkout.write('docs/note.md', 'every one of them read it');
      expect((await go()).given, hasLength(4));
    });

    test('a red one runs again, though another machine had it green', () async {
      final ({int code, List<String> given, String verdict}) first = await go(
        red: <String>{'test/a_test.dart'},
      );
      expect(first.code, isNot(0));
      final ({int code, List<String> given, String verdict}) second = await go(
        red: <String>{'test/a_test.dart'},
      );
      expect(second.given, <String>['test/a_test.dart']);
      expect(second.code, isNot(0));
      expect(second.verdict, contains('FAILED'));
      expect(second.verdict, contains('3 suite(s) from cache'));
    });

    test('nothing is remembered of a run without records, or of a snapshot '
        'of another tree', () async {
      await go(record: false);
      expect((await go(snapshotTree: 'other')).given, hasLength(4));
      expect((await go()).given, hasLength(4));
      expect((await go()).given, isEmpty);
    });
  });

  group('single jobs', () {
    SchedSingleJobSpec single(SchedJobKind kind, SchedWork? work) =>
        SchedSingleJobSpec(
          kind: kind,
          repoRoot: repo,
          cwd: '$repo/fushi',
          label: kind == SchedJobKind.analyze
              ? 'flutter analyze --no-pub'
              : 'flutter build apk --release',
          work: work,
          remoteAllowed: true,
          localBookMb: 3000,
          localCapMb: 6000,
          outputDir: '$repo/run',
        );
    const SchedAnalyzeWork analyze = SchedAnalyzeWork(
      options: <String>[],
      paths: <String>[],
    );
    final SchedBuildWork build = SchedBuildWork.of(
      distBuildOf(<String>['flutter', 'build', 'apk', '--release'])!,
    );

    test(
      'placed here: a build holds the worktree lock, an analyze does not',
      () async {
        for (final (SchedJobKind kind, SchedWork work)
            in <(SchedJobKind, SchedWork)>[
              (SchedJobKind.build, build),
              (SchedJobKind.analyze, analyze),
            ]) {
          final List<Map<String, String>> envs = <Map<String, String>>[];
          final FakeClient client = FakeClient((FakeHandle h) {
            h.emit(
              const SchedRunLocal(
                task: 't1',
                units: <int>[0],
                slot: 3,
                childEnvironment: <String, String>{'FUSHI_HEAVY_LEASE': '1'},
              ),
            );
          });
          final int code = await runSchedSingleJob(
            client,
            single(kind, work),
            runHere: (SchedRunLocal g, SchedLocalTask _) async {
              envs.add(g.childEnvironment);
              return 0;
            },
            out: printed.add,
            err: printed.add,
            source: fakeSource,
          );
          expect(code, 0, reason: '$kind');
          final bool writes = kind == SchedJobKind.build;
          expect(client.handles.single.request.worktreeExclusive, writes);
          expect(envs.single['FUSHI_HEAVY_LEASE'], '1');
          expect(
            envs.single[kHeavyWorktreeLockEnv],
            writes ? lockHolderFor(repo) : null,
            reason: '$kind',
          );
        }
      },
    );

    test('placed here: the entry runs it, its code counts', () async {
      final List<String> ran = <String>[];
      final FakeClient client = FakeClient((FakeHandle h) {
        h.emit(
          const SchedRunLocal(
            task: 't1',
            units: <int>[0],
            slot: 3,
            childEnvironment: <String, String>{},
          ),
        );
      });
      final int code = await runSchedSingleJob(
        client,
        single(SchedJobKind.analyze, analyze),
        runHere: (SchedRunLocal g, SchedLocalTask _) async {
          ran.add(g.task);
          return 3;
        },
        out: printed.add,
        err: printed.add,
        source: fakeSource,
      );
      expect(code, 3);
      expect(ran, <String>['t1']);
      expect(client.handles.single.localDones.single, (
        task: 't1',
        exitCode: 3,
      ));
      expect(client.handles.single.request.kind, SchedJobKind.analyze);
      expect(batches().single['node'], kSchedLocalNode);
      expect(batches().single['outcome'], 'failed');
    });

    group('another repository\'s cargo run', () {
      const SchedGuestWork tests = SchedGuestWork(
        repo: 'fushi-layout',
        dir: '',
        verb: 'test',
        args: <String>['--package=fl_engine'],
      );

      /// Ran elsewhere with [exitCode] and [lines]; here it exits 5. The code
      /// of the job, and whether it ran here too.
      Future<({int code, bool here})> run(
        SchedGuestWork work,
        int exitCode,
        List<String> lines,
      ) async {
        bool here = false;
        int round = 0;
        final FakeClient client = FakeClient((FakeHandle h) {
          if (round++ > 0) {
            expect(h.request.snapshot, isNull);
            h.emit(
              const SchedRunLocal(
                task: 't2',
                units: <int>[0],
                slot: 0,
                childEnvironment: <String, String>{},
              ),
            );
            return;
          }
          h.emit(
            const SchedRemoteStarted(
              task: 'r1',
              node: 'cloud-1',
              slot: 0,
              units: <int>[0],
            ),
          );
          for (final String l in lines) {
            h.emit(SchedRemoteLine('r1', l));
          }
          h.emit(
            SchedRemoteDone(
              task: 'r1',
              node: 'cloud-1',
              exitCode: exitCode,
              ran: const Duration(seconds: 9),
            ),
          );
        });
        final int code = await runSchedSingleJob(
          client,
          single(SchedJobKind.guest, work),
          runHere: (SchedRunLocal g, SchedLocalTask _) async {
            here = true;
            return 5;
          },
          out: printed.add,
          err: printed.add,
          source: fakeSource,
        );
        expect(client.handles.first.request.worktreeExclusive, isFalse);
        return (code: code, here: here);
      }

      const String ran =
          'test result: ok. 3 passed; 0 failed; 1 ignored; 0 measured; 9 filtered out';
      const String none =
          'test result: ok. 0 passed; 0 failed; 0 ignored; 0 measured; 9 filtered out';

      // The scripts that need node run on cloud machines only: a machine
      // without one takes the run all the same.
      test('needs cargo, not node', () {
        expect(schedWorkNeeds(tests), const <String>{'cargo'});
      });

      test(
        'a cloud test needs fresh positive evidence for this exact driver',
        () async {
          for (final String verb in const <String>[
            'go-test',
            'dotnet-test',
            'cmake-test',
            'gradle-test',
            'gradlew-test',
          ]) {
            final String profile = verb == 'gradlew-test'
                ? 'gradle'
                : verb.split('-').first;
            final SchedGuestWork work = SchedGuestWork(
              repo: 'project-$profile-${'a' * 32}',
              dir: '',
              verb: verb,
              args: profile == 'gradle'
                  ? const <String>['test']
                  : const <String>[],
            );
            expect(
              await run(work, 0, <String>['::fushi-guest tests:: $verb 2']),
              (code: 0, here: false),
            );
            expect(
              await run(work, 0, <String>[
                ran,
                '::fushi-guest tests:: invalid-test 2',
                '::fushi-guest tests:: $verb 0',
                'log ::fushi-guest tests:: $verb 1',
                '::fushi-guest tests:: $verb 1 cached',
              ]),
              (code: 5, here: true),
            );
            expect(
              await run(work, 1, <String>['::fushi-guest tests:: $verb 2']),
              (code: 5, here: true),
            );
          }
        },
      );

      test('green elsewhere is green, and says it is a Linux green', () async {
        expect(await run(tests, 0, <String>[none, ran]), (
          code: 0,
          here: false,
        ));
        expect(printed.last, contains('green on Linux (cloud-1)'));
      });

      test('red there, or green without a test run, is run here', () async {
        expect(await run(tests, 101, <String>[ran]), (code: 5, here: true));
        expect(await run(tests, 0, <String>[none]), (code: 5, here: true));
        expect(printed.join('\n'), contains('no test ran on cloud-1'));
      });

      test(
        'each guest operation needs its own positive summary on a cloud worker',
        () async {
          for (final (String repo, String verb, String passed)
              in <(String, String, String)>[
                (
                  'fushi-subtitles',
                  'dart-test',
                  '00:03 +4 ~1: All tests passed!',
                ),
                ('fushi-subtitles', 'dart-analyze', 'No issues found!'),
                ('fushi-moe', 'npm-verify', '# pass 8'),
                ('fushi-moe', 'npm-verify', 'ℹ pass 8'),
                ('project-node-${'1' * 32}', 'node-test', '# pass 2'),
                ('project-npm-${'1' * 32}', 'npm-test', 'ℹ pass 2'),
                (
                  'project-flutter-${'1' * 32}',
                  'flutter-test',
                  '00:03 +2: All tests passed!',
                ),
                (
                  'project-flutter-${'1' * 32}',
                  'flutter-analyze',
                  'No issues found! (ran in 1.3s)',
                ),
                (
                  'project-python-${'1' * 32}',
                  'python-unittest',
                  'Ran 1 test in 0.019s',
                ),
              ]) {
            final SchedGuestWork work = SchedGuestWork(
              repo: repo,
              dir: '',
              verb: verb,
              args: const <String>[],
            );
            expect(await run(work, 0, <String>[passed]), (
              code: 0,
              here: false,
            ), reason: verb);
            expect(
              await run(work, 0, <String>[
                ran,
                '# pass 0',
                'Ran 0 tests in 0.000s',
                '00:00 +0: All tests passed!',
              ]),
              (code: 5, here: true),
              reason: verb,
            );
            expect(await run(work, 1, <String>[passed]), (
              code: 5,
              here: true,
            ), reason: verb);
          }
        },
      );

      test(
        'unittest skips are deducted on the attempt that reported them',
        () async {
          final SchedGuestWork work = SchedGuestWork(
            repo: 'project-python-${'a' * 32}',
            dir: '',
            verb: 'python-unittest',
            args: const <String>[],
          );
          const String summary = 'Ran 2 tests in 0.009s';
          expect(await run(work, 0, <String>[summary, 'OK (skipped=2)']), (
            code: 5,
            here: true,
          ));
          expect(await run(work, 0, <String>[summary, 'OK (skipped=1)']), (
            code: 0,
            here: false,
          ));
        },
      );

      test('clippy runs no tests', () async {
        const SchedGuestWork clippy = SchedGuestWork(
          repo: 'fushi-layout',
          dir: '',
          verb: 'clippy',
          args: <String>[],
        );
        expect(await run(clippy, 0, <String>[]), (code: 0, here: false));
      });
    });

    group('a local run that cannot start while a remote copy is out ends '
        'red, never hangs (review of #4694: a remote copy that failed was '
        'only a note, and the job waited for it forever)', () {
      for (final bool remoteFirst in <bool>[true, false]) {
        test(remoteFirst ? 'copy lost first' : 'copy lost after', () async {
          final FakeClient client = FakeClient((FakeHandle h) {
            h
              ..emit(
                const SchedRemoteStarted(
                  task: 'r1',
                  node: 'self-mac',
                  slot: 0,
                  units: <int>[0],
                ),
              )
              ..emit(
                const SchedRunLocal(
                  task: 't1',
                  units: <int>[0],
                  slot: 0,
                  childEnvironment: <String, String>{},
                ),
              );
            const SchedRemoteLost lost = SchedRemoteLost(
              task: 'r1',
              node: 'self-mac',
              why: 'other: ssh dropped',
            );
            if (remoteFirst) {
              h.emit(lost);
            } else {
              h.onLocalDone = (String task, int? exitCode) {
                scheduleMicrotask(() => h.emit(lost));
              };
            }
          });
          final int code = await runSchedSingleJob(
            client,
            single(SchedJobKind.analyze, analyze),
            runHere: (_, _) async {
              await Future<void>.delayed(Duration.zero);
              throw StateError('cannot start');
            },
            out: printed.add,
            err: printed.add,
            source: fakeSource,
          ).timeout(const Duration(seconds: 10));
          expect(code, kHeavyRedExit);
          expect(
            batches().map((Map<String, Object?> b) => b['outcome']),
            containsAll(<String>['infra']),
          );
        });
      }

      test('the daemon has nothing more for the job', () async {
        final FakeClient client = FakeClient((FakeHandle h) {
          h
            ..emit(
              const SchedRemoteStarted(
                task: 'r1',
                node: 'self-mac',
                slot: 0,
                units: <int>[0],
              ),
            )
            ..emit(
              const SchedRunLocal(
                task: 't1',
                units: <int>[0],
                slot: 0,
                childEnvironment: <String, String>{},
              ),
            );
          h.onLocalDone = (String task, int? exitCode) {
            scheduleMicrotask(() => h.emit(const SchedJobDone()));
          };
        });
        final int code = await runSchedSingleJob(
          client,
          single(SchedJobKind.analyze, analyze),
          runHere: (_, _) async => throw StateError('cannot start'),
          out: printed.add,
          err: printed.add,
          source: fakeSource,
        ).timeout(const Duration(seconds: 10));
        expect(code, kHeavyRedExit);
      });
    });

    test('placed elsewhere: its lines, then DIST ANALYZE', () async {
      final FakeClient client = FakeClient((FakeHandle h) {
        h
          ..emit(
            const SchedRemoteStarted(
              task: 'r1',
              node: 'self-mac',
              slot: 0,
              units: <int>[0],
            ),
          )
          ..emit(const SchedRemoteLine('r1', 'Analyzing fushi...'))
          ..emit(const SchedRemoteLine('r1', 'No issues found!'))
          ..emit(
            const SchedRemoteDone(
              task: 'r1',
              node: 'self-mac',
              exitCode: 0,
              ran: Duration(seconds: 41),
            ),
          )
          ..emit(const SchedJobDone());
      });
      final int code = await runSchedSingleJob(
        client,
        single(SchedJobKind.analyze, analyze),
        runHere: (_, _) async => fail('ran here'),
        out: printed.add,
        err: printed.add,
        source: fakeSource,
      );
      expect(code, 0);
      expect(printed, contains('No issues found!'));
      expect(printed.last, 'DIST ANALYZE: ran on self-mac in 41s -> exit 0');
      expect(client.handles.single.request.snapshot, isNotNull);
      expect(client.handles.single.request.work, isA<SchedAnalyzeWork>());
      expect(
        File('$repo/run/analyze.self-mac.log').readAsStringSync(),
        'Analyzing fushi...\nNo issues found!\n',
      );
      expect(runLog(), contains('DIST ANALYZE: ran on self-mac'));
      expect(batches().single['node'], 'self-mac');
    });

    test('a compile check red elsewhere is built here once more', () async {
      final FakeClient client = FakeClient((FakeHandle h) {
        if (h.request.snapshot != null) {
          h
            ..emit(
              const SchedRemoteStarted(
                task: 'r1',
                node: 'self-linux',
                slot: 0,
                units: <int>[0],
              ),
            )
            ..emit(const SchedRemoteLine('r1', 'FAILURE: Build failed'))
            ..emit(
              const SchedRemoteDone(
                task: 'r1',
                node: 'self-linux',
                exitCode: 1,
                ran: Duration(seconds: 9),
              ),
            );
        } else {
          h.emit(
            const SchedRunLocal(
              task: 't2',
              units: <int>[0],
              slot: 0,
              childEnvironment: <String, String>{},
            ),
          );
        }
      });
      int here = 0;
      final int code = await runSchedSingleJob(
        client,
        single(SchedJobKind.build, build),
        runHere: (_, _) async {
          here++;
          return 0;
        },
        out: printed.add,
        err: printed.add,
        source: fakeSource,
      );
      expect(code, 0, reason: 'this machine\'s build counts');
      expect(here, 1);
      expect(client.handles, hasLength(2));
      expect(client.handles.first.request.work, isA<SchedBuildWork>());
      expect(
        client.handles.first.request.units.single.platforms,
        isNull,
        reason: 'an android build runs on every platform',
      );
      expect(client.handles.last.request.snapshot, isNull);
      expect(
        printed,
        contains(
          'DIST BUILD: ${build.build.label} ran on self-linux in 9s '
          '-> exit 1',
        ),
      );
      expect(runLog(), contains('building here once more'));
      expect(batches().map((Map<String, Object?> b) => b['node']), <String>[
        'self-linux',
        'local',
      ]);
    });

    test(
      'a stop reaches a single local task while it prepares and while '
      'its command starts (2026-11-30: heavy had nothing to kill yet)',
      () async {
        final Completer<void> prepared = Completer<void>();
        final List<String> stopped = <String>[];
        late final FakeHandle handle;
        final FakeClient client = FakeClient((FakeHandle h) {
          handle = h;
          h.emit(
            const SchedRunLocal(
              task: 't1',
              units: <int>[0],
              slot: 3,
              childEnvironment: <String, String>{},
            ),
          );
        });
        final Future<int> code = runSchedSingleJob(
          client,
          single(SchedJobKind.analyze, analyze),
          runHere: (SchedRunLocal g, SchedLocalTask task) async {
            task.enter(SchedLocalPhase.preparing);
            handle
              ..emit(const SchedCancelLocal('t1'))
              ..emit(
                const SchedJobEnded(SchedJobTimedOut(Duration(minutes: 1))),
              );
            await prepared.future;
            // The command starts: its stop runs at once.
            task.running(() async => stopped.add('killed'));
            return 0;
          },
          out: printed.add,
          err: printed.add,
          source: fakeSource,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        prepared.complete();
        expect(await code, 124);
        expect(stopped, <String>['killed']);
        expect(handle.localDones.single.exitCode, isNull);
        expect(runLog(), contains('stopped by the scheduler (preparing)'));
      },
    );

    test('a compile check red elsewhere stands when this machine may not or '
        'cannot build it (macOS build on Windows, --no-local, --workers '
        'without local): the red is the verdict, never 75', () async {
      final SchedBuildWork mac = SchedBuildWork.of(
        distBuildOf(<String>['flutter', 'build', 'macos', '--debug'])!,
      );
      for (final (String what, SchedSingleJobSpec spec, SchedWork work)
          in <(String, SchedSingleJobSpec, SchedWork)>[
            ('macos build, windows host', single(SchedJobKind.build, mac), mac),
            (
              '--no-local',
              SchedSingleJobSpec(
                kind: SchedJobKind.build,
                repoRoot: repo,
                cwd: '$repo/fushi',
                label: 'flutter build apk --release',
                work: build,
                remoteAllowed: true,
                localAllowed: false,
                localBookMb: 3000,
                localCapMb: 6000,
                outputDir: '$repo/run',
              ),
              build,
            ),
            (
              '--workers without local',
              SchedSingleJobSpec(
                kind: SchedJobKind.build,
                repoRoot: repo,
                cwd: '$repo/fushi',
                label: 'flutter build apk --release',
                work: build,
                remoteAllowed: true,
                nodes: <String>{'self-mac'},
                localBookMb: 3000,
                localCapMb: 6000,
                outputDir: '$repo/run',
              ),
              build,
            ),
          ]) {
        expect(spec.work, work);
        final FakeClient client = FakeClient((FakeHandle h) {
          h
            ..emit(
              const SchedRemoteStarted(
                task: 'r1',
                node: 'self-mac',
                slot: 0,
                units: <int>[0],
              ),
            )
            ..emit(
              const SchedRemoteDone(
                task: 'r1',
                node: 'self-mac',
                exitCode: 1,
                ran: Duration(seconds: 9),
              ),
            );
        });
        final int code = await runSchedSingleJob(
          client,
          spec,
          runHere: (_, _) async => fail('built here ($what)'),
          out: printed.add,
          err: printed.add,
          source: fakeSource,
          hostPlatform: DistPlatform.windows,
        );
        expect(code, 1, reason: what);
        expect(client.handles, hasLength(1), reason: what);
        expect(printed.last, contains('so that result stands'), reason: what);
      }
    });

    test('a single job no node can run exits 72 (not run), not 75', () async {
      final FakeClient client = FakeClient((FakeHandle h) {
        h.emit(const SchedUnplaceable(units: <int>[0], why: 'no macos node'));
      });
      final int code = await runSchedSingleJob(
        client,
        single(SchedJobKind.analyze, analyze),
        runHere: (_, _) async => fail('ran here'),
        out: printed.add,
        err: printed.add,
        source: fakeSource,
      );
      expect(code, kSchedUnplaceableExit);
      expect(code, isNot(kSchedHopelessExit));
      expect(printed.last, contains('NOT RUN - no node can run it'));
    });

    test('a single job no node was available for during stalledFor exits 75 '
        '(a wait that ran out), not 72', () async {
      final FakeClient client = FakeClient((FakeHandle h) {
        h.emit(
          const SchedUnplaceable(
            units: <int>[0],
            why: 'stalled for 600 s in total',
            stalled: true,
          ),
        );
      });
      final int code = await runSchedSingleJob(
        client,
        single(SchedJobKind.analyze, analyze),
        runHere: (_, _) async => fail('ran here'),
        out: printed.add,
        err: printed.add,
        source: fakeSource,
      );
      expect(code, kSchedHopelessExit);
      expect(
        printed.last,
        contains('NOT RUN - no node was available: stalled for 600 s'),
      );
    });

    test('a job stream that closes without an end is the scheduler going '
        'away (71, resubmitted once by the entry), not 75', () async {
      final FakeClient client = FakeClient((FakeHandle h) => h.close());
      final int code = await runSchedSingleJob(
        client,
        single(SchedJobKind.analyze, analyze),
        runHere: (_, _) async => fail('ran here'),
        out: printed.add,
        err: printed.add,
        source: fakeSource,
      );
      expect(code, kSchedUnavailableExit);
      expect(printed.last, contains('closed the job without ending it'));
    });

    test('hopeless single job exits 75 with the reason', () async {
      final FakeClient client = FakeClient((FakeHandle h) {
        h.emit(
          const SchedJobEnded(
            SchedHopeless(Duration(minutes: 20), Duration.zero),
          ),
        );
      });
      final int code = await runSchedSingleJob(
        client,
        single(SchedJobKind.analyze, analyze),
        runHere: (_, _) async => fail('ran here'),
        out: printed.add,
        err: printed.add,
        source: fakeSource,
      );
      expect(code, 75);
      expect(
        printed.last,
        'DIST ANALYZE: NOT RUN - gives up now: predicted to wait about 20 '
        'more min',
      );
    });
  });

  test(
    "pub warm key: the snapshot's own worker_prepare.sh pub_key line, run by "
    'bash on a checkout of it, gives the same key (review of #4694: a '
    'copied input list missed patched_pub.dart)',
    () async {
      final String? bashExecutable = resolveGitBashOrSkip(markTestSkipped);
      if (bashExecutable == null) return;
      Future<ProcessResult> git(List<String> args) =>
          Process.run('git', <String>['-C', repo, ...args]);
      await git(<String>['init', '-q']);
      await git(<String>['config', 'user.email', 't@example.invalid']);
      await git(<String>['config', 'user.name', 't']);
      await git(<String>['config', 'core.autocrlf', 'false']);
      // This checkout's script, plus an input it may gain later: the key
      // follows whatever the snapshot's script says.
      final String real = File(
        '${Directory.current.parent.path}/$kSchedWorkerPreparePath',
      ).readAsStringSync();
      // Appended on the pub_key line itself (its only `| git hash-object`),
      // whatever its last pathspec is today.
      const String pubKeyEnd = ' | git hash-object --stdin)';
      expect(pubKeyEnd.allMatches(real), hasLength(1));
      final String script = real.replaceFirst(
        pubKeyEnd,
        ' \\\n  fushi/tool/extra_input.dart$pubKeyEnd',
      );
      for (final String p in <String>[
        'pubspec.yaml',
        'pubspec.lock',
        'a/pubspec.yaml',
        'a.b/pubspec.yaml',
        'packages/x/pubspec.lock',
        'ci/patches/one.patch',
        'ci/apply-patches.sh',
        'ci/other.sh',
        'fushi/tool/extra_input.dart',
        'lib/main.dart',
      ]) {
        File('$repo/$p')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('content of $p\n');
      }
      File('$repo/$kSchedWorkerPreparePath')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(script);
      await git(<String>['add', '-A']);
      await git(<String>['commit', '-q', '-m', 'x']);
      expect(
        schedPubKeyPathspecs(script),
        contains('fushi/tool/extra_input.dart'),
      );
      // The worker's own computation: the script's pub_key assignment
      // evaluated by bash in the checkout.
      final RegExpMatch line = RegExp(
        r'^pub_key=\$\((?:[^\n]*\\\r?\n)*[^\n]*\)\s*$',
        multiLine: true,
      ).firstMatch(script)!;
      final String assignment = line.group(0)!.replaceAll('\r\n', '\n').trim();
      final ProcessResult bash = await Process.run(bashExecutable, <String>[
        '-c',
        '$assignment\nprintf %s "\$pub_key"',
      ], workingDirectory: repo);
      expect(
        bash.exitCode,
        0,
        reason:
            'bash=$bashExecutable\n'
            'stdout:\n${bash.stdout}\n'
            'stderr:\n${bash.stderr}',
      );
      final String tree =
          '${(await git(<String>['rev-parse', 'HEAD^{tree}'])).stdout}'.trim();
      expect(await schedPubWarmKey(repo, tree), '${bash.stdout}');
    },
  );

  test('pub warm key: Windows prefers Git Bash over WSL System32\\bash.exe '
      'and skips with a clear reason when Git Bash is unavailable', () {
    bool Function(String) winFiles(Iterable<String> paths) {
      final Set<String> set = <String>{
        for (final String p in paths) p.replaceAll('/', r'\').toLowerCase(),
      };
      return (String candidate) =>
          set.contains(candidate.replaceAll('/', r'\').toLowerCase());
    }

    final List<String> skippedWithGitBash = <String>[];
    final String? found = resolveGitBashOrSkip(
      skippedWithGitBash.add,
      isWindows: true,
      environment: const <String, String>{
        'SystemRoot': r'C:\Windows',
        'PATH': r'C:\Windows\System32;C:\Program Files\Git\bin',
      },
      fileExists: winFiles(const <String>[
        r'C:\Windows\System32\bash.exe',
        r'C:\Program Files\Git\bin\bash.exe',
      ]),
    );
    expect(found, r'C:\Program Files\Git\bin\bash.exe');
    expect(skippedWithGitBash, isEmpty);

    final List<String> skippedWithoutGitBash = <String>[];
    final String? missing = resolveGitBashOrSkip(
      skippedWithoutGitBash.add,
      isWindows: true,
      environment: const <String, String>{
        'SystemRoot': r'C:\Windows',
        'PATH': r'C:\Windows\System32',
      },
      fileExists: winFiles(const <String>[r'C:\Windows\System32\bash.exe']),
    );
    expect(missing, isNull);
    expect(skippedWithoutGitBash, <String>[kGitBashUnavailableReason]);
  });

  test(
    'a native-only fix keeps pub warm but escapes a failed preparation',
    () async {
      Future<String> git(List<String> args) async {
        final ProcessResult result = await Process.run('git', <String>[
          '-C',
          repo,
          ...args,
        ]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
        return result.stdout.toString().trim();
      }

      await git(<String>['init', '-q']);
      File('$repo/$kSchedWorkerPreparePath')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          File(
            '${Directory.current.parent.path}/$kSchedWorkerPreparePath',
          ).readAsStringSync(),
        );
      File('$repo/pubspec.lock').writeAsStringSync('locked');
      final File rust = File('$repo/native/fushi_fsrs/src/store/caches.rs')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('#[cfg(test)] fn lineage_ids() {}');
      await git(<String>['add', '-A']);
      final String broken = await git(<String>['write-tree']);
      rust.writeAsStringSync('fn lineage_ids() {}');
      await git(<String>['add', '-A']);
      final String fixed = await git(<String>['write-tree']);
      expect(
        await schedPubWarmKey(repo, broken),
        await schedPubWarmKey(repo, fixed),
      );
      String key(String tree, String commit) => SchedJobSource(
        snapshot: SchedSnapshot(
          repoRoot: repo,
          commit: commit,
          base: 'base',
          tree: tree,
        ),
      ).prepareKey;
      final String failedKey = key(broken, 'first');
      expect(key(fixed, 'first'), isNot(failedKey));
      expect(key(broken, 'other'), failedKey);
      expect(failedKey, isNot(await schedPubWarmKey(repo, broken)));
    },
  );

  test('schedPubKeyPathspecs: the real script parses; a changed formula '
      'fails loudly', () {
    final List<String> specs = schedPubKeyPathspecs(
      File(
        '${Directory.current.parent.path}/$kSchedWorkerPreparePath',
      ).readAsStringSync(),
    );
    expect(
      specs,
      containsAll(<String>[':(glob)**/pubspec.yaml', 'ci/patches']),
    );
    expect(
      () => schedPubKeyPathspecs('pub_key=\$(sha1sum pubspec.lock)\n'),
      throwsFormatException,
    );
  });

  group('local runner (real processes)', () {
    final String root = Directory.current.parent.absolute.path.replaceAll(
      r'\',
      '/',
    );
    SchedLocalRunner runner() => SchedLocalRunner(
      repoRoot: root,
      work: const SchedTestWork(package: 'packages/fushi_core'),
      nativeLibs: false,
    );

    test('dart test of a pure Dart package, JSON events back', () async {
      final File suite = File('${tmp.path}/green_test.dart')
        ..writeAsStringSync(
          "import 'package:test/test.dart';\n"
          "void main() { test('one', () => expect(1 + 1, 2)); }\n",
        );
      final SchedLocalRunner r = runner();
      expect(await r.prepare((_) {}), isNull);
      final IOSink err = File('${tmp.path}/err.log').openWrite();
      final SchedLocalRun run = await r
          .start(
            SchedLocalBatchRequest(
              task: 't1',
              files: <String>[suite.path],
              environment: const <String, String>{},
              timeout: const Duration(minutes: 3),
              stderrLog: err,
            ),
          )
          .done;
      await err.close();
      expect(run.infraError, isNull);
      expect(
        run.exitCode,
        0,
        reason: <String>[
          ...run.lines,
          File('${tmp.path}/err.log').readAsStringSync(),
        ].join('\n'),
      );
      expect(
        run.lines.where((String l) => l.contains('"type":"done"')).single,
        contains('"success":true'),
      );
      expect(
        run.lines.where((String l) => l.contains('"type":"testDone"')),
        isNotEmpty,
      );
    }, timeout: const Timeout(Duration(minutes: 4)));

    test('cancel kills the batch tree', () async {
      final File suite = File('${tmp.path}/hang_test.dart')
        ..writeAsStringSync(
          "import 'package:test/test.dart';\n"
          "void main() { test('hangs', () async {\n"
          '  await Future<void>.delayed(const Duration(minutes: 5));\n'
          '}); }\n',
        );
      final IOSink err = File('${tmp.path}/err.log').openWrite();
      late SchedLocalBatch batch;
      final Completer<void> started = Completer<void>();
      batch = runner().start(
        SchedLocalBatchRequest(
          task: 't1',
          files: <String>[suite.path],
          environment: const <String, String>{},
          timeout: const Duration(minutes: 3),
          stderrLog: err,
          onLine: (String l) {
            if (l.contains('"type":"testStart"') && !started.isCompleted) {
              started.complete();
            }
          },
        ),
      );
      // If compilation failed there will never be a testStart. Surface
      // the child error immediately instead of waiting out the start limit.
      final SchedLocalRun? early = await Future.any<SchedLocalRun?>(
        <Future<SchedLocalRun?>>[
          started.future.then<SchedLocalRun?>((_) => null),
          batch.done,
        ],
      ).timeout(const Duration(minutes: 2));
      if (early != null) {
        await err.close();
        fail(
          'child exited before testStart (${early.exitCode}): '
          '${early.infraError ?? early.lines.join("\n")}\n'
          '${File('${tmp.path}/err.log').readAsStringSync()}',
        );
      }
      final Stopwatch sw = Stopwatch()..start();
      await batch.cancel();
      final SchedLocalRun run = await batch.done.timeout(
        const Duration(seconds: 60),
      );
      await err.close();
      expect(run.cancelled, isTrue);
      expect(sw.elapsed, lessThan(const Duration(seconds: 60)));
    }, timeout: const Timeout(Duration(minutes: 4)));
  });
}
