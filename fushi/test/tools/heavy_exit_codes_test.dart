// The exit codes of heavy.dart / dist_test.dart / flutter_test_failures.dart
// have one definition (tool/test_flow/heavy_exit_codes.dart
// kHeavyExitCodes): the doc's table is rendered from it, and the entries
// name the constants instead of writing numbers. 2026-11-30: a single job
// no node could run and a job stream closed without an end both exited 75,
// which the doc said meant "the wait ran out", so agents queued them again.

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_dist_job.dart';
import '../../tool/test_flow/dist_results.dart' show kTestNoTestsRanExitCode;
import '../../tool/test_flow/heavy_exit_codes.dart';
import '../helpers/source_mask.dart';

void main() {
  test('every code is listed once', () {
    final List<int> codes = <int>[
      for (final HeavyExitCode c in kHeavyExitCodes) c.code,
    ];
    expect(codes.toSet().length, codes.length);
    expect(
      <int>[
        kSchedHopelessExit,
        kSchedSupersededExit,
        kSchedTimedOutExit,
        kSchedUsageExit,
        kSchedUnavailableExit,
        kSchedUnplaceableExit,
      ].every(codes.contains),
      isTrue,
      reason: 'the scheduler entries return only codes of the table',
    );
    expect(kSchedUnplaceableExit, isNot(kSchedHopelessExit));
    // A wrapped command's own code passes through: none of the table's
    // codes but red may be one the wrapped test runner gives its own
    // meaning (79 was both "no tests ran" and "superseded").
    for (final int own in <int>[kTestNoTestsRanExitCode]) {
      expect(codes, isNot(contains(own)), reason: '$own');
    }
  });

  test('docs/agent/heavy-lease.md carries the table rendered from code', () {
    final String doc = File(
      '../docs/agent/heavy-lease.md',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final String table = renderHeavyExitCodeTable()
        .trimRight()
        .split('\n')
        .map((String l) => '  $l')
        .join('\n');
    expect(
      doc.contains(table),
      isTrue,
      reason:
          'the exit code table in heavy-lease.md §5 must be exactly '
          'renderHeavyExitCodeTable() (indented two spaces); paste:\n$table',
    );
  });

  test('the entries name their exit codes, never bare numbers', () {
    final RegExp bare = RegExp(
      r'\bexit\(\s*\d+\s*\)|\breturn\s+(?:[1-9]\d*)\s*;|\bleave\(\s*\d+',
    );
    final List<String> found = <String>[];
    for (final String path in <String>[
      'tool/heavy.dart',
      'tool/dist_test.dart',
      'tool/flutter_test_failures.dart',
      'tool/sched/sched_dist_job.dart',
      'tool/sched/sched_entry.dart',
    ]) {
      final List<String> lines = maskComments(
        File(path).readAsStringSync(),
      ).split('\n');
      for (int i = 0; i < lines.length; i++) {
        if (bare.hasMatch(lines[i])) {
          found.add('$path:${i + 1}: ${lines[i].trim()}');
        }
      }
    }
    expect(
      found,
      isEmpty,
      reason:
          'use the constants of tool/test_flow/heavy_exit_codes.dart (add a '
          'row there for a new meaning)',
    );
  });
}
