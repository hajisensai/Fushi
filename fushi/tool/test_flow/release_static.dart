// What came of the static half of the release gate on a commit that is about
// to be released: the analysis and the guards that list files
// (local_gate.dart --release-static, docs/agent/release.md "发版前先过静态检查").
//
// Unlike a merge, a release is not judged against what was red before: its
// tests have to be green altogether. What could not be found out is never
// green, and is said as such and not as a red of the commit.

import 'local_gate_baseline.dart';

/// The commit status of a commit whose static half is green. Only
/// tool/release_static.py reads it; it lets nothing be published.
const String kReleaseStaticContext = 'release-static';

/// What one check of the static half said.
class ReleaseStatic {
  const ReleaseStatic({
    this.red = const <String>[],
    this.unknown = const <String>[],
  });

  /// What is wrong with the commit, one line each.
  final List<String> red;

  /// What could not be found out.
  final List<String> unknown;

  bool get green => red.isEmpty && unknown.isEmpty;

  ReleaseStatic operator +(ReleaseStatic other) => ReleaseStatic(
    red: <String>[...red, ...other.red],
    unknown: <String>[...unknown, ...other.unknown],
  );

  /// 0 green, 1 red, 70 not known.
  int get exitCode => red.isNotEmpty
      ? 1
      : unknown.isNotEmpty
      ? 70
      : 0;
}

/// Of the analysis of fushi/: [ok] and [summary] are judgeDistAnalyze's word
/// on [output].
ReleaseStatic judgeReleaseAnalyze({
  required bool ok,
  required String summary,
  required String output,
}) {
  if (ok) return const ReleaseStatic();
  final List<AnalyzerDiagnostic> found = parseAnalyzerDiagnostics(output);
  return found.isEmpty
      ? ReleaseStatic(unknown: <String>['analyze: $summary'])
      : ReleaseStatic(
          red: <String>[
            for (final AnalyzerDiagnostic d in found) 'analyze: $d',
          ],
        );
}

/// Of tool/analyze_standalone.sh.
ReleaseStatic judgeReleaseStandalone({
  required int exitCode,
  required String output,
}) {
  if (exitCode == 0) return const ReleaseStatic();
  final RegExpMatch? red = RegExp(
    r'^analyze_standalone: (\d+/\d+ .*)$',
    multiLine: true,
  ).firstMatch(output);
  return red == null
      ? ReleaseStatic(
          unknown: <String>['analyze of the standalone packages: $exitCode'],
        )
      : ReleaseStatic(
          red: <String>['analyze of the standalone packages: ${red[1]}'],
        );
}

/// What a dist_test run of the guards said: [ok] and [summary] are
/// judgeDistTest's word, [suites] what each suite did.
typedef ReleaseGuardRun = ({
  bool ok,
  String summary,
  Map<String, GateSuiteRun> suites,
});

/// The guards [files], run by [run]: first anywhere, which is quick, and then
/// what is red there once more [hosted], the way a shard of the release runs
/// it. Some guards only fail on one of our own machines; those the release
/// does not trip over.
Future<ReleaseStatic> judgeReleaseGuards(
  List<String> files, {
  required Future<ReleaseGuardRun> Function(
    List<String> files, {
    required bool hosted,
  })
  run,
}) async {
  if (files.isEmpty) {
    return const ReleaseStatic(unknown: <String>['guards: none were listed']);
  }
  final ReleaseGuardRun first = await run(files, hosted: false);
  if (first.ok) return const ReleaseStatic();
  final List<String> again = <String>[
    for (final GateSuiteRun s in first.suites.values)
      if (!s.ok) s.suite,
  ]..sort();
  // Red, but not because of a suite: nothing to run again.
  if (again.isEmpty) {
    return ReleaseStatic(unknown: <String>['guards: ${first.summary}']);
  }
  final ReleaseGuardRun second = await run(again, hosted: true);
  final List<String> red = <String>[];
  final List<String> unknown = <String>[
    for (final String f in files)
      if (!first.suites.containsKey(f)) 'guards: $f did not run',
  ];
  for (final String f in again) {
    final GateSuiteRun? s = second.suites[f];
    if (s == null) {
      unknown.add(
        'guards: $f is red on ${first.suites[f]!.node}, and did not '
        'run as the release runs it: ${second.summary}',
      );
    } else if (!s.ok) {
      red.add(
        'guard $f: '
        '${s.failing.isEmpty ? 'red on ${s.node}' : s.failing.join('; ')}',
      );
    }
  }
  return ReleaseStatic(red: red, unknown: unknown);
}
