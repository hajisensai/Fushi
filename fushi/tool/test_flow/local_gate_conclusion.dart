// What a merge-gate run record concludes, without the judging code that
// wrote it (2026-12-15).
//
// The record format's identity -- its version, the gate code that wrote it
// ([gateCodeHash]), the items a whole run reports ([kLocalGateItems]) -- and
// the one question asked of a record from outside the gate: is it a whole
// run's conclusion about `gate` ([readGateConclusion]). The gate itself
// (tool/local_gate.dart) and its re-use (local_gate_reuse.dart, which exports
// this file) write and read the full records; the scheduler daemon's
// automatic gate claims (sched/sched_auto_gate.dart) only ask this.
//
// A leaf on purpose: dart:io, dart:convert and crypto only. Everything the
// daemon imports is its code (sched_launch.dart schedSourceFiles: bundled,
// hashed into the generation, run with <state>/sched as its cwd). Reaching
// local_gate_reuse.dart from the daemon pulled the gate's judging
// (local_gate_baseline.dart, ../../../tool/bug.dart, suite_timings.dart,
// local_gate_reads.dart) into it -- cwd-relative lookups the daemon must not
// have (sched_daemon_cwd_guard_test, 2026-12-15 review of #5208).
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// Bump when the record format changes: older records then answer nothing.
/// A change to what an item checks or how a result is judged needs no bump:
/// every record carries [gateCodeHash] of the gate that wrote it, and only
/// records of the same gate code answer (local_gate_reuse.dart
/// readGateRecords, [readGateConclusion]).
const int kLocalGateRecordVersion = 3;

/// Every item of the gate (tool/local_gate.dart), in the order they report.
/// The ruleset requires all of them; a record holding all of them is a whole
/// run ([isWholeGateRun]), one holding fewer is an `--only` run's.
const List<String> kLocalGateItems = <String>[
  'format',
  'browser-extension',
  'analyze',
  'tests',
  'packages',
];

/// A record whose items are [items] is a whole run: every gate item has a
/// result. An `--only` run adds to the record of its commit but concludes
/// nothing about `gate`.
bool isWholeGateRun(Iterable<String> items) {
  final Set<String> have = items.toSet();
  return kLocalGateItems.every(have.contains);
}

final RegExp _relativeDirective = RegExp(
  r'''^\s*(?:import|export|part)\s+['"]([^'":]+\.dart)['"]'''
  r'''|^\s*if\s*\([^)]*\)\s*['"]([^'":]+\.dart)['"]''',
  multiLine: true,
);

/// The hash of the gate's own code: [entry] (the running tool/local_gate.dart)
/// and every Dart file it reaches through relative imports / exports /
/// parts -- the judging (test_flow/local_gate_baseline.dart,
/// local_gate_reuse.dart), the selection it trusts (tests_for_changes.dart)
/// and the suite enumeration (sched/sched_dist_job.dart and what that
/// reaches). It is where the gate runs from, which need not be the gated
/// commit, so no tree key covers it; a result judged by other gate code is
/// not re-used. By content only, so the same code in another checkout hashes
/// the same. Throws [StateError] when a reached file is missing.
String gateCodeHash(File entry) {
  final Set<String> seen = <String>{};
  final List<String> digests = <String>[];
  final List<Uri> queue = <Uri>[entry.absolute.uri];
  while (queue.isNotEmpty) {
    final Uri u = queue.removeLast();
    final String path = u.toFilePath();
    if (!seen.add(path)) continue;
    final File f = File(path);
    if (!f.existsSync()) {
      throw StateError('gate code: $path is imported but missing');
    }
    final String text = f.readAsStringSync();
    digests.add(sha256.convert(utf8.encode(text)).toString());
    for (final RegExpMatch m in _relativeDirective.allMatches(text)) {
      queue.add(u.resolve(m.group(1) ?? m.group(2)!));
    }
  }
  digests.sort();
  return sha256.convert(utf8.encode(digests.join('\n'))).toString();
}

/// Whether the record of [sha] in [dir] (`<sha>.json`, written by
/// local_gate_reuse.dart writeGateRecord) is a conclusion of the gate whose
/// code is [gateCode]: this record version, that very gate code, its own
/// commit, and a whole run ([isWholeGateRun]). False otherwise -- no record,
/// an unreadable or other-version one, an `--only` run's, or one judged by
/// other gate code (which the gate itself would not re-use either).
bool readGateConclusion(Directory dir, String sha, {required String gateCode}) {
  final File f = File('${dir.path}/$sha.json');
  try {
    if (!f.existsSync()) return false;
    final Object? j = jsonDecode(f.readAsStringSync());
    if (j is! Map<String, Object?> ||
        j['v'] != kLocalGateRecordVersion ||
        j['gateCode'] != gateCode ||
        j['sha'] != sha) {
      return false;
    }
    final Object? items = j['items'];
    return items is Map<String, Object?> &&
        isWholeGateRun(<String>[
          for (final MapEntry<String, Object?> e in items.entries)
            if (e.value is Map<String, Object?>) e.key,
        ]);
  } on FileSystemException {
    return false;
  } on FormatException {
    // Cut short or not JSON: concludes nothing, as in readGateRecords.
    return false;
  }
}
