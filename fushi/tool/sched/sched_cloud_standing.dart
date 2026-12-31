// Which cloud provider's machines take work now. Codex's (codex-N) are a
// reserve: they are asked for only while Claude's (cloud-N) are out -- none of
// them there, none on its way, and what was asked for did not come -- or too
// few: all that can be had are up or on their way, and the work they leave
// would still be worth one more (sched_policy.dart schedFallsShort). One that
// is up takes work either way. Everything that goes by it asks [schedCloudMayUse]: whom to ask
// for, where to place, whom this machine leaves work to (sched_policy.dart
// _reserveBar), and how many machines hosted unit shards may count on
// (sched_remote_cloud.dart schedCloudReadyNodeNames).
//
// An outage lasts until a machine of the provider is there again, not until
// one is asked for again: a retry that fails like the last must not move the
// work back and forth. While it lasts, one machine of the provider at a time
// is asked for, as often as [schedCloudProbeDue] says (sched_daemon.dart
// _wantNodes).
import 'dart:io';
import 'dart:math' as math;

import 'sched_machine_record.dart';
import 'sched_model.dart' show SchedCloudProvider;

/// Whether machines of [provider] may take the work of a job that may go to
/// those of [have], while those of [out] are out and those of [short] too
/// few: a reserve only for want of the ones it stands in for.
bool schedCloudMayUse(
  SchedCloudProvider provider, {
  required Set<SchedCloudProvider> have,
  required Set<SchedCloudProvider> out,
  required Set<SchedCloudProvider> short,
}) {
  final SchedCloudProvider? front = provider.standsInFor;
  return front == null ||
      !have.contains(front) ||
      out.contains(front) ||
      short.contains(front);
}

/// The providers of [have] whose machines count as capacity: the ones in
/// use, less those that are out while another is there for them.
Set<SchedCloudProvider> schedCloudInUse(
  Set<SchedCloudProvider> have, {
  required Set<SchedCloudProvider> out,
  required Set<SchedCloudProvider> short,
}) {
  final List<SchedCloudProvider> use = <SchedCloudProvider>[
    for (final SchedCloudProvider p in SchedCloudProvider.values)
      if (have.contains(p) &&
          schedCloudMayUse(p, have: have, out: out, short: short))
        p,
  ];
  final Set<SchedCloudProvider> there = use.toSet().difference(out);
  return there.isNotEmpty ? there : use.take(1).toSet();
}

/// Why there is no machine where one was asked for or was up, and with it how
/// long its provider is left alone: whatever fails for one of its machines
/// fails for all of them (one account, one trigger).
enum SchedCloudMiss {
  /// Refused for now (a limit, an error of theirs, the network), or asked for
  /// and not come: over by itself sooner or later. Each try may cost usage,
  /// and each hour not noticed is one on the reserve's.
  passes(Duration(minutes: 20)),

  /// Refused until its owner changes something (the token, the routine); once
  /// he does, it is no miss any more (sched_remote_cloud.dart `changed`).
  owner(Duration(hours: 6)),

  /// It went silent, or its mailbox is out of reach: nothing was asked for.
  unasked(Duration.zero);

  const SchedCloudMiss(this.rest);
  final Duration rest;
}

/// [SchedCloudMiss], when (of an ask: when it was asked for) and in words.
/// The words stay the same for as long as the failure does: a later failure in
/// other words is news ([SchedCloudStanding.next]).
typedef SchedCloudMissed = ({int atMs, String why, SchedCloudMiss kind});

/// Whether a provider whose machines [missed] is due for another try at
/// [nowMs]. Per provider and not per machine, so that a try at the next one
/// is no way around the rest. What only its owner could change did change if
/// a machine answered since ([answeredMs]).
bool schedCloudProbeDue(
  Iterable<SchedCloudMissed> missed, {
  required int answeredMs,
  required int nowMs,
}) => missed.every((SchedCloudMissed m) {
  final SchedCloudMiss kind =
      m.kind == SchedCloudMiss.owner && m.atMs < answeredMs
      ? SchedCloudMiss.passes
      : m.kind;
  return nowMs - m.atMs >= kind.rest.inMilliseconds;
});

/// What is known of one cloud machine now.
typedef SchedCloudSight = ({
  String node,

  /// Its node takes work, as last probed.
  bool healthy,

  /// One is up, whether or not it takes work.
  bool there,

  /// Asked for, or just up, and not late yet.
  bool arriving,

  /// It would be asked for if there were work.
  bool askable,

  /// The last time one was asked for and did not come, or was up and went
  /// silent.
  SchedCloudMissed? missed,
});

/// Since when a provider's machines are out, and why.
typedef SchedCloudOutage = ({int sinceMs, String why});

/// Since when they are too few for the work, and how so.
typedef SchedCloudShort = ({int sinceMs, String why});

/// How long the work must have been too much for them before they count as
/// too few, and how long it must not have been before they do no more: what
/// one batch's end or start changes is no reason to turn.
const Duration kSchedCloudShortAfter = Duration(minutes: 1);
const Duration kSchedCloudShortFor = Duration(minutes: 10);

/// So many asked for that did not come, and the next ones are not asked for all
/// at once any more: what lets one come is the account's, and may be used up
/// (tasks at the same time, which every pool of that account shares).
/// 2026-12-31 four in a row did not come, and four minutes after the last of
/// them the other eight were asked for together: none came either (BUG-7014).
const int kSchedCloudNoShows = 2;

/// For how long one that did not come is news (the log, the health report).
const Duration kSchedCloudNoShowKept = Duration(hours: 1);

/// How many were there when machines last did not come: [most], since
/// [askedMs], when the newest of them had been asked for.
typedef SchedCloudCeiling = ({int most, int askedMs});

/// How a provider stands: when a machine of it last was fit for work, when
/// that last ended an outage, the outage it is in, and whether its machines
/// are too few.
class SchedCloudStanding {
  const SchedCloudStanding({
    this.answeredMs = 0,
    this.backMs = 0,
    this.outage,
    this.short,
    this.lackMs,
    this.lackedMs,
    this.ceiling,
  });

  final int answeredMs;
  final int backMs;
  final SchedCloudOutage? outage;
  final SchedCloudShort? short;

  /// Since when without a break, and when last, they were seen too few
  /// ([lacking]); not on record.
  final int? lackMs;
  final int? lackedMs;

  /// As many as seem to be let in; null: nothing says there is such a limit.
  /// Up to it they are asked for as the work needs them, past it one at a
  /// time ([schedCloudProbeDue]): each that comes moves it up.
  final SchedCloudCeiling? ceiling;

  /// [ceiling] with [there] machines there and [missed] not come.
  SchedCloudStanding letIn({
    required int there,
    required Iterable<SchedCloudMissed> missed,
  }) {
    final List<int> asked = <int>[
      for (final SchedCloudMissed m in missed)
        if (m.kind == SchedCloudMiss.passes) m.atMs,
    ];
    SchedCloudCeiling? now;
    if (asked.length >= kSchedCloudNoShows) {
      final int newest = asked.reduce(math.max);
      final SchedCloudCeiling? was = ceiling;
      // One more that did not come: what was reached before counts no more.
      now = was == null || newest > was.askedMs
          ? (most: there, askedMs: newest)
          : (most: math.max(was.most, there), askedMs: was.askedMs);
    }
    return SchedCloudStanding(
      answeredMs: answeredMs,
      backMs: backMs,
      outage: outage,
      short: short,
      lackMs: lackMs,
      lackedMs: lackedMs,
      ceiling: now,
    );
  }

  /// How it stands with its machines too few for the work at [nowMs] as [why]
  /// says, or enough (null).
  SchedCloudStanding lacking(String? why, {required int nowMs}) {
    SchedCloudStanding now(SchedCloudShort? short, {int? from, int? last}) =>
        SchedCloudStanding(
          answeredMs: answeredMs,
          backMs: backMs,
          outage: outage,
          short: short,
          lackMs: from,
          lackedMs: last,
          ceiling: ceiling,
        );
    if (why == null) {
      final int last = lackedMs ?? nowMs;
      return now(
        nowMs - last >= kSchedCloudShortFor.inMilliseconds ? null : short,
        last: last,
      );
    }
    final int from = lackMs ?? nowMs;
    return now(
      short ??
          (nowMs - from >= kSchedCloudShortAfter.inMilliseconds
              ? (sinceMs: nowMs, why: why)
              : null),
      from: from,
      last: nowMs,
    );
  }

  /// [m] as long as it says something of the next ask: not what failed in an
  /// outage that is over, nor what is older than any rest. The rest are as
  /// good as never asked for, and come as the work needs them, together. (Not
  /// by [answeredMs]: one that fails while others come would be asked for
  /// again and again.)
  SchedCloudMissed? counts(SchedCloudMissed? m, {required int nowMs}) =>
      m == null ||
          m.atMs < backMs ||
          nowMs - m.atMs >= SchedCloudMiss.owner.rest.inMilliseconds
      ? null
      : m;

  /// How it stands with its machines as [seen] at [nowMs].
  ///
  /// None asked for, all busy and all gone home for want of work are no
  /// outage: what failed before a machine last answered says nothing of the
  /// next one asked for.
  SchedCloudStanding next(List<SchedCloudSight> seen, {required int nowMs}) {
    if (seen.any((SchedCloudSight s) => s.healthy && s.there)) {
      return SchedCloudStanding(
        answeredMs: nowMs,
        backMs: outage == null ? backMs : nowMs,
        short: short,
        lackMs: lackMs,
        lackedMs: lackedMs,
        ceiling: ceiling,
      );
    }
    if (seen.isEmpty) return this;
    // Healthy by the machine's record, but not looked for here yet.
    if (seen.any((SchedCloudSight s) => s.healthy || s.arriving)) return this;
    ({int atMs, String why})? last;
    for (final SchedCloudSight s in seen) {
      final SchedCloudMissed? m = counts(s.missed, nowMs: nowMs);
      if (m == null || m.atMs < answeredMs || m.atMs < (last?.atMs ?? 0)) {
        continue;
      }
      last = (atMs: m.atMs, why: '${s.node}: ${m.why}');
    }
    // A later probe can have a different, actionable failure. Retain
    // when the provider went out, and keep it out until it actually answers.
    final SchedCloudOutage? previous = outage;
    if (previous != null &&
        (last == null ||
            last.atMs <= previous.sinceMs ||
            last.why == previous.why)) {
      return this;
    }
    if (last == null) {
      if (seen.any((SchedCloudSight s) => s.askable)) return this;
      last = (atMs: nowMs, why: 'none takes work, and none can be asked for');
    }
    return SchedCloudStanding(
      answeredMs: answeredMs,
      backMs: backMs,
      outage: (sinceMs: previous?.sinceMs ?? nowMs, why: last.why),
      short: short,
      lackMs: lackMs,
      lackedMs: lackedMs,
      ceiling: ceiling,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'answeredMs': answeredMs,
    'backMs': backMs,
    'outMs': outage?.sinceMs,
    'why': outage?.why,
    'shortMs': short?.sinceMs,
    'shortWhy': short?.why,
    'most': ceiling?.most,
    'mostAskedMs': ceiling?.askedMs,
  };

  static SchedCloudStanding fromJson(Object? json) {
    if (json is! Map) return const SchedCloudStanding();
    final Object? answered = json['answeredMs'];
    final Object? back = json['backMs'];
    final Object? since = json['outMs'];
    final Object? why = json['why'];
    final Object? shortMs = json['shortMs'];
    final Object? shortWhy = json['shortWhy'];
    final Object? most = json['most'];
    final Object? mostAsked = json['mostAskedMs'];
    return SchedCloudStanding(
      answeredMs: answered is int ? answered : 0,
      backMs: back is int ? back : 0,
      outage: since is int && why is String ? (sinceMs: since, why: why) : null,
      short: shortMs is int && shortWhy is String
          ? (sinceMs: shortMs, why: shortWhy)
          : null,
      ceiling: most is int && mostAsked is int
          ? (most: most, askedMs: mostAsked)
          : null,
    );
  }
}

/// How every provider stands, on record in the machine's heavy directory:
/// the next scheduler goes on from it, and tool/local_gate.dart counts by it.
/// Only the shared scheduler writes it.
class SchedCloudStandings {
  SchedCloudStandings(Directory heavyDir)
    : _record = SchedMachineRecord('${heavyDir.path}/cloud-standing') {
    final Object? data = _record.read()?.data;
    for (final SchedCloudProvider p in SchedCloudProvider.values) {
      _of[p] = SchedCloudStanding.fromJson(data is Map ? data[p.name] : null);
    }
    _written = Map<SchedCloudProvider, SchedCloudStanding>.of(_of);
  }

  /// How far behind the time of the last answer on record may be.
  static const int _coarseMs = 60000;

  final SchedMachineRecord _record;
  final Map<SchedCloudProvider, SchedCloudStanding> _of =
      <SchedCloudProvider, SchedCloudStanding>{};
  late Map<SchedCloudProvider, SchedCloudStanding> _written;

  SchedCloudStanding of(SchedCloudProvider p) => _of[p]!;

  /// The providers that are out.
  Set<SchedCloudProvider> get out => <SchedCloudProvider>{
    for (final MapEntry<SchedCloudProvider, SchedCloudStanding> e
        in _of.entries)
      if (e.value.outage != null) e.key,
  };

  /// The providers that have too few machines for the work.
  Set<SchedCloudProvider> get short => <SchedCloudProvider>{
    for (final MapEntry<SchedCloudProvider, SchedCloudStanding> e
        in _of.entries)
      if (e.value.short != null) e.key,
  };

  /// Takes in whether [p]'s machines are too few for the work now, and how
  /// so; true when that turned.
  bool lack(SchedCloudProvider p, String? why, {required int nowMs}) {
    final SchedCloudStanding was = _of[p]!;
    return (_of[p] = was.lacking(why, nowMs: nowMs)).short != was.short;
  }

  /// Takes what is seen of [p]'s machines now; true when that began or ended
  /// an outage or changed the reason for it.
  bool see(
    SchedCloudProvider p,
    List<SchedCloudSight> seen, {
    required int nowMs,
  }) {
    final SchedCloudStanding was = _of[p]!;
    return (_of[p] = was.next(seen, nowMs: nowMs)).outage != was.outage;
  }

  /// Takes in how many of [p]'s machines are [there] and which did not come;
  /// what [SchedCloudStanding.ceiling] is then.
  SchedCloudCeiling? letIn(
    SchedCloudProvider p, {
    required int there,
    required Iterable<SchedCloudMissed> missed,
  }) => (_of[p] = _of[p]!.letIn(there: there, missed: missed)).ceiling;

  /// Puts what changed on record. Throws [FileSystemException].
  void save() {
    bool stale(SchedCloudProvider p) =>
        _of[p]!.outage != _written[p]!.outage ||
        _of[p]!.short != _written[p]!.short ||
        _of[p]!.ceiling != _written[p]!.ceiling ||
        _of[p]!.answeredMs - _written[p]!.answeredMs >= _coarseMs;
    if (!SchedCloudProvider.values.any(stale)) return;
    _record.write(
      schedKeepUnknown(_record.read()?.data, <String, Object?>{
        for (final SchedCloudProvider p in SchedCloudProvider.values)
          p.name: _of[p]!.toJson(),
      }),
    );
    _written = Map<SchedCloudProvider, SchedCloudStanding>.of(_of);
  }
}
