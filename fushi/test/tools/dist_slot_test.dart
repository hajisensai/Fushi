// Contract of tool/dist_test/worker_slot.sh: who has a worker checkout. The
// scheduler daemon takes a checkout's lock once and keeps it, so a take
// either gets the lock at once or is turned down busy (no queue, no yield).
// The script is run for real (bash) on a throwaway git checkout, alone and
// behind worker_shim.sh.

import 'dart:io';

import 'package:test/test.dart';

const String _slot = 'tool/dist_test/worker_slot.sh';
const String _shim = 'tool/dist_test/worker_shim.sh';
const String _runA = '20261115-120000-aaaa';
const String _runB = '20261115-120001-bbbb';

/// Git Bash on Windows (never the WSL `bash.exe` System32 may put first),
/// `bash` elsewhere.
String _bash() {
  if (!Platform.isWindows) return 'bash';
  final String exec =
      '${Process.runSync('git', <String>['--exec-path']).stdout}'.trim();
  final String root = File(exec).parent.parent.parent.path;
  return '$root/bin/bash.exe';
}

void main() {
  late Directory home;
  late String bash;
  late String checkout;

  setUp(() {
    bash = _bash();
    home = Directory.systemTemp.createTempSync('dist_slot_');
    checkout = '${home.path.replaceAll(r'\', '/')}/work';
    Directory(checkout).createSync();
    final ProcessResult init = Process.runSync('git', <String>[
      'init',
      '-q',
      checkout,
    ]);
    expect(init.exitCode, 0, reason: '${init.stderr}');
  });

  tearDown(() => home.deleteSync(recursive: true));

  ProcessResult slot(String verb, String run, [String? wait]) =>
      Process.runSync(bash, <String>[_slot, verb, checkout, run, ?wait]);

  Directory queue() => Directory('$checkout/.git/fushi-dist/queue');
  void age(String path) =>
      Process.runSync(bash, <String>['-c', 'touch -t 202001010000 "$path"']);
  int heartbeat() => Directory(
    '$checkout/.git/fushi-dist/lock',
  ).statSync().modified.millisecondsSinceEpoch;
  String owner() =>
      File('$checkout/.git/fushi-dist/lock/owner').readAsStringSync().trim();
  bool locked() => Directory('$checkout/.git/fushi-dist/lock').existsSync();

  test('exes: a capability counts when one of its programs is on PATH; '
      'arguments are checked', () {
    final ProcessResult r = Process.runSync(bash, <String>[
      _slot,
      'exes',
      'shell=no-such-program-x,bash',
      'gone=no-such-program-y',
      'tool=git',
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect('${r.stdout}'.trim(), 'exes=shell,tool');
    final ProcessResult none = Process.runSync(bash, <String>[
      _slot,
      'exes',
      'gone=no-such-program-y',
    ]);
    expect('${none.stdout}'.trim(), 'exes=');
    final ProcessResult bad = Process.runSync(bash, <String>[
      _slot,
      'exes',
      r'x=$(touch y)',
    ]);
    expect(bad.exitCode, 2);
  });

  test('a free checkout is taken at once; no queue is kept', () {
    final ProcessResult r = slot('take', _runA, '0');
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect('${r.stdout}', contains('locked'));
    expect(owner(), _runA);
    expect(queue().existsSync(), isFalse);
  });

  test('taken again by the run that has it: still its lock, heartbeat '
      'refreshed', () {
    expect(slot('take', _runA, '0').exitCode, 0);
    age('$checkout/.git/fushi-dist/lock');
    final int before = heartbeat();
    final ProcessResult again = slot('take', _runA, '0');
    expect(again.exitCode, 0, reason: '${again.stderr}');
    expect(owner(), _runA);
    expect(heartbeat(), greaterThan(before));
  });

  // 2026-12-04, review of #4869: this machine's schedulers take a slot
  // again under the same tenure after a step of it stalled and only its
  // local end was killed; the far end found its own owner and only touched
  // the lock, so the next batch ran next to what was left.
  test('reclaim: its own lock asked again ends the leftovers first; a plain '
      'refresh does not', () {
    final Directory scripts = Directory('${home.path}/scripts')..createSync();
    final String marker = '${home.path.replaceAll(r'\', '/')}/killed';
    File(
      '${scripts.path}/worker_kill.sh',
    ).writeAsStringSync('echo "\$DIST_CHECKOUT" >> "$marker"\n');
    ProcessResult take(String run, [String? mode]) => Process.runSync(
      bash,
      <String>[_slot, 'take', checkout, run, '0', ?mode],
      environment: <String, String>{
        'DIST_SCRIPTS': scripts.path.replaceAll(r'\', '/'),
      },
    );
    int kills() => File(marker).existsSync()
        ? File(
            marker,
          ).readAsLinesSync().where((String l) => l.isNotEmpty).length
        : 0;

    expect(take(_runA).exitCode, 0);
    expect(kills(), 1, reason: 'a lock newly taken ends what is left');
    expect(take(_runA).exitCode, 0);
    expect(kills(), 1, reason: 'a refresh touches nothing');
    final ProcessResult r = take(_runA, 'reclaim');
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(owner(), _runA);
    expect(kills(), 2, reason: 'a reclaim of its own lock ends the leftovers');
    // Another run's lock is never reclaimed: busy, nothing ended.
    final ProcessResult b = take(_runB, 'reclaim');
    expect(b.exitCode, 75);
    expect(kills(), 2);
    expect(take(_runA, 'steal').exitCode, 2);
  });

  // Review of #4869: a reclaim with no worker_kill.sh, or one that failed,
  // still answered "locked", and the next batch ran next to what was left.
  test('leftovers not ended: a reclaim is refused and keeps its lock, a new '
      'take is refused and lets it go', () {
    final Directory scripts = Directory('${home.path}/scripts')..createSync();
    ProcessResult take(String run, [String? mode]) => Process.runSync(
      bash,
      <String>[_slot, 'take', checkout, run, '0', ?mode],
      environment: <String, String>{
        'DIST_SCRIPTS': scripts.path.replaceAll(r'\', '/'),
      },
    );
    expect(
      take(_runA).exitCode,
      0,
      reason: 'no worker_kill.sh: nothing to end',
    );
    final ProcessResult none = take(_runA, 'reclaim');
    expect(none.exitCode, 2);
    expect('${none.stderr}', contains('no worker_kill.sh'));
    expect(owner(), _runA, reason: 'its own lock: the next take reclaims');

    final File kill = File('${scripts.path}/worker_kill.sh')
      ..writeAsStringSync('exit 3\n');
    final ProcessResult failed = take(_runA, 'reclaim');
    expect(failed.exitCode, 2);
    expect('${failed.stderr}', contains('worker_kill.sh failed (exit 3)'));
    expect(owner(), _runA);

    expect(slot('drop', _runA).exitCode, 0);
    final ProcessResult fresh = take(_runB);
    expect(fresh.exitCode, 2);
    expect(locked(), isFalse, reason: 'no run has a record of that lock');

    kill.writeAsStringSync('exit 0\n');
    expect(take(_runB).exitCode, 0);
    expect(take(_runB, 'reclaim').exitCode, 0);
    expect(owner(), _runB);
  });

  test('another run is turned down busy at once, whatever wait it asks', () {
    expect(slot('take', _runA, '0').exitCode, 0);
    final Stopwatch sw = Stopwatch()..start();
    final ProcessResult b = slot('take', _runB, '30');
    expect(b.exitCode, 75);
    expect(
      '${b.stderr}'.trim(),
      matches(
        RegExp(
          '^busy: in use by dist_test run $_runA '
          r'\(between steps, last heartbeat \d+s ago\)$',
        ),
      ),
    );
    expect(sw.elapsed.inSeconds, lessThan(20), reason: 'the wait is ignored');
    expect(owner(), _runA);
    expect(queue().existsSync(), isFalse);
  });

  test('a lock without a heartbeat for 15 minutes is taken over', () {
    expect(slot('take', _runA, '0').exitCode, 0);
    age('$checkout/.git/fushi-dist/lock');
    final ProcessResult b = slot('take', _runB, '0');
    expect(b.exitCode, 0, reason: '${b.stderr}');
    expect(owner(), _runB);
  });

  test('drop removes the run\'s ref and only the run\'s own lock', () {
    expect(slot('take', _runA, '0').exitCode, 0);
    final ProcessResult commit = Process.runSync('git', <String>[
      '-C',
      checkout,
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@t',
      'commit',
      '-q',
      '--allow-empty',
      '-m',
      'x',
    ]);
    expect(commit.exitCode, 0, reason: '${commit.stderr}');
    expect(
      Process.runSync('git', <String>[
        '-C',
        checkout,
        'update-ref',
        'refs/dist/$_runA',
        'HEAD',
      ]).exitCode,
      0,
    );
    expect(slot('drop', _runB).exitCode, 0);
    expect(owner(), _runA, reason: 'not B\'s lock');
    expect(slot('drop', _runA).exitCode, 0);
    expect(locked(), isFalse);
    expect(
      Process.runSync('git', <String>[
        '-C',
        checkout,
        'rev-parse',
        '--verify',
        '-q',
        'refs/dist/$_runA',
      ]).exitCode,
      isNot(0),
    );
  });

  test('arguments are checked before anything is touched', () {
    expect(slot('take', 'not-a-run', '0').exitCode, 2);
    expect(slot('take', _runA, 'x').exitCode, 2);
    expect(slot('steal', _runA).exitCode, 2);
    expect(slot('yield', _runA).exitCode, 2, reason: 'no yield any more');
    expect(
      Process.runSync(bash, <String>[
        _slot,
        'take',
        '${home.path.replaceAll(r'\', '/')}/nowhere',
        _runA,
        '0',
      ]).exitCode,
      2,
    );
    expect(locked(), isFalse);
  });

  group('behind worker_shim.sh', () {
    String workerHome() => home.path.replaceAll(r'\', '/');

    ProcessResult shim(String request) => Process.runSync(
      bash,
      <String>[_shim],
      environment: <String, String>{
        for (final MapEntry<String, String> e in Platform.environment.entries)
          if (e.key != 'SSH_ORIGINAL_COMMAND') e.key: e.value,
        'FUSHI_WORKER_HOME': workerHome(),
        'SSH_ORIGINAL_COMMAND': request,
      },
      includeParentEnvironment: false,
    );

    setUp(() {
      File('${home.path}/limits').writeAsStringSync('MIN_FREE_DISK_GB=0\n');
    });

    test('with slot.sh installed: lock held across asks, finish', () {
      File(_slot).copySync('${home.path}/slot.sh');
      final String hello = '${shim('hello').stdout}';
      expect(hello, contains('queue=yes'));
      expect(hello, contains('min_free_disk_gb=0'));

      final ProcessResult a = shim('lock 1 $_runA 0');
      expect(a.exitCode, 0, reason: '${a.stderr}');
      final ProcessResult b = shim('lock 1 $_runB 0');
      expect(b.exitCode, 75);
      expect('${b.stderr}', contains('in use by dist_test run $_runA'));
      // The scheduler asks again under its tenure: still its lock.
      expect(shim('lock 1 $_runA 0').exitCode, 0);
      expect(shim('lock 1 $_runA').exitCode, 0);
      expect(owner(), _runA);

      expect(shim('finish 1 $_runB').exitCode, 0);
      expect(owner(), _runA, reason: 'not B\'s lock');
      expect(shim('finish 1 $_runA').exitCode, 0);
      expect(locked(), isFalse);
      expect(shim('lock 1 $_runB 0').exitCode, 0);
      expect(owner(), _runB);
    });

    test('without slot.sh: the wait is accepted, finish releases', () {
      expect('${shim('hello').stdout}', contains('queue=no'));
      expect(shim('lock 1 $_runA 25').exitCode, 0);
      expect(shim('lock 1 $_runB 25').exitCode, 75);
      expect(owner(), _runA);
      expect(shim('finish 1 $_runA').exitCode, 0);
      expect(locked(), isFalse);
    });

    test('lock takes plain words only; yield is no verb any more', () {
      expect(shim('lock 1 $_runA soon').exitCode, 2);
      expect(shim('lock 1 $_runA 1 2').exitCode, 2);
      final ProcessResult y = shim('yield 1 $_runA');
      expect(y.exitCode, 2);
      expect('${y.stderr}', contains('not allowed: yield'));
    });
  });
}
