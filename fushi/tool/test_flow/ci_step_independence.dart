// A check's red must not hide another check's verdict, and a red check must
// never let a publish through.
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
// The rules, for every job of every workflow and for every composite action
// (`.github/actions/*/action.yml`, whose steps chain the same way):
// 1. In a job that runs two or more checks ([isCiCheckStep]), each check
//    declares what it needs: its `if:` runs after earlier failures
//    (`!cancelled()` / `always()`, never `success()`) and names the steps it
//    needs by `steps.<id>.outcome == 'success'`.
// 2. No check is skipped because another check failed unless it declares
//    that dependency (directly or through the steps it names): a step between
//    them that it needs must not hang on the implicit `success()` either (an
//    explicit `success()` on such a step declares it needs everything before).
// 3. A step with a side effect outside the run ([isCiSideEffectStep]:
//    publish, upload to a release, deploy, write a durable cache / artifact
//    store) says `success()` explicitly — it runs only when every earlier
//    step, every check included, succeeded — or runs only on `failure()`
//    (a rollback). It never runs after a red check.
// 4. A step that runs after an earlier failure and is neither a check nor a
//    side effect has a reason to: a later step names it (it prepares what a
//    check needs), or it only records the run (uploads a workflow artifact,
//    prints / summarizes / disconnects).
// 5. Every `steps.<id>` an `if:` names is an earlier step of the same job (a
//    typo would make the condition false forever: the step silently never
//    runs).
// The job's own verdict does not change: any failed step still fails it.
//
// The role of a step is read from what it runs, not only from its name
// ([isCiCheckStep]): a build step that also runs verify_abi.sh, a bundle
// step with `-RunTests`, a composite action with a verification step inside
// are checks.
//
//   dart tool/test_flow/ci_step_independence.dart        (from fushi/)
// prints every violation; fushi/test/tools/ci_independent_checks_guard_test.dart
// holds the workflows to zero.
import 'dart:io';

import 'ci_workflows.dart';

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

/// Commands that deliver a verdict, wherever they sit in a script.
final RegExp kCiCheckCommand = RegExp(
  r'\b(flutter|dart) (test|analyze)\b|flutter_test_failures\.dart|'
  r'\bcargo (test|check|clippy|fmt)\b|rust_test\.sh|\bctest\b|node --test|'
  r'\bnpm (run )?test\b|\bpytest\b|_test\.py\b|'
  r'\bverify[A-Za-z0-9_-]*\.(sh|ps1|py|mjs)\b|-RunTests\b|--check\b|'
  r'--set-exit-if-changed|git diff --exit-code|'
  r'\bcheck_[A-Za-z0-9_]+\.(ps1|sh|py)\b|ci_gate\.sh|'
  r'\bsmoke[A-Za-z0-9_-]*\.(sh|ps1|py)\b|'
  r'\bgradlew\b.*\b[A-Za-z]*[Tt]est[A-Za-z]*\b|apksigner verify|'
  r'(?<![-\w])codesign (--verify|-v)\b|\bspctl\b',
);

/// Commands with an effect outside the run.
final RegExp kCiSideEffectCommand = RegExp(
  r'\bgh release (create|upload|edit|delete)\b|'
  r'\bgh api\b.*(-X|--method) ?(POST|PATCH|PUT|DELETE)\b|'
  r'\bgit\b(\s+-C\s+\S+)?\s+push\b|\bdocker push\b|'
  // The repository's own scripts that publish / notify / notarize: what they
  // run is behind the script, so their name is the declaration.
  r'\b(publish|deploy|upload|notarize|bump)_[A-Za-z0-9_]*\.(sh|ps1|py|mjs)\b|'
  r'\bfeedback_(mark_released|link)\.(sh|mjs)\b|\bbug_feedback_sync\.mjs\b|'
  r'\b(wrangler|WRANGLER)\b.*\b(deploy|publish|r2 object (put|delete)|'
  r'd1 (execute|migrations apply)|secret put|kv|versions upload)\b|'
  r'\bxcrun altool\b|\bnotarytool submit\b|\baws s3 (cp|sync|rm|mv)\b|'
  r'\brclone (copy|sync|delete|move)\b|\bnpm publish\b|\bgh workflow run\b|'
  r'\bgh (pr|issue) (merge|comment|edit|close|create)\b|'
  r'\bcurl\b.*(-X ?(POST|PUT|PATCH|DELETE)\b|--upload-file|\s-T\s)',
);

/// External actions whose whole job is a side effect.
const List<String> kCiSideEffectActions = <String>[
  'actions/cache/save@',
  'softprops/action-gh-release@',
  'actions/deploy-pages@',
];

/// Local actions that write a durable store when called with these inputs:
/// the native artifact store's `save` is what later runs restore from.
const Map<String, Map<String, String>> kCiSideEffectLocalActions =
    <String, Map<String, String>>{
      'native-artifact-store': <String, String>{'mode': 'save'},
    };

final RegExp _recordName = RegExp(
  r'^(upload|show|print|dump|summary|disconnect|native backtrace|'
  r'debug pulse|collect|report)\b',
  caseSensitive: false,
);
const List<String> _recordActions = <String>[
  'actions/upload-artifact@',
  'actions/upload-pages-artifact@',
];

final RegExp _inputTest = RegExp(
  r"^inputs\.([A-Za-z0-9_-]+) (==|!=) '([^']*)'$",
);

final RegExp _messageLine = RegExp(
  r'^(echo|printf|Write-(Host|Output|Warning|Error))\b',
);

/// [step]'s script without the lines that only print a message (a command
/// quoted in a notice does not run).
Iterable<String> _commandLines(CiStep step) =>
    step.script.where((String l) => !_messageLine.hasMatch(l.trimLeft()));

/// Scripts that report the run's own state (started / failed / result) and
/// publish nothing the run built: they run after a red on purpose.
final RegExp kCiStatusReportScript = RegExp(r'\bpublish_debug_pulse\.sh\b');

/// The local action [step] calls (`./.github/actions/<name>`), or null.
String? _localAction(CiStep step) {
  final String? uses = step.uses;
  if (uses == null || !uses.startsWith('./.github/actions/')) return null;
  return uses.substring('./.github/actions/'.length).replaceAll('/', '');
}

/// The steps of [action] that can run when it is called with [inputs] (a
/// condition on an input the call sets otherwise rules a step out).
Iterable<CiStep> _reachable(CiJob action, Map<String, String> inputs) =>
    action.sequence.where((CiStep inner) {
      if (inner.condition == null) return true;
      for (final String part in ciConditionConjuncts(inner.condition!)) {
        final RegExpMatch? m = _inputTest.firstMatch(part);
        if (m == null) continue;
        final String? value =
            inputs[m.group(1)] ?? action.inputDefaults[m.group(1)];
        if (value == null || value.contains(r'${{')) continue;
        final bool equal = value == m.group(3);
        if ((m.group(2) == '==') != equal) return false;
      }
      return true;
    });

/// Whether [step] delivers a verdict (runs tests, an analyzer, a guard, a
/// verification) rather than only setting the job up. Any of:
/// - its script runs a check command ([kCiCheckCommand]);
/// - it calls a composite action ([actions]) that runs a check for its
///   inputs;
/// - its name says so: a check verb at the start (`Run …`, `Verify …`,
///   `Check …`, `Analyze …`, `Smoke …`, `cargo test …`), `… and run /
///   verify / smoke …`, or a check word (`tests`, `guard`, `gate`, …) in a
///   name that does not start with a setup verb.
bool isCiCheckStep(
  CiStep step, {
  Map<String, CiJob> actions = const <String, CiJob>{},
}) {
  if (_commandLines(step).any(kCiCheckCommand.hasMatch)) return true;
  final String? local = _localAction(step);
  if (local != null && actions[local] != null) {
    if (_reachable(
      actions[local]!,
      step.inputs,
    ).any((CiStep inner) => isCiCheckStep(inner, actions: actions))) {
      return true;
    }
  }
  if (step.name.startsWith('uses: ') || step.name.startsWith('run: ')) {
    return false;
  }
  final String n = step.name;
  if (_checkVerb.hasMatch(n) || _checkAlso.hasMatch(n)) return true;
  return _checkWord.hasMatch(n) && !_setupVerb.hasMatch(n);
}

/// Whether [step] changes something outside the run: publishes, uploads to
/// a release, deploys, pushes, writes a durable cache / artifact store.
/// [published]: names of workflow artifacts a job with a side effect
/// downloads ([ciPublishedArtifacts]); uploading one of them hands it to the
/// publish.
bool isCiSideEffectStep(
  CiStep step, {
  Map<String, CiJob> actions = const <String, CiJob>{},
  List<RegExp> published = const <RegExp>[],
}) {
  if (_commandLines(step).any(
    (String l) =>
        kCiSideEffectCommand.hasMatch(l) && !kCiStatusReportScript.hasMatch(l),
  )) {
    return true;
  }
  final String? uses = step.uses;
  if (uses == null) return false;
  if (kCiSideEffectActions.any(uses.startsWith)) return true;
  if (uses.startsWith('actions/upload-artifact@')) {
    final String name = step.inputs['name'] ?? 'artifact';
    return published.any((RegExp p) => p.hasMatch(name));
  }
  final String? local = _localAction(step);
  if (local == null) return false;
  final Map<String, String>? marker = kCiSideEffectLocalActions[local];
  if (marker != null &&
      marker.entries.every(
        (MapEntry<String, String> e) => step.inputs[e.key] == e.value,
      )) {
    return true;
  }
  final CiJob? action = actions[local];
  return action != null &&
      _reachable(
        action,
        step.inputs,
      ).any((CiStep inner) => isCiSideEffectStep(inner, actions: actions));
}

/// The artifact names (as patterns) that a job of [workflow] with a side
/// effect downloads: the artifacts its publish ships. A download without a
/// name or pattern takes every artifact of the run.
List<RegExp> ciPublishedArtifacts(
  CiWorkflow workflow,
  Map<String, CiJob> actions,
) {
  final List<RegExp> out = <RegExp>[];
  for (final CiJob j in workflow.jobs) {
    if (!j.sequence.any(
      (CiStep s) => isCiSideEffectStep(s, actions: actions),
    )) {
      continue;
    }
    for (final CiStep s in j.sequence) {
      if (!(s.uses ?? '').startsWith('actions/download-artifact@')) continue;
      final String? pattern = s.inputs['name'] ?? s.inputs['pattern'];
      out.add(pattern == null ? RegExp('') : _artifactPattern(pattern));
    }
  }
  return out;
}

/// A download's `name` / `pattern` as a RegExp: `*` and `${{ … }}` match
/// anything.
RegExp _artifactPattern(String glob) {
  final String body = glob
      .split(RegExp(r'\$\{\{[^}]*\}\}'))
      .map((String part) => part.split('*').map(RegExp.escape).join('.*'))
      .join('.*');
  return RegExp('^$body\$');
}

/// How a step's `if:` treats an earlier failed step of its job.
enum CiAfterFailure {
  /// Skipped: no status function (the implicit `success()`) or `success()`.
  skipped,

  /// Still evaluated: `!cancelled()` / `always()`.
  runs,

  /// Runs only then: `failure()` (diagnostics, rollbacks).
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

/// What is wrong with [job] by this file's rules; empty when nothing is.
/// [actions]: the composite actions, by directory name.
List<String> ciIndependenceViolations(
  CiJob job, {
  Map<String, CiJob> actions = const <String, CiJob>{},
  List<RegExp> published = const <RegExp>[],
}) {
  final List<CiStep> steps = job.sequence;
  final List<String> out = <String>[];
  final Map<String, int> indexOfId = <String, int>{};
  final Set<String> referenced = <String>{};
  for (int i = 0; i < steps.length; i++) {
    for (final String ref in ciStepRefsOf(steps[i].condition)) {
      referenced.add(ref);
      if (indexOfId[ref] == null) {
        out.add(
          '「${steps[i].name}」的 if 读 steps.$ref，但这个 job 在它前面没有 id 为 $ref '
          '的步骤（条件永远不成立，步骤悄悄不跑）',
        );
      }
    }
    final String? id = steps[i].id;
    if (id != null) indexOfId[id] = i;
  }

  final List<bool> sideEffect = <bool>[
    for (final CiStep s in steps)
      isCiSideEffectStep(s, actions: actions, published: published),
  ];
  // A step that both verifies and publishes (notarize: submit, then check
  // the stapled ticket) is held to rule 3: it must never run after a red.
  final List<bool> check = <bool>[
    for (int i = 0; i < steps.length; i++)
      !sideEffect[i] && isCiCheckStep(steps[i], actions: actions),
  ];

  for (int i = 0; i < steps.length; i++) {
    final CiStep s = steps[i];
    final CiAfterFailure after = ciAfterFailureOf(s.condition);
    if (sideEffect[i]) {
      if (after == CiAfterFailure.runs) {
        out.add(
          '有副作用的步骤「${s.name}」在前面失败后照跑（`${s.condition}`）：检查红了它也会'
          '发布 / 上传 / 入缓存。写成 `\${{ success() && … }}`',
        );
      } else if (after == CiAfterFailure.skipped &&
          !(s.condition ?? '').contains('success()')) {
        out.add(
          '有副作用的步骤「${s.name}」没显式写 success()：它必须声明前面全部步骤（含全部检查）'
          '都成功才跑，写成 `\${{ success() && <原条件> }}`',
        );
      }
    } else if (!check[i] && after == CiAfterFailure.runs) {
      final bool named = s.id != null && referenced.contains(s.id);
      final bool record =
          _recordName.hasMatch(s.name) ||
          (s.uses != null && _recordActions.any(s.uses!.startsWith));
      if (!named && !record) {
        out.add(
          '「${s.name}」在前面失败后照跑（`${s.condition}`），但它不是检查、后面也没有步骤点名'
          '依赖它：要么让需要它的检查点名它（steps.<id>.outcome），要么回到隐式 success()',
        );
      }
    }
  }

  final List<int> checks = <int>[
    for (int i = 0; i < steps.length; i++)
      if (check[i]) i,
  ];
  if (checks.length < 2) return out;

  for (final int i in checks) {
    final CiStep s = steps[i];
    if (ciAfterFailureOf(s.condition) != CiAfterFailure.runs) {
      if (ciAfterFailureOf(s.condition) == CiAfterFailure.onlyThen) continue;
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
          // An explicit `success()` declares that the step needs every
          // earlier step (a side effect must: rule 3); only the implicit
          // one hides a dependency.
          result = !(step.condition ?? '').contains('success()');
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

/// Every violation in [workflows] and [actions], as `<workflow>/<job>:
/// <what>` / `actions/<name>: <what>`.
List<String> ciIndependenceViolationsOf(
  Map<String, CiWorkflow> workflows,
  Map<String, CiJob> actions,
) => <String>[
  for (final CiWorkflow w in workflows.values)
    for (final CiJob j in w.jobs)
      for (final String v in ciIndependenceViolations(
        j,
        actions: actions,
        published: ciPublishedArtifacts(w, actions),
      ))
        '${w.file}/${j.id}: $v',
  for (final MapEntry<String, CiJob> a in actions.entries)
    for (final String v in ciIndependenceViolations(a.value, actions: actions))
      'actions/${a.key}: $v',
];

void main() {
  final String root = Directory.current.parent.path;
  final List<String> violations = ciIndependenceViolationsOf(
    readCiWorkflows(root),
    readCiCompositeActions(root),
  );
  violations.forEach(stdout.writeln);
  stdout.writeln('${violations.length} violation(s)');
  if (violations.isNotEmpty) exitCode = 1;
}
