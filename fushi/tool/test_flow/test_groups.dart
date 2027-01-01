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

/// Writes what [kTestGroupsVariable] points at. [cores]: of how many testers
/// each group takes the place.
void writeTestGroups(
  File file,
  List<List<String>> groups, {
  required int testers,
  required List<int> cores,
}) => file.writeAsStringSync(
  jsonEncode(<String, Object>{
    'testers': testers,
    'groups': groups,
    'cores': cores,
  }),
);

/// The output of such a run, taken apart again: every group's lines are one
/// reporter stream, as if it had been a run of its own. Test IDs restart in
/// each, so they must never mix; the log gets one group after another, each
/// beginning with its `start` event (suite_timings.dart reads it that way).
///
/// A group that runs has a log of its own ([groupLog]), written line by line
/// and moved into the log when it ends: a job that is killed at its time limit
/// leaves what every group did until then.
class TestGroupOutput {
  TestGroupOutput(
    this.groups, {
    required this.logFile,
    required this.say,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    logFile.writeAsStringSync('');
    for (int i = 0; i < groups.length; i++) {
      // Of an earlier run that was killed.
      if (groupLog(logFile, i).existsSync()) groupLog(logFile, i).deleteSync();
    }
  }

  final List<List<String>> groups;

  /// The event log.
  final File logFile;

  /// The log of group [group] while it runs, beside [logFile]. The workflows
  /// upload `flutter_test*.jsonl`.
  static File groupLog(File logFile, int group) => File(
    '${logFile.path.replaceFirst(RegExp(r'\.jsonl$'), '')}'
    '.group-$group.jsonl',
  );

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
      logFile.writeAsStringSync('$line\n', mode: FileMode.append);
      return;
    }
    _start(int.parse(of[1]!))
      ..log.writeStringSync('${of[2]!}\n')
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
    return _RunningGroup(
      _now(),
      SuiteLoadWatch(now: _now),
      groupLog(logFile, group).openSync(mode: FileMode.write),
    );
  });

  void _end(int group, String how) {
    final _RunningGroup run = _running.remove(group)!;
    run.log.closeSync();
    final File of = groupLog(logFile, group);
    logFile.writeAsBytesSync(
      of.readAsBytesSync(),
      mode: FileMode.append,
      flush: true,
    );
    final FlutterTestRunSummary summary = _ended[group] =
        parseFlutterTestJsonEvents(of.readAsLinesSync());
    of.deleteSync();
    final double minutes = _now().difference(run.started).inSeconds / 60;
    say(
      'Batch ${group + 1}/${groups.length} ended ($how): '
      '${summary.testsCompleted} tests, ${summary.errors.length} error(s), '
      '${minutes.toStringAsFixed(1)} min',
    );
  }
}

class _RunningGroup {
  _RunningGroup(this.started, this.watch, this.log);

  final DateTime started;
  final SuiteLoadWatch watch;
  final RandomAccessFile log;
}
