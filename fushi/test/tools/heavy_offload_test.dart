// Which heavy commands tool/heavy.dart hands to the other machines
// (tool/test_flow/heavy_offload.dart).

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_work.dart';
import '../../tool/test_flow/heavy_offload.dart';

const String _flutter = r'D:\flutter_sdk\flutter_3.47.6\bin\flutter.bat';
const String _dart = r'D:\flutter_sdk\flutter_3.47.6\bin\dart.bat';

void main() {
  bool exists(String p) => <String>{
    'test',
    'test/reader',
    'test/reader/a_test.dart',
    'test/b_test.dart',
    'lib',
    'lib/src/x.dart',
    'tool',
    '../packages/fushi_engine/lib/sync',
    'lib/main.dart',
    '../../fushi/lib',
    '../../packages/fushi_core/lib',
  }.contains(p);

  HeavyOffload? planIn(
    String where,
    List<String> command, {
    bool checkOnly = false,
  }) => planHeavyOffload(
    command,
    where: where,
    cwd: 'D:/r/$where',
    checkOnly: checkOnly,
    exists: exists,
  );

  HeavyOffload? plan(List<String> args) =>
      planIn('fushi', <String>[_flutter, ...args]);

  group('flutter test', () {
    test('suites go out; dist_test owns pub and reporter', () {
      final HeavyOffload? o = plan(<String>[
        'test',
        r'test\reader\a_test.dart',
        './test/b_test.dart',
        '--no-pub',
        '--concurrency=4',
        '-r',
        'expanded',
      ]);
      expect(o?.kind, HeavyOffloadKind.test);
      expect(o!.distArgs, <String>[
        '--concurrency=4',
        'test/reader/a_test.dart',
        'test/b_test.dart',
      ]);
    });

    test('an explicit -j caps the workers instead of being dropped', () {
      // heavy.dart plans from the command as typed (its own default
      // --concurrency is for this machine only), so any -j here is the
      // caller's.
      for (final List<String> j in <List<String>>[
        <String>['-j', '1'],
        <String>['-j1'],
        <String>['-j=1'],
        <String>['--concurrency', '1'],
        <String>['--concurrency=1'],
      ]) {
        expect(
          plan(<String>['test', ...j, 'test/b_test.dart'])!.distArgs,
          <String>['--concurrency=1', 'test/b_test.dart'],
          reason: j.join(' '),
        );
      }
      expect(plan(<String>['test', '-j', 'x']), isNull);
      expect(plan(<String>['test', '--concurrency=0']), isNull);
      expect(
        plan(<String>['test', 'test/b_test.dart'])!.distArgs,
        isNot(contains(startsWith('--concurrency'))),
      );
    });

    test('no paths: the whole of test/', () {
      expect(plan(<String>['test', '--no-pub'])!.distArgs, <String>[]);
    });

    test('value options are sent in --name=value form', () {
      expect(
        plan(<String>[
          'test',
          '--plain-name',
          'testRestore',
          '-x',
          'golden',
          '--tags=slow',
          'test/reader',
        ])!.distArgs,
        <String>[
          '--plain-name=testRestore',
          '--exclude-tags=golden',
          '--tags=slow',
          'test/reader',
        ],
      );
    });

    test('stays here when it writes files here or cannot be shipped', () {
      for (final List<String> args in <List<String>>[
        <String>['test', '--update-goldens', 'test/b_test.dart'],
        <String>['test', '--coverage', '--merge-coverage'],
        <String>['test', '--coverage=x'],
        <String>['test', '--file-reporter=json:out.json'],
        <String>['test', '--total-shards=2', '--shard-index=0'],
        <String>['test', '--plain-name', 'has space'],
        <String>['test', '--name', r'a$(rm)'],
        <String>['test', 'integration_test/app_test.dart'],
        <String>['test', 'test/missing_test.dart'],
        <String>['test', 'test/../lib/x.dart'],
        <String>['test', '-v'],
        // Not flutter test flags: every batch would fail its argument
        // parsing (2026-11-30, the removed dist_test options).
        <String>['test', '--config', 'test/b_test.dart'],
        <String>['test', '--offload'],
        <String>['test', '--busy-retries=3'],
        <String>['test', '--no-such-flag'],
      ]) {
        expect(plan(args), isNull, reason: args.join(' '));
      }
    });

    test('bare flags: only the ones the batch runner takes go out', () {
      expect(
        plan(<String>[
          'test',
          '--experimental-faster-testing',
          '--fail-fast',
          'test/b_test.dart',
        ])!.distArgs,
        <String>[
          '--experimental-faster-testing',
          '--fail-fast',
          'test/b_test.dart',
        ],
      );
      // dart test has no --experimental-faster-testing; it has
      // --chain-stack-traces, flutter test does not.
      expect(
        planIn('packages/fushi_engine', <String>[
          _dart,
          'test',
          '--experimental-faster-testing',
        ]),
        isNull,
      );
      expect(
        planIn('packages/fushi_engine', <String>[
          _dart,
          'test',
          '--chain-stack-traces',
        ])!.distArgs,
        contains('--chain-stack-traces'),
      );
      expect(plan(<String>['test', '--chain-stack-traces']), isNull);
    });

    test('parseDistTestArgs names what it refuses', () {
      for (final (List<String> args, String why) in <(List<String>, String)>[
        (<String>['--config', 'x.json'], '--config'),
        (<String>['--update-goldens'], 'only works on this machine'),
        (<String>['-j', '0'], 'positive'),
        (<String>['--name', 'a b'], 'plain value'),
      ]) {
        final DistTestArgsParse r = parseDistTestArgs(args, dart: false);
        expect(r, isA<DistTestArgsRejected>(), reason: args.join(' '));
        expect((r as DistTestArgsRejected).reason, contains(why));
      }
      final DistTestArgsParse ok = parseDistTestArgs(<String>[
        '--exclude-tags',
        'golden',
        'test/a',
        '-j4',
        '--no-pub',
      ], dart: false);
      expect(ok, isA<DistTestArgs>());
      ok as DistTestArgs;
      expect(ok.options, <String>['--exclude-tags=golden']);
      expect(ok.paths, <String>['test/a']);
      expect(ok.concurrency, 4);
    });

    test(
      '--coverage goes out; the merged lcov lands where flutter puts it',
      () {
        expect(
          plan(<String>['test', '--coverage', 'test/b_test.dart'])!.distArgs,
          <String>[
            '--coverage',
            '--coverage-out=D:/r/fushi/coverage/lcov.info',
            'test/b_test.dart',
          ],
        );
        expect(
          plan(<String>[
            'test',
            '--coverage',
            '--coverage-path',
            r'out\cov.info',
          ])!.distArgs,
          contains('--coverage-out=D:/r/fushi/out/cov.info'),
        );
        expect(
          plan(<String>[
            'test',
            '--coverage',
            '--coverage-path=E:/elsewhere/lcov.info',
          ])!.distArgs,
          contains('--coverage-out=E:/elsewhere/lcov.info'),
        );
      },
    );

    test('only from fushi/ (the app) and only flutter there', () {
      expect(planIn('', <String>[_flutter, 'test']), isNull);
      expect(planIn('fushi/lib', <String>[_flutter, 'test']), isNull);
      expect(
        planIn('fushi', <String>[_dart, 'test', 'test/b_test.dart']),
        isNull,
      );
      expect(
        plan(<String>['build', 'windows']),
        isNull,
        reason: 'no --check-only',
      );
      expect(plan(<String>['drive']), isNull);
    });
  });

  group('package tests', () {
    test('flutter test / dart test from packages/<name> go out with it', () {
      final HeavyOffload? o = planIn('packages/fushi_engine', <String>[
        _dart,
        'test',
        '-j',
        '2',
        'test/reader',
      ]);
      expect(o?.kind, HeavyOffloadKind.test);
      expect(o!.distArgs, <String>[
        '--package=packages/fushi_engine',
        '--concurrency=2',
        'test/reader',
      ]);
      expect(
        planIn('packages/fushi_dictionary', <String>[
          _flutter,
          'test',
          '--coverage',
        ])!.distArgs,
        <String>[
          '--package=packages/fushi_dictionary',
          '--coverage',
          '--coverage-out=D:/r/packages/fushi_dictionary/coverage/lcov.info',
        ],
      );
    });

    test('dart test coverage (VM json), other dirs and other verbs stay', () {
      expect(
        planIn('packages/fushi_engine', <String>[
          _dart,
          'test',
          '--coverage=c',
        ]),
        isNull,
      );
      expect(
        planIn('packages/fushi_engine', <String>[_dart, 'test', '--coverage']),
        isNull,
      );
      expect(
        planIn('packages/fushi_engine/test', <String>[_dart, 'test']),
        isNull,
      );
      expect(planIn('packages/Bad', <String>[_dart, 'test']), isNull);
      expect(planIn('tools/x', <String>[_dart, 'test']), isNull);
    });
  });

  group('compile checks (--check-only)', () {
    test('flutter build from fushi/ and gradlew from fushi/android/', () {
      final HeavyOffload? apk = planIn('fushi', <String>[
        _flutter,
        'build',
        'apk',
        '--release',
        '--no-pub',
        '--target-platform',
        'android-arm64',
      ], checkOnly: true);
      expect(apk?.kind, HeavyOffloadKind.build);
      expect(apk!.distArgs, <String>[
        '--build',
        '--',
        'flutter',
        'build',
        'apk',
        '--release',
        '--target-platform=android-arm64',
      ]);
      expect(
        planIn('fushi/android', <String>[
          r'.\gradlew.bat',
          ':app:assembleRelease',
        ], checkOnly: true)!.distArgs,
        <String>['--build', '--', 'gradlew', ':app:assembleRelease'],
      );
    });

    test('without --check-only, or outside the list, a build stays here', () {
      expect(
        planIn('fushi/android', <String>['gradlew', ':app:assembleRelease']),
        isNull,
      );
      for (final List<String> c in <List<String>>[
        <String>[_flutter, 'build', 'ios'],
        <String>[_flutter, 'build', 'macos'],
        <String>[_flutter, 'build', 'apk', '--dart-define=K=V'],
        <String>[_flutter, 'build', 'windows', '-t', 'lib/x.dart'],
      ]) {
        expect(
          planIn('fushi', c, checkOnly: true),
          isNull,
          reason: c.join(' '),
        );
      }
      expect(
        planIn('fushi', <String>[
          'gradlew',
          'assembleRelease',
        ], checkOnly: true),
        isNull,
        reason: 'gradlew runs from fushi/android/',
      );
      expect(
        planIn('fushi/android', <String>['gradlew', 'clean'], checkOnly: true),
        isNull,
      );
    });
  });

  test('where a directory sits in the checkout', () {
    expect(heavyOffloadWhere(r'D:\R\fushi\android', 'd:/r'), 'fushi/android');
    expect(heavyOffloadWhere('D:/r/', 'D:/r'), '');
    expect(heavyOffloadWhere('D:/rx/fushi', 'D:/r'), isNull);
    expect(
      heavyOffloadWhere('/home/a/r/packages/x', '/home/a/r'),
      'packages/x',
    );
    expect(heavyOffloadWhere('/home/a/R/fushi', '/home/a/r'), isNull);
  });

  group('flutter analyze / dart analyze', () {
    test('the app or paths, fatal-* switches kept, paths before them', () {
      expect(plan(<String>['analyze', '--no-pub'])!.distArgs, <String>[
        '--analyze',
      ]);
      final HeavyOffload o = plan(<String>[
        'analyze',
        '--no-fatal-infos',
        r'lib\src\x.dart',
        'tool',
      ])!;
      expect(o.kind, HeavyOffloadKind.analyze);
      expect(o.distArgs, <String>[
        '--analyze',
        'lib/src/x.dart',
        'tool',
        '--no-fatal-infos',
      ]);
    });

    test('dart analyze from fushi/ with a path into another package', () {
      final HeavyOffloadAnalyze a =
          planIn('fushi', <String>[
                _dart,
                'analyze',
                'lib/main.dart',
                '../packages/fushi_engine/lib/sync',
              ])!
              as HeavyOffloadAnalyze;
      expect(a.work.tool, 'dart', reason: 'the analyzer as typed');
      expect(a.work.dir, 'fushi');
      expect(a.work.paths, <String>[
        'fushi/lib/main.dart',
        'packages/fushi_engine/lib/sync',
      ]);
      expect(a.analyze.command, <String>[
        'dart',
        'analyze',
        'lib/main.dart',
        '../packages/fushi_engine/lib/sync',
      ]);
      expect(a.distArgs, <String>[
        '--analyze',
        '--analyzer=dart',
        'lib/main.dart',
        '../packages/fushi_engine/lib/sync',
      ]);
    });

    test('from packages/<name>/, flutter or dart, into any package', () {
      final HeavyOffloadAnalyze d =
          planIn('packages/fushi_engine', <String>[
                _dart,
                'analyze',
                '--fatal-infos',
              ])!
              as HeavyOffloadAnalyze;
      expect(d.work.tool, 'dart');
      expect(d.work.dir, 'packages/fushi_engine');
      expect(d.work.paths, isEmpty);
      expect(d.work.options, <String>['--fatal-infos']);
      final HeavyOffloadAnalyze f =
          planIn('packages/fushi_engine', <String>[
                _flutter,
                'analyze',
                '--no-pub',
                r'..\..\fushi\lib',
                '../../packages/fushi_core/lib',
              ])!
              as HeavyOffloadAnalyze;
      expect(f.work.tool, 'flutter');
      expect(f.work.paths, <String>['fushi/lib', 'packages/fushi_core/lib']);
      expect(f.analyze.dirPaths, <String>[
        '../../fushi/lib',
        '../../packages/fushi_core/lib',
      ]);
      expect(f.distArgs.take(2), <String>[
        '--analyze',
        '--package=packages/fushi_engine',
      ]);
    });

    test('stays here, saying why, for other options or paths', () {
      for (final (String, List<String>) c in <(String, List<String>)>[
        ('fushi', <String>[_flutter, 'analyze', '--watch']),
        ('fushi', <String>[_flutter, 'analyze', '--write=out.txt']),
        ('fushi', <String>[_flutter, 'analyze', 'lib/missing.dart']),
        ('fushi', <String>[_flutter, 'analyze', '../tool']),
        ('fushi', <String>[_flutter, 'analyze', '../../outside']),
        ('fushi', <String>[_flutter, 'analyze', r'D:\r\fushi\lib']),
        ('fushi', <String>[_flutter, 'analyze', 'lib/a b.dart']),
        ('fushi', <String>[_flutter, 'analyze', r'lib/$(x)']),
        ('fushi', <String>[_flutter, 'analyze', 'lib/.hidden']),
        ('fushi', <String>[_dart, 'analyze', '--no-pub']),
        ('fushi', <String>[_dart, 'analyze', '--format=machine']),
        ('fushi/android', <String>[_flutter, 'analyze']),
        ('', <String>[_dart, 'analyze', 'fushi/lib']),
      ]) {
        final List<String> why = <String>[];
        expect(
          planHeavyOffload(
            c.$2,
            where: c.$1,
            cwd: 'D:/r/${c.$1}',
            checkOnly: false,
            exists: exists,
            whyHere: why.add,
          ),
          isNull,
          reason: c.$2.join(' '),
        );
        expect(why, hasLength(1), reason: c.$2.join(' '));
      }
    });

    test('a test path that does not exist is named (BUG-6499)', () {
      final List<String> missing = <String>[];
      expect(
        planHeavyOffload(
          <String>[_flutter, 'test', 'test/no_such_test.dart?line=3'],
          where: 'fushi',
          cwd: 'D:/r/fushi',
          checkOnly: false,
          exists: (String p) => false,
          missing: missing.add,
        ),
        isNull,
      );
      expect(missing, <String>['test/no_such_test.dart']);
    });

    test('a test that stays here says why too; others say nothing', () {
      final List<String> why = <String>[];
      HeavyOffload? withWhy(String where, List<String> command) =>
          planHeavyOffload(
            command,
            where: where,
            cwd: 'D:/r/$where',
            checkOnly: false,
            exists: exists,
            whyHere: why.add,
          );
      expect(
        withWhy('fushi', <String>[_flutter, 'test', '--update-goldens']),
        isNull,
      );
      expect(why.single, contains('--update-goldens'));
      why.clear();
      expect(withWhy('fushi', <String>[_flutter, 'pub', 'get']), isNull);
      expect(withWhy('fushi', <String>['cargo', 'build']), isNull);
      expect(why, isEmpty);
    });
  });

  test('config: FUSHI_DIST_CONFIG, else the app\'s workers.local.json', () {
    bool only(String path, String p) => p == path;
    expect(
      heavyOffloadConfig(
        <String, String>{'FUSHI_DIST_CONFIG': 'D:/d/w.json'},
        'D:/r/fushi',
        exists: (String p) => only('D:/d/w.json', p),
      ),
      'D:/d/w.json',
    );
    expect(
      heavyOffloadConfig(
        <String, String>{'FUSHI_DIST_CONFIG': 'D:/d/missing.json'},
        'D:/r/fushi',
        exists: (String p) => p != 'D:/d/missing.json',
      ),
      isNull,
      reason: 'a named config that is gone is not silently replaced',
    );
    expect(
      heavyOffloadConfig(
        const <String, String>{},
        'D:/r/fushi',
        exists: (String p) =>
            only('D:/r/fushi/tool/dist_test/workers.local.json', p),
      ),
      'D:/r/fushi/tool/dist_test/workers.local.json',
    );
    expect(
      heavyOffloadConfig(
        const <String, String>{},
        'D:/r/fushi',
        exists: (String p) => false,
      ),
      isNull,
    );
  });

  group('a whole native suite', () {
    List<String>? request(String where, List<String> command) =>
        switch (planIn(where, command)) {
          HeavyOffloadNative(:final SchedNativeWork work) => work.request,
          _ => null,
        };

    test('goes out as the script or cargo command it is', () {
      expect(
        request('.', <String>['bash', 'tool/rust_test.sh', 'fushi_fsrs']),
        <String>['shards', 'fushi_fsrs'],
      );
      // As tool/heavy_enter.sh hands it over.
      expect(
        request('.', <String>[
          'C:/Program Files/Git/usr/bin/bash.exe',
          'D:/r/tool/rust_test.sh',
          'fushi_fsrs',
          '--features',
          'id_audit',
        ]),
        <String>['shards', 'fushi_fsrs', '--features=id_audit'],
      );
      expect(request('.', <String>['bash', 'tool/cpp_test.sh']), <String>[
        'ctest',
        'fushidicts',
      ]);
      expect(
        request('native/fushi_rwkv', <String>['cargo', 'test', '--release']),
        <String>['cargo', 'fushi_rwkv', '--release'],
      );
    });

    test('a few tests, an unknown option and a build stay here', () {
      for (final (String, List<String>) c in <(String, List<String>)>[
        ('.', <String>['bash', 'tool/rust_test.sh', 'fushi_fsrs', 'sync2']),
        ('native/fushi_fsrs', <String>['cargo', 'test', 'sync2']),
        ('native/fushi_fsrs', <String>['cargo', 'test', '--offline']),
        ('native/fushi_fsrs', <String>['cargo', 'build', '--release']),
        ('.', <String>['cargo', 'test']),
        ('.', <String>['bash', 'tool/native_libs.sh']),
        ('.', <String>['ctest', '--test-dir', 'build']),
      ]) {
        expect(request(c.$1, c.$2), isNull, reason: '$c');
      }
    });
  });

  group('a test stays on this machine by what it says itself (BUG-6499)', () {
    HeavyOffload? envPlan(
      List<String> command,
      Map<String, String> env, {
      String where = 'fushi',
      List<String>? why,
    }) => planHeavyOffload(
      command,
      where: where,
      cwd: 'C:/repo/$where',
      checkOnly: false,
      exists: (String p) => true,
      envReadHere: () =>
          heavyEnvReadHere(env, (String n) => n != 'FUSHI_ONLY_A_TOOL_READS'),
      whyHere: why?.add,
    );
    const List<String> app = <String>['flutter', 'test', 'test/a_test.dart'];

    test('a variable the tests read keeps it, and is named', () {
      for (final MapEntry<String, String> e in <String, String>{
        'FUSHI_OP_WIRE_SNAPSHOT_WRITE': '1',
        'SRS_STUDY_VECTORS_WRITE': '1',
        'FUSHI_SRS_REAL_DB': 'D:/db',
        // 0 is a choice too (the release library).
        'FUSHI_FSRS_ID_AUDIT': '0',
      }.entries) {
        final List<String> why = <String>[];
        expect(
          envPlan(app, <String, String>{e.key: e.value}, why: why),
          isNull,
          reason: e.key,
        );
        expect(why.single, contains(e.key));
      }
      expect(
        envPlan(
          <String>['bash', 'tool/rust_test.sh', 'fushi_fsrs'],
          <String, String>{'FUSHI_SRS_REAL_DB': 'D:/db'},
          where: '',
        ),
        isNull,
      );
    });

    test('nothing else does', () {
      for (final Map<String, String> env in <Map<String, String>>[
        <String, String>{},
        <String, String>{'PATH': '/bin', 'TEMP': 'C:/t'},
        <String, String>{'FUSHI_SRS_REAL_DB': ''},
        <String, String>{'FUSHI_ONLY_A_TOOL_READS': '1'},
        <String, String>{
          'FUSHI_HEAVY_OFFLOAD': 'off',
          'FUSHI_DIST_CONFIG': 'x.json',
        },
      ]) {
        expect(envPlan(app, env), isA<HeavyOffloadTest>(), reason: '$env');
      }
      // An analyze reads no variable.
      expect(
        envPlan(
          <String>['flutter', 'analyze'],
          <String, String>{'FUSHI_SRS_REAL_DB': 'D:/db'},
        ),
        isA<HeavyOffloadAnalyze>(),
      );
    });

    test('which variables the tests read comes from the checkout', () {
      final String root = Directory.current.parent.path;
      expect(heavySourcesRead(root, 'FUSHI_SRS_REAL_DB'), isTrue);
      expect(heavySourcesRead(root, 'FUSHI_OP_WIRE_SNAPSHOT_WRITE'), isTrue);
      // The gate sets it for all it runs: it must not keep the gate here.
      expect(heavySourcesRead(root, 'FUSHI_SCHED_NO_CLOUD'), isFalse);
      expect(
        heavySourcesRead(root, 'FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE'),
        isFalse,
      );
    });
  });

  test('the scheduler work of an analyze / a compile check', () {
    final HeavyOffloadAnalyze a =
        plan(<String>['analyze', '--no-fatal-infos', 'tool'])!
            as HeavyOffloadAnalyze;
    expect(a.work.paths, <String>['fushi/tool']);
    expect(a.work.options, <String>['--no-fatal-infos']);
    expect((a.work.tool, a.work.dir), ('flutter', 'fushi'));
    final HeavyOffloadBuild b =
        planIn('fushi/android', <String>[
              'gradlew',
              ':app:assembleRelease',
            ], checkOnly: true)!
            as HeavyOffloadBuild;
    expect(b.work, isA<SchedBuildWork>());
    expect(b.work.build.label, 'gradle :app:assembleRelease');
  });

  group('nested scheduler wrappers and unrecognized commands (issue #6335)', () {
    test(
      'unwraps nested heavy_exec.mjs, heavy.dart and light client wrappers',
      () {
        expect(
          planIn('fushi', <String>[
            'node',
            '/repo/tool/claude_hooks/heavy_exec.mjs',
            _flutter,
            'test',
            'test/b_test.dart',
            '--no-pub',
          ])?.distArgs,
          <String>['test/b_test.dart'],
        );
        expect(
          planIn('fushi', <String>[
            'node',
            '--no-warnings',
            r'D:\repo\tool\claude_hooks\heavy_exec.mjs',
            '--wait-max-min=10',
            _flutter,
            'test',
            'test/b_test.dart',
          ])?.distArgs,
          <String>['test/b_test.dart'],
        );
        expect(
          planIn('packages/fushi_engine', <String>[
            '/repo/tool/claude_hooks/heavy_exec.mjs',
            _dart,
            'test',
            'test/reader',
          ])?.distArgs,
          <String>['--package=packages/fushi_engine', 'test/reader'],
        );
        expect(
          planIn('fushi', <String>[
            'node',
            '/repo/tool/claude_hooks/heavy_exec.mjs',
            _flutter,
            'analyze',
            'lib/src/x.dart',
          ])?.kind,
          HeavyOffloadKind.analyze,
        );
        expect(
          planIn('fushi', <String>[
            'node',
            '/repo/tool/claude_hooks/heavy_exec.mjs',
            '--check-only',
            _flutter,
            'build',
            'apk',
            '--release',
          ])?.kind,
          HeavyOffloadKind.build,
        );
        expect(
          planIn('fushi', <String>[
            _dart,
            'tool/heavy.dart',
            '--no-cache',
            '--',
            _flutter,
            'test',
            'test/b_test.dart',
          ])?.distArgs,
          <String>['test/b_test.dart'],
        );
        expect(
          planIn('fushi', <String>[
            'node',
            '/repo/tool/claude_hooks/heavy_client.mjs',
            'heavy',
            '--',
            _flutter,
            'test',
            'test/b_test.dart',
          ])?.distArgs,
          <String>['test/b_test.dart'],
        );
        expect(
          planIn('fushi', <String>[
            '/repo/fushi/.dart_tool/client-heavy-0123456789abcdef01234567',
            '--',
            _flutter,
            'test',
            'test/b_test.dart',
          ])?.distArgs,
          <String>['test/b_test.dart'],
        );
        expect(
          planIn('fushi', <String>[
            'node',
            '/repo/tool/claude_hooks/heavy_exec.mjs',
            _dart,
            'tool/heavy.dart',
            '--',
            'node',
            '/repo/tool/claude_hooks/heavy_exec.mjs',
            _flutter,
            'test',
            'test/b_test.dart',
          ])?.distArgs,
          <String>['test/b_test.dart'],
        );
        expect(
          planIn('', <String>[
            'node',
            '/repo/tool/claude_hooks/heavy_exec.mjs',
            'bash',
            'tool/rust_test.sh',
            'fushi_fsrs',
          ])?.kind,
          HeavyOffloadKind.native,
        );
      },
    );

    test(
      'a PowerShell script stays with the layer that says how to start it',
      () {
        const String exec = '/repo/tool/claude_hooks/heavy_exec.mjs';
        for (final String script in <String>[
          'tool/x.ps1',
          r'D:\r\tool\X.PS1',
        ]) {
          final List<String> typed = <String>['node', exec, script, '-All'];
          expect(unwrapHeavyCommand(typed).command, typed);
          // The layers around that one go.
          final HeavyUnwrappedCommand outer = unwrapHeavyCommand(<String>[
            _dart,
            'tool/heavy.dart',
            '--',
            ...typed,
          ]);
          expect(outer.command, typed);
          expect(outer.wrappers, <String>['heavy.dart']);
        }
        expect(
          unwrapHeavyCommand(<String>['node', exec, 'bash', 'x.sh']).command,
          <String>['bash', 'x.sh'],
        );
      },
    );

    test('mergeHeavyOwnOptions keeps outer options ahead of inner ones', () {
      expect(
        mergeHeavyOwnOptions(
          <String>['--wait-max-min=5'],
          <String>[
            '--wait-max-min=10',
            '--no-cache',
            '--check-only',
            '--session-env',
            '--project-local',
            '--workspace',
          ],
        ),
        <String>['--wait-max-min=5', '--no-cache', '--check-only'],
      );
    });

    test(
      'unrecognized wrappers and pinned/unsupported test shapes say why they stay here',
      () {
        for (final (List<String> cmd, String expected)
            in <(List<String>, String)>[
              (
                <String>[
                  'node',
                  '/repo/tool/claude_hooks/heavy_exec.mjs',
                  '--project-local',
                  _flutter,
                  'test',
                  'test/b_test.dart',
                ],
                '--project-local',
              ),
              (
                <String>[
                  'node',
                  '/repo/tool/claude_hooks/heavy_exec.mjs',
                  '--workspace',
                  _flutter,
                  'test',
                  'test/b_test.dart',
                ],
                '--workspace',
              ),
              (
                <String>[
                  'node',
                  '/repo/tool/claude_hooks/heavy_exec.mjs',
                  '--unknown-opt',
                  _flutter,
                  'test',
                  'test/b_test.dart',
                ],
                'node',
              ),
              (
                <String>[
                  'node',
                  '-r',
                  './preload.cjs',
                  '/repo/tool/claude_hooks/heavy_exec.mjs',
                  _flutter,
                  'test',
                  'test/b_test.dart',
                ],
                'node',
              ),
              (
                <String>[
                  'node',
                  'tool/other_wrapper.mjs',
                  _flutter,
                  'test',
                  'test/b_test.dart',
                ],
                'node',
              ),
              (<String>['bash', '-c', 'flutter test test/b_test.dart'], 'bash'),
              (
                <String>['timeout', '60', _flutter, 'test', 'test/b_test.dart'],
                'timeout',
              ),
              (<String>['fvm', _flutter, 'test', 'test/b_test.dart'], 'fvm'),
              (
                <String>[_flutter, '--no-color', 'test', 'test/b_test.dart'],
                '--no-color',
              ),
              (<String>[_dart, 'test/b_test.dart'], 'test runner'),
            ]) {
          final List<String> why = <String>[];
          expect(
            planHeavyOffload(
              cmd,
              where: 'fushi',
              cwd: 'D:/r/fushi',
              checkOnly: false,
              exists: exists,
              whyHere: why.add,
            ),
            isNull,
            reason: cmd.join(' '),
          );
          expect(why, hasLength(1), reason: cmd.join(' '));
          expect(why.single, contains(expected), reason: cmd.join(' '));
        }

        // Unrelated non-test / non-analyze commands still stay silent.
        for (final List<String> quiet in <List<String>>[
          <String>[
            'node',
            '/repo/tool/claude_hooks/heavy_exec.mjs',
            '--projects',
            'list',
          ],
          <String>['node', 'tool/other.mjs', '--version'],
          <String>['echo', 'flutter', 'test'],
          <String>[_dart, 'tool/heavy.dart', '--status'],
        ]) {
          final List<String> why = <String>[];
          expect(
            planHeavyOffload(
              quiet,
              where: 'fushi',
              cwd: 'D:/r/fushi',
              checkOnly: false,
              exists: exists,
              whyHere: why.add,
            ),
            isNull,
            reason: quiet.join(' '),
          );
          expect(why, isEmpty, reason: quiet.join(' '));
        }
      },
    );
  });
}
