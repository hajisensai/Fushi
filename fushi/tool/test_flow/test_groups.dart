/// One `flutter test --experimental-faster-testing` run over several
/// flutter_tester processes (Fushi SDK patch, ci/patches/flutter-sdk 0007): the
/// whole shard is compiled once, and its batches run in processes of their own,
/// a few at a time.
///
/// The lightweight engines of one process share its UI thread, so a shard in
/// one process after another uses one core of the runner's four, and every
/// batch compiles the app again. Two whole `flutter test` runs at once do not
/// help: each keeps its compiler's gigabytes for as long as its tests run
/// (docs/agent/ci.md「一片编一次、几个进程一起跑」).
// tests-for-changes: fushi/test/tools/test_groups_test.dart
library;

import 'dart:convert';
import 'dart:io';

import 'flutter_test_failure_filter.dart';
import 'suite_load_stall.dart';

/// Where the patched flutter tool reads the groups from (its
/// `kTestGroupsVariable`; flutter_test_groups_test.dart runs the real tool).
const String kTestGroupsVariable = 'FUSHI_FLUTTER_TEST_GROUPS';

/// Writes what [kTestGroupsVariable] points at.
void writeTestGroups(
  File file,
  List<List<String>> groups, {
  required int testers,
}) => file.writeAsStringSync(
  jsonEncode(<String, Object>{'testers': testers, 'groups': groups}),
);

/// The output of such a run, taken apart again: every group's lines are one
/// reporter stream, as if it had been a run of its own. Test IDs restart in
/// each, so they must never mix; the log gets one group after another, each
/// beginning with its `start` event (suite_timings.dart reads it that way).
class TestGroupOutput {
  TestGroupOutput(
    this.groups, {
    required this.log,
    required this.say,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final List<List<String>> groups;

  /// Takes the lines of the event log.
  final void Function(String line) log;

  /// Takes the progress, a line when a group starts and when it ends.
  final void Function(String line) say;
  final DateTime Function() _now;

  static final RegExp _line = RegExp(r'^\[\[group (\d+)\]\] ?(.*)$');
  static final RegExp _exit = RegExp(r'^\[\[group (\d+) exit (-?\d+)\]\]$');

  final Map<int, _RunningGroup> _running = <int, _RunningGroup>{};
  final Map<int, FlutterTestRunSummary> _ended = <int, FlutterTestRunSummary>{};

  /// Feeds one line the flutter tool printed.
  void addLine(String line) {
    final RegExpMatch? exit = _exit.firstMatch(line);
    if (exit != null) {
      final int group = int.parse(exit[1]!);
      _start(group);
      _end(group, 'exit ${exit[2]}');
      return;
    }
    final RegExpMatch? of = _line.firstMatch(line);
    if (of == null) {
      log(line);
      return;
    }
    _start(int.parse(of[1]!))
      ..lines.add(of[2]!)
      ..watch.addLine(of[2]!);
  }

  /// Progress of every running group the reporter has gone quiet in.
  List<String> quietProgress(Duration threshold) => <String>[
    for (final MapEntry<int, _RunningGroup> e in _running.entries)
      if (e.value.watch.quietProgress(threshold) case final String line)
        'Batch ${e.key + 1}/${groups.length}: $line',
  ];

  /// The end of the run: every group's summary. One that did not end, or never
  /// started, has no verdict, which fails the run.
  List<FlutterTestRunSummary> close() {
    for (final int group in _running.keys.toList()..sort()) {
      _end(group, 'cut off');
    }
    return <FlutterTestRunSummary>[
      for (int i = 0; i < groups.length; i++)
        _ended[i] ?? parseFlutterTestJsonEvents(const <String>[]),
    ];
  }

  _RunningGroup _start(int group) => _running.putIfAbsent(group, () {
    say(
      'Batch ${group + 1}/${groups.length}: '
      '${groups[group].length} test files',
    );
    return _RunningGroup(_now(), SuiteLoadWatch(now: _now));
  });

  void _end(int group, String how) {
    final _RunningGroup run = _running.remove(group)!;
    run.lines.forEach(log);
    final FlutterTestRunSummary summary = _ended[group] =
        parseFlutterTestJsonEvents(run.lines);
    final double minutes = _now().difference(run.started).inSeconds / 60;
    say(
      'Batch ${group + 1}/${groups.length} ended ($how): '
      '${summary.testsCompleted} tests, ${summary.errors.length} error(s), '
      '${minutes.toStringAsFixed(1)} min',
    );
  }
}

class _RunningGroup {
  _RunningGroup(this.started, this.watch);

  final DateTime started;
  final SuiteLoadWatch watch;
  final List<String> lines = <String>[];
}
