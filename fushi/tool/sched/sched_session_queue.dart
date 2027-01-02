// A writing session is a client of the owner's scheduler. Git is only the
// transport. Never forward a daemon socket, a command, a path on the owner,
// a priority, or a CI identity. The owner constructs the entire placement.
//
// Branches of the mailbox (sched_cloud_box.dart), each written by one side:
//
//   claude/cloud-serve            the owner's: it is there, and which
//                                 protocol it speaks ([SessionQueue.beat]).
//                                 Without a fresh one nothing is sent.
//   <job>-<ms>                    the session's: job.json and the source.
//   <job>-result                  whoever is first, by compare-and-swap: the
//                                 owner `accepted`, or the session
//                                 `withdrawn` (it then runs the units itself:
//                                 nobody else ever will). Then the owner's
//                                 `result.json` ([SessionAnswer]).
//   <job>-said                    the owner's, to a session that `follows`:
//                                 where the job stands and what its batches
//                                 said so far ([_Telling]).
//   <job>-live                    the session's: it still waits. Its silence
//                                 ends an accepted job.
//   <job>-stop                    the session's: it does not wait any more.
//
// where <job> is claude/cloud-<desk>-job-<token>. Reading is idempotent on
// both sides: a git that fails is asked again at the next look, and only a
// time limit or content that is not ours ends a job. A push that fails may
// have got there all the same, or get there later: it says nothing. What
// became of it is read from the mailbox, or settled by a push only one side
// can win (<job>-result). Silence counts only while the mailbox could be read
// ([_Quiet]).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../test_flow/dist_plan.dart' show distBuildOf;
import '../test_flow/heavy_job.dart' show heavyStateDir;
import '../test_flow/heavy_offload.dart'
    show DistTestArgs, DistTestArgsParse, parseDistTestArgs;
import '../test_flow/heavy_urgent.dart' show heavyUrgentReason;
import '../test_flow/step_processes.dart'
    show doneElsewhere, kCallOffWithin, runsElsewhere;
import 'sched_client.dart';
import 'sched_cloud_box.dart';
import 'sched_launch.dart' show schedLockKey, schedProcessLocks, schedTryLock;
import 'sched_model.dart';
import 'sched_protocol.dart'
    show SchedSubmitWire, kSchedMessageFields, schedMs, schedUnitToJson;
import 'sched_proc.dart' show kDistPipeDrain;
import 'sched_quick.dart' show SchedPaces, kSchedQuickMost, schedKindQuick;
import 'sched_remote_cloud.dart' show schedCloudId;
import 'sched_stats.dart'
    show kSchedMeasuredWindow, schedJournals, schedReadPaces;
import 'sched_work.dart';

typedef SessionMailbox = ({String desk, String box});

SessionMailbox? sessionMailbox(String? workers) {
  if (workers == null) return null;
  final File file = File('$workers.session');
  if (!file.existsSync()) return null;
  final Object? data = jsonDecode(file.readAsStringSync());
  if (data case {
    'desk': final String desk,
    'box': final String box,
  } when kCloudDesk.hasMatch(desk) && box.isNotEmpty && !box.startsWith('-')) {
    return (desk: desk, box: box);
  }
  throw const FormatException('invalid scheduler session mailbox');
}

final Set<String> _cloud = <String>{
  for (final SchedCloudProvider p in SchedCloudProvider.values)
    for (int i = 1; i <= kCloudMachinesMost; i++) p.nodeName(i),
};

SchedJobHandle submitSessionJob(SchedClient client, SchedJobRequest r) {
  if (client.off != null ||
      !schedJobMayGoElsewhere(r) ||
      r.snapshot!.guest ||
      r.priority != SchedPriority.normal ||
      Platform.environment.containsKey(kSchedNoCloudEnv)) {
    return client.submit(r);
  }
  final SessionMailbox? mailbox = sessionMailbox(
    Platform.environment['FUSHI_DIST_CONFIG'],
  );
  if (mailbox == null) return client.submit(r);
  final Set<String> nodes = _cloud.intersection(r.nodes ?? _cloud);
  if (nodes.isEmpty) return client.submit(r);
  return SessionJob(
    mailbox,
    r,
    nodes,
    local: r.localAllowed && (r.nodes?.contains(kSchedLocalNode) ?? true)
        ? client
        : null,
  );
}

typedef _Json = Map<String, Object?>;

/// The format of everything above. The owner's says it in its beat: a session
/// sends nothing to one that speaks another.
const int kSessionProtocol = 2;
const String kSessionBeatBranch = 'claude/cloud-serve';

/// The owner's task looks every two minutes while nothing is asked for
/// (tool/cloud_session/install_handoff_task.ps1).
const Duration kSessionBeatFresh = Duration(minutes: 6);
const Duration kSessionBeatEvery = Duration(seconds: 60);

/// How long an accepted job goes on without a sign of its session.
const Duration kSessionLeaseKept = Duration(minutes: 10);

/// The most an accepted job may take.
const Duration kSessionJobMost = Duration(hours: 2);

/// A request older than this (by the two clocks) is nobody's: its session has
/// withdrawn it long before, or is gone.
const Duration _requestKept = Duration(minutes: 15);

/// How long what became of a job is still of use to anybody.
const Duration _recordKept = Duration(hours: 3);

/// The fields of `submit` the owner's machine says itself; every other one is
/// the session's and goes along, also one added later.
const Set<String> kSessionOwnerFields = <String>{
  'id',
  'kind',
  'label',
  'cwd',
  'worktreeRoot',
  'localBookMb',
  'localBookMeasured',
  'localAllowed',
  'snapshot',
  'prepareKey',
  'light',
  'worktreeExclusive',
  'priority',
};

/// The fields of `submit` that an owner of the same [kSessionProtocol] may not
/// know. It refuses what it does not know, so its beat says which of these it
/// takes, and another goes without: the job is right without them. Why it is
/// urgent is one; where that is not understood it is an ordinary one.
const Set<String> kSessionOptionalFields = <String>{'urgent'};

/// How often at most the owner says how a job goes (<job>-said); a third as
/// often when only the wait has got shorter. Each time is a push.
const Duration kSessionTellEvery = Duration(seconds: 20);

/// What silence is measured by: how far a clock has got that only runs on. A
/// test moves its own by hand, so that how fast its machine is says nothing.
typedef SessionClock = Duration Function();

final Stopwatch _running = Stopwatch()..start();
Duration _runningTime() => _running.elapsed;

class SessionTiming {
  const SessionTiming({
    this.poll = const Duration(seconds: 5),
    this.admit = const Duration(minutes: 5),
    this.renew = const Duration(minutes: 2),
    this.silent = const Duration(minutes: 10),
    this.clock = _runningTime,
  });
  final Duration poll;

  /// A request not accepted within this is withdrawn.
  final Duration admit;
  final Duration renew;

  /// The owner's machine, which has accepted, says nothing for this long: it
  /// is gone.
  final Duration silent;

  /// What [silent] is measured by.
  final SessionClock clock;
}

/// For how long the other side has given no sign, by what could be read of
/// the mailbox: the time between two looks that both saw it. While it cannot
/// be read nobody can tell the far side from the way there.
class _Quiet {
  _Quiet(this._clock) : _looked = _clock();
  final SessionClock _clock;
  Duration _looked;
  bool _saw = true;
  String? _sign;
  Duration time = Duration.zero;

  /// The mailbox was read; [sign] is the tip of what the other side renews.
  void look([String? sign]) {
    final Duration now = _clock();
    // Longer between two looks: nobody looked meanwhile (a machine asleep).
    if (_saw) {
      final Duration passed = now - _looked;
      time += passed < kSessionBeatEvery ? passed : kSessionBeatEvery;
    }
    _looked = now;
    _saw = true;
    if (sign != _sign) {
      _sign = sign;
      time = Duration.zero;
    }
  }

  void missed() => _saw = false;
}

/// The owner did not run any of it.
class SessionNotRun implements Exception {
  const SessionNotRun(this.why);
  final String why;
  @override
  String toString() => why;
}

/// What came of a job: what its batches said, and why it ended early (null: it
/// did not). Both, always: a job cut short has results too.
class SessionAnswer {
  const SessionAnswer({this.events = const <_Json>[], this.end});
  final List<_Json> events;
  final Exception? end;

  String encode() => jsonEncode(<String, Object?>{
    'version': kSessionProtocol,
    'events': events,
    if (end case final SessionNotRun e)
      'end': <String, Object?>{'reason': 'notRun', 'why': e.why}
    else if (end case final Exception e)
      'end': schedEndFields(e),
  });

  static SessionAnswer decode(String text) {
    final Object? j = jsonDecode(text);
    if (j case {
      'version': kSessionProtocol,
      'events': final List<Object?> events,
    }) {
      return SessionAnswer(
        events: events.cast<_Json>(),
        end: switch (j['end']) {
          {'reason': 'notRun', 'why': final String why} => SessionNotRun(why),
          final _Json end => schedEndOf(end),
          _ => null,
        },
      );
    }
    throw const FormatException('unexpected job result');
  }
}

/// How a job goes, as its owner says it while it runs. Only a session that
/// asked for it is told (`follows` in job.json); one that is told by nobody
/// waits for the result alone, as before.
///
/// `state.json` has [queued] and how many parts there are, `<n>.json` a list of
/// events each. A part never changes: a push sends the new ones only. They are
/// the events of the [SessionAnswer], in its order, from the first on, so that
/// whoever has read k of them goes on with the k-th of that.
class _Told {
  const _Told({required this.parts, this.queued});
  final int parts;
  final SchedQueued? queued;

  String encode() => jsonEncode(<String, Object?>{
    'version': kSessionProtocol,
    'parts': parts,
    if (queued case final SchedQueued q)
      'queued': <String, Object?>{
        'ahead': q.ahead,
        'etaMs': ?q.eta?.inMilliseconds,
        'why': ?q.why,
      },
  });

  static _Told decode(String text) {
    final Object? j = jsonDecode(text);
    if (j case {'version': kSessionProtocol, 'parts': final int parts}) {
      return _Told(
        parts: parts,
        queued: switch (j['queued']) {
          {'ahead': final int ahead} && final _Json q => SchedQueued(
            ahead: ahead,
            eta: schedMs(q['etaMs']),
            why: q['why'] as String?,
          ),
          _ => null,
        },
      );
    }
    throw const FormatException('unexpected job state');
  }
}

/// All that is said of jobs leaves with [gap] between one push and the next,
/// however many jobs there are: the mailbox takes only so many a minute, and
/// the machines and the results go through it, too.
class _Pace {
  _Pace(this.gap);
  final Duration gap;
  final Stopwatch _clock = Stopwatch()..start();
  Duration _free = Duration.zero;

  /// Until it is the caller's turn, or [over].
  Future<void> turn(Future<void> over) async {
    final Duration now = _clock.elapsed;
    final Duration at = _free > now ? _free : now;
    _free = at + gap;
    if (at == now) return;
    final Completer<void> due = Completer<void>();
    final Timer timer = Timer(at - now, due.complete);
    await Future.any(<Future<void>>[due.future, over]);
    timer.cancel();
  }
}

/// The owner's side of <job>-said.
class _Telling {
  _Telling(this._box, this._branch, this._log, this._every, this._pace);
  final Duration _every;
  final _Pace _pace;
  final CloudBox _box;
  final String _branch;
  final void Function(String) _log;
  final Map<String, String> _files = <String, String>{};
  final List<_Json> _new = <_Json>[];
  SchedQueued? _queued;
  int _parts = 0;
  Timer? _next;
  Future<void> _pushing = Future<void>.value();
  final Stopwatch _since = Stopwatch();
  final Completer<void> _ended = Completer<void>();
  bool get _over => _ended.isCompleted;

  void event(_Json e) {
    _new.add(e);
    // It has begun: it waits for nothing.
    if (e['t'] == 'start') _queued = null;
    // The lines of a batch go with what ends it.
    if (e['t'] != 'line') _soon(_every);
  }

  void queued(SchedQueued q) {
    final bool only = _queued?.ahead == q.ahead && _queued?.why == q.why;
    _queued = q;
    _soon(only ? _every * 3 : _every);
  }

  Duration? _due;
  void _soon(Duration every) {
    if (_over) return;
    final Duration left = _since.isRunning
        ? every - _since.elapsed
        : Duration.zero;
    if (_due case final Duration due when due <= left) return;
    _next?.cancel();
    _due = left;
    _next = Timer(left.isNegative ? Duration.zero : left, () {
      _due = null;
      _next = null;
      _since
        ..reset()
        ..start();
      _pushing = _pushing.then((_) => _push());
    });
  }

  Future<void> _push() async {
    await _pace.turn(_ended.future);
    if (_over) return;
    final int n = _new.length;
    try {
      if (n > 0) {
        final String part = await _box.store(jsonEncode(_new.sublist(0, n)));
        // In the parts now, and no longer to be stored: also when the push of
        // it fails.
        _new.removeRange(0, n);
        _files['${_parts++}.json'] = part;
      }
      await _box.publish(_branch, <String, String>{
        ..._files,
        'state.json': await _box.store(
          _Told(parts: _parts, queued: _queued).encode(),
        ),
      });
    } on Exception catch (e) {
      // The next one says it too, and the result all of it.
      _log('shared scheduler $_branch: $e');
    }
  }

  Future<void> end() async {
    _ended.complete();
    _next?.cancel();
    await _pushing;
  }
}

/// The jobs this process has in a mailbox.
final Set<SessionJob> _out = <SessionJob>{};

/// Calls off what this process still has in a mailbox: before it ends.
Future<void> endSessionJobs() async {
  await Future.wait(<Future<void>>[
    for (final SessionJob j in _out.toList()) j._callOff(),
  ]).timeout(kCallOffWithin, onTimeout: () => const <void>[]);
}

/// One independent branch per submission. The source subtree and description
/// land together. No history, checkout, CI secrets or private Git refs.
class SessionJob implements SchedJobHandle {
  SessionJob(
    this.mailbox,
    this.request,
    this.nodes, {
    this.local,
    this.timing = const SessionTiming(),
    Directory? records,
    SchedPaces Function()? paces,
  }) : _records = records ?? Directory('${heavyStateDir().path}/session-jobs'),
       _readPaces = paces ?? _pacesHere {
    more(request.units);
  }
  final SessionMailbox mailbox;
  final SchedJobRequest request;
  final Set<String> nodes;
  final SessionTiming timing;

  /// This machine's scheduler, when the units may run here.
  final SchedClient? local;
  final Directory _records;
  final SchedPaces Function() _readPaces;
  late final SchedPaces _paces = _readPaces();

  static SchedPaces _pacesHere() => schedReadPaces(
    schedJournals(heavyStateDir()),
    since: DateTime.now().subtract(kSchedMeasuredWindow),
  );
  SchedJobHandle? _here;

  /// The units this machine cannot run, on their way elsewhere while it runs
  /// the others ([_runNow]).
  Future<List<SchedUnit>>? _aside;
  @override
  final String id = schedCloudId();
  final StreamController<SchedJobEvent> _events =
      StreamController<SchedJobEvent>();
  @override
  Stream<SchedJobEvent> get events => _events.stream;
  final Completer<void> _stop = Completer<void>();
  final Map<int, Set<String>> _avoid = <int, Set<String>>{};
  final List<SchedUnit> _pending = <SchedUnit>[];
  final Stopwatch _since = Stopwatch()..start();
  bool _busy = false;

  /// Something of it ran: nothing it asks for from now on is a wait for the
  /// job to start.
  bool _started = false;

  /// While a request of it is in the mailbox: done once it is not.
  Completer<void>? _away;

  void _say(SchedJobEvent e) {
    if (!_events.isClosed) _events.add(e);
  }

  @override
  void more(List<SchedUnit> units, {Map<int, String> avoid = const {}}) {
    avoid.forEach((int i, String n) => (_avoid[i] ??= <String>{}).add(n));
    _pending.addAll(units);
    if (!_busy && _pending.isNotEmpty && !_stop.isCompleted) {
      _busy = true;
      unawaited(_run());
    }
  }

  bool _mayRunHere(int unit) =>
      local != null && _avoid[unit]?.contains(kSchedLocalNode) != true;

  Future<void> _run() async {
    final Directory tmp = Directory.systemTemp.createTempSync('fushi-submit-');
    final CloudBox box = CloudBox(
      repo: '${tmp.path}/box.git',
      remote: mailbox.box,
      scratch: tmp,
    );
    final Future<void> swept = _callOffOrphans(box);
    try {
      while (!_stop.isCompleted && _pending.isNotEmpty) {
        List<SchedUnit> units = _pending.toList();
        _pending.clear();
        // Minutes of work that can start here now are over before a machine
        // elsewhere has the source.
        if (_quick(units)) units = await _runNow(box, units);
        if (units.isEmpty) continue;
        final List<SchedUnit> here = await _elsewhere(box, units);
        if (here.isNotEmpty) await _runHere(here);
      }
      if (!_stop.isCompleted) _say(const SchedJobDone());
    } on Object catch (e) {
      if (!_stop.isCompleted) {
        _say(
          SchedJobEnded(switch (e) {
            SchedHopeless() => e,
            SchedSuperseded() => e,
            SchedJobTimedOut() => e,
            SchedJobCancelled() => e,
            SchedFailed() => e,
            _ => SchedFailed('shared scheduler: $e'),
          }),
        );
      }
      // What of it is in the mailbox ends with it.
      if (_aside != null && !_stop.isCompleted) _stop.complete();
    } finally {
      _busy = false;
      await _aside?.then<void>((_) {}, onError: (_) {});
      await swept;
      await box.close();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    }
  }

  /// Has the owner's machine run [units], and says which nobody can; the units
  /// it did not take that may run here.
  Future<List<SchedUnit>> _elsewhere(
    CloudBox box,
    List<SchedUnit> units,
  ) async {
    final Set<String> allowed = nodes.difference(<String>{
      for (final SchedUnit u in units) ...?_avoid[u.id],
    });
    final List<SchedUnplaceable> back = allowed.isEmpty
        ? <SchedUnplaceable>[
            _all(units, 'no other shared node', stalled: false),
          ]
        : await _round(box, units, allowed);
    final Set<int> here = <int>{};
    for (final SchedUnplaceable e in back) {
      final List<int> mine = e.units.where(_mayRunHere).toList();
      here.addAll(mine);
      if (mine.isNotEmpty) {
        _say(SchedNote('Shared scheduler: ${e.why}; running it here'));
      }
      if (mine.length == e.units.length) continue;
      _say(
        SchedUnplaceable(
          units: e.units.where((int u) => !mine.contains(u)).toList(),
          why: e.why,
          noNode: e.noNode,
          stalled: e.stalled,
        ),
      );
    }
    return <SchedUnit>[
      for (final SchedUnit u in units)
        if (here.contains(u.id)) u,
    ];
  }

  /// [stalled]: it may be otherwise later.
  static SchedUnplaceable _all(
    List<SchedUnit> units,
    String why, {
    bool stalled = true,
  }) => SchedUnplaceable(
    units: <int>[for (final SchedUnit u in units) u.id],
    why: why,
    stalled: stalled,
  );

  bool _quick(List<SchedUnit> units) =>
      schedKindQuick(request.kind) &&
      units.every((SchedUnit u) => _mayRunHere(u.id)) &&
      _paces.estimateMs(
            units.fold<int>(0, (int ms, SchedUnit u) => ms + u.weightMs),
            const <String>[kSchedLocalNode],
            request.kind,
          ) <=
          kSchedQuickMost.inMilliseconds;

  /// What is left of the wait asked for; null: no limit.
  Duration? get _waitLeft {
    final Duration? most = request.waitMax;
    if (most == null || _started) return null;
    final Duration left = most - _since.elapsed;
    const Duration least = Duration(seconds: 1);
    return left > least ? left : least;
  }

  SchedJobRequest _part(List<SchedUnit> units, Map<String, Object?> changes) =>
      schedRequestWith(request, <String, Object?>{
        'units': units.map(schedUnitToJson).toList(),
        'waitMaxMs': _waitLeft?.inMilliseconds,
        ...changes,
      });

  /// Nobody's answer to a request yet, or one that cannot be asked for: why,
  /// or null when the owner's machine is there. Adds to [takes] which of
  /// [kSessionOptionalFields] it knows.
  Future<String?> _ownerAway(CloudBox box, Set<String> takes) async {
    for (int attempt = 1; ; attempt++) {
      try {
        if ((await box.tips())[kSessionBeatBranch] == null) {
          return 'the owner\'s machine takes no jobs of sessions';
        }
        final String? oid = (await box.fetch(
          kSessionBeatBranch,
        ))[kCloudStateFile];
        final Object? said = oid == null
            ? null
            : jsonDecode(await box.read(oid));
        if (said case {'protocol': kSessionProtocol, 'atMs': final int at}) {
          if (said['takes'] case final List<Object?> known) {
            takes.addAll(kSessionOptionalFields.where(known.contains));
          }
          final Duration age = Duration(
            milliseconds: DateTime.now().millisecondsSinceEpoch - at,
          );
          return age.abs() < kSessionBeatFresh
              ? null
              : 'the owner\'s machine is away (last heard of '
                    '${age.inMinutes} min ago)';
        }
        return 'the owner\'s machine and this checkout are of different '
            'versions';
      } on FormatException {
        return 'the owner\'s machine cannot be understood';
      } on CloudBoxError catch (e) {
        if (attempt == 3 || _stop.isCompleted) {
          return 'the mailbox cannot be read ($e)';
        }
        await Future.any<void>(<Future<void>>[
          _stop.future,
          Future<void>.delayed(timing.poll),
        ]);
      }
    }
  }

  /// Has the owner's scheduler run [units] on [allowed]; what comes back are
  /// the units nobody has started.
  Future<List<SchedUnplaceable>> _round(
    CloudBox box,
    List<SchedUnit> units,
    Set<String> allowed,
  ) async {
    final Set<String> takes = <String>{};
    final String? away = await _ownerAway(box, takes);
    if (_stop.isCompleted) return const <SchedUnplaceable>[];
    if (away != null) return <SchedUnplaceable>[_all(units, away)];
    final SchedSnapshot source = request.snapshot!;
    final String token = schedCloudId();
    final String prefix = 'claude/cloud-${mailbox.desk}-job-$token';
    final String result = '$prefix-result';
    final _Json job = schedSubmitOf(
      token,
      _part(units, <String, Object?>{'nodes': allowed.toList()}),
    ).toJson();
    final String tree;
    try {
      final String blob = (await box.git(
        <String>['hash-object', '-w', '--stdin'],
        at: source.repoRoot,
        input: jsonEncode(<String, Object?>{
          'version': kSessionProtocol,
          'tree': source.tree,
          'follows': true,
          'job': <String, Object?>{
            for (final MapEntry<String, Object?> e in job.entries)
              if (e.key != 't' &&
                  !kSessionOwnerFields.contains(e.key) &&
                  (!kSessionOptionalFields.contains(e.key) ||
                      takes.contains(e.key)))
                e.key: e.value,
          },
        }),
      )).trim();
      tree = (await box.git(
        <String>['mktree'],
        at: source.repoRoot,
        input:
            '100644 blob $blob\tjob.json\n040000 tree ${source.tree}\tsource\n',
      )).trim();
    } on CloudBoxError catch (e) {
      return <SchedUnplaceable>[_all(units, 'the job could not be made ($e)')];
    }
    final Duration admit = switch (_waitLeft) {
      final Duration left when left < timing.admit => left,
      _ => timing.admit,
    };
    final String branch = '$prefix-${DateTime.now().millisecondsSinceEpoch}';
    final Completer<void> inBox = _away = Completer<void>();
    // On record before it is sent: whatever ends this process, the next one
    // calls it off.
    final _SentJob sent = _SentJob.write(_records, token, <String, Object?>{
      'box': mailbox.box,
      'prefix': prefix,
      'atMs': DateTime.now().millisecondsSinceEpoch,
    });
    _out.add(this);
    runsElsewhere(_callOff);
    bool over = false;
    try {
      _say(SchedNote('Sending $token to the shared scheduler'));
      sent.tell();
      // Not whether it got there: an answer that is lost on its way, or too
      // late, fails a push that arrives.
      bool pushed = true;
      String? trouble;
      try {
        await box.publishSnapshot(
          branch,
          tree,
          at: source.repoRoot,
          whole: true,
          expect: '',
          within: timing.admit,
          stop: _stop.future,
        );
      } on CloudBoxError catch (e) {
        pushed = false;
        trouble = '$e';
      }
      final Stopwatch waited = Stopwatch()..start();
      final Stopwatch renewed = Stopwatch()..start();
      final _Quiet owner = _Quiet(timing.clock);
      final _Quiet asked = _Quiet(timing.clock);
      Stopwatch? taken;
      String? seen;
      String? told;
      int parts = 0;
      final _Hearing hearing = _Hearing(this);
      bool heldBack = false;
      int renewals = 0;
      while (!_stop.isCompleted) {
        try {
          if (renewed.elapsed >= timing.renew) {
            renewed.reset();
            sent.tell();
            await box.publish('$prefix-live', <String, String>{
              'beat': await box.store('${++renewals}'),
            });
          }
          final Map<String, String> tips = await box.tips();
          owner.look(tips[kSessionBeatBranch]);
          asked.look();
          if (tips['$prefix-said'] case final String tip
              when tip != told && !tips.containsKey('$prefix-stop')) {
            final Map<String, String> files = await box.fetch('$prefix-said');
            final _Told now = _Told.decode(
              await box.read(files['state.json'] ?? ''),
            );
            for (; parts < now.parts; parts++) {
              await hearing.more(
                (jsonDecode(await box.read(files['$parts.json']!))
                        as List<Object?>)
                    .cast<_Json>(),
              );
            }
            told = tip;
            if (now.queued case final SchedQueued q) _say(q);
            sent.tell(now.queued, _started);
          }
          if (tips[result] case final String tip when tip != seen) {
            final Map<String, String> files = await box.fetch(result);
            if (files['result.json'] case final String oid) {
              final SessionAnswer answer = SessionAnswer.decode(
                await box.read(oid),
              );
              over = true;
              return await hearing.end(answer, units);
            }
            if (files.containsKey('withdrawn')) {
              over = true;
              return <SchedUnplaceable>[_all(units, 'nobody took the job')];
            }
            if (!files.containsKey('accepted')) {
              throw const FormatException('unexpected job result');
            }
            seen = tip;
            taken = Stopwatch()..start();
            _say(const SchedNote('Shared scheduler accepted the job'));
          }
          if (taken != null) {
            if (owner.time > timing.silent) {
              throw SchedFailed(
                'the owner\'s machine took the job and went silent '
                '${owner.time.inMinutes} min ago',
              );
            }
          } else if (heldBack && !pushed && !tips.containsKey(branch)) {
            // Neither the job nor its withdrawal got there: this mailbox takes
            // nothing from here. Should the job arrive yet, it is called off
            // like any other nobody waits for, by whoever gets through first
            // ([finally], [_callOffOrphans], the owner's lease).
            return <SchedUnplaceable>[
              _all(units, 'the job could not be sent ($trouble)'),
            ];
          } else if (!pushed || waited.elapsed > admit) {
            try {
              await box.publish(result, <String, String>{
                'withdrawn': await box.store(token),
              }, expect: '');
              // Also for a job that is still on its way: its result is there.
              over = true;
              return <SchedUnplaceable>[
                _all(
                  units,
                  pushed
                      ? 'nobody took the job'
                      : 'the job could not be sent ($trouble)',
                ),
              ];
            } on CloudBoxError {
              // Taken this moment, or not reached: the next look says.
              heldBack = true;
            }
          }
        } on CloudBoxError catch (e) {
          if (_stop.isCompleted) break;
          owner.missed();
          asked.missed();
          if (trouble == null) {
            _say(SchedNote('Shared scheduler mailbox: $e; looking again'));
          }
          trouble = '$e';
        }
        if (taken == null && asked.time > admit + timing.silent ||
            (taken ?? waited).elapsed > kSessionJobMost + timing.silent) {
          throw const SchedFailed(
            'the owner\'s machine did not answer in time',
          );
        }
        await Future.any<void>(<Future<void>>[
          _stop.future,
          Future<void>.delayed(timing.poll),
        ]);
      }
      return const <SchedUnplaceable>[];
    } finally {
      if (!over) over = await _callOffIn(box, prefix);
      sent.close(done: over);
      _out.remove(this);
      doneElsewhere(_callOff);
      inBox.complete();
    }
  }

  static Future<bool> _callOffIn(CloudBox box, String prefix) async {
    for (int attempt = 0; attempt < 3; attempt++) {
      try {
        await box.publish('$prefix-stop', const <String, String>{});
        return true;
      } on CloudBoxError {
        // Once more; then the next job of this machine does it, or the
        // owner's, when it hears no more of this one.
      }
    }
    return false;
  }

  /// Calls off the jobs of processes that ended without doing it.
  Future<void> _callOffOrphans(CloudBox box) async {
    final List<_SentJob> orphans;
    try {
      orphans = _SentJob.orphans(_records);
    } on FileSystemException {
      // Another one is at them, or the disk is not ours to read: the owner's
      // machine ends a job it hears no more of.
      return;
    }
    for (final _SentJob o in orphans) {
      final Object? prefix = o.said['prefix'];
      final Object? at = o.said['atMs'];
      final bool counts =
          prefix is String &&
          at is int &&
          DateTime.now().millisecondsSinceEpoch - at <
              _recordKept.inMilliseconds;
      o.close(
        done:
            !counts ||
            // Of another mailbox: left to a job that goes there.
            o.said['box'] == mailbox.box && await _callOffIn(box, prefix),
      );
    }
  }

  /// Takes the request out of the mailbox, and says nothing more.
  Future<void> _callOff() async {
    if (!_stop.isCompleted) _stop.complete();
    await _away?.future;
  }

  @override
  void cancel() {
    if (!_stop.isCompleted) _stop.complete();
    _here?.cancel();
    if (!_events.isClosed) unawaited(_events.close());
  }

  @override
  void localDone(
    String task, {
    int? exitCode,
    Duration? ran,
    int? peakMb,
    String? infra,
  }) => _here?.localDone(
    task,
    exitCode: exitCode,
    ran: ran,
    peakMb: peakMb,
    infra: infra,
  );

  @override
  bool localBegan(String task) => _here?.localBegan(task) ?? false;

  SchedJobHandle _hereWith(
    List<SchedUnit> units, [
    Map<String, Object?> changes = const <String, Object?>{},
  ]) => _here = local!.submit(
    _part(units, <String, Object?>{
      'snapshot': null,
      'nodes': const <String>[kSchedLocalNode],
      ...changes,
    }),
  );

  /// Has this machine's scheduler run [units], which nobody else will.
  Future<void> _runHere(List<SchedUnit> units) async {
    if (_stop.isCompleted) return;
    final SchedJobHandle here = _hereWith(units);
    try {
      await for (final SchedJobEvent e in here.events) {
        if (_stop.isCompleted || e is SchedJobDone) return;
        if (e is SchedJobEnded) throw e.reason;
        if (e is SchedRunLocal) _started = true;
        _say(e);
      }
      if (_stop.isCompleted) return;
      throw const SchedFailed('session scheduler disconnected');
    } finally {
      here.cancel();
      _here = null;
    }
  }

  /// Has this machine run what of [units] it can start at once; what it cannot
  /// is returned, or already on its way elsewhere when the rest starts here.
  /// One suite of another platform must not take the whole batch along.
  Future<List<SchedUnit>> _runNow(CloudBox box, List<SchedUnit> units) async {
    if (_stop.isCompleted) return const <SchedUnit>[];
    const Duration soon = Duration(seconds: 3);
    final SchedJobHandle here = _hereWith(units, <String, Object?>{
      'waitMaxMs': soon.inMilliseconds,
    });
    final Set<int> not = <int>{};
    bool began = false;
    bool done = false;
    List<SchedUnit> takeNot() {
      final List<SchedUnit> out = <SchedUnit>[
        for (final SchedUnit u in units)
          if (not.contains(u.id)) u,
      ];
      not.clear();
      return out;
    }

    try {
      await for (final SchedJobEvent e in here.events) {
        if (_stop.isCompleted) return const <SchedUnit>[];
        if (e is SchedJobDone) {
          done = true;
          break;
        }
        if (e is SchedUnplaceable) {
          not.addAll(e.units);
          // Not this machine's to run, whatever comes of it elsewhere.
          if (!e.stalled) {
            for (final int u in e.units) {
              (_avoid[u] ??= <String>{}).add(kSchedLocalNode);
            }
          }
          if (!began && not.length == units.length) return units;
          continue;
        }
        if (!began) {
          if (e is SchedQueued) continue;
          if (e is SchedJobEnded && e.reason is SchedHopeless) return units;
        }
        if (e is SchedJobEnded) throw e.reason;
        if (e is SchedRunLocal) {
          began = _started = true;
          if (not.isNotEmpty) {
            _aside ??= _elsewhere(box, takeNot())..ignore();
          }
        }
        _say(e);
      }
      if (_stop.isCompleted) return const <SchedUnit>[];
      if (!done) throw const SchedFailed('session scheduler disconnected');
    } finally {
      here.cancel();
      _here = null;
    }
    final Future<List<SchedUnit>>? aside = _aside;
    if (aside != null) {
      final List<SchedUnit> back = await aside;
      _aside = null;
      if (back.isNotEmpty) await _runHere(back);
    }
    return takeNot();
  }
}

/// Hands on what the owner says of a job: each event once, whether it was told
/// while the job ran or comes with its result.
class _Hearing {
  _Hearing(this._job);
  final SessionJob _job;
  int _heard = 0;

  /// What came back unrun. What becomes of it is known at the end.
  final List<SchedUnplaceable> _back = <SchedUnplaceable>[];

  Future<void> more(Iterable<_Json> events) async {
    for (final _Json event in events) {
      if (_job._stop.isCompleted) return;
      final SchedJobEvent e = _decode(event);
      _heard++;
      if (e is SchedUnplaceable) {
        _back.add(e);
        continue;
      }
      if (e is SchedRemoteStarted) _job._started = true;
      _job._say(e);
      await Future<void>.value();
    }
  }

  /// What [answer] says of [units]. The batches that ended count whatever
  /// ended the job.
  Future<List<SchedUnplaceable>> end(
    SessionAnswer answer,
    List<SchedUnit> units,
  ) async {
    await more(answer.events.skip(_heard));
    if (_job._stop.isCompleted) return const <SchedUnplaceable>[];
    switch (answer.end) {
      case null:
        return _back;
      case SessionNotRun(:final String why):
        return <SchedUnplaceable>[SessionJob._all(units, why)];
      case final Exception end:
        _back.forEach(_job._say);
        throw end;
    }
  }
}

/// Where this machine's jobs stand in a mailbox, for `heavy.dart --status`. A
/// process that waits for one renews its line; an old one is of none.
List<String> sessionJobLines({Directory? records, DateTime? now}) {
  final Directory dir = _SentJob.told(
    records ?? Directory('${heavyStateDir().path}/session-jobs'),
  );
  if (!dir.existsSync()) return const <String>[];
  return <String>[
    for (final File f in dir.listSync().whereType<File>())
      if ((now ?? DateTime.now()).difference(f.statSync().modified) <
          kSessionLeaseKept)
        'shared job ${f.uri.pathSegments.last}: '
            '${f.readAsStringSync().trim()}',
  ];
}

/// A job on its way through a mailbox, on this machine's disk. Locked by the
/// process that waits for it: one that is not is an orphan.
class _SentJob {
  _SentJob._(this._file, this._lock, this.said);

  factory _SentJob.write(Directory dir, String token, _Json said) {
    dir.createSync(recursive: true);
    final File file = File('${dir.path}/$token.json');
    // Locked before there is anything in it: nobody takes it for an orphan.
    final RandomAccessFile? lock = schedTryLock(file)
      ?..writeStringSync(jsonEncode(said))
      ..flushSync();
    return _SentJob._(file, lock, said).._register();
  }

  final File _file;
  final RandomAccessFile? _lock;
  final _Json said;

  void _register() => schedProcessLocks[schedLockKey(_file)] = this;

  static List<_SentJob> orphans(Directory dir) => <_SentJob>[
    if (dir.existsSync())
      for (final File f in dir.listSync().whereType<File>())
        if (!schedProcessLocks.containsKey(schedLockKey(f)))
          if (schedTryLock(f) case final RandomAccessFile lock)
            _SentJob._(f, lock, _read(lock)).._register(),
  ];

  // Through the lock's own handle: closing another one of the same file would
  // let go of it (POSIX), and Windows lets nobody else read it.
  static _Json _read(RandomAccessFile f) {
    try {
      f.setPositionSync(0);
      final Object? j = jsonDecode(utf8.decode(f.readSync(f.lengthSync())));
      return j is _Json ? j : const <String, Object?>{};
    } on Exception {
      // Cut short.
      return const <String, Object?>{};
    }
  }

  /// The record itself is locked, and Windows lets nobody read it: what
  /// others may see is beside it.
  static Directory told(Directory records) => Directory('${records.path}-told');
  File get _told => File(
    '${told(_file.parent).path}/'
    '${_file.uri.pathSegments.last.replaceAll('.json', '')}',
  );
  String _line = 'sent';

  /// Says where the job stands; without anything new, that somebody waits.
  void tell([SchedQueued? queued, bool started = false]) {
    if (queued != null) {
      final int? min = queued.eta?.inMinutes;
      _line =
          'queued, ${queued.ahead} ahead'
          '${min == null ? '' : ', about $min min'}'
          '${queued.why == null ? '' : ' (${queued.why})'}';
    } else if (started) {
      _line = 'running';
    }
    try {
      told(_file.parent).createSync(recursive: true);
      _told.writeAsStringSync('$_line\n');
    } on FileSystemException {
      // Nobody's result.
    }
  }

  void close({required bool done}) {
    schedProcessLocks.remove(schedLockKey(_file));
    try {
      if (_told.existsSync()) _told.deleteSync();
    } on FileSystemException {
      // It is old soon.
    }
    _lock?.closeSync();
    if (!done) return;
    try {
      _file.deleteSync();
    } on FileSystemException {
      // The next one finds it, and calls off what is over.
    }
  }
}

_Json? _encode(SchedJobEvent e, {String taskPrefix = ''}) => switch (e) {
  SchedRemoteStarted() => <String, Object?>{
    't': 'start',
    'task': '$taskPrefix${e.task}',
    'node': e.node,
    'slot': e.slot,
    'units': e.units,
  },
  SchedRemoteLine() => <String, Object?>{
    't': 'line',
    'task': '$taskPrefix${e.task}',
    'line': e.line,
  },
  SchedRemoteDone() => <String, Object?>{
    't': 'done',
    'task': '$taskPrefix${e.task}',
    'node': e.node,
    'code': e.exitCode,
    'ms': e.ran.inMilliseconds,
    'infra': ?e.infra,
  },
  SchedRemoteLost() => <String, Object?>{
    't': 'lost',
    'task': '$taskPrefix${e.task}',
    'node': e.node,
    'why': e.why,
  },
  SchedUnplaceable() => <String, Object?>{
    't': 'no',
    'units': e.units,
    'why': e.why,
    'none': e.noNode,
    'stalled': e.stalled,
  },
  _ => null,
};

SchedJobEvent _decode(_Json j) {
  List<int> units() => (j['units']! as List<Object?>).cast<int>();
  String task() => j['task']! as String;
  String node() => j['node']! as String;
  String why() => j['why']! as String;
  return switch (j['t']) {
    'start' => SchedRemoteStarted(
      task: task(),
      node: node(),
      slot: j['slot']! as int,
      units: units(),
    ),
    'line' => SchedRemoteLine(task(), j['line']! as String),
    'done' => SchedRemoteDone(
      task: task(),
      node: node(),
      exitCode: j['code']! as int,
      ran: Duration(milliseconds: j['ms']! as int),
      infra: j['infra'] as String?,
    ),
    'lost' => SchedRemoteLost(task: task(), node: node(), why: why()),
    'no' => SchedUnplaceable(
      units: units(),
      why: why(),
      noNode: j['none'] == true,
      stalled: j['stalled'] == true,
    ),
    _ => throw const FormatException('unknown shared job event'),
  };
}

/// What the owner's machine knows of a job it took, on disk from before it
/// takes it until its session can read what came of it. One process at a time
/// has them (tool/cloud_handoff.dart serve.lock): what is here and not at work
/// is left over.
class _TakenJob {
  _TakenJob(
    this._dir,
    this.prefix, {
    required this.claim,
    required this.atMs,
    this.submitted = false,
    this.answer,
  });
  final Directory _dir;
  final String prefix;

  /// The blob its `accepted` is.
  final String claim;
  final int atMs;

  /// The scheduler may have begun it.
  bool submitted;

  /// [SessionAnswer.encode].
  String? answer;

  File get _file => File('${_dir.path}/${prefix.split('-').last}.json');

  void write() {
    _dir.createSync(recursive: true);
    // Whole or not at all.
    File('${_file.path}.tmp')
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'prefix': prefix,
          'claim': claim,
          'atMs': atMs,
          'submitted': submitted,
          'answer': answer,
        }),
        flush: true,
      )
      ..renameSync(_file.path);
  }

  void delete() {
    if (_file.existsSync()) _file.deleteSync();
  }

  static List<_TakenJob> all(Directory dir) {
    final List<_TakenJob> out = <_TakenJob>[];
    if (!dir.existsSync()) return out;
    final int now = DateTime.now().millisecondsSinceEpoch;
    for (final File f in dir.listSync().whereType<File>()) {
      if (!f.path.endsWith('.json')) continue;
      Object? said;
      try {
        said = jsonDecode(utf8.decode(f.readAsBytesSync()));
      } on FormatException {
        // Not one of ours.
      } on FileSystemException {
        // Held just now, or gone since: the next look reads it.
        continue;
      }
      if (said case {
        'prefix': final String prefix,
        'claim': final String claim,
        'atMs': final int at,
        'submitted': final bool submitted,
        'answer': final String? answer,
      } when now - at < _recordKept.inMilliseconds) {
        out.add(
          _TakenJob(
            dir,
            prefix,
            claim: claim,
            atMs: at,
            submitted: submitted,
            answer: answer,
          ),
        );
      } else {
        try {
          f.deleteSync();
        } on FileSystemException {
          // The next look does it.
        }
      }
    }
    return out;
  }
}

/// A job at work here, and the last sign of its session.
class _ActiveJob {
  _ActiveJob(SessionClock clock) : session = _Quiet(clock);
  final Completer<Exception> stop = Completer<Exception>();
  final _Quiet session;

  void look(String prefix, Map<String, String> refs, Duration kept) {
    session.look(refs['$prefix-live']);
    if (stop.isCompleted) return;
    if (refs.containsKey('$prefix-stop')) {
      stop.complete(const SchedJobCancelled());
    } else if (session.time > kept) {
      stop.complete(
        SchedFailed('no sign of the session for ${kept.inMinutes} min'),
      );
    }
  }
}

/// Owner side. One poll serves all desks; each accepted job gets its own
/// scheduler connection, so a long run never serializes other submissions.
class SessionQueue {
  SessionQueue(
    this.box,
    this.connect,
    this.log, {
    required this.records,
    this.leaseKept = kSessionLeaseKept,
    this.clock = _runningTime,
    this.tellEvery = kSessionTellEvery,
  });
  final Duration tellEvery;
  late final _Pace _pace = _Pace(tellEvery ~/ 2);
  final CloudBox box;
  final Future<SchedClient> Function() connect;
  final void Function(String) log;
  final Directory records;
  final Duration leaseKept;

  /// What [leaseKept] is measured by.
  final SessionClock clock;
  final Map<String, _ActiveJob> _active = <String, _ActiveJob>{};
  final Stopwatch _beat = Stopwatch();

  /// Something is at work, or its session cannot read yet what came of it.
  bool get busy => working || _TakenJob.all(records).isNotEmpty;

  /// Something is at work this moment.
  bool get working => _active.isNotEmpty;
  static final RegExp _request = RegExp(
    r'^(claude/cloud-(d\d{8}x[0-9a-f]{8})-job-[0-9a-f]{16})-(\d{13})$',
  );

  /// Says that this machine takes jobs, once in [kSessionBeatEvery].
  Future<void> beat() async {
    if (_beat.isRunning && _beat.elapsed < kSessionBeatEvery) return;
    try {
      await box.publish(kSessionBeatBranch, <String, String>{
        kCloudStateFile: await box.store(
          jsonEncode(<String, Object?>{
            'protocol': kSessionProtocol,
            'atMs': DateTime.now().millisecondsSinceEpoch,
            'takes': kSessionOptionalFields.toList(),
          }),
        ),
      });
      _beat
        ..reset()
        ..start();
    } on Exception catch (e) {
      // Also a file of ours that is held just now: the next look says it.
      log('shared scheduler: $e');
    }
  }

  /// What [branch] asks for, while it is still of use.
  static ({String prefix, String desk})? _asked(String branch) {
    final RegExpMatch? m = _request.firstMatch(branch);
    return m == null || !_counts(int.parse(m[3]!))
        ? null
        : (prefix: m[1]!, desk: m[2]!);
  }

  static bool _counts(int atMs) =>
      (DateTime.now().millisecondsSinceEpoch - atMs).abs() <=
      _requestKept.inMilliseconds;

  /// One look at the mailbox: its branches, or null when it could not be read.
  void poll(Map<String, String>? refs) {
    if (refs == null) {
      for (final _ActiveJob a in _active.values) {
        a.session.missed();
      }
      return;
    }
    _active.forEach(
      (String prefix, _ActiveJob a) => a.look(prefix, refs, leaseKept),
    );
    for (final _TakenJob left in _TakenJob.all(records)) {
      if (_active.containsKey(left.prefix)) continue;
      _start(left.prefix, (_ActiveJob a) => _settle(left, refs, a));
    }
    // Bound simultaneous fetches of full source trees on the owner. The
    // scheduler alone assigns machines and decides how many batches run.
    for (final MapEntry<String, String> ref in refs.entries) {
      if (_active.length >=
          kCloudMachinesMost * SchedCloudProvider.values.length) {
        break;
      }
      final ({String prefix, String desk})? ask = _asked(ref.key);
      if (ask == null) continue;
      final String prefix = ask.prefix;
      if (_active.containsKey(prefix) ||
          refs.containsKey('$prefix-result') ||
          refs.containsKey('$prefix-stop')) {
        continue;
      }
      _start(
        prefix,
        (_ActiveJob a) async => _serve(
          // On record before the claim is pushed ([_settle]).
          _TakenJob(
            records,
            prefix,
            claim: await box.store('${schedCloudId()} ${ref.value}'),
            atMs: DateTime.now().millisecondsSinceEpoch,
          )..write(),
          ask.desk,
          ref,
          a.stop.future,
        ),
      );
    }
  }

  void _start(String prefix, Future<void> Function(_ActiveJob a) body) {
    final _ActiveJob a = _active[prefix] = _ActiveJob(clock);
    unawaited(
      body(a)
          .catchError((Object e) => log('shared scheduler $prefix: $e'))
          .whenComplete(() => _active.remove(prefix)),
    );
  }

  /// What an earlier look could not finish, or an earlier process.
  Future<void> _settle(
    _TakenJob job,
    Map<String, String> refs,
    _ActiveJob a,
  ) async {
    final String result = '${job.prefix}-result';
    // Nobody waits for it.
    if (refs.containsKey('${job.prefix}-stop')) return job.delete();
    if (job.answer == null) {
      if (!refs.containsKey(result) && !job.submitted) {
        // The claim is not there, and may still arrive: it is not given up
        // before the request is. The same claim once more is no second one.
        for (final MapEntry<String, String> ref in refs.entries) {
          final ({String prefix, String desk})? ask = _asked(ref.key);
          if (ask?.prefix == job.prefix) {
            return _serve(job, ask!.desk, ref, a.stop.future);
          }
        }
        if (!_counts(job.atMs)) job.delete();
        return;
      }
      // Withdrawn, or somebody else's.
      if (refs.containsKey(result) &&
          (await box.fetch(result))['accepted'] != job.claim) {
        return job.delete();
      }
      job
        ..answer = SessionAnswer(
          end: job.submitted
              ? const SchedFailed(
                  'the owner\'s machine stopped in the middle of the job',
                )
              : const SessionNotRun(
                  'the owner\'s machine stopped before it began the job',
                ),
        ).encode()
        ..write();
    }
    await _tell(job);
  }

  Future<void> _tell(_TakenJob job) async {
    await box.publish('${job.prefix}-result', <String, String>{
      'result.json': await box.store(job.answer!),
    });
    job.delete();
  }

  /// Claims what [ref] asks for, has it run, and says what came of it. A
  /// compare-and-swap claim precedes submission. Crashes cannot replay a job;
  /// a new owner never resumes an ambiguous submission.
  Future<void> _serve(
    _TakenJob job,
    String desk,
    MapEntry<String, String> ref,
    Future<Exception> stop,
  ) async {
    final String result = '${job.prefix}-result';
    try {
      await box.publish(result, <String, String>{
        'accepted': job.claim,
      }, expect: '');
    } on CloudBoxError {
      // Nothing there yet: [_settle] has it at the next look.
      if (!(await box.tips()).containsKey(result)) rethrow;
      // Withdrawn this moment, or it did land.
      if ((await box.fetch(result))['accepted'] != job.claim) {
        return job.delete();
      }
    }
    job
      ..answer = (await _answer(job, desk, ref, stop)).encode()
      ..write();
    await _tell(job);
  }

  Future<SessionAnswer> _answer(
    _TakenJob taken,
    String desk,
    MapEntry<String, String> ref,
    Future<Exception> stop,
  ) async {
    final Directory tmp = box.scratch.createTempSync('job-');
    final CloudBox stage = CloudBox(
      repo: '${tmp.path}/input.git',
      remote: box.remote,
      scratch: tmp,
    );
    // The scheduler gets as long as the source to answer, and no longer than
    // somebody waits.
    Future<T> answered<T>(Future<T> f) => Future.any(<Future<T>>[
      f,
      stop.then<T>((Exception e) => throw e),
    ]).timeout(const SessionTiming().admit);
    Future<SchedClient>? connecting;
    try {
      await stage.git(
        <String>[
          'fetch',
          '--no-tags',
          '--depth=1',
          '--quiet',
          box.remote,
          'refs/heads/${ref.key}',
        ],
        stop: stop.then<void>((_) {}),
        within: const SessionTiming().admit,
      );
      Future<String> rev(String name) async =>
          (await stage.git(<String>['rev-parse', '--verify', name])).trim();
      if (await rev('FETCH_HEAD') != ref.value) {
        throw const FormatException('request moved');
      }
      final String source = await rev('FETCH_HEAD:source');
      final String blob = await rev('FETCH_HEAD:job.json');
      if (int.parse(
            (await stage.git(<String>['cat-file', '-s', blob])).trim(),
          ) >
          4194304) {
        throw const FormatException('job too large');
      }
      final _Json j = jsonDecode(await stage.read(blob)) as _Json;
      if (j['version'] != kSessionProtocol || j['tree'] != source) {
        throw const FormatException('wrong source or protocol');
      }
      final String commit = (await stage.git(<String>[
        'commit-tree',
        source,
      ], input: 'Fushi session\n')).trim();
      final SchedJobRequest job = sessionRequest(
        j['job']! as _Json,
        SchedSnapshot(
          repoRoot: stage.repo,
          commit: commit,
          base: commit,
          tree: source,
        ),
        desk: desk,
      );
      final SchedClient client = await answered(connecting = connect());
      if (job.kind == SchedJobKind.native &&
          (await answered(
            client.placeable(
              SchedPlaceableRequest(
                kind: job.kind,
                works: <SchedWork>[job.work],
                capMb: job.localCapMb,
                flutterVersion: job.flutterVersion,
                nodes: job.nodes,
              ),
            ),
          )).single.isEmpty) {
        return const SessionAnswer(
          end: SessionNotRun('no free native cloud slot'),
        );
      }
      taken
        ..submitted = true
        ..write();
      log('shared scheduler ${taken.prefix} admitted');
      final _Telling? telling = j['follows'] == true
          ? _Telling(box, '${taken.prefix}-said', log, tellEvery, _pace)
          : null;
      final DateTime since = DateTime.now();
      final List<_Json> events = <_Json>[];
      final Set<int> doneUnits = <int>{};
      bool started = false;
      SchedJobRequest pending = job;
      int totalSize = 0;
      try {
        SchedClient now = client;
        for (int round = 0; ; round++) {
          now.since = since;
          final Duration elapsed = DateTime.now().difference(since);
          final Duration timeLeft = kSessionJobMost - elapsed;
          if (timeLeft <= Duration.zero) {
            return SessionAnswer(
              events: events,
              end: const SchedJobTimedOut(kSessionJobMost),
            );
          }
          final ({SessionAnswer answer, Set<int> done, bool started, int size})
          part = await _collect(
            now.submit(pending),
            stop,
            telling: telling,
            taskPrefix: round == 0 ? '' : 'h$round-',
            limit: timeLeft,
            initialSize: totalSize,
            initialEvents: events.length,
          );
          events.addAll(part.answer.events);
          totalSize = part.size;
          doneUnits.addAll(part.done);
          if (part.started) started = true;
          final bool retiring = switch (part.answer.end) {
            SchedFailed(retiring: true) => now.handedOver,
            _ => false,
          };
          if (!retiring) {
            return SessionAnswer(events: events, end: part.answer.end);
          }
          final List<SchedUnit> left = <SchedUnit>[
            for (final SchedUnit u in pending.units)
              if (!doneUnits.contains(u.id)) u,
          ];
          if (left.isEmpty) return SessionAnswer(events: events);
          final Duration passed = DateTime.now().difference(since);
          final Duration? maxRun = job.maxRun;
          if (maxRun != null && passed >= maxRun) {
            return SessionAnswer(events: events, end: SchedJobTimedOut(maxRun));
          }
          // Hand over only unfinished units, preserving queue position
          // ([SchedClient.since]) and all events already told.
          pending = schedRequestWith(job, <String, Object?>{
            'units': left.map(schedUnitToJson).toList(),
            if (started)
              'waitMaxMs': null
            else if (job.waitMax case final Duration w)
              'waitMaxMs': math.max(1, (w - passed).inMilliseconds),
            if (maxRun != null)
              'maxRunMs': math.max(1, (maxRun - passed).inMilliseconds),
          });
          log(
            'shared scheduler ${taken.prefix}: on to the next scheduler '
            '(${left.length} of ${job.units.length} unit(s) left)',
          );
          await now.close();
          now = await answered(connecting = connect());
        }
      } finally {
        await telling?.end();
      }
    } on Object catch (e) {
      log('shared scheduler ${taken.prefix}: $e');
      return SessionAnswer(
        end: taken.submitted
            ? (e is Exception ? e : SchedFailed('$e'))
            : SessionNotRun('not taken: $e'),
      );
    } finally {
      // Also the one that comes when nobody waits for it any more; and the
      // answer does not wait for a scheduler that does not.
      final Future<void>? closed = connecting?.then<void>(
        (SchedClient c) => c.close(),
        onError: (Object _) {},
      );
      try {
        await closed?.timeout(kDistPipeDrain, onTimeout: () {});
        await stage.close();
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      } on Object catch (e) {
        log('shared scheduler cleanup ${taken.prefix}: $e');
      }
    }
  }
}

/// The request a session's [j] ([kSessionOwnerFields] left out) comes to on
/// the owner's machine. Throws for anything a worker would refuse: found out
/// there, it would count against the machine.
SchedJobRequest sessionRequest(
  _Json j,
  SchedSnapshot source, {
  required String desk,
}) {
  for (final String field in j.keys) {
    // One of a newer session, dropped without a word otherwise.
    if (kSessionOwnerFields.contains(field) ||
        !kSchedMessageFields['submit']!.contains(field)) {
      throw FormatException('field $field is not the session\'s to say');
    }
  }
  final SchedWork work = SchedWork.fromJson(j['work']! as _Json);
  final SchedJobKind kind = switch (work) {
    SchedTestWork() => work.itest ? SchedJobKind.itest : SchedJobKind.test,
    SchedAnalyzeWork() => SchedJobKind.analyze,
    SchedBuildWork() => SchedJobKind.build,
    SchedNativeWork() => SchedJobKind.native,
    SchedGuestWork() => throw const FormatException(
      'guest snapshot not authorized',
    ),
  };
  int bounded(String field) => (schedMs(j[field]) ?? kSessionJobMost)
      .inMilliseconds
      .clamp(1, kSessionJobMost.inMilliseconds);
  final Object? runKey = j['runKey'];
  final Object? urgent = j['urgent'];
  final SchedJobRequest r = schedRequestOf(
    SchedSubmitWire.fromJson(<String, Object?>{
      ...j,
      'id': '',
      'kind': kind.name,
      'label': 'session ${kind.name}',
      'cwd': source.repoRoot,
      'localBookMb': 0,
      'localCapMb': (j['localCapMb']! as int).clamp(1, 65536),
      'localAllowed': false,
      'snapshot': source.toJson(),
      'prepareKey': 'tree:${source.tree}',
      'waitMaxMs': bounded('waitMaxMs'),
      'maxRunMs': bounded('maxRunMs'),
      // Of that session only: it says which checkout of it, and what.
      if (runKey != null) 'runKey': '$desk $runKey',
      if (urgent != null) 'urgent': _sessionUrgent(urgent),
    }),
  );
  final List<SchedUnit> units = r.units;
  if (r.nodes == null ||
      r.nodes!.isEmpty ||
      !_cloud.containsAll(r.nodes!) ||
      units.isEmpty ||
      units.length > 20000 ||
      units.map((SchedUnit u) => u.id).toSet().length != units.length ||
      units.any(
        (SchedUnit u) => u.id < 0 || u.weightMs < 0 || u.weightMs > 86400000,
      )) {
    throw const FormatException('invalid cloud placement');
  }
  final String? refused = _refusal(work, units);
  if (refused != null) throw FormatException(refused);
  return r;
}

/// Why a session says its job is [urgent], as others here read it in --status
/// and the log: of the length [heavyUrgentReason] leaves, with nothing in it
/// that a terminal obeys. It gets what an urgent job of this machine gets, a
/// share that starves nobody (sched_urgent.dart), and no other class.
String _sessionUrgent(Object urgent) {
  if (urgent is! String || urgent.length > 1000) {
    throw const FormatException('no reason to be urgent');
  }
  return heavyUrgentReason(
    urgent.replaceAll(RegExp(r'\p{C}', unicode: true), ' '),
    'the session\'s job',
  );
}

String? _refusal(SchedWork work, List<SchedUnit> units) {
  final List<String> paths = <String>[for (final SchedUnit u in units) u.path];
  final String? shared = schedWorkRefusal(work, paths);
  if (shared != null) return shared;
  if (work is! SchedTestWork && units.length != 1) return 'one unit expected';
  bool same(List<String> a, List<String> b) => jsonEncode(a) == jsonEncode(b);
  switch (work) {
    case SchedTestWork():
      bool passes(bool dart) {
        final DistTestArgsParse p = parseDistTestArgs(
          work.flutterArgs,
          dart: dart,
        );
        return p is DistTestArgs && same(p.options, work.flutterArgs);
      }
      if (!passes(false) && !passes(true)) return 'unknown test options';
      return (work.concurrency ?? 1) < 1 || (work.memScope ?? '').length > 200
          ? 'unknown test limits'
          : null;
    case SchedBuildWork():
      final List<String> request = work.build.request;
      final List<String> made =
          distBuildOf(<String>[
            if (work.tool == 'gradle')
              'gradlew'
            else ...<String>['flutter', 'build'],
            ...work.args,
          ])?.request ??
          const <String>[];
      return same(made, request) ? null : 'unknown build';
    case SchedNativeWork():
      return work.request.isEmpty ? 'unknown native suite' : null;
    case SchedAnalyzeWork() || SchedGuestWork():
      return null;
  }
}

/// The events of [job] until it ends, and what ended it early: also [stop],
/// the time limit, and what may not happen here. Tracks completed unit IDs so
/// a retiring handover resubmits only unfinished units without duplicating
/// completed batches or dropping emitted events.
Future<({SessionAnswer answer, Set<int> done, bool started, int size})>
_collect(
  SchedJobHandle job,
  Future<Exception> stop, {
  _Telling? telling,
  String taskPrefix = '',
  Duration limit = kSessionJobMost,
  int initialSize = 0,
  int initialEvents = 0,
}) async {
  final List<_Json> events = <_Json>[];
  final Map<String, List<int>> inFlight = <String, List<int>>{};
  final Set<int> doneUnits = <int>{};
  bool started = false;
  final Completer<Exception?> done = Completer<Exception?>();
  void end(Exception? why) {
    if (!done.isCompleted) done.complete(why);
  }

  int size = initialSize;
  final StreamSubscription<SchedJobEvent> sub = job.events.listen(
    (SchedJobEvent e) {
      if (done.isCompleted) return;
      switch (e) {
        case SchedQueued():
          telling?.queued(e);
          return;
        case SchedNote():
          return;
        case SchedJobDone():
          return end(null);
        case SchedJobEnded():
          return end(e.reason);
        case SchedRunLocal() || SchedCancelLocal():
          return end(const SchedFailed('refused local execution'));
        case SchedRemoteStarted():
          started = true;
          inFlight[e.task] = e.units;
        case SchedRemoteLine():
          size += e.line.length;
        case SchedRemoteDone():
          final List<int>? units = inFlight.remove(e.task);
          if (units != null) doneUnits.addAll(units);
        case SchedRemoteLost():
          inFlight.remove(e.task);
        case SchedUnplaceable():
          started = true;
          doneUnits.addAll(e.units);
      }
      final _Json said = _encode(e, taskPrefix: taskPrefix)!;
      events.add(said);
      telling?.event(said);
      if (size > 16000000 || initialEvents + events.length > 200000) {
        end(const SchedFailed('session output limit exceeded'));
      }
    },
    onError: (Object e) => end(SchedFailed('$e')),
    onDone: () => end(const SchedFailed('scheduler disconnected')),
  );
  unawaited(stop.then(end));
  final Timer timer = Timer(
    limit,
    () => end(const SchedJobTimedOut(kSessionJobMost)),
  );
  try {
    final Exception? why = await done.future;
    return (
      answer: SessionAnswer(events: events, end: why),
      done: doneUnits,
      started: started,
      size: size,
    );
  } finally {
    timer.cancel();
    job.cancel();
    await sub.cancel();
  }
}
