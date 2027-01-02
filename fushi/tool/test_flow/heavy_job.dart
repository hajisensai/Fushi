// Process governance of a heavy run on this machine, whoever admitted it
// (the scheduler, tool/sched/: heavy.dart, pre_push_check,
// flutter_test_failures and the scheduler's own local batches all run their
// commands under these):
//
//   * On Windows the tool joins a Job Object (joinHeavyJob): below-normal
//     priority (the desktop wins every contended core) and kill-on-close (a
//     flutter_tester can no longer outlive its run and lock sqlite3.dll for
//     the next one) -- and never a memory ceiling. The ceiling is on the
//     work alone: every command the tool runs is created inside a nested
//     job of its own with the run's ceiling (HeavyStepJob, through
//     step_processes.dart StepProcesses(capMb)). A tool inside its own
//     work's ceiling is starved by it: when the work filled the shared job,
//     the tool's VM could not commit a new worker thread's stack and aborted
//     (`Could not start thread DartWorker: 22`, 0xC0000409, BUG-5877) --
//     the run then left no verdict, no peak and no history line, and the
//     kill-on-close took the work down with it.
//   * A run is bound to its caller and to its progress (HeavyRunGuard):
//     whoever started it gone (HeavyCallerWatch: the console it was started
//     from no longer exists), or its whole tree idle for kHeavyIdleLimit
//     (hung), ends it.
//   * Writers of one checkout's build/ (native assets, sqlite3.dll, result
//     files) hold <repo>/.codex-test/heavy/worktree.lock while they write:
//     a test run, a build, and the native library swap
//     (host_native_libs.dart) never overlap. The scheduler keeps two
//     worktree-exclusive tasks of one checkout apart by itself; this file
//     lock also keeps out tools that are not scheduled (ensure_native_libs).
//   * Where the slot / budget numbers of this machine come from
//     (heavySlotCount, heavyBudgetMb, readMemorySnapshot): the scheduler's
//     local node.
//
// Admission (who runs when, on which machine) is not here: that is the
// scheduler's alone (tool/sched/sched_daemon.dart).
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';

import 'heavy_budget.dart';
import 'heavy_history.dart';
import 'heavy_worktree_key.dart';

export 'heavy_worktree_key.dart' show heavyWorktreeKey;

/// Where this machine's heavy state lives: one directory per machine (per
/// user): history, result cache, the scheduler's state (sched/).

Directory heavyStateDir([Map<String, String>? environment]) {
  final Map<String, String> env = environment ?? Platform.environment;
  final String? override = env['FUSHI_HEAVY_DIR'];
  if (override != null && override.isNotEmpty) return Directory(override);
  final String base = Platform.isWindows
      ? (env['LOCALAPPDATA'] ?? env['TEMP'] ?? '.')
      : '${env['HOME'] ?? '.'}/.cache';
  return Directory('$base/fushi-heavy');
}

/// The checkout (main or worktree: `.git` is a file there) containing the
/// current directory, or null outside one.
String? locateCheckoutRoot() {
  Directory d = Directory.current.absolute;
  while (true) {
    if (FileSystemEntity.typeSync('${d.path}/.git') !=
        FileSystemEntityType.notFound) {
      return d.path;
    }
    final Directory up = d.parent;
    if (up.path == d.path) return null;
    d = up;
  }
}

/// The slot count: `FUSHI_HEAVY_SLOTS`, else [defaultHeavySlots] of the RAM.
int heavySlotCount(MemorySnapshot? memory, [Map<String, String>? environment]) {
  final Map<String, String> env = environment ?? Platform.environment;
  final int? forced = int.tryParse(env['FUSHI_HEAVY_SLOTS'] ?? '');
  if (forced != null && forced > 0) return forced;
  return memory == null ? 2 : defaultHeavySlots(memory.totalPhysMb);
}

/// The ceilings budget: `FUSHI_HEAVY_BUDGET_MB`, else [defaultHeavyBudgetMb]
/// of the RAM; null (slots alone pace the runs) where the RAM is unknown.
int? heavyBudgetMb(MemorySnapshot? memory, [Map<String, String>? environment]) {
  final Map<String, String> env = environment ?? Platform.environment;
  final int? forced = int.tryParse(env['FUSHI_HEAVY_BUDGET_MB'] ?? '');
  if (forced != null && forced > 0) return forced;
  return memory == null ? null : defaultHeavyBudgetMb(memory.totalPhysMb);
}

/// The Job ceiling of a heavy run of a kind with ceiling [kindCapMb] on
/// this machine, by its limit read now ([heavyLocalCeilingMb] of
/// [heavyBudgetMb]): what every tool here holds each command it runs to, in
/// that command's own job ([HeavyStepJob]; heavy.dart, pre_push_check.dart,
/// flutter_test_failures.dart, the scheduler job's local batches in
/// sched_dist_job.dart) -- never the tool itself ([joinHeavyJob]).
int heavyLocalJobCapMb(int kindCapMb, [Map<String, String>? environment]) =>
    heavyLocalCeilingMb(
      kindCapMb: kindCapMb,
      limitMb: heavyBudgetMb(readMemorySnapshot(), environment),
    );

/// This machine's memory, or null where it cannot be read (macOS: slots
/// alone then pace the runs).
MemorySnapshot? readMemorySnapshot() {
  if (Platform.isWindows) return _windowsMemory();
  if (Platform.isLinux) return _linuxMemory();
  return null;
}

MemorySnapshot? _linuxMemory() {
  try {
    final Map<String, int> kb = <String, int>{};
    for (final String line in File('/proc/meminfo').readAsLinesSync()) {
      final RegExpMatch? m = RegExp(r'^(\w+):\s+(\d+)').firstMatch(line);
      if (m != null) kb[m.group(1)!] = int.parse(m.group(2)!);
    }
    final int? total = kb['MemTotal'];
    final int? avail = kb['MemAvailable'];
    if (total == null || avail == null) return null;
    final CgroupMemory? group = readCgroupMemory();
    return MemorySnapshot(
      totalPhysMb: math.min(total ~/ 1024, group?.limitMb ?? total),
      availPhysMb: math.min(avail ~/ 1024, group?.availMb ?? avail),
    );
  } on FileSystemException {
    return null;
  }
}

/// What the control groups this process is in leave it: the smallest of their
/// limits, and what is left of the fullest. The kernel ends whatever it likes
/// of a group that is over its limit while /proc/meminfo still shows gigabytes
/// (a coding session's machine: 16 GB, its commands may have 13.4).
typedef CgroupMemory = ({int limitMb, int availMb});

/// Null: no limit below the machine's, or none that can be read. [root] and
/// [self] are for tests.
CgroupMemory? readCgroupMemory({
  String root = '/sys/fs/cgroup',
  String self = '/proc/self/cgroup',
}) {
  CgroupMemory? out;
  for (final (String dir, bool v2) in _cgroupDirs(root, self)) {
    final int? limit = _cgroupInt(
      '$dir/${v2 ? 'memory.max' : 'memory.limit_in_bytes'}',
    );
    final int? used = _cgroupInt(
      '$dir/${v2 ? 'memory.current' : 'memory.usage_in_bytes'}',
    );
    // v1 says "none" with a number no machine has.
    if (limit == null || used == null || limit > 1 << 50) continue;
    // Files read and not written to are given up first. The ones in use too,
    // but then they are read again: half of them.
    final Map<String, int> stat = _cgroupStat('$dir/memory.stat');
    final String p = v2 ? '' : 'total_';
    final int files =
        (stat['${p}inactive_file'] ?? 0) + (stat['${p}active_file'] ?? 0) ~/ 2;
    final int limitMb = limit >> 20;
    final int availMb = math.max(0, (limit - used + files) >> 20);
    out = (
      limitMb: math.min(out?.limitMb ?? limitMb, limitMb),
      availMb: math.min(out?.availMb ?? availMb, availMb),
    );
  }
  return out;
}

/// How often the kernel ended a process of this one's control groups for
/// memory; null: it cannot be read.
int? readCgroupOomKills({
  String root = '/sys/fs/cgroup',
  String self = '/proc/self/cgroup',
}) {
  int? most;
  for (final (String dir, bool v2) in _cgroupDirs(root, self)) {
    final int? n = _cgroupStat(
      '$dir/${v2 ? 'memory.events' : 'memory.oom_control'}',
    )['oom_kill'];
    if (n != null) most = math.max(most ?? 0, n);
  }
  return most;
}

/// The memory control groups of this process, the innermost first.
List<(String, bool)> _cgroupDirs(String root, String self) {
  final List<String> lines;
  try {
    lines = File(self).readAsLinesSync();
  } on FileSystemException {
    return const <(String, bool)>[];
  }
  final List<(String, bool)> out = <(String, bool)>[];
  for (final String line in lines) {
    final List<String> f = line.split(':');
    if (f.length < 3) continue;
    final bool v2 = f[0] == '0' && f[1].isEmpty;
    if (!v2 && !f[1].split(',').contains('memory')) continue;
    final String top = v2 ? root : '$root/memory';
    // Seen from within a container the path may be of another tree: then what
    // is mounted here is the group.
    String at = f.sublist(2).join(':');
    while (true) {
      final String dir = at == '/' || at.isEmpty ? top : '$top$at';
      if (Directory(dir).existsSync()) out.add((dir, v2));
      if (dir == top) break;
      at = at.substring(0, at.lastIndexOf('/'));
    }
  }
  return out;
}

int? _cgroupInt(String path) {
  try {
    return int.tryParse(File(path).readAsStringSync().trim());
  } on FileSystemException {
    return null;
  }
}

Map<String, int> _cgroupStat(String path) {
  try {
    return <String, int>{
      for (final String line in File(path).readAsLinesSync())
        if (line.split(' ') case [final String key, final String value])
          key: ?int.tryParse(value),
    };
  } on FileSystemException {
    return const <String, int>{};
  }
}

/// The memory the processes [roots] and all they started hold now, in MB;
/// null where it cannot be read (only Linux says it cheaply).
int? processTreesMb(Set<int> roots) {
  if (!Platform.isLinux) return null;
  final Map<int, List<int>> children = <int, List<int>>{};
  final Map<int, int> pages = <int, int>{};
  try {
    for (final FileSystemEntity e in Directory('/proc').listSync()) {
      final int? pid = int.tryParse(e.path.substring(6));
      if (pid == null) continue;
      try {
        // Its name may have spaces and brackets: what counts is after it.
        final String stat = File('/proc/$pid/stat').readAsStringSync();
        final List<String> f = stat
            .substring(stat.lastIndexOf(')') + 2)
            .split(' ');
        (children[int.parse(f[1])] ??= <int>[]).add(pid);
        pages[pid] = int.parse(f[21]);
      } on FileSystemException {
        // Gone.
      }
    }
  } on FileSystemException {
    return null;
  }
  int sum = 0;
  final List<int> work = roots.toList();
  final Set<int> seen = <int>{};
  while (work.isNotEmpty) {
    final int pid = work.removeLast();
    if (!seen.add(pid)) continue;
    sum += pages[pid] ?? 0;
    work.addAll(children[pid] ?? const <int>[]);
  }
  return sum * 4096 >> 20;
}

/// Why a run counts as lost.
enum HeavyRunLoss {
  /// Whoever started it is gone ([HeavyCallerWatch]).
  callerGone,

  /// Nothing in its Job Object used CPU time for [kHeavyIdleLimit].
  idle,
}

/// How long a run's whole process tree may use no CPU time ([kHeavyIdleCpu]
/// in all) before it counts as hung. A test run, an analyze or a build that
/// still works uses a core most of the time; one that waits on a connection
/// that went dead uses none.
const Duration kHeavyIdleLimit = Duration(minutes: 30);

/// CPU time below which a run's tree counts as having done nothing since
/// the last look (an idle Dart VM's timers add up to a fraction of this).
const Duration kHeavyIdleCpu = Duration(seconds: 1);

/// Watches a run (this process): every [every] it asks [callerGone], and
/// reads [cpuTime] (the CPU time the run's tree has used so far; null when
/// it cannot be read) against [idleLimit]. The first loss ends the watch and
/// goes to [onLost]; by default the process leaves at once
/// ([kHeavyCallerGoneExit] / [kHeavyIdleExit]) -- its connection to the
/// scheduler (which frees what it held) and, on Windows, everything inside
/// its Job Object go with it.
class HeavyRunGuard {
  HeavyRunGuard({
    required this.label,
    bool Function()? callerGone,
    Duration? Function()? cpuTime,
    Duration? idleLimit = kHeavyIdleLimit,
    Duration every = kHeavyCallerCheckEvery,
    void Function(HeavyRunLoss why)? onLost,
  }) : _callerGone = callerGone,
       _cpuTime = idleLimit == null ? null : cpuTime,
       _idleLimit = idleLimit,
       onLost = onLost ?? _leave(label) {
    if (_callerGone == null && _cpuTime == null) return;
    _mark = _cpuTime?.call();
    _timer = Timer.periodic(every, (_) => check());
  }

  final String label;
  final bool Function()? _callerGone;
  final Duration? Function()? _cpuTime;
  final Duration? _idleLimit;
  void Function(HeavyRunLoss why) onLost;
  Timer? _timer;
  Duration? _mark;
  final Stopwatch _idle = Stopwatch()..start();

  /// Whether anything is watched at all.
  bool get watching => _timer != null;

  /// One look (the timer's; tests call it). Reports a loss once.
  void check() {
    if (_timer == null) return;
    final bool Function()? gone = _callerGone;
    if (gone != null && gone()) return _lost(HeavyRunLoss.callerGone);
    final Duration? cpu = _cpuTime?.call();
    final Duration? mark = _mark;
    if (cpu == null) return;
    if (mark == null || cpu - mark >= kHeavyIdleCpu || cpu < mark) {
      _mark = cpu;
      _idle.reset();
      return;
    }
    if (_idle.elapsed >= _idleLimit!) _lost(HeavyRunLoss.idle);
  }

  void _lost(HeavyRunLoss why) {
    stop();
    onLost(why);
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  static void Function(HeavyRunLoss why) _leave(String label) =>
      (HeavyRunLoss why) {
        stderr.writeln('heavy: $label: ${heavyRunLossText(why)}');
        exit(heavyRunLossExit(why));
      };
}

/// What a lost run says before it goes.
String heavyRunLossText(HeavyRunLoss why) => switch (why) {
  HeavyRunLoss.callerGone =>
    'whoever started this run is gone; leaving, and everything it started '
        'goes with it',
  HeavyRunLoss.idle =>
    'nothing this run started used any CPU time for '
        '${kHeavyIdleLimit.inMinutes} min -- it is hung, holding a slot; '
        'ending it',
};

/// The exit code of a run lost for [why].
int heavyRunLossExit(HeavyRunLoss why) => switch (why) {
  HeavyRunLoss.callerGone => kHeavyCallerGoneExit,
  HeavyRunLoss.idle => kHeavyIdleExit,
};

/// What a run whose caller is gone before it started says. It does not
/// start: nobody reads its result, and a command started into a console that
/// no longer exists dies at once (`0xC0000142`).
const String kHeavyCallerGoneText =
    'heavy: the caller is gone (the console it started this run from no '
    'longer exists)';

/// Thrown by a wait that ended because the caller is gone
/// ([HeavyCallerWatch]).
class HeavyCallerGone implements Exception {
  const HeavyCallerGone();
  @override
  String toString() => kHeavyCallerGoneText;
}

/// The environment variable a holder of a checkout's worktree lock passes to
/// its process tree: that checkout's root. Separate from kHeavyLeaseEnv (a
/// scheduler grant): an analyze holds a grant but no worktree lock, and a
/// tool that holds only the worktree lock (ensure_native_libs.dart) holds no
/// grant. A child skips the worktree lock only for the very checkout named
/// here -- the OS lock is the parent's, and waiting for it from below would
/// deadlock; any other checkout it locks as usual.
const String kHeavyWorktreeLockEnv = 'FUSHI_HEAVY_WORKTREE_LOCK';

/// Why no worktree lock is taken for [worktreeRoot] in [env], or null when
/// one is: CI and FUSHI_HEAVY=off (the scheduler is off too), or a parent that holds this
/// checkout's lock ([kHeavyWorktreeLockEnv] naming it). A parent's scheduler
/// grant (kHeavyLeaseEnv) says nothing about the worktree lock.
String? heavyWorktreeLockSkipReason(
  Map<String, String> env,
  String worktreeRoot,
) {
  if (env['CI'] == 'true') return 'CI';
  if ((env['FUSHI_HEAVY'] ?? '').toLowerCase() == 'off') {
    return 'FUSHI_HEAVY=off';
  }
  final String held = env[kHeavyWorktreeLockEnv] ?? '';
  if (held.isNotEmpty &&
      heavyWorktreeKey(held) == heavyWorktreeKey(worktreeRoot)) {
    return 'held by the parent ($held)';
  }
  return null;
}

/// Thrown when a bounded wait (the worktree lock under --wait-max-min) ran
/// out.
class HeavyWaitTimeout implements Exception {
  HeavyWaitTimeout(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The worktree lock a local run of a checkout holds while it runs, or null
/// when it holds none: [worktreeExclusive] -- the run's
/// [HeavyNeed.worktreeExclusive] (heavyNeedFor: the one judge of "writes
/// this checkout's build/"), carried as a lease request's or a job's
/// `worktreeExclusive` -- is false, there is no checkout, or
/// [heavyWorktreeLockSkipReason] says so for [environment].
///
/// Every way a command runs on this machine takes its lock here: a lease
/// (sched_entry.dart SchedEntry.holdHere: heavy.dart's local runs,
/// pre_push_check, flutter_test_failures) and a job's local task
/// (sched_dist_job.dart: test / itest batches and single jobs placed here),
/// so no two of them write one checkout's build/ at once -- the scheduler
/// keeps its own worktree-exclusive tasks apart, the lock keeps out what it
/// does not schedule (another state directory's scheduler, the native
/// library swap). test/tools/heavy_worktree_writes_guard_test.dart checks
/// that nothing else takes the lock for a run. Throws what
/// [takeHeavyWorktreeLock] throws.
Future<HeavyWorktreeLock?> holdHeavyWorktreeForRun(
  bool worktreeExclusive,
  String? worktreeRoot,
  String label, {
  Duration? waitMax,
  bool Function()? callerGone,
  Map<String, String>? environment,
  void Function(String)? log,
}) async {
  if (!worktreeExclusive || worktreeRoot == null) return null;
  if (heavyWorktreeLockSkipReason(
        environment ?? Platform.environment,
        worktreeRoot,
      ) !=
      null) {
    return null;
  }
  return takeHeavyWorktreeLock(
    worktreeRoot,
    label,
    waitMax: waitMax,
    callerGone: callerGone,
    log: log,
  );
}

/// Runs [body] as a local run of [worktreeRoot], holding the
/// worktree lock [holdHeavyWorktreeForRun] decides on; [body] gets the
/// environment for the processes it starts (the lock's holder, so a nested
/// tool does not wait for it; empty when no lock is held).
Future<T> withHeavyWorktreeForRun<T>(
  bool worktreeExclusive,
  String? worktreeRoot,
  String label,
  Future<T> Function(Map<String, String> childEnvironment) body, {
  Duration? waitMax,
  bool Function()? callerGone,
  Map<String, String>? environment,
  void Function(String)? log,
}) async {
  final HeavyWorktreeLock? lock = await holdHeavyWorktreeForRun(
    worktreeExclusive,
    worktreeRoot,
    label,
    waitMax: waitMax,
    callerGone: callerGone,
    environment: environment,
    log: log,
  );
  try {
    return await body(lock?.childEnvironment ?? const <String, String>{});
  } finally {
    lock?.release();
  }
}

/// Runs [body] holding this checkout's worktree lock (see the file comment).
/// For work that must not overlap a run of this checkout that writes its
/// build/: swapping the prebuilt native libraries a running test has loaded
/// (host_native_libs.dart). A run of a command takes it through
/// [holdHeavyWorktreeForRun] instead.
///
/// Under a parent that holds this checkout's worktree lock
/// ([kHeavyWorktreeLockEnv] naming it: waiting for it from below would
/// deadlock), on CI and with FUSHI_HEAVY=off, [body] runs without it
/// ([heavyWorktreeLockSkipReason]). [waitMax] bounds the wait for the lock
/// (null: no bound): past it, [HeavyWaitTimeout] (`... gives up: ...`;
/// heavy.dart exits 75 on it). [waited] hears how long the wait took once
/// the lock is held (zero when none was taken), so a caller that queues
/// afterwards can bound both waits by one limit.
Future<T> withHeavyWorktreeLock<T>(
  String worktreeRoot,
  String label,
  Future<T> Function() body, {
  Duration? waitMax,
  Map<String, String>? environment,
  void Function(String)? log,
  void Function(Duration waited)? waited,
}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  if (heavyWorktreeLockSkipReason(env, worktreeRoot) != null) {
    waited?.call(Duration.zero);
    return body();
  }
  final Stopwatch sw = Stopwatch()..start();
  final HeavyWorktreeLock lock = await takeHeavyWorktreeLock(
    worktreeRoot,
    label,
    waitMax: waitMax,
    log: log,
  );
  waited?.call(sw.elapsed);
  try {
    return await body();
  } finally {
    lock.release();
  }
}

/// What is left of the wait limit [limit] (null: none) after [spent] went to
/// an earlier wait for the same run (the worktree lock before the queue):
/// never negative, so one limit bounds both waits together.
Duration? heavyRemainingWait(Duration? limit, Duration spent) {
  if (limit == null) return null;
  return spent >= limit ? Duration.zero : limit - spent;
}

/// The checkouts whose worktree lock this process holds ([heavyWorktreeKey]).
final Set<String> _heldWorktrees = <String>{};

/// How long a run that was given a slot waits for its worktree's lock with it:
/// as long as the lock may be passed from one to the next. Past that it gives
/// the slot back and waits without one (BUG-7129).
const Duration kHeavyWorktreeLockBrief = Duration(seconds: 2);

/// Whether [root]'s worktree lock is held now, by anybody here. The scheduler
/// asks this before it gives a run of that checkout a slot
/// (sched_daemon.dart). The lock is the OS's: of a holder that died it is free.
bool heavyWorktreeLockHeld(String root) {
  if (_heldWorktrees.contains(heavyWorktreeKey(root))) return true;
  final File f = File('$root/.codex-test/heavy/worktree.lock');
  // Nobody ever took it: not made here.
  if (!f.existsSync()) return false;
  try {
    final RandomAccessFile? mine = _tryLock(f);
    mine?.closeSync();
    return mine == null;
  } on FileSystemException {
    // The checkout went meanwhile, or nobody may open it: no one's lock.
    return false;
  }
}

/// A held worktree lock; [release] it when the writing is over (process
/// death releases the OS lock anyway).
class HeavyWorktreeLock {
  HeavyWorktreeLock._(this._file, this._key, this.root);
  RandomAccessFile? _file;
  final String _key;

  /// The checkout this locks (what [kHeavyWorktreeLockEnv] passes down).
  final String root;

  /// Environment for children: they skip this checkout's lock (it is ours).
  Map<String, String> get childEnvironment => <String, String>{
    kHeavyWorktreeLockEnv: root,
  };

  void release() {
    final RandomAccessFile? f = _file;
    if (f == null) return;
    _file = null;
    _heldWorktrees.remove(_key);
    f.closeSync();
  }
}

/// Waits for [root]'s worktree lock (<root>/.codex-test/heavy/worktree.lock)
/// and takes it. [waitMax] bounds the wait ([HeavyWaitTimeout] past it);
/// [callerGone] ends it ([HeavyCallerGone]) once it says so. The caller
/// checks [heavyWorktreeLockSkipReason] first.
Future<HeavyWorktreeLock> takeHeavyWorktreeLock(
  String root,
  String label, {
  Duration? waitMax,
  bool Function()? callerGone,
  void Function(String)? log,
}) async {
  final void Function(String) say = log ?? (String l) => stderr.writeln(l);
  final Stopwatch sw = Stopwatch()..start();
  final Directory d = Directory('$root/.codex-test/heavy')
    ..createSync(recursive: true);
  final File info = File('${d.path}/worktree.json');
  final File lockFile = File('${d.path}/worktree.lock');
  final String key = heavyWorktreeKey(root);
  bool told = false;
  while (true) {
    if (callerGone != null && callerGone()) throw const HeavyCallerGone();
    // Held by this very process (another lane): do not even open the file --
    // POSIX would grant the lock again, and closing the probe would drop it.
    final RandomAccessFile? f = _heldWorktrees.contains(key)
        ? null
        : _tryLock(lockFile);
    if (f != null) {
      _heldWorktrees.add(key);
      _describeHolder(info, label);
      return HeavyWorktreeLock._(f, key, root);
    }
    if (!told) {
      say(
        'heavy: this worktree already has a test/build running '
        '(${_readText(info)}); waiting for it',
      );
      told = true;
    }
    if (waitMax != null && sw.elapsed > waitMax) {
      throw HeavyWaitTimeout(
        'heavy: $label gives up: worktree still busy after '
        '${sw.elapsed.inMinutes} min (${_readText(info)})',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

/// Says in [info] who holds the lock beside it, for whoever waits. The lock is
/// the OS's, on an empty file: it is held whether or not this can be written
/// (on a full disk it cannot, and the cleanup that makes room there needs the
/// lock, disk/room.dart).
void _describeHolder(File info, String label) {
  try {
    info.writeAsStringSync(
      jsonEncode(<String, Object>{
        'pid': pid,
        'label': label,
        'startedAt': DateTime.now().millisecondsSinceEpoch,
      }),
    );
  } on FileSystemException {
    try {
      // Not the one before, nor half of this one.
      info.deleteSync();
    } on FileSystemException {
      // As little to be done.
    }
  }
}

String _readText(File f) {
  try {
    return f.readAsStringSync();
  } on FileSystemException {
    return '?';
  }
}

/// Windows `ERROR_SHARING_VIOLATION`.
const int _windowsSharingViolation = 32;

/// An exclusive lock on [f], or null while it is not this caller's to take.
///
/// Normally that means another process holds the lock. On Windows the open
/// itself can also lose: deleting a file opens it with DELETE access, a Dart
/// file handle does not share that access, so while a ticket is being deleted
/// (its owner releasing it, or another waiter sweeping a dead one) every
/// other open of it fails with a sharing violation. That file is on its way
/// out, not free to lock, so it reads as held; the caller's next poll finds
/// it gone. Any other failure to open is a real error and still throws.
RandomAccessFile? _tryLock(File f) {
  final RandomAccessFile raf;
  try {
    raf = f.openSync(mode: FileMode.append);
  } on FileSystemException catch (e) {
    if (Platform.isWindows &&
        e.osError?.errorCode == _windowsSharingViolation) {
      return null;
    }
    rethrow;
  }
  try {
    raf.lockSync(FileLock.exclusive);
    return raf;
  } on FileSystemException {
    raf.closeSync();
    return null;
  }
}

// ---- Windows: memory status and the Job Object ---------------------------

final class _MemoryStatusEx extends Struct {
  @Uint32()
  external int dwLength;
  @Uint32()
  external int dwMemoryLoad;
  @Uint64()
  external int ullTotalPhys;
  @Uint64()
  external int ullAvailPhys;
  @Uint64()
  external int ullTotalPageFile;
  @Uint64()
  external int ullAvailPageFile;
  @Uint64()
  external int ullTotalVirtual;
  @Uint64()
  external int ullAvailVirtual;
  @Uint64()
  external int ullAvailExtendedVirtual;
}

DynamicLibrary? _kernel32Lib;
DynamicLibrary get _kernel32 =>
    _kernel32Lib ??= DynamicLibrary.open('kernel32.dll');

MemorySnapshot? _windowsMemory() {
  final int Function(Pointer<_MemoryStatusEx>) globalMemoryStatusEx = _kernel32
      .lookupFunction<
        Int32 Function(Pointer<_MemoryStatusEx>),
        int Function(Pointer<_MemoryStatusEx>)
      >('GlobalMemoryStatusEx');
  final Pointer<_MemoryStatusEx> p = calloc<_MemoryStatusEx>();
  try {
    p.ref.dwLength = sizeOf<_MemoryStatusEx>();
    if (globalMemoryStatusEx(p) == 0) return null;
    const int mb = 1024 * 1024;
    return MemorySnapshot(
      totalPhysMb: p.ref.ullTotalPhys ~/ mb,
      availPhysMb: p.ref.ullAvailPhys ~/ mb,
      // ullTotalPageFile / ullAvailPageFile are the commit limit / what is
      // left of it, despite the names.
      availCommitMb: p.ref.ullAvailPageFile ~/ mb,
    );
  } finally {
    calloc.free(p);
  }
}

// The caller is gone (2026-11-20). Stopping a Claude Code Bash task kills
// its bash and that bash's conhost.exe, but not a heavy.dart started through
// Git Bash's `dart` shell script: msys's fork leaves an intermediate process
// that is gone, so the Win32 parent chain breaks above `cmd /c dart.bat ->
// dart.exe -> dartvm.exe` and a tree kill never finds it. heavy.dart lived on
// in the queue, and once admitted started its command (inheritStdio) into a
// console whose host was dead: 0xC0000142 within 0 s, the slot freed, the
// next orphan admitted and dead the same way (21 of 24 such crashes in
// history.jsonl, 11-16..11-20; reproduced three times by stopping a task).
// What is left of the console tells: GetConsoleProcessList read 5 before the
// stop and 0 after it, and still 5 for a task only moved to the background.

/// How often a run checks its caller (queued and while it runs).
const Duration kHeavyCallerCheckEvery = Duration(seconds: 5);

/// Readings of "no console" in a row before the caller counts as gone: one
/// odd reading cancels nothing.
const int kHeavyCallerGoneReads = 2;

/// Whether whoever started this process is still there, judged by the
/// console it was started from (Windows): a process started with a console
/// whose console disappears was cancelled. A process started without one (CI,
/// a service, DETACHED_PROCESS) is never judged; elsewhere it never is
/// either.
class HeavyCallerWatch {
  /// [consoleProcesses] counts the processes attached to this process's
  /// console, 0 when it has none or it is gone. Read once now: only a
  /// process that has a console at this point is watched.
  HeavyCallerWatch(int Function() consoleProcesses)
    : _read = consoleProcesses,
      watching = consoleProcesses() > 0;

  /// This process's own console (GetConsoleProcessList); not watched off
  /// 64-bit Windows.
  factory HeavyCallerWatch.forThisProcess() => HeavyCallerWatch(
    Platform.isWindows && sizeOf<IntPtr>() == 8
        ? _consoleProcessCount
        : () => 0,
  );

  final int Function() _read;

  /// The process had a console when the watch began.
  final bool watching;
  int _zeros = 0;

  /// Takes one reading; true once [kHeavyCallerGoneReads] readings in a row
  /// found no console (and from then on, without reading again).
  bool gone() {
    if (!watching) return false;
    if (_zeros >= kHeavyCallerGoneReads) return true;
    _zeros = _read() == 0 ? _zeros + 1 : 0;
    return _zeros >= kHeavyCallerGoneReads;
  }

  /// The last reading found no console but too few in a row to say so yet.
  bool get suspect => watching && _zeros > 0 && _zeros < kHeavyCallerGoneReads;

  /// Takes a reading, and while [suspect] more of them [gap] apart, until it
  /// is settled: for a moment where the next poll is not coming (just before
  /// a command starts, just after it ended). True when the caller is gone.
  Future<bool> settle({Duration gap = const Duration(seconds: 1)}) async {
    bool out = gone();
    while (suspect) {
      await Future<void>.delayed(gap);
      out = gone();
    }
    return out;
  }
}

final int Function(Pointer<Uint32>, int) _getConsoleProcessList = _kernel32
    .lookupFunction<
      Uint32 Function(Pointer<Uint32>, Uint32),
      int Function(Pointer<Uint32>, int)
    >('GetConsoleProcessList');

/// GetConsoleProcessList with room for one: the count (all of them, as the
/// buffer is too small for more), 0 without a usable console.
int _consoleProcessCount() {
  final Pointer<Uint32> buf = calloc<Uint32>(1);
  try {
    return _getConsoleProcessList(buf, 1);
  } finally {
    calloc.free(buf);
  }
}

// JOBOBJECT_EXTENDED_LIMIT_INFORMATION (x64): BasicLimitInformation is 64
// bytes (LimitFlags at 16, PriorityClass at 56), IoInfo 48, then
// ProcessMemoryLimit 112, JobMemoryLimit 120, PeakProcessMemoryUsed 128,
// PeakJobMemoryUsed 136; 144 in all.
const int _kExtendedLimitInformation = 9;
const int _kExtendedLimitSize = 144;
// JOBOBJECT_BASIC_ACCOUNTING_INFORMATION: TotalUserTime at 0 and
// TotalKernelTime at 8 (100 ns units, every process the job ever held);
// 48 bytes in all.
const int _kBasicAccountingInformation = 1;
const int _kBasicAccountingSize = 48;
const int _kLimitPriorityClass = 0x20;
const int _kLimitJobMemory = 0x200;
const int _kLimitKillOnJobClose = 0x2000;
const int _kBelowNormalPriorityClass = 0x4000;

/// LimitFlags of the [joinHeavyJob] job: below-normal priority and
/// kill-on-close, never a memory ceiling -- the tool in the job is what
/// records the run, and the ceiling belongs to the work it starts
/// ([HeavyStepJob]; BUG-5877).
const int kHeavyJobLimitFlags = _kLimitPriorityClass | _kLimitKillOnJobClose;

/// This process's throttling Job Object (Windows x64), joined with
/// [joinHeavyJob]; every process started afterwards is inside it. It has no
/// memory ceiling: the work is held to the run's ceiling in jobs of its own
/// (step_processes.dart StepProcesses(capMb)), whose peaks are the run's.
class HeavyJob {
  HeavyJob._(this._handle);

  final int _handle;

  /// CPU time (user + kernel) the whole tree has used so far, the processes
  /// that already ended included; null when the OS does not say.
  Duration? cpuTime() {
    final Pointer<Uint8> info = calloc<Uint8>(_kBasicAccountingSize);
    try {
      final int ok = _queryJob(
        _handle,
        _kBasicAccountingInformation,
        info.cast(),
        _kBasicAccountingSize,
        nullptr,
      );
      if (ok == 0) return null;
      final Pointer<Int64> t = info.cast<Int64>();
      return Duration(microseconds: (t[0] + t[1]) ~/ 10);
    } finally {
      calloc.free(info);
    }
  }
}

final int Function(Pointer<Void>, Pointer<Utf16>) _createJob = _kernel32
    .lookupFunction<
      IntPtr Function(Pointer<Void>, Pointer<Utf16>),
      int Function(Pointer<Void>, Pointer<Utf16>)
    >('CreateJobObjectW');
final int Function(int, int, Pointer<Void>, int) _setJob = _kernel32
    .lookupFunction<
      Int32 Function(IntPtr, Int32, Pointer<Void>, Uint32),
      int Function(int, int, Pointer<Void>, int)
    >('SetInformationJobObject');
final int Function(int, int, Pointer<Void>, int, Pointer<Uint32>) _queryJob =
    _kernel32.lookupFunction<
      Int32 Function(IntPtr, Int32, Pointer<Void>, Uint32, Pointer<Uint32>),
      int Function(int, int, Pointer<Void>, int, Pointer<Uint32>)
    >('QueryInformationJobObject');
final int Function(int, int) _assignJob = _kernel32
    .lookupFunction<Int32 Function(IntPtr, IntPtr), int Function(int, int)>(
      'AssignProcessToJobObject',
    );
final int Function() _currentProcess = _kernel32
    .lookupFunction<IntPtr Function(), int Function()>('GetCurrentProcess');

/// Puts this process (and so everything it starts from now on) into a job
/// with below-normal priority and kill-on-close ([kHeavyJobLimitFlags]).
/// Null where unsupported (non-Windows, 32-bit, CI, or the OS refused); the
/// run then proceeds unthrottled and [log] says so.
///
/// No memory ceiling, by construction: a tool that joined its work's
/// ceiling died of it. 2026-12-05/06 (BUG-5877) heavy.dart's own VM aborted
/// with `Could not start thread DartWorker: 22` (the CRT's EINVAL for a
/// refused stack commit; 0xC0000409, a bare 127 in a shell) whenever the
/// analysis server it ran filled the shared 48 GB job: no verdict, no peak,
/// no history line, and its kill-on-close ended the analysis too. The
/// ceiling is on each command's own job instead ([HeavyStepJob.open]).
HeavyJob? joinHeavyJob({void Function(String line)? log}) {
  if (!Platform.isWindows || sizeOf<IntPtr>() != 8) return null;
  // CI and FUSHI_HEAVY=off mean "no throttling at all". (Nested holders do
  // join: their own job sits inside the parent's.)
  final String? skip = heavyLeaseSkipReason(Platform.environment);
  if (skip == 'CI' || skip == 'FUSHI_HEAVY=off') return null;
  final int job = _createJob(nullptr, nullptr);
  if (job == 0) {
    log?.call('heavy: CreateJobObject failed; running unthrottled');
    return null;
  }
  final Pointer<Uint8> info = calloc<Uint8>(_kExtendedLimitSize);
  try {
    info.cast<Uint32>()[16 ~/ 4] = kHeavyJobLimitFlags;
    info.cast<Uint32>()[56 ~/ 4] = _kBelowNormalPriorityClass;
    if (_setJob(
              job,
              _kExtendedLimitInformation,
              info.cast(),
              _kExtendedLimitSize,
            ) ==
            0 ||
        _assignJob(job, _currentProcess()) == 0) {
      log?.call('heavy: could not join a Job Object; running unthrottled');
      return null;
    }
  } finally {
    calloc.free(info);
  }
  // The handle stays open for the life of this process: closing it (here, or
  // by exiting) kills whatever the run left behind.
  return _joinedJob = HeavyJob._(job);
}

/// The job this process joined ([joinHeavyJob]), or null: what a run's
/// guard reads the tree's CPU time from.
HeavyJob? get joinedHeavyJob => _joinedJob;
HeavyJob? _joinedJob;

final int Function(int) _closeHandle = _kernel32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
final int Function(int, int) _terminateJob = _kernel32
    .lookupFunction<Int32 Function(IntPtr, Uint32), int Function(int, int)>(
      'TerminateJobObject',
    );

/// One command's own Job Object, nested in the tool's ([joinHeavyJob]): the
/// only place a heavy run's memory ceiling lives. Every command a tool runs
/// (heavy.dart's run, each pre_push_check step, each flutter_test_failures
/// batch, each local batch of a scheduler job) is created inside one, so
/// the command is held to the run's ceiling while the tool that watches it
/// stays outside it, and whatever it left behind is ended before the next
/// one starts.
///
/// Without it every step shared the tool's one job, sized for a test batch:
/// a full `flutter analyze` (ceiling 16 GB, peaks of 10-15 GB) ran under the
/// test ceiling of 12 GB and died on it with 0xC0000409, and the analysis
/// server it orphaned kept its memory while the next two analyzes ran --
/// three analysis servers in one 12 GB job (2026-11-28/29, twice).
class HeavyStepJob {
  HeavyStepJob._(this._handle, this.capMb);

  int _handle;

  /// The step's memory ceiling in MB; null for [openUncapped].
  final int? capMb;

  /// A job with a [capMb] ceiling and kill-on-close, empty until a process
  /// is created in it ([handle]).
  /// Null wherever [joinHeavyJob] gives none (non-Windows, CI,
  /// FUSHI_HEAVY=off) or the OS refuses: the step then runs in the tool's
  /// job alone.
  static HeavyStepJob? open(int capMb) {
    if (!Platform.isWindows || sizeOf<IntPtr>() != 8) return null;
    final String? skip = heavyLeaseSkipReason(Platform.environment);
    if (skip == 'CI' || skip == 'FUSHI_HEAVY=off') return null;
    return _create(capMb);
  }

  /// A kill-on-close job without a ceiling: no throttling, only the end of
  /// what the step leaves behind, so also under CI / FUSHI_HEAVY=off
  /// (test_flow/step_processes.dart). Null off Windows x64 or when the OS
  /// refuses.
  static HeavyStepJob? openUncapped() {
    if (!Platform.isWindows || sizeOf<IntPtr>() != 8) return null;
    return _create(null);
  }

  static HeavyStepJob? _create(int? capMb) {
    final int job = _createJob(nullptr, nullptr);
    if (job == 0) return null;
    final Pointer<Uint8> info = calloc<Uint8>(_kExtendedLimitSize);
    try {
      info.cast<Uint32>()[16 ~/ 4] =
          _kLimitKillOnJobClose | (capMb != null ? _kLimitJobMemory : 0);
      if (capMb != null) info.cast<Uint64>()[120 ~/ 8] = capMb * 1024 * 1024;
      if (_setJob(
            job,
            _kExtendedLimitInformation,
            info.cast(),
            _kExtendedLimitSize,
          ) ==
          0) {
        _closeHandle(job);
        return null;
      }
    } finally {
      calloc.free(info);
    }
    return HeavyStepJob._(job, capMb);
  }

  /// The job's handle (0 once closed): what test_flow/
  /// step_processes_windows.dart creates a step's process inside, so that
  /// the process is in the job from its first instruction on and everything
  /// it starts is too.
  int get handle => _handle;

  /// CPU time (user + kernel) the step's tree has used so far, the
  /// processes that already ended included; null when the OS does not say.
  Duration? cpuTime() {
    if (_handle == 0) return null;
    final Pointer<Uint8> info = calloc<Uint8>(_kBasicAccountingSize);
    try {
      final int ok = _queryJob(
        _handle,
        _kBasicAccountingInformation,
        info.cast(),
        _kBasicAccountingSize,
        nullptr,
      );
      if (ok == 0) return null;
      final Pointer<Int64> t = info.cast<Int64>();
      return Duration(microseconds: (t[0] + t[1]) ~/ 10);
    } finally {
      calloc.free(info);
    }
  }

  /// Peak committed memory of the step's tree so far, in MB.
  int? peakMb() {
    if (_handle == 0) return null;
    final Pointer<Uint8> info = calloc<Uint8>(_kExtendedLimitSize);
    try {
      final int ok = _queryJob(
        _handle,
        _kExtendedLimitInformation,
        info.cast(),
        _kExtendedLimitSize,
        nullptr,
      );
      if (ok == 0) return null;
      return info.cast<Uint64>()[136 ~/ 8] ~/ (1024 * 1024);
    } finally {
      calloc.free(info);
    }
  }

  /// Ends every process still in the job; the job stays open.
  void terminate() {
    if (_handle == 0) return;
    _terminateJob(_handle, 1);
  }

  /// Ends every process still in the job and closes it; safe to call twice.
  void close() {
    if (_handle == 0) return;
    _terminateJob(_handle, 1);
    _closeHandle(_handle);
    _handle = 0;
  }
}
