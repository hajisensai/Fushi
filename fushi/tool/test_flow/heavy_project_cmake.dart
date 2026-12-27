// Resolve a local CMake invocation to the small subset a clean Linux build
// can reproduce. Only the selected configuration crosses the wire.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'heavy_project_ops.dart';

typedef _Json = Map<String, Object?>;
typedef _Options = Map<String, String>;

Never _local() => throw const FormatException('local CMake configuration');

/// The outputs set contains only positively identified, out-of-source binary
/// directories. It is a local exclusion list, never a worker destination.
({
  String dir,
  String verb,
  List<String> args,
  Set<String> markers,
  Set<String> outputs,
})?
heavyProjectCmake(
  List<String> command, {
  required String cwd,
  required String root,
  required bool checkOnly,
}) {
  if (command.isEmpty || !p.isAbsolute(root) || !p.isAbsolute(cwd)) return null;
  final String exe = command.first.toLowerCase().replaceFirst(
    RegExp(r'\.exe$'),
    '',
  );
  if (exe != 'ctest' && exe != 'cmake') return null;
  try {
    final bool ctest = exe == 'ctest';
    final _Options options = _parse(command.skip(1).toList(), ctest);
    final String? preset = options.remove('preset');
    final String? directory = options.remove('directory');
    final _Project project = _Project(p.normalize(root));
    final String here = project.directory(cwd);
    String? source;
    late final String build;
    if (preset != null) {
      if (directory != null) return null;
      source = here;
      build = project.directory(_preset(here, preset, ctest, options));
    } else {
      build = project.directory(p.join(here, directory ?? '.'));
    }

    final String? target = options.remove('target');
    final bool testing = ctest || target == 'test' || target == 'RUN_TESTS';
    if (!testing && !checkOnly) return null;
    if (!testing && target != null) {
      if (!heavyProjectCmakeTarget(target)) return null;
      options['target'] = target;
    }
    final Set<String> outputs = <String>{};
    final String cache = p.join(build, 'CMakeCache.txt');
    if (_exists(cache)) {
      final String home = project.directory(_cache(cache, options, project));
      if (source != null && !p.equals(source, home)) return null;
      source = home;
      // Excluding a parent directory would remove source files. A nested
      // CMakeLists.txt here could itself be a subproject rather than output.
      if (p.equals(build, home) ||
          p.isWithin(build, home) ||
          _exists(p.join(build, 'CMakeLists.txt'))) {
        return null;
      }
      outputs.add(project.relative(build));
    } else {
      source ??= _conventionalSource(build, project);
    }
    final String dir = project.relative(source);
    if (dir.isNotEmpty &&
        !RegExp(r'^[\w][\w.-]*(?:/[\w][\w.-]*)*$').hasMatch(dir)) {
      return null;
    }
    final String manifest = p.join(source, 'CMakeLists.txt');
    if (!_regular(manifest) ||
        _exists(p.join(source, 'CMakeUserPresets.json'))) {
      return null;
    }

    final String verb = testing ? 'cmake-test' : 'cmake-build';
    final List<String> args = <String>[
      for (final String name in const <String>[
        'config',
        'parallel',
        'target',
        'output-on-failure',
        'verbose',
        'tests-regex',
        'timeout',
        'no-tests',
      ])
        if (options[name] case final String value)
          value.isEmpty ? '--$name' : '--$name=$value',
    ];
    if (!heavyProjectToolArgs(verb, args)) return null;
    return (
      dir: dir,
      verb: verb,
      args: args,
      outputs: outputs,
      markers: <String>{
        project.relative(manifest),
        if (preset != null)
          project.relative(p.join(source, 'CMakePresets.json')),
      },
    );
  } on FormatException {
    return null;
  } on FileSystemException {
    return null;
  } on ArgumentError {
    return null;
  }
}

bool _exists(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) !=
    FileSystemEntityType.notFound;

bool _regular(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) ==
    FileSystemEntityType.file;

String _read(String path) {
  final File file = File(path);
  if (!_regular(path) || file.lengthSync() > 2 * 1024 * 1024) _local();
  final String text = file.readAsStringSync();
  if (text.contains('\x00')) _local();
  return text;
}

class _Project {
  _Project(this.root);
  final String root;

  String relative(String path) {
    final String rel = p.relative(path, from: root);
    return rel == '.' ? '' : rel.replaceAll(r'\', '/');
  }

  // Check existing components before reading anything below them, including
  // when the final build directory has not yet been created.
  String directory(String path) {
    if (p.split(path).contains('..')) _local();
    if (!p.isAbsolute(path) || path.contains(RegExp(r'[\x00\r\n]'))) _local();
    final String value = p.normalize(path);
    if (p.equals(value, root)) return root;
    if (!p.isWithin(root, value)) _local();
    String current = root;
    for (final String part in p.split(p.relative(value, from: root))) {
      if (part.toLowerCase() == '.git') _local();
      current = p.join(current, part);
      final FileSystemEntityType type = FileSystemEntity.typeSync(
        current,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) break;
      if (type != FileSystemEntityType.directory ||
          _exists(p.join(current, '.git'))) {
        _local();
      }
      if (Platform.isWindows &&
          !p.equals(
            Directory(current).resolveSymbolicLinksSync(),
            p.join(
              Directory(root).resolveSymbolicLinksSync(),
              p.relative(current, from: root),
            ),
          )) {
        _local();
      }
    }
    return value;
  }
}

String _conventionalSource(String build, _Project project) {
  if (_regular(p.join(build, 'CMakeLists.txt'))) return build;
  if (_exists(p.join(build, 'CTestTestfile.cmake')) ||
      _exists(p.join(build, 'CMakeFiles'))) {
    _local();
  }
  // Never guess an arbitrary ancestor in a monorepo. The caller checks
  // that the resulting path and CMakeLists.txt are in this checkout.
  if (p.basename(build) == 'build') {
    final String parent = project.directory(p.dirname(build));
    if (p.basename(parent) == 'out' &&
        !_regular(p.join(parent, 'CMakeLists.txt'))) {
      return project.directory(p.dirname(parent));
    }
    return parent;
  }
  _local();
}

_Options _parse(List<String> args, bool ctest) {
  final _Options result = <String, String>{};
  void add(String key, String value) {
    if (result.containsKey(key)) _local();
    result[key] = value;
  }

  int at = 0;
  String take() {
    if (at == args.length) _local();
    final String word = args[at++];
    if (word.isEmpty ||
        word.startsWith('-') ||
        word.contains(RegExp(r'[\x00\r\n]'))) {
      _local();
    }
    return word;
  }

  if (!ctest) {
    if (args.length < 2 || args[at++] != '--build') _local();
    if (!args[at].startsWith('--preset')) add('directory', take());
  }
  while (at < args.length) {
    final String word = args[at++];
    final int eq = word.startsWith('--') ? word.indexOf('=') : -1;
    final String name = eq < 0 ? word : word.substring(0, eq);
    String value() {
      if (eq < 0) return take();
      final String v = word.substring(eq + 1);
      if (v.isEmpty || v.startsWith('-') || v.contains(RegExp(r'[\x00\r\n]'))) {
        _local();
      }
      return v;
    }

    switch (name) {
      case '--preset':
        add('preset', value());
      case '--test-dir' when ctest:
        add('directory', value());
      case '--config' when !ctest:
      case '-C' || '--build-config' when ctest:
        add('config', value());
      case '-t' || '--target' when !ctest:
        add('target', value());
      case '--parallel' || '-j':
        add('parallel', value());
      case '-R' || '--tests-regex' when ctest:
        add('tests-regex', value());
      case '--timeout' when ctest:
        add('timeout', value());
      case '--no-tests' when ctest && eq >= 0:
        add('no-tests', value());
      case '--output-on-failure' when ctest && eq < 0:
        add('output-on-failure', '');
      case '--verbose' || '-V' when ctest && eq < 0:
        add('verbose', '');
      default:
        if (!RegExp(r'^-j[1-9][0-9]*$').hasMatch(word)) _local();
        add('parallel', word.substring(2));
    }
  }
  return result;
}

// A clean configure omits local cache entries. Accept generated bookkeeping,
// defaults and the build type, never a selected SDK, dependency or user flag.
String _cache(String file, _Options options, _Project project) {
  final Map<String, String> cache = <String, String>{};
  final RegExp entry = RegExp(r'^([^:=]+):([A-Z]+)=(.*)$');
  bool explicit = false;
  bool windowsDefaults = false;
  for (final String line in const LineSplitter().convert(_read(file))) {
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('//')) {
      if (line.contains('specified on the command line')) explicit = true;
      continue;
    }
    final RegExpMatch? match = entry.firstMatch(line);
    if (match == null) _local();
    final String key = match[1]!;
    final String type = match[2]!;
    final String value = match[3]!;
    if (cache.containsKey(key)) _local();
    cache[key] = value;
    if (type == 'STATIC' && RegExp(r'_(SOURCE|BINARY)_DIR$').hasMatch(key)) {
      if (!p.isAbsolute(value) ||
          !(p.equals(project.root, value) || p.isWithin(project.root, value))) {
        _local();
      }
    }
    if (key == 'CMAKE_FIND_PACKAGE_REDIRECTS_DIR' &&
        (!p.isAbsolute(value) ||
            !p.equals(
              p.normalize(value),
              p.join(p.dirname(file), 'CMakeFiles', 'pkgRedirects'),
            ))) {
      _local();
    }
    if (key != 'CMAKE_BUILD_TYPE' &&
        (explicit || !_generated(key, type, value))) {
      if (explicit || !_windowsGenerated(key, value)) _local();
      windowsDefaults = true;
    }
    explicit = false;
  }
  final String? location = cache['CMAKE_CACHEFILE_DIR'];
  if (location != null &&
      (!p.isAbsolute(location) ||
          !p.equals(p.normalize(location), p.dirname(file)))) {
    _local();
  }
  final String? generator = cache['CMAKE_GENERATOR'];
  final String? multi = cache['CMAKE_CONFIGURATION_TYPES'];
  final bool visual =
      generator != null &&
      RegExp(
        r'^Visual Studio (?:16 2019|17 2022|18 2026)$',
      ).hasMatch(generator);
  if (visual || windowsDefaults) {
    final String? prefix = cache['CMAKE_INSTALL_PREFIX'];
    if ((!visual &&
            generator != 'Ninja' &&
            generator != 'Ninja Multi-Config') ||
        prefix == null ||
        !_windowsGenerated('CMAKE_INSTALL_PREFIX', prefix) ||
        p.posix.basename(prefix) != cache['CMAKE_PROJECT_NAME'] ||
        (visual &&
            (multi == null ||
                multi.isEmpty ||
                (cache['CMAKE_GENERATOR_INSTANCE'] ?? '').isEmpty))) {
      _local();
    }
  }
  if (!visual) _generator(generator);
  if (generator == 'Ninja Multi-Config' ||
      (multi != null && multi.isNotEmpty)) {
    if (options['config'] == null ||
        multi == null ||
        !multi.split(';').contains(options['config'])) {
      _local();
    }
  }
  _configuration(options, cache['CMAKE_BUILD_TYPE']);
  return cache['CMAKE_HOME_DIRECTORY'] ?? _local();
}

void _generator(Object? name) {
  if (name != null &&
      name != 'Ninja' &&
      name != 'Unix Makefiles' &&
      name != 'Ninja Multi-Config') {
    _local();
  }
}

void _configuration(_Options options, String? config) {
  if (config == null || config.isEmpty) return;
  if ((options['config'] ??= config) != config) _local();
}

// A Windows Ninja / VS cache has generator-owned defaults even for a
// project with no compile options. Translate the configuration name only.
// Paths, MSVC command lines, SDK choices and user flags never go on the wire.
bool _windowsGenerated(String key, String value) {
  if (key == 'CMAKE_INSTALL_PREFIX') {
    return RegExp(
      r'^[a-z]:/Program Files(?: \(x86\))?/[^/]+$',
      caseSensitive: false,
    ).hasMatch(value);
  }
  if (key == 'CMAKE_MAKE_PROGRAM') {
    return RegExp(
      r'^[a-z]:/[^:\r\n]+/ninja\.exe$',
      caseSensitive: false,
    ).hasMatch(value);
  }
  if (key == 'CMAKE_GENERATOR_INSTANCE') {
    return RegExp(
      r'^[a-z]:/Program Files(?: \(x86\))?/Microsoft Visual Studio/[0-9]+/(?:Community|Professional|Enterprise|BuildTools)$',
      caseSensitive: false,
    ).hasMatch(value);
  }
  if (const <String>{
    'CMAKE_AR',
    'CMAKE_LINKER',
    'CMAKE_C_COMPILER',
    'CMAKE_CXX_COMPILER',
  }.contains(key)) {
    final String exe = switch (key) {
      'CMAKE_AR' => 'lib.exe',
      'CMAKE_LINKER' => 'link.exe',
      _ => 'cl.exe',
    };
    return RegExp(
          r'^[a-z]:/[^:\r\n]+/VC/Tools/MSVC/[0-9.]+/bin/Hostx64/x64/',
          caseSensitive: false,
        ).hasMatch(value) &&
        p.posix.basename(value).toLowerCase() == exe;
  }
  if (key == 'CMAKE_RC_COMPILER') return value == 'rc';
  if (key == 'CMAKE_RC_FLAGS') return value == '-DWIN32';
  if (key == 'CMAKE_RC_FLAGS_DEBUG') return value == '-D_DEBUG';
  if (key == 'CMAKE_CXX_FLAGS') return value == '/DWIN32 /D_WINDOWS /GR /EHsc';
  if (key == 'CMAKE_C_FLAGS') return value == '/DWIN32 /D_WINDOWS';
  if (RegExp(r'^CMAKE_(?:CXX|C)_FLAGS_').hasMatch(key)) {
    return const <String, String>{
          'DEBUG': '/Zi /Ob0 /Od /RTC1',
          'RELEASE': '/O2 /Ob2 /DNDEBUG',
          'MINSIZEREL': '/O1 /Ob1 /DNDEBUG',
          'RELWITHDEBINFO': '/Zi /O2 /Ob1 /DNDEBUG',
        }[key.split('_').last] ==
        value;
  }
  if (key == 'CMAKE_CXX_STANDARD_LIBRARIES' ||
      key == 'CMAKE_C_STANDARD_LIBRARIES') {
    return value.trim() ==
        'kernel32.lib user32.lib gdi32.lib winspool.lib shell32.lib ole32.lib oleaut32.lib uuid.lib comdlg32.lib advapi32.lib';
  }
  if (RegExp(
    r'^CMAKE_(?:EXE|MODULE|SHARED|STATIC)_LINKER_FLAGS(?:_(?:DEBUG|RELEASE|MINSIZEREL|RELWITHDEBINFO))?$',
  ).hasMatch(key)) {
    return switch (key.split('_').last) {
      'FLAGS' => value == '/machine:x64',
      'DEBUG' || 'RELWITHDEBINFO' => value == '/debug /INCREMENTAL',
      _ => value == '/INCREMENTAL:NO',
    };
  }
  return false;
}

bool _generated(String key, String type, String value) {
  if (type == 'INTERNAL') {
    if (key == 'CMAKE_LIST_FILE_NAME') return value == 'CMakeLists.txt';
    if (key == 'CMAKE_EDIT_COMMAND') return true;
    if (key == 'CMAKE_EXECUTABLE_FORMAT') {
      return const <String>{'Unknown', 'ELF', 'MACHO'}.contains(value);
    }
    if (key == 'CMAKE_RANLIB' && value == ':') return true;
    if (key == 'CMAKE_RC_COMPILER_WORKS' && value == '1') return true;
  }
  if (type == 'UNINITIALIZED') return false;
  if (value.isEmpty || value.endsWith('-NOTFOUND')) return true;
  if (key == 'BUILD_TESTING') return value == 'ON';
  if (key == 'CMAKE_SKIP_INSTALL_RPATH' || key == 'CMAKE_SKIP_RPATH') {
    return const <String>{'NO', 'OFF', 'FALSE', '0'}.contains(value);
  }
  if (const <String>{
    'CMAKE_HOME_DIRECTORY', 'CMAKE_CACHEFILE_DIR', 'CMAKE_GENERATOR',
    'CMAKE_FIND_PACKAGE_REDIRECTS_DIR',
    'CMAKE_CONFIGURATION_TYPES',
    'CMAKE_PROJECT_NAME',
    'CMAKE_PROJECT_DESCRIPTION',
    'CMAKE_PROJECT_HOMEPAGE_URL',
    'CMAKE_EXPORT_COMPILE_COMMANDS',
    'CMAKE_VERBOSE_MAKEFILE',
    'CMAKE_COLOR_MAKEFILE',
    // CTest's generated dashboard settings are not part of a normal test run.
    'SITE',
    'MAKECOMMAND',
    'CTEST_SUBMIT_RETRY_DELAY',
    'CTEST_SUBMIT_RETRY_COUNT',
    'COVERAGE_COMMAND', 'COVERAGE_EXTRA_FLAGS', 'MEMORYCHECK_COMMAND',
    'GITCOMMAND', 'SVNCOMMAND', 'HGCOMMAND', 'CVSCOMMAND',
  }.contains(key)) {
    return true;
  }
  if (key == 'DART_TESTING_TIMEOUT') return value == '1500';
  if (key == 'CMAKE_INSTALL_PREFIX') return value == '/usr/local';
  if (RegExp(
    r'^CMAKE_(?:C|CXX|ASM)_FLAGS_(DEBUG|RELEASE|MINSIZEREL|RELWITHDEBINFO)$',
  ).hasMatch(key)) {
    return const <String, String>{
          'DEBUG': '-g',
          'RELEASE': '-O3 -DNDEBUG',
          'MINSIZEREL': '-Os -DNDEBUG',
          'RELWITHDEBINFO': '-O2 -g -DNDEBUG',
        }[key.split('_').last] ==
        value;
  }
  if (RegExp(
    r'^CMAKE_(?:(?:C|CXX|ASM)_COMPILER(?:_AR|_RANLIB)?|MAKE_PROGRAM|ADDR2LINE|AR|LINKER|NM|OBJCOPY|OBJDUMP|RANLIB|READELF|STRIP|TAPI)$',
  ).hasMatch(key)) {
    return RegExp(r'^/(?:usr/)?bin/[\w.+-]+$').hasMatch(value);
  }
  if (key.startsWith('CMAKE_PROJECT_VERSION')) return true;
  if (type == 'STATIC') {
    return RegExp(r'_(?:SOURCE_DIR|BINARY_DIR|IS_TOP_LEVEL)$').hasMatch(key);
  }
  if (type != 'INTERNAL') return false;
  // The cache also has entries marking visible variables as ADVANCED.
  return key.endsWith('-ADVANCED') ||
      key.endsWith('-STRINGS') ||
      RegExp(
        r'^CMAKE_(?:CACHE_.*|COMMAND|CPACK_COMMAND|CTEST_COMMAND|ROOT|INSTALL_SO_NO_EXE|NUMBER_OF_MAKEFILES|PLATFORM_INFO_INITIALIZED|UNAME)$',
      ).hasMatch(key) ||
      key == '_CMAKE_LINKER_PUSHPOP_STATE_SUPPORTED';
}

_Json _object(Object? raw) => raw is _Json ? raw : _local();

_Json _fields(Object? raw, Set<String> allowed) {
  final _Json map = raw == null ? <String, Object?>{} : _object(raw);
  if (map.keys.any((String k) => !allowed.contains(k))) _local();
  return map;
}

List<String> _strings(Object? raw) {
  if (raw is String) return <String>[raw];
  if (raw is! List<Object?> || raw.any((Object? v) => v is! String)) _local();
  return raw.cast<String>();
}

// Multiple parents are merged in CMake's order. A parent's hidden flag
// never hides the child. Reject conditional, imported or environment-driven
// presets rather than dropping settings the clean build cannot express.
_Json _resolve(Object? raw, String name, Set<String> allowed) {
  if (raw is! List<Object?> || raw.length > 256) _local();
  final Map<String, _Json> byName = <String, _Json>{};
  for (final Object? item in raw) {
    final _Json entry = _object(item);
    final Object? key = entry['name'];
    if (key is! String ||
        key.isEmpty ||
        byName.containsKey(key) ||
        (entry.containsKey('hidden') && entry['hidden'] is! bool)) {
      _local();
    }
    byName[key] = entry;
  }
  if (byName[name]?['hidden'] == true) _local();
  final Set<String> active = <String>{};
  final Map<String, _Json> resolved = <String, _Json>{};
  _Json visit(String key) {
    if (resolved[key] case final _Json done) return done;
    if (!active.add(key) || active.length > 24) _local();
    final _Json row = byName[key] ?? _local();
    final _Json result = <String, Object?>{};
    for (final String parent in _strings(
      row['inherits'] ?? const <String>[],
    ).reversed) {
      result.addAll(visit(parent));
    }
    for (final MapEntry<String, Object?> e in row.entries) {
      if (const <String>{
        'name',
        'inherits',
        'displayName',
        'description',
        'hidden',
        'vendor',
      }.contains(e.key)) {
        continue;
      }
      if (!allowed.contains(e.key)) _local();
      // All accepted nested objects have only the scalar options below.
      if (e.value is _Json && result[e.key] is _Json) {
        result[e.key] = <String, Object?>{
          ..._object(result[e.key]),
          ..._object(e.value),
        };
      } else {
        result[e.key] = e.value;
      }
    }
    active.remove(key);
    return resolved[key] = result;
  }

  return visit(name);
}

String _preset(String source, String name, bool ctest, _Options options) {
  final _Json file = _object(
    jsonDecode(_read(p.join(source, 'CMakePresets.json'))),
  );
  if (file['version'] is! int ||
      (file['version']! as int) < 2 ||
      file.containsKey('include')) {
    _local();
  }
  final _Json action = _resolve(
    file[ctest ? 'testPresets' : 'buildPresets'],
    name,
    <String>{
      'configurePreset',
      'configuration',
      if (ctest) ...<String>{'execution', 'output', 'filter'} else ...<String>{
        'targets',
        'jobs',
      },
    },
  );
  final Object? ref = action['configurePreset'];
  if (ref is! String) _local();
  final _Json config = _resolve(file['configurePresets'], ref, const <String>{
    'binaryDir',
    'generator',
    'cacheVariables',
  });
  _generator(config['generator']);
  final _Json vars = _fields(config['cacheVariables'], const <String>{
    'CMAKE_BUILD_TYPE',
  });
  Object? type = vars['CMAKE_BUILD_TYPE'];
  if (type is _Json) {
    _fields(type, const <String>{'type', 'value'});
    if (type['type'] != 'STRING') _local();
    type = type['value'];
  }
  if (type != null && type is! String) _local();
  void option(String key, Object? value, {bool number = false}) {
    if (value == null) return;
    if (number) {
      if (value is! int) _local();
    } else if (value is! String || value.isEmpty) {
      _local();
    }
    options[key] ??= '$value';
  }

  option('config', action['configuration']);
  _configuration(options, type as String?);
  if (config['generator'] == 'Ninja Multi-Config' &&
      !options.containsKey('config')) {
    _local();
  }
  if (ctest) {
    final _Json output = _fields(action['output'], const <String>{
      'verbosity',
      'outputOnFailure',
    });
    if (output.containsKey('outputOnFailure') &&
        output['outputOnFailure'] is! bool) {
      _local();
    }
    if (output['outputOnFailure'] == true) options['output-on-failure'] = '';
    if (output['verbosity'] == 'verbose') {
      options['verbose'] = '';
    } else if ((output['verbosity'] ?? 'default') != 'default') {
      _local();
    }
    final _Json filter = _fields(action['filter'], const <String>{'include'});
    option(
      'tests-regex',
      _fields(filter['include'], const <String>{'name'})['name'],
    );
    final _Json run = _fields(action['execution'], const <String>{
      'jobs',
      'timeout',
      'noTestsAction',
    });
    option('parallel', run['jobs'], number: true);
    option('timeout', run['timeout'], number: true);
    if ((run['noTestsAction'] ?? 'default') != 'default') {
      option('no-tests', run['noTestsAction']);
    }
  } else {
    option('parallel', action['jobs'], number: true);
    if (action.containsKey('targets')) {
      final List<String> targets = _strings(action['targets']);
      if (targets.length != 1) _local();
      option('target', targets.single);
    }
  }
  final Object? binaryDir = config['binaryDir'];
  if (binaryDir == null && (file['version']! as int) >= 3) return source;
  if (binaryDir is! String || binaryDir.isEmpty) _local();
  final String expanded = binaryDir
      .replaceAll(r'${sourceDir}', source)
      .replaceAll(r'${fileDir}', source)
      .replaceAll(r'${sourceDirName}', p.basename(source))
      .replaceAll(r'${presetName}', ref);
  if (expanded.contains(r'$')) _local();
  return p.join(source, expanded);
}
