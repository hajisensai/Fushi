// Contract of the worker scripts that bind work on a checkout to its ssh
// session and to its own progress (tool/dist_test/worker_watch.sh,
// worker_proc.sh, worker_kill.sh, worker_slot.sh), run for real under bash
// with commands that hang.
//
// 2026-11-29: prepares stuck on a dead connection were found 17-37 minutes
// old with CPU at 0, a dozen of them as children of init after their
// coordinators were gone, each one's detached heartbeat keeping the checkout
// lock fresh -- the machine answered "in use" to every later run.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_worker_config.dart';
import '../helpers/dist_worker_scripts.dart';

const String _runA = '20261129-120000-aaaa';
const String _runB = '20261129-120001-bbbb';

/// Git Bash on Windows (never the WSL `bash.exe` System32 may put first),
/// `bash` elsewhere.
String _bash() {
  if (!Platform.isWindows) return 'bash';
  final String exec =
      '${Process.runSync('git', <String>['--exec-path']).stdout}'.trim();
  final String root = File(exec).parent.parent.parent.path;
  return '$root/bin/bash.exe';
}

/// The program this test runs in (`flutter_tester`, `dart`), as a process
/// listing names it.
String _ownProgram() {
  final String name = Platform.resolvedExecutable
      .replaceAll(r'\', '/')
      .split('/')
      .last;
  return name.toLowerCase().endsWith('.exe')
      ? name.substring(0, name.length - 4)
      : name;
}

void main() {
  late Directory home;
  late String bash;

  /// A checkout laid out like a worker's: the scripts under
  /// fushi/tool/dist_test, the state under .git/fushi-dist.
  late String checkout;
  late String state;
  late String tool;

  setUp(() {
    bash = _bash();
    home = Directory.systemTemp.createTempSync('dist_watch_');
    checkout = '${home.path.replaceAll(r'\', '/')}/work';
    Directory(checkout).createSync();
    final ProcessResult init = Process.runSync('git', <String>[
      'init',
      '-q',
      checkout,
    ]);
    expect(init.exitCode, 0, reason: '${init.stderr}');
    state = '$checkout/.git/fushi-dist';
    Directory(state).createSync(recursive: true);
    // 只列本文件自己直接执行（watch / kill / slot）或 source（proc）的脚本；
    // 它们 source 或 `bash x.sh` 执行的同伴由夹具按真实引入关系补齐（如 slot
    // 执行 kill、kill 再 source proc）。
    tool = '$checkout/fushi/$distWorkerScriptsDir';
    for (final String f in <String>[
      'worker_watch.sh',
      'worker_kill.sh',
      'worker_slot.sh',
      'worker_proc.sh',
    ]) {
      installWorkerScript(f, Directory(checkout));
    }
  });

  tearDown(() {
    // Whatever a failed test left running.
    Process.runSync(bash, <String>[
      '$tool/worker_kill.sh',
    ], environment: workerScriptEnv());
    try {
      home.deleteSync(recursive: true);
    } on FileSystemException {
      // A process that is still going holds a file (Windows): the next
      // run's temp cleanup takes it.
    }
  });

  void lock(String run) {
    Directory('$state/lock').createSync(recursive: true);
    File('$state/lock/owner').writeAsStringSync('$run\n');
  }

  bool locked() => Directory('$state/lock').existsSync();

  bool alive(String pid) =>
      Process.runSync(bash, <String>[
        '-c',
        'kill -0 $pid',
      ], environment: workerScriptEnv()).exitCode ==
      0;

  String read(String name) => File('$state/$name').readAsStringSync().trim();

  Future<void> until(bool Function() done, {int seconds = 30}) async {
    final Stopwatch sw = Stopwatch()..start();
    while (!done()) {
      if (sw.elapsed.inSeconds >= seconds) fail('not within $seconds s');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// `worker_watch.sh <state> prepare bash -c <command>`, one look a second.
  Future<ProcessResult> watch(
    String command, {
    Map<String, String> env = const <String, String>{},
  }) => Process.run(
    bash,
    <String>['$tool/worker_watch.sh', state, 'prepare', 'bash', '-c', command],
    environment: workerScriptEnv(<String, String>{
      'DIST_WATCH_TICK': '1',
      'DIST_TENURE': _runA,
      ...env,
    }),
  );

  /// A command that names its phase, leaves a grandchild and hangs.
  String hang(String phase) =>
      'echo "$phase" > "\$DIST_WATCH_PHASE"; echo started; '
      'sleep 300 & echo \$! > "$state/grandchild"; sleep 300';

  group('worker_watch.sh', () {
    // Review of #4872: the watch took whoever owned the lock as it started
    // for its run, so a prepare whose lock was taken over went on as the
    // new owner's. It works for the run the caller names (DIST_TENURE),
    // registered as the holder before it looks.
    test(
      'works only for the run it is told: a lock that is another run\'s '
      'refuses the step before the command starts, and no holder stays',
      () async {
        lock(_runB);
        ProcessResult r = await watch('echo ran > "$state/ran"');
        expect(r.exitCode, 2);
        expect(
          '${r.stderr}',
          contains('slot is not locked by $_runA (it is $_runB\'s now)'),
        );
        expect(File('$state/ran').existsSync(), isFalse);
        expect(File('$state/holder').existsSync(), isFalse);
        expect(read('lock/owner'), _runB);
      },
    );

    // Second review of #4872: the owner check comes after the holder entry
    // (worker_proc.sh wp_claim), so a taker that moves the lock aside and
    // then finds no holder can never meet a step that already passed its
    // check. Here the owner file is a FIFO: reading it waits until this
    // test writes, so the holder entry is looked at while the step is
    // exactly at its check.
    test('the holder is on record before the lock is checked', () async {
      Directory('$state/lock').createSync(recursive: true);
      final ProcessResult fifo = Process.runSync(bash, <String>[
        '-c',
        'mkfifo "$state/lock/owner"',
      ], environment: workerScriptEnv());
      expect(fifo.exitCode, 0, reason: '${fifo.stderr}');
      final Future<ProcessResult> step = watch('echo ran');
      await until(() => File('$state/holder').existsSync());
      final bool before = File('$state/holder').existsSync();
      // Lets the check read run A and go on.
      Process.runSync(bash, <String>[
        '-c',
        'echo $_runA > "$state/lock/owner"',
      ], environment: workerScriptEnv());
      final ProcessResult r = await step;
      expect(before, isTrue, reason: 'nobody on record during the check');
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect('${r.stdout}', contains('ran'));
    });

    test(
      'passes a command through: output, exit code, the lock kept',
      () async {
        lock(_runA);
        final ProcessResult r = await watch('echo one; sleep 2; echo two');
        expect(r.exitCode, 0, reason: '${r.stderr}');
        expect('${r.stdout}', allOf(contains('one'), contains('two')));
        expect(locked(), isTrue);
        expect(File('$state/holder').existsSync(), isFalse);
      },
    );

    test(
      'a failed command keeps its exit code and says why on stderr',
      () async {
        lock(_runA);
        final ProcessResult r = await watch(
          'echo "3 60 flutter sdk" > "\$DIST_WATCH_PHASE"; sleep 2; '
          'echo "error: this worker runs Flutter 1, pinned 2" >&2; exit 3',
        );
        expect(r.exitCode, 3);
        expect(
          '${r.stderr}'.trim().split('\n').last,
          'error: prepare (flutter sdk) failed (exit 3): '
          'error: this worker runs Flutter 1, pinned 2',
        );
      },
    );

    test('the command keeps its SIGPIPE: the watch ignoring the signal for '
        'its own writes is not inherited', () async {
      // Inherited, a writer whose reader left would get EPIPE and print an
      // error instead of ending quietly on the signal (128 + 13).
      const String probe =
          'yes | head -n 1 > /dev/null; echo "yes=\${PIPESTATUS[0]}"';
      final ProcessResult direct = Process.runSync(bash, <String>[
        '-c',
        probe,
      ], environment: workerScriptEnv());
      if (!'${direct.stdout}'.contains('yes=141')) {
        // This test process itself hands SIGPIPE on ignored (an ssh session
        // does not): nothing to tell apart here.
        markTestSkipped('SIGPIPE is already ignored in this process tree');
        return;
      }
      lock(_runA);
      final ProcessResult r = await watch(probe);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect('${r.stdout}', contains('yes=141'));
    });

    test('a phase without progress is killed with its whole process group, '
        'the lock released, exit 76 and the phase named', () async {
      lock(_runA);
      final Stopwatch sw = Stopwatch()..start();
      // 1 s without output or CPU time (4 s where CPU cannot be read).
      final ProcessResult r = await watch(hang('1 200 pub get'));
      expect(r.exitCode, kDistWorkerStalledExit, reason: '${r.stderr}');
      expect(sw.elapsed, lessThan(const Duration(seconds: 40)));
      final String last = '${r.stderr}'.trim().split('\n').last;
      expect(last, startsWith('stalled: prepare (pub get) made no progress'));
      expect(distWorkerSaidStalled(1, '${r.stderr}'), isTrue);
      expect(locked(), isFalse, reason: 'the next run takes it at once');
      expect(alive(read('grandchild')), isFalse);
      expect(File('$state/holder').existsSync(), isFalse);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
      'a phase past its ceiling is killed even while it keeps printing',
      () async {
        lock(_runA);
        final ProcessResult r = await watch(
          'echo "200 3 warm native-asset hooks" > "\$DIST_WATCH_PHASE"; '
          'while :; do echo tick; sleep 1; done',
        );
        expect(r.exitCode, kDistWorkerStalledExit, reason: '${r.stderr}');
        expect(
          '${r.stderr}'.trim().split('\n').last,
          'stalled: prepare (warm native-asset hooks) ran past its 3s '
          'ceiling and was killed',
        );
        expect(locked(), isFalse);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('steady output keeps a phase alive far past its stall limit, and '
        'only that gives the lock its heartbeat', () async {
      lock(_runA);
      // `touch -t [[CC]YY]MMDDhhmm`: the form GNU and BSD touch share.
      String two(int n) => n.toString().padLeft(2, '0');
      final DateTime then = DateTime.now().subtract(
        const Duration(minutes: 10),
      );
      Process.runSync(bash, <String>[
        '-c',
        'touch -t ${then.year}${two(then.month)}${two(then.day)}'
            '${two(then.hour)}${two(then.minute)} "$state/lock"',
      ], environment: workerScriptEnv());
      final DateTime old = Directory('$state/lock').statSync().modified;
      // 10 s of output every half second under a 1 s stall limit (4 s where
      // the group's CPU time cannot be read): ten times the limit, and still
      // two and a half times the fourfold one. A longer run proves nothing
      // more and only costs the shard its seconds.
      final ProcessResult r = await watch(
        'echo "1 200 native/fushi_fsrs" > "\$DIST_WATCH_PHASE"; '
        'for i in \$(seq 1 20); do echo "Compiling \$i"; sleep 0.5; done',
      );
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect('${r.stdout}', contains('Compiling 20'));
      expect(locked(), isTrue);
      expect(
        Directory('$state/lock').statSync().modified.difference(old),
        greaterThan(const Duration(minutes: 5)),
      );
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
      'a lock another run took meanwhile is not released by the watch',
      () async {
        lock(_runA);
        final ProcessResult r = await watch(
          'echo $_runB > "$state/lock/owner"; ${hang('1 200 pub get')}',
        );
        expect(r.exitCode, kDistWorkerStalledExit);
        expect(read('lock/owner'), _runB);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'the session gone: the command is killed, the lock released (77)',
      () async {
        lock(_runA);
        // `head -n 1` reads the first line and leaves: the watch's next
        // write (its report, every second here) finds the pipe closed, as
        // it finds an ssh channel whose coordinator was killed.
        final ProcessResult r = await Process.run(
          bash,
          <String>[
            '-c',
            'bash "$tool/worker_watch.sh" "$state" prepare bash -c '
                '\'${hang('200 200 pub get')}\' | head -n 1; '
                'echo "watch=\${PIPESTATUS[0]}"',
          ],
          environment: workerScriptEnv(<String, String>{
            'DIST_WATCH_TICK': '1',
            'DIST_WATCH_REPORT': '1',
            'DIST_TENURE': _runA,
          }),
        );
        expect('${r.stdout}', contains('watch=77'), reason: '${r.stderr}');
        expect(locked(), isFalse);
        expect(alive(read('grandchild')), isFalse);
        expect(File('$state/holder').existsSync(), isFalse);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });

  group('worker_proc.sh heartbeat of a batch', () {
    // Every work here is a step of run A on its lock (worker_proc.sh
    // wp_claim): the runners export DIST_TENURE=A.
    setUp(() => lock(_runA));

    test('a work for a run whose lock is another\'s is refused before it '
        'starts (wp_claim), and leaves no holder', () async {
      lock(_runB);
      File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
wp_work_begin "\$1" run
echo started
''');
      final ProcessResult r = await Process.run(bash, <String>[
        '$checkout/runner.sh',
        state,
      ], environment: workerScriptEnv());
      expect(r.exitCode, 2);
      expect('${r.stdout}', isNot(contains('started')));
      expect('${r.stderr}', contains('slot is not locked by $_runA'));
      expect(File('$state/holder').existsSync(), isFalse);
    });

    test(
      'the session gone: the script gets HUP and its trap ends the work',
      () async {
        lock(_runA);
        File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
state=\$1
sleep 300 &
pid=\$!
echo "\$pid" > "\$state/child"
trap 'wp_kill "\$pid"; wp_work_end "\$state"; exit 143' TERM INT HUP
wp_work_begin "\$state" run
wp_holder "\$state" run "\$pid"
wait "\$pid"
''');
        // stderr is the session; `true` leaves at once.
        final ProcessResult r = await Process.run(
          bash,
          <String>[
            '-c',
            'bash "$checkout/runner.sh" "$state" 2>&1 > /dev/null | true; '
                'echo "runner=\${PIPESTATUS[0]}"',
          ],
          environment: workerScriptEnv(<String, String>{
            'DIST_ALIVE_EVERY': '1',
          }),
        );
        expect('${r.stdout}', contains('runner=143'), reason: '${r.stderr}');
        expect(alive(read('child')), isFalse);
        expect(File('$state/holder').existsSync(), isFalse);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('a batch that ended gives the session back at once: the heartbeat\'s '
        'sleep does not hold it open until its next beat', () async {
      lock(_runA);
      File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
wp_work_begin "\$1" run
sleep 1
wp_work_end "\$1"
echo done
''');
      final Stopwatch sw = Stopwatch()..start();
      // Process.run returns once stdout and stderr are closed by every
      // process that has them -- what sshd waits for too.
      final ProcessResult r = await Process.run(
        bash,
        <String>['$checkout/runner.sh', state],
        environment: workerScriptEnv(<String, String>{
          'DIST_ALIVE_EVERY': '60',
        }),
      );
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect('${r.stdout}', contains('done'));
      expect(sw.elapsed, lessThan(const Duration(seconds: 30)));
    }, timeout: const Timeout(Duration(minutes: 3)));

    test(
      'the work\'s child leads a process group of its own, and what it '
      'leaves running is ended once it exits (2026-12-02: a flutter_tester '
      'outlived its flutter tool on self-linux for a day and a half)',
      () async {
        File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
state=\$1
wp_spawn bash -c 'sleep 300 > /dev/null 2>&1 & echo \$! > "\$0/grandchild"; exit 0' "\$state" < /dev/null
pid=\$wp_child
wp_holder "\$state" run "\$pid"
wait "\$pid"
echo "rc=\$?"
wp_reap "\$pid"
''');
        final ProcessResult r = await Process.run(bash, <String>[
          '$checkout/runner.sh',
          state,
        ], environment: workerScriptEnv());
        expect('${r.stdout}', contains('rc=0'), reason: '${r.stderr}');
        expect('${r.stderr}', contains('ending what the work left running'));
        final String grandchild = read('grandchild');
        await until(() => !alive(grandchild), seconds: 20);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    /// A Windows process [pid] (a Windows pid, not an msys one) is running.
    bool windowsAlive(String pid) =>
        '${Process.runSync('tasklist', <String>['/FI', 'PID eq $pid', '/NH']).stdout}'
            .contains(RegExp('\\b$pid\\b'));

    test(
      'Windows: a program the work started is ended with the work even when '
      'its parent is long gone (its job; 2026-12-10: three flutter_testers '
      'sat on wight-win for six hours after their flutter tool, one holding '
      'build/native_assets/windows/sqlite3.dll, and every later build there '
      'failed)',
      () async {
        // powershell starts ping and exits: ping hangs off no tree, msys or
        // Windows -- a flutter_tester whose flutter tool is gone.
        File('$checkout/orphan.sh').writeAsStringSync(r'''
powershell.exe -NoProfile -Command '(Start-Process ping.exe -ArgumentList "-n 300 127.0.0.1" -WindowStyle Hidden -PassThru).Id' > "$1/orphan"
''');
        File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
state=\$1
wp_spawn env bash "$checkout/orphan.sh" "\$state" < /dev/null
pid=\$wp_child
wp_wait "\$pid"
echo "rc=\$?"
wp_reap "\$pid"
''');
        final ProcessResult r = await Process.run(bash, <String>[
          '$checkout/runner.sh',
          state,
        ], environment: workerScriptEnv());
        expect('${r.stdout}', contains('rc=0'), reason: '${r.stderr}');
        final String orphan = read('orphan');
        expect(orphan, matches(RegExp(r'^\d+$')), reason: '${r.stderr}');
        try {
          expect(
            '${r.stderr}',
            // ping, and the console host Start-Process gave it.
            matches(RegExp(r'ending what the work left running \(\d+ Windows')),
          );
          // wp_reap returns once its job is ended: no wait here.
          expect(windowsAlive(orphan), isFalse);
        } finally {
          Process.runSync('taskkill', <String>['/F', '/PID', orphan]);
        }
      },
      skip: Platform.isWindows ? null : 'Git Bash only',
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'Windows: the job lasts as long as the work, not as its first Windows '
      'process (an msys program that execs another, as `env` does, leaves '
      'its own at once)',
      () async {
        File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
state=\$1
wp_spawn env bash -c 'ping -n 3 127.0.0.1 > /dev/null; echo done > "\$0/done"' "\$state" < /dev/null
pid=\$wp_child
wp_wait "\$pid"
echo "rc=\$?"
wp_reap "\$pid"
''');
        final ProcessResult r = await Process.run(bash, <String>[
          '$checkout/runner.sh',
          state,
        ], environment: workerScriptEnv());
        expect('${r.stdout}', contains('rc=0'), reason: '${r.stderr}');
        expect(read('done'), 'done');
        expect('${r.stderr}', isNot(contains('no Windows job')));
        expect('${r.stderr}', isNot(contains('left running')));
      },
      skip: Platform.isWindows ? null : 'Git Bash only',
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'a partial progress line cannot swallow the worker memory verdict',
      () async {
        const String nonce = '00112233445566778899aabbccddeeff';
        File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
wp_work_begin "\$1" analyze
printf 'Analyzing fushi...   '
echo 13368 > "\$wp_peak_file"
echo "13056 13368" > "\$wp_peak_file.over"
wp_work_end "\$1" 0
wp_exit 0
''');
        final ProcessResult r = await Process.run(
          bash,
          <String>['$checkout/runner.sh', state],
          environment: workerScriptEnv(<String, String>{
            'DIST_EXIT_NONCE': nonce,
          }),
        );
        expect(r.exitCode, 0, reason: '${r.stderr}');
        final List<String> output = <String>[];
        final DistExitTail tail = DistExitTail(DistExitLine(nonce), output.add);
        const LineSplitter().convert(r.stdout as String).forEach(tail.add);
        expect(output, <String>['Analyzing fushi...   ']);
        expect(
          tail.marked,
          const DistExitStatus(code: 0, overCap: (capMb: 13056, seenMb: 13368)),
        );
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('the work ends by saying what it took (its peak, on stderr) and, in '
        'its exit line with the code, that it was ended past its ceiling '
        '(BUG-5993: the stderr line was lost, flutter\'s 0 went down as a '
        'verdict)', () async {
      const String nonce = '00112233445566778899aabbccddeeff';
      File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
wp_work_begin "\$1" run
echo 4321 > "\$wp_peak_file"
echo "4000 4321" > "\$wp_peak_file.over"
wp_over && echo over
wp_work_end "\$1" 0
ls "\$1" | grep -c '^peak' || true
wp_exit 0
''');
      final ProcessResult r = await Process.run(
        bash,
        <String>['$checkout/runner.sh', state],
        environment: workerScriptEnv(<String, String>{
          'DIST_ALIVE_EVERY': '60',
          'DIST_EXIT_NONCE': nonce,
        }),
      );
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final List<String> err = '${r.stderr}'.trim().split('\n');
      expect(err, contains('$kDistPeakMarker 4321'));
      expect('${r.stderr}', isNot(contains('over-cap')));
      final List<String> out = '${r.stdout}'.trim().split('\n');
      expect(out, <String>[
        'over',
        '0',
        '',
        '$kDistExitMarker $nonce 0 $kDistExitOverCapField=4000/4321',
      ], reason: 'its files are gone, the exit line is last');
      expect(
        DistExitLine(nonce).status(out.last),
        const DistExitStatus(code: 0, overCap: (capMb: 4000, seenMb: 4321)),
      );
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a work with no peak measured says so in its place: not sampled is '
        'never a missing line or a 0', () async {
      File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
wp_work_begin "\$1" run
wp_work_end "\$1"
''');
      final ProcessResult r = await Process.run(
        bash,
        <String>['$checkout/runner.sh', state],
        environment: workerScriptEnv(<String, String>{
          'DIST_ALIVE_EVERY': '60',
        }),
      );
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final List<String> err = '${r.stderr}'.trim().split('\n');
      expect(err, contains('$kDistPeakNoneMarker ended before a second look'));
      expect('${r.stderr}', isNot(contains(kDistPeakMarker)));
    }, timeout: const Timeout(Duration(minutes: 2)));

    /// Runs `wp_spawn <work>` as a batch does and returns its stderr.
    Future<String> sampled(String work) async {
      File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
state=\$1
wp_work_begin "\$state" run
wp_spawn $work < /dev/null
pid=\$wp_child
wp_wait "\$pid"
wp_reap "\$pid"
wp_work_end "\$state"
''');
      final ProcessResult r = await Process.run(
        bash,
        <String>['$checkout/runner.sh', state],
        // Past the first two seconds' 0.2 s looks, none for 30 s.
        environment: workerScriptEnv(<String, String>{
          'DIST_ALIVE_EVERY': '60',
          'DIST_MEM_EVERY': '30',
        }),
      );
      expect(r.exitCode, 0, reason: '${r.stderr}');
      return '${r.stderr}';
    }

    test(
      'the sampler looks again within its first two seconds and never keeps '
      'its first look: a work of a second reports what it took (macOS: its '
      'footprint, compressed memory included), one gone before the second '
      'look reports no peak (2026-12-02: "peak 1 MB" / "peak 6 MB" of short '
      'batches went down as measurements)',
      () async {
        // 300 MB of one letter at once, held long enough for a second look on
        // a busy machine (a look at a Mac's footprint takes a second there): perl allocates it in
        // one go (a shell string grows at ~40 MB/s on self-mac), and memory
        // that compressible is what macOS compresses first.
        final String big = await sampled(
          'perl -e \'\$x = "a" x (300 * 1024 * 1024); sleep 4\'',
        );
        final String peak = big
            .split('\n')
            .firstWhere(
              (String l) => l.startsWith(kDistPeakMarker),
              orElse: () => fail('no peak: $big'),
            );
        expect(
          int.parse(peak.substring(kDistPeakMarker.length).trim()),
          greaterThan(250),
          reason: big,
        );
        final String quick = await sampled('sleep 0.05');
        expect(quick, contains(kDistPeakNoneMarker), reason: quick);
        expect(quick, isNot(contains(kDistPeakMarker)), reason: quick);
      },
      skip: Platform.isWindows ? 'no process group memory in Git Bash' : null,
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('macOS measures a group by top\'s MEM (its physical footprint, '
        'compressed and swapped memory included), never by ps rss '
        '(2026-12-02: self-mac had 14.5 GB in its compressor, and ps put '
        'processes top saw at 926 MB and 1236 MB at 0 MB and 6 MB)', () async {
      final ProcessResult r = await Process.run(bash, <String>[
        '-c',
        '. "$tool/worker_proc.sh"; '
            "printf 'PGRP MEM\\n55671 926M\\n55671 3040K+\\n55671 1.5G-\\n"
            "99 5G\\n55671 1048576\\n' | wp_top_group_mb 55671",
      ], environment: workerScriptEnv());
      expect(r.exitCode, 0, reason: '${r.stderr}');
      // 926 + 3040/1024 + 1.5 * 1024 + 1 (bytes), not group 99's.
      expect('${r.stdout}'.trim(), '2465');
      final String proc = File('$tool/worker_proc.sh').readAsStringSync();
      final String darwin = RegExp(
        r'wp_group_mem_mb\(\) \{.*?Darwin\)(.*?);;',
        dotAll: true,
      ).firstMatch(proc)![1]!;
      expect(darwin, contains('top -l 1 -stats pgrp,mem'));
      expect(darwin, contains('wp_top_group_mb'));
      expect(darwin, isNot(contains('rss')));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
      'where the process memory cannot be read (Git Bash) the work says so '
      'instead of a peak',
      () async {
        final String err = await sampled('sleep 1');
        expect(
          err,
          contains('$kDistPeakNoneMarker process memory unreadable here'),
          reason: err,
        );
        expect(err, isNot(contains(kDistPeakMarker)), reason: err);
      },
      skip: Platform.isWindows ? null : 'Git Bash only',
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'the sampler keeps the peak of the work\'s process group and ends it '
      'past DIST_MEM_CAP_MB (2026-12-02: self-linux OOM-killed full analyzes '
      'instead), and the exit line says so even when the work exits 0 on '
      'its TERM as flutter test does (BUG-5993)',
      () async {
        const String nonce = '00112233445566778899aabbccddeeff';
        File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
state=\$1
wp_work_begin "\$state" run
wp_spawn bash -c 'trap "exit 0" TERM; x=\$(head -c 300000000 /dev/zero | tr "\\0" a); sleep 60 & wait' < /dev/null
pid=\$wp_child
wait "\$pid"
rc=\$?
echo "rc=\$rc"
wp_reap "\$pid"
wp_work_end "\$state" "\$rc"
wp_exit "\$rc"
''');
        final Stopwatch sw = Stopwatch()..start();
        final ProcessResult r = await Process.run(
          bash,
          <String>['$checkout/runner.sh', state],
          environment: workerScriptEnv(<String, String>{
            'DIST_ALIVE_EVERY': '60',
            'DIST_MEM_EVERY': '1',
            'DIST_MEM_CAP_MB': '100',
            'DIST_EXIT_NONCE': nonce,
          }),
        );
        // The work took the TERM and exited 0, as flutter test does.
        expect('${r.stdout}', contains('rc=0'), reason: '${r.stderr}');
        expect(r.exitCode, 0, reason: '${r.stderr}');
        expect(sw.elapsed, lessThan(const Duration(seconds: 40)));
        final DistExitStatus? said = DistExitLine(
          nonce,
        ).status('${r.stdout}'.trim().split('\n').last);
        expect(said?.code, 0, reason: '${r.stdout}');
        expect(said?.overCap?.capMb, 100, reason: '${r.stdout}');
        expect(said!.overCap!.seenMb, greaterThan(100));
        expect('${r.stderr}', contains(kDistPeakMarker));
      },
      // Git Bash cannot see the resident memory of the Windows programs it
      // starts (worker_proc.sh wp_group_mem_mb).
      skip: Platform.isWindows ? 'no process group memory in Git Bash' : null,
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('macOS available memory counts file-backed and purgeable pages '
        '(the kernel\'s own count), not only free + inactive + speculative '
        '(BUG-5917: a 16 GB self-mac read 8.5 GB while memory_pressure said '
        '81% free)', () async {
      String vmStat({required int inactive, required int file}) =>
          'Mach Virtual Memory Statistics: (page size of 16384 bytes)\n'
          'Pages free:                               20000.\n'
          'Pages active:                            300000.\n'
          'Pages inactive:                          $inactive.\n'
          'Pages speculative:                        10000.\n'
          'Pages wired down:                        150000.\n'
          'Pages purgeable:                          30000.\n'
          'File-backed pages:                       $file.\n'
          'Anonymous pages:                         200000.\n'
          'Pages stored in compressor:              100000.\n';
      Future<String> avail(String text) async {
        File('$checkout/vm.txt').writeAsStringSync(text);
        final ProcessResult r = await Process.run(bash, <String>[
          '-c',
          '. "$tool/worker_proc.sh"; wp_vm_stat_avail_mb < "$checkout/vm.txt"',
        ], environment: workerScriptEnv());
        expect(r.exitCode, 0, reason: '${r.stderr}');
        return '${r.stdout}'.trim();
      }

      // Page cache warm: free + speculative + file-backed + purgeable =
      // 560000 pages of 16 KB.
      expect(await avail(vmStat(inactive: 290000, file: 500000)), '8750');
      // Mostly inactive anonymous memory: free + inactive + speculative.
      expect(await avail(vmStat(inactive: 600000, file: 100000)), '9843');
    });

    group('memory admission (worker_proc.sh wp_mem_admit; 2026-12-02: '
        'self-mac / self-linux took nothing for 40 min beside another '
        'coordinator\'s slot)', () {
      // The machine's available memory, as the test says it is: the rule is
      // the same on every OS, only the reading differs (wp_mem_avail_mb).
      String runner(String body) =>
          '''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
wp_mem_avail_mb() { echo "\$FAKE_AVAIL"; }
$body
''';
      Map<String, String> env(int availMb, int needMb) => <String, String>{
        'DIST_ALIVE_EVERY': '60',
        'DIST_MEM_DIR': '$checkout/.mem',
        'FAKE_AVAIL': '$availMb',
        'DIST_MEM_NEED_MB': '$needMb',
        'DIST_MEM_FLOOR_MB': '1000',
      };

      test('an admitted work holds back what it has not taken yet, so a '
          'second admission cannot count that memory as free', () async {
        File(
          '$checkout/second.sh',
        ).writeAsStringSync(runner('wp_mem_admit; echo "second=\$?"'));
        File('$checkout/runner.sh').writeAsStringSync(
          runner('''
wp_work_begin "\$1" run
echo admitted
DIST_MEM_NEED_MB=5000 bash "$checkout/second.sh"
DIST_MEM_NEED_MB=4000 bash "$checkout/second.sh"
wp_work_end "\$1"
ls "\$DIST_MEM_DIR" | grep -c '^res' || true
'''),
        );
        final ProcessResult r = await Process.run(bash, <String>[
          '$checkout/runner.sh',
          state,
        ], environment: workerScriptEnv(env(8000, 3000)));
        expect(r.exitCode, 0, reason: '${r.stderr}');
        final List<String> out = '${r.stdout}'.trim().split('\n');
        // 8000 available, 3000 held by the first, 1000 kept free.
        expect(out, <String>['admitted', 'second=1', 'second=0', '1']);
        expect(
          '${r.stderr}',
          contains('$kDistMemShortMarker 5000 8000 3000 1000'),
        );
        // Each admission says what it could have granted, itself not
        // counted (BUG-6441): 7000 before the first, 4000 beside it.
        expect(
          '${r.stderr}'
              .split('\n')
              .where((String l) => l.startsWith(kDistMemRoomMarker))
              .map((String l) => l.trim()),
          <String>['$kDistMemRoomMarker 7000', '$kDistMemRoomMarker 4000'],
        );
      }, timeout: const Timeout(Duration(minutes: 2)));

      test('a work the machine cannot give its estimate exits before it '
          'starts anything, and says why', () async {
        File('$checkout/runner.sh').writeAsStringSync(
          runner('''
wp_work_begin "\$1" run
echo started
'''),
        );
        final ProcessResult r = await Process.run(bash, <String>[
          '$checkout/runner.sh',
          state,
        ], environment: workerScriptEnv(env(8000, 7500)));
        expect(r.exitCode, kDistMemShortExit);
        expect('${r.stdout}', isNot(contains('started')));
        expect('${r.stderr}'.trim(), '$kDistMemShortMarker 7500 8000 0 1000');
        expect(File('$state/holder').existsSync(), isFalse);
      }, timeout: const Timeout(Duration(minutes: 2)));

      // Decision infra-sched-remote-limit-vs-admission: the scheduler's
      // limit came from the RAM, the admission from what is available.
      test('what the machine would have with no fushi work (mem_idle_mb, '
          'what the scheduler holds a batch to): available now plus what '
          'the live reservations have taken; dead or stale ones add '
          'nothing', () async {
        Directory('$checkout/.mem').createSync(recursive: true);
        final ProcessResult gone = await Process.run(bash, <String>[
          '-c',
          'echo \$\$',
        ], environment: workerScriptEnv());
        final String dead = '${gone.stdout}'.trim();
        File(
          '$checkout/.mem/res.$dead',
        ).writeAsStringSync('$dead 1 6000 4000 9999999999\n');
        File('$checkout/runner.sh').writeAsStringSync(
          runner('''
start=\$(wp_start \$\$)
echo "\$\$ \$start 6000 2500 9999999999" > "\$DIST_MEM_DIR/res.live"
echo "\$\$ \$start 6000 3000 1" > "\$DIST_MEM_DIR/res.stale"
wp_mem_idle_mb
ls "\$DIST_MEM_DIR" | grep -c '^res'
'''),
        );
        final ProcessResult r = await Process.run(bash, <String>[
          '$checkout/runner.sh',
        ], environment: workerScriptEnv(env(5000, 0)));
        expect(r.exitCode, 0, reason: '${r.stderr}');
        expect('${r.stdout}'.trim().split('\n'), <String>[
          '7500',
          '3',
        ], reason: 'read only: the next admission drops the dead');
      }, timeout: const Timeout(Duration(minutes: 2)));

      test('a reservation whose owner is gone, or that nobody renewed, '
          'holds nothing back', () async {
        Directory('$checkout/.mem').createSync(recursive: true);
        final ProcessResult gone = await Process.run(bash, <String>[
          '-c',
          'echo \$\$',
        ], environment: workerScriptEnv());
        final String dead = '${gone.stdout}'.trim();
        File(
          '$checkout/.mem/res.$dead',
        ).writeAsStringSync('$dead 1 6000 0 9999999999\n');
        File('$checkout/runner.sh').writeAsStringSync(
          runner('''
start=\$(wp_start \$\$)
echo "\$\$ \$start 6000 0 1" > "\$DIST_MEM_DIR/res.stale"
wp_mem_admit; echo "rc=\$?"
ls "\$DIST_MEM_DIR" | grep '^res' || true
'''),
        );
        final ProcessResult r = await Process.run(bash, <String>[
          '$checkout/runner.sh',
          state,
        ], environment: workerScriptEnv(env(8000, 6000)));
        final List<String> out = '${r.stdout}'.trim().split('\n');
        expect(out.first, 'rc=0', reason: '${r.stderr}');
        expect(out.skip(1), hasLength(1), reason: 'only its own: $out');
      }, timeout: const Timeout(Duration(minutes: 2)));
    });

    test('a work child a signal ended leaves no shell report on the work\'s '
        'stderr, only its exit status (2026-12-02: bash 3.2 on self-mac '
        'wrote "Terminated: 15" lines into it)', () async {
      // The work says it runs before it is signalled, and holds on in a
      // builtin: Git Bash drops a TERM that meets the exec between wp_spawn's
      // subshell and the work (kill says 0, 12 of 360 here), and a guess at
      // when that is over (it was `sleep 1`) is wrong on a loaded machine --
      // the work then ran to its end, rc=0.
      File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
up="$checkout/up"; mkfifo "\$up"
wp_spawn bash -c 'mkfifo "\$0.hold"; echo up > "\$0"; read -r -t 60 _ <> "\$0.hold"' "\$up" < /dev/null
pid=\$wp_child
read -r _ < "\$up"
kill -TERM -- -\$pid
wp_wait "\$pid"
echo "rc=\$?"
wp_reap "\$pid"
''');
      final ProcessResult r = await Process.run(bash, <String>[
        '$checkout/runner.sh',
      ], environment: workerScriptEnv());
      expect('${r.stdout}'.trim(), 'rc=143', reason: '${r.stderr}');
      expect('${r.stderr}'.trim(), isEmpty);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('every script waits for its children through wp_wait (or the same '
        'redirect where it does not source worker_proc.sh)', () {
      final RegExp bare = RegExp(r'^\s*(\{\s*)?(kill [^;]*;\s*)?wait\s');
      final List<String> found = <String>[];
      for (final FileSystemEntity e in Directory(
        distWorkerScriptsDir,
      ).listSync()) {
        if (!e.path.endsWith('.sh')) continue;
        final List<String> lines = File(e.path).readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final String l = lines[i];
          if (!l.contains(RegExp(r'\bwait\b')) ||
              l.trimLeft().startsWith('#')) {
            continue;
          }
          if (!bare.hasMatch(l)) continue;
          if (l.contains('wait "\$1" 2>/dev/null') ||
              l.contains('2>/dev/null') ||
              l.contains('> /dev/null 2>&1')) {
            continue;
          }
          found.add('${e.uri.pathSegments.last}:${i + 1}: ${l.trim()}');
        }
      }
      expect(found, isEmpty);
    });

    test('the probe line is the one the coordinator drops', () {
      expect(
        File('$distWorkerScriptsDir/worker_proc.sh').readAsStringSync(),
        contains("WP_ALIVE='$kDistAliveMarker'"),
      );
    });

    test('every script that works on a checkout binds itself the same way', () {
      for (final String f in <String>[
        'worker_run.sh',
        'worker_analyze.sh',
        'worker_build.sh',
        'worker_native.sh',
      ]) {
        final String text = File('$distWorkerScriptsDir/$f').readAsStringSync();
        expect(text, contains('wp_work_begin "\$state"'), reason: f);
        expect(text, contains('wp_work_end "\$state"'), reason: f);
        // No heartbeat of its own that could outlive it or the session.
        expect(text, isNot(contains('while sleep')), reason: f);
      }
      // The work's child is started by wp_spawn only (a process group of its
      // own, reaped by wp_reap): a bare `cmd &` + `$!` leaves it in the
      // script's group, where no group kill reaches what it leaves behind.
      for (final String f in <String>[
        'worker_run.sh',
        'worker_analyze.sh',
        'worker_build.sh',
        'worker_native.sh',
        'worker_watch.sh',
      ]) {
        final String text = File('$distWorkerScriptsDir/$f').readAsStringSync();
        // A test batch also stamps its owner before delegating to wp_spawn.
        // Match a command line, never the name in a comment.
        final String spawn = f == 'worker_run.sh'
            ? 'wp_spawn_batch'
            : 'wp_spawn';
        expect(
          text,
          contains(RegExp('^\\s*$spawn\\s+', multiLine: true)),
          reason: f,
        );
        expect(text, contains('wp_reap "'), reason: f);
        expect(
          text,
          isNot(contains(RegExp(r'^\s*(pid|child)=\$!', multiLine: true))),
          reason: '$f starts its child without wp_spawn',
        );
      }
      final String prepare = File(
        '$distWorkerScriptsDir/worker_prepare.sh',
      ).readAsStringSync();
      expect(prepare, contains('/worker_watch.sh" "\$state" prepare'));
      expect(prepare, isNot(contains('while sleep')));
      // Every `==>` step of the prepare names its limits.
      expect(
        prepare,
        isNot(
          contains(RegExp(r'^\s*echo "==> (?!ready|\$1")', multiLine: true)),
        ),
      );
    });
  });

  // BUG-5973 (2026-12-08): a batch on self-mac lost its TMPDIR halfway
  // (PathNotFoundException in its session directory). The checkout lock's
  // owner is a tenure every scheduler of one coordinator shares, so "the
  // lock is the caller's" let a second step onto a checkout that a live one
  // worked on; it overwrote the holder record, and its start-up sweep took
  // every tmp-* (and peak.*) for a killed batch's.
  group('one work per checkout (worker_proc.sh wp_claim, wp_sweep_dead)', () {
    setUp(() => lock(_runA));

    test('a second step of the same run is turned away busy while the first '
        'still works, and the first keeps its holder record; once the first '
        'is gone the step goes ahead', () async {
      File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
wp_work_begin "\$1" run
echo "started \$\$"
sleep "\${2:-0}"
wp_work_end "\$1" 0
''');
      final Process first = await Process.start(bash, <String>[
        '$checkout/runner.sh',
        state,
        '300',
      ], environment: workerScriptEnv());
      final StringBuffer firstOut = StringBuffer();
      first.stdout
          .transform(const SystemEncoding().decoder)
          .listen(firstOut.write);
      first.stderr.drain<void>().ignore();
      await until(() => firstOut.toString().contains('started'));
      final String holder = read('holder');
      final ProcessResult second = await Process.run(bash, <String>[
        '$checkout/runner.sh',
        state,
      ], environment: workerScriptEnv());
      expect(second.exitCode, kDistShimBusy, reason: '${second.stderr}');
      expect('${second.stderr}', contains('busy: run (pid '));
      expect('${second.stderr}', contains('still works on this checkout'));
      expect('${second.stdout}', isNot(contains('started')));
      expect(read('holder'), holder, reason: 'the first one\'s record stays');
      // The first is ended (as the scheduler's reclaim does): its record
      // now names a process that is gone.
      Process.runSync(bash, <String>[
        '$tool/worker_kill.sh',
      ], environment: workerScriptEnv());
      await first.exitCode.timeout(const Duration(seconds: 30));
      File('$state/holder').writeAsStringSync('$holder\n');
      final ProcessResult third = await Process.run(bash, <String>[
        '$checkout/runner.sh',
        state,
      ], environment: workerScriptEnv());
      expect(third.exitCode, 0, reason: '${third.stderr}');
      expect('${third.stdout}', contains('started'));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('the start-up sweep removes only what a work that is gone left: a '
        'live batch\'s temp directory and peak files stay, whatever their '
        'name says', () async {
      File('$checkout/sweep.sh').writeAsStringSync(r'''
. "$1/worker_proc.sh"
d=$2/sweep
mkdir -p "$d"
sleep 300 &
live=$!
bash -c 'exit 0' &
dead=$!
wait "$dead"
mkdir "$d/tmp-$live" "$d/tmp-$dead" "$d/tmp-$$" "$d/tmp-$live-reused"
# A suite may leave a directory closed to its own account.
mkdir -p "$d/tmp-$dead/disk/lost+found/x"
chmod 000 "$d/tmp-$dead/disk/lost+found"
printf 'pid=%s start=%s started=0\n' "$live" "$(wp_start "$live")" \
  > "$d/tmp-$live/.fushi-batch"
# The same pid as a live process, the start time of another: gone.
printf 'pid=%s start=%s started=0\n' "$live" "not-its-start" \
  > "$d/tmp-$live-reused/.fushi-batch"
touch "$2/peak.$live" "$2/peak.$live.over" "$2/peak.$dead" "$2/peak.$dead.none"
wp_sweep_dead "$d" tmp- report
wp_sweep_dead "$2" peak.
echo "live=$live dead=$dead self=$$"
ls "$d"
ls "$2" | grep '^peak'
kill "$live"
''');
      final ProcessResult r = await Process.run(bash, <String>[
        '$checkout/sweep.sh',
        tool,
        state,
      ], environment: workerScriptEnv());
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final List<String> out = '${r.stdout}'.trim().split('\n');
      final Map<String, String> ids = <String, String>{
        for (final String w in out.first.split(' '))
          w.split('=').first: w.split('=').last,
      };
      final String live = ids['live']!;
      final String dead = ids['dead']!;
      final String self = ids['self']!;
      expect(out.skip(1), <String>[
        'tmp-$live',
        'peak.$live',
        'peak.$live.over',
      ]);
      final String err = '${r.stderr}';
      for (final String gone in <String>[
        'tmp-$dead',
        'tmp-$self',
        'tmp-$live-reused',
      ]) {
        expect(
          err,
          contains('$kDistSweptMarker $state/sweep/$gone (by pid $self; '),
        );
      }
      expect(err, isNot(contains('sweep/tmp-$live ')));
      expect(err, contains('its process is gone'));
    });

    test('what rm cannot enter is opened and removed again; a link never: '
        'chmod -R would follow it', () async {
      File('$checkout/rmtmp.sh').writeAsStringSync(r'''
. "$1/worker_proc.sh"
cd "$2"
mkdir real
# Git Bash copies instead unless told.
MSYS=winsymlinks:lnk ln -s real link
[ -L link ] || exit 9
rm() { [ -n "$opened" ] || return 1; command rm "$@"; }
chmod() { opened=1; echo "chmod $*"; }
opened=
wp_rm_tmp link
echo "link $? $([ -L link ] && echo stays)"
opened=
wp_rm_tmp real
echo "real $? $([ -d real ] || echo gone)"
''');
      final ProcessResult r = await Process.run(bash, <String>[
        '$checkout/rmtmp.sh',
        tool,
        state,
      ], environment: workerScriptEnv());
      expect('${r.stdout}'.trim().split('\n'), <String>[
        'link 1 stays',
        'chmod -R u+rwX real',
        'real 0 gone',
      ], reason: '${r.exitCode} ${r.stderr}');
    });

    // BUG-6274: run registration and sweep against a fake kernel.
    test('only registered members of the dead batch are signalled, never '
        'observers or reused process groups', () async {
      File('$checkout/users.sh').writeAsStringSync(r'''
set -e
. "$1/worker_proc.sh"
d=$2/users
mkdir -p "$d"
export TMPDIR="$d/tmp-99999991"
mkdir "$TMPDIR" "$d/tmp-99999992"
wp_windows() { return 1; }
wp_spawn() {
  wp_child=800
  env | grep '^FUSHI_BATCH_OWNER=' > "$TMPDIR/child"
}
wp_spawn_batch env true
py=$(wp_python)
run_fake() {
  $py -c '
import io, os, signal, subprocess, sys
src = sys.stdin.read()
sys.argv = sys.argv[1:]
root = os.path.dirname(sys.argv[1])
owner = open(root+"/child","rb").read().strip()
assert len(owner.split(b"=")[1]) == 32
table = {801:800, 802:800, 803:800, 804:804, 805:800}
commands = {802:"tail "+root+"/log", 803:"cat "+root+"/log"}
subprocess.check_output = lambda argv: b"".join(
    ("%d %d\n" % pair).encode() for pair in table.items())
os.getpgid = table.__getitem__
if hasattr(os,"pidfd_open"):
    del os.pidfd_open
signal.SIGKILL = 9
os.kill = lambda pid,sig: print("signal",pid,sig)
def read(path, mode):
    if path == sys.argv[1]:
        return original(path, mode)
    pid = int(path.split("/")[2])
    return io.BytesIO(b"TMPDIR="+os.fsencode(root)+b"\0"+(
        commands[pid].encode() if pid in commands else
        b"FUSHI_BATCH_OWNER=stale" if pid == 805 else owner)+b"\0")
original = open
sys.platform = "linux"
exec(src, {"open":read})
' "$@"
}
wp_python() { echo run_fake; }
wp_sweep_dead "$d" tmp- report
''');
      final ProcessResult r = await Process.run(bash, <String>[
        '$checkout/users.sh',
        tool,
        state,
      ], environment: workerScriptEnv());
      expect(r.exitCode, 0, reason: r.stderr.toString());
      expect(
        r.stdout.toString().trim(),
        'signal 801 9',
        reason: r.stderr.toString(),
      );
      for (final int id in <int>[802, 803, 805]) {
        expect(
          r.stderr.toString(),
          contains('leaving unverified pid $id alone'),
        );
      }
      expect(r.stderr.toString(), contains('ownership unknown'));
    });

    test('a prepare ends with its exit code and the step\'s nonce as the '
        'last stdout line, also one of its command\'s own 255; the command '
        'never sees the nonce; with none sent, no line (BUG-5974)', () async {
      const String nonce = '0123456789abcdef0123456789abcdef';
      final ProcessResult r = await watch(
        r'echo "ran nonce=${DIST_EXIT_NONCE:-}"; exit 255',
        env: <String, String>{'DIST_EXIT_NONCE': nonce},
      );
      expect(r.exitCode, 255, reason: '${r.stderr}');
      final List<String> out = '${r.stdout}'.trim().split('\n');
      expect(out, contains('ran nonce='));
      expect(out.last, '$kDistExitMarker $nonce 255');

      for (final String sent in <String>['', 'not-hex']) {
        final ProcessResult n = await watch(
          'echo ran; exit 3',
          env: <String, String>{'DIST_EXIT_NONCE': sent},
        );
        expect(n.exitCode, 3, reason: '${n.stderr}');
        expect('${n.stdout}', isNot(contains(kDistExitMarker)), reason: sent);
      }
    });
  });

  // Every scheduler generation installs develop's worker scripts on a
  // trusted machine (sched_worker_scripts.dart), so develop's scripts take
  // the calls of every generation still running (docs/agent/heavy-lease.md).
  // Second review of #4872: the new ones refused the calls of generation
  // 30 and before -- no DIST_TENURE, no commit for the prepare.
  group('callers of generation 30 and before', () {
    test('a watch with no DIST_TENURE works for the lock\'s owner, and for '
        'nobody on an unlocked checkout, as before', () async {
      lock(_runA);
      ProcessResult r = await watch(
        'echo ran',
        env: <String, String>{'DIST_TENURE': ''},
      );
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect('${r.stdout}', contains('ran'));
      expect(read('lock/owner'), _runA);
      Directory('$state/lock').deleteSync(recursive: true);
      r = await watch('echo ran', env: <String, String>{'DIST_TENURE': ''});
      expect(r.exitCode, 0, reason: '${r.stderr}');
    });

    test('a batch with no DIST_TENURE works as before', () async {
      lock(_runA);
      File('$checkout/runner.sh').writeAsStringSync('''
. "$tool/worker_proc.sh"
wp_work_begin "\$1" run
echo "started for \$DIST_TENURE"
wp_work_end "\$1"
''');
      final ProcessResult r = await Process.run(
        bash,
        <String>['$checkout/runner.sh', state],
        environment: workerScriptEnv(<String, String>{
          'DIST_ALIVE_EVERY': '60',
        }),
      );
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect('${r.stdout}', contains('started for $_runA'));
    });

    test('worker_prepare.sh with no commit (the caller checked it out) skips '
        'the checkout and prepares', () async {
      installWorkerScript('worker_prepare.sh', Directory(checkout));
      lock(_runA);
      File(
        '$checkout/fushi/.fvmrc',
      ).writeAsStringSync('{"flutter": "9.9.9"}\n');
      // Stand-ins: a flutter of another version (the prepare stops at its
      // first check, exit 3) and a git that says when it is asked to check
      // something out.
      final Directory bin = Directory('${home.path}/bin')..createSync();
      final String real =
          '${Process.runSync(bash, <String>['-c', 'command -v git'], environment: workerScriptEnv()).stdout}'
              .trim();
      File('${bin.path}/flutter').writeAsStringSync(
        '#!/usr/bin/env bash\necho "Flutter 0.0.0 • channel x"\n',
      );
      File('${bin.path}/git').writeAsStringSync(
        '#!/usr/bin/env bash\n'
        '[ "\$1" = checkout ] && echo "git checkout ran" >&2\n'
        'exec "$real" "\$@"\n',
      );
      Process.runSync(bash, <String>[
        '-c',
        'chmod +x "\$1"/flutter "\$1"/git',
        '-',
        bin.path,
      ], environment: workerScriptEnv());
      final ProcessResult r = await Process.run(
        bash,
        <String>[
          '-c',
          r'b=$1; command -v cygpath > /dev/null && b=$(cygpath -u "$b"); '
              r'PATH="$b:$PATH" exec bash "$0"',
          '$tool/worker_prepare.sh',
          bin.path.replaceAll(r'\', '/'),
        ],
        environment: workerScriptEnv(<String, String>{'DIST_WATCH_TICK': '1'}),
      );
      expect(r.exitCode, 3, reason: '${r.stdout}\n${r.stderr}');
      expect('${r.stderr}', contains("this worker runs Flutter '0.0.0'"));
      expect('${r.stdout}', isNot(contains('==> checkout')));
      expect('${r.stderr}', isNot(contains('git checkout ran')));
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('worker_kill.sh', () {
    /// A watch whose output goes to a file (nothing tells it the session is
    /// gone), hanging in a phase with a long limit.
    Future<Process> leftBehind() async {
      lock(_runA);
      final Process p = await Process.start(
        bash,
        <String>[
          '-c',
          'bash "$tool/worker_watch.sh" "$state" prepare bash -c '
              '\'${hang('900 900 pub get')}\' > "$state/out.log" 2>&1',
        ],
        environment: workerScriptEnv(<String, String>{
          'DIST_WATCH_TICK': '1',
          'DIST_TENURE': _runA,
        }),
      );
      await until(
        () =>
            File('$state/holder').existsSync() &&
            File('$state/grandchild').existsSync() &&
            read('grandchild').isNotEmpty,
      );
      return p;
    }

    test(
      'ends a prepare a run that is gone left behind, process group and all',
      () async {
        final Process p = await leftBehind();
        final String grandchild = read('grandchild');
        expect(alive(grandchild), isTrue);
        final ProcessResult r = Process.runSync(bash, <String>[
          '$tool/worker_kill.sh',
        ], environment: workerScriptEnv());
        expect(r.exitCode, 0, reason: '${r.stderr}');
        // 挂死兜底，不是预算：等的是 watch 进程真的退出。Windows 本机满载批次里
        // （#5075 门，193 个 suite 同批）Git Bash 起 taskkill / ps 都慢，20 秒等不到
        // 而单跑 3 秒；用例超时 2 分钟，这里给到 90 秒。
        await p.exitCode.timeout(const Duration(seconds: 90));
        expect(alive(grandchild), isFalse);
        expect(File('$state/holder').existsSync(), isFalse);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('a work child that is gone with its group still alive: the group is '
        'ended (the script was killed outright, the tool exited, a tester '
        'stayed)', () async {
      File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
state=\$1
wp_spawn bash -c 'sleep 300 > /dev/null 2>&1 & echo \$! > "\$0/grandchild"; exit 0' "\$state" < /dev/null
pid=\$wp_child
wp_holder "\$state" run "\$pid"
wait "\$pid"
''');
      // The runner ends without wp_reap / wp_work_end, as if it had been
      // killed: its holder record names a child that is gone.
      final ProcessResult r = await Process.run(bash, <String>[
        '$checkout/runner.sh',
        state,
      ], environment: workerScriptEnv());
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final String grandchild = read('grandchild');
      if (Platform.isWindows) {
        // The work's job (wp_spawn) ends with its script: nothing stays
        // for worker_kill.sh, which still clears the record.
        await until(() => !alive(grandchild), seconds: 20);
      } else {
        expect(alive(grandchild), isTrue);
      }
      expect(File('$state/holder').existsSync(), isTrue);
      final ProcessResult k = Process.runSync(bash, <String>[
        '$tool/worker_kill.sh',
      ], environment: workerScriptEnv());
      expect(k.exitCode, 0, reason: '${k.stderr}');
      await until(() => !alive(grandchild), seconds: 20);
      expect(File('$state/holder').existsSync(), isFalse);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a holder whose start time is another process\'s is not touched '
        '(a reused pid)', () async {
      final Process bystander = await Process.start(bash, <String>[
        '-c',
        'echo \$\$ > "$state/bystander"; exec sleep 120',
      ], environment: workerScriptEnv());
      await until(() => File('$state/bystander').existsSync());
      await until(() => read('bystander').isNotEmpty);
      final String pid = read('bystander');
      File(
        '$state/holder',
      ).writeAsStringSync('$pid 12345 prepare $pid 12345\n');
      // A pid file from before the holder record: only trusted when the
      // command line still is a worker script or its test tree.
      File('$state/run.pid').writeAsStringSync('$pid\n');
      final ProcessResult r = Process.runSync(bash, <String>[
        '$tool/worker_kill.sh',
      ], environment: workerScriptEnv());
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(alive(pid), isTrue);
      expect(File('$state/holder').existsSync(), isFalse);
      Process.runSync(bash, <String>[
        '-c',
        'kill -KILL $pid',
      ], environment: workerScriptEnv());
      await bystander.exitCode;
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('worker_slot.sh', () {
    ProcessResult take(String run, {String grace = '120'}) => Process.runSync(
      bash,
      <String>['$tool/worker_slot.sh', 'take', checkout, run, '0'],
      environment: workerScriptEnv(<String, String>{
        'DIST_HOLDER_GRACE': grace,
      }),
    );

    test('between two steps nobody works on the checkout: the busy line says '
        'so, and it is the only line', () {
      lock(_runA);
      final ProcessResult r = take(_runB);
      expect(r.exitCode, kDistShimBusy);
      expect(
        '${r.stderr}'.trim(),
        matches(
          RegExp(
            '^busy: in use by dist_test run $_runA '
            r'\(between steps, last heartbeat \d+s ago\)$',
          ),
        ),
      );
    });

    test('a run that is turned away is told who has the checkout', () async {
      lock(_runA);
      final Process holder = await Process.start(bash, <String>[
        '-c',
        '. "$tool/worker_proc.sh"; wp_holder "$state" prepare; '
            // `; :` keeps bash from exec'ing the sleep: under Git Bash an
            // exec'd process is a new Windows process with a new start time.
            'echo "300 1800 pub get" > "$state/watch.phase"; sleep 60; :',
      ], environment: workerScriptEnv());
      await until(() => File('$state/watch.phase').existsSync());
      final ProcessResult r = take(_runB);
      expect(r.exitCode, kDistShimBusy);
      expect(
        '${r.stderr}',
        matches(
          RegExp(
            'busy: in use by dist_test run $_runA '
            r"\(prepare at 'pub get', pid \d+ alive, last progress \d+s ago\)",
          ),
        ),
      );
      holder.kill();
      await holder.exitCode;
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('the lock of a prepare that is dead is taken over after the grace, '
        'not after the 15 minutes of a silent lock', () async {
      lock(_runA);
      // A process that is gone: its pid with any start time.
      final ProcessResult gone = Process.runSync(bash, <String>[
        '-c',
        'echo \$\$',
      ], environment: workerScriptEnv());
      File(
        '$state/holder',
      ).writeAsStringSync('${'${gone.stdout}'.trim()} 12345 prepare\n');
      expect(take(_runB).exitCode, kDistShimBusy, reason: 'within the grace');
      expect(read('lock/owner'), _runA);
      await Future<void>.delayed(const Duration(seconds: 2));
      final ProcessResult r = take(_runB, grace: '1');
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(read('lock/owner'), _runB);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a prepare of a snapshot from before 2026-11-29 whose ssh session is '
        'gone is ended before the lock is judged; one still in its session '
        'is left alone', () async {
      lock(_runA);
      // Like the old worker_prepare.sh: a bare pid file, a child, and no
      // tie to the session that started it.
      File('$checkout/worker_prepare.sh').writeAsStringSync('''
echo \$\$ > "$state/prepare.pid"
sleep 300 &
echo \$! > "$state/grandchild"
wait
''');
      final Process old = await Process.start(bash, <String>[
        '$checkout/worker_prepare.sh',
      ], environment: workerScriptEnv());
      await until(
        () =>
            File('$state/grandchild').existsSync() &&
            read('grandchild').isNotEmpty,
      );
      ProcessResult ask(String sessionComm) => Process.runSync(
        bash,
        <String>['$tool/worker_slot.sh', 'take', checkout, _runB, '0'],
        environment: workerScriptEnv(<String, String>{
          'DIST_SESSION_COMM': sessionComm,
        }),
      );
      // Its own bash counts as the session: attached, nothing happens.
      ProcessResult r = ask('bash');
      expect(r.exitCode, kDistShimBusy);
      expect(alive(read('prepare.pid')), isTrue);
      // So does an ancestor further up -- this test's own process, which
      // on Windows is only found on the Windows parent chain.
      r = ask(_ownProgram());
      expect(r.exitCode, kDistShimBusy);
      expect('${r.stdout}', isNot(contains('ended')));
      expect(alive(read('prepare.pid')), isTrue);
      // No such ancestor up to init: orphaned.
      final String pid = read('prepare.pid');
      final String grandchild = read('grandchild');
      r = ask('no-such-session-process');
      expect('${r.stdout}', contains('ended an orphaned prepare.sh'));
      expect(alive(pid), isFalse);
      expect(alive(grandchild), isFalse);
      expect(File('$state/prepare.pid').existsSync(), isFalse);
      // The lock it kept fresh is still the other run's until it is stale.
      expect(r.exitCode, kDistShimBusy);
      expect(read('lock/owner'), _runA);
      await old.exitCode;
    }, timeout: const Timeout(Duration(minutes: 2)));

    /// A batch like a snapshot's from before 2026-11-29 on this checkout:
    /// no pid file, a heartbeat detached from the script, a test tree.
    void oldBatch({String begin = ''}) {
      File('$tool/worker_run.sh').writeAsStringSync('''
state=\$1
$begin
( while sleep 1; do touch -c "\$state/lock"; echo beat >> "\$state/beats"; done ) &
echo \$! > "\$state/heartbeat"
sleep 300 &
echo \$! > "\$state/tree"
echo \$\$ > "\$state/script"
wait
''');
    }

    Future<void> started() => until(
      () =>
          File('$state/script').existsSync() &&
          read('script').isNotEmpty &&
          File('$state/beats').existsSync(),
    );

    test(
      'an orphaned batch whose pid file is long gone is found by its working '
      'directory: script, detached heartbeat and test tree are ended, and '
      'the lock is no longer kept fresh',
      () async {
        lock(_runA);
        oldBatch();
        // Started and left: the script is a child of init, as after its
        // coordinator's ssh session went.
        final ProcessResult left = await Process.run(
          bash,
          <String>[
            '-c',
            '(bash tool/dist_test/worker_run.sh "$state" '
                '> /dev/null 2>&1 < /dev/null &)',
          ],
          workingDirectory: '$checkout/fushi',
          environment: workerScriptEnv(),
        );
        expect(left.exitCode, 0, reason: '${left.stderr}');
        await started();
        expect(
          Directory(
            state,
          ).listSync().where((FileSystemEntity e) => e.path.endsWith('.pid')),
          isEmpty,
        );
        // The real session name: nothing in this test stands in for it.
        final ProcessResult r = Process.runSync(bash, <String>[
          '$tool/worker_slot.sh',
          'take',
          checkout,
          _runB,
          '0',
        ], environment: workerScriptEnv());
        expect('${r.stdout}', contains('ended an orphaned run.sh'));
        for (final String f in <String>['script', 'heartbeat', 'tree']) {
          expect(alive(read(f)), isFalse, reason: f);
        }
        expect(r.exitCode, kDistShimBusy);
        expect(read('lock/owner'), _runA);
        final int beats = File('$state/beats').readAsLinesSync().length;
        await Future<void>.delayed(const Duration(seconds: 3));
        expect(File('$state/beats').readAsLinesSync().length, beats);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('the script that works on the checkout right now is never taken for '
        'an orphan, whatever its session looks like', () async {
      lock(_runA);
      oldBatch(begin: '. "$tool/worker_proc.sh"; wp_holder "\$state" run');
      final Process batch = await Process.start(
        bash,
        <String>['tool/dist_test/worker_run.sh', state],
        workingDirectory: '$checkout/fushi',
        environment: workerScriptEnv(),
      );
      await started();
      final ProcessResult r = Process.runSync(
        bash,
        <String>['$tool/worker_slot.sh', 'take', checkout, _runB, '0'],
        environment: workerScriptEnv(<String, String>{
          'DIST_SESSION_COMM': 'no-such-session-process',
        }),
      );
      expect(r.exitCode, kDistShimBusy);
      expect('${r.stdout}', isNot(contains('ended')));
      for (final String f in <String>['script', 'heartbeat', 'tree']) {
        expect(alive(read(f)), isTrue, reason: f);
      }
      Process.runSync(bash, <String>[
        '$tool/worker_kill.sh',
      ], environment: workerScriptEnv());
      Process.runSync(bash, <String>[
        '-c',
        'kill -KILL ${read('heartbeat')} ${read('tree')}',
      ], environment: workerScriptEnv());
      await batch.exitCode;
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a dead batch does not hand the lock over early: its coordinator '
        'may be about to run the next one', () async {
      lock(_runA);
      final ProcessResult gone = Process.runSync(bash, <String>[
        '-c',
        'echo \$\$',
      ], environment: workerScriptEnv());
      File(
        '$state/holder',
      ).writeAsStringSync('${'${gone.stdout}'.trim()} 12345 run\n');
      await Future<void>.delayed(const Duration(seconds: 2));
      final ProcessResult r = take(_runB, grace: '1');
      expect(r.exitCode, kDistShimBusy);
      expect('${r.stderr}', contains('run, pid'));
      expect('${r.stderr}', contains('dead'));
      expect(read('lock/owner'), _runA);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
