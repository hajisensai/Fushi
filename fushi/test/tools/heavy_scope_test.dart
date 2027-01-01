@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_model.dart' show kSchedPriorityEnv;
import '../../tool/test_flow/heavy_scope.dart';
import '../../tool/test_flow/heavy_scope_rule.dart';

Set<String> _suites(int n) => <String>{
  for (int i = 0; i < n; i++) 'fushi/test/s${i}_test.dart',
};

void main() {
  const Map<String, String> none = <String, String>{};
  Future<String?> refusal({
    HeavyScopeKind kind = HeavyScopeKind.test,
    Set<String> suites = const <String>{},
    String? branch = 'claude/fix',
    Set<String> changed = const <String>{'fushi/test/mine_test.dart'},
    String? broad,
    Map<String, String> env = none,
    List<String>? log,
  }) => heavyScopeRefusal(
    kind: kind,
    suites: suites,
    analyzesApp: kind == HeavyScopeKind.analyze,
    broad: broad,
    environment: env,
    change: () async => HeavyChange(branch: branch, changed: changed),
    allowed: (String b, String w) => log?.add('$b: $w'),
  );

  test('a change in progress runs its own tests, not hundreds, and no analyze '
      'of the app (2027-01-01: twenty-one sessions did, all day)', () async {
    final String? many = await refusal(suites: _suites(340));
    expect(many, contains('REFUSED: 340 suites, 340 of them not about'));
    expect(many, contains('fushi/test/mine_test.dart'), reason: 'what to run');
    expect(
      await refusal(kind: HeavyScopeKind.analyze),
      contains('REFUSED: an analyze of the whole app'),
    );
    for (final String branch in <String>['claude/fix', 'codex/fix', 'mine']) {
      expect(
        await refusal(
          suites: _suites(340),
          branch: branch,
          broad: 'all green first',
        ),
        contains('integ/<name>'),
        reason: 'no reason opens a change branch: $branch',
      );
    }
  });

  test('what the change is about runs, however much it is', () async {
    expect(await refusal(suites: _suites(kHeavyUnrelatedSuites)), isNull);
    expect(await refusal(suites: _suites(300), changed: _suites(270)), isNull);
  });

  test('who integrates says why, and it is written down', () async {
    for (final String? branch in <String?>['integ/a', 'develop', null]) {
      final List<String> log = <String>[];
      final Set<String> all = _suites(340);
      expect(await refusal(suites: all, branch: branch), contains('--broad='));
      expect(
        await refusal(
          suites: all,
          branch: branch,
          broad: 'merge of 12',
          log: log,
        ),
        isNull,
      );
      expect(log, hasLength(1));
    }
    expect(
      heavyBroadReason(<String>['--broad=merge of 12'], none),
      'merge of 12',
    );
    expect(heavyBroadReason(const <String>[], none), isNull);
    expect(
      heavyBroadReason(const <String>[], <String, String>{
        kHeavyBroadEnv: 'merge of 12',
      }),
      'merge of 12',
    );
    for (final String empty in <String>['--broad', '--broad=', '--broad=1']) {
      expect(
        () => heavyBroadReason(<String>[empty], none),
        throwsFormatException,
      );
    }
  });

  test('the value of an option is no file', () {
    expect(
      heavyTargets(const <String>[
        'flutter',
        'test',
        '--name',
        'x',
        'test/a_test.dart',
        '--no-pub',
      ], 'test'),
      <String>['test/a_test.dart'],
    );
  });

  test('CI and the merge gate run everything as before', () async {
    for (final Map<String, String> env in <Map<String, String>>[
      <String, String>{'CI': 'true'},
      <String, String>{'GITHUB_ACTIONS': 'true'},
      <String, String>{kSchedPriorityEnv: 'gate'},
    ]) {
      expect(await refusal(suites: _suites(3000), env: env), isNull);
      expect(await refusal(kind: HeavyScopeKind.analyze, env: env), isNull);
    }
  });

  group('in a checkout', () {
    late Directory tmp;
    late String root;
    void git(List<String> args) {
      final ProcessResult r = Process.runSync('git', <String>[
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@t',
        ...args,
      ], workingDirectory: root);
      expect(r.exitCode, 0, reason: '$args: ${r.stderr}');
    }

    void put(String path) => File('$root/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('void main() {}\n');

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('heavy_scope_');
      root = tmp.path;
      Directory('$root/native').createSync();
      put('fushi/pubspec.yaml');
      put('fushi/lib/a.dart');
      for (int i = 0; i < 60; i++) {
        put('fushi/test/s${i}_test.dart');
      }
      git(<String>['init', '-q', '-b', 'develop']);
      git(<String>['add', '.']);
      git(<String>['commit', '-qm', 'base']);
      git(<String>['update-ref', 'refs/remotes/origin/develop', 'HEAD']);
      git(<String>['checkout', '-qb', 'claude/fix']);
      put('fushi/test/new_test.dart');
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    Future<String?> check(
      HeavyScopeKind kind,
      List<String> targets, {
      String? broad,
    }) => heavyScopeCheck(
      root: root,
      cwd: '$root/fushi',
      kind: kind,
      targets: targets,
      broad: broad,
      environment: none,
      stateDir: Directory('$root/state'),
    );

    test('the whole suite by directory, by no name and file by file', () async {
      for (final List<String> targets in <List<String>>[
        const <String>[],
        const <String>['test'],
        const <String>['test/'],
        <String>[for (int i = 0; i < 60; i++) 'test/s${i}_test.dart'],
      ]) {
        expect(
          await check(HeavyScopeKind.test, targets),
          contains('fushi/test/new_test.dart'),
          reason: '$targets',
        );
      }
      expect(
        await check(HeavyScopeKind.test, const <String>['test/new_test.dart']),
        isNull,
      );
    });

    test(
      'analyze: the app and what holds most of it; not a directory',
      () async {
        for (final String t in <String>['.', '', '../fushi', root]) {
          expect(
            await check(HeavyScopeKind.analyze, <String>[if (t.isNotEmpty) t]),
            isNotNull,
            reason: t,
          );
        }
        expect(
          await check(HeavyScopeKind.analyze, const <String>['lib']),
          isNull,
        );
        for (int i = 0; i <= kHeavyAnalyzeFiles; i++) {
          put('fushi/lib/f$i.dart');
        }
        expect(
          await check(HeavyScopeKind.analyze, const <String>['lib']),
          isNotNull,
        );
        expect(
          await check(HeavyScopeKind.analyze, const <String>['lib/a.dart']),
          isNull,
        );
      },
    );

    test('the scheduler says no to the same runs of an older checkout, and how '
        'to get up to date', () async {
      final List<String> all = <String>[
        for (int i = 0; i < 60; i++) 'fushi/test/s${i}_test.dart',
      ];
      Future<String?> old(List<String> suites, {bool analyze = false}) =>
          heavyOldClientRefusal(root, suites: suites, wholeAnalyze: analyze);
      expect(heavyBranchOf(root), 'claude/fix');
      expect(await old(all), contains('git merge origin/develop'));
      expect(await old(const <String>[], analyze: true), contains('analyze'));
      expect(await old(all.take(40).toList()), isNull);
      git(<String>['rm', '-q', for (final String s in all.take(30)) s]);
      expect(await old(all), isNull, reason: 'its own, changed');
      git(<String>['checkout', '-q', '--detach']);
      expect(await old(const <String>[], analyze: true), isNull);
    });

    test('--status shows what was let through today', () async {
      git(<String>['checkout', '-qb', 'integ/x']);
      expect(
        await check(
          HeavyScopeKind.test,
          const <String>[],
          broad: 'merge of 12',
        ),
        isNull,
      );
      final Directory state = Directory('$root/state');
      expect(
        heavyBroadStatus(state, now: DateTime.now()).single,
        allOf(contains('integ/x'), contains('merge of 12')),
      );
      expect(
        heavyBroadStatus(
          state,
          now: DateTime.now().add(const Duration(days: 2)),
        ),
        isEmpty,
      );
    });
  });
}
