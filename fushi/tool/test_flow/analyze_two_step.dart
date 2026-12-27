// tests-for-changes: packages/fushi_lints/*/**
// tests-for-changes: third_party/analysis_server_plugin/*/**
// An analyze as two processes, one after the other (tool/analyze.dart): the
// analyzer without plugins, then the rules of packages/fushi_lints by
// themselves, whose verdicts are one again.
//
// Why: the analysis server runs a plugin as an isolate of its own process,
// and that isolate analyzes everything a second time (its own drivers and
// element models). The two are in memory at once, so an analyze peaked at
// their sum. One after the other it peaks at the larger one, and the second
// starts when the first has given all of its memory back
// (docs/agent/heavy-lease.md, "analyze 分两步" has the numbers).
//
// Step one is the analyzer that was typed, plus its own `--no-plugins`. Step
// two is packages/fushi_lints/tool/run_rules.dart: the same plugin server
// the analysis server installs (third_party/analysis_server_plugin), driven
// directly. It says which files its rules ran on and has no verdict when one
// is missing, so a plugin that did not load cannot look like clean code.
//
// The output is the typed analyzer's: issue lines in its order and form, one
// summary, its exit codes; paths are relative to the working directory
// (`dart analyze <dir>` alone would print them relative to <dir>). Whoever reads an analyze (heavy_analyze_split.dart,
// local_gate_baseline.dart) reads these alike.

import 'dart:convert';

import 'heavy_analyze_split.dart'
    show HeavyAnalyzeIssue, HeavyAnalyzePartResult, heavyAnalyzePartConcluded;

/// tool/analyze.dart, relative to the checkout root.
const String kTwoStepAnalyzeScript = 'fushi/tool/analyze.dart';

/// No verdict: a step did not finish (sysexits EX_SOFTWARE; neither
/// analyzer exits with it).
const int kAnalyzeNoVerdictExit = 70;

/// A `<flutter|dart> analyze ...` command [parse] can take apart.
class TwoStepAnalyze {
  const TwoStepAnalyze._({
    required this.launcher,
    required this.isFlutter,
    required this.args,
    required this.paths,
    required this.fatalInfos,
    required this.fatalWarnings,
  });

  /// As typed: `flutter`, `dart` or a path to one of them.
  final String launcher;
  final bool isFlutter;

  /// Everything after `analyze`, as typed.
  final List<String> args;

  /// The paths among [args]; empty: the working directory.
  final List<String> paths;
  final bool fatalInfos;
  final bool fatalWarnings;

  /// [command], or null when it is not an analyze that gives one verdict in
  /// the analyzer's normal output: `--watch`, `--format=machine`,
  /// `--write=`, an explicit `--[no-]plugins`. Those run as typed.
  static TwoStepAnalyze? parse(List<String> command) {
    if (command.length < 2 || command[1] != 'analyze') return null;
    final String name = command.first
        .replaceAll(r'\', '/')
        .split('/')
        .last
        .toLowerCase()
        .replaceFirst(RegExp(r'\.(bat|exe|cmd)$'), '');
    final bool isFlutter = name == 'flutter';
    if (!isFlutter && name != 'dart') return null;
    // Each analyzer's own default: info fails `flutter analyze`, not
    // `dart analyze`.
    bool fatalInfos = isFlutter;
    bool fatalWarnings = true;
    final List<String> args = command.sublist(2);
    final List<String> paths = <String>[];
    for (final String a in args) {
      switch (a) {
        case '--fatal-infos':
          fatalInfos = true;
        case '--no-fatal-infos':
          fatalInfos = false;
        case '--fatal-warnings':
          fatalWarnings = true;
        case '--no-fatal-warnings':
          fatalWarnings = false;
        case '--pub' || '--no-pub' when isFlutter:
          break;
        case _ when a.startsWith('-'):
          return null;
        case _:
          paths.add(a);
      }
    }
    return TwoStepAnalyze._(
      launcher: command.first,
      isFlutter: isFlutter,
      args: args,
      paths: paths,
      fatalInfos: fatalInfos,
      fatalWarnings: fatalWarnings,
    );
  }

  /// Step one, without its executable. `dart analyze` answers in JSON (its
  /// normal output is made for people); `flutter analyze` has no such
  /// format, its issue lines are read back.
  List<String> get analyzerArgs => <String>[
    'analyze',
    '--no-plugins',
    if (!isFlutter) '--format=json',
    ...args,
  ];

  /// The exit code of the typed analyzer for [issues].
  int exitCodeOf(Iterable<HeavyAnalyzeIssue> issues) {
    bool any(String severity) =>
        issues.any((HeavyAnalyzeIssue i) => i.severity == severity);
    if (any('error')) return isFlutter ? 1 : 3;
    if (fatalWarnings && any('warning')) return isFlutter ? 1 : 2;
    if (fatalInfos && any('info')) return 1;
    return 0;
  }

  /// [issues] and the summary as the typed analyzer prints them.
  List<String> render(
    List<HeavyAnalyzeIssue> issues, {
    required bool windows,
    required String seconds,
  }) {
    final List<HeavyAnalyzeIssue> sorted = issues.toList()
      ..sort(isFlutter ? null : _dartOrder);
    final String count =
        '${sorted.length} issue${sorted.length == 1 ? '' : 's'} found.';
    final String sep = windows ? '-' : '•';
    return <String>[
      if (sorted.isNotEmpty) '',
      for (final HeavyAnalyzeIssue i in sorted)
        if (isFlutter)
          i.render(windows: windows)
        else
          '${i.severity.padLeft(7)} $sep '
              '${windows ? i.file.replaceAll('/', r'\') : i.file}'
              ':${i.line}:${i.column} $sep ${i.message} $sep ${i.code}',
      if (sorted.isNotEmpty) '',
      if (isFlutter)
        '${sorted.isEmpty ? 'No issues found!' : count} (ran in ${seconds}s)'
      else
        sorted.isEmpty ? 'No issues found!' : count,
    ];
  }
}

/// `dart analyze`: severity first, then file and position.
int _dartOrder(HeavyAnalyzeIssue a, HeavyAnalyzeIssue b) {
  const List<String> rank = <String>['error', 'warning', 'info'];
  final int s = rank.indexOf(a.severity) - rank.indexOf(b.severity);
  return s != 0 ? s : a.compareTo(b);
}

/// The command that runs [command] in two steps from [checkout] with [dart],
/// or null when it has to run as typed ([TwoStepAnalyze.parse]).
List<String>? twoStepAnalyzeCommand(
  List<String> command, {
  required String checkout,
  required String dart,
}) => TwoStepAnalyze.parse(command) == null
    ? null
    : <String>[dart, '$checkout/$kTwoStepAnalyzeScript', '--', ...command];

/// What `flutter analyze` found, from the [lines] it printed, or null when
/// it came to no verdict (it died, or its summary and its lines disagree).
List<HeavyAnalyzeIssue>? flutterAnalyzeIssues(
  int exitCode,
  List<String> lines,
) {
  final List<HeavyAnalyzeIssue> issues = <HeavyAnalyzeIssue>[
    for (final String l in lines) ?HeavyAnalyzeIssue.parse(l),
  ];
  final HeavyAnalyzePartResult r = (
    part: 'analyzer',
    exitCode: exitCode,
    lines: lines,
  );
  return heavyAnalyzePartConcluded(r, issues.length) ? issues : null;
}

/// What `dart analyze --format=json` found, or null when it came to no
/// verdict: 4 is its "the analysis server failed", and a run that died
/// printed no JSON.
List<HeavyAnalyzeIssue>? dartAnalyzeIssues(
  int exitCode,
  String output, {
  required String Function(String path) relative,
}) {
  if (exitCode < 0 || exitCode > 3) return null;
  final int at = output.indexOf('{"version"');
  if (at < 0) return null;
  final Object? json;
  try {
    json = jsonDecode(output.substring(at).split('\n').first);
  } on FormatException {
    return null;
  }
  if (json case {'diagnostics': final List<Object?> diagnostics}) {
    return <HeavyAnalyzeIssue>[
      for (final Object? d in diagnostics)
        if (d case {
          'code': final String code,
          'severity': final String severity,
          'problemMessage': final String message,
          'location': {
            'file': final String file,
            'range': {
              'start': {'line': final int line, 'column': final int column},
            },
          },
        })
          HeavyAnalyzeIssue(
            severity: severity.toLowerCase(),
            message: _oneLine(message, (d as Map)['correctionMessage']),
            file: relative(file).replaceAll(r'\', '/'),
            line: line,
            column: column,
            code: code,
          )
        else
          throw FormatException('not a diagnostic of dart analyze: $d'),
    ];
  }
  return null;
}

/// What packages/fushi_lints/tool/run_rules.dart wrote (host_report.dart
/// there): the files its rules ran on, and the issues in the form the typed
/// analyzer gives them ([forFlutter]: it drops a message's last full stop).
({int analyzed, List<HeavyAnalyzeIssue> issues}) pluginRuleIssues(
  String report, {
  required bool forFlutter,
  required String Function(String path) relative,
}) {
  final Map<String, Object?> json = jsonDecode(report) as Map<String, Object?>;
  return (
    analyzed: json['analyzed']! as int,
    issues: <HeavyAnalyzeIssue>[
      for (final Map<String, Object?> d
          in (json['issues']! as List<Object?>).cast<Map<String, Object?>>())
        HeavyAnalyzeIssue(
          severity: d['severity']! as String,
          message: _oneLine(
            d['message']! as String,
            d['correction'],
            dropFullStop: forFlutter,
          ),
          file: relative(d['file']! as String).replaceAll(r'\', '/'),
          line: d['line']! as int,
          column: d['column']! as int,
          code: d['code']! as String,
        ),
    ],
  );
}

/// Both analyzers print the correction after the message, on its line.
String _oneLine(
  String message,
  Object? correction, {
  bool dropFullStop = false,
}) {
  final String all = <String>[
    message,
    if (correction is String) correction,
  ].join(' ').replaceAll('\n', ' ');
  return dropFullStop && all.endsWith('.')
      ? all.substring(0, all.length - 1)
      : all;
}
