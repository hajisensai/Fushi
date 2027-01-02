// SshSchedRemote: the SchedRemote (sched_remote.dart) of a dist worker
// reached over ssh, trusted (scripts sent over stdin, plain shell) or shim
// (only the verbs ~/.fushi-worker/shim allows).
//
// This machine's schedulers are the only callers. One slot's state is the
// machine's record of it (sched_remote_claims.dart), loaded when this
// scheduler claims the slot and written back while it holds the claim; in
// memory only while claimed:
//   * tenure: the run id (the shim's `^\d{8}-\d{6}-[0-9a-f]{4}$`) the slot's
//     checkout lock is held under, by every scheduler here alike. Taken once
//     (worker_slot.sh `take` / shim `lock <slot> <id> 0`, never waiting) and
//     kept across batches, jobs and schedulers until release(). A lock found
//     gone (the shim's check_owner, the trusted owner check, a watch that
//     gave it up after a stall) is taken again under the same id -- never a
//     new one while the old may still hold the far end, which would meet
//     this machine's own lock as busy -- and the slot counts as cold.
//   * have: the snapshot commits pushed to the slot during this tenure. A
//     push goes to `+<commit>:refs/dist/<tenure>` (forced: snapshots are not
//     each other's ancestors) plus `+<base>:refs/dist/base`, only for a
//     commit the slot does not have yet. Commits pushed earlier in the tenure
//     stay in the object store (unreachable objects survive gc for weeks; a
//     tenure ends after kSchedRemoteIdleRelease idle), and the tenure ref is
//     dropped by `finish` / `drop` at release.
//   * warm: the commit checked out and prepared there.
//   * running / killed: a run() is in flight (from its first line, before
//     its ssh process exists) and kill() was asked for it.
//
// Lifecycle. The node is open until close(), then closed for good. A slot's
// lock goes free -> taking -> held -> releasing -> free, every transition
// inside one body on the slot's serial queue (_serial) and under the slot's
// claim: ready claims it until yieldSlot, a prefetch or a release only for
// its own body; ready / prefetch take, release lets go. close() first marks the node closed (no queued or
// later body takes a lock any more), then queues one release per slot
// behind whatever is already there, so a take in flight is let go right
// after it lands -- whether or not heldSlots listed it.
//
// Slots are 0-based here (0 .. slots - 1); the shim and the checkout names
// count from 1 (`work`, `work-2`; `<workdir>`, `<workdir>-2`).
//
// Reuses the configuration parsing and the pure helpers of
// sched_worker_config.dart (ssh options, exit-code decoding, shim request
// checks, process collection); none of its worker classes.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../test_flow/dist_plan.dart'
    show
        DistPlatform,
        isDistItestPath,
        kDistAppPackage,
        kDistItestCapability,
        kDistPackageOption,
        kDistToolchainMissing;
import '../test_flow/heavy_budget.dart' show HeavyBudgetShare;
import '../test_flow/step_processes.dart' show StepProcesses;
import '../test_flow/hung_tests.dart' show kBatchTimedOut;
import 'sched_cloud_box.dart' show kCloudNotSentExit, kCloudSending;
import 'sched_batch_logs.dart';
import 'sched_model.dart' show schedSlotLabel;
import 'sched_exes.dart';
import 'sched_proc.dart' show collectDistProcess;
import 'sched_remote.dart';
import 'sched_remote_claims.dart';
import 'sched_worker_config.dart'
    show
        DistConfigError,
        DistMemShort,
        DistWorkerConfig,
        DistWorkerError,
        DistWorkerKind,
        DistWorkerMemory,
        distCollapseProgress,
        distGitSshProgram,
        distLastProgressLine,
        DistRemoteAbnormal,
        DistRemoteEnd,
        distRemoteNoAnswer,
        DistRemoteConnectionLost,
        DistRemoteMarked,
        DistRemoteNoExitLine,
        DistRemoteUnmarked,
        DistExitLine,
        DistExitStatus,
        DistExitTail,
        distMachineFailureLine,
        distNodeRefusalLine,
        distRemoteEnd,
        distWorkerTmpLine,
        distSshExecutable,
        distWorkerMemoryLine,
        distWorkerSaidStalled,
        kDistAliveMarker,
        kDistBaseRef,
        kDistPrepareCeiling,
        kDistPrepareStall,
        kDistPushStall,
        kDistShimBusy,
        kDistShimRefused,
        kDistSshOptions,
        kDistTakeGrace,
        kDistWorkerStalledExit,
        parseDistHello,
        distWorkerSpecs,
        readDistWorkers,
        shellQuote,
        shimCheckoutName,
        shimRequest;
import 'sched_work.dart';
import 'sched_worker_scripts.dart' show SchedWorkerFiles, SchedWorkerScripts;

/// How long a batch's stdout / stderr may stay open after its ssh exited
/// (a survivor holding the pipes) before what arrived is all there is.
const Duration kSchedOutputDrain = Duration(seconds: 10);

/// How much of a batch's stdout that is no test event is kept to read why
/// it ran no test (distNodeRefusalLine; BUG-6029).
const int _strayLimit = 64 * 1024;

/// Starts a local process of a remote step (ssh, `git push` with its ssh
/// child): StepProcesses.start; tests hand in a fake transport.
typedef SchedProcessStart =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      Map<String, String>? environment,
      String? workingDirectory,
    });

/// Ends a local process [SchedProcessStart] started, with everything it
/// started (git push's ssh): StepProcesses.end. Called to kill it, and once
/// it exited by itself, for what it left behind.
typedef SchedProcessKill = Future<void> Function(Process process);

/// develop's worker files as the daemon has them now
/// ([SchedWorkerFiles.files] empty: none yet), and why not when there are
/// none.
typedef SchedWorkerFilesFn =
    ({SchedWorkerFiles? files, String? why}) Function();

/// Where a trusted worker keeps the worker files of [version], under its
/// account's home (shell words: `"$HOME"/...`).
String schedTrustedScriptsDir(String version) =>
    '"\$HOME"/.fushi-dist/scripts/$version';

/// Where a trusted worker lists its checkouts (one file each, holding the
/// checkout's path), under its account's home: every daemon that takes a
/// slot there adds its checkout ([schedTrustedPinCommand]), whatever its
/// workdir is called, so an install by any of them sees every pin.
const String kSchedTrustedCheckouts = '.fushi-dist/checkouts';

/// What a trusted take runs in the checkout once the lock is its own: pins
/// [version] -- the worker files the slot's steps run until it is taken
/// again -- in the lock (`.git/fushi-dist/lock/scripts`) and lists the
/// checkout in [kSchedTrustedCheckouts]. The pin lives inside the lock
/// directory, so it goes with the lock: a drop, a stale lock taken over,
/// a lock found gone. Never fails the take (a pin it could not write only
/// leaves that version to the age rule).
String schedTrustedPinCommand(String version) =>
    '{ mkdir -p "\$HOME"/$kSchedTrustedCheckouts && '
    r'c=$(pwd -P) && '
    r'''printf '%s\n' "$c" > "$HOME"/'''
    '$kSchedTrustedCheckouts/'
    r'"$(printf %s "$c" | cksum | cut -d" " -f1)" && '
    "printf '%s\\n' $version > .git/fushi-dist/lock/scripts || true; }";

/// The shell script that installs [files] on a trusted worker under
/// [schedTrustedScriptsDir] (heredocs: the files travel as the script's own
/// text, nothing is read from a checkout) and keeps the newest 5 versions,
/// and every older one a slot still runs: one pinned in the lock of a
/// checkout listed in [kSchedTrustedCheckouts] ([schedTrustedPinCommand]),
/// by this daemon or any other on the machine -- a step of a tenure must
/// find the files its take pinned (2026-12-02, review of #4821).
///
/// Every run writes the files into a temp directory first. Then: nothing
/// there yet -> it is renamed into place in one rename(2) (perl: `mv` onto
/// a directory that appeared meanwhile would move it inside it); a
/// directory already there is kept only when it holds exactly these files
/// (`diff -r`), else it is put aside and replaced. Two installs of one
/// version at once leave one directory, and whatever ends up there is
/// checked against the files, not taken for them because it exists
/// (2026-12-02, review of #4821).
String schedTrustedInstallScript(SchedWorkerFiles files) {
  final String dir = schedTrustedScriptsDir(files.version);
  String end = 'FUSHI_WORKER_FILE_END';
  while (files.files.values.any(
    (List<int> b) => utf8.decode(b, allowMalformed: true).contains(end),
  )) {
    end = '${end}_';
  }
  final StringBuffer b = StringBuffer()
    ..writeln('set -e')
    ..writeln('d=$dir')
    ..writeln('mkdir -p "\$HOME"/.fushi-dist/scripts')
    ..writeln(r't=$(mktemp -d "$HOME"/.fushi-dist/scripts/.new.XXXXXX)')
    ..writeln("trap 'rm -rf \"\$t\"' EXIT");
  final List<String> names = files.files.keys.toList()..sort();
  for (final String name in names) {
    if (!RegExp(r'^(shim|[a-z][a-z_]*\.(sh|txt))$').hasMatch(name)) {
      throw ArgumentError.value(name, 'files', 'not a worker file name');
    }
    String text = utf8.decode(files.files[name]!);
    if (!text.endsWith('\n')) text = '$text\n';
    b
      ..writeln('cat > "\$t/$name" <<\'$end\'')
      ..write(text)
      ..writeln(end);
  }
  b
    ..writeln(r'same() { diff -r "$t" "$d" > /dev/null 2>&1; }')
    ..writeln(
      r"put() { perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' "
      r'"$1" "$2"; }',
    )
    ..writeln(r'if [ -d "$d" ] && ! same; then')
    ..writeln(r'  put "$d" "$d.bad.$$" && rm -rf "$d.bad.$$"')
    ..writeln(r'fi')
    ..writeln(r'if [ ! -d "$d" ] && put "$t" "$d"; then :')
    ..writeln(
      r'elif ! same; then echo "error: $d does not hold the files of its '
      r'version" >&2; exit 1; fi',
    )
    ..writeln("pinned=' '")
    ..writeln('for f in "\$HOME"/$kSchedTrustedCheckouts/*; do')
    ..writeln(r'  [ -f "$f" ] || continue')
    ..writeln(
      r'  v=$(cat "$(cat "$f")/.git/fushi-dist/lock/scripts" 2>/dev/null) '
      r'|| continue',
    )
    ..writeln(r'  pinned="$pinned$v "')
    ..writeln('done')
    ..writeln(
      r'ls -1dt "$HOME"/.fushi-dist/scripts/*/ 2>/dev/null | '
      r'tail -n +6 | while IFS= read -r o; do',
    )
    ..writeln(r'  case "$pinned" in *" $(basename "$o") "*) continue ;; esac')
    ..writeln(r'  rm -rf "$o"')
    ..writeln('done')
    ..writeln('exit 0');
  return b.toString();
}

/// The most a probe may take (connection included).
const Duration kSchedProbeCeiling = Duration(seconds: 20);

/// A worker's `update` (a shallow fetch of develop's trees and a few files,
/// worker_shim.sh do_update) gets this long.
const Duration kSchedScriptsUpdateCeiling = Duration(minutes: 5);

/// The most a probe that also asks for the host executables may take (it
/// starts a headless Chrome, given 20 s by worker_slot.sh).
const Duration kSchedExeProbeCeiling = Duration(seconds: 50);

/// The most a short exchange (kill, finish / drop) may take.
const Duration kSchedControlCeiling = Duration(seconds: 60);

/// A held lock not confirmed for this long is taken again (by its own
/// tenure, which only refreshes it) before the slot's next batch: the worker
/// takes a lock over after 15 minutes without a heartbeat
/// (worker_slot.sh LOCK_STALE_MIN), and between batches nothing gives one.
const Duration kSchedLockRefresh = Duration(minutes: 8);

/// MIN_FREE_DISK_GB when the worker does not say (worker_shim.sh's default).
const int kSchedDefaultMinFreeDiskGb = 20;

/// What the shim's check_owner (and the trusted owner check here) says when
/// the slot's lock is not there.
const String kSchedLockLostMarker = 'slot is not locked';

/// What worker_slot.sh says when it refused a take because what was left
/// on the checkout could not be ended ([SchedRemoteFailureKind.leftovers]).
const String kSchedNotEndedMarker = 'what is left there was not ended';

/// The remote nodes of the workers config at [configPath]
/// (workers.local.json): every worker except `kind: local`, one node per
/// worker (its `slots` become the node's slots). Throws FormatException with
/// the reason when the file is missing or invalid.
///
/// [slotScript] is worker_slot.sh (sent over stdin to trusted machines to
/// take and release a slot's lock). It is the daemon's copy, loaded once at
/// start (sched_launch.dart SchedResources), never read from a checkout:
/// the daemon runs outside every checkout, and the lock protocol belongs to
/// the daemon (its owner check is Dart code here), not to a job's snapshot.
///
/// [workerFiles] gives develop's worker files as the daemon last read them
/// (sched_worker_scripts.dart), which a trusted worker gets installed and
/// runs; required, so no trusted node can run without them by omission.
///
/// [claims] is this machine's record of who uses which remote slot
/// (sched_remote_claims.dart), shared by every scheduler here.
///
/// [batchLogs] keeps each batch's ssh log and streams when it does not end
/// clean (sched_batch_logs.dart).
List<SchedRemoteEntry> createSchedRemotes(
  String configPath, {
  required String slotScript,
  required SchedWorkerFilesFn workerFiles,
  required SchedRemoteClaims claims,
  SchedBatchLogs? batchLogs,
  SchedProcessStart? start,
  SchedProcessKill? killTree,
}) {
  final File file = File(configPath);
  if (!file.isAbsolute) {
    throw FormatException('workers config path is not absolute: $configPath');
  }
  if (!file.existsSync()) {
    throw FormatException('no workers config at $configPath');
  }
  final List<DistWorkerConfig> configs;
  final Map<String, String> specs;
  try {
    final String text = file.readAsStringSync();
    configs = readDistWorkers(text);
    specs = distWorkerSpecs(text);
  } on DistConfigError catch (e) {
    throw FormatException('$configPath: ${e.message}');
  } on FormatException catch (e) {
    throw FormatException('$configPath: ${e.message}');
  }
  return <SchedRemoteEntry>[
    for (final DistWorkerConfig c in configs)
      if (c.kind != DistWorkerKind.local)
        SchedRemoteEntry(
          name: c.name,
          spec: specs[c.name]!,
          make: () => SshSchedRemote(
            c,
            slotScript: slotScript,
            workerFiles: workerFiles,
            claims: claims,
            batchLogs: batchLogs,
            start: start,
            killTree: killTree,
          ),
        ),
  ];
}

/// Where slot [index] (0-based) of [config] is on its worker: the shim's
/// checkout name (`work`, `work-2`), or a trusted worker's checkout
/// relative to the remote home (`<workdir>`, `<workdir>-2`). What `git
/// push` addresses, and what the machine's record of the slot is keyed by
/// (sched_remote_claims.dart).
String schedRemoteCheckout(DistWorkerConfig config, int index) =>
    config.kind == DistWorkerKind.sshShim
    ? shimCheckoutName(index + 1)
    : index == 0
    ? config.workdir
    : '${config.workdir}-${index + 1}';

/// A fresh tenure id in the shim's run id format.
String schedTenureId([DateTime? now, Random? random]) {
  final DateTime n = now ?? DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final String tail = (random ?? Random())
      .nextInt(0x10000)
      .toRadixString(16)
      .padLeft(4, '0');
  return '${n.year}${two(n.month)}${two(n.day)}-'
      '${two(n.hour)}${two(n.minute)}${two(n.second)}-$tail';
}

/// The lock is gone (or someone else's): take it again, and the slot is
/// cold.
class _LockLost implements Exception {
  const _LockLost(this.message);
  final String message;
}

/// Told to stop before or while it was at it ([_Work.stopped]).
class _Stopped implements Exception {
  const _Stopped();
}

/// A ready() or a prefetch on a slot.
class _Work {
  _Work({this.push});

  /// A prefetch: the commit it pushes. Null: a ready().
  final String? push;

  bool stopped = false;

  /// Its step going on here now, if it is one that may be ended (a take may
  /// not: the lock it asked for would be held there under a tenure nobody
  /// here knows).
  Process? process;
}

class _Slot {
  _Slot(this.index, this.claim);

  /// 0-based.
  final int index;

  /// The machine's record of the slot and this scheduler's claim on it.
  final SchedRemoteSlotClaim claim;

  /// Claimed for the daemon's batch: from ready() until yieldSlot().
  bool inUse = false;

  /// How many batches took it beside a push ([SshSchedRemote._readyBeside]).
  int besides = 0;

  /// The run id this machine's lock on the slot goes under; kept when the
  /// lock is lost (taken again under it), forgotten by a release.
  String? tenure;

  /// The lock is held under [tenure].
  bool held = false;

  /// Why the last remote step's far end is not known to have ended
  /// ([SchedRemoteSlotRecord.unsettled]): the next take reclaims, ending
  /// what may still run there before anything else is sent.
  String? unsettled;

  /// [held] with consent to hand it over between batches (worker_slot.sh
  /// `take ... handover`): another machine may have it once nobody worked
  /// on the checkout for a while, so every shim step goes as `as <tenure>`
  /// and is refused there unless the lock is still [tenure]'s (trusted
  /// steps check the owner themselves, [SshSchedRemote._ownerCheck]).
  bool handover = false;
  DateTime? confirmed;
  final Set<String> have = <String>{};
  String? warm;

  /// The snapshot of another repository it was last given ([kSchedGuestRefs]).
  String? guest;
  Process? process;

  /// A run() is in flight on the slot: set on its first (synchronous) line,
  /// before the ssh process exists, cleared when it returns.
  bool running = false;

  /// kill() was asked for the run in flight.
  bool killed = false;

  /// The kill of the run in flight (kill(), or the run's own timeout /
  /// stall): completes with whether the far end confirmed it. One per run.
  Future<bool>? killing;

  /// What the slot's queue ([tail]) is at.
  _Work? work;

  /// The daemon's ready(), queued or going on.
  _Work? readying;

  /// ready() calls in the queue: a prefetch lets them go first.
  int readiesQueued = 0;

  /// Serializes ready / prefetch / release on this slot.
  Future<void> tail = Future<void>.value();

  /// The version of develop's worker files this slot's steps run (trusted
  /// workers): pinned by the take, so every step of a tenure runs the same
  /// set even when the daemon reads a newer one meanwhile.
  String? scripts;

  /// When a scheduler of this machine last let the slot go.
  DateTime? usedAt;

  /// Which scheduler here used it last (a batch or a push; looking at it
  /// for a release does not count): its SchedRemoteClaims.owner and token.
  String? lastUser;
  String? lastUserToken;

  /// Not trusted any more (the lock found gone, a step that stalled and
  /// was killed here only, a record its user left in use): cold and not
  /// held; the tenure stays, and the next take under it is a reclaim.
  void lost() {
    held = false;
    confirmed = null;
    have.clear();
    warm = null;
  }

  /// Released: nothing held, no tenure.
  void forget() {
    lost();
    tenure = null;
    // A new lock ends what is left there before it is handed out
    // (worker_slot.sh cmd_take), so the next take settles it too.
    unsettled = null;
    scripts = null;
    handover = false;
  }

  /// [r] as this scheduler's state. A record still marked in use was left
  /// by a scheduler that died while it used the slot: whatever it had
  /// running there may still run, so nothing of it is trusted -- the slot
  /// is cold and not held, and the take that follows reclaims it
  /// ([SshSchedRemote._take]).
  void load(SchedRemoteSlotRecord r) {
    tenure = r.tenure;
    held = r.held;
    confirmed = r.confirmedMs == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(r.confirmedMs!);
    have
      ..clear()
      ..addAll(r.have);
    warm = r.warm;
    scripts = r.scripts;
    usedAt = r.usedAtMs == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(r.usedAtMs!);
    lastUser = r.inUse ? null : r.user;
    lastUserToken = r.userToken;
    handover = r.handover;
    unsettled = r.unsettled;
    if (r.inUse) lost();
  }

  SchedRemoteSlotRecord record({required bool inUse}) => SchedRemoteSlotRecord(
    tenure: tenure,
    held: held && tenure != null,
    confirmedMs: confirmed?.millisecondsSinceEpoch,
    have: Set<String>.of(have),
    warm: warm,
    scripts: scripts,
    usedAtMs: usedAt?.millisecondsSinceEpoch,
    // While claimed: who has it now (what another scheduler here reads);
    // else who used it last.
    user: inUse ? claim.claims.owner : lastUser,
    userToken: lastUserToken,
    inUse: inUse,
    handover: handover,
    unsettled: unsettled,
  );
}

class SshSchedRemote implements SchedRemote, SchedPushes {
  SshSchedRemote(
    this.config, {
    required String slotScript,
    required SchedWorkerFilesFn workerFiles,
    required SchedRemoteClaims claims,
    SchedBatchLogs? batchLogs,
    SchedProcessStart? start,
    SchedProcessKill? killTree,
    DateTime Function()? clock,
    Duration outputDrain = kSchedOutputDrain,
    Duration pushStall = kDistPushStall,
    DistExitLine Function()? exitLine,
  }) : _slotScript = slotScript.replaceAll('\r\n', '\n'),
       _workerFiles = workerFiles,
       _batchLogs = batchLogs,
       _outputDrain = outputDrain,
       _pushStall = pushStall,
       _exitLine = exitLine ?? DistExitLine.fresh,
       _startGiven = start,
       _endGiven = killTree,
       _clock = clock ?? DateTime.now,
       _slots = <_Slot>[
         for (int i = 0; i < config.slots; i++)
           _Slot(
             i,
             claims.slot(
               node: config.name,
               host: config.host ?? '',
               checkout: schedRemoteCheckout(config, i),
             ),
           ),
       ];

  final DistWorkerConfig config;

  void Function({required bool stalled})? _onPushed;
  @override
  set onPushed(void Function({required bool stalled})? heard) =>
      _onPushed = heard;

  /// Where each batch's ssh log and streams go (sched_batch_logs.dart),
  /// kept when it does not end clean; null: none are written.
  final SchedBatchLogs? _batchLogs;

  /// [kSchedOutputDrain]; tests shorten it.
  final Duration _outputDrain;

  /// [kDistPushStall]; tests shorten it.
  final Duration _pushStall;

  /// A new exit line for each step sent to a trusted worker (a fresh nonce,
  /// [DistExitLine.fresh]); tests fix it.
  final DistExitLine Function() _exitLine;

  /// worker_slot.sh with LF line ends (see [createSchedRemotes]).
  final String _slotScript;

  /// develop's worker files for a trusted worker ([createSchedRemotes]).
  final SchedWorkerFilesFn _workerFiles;

  /// The version of them installed on this trusted worker by this object,
  /// whose directory its steps run the scripts from.
  String? _scriptsVersion;

  /// The local processes of this node's steps, each tied to what it starts.
  final StepProcesses _steps = StepProcesses();
  final SchedProcessStart? _startGiven;
  final SchedProcessKill? _endGiven;
  late final SchedProcessStart _start = _startGiven ?? _steps.start;
  late final SchedProcessKill _end = _endGiven ?? _steps.end;
  final DateTime Function() _clock;
  final List<_Slot> _slots;

  /// Set by [close]: no lock is taken any more.
  bool _closed = false;
  Future<void>? _closing;

  /// A shim worker: whether it takes `lock ... handover` and `as` (false
  /// once it turned the handover down as an older shim; null: not asked
  /// yet).
  bool? _shimHandover;

  /// A shim worker: whether its last hello said it takes `exit-line`.
  bool _shimExitLine = false;

  @override
  String get name => config.name;

  @override
  String get address => config.host ?? '';

  @override
  String? get ownWhy {
    if (_shim) return null;
    final ({SchedWorkerFiles? files, String? why}) have = _workerFiles();
    if (have.files != null) return null;
    return 'develop\'s worker scripts not read yet '
        '(${have.why ?? 'not checked yet'})';
  }

  @override
  DistPlatform get platform => config.platform;

  /// The configured ones only: host executables come from [probe]
  /// (sched_exes.dart).
  @override
  Set<String> get capabilities => schedConfiguredCaps(config.capabilities);

  @override
  int get slots => config.slots;

  @override
  bool get standby => config.standby;

  @override
  HeavyBudgetShare get memBudgetShare => config.memBudgetShare;

  @override
  bool get dedicatedMemory => config.dedicatedMemory;

  @override
  int? get concurrency => config.concurrency;

  @override
  bool get runsItests =>
      !_shim && config.capabilities.contains(kDistItestCapability);

  /// The machine's record: whichever scheduler here prepared it.
  @override
  String? warmCommit(int slot) {
    final _Slot s = _slot(slot);
    return s.claim.claimed ? s.warm : s.claim.read().warm;
  }

  /// The tenure [slot]'s lock is held under, null when not held (tests,
  /// status).
  String? tenureOf(int slot) {
    final _Slot s = _slot(slot);
    if (s.claim.claimed) return s.held ? s.tenure : null;
    final SchedRemoteSlotRecord r = s.claim.read();
    return r.held ? r.tenure : null;
  }

  /// The machine's record: held by whichever scheduler here took it.
  @override
  Set<int> get heldSlots => <int>{
    for (final _Slot s in _slots)
      if (s.claim.claimed ? s.held : s.claim.read().held) s.index,
  };

  @override
  Map<int, String> get inUseElsewhere => <int, String>{
    for (final _Slot s in _slots)
      if (s.claim.usedElsewhere() case final String who) s.index: who,
  };

  @override
  Future<void> close() => _closing ??= () {
    _closed = true;
    return Future.wait(<Future<void>>[
      for (final _Slot s in _slots)
        _serial(s, () => _release(s, closing: true)),
    ]).then((_) {});
  }();

  /// Whether [close] was called (tests, status).
  bool get closed => _closed;

  SchedRemoteFailure _closedFailure(_Slot s) => SchedRemoteFailure(
    SchedRemoteFailureKind.other,
    '${_label(s)}: node closed',
  );

  SchedRemoteFailure _stoppedFailure(_Slot s) => SchedRemoteFailure(
    SchedRemoteFailureKind.other,
    '${_label(s)}: stopped while it was getting ready',
  );

  bool get _shim => config.kind == DistWorkerKind.sshShim;

  _Slot _slot(int slot) {
    if (slot < 0 || slot >= _slots.length) {
      throw RangeError.range(slot, 0, _slots.length - 1, 'slot');
    }
    return _slots[slot];
  }

  // ---------------------------------------------------------------- paths

  /// Trusted: the slot's checkout, relative to the remote home.
  String _workdir(_Slot s) => schedRemoteCheckout(config, s.index);

  /// Trusted: the clone whose objects seed a fresh checkout.
  String? _seed(_Slot s) => s.index == 0 ? config.seedRepo : config.workdir;

  /// What `git push` addresses.
  String _pushPath(_Slot s) => schedRemoteCheckout(config, s.index);

  // ---------------------------------------------------------------- claim

  /// Claims [s] for this scheduler and loads the machine's record of it,
  /// or false while another scheduler here has it. Already claimed: true,
  /// nothing reloaded (this scheduler's own state is the record's).
  bool _enter(_Slot s) {
    if (s.claim.claimed) return true;
    if (!s.claim.tryClaim()) return false;
    s.load(s.claim.read());
    s.claim.write(s.record(inUse: true));
    return true;
  }

  /// Writes [s]'s state to the machine's record (only while claimed).
  void _save(_Slot s) {
    if (s.claim.claimed) s.claim.write(s.record(inUse: true));
  }

  /// Writes [s]'s state back and lets the claim go; [used]: as last used
  /// now, by this scheduler (a batch, a push), which restarts the slot's
  /// idle clock.
  void _leave(_Slot s, {bool used = true}) {
    if (!s.claim.claimed) return;
    s.inUse = false;
    if (used) {
      s
        ..usedAt = _clock()
        ..lastUser = s.claim.claims.owner
        ..lastUserToken = s.claim.claims.token;
    }
    try {
      s.claim.write(s.record(inUse: false));
    } finally {
      s.claim.unclaim();
    }
  }

  /// [s] as every message names it (sched_model.dart schedSlotLabel).
  String _label(_Slot s) => schedSlotLabel(name, s.index);

  String _inUseWhy(_Slot s) =>
      '${_label(s)}: in use by '
      '${s.claim.usedElsewhere() ?? 'another scheduler on this machine'} '
      '(the claim on record in sched_remote_claims.dart)';

  List<String> get _sshBase => <String>[
    ...kDistSshOptions,
    if (config.identity != null) ...<String>[
      '-i',
      config.identity!,
      '-o',
      'IdentitiesOnly=yes',
    ],
    config.host!,
  ];

  String get _pathPrefix => config.path.isEmpty
      ? ''
      : 'export PATH="${config.path.join(':')}:\$PATH"; ';

  String _prefix(_Slot s) =>
      '${_pathPrefix}cd "\$HOME"/${shellQuote(_workdir(s))} && ';

  /// Trusted: fails (exit 2, [kSchedLockLostMarker]) unless the checkout's
  /// lock is this tenure's, and refreshes its heartbeat when it is.
  String _ownerCheck(String tenure) =>
      'if [ "\$(cat .git/fushi-dist/lock/owner 2>/dev/null)" != $tenure ]; '
      'then echo "error: $kSchedLockLostMarker by this scheduler; '
      'call lock first" >&2; exit 2; fi; '
      'touch -c .git/fushi-dist/lock; ';

  /// A shim step on [s]: as its tenure's when the lock was taken with
  /// handover, so the shim refuses it once the lock is another run's
  /// ([kSchedLockLostMarker]).
  ///
  /// With [exitLine], the step goes as `exit-line <nonce> ...`: the shim
  /// hands the nonce to the worker scripts (BUG-5974).
  String _shimStep(
    _Slot s,
    String verb,
    List<String> args, {
    DistExitLine? exitLine,
  }) {
    final String request = shimRequest(verb, args);
    final String step = s.handover ? 'as ${s.tenure} $request' : request;
    return exitLine == null ? step : 'exit-line ${exitLine.nonce} $step';
  }

  String _envWords(Map<String, String> env) => <String>[
    for (final MapEntry<String, String> e in env.entries)
      '${e.key}=${shellQuote(e.value)}',
  ].join(' ');

  // ------------------------------------------------------------ processes

  /// One bounded remote step: ssh with [remote] ([input] on stdin, or none).
  Future<({ProcessResult result, bool stalled, bool overran})> _ssh(
    String remote, {
    String? input,
    Duration? stallAfter,
    bool onceStreaming = false,
    _Work? work,
    required Duration ceiling,
  }) => _bounded(
    distSshExecutable(),
    <String>[if (input == null) '-n', ..._sshBase, remote],
    input: input,
    stallAfter: stallAfter,
    onceStreaming: onceStreaming,
    work: work,
    ceiling: ceiling,
  );

  Future<({ProcessResult result, bool stalled, bool overran})> _bounded(
    String executable,
    List<String> args, {
    String? input,
    Map<String, String>? environment,
    String? workingDirectory,
    Duration? stallAfter,
    bool onceStreaming = false,
    _Work? work,
    required Duration ceiling,
  }) async {
    if (work != null && work.stopped) throw const _Stopped();
    final Process p = await _start(
      executable,
      args,
      environment: environment,
      workingDirectory: workingDirectory,
    );
    work?.process = p;
    try {
      await _feed(p, input);
      if (work != null && work.stopped) unawaited(_end(p));
      return await collectDistProcess(
        p,
        stallAfter: stallAfter,
        onceStreaming: onceStreaming,
        ceiling: ceiling,
        kill: () => _end(p),
        afterExit: () => _end(p),
      );
    } finally {
      work?.process = null;
    }
  }

  /// Ends [w]: it throws [_Stopped] where it is, or before its next step.
  void _stop(_Work w) {
    w.stopped = true;
    final Process? p = w.process;
    if (p != null) {
      unawaited(
        _end(p).catchError((Object _) {
          // Already gone.
        }),
      );
    }
  }

  /// Ends the push of a prefetch [s] is at, unless it is of [but].
  void _stopPush(_Slot s, {String? but}) {
    final _Work? w = s.work;
    if (w != null && w.push != null && w.push != but) _stop(w);
  }

  Future<void> _feed(Process p, String? input) async {
    try {
      if (input != null) p.stdin.write(input);
      await p.stdin.close();
    } on Object {
      // Broken pipe: the exit code says what happened.
    }
  }

  // ---------------------------------------------------------------- probe

  @override
  Future<SchedProbe> probe({bool executables = false}) async {
    // A trusted worker gets develop's worker files before it is probed, so
    // what its worker_prepare.sh lacks is known before any work is sent
    // there, not after the first prepare failed.
    String? installed;
    if (!_shim && _workerFiles().files != null) {
      try {
        installed = await _ensureScripts((_) {});
      } on SchedRemoteFailure catch (e) {
        return SchedProbe(reachable: false, why: e.message);
      }
    }
    // The host executables are asked of worker_slot.sh `exes` (behind the
    // shim: `hello <specs>`, which hands them to its installed slot.sh).
    final List<String> specs = executables
        ? schedExeProbeSpecs()
        : const <String>[];
    final String remote = _shim
        ? <String>['hello', ...specs].join(' ')
        : '$_pathPrefix'
              r'''printf 'flutter=%s\n' "$(flutter --version 2>/dev/null | sed -n 's/^Flutter \([^ ]*\).*/\1/p' | head -1)"; '''
              r'''df -Pk "$HOME" | awk 'NR == 2 { printf "free_disk_gb=%d\n", $4 / 1048576 }'; '''
              r'''if [ -r /proc/meminfo ]; then awk '/^MemTotal:/ { printf "mem_total_mb=%d\n", $2 / 1024 }' /proc/meminfo; '''
              r'''else printf 'mem_total_mb=%s\n' "$(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1048576 ))"; fi '''
              // How full its processors are (SchedProbe.loadMilli).
              r'''; n=$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 0); '''
              r'''{ cat /proc/loadavg 2>/dev/null || sysctl -n vm.loadavg 2>/dev/null | tr -d '{}'; } | awk -v n="$n" 'n > 0 { printf "load_milli=%d\n", $1 * 1000 / n }' '''
              '${installed == null ? '' : '; d=${schedTrustedScriptsDir(installed)}; '
                        r'''[ ! -f "$d/worker_prepare.sh" ] || printf 'prepare_missing=%s\n' "$(bash "$d/worker_prepare.sh" --missing 2>/dev/null < /dev/null)"; '''
                        // What its admission could grant with no fushi work
                        // on it (worker_proc.sh wp_mem_idle_mb): the
                        // node's room (schedRemoteRoomMb). Installed
                        // scripts older than it print nothing.
                        r'''[ ! -f "$d/worker_proc.sh" ] || printf 'mem_idle_mb=%s\n' "$(bash -c '. "$1" && { ! declare -F wp_mem_idle_mb > /dev/null || wp_mem_idle_mb; }' _ "$d/worker_proc.sh" 2>/dev/null < /dev/null)"'''}'
              '${specs.isEmpty ? '' : '; bash -s -- exes ${specs.map(shellQuote).join(' ')}'}';
    final ({ProcessResult result, bool stalled, bool overran}) done;
    try {
      done = await _ssh(
        remote,
        input: !_shim && specs.isNotEmpty ? _slotScript : null,
        ceiling: specs.isEmpty ? kSchedProbeCeiling : kSchedExeProbeCeiling,
      );
    } on ProcessException catch (e) {
      // ssh did not start here (no perl for its process group, no ssh):
      // this machine's failure, not the node's.
      return SchedProbe(
        reachable: false,
        localWhy: 'cannot start ${e.executable}: ${e.message}',
      );
    } on Object catch (e) {
      return SchedProbe(reachable: false, why: '$e');
    }
    final ProcessResult r = done.result;
    if (done.overran) {
      return SchedProbe(
        reachable: false,
        why:
            'no answer within '
            '${(specs.isEmpty ? kSchedProbeCeiling : kSchedExeProbeCeiling).inSeconds}s',
      );
    }
    if (r.exitCode != 0) {
      final DistRemoteEnd end = _remoteEnd(r);
      // The link lost: unreachable. Ended by a signal: it connected, the
      // probe got no answer of its own (distRemoteEnd).
      return switch (end) {
        DistRemoteConnectionLost() => SchedProbe(
          reachable: false,
          why: _tail('${r.stderr}'),
        ),
        DistRemoteAbnormal() || DistRemoteNoExitLine() => SchedProbe(
          reachable: true,
          why: 'probe: ${distRemoteNoAnswer(end)}: ${_tail('${r.stderr}')}',
        ),
        DistRemoteMarked(code: final int c) ||
        DistRemoteUnmarked(code: final int c) => SchedProbe(
          reachable: true,
          why: 'probe exit $c: ${_tail('${r.stderr}')}',
        ),
      };
    }
    final Map<String, String> hello = parseDistHello('${r.stdout}');
    // A shim that takes `exit-line <nonce> <step>`: its steps end with an
    // exit line (BUG-5974); an older one's do not.
    if (_shim) _shimExitLine = hello['exit_line'] == 'yes';
    return schedProbeOf(hello, shim: _shim);
  }

  // ---------------------------------------------------------------- ready

  Future<T> _serial<T>(_Slot s, Future<T> Function() body) {
    final Completer<void> done = Completer<void>();
    final Future<void> before = s.tail;
    s.tail = done.future;
    return before.then((_) => body()).whenComplete(done.complete);
  }

  @override
  Future<void> ready(
    int slot,
    SchedSnapshot snapshot, {
    required void Function(String line) log,
  }) {
    final _Slot s = _slot(slot);
    if (_closed) return Future<void>.error(_closedFailure(s));
    if (_readyBeside(s, snapshot)) {
      s
        ..inUse = true
        ..besides += 1;
      return Future<void>.value();
    }
    final _Work w = s.readying = _Work();
    s.readiesQueued++;
    // A batch does not wait for snapshots nothing runs of yet (BUG-6496).
    _stopPush(s, but: snapshot.commit);
    return _serial(s, () async {
      s.readiesQueued--;
      if (_closed) throw _closedFailure(s);
      if (w.stopped) throw _stoppedFailure(s);
      if (!_enter(s)) {
        throw SchedRemoteFailure(SchedRemoteFailureKind.taken, _inUseWhy(s));
      }
      s
        ..inUse = true
        ..work = w;
      try {
        await _readyLoop(s, snapshot, log);
      } on _Stopped {
        throw _stoppedFailure(s);
      } finally {
        s.work = null;
        _save(s);
      }
    }).whenComplete(() {
      if (identical(s.readying, w)) s.readying = null;
    });
  }

  /// Nothing to get ready for [snapshot] on [s], and what goes on there is the
  /// push of another one: neither waits for the other. Ending it, as a batch
  /// that has something to do there does, made every batch of a warm slot undo
  /// what was being sent for the next job (BUG-7124).
  bool _readyBeside(_Slot s, SchedSnapshot snapshot) {
    final _Work? w = s.work;
    return w != null &&
        w.push != null &&
        !w.stopped &&
        s.readiesQueued == 0 &&
        s.claim.claimed &&
        !snapshot.guest &&
        _isReady(s, snapshot.commit);
  }

  /// [s] is as the last batch of [commit] left it.
  bool _isReady(_Slot s, String commit) =>
      s.unsettled == null &&
      s.held &&
      s.warm == commit &&
      !_stale(s) &&
      (_shim || s.scripts == _workerFiles().files?.version);

  bool _stale(_Slot s) =>
      s.confirmed == null ||
      _clock().difference(s.confirmed!) > kSchedLockRefresh;

  Future<void> _readyLoop(
    _Slot s,
    SchedSnapshot snapshot,
    void Function(String line) log,
  ) async {
    for (int attempt = 0; ; attempt++) {
      try {
        await _readyOnce(s, snapshot, log);
        return;
      } on _LockLost catch (e) {
        log('${_label(s)}: lock lost (${e.message}); taking it again');
        s.lost();
        if (attempt >= 1) {
          throw SchedRemoteFailure(
            SchedRemoteFailureKind.other,
            '${_label(s)}: lock lost again right after taking it: '
            '${e.message}',
          );
        }
      }
    }
  }

  Future<void> _readyOnce(
    _Slot s,
    SchedSnapshot snapshot,
    void Function(String line) log,
  ) async {
    if (_isReady(s, snapshot.commit)) return;
    final bool stale = _stale(s);
    if (s.unsettled != null) {
      // The last step's far end may still run (BUG-5980): ended by the
      // reclaim before this batch goes, whichever scheduler here left it.
      log('${_label(s)}: ${s.unsettled}; ending what is left there first');
      await _take(s, log);
      if (_closed) throw _closedFailure(s);
    } else if (s.held && s.warm == snapshot.commit && !stale) {
      // develop's scripts changed: installed by the take below.
      await _take(s, log);
      return;
    }
    if (!s.held || (stale && s.process == null)) {
      await _take(s, log);
      // Closed while taking: close()'s release is queued right behind.
      if (_closed) throw _closedFailure(s);
    }
    if (!s.have.contains(snapshot.commit)) await _push(s, snapshot, log);
    if (snapshot.guest) {
      // worker_guest.sh checks it out, in a directory of its own.
      s.guest = snapshot.commit;
      return;
    }
    if (s.warm != snapshot.commit) await _onto(s, snapshot.commit, log);
  }

  /// Installs develop's worker files on this trusted worker when the
  /// version the daemon has is not the one installed by this object
  /// ([schedTrustedInstallScript]; a no-op on the worker when it is there
  /// already). Without any: [SchedRemoteFailure] other -- a snapshot's own
  /// scripts are never run instead.
  Future<String> _ensureScripts(void Function(String line) log) async {
    final ({SchedWorkerFiles? files, String? why}) have = _workerFiles();
    final SchedWorkerFiles? files = have.files;
    if (files == null) {
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.other,
        '$name: $ownWhy; a snapshot\'s own are never run',
      );
    }
    if (_scriptsVersion == files.version) return files.version;
    final ({ProcessResult result, bool stalled, bool overran}) done;
    try {
      done = await _ssh(
        '${_pathPrefix}bash -s',
        input: schedTrustedInstallScript(files),
        ceiling: kSchedControlCeiling,
      );
    } on Object catch (e) {
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.other,
        'installing the worker scripts on $name: $e',
      );
    }
    final ProcessResult r = done.result;
    if (done.overran || r.exitCode != 0) {
      final String where =
          'installing the worker scripts ${files.version} on $name';
      final int code = done.overran ? r.exitCode : _stepCode(r, where);
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.other,
        '$where failed (exit $code): ${_tail('${r.stderr}')}',
      );
    }
    log('$name: worker scripts ${files.version} (develop)');
    _scriptsVersion = files.version;
    return files.version;
  }

  /// The trusted worker's installed copy of worker script [script] run in
  /// the slot's checkout (cwd), as shell words. DIST_TENURE: the run the
  /// step is for -- the script checks the lock against it once it is the
  /// checkout's holder (worker_proc.sh wp_claim), since the lock may change
  /// hands between the owner check and then.
  String _trustedScript(_Slot s, String script) =>
      '${s.tenure == null ? '' : 'DIST_TENURE=${s.tenure} '}'
      'DIST_CHECKOUT="\$HOME"/${shellQuote(_workdir(s))} '
      'bash ${schedTrustedScriptsDir(s.scripts!)}/$script';

  /// Takes (or, by its own tenure, refreshes) the slot's lock, never
  /// waiting.
  ///
  /// Two kinds of take. A renewal: the lock is held and trusted, only not
  /// confirmed for a while (kSchedLockRefresh). A reclaim: the slot has
  /// this machine's tenure but is not trusted ([_Slot.lost]: a step of it
  /// stalled and only its local end was killed, the lock was found gone, a
  /// scheduler died using it) -- what ran there under that tenure may still
  /// run, and the far end, finding its own owner, would only refresh the
  /// lock. So a reclaim, once the lock is confirmed its own, ends what is
  /// left on the checkout before anything else runs there: worker_slot.sh
  /// `take ... reclaim` runs worker_kill.sh even for its own owner, a shim
  /// gets `kill <slot>`. (2026-12-04, review of #4869: the next batch under
  /// the same tenure started next to the old one's processes.)
  Future<void> _take(_Slot s, void Function(String line) log) async {
    // A trusted worker gets develop's worker files first: slot.sh ends a
    // dead holder's leftovers with the installed worker_kill.sh.
    final String? scripts = _shim ? null : await _ensureScripts(log);
    // A step whose far end was not seen to end (unsettled) is a reclaim
    // even while the lock is held: the far end, finding its own owner,
    // would only refresh it and let the next batch start beside the last.
    final bool reclaim = s.tenure != null && (!s.held || s.unsettled != null);
    final String tenure = s.tenure ?? schedTenureId();
    final String step = _shim ? 'lock' : 'take';
    final Stopwatch watch = Stopwatch()..start();
    ({ProcessResult result, bool stalled, bool overran}) done;
    // Consent to hand the lock over between batches: trusted always (this
    // daemon sends slot.sh and checks the owner at every step), a shim
    // when it knows `as`.
    bool handover = true;
    try {
      if (_shim) {
        final String slotWord = '${s.index + 1}';
        handover = _shimHandover != false;
        done = await _ssh(
          shimRequest('lock', <String>[
            slotWord,
            tenure,
            '0',
            if (handover) 'handover',
          ]),
          ceiling: kDistTakeGrace,
        );
        // A shim from before the handover knows no fourth argument: its
        // lock is held as before, and its steps go as plain verbs.
        if (handover &&
            _refused(done.result) &&
            '${done.result.stderr}'.contains('usage: lock')) {
          _shimHandover = handover = false;
          done = await _ssh(
            shimRequest('lock', <String>[slotWord, tenure, '0']),
            ceiling: kDistTakeGrace,
          );
        }
        // A shim from before the wait argument (no slot.sh) knows only two.
        if (_refused(done.result) &&
            '${done.result.stderr}'.contains('usage: lock')) {
          done = await _ssh(
            shimRequest('lock', <String>[slotWord, tenure]),
            ceiling: kDistTakeGrace,
          );
        }
      } else {
        final String workdir = shellQuote(_workdir(s));
        final String? seedRepo = _seed(s);
        final String seed = seedRepo == null
            ? ''
            : ' && { [ -s .git/objects/info/alternates ] || '
                  '[ ! -d "\$HOME"/${shellQuote(seedRepo)}/.git/objects ] || '
                  'echo "\$HOME"/${shellQuote(seedRepo)}/.git/objects '
                  '> .git/objects/info/alternates; }';
        done = await _ssh(
          '${_pathPrefix}mkdir -p "\$HOME"/$workdir && cd "\$HOME"/$workdir && '
          '{ [ -d .git ] || git init -q; }$seed && '
          // No gc inside receive-pack (kDistPushStall); worker_prepare.sh
          // runs `git gc --auto` itself.
          'git config receive.autogc false && '
          '${scripts == null ? '' : 'DIST_SCRIPTS=${schedTrustedScriptsDir(scripts)} '}'
          'bash -s -- take "\$HOME"/$workdir $tenure 0${reclaim ? ' reclaim' : ''} handover'
          '${scripts == null ? '' : ' && ${schedTrustedPinCommand(scripts)}'}',
          input: _slotScript,
          ceiling: kDistTakeGrace,
        );
      }
    } on SchedRemoteFailure {
      rethrow;
    } on Object catch (e) {
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.other,
        '$step on ${_label(s)}: $e',
      );
    }
    final ProcessResult r = done.result;
    log(
      '== $step ${s.index + 1} (exit ${r.exitCode}, '
      '${watch.elapsed.inSeconds}s)\n${r.stdout}${r.stderr}',
    );
    if (done.overran) {
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.unreachable,
        '$step on ${_label(s)} did not answer within '
        '${kDistTakeGrace.inSeconds}s',
      );
    }
    if (r.exitCode == 0) {
      if (_shim && handover) _shimHandover = true;
      // Trusted: the reclaim's kill ran in the take.
      if (reclaim && _shim) await _endLeftovers(s, log);
      // A new lock or a reclaim ended what was left (worker_slot.sh
      // cmd_take / own_lock, or the shim's kill above).
      s
        ..tenure = tenure
        ..held = true
        ..handover = handover
        ..confirmed = _clock()
        ..scripts = scripts
        ..unsettled = null;
      return;
    }
    final String tail = _tail('${r.stderr}');
    // No answer of worker_slot.sh / the shim at all (the link, a signal):
    // whatever happened to the lock is not to be trusted.
    final int code = _stepCode(
      r,
      '$step on ${_label(s)}',
      untrusted: (_) => s.lost(),
    );
    if (code == kDistShimBusy) {
      // Held under this machine's own tenure (a shim without slot.sh turns
      // its own owner away; a lock this machine lost track of, e.g. after
      // a stalled step): still ours.
      if (tail.contains('dist_test run $tenure')) {
        if (reclaim) await _endLeftovers(s, log);
        s
          ..tenure = tenure
          ..held = true
          // A shim that turns its own owner away predates the handover.
          ..handover = false
          ..confirmed = _clock()
          ..unsettled = reclaim ? null : s.unsettled;
        return;
      }
      s.lost();
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.busy,
        '${_label(s)}: $tail (not the tenure on record here for it, '
        '${s.tenure ?? 'none'}: a scheduler on another machine holds it, or '
        'one here older than generation 31, which keeps its record apart)',
      );
    }
    s.lost();
    if (code == kDistShimRefused &&
        '${r.stderr}'.contains(kSchedNotEndedMarker)) {
      // A reclaim keeps the lock (the tenure stays: the next take reclaims
      // again); a new lock was let go.
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.leftovers,
        '$step on ${_label(s)}: $tail',
      );
    }
    throw SchedRemoteFailure(
      SchedRemoteFailureKind.other,
      '$step on ${_label(s)} failed (exit ${r.exitCode}): $tail',
    );
  }

  /// A shim slot just reclaimed ([_take]): ends what is left on its
  /// checkout (shim `kill <slot>`, worker_kill.sh) before anything runs
  /// there. Not ended -> the take fails and the slot stays untrusted, so
  /// the next take reclaims again.
  Future<void> _endLeftovers(_Slot s, void Function(String line) log) async {
    final ({ProcessResult result, bool stalled, bool overran}) done;
    try {
      done = await _ssh(
        shimRequest('kill', <String>['${s.index + 1}']),
        ceiling: kSchedControlCeiling,
      );
    } on Object catch (e) {
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.other,
        'reclaiming ${_label(s)}: kill: $e',
      );
    }
    final ProcessResult r = done.result;
    log(
      '== kill ${s.index + 1} (reclaim, exit ${r.exitCode})\n'
      '${r.stdout}${r.stderr}',
    );
    if (done.overran) {
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.unreachable,
        'reclaiming ${_label(s)}: kill did not answer: '
        '${_tail('${r.stderr}')}',
      );
    }
    if (r.exitCode != 0) {
      final int code = _stepCode(r, 'reclaiming ${_label(s)}: kill');
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.leftovers,
        'reclaiming ${_label(s)}: kill failed (exit $code): '
        '${_tail('${r.stderr}')}',
      );
    }
  }

  /// Pushes [snapshot] to the slot's tenure ref (forced) and the base ref.
  Future<void> _push(
    _Slot s,
    SchedSnapshot snapshot,
    void Function(String line) log,
  ) async {
    final String tenure = s.tenure!;
    final String sshCommand = <String>[
      distGitSshProgram(),
      for (final String a in _sshBase.sublist(0, _sshBase.length - 1))
        shellQuote(a),
    ].join(' ');
    final Stopwatch watch = Stopwatch()..start();
    final ({ProcessResult result, bool stalled, bool overran}) done;
    try {
      done = await _bounded(
        'git',
        <String>[
          'push',
          // Progress on stderr even through a pipe: the stall watch hears it.
          '--progress',
          '${config.host}:${_pushPath(s)}',
          ...schedPushRefspecs(snapshot, tenure),
        ],
        workingDirectory: snapshot.repoRoot,
        environment: <String, String>{'GIT_SSH_COMMAND': sshCommand},
        work: s.work,
        stallAfter: _pushStall,
        ceiling: kDistPrepareCeiling,
      );
    } on _Stopped {
      rethrow;
    } on Object catch (e) {
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.other,
        'git push to ${_label(s)}: $e',
      );
    }
    final ProcessResult r = done.result;
    log(
      '== push ${s.index + 1} (exit ${r.exitCode}, '
      '${watch.elapsed.inSeconds}s)\n${r.stdout}'
      '${distCollapseProgress('${r.stderr}')}',
    );
    if (r.exitCode != 0 && (s.work?.stopped ?? false)) throw const _Stopped();
    // On its way to a cloud machine it had not got past the mailbox: the
    // machine has no part in that.
    final bool toMailbox = distLastProgressLine(
      '${r.stderr}',
    ).contains(kCloudSending);
    if (done.stalled || done.overran) {
      _onPushed?.call(stalled: true);
      throw SchedRemoteFailure(
        toMailbox
            ? SchedRemoteFailureKind.link
            : SchedRemoteFailureKind.unreachable,
        'git push to ${_label(s)} stalled and was killed '
        '(${distLastProgressLine('${r.stderr}')})',
      );
    }
    if (r.exitCode == 0) {
      _onPushed?.call(stalled: false);
      s
        ..have.add(snapshot.commit)
        ..confirmed = _clock();
      return;
    }
    final String err = '${r.stderr}';
    if (err.contains(kSchedLockLostMarker)) throw _LockLost(_tail(err));
    if (schedSshUnreachable(err)) {
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.unreachable,
        'git push to $name: ${_tail(err)}',
      );
    }
    throw SchedRemoteFailure(
      r.exitCode == kCloudNotSentExit
          ? SchedRemoteFailureKind.link
          : SchedRemoteFailureKind.other,
      'git push to ${_label(s)} failed: ${_tail(err)}',
    );
  }

  /// Checks [commit] out on the slot and gets it ready: one step,
  /// worker_prepare.sh <commit>, whose first phase is the checkout -- under
  /// worker_watch.sh, the checkout's holder from its first command on, so a
  /// lock taken with handover never goes to another run while the work tree
  /// changes. (2026-12-04, review of #4872: the trusted checkout was a step
  /// of its own with nobody on record as its holder for up to 15 minutes,
  /// and the prepare after it had no owner check.)
  Future<void> _onto(
    _Slot s,
    String commit,
    void Function(String line) log,
  ) async {
    s.warm = null;
    // The record says not warm before the checkout changes anything: a
    // scheduler that dies in between leaves no slot taken for warm.
    _save(s);
    // The prepare's exit line (BUG-5974): a shim older than `exit-line`
    // takes no nonce.
    final DistExitLine? exitLine = !_shim || _shimExitLine ? _exitLine() : null;
    if (_shim) {
      await _prepareStep(
        s,
        _shimStep(s, 'prepare', <String>[
          '${s.index + 1}',
          commit,
        ], exitLine: exitLine),
        log,
        exitLine: exitLine,
      );
    } else {
      final String env = <String>[
        _envWords(config.prepareEnv),
        ?exitLine?.env,
        // Secondary slots copy matching native libraries from the first.
        if (s.index > 0)
          'DIST_NATIVE_PEER="\$HOME"/${shellQuote(config.workdir)}',
      ].where((String w) => w.isNotEmpty).join(' ');
      await _prepareStep(
        s,
        '${_prefix(s)}${_ownerCheck(s.tenure!)}'
        '${env.isEmpty ? '' : 'env $env '}'
        '${_trustedScript(s, 'worker_prepare.sh')} $commit',
        log,
        exitLine: exitLine,
      );
    }
    s
      ..warm = commit
      ..confirmed = _clock();
  }

  /// The prepare (checkout included) on [s]. A plain failure is the
  /// snapshot's dependencies failing to prepare here
  /// ([SchedRemoteFailureKind.prepare]); a refused one, exit 2 -- the
  /// checkout failed, the lock is not the run's -- is
  /// [SchedRemoteFailureKind.other].
  Future<void> _prepareStep(
    _Slot s,
    String remote,
    void Function(String line) log, {
    DistExitLine? exitLine,
  }) async {
    const String step = 'prepare';
    final Stopwatch watch = Stopwatch()..start();
    final ({ProcessResult result, bool stalled, bool overran}) done;
    try {
      done = await _ssh(
        remote,
        stallAfter: kDistPrepareStall,
        onceStreaming: true,
        work: s.work,
        ceiling: kDistPrepareCeiling,
      );
    } on _Stopped {
      rethrow;
    } on Object catch (e) {
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.other,
        '$step on ${_label(s)}: $e',
      );
    }
    final ProcessResult r = done.result;
    // worker_watch.sh's last stdout line is the prepare's own exit code
    // under this step's nonce (wp_exit, DistExitLine): the verdict, whatever ssh's code says; without it, ssh's
    // 255 / negative codes are the link / a signal (distRemoteEnd).
    final ({int? marked, String out}) said =
        exitLine?.split('${r.stdout}') ?? (marked: null, out: '${r.stdout}');
    log(
      '== $step ${s.index + 1} (exit ${r.exitCode}'
      '${said.marked == null ? ', no exit line' : ', its own ${said.marked}'}, '
      '${watch.elapsed.inSeconds}s)\n${said.out}${r.stderr}',
    );
    final String where = '$step on ${_label(s)}';
    if (said.marked == null && (s.work?.stopped ?? false)) {
      // Only its end here is known to be over: the next take ends the rest.
      _unsettle(s..lost(), '$where: stopped');
      throw const _Stopped();
    }
    if (done.stalled || done.overran) {
      // Whatever the far end did with the lock, it is not to be trusted.
      s.lost();
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.other,
        '$where made no progress and was killed '
        '(${distLastProgressLine('${r.stderr}${said.out}')})',
      );
    }
    final int exit = said.marked ?? r.exitCode;
    if (exit == 0) return;
    final String err = '${r.stderr}';
    final String tail = _tail(err);
    if (err.contains(kSchedLockLostMarker)) throw _LockLost(tail);
    if (distWorkerSaidStalled(exit, err) || exit == kDistWorkerStalledExit) {
      // worker_watch.sh gave the lock up.
      s.lost();
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.other,
        '$where stalled: $tail',
      );
    }
    // No answer of the prepare at all (the link, a signal): no verdict on
    // the snapshot's dependencies, what it left on the checkout is not to
    // be trusted, and the prepare may still run there: the slot is
    // unsettled, ended before the next step (BUG-5980).
    final int code = _stepCode(
      r,
      where,
      untrusted: (String why) => _unsettle(s..lost(), '$where: $why'),
      marked: said.marked,
      out: said.out,
    );
    if (code == kDistShimBusy) {
      throw SchedRemoteFailure(SchedRemoteFailureKind.busy, '$where: $tail');
    }
    final String? machine = distMachineFailureLine('${said.out}\n$err');
    if (machine != null) {
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.machine,
        '$where: this machine refuses it: $machine',
      );
    }
    if (code != kDistShimRefused) {
      throw SchedRemoteFailure(
        SchedRemoteFailureKind.prepare,
        '$where failed (exit $code): $tail',
      );
    }
    throw SchedRemoteFailure(
      SchedRemoteFailureKind.other,
      '$where failed (exit $code): $tail',
    );
  }

  @override
  Future<void> prefetch(
    SchedSnapshot snapshot, {
    required void Function(String line) log,
    bool Function()? wanted,
  }) async {
    if (_closed) return;
    // Its turn on one slot; true: another one, behind the batch that is
    // getting ready there.
    Future<bool> turn(_Slot s) async {
      if (_closed || !(wanted?.call() ?? true)) return false;
      if (s.readiesQueued > 0) return true;
      // Claimed already: by this scheduler's batch (ready() until
      // yieldSlot()), whose claim stays. Else claimed for this push
      // only -- never kept, so a prefetch does not keep the slot from
      // the other schedulers here.
      if (!_enter(s)) {
        log('prefetch to ${_inUseWhy(s)}; skipped');
        return false;
      }
      s.work = _Work(push: snapshot.commit);
      try {
        await _prefetchSlot(s, snapshot, log);
        return false;
      } on _Stopped {
        return true;
      } finally {
        s.work = null;
        // A batch may have begun or ended here meanwhile ([_readyBeside],
        // [yieldSlot]): the claim is its while it is in use.
        s.inUse ? _save(s) : _leave(s);
      }
    }

    await Future.wait(<Future<void>>[
      for (final _Slot s in _slots)
        () async {
          while (await _serial(s, () => turn(s))) {}
        }(),
    ]);
  }

  Future<void> _prefetchSlot(
    _Slot s,
    SchedSnapshot snapshot,
    void Function(String line) log,
  ) async {
    if (s.have.contains(snapshot.commit)) return;
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        if (!s.held) await _take(s, log);
        // Closed while taking: close()'s release is queued right behind,
        // nothing to push for.
        if (_closed) return;
        await _push(s, snapshot, log);
        return;
      } on _LockLost catch (e) {
        s.lost();
        log('prefetch to ${_label(s)}: lock lost (${e.message})');
      } on SchedRemoteFailure catch (e) {
        log('prefetch to ${_label(s)} failed: $e');
        return;
      }
    }
  }

  // ------------------------------------------------------------------ run

  @override
  Future<SchedRemoteResult> run(
    int slot,
    SchedWork work,
    List<String> units, {
    required Duration timeout,
    required void Function(String line) onLine,
    required void Function(String line) log,
    SchedRemoteMemory? memory,
  }) async {
    final _Slot s = _slot(slot);
    // On record before the first await, so a kill() from here on is kept.
    s
      ..running = true
      ..killed = false
      ..killing = null;
    try {
      return await _run(s, work, units, timeout, onLine, log, memory);
    } finally {
      s
        ..running = false
        ..killed = false
        ..killing = null;
    }
  }

  Future<SchedRemoteResult> _run(
    _Slot s,
    SchedWork work,
    List<String> units,
    Duration timeout,
    void Function(String line) onLine,
    void Function(String line) log,
    SchedRemoteMemory? memory,
  ) async {
    final int slot = s.index;
    final Stopwatch watch = Stopwatch()..start();
    SchedRemoteResult infra(String why, [SchedRemoteFailureKind? kind]) =>
        SchedRemoteResult(
          exitCode: 1,
          ran: watch.elapsed,
          infra: why,
          infraKind: kind,
        );
    final String? tenure = s.held && s.inUse ? s.tenure : null;
    // A shim older than `exit-line` takes no nonce: its steps have no exit
    // line, and ssh's 255 / a negative code are no verdict.
    final DistExitLine? exitLine = !_shim || _shimExitLine ? _exitLine() : null;
    if (tenure == null) {
      return infra(
        '${schedSlotLabel(name, slot)} is not held; ready() it first',
      );
    }
    // Never beside a step whose far end may still run (BUG-5980).
    if (s.unsettled != null) {
      return infra(
        '${schedSlotLabel(name, slot)}: ${s.unsettled}; ready() it first',
      );
    }
    final ({String remote, String input}) request;
    try {
      request = _request(s, tenure, work, units, memory, exitLine);
    } on DistWorkerError catch (e) {
      return infra(e.message);
    }
    if (s.killed) return infra('killed');
    // ssh's own log of the session and the batch's streams, kept when it
    // does not end clean (sched_batch_logs.dart, BUG-5974).
    final SchedBatchLog? transcript = _batchLogs?.open(name, slot);
    final Process p;
    try {
      p = await _start(distSshExecutable(), <String>[
        ...?transcript?.sshOptions,
        ..._sshBase,
        request.remote,
      ]);
    } on Object catch (e) {
      await transcript?.finish(keep: false);
      return infra('could not start ssh: $e');
    }
    s.process = p;
    String? ended;
    // Whether the kill of [end] was confirmed by the far end (worker_kill.sh
    // / the shim's kill exited 0): what ran there is over.
    Future<void> end(String why) async {
      if (ended != null) return;
      ended = why;
      await (s.killing ??= _killRemote(s));
    }

    // kill() came while ssh was starting: it found no process to kill.
    if (s.killed) unawaited(end('killed'));
    // ssh's own log past its bound (sched_batch_logs.dart): the far end
    // floods the session; the batch ends, the log stays bounded.
    transcript?.onSshLogOver = (int bytes) => unawaited(
      end(
        'ssh\'s own log passed $bytes bytes while the batch ran '
        '(a few KB is usual): ended, no verdict',
      ),
    );
    await _feed(p, request.input);

    const Utf8Decoder decoder = Utf8Decoder(allowMalformed: true);
    bool printed = false;
    bool heard = false;
    final Stopwatch quiet = Stopwatch()..start();
    final StringBuffer errors = StringBuffer();
    int? peakMb;
    String? peakNone;
    DistMemShort? memShort;
    int? memRoomMb;
    // Whether a test batch's stdout carried any event of `flutter test
    // --reporter json` (each one a JSON object on its own line), and what
    // else it printed (bounded): a batch with none ran no test (BUG-6029).
    bool events = false;
    final StringBuffer stray = StringBuffer();
    final DistExitTail exitTail = DistExitTail(exitLine, (String line) {
      printed = true;
      if (line.trimLeft().startsWith('{')) {
        events = true;
      } else if (stray.length < _strayLimit) {
        stray.writeln(line);
      }
      onLine(line);
    });
    String? tmpGone;
    bool outEnded = false;
    final Future<void> out = p.stdout
        .map((List<int> bytes) {
          transcript?.out(bytes);
          return bytes;
        })
        .transform(decoder)
        .transform(const LineSplitter())
        .forEach((String line) {
          quiet.reset();
          if (line.trim() == kDistAliveMarker) {
            heard = true;
            return;
          }
          // How the work ended (worker_proc.sh wp_exit), when it is the
          // last line; output otherwise.
          exitTail.add(line);
        })
        .whenComplete(() => outEnded = true);
    final Future<void> err = p.stderr
        .map((List<int> bytes) {
          transcript?.err(bytes);
          return bytes;
        })
        .transform(decoder)
        .transform(const LineSplitter())
        .forEach((String line) {
          quiet.reset();
          // The worker's probe of this connection, not output of the step.
          if (line.trim() == kDistAliveMarker) {
            heard = true;
            return;
          }
          // What its work took (worker_proc.sh), not output of the step:
          // accounting only. How a work that ran ended (past its ceiling,
          // the OOM killer) is its exit line's alone (DistExitStatus,
          // BUG-5993).
          final DistWorkerMemory? said = distWorkerMemoryLine(line);
          if (said != null) {
            peakMb = said.peakMb ?? peakMb;
            peakNone = said.peakNone ?? peakNone;
            memShort = said.memShort ?? memShort;
            memRoomMb = said.roomMb ?? memRoomMb;
            log(line);
            return;
          }
          // Its temp directory: gone at the end, or an earlier batch's
          // removed at the start (worker_run.sh, BUG-5973).
          final ({String? tmpGone, String? swept})? tmp = distWorkerTmpLine(
            line,
          );
          if (tmp != null) {
            tmpGone = tmp.tmpGone ?? tmpGone;
            log(line);
            return;
          }
          errors.writeln(line);
          log(line);
        });
    final Timer limit = Timer(timeout, () {
      unawaited(
        end(
          '$kBatchTimedOut ${timeout.inSeconds >= 120 ? '${timeout.inMinutes} min' : '${timeout.inSeconds}s'} '
          'and was killed',
        ),
      );
    });
    // A worker script that reports (worker_proc.sh: a line every 30 s) and
    // then goes silent: the link died without either end noticing.
    final Timer stall = Timer.periodic(const Duration(seconds: 5), (Timer t) {
      if (heard && quiet.elapsed > kDistPrepareStall) {
        t.cancel();
        unawaited(
          end(
            'printed nothing for ${kDistPrepareStall.inSeconds}s and was '
            'killed',
          ),
        );
      }
    });
    final int exitCode = await p.exitCode;
    limit.cancel();
    stall.cancel();
    // What ssh left behind (none, as a rule) ends with it, so no survivor
    // holds the pipes drained below.
    await _end(p);
    try {
      await Future.wait(<Future<void>>[out, err]).timeout(_outputDrain);
    } on TimeoutException {
      // Held open by a survivor: keep what arrived.
    }
    s.process = null;
    s.confirmed = _clock();
    if (s.killed && ended == null) ended = 'killed';
    // The ssh may end (the far end killed) before the kill's own answer
    // is in: waited for, it says whether what ran there is over.
    final Future<bool>? killing = s.killing;
    final bool killConfirmed = killing != null && await killing;
    // Whether the far end is known to have ended (BUG-5980): its exit
    // status came back over ssh, or the kill was confirmed there. Else what
    // the batch started may still run on the checkout (a worker_run whose
    // ssh dropped runs on until its heartbeat write fails, up to 30 s; one
    // ended by a signal can leave its test process behind): the slot is
    // unsettled, and the next take -- by this scheduler or another one
    // here, whoever claims it next -- ends what is left before any batch.
    final String? unsettledWhy = ended != null
        ? (killConfirmed
              ? null
              : 'the kill of a batch ($ended) was not confirmed')
        : switch (distRemoteEnd(
            exitCode,
            marked: exitTail.marked,
            exitLineSent: exitLine != null,
            printedNothing: !printed,
            stderr: errors.toString(),
          )) {
            // ssh brought the far end's exit status: it is over there.
            DistRemoteMarked() ||
            DistRemoteNoExitLine() ||
            DistRemoteUnmarked() => null,
            DistRemoteConnectionLost() =>
              'a batch\'s ssh connection failed (exit $exitCode)',
            DistRemoteAbnormal() =>
              'a batch\'s remote process ended by a signal (ssh exit $exitCode)',
          };
    if (unsettledWhy != null) _unsettle(s, unsettledWhy);
    // ssh is gone and its stdout still has not ended: what arrived is cut
    // short, no verdict (2026-12-08: a re-run on self-mac stopped mid-suite,
    // every test so far a success, and went down as "red on both").
    if (!outEnded && ended == null) {
      ended =
          'its output did not arrive in full (stdout still open '
          '${_outputDrain.inSeconds}s after ssh exited $exitCode): cut '
          'on the way, no verdict';
    }

    final SchedRemoteResult judged = ended != null
        ? infra(ended!)
        : _judge(
            exitCode: exitCode,
            marked: exitTail.marked,
            exitLineSent: exitLine != null,
            printed: printed,
            noTestEvents: work is SchedTestWork && !events,
            guest: work is SchedGuestWork,
            stray: stray.toString(),
            stderr: errors.toString(),
            transcript: transcript,
            ran: watch.elapsed,
            peakMb: peakMb,
            peakNone: peakNone,
            memShort: memShort,
            memRoomMb: memRoomMb,
            s: s,
          );
    // Turned down before it started (busy, short of memory, the lock gone
    // between batches): nothing ran, nothing to keep -- those come by the
    // hundred on a busy night.
    // A batch the node itself kept from running (machine, noEvents) keeps
    // its transcript: that is the node's to fix.
    final bool notStarted =
        judged.memShort != null ||
        judged.infraKind == SchedRemoteFailureKind.busy;
    final bool clean =
        notStarted ||
        (judged.exitCode == 0 && judged.infra == null && tmpGone == null);
    final String? kept = await transcript?.finish(keep: !clean);
    if (tmpGone != null) {
      log(
        'the batch\'s temp directory was gone when it ended: $tmpGone '
        '(removed from outside while it ran, BUG-5973)',
      );
    }
    if (kept != null) {
      log('batch transcript (ssh log, stdout, stderr) kept at $kept');
    }
    if (kept == null && tmpGone == null) return judged;
    return SchedRemoteResult(
      exitCode: judged.exitCode,
      ran: judged.ran,
      infra: judged.infra == null || kept == null
          ? judged.infra
          : '${judged.infra} [transcript: $kept]',
      peakMb: judged.peakMb,
      peakNone: judged.peakNone,
      overCap: judged.overCap,
      memShort: judged.memShort,
      memRoomMb: judged.memRoomMb,
      oomKills: judged.oomKills,
      killedExit: judged.killedExit,
      infraKind: judged.infraKind,
      tmpGone: tmpGone,
      transcript: kept,
    );
  }

  /// What a batch whose ssh exited [exitCode] by itself came to: a verdict
  /// (the code its worker said in its exit line, with what makes it none --
  /// ended past its ceiling, the OOM killer, a SIGKILL from outside -- from
  /// that same line only, [DistExitStatus]; else ssh's), or an
  /// infrastructure failure -- the connection lost, the remote process
  /// ended abnormally, the exit line lost on the way, or the worker turning
  /// it down (busy, refused, short of memory, toolchain missing).
  SchedRemoteResult _judge({
    required int exitCode,
    required DistExitStatus? marked,
    required bool exitLineSent,
    required bool printed,
    required bool noTestEvents,
    required bool guest,
    required String stray,
    required String stderr,
    required SchedBatchLog? transcript,
    required Duration ran,
    required int? peakMb,
    required String? peakNone,
    required DistMemShort? memShort,
    required int? memRoomMb,
    required _Slot s,
  }) {
    SchedRemoteResult infra(String why, [SchedRemoteFailureKind? kind]) =>
        SchedRemoteResult(exitCode: 1, ran: ran, infra: why, infraKind: kind);
    SchedRemoteResult verdict(DistExitStatus status) => SchedRemoteResult(
      exitCode: status.code,
      ran: ran,
      peakMb: peakMb,
      peakNone: peakMb == null ? peakNone : null,
      overCap: status.overCap,
      memRoomMb: memRoomMb,
      oomKills: status.oomKills,
      killedExit: status.killedExit,
    );
    final String tail = _tail(stderr);
    // What ssh's own log says of the session's end (sched_batch_logs.dart):
    // with -E, ssh's own messages are there instead of on its stderr.
    String sshSaid() {
      if (transcript == null) return '';
      final ({bool exitStatus, bool exitSignal, List<String> said}) w =
          transcript.sshSays();
      final String end = w.exitSignal
          ? 'the far end sent exit-signal'
          : w.exitStatus
          ? 'the far end sent exit-status'
          : 'the far end sent no exit status';
      return '; ssh log: $end'
          '${w.said.isEmpty ? '' : ', ssh said: ${w.said.join(' | ')}'}';
    }

    String tailed(String what) => tail.isEmpty ? what : '$what: $tail';

    // A test batch that failed without one test event: no test ran, so no
    // verdict on its units (BUG-6029). The machine refusing it (a file held
    // by a process outside the batch, access denied) quarantines the node
    // at once; any other cause counts towards
    // kSchedNoEventsQuarantineAfter.
    SchedRemoteResult? ranNoTest(int code) {
      if (code == 0 || !noTestEvents) return null;
      final String? refused = distNodeRefusalLine('$stray\n$stderr');
      if (refused != null) {
        return infra(
          'ran no test (no test event, exit $code): the machine refuses it: '
          '$refused',
          SchedRemoteFailureKind.machine,
        );
      }
      return infra(
        tailed('ran no test (no test event, exit $code)'),
        SchedRemoteFailureKind.noEvents,
      );
    }

    final int code;
    final DistRemoteEnd end = distRemoteEnd(
      exitCode,
      marked: marked,
      exitLineSent: exitLineSent,
      printedNothing: !printed,
      stderr: stderr,
    );
    switch (end) {
      case DistRemoteMarked(status: final DistExitStatus said):
        // The work ran and its worker said how it ended: that is the
        // verdict, a 255 of its own included (BUG-5974), unless the same
        // line says it was ended past its ceiling or by the OOM killer
        // (the daemon reads those, BUG-5993), or it ran no test at all.
        if (said.overCap == null && said.killedExit == null) {
          final SchedRemoteResult? none = ranNoTest(said.code);
          if (none != null) return none;
        }
        return verdict(said);
      case DistRemoteConnectionLost() ||
          DistRemoteAbnormal() ||
          DistRemoteNoExitLine():
        return infra(tailed('${distRemoteNoAnswer(end)}${sshSaid()}'));
      case DistRemoteUnmarked(code: final int c):
        code = c;
    }
    final DistMemShort? short = memShort;
    if (short != null && !printed) {
      return SchedRemoteResult(
        exitCode: 1,
        ran: ran,
        infra:
            'the machine has ${short.availMb} MB available, '
            '${short.heldMb} MB of it held for other admitted work, and keeps '
            '${short.floorMb} MB free: short of the ${short.needMb} MB this '
            'batch is estimated to take',
        memShort: short,
      );
    }
    if (code == kDistShimBusy && !printed) {
      // Turned down before it started (paused, low memory): for now.
      return infra(tail.isEmpty ? 'busy' : tail, SchedRemoteFailureKind.busy);
    }
    if (code == kDistShimBusy) return infra(tail.isEmpty ? 'busy' : tail);
    if (code == kDistShimRefused && !printed) {
      if (stderr.contains(kSchedLockLostMarker)) {
        // The lock went to another run while nothing worked on the slot
        // (worker_slot.sh `handover`): taken again, it is cold.
        s.lost();
        return infra(
          'the lock of ${_label(s)} went to another run between batches: '
          '$tail',
          SchedRemoteFailureKind.busy,
        );
      }
      return infra('refused by the worker: $tail');
    }
    if (code == kDistToolchainMissing) {
      return infra(
        tail.isEmpty ? 'toolchain missing' : tail,
        // What another repository needs is no fault of the machine.
        guest ? SchedRemoteFailureKind.lacks : null,
      );
    }
    if (distWorkerSaidStalled(code, stderr) && !printed) {
      return infra('stalled: $tail');
    }
    return ranNoTest(code) ?? verdict(DistExitStatus(code: code));
  }

  /// The remote command and stdin of one batch. Throws [DistWorkerError]
  /// for a request the worker would refuse.
  ({String remote, String input}) _request(
    _Slot s,
    String tenure,
    SchedWork work,
    List<String> units,
    SchedRemoteMemory? memory,
    DistExitLine? exitLine,
  ) {
    final String slotWord = '${s.index + 1}';
    // The worker admits the work by the machine's available memory and its
    // sampler ends it past these (worker_proc.sh wp_mem_admit /
    // wp_mem_watch); the shim takes no environment from here.
    final String mem = memory == null
        ? ''
        : 'DIST_MEM_CAP_MB=${memory.capMb} '
              'DIST_MEM_NEED_MB=${memory.needMb} '
              'DIST_MEM_FLOOR_MB=${memory.floorMb} ';
    // Where its batches' temp roots go, when the config says (worker_run.sh
    // DIST_SCRATCH_DIR, BUG-5982); the worker's own setting otherwise.
    final String? scratch = config.scratchDir;
    // The nonce of the step's exit line (worker_proc.sh wp_exit,
    // DistExitLine, BUG-5974).
    final String cap =
        '$mem${scratch == null ? '' : 'DIST_SCRATCH_DIR=${shellQuote(scratch)} '}'
        '${exitLine == null ? '' : '${exitLine.env} '}';
    final String? refused = schedWorkRefusal(work, units);
    if (refused != null) throw DistWorkerError(refused);
    switch (work) {
      case SchedTestWork():
        final bool itest = work.itest || units.any(isDistItestPath);
        if (itest) {
          if (_shim) {
            throw DistWorkerError(
              'integration tests run alone and never through the shim',
            );
          }
          return (
            remote:
                '${_prefix(s)}${_ownerCheck(tenure)}'
                '$cap${_trustedScript(s, 'worker_run.sh')} itest',
            input: '${units.join('\n')}\n',
          );
        }
        final List<String> args = <String>[
          if (work.package != kDistAppPackage)
            '$kDistPackageOption=${work.package.split('/').last}',
          ...work.flutterArgs,
          if (work.coverage && !work.flutterArgs.contains('--coverage'))
            '--coverage',
        ];
        final String conc =
            '${schedConcurrency(config.concurrency, work.concurrency) ?? 0}';
        return (
          remote: _shim
              ? _shimStep(s, 'run', <String>[
                  slotWord,
                  conc,
                  ...args,
                ], exitLine: exitLine)
              : '${_prefix(s)}${_ownerCheck(tenure)}'
                    '$cap${_trustedScript(s, 'worker_run.sh')} '
                    '${<String>[conc, ...args.map(shellQuote)].join(' ')}',
          input: '${units.join('\n')}\n',
        );
      case SchedAnalyzeWork():
        final String input = _analyzeInput(work);
        return (
          remote: _shim
              ? _shimStep(s, 'analyze', <String>[
                  slotWord,
                  ...work.options,
                ], exitLine: exitLine)
              : '${_prefix(s)}${_ownerCheck(tenure)}'
                    '$cap${_trustedScript(s, 'worker_analyze.sh')} '
                    '${work.options.map(shellQuote).join(' ')}',
          input: input,
        );
      case SchedBuildWork():
        // Builds download (Gradle, CMake): the prepare environment.
        final String env = _envWords(config.prepareEnv);
        return (
          remote: _shim
              ? _shimStep(s, 'build', <String>[
                  slotWord,
                  ...work.build.request,
                ], exitLine: exitLine)
              : '${_prefix(s)}${_ownerCheck(tenure)}'
                    '$cap${env.isEmpty ? '' : 'env $env '}'
                    '${_trustedScript(s, 'worker_build.sh')} '
                    '${work.build.request.map(shellQuote).join(' ')}',
          input: '',
        );
      case SchedNativeWork():
        if (_shim) {
          throw DistWorkerError('a native suite never goes through the shim');
        }
        // A cold crate registry downloads: the prepare environment.
        final String env = _envWords(config.prepareEnv);
        return (
          remote:
              '${_prefix(s)}${_ownerCheck(tenure)}'
              '$cap${env.isEmpty ? '' : 'env $env '}'
              '${_trustedScript(s, 'worker_native.sh')} '
              '${work.request.map(shellQuote).join(' ')}',
          input: '',
        );
      case SchedGuestWork():
        final String? commit = s.guest;
        if (_shim || commit == null) {
          throw DistWorkerError(
            'work of another repository needs its snapshot, and never goes '
            'through the shim',
          );
        }
        final String env = _envWords(config.prepareEnv);
        return (
          remote:
              '${_prefix(s)}${_ownerCheck(tenure)}'
              // A machine from before this script has none of it.
              '{ [ -f ${schedTrustedScriptsDir(s.scripts!)}/worker_guest.sh ] '
              '|| { echo "toolchain: worker_guest.sh" >&2; '
              'exit $kDistToolchainMissing; }; } && '
              '$cap${env.isEmpty ? '' : 'env $env '}'
              '${_trustedScript(s, 'worker_guest.sh')} '
              '${work.request(commit).map(shellQuote).join(' ')}',
          input: '',
        );
    }
  }

  /// What worker_analyze.sh reads on stdin for [work]: the line
  /// `<tool> <dir>`, then one checkout-relative path per line
  /// (sched_work.dart schedWorkRefusal has passed them).
  static String _analyzeInput(SchedAnalyzeWork work) {
    return '${work.tool} ${work.dir}\n'
        '${work.paths.map((String p) => '$p\n').join()}';
  }

  /// Ends the batch in flight on [s]: the far end first (worker_kill.sh,
  /// the shim's `kill`), then the local ssh. True when the far end
  /// confirmed it (exit 0 in time); false leaves it to the next take's
  /// reclaim ([_Slot.unsettled]).
  Future<bool> _killRemote(_Slot s) async {
    final Process? p = s.process;
    bool confirmed = false;
    try {
      final ({ProcessResult result, bool stalled, bool overran}) done =
          await _ssh(
            _shim
                ? shimRequest('kill', <String>['${s.index + 1}'])
                : s.scripts == null
                ? 'true'
                : '${_prefix(s)}${_trustedScript(s, 'worker_kill.sh')}',
            ceiling: kSchedControlCeiling,
          );
      // A trusted slot without its scripts pinned ran `true`: nothing
      // was ended, nothing confirmed.
      confirmed =
          (_shim || s.scripts != null) &&
          !done.overran &&
          done.result.exitCode == 0;
    } on Object {
      // Unreachable: the local end goes below; the slot stays unsettled
      // until a take ends what is left.
    }
    if (p != null) await _end(p);
    return confirmed;
  }

  /// Marks [s] unsettled ([_Slot.unsettled]) by this scheduler, on the
  /// machine's record at once (the claim is still held), so whoever here
  /// claims it next reclaims it first.
  void _unsettle(_Slot s, String why) {
    s.unsettled = '$why under ${s.claim.claims.owner}';
    _save(s);
  }

  @override
  Future<void> kill(int slot) async {
    final _Slot s = _slot(slot);
    if (!s.running) {
      final _Work? w = s.readying;
      if (w == null) return;
      // Getting ready, or in the queue for it: it does not go on, and it
      // does not wait for a push that is ahead of it either (BUG-6496).
      _stop(w);
      _stopPush(s);
      return;
    }
    s.killed = true;
    // Not started yet: run() sees killed before or right after it starts.
    if (s.process == null) return;
    await (s.killing ??= _killRemote(s));
  }

  @override
  Future<String> updateScripts() async {
    if (!_shim) return 'not a shim worker (the daemon sends it its scripts)';
    try {
      final ({ProcessResult result, bool stalled, bool overran}) done =
          await _ssh('update', ceiling: kSchedScriptsUpdateCeiling);
      final ProcessResult r = done.result;
      if (done.overran) {
        return 'no answer within ${kSchedScriptsUpdateCeiling.inMinutes} min';
      }
      return r.exitCode == 0
          ? _tail('${r.stdout}')
          : 'exit ${r.exitCode}: ${_tail('${r.stderr}')}';
    } on Object catch (e) {
      return '$e';
    }
  }

  @override
  Future<void> yieldSlot(int slot) {
    final _Slot s = _slot(slot);
    // Said at once: a push that is at it lets the claim go by it. A batch that
    // took the slot beside that push before this one's turn in the queue keeps
    // it.
    s.inUse = false;
    final int use = s.besides;
    return _serial(s, () async {
      if (s.besides == use) _leave(s);
    });
  }

  @override
  Future<void> release(int slot, {Duration? idleFor}) {
    final _Slot s = _slot(slot);
    return _serial(s, () => _release(s, idleFor: idleFor));
  }

  /// Lets [s]'s lock go under its claim, unless another scheduler here uses
  /// it now, or used it within [idleFor]; [closing]: unless a scheduler
  /// other than this one used it last within kSchedRemoteIdleRelease (its
  /// slot to keep warm until its own idle release).
  Future<void> _release(
    _Slot s, {
    Duration? idleFor,
    bool closing = false,
  }) async {
    final bool mine = s.claim.claimed;
    if (!mine && !_enter(s)) return;
    try {
      if (!mine) {
        final DateTime? used = s.usedAt;
        final Duration? keep = closing
            ? (s.lastUserToken == s.claim.claims.token
                  ? null
                  : kSchedRemoteIdleRelease)
            : idleFor;
        if (keep != null && used != null && _clock().difference(used) < keep) {
          return;
        }
      }
      final String? tenure = s.tenure;
      s.forget();
      _save(s);
      if (tenure == null) return;
      try {
        if (_shim) {
          await _ssh(
            shimRequest('finish', <String>['${s.index + 1}', tenure]),
            ceiling: kSchedControlCeiling,
          );
        } else {
          await _ssh(
            '${_pathPrefix}bash -s -- drop "\$HOME"/${shellQuote(_workdir(s))} '
            '$tenure',
            input: _slotScript,
            ceiling: kSchedControlCeiling,
          );
        }
      } on Object {
        // The lock goes stale on its own (worker_slot.sh LOCK_STALE_MIN).
      }
    } finally {
      // Looking is no use: the idle clock is left as it was.
      if (!mine) _leave(s, used: false);
    }
  }

  // -------------------------------------------------------------- helpers

  bool _refused(ProcessResult r) {
    final DistRemoteEnd end = _remoteEnd(r);
    return end is DistRemoteUnmarked && end.code == kDistShimRefused;
  }

  /// How a control step's session ended (distRemoteEnd; these steps have
  /// no exit line), or a prepare's ([marked]: its exit line's code; a
  /// prepare samples no memory, worker_watch.sh, so the code is all its
  /// line says).
  DistRemoteEnd _remoteEnd(ProcessResult r, {int? marked, String? out}) =>
      distRemoteEnd(
        r.exitCode,
        marked: marked == null ? null : DistExitStatus(code: marked),
        exitLineSent: false,
        printedNothing: (out ?? '${r.stdout}').trim().isEmpty,
        stderr: '${r.stderr}',
      );

  /// The far end's exit code of a control step, read through [_remoteEnd];
  /// a session that brought none (the link lost, the remote process ended
  /// by a signal) throws the failure every step shares for that -- the
  /// node unreachable, or no answer -- after [untrusted] is told why (the
  /// step's slot state is then not to be trusted).
  int _stepCode(
    ProcessResult r,
    String where, {
    void Function(String why)? untrusted,
    int? marked,
    String? out,
  }) {
    final DistRemoteEnd end = _remoteEnd(r, marked: marked, out: out);
    switch (end) {
      case DistRemoteUnmarked(code: final int c):
        return c;
      case DistRemoteMarked(code: final int c):
        return c;
      case DistRemoteConnectionLost() ||
          DistRemoteAbnormal() ||
          DistRemoteNoExitLine():
        final String why = distRemoteNoAnswer(end)!;
        untrusted?.call(why);
        final String tail = _tail('${r.stderr}');
        throw SchedRemoteFailure(
          end is DistRemoteConnectionLost
              ? SchedRemoteFailureKind.unreachable
              : SchedRemoteFailureKind.other,
          '$where: $why${tail.isEmpty ? '' : ': $tail'}',
        );
    }
  }

  String _tail(String text) {
    final List<String> lines = text
        .trim()
        .split('\n')
        .map((String l) => l.trim())
        .where((String l) => l.isNotEmpty && l != kDistAliveMarker)
        .toList();
    return lines.isEmpty ? '' : lines.last;
  }
}

/// What a scheduler tenure pushes: the snapshot under the tenure's ref,
/// forced (the slot's snapshots are not each other's ancestors; the ref only
/// keeps the latest one reachable for the push negotiation), and HEAD under
/// [kDistBaseRef], which outlives the tenure so the next push finds common
/// history. Neither worker_shim.sh's receive-pack nor a trusted checkout
/// sets receive.denyNonFastForwards (git's default is to allow), so the
/// forced update is accepted by every installed shim.
List<String> schedPushRefspecs(SchedSnapshot snapshot, String tenure) =>
    <String>[
      if (snapshot.guest)
        '+${snapshot.commit}:$kSchedGuestRefs/$tenure'
      else ...<String>[
        '+${snapshot.commit}:refs/dist/$tenure',
        '+${snapshot.base}:$kDistBaseRef',
      ],
    ];

/// Where the snapshots of other repositories go on a slot: never the refs its
/// own checkout is made from.
const String kSchedGuestRefs = 'refs/dist-guest';

/// Test processes per batch on a node configured for [configured] (null:
/// the worker's default) when the job asked for at most [cap].
int? schedConcurrency(int? configured, int? cap) {
  if (cap == null) return configured;
  if (configured == null) return cap;
  return configured < cap ? configured : cap;
}

/// Whether git push's [stderr] says the ssh connection itself failed.
bool schedSshUnreachable(String stderr) {
  final String s = stderr.toLowerCase();
  return <String>[
    'connection closed',
    'connection refused',
    'connection timed out',
    'connection reset',
    'operation timed out',
    'could not resolve hostname',
    'network is unreachable',
    'no route to host',
    'kex_exchange_identification',
    'broken pipe',
  ].any(s.contains);
}

/// A probe from worker_shim.sh `hello` lines (or the trusted equivalent).
/// [shim]: a shim worker's, which says what scripts it has installed
/// ([SchedProbe.scripts]).
SchedProbe schedProbeOf(Map<String, String> hello, {bool shim = false}) {
  final String flutter = hello['flutter'] ?? '';
  return SchedProbe(
    reachable: true,
    flutterVersion: flutter.isEmpty ? null : flutter,
    paused: hello['paused'] == 'yes',
    ownPlatformOnly: hello['own_platform_only'] == 'yes',
    freeDiskGb: int.tryParse(hello['free_disk_gb'] ?? ''),
    minFreeDiskGb:
        int.tryParse(hello['min_free_disk_gb'] ?? '') ??
        kSchedDefaultMinFreeDiskGb,
    memTotalMb: switch (int.tryParse(hello['mem_total_mb'] ?? '')) {
      final int mb? when mb > 0 => mb,
      _ => null,
    },
    memIdleMb: switch (int.tryParse(hello['mem_idle_mb'] ?? '')) {
      final int mb? when mb > 0 => mb,
      _ => null,
    },
    loadMilli: int.tryParse(hello['load_milli'] ?? ''),
    executables: schedExesOf(hello['exes'], shim: shim),
    scripts: shim ? SchedWorkerScripts.fromHello(hello) : null,
    prepareMissing: switch (hello['prepare_missing']) {
      final String m when m.trim().isNotEmpty => m.trim(),
      _ => null,
    },
  );
}
