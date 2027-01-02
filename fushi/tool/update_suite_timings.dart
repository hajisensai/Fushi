import 'dart:convert';
import 'dart:io';

import 'test_flow/suite_parts.dart';
import 'test_flow/suite_timings.dart';

/// Merges `flutter test --reporter json` event logs (the `unit-test-events-*`
/// artifacts of the main.yml / release.yml unit-test shards) into a suite
/// timing table. Run from `fushi/`:
///
///   dart tool/update_suite_timings.dart [--table=<in>] [--out=<out>]
///       [--shards=<n>] <flutter_test.jsonl | dir>...
///
/// * `--table`: the table to start from (default: the checked-in
///   tool/test_flow/suite_timings.json; a missing file starts empty).
/// * `--out`: where to write the merged table (default: `--table`).
/// * `--shards`: the shard count the prediction at the end is printed for
///   (default 4).
///
/// A suite's time is the median of its last [kSuiteTimingRuns] green runs;
/// one with a failed test, or that was cut off, keeps what it had
/// ([addSuiteTimings]). Suites no longer on disk are dropped. Arguments are `.jsonl`
/// files or directories searched recursively for them.
///
/// CI runs this after every full run on develop (release.yml `suite-timings`
/// job: the table the run was partitioned with + its event logs → the
/// `suite-timings` artifact the next run partitions by). By hand it refreshes
/// the checked-in fallback:
///
///   gh run download <run-id> --repo hajisensai/Fushi --pattern 'unit-test-events-*' --dir ../.codex-test/events
///   dart tool/update_suite_timings.dart ../.codex-test/events
Future<void> main(List<String> args) async {
  String tablePath = kSuiteTimingsPath;
  String? outPath;
  int shards = 4;
  final List<String> inputs = <String>[];
  for (final String arg in args) {
    if (arg.startsWith('--table=')) {
      tablePath = arg.substring('--table='.length);
    } else if (arg.startsWith('--out=')) {
      outPath = arg.substring('--out='.length);
    } else if (arg.startsWith('--shards=')) {
      final int? parsed = int.tryParse(arg.substring('--shards='.length));
      if (parsed == null || parsed < 1) _usage('invalid $arg');
      shards = parsed;
    } else if (arg.startsWith('--')) {
      _usage('unknown option $arg');
    } else {
      inputs.add(arg);
    }
  }
  if (inputs.isEmpty) _usage('no event logs given');

  final Map<String, int> bytes = listTestSuiteBytes();
  final Map<String, int> timings = readSuiteTimings(File(tablePath))
    ..removeWhere((String path, _) => !bytes.containsKey(path));
  final Map<String, List<int>> greenTimings = readGreenTimings(File(tablePath))
    ..removeWhere((String path, _) => !timings.containsKey(path));

  final List<File> logs = <File>[
    for (final String arg in inputs)
      if (FileSystemEntity.isDirectorySync(arg))
        ...(Directory(arg)
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => f.path.endsWith('.jsonl'))
            .toList()
          ..sort((File a, File b) => a.path.compareTo(b.path)))
      else
        File(arg),
  ];
  // Only from a table that has them on is a missing suite known to skip
  // nothing: until every suite was read once, nothing is said at all.
  final Map<String, Set<String>> skips = <String, Set<String>>{
    ...?readHostedSkips(File(tablePath)),
  }..removeWhere((String path, _) => !bytes.containsKey(path));
  final Set<String> skipsRead = <String>{
    if (readHostedSkips(File(tablePath)) != null) ...timings.keys,
  };
  int measured = 0;
  for (final File log in logs) {
    final Map<String, int> durations = suiteDurationsFromEvents(
      _readEvents(log),
      bytes.keys.toSet(),
    );
    stdout.writeln('${log.path}: ${durations.length} suites');
    addSuiteTimings(
      timings,
      greenTimings,
      durations,
      green: greenSuitesFromEvents(_readEvents(log), bytes.keys.toSet()),
    );
    measured += durations.length;
    final Map<String, Set<String>> skipped = suiteSkipsFromEvents(
      _readEvents(log),
      bytes.keys.toSet(),
    );
    skips.addAll(skipped);
    skipsRead.addAll(skipped.keys);
  }
  if (measured == 0) {
    stderr.writeln(
      'No suite timings found in ${logs.length} log(s); nothing written.',
    );
    exit(1);
  }
  final File out = File(outPath ?? tablePath);
  out.parent.createSync(recursive: true);
  writeSuiteTimings(
    out,
    timings,
    hostedSkips: timings.keys.every(skipsRead.contains) ? skips : null,
    greenTimings: greenTimings,
  );

  final Map<String, int> weights = suiteShardWeights(bytes, timings);
  final List<MapEntry<String, int>> slowest = weights.entries.toList()
    ..sort(
      (MapEntry<String, int> a, MapEntry<String, int> b) =>
          b.value.compareTo(a.value),
    );
  stdout
    ..writeln(
      'Wrote ${out.path}: ${timings.length} of ${bytes.length} '
      'suites measured ($measured measured in these logs).',
    )
    ..writeln('Slowest suites:');
  for (final MapEntry<String, int> e in slowest.take(15)) {
    stdout.writeln(
      '  ${(e.value / 1000).toStringAsFixed(1).padLeft(7)} s  '
      '${e.key}',
    );
  }
  // The slowest file of a shard is the least the shard can take. The guard is of
  // the checked-in table; this is what every full run on develop says.
  final Map<String, int> split = suitesToSplit(
    timings,
    (String path) =>
        File(path).existsSync() ? File(path).readAsStringSync() : null,
  );
  for (final MapEntry<String, int> e in split.entries) {
    stdout.writeln(
      '::warning file=fushi/${e.key}::${(e.value / 1000).round()} s in one '
      'test file: make it faster or split it (tool/test_flow/suite_parts.dart)',
    );
  }
  final TestFilePartition partition = appTestFilePartition(
    total: shards,
    timingsPath: out.path,
  );
  stdout.writeln('Predicted suite-minutes per shard ($shards shards):');
  for (int i = 0; i < shards; i++) {
    final double minutes = partition.predictedMs(partition.shards[i]) / 60000;
    stdout.writeln('  $i: ${minutes.toStringAsFixed(1)}');
  }
}

Never _usage(String problem) {
  stderr.writeln(
    '$problem\nusage: dart tool/update_suite_timings.dart [--table=<in>] '
    '[--out=<out>] [--shards=<n>] <flutter_test.jsonl | dir>...',
  );
  exit(64);
}

Iterable<Map<String, Object?>> _readEvents(File log) sync* {
  for (final String line in log.readAsLinesSync()) {
    if (!line.startsWith('{')) continue;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      continue;
    }
    if (decoded is Map<String, Object?>) yield decoded;
  }
}
