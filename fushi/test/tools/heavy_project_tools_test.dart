// tests-for-changes: fushi/tool/test_flow/heavy_project_ops.dart
// tests-for-changes: fushi/tool/test_flow/heavy_project_tools.dart
// tests-for-changes: fushi/tool/test_flow/heavy_guest.dart
// tests-for-changes: fushi/tool/test_flow/heavy_guest_snapshot.dart
// tests-for-changes: fushi/tool/test_flow/heavy_project_review.dart
// tests-for-changes: fushi/tool/test_flow/dist_snapshot.dart
// tests-for-changes: fushi/tool/heavy.dart
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../tool/sched/sched_client.dart' show schedDelegateKnows;
import '../../tool/sched/sched_model.dart' show SchedJobKind;
import '../../tool/sched/sched_work.dart';
import '../../tool/test_flow/heavy_commands.dart';
import '../../tool/test_flow/heavy_guest.dart';
import '../../tool/test_flow/heavy_guest_snapshot.dart';
import '../../tool/test_flow/heavy_project_consent.dart';
import '../../tool/test_flow/heavy_project_ops.dart';
import '../../tool/test_flow/heavy_project_review.dart';
import '../../tool/test_flow/heavy_project_tools.dart';

void main() {
  late Directory tmp;
  late String root;
  late Directory state;
  late String config;
  const String id = '0123456789abcdef0123456789abcdef';
  const String wrapper =
      r'distributionUrl=https\://services.gradle.org/distributions/gradle-8.14.2-bin.zip';
  void put(String file, String body) => File(p.join(root, file))
    ..createSync(recursive: true)
    ..writeAsStringSync(body);
  void git(List<String> args) {
    final ProcessResult r = Process.runSync('git', <String>[
      '-c',
      'user.name=fixture',
      '-c',
      'user.email=fixture@localhost',
      '-c',
      'commit.gpgsign=false',
      ...args,
    ], workingDirectory: root);
    expect(r.exitCode, 0, reason: '${r.stderr}');
  }

  void cache() {
    put(
      'build/CMakeCache.txt',
      'CMAKE_HOME_DIRECTORY:INTERNAL=$root\n'
          'CMAKE_GENERATOR:INTERNAL=Unix Makefiles\nCMAKE_BUILD_TYPE:STRING=Debug\n',
    );
    put('build/binary', 'local artifacts');
  }

  void init() {
    Directory('$root/.git').deleteSync();
    git(<String>['init', '-q']);
    git(<String>[
      'add',
      '--',
      'go.mod',
      'CMakeLists.txt',
      'build.gradle.kts',
      'tests/Unit.csproj',
    ]);
    git(<String>['commit', '-qm', 'fixture']);
    File(config).writeAsStringSync('{"workers":[]}');
    File('${tmp.path}/codex.local.json').writeAsStringSync(
      jsonEncode(<String, Object?>{
        'machines': 1,
        'box': 'https://github.com/example/testing.git',
        'env': 'asenvcfg_testing',
      }),
    );
  }

  HeavyGuestTarget? candidate(
    String line, {
    String dir = '',
    bool check = false,
  }) => heavyProjectCandidate(
    line.split(' '),
    cwd: p.join(root, dir),
    projectId: id,
    checkOnly: check,
  );
  HeavyProjectReview review(String line, {bool check = false}) =>
      heavyReviewProject(
        line.split(' '),
        cwd: root,
        environment: const <String, String>{},
        stateDir: state,
        workersConfig: config,
        mayAsk: true,
        checkOnly: check,
      );

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('guest_tools_');
    root = p.join(tmp.path, 'example project').replaceAll(r'\', '/');
    state = Directory(p.join(tmp.path, 'state'));
    config = p.join(tmp.path, 'workers.local.json');
    Directory('$root/.git').createSync(recursive: true);
    put('go.mod', 'module example.invalid/demo\n\ngo 1.22\n');
    put('lib/hello.go', 'package lib\n');
    put(
      'tests/Unit.csproj',
      '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup>'
          '<TargetFramework>net8.0</TargetFramework></PropertyGroup></Project>',
    );
    put(
      'Demo.slnx',
      '<Solution><Project Path="tests/Unit.csproj" /></Solution>',
    );
    put('CMakeLists.txt', 'project(demo)\n');
    put('build.gradle.kts', 'plugins { java }\n');
    put('gradlew', '#!/bin/sh\n');
    put('gradlew.bat', '@echo off\n');
    put('gradle/wrapper/gradle-wrapper.properties', '$wrapper\n');
    put('gradle/wrapper/gradle-wrapper.jar', 'temporary test fixture');
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Read-only Git objects may remain open briefly on Windows.
    }
  });

  test(
    'one project can select every registered profile but only its typed operation reaches the worker',
    () {
      cache();
      final Set<String> seen = <String>{};
      for (final (
            String cmd,
            String verb,
            List<String> args,
            Set<String> requiredTools,
          )
          in <(String, String, List<String>, Set<String>)>[
            (
              'go test ./... -v -count 1 -run TestA',
              'go-test',
              <String>['-v', '-count=1', '-run=TestA', './...'],
              <String>{'go'},
            ),
            (
              'go vet ./lib/...',
              'go-vet',
              <String>['./lib/...'],
              <String>{'go'},
            ),
            ('go build ./...', 'go-build', <String>['./...'], <String>{'go'}),
            (
              'dotnet test tests/Unit.csproj -c Release -f net8.0 --filter Name~Fast',
              'dotnet-test',
              <String>[
                'tests/Unit.csproj',
                '--configuration=Release',
                '--framework=net8.0',
                '--filter=Name~Fast',
              ],
              <String>{'dotnet-sdk'},
            ),
            (
              'dotnet build Demo.slnx --nologo',
              'dotnet-build',
              <String>['Demo.slnx', '--nologo'],
              <String>{'dotnet-sdk'},
            ),
            (
              'ctest --test-dir build -R fast --output-on-failure',
              'cmake-test',
              <String>[
                '--config=Debug',
                '--output-on-failure',
                '--tests-regex=fast',
              ],
              <String>{'cmake', 'c-cpp', 'ctest'},
            ),
            (
              'cmake --build build --target all',
              'cmake-build',
              <String>['--config=Debug', '--target=all'],
              <String>{'cmake', 'c-cpp'},
            ),
            for (final String task in <String>[
              'test',
              'check',
              'build',
            ]) ...<(String, String, List<String>, Set<String>)>[
              (
                'gradle --no-daemon $task',
                'gradle-$task',
                <String>[task],
                <String>{'gradle', 'jdk'},
              ),
              (
                './gradlew :module:$task',
                'gradlew-$task',
                <String>[':module:$task'],
                <String>{'jdk'},
              ),
            ],
          ]) {
        final bool check = verb.endsWith('-build');
        final HeavyGuestTarget? t = candidate(cmd, check: check);
        expect(t, isNotNull, reason: cmd);
        final HeavyGuestCommand op = heavyGuestCommand(
          cmd.split(' '),
          t!,
          environment: const <String, String>{},
          checkOnly: check,
        );
        expect(op.here, isNull, reason: cmd);
        expect(op.verb, verb);
        expect(op.args, args);
        seen.add(op.verb);
        expect(t.repo.markers, isNotEmpty);
        final SchedGuestWork work = SchedGuestWork(
          repo: t.repo.id,
          dir: t.dir,
          verb: op.verb,
          args: op.args,
        );
        expect(schedWorkNeeds(work), requiredTools, reason: cmd);
        expect(work.runsTests, verb.endsWith('-test'));
        expect(schedDelegateKnows(82, SchedJobKind.guest, work), isFalse);
        expect(schedDelegateKnows(83, SchedJobKind.guest, work), isTrue);
        expect(work.request('a' * 40), <String>[
          t.repo.id,
          'a' * 40,
          '.',
          '-',
          verb,
          ...args,
        ]);
        expect(jsonEncode(work.toJson()), isNot(contains(root)));
        expect(SchedWork.fromJson(work.toJson()).toJson(), work.toJson());
        expect(
          heavyGuestCommand(
            <String>[...cmd.split(' '), '--different'],
            t,
            environment: const <String, String>{},
            checkOnly: check,
          ).here,
          isNotNull,
        );
      }
      expect(
        seen,
        kHeavyProjectOperations.values.expand((Set<String> v) => v).toSet(),
      );
    },
  );

  test(
    'Windows wrappers, named solutions, Go submodules and bare CTest honor the real working directory',
    () {
      cache();
      put('tools/go.mod', 'module example.invalid/tools\n');
      expect(
        candidate(r'.\gradlew.bat test --tests demo.Class.*')?.tool?.spec.args,
        <String>['test', '--tests=demo.Class.*'],
      );
      expect(
        candidate('dotnet test')?.repo.markers,
        contains('tests/Unit.csproj'),
      );
      expect(candidate('dotnet test tests')?.tool?.spec.args, <String>[
        'tests/Unit.csproj',
      ]);
      expect(candidate('dotnet test', dir: 'tests')?.dir, 'tests');
      expect(candidate('go test ./...', dir: 'tools')?.repo.markers, <String>{
        'tools/go.mod',
      });
      expect(candidate('ctest', dir: 'build')?.dir, '');
      expect(
        candidate('cmake --build build --target test')?.tool?.spec.verb,
        'cmake-test',
      );
      expect(
        candidate(
          'go build -o ${Platform.isWindows ? 'NUL' : '/dev/null'} ./...',
        )?.tool?.spec.verb,
        'go-build',
      );
      expect(
        candidate(
          'go build -o ${Platform.isWindows ? '/dev/null' : 'nul'} ./...',
        ),
        isNull,
      );
    },
  );

  test(
    'build products, machine options and code execution flags remain local',
    () {
      cache();
      for (final String build in <String>[
        'go build ./...',
        'cmake --build build',
        'dotnet build',
        'gradle build',
        './gradlew build',
      ]) {
        expect(candidate(build), isNull, reason: build);
        final HeavyGuestTarget t = candidate(build, check: true)!;
        expect(
          heavyGuestCommand(
            build.split(' '),
            t,
            environment: const <String, String>{},
          ).here,
          isNotNull,
        );
      }
      for (final String cmd in <String>[
        'go test ./... -coverprofile=coverage.out',
        'go test -exec=sh ./...',
        'go test ./../outside',
        'go build -o out',
        'go test -c',
        'go test -args secret',
        'go vet -vettool=tool',
        'go generate ./...',
        'dotnet test ../private.csproj',
        'dotnet test -p:Secret=secret',
        'dotnet test --no-build',
        'dotnet test -r win-x64',
        'dotnet publish',
        'dotnet test --collect Coverage',
        'dotnet test --logger custom',
        'dotnet build -o output',
        'gradle -I bootstrap.gradle test',
        'gradle test publish',
        './gradlew assembleRelease',
        'gradle test -Ppassword=secret',
        '../gradlew test',
        'custom/gradlew test',
        r'C:\sdk\gradle.exe test',
        'gradle --offline test',
        'gradle clean',
        'ctest --test-dir ../build',
        'ctest --test-dir build -N',
        'cmake --build build --target install',
        'cmake --build build --target publish',
        'cmake --build build -- -j1',
      ]) {
        expect(candidate(cmd, check: true), isNull, reason: cmd);
      }
      for (final (String line, String key) in <(String, String)>[
        ('go test', 'GOOS'),
        ('dotnet test', 'NuGetPackageSourceCredentials_Private'),
        ('ctest --test-dir build', 'CC'),
        ('./gradlew test', 'ORG_GRADLE_PROJECT_signingKey'),
      ]) {
        final HeavyGuestCommand op = heavyGuestCommand(
          line.split(' '),
          candidate(line)!,
          environment: <String, String>{key: 'private'},
        );
        expect(op.here, isNotNull, reason: key);
        expect(op.args, isEmpty);
      }
    },
  );

  test(
    'wire grammar rejects cross-profile confusion and arbitrary switches',
    () {
      for (final (String profile, String verb, List<String> args)
          in <(String, String, List<String>)>[
            ('go', 'go-test', <String>['-run=Test;echo']),
            ('go', 'go-test', <String>['./..']),
            ('go', 'go-test', <String>['-run=Test', '-run=Other']),
            ('go', 'go-vet', <String>['-v']),
            ('go', 'gradlew-test', <String>['test']),
            ('cmake', 'cmake-test', <String>['--target=test']),
            ('cmake', 'cmake-build', <String>['--target=install']),
            ('gradle', 'gradle-test', <String>['build']),
            ('gradle', 'gradlew-test', <String>['test', '--tests=a\nb']),
            ('dotnet', 'dotnet-test', <String>['/outside.csproj']),
            ('dotnet', 'dotnet-test', <String>['--filter=A;B']),
            ('gradle', 'gradle-check', <String>['check', '--tests=fake']),
          ]) {
        final SchedGuestWork work = SchedGuestWork(
          repo: 'project-$profile-$id',
          dir: '',
          verb: verb,
          args: args,
        );
        expect(work.knownTo(83), isFalse, reason: args.toString());
        expect(() => work.request('b' * 40), throwsFormatException);
      }
    },
  );

  test(
    'wrapper configuration, project references, private feeds and workspaces fail closed',
    () {
      expect(heavyProjectWrapper(wrapper), isTrue);
      for (final String bad in <String>[
        '$wrapper\n$wrapper',
        '$wrapper\nzipStoreBase=PROJECT',
        '$wrapper\nextra=1',
        wrapper.replaceAll('services.gradle.org', 'example.invalid'),
        '$wrapper\nnetworkTimeout=-1',
      ]) {
        put('gradle/wrapper/gradle-wrapper.properties', bad);
        expect(candidate('./gradlew test'), isNull);
      }
      put('go.work', 'go 1.22\nuse ../other');
      expect(candidate('go test'), isNull);
      put(
        'Demo.slnx',
        '<Solution><Project Path="../Other.csproj" /></Solution>',
      );
      expect(candidate('dotnet test'), isNull);
      put('NuGet.Config', '<configuration/>');
      expect(candidate('dotnet test tests/Unit.csproj'), isNull);
      put('local.properties', 'sdk.dir=local');
      expect(candidate('gradle test'), isNull);
    },
  );

  test(
    'the first build stays local, one choice covers the repository but never waives output requirements',
    () {
      init();
      final HeavyProjectStore store = HeavyProjectStore(state);
      final HeavyProjectReview first = review('dotnet build Demo.slnx');
      expect(first.approved, isNull);
      expect(first.notice!.task, 'dotnet build');
      expect(heavyProjectNotice(first.notice!), contains('本地产物'));
      expect(review('go test ./...').notice, isNull);
      store.decide(first.notice!.code, HeavyProjectChoice.allow);
      expect(review('dotnet build Demo.slnx').approved, isNull);
      expect(
        review('dotnet build Demo.slnx', check: true).approved?.tool?.spec.verb,
        'dotnet-build',
      );
      expect(review('go test ./...').approved?.tool?.spec.verb, 'go-test');
      expect(
        review('./gradlew check').approved?.tool?.spec.verb,
        'gradlew-check',
      );
      expect(Directory('${state.path}/guest').existsSync(), isFalse);
      store.decide(first.notice!.code, HeavyProjectChoice.local);
      expect(review('./gradlew check').approved, isNull);
    },
  );

  test(
    'Go compiles a known library without discarding a possible executable',
    () {
      expect(candidate('go build ./lib')?.tool?.spec.verb, 'go-build');
      expect(candidate('go build', dir: 'lib')?.dir, 'lib');
      expect(candidate('go test', dir: 'lib')?.repo.markers, <String>{
        'go.mod',
      });
      expect(candidate('go test ./...', dir: 'lib')?.tool?.spec.args, <String>[
        './...',
      ]);
      put(
        'lib/main_windows.go',
        '//go:build windows\npackage main\nfunc main() {}\n',
      );
      expect(candidate('go build ./lib'), isNull);
      expect(candidate('go build ./lib', check: true), isNotNull);
      put('lib/main_windows.go', '/* not inferred */ package main\n');
      expect(candidate('go build ./lib'), isNull);
      expect(candidate('go build ./...'), isNull);
    },
  );

  test(
    'the first local build cannot leak SDK caches into a later test',
    () async {
      init();
      final HeavyProjectRecord r = review('dotnet test').notice!;
      HeavyProjectStore(state).decide(r.code, HeavyProjectChoice.allow);
      Future<String> names(String command) async {
        final HeavyGuestRepo repo = review(command).approved!.repo;
        final List<String> log = <String>[];
        final source = await heavyGuestSource(
          root,
          repo,
          Directory('${state.path}/guest'),
          log.add,
          workersConfig: config,
        );
        expect(source, isNotNull, reason: log.join('\n'));
        final SchedSnapshot s = source!.snapshot;
        final ProcessResult gitTree = Process.runSync('git', <String>[
          'ls-tree',
          '-r',
          '--name-only',
          s.commit,
        ], workingDirectory: s.repoRoot);
        expect(gitTree.exitCode, 0);
        return gitTree.stdout as String;
      }

      put(
        'tests/obj/project.assets.json',
        jsonEncode(<String, Object?>{
          'project': <String, Object?>{
            'restore': <String, Object?>{
              'projectPath': p.join(root, 'tests', 'Unit.csproj'),
            },
          },
        }),
      );
      put('tests/bin/Debug/net8.0/Unit.dll', 'build output');
      put('tests/bin/Debug/net8.0/Unit.deps.json', '{}');
      final String net = await names('dotnet test');
      expect(net, contains('tests/Unit.csproj'));
      expect(net, isNot(contains('/obj/')));
      expect(net, isNot(contains('/bin/')));
      expect(
        File('$root/tests/bin/Debug/net8.0/Unit.dll').existsSync(),
        isTrue,
      );
      File('$root/tests/obj/project.assets.json').deleteSync();
      put(
        '.gradle/buildOutputCleanup/cache.properties',
        'gradle.version=8.14.2',
      );
      put('build/test-results/test/TEST-Fixture.xml', '<testsuite/>');
      final String jvm = await names('gradle test');
      expect(jvm, contains('build.gradle.kts'));
      expect(jvm, isNot(contains('.gradle/')));
      expect(jvm, isNot(contains('build/test-results/')));
      expect(
        File('$root/build/test-results/test/TEST-Fixture.xml').existsSync(),
        isTrue,
      );
    },
  );

  test(
    'verified out-of-source cache stays out, tracked contents and private properties block the transfer',
    () async {
      init();
      cache();
      final String cmd = 'ctest --test-dir build';
      final HeavyProjectRecord r = review(cmd).notice!;
      HeavyProjectStore(state).decide(r.code, HeavyProjectChoice.allow);
      final HeavyGuestRepo repo = review(cmd).approved!.repo;
      final List<String> log = <String>[];
      Future<SchedSnapshot?> snapshot() async => (await heavyGuestSource(
        root,
        repo,
        Directory('${state.path}/guest'),
        log.add,
        workersConfig: config,
      ))?.snapshot;
      put('gradle.properties', 'org.gradle.parallel=true\n');
      final SchedSnapshot? clean = await snapshot();
      expect(clean, isNotNull, reason: log.join('\n'));
      final ProcessResult listing = Process.runSync('git', <String>[
        'ls-tree',
        '-r',
        '--name-only',
        clean!.commit,
      ], workingDirectory: clean.repoRoot);
      expect(listing.exitCode, 0);
      final String names = listing.stdout as String;
      expect(names, contains('CMakeLists.txt'));
      expect(names, contains('gradle.properties'));
      expect(names, isNot(contains('build/')));
      expect(File('$root/build/binary').existsSync(), isTrue);
      put('gradle.properties', 'repositoryPassword=example\n');
      expect(await snapshot(), isNull);
      File('$root/gradle.properties').deleteSync();
      put('NuGet.Config', '<configuration/>');
      expect(await snapshot(), isNull);
      File('$root/NuGet.Config').deleteSync();
      put('build/src.txt', 'tracked source');
      git(<String>['add', '--', 'build/src.txt']);
      expect(await snapshot(), isNull);
      for (final String file in <String>[
        '.gradle/cache.dat',
        'NuGet.Config',
        'config/cmakeuserpresets.json',
        'local/CMakeCache.txt',
        'tests/obj/project.assets.json',
      ]) {
        expect(heavyProjectPrivatePath(file), isTrue, reason: file);
      }
    },
  );
}
