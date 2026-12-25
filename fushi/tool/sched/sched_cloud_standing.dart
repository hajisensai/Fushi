// Which cloud provider's machines take work now. Codex's (codex-N) are a
// reserve: they are asked for and given work only while Claude's (cloud-N)
// are out -- none of them there, none on its way, and what was asked for did
// not come. Everything that goes by it asks [schedCloudMayUse]: whom to ask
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

import 'sched_machine_record.dart';
import 'sched_model.dart' show SchedCloudProvider;

/// Whether machines of [provider] may take the work of a job that may go to
/// those of [have], while those of [out] are out: a reserve only for want of
/// the ones it stands in for.
bool schedCloudMayUse(
  SchedCloudProvider provider, {
  required Set<SchedCloudProvider> have,
  required Set<SchedCloudProvider> out,
}) {
  final SchedCloudProvider? front = provider.standsInFor;
  return front == null || !have.contains(front) || out.contains(front);
}

/// The providers of [have] whose machines count as capacity: the ones in
/// use, less those that are out while another is there for them.
Set<SchedCloudProvider> schedCloudInUse(
  Set<SchedCloudProvider> have, {
  required Set<SchedCloudProvider> out,
}) {
  final List<SchedCloudProvider> use = <SchedCloudProvider>[
    for (final SchedCloudProvider p in SchedCloudProvider.values)
      if (have.contains(p) && schedCloudMayUse(p, have: have, out: out)) p,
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

/// How a provider stands: when a machine of it last was fit for work, and
/// the outage it is in.
class SchedCloudStanding {
  const SchedCloudStanding({this.answeredMs = 0, this.outage});

  final int answeredMs;
  final SchedCloudOutage? outage;

  /// How it stands with its machines as [seen] at [nowMs].
  ///
  /// None asked for, all busy and all gone home for want of work are no
  /// outage: what failed before a machine last answered says nothing of the
  /// next one asked for.
  SchedCloudStanding next(List<SchedCloudSight> seen, {required int nowMs}) {
    if (seen.any((SchedCloudSight s) => s.healthy && s.there)) {
      return SchedCloudStanding(answeredMs: nowMs);
    }
    if (outage != null || seen.isEmpty) return this;
    // Healthy by the machine's record, but not looked for here yet.
    if (seen.any((SchedCloudSight s) => s.healthy || s.arriving)) return this;
    ({int atMs, String why})? last;
    for (final SchedCloudSight s in seen) {
      final SchedCloudMissed? m = s.missed;
      if (m == null || m.atMs < answeredMs || m.atMs < (last?.atMs ?? 0)) {
        continue;
      }
      last = (atMs: m.atMs, why: '${s.node}: ${m.why}');
    }
    if (last == null) {
      if (seen.any((SchedCloudSight s) => s.askable)) return this;
      last = (atMs: nowMs, why: 'none takes work, and none can be asked for');
    }
    return SchedCloudStanding(
      answeredMs: answeredMs,
      outage: (sinceMs: nowMs, why: last.why),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'answeredMs': answeredMs,
    'outMs': outage?.sinceMs,
    'why': outage?.why,
  };

  static SchedCloudStanding fromJson(Object? json) {
    if (json is! Map) return const SchedCloudStanding();
    final Object? answered = json['answeredMs'];
    final Object? since = json['outMs'];
    final Object? why = json['why'];
    return SchedCloudStanding(
      answeredMs: answered is int ? answered : 0,
      outage: since is int && why is String ? (sinceMs: since, why: why) : null,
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

  /// Takes what is seen of [p]'s machines now; true when that began or ended
  /// an outage.
  bool see(
    SchedCloudProvider p,
    List<SchedCloudSight> seen, {
    required int nowMs,
  }) {
    final SchedCloudStanding was = _of[p]!;
    return (_of[p] = was.next(seen, nowMs: nowMs)).outage != was.outage;
  }

  /// Puts what changed on record. Throws [FileSystemException].
  void save() {
    bool stale(SchedCloudProvider p) =>
        _of[p]!.outage != _written[p]!.outage ||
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
