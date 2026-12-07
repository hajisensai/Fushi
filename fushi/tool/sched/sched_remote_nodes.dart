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
// (2026-12-04, review of #4869.)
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

import 'sched_launch.dart' show schedLockKey, schedProcessLocks, schedTryLock;
import 'sched_machine_record.dart';
import 'sched_remote_claims.dart' show schedRemoteSlotKey;
import 'sched_worker_scripts.dart' show SchedWorkerScripts;

/// A remote node as this machine knows it. Times are microseconds since
/// the epoch.
class SchedRemoteNodeState {
  SchedRemoteNodeState();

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

  /// A prepare hit distMachineFailureLine: why, and until when.
  String? machineWhy;
  int machineUntilUs = 0;

  /// Its worker found the machine short of memory: what it said, until
  /// when the node takes nothing, and how many in a row.
  String? memShortWhy;
  int memShortUntilUs = 0;
  int memShortStreak = 0;

  /// How many units the batch it last refused for memory had (0: none
  /// since a batch last ran there): its next batch takes at most half
  /// (SchedNode.memShortUnits, sched_policy.dart _cut).
  int memShortUnits = 0;

  /// Prepare keys it failed to prepare, and until when.
  Map<String, int> cannotPrepareUntilUs = <String, int>{};

  Map<String, Object?> toJson() => <String, Object?>{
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
    'machineWhy': machineWhy,
    'machineUntilUs': machineUntilUs,
    'memShortWhy': memShortWhy,
    'memShortUntilUs': memShortUntilUs,
    'memShortStreak': memShortStreak,
    'memShortUnits': memShortUnits,
    'cannotPrepareUntilUs': cannotPrepareUntilUs,
  };

  /// A fresh state ([SchedRemoteNodeState.new]) for anything unreadable.
  static SchedRemoteNodeState fromJson(Object? data) {
    final SchedRemoteNodeState s = SchedRemoteNodeState();
    if (data is! Map) return s;
    String? str(String k) => data[k] is String ? data[k] as String : null;
    int integer(String k) => data[k] is int ? data[k] as int : 0;
    s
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
      ..machineWhy = str('machineWhy')
      ..machineUntilUs = integer('machineUntilUs')
      ..memShortWhy = str('memShortWhy')
      ..memShortUntilUs = integer('memShortUntilUs')
      ..memShortStreak = integer('memShortStreak')
      ..memShortUnits = integer('memShortUnits')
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
}

/// The record of one remote node ([node] at [address]) under [dir]
/// (<heavyDir>/remote-nodes).
class SchedRemoteNodeStore {
  SchedRemoteNodeStore(
    this.dir, {
    required String node,
    required String address,
  }) : key = schedRemoteSlotKey(node, address, '');

  final Directory dir;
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
