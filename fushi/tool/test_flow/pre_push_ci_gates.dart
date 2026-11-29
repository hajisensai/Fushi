// The ledger between CI and tool/pre_push_check.dart: every job that runs on
// each push to a pull request, and for each of its `run:` steps whether a
// local run reproduces it (and as which pre-push step) or why it cannot.
//
// Why (2026-11-29): pre_push_check covered analyze, the affected tests and
// the JS suites, and nothing said what it left out. #4648 merged with Rust
// that `tool/rust_format.sh check` rejects; rust-format.yml caught it only on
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

/// The steps of pre_push_check that reproduce a CI step.
enum LocalGate {
  /// The affected app tests (enumeration guards, path-literal guards, direct
  /// importers, changed test files): pre_push_check's own selection.
  appTests,

  /// ci-config-gate's guard tests: every app test that names `.github/` or a
  /// root `tool/` path. Added to the app test selection.
  ciConfigGuardTests,

  /// Tests of the changed packages.
  packageTests,

  /// test/js (jsdom).
  jsBehaviorTests,

  /// tools/browser-extension `node --test`.
  extensionJsTests,

  /// `flutter analyze` in fushi/.
  flutterAnalyze,

  /// `dart analyze` of the changed pure Dart packages that mount fushi_lints.
  packageAnalyze,

  /// packages/fushi_lints/tool/ci_gate.sh against the merge base.
  fushiLintsGate,

  /// `bash tool/dart_format.sh check`.
  dartFormat,

  /// `bash tool/rust_format.sh check`.
  rustFormat,

  /// history-guard.yml: no pre-rewrite history on the branch.
  oldHistoryGuard,

  /// history-guard.yml: no script that would truncate a full clone.
  shallowFetchGuard,

  /// `node --test tool/claude_hooks/*.test.mjs`.
  claudeHookTests,

  /// tool/check_release_policy.ps1.
  releasePolicy,

  /// The `python3 tool/..._test.py` unit tests of ci-config-gate.
  toolPythonTests,

  /// services/leaderboard `npm test`.
  leaderboardWorkerTests,

  /// `flutter test --tags golden test/goldens` (CI runs it on Windows; a
  /// local run on another host is skipped with a note).
  goldenTests,

  /// `bash tool/rust_test.sh fushi_fsrs` (quick profile).
  fsrsRustTests,
}

/// What a local run does about one CI `run:` step.
class GateCoverage {
  /// pre_push_check runs it as [gate].
  const GateCoverage.local(LocalGate this.gate) : reason = null;

  /// It only exists to set the job up (pub get, patches, caches): nothing to
  /// reproduce.
  const GateCoverage.setup() : gate = null, reason = null;

  /// It stays on CI, for [reason].
  const GateCoverage.ciOnly(String this.reason) : gate = null;

  final LocalGate? gate;
  final String? reason;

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

/// Jobs with at least one step a local run reproduces: `<workflow>/<job>` ->
/// `run:` step name -> coverage. Every `run:` step of the job is listed.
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
    'Symbol index unit tests': GateCoverage.local(LocalGate.toolPythonTests),
    'Flutter pub get': _setup,
    'Apply pub cache patches': _setup,
    'Run workflow / release-script guard tests': GateCoverage.local(
      LocalGate.ciConfigGuardTests,
    ),
  },
  'dart-format.yml/format': <String, GateCoverage>{
    'Flutter pub get': _setup,
    'Resolve the standalone packages': _setup,
    'Check dart format': GateCoverage.local(LocalGate.dartFormat),
  },
  'rust-format.yml/format': <String, GateCoverage>{
    'Check rustfmt': GateCoverage.local(LocalGate.rustFormat),
  },
  'history-guard.yml/no-old-history': <String, GateCoverage>{
    'Reject pre-rewrite history': GateCoverage.local(LocalGate.oldHistoryGuard),
  },
  'history-guard.yml/no-shallow-fetch': <String, GateCoverage>{
    'Reject scripts that would truncate a full clone': GateCoverage.local(
      LocalGate.shallowFetchGuard,
    ),
  },
  'leaderboard-worker.yml/test': <String, GateCoverage>{
    'run: npm ci --no-audit --no-fund --ignore-scripts': _setup,
    'run: npm test': GateCoverage.local(LocalGate.leaderboardWorkerTests),
  },
  'golden-tests.yml/goldens': <String, GateCoverage>{
    'Flutter pub get': _setup,
    'Apply pub cache patches': _setup,
    // The same rule as fushi/test/build/golden_tests_location_guard_test.dart,
    // which the enumeration batch runs.
    'Golden tests live under test/goldens': GateCoverage.local(
      LocalGate.appTests,
    ),
    'Run golden tests': GateCoverage.local(LocalGate.goldenTests),
  },
  'main.yml/build': <String, GateCoverage>{
    'Resolve shared release sequence': _setup,
    'Remove local proxy from gradle.properties': _setup,
    'Remove aliyun mirrors from gradle files': _setup,
    'Flutter pub get': _setup,
    'Apply pub cache patches': _setup,
    'Run dart analyze': GateCoverage.local(LocalGate.flutterAnalyze),
    'fushi_lints gate (plugin-loaded sentinel + allowance ratchet)':
        GateCoverage.local(LocalGate.fushiLintsGate),
    'Fetch RWKV weights (pinned URL, SHA-256 checked)': _setup,
    'Run package tests': GateCoverage.local(LocalGate.packageTests),
    'Analyze packages that mount fushi_lints': GateCoverage.local(
      LocalGate.packageAnalyze,
    ),
    'Run JS behavior tests (jsdom)': GateCoverage.local(
      LocalGate.jsBehaviorTests,
    ),
    'Run browser-extension JS behavior tests': GateCoverage.local(
      LocalGate.extensionJsTests,
    ),
    'Decide whether the Android release verify build is needed': _setup,
    'Android JVM unit tests (:app:testDebugUnitTest)': GateCoverage.ciOnly(
      _androidToolchain,
    ),
    'Generate throwaway keystore (no signing secret present)': _setup,
    'Verify release build (minify/R8/proguard/native)': GateCoverage.ciOnly(
      _androidToolchain,
    ),
    'Decode keystore': _setup,
    'Create key.properties': _setup,
    'Verify release build (signed, minify/R8/proguard/native)':
        GateCoverage.ciOnly(_androidToolchain),
    'Check dependency health': GateCoverage.ciOnly(
      'informational (`flutter pub outdated || true`): it cannot fail the job',
    ),
  },
  'main.yml/affected-tests': <String, GateCoverage>{
    'Flutter pub get': _setup,
    'Apply pub cache patches': _setup,
    'Run affected tests (guards + direct importers of the changed files)':
        GateCoverage.local(LocalGate.appTests),
    'Flutter GPU tests (when GPU rendering changed)': GateCoverage.ciOnly(
      'needs a software Vulkan driver (mesa lavapipe) that the job installs; '
      'the Windows / macOS hosts here render through other backends',
    ),
  },
  'server-gate.yml/server': <String, GateCoverage>{
    'Flutter pub get (workspace)': _setup,
    'Apply pub cache patches': _setup,
    'Analyze fushi_server': GateCoverage.local(LocalGate.packageAnalyze),
    // The whole gate runs locally, which includes this mount.
    'fushi_lints gate (plugin-loaded sentinel)': GateCoverage.local(
      LocalGate.fushiLintsGate,
    ),
    'Test fushi_server': GateCoverage.local(LocalGate.packageTests),
    'Build headless fushi_server (Linux) and smoke --help': GateCoverage.ciOnly(
      'builds and starts the Linux bundle (glibc baseline, linked host '
      'libraries): only a Linux host produces it',
    ),
  },
  'native-fsrs-gate.yml/rust-tests': <String, GateCoverage>{
    'cargo test (fushi_fsrs, quick profile, multi-process)': GateCoverage.local(
      LocalGate.fsrsRustTests,
    ),
    'cargo test --features id_audit (fushi_fsrs, quick profile, multi-process)':
        GateCoverage.ciOnly(
          'a second full build of the crate: by the repo rule a local run '
          'does the default build or id_audit, not both',
        ),
  },
};

/// Jobs a local run reproduces nothing of: `<workflow>/<job>` -> why.
const Map<String, String> kCiOnlyJobs = <String, String>{
  'native-galgame-gate.yml/guards':
      'run_guards.ps1 was tried here (2026-11-29): 190 Python guard tests '
      'took 23 minutes and one mutation case died of MemoryError on the '
      'local Python, a red CI does not have; it joins the local gates once '
      'that guard runs in bounded time and memory',
  'main.yml/plan':
      'decides fast gate vs full suite from the pull request (labels, fork, '
      'changed files); it checks nothing',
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
  'native-compute-gate.yml/android': _androidToolchain,
  'native-compute-gate.yml/rust-tests': _releaseRustTests,
  'native-compute-gate.yml/subtitle-parity-arm64': 'runs on an arm64 runner',
  'native-fsrs-gate.yml/android': _androidToolchain,
  'native-fushidicts-gate.yml/ctest-msvc':
      'configures and builds the C++ engine with CMake + MSVC for ctest',
  'native-fushidicts-gate.yml/ctest-gcc':
      'configures and builds the C++ engine with CMake + GCC on Linux',
  'native-music-gate.yml/rust-tests': _releaseRustTests,
  'native-onnx-plugin-gate.yml/teardown-msvc':
      'builds the plugin teardown test with MSVC',
  'native-p2p-gate.yml/android': _androidToolchain,
  'native-rwkv-gate.yml/rust-tests': _releaseRustTests,
  'native-rwkv-gate.yml/android': _androidToolchain,
  'native-shell-thumbs-gate.yml/windows-tests': _releaseRustTests,
  'native-torrent-gate.yml/bridge-linux':
      'builds libtorrent and the bridge on Linux and checks its exported ABI',
  'native-torrent-gate.yml/android-arm64': _androidToolchain,
  'native-web-core-gate.yml/android': _androidToolchain,
  'native-web-core-gate.yml/rust-tests': _releaseRustTests,
  'pr-merge-gate.yml/author-allowlist':
      'reads the pull request\'s author and labels on GitHub',
  'server-docker.yml/image': 'builds and smoke-tests the Docker image',
};

/// The local gates due for [changed]: every [LocalGate] one of whose CI
/// steps belongs to a workflow that a pull request changing those files
/// would start.
Set<LocalGate> localGatesDue(
  Iterable<String> changed,
  Map<String, CiWorkflow> workflows,
) {
  final List<String> files = changed.toList();
  final Set<LocalGate> due = <LocalGate>{};
  for (final MapEntry<String, Map<String, GateCoverage>> job
      in kPrGateSteps.entries) {
    final CiWorkflow? workflow = workflows[job.key.split('/').first];
    if (workflow == null || !workflow.triggeredBy(files)) continue;
    for (final GateCoverage c in job.value.values) {
      if (c.gate != null) due.add(c.gate!);
    }
  }
  return due;
}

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

/// Git Bash on Windows (a bare `bash` there is System32's WSL launcher),
/// `bash` elsewhere.
String resolveBash() {
  if (!Platform.isWindows) return 'bash';
  final ProcessResult where = Process.runSync('where', <String>['git']);
  for (final String line in '${where.stdout}'.split(RegExp(r'\r?\n'))) {
    if (line.trim().isEmpty) continue;
    Directory dir = File(line.trim()).parent;
    for (int i = 0; i < 3; i++) {
      final File bash = File('${dir.path}/bin/bash.exe');
      if (bash.existsSync()) return bash.path;
      dir = dir.parent;
    }
  }
  return 'bash';
}

/// The argv that runs one CI command line ([ciCommandsOf]) on this machine,
/// from [root]: `bash <script> ...`, `python3 <script>`, `node --test <glob>`,
/// `dart <script>`, `./<script>.ps1`. Null for anything else (a pipeline, a
/// shell construct): such a step needs a gate written for it.
List<String>? localArgvOfCiCommand(
  String line,
  String root, {
  bool? windows,
  String Function() bash = resolveBash,
}) {
  final bool onWindows = windows ?? Platform.isWindows;
  final List<String> words = line.trim().split(RegExp(r'\s+'));
  if (words.any((String w) => RegExp(r'''[|&;<>$`"'(){}]''').hasMatch(w))) {
    return null;
  }
  final List<String> args = <String>[
    for (final String w in words.skip(1))
      if (w.contains('*')) ..._expandGlob(root, w) else w,
  ];
  switch (words.first) {
    case 'bash':
      return <String>[bash(), ...args];
    case 'python3':
      return <String>[onWindows ? 'python' : 'python3', ...args];
    case 'node':
      return <String>['node', ...args];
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

/// The files under [root] a one-directory glob (`tool/x/*.test.mjs`) names.
List<String> _expandGlob(String root, String glob) {
  final int slash = glob.lastIndexOf('/');
  final String dir = slash < 0 ? '.' : glob.substring(0, slash);
  final RegExp name = ciPathGlob(glob.substring(slash + 1));
  final Directory at = Directory('$root/$dir');
  if (!at.existsSync()) return const <String>[];
  return <String>[
    for (final File f in at.listSync().whereType<File>())
      if (name.hasMatch(f.uri.pathSegments.last))
        '$dir/${f.uri.pathSegments.last}',
  ]..sort();
}

/// The command lines of the CI steps mapped to [gate] (`python3 tool/x.py`,
/// `bash tool/rust_format.sh check`): what a local gate that runs "the
/// step's own command" executes, so the command is written once, in the
/// workflow.
List<String> ciCommandsOf(LocalGate gate, Map<String, CiWorkflow> workflows) {
  final List<String> out = <String>[];
  for (final MapEntry<String, Map<String, GateCoverage>> job
      in kPrGateSteps.entries) {
    final List<String> key = job.key.split('/');
    final CiWorkflow? workflow = workflows[key.first];
    if (workflow == null) continue;
    for (final CiJob j in workflow.jobs.where((CiJob j) => j.id == key.last)) {
      for (final CiStep s in j.steps) {
        if (job.value[s.name]?.gate == gate) out.addAll(s.commands);
      }
    }
  }
  return out;
}
