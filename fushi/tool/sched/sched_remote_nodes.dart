// What this machine knows about a remote node: one record per node for every
// scheduler here, like the slot records (sched_remote_claims.dart).
//
// Before, every daemon of this machine -- the shared one and each checkout's
// private one -- probed every node once a minute on its own and kept its own
// view: whether it is healthy and why not, its Flutter version, RAM and host
// executables, a machine failure and until when, the prepare keys it failed,
// a memory refusal and its backoff. N daemons asked a friend's machine N
// times a minute, and what one of them learnt (unreachable, cannot prepare
// this key, short of memory) the others learnt again by sending it work.
// (2026-12-04, review of #4869.) A memory refusal was among them until
// BUG-5969: it is a fact of one job's batch against the room the machine
// had, and shared as the node's it kept every scheduler's every job off a
// 16 GB Mac while one fat job's batches were refused; it now stays with the
// job (sched_daemon.dart _Job.memShort).
//
// Quarantine (BUG-5975, 2026-12-08): a node whose batches keep ending in
// infra failures -- prepare, unreachable, a run that ended without a verdict,
// whatever its kind or message -- [kSchedQuarantineAfter] in a row from at
// least two different jobs takes no batch for a backoff that doubles with
// each quarantine in a row ([schedQuarantineFor]); then one scheduler here
// sends it a single-unit trial batch ([SchedRemoteNodeState.claimTrial]); a
// batch that comes to a verdict there lifts it, a failed trial doubles the
// rest. Before, only failures whose text one pattern knew rested the node
// (the errno 448 "machine" failure) and a failed prepare rested only its
// prepare key, so wight-win took 205 batches in 7 days and ended every one
// in infra -- "no Python 3" (not a prepare kind at all), then "fushidicts
// cmake configure failed" under a new prepare key with every develop merge
// -- holding up to 120 units for up to 12 minutes each time. The machine
// failure is now the quarantine's immediate trigger, not a second rest.
//
// Now, under <heavyDir>/remote-nodes/:
//   <key>.{a,b}.json  the record ([SchedRemoteNodeState], two copies:
//                     sched_machine_record.dart);
//   <key>.write.lock  held for one read-modify-write of it
//                     ([SchedRemoteNodeStore.update]), so two schedulers'
//                     changes never overwrite each other;
//   <key>.probe.lock  held by the one scheduler probing the node now
//                     ([SchedRemoteNodeStore.tryProbe]); the others read the
//                     result. A scheduler that dies lets it go.

import 'dart:io';
import 'dart:math' show min;

import 'sched_launch.dart' show schedLockKey, schedProcessLocks, schedTryLock;
import 'sched_machine_record.dart';
import 'sched_remote_claims.dart' show schedRemoteSlotKey;
import 'sched_worker_scripts.dart' show SchedWorkerScripts;

/// A remote node as this machine knows it. Times are microseconds since
/// the epoch.
class SchedRemoteNodeState {
  SchedRemoteNodeState();

  /// The node's name as the workers config has it (stamped by
  /// [SchedRemoteNodeStore.update]; null in records written before).
  String? node;

  /// The last probe's verdict: null = healthy. Reasons that are one
  /// scheduler's own (it has not read develop's worker files yet) are not
  /// in here (sched_daemon.dart _RemoteNode).
  String? unhealthyWhy = 'not probed yet';
  String? flutterVersion;
  int? memTotalMb;

  /// When the last probe started, and when one last came back.
  int lastProbeUs = 0;
  int probedUs = 0;

  Set<String> exes = <String>{};
  String? exesWhy = 'not probed yet';
  int exesProbedUs = 0;

  /// What a shim worker said of its installed files.
  SchedWorkerScripts? scripts;

  // A machine failure (a prepare hit distMachineFailureLine) is not kept
  // apart any more: it quarantines the node at once ([noteInfra]). Records
  // written before still carry machineWhy / machineUntilUs; they are ignored.

  /// Infra failures in a row of batches sent here (no batch came to a
  /// verdict since), by any scheduler of this machine; the last one's
  /// message; the jobs they came from (at most [kSchedQuarantineAfter]).
  int infraStreak = 0;
  String? infraWhy;
  List<String> infraJobs = <String>[];

  /// Quarantines in a row (0: not quarantined) and until when the current
  /// one rests the node ([schedQuarantineFor] of the level).
  int quarantineLevel = 0;
  int quarantineUntilUs = 0;

  /// The trial batch sent once the rest ended: who holds it ([trialBy]) and
  /// until when the claim stands if its scheduler never reports back.
  int trialUntilUs = 0;
  String? trialBy;

  // A memory refusal is not here: it is one job's need against the room
  // the machine had, kept with that job by the daemon that sent it
  // (sched_daemon.dart _Job.memShort, BUG-5969). Records written before
  // still carry memShort* keys; they are ignored.

  /// Prepare keys it failed to prepare, and until when.
  Map<String, int> cannotPrepareUntilUs = <String, int>{};

  Map<String, Object?> toJson() => <String, Object?>{
    'node': node,
    'unhealthyWhy': unhealthyWhy,
    'flutterVersion': flutterVersion,
    'memTotalMb': memTotalMb,
    'lastProbeUs': lastProbeUs,
    'probedUs': probedUs,
    'exes': exes.toList()..sort(),
    'exesWhy': exesWhy,
    'exesProbedUs': exesProbedUs,
    if (scripts case final SchedWorkerScripts s)
      'scripts': <String, String>{
        'scripts_version': s.version ?? '',
        'scripts_from': s.from ?? '',
        'auto_update': s.autoUpdate ? 'yes' : 'no',
        'update_error': s.updateError ?? '',
        'prepare_env_ignored': s.prepareEnvIgnored ?? '',
      },
    'infraStreak': infraStreak,
    'infraWhy': infraWhy,
    'infraJobs': infraJobs,
    'quarantineLevel': quarantineLevel,
    'quarantineUntilUs': quarantineUntilUs,
    'trialUntilUs': trialUntilUs,
    'trialBy': trialBy,
    'cannotPrepareUntilUs': cannotPrepareUntilUs,
  };

  /// A fresh state ([SchedRemoteNodeState.new]) for anything unreadable.
  static SchedRemoteNodeState fromJson(Object? data) {
    final SchedRemoteNodeState s = SchedRemoteNodeState();
    if (data is! Map) return s;
    String? str(String k) => data[k] is String ? data[k] as String : null;
    int integer(String k) => data[k] is int ? data[k] as int : 0;
    s
      ..node = str('node')
      ..unhealthyWhy = str('unhealthyWhy')
      ..flutterVersion = str('flutterVersion')
      ..memTotalMb = data['memTotalMb'] is int
          ? data['memTotalMb'] as int
          : null
      ..lastProbeUs = integer('lastProbeUs')
      ..probedUs = integer('probedUs')
      ..exes = <String>{
        if (data['exes'] is List)
          for (final Object? e in data['exes'] as List<Object?>)
            if (e is String) e,
      }
      ..exesWhy = str('exesWhy')
      ..exesProbedUs = integer('exesProbedUs')
      ..scripts = data['scripts'] is Map
          ? SchedWorkerScripts.fromHello(<String, String>{
              for (final MapEntry<Object?, Object?> e
                  in (data['scripts'] as Map<Object?, Object?>).entries)
                if (e.key is String && e.value is String)
                  e.key! as String: e.value! as String,
            })
          : null
      ..infraStreak = integer('infraStreak')
      ..infraWhy = str('infraWhy')
      ..infraJobs = <String>[
        if (data['infraJobs'] is List)
          for (final Object? e in data['infraJobs'] as List<Object?>)
            if (e is String) e,
      ]
      ..quarantineLevel = integer('quarantineLevel')
      ..quarantineUntilUs = integer('quarantineUntilUs')
      ..trialUntilUs = integer('trialUntilUs')
      ..trialBy = str('trialBy')
      ..cannotPrepareUntilUs = <String, int>{
        if (data['cannotPrepareUntilUs'] is Map)
          for (final MapEntry<Object?, Object?> e
              in (data['cannotPrepareUntilUs'] as Map<Object?, Object?>)
                  .entries)
            if (e.key is String && e.value is int)
              e.key! as String: e.value! as int,
      };
    // A record that never had a probe keeps saying so.
    if (s.probedUs == 0 && s.unhealthyWhy == null) {
      s.unhealthyWhy = 'not probed yet';
    }
    return s;
  }

  /// Where the node stands as of [nowUs] by its infra failures
  /// ([SchedQuarantine]); null: not quarantined.
  SchedQuarantine? quarantineAt(int nowUs) {
    if (quarantineLevel <= 0) return null;
    final String after =
        '$infraStreak infra failure(s) in a row'
        '${infraWhy == null ? '' : ' (last: $infraWhy)'}';
    if (nowUs < quarantineUntilUs) {
      return SchedQuarantine(
        SchedQuarantineState.resting,
        'quarantined after $after; a one-unit trial batch from '
        '${_clock(quarantineUntilUs)}',
      );
    }
    if (nowUs < trialUntilUs) {
      return SchedQuarantine(
        SchedQuarantineState.trialOut,
        'quarantined after $after; its trial batch is out (${trialBy ?? '?'})',
      );
    }
    return SchedQuarantine(
      SchedQuarantineState.trialOpen,
      'on trial after $after: its next batch is one unit',
    );
  }

  /// A batch sent here ended in an infra failure that is no fault of other
  /// work there (sched_daemon.dart _remoteFailed: not busy, taken,
  /// leftovers or memory). [job] identifies the job across the schedulers
  /// of this machine; [machine]: the prepare said the machine itself refuses
  /// it (distMachineFailureLine), which quarantines at once. Returns true
  /// when this put the node in (or back into) quarantine.
  bool noteInfra(
    String why, {
    required String job,
    required int nowUs,
    bool machine = false,
    Duration base = kSchedQuarantineFor,
  }) {
    infraStreak++;
    infraWhy = why;
    if (!infraJobs.contains(job)) {
      infraJobs = <String>[...infraJobs, job];
      if (infraJobs.length > kSchedQuarantineAfter) infraJobs.removeAt(0);
    }
    final bool due =
        machine ||
        // On trial or resting already: whatever failed now, the node has
        // not come to a verdict since it was quarantined.
        quarantineLevel > 0 ||
        (infraStreak >= kSchedQuarantineAfter && infraJobs.length >= 2);
    if (!due) return false;
    quarantineLevel++;
    quarantineUntilUs =
        nowUs + schedQuarantineFor(quarantineLevel, base: base).inMicroseconds;
    trialUntilUs = 0;
    trialBy = null;
    return true;
  }

  /// A batch sent here came to a verdict (passed or red): whatever its
  /// failures before, the node works. True when there was anything to lift.
  bool noteVerdict() {
    if (infraStreak == 0 && quarantineLevel == 0 && trialBy == null) {
      return false;
    }
    infraStreak = 0;
    infraWhy = null;
    infraJobs = <String>[];
    quarantineLevel = 0;
    quarantineUntilUs = 0;
    trialUntilUs = 0;
    trialBy = null;
    return true;
  }

  /// Takes the trial batch for [by] when the rest is over and no trial is
  /// out: at most one at a time for every scheduler of the machine
  /// (called under the record's write lock, [SchedRemoteNodeStore.update]).
  bool claimTrial(String by, {required int nowUs}) {
    if (quarantineAt(nowUs)?.state != SchedQuarantineState.trialOpen) {
      return false;
    }
    trialBy = by;
    trialUntilUs = nowUs + kSchedQuarantineTrialFor.inMicroseconds;
    return true;
  }

  /// The trial batch [by] took ended with no word on the node (cancelled,
  /// busy, refused for memory): the next one may go.
  void releaseTrial(String by) {
    if (trialBy != by) return;
    trialBy = null;
    trialUntilUs = 0;
  }
}

/// How many infra failures in a row (from at least two jobs) quarantine a
/// node ([SchedRemoteNodeState.noteInfra]). Replayed over the 7-day journals
/// of 2026-12-08: wight-win (345 of 353 batches infra) is caught within its
/// first three; self-linux and self-mac (105 and 36 infra of 2892 and 1577)
/// never are -- their failures do not come three in a row from two jobs.
const int kSchedQuarantineAfter = 3;

/// The first quarantine's rest; each one in a row doubles it, up to
/// [kSchedQuarantineMax].
const Duration kSchedQuarantineFor = Duration(minutes: 10);

/// The longest rest: a node that keeps failing gets a trial batch this
/// often (the 6 hours a machine failure rested before).
const Duration kSchedQuarantineMax = Duration(hours: 6);

/// How long a claimed trial batch keeps others from sending another when
/// its scheduler never reports back (gone with it): longer than any
/// prepare (worker_prepare.sh: native libraries up to 90 minutes).
const Duration kSchedQuarantineTrialFor = Duration(hours: 2);

/// The rest of quarantine number [level] (>= 1) in a row.
Duration schedQuarantineFor(int level, {Duration base = kSchedQuarantineFor}) {
  int us = base.inMicroseconds;
  for (int i = 1; i < level && us < kSchedQuarantineMax.inMicroseconds; i++) {
    us *= 2;
  }
  return Duration(microseconds: min(us, kSchedQuarantineMax.inMicroseconds));
}

enum SchedQuarantineState {
  /// Takes no batch until quarantineUntilUs.
  resting,

  /// Its rest is over: the next batch (one unit) is the trial.
  trialOpen,

  /// A trial batch is out: no other batch until it ends.
  trialOut,
}

/// A quarantined node: where it stands and the line `--status` shows.
class SchedQuarantine {
  const SchedQuarantine(this.state, this.why);

  final SchedQuarantineState state;
  final String why;

  /// No batch may go there now.
  bool get closed => state != SchedQuarantineState.trialOpen;
}

String _clock(int us) {
  final DateTime t = DateTime.fromMicrosecondsSinceEpoch(us);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} '
      '${two(t.hour)}:${two(t.minute)}';
}

/// The record of one remote node ([node] at [address]) under [dir]
/// (<heavyDir>/remote-nodes).
class SchedRemoteNodeStore {
  SchedRemoteNodeStore(this.dir, {required this.node, required String address})
    : key = schedRemoteSlotKey(node, address, '');

  final Directory dir;
  final String node;
  final String key;

  late final SchedMachineRecord _record = SchedMachineRecord(
    '${dir.path}/$key',
  );
  File get _writeLock => File('${dir.path}/$key.write.lock');
  File get _probeLock => File('${dir.path}/$key.probe.lock');

  RandomAccessFile? _probing;

  /// The newest state and its sequence number (0: none yet).
  ({int seq, SchedRemoteNodeState state}) read() {
    final ({int seq, Object? data})? r = _record.read();
    return (seq: r?.seq ?? 0, state: SchedRemoteNodeState.fromJson(r?.data));
  }

  /// Applies [change] to the newest state under the write lock and writes
  /// it; returns what was written. Synchronous: the lock is never held
  /// across an await.
  ({int seq, SchedRemoteNodeState state}) update(
    void Function(SchedRemoteNodeState state) change,
  ) {
    dir.createSync(recursive: true);
    final RandomAccessFile gate = _writeLock.openSync(mode: FileMode.append);
    try {
      gate.lockSync(FileLock.blockingExclusive);
      final SchedRemoteNodeState s = read().state;
      change(s);
      s.node = node;
      final int seq = _record.write(s.toJson());
      return (seq: seq, state: s);
    } finally {
      gate.closeSync();
    }
  }

  /// Takes the probe lock at once, or false while another scheduler (here
  /// or in this process) probes the node.
  bool tryProbe() {
    if (_probing != null) return false;
    dir.createSync(recursive: true);
    final String k = schedLockKey(_probeLock);
    if (schedProcessLocks.containsKey(k)) return false;
    final RandomAccessFile? raf = schedTryLock(_probeLock);
    if (raf == null) return false;
    schedProcessLocks[k] = this;
    _probing = raf;
    return true;
  }

  /// Lets the probe lock go.
  void probeDone() {
    final RandomAccessFile? raf = _probing;
    if (raf == null) return;
    _probing = null;
    schedProcessLocks.remove(schedLockKey(_probeLock));
    raf.closeSync();
  }
}

/// What the node records under [dir] (<heavyDir>/remote-nodes) hold
/// against their nodes as of [nowUs], for `heavy.dart --stats`: node ->
/// its quarantine ([SchedRemoteNodeState.quarantineAt]) or the infra
/// failures in a row it has had since its last verdict. Nodes with
/// nothing against them are left out.
Map<String, String> schedNodeHealthNow(Directory dir, {required int nowUs}) {
  final Map<String, String> out = <String, String>{};
  final List<FileSystemEntity> files;
  try {
    files = dir.listSync(followLinks: false);
  } on FileSystemException {
    return out;
  }
  for (final FileSystemEntity f in files) {
    final String name = f.uri.pathSegments.last;
    if (!name.endsWith('.a.json')) continue;
    final String stem = f.path.substring(0, f.path.length - '.a.json'.length);
    final SchedRemoteNodeState s = SchedRemoteNodeState.fromJson(
      SchedMachineRecord(stem).read()?.data,
    );
    final String who =
        s.node ?? name.substring(0, name.length - '.a.json'.length);
    final SchedQuarantine? q = s.quarantineAt(nowUs);
    if (q != null) {
      out[who] = q.why;
    } else if (s.infraStreak > 0) {
      out[who] =
          '${s.infraStreak} infra failure(s) in a row'
          '${s.infraWhy == null ? '' : ' (last: ${s.infraWhy})'}';
    }
  }
  return out;
}
