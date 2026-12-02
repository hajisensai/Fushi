// A whole-app `flutter analyze` as several analyzes of parts of the app,
// whose verdicts are one again (heavy.dart).
//
// Why: the analysis server of one analyze of all of fushi/ takes about
// 14 GB on Linux (self-linux measured 14080 MB, p90; more than 16 GB once),
// so only this machine could take it while the 13-16 GB workers sat idle
// (2026-12-02: queued 72 min). An analyze over some directories of the
// package takes what the libraries reachable from them take: test/tools
// measured 1.4 GB on self-linux. So the app is analyzed in parts that each
// fit a worker, side by side on different machines.
//
// What a part sees (flutter_tools analyze_once.dart, dart/analysis.dart):
// `flutter analyze <paths>` opens one analysis server whose workspace
// folders are those paths; the analysis context is still fushi/'s (its
// pubspec, package config and analysis_options.yaml -- lints, excludes and
// the fushi_lints plugin), and every library a part's files import is read
// and resolved for them, but only the files under the paths are analyzed
// and reported. Every diagnostic of the analyzer, of the lints and of
// fushi_lints is a function of one file and what it imports (unused_element
// and friends look inside one library, whose part files live next to it),
// so analyzing each file in some part reports what the whole run reports
// for it. The parts therefore only have to cover every analyzed file of
// fushi/ exactly as the whole run sees them: [heavyAnalyzeParts] takes
// fushi/'s own entries (lib/src/<dir>, lib's top files, test/<dir>, the other
// top-level directories) from the checkout, so a new directory is analyzed
// without anyone listing it. The equality with one whole run on the same
// tree is what docs/agent/heavy-lease.md "全量 analyze 拆分" records as
// checked (or still to check).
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

/// How the parts of a whole-app analyze are grouped (paths relative to
/// fushi/), each meant to fit a 13 GB worker: the largest subtrees of lib/
/// and test/ stand alone (lib/src/media alone measured 11692 MB on this
/// machine, whose whole run took 15644 MB; test/tools 1371 MB on
/// self-linux). An entry not named here goes to [kHeavyAnalyzeRestPart].
/// The table only says what goes together; what exists is read from the
/// checkout ([heavyAnalyzeParts]). The scheduler's records of the parts'
/// peaks (tasks.jsonl, kind analyze) say when a group must split further.
const Map<String, String> kHeavyAnalyzePartOf = <String, String>{
  'lib/src/media': 'lib-media',
  'lib/src/pages': 'lib-pages',
  'test/media': 'test-media',
  'test/pages': 'test-pages',
  'test/sync': 'test-sync',
  'test/reader': 'test-reader',
  'integration_test': 'integration',
  'tool': 'tool',
  'test/tools': 'tool',
  'hook': 'tool',
  'test_driver': 'tool',
};

/// Where an entry of fushi/ goes that [kHeavyAnalyzePartOf] does not name:
/// the rest of lib/ with lib/ itself, the rest of test/ with test/ itself.
String kHeavyAnalyzeRestPart(String entry) =>
    entry == 'test' || entry.startsWith('test/') ? 'test-rest' : 'lib-rest';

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

/// The parts of a whole-app analyze of the app at [appDir] (fushi/): part
/// name -> paths relative to [appDir], every one existing. Directories
/// that hold Dart files are split as [kHeavyAnalyzePartOf] says: lib/src
/// and test by their subdirectories, the rest of fushi/ by its top-level
/// directories; lib/ and test/ themselves stand for their remaining files
/// only through their subdirectories and top files. Null when [appDir] has
/// no lib/ (not the app).
Map<String, List<String>>? heavyAnalyzeParts(String appDir) {
  final Directory app = Directory(appDir);
  if (!Directory('$appDir/lib').existsSync()) return null;
  final Set<String> excluded = heavyAnalyzeExcludedDirs(appDir);
  final Map<String, List<String>> parts = <String, List<String>>{};
  void add(String entry) {
    final String part =
        kHeavyAnalyzePartOf[entry] ?? kHeavyAnalyzeRestPart(entry);
    (parts[part] ??= <String>[]).add(entry);
  }

  // A directory whose subdirectories are parts of their own: its
  // subdirectories and its own top files.
  void splitDir(String rel) {
    final List<FileSystemEntity> kids = Directory('$appDir/$rel').listSync()
      ..sort(
        (FileSystemEntity a, FileSystemEntity b) => a.path.compareTo(b.path),
      );
    for (final FileSystemEntity e in kids) {
      final String name = e.uri.pathSegments.lastWhere(
        (String s) => s.isNotEmpty,
      );
      if (name.startsWith('.')) continue;
      final String child = '$rel/$name';
      if (e is Directory) {
        if (rel == 'lib' && name == 'src') {
          splitDir(child);
        } else if (_holdsDart(e)) {
          add(child);
        }
      } else if (e is File && name.endsWith('.dart')) {
        add(child);
      }
    }
  }

  final List<FileSystemEntity> top = app.listSync()
    ..sort(
      (FileSystemEntity a, FileSystemEntity b) => a.path.compareTo(b.path),
    );
  for (final FileSystemEntity e in top) {
    final String name = e.uri.pathSegments.lastWhere(
      (String s) => s.isNotEmpty,
    );
    if (name.startsWith('.') || excluded.contains(name)) continue;
    if (e is Directory) {
      if (name == 'lib' || name == 'test') {
        splitDir(name);
      } else if (_holdsDart(e)) {
        add(name);
      }
    } else if (e is File && name.endsWith('.dart')) {
      add(name);
    }
  }
  return parts;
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
  List<String> render({required bool windows, required String seconds}) {
    final ({String part, int exitCode})? gap = missing;
    final String count =
        '${issues.length} issue${issues.length == 1 ? '' : 's'} found';
    return <String>[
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
