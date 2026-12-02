// A check's red must not hide another check's verdict.
//
// GitHub runs a step without `if:` only when every earlier step of its job
// succeeded (an implicit `success()`). In a job that runs several checks one
// after another, the first red check therefore skips every later one: their
// verdicts never exist. PR #4776 merged a red that way (2026-12): the
// ci-config-gate guards job's host library build was red for a known reason,
// the workflow guard tests after it were skipped, and the step it added to
// main.yml without registering it in the pre-push ledger went into develop
// unchecked.
//
// The rule, for every job that runs two or more checks ([isCiCheckStep]):
// - each check declares what it needs: its `if:` runs after earlier failures
//   (`!cancelled()` / `always()`, never `success()`) and names the steps it
//   needs by `steps.<id>.outcome == 'success'`;
// - no check is skipped because another check failed unless it declares
//   that dependency (directly or through the steps it names): a step between
//   them that it needs must not hang on the implicit `success()` either;
// - every `steps.<id>` an `if:` names is an earlier step of the same job (a
//   typo would make the condition false forever: the check silently never
//   runs).
// A job with one check is already independent. The job's own verdict does
// not change: any failed step still fails it.
//
// Jobs that publish what they build are out of scope ([kCiPipelineJobs]):
// there the steps after a check are the release itself.
//
//   dart tool/test_flow/ci_step_independence.dart        (from fushi/)
// prints every violation; fushi/test/tools/ci_independent_checks_guard_test.dart
// holds the workflows to zero.
import 'dart:io';

import 'ci_workflows.dart';

/// `<workflow>/<job>` -> why its checks may stay chained. These jobs build an
/// artifact and publish / deploy / cache it in later steps of the same job:
/// a red check there must stop everything after it, the publish included,
/// and the next check's verdict is about an artifact that will not ship.
const Map<String, String> kCiPipelineJobs = <String, String>{
  'release.yml/build':
      'builds, verifies, signs and publishes the Android release: the steps '
      'after each verification upload the APKs it verified',
  'release-desktop.yml/windows':
      'builds, verifies, signs and publishes the Windows release',
  'release-desktop.yml/macos':
      'builds, verifies, signs, notarizes and publishes the macOS release',
  'release-desktop.yml/ios':
      'builds, verifies and uploads the iOS release (TestFlight)',
  'release-server.yml/linux':
      'builds, verifies and publishes the Linux server bundle',
  'release-server.yml/windows':
      'builds, verifies and publishes the Windows server bundle',
  'native-cache-warm.yml/linux':
      'builds, tests and then saves each native library to the artifact '
      'store: a library whose test is red must not be stored',
  'leaderboard-worker-deploy.yml/deploy':
      'tests, then deploys, then smoke-tests the deployed worker',
};

final RegExp _checkVerb = RegExp(
  r'^(run|verify|check(?! out)|validate|analy[sz]e|test|smoke|reject|'
  r'cargo (test|check|clippy))\b',
  caseSensitive: false,
);
final RegExp _checkAlso = RegExp(
  r'(\band (run|verify|smoke|test)|\+ run)\b',
  caseSensitive: false,
);
final RegExp _checkWord = RegExp(
  r'\b(tests?|smoke|smoke-load|guards?|gate|parity|match|parse|diagnostic|'
  r'self-test|regression)\b',
  caseSensitive: false,
);
final RegExp _setupVerb = RegExp(
  r'^(build|fetch|cache|configure|restore|save|set up|install|upload|'
  r'resolve|decide|generate|provide|enable|disable|remove|bundle|show|'
  r'classify|cancel|check out|native backtrace)\b',
  caseSensitive: false,
);
final RegExp _checkCommand = RegExp(
  r'(npm (run )?test|node --test|flutter (test|analyze)|dart (test|analyze)|'
  r'cargo (test|check|clippy)|pytest)',
);

/// Whether [step] delivers a verdict (runs tests, an analyzer, a guard, a
/// verification) rather than setting the job up. Read from the step's name,
/// which says what it does: a check verb at the start (`Run …`, `Verify …`,
/// `Check …`, `Analyze …`, `Smoke …`, `cargo test …`), `… and run / verify /
/// smoke …`, or a check word (`tests`, `guard`, `gate`, `parity`, …) in a
/// name that does not start with a setup verb (`Build the host test
/// libraries` sets up). An unnamed `run:` step by its command.
bool isCiCheckStep(CiStep step) {
  if (step.name.startsWith('uses: ')) return false;
  if (step.name.startsWith('run: ')) {
    return step.script.any(_checkCommand.hasMatch);
  }
  final String n = step.name;
  if (_checkVerb.hasMatch(n) || _checkAlso.hasMatch(n)) return true;
  return _checkWord.hasMatch(n) && !_setupVerb.hasMatch(n);
}

/// How a step's `if:` treats an earlier failed step of its job.
enum CiAfterFailure {
  /// Skipped: no status function (the implicit `success()`) or `success()`.
  skipped,

  /// Still evaluated: `!cancelled()` / `always()`.
  runs,

  /// Runs only then: `failure()` (diagnostics).
  onlyThen,
}

CiAfterFailure ciAfterFailureOf(String? condition) {
  if (condition == null) return CiAfterFailure.skipped;
  if (condition.contains('success()')) return CiAfterFailure.skipped;
  if (condition.contains('!cancelled()') || condition.contains('always()')) {
    return CiAfterFailure.runs;
  }
  if (condition.contains('failure()')) return CiAfterFailure.onlyThen;
  return CiAfterFailure.skipped;
}

final RegExp _stepRef = RegExp(r'steps\.([A-Za-z0-9_-]+)\.');
final RegExp _successRef = RegExp(
  r"steps\.([A-Za-z0-9_-]+)\.(outcome|conclusion)\s*==\s*'success'",
);

/// The step ids [condition] reads (`steps.<id>.…`).
Set<String> ciStepRefsOf(String? condition) => <String>{
  if (condition != null)
    for (final RegExpMatch m in _stepRef.allMatches(condition)) m.group(1)!,
};

/// The step ids [condition] requires to have succeeded.
Set<String> ciSuccessRefsOf(String? condition) => <String>{
  if (condition != null)
    for (final RegExpMatch m in _successRef.allMatches(condition)) m.group(1)!,
};

/// What is wrong with [job] of [workflow] by this file's rule; empty when
/// nothing is.
List<String> ciIndependenceViolations(String workflow, CiJob job) {
  final List<CiStep> steps = job.sequence;
  final List<String> out = <String>[];
  final Map<String, int> indexOfId = <String, int>{};
  for (int i = 0; i < steps.length; i++) {
    for (final String ref in ciStepRefsOf(steps[i].condition)) {
      final int? at = indexOfId[ref];
      if (at == null) {
        out.add(
          '「${steps[i].name}」的 if 读 steps.$ref，但这个 job 在它前面没有 id 为 $ref '
          '的步骤（条件永远不成立，步骤悄悄不跑）',
        );
      }
    }
    final String? id = steps[i].id;
    if (id != null) indexOfId[id] = i;
  }
  if (kCiPipelineJobs.containsKey('$workflow/${job.id}')) return out;

  final List<int> checks = <int>[
    for (int i = 0; i < steps.length; i++)
      if (isCiCheckStep(steps[i])) i,
  ];
  if (checks.length < 2) return out;

  for (final int i in checks) {
    final CiStep s = steps[i];
    if (ciAfterFailureOf(s.condition) != CiAfterFailure.runs) {
      out.add(
        '检查步骤「${s.name}」没有显式依赖条件：它的 if 是 '
        '${s.condition == null ? '隐式 success()' : '`${s.condition}`'}，前面任何一步红'
        '都会把它跳过。写成 `\${{ !cancelled() && steps.<它要的步骤>.outcome == '
        "'success' }}`",
      );
    } else if (ciSuccessRefsOf(s.condition).isEmpty) {
      out.add(
        '检查步骤「${s.name}」的 if 没点名它要的前序步骤（steps.<id>.outcome == '
        "'success'）：准备步骤红了它照样跑，红得莫名其妙",
      );
    }
  }

  // masks(c, x): step x is skipped whenever check c fails, without
  // declaring c (directly or through the steps it names).
  final Map<String, bool> memo = <String, bool>{};
  bool masks(int c, int x) {
    final String key = '$c/$x';
    final bool? known = memo[key];
    if (known != null) return known;
    memo[key] = false;
    final CiStep step = steps[x];
    final Set<String> refs = ciStepRefsOf(step.condition);
    bool result;
    if (steps[c].id != null && refs.contains(steps[c].id)) {
      result = false;
    } else {
      switch (ciAfterFailureOf(step.condition)) {
        case CiAfterFailure.skipped:
          result = true;
        case CiAfterFailure.onlyThen:
          result = false;
        case CiAfterFailure.runs:
          result = refs.any((String ref) {
            final int? at = indexOfId[ref];
            return at != null && at > c && at < x && masks(c, at);
          });
      }
    }
    memo[key] = result;
    return result;
  }

  for (final int c in checks) {
    if (steps[c].continueOnError) continue;
    for (final int s in checks) {
      if (s <= c || !masks(c, s)) continue;
      out.add(
        '「${steps[c].name}」红了会把检查步骤「${steps[s].name}」一起跳过，而它没声明'
        '依赖前者：它（或它点名的前序步骤）挂在隐式 success() 上',
      );
    }
  }
  return out;
}

/// Every violation in [workflows], as `<workflow>/<job>: <what>`.
List<String> ciIndependenceViolationsOf(Map<String, CiWorkflow> workflows) =>
    <String>[
      for (final CiWorkflow w in workflows.values)
        for (final CiJob j in w.jobs)
          for (final String v in ciIndependenceViolations(w.file, j))
            '${w.file}/${j.id}: $v',
    ];

void main() {
  final List<String> violations = ciIndependenceViolationsOf(
    readCiWorkflows(Directory.current.parent.path),
  );
  violations.forEach(stdout.writeln);
  stdout.writeln('${violations.length} violation(s)');
  if (violations.isNotEmpty) exitCode = 1;
}
