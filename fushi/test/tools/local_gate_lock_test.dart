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
/// [worktree] as its own and prints `HELD`; on a line on stdin it releases
/// cleanly when [release], else it just exits holding it.
Future<Process> _holder(
  Directory scratch,
  Directory locks,
  String worktree,
) async {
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
    sha: '$_sha',
  );
  if (a is! GateLockAcquired) {
    stdout.writeln('BUSY');
    exit(3);
  }
  a.lock.own(args[1]);
  stdout.writeln('HELD');
  final String line = await stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .first;
  if (line == 'release') a.lock.release();
  exit(0);
}
''');
  final Process p = await Process.start(sdkDartExecutable(), <String>[
    script.path,
    locks.path,
    worktree,
  ]);
  final Completer<void> held = Completer<void>();
  p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((
    String l,
  ) {
    if (l == 'HELD' && !held.isCompleted) held.complete();
  });
  p.stderr.transform(utf8.decoder).listen(stderr.write);
  unawaited(
    p.exitCode.then((int c) {
      if (!held.isCompleted) held.completeError('holder exited $c');
    }),
  );
  await held.future.timeout(const Duration(seconds: 60));
  return p;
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
    final Process first = await _holder(scratch, locks, wt);
    addTearDown(first.kill);
    final GateLockAttempt second = acquireGateRunLock(dir: locks, sha: _sha);
    expect(second, isA<GateLockBusy>());
    final GateLockHolder holder = (second as GateLockBusy).holder!;
    expect(holder.pid, first.pid);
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
    final Process dead = await _holder(scratch, locks, wt);
    dead.kill(ProcessSignal.sigkill);
    await dead.exitCode;
    final GateLockAttempt next = acquireGateRunLock(dir: locks, sha: _sha);
    expect(next, isA<GateLockAcquired>());
    final GateRunLock lock = (next as GateLockAcquired).lock;
    addTearDown(lock.release);
    expect(lock.died, isNotNull);
    expect(lock.died!.pid, dead.pid);
    expect(lock.died!.worktrees, <String>[wt]);
    expect(lock.owned, isEmpty);
  });

  test('a run removes only its own worktrees, a half-removed one included; '
      'another run\'s next to it is untouched', () {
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
      if (removeOwnedWorktree(repo, w)) lock.disown(w);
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
