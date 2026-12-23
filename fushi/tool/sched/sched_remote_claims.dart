// Which scheduler on this machine uses a remote slot, and the slot's lock
// state: one record per remote checkout for the whole machine.
//
// Every scheduler daemon of this machine -- the shared one and each
// checkout's private one (sched_launch.dart schedScope) -- drives the same
// remote nodes. The remote lock (worker_slot.sh / the shim's `lock`) knows
// one owner, a tenure id. Before generation 29 each daemon kept its own
// tenure per slot in memory, took every slot of a node on submission
// (prefetch) and kept it for kSchedRemoteIdleRelease after its last batch:
// every other daemon here met those slots `busy: in use by dist_test run
// <id> (between steps ...)` and backed off as if another machine's long run
// held them (2026-12-04: 51 of the 58 tenures the shared daemon met busy
// were private daemons of this machine; one was met 55 times, self-mac's
// two slots ran 2 % of the time). Local capacity was already shared
// through the grant and slot files in the heavy directory; the remote
// slots were not.
//
// Now the slot's state lives here, under <heavyDir>/<kSchedRemoteSlotsDir>/,
// and nowhere else:
//   <key>.{a,b}.json
//               the record ([SchedRemoteSlotRecord], two copies:
//               sched_machine_record.dart, so a crash mid-write never loses
//               the tenure): the tenure the
//               machine's lock on the slot goes under, whether it is held,
//               what was pushed and prepared there, when it was last
//               used, and who uses it now / used it last.
//   <key>.unsettled.{a,b}.json
//               [SchedRemoteSlotRecord.unsettled], in a record of its
//               own: a daemon of generation 37 or older writes the slot's
//               record back whole with only the keys it knows, which would
//               wipe it (review of #5028); those daemons never open this
//               one. Written by the claim holder with the record.
//   <key>.lock  an exclusive OS lock held by the scheduler that uses the
//               slot right now ([SchedRemoteSlotClaim.tryClaim]): from the
//               take of a batch until its end, or for one prefetch push or
//               one release. Never held between batches, so another
//               scheduler here can use a slot the moment a batch ends --
//               under the same tenure, which the remote lock already names.
//               A scheduler that dies lets the OS lock go with it; nothing
//               on this machine waits for a heartbeat to go stale.
// Only the claim holder writes the record, and it reads it only after
// claiming, so what it goes by is never written under it. Anyone else
// reads it for advice only (who uses the slot, whether it is locked, for
// the idle release, which claims before it acts).

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;

import 'sched_launch.dart' show schedLockKey, schedProcessLocks, schedTryLock;
import 'sched_machine_record.dart';

/// The directory of the records under the heavy directory. Generation 31
/// moved it from `remote-slots`: its schedulers take a lock with consent
/// to hand it over between batches (worker_slot.sh `handover`) and send
/// every shim step as `as <tenure> <verb>`, so a step never runs on a
/// checkout another machine took over meanwhile. An older scheduler of
/// this machine sharing the tenure would send plain steps, which a shim
/// accepts on any owner's lock: the two generations keep separate records
/// (and so separate tenures) and meet each other as busy until the older
/// ones are gone. (BUG-5831, 2026-12-04.)
const String kSchedRemoteSlotsDir = 'remote-slots-2';

/// The machine's remote slot records, for one scheduler ([owner]).
class SchedRemoteClaims {
  SchedRemoteClaims(this.dir, {required this.owner, Random? random})
    : token = _token(random ?? Random.secure());

  /// <heavyDir>/[kSchedRemoteSlotsDir].
  final Directory dir;

  /// Who this scheduler is, for the record (`scheduler pid 1234
  /// (sched-dev/abc)`): what another scheduler here says when it finds the
  /// slot in use.
  final String owner;

  /// This scheduler instance among all that ever used a slot: the record's
  /// [SchedRemoteSlotRecord.userToken].
  final String token;

  static String _token(Random r) => List<String>.generate(
    4,
    (_) => r.nextInt(0x10000).toRadixString(16).padLeft(4, '0'),
  ).join();

  /// The claim of the remote checkout [checkout] on [host] (one slot of
  /// node [node]).
  SchedRemoteSlotClaim slot({
    required String node,
    required String host,
    required String checkout,
  }) => SchedRemoteSlotClaim._(this, schedRemoteSlotKey(node, host, checkout));

  /// Drops the record of a checkout that is gone for good with its machine
  /// (a cloud machine's, sched_remote_cloud.dart).
  void forget({
    required String node,
    required String host,
    required String checkout,
  }) {
    final String key = schedRemoteSlotKey(node, host, checkout);
    if (!dir.existsSync()) return;
    for (final File f in dir.listSync().whereType<File>()) {
      if (!f.uri.pathSegments.last.startsWith('$key.')) continue;
      try {
        f.deleteSync();
      } on FileSystemException {
        // Still open here or elsewhere: a few bytes stay.
      }
    }
  }
}

/// The file name stem of a remote checkout's record: the node's name for
/// people, a hash of where the checkout is for identity (two configs naming
/// one machine differently still share it; one name reused for another
/// machine does not).
String schedRemoteSlotKey(String node, String host, String checkout) {
  final String safe = node.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
  final String where = sha256
      .convert(utf8.encode('$host\n$checkout'))
      .toString()
      .substring(0, 12);
  return '$safe-$where';
}

/// What a slot's unsettled record's stem adds to its record's
/// (`<key>.unsettled.{a,b}.json`, see the file comment).
const String kSchedSlotUnsettledStem = '.unsettled';

/// One remote checkout's record ([SchedRemoteClaims]).
class SchedRemoteSlotRecord {
  const SchedRemoteSlotRecord({
    this.tenure,
    this.held = false,
    this.confirmedMs,
    this.have = const <String>{},
    this.warm,
    this.scripts,
    this.usedAtMs,
    this.user,
    this.userToken,
    this.inUse = false,
    this.handover = false,
    this.unsettled,
  });

  /// The run id this machine's lock on the slot goes under (kept when the
  /// lock is found lost, so taking it again never meets this machine's own
  /// earlier lock as someone else's).
  final String? tenure;

  /// The lock is held under [tenure], as far as this machine knows.
  final bool held;

  /// When the remote lock was last confirmed (taken, refreshed, a step that
  /// checked its owner).
  final int? confirmedMs;

  /// Commits pushed to the slot under [tenure].
  final Set<String> have;

  /// The commit checked out and prepared there.
  final String? warm;

  /// The trusted worker-files version the take pinned.
  final String? scripts;

  /// When a scheduler last let the slot go.
  final int? usedAtMs;

  /// Who uses the slot now ([inUse]) or used it last
  /// ([SchedRemoteClaims.owner]); [userToken]: the
  /// [SchedRemoteClaims.token] of the scheduler that used it last (a batch
  /// or a push).
  final String? user;
  final String? userToken;

  /// Written as true while [user] holds the claim; whether it really still
  /// does is the OS lock's to say, never this flag's.
  final bool inUse;

  /// The lock was taken with consent to hand it over between batches
  /// (worker_slot.sh `handover`): a shim gets every step as `as <tenure>`.
  final bool handover;

  /// Set when a remote step on the slot ended without this machine knowing
  /// that its far end did (the connection lost, the remote process ended
  /// by a signal, a kill that was not confirmed): which scheduler, which
  /// step, why. What it started may still run there, under the same
  /// tenure, so no scheduler here sends the slot anything until a take
  /// has ended it (a reclaim, SshSchedRemote._take), which clears this.
  /// Without it the claim let go at the batch's end handed the slot to the
  /// next batch -- this scheduler's or another one's here -- while the
  /// last one still ran there (BUG-5973, BUG-5980).
  final String? unsettled;

  static const SchedRemoteSlotRecord empty = SchedRemoteSlotRecord();

  /// This record with [why] as its [unsettled].
  SchedRemoteSlotRecord withUnsettled(String? why) => SchedRemoteSlotRecord(
    tenure: tenure,
    held: held,
    confirmedMs: confirmedMs,
    have: have,
    warm: warm,
    scripts: scripts,
    usedAtMs: usedAtMs,
    user: user,
    userToken: userToken,
    inUse: inUse,
    handover: handover,
    unsettled: why,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'tenure': tenure,
    'held': held,
    'confirmedMs': confirmedMs,
    'have': (have.toList()..sort()),
    'warm': warm,
    'scripts': scripts,
    'usedAtMs': usedAtMs,
    'user': user,
    'userToken': userToken,
    'inUse': inUse,
    'handover': handover,
    'unsettled': unsettled,
  };

  /// [empty] for anything unreadable: a slot nobody knows anything about
  /// is cold and unlocked, which a take sets right.
  static SchedRemoteSlotRecord fromJson(Object? data) {
    if (data is! Map) return empty;
    String? str(String k) => data[k] is String ? data[k] as String : null;
    int? integer(String k) => data[k] is int ? data[k] as int : null;
    return SchedRemoteSlotRecord(
      tenure: str('tenure'),
      held: data['held'] == true && str('tenure') != null,
      confirmedMs: integer('confirmedMs'),
      have: <String>{
        if (data['have'] is List)
          for (final Object? c in data['have'] as List<Object?>)
            if (c is String) c,
      },
      warm: str('warm'),
      scripts: str('scripts'),
      usedAtMs: integer('usedAtMs'),
      user: str('user'),
      userToken: str('userToken'),
      inUse: data['inUse'] == true,
      handover: data['handover'] == true,
      unsettled: str('unsettled'),
    );
  }
}

/// One remote checkout's record and claim, as one scheduler sees them.
class SchedRemoteSlotClaim {
  SchedRemoteSlotClaim._(this.claims, this.key);

  final SchedRemoteClaims claims;
  final String key;

  File get _lock => File('${claims.dir.path}/$key.lock');
  late final SchedMachineRecord _record = SchedMachineRecord(
    '${claims.dir.path}/$key',
  );
  late final SchedMachineRecord _unsettled = SchedMachineRecord(
    '${claims.dir.path}/$key$kSchedSlotUnsettledStem',
  );

  RandomAccessFile? _held;

  /// The claim's lock file (tests: another process holding it).
  String get lockPath => _lock.path;

  /// This scheduler holds the claim now.
  bool get claimed => _held != null;

  /// Takes the claim at once, or false while another scheduler (another
  /// process, or another claim object in this one: config reload, tests)
  /// holds it.
  bool tryClaim() {
    if (_held != null) return true;
    claims.dir.createSync(recursive: true);
    final String k = schedLockKey(_lock);
    if (schedProcessLocks.containsKey(k)) return false;
    final RandomAccessFile? raf = schedTryLock(_lock);
    if (raf == null) return false;
    schedProcessLocks[k] = this;
    _held = raf;
    return true;
  }

  /// Lets the claim go (the record stays).
  void unclaim() {
    final RandomAccessFile? raf = _held;
    if (raf == null) return;
    _held = null;
    schedProcessLocks.remove(schedLockKey(_lock));
    raf.closeSync();
  }

  /// Who else uses the slot right now, or null when nobody does (or this
  /// scheduler does).
  String? usedElsewhere() {
    if (_held != null) return null;
    final Object? owner = schedProcessLocks[schedLockKey(_lock)];
    if (owner == null) {
      if (!_lock.existsSync()) return null;
      final RandomAccessFile? probe = schedTryLock(_lock);
      if (probe != null) {
        probe.closeSync();
        return null;
      }
    }
    return read().user ?? 'another scheduler on this machine';
  }

  /// The record ([SchedRemoteSlotRecord.empty] when there is none), its
  /// [SchedRemoteSlotRecord.unsettled] from its own record (from the
  /// slot's, for one written before it had one).
  SchedRemoteSlotRecord read() {
    final SchedRemoteSlotRecord r = SchedRemoteSlotRecord.fromJson(
      _record.read()?.data,
    );
    final Object? side = _unsettled.read()?.data;
    if (side is! Map) return r;
    final Object? why = side['unsettled'];
    return r.withUnsettled(why is String ? why : null);
  }

  /// Replaces the record; only while [claimed]. Keys a newer generation
  /// wrote there are kept (schedKeepUnknown).
  void write(SchedRemoteSlotRecord record) {
    if (_held == null) {
      throw StateError('remote slot record $key written without its claim');
    }
    final Map<String, Object?> main = schedKeepUnknown(
      _record.read()?.data,
      record.toJson(),
    )..remove('unsettled');
    _record.write(main);
    _unsettled.write(
      schedKeepUnknown(_unsettled.read()?.data, <String, Object?>{
        'unsettled': record.unsettled,
      }),
    );
  }
}
