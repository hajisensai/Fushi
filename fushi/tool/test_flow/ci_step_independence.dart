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
// Side effects are declared, and a declaration is held to what the step can
// do. A step says what it changes outside the run in its own `env:` (never
// the job's / workflow's): `FUSHI_CI_EFFECT: publish | deploy | sign | store
// | cache | notify | report | read | none` ([CiEffect]).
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
//    exception: a declared `publish` / `deploy` / `sign` step. What verifies
//    it (a smoke test, a notarization check) needs it, and it rightly needs
//    every earlier step.
// 4. Declarations. A step must declare when
//    - it is not a check and its job can write (the job token has a write
//      scope, or the step holds a write credential: a secret outside
//      [kCiReadOnlySecrets], the whole secrets context or a dynamic
//      `secrets[...]`, or the job token while it can write. The token is
//      held when named (`github.token` / `GITHUB_TOKEN`), by every step
//      that runs code in the workspace after a checkout without
//      `persist-credentials: false` (a run step, a local-action call, an
//      action that runs its caller's script: the token stays in
//      `.git/config`), and by a call to any action not of this repo that
//      [kCiTokenFreeActions] does not list (its token input defaults to the
//      job token). A credential a step writes into `$GITHUB_ENV` /
//      `$GITHUB_OUTPUT` / git config is held by every step after it);
//    - it is a step of a composite action and not a check (a composite runs
//      with whatever its caller can write);
//    - it runs after a failure (`always()` / `!cancelled()`) and is not a
//      check, or is a check of a job that can write;
//    - it calls an action that writes ([kCiWritingActions]), or a composite
//      action with a declared effect inside (its own declaration must not be
//      `none` then).
//    What it may declare:
//    - a step that holds a write credential and is not a check never
//      declares `none`;
//    - a step whose command is a check ([kCiCheckCommand]) declares nothing
//      or `none`: a check that also ships is two steps;
//    - `publish` / `deploy` / `sign` / `store` / `notify` have `success()`
//      (or `failure()`: a rollback) as a top-level conjunct;
//    - `cache` is only an input-addressed cache save ([kCiCacheActions]):
//      it runs after failures (`!cancelled()`), names the step that produced
//      what it stores (one whose outputs its path reads or whose text names
//      the path, else declared in `FUSHI_CI_CACHE_PRODUCER`), and names
//      every check that names that step (the
//      product's own verification), all before it. A red elsewhere in the
//      job does not stop it: what it stores is fixed by its inputs, and the
//      next run (a PR re-push) reuses it instead of rebuilding;
//    - `report` writes only this run's own status (the debug pulse): it runs
//      after failures (`always()` / `!cancelled()` / `failure()`) and no
//      check names it;
//    - `read` holds a write credential and only reads with it; a step
//      without one declares `none`.
//    `sign`, `report`, `read` and the diagnostic role step outside the
//    check rules by their own word; the guard keeps every one of them in a ratchet
//    snapshot ([ciDeclaredRoleInventory]), so a new one is a reviewed edit.
// 5. A job with a side effect gates on its checks: none of its checks is
//    `continue-on-error` (anything but a literal `false`: `${{ true }}` and
//    `${{ matrix.x }}` can be true), unless every side effect of the job
//    names it (its red stops them all by the effect's own condition). A step
//    that reports without gating declares `FUSHI_CI_ROLE: diagnostic`, is
//    `continue-on-error: true`, and is not a check.
// 6. Checks do not trail a side effect of their job: a check after a step
//    with a declared effect would find a red only after it was shipped /
//    stored. The exception is the check that names a `publish` / `deploy` /
//    `sign` step (it verifies what was shipped / signed). A `cache` only
//    needs the checks that verify its product before it (rule 4).
// 7. Jobs. A job with a side effect that runs after an upstream failure (a
//    job-level `always()` / `!cancelled()`) proves, for every job it needs,
//    that the upstream's failure stops it: a top-level conjunct of its `if:`
//    whose every `||` branch holds `needs.<job>.result == 'success'`,
//    `needs.<job>.result == 'skipped'` beside terms that negate a top-level
//    conjunct of that job's own `if:` (a skip it was told to make, never a
//    red), or `needs.<job>.outputs.<o> == …` where `<o>` reads
//    the outcome of a `success()` store / publish step of that job (the
//    upload it consumes, named). A `!=` on `needs.<job>.result` proves
//    nothing (`!= 'cancelled'` is true on failure) and is a violation.
//    Per-artifact gating is the other proof: the job reads nothing of that
//    upstream but its artifacts, and every download of them is gated so.
// 8. Every `steps.<id>` an `if:` names is an earlier step of the same job.
// 9. A job that publishes / deploys needs (transitively) every job of its
//    workflow that runs a check, or consumes only artifacts: it checks out
//    nothing, and every artifact it downloads is a `success()` store upload
//    (rule 6 puts that after all checks of its job). No job with a side
//    effect needs (transitively) a job that runs a check under job-level
//    `continue-on-error`: a failed one reports `needs.<job>.result ==
//    'success'` (actions/runner#1161).
// 10. Least privilege. A job whose token can write has at least one
//    `publish` / `deploy` / `store` / `notify` / `report` step that holds
//    the token; otherwise its `permissions:` drop to read.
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
  /// Ships what the run built: a GitHub Release, a manifest, a branch push,
  /// an image push (and the registry login that holds the push credential).
  publish,

  /// Changes a live service (a Worker, Pages, a database, an R2 bucket).
  deploy,

  /// Hands a build to an external signing / notarization service (the Apple
  /// notary): leaves a record there, ships nothing.
  sign,

  /// Writes repository / CI state that other runs or this run's publish
  /// read: a workflow artifact a publish job ships, the run list (cancel),
  /// caches it deletes, a workflow it re-enables.
  store,

  /// Saves an input-addressed build cache ([kCiCacheActions]): what it
  /// stores is fixed by its inputs, so it is saved as soon as the checks that
  /// verify the product are green, whatever else the job finds.
  cache,

  /// Tells someone outside the run about its product (an issue comment that
  /// says "released in …").
  notify,

  /// Writes only this run's own status where others can read it (the debug
  /// pulse): runs after failures, and no check depends on it.
  report,

  /// Holds a credential that can write and only reads with it (the native
  /// artifact store's cross-run lookup, a ledger read, a token check).
  /// Nothing proves it only reads, so the guard ratchets every one.
  read,

  /// Nothing outside the run depends on it: setup, logs, run-local
  /// artifacts.
  none,
}

/// Effects a red check must stop: the job gates on its checks for them
/// (rules 4–7).
const Set<CiEffect> _gating = <CiEffect>{
  CiEffect.publish,
  CiEffect.deploy,
  CiEffect.sign,
  CiEffect.store,
  CiEffect.notify,
};

/// Effects whose verification needs them: a check after one that names it
/// verifies what was shipped / signed (rules 3 and 6).
const Set<CiEffect> _verified = <CiEffect>{
  CiEffect.publish,
  CiEffect.deploy,
  CiEffect.sign,
};

/// Effects that put the run's product in front of users (rule 9).
const Set<CiEffect> _shipping = <CiEffect>{CiEffect.publish, CiEffect.deploy};

/// The effects that write with the job token (rule 10: a job whose token can
/// write has at least one step of these holding it).
const Set<CiEffect> _tokenWrites = <CiEffect>{
  CiEffect.publish,
  CiEffect.deploy,
  CiEffect.store,
  CiEffect.notify,
  CiEffect.report,
};

/// Secrets that grant no write anywhere: keys baked into the app build and
/// signing material (signing changes nothing outside the run; shipping the
/// signed file is the publish step's effect). Any other secret is a write
/// credential; `GITHUB_TOKEN` is one when the job token can write.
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

/// The input-addressed cache saves, the only steps that may declare `cache`:
/// the native artifact store in `save` mode (its name is the hash of its
/// inputs) and `actions/cache/save` (keyed by its inputs).
const List<String> kCiCacheActions = <String>[
  './.github/actions/native-artifact-store',
  'actions/cache/save@',
];

bool _isCacheSave(CiStep step) {
  final String uses = step.uses ?? '';
  if (uses.startsWith('actions/cache/save@')) return true;
  return uses == kCiCacheActions.first && step.inputs['mode'] == 'save';
}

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

/// Whether [step]'s own commands run a check ([kCiCheckCommand]).
bool _runsCheckCommand(CiStep step) =>
    _commandLines(step).any(kCiCheckCommand.hasMatch);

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
/// side effect is not a check (rule 4 forbids the latter for a check
/// command).
bool isCiCheckStep(
  CiStep step, {
  Map<String, CiJob> actions = const <String, CiJob>{},
}) {
  if (isCiDiagnosticStep(step)) return false;
  final CiEffect? declared = ciDeclaredEffectOf(step);
  if (declared != null && declared != CiEffect.none) return false;
  if (_runsCheckCommand(step)) return true;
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

/// The effect [step] (a step inside a composite) passes to its caller: its
/// declaration, else what it calls. `read` stays inside: the composite holds
/// the caller's token by construction, and reading with it changes nothing.
CiEffect? _effectThrough(CiStep step, Map<String, CiJob> actions) {
  final CiEffect? declared = ciDeclaredEffectOf(step);
  if (declared == CiEffect.read) return null;
  if (declared != null && declared != CiEffect.none) return declared;
  return _innerEffectOf(step, actions);
}

/// The artifact names (as patterns) that a job of [workflow] that ships or
/// notifies downloads: the artifacts its publish ships. A download without
/// a name or pattern takes every artifact of the run.
List<RegExp> ciPublishedArtifacts(
  CiWorkflow workflow,
  Map<String, CiJob> actions,
) {
  final List<RegExp> out = <RegExp>[];
  for (final CiJob j in workflow.jobs) {
    if (!j.sequence.any((CiStep s) {
      final CiEffect? e = ciEffectOf(s, actions: actions);
      return e == CiEffect.publish ||
          e == CiEffect.deploy ||
          e == CiEffect.notify;
    })) {
      continue;
    }
    for (final CiStep s in j.sequence) {
      final RegExp? p = _downloadPattern(s);
      if (p != null) out.add(p);
    }
  }
  return out;
}

/// What a `download-artifact` step takes, as a RegExp over artifact names;
/// null for any other step.
RegExp? _downloadPattern(CiStep step) {
  if (!(step.uses ?? '').startsWith('actions/download-artifact@')) {
    return null;
  }
  final String? pattern = step.inputs['name'] ?? step.inputs['pattern'];
  return pattern == null ? RegExp('') : _artifactPattern(pattern);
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

/// The `upload-artifact` steps of [job] whose artifact [download] takes.
List<CiStep> _uploadsTakenBy(RegExp download, CiJob job) => <CiStep>[
  for (final CiStep s in job.sequence)
    if ((s.uses ?? '').startsWith('actions/upload-artifact@') &&
        download.hasMatch(s.inputs['name'] ?? 'artifact'))
      s,
];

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

/// [expression] split on top-level [op] (`&&` / `||`) after its `${{ }}`
/// wrapper and enclosing parentheses are removed.
List<String> _splitOn(String expression, String op) {
  final String c = _unwrap(expression);
  final List<String> out = <String>[];
  int depth = 0;
  bool quoted = false;
  int start = 0;
  for (int i = 0; i < c.length; i++) {
    final String ch = c[i];
    if (ch == "'") quoted = !quoted;
    if (quoted) continue;
    if (ch == '(') depth++;
    if (ch == ')') depth--;
    if (depth == 0 && c.startsWith(op, i)) {
      out.add(c.substring(start, i).trim());
      start = i + op.length;
      i += op.length - 1;
    }
  }
  out.add(c.substring(start).trim());
  return <String>[
    for (final String part in out)
      if (part.isNotEmpty) part,
  ];
}

/// [expression] without its `${{ }}` wrapper and the parentheses that
/// enclose all of it.
String _unwrap(String expression) {
  String c = expression.trim();
  if (c.startsWith(r'${{') && c.endsWith('}}')) {
    c = c.substring(3, c.length - 2).trim();
  }
  while (c.startsWith('(') && _closing(c) == c.length - 1) {
    c = c.substring(1, c.length - 1).trim();
  }
  return c;
}

/// The index of the parenthesis that closes the one [c] starts with.
int _closing(String c) {
  int depth = 0;
  bool quoted = false;
  for (int i = 0; i < c.length; i++) {
    if (c[i] == "'") quoted = !quoted;
    if (quoted) continue;
    if (c[i] == '(') depth++;
    if (c[i] == ')' && --depth == 0) return i;
  }
  return -1;
}

final RegExp _stepRef = RegExp(r'steps\.([A-Za-z0-9_-]+)\.');
final RegExp _successRef = RegExp(
  r"steps\.([A-Za-z0-9_-]+)\.(outcome|conclusion)\s*==\s*'success'",
);
final RegExp _outcomeRef = RegExp(
  r"steps\.([A-Za-z0-9_-]+)\.outcome\s*==\s*'success'",
);
final RegExp _tokenRef = RegExp(r'\bgithub\.token\b|\bsecrets\.GITHUB_TOKEN\b');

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

/// The step ids [condition] requires to have succeeded before
/// `continue-on-error` (`outcome`, not `conclusion`).
Set<String> _outcomeRefsOf(String? condition) => <String>{
  if (condition != null)
    for (final RegExpMatch m in _outcomeRef.allMatches(condition)) m.group(1)!,
};

/// An action [kCiTokenFreeActions] lists: why it does not write with the
/// job token, and whether it runs a script its caller hands it.
class CiTokenFreeAction {
  const CiTokenFreeAction(this.why, {this.runsCallerScript = false});

  /// Why the action itself never writes with the job token.
  final String why;

  /// It runs a script the caller hands it (`with: script:`): that script
  /// sees the workspace like a run step does, so a token a checkout left in
  /// `.git/config` reaches it ([_ambientTokenOf]).
  final bool runsCallerScript;
}

/// Actions (by `uses:` prefix) known not to write with the job token they
/// could read. A step of a job that can write which calls any other action
/// not of this repo holds the token (an action reads `github.token` without
/// the workflow naming it: `actions/github-script`,
/// `softprops/action-gh-release`, `actions/deploy-pages` default their token
/// input to it). The guard keeps a snapshot of the keys and their
/// [CiTokenFreeAction.runsCallerScript]: changing either is a reviewed edit.
const Map<String, CiTokenFreeAction> kCiTokenFreeActions =
    <String, CiTokenFreeAction>{
      'actions/checkout@': CiTokenFreeAction(
        '只用 token 拉代码；持久化进 .git/config 的凭据按「checkout 持久化」另算',
      ),
      'actions/cache@': CiTokenFreeAction(
        '读写 Actions 缓存用的是 runner 的 ACTIONS_RUNTIME_TOKEN，不是 job token',
      ),
      'actions/cache/restore@': CiTokenFreeAction('同上，只读缓存'),
      'actions/upload-artifact@': CiTokenFreeAction(
        '上传 run artifact 用 ACTIONS_RUNTIME_TOKEN',
      ),
      'actions/download-artifact@': CiTokenFreeAction(
        '只下载；没传 github-token 时用 ACTIONS_RUNTIME_TOKEN',
      ),
      'actions/upload-pages-artifact@': CiTokenFreeAction(
        '只打包成 run artifact，部署是 deploy-pages',
      ),
      'actions/setup-java@': CiTokenFreeAction('只装工具链'),
      'actions/setup-node@': CiTokenFreeAction('token 只用来读 node-versions 清单'),
      'actions/setup-python@': CiTokenFreeAction(
        'token 只用来读 python-versions 清单',
      ),
      'dart-lang/setup-dart@': CiTokenFreeAction('只装 SDK'),
      'subosito/flutter-action@': CiTokenFreeAction('只装 SDK（不读 token）'),
      'dtolnay/rust-toolchain@': CiTokenFreeAction('只跑 rustup'),
      'Swatinem/rust-cache@': CiTokenFreeAction(
        '走 actions/cache，用 ACTIONS_RUNTIME_TOKEN',
      ),
      'taiki-e/install-action@': CiTokenFreeAction('只下载工具；token 只用来读 release'),
      'msys2/setup-msys2@': CiTokenFreeAction('只装 MSYS2'),
      'reactivecircus/android-emulator-runner@': CiTokenFreeAction(
        '自己不拿 token；但它在工作区里跑调用方 with.script 给的脚本',
        runsCallerScript: true,
      ),
      'docker/login-action@': CiTokenFreeAction('只用 with 里显式传的凭据（显式引用另算）'),
    };

/// The token credential [step] holds through no reference of its own, or
/// null, in a job whose token can write (a composite: its caller's):
/// - a call to an action not of this repo that [kCiTokenFreeActions] does
///   not list;
/// - after a checkout that left the token in `.git/config` (no
///   `persist-credentials: false`): every step that runs code in the
///   workspace (a run step, a local-action call, a `docker://` image, a
///   listed action that runs its caller's script).
String? _ambientTokenOf(CiJob job, CiStep step) {
  if (!job.isComposite && !job.tokenWrites) return null;
  final String? uses = step.uses;
  if (uses != null &&
      _localAction(step) == null &&
      !uses.startsWith('docker://')) {
    CiTokenFreeAction? listed;
    for (final MapEntry<String, CiTokenFreeAction> e
        in kCiTokenFreeActions.entries) {
      if (uses.startsWith(e.key)) listed = e.value;
    }
    if (listed == null) return 'github.token（$uses 默认拿 job token）';
    if (!listed.runsCallerScript) return null;
  }
  for (final CiStep s in job.sequence) {
    if (identical(s, step)) break;
    if ((s.uses ?? '').startsWith('actions/checkout@') &&
        s.inputs['persist-credentials'] != 'false') {
      return 'github.token（「${s.name}」没写 persist-credentials: false，'
          'token 留在 .git/config）';
    }
  }
  return null;
}

/// A script line that persists a value past its step: into `$GITHUB_ENV` /
/// `$GITHUB_OUTPUT` (later steps' environment / `steps.<id>.outputs`) or
/// `.git/config` (`git config`, `git remote add|set-url`).
final RegExp _persistSink = RegExp(
  r'GITHUB_ENV|GITHUB_OUTPUT|\bgit\b.*\b(config|remote\s+(add|set-url))\b',
);

/// The write credentials [text] names: write secrets, and `github.token`
/// when the job token can write.
List<String> _namedCredentialsOf(CiJob job, Iterable<String> text) {
  final List<String> t = text.toList();
  return <String>[
    ...ciSecretsIn(t).where(
      (String s) => s != 'GITHUB_TOKEN' && !kCiReadOnlySecrets.contains(s),
    ),
    if ((job.isComposite || job.tokenWrites) && t.any(_tokenRef.hasMatch))
      'github.token',
  ];
}

/// The write credentials [step]'s script persists for the steps after it
/// ([_persistSink]): a sink line that names a credential itself, or names an
/// env var of the step that holds one (`$T`, `${T}`, `$env:T`).
List<String> _leakedCredentialsOf(CiJob job, CiStep step) {
  final Map<String, List<String>> vars = <String, List<String>>{
    for (final MapEntry<String, String> e in step.env.entries)
      if (_namedCredentialsOf(job, <String>[e.value]).isNotEmpty)
        e.key: _namedCredentialsOf(job, <String>[e.value]),
  };
  final Set<String> out = <String>{};
  for (final String line in step.script) {
    if (!_persistSink.hasMatch(line)) continue;
    out.addAll(_namedCredentialsOf(job, <String>[line]));
    for (final MapEntry<String, List<String>> v in vars.entries) {
      final String n = RegExp.escape(v.key);
      if (RegExp(r'\$\{?' + n + r'\b|\$env:' + n + r'\b').hasMatch(line)) {
        out.addAll(v.value);
      }
    }
  }
  return out.toList();
}

/// Whether [step] holds a credential that can write: a secret outside
/// [kCiReadOnlySecrets], or the job token when it can write (a composite's
/// token is its caller's, so it can): named (`github.token`,
/// `secrets.GITHUB_TOKEN`), ambient ([_ambientTokenOf]), or persisted for
/// it by an earlier step ([_leakedCredentialsOf]).
bool ciHoldsWriteCredential(CiJob job, CiStep step) =>
    _credentialsOf(job, step).isNotEmpty;

/// The write credentials [step] holds, by name (`github.token…` for the
/// job token).
List<String> _credentialsOf(CiJob job, CiStep step) {
  final List<String> named = _namedCredentialsOf(job, <String>[
    ...step.script,
    ...step.env.values,
    ...step.inputs.values,
  ]);
  final String? ambient = _ambientTokenOf(job, step);
  return <String>[
    ...step.secrets.where(
      (String s) => s != 'GITHUB_TOKEN' && !kCiReadOnlySecrets.contains(s),
    ),
    if (named.contains('github.token'))
      'github.token'
    else if (ambient != null)
      ambient,
    for (final CiStep earlier in job.sequence.takeWhile(
      (CiStep s) => !identical(s, step),
    ))
      for (final String c in _leakedCredentialsOf(job, earlier))
        '$c（「${earlier.name}」把它写进了 \$GITHUB_ENV / \$GITHUB_OUTPUT / git config）',
  ];
}

/// Whether [step] holds the job token (named or ambient).
bool _holdsToken(CiJob job, CiStep step) =>
    _credentialsOf(job, step).any((String c) => c.startsWith('github.token'));

/// Whether a step of [job] can write outside the run: the job token has a
/// write scope, or [step] holds a write credential.
bool ciCanWrite(CiJob job, CiStep step) =>
    (!job.isComposite && job.tokenWrites) || ciHoldsWriteCredential(job, step);

String _cond(String? c) => c == null ? '隐式 success()' : '`$c`';

/// What is wrong with [job] by this file's rules; empty when nothing is.
/// [actions]: the composite actions, by directory name. [published]: the
/// workflow artifacts a job that ships downloads ([ciPublishedArtifacts]).
/// [jobs]: the jobs of its workflow, by id (rule 7 reads what it needs).
List<String> ciIndependenceViolations(
  CiJob job, {
  Map<String, CiJob> actions = const <String, CiJob>{},
  List<RegExp> published = const <RegExp>[],
  Map<String, CiJob> jobs = const <String, CiJob>{},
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
  final bool jobHasEffect = effect.any(_gating.contains);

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
    final bool credential = ciHoldsWriteCredential(job, s);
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
        why = credential
            ? '它持有能写的凭据（${_credentialsOf(job, s).join(', ')}）'
            : '这个 job 的 token 有写权限（permissions ${job.permissions ?? '未写 = 仓库默认 write'}）';
      } else if (runsAfterFailure && (!check[i] || writes)) {
        why = '它在前面失败后照跑（${_cond(s.condition)}）';
      }
      if (why != null) {
        out.add(
          '「${s.name}」没在自己的 env 里声明 $kCiEffectEnv（$why）：'
          '按它实际做的写 ${CiEffect.values.map((CiEffect e) => e.name).join(' / ')}',
        );
      }
    } else if (declared == CiEffect.none || declared == CiEffect.read) {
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
      if (declared == CiEffect.none && credential && !check[i]) {
        out.add(
          '「${s.name}」持有能写的凭据（${_credentialsOf(job, s).join('；')}）'
          '却声明 $kCiEffectEnv: none：按它能做的归类，'
          '或只给它判断「配没配」的布尔值（`secrets.X != \'\'`）',
        );
      }
    }
    if (declared != null && declared != CiEffect.none && _runsCheckCommand(s)) {
      out.add(
        '「${s.name}」跑的是检查命令却声明 $kCiEffectEnv: ${declared.name}：声明副作用的步骤'
        '不算检查，它的结论就没人管了。检查和发布拆成两步',
      );
    }
    if (declared == CiEffect.read && !credential) {
      out.add(
        '「${s.name}」声明 read，但它不持有能写的凭据：read 只给「拿着写凭据、只用来读」的步骤，'
        '别的写 none',
      );
    }
    if (declared == CiEffect.cache && !_isCacheSave(s)) {
      out.add(
        '「${s.name}」声明 cache，但它不是按输入寻址的缓存入库'
        '（${kCiCacheActions.join(' / ')} 的 save）：cache 只给这两种',
      );
    }
    if (declared == CiEffect.report) {
      if (st != CiStatus.runs && st != CiStatus.failure) {
        out.add(
          'report 步骤「${s.name}」的 if 是 ${_cond(s.condition)}：report 只写本 run 的状态，'
          '只许挂 always() / !cancelled() / failure()',
        );
      }
      final String? id = s.id;
      for (int c = 0; c < steps.length; c++) {
        if (!check[c] || id == null) continue;
        if (ciStepRefsOf(steps[c].condition).contains(id) ||
            _namesTransitively(steps, indexOfId, c, <String>{id})) {
          out.add(
            '检查「${steps[c].name}」点名了 report 步骤「${s.name}」：report 不许有检查依赖它',
          );
        }
      }
    }
    final CiEffect? e = effect[i];
    if (_gating.contains(declared) && runsAfterFailure) {
      out.add(
        '有副作用（${declared!.name}）的步骤「${s.name}」在前面失败后照跑（${_cond(s.condition)}）：'
        '检查红了它也会发布 / 部署 / 入库。写成 `\${{ success() && … }}`',
      );
    }
    if (_gating.contains(e) &&
        st != CiStatus.success &&
        st != CiStatus.failure &&
        !(runsAfterFailure && declared != null)) {
      out.add(
        '有副作用（${e!.name}）的步骤「${s.name}」没把 success() 写成 if 的顶层合取项'
        '（${_cond(s.condition)}）：它必须声明前面全部步骤（含全部检查）都成功才跑',
      );
    }
    if (declared == CiEffect.cache) {
      out.addAll(_cacheViolations(steps, indexOfId, check, status, i));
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
        '检查「${s.name}」是 continue-on-error（除字面量 false 外都可能为真），而这个 job '
        '有副作用步骤：它红了也照样发布。要么去掉 continue-on-error，要么它只是诊断、'
        '声明 $kCiRoleEnv: diagnostic',
      );
    }
  }

  // Rule 7 (job level).
  if (!job.isComposite && jobHasEffect) {
    out.addAll(_needsViolations(job, jobs, actions));
  }

  // Rule 10: least privilege.
  if (!job.isComposite && job.tokenWrites && steps.isNotEmpty) {
    final bool usesWrite = <int>[for (int i = 0; i < steps.length; i++) i].any(
      (int i) => _tokenWrites.contains(effect[i]) && _holdsToken(job, steps[i]),
    );
    if (!usesWrite) {
      out.add(
        'job 的 token 能写（permissions ${job.permissions ?? '未写 = 仓库默认 write'}），'
        '却没有一个拿着 token 的 ${_tokenWrites.map((CiEffect e) => e.name).join(' / ')} '
        '步骤用到它：权限降到只读（`permissions: contents: read`，按需加 actions: read）',
      );
    }
  }

  // Rule 6.
  final Set<String> verifiedIds = <String>{
    for (int i = 0; i < steps.length; i++)
      if (steps[i].id != null && _verified.contains(effect[i])) steps[i].id!,
  };
  for (int e = 0; e < steps.length; e++) {
    if (!_gating.contains(effect[e])) continue;
    for (int c = e + 1; c < steps.length; c++) {
      if (!check[c]) continue;
      if (_namesTransitively(steps, indexOfId, c, verifiedIds)) continue;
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
    } else if (_verified.contains(effect[x])) {
      // Verifying a shipped / signed product needs it, which needs
      // everything before it.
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

/// On a `cache` step: the ids (comma-separated) of the steps that write its
/// `with.path` when nothing in the text shows it (a build script that writes
/// there without naming the path).
const String kCiCacheProducerEnv = 'FUSHI_CI_CACHE_PRODUCER';

/// Whether [producer] visibly writes what [cache] saves: the save's path
/// reads the producer's outputs, or the producer's script / inputs / env /
/// working directory name a literal part of that path.
bool _writesPath(CiStep producer, CiStep cache) {
  final String path = cache.inputs['path'] ?? '';
  final String? id = producer.id;
  if (id != null && path.contains('steps.$id.outputs.')) return true;
  String norm(String t) => t.replaceAll(r'\', '/');
  final String text = norm(
    <String>[
      ...producer.script,
      ...producer.inputs.values,
      ...producer.ownEnv.values,
      producer.workingDirectory ?? '',
    ].join('\n'),
  );
  for (final String line in path.split('\n')) {
    final String literal = norm(
      line.replaceAll(RegExp(r'\$\{\{.*?\}\}'), '').trim(),
    ).replaceFirst(RegExp(r'^\./|^/'), '');
    if (literal.isNotEmpty && text.contains(literal)) return true;
  }
  return false;
}

/// Rule 4 for the `cache` step at [k]: it runs after failures, names what
/// produced its content, and names every check that names a producer (the
/// product's verification), each of them before it.
List<String> _cacheViolations(
  List<CiStep> steps,
  Map<String, int> indexOfId,
  List<bool> check,
  List<CiStatus?> status,
  int k,
) {
  final CiStep cache = steps[k];
  final List<String> out = <String>[];
  if (status[k] != CiStatus.runs) {
    out.add(
      '缓存入库「${cache.name}」的 if 是 ${_cond(cache.condition)}：按输入寻址的缓存不挂整个 '
      "job 的 success()，写 `\${{ !cancelled() && steps.<产出步骤>.outcome == 'success' && "
      "steps.<校验它的检查>.outcome == 'success' && … }}`，本 job 别处红了照样入库，"
      '下次（PR 再推）直接复用',
    );
  }
  final Set<String> named = _outcomeRefsOf(cache.condition);
  // The producers: the named steps that do not themselves name another named
  // step (those are its verifiers).
  final Set<String> producers = <String>{
    for (final String id in named)
      if (indexOfId[id] != null &&
          indexOfId[id]! < k &&
          _outcomeRefsOf(
            steps[indexOfId[id]!].condition,
          ).intersection(named).isEmpty)
        id,
  };
  if (producers.isEmpty) {
    out.add(
      "缓存入库「${cache.name}」没点名产出它内容的步骤（steps.<id>.outcome == 'success'）："
      '产出红了也会把半成品入库',
    );
  }
  final Set<String> declared = <String>{
    for (final String id in (cache.ownEnv[kCiCacheProducerEnv] ?? '').split(
      ',',
    ))
      if (id.trim().isNotEmpty) id.trim(),
  };
  for (final String id in declared.difference(producers)) {
    out.add(
      '缓存入库「${cache.name}」的 $kCiCacheProducerEnv 写了 $id，但它不是 if 里点名的产出步骤',
    );
  }
  for (final String id in producers) {
    if (declared.contains(id) || _writesPath(steps[indexOfId[id]!], cache)) {
      continue;
    }
    out.add(
      '缓存入库「${cache.name}」点名的产出步骤 $id 看不出写了 with.path'
      '（path 不读它的 outputs，它的脚本 / 输入也不提这个路径）：点名真正写出内容的'
      '那一步；它经脚本间接写出时在入库步骤的 env 里写 $kCiCacheProducerEnv: $id',
    );
  }
  for (int c = 0; c < steps.length; c++) {
    if (!check[c] || c == k) continue;
    if (_outcomeRefsOf(steps[c].condition).intersection(producers).isEmpty) {
      continue;
    }
    if (c > k) {
      out.add(
        '检查「${steps[c].name}」校验缓存入库「${cache.name}」的产物，却排在入库之后：'
        '它红的时候东西已经入库了',
      );
    } else if (steps[c].id == null || !named.contains(steps[c].id)) {
      out.add(
        '缓存入库「${cache.name}」没点名校验它产物的检查「${steps[c].name}」'
        "（steps.<id>.outcome == 'success'）：检查红了照样入库",
      );
    }
  }
  return out;
}

final RegExp _needResultNotEqual = RegExp(
  r'needs\.([A-Za-z0-9_-]+)\.result\s*!=',
);
final RegExp _inputOrVar = RegExp(r'\b(inputs|vars)\.');

/// Rule 7 for [job]: when it runs after upstream failures, each job it
/// needs is proven to stop it on failure.
List<String> _needsViolations(
  CiJob job,
  Map<String, CiJob> jobs,
  Map<String, CiJob> actions,
) {
  final List<String> out = <String>[];
  final CiStatus? js = ciStatusOf(job.condition);
  if (js == null) {
    return <String>[
      'job 的 if（`${job.condition}`）里状态函数不是顶层 && 合取项：上游失败后它跑不跑说不清',
    ];
  }
  if (js != CiStatus.runs) return out;
  for (final RegExpMatch m in _needResultNotEqual.allMatches(job.condition!)) {
    out.add(
      '有副作用的 job 的 if 写了 `needs.${m.group(1)}.result !=`：不等于某个值证明不了上游没红'
      "（!= 'cancelled' 在 failure 时为真）。写 == 'success'",
    );
  }
  final List<String> parts = ciConditionConjuncts(job.condition!);
  for (final String need in job.needs) {
    final CiJob? upstream = jobs[need];
    if (parts.any((String p) => _gatesNeed(p, need, upstream))) continue;
    if (_gatesNeedPerArtifact(job, need, upstream)) continue;
    out.add(
      '有副作用的 job 用 ${job.condition!.contains('always()') ? 'always()' : '!cancelled()'} '
      '在上游失败后照跑，却证明不了 $need 红了它不跑：if 里要有一个顶层合取项，它的每个 || '
      "分支都含 needs.$need.result == 'success'、旁边的项是 $need 自身 if 某个顶层合取项"
      "取反的 == 'skipped'（有意跳过，不是红了），或点名 $need "
      '上传步骤的 needs.$need.outputs.<o>；或者只经 artifact 消费 $need、每个下载都这样门控',
    );
  }
  return out;
}

/// Whether the conjunct [part] is false whenever job [need] failed.
bool _gatesNeed(String part, String need, CiJob? upstream) {
  final String n = RegExp.escape(need);
  if (RegExp('needs\\.$n\\.result\\s*!=').hasMatch(part)) return false;
  return _splitOn(part, '||').every((String branch) {
    final List<String> terms = _splitOn(branch, '&&');
    for (final String t in terms) {
      if (RegExp("^needs\\.$n\\.result == 'success'\$").hasMatch(t)) {
        return true;
      }
      if (RegExp("^needs\\.$n\\.result == 'skipped'\$").hasMatch(t) &&
          upstream != null &&
          _provesIntendedSkip(<String>[
            for (final String o in terms)
              if (o != t) o,
          ], upstream)) {
        return true;
      }
      final RegExpMatch? out = RegExp(
        "^needs\\.$n\\.outputs\\.([A-Za-z0-9_-]+) == '[^']+'\$",
      ).firstMatch(t);
      if (out != null &&
          upstream != null &&
          _outputNamesGatedUpload(upstream, out.group(1)!)) {
        return true;
      }
    }
    return false;
  });
}

/// [e] with whitespace runs collapsed and redundant outer parentheses
/// removed.
String _canonical(String e) =>
    _unwrap(e.trim().replaceAll(RegExp(r'\s+'), ' '));

/// A comparison of one operand with a quoted literal (`a == 'x'`): its
/// negation flips the operator.
final RegExp _comparison = RegExp(r"^(\S+) (==|!=) ('[^']*')$");

/// Whether [e] is a single operand: no binary operator (`||`, `&&`, `==`,
/// `!=`, `<`, `>`) outside its parentheses and quoted strings, so a `!`
/// before it negates all of it.
bool _isOperand(String e) {
  int depth = 0;
  bool quoted = false;
  for (int i = 0; i < e.length; i++) {
    final String ch = e[i];
    if (ch == "'") quoted = !quoted;
    if (quoted) continue;
    if (ch == '(') depth++;
    if (ch == ')') depth--;
    if (depth != 0) continue;
    if ('|&<>'.contains(ch)) return false;
    if ((ch == '=' || ch == '!') && i + 1 < e.length && e[i + 1] == '=') {
      return false;
    }
  }
  return true;
}

/// Whether the terms [rest] of a `needs.X.result == 'skipped'` branch are
/// the negation of a top-level conjunct of [upstream]'s own `if`: then the
/// branch holds only when X was skipped on purpose, never when X went red
/// (an unrelated input test would let a red X through as `skipped` too).
/// Either a single term negates the conjunct (`!(C)` for `C`, `!C` only for
/// a single-operand `C` ([_isOperand]); `C`'s operand for `!(C)`;
/// `a != 'x'` for `a == 'x'` and back), or the conjunct is `!(A && B …)`
/// and the rest holds all of `A`, `B`, ….
bool _provesIntendedSkip(List<String> rest, CiJob upstream) {
  final String? c = upstream.condition;
  if (c == null || rest.isEmpty) return false;
  final Set<String> mine = <String>{for (final String r in rest) _canonical(r)};
  for (final String conjunct in ciConditionConjuncts(c)) {
    final String k = _canonical(conjunct);
    // `!k` negates k only when k is one operand: `!a || b` is `(!a) || b`.
    if (mine.contains(_canonical('!($k)')) ||
        (_isOperand(k) && mine.contains('!$k'))) {
      return true;
    }
    final RegExpMatch? cmp = _comparison.firstMatch(k);
    if (cmp != null &&
        mine.contains(
          '${cmp.group(1)} ${cmp.group(2) == '==' ? '!=' : '=='} ${cmp.group(3)}',
        )) {
      return true;
    }
    if (k.startsWith('!')) {
      final String inner = _canonical(k.substring(1));
      if (mine.contains(inner)) return true;
      final List<String> parts = _splitOn(inner, '&&');
      if (parts.length > 1 &&
          parts.every((String p) => mine.contains(_canonical(p)))) {
        return true;
      }
    }
  }
  return false;
}

/// Whether [upstream]'s output [name] reads the outcome of one of its
/// `success()` store / publish steps (what it set only when all its checks
/// were green).
bool _outputNamesGatedUpload(CiJob upstream, String name) {
  final String? value = upstream.outputs[name];
  if (value == null) return false;
  for (final RegExpMatch m in RegExp(
    r'steps\.([A-Za-z0-9_-]+)\.outcome\b',
  ).allMatches(value)) {
    for (final CiStep s in upstream.sequence) {
      if (s.id != m.group(1)) continue;
      final CiEffect? e = ciDeclaredEffectOf(s);
      if ((e == CiEffect.store || e == CiEffect.publish) &&
          ciStatusOf(s.condition) == CiStatus.success) {
        return true;
      }
    }
  }
  return false;
}

/// Whether [job] reads nothing of [need] but artifacts, and gates every
/// download of them on [need] (rule 7's per-artifact proof).
bool _gatesNeedPerArtifact(CiJob job, String need, CiJob? upstream) {
  if (upstream == null) return false;
  final RegExp outputs = RegExp('needs\\.${RegExp.escape(need)}\\.outputs\\.');
  bool any = false;
  for (final CiStep s in job.sequence) {
    if (<String>[
      s.condition ?? '',
      ...s.script,
      ...s.ownEnv.values,
      ...s.inputs.values,
    ].any(outputs.hasMatch)) {
      return false;
    }
    final RegExp? download = _downloadPattern(s);
    if (download == null || _uploadsTakenBy(download, upstream).isEmpty) {
      continue;
    }
    any = true;
    if (s.condition == null ||
        !ciConditionConjuncts(
          s.condition!,
        ).any((String p) => _gatesNeed(p, need, upstream))) {
      return false;
    }
  }
  return any && !outputs.hasMatch(job.condition ?? '');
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
    if (!_gating.contains(effect[e])) continue;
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

/// How rule 9 holds for a job that publishes / deploys.
enum CiShippingBasis {
  /// It needs (transitively) every job of its workflow that runs a check.
  needsAllChecks,

  /// It consumes only `success()` store artifacts (no checkout).
  artifactsOnly,

  /// Neither: a check job's red would not stop it.
  unproven,
}

/// The jobs of [workflow] that publish / deploy, with how rule 9 holds for
/// each.
Map<String, CiShippingBasis> ciShippingJobs(
  CiWorkflow workflow,
  Map<String, CiJob> actions,
) {
  final Set<String> checkJobs = _checkJobs(workflow, actions);
  return <String, CiShippingBasis>{
    for (final CiJob j in workflow.jobs)
      if (j.sequence.any(
        (CiStep s) => _shipping.contains(ciEffectOf(s, actions: actions)),
      ))
        j.id:
            checkJobs.difference(_needsClosure(j, workflow)).difference(
              <String>{j.id},
            ).isEmpty
            ? CiShippingBasis.needsAllChecks
            : _consumesOnlyArtifacts(j, workflow)
            ? CiShippingBasis.artifactsOnly
            : CiShippingBasis.unproven,
  };
}

Set<String> _checkJobs(
  CiWorkflow workflow,
  Map<String, CiJob> actions,
) => <String>{
  for (final CiJob j in workflow.jobs)
    if (j.sequence.any((CiStep s) => isCiCheckStep(s, actions: actions))) j.id,
};

/// The jobs [job] needs, directly or through the jobs it needs.
Set<String> _needsClosure(CiJob job, CiWorkflow workflow) {
  final Map<String, CiJob> byId = <String, CiJob>{
    for (final CiJob j in workflow.jobs) j.id: j,
  };
  final Set<String> closure = <String>{};
  final List<String> todo = <String>[...job.needs];
  while (todo.isNotEmpty) {
    final String n = todo.removeLast();
    if (closure.add(n)) todo.addAll(byId[n]?.needs ?? const <String>[]);
  }
  return closure;
}

/// Rule 9 for [workflow]: what its shipping jobs need, and what the jobs
/// with a side effect stand on.
List<String> ciWorkflowViolations(
  CiWorkflow workflow,
  Map<String, CiJob> actions,
) {
  final Map<String, CiJob> byId = <String, CiJob>{
    for (final CiJob j in workflow.jobs) j.id: j,
  };
  final Set<String> checkJobs = _checkJobs(workflow, actions);
  final List<String> out = <String>[];
  for (final CiJob j in workflow.jobs) {
    if (!j.sequence.any(
      (CiStep s) => _gating.contains(ciEffectOf(s, actions: actions)),
    )) {
      continue;
    }
    for (final String n in _needsClosure(j, workflow)) {
      final CiJob? up = byId[n];
      if (up != null && up.continueOnError && checkJobs.contains(n)) {
        out.add(
          '${j.id}: 有副作用，却依赖 job 级 continue-on-error 的检查 job $n：它红了 '
          "needs.$n.result 照样是 'success'（actions/runner#1161），挡不住发布",
        );
      }
    }
  }
  ciShippingJobs(workflow, actions).forEach((String id, CiShippingBasis b) {
    if (b != CiShippingBasis.unproven) return;
    final List<String> missing = (checkJobs.difference(
      _needsClosure(byId[id]!, workflow),
    )..remove(id)).toList()..sort();
    out.add(
      '$id: 发布 / 部署，却不（传递）needs 本 workflow 跑检查的 job '
      '${missing.join(', ')}，也不是只消费 artifact 的 job（不 checkout、只下载 '
      'success() 后上传的 store artifact）：那些检查红了它照样发',
    );
  });
  return out;
}

/// Whether [job] works only on artifacts of its run: it checks nothing out,
/// downloads at least one artifact, and each artifact it takes is uploaded
/// by a `success()` step that declares `store`.
bool _consumesOnlyArtifacts(CiJob job, CiWorkflow workflow) {
  bool any = false;
  for (final CiStep s in job.sequence) {
    if ((s.uses ?? '').startsWith('actions/checkout@')) return false;
    final RegExp? download = _downloadPattern(s);
    if (download == null) continue;
    final List<CiStep> taken = <CiStep>[
      for (final CiJob other in workflow.jobs)
        ..._uploadsTakenBy(download, other),
    ];
    if (taken.isEmpty) return false;
    for (final CiStep u in taken) {
      if (ciDeclaredEffectOf(u) != CiEffect.store ||
          ciStatusOf(u.condition) != CiStatus.success) {
        return false;
      }
    }
    any = true;
  }
  return any;
}

/// Every step that steps outside the check rules by its own word — a
/// diagnostic, a `report`, a `sign`, a `read` — as `<workflow>/<job>: <step>
/// [<role>]` / `actions/<name>: <step> [<role>]`. The guard holds it to a
/// snapshot: adding one is a reviewed edit.
Set<String> ciDeclaredRoleInventory(
  Map<String, CiWorkflow> workflows,
  Map<String, CiJob> actions,
) {
  final Set<String> out = <String>{};
  void scan(String where, CiJob job) {
    for (final CiStep s in job.sequence) {
      if (isCiDiagnosticStep(s)) out.add('$where: ${s.name} [diagnostic]');
      final CiEffect? e = ciDeclaredEffectOf(s);
      if (e == CiEffect.report || e == CiEffect.sign || e == CiEffect.read) {
        out.add('$where: ${s.name} [${e!.name}]');
      }
    }
  }

  for (final CiWorkflow w in workflows.values) {
    for (final CiJob j in w.jobs) {
      scan('${w.file}/${j.id}', j);
    }
  }
  for (final MapEntry<String, CiJob> a in actions.entries) {
    scan('actions/${a.key}', a.value);
  }
  return out;
}

/// Every violation in [workflows] and [actions], as `<workflow>/<job>:
/// <what>` / `actions/<name>: <what>`.
List<String> ciIndependenceViolationsOf(
  Map<String, CiWorkflow> workflows,
  Map<String, CiJob> actions,
) => <String>[
  for (final CiWorkflow w in workflows.values) ...<String>[
    for (final CiJob j in w.jobs)
      for (final String v in ciIndependenceViolations(
        j,
        actions: actions,
        published: ciPublishedArtifacts(w, actions),
        jobs: <String, CiJob>{for (final CiJob x in w.jobs) x.id: x},
      ))
        '${w.file}/${j.id}: $v',
    for (final String v in ciWorkflowViolations(w, actions)) '${w.file}/$v',
  ],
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
