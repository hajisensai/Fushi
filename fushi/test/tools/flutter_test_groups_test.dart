@Timeout(Duration(minutes: 8))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../tool/test_flow/flutter_sdk_executables.dart';
import '../../tool/test_flow/flutter_test_failure_filter.dart';
import '../../tool/test_flow/test_groups.dart';

/// ci/patches/flutter-sdk 0007: `flutter test --experimental-faster-testing`
/// compiles all its files once and runs the groups of [kTestGroupsVariable] in
/// several flutter_tester processes at a time. Runs the checkout's real
/// `flutter test`, on files under build/ (no flutter_test_config.dart applies
/// there).
void main() {
  late Directory dir;

  setUp(() {
    final Directory root = Directory('build/test_groups_test')
      ..createSync(recursive: true);
    dir = root.createTempSync('run_');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  String pathOf(String name) =>
      p.posix.join(p.split(dir.path).join('/'), '${name}_test.dart');
  File noteOf(String name) => File(p.join(dir.absolute.path, '$name.pid'));

  /// Notes its process down, and then waits for the note of [awaits].
  void suite(String name, {String? awaits, String fails = ''}) =>
      File(p.join(dir.path, '${name}_test.dart')).writeAsStringSync('''
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main() {
  test('$name', () async {
    File(r'${noteOf(name).path}').writeAsStringSync('\$pid');
    ${awaits == null ? '' : '''
    for (int i = 0; !File(r'${noteOf(awaits).path}').existsSync(); i++) {
      if (i > 1200) fail('$awaits does not run beside $name');
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }'''}
    $fails
  }, timeout: const Timeout(Duration(minutes: 2)));
}
''');

  Future<({int exitCode, List<FlutterTestRunSummary> runs, String out})> run(
    List<List<String>> groups, {
    required int testers,
    List<String> also = const <String>[],
  }) async {
    final List<List<String>> paths = <List<String>>[
      for (final List<String> g in groups) g.map(pathOf).toList(),
    ];
    final File file = File(p.join(dir.absolute.path, 'groups.json'));
    writeTestGroups(file, paths, testers: testers);
    final ProcessResult r = await Process.run(
      FlutterSdkExecutables.current().flutter(),
      <String>[
        'test',
        '--no-pub',
        '--reporter=json',
        '--experimental-faster-testing',
        '--concurrency=1',
        for (final List<String> g in paths) ...g,
        ...also.map(pathOf),
      ],
      environment: <String, String>{kTestGroupsVariable: file.path},
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
      runInShell: Platform.isWindows,
    );
    printOnFailure('${r.stdout}\n${r.stderr}');
    final TestGroupOutput out = TestGroupOutput(
      paths,
      logFile: File(p.join(dir.path, 'flutter_test.jsonl')),
      say: (_) {},
    );
    const LineSplitter().convert('${r.stdout}').forEach(out.addLine);
    return (
      exitCode: r.exitCode,
      runs: out.close(),
      out: '${r.stdout}\n${r.stderr}',
    );
  }

  test('the groups run at the same time, each in one process', () async {
    suite('a', awaits: 'c');
    suite('b');
    suite('c', awaits: 'a');
    final r = await run(<List<String>>[
      <String>['a', 'b'],
      <String>['c'],
    ], testers: 2);
    expect(r.exitCode, 0);
    expect(r.runs.map((FlutterTestRunSummary s) => s.success), <bool>[
      true,
      true,
    ]);
    expect(r.runs.map((FlutterTestRunSummary s) => s.testsCompleted), <int>[
      2,
      1,
    ]);
    String pid(String name) => noteOf(name).readAsStringSync();
    expect(pid('a'), pid('b'));
    expect(pid('a'), isNot(pid('c')));
  });

  test('a process that dies takes only its group with it, and a test file in '
      'no group is refused', () async {
    suite('a', fails: 'exit(7);');
    suite('b');
    suite('c');
    final r = await run(<List<String>>[
      <String>['a', 'b'],
      <String>['c'],
    ], testers: 1);
    expect(r.exitCode, isNot(0));
    expect(r.runs.map((FlutterTestRunSummary s) => s.success), <bool?>[
      null,
      true,
    ]);
    expect(
      FlutterTestRunSummary.merge(r.runs).failureReason(minimumTests: 1),
      isNotNull,
    );

    final left = await run(
      <List<String>>[
        <String>['b'],
      ],
      testers: 1,
      also: <String>['c'],
    );
    expect(left.exitCode, isNot(0));
    expect(left.out, contains('no group has'));
  });
}
