// What counts as a heavy command, in one place. Everything else that has to
// know derives from it:
//   * tool/heavy.dart books a run by its [HeavyCommand.kind]
//     (heavy_budget.dart classifyHeavyCommand);
//   * the Claude Code hook tool/claude_hooks/require_heavy_lease.mjs sends a
//     bare one through the scheduler; it reads heavy_commands.json, which
//     `dart tool/gen_heavy_commands.dart` writes from here;
//   * the table in docs/agent/heavy-lease.md, written by the same tool;
//   * test/tools/heavy_commands_test.dart: the two above are current, and no
//     script in the repository starts one of these commands without being in
//     [kHeavyScripts] -- which says how it gets to the scheduler.
//
// Data and pure validators only. No checkout access in the scheduler.
import 'heavy_budget.dart' show HeavyKind;
import 'heavy_project_ops.dart';

/// A tool whose runs are heavy.
class HeavyCommand {
  const HeavyCommand({
    required this.exe,
    required this.kind,
    this.verbs = const <String>{},
    this.firstArg,
    this.hook = true,
    this.targetedVerbs = const <String>{},
    this.devVerbs = const <String>{},
    this.valueOptions = const <String>{},
    this.releaseOptions = const <String>{},
    this.targetedOptions = const <String>{},
  });

  /// Its names, without directory or `.exe` / `.bat` / `.cmd`.
  final Set<String> exe;
  final HeavyKind kind;

  /// Its first word that is no option must be one of these; empty: any.
  final Set<String> verbs;

  /// Its very first argument must be this.
  final String? firstArg;

  /// The hook reroutes a bare run (false: heavy.dart only books it so).
  final bool hook;

  /// Of [verbs]: with a name filter, and none of [releaseOptions], the run is
  /// one step of an edit loop -- seconds of work -- and is left alone.
  /// [valueOptions] take the next word as their value (so it is no filter).
  /// [devVerbs] are such a step without a filter: an incremental, unoptimized
  /// build.
  final Set<String> targetedVerbs;
  final Set<String> devVerbs;
  final Set<String> valueOptions;
  final Set<String> releaseOptions;

  /// With any of these it is such a step, or no run at all.
  final Set<String> targetedOptions;

  /// Whether [verb], the first word that is no option, is one of [verbs]; one
  /// of those with a `/` is a script, by the end of its path.
  bool runs(String? verb) {
    if (verbs.isEmpty || verbs.contains(verb)) return true;
    final String path = '/${(verb ?? '').replaceAll(r'\', '/')}';
    return verbs.any((String v) => v.contains('/') && path.endsWith('/$v'));
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'exe': _sorted(exe),
    'kind': kind.name,
    'verbs': _sorted(verbs),
    'firstArg': firstArg,
    'targetedVerbs': _sorted(targetedVerbs),
    'devVerbs': _sorted(devVerbs),
    'valueOptions': _sorted(valueOptions),
    'releaseOptions': _sorted(releaseOptions),
    'targetedOptions': _sorted(targetedOptions),
  };
}

List<String> _sorted(Set<String> s) => s.toList()..sort();

const List<HeavyCommand> kHeavyCommands = <HeavyCommand>[
  HeavyCommand(
    exe: <String>{'flutter'},
    verbs: <String>{'test'},
    kind: HeavyKind.test,
  ),
  HeavyCommand(
    exe: <String>{'dart'},
    verbs: <String>{'test'},
    kind: HeavyKind.test,
  ),
  // `dart analyze` starts the same analysis server as `flutter analyze`: on
  // fushi/ that is 20-40 GB of commit. Four of them left behind by ended
  // sessions took the machine to 191/192 GB (2026-11-29).
  HeavyCommand(
    exe: <String>{'flutter', 'dart'},
    verbs: <String>{'analyze'},
    kind: HeavyKind.analyze,
  ),
  // The two-step form of the same run; heavy.dart uses it by itself.
  HeavyCommand(
    exe: <String>{'dart'},
    verbs: <String>{'tool/analyze.dart'},
    kind: HeavyKind.analyze,
  ),
  HeavyCommand(
    exe: <String>{'flutter', 'dart'},
    verbs: <String>{'build'},
    kind: HeavyKind.build,
  ),
  HeavyCommand(
    exe: <String>{'flutter', 'dart'},
    verbs: <String>{'run'},
    kind: HeavyKind.build,
    hook: false,
  ),
  HeavyCommand(
    exe: <String>{'gradlew', 'gradle', 'xcodebuild'},
    kind: HeavyKind.build,
  ),
  HeavyCommand(
    exe: <String>{'cargo'},
    verbs: <String>{'build', 'b', 'test', 't', 'bench', 'nextest', 'ndk'},
    kind: HeavyKind.native,
    targetedVerbs: <String>{'test', 't', 'nextest'},
    devVerbs: <String>{'build', 'b'},
    valueOptions: <String>{
      '--manifest-path',
      '-p',
      '--package',
      '--exclude',
      '-F',
      '--features',
      '--target',
      '--target-dir',
      '--profile',
      '--cargo-profile',
      '-j',
      '--jobs',
      '--test',
      '--bin',
      '--example',
      '--bench',
      '--color',
      '--message-format',
      '--config',
      '--test-threads',
      '--skip',
      '--format',
      '-Z',
    },
    releaseOptions: <String>{'-r', '--release', '--profile=release'},
  ),
  HeavyCommand(
    exe: <String>{'cmake'},
    firstArg: '--build',
    kind: HeavyKind.native,
  ),
  HeavyCommand(
    exe: <String>{'ctest'},
    kind: HeavyKind.native,
    targetedOptions: <String>{
      '-R',
      '--tests-regex',
      '-I',
      '--tests-information',
      '-N',
      '--show-only',
      '--version',
      '--help',
    },
  ),
];

/// How the heavy work of a script gets to the scheduler.
enum HeavyScriptEntry {
  /// It enters by itself (tool/heavy_enter.sh / .ps1, or heavy.dart in its
  /// own code): started by hand or by another tool, with or without a hook.
  self,

  /// A step of one that does. Started on its own by an agent, the hook
  /// reroutes it like a command.
  inner,

  /// Runs only where there is no scheduler: CI, a container, a dist worker
  /// (which is the scheduler's own far end).
  elsewhere,

  /// Its heavy words are not runs of its own: text, fixtures, or a list of
  /// commands that reach heavy.dart one by one.
  text,
}

/// A script (a path from the repository root; `*` is any run of characters
/// but `/`) that starts one of [kHeavyCommands].
class HeavyScript {
  const HeavyScript(this.path, this.entry, this.why, {this.kind});

  final String path;
  final HeavyScriptEntry entry;
  final String why;

  /// What heavy.dart books it as; null: it never gets there as a whole.
  final HeavyKind? kind;

  bool matches(String repoPath) => heavyPathMatches(path, repoPath);

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'kind': kind?.name,
  };
}

const List<HeavyScript> kHeavyScripts = <HeavyScript>[
  // --------------------------------------------------------------- native
  HeavyScript(
    'tool/native_libs.ps1',
    HeavyScriptEntry.self,
    'enters only for what it has to compile',
    kind: HeavyKind.native,
  ),
  HeavyScript(
    'tool/native_libs.sh',
    HeavyScriptEntry.self,
    'enters only for what it has to compile',
    kind: HeavyKind.native,
  ),
  HeavyScript(
    'tool/rust_test.sh',
    HeavyScriptEntry.self,
    'a whole Rust suite; with a name filter it is an edit loop and just runs',
    kind: HeavyKind.native,
  ),
  HeavyScript(
    'tool/cpp_test.sh',
    HeavyScriptEntry.self,
    'the whole C++ dictionary suite',
    kind: HeavyKind.native,
  ),
  HeavyScript(
    'native/*/build_*.ps1',
    HeavyScriptEntry.inner,
    'one crate, started by tool/native_libs.ps1',
    kind: HeavyKind.native,
  ),
  HeavyScript(
    'native/*/build_*.sh',
    HeavyScriptEntry.inner,
    'one crate, started by tool/native_libs.sh, a worker or Xcode',
    kind: HeavyKind.native,
  ),
  HeavyScript(
    'native/*/build.sh',
    HeavyScriptEntry.inner,
    'one crate',
    kind: HeavyKind.native,
  ),
  HeavyScript(
    'native/*/tests/run_*.bat',
    HeavyScriptEntry.inner,
    'the C++ suite with MSVC',
    kind: HeavyKind.native,
  ),
  HeavyScript(
    'native/*/tests/run_all.sh',
    HeavyScriptEntry.inner,
    'the C++ suite, started by tool/cpp_test.sh',
    kind: HeavyKind.native,
  ),
  HeavyScript(
    'native/*/tools/build_distribution.ps1',
    HeavyScriptEntry.inner,
    'the hook helper',
    kind: HeavyKind.native,
  ),
  HeavyScript(
    'native/*/tools/*.py',
    HeavyScriptEntry.text,
    'print a verification plan',
  ),
  HeavyScript('native/*/tests/*.py', HeavyScriptEntry.text, 'fixtures'),
  HeavyScript(
    'native/*/tests/fixtures/*/generate.py',
    HeavyScriptEntry.text,
    'named in a comment',
  ),
  HeavyScript(
    'fushi/ios/build_*.sh',
    HeavyScriptEntry.inner,
    'an Xcode phase of a flutter build',
  ),
  HeavyScript(
    'fushi/macos/bundle_fushi_aacs.sh',
    HeavyScriptEntry.inner,
    'an Xcode phase of a flutter build',
  ),
  HeavyScript(
    'tool/gen_srs_kernel_ops.sh',
    HeavyScriptEntry.text,
    'one test by name: a targeted run',
  ),
  HeavyScript(
    'tool/native_crates.py',
    HeavyScriptEntry.text,
    'checks what the build scripts say',
  ),
  HeavyScript('tool/native_crates_test.py', HeavyScriptEntry.text, 'fixtures'),
  // ------------------------------------------------------------- the app
  HeavyScript(
    'fushi/tool/run_windows_itest.ps1',
    HeavyScriptEntry.self,
    'an integration test on this desktop',
    kind: HeavyKind.build,
  ),
  HeavyScript(
    'fushi/tool/design_preview/render_previews.*',
    HeavyScriptEntry.self,
    'a flutter test that renders pages',
    kind: HeavyKind.test,
  ),
  HeavyScript(
    'fushi/tool/ios_background_download_host.sh',
    HeavyScriptEntry.self,
    'an integration test on a simulator',
    kind: HeavyKind.build,
  ),
  HeavyScript(
    'fushi/integration_test/support/run_sim_touch_itest.sh',
    HeavyScriptEntry.self,
    'an integration test on a simulator',
    kind: HeavyKind.build,
  ),
  HeavyScript(
    'fushi/integration_test/support/fake_ankimobile/run_sim_itest.sh',
    HeavyScriptEntry.self,
    'an integration test on a simulator',
    kind: HeavyKind.build,
  ),
  HeavyScript(
    'tool/run_game_stream_android_qa.ps1',
    HeavyScriptEntry.self,
    'builds and installs an Android test app',
    kind: HeavyKind.build,
  ),
  HeavyScript(
    'ci/comprehensive-test.ps1',
    HeavyScriptEntry.self,
    'every test of the app',
    kind: HeavyKind.build,
  ),
  HeavyScript(
    'tool/remote_adapt/build_packages.ps1',
    HeavyScriptEntry.self,
    'calls heavy.dart',
  ),
  HeavyScript(
    'ci/*integration-test.sh',
    HeavyScriptEntry.self,
    'its flutter build; the emulator it starts stays',
  ),
  HeavyScript(
    'ci/emulator-test.sh',
    HeavyScriptEntry.self,
    'its flutter build; the emulator it starts stays',
  ),
  HeavyScript(
    'script/build_and_run.sh',
    HeavyScriptEntry.self,
    'its flutter build; the app it launches stays',
  ),
  HeavyScript(
    'tool/analyze_standalone.sh',
    HeavyScriptEntry.self,
    'dart analyze of every standalone package',
    kind: HeavyKind.analyze,
  ),
  HeavyScript(
    'fushi/integration_test/support/*/run_probe.sh',
    HeavyScriptEntry.self,
    'a probe on a simulator',
    kind: HeavyKind.build,
  ),
  // --------------------------------------------------- where there is none
  HeavyScript(
    'packages/fushi_server/tool/build_linux_bundle.sh',
    HeavyScriptEntry.elsewhere,
    'CI, or inside a container',
  ),
  HeavyScript(
    'fushi/tool/dist_test/worker_*.sh',
    HeavyScriptEntry.elsewhere,
    'a dist worker',
  ),
  HeavyScript(
    'tool/linux/*_in_docker.sh',
    HeavyScriptEntry.elsewhere,
    'inside a container',
  ),
  HeavyScript(
    'tool/linux/build_bundle.sh',
    HeavyScriptEntry.elsewhere,
    'inside a container (/src), or CI',
  ),
  HeavyScript(
    '.github/scripts/run_windows_only_tests.sh',
    HeavyScriptEntry.elsewhere,
    'CI',
  ),
  // ----------------------------------------------------------------- text
  HeavyScript(
    'tool/dvd/platforms/make_xcframeworks.sh',
    HeavyScriptEntry.text,
    'xcodebuild only packs what is built',
  ),
  HeavyScript(
    'fushi/android/gradlew.bat',
    HeavyScriptEntry.text,
    'gradle itself',
  ),
  HeavyScript('ci/ios_sdk_test.py', HeavyScriptEntry.text, 'fixtures'),
  HeavyScript(
    'fushi/tool/android_dart_symbols.sh',
    HeavyScriptEntry.text,
    'names the gradle plugin in a message',
  ),
  HeavyScript(
    'tool/ci_reuse_pr_results.py',
    HeavyScriptEntry.text,
    'names of CI steps',
  ),
  HeavyScript(
    'tool/mihon/pack_gradle_dep_cache.py',
    HeavyScriptEntry.text,
    'names the gradle cache',
  ),
  HeavyScript(
    'docs/design/*/generate-implementation-spec.mjs',
    HeavyScriptEntry.text,
    'prints the command',
  ),
  HeavyScript(
    'fushi/test/pages/*.mjs',
    HeavyScriptEntry.text,
    'named in a message',
  ),
  HeavyScript(
    'native/*/tests/vectors/*/tools/*.py',
    HeavyScriptEntry.text,
    'named in a message',
  ),
  HeavyScript(
    'tool/bootstrap.*',
    HeavyScriptEntry.text,
    'prints what to run next; compiles through tool/native_libs.*',
  ),
  HeavyScript(
    'tool/setup_worktree.ps1',
    HeavyScriptEntry.text,
    'compiles through tool/native_libs.ps1',
  ),
  HeavyScript(
    'tool/check_release_policy.ps1',
    HeavyScriptEntry.text,
    'checks the workflows',
  ),
  HeavyScript(
    'tool/claude_hooks/*',
    HeavyScriptEntry.text,
    'the hook and its tests',
  ),
  HeavyScript(
    'tool/reader_pitch_headless/*.mjs',
    HeavyScriptEntry.text,
    'say how to make their input',
  ),
];

/// Portable command families admitted to the local queue, in any project.
/// The keys are executable names without their platform suffix. A value
/// matches the leading words verbatim, '*' stands for a task suffix. An
/// empty list means the executable itself runs a build or test. None of
/// this grants permission to send a checkout to another machine.
const List<String> _packageTasks = <String>[
  'build',
  'test',
  'check',
  'typecheck',
  'type-check',
  'lint',
  'verify',
  'build:*',
  'test:*',
  'check:*',
  'typecheck:*',
  'lint:*',
  'docs:build',
];

const List<String> _pythonTasks = <String>[
  '-m pytest',
  '-m unittest',
  '-m build',
  '-m mypy',
  '-m tox',
];

const List<String> _mavenTasks = <String>[
  'compile',
  'test',
  'test-compile',
  'package',
  'verify',
  'install',
];

const Map<String, List<String>> kHeavyWorkspaceCommands =
    <String, List<String>>{
      'node': <String>['--test'],
      'npm': _packageTasks,
      'pnpm': _packageTasks,
      'yarn': _packageTasks,
      'bun': _packageTasks,
      'npx': <String>[
        'tsc',
        'vitest',
        'jest',
        'playwright test',
        'turbo run build',
        'turbo run test',
      ],
      'tsc': <String>[],
      'jest': <String>[],
      'vitest': <String>['run'],
      'pytest': <String>[],
      'python': _pythonTasks,
      'python3': _pythonTasks,
      'py': _pythonTasks,
      'uv': <String>['run pytest', 'run python -m pytest', 'run mypy', 'build'],
      'poetry': <String>['run pytest', 'run python -m pytest', 'build'],
      'go': <String>['build', 'test', 'vet'],
      'swift': <String>['build', 'test'],
      'dotnet': <String>['build', 'test', 'publish', 'msbuild'],
      'msbuild': <String>[],
      'ninja': <String>[],
      'make': <String>[],
      'mvn': _mavenTasks,
      'mvnw': _mavenTasks,
      'bazel': <String>['build', 'test', 'coverage'],
    };

/// Of the commands above, the ones that do not end by themselves: watchers,
/// servers, interactive runners. One in the queue holds this machine's only
/// place for other projects' work until a limit kills it, so they run as
/// typed. In doubt a name counts as one: a build left alone costs what it
/// did before there was a queue.
///
/// The parts of a task's name (between `:` and `-`) that say so: of any task
/// under '*', else only of one whose name starts with the key (`build:ui`
/// builds the ui, `test:ui` opens one). The key can also be a tool with
/// such a subcommand.
const Map<String, List<String>> kHeavyEndlessTasks = <String, List<String>>{
  '*': <String>['watch', 'serve', 'start', 'open'],
  'test': <String>['ui', 'dev', 'debug'],
  'run': <String>['server', 'dev'],
  'dev': <String>['server', 'up'],
  'vitest': <String>['watch', 'dev'],
};

/// The options that say so: of any command under '*', else of that tool;
/// 'script' is a task of a package manager, whose tool is not known. With a
/// number (`jest -w 4`) or `false` they mean something else.
const Map<String, List<String>> kHeavyEndlessOptions = <String, List<String>>{
  '*': <String>['--watch', '--watchAll'],
  'script': <String>['-w', '--ui'],
  'tsc': <String>['-w'],
  'vitest': <String>['-w', '--ui'],
  'playwright': <String>['--ui', '--debug'],
  'node': <String>['--watch-path'],
  'gradle': <String>['-t', '--continuous'],
};

/// A tool that takes any number of goals, by names each project makes up.
class HeavyGoalTool {
  const HeavyGoalTool({
    this.endless = const <String>[],
    this.idle = const <String>[],
    this.idleOptions = const <String>[],
    this.valueOptions = const <String>[],
    this.attachedOptions = const <String>[],
  });

  /// Goals that do not end by themselves, besides [kHeavyEndlessTasks].
  final List<String> endless;

  /// Goals that build nothing; a run of nothing else is no heavy work.
  final List<String> idle;

  /// With one of these no goal is built.
  final List<String> idleOptions;

  /// They take the next word as their value (so it is no goal).
  final List<String> valueOptions;

  /// What follows them in the same word is their value, not more options.
  final List<String> attachedOptions;

  Map<String, Object?> toJson() => <String, Object?>{
    'endless': endless,
    'idle': idle,
    'idleOptions': idleOptions,
    'valueOptions': valueOptions,
    'attachedOptions': attachedOptions,
  };
}

/// By the tool's name, a wrapper's (`gradlew`, `mvnw`) being its tool's.
const Map<String, HeavyGoalTool> kHeavyGoalTools = <String, HeavyGoalTool>{
  'make': HeavyGoalTool(
    endless: <String>[
      'run',
      'dev',
      'server',
      'ui',
      'preview',
      'up',
      'logs',
      'shell',
      'livehtml',
    ],
    idle: <String>[
      'clean',
      'distclean',
      'mostlyclean',
      'help',
      'format',
      'fmt',
    ],
    idleOptions: <String>[
      '-n',
      '--dry-run',
      '--just-print',
      '--recon',
      '-q',
      '--question',
      '-t',
      '--touch',
    ],
    valueOptions: <String>[
      '-C',
      '--directory',
      '-f',
      '--file',
      '--makefile',
      '-I',
      '--include-dir',
      '-o',
      '--old-file',
      '--assume-old',
      '-W',
      '--what-if',
      '--new-file',
      '--assume-new',
    ],
    attachedOptions: <String>['-j', '-l', '-O'],
  ),
  'ninja': HeavyGoalTool(
    idle: <String>['clean', 'help'],
    idleOptions: <String>['-n', '-t'],
    valueOptions: <String>['-C', '-f', '-j', '-k', '-l', '-d', '-w'],
  ),
  'gradle': HeavyGoalTool(
    endless: <String>['run', 'bootRun', 'appRun', 'jettyRun', 'quarkusDev'],
    valueOptions: <String>[
      '-x',
      '--exclude-task',
      '-p',
      '--project-dir',
      '-b',
      '--build-file',
      '-c',
      '--settings-file',
      '-I',
      '--init-script',
      '-g',
      '--gradle-user-home',
      '--tests',
    ],
    attachedOptions: <String>['-P', '-D'],
  ),
  'mvn': HeavyGoalTool(
    endless: <String>['run', 'dev'],
    valueOptions: <String>['-f', '-pl', '-P', '-rf', '-s', '-gs', '-t', '-T'],
    attachedOptions: <String>['-D'],
  ),
};

/// Conventional build and check scripts in other checkouts. Treat the
/// wrapper as a single local job. Actual Fushi scripts use kHeavyScripts.
const Set<String> kHeavyWorkspaceScripts = <String>{
  'build.cmd',
  'build.bat',
  'build.sh',
  'build.ps1',
  'check.sh',
  'check.ps1',
  'tools/check.py',
  'run_tests.sh',
  'run_tests.cmd',
  'run_tests.bat',
  'run_tests.ps1',
};

/// Existing scheduler clients need the session's environment in fresh
/// cloud shells but must keep handling their own admission.
const Set<String> kHeavyDartClients = <String>{
  'heavy.dart',
  'dist_test.dart',
  'pre_push_check.dart',
  'flutter_test_failures.dart',
  'local_gate.dart',
};

/// Prefixes the chat hooks can cheaply recognize. Matching one grants no
/// access. heavyProjectCandidate checks the checkout and the complete argv.
const Map<String, List<String>> kHeavyProjectCommands = <String, List<String>>{
  ...kHeavyProjectToolCommands,
  'cargo': <String>['test', 't', 'check', 'c', 'clippy'],
  'dart': <String>['test', 'analyze'],
  'flutter': <String>['test', 'analyze'],
  'npm': <String>['test', 'run test', 'run verify'],
  'node': <String>['--test'],
  'python': <String>['-m unittest'],
  'python3': <String>['-m unittest'],
  'py': <String>['-m unittest'],
};

/// A project id selects a runner and an isolated directory on a worker.
/// Neither a project id nor a profile is evidence of the owner's consent.
enum HeavyProjectProfile {
  cargo(<String>{'Cargo.toml'}),
  dart(<String>{'pubspec.yaml'}),
  flutter(<String>{'pubspec.yaml'}),
  npm(<String>{'package.json', 'package-lock.json'}),
  node(<String>{'package.json'}),
  python(<String>{'pyproject.toml'}),
  // These can live in a subproject. The client resolves their exact
  // markers from the argv and checks those paths on the finished tree.
  go(<String>{}),
  dotnet(<String>{}),
  cmake(<String>{}),
  gradle(<String>{});

  const HeavyProjectProfile(this.markers);
  final Set<String> markers;

  bool get projectTool => kHeavyProjectOperations.containsKey(name);

  List<String> get hereEnv => switch (this) {
    go => const <String>[
      'GOFLAGS',
      'GOOS',
      'GOARCH',
      'GOEXPERIMENT',
      'GOPRIVATE',
      'GONOPROXY',
      'GONOSUMDB',
      'GOWORK',
      'CGO_ENABLED',
      'CGO_*',
      'GOTOOLCHAIN',
    ],
    dotnet => const <String>[
      'MSBUILD*',
      'NUGET_CREDENTIALPROVIDERS_PATH',
      'NUGETPACKAGESOURCECREDENTIALS*',
      'VSS_NUGET_EXTERNAL_FEED_ENDPOINTS',
      'DOTNET_ROLL_FORWARD*',
      'DOTNET_STARTUP_HOOKS',
    ],
    gradle => const <String>[
      'GRADLE_OPTS',
      'ORG_GRADLE_PROJECT_*',
      'JAVA_OPTS',
      'JAVA_TOOL_OPTIONS',
      '_JAVA_OPTIONS',
    ],
    cmake => const <String>[
      'CMAKE_*',
      'CTEST_*',
      'CC',
      'CXX',
      'CFLAGS',
      'CXXFLAGS',
      'LDFLAGS',
      'DESTDIR',
      'VCPKG_*',
    ],
    cargo => const <String>[
      'CARGO_TARGET_*',
      'CARGO_HOME',
      'CARGO_REGISTRIES_*',
      'CARGO_REGISTRY_TOKEN',
      'RUSTDOC',
      'RUSTC_WRAPPER',
    ],
    dart || flutter => const <String>[
      'DART_DEFINES',
      'DART_VM_OPTIONS',
      'PUB_HOSTED_URL',
      'FLUTTER_TEST*',
      'FLUTTER_ENGINE*',
      'FLUTTER_STORAGE_BASE_URL',
      'FVM_*',
    ],
    npm || node => const <String>[
      'NODE_OPTIONS',
      'NODE_AUTH_TOKEN',
      'NODE_PATH',
      'NODE_ENV',
      'NODE_EXTRA_CA_CERTS',
      'NODE_V8_COVERAGE',
      'NPM_CONFIG_*',
      'NPM_TOKEN',
    ],
    python => const <String>[
      'VIRTUAL_ENV',
      'PYTHONPATH',
      'PYTHONHOME',
      'PYTHONUSERBASE',
      'PYTHONWARNINGS',
      'PYTHONOPTIMIZE',
      'PYTHONHASHSEED',
      'PYTHONSTARTUP',
      'PYTHONSAFEPATH',
    ],
  };

  bool accepts(String verb) => switch (this) {
    cargo => verb == 'test' || verb == 'check' || verb == 'clippy',
    dart || flutter => verb == '$name-test' || verb == '$name-analyze',
    npm => verb == 'npm-test' || verb == 'npm-verify',
    node => verb == 'node-test',
    python => verb == 'python-unittest',
    go ||
    dotnet ||
    gradle ||
    cmake => kHeavyProjectOperations[name]!.contains(verb),
  };
}

final RegExp _projectKey = RegExp(r'^project-([a-z]+)-([0-9a-f]{32})$');

({HeavyProjectProfile profile, String id})? _project(String repo) {
  final RegExpMatch? key = _projectKey.firstMatch(repo);
  if (key == null) return null;
  for (final HeavyProjectProfile p in HeavyProjectProfile.values) {
    if (p.name == key[1]) return (profile: p, id: key[2]!);
  }
  return null;
}

/// Null for static registrations, unrecognized profiles and malformed ids.
String? heavyProjectId(String repoId) => _project(repoId)?.id;

/// Another repository whose heavy work goes through this scheduler as well.
/// The one place it is registered: the hook (heavy_commands.json), heavy.dart
/// (heavy_guest.dart) and the worker's request (sched_work.dart
/// SchedGuestWork) all read it.
class HeavyGuestRepo {
  const HeavyGuestRepo({
    required this.id,
    required this.markers,
    required this.since,
    this.profile,
    this.outputs = const <String>{},
    this.cargo = const <String>{},
    this.dart = const <String>{},
    this.npm = const <String>{},
    this.scripts = const <String>{},
    this.prepare = const <String>[],
    this.hereEnv = const <String>[],
    this.windowsFeatures = const <String>{},
  });

  /// Its name in work sent to another machine: `[a-z0-9-]+`.
  final String id;

  /// Files only this repository has, from its root: a checkout or worktree
  /// with all of them is one. Not its path, which differs by machine, and not
  /// its git remote, which git refuses to say of a checkout another account
  /// owns.
  final Set<String> markers;

  /// First shared scheduler that can safely run this repository's work.
  final int since;

  /// Null for a statically registered checkout.
  final HeavyProjectProfile? profile;

  /// Verified generated directories in this checkout. Never serialized.
  final Set<String> outputs;

  /// The cargo verbs that compile. All of them go through the scheduler, one
  /// with a test filter too: cold, a single test compiles the world.
  final Set<String> cargo;

  /// Pure Dart package checks and root npm scripts with no local products.
  final Set<String> dart;
  final Set<String> npm;

  /// The command vocabulary crossing the worker boundary. Workers never
  /// execute arbitrary shell text or take an executable path from a job.
  bool accepts(String verb) =>
      profile?.accepts(verb) ??
      ((cargo.contains(verb) &&
              const <String>{
                'test',
                'check',
                'build',
                'clippy',
              }.contains(verb)) ||
          (verb.startsWith('dart-') && dart.contains(verb.substring(5))) ||
          (verb.startsWith('npm-') && npm.contains(verb.substring(4))));

  /// Checked when choosing a candidate, when delegating, and before the
  /// worker request is serialized. A valid repository id alone never suffices.
  bool allows(String dir, String verb, List<String> args) =>
      accepts(verb) &&
      (dir.isEmpty ||
          (!verb.startsWith('npm-') &&
              verb != 'node-test' &&
              verb != 'python-unittest' &&
              RegExp(r'^[\w][\w.-]*(?:/[\w][\w.-]*)*$').hasMatch(dir))) &&
      heavyGuestPortableArgs(verb, args, project: profile != null);

  String get lockFile => switch (profile) {
    HeavyProjectProfile.python || HeavyProjectProfile.node => markers.single,
    HeavyProjectProfile.go ||
    HeavyProjectProfile.dotnet ||
    HeavyProjectProfile.cmake ||
    HeavyProjectProfile.gradle => markers.firstOrNull ?? '',
    HeavyProjectProfile.dart || HeavyProjectProfile.flutter => 'pubspec.lock',
    HeavyProjectProfile.npm => 'package-lock.json',
    _ =>
      dart.isNotEmpty
          ? 'pubspec.lock'
          : npm.isNotEmpty
          ? 'package-lock.json'
          : 'Cargo.lock',
  };

  /// Node scripts that start cargo themselves, from the root. A gate holds its
  /// place as [HeavyKind.native] does, without queueing, and what it starts
  /// is inside that place (FUSHI_HEAVY_LEASE).
  final Set<String> scripts;

  /// Node scripts another machine runs, from the root, before cargo: they
  /// fetch the ignored files the tests read.
  final List<String> prepare;

  /// Names of variables its tests or build read, `X_*` a prefix: with one set
  /// the run goes by this machine.
  final List<String> hereEnv;

  /// Features that build on Windows only.
  final Set<String> windowsFeatures;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'markers': _sorted(markers),
    'cargo': _sorted(cargo),
    'dart': _sorted(dart),
    'npm': _sorted(npm),
    'scripts': _sorted(scripts),
  };
}

const List<HeavyGuestRepo> kHeavyGuestRepos = <HeavyGuestRepo>[
  HeavyGuestRepo(
    id: 'fushi-layout',
    since: 78,
    markers: <String>{
      'crates/fl_engine/Cargo.toml',
      'conformance/fonts/fetch_fonts.mjs',
    },
    cargo: <String>{
      'test',
      't',
      'nextest',
      'clippy',
      'check',
      'c',
      'build',
      'b',
      'run',
      'r',
      'bench',
    },
    scripts: <String>{'tools/local_gate.mjs', 'tools/preverify.mjs'},
    prepare: <String>['conformance/fonts/fetch_fonts.mjs'],
    hereEnv: <String>['FL_*'],
    windowsFeatures: <String>{'windows-skia'},
  ),
  HeavyGuestRepo(
    id: 'fushi-subtitles',
    since: 80,
    markers: <String>{
      'pubspec.yaml',
      'packages/asr_core/pubspec.yaml',
      'packages/asr_onnx_ffi/pubspec.yaml',
      'packages/asr_subtitles/pubspec.yaml',
    },
    dart: <String>{'test', 'analyze'},
    hereEnv: <String>['ASR_*', 'FUSHI_ASR_*', 'ORT_*', 'ONNXRUNTIME_*'],
  ),
  HeavyGuestRepo(
    id: 'fushi-moe',
    since: 80,
    markers: <String>{
      'package.json',
      'package-lock.json',
      'tool/verify-home.mjs',
      'tool/verify-i18n-detect.mjs',
      'tool/verify-wrapped.mjs',
    },
    npm: <String>{'verify'},
    hereEnv: <String>['NODE_OPTIONS', 'NODE_PATH'],
  ),
];

/// Literal relative names only. A raw option, another checkout, or a shell
/// expression cannot be passed as a path or a test selector.
bool _guestPath(String arg) =>
    RegExp(r'^(?:\./)?[\w.][\w./-]*$').hasMatch(arg) &&
    !arg.split('/').contains('..');

/// The Cargo arguments after the client's normalizer. In particular, the
/// tail after -- belongs to the test harness or Clippy, not to Cargo.
bool _projectCargoArgs(String verb, List<String> args) {
  const Set<String> flags = <String>{
    '--all',
    '--all-targets',
    '--bins',
    '--examples',
    '--keep-going',
    '--lib',
    '--locked',
    '--no-default-features',
    '--quiet',
    '--release',
    '--tests',
    '--verbose',
    '--workspace',
    '-q',
    '-r',
    '-v',
    '-vv',
  };
  final int end = args.indexOf('--');
  final RegExp filter = RegExp(r'^[\w][\w-]*(?:::[\w-]+)*$');
  final RegExp option = RegExp(
    r'^--(?:(?:test|package|exclude|bin|example)=\w[\w-]*|profile=(?:quick|dev|release|test)|'
    r'features=\w[\w-]*(?:/\w[\w-]*)?(?:,\w[\w-]*(?:/\w[\w-]*)?)*|color=(?:auto|always|never))$',
  );
  final RegExp platform = RegExp(
    r'(?:^|=|/|,|_|-)(?:windows|win32|msvc|macos|ios|android)(?:$|/|,|_|-)',
    caseSensitive: false,
  );
  for (final String a in end < 0 ? args : args.take(end)) {
    if (platform.hasMatch(a)) return false;
    if (flags.contains(a)) continue;
    if (verb == 'test' &&
        (a == '--doc' || a == '--no-fail-fast' || filter.hasMatch(a))) {
      continue;
    }
    if (verb == 'clippy' && a == '--no-deps') continue;
    if (!option.hasMatch(a)) return false;
  }
  if (end < 0) return true;
  final List<String> tail = args.sublist(end + 1);
  if (verb == 'clippy') {
    return tail.length == 2 && tail[0] == '-D' && tail[1] == 'warnings' ||
        tail.length == 1 && tail.single == '-Dwarnings';
  }
  return verb == 'test' &&
      tail.isNotEmpty &&
      tail.every(
        (String a) =>
            (filter.hasMatch(a) && !platform.hasMatch(a)) ||
            const <String>{
              '--nocapture',
              '--no-capture',
              '--exact',
              '--show-output',
              '--ignored',
              '--include-ignored',
            }.contains(a) ||
            RegExp(r'^--(?:test-threads=[1-9]\d*|skip=[\w:-]+)$').hasMatch(a),
      );
}

bool _unittestArgs(List<String> args) {
  if (args.firstOrNull == 'discover') {
    args = args.sublist(1);
    if (args.firstOrNull == '-s') {
      if (args.length < 2 || !_guestPath(args[1])) return false;
      args = args.sublist(2);
    }
    return args.every(_unittestFlags.contains);
  }
  return args.every(
    (String a) =>
        _unittestFlags.contains(a) ||
        RegExp(r'^[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*$').hasMatch(a) ||
        (_guestPath(a) && a.endsWith('.py')),
  );
}

const Set<String> _unittestFlags = <String>{
  '-v',
  '--verbose',
  '-q',
  '--quiet',
  '-f',
  '--failfast',
  '-b',
  '--buffer',
};

/// Narrow argument grammar used both at admission and by the scheduler.
/// The runner receives a vector, never a command to evaluate.
bool heavyGuestPortableArgs(
  String verb,
  List<String> args, {
  bool project = false,
}) {
  if (args.any((String a) => a.contains(RegExp(r'[\x00\r\n]')))) return false;
  if (project && heavyProjectToolProfile(verb.split('-').first) != null) {
    return heavyProjectToolArgs(verb, args);
  }
  if (verb.startsWith('npm-')) return args.isEmpty;
  if (verb == 'node-test') {
    return args.every(
      (String a) => _guestPath(a) && RegExp(r'\.[cm]?js$').hasMatch(a),
    );
  }
  if (verb == 'python-unittest') return _unittestArgs(args);
  final bool flutter = verb.startsWith('flutter-');
  if (!flutter && !verb.startsWith('dart-')) {
    return !project || _projectCargoArgs(verb, args);
  }
  const Set<String> analyze = <String>{
    '--fatal-infos',
    '--fatal-warnings',
    '--no-fatal-warnings',
  };
  const Set<String> test = <String>{
    '--chain-stack-traces',
    '--no-chain-stack-traces',
    '--fail-fast',
    '--run-skipped',
    '--no-color',
  };
  final bool testing = verb.endsWith('-test');
  for (final String arg in args) {
    if (flutter && arg == '--no-pub') continue;
    if (!testing && analyze.contains(arg)) continue;
    if (testing && (flutter ? arg == '--fail-fast' : test.contains(arg))) {
      continue;
    }
    if (testing &&
        RegExp(r'^(?:-j[1-9]\d*|--concurrency=[1-9]\d*)$').hasMatch(arg)) {
      continue;
    }
    if (!_guestPath(arg)) return false;
    if (project && testing && !RegExp(r'^(?:\./)?test(?:/|$)').hasMatch(arg)) {
      return false;
    }
  }
  return true;
}

bool heavyGuestRunsTests(String verb, List<String> args) =>
    kHeavyProjectTestOps.contains(verb) ||
    const <String>{
      'dart-test',
      'flutter-test',
      'npm-test',
      'npm-verify',
      'node-test',
      'python-unittest',
    }.contains(verb) ||
    (verb == 'test' && !args.contains('--no-run') && !args.contains('--list'));

String heavyGuestDisplay(String verb) => switch (verb) {
  'node-test' => 'node --test',
  'cmake-test' => 'ctest',
  'cmake-build' => 'cmake --build',
  'python-unittest' => 'python -m unittest',
  'npm-test' => 'npm test',
  'npm-verify' => 'npm run verify',
  _ => verb.contains('-') ? verb.replaceFirst('-', ' ') : 'cargo $verb',
};

/// Reconstitute a capability descriptor from an exact, versioned identity.
/// Dynamic descriptors are never part of the automatic checkout registry.
HeavyGuestRepo? heavyGuestRepo(
  String id, {
  Set<String>? projectMarkers,
  Set<String> outputs = const <String>{},
}) {
  for (final HeavyGuestRepo r in kHeavyGuestRepos) {
    if (r.id == id) return r;
  }
  final HeavyProjectProfile? profile = _project(id)?.profile;
  if (profile == null) return null;
  return HeavyGuestRepo(
    id: id,
    profile: profile,
    since: profile.projectTool ? kHeavyProjectToolsSince : 82,
    markers: profile.projectTool
        ? (projectMarkers ?? profile.markers)
        : profile.markers,
    outputs: profile.projectTool ? outputs : const <String>{},
    hereEnv: profile.hereEnv,
  );
}

/// The script a shell runs (`bash x.sh`, `powershell -File x.ps1`), or
/// [argv]'s own command: with `/`, and where its arguments start.
({String path, int args})? heavyScriptOperand(List<String> argv) {
  if (argv.isEmpty) return null;
  String name(String p) => p
      .replaceAll(r'\', '/')
      .split('/')
      .last
      .toLowerCase()
      .replaceFirst(RegExp(r'\.(exe|cmd|bat)$'), '');
  final String exe = name(argv.first);
  final bool posix = const <String>{'bash', 'sh'}.contains(exe);
  final bool powershell = const <String>{'powershell', 'pwsh'}.contains(exe);
  if (!posix && !powershell) {
    return (path: argv.first.replaceAll(r'\', '/'), args: 1);
  }
  for (int i = 1; i < argv.length; i++) {
    final String a = argv[i].toLowerCase();
    if (posix && a.startsWith('-')) {
      if (a.contains('c')) return null;
      continue;
    }
    if (powershell && a.startsWith('-')) {
      if (a == '-command' || a == '-c' || a.startsWith('-enc')) return null;
      if (a == '-executionpolicy' || a == '-ep') i++;
      continue;
    }
    return (path: argv[i].replaceAll(r'\', '/'), args: i + 1);
  }
  return null;
}

/// The entry of [kHeavyScripts] with a kind that [path] (with `/`) names.
/// Absolute, from the repository root or from a directory inside it
/// (`tool/run_windows_itest.ps1` in fushi/): as much of it as there is.
HeavyScript? heavyScriptAt(String path) {
  final List<String> parts = path
      .split('/')
      .where((String p) => p.isNotEmpty && p != '.' && p != '..')
      .toList();
  if (parts.isEmpty) return null;
  for (final HeavyScript s in kHeavyScripts) {
    if (s.kind == null) continue;
    final List<String> want = s.path.split('/');
    final int n = parts.length < want.length ? parts.length : want.length;
    final String tail = want.sublist(want.length - n).join('/');
    if (heavyPathMatches(tail, parts.sublist(parts.length - n).join('/'))) {
      return s;
    }
  }
  return null;
}

bool heavyPathMatches(String pattern, String path) => RegExp(
  '^${pattern.split('*').map(RegExp.escape).join('[^/]*')}\$',
).hasMatch(path);
