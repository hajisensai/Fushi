// Who had how much where, for work that goes before other work and may not
// starve it (sched_urgent.dart). Pure: the daemon and the forecast of a wait
// (sched_policy.dart schedEta) keep the same account.
//
// One account for each place. A place is what is really competed for: a
// machine's slots, or its light lanes (sched_policy.dart _placeOf). An account
// of several machines would let what runs on one pay for another, and what can
// run only on that other would never get there.
//
//  - Debt: while a batch of the favoured work keeps somebody waiting for a
//    place ([SchedShareRun.keeps]), it owes the time it does so there, from its
//    start or from when he came. That is the place it is on, and any other of
//    the machine whose memory it has. All it is expected to take is owed at
//    once, and put right as it takes less or more, or as he is served.
//  - Payment: what the others really had there, slot time for slot time. How
//    many slots there are, or how many memory or other schedulers leave, does
//    not come into it: where the others get nothing, nothing is paid.
//  - While those who wait cannot have the place whatever this scheduler does
//    (the machine is down, others hold all of it), its clock stands still:
//    nothing is owed for that time, and nothing paid.
//  - While nobody waits there nothing new is owed, and what the favoured work
//    has, or one slot where it has none, pays too: the others could have had it.
//  - A batch that starts where too much is owed already has what the others
//    left ([SchedShareRun.yields]), and owes nothing for that.
//
// The favoured work goes first where it owes less than [SchedShare.grace], and
// nothing that runs is stopped. So at every place, whatever its size, for any
// stretch of time in which somebody waits there who would take it, with B its
// longest batch:
//    kept waiting - others' <= grace + B + the rest of what ran as it began,
// which leaves it its share in the long run. And who waits there and fits is
// not passed over for longer than what runs and [SchedShare.grace] take: one
// whole batch, at the longest, that began with some of the grace left.
import 'dart:math' as math;

/// A batch that runs: of the favoured work ([first]) or of the others, at
/// [place], expected to end at [endUs]. [yields]: once its work owes too much
/// it starts only where the others would not. [keeps]: the places where it
/// keeps somebody waiting now, its own or, by its memory, others.
typedef SchedShareRun = ({
  String task,
  String place,
  bool first,
  bool yields,
  int endUs,
  Set<String> keeps,
});

/// What the account knows of a batch: at each place from and until when what
/// it has is owed, less what of that the clock there stood still; from when it
/// was ([since]), be it so now or not; and whether the others left it its
/// place.
typedef _Known = ({
  String place,
  bool first,
  Map<String, _Span> owed,
  Map<String, int> since,
  bool left,
});
typedef _Span = ({int fromUs, int toUs, int stillUs});

class SchedShare {
  /// Nobody owes anything. [share]: the most the favoured work gets of the
  /// time of a place that others wait for.
  const SchedShare({required this.share, required this.grace})
    : _atUs = 0,
      _owedUs = const <String, int>{},
      _known = const <String, _Known>{},
      _wanted = const <String>{},
      _still = const <String>{};

  const SchedShare._(
    this.share,
    this.grace,
    this._atUs,
    this._owedUs,
    this._known,
    this._wanted,
    this._still,
  );

  final double share;
  final Duration grace;
  final int _atUs;
  final Map<String, int> _owedUs;
  final Map<String, _Known> _known;

  /// The places somebody waited for from [_atUs] on.
  final Set<String> _wanted;

  /// Those whose clock stood still from then on.
  final Set<String> _still;

  bool get owes => _owedUs.isNotEmpty;

  /// Slot time by place, of those where any is owed.
  Map<String, int> get owedUs => _owedUs;

  /// How much more the favoured work may owe at [place]: it goes first there
  /// where that is more than nothing.
  int leftUs(String place) => _leftUs(_owedUs, place);
  static int _lengthUs(_Span span) =>
      math.max(0, span.toUs - span.fromUs - span.stillUs);

  int _leftUs(Map<String, int> owed, String place) =>
      grace.inMicroseconds - (owed[place] ?? 0);

  /// This at [nowUs], when [runs] run, others wait for the places [wanted],
  /// and for those [still] only others who could not have them now. To be
  /// asked whenever a batch starts or ends or somebody begins or ceases to
  /// wait; one that is no longer among [runs] ended now.
  SchedShare at(
    int nowUs, {
    required Iterable<SchedShareRun> runs,
    required Set<String> wanted,
    Set<String> still = const <String>{},
  }) {
    final int now = math.max(nowUs, _atUs);
    final int passedUs = now - _atUs;
    final Map<String, int> owed = Map<String, int>.of(_owedUs);
    void add(String place, int us) => owed[place] = (owed[place] ?? 0) + us;
    final Map<String, SchedShareRun> running = <String, SchedShareRun>{
      for (final SchedShareRun r in runs) r.task: r,
    };

    // What had begun by then: longer or shorter than expected, and paid.
    final Map<String, int> paid = <String, int>{};
    final Map<String, _Known> known = <String, _Known>{};
    for (final MapEntry<String, _Known>(key: String task, value: _Known k)
        in _known.entries) {
      final SchedShareRun? r = running[task];
      final Map<String, _Span> spans = <String, _Span>{};
      for (final MapEntry<String, _Span>(key: String place, value: _Span span)
          in k.owed.entries) {
        final bool goesOn =
            r != null && (r.keeps.contains(place) || still.contains(place));
        final int toUs = goesOn ? math.max(now, r.endUs) : now;
        final _Span then = (
          fromUs: span.fromUs,
          toUs: toUs,
          stillUs: _still.contains(place)
              ? span.stillUs + math.max(0, now - math.max(_atUs, span.fromUs))
              : span.stillUs,
        );
        add(place, _lengthUs(then) - _lengthUs(span));
        if (goesOn) spans[place] = then;
      }
      if (!_still.contains(k.place) &&
          (!k.first || !_wanted.contains(k.place))) {
        paid[k.place] = (paid[k.place] ?? 0) + passedUs;
      }
      if (r != null) {
        known[task] = (
          place: k.place,
          first: k.first,
          owed: spans,
          since: k.since,
          left: k.left && (wanted.contains(k.place) || still.contains(k.place)),
        );
      }
    }
    final double rate = share / (1 - share);
    owed.updateAll((String place, int us) {
      final int had = paid[place] ?? 0;
      final int could = _wanted.contains(place) || _still.contains(place)
          ? had
          : math.max(had, passedUs);
      return us - (could * rate).round();
    });
    owed.removeWhere((String _, int us) => us <= 0);

    // What began, or has somebody waiting for its place, now.
    for (final SchedShareRun r in running.values) {
      final _Known? k = known[r.task];
      final bool first = k?.first ?? r.first;
      bool left = k?.left ?? false;
      final Map<String, _Span> spans = <String, _Span>{...?k?.owed};
      final Map<String, int> since = <String, int>{...?k?.since};
      for (final String place in first ? r.keeps : const <String>{}) {
        if (spans.containsKey(place)) continue;
        final int leftUs = _leftUs(owed, place);
        if (place == r.place) {
          left = left || (k == null && r.yields && leftUs <= 0);
          if (left) continue;
        }
        final int toUs = math.max(now, r.endUs);
        // Of several that keep him waiting only since he came, or since memory
        // is what he lacks, no more than makes the debt that of one: they
        // passed nobody over, and one job after another that finds them there
        // would add to it without end. One that owed there before does again:
        // between two of theirs there is room for a moment.
        final int fromUs = (k == null && place == r.place) || leftUs >= 0
            ? now
            : math.min(toUs, math.max(now, since[place] ?? now - leftUs));
        since[place] = math.min(since[place] ?? fromUs, fromUs);
        final _Span span = (fromUs: fromUs, toUs: toUs, stillUs: 0);
        spans[place] = span;
        add(place, _lengthUs(span));
      }
      known[r.task] = (
        place: r.place,
        first: first,
        owed: spans,
        since: since,
        left: left,
      );
    }
    owed.removeWhere((String _, int us) => us <= 0);
    return SchedShare._(share, grace, now, owed, known, wanted, still);
  }
}
