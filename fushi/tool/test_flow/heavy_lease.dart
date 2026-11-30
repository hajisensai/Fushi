// The machine-wide heavy-run lease: every local `flutter test` / analyze /
// build an agent starts takes one (tool/heavy.dart wraps any command;
// pre_push_check and flutter_test_failures take theirs themselves).
//
//   * Slots are OS file locks under <LOCALAPPDATA>/fushi-heavy/slot-N.lock.
//     Taking one is atomic, and a process that dies releases it -- no polling
//     race (the old gate let every waiter start at once) and no stale holder
//     (a dead run used to keep the gate shut for hours).
//   * A free slot is taken when the run's memory ceiling fits the budget next
//     to the ceilings the holders booked (2026-10-19, see heavy_budget.dart);
//     the live free memory is never consulted (removed 2026-10-03).
//   * Writers of one checkout's build/ (native assets, sqlite3.dll, result
//     files) additionally hold <repo>/.codex-test/heavy/worktree.lock.
//   * On Windows the holder joins a Job Object: below-normal priority (the
//     desktop wins every contended core), a memory ceiling for the whole tree,
//     and kill-on-close (a flutter_tester can no longer outlive its run and
//     lock sqlite3.dll for the next one).
//   * Waiters queue first come, first served: each holds a locked ticket under
//     <state>/queue/ and the oldest live ticket takes a free slot. A later one
//     goes first only past waiters whose booking does not fit the budget right
//     now, and only within the room that leaves the head's booking free
//     (heavy_budget.dart heavyMayGoAhead), so a run is never starved by later
//     arrivals. A dead waiter's ticket is no longer locked and is swept by
//     whoever sees it.
//   * The same command submitted again from the same directory while the
//     first still queues takes over its place: the queued one is told through
//     <ticket>.superseded and leaves (HeavyLeaseSuperseded), so a re-launched
//     script does not queue the run twice.
//   * A held slot is bound to its holder's caller and to its progress, in
//     this library, for every tool that takes one (2026-11-29: a
//     pre_push_check whose caller had been stopped held a slot for 67
//     minutes; only heavy.dart watched its caller then). While a slot is
//     held a guard checks every few seconds that whoever started the holder
//     is still there (HeavyCallerWatch) and that the holder's Job Object
//     still uses CPU time; a holder whose caller is gone, or whose whole
//     tree used none for kHeavyIdleLimit, is ended (HeavyLeaseGuard) -- the
//     OS lock and, through the Job's kill-on-close, every process it
//     started go with it. The caller half does not need a slot: a lease
//     taken on a lane without one (FUSHI_HEAVY=off, CI, nested) is guarded
//     the same way, since those runs have no Job to end them.
// Nothing ever "runs anyway", and nothing gives up by default: a run waits in
// the queue until it is admitted (owner's call, 2026-10-03). An explicit wait
// limit is still honoured: past it the run fails and says why.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'heavy_budget.dart';
import 'heavy_history.dart';
import 'heavy_wait_estimate.dart';

/// Where the slot locks live: one directory per machine (per user).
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
    return MemorySnapshot(
      totalPhysMb: total ~/ 1024,
      availPhysMb: avail ~/ 1024,
    );
  } on FileSystemException {
    return null;
  }
}

/// A taken lease; [release] it when the run is over (process death releases
/// the OS locks anyway).
class HeavyLease {
  HeavyLease._({
    required this.slot,
    required this.skipReason,
    required this.waited,
    RandomAccessFile? slotLock,
    _WorktreeLock? worktreeLock,
    File? slotInfo,
  }) : _slotLock = slotLock,
       _worktreeLock = worktreeLock,
       _slotInfo = slotInfo;

  /// The slot held, or null when no lease was needed ([skipReason]).
  final int? slot;
  final String? skipReason;
  final Duration waited;
  RandomAccessFile? _slotLock;
  _WorktreeLock? _worktreeLock;
  final File? _slotInfo;
  HeavyLeaseGuard? _guard;

  /// Whether this lease holds its checkout's worktree lock (a
  /// worktree-exclusive need, admitted with a slot): nothing else of the
  /// checkout runs or swaps its native libraries until [release].
  bool get holdsWorktreeLock => _worktreeLock != null;

  /// What happens when the guard finds the holder lost ([HeavyLeaseLoss])
  /// instead of leaving the process at once: a holder that has more to
  /// clean up than the lease and its own children (a command to kill and
  /// record, remote runs to stop) sets it, and then has to end the run
  /// itself. Every lease has a guard until [release], also one without a
  /// slot ([skipReason]): only its idle limit needs a slot.
  set onLost(void Function(HeavyLeaseLoss why) handler) {
    final HeavyLeaseGuard? guard = _guard;
    if (guard == null) {
      throw StateError('onLost set on a released lease');
    }
    guard.onLost = handler;
  }

  /// Environment for children: nested tools see what this lease holds as
  /// held -- the slot ([kHeavyLeaseEnv]) and, separately, this checkout's
  /// worktree lock ([kHeavyWorktreeLockEnv], only when [holdsWorktreeLock]).
  Map<String, String> get childEnvironment => <String, String>{
    if (slot != null) kHeavyLeaseEnv: '$pid',
    if (_worktreeLock != null) kHeavyWorktreeLockEnv: _worktreeLock!.root,
  };

  void release() {
    _guard?.stop();
    _guard = null;
    final RandomAccessFile? s = _slotLock;
    if (s != null) {
      _slotLock = null;
      if (slot != null) _heldInProcess.remove(slot);
      try {
        _slotInfo?.writeAsStringSync('');
      } on FileSystemException {
        // Diagnostic file only; the lock is what counts.
      }
      s.closeSync();
    }
    final _WorktreeLock? w = _worktreeLock;
    if (w != null) {
      _worktreeLock = null;
      w.release();
    }
  }
}

/// Why a held slot's holder counts as lost.
enum HeavyLeaseLoss {
  /// Whoever started the holder is gone ([HeavyCallerWatch]).
  callerGone,

  /// Nothing in the holder's Job Object used CPU time for [kHeavyIdleLimit].
  idle,
}

/// How long a holder's whole process tree may use no CPU time
/// ([kHeavyIdleCpu] in all) before it counts as hung. A test run, an analyze
/// or a build that still works uses a core most of the time; one that waits
/// on a connection that went dead uses none.
const Duration kHeavyIdleLimit = Duration(minutes: 30);

/// CPU time below which a holder's tree counts as having done nothing since
/// the last look (an idle Dart VM's timers add up to a fraction of this).
const Duration kHeavyIdleCpu = Duration(seconds: 1);

/// Watches a held slot's holder (this process): every [every] it asks
/// [callerGone], and reads [cpuTime] (the CPU time the holder's tree has
/// used so far; null when it cannot be read) against [idleLimit]. The first
/// loss ends the watch and goes to [onLost]; by default the process leaves
/// at once ([kHeavyCallerGoneExit] / [kHeavyIdleExit]) -- its OS locks and,
/// on Windows, everything inside its Job Object go with it.
class HeavyLeaseGuard {
  HeavyLeaseGuard({
    required this.label,
    bool Function()? callerGone,
    Duration? Function()? cpuTime,
    Duration? idleLimit = kHeavyIdleLimit,
    Duration every = kHeavyCallerCheckEvery,
    void Function(HeavyLeaseLoss why)? onLost,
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
  void Function(HeavyLeaseLoss why) onLost;
  Timer? _timer;
  Duration? _mark;
  final Stopwatch _idle = Stopwatch()..start();

  /// Whether anything is watched at all.
  bool get watching => _timer != null;

  /// One look (the timer's; tests call it). Reports a loss once.
  void check() {
    if (_timer == null) return;
    final bool Function()? gone = _callerGone;
    if (gone != null && gone()) return _lost(HeavyLeaseLoss.callerGone);
    final Duration? cpu = _cpuTime?.call();
    final Duration? mark = _mark;
    if (cpu == null) return;
    if (mark == null || cpu - mark >= kHeavyIdleCpu || cpu < mark) {
      _mark = cpu;
      _idle.reset();
      return;
    }
    if (_idle.elapsed >= _idleLimit!) _lost(HeavyLeaseLoss.idle);
  }

  void _lost(HeavyLeaseLoss why) {
    stop();
    onLost(why);
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  static void Function(HeavyLeaseLoss why) _leave(String label) =>
      (HeavyLeaseLoss why) {
        stderr.writeln('heavy: $label: ${heavyLeaseLossText(why)}');
        exit(heavyLeaseLossExit(why));
      };
}

/// What a lost holder says before it goes.
String heavyLeaseLossText(HeavyLeaseLoss why) => switch (why) {
  HeavyLeaseLoss.callerGone =>
    'whoever started this run is gone; leaving, and everything it started '
        'goes with it',
  HeavyLeaseLoss.idle =>
    'nothing this run started used any CPU time for '
        '${kHeavyIdleLimit.inMinutes} min -- it is hung, holding a slot; '
        'ending it',
};

/// The exit code of a holder lost for [why].
int heavyLeaseLossExit(HeavyLeaseLoss why) => switch (why) {
  HeavyLeaseLoss.callerGone => kHeavyCallerGoneExit,
  HeavyLeaseLoss.idle => kHeavyIdleExit,
};

/// The environment variable a holder of a checkout's worktree lock passes to
/// its process tree: that checkout's root. Separate from [kHeavyLeaseEnv]
/// (a held machine slot): an analyze holds a slot but no worktree lock, and a
/// tool that holds only the worktree lock (ensure_native_libs.dart -- ...)
/// holds no slot. A child skips the worktree lock only for the very checkout
/// named here -- the OS lock is the parent's, and waiting for it from below
/// would deadlock; any other checkout it locks as usual.
const String kHeavyWorktreeLockEnv = 'FUSHI_HEAVY_WORKTREE_LOCK';

/// [root] in one spelling for comparing checkouts (absolute, `/`, no trailing
/// separator; case-folded where the file system is: Windows, macOS).
String heavyWorktreeKey(String root) {
  String s = Uri.file(
    root,
    windows: Platform.isWindows,
  ).normalizePath().toFilePath(windows: false);
  if (!s.startsWith('/') && !RegExp(r'^[A-Za-z]:').hasMatch(s)) {
    s = '${Directory.current.path.replaceAll(r'\', '/')}/$s';
  }
  s = s.replaceAll(r'\', '/');
  while (s.length > 1 && s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return Platform.isWindows || Platform.isMacOS ? s.toLowerCase() : s;
}

/// Why no worktree lock is taken for [worktreeRoot] in [env], or null when
/// one is: CI and FUSHI_HEAVY=off as for a lease, or a parent that holds this
/// checkout's lock ([kHeavyWorktreeLockEnv] naming it). A parent's slot
/// ([kHeavyLeaseEnv]) says nothing about the worktree lock.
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

/// This process's own caller watch, made at the first lease it asks for.
HeavyCallerWatch? _ownCaller;

/// Thrown when no slot was free within the wait limit.
class HeavyLeaseTimeout implements Exception {
  HeavyLeaseTimeout(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The run is offered elsewhere while it waits here (tool/heavy.dart asking
/// the other machines, test_flow/heavy_offload_rival.dart): whichever side
/// comes first runs it.
abstract interface class HeavyLeaseRival {
  /// The other side took the run: stop waiting and leave the queue.
  bool get tookIt;

  /// Called under the admission gate once a free slot is locked, before it
  /// is used: true when the run is now this machine's, false when the other
  /// side took it first (the slot is let go again).
  bool claimHere();
}

/// Thrown when the [HeavyLeaseRival] took the run: no slot is held and the
/// queue ticket (and worktree lock) are gone.
class HeavyLeaseWithdrawn implements Exception {
  const HeavyLeaseWithdrawn();
  @override
  String toString() => 'heavy: taken elsewhere while queued here';
}

/// tool/heavy.dart's exit code for a run that left the queue superseded.
const int kHeavySupersededExit = 79;

/// Thrown when the same command was submitted again from the same directory
/// while this run queued: that submission ([byPid]) has this run's place in
/// the queue. No slot is held; the ticket and worktree lock are gone.
class HeavyLeaseSuperseded implements Exception {
  const HeavyLeaseSuperseded(this.byPid);
  final int byPid;
  @override
  String toString() =>
      'heavy: superseded -- the same command was submitted again from this '
      'directory (pid $byPid) and has the place this run had in the queue';
}

/// Thrown while queued once whoever started this run is gone
/// ([HeavyCallerWatch]): nobody reads its result any more, and a command
/// started into a console that no longer exists dies at once
/// (`0xC0000142`). No slot is held; the ticket and worktree lock are gone.
class HeavyLeaseCallerGone implements Exception {
  const HeavyLeaseCallerGone();
  @override
  String toString() =>
      'heavy: the caller is gone (the console it started this run from no '
      'longer exists); leaving the queue';
}

/// Slots this process holds. POSIX record locks do not conflict within one
/// process (and closing any descriptor of the file drops them), so a process
/// that runs two lanes at once must never reopen a slot it holds.
final Set<int> _heldInProcess = <int>{};

/// Serializes this process's own admissions (same POSIX reason).
Future<void> _admissionChain = Future<void>.value();

/// Takes a lease for [need]. [worktreeRoot] (the repo root) is required for
/// worktree-exclusive needs; [waitMax] bounds the queueing (null: no bound).
/// [environment] / [readMemory] default to the real ones (tests inject).
/// With a [rival] the wait ends in [HeavyLeaseWithdrawn] as soon as the rival
/// took the run, and a slot is only used once [HeavyLeaseRival.claimHere]
/// said so. With a [runKey] (heavy_budget.dart heavyRunKey) a queued run of
/// the same key is superseded: it leaves with [HeavyLeaseSuperseded] and this
/// one queues in its place. The wait ends in [HeavyLeaseCallerGone] once
/// [callerGone] says the caller is gone, checked before every admission
/// attempt; by default that is this process's own [HeavyCallerWatch], so
/// every tool that takes a lease is bound to its caller, queued or admitted.
/// The lease that comes back is watched by a [HeavyLeaseGuard] until
/// [HeavyLease.release]: the caller as above -- also on a lane that takes no
/// slot ([heavyLeaseSkipReason]) -- and, for a held slot, the CPU time of the
/// process's Job Object ([joinHeavyJob]) against [idleLimit] -- null for a
/// holder that keeps its slot while it waits on other machines.
/// Under a [waitMax], a queued run that is predicted not to get a slot in
/// time (heavy_wait_estimate.dart, at [typicalRuns]: kind name -> typical
/// run, by default this machine's history) gives up at once with
/// [HeavyLeaseTimeout] instead of waiting the limit out.
Future<HeavyLease> acquireHeavyLease({
  required HeavyNeed need,
  required String label,
  String? worktreeRoot,
  String? runKey,
  Duration? waitMax,
  HeavyLeaseRival? rival,
  bool Function()? callerGone,
  Duration? idleLimit = kHeavyIdleLimit,
  Duration guardEvery = kHeavyCallerCheckEvery,
  void Function(String line)? log,
  Map<String, String>? environment,
  MemorySnapshot? Function() readMemory = readMemorySnapshot,
  Duration poll = const Duration(seconds: 5),
  Map<String, Duration>? typicalRuns,
}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  final void Function(String) say = log ?? (String l) => stderr.writeln(l);
  if (callerGone == null) {
    final HeavyCallerWatch own = _ownCaller ??=
        HeavyCallerWatch.forThisProcess();
    if (own.watching) callerGone = own.gone;
  }
  final String? skip = heavyLeaseSkipReason(env);
  final HeavyLease lease = skip != null
      ? await _withoutSlot(
          need: need,
          label: label,
          skip: skip,
          worktreeRoot: worktreeRoot,
          runKey: runKey,
          waitMax: waitMax,
          callerGone: callerGone,
          say: say,
          env: env,
        )
      : await _acquire(
          need: need,
          label: label,
          worktreeRoot: worktreeRoot,
          runKey: runKey,
          waitMax: waitMax,
          rival: rival,
          callerGone: callerGone,
          say: say,
          env: env,
          readMemory: readMemory,
          poll: poll,
          typicalRuns: typicalRuns,
        );
  // Every lease is bound to the caller, with a slot or without: a run that
  // needs no lease (FUSHI_HEAVY=off, CI, nested under a holder) is no less
  // pointless once nobody reads its result, and off / CI have no Job Object
  // that would end it either. The idle limit is a held slot's alone -- a run
  // without one keeps nothing from anybody.
  lease._guard = HeavyLeaseGuard(
    label: label,
    callerGone: callerGone,
    cpuTime: lease.slot == null ? null : _joinedJob?.cpuTime,
    idleLimit: idleLimit,
    every: guardEvery,
  );
  return lease;
}

/// Runs [body] holding this checkout's worktree lock -- the one every
/// worktree-exclusive heavy run (a test, a build) holds for its whole run --
/// but no machine slot and no memory booking. For work that must not overlap
/// a run of this checkout yet uses no memory worth booking: swapping the
/// prebuilt native libraries a running test has loaded
/// (host_native_libs.dart).
///
/// Under a parent that holds this checkout's worktree lock
/// ([kHeavyWorktreeLockEnv] naming it: waiting for it from below would
/// deadlock), on CI and with FUSHI_HEAVY=off, [body] runs without it
/// ([heavyWorktreeLockSkipReason]); a parent's slot alone ([kHeavyLeaseEnv],
/// an analyze) does not count. [waitMax] bounds the wait for the lock as it
/// bounds a lease's (null: no bound): past it, [HeavyLeaseTimeout] (`...
/// gives up: ...`; heavy.dart exits 75 on it). [waited] hears how long the
/// wait took once the lock is held (zero when none was taken), so a caller
/// that queues afterwards can bound both waits by one limit.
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
  final _WorktreeLock lock = await _waitWorktreeLock(
    worktreeRoot,
    label,
    sw,
    waitMax,
    log ?? (String l) => stderr.writeln(l),
    null,
    state: heavyStateDir(env)..createSync(recursive: true),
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

/// A lease without a slot ([skip]: CI, FUSHI_HEAVY=off, a parent's slot).
/// Under a parent's slot alone the worktree lock is still this run's to take
/// for a worktree-exclusive [need]: only [kHeavyWorktreeLockEnv] naming this
/// checkout says the parent holds it (an analyze parent holds a slot, not the
/// lock).
Future<HeavyLease> _withoutSlot({
  required HeavyNeed need,
  required String label,
  required String skip,
  required String? worktreeRoot,
  required String? runKey,
  required Duration? waitMax,
  required bool Function()? callerGone,
  required void Function(String) say,
  required Map<String, String> env,
}) async {
  final Stopwatch sw = Stopwatch()..start();
  _WorktreeLock? worktree;
  if (need.worktreeExclusive &&
      worktreeRoot != null &&
      heavyWorktreeLockSkipReason(env, worktreeRoot) == null) {
    worktree = await _waitWorktreeLock(
      worktreeRoot,
      label,
      sw,
      waitMax,
      say,
      null,
      state: heavyStateDir(env)..createSync(recursive: true),
      runKey: runKey,
      callerGone: callerGone,
    );
  }
  return HeavyLease._(
    slot: null,
    skipReason: skip,
    waited: sw.elapsed,
    worktreeLock: worktree,
  );
}

Future<HeavyLease> _acquire({
  required HeavyNeed need,
  required String label,
  required String? worktreeRoot,
  required String? runKey,
  required Duration? waitMax,
  required HeavyLeaseRival? rival,
  required bool Function()? callerGone,
  required void Function(String) say,
  required Map<String, String> env,
  required MemorySnapshot? Function() readMemory,
  required Duration poll,
  required Map<String, Duration>? typicalRuns,
}) async {
  final Stopwatch sw = Stopwatch()..start();
  final Directory dir = heavyStateDir(env)..createSync(recursive: true);
  final Map<String, Duration> typical = waitMax == null
      ? const <String, Duration>{}
      : typicalRuns ??
            heavyTypicalRuns(
              readHeavyHistory(
                dir,
                since: DateTime.now().subtract(kHeavyTypicalWindow),
              ),
            );

  _WorktreeLock? worktree;
  if (need.worktreeExclusive &&
      worktreeRoot != null &&
      heavyWorktreeLockSkipReason(env, worktreeRoot) == null) {
    worktree = await _waitWorktreeLock(
      worktreeRoot,
      label,
      sw,
      waitMax,
      say,
      rival,
      state: dir,
      runKey: runKey,
      callerGone: callerGone,
    );
  }
  try {
    // A light run neither queues nor waits behind this process's other lanes:
    // the chain is held for a lane's whole wait, so pre_push_check --parallel
    // would park its analyze behind a test lane waiting for a slot. Each
    // admission attempt is one synchronous block under the gate, so skipping
    // the chain cannot interleave two attempts.
    if (need.light) {
      return await _waitSlot(
        dir,
        need,
        label,
        sw,
        waitMax,
        say,
        worktree,
        env: env,
        readMemory: readMemory,
        poll: poll,
        rival: rival,
        runKey: runKey,
        callerGone: callerGone,
        typical: typical,
      );
    }
    final Completer<void> mine = Completer<void>();
    final Future<void> before = _admissionChain;
    _admissionChain = mine.future;
    await before;
    try {
      return await _waitSlot(
        dir,
        need,
        label,
        sw,
        waitMax,
        say,
        worktree,
        env: env,
        readMemory: readMemory,
        poll: poll,
        rival: rival,
        runKey: runKey,
        callerGone: callerGone,
        typical: typical,
      );
    } finally {
      mine.complete();
    }
  } catch (_) {
    worktree?.release();
    rethrow;
  }
}

/// Worktree lock files this process holds (lower-cased absolute paths).
final Set<String> _heldWorktrees = <String>{};

class _WorktreeLock {
  _WorktreeLock(this.file, this.key, this.inheritedUs, this.root);
  final RandomAccessFile file;
  final String key;

  /// The checkout this locks (what [kHeavyWorktreeLockEnv] passes down).
  final String root;

  /// When the queued run this one superseded while waiting for the lock had
  /// queued (its place in the queue is this run's now), else null.
  final int? inheritedUs;

  void release() {
    _heldWorktrees.remove(key);
    file.closeSync();
  }
}

Future<_WorktreeLock> _waitWorktreeLock(
  String root,
  String label,
  Stopwatch sw,
  Duration? waitMax,
  void Function(String) say,
  HeavyLeaseRival? rival, {
  required Directory state,
  String? runKey,
  bool Function()? callerGone,
}) async {
  final Directory d = Directory('$root/.codex-test/heavy')
    ..createSync(recursive: true);
  final File info = File('${d.path}/worktree.json');
  final File lockFile = File('${d.path}/worktree.lock');
  final String key = lockFile.absolute.path.toLowerCase();
  bool told = false;
  int? inheritedUs;
  while (true) {
    if (rival != null && rival.tookIt) throw const HeavyLeaseWithdrawn();
    if (callerGone != null && callerGone()) throw const HeavyLeaseCallerGone();
    // Held by this very process (another lane): do not even open the file --
    // POSIX would grant the lock again, and closing the probe would drop it.
    final RandomAccessFile? f = _heldWorktrees.contains(key)
        ? null
        : _tryLock(lockFile);
    if (f != null) {
      _heldWorktrees.add(key);
      info.writeAsStringSync(
        jsonEncode(<String, Object>{
          'pid': pid,
          'label': label,
          'startedAt': DateTime.now().millisecondsSinceEpoch,
          if (runKey != null) 'runKey': runKey,
        }),
      );
      return _WorktreeLock(f, key, inheritedUs, root);
    }
    // The holder is this same run, still queued (a re-launched script): it
    // is told to leave and this one takes its place once the lock is free.
    if (runKey != null) {
      inheritedUs ??= _supersedeWorktreeHolder(state, info, runKey, say);
    }
    if (!told) {
      say(
        'heavy: this worktree already has a test/build running '
        '(${_worktreeHolderText(info)}); waiting for it',
      );
      told = true;
    }
    if (waitMax != null && sw.elapsed > waitMax) {
      throw HeavyLeaseTimeout(
        'heavy: $label gives up: worktree still busy after '
        '${sw.elapsed.inMinutes} min (${_worktreeHolderText(info)})',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

/// Marks the queued run that holds a worktree lock ([info] is its
/// worktree.json) superseded when it is the run [runKey]; returns when it
/// queued, or null when the holder is another run or already has its slot.
int? _supersedeWorktreeHolder(
  Directory state,
  File info,
  String runKey,
  void Function(String) say,
) {
  final Object? j;
  try {
    j = jsonDecode(info.readAsStringSync());
  } on Object {
    return null;
  }
  if (j is! Map || j['runKey'] != runKey) return null;
  final Object? holder = j['pid'];
  if (holder is! int) return null;
  return _underGate(state, () {
    for (final HeavyQueued q in readHeavyQueue(state)) {
      if (q.pid != holder || q.runKey != runKey) continue;
      _markSuperseded(state, q.name);
      say(_takingPlaceOf(q));
      return q.enqueuedUs;
    }
    return null;
  });
}

String _takingPlaceOf(HeavyQueued q) =>
    'heavy: the same command is already queued from this directory '
    '(pid ${q.pid}); taking its place in the queue, that run leaves';

/// Runs [body] under the machine-wide admission gate. [body] must not await:
/// the gate is one synchronous block per process (see [_admissionChain]).
T _underGate<T>(Directory state, T Function() body) {
  final RandomAccessFile gate = File(
    '${state.path}/admission.lock',
  ).openSync(mode: FileMode.append);
  try {
    gate.lockSync(FileLock.blockingExclusive);
    return body();
  } finally {
    gate.closeSync();
  }
}

/// worktree.json for a message: without the run key (the whole command).
String _worktreeHolderText(File info) {
  final String text = _readText(info);
  try {
    final Object? j = jsonDecode(text);
    if (j is Map) {
      return jsonEncode(Map<Object?, Object?>.of(j)..remove('runKey'));
    }
  } on FormatException {
    // Being written, or empty: shown as it is.
  }
  return text;
}

String _readText(File f) {
  try {
    return f.readAsStringSync();
  } on FileSystemException {
    return '?';
  }
}

/// The slot indexes to probe: this process's own `0..slots-1` plus every
/// `slot-<n>.lock` already in [dir]. A session started with a larger
/// `FUSHI_HEAVY_SLOTS` holds slots past this process's count; they are not
/// ours to take, but their runs count against the memory budget all the same.
List<int> _slotIndexes(Directory dir, int slots) {
  final Set<int> out = <int>{for (int i = 0; i < slots; i++) i};
  final RegExp name = RegExp(r'^slot-(\d+)\.lock$');
  try {
    for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
      final RegExpMatch? m = name.firstMatch(
        e.path.replaceAll(r'\', '/').split('/').last,
      );
      if (m != null) out.add(int.parse(m.group(1)!));
    }
  } on FileSystemException {
    // No directory yet: nobody holds anything past our own range.
  }
  return out.toList()..sort();
}

/// The holders of the slots other processes (or other lanes of this one)
/// hold right now, including slots past [slots] that a session with a
/// larger slot count took (a free slot's stale info file is ignored: the
/// lock, not the file, is the truth).
List<HeavyHolder> readHeavyHolders(Directory dir, int slots) {
  final List<HeavyHolder> out = <HeavyHolder>[];
  for (final int i in _slotIndexes(dir, slots)) {
    if (_heldInProcess.contains(i)) {
      final HeavyHolder? h = _holderInfo(dir, i);
      if (h != null) out.add(h);
      continue;
    }
    final RandomAccessFile? probe = _tryLock(File('${dir.path}/slot-$i.lock'));
    if (probe != null) {
      probe.closeSync();
      continue;
    }
    final HeavyHolder? h = _holderInfo(dir, i);
    out.add(
      h ?? HeavyHolder(slot: i, pid: 0, startedAtMs: 0, label: '?', cwd: ''),
    );
  }
  return out;
}

HeavyHolder? _holderInfo(Directory dir, int slot) {
  try {
    return HeavyHolder.fromJson(
      slot,
      jsonDecode(File('${dir.path}/slot-$slot.json').readAsStringSync()),
    );
  } on Object {
    return null;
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

Future<HeavyLease> _waitSlot(
  Directory dir,
  HeavyNeed need,
  String label,
  Stopwatch sw,
  Duration? waitMax,
  void Function(String) say,
  _WorktreeLock? worktree, {
  required Map<String, String> env,
  required MemorySnapshot? Function() readMemory,
  required Duration poll,
  HeavyLeaseRival? rival,
  String? runKey,
  bool Function()? callerGone,
  Map<String, Duration> typical = const <String, Duration>{},
}) async {
  String? lastReason;
  _Ticket? ticket;
  late _AdmissionView view;
  try {
    while (true) {
      // Taken elsewhere: the ticket goes in the finally below, so --status
      // no longer lists the run as waiting here.
      if (rival != null && rival.tookIt) throw const HeavyLeaseWithdrawn();
      // Nobody waits for it any more: it leaves before it could take a slot.
      if (callerGone != null && callerGone()) {
        throw const HeavyLeaseCallerGone();
      }
      // One admission at a time across the machine: two waiters must not both
      // read the same slot as free and race over its holder info, and a
      // ticket is created, locked and swept only under this gate.
      final RandomAccessFile gate = File(
        '${dir.path}/admission.lock',
      ).openSync(mode: FileMode.append);
      String reason;
      try {
        gate.lockSync(FileLock.blockingExclusive);
        // A light run (analyze) does not queue: it never takes a regular
        // slot, so a slot waiter at the head has nothing to wait on it for.
        if (!need.light) {
          ticket ??= _queueUp(dir, need, label, runKey, worktree, say);
          final int? by = _supersededBy(dir, ticket.name);
          if (by != null) throw HeavyLeaseSuperseded(by);
        }
        final (HeavyLease? lease, String blocker, _AdmissionView seen) = _admit(
          dir,
          need,
          ticket,
          label,
          sw,
          say,
          worktree,
          env: env,
          readMemory: readMemory,
          rival: rival,
        );
        if (lease != null) return lease;
        reason = blocker;
        view = seen;
      } finally {
        gate.closeSync();
      }
      if (reason != lastReason) {
        say('heavy: waiting before $label -- $reason');
        lastReason = reason;
      }
      if (waitMax != null && sw.elapsed > waitMax) {
        throw HeavyLeaseTimeout(
          'heavy: $label not admitted after '
          '${sw.elapsed.inMinutes} min -- $reason. Not running it anyway.',
        );
      }
      // Only this machine's queue is predicted: with a rival out, another
      // machine may take the run any minute, so the wait here says nothing
      // about whether it runs within the limit. The prediction works on the
      // very view admission just refused on (HBK-AUDIT-224), not on a
      // second reading of the queue and the memory.
      if (waitMax != null &&
          ticket != null &&
          rival == null &&
          typical.isNotEmpty) {
        final String? hopeless = _hopelessWait(
          view,
          ticket.name,
          label,
          sw.elapsed,
          waitMax,
          typical,
        );
        if (hopeless != null) throw HeavyLeaseTimeout(hopeless);
      }
      await Future<void>.delayed(poll);
    }
  } finally {
    ticket?.release();
  }
}

/// What one admission attempt saw under the gate: the regular [slots], the
/// memory [budgetMb] (null: none), every slot holder (light ones included)
/// and the queue (empty for a light run, which has no ticket).
typedef _AdmissionView = ({
  int slots,
  int? budgetMb,
  List<HeavyHolder> holders,
  List<HeavyQueued> queue,
});

/// Why the queued run holding ticket [name] gives up now: the slots' holders
/// and the waiters ahead of it in [view], at their kinds' [typical] runs,
/// will not let it in before [waitMax] (heavy_wait_estimate.dart
/// heavyQueuedWait); null while they may.
String? _hopelessWait(
  _AdmissionView view,
  String name,
  String label,
  Duration elapsed,
  Duration waitMax,
  Map<String, Duration> typical,
) {
  final int at = view.queue.indexWhere((HeavyQueued q) => q.name == name);
  if (at < 0) return null;
  final Duration wait = heavyQueuedWait(
    slots: view.slots,
    budgetMb: view.budgetMb,
    holders: view.holders,
    ahead: <HeavyWaiterAhead>[
      for (final HeavyQueued q in view.queue.take(at))
        (bookedMb: q.bookedMb, kind: q.kind),
    ],
    typical: typical,
    nowMs: DateTime.now().millisecondsSinceEpoch,
  );
  if (elapsed + wait <= waitMax) return null;
  final int busy = view.holders
      .where((HeavyHolder h) => h.slot < view.slots)
      .length;
  return 'heavy: $label gives up now: predicted to wait about '
      '${(wait.inSeconds / 60).ceil()} more min for a slot '
      '($busy/${view.slots} slots busy, $at run(s) ahead; typical run '
      'times from heavy.dart --stats), over the ${waitMax.inMinutes} min '
      'limit. Not running it.';
}

/// Under the admission gate: this run's ticket. A queued run of the same
/// [runKey] is marked superseded and its place taken (the oldest one's, or
/// the one already taken over while waiting for the worktree lock).
_Ticket _queueUp(
  Directory dir,
  HeavyNeed need,
  String label,
  String? runKey,
  _WorktreeLock? worktree,
  void Function(String) say,
) {
  int? enqueuedUs = worktree?.inheritedUs;
  if (runKey != null) {
    for (final HeavyQueued q in readHeavyQueue(dir)) {
      if (q.runKey != runKey) continue;
      _markSuperseded(dir, q.name);
      say(_takingPlaceOf(q));
      if (enqueuedUs == null || q.enqueuedUs < enqueuedUs) {
        enqueuedUs = q.enqueuedUs;
      }
    }
  }
  return _Ticket.take(
    dir,
    label,
    bookedMb: need.bookedMb,
    kind: need.kind.name,
    runKey: runKey,
    enqueuedUs: enqueuedUs,
  );
}

/// Under the admission gate: the slot lease for [ticket] if a slot is free,
/// [need]'s booking fits the budget and the ticket heads the queue or may go
/// ahead of the earlier ones (heavy_budget.dart heavyMayGoAhead), else null
/// and why not, with what it saw ([_AdmissionView]). A light [need] has no
/// ticket and picks among the light slots.
(HeavyLease?, String, _AdmissionView) _admit(
  Directory dir,
  HeavyNeed need,
  _Ticket? ticket,
  String label,
  Stopwatch sw,
  void Function(String) say,
  _WorktreeLock? worktree, {
  required Map<String, String> env,
  required MemorySnapshot? Function() readMemory,
  HeavyLeaseRival? rival,
}) {
  final MemorySnapshot? memory = readMemory();
  final int slots = heavySlotCount(memory, env);
  final List<HeavyHolder> holders = readHeavyHolders(dir, slots);
  final int? budget = heavyBudgetMb(memory, env);
  final List<HeavyQueued> queue = ticket == null
      ? const <HeavyQueued>[]
      : readHeavyQueue(dir);
  final _AdmissionView view = (
    slots: slots,
    budgetMb: budget,
    holders: holders,
    queue: queue,
  );
  int passed = 0;
  if (ticket != null) {
    final int ahead = queue.indexWhere(
      (HeavyQueued q) => q.name == ticket.name,
    );
    if (ahead > 0) {
      final bool goAhead = heavyMayGoAhead(
        needMb: need.bookedMb,
        earlier: <HeavyEarlier>[
          for (final HeavyQueued q in queue.take(ahead))
            (bookedMb: q.bookedMb, enqueuedUs: q.enqueuedUs),
        ],
        holders: holders,
        budgetMb: budget,
      );
      if (!goAhead) {
        return (
          null,
          'queued behind $ahead earlier run(s): '
              '${queue.take(ahead).map((HeavyQueued q) => q.label).join(', ')}',
          view,
        );
      }
      passed = ahead;
    }
  }
  final Set<int> busy = holders.map((HeavyHolder h) => h.slot).toSet();
  final List<int> candidates = need.light
      ? <int>[for (int i = 0; i < kLightSlotCount; i++) kLightSlotBase + i]
      : <int>[for (int i = 0; i < slots; i++) i];
  // Holders past our own range book memory below but are no slot of ours:
  // "full" means every candidate is taken.
  if (!candidates.any((int i) => !busy.contains(i))) {
    final Iterable<HeavyHolder> rivals = holders.where(
      (HeavyHolder h) => candidates.contains(h.slot),
    );
    return (
      null,
      'all ${candidates.length} ${need.light ? 'light ' : ''}slots busy: '
          '${rivals.map((HeavyHolder h) => '${h.label} (pid ${h.pid})').join(', ')}',
      view,
    );
  }
  final String? overBudget = budget == null
      ? null
      : heavyBudgetBlocker(
          needMb: need.bookedMb,
          heldCapsMb: <int>[for (final HeavyHolder h in holders) h.bookedMb],
          budgetMb: budget,
        );
  if (overBudget != null) {
    return (
      null,
      '$overBudget: '
          '${holders.map((HeavyHolder h) => '${h.label} (pid ${h.pid}, ${h.bookedMb} MB)').join(', ')}',
      view,
    );
  }
  for (final int i in candidates) {
    if (busy.contains(i) || _heldInProcess.contains(i)) continue;
    final RandomAccessFile? lock = _tryLock(File('${dir.path}/slot-$i.lock'));
    if (lock == null) continue;
    // The rival may have taken the run since the last look: then this slot
    // is not used (the caller follows the run there instead).
    if (rival != null && !rival.claimHere()) {
      lock.closeSync();
      throw const HeavyLeaseWithdrawn();
    }
    _heldInProcess.add(i);
    final File info = File('${dir.path}/slot-$i.json');
    try {
      info.writeAsStringSync(
        jsonEncode(
          HeavyHolder(
            slot: i,
            pid: pid,
            startedAtMs: DateTime.now().millisecondsSinceEpoch,
            label: label,
            cwd: Directory.current.path,
            capMb: need.bookedMb,
            kind: need.kind.name,
          ).toJson(),
        ),
      );
    } on FileSystemException {
      // Diagnostics only, but do not keep a slot nobody will release.
      _heldInProcess.remove(i);
      lock.closeSync();
      rethrow;
    }
    if (passed > 0) {
      say(
        'heavy: $label goes ahead of $passed earlier run(s) that do not fit '
        'the memory budget yet (their place in the queue is kept)',
      );
    }
    if (sw.elapsed.inSeconds >= 5) {
      say('heavy: $label admitted to slot $i after ${sw.elapsed.inSeconds} s');
    }
    final HeavyLease lease = HeavyLease._(
      slot: i,
      skipReason: null,
      waited: sw.elapsed,
      slotLock: lock,
      worktreeLock: worktree,
      slotInfo: info,
    );
    return (lease, '', view);
  }
  return (null, 'slots changed while probing', view);
}

/// Ticket names this process holds (see [_heldInProcess] for why a process
/// must never probe its own lock).
final Set<String> _heldTickets = <String>{};
int _ticketSeq = 0;

/// A waiter's place in the machine-wide queue: `queue/<enqueued us>-<pid>-<n>`
/// (`.ticket` holds the lock, `.json` the label, booking and run key for
/// --status and the other waiters, `.superseded` the pid that took its
/// place). Names sort in arrival order; a run that supersedes a queued one
/// is named with that one's time.
class _Ticket {
  _Ticket._(this.dir, this.name, this.lock);
  final Directory dir;
  final String name;
  final RandomAccessFile lock;

  static _Ticket take(
    Directory state,
    String label, {
    required int bookedMb,
    String? kind,
    String? runKey,
    int? enqueuedUs,
  }) {
    final Directory dir = Directory('${state.path}/queue')
      ..createSync(recursive: true);
    final String us = '${enqueuedUs ?? DateTime.now().microsecondsSinceEpoch}'
        .padLeft(20, '0');
    final String name = '$us-$pid-${_ticketSeq++}';
    final RandomAccessFile? lock = _tryLock(File('${dir.path}/$name.ticket'));
    if (lock == null) {
      throw StateError('heavy: fresh queue ticket $name is already locked');
    }
    _heldTickets.add(name);
    File('${dir.path}/$name.json').writeAsStringSync(
      jsonEncode(<String, Object>{
        'pid': pid,
        'label': label,
        'bookedMb': bookedMb,
        if (kind != null) 'kind': kind,
        if (runKey != null) 'runKey': runKey,
      }),
    );
    return _Ticket._(dir, name, lock);
  }

  void release() {
    _heldTickets.remove(name);
    lock.closeSync();
    _deleteTicketFiles(dir, name);
  }
}

void _deleteTicketFiles(Directory dir, String name) {
  for (final String ext in <String>['ticket', 'json', 'superseded']) {
    try {
      File('${dir.path}/$name.$ext').deleteSync();
    } on FileSystemException {
      // Already gone, or (Windows) still closing: the next sweep retries.
    }
  }
}

/// Under the admission gate: tells the live waiter holding ticket [name]
/// that this process has its place in the queue.
void _markSuperseded(Directory state, String name) {
  File('${state.path}/queue/$name.superseded').writeAsStringSync('$pid');
}

/// The pid that superseded the ticket [name], or null when nobody did.
int? _supersededBy(Directory state, String name) {
  final File f = File('${state.path}/queue/$name.superseded');
  if (!f.existsSync()) return null;
  try {
    return int.tryParse(f.readAsStringSync().trim()) ?? 0;
  } on FileSystemException {
    return 0;
  }
}

/// One live waiter in the queue.
class HeavyQueued {
  const HeavyQueued({
    required this.name,
    required this.pid,
    required this.label,
    this.bookedMb,
    this.runKey,
    this.kind,
  });
  final String name;
  final int pid;
  final String label;

  /// The [HeavyKind] name of the run; null when an older tool queued it.
  final String? kind;

  /// What the run books; null when an older checkout's tool queued it.
  final int? bookedMb;

  /// heavy_budget.dart heavyRunKey of the run, when its caller gave one.
  final String? runKey;

  /// When the run queued (the ticket name's leading microseconds).
  int get enqueuedUs => int.tryParse(name.split('-').first) ?? 0;
}

/// The live queue, oldest first. Tickets whose lock nobody holds belong to
/// dead waiters: skipped, and deleted when [sweep] is set. Sweep only under
/// the admission gate -- outside it a ticket created but not yet locked would
/// look dead and be deleted under its owner (--status reads without sweeping).
List<HeavyQueued> readHeavyQueue(Directory state, {bool sweep = true}) {
  final Directory dir = Directory('${state.path}/queue');
  if (!dir.existsSync()) return <HeavyQueued>[];
  final List<FileSystemEntity> files = dir.listSync();
  final List<String> names = <String>[
    for (final FileSystemEntity e in files)
      if (e is File && e.path.endsWith('.ticket'))
        e.uri.pathSegments.last.replaceAll('.ticket', ''),
  ]..sort();
  if (sweep) {
    // A waiter that left on its own just as it was being superseded.
    for (final FileSystemEntity e in files) {
      if (e is! File || !e.path.endsWith('.superseded')) continue;
      final String owner = e.uri.pathSegments.last.replaceAll(
        '.superseded',
        '',
      );
      if (!names.contains(owner)) _deleteTicketFiles(dir, owner);
    }
  }
  final List<HeavyQueued> out = <HeavyQueued>[];
  for (final String name in names) {
    if (!_heldTickets.contains(name)) {
      final RandomAccessFile? probe = _tryLock(
        File('${dir.path}/$name.ticket'),
      );
      if (probe != null) {
        probe.closeSync();
        if (sweep) _deleteTicketFiles(dir, name);
        continue;
      }
    }
    out.add(_queuedInfo(dir, name));
  }
  return out;
}

HeavyQueued _queuedInfo(Directory dir, String name) {
  try {
    final Object? j = jsonDecode(
      File('${dir.path}/$name.json').readAsStringSync(),
    );
    if (j is Map<String, Object?>) {
      return HeavyQueued(
        name: name,
        pid: (j['pid'] as int?) ?? 0,
        label: (j['label'] as String?) ?? '?',
        bookedMb: j['bookedMb'] is int ? j['bookedMb'] as int : null,
        runKey: j['runKey'] is String ? j['runKey'] as String : null,
        kind: j['kind'] is String ? j['kind'] as String : null,
      );
    }
  } on Object {
    // Label not written yet or unreadable: the ticket still counts.
  }
  return HeavyQueued(name: name, pid: 0, label: '?');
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

/// How often a run checks its caller while it runs here or follows a run
/// taken elsewhere (the queue checks on every poll).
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
/// kill-on-close always, the job-wide memory ceiling only with [memoryCap].
int heavyJobLimitFlags({required bool memoryCap}) =>
    _kLimitPriorityClass |
    _kLimitKillOnJobClose |
    (memoryCap ? _kLimitJobMemory : 0);

/// This process's throttling Job Object (Windows x64), joined with
/// [joinHeavyJob]; every process started afterwards is inside it.
class HeavyJob {
  HeavyJob._(this._handle, this.capMb);

  final int _handle;

  /// The tree's memory ceiling in MB; null when the job has none.
  final int? capMb;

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

  /// Peak committed memory of the whole tree so far, in MB.
  int? peakMb() {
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
/// with below-normal priority, a [capMb] memory ceiling for the whole tree
/// (none when [capMb] is null), and kill-on-close. Null where unsupported
/// (non-Windows, 32-bit, CI, or the OS refused); the run then proceeds
/// unthrottled and [log] says so.
HeavyJob? joinHeavyJob(int? capMb, {void Function(String line)? log}) {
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
    info.cast<Uint32>()[16 ~/ 4] = heavyJobLimitFlags(memoryCap: capMb != null);
    info.cast<Uint32>()[56 ~/ 4] = _kBelowNormalPriorityClass;
    if (capMb != null) info.cast<Uint64>()[120 ~/ 8] = capMb * 1024 * 1024;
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
  return _joinedJob = HeavyJob._(job, capMb);
}

/// The job this process joined ([joinHeavyJob]): what a held slot's guard
/// reads the tree's CPU time from.
HeavyJob? _joinedJob;

const int _kProcessTerminate = 0x0001;
const int _kProcessSetQuota = 0x0100;

final int Function(int, int, int) _openProcess = _kernel32
    .lookupFunction<
      IntPtr Function(Uint32, Int32, Uint32),
      int Function(int, int, int)
    >('OpenProcess');
final int Function(int) _closeHandle = _kernel32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
final int Function(int, int) _terminateJob = _kernel32
    .lookupFunction<Int32 Function(IntPtr, Uint32), int Function(int, int)>(
      'TerminateJobObject',
    );

/// One step's own Job Object, nested in the tool's ([joinHeavyJob]): a tool
/// that runs several commands one after another (tool/pre_push_check.dart)
/// gives each its kind's memory ceiling and ends whatever it left behind
/// before the next one starts.
///
/// Without it every step shared the tool's one job, sized for a test batch:
/// a full `flutter analyze` (ceiling 16 GB, peaks of 10-15 GB) ran under the
/// test ceiling of 12 GB and died on it with 0xC0000409, and the analysis
/// server it orphaned kept its memory while the next two analyzes ran --
/// three analysis servers in one 12 GB job (2026-11-28/29, twice).
class HeavyStepJob {
  HeavyStepJob._(this._handle, this.capMb);

  int _handle;

  /// The step's memory ceiling in MB.
  final int capMb;

  /// A job with a [capMb] ceiling and kill-on-close, empty until [adopt].
  /// Null wherever [joinHeavyJob] gives none (non-Windows, CI,
  /// FUSHI_HEAVY=off) or the OS refuses: the step then runs in the tool's
  /// job alone.
  static HeavyStepJob? open(int capMb) {
    if (!Platform.isWindows || sizeOf<IntPtr>() != 8) return null;
    final String? skip = heavyLeaseSkipReason(Platform.environment);
    if (skip == 'CI' || skip == 'FUSHI_HEAVY=off') return null;
    final int job = _createJob(nullptr, nullptr);
    if (job == 0) return null;
    final Pointer<Uint8> info = calloc<Uint8>(_kExtendedLimitSize);
    try {
      info.cast<Uint32>()[16 ~/ 4] = _kLimitKillOnJobClose | _kLimitJobMemory;
      info.cast<Uint64>()[120 ~/ 8] = capMb * 1024 * 1024;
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

  /// Puts the process [pid] -- and everything it starts from now on -- into
  /// this job. False when the OS refused (the process already ended, or the
  /// job is closed): it then stays in the tool's job.
  ///
  /// The caller starts the process first and adopts it next, so a child the
  /// process starts in between (cmd.exe starting the real command when the
  /// caller runs it through a shell) is in the tool's job only: outside this
  /// step's ceiling and not ended by [close]. The window is the few
  /// milliseconds between the two calls (test/tools/heavy_step_job_test.dart
  /// measures the usual case: the shell's child lands in the step's job).
  /// What slips through is still inside the tool's job ([joinHeavyJob]): its
  /// memory counts against the tool-wide ceiling and it dies with the tool.
  bool adopt(int pid) {
    if (_handle == 0) return false;
    final int process = _openProcess(
      _kProcessSetQuota | _kProcessTerminate,
      0,
      pid,
    );
    if (process == 0) return false;
    try {
      return _assignJob(_handle, process) != 0;
    } finally {
      _closeHandle(process);
    }
  }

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

  /// Ends every process still in the job and closes it; safe to call twice.
  void close() {
    if (_handle == 0) return;
    _terminateJob(_handle, 1);
    _closeHandle(_handle);
    _handle = 0;
  }
}
