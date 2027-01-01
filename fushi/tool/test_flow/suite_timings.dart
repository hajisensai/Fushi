/// Measured per-suite run time, used to balance the CI file shards and the
/// batches inside a shard.
///
/// Byte size is a poor cost proxy: one suite that drives a real headless Chrome
/// or scans the whole repository costs as much as hundreds of small unit suites
/// of the same size, so the byte-balanced shards ended up 33–42 minutes apart
/// (CI 2026-10-20). The table maps every suite to its measured milliseconds,
/// taken from the `flutter test --reporter json` event logs of the CI shards.
///
/// Where the table comes from (it must never go stale, see main.yml `plan`):
/// * every full run on develop (release.yml `suite-timings` job) merges this
///   run's event logs into the table it was partitioned with and uploads the
///   result as the `suite-timings` artifact;
/// * the next full run picks the newest such artifact once (main.yml `plan`,
///   release.yml `suite-timings-pick`) and every shard downloads that one
///   artifact by id, so all shards compute the identical partition;
/// * the checked-in [kSuiteTimingsPath] is the fallback when no artifact can be
///   found, refreshed by hand with `dart tool/update_suite_timings.dart`.
// tests-for-changes: fushi/test/**
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'dist_plan.dart' show distSuiteExcludedWhole;
import 'test_file_shards.dart';
import 'unit_status.dart' show kUnitExcludeTags;

/// The checked-in timing table, relative to `fushi/`.
const String kSuiteTimingsPath = 'tool/test_flow/suite_timings.json';

/// Per-suite fixed cost (compile + isolate spin-up), in the same unit as the
/// byte-size weight, so a shard of many tiny suites is not under-counted.
const int kPerSuiteByteWeight = 4096;

/// Timings are stored in steps of this many milliseconds, so a refresh does not
/// rewrite every line for jitter.
const int kSuiteTimingResolutionMs = 100;

/// Reads `{"suites": {"test/a_test.dart": 1200, ...}}`; missing file → empty.
Map<String, int> readSuiteTimings(File file) {
  if (!file.existsSync()) return <String, int>{};
  final Object? decoded = jsonDecode(file.readAsStringSync());
  final Object? suites = decoded is Map<String, Object?>
      ? decoded['suites']
      : null;
  if (suites is! Map<String, Object?>) {
    throw FormatException('${file.path}: expected {"suites": {path: ms}}');
  }
  return <String, int>{
    for (final MapEntry<String, Object?> e in suites.entries)
      if (e.value is int) e.key: e.value! as int,
  };
}

/// Green runs of a suite its time is the median of. A runner can be slow for
/// one of them, or have one suite beside another that takes the processor:
/// 2026-12-31 the same suite took 137 to 696 s in nine runs.
const int kSuiteTimingRuns = 3;

/// The key of the last [kSuiteTimingRuns] green times, beside `suites`.
const String _kGreenKey = 'green';

/// The last green times of every suite, oldest first. Not in it: a suite whose
/// time in `suites` is of a red run, or of a table written before green ones
/// were told apart (2027-01-01). Nobody can say of those that they are right,
/// so the first green run replaces them.
Map<String, List<int>> readGreenTimings(File file) {
  if (!file.existsSync()) return <String, List<int>>{};
  final Object? decoded = jsonDecode(file.readAsStringSync());
  final Object? runs = decoded is Map ? decoded[_kGreenKey] : null;
  if (runs is! Map<String, Object?>) return <String, List<int>>{};
  return <String, List<int>>{
    for (final MapEntry<String, Object?> e in runs.entries)
      if (e.value case final List<Object?> times
          when times.isNotEmpty && times.every((Object? t) => t is int))
        e.key: times.cast<int>().toList(),
  };
}

/// [timings] and [greenTimings] with the suites measured now: [durations], of
/// which those in [green] count. One with a failed test, or that was cut off,
/// is only the time of a suite nothing is known of, until its first green run:
/// a test that hangs until its time limit made one suite weigh 41 minutes,
/// which then had a shard for itself in which it took one (2026-12-31).
void addSuiteTimings(
  Map<String, int> timings,
  Map<String, List<int>> greenTimings,
  Map<String, int> durations, {
  required Set<String> green,
}) {
  for (final MapEntry<String, int> e in durations.entries) {
    final int ms = roundSuiteTiming(e.value);
    if (!green.contains(e.key)) {
      timings.putIfAbsent(e.key, () => ms);
      continue;
    }
    final List<int> now = <int>[...?greenTimings[e.key], ms];
    final List<int> last = greenTimings[e.key] = now.sublist(
      math.max(0, now.length - kSuiteTimingRuns),
    );
    timings[e.key] = medianSuiteTiming(last);
  }
}

/// The table's time of a suite: the median of its last [times], the greater
/// one of two.
int medianSuiteTiming(List<int> times) =>
    (times.toList()..sort())[times.length ~/ 2];

/// The suites of one event stream that ran to their end with no test failed,
/// read like [suiteDurationsFromEvents]. To its end: the run says that it is
/// done, or as many tests are as the suite has. Of a process that crashed the
/// suites it was in are short, and all they had done was green.
Set<String> greenSuitesFromEvents(
  Iterable<Map<String, Object?>> events,
  Set<String> knownSuites,
) {
  final Map<int, String?> suites = <int, String?>{};
  final Map<int, int> tests = <int, int>{};
  final Map<int, int> expected = <int, int>{};
  final Map<int, int> completed = <int, int>{};
  final Set<String> green = <String>{};
  final Set<String> red = <String>{};
  bool ended = false;
  void closeRun() {
    for (final MapEntry<int, int> e in completed.entries) {
      final String? suite = suites[e.key];
      if (suite != null && (ended || e.value == expected[e.key])) {
        green.add(suite);
      }
    }
    suites.clear();
    tests.clear();
    expected.clear();
    completed.clear();
    ended = false;
  }

  for (final Map<String, Object?> event in events) {
    switch (event) {
      case {'type': 'start'}:
        closeRun();
      case {
        'type': 'suite',
        'suite': {'id': final int id, 'path': final String path},
      }:
        suites[id] = matchKnownSuite(path, knownSuites);
      case {
        'type': 'group',
        'group': {
          'suiteID': final int suite,
          'parentID': null,
          'testCount': final int count,
        },
      }:
        expected[suite] = count;
      case {
        'type': 'testStart',
        'test': {'id': final int id, 'suiteID': final int suite},
      }:
        tests[id] = suite;
      case {'type': 'testDone', 'testID': final int id}:
        final int? suite = tests[id];
        if (suite == null) continue;
        // Hidden: loading, setUpAll and tearDownAll, which no count has.
        completed[suite] =
            (completed[suite] ?? 0) + (event['hidden'] == true ? 0 : 1);
        final String? path = suites[suite];
        if (event['result'] != 'success' && path != null) red.add(path);
      case {'type': 'done', 'success': bool _}:
        ended = true;
    }
  }
  closeRun();
  return green.difference(red);
}

/// The key of the tests the hosted shards skip, beside `suites`.
const String _kHostedSkipsKey = 'skipped';

/// The tests GitHub's own shards skipped when they last ran each suite, by
/// suite path: what a unit run elsewhere may skip too (cloud_credit.dart).
/// Null when [file] does not say, as before a full run on develop wrote it.
Map<String, Set<String>>? readHostedSkips(File file) {
  if (!file.existsSync()) return null;
  final Object? decoded = jsonDecode(file.readAsStringSync());
  final Object? skipped = decoded is Map ? decoded[_kHostedSkipsKey] : null;
  if (skipped is! Map<String, Object?>) return null;
  return <String, Set<String>>{
    for (final MapEntry<String, Object?> e in skipped.entries)
      if (e.value case final List<Object?> names)
        e.key: <String>{for (final Object? n in names) '$n'},
  };
}

/// The skipped tests of every suite that ran in one `flutter test --reporter
/// json` event stream (empty: it skipped none), read like
/// [suiteDurationsFromEvents].
Map<String, Set<String>> suiteSkipsFromEvents(
  Iterable<Map<String, Object?>> events,
  Set<String> knownSuites,
) {
  final Map<int, String?> suites = <int, String?>{};
  final Map<int, ({String? suite, String name})> tests =
      <int, ({String? suite, String name})>{};
  final Map<String, Set<String>> skips = <String, Set<String>>{};
  for (final Map<String, Object?> event in events) {
    switch (event) {
      case {'type': 'start'}:
        suites.clear();
        tests.clear();
      case {
        'type': 'suite',
        'suite': {'id': final int id, 'path': final String path},
      }:
        suites[id] = matchKnownSuite(path, knownSuites);
      case {
        'type': 'testStart',
        'test': {
          'id': final int id,
          'suiteID': final int suite,
          'name': final String name,
        },
      }:
        tests[id] = (suite: suites[suite], name: name);
      case {'type': 'testDone', 'testID': final int id}:
        final ({String? suite, String name})? t = tests[id];
        final String? suite = t?.suite;
        if (suite == null) continue;
        final Set<String> of = skips.putIfAbsent(suite, () => <String>{});
        if (event['skipped'] == true && event['hidden'] != true) {
          of.add(t!.name);
        }
    }
  }
  return skips;
}

/// Writes [timings] sorted by path, one suite per line (diff-friendly);
/// [hostedSkips] ([readHostedSkips]) likewise, the suites that skip something,
/// and [greenTimings] ([readGreenTimings]).
void writeSuiteTimings(
  File file,
  Map<String, int> timings, {
  Map<String, Set<String>>? hostedSkips,
  Map<String, List<int>> greenTimings = const <String, List<int>>{},
}) {
  final List<String> paths = timings.keys.toList()..sort();
  final StringBuffer out = StringBuffer('{\n  "suites": {\n');
  for (int i = 0; i < paths.length; i++) {
    final String comma = i == paths.length - 1 ? '' : ',';
    out.writeln('    ${jsonEncode(paths[i])}: ${timings[paths[i]]}$comma');
  }
  out.write('  }');
  void section(String key, Map<String, List<Object>> of) {
    final List<String> keys = of.keys.toList()..sort();
    out.write(',\n  "$key": {');
    for (int i = 0; i < keys.length; i++) {
      out.write(
        '${i == 0 ? '' : ','}\n    ${jsonEncode(keys[i])}: '
        '${jsonEncode(of[keys[i]])}',
      );
    }
    out.write('\n  }');
  }

  if (hostedSkips != null) {
    section(_kHostedSkipsKey, <String, List<Object>>{
      for (final MapEntry<String, Set<String>> e in hostedSkips.entries)
        if (e.value.isNotEmpty) e.key: e.value.toList()..sort(),
    });
  }
  if (greenTimings.isNotEmpty) section(_kGreenKey, greenTimings);
  out.write('\n}\n');
  file.writeAsStringSync(out.toString());
}

/// Wall time of every suite in one `flutter test --reporter json` event stream:
/// first `testStart` (the hidden "loading" test included) to last `testDone`.
///
/// Suite paths in the events can be relative (`test/a_test.dart`) or absolute
/// (`/home/runner/.../fushi/test/a_test.dart`, faster-testing on Windows also
/// prefixes `/`); they are mapped onto [knownSuites] (paths relative to `fushi/`)
/// by suffix, and suites that match none are dropped.
///
/// The stream may hold several runs back to back (a batched shard, see
/// `splitIntoBatches`); test and suite IDs restart at every run's `start`
/// event, so they are only resolved within one run.
Map<String, int> suiteDurationsFromEvents(
  Iterable<Map<String, Object?>> events,
  Set<String> knownSuites,
) {
  final Map<int, String> suitePaths = <int, String>{};
  final Map<int, int> testSuite = <int, int>{};
  final Map<int, int> start = <int, int>{};
  final Map<int, int> end = <int, int>{};
  final Map<String, int> durations = <String, int>{};
  void closeRun() {
    for (final MapEntry<int, String> e in suitePaths.entries) {
      if (start[e.key] != null && end[e.key] != null) {
        durations[e.value] = end[e.key]! - start[e.key]!;
      }
    }
    suitePaths.clear();
    testSuite.clear();
    start.clear();
    end.clear();
  }

  for (final Map<String, Object?> event in events) {
    final Object? time = event['time'];
    switch (event['type']) {
      case 'start':
        closeRun();
      case 'suite':
        final Object? suite = event['suite'];
        if (suite is Map<String, Object?> &&
            suite['id'] is int &&
            suite['path'] is String) {
          final String? path = matchKnownSuite(
            suite['path']! as String,
            knownSuites,
          );
          if (path != null) suitePaths[suite['id']! as int] = path;
        }
      case 'testStart':
        final Object? test = event['test'];
        if (test is Map<String, Object?> &&
            test['id'] is int &&
            test['suiteID'] is int &&
            time is int) {
          final int suiteId = test['suiteID']! as int;
          testSuite[test['id']! as int] = suiteId;
          final int? first = start[suiteId];
          if (first == null || time < first) start[suiteId] = time;
        }
      case 'testDone':
        final int? suiteId = testSuite[event['testID']];
        if (suiteId != null && time is int) {
          final int? last = end[suiteId];
          if (last == null || time > last) end[suiteId] = time;
        }
    }
  }
  closeRun();
  return durations;
}

/// Maps an event's suite path (relative, absolute, or `/`-prefixed) onto
/// [knownSuites] (paths relative to `fushi/`) by suffix, cut at a `/` (so
/// `integration_test/a_test.dart` is not read as `test/a_test.dart`); null
/// when none match.
String? matchKnownSuite(String rawPath, Set<String> knownSuites) {
  final String path = rawPath.replaceAll(r'\', '/');
  if (knownSuites.contains(path)) return path;
  for (int i = path.indexOf('/'); i >= 0; i = path.indexOf('/', i + 1)) {
    final String candidate = path.substring(i + 1);
    if (knownSuites.contains(candidate)) return candidate;
  }
  return null;
}

/// Rounds a measured duration to the stored resolution (never below one step,
/// so a measured suite always outweighs nothing).
int roundSuiteTiming(int ms) {
  final int steps = (ms / kSuiteTimingResolutionMs).round();
  return (steps < 1 ? 1 : steps) * kSuiteTimingResolutionMs;
}

/// Measured suites of one group needed before their mean estimates the
/// group's unmeasured suites; below it the mean over all measured suites is
/// used.
const int kMinSuitesPerEstimateGroup = 5;

/// The group an unmeasured suite is estimated from: its top-level directory
/// under `test/` (`test/tools`, `test/srs`, ...), `test` for suites directly
/// in it.
String suiteEstimateGroup(String path) {
  final List<String> parts = path.split('/');
  return parts.length > 2 ? '${parts[0]}/${parts[1]}' : parts.first;
}

/// Shard weights in milliseconds for every suite in [fileBytes] (path → byte
/// size): its measured time where [timings] has the suite, otherwise the
/// **mean** measured time of the suites in its [suiteEstimateGroup] (the mean
/// over every measured suite when the group has fewer than
/// [kMinSuitesPerEstimateGroup]). Only without any timing at all does it
/// degrade to the byte-size proxy (`bytes + kPerSuiteByteWeight`).
///
/// Why the mean and not a median rate: suite times are heavy-tailed (in the
/// CI logs of 2026-12-08, `test/build` guards have a median of 0.1 s and a
/// mean of 5.2 s; a handful of repository-scanning guards take 1.5–7 min).
/// A shard's cost is a *sum*, and the median of a skewed distribution
/// underestimates a sum by the tail. Measured on that run: the global median
/// ms-per-byte estimate put the 2280 suites the old table lacked at 7.3 min
/// against 81.5 min actual (13.2 vs 71.9 min on a random half split of the
/// fresh table); the per-directory mean gives 31.0 (83.7 on the split, so it
/// errs high rather than 10x low). No estimate can single out which new suite
/// is the 3-minute guard; the CI timing artifact measures it on the next run.
///
/// Group means are taken over the whole [timings] table, not only the suites
/// in [fileBytes], so a subset (a local run of some directories) is weighed
/// as in the full partition. The result does not depend on byte sizes once
/// [timings] has an entry, so checkouts with different line endings (CRLF on
/// Windows) compute the same weights.
Map<String, int> suiteShardWeights(
  Map<String, int> fileBytes,
  Map<String, int> timings,
) {
  if (timings.isEmpty) {
    return <String, int>{
      for (final MapEntry<String, int> e in fileBytes.entries)
        e.key: e.value + kPerSuiteByteWeight,
    };
  }
  final Map<String, ({int sum, int count})> groups =
      <String, ({int sum, int count})>{};
  int sum = 0;
  for (final MapEntry<String, int> e in timings.entries) {
    final String group = suiteEstimateGroup(e.key);
    final ({int sum, int count}) g = groups[group] ?? (sum: 0, count: 0);
    groups[group] = (sum: g.sum + e.value, count: g.count + 1);
    sum += e.value;
  }
  final int overall = (sum / timings.length).round();
  int estimate(String path) {
    final ({int sum, int count})? g = groups[suiteEstimateGroup(path)];
    if (g == null || g.count < kMinSuitesPerEstimateGroup) return overall;
    return (g.sum / g.count).round();
  }

  return <String, int>{
    for (final String path in fileBytes.keys)
      path: timings[path] ?? estimate(path),
  };
}

/// Weights in milliseconds for the suites of another package ([fileBytes]):
/// the mean over the app's [timings] for each. None of them is measured, and
/// their paths say nothing about the app's suites of the same name; but the
/// estimate is on the scale of the app's weights, so that the two add up and
/// compare. File sizes are not: 2026-12-25 a package's 16 small suites
/// weighed 180 "seconds", ran 5, and made their machine look 25 times as
/// fast as it is (BUG-6502). On the same machine a package's suites take
/// 1.1 to 1.6 s of wall time each, the app's 1.4 (tasks.jsonl of that week).
Map<String, int> packageSuiteWeights(
  Map<String, int> fileBytes,
  Map<String, int> timings,
) {
  if (timings.isEmpty) return suiteShardWeights(fileBytes, timings);
  final int sum = timings.values.fold<int>(0, (int s, int ms) => s + ms);
  final int mean = (sum / timings.length).round();
  return <String, int>{for (final String path in fileBytes.keys) path: mean};
}

/// Every `*_test.dart` under `test/` of the app package (run from `fushi/`)
/// → its byte size, keyed by the path relative to the package with `/`
/// separators (`test/a/b_test.dart`).
Map<String, int> listTestSuiteBytes() {
  final Directory test = Directory('test');
  final String prefix = '${test.path}${Platform.pathSeparator}';
  return <String, int>{
    for (final FileSystemEntity e in test.listSync(
      recursive: true,
      followLinks: false,
    ))
      if (e is File && e.path.endsWith('_test.dart'))
        'test/${e.path.substring(prefix.length).replaceAll(r'\', '/')}': e
            .lengthSync(),
  };
}

/// The file partition of the app's suites into [total] shards, as every CI
/// shard (`flutter_test_failures.dart --file-shard`) and a local run (`dart
/// tool/test_file_shard.dart`) computes it from `fushi/`: the suites on disk
/// under `test/`, weighed by [suiteShardWeights] with the table at
/// [timingsPath] (default: the checked-in [kSuiteTimingsPath]).
TestFilePartition appTestFilePartition({
  required int total,
  String? timingsPath,
}) {
  // Every shard runs with `--exclude-tags $kUnitExcludeTags` (main.yml,
  // local_gate.dart): a suite that leaves nothing to run is in no unit, or a
  // unit could never have every suite of it pass.
  final Map<String, int> bytes = <String, int>{
    for (final MapEntry<String, int> e in listTestSuiteBytes().entries)
      if (!distSuiteExcludedWhole(
        File(e.key).readAsStringSync(),
        const <String>{kUnitExcludeTags},
      ))
        e.key: e.value,
  };
  final Map<String, int> timings = readSuiteTimings(
    File(timingsPath ?? kSuiteTimingsPath),
  );
  final Map<String, int> weights = suiteShardWeights(bytes, timings);
  return TestFilePartition(
    shards: partitionTestFiles(weights, total),
    weights: weights,
    measured: bytes.keys.where(timings.containsKey).length,
  );
}

/// What [appTestFilePartition] computed.
class TestFilePartition {
  const TestFilePartition({
    required this.shards,
    required this.weights,
    required this.measured,
  });

  /// The sorted suite paths of every shard.
  final List<List<String>> shards;

  /// Every suite's weight in milliseconds.
  final Map<String, int> weights;

  /// How many of the suites have a measured time in the table.
  final int measured;

  /// The predicted milliseconds of [files] (suites of this partition).
  int predictedMs(Iterable<String> files) =>
      files.fold<int>(0, (int sum, String path) => sum + weights[path]!);
}
