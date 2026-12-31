// The scheduler looking after itself: what it sees go wrong, or take far
// longer than it should, becomes an episode in `<state>/health.json`, and
// services/leaderboard/scripts/sched_health.mjs turns the episodes into
// feedback (one item for each problem, closed again when it is over).
//
// Only facts the scheduler has as data are judged here, never a line of
// daemon.log. Every limit is in this file: [SchedHealthRule] and the constants
// above it, each with what it was set by.
//
// All spans are of time the machine was awake ([SchedHealth.tick]): one that
// slept for a night has not kept anybody waiting for eight hours.
//
// health.json is also what still has to be said: an episode stays in it for a
// week after it ended, and the sender keeps its own list of what the feedback
// service took. So a service that cannot be reached loses nothing.
import 'dart:async' show TimeoutException;
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import '../test_flow/bounded_log.dart' show replaceFileWhole;
import '../test_flow/session_machine.dart' show isSessionMachine;
import '../test_flow/step_processes.dart' show StepProcesses, inStepProcesses;

/// How often the daemon looks, and how often it says that it lives.
const Duration kSchedHealthEvery = Duration(seconds: 30);

/// Longer between two looks: the machine slept, and that time does not count.
const Duration kSchedHealthSlept = Duration(minutes: 3);

/// No sign of life for this long while the process is there: it hangs. The
/// sender judges that (nobody else can), by two looks in a row. Twenty times
/// [kSchedHealthEvery]; a placement round over a full queue takes seconds.
const Duration kSchedHealthBeatLate = Duration(minutes: 10);

/// The window of everything that is counted, and how many are too many.
const Duration kSchedHealthWindow = Duration(hours: 1);

/// Snapshots that stalled on their way to a machine. 2026-12-31: 141 in 136
/// minutes, 62 an hour. A push that stalls ends after two minutes
/// (kDistPushStall) and is tried elsewhere, so one now and then is no matter;
/// nor are these among many that get through.
const int kSchedHealthStalls = 5;
const double kSchedHealthStallShare = 0.25;

/// Work waited for machines of a provider that is out. One comes in 3 to 8
/// minutes, is late after 10 (kSchedCloudArrival), and the next try is due 20
/// minutes after a failed one: so at least two tries failed.
const Duration kSchedHealthCloudOut = Duration(minutes: 30);

/// A job of which nothing began or ended. The longest real wait on record here
/// is 36 minutes (2026-12-31, one slot, 27 jobs). A gate goes behind everybody
/// else and may take a morning.
const Duration kSchedHealthStill = Duration(hours: 2);
const Duration kSchedHealthStillGate = Duration(hours: 4);

/// Or three times what was predicted when it came, and this much more: a queue
/// that moves as predicted is only long.
const int kSchedHealthSlipFactor = 3;
const Duration kSchedHealthSlip = Duration(minutes: 30);

/// Predicted waits of two hours or more (2026-12-31: 129 minutes) for work
/// somebody waits for, for half an hour on end. A burst of jobs alone gives
/// such predictions for a few minutes (2026-12-31 07:19 to 07:22, up to 567
/// minutes; what waited then was done within 36).
const Duration kSchedHealthLong = Duration(hours: 2);
const Duration kSchedHealthLongFor = Duration(minutes: 30);
const Duration kSchedHealthLongGap = Duration(minutes: 10);

/// Running: four times the estimate and half an hour more.
const int kSchedHealthOverrunFactor = 4;
const Duration kSchedHealthOverrun = Duration(minutes: 30);

/// Ended: five times the estimate and five minutes more, for
/// [kSchedHealthSlowOf] of the last ten of a node within two hours (2026-12-31: 48 seconds of
/// tests took over 7 minutes). One alone is a first compile.
const int kSchedHealthSlowFactor = 5;
const Duration kSchedHealthSlow = Duration(minutes: 5);
const int kSchedHealthSlowOf = 3;
const int kSchedHealthSlowLast = 10;
const Duration kSchedHealthSlowFor = Duration(hours: 2);

/// What a grant is to take is the usual run of its kind, a small check and a
/// full build alike: at least this (the longest local one on record here took
/// 24 minutes), so that it is overdue after an hour at the earliest.
const Duration kSchedHealthGrantLeast = Duration(minutes: 15);

/// A slot of this machine handed out and not taken on. A client does so at
/// once; 2026-12-31 one lay there for 21 minutes and nothing else could run.
/// Elsewhere: booked, with none of its units left, longer than any slot takes
/// to get ready.
const Duration kSchedHealthIdle = Duration(minutes: 5);
const Duration kSchedHealthIdleAway = Duration(minutes: 30);

/// Machines asked for within an hour that did not come, others there or not.
const int kSchedHealthNoShows = 3;

/// Units said to have failed on a node that never ran them; its own errors.
const int kSchedHealthPhantoms = 3;
const int kSchedHealthErrors = 3;

/// It died without a word, or was started, that often in an hour. Once may be
/// the machine; an idle one ends after 30 minutes, a new version replaces it
/// once.
const int kSchedHealthCrashes = 2;
const int kSchedHealthStarts = 8;

/// An episode nobody saw go on for this long is over, whatever it was: what
/// would show that it is over may never come.
const Duration kSchedHealthForgotten = Duration(hours: 24);

/// How long an ended episode is kept for the sender, and how many at most.
const Duration kSchedHealthKept = Duration(days: 7);
const int kSchedHealthMost = 60;

/// What is looked for. [quiet]: over once it was not seen for that long; null:
/// over when something shows it ([SchedHealth.tick]).
enum SchedHealthRule {
  pushStuck('push-stuck', null),
  cloudOut('cloud-out', null),
  cloudNoShow('cloud-no-show', Duration(hours: 1)),
  queueStuck('queue-stuck', Duration(minutes: 10)),
  queueLong('queue-long', Duration(minutes: 30)),
  taskSlow('task-slow', Duration(minutes: 30)),
  slotIdle('slot-idle', Duration(minutes: 10)),
  phantomFailure('phantom-failure', Duration(hours: 2)),
  daemonError('daemon-error', Duration(hours: 2)),
  daemonCrash('daemon-crash', Duration(hours: 2)),
  daemonRestarts('daemon-restarts', Duration(hours: 2));

  const SchedHealthRule(this.wire, this.quiet);
  final String wire;
  final Duration? quiet;
}

/// [text] fit to be told to others: no address, no path, nothing that could be
/// a key.
String schedHealthPlain(String text) {
  final String s = text
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(
        RegExp(r'\b[a-z][a-z0-9+.-]*://\S+', caseSensitive: false),
        '<url>',
      )
      .replaceAll(RegExp(r'\S+@\S+'), '<address>')
      .replaceAll(RegExp(r'''\b[A-Za-z]:\\[^'";]*'''), '<path>')
      .replaceAll(RegExp(r'''[\\/][^\s'":;,)]+'''), '<path>')
      .replaceAll(RegExp(r'[A-Za-z0-9_~+=-]{20,}'), '<...>')
      .trim();
  return s.length > 160 ? s.substring(0, 160) : s;
}

/// One problem, from when it was seen until it was over.
class SchedHealthEpisode {
  SchedHealthEpisode({
    required this.rule,
    required this.target,
    required this.sinceMs,
    required this.lastMs,
    this.endedMs,
    this.count = 1,
    this.facts = const <String, Object?>{},
  });

  /// A [SchedHealthRule.wire]; kept as it is, a newer scheduler may know more.
  final String rule;

  /// The node (the cloud machines of a provider together), or the kind of work.
  final String target;
  final int sinceMs;
  int lastMs;
  int? endedMs;

  /// The most of it seen at once.
  int count;
  Map<String, Object?> facts;

  Map<String, Object?> toJson() => <String, Object?>{
    'rule': rule,
    'target': target,
    'sinceMs': sinceMs,
    'lastMs': lastMs,
    'endedMs': ?endedMs,
    'count': count,
    'facts': facts,
  };

  static SchedHealthEpisode? fromJson(Object? j) => switch (j) {
    {
      'rule': final String rule,
      'target': final String target,
      'sinceMs': final int since,
      'lastMs': final int last,
    } =>
      SchedHealthEpisode(
        rule: rule,
        target: target,
        sinceMs: since,
        lastMs: last,
        endedMs: j['endedMs'] is int ? j['endedMs']! as int : null,
        count: j['count'] is int ? j['count']! as int : 1,
        facts: j['facts'] is Map<String, Object?>
            ? j['facts']! as Map<String, Object?>
            : const <String, Object?>{},
      ),
    _ => null,
  };
}

/// How a cloud provider stands. [wanted]: work that may go to its machines
/// waits, and it is not a reserve left alone.
typedef SchedHealthCloud = ({
  String name,
  int up,
  int machines,
  bool wanted,
  String? why,

  /// Of each asked for lately that did not come: the session it was to be, if
  /// known. No outage while others are there.
  List<String?> noShows,
});

/// A job with units that wait. [step] changes whenever anything of it began or
/// ended. [etaMs]: how long it still is to wait, as last predicted.
typedef SchedHealthJob = ({
  String id,
  String kind,
  bool gate,
  int step,
  int? etaMs,
});

/// A running batch or grant. [idle]: its slot is held and nothing runs there.
typedef SchedHealthTask = ({
  String id,
  String node,
  String kind,
  int estMs,
  bool idle,
});

typedef SchedHealthSight = ({
  List<SchedHealthCloud> clouds,
  List<SchedHealthJob> waiting,
  List<SchedHealthTask> running,
});

/// Judges what the daemon tells it. Plain data in, episodes out: no clock, no
/// file, no process.
class SchedHealth {
  SchedHealth({
    required int nowMs,
    Iterable<SchedHealthEpisode> episodes = const <SchedHealthEpisode>[],
    Iterable<int> starts = const <int>[],
    Iterable<int> crashes = const <int>[],
  }) : _lastMs = nowMs,
       episodes = episodes.toList(),
       starts = starts.toList(),
       crashes = crashes.toList();

  final List<SchedHealthEpisode> episodes;

  /// When it was started and when it had died, on the wall clock.
  final List<int> starts;
  final List<int> crashes;

  int _lastMs;

  /// Time awake so far.
  int _awake = 0;

  final Map<String, List<(int, bool)>> _pushes = <String, List<(int, bool)>>{};
  final Map<String, int> _wanted = <String, int>{};
  final Map<String, ({int step, int since, int? etaMs})> _waits =
      <String, ({int step, int since, int? etaMs})>{};
  final Map<String, int> _began = <String, int>{};
  final Map<String, int> _idle = <String, int>{};
  final Map<String, List<(int, bool)>> _ended = <String, List<(int, bool)>>{};
  final Map<String, List<int>> _phantoms = <String, List<int>>{};
  final List<int> _errors = <int>[];
  int? _longFrom;
  int _longLast = 0;
  int _longMost = 0;

  /// (rule, target) -> when it was last seen, in [_awake].
  final Map<(String, String), int> _seen = <(String, String), int>{};

  /// A snapshot got to [node], or [stalled] on its way.
  void pushed(String node, {required bool stalled}) =>
      (_pushes[node] ??= <(int, bool)>[]).add((_awake, stalled));

  /// A job somebody waits for was told how long that would be.
  void predicted(Duration wait) {
    if (wait < kSchedHealthLong) return;
    if (_longFrom == null ||
        _awake - _longLast > kSchedHealthLongGap.inMilliseconds) {
      _longFrom = _awake;
      _longMost = 0;
    }
    _longLast = _awake;
    _longMost = math.max(_longMost, wait.inMinutes);
  }

  /// A batch came to a verdict on [node] after [tookMs].
  void ended(String node, {required int estMs, required int tookMs}) {
    if (estMs <= 0) return;
    final List<(int, bool)> last = _ended[node] ??= <(int, bool)>[];
    last.add((
      _awake,
      tookMs >= estMs * kSchedHealthSlowFactor &&
          tookMs - estMs >= kSchedHealthSlow.inMilliseconds,
    ));
    if (last.length > kSchedHealthSlowLast) last.removeAt(0);
  }

  /// A unit was said to have failed on [node], which never ran it.
  void phantom(String node) => (_phantoms[node] ??= <int>[]).add(_awake);

  /// It caught an error of its own.
  void error() => _errors.add(_awake);

  /// Looks at everything; true when an episode began or ended.
  bool tick(int nowMs, SchedHealthSight sight) {
    final int passed = nowMs - _lastMs;
    _lastMs = nowMs;
    final int counts = passed < 0 || passed > kSchedHealthSlept.inMilliseconds
        ? 0
        : passed;
    _awake += counts;

    final Map<(SchedHealthRule, String), (int, Map<String, Object?>)> found =
        <(SchedHealthRule, String), (int, Map<String, Object?>)>{};
    final Set<(SchedHealthRule, String)> over = <(SchedHealthRule, String)>{};
    final int from = _awake - kSchedHealthWindow.inMilliseconds;

    _pushes.forEach((String node, List<(int, bool)> all) {
      final bool through = all.isNotEmpty && !all.last.$2;
      // The last one stays: it tells whether they get through now.
      while (all.length > 1 && all.first.$1 < from) {
        all.removeAt(0);
      }
      final int stalls = all.where(((int, bool) p) => p.$2).length;
      if (stalls >= kSchedHealthStalls &&
          stalls >= all.length * kSchedHealthStallShare) {
        found[(SchedHealthRule.pushStuck, node)] = (
          stalls,
          <String, Object?>{'through': all.length - stalls},
        );
      } else if (through) {
        over.add((SchedHealthRule.pushStuck, node));
      }
    });

    for (final SchedHealthCloud c in sight.clouds) {
      if (c.noShows.length >= kSchedHealthNoShows) {
        found[(SchedHealthRule.cloudNoShow, c.name)] = (
          c.noShows.length,
          <String, Object?>{
            'up': c.up,
            // The number alone: who may see it opens it at claude.ai/code/.
            'sessions': <String>[
              for (final String? s in c.noShows) ?s?.split('/').last,
            ].take(3).join(' '),
          },
        );
      }
      final (SchedHealthRule, String) key = (SchedHealthRule.cloudOut, c.name);
      if (c.up > 0) {
        _wanted.remove(c.name);
        over.add(key);
        continue;
      }
      final String? why = c.why;
      if (why == null || !c.wanted) continue;
      final int ms = _wanted[c.name] = (_wanted[c.name] ?? 0) + counts;
      if (ms >= kSchedHealthCloudOut.inMilliseconds) {
        found[key] = (
          1,
          <String, Object?>{
            'why': schedHealthPlain(why),
            'minutes': ms ~/ 60000,
            'machines': c.machines,
            'others': <String>[
              for (final SchedHealthCloud o in sight.clouds)
                if (o.up > 0) o.name,
            ].join(' '),
          },
        );
      }
    }

    _look(sight.waiting, found);
    _run(sight.running, found);

    if (_longFrom case final int since
        when _longLast - since >= kSchedHealthLongFor.inMilliseconds &&
            _awake - _longLast <= kSchedHealthLongGap.inMilliseconds) {
      found[(SchedHealthRule.queueLong, 'queue')] = (
        1,
        <String, Object?>{'minutes': _longMost},
      );
    }
    _phantoms.forEach((String node, List<int> all) {
      all.removeWhere((int at) => at < from);
      if (all.length >= kSchedHealthPhantoms) {
        found[(SchedHealthRule.phantomFailure, node)] = (
          all.length,
          const <String, Object?>{},
        );
      }
    });
    _errors.removeWhere((int at) => at < from);
    void often(SchedHealthRule rule, int n, int most) {
      if (n >= most) {
        found[(rule, 'daemon')] = (n, const <String, Object?>{});
      }
    }

    often(SchedHealthRule.daemonError, _errors.length, kSchedHealthErrors);
    final int hourAgo = nowMs - kSchedHealthWindow.inMilliseconds;
    crashes.removeWhere((int at) => at < hourAgo);
    starts.removeWhere((int at) => at < hourAgo);
    often(SchedHealthRule.daemonCrash, crashes.length, kSchedHealthCrashes);
    often(SchedHealthRule.daemonRestarts, starts.length, kSchedHealthStarts);
    return _settle(nowMs, found, over);
  }

  void _look(
    List<SchedHealthJob> waiting,
    Map<(SchedHealthRule, String), (int, Map<String, Object?>)> found,
  ) {
    final Set<String> there = <String>{};
    for (final SchedHealthJob j in waiting) {
      there.add(j.id);
      final ({int step, int since, int? etaMs})? was = _waits[j.id];
      final ({int step, int since, int? etaMs}) now =
          was == null || was.step != j.step
          ? (step: j.step, since: _awake, etaMs: j.etaMs)
          : was.etaMs == null && j.etaMs != null
          ? (step: was.step, since: was.since, etaMs: j.etaMs)
          : was;
      _waits[j.id] = now;
      if (!j.gate && j.etaMs != null) {
        predicted(Duration(milliseconds: j.etaMs!));
      }
      final int still = _awake - now.since;
      final int? eta = now.etaMs;
      final bool slipped =
          !j.gate &&
          eta != null &&
          still >= eta * kSchedHealthSlipFactor &&
          still - eta >= kSchedHealthSlip.inMilliseconds;
      final Duration most = j.gate ? kSchedHealthStillGate : kSchedHealthStill;
      if (!slipped && still < most.inMilliseconds) continue;
      final (SchedHealthRule, String) key = (
        SchedHealthRule.queueStuck,
        j.kind,
      );
      final (int, Map<String, Object?>)? other = found[key];
      final int minutes = still ~/ 60000;
      found[key] = (
        (other?.$1 ?? 0) + 1,
        minutes < (other?.$2['minutes'] as int? ?? 0)
            ? other!.$2
            : <String, Object?>{
                'minutes': minutes,
                'predicted': ?(eta == null ? null : (eta / 60000).ceil()),
              },
      );
    }
    _waits.removeWhere((String id, _) => !there.contains(id));
  }

  void _run(
    List<SchedHealthTask> running,
    Map<(SchedHealthRule, String), (int, Map<String, Object?>)> found,
  ) {
    final Set<String> there = <String>{};
    void add(SchedHealthRule rule, SchedHealthTask t, Map<String, Object?> f) {
      final (int, Map<String, Object?>)? other = found[(rule, t.node)];
      found[(rule, t.node)] = ((other?.$1 ?? 0) + 1, other?.$2 ?? f);
    }

    for (final SchedHealthTask t in running) {
      there.add(t.id);
      if (t.idle) {
        final int ms = _awake - (_idle[t.id] ??= _awake);
        final Duration most = t.node == 'local'
            ? kSchedHealthIdle
            : kSchedHealthIdleAway;
        if (ms >= most.inMilliseconds) {
          add(SchedHealthRule.slotIdle, t, <String, Object?>{
            'minutes': ms ~/ 60000,
            'kind': t.kind,
          });
        }
        continue;
      }
      _idle.remove(t.id);
      final int ran = _awake - (_began[t.id] ??= _awake);
      if (t.estMs > 0 &&
          ran >= t.estMs * kSchedHealthOverrunFactor &&
          ran - t.estMs >= kSchedHealthOverrun.inMilliseconds) {
        add(SchedHealthRule.taskSlow, t, <String, Object?>{
          'minutes': ran ~/ 60000,
          'predicted': (t.estMs / 60000).ceil(),
          'kind': t.kind,
        });
      }
    }
    _began.removeWhere((String id, _) => !there.contains(id));
    _idle.removeWhere((String id, _) => !there.contains(id));
    _ended.forEach((String node, List<(int, bool)> last) {
      last.removeWhere(
        ((int, bool) e) => _awake - e.$1 > kSchedHealthSlowFor.inMilliseconds,
      );
      final int slow = last.where(((int, bool) e) => e.$2).length;
      if (slow < kSchedHealthSlowOf) return;
      found.putIfAbsent((
        SchedHealthRule.taskSlow,
        node,
      ), () => (slow, <String, Object?>{'of': last.length}));
    });
  }

  bool _settle(
    int nowMs,
    Map<(SchedHealthRule, String), (int, Map<String, Object?>)> found,
    Set<(SchedHealthRule, String)> over,
  ) {
    bool turned = false;
    found.forEach((
      (SchedHealthRule, String) key,
      (int, Map<String, Object?>) what,
    ) {
      final (String, String) at = (key.$1.wire, key.$2);
      _seen[at] = _awake;
      for (final SchedHealthEpisode e in episodes) {
        if (e.endedMs == null && e.rule == at.$1 && e.target == at.$2) {
          e
            ..lastMs = nowMs
            ..count = math.max(e.count, what.$1)
            ..facts = what.$2;
          return;
        }
      }
      turned = true;
      episodes.add(
        SchedHealthEpisode(
          rule: at.$1,
          target: at.$2,
          sinceMs: nowMs,
          lastMs: nowMs,
          count: what.$1,
          facts: what.$2,
        ),
      );
    });
    for (final SchedHealthEpisode e in episodes) {
      if (e.endedMs != null || e.lastMs == nowMs) continue;
      final SchedHealthRule? rule = SchedHealthRule.values
          .where((SchedHealthRule r) => r.wire == e.rule)
          .firstOrNull;
      final Duration? quiet = rule?.quiet;
      final int seen = _seen[(e.rule, e.target)] ??= _awake;
      if (over.contains((rule, e.target)) ||
          (quiet != null && _awake - seen >= quiet.inMilliseconds) ||
          nowMs - e.lastMs >= kSchedHealthForgotten.inMilliseconds) {
        e.endedMs = nowMs;
        turned = true;
      }
    }
    episodes.removeWhere(
      (SchedHealthEpisode e) =>
          e.endedMs != null &&
          nowMs - e.endedMs! > kSchedHealthKept.inMilliseconds,
    );
    while (episodes.length > kSchedHealthMost) {
      episodes.removeAt(0);
    }
    return turned;
  }
}

/// `<state>/health.json`, read at start and written by the daemon alone.
class SchedHealthFile {
  SchedHealthFile(
    Directory stateDir, {
    required this.environment,
    required this.generation,
    this.boot = schedMachineBoot,
  }) : file = File('${stateDir.path}/$kName');

  static const String kName = 'health.json';

  final File file;
  final Map<String, String> environment;
  final int generation;

  /// When this machine was started; what died with it did not crash.
  final Object? Function() boot;

  String _source = '';
  Object? _boot;
  late int _startedMs;

  /// Takes over from the scheduler before this one. One that left without a
  /// word while the machine stayed up has crashed.
  SchedHealth open(int nowMs) {
    _boot = boot();
    _startedMs = nowMs;
    Map<String, Object?> was = const <String, Object?>{};
    try {
      final Object? j = jsonDecode(file.readAsStringSync());
      if (j is Map<String, Object?>) was = j;
    } on Object {
      // The first one, or cut short.
    }
    List<int> times(String key) => <int>[
      if (was[key] case final List<Object?> l) ...l.whereType<int>(),
    ];
    _source = switch (was['source']) {
      final String s when RegExp(r'^[0-9a-f]{12}$').hasMatch(s) => s,
      _ => <String>[
        for (int i = 0; i < 6; i++)
          math.Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
      ].join(),
    };
    final bool died =
        was['atMs'] is int &&
        was['stopped'] == null &&
        schedSameBoot(was['boot'], _boot);
    return SchedHealth(
      nowMs: nowMs,
      episodes: <SchedHealthEpisode>[
        if (was['episodes'] case final List<Object?> l)
          for (final Object? e in l) ?SchedHealthEpisode.fromJson(e),
      ],
      starts: times('starts')..add(nowMs),
      crashes: <int>[...times('crashes'), if (died) was['atMs']! as int],
    );
  }

  /// Throws [FileSystemException]. [stopped]: this is its last word.
  void write(SchedHealth health, int nowMs, {String? stopped}) =>
      replaceFileWhole(
        file,
        jsonEncode(<String, Object?>{
          'v': 1,
          'source': _source,
          'scope': isSessionMachine(environment) ? 'session' : 'dev',
          'generation': generation,
          'pid': pid,
          'boot': _boot,
          'startedMs': _startedMs,
          'atMs': nowMs,
          'stopped': stopped,
          'beatLateMs': kSchedHealthBeatLate.inMilliseconds,
          'starts': health.starts,
          'crashes': health.crashes,
          'episodes': <Object?>[
            for (final SchedHealthEpisode e in health.episodes) e.toJson(),
          ],
        }),
      );
}

/// What tells one start of this machine from the next: the kernel's id, or
/// (Windows) the time in ms. Null where neither is known.
Object? schedMachineBoot() {
  try {
    if (Platform.isLinux) {
      return File('/proc/sys/kernel/random/boot_id').readAsStringSync().trim();
    }
    if (Platform.isWindows) {
      final int Function() ticks = DynamicLibrary.open(
        'kernel32.dll',
      ).lookupFunction<Uint64 Function(), int Function()>('GetTickCount64');
      return DateTime.now().millisecondsSinceEpoch - ticks();
    }
  } on Object {
    // Not known.
  }
  return null;
}

/// Not known counts as the same: twice an hour is asked for anyway
/// ([kSchedHealthCrashes]). The clock may have been set a little meanwhile.
bool schedSameBoot(Object? a, Object? b) => switch ((a, b)) {
  (final int a, final int b) => (a - b).abs() < 120000,
  (null, _) || (_, null) => true,
  _ => a == b,
};

/// Sends what health.json holds; true when the feedback service has it all.
typedef SchedHealthSend = Future<bool> Function();

/// Who sends on a machine made for a session: the scheduler itself, there is
/// nobody else (no scheduled task, and the machine may be gone in an hour).
/// The script is the one of the deployed copy. Null on somebody's own machine,
/// where the sweep of tool/claude_hooks/ci_red_watch.mjs does it, and without
/// a deployed copy that has the script.
SchedHealthSend? schedHealthSend(
  Map<String, String> environment, {
  required Directory stateDir,
}) {
  final String base = environment['FUSHI_CLOUD_BASE'] ?? '';
  if (base.isEmpty || !isSessionMachine(environment)) return null;
  final File script = File(
    '$base/seed/services/leaderboard/scripts/sched_health.mjs',
  );
  return () async {
    if (!script.existsSync()) return false;
    return inStepProcesses((StepProcesses steps) async {
      final Process p = await steps.start(
        'node',
        <String>[script.path, 'sweep', '--state', stateDir.path],
        environment: <String, String>{
          ...environment,
          // Node goes by HTTPS_PROXY only when told to.
          'NODE_USE_ENV_PROXY': '1',
        },
        workingDirectory: stateDir.path,
      );
      p.stdout.drain<void>().ignore();
      p.stderr.drain<void>().ignore();
      p.stdin.close().ignore();
      try {
        return await p.exitCode.timeout(const Duration(minutes: 8)) == 0;
      } on TimeoutException {
        await steps.end(p);
        return false;
      }
    });
  };
}
