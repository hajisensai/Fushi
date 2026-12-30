// tool/heavy.dart as a client of the machine's scheduler, end to end: the
// real heavy.dart in a child process against a real SchedDaemon running in
// this process on a private FUSHI_HEAVY_DIR (never the user's
// %LOCALAPPDATA%/fushi-heavy) with a worker config of this machine alone.
//
// Covers the local grant (a lease, the command run here), the offloadable
// path (a pure-Dart `dart test` of a package submitted as a scheduler test
// job, its batch run by this machine's executor), `--status` and the
// reconnect when the scheduler goes away while the run queues. The run ending
// with 78 when its console goes is heavy_entry_windows_test.dart.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_client.dart';
import '../../tool/sched/sched_daemon.dart';
import '../../tool/sched/sched_peaks.dart';
import '../../tool/test_flow/heavy_analyze_label.dart';
import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/heavy_exit_codes.dart';
import '../helpers/heavy_entry_fixture.dart';

void main() {
  final HeavyEntryFixture fx = HeavyEntryFixture.install();

  test(
    'a command that is not offloadable runs here on a local grant',
    () async {
      await fx.startDaemon();
      final ProcessResult r = await fx.run(<String>[
        '--',
        'dart',
        '--version',
      ], '${fx.tmp.path}/plain');
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
      expect('${r.stderr}', matches(RegExp(r'-> exit 0, slot \d+, waited')));
      final List<String> history = File(
        '${fx.tmp.path}/heavy/history.jsonl',
      ).readAsLinesSync();
      expect(jsonDecode(history.last), containsPair('exit', 0));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('a run that says why it is urgent tells the scheduler; without a reason '
      'it does not run', () async {
    await fx.startDaemon();
    final String cwd = '${fx.tmp.path}/plain';
    final File log = File('${fx.tmp.path}/heavy/sched/daemon.log');
    Future<ProcessResult> version(List<String> own) =>
        fx.run(<String>[...own, '--', 'dart', '--version'], cwd);
    final ProcessResult flag = await version(<String>[
      '--urgent=every run hangs',
    ]);
    expect(flag.exitCode, 0, reason: '${flag.stderr}');
    expect('${flag.stderr}', contains('heavy: urgent: every run hangs'));
    expect(log.readAsStringSync(), contains(', urgent: every run hangs'));
    fx.env['FUSHI_SCHED_URGENT'] = 'said by the shell';
    expect((await version(const <String>[])).exitCode, 0);
    expect(log.readAsStringSync(), contains(', urgent: said by the shell'));
    final int before = log.lengthSync();
    final ProcessResult none = await version(<String>['--urgent']);
    expect(none.exitCode, kHeavyUsageExit, reason: '${none.stderr}');
    expect('${none.stderr}', contains('needs a reason'));
    expect(log.lengthSync(), before);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test(
    'workspace labels never retain arbitrary options, task suffixes or paths',
    () {
      expect(heavyWorkspaceLabel(<String>['make', 'TOKEN=demo']), 'make');
      expect(
        heavyWorkspaceLabel(<String>[
          r'D:\tools\dotnet.exe',
          'publish',
          '-p:Password=demo',
        ]),
        'dotnet publish',
      );
      expect(
        heavyWorkspaceLabel(<String>['npm', 'run', 'test:private']),
        'npm',
      );
      expect(
        heavyWorkspaceLabel(<String>['npm.cmd', 'run', 'build', 'secret']),
        'npm run build',
      );
      expect(
        heavyWorkspaceLabel(<String>['flutter', 'test', 'secret']),
        'flutter test',
      );
      expect(
        heavyWorkspaceLabel(<String>['/private/build.sh', 'secret']),
        'workspace',
      );
    },
  );

  test(
    'workspace argv reaches the program unchanged and stays out of history',
    () async {
      await fx.startDaemon();
      final String cwd = '${fx.tmp.path}/plain';
      File('$cwd/show.dart').writeAsStringSync(
        "import 'dart:convert'; import 'dart:io'; "
        'void main(List<String> args) { print(jsonEncode(args)); exit(7); }',
      );
      const List<String> args = <String>[
        'TOKEN=demo',
        '--',
        '--status',
        'Foo|Bar',
        'a&b',
        'x^y',
        '',
        'two words',
        'x"y|z',
        r'folder name\',
        '%TEST_ARG%',
        '!TEST_ARG!',
      ];
      fx.env['TEST_ARG'] = 'expanded';
      final ProcessResult r = await fx.run(<String>[
        '--workspace',
        '--',
        fx.dart,
        'show.dart',
        ...args,
      ], cwd);
      expect(r.exitCode, 7, reason: '${r.stdout}\n${r.stderr}');
      expect('${r.stdout}', contains(jsonEncode(args)));
      for (final String log in <String>['history.jsonl', 'sched/tasks.jsonl']) {
        final String line = File(
          '${fx.tmp.path}/heavy/$log',
        ).readAsLinesSync().last;
        expect(line, isNot(contains('TOKEN=demo')));
        expect(jsonDecode(line), containsPair('label', 'dart'));
      }
      if (!Platform.isWindows) return;
      // As used by npm.cmd and flutter.bat: %* forwards the parsed argv.
      final File wrapper = File('$cwd/check args.cmd')
        ..writeAsStringSync('@"${fx.dart}" show.dart %*\r\n');
      final ProcessResult cmd = await fx.run(<String>[
        '--workspace',
        '--',
        wrapper.path,
        ...args,
      ], cwd);
      expect(cmd.exitCode, 7, reason: '${cmd.stdout}\n${cmd.stderr}');
      expect('${cmd.stdout}', contains(jsonEncode(args)));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'in another registered repository: runs there on a grant, gets nothing of '
    'this one ready, writes nothing there, and takes no place inside a run',
    () async {
      final String repo = '${fx.tmp.path}/layout';
      for (final String f in <String>[
        'crates/fl_engine/Cargo.toml',
        'conformance/fonts/fetch_fonts.mjs',
        '.git/HEAD',
        'Cargo.toml',
        'crates/a/x.rs',
      ]) {
        File('$repo/$f').createSync(recursive: true);
      }
      // cargo, as far as this is about: says where it runs, what it is given,
      // and exits 7.
      final String cargo = Platform.isWindows
          ? '${fx.tmp.path}/bin/cargo.bat'
          : '${fx.tmp.path}/bin/cargo';
      File(cargo)
        ..createSync(recursive: true)
        ..writeAsStringSync(
          Platform.isWindows
              ? '@echo in %CD% with %* lease %FUSHI_HEAVY_LEASE% var %MINE%\r\n'
                    '@exit /b 7\r\n'
              : '#!/bin/sh\necho in \$PWD with "\$@" lease '
                    '\$FUSHI_HEAVY_LEASE var \$MINE\nexit 7\n',
        );
      if (!Platform.isWindows) Process.runSync('chmod', <String>['+x', cargo]);
      fx.env['MINE'] = 'kept';
      List<String> files() =>
          Directory(repo)
              .listSync(recursive: true)
              .map((FileSystemEntity e) => e.path)
              .toList()
            ..sort();
      final List<String> before = files();
      await fx.startDaemon();
      final ProcessResult r = await fx.run(<String>[
        '--',
        cargo,
        'test',
        '-p',
        'a',
        'one',
      ], '$repo/crates/a');
      final String all = '${r.stdout}\n${r.stderr}';
      expect(r.exitCode, 7, reason: all);
      expect(
        '${r.stdout}'.replaceAll(r'\', '/'),
        allOf(
          contains('layout/crates/a with test -p a one'),
          contains('var kept'),
        ),
      );
      expect(all, contains('fushi-layout'));
      expect(all, matches(RegExp(r'-> exit 7, slot \d+, waited')));
      expect(files(), before);
      expect(
        jsonDecode(
          File('${fx.tmp.path}/heavy/history.jsonl').readAsLinesSync().last,
        ),
        allOf(containsPair('exit', 7), containsPair('kind', 'guest')),
      );

      // Not registered for anything there: run as it is, and nothing of this
      // repository's is looked for (the exit 255 of 2026-12-25).
      final ProcessResult plain = await fx.run(<String>[
        '--',
        'dart',
        '--version',
      ], repo);
      expect(plain.exitCode, 0, reason: '${plain.stderr}');

      // Inside a run it has its place already.
      fx.env[kHeavyLeaseEnv] = '1';
      final ProcessResult inner = await fx.run(<String>[
        '--',
        cargo,
        'test',
      ], repo);
      expect(inner.exitCode, 7);
      expect('${inner.stderr}', contains('no lease'));
      expect(files(), before);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'analyze labels count paths, preserve split names, and avoid guessing unsupported flags',
    () {
      expect(
        heavyAnalyzeLabel(<String>['dart', 'analyze', 'a.dart']),
        'dart analyze a.dart',
      );
      expect(
        heavyAnalyzeLabel(<String>[
          'flutter',
          'analyze',
          '--no-pub',
          'tool',
        ], part: 'tool'),
        'flutter analyze --no-pub tool [tool]',
      );
      expect(
        heavyAnalyzeLabel(<String>[
          'dart',
          'analyze',
          'a.dart',
          '--fatal-infos',
          'lib',
        ]),
        'dart analyze a.dart … [2 paths]',
      );
      expect(
        heavyAnalyzeLabel(<String>[
          'dart',
          'analyze',
          '--format',
          'json',
          'lib',
        ]),
        'dart analyze --format … [2 more args]',
      );
    },
  );

  test(
    'BUG-6156: an explicit local cap overrides the daemon booking without inventing a measured peak',
    () async {
      final SchedPeakStore store = SchedPeakStore(
        Directory('${fx.tmp.path}/heavy'),
      );
      for (int i = 0; i < 5; i++) {
        store.append((
          node: 'local',
          memKey: 'analyze',
          peakMb: 18000,
          overCapMb: null,
          units: 1,
          endedUs: DateTime.now().microsecondsSinceEpoch,
        ));
      }
      final SchedDaemon d = await fx.startDaemon();
      expect(
        d.debugWorld().nodes.first.measuredMb['analyze'],
        greaterThan(18000),
      );
      final String cwd = '${fx.tmp.path}/plain';
      for (final String file in <String>['a.dart', 'b.dart']) {
        File('$cwd/$file').writeAsStringSync('void main() {}\n');
      }
      final ProcessResult r = await fx.run(<String>[
        '--cap-mb=4096',
        '--',
        'dart',
        'analyze',
        'a.dart',
        'b.dart',
      ], cwd);
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
      final Map<String, Object?> task =
          jsonDecode(
                File(
                  '${fx.tmp.path}/heavy/sched/tasks.jsonl',
                ).readAsLinesSync().last,
              )
              as Map<String, Object?>;
      expect(task['memMb'], 4096);
      expect(task['label'], contains('a.dart … [2 paths]'));
      final Map<String, Object?> record =
          jsonDecode(
                File(
                  '${fx.tmp.path}/heavy/history.jsonl',
                ).readAsLinesSync().last,
              )
              as Map<String, Object?>;
      expect(record['bookMb'], 4096);
      expect(record['capMb'], 4096);
      expect(record['peakMb'], task['peakMb']);
      expect(record['peakMb'], isNot(4096));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('an explicit cap past this machine\'s whole budget books the budget and '
      'runs here alone under the cap it asked for: it is not a run that can '
      'never start here (review of #5186, decision pr5186a)', () async {
    fx.env['FUSHI_HEAVY_BUDGET_MB'] = '8192';
    final SchedDaemon d = await fx.startDaemon(budgetMb: 8192);
    expect(d.debugWorld().nodes.first.memBudgetMb, 8192);
    final ProcessResult r = await fx.run(<String>[
      '--cap-mb=10000',
      '--',
      'dart',
      '--version',
    ], '${fx.tmp.path}/plain');
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    expect(
      '${r.stderr}',
      contains(
        'heavy: --cap-mb=10000 is more than this machine\'s whole 8192 MB '
        'budget',
      ),
    );
    final Map<String, Object?> task =
        jsonDecode(
              File(
                '${fx.tmp.path}/heavy/sched/tasks.jsonl',
              ).readAsLinesSync().last,
            )
            as Map<String, Object?>;
    expect(task['memMb'], 8192);
    final Map<String, Object?> record =
        jsonDecode(
              File('${fx.tmp.path}/heavy/history.jsonl').readAsLinesSync().last,
            )
            as Map<String, Object?>;
    expect(record['exit'], 0);
    expect(record['bookMb'], 8192);
    expect(record['capMb'], 10000);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a dart test of a package goes to the scheduler as a test job; this '
      'machine runs its batch', () async {
    await fx.startDaemon();
    final String mini = _miniCheckout(fx.tmp, fx.repoRoot);
    final ProcessResult r = await fx.run(<String>[
      '--no-cache',
      '--',
      'dart',
      'test',
      'test/a_test.dart',
    ], mini);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    expect(
      '${r.stderr}',
      contains('submitting this test run to the scheduler'),
    );
    final List<String> out = const LineSplitter()
        .convert('${r.stdout}')
        .where((String l) => l.trim().isNotEmpty)
        .toList();
    expect(out.last, startsWith('DIST TEST VERDICT: PASSED'));
    expect(out, contains(contains('[local] batch 1')));
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('a green is remembered only for the tree it ran on: one whose tree '
      'changed while it ran is no verdict (73), one whose checkout went is a '
      'failure (74), neither is remembered (2026-12-02)', () async {
    await fx.startDaemon();
    final String mini = _miniCheckout(fx.tmp, fx.repoRoot);
    final String root = Directory('$mini/../..').absolute.path;
    File('$mini/test/edits_test.dart').writeAsStringSync(
      "import 'dart:io';\n\nimport 'package:test/test.dart';\n\n"
      "void main() {\n  test('edits its checkout', () {\n"
      "    File(r'$mini/edited.txt').writeAsStringSync('x');\n"
      '  });\n}\n',
    );
    File('$mini/test/removes_test.dart').writeAsStringSync(
      "import 'dart:io';\n\nimport 'package:test/test.dart';\n\n"
      "void main() {\n  test('removes the .git of its checkout', () {\n"
      "    Directory(r'$root/.git').deleteSync(recursive: true);\n"
      '  });\n}\n',
    );
    void git(List<String> args) {
      final ProcessResult g = Process.runSync(
        'git',
        args,
        workingDirectory: root,
      );
      expect(g.exitCode, 0, reason: 'git ${args.join(' ')}: ${g.stderr}');
    }

    git(<String>['add', '-A']);
    git(<String>[
      '-c',
      'user.email=t@t',
      '-c',
      'user.name=t',
      'commit',
      '-qm',
      'tests',
    ]);
    final Directory results = Directory('${fx.tmp.path}/heavy/results');
    int remembered() => !results.existsSync()
        ? 0
        : results
              .listSync()
              .whereType<File>()
              .where((File f) => f.path.endsWith('.json'))
              .length;

    // No other machine to go to: these runs edit their own checkout.
    fx.env['FUSHI_DIST_CONFIG'] = '${fx.tmp.path}/none.json';
    // The tree it started on is the one it ended on: remembered, and the
    // next identical run answers from it.
    final ProcessResult same = await fx.run(<String>[
      '--',
      'dart',
      'test',
      'test/a_test.dart',
    ], mini);
    expect(
      same.exitCode,
      0,
      reason:
          '${same.stdout}\n${same.stderr}\nchanged: '
          '${Process.runSync('git', <String>['status', '--porcelain', '--untracked-files=all'], workingDirectory: root).stdout}',
    );
    expect(remembered(), 1);
    final ProcessResult again = await fx.run(<String>[
      '--',
      'dart',
      'test',
      'test/a_test.dart',
    ], mini);
    expect(again.exitCode, 0, reason: '${again.stdout}\n${again.stderr}');
    expect('${again.stdout}', contains('CACHED PASS'));

    // Its own test edits the checkout: green, but no verdict.
    final ProcessResult changed = await fx.run(<String>[
      '--',
      'dart',
      'test',
      'test/edits_test.dart',
    ], mini);
    expect(
      changed.exitCode,
      kHeavyTreeChangedExit,
      reason: '${changed.stdout}\n${changed.stderr}',
    );
    expect('${changed.stderr}', contains('the working tree changed while'));
    expect(remembered(), 1, reason: 'not remembered');

    // Its own test removes the checkout's .git: failed, whatever it said.
    final ProcessResult gone = await fx.run(<String>[
      '--',
      'dart',
      'test',
      'test/removes_test.dart',
    ], mini);
    expect(
      gone.exitCode,
      kHeavyTreeGoneExit,
      reason: '${gone.stdout}\n${gone.stderr}',
    );
    expect('${gone.stderr}', contains('is gone'));
    expect(remembered(), 1, reason: 'not remembered');
  }, timeout: const Timeout(Duration(minutes: 6)));

  test('--status shows the scheduler\'s nodes; none running: says so, starts '
      'none', () async {
    final ProcessResult none = await fx.run(<String>['--status'], fx.tmp.path);
    expect(none.exitCode, 0);
    expect('${none.stdout}', contains('no scheduler running'));
    expect(
      File('${fx.tmp.path}/heavy/sched/endpoint.json').existsSync(),
      isFalse,
    );
    await fx.startDaemon();
    final ProcessResult r = await fx.run(<String>['--status'], fx.tmp.path);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    expect('${r.stdout}', contains('node local:'));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('the scheduler going away while the run queues: it connects again, '
      'asks once more, still waits for the grant the gone scheduler gave '
      '(its holder keeps running), and runs once that ends', () async {
    final SchedDaemon d1 = await fx.startDaemon(slots: 1);
    final SchedClient holder = await SchedClient.connect(
      purpose: 'holder',
      environment: fx.env,
    );
    fx.clients.add(holder);
    final SchedLease held = await holder.lease(
      SchedLeaseRequest(
        kind: HeavyKind.test,
        label: 'holder',
        cwd: fx.tmp.path,
        worktreeRoot: null,
        bookMb: 1000,
        capMb: 1000,
        worktreeExclusive: false,
      ),
    );
    final Process p = await Process.start(
      fx.dart,
      <String>[fx.heavy, '--', 'dart', '--version'],
      workingDirectory: '${fx.tmp.path}/plain',
      environment: fx.env,
      includeParentEnvironment: false,
    );
    fx.children.add(p);
    final StringBuffer err = StringBuffer();
    final Future<void> errDone = p.stderr
        .transform(utf8.decoder)
        .forEach(err.write);
    unawaited(p.stdout.drain<void>());
    bool exited = false;
    unawaited(p.exitCode.then((_) => exited = true));
    // Queued behind the holder.
    await untilHolds(
      () => d1.debugWorld().jobs.length >= 2,
      timeout: const Duration(minutes: 2),
    );
    await d1.stop();
    fx.daemons.remove(d1);
    try {
      await fx.startDaemon(slots: 1);
    } on SchedDaemonLocked {
      // The run's reconnect started one itself first: it serves.
    }
    // The holder's work goes on without the daemon that granted it: the
    // scheduler now serving sees its grant file held (generation 8) and
    // the resubmitted run waits for that slot instead of being given it.
    String status = '';
    final Stopwatch sw = Stopwatch()..start();
    while (!('$err'.contains('connecting again and resubmitting') &&
        status.contains('foreign: slot 0 sched: holder ') &&
        status.contains('queued #1:'))) {
      if (sw.elapsed > const Duration(minutes: 2) || exited) {
        fail('not seen waiting on the held grant:\n$err\n$status');
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final ProcessResult s = await fx.run(<String>['--status'], fx.tmp.path);
      status = '${s.stdout}${s.stderr}';
    }
    expect(exited, isFalse, reason: '$err\n$status');
    // The holder's work ends: the slot frees and the run gets it.
    await held.release(exitCode: 0);
    final int code = await p.exitCode.timeout(const Duration(minutes: 2));
    await errDone;
    expect(code, 0, reason: '$err');
    expect('$err', matches(RegExp(r'-> exit 0, slot 0')));
  }, timeout: const Timeout(Duration(minutes: 4)));
}

/// A checkout of one pure-Dart package (packages/mini, one passing test)
/// resolved against this repo's pub cache, with native library scripts that
/// say "fresh": the smallest thing heavy.dart offloads. Returns the
/// package's directory.
String _miniCheckout(Directory tmp, String repoRoot) {
  final String root = '${tmp.path}/repo';
  final String pkg = '$root/packages/mini';
  Directory('$pkg/test').createSync(recursive: true);
  Directory('$pkg/.dart_tool').createSync(recursive: true);
  Directory('$root/tool').createSync(recursive: true);
  // What running a test writes there is ignored as in this repo's
  // .gitignore: pub's output, a package's lock that pub resolves again
  // (packages/*/pubspec.lock) and heavy's own worktree lock (.codex-test/).
  // It is no content of the tree (heavy_result_cache.dart heavyWorkingTree
  // honours .gitignore).
  File(
    '$root/.gitignore',
  ).writeAsStringSync('.dart_tool/\n.codex-test/\npackages/*/pubspec.lock\n');
  File('$pkg/pubspec.yaml').writeAsStringSync(
    'name: mini\nenvironment:\n  sdk: ^3.9.0\ndev_dependencies:\n  test: any\n',
  );
  File('$pkg/test/a_test.dart').writeAsStringSync(
    "import 'package:test/test.dart';\n\n"
    "void main() {\n  test('one', () => expect(1 + 1, 2));\n}\n",
  );
  File('$repoRoot/pubspec.lock').copySync('$pkg/pubspec.lock');
  final Map<String, Object?> config =
      jsonDecode(
            File('$repoRoot/.dart_tool/package_config.json').readAsStringSync(),
          )
          as Map<String, Object?>;
  config['packages'] = <Object?>[
    for (final Object? p in config['packages']! as List<Object?>)
      if ('${(p! as Map<String, Object?>)['rootUri']}'.startsWith('file:')) p,
    <String, Object?>{
      'name': 'mini',
      'rootUri': '../',
      'packageUri': 'lib/',
      'languageVersion': '3.9',
    },
  ];
  File(
    '$pkg/.dart_tool/package_config.json',
  ).writeAsStringSync(jsonEncode(config));
  File(
    '$root/tool/native_libs.ps1',
  ).writeAsStringSync('Write-Output "status`tfresh"\n');
  File(
    '$root/tool/native_libs.sh',
  ).writeAsStringSync('printf "status\\tfresh\\n"\n');
  void git(List<String> args) {
    final ProcessResult r = Process.runSync(
      'git',
      args,
      workingDirectory: root,
    );
    expect(r.exitCode, 0, reason: 'git ${args.join(' ')}: ${r.stderr}');
  }

  git(<String>['init', '-q']);
  git(<String>['add', '-A']);
  git(<String>[
    '-c',
    'user.email=t@t',
    '-c',
    'user.name=t',
    'commit',
    '-qm',
    'init',
  ]);
  return pkg;
}
