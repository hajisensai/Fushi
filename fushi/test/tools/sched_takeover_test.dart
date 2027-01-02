// tests-for-changes: fushi/tool/**
//
// Who may be the machine's shared scheduler, with real checkouts, real git and
// real daemons (BUG-6971). A cloud session set FUSHI_SCHED_SCOPE=shared for
// every command, so whoever ran a test on a branch with a new scheduler
// generation retired the one that served everybody and put the branch's code in
// its place.
//
// Three repositories have a copy of this checkout's scheduler: what is
// released, a branch with the next generation, and a clone without
// origin/develop. HOME (LOCALAPPDATA) is a directory of the test's own, and a
// dedicated test also exercises an explicit FUSHI_HEAVY_DIR.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_daemon.dart';
import '../../tool/sched/sched_launch.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/sched/sched_remote.dart';
import '../../tool/test_flow/heavy_job.dart' show heavyStateDir;

void main() {
  late Directory tmp;
  late Map<String, String> env;
  late Directory shared;
  late List<Directory> extraHeavyDirs;
  final String dart = schedDartExecutable();

  void git(Directory repo, List<String> args) {
    final ProcessResult r = Process.runSync('git', <String>[
      '-c',
      'user.name=test',
      '-c',
      'user.email=test@example.invalid',
      '-c',
      'commit.gpgsign=false',
      ...args,
    ], workingDirectory: repo.path);
    if (r.exitCode != 0) fail('git ${args.join(' ')}: ${r.stderr}');
  }

  /// A repository at [path] with the scheduler of this checkout as it would be
  /// at [generation], recorded as [behaviour] (null: as it is).
  String checkout(String path, {int generation = kSchedGeneration}) {
    final Directory repo = Directory('${tmp.path}/$path')
      ..createSync(recursive: true);
    final String from = Directory('tool').absolute.path.replaceAll(r'\', '/');
    final String to = '${repo.path}/fushi/tool';
    for (final String f in <String>[
      ...schedSourceFiles(from),
      for (final String r in kSchedResourceFiles) '$from/$r',
    ]) {
      File('$to/${f.substring(from.length + 1)}')
        ..createSync(recursive: true)
        ..writeAsBytesSync(File(f).readAsBytesSync());
    }
    final File protocol = File('$to/sched/sched_protocol.dart');
    final String was = protocol.readAsStringSync();
    const String line = 'const int kSchedGeneration = ';
    final String now = was.replaceFirst(
      '$line$kSchedGeneration;',
      '$line$generation;',
    );
    expect(now, contains('$line$generation;'));
    protocol.writeAsStringSync(now);
    File('$to/$kSchedGenerationFile').writeAsStringSync(
      jsonEncode(<String, Object?>{
        'generation': generation,
        'behaviourHash': schedBehaviourHash(to),
      }),
    );
    File('${repo.path}/.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        schedAbsolutePackageConfig(schedPackageConfigOf('tool')),
      );
    git(repo, <String>['init', '-q']);
    git(repo, <String>['add', 'fushi']);
    git(repo, <String>['commit', '-q', '-m', 'tool']);
    return to;
  }

  void released(String toolDir) => git(Directory(toolDir), <String>[
    'update-ref',
    'refs/remotes/origin/develop',
    'HEAD',
  ]);

  Future<String> sched(
    String toolDir,
    String verb, {
    Map<String, String> more = const <String, String>{},
    Set<String> unset = const <String>{},
  }) async {
    final Map<String, String> runEnv = <String, String>{...env, ...more};
    for (final String k in unset) {
      runEnv.remove(k);
    }
    final ProcessResult r = await Process.run(
      dart,
      <String>['$toolDir/sched.dart', verb],
      workingDirectory: Directory(toolDir).parent.path,
      environment: runEnv,
      includeParentEnvironment: false,
    );
    final String said = '${r.stdout}\n${r.stderr}';
    expect(r.exitCode, 0, reason: said);
    return said;
  }

  List<SchedEndpoint> privateUnder(Directory heavy) {
    final Directory dev = Directory('${heavy.path}/sched-dev');
    return <SchedEndpoint>[
      if (dev.existsSync())
        for (final Directory d in dev.listSync().whereType<Directory>())
          ?SchedEndpoint.read(d),
    ];
  }

  List<SchedEndpoint> private() => privateUnder(shared.parent);

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('sched_takeover_');
    extraHeavyDirs = <Directory>[];
    env = <String, String>{
      for (final MapEntry<String, String> e in Platform.environment.entries)
        if (!e.key.toUpperCase().startsWith('FUSHI_') && e.key != 'CI')
          e.key: e.value,
      'HOME': tmp.path,
      'LOCALAPPDATA': tmp.path,
      'FUSHI_DIST_CONFIG': '${tmp.path}/none.json',
      // What the cloud sessions said for every command.
      kSchedScopeEnv: 'shared',
    };
    shared = Directory('${heavyStateDir(env).path}/sched');
    expect(shared.path, contains(tmp.path.split(RegExp(r'[/\\]')).last));
  });

  tearDown(() async {
    // Only what these started: every endpoint under the test's own HOME and
    // any isolated FUSHI_HEAVY_DIR created by a test.
    for (final SchedEndpoint ep in <SchedEndpoint>[
      ?SchedEndpoint.read(shared),
      ...private(),
      for (final Directory heavy in extraHeavyDirs) ...<SchedEndpoint>[
        ?SchedEndpoint.read(Directory('${heavy.path}/sched')),
        ...privateUnder(heavy),
      ],
    ]) {
      if (ep.pid != pid) Process.killPid(ep.pid);
    }
    for (int i = 0; ; i++) {
      try {
        tmp.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        if (i == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  test('a branch with a newer scheduler has one of its own and leaves the '
      'machine\'s alone, whatever it asks for; what is released next takes '
      'over', () async {
    final String old = checkout('released');
    released(old);
    await sched(old, 'ensure');
    final SchedEndpoint first = SchedEndpoint.read(shared)!;
    expect((first.generation, first.released), (kSchedGeneration, true));

    final String branch = checkout('branch', generation: kSchedGeneration + 1);
    // It knows what is released: the ref of the released checkout.
    git(Directory(branch), <String>[
      'fetch',
      '-q',
      Directory(old).parent.parent.path,
      'HEAD:refs/remotes/origin/develop',
    ]);
    final String said = await sched(branch, 'ensure');
    expect(said, contains('is not the released one'));
    expect(said, contains('$kSchedScopeEnv=shared lets only that one'));
    expect(SchedEndpoint.read(shared)!.token, first.token);
    expect(await schedEndpointAnswers(first), isTrue);
    expect(private().single.generation, kSchedGeneration + 1);

    // A clone of one branch, on a machine with nothing deployed: no more
    // entitled than that one, and it says what is missing.
    final String alone = checkout('alone', generation: kSchedGeneration + 1);
    expect(await sched(alone, 'ensure'), contains('git fetch origin develop'));
    expect(SchedEndpoint.read(shared)!.token, first.token);

    // Merged: the same code takes over, by the deployed copy that has it.
    final String seed = checkout('base/seed', generation: kSchedGeneration + 1);
    released(seed);
    final String after = await sched(
      branch,
      'ensure',
      more: <String, String>{kSchedDeployedBaseEnv: '${tmp.path}/base'},
    );
    expect(after, contains('an older generation; asking it to retire'));
    final SchedEndpoint next = SchedEndpoint.read(shared)!;
    expect((next.generation, next.released), (kSchedGeneration + 1, true));

    // And who was released before is a client of it.
    await sched(
      old,
      'ensure',
      more: <String, String>{kSchedDeployedBaseEnv: '${tmp.path}/base'},
    );
    expect(SchedEndpoint.read(shared)!.token, next.token);
  }, timeout: const Timeout(Duration(minutes: 6)));

  for (final (String what, int generation) in <(String, int)>[
    ('a newer generation', kSchedGeneration + 1),
    ('the same number with other behaviour', kSchedGeneration),
  ]) {
    test('what is not released and took the machine\'s place anyway goes for '
        'the released one: $what', () async {
      // As the tools of a branch before BUG-6971 start it: nothing in
      // endpoint.json says that it is released, and it retires for its own
      // generation or a newer one.
      final Process taker = await Process.start(
        dart,
        <String>[
          '${checkout('taker', generation: generation)}/sched.dart',
          'serve',
          '--state=${shared.path.replaceAll(r'\', '/')}',
        ],
        environment: env,
        includeParentEnvironment: false,
      );
      taker.stdout.drain<void>().ignore();
      taker.stderr.drain<void>().ignore();
      final Stopwatch sw = Stopwatch()..start();
      while (SchedEndpoint.read(shared) == null) {
        if (sw.elapsed > const Duration(minutes: 1)) fail('did not start');
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final SchedEndpoint taken = SchedEndpoint.read(shared)!;
      expect((taken.generation, taken.released), (generation, false));

      final String good = checkout('released');
      released(good);
      final String said = await sched(good, 'ensure');
      expect(said, contains('does not say that it is released'));
      final SchedEndpoint now = SchedEndpoint.read(shared)!;
      expect((now.generation, now.released), (kSchedGeneration, true));
      expect(now.token, isNot(taken.token));
      expect(
        await taker.exitCode.timeout(const Duration(seconds: 30)),
        isNotNull,
      );
    }, timeout: const Timeout(Duration(minutes: 6)));
  }

  test('a checkout behind the released one that asks for the shared scheduler '
      'has the released one started, not its own', () async {
    final String behind = checkout('behind', generation: kSchedGeneration - 1);
    final String seed = checkout('base/seed');
    released(seed);
    final String said = await sched(
      behind,
      'ensure',
      more: <String, String>{kSchedDeployedBaseEnv: '${tmp.path}/base'},
    );
    expect(said, contains('starting the released scheduler'));
    final SchedEndpoint ep = SchedEndpoint.read(shared)!;
    expect((ep.generation, ep.released), (kSchedGeneration, true));
    expect(private(), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 6)));

  test('the daemon of this process is not touched by an unreleased client of '
      'an older kind', () async {
    // The wire of the tools before BUG-6971: a newer generation, and nothing
    // more. sched_daemon_test.dart has the rest of the rule.
    final SchedDaemon d = SchedDaemon(
      stateDir: shared..createSync(recursive: true),
      environment: env,
      place: schedPlace,
      remotes: (String _) => const <SchedRemoteEntry>[],
      localSlots: 1,
    );
    await d.start();
    addTearDown(d.stop);
    final String branch = checkout('branch', generation: kSchedGeneration + 1);
    await sched(branch, 'ensure');
    expect(d.retiring, isFalse);
    expect(SchedEndpoint.read(shared)!.pid, pid);
  }, timeout: const Timeout(Duration(minutes: 6)));

  test('with FUSHI_HEAVY_DIR set, unreleased code cannot retire a released '
      'scheduler unless a test explicitly opts in', () async {
    final Directory isolated = Directory('${tmp.path}/isolated-heavy')
      ..createSync(recursive: true);
    extraHeavyDirs.add(isolated);
    final Directory isolatedShared = Directory('${isolated.path}/sched');
    final Map<String, String> heavyEnv = <String, String>{
      'FUSHI_HEAVY_DIR': isolated.path,
    };

    final String old = checkout('iso-released');
    released(old);
    await sched(
      old,
      'ensure',
      more: heavyEnv,
      unset: const <String>{kSchedScopeEnv},
    );
    final SchedEndpoint first = SchedEndpoint.read(isolatedShared)!;
    expect((first.generation, first.released), (kSchedGeneration, true));

    // Unreleased higher generation with the same FUSHI_HEAVY_DIR (both without
    // FUSHI_SCHED_SCOPE and with FUSHI_SCHED_SCOPE=shared): must get its own
    // private daemon and leave the released one running.
    final String branch = checkout(
      'iso-branch',
      generation: kSchedGeneration + 1,
    );
    git(Directory(branch), <String>[
      'fetch',
      '-q',
      Directory(old).parent.parent.path,
      'HEAD:refs/remotes/origin/develop',
    ]);
    final String saidUnset = await sched(
      branch,
      'ensure',
      more: heavyEnv,
      unset: const <String>{kSchedScopeEnv},
    );
    expect(saidUnset, contains('is not the released one'));
    expect(SchedEndpoint.read(isolatedShared)!.token, first.token);
    expect(await schedEndpointAnswers(first), isTrue);
    expect(privateUnder(isolated).single.generation, kSchedGeneration + 1);

    final String saidShared = await sched(branch, 'ensure', more: heavyEnv);
    expect(saidShared, contains('$kSchedScopeEnv=shared lets only that one'));
    expect(SchedEndpoint.read(isolatedShared)!.token, first.token);
    expect(await schedEndpointAnswers(first), isTrue);

    // A single-branch clone without origin/develop in the same FUSHI_HEAVY_DIR
    // also cannot retire the released scheduler.
    final String alone = checkout(
      'iso-alone',
      generation: kSchedGeneration + 1,
    );
    expect(
      await sched(
        alone,
        'ensure',
        more: heavyEnv,
        unset: const <String>{kSchedScopeEnv},
      ),
      contains('git fetch origin develop'),
    );
    expect(SchedEndpoint.read(isolatedShared)!.token, first.token);
    expect(await schedEndpointAnswers(first), isTrue);

    // When a test explicitly opts in with FUSHI_SCHED_SCOPE=test in an
    // isolated FUSHI_HEAVY_DIR, unreleased code is allowed to lead that
    // isolated directory's scheduler.
    final Directory optIn = Directory('${tmp.path}/opt-in-heavy')
      ..createSync(recursive: true);
    extraHeavyDirs.add(optIn);
    await sched(
      branch,
      'ensure',
      more: <String, String>{
        'FUSHI_HEAVY_DIR': optIn.path,
        kSchedScopeEnv: kSchedScopeTest,
      },
    );
    final SchedEndpoint opted = SchedEndpoint.read(
      Directory('${optIn.path}/sched'),
    )!;
    expect((opted.generation, opted.released), (kSchedGeneration + 1, true));
    expect(privateUnder(optIn), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 6)));
}
