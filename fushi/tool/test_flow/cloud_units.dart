/// Claude cloud machines as extra hands for the full unit-test suite: which
/// units such a machine may take, in what order, and how many machines a
/// hosted run asks for. The entry points are tool/cloud_units_fire.dart (the
/// hosted side, main.yml plan) and tool/cloud_units.dart (the machine).
///
/// A Claude cloud session is a throwaway Linux VM (4 vCPU, 16 GB) nobody can
/// connect *to*, so it cannot be a dist node (the scheduler drives those over
/// ssh). It fits the pull side that already exists: the full suite is cut
/// into units (unit_status.dart), and whoever runs one green writes its
/// status; the hosted shard then skips it. A cloud machine is one more such
/// writer, under the rules of `local_gate.dart --assist-hosted`: only units
/// the hosted run still has *queued*, only success is ever written, and it
/// lets go as soon as the hosted shard starts the same tests. When no machine
/// comes, or one fails, nothing was taken away from the hosted run: that is
/// the fallback, there is no second path to keep working.
///
/// Only dart:* imports: the plan job runs the fire side with a bare Dart SDK.
library;

/// How long the run's first job must have waited for a hosted runner before
/// cloud machines are asked for. A cloud machine needs a few minutes to boot
/// and prepare; with a shorter queue the hosted shards are running by then.
const Duration kCloudUnitsMinQueue = Duration(minutes: 5);

/// The most machines one run asks for unless CLOUD_UNITS_MAX says otherwise.
/// The routine behind them accepts 30 starts an hour (Claude Code docs,
/// "Usage and limits").
const int kCloudUnitsDefaultMax = 4;

/// Unit 0 is never taken: the hosted shard 0 prepares anyway (Flutter GPU
/// tests) and is the one that pins the timing table once it is green.
const int kCloudUnitsFirst = 1;

/// How many cloud machines a run of [units] units asks for after its plan job
/// waited [queueWait] for a runner: none under [kCloudUnitsMinQueue], then one
/// more for every further [kCloudUnitsMinQueue] of queue, up to [max] and
/// never more than there are units to take.
int cloudMachineCount({
  required Duration queueWait,
  required int units,
  required int max,
}) {
  final int takeable = units - kCloudUnitsFirst;
  if (queueWait < kCloudUnitsMinQueue || takeable < 1 || max < 1) return 0;
  final int wanted =
      queueWait.inMilliseconds ~/ kCloudUnitsMinQueue.inMilliseconds;
  final int most = max < takeable ? max : takeable;
  return wanted < most ? wanted : most;
}

/// One machine of the group a run asked for: number [index] of [total].
class CloudLane {
  const CloudLane(this.index, this.total);

  final int index;
  final int total;

  /// `<index>/<total>`, 0-based; null when malformed or out of range.
  static CloudLane? tryParse(String raw) {
    final RegExpMatch? m = RegExp(r'^(\d{1,2})/(\d{1,2})$').firstMatch(raw);
    if (m == null) return null;
    final int index = int.parse(m[1]!);
    final int total = int.parse(m[2]!);
    return total < 1 || index >= total ? null : CloudLane(index, total);
  }

  @override
  String toString() => '$index/$total';
}

/// The order a cloud machine takes units in. Machines started together see
/// the same queue at the same moment and have no way to talk to each other,
/// so each starts with its own units ([lane]) and turns to the others' only
/// after those. From the lowest index up: the local gate works from the
/// highest down (local_gate.dart unitClaimOrder).
List<int> cloudClaimOrder(int total, CloudLane lane) {
  bool own(int i) => (i - kCloudUnitsFirst) % lane.total == lane.index;
  final List<int> all = <int>[for (int i = kCloudUnitsFirst; i < total; i++) i];
  return <int>[
    ...all.where(own),
    // The next lane's first: two machines that run out do not both turn to
    // the same one.
    for (int step = 1; step < lane.total; step++)
      ...all.where(
        (int i) =>
            (i - kCloudUnitsFirst) % lane.total ==
            (lane.index + step) % lane.total,
      ),
  ];
}

/// What the run's checks say a cloud machine should do now.
enum CloudPhase {
  /// The unit shards do not exist yet: plan or the shared host libraries are
  /// still to finish.
  wait,

  /// Some unit shard is queued.
  claim,

  /// Every unit shard has started (or the run never had any).
  done,
}

/// [checks] are the head commit's check runs (local_gate.dart hostedChecks);
/// [queued] the unit shards among them still waiting for a runner.
CloudPhase cloudPhase(
  List<Map<String, dynamic>> checks,
  String sha, {
  required Set<int> queued,
}) {
  if (queued.any((int i) => i >= kCloudUnitsFirst)) return CloudPhase.claim;
  bool planned = false;
  for (final Map<String, dynamic> row in checks) {
    if (row['app'] != 'github-actions' || row['head_sha'] != sha) continue;
    final String name = '${row['name']}';
    // The matrix exists and nothing of it is queued. (A run without a full
    // suite leaves one skipped row with the unexpanded matrix name.)
    if (name.startsWith('unit-tests')) return CloudPhase.done;
    if (name == 'plan') planned = true;
  }
  // GitHub creates the shards only when host-test-libs has finished.
  return planned ? CloudPhase.wait : CloudPhase.done;
}

/// The run-specific line a start carries to the machine. It reaches the
/// session as text marked untrusted, so tool/cloud_units.dart takes nothing
/// from it but these fields, checked, and looks everything else up on GitHub.
String cloudUnitsRequest({required int pr, required CloudLane lane}) =>
    'pr=$pr lane=$lane';
