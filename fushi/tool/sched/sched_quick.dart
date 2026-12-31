// The small jobs of somebody writing code: a few minutes of tests or analyze
// that he waits for. They go before the merge gate, which goes before all
// other work (sched_policy.dart _JobState.rank), and may not starve it:
//  - A job is quick by what it is estimated to take when it is submitted --
//    its weights at the speed that machines were measured at ([SchedPaces]) --
//    and only as long as its checkout has not had [kSchedQuickMost] of quick work
//    in the last [kSchedQuickWindow]: many small jobs, or one big one in
//    pieces, are as good as one big one ([SchedQuickSources]). What a job
//    really took counts once it is over.
//  - What is started ahead of a waiting gate job takes at most
//    [kSchedQuickShare] of the slots' time ([schedQuickLeftMs]), of this
//    machine's and of the others' apart: some tests run only here.
// Nothing that runs is stopped for one.
import 'sched_model.dart' show SchedJobKind, schedMeasuredAs;

/// What the tests of one batch took, and what they weighed.
typedef SchedPace = ({int tookMs, int weightMs});

/// How many of its last batches a machine's pace is taken from.
const int kSchedPaceSamples = 9;

/// How long a job's weights take: what the last batches of each machine (a
/// cloud machine: of its provider) took for theirs, the middle one of them.
///
/// Weights only have the right proportions (dist_plan.dart
/// kDistSuiteOverheadMs); next to a time they mean nothing. 2026-12-31: with
/// what each suite costs put at 4 s rather than 1.5 s, 75 small ones weighed
/// 307 s and were no small job any more, though they take a third of that
/// (BUG-6969).
///
/// Not SchedNode.speed: that one follows how busy a machine is right now, and
/// is forgotten when it has rested.
class SchedPaces {
  final Map<(String, String), List<double>> _of =
      <(String, String), List<double>>{};

  void add(String node, String kind, SchedPace p) {
    if (p.tookMs <= 0 || p.weightMs <= 0) return;
    final List<double> all = _of[(schedMeasuredAs(node), kind)] ??= <double>[];
    all.add(p.tookMs / p.weightMs);
    if (all.length > kSchedPaceSamples) all.removeAt(0);
  }

  /// Milliseconds for each of weight on [node]; null when never measured.
  double? on(String node, SchedJobKind kind) {
    final List<double>? all = _of[(schedMeasuredAs(node), kind.name)];
    if (all == null) return null;
    return (List<double>.of(all)..sort())[all.length ~/ 2];
  }

  /// What work of [weightMs] takes on the fastest of [nodes], those that were
  /// measured; [weightMs] itself where none was.
  int estimateMs(int weightMs, Iterable<String> nodes, SchedJobKind kind) {
    double? best;
    for (final String n in nodes) {
      final double? p = on(n, kind);
      if (p != null && (best == null || p < best)) best = p;
    }
    return (weightMs * (best ?? 1)).round();
  }
}

/// The most a quick job is estimated to take, all of it on one slot.
const Duration kSchedQuickMost = Duration(minutes: 5);
const Duration kSchedQuickWindow = Duration(minutes: 10);
const double kSchedQuickShare = 0.1;

/// Only what somebody runs again and again as he writes code.
bool schedKindQuick(SchedJobKind kind) => switch (kind) {
  SchedJobKind.test || SchedJobKind.analyze => true,
  SchedJobKind.itest ||
  SchedJobKind.build ||
  SchedJobKind.native ||
  SchedJobKind.guest ||
  SchedJobKind.other => false,
};

/// One quick job's claim on what its checkout may have.
class SchedQuickClaim {
  SchedQuickClaim({required this.atUs, required this.ms});
  final int atUs;

  /// Estimated, and once it is over what it took.
  int ms;
}

/// How much quick work each checkout submitted lately.
class SchedQuickSources {
  SchedQuickSources({
    this.most = kSchedQuickMost,
    this.window = kSchedQuickWindow,
  });

  final Duration most;
  final Duration window;
  final Map<String, List<SchedQuickClaim>> _had =
      <String, List<SchedQuickClaim>>{};

  /// The claim of work of [source] estimated at [ms] and submitted at
  /// [nowUs], which counts against what [source] submits next; null when it
  /// is not quick.
  SchedQuickClaim? take(String source, int ms, {required int nowUs}) {
    for (final List<SchedQuickClaim> had in _had.values) {
      had.removeWhere(
        (SchedQuickClaim c) => nowUs - c.atUs >= window.inMicroseconds,
      );
    }
    _had.removeWhere((String _, List<SchedQuickClaim> had) => had.isEmpty);
    final int had = (_had[source] ?? const <SchedQuickClaim>[]).fold<int>(
      0,
      (int sum, SchedQuickClaim c) => sum + c.ms,
    );
    if (had + ms > most.inMilliseconds) return null;
    final SchedQuickClaim claim = SchedQuickClaim(atUs: nowUs, ms: ms);
    (_had[source] ??= <SchedQuickClaim>[]).add(claim);
    return claim;
  }
}

/// What quick jobs may still take of [slots] slots ahead of the gate at
/// [nowUs], their batches of [ahead] having done so: ended (or expected to
/// end, once later than now) at `endUs`.
int schedQuickLeftMs(
  Iterable<({int startUs, int endUs})> ahead, {
  required int slots,
  required int nowUs,
  double share = kSchedQuickShare,
  Duration window = kSchedQuickWindow,
}) {
  int usedUs = 0;
  for (final ({int startUs, int endUs}) t in ahead) {
    final int from = nowUs - window.inMicroseconds;
    if (t.endUs > from) {
      usedUs += t.endUs - (t.startUs > from ? t.startUs : from);
    }
  }
  return (window.inMilliseconds * slots * share).round() - usedUs ~/ 1000;
}
