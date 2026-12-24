// Contract of the dist worker config, the ssh hardening every connection
// carries and the process plumbing the scheduler's nodes share
// (docs/specs/2026-10-24-distributed-unit-tests.md §7.1).

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_proc.dart';
import '../../tool/sched/sched_worker_config.dart';
import '../../tool/test_flow/dist_plan.dart';
import '../../tool/test_flow/flutter_sdk_executables.dart';
import '../../tool/test_flow/step_processes.dart';
import '../../tool/test_flow/step_processes_windows.dart'
    show processHasConsole;
import '../helpers/sdk_dart_executable.dart';

void main() {
  test('every ssh call turns off agent / X11 / port forwarding', () {
    final String joined = kDistSshOptions.join(' ');
    for (final String option in <String>[
      'ForwardAgent=no',
      'ForwardX11=no',
      'ClearAllForwardings=yes',
      'PermitLocalCommand=no',
      'BatchMode=yes',
    ]) {
      expect(joined, contains('-o $option'));
    }
  });

  test('the console check sees the console flutter test runs in', () {
    // flutter_tester is started with a console of its own (or none needed
    // off Windows): its inherited-stdio steps share it.
    expect(processHasConsole(), isTrue);
  });

  test('test processes run without proxy variables, as on CI', () {
    expect(
      distTestEnvironment(<String, String>{
        'PATH': 'p',
        'HTTPS_PROXY': 'x',
        'http_proxy': 'x',
        'NO_PROXY': '127.0.0.1',
        'all_proxy': 'x',
      }),
      <String, String>{'PATH': 'p'},
    );
  });

  test('a concurrency cap lowers the configured one, never raises it', () {
    expect(distEffectiveConcurrency(null, null), isNull);
    expect(distEffectiveConcurrency(4, null), 4);
    expect(distEffectiveConcurrency(null, 2), 2);
    expect(distEffectiveConcurrency(4, 2), 2);
    expect(distEffectiveConcurrency(2, 4), 2);
  });

  test('the checked-in example config parses', () {
    final List<DistWorkerConfig> workers = readDistWorkers(
      File('tool/dist_test/workers.example.json').readAsStringSync(),
    );
    expect(
      workers.map((DistWorkerConfig w) => w.kind),
      containsAll(DistWorkerKind.values),
    );
    final DistWorkerConfig mac = workers.firstWhere(
      (DistWorkerConfig w) => w.kind != DistWorkerKind.local,
    );
    expect(mac.platform, DistPlatform.macos);
    expect(mac.workdir, 'fushi-dist/work');
    expect(mac.scratchDir, isNull);
    final DistWorkerConfig linux = workers.firstWhere(
      (DistWorkerConfig w) => w.name == 'self-linux',
    );
    expect(linux.scratchDir, '/var/tmp');
    expect(linux.slot(2).scratchDir, '/var/tmp');
  });

  test('scratchDir (BUG-5982): an absolute plain path, ssh-trusted only', () {
    DistWorkerConfig one(String kind, String scratch) => readDistWorkers(
      '{"workers": [{"name": "n", "kind": "$kind", "os": "linux", '
      '"host": "u@h", "scratchDir": "$scratch"}]}',
    ).single;
    expect(one('ssh-trusted', '/data/scratch').scratchDir, '/data/scratch');
    for (final String bad in <String>['rel/dir', '/a/../b', r'/a b', r'/$x']) {
      expect(
        () => one('ssh-trusted', bad),
        throwsA(isA<DistConfigError>()),
        reason: bad,
      );
    }
    expect(
      () => one('ssh-shim', '/data/scratch'),
      throwsA(isA<DistConfigError>()),
    );
    expect(
      () => readDistWorkers(
        '{"workers": [{"name": "n", "kind": "local", "os": "linux", '
        '"scratchDir": "/x"}]}',
      ),
      throwsA(isA<DistConfigError>()),
    );
  });

  group('rejects', () {
    void rejects(String json) => expect(
      () => readDistWorkers(json),
      throwsA(isA<DistConfigError>()),
      reason: json,
    );

    test('bad names, kinds, hosts, paths, env keys, duplicates', () {
      rejects(
        '{"workers": [{"name": "a b", "kind": "local", "os": "windows"}]}',
      );
      rejects('{"workers": [{"name": "a", "kind": "rdp", "os": "windows"}]}');
      rejects(
        '{"workers": [{"name": "a", "kind": "ssh-trusted", '
        '"os": "macos", "host": "host-without-user"}]}',
      );
      rejects(
        '{"workers": [{"name": "a", "kind": "ssh-trusted", '
        '"os": "macos", "host": "u@h", "workdir": "../escape"}]}',
      );
      rejects(
        '{"workers": [{"name": "a", "kind": "ssh-trusted", '
        '"os": "macos", "host": "u@h", "path": ["\$(evil)"]}]}',
      );
      rejects(
        '{"workers": [{"name": "a", "kind": "ssh-trusted", '
        '"os": "macos", "host": "u@h", "prepareEnv": {"a;b": "x"}}]}',
      );
      rejects(
        '{"workers": [{"name": "a", "kind": "local", "os": "windows"}, '
        '{"name": "a", "kind": "local", "os": "windows"}]}',
      );
      rejects(
        '{"workers": [{"name": "a", "kind": "local", "os": "windows"}, '
        '{"name": "b", "kind": "local", "os": "windows"}]}',
      );
      rejects(
        '{"workers": [{"name": "a", "kind": "ssh-trusted", '
        '"os": "freebsd", "host": "u@h"}]}',
      );
    });

    test('a Linux worker parses, but never takes itest', () {
      final DistWorkerConfig linux = readDistWorkers(
        '{"workers": [{"name": "pve", "kind": "ssh-trusted", '
        '"os": "linux", "host": "u@h", "capabilities": ["realdata"]}]}',
      ).single;
      expect(linux.platform, DistPlatform.linux);
      expect(linux.capabilities, <String>{'realdata'});
      rejects(
        '{"workers": [{"name": "pve", "kind": "ssh-trusted", '
        '"os": "linux", "host": "u@h", "capabilities": ["itest"]}]}',
      );
    });
  });

  test('slots: one checkout per slot, seeded from and copying the primary', () {
    final DistWorkerConfig mac = readDistWorkers(
      '{"workers": [{"name": "mac", "kind": "ssh-trusted", "os": "macos", '
      '"host": "u@h", "slots": 3, "workdir": "fd/work"}]}',
    ).single;
    expect(mac.slots, 3);
    final List<DistWorkerConfig> slots = <DistWorkerConfig>[
      mac,
      mac.slot(2),
      mac.slot(3),
    ];
    expect(slots.map((DistWorkerConfig w) => w.name), <String>[
      'mac',
      'mac.2',
      'mac.3',
    ]);
    expect(slots.map((DistWorkerConfig w) => w.workdir), <String>[
      'fd/work',
      'fd/work-2',
      'fd/work-3',
    ]);
    expect(slots[2].seedRepo, 'fd/work');
    expect(slots[2].nativePeer, 'fd/work');
    expect(slots.first.nativePeer, isNull);
    expect(
      () => readDistWorkers(
        '{"workers": [{"name": "a", "kind": "local", "os": "windows", '
        '"slots": 2}]}',
      ),
      throwsA(isA<DistConfigError>()),
    );
  });

  test('a Windows worker\'s squashed exit code is read back from the tag', () {
    // Its sshd reports every failure as 1; the shim's stderr tag says which.
    int code(int exit, String stderr, {bool printedNothing = true}) =>
        distRemoteExitCode(
          exit,
          printedNothing: printedNothing,
          stderr: stderr,
        );
    expect(
      code(1, 'busy: low memory: 2556 MB free (MIN_FREE_MEM_MB=6144)\r\n'),
      kDistShimBusy,
    );
    expect(code(1, 'error: not allowed: bogusverb\n'), kDistShimRefused);
    expect(code(1, 'x\ntoolchain: Android NDK 28\n'), kDistToolchainMissing);
    // The true code where the transport keeps it.
    expect(code(kDistShimBusy, 'busy: paused\n'), kDistShimBusy);
    // Anything that printed output, or carries no tag, keeps its code.
    expect(code(1, 'busy: x\n', printedNothing: false), 1);
    expect(code(1, 'Some tests failed.\n'), 1);
    expect(code(0, 'busy: x\n'), 0);
  });

  group('how a remote step ended (BUG-5974)', () {
    DistRemoteEnd end(
      int ssh, {
      int? marked,
      String stderr = '',
      bool printedNothing = false,
      bool exitLineSent = false,
    }) => distRemoteEnd(
      ssh,
      marked: marked == null ? null : DistExitStatus(code: marked),
      exitLineSent: exitLineSent,
      printedNothing: printedNothing,
      stderr: stderr,
    );

    const String nonce = '00112233445566778899aabbccddeeff';
    final DistExitLine line = DistExitLine(nonce);
    const String exit = '$kDistExitMarker $nonce';

    test('the exit line is read back exactly under its nonce, nothing '
        'else is one', () {
      expect(line.env, 'DIST_EXIT_NONCE=$nonce');
      expect(line.code('$exit 255'), 255);
      expect(line.code('$exit 0'), 0);
      expect(line.code('$exit -1'), -1);
      // Padded, another nonce, none, no code, something after it.
      expect(line.code('  $exit 0'), isNull);
      expect(line.code('$exit 0\r'), isNull);
      expect(line.code('$exit 0 '), isNull);
      expect(line.code('$kDistExitMarker ffffffffffffffff 0'), isNull);
      expect(line.code('$kDistExitMarker 0'), isNull);
      expect(line.code(exit), isNull);
      expect(line.code('$exit x'), isNull);
      expect(line.code('$exit +1'), isNull);
      expect(line.code('{"type":"done"}'), isNull);
      expect(line.code('$kDistPeakMarker 12'), isNull);
    });

    test('a nonce is 16-64 lowercase hex, fresh for each step', () {
      expect(() => DistExitLine('abc'), throwsArgumentError);
      expect(() => DistExitLine('0123456789ABCDEF'), throwsArgumentError);
      expect(() => DistExitLine('0123456789abcdef 1'), throwsArgumentError);
      final DistExitLine a = DistExitLine.fresh();
      final DistExitLine b = DistExitLine.fresh();
      expect(a.nonce, hasLength(32));
      expect(a.nonce, isNot(b.nonce));
    });

    test('only the last line of the whole stdout is the exit line', () {
      expect(line.split('a\nb\n$exit 3\n'), (marked: 3, out: 'a\nb\n'));
      expect(line.split('$exit 3'), (marked: 3, out: ''));
      // Printed by the work and followed by more: output, no exit line.
      expect(line.split('a\n$exit 0\nb\n'), (
        marked: null,
        out: 'a\n$exit 0\nb\n',
      ));
      expect(line.split('a\n$exit 0\n\n').marked, isNull);
      expect(line.split('').marked, isNull);
    });

    test('streamed, a line like the exit line is held until the next one '
        '(then it was output) or the end (then it was the last)', () {
      final List<String> out = <String>[];
      final DistExitTail tail = DistExitTail(line, out.add)
        ..add('a')
        ..add('$exit 0');
      expect(out, <String>['a']);
      expect(tail.marked, const DistExitStatus(code: 0));
      tail.add('b');
      expect(out, <String>['a', '$exit 0', 'b']);
      expect(tail.marked, isNull);
      tail.add('$exit 1');
      expect(tail.marked, const DistExitStatus(code: 1));
      // No nonce sent: nothing is an exit line.
      final List<String> plain = <String>[];
      final DistExitTail none = DistExitTail(null, plain.add)..add('$exit 0');
      expect(plain, <String>['$exit 0']);
      expect(none.marked, isNull);
    });

    test('every ssh session that brought no code of the far end is said in '
        'words; one that did is not', () {
      expect(
        distRemoteNoAnswer(const DistRemoteConnectionLost(255)),
        contains('ssh connection failed (exit 255'),
      );
      expect(
        distRemoteNoAnswer(const DistRemoteAbnormal(-1)),
        contains('ended abnormally (ssh exit -1'),
      );
      expect(
        distRemoteNoAnswer(const DistRemoteNoExitLine(0)),
        contains('its exit line never came (ssh exit 0)'),
      );
      expect(
        distRemoteNoAnswer(const DistRemoteMarked(DistExitStatus(code: 255))),
        isNull,
      );
      expect(distRemoteNoAnswer(const DistRemoteUnmarked(1)), isNull);
    });

    test('a prepare\'s whole stdout (CRLF from a Windows node): its last '
        'line with the step\'s nonce, and the output without it; one printed '
        'earlier is output', () {
      const String nonce = '0123456789abcdef';
      final DistExitLine line = DistExitLine(nonce);
      final ({int? marked, String out}) said = line.split(
        '==> prepare\r\n$kDistExitMarker $nonce 3\r\nfetching\r\n'
        '$kDistExitMarker $nonce 255\r\n',
      );
      expect(said.marked, 255);
      expect(said.out, '==> prepare\n$kDistExitMarker $nonce 3\nfetching\n');
      expect(line.split('==> prepare\n').marked, isNull);
      expect(line.split('').out, isEmpty);
    });

    test('with an exit line, its code is the verdict whatever ssh said: the '
        'work\'s own 255 is red, not a dropped link', () {
      expect(end(255, marked: 255), isA<DistRemoteMarked>());
      expect((end(255, marked: 255) as DistRemoteMarked).code, 255);
      // The link dropped after the work said how it ended.
      expect((end(255, marked: 0) as DistRemoteMarked).code, 0);
      expect((end(-1, marked: 1) as DistRemoteMarked).code, 1);
      // A Windows sshd squashing the code to 1 does not matter either.
      expect((end(1, marked: 3) as DistRemoteMarked).code, 3);
      // Nor does a tag: the work ran.
      expect(
        (end(1, marked: 1, stderr: 'busy: x\n', printedNothing: true)
                as DistRemoteMarked)
            .code,
        1,
      );
    });

    test('ssh 255 with no exit line: the connection, a node failure', () {
      expect(end(255), isA<DistRemoteConnectionLost>());
      expect(
        end(255, stderr: 'busy: x\n', printedNothing: true),
        isA<DistRemoteConnectionLost>(),
      );
    });

    test('a negative ssh code with no exit line: the remote process ended '
        'abnormally (a signal), never a test exit code', () {
      expect(end(-1), isA<DistRemoteAbnormal>());
      expect((end(-1) as DistRemoteAbnormal).sshExit, -1);
      expect(end(-9, printedNothing: true), isA<DistRemoteAbnormal>());
    });

    test('no exit line otherwise: ssh\'s code, read back from the tag', () {
      expect((end(1) as DistRemoteUnmarked).code, 1);
      expect((end(0) as DistRemoteUnmarked).code, 0);
      expect(
        (end(1, stderr: 'busy: paused\n', printedNothing: true)
                as DistRemoteUnmarked)
            .code,
        kDistShimBusy,
      );
    });

    test('the exit line says how the work ended in the same line as its '
        'code: past its ceiling, the OOM killer; a SIGKILL from outside is '
        'in the code (BUG-5993)', () {
      expect(
        line.status('$exit 0 $kDistExitOverCapField=12288/13001'),
        const DistExitStatus(code: 0, overCap: (capMb: 12288, seenMb: 13001)),
      );
      expect(
        line.status('$exit 1 $kDistExitOomKillField=2'),
        const DistExitStatus(code: 1, oomKills: 2),
      );
      expect(
        line.status(
          '$exit 143 $kDistExitOverCapField=1/2 $kDistExitOomKillField=0',
        ),
        const DistExitStatus(
          code: 143,
          overCap: (capMb: 1, seenMb: 2),
          oomKills: 0,
        ),
      );
      // A newer worker's field is passed over; a malformed known one, a
      // repeated one or a stray word makes the line output.
      expect(line.status('$exit 0 later=7'), const DistExitStatus(code: 0));
      expect(line.status('$exit 0 $kDistExitOverCapField=12288'), isNull);
      expect(
        line.status(
          '$exit 0 $kDistExitOomKillField=1 $kDistExitOomKillField=1',
        ),
        isNull,
      );
      expect(line.status('$exit 0 over-cap'), isNull);
      expect(line.status('$exit 0  $kDistExitOomKillField=1'), isNull);
      // 137 / 247 the sampler did not cause: a SIGKILL from outside.
      expect(const DistExitStatus(code: 137).killedExit, 137);
      expect(const DistExitStatus(code: 247).killedExit, 247);
      expect(const DistExitStatus(code: 1).killedExit, isNull);
      expect(
        const DistExitStatus(
          code: 137,
          overCap: (capMb: 1, seenMb: 2),
        ).killedExit,
        isNull,
      );
      // Streamed, the fields come with the code.
      final DistExitTail tail = DistExitTail(line, (String _) {})
        ..add('{"type":"done"}')
        ..add('$exit 0 $kDistExitOverCapField=12288/13001');
      expect(tail.marked?.overCap, (capMb: 12288, seenMb: 13001));
      expect(
        (end(0, marked: 0) as DistRemoteMarked).status,
        const DistExitStatus(code: 0),
      );
    });

    test('a step sent a nonce whose work ran and brought no exit line: how '
        'it ended was lost, no verdict -- never ssh\'s 0 (BUG-5993)', () {
      expect(end(0, exitLineSent: true), isA<DistRemoteNoExitLine>());
      expect(end(1, exitLineSent: true), isA<DistRemoteNoExitLine>());
      // A turn-down before the work starts prints nothing on stdout and
      // exits non-zero: its tag stands.
      expect(
        (end(
                  1,
                  exitLineSent: true,
                  stderr: 'busy: paused\n',
                  printedNothing: true,
                )
                as DistRemoteUnmarked)
            .code,
        kDistShimBusy,
      );
      // The link and a signal are what they were.
      expect(end(255, exitLineSent: true), isA<DistRemoteConnectionLost>());
      expect(end(-1, exitLineSent: true), isA<DistRemoteAbnormal>());
      // No nonce sent (an older shim): ssh's code, as before.
      expect((end(0) as DistRemoteUnmarked).code, 0);
    });

    test('temp directory lines are read back (BUG-5973)', () {
      expect(
        distWorkerTmpLine('$kDistTmpGoneMarker /tmp/x/tmp-1 (the TMPDIR)'),
        (tmpGone: '/tmp/x/tmp-1 (the TMPDIR)', swept: null),
      );
      expect(distWorkerTmpLine('$kDistSweptMarker /tmp/x/tmp-2 (by pid 3)'), (
        tmpGone: null,
        swept: '/tmp/x/tmp-2 (by pid 3)',
      ));
      expect(distWorkerTmpLine('$kDistExitMarker 0'), isNull);
      expect(distWorkerTmpLine('some line'), isNull);
    });
  });

  group('ssh-shim workers', () {
    test('parse, and address their checkouts by slot', () {
      final DistWorkerConfig fw = readDistWorkers(
        '{"workers": [{"name": "fw", "kind": "ssh-shim", "os": "windows", '
        '"host": "fushitest@fw.ts.net", "identity": "k", "slots": 2}]}',
      ).single;
      expect(fw.slots, 2);
      expect(fw.slot(2).slotIndex, 2);
      expect(fw.host, 'fushitest@fw.ts.net');
      expect(shimCheckoutName(1), 'work');
      expect(shimCheckoutName(2), 'work-2');
    });

    test('paths, PATH and env are the owner\'s, not the config\'s', () {
      for (final String extra in <String>[
        '"workdir": "w"',
        '"seedRepo": "s"',
        '"path": ["/x"]',
        '"prepareEnv": {"A": "b"}',
      ]) {
        expect(
          () => readDistWorkers(
            '{"workers": [{"name": "fw", "kind": "ssh-shim", "os": "macos", '
            '"host": "u@h", $extra}]}',
          ),
          throwsA(isA<DistConfigError>()),
          reason: extra,
        );
      }
    });

    test('a Windows machine is only reachable through the shim', () {
      expect(
        () => readDistWorkers(
          '{"workers": [{"name": "w", "kind": "ssh-trusted", "os": "windows", '
          '"host": "u@h"}]}',
        ),
        throwsA(isA<DistConfigError>()),
      );
    });

    test('requests are plain words; anything else fails here', () {
      expect(
        shimRequest('run', <String>['2', '0', '--exclude-tags', 'golden']),
        'run 2 0 --exclude-tags golden',
      );
      expect(
        shimRequest('run', <String>['1', '4', '--tags=a,b']),
        'run 1 4 --tags=a,b',
      );
      for (final String bad in <String>[
        r'--name=$(id)',
        '--x;y',
        "--plain-name='a b'",
        '--file-reporter=json:/tmp/x',
        '-x',
        'a b',
      ]) {
        expect(
          () => shimRequest('run', <String>['1', '0', bad]),
          throwsA(isA<DistWorkerError>()),
          reason: bad,
        );
      }
      expect(
        () => shimRequest('lock', <String>['1', 'r;rm']),
        throwsA(isA<DistWorkerError>()),
      );
    });

    test('build requests reach the shim as plain words', () {
      expect(
        shimRequest('build', <String>[
          '1',
          ...distBuildOf(<String>[
            'gradlew',
            ':app:assembleRelease',
            '-Ptarget-platform=android-arm64,android-x64',
          ])!.request,
        ]),
        'build 1 gradle :app:assembleRelease '
        '-Ptarget-platform=android-arm64,android-x64',
      );
    });
  });

  group('integration tests', () {
    test('the generated entry imports and dispatches every manifest test', () {
      final String bash = distBashExecutable();
      final ProcessResult r = Process.runSync(bash, <String>[
        'tool/dist_test/itest_entry.sh',
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final String entry = '${r.stdout}';
      final List<String> files = readDistItests(
        File(kDistItestManifestPath).readAsStringSync(),
      ).keys.toList();
      for (final String f in files) {
        expect(
          entry,
          contains("import '../${f.substring('integration_test/'.length)}'"),
        );
        expect(entry, contains("'$f': t"));
      }
      expect(
        RegExp(r'^import ', multiLine: true).allMatches(entry),
        hasLength(files.length + 1),
      );
      expect(entry, contains("Platform.environment['FUSHI_DIST_ITEST']"));
    });

    test('never on an ssh-shim worker', () {
      expect(
        () => readDistWorkers(
          '{"workers": [{"name": "fw", "kind": "ssh-shim", "os": "windows", '
          '"host": "u@h", "capabilities": ["itest"]}]}',
        ),
        throwsA(isA<DistConfigError>()),
      );
    });
  });

  test('FUSHI_DIST_SSH carries the snapshot push too', () {
    expect(distGitSshProgram(<String, String>{}), 'ssh');
    expect(
      distGitSshProgram(<String, String>{
        'FUSHI_DIST_SSH': r'C:\tools\fake ssh.sh',
      }),
      "'C:/tools/fake ssh.sh'",
    );
  });

  test('shellQuote survives single quotes', () {
    expect(shellQuote("it's"), r"'it'\''s'");
    expect(shellQuote(r'$HOME'), r"'$HOME'");
  });

  group('prepare step stall watchdog (kDistPushStall)', () {
    late Directory scratch;
    late StepProcesses steps;
    setUp(() {
      scratch = Directory.systemTemp.createTempSync('dist_stall_');
      steps = StepProcesses();
    });
    tearDown(() async {
      await steps.close();
      scratch.deleteSync(recursive: true);
    });

    /// A dart script printing `start`, then [body]; started the way a
    /// prepare step is (dart.bat on Windows needs the shell).
    Future<Process> script(String body) {
      final File f = File('${scratch.path}/s.dart')
        ..writeAsStringSync(
          "import 'dart:io';\n"
          'Future<void> main() async {\n'
          "  stdout.writeln('start');\n"
          '$body\n'
          '}\n',
        );
      final String dart = FlutterSdkExecutables.current().dart();
      return steps.start(
        dart,
        <String>[f.path],
        // A .bat launcher (the SDK's dart on Windows) needs the shell.
        shellOnWindows: dart.toLowerCase().endsWith('.bat'),
      );
    }

    // The production end: the whole step, so a shell's dart child goes too.
    Future<void> killTree(Process p) => steps.end(p);

    test(
      'a step silent for the whole limit is killed and says stalled',
      () async {
        // The shape of the 2026-11-20 push: some output, then silence until
        // the far end gives up (984 s there; 60 s here, never reached).
        final Process p = await script(
          '  await Future<void>.delayed(const Duration(seconds: 60));',
        );
        final Stopwatch sw = Stopwatch()..start();
        final ({ProcessResult result, bool stalled, bool overran}) r =
            await collectDistProcess(
              p,
              stallAfter: const Duration(seconds: 2),
              kill: () => killTree(p),
            );
        expect(r.stalled, isTrue);
        expect(sw.elapsed, lessThan(const Duration(seconds: 40)));
        expect(r.result.exitCode, isNot(0));
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('a step that keeps printing is never killed, however long', () async {
      final Process p = await script(
        '  for (int i = 0; i < 15; i++) {\n'
        "    stdout.writeln('tick \$i');\n"
        '    await Future<void>.delayed(const Duration(milliseconds: 200));\n'
        '  }',
      );
      final ({ProcessResult result, bool stalled, bool overran}) r =
          await collectDistProcess(
            p,
            // Above the script's own startup silence even on a loaded machine;
            // the ticks themselves take 3 s in all, longer than a tick gap.
            stallAfter: const Duration(seconds: 10),
            kill: () => killTree(p),
          );
      expect(r.stalled, isFalse);
      expect(r.result.exitCode, 0);
      expect('${r.result.stdout}', contains('tick 14'));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('nothing silent runs inside a push: every worker checkout has '
        'receive-pack\'s auto gc off and gc runs in prepare', () {
      // Measured: receive-pack's post-ref-report work (auto gc, hooks) runs
      // before git push prints `To <remote>`, all of it silent -- a gc there
      // would read as a dead link and get the worker killed and benched.
      String read(String p) => File(p).readAsStringSync();
      expect(
        read('tool/dist_test/worker_prepare.sh'),
        allOf(
          contains('git config receive.autogc false'),
          contains('git gc --auto'),
        ),
        reason: 'comes with the snapshot: reaches workers with an old shim',
      );
      final String shim = read('tool/dist_test/worker_shim.sh');
      expect(shim, contains('git config receive.autogc false'));
      expect(shim, contains('git -c receive.autogc=false receive-pack'));
      expect(shim, isNot(contains('exec git receive-pack')));
      expect(
        read('tool/sched/sched_remote_ssh.dart'),
        contains("'git config receive.autogc false && '"),
        reason: 'the trusted worker init, before its first push',
      );
    });

    test('a step past its ceiling is killed however much it prints', () async {
      final Process p = await script(
        '  while (true) {\n'
        "    stdout.writeln('tick');\n"
        '    await Future<void>.delayed(const Duration(milliseconds: 200));\n'
        '  }',
      );
      final Stopwatch sw = Stopwatch()..start();
      final ({ProcessResult result, bool stalled, bool overran}) r =
          await collectDistProcess(
            p,
            stallAfter: const Duration(seconds: 30),
            ceiling: const Duration(seconds: 3),
            kill: () => killTree(p),
          );
      expect(r.overran, isTrue);
      expect(r.stalled, isFalse);
      expect(sw.elapsed, lessThan(const Duration(seconds: 40)));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a prepare behind a shim that cannot report (silent until its end) '
        'is not taken for a dead link', () async {
      // No output at all for longer than the stall limit, then everything.
      final File f = File('${scratch.path}/quiet.dart')
        ..writeAsStringSync(
          "import 'dart:io';\n"
          'Future<void> main() async {\n'
          '  await Future<void>.delayed(const Duration(seconds: 4));\n'
          "  stdout.writeln('==> ready');\n"
          '}\n',
        );
      // The SDK's own dart, not the launcher in front of it: that one greets
      // root on a machine without CI=true (a cloud machine), and a first line
      // is what this child must not print before its end.
      final Process p = await steps.start(sdkDartExecutable(), <String>[
        f.path,
      ]);
      final ({ProcessResult result, bool stalled, bool overran}) r =
          await collectDistProcess(
            p,
            stallAfter: const Duration(seconds: 1),
            onceStreaming: true,
            kill: () => killTree(p),
          );
      expect(r.stalled, isFalse);
      expect(r.result.exitCode, 0);
      expect('${r.result.stdout}', contains('==> ready'));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('one that reports as it goes and then goes silent is', () async {
      final Process p = await script(
        '  await Future<void>.delayed(const Duration(seconds: 60));',
      );
      final ({ProcessResult result, bool stalled, bool overran}) r =
          await collectDistProcess(
            p,
            stallAfter: const Duration(seconds: 2),
            onceStreaming: true,
            kill: () => killTree(p),
          );
      expect(r.stalled, isTrue);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('the worker\'s own verdict on a prepare that made no progress is '
        'read from its exit code or, behind a Windows sshd, its last line', () {
      expect(distWorkerSaidStalled(kDistWorkerStalledExit, ''), isTrue);
      expect(
        distWorkerSaidStalled(
          1,
          'warning: x\nstalled: prepare (pub get) made no progress for 300s '
          '(no output, no CPU time) and was killed\n',
        ),
        isTrue,
      );
      expect(distWorkerSaidStalled(0, 'stalled: old line\n'), isFalse);
      expect(
        distWorkerSaidStalled(75, 'busy: in use by dist_test run x\n'),
        isFalse,
      );
      // The worker reports every 30 s; the link counts as dead after
      // several missed reports, long before the push-sized hangs seen.
      expect(kDistPrepareStall, greaterThan(const Duration(seconds: 90)));
      expect(kDistPrepareStall, lessThan(const Duration(seconds: 312)));
    });

    test('without a limit nothing watches', () async {
      final Process p = await script('');
      final ({ProcessResult result, bool stalled, bool overran}) r =
          await collectDistProcess(
            p,
            kill: () async => fail('no limit, no kill'),
          );
      expect(r.stalled, isFalse);
      expect(r.result.exitCode, 0);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('the limit sits between the slowest good push and the hung ones', () {
      // Measured 2026-11-20: good pushes at most 198 s in all with progress
      // at least every second; hung ones silent 312-984 s.
      expect(kDistPushStall, greaterThanOrEqualTo(const Duration(seconds: 60)));
      expect(kDistPushStall, lessThan(const Duration(seconds: 312)));
    });

    test('progress redraws collapse to what was finally shown', () {
      const String err =
          'Enumerating objects: 5, done.\r\n'
          'Writing objects:  20% (1/5)\rWriting objects:  60% (3/5)\r'
          'Writing objects: 100% (5/5), done.\n'
          'To host:work\n';
      expect(
        distCollapseProgress(err),
        'Enumerating objects: 5, done.\n'
        'Writing objects: 100% (5/5), done.\n'
        'To host:work\n',
      );
      expect(
        distLastProgressLine(
          'Writing objects:  20% (1/5)\rWriting objects:  40% (2/5)\r',
        ),
        'last: Writing objects:  40% (2/5)',
      );
      expect(distLastProgressLine(''), 'no output at all');
    });
  });

  test('a worker\'s memory lines on stderr: its peak and a turn-down for '
      'memory; anything else is output -- how a work that ran ended is '
      'never among them (BUG-5993)', () {
    expect(distWorkerMemoryLine('$kDistPeakMarker 9876'), (
      peakMb: 9876,
      peakNone: null,
      memShort: null,
      roomMb: null,
    ));
    expect(distWorkerMemoryLine('$kDistMemShortMarker 9040 9908 1000 1024'), (
      peakMb: null,
      peakNone: null,
      memShort: (needMb: 9040, availMb: 9908, heldMb: 1000, floorMb: 1024),
      roomMb: null,
    ));
    // The room its work was admitted in (BUG-6441).
    expect(distWorkerMemoryLine('$kDistMemRoomMarker 11200'), (
      peakMb: null,
      peakNone: null,
      memShort: null,
      roomMb: 11200,
    ));
    // Not sampled is said as such, never as a peak: no measurement.
    expect(
      distWorkerMemoryLine('$kDistPeakNoneMarker ended before a second look'),
      (
        peakMb: null,
        peakNone: 'ended before a second look',
        memShort: null,
        roomMb: null,
      ),
    );
    // A 0 (an older sampler, anything) measured nothing: not a sample.
    expect(distWorkerMemoryLine('$kDistPeakMarker 0'), (
      peakMb: null,
      peakNone: 'reported 0 MB',
      memShort: null,
      roomMb: null,
    ));
    expect(distWorkerMemoryLine('$kDistMemShortMarker 9040 9908'), isNull);
    expect(distWorkerMemoryLine('$kDistPeakMarker lots'), isNull);
    expect(distWorkerMemoryLine('No issues found!'), isNull);
    // The stderr lines an older worker ended a work with say nothing here:
    // past its ceiling, the OOM killer, a SIGKILL are its exit line's.
    expect(distWorkerMemoryLine('::fushi-dist over-cap:: 13928 14100'), isNull);
    expect(distWorkerMemoryLine('::fushi-dist oom-kill:: 2'), isNull);
    expect(distWorkerMemoryLine('::fushi-dist killed:: 247'), isNull);
    // The markers are worker_proc.sh's, and it writes no other end report
    // to stderr.
    final String proc = File(
      'tool/dist_test/worker_proc.sh',
    ).readAsStringSync();
    expect(proc, contains("WP_PEAK='$kDistPeakMarker'"));
    expect(proc, contains("WP_PEAK_NONE='$kDistPeakNoneMarker'"));
    expect(proc, contains("WP_MEM_SHORT='$kDistMemShortMarker'"));
    expect(proc, contains("WP_MEM_ROOM='$kDistMemRoomMarker'"));
    expect(proc, contains('WP_MEM_SHORT_EXIT=$kDistMemShortExit'));
    expect(proc, contains("WP_EXIT='$kDistExitMarker'"));
    for (final String gone in <String>[
      'over-cap::',
      'oom-kill::',
      'killed::',
    ]) {
      expect(proc, isNot(contains('::fushi-dist $gone')), reason: gone);
    }
    expect(proc, contains(' $kDistExitOverCapField='));
    expect(proc, contains(' $kDistExitOomKillField='));
  });

  test('standby applies to all slots and only to remote workers', () {
    final Map<String, Object?> w = <String, Object?>{
      'name': 'spare',
      'kind': 'ssh-shim',
      'os': 'windows',
      'host': 'user@pc',
    };
    expect(DistWorkerConfig.fromJson(w).standby, isFalse);
    w['standby'] = true;
    expect(DistWorkerConfig.fromJson(w).slot(2).standby, isTrue);
    w['standby'] = 'false';
    expect(() => DistWorkerConfig.fromJson(w), throwsA(isA<DistConfigError>()));
    expect(
      () => DistWorkerConfig.fromJson(<String, Object?>{
        'name': 'here',
        'kind': 'local',
        'os': 'windows',
        'standby': true,
      }),
      throwsA(isA<DistConfigError>()),
    );
  });

  test('dedicated memory is opt-in, remote only, and copied to every slot', () {
    final w = <String, Object?>{
      'name': 'worker',
      'kind': 'ssh-trusted',
      'os': 'macos',
      'host': 'ci@mac',
      'slots': 2,
    };
    expect(DistWorkerConfig.fromJson(w).dedicatedMemory, isFalse);
    final config = DistWorkerConfig.fromJson({
      ...w,
      'dedicatedMemory': true,
      'memBudgetShare': '15/16',
    });
    expect(config.slot(2).dedicatedMemory, isTrue);
    expect(config.slot(2).memBudgetShare, (num: 15, den: 16));
    for (final value in <Object?>[null, 1, 'true']) {
      expect(
        () => DistWorkerConfig.fromJson({...w, 'dedicatedMemory': value}),
        throwsA(isA<DistConfigError>()),
      );
    }
    expect(
      () => DistWorkerConfig.fromJson({
        'name': 'local',
        'kind': 'local',
        'os': 'linux',
        'dedicatedMemory': true,
      }),
      throwsA(isA<DistConfigError>()),
    );
  });

  test('memBudgetShare: a fraction of the RAM per worker, 3/4 when not '
      'given, never on the local entry', () {
    Map<String, Object?> w(Object? share, {String kind = 'ssh-trusted'}) =>
        <String, Object?>{
          'name': 'self-linux',
          'kind': kind,
          'os': 'linux',
          if (kind != 'local') 'host': 'fushi@192.168.1.42',
          if (share != null) 'memBudgetShare': share,
        };
    expect(DistWorkerConfig.fromJson(w(null)).memBudgetShare, (num: 3, den: 4));
    final DistWorkerConfig two = DistWorkerConfig.fromJson(w('2/3'));
    expect(two.memBudgetShare, (num: 2, den: 3));
    expect(two.slot(2).memBudgetShare, (num: 2, den: 3));
    for (final Object bad in <Object>['0/3', '4/3', 'two thirds', 0.66]) {
      expect(
        () => DistWorkerConfig.fromJson(w(bad)),
        throwsA(isA<DistConfigError>()),
        reason: '$bad',
      );
    }
    expect(
      () => DistWorkerConfig.fromJson(w('2/3', kind: 'local')),
      throwsA(isA<DistConfigError>()),
    );
  });

  test('a prepare the machine itself refuses is told apart from one the '
      'snapshot failed (2026-12-02: wight-win, errno 448 in pub get)', () {
    const String wightWin =
        'Resolving dependencies in `C:\\Users\\fushitest\\.fushi-worker\\work`...\n'
        "Exists failed, path = 'C:\\Users\\fushitest\\.fushi-worker\\work\\.dart_tool"
        "\\fushi_patched\\fushi-subtitles\\packages\\asr_subtitles' (OS Error: "
        '无法遍历该路径，因为它包含不受信任的装入点。, errno = 448)\n'
        'Failed to update packages.\n';
    // Under .dart_tool/fushi_patched: the snapshot's own (pre-BUG-5805)
    // patched_pub.dart made those junctions; the current one copies there.
    expect(
      distMachineFailureLine(wightWin),
      isNull,
      reason: 'an old snapshot, not the machine',
    );
    expect(
      distMachineFailureLine(
        'FileSystemException: Windows refuses to traverse the junction this '
        'process just made (ERROR_UNTRUSTED_MOUNT_POINT, errno = 448: the '
        'path contains an untrusted mount point): patched packages cannot be '
        "linked in this session., path = 'C:/Users/fushitest/.fushi-worker/"
        "work/.dart_tool/fushi_patched/archive'",
      ),
      isNull,
    );
    // Anywhere else (the pub cache, the checkout itself): the machine.
    expect(
      distMachineFailureLine(
        r"Exists failed, path = 'C:\Users\fushitest\AppData\Local\Pub\Cache"
        r"\hosted\pub.dev\path-1.9.1' (OS Error: 无法遍历该路径，"
        '因为它包含不受信任的装入点。, errno = 448)',
      ),
      startsWith('Exists failed'),
    );
    expect(
      distMachineFailureLine(
        'The path cannot be traversed because it contains an untrusted '
        'mount point.',
      ),
      isNotNull,
    );
    expect(
      distMachineFailureLine(
        'Because fushi depends on foo ^2.0.0 which doesn\'t match any '
        'versions, version solving failed.\nFailed to update packages.',
      ),
      isNull,
    );
  });
  // BUG-6029: what a test batch that ran no test said of the machine.
  test('distNodeRefusalLine: a held file or refused access is the machine; '
      'a red of the code is not', () {
    expect(
      distNodeRefusalLine(
        'Flutter failed to delete file at "C:/Users/fushitest/.fushi-worker/'
        'work/fushi/build/native_assets/windows/sqlite3.dll". The flutter '
        'tool cannot access the file or directory.\n'
        'Please ensure that the SDK and/or project is installed in a '
        'location that has read/write permissions for the current user.',
      ),
      startsWith('Flutter failed to delete file'),
    );
    expect(
      distNodeRefusalLine(
        'The process cannot access the file because it is being used by '
        'another process.',
      ),
      isNotNull,
    );
    expect(distNodeRefusalLine('另一个程序正在使用此文件，进程无法访问。'), isNotNull);
    expect(
      distNodeRefusalLine('The path contains an untrusted mount point.'),
      isNotNull,
      reason: 'what distMachineFailureLine says too',
    );
    expect(
      distNodeRefusalLine(
        "lib/a.dart:3:5: Error: Undefined name 'x'.\nSome tests failed.",
      ),
      isNull,
    );
  });
}
