// tests-for-changes: tool/setup_steps.sh tool/setup_steps.ps1 tool/bootstrap.ps1 tool/bootstrap.sh tool/setup_worktree.ps1 tool/flutter_sdk_env.sh tool/flutter_sdk_env.ps1 ci/apply-patches.sh
// A setup that stood for 80 minutes left nothing that says at which step or
// what it waited for (BUG-7125): each step is on record while it runs, a lock
// says who holds it, and none of them starts through the Flutter SDK's
// launchers, which wait for the SDK's lock in silence.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart';
import '../../tool/test_flow/said_lock.dart';
import '../../tool/test_flow/setup_steps.dart';
import '../helpers/sdk_dart_executable.dart';

String _line(int second, Map<String, Object?> j) =>
    jsonEncode(<String, Object?>{'at': second * 1000, ...j});

DateTime _at(int second) => DateTime.fromMillisecondsSinceEpoch(second * 1000);

final List<String> _run = <String>[
  _line(0, <String, Object?>{'ev': 'setup', 'pid': 7, 'what': 'x.ps1'}),
  _line(1, <String, Object?>{'ev': 'step', 'step': 'pub get', 'on': 'pub.dev'}),
  _line(5, <String, Object?>{'ev': 'step', 'step': 'i18n', 'on': ''}),
  _line(6, <String, Object?>{'ev': 'wait', 'on': 'L, held by pid 9'}),
];

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('fushi_steps_'));
  tearDown(() => dir.deleteSync(recursive: true));

  void record(List<String> lines) => File('${dir.path}/$kSetupStepsPath')
    ..createSync(recursive: true)
    ..writeAsStringSync('${lines.join('\n')}\n');

  test('what a setup is at, since when, and what it waits for', () {
    expect(
      parseSetupSteps(_run.take(2))!.nowLine(_at(61)),
      'pub get for 1m0s (when slow, it waits for: pub.dev)',
    );
    final SetupRun run = parseSetupSteps(<String>[..._run, '{"at":70'])!;
    expect(
      run.nowLine(_at(126)),
      'i18n for 2m1s, 2m0s of it waiting for L, held by pid 9',
    );
    final SetupRun over = parseSetupSteps(<String>[
      ..._run,
      _line(66, <String, Object?>{'ev': 'waited'}),
      _line(70, <String, Object?>{'ev': 'done', 'exit': 0}),
    ])!;
    expect(over.nowLine(_at(80)), isNull);
    expect(over.exitCode, 0);
    expect(over.table(_at(80)), <String>[
      '    1m5s  i18n (1m0s of it waiting for a lock)',
      '    4.0s  pub get',
    ]);
  });

  test('a status tells of the setups going on, not of over or killed ones', () {
    record(_run);
    List<String> now({required bool alive}) => setupsNow(
      <String>[dir.path, '${dir.path}/none'],
      now: _at(126),
      alive: (int pid) => alive && pid == 7,
    );
    expect(now(alive: true).single, contains('2m6s so far: i18n for 2m1s'));
    expect(now(alive: false), isEmpty);
    record(<String>[
      ..._run,
      _line(70, <String, Object?>{'ev': 'done', 'exit': 1}),
    ]);
    expect(now(alive: true), isEmpty);
    expect(setupProcessAlive(pid), isTrue);
  });

  test('who watches one hears of each step as it begins and again of a long '
      'one', () {
    final List<String> said = <String>[];
    DateTime now = _at(7);
    final SetupWatch watch = SetupWatch(dir.path, said.add, clock: () => now)
      ..look();
    expect(said, isEmpty);
    record(_run);
    watch
      ..look()
      ..look();
    expect(said.map((String l) => l.trim()), <String>[
      '1.0s  pub get',
      '5.0s  i18n',
    ]);
    now = _at(67);
    watch.look();
    expect(said.last, startsWith('still at i18n for 1m2s, 1m1s of it waiting'));
    watch.look();
    expect(said, hasLength(3));
  });

  test('a lock someone has says who it is and goes on the record', () async {
    final String lockPath = '${dir.path}/a.lock';
    final File steps = File('${dir.path}/steps')..writeAsStringSync('');
    final File script = File('${dir.path}/holder.dart')
      ..writeAsStringSync('''
import 'dart:io';
import '${File('tool/test_flow/said_lock.dart').absolute.uri}';

void main() {
  final RandomAccessFile lock = File(r'$lockPath').openSync(mode: FileMode.append);
  lockSaying(lock, path: r'$lockPath', what: 'the thing');
  stdout.writeln('HELD');
  while (!File(r'$lockPath.go').existsSync()) {
    sleep(const Duration(milliseconds: 20));
  }
}
''');
    final Process holder = await Process.start(sdkDartExecutable(), <String>[
      script.path,
    ]);
    addTearDown(holder.kill);
    await holder.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .firstWhere((String l) => l == 'HELD');
    final List<String> said = <String>[];
    final RandomAccessFile lock = File(
      lockPath,
    ).openSync(mode: FileMode.append);
    addTearDown(lock.closeSync);
    lockSaying(
      lock,
      path: lockPath,
      what: 'the thing',
      environment: <String, String>{kSetupStepsEnv: steps.path},
      log: (String line) {
        said.add(line);
        // Only now does the other one let go; a file, since the wait that
        // follows blocks this isolate.
        File('$lockPath.go').writeAsStringSync('');
      },
    );
    expect(said, hasLength(2));
    expect(
      said.first,
      allOf(contains('the thing'), contains('holder.dart'), contains('pid ')),
    );
    expect(
      steps.readAsLinesSync().map(
        (String l) => (jsonDecode(l) as Map<String, Object?>)['ev'],
      ),
      <String>['wait', 'waited'],
    );
  });

  test('the scripts write what this reads', () async {
    final String root = dir.path.replaceAll(r'\', '/');
    final String tool = Directory(
      '../tool',
    ).absolute.path.replaceAll(r'\', '/');
    Future<SetupRun> ran(String exe, List<String> args) async {
      final ProcessResult r = await Process.run(
        exe,
        args,
        environment: <String, String>{kSetupStepsEnv: ''},
      );
      expect(r.exitCode, 3, reason: '${r.stdout}${r.stderr}');
      final SetupRun run = readSetupRun(dir.path)!;
      expect(run.steps.map((SetupStep s) => s.name), <String>[
        'one',
        r'two "q" \ ',
      ]);
      expect(run.steps.first.on, 'net');
      expect(run.what, 'me');
      expect(run.exitCode, isNot(0));
      expect(run.start.difference(DateTime.now()).inMinutes.abs(), lessThan(2));
      return run;
    }

    await ran(resolveBash(), <String>[
      '-c',
      'set -e; . "$tool/setup_steps.sh"; setup_begin "$root" me; '
          'setup_begin "$root" inner; '
          'setup_step one net; setup_step \'two "q" \\ \'; exit 3',
    ]);
    if (!Platform.isWindows) return;
    await ran('powershell', <String>[
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-Command',
      '. "$tool/setup_steps.ps1"; '
          '\$m = Start-SetupRecord -Root "$root" -What me; '
          '\$n = Start-SetupRecord -Root "$root" -What inner; '
          "Write-SetupStep one net; Write-SetupStep 'two \"q\" \\ '; "
          'Stop-SetupRecord -Mine \$n; Stop-SetupRecord -Mine \$m -ExitCode 1; exit 3',
    ]);
  });

  test('no step of a setup starts through a launcher of the Flutter SDK', () {
    String code(String path) => File('../$path')
        .readAsLinesSync()
        .where((String l) => !l.trimLeft().startsWith('#'))
        .join('\n');
    for (final String path in <String>[
      'tool/bootstrap.ps1',
      'tool/setup_worktree.ps1',
    ]) {
      expect(code(path), isNot(contains('dart.bat')), reason: path);
      expect(code(path), isNot(contains('& \$flutter pub')), reason: path);
      expect(code(path), contains('Get-FushiSdkDart'), reason: path);
    }
    expect(code('tool/bootstrap.sh'), isNot(contains(' flutter pub get)')));
    expect(code('tool/bootstrap.sh'), contains('fushi_flutter_tool pub get'));
    expect(code('ci/apply-patches.sh'), contains('fushi_bundled_dart'));
  });

  test('the flutter tool is started without its launcher, unless it has yet '
      'to be built', () async {
    final String tool = Directory(
      '../tool',
    ).absolute.path.replaceAll(r'\', '/');
    final String sdk = '${dir.path.replaceAll(r'\', '/')}/sdk';
    void script(String path, String says) {
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\necho "$says \$*"\n');
      if (!Platform.isWindows) {
        Process.runSync('chmod', <String>['+x', path]);
      }
    }

    script('$sdk/bin/flutter', 'launcher');
    script('$sdk/bin/cache/dart-sdk/bin/dart', 'dart');
    Future<String> start() async {
      final ProcessResult r = await Process.run(resolveBash(), <String>[
        '-c',
        'export FLUTTER_ROOT="$sdk"; . "$tool/flutter_sdk_env.sh"; '
            'PATH="\$(cd "$sdk/bin" && pwd):\$PATH"; fushi_flutter_tool pub get',
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      return '${r.stdout}'.trim();
    }

    expect(await start(), 'launcher pub get');
    File('$sdk/bin/cache/flutter_tools.snapshot').writeAsStringSync('');
    expect(
      await start(),
      'dart --packages=$sdk/packages/flutter_tools/.dart_tool/package_config.json '
      '$sdk/bin/cache/flutter_tools.snapshot pub get',
    );
  });

  test(
    'what runs in a setup takes no lock without saying what it waits for',
    () {
      for (final String path in <String>[
        'tool/gen_i18n.dart',
        'tool/patched_pub.dart',
        'tool/flutter_sdk_store.dart',
      ]) {
        final String source = File(path).readAsStringSync();
        expect(source, isNot(contains('FileLock.blocking')), reason: path);
        expect(source, contains('lockSaying('), reason: path);
      }
    },
  );
}
