// `flutter analyze` / `dart analyze` in two processes, one after the other:
// the analyzer without plugins, then the fushi_lints rules on their own
// (test_flow/analyze_two_step.dart says why and what stays the same).
//
//   dart fushi/tool/analyze.dart -- flutter analyze [--no-pub] [options] [paths]
//   dart fushi/tool/analyze.dart -- dart analyze [options] [paths]
//
// Runs in the working directory, as the command itself would. heavy.dart,
// dist_test.dart, the dist workers (dist_test/worker_analyze.sh) and CI all
// come through here; on this machine type the plain command behind
// `heavy.dart --`. Typed bare, `flutter analyze` still runs both in one
// process: the same diagnostics, about twice the memory.
//
// Exit code: the typed analyzer's own, or [kAnalyzeNoVerdictExit] when the
// rules did not finish.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'test_flow/analyze_two_step.dart';
import 'test_flow/heavy_analyze_split.dart' show HeavyAnalyzeIssue;
import 'test_flow/lints_host_store.dart';

Future<void> main(List<String> argv) async {
  final TwoStepAnalyze? run = argv.isEmpty || argv.first != '--'
      ? null
      : TwoStepAnalyze.parse(argv.sublist(1));
  if (run == null) {
    stderr.writeln(
      'usage: dart fushi/tool/analyze.dart -- <flutter|dart> analyze '
      '[--[no-]fatal-infos] [--[no-]fatal-warnings] [paths]',
    );
    exit(64);
  }
  final String checkout = p.normalize(
    p.join(p.dirname(Platform.script.toFilePath()), '..', '..'),
  );
  final String sdk = p.dirname(p.dirname(Platform.resolvedExecutable));
  final Stopwatch total = Stopwatch()..start();
  stdout.writeln(
    'Analyzing ${run.paths.length > 1 ? '${run.paths.length} items' : p.basename(p.normalize(p.absolute(run.paths.firstOrNull ?? '.')))}...',
  );

  // Compiled once per plugin source and machine; when it is not there yet,
  // while the analyzer is still loading.
  final Future<LintsHost> host = lintsHost(
    checkout: checkout,
    dart: Platform.resolvedExecutable,
    log: (String l) => stderr.writeln('analyze: $l'),
  );
  // Read below; a step one without a verdict exits before that.
  host.ignore();

  final Stopwatch step = Stopwatch()..start();
  final List<HeavyAnalyzeIssue> found = await _analyzer(run);
  stderr.writeln('analyze: analyzer ran in ${step.elapsed.inSeconds} s');

  final LintsHost ready = await host;
  step.reset();
  if (ready.executable == null) {
    stderr.writeln('analyze: no fushi_lints rules: ${ready.why}');
    exit(kAnalyzeNoVerdictExit);
  }
  final Directory scratch = Directory.systemTemp.createTempSync(
    'fushi-analyze-',
  );
  final ({int analyzed, List<HeavyAnalyzeIssue> issues}) rules;
  try {
    final String report = p.join(scratch.path, 'rules.json');
    final Process r = await Process.start(ready.executable!, <String>[
      '--sdk=$sdk',
      '--out=$report',
      ...run.paths,
    ], mode: ProcessStartMode.inheritStdio);
    final int code = await r.exitCode;
    if (code != 0) {
      stderr.writeln('analyze: the fushi_lints rules did not finish ($code)');
      exitCode = kAnalyzeNoVerdictExit;
      return;
    }
    rules = pluginRuleIssues(
      File(report).readAsStringSync(),
      forFlutter: run.isFlutter,
      relative: _relative,
    );
  } finally {
    scratch.deleteSync(recursive: true);
  }
  stderr.writeln(
    'analyze: fushi_lints rules ran on ${rules.analyzed} files in '
    '${step.elapsed.inSeconds} s',
  );

  final List<HeavyAnalyzeIssue> issues = <HeavyAnalyzeIssue>[
    ...found,
    ...rules.issues,
  ];
  run
      .render(
        issues,
        windows: Platform.isWindows,
        seconds: (total.elapsedMilliseconds / 1000).toStringAsFixed(1),
      )
      .forEach(stdout.writeln);
  await stdout.flush();
  exit(run.exitCodeOf(issues));
}

/// [path] from the working directory. heavy.dart analyzes through a junction
/// (test_flow/heavy_analyze_path.dart) and `dart analyze` reports the real
/// paths behind it.
String _relative(String path) => <String>[
  p.relative(path),
  p.relative(path, from: Directory.current.resolveSymbolicLinksSync()),
].reduce((String a, String b) => b.length < a.length ? b : a);

/// Step one. Without a verdict this process ends with what the analyzer
/// printed and its exit code.
Future<List<HeavyAnalyzeIssue>> _analyzer(TwoStepAnalyze run) async {
  final Process a = await Process.start(
    // cmd reads a `/` in the program's path as a switch.
    Platform.isWindows ? run.launcher.replaceAll('/', r'\') : run.launcher,
    run.analyzerArgs,
    runInShell: Platform.isWindows,
  );
  unawaited(a.stdin.close());
  final List<String> lines = <String>[];
  Future<void> read(Stream<List<int>> from) => from
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .forEach(lines.add);
  await Future.wait(<Future<void>>[read(a.stdout), read(a.stderr)]);
  final int code = await a.exitCode;
  final List<HeavyAnalyzeIssue>? issues = run.isFlutter
      ? flutterAnalyzeIssues(code, lines)
      : dartAnalyzeIssues(code, lines.join('\n'), relative: _relative);
  if (issues != null) return issues;
  lines.forEach(stderr.writeln);
  stderr.writeln('analyze: the analyzer came to no verdict (exit $code)');
  // A code that reads as a verdict is none here.
  exit(code >= 0 && code <= 3 ? kAnalyzeNoVerdictExit : code);
}
