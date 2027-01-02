/// Green test suites remembered one by one (2026-12-31).
///
/// heavy_result_cache.dart answers a whole command from an earlier run of it on
/// the same tree; one edited line and every suite of the command ran again. Of
/// 171 test runs on one machine, 12712 suite runs in all, only 2401 were of
/// different files. Here each suite's green is filed under what that suite
/// depends on (suite_inputs.dart): the suites of a run whose inputs are what
/// they were when they last passed are not run again, the others are.
///
/// Only a suite that ran at least one test to a pass, in a batch that came to a
/// verdict, with its whole record of what it looked at, and that was red
/// nowhere in its run, is remembered; and only when none of its inputs changed
/// while it ran. A run that selects tests by name or tag, collects coverage,
/// writes goldens or runs with a project variable set is neither answered nor
/// remembered here.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'dist_plan.dart' show DistUnit, distTestFilterActive;
import 'dist_results.dart' show DistBatchResult;
import 'flutter_test_failure_filter.dart' show FlutterSuiteCount;
import 'heavy_result_cache.dart'
    show formatHeavyChangedFiles, heavyResultKeyEnvironment;
import 'suite_inputs.dart';
import 'suite_reads.dart';
import 'suite_timings.dart' show matchKnownSuite;

/// Directory under the heavy state directory holding the remembered suites.
const String kSuiteResultDir = 'suite-results';

/// How long a suite's green answers for its inputs. Shorter than a whole run's
/// ([kHeavyResultTtl]): that one ends with the next edit, this one lives on
/// through them, and what no key can hold (the clock a test compares a date
/// with, the machine) goes on changing meanwhile.
const Duration kSuiteResultTtl = Duration(days: 7);

/// What the directory is kept to: past it the least recently used go, down to
/// three quarters.
const int kSuiteResultMaxBytes = 256 * 1024 * 1024;
const int kSuiteResultMaxFiles = 40000;

/// One suite's remembered green.
class SuiteGreen {
  const SuiteGreen({
    required this.at,
    required this.suite,
    required this.tests,
    required this.skipped,
    required this.ms,
    required this.node,
    required this.observation,
  });

  final DateTime at;

  /// `<package>/<path in it>`.
  final String suite;

  /// Tests that completed, [skipped] of them without running, as the run
  /// counted them.
  final int tests;
  final int skipped;
  final int ms;
  final String node;
  final SuiteObservation observation;

  Map<String, Object?> toJson() => <String, Object?>{
    'at': at.toUtc().toIso8601String(),
    'suite': suite,
    'tests': tests,
    'skipped': skipped,
    'ms': ms,
    'node': node,
    'digest': observation.digest,
    'questions': observation.questions,
  };

  static SuiteGreen? fromJson(Object? j) => switch (j) {
    {
      'at': final String at,
      'suite': final String suite,
      'tests': final int tests,
      'skipped': final int skipped,
      'ms': final int ms,
      'node': final String node,
      'digest': final String digest,
      'questions': final List<Object?> questions,
    }
        when DateTime.tryParse(at) != null &&
            questions.every((Object? q) => q is String) =>
      SuiteGreen(
        at: DateTime.parse(at),
        suite: suite,
        tests: tests,
        skipped: skipped,
        ms: ms,
        node: node,
        observation: SuiteObservation(questions.cast<String>(), digest),
      ),
    _ => null,
  };
}

/// The files: `<key>.<digest>`, one per green, written whole and renamed into
/// place, never changed. Two runs that write at once write different files, or
/// the same green twice; a reader sees a whole one or none.
class SuiteResultStore {
  SuiteResultStore(this.dir);

  final Directory dir;

  /// Key -> its files, read once.
  late final Map<String, List<File>> _files = () {
    final Map<String, List<File>> out = <String, List<File>>{};
    try {
      for (final FileSystemEntity e in dir.listSync()) {
        if (e is! File || e.path.endsWith('.tmp')) continue;
        final String name = e.path.replaceAll(r'\', '/').split('/').last;
        final int dot = name.indexOf('.');
        if (dot > 0) (out[name.substring(0, dot)] ??= <File>[]).add(e);
      }
    } on FileSystemException {
      // None yet.
    }
    return out;
  }();

  /// A green under [key] that holds on the tree of [inputs]; null when there
  /// is none.
  SuiteGreen? find(String key, SuiteInputs inputs, {required DateTime now}) {
    for (final File f in _files[key] ?? const <File>[]) {
      try {
        final SuiteGreen? g = SuiteGreen.fromJson(
          jsonDecode(utf8.decode(gzip.decode(f.readAsBytesSync()))),
        );
        if (g == null ||
            now.difference(g.at) > kSuiteResultTtl ||
            !inputs.holds(g.observation)) {
          continue;
        }
        try {
          // Used: the last to go when there is no more room.
          f.setLastModifiedSync(now);
        } on FileSystemException {
          // Swept by another run meanwhile; it was read whole.
        }
        return g;
      } on Object {
        // Not one of ours, or going away.
      }
    }
    return null;
  }

  void put(String key, SuiteGreen green) {
    dir.createSync(recursive: true);
    final String name = '$key.${green.observation.digest.substring(0, 16)}';
    final File tmp = File('${dir.path}/$name.$pid.tmp')
      ..writeAsBytesSync(gzip.encode(utf8.encode(jsonEncode(green.toJson()))));
    tmp.renameSync('${dir.path}/$name');
  }

  /// Keeps the directory within its bounds.
  void sweep({
    required DateTime now,
    int maxBytes = kSuiteResultMaxBytes,
    int maxFiles = kSuiteResultMaxFiles,
  }) {
    final List<({File file, FileStat stat})> all =
        <({File file, FileStat stat})>[];
    void drop(File f) {
      try {
        f.deleteSync();
      } on FileSystemException {
        // Another run did.
      }
    }

    for (final FileSystemEntity e in dir.listSync()) {
      if (e is! File) continue;
      final FileStat s = e.statSync();
      if (s.type == FileSystemEntityType.notFound) continue;
      final Duration unused = now.difference(s.modified);
      if (unused > kSuiteResultTtl ||
          (e.path.endsWith('.tmp') && unused > const Duration(hours: 1))) {
        drop(e);
      } else {
        all.add((file: e, stat: s));
      }
    }
    int bytes = all.fold<int>(
      0,
      (int n, ({File file, FileStat stat}) e) => n + e.stat.size,
    );
    if (bytes <= maxBytes && all.length <= maxFiles) return;
    all.sort(
      (({File file, FileStat stat}) a, ({File file, FileStat stat}) b) =>
          a.stat.modified.compareTo(b.stat.modified),
    );
    int left = all.length;
    for (final ({File file, FileStat stat}) e in all) {
      if (bytes <= maxBytes * 3 ~/ 4 && left <= maxFiles * 3 ~/ 4) break;
      drop(e.file);
      bytes -= e.stat.size;
      left--;
    }
  }
}

/// A suite that passed in the run, and what it looked at.
typedef SuitePassed = ({
  int tests,
  int skipped,
  int ms,
  String node,
  SuiteReads reads,
});

/// Whether a run with these options is one whose suites can be answered for
/// one by one: it runs every test of each.
bool suiteResultsApply(List<String> flutterArgs) =>
    !distTestFilterActive(flutterArgs);

/// What one test run asks of the remembered suites, and gives them.
/// What a [SuiteMemory] answered, for one in another process.
class SuiteRecall {
  const SuiteRecall({
    required this.greens,
    required this.keys,
    this.unkeyed = const <String, String>{},
    this.common,
    this.packages,
    this.tree,
  });

  /// By suite path.
  final Map<String, SuiteGreen> greens;

  /// The key of every suite that has one.
  final Map<String, String> keys;

  /// Why a suite had no key when recalled, by suite path.
  final Map<String, String> unkeyed;

  /// [SuiteInputs.common] when recalled, or null when it could not be keyed.
  final String? common;

  /// [SuiteInputs.workspacePackages] when recalled; null when not recorded.
  final Map<String, String>? packages;

  /// The git tree object when recalled.
  final String? tree;

  Map<String, Object?> toJson() => <String, Object?>{
    'greens': <String, Object?>{
      for (final MapEntry<String, SuiteGreen> g in greens.entries)
        g.key: g.value.toJson(),
    },
    'keys': keys,
    if (unkeyed.isNotEmpty) 'unkeyed': unkeyed,
    if (common != null) 'common': common,
    if (packages != null) 'packages': packages,
    if (tree != null) 'tree': tree,
  };

  static SuiteRecall fromJson(Map<String, Object?> j) => SuiteRecall(
    greens: <String, SuiteGreen>{
      for (final MapEntry<String, Object?> g
          in (j['greens']! as Map<String, Object?>).entries)
        g.key: ?SuiteGreen.fromJson(g.value),
    },
    keys: (j['keys']! as Map<String, Object?>).cast<String, String>(),
    unkeyed:
        ((j['unkeyed'] as Map<String, Object?>?) ?? const <String, Object?>{})
            .cast<String, String>(),
    common: j['common'] as String?,
    packages: (j['packages'] as Map<String, Object?>?)?.cast<String, String>(),
    tree: j['tree'] as String?,
  );
}

class SuiteMemory {
  SuiteMemory({
    required SuiteInputs this.inputs,
    required this.store,
    required this.package,
    required this.flutterArgs,
    this.environment = const <String, String>{},
    this.log,
  }) : tree = inputs.content.tree,
       _keys = null,
       _recallUnkeyed = const <String, String>{},
       _recallCommon = null,
       _recallPackages = null,
       _recallTree = null;

  /// Of [units], asked by another process that ended (heavy_aside.dart): the
  /// inputs are opened again once there is something to remember.
  SuiteMemory.recalled(
    SuiteRecall recall, {
    required List<DistUnit> units,
    required this.tree,
    required this.store,
    required this.package,
    required this.flutterArgs,
    this.environment = const <String, String>{},
    this.log,
  }) : inputs = null,
       _keys = recall.keys,
       _recallUnkeyed = recall.unkeyed,
       _recallCommon = recall.common,
       _recallPackages = recall.packages,
       _recallTree = recall.tree,
       _found = recall.greens {
    _take(units);
  }

  /// Of the tree the run started on; null: [SuiteMemory.recalled].
  final SuiteInputs? inputs;

  /// What the suites were filed under when they were asked for.
  final Map<String, String>? _keys;
  final Map<String, String> _recallUnkeyed;
  final String? _recallCommon;
  final Map<String, String>? _recallPackages;
  final String? _recallTree;

  /// The tree the run started on.
  final String tree;
  final SuiteResultStore store;

  /// `fushi` or `packages/<name>`.
  final String package;
  final List<String> flutterArgs;
  final Map<String, String> environment;
  final void Function(String line)? log;

  /// The suites asked for, by path.
  final Map<String, DistUnit> _units = <String, DistUnit>{};
  final Map<String, SuitePassed> _passed = <String, SuitePassed>{};
  final Set<String> _red = <String>{};
  Map<String, SuiteGreen>? _found;
  String? _dropped;
  bool _sawStaleBundle = false;

  /// Whether [remember] rejected at least one passing suite because the asset
  /// bundle manifests (`AssetManifest.bin` / `FontManifest.json`) disagreed
  /// with the current tree.
  bool get sawStaleBundle => _sawStaleBundle;

  /// Set when the run came to its verdict: one that was ended on the way is
  /// not remembered, not even in part.
  bool complete = false;

  /// The key of [unit]'s suite on the tree of [of]: all it depends on that is
  /// known without running it. Throws [SuiteUnkeyed].
  String keyOf(DistUnit unit, SuiteInputs of) => sha256
      .convert(
        utf8.encode(
          jsonEncode(<String, Object?>{
            // 4 (2027-01-02): verifies disk/captured AssetManifest.bin and
            // FontManifest.json against the planned bundle and includes
            // variants in `c:<pkg>`; v3 entries may come from a stale bundle.
            'v': 4,
            'suite': '$package/${unit.path}',
            'compiled': of.compiled(of.rootsOf(package, unit.path)),
            'common': of.common,
            // --timeout, --run-skipped, --dart-define, a seed ... ; how many
            // run at once is no part of it.
            'args': flutterArgs,
            // Where it may run: a green of any of these machines is one.
            'platforms': <String>[
              for (final Object p in unit.platforms ?? const <Object>{}) '$p',
            ]..sort(),
            'capabilities': <String>[
              for (final Object c in unit.capabilities) '$c',
            ]..sort(),
            'env': heavyResultKeyEnvironment(environment),
          }),
        ),
      )
      .toString()
      .substring(0, 40);

  /// The remembered greens of [units], by suite path; asked again, the same
  /// answer. A suite placed more than once (it runs on two platforms) is never
  /// answered for: one green is not both.
  Map<String, SuiteGreen> lookUp(List<DistUnit> units, {DateTime? now}) =>
      _found ??= _lookUp(units, now ?? DateTime.now());

  /// [lookUp] with the keys it asked by.
  SuiteRecall recall(List<DistUnit> units, {DateTime? now}) {
    final Map<String, SuiteGreen> greens = lookUp(units, now: now);
    final Map<String, String> keys = <String, String>{};
    final Map<String, String> unkeyed = <String, String>{};
    final SuiteInputs of = inputs!;
    for (final DistUnit u in _units.values) {
      try {
        keys[u.path] = keyOf(u, of);
      } on SuiteUnkeyed catch (uErr) {
        // It runs, and is not remembered.
        unkeyed[u.path] = '$uErr';
      }
    }
    String? common;
    try {
      common = of.common;
    } on SuiteUnkeyed {
      // Already captured per suite above.
    }
    return SuiteRecall(
      greens: greens,
      keys: keys,
      unkeyed: unkeyed,
      common: common,
      packages: of.workspacePackages,
      tree: of.content.tree,
    );
  }

  void _take(List<DistUnit> units) {
    final Set<String> twice = <String>{};
    for (final DistUnit u in units) {
      if (_units.containsKey(u.path)) twice.add(u.path);
      _units[u.path] = u;
    }
    twice.forEach(_units.remove);
  }

  Map<String, SuiteGreen> _lookUp(List<DistUnit> units, DateTime at) {
    _take(units);
    final SuiteInputs inputs = this.inputs!;
    final Map<String, SuiteGreen> found = <String, SuiteGreen>{};
    for (final DistUnit u in _units.values) {
      try {
        final SuiteGreen? g = store.find(keyOf(u, inputs), inputs, now: at);
        if (g != null) found[u.path] = g;
      } on SuiteUnkeyed {
        // It runs.
      }
    }
    return found;
  }

  /// Whether some suite of this run is answered for by an earlier one.
  bool get partly => _found?.isNotEmpty ?? false;

  /// Nothing of this run is remembered.
  void drop(String why) => _dropped = why;

  /// The suites [passed] of batch [r] passed; [reads] is what its processes
  /// recorded. A record that names no suite (`dart test` runs a batch in one
  /// process, a process nobody could place) is every suite's.
  void passedIn(
    DistBatchResult r,
    List<String> passed,
    List<SuiteReads> reads,
  ) {
    if (reads.isEmpty) return;
    final Set<String> files = r.files.toSet();
    final Map<String, FlutterSuiteCount> counts = <String, FlutterSuiteCount>{};
    for (final MapEntry<String, FlutterSuiteCount> e
        in r.summary.suites.entries) {
      final String? path = matchKnownSuite(e.key, files);
      if (path == null) continue;
      final FlutterSuiteCount? o = counts[path];
      counts[path] = o == null
          ? e.value
          : (
              completed: o.completed + e.value.completed,
              skipped: o.skipped + e.value.skipped,
              ms: o.ms + e.value.ms,
            );
    }
    final SuiteReads everyones = SuiteReads();
    final Map<String, SuiteReads> own = <String, SuiteReads>{};
    for (final SuiteReads one in reads) {
      if (one.suites.isEmpty) {
        everyones.addAll(one);
        continue;
      }
      for (final String at in one.suites) {
        final String? path = matchKnownSuite(at, files);
        if (path == null) {
          everyones.addAll(one);
        } else {
          (own[path] ??= SuiteReads()).addAll(one);
        }
      }
    }
    for (final String path in passed) {
      final FlutterSuiteCount? c = counts[path];
      final SuiteReads? mine = own[path] ?? (own.isEmpty ? SuiteReads() : null);
      // No record of its own beside others that have one: it was lost.
      if (c == null || mine == null) continue;
      _passed[path] = (
        tests: c.completed,
        skipped: c.skipped,
        ms: c.ms,
        node: r.worker,
        reads: mine..addAll(everyones),
      );
    }
  }

  /// [suite] was red somewhere in this run: whatever else it was, it is not
  /// remembered.
  void red(String suite) => _red.add(suite);

  /// Remembers what passed. [after]: the inputs as they are now, null when they
  /// are the ones the run started on; a suite with an input that changed in
  /// between is left out. [before]: those it started on, opened again, for a
  /// [SuiteMemory.recalled]. Never throws: a run's result does not depend on it.
  void remember({SuiteInputs? before, SuiteInputs? after, DateTime? now}) {
    _sawStaleBundle = false;
    if (!complete || _dropped != null) {
      if (_dropped case final String why when _passed.isNotEmpty) {
        log?.call('no green suite is remembered: $why');
      }
      return;
    }
    final SuiteInputs? inputs = this.inputs ?? before;
    if (inputs == null) {
      log?.call('no green suite is remembered: the tree it ran on is gone');
      return;
    }
    final DateTime at = now ?? DateTime.now();
    int kept = 0;
    // By reason, which and why.
    final Map<String, List<String>> not = <String, List<String>>{};
    for (final MapEntry<String, SuitePassed> e in _passed.entries) {
      final DistUnit? unit = _units[e.key];
      final SuitePassed p = e.value;
      if (unit == null || _red.contains(e.key) || p.tests - p.skipped < 1) {
        continue;
      }
      try {
        final String key = keyOf(unit, inputs);
        // What pub get and the like wrote since is no part of the tree.
        if (_keys case final Map<String, String> keys when keys[e.key] != key) {
          throw SuiteUnkeyed(
            'changed while it ran',
            _recallMismatch(unit, inputs),
          );
        }
        final SuiteObservation o = inputs.observe(p.reads);
        if (after != null && (keyOf(unit, after) != key || !after.holds(o))) {
          final String what = formatHeavyChangedFiles(
            inputs.changedBetween(
              after,
              package: package,
              suite: unit.path,
              observation: o,
            ),
          );
          throw SuiteUnkeyed(
            'changed while it ran',
            what.isEmpty ? 'inputs changed' : what,
          );
        }
        store.put(
          key,
          SuiteGreen(
            at: at,
            suite: '$package/${unit.path}',
            tests: p.tests,
            skipped: p.skipped,
            ms: p.ms,
            node: p.node,
            observation: o,
          ),
        );
        kept++;
      } on SuiteUnkeyed catch (u) {
        if (u.kind == kSuiteUnkeyedStaleBundle) _sawStaleBundle = true;
        (not[u.kind] ??= <String>[]).add(
          u.what.isEmpty ? unit.path : '${unit.path}: ${u.what}',
        );
      } on Object catch (x) {
        (not['error'] ??= <String>[]).add('${unit.path}: $x');
      }
    }
    if (kept == 0 && not.isEmpty) return;
    if (kept > 0) {
      try {
        store.sweep(now: at);
      } on FileSystemException {
        // The next run does.
      }
    }
    log?.call('remembered $kept green suite(s) one by one');
    for (final MapEntry<String, List<String>> n in not.entries) {
      log?.call(
        'not remembered, ${n.key}: ${n.value.length} suite(s) '
        '(${n.value.take(3).join('; ')}${n.value.length > 3 ? '; ...' : ''})',
      );
    }
  }

  String _recallMismatch(DistUnit unit, SuiteInputs inputs) {
    if (_keys?[unit.path] == null) {
      final String? why = _recallUnkeyed[unit.path];
      return why == null ? 'not keyed at start' : 'not keyed at start ($why)';
    }
    final List<String> reasons = <String>[];
    final Map<String, String>? recalledPackages = _recallPackages;
    if (recalledPackages != null &&
        !_sameMap(recalledPackages, inputs.workspacePackages)) {
      reasons.add('.dart_tool/package_config.json');
    }
    if (_recallTree != null && _recallTree != inputs.content.tree) {
      reasons.add('tree $_recallTree -> ${inputs.content.tree}');
    }
    if (reasons.isEmpty) {
      if (_recallCommon != null && _recallCommon != inputs.common) {
        reasons.add('common inputs');
      } else {
        reasons.add('$package/${unit.path}');
      }
    }
    return reasons.join(', ');
  }

  static bool _sameMap(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final MapEntry<String, String> e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }
}
