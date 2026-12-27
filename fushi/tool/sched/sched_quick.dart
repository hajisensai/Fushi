// The small jobs of somebody writing code: a few minutes of tests or analyze
// that he waits for. They go before the merge gate, which goes before all
// other work (sched_policy.dart _JobState.rank), and may not starve it:
//  - A job is quick by what it is estimated to take when it is submitted, and
//    only as long as its checkout has not had [kSchedQuickMost] of quick work
//    in the last [kSchedQuickWindow]: many small jobs, or one big one in
//    pieces, are as good as one big one ([SchedQuickSources]). What a job
//    really took counts once it is over.
//  - What is started ahead of a waiting gate job takes at most
//    [kSchedQuickShare] of the slots' time ([schedQuickLeftMs]), of this
//    machine's and of the others' apart: some tests run only here.
// Nothing that runs is stopped for one.
import 'sched_model.dart' show SchedJobKind;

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
