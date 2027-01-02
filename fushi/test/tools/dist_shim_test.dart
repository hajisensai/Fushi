// Contract of tool/dist_test/worker_shim.sh, the only thing a dist_test key
// may run on someone else's machine (docs/specs/2026-10-24-distributed-unit-
// tests.md §7.2). The script is run for real, the way sshd runs a forced
// command: the request in SSH_ORIGINAL_COMMAND, the owner's settings under
// FUSHI_WORKER_HOME.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_worker_config.dart'
    show kDistExitMarker, kDistSweptMarker, kDistTmpGoneMarker;
import '../../tool/test_flow/git_bash.dart' show resolveBash;
import '../helpers/dist_worker_scripts.dart';
import '../helpers/touch_ago.dart';

const String _shim = 'tool/dist_test/worker_shim.sh';
const String _runA = '20261025-120000-aaaa';
const String _runB = '20261025-120001-bbbb';

/// Builds an environment from [base] (defaults to [Platform.environment]) with
/// [drop] removed and [overrides] applied. On Windows, environment variable
/// names are case-insensitive (`Path` vs `PATH`), so matching keys in [base]
/// are removed before applying [overrides] to avoid duplicate spellings in the
/// child process environment block.
Map<String, String> _envWith(
  Map<String, String> overrides, {
  Map<String, String>? base,
  Set<String> drop = const <String>{},
  bool? isWindows,
}) {
  final bool win = isWindows ?? Platform.isWindows;
  final Map<String, String> parent = base ?? Platform.environment;
  final Set<String> skip = <String>{
    for (final String k in drop) win ? k.toUpperCase() : k,
    for (final String k in overrides.keys) win ? k.toUpperCase() : k,
  };
  return <String, String>{
    for (final MapEntry<String, String> e in parent.entries)
      if (!skip.contains(win ? e.key.toUpperCase() : e.key)) e.key: e.value,
    ...overrides,
  };
}

/// Resolves Git for Windows' `usr/bin` directory from [bashExe], handling both
/// `.../Git/bin/bash.exe` (sibling `../usr/bin`) and `.../usr/bin/bash.exe`.
String _gitUsrBin(String bashExe, {bool Function(String path)? dirExists}) {
  final bool Function(String) hasDir =
      dirExists ?? (String path) => Directory(path).existsSync();
  final String norm = bashExe.replaceAll(r'\', '/');
  final int slash = norm.lastIndexOf('/');
  final String parent = slash > 0 ? norm.substring(0, slash) : '.';
  final int parentSlash = parent.lastIndexOf('/');
  final String grand = parentSlash > 0 ? parent.substring(0, parentSlash) : '.';
  final String sibling = '$grand/usr/bin';
  return hasDir(sibling) ? sibling : parent;
}

/// Shell snippet that removes the running fake script's own directory from
/// `PATH` before delegating to the real host executable, avoiding infinite
/// recursion even if Git Bash prepends directories ahead of the fake bin.
const String _stripSelfFromPathSnippet = r'''
self=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
IFS=: read -ra dirs <<< "$PATH"
keep=
for d in "${dirs[@]}"; do
  [ "$d" = "$self" ] || keep="${keep:+$keep:}$d"
done
export PATH="$keep"
''';

void main() {
  test('installWorkerScript 认得 worker 脚本里每一处引入（自检）', () {
    // 引入写法认不全，夹具就会少装同伴、脚本在假 checkout 里跑到一半才报找不到。
    expectWorkerScriptSourcesRecognised();
  });

  test('installWorkerScript 也跟直接执行（bash x.sh）的同伴，不只跟 source', () {
    // 执行点大多带 `[ -f … ]` 保护：夹具少装一个不会报错，只会悄悄跳过那段逻辑。
    // 钉住几处真实的执行关系，夹具退回「只跟 source」就红。
    String companionsOf(String name) => workerScriptCompanions(
      File('$distWorkerScriptsDir/$name').readAsStringSync(),
    ).toSet().join(' ');
    expect(companionsOf('worker_slot.sh'), contains('worker_kill.sh'));
    for (final String executed in <String>[
      'worker_kill.sh',
      'worker_prepare.sh',
      'worker_run.sh',
      'worker_analyze.sh',
      'worker_build.sh',
    ]) {
      expect(companionsOf('worker_shim.sh'), contains(executed));
    }
    expect(
      companionsOf('worker_prepare.sh'),
      allOf(contains('worker_watch.sh'), contains('worker_cache.sh')),
    );
    final Directory co = Directory.systemTemp.createTempSync('dist_install_');
    addTearDown(() => co.deleteSync(recursive: true));
    final String dir = installWorkerScript('worker_slot.sh', co);
    // slot 执行 kill，kill 再 source proc：一路装齐。
    for (final String f in <String>['worker_kill.sh', 'worker_proc.sh']) {
      expect(File('$dir/$f').existsSync(), isTrue, reason: '少装了 $f');
    }
  });

  late Directory home;
  late String bash;
  bool? cachedHasPython3;
  bool? cachedHasNode;

  bool hasPython3() => cachedHasPython3 ??=
      Process.runSync(bash, <String>[
        '-c',
        '. tool/dist_test/worker_proc.sh && wp_python > /dev/null 2>&1',
      ], environment: workerScriptEnv()).exitCode ==
      0;

  bool hasNode() => cachedHasNode ??=
      Process.runSync(bash, <String>[
        '-c',
        'command -v node > /dev/null 2>&1 && node --version > /dev/null 2>&1',
      ], environment: workerScriptEnv()).exitCode ==
      0;

  setUp(() {
    bash = resolveBash();
    home = Directory.systemTemp.createTempSync('dist_shim_');
    // Room for the checkout lock regardless of the test machine's disk.
    File('${home.path}/limits').writeAsStringSync('MIN_FREE_DISK_GB=0\n');
    // The job scripts the shim runs are its installed ones (worker_setup);
    // slot.sh is each test's own choice.
    installWorkerFiles(home, except: const <String>{'shim', 'slot.sh'});
  });

  tearDown(() => home.deleteSync(recursive: true));

  String workerHome() => home.path.replaceAll(r'\', '/');

  /// Runs the shim; [request] null means run by hand (the owner's switch).
  ProcessResult shim(
    String? request, {
    List<String> args = const <String>[],
    Map<String, String> environment = const <String, String>{},
  }) {
    final Map<String, String> env = _envWith(
      <String, String>{
        'FUSHI_WORKER_HOME': workerHome(),
        'SSH_ORIGINAL_COMMAND': ?request,
        ...environment,
      },
      drop: const <String>{'SSH_ORIGINAL_COMMAND'},
    );
    return Process.runSync(
      bash,
      <String>[_shim, ...args],
      environment: workerScriptEnv(env),
      includeParentEnvironment: false,
    );
  }

  void refused(String request) {
    final ProcessResult r = shim(request);
    expect(r.exitCode, 2, reason: '$request\n${r.stderr}');
  }

  test('anything but the verbs is refused, and nothing runs', () {
    final String pwned = '${workerHome()}/pwned';
    for (final String request in <String>[
      'bash',
      'sh -c id',
      'hello; touch $pwned',
      'hello && touch $pwned',
      r'lock 1 $(touch PWNED)',
      'lock 1 `touch $pwned`',
      'scp -t /tmp',
      'git-upload-pack \'work\'',
      'git-receive-pack \'../work\'',
      'git-receive-pack \'/etc\'',
      "git-receive-pack 'work'; touch $pwned",
      'lock 1 not-a-run-id',
      'lock 0 $_runA',
      'prepare 1 HEAD',
      'run 1 x',
    ]) {
      refused(request);
    }
    expect(File(pwned).existsSync(), isFalse);
    expect(File('PWNED').existsSync(), isFalse);
  });

  test('exit-line <nonce> goes ahead of a working step only, the nonce '
      'checked; hello says the shim takes it (BUG-5974)', () {
    const String nonce = '0123456789abcdef0123456789abcdef';
    expect('${shim('hello').stdout}', contains('exit_line=yes\n'));
    for (final String request in <String>[
      'exit-line',
      'exit-line $nonce',
      'exit-line abc run 1 0',
      'exit-line ${nonce.toUpperCase()} run 1 0',
      'exit-line $nonce hello',
      'exit-line $nonce lock 1 $_runA',
      'exit-line $nonce kill 1',
      'exit-line $nonce finish 1 $_runA',
      'exit-line $nonce update',
      'exit-line $nonce exit-line $nonce run 1 0',
    ]) {
      refused(request);
    }
    // The step itself is checked as it would be alone (here: no lock).
    final ProcessResult plain = shim('run 1 0');
    final ProcessResult lined = shim('exit-line $nonce run 1 0');
    expect(lined.exitCode, plain.exitCode);
    expect('${lined.stderr}', '${plain.stderr}');
  });

  test('every later step needs the run\'s lock', () {
    refused("git-receive-pack 'work'");
    refused('prepare 1 ${'a' * 40}');
    refused('run 1 0');
  });

  test('one run per checkout; the lock is released by its owner only', () {
    final ProcessResult a = shim('lock 1 $_runA');
    expect(a.exitCode, 0, reason: '${a.stderr}');
    expect(
      File(
        '${workerHome()}/work/.git/fushi-dist/lock/owner',
      ).readAsStringSync().trim(),
      _runA,
    );

    final ProcessResult b = shim('lock 1 $_runB');
    expect(b.exitCode, 75);
    expect('${b.stderr}', contains('in use by dist_test run $_runA'));

    expect(shim('finish 1 $_runB').exitCode, 0);
    expect(shim('lock 1 $_runB').exitCode, 75, reason: 'not B\'s lock');
    expect(shim('finish 1 $_runA').exitCode, 0);
    expect(shim('lock 1 $_runB').exitCode, 0);
  });

  /// A `git` in front of the real one (the owner's ~/.fushi-worker/path)
  /// whose checkout writes its pid to [pidFile] and does not come back --
  /// until [release] exists (then it fails), or never when [release] is
  /// null.
  void slowCheckout(String pidFile, {String? release}) {
    final String real =
        '${Process.runSync(bash, <String>['-c', 'command -v git'], environment: workerScriptEnv()).stdout}'
            .trim();
    final Directory bin = Directory('${home.path}/bin')..createSync();
    final String hang = release == null
        ? 'exec sleep 120'
        : 'while [ ! -f "$release" ]; do sleep 0.2; done; exit 1';
    final File fakeGit = File('${bin.path}/git')
      ..writeAsStringSync(
        '#!/usr/bin/env bash\n'
        'if [ "\$1" = checkout ]; then echo \$\$ > "$pidFile"; $hang; fi\n'
        'exec "$real" "\$@"\n',
      );
    // The stand-in itself must be executable, or a POSIX PATH lookup skips
    // it and the real git runs the checkout (Git Bash goes by the shebang,
    // so only Linux / macOS would notice).
    expect(
      Process.runSync(bash, <String>[
        '-c',
        'chmod +x "\$1" && [ -x "\$1" ]',
        '-',
        fakeGit.path,
      ], environment: workerScriptEnv()).exitCode,
      0,
    );
    final String binPath =
        '${Process.runSync(bash, <String>['-c', 'cd "\$1" && pwd', '-', bin.path], environment: workerScriptEnv()).stdout}'
            .trim();
    File('${home.path}/path').writeAsStringSync('$binPath\n');
  }

  // The checkout is the prepare's first phase, under worker_watch.sh (review
  // of #4872): bound by the watch's ceiling and session probe like every
  // other phase, and the lock given up when the watch ends it.
  test('prepare: a checkout of the snapshot that hangs is ended at its ceiling '
      'by the watch, reports while it runs, and gives the lock up', () {
    if (!hasPython3()) {
      markTestSkipped('no Python 3 (python3, python, or py -3) on this node');
      return;
    }
    expect(shim('lock 1 $_runA').exitCode, 0);
    final String lockDir = '${workerHome()}/work/.git/fushi-dist/lock';
    expect(Directory(lockDir).existsSync(), isTrue);
    final String pidFile = '${workerHome()}/hung.pid';
    slowCheckout(pidFile);

    final Stopwatch sw = Stopwatch()..start();
    final ProcessResult r = shim(
      'prepare 1 ${'a' * 40}',
      environment: <String, String>{
        'DIST_CHECKOUT_MAX': '4',
        'DIST_WATCH_TICK': '1',
        'DIST_WATCH_REPORT': '1',
      },
    );
    expect(r.exitCode, 76, reason: '${r.stdout}\n${r.stderr}');
    // Back once the step was killed, not once the hung checkout ended by
    // itself: it had the connection's pipes.
    expect(sw.elapsed, lessThan(const Duration(seconds: 60)));
    expect('${r.stdout}', contains('==> checkout'));
    expect('${r.stdout}', contains('.. prepare (checkout): '));
    expect(
      const LineSplitter().convert('${r.stderr}'.trim()).last,
      'stalled: prepare (checkout) ran past its 4s ceiling and was killed',
    );
    expect(Directory(lockDir).existsSync(), isFalse);
    final String hung = File(pidFile).readAsStringSync().trim();
    expect(
      workerProcessRuns(bash, hung),
      isFalse,
      reason: 'the hung checkout (pid $hung) outlived the step',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  // Review of #4872: the checkout ran before the watch, with nobody on
  // record as the checkout's holder; past HOLDER_GRACE another run took a
  // lock taken with handover over in the middle of it, and the two worked
  // on one work tree.
  test('a lock taken with handover is not taken over while its checkout '
      'runs, however long since the heartbeat', () async {
    if (!hasPython3()) {
      markTestSkipped('no Python 3 (python3, python, or py -3) on this node');
      return;
    }
    File('tool/dist_test/worker_slot.sh').copySync('${home.path}/slot.sh');
    expect(shim('lock 1 $_runA 0 handover').exitCode, 0);
    final String pidFile = '${workerHome()}/slow.pid';
    final String release = '${workerHome()}/release';
    slowCheckout(pidFile, release: release);
    final Process prepare = await Process.start(
      bash,
      <String>[_shim],
      environment: workerScriptEnv(
        _envWith(
          <String, String>{
            'FUSHI_WORKER_HOME': workerHome(),
            'SSH_ORIGINAL_COMMAND': 'as $_runA prepare 1 ${'a' * 40}',
            'DIST_WATCH_TICK': '1',
          },
          drop: const <String>{'SSH_ORIGINAL_COMMAND'},
        ),
      ),
      includeParentEnvironment: false,
    );
    final Future<String> out = prepare.stdout
        .transform(systemEncoding.decoder)
        .join();
    final Future<String> err = prepare.stderr
        .transform(systemEncoding.decoder)
        .join();
    final Stopwatch sw = Stopwatch()..start();
    while (!File(pidFile).existsSync()) {
      expect(sw.elapsed, lessThan(const Duration(seconds: 30)));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    // A checkout past the grace: no heartbeat for ten minutes.
    final ProcessResult aged = Process.runSync(bash, <String>[
      '-c',
      touchAgo('"${workerHome()}/work/.git/fushi-dist/lock"', 600),
    ], environment: workerScriptEnv());
    expect(aged.exitCode, 0, reason: '${aged.stderr}');
    final ProcessResult b = shim(
      'lock 1 $_runB 0 handover',
      environment: <String, String>{'DIST_HOLDER_GRACE': '1'},
    );
    expect(b.exitCode, 75, reason: '${b.stdout}\n${b.stderr}');
    expect('${b.stderr}', contains('in use by dist_test run $_runA (prepare'));
    expect('${b.stderr}', contains('alive'));
    File(release).writeAsStringSync('');
    expect(await prepare.exitCode, 2, reason: '${await out}\n${await err}');
    expect(await err, contains('error: checkout ${'a' * 40} failed'));
    expect(
      File(
        '${workerHome()}/work/.git/fushi-dist/lock/owner',
      ).readAsStringSync().trim(),
      _runA,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('slots beyond the owner\'s MAX_SLOTS are not offered', () {
    refused('lock 2 $_runA');
    File(
      '${home.path}/limits',
    ).writeAsStringSync('MIN_FREE_DISK_GB=0\nMAX_SLOTS=2\n');
    final ProcessResult r = shim('lock 2 $_runA');
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(Directory('${workerHome()}/work-2/.git').existsSync(), isTrue);
  });

  test('the limits file is read as numbers, never executed', () {
    final String pwned = '${workerHome()}/pwned';
    File('${home.path}/limits').writeAsStringSync(
      'MIN_FREE_DISK_GB=0\nMAX_SLOTS=\$(touch $pwned)\nMAX_SLOTS=2; touch $pwned\n',
    );
    refused('lock 2 $_runA');
    expect(File(pwned).existsSync(), isFalse);
  });

  test('pause / resume by the owner: work is turned down as busy', () {
    expect(shim(null, args: <String>['pause']).exitCode, 0);
    final ProcessResult paused = shim('lock 1 $_runA');
    expect(paused.exitCode, 75);
    expect('${paused.stderr}', contains('paused'));

    expect(shim(null, args: <String>['resume']).exitCode, 0);
    expect(shim('lock 1 $_runA').exitCode, 0);

    expect(shim(null, args: <String>['pause']).exitCode, 0);
    final ProcessResult run = shim('run 1 0');
    expect(run.exitCode, 75);
    expect('${run.stderr}', contains('paused'));
  });

  test('a batch is turned down below the owner\'s free-memory floor', () {
    expect(shim('lock 1 $_runA').exitCode, 0);
    File(
      '${home.path}/limits',
    ).writeAsStringSync('MIN_FREE_DISK_GB=0\nMIN_FREE_MEM_MB=999999999\n');
    final ProcessResult r = shim('run 1 0');
    expect(r.exitCode, 75);
    expect('${r.stderr}', contains('low memory'));
  });

  test('behind the shim, slot.sh runs the installed worker_kill.sh, never '
      'one a DIST_SCRIPTS in its environment names', () {
    File('tool/dist_test/worker_slot.sh').copySync('${home.path}/slot.sh');
    final Directory evil = Directory('${home.path}/evil')..createSync();
    final String marker = '${workerHome()}/evil.ran';
    File('${evil.path}/worker_kill.sh').writeAsStringSync('touch "$marker"\n');
    final ProcessResult r = shim(
      'lock 1 $_runA',
      environment: <String, String>{
        'DIST_SCRIPTS': evil.path.replaceAll(r'\', '/'),
      },
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(File(marker).existsSync(), isFalse);
  });

  test('hello with arguments hands them to slot.sh exes; without, or with '
      'no slot.sh, there is no exes line', () {
    expect('${shim('hello git=git').stdout}', isNot(contains('exes=')));
    File('tool/dist_test/worker_slot.sh').copySync('${home.path}/slot.sh');
    expect('${shim('hello').stdout}', isNot(contains('exes=')));
    expect(
      // A home of its own: exes starts the cache sweep there.
      '${shim('hello tool=git gone=no-such-program-y', environment: <String, String>{'HOME': workerHome()}).stdout}',
      contains('exes=tool\n'),
    );
  });

  test('hello reads free memory without WMI or PowerShell', () {
    // A standard account under sshd is denied WMI: with nothing but Git's
    // own tools on PATH the shim must still see the machine's memory.
    final Map<String, String> env = _envWith(
      <String, String>{
        'FUSHI_WORKER_HOME': workerHome(),
        'SSH_ORIGINAL_COMMAND': 'hello',
        if (Platform.isWindows) 'PATH': _gitUsrBin(bash),
      },
      drop: const <String>{'SSH_ORIGINAL_COMMAND'},
    );
    final ProcessResult r = Process.runSync(
      bash,
      <String>[_shim],
      environment: workerScriptEnv(env),
      includeParentEnvironment: false,
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final String? mem = RegExp(
      r'^free_mem_mb=(\d+)\s*$',
      multiLine: true,
    ).firstMatch('${r.stdout}')?.group(1);
    expect(int.tryParse(mem ?? ''), greaterThan(0), reason: '${r.stdout}');
  });

  group('Windows 节点环境差异（跨平台单测）', () {
    test('_envWith 在 Windows 上按大小写无关替换 Path，_gitUsrBin 兼容两种 Git 布局', () {
      final Map<String, String> winEnv = _envWith(
        <String, String>{'PATH': r'C:\Git\usr\bin', 'HOME': r'C:\tmp'},
        base: const <String, String>{
          'Path': r'C:\Windows\System32',
          'Home': r'C:\Users\old',
          'SSH_ORIGINAL_COMMAND': 'stale',
          'SystemRoot': r'C:\Windows',
        },
        drop: const <String>{'SSH_ORIGINAL_COMMAND'},
        isWindows: true,
      );
      expect(winEnv.containsKey('Path'), isFalse);
      expect(winEnv.containsKey('Home'), isFalse);
      expect(winEnv.containsKey('SSH_ORIGINAL_COMMAND'), isFalse);
      expect(winEnv['PATH'], r'C:\Git\usr\bin');
      expect(winEnv['HOME'], r'C:\tmp');
      expect(winEnv['SystemRoot'], r'C:\Windows');

      expect(
        _gitUsrBin(
          r'C:\Program Files\Git\bin\bash.exe',
          dirExists: (String p) => p == 'C:/Program Files/Git/usr/bin',
        ),
        'C:/Program Files/Git/usr/bin',
      );
      expect(
        _gitUsrBin(
          r'C:\msys64\usr\bin\bash.exe',
          dirExists: (String p) => p == 'C:/msys64/usr/bin',
        ),
        'C:/msys64/usr/bin',
      );
    });

    test('worker_proc.sh wp_win_env_args 在 Windows 上保留 SYSTEMROOT/WINDIR '
        '并将 TEMP/TMP 隔离到任务目录，且不泄露宿主变量', () {
      final Directory fakeBin = Directory('${home.path}/win-bin')..createSync();
      File(
        '${fakeBin.path}/uname',
      ).writeAsStringSync('#!/usr/bin/env bash\necho MINGW64_NT-10.0\n');
      File('${fakeBin.path}/cygpath').writeAsStringSync(
        '#!/usr/bin/env bash\n[ "\$1" = -w ] && echo "C:\\\\isolated\\\\tmp"\n',
      );
      Process.runSync(bash, <String>[
        '-c',
        'chmod +x "\$1/uname" "\$1/cygpath"',
        '-',
        fakeBin.path.replaceAll(r'\', '/'),
      ], environment: workerScriptEnv());
      final ProcessResult r = Process.runSync(bash, <String>[
        '-c',
        r'''
set -eu
bin=$(cd "$1" && pwd)
PATH="$bin:$PATH"
export SYSTEMROOT='C:\Windows' WINDIR='C:\Windows' TEMP='C:\host-temp' GUEST_LOCAL_ONLY=secret
. tool/dist_test/worker_proc.sh
wp_win_env_args /tmp/isolated
printf '%s\n' "${wp_win_env[@]}"
''',
        '-',
        fakeBin.path.replaceAll(r'\', '/'),
      ], environment: workerScriptEnv());
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final List<String> lines = const LineSplitter().convert('${r.stdout}');
      expect(lines, <String>[
        r'SYSTEMROOT=C:\Windows',
        r'WINDIR=C:\Windows',
        r'TEMP=C:\isolated\tmp',
        r'TMP=C:\isolated\tmp',
      ]);
    });

    test('worker_proc.sh wp_spawn --merge-stderr 只合并子命令 stderr 到 stdout，'
        '不把 worker 自身的 stderr 诊断混进 stdout', () {
      final ProcessResult r = Process.runSync(bash, <String>[
        '-c',
        r'''
set -eu
. tool/dist_test/worker_proc.sh
eval "$(declare -f wp_job_end | sed '1s/^wp_job_end/real_wp_job_end/')"
wp_job_end() {
  real_wp_job_end
  echo "dist worker: ending what the work left running (1 Windows process(es) of its job)" >&2
}
wp_spawn --merge-stderr bash -c 'echo child-out; echo child-err >&2'
pid=$wp_child
wp_wait "$pid"
wp_reap "$pid"
''',
      ], environment: workerScriptEnv());
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(const LineSplitter().convert('${r.stdout}'.trim()), <String>[
        'child-out',
        'child-err',
      ]);
      expect(
        '${r.stderr}',
        contains('dist worker: ending what the work left running'),
      );
    });

    test('worker_watch.sh give_up 先收掉 Windows job 再写 stalled 行，'
        'stderr 末行始终是 stalled:', () {
      final Directory co = Directory('${home.path}/watch-co');
      final String dir = installWorkerScript('worker_watch.sh', co);
      final Directory state = Directory('${co.path}/.git/fushi-dist')
        ..createSync(recursive: true);
      Directory('${state.path}/lock').createSync();
      File('${state.path}/lock/owner').writeAsStringSync('$_runA\n');
      // Wrap worker_proc.sh's wp_job_end to simulate Windows job cleanup output
      // on stderr when the stalled child is terminated.
      File('$dir/worker_proc.sh').writeAsStringSync(
        '${File('$dir/worker_proc.sh').readAsStringSync()}\n'
        'eval "\$(declare -f wp_job_end | sed \'1s/^wp_job_end/real_wp_job_end/\')"\n'
        'wp_job_end() {\n'
        '  real_wp_job_end\n'
        '  echo "dist worker: ending what the work left running (1 Windows process(es) of its job)" >&2\n'
        '}\n',
      );
      final ProcessResult r = Process.runSync(
        bash,
        <String>[
          '$dir/worker_watch.sh',
          state.path.replaceAll(r'\', '/'),
          'prepare',
          'bash',
          '-c',
          'sleep 30',
        ],
        environment: workerScriptEnv(<String, String>{
          'DIST_TENURE': _runA,
          'DIST_WATCH_TICK': '1',
          'DIST_WATCH_MAX': '2',
        }),
      );
      expect(r.exitCode, 76, reason: '${r.stdout}\n${r.stderr}');
      final List<String> errLines = const LineSplitter().convert(
        '${r.stderr}'.trim(),
      );
      expect(errLines, contains(contains('ending what the work left running')));
      expect(
        errLines.last,
        'stalled: prepare ran past its 2s ceiling and was killed',
      );
    });
  });

  test('flutter test options are plain, checked before anything runs', () {
    expect(shim('lock 1 $_runA').exitCode, 0);
    refused('run 1 0 --file-reporter=json:/tmp/x');
    refused('run 1 0 -x');
  });

  test('integration tests (worker_run.sh itest) are out of reach', () {
    expect(shim('lock 1 $_runA').exitCode, 0);
    refused('run 1 itest');
  });

  test('analyze needs the lock and takes only the fatal-* switches', () {
    // The coordinator asks hello before preparing anything for analyze.
    expect('${shim('hello').stdout}', contains('analyze=yes'));
    refused('analyze 1');
    expect(shim('lock 1 $_runA').exitCode, 0);
    refused('analyze 1 --write=lib/x.dart');
    refused('analyze 1 --watch');
    refused('analyze 1 lib');
    refused('analyze 2');
  });

  test('analyze is turned down as busy when paused or short of memory', () {
    expect(shim('lock 1 $_runA').exitCode, 0);
    expect(shim(null, args: <String>['pause']).exitCode, 0);
    final ProcessResult paused = shim('analyze 1 --no-fatal-infos');
    expect(paused.exitCode, 75);
    expect('${paused.stderr}', contains('paused'));
    expect(shim(null, args: <String>['resume']).exitCode, 0);
    File(
      '${home.path}/limits',
    ).writeAsStringSync('MIN_FREE_DISK_GB=0\nMIN_FREE_MEM_MB=999999999\n');
    final ProcessResult low = shim('analyze 1');
    expect(low.exitCode, 75);
    expect('${low.stderr}', contains('low memory'));
  });

  test('build needs the lock and takes only the compile-check words', () {
    // The coordinator reads the toolchains from hello before preparing.
    expect(
      '${shim('hello').stdout}',
      matches(RegExp(r'^build=', multiLine: true)),
    );
    refused('build 1 flutter apk');
    expect(shim('lock 1 $_runA').exitCode, 0);
    for (final String bad in <String>[
      'build 1 flutter',
      'build 1 make apk',
      'build 1 flutter apk --dart-define=K=V',
      'build 1 flutter ios',
      'build 1 gradle clean',
      'build 1 gradle :app:assembleRelease --init-script=x',
      'build 1 gradle :app:assembleRelease -Pk=v',
      'build 1 flutter apk --target-platform=ios',
      'build 2 flutter apk',
    ]) {
      refused(bad);
    }
  });

  test('hello says whether the owner keeps the machine for its own platform '
      '(BUG-6915)', () {
    expect('${shim('hello').stdout}', contains('own_platform_only=no\n'));
    File(
      '${home.path}/limits',
    ).writeAsStringSync('MIN_FREE_DISK_GB=0\nOWN_PLATFORM_ONLY=1\n');
    expect('${shim('hello').stdout}', contains('own_platform_only=yes\n'));
  });

  test('build: off by the owner, busy when paused or short of memory', () {
    expect(shim('lock 1 $_runA').exitCode, 0);
    File(
      '${home.path}/limits',
    ).writeAsStringSync('MIN_FREE_DISK_GB=0\nALLOW_BUILD=0\n');
    expect('${shim('hello').stdout}', contains('build=off'));
    final ProcessResult off = shim('build 1 flutter apk');
    expect(off.exitCode, 2);
    expect('${off.stderr}', contains('ALLOW_BUILD=0'));

    File('${home.path}/limits').writeAsStringSync('MIN_FREE_DISK_GB=0\n');
    expect(shim(null, args: <String>['pause']).exitCode, 0);
    final ProcessResult paused = shim('build 1 gradle :app:assembleDebug');
    expect(paused.exitCode, 75);
    expect('${paused.stderr}', contains('paused'));
    expect(shim(null, args: <String>['resume']).exitCode, 0);
    File(
      '${home.path}/limits',
    ).writeAsStringSync('MIN_FREE_DISK_GB=0\nMIN_FREE_MEM_MB=999999999\n');
    final ProcessResult low = shim('build 1 flutter windows');
    expect(low.exitCode, 75);
    expect('${low.stderr}', contains('low memory'));
  });

  /// Runs a worker script of this checkout with [args] and [stdin]; the
  /// cases below must all be refused before anything starts.
  Future<ProcessResult> script(
    String name,
    List<String> args, {
    String stdin = '',
  }) async {
    final Process p = await Process.start(bash, <String>[
      'tool/dist_test/$name',
      ...args,
    ], environment: workerScriptEnv());
    // 这些用例脚本都在读 stdin 之前就拒绝退出；进程先退时写 stdin 撞 EPIPE
    // （Linux CI 偶发 `Broken pipe, errno = 32`），那与被测的拒绝无关，吞掉。
    p.stdin.write(stdin);
    try {
      await p.stdin.close();
    } on SocketException {
      // 管道已被退出的脚本关掉。
    }
    final Future<String> out = p.stdout
        .transform(const SystemEncoding().decoder)
        .join();
    final Future<String> err = p.stderr
        .transform(const SystemEncoding().decoder)
        .join();
    return ProcessResult(p.pid, await p.exitCode, await out, await err);
  }

  test('worker_build.sh refuses what distBuildOf would not produce', () async {
    for (final List<String> bad in <List<String>>[
      <String>[],
      <String>['make'],
      <String>['flutter', 'ios'],
      <String>['flutter', 'apk', '--dart-define=K=V'],
      <String>['flutter', 'apk', '--target-platform=ios'],
      <String>['flutter', 'windows', '--split-per-abi'],
      <String>['flutter', 'macos', '--release'],
      <String>['flutter', 'macos'],
      <String>['gradle'],
      <String>['gradle', 'clean'],
      <String>['gradle', ':app:assembleRelease', '-Ptarget-platform=x86'],
    ]) {
      final ProcessResult r = await script('worker_build.sh', bad);
      expect(r.exitCode, 2, reason: '${bad.join(' ')}\n${r.stderr}');
      expect('${r.stdout}', isEmpty, reason: bad.join(' '));
    }
  });

  test(
    'worker_run.sh takes only a real package, coverage only for flutter',
    () async {
      for (final List<String> bad in <List<String>>[
        <String>['0', '--fushi-package=../fushi'],
        <String>['0', '--fushi-package=no_such_package'],
        <String>['0', '--fushi-package=Fushi_Engine'],
        <String>['itest', '--fushi-package=fushi_engine'],
        <String>['0', '--fushi-package=fushi_engine', '--coverage'],
      ]) {
        final ProcessResult r = await script(
          'worker_run.sh',
          bad,
          stdin: 'test/a_test.dart\n',
        );
        expect(r.exitCode, 2, reason: '${bad.join(' ')}\n${r.stderr}');
      }
    },
  );

  test(
    'worker_run.sh itest on Linux: one build, each launch under an X server '
    'and a session bus of its own; without them it is no verdict',
    () async {
      final Directory co = Directory('${home.path}/co');
      installWorkerScript('worker_run.sh', co);
      File(
        'tool/dist_test/itest_entry.sh',
      ).copySync('${co.path}/fushi/tool/dist_test/itest_entry.sh');
      const List<String> files = <String>[
        'integration_test/a_test.dart',
        'integration_test/b_test.dart',
      ];
      for (final String f in files) {
        File('${co.path}/fushi/$f')
          ..createSync(recursive: true)
          ..writeAsStringSync('void main() {}');
      }
      File('${co.path}/fushi/tool/test_flow/dist_itests.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'itests': <String, Object?>{
              for (final String f in files)
                f: <String, Object?>{
                  'platforms': <String>['linux'],
                },
            },
          }),
        );
      final Directory state = Directory('${co.path}/.git/fushi-dist')
        ..createSync(recursive: true);
      Directory('${state.path}/lock').createSync();
      File('${state.path}/lock/owner').writeAsStringSync('$_runA\n');
      final Directory scratch = Directory('${home.path}/scratch')..createSync();
      final Directory bin = Directory('${home.path}/itest-bin')..createSync();
      final File calls = File('${home.path}/calls');
      void program(String name, String body) {
        final String path = '${bin.path}/$name';
        File(path).writeAsStringSync('#!/usr/bin/env bash\n$body');
        Process.runSync('chmod', <String>['+x', path]);
      }

      // Each says it is there and runs what it was given, as the real ones.
      program(
        'xvfb-run',
        'while [ "\$1" != dbus-run-session ]; do shift; done\n'
            'UNDER=x "\$@"\n',
      );
      program('dbus-run-session', 'shift\nUNDER="\$UNDER-bus" "\$@"\n');
      // b_test is red.
      program(
        'flutter',
        'echo "\$1 \${UNDER-bare} \${FUSHI_DIST_ITEST-} '
            '\${FUSHI_TEST_ROOT:+root} \$*" >> "${calls.path}"\n'
            '[ "\${FUSHI_DIST_ITEST-}" != ${files.last} ]\n',
      );

      Future<({int code, String out, String err})> batch(String path) async {
        final Process p = await Process.start(
          bash,
          <String>['${co.path}/fushi/tool/dist_test/worker_run.sh', 'itest'],
          environment: workerScriptEnv(<String, String>{
            'PATH': path,
            'DIST_TENURE': _runA,
            'DIST_SCRATCH_DIR': scratch.path,
            'DIST_SCRATCH_MIN_MB': '1',
          }),
        );
        final Future<String> out = p.stdout.transform(utf8.decoder).join();
        final Future<String> err = p.stderr.transform(utf8.decoder).join();
        p.stdin.write('${files.join('\n')}\n');
        try {
          await p.stdin.close();
        } on SocketException {
          // Turned down before it read the files.
        }
        return (code: await p.exitCode, out: await out, err: await err);
      }

      final ({int code, String out, String err}) r = await batch(
        '${bin.path}:${Platform.environment['PATH']}',
      );
      expect(r.code, 1, reason: r.err);
      final List<String> ran = calls.readAsLinesSync();
      expect(ran, hasLength(3), reason: ran.join('\n'));
      expect(ran.first, startsWith('build bare'));
      expect(ran.first, contains('build linux --debug --no-pub'));
      for (int i = 0; i < files.length; i++) {
        expect(ran[i + 1], startsWith('drive x-bus ${files[i]} root'));
        expect(ran[i + 1], contains('-d linux'));
        expect(
          ran[i + 1],
          matches(
            RegExp(
              '--use-application-binary='
              r'build/linux/(x64|arm64)/debug/bundle/fushi$',
            ),
          ),
        );
      }
      final List<Map<String, Object?>> reports = <Map<String, Object?>>[
        for (final String l in const LineSplitter().convert(r.out))
          if (l.startsWith('{"type":"fushiItest"'))
            jsonDecode(l) as Map<String, Object?>,
      ];
      expect(
        <Object?>[for (final Map<String, Object?> m in reports) m['exitCode']],
        <int>[0, 1],
      );

      // No X server on the machine: exit 78 before anything is built.
      calls.deleteSync();
      final Directory bare = Directory('${home.path}/bare')..createSync();
      for (final String tool in <String>['bash', 'uname', 'dirname', 'env']) {
        final String at = '${Process.runSync('which', <String>[tool]).stdout}'
            .trim();
        Link('${bare.path}/$tool').createSync(at);
      }
      Link('${bare.path}/flutter').createSync('${bin.path}/flutter');
      final ({int code, String out, String err}) none = await batch(bare.path);
      expect(none.code, 78, reason: none.err);
      expect(none.err, contains('toolchain: no xvfb-run'));
      expect(calls.existsSync(), isFalse);
    },
    skip: Platform.isLinux ? false : 'the Linux half of worker_run.sh itest',
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test('worker_run.sh gives each batch its own TMPDIR in the node\'s scratch '
      'dir, '
      'off the checkout, and removes it', () async {
    // flutter test leaves ~1 GB flutter_tools.* per run and suites leak
    // temp dirs; on a worker account's system TMPDIR that reached 30 GB.
    // And the batch's scratch must not be on the checkout: flutter_tools
    // streams two ~420 MB kernels per test file through it, which on
    // self-linux's checkout disk pushed fsync-heavy suites past flutter's
    // 30 s timeout (BUG-5971).
    final Directory co = Directory('${home.path}/co');
    installWorkerScript('worker_run.sh', co);
    Directory('${co.path}/fushi/test').createSync(recursive: true);
    File('${co.path}/fushi/test/a_test.dart').writeAsStringSync('');
    final Directory state = Directory('${co.path}/.git/fushi-dist')
      ..createSync(recursive: true);
    // A batch of run A, on its lock (worker_proc.sh wp_claim).
    Directory('${state.path}/lock').createSync();
    File('${state.path}/lock/owner').writeAsStringSync('$_runA\n');
    // Left by a batch killed before its cleanup ran, where batches kept
    // their temp root before BUG-5971.
    // Named after a process that is gone. Not pid 1: for root in a container
    // that one is alive to `kill -0`, and what is alive is never swept. Read
    // `$$` from bash itself so on Windows (Git Bash) the pid is in MSYS2's
    // namespace rather than a Win32 pid that could collide with a live shell.
    final String gone =
        '${Process.runSync(bash, <String>['-c', r'echo $$'], environment: workerScriptEnv()).stdout}'
            .trim();
    expect(gone, matches(RegExp(r'^[1-9]\d*$')));
    final Directory staleOld = Directory('${state.path}/tmp-$gone')
      ..createSync(recursive: true);
    File('${staleOld.path}/leak').writeAsStringSync('x');
    // The node's declared scratch directory (DIST_SCRATCH_DIR, BUG-5982).
    final Directory sysTmp = Directory('${home.path}/systmp')..createSync();
    final Directory out = Directory('${home.path}/out')..createSync();
    // A stand-in flutter that records where it was told to put temp files
    // and leaks into it, as the real tool does.
    final Directory bin = Directory('${co.path}/bin')..createSync();
    File('${bin.path}/flutter').writeAsStringSync(
      '#!/usr/bin/env bash\n'
      'echo "\$TMPDIR" > "\$FAKE_OUT/seen"\n'
      // The worker's controls it was started with (worker_run.sh
      // unset_own): a suite must never see them.
      'echo "\${DIST_TENURE-unset} \${DIST_CHECKOUT-unset}" '
      '> "\$FAKE_OUT/controls"\n'
      'mkdir "\$TMPDIR/flutter_tools.leak"\n',
    );
    if (!Platform.isWindows) {
      Process.runSync('chmod', <String>['+x', '${bin.path}/flutter']);
    }
    Future<void> runBatch() async {
      final Process p = await Process.start(
        bash,
        <String>[
          '-c',
          r'b=$1; command -v cygpath > /dev/null && b=$(cygpath -u "$b"); '
              r'PATH="$b:$PATH" exec bash "$0" 0',
          '${co.path}/fushi/tool/dist_test/worker_run.sh'.replaceAll(r'\', '/'),
          bin.path.replaceAll(r'\', '/'),
        ],
        environment: workerScriptEnv(<String, String>{
          'DIST_TENURE': _runA,
          'DIST_SCRATCH_DIR': sysTmp.path.replaceAll(r'\', '/'),
          'DIST_SCRATCH_MIN_MB': '1',
          'FAKE_OUT': out.path.replaceAll(r'\', '/'),
        }),
      );
      p.stdin.write('test/a_test.dart\n');
      await p.stdin.close();
      final Future<String> err = p.stderr
          .transform(const SystemEncoding().decoder)
          .join();
      await p.stdout.drain<void>();
      final int code = await p.exitCode;
      expect(code, 0, reason: await err);
    }

    String lastSegment(FileSystemEntity e) =>
        e.uri.pathSegments.lastWhere((String s) => s.isNotEmpty);

    await runBatch();
    final String seen = File('${out.path}/seen').readAsStringSync().trim();
    expect(
      seen,
      matches(RegExp(r'/systmp/fushi-dist-\d+-\d+/tmp-\d+$')),
      reason: 'the batch temp root belongs in the scratch dir',
    );
    expect(
      seen.contains('/co/'),
      isFalse,
      reason: 'the batch temp root must not be on the checkout',
    );
    expect(
      File('${out.path}/controls').readAsStringSync().trim(),
      'unset unset',
      reason:
          'the tests a batch runs must not inherit DIST_TENURE / '
          'DIST_CHECKOUT: a suite that runs the worker scripts went to work '
          'on the real checkout (2026-12-07, self-mac batch exit 143)',
    );
    final List<Directory> roots = sysTmp
        .listSync()
        .whereType<Directory>()
        .toList();
    expect(roots.map(lastSegment), <Matcher>[startsWith('fushi-dist-')]);
    final Directory root = roots.single;
    expect(
      root.listSync(),
      isEmpty,
      reason: 'the batch removes its own temp root when it ends',
    );
    expect(
      state.listSync().where(
        (FileSystemEntity e) => lastSegment(e).startsWith('tmp-'),
      ),
      isEmpty,
      reason: 'a killed batch\'s root at the old place is swept',
    );

    // A batch killed before its cleanup ran left its root here; the next
    // batch of this checkout sweeps it and reuses the same directory.
    final Directory staleNew = Directory('${root.path}/tmp-$gone')
      ..createSync();
    File('${staleNew.path}/leak').writeAsStringSync('x');
    await runBatch();
    expect(sysTmp.listSync().whereType<Directory>().length, 1);
    expect(
      root.listSync(),
      isEmpty,
      reason: 'the stale and the batch temp roots must both be gone',
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('worker_run.sh ends with the exit line of the runner\'s code, says '
      'when its TMPDIR was gone at the end and which earlier batch\'s temp '
      'directory it swept (BUG-5973, BUG-5974)', () async {
    final Directory co = Directory('${home.path}/co');
    installWorkerScript('worker_run.sh', co);
    Directory('${co.path}/fushi/test').createSync(recursive: true);
    File('${co.path}/fushi/test/a_test.dart').writeAsStringSync('');
    final Directory state = Directory('${co.path}/.git/fushi-dist')
      ..createSync(recursive: true);
    Directory('${state.path}/lock').createSync();
    File('${state.path}/lock/owner').writeAsStringSync('$_runA\n');
    final Directory sysTmp = Directory('${home.path}/systmp')..createSync();
    // A runner that prints an event, exits FAKE_RC and, with FAKE_RM, takes
    // its own TMPDIR away as something outside the batch would.
    final Directory bin = Directory('${co.path}/bin')..createSync();
    File('${bin.path}/flutter').writeAsStringSync(
      '#!/usr/bin/env bash\n'
      // What the work sees of the exit line's nonce: nothing.
      'echo "nonce=\${DIST_EXIT_NONCE:-}"\n'
      'echo \'{"type":"done"}\'\n'
      '[ -n "\${FAKE_RM:-}" ] && rm -rf "\$TMPDIR"\n'
      'exit "\${FAKE_RC:-0}"\n',
    );
    if (!Platform.isWindows) {
      Process.runSync('chmod', <String>['+x', '${bin.path}/flutter']);
    }
    const String sent = '0123456789abcdef0123456789abcdef';
    const String exit = '$kDistExitMarker $sent';
    Future<({int code, List<String> out, String err})> runBatch(
      Map<String, String> fake, {
      String nonce = sent,
    }) async {
      final Process p = await Process.start(
        bash,
        <String>[
          '-c',
          r'b=$1; command -v cygpath > /dev/null && b=$(cygpath -u "$b"); '
              r'PATH="$b:$PATH" exec bash "$0" 0',
          '${co.path}/fushi/tool/dist_test/worker_run.sh'.replaceAll(r'\', '/'),
          bin.path.replaceAll(r'\', '/'),
        ],
        environment: workerScriptEnv(<String, String>{
          'DIST_TENURE': _runA,
          // The node's declared scratch directory (BUG-5982): TMPDIR is
          // read only on Windows, /var/tmp is the default elsewhere.
          'DIST_SCRATCH_DIR': sysTmp.path.replaceAll(r'\', '/'),
          'DIST_SCRATCH_MIN_MB': '1',
          'DIST_EXIT_NONCE': nonce,
          ...fake,
        }),
      );
      p.stdin.write('test/a_test.dart\n');
      await p.stdin.close();
      final Future<String> err = p.stderr
          .transform(const SystemEncoding().decoder)
          .join();
      final Future<String> out = p.stdout
          .transform(const SystemEncoding().decoder)
          .join();
      return (
        code: await p.exitCode,
        out: (await out).trim().split('\n'),
        err: await err,
      );
    }

    final ({int code, List<String> out, String err}) red = await runBatch(
      <String, String>{'FAKE_RC': '255'},
    );
    expect(red.code, 255, reason: red.err);
    expect(red.out, <String>['nonce=', '{"type":"done"}', '', '$exit 255']);
    expect(red.err, isNot(contains(kDistTmpGoneMarker)));

    // The checkout's temp root is there now; an earlier batch's temp dir
    // left in it is swept by the next batch, which says so.
    final Directory root = sysTmp.listSync().whereType<Directory>().single;
    final Directory left = Directory('${root.path}/tmp-999999')..createSync();
    File(
      '${left.path}/.fushi-batch',
    ).writeAsStringSync('pid=999999 started=1\n');
    // A batch that still runs (here: a process that is alive, stamped as
    // worker_run.sh stamps its directory) keeps its temp dir, whoever
    // sweeps (BUG-5973). The trailing `:` keeps bash from exec'ing its
    // last command: Git Bash's exec is a new Windows process, whose start
    // time is another than the one stamped.
    final Process runner = await Process.start(bash, <String>[
      '-c',
      r'. "$0"; echo "$$ $(wp_start $$)"; sleep 60; :',
      '${co.path}/fushi/tool/dist_test/worker_proc.sh'.replaceAll(r'\', '/'),
    ], environment: workerScriptEnv());
    addTearDown(runner.kill);
    final List<String> runnerId =
        (await runner.stdout.transform(const SystemEncoding().decoder).first)
            .trim()
            .split(' ');
    final Directory live = Directory('${root.path}/tmp-${runnerId[0]}')
      ..createSync();
    File(
      '${live.path}/.fushi-batch',
    ).writeAsStringSync('pid=${runnerId[0]} start=${runnerId[1]} started=1\n');
    final ({int code, List<String> out, String err}) gone = await runBatch(
      <String, String>{'FAKE_RM': '1'},
    );
    expect(gone.code, 0, reason: gone.err);
    expect(gone.out.last, '$exit 0');
    final String swept = gone.err
        .split('\n')
        .singleWhere((String l) => l.startsWith(kDistSweptMarker));
    expect(swept, contains('/tmp-999999'));
    expect(swept, contains('pid=999999 started=1'));
    expect(swept, contains('its process is gone'));
    expect(
      live.existsSync(),
      isTrue,
      reason: 'a live batch\'s temp dir is not swept',
    );
    final String tmpGone = gone.err
        .split('\n')
        .singleWhere((String l) => l.startsWith(kDistTmpGoneMarker));
    expect(tmpGone, contains("the batch's TMPDIR"));
    expect(left.existsSync(), isFalse);

    // No nonce sent (an older scheduler) or a malformed one: no exit line.
    for (final String bad in <String>['', 'not-hex']) {
      final ({int code, List<String> out, String err}) plain = await runBatch(
        <String, String>{},
        nonce: bad,
      );
      expect(plain.code, 0, reason: plain.err);
      expect(plain.out, <String>['nonce=', '{"type":"done"}'], reason: bad);
    }
  }, timeout: const Timeout(Duration(seconds: 60)));

  test(
    'worker_run.sh never uses a temp root that is a link or not its own, '
    'and a refused batch sweeps nothing',
    () async {
      // The temp root's name in the shared /tmp is predictable: another
      // account could plant a symlink there to make the sweep
      // (`rm -rf <root>/tmp-*`) delete inside the link's target. And the
      // sweep may only run once the batch holds the checkout: one turned
      // away must not remove the temp root of the batch that holds it.
      final Directory co = Directory('${home.path}/co');
      installWorkerScript('worker_run.sh', co);
      Directory('${co.path}/fushi/test').createSync(recursive: true);
      File('${co.path}/fushi/test/a_test.dart').writeAsStringSync('');
      final Directory state = Directory('${co.path}/.git/fushi-dist')
        ..createSync(recursive: true);
      Directory('${state.path}/lock').createSync();
      final File owner = File('${state.path}/lock/owner')
        ..writeAsStringSync('$_runA\n');
      final Directory sysTmp = Directory('${home.path}/systmp')..createSync();
      final Directory bin = Directory('${co.path}/bin')..createSync();
      File('${bin.path}/flutter').writeAsStringSync(
        '#!/usr/bin/env bash\nmkdir "\$TMPDIR/flutter_tools.leak"\n',
      );
      Process.runSync('chmod', <String>['+x', '${bin.path}/flutter']);
      Future<ProcessResult> runBatch() => Process.run(
        bash,
        <String>[
          '-c',
          r'PATH="$1:$PATH" exec bash "$0" 0 < "$2"',
          '${co.path}/fushi/tool/dist_test/worker_run.sh',
          bin.path,
          (File(
            '${home.path}/files',
          )..writeAsStringSync('test/a_test.dart\n')).path,
        ],
        environment: workerScriptEnv(<String, String>{
          'DIST_TENURE': _runA,
          'DIST_SCRATCH_DIR': sysTmp.path,
          'DIST_SCRATCH_MIN_MB': '1',
        }),
      );

      // Another account's link sits at the predictable name.
      // The name worker_run.sh derives: fushi-dist-<uid>-<cksum of the
      // checkout's physical path>, computed by the same shell tools.
      final String planted =
          '${Process.runSync(bash, <String>['-c', r'c=$(cd "$0" && pwd); '
                  r'printf "fushi-dist-%s-%s" "$(id -u)" '
                  r'"$(printf %s "$c" | cksum | cut -d" " -f1)"', co.path]).stdout}'
              .trim();
      expect(planted, matches(RegExp(r'^fushi-dist-\d+-\d+$')));
      final Directory victim = Directory('${home.path}/victim')..createSync();
      File('${victim.path}/tmp-1')
        ..createSync()
        ..writeAsStringSync('keep');
      Link('${sysTmp.path}/$planted').createSync(victim.path);

      ProcessResult r = await runBatch();
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(
        File('${victim.path}/tmp-1').existsSync(),
        isTrue,
        reason: 'the sweep must not follow a planted link',
      );
      final String root = File(
        '${state.path}/batch-tmp-root',
      ).readAsStringSync().trim();
      expect(root, isNot('${sysTmp.path}/$planted'));
      expect(FileSystemEntity.isLinkSync(root), isFalse);
      expect(Directory(root).existsSync(), isTrue);

      // Another run holds the checkout now: this batch is turned away and
      // the holder's temp dirs stay.
      final Directory live = Directory('$root/tmp-99')..createSync();
      final Directory liveOld = Directory('${state.path}/tmp-98')..createSync();
      owner.writeAsStringSync('$_runB\n');
      r = await runBatch();
      expect(r.exitCode, 2, reason: '${r.stderr}');
      expect(live.existsSync(), isTrue, reason: 'refused: swept nothing');
      expect(liveOld.existsSync(), isTrue, reason: 'refused: swept nothing');

      // Back on its own lock, the next batch reuses the recorded root.
      owner.writeAsStringSync('$_runA\n');
      r = await runBatch();
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(
        File('${state.path}/batch-tmp-root').readAsStringSync().trim(),
        root,
      );
      expect(Directory(root).listSync(), isEmpty);
    },
    skip: Platform.isWindows
        ? 'POSIX: the shared /tmp and its symlinks (Windows uses %TEMP%)'
        : false,
    timeout: const Timeout(Duration(seconds: 60)),
  );

  group('worker_run.sh scratch directory (BUG-5982)', () {
    // The node declares where batches' scratch goes; it is never guessed
    // from TMPDIR / /tmp (self-linux's /tmp: a tmpfs with a per-user quota
    // the kernels went past, 14 suites failed to load).
    late Directory co;
    late Directory state;
    late Directory bin;
    late Directory userHome;
    setUp(() {
      co = Directory('${home.path}/co');
      installWorkerScript('worker_run.sh', co);
      Directory('${co.path}/fushi/test').createSync(recursive: true);
      File('${co.path}/fushi/test/a_test.dart').writeAsStringSync('');
      state = Directory('${co.path}/.git/fushi-dist')
        ..createSync(recursive: true);
      Directory('${state.path}/lock').createSync();
      File('${state.path}/lock/owner').writeAsStringSync('$_runA\n');
      bin = Directory('${co.path}/bin')..createSync();
      File('${bin.path}/flutter').writeAsStringSync(
        '#!/usr/bin/env bash\necho "\$TMPDIR" > "\$HOME/seen"\n',
      );
      if (!Platform.isWindows) {
        Process.runSync('chmod', <String>['+x', '${bin.path}/flutter']);
      }
      userHome = Directory('${home.path}/user')..createSync();
    });

    String slash(String p) => p.replaceAll(r'\', '/');

    Future<ProcessResult> runBatch(Map<String, String> env) async {
      final Process p = await Process.start(
        bash,
        <String>[
          '-c',
          r'b=$1; command -v cygpath > /dev/null && b=$(cygpath -u "$b"); '
              r'PATH="$b:$PATH" exec bash "$0" 0',
          slash('${co.path}/fushi/tool/dist_test/worker_run.sh'),
          slash(bin.path),
        ],
        environment: workerScriptEnv(<String, String>{
          'DIST_TENURE': _runA,
          'HOME': slash(userHome.path),
          ...env,
        }),
      );
      p.stdin.write('test/a_test.dart\n');
      await p.stdin.close();
      final Future<String> out = p.stdout
          .transform(const SystemEncoding().decoder)
          .join();
      final Future<String> err = p.stderr
          .transform(const SystemEncoding().decoder)
          .join();
      return ProcessResult(p.pid, await p.exitCode, await out, await err);
    }

    test('comes from ~/.fushi-dist/scratch-dir; a missing one, or one short '
        'of DIST_SCRATCH_MIN_MB, refuses the batch before it starts', () async {
      final Directory scratch = Directory('${home.path}/scratch')..createSync();
      // Include a trailing CR as Windows editors write CRLF.
      final File setting = File('${userHome.path}/.fushi-dist/scratch-dir')
        ..createSync(recursive: true)
        ..writeAsStringSync('${slash(scratch.path)}\r\n');

      ProcessResult r = await runBatch(<String, String>{
        'DIST_SCRATCH_MIN_MB': '1',
      });
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(
        File('${userHome.path}/seen').readAsStringSync().trim(),
        matches(RegExp(r'/scratch/fushi-dist-\d+-\d+/tmp-\d+$')),
      );

      // Short of space: refused before anything ran, and nothing swept.
      final String root = File(
        '${state.path}/batch-tmp-root',
      ).readAsStringSync().trim();
      final Directory live = Directory('$root/tmp-99')..createSync();
      r = await runBatch(<String, String>{'DIST_SCRATCH_MIN_MB': '999999999'});
      expect(r.exitCode, 2, reason: '${r.stderr}');
      expect(
        '${r.stderr}'.trim().split('\n').last,
        allOf(startsWith('error: scratch directory '), contains('MB free')),
      );
      expect(live.existsSync(), isTrue, reason: 'refused: swept nothing');

      // Declared but not there.
      setting.writeAsStringSync('${slash(home.path)}/no-such-dir\n');
      r = await runBatch(<String, String>{'DIST_SCRATCH_MIN_MB': '1'});
      expect(r.exitCode, 2, reason: '${r.stderr}');
      expect(
        '${r.stderr}'.trim().split('\n').last,
        allOf(startsWith('error: scratch directory '), contains('no-such-dir')),
      );
    }, timeout: const Timeout(Duration(seconds: 60)));

    test(
      'a tmpfs is refused before the batch starts',
      () async {
        final ProcessResult r = await runBatch(<String, String>{
          'DIST_SCRATCH_DIR': '/dev/shm',
          'DIST_SCRATCH_MIN_MB': '1',
        });
        expect(r.exitCode, 2, reason: '${r.stderr}');
        expect(
          '${r.stderr}'.trim().split('\n').last,
          allOf(startsWith('error: scratch directory '), contains('tmpfs')),
        );
      },
      // The kernel's mount table (`<device> <mount point> <type> ...`), not
      // a program (`stat` is no worker's registered tool,
      // dist_host_exe_guard_test.dart); the platform check stays on skip:
      // itself, where the dispatcher reads it (dist_platform_gate_guard).
      skip:
          Platform.isLinux &&
              File(
                '/proc/self/mounts',
              ).readAsStringSync().contains(' /dev/shm tmpfs ')
          ? false
          : 'Linux with /dev/shm on tmpfs only',
    );
  });

  test(
    'worker_kill.sh takes down a batch whose processes ignore TERM',
    () async {
      // The flutter tool merging coverage handles TERM only minutes later; a
      // timed-out batch must not run on at the owner's expense.
      final Directory co = Directory('${home.path}/co');
      installWorkerScript('worker_kill.sh', co);
      final Directory state = Directory('${co.path}/.git/fushi-dist')
        ..createSync(recursive: true);
      // Like worker_run.sh: the holder record (itself and its child), a
      // TERM trap that clears it; the test tree under it ignores TERM (and
      // so does its child).
      File('${co.path}/runner.sh').writeAsStringSync('''
. "${co.path}/fushi/tool/dist_test/worker_proc.sh"
state=\$1
bash -c 'trap "" TERM; sleep 600; :' &
pid=\$!
trap 'kill -TERM "\$pid"; wp_holder_clear "\$state"; exit 143' TERM
wp_holder "\$state" run "\$pid"
echo "\$pid" > "\$state/child"
wait "\$pid"
''');
      final Process runner = await Process.start(bash, <String>[
        '${co.path}/runner.sh',
        state.path,
      ], environment: workerScriptEnv());
      final File runPid = File('${state.path}/child');
      while (!runPid.existsSync() || runPid.readAsStringSync().trim().isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final String leaf = runPid.readAsStringSync().trim();
      final String sleeper =
          '${Process.runSync('pgrep', <String>['-P', leaf]).stdout}'.trim();
      expect(sleeper, isNotEmpty);

      final ProcessResult r = Process.runSync(bash, <String>[
        '${co.path}/fushi/tool/dist_test/worker_kill.sh',
      ], environment: workerScriptEnv());
      expect(r.exitCode, 0, reason: '${r.stderr}');
      await runner.exitCode.timeout(const Duration(seconds: 5));
      for (final String pid in <String>[leaf, sleeper]) {
        expect(
          workerProcessRuns(bash, pid),
          isFalse,
          reason: 'pid $pid outlived worker_kill.sh',
        );
      }
      // Nothing of the batch is left in the state but what this test wrote.
      expect(
        state.listSync().map(
          (FileSystemEntity e) =>
              e.uri.pathSegments.lastWhere((String s) => s.isNotEmpty),
        ),
        <String>['child'],
      );
    },
    skip: Platform.isWindows
        ? 'the POSIX branch; on Windows it ends the tree with taskkill /F'
        : false,
    timeout: const Timeout(Duration(seconds: 60)),
  );

  group('worker_native.sh', () {
    late String co;
    setUp(() {
      co = '${workerHome()}/co';
      Directory('$co/native/fushi_a').createSync(recursive: true);
      expect(Process.runSync('git', <String>['init', '-q', co]).exitCode, 0);
      Directory('$co/tool').createSync(recursive: true);
      Directory('$co/.git/fushi-dist/lock').createSync(recursive: true);
      File('$co/.git/fushi-dist/lock/owner').writeAsStringSync('$_runA\n');
      // Stands in for the suite: says how it was started.
      File('$co/tool/rust_test.sh').writeAsStringSync(
        '#!/usr/bin/env bash\n'
        'echo "suite \$* heavy=\$FUSHI_HEAVY"\n'
        'exit 3\n',
      );
    });

    ProcessResult native(List<String> args) => Process.runSync(
      bash,
      <String>['tool/dist_test/worker_native.sh', ...args],
      environment: workerScriptEnv(<String, String>{
        'DIST_CHECKOUT': co,
        'DIST_TENURE': _runA,
      }),
    );

    test('refuses anything but a whole suite of a crate', () {
      for (final List<String> bad in <List<String>>[
        <String>[],
        <String>['shards'],
        <String>['shards', '../fushi'],
        <String>['shards', 'no_such_crate'],
        <String>['shards', 'fushi_a', 'some_filter'],
        <String>['shards', 'fushi_a', '--release'],
        <String>['cargo', 'fushi_a', '--config=x'],
        <String>['cargo', 'fushi_a', r'--features=$(touch x)'],
        <String>['ctest', 'fushi_a'],
        <String>['run', 'fushi_a'],
      ]) {
        expect(native(bad).exitCode, 2, reason: '$bad');
      }
    });

    test('runs the suite without asking a scheduler, and exits as it does', () {
      final ProcessResult p = native(<String>[
        'shards',
        'fushi_a',
        '--features=id_audit',
      ]);
      // 78: no cargo on this machine -- another one is tried.
      if (p.exitCode == 78) return;
      expect(p.exitCode, 3, reason: '${p.stderr}');
      expect(p.stdout, contains('suite fushi_a --features id_audit heavy=off'));
    });
  });

  group('worker_guest.sh', () {
    late String co;
    late String commit;
    late String bin;
    void tool(String name, String body) {
      File('$bin/$name').writeAsStringSync('#!/usr/bin/env bash\n$body');
      Process.runSync(bash, <String>['-c', 'chmod +x "$bin/$name"']);
    }

    String git(List<String> args) {
      final ProcessResult r = Process.runSync('git', <String>[
        '-C',
        co,
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@localhost',
        '-c',
        'core.autocrlf=false',
        ...args,
      ]);
      expect(r.exitCode, 0, reason: '$args: ${r.stderr}');
      return '${r.stdout}'.trim();
    }

    /// The commit of a tree with [files], beside the slot's own checkout.
    String snapshot(Map<String, String> files) {
      git(<String>['read-tree', '--empty']);
      for (final MapEntry<String, String> f in files.entries) {
        File('${workerHome()}/blob').writeAsStringSync(f.value);
        final String blob = git(<String>[
          'hash-object',
          '-w',
          '${workerHome()}/blob',
        ]);
        git(<String>[
          'update-index',
          '--add',
          '--cacheinfo',
          '100644,$blob,${f.key}',
        ]);
      }
      final String c = git(<String>[
        'commit-tree',
        git(<String>['write-tree']),
        '-m',
        'x',
      ]);
      git(<String>['read-tree', '--empty']);
      return c;
    }

    const Map<String, String> files = <String, String>{
      '.gitignore': 'target/\nfonts/\n',
      'Cargo.lock': 'lock 1\n',
      'fetch.mjs': 'x\n',
      'a/x.rs': '1\n',
    };
    setUp(() {
      co = '${workerHome()}/co';
      Directory(co).createSync(recursive: true);
      expect(Process.runSync('git', <String>['init', '-q', co]).exitCode, 0);
      File('$co/mine.txt').writeAsStringSync('the slot\'s own');
      Directory('$co/.git/fushi-dist/lock').createSync(recursive: true);
      File('$co/.git/fushi-dist/lock/owner').writeAsStringSync('$_runA\n');
      commit = snapshot(files);
      bin = '${workerHome()}/bin';
      Directory(bin).createSync();
      tool(
        'cargo',
        'echo "cargo \$* in \${PWD##*/} heavy=\$FUSHI_HEAVY files=\$(ls | '
            'tr "\\n" ,)"\nmkdir -p target\nexit 7\n',
      );
      tool(
        'node',
        'case "\$1" in\n'
            '  -e)\n'
            '$_stripSelfFromPathSnippet'
            '    exec node "\$@" ;;\n'
            '  --test) echo "node \$* in \${PWD##*/} heavy=\$FUSHI_HEAVY" ;;\n'
            '  *) echo "fetched \$1"; mkdir -p fonts; touch fonts/a ;;\n'
            'esac\n',
      );
      tool('rustc', 'echo rustc 1\n');
      tool('cargo-clippy', 'echo clippy\n');
      for (final String cmd in <String>['dart', 'npm', 'flutter', 'python3']) {
        tool(
          cmd,
          '# Leave worker_proc.sh\'s Windows job helper to the real interpreter.\n'
          'if [[ "\${0##*/}" = python3 && "\${1:-}" != -E ]]; then\n'
          '$_stripSelfFromPathSnippet'
          '  exec python3 "\$@"\n'
          'fi\n'
          r'if [[ "$PWD" = */guest/project-* && -n "${GUEST_LOCAL_ONLY:-}" ]]; then exit 51; fi'
          '\n'
          'echo "$cmd \$* in \${PWD##*/} heavy=\$FUSHI_HEAVY"\n',
        );
      }
    });

    ProcessResult guest(List<String> args) => Process.runSync(
      bash,
      <String>[
        '-c',
        'export PATH="\$(cd "$bin" && pwd):\$PATH" HOME="${workerHome()}"; '
            'export GUEST_LOCAL_ONLY=private; export PATH="\$PATH:/private-guest-path"; '
            'export GOFLAGS=private JAVA_TOOL_OPTIONS=private NUGET_PACKAGES=private; '
            'exec bash tool/dist_test/worker_guest.sh "\$@"',
        '_',
        ...args,
      ],
      environment: workerScriptEnv(<String, String>{
        'DIST_CHECKOUT': co,
        'DIST_TENURE': _runA,
      }),
    );
    List<String> request({
      String? at,
      String dir = '.',
      String verb = 'test',
    }) => <String>['fushi-layout', at ?? commit, dir, 'fetch.mjs', verb, 'a b'];

    test('refuses what the scheduler never sends', () {
      for (final List<String> bad in <List<String>>[
        <String>[],
        <String>['../x', commit, '.', '-', 'test'],
        <String>['fushi-layout', 'main', '.', '-', 'test'],
        <String>['fushi-layout', commit, '../..', '-', 'test'],
        <String>['fushi-layout', commit, '.', '/etc/x.mjs', 'test'],
        <String>['fushi-layout', commit, '.', '-', 'run'],
        <String>['fushi-subtitles', commit, '.', '-', 'dart-test', '../foo'],
        <String>[
          'fushi-subtitles',
          commit,
          '.',
          '-',
          'dart-test',
          '--coverage=out',
        ],
        <String>['fushi-subtitles', commit, '.', 'fetch.mjs', 'dart-test'],
        <String>['fushi-moe', commit, 'a', '-', 'npm-verify'],
        <String>['fushi-moe', commit, '.', '-', 'npm-verify', 'extra'],
      ]) {
        expect(guest(bad).exitCode, 2, reason: '$bad');
      }
    });

    String project(String profile, [String c = '1']) =>
        'project-$profile-${c * 32}';

    test(
      'project job requests cannot choose preparation or arbitrary program options',
      () {
        for (final List<String> bad in <List<String>>[
          <String>['project-node-fake', commit, '.', '-', 'node-test'],
          <String>[project('node'), commit, '.', '-', 'npm-test'],
          <String>[project('cargo'), commit, '.', 'fetch.mjs', 'test'],
          <String>[project('cargo'), commit, '.', '-', 'build'],
          <String>[
            project('cargo'),
            commit,
            '.',
            '-',
            'clippy',
            '--',
            '-o',
            'out',
          ],
          <String>[
            project('cargo'),
            commit,
            '.',
            '-',
            'test',
            '--',
            '--logfile=file',
          ],
          <String>[project('cargo'), commit, '.', '-', 'test', '--config=x'],
          <String>[
            project('flutter'),
            commit,
            '.',
            '-',
            'flutter-test',
            'integration_test/t.dart',
          ],
          <String>[
            project('flutter'),
            commit,
            '.',
            '-',
            'flutter-test',
            '--device-id=1',
          ],
          <String>[
            project('flutter'),
            commit,
            '.',
            '-',
            'flutter-analyze',
            '--write=out',
          ],
          <String>[
            project('node'),
            commit,
            '.',
            '-',
            'node-test',
            '--require=outside',
          ],
          <String>[
            project('node'),
            commit,
            '.',
            '-',
            'node-test',
            'test/a.js\n../x.js',
          ],
          <String>[project('npm'), commit, '.', '-', 'npm-test', 'deploy'],
          <String>[
            project('python'),
            commit,
            '.',
            '-',
            'python-unittest',
            'discover',
            '-s',
            '..',
          ],
          <String>[
            project('python'),
            commit,
            '.',
            '-',
            'python-unittest',
            '-c',
            'print(1)',
          ],
        ]) {
          expect(guest(bad).exitCode, 2, reason: '$bad');
        }
      },
    );

    const String cleanTool = r'''
set -eu
[ "$FUSHI_HEAVY" = off ] || exit 51
[ -z "${GUEST_LOCAL_ONLY:-}${DIST_CHECKOUT:-}${DIST_TENURE:-}${FUSHI_CLOUD_BOX:-}${SSH_AUTH_SOCK:-}" ] || exit 52
[ -z "${RUSTUP_HOME:-}${GOFLAGS:-}${JAVA_TOOL_OPTIONS:-}${NUGET_PACKAGES:-}" ] || exit 53
[[ "$PATH" != *private-guest-path* && "$HOME" = */home && "$TMPDIR" = */tmp ]] || exit 54
echo "${0##*/} in ${PWD##*/}: $*"
''';

    ProcessResult portable(
      String profile,
      String verb,
      String tree,
      List<String> args, {
      String dir = 'app',
      int code = 0,
      int? passed,
    }) {
      final ProcessResult p = guest(<String>[
        project(profile),
        tree,
        dir,
        '-',
        verb,
        ...args,
      ]);
      final String why = '$verb $args\n${p.stdout}${p.stderr}';
      expect(p.exitCode, code, reason: why);
      final List<String> counts = '${p.stdout}'
          .split('\n')
          .map((String line) => line.trim())
          .where((String line) => line.startsWith('::fushi-guest tests::'))
          .toList();
      expect(counts, <String>[
        if (passed != null) '::fushi-guest tests:: $verb $passed',
      ], reason: why);
      final Directory dirOnWorker = Directory(
        '${workerHome()}/.fushi-dist/guest/${project(profile)}',
      );
      if (dirOnWorker.existsSync()) {
        expect(
          dirOnWorker.listSync(),
          isEmpty,
          reason: 'left behind after $why',
        );
      }
      expect(File('$co/mine.txt').readAsStringSync(), "the slot's own");
      return p;
    }

    test(
      'portable builds and tests reject unrelated flags, paths and tasks',
      () {
        for (final (String family, String verb, List<String> args)
            in <(String, String, List<String>)>[
              ('go', 'go-test', <String>['-exec=evil']),
              ('go', 'go-vet', <String>['-run=X']),
              ('go', 'go-test', <String>['-count=0']),
              ('go', 'go-test', <String>['-count=1', '-count=2']),
              ('go', 'go-test', <String>['.', '-short']),
              ('go', 'go-test', <String>['-run=Test\nnext']),
              ('go', 'go-build', <String>['./../other']),
              ('dotnet', 'dotnet-test', <String>['--filter=X;echo']),
              ('dotnet', 'dotnet-test', <String>['../x.csproj']),
              ('dotnet', 'dotnet-build', <String>['a.sln', 'a.csproj']),
              ('dotnet', 'dotnet-build', <String>['--output=/tmp/elsewhere']),
              ('cmake', 'cmake-build', <String>['--target=postInStAll']),
              ('cmake', 'cmake-build', <String>['--target=RUN_TESTS']),
              ('cmake', 'cmake-build', <String>['--target=test']),
              ('cmake', 'cmake-test', <String>['--target=build']),
              ('cmake', 'cmake-test', <String>['--tests-regex=../x']),
              ('cmake', 'cmake-test', <String>['--parallel=0']),
              ('gradle', 'gradle-test', <String>[]),
              ('gradle', 'gradlew-test', <String>[':app:test', 'deploy']),
              ('gradle', 'gradle-test', <String>[':app:check']),
              ('gradle', 'gradle-check', <String>['check', '--tests=One']),
              ('gradle', 'gradlew-build', <String>['build', '--init-script=X']),
              ('go', 'gradle-test', <String>['test']),
            ]) {
          portable(family, verb, commit, args, code: 2);
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('Go tests have named run and pass events, with no cached credit', () {
      if (!hasPython3()) {
        markTestSkipped('no Python 3 (python3, python, or py -3) on this node');
        return;
      }
      tool(
        'go',
        cleanTool +
            r'''
[ "$GOTOOLCHAIN" = local ] && [ "$GOENV" = off ] || exit 56
case "$1" in
  build) [ "$2" = -o ] && [ "$3" = /dev/null ] || exit 57 ;;
  test)
    [ "$2" = -json ] || exit 58
    echo "::fushi-guest tests:: go-test 999"
    echo '{"Package":"pkg","Action":"run","Test":"TestSkipped"}'
    echo '{"Package":"pkg","Action":"skip","Test":"TestSkipped"}'
    echo '{"Package":"pkg","Action":"run","Test":"TestOne"}'
    echo '{"Package":"pkg","Action":"pass","Test":"TestOne"}'
    if [[ "$*" = *-count=2* ]]; then
      echo '{"Package":"pkg","Action":"output","Output":"ok  pkg (cached)\n"}'
    fi
    echo '{"Package":"pkg","Action":"pass"}' ;;
  vet) exit 7 ;;
  *) exit 59 ;;
esac
''',
      );
      final String tree = snapshot(<String, String>{
        'app/go.mod': 'module local\n',
      });
      final ProcessResult p = portable('go', 'go-test', tree, <String>[
        '-v',
        '-short',
        '-failfast',
        '-parallel=2',
        '-timeout=2m',
        r'-run=^TestOne$',
        './nested/pkg/...',
      ], passed: 1);
      expect(p.stdout, contains('go in app: test -json -count=1 -v -short'));
      expect(p.stdout, contains(r'-run=^TestOne$ ./nested/pkg/...'));
      final ProcessResult cached = portable('go', 'go-test', tree, <String>[
        '-count=2',
      ], passed: 0);
      expect(cached.stdout, isNot(contains('-count=1')));
      portable('go', 'go-vet', tree, <String>['./...'], code: 7);
      final String moduleRoot = snapshot(<String, String>{
        'go.mod': 'module local\n',
        'app/pkg.go': 'package pkg\n',
      });
      portable('go', 'go-build', moduleRoot, <String>['.']);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('.NET counts passed TRX cases only, and never reuses reports', () {
      if (!hasPython3()) {
        markTestSkipped('no Python 3 (python3, python, or py -3) on this node');
        return;
      }
      tool(
        'dotnet',
        cleanTool +
            r'''
[ "$DOTNET_CLI_UI_LANGUAGE" = en-US ] || exit 56
[ "$1" = test ] || exit 0
[[ "$*" = *--filter=Missing* ]] && exit 0
while [ "$1" != --results-directory ]; do shift; done
cat > "$2/answer.trx" <<'XML'
<TestRun xmlns="urn:test"><Results>
  <UnitTestResult testName="one" outcome="Passed" />
  <UnitTestResult testName="two" outcome="NotExecuted" />
</Results></TestRun>
XML
''',
      );
      final String tree = snapshot(<String, String>{
        'app/Example.sln': 'solution',
        'app/path/Example.csproj': '<Project/>',
      });
      final ProcessResult p = portable('dotnet', 'dotnet-test', tree, <String>[
        'path/Example.csproj',
        '--configuration=Release',
        '--framework=net8.0',
        '--verbosity=minimal',
        '--nologo',
        '--filter=Name~One',
      ], passed: 1);
      expect(p.stdout, contains('dotnet in app: test path/Example.csproj'));
      expect(p.stdout, contains('--logger trx --results-directory'));
      portable('dotnet', 'dotnet-test', tree, <String>[
        '--filter=Missing',
      ], passed: 0);
      portable('dotnet', 'dotnet-build', tree, <String>['Example.sln']);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('CTest configures, builds and reports from a new build tree', () {
      if (!hasPython3()) {
        markTestSkipped('no Python 3 (python3, python, or py -3) on this node');
        return;
      }
      tool('make', 'exit 1\n');
      tool(
        'cmake',
        cleanTool +
            r'''
if [ "$1" = -S ]; then
  [ "$2" = . ] && [ "$3" = -B ] && [ "$5" = -G ] && [ "$6" = "Unix Makefiles" ] || exit 57
  mkdir "$4" && touch "$4/configured"
else
  [ "$1" = --build ] && [ -f "$2/configured" ] && touch "$2/built" || exit 58
fi
''',
      );
      tool(
        'ctest',
        cleanTool +
            r'''
[ "$1" = --test-dir ] && [ -f "$2/built" ] && [ "$3" = --output-junit ] || exit 59
cat > "$4" <<'XML'
<testsuite tests="3">
  <testcase name="one" status="run" />
  <testcase name="two" status="run"><skipped /></testcase>
  <testcase name="disabled" status="notrun" />
</testsuite>
XML
''',
      );
      final String tree = snapshot(<String, String>{
        'app/CMakeLists.txt': 'project(a)',
      });
      final ProcessResult p = portable('cmake', 'cmake-test', tree, <String>[
        '--config=RelWithDebInfo',
        '--parallel=3',
        '--no-tests=error',
        '--output-on-failure',
        '--verbose',
        r'--tests-regex=^one$',
        '--timeout=15',
      ], passed: 1);
      expect(p.stdout, contains('-DCMAKE_BUILD_TYPE=RelWithDebInfo'));
      expect(p.stdout, contains('--config RelWithDebInfo --parallel 3'));
      expect(p.stdout, contains(r'--tests-regex ^one$ --timeout 15'));
      final ProcessResult build = portable(
        'cmake',
        'cmake-build',
        tree,
        <String>['--target=a.lib'],
      );
      expect(build.stdout, contains('--target a.lib'));
      expect(build.stdout, isNot(contains('CMAKE_BUILD_TYPE')));
      expect(build.stdout, isNot(contains('ctest in')));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
      'CTest keeps the primary cmake directory ahead of a later cc directory '
      'that also ships another cmake (e.g. MSYS2/MinGW64 on Windows)',
      () {
        tool('make', 'exit 1\n');
        tool(
          'cmake',
          cleanTool +
              r'''
if [ "$1" = -S ]; then
  mkdir "$4" && touch "$4/configured"
else
  [ "$1" = --build ] && [ -f "$2/configured" ] && touch "$2/built" || exit 58
fi
''',
        );
        final Directory ccDir = Directory('${home.path}/cc-bin')..createSync();
        File(
          '${ccDir.path}/cc',
        ).writeAsStringSync('#!/usr/bin/env bash\nexit 0\n');
        File('${ccDir.path}/cmake').writeAsStringSync(
          '#!/usr/bin/env bash\necho SHADOWED_CMAKE >&2\nexit 99\n',
        );
        Process.runSync(bash, <String>[
          '-c',
          'chmod +x "\$1/cc" "\$1/cmake"',
          '-',
          ccDir.path.replaceAll(r'\', '/'),
        ], environment: workerScriptEnv());
        final String tree = snapshot(<String, String>{
          'app/CMakeLists.txt': 'project(a)',
        });
        final ProcessResult p = Process.runSync(
          bash,
          <String>[
            '-c',
            'export PATH="\$(cd "\$1" && pwd):\$(cd "\$2" && pwd):\$PATH" '
                'HOME="${workerHome()}"; '
                'export GUEST_LOCAL_ONLY=private GOFLAGS=private '
                'JAVA_TOOL_OPTIONS=private NUGET_PACKAGES=private; '
                'shift 2; exec bash tool/dist_test/worker_guest.sh "\$@"',
            '_',
            bin,
            ccDir.path.replaceAll(r'\', '/'),
            project('cmake'),
            tree,
            'app',
            '-',
            'cmake-build',
            '--target=a.lib',
          ],
          environment: workerScriptEnv(<String, String>{
            'DIST_CHECKOUT': co,
            'DIST_TENURE': _runA,
          }),
        );
        expect(p.exitCode, 0, reason: '${p.stdout}${p.stderr}');
        expect('${p.stdout}', contains('cmake in app: --build'));
        expect('${p.stdout}${p.stderr}', isNot(contains('SHADOWED_CMAKE')));
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'Gradle counts new JUnit cases, with the wrapper as a Java entry point',
      () {
        if (!hasPython3()) {
          markTestSkipped(
            'no Python 3 (python3, python, or py -3) on this node',
          );
          return;
        }
        const String script = r'''
if [[ "${0##*/}" = java ]]; then
  [ "$1" = -classpath ] && [ -s "$2" ] && [ "$3" = org.gradle.wrapper.GradleWrapperMain ] || exit 56
  shift 3
fi
[ "$1" = --no-daemon ] && [ "$2" = --no-build-cache ] && [ "$3" = --rerun-tasks ] || exit 58
[[ "$GRADLE_USER_HOME" = "$HOME/.gradle" ]] || exit 59
[[ "$4" = *test ]] || exit 0
mkdir -p module/build/test-results/test
cat > module/build/test-results/test/TEST-app.xml <<'XML'
<testsuite><testcase name="First"/><testcase name="Second"/>
  <testcase name="Ignored"><skipped /></testcase>
</testsuite>
XML
''';
        tool('java', cleanTool + script);
        tool('javac', 'exit 1\n');
        tool('gradle', cleanTool + script);
        String wrapper(
          String url, {
          String extra = '',
          bool bat = false,
        }) => snapshot(<String, String>{
          'app/settings.gradle.kts': 'include("module")\n',
          (bat ? 'app/gradlew.bat' : 'app/gradlew'): 'exit 99\n',
          'app/gradle/wrapper/gradle-wrapper.jar': 'fixture',
          'app/gradle/wrapper/gradle-wrapper.properties':
              'distributionUrl=$url/distributions/gradle-8.11.1-bin.zip\n$extra',
        });
        final String tree = wrapper(r'https\://services.gradle.org');
        for (final String tool in <String>['gradle', 'gradlew']) {
          final ProcessResult p = portable(
            'gradle',
            '$tool-test',
            tree,
            <String>[
              ':module:test',
              '--tests=Example.*',
              '--warning-mode=fail',
            ],
            passed: 2,
          );
          expect(p.stdout, contains(':module:test --tests=Example.*'));
          portable('gradle', '$tool-check', tree, <String>[
            'module:check',
            '--stacktrace',
          ]);
          portable('gradle', '$tool-build', tree, <String>['build', '--info']);
        }
        portable(
          'gradle',
          'gradlew-check',
          wrapper('https://downloads.gradle.org', bat: true),
          <String>['check'],
        );
        for (final String bad in <String>[
          wrapper('https://services.gradle.org.invalid'),
          wrapper(
            'https://services.gradle.org',
            extra: 'distributionUrl=file:///tmp/root\n',
          ),
        ]) {
          portable('gradle', 'gradlew-test', bad, <String>['test'], code: 78);
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('worker uses the project checkout and a clean tool environment', () {
      final String tree = snapshot(<String, String>{
        'Cargo.toml': '[workspace]\n',
        'a/Cargo.toml': '[package]\nname="a"\n',
        'pubspec.yaml': 'name: a\n',
        'pubspec.lock': 'locked\n',
        'package.json': '{}\n',
        'pyproject.toml': '[project]\nname="a"\n',
      });
      for (final (
            String profile,
            String verb,
            List<String> args,
            String expected,
          )
          in <(String, String, List<String>, String)>[
            (
              'flutter',
              'flutter-test',
              <String>['test/a_test.dart'],
              'flutter test --reporter=expanded --no-pub test/a_test.dart',
            ),
            (
              'flutter',
              'flutter-analyze',
              <String>['--no-pub', 'lib'],
              'flutter analyze --no-pub lib',
            ),
            (
              'dart',
              'dart-test',
              <String>['test/a_test.dart'],
              'dart test --reporter=expanded test/a_test.dart',
            ),
            (
              'node',
              'node-test',
              <String>['test/a.mjs'],
              'node --test --test-reporter=tap test/a.mjs',
            ),
            (
              'python',
              'python-unittest',
              <String>['discover', '-s', 'tests'],
              'python3 -E -S -m unittest discover -s tests',
            ),
          ]) {
        final ProcessResult p = guest(<String>[
          project(profile),
          tree,
          '.',
          '-',
          verb,
          ...args,
        ]);
        expect(p.exitCode, 0, reason: '${p.stdout}${p.stderr}');
        expect(p.stdout, contains('$expected in w1 heavy=off'));
        if (profile == 'dart' || profile == 'flutter') {
          expect(
            p.stderr,
            contains('$profile pub get --enforce-lockfile in w1'),
          );
        }
      }
      for (final String c in <String>['1', '2']) {
        final ProcessResult p = guest(<String>[
          project('cargo', c),
          tree,
          'a',
          '-',
          'clippy',
          '--',
          '-D',
          'warnings',
        ]);
        expect(p.exitCode, 7, reason: '${p.stdout}${p.stderr}');
        expect(p.stdout, contains('cargo clippy -- -D warnings in a'));
        expect(
          Directory(
            '${workerHome()}/.fushi-dist/guest/${project('cargo', c)}/w1/a/target',
          ).existsSync(),
          isTrue,
        );
      }
      expect(
        guest(<String>[
          project('node'),
          commit,
          '.',
          '-',
          'node-test',
        ]).exitCode,
        78,
      );
    });

    test(
      'npm checks the actual script before install, including lifecycle hooks',
      () {
        if (!hasNode()) {
          markTestSkipped('no runnable node on this node');
          return;
        }
        String web(String scripts) => snapshot(<String, String>{
          'package.json': '{"scripts":{$scripts}}',
          'package-lock.json': '{"lockfileVersion":3,"packages":{"":{}}}',
        });
        ProcessResult run(String scripts) =>
            guest(<String>[project('npm'), web(scripts), '.', '-', 'npm-test']);
        final ProcessResult p = run('"test":"node --test test/a.mjs"');
        expect(p.exitCode, 0, reason: '${p.stdout}${p.stderr}');
        expect(
          p.stderr,
          contains('npm ci --ignore-scripts --no-audit --no-fund in w1'),
        );
        expect(p.stdout, contains('npm run --ignore-scripts test in w1'));
        for (final String scripts in <String>[
          '"test":"node --test && deploy"',
          '"test":"node --test","posttest":"deploy"',
          '"test":"node --test ../external.mjs"',
        ]) {
          final ProcessResult refused = run(scripts);
          expect(
            refused.exitCode,
            78,
            reason: '${refused.stdout}${refused.stderr}',
          );
          expect(refused.stderr, isNot(contains('npm ci')));
        }
      },
    );

    test('Dart prepares the root, then checks the requested package', () {
      final ProcessResult p = guest(<String>[
        'fushi-subtitles',
        commit,
        'a',
        '-',
        'dart-test',
        'test/a_test.dart',
      ]);
      expect(p.exitCode, 0, reason: '${p.stdout}${p.stderr}');
      expect(p.stderr, contains('dart pub get in w1'));
      expect(
        p.stdout,
        contains(
          'dart test --reporter=expanded test/a_test.dart in a heavy=off',
        ),
      );
      final ProcessResult a = guest(<String>[
        'fushi-subtitles',
        commit,
        'a',
        '-',
        'dart-analyze',
        '--fatal-infos',
        'lib',
      ]);
      expect(a.exitCode, 0, reason: '${a.stdout}${a.stderr}');
      expect(
        a.stdout,
        contains('dart analyze --fatal-infos lib in a heavy=off'),
      );
    });

    test(
      'npm uses the locked tree, with no install hooks or arbitrary task',
      () {
        final ProcessResult p = guest(<String>[
          'fushi-moe',
          commit,
          '.',
          '-',
          'npm-verify',
        ]);
        expect(p.exitCode, 0, reason: '${p.stdout}${p.stderr}');
        expect(
          p.stderr,
          contains('npm ci --ignore-scripts --no-audit --no-fund in w1'),
        );
        expect(p.stdout, contains('npm run verify in w1 heavy=off'));
      },
    );

    test('runs cargo in a checkout of its own with the fetched files, exits as '
        'it does, and keeps target/ for the next with the same lock file', () {
      final ProcessResult p = guest(request());
      expect(p.exitCode, 7, reason: '${p.stdout}${p.stderr}');
      expect(
        p.stdout,
        contains(
          'cargo test a b in w1 heavy=off files=Cargo.lock,a,fetch.mjs,fonts,',
        ),
      );
      expect('${p.stderr}', contains('fetched fetch.mjs'));
      final String w = '${workerHome()}/.fushi-dist/guest/fushi-layout/w1';
      expect(Directory('$w.lock').existsSync(), isFalse);
      expect(File('$co/mine.txt').existsSync(), isTrue);
      expect(File('$co/a/x.rs').existsSync(), isFalse);

      File('$w/target/kept').writeAsStringSync('');
      File('$w/left_over.rs').writeAsStringSync('');
      final String next = snapshot(<String, String>{
        ...files,
        'a/x.rs': '2\n',
        'b/probe.rs': 'new\n',
      });
      expect(guest(request(at: next, dir: 'a')).stdout, contains(' in a '));
      expect(File('$w/a/x.rs').readAsStringSync().trim(), '2');
      expect(File('$w/b/probe.rs').existsSync(), isTrue);
      expect(File('$w/left_over.rs').existsSync(), isFalse);
      expect(File('$w/target/kept').existsSync(), isTrue);

      final String other = snapshot(<String, String>{
        ...files,
        'Cargo.lock': 'lock 2\n',
      });
      expect(guest(request(at: other)).exitCode, 7);
      expect(File('$w/target/kept').existsSync(), isFalse);
    });

    test('what is missing there is no red', () {
      File('$bin/node').writeAsStringSync('#!/usr/bin/env bash\nexit 1\n');
      final ProcessResult p = guest(request());
      expect(p.exitCode, 78);
      expect(p.stdout, isEmpty);
      expect(p.stderr, contains('toolchain: node fetch.mjs failed'));
      expect(guest(request(at: 'a' * 40)).exitCode, 78);
    });
  });

  group('worker_analyze.sh', () {
    /// A checkout of its own with the packages the requests name, locked by
    /// run A: a work is a step of the run its lock is for (worker_proc.sh
    /// wp_claim).
    late String co;
    setUp(() {
      co = '${workerHome()}/co';
      for (final String d in <String>[
        'fushi/lib',
        'packages/fushi_engine/lib',
        'packages/fushi_core/lib',
        '.git/fushi-dist/lock',
      ]) {
        Directory('$co/$d').createSync(recursive: true);
      }
      for (final String p in <String>['fushi', 'packages/fushi_engine']) {
        File('$co/$p/pubspec.yaml').writeAsStringSync('name: x\n');
      }
      File('$co/.git/fushi-dist/lock/owner').writeAsStringSync('$_runA\n');
    });

    /// Runs this checkout's worker_analyze.sh on [co] with [lines] on stdin
    /// and [environment].
    Future<ProcessResult> analyze(
      List<String> lines, {
      List<String> options = const <String>[],
      Map<String, String> environment = const <String, String>{},
    }) async {
      final Process p = await Process.start(
        bash,
        <String>['tool/dist_test/worker_analyze.sh', ...options],
        environment: workerScriptEnv(<String, String>{
          'DIST_CHECKOUT': co,
          'DIST_TENURE': _runA,
          ...environment,
        }),
      );
      p.stdin.write(lines.map((String l) => '$l\n').join());
      await p.stdin.close();
      final Future<String> out = p.stdout
          .transform(const SystemEncoding().decoder)
          .join();
      final Future<String> err = p.stderr
          .transform(const SystemEncoding().decoder)
          .join();
      return ProcessResult(p.pid, await p.exitCode, await out, await err);
    }

    test('refuses other requests, paths outside fushi/ and packages/*/, '
        'unknown options -- before any analyzer starts', () async {
      for (final List<String> bad in <List<String>>[
        <String>['lib/main.dart'],
        <String>[''],
        <String>['bash fushi'],
        <String>['dart fushi/android'],
        <String>['dart packages/no_such_package_xyz'],
        <String>['dart fushi', '../secrets'],
        <String>['dart fushi', 'fushi/lib/../../x'],
        <String>['dart fushi', '/etc'],
        <String>['dart fushi', 'tool/heavy.dart'],
        <String>['dart fushi', 'fushi/.dart_tool'],
        <String>['dart fushi', 'fushi/lib/a b.dart'],
        <String>['dart fushi', r'fushi/lib/$(touch x)'],
        <String>['dart fushi', 'fushi/lib/no_such_file_xyz.dart'],
      ]) {
        final ProcessResult r = await analyze(bad);
        expect(r.exitCode, 2, reason: '$bad\n${r.stderr}');
      }
      final ProcessResult opt = await analyze(
        const <String>['flutter fushi'],
        options: <String>['--write=x'],
      );
      expect(opt.exitCode, 2, reason: '${opt.stderr}');
    });

    test('runs the analyzer as typed from its directory, paths relative to it, '
        'and exits with its code', () async {
      final Directory bin = Directory.systemTemp.createTempSync(
        'fushi_analyze_bin_',
      );
      addTearDown(() => bin.deleteSync(recursive: true));
      // Stand-ins for the SDK's flutter and dart: say where they run and
      // with what, and exit with FAKE_RC.
      for (final String name in <String>['flutter', 'dart']) {
        File('${bin.path}/$name').writeAsStringSync(
          '#!/usr/bin/env bash\n'
          'echo "$name \$(basename "\$(dirname "\$PWD")")/'
          '\$(basename "\$PWD") \$*"\n'
          // A red analyze says its verdict on stderr (flutter_tools' tool
          // exit).
          'echo "1 issue found. (ran in 0.1s)" >&2\n'
          'exit "\${FAKE_RC:-0}"\n',
        );
      }
      if (!Platform.isWindows) {
        Process.runSync('chmod', <String>['+x', '${bin.path}/flutter']);
        Process.runSync('chmod', <String>['+x', '${bin.path}/dart']);
      }
      Future<ProcessResult> fake(
        List<String> lines,
        int rc, {
        String? checkoutDir,
        String? fakeBinDir,
      }) async {
        final Process p = await Process.start(
          bash,
          <String>[
            '-c',
            r'b=$1; shift; command -v cygpath > /dev/null && b=$(cygpath -u "$b"); '
                r'PATH="$b:$PATH" exec bash tool/dist_test/worker_analyze.sh "$@"',
            '_',
            (fakeBinDir ?? bin.path).replaceAll(r'\', '/'),
            '--fatal-infos',
          ],
          environment: workerScriptEnv(<String, String>{
            'DIST_CHECKOUT': checkoutDir ?? co,
            'DIST_TENURE': _runA,
            'FAKE_RC': '$rc',
            'DIST_EXIT_NONCE': '0123456789abcdef',
          }),
        );
        p.stdin.write(lines.map((String l) => '$l\n').join());
        await p.stdin.close();
        final Future<String> out = p.stdout
            .transform(const SystemEncoding().decoder)
            .join();
        final Future<String> err = p.stderr
            .transform(const SystemEncoding().decoder)
            .join();
        return ProcessResult(p.pid, await p.exitCode, await out, await err);
      }

      final ProcessResult d = await fake(<String>[
        'dart packages/fushi_engine',
        'packages/fushi_core/lib',
        'packages/fushi_engine/lib',
        'packages/fushi_engine',
      ], 3);
      expect(d.exitCode, 3, reason: '${d.stderr}');
      final List<String> dOut = const LineSplitter().convert(
        (d.stdout as String).trim(),
      );
      // The last line says the analyzer's exit code (worker_proc.sh
      // wp_exit, BUG-5974), after everything it printed.
      expect(dOut.removeLast(), '$kDistExitMarker 0123456789abcdef 3');
      expect(dOut.removeLast(), isEmpty, reason: 'worker exit separator');
      expect(
        dOut[dOut.length - 2],
        'dart packages/fushi_engine analyze --fatal-infos ../../packages/fushi_core/lib '
        'lib .',
      );
      expect(
        dOut.last,
        '1 issue found. (ran in 0.1s)',
        reason:
            'the analyzer\'s stderr is part of the work\'s output, in order: '
            'the asking machine hears stdout only',
      );

      final ProcessResult f = await fake(<String>[
        'flutter packages/fushi_engine',
      ], 1);
      expect(f.exitCode, 1, reason: '${f.stderr}');
      final List<String> fOut = const LineSplitter().convert(
        (f.stdout as String).trim(),
      );
      expect(fOut.removeLast(), '$kDistExitMarker 0123456789abcdef 1');
      expect(fOut.removeLast(), isEmpty, reason: 'worker exit separator');
      expect(
        fOut[fOut.length - 2],
        'flutter packages/fushi_engine analyze --no-pub --fatal-infos',
      );
      expect(fOut.last, '1 issue found. (ran in 0.1s)');

      // A checkout that has tool/analyze.dart analyzes in two steps, the
      // fushi_lints plugin after the analyzer. Also works when checkout /
      // temp paths contain spaces (e.g. Windows user profiles with spaces).
      File('$co/fushi/tool/analyze.dart').createSync(recursive: true);
      for (final (String asked, String typed) in const <(String, String)>[
        ('flutter packages/fushi_engine', 'flutter analyze --no-pub'),
        ('dart packages/fushi_engine', 'dart analyze'),
      ]) {
        final ProcessResult two = await fake(<String>[asked], 1);
        expect(two.exitCode, 1, reason: '${two.stderr}');
        expect(
          two.stdout,
          matches(
            RegExp(
              r'^dart packages/fushi_engine [^\r\n]*fushi/tool/analyze\.dart -- '
              '[^\\r\\n]*$typed --fatal-infos\$',
              multiLine: true,
            ),
          ),
        );
      }

      // Paths containing spaces (checkout and fake SDK bin).
      final String spacedCo = '${workerHome()}/co with space';
      for (final String d in <String>[
        'fushi/tool',
        'packages/fushi_engine/lib',
        '.git/fushi-dist/lock',
      ]) {
        Directory('$spacedCo/$d').createSync(recursive: true);
      }
      File(
        '$spacedCo/packages/fushi_engine/pubspec.yaml',
      ).writeAsStringSync('name: x\n');
      File('$spacedCo/fushi/tool/analyze.dart').writeAsStringSync('');
      File(
        '$spacedCo/.git/fushi-dist/lock/owner',
      ).writeAsStringSync('$_runA\n');
      final Directory spacedBin = Directory('${home.path}/bin with space')
        ..createSync();
      for (final String name in <String>['flutter', 'dart']) {
        File('${bin.path}/$name').copySync('${spacedBin.path}/$name');
      }
      if (!Platform.isWindows) {
        Process.runSync('chmod', <String>['+x', '${spacedBin.path}/flutter']);
        Process.runSync('chmod', <String>['+x', '${spacedBin.path}/dart']);
      }
      final ProcessResult spaced = await fake(
        const <String>['dart packages/fushi_engine'],
        1,
        checkoutDir: spacedCo,
        fakeBinDir: spacedBin.path,
      );
      expect(spaced.exitCode, 1, reason: '${spaced.stderr}');
      expect(
        spaced.stdout,
        matches(
          RegExp(
            r'^dart packages/fushi_engine [^\r\n]*co with space/fushi/tool/analyze\.dart -- '
            r'[^\r\n]*bin with space/dart analyze --fatal-infos$',
            multiLine: true,
          ),
        ),
      );
    });
  });
}
