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

/// How long the [machine]th machine of a provider (1: the one used last) is
/// worth keeping idle: a quarter longer than the longest of the lulls in [uses],
/// those of up to [kSchedKeepMost], after which that many were at work again.
/// Zero when there was none: it goes when it wants to.
Duration schedKeepIdle(Iterable<SchedUse> uses, {required int machine}) {
  final List<(int, int)> turns =
      <(int, int)>[
        for (final SchedUse u in uses) ...<(int, int)>[
          (u.fromUs, 1),
          (u.toUs, -1),
        ],
      ]..sort(((int, int) a, (int, int) b) {
        final int c = a.$1.compareTo(b.$1);
        // One batch right after another is no lull.
        return c != 0 ? c : b.$2.compareTo(a.$2);
      });
  int atWork = 0;
  int? sinceUs;
  int longest = 0;
  for (final (int us, int d) in turns) {
    final int before = atWork;
    atWork += d;
    if (before >= machine && atWork < machine) {
      sinceUs = us;
    } else if (before < machine && atWork >= machine && sinceUs != null) {
      final int lull = us - sinceUs;
      if (lull <= kSchedKeepMost.inMicroseconds) {
        longest = math.max(longest, lull);
      }
    }
  }
  return Duration(
    microseconds: math.min(longest * 5 ~/ 4, kSchedKeepMost.inMicroseconds),
  );
}

/// Which of the idle machines of one provider are kept: [idleSinceUs] when each
/// of them last had work, [atWork] how many others have some now.
Set<String> schedKept(
  Iterable<SchedUse> uses, {
  required Map<String, int> idleSinceUs,
  required int atWork,
  required int nowUs,
}) {
  final List<String> order = idleSinceUs.keys.toList()
    ..sort((String a, String b) {
      final int c = idleSinceUs[b]!.compareTo(idleSinceUs[a]!);
      return c != 0 ? c : a.compareTo(b);
    });
  return <String>{
    for (final (int i, String name) in order.indexed)
      if (nowUs - idleSinceUs[name]! <
          schedKeepIdle(uses, machine: atWork + i + 1).inMicroseconds)
        name,
  };
}
