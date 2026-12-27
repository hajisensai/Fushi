// A stalled Flutter load is not a batch verdict. Only a successful retry
// of the entire remainder can confirm the independent, finished suites.
// The original reporter stream remains intact for failure investigation.
import 'dart:convert';

import 'dist_results.dart' show DistBatchResult, RecoveredSuites;
import 'suite_timings.dart' show matchKnownSuite;

class StallRecovery {
  StallRecovery._(this._completed, this._remaining);

  final RecoveredSuites _completed;
  final Set<String> _remaining;
  bool _failed = false;

  bool needsRetry(String path) => _remaining.contains(path);

  /// A retry can be split across workers and batched with unrelated files.
  /// No confirmed prefix on a lost placement, a red retry or a missing done.
  RecoveredSuites? returned(String path, DistBatchResult result) {
    if (_failed || !_remaining.remove(path)) return null;
    if (result.failure != null ||
        result.summary.success != true ||
        result.exitCode != 0 ||
        result.summary.testsCompleted == 0 ||
        !result.files.contains(path)) {
      _failed = true;
      return null;
    }
    return _remaining.isEmpty ? _completed : null;
  }

  // A load stall is not a reason to discard an actual test failure.
  static bool hasTestError(DistBatchResult batch) =>
      (batch.infraError?.startsWith('suite load stalled (') ?? false) &&
      batch.summary.errors.any(
        (error) => error.testName != 'loading ${error.suitePath}',
      );

  static StallRecovery? plan(DistBatchResult batch) {
    if (!((batch.infraError?.startsWith('suite load stalled (') ?? false) ||
            batch.infraError == batch.testerGone && batch.testerGone != null) ||
        batch.exitCode == 0 ||
        batch.files.length < 2 ||
        batch.files.toSet().length != batch.files.length) {
      return null;
    }
    try {
      return _parse(batch);
    } on FormatException {
      return null;
    }
  }

  static StallRecovery? _parse(DistBatchResult batch) {
    final Set<String> wanted = batch.files.toSet();
    final Map<int, String> paths = <int, String>{};
    final Map<int, int> expected = <int, int>{};
    final Map<int, int> counts = <int, int>{};
    final Set<int> passed = <int>{};
    final Map<int, int> active = <int, int>{};
    final Set<int> started = <int>{};
    final Set<int> loading = <int>{};
    final Set<int> errors = <int>{};
    // Such a run went on without the suite and reported to its end.
    final bool gone = batch.testerGone != null;
    bool start = false;
    for (final String line in batch.lines) {
      if (!line.startsWith('{')) continue;
      final Object? event = jsonDecode(line);
      if (event is! Map<String, Object?>) return null;
      if (!start && event['type'] != 'start') return null;
      switch (event) {
        case {'type': 'start'}:
          if (start) return null; // IDs reset between reporter processes.
          start = true;
        case {
          'type': 'suite',
          'suite': {'id': final int id, 'path': final String raw},
        }:
          final String? file = matchKnownSuite(raw, wanted);
          if (file == null ||
              paths.containsKey(id) ||
              paths.containsValue(file)) {
            return null;
          }
          paths[id] = file;
        case {
          'type': 'group',
          'group': {
            'suiteID': final int id,
            'parentID': null,
            'testCount': final int count,
          },
        }:
          if (!paths.containsKey(id) || expected.containsKey(id) || count < 0) {
            return null;
          }
          expected[id] = count;
        case {'type': 'group', 'group': {'parentID': int()}}:
        case {'type': 'print'}:
        case {'type': 'allSuites'}:
          break;
        case {
          'type': 'testStart',
          'test': {
            'id': final int id,
            'name': final String name,
            'suiteID': final int suite,
          },
        }:
          if (!paths.containsKey(suite) || !started.add(id)) return null;
          active[id] = suite;
          if (name.startsWith('loading ') && !expected.containsKey(suite)) {
            if (matchKnownSuite(name.substring('loading '.length), wanted) !=
                paths[suite]) {
              return null;
            }
            loading.add(id);
          }
        case {'type': 'error', 'testID': final int id, 'isFailure': false}:
          if (!loading.contains(id)) return null;
          errors.add(id);
        case {
          'type': 'testDone',
          'testID': final int id,
          'result': 'success',
          'hidden': final bool hidden,
          'skipped': final bool skipped,
        }:
          final int? suite = active.remove(id);
          if (suite == null || errors.contains(id)) return null;
          if (loading.remove(id) || hidden) continue;
          counts[suite] = (counts[suite] ?? 0) + 1;
          if (!skipped) passed.add(suite);
        case {'type': 'testDone', 'testID': final int id, 'result': 'error'}
            when gone && errors.contains(id):
        case {'type': 'done', 'success': false} when gone:
          break;
        default:
          // Includes done, failures, partial records and unknown protocols.
          return null;
      }
    }
    if (loading.isEmpty) return null;
    final Set<int> open = active.values.toSet();
    final List<String> files = <String>[];
    int tests = 0;
    for (final int id in passed) {
      if (open.contains(id) || expected[id] != counts[id]) continue;
      files.add(paths[id]!);
      tests += counts[id]!;
    }
    if (files.isEmpty || files.length == wanted.length) return null;
    return StallRecovery._((
      files: files,
      tests: tests,
      worker: batch.worker,
      elapsed: batch.elapsed,
    ), wanted.difference(files.toSet()));
  }
}
