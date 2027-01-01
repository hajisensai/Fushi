/// File-level sharding for the CI unit-test matrix.
///
/// `flutter test --total-shards/--shard-index` is forwarded to package:test,
/// which splits the tests *inside* every suite (`test_core` `_shardSuite`):
/// each shard still compiles and loads all ~3.4k suites, and compile + load is
/// the bulk of a full run. Sharding by file makes every shard compile only its
/// own suites, which is what actually cuts wall time.
library;

import 'dart:math' as math;

/// A parsed `--file-shard=<index>/<total>` value.
class TestFileShard {
  const TestFileShard(this.index, this.total);

  final int index;
  final int total;

  /// Parses `<index>/<total>` (0-based index). Returns null when malformed or
  /// out of range, so the caller can reject it with a usage error.
  static TestFileShard? tryParse(String raw) {
    final List<String> parts = raw.split('/');
    if (parts.length != 2) return null;
    final int? index = int.tryParse(parts[0]);
    final int? total = int.tryParse(parts[1]);
    if (index == null || total == null) return null;
    if (total < 1 || index < 0 || index >= total) return null;
    return TestFileShard(index, total);
  }
}

/// Deterministically partitions [fileWeights] (test file path → weight in
/// milliseconds, see `suiteShardWeights`) into [total] shards; each shard's
/// paths sorted.
///
/// Longest-processing-time greedy: heaviest file first (ties → path order),
/// each onto the currently lightest shard (ties → lower shard index). Every
/// file lands in exactly one shard, and anyone computing it from the same
/// weights gets the same partition -- every CI shard and a local run fed the
/// same timing table (`dart tool/test_file_shard.dart`) -- so the union of all
/// shards is the whole suite with no overlap.
List<List<String>> partitionTestFiles(Map<String, int> fileWeights, int total) {
  if (total < 1) throw ArgumentError.value(total, 'total');
  return _lptAssign(fileWeights, List<int>.filled(total, fileWeights.length));
}

/// The sorted paths of shard [shard.index] of [partitionTestFiles].
List<String> selectTestFileShard(
  Map<String, int> fileWeights,
  TestFileShard shard,
) => partitionTestFiles(fileWeights, shard.total)[shard.index];

/// What a suite keeps busy beside its own tester, and so which suites it shares
/// a batch with.
enum SuiteLoad {
  /// Nothing.
  tester,

  /// Processes it waits for: the tester is idle while they run.
  processes,

  /// A browser, which answers by the clock: page timers, frames, a real click.
  browser;

  /// The places of how many testers a batch of these takes, so that while it
  /// runs no more cores are asked for than there are.
  ///
  /// Measured on four cores (2027-01-01): a tester keeps 1.0 to 1.3 of them
  /// busy, and the 68 browser suites with their browsers 0.6 on average, but 1.3
  /// for one time in ten, and all through the longest (one page script that
  /// computes). Beside three testers that is 5 cores; beside two it is 4.
  int get testers => this == browser ? 2 : 1;
}

/// A batch of a shard and the load of its suites.
typedef ShardBatch = ({List<String> files, SuiteLoad load});

/// Keep process launches out of a large shared flutter_tester on Linux.
/// Forking a large VM repeatedly is expensive even for a short-lived git
/// child. Partition *within* a shard so unit-status digests and local
/// ownership stay identical. Each group retains the normal size cap and
/// time balancing. Never add a second startup to a single-batch run.
///
/// [testers]: how many batches run at a time. No batch is then predicted to
/// take more than half of what each of them has to do, a single suite aside:
/// the process batch alone was 10 of a shard's 28 suite-minutes, and the other
/// testers were through long before it. The browser suites have batches of
/// their own, which run first ([SuiteLoad.testers]), on every platform.
///
/// In the order they start in: those that take several testers first, so that
/// the places they need are free together; then the longest first, so that they
/// end close together.
List<ShardBatch> planShardBatches(
  List<String> files,
  Map<String, int> weights,
  int maxPerBatch, {
  required bool sharedLinuxVm,
  required SuiteLoad Function(String path) loadOf,
  int testers = 1,
}) {
  int msOf(List<String> of) =>
      of.fold<int>(0, (int ms, String f) => ms + weights[f]!);
  final int? mostMs = testers > 1 ? msOf(files) ~/ (2 * testers) : null;
  final Map<SuiteLoad, List<String>> byLoad = <SuiteLoad, List<String>>{};
  if (testers == 1 && (!sharedLinuxVm || files.length <= maxPerBatch)) {
    byLoad[SuiteLoad.tester] = files;
  } else {
    for (final String path in files) {
      final SuiteLoad load = switch (loadOf(path)) {
        SuiteLoad.browser when testers > 1 => SuiteLoad.browser,
        SuiteLoad.tester => SuiteLoad.tester,
        _ => sharedLinuxVm ? SuiteLoad.processes : SuiteLoad.tester,
      };
      (byLoad[load] ??= <String>[]).add(path);
    }
  }
  final List<ShardBatch> batches = <ShardBatch>[
    for (final SuiteLoad load in byLoad.keys)
      for (final List<String> batch in splitIntoBatches(
        byLoad[load]!,
        weights,
        maxPerBatch,
        mostMs: mostMs,
      ))
        (files: batch, load: load),
  ];
  return batches..sort((ShardBatch a, ShardBatch b) {
    final int byTesters = b.load.testers.compareTo(a.load.testers);
    if (byTesters != 0) return byTesters;
    final int byTime = msOf(b.files).compareTo(msOf(a.files));
    return byTime != 0 ? byTime : a.files.first.compareTo(b.files.first);
  });
}

/// Splits one shard's [files] into the fewest batches of at most
/// [maxPerBatch] files (sizes differing by at most one), balanced by
/// [weights] (every file of [files] must have one) with the same greedy as
/// [partitionTestFiles]; each batch's paths sorted.
///
/// A batch is one `flutter test --experimental-faster-testing` process (one
/// compile, one flutter_tester): a native crash takes down only its batch, and
/// whatever a suite leaks (an open timer, socket, isolate) is freed when the
/// batch's process exits instead of living to the end of the shard. Cutting
/// the batches in path order put the heavy `test/srs` and `test/tools` suites
/// into the last batches (CI 2026-12-08: 5.5 min for the first batches, 13 min
/// for the last ones, with every suite as fast as its table time -- nothing
/// accumulated in the process); weight-balanced batches each take about a
/// fifth of the shard, so a batch that is much slower than its prediction
/// points at the batch itself.
///
/// [mostMs]: as many more batches as it takes for their mean to be no more, and
/// of whatever number of files up to [maxPerBatch]: one with the longest suite
/// of all would else be filled up with as many others as the rest have.
List<List<String>> splitIntoBatches(
  List<String> files,
  Map<String, int> weights,
  int maxPerBatch, {
  int? mostMs,
}) {
  if (maxPerBatch < 1) throw ArgumentError.value(maxPerBatch, 'maxPerBatch');
  if (files.isEmpty) return <List<String>>[];
  final int bySize = (files.length + maxPerBatch - 1) ~/ maxPerBatch;
  final int byTime = mostMs == null || mostMs < 1
      ? 1
      : (files.fold<int>(0, (int ms, String f) => ms + weights[f]!) / mostMs)
            .ceil()
            .clamp(1, files.length);
  final int count = math.max(bySize, byTime);
  final int base = files.length ~/ count;
  final int larger = files.length % count;
  return _lptAssign(
    <String, int>{for (final String f in files) f: weights[f]!},
    mostMs == null
        ? <int>[for (int i = 0; i < count; i++) base + (i < larger ? 1 : 0)]
        : List<int>.filled(count, maxPerBatch),
  );
}

/// Longest-processing-time greedy over [weights] into `capacities.length`
/// bins, bin `i` taking at most `capacities[i]` files: heaviest first (ties →
/// path order), each onto the lightest bin with room left (ties → lower
/// index). The capacities must add up to at least the number of files.
List<List<String>> _lptAssign(Map<String, int> weights, List<int> capacities) {
  final List<MapEntry<String, int>> entries = weights.entries.toList()
    ..sort((MapEntry<String, int> a, MapEntry<String, int> b) {
      final int byWeight = b.value.compareTo(a.value);
      return byWeight != 0 ? byWeight : a.key.compareTo(b.key);
    });
  final int bins = capacities.length;
  final List<int> loads = List<int>.filled(bins, 0);
  final List<List<String>> out = <List<String>>[
    for (int i = 0; i < bins; i++) <String>[],
  ];
  for (final MapEntry<String, int> entry in entries) {
    int target = -1;
    for (int i = 0; i < bins; i++) {
      if (out[i].length >= capacities[i]) continue;
      if (target < 0 || loads[i] < loads[target]) target = i;
    }
    if (target < 0) throw StateError('bin capacities hold too few files');
    loads[target] += entry.value;
    out[target].add(entry.key);
  }
  for (final List<String> bin in out) {
    bin.sort();
  }
  return out;
}
