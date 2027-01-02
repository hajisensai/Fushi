// One merge-gate run per head at a time (tool/test_flow/local_gate_lock.dart):
// a second run is refused while the first lives, a dead holder's lock is
// taken over with its ledger, and a run removes only the worktrees it owns.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/local_gate_lock.dart';
import '../helpers/sdk_dart_executable.dart';

const String _sha = '0123456789abcdef0123456789abcdef01234567';

/// Another process that takes the lock of [_sha] in [locks], records
/// [worktree] as its own and prints `HELD <its pid>` (the pid of the VM
/// itself: the `dart` launcher may be another process). On the stdin line
/// `release` it releases cleanly; on any other it exits holding the lock.
Future<(Process, int)> _holder(
  Directory scratch,
  Directory locks,
  String worktree, {
  String sha = _sha,
}) async {
  final String lib = File(
    'tool/test_flow/local_gate_lock.dart',
  ).absolute.uri.toString();
  final File script = File('${scratch.path}/holder.dart')
    ..writeAsStringSync('''
import 'dart:convert';
import 'dart:io';
import '$lib';

Future<void> main(List<String> args) async {
  final GateLockAttempt a = acquireGateRunLock(
    dir: Directory(args[0]),
    sha: args[2],
  );
  if (a is! GateLockAcquired) {
    stdout.writeln('BUSY');
    exit(3);
  }
  a.lock.own(args[1]);
  stdout.writeln('HELD \$pid');
  final String line = await stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .first;
  if (line == 'release') {
    // A clean end: its worktree removed (never created here), then release.
    a.lock.disown(args[1]);
    a.lock.release();
  }
  exit(0);
}
''');
  final Process p = await Process.start(sdkDartExecutable(), <String>[
    script.path,
    locks.path,
    worktree,
    sha,
  ]);
  final Completer<int> held = Completer<int>();
  p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((
    String l,
  ) {
    if (l.startsWith('HELD ') && !held.isCompleted) {
      held.complete(int.parse(l.substring(5)));
    }
  });
  p.stderr.transform(utf8.decoder).listen(stderr.write);
  unawaited(
    p.exitCode.then((int c) {
      if (!held.isCompleted) held.completeError('holder exited $c');
    }),
  );
  return (p, await held.future.timeout(const Duration(seconds: 60)));
}

/// 杀掉持锁进程并等它真的死了（锁随之释放）。
///
/// 杀的是持锁的 VM 本身（[pid] 是它自己报的 `pid`），不是 [holder]：Windows 上
/// `dart.exe` 是另起 `dartvm.exe` 的启动器，杀启动器只是让 VM 稍后因 stdin 断开自己
/// 退出，那时锁还占着，紧接着的抢锁在满载机器上会撞上 Busy。启动器等 VM 退出后才退出，
/// 所以 `holder.exitCode` 完成时 VM 已死、锁已放。POSIX 上二者是同一个进程。
Future<void> _killHolder(Process holder, int pid) async {
  Process.killPid(pid, ProcessSignal.sigkill);
  await holder.exitCode;
}

ProcessResult _git(String cwd, List<String> args) {
  final ProcessResult r = Process.runSync('git', <String>[
    '-c',
    'user.email=gate@test',
    '-c',
    'user.name=gate',
    ...args,
  ], workingDirectory: cwd);
  expect(r.exitCode, 0, reason: 'git ${args.join(' ')}: ${r.stderr}');
  return r;
}

void main() {
  test('a live run says what it is at and for how long, and where its time '
      'went (BUG-7125)', () {
    final Directory dir = Directory.systemTemp.createTempSync('fushi_now_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final GateRunLock lock =
        (acquireGateRunLock(dir: dir, sha: _sha) as GateLockAcquired).lock;
    lock
      ..begin('setup')
      ..end('setup')
      ..begin('tests')
      ..begin('unit 3');
    final List<String> now = gatesNow(
      dir,
      now: DateTime.now().add(const Duration(minutes: 5)),
      held: (Directory _, String sha) => sha == _sha,
    );
    expect(now.first, allOf(contains(_sha.substring(0, 12)), contains('5m')));
    expect(now.skip(1), <Matcher>[
      startsWith('  tests: 5m'),
      startsWith('  unit 3: 5m'),
    ]);
    expect(lock.timeTable().map((String l) => l.split('  ').last), <String>[
      'setup',
      'tests',
      'unit 3',
    ]);
    expect(gatesNow(dir, held: (Directory _, String _) => false), isEmpty);
    lock.release();
    expect(
      dir.listSync().where((FileSystemEntity e) => e.path.endsWith('.now')),
      isEmpty,
    );
  });

  late Directory scratch;
  late Directory locks;
  setUp(() {
    scratch = Directory.systemTemp.createTempSync('gate_lock_');
    locks = Directory('${scratch.path}/locks');
  });
  tearDown(() {
    try {
      scratch.deleteSync(recursive: true);
    } on FileSystemException {
      // A git process may still hold a handle for a moment on Windows.
    }
  });

  test('a second run of the head is refused while the first lives, and '
      'is told who holds it', () async {
    final String wt = '${scratch.path}/wt-first';
    final (Process first, int firstPid) = await _holder(scratch, locks, wt);
    addTearDown(first.kill);
    final GateLockAttempt second = acquireGateRunLock(dir: locks, sha: _sha);
    expect(second, isA<GateLockBusy>());
    final GateLockHolder holder = (second as GateLockBusy).holder!;
    expect(holder.pid, firstPid);
    expect(holder.worktrees, <String>[wt]);
    expect(kLocalGateAlreadyRunning, isNot(anyOf(0, 1, 64, 70, 77)));

    // Another head is not held by it.
    final GateLockAttempt other = acquireGateRunLock(dir: locks, sha: 'f' * 40);
    expect(other, isA<GateLockAcquired>());
    (other as GateLockAcquired).lock.release();

    first.stdin.writeln('release');
    expect(await first.exitCode, 0);
    final GateLockAttempt after = acquireGateRunLock(dir: locks, sha: _sha);
    expect(after, isA<GateLockAcquired>());
    final GateRunLock lock = (after as GateLockAcquired).lock;
    expect(lock.died, isNull, reason: 'a clean release leaves no ledger');
    lock.release();
  });

  test('a holder that died is taken over, with what it recorded', () async {
    final String wt = '${scratch.path}/wt-dead';
    final (Process dead, int deadPid) = await _holder(scratch, locks, wt);
    await _killHolder(dead, deadPid);
    final GateLockAttempt next = acquireGateRunLock(dir: locks, sha: _sha);
    expect(next, isA<GateLockAcquired>());
    final GateRunLock lock = (next as GateLockAcquired).lock;
    addTearDown(lock.release);
    expect(lock.died, isNotNull);
    expect(lock.died!.pid, deadPid);
    expect(lock.died!.worktrees, <String>[wt]);
    expect(lock.owned, isEmpty);
  });

  test('a run of another head reaps a dead run\'s worktrees, leaves a live '
      'one\'s alone, and keeps listing what it could not remove', () async {
    final String repo = '${scratch.path}/repo';
    Directory(repo).createSync();
    _git(repo, <String>['init', '-q']);
    _git(repo, <String>['commit', '-q', '--allow-empty', '-m', 'init']);
    // A run of _sha killed after setting up its worktree.
    final String deadWt = '${scratch.path}/local-gate-dead';
    final (Process dead, int deadPid) = await _holder(scratch, locks, deadWt);
    _git(repo, <String>['worktree', 'add', '-q', '--detach', deadWt]);
    await _killHolder(dead, deadPid);
    // A live run of yet another head, with its worktree set up.
    final String liveWt = '${scratch.path}/local-gate-live';
    final (Process live, _) = await _holder(
      scratch,
      locks,
      liveWt,
      sha: 'e' * 40,
    );
    addTearDown(live.kill);
    _git(repo, <String>['worktree', 'add', '-q', '--detach', liveWt]);

    // The gate of a third head starts.
    final GateRunLock mine =
        (acquireGateRunLock(dir: locks, sha: 'a' * 40) as GateLockAcquired)
            .lock;
    addTearDown(mine.release);
    final List<GateLockHolder> reaped = await reapDeadGateRuns(
      dir: locks,
      root: repo,
      except: 'a' * 40,
    );
    expect(reaped.map((GateLockHolder h) => h.worktrees.single), <String>[
      deadWt,
    ]);
    expect(Directory(deadWt).existsSync(), isFalse);
    expect(File('${locks.path}/$_sha.json').existsSync(), isFalse);
    // The live run keeps its lock, its ledger and its worktree.
    expect(Directory(liveWt).existsSync(), isTrue);
    expect(File('${locks.path}/${'e' * 40}.json').existsSync(), isTrue);
    expect(acquireGateRunLock(dir: locks, sha: 'e' * 40), isA<GateLockBusy>());

    // A worktree that cannot be removed stays listed after release.
    final GateRunLock stuck =
        (acquireGateRunLock(dir: locks, sha: 'b' * 40) as GateLockAcquired)
            .lock;
    stuck.own('${scratch.path}/still-there');
    stuck.release();
    final GateRunLock next =
        (acquireGateRunLock(dir: locks, sha: 'b' * 40) as GateLockAcquired)
            .lock;
    expect(next.died?.worktrees, <String>['${scratch.path}/still-there']);
    next.release();
  });

  test('a run removes only its own worktrees, a half-removed one included; '
      'another run\'s next to it is untouched', () async {
    final String repo = '${scratch.path}/repo';
    Directory(repo).createSync();
    _git(repo, <String>['init', '-q']);
    _git(repo, <String>['commit', '-q', '--allow-empty', '-m', 'init']);
    final GateLockAttempt a = acquireGateRunLock(dir: locks, sha: _sha);
    final GateRunLock lock = (a as GateLockAcquired).lock;
    addTearDown(lock.release);
    expect(lock.runId, isNot(gateRunId(lock.startedAt.add(_us))));

    // Another run's worktree: same commit, its own run id.
    final String theirs = '${scratch.path}/local-gate-0123-other';
    _git(repo, <String>['worktree', 'add', '-q', '--detach', theirs]);
    // This run's, then half removed the way a stopped run leaves it: the
    // registration stays, part of the directory is gone.
    final String mine = '${scratch.path}/local-gate-0123-${lock.runId}';
    lock.own(mine);
    _git(repo, <String>['worktree', 'add', '-q', '--detach', mine]);
    File('$mine/.git').deleteSync();
    File('$mine/leftover.txt').writeAsStringSync('x');

    for (final String w in lock.owned) {
      if (await removeOwnedWorktree(repo, w)) lock.disown(w);
    }
    expect(lock.owned, isEmpty);
    expect(Directory(mine).existsSync(), isFalse);
    expect(Directory(theirs).existsSync(), isTrue);
    final String list = '${_git(repo, <String>['worktree', 'list']).stdout}';
    expect(list, contains('local-gate-0123-other'));
    expect(list, isNot(contains(lock.runId)));
    // The same path can be set up again.
    _git(repo, <String>['worktree', 'add', '-q', '--detach', mine]);
  });
}

const Duration _us = Duration(microseconds: 1);
