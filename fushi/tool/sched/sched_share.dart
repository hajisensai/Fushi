// How long work that goes before other work (sched_urgent.dart) may do so.
// Pure: the daemon and the forecast of a wait (sched_policy.dart schedEta) keep
// the same account.
//
// What is counted is time that passes, on each machine by itself. Somebody is
// *kept out* while he would start on it now if none of the favoured work ran
// there or had memory kept free, and cannot. Of the batches in the kind of
// place he waits for, a slot or a light lane, [SchedShareNow.taken] of
// [SchedShareNow.of] are the favoured work's then (where both are waited for,
// the one of which it has more), else none:
//
//  - The debt changes by share-to-one of that: with a share of a half, for
//    every minute, by a minute if it has all of them, by nothing if it has half,
//    and by minus one if nobody is kept out.
//  - So it is paid whatever the others make of that time: they had the machine
//    or could have had it. An account paid by what they run is never paid where
//    only their own work keeps them from running, and then the favoured work
//    waits for good (2026-12-30: 0.3 % of a machine of 64 GB, whose room for
//    an ordinary analyze the merge gate always had).
//  - While those who wait could not start there even without any of this
//    scheduler's work (it is down, others hold it), its clock stands still. Then
//    it binds nobody either: there is nobody to let go first.
//
// It is the favoured work's turn on a machine until it owes [SchedShare.grace],
// then the others' until that is made up for. What more time passes in which
// nobody is kept out, because what they run takes longer or nobody waits, is
// kept for its next one, up to as much again. While it is theirs it starts there only what those who wait would
// not have. What runs is not stopped.
//
// Memory for the first of the favoured work is kept free from the start of its
// turn, and may not be there before what the others run has ended. That time
// is owed like any other, but the turn does not end before one has started
// ([SchedShareNow.runs], [SchedShareNow.waits]): else it would be over with
// nothing begun wherever they run for longer than the grace, turn after turn.
//
// With G the grace, B the longest batch of the favoured work and O the others'
// a debt is never under -G, nor over G + O + B: it grows only while such a
// batch runs or memory is kept free for the next, and only one that began in
// its turn, or was let in beside a batch of theirs as over before it
// (sched_policy.dart _Round.leavesRoom), can keep out somebody who waited then.
// B and O are what they take, not what they were estimated at. So, whatever the
// machine and the work:
//
//  - above: over any time in which somebody waits who could have the machine,
//    the part of it taken from them is on average at most the share, and half
//    of G + O + B more in all. Who is first in line starts when what runs is
//    over and at most 2 G + B later.
//  - below: once what it has there has ended nobody is kept out, and the debt
//    falls by a minute a minute. So after at most G + O + B it is its turn
//    again, and then until it had as much, one batch at least. No debt is there
//    that cannot be paid. Where a batch of the others takes longer than 2 G it
//    has 2 G, or that one batch, for each of them, which may be less than half.
//
// One account a machine is enough, since the kind of place where it has more is
// what counts. Two (until 2026-12-30) say different things as soon as one of
// them stands still, and then each side waits for the other.
import 'dart:math' as math;

/// A machine now: of the [of] batches that run or would run there [taken] are
/// the favoured work's while it keeps somebody out. [of] 0: those who wait
/// could not have it. [sinceUs]: when the oldest batch the favoured work has
/// there began. [runs]: it has one there that no other of it had to let go
/// first. [waits]: the first of it that waits starts there as soon as what runs
/// has ended, if it is its turn.
typedef SchedShareNow = ({
  int taken,
  int of,
  int sinceUs,
  bool runs,
  bool waits,
});

class SchedShare {
  /// Nobody owes anything. [share]: the most the favoured work takes of a
  /// machine that others wait for.
  const SchedShare({required this.share, required this.grace})
    : _atUs = 0,
      _accounts = const <String, _Account>{},
      _now = const <String, SchedShareNow>{};

  const SchedShare._(
    this.share,
    this.grace,
    this._atUs,
    this._accounts,
    this._now,
  );

  final double share;
  final Duration grace;
  final int _atUs;
  final Map<String, _Account> _accounts;

  /// The machines as they are from [_atUs] on; one that is not there: nobody
  /// is kept out of it.
  final Map<String, SchedShareNow> _now;

  bool get owes => _accounts.values.any((_Account a) => a.owedUs > 0);

  /// Time by machine, of those where any is owed.
  Map<String, int> get owedUs => <String, int>{
    for (final MapEntry<String, _Account> e in _accounts.entries)
      if (e.value.owedUs > 0) e.key: e.value.owedUs,
  };

  /// Whether it is the favoured work's turn on [node]: until it owes [grace]
  /// and has started one, and after that not before all is made up for.
  bool goesFirst(String node) => !(_accounts[node]?.behind ?? false);

  /// What a minute adds to the debt of [node], in minutes.
  double _rate(String node) => switch (_now[node]) {
    null => -share / (1 - share),
    SchedShareNow(of: 0) => 0,
    SchedShareNow(:final int taken, :final int of) =>
      (taken / of - share) / (1 - share),
  };

  Set<String> get _nodes => <String>{..._accounts.keys, ..._now.keys};

  /// This at [nowUs], from when on the machines are [nodes] (null: as
  /// before).
  /// To be asked whenever a batch starts or ends or somebody begins or ceases
  /// to wait.
  SchedShare at(int nowUs, [Map<String, SchedShareNow>? nodes]) {
    final int now = math.max(nowUs, _atUs);
    final Map<String, SchedShareNow> then = nodes ?? _now;
    return SchedShare._(share, grace, now, <String, _Account>{
      for (final String node in <String>{..._nodes, ...then.keys})
        node: _accountAt(node, now, then[node]),
    }, then);
  }

  _Account _accountAt(String node, int now, SchedShareNow? then) {
    final _Account a =
        _accounts[node] ??
        const (owedUs: 0, behind: false, had: false, waitedUs: 0);
    final int graceUs = grace.inMicroseconds;
    // One nobody knew yet owes nothing and has nothing left either.
    final int added = _accounts.containsKey(node) || _now.containsKey(node)
        ? ((now - _atUs) * _rate(node)).round()
        : 0;
    int owed = a.owedUs + added;
    int waited = a.waitedUs;
    if (added > 0 && !a.behind && !a.had) {
      waited += math.max(0, owed - math.max(a.owedUs, graceUs));
    } else if (added > 0) {
      // Work that began when nobody waited, or as a small job, may keep out who
      // came since, one batch after the other. That is forgiven beyond what one
      // that went first can come to.
      final int most = graceUs + waited + now - _now[node]!.sinceUs;
      owed = math.max(a.owedUs, math.min(owed, most));
    }
    owed = math.max(owed, -graceUs);
    if (owed <= 0) waited = 0;
    final bool had = owed > 0 && a.had || (then?.runs ?? false);
    return (
      owedUs: owed,
      behind: a.behind
          ? owed > 0
          : owed >= graceUs && (had || !(then?.waits ?? false)),
      had: had,
      waitedUs: waited,
    );
  }

  /// When, as things are, the turn next changes on one of the machines; null:
  /// not by itself.
  int? get turnUs {
    int? next;
    for (final String node in _nodes) {
      final double rate = _rate(node);
      final int left =
          (goesFirst(node) ? grace.inMicroseconds : 0) -
          (_accounts[node]?.owedUs ?? 0);
      if (left == 0 || rate == 0 || (rate > 0) != goesFirst(node)) continue;
      if (left < 0 && rate > 0) continue;
      final int us = _atUs + (left / rate).ceil();
      if (next == null || us < next) next = us;
    }
    return next;
  }
}

/// Of a machine. [owedUs] under 0: what is left for the favoured work's next
/// turn. [behind]: it is the others' turn. [had]: since it last owed nothing the
/// favoured work had a batch, and [waitedUs] how long, past the grace, it had to
/// wait for that one.
typedef _Account = ({int owedUs, bool behind, bool had, int waitedUs});
