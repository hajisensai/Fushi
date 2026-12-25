// tool/heavy.dart as a client of the machine's scheduler, end to end: the
// real heavy.dart in a child process against a real SchedDaemon running in
// this process on a private FUSHI_HEAVY_DIR (never the user's
// %LOCALAPPDATA%/fushi-heavy) with a worker config of this machine alone.
//
// Covers the local grant (a lease, the command run here), the offloadable
// path (a pure-Dart `dart test` of a package submitted as a scheduler test
// job, its batch run by this machine's executor), `--status`, the run ending
// with 78 when its console goes (Windows), and the reconnect when the
// scheduler goes away while the run queues.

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

void main() {
  final String source = File('tool/heavy.dart').absolute.path;
  // The test runs in flutter_tester: heavy.dart needs the SDK's dart.
  final String dart = _dartExecutable();
  // Every invocation still gets a separate VM and a real scheduler. Compile
  // the same client once per suite, never reuse it across source revisions.
  late final String heavy;
  setUpAll(() async {
    // schedToolDir walks up from Platform.script during reconnection.
    // Keep the kernel below fushi/, even for commands started outside it.
    final Directory build = Directory('build').absolute
      ..createSync(recursive: true);
    final Directory kernel = build.createTempSync('heavy_kernel_');
    addTearDown(() => kernel.deleteSync(recursive: true));
    heavy = '${kernel.path}/heavy.dill';
    final ProcessResult compiled = await Process.run(dart, <String>[
      'compile',
      'kernel',
      source,
      '-o',
      heavy,
    ]);
    expect(
      compiled.exitCode,
      0,
      reason: '${compiled.stdout}${compiled.stderr}',
    );
  });

  final String repoRoot = Directory('..').absolute.path;
  late Directory tmp;
  late Map<String, String> env;
  final List<SchedDaemon> daemons = <SchedDaemon>[];
  final List<SchedClient> clients = <SchedClient>[];
  final List<Process> children = <Process>[];

  /// [budgetMb]: this machine's budget there; null: none (slots alone).
  Future<SchedDaemon> startDaemon({int slots = 2, int? budgetMb}) async {
    final SchedDaemon d = SchedDaemon(
      stateDir: Directory('${tmp.path}/heavy/sched'),
      environment: env,
      remotes: (String _) => const <Never>[],
      localSlots: slots,
      budgetUnlimited: budgetMb == null,
      localBudgetMb: budgetMb,
      compat: false,
      scanEvery: const Duration(milliseconds: 100),
    );
    await d.start();
    daemons.add(d);
    return d;
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('heavy_entry');
    Directory('${tmp.path}/heavy').createSync();
    Directory('${tmp.path}/plain').createSync();
    final File config = File('${tmp.path}/local-only.json')
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'workers': <Object?>[
            <String, Object?>{
              'name': 'self',
              'kind': 'local',
              'os': Platform.isWindows
                  ? 'windows'
                  : Platform.isMacOS
                  ? 'macos'
                  : 'linux',
            },
          ],
        }),
      );
    env = <String, String>{
      for (final MapEntry<String, String> e in Platform.environment.entries)
        if (!<String>{
          'CI',
          'FUSHI_HEAVY',
          'FUSHI_HEAVY_OFFLOAD',
          'FUSHI_HEAVY_CACHE',
          kHeavyLeaseEnv,
        }.contains(e.key))
          e.key: e.value,
      'FUSHI_HEAVY_DIR': '${tmp.path}/heavy',
      'FUSHI_DIST_CONFIG': config.path,
    };
  });

  tearDown(() async {
    for (final Process p in children) {
      p.kill();
    }
    children.clear();
    for (final SchedClient c in clients) {
      await c.close();
    }
    clients.clear();
    for (final SchedDaemon d in daemons) {
      await d.stop();
    }
    daemons.clear();
    // One a reconnect may have started by itself (sched_launch).
    await schedRetireExisting(environment: env);
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // A lock still closing on Windows; the OS temp cleaner gets it.
    }
  });

  Future<ProcessResult> run(List<String> args, String cwd) => Process.run(
    dart,
    // Exercise the source entry point as well, including package discovery.
    <String>[
      args.isNotEmpty && args.first == '--status' ? source : heavy,
      ...args,
    ],
    workingDirectory: cwd,
    environment: env,
    includeParentEnvironment: false,
  );

  test(
    'a command that is not offloadable runs here on a local grant',
    () async {
      await startDaemon();
      final ProcessResult r = await run(<String>[
        '--here=test',
        '--',
        'dart',
        '--version',
      ], '${tmp.path}/plain');
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
      expect('${r.stderr}', matches(RegExp(r'-> exit 0, slot \d+, waited')));
      final List<String> history = File(
        '${tmp.path}/heavy/history.jsonl',
      ).readAsLinesSync();
      expect(jsonDecode(history.last), containsPair('exit', 0));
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
        Directory('${tmp.path}/heavy'),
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
      final SchedDaemon d = await startDaemon();
      expect(
        d.debugWorld().nodes.first.measuredMb['analyze'],
        greaterThan(18000),
      );
      final String cwd = '${tmp.path}/plain';
      for (final String file in <String>['a.dart', 'b.dart']) {
        File('$cwd/$file').writeAsStringSync('void main() {}\n');
      }
      final ProcessResult r = await run(<String>[
        '--here=test',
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
                  '${tmp.path}/heavy/sched/tasks.jsonl',
                ).readAsLinesSync().last,
              )
              as Map<String, Object?>;
      expect(task['memMb'], 4096);
      expect(task['label'], contains('a.dart … [2 paths]'));
      final Map<String, Object?> record =
          jsonDecode(
                File('${tmp.path}/heavy/history.jsonl').readAsLinesSync().last,
              )
              as Map<String, Object?>;
      expect(record['bookMb'], 4096);
      expect(record['capMb'], 4096);
      expect(record['peakMb'], task['peakMb']);
      expect(record['peakMb'], isNot(4096));
      if (Platform.isWindows) expect(record['peakMb'], isPositive);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('an explicit cap past this machine\'s whole budget books the budget and '
      'runs here alone under the cap it asked for: it is not a run that can '
      'never start here (review of #5186, decision pr5186a)', () async {
    env['FUSHI_HEAVY_BUDGET_MB'] = '8192';
    final SchedDaemon d = await startDaemon(budgetMb: 8192);
    expect(d.debugWorld().nodes.first.memBudgetMb, 8192);
    final ProcessResult r = await run(<String>[
      '--here=test',
      '--cap-mb=10000',
      '--',
      'dart',
      '--version',
    ], '${tmp.path}/plain');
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
                '${tmp.path}/heavy/sched/tasks.jsonl',
              ).readAsLinesSync().last,
            )
            as Map<String, Object?>;
    expect(task['memMb'], 8192);
    final Map<String, Object?> record =
        jsonDecode(
              File('${tmp.path}/heavy/history.jsonl').readAsLinesSync().last,
            )
            as Map<String, Object?>;
    expect(record['exit'], 0);
    expect(record['bookMb'], 8192);
    expect(record['capMb'], 10000);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a dart test of a package goes to the scheduler as a test job; this '
      'machine runs its batch', () async {
    await startDaemon();
    final String mini = _miniCheckout(tmp, repoRoot);
    final ProcessResult r = await run(<String>[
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
    await startDaemon();
    final String mini = _miniCheckout(tmp, repoRoot);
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
    final Directory results = Directory('${tmp.path}/heavy/results');
    int remembered() => !results.existsSync()
        ? 0
        : results
              .listSync()
              .whereType<File>()
              .where((File f) => f.path.endsWith('.json'))
              .length;

    // The tree it started on is the one it ended on: remembered, and the
    // next identical run answers from it.
    final ProcessResult same = await run(<String>[
      '--here=test',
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
    final ProcessResult again = await run(<String>[
      '--here=test',
      '--',
      'dart',
      'test',
      'test/a_test.dart',
    ], mini);
    expect(again.exitCode, 0, reason: '${again.stdout}\n${again.stderr}');
    expect('${again.stdout}', contains('CACHED PASS'));

    // Other machines can do this one: a --here that does not say why keeps
    // nothing here, and nothing runs (BUG-6499).
    final ProcessResult pinned = await run(<String>[
      '--here',
      '--',
      'dart',
      'test',
      'test/edits_test.dart',
    ], mini);
    expect(pinned.exitCode, kHeavyUsageExit, reason: '${pinned.stderr}');
    expect('${pinned.stderr}', contains('--here=<why>'));

    // Its own test edits the checkout: green, but no verdict.
    final ProcessResult changed = await run(<String>[
      '--here=test',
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
    final ProcessResult gone = await run(<String>[
      '--here=test',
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
    final ProcessResult none = await run(<String>['--status'], tmp.path);
    expect(none.exitCode, 0);
    expect('${none.stdout}', contains('no scheduler running'));
    expect(File('${tmp.path}/heavy/sched/endpoint.json').existsSync(), isFalse);
    await startDaemon();
    final ProcessResult r = await run(<String>['--status'], tmp.path);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    expect('${r.stdout}', contains('node local:'));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'the console it was started from gone: the run ends with 78 and takes '
    'its command with it',
    () async {
      final SchedDaemon d = await startDaemon();
      // A headless console of its own whose host is then killed -- what a
      // stopped tool call does; stdout / stderr go to a file, as an agent's
      // pipes do.
      final Process host = await Process.start(
        'conhost.exe',
        <String>[
          '--headless',
          'cmd.exe',
          '/c',
          dart,
          heavy,
          '--',
          'ping',
          '-n',
          '300',
          '127.0.0.1',
          '>',
          '${tmp.path}/run.log',
          '2>&1',
        ],
        workingDirectory: '${tmp.path}/plain',
        environment: env,
        includeParentEnvironment: false,
      );
      children.add(host);
      unawaited(host.stdout.drain<void>());
      unawaited(host.stderr.drain<void>());
      await _until(
        () => d.debugWorld().running.isNotEmpty,
        timeout: const Duration(minutes: 2),
      );
      // The command itself has started (ping wrote its first line): only
      // then is it a run the caller's going ends. Killed between the grant
      // and the start, heavy does not start it at all and says only "the
      // caller is gone ... Not running it." (exit 78, no `-> exit` line):
      // the 2026-11-30 red of this test was that race, not a heavy bug.
      // The console's code page decides ping's bytes (GBK on a Chinese
      // Windows): read leniently.
      final File log = File('${tmp.path}/run.log');
      String logText() => log.existsSync()
          ? utf8.decode(log.readAsBytesSync(), allowMalformed: true)
          : '';
      await _until(
        () => logText()
            .split('\n')
            .any(
              (String l) =>
                  l.trim().isNotEmpty &&
                  !l.startsWith('heavy') &&
                  !l.startsWith('sched'),
            ),
        timeout: const Duration(minutes: 1),
      );
      Process.killPid(host.pid);
      // heavy writes history before it prints the exit line. Seeing the
      // record alone does not mean redirected stderr has reached run.log.
      final File history = File('${tmp.path}/heavy/history.jsonl');
      await _until(
        () =>
            logText().contains('-> exit 78') &&
            history.existsSync() &&
            history.readAsLinesSync().any(
              (String l) =>
                  (jsonDecode(l) as Map<String, Object?>)['exit'] == 78,
            ),
        timeout: const Duration(minutes: 1),
      );
      // The lease went with it.
      await _until(() => d.debugWorld().running.isEmpty);
    },
    // conhost.exe and console ownership exist on Windows only.
    testOn: 'windows',
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test('the scheduler going away while the run queues: it connects again, '
      'asks once more, still waits for the grant the gone scheduler gave '
      '(its holder keeps running), and runs once that ends', () async {
    final SchedDaemon d1 = await startDaemon(slots: 1);
    final SchedClient holder = await SchedClient.connect(
      purpose: 'holder',
      environment: env,
    );
    clients.add(holder);
    final SchedLease held = await holder.lease(
      SchedLeaseRequest(
        kind: HeavyKind.test,
        label: 'holder',
        cwd: tmp.path,
        worktreeRoot: null,
        bookMb: 1000,
        capMb: 1000,
        worktreeExclusive: false,
      ),
    );
    final Process p = await Process.start(
      dart,
      <String>[heavy, '--here=test', '--', 'dart', '--version'],
      workingDirectory: '${tmp.path}/plain',
      environment: env,
      includeParentEnvironment: false,
    );
    children.add(p);
    final StringBuffer err = StringBuffer();
    final Future<void> errDone = p.stderr
        .transform(utf8.decoder)
        .forEach(err.write);
    unawaited(p.stdout.drain<void>());
    bool exited = false;
    unawaited(p.exitCode.then((_) => exited = true));
    // Queued behind the holder.
    await _until(
      () => d1.debugWorld().jobs.length >= 2,
      timeout: const Duration(minutes: 2),
    );
    await d1.stop();
    daemons.remove(d1);
    try {
      await startDaemon(slots: 1);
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
      final ProcessResult s = await run(<String>['--status'], tmp.path);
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

Future<void> _until(
  bool Function() cond, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final Stopwatch sw = Stopwatch()..start();
  while (!cond()) {
    if (sw.elapsed > timeout) fail('condition not met within $timeout');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

/// The dart of the SDK running these tests (FLUTTER_ROOT), else the one on
/// PATH.
String _dartExecutable() {
  final String? root = Platform.environment['FLUTTER_ROOT'];
  if (root != null && root.isNotEmpty) {
    final File f = File(
      '$root/bin/cache/dart-sdk/bin/${Platform.isWindows ? 'dart.exe' : 'dart'}',
    );
    if (f.existsSync()) return f.path;
  }
  return 'dart';
}
