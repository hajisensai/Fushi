// tests-for-changes: *
// (_expandGlob lists the step's directory for a CI command's glob; a step
// without `working-directory` runs at the repository root, so that listing is
// the root's own files -- files only, subdirectories do not change it.)
// The ledger between CI and tool/pre_push_check.dart: every job that runs on
// each push to a pull request, and for each of its `run:` steps whether a
// local run reproduces it (and as which pre-push step) or why it cannot.
//
// Why (2026-11-29): pre_push_check covered analyze, the affected tests and
// the JS suites, and nothing said what it left out. #4648 merged with Rust
// that `tool/rust_format.sh check` rejects; CI caught it only on
// develop, because no local step ran it and nobody knew that. With this
// ledger a CI gate is either wired into pre_push_check or listed here with
// the reason, and fushi/test/tools/pre_push_ci_gate_parity_guard_test.dart
// turns red when a workflow gains a job or a `run:` step this file does not
// account for (or loses one it still lists).
//
// A local gate runs when the workflow that owns its step would start for the
// changed files -- the workflow's own `paths` filter, read by
// ci_workflows.dart, not a copy of it.
import 'dart:io';

import 'ci_workflows.dart';
import 'git_bash.dart';

/// The steps of pre_push_check that reproduce a CI step, in the order a run
/// executes them inside their lane (pre_push_gate_plan.dart).
enum LocalGate {
  /// history-guard.yml: no pre-rewrite history on the branch.
  oldHistoryGuard,

  /// history-guard.yml: no script that would truncate a full clone.
  shallowFetchGuard,

  /// history-guard.yml: no baked-in secret tracked (tool/git_hooks/secret_guard.sh).
  trackedSecretsGuard,

  /// history-guard.yml: the regex guard's ledger and exemption table only grow
  /// with the criterion (tool/test_flow/regex_ledger_monotonic.dart).
  regexLedgerMonotonic,

  /// `bash tool/rust_format.sh check`.
  rustFormat,

  /// `bash tool/dart_format.sh check`.
  dartFormat,

  /// `node --test tool/claude_hooks/*.test.mjs tool/ci_queue.test.mjs
  /// tool/release_shard_sign.test.mjs`.
  claudeHookTests,

  /// tool/check_release_policy.ps1.
  releasePolicy,

  /// The `python3 …_test.py` unit tests of ci-config-gate (`tool/` and
  /// `.github/scripts/`, and ci/ios_sdk_test.py).
  toolPythonTests,

  /// services/leaderboard `npm test`.
  leaderboardWorkerTests,

  /// `node tools/browser-extension/scripts/sync-mirrors.mjs --check`: the
  /// extension source and its bundled asset mirror are byte-identical.
  extensionMirror,

  /// The affected app tests (enumeration guards, path-literal guards, direct
  /// importers, changed test files): pre_push_check's own selection.
  appTests,

  /// ci-config-gate's guard tests: every app test that names `.github/` or a
  /// root `tool/` path. Added to the app test selection.
  ciConfigGuardTests,

  /// Tests of the changed packages.
  packageTests,

  /// The golden tests (CI runs them on Windows; a local run on another host
  /// is skipped with a note).
  goldenTests,

  /// `bash tool/rust_test.sh <crate>` (quick profile) of every native gate
  /// workflow the change starts.
  nativeQuickRustTests,

  /// test/js (jsdom).
  jsBehaviorTests,

  /// tools/browser-extension and tools/popup `node --test`.
  extensionJsTests,

  /// `flutter analyze` in fushi/.
  flutterAnalyze,

  /// `dart analyze` of the changed pure Dart packages that mount fushi_lints.
  packageAnalyze,

  /// packages/fushi_lints/tool/ci_gate.sh against the merge base.
  fushiLintsGate,

  /// `bash tool/analyze_standalone.sh`: `dart analyze --fatal-infos` of the
  /// packages outside the root pub workspace (tool/pub_get_standalone.sh
  /// lists them), which neither `flutter analyze` nor the fushi_lints mounts
  /// see.
  standaloneAnalyze,
}

/// What a local run does about one CI `run:` step.
class GateCoverage {
  /// pre_push_check runs it as [gate]. With [onlyWithout] the step is one
  /// that provisions that directory (`npm ci` -> `node_modules`): its
  /// command runs only where the directory is missing. With [coveredBy] the
  /// step is left out when that workflow is due as well, because its step of
  /// the same gate checks a superset. With [hostBound] the verdict belongs
  /// to the job's host (reference images rendered there): a local run on
  /// another kind of host skips the step with a note. With
  /// [provisionsPackageTests] the step fetches an input the package tests
  /// load (the RWKV weights, red when missing by the tests' own rule): the
  /// [LocalGate.packageTests] gate runs its command lines, as written in the
  /// workflow, before the package tests, as the CI job does. The step's
  /// `if:` only reads CI's plan, which the local selection replaces.
  const GateCoverage.local(
    LocalGate this.gate, {
    this.onlyWithout,
    this.coveredBy,
    this.hostBound = false,
    this.provisionsPackageTests = false,
  }) : reason = null;

  /// It only exists to set the job up (pub get, patches, caches): nothing to
  /// reproduce.
  const GateCoverage.setup()
    : gate = null,
      reason = null,
      onlyWithout = null,
      coveredBy = null,
      hostBound = false,
      provisionsPackageTests = false;

  /// It stays on CI, for [reason].
  const GateCoverage.ciOnly(String this.reason)
    : gate = null,
      onlyWithout = null,
      coveredBy = null,
      hostBound = false,
      provisionsPackageTests = false;

  final LocalGate? gate;
  final String? reason;
  final String? onlyWithout;
  final String? coveredBy;
  final bool hostBound;
  final bool provisionsPackageTests;

  bool get isSetup => gate == null && reason == null;
}

const GateCoverage _setup = GateCoverage.setup();

const String _androidToolchain =
    'needs the Android NDK / Gradle release toolchain; Android changes add '
    '`gradlew :app:assembleRelease` by the repo rule (CLAUDE.md, 验证)';
const String _releaseRustTests =
    'full `cargo test --release` (7-15 min per crate): by the repo rule the '
    'local loop is `cargo test --profile quick`, the release suite is this '
    'gate\'s';
const String _rustTestVariant =
    'a second full build of the library: by the repo rule a local run '
    'does the default build or a feature variant, not both';

/// Jobs with at least one step a local run reproduces: `<workflow>/<job>` ->
/// `run:` step name -> coverage. Every `run:` step of the job is listed.
///
/// The per-library native gates (`native-*-gate.yml`) are not listed job by
/// job: [kNativeGateJobShapes] and [nativeGateStepCoverage] classify them by
/// shape, so the library list stays in native/crates.json alone.
const Map<String, Map<String, GateCoverage>>
kPrGateSteps = <String, Map<String, GateCoverage>>{
  'ci-config-gate.yml/guards': <String, GateCoverage>{
    'Run Claude hook tests': GateCoverage.local(LocalGate.claudeHookTests),
    'Validate unified release policy': GateCoverage.local(
      LocalGate.releasePolicy,
    ),
    'Debug pulse generator unit tests': GateCoverage.local(
      LocalGate.toolPythonTests,
    ),
    'Server release plan unit tests': GateCoverage.local(
      LocalGate.toolPythonTests,
    ),
    'UI libs upgrade watch unit tests': GateCoverage.local(
      LocalGate.toolPythonTests,
    ),
    'Reuse PR results unit tests': GateCoverage.local(
      LocalGate.toolPythonTests,
    ),
    'Shard reuse unit tests': GateCoverage.local(LocalGate.toolPythonTests),
    'Push range base unit tests': GateCoverage.local(LocalGate.toolPythonTests),
    'Release gate unit tests': GateCoverage.local(LocalGate.toolPythonTests),
    'Release static check unit tests': GateCoverage.local(
      LocalGate.toolPythonTests,
    ),
    'Release stop unit tests': GateCoverage.local(LocalGate.toolPythonTests),
    'Release desktop start unit tests': GateCoverage.local(
      LocalGate.toolPythonTests,
    ),
    'Release relabel unit tests': GateCoverage.local(LocalGate.toolPythonTests),
    'Release promote unit tests': GateCoverage.local(LocalGate.toolPythonTests),
    'iOS SDK check unit tests': GateCoverage.local(LocalGate.toolPythonTests),
    'Symbol index unit tests': GateCoverage.local(LocalGate.toolPythonTests),
    'Extension ABI extractor unit tests': GateCoverage.local(
      LocalGate.toolPythonTests,
    ),
    'Server path filter unit tests': GateCoverage.local(
      LocalGate.toolPythonTests,
    ),
    // The same script as main.yml's step: run once when both are due.
    'Analyze the standalone packages (not workspace members)':
        GateCoverage.local(LocalGate.standaloneAnalyze, coveredBy: 'main.yml'),
    'Flutter pub get': _setup,
    'Patched pub packages + Flutter SDK patches (before pub get)': _setup,
    'Run workflow / release-script guard tests': GateCoverage.local(
      LocalGate.ciConfigGuardTests,
    ),
  },
  'history-guard.yml/no-old-history': <String, GateCoverage>{
    'Find the range this run has to examine': _setup,
    'Reject pre-rewrite history': GateCoverage.local(LocalGate.oldHistoryGuard),
    'Reject tracked baked-in secrets': GateCoverage.local(
      LocalGate.trackedSecretsGuard,
    ),
    'Reject scripts that would truncate a full clone': GateCoverage.local(
      LocalGate.shallowFetchGuard,
    ),
    'Check rustfmt': GateCoverage.local(LocalGate.rustFormat),
    'Compare regex guard inputs': _setup,
    'Patched pub packages + Flutter SDK patches (before pub get)': _setup,
    'Flutter pub get': _setup,
    'Resolve the standalone packages': _setup,
    'Check dart format': GateCoverage.local(LocalGate.dartFormat),
    'Regex ledger only grows with the criterion': GateCoverage.local(
      LocalGate.regexLedgerMonotonic,
    ),
  },
  'leaderboard-worker.yml/test': <String, GateCoverage>{
    'run: npm ci --no-audit --no-fund --ignore-scripts': GateCoverage.local(
      LocalGate.leaderboardWorkerTests,
      onlyWithout: 'node_modules',
    ),
    'run: npm test': GateCoverage.local(LocalGate.leaderboardWorkerTests),
  },
  'golden-tests.yml/goldens': <String, GateCoverage>{
    'Flutter pub get': _setup,
    'Patched pub packages + Flutter SDK patches (before pub get)': _setup,
    // The same rule as fushi/test/build/golden_tests_location_guard_test.dart,
    // which the enumeration batch runs.
    'Golden tests live under test/goldens': GateCoverage.local(
      LocalGate.appTests,
    ),
    'Run golden tests': GateCoverage.local(
      LocalGate.goldenTests,
      hostBound: true,
    ),
  },
  'main.yml/package-tests': <String, GateCoverage>{
    'Is this group already green on the commit': _setup,
    'Patched pub packages + Flutter SDK patches (before pub get)': _setup,
    'Flutter pub get': _setup,
    'Resolve the standalone packages': _setup,
    // Not setup: nothing else provides the weights locally, and without them
    // every local run of the RWKV package's tests was red (2026-11-30).
    'Fetch RWKV weights (pinned URL, SHA-256 checked)': GateCoverage.local(
      LocalGate.packageTests,
      provisionsPackageTests: true,
    ),
    'Run package tests': GateCoverage.local(LocalGate.packageTests),
  },
  'main.yml/build': <String, GateCoverage>{
    'Resolve shared release sequence': _setup,
    'Remove local proxy from gradle.properties': _setup,
    'Remove aliyun mirrors from gradle files': _setup,
    'Flutter pub get': _setup,
    'Patched pub packages + Flutter SDK patches (before pub get)': _setup,
    'Patched packages diagnostic (links current, pub cache untouched)':
        GateCoverage.ciOnly(
          'reads the host pub cache: only a clean runner proves ci/apply-patches.sh '
          'never writes it (a dev machine an older branch bootstrapped would be red '
          'whatever the change)',
        ),
    'Run dart analyze': GateCoverage.local(LocalGate.flutterAnalyze),
    'fushi_lints gate (plugin-loaded sentinel + allowance ratchet)':
        GateCoverage.local(LocalGate.fushiLintsGate),
    'Analyze packages that mount fushi_lints': GateCoverage.local(
      LocalGate.packageAnalyze,
    ),
    'Analyze the standalone packages (not workspace members)':
        GateCoverage.local(LocalGate.standaloneAnalyze),
    'Decide whether the Android release verify build is needed': _setup,
    'Prepare the Gradle NDK': _setup,
    'Android JVM unit tests (:app:testDebugUnitTest)': GateCoverage.ciOnly(
      _androidToolchain,
    ),
    'Generate throwaway keystore (no signing secret present)': _setup,
    'Verify release build (minify/R8/proguard/native)': GateCoverage.ciOnly(
      _androidToolchain,
    ),
    'Check dependency health': GateCoverage.ciOnly(
      'informational (`flutter pub outdated || true`): it cannot fail the job',
    ),
  },
  'main.yml/browser-extension': <String, GateCoverage>{
    'Is this job already green on the commit': _setup,
    'Run JS behavior tests (jsdom)': GateCoverage.local(
      LocalGate.jsBehaviorTests,
    ),
    'Check browser-extension asset mirror is in sync': GateCoverage.local(
      LocalGate.extensionMirror,
    ),
    'Run browser-extension JS behavior tests': GateCoverage.local(
      LocalGate.extensionJsTests,
    ),
    'Run popup source-split tests': GateCoverage.local(
      LocalGate.extensionJsTests,
    ),
  },
  'main.yml/affected-tests': <String, GateCoverage>{
    'Is this shard already green on the commit': _setup,
    'Flutter pub get': _setup,
    'Resolve the standalone packages': _setup,
    'Patched pub packages + Flutter SDK patches (before pub get)': _setup,
    'Run affected tests (guards + direct importers of the changed files)':
        GateCoverage.local(LocalGate.appTests),
    'Flutter GPU tests (when GPU rendering changed)': GateCoverage.ciOnly(
      'needs a software Vulkan driver (mesa lavapipe) that the job installs; '
      'the Windows / macOS hosts here render through other backends',
    ),
  },
  'server-gate.yml/server': <String, GateCoverage>{
    'Flutter pub get (workspace)': _setup,
    'Patched pub packages + Flutter SDK patches (before pub get)': _setup,
    'Analyze fushi_server': GateCoverage.local(LocalGate.packageAnalyze),
    // main.yml's step runs the whole gate, which includes this mount.
    'fushi_lints gate (plugin-loaded sentinel)': GateCoverage.local(
      LocalGate.fushiLintsGate,
      coveredBy: 'main.yml',
    ),
    'Test fushi_server': GateCoverage.local(LocalGate.packageTests),
    'Build headless fushi_server (Linux) and smoke --help': GateCoverage.ciOnly(
      'builds and starts the Linux bundle (glibc baseline, linked host '
      'libraries): only a Linux host produces it',
    ),
  },
};

/// Jobs a local run reproduces nothing of: `<workflow>/<job>` -> why.
const Map<String, String> kCiOnlyJobs = <String, String>{
  'rwkv-train.yml/rwkv-train':
      'requires an isolated Windows Python 3.12 environment with CPU PyTorch, '
      'PyArrow and the pinned age CLI. The hosted job installs those dependencies '
      'and enforces --no-skips, including Windows-only identity checks.',
  'native-galgame-gate.yml/guards':
      'run_guards.ps1 was tried here (2026-11-29): 190 Python guard tests '
      'took 23 minutes and one mutation case died of MemoryError on the '
      'local Python, a red CI does not have; it joins the local gates once '
      'that guard runs in bounded time and memory',
  'main.yml/plan':
      'decides fast gate vs full suite from the pull request (labels, fork, '
      'changed files); it checks nothing',
  'main.yml/ci-failure': 'reports upstream failure without write permission',
  'main.yml/ci-required':
      'checks hosted results and unit digests and publishes gate only on success; '
      'locally tool/local_gate.dart sets the same status',
  'main.yml/merge-permission':
      'checks the pull request author against the merge allowlist (or the '
      'merge-approved label) from the live pull request; locally '
      'tool/local_gate.dart --pr applies the same rule before it runs '
      'anything',
  'main.yml/host-test-libs':
      'builds the Linux host test libraries for the other jobs; a local '
      'checkout gets its own from tool/bootstrap',
  'main.yml/unit-tests':
      'the full sharded suite: not part of the fast gate (runs on develop '
      'after the merge, or with the full-ci label); locally that is '
      'tool/dist_test.dart',
  'build-multiplatform.yml/changes':
      'decides which platform jobs a pull request needs',
  'build-multiplatform.yml/android': _androidToolchain,
  'build-multiplatform.yml/linux-server':
      'compile check of the Linux server bundle on a Linux host',
  'build-multiplatform.yml/macos': 'compile check on a macOS runner',
  'build-multiplatform.yml/ios': 'compile check on a macOS runner (Xcode)',
  'build-multiplatform.yml/windows':
      'full Windows release build (15+ min); `dart tool/heavy.dart '
      '--check-only -- flutter build windows` on demand',
  'native-compute-gate.yml/subtitle-parity-arm64': 'runs on an arm64 runner',
  'native-torrent-gate.yml/bridge-linux':
      'builds libtorrent and the bridge on Linux and checks its exported ABI',
  'pr-merge-gate.yml/author-allowlist':
      'reads the pull request\'s author and labels on GitHub',
  'server-docker.yml/image': 'builds and smoke-tests the Docker image',
};

/// The workflows that gate one native library each. The same name shape
/// tool/native_crates.py counts as per-library wiring.
final RegExp kNativeGateWorkflow = RegExp(r'^native-[a-z0-9-]+-gate\.yml$');

/// A kind of job the native gate workflows repeat per library, and why a
/// local run leaves it to CI.
class NativeGateJobShape {
  const NativeGateJobShape(this.jobId, this.reason, {this.evidence});

  /// Matches the job id.
  final String jobId;

  final String reason;

  /// Text one of the job's steps must contain for the shape to apply (so a
  /// job that stops being this kind stops being excused by its name).
  final String? evidence;

  bool matches(CiJob job) =>
      RegExp(jobId).hasMatch(job.id) &&
      (evidence == null ||
          job.steps.any(
            (CiStep s) => s.script.any((String l) => l.contains(evidence!)),
          ));
}

/// The CI-only job shapes of [kNativeGateWorkflow]. A job that tests the
/// library's default build with the quick profile ([nativeGateStepCoverage])
/// is never one of these: it has a local gate, and [coverageOfJob] looks there
/// first. A job that only tests a feature variant is.
const List<NativeGateJobShape> kNativeGateJobShapes = <NativeGateJobShape>[
  NativeGateJobShape(r'^android(-|$)', _androidToolchain),
  NativeGateJobShape(
    r'^(rust|windows)-tests$',
    _releaseRustTests,
    evidence: 'cargo test --release',
  ),
  NativeGateJobShape(
    r'^rust-tests-[a-z0-9-]+$',
    _rustTestVariant,
    evidence: ' --features ',
  ),
  NativeGateJobShape(
    r'^ctest-',
    'configures and builds the C++ engine with CMake and the host compiler '
        'for ctest',
    evidence: 'ctest',
  ),
];

final RegExp _quickRustTest = RegExp(r'^bash tool/rust_test\.sh [a-z0-9_]+$');
final RegExp _quickRustTestVariant = RegExp(
  r'^bash tool/rust_test\.sh [a-z0-9_]+ --features \S+$',
);

/// The library a quick profile test step ([nativeGateStepCoverage]) tests,
/// or null when [step] is not one.
String? quickRustTestCrateOf(CiStep step) =>
    step.commands.length == 1 && _quickRustTest.hasMatch(step.commands.single)
    ? step.commands.single.split(' ').last
    : null;

/// A step of a native gate job that tests through tool/rust_test.sh, by its
/// command: the library's default build is the local gate; a second build of
/// it with other features stays on CI. Null for any other step.
GateCoverage? nativeGateStepCoverage(CiStep step) {
  if (step.commands.length != 1) return null;
  final String command = step.commands.single;
  if (_quickRustTest.hasMatch(command)) {
    return const GateCoverage.local(LocalGate.nativeQuickRustTests);
  }
  if (_quickRustTestVariant.hasMatch(command)) {
    return const GateCoverage.ciOnly(_rustTestVariant);
  }
  return null;
}

/// What the ledger says about one job: its steps one by one, or the reason
/// none of it runs locally.
class JobCoverage {
  const JobCoverage.steps(Map<String, GateCoverage> this.steps) : reason = null;
  const JobCoverage.ciOnly(String this.reason) : steps = null;

  /// `run:` step name -> coverage. A step of the job that is missing here is
  /// one the ledger does not account for.
  final Map<String, GateCoverage>? steps;
  final String? reason;
}

/// The ledger's entry for [job] of the workflow [file]; null when it has
/// none (the parity guard's "not registered").
JobCoverage? coverageOfJob(String file, CiJob job) {
  final String key = '$file/${job.id}';
  final Map<String, GateCoverage>? listed = kPrGateSteps[key];
  if (listed != null) return JobCoverage.steps(listed);
  final String? reason = kCiOnlyJobs[key];
  if (reason != null) return JobCoverage.ciOnly(reason);
  if (!kNativeGateWorkflow.hasMatch(file)) return null;
  final Map<String, GateCoverage> byShape = <String, GateCoverage>{
    for (final CiStep s in job.steps) s.name: ?nativeGateStepCoverage(s),
  };
  if (byShape.values.any((GateCoverage c) => c.gate != null)) {
    return JobCoverage.steps(byShape);
  }
  for (final NativeGateJobShape shape in kNativeGateJobShapes) {
    if (shape.matches(job)) return JobCoverage.ciOnly(shape.reason);
  }
  return null;
}

/// One CI step a local gate reproduces.
typedef CiGateStep = ({
  String workflow,
  CiJob job,
  CiStep step,
  GateCoverage coverage,
});

/// Every CI step mapped to a local gate, in workflow / job / step order.
/// With [changed], only the steps of the workflows a pull request changing
/// those files would start (a step [GateCoverage.coveredBy] another due
/// workflow left out).
List<CiGateStep> ciGateSteps(
  Map<String, CiWorkflow> workflows, {
  Iterable<String>? changed,
}) {
  final List<String>? files = changed?.toList();
  bool due(CiWorkflow w) => files == null || w.triggeredBy(files);
  final List<CiGateStep> out = <CiGateStep>[];
  for (final CiWorkflow w in workflows.values) {
    if (!w.runsOnEveryPush || !due(w)) continue;
    for (final CiJob job in w.jobs) {
      final Map<String, GateCoverage>? steps = coverageOfJob(
        w.file,
        job,
      )?.steps;
      if (steps == null) continue;
      for (final CiStep s in job.steps) {
        final GateCoverage? c = steps[s.name];
        if (c?.gate == null) continue;
        final CiWorkflow? wider = files == null
            ? null
            : workflows[c!.coveredBy];
        if (wider != null && due(wider)) continue;
        out.add((workflow: w.file, job: job, step: s, coverage: c!));
      }
    }
  }
  return out;
}

/// The CI steps mapped to [gate] ([ciGateSteps]).
List<CiGateStep> ciStepsOf(
  LocalGate gate,
  Map<String, CiWorkflow> workflows, {
  Iterable<String>? changed,
}) => <CiGateStep>[
  for (final CiGateStep s in ciGateSteps(workflows, changed: changed))
    if (s.coverage.gate == gate) s,
];

/// The local gates due for [changed]: every [LocalGate] one of whose CI
/// steps belongs to a workflow that a pull request changing those files
/// would start.
Set<LocalGate> localGatesDue(
  Iterable<String> changed,
  Map<String, CiWorkflow> workflows,
) => <LocalGate>{
  for (final CiGateStep s in ciGateSteps(workflows, changed: changed))
    s.coverage.gate!,
};

/// The command lines of the CI steps mapped to [gate] (`python3 tool/x.py`,
/// `bash tool/rust_format.sh check`): what a local gate that runs "the
/// step's own command" executes, so the command is written once, in the
/// workflow.
List<String> ciCommandsOf(LocalGate gate, Map<String, CiWorkflow> workflows) =>
    <String>[
      for (final CiGateStep s in ciStepsOf(gate, workflows)) ...s.step.commands,
    ];

/// The pattern ci-config-gate's guard step greps the app tests for (its
/// `grep -rlE '<pattern>'`), or null when the step no longer has one.
RegExp? ciConfigGuardPattern(Map<String, CiWorkflow> workflows) {
  for (final String line in ciCommandsOf(
    LocalGate.ciConfigGuardTests,
    workflows,
  )) {
    final RegExpMatch? m = RegExp(r"grep -rlE '([^']+)'").firstMatch(line);
    if (m != null) return RegExp(m.group(1)!);
  }
  return null;
}

/// The shells a local run can stand in for: the script is command lines,
/// which [localArgvOfCiCommand] starts directly.
const Set<String> kReproducibleShells = <String>{'bash', 'sh', 'pwsh'};

/// The variables of [step]'s environment whose value CI computes
/// (`${{ ... }}`): a local run has them only when the gate provides them.
Set<String> ciComputedEnvOf(CiStep step) => <String>{
  for (final MapEntry<String, String> e in step.env.entries)
    if (e.value.contains(r'${{')) e.key,
};

/// Why a local run cannot reproduce [step] by running its command lines;
/// null when it can. [provided] names the CI-computed variables the gate
/// supplies itself (the merge base for the pull request's base SHA).
/// [conditionIsLocalSelection]: the step's `if:` ([CiStep.selection]) only
/// reads CI's plan and the local run decides the same thing by its own
/// selection ([GateCoverage.provisionsPackageTests]).
String? ciStepNotReproducible(
  CiStep step, {
  Set<String> provided = const <String>{},
  bool conditionIsLocalSelection = false,
}) {
  // Only the selecting part of the `if:` matters: `!cancelled()` /
  // `steps.<id>.outcome == 'success'` order the step within its CI job
  // (tool/test_flow/ci_step_independence.dart), which a local run of its
  // command does not have.
  final String? selection = step.selection;
  if (selection != null && !conditionIsLocalSelection) {
    return 'it runs under `if: $selection`, which only CI evaluates';
  }
  if (step.shell != null && !kReproducibleShells.contains(step.shell)) {
    return 'its shell is `${step.shell}`';
  }
  final Set<String> missing = ciComputedEnvOf(step).difference(provided);
  if (missing.isNotEmpty) {
    return 'its environment is computed on CI: ${missing.join(', ')}';
  }
  return null;
}

/// The directory [step] runs in, for the repository at [root].
String localDirOfCiStep(CiStep step, String root) =>
    step.workingDirectory == null ? root : '$root/${step.workingDirectory}';

/// The environment [step] adds, with [provided] in place of what CI
/// computes.
Map<String, String> localEnvOfCiStep(
  CiStep step, {
  Map<String, String> provided = const <String, String>{},
}) => <String, String>{
  for (final MapEntry<String, String> e in step.env.entries)
    if (!e.value.contains(r'${{')) e.key: e.value,
  ...provided,
};

/// The argv that runs one CI command line ([ciCommandsOf]) on this machine,
/// from [cwd] (the step's directory): `bash <script> ...`,
/// `python3 <script>`, `node --test <glob>`, `npm <verb>`, `dart <script>`,
/// `./<script>.ps1`. A word that is exactly `$NAME` / `"$NAME"` takes its
/// value from [env]. Null for anything else (a pipeline, a shell construct):
/// such a step needs a gate written for it.
List<String>? localArgvOfCiCommand(
  String line,
  String cwd, {
  bool? windows,
  String Function() bash = resolveBash,
  Map<String, String> env = const <String, String>{},
}) {
  final bool onWindows = windows ?? Platform.isWindows;
  final List<String> words = <String>[];
  for (final String w in line.trim().split(RegExp(r'\s+'))) {
    final RegExpMatch? variable = RegExp(
      r'^"?\$([A-Za-z_][A-Za-z0-9_]*)"?$',
    ).firstMatch(w);
    if (variable != null) {
      final String? value = env[variable.group(1)];
      if (value == null) return null;
      words.add(value);
    } else if (RegExp(r'''[|&;<>$`"'(){}]''').hasMatch(w)) {
      return null;
    } else if (w.contains('*')) {
      words.addAll(_expandGlob(cwd, w));
    } else {
      words.add(w);
    }
  }
  final List<String> args = words.sublist(1);
  switch (words.first) {
    case 'bash':
      return <String>[bash(), ...args];
    case 'python3':
      return <String>[onWindows ? 'python' : 'python3', ...args];
    case 'node' || 'npm':
      return <String>[words.first, ...args];
    case 'dart':
      return <String>[Platform.resolvedExecutable, ...args];
  }
  if (words.length == 1 && words.first.endsWith('.ps1')) {
    return <String>[
      onWindows ? 'powershell' : 'pwsh',
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      words.first,
    ];
  }
  return null;
}

/// The files under [cwd] a one-directory glob (`tool/x/*.test.mjs`,
/// `*.test.js`) names.
List<String> _expandGlob(String cwd, String glob) {
  final int slash = glob.lastIndexOf('/');
  final String? dir = slash < 0 ? null : glob.substring(0, slash);
  final RegExp name = ciPathGlob(glob.substring(slash + 1));
  final Directory at = Directory(dir == null ? cwd : '$cwd/$dir');
  if (!at.existsSync()) return const <String>[];
  return <String>[
    for (final File f in at.listSync().whereType<File>())
      if (name.hasMatch(f.uri.pathSegments.last))
        dir == null
            ? f.uri.pathSegments.last
            : '$dir/${f.uri.pathSegments.last}',
  ]..sort();
}

/// The arguments after `flutter <verb>` of a CI command line that is one
/// such call (`flutter test --no-pub --tags golden test/goldens`); null for
/// anything else. An analyze that runs in two steps
/// (`dart tool/analyze.dart -- flutter analyze`, analyze_two_step.dart) is
/// the call after the `--`.
List<String>? flutterArgsOfCiCommand(String line, String verb) {
  final List<String> words = line
      .trim()
      .replaceFirst(RegExp(r'^dart (?:\S+/)?tool/analyze\.dart -- '), '')
      .split(RegExp(r'\s+'));
  if (words.length < 2 || words[0] != 'flutter' || words[1] != verb) {
    return null;
  }
  if (words.any((String w) => RegExp(r'''[|&;<>$`"'(){}*]''').hasMatch(w))) {
    return null;
  }
  return words.sublist(2);
}

/// Whether a job with this `runs-on:` runs on the kind of host this machine
/// is. A matrix / expression value says nothing, so it counts as yes.
bool ciJobRunsOnThisHost(String? runsOn, {String? os}) {
  final String host = os ?? Platform.operatingSystem;
  if (runsOn == null || runsOn.contains(r'${{')) return true;
  return switch (runsOn.split('-').first) {
    'windows' => host == 'windows',
    'macos' => host == 'macos',
    'ubuntu' => host == 'linux',
    _ => true,
  };
}
