// Input discovery only: never run build tools or source a project's files
// to decide whether its owner should be asked. Jobs carry a normalized
// argument vector, not a command string or the invoking machine's paths.
import 'dart:io';

import 'package:path/path.dart' as p;

import 'heavy_project_cmake.dart' show heavyProjectCmake;
import 'heavy_project_ops.dart';

typedef HeavyToolSpec = ({
  String dir,
  String verb,
  List<String> args,
  Set<String> markers,
  Set<String> outputs,
});

String _slash(String s) => s.replaceAll(r'\', '/');
String _relative(String root, String path) {
  final String rel = _slash(p.relative(path, from: root));
  return rel == '.' ? '' : rel;
}

bool _plain(String file) =>
    FileSystemEntity.typeSync(file, followLinks: false) ==
    FileSystemEntityType.file;

String _read(String file) {
  if (!_plain(file) || File(file).lengthSync() > 4 * 1024 * 1024) {
    throw const FormatException('unreadable project declaration');
  }
  return File(file).readAsStringSync();
}

bool _inside(String root, String path) {
  final String real = Directory(root).resolveSymbolicLinksSync();
  final String rel = _relative(root, path);
  if (rel.isEmpty) {
    return p.equals(real, Directory(path).resolveSymbolicLinksSync());
  }
  if (!p.isWithin(root, path)) return false;
  String at = root;
  for (final String part in rel.split('/')) {
    at = p.join(at, part);
    if (FileSystemEntity.typeSync(at, followLinks: false) !=
            FileSystemEntityType.directory ||
        FileSystemEntity.typeSync(p.join(at, '.git'), followLinks: false) !=
            FileSystemEntityType.notFound) {
      return false;
    }
  }
  return p.equals(
    p.join(real, rel),
    Directory(path).resolveSymbolicLinksSync(),
  );
}

bool _ancestorHas(String root, String cwd, Set<String> names) {
  for (String dir = cwd; ; dir = p.dirname(dir)) {
    if (names.any(
      (String name) =>
          FileSystemEntity.typeSync(p.join(dir, name), followLinks: false) !=
          FileSystemEntityType.notFound,
    )) {
      return true;
    }
    if (p.equals(root, dir)) return false;
    if (!p.isWithin(root, dir)) return true;
  }
}

/// The project wrapper is the only relative executable allowed. An SDK
/// path selects a particular machine, even when its basename is familiar.
bool heavyProjectToolCommand(List<String> command) {
  if (command.isEmpty) return false;
  final String name = _slash(command.first);
  return RegExp(
        r'^(?:\./)?gradlew(?:\.bat)?$',
        caseSensitive: false,
      ).hasMatch(name) ||
      RegExp(
        r'^(?:go|dotnet|cmake|ctest|gradle)(?:\.exe)?$',
        caseSensitive: false,
      ).hasMatch(name);
}

HeavyToolSpec? heavyProjectTool(
  List<String> command, {
  required String cwd,
  required String root,
  required bool checkOnly,
}) {
  if (!heavyProjectToolCommand(command)) return null;
  final String dir = p.normalize(p.absolute(cwd));
  final String base = p.normalize(p.absolute(root));
  if (!_inside(base, dir)) return null;
  final String exe = _slash(
    command.first,
  ).split('/').last.toLowerCase().split('.').first;
  final List<String> args = command.sublist(1);
  final HeavyToolSpec? spec = switch (exe) {
    'go' => _go(base, dir, args, checkOnly),
    'dotnet' => _dotnet(base, dir, args, checkOnly),
    'gradle' ||
    'gradlew' => _gradle(base, dir, exe, args, checkOnly, command.first),
    'ctest' || 'cmake' => heavyProjectCmake(
      <String>[exe, ...args],
      cwd: dir,
      root: base,
      checkOnly: checkOnly,
    ),
    _ => null,
  };
  if (spec == null ||
      spec.markers.isEmpty ||
      !heavyProjectToolArgs(spec.verb, spec.args) ||
      !_inside(base, p.join(base, spec.dir))) {
    return null;
  }
  for (final String marker in spec.markers) {
    final String file = p.normalize(p.join(base, marker));
    if (!_plain(file) ||
        !_inside(base, p.dirname(file)) ||
        _relative(base, file) != marker) {
      return null;
    }
  }
  return spec;
}

class _Args {
  _Args(this.words);
  final List<String> words;
  int i = 0;
  bool get more => i < words.length;
  String next() => words[i++];
  String? value(String a) {
    final int eq = a.indexOf('=');
    return eq >= 0
        ? a.substring(eq + 1)
        : more
        ? next()
        : null;
  }
}

/// In module mode, build of one library package discards its result.
/// Never infer this from a wildcard, a build tag or the directory name.
/// A source with an unfamiliar package clause stays local too.
bool _isGoLibrary(String dir, List<String> packages) {
  if (packages.length > 1 || packages.firstOrNull?.endsWith('/...') == true) {
    return false;
  }
  final Directory folder = Directory(p.join(dir, packages.firstOrNull ?? '.'));
  if (!folder.existsSync()) return false;
  String? library;
  int remaining = 4 * 1024 * 1024;
  for (final FileSystemEntity entry in folder.listSync(followLinks: false)) {
    final String name = p.basename(entry.path);
    if (!name.endsWith('.go') ||
        name.endsWith('_test.go') ||
        name.startsWith('.') ||
        name.startsWith('_')) {
      continue;
    }
    if (entry is! File || (remaining -= entry.lengthSync()) < 0) return false;
    final String text = entry.readAsStringSync();
    // Only plain leading line comments (including build tags). Decline
    // ambiguous preambles rather than guessing past a block comment.
    final RegExpMatch? clause = RegExp(
      r'^(?:\s*//[^\n]*\n)*\s*package[ \t]+([a-zA-Z_]\w*)\s*(?:\n|;|$|//)',
    ).firstMatch(text);
    final String? current = clause?[1];
    if (current == null ||
        current == 'main' ||
        (library != null && library != current)) {
      return false;
    }
    library = current;
  }
  return library != null;
}

HeavyToolSpec? _go(String root, String dir, List<String> args, bool checkOnly) {
  if (args.isEmpty || !kHeavyProjectToolCommands['go']!.contains(args.first)) {
    return null;
  }
  final String verb = 'go-${args.first}';
  String module = dir;
  while (!p.equals(root, module) &&
      !File(p.join(module, 'go.mod')).existsSync()) {
    module = p.dirname(module);
  }
  final String mod = p.join(module, 'go.mod');
  if (!_plain(mod) || _ancestorHas(root, dir, const <String>{'go.work'})) {
    return null;
  }
  final String data = _read(mod);
  if (!RegExp(r'^\s*module\s+\S+', multiLine: true).hasMatch(data) ||
      RegExp(r'^\s*replace\s', multiLine: true).hasMatch(data)) {
    return null;
  }
  final _Args rest = _Args(args.sublist(1));
  final List<String> out = <String>[];
  bool discarded = false;
  while (rest.more) {
    final String a = rest.next();
    if (verb == 'go-build' && (a == '-o' || a.startsWith('-o='))) {
      if (discarded || out.isNotEmpty) return null;
      final String? file = rest.value(a);
      if (Platform.isWindows
          ? file?.toLowerCase() != 'nul'
          : file != '/dev/null') {
        return null;
      }
      discarded = true;
      continue;
    }
    if (verb == 'go-test' &&
        const <String>{'-count', '-run', '-parallel', '-timeout'}.contains(a)) {
      if (!rest.more) return null;
      out.add('$a=${rest.next()}');
      continue;
    }
    out.add(_slash(a));
  }
  // The Go test driver also accepts its built-in test options after
  // the package list. Canonicalize only these, never arbitrary -args.
  if (verb == 'go-test') {
    final List<String> packages = out.where(heavyProjectGoPackage).toList();
    out.removeWhere(heavyProjectGoPackage);
    out.addAll(packages);
  }
  if (!heavyProjectToolArgs(verb, out)) return null;
  for (final String arg in out.where(heavyProjectGoPackage)) {
    final String path = arg.endsWith('/...')
        ? arg.substring(0, arg.length - 4)
        : arg;
    if (!_inside(root, p.normalize(p.join(dir, path)))) return null;
  }
  if (verb == 'go-build' &&
      !checkOnly &&
      !discarded &&
      !_isGoLibrary(dir, out)) {
    return null;
  }
  return (
    dir: _relative(root, dir),
    verb: verb,
    args: out,
    markers: <String>{
      _relative(root, mod),
      if (_plain(p.join(module, 'go.sum')))
        _relative(root, p.join(module, 'go.sum')),
    },
    outputs: const <String>{},
  );
}

const Map<String, String> _dotnetFlags = <String, String>{
  '-c': '--configuration',
  '--configuration': '--configuration',
  '-f': '--framework',
  '--framework': '--framework',
  '-v': '--verbosity',
  '--verbosity': '--verbosity',
  '--filter': '--filter',
};

String? _dotnetFile(String dir) {
  final List<String> known = Directory(dir)
      .listSync(followLinks: false)
      .whereType<File>()
      .map((File f) => p.basename(f.path))
      .where(heavyProjectDotnetFile)
      .take(2)
      .toList();
  return known.length == 1 ? known.single : null;
}

HeavyToolSpec? _dotnet(
  String root,
  String dir,
  List<String> args,
  bool checkOnly,
) {
  if (args.isEmpty ||
      !kHeavyProjectToolCommands['dotnet']!.contains(args.first) ||
      (args.first == 'build' && !checkOnly)) {
    return null;
  }
  final String verb = 'dotnet-${args.first}';
  final List<String> options = <String>[];
  final _Args rest = _Args(args.sublist(1));
  String? target;
  while (rest.more) {
    final String a = rest.next();
    final String? flag = _dotnetFlags[a.split('=').first];
    if (flag != null) {
      final String? value = rest.value(a);
      if (value == null) return null;
      options.add('$flag=$value');
    } else if (a == '--nologo') {
      options.add(a);
    } else {
      if (a.startsWith('-') || target != null || a.isEmpty) return null;
      final String rel = _slash(a);
      if (rel.split('/').contains('..') ||
          p.isAbsolute(rel) ||
          rel.contains(':')) {
        return null;
      }
      target = p.normalize(p.join(dir, rel));
    }
  }
  String file = target ?? dir;
  if (Directory(file).existsSync()) {
    if (!_inside(root, file)) return null;
    final String? single = _dotnetFile(file);
    if (single == null) return null;
    file = p.join(file, single);
  }
  final String path = _relative(dir, file);
  if (!heavyProjectDotnetFile(path) ||
      !_plain(file) ||
      !_inside(root, p.dirname(file))) {
    return null;
  }
  final Set<String> markers = <String>{_relative(root, file)};
  final String project = _read(file);
  if (path.endsWith('.sln') || path.endsWith('.slnx')) {
    final RegExp refs = RegExp(
      r'''["']([^"'\r\n]+\.(?:csproj|fsproj|vbproj))["']''',
      caseSensitive: false,
    );
    for (final RegExpMatch m in refs.allMatches(project)) {
      final String child = p.normalize(p.join(p.dirname(file), _slash(m[1]!)));
      if (!p.isWithin(root, child) ||
          !_inside(root, p.dirname(child)) ||
          !_plain(child)) {
        return null;
      }
      markers.add(_relative(root, child));
    }
    if (markers.length < 2) return null;
  }
  for (final String name in markers) {
    final String location = p.join(root, name);
    if (_ancestorHas(root, p.dirname(location), const <String>{
      'NuGet.Config',
      'NuGet.config',
      'nuget.config',
    })) {
      return null;
    }
    if (!name.endsWith('proj')) continue;
    final String text = _read(location);
    if (!RegExp(r'<Project\b', caseSensitive: false).hasMatch(text) ||
        RegExp(
          r'(?:net[0-9.]+-(?:windows|ios|macos|android)|WindowsDesktop|<(?:RuntimeIdentifiers?|TargetFrameworkVersion|RestoreSources|UseWPF|UseWindowsForms|UseMaui)\b)',
          caseSensitive: false,
        ).hasMatch(text)) {
      return null;
    }
  }
  return (
    dir: _relative(root, dir),
    verb: verb,
    args: <String>[if (target != null) path, ...options],
    markers: markers,
    outputs: const <String>{},
  );
}

HeavyToolSpec? _gradle(
  String root,
  String dir,
  String exe,
  List<String> args,
  bool checkOnly,
  String original,
) {
  if (_ancestorHas(root, dir, const <String>{
    'local.properties',
    'init.gradle',
    'init.gradle.kts',
  })) {
    return null;
  }
  final _Args rest = _Args(args);
  final List<String> options = <String>[];
  String? task;
  while (rest.more) {
    final String a = rest.next();
    if (a == '--no-daemon' ||
        a == '--console=plain' ||
        a == '--no-build-cache') {
      continue;
    }
    if (a == '--tests' || a == '--warning-mode') {
      if (!rest.more) return null;
      options.add('$a=${rest.next()}');
    } else if (a.startsWith('--')) {
      options.add(a);
    } else {
      if (task != null) return null;
      task = a;
    }
  }
  if (task == null) return null;
  final String? action = heavyProjectGradleTask(task);
  if (action == null || (action == 'build' && !checkOnly)) return null;
  final Set<String> markers = <String>{};
  for (final String name in const <String>[
    'build.gradle',
    'build.gradle.kts',
    'settings.gradle',
    'settings.gradle.kts',
  ]) {
    final String file = p.join(dir, name);
    if (!_plain(file)) continue;
    if (RegExp(
      r'com\.android\.(?:application|library|test|dynamic-feature)\b|org\.jetbrains\.kotlin\.android',
    ).hasMatch(_read(file))) {
      return null;
    }
    markers.add(_relative(root, file));
  }
  if (markers.isEmpty) return null;
  if (exe == 'gradlew') {
    const String base = 'gradle/wrapper';
    final String props = p.join(dir, base, 'gradle-wrapper.properties');
    final String jar = p.join(dir, base, 'gradle-wrapper.jar');
    final String script = p.join(
      dir,
      original.toLowerCase().endsWith('.bat') ? 'gradlew.bat' : 'gradlew',
    );
    if (!_plain(jar) ||
        File(jar).lengthSync() == 0 ||
        !_plain(script) ||
        !_plain(props) ||
        !_inside(root, p.dirname(props))) {
      return null;
    }
    if (!heavyProjectWrapper(_read(props))) return null;
    markers.addAll(<String>[
      _relative(root, props),
      _relative(root, jar),
      _relative(root, script),
    ]);
  }
  return (
    dir: _relative(root, dir),
    verb: '$exe-$action',
    args: <String>[task, ...options],
    markers: markers,
    outputs: const <String>{},
  );
}

/// Match the worker's restricted Gradle distribution settings. A local
/// mirror, home directory override or ambiguous Java properties stays here.
bool heavyProjectWrapper(String text) {
  final Set<String> seen = <String>{};
  for (final String raw in text.split(RegExp(r'\r?\n'))) {
    final String line = raw;
    if (line.isEmpty || line.startsWith('#') || line.startsWith('!')) continue;
    final int at = line.indexOf('=');
    if (at <= 0) return false;
    final String key = line.substring(0, at), value = line.substring(at + 1);
    if (!seen.add(key)) return false;
    final bool ok = switch (key) {
      'distributionUrl' => RegExp(
        r'^https\\?://(?:services|downloads)\.gradle\.org/distributions/gradle-[0-9]+(?:\.[0-9]+){1,2}-(?:bin|all)\.zip$',
      ).hasMatch(value),
      'distributionSha256Sum' => RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value),
      'distributionBase' || 'zipStoreBase' => value == 'GRADLE_USER_HOME',
      'distributionPath' || 'zipStorePath' => value == 'wrapper/dists',
      'networkTimeout' => RegExp(r'^[1-9][0-9]*$').hasMatch(value),
      'validateDistributionUrl' => value == 'true',
      _ => false,
    };
    if (!ok) return false;
  }
  return seen.contains('distributionUrl');
}
