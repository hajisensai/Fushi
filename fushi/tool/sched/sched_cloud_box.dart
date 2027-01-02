// The mailbox between this machine's scheduler and a Claude cloud machine
// (docs/agent/cloud-units.md): a git repository both can reach. A cloud
// machine takes no incoming connection and reaches out only through a proxy,
// so ssh -- what every other remote node is driven over -- cannot get there;
// a push from each side and a poll on the other can.
//
// Up to four branches per machine <k>, each written by one side only and always
// replaced whole, so nobody merges anything and a lost or repeated push does
// no harm. The commits have no parent, but for the snapshot's
// ([CloudBox.publishSnapshot]):
//
//   claude/cloud-<k>-in     the scheduler's: `state.json` = what it wants to
//                           run right now ([CloudIn]), `<call>/cmd` and
//                           `<call>/stdin` of each call. A call that is no
//                           longer listed is over or was given up: the
//                           machine ends it.
//   claude/cloud-<k>-code   the scheduler's: the tree of the snapshot the
//                           machine is to fetch.
//   claude/cloud-<k>-guest  the same of another repository (sched_work.dart
//                           SchedGuestWork).
//   claude/cloud-<k>-out    the machine's: `state.json` = who it is and how
//                           its calls ended ([CloudOut]), `<call>/000001.o`
//                           ... the output so far (`.o` stdout, `.e`
//                           stderr), cut at line ends.
//
// `claude/` because a routine may push only to branches of that prefix
// unless its owner allows more.
//
// Every scheduler with this mailbox uses the same machines (BUG-7018): the
// owner's, and that of each cloud session that writes code
// (tool/cloud_session/), which sits at a desk of its own. There is one machine
// <k> with one `out` branch for all of them. What a scheduler writes is its
// own: a desk's is `claude/cloud-<desk>-<k>-in`, `-code` and `-guest`. The
// machine reads every inbox of its number; who works on its checkout is for
// the checkout's lock to say (dist_test/worker_slot.sh), as on any machine
// that two others drive over ssh. A machine that starts takes the place that
// was asked for first.
//
// So whoever may write here can say how a test ended, which the owner's
// machine may post as a commit status (sched_remote_cloud.dart
// SchedCloudConfig.countForCi): the mailbox is the owner's alone, sessions
// included.
//
// What goes through it is what goes to any other remote node: the snapshot,
// uncommitted work included, never the baked secrets
// (test_flow/dist_snapshot.dart). So the repository should be private.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;

import '../disk/file_lock.dart' show tryLockFile;
import '../test_flow/git_objects.dart'
    show gitAlternateObjectsEnvironment, gitObjectsDirOf, gitObjectsEnvironment;
import '../test_flow/heavy_project_ops.dart' show kCloudGuestPackages;
import '../test_flow/step_processes.dart' show StepProcesses;
import 'sched_proc.dart' show collectDistProcess;

/// The mailbox's format. Both ends come from develop, the machine's from
/// when it was started: a machine that says another number is left alone
/// until it has gone.
const int kCloudBoxProtocol = 1;

/// A machine pushes its state at least this often: GitHub asks for no more
/// than a handful of pushes a minute to one repository, and the scheduler
/// takes a step that is silent for kDistPrepareStall (150 s) for dead.
const Duration kCloudBeat = Duration(seconds: 45);

/// No sign of a machine for this long: it is gone (paused, reclaimed).
const Duration kCloudGone = Duration(seconds: 210);

/// The same of a machine that runs nothing, and how often it looks for work:
/// GitHub recommends at most 15 reads a second and 6 pushes a minute on one
/// repository, and the machines share it. (Past the second already with six
/// of them, 31 in a minute on 2026-12-24, without a refusal.)
const Duration kCloudIdleBeat = Duration(seconds: 80);
const Duration kCloudIdleTick = Duration(seconds: 5);

/// How long a machine stays for work that is on its way to it ([CloudIn.stay])
/// each time it is told: longer than a snapshot usually takes to get there,
/// and said again while there is still such work.
const Duration kCloudStay = Duration(minutes: 5);

/// Machines one mailbox may have. With more, their reads alone (one each two
/// seconds while they work) come near GitHub's 15 a second.
const int kCloudMachinesMost = 16;

/// [guest]: like [code], for snapshots of other repositories. Of their own: a
/// snapshot goes out on top of an earlier one of the same repository, and the
/// next on `code` would have to carry this whole one again.
enum CloudLeg { inbox, code, outbox, guest }

/// The day in a desk's name ([kCloudDesk]).
String cloudDeskDay(DateTime at) =>
    at.toUtc().toIso8601String().substring(0, 10).replaceAll('-', '');

/// [desk]: the scheduler's that writes it ([kCloudDesk]); null: the owner's,
/// and the outbox of a machine, which is everybody's.
String cloudBranch(int machine, CloudLeg leg, {String? desk}) =>
    'claude/cloud-${desk == null ? '' : '$desk-'}$machine-${switch (leg) {
      CloudLeg.inbox => 'in',
      CloudLeg.code => 'code',
      CloudLeg.outbox => 'out',
      CloudLeg.guest => 'guest',
    }}';

/// Who starts machine [machine] of the pool ([CloudWanted]): one branch for all
/// schedulers, so that the mailbox itself settles which of them does.
String cloudWantedBranch(int machine) => 'claude/cloud-$machine-wanted';

/// A desk's name: the day it was made (UTC) and a random part. The day is
/// what [CloudBox.sweepDesks] goes by.
final RegExp kCloudDesk = RegExp(r'^d(\d{8})x[0-9a-f]{8}$');

/// Whether a session has written in the mailbox with [branches]: any of them
/// is named after a desk ([kCloudDesk]), whatever else is in its name.
bool cloudHasDesk(Iterable<String> branches) => branches.any(_named.hasMatch);
final RegExp _named = RegExp(r'(?:^|[/-])d\d{8}x[0-9a-f]{8}(?:[/-]|$)');

/// Every branch of the mailbox [box], as this machine's git reads it now;
/// throws [CloudBoxError]. For a question about the mailbox itself: one that is
/// worked with has a [CloudBox].
Future<List<String>> cloudBoxBranches(
  String box, {
  Duration within = const Duration(seconds: 60),
}) async {
  final String here = Directory.systemTemp.path;
  final String out = await CloudBox(
    repo: here,
    remote: box,
    scratch: Directory.systemTemp,
  ).git(<String>['ls-remote', box, 'refs/heads/*'], at: here, within: within);
  return <String>[
    for (final String line in const LineSplitter().convert(out))
      if (line.split('\t') case [_, final String ref])
        ref.trim().replaceFirst('refs/heads/', ''),
  ];
}

/// The branches of a desk are of no use this long after the day it was made:
/// a cloud session's machine has long been reclaimed. tool/cloud_session/
/// makes a session that is still there a new one well before.
const Duration kCloudDeskKept = Duration(days: 7);

/// Whose branch it is, and of which machine.
final RegExp _placeBranch = RegExp(
  r'^claude/cloud-(?:(d\d{8}x[0-9a-f]{8})-)?(\d+)-(in|code|out|guest)$',
);

/// Any branch of a desk; its day.
final RegExp _deskBranch = RegExp(r'^claude/cloud-d(\d{8})x[0-9a-f]{8}-');

/// What a cloud session at [desk] asks the owner's machine to do for it, and
/// what came of it (tool/cloud_handoff.dart).
String cloudAskBranch(String desk) => 'claude/cloud-$desk-ask';
String cloudDidBranch(String desk) => 'claude/cloud-$desk-did';

/// The desks that asked for something, among the branches [tips].
Iterable<String> cloudAskingDesks(Iterable<String> tips) sync* {
  for (final String b in tips) {
    if (!b.startsWith('claude/cloud-') || !b.endsWith('-ask')) continue;
    final String desk = b.substring(13, b.length - 4);
    if (kCloudDesk.hasMatch(desk)) yield desk;
  }
}

/// A machine's place: number [machine] of the pool.
///
/// [desk]: of the scheduler at that desk alone, which is from before the pool
/// was shared (generation 106 and older) and looks for its machine's outbox at
/// its own desk. To go once no session runs a checkout that old: a desk is kept
/// for [kCloudDeskKept].
typedef CloudPlace = ({String? desk, int machine});

/// Who used a machine last ([desk]; null: the owner's scheduler) and how long
/// ago ([ago]; zero: right now).
typedef CloudUse = ({String? desk, Duration ago});

/// A scheduler that keeps a machine between two of its batches has it to itself
/// for this long: dist_test/worker_slot.sh HOLDER_GRACE, and a little for the
/// clocks.
const Duration kCloudHeld = Duration(seconds: 130);

/// An unanswered wake is good for this long: whoever wrote it asks anew after
/// that (sched_remote_cloud.dart), or is gone, and a machine that took it up
/// would serve nobody.
const Duration kCloudWakeKept = Duration(minutes: 15);

/// The compiled native libraries a machine leaves for the others, as
/// `<crate>/<key>/...`. The key (tool/native_crates.py) covers the sources, the
/// features and the Rust toolchain; what else goes into one is the machine's
/// ([toolchain], cloud_worker.dart): a machine writes only the branch of its
/// own, and takes from any other only what it can load.
String cloudNativeBranch(String toolchain) => 'claude/cloud-native-$toolchain';

/// A set's name, `<crate>/<key>`, as worker_cache.sh takes them (check_name,
/// check_key): what a mailbox says beside these is nobody's library.
final RegExp kCloudNativeSet = RegExp(
  r'^[A-Za-z0-9_][A-Za-z0-9_-]*/[0-9a-f]{40,64}(\+[A-Za-z0-9_,]+)?$',
);

/// The copy of [branch] ([cloudNativeBranch]) in the mailbox of a provider that
/// stands in for [from]: [from]'s machines wrote it, the scheduler copies it
/// (sched_remote_cloud.dart SchedCloudNativeMirror), and nobody else writes it.
String cloudNativeMirror(String from, String branch) =>
    branch.replaceFirst('cloud-native-', 'cloud-native-from-$from-');

/// [cloudNativeBranch], and with [mirrored] a [cloudNativeMirror] too.
bool cloudIsNative(String branch, {required bool mirrored}) =>
    (mirrored ? _native : _nativeOwn).hasMatch(branch);
final RegExp _nativeOwn = RegExp(r'^claude/cloud-native-[0-9a-f]{16}$');
final RegExp _native = RegExp(
  r'^claude/cloud-native-(from-[a-z]+-)?[0-9a-f]{16}$',
);

const String kCloudStateFile = 'state.json';

/// A name for a call, a wake or a machine: safe in a path and a shell word.
final RegExp kCloudId = RegExp(r'^[0-9a-f]{16}$');

/// What the scheduler wants of one machine.
class CloudIn {
  const CloudIn({
    this.wake,
    this.wakeAtMs,
    this.guestSession,
    this.guestTools = const <String>{},
    this.calls = const <String>[],
    this.stay = Duration.zero,
    this.left = false,
    this.pooled = true,
    this.boot,
  });

  /// Its scheduler looks for the machine's word where everybody's is. False:
  /// from before the pool was shared ([CloudPlace]).
  final bool pooled;

  /// The machine ([CloudOut.boot]) that [calls] are for. A scheduler that ended
  /// leaves its last inbox behind, and the next machine at this place is not to
  /// run what is in it.
  final String? boot;

  /// Set when a machine is wanted: a fresh id for each wake. The machine
  /// that answers it ([CloudOut.wake]) is machine <k>.
  final String? wake;

  /// When it was asked for, by the scheduler's clock; null from one that does
  /// not say.
  final int? wakeAtMs;
  // The worker chooses a fresh nonce per process. Replaying old inbox
  // contents, even on the same disk, cannot trigger any installation.
  final String? guestSession;
  final Set<String> guestTools;

  Set<String> guestPackages(String session, Set<String> available) =>
      session != guestSession || !kCloudId.hasMatch(session) || left
      ? const <String>{}
      : <String>{
          for (final String tool in guestTools)
            if (!available.contains('guest-$tool') &&
                kCloudGuestPackages.containsKey(tool))
              kCloudGuestPackages[tool]!,
        };

  final List<String> calls;

  /// Work for the machine waits here or is being sent: it does not leave for
  /// lack of calls within this of reading it. A length, not a time: the two
  /// clocks need not agree.
  final Duration stay;

  /// Written by the machine itself as it leaves ([CloudBox.leave]).
  final bool left;

  String encode() => jsonEncode(<String, Object?>{
    'protocol': kCloudBoxProtocol,
    'wake': wake,
    'wakeAtMs': ?wakeAtMs,
    if (guestSession != null && guestTools.isNotEmpty) ...<String, Object?>{
      'guestSession': guestSession,
      'guestTools': guestTools.where(kCloudGuestPackages.containsKey).toList()
        ..sort(),
    },
    'calls': calls,
    if (stay > Duration.zero) 'stayMs': stay.inMilliseconds,
    if (left) 'left': true,
    if (pooled) 'pooled': true,
    'boot': ?boot,
  });

  static CloudIn? decode(String? text) {
    final Map<String, Object?>? m = _state(text);
    if (m == null || m['protocol'] != kCloudBoxProtocol) return null;
    final Object? wake = m['wake'];
    final Object? wakeAt = m['wakeAtMs'];
    final Object? session = m['guestSession'], tools = m['guestTools'];
    final Object? calls = m['calls'];
    return CloudIn(
      wake: wake is String && kCloudId.hasMatch(wake) ? wake : null,
      wakeAtMs: wakeAt is int ? wakeAt : null,
      guestSession: session is String && kCloudId.hasMatch(session)
          ? session
          : null,
      guestTools: <String>{
        if (tools is List<Object?>)
          for (final Object? name in tools)
            if (name is String && kCloudGuestPackages.containsKey(name)) name,
      },
      calls: <String>[
        if (calls is List<Object?>)
          for (final Object? c in calls)
            if (c is String && kCloudId.hasMatch(c)) c,
      ],
      stay: switch (m['stayMs']) {
        final int ms when ms > 0 => Duration(milliseconds: ms),
        _ => Duration.zero,
      },
      left: m['left'] == true,
      pooled: m['pooled'] == true,
      boot: m['boot'] is String ? m['boot'] as String : null,
    );
  }
}

/// What a machine says of itself.
class CloudOut {
  const CloudOut({
    required this.boot,
    required this.beat,
    required this.atMs,
    this.wake,
    this.closed = false,
    this.hello = const <String, String>{},
    this.exits = const <String, int?>{},
    this.leavesIn,
    this.protocol = kCloudBoxProtocol,
    this.pooled = true,
    this.wakes = const <String>{},
    this.used,
  });

  /// It reads every scheduler's inbox. False: only one's, from before the pool
  /// was shared.
  final bool pooled;

  /// Every wake it found in its inboxes: with it there, all of them are
  /// answered.
  final Set<String> wakes;

  /// Who used it last; null: nobody yet.
  final CloudUse? used;

  final int protocol;

  /// The machine's disk, by a random id kept on it: another one has none of
  /// this one's checkouts.
  final String boot;

  /// Counts up with every push.
  final int beat;

  /// The machine's clock at the push, for a reader that sees it for the
  /// first time.
  final int atMs;

  /// The wake it answers.
  final String? wake;

  /// It has ended by itself (nothing to do for a while).
  final bool closed;

  /// With nothing new it ends by itself this long after the push; null while
  /// it works, and from a machine that does not say.
  final Duration? leavesIn;

  /// What an ssh worker's probe answers (sched_remote_ssh.dart
  /// schedProbeOf).
  final Map<String, String> hello;

  /// Every call it knows of; the exit code once it is over.
  final Map<String, int?> exits;

  String encode() => jsonEncode(<String, Object?>{
    'protocol': protocol,
    'boot': boot,
    'beat': beat,
    'atMs': atMs,
    'wake': wake,
    'closed': closed,
    'leavesInMs': ?leavesIn?.inMilliseconds,
    'hello': hello,
    'exits': exits,
    if (pooled) 'pooled': true,
    if (wakes.isNotEmpty) 'wakes': wakes.toList()..sort(),
    if (used case final CloudUse u)
      'used': <String, Object?>{'desk': u.desk, 'agoMs': u.ago.inMilliseconds},
  });

  static CloudOut? decode(String? text) {
    final Map<String, Object?>? m = _state(text);
    if (m == null) return null;
    final Object? boot = m['boot'];
    final Object? beat = m['beat'];
    final Object? at = m['atMs'];
    final Object? protocol = m['protocol'];
    if (boot is! String ||
        !kCloudId.hasMatch(boot) ||
        beat is! int ||
        at is! int ||
        protocol is! int) {
      return null;
    }
    final Object? wake = m['wake'];
    final Object? hello = m['hello'];
    final Object? exits = m['exits'];
    return CloudOut(
      protocol: protocol,
      boot: boot,
      beat: beat,
      atMs: at,
      wake: wake is String ? wake : null,
      closed: m['closed'] == true,
      leavesIn: switch (m['leavesInMs']) {
        final int ms => Duration(milliseconds: ms),
        _ => null,
      },
      hello: <String, String>{
        if (hello is Map)
          for (final MapEntry<Object?, Object?> e in hello.entries)
            '${e.key}': '${e.value}',
      },
      exits: <String, int?>{
        if (exits is Map)
          for (final MapEntry<Object?, Object?> e in exits.entries)
            '${e.key}': e.value is int ? e.value! as int : null,
      },
      pooled: m['pooled'] == true,
      wakes: <String>{
        if (m['wakes'] case final List<Object?> all) ...all.whereType<String>(),
      },
      used: switch (m['used']) {
        {'desk': final String? desk, 'agoMs': final int ms} => (
          desk: desk,
          ago: Duration(milliseconds: ms),
        ),
        _ => null,
      },
    );
  }
}

Map<String, Object?>? _state(String? text) {
  if (text == null) return null;
  try {
    final Object? m = jsonDecode(text);
    return m is Map ? m.cast<String, Object?>() : null;
  } on FormatException {
    return null;
  }
}

/// What [cloudWantedBranch] says: the scheduler at [desk] (null: the owner's)
/// starts a machine there, with the wake id [wake] in its inbox, since [atMs].
/// [wake] null: it does no more.
class CloudWanted {
  const CloudWanted({
    required this.wake,
    required this.desk,
    required this.atMs,
    this.tip = '',
  });

  final String? wake;
  final String? desk;
  final int atMs;

  /// The branch's commit when this was read.
  final String tip;

  String encode() =>
      jsonEncode(<String, Object?>{'wake': ?wake, 'desk': ?desk, 'atMs': atMs});

  /// Nobody's when it cannot be read: whoever wants the machine takes it over.
  static CloudWanted decode(String? text, {required String tip}) {
    final Map<String, Object?>? m = _state(text);
    final Object? wake = m?['wake'], desk = m?['desk'], at = m?['atMs'];
    final bool good =
        wake is String &&
        kCloudId.hasMatch(wake) &&
        at is int &&
        (desk == null || (desk is String && kCloudDesk.hasMatch(desk)));
    return CloudWanted(
      wake: good ? wake : null,
      desk: good ? desk as String? : null,
      atMs: good ? at : 0,
      tip: tip,
    );
  }
}

/// A machine that is wanted and not there ([CloudBox.open]).
typedef CloudAsk = ({
  CloudPlace place,
  String wake,
  String? outTip,
  CloudOut? last,
  int? at,
});

class CloudBoxError implements Exception {
  CloudBoxError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The mailbox answered, and what it has could not be read here. Unlike a
/// mailbox that does not answer, it says nothing of the machine that spoke
/// there last.
class CloudUnread extends CloudBoxError {
  CloudUnread(super.message);
}

/// A git command of the mailbox's ended from here: its time was up
/// ([ranOut]), or nobody wanted it any more. It says nothing of what was
/// asked -- least of all that an object is not there.
class CloudBoxGaveUp extends CloudBoxError {
  CloudBoxGaveUp(super.message, {required this.ranOut});
  final bool ranOut;
}

/// The most each step of getting a snapshot ready may take
/// ([CloudBox.publishSnapshot]'s `step`), before anything of it is sent: all
/// of them seconds at most, and each below kDistPushStall (120 s), which is
/// for the sending alone. So a step that hangs is named, not called a push
/// that stalled (BUG-6923).
const Duration kCloudAskLimit = Duration(seconds: 90);
const Duration kCloudBaseLimit = Duration(seconds: 60);
const Duration kCloudCheckLimit = Duration(seconds: 60);

/// Files a partial clone has yet to download itself: as long as it takes, but
/// not without a word for this long.
const Duration kCloudFillLimit = Duration(minutes: 15);
const Duration kCloudFillSilence = Duration(seconds: 90);

/// The snapshot did not get to the mailbox: this machine's network or the
/// mailbox's host. No fault of the machine it was meant for, nor of what was
/// to run there.
class CloudNotSent extends CloudBoxError {
  CloudNotSent(super.message);
}

/// How a `git push` through the mailbox exits that ended in [CloudNotSent]
/// (sched_remote_cloud.dart CloudLink).
const int kCloudNotSentExit = 74;

/// What this machine sends to mailboxes, one snapshot at a time. They all
/// leave by the same line: 2026-12-31 fourteen machines were sent one each at
/// once, none was through before the host gave up on it (HTTP 408), every one
/// began anew, and for hours nothing ran on machines that were all there.
class CloudUplink {
  final List<Completer<void>> _waiting = <Completer<void>>[];
  bool _busy = false;

  /// Runs [send] when it is its turn. [waits] is told how many are before it,
  /// at once and every [every]: whoever sends is watched, so that a wait goes on
  /// says nothing hangs. [stop]: it does not want its turn any more.
  Future<T> turn<T>(
    Future<T> Function() send, {
    Future<void>? stop,
    void Function(int before)? waits,
    Duration every = const Duration(seconds: 20),
  }) async {
    if (_busy) {
      final Completer<void> mine = Completer<void>();
      _waiting.add(mine);
      void say() => waits?.call(_waiting.indexOf(mine) + 1);
      say();
      final Timer again = Timer.periodic(every, (_) => say());
      bool stopped = false;
      await Future.any<void>(<Future<void>>[
        mine.future,
        if (stop != null) stop.then<void>((_) => stopped = true),
      ]);
      again.cancel();
      if (stopped) {
        if (!_waiting.remove(mine)) _next();
        throw CloudBoxGaveUp('waiting to send was stopped', ranOut: false);
      }
    }
    _busy = true;
    try {
      return await send();
    } finally {
      _next();
    }
  }

  /// The turn goes to the next one, never to one that asks this moment.
  void _next() {
    _busy = _waiting.isNotEmpty;
    if (_busy) _waiting.removeAt(0).complete();
  }
}

/// This process's.
final CloudUplink kCloudUplink = CloudUplink();

/// The last step of [CloudBox.publishSnapshot]: from here on the silence of
/// git is the push's.
const String kCloudSending = 'sending the snapshot';

/// The lock file in a repository's git directory that is held for each short
/// write of its objects and refs. Two gits that write the same object at the
/// same moment -- a parentless commit that several schedulers fetch, say --
/// have one of them fail on Windows ("unable to write file ./objects/...:
/// Permission denied", #6336). Never deleted: whoever waits for it has it open.
///
/// Nothing that talks to another machine or reads at length is done while it is
/// held: a cloud machine has one such repository for its heartbeat and for
/// libraries of many MB. Those write beside it ([_Aside]).
const String kCloudBoxRepoLockName = 'fushi-cloud-box.lock';

/// The git directory with the objects and refs of the repository, checkout or
/// linked worktree at [path]; null: there is none.
String? _gitCommonDir(String path) {
  String clean(String p) => p.replaceAll(r'\', '/');
  String from(String base, String p) =>
      p.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(p) ? p : '$base/$p';
  try {
    String dir = clean(path);
    final String dotGit = '$dir/.git';
    if (FileSystemEntity.isFileSync(dotGit)) {
      final String line = File(dotGit).readAsStringSync().trim();
      if (!line.startsWith('gitdir:')) return null;
      dir = from(dir, clean(line.substring(7).trim()));
    } else if (Directory(dotGit).existsSync()) {
      dir = dotGit;
    }
    final File common = File('$dir/commondir');
    if (common.existsSync()) {
      dir = from(dir, clean(common.readAsStringSync().trim()));
    }
    if (!File('$dir/HEAD').existsSync()) return null;
    return clean(Directory(dir).resolveSymbolicLinksSync());
  } on FileSystemException {
    return null;
  }
}

/// [path] as a key: the same for one directory, there or not.
String _pathKey(String path) {
  final String p = Directory(path).absolute.path.replaceAll(r'\', '/');
  return Platform.isWindows || Platform.isMacOS ? p.toLowerCase() : p;
}

/// One caller that waits for a lock, for [limit] at most and until nobody wants
/// it any more.
final class _LockWait {
  _LockWait(this.limit, {Future<void>? stop}) {
    // Once, however often it looks: `stop` may be open for hours.
    unawaited(stop?.then<void>((_) => _stop(), onError: (Object _) => _stop()));
  }

  final Duration limit;
  final Stopwatch waited = Stopwatch()..start();
  bool stopped = false;
  Completer<void>? _pause;

  Duration get left {
    final Duration d = limit - waited.elapsed;
    return d > Duration.zero ? d : Duration.zero;
  }

  void _stop() {
    stopped = true;
    wake();
  }

  /// Ends the [pause] it is in.
  void wake() {
    final Completer<void>? p = _pause;
    _pause = null;
    p?.complete();
  }

  /// Waits for [wake] or [most], no longer than is [left].
  Future<void> pause([Duration? most]) async {
    if (stopped) return;
    final Completer<void> p = _pause = Completer<void>();
    final Timer t = Timer(most != null && most < left ? most : left, wake);
    await p.future;
    t.cancel();
  }

  CloudBoxGaveUp gaveUp() => stopped
      ? CloudBoxGaveUp(
          'waiting for the mailbox lock was stopped',
          ranOut: false,
        )
      : CloudBoxGaveUp(
          'waiting for the mailbox lock took more than ${limit.inSeconds}s',
          ranOut: true,
        );
}

/// Whose turn it is in this process at one lock file: [tryLockFile] may have
/// one owner at a time in a process.
final class _LockTurns {
  static final Map<String, _LockTurns> _all = <String, _LockTurns>{};
  static _LockTurns of(String file) =>
      _all.putIfAbsent(_pathKey(file), _LockTurns.new);

  /// The first has it.
  final List<_LockWait> _line = <_LockWait>[];

  Future<void> take(_LockWait wait) async {
    _line.add(wait);
    while (_line.first != wait) {
      if (wait.stopped || wait.left == Duration.zero) {
        _line.remove(wait);
        throw wait.gaveUp();
      }
      await wait.pause();
    }
  }

  void next(_LockWait wait) {
    _line.remove(wait);
    if (_line.isNotEmpty) _line.first.wake();
  }
}

/// The right to write to one repository, as the only one of this process and of
/// the others. Not taken again by who has it: that would wait for itself.
final class _RepoLock {
  _RepoLock._(this._turns, this._wait, this._file);

  final _LockTurns _turns;
  final _LockWait _wait;
  final RandomAccessFile _file;

  /// How long it took to get.
  Duration get waited => _waited;
  late final Duration _waited = _wait.waited.elapsed;

  /// That of the repository whose git directory is [common].
  static Future<_RepoLock> take(
    String common, {
    required Duration within,
    Future<void>? stop,
  }) async {
    final File file = File('$common/$kCloudBoxRepoLockName');
    final _LockWait wait = _LockWait(within, stop: stop);
    final _LockTurns turns = _LockTurns.of(file.path);
    await turns.take(wait);
    try {
      // The system has no lock to wait for that can be given up again.
      for (int ms = 5; ; ms = min(ms * 2, 50)) {
        if (tryLockFile(file) case final RandomAccessFile mine) {
          return _RepoLock._(turns, wait, mine);
        }
        if (wait.stopped || wait.left == Duration.zero) throw wait.gaveUp();
        await wait.pause(Duration(milliseconds: ms));
      }
    } on Object catch (e) {
      turns.next(wait);
      if (e is! FileSystemException) rethrow;
      throw CloudBoxError('could not lock ${file.path}: $e');
    }
  }

  void release() {
    _file.closeSync();
    _turns.next(_wait);
  }
}

/// A directory for the objects that one git command writes at length
/// ([objects]), before they are put into the repository whose git directory is
/// [common]: only that takes its lock. [dir] is a git directory too, with that
/// repository's refs and configuration and a FETCH_HEAD of its own.
///
/// It is where git itself keeps what a push brings until it is whole, by the
/// same name: what a process that was ended leaves is swept with that
/// (disk/git_leftovers.dart, `git prune`), and a transfer that failed leaves
/// nothing.
final class _Aside {
  _Aside(this.common)
    : dir =
          '$common/objects/tmp_objdir-incoming-'
          '${pid}_${DateTime.now().millisecondsSinceEpoch}_${_made++}' {
    try {
      Directory(objects).createSync(recursive: true);
      File('$dir/HEAD').writeAsStringSync('ref: refs/heads/none\n');
      File('$dir/commondir').writeAsStringSync('$common\n');
    } on FileSystemException catch (e) {
      drop();
      throw CloudBoxError('nothing can be written to $common: $e');
    }
  }

  static int _made = 0;
  final String common;
  final String dir;
  String get objects => '$dir/objects';

  /// Where the command finds what is there already.
  String get lent => '$common/objects';
  final Stopwatch _took = Stopwatch()..start();

  /// Puts them into the repository. [within]: for the command and this.
  Future<void> putIn({required Duration within, Future<void>? stop}) async {
    final _RepoLock lock = await _RepoLock.take(
      common,
      within: within > _took.elapsed ? within - _took.elapsed : Duration.zero,
      stop: stop,
    );
    try {
      _moveObjects(objects, lent);
    } on FileSystemException catch (e) {
      throw CloudBoxError('what git wrote did not get to $common: $e');
    } finally {
      lock.release();
    }
  }

  void drop() {
    try {
      final Directory d = Directory(dir);
      if (d.existsSync()) d.deleteSync(recursive: true);
    } on FileSystemException {
      // Something still has a file of it open (Windows): swept later.
    }
  }
}

/// The command in [args], after git's own options, and the repository those
/// name.
({String? command, String? gitDir}) _gitCommand(List<String> args) {
  String? gitDir;
  for (int i = 0; i < args.length; i++) {
    final String a = args[i];
    if (!a.startsWith('-')) return (command: a, gitDir: gitDir);
    if (a.startsWith('--git-dir=')) gitDir = a.substring(10);
    if (a == '-c') i++;
  }
  return (command: null, gitDir: gitDir);
}

/// Whether [command] only writes an object or two, or refs.
bool _writesBriefly(String? command, List<String> args) => switch (command) {
  'update-ref' || 'write-tree' || 'mktree' || 'commit-tree' => true,
  'hash-object' => args.contains('-w'),
  _ => false,
};

/// Whether [command] writes objects as it gets or reads them: for as long as
/// the network or the files take.
bool _writesAtLength(String? command) => command == 'fetch' || command == 'add';

/// Moves the objects in [from] to the object directory [to], under its lock.
/// What is there already stays: an object's name says what is in it, and
/// replacing one that somebody reads is what fails on Windows.
void _moveObjects(String from, String to) {
  String name(FileSystemEntity e) =>
      e.path.replaceAll(r'\', '/').split('/').last;
  for (final Directory d in Directory(from).listSync().whereType<Directory>()) {
    final String dir = name(d);
    final bool packs = dir == 'pack';
    if (!packs && !RegExp(r'^[0-9a-f]{2}$').hasMatch(dir)) continue;
    final List<File> files = <File>[
      for (final File f in d.listSync().whereType<File>())
        if (!packs || name(f).startsWith('pack-'))
          if (!name(f).startsWith('tmp_')) f,
    ];
    if (files.isEmpty) continue;
    // A pack is one for git once its index is there.
    bool last(File f) => f.path.endsWith('.idx');
    final Directory there = Directory('$to/$dir')..createSync();
    for (final File f in <File>[
      ...files.where((File f) => !last(f)),
      ...files.where(last),
    ]) {
      final String at = '${there.path}/${name(f)}';
      if (!File(at).existsSync()) f.renameSync(at);
    }
  }
}

/// In a repository's git directory: written when [CloudBox] last packed it.
const String kCloudTidied = 'fushi-cloud-tidied';

/// One end of the mailbox: a local repository for the objects ([repo]) and
/// where the mailbox is ([remote]: a URL, or a remote's name in [repo]).
class CloudBox {
  CloudBox({
    required this.repo,
    required this.remote,
    required this.scratch,
    this.ceiling = const Duration(seconds: 90),
    this.tidyEvery = const Duration(hours: 1),
  });

  final String repo;
  final String remote;

  /// A directory for index files; [_seq] and [repo]'s name keep them apart.
  final Directory scratch;

  /// The most one git command may take ([publishTree]'s push has its own).
  final Duration ceiling;

  /// How often what was fetched is packed ([_tidy]).
  final Duration tidyEvery;

  final StepProcesses _steps = StepProcesses();
  int _seq = 0;

  /// Never asks anybody anything: this runs with nobody there. The commits
  /// are the mailbox's own, the same for the same tree.
  static const Map<String, String> _env = <String, String>{
    'GIT_TERMINAL_PROMPT': '0',
    'GCM_INTERACTIVE': 'never',
    'GIT_AUTHOR_NAME': 'fushi-cloud',
    'GIT_AUTHOR_EMAIL': 'fushi-cloud@localhost',
    'GIT_AUTHOR_DATE': '2026-01-01T00:00:00Z',
    'GIT_COMMITTER_NAME': 'fushi-cloud',
    'GIT_COMMITTER_EMAIL': 'fushi-cloud@localhost',
    'GIT_COMMITTER_DATE': '2026-01-01T00:00:00Z',
  };

  /// git in [repo], or in the directory [at]. [objects]: with that object
  /// directory ([objectsOf]) in place of [repo]'s own. [repo] is nobody's
  /// partial clone, so what is not there is simply not there
  /// (git_objects.dart). [lent]: another object directory to look in as well
  /// ([_lentBase]).
  Future<String> git(
    List<String> args, {
    String? input,
    String? index,
    String? at,
    String? objects,
    String? lent,
    Duration? within,
    Future<void>? stop,
    void Function()? heard,
  }) => _gitWithin(
    args,
    input: input,
    index: index,
    at: at,
    objects: objects,
    lent: lent,
    within: within,
    stop: stop,
    heard: heard,
  );

  /// [silence]: the most it may take without a word.
  Future<String> _gitWithin(
    List<String> args, {
    String? input,
    String? index,
    String? at,
    String? objects,
    String? lent,
    Duration? within,
    Duration? silence,
    Future<void>? stop,
    void Function()? heard,
  }) async {
    if (at == null) await _ensure();
    final ({String? command, String? gitDir}) what = _gitCommand(args);
    final bool brief = _writesBriefly(what.command, args);
    // With [objects] it is beside the repository already ([_fetch]).
    final bool long = objects == null && _writesAtLength(what.command);
    final String? common = brief || long
        ? _gitCommonDir(
            objects != null
                ? Directory(objects).parent.path
                : what.gitDir ?? at ?? repo,
          )
        : null;
    final Duration limit = within ?? ceiling;
    final _RepoLock? lock = common != null && brief
        ? await _RepoLock.take(common, within: limit, stop: stop)
        : null;
    final _Aside? aside = common != null && long ? _Aside(common) : null;
    try {
      final String said = await _gitNow(
        args,
        input: input,
        index: index,
        at: at,
        objects: aside?.objects ?? objects,
        lent: aside?.lent ?? lent,
        limit: limit - (lock?.waited ?? Duration.zero),
        silence: silence,
        stop: stop,
        heard: heard,
      );
      await aside?.putIn(within: limit, stop: stop);
      return said;
    } finally {
      lock?.release();
      aside?.drop();
    }
  }

  /// One git process, whoever else is at the same repository.
  Future<String> _gitNow(
    List<String> args, {
    required String? input,
    required String? index,
    required String? at,
    required String? objects,
    required String? lent,
    required Duration limit,
    required Duration? silence,
    required Future<void>? stop,
    required void Function()? heard,
  }) async {
    final String name = _gitCommand(args).command ?? args.first;
    final Process p;
    try {
      p = await _steps.start(
        'git',
        <String>[
          // Whatever a session's own git is set to: what a push here goes on
          // top of is known, and asking the mailbox for more took each of them
          // two seconds. Only a push reads it.
          '-c',
          'push.negotiate=false',
          ...args,
        ],
        workingDirectory: at ?? repo,
        environment: <String, String>{
          ..._env,
          'GIT_INDEX_FILE': ?index,
          if (objects != null) ...gitObjectsEnvironment(objects),
          if (lent != null) ...gitAlternateObjectsEnvironment(lent),
        },
      );
    } on ProcessException catch (e) {
      // One git that did not run, like any other. (Its full text includes the
      // arguments.)
      throw CloudBoxError('git $name did not start: ${e.message}');
    }
    bool stopped = false;
    bool over = false;
    unawaited(
      stop?.then((_) async {
        if (over) return;
        stopped = true;
        await _steps.end(p);
      }),
    );
    // Read from the start: git answers a long list while it still reads it.
    final Future<({ProcessResult result, bool stalled, bool overran})> ended =
        collectDistProcess(
          p,
          stallAfter: silence,
          ceiling: limit,
          kill: () => _steps.end(p),
          afterExit: () => _steps.end(p),
          heard: heard,
        );
    try {
      if (input != null) p.stdin.add(utf8.encode(input));
      await p.stdin.close();
    } on Object {
      // Broken pipe: the exit code says what happened.
    }
    final ({ProcessResult result, bool stalled, bool overran}) done =
        await ended;
    over = true;
    if (stopped) {
      throw CloudBoxGaveUp('git $name was stopped', ranOut: false);
    }
    final String err = '${done.result.stderr}'.trim();
    if (done.stalled) {
      throw CloudBoxGaveUp(
        'git $name said nothing for ${silence!.inSeconds}s',
        ranOut: true,
      );
    }
    if (done.overran) {
      throw CloudBoxGaveUp(
        'git $name took more than ${limit.inSeconds}s',
        ranOut: true,
      );
    }
    if (done.result.exitCode != 0) {
      // Its very last line is often only "the remote end hung up" or advice:
      // what happened is in the ones it marks.
      final List<String> lines = <String>[
        for (final String l in const LineSplitter().convert(err))
          // Not how far a push got (--progress).
          if (l.trim().isNotEmpty && !RegExp(r'\d+% \(').hasMatch(l)) l.trim(),
      ];
      final List<String> marked = <String>[
        for (final String l in lines)
          if (RegExp(r'^(error|fatal|remote|!)').hasMatch(l)) l,
      ];
      final List<String> why = marked.isEmpty ? lines : marked;
      throw CloudBoxError(
        'git $name failed (${done.result.exitCode}): '
        '${why.skip(why.length > 4 ? why.length - 4 : 0).join(' | ')}',
      );
    }
    return '${done.result.stdout}';
  }

  /// [repo] is made at the first use, not when a scheduler lists its nodes.
  /// One that failed is made again at the next: also what is left of it.
  Future<void> _ensure() => _made ??= () async {
    try {
      if (File('$repo/HEAD').existsSync() ||
          FileSystemEntity.typeSync('$repo/.git') !=
              FileSystemEntityType.notFound) {
        await _dropTakes(repo);
        return;
      }
      await _init(repo);
    } on Object {
      _made = null;
      rethrow;
    }
  }();
  Future<void>? _made;

  /// Makes a repository at [dir] whole or not at all: of two processes that
  /// make the same one, `git init` in it fails for one, or is used by the other
  /// half made. In this process they share the one.
  Future<void> _init(String dir) {
    final String key = _pathKey(dir);
    return _inits[key] ??= _initNow(dir).whenComplete(() {
      // The future itself: whoever waits for it has it.
      unawaited(_inits.remove(key));
    });
  }

  static final Map<String, Future<void>> _inits = <String, Future<void>>{};

  Future<void> _initNow(String dir) async {
    if (File('$dir/HEAD').existsSync()) return;
    final Directory mine = Directory('$dir.new-$pid-${_taken++}');
    await mine.create(recursive: true);
    try {
      await git(<String>['init', '--quiet', '--bare', '.'], at: mine.path);
      final Directory there = Directory(dir);
      // What one that was ended left; not what another has just made.
      if (there.existsSync() && !File('$dir/HEAD').existsSync()) {
        there.deleteSync(recursive: true);
      }
      await mine.rename(dir);
    } on FileSystemException {
      if (!File('$dir/HEAD').existsSync()) rethrow;
    } finally {
      if (mine.existsSync()) mine.deleteSync(recursive: true);
    }
  }

  /// The object directory of the checkout or repository at [at], for [git].
  Future<String> objectsOf(
    String at, {
    Duration? within,
    Future<void>? stop,
  }) async => gitObjectsDirOf(
    await git(
      <String>['rev-parse', '--path-format=absolute', '--git-path', 'objects'],
      at: at,
      within: within,
      stop: stop,
    ),
  );

  /// Every mailbox branch and its tip.
  Future<Map<String, String>> tips() => _tips();

  Future<Map<String, String>> _tips({
    Duration? within,
    Future<void>? stop,
  }) async {
    final String out = await git(
      <String>['ls-remote', remote, 'refs/heads/claude/cloud-*'],
      within: within,
      stop: stop,
    );
    return <String, String>{
      for (final String line in out.split('\n'))
        if (line.split('\t') case [final String sha, final String ref])
          ref.trim().replaceFirst('refs/heads/', ''): sha,
    };
  }

  /// The places a machine is asked for at and none is, the one that waits
  /// longest first, with when it was asked for, the tip of the place's `out`
  /// branch (null: there is none) and what was last said there. [nowMs]: a wake older than
  /// [kCloudWakeKept] is nobody's any more. Legacy undated offers are
  /// still accepted when they are all that is left, but must not take a
  /// worker from a known current request (BUG-6882).
  ///
  /// One fetch of all of them: with a desk for every session there are many.
  Future<List<CloudAsk>> open({required int nowMs}) async {
    final Map<String, String> refs = await _fetch(<String>[
      'claude/cloud-*-in',
      'claude/cloud-*-out',
    ]);
    await _have(refs);
    Future<String?> state(String? tip) async {
      if (tip == null) return null;
      try {
        return await git(<String>['cat-file', 'blob', '$tip:$kCloudStateFile']);
      } on CloudBoxError {
        return null;
      }
    }

    final List<CloudAsk> found = <CloudAsk>[];
    for (final MapEntry<String, String> e in refs.entries) {
      final RegExpMatch? m = _placeBranch.firstMatch(e.key);
      if (m == null || m[3] != 'in') continue;
      final int machine = int.parse(m[2]!);
      if (machine < 1 || machine > kCloudMachinesMost) continue;
      final CloudIn? want = CloudIn.decode(await state(e.value));
      final String? wake = want?.wake;
      if (wake == null || want!.left) continue;
      final CloudPlace place = (
        desk: want.pooled ? null : m[1],
        machine: machine,
      );
      final int? at = want.wakeAtMs;
      if (at != null && nowMs - at >= kCloudWakeKept.inMilliseconds) continue;
      final String? outTip =
          refs[cloudBranch(place.machine, CloudLeg.outbox, desk: place.desk)];
      final CloudOut? last = CloudOut.decode(await state(outTip));
      if (last?.wake == wake || (last?.wakes.contains(wake) ?? false)) continue;
      // One is there, and another scheduler's: it serves whoever asks.
      if (last != null &&
          last.pooled &&
          !last.closed &&
          last.protocol == kCloudBoxProtocol &&
          nowMs - last.atMs < kCloudGone.inMilliseconds) {
        continue;
      }
      found.add((place: place, wake: wake, outTip: outTip, last: last, at: at));
    }
    found.sort((CloudAsk a, CloudAsk b) {
      if ((a.at == null) != (b.at == null)) return a.at == null ? 1 : -1;
      final int byAge = (a.at ?? 0).compareTo(b.at ?? 0);
      if (byAge != 0) return byAge;
      final int byPlace = a.place.machine.compareTo(b.place.machine);
      return byPlace != 0 ? byPlace : a.wake.compareTo(b.wake);
    });
    return found;
  }

  /// Who starts which machine, by its number ([cloudWantedBranch]).
  Future<Map<int, CloudWanted>> wanted() async {
    final Map<String, String> refs = await _fetch(<String>[
      'claude/cloud-*-wanted',
    ]);
    final Map<int, CloudWanted> found = <int, CloudWanted>{};
    for (final MapEntry(key: String branch, value: String tip)
        in refs.entries) {
      final int? machine = int.tryParse(
        RegExp(r'^claude/cloud-(\d+)-wanted$').firstMatch(branch)?[1] ?? '',
      );
      if (machine == null) continue;
      String? state;
      try {
        state = await git(<String>[
          'cat-file',
          'blob',
          '$tip:$kCloudStateFile',
        ]);
      } on CloudBoxError {
        // Nothing in it: nobody's.
      }
      found[machine] = CloudWanted.decode(state, tip: tip);
    }
    return found;
  }

  /// Deletes the branches of desks made more than [kCloudDeskKept] before
  /// [now]; how many. For the owner's machine (tool/cloud_handoff.dart): a
  /// cloud session may not delete a branch.
  Future<int> sweepDesks(DateTime now) async {
    final String oldest = cloudDeskDay(now.subtract(kCloudDeskKept));
    final List<String> old = <String>[
      for (final String b in (await tips()).keys)
        if (_deskBranch.firstMatch(b)?[1] case final String day)
          if (day.compareTo(oldest) < 0) b,
    ];
    for (int i = 0; i < old.length; i += 100) {
      await git(<String>[
        'push',
        '--no-verify',
        '--quiet',
        remote,
        for (final String b in old.skip(i).take(100)) ':refs/heads/$b',
      ]);
    }
    return old.length;
  }

  /// Brings [branches] (a name, or a pattern with `*`) here as they are now;
  /// the commit of each.
  ///
  /// [repo] is of every scheduler of this machine, and two are there whenever
  /// one replaces another. So no ref of it is written meanwhile: of two fetches
  /// at once that write the same one fails (2026-12-31: "cannot lock ref", and
  /// two machines at work were called unreachable), and one that is there before
  /// its objects are breaks every other git here. What was fetched is read from
  /// the FETCH_HEAD in the directory it arrives in ([_Aside]).
  ///
  /// [at]: into that repository instead, which is as shared.
  Future<Map<String, String>> _fetch(
    List<String> branches, {
    String? from,
    String? at,
    bool partial = false,
    Duration? within,
    Future<void>? stop,
  }) async {
    if (at == null) await _ensure();
    final String target = at ?? repo;
    final String? common = _gitCommonDir(target);
    if (common == null) throw CloudBoxError('$target is no git repository');
    final _Aside aside = _Aside(common);
    final Map<String, String> found;
    try {
      // Every push has its own commit without a parent: there is no history to
      // leave out. `refs/worktree/` is [aside]'s own, and a pattern has to have
      // somewhere to go. Nor the refs the repository's own configuration names
      // (`--refmap=`). What makes it a partial clone is said here: written to
      // the configuration, two at once would fail over that file. And no gc
      // after it: that would be of [aside]'s objects ([_tidy]).
      if (partial) {
        await git(
          <String>[
            '-c',
            'remote.origin.url=${from ?? remote}',
            '-c',
            'remote.origin.promisor=true',
            '-c',
            'remote.origin.partialclonefilter=blob:none',
            '-c',
            'maintenance.auto=false',
            '-c',
            'gc.auto=0',
            'fetch',
            '--quiet',
            '--no-tags',
            '--recurse-submodules=no',
            '--refmap=',
            '--filter=blob:none',
            'origin',
            for (final String b in branches) '+refs/heads/$b:refs/worktree/$b',
          ],
          at: aside.dir,
          objects: aside.objects,
          lent: aside.lent,
          within: within,
          stop: stop,
        );
      } else {
        await git(
          <String>[
            '-c',
            'maintenance.auto=false',
            '-c',
            'gc.auto=0',
            'fetch',
            '--quiet',
            '--no-tags',
            '--recurse-submodules=no',
            '--refmap=',
            from ?? remote,
            for (final String b in branches) '+refs/heads/$b:refs/worktree/$b',
          ],
          at: aside.dir,
          objects: aside.objects,
          lent: aside.lent,
          within: within,
          stop: stop,
        );
      }
      found = <String, String>{
        for (final String l in const LineSplitter().convert(
          File('${aside.dir}/FETCH_HEAD').readAsStringSync(),
        ))
          if (_fetched.firstMatch(l) case final RegExpMatch m) m[2]!: m[1]!,
      };
      await aside.putIn(within: within ?? ceiling, stop: stop);
    } on FileSystemException catch (e) {
      throw CloudBoxError('git fetch did not say what it got: $e');
    } finally {
      aside.drop();
    }
    _tidy(target, common, partial: partial);
    return found;
  }

  /// A line of FETCH_HEAD: the commit, whether it is for a merge, where from.
  static final RegExp _fetched = RegExp(
    r"^([0-9a-f]+)\t[^\t]*\tbranch '([^']+)' of ",
  );

  /// Packs what has come to the repository at [at] and drops what is long of no
  /// use, when git finds it worth it: a fetch does so by itself only in the
  /// repository it writes to. Beside whatever else runs here, and without the
  /// lock: a gc has one of its own, and nobody waits for it.
  ///
  /// When it was last done is kept in the repository ([common] is its git
  /// directory), not here: most of those who fetch are gone long before
  /// [tidyEvery] is over, and then none of them would ever do it.
  void _tidy(String at, String common, {required bool partial}) {
    final File mark = File('$common/$kCloudTidied');
    try {
      if (mark.existsSync()) {
        final Duration since = DateTime.now().difference(
          mark.lastModifiedSync(),
        );
        // One in the future is of a clock that was wrong.
        if (!since.isNegative && since < tidyEvery) return;
      }
      mark.writeAsStringSync('');
    } on FileSystemException {
      // Another process writes it just now, and does it.
      return;
    }
    final Future<void> before = _tidying;
    final Future<void> mine = _gc(at, partial: partial);
    _tidying = before.then((_) => mine);
  }

  /// Once the packing that fetches of this box began is over. Who has fetched
  /// and [close]s the box right after waits for it first: closing ends it.
  Future<void> get tidied => _tidying;
  Future<void> _tidying = Future<void>.value();

  Future<void> _gc(String at, {required bool partial}) async {
    try {
      // Of a partial repository git has to know that, or what was left out is
      // missing.
      if (partial) {
        await git(
          <String>[
            '-c',
            'remote.origin.promisor=true',
            '-c',
            'remote.origin.partialclonefilter=blob:none',
            '-c',
            'gc.autoDetach=false',
            'gc',
            '--auto',
            '--quiet',
          ],
          at: at,
          within: const Duration(minutes: 10),
        );
      } else {
        await git(
          <String>['-c', 'gc.autoDetach=false', 'gc', '--auto', '--quiet'],
          at: at,
          within: const Duration(minutes: 10),
        );
      }
    } on CloudBoxError {
      // Another one is at it, or this box was closed: the next one does.
    }
  }

  /// Notes that the [tips] of an [open] are here, which the next need not be
  /// sent again, and forgets those that are gone.
  Future<void> _have(Map<String, String> tips) async {
    String mine(String branch) =>
        branch.replaceFirst('claude/cloud-', 'refs/cloud-open/');
    final Map<String, String> want = <String, String>{
      for (final MapEntry<String, String> e in tips.entries)
        mine(e.key): e.value,
    };
    final Map<String, String> had = <String, String>{
      for (final String line in const LineSplitter().convert(
        await git(<String>[
          'for-each-ref',
          '--format=%(objectname) %(refname)',
          'refs/cloud-open/',
        ]),
      ))
        if (line.split(' ') case [final String sha, final String ref]) ref: sha,
    };
    final String changes = <String>[
      for (final MapEntry<String, String> e in want.entries)
        if (had[e.key] != e.value) 'update ${e.key} ${e.value}\n',
      for (final String ref in had.keys)
        if (!want.containsKey(ref)) 'delete $ref\n',
    ].join();
    if (changes.isNotEmpty) await _refs(changes);
  }

  /// Fetches [branch] and hands [use] its commit.
  ///
  /// [at]: as in [_fetch]. [kept]: the ref that says what is had here already,
  /// which the next fetch need not be sent again, instead of
  /// `refs/cloud/<branch>` (which the machine's own scripts read too,
  /// tool/cloud_worker.dart: there is one process there).
  Future<T> _taking<T>(
    String branch,
    Future<T> Function(String commit) use, {
    String? from,
    String? at,
    String? kept,
    bool partial = false,
    Duration? within,
    Future<void>? stop,
  }) async {
    final String? commit = (await _fetch(
      <String>[branch],
      from: from,
      at: at,
      partial: partial,
      within: within,
      stop: stop,
    ))[branch];
    if (commit == null) {
      throw CloudBoxError('git fetch did not say what it got');
    }
    try {
      return await use(commit);
    } finally {
      // Another process may be at the same one: then it has it.
      await _refs('update ${kept ?? 'refs/cloud/$branch'} $commit\n', at: at);
    }
  }

  /// Of all the boxes of this process.
  static int _taken = 0;

  /// Whether the refs could be changed, all of [changes] or none.
  Future<bool> _refs(String changes, {String? at}) async {
    try {
      await git(<String>['update-ref', '--stdin'], input: changes, at: at);
      return true;
    } on CloudBoxError {
      return false;
    }
  }

  /// Refs that a fetch of generation 124 and older made for itself, and left
  /// when it was ended in the middle: what they name stays for as long. To go
  /// once no machine runs a checkout that old.
  Future<void> _dropTakes(String repo) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    try {
      final String out = await git(<String>[
        'for-each-ref',
        '--format=%(refname)',
        'refs/cloud-take',
      ], at: repo);
      for (final String ref in const LineSplitter().convert(out)) {
        final int? at = int.tryParse(ref.split('/').elementAtOrNull(2) ?? '');
        if (at == null || now - at < _takeKept.inMilliseconds) continue;
        await git(<String>['update-ref', '-d', ref], at: repo);
      }
    } on CloudBoxError {
      // The next process does.
    }
  }

  bool _basesSwept = false;

  /// Longer than any of those fetches took.
  static const Duration _takeKept = Duration(hours: 1);

  /// The files of [branch] as pushed now: path -> blob.
  Future<Map<String, String>> fetch(String branch) =>
      _taking(branch, (String ref) async {
        final String out = await git(<String>['ls-tree', '-r', '-z', ref]);
        return <String, String>{
          for (final String e in out.split('\x00'))
            if (e.indexOf('\t') case final int tab when tab > 0)
              e.substring(tab + 1): e.substring(0, tab).split(' ').last,
        };
      });

  /// Makes [as] here the same commit as [branch] at [from], which shares this
  /// end's [repo]: only what this mailbox lacks is sent.
  ///
  /// [expect]: what [as] was here before this was called, empty for no such
  /// branch. Another scheduler may be at the same: one that fetched earlier and
  /// pushes later must not put the older libraries back, for the other one
  /// takes its own to be there and looks no more. Having them already is no
  /// failure.
  Future<void> copyFrom(
    CloudBox from,
    String branch, {
    required String as,
    required String expect,
    required Duration within,
  }) => _taking(
    branch,
    (String ref) => git(<String>[
      'push',
      '--no-verify',
      '--quiet',
      '--force-with-lease=refs/heads/$as:$expect',
      remote,
      '$ref:refs/heads/$as',
    ], within: within),
    from: from.remote,
    kept: 'refs/cloud/$as',
    within: within,
  );

  Future<String> read(String blob) => git(<String>['cat-file', 'blob', blob]);

  /// Stores [text]; what [publish] takes.
  Future<String> store(String text) async =>
      (await git(<String>['hash-object', '-w', '--stdin'], input: text)).trim();

  /// Makes [branch] hold exactly [files] (path -> blob). [expect]: only if
  /// the branch's tip still is that (empty: only if there is no such
  /// branch).
  Future<void> publish(
    String branch,
    Map<String, String> files, {
    String? expect,
  }) async => publishTree(branch, await _treeOf(files), expect: expect);

  /// The tree of [files] (path -> blob).
  Future<String> _treeOf(Map<String, String> files) async {
    final File index = File(
      '${scratch.path}/${repo.split(RegExp(r'[/\\]')).last}-$pid-${_seq++}.index',
    );
    try {
      await git(
        <String>['update-index', '--add', '--index-info'],
        index: index.path,
        input: <String>[
          for (final MapEntry<String, String> e in files.entries)
            '100644 ${e.value}\t${e.key}\n',
        ].join(),
      );
      return (await git(<String>['write-tree'], index: index.path)).trim();
    } finally {
      if (index.existsSync()) index.deleteSync();
    }
  }

  /// Makes [branch] a commit of [tree], the whole of a checkout, an object of
  /// the repository at [at].
  ///
  /// git leaves out of a push only what the parents of the pushed commits
  /// have: without one, every snapshot sent the whole tree again (197 MB,
  /// 2026-12-24; 4 MB with one), from eight machines at a time, and the
  /// connection broke. So it goes on top of a full snapshot the mailbox
  /// has ([_snapshotBase]).
  ///
  /// [step] is told what is being done now, each step of the preparation with
  /// a limit of its own; [kCloudSending] is the last. [heard]: git said how
  /// far it got. [stop]: nobody wants it any more; it ends, and none of it is
  /// running when this returns, so what is sent to [branch] next is not
  /// overtaken by it.
  /// Guest branches require a live decision at the last local step. A
  /// permission checked before resolving the base can be stale by then.
  ///
  /// All of it but a download runs in [repo] on the object directory of [at]
  /// ([git]'s `objects`), the push too: git asks for the commit the branch is
  /// at now, which is often another repository's, and in a partial clone that
  /// is a download that fails and the walk through every promisor pack. What
  /// the push needs is seen to before it. A file only the base has may be
  /// missing: git would like it to pack against and does without, where in
  /// the clone it would download it first.
  ///
  /// [whole]: on top of nothing, for a branch that carries one snapshot and
  /// goes away. [expect] as in [publishTree].
  Future<void> publishSnapshot(
    String branch,
    String tree, {
    required String at,
    required Duration within,
    bool whole = false,
    String? expect,
    Future<void>? stop,
    void Function(String step)? step,
    void Function()? heard,
    bool Function()? mayUploadGuest,
    CloudUplink? uplink,
  }) async {
    Future<T> during<T>(
      String name,
      Duration limit,
      Future<T> Function(Duration Function() left) work,
    ) async {
      step?.call(name);
      final Stopwatch took = Stopwatch()..start();
      try {
        return await work(() {
          final Duration left = limit - took.elapsed;
          return left > Duration.zero ? left : Duration.zero;
        });
      } on CloudBoxGaveUp catch (e) {
        throw CloudBoxGaveUp(
          e.ranOut
              ? '$name: not done after ${took.elapsed.inSeconds}s '
                    '(${e.message})'
              : '$name: ${e.message}',
          ranOut: e.ranOut,
        );
      } on CloudBoxError catch (e) {
        throw CloudBoxError('$name: ${e.message}');
      }
    }

    Future<Map<String, String>> tipsNow() => during(
      'asking the mailbox which snapshots it has',
      kCloudAskLimit,
      (left) => _tips(within: left(), stop: stop),
    );
    final String objects = await during(
      'looking for its files',
      kCloudBaseLimit,
      (left) => objectsOf(at, within: left(), stop: stop),
    );

    /// One machine has this very snapshot: the others get the commit it has,
    /// and none of the files again.
    Future<bool> sentBefore(Map<String, String> all) async {
      final String? commit = await during(
        'looking whether the mailbox has it',
        kCloudBaseLimit,
        (left) => _commitOf(
          tree,
          branch,
          all,
          objects: objects,
          left: left,
          stop: stop,
        ),
      );
      if (commit == null) return false;
      step?.call(kCloudSending);
      await publishTree(
        branch,
        tree,
        commit: commit,
        expect: expect,
        mayUploadGuest: mayUploadGuest,
        objects: objects,
        within: within,
        stop: stop,
        heard: heard,
      );
      return true;
    }

    if (!whole) {
      if (await sentBefore(await tipsNow())) return;
      await (uplink ?? kCloudUplink).turn<void>(
        () async {
          final Map<String, String> all = await tipsNow();
          if (await sentBefore(all)) return;
          final String? base = await during(
            'looking for one of them here',
            kCloudBaseLimit,
            (left) => _snapshotBase(
              branch,
              all,
              objects: objects,
              left: left,
              stop: stop,
            ),
          );
          final ({String base, String objects})? lent = base != null
              ? null
              : await during(
                  'asking the mailbox which files one of them has',
                  kCloudAskLimit,
                  (left) => _lentBase(branch, all, left: left, stop: stop),
                );
          await _publishOn(
            branch,
            tree,
            at: at,
            objects: objects,
            base: base ?? lent?.base,
            lent: lent?.objects,
            expect: expect,
            within: within,
            stop: stop,
            step: step,
            heard: heard,
            during: during,
            mayUploadGuest: mayUploadGuest,
          );
        },
        stop: stop,
        waits: (int before) =>
            step?.call('$before other snapshot(s) go out before it'),
      );
      return;
    }
    await _publishOn(
      branch,
      tree,
      at: at,
      objects: objects,
      expect: expect,
      within: within,
      stop: stop,
      step: step,
      heard: heard,
      during: during,
      mayUploadGuest: mayUploadGuest,
    );
  }

  /// [publishSnapshot] once it is known what it goes on top of: [base], whose
  /// trees are in [objects] or in [lent] ([_lentBase]).
  Future<void> _publishOn(
    String branch,
    String tree, {
    required String at,
    required String objects,
    String? base,
    String? lent,
    required String? expect,
    required Duration within,
    required Future<void>? stop,
    required void Function(String step)? step,
    required void Function()? heard,
    required Future<T> Function<T>(
      String name,
      Duration limit,
      Future<T> Function(Duration Function() left) work,
    )
    during,
    required bool Function()? mayUploadGuest,
  }) async {
    Future<List<String>> lacking() => during(
      'checking that every file to send is here',
      kCloudCheckLimit,
      (left) => _lacking(
        tree,
        base,
        objects: objects,
        lent: lent,
        left: left,
        stop: stop,
      ),
    );
    final List<String> away = await lacking();
    if (away.isNotEmpty) {
      await during(
        'downloading ${away.length} file(s) this clone lacks',
        kCloudFillLimit,
        (left) => _fill(away, at: at, left: left, stop: stop, heard: heard),
      );
      final List<String> still = await lacking();
      if (still.isNotEmpty) {
        throw CloudBoxError(
          '${still.length} file(s) of the snapshot are not in $at '
          '(${still.first})',
        );
      }
    }
    step?.call(kCloudSending);
    await publishTree(
      branch,
      tree,
      parent: base,
      expect: expect,
      mayUploadGuest: mayUploadGuest,
      objects: objects,
      lent: lent,
      within: within,
      stop: stop,
      heard: heard,
    );
  }

  /// The first commit of a snapshot branch, [branch]'s own if possible, of
  /// [all] there are, that is whole in [objects]; null: none, the next push
  /// carries everything. Always the first, never the tip: a branch stays two
  /// commits long, and a new machine downloads no history. Nothing here
  /// refers to it, so git drops it in time, and the next push starts from a
  /// new one. Whole: its trees. Files may be missing in a partial clone.
  Future<String?> _snapshotBase(
    String branch,
    Map<String, String> all, {
    required String objects,
    required Duration Function() left,
    Future<void>? stop,
  }) async {
    for (final String tip in _snapshotTips(branch, all).values) {
      try {
        final String base = (await git(
          <String>['rev-list', '--max-parents=0', tip, '--'],
          objects: objects,
          within: left(),
          stop: stop,
        )).trim();
        // Every tree of it is here.
        await git(
          <String>['ls-tree', '-r', '--name-only', base],
          objects: objects,
          within: left(),
          stop: stop,
        );
        return base;
      } on CloudBoxGaveUp {
        rethrow;
      } on CloudBoxError {
        // Pushed from another repository, or dropped here since.
      }
    }
    return null;
  }

  /// The commit of [all]'s snapshots like [branch]'s that is one of [tree] and
  /// is in [objects]; null: none.
  Future<String?> _commitOf(
    String tree,
    String branch,
    Map<String, String> all, {
    required String objects,
    required Duration Function() left,
    Future<void>? stop,
  }) async {
    for (final String tip in _snapshotTips(branch, all).values) {
      try {
        final String its = (await git(
          <String>['rev-parse', '--verify', '$tip^{tree}'],
          objects: objects,
          within: left(),
          stop: stop,
        )).trim();
        if (its == tree) return tip;
      } on CloudBoxGaveUp {
        rethrow;
      } on CloudBoxError {
        // Pushed from another repository.
      }
    }
    return null;
  }

  /// The snapshots of [all] that [branch] may go on top of, its own first.
  static Map<String, String> _snapshotTips(
    String branch,
    Map<String, String> all,
  ) => <String, String>{
    branch: ?all[branch],
    for (final MapEntry<String, String> e in all.entries)
      if (e.key != branch &&
          _placeBranch.firstMatch(e.key)?[3] ==
              _placeBranch.firstMatch(branch)?[3])
        e.key: e.value,
  };

  /// The first commit of a snapshot of the mailbox that is not here
  /// ([_snapshotBase] found none): its trees alone, downloaded into a
  /// repository of their own, whose object directory is [objects]. They say
  /// which files need not be sent again. A session's job comes in a repository
  /// that has nothing but it, so each of them sent all its 193 MB to every
  /// machine it ran on (2026-12-31). Null: there is none, or it cannot be had.
  Future<({String base, String objects})?> _lentBase(
    String branch,
    Map<String, String> all, {
    required Duration Function() left,
    Future<void>? stop,
  }) async {
    final Map<String, String> tips = _snapshotTips(branch, all);
    final String dir = '$repo-bases';
    final String objects = '${Directory(dir).absolute.path}/objects';
    if (tips.isEmpty) {
      return null;
    }
    try {
      if (!File('$dir/HEAD').existsSync()) {
        await _init(dir);
      } else if (!_basesSwept) {
        _basesSwept = true;
        await _dropTakes(dir);
      }
      final String base = await _taking(
        tips.keys.first,
        (String ref) async => (await git(
          <String>['rev-list', '--max-parents=0', ref, '--'],
          at: dir,
          within: left(),
          stop: stop,
        )).trim(),
        at: dir,
        kept: 'refs/heads/base',
        partial: true,
        within: left(),
        stop: stop,
      );
      return (base: base, objects: objects);
    } on CloudBoxGaveUp catch (e) {
      // It hung, or nobody wants the snapshot any more.
      if (!e.ranOut) rethrow;
      return null;
    } on CloudBoxError {
      return null;
    }
  }

  /// The files of [tree] that a push on top of [base] carries and [objects]
  /// has not.
  Future<List<String>> _lacking(
    String tree,
    String? base, {
    required String objects,
    String? lent,
    required Duration Function() left,
    Future<void>? stop,
  }) async {
    Future<String> gitThere(List<String> args, {String? input}) => git(
      args,
      input: input,
      objects: objects,
      lent: lent,
      within: left(),
      stop: stop,
    );
    final Set<String> files = <String>{};
    if (base == null) {
      // <mode> <type> <id>\t<path>
      for (final String e in (await gitThere(<String>[
        'ls-tree',
        '-r',
        '-z',
        tree,
      ])).split('\x00')) {
        if (e.split(RegExp(r'[ \t]')) case [_, 'blob', final String id, ...]) {
          files.add(id);
        }
      }
    } else {
      // :<mode> <mode> <id> <id> <status>, then the path.
      final List<String> out = (await gitThere(<String>[
        'diff-tree',
        '-r',
        '-z',
        '--no-renames',
        '--no-abbrev',
        base,
        tree,
      ])).split('\x00');
      for (int i = 0; i + 1 < out.length; i += 2) {
        final List<String> of = out[i].split(' ');
        // Not a deletion, nor a submodule's commit.
        if (of[1] != '000000' && of[1] != '160000') files.add(of[3]);
      }
    }
    if (files.isEmpty) return const <String>[];
    final String answer = await gitThere(<String>[
      'cat-file',
      '--batch-check=%(objectname)',
      '--buffer',
    ], input: '${files.join('\n')}\n');
    return <String>[
      for (final String line in answer.split('\n'))
        if (line.endsWith(' missing')) line.split(' ').first,
    ];
  }

  /// Downloads [files] into the partial clone at [at], in one go, the way git
  /// itself does when it misses one.
  Future<void> _fill(
    List<String> files, {
    required String at,
    required Duration Function() left,
    Future<void>? stop,
    void Function()? heard,
  }) async {
    final String config = await git(
      <String>['config', '--null', '--list'],
      at: at,
      within: left(),
      stop: stop,
    );
    final Set<String> from = <String>{
      for (final String e in config.split('\x00'))
        if (RegExp(
              r'^remote\.(.+)\.promisor\n(?:true|yes|on|1)$',
              caseSensitive: false,
            ).firstMatch(e)
            case final RegExpMatch m)
          m[1]!,
    };
    if (from.isEmpty) {
      throw CloudBoxError('$at is no partial clone: ${files.first} is lost');
    }
    for (final String name in from) {
      try {
        await _gitWithin(
          <String>[
            '-c',
            'fetch.negotiationAlgorithm=noop',
            '-c',
            'maintenance.auto=false',
            '-c',
            'gc.auto=0',
            'fetch',
            '--progress',
            '--no-tags',
            '--no-write-fetch-head',
            '--recurse-submodules=no',
            '--filter=blob:none',
            '--stdin',
            name,
          ],
          input: '${files.join('\n')}\n',
          at: at,
          within: left(),
          silence: kCloudFillSilence,
          stop: stop,
          heard: heard,
        );
        return;
      } on CloudBoxGaveUp {
        rethrow;
      } on CloudBoxError {
        // Another may have them.
        if (name == from.last) rethrow;
      }
    }
  }

  /// Makes [branch] a commit of [tree], an object of [objects] ([repo]'s own),
  /// on top of [parent] (none), or the [commit] there is of it already.
  Future<void> publishTree(
    String branch,
    String tree, {
    String? commit,
    String? parent,
    String? expect,
    bool Function()? mayUploadGuest,
    String? objects,
    String? lent,
    Duration? within,
    Future<void>? stop,
    void Function()? heard,
  }) async {
    commit ??= (await git(
      <String>[
        'commit-tree',
        tree,
        if (parent != null) ...<String>['-p', parent],
      ],
      objects: objects,
      lent: lent,
      input: '$branch\n',
    )).trim();
    if (_placeBranch.firstMatch(branch)?[3] == 'guest' &&
        mayUploadGuest?.call() != true) {
      throw CloudBoxError('guest snapshot upload is not authorized');
    }
    try {
      await git(
        <String>[
          'push',
          '--no-verify',
          heard == null ? '--quiet' : '--progress',
          expect == null
              ? '--force'
              : '--force-with-lease=refs/heads/$branch:$expect',
          remote,
          '$commit:refs/heads/$branch',
        ],
        objects: objects,
        lent: lent,
        within: within,
        stop: stop,
        heard: heard,
      );
    } on CloudBoxGaveUp {
      rethrow;
    } on CloudBoxError catch (e) {
      throw CloudNotSent(e.message);
    }
  }

  /// A machine's last word: [said] on its [outbox], and only if nobody has
  /// written to any of its [inboxes] (branch -> its tip, null for none, and
  /// what was read there) since. False: somebody has -- there is work
  /// (or word of it), and nothing was pushed. One push of all the branches,
  /// which the mailbox takes or refuses whole: work given at the very moment
  /// the machine leaves either keeps it or finds it gone, and is never left
  /// with a machine that no longer reads (BUG-6491). A scheduler whose first
  /// word to the machine this is finds it closed, and gives its work elsewhere.
  Future<bool> leave({
    required String outbox,
    required Map<String, ({String? tip, CloudIn read})> inboxes,
    required Map<String, String> said,
  }) async {
    Future<String> commit(String branch, Map<String, String> files) async =>
        (await git(<String>[
          'commit-tree',
          await _treeOf(files),
        ], input: '$branch\n')).trim();
    final String last = await commit(outbox, said);
    final Map<String, String> marks = <String, String>{
      for (final MapEntry<String, ({String? tip, CloudIn read})> e
          in inboxes.entries)
        e.key: await commit(e.key, <String, String>{
          kCloudStateFile: await store(
            CloudIn(
              wake: e.value.read.wake,
              left: true,
              pooled: e.value.read.pooled,
            ).encode(),
          ),
        }),
    };
    try {
      await git(<String>[
        'push',
        '--no-verify',
        '--quiet',
        '--atomic',
        for (final MapEntry<String, ({String? tip, CloudIn read})> e
            in inboxes.entries)
          '--force-with-lease=refs/heads/${e.key}:${e.value.tip ?? ''}',
        remote,
        for (final MapEntry<String, String> e in marks.entries)
          '${e.value}:refs/heads/${e.key}',
        '+$last:refs/heads/$outbox',
      ]);
      return true;
    } on CloudBoxError {
      // Refused, or the mailbox was not reached: the inboxes say which.
      final Map<String, String> now = await tips();
      if (inboxes.entries.every((e) => now[e.key] == e.value.tip)) rethrow;
      return false;
    }
  }

  Future<void> close() => _steps.close();
}
