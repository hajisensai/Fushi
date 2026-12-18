// Batch planning belongs to the pre-push command. The scheduler only needs
// the process-tree utilities from pre_push_selection.dart. Keep this module
// out of the daemon's source closure.
import 'dist_plan.dart' show scanSuiteRequirement;
import 'pre_push_selection.dart';
import 'test_file_shards.dart';

/// Default weight (ms) for a suite missing from `suite_timings.json`.
const int kDefaultAffectedSuiteWeightMs = 3000;

/// Deterministically selects shard [shard] of [files] (paths prefixed with
/// `fushi/`, or relative to `fushi/`) balanced by measured [timings] (keys
/// relative to `fushi/`, as in `suite_timings.json`).
List<String> shardAppTests(
  List<String> files,
  TestFileShard shard, {
  Map<String, int> timings = const <String, int>{},
}) {
  if (files.isEmpty) return <String>[];
  final Map<String, int> weights = <String, int>{
    for (final String path in files)
      path:
          timings[path.startsWith('fushi/')
              ? path.substring('fushi/'.length)
              : path] ??
          kDefaultAffectedSuiteWeightMs,
  };
  return selectTestFileShard(weights, shard);
}

/// Index quoted package references once per suite for both hub counting and
/// selection. Other keys keep the exact substring semantics of the selector.
/// No declaration parser here: a quoted reference in a comment also counts.
({Set<String> tests, Set<String> hubs}) indexedImpactTests({
  required Iterable<String> changed,
  required Map<String, String> testSources,
  required Set<String> importKeys,
  required int hubLimit,
}) {
  final Set<String> indexed = importKeys
      .where(
        (String k) =>
            k.startsWith('package:') && !k.contains("'") && !k.contains('"'),
      )
      .toSet();
  final Set<String> literal = importKeys.difference(indexed);
  final ({Set<String> kept, Set<String> hubs}) rest = splitHubImportKeys(
    literal,
    testSources,
    hubLimit: hubLimit,
  );
  final Set<String> tests = directImpactTests(
    changed: changed,
    testSources: testSources,
    importKeys: rest.kept,
  );
  if (indexed.isEmpty) return (tests: tests, hubs: rest.hubs);

  final Map<String, Set<String>> importers = <String, Set<String>>{};
  for (final MapEntry<String, String> suite in testSources.entries) {
    final String source = suite.value;
    int start = 0;
    while ((start = source.indexOf('package:', start)) != -1) {
      final int uri = start;
      start += 'package:'.length;
      if (uri == 0) continue;
      final String quote = source[uri - 1];
      if (quote != "'" && quote != '"') continue;
      final int end = source.indexOf(quote, start);
      if (end < 0) continue;
      final String key = source.substring(uri, end);
      if (indexed.contains(key)) {
        (importers[key] ??= <String>{}).add(suite.key);
      }
    }
  }
  final Set<String> hubs = <String>{};
  for (final String key in importKeys) {
    final Set<String> hits = importers[key] ?? const <String>{};
    if (rest.hubs.contains(key) || hits.length > hubLimit) {
      hubs.add(key);
    } else {
      tests.addAll(hits);
    }
  }
  return (tests: tests, hubs: hubs);
}

/// Linux runners can take a longer argv than cmd.exe. Keep the number
/// of invocations minimal but avoid a final process for just one suite.
/// Re-check the actual command length after balancing the file count.
List<List<String>> appTestBatches(
  List<String> files, {
  required bool linux,
  required int maxFiles,
}) {
  if (!linux) return chunkByCommandLength(files, maxFiles: maxFiles);
  const int maxChars = 96000;
  final List<List<String>> initial = chunkByCommandLength(
    files,
    maxFiles: maxFiles,
    maxChars: maxChars,
  );
  if (initial.length < 2) return initial;
  final List<List<String>> balanced = chunkByCommandLength(
    files,
    maxFiles: (files.length / initial.length).ceil(),
    maxChars: maxChars,
  );
  return balanced.length == initial.length ? balanced : initial;
}

/// Share a kernel on large Linux CI batches only. Estimate the break-even
/// from the full shards' 1.4 s per-file compile cost and ~80 s cold startup.
/// The lightweight engines share a UI thread, so run one suite at a time.
({int concurrency, List<String> args}) appTestExecution({
  required bool linux,
  required bool sharedKernel,
  required int concurrency,
  required int files,
}) {
  final bool shared = linux && sharedKernel && files * 1.4 >= 80;
  return (
    concurrency: shared ? 1 : concurrency,
    args: <String>[
      '--exclude-tags',
      'golden',
      if (shared) '--experimental-faster-testing',
    ],
  );
}

typedef AppTestRun = ({List<String> files, int concurrency, List<String> args});

/// Affected-test batches are dominated by whole-tree static/analyzer guards,
/// which retain heap across suites inside one `--experimental-faster-testing`
/// `flutter_tester` VM and OOM-kill Linux CI runners even with 0 or 1 tagged
/// `@Tags(['mem-heavy'])` suite (runs 50120517218, 50228467752, 50317333699).
/// On Linux CI (`appTestsOnly`), always use separate tester processes so the OS
/// reclaims each suite's heap on exit: run light suites at `concurrency <= 2`
/// and run `@Tags(['mem-heavy'])` (or missing-source) suites serially.
List<AppTestRun> planAppTestRuns(
  List<String> files, {
  required bool linux,
  required bool appTestsOnly,
  required int maxFiles,
  required int concurrency,
  required Map<String, String> testSources,
}) {
  final List<AppTestRun> runs = <AppTestRun>[];
  void add(List<String> targets, int jobs, {required bool share}) {
    if (targets.isEmpty) return;
    final execution = appTestExecution(
      linux: linux,
      sharedKernel: share,
      concurrency: jobs,
      files: targets.length,
    );
    runs.add((
      files: targets,
      concurrency: execution.concurrency,
      args: execution.args,
    ));
  }

  for (final batch in appTestBatches(files, linux: linux, maxFiles: maxFiles)) {
    if (linux && appTestsOnly) {
      final List<String> light = <String>[];
      final List<String> heavy = <String>[];
      for (final path in batch) {
        final String? source = testSources['fushi/$path'];
        final bool isolate =
            source == null || scanSuiteRequirement(source).memHeavy;
        (isolate ? heavy : light).add(path);
      }
      // Leave room for the frontend and untagged analyzer tests. Never raise
      // an explicitly lower concurrency or share a flutter_tester VM.
      add(light, concurrency > 2 ? 2 : concurrency, share: false);
      add(heavy, 1, share: false);
      continue;
    }
    add(batch, concurrency, share: appTestsOnly);
  }
  return runs;
}
