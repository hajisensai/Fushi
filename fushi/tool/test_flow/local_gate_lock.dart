// One merge-gate run per head commit at a time (tool/local_gate.dart,
// 2026-12-08).
//
// Why: nothing stopped a second run of the same head while one was going.
// It happened twice: a new run started while the previous one was still
// finishing, and the finishing run removed the worktree the new one had just
// set up (same path, `local-gate-<sha>`, removed by name) -- the new run was
// void; and the two shared the log directory, so statuses already posted on
// GitHub went back to pending. A run stopped halfway left a half-removed
// worktree behind that the next run could not set up over (exit 70).
//
// So:
//  - a run holds an exclusive OS file lock, `<sha>.lock`, for as long as it
//    runs. The OS releases it when the process ends however it ends, so
//    "the holder is alive" is the lock being held -- no pid guess that a
//    reused pid could fool. A second run of that head is refused at once
//    ([kLocalGateAlreadyRunning]) before it posts a status or touches a file
//    of the first; the holder's pid and start are named from `<sha>.json`.
//  - `<sha>.json` is the holder's ledger: pid, start, run id and every
//    worktree it creates, written before the worktree is. A clean end
//    removes its worktrees and then the ledger (one it could not remove
//    stays listed). A ledger found by whoever takes a lock next is a run
//    that died: its worktrees are removed (half-removed ones included)
//    before anything else. Every run does that for its own head and, as it
//    starts, for every other head whose lock nobody holds -- a run killed
//    when its head moved on is never run again, its ledger would otherwise
//    stay.
//  - a run's worktree paths carry its run id, and a run removes only the
//    paths in its own ledger -- never a path by its name pattern.
import 'dart:convert';
import 'dart:io';

import 'setup_steps.dart' show setupTook;

/// local_gate's exit code when another run of the same head holds the lock
/// (EX_TEMPFAIL: try again once it is done). Distinct from every verdict /
/// setup / usage / permission code of the gate.
const int kLocalGateAlreadyRunning = 75;

/// Where the merge gate keeps what it remembers, under the repository's git
/// common directory (one per repository, shared by every worktree).
const String kLocalGateStateDir = 'fushi-local-gate';

/// The run locks and ledgers of the repository whose git common directory
/// is [commonDir] (`<sha>.lock`, `<sha>.json`).
Directory gateLocksDir(String commonDir) =>
    Directory('$commonDir/$kLocalGateStateDir/locks');

/// The run records of that repository (test_flow/local_gate_reuse.dart
/// writeGateRecord: one `<sha>.json` per gated commit, green or red).
Directory gateRecordsDir(String commonDir) =>
    Directory('$commonDir/$kLocalGateStateDir/records');

/// Whether a gate run of [sha] is going: its lock in [dir] is held by a
/// live process. Looks only -- no ledger is read, written or taken over
/// (unlike [acquireGateRunLock], whose winner rewrites the ledger).
bool gateRunLockHeld(Directory dir, String sha) {
  final File f = File('${dir.path}/$sha.lock');
  if (!f.existsSync()) return false;
  final RandomAccessFile raf;
  try {
    raf = f.openSync(mode: FileMode.append);
  } on FileSystemException {
    return false;
  }
  try {
    raf.lockSync(FileLock.exclusive, 0, 1);
  } on FileSystemException {
    raf.closeSync();
    return true;
  }
  raf.unlockSync(0, 1);
  raf.closeSync();
  return false;
}

/// A run's id: unique among the runs of one head (start time, base 36).
String gateRunId(DateTime start) =>
    start.microsecondsSinceEpoch.toRadixString(36);

/// What `<sha>.json` says about the run that holds (or held) the lock.
class GateLockHolder {
  const GateLockHolder({
    required this.pid,
    required this.startedAt,
    required this.runId,
    required this.worktrees,
  });

  factory GateLockHolder.fromJson(Map<String, Object?> j) => GateLockHolder(
    pid: (j['pid'] as num?)?.toInt() ?? 0,
    startedAt: DateTime.tryParse('${j['startedAt']}') ?? DateTime(1970),
    runId: '${j['runId']}',
    worktrees: <String>[
      for (final Object? w in (j['worktrees'] as List<Object?>? ?? <Object?>[]))
        '$w',
    ],
  );

  final int pid;
  final DateTime startedAt;
  final String runId;

  /// Every worktree the run created (or was about to), absolute paths.
  final List<String> worktrees;

  Map<String, Object?> toJson() => <String, Object?>{
    'pid': pid,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'runId': runId,
    'worktrees': worktrees,
  };

  @override
  String toString() =>
      'pid $pid, started ${startedAt.toLocal()}, run $runId'
      '${worktrees.isEmpty ? '' : ', worktrees ${worktrees.join(', ')}'}';
}

/// Something a run is or was at.
class GateActivity {
  GateActivity(this.what, this.start);

  final String what;
  final DateTime start;
  DateTime? end;
}

const String _kNowSuffix = '.now';

String _clock(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}';

/// What every live run with a lock in [dir] is at: a line for the run and one
/// for each thing it is at, with how long.
///
/// [held]: whether a live run holds the lock of a head; on POSIX a process
/// cannot tell of its own.
List<String> gatesNow(
  Directory dir, {
  DateTime? now,
  bool Function(Directory dir, String sha) held = gateRunLockHeld,
}) {
  if (!dir.existsSync()) return const <String>[];
  final DateTime at = now ?? DateTime.now();
  String since(Object? iso) {
    final DateTime? t = DateTime.tryParse('$iso');
    return t == null ? '?' : setupTook(at.difference(t));
  }

  final List<String> lines = <String>[];
  for (final File f in dir.listSync().whereType<File>()) {
    final String name = f.uri.pathSegments.last;
    if (!name.endsWith(_kNowSuffix)) continue;
    final String sha = name.substring(0, name.length - _kNowSuffix.length);
    if (!held(dir, sha)) continue;
    final Object? j;
    try {
      j = jsonDecode(f.readAsStringSync());
    } on Object {
      continue; // being written
    }
    if (j is! Map<String, Object?>) continue;
    lines.add(
      'local gate of ${sha.substring(0, sha.length < 12 ? sha.length : 12)} '
      '(pid ${j['pid']}), ${since(j['startedAt'])} so far',
    );
    for (final Object? a in j['now'] as List<Object?>? ?? const <Object?>[]) {
      if (a is Map<String, Object?>) {
        lines.add('  ${a['what']}: ${since(a['since'])}');
      }
    }
  }
  return lines;
}

/// The outcome of [acquireGateRunLock].
sealed class GateLockAttempt {
  const GateLockAttempt();
}

/// Another live run holds the lock; [holder] is its ledger (null when it has
/// not written one yet).
final class GateLockBusy extends GateLockAttempt {
  const GateLockBusy(this.holder);
  final GateLockHolder? holder;
}

/// This run holds the lock.
final class GateLockAcquired extends GateLockAttempt {
  const GateLockAcquired(this.lock);
  final GateRunLock lock;
}

/// The lock of one head, held by this process until [release].
class GateRunLock {
  GateRunLock._(
    this._file,
    this._ledger,
    this.runId,
    this.startedAt,
    this.died,
  );

  final RandomAccessFile _file;
  final File _ledger;
  final String runId;
  final DateTime startedAt;

  /// The ledger of an earlier run of this head that ended without
  /// releasing (killed, crashed): its worktrees are to be removed
  /// ([removeOwnedWorktree]) before this run sets up its own.
  final GateLockHolder? died;

  final List<GateActivity> _activities = <GateActivity>[];

  /// The run is at [what] from now on, beside whatever else it is at: on
  /// record for `heavy.dart --status` ([gatesNow]) and for [timeTable].
  void begin(String what) {
    _activities.add(GateActivity(what, DateTime.now()));
    _writeNow();
  }

  void end(String what) {
    for (final GateActivity a in _activities.reversed) {
      if (a.what != what || a.end != null) continue;
      a.end = DateTime.now();
      break;
    }
    _writeNow();
  }

  /// When each thing of the run began and how long it took, in order.
  List<String> timeTable() => <String>[
    for (final GateActivity a in _activities)
      '${_clock(a.start)}  ${setupTook((a.end ?? DateTime.now()).difference(a.start)).padLeft(8)}  ${a.what}',
  ];

  // Apart from the ledger, whose rename a reader would be in the way of.
  File get _nowFile => File(
    _ledger.path.replaceFirst('.json', _kNowSuffix, _ledger.path.length - 5),
  );

  void _writeNow() {
    try {
      _nowFile.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'pid': pid,
          'startedAt': startedAt.toUtc().toIso8601String(),
          'now': <Object?>[
            for (final GateActivity a in _activities)
              if (a.end == null)
                <String, Object?>{
                  'what': a.what,
                  'since': a.start.toUtc().toIso8601String(),
                },
          ],
        }),
      );
    } on FileSystemException {
      // Only what it is at is missing from the status.
    }
  }

  final List<String> _owned = <String>[];
  bool _released = false;

  /// The worktrees this run created and has not removed yet.
  List<String> get owned => List<String>.unmodifiable(_owned);

  /// Records [path] as this run's, before it is created.
  void own(String path) {
    _owned.add(path);
    _write();
  }

  /// [path] is gone; no longer in the ledger.
  void disown(String path) {
    _owned.remove(path);
    _write();
  }

  void _write() {
    final File tmp = File('${_ledger.path}.tmp')
      ..writeAsStringSync(
        const JsonEncoder.withIndent(' ').convert(
          GateLockHolder(
            pid: pid,
            startedAt: startedAt,
            runId: runId,
            worktrees: _owned,
          ).toJson(),
        ),
      );
    tmp.renameSync(_ledger.path);
  }

  /// Ends the hold, then lets go of the lock. With nothing [owned] left the
  /// ledger goes; a worktree still owned (one that could not be removed)
  /// stays in it, for whoever takes this lock next to remove. A worktree the
  /// caller means to leave (`--keep`) it [disown]s first. Idempotent.
  void release() {
    if (_released) return;
    _released = true;
    try {
      _nowFile.deleteSync();
    } on FileSystemException {
      // None was written, or someone reads it: no run holds the lock any more.
    }
    if (_owned.isEmpty) {
      if (_ledger.existsSync()) _ledger.deleteSync();
    } else {
      _write();
    }
    _file.unlockSync(0, 1);
    _file.closeSync();
  }

  /// Removes the worktrees of the run that died holding this lock ([died])
  /// from the repository at [root]; one that cannot be removed becomes this
  /// run's to remove (it stays in the ledger). Returns those removed.
  Future<List<String>> reapDied(String root) async {
    final List<String> removed = <String>[];
    for (final String w in died?.worktrees ?? const <String>[]) {
      if (await removeOwnedWorktree(root, w)) {
        removed.add(w);
      } else {
        own(w);
      }
    }
    return removed;
  }
}

/// Takes the lock of head [sha] in [dir] (`<git common dir>/
/// fushi-local-gate/locks`), or reports the live holder. Never waits.
GateLockAttempt acquireGateRunLock({
  required Directory dir,
  required String sha,
  DateTime? now,
}) {
  dir.createSync(recursive: true);
  final RandomAccessFile f = File(
    '${dir.path}/$sha.lock',
  ).openSync(mode: FileMode.append);
  final File ledger = File('${dir.path}/$sha.json');
  try {
    f.lockSync(FileLock.exclusive, 0, 1);
  } on FileSystemException {
    f.closeSync();
    return GateLockBusy(_readLedger(ledger));
  }
  final DateTime start = now ?? DateTime.now();
  final GateRunLock lock = GateRunLock._(
    f,
    ledger,
    gateRunId(start),
    start,
    _readLedger(ledger),
  );
  lock._write();
  return GateLockAcquired(lock);
}

/// Takes over, one by one, the lock of every other head in [dir] whose
/// holder died with a ledger left (a run killed and never run again -- its
/// head moved on), removes the worktrees that ledger lists from the
/// repository at [root], and lets go. A live holder's lock is left alone.
/// [except]: this run's own head (its own lock is held already). Returns
/// the ledgers of the dead runs reaped.
Future<List<GateLockHolder>> reapDeadGateRuns({
  required Directory dir,
  required String root,
  required String except,
}) async {
  if (!dir.existsSync()) return const <GateLockHolder>[];
  final List<GateLockHolder> reaped = <GateLockHolder>[];
  for (final File f in dir.listSync().whereType<File>()) {
    final String name = f.uri.pathSegments.last;
    if (!name.endsWith('.json')) continue;
    final String sha = name.substring(0, name.length - '.json'.length);
    if (sha == except) continue;
    final GateLockAttempt a = acquireGateRunLock(dir: dir, sha: sha);
    if (a is! GateLockAcquired) continue;
    final GateLockHolder? died = a.lock.died;
    if (died != null) {
      await a.lock.reapDied(root);
      reaped.add(died);
    }
    a.lock.release();
  }
  return reaped;
}

GateLockHolder? _readLedger(File ledger) {
  try {
    if (!ledger.existsSync()) return null;
    final Object? j = jsonDecode(ledger.readAsStringSync());
    return j is Map<String, Object?> ? GateLockHolder.fromJson(j) : null;
  } on Object {
    return null;
  }
}

/// Removes the worktree at [path] of the repository at [root] -- a path this
/// run (or a dead holder whose lock it took over) recorded as its own, never
/// one found by name. Copes with a half-removed one: git's own removal, then
/// whatever is left on disk, then the worktree's stale registration
/// (`git worktree prune`, which only drops entries whose directory is gone).
/// Whether [path] is gone.
///
/// Asynchronous: a built app is gigabytes to delete, and the process that
/// does it may be answering others meanwhile (cloud_itest.dart).
Future<bool> removeOwnedWorktree(String root, String path) async {
  await Process.run(
    'git',
    <String>['worktree', 'remove', '--force', '--force', path],
    workingDirectory: root,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  final Directory d = Directory(path);
  if (d.existsSync()) {
    try {
      await d.delete(recursive: true);
    } on FileSystemException catch (e) {
      stderr.writeln('local_gate: could not remove $path: ${e.message}');
    }
  }
  await Process.run(
    'git',
    <String>['worktree', 'prune'],
    workingDirectory: root,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return !d.existsSync();
}
