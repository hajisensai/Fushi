/// What a test batch that was ended at its time limit says of its suites.
///
/// A widget test that waits for an answer nobody gives goes on for flutter's
/// own ten minutes, longer than the batch has. Taken for the machine's fault,
/// the batch went to another machine, and to a third: 2027-01-01 fourteen of
/// them, 246 machine minutes, nine for the same four tests, and the job said
/// nothing of them. The tests that were still at it say what happened: their
/// suites are red, by name, and only the suites that had not got their turn
/// run again.
// tests-for-changes: fushi/test/tools/hung_tests_test.dart
library;

import 'dart:convert';

import 'step_processes.dart' show kStepTermGrace;
import 'suite_load_stall.dart' show kTestHungLimit;
import 'suite_timings.dart' show matchKnownSuite;

/// How a batch ended at its limit is said to have been
/// (`infraError`, `SchedRemoteResult.infra`): `<this> 12 min and was killed`.
const String kBatchTimedOut = 'timed out after';

/// How long a batch on a worker gets between TERM and KILL: WP_KILL_GRACE of
/// dist_test/worker_proc.sh.
const Duration kWorkerTermGrace = Duration(seconds: 10);

/// From TERM to the last word of what was ended, at most: the longer of the two
/// graces and something for the last lines. A test that failed of itself in this
/// time is taken for one that was ended, and its suite runs again.
final Duration kBatchEnding =
    (kWorkerTermGrace > kStepTermGrace ? kWorkerTermGrace : kStepTermGrace) +
    const Duration(seconds: 3);

/// The suites of a batch ended at its limit, each in one of three.
class TimedOutBatch {
  const TimedOutBatch(
    this.hung,
    this.decided,
    this.rest,
    this.lines, {
    required this.green,
  });

  /// Suites with a test that had run for [kTestHungLimit] by then: its name.
  final Map<String, String> hung;

  /// Every other suite that had run to its end, or was red already.
  final List<String> decided;

  /// Those nothing is known of.
  final List<String> rest;

  /// Whether [hung] and [decided] are all green: the batch's own exit code is
  /// that of being ended.
  final bool green;

  /// The reporter's lines of [hung] and [decided], each hung test's error
  /// included, as of a run that ended.
  final List<String> lines;

  /// Null: [infra] is no such end, or nothing is known of any suite.
  static TimedOutBatch? of(
    String? infra,
    List<String> files,
    List<String> lines, {
    Duration hungLimit = kTestHungLimit,
  }) {
    if (infra == null || !infra.startsWith(kBatchTimedOut)) return null;
    final Set<String> wanted = files.toSet();
    final List<Map<String, Object?>> events = <Map<String, Object?>>[];
    for (final String line in lines) {
      if (!line.startsWith('{')) continue;
      try {
        if (jsonDecode(line) case final Map<String, Object?> e) events.add(e);
      } on FormatException {
        // Cut off mid-line.
      }
    }
    // IDs start over with each process of a batch cut by its command length.
    if (events.where((Map<String, Object?> e) => e['type'] == 'start').length >
        1) {
      return null;
    }
    int at(Map<String, Object?> e) => (e['time'] as num?)?.toInt() ?? 0;
    final int end = events.fold(0, (int t, Map<String, Object?> e) {
      final int now = at(e);
      return now > t ? now : t;
    });
    final Map<int, String> paths = <int, String>{};
    final Map<int, int> expected = <int, int>{};
    final Map<int, int> done = <int, int>{};
    final Map<int, ({int suite, String name, int since})> tests =
        <int, ({int suite, String name, int since})>{};
    final Set<int> active = <int>{};
    final Set<int> red = <int>{};
    final Set<int> cut = <int>{};
    final Map<int, int> hungTest = <int, int>{};
    void ended(int test) {
      final ({int suite, String name, int since})? t = tests[test];
      if (t == null) return;
      cut.add(t.suite);
      if (end - t.since >= hungLimit.inMilliseconds &&
          !t.name.startsWith('loading ')) {
        hungTest[t.suite] ??= test;
      }
    }

    for (final Map<String, Object?> e in events) {
      switch (e) {
        case {
          'type': 'suite',
          'suite': {'id': final int id, 'path': final String p},
        }:
          final String? file = matchKnownSuite(p, wanted);
          if (file != null) paths[id] = file;
        case {
          'type': 'group',
          'group': {
            'suiteID': final int id,
            'parentID': null,
            'testCount': final int count,
          },
        }:
          expected[id] = count;
        case {
          'type': 'testStart',
          'test': {
            'id': final int id,
            'name': final String name,
            'suiteID': final int suite,
          },
        }:
          tests[id] = (suite: suite, name: name, since: at(e));
          active.add(id);
        case {'type': 'testDone', 'testID': final int id}:
          active.remove(id);
          final ({int suite, String name, int since})? t = tests[id];
          if (t == null) break;
          final bool failed = e['result'] != 'success';
          // Ending flutter ends its testers: what ran then is reported as an
          // error, and flutter may take its time to go itself.
          if (failed && end - at(e) <= kBatchEnding.inMilliseconds) {
            ended(id);
          } else if (failed) {
            red.add(t.suite);
          } else if (e['hidden'] != true && !t.name.startsWith('loading ')) {
            done[t.suite] = (done[t.suite] ?? 0) + 1;
          }
      }
    }
    active.forEach(ended);
    final Map<String, String> hung = <String, String>{
      for (final MapEntry<int, int> h in hungTest.entries)
        ?paths[h.key]: tests[h.value]!.name,
    };
    final Set<String> decided = <String>{
      for (final MapEntry<int, String> p in paths.entries)
        if (!hung.containsKey(p.value) &&
            (red.contains(p.key) ||
                (!cut.contains(p.key) &&
                    expected.containsKey(p.key) &&
                    (done[p.key] ?? 0) >= expected[p.key]!)))
          p.value,
    };
    if (hung.isEmpty && decided.isEmpty) return null;
    final Set<int> keep = <int>{
      for (final MapEntry<int, String> p in paths.entries)
        if (hung.containsKey(p.value) || decided.contains(p.value)) p.key,
    };
    final bool green = hung.isEmpty && !red.any(keep.contains);
    return TimedOutBatch(
      hung,
      decided.toList(),
      <String>[
        for (final String f in files)
          if (!hung.containsKey(f) && !decided.contains(f)) f,
      ],
      <String>[
        for (final Map<String, Object?> e in events)
          if (e['type'] == 'start') jsonEncode(e),
        for (final Map<String, Object?> e in events)
          if (switch (e) {
            {'suite': {'id': final int id}} => keep.contains(id),
            {'group': {'suiteID': final int id}} => keep.contains(id),
            {'test': {'suiteID': final int id}} => keep.contains(id),
            {'testID': final int id} => keep.contains(tests[id]?.suite),
            _ => false,
          })
            jsonEncode(e),
        for (final MapEntry<int, int> h in hungTest.entries)
          if (keep.contains(h.key)) ...<String>[
            jsonEncode(<String, Object?>{
              'type': 'error',
              'testID': h.value,
              'error':
                  'It hung: still running after '
                  '${(end - tests[h.value]!.since) ~/ 1000} s, when the batch '
                  'reached its time limit. It waits for something that does '
                  'not come (an await whose answer needs pump / runAsync, a '
                  'Completer nobody completes)',
              'stackTrace': '',
              'isFailure': false,
              'time': end,
            }),
            if (active.contains(h.value))
              jsonEncode(<String, Object?>{
                'type': 'testDone',
                'testID': h.value,
                'result': 'error',
                'hidden': false,
                'skipped': false,
                'time': end,
              }),
          ],
        jsonEncode(<String, Object?>{
          'type': 'done',
          'success': green,
          'time': end,
        }),
      ],
      green: green,
    );
  }
}
