// Contract of tool/dist_test/worker_slot.sh: who has a worker checkout. The
// scheduler daemon takes a checkout's lock once and keeps it, so a take
// either gets the lock at once or is turned down busy (no queue, no yield).
// The script is run for real (bash) on a throwaway git checkout, alone and
// behind worker_shim.sh.

import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

const String _slot = 'tool/dist_test/worker_slot.sh';
final String _absSlot = File(_slot).absolute.path.replaceAll(r'\', '/');
const String _shim = 'tool/dist_test/worker_shim.sh';
const String _runA = '20261115-120000-aaaa';
const String _runB = '20261115-120001-bbbb';
const String _runC = '20261115-120002-cccc';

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

  /// The installed worker scripts slot.sh ends leftovers with
  /// (DIST_SCRIPTS): a worker_kill.sh that only notes each call in
  /// [killedLog], so no test ends anything real.
  late String scripts;
  late String killedLog;
  int kills() => File(killedLog).existsSync()
      ? File(
          killedLog,
        ).readAsLinesSync().where((String l) => l.isNotEmpty).length
      : 0;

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
    scripts = '${home.path.replaceAll(r'\', '/')}/scripts';
    killedLog = '${home.path.replaceAll(r'\', '/')}/killed';
    Directory(scripts).createSync();
    File(
      '$scripts/worker_kill.sh',
    ).writeAsStringSync('echo "\$DIST_CHECKOUT" >> "$killedLog"\n');
  });

  tearDown(() => home.deleteSync(recursive: true));

  Map<String, String> slotEnv([Map<String, String> more = const {}]) =>
      <String, String>{'DIST_SCRIPTS': scripts, ...more};

  ProcessResult slot(String verb, String run, [String? wait]) =>
      Process.runSync(bash, <String>[
        _slot,
        verb,
        checkout,
        run,
        ?wait,
      ], environment: slotEnv());

  /// A take with modes (reclaim, handover).
  ProcessResult take(
    String run, [
    List<String> modes = const <String>[],
    Map<String, String> env = const <String, String>{},
  ]) => Process.runSync(bash, <String>[
    _slot,
    'take',
    checkout,
    run,
    '0',
    ...modes,
  ], environment: slotEnv(env));

  /// Sets the lock's heartbeat [seconds] back.
  void idle(int seconds) => Process.runSync(bash, <String>[
    '-c',
    'touch -d "@\$(( \$(date +%s) - $seconds ))" '
        '"$checkout/.git/fushi-dist/lock"',
  ]);

  Directory queue() => Directory('$checkout/.git/fushi-dist/queue');
  void age(String path) =>
      Process.runSync(bash, <String>['-c', 'touch -t 202001010000 "$path"']);
  int heartbeat() => Directory(
    '$checkout/.git/fushi-dist/lock',
  ).statSync().modified.millisecondsSinceEpoch;
  String owner() =>
      File('$checkout/.git/fushi-dist/lock/owner').readAsStringSync().trim();
  bool locked() => Directory('$checkout/.git/fushi-dist/lock').existsSync();
  List<String> asides() => <String>[
    for (final FileSystemEntity e in Directory(
      '$checkout/.git/fushi-dist',
    ).listSync())
      if (e.path.contains('lock.aside')) e.path,
  ];

  /// `exes` with a home of its own: it starts the cache sweep there, not in
  /// the account the tests run under.
  ProcessResult exes(List<String> specs) => Process.runSync(
    bash,
    <String>[_slot, 'exes', ...specs],
    environment: slotEnv(<String, String>{
      'HOME': home.path.replaceAll(r'\', '/'),
    }),
  );

  test('exes: a capability counts when one of its programs is on PATH; '
      'arguments are checked', () {
    final ProcessResult r = exes(<String>[
      'shell=no-such-program-x,bash',
      'gone=no-such-program-y',
      'tool=git',
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect('${r.stdout}'.trim(), 'exes=shell,tool');
    final ProcessResult none = exes(<String>['gone=no-such-program-y']);
    expect('${none.stdout}'.trim(), 'exes=');
    expect(exes(<String>[r'x=$(touch y)']).exitCode, 2);
  });

  // 2026-12-24 (BUG-6402): the caches were only cleaned by a prepare, which a
  // worker short of disk never gets.
  test('exes starts the cache sweep, and does not wait for it', () async {
    final File ran = File('${home.path}/swept');
    File('$scripts/worker_cache.sh').writeAsStringSync(
      'sleep 2; echo "\$*" > "${ran.path.replaceAll(r'\', '/')}"\n',
    );
    expect('${exes(<String>['tool=git']).stdout}'.trim(), 'exes=tool');
    expect(ran.existsSync(), isFalse, reason: '探测不等清理');
    for (int i = 0; i < 200 && !ran.existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(ran.readAsStringSync().trim(), 'sweep');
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
    expect(take(_runA).exitCode, 0);
    expect(kills(), 1, reason: 'a lock newly taken ends what is left');
    expect(take(_runA).exitCode, 0);
    expect(kills(), 1, reason: 'a refresh touches nothing');
    final ProcessResult r = take(_runA, <String>['reclaim']);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(owner(), _runA);
    expect(kills(), 2, reason: 'a reclaim of its own lock ends the leftovers');
    // Another run's lock is never reclaimed: busy, nothing ended.
    final ProcessResult b = take(_runB, <String>['reclaim']);
    expect(b.exitCode, 75);
    expect(kills(), 2);
    expect(take(_runA, <String>['steal']).exitCode, 2);
  });

  // Review of #4869: a take with no worker_kill.sh, or one that failed,
  // still answered "locked", and the next batch ran next to what was left
  // (a new lock with none to run was let through until #4869's follow-up).
  test('leftovers not ended: a reclaim is refused and keeps its lock, a new '
      'take is refused and lets it go', () {
    final File kill = File('$scripts/worker_kill.sh');
    kill.deleteSync();
    final ProcessResult none = take(_runA);
    expect(none.exitCode, 2);
    expect('${none.stderr}', contains('no worker_kill.sh'));
    expect(locked(), isFalse, reason: 'no run has a record of that lock');

    kill.writeAsStringSync('exit 0\n');
    expect(take(_runA).exitCode, 0);
    kill.deleteSync();
    final ProcessResult gone = take(_runA, <String>['reclaim']);
    expect(gone.exitCode, 2);
    expect('${gone.stderr}', contains('no worker_kill.sh'));
    expect(owner(), _runA, reason: 'its own lock: the next take reclaims');

    kill.writeAsStringSync('exit 3\n');
    final ProcessResult failed = take(_runA, <String>['reclaim']);
    expect(failed.exitCode, 2);
    expect('${failed.stderr}', contains('worker_kill.sh failed (exit 3)'));
    expect(owner(), _runA);

    expect(slot('drop', _runA).exitCode, 0);
    final ProcessResult fresh = take(_runB);
    expect(fresh.exitCode, 2);
    expect('${fresh.stderr}', contains('what is left there was not ended'));
    expect(locked(), isFalse);

    kill.writeAsStringSync('exit 0\n');
    expect(take(_runB).exitCode, 0);
    expect(take(_runB, <String>['reclaim']).exitCode, 0);
    expect(owner(), _runB);
  });

  // BUG-5831: a lock kept between batches to stay warm turned another
  // machine's scheduler away busy until its owner's 10-minute idle release
  // (or 15 minutes without a heartbeat).
  test(
    'a lock taken with handover goes to another run once nobody worked '
    'on it for HOLDER_GRACE seconds; never before, never without consent',
    () {
      const Map<String, String> grace = <String, String>{
        'DIST_HOLDER_GRACE': '60',
      };
      expect(take(_runA, <String>['handover'], grace).exitCode, 0);
      expect(
        File('$checkout/.git/fushi-dist/lock/handover').existsSync(),
        isTrue,
      );
      final ProcessResult early = take(_runB, const <String>[], grace);
      expect(early.exitCode, 75, reason: 'worked on a moment ago');
      expect('${early.stderr}', contains('in use by dist_test run $_runA'));

      idle(90);
      final int before = kills();
      final ProcessResult b = take(_runB, <String>['handover'], grace);
      expect(b.exitCode, 0, reason: '${b.stderr}');
      expect(
        '${b.stdout}',
        contains('took the lock over from dist_test run $_runA'),
      );
      expect(owner(), _runB);
      expect(kills(), before + 1, reason: 'whatever was left there is ended');

      // Without consent the lock is the owner's until it is stale.
      expect(slot('drop', _runB).exitCode, 0);
      expect(take(_runA, const <String>[], grace).exitCode, 0);
      idle(600);
      expect(take(_runB, const <String>[], grace).exitCode, 75);
      // A refresh without handover takes the consent back.
      expect(take(_runA, <String>['handover'], grace).exitCode, 0);
      expect(take(_runA, const <String>[], grace).exitCode, 0);
      expect(
        File('$checkout/.git/fushi-dist/lock/handover').existsSync(),
        isFalse,
      );
      idle(600);
      expect(take(_runB, const <String>[], grace).exitCode, 75);
      expect(owner(), _runA);
    },
  );

  test('a lock taken with handover is never taken from a step that is at '
      'work (its holder alive), however long since the last heartbeat', () {
    expect(take(_runA, <String>['handover']).exitCode, 0);
    // The holder: this bash, alive while it asks for B's take.
    final ProcessResult r = Process.runSync(bash, <String>[
      '-c',
      '. tool/dist_test/worker_proc.sh; '
          'cd "$checkout" && wp_holder .git/fushi-dist run && '
          'touch -d "@\$(( \$(date +%s) - 600 ))" .git/fushi-dist/lock && '
          'bash "$_absSlot" take "$checkout" $_runB 0; echo "rc=\$?"',
    ], environment: slotEnv());
    expect('${r.stdout}', contains('rc=75'), reason: '${r.stderr}');
    expect('${r.stderr}', contains('in use by dist_test run $_runA'));
    expect(owner(), _runA);
    // Judged moved aside (review of #4872), and put back as it was: its
    // consent, its heartbeat, nothing left beside it.
    expect(
      File('$checkout/.git/fushi-dist/lock/handover').existsSync(),
      isTrue,
    );
    expect(
      DateTime.now().millisecondsSinceEpoch - heartbeat(),
      greaterThan(500 * 1000),
      reason: 'the move keeps the heartbeat it had',
    );
    expect(asides(), isEmpty);
  });

  // Second review of #4872: while a lock was moved aside to be judged its
  // spot was empty, another taker's plain mkdir got a lock of its own, and
  // the put back merged the moved one into it. Making and judging locks is
  // one taker at a time, under the takers' lock (flock on take.lock).
  // Third review: a mutex directory with a pid file let two takers in --
  // (a) when its holder had died and two takers cleared it at once, (b)
  // when a taker read it in the instant its holder let go and took the
  // next holder's for dead. A kernel lock has neither case.
  group('the takers\' lock', () {
    String state() => '$checkout/.git/fushi-dist';

    /// A dead process's pid.
    String deadPid() =>
        '${Process.runSync(bash, <String>['-c', r'echo $$']).stdout}'.trim();

    /// A `mv` in front of the real one that, while [pause] exists, stops a
    /// taker inside its critical part -- right before it moves a lock aside
    /// to judge it -- until `<pause>.go` exists (20 s at most). It says
    /// where it stopped in `<pause>.at`: its own pid and its taker's.
    late String pause;
    late String binPath;
    setUp(() {
      pause = '${home.path.replaceAll(r'\', '/')}/pause';
      final String real =
          '${Process.runSync(bash, <String>['-c', 'command -v mv']).stdout}'
              .trim();
      final Directory bin = Directory('${home.path}/bin')..createSync();
      File('${bin.path}/mv').writeAsStringSync(
        '#!/usr/bin/env bash\n'
        'case "\$2" in */lock.aside.*)\n'
        '  if [ -f "$pause" ]; then\n'
        '    echo "\$\$ \$PPID" > "$pause.at"\n'
        '    i=0\n'
        '    while [ ! -f "$pause.go" ] && [ \$i -lt 200 ]; do '
        'sleep 0.1; i=\$((i + 1)); done\n'
        '  fi ;;\n'
        'esac\n'
        'exec "$real" "\$@"\n',
      );
      Process.runSync(bash, <String>[
        '-c',
        'chmod +x "\$1"',
        '-',
        '${bin.path}/mv',
      ]);
      binPath = bin.path.replaceAll(r'\', '/');
    });

    /// A take by [run] with the stopping `mv` first on PATH.
    Future<Process> stoppable(String run) => Process.start(bash, <String>[
      '-c',
      r'b=$1; command -v cygpath > /dev/null && b=$(cygpath -u "$b"); '
          r'shift; PATH="$b:$PATH" exec bash "$@"',
      '-',
      binPath,
      _absSlot,
      'take',
      checkout,
      run,
      '0',
      'handover',
    ], environment: slotEnv(<String, String>{'DIST_HOLDER_GRACE': '60'}));

    Future<({int code, String out, String err, Duration took})> finish(
      Process p,
    ) async {
      final Stopwatch sw = Stopwatch()..start();
      final Future<String> out = p.stdout
          .transform(systemEncoding.decoder)
          .join();
      final Future<String> err = p.stderr
          .transform(systemEncoding.decoder)
          .join();
      final int code = await p.exitCode;
      return (code: code, out: await out, err: await err, took: sw.elapsed);
    }

    /// Starts B's take and waits until it is stopped inside its critical
    /// part; the pids of its `mv` and of B.
    Future<({Process b, List<String> pids})> stopB() async {
      expect(take(_runA, <String>['handover']).exitCode, 0);
      idle(600);
      File(pause).writeAsStringSync('');
      final Stopwatch sw = Stopwatch()..start();
      final Process b = await stoppable(_runB);
      while (!File('$pause.at').existsSync() ||
          File('$pause.at').readAsStringSync().trim().isEmpty) {
        expect(sw.elapsed, lessThan(const Duration(seconds: 20)));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      File(pause).deleteSync();
      return (
        b: b,
        pids: File('$pause.at').readAsStringSync().trim().split(' '),
      );
    }

    // (b): another taker meets one that is inside -- whatever it has or
    // has not written yet -- and is turned away busy, the lock untouched.
    test('a taker inside its critical part turns another away busy at once; '
        'the lock is not touched until it is done', () async {
      final ({Process b, List<String> pids}) stopped = await stopB();
      final Future<({int code, String out, String err, Duration took})> b =
          finish(stopped.b);
      final ({int code, String out, String err, Duration took}) c =
          await finish(await stoppable(_runC));
      expect(c.code, 75, reason: '${c.out}\n${c.err}');
      expect(c.err, contains('another run is taking the checkout over'));
      expect(c.took, lessThan(const Duration(seconds: 10)));
      expect(owner(), _runA);
      // B goes on and takes it over; C after it finds B's fresh lock.
      File('$pause.go').writeAsStringSync('');
      final ({int code, String out, String err, Duration took}) bDone = await b;
      expect(bDone.code, 0, reason: '${bDone.out}\n${bDone.err}');
      expect(owner(), _runB);
      final ({int code, String out, String err, Duration took}) again =
          await finish(await stoppable(_runC));
      expect(again.code, 75);
      expect(again.err, contains('in use by dist_test run $_runB'));
    }, timeout: const Timeout(Duration(minutes: 2)));

    // (a): a taker that died inside leaves nothing to clear and nobody to
    // judge: the kernel let go of its lock as it ended.
    test('a taker that died inside its critical part holds nothing: the '
        'next one gets in at once', () async {
      final ({Process b, List<String> pids}) stopped = await stopB();
      unawaited(stopped.b.stdout.drain<void>());
      unawaited(stopped.b.stderr.drain<void>());
      Process.runSync(bash, <String>[
        '-c',
        'kill -KILL ${stopped.pids.join(' ')}',
      ]);
      await stopped.b.exitCode;
      // The stopped mv's last `sleep 0.1` ends by itself.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final ({int code, String out, String err, Duration took}) c =
          await finish(await stoppable(_runC));
      expect(c.code, 0, reason: '${c.out}\n${c.err}');
      expect(c.out, contains('took the lock over from dist_test run $_runA'));
      expect(owner(), _runC);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a lock a taker moved aside and died with is put back for its owner, '
        'never dropped', () {
      expect(take(_runA).exitCode, 0);
      final String aside = '${state()}/lock.aside.${deadPid()}';
      Directory('${state()}/lock').renameSync(aside);
      final ProcessResult b = take(_runB);
      expect(b.exitCode, 75, reason: '${b.stdout}\n${b.stderr}');
      expect('${b.stdout}', contains('put back the lock'));
      expect(owner(), _runA);
      expect(asides(), isEmpty);
      // Its owner finds it its own again.
      expect(take(_runA).exitCode, 0);
      expect(owner(), _runA);
    });

    test('a lock moved aside is never merged into a lock that is there, nor '
        'dropped', () {
      expect(take(_runA).exitCode, 0);
      final String aside = '${state()}/lock.aside.${deadPid()}';
      Directory('${state()}/lock').renameSync(aside);
      // Another lock there all the same (none is made while one is aside,
      // under the mutex; this stands for the worst case).
      Directory('${state()}/lock').createSync();
      File('${state()}/lock/owner').writeAsStringSync('$_runB\n');
      final ProcessResult c = take(_runC);
      expect(c.exitCode, 75);
      expect(owner(), _runB);
      expect(File('$aside/owner').readAsStringSync().trim(), _runA);
      expect(
        Directory('${state()}/lock').listSync().where(
          (FileSystemEntity e) => e.path.contains('lock.aside'),
        ),
        isEmpty,
      );
    });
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
      File('${home.path}/worker_kill.sh').writeAsStringSync('exit 0\n');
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

    // BUG-5831: a step of a run whose lock went to another run between
    // batches must not run on the other run's checkout.
    test('handover: lock says so, and a step sent as a run is refused '
        'unless that run holds the lock', () {
      File(_slot).copySync('${home.path}/slot.sh');
      File('${home.path}/worker_kill.sh').writeAsStringSync('exit 0\n');
      expect('${shim('hello').stdout}', contains('handover=yes'));
      final ProcessResult a = shim('lock 1 $_runA 0 handover');
      expect(a.exitCode, 0, reason: '${a.stderr}');
      expect(
        File('$checkout/.git/fushi-dist/lock/handover').existsSync(),
        isTrue,
      );
      final ProcessResult other = shim('as $_runB run 1 1');
      expect(other.exitCode, 2);
      expect(
        '${other.stderr}',
        contains('slot is not locked by $_runB (it is $_runA'),
      );
      // Its owner gets past the owner check (and on to what the step
      // needs: no installed worker_run.sh here).
      final ProcessResult own = shim('as $_runA run 1 1');
      expect('${own.stderr}', isNot(contains('slot is not locked')));
      expect(shim('as $_runA kill 1').exitCode, 2);
      expect(shim('as nobody run 1 1').exitCode, 2);
      expect(shim('lock 1 $_runA 0 steal').exitCode, 2);
    });

    test('lock takes plain words only; yield is no verb any more', () {
      expect(shim('lock 1 $_runA soon').exitCode, 2);
      expect(shim('lock 1 $_runA 1 2').exitCode, 2);
      expect(shim('lock 1 $_runA 1 handover x').exitCode, 2);
      final ProcessResult y = shim('yield 1 $_runA');
      expect(y.exitCode, 2);
      expect('${y.stderr}', contains('not allowed: yield'));
    });
  });
}
