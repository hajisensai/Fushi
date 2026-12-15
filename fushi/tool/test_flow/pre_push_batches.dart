// Batch planning belongs to the pre-push command. The scheduler only needs
// the process-tree utilities from pre_push_selection.dart. Keep this module
// out of the daemon's source closure.
import 'pre_push_selection.dart';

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
