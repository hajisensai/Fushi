import 'dart:io';

import 'test_flow/suite_timings.dart';
import 'test_flow/test_file_shards.dart';

/// Prints the app's test-file partition exactly as the CI unit-test shards
/// compute it (`flutter_test_failures.dart --file-shard`), so a local run
/// given the same timing table takes the same files. Run from `fushi/`:
///
///   dart tool/test_file_shard.dart --file-shard=<i>/<n> [--suite-timings=<table>]
///       → the sorted suite paths of shard i, one per line
///   Add --from-stdin to partition an already selected list (one path per
///   line). Do not reapply full-suite tag filters to this explicit list.
///   dart tool/test_file_shard.dart --summary=<n> [--suite-timings=<table>]
///       [--measure-with=<table>]
///       → per shard: files and predicted suite-minutes; with
///         `--measure-with`, also what the shards cost by that (e.g. a newer,
///         measured) table
///
/// `--suite-timings` defaults to the checked-in tool/test_flow/suite_timings.json.
void main(List<String> args) {
  TestFileShard? shard;
  bool fromStdin = false;
  int? summary;
  String? timings;
  String? measureWith;
  for (final String arg in args) {
    if (arg == '--from-stdin') {
      fromStdin = true;
    } else if (arg.startsWith('--file-shard=')) {
      shard = TestFileShard.tryParse(arg.substring('--file-shard='.length));
      if (shard == null) _usage('invalid $arg');
    } else if (arg.startsWith('--summary=')) {
      summary = int.tryParse(arg.substring('--summary='.length));
      if (summary == null || summary < 1) _usage('invalid $arg');
    } else if (arg.startsWith('--suite-timings=')) {
      timings = arg.substring('--suite-timings='.length);
    } else if (arg.startsWith('--measure-with=')) {
      measureWith = arg.substring('--measure-with='.length);
    } else {
      _usage('unknown argument $arg');
    }
  }
  if ((shard == null) == (summary == null)) {
    _usage('give exactly one of --file-shard and --summary');
  }
  for (final String? path in <String?>[timings, measureWith]) {
    if (path != null && !File(path).existsSync()) _usage('no such file: $path');
  }
  if (fromStdin) {
    if (shard == null || measureWith != null) {
      _usage('--from-stdin needs --file-shard');
    }
    final Map<String, int> files = <String, int>{};
    while (true) {
      final String? path = stdin.readLineSync();
      if (path == null) break;
      if (!path.startsWith('test/') ||
          !path.endsWith('_test.dart') ||
          path.split('/').contains('..') ||
          files.containsKey(path)) {
        _usage('invalid or duplicate suite: $path');
      }
      files[path] = File(path).lengthSync();
    }
    if (files.length < shard.total) _usage('fewer files than shards');
    final weights = suiteShardWeights(
      files,
      readSuiteTimings(File(timings ?? kSuiteTimingsPath)),
    );
    for (final String path in selectTestFileShard(weights, shard)) {
      stdout.writeln(path);
    }
    return;
  }
  final TestFilePartition partition = appTestFilePartition(
    total: shard?.total ?? summary!,
    timingsPath: timings,
  );
  if (shard != null) {
    stdout.writeAll(partition.shards[shard.index].map((String p) => '$p\n'));
    return;
  }
  final Map<String, int>? measured = measureWith == null
      ? null
      : suiteShardWeights(
          partition.weights,
          readSuiteTimings(File(measureWith)),
        );
  stdout.writeln(
    '${partition.weights.length} suites, ${partition.measured} measured in '
    '${timings ?? kSuiteTimingsPath}',
  );
  for (int i = 0; i < partition.shards.length; i++) {
    final List<String> files = partition.shards[i];
    final String predicted = (partition.predictedMs(files) / 60000)
        .toStringAsFixed(1);
    final String actual = measured == null
        ? ''
        : ', ${(files.fold<int>(0, (int s, String p) => s + measured[p]!) / 60000).toStringAsFixed(1)} min by $measureWith';
    stdout.writeln(
      '  $i: ${files.length} files, $predicted min predicted$actual',
    );
  }
}

Never _usage(String problem) {
  stderr.writeln(
    '$problem\nusage: dart tool/test_file_shard.dart '
    '(--file-shard=<i>/<n> [--from-stdin] | --summary=<n> [--measure-with=<table>]) '
    '[--suite-timings=<table>]',
  );
  exit(64);
}
