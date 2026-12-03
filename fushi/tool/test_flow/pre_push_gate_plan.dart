// Which local gates a pre-push run executes, and in which order: the one
// place that decides it. tool/pre_push_check.dart computes the set
// ([scheduledGates]) and hands [runGates] one function that runs a gate; it
// has no other way to start a step.
//
// Why (2026-11-29): the steps used to be closures inside main(), each behind
// its own `if (due.contains(...))`. The parity guard could only look for the
// gate's name in the source text, so deleting the one line that called the
// cheap gates left all eight of them unexecuted with every guard green. Now
// "which gates run" is data: every LocalGate has a lane, a way to run and a
// scheduling rule through exhaustive switches (a new gate does not compile
// until it has all three), and
// fushi/test/tools/pre_push_ci_gate_parity_guard_test.dart drives [runGates]
// with a recording runner and compares what ran with what was scheduled.
import 'heavy_budget.dart';
import 'pre_push_ci_gates.dart';

/// The three stretches of a run. The cheap gates (seconds, nothing compiled)
/// come first; the test and the analyze lane follow, one after the other or
/// side by side (`--parallel`).
enum GateLane { cheap, test, analyze }

/// How pre_push_check runs a gate.
enum GateRun {
  /// The command lines of the gate's CI steps, as written in the workflow.
  ciCommands,

  /// The one `flutter <verb> ...` line of the gate's CI step, under the
  /// heavy-run lease and judged by pre_push_check's own verdict rule.
  ciFlutterCommand,

  /// The CI step enumerates its targets in a shell loop; pre_push_check
  /// picks its own (the affected tests, the changed packages).
  ownTargets,

  /// It adds test files to another gate's selection and is not a step.
  inSelection,
}

/// The lane [gate] runs in.
GateLane laneOf(LocalGate gate) => switch (gate) {
  LocalGate.oldHistoryGuard ||
  LocalGate.shallowFetchGuard ||
  LocalGate.trackedSecretsGuard ||
  LocalGate.regexLedgerMonotonic ||
  LocalGate.rustFormat ||
  LocalGate.dartFormat ||
  LocalGate.claudeHookTests ||
  LocalGate.releasePolicy ||
  LocalGate.toolPythonTests ||
  LocalGate.leaderboardWorkerTests ||
  LocalGate.extensionMirror => GateLane.cheap,
  LocalGate.appTests ||
  LocalGate.ciConfigGuardTests ||
  LocalGate.packageTests ||
  LocalGate.goldenTests ||
  LocalGate.nativeQuickRustTests ||
  LocalGate.jsBehaviorTests ||
  LocalGate.extensionJsTests => GateLane.test,
  LocalGate.flutterAnalyze ||
  LocalGate.packageAnalyze ||
  LocalGate.fushiLintsGate ||
  LocalGate.standaloneAnalyze => GateLane.analyze,
};

/// How [gate] runs.
GateRun runOf(LocalGate gate) => switch (gate) {
  LocalGate.oldHistoryGuard ||
  LocalGate.shallowFetchGuard ||
  LocalGate.trackedSecretsGuard ||
  LocalGate.regexLedgerMonotonic ||
  LocalGate.rustFormat ||
  LocalGate.dartFormat ||
  LocalGate.claudeHookTests ||
  LocalGate.releasePolicy ||
  LocalGate.toolPythonTests ||
  LocalGate.leaderboardWorkerTests ||
  LocalGate.extensionMirror ||
  LocalGate.nativeQuickRustTests ||
  LocalGate.jsBehaviorTests ||
  LocalGate.extensionJsTests ||
  LocalGate.fushiLintsGate ||
  LocalGate.standaloneAnalyze => GateRun.ciCommands,
  LocalGate.goldenTests || LocalGate.flutterAnalyze => GateRun.ciFlutterCommand,
  LocalGate.appTests ||
  LocalGate.packageTests ||
  LocalGate.packageAnalyze => GateRun.ownTargets,
  LocalGate.ciConfigGuardTests => GateRun.inSelection,
};

/// Whether [gate] runs Flutter / Dart tests here that load the prebuilt
/// native libraries (native/<crate>/prebuilt/<host>/): pre_push_check makes
/// them match the source first (host_native_libs.dart). The quick Rust tests
/// build from source with cargo; the JS suites load nothing native.
bool loadsHostNativeLibs(LocalGate gate) => switch (gate) {
  LocalGate.appTests ||
  LocalGate.ciConfigGuardTests ||
  LocalGate.packageTests ||
  LocalGate.goldenTests => true,
  LocalGate.oldHistoryGuard ||
  LocalGate.shallowFetchGuard ||
  LocalGate.trackedSecretsGuard ||
  LocalGate.regexLedgerMonotonic ||
  LocalGate.rustFormat ||
  LocalGate.dartFormat ||
  LocalGate.claudeHookTests ||
  LocalGate.releasePolicy ||
  LocalGate.toolPythonTests ||
  LocalGate.leaderboardWorkerTests ||
  LocalGate.extensionMirror ||
  LocalGate.nativeQuickRustTests ||
  LocalGate.jsBehaviorTests ||
  LocalGate.extensionJsTests ||
  LocalGate.flutterAnalyze ||
  LocalGate.packageAnalyze ||
  LocalGate.fushiLintsGate ||
  LocalGate.standaloneAnalyze => false,
};

/// The CI-computed environment variables a [GateRun.ciCommands] gate
/// supplies itself (pre_push_ci_gates.dart ciStepNotReproducible).
Set<String> providedEnvOf(LocalGate gate) => switch (gate) {
  // The pull request's base commit: locally the merge base.
  LocalGate.fushiLintsGate => const <String>{'BASE_SHA'},
  // secret_guard.sh ci "$BASE_SHA": every commit since the merge base, so a
  // value committed and deleted again on the branch is caught before the push.
  LocalGate.trackedSecretsGuard => const <String>{'BASE_SHA'},
  // regex_ledger_monotonic.dart "$BASE_SHA": the tables against the merge base.
  LocalGate.regexLedgerMonotonic => const <String>{'BASE_SHA'},
  _ => const <String>{},
};

/// The heavy-run lease a [GateRun.ciCommands] gate's steps run under (and
/// with it the memory ceiling of that kind); null for a gate that needs
/// none. The other kinds of run take the lease of what they start.
HeavyKind? leaseKindOf(LocalGate gate) => switch (gate) {
  // It starts an analysis server per mounted package.
  LocalGate.fushiLintsGate => HeavyKind.analyze,
  // Without a raise it only reads the two tables; with one it resolves the
  // whole test tree twice (two versions of the criterion), as heavy as an
  // analyze.
  LocalGate.regexLedgerMonotonic => HeavyKind.analyze,
  // It runs `dart analyze` once per standalone package.
  LocalGate.standaloneAnalyze => HeavyKind.analyze,
  _ => null,
};

/// What pre_push_check's own selection found to do, for the gates that do
/// not follow a workflow's path filter.
class OwnSelection {
  const OwnSelection({
    required this.appTests,
    required this.packageTests,
    required this.packageAnalyze,
    required this.jsSuites,
    required this.analyze,
  });

  /// There are app test files to run.
  final bool appTests;

  /// There are changed packages with tests.
  final bool packageTests;

  /// There are changed packages CI analyzes separately.
  final bool packageAnalyze;

  /// JS / assets / the extension changed.
  final bool jsSuites;

  /// False under `--skip-analyze`: the whole analyze lane is left out.
  final bool analyze;
}

/// The gates a run executes: [due] (the gates whose workflow the change
/// starts) for the gates that follow a workflow, [own] for the rest.
Set<LocalGate> scheduledGates(
  Set<LocalGate> due,
  OwnSelection own,
) => <LocalGate>{
  for (final LocalGate gate in LocalGate.values)
    if (switch (gate) {
      LocalGate.oldHistoryGuard ||
      LocalGate.shallowFetchGuard ||
      LocalGate.trackedSecretsGuard ||
      LocalGate.regexLedgerMonotonic ||
      LocalGate.rustFormat ||
      LocalGate.dartFormat ||
      LocalGate.claudeHookTests ||
      LocalGate.releasePolicy ||
      LocalGate.toolPythonTests ||
      LocalGate.leaderboardWorkerTests ||
      LocalGate.extensionMirror ||
      LocalGate.goldenTests ||
      LocalGate.nativeQuickRustTests => due.contains(gate),
      LocalGate.appTests => own.appTests,
      // Its files are part of the app test selection.
      LocalGate.ciConfigGuardTests => false,
      LocalGate.packageTests => own.packageTests,
      LocalGate.jsBehaviorTests || LocalGate.extensionJsTests => own.jsSuites,
      LocalGate.flutterAnalyze => own.analyze,
      LocalGate.packageAnalyze => own.analyze && own.packageAnalyze,
      LocalGate.fushiLintsGate ||
      LocalGate.standaloneAnalyze => own.analyze && due.contains(gate),
    })
      gate,
};

/// Runs every gate of [scheduled] once through [run] and returns what they
/// returned: the cheap lane first, then the test and the analyze lane (side
/// by side with [parallel]); inside a lane in [LocalGate] order.
Future<List<R>> runGates<R>(
  Set<LocalGate> scheduled, {
  required bool parallel,
  required Future<List<R>> Function(LocalGate gate) run,
}) async {
  for (final LocalGate gate in scheduled) {
    if (runOf(gate) == GateRun.inSelection) {
      throw ArgumentError('$gate is not a step: it cannot be scheduled');
    }
  }
  Future<List<R>> lane(GateLane lane) async => <R>[
    for (final LocalGate gate in LocalGate.values)
      if (laneOf(gate) == lane && scheduled.contains(gate)) ...await run(gate),
  ];
  final List<R> out = await lane(GateLane.cheap);
  if (parallel) {
    final List<List<R>> lanes = await Future.wait(<Future<List<R>>>[
      lane(GateLane.test),
      lane(GateLane.analyze),
    ]);
    return out
      ..addAll(lanes[0])
      ..addAll(lanes[1]);
  }
  return out
    ..addAll(await lane(GateLane.test))
    ..addAll(await lane(GateLane.analyze));
}
