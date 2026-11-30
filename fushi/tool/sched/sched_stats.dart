// How busy each scheduler node was: the per-node part of
// `dart tool/heavy.dart --stats[=days]`, read from the daemon's task journal
// (<state>/sched/tasks.jsonl, one line per finished task, sched_daemon.dart
// _journal).
//
// Per node: how many batches ran, their run time in all, the occupancy (run
// time over the window: 1.0 is one slot busy the whole time, so a node with
// two slots kept full shows 2.0) and how long its batches waited between
// being queued and starting (p50 / p90).
//
// Pure apart from reading the file; unit-tested (test/tools/sched_stats_test.dart).
import 'dart:convert';
import 'dart:io';

import '../test_flow/heavy_history.dart' show heavyPercentile;

/// One finished task of the journal.
class SchedTaskRecord {
  const SchedTaskRecord({
    required this.node,
    required this.kind,
    required this.queuedUs,
    required this.startedUs,
    required this.endedUs,
    this.exitCode,
    this.infra,
    this.speculative = false,
  });

  final String node;
  final String kind;
  final int queuedUs;
  final int startedUs;
  final int endedUs;
  final int? exitCode;
  final String? infra;
  final bool speculative;

  Duration get ran => Duration(microseconds: endedUs - startedUs);
  Duration get waited => Duration(microseconds: startedUs - queuedUs);

  static SchedTaskRecord? fromJson(Object? j) {
    if (j is! Map<String, Object?>) return null;
    final Object? node = j['node'];
    final Object? queued = j['queuedUs'];
    final Object? started = j['startedUs'];
    final Object? ended = j['endedUs'];
    if (node is! String ||
        queued is! int ||
        started is! int ||
        ended is! int ||
        ended < started) {
      return null;
    }
    final Object? exit = j['exit'];
    final Object? infra = j['infra'];
    return SchedTaskRecord(
      node: node,
      kind: '${j['kind'] ?? 'other'}',
      queuedUs: queued,
      startedUs: started,
      endedUs: ended,
      exitCode: exit is int ? exit : null,
      infra: infra is String ? infra : null,
      speculative: j['speculative'] == true,
    );
  }
}

/// The tasks of [journal] that ended at or after [since]; unreadable lines
/// are skipped, a missing journal is none.
List<SchedTaskRecord> readSchedTasks(File journal, {required DateTime since}) {
  final int from = since.microsecondsSinceEpoch;
  final List<SchedTaskRecord> out = <SchedTaskRecord>[];
  final List<String> lines;
  try {
    lines = journal.readAsLinesSync();
  } on FileSystemException {
    return out;
  }
  for (final String line in lines) {
    if (line.trim().isEmpty) continue;
    SchedTaskRecord? r;
    try {
      r = SchedTaskRecord.fromJson(jsonDecode(line));
    } on FormatException {
      r = null;
    }
    if (r != null && r.endedUs >= from) out.add(r);
  }
  return out;
}

String _span(int seconds) => seconds < 120
    ? '${seconds}s'
    : seconds < 7200
    ? '${seconds ~/ 60}m${(seconds % 60).toString().padLeft(2, '0')}s'
    : '${seconds ~/ 3600}h${((seconds % 3600) ~/ 60).toString().padLeft(2, '0')}m';

/// One line per node over the window [since]..[until] (see the file header).
String renderSchedNodeStats(
  List<SchedTaskRecord> tasks, {
  required DateTime since,
  required DateTime until,
}) {
  final StringBuffer out = StringBuffer();
  if (tasks.isEmpty) {
    out.writeln('scheduler nodes: no finished task on record');
    return out.toString();
  }
  final int fromUs = since.microsecondsSinceEpoch;
  final int toUs = until.microsecondsSinceEpoch;
  final int windowUs = toUs > fromUs ? toUs - fromUs : 1;
  final Map<String, List<SchedTaskRecord>> byNode =
      <String, List<SchedTaskRecord>>{};
  for (final SchedTaskRecord t in tasks) {
    byNode.putIfAbsent(t.node, () => <SchedTaskRecord>[]).add(t);
  }
  out.writeln('scheduler nodes (tasks.jsonl):');
  for (final String node in byNode.keys.toList()..sort()) {
    final List<SchedTaskRecord> ts = byNode[node]!;
    int busyUs = 0;
    for (final SchedTaskRecord t in ts) {
      // Only the part inside the window counts toward occupancy.
      final int s = t.startedUs < fromUs ? fromUs : t.startedUs;
      final int e = t.endedUs > toUs ? toUs : t.endedUs;
      if (e > s) busyUs += e - s;
    }
    final int ranS = ts.fold<int>(
      0,
      (int s, SchedTaskRecord t) => s + t.ran.inSeconds,
    );
    final List<int> waits = <int>[
      for (final SchedTaskRecord t in ts)
        t.waited.isNegative ? 0 : t.waited.inSeconds,
    ];
    final int red = ts
        .where((SchedTaskRecord t) => t.exitCode != null && t.exitCode != 0)
        .length;
    final int infra = ts.where((SchedTaskRecord t) => t.infra != null).length;
    out.writeln(
      '  ${node.padRight(12)} ${'${ts.length}'.padLeft(5)} batch(es), '
      'ran ${_span(ranS)}, occupancy ${(busyUs / windowUs).toStringAsFixed(2)}, '
      'queued p50 ${_span(heavyPercentile(waits, 0.5))} / '
      'p90 ${_span(heavyPercentile(waits, 0.9))}'
      '${red == 0 ? '' : ', $red red'}'
      '${infra == 0 ? '' : ', $infra infrastructure failure(s)'}',
    );
  }
  return out.toString();
}
