// tests-for-changes: fushi/*
// tests-for-changes: fushi/*/**
// A whole-app `flutter analyze` as several analyzes of parts of the app,
// whose verdicts are one again (heavy.dart).
//
// Why: one analyze of all of fushi/ runs 6-11 min on one machine; its
// top-level directories analyzed side by side on several machines finish
// sooner. What a part takes in memory is what the libraries reachable from
// its files take -- a part with lib/main.dart in it is about the whole run
// -- so each part books by what runs of it measured (heavy_history.dart
// heavyLocalBook, sched_model.dart schedBookMbOn) and goes only where that
// fits (sched_policy.dart _memoryLimitBar).
//
// One analysis root per part, never a list of paths (BUG-5787). In the
// analysis server every path `flutter analyze <paths>` names is a context
// root of its own: its own analysis driver, which resolves everything the
// root's files import again, and its own fushi_lints plugin -- generated
// and AOT-compiled for that root (analysis_server plugin_watcher.dart
// _addPlugins names the plugin package after the context root's path,
// about 40 s each, one after another) and run in an isolate of its own.
// 2026-12-02 a part of 56 paths (lib/ without media and pages) compiled
// the plugin 43 times over 24 min and then ran past the 16 GB ceiling; one
// of 67 test/ directories had compiled 29 times after 25 min. One root per
// part: one driver, one plugin build, one plugin isolate, like the whole
// run. So a part is one top-level directory of the package, whole:
// directories below it are not split off, because lib/ and test/ hold
// files of their own (lib/main.dart, test/flutter_test_config.dart) that
// only the directory itself can cover as one root.
//
// What a part sees (flutter_tools analyze_once.dart): the analysis context
// is fushi/'s (its pubspec, package config and analysis_options.yaml --
// lints, excludes and the fushi_lints plugin), every library a part's
// files import is read and resolved for them, but only the files under its
// directory are analyzed and reported. Every diagnostic of the analyzer,
// of the lints and of fushi_lints is a function of one file and what it
// imports (unused_element and friends look inside one library, whose part
// files live next to it), so analyzing each file in some part reports what
// the whole run reports for it. The parts therefore only have to cover
// every analyzed file of fushi/ exactly as the whole run sees them:
// [heavyAnalyzeParts] reads fushi/'s top-level directories from the
// checkout, so a new one is analyzed without anyone listing it. The
// equality with one whole run on the same tree is what
// docs/agent/heavy-lease.md "全量 analyze 拆分" records as checked.
//
// The verdict: the issue lines of every part, merged without duplicates and
// sorted as flutter analyze sorts them (file, line, column, severity,
// message), then its summary line; exit 1 when a part found an issue that
// fails the run (flutter analyze's own rule, under the options as typed),
// else 0. A part counts as analyzed only when it printed its analyzer's own
// summary and that summary agrees with the issue lines it printed (or it
// was a remembered green run); anything else -- it could not run, was
// killed, the scheduler gave up, a red exit with no summary -- is a part
// with no verdict, and the whole run says so and exits that part's code:
// an analyze with a part missing says nothing about that part.

import 'dart:io';

import 'dist_plan.dart'
    show
        DistAnalyze,
        DistAnalyzeJob,
        DistAnalyzeParse,
        kDistAnalyzeOptions,
        parseDistAnalyze;

/// A compact queue/history label. A prefix of three words alone made an
/// analyze of 29 paths look like one file. Count only arguments we know
/// are paths: an unfamiliar option may consume the next argument.
String heavyAnalyzeLabel(List<String> command, {String? part}) {
  final String suffix = part == null || part.isEmpty ? '' : ' [$part]';
  if (command.length <= 3) return '${command.join(' ')}$suffix';
  final Iterable<String> args = command.skip(2);
  if (command[1] != 'analyze' ||
      args.any(
        (String a) =>
            a.startsWith('-') &&
            a != '--no-pub' &&
            !kDistAnalyzeOptions.contains(a),
      )) {
    return '${command.take(3).join(' ')} … [${command.length - 3} more args]$suffix';
  }
  final List<String> paths = args
      .where((String a) => !a.startsWith('-'))
      .toList();
  if (paths.length <= 1) return '${command.join(' ')}$suffix';
  final String head = command
      .take(command.indexOf(paths.first, 2) + 1)
      .join(' ');
  return '$head … [${paths.length} paths]$suffix';
}

/// The analyze part [part] (a top-level directory of [whole]'s package) runs
/// as its own heavy run (heavy.dart _splitAnalyze: `<whole's command>
/// <part>` from the package directory), parsed as that run parses it, so
/// what the scheduler is asked about it (sched_client.dart placeable) is
/// the work it will be submitted as -- its memory scope included. [exists]:
/// the path exists relative to the package directory. Null when it is not
/// an analyze job.
DistAnalyze? heavyAnalyzePartWork(
  DistAnalyze whole,
  String part, {
  required bool Function(String path) exists,
}) {
  final DistAnalyzeParse p = parseDistAnalyze(
    tool: whole.tool,
    dir: whole.dir,
    args: <String>[...whole.options, part],
    exists: exists,
  );
  return p is DistAnalyzeJob ? p.analyze : null;
}

/// The environment variable a part's heavy run gets its part's name in
/// (heavy.dart: its label, so --status tells the parts apart).
const String kHeavyAnalyzePartEnv = 'FUSHI_HEAVY_ANALYZE_PART';

/// The top-level directories of the package at [appDir] that its
/// analysis_options.yaml excludes as a whole (`analyzer: exclude:` entries
/// `<name>/**`: build output, the platform runners): no part analyzes them.
/// Read from the file the analyzer reads, so the two cannot differ; finer
/// excludes (`**.g.dart`) the analyzer applies inside each part itself.
Set<String> heavyAnalyzeExcludedDirs(String appDir) {
  final File options = File('$appDir/analysis_options.yaml');
  if (!options.existsSync()) return const <String>{};
  final RegExp whole = RegExp(r'''^['"]?([A-Za-z0-9_.-]+)/\*\*['"]?$''');
  final Set<String> out = <String>{};
  bool inAnalyzer = false;
  bool inExclude = false;
  for (final String raw in options.readAsLinesSync()) {
    final String line = raw.replaceFirst(RegExp(r'\s+#.*$'), '');
    if (line.trim().isEmpty || line.trimLeft().startsWith('#')) continue;
    final int indent = line.length - line.trimLeft().length;
    final String t = line.trim();
    if (indent == 0) {
      inAnalyzer = t == 'analyzer:';
      inExclude = false;
      continue;
    }
    if (!inAnalyzer) continue;
    if (t.endsWith(':') && !t.startsWith('-')) {
      inExclude = t == 'exclude:';
      continue;
    }
    if (inExclude && t.startsWith('-')) {
      final RegExpMatch? m = whole.firstMatch(t.substring(1).trim());
      if (m != null) out.add(m[1]!);
    }
  }
  return out;
}

/// The parts of a whole-app analyze of the app at [appDir] (fushi/): its
/// top-level directories that hold Dart files and that its
/// analysis_options.yaml does not exclude as a whole, each one part, by
/// name, sorted. One directory per part, never several paths (see the head
/// of this file). Null when [appDir] has no lib/ (not the app) or holds
/// Dart files of its own at the top, which only one root of all of it can
/// cover: it is analyzed whole.
List<String>? heavyAnalyzeParts(String appDir) {
  if (!Directory('$appDir/lib').existsSync()) return null;
  final Set<String> excluded = heavyAnalyzeExcludedDirs(appDir);
  final List<String> parts = <String>[];
  for (final FileSystemEntity e in Directory(appDir).listSync()) {
    final String name = e.uri.pathSegments.lastWhere(
      (String s) => s.isNotEmpty,
    );
    if (name.startsWith('.') || excluded.contains(name)) continue;
    if (e is File && name.endsWith('.dart')) return null;
    if (e is Directory && _holdsDart(e)) parts.add(name);
  }
  return parts..sort();
}

bool _holdsDart(Directory d) {
  try {
    return d
        .listSync(recursive: true, followLinks: false)
        .any((FileSystemEntity e) => e is File && e.path.endsWith('.dart'));
  } on FileSystemException {
    return true;
  }
}

/// One issue line of `flutter analyze`: `   info - <message> - <file>:<line>:<column> - <code>`
/// (`•` instead of `-` off Windows; [file] as printed, relative to where
/// it ran).
class HeavyAnalyzeIssue implements Comparable<HeavyAnalyzeIssue> {
  const HeavyAnalyzeIssue({
    required this.severity,
    required this.message,
    required this.file,
    required this.line,
    required this.column,
    required this.code,
  });

  /// `error`, `warning` or `info`.
  final String severity;
  final String message;

  /// With `/` separators.
  final String file;
  final int line;
  final int column;
  final String code;

  static final RegExp _line = RegExp(
    r'^\s*(error|warning|info) [-•] (.*) [-•] (\S+):(\d+):(\d+) [-•] (\S+)\s*$',
  );
  static final RegExp _ansi = RegExp('\x1B\\[[0-9;]*m');

  /// The issue [text] prints, or null for any other line.
  static HeavyAnalyzeIssue? parse(String text) {
    final RegExpMatch? m = _line.firstMatch(text.replaceAll(_ansi, ''));
    if (m == null) return null;
    return HeavyAnalyzeIssue(
      severity: m[1]!,
      message: m[2]!,
      file: m[3]!.replaceAll(r'\', '/'),
      line: int.parse(m[4]!),
      column: int.parse(m[5]!),
      code: m[6]!,
    );
  }

  int get _rank => switch (severity) {
    'error' => 0,
    'warning' => 1,
    _ => 2,
  };

  /// flutter analyze's order: file, line, column, severity (errors first),
  /// message.
  @override
  int compareTo(HeavyAnalyzeIssue o) {
    final int f = file.compareTo(o.file);
    if (f != 0) return f;
    if (line != o.line) return line - o.line;
    if (column != o.column) return column - o.column;
    if (_rank != o._rank) return _rank - o._rank;
    return message.compareTo(o.message);
  }

  @override
  bool operator ==(Object o) =>
      o is HeavyAnalyzeIssue &&
      o.severity == severity &&
      o.message == message &&
      o.file == file &&
      o.line == line &&
      o.column == column &&
      o.code == code;

  @override
  int get hashCode => Object.hash(severity, message, file, line, column, code);

  /// As flutter analyze prints it on a host whose separator is [windows]
  /// `-` (else `•`), its file with that host's separators.
  String render({required bool windows}) {
    final String sep = windows ? '-' : '•';
    final String path = windows ? file.replaceAll('/', r'\') : file;
    return '${' ' * (7 - severity.length < 0 ? 0 : 7 - severity.length)}'
        '$severity $sep $message $sep $path:$line:$column $sep $code';
  }
}

/// Whether [line] is an analyzer's issue line ([HeavyAnalyzeIssue.parse]):
/// what a remembered green analyze keeps whole (heavy_result_cache.dart
/// heavyRememberedOutput), so a cache hit lists the issues its run listed.
bool heavyAnalyzeIssueLine(String line) =>
    HeavyAnalyzeIssue.parse(line) != null;

/// What one part came to: its analyzer's exit code and every line it
/// printed (the scheduler's own lines among them; only issue lines count).
typedef HeavyAnalyzePartResult = ({
  String part,
  int exitCode,
  List<String> lines,
});

/// The whole run's verdict from its parts ([results], every part).
class HeavyAnalyzeVerdict {
  const HeavyAnalyzeVerdict({
    required this.issues,
    required this.exitCode,
    this.missing,
  });

  /// Every part's issues, without duplicates, in flutter analyze's order.
  final List<HeavyAnalyzeIssue> issues;
  final int exitCode;

  /// A part that came to no verdict, and its exit code; then [exitCode] is
  /// that code.
  final ({String part, int exitCode})? missing;

  /// The lines flutter analyze would print for [issues], summary included
  /// ([seconds]: the whole run's wall time). With a part [missing] the
  /// summary says the analyze is incomplete instead: no "No issues found!"
  /// for code nobody analyzed.
  ///
  /// [analyzing] is what the whole run analyzes as flutter analyze names it
  /// (`fushi`: the package directory's name), for its first line
  /// `Analyzing fushi...` -- the output then reads as one whole run's.
  List<String> render({
    required bool windows,
    required String seconds,
    required String analyzing,
  }) {
    final ({String part, int exitCode})? gap = missing;
    final String count =
        '${issues.length} issue${issues.length == 1 ? '' : 's'} found';
    return <String>[
      'Analyzing $analyzing...',
      if (issues.isNotEmpty) '',
      for (final HeavyAnalyzeIssue i in issues) i.render(windows: windows),
      if (issues.isNotEmpty) '',
      if (gap != null)
        'Analyze incomplete: part ${gap.part} came to no verdict (exit '
            '${gap.exitCode}); $count in the parts that ran. '
            '(ran in ${seconds}s)'
      else if (issues.isEmpty)
        'No issues found! (ran in ${seconds}s)'
      else
        '$count. (ran in ${seconds}s)',
    ];
  }
}

final RegExp _ansiCodes = RegExp('\x1B\\[[0-9;]*m');
final RegExp _noIssues = RegExp(r'^\s*No issues found!');
final RegExp _issuesFound = RegExp(r'^\s*(\d+) issues? found\.');

/// Whether part [r] came to a verdict: it exited as flutter analyze does
/// with one (0 or 1) and printed its analyzer's summary, agreeing with the
/// [issues] lines it printed and its exit (`No issues found!` with none and
/// 0, `N issues found.` with N), or answered from a remembered green run (heavy's
/// `CACHED PASS`, exit 0). A 1 with no summary is no verdict: heavy's own
/// red for a run that could not start, a tool error.
bool heavyAnalyzePartConcluded(HeavyAnalyzePartResult r, int issues) {
  if (r.exitCode != 0 && r.exitCode != 1) return false;
  for (final String raw in r.lines) {
    final String l = raw.replaceAll(_ansiCodes, '');
    if (r.exitCode == 0 && l.contains('heavy: CACHED PASS')) return true;
    if (_noIssues.hasMatch(l)) {
      if (issues == 0 && r.exitCode == 0) return true;
      continue;
    }
    final RegExpMatch? m = _issuesFound.firstMatch(l);
    if (m != null && issues > 0 && int.parse(m[1]!) == issues) return true;
  }
  return false;
}

/// One verdict out of the parts' [results]. A part that did not come to a
/// verdict ([heavyAnalyzePartConcluded]) leaves the run without one: the
/// first such part decides the exit code (its own, or 1 when it exited 0
/// without a summary), the issues found are still listed. Otherwise any
/// part's 1 makes it 1.
HeavyAnalyzeVerdict mergeHeavyAnalyze(List<HeavyAnalyzePartResult> results) {
  final Set<HeavyAnalyzeIssue> seen = <HeavyAnalyzeIssue>{};
  final Map<String, int> found = <String, int>{};
  for (final HeavyAnalyzePartResult r in results) {
    final Set<HeavyAnalyzeIssue> own = <HeavyAnalyzeIssue>{};
    for (final String l in r.lines) {
      final HeavyAnalyzeIssue? i = HeavyAnalyzeIssue.parse(l);
      if (i != null) own.add(i);
    }
    found[r.part] = own.length;
    seen.addAll(own);
  }
  final List<HeavyAnalyzeIssue> issues = seen.toList()..sort();
  for (final HeavyAnalyzePartResult r in results) {
    if (!heavyAnalyzePartConcluded(r, found[r.part]!)) {
      final int code = r.exitCode == 0 ? 1 : r.exitCode;
      return HeavyAnalyzeVerdict(
        issues: issues,
        exitCode: code,
        missing: (part: r.part, exitCode: r.exitCode),
      );
    }
  }
  final bool red = results.any((HeavyAnalyzePartResult r) => r.exitCode == 1);
  return HeavyAnalyzeVerdict(issues: issues, exitCode: red ? 1 : 0);
}
