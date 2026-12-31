/// Whether what cloud machines ran may count: of a unit, as the hosted shard's
/// result (tool/local_gate.dart --assist-hosted posts it, with the owner's
/// sign-in), and of the merge gate, as its own ([cloudUnproven],
/// [cloudAnalyzeUnproven]); docs/agent/cloud-units.md.
///
/// A batch that ends with exit code 0 is not proof enough: a test may have
/// skipped itself because the machine lacks what it needs (a browser, a
/// library), and an event log may have been cut off. So every suite a cloud
/// machine ran must have an event log that reaches its end, in which every
/// test that began also ended, and well; and it may have skipped only what
/// GitHub's own shard skipped too (suite_timings.dart readHostedSkips). A
/// unit with anything else in it is not counted, and GitHub runs it; the merge
/// gate runs just those suites again without a cloud machine, whose results
/// then stand. So a cloud machine can only ever say green, never red.
library;

import 'dart:convert';
import 'dart:io';

import '../sched/sched_model.dart' show SchedCloudProvider;
import 'suite_timings.dart' show matchKnownSuite;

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
    if (SchedCloudProvider.ofNode(node) == null ||
        entry['outcome'] != 'ok' ||
        entry['purpose'] == 'rerun') {
      continue;
    }
    ran = true;
    final Object? paths = entry['paths'];
    why.addAll(<String>{
      for (final List<String> w in _batchBars(
        File('${dir.path}/batch-${entry['batch']}.$node.jsonl'),
        <String>{
          if (paths is List<Object?>)
            for (final Object? p in paths) '$p',
        },
        skippedByHosted,
      ).values)
        ...w,
    });
  }
  return CloudCredit(ran: ran, why: why);
}

/// What of a dist_test run in [dir] rests on a cloud machine's word alone.
class CloudUnproven {
  const CloudUnproven({
    required this.used,
    required this.ran,
    required this.why,
    this.unreadable = false,
  });
  const CloudUnproven.none()
    : used = false,
      ran = false,
      unreadable = false,
      why = const <String, List<String>>{};

  /// A cloud machine was given some of it, whatever came of that.
  final bool used;

  /// Some suite had a fair run on a cloud machine.
  final bool ran;

  /// The journal has a line that cannot be read: nothing is known for sure.
  final bool unreadable;

  /// Those of these suites that are not proven green there, and why.
  final Map<String, List<String>> why;
}

/// Reads a run of the merge gate, green or red: every suite that had a fair
/// run on a cloud machine must be shown to have passed there, a red batch's
/// other suites included. A run elsewhere takes nothing back: the journal names
/// a suite by its path only, and one that runs on two platforms has a run of
/// each.
CloudUnproven cloudUnproven(
  Directory dir, {
  required Map<String, Set<String>>? skippedByHosted,
}) {
  final File batches = File('${dir.path}/batches.jsonl');
  bool used = false;
  bool ran = false;
  bool unreadable = false;
  final Map<String, List<String>> why = <String, List<String>>{};
  for (final String line
      in batches.existsSync() ? batches.readAsLinesSync() : <String>[]) {
    if (line.trim().isEmpty) continue;
    final Object? entry;
    try {
      entry = jsonDecode(line);
    } on FormatException {
      used = true;
      unreadable = true;
      continue;
    }
    if (entry is! Map<String, Object?>) continue;
    final String node = '${entry['node']}';
    final bool there = SchedCloudProvider.ofNode(node) != null;
    used |= there;
    final Object? outcome = entry['outcome'];
    if (!there ||
        entry['purpose'] == 'rerun' ||
        (outcome != 'ok' && outcome != 'failed')) {
      continue;
    }
    ran = true;
    final Object? paths = entry['paths'];
    final Set<String> suites = <String>{
      if (paths is List<Object?>)
        for (final Object? p in paths) '$p',
    };
    final Map<String, List<String>> bars = _batchBars(
      File('${dir.path}/batch-${entry['batch']}.$node.jsonl'),
      suites,
      skippedByHosted,
      red: outcome == 'failed',
    );
    for (final MapEntry<String, List<String>> e in bars.entries) {
      why.putIfAbsent(e.key, () => <String>[]).addAll(e.value);
    }
  }
  return CloudUnproven(used: used, ran: ran, why: why, unreadable: unreadable);
}

/// What the raw logs of the dist_test run in [dir] show for release.yml's sake
/// (tool/release_shard_sign.mjs): the suites whose every test ran and passed on
/// one of [nodes], skipping only what GitHub's own shard skips, and how many
/// tests that were. Unlike [cloudCredit] no machine is taken at its word, and
/// any red, whatever a second run said, any other machine and anything
/// unreadable is in [why].
({Set<String> passed, int ran, List<String> why}) provenGreen(
  Directory dir, {
  required Set<String> nodes,
  required Map<String, Set<String>>? skippedByHosted,
}) {
  final Set<String> passed = <String>{};
  final List<String> why = <String>[];
  int ran = 0;
  final File batches = File('${dir.path}/batches.jsonl');
  for (final String line
      in batches.existsSync() ? batches.readAsLinesSync() : <String>[]) {
    if (line.trim().isEmpty) continue;
    Object? entry;
    try {
      entry = jsonDecode(line);
    } on FormatException {
      entry = null;
    }
    if (entry is! Map<String, Object?> || entry['paths'] is! List<Object?>) {
      why.add('an unreadable line in batches.jsonl');
      continue;
    }
    final String node = '${entry['node']}';
    final Object? outcome = entry['outcome'];
    final Set<String> suites = <String>{
      for (final Object? p in entry['paths']! as List<Object?>) '$p',
    };
    if (outcome == 'failed' || entry['purpose'] == 'rerun') {
      why.add('red on $node: ${suites.take(3).join(', ')}');
      continue;
    }
    // Ran nothing, or not to the end: its suites need another batch.
    if (outcome != 'ok') continue;
    if (!nodes.contains(node) || entry['exitCode'] != 0) {
      why.add('$node, exit ${entry['exitCode']}: does not count');
      continue;
    }
    final File events = File('${dir.path}/batch-${entry['batch']}.$node.jsonl');
    final Map<String, List<String>> bars = _batchBars(
      events,
      suites,
      skippedByHosted,
    );
    if (bars.isNotEmpty) {
      why.addAll(<String>{for (final List<String> w in bars.values) ...w});
      continue;
    }
    passed.addAll(suites);
    ran += events.readAsLinesSync().where(_ranTest).length;
  }
  if (passed.isEmpty && why.isEmpty) why.add('nothing ran');
  return (passed: passed, ran: ran, why: why);
}

bool _ranTest(String line) {
  if (!line.startsWith('{')) return false;
  try {
    return switch (jsonDecode(line)) {
      {'type': 'testDone', 'hidden': false, 'skipped': false} => true,
      _ => false,
    };
  } on FormatException {
    return false;
  }
}

/// Why the [output] of a `dist_test --analyze` that ended with [exitCode] on
/// [node] does not show the code to be clean; null when it does, or when
/// [node] is no cloud machine. A red there, one ended for its memory and a log
/// without the analyzer's own summary are all the same: it runs again
/// elsewhere.
String? cloudAnalyzeUnproven(String node, int exitCode, String output) {
  if (SchedCloudProvider.ofNode(node) == null) return null;
  if (exitCode != 0) return 'exit $exitCode';
  return RegExp(r'^No issues found!', multiLine: true).hasMatch(output)
      ? null
      : 'no summary of the analyzer';
}

/// What keeps each of the [suites] of one batch from counting. [red]: the
/// batch failed, so its log ends without success; its suites are judged one
/// by one all the same.
Map<String, List<String>> _batchBars(
  File events,
  Set<String> suites,
  Map<String, Set<String>>? skippedByHosted, {
  bool red = false,
}) {
  final Map<String, List<String>> why = <String, List<String>>{};
  void bar(String? suite, String text) {
    // Whose it is is not known: everyone's.
    for (final String s in suite == null ? suites : <String>{suite}) {
      why.putIfAbsent(s, () => <String>[]).add(text);
    }
  }

  if (!events.existsSync()) {
    bar(null, 'no event log ${events.path}');
    return why;
  }
  final Map<int, String?> suiteOf = <int, String?>{};
  final Map<int, ({String? suite, String name})> open =
      <int, ({String? suite, String name})>{};
  final Set<String> seen = <String>{};
  bool ended = false;
  void close() {
    if (!ended) {
      bar(null, 'the event log of ${suites.length} suites is cut off');
    }
    for (final ({String? suite, String name}) t in open.values) {
      bar(t.suite, '${t.suite}: "${t.name}" never ended');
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
        if (t == null || suite == null) {
          // Its start is not in the log (it can be glued to what a test
          // printed): whose it is is not known.
          bar(null, 'a test ended that never began');
          continue;
        }
        seen.add(suite);
        final Map<Object?, Object?> done = event;
        if (done['result'] != 'success') {
          bar(suite, '$suite: "${t.name}" ended as ${done['result']}');
        } else if (done['skipped'] == true &&
            done['hidden'] != true &&
            skippedByHosted?[suite]?.contains(t.name) != true) {
          bar(suite, '$suite: "${t.name}" was skipped');
        }
      case {'type': 'done', 'success': final Object? success}:
        ended = success == true || (red && success == false);
    }
  }
  close();
  for (final String s in suites) {
    if (!seen.contains(s)) bar(s, '$s: not in the event log');
  }
  return why;
}
