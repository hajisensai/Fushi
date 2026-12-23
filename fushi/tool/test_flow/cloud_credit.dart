/// Whether what cloud machines ran of a unit may count as the hosted shard's
/// result (tool/local_gate.dart --assist-hosted posts it, with the owner's
/// sign-in; docs/agent/cloud-units.md).
///
/// A batch that ends with exit code 0 is not proof enough: a test may have
/// skipped itself because the machine lacks what it needs (a browser, a
/// library), and an event log may have been cut off. So every suite a cloud
/// machine ran must have an event log that reaches its end, in which every
/// test that began also ended, and well; and it may have skipped only what
/// GitHub's own shard skipped too (suite_timings.dart readHostedSkips). A
/// unit with anything else in it is not counted, and GitHub runs it.
library;

import 'dart:convert';
import 'dart:io';

import 'suite_timings.dart' show matchKnownSuite;

/// The name of a cloud node (sched_remote_cloud.dart createCloudRemotes).
final RegExp kCloudNodeName = RegExp(r'^cloud-[1-9]\d*$');

class CloudCredit {
  const CloudCredit({required this.ran, required this.why});
  const CloudCredit.none() : ran = false, why = const <String>[];

  /// A cloud machine ran some of it.
  final bool ran;

  /// What keeps it from counting; empty when nothing does.
  final List<String> why;
}

/// Reads the output directory [dir] of a dist_test run that was green.
/// [skippedByHosted] null: not known, so nothing may have been skipped.
CloudCredit cloudCredit(
  Directory dir, {
  required Map<String, Set<String>>? skippedByHosted,
}) {
  final File batches = File('${dir.path}/batches.jsonl');
  if (!batches.existsSync()) {
    return const CloudCredit(
      ran: false,
      why: <String>['no record of which machine ran what'],
    );
  }
  bool ran = false;
  final List<String> why = <String>[];
  for (final String line in batches.readAsLinesSync()) {
    if (line.trim().isEmpty) continue;
    final Object? entry;
    try {
      entry = jsonDecode(line);
    } on FormatException {
      why.add('an unreadable line in batches.jsonl');
      continue;
    }
    if (entry is! Map<String, Object?>) continue;
    final String node = '${entry['node']}';
    // Only a batch that passed says anything about its suites; the others
    // ran again elsewhere.
    if (!kCloudNodeName.hasMatch(node) ||
        entry['outcome'] != 'ok' ||
        entry['purpose'] == 'rerun') {
      continue;
    }
    ran = true;
    final Object? paths = entry['paths'];
    why.addAll(
      _batchBars(
        File('${dir.path}/batch-${entry['batch']}.$node.jsonl'),
        <String>{
          if (paths is List<Object?>)
            for (final Object? p in paths) '$p',
        },
        skippedByHosted,
      ),
    );
  }
  return CloudCredit(ran: ran, why: why);
}

List<String> _batchBars(
  File events,
  Set<String> suites,
  Map<String, Set<String>>? skippedByHosted,
) {
  if (!events.existsSync()) return <String>['no event log ${events.path}'];
  final Map<int, String?> suiteOf = <int, String?>{};
  final Map<int, ({String? suite, String name})> open =
      <int, ({String? suite, String name})>{};
  final Set<String> seen = <String>{};
  final List<String> why = <String>[];
  bool ended = false;
  void close() {
    if (!ended) why.add('the event log of ${suites.length} suites is cut off');
    for (final ({String? suite, String name}) t in open.values) {
      why.add('${t.suite}: "${t.name}" never ended');
    }
    suiteOf.clear();
    open.clear();
  }

  bool started = false;
  for (final String line in events.readAsLinesSync()) {
    if (!line.startsWith('{')) continue;
    final Object? event;
    try {
      event = jsonDecode(line);
    } on FormatException {
      // A test's own output; a line of events cut in two leaves its test open.
      continue;
    }
    switch (event) {
      case {'type': 'start'}:
        if (started) close();
        started = true;
        ended = false;
      case {
        'type': 'suite',
        'suite': {'id': final int id, 'path': final String path},
      }:
        suiteOf[id] = matchKnownSuite(path, suites);
      case {
        'type': 'testStart',
        'test': {
          'id': final int id,
          'suiteID': final int suite,
          'name': final String name,
        },
      }:
        open[id] = (suite: suiteOf[suite], name: name);
      case {'type': 'testDone', 'testID': final int id}:
        final ({String? suite, String name})? t = open.remove(id);
        final String? suite = t?.suite;
        if (t == null || suite == null) continue;
        seen.add(suite);
        final Map<Object?, Object?> done = event;
        if (done['result'] != 'success') {
          why.add('$suite: "${t.name}" ended as ${done['result']}');
        } else if (done['skipped'] == true &&
            done['hidden'] != true &&
            skippedByHosted?[suite]?.contains(t.name) != true) {
          why.add('$suite: "${t.name}" was skipped');
        }
      case {'type': 'done', 'success': final Object? success}:
        ended = success == true;
    }
  }
  close();
  for (final String s in suites) {
    if (!seen.contains(s)) why.add('$s: not in the event log');
  }
  return why;
}
