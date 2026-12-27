// The reds the merge gate put down to their machine (dist_node_fault.dart
// judgeNodeRed), on record: for naming a test that needs excusing again and
// again, and for the scheduler to keep suites off a machine that gets them
// wrong (sched/sched_node_wary.dart). Of its own file, since the scheduler
// daemon is built from what it imports.
import 'dart:convert';
import 'dart:io';

import 'bounded_log.dart';

/// The ledger's name under the machine's heavy state directory.
const String kDistNodeFaultsFile = 'node_faults.jsonl';

/// One red called its machine's own trouble.
class DistNodeFault {
  const DistNodeFault({
    required this.atUs,
    required this.commit,
    required this.suite,
    required this.node,
    required this.kind,
    required this.error,
    required this.greenOn,
    required this.spawns,
  });

  final int atUs;
  final String commit;

  /// As [distFaultSuite] names it.
  final String suite;
  final String node;
  final String kind;
  final String error;
  final List<String> greenOn;

  /// The suite starts processes (sched/sched_model.dart SchedUnit.spawns).
  final bool spawns;

  Map<String, Object?> toJson() => <String, Object?>{
    'atUs': atUs,
    'commit': commit,
    'suite': suite,
    'node': node,
    'kind': kind,
    'error': error,
    'greenOn': greenOn,
    if (spawns) 'spawns': true,
  };

  static DistNodeFault? fromJson(Object? j) => switch (j) {
    {
      'atUs': final int atUs,
      'commit': final String commit,
      'suite': final String suite,
      'node': final String node,
    } =>
      DistNodeFault(
        atUs: atUs,
        commit: commit,
        suite: suite,
        node: node,
        kind: '${j['kind']}',
        error: '${j['error'] ?? ''}',
        greenOn: <String>[
          if (j['greenOn'] case final List<Object?> on)
            for (final Object? n in on) '$n',
        ],
        spawns: j['spawns'] == true,
      ),
    _ => null,
  };
}

/// [path] of [package] (`fushi`, `packages/<name>`) as the ledger names it.
String distFaultSuite(String package, String path) =>
    package == 'fushi' ? path : '$package/$path';

void appendNodeFaults(File ledger, Iterable<DistNodeFault> faults) {
  final String text = <String>[
    for (final DistNodeFault f in faults) '${jsonEncode(f.toJson())}\n',
  ].join();
  if (text.isEmpty) return;
  ledger.parent.createSync(recursive: true);
  appendBoundedLog(ledger, text);
}

/// The faults of [ledger] at or after [sinceUs]; a line that cannot be read is
/// skipped, a missing ledger is none.
List<DistNodeFault> readNodeFaults(File ledger, {required int sinceUs}) {
  final List<String> lines;
  try {
    lines = const LineSplitter().convert(
      utf8.decode(ledger.readAsBytesSync(), allowMalformed: true),
    );
  } on FileSystemException {
    return const <DistNodeFault>[];
  }
  return <DistNodeFault>[
    for (final String line in lines)
      if (_faultOf(line) case final DistNodeFault f when f.atUs >= sinceUs) f,
  ];
}

DistNodeFault? _faultOf(String line) {
  try {
    return DistNodeFault.fromJson(jsonDecode(line));
  } on FormatException {
    return null;
  }
}

/// How far back a test's faults count as repeated.
const Duration kDistFaultRepeatWindow = Duration(days: 14);

/// The commits a suite has to have been excused at to be named when it was
/// one machine every time. On a second machine it is named at once.
const int kDistFaultRepeats = 3;

/// What [faults] say of tests that need excusing again and again, one line per
/// suite, worst first: wrong on several machines, it is the test that is
/// unstable; on one only, the machine.
List<String> distRepeatedFaults(Iterable<DistNodeFault> faults) {
  final Map<String, List<DistNodeFault>> bySuite =
      <String, List<DistNodeFault>>{};
  for (final DistNodeFault f in faults) {
    (bySuite[f.suite] ??= <DistNodeFault>[]).add(f);
  }
  final List<({int commits, String line})> out = <({int commits, String line})>[
    for (final MapEntry<String, List<DistNodeFault>> e in bySuite.entries)
      if (<String>{for (final DistNodeFault f in e.value) f.node}.toList()
          case final List<String> nodes)
        if (<String>{for (final DistNodeFault f in e.value) f.commit}.length
            case final int commits
            when nodes.length > 1 || commits >= kDistFaultRepeats)
          (
            commits: commits,
            line:
                '${e.key}: excused at $commits commit(s) in '
                '${kDistFaultRepeatWindow.inDays} days, on ${nodes.join(', ')} '
                '(last: ${e.value.last.error})'
                '${nodes.length > 1 ? ' -- unstable: register a BUG and fix the test' : ' -- that machine cannot run it as written: fix the test or say what it needs'}',
          ),
  ]..sort((a, b) => b.commits.compareTo(a.commits));
  return <String>[for (final e in out) e.line];
}
