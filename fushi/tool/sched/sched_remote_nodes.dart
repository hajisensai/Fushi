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
//   <key>.health.{a,b}.json
//                     its infra streak, quarantine and trial
//                     ([SchedRemoteNodeState.healthToJson]): a record of
//                     their own, because a daemon of generation 37 or
//                     older reads the node's record and writes it back
//                     whole with only the keys it knows -- kept there,
//                     the quarantine would be wiped by every such write
//                     (review of #5028). Those daemons never open this
//                     one. Both are written under the same write lock;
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

  /// SchedProbe.ownPlatformOnly of the last probe.
  bool ownPlatformOnly = false;

  /// What its last probe that said so found it would have available with
  /// no fushi work on it (SchedProbe.memIdleMb), and when that probe came
  /// back: the node's room (sched_model.dart schedRemoteRoomMb) goes by it
  /// while it is fresh (kSchedMemIdleFresh). A record an older scheduler
  /// wrote last keeps the value it does not know of without renewing it, so
  /// the time is what tells it is stale.
  int? memIdleMb;
  int memIdleUs = 0;

  /// SchedProbe.loadMilli, and when it was said.
  int? loadMilli;
  int loadUs = 0;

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

  /// Test batches sent here that ran no test (SchedRemoteFailureKind
  /// .noEvents) since the last verdict; [kSchedNoEventsQuarantineAfter]
  /// quarantine the node (BUG-6029).
  int noEventsStreak = 0;

  /// Quarantines in a row (0: not quarantined), when the current one took
  /// effect, and until when it rests the node ([schedQuarantineFor] of the
  /// level).
  int quarantineLevel = 0;
  int quarantineSinceUs = 0;
  int quarantineUntilUs = 0;

  /// The trial batch sent once the rest ended: who holds it ([trialBy]) and
  /// until when the claim stands if its scheduler never reports back.
  int trialUntilUs = 0;
  String? trialBy;

  /// Capabilities a batch showed it to lack whatever its probe said
  /// (SchedRemoteFailureKind.lacks), and until when that stands
  /// ([kSchedLackingFor]).
  Map<String, int> lackingUntilUs = <String, int>{};

  /// What it lacks so as of [nowUs].
  Set<String> lackingAt(int nowUs) => <String>{
    for (final MapEntry<String, int> e in lackingUntilUs.entries)
      if (e.value > nowUs) e.key,
  };

  void noteLacking(Set<String> capabilities, {required int nowUs}) {
    lackingUntilUs = <String, int>{
      for (final String c in lackingAt(nowUs)) c: lackingUntilUs[c]!,
      for (final String c in capabilities)
        c: nowUs + kSchedLackingFor.inMicroseconds,
    };
  }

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
    'ownPlatformOnly': ownPlatformOnly,
    'memIdleMb': memIdleMb,
    'memIdleUs': memIdleUs,
    'loadMilli': loadMilli,
    'loadUs': loadUs,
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
    'cannotPrepareUntilUs': cannotPrepareUntilUs,
  };

  /// The node's health -- infra streak, quarantine, trial -- for its own
  /// record (`<key>.health`, see the file comment).
  Map<String, Object?> healthToJson() => <String, Object?>{
    'infraStreak': infraStreak,
    'infraWhy': infraWhy,
    'infraJobs': infraJobs,
    'noEventsStreak': noEventsStreak,
    'quarantineLevel': quarantineLevel,
    'quarantineSinceUs': quarantineSinceUs,
    'quarantineUntilUs': quarantineUntilUs,
    'trialUntilUs': trialUntilUs,
    'trialBy': trialBy,
    'lackingUntilUs': lackingUntilUs,
  };

  /// A fresh state ([SchedRemoteNodeState.new]) for anything unreadable.
  /// [health]: the node's health record; none (written before it had one)
  /// reads the health keys from [data].
  static SchedRemoteNodeState fromJson(Object? data, {Object? health}) {
    final SchedRemoteNodeState s = SchedRemoteNodeState();
    final Object? h = health is Map ? health : data;
    if (h is Map) {
      String? hs(String k) => h[k] is String ? h[k] as String : null;
      int hi(String k) => h[k] is int ? h[k] as int : 0;
      s
        ..infraStreak = hi('infraStreak')
        ..infraWhy = hs('infraWhy')
        ..infraJobs = <String>[
          if (h['infraJobs'] is List)
            for (final Object? e in h['infraJobs'] as List<Object?>)
              if (e is String) e,
        ]
        ..noEventsStreak = hi('noEventsStreak')
        ..quarantineLevel = hi('quarantineLevel')
        ..quarantineSinceUs = hi('quarantineSinceUs')
        ..quarantineUntilUs = hi('quarantineUntilUs')
        ..trialUntilUs = hi('trialUntilUs')
        ..trialBy = hs('trialBy')
        ..lackingUntilUs = _times(h['lackingUntilUs']);
    }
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
      ..ownPlatformOnly = data['ownPlatformOnly'] == true
      ..memIdleMb = data['memIdleMb'] is int ? data['memIdleMb'] as int : null
      ..memIdleUs = integer('memIdleUs')
      ..loadMilli = data['loadMilli'] is int ? data['loadMilli'] as int : null
      ..loadUs = integer('loadUs')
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
      ..cannotPrepareUntilUs = _times(data['cannotPrepareUntilUs']);
    // A record that never had a probe keeps saying so.
    if (s.probedUs == 0 && s.unhealthyWhy == null) {
      s.unhealthyWhy = 'not probed yet';
    }
    return s;
  }

  static Map<String, int> _times(Object? data) => <String, int>{
    if (data is Map)
      for (final MapEntry<Object?, Object?> e in data.entries)
        if (e.key is String && e.value is int)
          e.key! as String: e.value! as int,
  };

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

  /// A batch sent here at [startedUs] ended in an infra failure that is no
  /// fault of other work there (sched_daemon.dart _remoteFailed: not busy,
  /// taken, leftovers or memory). [job] identifies the job across the
  /// schedulers of this machine; [machine]: the machine itself refuses it
  /// (a prepare: distMachineFailureLine; a test batch that ran no test:
  /// distNodeRefusalLine), which quarantines at once; [noEvents]: a test
  /// batch that ran no test for no reason it said, which quarantines the
  /// node at the [kSchedNoEventsQuarantineAfter]th since a verdict.
  /// Returns true when this put the node in (or back into) quarantine.
  ///
  /// A batch sent before the current quarantine took effect adds to the
  /// streak and nothing more: it failed with the others of its moment, and
  /// those already quarantined the node. Only a batch sent since -- the
  /// trial -- that fails says the node failed again, and doubles the rest
  /// (review of #5028: six batches out at once that lost their connection
  /// together took the rest from 10 minutes to the 6-hour cap at one
  /// stroke, and the Mac-only suites went NOT RUN).
  bool noteInfra(
    String why, {
    required String job,
    required int nowUs,
    required int startedUs,
    bool machine = false,
    bool noEvents = false,
    Duration base = kSchedQuarantineFor,
  }) {
    infraStreak++;
    infraWhy = why;
    if (noEvents) noEventsStreak++;
    if (!infraJobs.contains(job)) {
      infraJobs = <String>[...infraJobs, job];
      if (infraJobs.length > kSchedQuarantineAfter) infraJobs.removeAt(0);
    }
    if (quarantineLevel > 0 && startedUs < quarantineSinceUs) return false;
    final bool due =
        machine ||
        noEventsStreak >= kSchedNoEventsQuarantineAfter ||
        // On trial or resting already: whatever failed now, the node has
        // not come to a verdict since it was quarantined.
        quarantineLevel > 0 ||
        (infraStreak >= kSchedQuarantineAfter && infraJobs.length >= 2);
    if (!due) return false;
    quarantineLevel++;
    quarantineSinceUs = nowUs;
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
    noEventsStreak = 0;
    infraWhy = null;
    infraJobs = <String>[];
    quarantineLevel = 0;
    quarantineSinceUs = 0;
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

  /// Lets a trial go whose scheduler is gone ([alive] of the name
  /// [schedTrialClaim] put in [trialBy]; asked only while the trial is
  /// out): nobody is left to report how it went, and the node would stay
  /// off for [kSchedQuarantineTrialFor] (BUG-6929). True when it did.
  bool dropDeadTrial(bool Function(String issuer) alive, {required int nowUs}) {
    final String? issuer = schedTrialIssuer(trialBy);
    if (issuer == null ||
        quarantineAt(nowUs)?.state != SchedQuarantineState.trialOut ||
        alive(issuer)) {
      return false;
    }
    trialBy = null;
    trialUntilUs = 0;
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

/// What [SchedRemoteNodeState.trialBy] says of a trial of [by]: with
/// [issuer], the file its scheduler holds locked for as long as it runs
/// (`grant-<tag>.alive`). In the claim itself, not a key of its own: an
/// older scheduler rewrites the claim but would keep a key it does not
/// know, and leave the name of someone else beside its own claim.
String schedTrialClaim(String by, {required String issuer}) => '$by [$issuer]';

/// The file name [schedTrialClaim] put in [trialBy]; null for a claim
/// without one (an older scheduler's: it stands until its time is up).
String? schedTrialIssuer(String? trialBy) => trialBy == null
    ? null
    : RegExp(r' \[(grant-[^\]/\\]+\.alive)\]$').firstMatch(trialBy)?.group(1);

/// How many infra failures in a row (from at least two jobs) quarantine a
/// node ([SchedRemoteNodeState.noteInfra]). Replayed over the 7-day journals
/// of 2026-12-08: wight-win (345 of 353 batches infra) is caught within its
/// first three; self-linux and self-mac (105 and 36 infra of 2892 and 1577)
/// never are -- their failures do not come three in a row from two jobs.
const int kSchedQuarantineAfter = 3;

/// How many test batches in a row that ran no test (no verdict between)
/// quarantine a node, whatever the jobs and whatever the cause
/// ([SchedRemoteNodeState.noteInfra], BUG-6029): one may be the snapshot's
/// (its units go elsewhere and say so there), two in a row is the node.
const int kSchedNoEventsQuarantineAfter = 2;

/// How long a node is taken to lack what a batch showed it to lack against
/// its own probe: a day, after which it is tried again (its owner may have
/// put it right).
const Duration kSchedLackingFor = Duration(hours: 24);

/// The first quarantine's rest; each one in a row doubles it, up to
/// [kSchedQuarantineMax].
const Duration kSchedQuarantineFor = Duration(minutes: 10);

/// The longest rest: a node that keeps failing gets a trial batch this
/// often (the 6 hours a machine failure rested before).
const Duration kSchedQuarantineMax = Duration(hours: 6);

/// How long a claimed trial batch keeps others from sending another when
/// its scheduler never reports back and does not show it is gone
/// ([SchedRemoteNodeState.dropDeadTrial]): longer than any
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

/// What a node's health record's stem adds to its record's
/// (`<key>.health.{a,b}.json`, see the file comment).
const String kSchedNodeHealthStem = '.health';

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
  late final SchedMachineRecord _health = SchedMachineRecord(
    '${dir.path}/$key$kSchedNodeHealthStem',
  );
  File get _writeLock => File('${dir.path}/$key.write.lock');
  File get _probeLock => File('${dir.path}/$key.probe.lock');

  RandomAccessFile? _probing;

  /// The newest state and its sequence number (0: none yet).
  ({int seq, SchedRemoteNodeState state}) read() {
    final ({int seq, Object? data})? r = _record.read();
    final ({int seq, Object? data})? h = _health.read();
    return (
      // Every update writes both: the node's record's number moves on with
      // either.
      seq: r?.seq ?? 0,
      state: SchedRemoteNodeState.fromJson(r?.data, health: h?.data),
    );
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
      final Object? before = _record.read()?.data;
      final Object? healthBefore = _health.read()?.data;
      final SchedRemoteNodeState s = SchedRemoteNodeState.fromJson(
        before,
        health: healthBefore,
      );
      change(s);
      s.node = node;
      // The health keys a record written before the split still carries
      // are its health record's now.
      final Map<String, Object?> main = schedKeepUnknown(before, s.toJson())
        ..removeWhere((String k, Object? _) => s.healthToJson().containsKey(k));
      _health.write(schedKeepUnknown(healthBefore, s.healthToJson()));
      return (seq: _record.write(main), state: s);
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
    if (!name.endsWith('.a.json') ||
        name.endsWith('$kSchedNodeHealthStem.a.json')) {
      continue;
    }
    final String stem = f.path.substring(0, f.path.length - '.a.json'.length);
    final SchedRemoteNodeState s = SchedRemoteNodeState.fromJson(
      SchedMachineRecord(stem).read()?.data,
      health: SchedMachineRecord('$stem$kSchedNodeHealthStem').read()?.data,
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
