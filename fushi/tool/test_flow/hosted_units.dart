/// The hosted side of the full suite's units as another machine sees it: which
/// `unit-tests (i/n)` shards of a commit's main.yml run are queued or running,
/// which timing table that run partitions by, and the claim queue of a helper
/// that takes units beside it. Used by the local gate (tool/local_gate.dart)
/// and the Claude cloud machines (tool/cloud_units.dart); unit_status.dart has
/// the units themselves.
///
/// Only dart:* imports (and tool libraries with only dart:* imports): a cloud
/// machine asks these questions before it has run any pub get.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'gh.dart';
import 'hosted_queue.dart';
import 'local_gate_status.dart' show GhRunner;
import 'unit_status.dart';

/// Concurrent shard claimants can share a read, but never reuse a completed
/// "current" answer. Only a confirmed different SHA stops further claims.
class UnitHeadCheck {
  UnitHeadCheck(this.sha, this.readHead);

  final String sha;
  final Future<String?> Function() readHead;
  Future<bool>? _pending;
  bool _moved = false;
  bool get superseded => _moved;

  Future<bool> moved() =>
      _pending ??= _check().whenComplete(() => _pending = null);

  Future<bool> _check() async {
    if (_moved) return true;
    final String? head = await readHead();
    if (head != null &&
        RegExp(r'^[0-9a-f]{40}$').hasMatch(head) &&
        head != sha) {
      _moved = true;
    }
    return _moved;
  }
}

/// The units of `0..total-1` the hosted run is running right now: its
/// `unit-tests (<i>/<total>)` check runs that are in progress. [checkRuns]
/// are `{name, status}` objects of the commit's check runs.
Set<int> hostedRunningUnits(List<Map<String, dynamic>> checkRuns, int total) {
  final RegExp name = RegExp(r'^unit-tests \((\d+)/(\d+)\)$');
  return <int>{
    for (final Map<String, dynamic> r in checkRuns)
      if (r['status'] == 'in_progress')
        if (name.firstMatch('${r['name']}') case final RegExpMatch m)
          if (int.parse(m.group(2)!) == total && int.parse(m.group(1)!) < total)
            int.parse(m.group(1)!),
  };
}

/// Only an unambiguous queued Actions check for this exact head counts.
/// A second active or finished check takes precedence over a queued copy.
Set<int> queuedHostedUnits(
  List<Map<String, dynamic>> checks,
  String sha,
  int total,
) {
  final Set<int> queued = <int>{};
  final Set<int> unavailable = <int>{};
  for (final Map<String, dynamic> row in checks) {
    if (row['app'] != 'github-actions' || row['head_sha'] != sha) continue;
    for (int i = 0; i < total; i++) {
      if (row['name'] != 'unit-tests ($i/$total)') continue;
      (row['status'] == 'queued' ? queued : unavailable).add(i);
    }
  }
  return queued.difference(unavailable);
}

// GitHub creates no shard checks until host-test-libs finishes. While
// that dependency queues, offer only the last shard to the idle worker.
// The caller must verify the owning plan and its full-suite timing log.
// Any matrix evidence (even from a different partition) ends speculation.
Set<String> queuedLibraryJobs(List<Map<String, dynamic>> checks, String sha) {
  final queue = LibraryQueue();
  for (final row in checks) {
    if (row['app'] != 'github-actions' || row['head_sha'] != sha) continue;
    final name = row['name'];
    if (name is String) queue.add(name, row['status'], row['conclusion']);
  }
  return queue.jobs;
}

Set<int> assistCandidates(
  List<Map<String, dynamic>> checks,
  String sha,
  int total,
) {
  final queued = queuedHostedUnits(checks, sha, total);
  if (queued.isNotEmpty ||
      total < 1 ||
      queuedLibraryJobs(checks, sha).isEmpty) {
    return queued;
  }
  return {total - 1};
}

/// A failed request, including malformed or incomplete pagination, is
/// different from a successful request that found no waiting work.
Future<List<Map<String, dynamic>>?> hostedChecks(
  String repo,
  String sha, {
  GhRunner runner = runGh,
}) async {
  final ProcessResult r = await runner(<String>[
    'api',
    '--paginate',
    'repos/$repo/commits/$sha/check-runs?per_page=100',
    '--jq',
    '.check_runs[] | {name, status, conclusion, details_url, head_sha, app: .app.slug} | @json',
  ]);
  if (r.exitCode != 0) {
    stderr.writeln('  [units] could not list hosted checks: ${r.stderr}');
    return null;
  }
  final List<Map<String, dynamic>> rows = <Map<String, dynamic>>[];
  try {
    for (final String line in const LineSplitter().convert(
      r.stdout.toString(),
    )) {
      if (line.trim().isEmpty) continue;
      Object? value = jsonDecode(line);
      if (value is String) value = jsonDecode(value);
      if (value is! Map<String, dynamic>) {
        throw const FormatException('invalid check run');
      }
      rows.add(value);
    }
  } on FormatException catch (e) {
    stderr.writeln('  [units] unreadable checks: ${e.message}');
    return null;
  }
  return rows;
}

/// A timing label is scheduling input, never evidence of passing a unit.
/// The plan resolves it before the matrix starts. The commit pin is not
/// published until shard zero *finishes*, often after the queue is empty.
typedef HostedUnitPlan = ({String run, String job});

HostedUnitPlan? queuedUnitPlan(
  List<Map<String, dynamic>> checks,
  String repo,
  String sha,
  int total,
) {
  final Set<int> queued = queuedHostedUnits(checks, sha, total);
  final Set<String> names = queued.isEmpty
      ? queuedLibraryJobs(checks, sha)
      : {for (final i in queued) 'unit-tests ($i/$total)'};
  final Set<String> runs = {};
  final Set<HostedUnitPlan> plans = {};
  final url = RegExp(
    '^https://github[.]com/${RegExp.escape(repo)}/actions/runs/'
    r'([0-9]+)/job/([0-9]+)$',
    caseSensitive: false,
  );
  for (final row in checks) {
    if (row['app'] != 'github-actions' || row['head_sha'] != sha) continue;
    final match = url.firstMatch('${row['details_url']}');
    if (names.contains(row['name']) && row['status'] == 'queued') {
      if (match == null) return null;
      runs.add(match[1]!);
    } else if (match != null &&
        row['name'] == 'plan' &&
        row['status'] == 'completed' &&
        row['conclusion'] == 'success') {
      plans.add((run: match[1]!, job: match[2]!));
    }
  }
  if (runs.length != 1) return null;
  return plans.where((p) => p.run == runs.single).singleOrNull;
}

/// The runner starting is too early: until its unit check finishes it can
/// still reuse our result. Require the test step itself on the exact plan.
Future<bool> hostedTestsStarted({
  required String repo,
  required String sha,
  required HostedUnitPlan plan,
  required int index,
  required int total,
  GhRunner runner = runGh,
}) async {
  try {
    final response = await runner([
      'api',
      'repos/$repo/actions/runs/${plan.run}/jobs?filter=latest&per_page=100',
    ]);
    if (response.exitCode != 0) return false;
    final data = jsonDecode(response.stdout.toString());
    if (data is! Map || data['jobs'] is! List) return false;
    final jobs = data['jobs'] as List;
    if (jobs.length != data['total_count']) return false;
    Map? job(String name) => jobs
        .whereType<Map>()
        .where(
          (j) =>
              j['name'] == name &&
              j['head_sha'] == sha &&
              j['run_id'].toString() == plan.run,
        )
        .singleOrNull;
    final owner = job('plan');
    if (owner == null ||
        owner['id'].toString() != plan.job ||
        owner['conclusion'] != 'success') {
      return false;
    }
    final shard = job('unit-tests ($index/$total)');
    final steps = shard?['steps'];
    if (steps is! List) return false;
    final test = steps
        .whereType<Map>()
        .where(
          (s) =>
              s['name'] ==
              'Run unit tests (main app, file shard $index/$total)',
        )
        .singleOrNull;
    return test?['status'] == 'in_progress' ||
        (test?['status'] == 'completed' && test?['conclusion'] == 'success');
  } on FormatException {
    return false;
  } on ProcessException {
    return false;
  }
}

/// Only the helper's own client consumes the signal. Never kill a process
/// by PID or cancel an Actions run when the matrix catches up.
Future<T> whileAssisting<T>({
  required File signal,
  required Future<bool> Function() started,
  UnitHeadCheck? head,
  required Future<T> Function() run,
  Duration interval = const Duration(minutes: 1),
}) async {
  bool checking = false;
  final timer = Timer.periodic(interval, (timer) async {
    if (checking) return;
    checking = true;
    try {
      // A superseded PR can leave thousands of tests running before
      // the next claim. Only a confirmed different head ends this work.
      final bool moved = head != null && await head.moved();
      if (!timer.isActive || (!moved && !await started())) return;
      if (timer.isActive && signal.parent.existsSync()) {
        final output = moved
            ? File('${signal.parent.path}/$kMovedUnitFile')
            : signal;
        output.writeAsStringSync('started');
        timer.cancel();
      }
    } on ProcessException {
      // A failed probe is not evidence. Try again on the next tick.
    } on FileSystemException {
      // The client may not have opened its directory yet.
    } finally {
      checking = false;
    }
  });
  try {
    return await run();
  } finally {
    timer.cancel();
  }
}

/// Read only the exact unit_status_ci.dart resolve record. Do not log the
/// job's output, guess the newest artifact, or publish a pin from this read.
Future<String?> hostedPlanTable(
  String repo,
  String sha,
  HostedUnitPlan plan, {
  GhRunner runner = runGh,
}) async {
  final r = await runner(['api', 'repos/$repo/actions/jobs/${plan.job}/logs']);
  if (r.exitCode != 0) return null;
  final record = RegExp(
    r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z Units of '
    '${RegExp.escape(sha)}: table '
    r'(\S+)(?: \(pinned earlier; the newest pick was \S+\))?$',
  );
  final labels = const LineSplitter()
      .convert(r.stdout.toString())
      .map(record.firstMatch)
      .whereType<RegExpMatch>()
      .map((m) => m[1]!);
  final label = labels.singleOrNull;
  return label != null && tableArtifactId(label) != null ? label : null;
}

/// The order the local gate takes units in: from the highest index down --
/// when the hosted matrix is short of runners its shards start from index 0
/// up, so the two sides work from opposite ends -- and the units a hosted
/// shard is running right now last: they are probably done by the time the
/// rest is, and the statuses are re-read before each unit.
List<int> unitClaimOrder(int total, Set<int> hostedRunning) => <int>[
  for (int i = total - 1; i >= 0; i--)
    if (!hostedRunning.contains(i)) i,
  for (int i = total - 1; i >= 0; i--)
    if (hostedRunning.contains(i)) i,
];

/// How many units the local gate runs at once: the next unit starts while the
/// previous one's last suites finish on one node, instead of the other nodes
/// idling through that tail.
const int kLocalGateUnitConcurrency = 2;

typedef HostedPlacement = ({Set<int> running, Set<int> queued});

/// A claim is exclusive within this gate. Workers requesting work together
/// share only the in-flight GitHub reads. A later claim sees the latest
/// hosted placements; an in-progress check is never evidence of success.
class LocalUnitQueue {
  LocalUnitQueue({
    required this.total,
    required this.digest,
    required this.readStatuses,
    required this.readPlacement,
    this.queuedOnly = false,
    this.order = unitClaimOrder,
  }) : _remaining = <int>{for (int i = 0; i < total; i++) i};

  final int total;
  final String digest;
  final Future<List<CommitStatus>?> Function() readStatuses;
  final Future<HostedPlacement> Function() readPlacement;
  final bool queuedOnly;

  /// Which units to try, first to last, given the ones a hosted shard is
  /// running. A unit it leaves out is never claimed.
  final List<int> Function(int total, Set<int> hostedRunning) order;
  final Set<int> _remaining;
  final List<int> greenElsewhere = <int>[];
  Future<HostedPlacement>? _pending;
  Future<List<CommitStatus>?>? _reading;

  // Share concurrent requests only. Each subsequent poll sees a fresh list
  // scoped to the head SHA by statusListCommand, just like claim().
  Future<List<CommitStatus>?> _statuses() =>
      _reading ??= readStatuses().whenComplete(() => _reading = null);

  Future<bool> confirmed(int index) async {
    try {
      final statuses = await _statuses();
      return statuses != null &&
          unitGreen(statuses, index: index, total: total, digest: digest);
    } on ProcessException {
      return false;
    }
  }

  bool get hasWork => _remaining.isNotEmpty;

  /// A full gate must finish the whole suite, so overlap the tail of
  /// one unit with the next. A helper competes with the hosted queue:
  /// two partial units earn no credit. Give the first claim the entire
  /// idle pool, then refresh the queue before taking another. The dist
  /// scheduler still runs batches on multiple machines concurrently.
  Future<void> runWorkers(Future<void> Function() worker) async {
    final width = queuedOnly ? 1 : kLocalGateUnitConcurrency;
    await Future.wait(<Future<void>>[for (int w = 0; w < width; w++) worker()]);
  }

  Future<HostedPlacement> _refresh() async {
    final (statuses, placement) = await (_statuses(), readPlacement()).wait;
    if (queuedOnly && statuses == null) {
      throw StateError('cannot confirm unit statuses');
    }
    if (statuses != null) {
      // Success for one partition is immutable on this commit. Never
      // combine partial results for two partitions. The final verdict
      // still reads all statuses back independently.
      final bool covered = fullyGreenDigest(statuses, total: total) != null;
      _remaining.removeWhere((int i) {
        if (!covered &&
            !unitGreen(statuses, index: i, total: total, digest: digest)) {
          return false;
        }
        greenElsewhere.add(i);
        return true;
      });
    }
    return placement;
  }

  Future<({int index, bool hosted})?> claim() async {
    if (!hasWork) return null;
    final HostedPlacement placement = await (_pending ??= _refresh()
        .whenComplete(() => _pending = null));
    // No await between choosing and removing: other workers may have
    // resumed from the same read and taken the last unit.
    for (final int index in order(total, placement.running)) {
      if (queuedOnly &&
          (!placement.queued.contains(index) ||
              placement.running.contains(index))) {
        continue;
      }
      if (_remaining.remove(index)) {
        return (index: index, hosted: placement.running.contains(index));
      }
    }
    return null;
  }
}
