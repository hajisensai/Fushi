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
//    removes its worktrees and then the ledger. A ledger found by the next
//    holder is a run that died: its worktrees are removed (half-removed ones
//    included) before anything else.
//  - a run's worktree paths carry its run id, and a run removes only the
//    paths in its own ledger -- never a path by its name pattern.
import 'dart:convert';
import 'dart:io';

/// local_gate's exit code when another run of the same head holds the lock
/// (EX_TEMPFAIL: try again once it is done). Distinct from every verdict /
/// setup / usage / permission code of the gate.
const int kLocalGateAlreadyRunning = 75;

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

  /// Ends the hold: the ledger goes (what it listed is the caller's to have
  /// removed first; what is still listed is left -- `--keep`), then the
  /// lock. Idempotent.
  void release() {
    if (_released) return;
    _released = true;
    if (_ledger.existsSync()) _ledger.deleteSync();
    _file.unlockSync(0, 1);
    _file.closeSync();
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
bool removeOwnedWorktree(String root, String path) {
  Process.runSync('git', <String>[
    'worktree',
    'remove',
    '--force',
    '--force',
    path,
  ], workingDirectory: root);
  final Directory d = Directory(path);
  if (d.existsSync()) {
    try {
      d.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      stderr.writeln('local_gate: could not remove $path: ${e.message}');
    }
  }
  Process.runSync('git', <String>['worktree', 'prune'], workingDirectory: root);
  return !d.existsSync();
}
