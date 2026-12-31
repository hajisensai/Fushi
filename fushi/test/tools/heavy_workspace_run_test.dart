// tool/test_flow/heavy_workspace_run.dart: what `node --test` and the like take
// of this machine, by what they are and how long they took here.
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/heavy_history.dart';
import '../../tool/test_flow/heavy_workspace_run.dart';

void main() {
  final DateTime now = DateTime.utc(2026, 12, 31, 12);
  HeavyHistoryEntry ran(
    int seconds, {
    int minute = 0,
    String run = 'a',
    int exitCode = 0,
    int? peakMb,
    HeavyRanWhere where = HeavyRanWhere.here,
  }) => HeavyHistoryEntry(
    at: now.subtract(Duration(minutes: 100 - minute)),
    kind: HeavyKind.guest.name,
    label: 'node --test',
    where: where,
    queued: Duration.zero,
    ran: Duration(seconds: seconds),
    exitCode: exitCode,
    staticMb: kHeavyScriptTestMb,
    peakMb: peakMb,
    scope: 'script:node-test',
    run: run,
  );

  test('tests of scripts are known by their catalogued words, whatever the '
      'interpreter is called', () {
    for (final (List<String> argv, String? scope) in <(List<String>, String?)>[
      (<String>['node', '--test', 'a.test.mjs'], 'script:node-test'),
      (<String>[r'C:\node\node.EXE', '--test'], 'script:node-test'),
      (<String>['python3', '-m', 'unittest', 'x'], 'script:python-test'),
      (<String>['pytest', '-q'], 'script:python-test'),
      (<String>['tsc', '-p', '.'], null),
      (<String>['go', 'test', './...'], null),
      (<String>['python', '-m', 'mypy'], null),
    ]) {
      expect(heavyScriptTestScope(argv), scope, reason: '$argv');
    }
  });

  test('no run on record: a script test takes a light lane and little '
      'memory, anything else a slot as before', () {
    final HeavyNeed script = heavyWorkspaceNeed(scriptTest: true, takes: null);
    expect(script.light, isTrue);
    expect(script.bookedMb, 2048);
    final HeavyNeed other = heavyWorkspaceNeed(scriptTest: false, takes: null);
    expect(other.light, isFalse);
    expect(other.bookedMb, heavyNeedFor(HeavyKind.guest).bookedMb);
  });

  test('what it took here decides: within a minute a light lane, longer a '
      'slot, whatever it is', () {
    for (final bool script in <bool>[true, false]) {
      expect(
        heavyWorkspaceNeed(
          scriptTest: script,
          takes: const Duration(seconds: 60),
        ).light,
        isTrue,
      );
      expect(
        heavyWorkspaceNeed(
          scriptTest: script,
          takes: const Duration(seconds: 61),
        ).light,
        isFalse,
      );
    }
  });

  test('the middle one of the last five green runs of that very command', () {
    expect(heavyRunTakes(<HeavyHistoryEntry>[ran(5, run: 'b')], 'a'), isNull);
    expect(
      heavyRunTakes(<HeavyHistoryEntry>[
        ran(900, minute: 1),
        ran(1, minute: 2, exitCode: 1),
        ran(1, minute: 3, where: HeavyRanWhere.elsewhere),
        ran(10, minute: 4),
        ran(200, minute: 5),
        ran(12, minute: 6),
        ran(11, minute: 7),
        ran(13, minute: 8),
      ], 'a'),
      const Duration(seconds: 12),
    );
  });

  test('the same command is one run in every worktree of a repository, and '
      'nothing of what it is given is written down', () {
    final Directory tmp = Directory.systemTemp.createTempSync('run_key_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final String main = '${tmp.path}/main';
    Directory('$main/.git/worktrees/w').createSync(recursive: true);
    File('$main/.git/worktrees/w/commondir').writeAsStringSync('../..\n');
    Directory('$main/tool').createSync();
    Directory('${tmp.path}/w/tool').createSync(recursive: true);
    File(
      '${tmp.path}/w/.git',
    ).writeAsStringSync('gitdir: $main/.git/worktrees/w\n');
    Directory('${tmp.path}/other/.git').createSync(recursive: true);
    Directory('${tmp.path}/other/tool').createSync();
    const List<String> argv = <String>['node', '--test', 'TOKEN=demo'];
    final String key = heavyWorkspaceRunOf(argv, cwd: '$main/tool');
    expect(heavyWorkspaceRunOf(argv, cwd: '${tmp.path}/w/tool'), key);
    expect(heavyWorkspaceRunOf(argv, cwd: main), isNot(key));
    expect(
      heavyWorkspaceRunOf(argv, cwd: '${tmp.path}/other/tool'),
      isNot(key),
    );
    expect(
      heavyWorkspaceRunOf(argv.take(2).toList(), cwd: '$main/tool'),
      isNot(key),
    );
    expect(key, isNot(contains('demo')));
  });

  test('its memory is measured from runs of seconds, too', () {
    HeavyLocalBook book(int peakMb) => heavyLocalBook(
      <HeavyHistoryEntry>[
        for (int i = 0; i < 5; i++) ran(3, minute: i, peakMb: peakMb),
      ],
      kind: HeavyKind.guest.name,
      scope: 'script:node-test',
      staticMb: kHeavyScriptTestMb,
      kindCapMb: 16384,
      limitMb: 12288,
      now: now,
    );
    expect(book(100).bookMb, 1024);
    expect(book(3000).bookMb, 3328);
    expect(book(3000).authoritative, isTrue);
  });

  test('the history keeps which command it was', () {
    final HeavyHistoryEntry? back = HeavyHistoryEntry.tryParse(
      '{"at":"2026-12-31T00:00:00Z","kind":"guest","label":"node --test",'
      '"where":"here","queuedS":0,"ranS":1,"exit":0,"run":"abc"}',
    );
    expect(back!.run, 'abc');
    expect(back.toJson()['run'], 'abc');
  });
}
