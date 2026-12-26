// tests-for-changes: fushi/tool/test_flow/heavy_project_cmake.dart
// tests-for-changes: fushi/tool/test_flow/heavy_project_ops.dart
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../tool/test_flow/heavy_project_cmake.dart';
import '../../tool/test_flow/heavy_project_ops.dart';

typedef _Plan = ({
  String dir,
  String verb,
  List<String> args,
  Set<String> markers,
  Set<String> outputs,
});

void main() {
  late Directory tmp;
  late String root;
  void put(String name, String text) {
    File(p.join(root, name))
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  _Plan? plan(String cmd, {String at = '.', bool check = false}) =>
      heavyProjectCmake(
        cmd.split(' '),
        cwd: p.normalize(p.join(root, at)),
        root: root,
        checkOnly: check,
      );

  void cache({
    String source = '.',
    String build = 'build',
    String generator = 'Unix Makefiles',
    String config = 'Debug',
    String extra = '',
  }) {
    String absolute(String name) =>
        p.normalize(p.join(root, name)).replaceAll(r'\', '/');
    put(
      '$build/CMakeCache.txt',
      '# CMake cache fixture with spaces and normalized Windows separators\n'
          'CMAKE_HOME_DIRECTORY:INTERNAL=${absolute(source)}\n'
          'CMAKE_CACHEFILE_DIR:INTERNAL=${absolute(build)}\n'
          'CMAKE_GENERATOR:INTERNAL=$generator\n'
          'CMAKE_BUILD_TYPE:STRING=$config\n'
          'CMAKE_CXX_COMPILER:FILEPATH=/usr/bin/c++\n'
          'CMAKE_CXX_FLAGS_DEBUG:STRING=-g\n'
          'BUILD_TESTING:BOOL=ON\n'
          'sample_SOURCE_DIR:STATIC=${absolute(source)}\n'
          '$extra\n',
    );
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cmake_request_');
    root = p.join(tmp.path, 'project name');
    put('CMakeLists.txt', 'project(sample)\n');
    Directory(p.join(root, '.git')).createSync();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test(
    'CTest from a build directory and --test-dir preserve the same source and selectors',
    () {
      put('native/lib/CMakeLists.txt', 'project(lib)\n');
      cache(source: 'native/lib', build: 'out/existing');
      const String flags =
          r'-C Debug -R ^test_1$ -V --output-on-failure -j4 --timeout 120 --no-tests=error';
      final _Plan result = plan('ctest $flags', at: 'out/existing')!;
      expect(result.verb, 'cmake-test');
      expect(result.dir, 'native/lib');
      expect(result.markers, {'native/lib/CMakeLists.txt'});
      expect(result.outputs, {'out/existing'});
      expect(result.args, <String>[
        '--config=Debug',
        '--parallel=4',
        '--output-on-failure',
        '--verbose',
        r'--tests-regex=^test_1$',
        '--timeout=120',
        '--no-tests=error',
      ]);
      final _Plan other = plan('ctest.exe --test-dir out/existing $flags')!;
      expect(other.dir, result.dir);
      expect(other.args, result.args);
      expect(other.outputs, result.outputs);
      expect(heavyProjectToolArgs(result.verb, result.args), isTrue);
      expect(result.args.join(' '), isNot(contains(tmp.path)));
    },
  );

  test('only explicit compile checks or test targets are portable', () {
    cache(config: 'RelWithDebInfo');
    expect(plan('cmake --build build'), isNull);
    expect(plan('cmake --build build -t my_app'), isNull);
    final _Plan build = plan(
      'cmake --build build -t my_app --parallel 2',
      check: true,
    )!;
    expect(build.verb, 'cmake-build');
    expect(build.args, <String>[
      '--config=RelWithDebInfo',
      '--parallel=2',
      '--target=my_app',
    ]);
    for (final String target in ['test', 'RUN_TESTS']) {
      final _Plan tests = plan('cmake --build build --target $target')!;
      expect(tests.verb, 'cmake-test');
      expect(tests.args, ['--config=RelWithDebInfo']);
    }
    expect(plan('ctest --test-dir build -C Debug'), isNull);
    expect(plan('cmake --build build --config Release', check: true), isNull);
  });

  test(
    'conventional source discovery never invents a release build or exclusions',
    () {
      expect(plan('ctest')!.args, isEmpty);
      expect(plan('ctest --test-dir build')!.outputs, isEmpty);
      expect(plan('cmake --build build', check: true)!.args, isEmpty);
      put('packages/a/CMakeLists.txt', 'project(a)');
      Directory(p.join(root, 'packages/a/build')).createSync();
      final _Plan tests = plan('ctest', at: 'packages/a/build')!;
      expect(tests.dir, 'packages/a');
      expect(tests.markers, {'packages/a/CMakeLists.txt'});
      expect(tests.outputs, isEmpty);
      expect(plan('ctest --test-dir somewhere'), isNull);
      put('packages/a/build/CTestTestfile.cmake', '');
      expect(plan('ctest', at: 'packages/a/build'), isNull);
    },
  );

  test('multi-config requires a known configuration', () {
    cache(
      generator: 'Ninja Multi-Config',
      config: '',
      extra: 'CMAKE_CONFIGURATION_TYPES:STRING=Debug;Release',
    );
    expect(plan('ctest --test-dir build'), isNull);
    expect(plan('ctest --test-dir build -C MinSizeRel'), isNull);
    expect(plan('ctest --test-dir build --build-config Release')!.args, [
      '--config=Release',
    ]);
  });

  test(
    'keep side effects, unknown argv and malformed options on the caller',
    () {
      for (final String cmd in <String>[
        'tools/ctest',
        './cmake --build build',
        'cmake -S . -B build',
        'cmake --build build --target x y',
        'cmake --build build --target test -t api',
        'cmake --build build --clean-first',
        'cmake --build build -- -jspecial',
        'cmake --build build --target ../file',
        'cmake --build build --target test;run',
        'cmake --build build --config Custom',
        'ctest -R',
        'ctest --timeout 0',
        'ctest --output-junit tests.xml',
        'ctest -N',
        'ctest --preset',
        'ctest --test-dir build --test-dir elsewhere',
        'ctest -R ../outside',
        'ctest -R A|B',
        'ctest -C Debug -C Debug',
        'ctest --no-tests=ignore',
        'ctest -j0',
        'ctest -V --verbose',
        'ctest -S run.cmake',
        for (final String t in [
          'install',
          'Publish',
          'foo-clean',
          'package',
          'uninstall',
          'deploy',
        ])
          'cmake --build build --target $t',
      ]) {
        expect(plan(cmd, check: true), isNull, reason: cmd);
      }
    },
  );

  test(
    'cache overrides, dependency paths, stale and ambiguous cache files stay local',
    () {
      for (final String extra in [
        'CMAKE_TOOLCHAIN_FILE:FILEPATH=/opt/custom.cmake',
        'CMAKE_PREFIX_PATH:PATH=/external',
        'Protobuf_DIR:PATH=/opt/sdk',
        'PLAYBACK:BOOL=ON',
        'CMAKE_CXX_FLAGS:STRING=-I/path',
        'CMAKE_CXX_COMPILER_LAUNCHER:STRING=ccache',
        'CMAKE_GENERATOR_PLATFORM:INTERNAL=ARM64',
        'CMAKE_HOME_DIRECTORY:INTERNAL=/outside',
        '//No help, variable specified on the command line.\nFEATURE:STRING=yes',
        'not a CMake cache',
      ]) {
        cache(extra: extra);
        expect(plan('ctest --test-dir build'), isNull, reason: extra);
      }
      cache(generator: 'Visual Studio 17 2022');
      expect(plan('ctest --test-dir build -C Release'), isNull);
      cache(build: 'build', source: tmp.path);
      expect(plan('ctest --test-dir build'), isNull);
      cache(build: '.');
      expect(plan('ctest'), isNull);
    },
  );

  test('default Ninja and Visual Studio cache metadata stays off the wire', () {
    const String install =
        'CMAKE_INSTALL_PREFIX:PATH=C:/Program Files (x86)/sample\n'
        'CMAKE_PROJECT_NAME:STATIC=sample\nCMAKE_EDIT_COMMAND:INTERNAL=cmake-gui.exe\n'
        'CMAKE_LIST_FILE_NAME:INTERNAL=CMakeLists.txt\n';
    cache(
      generator: 'Ninja',
      extra:
          '${install}CMAKE_MAKE_PROGRAM:FILEPATH=C:/PROGRA~1/CMake/Ninja/ninja.exe',
    );
    expect(plan('ctest --test-dir build')!.args, <String>['--config=Debug']);
    const String vs =
        '${install}CMAKE_GENERATOR_INSTANCE:INTERNAL=C:/Program Files/Microsoft Visual Studio/2022/Community\n'
        'CMAKE_CONFIGURATION_TYPES:STRING=Debug;Release;MinSizeRel;RelWithDebInfo\n'
        'CMAKE_LINKER:FILEPATH=C:/Program Files/Microsoft Visual Studio/2022/Community/VC/Tools/MSVC/14.44.35207/bin/Hostx64/x64/link.exe\n'
        'CMAKE_CXX_FLAGS:STRING=/DWIN32 /D_WINDOWS /GR /EHsc\n'
        'CMAKE_CXX_FLAGS_RELEASE:STRING=/O2 /Ob2 /DNDEBUG\n'
        'CMAKE_EXE_LINKER_FLAGS:STRING=/machine:x64\n'
        'CMAKE_EXE_LINKER_FLAGS_DEBUG:STRING=/debug /INCREMENTAL\n'
        'CMAKE_EXECUTABLE_FORMAT:INTERNAL=Unknown\nCMAKE_RANLIB:INTERNAL=:\n';
    cache(generator: 'Visual Studio 17 2022', config: '', extra: vs);
    expect(plan('ctest --test-dir build -C Release')!.args, <String>[
      '--config=Release',
    ]);
    expect(plan('ctest --test-dir build'), isNull);
    for (final String invalid in <String>[
      vs.replaceFirst('/EHsc', '/EHsc /DENABLE_PRIVATE'),
      vs.replaceFirst('x64\n', 'arm64\n'),
      vs.replaceFirst('(x86)/sample', '(x86)/another'),
      '$vs\nCMAKE_GENERATOR_PLATFORM:INTERNAL=ARM64',
    ]) {
      cache(generator: 'Visual Studio 17 2022', config: '', extra: invalid);
      expect(plan('ctest --test-dir build -C Release'), isNull);
    }
  });

  test('no exclusion can swallow checkout sources or cross a repository', () {
    put('out/src/CMakeLists.txt', 'project(nested)');
    cache(build: 'out', source: 'out/src');
    expect(plan('ctest --test-dir out'), isNull);
    cache(build: 'nested', source: 'out/src');
    put('nested/.git', 'gitdir: elsewhere');
    expect(plan('ctest --test-dir nested'), isNull);
    expect(plan('ctest --test-dir ../build'), isNull);
    cache();
    put('build/CMakeLists.txt', 'project(other)');
    expect(plan('ctest --test-dir build'), isNull);
  });

  void presets({
    Map<String, Object?> base = const <String, Object?>{},
    Map<String, Object?> test = const <String, Object?>{},
  }) {
    put(
      'CMakePresets.json',
      jsonEncode({
        'version': 6,
        'configurePresets': [
          {
            'name': 'base',
            'hidden': true,
            'generator': 'Ninja',
            'binaryDir': r'${sourceDir}/out/${presetName}',
            'cacheVariables': {
              'CMAKE_BUILD_TYPE': {'type': 'STRING', 'value': 'Debug'},
            },
            ...base,
          },
          {'name': 'dev', 'inherits': 'base'},
        ],
        'buildPresets': [
          {
            'name': 'library',
            'configurePreset': 'dev',
            'targets': ['core'],
            'jobs': 3,
          },
          {'name': 'tests', 'configurePreset': 'dev', 'targets': 'test'},
        ],
        'testPresets': [
          {
            'name': 'defaults',
            'hidden': true,
            'configurePreset': 'dev',
            'execution': {'timeout': 90, 'jobs': 2, 'noTestsAction': 'error'},
          },
          {
            'name': 'smoke',
            'inherits': ['defaults'],
            'output': {'outputOnFailure': true, 'verbosity': 'verbose'},
            'filter': {
              'include': {'name': r'^unit$'},
            },
            ...test,
          },
        ],
      }),
    );
  }

  test('portable presets are reduced to values, not names or paths', () {
    presets();
    cache(build: 'out/dev', generator: 'Ninja');
    final _Plan test = plan('ctest --preset smoke -j3')!;
    expect(test.markers, {'CMakeLists.txt', 'CMakePresets.json'});
    expect(test.outputs, {'out/dev'});
    expect(test.args, <String>[
      '--config=Debug',
      '--parallel=3',
      '--output-on-failure',
      '--verbose',
      r'--tests-regex=^unit$',
      '--timeout=90',
      '--no-tests=error',
    ]);
    expect(plan('cmake --build --preset library'), isNull);
    expect(plan('cmake --build --preset library', check: true)!.args, [
      '--config=Debug',
      '--parallel=3',
      '--target=core',
    ]);
    expect(plan('cmake --build --preset=tests')!.verb, 'cmake-test');
    expect(plan('ctest --preset smoke -C Release'), isNull);
    expect(plan('ctest --preset missing'), isNull);
    expect(plan('ctest --preset defaults'), isNull);
  });

  test(
    'private, cyclic, machine-dependent or unrepresentable presets stay local',
    () {
      for (final Map<String, Object?> base in <Map<String, Object?>>[
        {
          'environment': {'TEST_ROOT': 'local'},
        },
        {'toolchainFile': 'other.cmake'},
        {'condition': false},
        {'inherits': 'dev'},
        {'binaryDir': '../outside'},
        {'binaryDir': r'$env{HOME}/build'},
        {
          'cacheVariables': {'MY_FEATURE': true},
        },
      ]) {
        presets(base: base);
        expect(plan('ctest --preset smoke'), isNull, reason: '$base');
      }
      presets(
        test: {
          'output': {'outputJUnitFile': 'local.xml'},
        },
      );
      expect(plan('ctest --preset smoke'), isNull);
      presets();
      put('CMakeUserPresets.json', '{}');
      expect(plan('ctest --preset smoke'), isNull);
    },
  );

  test('an out-of-tree junction cannot supply the source or the test tree', () {
    final String outside = p.join(tmp.path, 'outside');
    final Directory build = Directory(p.join(outside, 'build'))
      ..createSync(recursive: true);
    File(p.join(outside, 'CMakeLists.txt')).writeAsStringSync('project(other)');
    Link(p.join(root, 'nested')).createSync(build.parent.path);
    expect(plan('ctest --test-dir nested/build'), isNull);
    expect(plan('ctest', at: 'nested'), isNull);
  });

  test(
    'symlinked cache files and binary directories are never followed',
    () {
      cache();
      final String outside = p.join(tmp.path, 'outside');
      Directory(outside).createSync();
      Link(p.join(root, 'link')).createSync(outside);
      expect(plan('ctest --test-dir link/build'), isNull);
      final String file = p.join(root, 'build', 'CMakeCache.txt');
      final String moved = p.join(outside, 'cache');
      File(file).renameSync(moved);
      Link(file).createSync(moved);
      expect(plan('ctest --test-dir build'), isNull);
    },
    skip: Platform.isWindows
        ? 'needs the Windows symbolic link privilege'
        : false,
  );
}
