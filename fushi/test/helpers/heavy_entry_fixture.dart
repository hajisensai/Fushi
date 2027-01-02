// tests-for-changes: fushi/tool/heavy.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_client.dart';
import '../../tool/sched/sched_daemon.dart';
import '../../tool/sched/sched_launch.dart'
    show kSchedScopeEnv, kSchedScopeTest;
import '../../tool/sched/sched_remote.dart';
import '../../tool/test_flow/dist_plan.dart' show distHostPlatform;
import '../../tool/test_flow/heavy_budget.dart';

/// The real tool/heavy.dart in child processes against a real [SchedDaemon]
/// in this one, on a private FUSHI_HEAVY_DIR with a worker config of this
/// machine alone. [install] once at the top of `main`.
class HeavyEntryFixture {
  HeavyEntryFixture._();

  /// Compiles heavy.dart once for the suite and gives every test its own
  /// directory, environment and daemons.
  factory HeavyEntryFixture.install() {
    final HeavyEntryFixture fx = HeavyEntryFixture._();
    fx._register();
    return fx;
  }

  final String source = File('tool/heavy.dart').absolute.path;

  /// The test runs in flutter_tester: heavy.dart needs the SDK's dart.
  final String dart = _dartExecutable();

  /// Every invocation still gets a separate VM and a real scheduler. The
  /// same client is compiled once per suite, never reused across source
  /// revisions.
  late final String heavy;

  final String repoRoot = Directory('..').absolute.path;
  late Directory tmp;
  late Map<String, String> env;
  final List<SchedDaemon> daemons = <SchedDaemon>[];
  final List<SchedClient> clients = <SchedClient>[];
  final List<Process> children = <Process>[];

  void _register() {
    setUpAll(() async {
      // schedToolDir walks up from Platform.script during reconnection.
      // Keep the kernel below fushi/, even for commands started outside it.
      final Directory build = Directory('build').absolute
        ..createSync(recursive: true);
      final Directory kernel = build.createTempSync('heavy_kernel_');
      addTearDown(() => kernel.deleteSync(recursive: true));
      heavy = '${kernel.path}/heavy.dill';
      final ProcessResult compiled = await Process.run(dart, <String>[
        'compile',
        'kernel',
        source,
        '-o',
        heavy,
      ]);
      expect(
        compiled.exitCode,
        0,
        reason: '${compiled.stdout}${compiled.stderr}',
      );
    });

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('heavy_entry');
      Directory('${tmp.path}/heavy').createSync();
      Directory('${tmp.path}/plain').createSync();
      final File config = File('${tmp.path}/local-only.json')
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'workers': <Object?>[
              <String, Object?>{
                'name': 'self',
                'kind': 'local',
                'os': distHostPlatform().name,
              },
            ],
          }),
        );
      env = <String, String>{
        for (final MapEntry<String, String> e in Platform.environment.entries)
          if (!<String>{
            'CI',
            'FUSHI_HEAVY',
            'FUSHI_HEAVY_CACHE',
            kHeavyLeaseEnv,
            kSchedScopeEnv,
          }.contains(e.key))
            e.key: e.value,
        'FUSHI_HEAVY_DIR': '${tmp.path}/heavy',
        'FUSHI_DIST_CONFIG': config.path,
        kSchedScopeEnv: kSchedScopeTest,
      };
    });

    tearDown(() async {
      for (final Process p in children) {
        p.kill();
      }
      children.clear();
      for (final SchedClient c in clients) {
        await c.close();
      }
      clients.clear();
      for (final SchedDaemon d in daemons) {
        await d.stop();
      }
      daemons.clear();
      // One a reconnect may have started by itself (sched_launch).
      await schedRetireExisting(environment: env);
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // A lock still closing on Windows; the OS temp cleaner gets it.
      }
    });
  }

  /// [budgetMb]: this machine's budget there; null: none (slots alone).
  /// [remotes]: the other machines it has; none by default.
  Future<SchedDaemon> startDaemon({
    int slots = 2,
    int? budgetMb,
    List<SchedRemote> remotes = const <SchedRemote>[],
  }) async {
    final SchedDaemon d = SchedDaemon(
      stateDir: Directory('${tmp.path}/heavy/sched'),
      environment: env,
      remotes: (String _) => <SchedRemoteEntry>[
        for (final SchedRemote r in remotes)
          SchedRemoteEntry(name: r.name, spec: r.name, make: () => r),
      ],
      localSlots: slots,
      budgetUnlimited: budgetMb == null,
      localBudgetMb: budgetMb,
      compat: false,
      scanEvery: const Duration(milliseconds: 100),
    );
    await d.start();
    daemons.add(d);
    return d;
  }

  Future<ProcessResult> run(List<String> args, String cwd) => Process.run(
    dart,
    // Exercise the source entry point as well, including package discovery.
    <String>[
      args.isNotEmpty && args.first == '--status' ? source : heavy,
      ...args,
    ],
    workingDirectory: cwd,
    environment: env,
    includeParentEnvironment: false,
  );
}

/// Polls [cond] until it holds; fails the test after [timeout].
Future<void> untilHolds(
  bool Function() cond, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final Stopwatch sw = Stopwatch()..start();
  while (!cond()) {
    if (sw.elapsed > timeout) fail('condition not met within $timeout');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

/// The dart of the SDK running these tests (FLUTTER_ROOT), else the one on
/// PATH.
String _dartExecutable() {
  final String? root = Platform.environment['FLUTTER_ROOT'];
  if (root != null && root.isNotEmpty) {
    final File f = File(
      '$root/bin/cache/dart-sdk/bin/${Platform.isWindows ? 'dart.exe' : 'dart'}',
    );
    if (f.existsSync()) return f.path;
  }
  return 'dart';
}

/// A checkout of one pure-Dart package (packages/mini, one passing test)
/// resolved against this repo's pub cache, with native library scripts that
/// say "fresh": the smallest thing heavy.dart offloads. Returns the
/// package's directory.
String heavyMiniCheckout(Directory tmp, String repoRoot) {
  final String root = '${tmp.path}/repo';
  final String pkg = '$root/packages/mini';
  Directory('$pkg/test').createSync(recursive: true);
  Directory('$pkg/.dart_tool').createSync(recursive: true);
  Directory('$root/tool').createSync(recursive: true);
  // What running a test writes there is ignored as in this repo's
  // .gitignore: pub's output, a package's lock that pub resolves again
  // (packages/*/pubspec.lock) and heavy's own worktree lock (.codex-test/).
  // It is no content of the tree (heavy_result_cache.dart heavyWorkingTree
  // honours .gitignore).
  File(
    '$root/.gitignore',
  ).writeAsStringSync('.dart_tool/\n.codex-test/\npackages/*/pubspec.lock\n');
  File('$pkg/pubspec.yaml').writeAsStringSync(
    'name: mini\nenvironment:\n  sdk: ^3.9.0\ndev_dependencies:\n  test: any\n',
  );
  File('$pkg/test/a_test.dart').writeAsStringSync(
    "import 'package:test/test.dart';\n\n"
    "void main() {\n  test('one', () => expect(1 + 1, 2));\n}\n",
  );
  File('$repoRoot/pubspec.lock').copySync('$pkg/pubspec.lock');
  final Map<String, Object?> config =
      jsonDecode(
            File('$repoRoot/.dart_tool/package_config.json').readAsStringSync(),
          )
          as Map<String, Object?>;
  config['packages'] = <Object?>[
    for (final Object? p in config['packages']! as List<Object?>)
      if ('${(p! as Map<String, Object?>)['rootUri']}'.startsWith('file:')) p,
    <String, Object?>{
      'name': 'mini',
      'rootUri': '../',
      'packageUri': 'lib/',
      'languageVersion': '3.9',
    },
  ];
  File(
    '$pkg/.dart_tool/package_config.json',
  ).writeAsStringSync(jsonEncode(config));
  File(
    '$root/tool/native_libs.ps1',
  ).writeAsStringSync('Write-Output "status`tfresh"\n');
  File(
    '$root/tool/native_libs.sh',
  ).writeAsStringSync('printf "status\\tfresh\\n"\n');
  void git(List<String> args) {
    final ProcessResult r = Process.runSync(
      'git',
      args,
      workingDirectory: root,
    );
    expect(r.exitCode, 0, reason: 'git ${args.join(' ')}: ${r.stderr}');
  }

  git(<String>['init', '-q']);
  git(<String>['add', '-A']);
  git(<String>[
    '-c',
    'user.email=t@t',
    '-c',
    'user.name=t',
    'commit',
    '-qm',
    'init',
  ]);
  return pkg;
}
