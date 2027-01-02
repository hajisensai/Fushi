// Which heavy commands may go to the other machines of the dist worker
// config, and as what scheduler work (tool/sched/sched_work.dart): the one
// place that decides it for tool/heavy.dart. Pure decisions, unit-tested
// (test/tools/heavy_offload_test.dart). Where the work then runs is the
// scheduler's call alone (tool/sched/sched_daemon.dart).
//
// May go elsewhere:
//   - `flutter test` of the app's test/ (run from fushi/) and `flutter test` /
//     `dart test` of a workspace package's test/ (run from packages/<name>/),
//     `--coverage` included (the merged lcov is written here);
//   - `flutter analyze` / `dart analyze`, run from fushi/ or
//     packages/<name>/, of that package or of any paths inside fushi/ and
//     packages/*/ (`../packages/<name>/lib` included): the analyzer that was
//     typed runs there over the same paths (dist_plan.dart DistAnalyze);
//   - with heavy.dart's --check-only, a compile check: `flutter build
//     apk|appbundle|windows|macos` from fushi/, `gradlew :app:assemble*` from
//     fushi/android/. Only the build's log and exit code come back, never
//     what it built, so this is for "does it still build", not for an APK or
//     app to use here.
// Everything else (builds whose output is used here, integration test
// launches, `--update-goldens`, sharding / file reporters) stays here.
import 'dart:convert';
import 'dart:io';

import '../sched/sched_work.dart';
import 'dist_plan.dart';
import 'heavy_budget.dart' show kDartTestBareFlags;
import 'heavy_commands.dart' show heavyScriptOperand, kHeavyDartClients;
import 'heavy_result_cache.dart' show heavyProjectEnvironment;

/// What an offloadable command is ([HeavyOffload.kind], history `kind`).
enum HeavyOffloadKind { test, analyze, build, native }

/// A command that may run on another machine.
sealed class HeavyOffload {
  const HeavyOffload();

  HeavyOffloadKind get kind;

  /// The tool/dist_test.dart arguments of the same job (for logs and tests).
  List<String> get distArgs;
}

/// A test run of [package]'s test/: suites [paths] (empty = all of test/).
class HeavyOffloadTest extends HeavyOffload {
  const HeavyOffloadTest({
    required this.package,
    required this.paths,
    required this.flutterArgs,
    this.concurrency,
    this.coverageOut,
  });

  /// `fushi` or `packages/<name>`.
  final String package;
  final List<String> paths;

  /// Name / tag filters ..., `--name=value` form, without `--coverage`.
  final List<String> flutterArgs;

  /// An explicit `-j N`: caps every node's processes.
  final int? concurrency;

  /// Where the merged lcov goes (absolute, `/`); null: no coverage.
  final String? coverageOut;

  @override
  HeavyOffloadKind get kind => HeavyOffloadKind.test;

  @override
  List<String> get distArgs => <String>[
    if (package != kDistAppPackage) '--package=$package',
    if (coverageOut != null) ...<String>[
      '--coverage',
      '--coverage-out=$coverageOut',
    ],
    if (concurrency != null) '--concurrency=$concurrency',
    ...flutterArgs,
    ...paths,
  ];
}

/// A `flutter analyze` / `dart analyze` ([DistAnalyze]).
class HeavyOffloadAnalyze extends HeavyOffload {
  const HeavyOffloadAnalyze(this.analyze);

  final DistAnalyze analyze;

  SchedAnalyzeWork get work => SchedAnalyzeWork.of(analyze);

  @override
  HeavyOffloadKind get kind => HeavyOffloadKind.analyze;

  @override
  List<String> get distArgs => <String>[
    '--analyze',
    if (analyze.dir != kDistAppPackage) '--package=${analyze.dir}',
    if (analyze.tool != 'flutter') '--analyzer=${analyze.tool}',
    ...analyze.dirPaths,
    ...analyze.options,
  ];
}

/// A compile check.
class HeavyOffloadBuild extends HeavyOffload {
  const HeavyOffloadBuild(this.build);

  final DistBuild build;

  SchedBuildWork get work => SchedBuildWork.of(build);

  @override
  HeavyOffloadKind get kind => HeavyOffloadKind.build;

  @override
  List<String> get distArgs => <String>[
    '--build',
    '--',
    if (build.tool == 'flutter') ...<String>['flutter', 'build'],
    if (build.tool == 'gradle') 'gradlew',
    ...build.args,
  ];
}

/// A whole native test suite ([SchedNativeWork]).
class HeavyOffloadNative extends HeavyOffload {
  const HeavyOffloadNative(this.work);

  final SchedNativeWork work;

  @override
  HeavyOffloadKind get kind => HeavyOffloadKind.native;

  @override
  List<String> get distArgs => work.request;
}

/// The project variables set in [env] that [reads] says the tests or the
/// code under test look at (a real library's path, `*_WRITE`, `*_OUT` ...),
/// sorted. A batch elsewhere gets none of them, and neither the files they
/// name nor the files they ask for are there, so such a run belongs on this
/// machine. Nobody has to say so (BUG-6499: a switch for it, `--here`, was
/// typed out of habit and kept half of a day's test time here).
List<String> heavyEnvReadHere(
  Map<String, String> env,
  bool Function(String name) reads,
) => <String>[
  for (final MapEntry<String, String> e in heavyProjectEnvironment(env).entries)
    if (e.value.trim().isNotEmpty && reads(e.key)) e.key,
];

/// Whether the sources of the checkout at [root] that a test runs mention
/// the variable [name]: the tests, the app, the packages, the native
/// libraries -- not tool/ and its tests, whose variables steer the tools
/// themselves. A checkout git cannot search counts as mentioning it: a run
/// that stays here is slower, one that lost its variable is wrong.
bool heavySourcesRead(String root, String name) {
  final ProcessResult r = Process.runSync(
    'git',
    <String>[
      '-C',
      root,
      'grep',
      '-qwF',
      '--untracked',
      '-e',
      name,
      '--',
      'fushi/test',
      'fushi/lib',
      'packages',
      'native',
      ':(exclude)fushi/test/tools',
      ':(exclude)*.md',
    ],
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return r.exitCode != 1;
}

/// The worker config the scheduler reads its remote nodes from:
/// `FUSHI_DIST_CONFIG`, else tool/dist_test/workers.local.json under
/// [appDir]. Null when neither exists (no remote node then). The client
/// hands it to the daemon at hello (sched_client.dart).
String? heavyOffloadConfig(
  Map<String, String> env,
  String appDir, {
  bool Function(String path)? exists,
}) {
  final bool Function(String) isFile =
      exists ?? (String p) => File(p).existsSync();
  final String? fromEnv = env['FUSHI_DIST_CONFIG'];
  if (fromEnv != null && fromEnv.isNotEmpty) {
    return isFile(fromEnv) ? fromEnv : null;
  }
  final String local = '$appDir/tool/dist_test/workers.local.json';
  return isFile(local) ? local : null;
}

/// Where [cwd] sits in the checkout at [root], `/`-separated (`fushi`,
/// `fushi/android`, `packages/<name>`; empty for the root itself), or null
/// outside it. Windows paths compare case-insensitively.
String? heavyOffloadWhere(String cwd, String root) {
  String norm(String p) {
    String s = p.replaceAll(r'\', '/');
    while (s.length > 1 && s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  final String c = norm(cwd);
  final String r = norm(root);
  final bool windows = RegExp(r'^[A-Za-z]:').hasMatch(r);
  final String cc = windows ? c.toLowerCase() : c;
  final String rr = windows ? r.toLowerCase() : r;
  if (cc == rr) return '';
  if (!cc.startsWith('$rr/')) return null;
  return c.substring(r.length + 1);
}

/// `flutter test` options that only make sense here: they write files on this
/// machine (other than the merged coverage), or shard / report
/// in their own way.
const Set<String> _localOnlyTestOptions = <String>{
  '--update-goldens',
  '--merge-coverage',
  '--file-reporter',
  '--total-shards',
  '--shard-index',
  '--start-paused',
  '--debug-logs',
};

/// `flutter test` options that take a value as the next argument, by their
/// long name (short forms map onto these).
const Map<String, String> _testValueOptions = <String, String>{
  '--name': '--name',
  '-n': '--name',
  '--plain-name': '--plain-name',
  '--tags': '--tags',
  '-t': '--tags',
  '--exclude-tags': '--exclude-tags',
  '-x': '--exclude-tags',
  '--timeout': '--timeout',
  '--test-randomize-ordering-seed': '--test-randomize-ordering-seed',
};

/// What the scheduler's batches take care of themselves: dropped.
bool _droppedTestOption(String a) =>
    a == '--no-pub' || a.startsWith('--reporter=') || a.startsWith('-r');

/// The value of a concurrency option at [args][i] (`-j N`, `-jN`, `-j=N`,
/// `--concurrency N`, `--concurrency=N`) and how many arguments it took;
/// null when [args][i] is none. A value that is no positive number yields
/// `value: null`.
({int? value, int taken})? _concurrencyAt(List<String> args, int i) {
  final String a = args[i];
  String? raw;
  int taken = 1;
  if (a == '-j' || a == '--concurrency') {
    raw = i + 1 < args.length ? args[i + 1] : null;
    taken = 2;
  } else if (a.startsWith('--concurrency=')) {
    raw = a.substring('--concurrency='.length);
  } else if (a.startsWith('-j')) {
    raw = a.substring(2);
    if (raw.startsWith('=')) raw = raw.substring(1);
  } else {
    return null;
  }
  final int? n = raw == null ? null : int.tryParse(raw);
  return (value: n != null && n >= 1 ? n : null, taken: taken);
}

/// A value the shim passes on unchanged (worker_shim.sh check_flutter_arg).
final RegExp _plainValue = RegExp(r'^[A-Za-z0-9_,.:+][A-Za-z0-9_,.:+-]*$');

/// Bare `flutter test` flags a scheduler batch passes on to every node's
/// `flutter test` (flutter_tools' commands/test.dart). Anything else that
/// looks like a flag is not one every node's `flutter test` takes -- an
/// unknown or removed flag (`--config`, `--offload`, ...) used to reach
/// every batch and fail its argument parsing (2026-11-30) -- so such a run
/// does not become a job: heavy.dart runs it here, where flutter itself says
/// what is wrong, and dist_test.dart refuses it (64).
const Set<String> _batchFlutterTestFlags = <String>{
  '--experimental-faster-testing',
  '--fail-fast',
  '--no-fail-fast',
  '--run-skipped',
  '--no-run-skipped',
  '--ignore-timeouts',
  '--test-assets',
  '--no-test-assets',
  '--track-widget-creation',
  '--no-track-widget-creation',
  '--enable-impeller',
  '--no-enable-impeller',
};

/// The arguments after `flutter test` / `dart test` as what a scheduler
/// test batch takes ([DistTestArgs]), or why it cannot
/// ([DistTestArgsRejected]).
sealed class DistTestArgsParse {
  const DistTestArgsParse();
}

/// What every batch of the job passes on.
final class DistTestArgs extends DistTestArgsParse {
  const DistTestArgs({
    required this.options,
    required this.paths,
    required this.coverage,
    required this.coveragePath,
    required this.concurrency,
  });

  /// Name / tag filters as `--name=value`, and the bare flags a batch takes.
  final List<String> options;

  /// Every non-option argument, as given (the caller judges paths).
  final List<String> paths;

  /// `--coverage` (flutter test only).
  final bool coverage;

  /// `--coverage-path <file>` as given.
  final String? coveragePath;

  /// An explicit `-j N`.
  final int? concurrency;
}

/// An argument no batch can take: [reason] names it.
final class DistTestArgsRejected extends DistTestArgsParse {
  const DistTestArgsRejected(this.reason);

  final String reason;
}

/// [args] (after `flutter test`, or `dart test` when [dart]) judged as the
/// options of a scheduler test job: the one place that decides which test
/// options a batch passes on, for heavy.dart's offload plan
/// ([planHeavyOffload]) and dist_test.dart alike. A batch drops `--no-pub`
/// and the reporter (it runs its own); options that write files here or
/// shard / report on their own, flags that are not in the batch's list and
/// values the worker shim would refuse are rejected.
DistTestArgsParse parseDistTestArgs(List<String> args, {required bool dart}) {
  final Set<String> bareFlags = dart
      ? kDartTestBareFlags
      : _batchFlutterTestFlags;
  final List<String> options = <String>[];
  final List<String> paths = <String>[];
  bool coverage = false;
  String? coveragePath;
  int? concurrency;
  for (int i = 0; i < args.length; i++) {
    final String a = args[i];
    final ({int? value, int taken})? jobs = _concurrencyAt(args, i);
    if (jobs != null) {
      // An explicit `-j N` caps every node's processes at N: it is often
      // there for a reason (a shared resource), and must not silently become
      // the worker's own count.
      if (jobs.value == null) {
        return DistTestArgsRejected('$a: not a positive process count');
      }
      concurrency = jobs.value;
      i += jobs.taken - 1;
      continue;
    }
    if (a == '-r' || a == '--reporter') {
      i++; // the dropped option's value
      continue;
    }
    if (_droppedTestOption(a)) continue;
    if (!a.startsWith('-')) {
      paths.add(a);
      continue;
    }
    final int eq = a.indexOf('=');
    final String name = eq < 0 ? a : a.substring(0, eq);
    if (_localOnlyTestOptions.contains(name)) {
      return DistTestArgsRejected('$name only works on this machine');
    }
    // `dart test --coverage=<dir>` writes VM json, not lcov: stays here.
    if (name == '--coverage' || name == '--coverage-path') {
      if (dart) return DistTestArgsRejected('dart test $name stays here');
      if (name == '--coverage') {
        if (eq >= 0) return DistTestArgsRejected('$a takes no value');
        coverage = true;
      } else {
        coveragePath = eq >= 0
            ? a.substring(eq + 1)
            : (i + 1 < args.length ? args[++i] : null);
        if (coveragePath == null || coveragePath.isEmpty) {
          return const DistTestArgsRejected('--coverage-path needs a file');
        }
      }
      continue;
    }
    final String? long = _testValueOptions[name];
    if (long != null) {
      final String? value = eq >= 0
          ? a.substring(eq + 1)
          : (i + 1 < args.length ? args[++i] : null);
      if (value == null || !_plainValue.hasMatch(value)) {
        return DistTestArgsRejected(
          '$name needs a plain value (letters, digits, _,.:+-), got '
          '${value ?? 'none'}',
        );
      }
      // `--name=value`: a bare value that starts with `test` would read as
      // a path.
      options.add('$long=$value');
      continue;
    }
    if (eq < 0 && bareFlags.contains(a)) {
      options.add(a);
      continue;
    }
    return DistTestArgsRejected(
      '${dart ? 'dart' : 'flutter'} test option $a is not one a batch passes '
      'on (name / tag / timeout filters, -j N, '
      '${dart ? '' : '--coverage, '}${bareFlags.join(' ')})',
    );
  }
  return DistTestArgs(
    options: options,
    paths: paths,
    coverage: coverage,
    coveragePath: coveragePath,
    concurrency: concurrency,
  );
}

/// Result of peeling off scheduler wrappers (`node heavy_exec.mjs`,
/// `dart tool/heavy.dart --`, `node heavy_client.mjs heavy --`, compiled
/// `client-heavy-* --`) around a command.
class HeavyUnwrappedCommand {
  const HeavyUnwrappedCommand({
    required this.command,
    this.wrappers = const <String>[],
    this.ownOptions = const <String>[],
    this.projectLocal = false,
    this.workspace = false,
  });

  /// The inner command once every recognized scheduler wrapper is peeled off.
  final List<String> command;

  /// Names of the peeled wrapper layers, outermost first.
  final List<String> wrappers;

  /// Scheduler options carried by the peeled wrappers (`--check-only`,
  /// `--no-cache`, `--wait-max-min=...`, ...).
  final List<String> ownOptions;

  /// A `heavy_exec.mjs --project-local` wrapper pinned the run to this machine.
  final bool projectLocal;

  /// A peeled wrapper carried `--workspace`.
  final bool workspace;

  bool get unwrapped => wrappers.isNotEmpty;
  bool get checkOnly => ownOptions.contains('--check-only');
}

const Set<String> _knownWrapperBoolOptions = <String>{
  '--check-only',
  '--no-cache',
  '--session-env',
  '--review-project',
  '--project-local',
  '--workspace',
  '--here',
};

const List<String> _knownWrapperValuePrefixes = <String>[
  '--wait-max-min=',
  '--max-minutes=',
  '--cap-mb=',
  '--urgent=',
  '--broad=',
  '--here=',
];

bool _isKnownWrapperOption(String a) =>
    _knownWrapperBoolOptions.contains(a) ||
    _knownWrapperValuePrefixes.any(a.startsWith);

/// Harmless `node` flags that do not preload code or change script execution.
bool _isSafeNodeFlag(String a) =>
    a == '--no-warnings' ||
    a == '--no-deprecation' ||
    a == '--trace-warnings' ||
    a.startsWith('--max-old-space-size=') ||
    a.startsWith('--dns-result-order=');

final RegExp _compiledHeavyClient = RegExp(
  r'^client-heavy-[0-9a-f]{24}(?:\.exe)?$',
);

String _fileName(String path) =>
    path.replaceAll(r'\', '/').split('/').last.toLowerCase();

/// Index of the script after `node` and harmless node flags, or -1 if [argv]
/// uses unknown / side-effecting node flags (e.g. `-r`, `-e`, `--test`).
int _safeNodeScriptIndex(List<String> argv) {
  if (argv.isEmpty) return -1;
  if (_base(argv.first) != 'node') return 0;
  int i = 1;
  while (i < argv.length && argv[i].startsWith('-')) {
    final String opt = argv[i];
    if (opt == '--') return i + 1;
    if (!_isSafeNodeFlag(opt)) return -1;
    i++;
  }
  return i;
}

({
  List<String> inner,
  String wrapper,
  List<String> own,
  bool projectLocal,
  bool workspace,
})?
_peelOneWrapper(List<String> argv) {
  if (argv.length < 2) return null;

  // 1. `node [safe-opts...] <path/>heavy_exec.mjs [own...] <inner...>`
  //    or direct `<path/>heavy_exec.mjs [own...] <inner...>`.
  final int nodeIdx = _safeNodeScriptIndex(argv);
  if (nodeIdx >= 0 &&
      nodeIdx < argv.length &&
      _fileName(argv[nodeIdx]) == 'heavy_exec.mjs') {
    int i = nodeIdx + 1;
    if (i >= argv.length || argv[i] == '--projects') return null;
    final List<String> own = <String>[];
    bool projectLocal = false;
    bool workspace = false;
    while (i < argv.length && argv[i].startsWith('--')) {
      final String opt = argv[i];
      if (!_isKnownWrapperOption(opt)) return null;
      if (opt == '--project-local') {
        projectLocal = true;
      } else if (opt == '--workspace') {
        workspace = true;
      } else if (opt != '--session-env' && opt != '--review-project') {
        own.add(opt);
      }
      i++;
    }
    // heavy_exec.mjs does not start a PowerShell script as it is: it says which
    // PowerShell runs it, and only it knows.
    if (i >= argv.length || argv[i].toLowerCase().endsWith('.ps1')) return null;
    return (
      inner: argv.sublist(i),
      wrapper: 'heavy_exec.mjs',
      own: own,
      projectLocal: projectLocal,
      workspace: workspace,
    );
  }

  // 2. `node [safe-opts...] <path/>heavy_client.mjs heavy [own...] -- <inner...>`
  if (nodeIdx > 0 &&
      nodeIdx + 1 < argv.length &&
      _fileName(argv[nodeIdx]) == 'heavy_client.mjs' &&
      argv[nodeIdx + 1] == 'heavy') {
    final List<String> rest = argv.sublist(nodeIdx + 2);
    final int sep = rest.indexOf('--');
    if (sep < 0 || sep >= rest.length - 1) return null;
    final List<String> opts = rest.sublist(0, sep);
    if (!opts.every(_isKnownWrapperOption)) return null;
    return (
      inner: rest.sublist(sep + 1),
      wrapper: 'heavy_client.mjs',
      own: opts
          .where((String o) => o != '--workspace' && o != '--project-local')
          .toList(),
      projectLocal: opts.contains('--project-local'),
      workspace: opts.contains('--workspace'),
    );
  }

  // 3. `<path/>client-heavy-<24hex>[.exe] [own...] -- <inner...>`
  if (_compiledHeavyClient.hasMatch(_fileName(argv.first))) {
    final List<String> rest = argv.sublist(1);
    final int sep = rest.indexOf('--');
    if (sep < 0 || sep >= rest.length - 1) return null;
    final List<String> opts = rest.sublist(0, sep);
    if (!opts.every(_isKnownWrapperOption)) return null;
    return (
      inner: rest.sublist(sep + 1),
      wrapper: 'client-heavy',
      own: opts
          .where((String o) => o != '--workspace' && o != '--project-local')
          .toList(),
      projectLocal: opts.contains('--project-local'),
      workspace: opts.contains('--workspace'),
    );
  }

  // 4. `[fvm] dart [safe-opts...] [run] <path/>heavy.dart [own...] -- <inner...>`
  int i = _base(argv.first) == 'fvm' ? 1 : 0;
  if (i >= argv.length || _base(argv[i]) != 'dart') return null;
  i++;
  while (i < argv.length &&
      const <String>{
        '--suppress-analytics',
        '--disable-analytics',
      }.contains(argv[i])) {
    i++;
  }
  if (i < argv.length && argv[i] == 'run') i++;
  if (i >= argv.length || _fileName(argv[i]) != 'heavy.dart') return null;
  final List<String> rest = argv.sublist(i + 1);
  final int sep = rest.indexOf('--');
  if (sep < 0 || sep >= rest.length - 1) return null;
  final List<String> opts = rest.sublist(0, sep);
  if (!opts.every(_isKnownWrapperOption)) return null;
  return (
    inner: rest.sublist(sep + 1),
    wrapper: 'heavy.dart',
    own: opts
        .where((String o) => o != '--workspace' && o != '--project-local')
        .toList(),
    projectLocal: opts.contains('--project-local'),
    workspace: opts.contains('--workspace'),
  );
}

/// Peels off nested scheduler wrappers (`node heavy_exec.mjs`,
/// `dart tool/heavy.dart --`, `node heavy_client.mjs heavy --`, compiled
/// `client-heavy-* --`) around [command], collecting any options they carried.
HeavyUnwrappedCommand unwrapHeavyCommand(List<String> command) {
  List<String> cur = command;
  final List<String> wrappers = <String>[];
  final List<String> own = <String>[];
  bool projectLocal = false;
  bool workspace = false;
  while (true) {
    final peeled = _peelOneWrapper(cur);
    if (peeled == null) break;
    wrappers.add(peeled.wrapper);
    own.addAll(peeled.own);
    projectLocal = projectLocal || peeled.projectLocal;
    workspace = workspace || peeled.workspace;
    cur = peeled.inner;
  }
  if (wrappers.isEmpty) return HeavyUnwrappedCommand(command: command);
  return HeavyUnwrappedCommand(
    command: cur,
    wrappers: wrappers,
    ownOptions: own,
    projectLocal: projectLocal,
    workspace: workspace,
  );
}

/// Merges scheduler options recovered from a peeled inner wrapper into
/// heavy.dart's own options. Explicit options on the outer invocation win.
List<String> mergeHeavyOwnOptions(List<String> outer, List<String> inner) {
  if (inner.isEmpty) return outer;
  final List<String> out = List<String>.of(outer);
  for (final String opt in inner) {
    if (opt == '--session-env' ||
        opt == '--review-project' ||
        opt == '--project-local' ||
        opt == '--workspace') {
      continue;
    }
    final int eq = opt.indexOf('=');
    final String name = eq < 0 ? opt : opt.substring(0, eq);
    final bool already = out.any(
      (String a) => a == name || a.startsWith('$name='),
    );
    if (!already) out.add(opt);
  }
  return out;
}

/// The memory scope of the analyze [command] (resolved: the executable
/// first) run in [cwd] (absolute), [where] relative to the checkout root
/// when it is in one: what it analyzes (dist_plan.dart distAnalyzeScope),
/// so the booking of an analyze of a few directories is measured apart
/// from the whole package's. An analyze no job could carry is scoped by
/// where it runs and its arguments.
String heavyAnalyzeScope(
  List<String> command, {
  required String? where,
  required String cwd,
  required bool Function(String path) exists,
}) {
  final List<String> inner = unwrapHeavyCommand(command).command;
  final List<String> rest = inner.length < 2
      ? const <String>[]
      : inner.sublist(2);
  if (where != null && inner.length >= 2) {
    final DistAnalyzeParse p = parseDistAnalyze(
      tool: _base(inner.first),
      dir: where,
      args: rest,
      exists: exists,
    );
    if (p is DistAnalyzeJob) return p.analyze.memScope;
  }
  return distAnalyzeScope(where ?? cwd.replaceAll(r'\', '/'), rest);
}

/// [command] (resolved: the executable first) as work other machines may
/// run, or null when it runs here. [where]: the directory it runs in, relative to the checkout
/// root ([heavyOffloadWhere]); [cwd]: the same, absolute (coverage lands
/// under it). [checkOnly]: heavy.dart --check-only, so a build's output is
/// not wanted here. [exists]: the path exists relative to [cwd].
/// [missing] hears of a test path that does not exist: that run can only
/// fail, wherever it goes. [envReadHere]: the variables that keep a test
/// here ([heavyEnvReadHere]); asked only for a test that could go elsewhere.
///
/// [whyHere] hears, for a test / analyze / compile check that stays here,
/// why (heavy.dart says it on stderr); other commands are never work for
/// another machine and say nothing.
HeavyOffload? planHeavyOffload(
  List<String> command, {
  required String where,
  required String cwd,
  required bool checkOnly,
  required bool Function(String path) exists,
  void Function(String reason)? whyHere,
  void Function(String path)? missing,
  List<String> Function()? envReadHere,
}) {
  if (command.length < 2) return null;
  HeavyOffload? here(String reason) {
    whyHere?.call(reason);
    return null;
  }

  final HeavyUnwrappedCommand unwrapped = unwrapHeavyCommand(command);
  if (unwrapped.projectLocal) {
    return here('--project-local keeps this run on this machine');
  }
  if (unwrapped.workspace) {
    return here('--workspace runs stay on this machine');
  }
  final List<String> inner = unwrapped.command;
  if (inner.length < 2) return null;
  final bool effectiveCheckOnly = checkOnly || unwrapped.checkOnly;

  final String exe = _base(inner.first);
  final bool flutter = exe == 'flutter';
  final bool dart = exe == 'dart';

  HeavyOffload? unlessEnv(HeavyOffload? test) {
    if (test == null) return null;
    final List<String> names = envReadHere?.call() ?? const <String>[];
    return names.isEmpty
        ? test
        : here('${names.join(', ')} set: it goes by files of this machine');
  }

  if (effectiveCheckOnly &&
      ((where == kDistAppPackage && flutter && inner[1] == 'build') ||
          (where == '$kDistAppPackage/android' && exe == 'gradlew'))) {
    final DistBuild? build = distBuildOf(inner);
    if (build == null) {
      return here(
        'these build arguments are not a compile check a worker runs',
      );
    }
    return HeavyOffloadBuild(build);
  }
  if (!flutter && !dart) {
    final SchedNativeWork? native = nativeSuiteOf(inner, where: where);
    if (native != null) {
      return unlessEnv(HeavyOffloadNative(native));
    }
    final String? why = _unrecognizedWrapperReason(
      inner,
      where: where,
      checkOnly: effectiveCheckOnly,
    );
    return why == null ? null : here(why);
  }
  final List<String> rest = inner.sublist(2);
  switch (inner[1]) {
    case 'analyze':
      return switch (parseDistAnalyze(
        tool: exe,
        dir: where,
        args: rest,
        exists: exists,
      )) {
        DistAnalyzeJob(:final DistAnalyze analyze) => HeavyOffloadAnalyze(
          analyze,
        ),
        DistAnalyzeRejected(:final String reason) => here(reason),
      };
    case 'test':
      if (!isDistPackageDir(where)) {
        return here('it runs in $where, not in fushi/ or packages/<name>/');
      }
      if (where == kDistAppPackage && dart) {
        return here('the tests of fushi/ run under flutter test');
      }
      return unlessEnv(
        _planTest(
          rest,
          exists,
          package: where,
          cwd: cwd,
          dart: dart,
          whyHere: here,
          missing: missing,
        ),
      );
  }
  final String? why = _unrecognizedDartFlutterReason(
    exe,
    inner,
    where: where,
    checkOnly: effectiveCheckOnly,
  );
  return why == null ? null : here(why);
}

const Set<String> _nonWrapperExes = <String>{
  'echo',
  'printf',
  'grep',
  'egrep',
  'fgrep',
  'rg',
  'git',
  'cat',
  'head',
  'tail',
  'wc',
  'sed',
  'awk',
  'true',
  'false',
};

const Set<String> _shellExes = <String>{
  'bash',
  'sh',
  'zsh',
  'dash',
  'powershell',
  'pwsh',
  'cmd',
};

const Set<String> _dartFlutterValueOptions = <String>{
  '--packages',
  '--define',
  '-D',
  '--enable-experiment',
  '--verbosity',
  '--device-id',
  '-d',
};

/// Finds an embedded `flutter test|analyze|build` or `dart test|analyze`
/// inside a command started through an unrecognized wrapper or shell.
String? _embeddedOffloadHint(List<String> command, {required bool checkOnly}) {
  bool isTargetVerb(String tool, String verb) =>
      verb == 'test' ||
      verb == 'analyze' ||
      (checkOnly && tool == 'flutter' && verb == 'build');

  for (int i = 1; i < command.length; i++) {
    final String tool = _base(command[i]);
    if (tool != 'flutter' && tool != 'dart') continue;
    int j = i + 1;
    while (j < command.length && command[j].startsWith('-')) {
      j += _dartFlutterValueOptions.contains(command[j]) ? 2 : 1;
    }
    if (j < command.length && isTargetVerb(tool, command[j].toLowerCase())) {
      return '$tool ${command[j].toLowerCase()}';
    }
  }
  if (_shellExes.contains(_base(command.first))) {
    final RegExp pattern = RegExp(
      checkOnly
          ? r'\b(flutter|dart)\s+(test|analyze|build)\b'
          : r'\b(flutter|dart)\s+(test|analyze)\b',
      caseSensitive: false,
    );
    for (int i = 1; i < command.length; i++) {
      final RegExpMatch? m = pattern.firstMatch(command[i]);
      if (m != null) {
        final String tool = m.group(1)!.toLowerCase();
        final String verb = m.group(2)!.toLowerCase();
        if (isTargetVerb(tool, verb)) return '$tool $verb';
      }
    }
  }
  return null;
}

/// Explains why a non-flutter/dart command that wraps a test, analyze or
/// compile check cannot be offloaded, or returns null for unrelated commands.
String? _unrecognizedWrapperReason(
  List<String> command, {
  required String where,
  required bool checkOnly,
}) {
  final String exe = _base(command.first);
  if (_nonWrapperExes.contains(exe)) return null;
  if (checkOnly && exe == 'gradlew') {
    return 'gradlew compile checks run from $kDistAppPackage/android/, '
        'not ${where.isEmpty ? 'the repo root' : where}';
  }
  if (exe == 'fvm') {
    final String? hint = _embeddedOffloadHint(command, checkOnly: checkOnly);
    if (hint != null) {
      return 'wrapped with fvm ($hint); remote nodes run the pinned SDK '
          'directly';
    }
    return null;
  }
  final String? hint = _embeddedOffloadHint(command, checkOnly: checkOnly);
  if (hint == null) return null;
  final bool mentionsKnownWrapper = command
      .skip(1)
      .any(
        (String a) =>
            _fileName(a) == 'heavy_exec.mjs' ||
            _fileName(a) == 'heavy_client.mjs' ||
            _fileName(a) == 'heavy.dart',
      );
  if (mentionsKnownWrapper) {
    return 'executable $exe wraps $hint with unsupported wrapper options; '
        'pass $hint directly to heavy.dart';
  }
  return 'executable $exe wraps $hint; pass $hint directly to heavy.dart';
}

/// Explains why a `flutter` / `dart` command that was not matched by the
/// direct `test` / `analyze` / `--check-only build` branches stays here, or
/// returns null when it is not a test / analyze / compile check.
String? _unrecognizedDartFlutterReason(
  String exe,
  List<String> command, {
  required String where,
  required bool checkOnly,
}) {
  if (command[1].startsWith('-')) {
    int i = 1;
    while (i < command.length && command[i].startsWith('-')) {
      i += _dartFlutterValueOptions.contains(command[i]) ? 2 : 1;
    }
    if (i < command.length) {
      final String verb = command[i].toLowerCase();
      if (verb == 'test' ||
          verb == 'analyze' ||
          (checkOnly && exe == 'flutter' && verb == 'build')) {
        return 'options before $exe $verb '
            '(${command.sublist(1, i).join(' ')}) are not forwarded to '
            'remote nodes';
      }
    }
  }
  if (checkOnly && exe == 'flutter' && command[1] == 'build') {
    return 'flutter build compile checks run from $kDistAppPackage/, '
        'not ${where.isEmpty ? 'the repo root' : where}';
  }
  if (exe == 'dart') {
    int i = 1;
    while (i < command.length && command[i].startsWith('-')) {
      i += _dartFlutterValueOptions.contains(command[i]) ? 2 : 1;
    }
    if (i < command.length && command[i] == 'run') {
      i++;
      while (i < command.length && command[i].startsWith('-')) {
        i += _dartFlutterValueOptions.contains(command[i]) ? 2 : 1;
      }
    }
    if (i < command.length) {
      final String target = _fileName(command[i].split('?').first);
      if (target.endsWith('_test.dart') &&
          !kHeavyDartClients.contains(target)) {
        return 'direct dart test file runs without the test runner';
      }
      if (target == 'test' || target == 'test:test') {
        return 'custom options around dart test invocation are not forwarded '
            'to remote nodes';
      }
    }
  }
  return null;
}

/// [command] run in [where] (relative to the checkout root) as a whole native
/// suite, or null when it is something else: a test by name, a build.
SchedNativeWork? nativeSuiteOf(List<String> command, {required String where}) {
  // `--features x` and `--features=x` are one option.
  List<String>? options(List<String> args) {
    final List<String> out = <String>[];
    for (int i = 0; i < args.length; i++) {
      final bool takes = args[i] == '--features' || args[i] == '--profile';
      if (takes && i + 1 >= args.length) return null;
      final String o = takes ? '${args[i]}=${args[++i]}' : args[i];
      if (!kNativeWorkOption.hasMatch(o)) return null;
      out.add(o);
    }
    return out;
  }

  final RegExp word = RegExp(r'^[a-z0-9_]+$');
  if (_base(command.first) == 'cargo') {
    final List<String> at = where.split('/');
    if (command.length < 2 || command[1] != 'test') return null;
    if (at.length != 2 || at.first != 'native' || !word.hasMatch(at.last)) {
      return null;
    }
    final List<String>? o = options(command.sublist(2));
    return o == null
        ? null
        : SchedNativeWork(crate: at.last, suite: NativeSuite.cargo, options: o);
  }
  final ({String path, int args})? script = heavyScriptOperand(command);
  if (script == null) return null;
  final List<String> rest = command.sublist(script.args);
  if (script.path.endsWith('tool/cpp_test.sh')) {
    return rest.isEmpty
        ? const SchedNativeWork(crate: 'fushidicts', suite: NativeSuite.ctest)
        : null;
  }
  if (!script.path.endsWith('tool/rust_test.sh')) return null;
  if (rest.isEmpty || !word.hasMatch(rest.first)) return null;
  final List<String>? o = options(rest.sublist(1));
  return o == null
      ? null
      : SchedNativeWork(
          crate: rest.first,
          suite: NativeSuite.shards,
          options: o,
        );
}

/// `flutter.bat` / `C:\...\dart.exe` → `flutter` / `dart`.
String _base(String executable) {
  final String name = executable
      .replaceAll(r'\', '/')
      .split('/')
      .last
      .toLowerCase();
  for (final String ext in <String>['.bat', '.exe', '.cmd']) {
    if (name.endsWith(ext)) return name.substring(0, name.length - ext.length);
  }
  return name;
}

bool _absolute(String p) =>
    p.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(p);

HeavyOffload? _planTest(
  List<String> args,
  bool Function(String) exists, {
  required String package,
  required String cwd,
  required bool dart,
  required HeavyOffload? Function(String reason) whyHere,
  void Function(String path)? missing,
}) {
  final DistTestArgs parsed;
  switch (parseDistTestArgs(args, dart: dart)) {
    case DistTestArgsRejected(:final String reason):
      return whyHere(reason);
    case final DistTestArgs a:
      parsed = a;
  }
  final List<String> paths = <String>[];
  for (final String raw in parsed.paths) {
    final String? path = _testPath(raw, exists);
    if (path == null) {
      final String file = raw.split('?').first;
      if (!exists(file)) missing?.call(file);
      return whyHere(
        'path $raw is not an existing test/ file or directory of $package',
      );
    }
    paths.add(path);
  }
  final List<String> options = parsed.options;
  final bool coverage = parsed.coverage;
  final String? coveragePath = parsed.coveragePath;
  final int? concurrency = parsed.concurrency;
  final String base = cwd.replaceAll(r'\', '/');
  final String? lcov = !coverage
      ? null
      : coveragePath == null
      ? '$base/coverage/lcov.info'
      : _absolute(coveragePath)
      ? coveragePath.replaceAll(r'\', '/')
      : '$base/${coveragePath.replaceAll(r'\', '/')}';
  return HeavyOffloadTest(
    package: package,
    paths: paths,
    flutterArgs: options,
    concurrency: concurrency,
    coverageOut: lcov,
  );
}

/// A suite file or directory under test/ a remote node can take, normalized.
String? _testPath(String raw, bool Function(String) exists) {
  String p = raw.replaceAll(r'\', '/');
  while (p.startsWith('./')) {
    p = p.substring(2);
  }
  if (p.endsWith('/')) p = p.substring(0, p.length - 1);
  if (p != 'test' && !p.startsWith('test/')) return null;
  if (p.split('/').contains('..')) return null;
  if (!RegExp(r'^[A-Za-z0-9_./-]+$').hasMatch(p)) return null;
  if (p.endsWith('.dart') && !isSafeDistTestPath(p)) return null;
  return exists(p) ? p : null;
}
