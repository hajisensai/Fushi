import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/flutter_test_failure_filter.dart';
import '../../tool/test_flow/suite_timings.dart';
import '../../tool/test_flow/test_groups.dart';

/// Taking the output of one `flutter test` with several testers apart
/// (test_groups.dart). The real tool: flutter_test_groups_test.dart.
void main() {
  List<String> ran(
    String path, {
    String result = 'success',
    bool done = true,
  }) => <String>[
    for (final Map<String, Object?> e in <Map<String, Object?>>[
      <String, Object?>{'type': 'start', 'time': 0},
      // Every process counts its suites and tests from the same numbers.
      <String, Object?>{
        'type': 'suite',
        'suite': <String, Object?>{'id': 0, 'path': path},
        'time': 0,
      },
      <String, Object?>{
        'type': 'testStart',
        'test': <String, Object?>{'id': 1, 'suiteID': 0, 'name': path},
        'time': 10,
      },
      if (result != 'success')
        <String, Object?>{
          'type': 'error',
          'testID': 1,
          'error': 'broke $path',
          'stackTrace': '',
          'isFailure': true,
          'time': 20,
        },
      <String, Object?>{
        'type': 'testDone',
        'testID': 1,
        'result': result,
        'hidden': false,
        'skipped': false,
        'time': 1000,
      },
      if (done)
        <String, Object?>{
          'type': 'done',
          'success': result == 'success',
          'time': 1000,
        },
    ])
      jsonEncode(e),
  ];

  /// The lines of both, as two processes at once print them.
  List<String> mixed(List<String> a, List<String> b) => <String>[
    for (int i = 0; i < a.length || i < b.length; i++) ...<String>[
      if (i < a.length) '[[group 0]] ${a[i]}',
      if (i < b.length) '[[group 1]] ${b[i]}',
    ],
  ];

  const List<List<String>> groups = <List<String>>[
    <String>['test/a_test.dart'],
    <String>['test/b_test.dart'],
  ];
  late Directory dir;
  late File logFile;
  late List<String> said;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('test_groups');
    logFile = File('${dir.path}/flutter_test.jsonl');
  });
  tearDown(() => dir.deleteSync(recursive: true));
  List<String> names() =>
      dir
          .listSync()
          .map((FileSystemEntity f) => f.uri.pathSegments.last)
          .toList()
        ..sort();
  TestGroupOutput output() =>
      TestGroupOutput(groups, logFile: logFile, say: (said = <String>[]).add);

  test('two reporters at once: each its own verdict and its own stretch of '
      'the log', () {
    final TestGroupOutput out = output();
    final List<String> a = ran('test/a_test.dart');
    final List<String> b = ran('test/b_test.dart', result: 'failure');
    out.addLine('a line of the tool');
    mixed(a, b).forEach(out.addLine);
    out
      ..addLine('[[group 1 exit 1]]')
      ..addLine('[[group 0 exit 0]]');
    final List<FlutterTestRunSummary> runs = out.close();
    expect(runs.map((FlutterTestRunSummary r) => r.success), <bool?>[
      true,
      false,
    ]);
    expect(runs[1].errors.single.suitePath, 'test/b_test.dart');
    final List<String> log = logFile.readAsLinesSync();
    expect(log, <String>['a line of the tool', ...b, ...a]);
    expect(names(), <String>['flutter_test.jsonl']);
    expect(
      suiteDurationsFromEvents(
        log
            .where((String l) => l.startsWith('{'))
            .map((String l) => jsonDecode(l) as Map<String, Object?>),
        <String>{'test/a_test.dart', 'test/b_test.dart'},
      ),
      <String, int>{'test/a_test.dart': 990, 'test/b_test.dart': 990},
    );
    expect(said.first, 'Batch 1/2: 1 test files');
  });

  test('a group that crashed, and one that never began, are no green run', () {
    final TestGroupOutput out = output();
    for (final String line in ran('test/a_test.dart', done: false)) {
      out.addLine('[[group 0]] $line');
    }
    out.addLine('[[group 0 exit -11]]');
    final List<FlutterTestRunSummary> runs = out.close();
    expect(runs.map((FlutterTestRunSummary r) => r.success), <bool?>[
      null,
      null,
    ]);
    expect(
      resolveFlutterTestVerdictFailure(
        flutterExitCode: 0,
        summary: FlutterTestRunSummary.merge(runs),
      ),
      isNotNull,
    );
  });

  test('a run that is killed leaves the lines of the groups it was in; the '
      'next one begins without them', () {
    final TestGroupOutput out = output();
    final List<String> b = ran('test/b_test.dart', done: false);
    for (final String line in b) {
      out.addLine('[[group 1]] $line');
    }
    // Nothing was told to end.
    final File running = TestGroupOutput.groupLog(logFile, 1);
    expect(running.readAsLinesSync(), b);
    expect(names(), <String>[
      'flutter_test.group-1.jsonl',
      'flutter_test.jsonl',
    ]);

    expect(out.close()[1].testsCompleted, 1);
    expect(logFile.readAsLinesSync(), b);
    expect(running.existsSync(), isFalse);

    running.writeAsStringSync('old');
    output();
    expect(running.existsSync(), isFalse);
    expect(logFile.readAsStringSync(), isEmpty);
  });

  test('the workflows upload the log of a group that was running', () {
    final String running = TestGroupOutput.groupLog(logFile, 12).path;
    for (final String name in <String>['main.yml', 'release.yml']) {
      final String workflow = File(
        '../.github/workflows/$name',
      ).readAsStringSync();
      final RegExpMatch upload = RegExp(
        r'^ +path: \.codex-test/flutter-test/(\S+)\*\.jsonl$',
        multiLine: true,
      ).allMatches(workflow).single;
      for (final String path in <String>[logFile.path, running]) {
        final String file = File(path).uri.pathSegments.last;
        expect(file, startsWith(upload[1]!), reason: name);
        expect(file, endsWith('.jsonl'), reason: name);
      }
    }
  });

  test('a quiet group is told apart from one that talks', () {
    DateTime now = DateTime(2027);
    final TestGroupOutput out = TestGroupOutput(
      groups,
      logFile: logFile,
      say: (_) {},
      now: () => now,
    );
    out.addLine('[[group 0]] ${ran('test/a_test.dart').first}');
    now = now.add(const Duration(seconds: 50));
    out.addLine('[[group 1]] ${ran('test/b_test.dart').first}');
    now = now.add(const Duration(seconds: 20));
    expect(
      out.quietProgress(const Duration(minutes: 1)).single,
      startsWith('Batch 1/2: No reporter event for 70s'),
    );
    out.close();
  });

  test('the file the tool reads', () {
    final File file = File('${dir.path}/groups.json');
    writeTestGroups(file, groups, testers: 3, cores: <int>[2, 1]);
    expect(jsonDecode(file.readAsStringSync()), <String, Object?>{
      'testers': 3,
      'groups': groups,
      'cores': <int>[2, 1],
    });
  });
}
