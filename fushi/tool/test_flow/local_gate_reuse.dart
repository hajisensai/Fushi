// Re-using the merge gate's results across commits (tool/local_gate.dart,
// 2026-12-08).
//
// Why: a gate run is hours (#5013: 356 minutes), and a new head ran every item
// from scratch even when it only added a line to a BUG file -- #5017 did not
// commit its notes for that. A result is now remembered with what it depended
// on, and a new head whose inputs are the same answers from it.
//
// Two ways, by what the existing tools can prove about an item's inputs:
//
//  - format / analyze: one key per item, the hash of the git tree entries
//    (path + blob id) the item reads ([gateItemReads]) plus the toolchain. A
//    green result with the same key is the result.
//      format             every tracked *.dart, pubspec.yaml and
//                         analysis_options*.yaml (language version, page
//                         width) and tool/dart_format.sh;
//      analyze            everything but [isGateDocsPath] -- outside every
//                         analyzed package, and no pubspec / import reaches
//                         them (pinned by the same test). The analyzer also
//                         reads asset files (asset_does_not_exist), which is
//                         why a *.md inside a package is NOT left out.
//  - browser-extension: by what its run was SEEN to read
//    (local_gate_reads.dart: every node process runs with a recorder
//    preloaded). The record keeps the observed paths; a head re-uses the
//    result when those paths have the same state in its own tree
//    ([reusableByReads]). No hand-kept list of inputs: a suite that starts
//    reading another file is keyed on it from its first run.
//  - tests / packages: per suite. Their selection already decides which
//    tests a change can affect -- the same trust the gate puts in it for the
//    whole change -- but its Dart side (pre_push_check's import matching) is
//    direct imports only, so from a remembered commit P to the head H a suite
//    is re-used only when every file P..H changed is a [isGateDocsPath] file
//    (docs / .github / .claude / root *.md): for those the path-literal and
//    declared-scope index of tool/tests_for_changes.dart is the repository's
//    own record of which tests read them, and exactly those are run again. A
//    change to anything else runs the item in full.
//
// What is re-used: a suite that passed (or no node here can run, left to CI)
// at P, from any recorded run; a pre-existing red only when P has the same
// merge base (it was compared with that merge base). A new red is never
// re-used. What runs is the item's whole set at the head less the re-used
// ([planGateSuites]) -- never the record's list, which holds only suites
// that got a fair run. Only records of the same gate code answer
// ([gateCodeHash]). Records live in
// <git common dir>/fushi-local-gate/records/.
//
// Pure apart from the record files; unit-tested in
// test/tools/local_gate_reuse_test.dart.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'local_gate_baseline.dart';
import 'local_gate_reads.dart';

/// Bump when the record format changes: older records then answer nothing.
/// A change to what an item checks or how a result is judged needs no bump:
/// every record carries [gateCodeHash] of the gate that wrote it, and only
/// records of the same gate code answer ([readGateRecords]).
const int kLocalGateRecordVersion = 3;

final RegExp _relativeDirective = RegExp(
  r'''^\s*(?:import|export|part)\s+['"]([^'":]+\.dart)['"]'''
  r'''|^\s*if\s*\([^)]*\)\s*['"]([^'":]+\.dart)['"]''',
  multiLine: true,
);

/// The hash of the gate's own code: [entry] (the running tool/local_gate.dart)
/// and every Dart file it reaches through relative imports / exports /
/// parts -- the judging (test_flow/local_gate_baseline.dart, this file), the
/// selection it trusts (tests_for_changes.dart) and the suite enumeration
/// (sched/sched_dist_job.dart and what that reaches). It is where the gate
/// runs from, which need not be the gated commit, so no tree key covers it;
/// a result judged by other gate code is not re-used. By content only, so the
/// same code in another checkout hashes the same.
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

/// Every item of the gate (tool/local_gate.dart), in the order they report.
/// The ruleset requires all of them; a record holding all of them is a whole
/// run ([GateRecord.whole]), one holding fewer is an `--only` run's.
const List<String> kLocalGateItems = <String>[
  'format',
  'browser-extension',
  'analyze',
  'tests',
  'packages',
];

/// How many records are kept (the oldest are deleted beyond it).
const int kLocalGateRecordsKept = 200;

/// Files outside every analyzed package and never compiled: documentation,
/// workflows and agent configuration, and the markdown at the repository
/// root. Not an input of format / analyze; for tests / packages the
/// per-suite re-use applies only to changes made of these.
bool isGateDocsPath(String path) =>
    path.startsWith('docs/') ||
    path.startsWith('.github/') ||
    path.startsWith('.claude/') ||
    (!path.contains('/') && path.toLowerCase().endsWith('.md'));

/// Whether [item] reads the repository file [path].
bool gateItemReads(String item, String path) {
  switch (item) {
    case 'format':
      final String name = path.split('/').last;
      return path.endsWith('.dart') ||
          name == 'pubspec.yaml' ||
          (name.startsWith('analysis_options') && name.endsWith('.yaml')) ||
          path == 'tool/dart_format.sh';
    case 'analyze':
      return !isGateDocsPath(path);
  }
  throw ArgumentError.value(item, 'item', 'not a keyed gate item');
}

/// The items re-used by a key over a fixed set of inputs ([gateItemReads]).
/// The observed ones ([kGateObservedItems]) are keyed by what their run read.
const List<String> kGateKeyedItems = <String>['format', 'analyze'];

/// The key of [item] on a commit whose `git ls-tree -r --full-tree` is
/// [lsTree] (`<mode> <type> <oid>\t<path>` lines), run with [toolchain]
/// (the Dart / node versions it runs with).
String gateItemKey({
  required String item,
  required String lsTree,
  required String toolchain,
}) {
  final List<String> read = <String>[
    for (final String line in const LineSplitter().convert(lsTree))
      if (line.contains('\t') && gateItemReads(item, line.split('\t').last))
        line,
  ]..sort();
  return sha256
      .convert(
        utf8.encode(
          jsonEncode(<String, Object>{
            'v': kLocalGateRecordVersion,
            'item': item,
            'toolchain': toolchain,
            'tree': read,
          }),
        ),
      )
      .toString();
}

/// A suite's status in a record.
const String kSuitePass = 'pass';
const String kSuiteLeftToCi = 'leftToCi';
const String kSuitePreexisting = 'preexisting';
const String kSuiteRed = 'red';

/// One item's result in a record.
class GateItemRecord {
  const GateItemRecord({
    required this.ok,
    required this.summary,
    this.key,
    this.suites = const <String, String>{},
    this.reds = const <GateRed>[],
    this.packages = const <String, GateItemRecord>{},
    this.reads,
  });

  factory GateItemRecord.fromJson(Map<String, Object?> j) => GateItemRecord(
    ok: j['ok'] == true,
    summary: '${j['summary']}',
    key: j['key'] as String?,
    suites: <String, String>{
      for (final MapEntry<String, Object?> e
          in ((j['suites'] as Map<String, Object?>?) ??
                  const <String, Object?>{})
              .entries)
        e.key: '${e.value}',
    },
    reds: <GateRed>[
      for (final Object? r in (j['reds'] as List<Object?>? ?? <Object?>[]))
        if (r is Map<String, Object?>) GateRed.fromJson(r),
    ],
    packages: <String, GateItemRecord>{
      for (final MapEntry<String, Object?> e
          in ((j['packages'] as Map<String, Object?>?) ??
                  const <String, Object?>{})
              .entries)
        if (e.value is Map<String, Object?>)
          e.key: GateItemRecord.fromJson(e.value! as Map<String, Object?>),
    },
    reads: j['reads'] is Map<String, Object?>
        ? GateReads.fromJson(j['reads']! as Map<String, Object?>)
        : null,
  );

  final bool ok;
  final String summary;

  /// [gateItemKey] (keyed items), [gateObservedKey] (observed items).
  final String? key;

  /// Observed items: what the run read ([collectGateReads]); null when it
  /// could not be observed in full, and then [key] is null too.
  final GateReads? reads;

  /// Suite -> [kSuitePass] / [kSuiteLeftToCi] / [kSuitePreexisting] /
  /// [kSuiteRed] (tests, and each package of packages).
  final Map<String, String> suites;

  /// Every red of the head, new and pre-existing.
  final List<GateRed> reds;

  /// packages: one record per package.
  final Map<String, GateItemRecord> packages;

  Map<String, Object?> toJson() => <String, Object?>{
    'ok': ok,
    'summary': summary,
    if (key != null) 'key': key,
    if (suites.isNotEmpty) 'suites': suites,
    if (reds.isNotEmpty)
      'reds': <Object?>[for (final GateRed r in reds) r.toJson()],
    if (packages.isNotEmpty)
      'packages': <String, Object?>{
        for (final MapEntry<String, GateItemRecord> e in packages.entries)
          e.key: e.value.toJson(),
      },
    if (reads != null) 'reads': reads!.toJson(),
  };
}

/// One gate run on one commit.
class GateRecord {
  const GateRecord({
    required this.sha,
    required this.mergeBase,
    required this.at,
    required this.items,
    required this.gateCode,
  });

  factory GateRecord.fromJson(Map<String, Object?> j) => GateRecord(
    sha: '${j['sha']}',
    mergeBase: '${j['mergeBase']}',
    at: DateTime.tryParse('${j['at']}') ?? DateTime(1970),
    gateCode: '${j['gateCode']}',
    items: <String, GateItemRecord>{
      for (final MapEntry<String, Object?> e
          in ((j['items'] as Map<String, Object?>?) ??
                  const <String, Object?>{})
              .entries)
        if (e.value is Map<String, Object?>)
          e.key: GateItemRecord.fromJson(e.value! as Map<String, Object?>),
    },
  );

  final String sha;
  final String mergeBase;
  final DateTime at;
  final Map<String, GateItemRecord> items;

  /// [gateCodeHash] of the gate that wrote it.
  final String gateCode;

  /// Every gate item has a result: a whole run, not an `--only` one (which
  /// adds to the record of its commit but concludes nothing about `gate`).
  bool get whole => kLocalGateItems.every(items.containsKey);

  Map<String, Object?> toJson() => <String, Object?>{
    'v': kLocalGateRecordVersion,
    'gateCode': gateCode,
    'sha': sha,
    'mergeBase': mergeBase,
    'at': at.toUtc().toIso8601String(),
    'items': <String, Object?>{
      for (final MapEntry<String, GateItemRecord> e in items.entries)
        e.key: e.value.toJson(),
    },
  };
}

/// The records in [dir] written by the gate code [gateCode], newest first
/// (unreadable / other-version / other-gate-code files skipped).
List<GateRecord> readGateRecords(Directory dir, {required String gateCode}) {
  if (!dir.existsSync()) return const <GateRecord>[];
  final List<GateRecord> out = <GateRecord>[];
  for (final File f in dir.listSync().whereType<File>()) {
    if (!f.path.endsWith('.json')) continue;
    try {
      final Object? j = jsonDecode(f.readAsStringSync());
      if (j is Map<String, Object?> &&
          j['v'] == kLocalGateRecordVersion &&
          j['gateCode'] == gateCode) {
        out.add(GateRecord.fromJson(j));
      }
    } on Object {
      continue;
    }
  }
  out.sort((GateRecord a, GateRecord b) => b.at.compareTo(a.at));
  return out;
}

/// The record of [sha] in [dir] when it is a conclusion of the gate whose
/// code is [gateCode]: a whole run ([GateRecord.whole]) judged by that very
/// code. Null otherwise -- no record, an unreadable or other-version one, an
/// `--only` run's, or one judged by other gate code (which the gate itself
/// would not re-use either, [readGateRecords]).
GateRecord? readGateConclusion(
  Directory dir,
  String sha, {
  required String gateCode,
}) {
  final File f = File('${dir.path}/$sha.json');
  try {
    if (!f.existsSync()) return null;
    final Object? j = jsonDecode(f.readAsStringSync());
    if (j is! Map<String, Object?> ||
        j['v'] != kLocalGateRecordVersion ||
        j['gateCode'] != gateCode) {
      return null;
    }
    final GateRecord r = GateRecord.fromJson(j);
    return r.sha == sha && r.whole ? r : null;
  } on Object {
    // Unreadable or malformed: concludes nothing, as in [readGateRecords].
    return null;
  }
}

/// Writes [record] into [dir] (one file per commit, replaced by a later run
/// of the same commit) and keeps the newest [kLocalGateRecordsKept].
void writeGateRecord(Directory dir, GateRecord record) {
  dir.createSync(recursive: true);
  final File tmp = File('${dir.path}/${record.sha}.json.tmp')
    ..writeAsStringSync(
      const JsonEncoder.withIndent(' ').convert(record.toJson()),
    );
  tmp.renameSync('${dir.path}/${record.sha}.json');
  final List<File> files =
      dir
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('.json'))
          .toList()
        ..sort(
          (File a, File b) =>
              b.lastModifiedSync().compareTo(a.lastModifiedSync()),
        );
  for (final File f in files.skip(kLocalGateRecordsKept)) {
    f.deleteSync();
  }
}

/// The newest record whose [item] was green with [key], or null.
GateRecord? reusableByKey(
  List<GateRecord> records,
  String item,
  String key, {
  required String mergeBase,
}) {
  for (final GateRecord r in records) {
    final GateItemRecord? i = r.items[item];
    if (i == null || !i.ok || i.key != key) continue;
    // Its pre-existing reds were compared with its own merge base.
    if (i.reds.isNotEmpty && r.mergeBase != mergeBase) continue;
    return r;
  }
  return null;
}

/// The newest record whose observed [item] was green and read nothing that
/// differs in [tree] (the head's): [gateObservedKey] of its own reads over
/// the head's tree equals the key it recorded. A record without reads (not
/// observed in full, or written before reads were observed) answers nothing.
GateRecord? reusableByReads(
  List<GateRecord> records,
  String item, {
  required GateTree tree,
  required String toolchain,
  required String mergeBase,
}) {
  for (final GateRecord r in records) {
    final GateItemRecord? i = r.items[item];
    final GateReads? reads = i?.reads;
    if (i == null || !i.ok || i.key == null || reads == null) continue;
    if (i.reds.isNotEmpty && r.mergeBase != mergeBase) continue;
    final String head = gateObservedKey(
      item: item,
      tree: tree,
      toolchain: toolchain,
      reads: reads,
      version: kLocalGateRecordVersion,
    );
    if (head == i.key) return r;
  }
  return null;
}

/// The suites of a tests / packages run that still have to run: [all] --
/// every suite the item covers at the head (the tests selection; every
/// `test/**_test.dart` of a package, as dist_test --package enumerates them)
/// -- less those [reused] answers. Derived from [all], never from a record:
/// a record lists only the suites that got a fair run, so one that did not
/// (an infrastructure failure, handed back unplaced, a batch that crashed
/// before batches.jsonl had it) is in no record and still has to run.
List<String> gateSuitesToRun(
  Iterable<String> all,
  Map<String, String> reused,
) => <String>[
  for (final String s in all)
    if (!reused.containsKey(s)) s,
];

/// The suite map a run records: [reused] plus every suite of [head] that got
/// a fair run ([kSuitePass] / [kSuiteRed]; the verdict later turns a red into
/// [kSuitePreexisting]) or is left to CI. A suite without a fair run
/// ([GateDistRun.noFairRun], [GateDistRun.unplaceable], or absent from
/// batches.jsonl altogether) gets no entry: nothing about it is known.
Map<String, String> gateSuiteStatuses(
  GateDistRun head,
  Map<String, String> reused,
) => <String, String>{
  ...reused,
  for (final GateSuiteRun s in head.suites.values)
    s.suite: s.ok ? kSuitePass : kSuiteRed,
  for (final String s in head.leftToCi) s: kSuiteLeftToCi,
};

/// What a tests / packages run does with [all] (see [gateSuitesToRun]) given
/// the suite map [prior] of a record (null: none usable): the suites that
/// answer from it, and the rest, which run. The arguments past [all] are
/// [reusableSuites]'.
({Map<String, String> reused, List<String> run}) planGateSuites({
  required List<String> all,
  required Map<String, String>? prior,
  required String priorMergeBase,
  required String mergeBase,
  required List<String> changedSince,
  required Set<String> affected,
}) {
  final Map<String, String> reused = prior == null
      ? const <String, String>{}
      : reusableSuites(
          selected: all,
          prior: prior,
          priorMergeBase: priorMergeBase,
          mergeBase: mergeBase,
          changedSince: changedSince,
          affected: affected,
        );
  return (reused: reused, run: gateSuitesToRun(all, reused));
}

/// The suites of [selected] that can answer from [prior] (a record's suite
/// map, its merge base [priorMergeBase]) at a head whose merge base is
/// [mergeBase], given that the files changed from that record's commit to
/// the head select [affected] (tests_for_changes over the docs-only change)
/// -- or nothing when [changedSince] is not docs-only.
Map<String, String> reusableSuites({
  required Iterable<String> selected,
  required Map<String, String> prior,
  required String priorMergeBase,
  required String mergeBase,
  required List<String> changedSince,
  required Set<String> affected,
}) {
  if (!changedSince.every(isGateDocsPath)) return const <String, String>{};
  return <String, String>{
    for (final String s in selected)
      if (!affected.contains(s) &&
          switch (prior[s]) {
            kSuitePass || kSuiteLeftToCi => true,
            kSuitePreexisting => priorMergeBase == mergeBase,
            _ => false,
          })
        s: prior[s]!,
  };
}
