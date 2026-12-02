// A check's red must not hide another check's verdict, and a red check must
// never let a side effect through.
//
// GitHub runs a step without a status function in its `if:` only when every
// earlier step of its job succeeded (an implicit `success()`). In a job that
// runs several checks one after another, the first red check therefore skips
// every later one: their verdicts never exist. PR #4776 merged a red that way
// (2026-12): the ci-config-gate guards job's host library build was red for a
// known reason, the workflow guard tests after it were skipped, and the step
// it added to main.yml without registering it in the pre-push ledger went
// into develop unchecked.
//
// Default deny: whether a step is a check is read from its name and command
// ([isCiCheckStep]), and that table can never know every checker (shellcheck,
// actionlint, a new script). So the table no longer decides whether a step is
// held to the rules; every step states its own position, and the table only
// tells which statement it must make.
//
// The rules, for every job of every workflow and every composite action
// (`.github/actions/*/action.yml`, whose steps chain the same way):
// 1. Explicit status. Every step after the first has a status function as a
//    top-level `&&` conjunct of its `if:` (`success()`, `!cancelled()`,
//    `always()`, `failure()`, `cancelled()`); never the implicit `success()`.
//    A status function anywhere else (inside `||`, `!( … )`, twice) is a
//    violation: `success() || always()` is `always()`.
// 2. Checks. In a job that runs two or more checks, each check runs after
//    earlier failures (`!cancelled()` / `always()`) and names the steps it
//    needs (`steps.<id>.outcome == 'success'`).
// 3. No hidden dependency. A step a check names (directly or through the
//    steps that one names) must not hang on `success()` (explicit or
//    implicit) while a check it does not declare runs before it: that check's
//    red would skip it, and the named check with it. The one structural
//    exception: a declared `publish` / `deploy` step. What verifies a deploy
//    (a smoke test) needs the deploy, and the deploy rightly needs every
//    earlier step.
// 4. Declared side effects. A step says what it does outside the run in its
//    own `env:` (never the job's / workflow's): `FUSHI_CI_EFFECT: publish |
//    deploy | store | notify | none` ([CiEffect]). It must declare when
//    - it is not a check and its job can write (the job token has a write
//      scope, or the step reads a secret outside [kCiReadOnlySecrets]);
//    - it is a step of a composite action and not a check (a composite runs
//      with whatever its caller can write);
//    - it runs after a failure (`always()` / `!cancelled()`) and is not a
//      check, or is a check of a job that can write: then it declares `none`;
//    - it calls an action that writes ([kCiWritingActions]), or a composite
//      action with a declared effect inside (its own declaration must not be
//      `none` then).
//    A step that declares an effect other than `none` has `success()` (or
//    `failure()`: a rollback) as a top-level conjunct.
// 5. A job with a side effect gates on its checks: none of its checks is
//    `continue-on-error` (that red would not stop the publish), unless every
//    side effect of the job names it (its red stops them all by the effect's
//    own condition). A step that reports without gating declares
//    `FUSHI_CI_ROLE: diagnostic`, is `continue-on-error: true`, and is not a
//    check.
// 6. Checks do not trail a side effect of their job: a check after a step
//    with a declared effect would find a red only after it was shipped /
//    stored. The exception is the check that names a `publish` / `deploy`
//    step (it verifies what was deployed).
// 7. Jobs with a side effect that run after an upstream failure (a job-level
//    `always()` / `!cancelled()`) name every job they need in a top-level
//    conjunct of their `if:` (`needs.<job>.result …`).
// 8. Every `steps.<id>` an `if:` names is an earlier step of the same job.
// The job's own verdict does not change: any failed step still fails it.
//
// Composite actions: a composite's steps evaluate `success()` against the
// composite's own earlier steps only, not the caller's job (actions/runner
// src/Runner.Worker/Expressions/SuccessFunction.cs: `action_status` for
// composite main steps, `job.status` otherwise). So a `success()` inside a
// composite does not protect a side effect from a red check earlier in the
// calling job; only the caller's own condition does (rule 4: the caller
// declares the effect and so must say `success()`).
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
  r'(?<![-\w])codesign (--verify|-v)\b|\bspctl\b|\bshellcheck\b|'
  r'\bactionlint\b',
);

/// The step-level `env:` key a step declares its side effect with.
const String kCiEffectEnv = 'FUSHI_CI_EFFECT';

/// The step-level `env:` key a step declares a non-gating role with.
const String kCiRoleEnv = 'FUSHI_CI_ROLE';

/// What a step changes outside the run, as it declares it
/// (`FUSHI_CI_EFFECT`).
enum CiEffect {
  /// Ships what the run built: a GitHub Release, a manifest, a branch push.
  publish,

  /// Changes a live service (a Worker, Pages, a database).
  deploy,

  /// Writes a durable store later runs read: the native artifact store, a
  /// cache save, a workflow artifact a publish job ships.
  store,

  /// Tells someone outside the run about its product (an issue comment that
  /// says "released in …").
  notify,

  /// Nothing outside the run depends on it: setup, logs, run-local
  /// artifacts, reports of the run's own state.
  none,
}

/// Secrets that grant no write anywhere: keys baked into the app build and
/// signing material (signing changes nothing outside the run; shipping the
/// signed file is the publish step's effect). Any other secret is treated as
/// one that can write.
const Set<String> kCiReadOnlySecrets = <String>{
  'TMDB_API_KEY',
  'OPENSUBTITLES_API_KEY',
  'GOOGLE_OAUTH_CLIENT_SECRET',
  'DANDANPLAY_APP_ID',
  'DANDANPLAY_APP_SECRET',
  'ACOUSTID_API_KEY',
  'KEYSTORE_BASE64',
  'KEYSTORE_PASSWORD',
  'KEY_ALIAS',
  'KEY_PASSWORD',
  'MACOS_DEVELOPER_ID_P12_BASE64',
  'MACOS_DEVELOPER_ID_P12_PASSWORD',
  'IOS_DIST_CERT_P12_BASE64',
  'IOS_DIST_CERT_P12_PASSWORD',
  'IOS_PROVISIONING_PROFILE_BASE64',
  'IOS_WIDGETS_PROVISIONING_PROFILE_BASE64',
  'APPLE_TEAM_ID',
  'CERTUM_CERT_THUMBPRINT',
  'CERTUM_OTP_URI',
  'FLATPAK_GPG_PRIVATE_KEY',
};

/// Actions that write somewhere outside the job's workspace. A step using
/// one declares its effect; for those whose whole job is a side effect
/// ([kCiEffectActions]) the declaration cannot be `none`.
const List<String> kCiWritingActions = <String>[
  'actions/upload-artifact@',
  'actions/upload-pages-artifact@',
  'actions/cache/save@',
  'softprops/action-gh-release@',
  'actions/deploy-pages@',
];
const List<String> kCiEffectActions = <String>[
  'actions/cache/save@',
  'softprops/action-gh-release@',
  'actions/deploy-pages@',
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

/// What [step] declares in its own `env:` (`FUSHI_CI_EFFECT`); null when it
/// declares nothing or something that is not a [CiEffect].
CiEffect? ciDeclaredEffectOf(CiStep step) {
  final String? v = step.ownEnv[kCiEffectEnv];
  if (v == null) return null;
  for (final CiEffect e in CiEffect.values) {
    if (e.name == v) return e;
  }
  return null;
}

/// [step] declares itself a diagnostic: it reports, never gates.
bool isCiDiagnosticStep(CiStep step) => step.ownEnv[kCiRoleEnv] == 'diagnostic';

/// Whether [step] delivers a verdict (runs tests, an analyzer, a guard, a
/// verification) rather than only setting the job up. Any of:
/// - its script runs a check command ([kCiCheckCommand]);
/// - it calls a composite action ([actions]) that runs a check for its
///   inputs;
/// - its name says so: a check verb at the start (`Run …`, `Verify …`,
///   `Check …`, `Analyze …`, `Smoke …`, `cargo test …`), `… and run /
///   verify / smoke …`, or a check word (`tests`, `guard`, `gate`, …) in a
///   name that does not start with a setup verb.
/// A declared diagnostic ([isCiDiagnosticStep]) or a step that declares a
/// side effect is not a check.
bool isCiCheckStep(
  CiStep step, {
  Map<String, CiJob> actions = const <String, CiJob>{},
}) {
  if (isCiDiagnosticStep(step)) return false;
  final CiEffect? declared = ciDeclaredEffectOf(step);
  if (declared != null && declared != CiEffect.none) return false;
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

/// The side effect [step] has: what it declares, else what a composite
/// action it calls declares for a step it reaches with these inputs. Null
/// for none.
CiEffect? ciEffectOf(
  CiStep step, {
  Map<String, CiJob> actions = const <String, CiJob>{},
}) {
  final CiEffect? declared = ciDeclaredEffectOf(step);
  if (declared != null && declared != CiEffect.none) return declared;
  final CiEffect? inner = _innerEffectOf(step, actions);
  return declared == null ? inner : null;
}

/// The first side effect declared inside the composite action [step] calls
/// (reachable for its inputs); null when there is none.
CiEffect? _innerEffectOf(CiStep step, Map<String, CiJob> actions) {
  final String? local = _localAction(step);
  final CiJob? action = local == null ? null : actions[local];
  if (action == null) return null;
  for (final CiStep inner in _reachable(action, step.inputs)) {
    final CiEffect? e = _effectThrough(inner, actions);
    if (e != null) return e;
  }
  return null;
}

CiEffect? _effectThrough(CiStep step, Map<String, CiJob> actions) {
  final CiEffect? declared = ciDeclaredEffectOf(step);
  if (declared != null && declared != CiEffect.none) return declared;
  return _innerEffectOf(step, actions);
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
    if (!j.sequence.any((CiStep s) {
      final CiEffect? e = ciEffectOf(s, actions: actions);
      return e != null && e != CiEffect.store;
    })) {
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

/// The status function of a step's (or job's) `if:`.
enum CiStatus {
  /// No status function: GitHub applies `success()`.
  implicit,

  /// `success()`: runs only when every earlier step succeeded.
  success,

  /// `!cancelled()` / `always()`: runs after an earlier failure too.
  runs,

  /// `failure()`: runs only after a failure (diagnostics, rollbacks).
  failure,

  /// `cancelled()`.
  cancelled,
}

final RegExp _statusCall = RegExp(r'\b(success|failure|cancelled|always)\(\)');
final RegExp _quoted = RegExp(r"'[^']*'");
final Map<RegExp, CiStatus> _statusConjunct = <RegExp, CiStatus>{
  RegExp(r'^success\(\)$'): CiStatus.success,
  RegExp(r'^!\s*cancelled\(\)$'): CiStatus.runs,
  RegExp(r'^always\(\)$'): CiStatus.runs,
  RegExp(r'^failure\(\)$'): CiStatus.failure,
  RegExp(r'^cancelled\(\)$'): CiStatus.cancelled,
};

/// The status [condition] runs under; null when a status function is not a
/// whole top-level `&&` conjunct (inside `||` / `!( … )` / parentheses) or
/// appears twice: such a condition does not say plainly when it runs.
CiStatus? ciStatusOf(String? condition) {
  if (condition == null) return CiStatus.implicit;
  CiStatus? found;
  for (final String part in ciConditionConjuncts(condition)) {
    CiStatus? exact;
    for (final MapEntry<RegExp, CiStatus> e in _statusConjunct.entries) {
      if (e.key.hasMatch(part)) exact = e.value;
    }
    if (exact != null) {
      if (found != null) return null;
      found = exact;
    } else if (_statusCall.hasMatch(part.replaceAll(_quoted, "''"))) {
      return null;
    }
  }
  return found ?? CiStatus.implicit;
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

/// Whether a step of [job] can write outside the run: the job token has a
/// write scope, or [step] reads a secret that can write.
bool ciCanWrite(CiJob job, CiStep step) =>
    (!job.isComposite && job.tokenWrites) ||
    step.secrets.any((String s) => !kCiReadOnlySecrets.contains(s));

String _cond(String? c) => c == null ? '隐式 success()' : '`$c`';

/// What is wrong with [job] by this file's rules; empty when nothing is.
/// [actions]: the composite actions, by directory name. [published]: the
/// workflow artifacts a job with a side effect downloads
/// ([ciPublishedArtifacts]).
List<String> ciIndependenceViolations(
  CiJob job, {
  Map<String, CiJob> actions = const <String, CiJob>{},
  List<RegExp> published = const <RegExp>[],
}) {
  final List<CiStep> steps = job.sequence;
  final List<String> out = <String>[];
  final Map<String, int> indexOfId = <String, int>{};

  // Rule 8.
  for (int i = 0; i < steps.length; i++) {
    for (final String ref in ciStepRefsOf(steps[i].condition)) {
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

  if (job.scopeEnv.containsKey(kCiEffectEnv) ||
      job.scopeEnv.containsKey(kCiRoleEnv)) {
    out.add(
      'job / workflow 级 env 写了 $kCiEffectEnv / $kCiRoleEnv：副作用与诊断角色只能由'
      '步骤在自己的 env 里逐个声明，不许整片继承',
    );
  }

  final List<CiStatus?> status = <CiStatus?>[
    for (final CiStep s in steps) ciStatusOf(s.condition),
  ];
  final List<CiEffect?> effect = <CiEffect?>[
    for (final CiStep s in steps) ciEffectOf(s, actions: actions),
  ];
  final List<bool> check = <bool>[
    for (final CiStep s in steps) isCiCheckStep(s, actions: actions),
  ];
  final bool jobHasEffect = effect.any((CiEffect? e) => e != null);

  for (int i = 0; i < steps.length; i++) {
    final CiStep s = steps[i];
    final CiStatus? st = status[i];
    // Rule 1.
    if (st == null) {
      out.add(
        '「${s.name}」的 if（`${s.condition}`）里状态函数不是顶层 && 合取项（在 || / !( ) '
        '里或写了两个）：它到底在前面失败后跑不跑说不清。状态函数只写一个、放在最外层 && 上',
      );
    } else if (i > 0 && st == CiStatus.implicit) {
      out.add(
        '「${s.name}」挂在隐式 success() 上（if：${_cond(s.condition)}）：每一步都要显式表态。'
        "检查写 `\${{ !cancelled() && steps.<依赖>.outcome == 'success' }}`，"
        '副作用 / 没有检查依赖它的步骤写 `\${{ success() && … }}`',
      );
    }

    // Rule 4.
    final String? raw = s.ownEnv[kCiEffectEnv];
    final CiEffect? declared = ciDeclaredEffectOf(s);
    if (raw != null && declared == null) {
      out.add(
        '「${s.name}」的 $kCiEffectEnv: $raw 不是 '
        '${CiEffect.values.map((CiEffect e) => e.name).join(' / ')} 之一',
      );
    }
    final String? role = s.ownEnv[kCiRoleEnv];
    if (role != null && role != 'diagnostic') {
      out.add('「${s.name}」的 $kCiRoleEnv: $role 只能是 diagnostic');
    }
    final CiEffect? inner = _innerEffectOf(s, actions);
    final bool writes = ciCanWrite(job, s);
    final bool writingAction =
        s.uses != null && kCiWritingActions.any(s.uses!.startsWith);
    final bool runsAfterFailure = st == CiStatus.runs;
    if (declared == null && raw == null) {
      String? why;
      if (inner != null) {
        why = '它调用的 composite action 里有声明 ${inner.name} 的步骤';
      } else if (writingAction) {
        why = '它用的 ${s.uses} 会写到 job 之外';
      } else if (job.isComposite && !check[i]) {
        why = 'composite action 的步骤以调用方的权限运行';
      } else if (writes && !check[i]) {
        why = job.isComposite || !job.tokenWrites
            ? '它读了能写东西的 secret（${s.secrets.where((String x) => !kCiReadOnlySecrets.contains(x)).join(', ')}）'
            : '这个 job 的 token 有写权限（permissions ${job.permissions ?? '未写 = 仓库默认 write'}）';
      } else if (runsAfterFailure && (!check[i] || writes)) {
        why = '它在前面失败后照跑（${_cond(s.condition)}）';
      }
      if (why != null) {
        out.add(
          '「${s.name}」没在自己的 env 里声明 $kCiEffectEnv（$why）：'
          '写 publish / deploy / store / notify，或 none（在失败后照跑的步骤只能是 none）',
        );
      }
    } else if (declared == CiEffect.none) {
      if (inner != null) {
        out.add(
          '「${s.name}」声明 $kCiEffectEnv: none，但它调用的 composite action 里有声明 '
          '${inner.name} 的步骤（按这次的 inputs 能跑到）',
        );
      }
      if (s.uses != null && kCiEffectActions.any(s.uses!.startsWith)) {
        out.add(
          '「${s.name}」声明 $kCiEffectEnv: none，但 ${s.uses} 本身就是发布 / 部署 / 写缓存',
        );
      }
      if ((s.uses ?? '').startsWith('actions/upload-artifact@') &&
          published.any(
            (RegExp p) => p.hasMatch(s.inputs['name'] ?? 'artifact'),
          )) {
        out.add(
          '「${s.name}」声明 $kCiEffectEnv: none，但它上传的 artifact 被本 workflow 的发布 job '
          '下载去发：它是 store',
        );
      }
    }
    if (declared != null && declared != CiEffect.none && runsAfterFailure) {
      out.add(
        '有副作用（${declared.name}）的步骤「${s.name}」在前面失败后照跑（${_cond(s.condition)}）：'
        '检查红了它也会发布 / 部署 / 入库。写成 `\${{ success() && … }}`',
      );
    }
    final CiEffect? e = effect[i];
    if (e != null &&
        st != CiStatus.success &&
        st != CiStatus.failure &&
        !(runsAfterFailure && declared != null)) {
      out.add(
        '有副作用（${e.name}）的步骤「${s.name}」没把 success() 写成 if 的顶层合取项'
        '（${_cond(s.condition)}）：它必须声明前面全部步骤（含全部检查）都成功才跑',
      );
    }

    // Rule 5.
    if (isCiDiagnosticStep(s) && !s.continueOnError) {
      out.add(
        '「${s.name}」声明 $kCiRoleEnv: diagnostic 却没写 continue-on-error: true：'
        '它红了会挡后面的步骤，那它就是检查，不是诊断',
      );
    }
    if (jobHasEffect &&
        check[i] &&
        s.continueOnError &&
        !_gatesEveryEffect(steps, indexOfId, effect, i)) {
      out.add(
        '检查「${s.name}」是 continue-on-error，而这个 job 有副作用步骤：它红了也照样发布。'
        '要么去掉 continue-on-error，要么它只是诊断、声明 $kCiRoleEnv: diagnostic',
      );
    }
  }

  // Rule 7 (job level).
  if (!job.isComposite && jobHasEffect) {
    final CiStatus? js = ciStatusOf(job.condition);
    if (js == null) {
      out.add('job 的 if（`${job.condition}`）里状态函数不是顶层 && 合取项：上游失败后它跑不跑说不清');
    } else if (js == CiStatus.runs) {
      final List<String> parts = ciConditionConjuncts(job.condition!);
      for (final String need in job.needs) {
        final bool named = parts.any(
          (String p) =>
              !_statusCall.hasMatch(p) &&
              RegExp('needs\\.${RegExp.escape(need)}\\.result\\b').hasMatch(p),
        );
        if (!named) {
          out.add(
            '有副作用的 job 用 ${job.condition!.contains('always()') ? 'always()' : '!cancelled()'} '
            '在上游失败后照跑，却没在 if 的顶层合取项里写 needs.$need.result 的条件：'
            '$need 红了它照样发布',
          );
        }
      }
    }
  }

  // Rule 6.
  final Set<String> deployIds = <String>{
    for (int i = 0; i < steps.length; i++)
      if (steps[i].id != null &&
          (effect[i] == CiEffect.publish || effect[i] == CiEffect.deploy))
        steps[i].id!,
  };
  for (int e = 0; e < steps.length; e++) {
    if (effect[e] == null) continue;
    for (int c = e + 1; c < steps.length; c++) {
      if (!check[c]) continue;
      if (_namesTransitively(steps, indexOfId, c, deployIds)) continue;
      out.add(
        '检查「${steps[c].name}」排在有副作用（${effect[e]!.name}）的「${steps[e].name}」之后：'
        '它红的时候东西已经发出去 / 入库了。把副作用挪到本 job 全部检查之后',
      );
    }
  }

  final List<int> checks = <int>[
    for (int i = 0; i < steps.length; i++)
      if (check[i]) i,
  ];
  if (checks.length < 2) return out;

  // Rule 2.
  for (final int i in checks) {
    final CiStep s = steps[i];
    final CiStatus? st = status[i];
    if (st == CiStatus.failure || st == null) continue;
    if (st != CiStatus.runs) {
      out.add(
        '检查步骤「${s.name}」没有显式依赖条件：它的 if 是 ${_cond(s.condition)}，前面任何一步红'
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

  // Rule 3. masks(c, x): step x is skipped whenever check c fails, without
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
    } else if (effect[x] == CiEffect.publish || effect[x] == CiEffect.deploy) {
      // Verifying a deploy needs the deploy, which needs everything.
      result = false;
    } else {
      switch (status[x]) {
        case CiStatus.implicit:
        case CiStatus.success:
          result = true;
        case CiStatus.failure:
        case CiStatus.cancelled:
        case null:
          result = false;
        case CiStatus.runs:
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
        '依赖前者：它（或它点名的前序步骤）挂在 success()（显式或隐式）上',
      );
    }
  }
  return out;
}

/// Whether every side effect of the job names step [check] (through
/// `steps.<id>.outcome == 'success'`, directly or through the steps it
/// names): then its red stops them even though it is `continue-on-error`.
bool _gatesEveryEffect(
  List<CiStep> steps,
  Map<String, int> indexOfId,
  List<CiEffect?> effect,
  int check,
) {
  final String? id = steps[check].id;
  if (id == null) return false;
  for (int e = 0; e < steps.length; e++) {
    if (effect[e] == null) continue;
    if (!_namesTransitively(steps, indexOfId, e, <String>{id})) return false;
  }
  return true;
}

/// Whether step [at] names (through `steps.<id>.outcome == 'success'`,
/// directly or through the steps it names) one of [ids].
bool _namesTransitively(
  List<CiStep> steps,
  Map<String, int> indexOfId,
  int at,
  Set<String> ids,
) {
  final Set<int> seen = <int>{};
  final List<int> todo = <int>[at];
  while (todo.isNotEmpty) {
    final int x = todo.removeLast();
    if (!seen.add(x)) continue;
    for (final String ref in ciSuccessRefsOf(steps[x].condition)) {
      if (ids.contains(ref)) return true;
      final int? i = indexOfId[ref];
      if (i != null && i < x) todo.add(i);
    }
  }
  return false;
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
