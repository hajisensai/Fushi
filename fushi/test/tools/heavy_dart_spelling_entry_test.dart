// tool/heavy.dart given Dart tests another way than `dart test` (BUG-6945),
// end to end: the real heavy.dart against a real scheduler of this test's own
// (helpers/heavy_entry_fixture.dart). Not in heavy_entry_test.dart, which has
// a Windows-only case and so runs on Windows alone.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_dist_job.dart' show readFvmrcFlutterVersion;
import '../../tool/sched/sched_remote.dart';
import '../../tool/sched/sched_work.dart';
import '../../tool/test_flow/dist_plan.dart'
    show DistPlatform, distHostPlatform;
import '../../tool/test_flow/heavy_budget.dart';
import '../helpers/heavy_entry_fixture.dart';

void main() {
  final HeavyEntryFixture fx = HeavyEntryFixture.install();

  test('another spelling of dart test is that run; a test file run by dart '
      'itself runs as typed, books as a test, and is not remembered', () async {
    await fx.startDaemon();
    final String mini = heavyMiniCheckout(fx.tmp, fx.repoRoot);
    final ProcessResult runner = await fx.run(<String>[
      '--no-cache',
      '--',
      'dart',
      'run',
      'test:test',
      'test/a_test.dart',
    ], mini);
    expect(runner.exitCode, 0, reason: '${runner.stdout}\n${runner.stderr}');
    expect('${runner.stdout}', contains('DIST TEST VERDICT: PASSED'));

    // Its arguments and its exit code are its own.
    File('$mini/test/direct_test.dart').writeAsStringSync(
      "import 'dart:io';\n\nvoid main(List<String> args) {\n"
      "  print('direct \$args');\n  exitCode = int.parse(args.last);\n}\n",
    );
    for (final int code in <int>[0, 7]) {
      final ProcessResult direct = await fx.run(<String>[
        '--',
        'dart',
        'test/direct_test.dart',
        '-j',
        '$code',
      ], mini);
      expect(
        direct.exitCode,
        code,
        reason: '${direct.stdout}\n${direct.stderr}',
      );
      expect('${direct.stdout}', contains('direct [-j, $code]'));
      expect('${direct.stderr}', matches(RegExp(r'-> exit \d, slot \d+')));
    }
    final Map<String, Object?> record =
        jsonDecode(
              File('${fx.tmp.path}/heavy/history.jsonl').readAsLinesSync().last,
            )
            as Map<String, Object?>;
    expect(record['kind'], 'test');
    expect(record['staticMb'], kDartTestBookMb);
    final Directory results = Directory('${fx.tmp.path}/heavy/results');
    expect(
      results.existsSync() ? results.listSync().whereType<File>() : <File>[],
      isEmpty,
    );
  }, timeout: const Timeout(Duration(minutes: 6)));

  test('what the build hooks here cannot download keeps the run off this '
      'machine, not off the others', () async {
    final String mini = heavyMiniCheckout(fx.tmp, fx.repoRoot);
    _wantsDownloads(mini, fx.repoRoot);
    final List<String> run = <String>['--no-cache', '--', 'dart', 'test'];

    // No other machine: not started, and not called a red.
    await fx.startDaemon();
    final ProcessResult alone = await fx.run(run, mini);
    expect(alone.exitCode, 127, reason: '${alone.stdout}\n${alone.stderr}');
    expect('${alone.stderr}', contains('no download today'));
    expect('${alone.stderr}', contains('no other machine could run it either'));
    expect('${alone.stdout}', isNot(contains('DIST TEST VERDICT')));
    await fx.daemons.removeLast().stop();

    final _FarMachine far = _FarMachine(readFvmrcFlutterVersion(fx.repoRoot)!);
    await fx.startDaemon(remotes: <SchedRemote>[far]);
    final ProcessResult there = await fx.run(run, mini);
    expect(there.exitCode, 0, reason: '${there.stdout}\n${there.stderr}');
    expect('${there.stderr}', contains('no download today'));
    expect('${there.stderr}', contains('left to the other machines (far)'));
    expect('${there.stdout}', contains('DIST TEST VERDICT: PASSED'));
    expect(far.ran, <List<String>>[
      <String>['test/a_test.dart'],
    ]);
  }, timeout: const Timeout(Duration(minutes: 6)));
}

/// Makes [mini] depend on the package whose build hook downloads pdfium, with
/// the Flutter version this repository pins and the tool that would fetch it
/// first failing.
void _wantsDownloads(String mini, String repoRoot) {
  final String root = Directory(mini).parent.parent.path;
  final List<Object?> packages =
      (jsonDecode(
                File(
                  '$repoRoot/.dart_tool/package_config.json',
                ).readAsStringSync(),
              )
              as Map<String, Object?>)['packages']!
          as List<Object?>;
  Directory('$root/.dart_tool').createSync();
  File('$root/.dart_tool/package_config.json').writeAsStringSync(
    jsonEncode(<String, Object?>{
      'configVersion': 2,
      'packages': <Object?>[
        for (final Object? p in packages)
          if ((p! as Map<String, Object?>)['name'] == 'pdfium_dart') p,
      ],
    }),
  );
  File('$root/.dart_tool/package_graph.json').writeAsStringSync(
    jsonEncode(<String, Object?>{
      'packages': <Object?>[
        <String, Object?>{
          'name': 'mini',
          'dependencies': <String>['pdfium_dart'],
        },
      ],
    }),
  );
  Directory('$root/fushi').createSync();
  File('$repoRoot/fushi/.fvmrc').copySync('$root/fushi/.fvmrc');
  File('$root/fushi/tool/worktree_seed.dart')
    ..createSync(recursive: true)
    ..writeAsStringSync(
      "import 'dart:io';\n\nvoid main() {\n"
      "  stdout.writeln('no download today');\n  exitCode = 1;\n}\n",
    );
}

/// Another machine, on which every suite has one test and it passes.
class _FarMachine implements SchedRemote {
  _FarMachine(this.flutterVersion);

  final String flutterVersion;
  final List<List<String>> ran = <List<String>>[];

  @override
  String get name => 'far';
  @override
  String get address => 'fake:far';
  @override
  String? get ownWhy => null;
  @override
  DistPlatform get platform => distHostPlatform();
  @override
  Set<String> get capabilities => const <String>{};
  @override
  int get slots => 1;
  @override
  int? get concurrency => null;
  @override
  bool get runsItests => false;
  @override
  HeavyBudgetShare get memBudgetShare => kHeavyBudgetShare;
  @override
  bool get dedicatedMemory => false;
  @override
  bool get standby => false;
  @override
  String? warmCommit(int slot) => null;
  @override
  Set<int> get heldSlots => const <int>{};
  @override
  Map<int, String> get inUseElsewhere => const <int, String>{};

  @override
  Future<SchedProbe> probe({bool executables = false}) async => SchedProbe(
    reachable: true,
    flutterVersion: flutterVersion,
    memTotalMb: 64000,
  );

  @override
  Future<void> ready(
    int slot,
    SchedSnapshot snapshot, {
    required void Function(String line) log,
  }) async {}

  @override
  Future<void> prefetch(
    SchedSnapshot snapshot, {
    required void Function(String line) log,
    bool Function()? wanted,
  }) async {}

  @override
  Future<SchedRemoteResult> run(
    int slot,
    SchedWork work,
    List<String> units, {
    required Duration timeout,
    required void Function(String line) onLine,
    required void Function(String line) log,
    SchedRemoteMemory? memory,
  }) async {
    ran.add(units);
    void event(Map<String, Object?> e) => onLine(jsonEncode(e));
    event(<String, Object?>{'type': 'start', 'time': 0});
    for (int i = 0; i < units.length; i++) {
      event(<String, Object?>{
        'type': 'suite',
        'time': 0,
        'suite': <String, Object?>{'id': 2 * i, 'path': units[i]},
      });
      event(<String, Object?>{
        'type': 'testStart',
        'time': 1,
        'test': <String, Object?>{
          'id': 2 * i + 1,
          'name': 'one',
          'suiteID': 2 * i,
          'groupIDs': <int>[],
        },
      });
      event(<String, Object?>{
        'type': 'testDone',
        'time': 2,
        'testID': 2 * i + 1,
        'result': 'success',
        'hidden': false,
        'skipped': false,
      });
    }
    event(<String, Object?>{'type': 'done', 'time': 3, 'success': true});
    return const SchedRemoteResult(exitCode: 0, ran: Duration(milliseconds: 5));
  }

  @override
  Future<void> kill(int slot) async {}
  @override
  Future<String> updateScripts() async => '';
  @override
  Future<void> yieldSlot(int slot) async {}
  @override
  Future<void> release(int slot, {Duration? idleFor}) async {}
  @override
  Future<void> close() async {}
}
