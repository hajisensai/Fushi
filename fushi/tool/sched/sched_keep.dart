// How long a cloud machine with nothing to do is kept for what comes next.
//
// It leaves by itself after 20 idle minutes (cloud_worker.dart), however soon
// it was needed again on other days: asked for once more it takes three or four
// minutes to come and three to get ready, and a whole round waits for that
// (2026-12-30: ten machines asked for again ten minutes after they had gone;
// the first of them ran a test 6 minutes into a round of 18). The scheduler can
// have it stay (sched_remote_cloud.dart SchedWakeable.expect), and knows from
// its journal how long the lulls are after which so many machines were wanted
// again.
import 'dart:math' as math;

/// When a batch had a machine.
typedef SchedUse = ({int fromUs, int toUs});

/// A lull longer than this is an end, not a pause: nothing is kept for longer,
/// and none that lasted longer counts.
const Duration kSchedKeepMost = Duration(minutes: 60);

/// How far back lulls are looked for.
const Duration kSchedKeepWindow = Duration(hours: 24);

/// How long each machine of a provider is worth keeping idle, the one used last
/// first: a quarter longer than the longest of the lulls in [uses], those of up
/// to [kSchedKeepMost], after which that many were at work again. Zero, or
/// beyond the end, when there was none: it goes when it wants to.
///
/// In one pass: every start and every end changes whether one certain number of
/// machines is at work, and no other.
List<Duration> schedKeepIdle(Iterable<SchedUse> uses) {
  final List<(int, int)> turns =
      <(int, int)>[
        for (final SchedUse u in uses)
          // One that was over as it began had no machine at work.
          if (u.toUs > u.fromUs) ...<(int, int)>[(u.fromUs, 1), (u.toUs, -1)],
      ]..sort(((int, int) a, (int, int) b) {
        final int c = a.$1.compareTo(b.$1);
        // One batch right after another: nobody waited in between, and they
        // were not two at work.
        return c != 0 ? c : a.$2.compareTo(b.$2);
      });
  int atWork = 0;
  // Of k + 1 machines: since when not so many are at work, and the longest
  // such time that was a lull.
  final List<int?> sinceUs = <int?>[];
  final List<int> longest = <int>[];
  for (final (int us, int d) in turns) {
    if (d < 0) {
      sinceUs[--atWork] = us;
      continue;
    }
    if (atWork == longest.length) {
      sinceUs.add(null);
      longest.add(0);
    }
    if (sinceUs[atWork] case final int since) {
      final int lull = us - since;
      if (lull <= kSchedKeepMost.inMicroseconds) {
        longest[atWork] = math.max(longest[atWork], lull);
      }
    }
    atWork++;
  }
  return <Duration>[
    for (final int l in longest)
      Duration(
        microseconds: math.min(l * 5 ~/ 4, kSchedKeepMost.inMicroseconds),
      ),
  ];
}

/// What ran on the machines of one provider of late, and which of them it says
/// to keep. Asked with every probe, every tick and every job; what the batches
/// say is worked out again only when they are others.
class SchedCloudUses {
  final List<({String node, SchedUse use})> _uses =
      <({String node, SchedUse use})>[];
  final Map<String, int> _lastUs = <String, int>{};

  /// When the first of [_uses] to end did.
  int? _firstUs;
  List<Duration>? _keep;

  /// How often the batches were gone through (tests).
  int scans = 0;

  void add(String node, SchedUse use) {
    _uses.add((node: node, use: use));
    _lastUs[node] = math.max(_lastUs[node] ?? 0, use.toUs);
    _firstUs = math.min(_firstUs ?? use.toUs, use.toUs);
    _keep = null;
  }

  /// When [node] last had work; null when not in [kSchedKeepWindow].
  int? lastUs(String node, {required int nowUs}) {
    final int? us = _lastUs[node];
    return us == null || _old(us, nowUs) ? null : us;
  }

  static bool _old(int toUs, int nowUs) =>
      nowUs - toUs > kSchedKeepWindow.inMicroseconds;

  /// Which of the idle machines are kept: [idleSinceUs] when each of them last
  /// had work, [atWork] how many others have some now.
  Set<String> kept({
    required Map<String, int> idleSinceUs,
    required int atWork,
    required int nowUs,
  }) {
    if (_firstUs case final int first when _old(first, nowUs)) {
      _uses.removeWhere(
        (({String node, SchedUse use}) u) => _old(u.use.toUs, nowUs),
      );
      _lastUs.removeWhere((String _, int us) => _old(us, nowUs));
      _firstUs = _uses.isEmpty
          ? null
          : _uses
                .map((({String node, SchedUse use}) u) => u.use.toUs)
                .reduce(math.min);
      _keep = null;
    }
    if (idleSinceUs.isEmpty) return const <String>{};
    final List<Duration> keep = _keep ??= () {
      scans++;
      return schedKeepIdle(
        _uses.map((({String node, SchedUse use}) u) => u.use),
      );
    }();
    final List<String> order = idleSinceUs.keys.toList()
      ..sort((String a, String b) {
        final int c = idleSinceUs[b]!.compareTo(idleSinceUs[a]!);
        return c != 0 ? c : a.compareTo(b);
      });
    return <String>{
      for (final (int i, String name) in order.indexed)
        if (atWork + i < keep.length &&
            nowUs - idleSinceUs[name]! < keep[atWork + i].inMicroseconds)
          name,
    };
  }
}
