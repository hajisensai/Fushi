/// What a development branch may send to the machines everybody shares: the
/// tests its change is about, and no analyze of the whole app.
///
/// Until 2027-01-01 that was a sentence in the instructions. A prompt that said
/// "push once all is green" outweighed it, and a day of sessions ran hundreds
/// of suites and the whole analyze for changes of a few files, again after each
/// merge of develop. So heavy.dart and dist_test.dart refuse it, whoever asks
/// and with whatever prompt. Nothing of the last line of defence is here: CI
/// analyzes every pull request and runs all tests on develop, and no build goes
/// out without that (docs/agent/release.md).
///
/// The way out is for who integrates: [kHeavyBroadOption] with a reason, on a
/// branch that is no one's change (`integ/...`, `develop`, a detached commit).
/// It is written down ([heavyBroadLog]) and `--status` shows it.
// tests-for-changes: fushi/test/tools/heavy_scope_test.dart
library;

import 'dart:convert';
import 'dart:io';

import '../sched/sched_model.dart' show schedPriorityStated;
import 'bounded_log.dart' show appendBoundedLog;
import 'heavy_analyze_split.dart' show kHeavyAnalyzePartEnv;
import 'heavy_scope_rule.dart';
import 'heavy_test_closure.dart' show kTestValueFlags;
import 'heavy_urgent.dart' show heavyUrgentReason;

const String kHeavyBroadOption = '--broad';
const String kHeavyBroadEnv = 'FUSHI_HEAVY_BROAD';

/// An analyze of a directory with more Dart files than this is one of the app.
const int kHeavyAnalyzeFiles = 300;

/// The command of a run: tests, or an analyze.
enum HeavyScopeKind { test, analyze }

/// What the checkout is at, asked only when a run is big.
class HeavyChange {
  const HeavyChange({required this.branch, required this.changed});

  /// Null: no branch (a commit checked out to be judged).
  final String? branch;

  /// Repository paths that differ from where it left develop, uncommitted and
  /// new files included.
  final Set<String> changed;

  /// Null when git cannot say: nothing is refused then.
  static Future<HeavyChange?> of(String root) async {
    final Set<String>? changed = await heavyChangedPaths(root);
    return changed == null
        ? null
        : HeavyChange(branch: heavyBranchOf(root), changed: changed);
  }
}

/// The run is not a developer's: CI, a merge gate (it always names its
/// class), a part of a run already let through.
bool heavyScopeFree(Map<String, String> environment) =>
    environment['CI'] == 'true' ||
    environment['GITHUB_ACTIONS'] == 'true' ||
    schedPriorityStated(environment) ||
    environment.containsKey(kHeavyAnalyzePartEnv);

/// The reason given with [option] or [kHeavyBroadEnv]; null: none. Throws a
/// [FormatException] for one that says nothing.
String? heavyBroadReason(Iterable<String> args, Map<String, String> env) {
  final String? arg = args
      .where(
        (String a) =>
            a == kHeavyBroadOption || a.startsWith('$kHeavyBroadOption='),
      )
      .lastOrNull;
  final String? said = arg != null
      ? (arg.contains('=') ? arg.substring(arg.indexOf('=') + 1) : '')
      : env[kHeavyBroadEnv];
  if (said == null) return null;
  return heavyUrgentReason(
    said,
    arg != null ? kHeavyBroadOption : kHeavyBroadEnv,
  );
}

/// The repository paths of the suites that [targets] (files and directories
/// under [cwd], none: its `test/`) name.
Set<String> heavySuitesOf(String root, String cwd, List<String> targets) {
  final String top = _norm(root);
  final Set<String> out = <String>{};
  void add(String path) {
    final String p = _norm(path);
    out.add(p.startsWith('$top/') ? p.substring(top.length + 1) : p);
  }

  for (final String t in targets.isEmpty ? const <String>['test'] : targets) {
    final String path = _at(cwd, t.split('?').first);
    if (!FileSystemEntity.isDirectorySync(path)) {
      add(path);
      continue;
    }
    for (final FileSystemEntity e in Directory(
      path,
    ).listSync(recursive: true, followLinks: false)) {
      if (e is File && e.path.endsWith('_test.dart')) add(e.path);
    }
  }
  return out;
}

/// Whether an analyze of [targets] under [cwd] is one of the app: of `fushi/`,
/// or of a directory of it with more than [kHeavyAnalyzeFiles] Dart files.
bool heavyAnalyzesApp(String root, String cwd, List<String> targets) {
  final String app = '${_norm(root)}/fushi';
  for (final String t in targets.isEmpty ? const <String>['.'] : targets) {
    final String path = _norm(_at(cwd, t));
    if (path == app || app.startsWith('$path/')) return true;
    if (!path.startsWith('$app/')) continue;
    final Directory dir = Directory(path);
    if (!dir.existsSync()) continue;
    int files = 0;
    for (final FileSystemEntity e in dir.listSync(
      recursive: true,
      followLinks: false,
    )) {
      if (e is File && e.path.endsWith('.dart')) files++;
      if (files > kHeavyAnalyzeFiles) return true;
    }
  }
  return false;
}

/// The files and directories that [argv] names after its [verb].
List<String> heavyTargets(List<String> argv, String verb) {
  final int at = argv.indexWhere((String a) => a.toLowerCase() == verb, 1);
  final List<String> out = <String>[];
  for (int i = at + 1; i < argv.length; i++) {
    if (kTestValueFlags.contains(argv[i])) {
      i++;
    } else if (!argv[i].startsWith('-')) {
      out.add(argv[i]);
    }
  }
  return out;
}

/// Why this run is refused, or null. [suites]: those of a test run. [change] is
/// asked only for a run that is big.
Future<String?> heavyScopeRefusal({
  required HeavyScopeKind kind,
  required Set<String> suites,
  required bool analyzesApp,
  required String? broad,
  required Map<String, String> environment,
  required Future<HeavyChange?> Function() change,
  void Function(String branch, String what)? allowed,
}) async {
  if (heavyScopeFree(environment)) return null;
  if (kind == HeavyScopeKind.analyze
      ? !analyzesApp
      : suites.length <= kHeavyUnrelatedSuites) {
    return null;
  }
  final HeavyChange? c = await change();
  if (c == null) return null;
  final List<String> mine =
      c.changed
          .where(
            (String p) =>
                p.endsWith('_test.dart') && !p.contains('integration_test/'),
          )
          .toList()
        ..sort();
  final int unrelated = suites
      .where((String s) => !c.changed.contains(s))
      .length;
  if (kind == HeavyScopeKind.test && unrelated <= kHeavyUnrelatedSuites) {
    return null;
  }
  final String what = kind == HeavyScopeKind.analyze
      ? 'an analyze of the whole app'
      : '${suites.length} suites, $unrelated of them not about this change';
  final bool integrates = heavyIntegrates(c.branch);
  if (broad != null && integrates) {
    allowed?.call(c.branch ?? '(no branch)', what);
    return null;
  }
  String list(List<String> paths) => paths.isEmpty
      ? '  (none)'
      : <String>[
          for (final String p in paths.take(_named)) '  $p',
          if (paths.length > _named) '  ... ${paths.length - _named} more',
        ].join('\n');
  return <String>[
    'REFUSED: $what. ${integrates ? 'It takes the machines everybody shares' : 'Branch ${c.branch} is a change in progress'}: CI analyzes the pull '
        'request and runs every test on develop, and nothing is released '
        'before that is green. Do not split the run to get around this.',
    if (!integrates) ...<String>[
      'Run the tests of what you changed, then push:',
      list(mine),
      'and, if you want, up to $kHeavyUnrelatedSuites more that look at what '
          'you changed (dart tool/tests_for_changes.dart '
          '--base=origin/develop). CI runs all of those.',
    ],
    integrates
        ? 'If you are integrating: $kHeavyBroadOption="<why>" (or '
              '$kHeavyBroadEnv); it is written down and --status shows it.'
        : 'Who integrates does it on an integ/<name> branch, with '
              '$kHeavyBroadOption="<why>".',
  ].join('\n');
}

const int _named = 15;

/// [heavyScopeRefusal] of a command about to run in [root]; what is let through
/// with a reason is written down.
Future<String?> heavyScopeCheck({
  required String root,
  required String cwd,
  required HeavyScopeKind kind,
  required List<String> targets,
  required String? broad,
  required Map<String, String> environment,
  required Directory stateDir,
}) async {
  if (heavyScopeFree(environment)) return null;
  final bool analyze = kind == HeavyScopeKind.analyze;
  return heavyScopeRefusal(
    kind: kind,
    suites: analyze ? const <String>{} : heavySuitesOf(root, cwd, targets),
    analyzesApp: analyze && heavyAnalyzesApp(root, cwd, targets),
    broad: broad,
    environment: environment,
    change: () => HeavyChange.of(root),
    allowed: (String branch, String what) {
      stderr.writeln('heavy: let through on $branch: $what ($broad)');
      try {
        stateDir.createSync(recursive: true);
        appendBoundedLog(
          heavyBroadLog(stateDir),
          '${jsonEncode(<String, Object?>{'at': DateTime.now().toIso8601String(), 'branch': branch, 'root': root, 'what': what, 'why': broad})}\n',
        );
      } on FileSystemException catch (e) {
        stderr.writeln('heavy: not written down: $e');
      }
    },
  );
}

/// The runs let through with a reason, one JSON object a line.
File heavyBroadLog(Directory stateDir) =>
    File('${stateDir.path}/broad-runs.jsonl');

/// Those of the last day, for `--status`.
List<String> heavyBroadStatus(Directory stateDir, {required DateTime now}) {
  final File f = heavyBroadLog(stateDir);
  if (!f.existsSync()) return const <String>[];
  final List<String> out = <String>[];
  for (final String line in f.readAsLinesSync()) {
    try {
      final Map<String, Object?> e = jsonDecode(line) as Map<String, Object?>;
      if (now.difference(DateTime.parse('${e['at']}')).inHours >= 24) continue;
      out.add('broad run on ${e['branch']}: ${e['what']} (${e['why']})');
    } on FormatException {
      continue;
    }
  }
  return out;
}

String _at(String cwd, String path) =>
    path.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path)
    ? path
    : '$cwd/$path';

String _norm(String path) {
  final List<String> out = <String>[];
  for (final String s in path.replaceAll(r'\', '/').split('/')) {
    if (s == '.' || (s.isEmpty && out.isNotEmpty)) continue;
    if (s == '..' && out.length > 1) {
      out.removeLast();
    } else {
      out.add(s);
    }
  }
  return out.join('/');
}
