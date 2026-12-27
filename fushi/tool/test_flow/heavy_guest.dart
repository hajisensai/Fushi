// Heavy work of another repository (heavy_commands.dart kHeavyGuestRepos),
// told by the command: which checkout it is about, what of it another machine
// may run, and whether this machine would be done with it in seconds anyway.
//
// The checkout is the one the command names (`--manifest-path`, the path of a
// script), not the one it is typed in: `heavy.dart -- cargo test
// --manifest-path <another worktree>/Cargo.toml` from this repository runs,
// and snapshots, that worktree.
//
// Decisions only, and the reading of files they need; heavy.dart acts on them
// (test/tools/heavy_guest_test.dart).
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart' show loadYaml;

import 'bounded_log.dart';
import 'heavy_commands.dart';
import 'heavy_project_ops.dart';
import 'heavy_project_tools.dart';

String _slash(String path) => path.replaceAll(r'\', '/');

/// The repository, from [from] up, that [from] is in: the nearest directory
/// with a `.git`; null outside one.
String? heavyRepoRootAbove(String from) {
  String dir = p.normalize(p.absolute(from));
  while (true) {
    if (FileSystemEntity.typeSync('$dir/.git') !=
        FileSystemEntityType.notFound) {
      return dir;
    }
    final String up = p.dirname(dir);
    if (up == dir) return null;
    dir = up;
  }
}

/// Whether [root] is a checkout of this repository: only there is there an
/// SDK entry, native libraries or generated sources to get ready.
bool heavyIsOwnCheckout(String root) =>
    heavyGuestRepoAt(root) == null &&
    <String>[
      'fushi/pubspec.yaml',
      'tool/native_libs.sh',
      'tool/native_libs.ps1',
    ].any((String f) => File('$root/$f').existsSync());

/// The registered repository whose checkout [root] is, or null.
HeavyGuestRepo? heavyGuestRepoAt(String root) {
  for (final HeavyGuestRepo r in kHeavyGuestRepos) {
    if (r.markers.every((String m) => File('$root/$m').existsSync())) return r;
  }
  return null;
}

/// A command about a checkout of a registered repository.
class HeavyGuestTarget {
  const HeavyGuestTarget({
    required this.repo,
    required this.root,
    required this.dir,
    this.script,
    this.tool,
  });

  final HeavyGuestRepo repo;

  /// The checkout, absolute, with `/`.
  final String root;

  /// Where the tool works, from [root], with `/`; empty: the root.
  final String dir;

  /// The entry of [HeavyGuestRepo.scripts] it runs, if it wraps a gate.
  final String? script;
  // Keep the resolved argv local. Only spec.verb and spec.args are ever
  // serialized, after checking that the actual launch still matches.
  final ({HeavyToolSpec spec, List<String> original, bool checkOnly})? tool;
}

String _exe(String word) => p
    .basename(_slash(word))
    .toLowerCase()
    .replaceFirst(RegExp(r'\.(exe|cmd|bat)$'), '');

/// The first word of [args] that is no option (nor a toolchain), or null.
String? _verb(List<String> args) => args
    .where((String a) => !a.startsWith('-') && !a.startsWith('+'))
    .firstOrNull;

/// The value `--manifest-path` has in [args], or null.
String? _manifest(List<String> args) {
  for (int i = 0; i < args.length && args[i] != '--'; i++) {
    if (args[i] == '--manifest-path' && i + 1 < args.length) return args[i + 1];
    if (args[i].startsWith('--manifest-path=')) {
      return args[i].substring('--manifest-path='.length);
    }
  }
  return null;
}

/// What [command], started in [cwd], is about when that is heavy work of a
/// registered repository; null for anything else.
HeavyGuestTarget? heavyGuestTarget(
  List<String> command, {
  required String cwd,
}) {
  if (command.isEmpty) return null;
  final List<String> args = command.sublist(1);
  final String file;
  final String exe = _exe(command.first);
  switch (exe) {
    case 'cargo':
      file = _manifest(args) ?? 'Cargo.toml';
    case 'dart':
      file = 'pubspec.yaml';
    case 'npm':
      file = 'package.json';
    case 'node':
      if (args.isEmpty || args.first.startsWith('-')) return null;
      file = args.first;
    default:
      return null;
  }
  final String at = p.normalize(p.join(p.absolute(cwd), file));
  final String? root = heavyRepoRootAbove(p.dirname(at));
  final HeavyGuestRepo? repo = root == null ? null : heavyGuestRepoAt(root);
  if (repo == null) return null;
  final String rel = _slash(p.relative(at, from: root));
  if (exe != 'node') {
    final bool known = switch (exe) {
      'cargo' => repo.cargo.contains(_verb(args)),
      'dart' => repo.dart.contains(args.firstOrNull),
      'npm' =>
        rel == 'package.json' &&
            args.length == 2 &&
            args.first == 'run' &&
            repo.npm.contains(args.last),
      _ => false,
    };
    if (!known) return null;
    final String dir = p.posix.dirname(rel);
    return HeavyGuestTarget(
      repo: repo,
      root: _slash(root!),
      dir: dir == '.' ? '' : dir,
    );
  }
  return repo.scripts.contains(rel)
      ? HeavyGuestTarget(repo: repo, root: _slash(root!), dir: '', script: rel)
      : null;
}

/// The Git boundary for a project decision, even when a different checkout
/// supplied the command. Cargo can name a manifest in another worktree.
String? heavyProjectRoot(List<String> command, {required String cwd}) {
  if (command.isEmpty) return null;
  final String? manifest = _exe(command.first) == 'cargo'
      ? _manifest(command.sublist(1))
      : null;
  final String start = manifest == null
      ? cwd
      : p.dirname(p.normalize(p.join(p.absolute(cwd), _slash(manifest))));
  final String? root = heavyRepoRootAbove(start);
  return root == null ? null : _slash(root);
}

/// Read-only discovery. Nothing here reads or grants permission, prepares a
/// snapshot or starts a tool. The caller rechecks both permission and the
/// actual environment before dispatch.
HeavyGuestTarget? heavyProjectCandidate(
  List<String> command, {
  required String cwd,
  required String projectId,
  bool checkOnly = false,
}) {
  if (heavyProjectToolCommand(command)) {
    try {
      final String? root = heavyProjectRoot(command, cwd: cwd);
      if (root == null ||
          heavyGuestRepoAt(root) != null ||
          heavyIsOwnCheckout(root)) {
        return null;
      }
      final HeavyToolSpec? spec = heavyProjectTool(
        command,
        cwd: cwd,
        root: root,
        checkOnly: checkOnly,
      );
      if (spec == null) return null;
      final String? family = heavyProjectToolProfile(_exe(command.first));
      final HeavyGuestRepo? repo = heavyGuestRepo(
        'project-$family-$projectId',
        projectMarkers: spec.markers,
        outputs: spec.outputs,
      );
      if (repo == null || !repo.allows(spec.dir, spec.verb, spec.args)) {
        return null;
      }
      return HeavyGuestTarget(
        repo: repo,
        root: root,
        dir: spec.dir,
        tool: (
          spec: spec,
          original: List<String>.unmodifiable(command),
          checkOnly: checkOnly,
        ),
      );
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }
  if (command.length < 2 ||
      command.first != p.basename(_slash(command.first))) {
    return null;
  }
  final String exe = _exe(command.first);
  final List<String> args = command.sublist(1);
  final List<String>? prefixes = kHeavyProjectCommands[exe];
  if (prefixes == null ||
      !prefixes.any((String prefix) {
        final List<String> words = prefix.split(' ');
        return args.length >= words.length &&
            words.indexed.every(((int, String) w) => args[w.$1] == w.$2);
      })) {
    return null;
  }
  final String family = exe == 'python3' || exe == 'py' ? 'python' : exe;
  final HeavyGuestRepo? repo = heavyGuestRepo('project-$family-$projectId');
  if (repo == null) return null;
  try {
    final String? root = heavyProjectRoot(command, cwd: cwd);
    if (root == null ||
        heavyGuestRepoAt(root) != null ||
        heavyIsOwnCheckout(root)) {
      return null;
    }
    final String? manifest = exe == 'cargo' ? _manifest(args) : null;
    final String at = manifest == null
        ? p.normalize(p.absolute(cwd))
        : p.dirname(p.normalize(p.join(p.absolute(cwd), _slash(manifest))));
    if (manifest != null &&
        p.posix.basename(_slash(manifest)) != 'Cargo.toml') {
      return null;
    }
    final String rel = _slash(p.relative(at, from: root));
    final HeavyGuestTarget target = HeavyGuestTarget(
      repo: repo,
      root: root,
      dir: rel == '.' ? '' : rel,
    );
    final HeavyGuestCommand operation = heavyGuestCommand(
      command,
      target,
      environment: const <String, String>{},
    );
    if (operation.here != null ||
        !repo.allows(target.dir, operation.verb, operation.args)) {
      return null;
    }
    // A junction under one checkout can lead into a different project.
    final String realRoot = Directory(root).resolveSymbolicLinksSync();
    if (!p.equals(
      Directory(at).resolveSymbolicLinksSync(),
      p.join(realRoot, target.dir),
    )) {
      return null;
    }
    if (!repo.markers.every((String m) => _regularFile('$root/$m'))) {
      return null;
    }
    if (!_projectInputs(target, operation)) return null;
    return target;
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

bool _regularFile(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) ==
    FileSystemEntityType.file;

// A pre-tool hook must not block on a special file or consume an
// unbounded manifest before the user has even considered the project.
String _projectText(String path) {
  final File file = File(path);
  if (!_regularFile(path) || file.lengthSync() > 8 * 1024 * 1024) {
    throw const FormatException('not a small project file');
  }
  return file.readAsStringSync();
}

bool _projectInputs(HeavyGuestTarget t, HeavyGuestCommand op) {
  final String root = t.root;
  final String dir = t.dir.isEmpty ? root : p.join(root, t.dir);
  bool localConfig(List<String> names) {
    // Cargo in particular searches every ancestor for configuration.
    String base = dir;
    while (true) {
      if (names.any(
        (String name) =>
            FileSystemEntity.typeSync('$base/$name', followLinks: false) !=
            FileSystemEntityType.notFound,
      )) {
        return true;
      }
      if (p.equals(root, base)) return false;
      final String parent = p.dirname(base);
      if (parent == base) return true;
      base = parent;
    }
  }

  switch (t.repo.profile!) {
    case HeavyProjectProfile.go ||
        HeavyProjectProfile.dotnet ||
        HeavyProjectProfile.gradle ||
        HeavyProjectProfile.cmake:
      return t.tool != null;
    case HeavyProjectProfile.cargo:
      if (!_regularFile('$dir/Cargo.toml') ||
          (op.args.contains('--locked') && !_regularFile('$root/Cargo.lock')) ||
          localConfig(<String>[
            'rust-toolchain',
            'rust-toolchain.toml',
            '.cargo/config',
            '.cargo/config.toml',
          ])) {
        return false;
      }
      for (final String base in <String>{root, dir}) {
        final String manifest = _projectText('$base/Cargo.toml');
        if (RegExp(r'\b(?:git|registry)\s*=').hasMatch(manifest)) return false;
        // Local crate references and [lib]/[[bin]] paths are common. Only
        // literal paths contained in this project's tree are portable.
        for (final RegExpMatch m in RegExp(
          r'''\bpath\s*=\s*([^,\n}]+)''',
        ).allMatches(manifest)) {
          final RegExpMatch? value = RegExp(
            r'''^["']([\w./-]+)["']$''',
          ).firstMatch(m[1]!.trim());
          if (value == null || value[1]!.startsWith('/')) return false;
          final String file = p.normalize(p.join(base, value[1]!));
          if (!p.equals(root, file) && !p.isWithin(root, file)) return false;
        }
        for (final String f in <String>['src/main.rs', 'src/lib.rs']) {
          final File source = File('$base/$f');
          if (source.existsSync() &&
              (_platformOnly.hasMatch(_projectText(source.path)))) {
            return false;
          }
        }
      }
      return true;
    case HeavyProjectProfile.dart || HeavyProjectProfile.flutter:
      if (!_regularFile('$dir/pubspec.yaml') ||
          localConfig(<String>[
            '.fvmrc',
            '.fvm/fvm_config.json',
            'pubspec_overrides.yaml',
          ]) ||
          (op.args.contains('--no-pub') &&
              !_regularFile('$root/pubspec.lock'))) {
        return false;
      }
      for (final String base in <String>{root, dir}) {
        final Object? spec = loadYaml(_projectText('$base/pubspec.yaml'));
        if (spec is! Map<Object?, Object?> ||
            spec['name'] is! String ||
            (base != root && spec['resolution'] != 'workspace')) {
          return false;
        }
        for (final String key in <String>[
          'dependencies',
          'dev_dependencies',
          'dependency_overrides',
        ]) {
          final Object? deps = spec[key];
          if (deps == null) continue;
          if (deps is! Map<Object?, Object?>) return false;
          for (final Object? dep in deps.values) {
            if (dep is Map<Object?, Object?> &&
                (dep.containsKey('path') ||
                    dep.containsKey('git') ||
                    dep.containsKey('hosted') ||
                    (dep.containsKey('sdk') &&
                        (dep['sdk'] != 'flutter' ||
                            t.repo.profile != HeavyProjectProfile.flutter)))) {
              return false;
            }
          }
        }
      }
      return true;
    case HeavyProjectProfile.node || HeavyProjectProfile.npm:
      if (localConfig(<String>[
        '.npmrc',
        '.nvmrc',
        '.node-version',
        'npm-shrinkwrap.json',
      ])) {
        return false;
      }
      final Object? package = jsonDecode(_projectText('$root/package.json'));
      if (package is! Map<String, Object?> ||
          package.containsKey('workspaces') ||
          package.containsKey('os') ||
          package.containsKey('cpu')) {
        return false;
      }
      if (t.repo.profile == HeavyProjectProfile.node) {
        return const <String>[
          'dependencies',
          'devDependencies',
          'optionalDependencies',
          'peerDependencies',
        ].every(
          (String k) =>
              !package.containsKey(k) ||
              (package[k] is Map && (package[k]! as Map).isEmpty),
        );
      }
      final Object? scripts = package['scripts'];
      final String task = op.verb.substring(4);
      if (scripts is! Map<String, Object?> ||
          scripts.containsKey('pre$task') ||
          scripts.containsKey('post$task') ||
          scripts[task] is! String) {
        return false;
      }
      final List<String> words = (scripts[task]! as String).split(' ');
      if (words.length < 2 ||
          words[0] != 'node' ||
          words[1] != '--test' ||
          !heavyGuestPortableArgs('node-test', words.sublist(2))) {
        return false;
      }
      final Object? lock = jsonDecode(_projectText('$root/package-lock.json'));
      if (lock is! Map<String, Object?> ||
          !const <int>{2, 3}.contains(lock['lockfileVersion'])) {
        return false;
      }
      final Object? packages = lock['packages'];
      if (packages is! Map<String, Object?> || !packages.containsKey('')) {
        return false;
      }
      return packages.entries.every((MapEntry<String, Object?> e) {
        final Object? dep = e.value;
        return dep is Map<String, Object?> &&
            (e.key.isEmpty ||
                (dep['integrity'] is String &&
                    dep['resolved'] is String &&
                    (dep['resolved']! as String).startsWith(
                      'https://registry.npmjs.org/',
                    )));
      });
    case HeavyProjectProfile.python:
      if (localConfig(<String>[
        '.venv',
        '.python-version',
        'uv.lock',
        'poetry.lock',
        'Pipfile',
        'requirements.txt',
        'setup.cfg',
        'setup.py',
        'unittest.py',
        'unittest',
      ])) {
        return false;
      }
      final String py = _projectText('$root/pyproject.toml');
      return RegExp(r'^\s*\[project\]', multiLine: true).hasMatch(py) &&
          !RegExp(
            r'(?:dependencies|requires-python|tool\.poetry|tool\.uv|dynamic)',
            caseSensitive: false,
          ).hasMatch(
            py.replaceAll(
              RegExp(r'^\s*dependencies\s*=\s*\[\s*\]\s*$', multiLine: true),
              '',
            ),
          );
  }
}

/// A typed guest operation. Only this normalized verb and its portable
/// arguments can leave the machine. Local commands keep the original argv.
class HeavyGuestCommand {
  const HeavyGuestCommand({
    required this.verb,
    required this.args,
    required this.filtered,
    this.here,
  });

  /// Checked against the repository by HeavyGuestRepo.accepts.
  final String verb;

  /// After the verb, for cargo started in [HeavyGuestTarget.dir]: without what
  /// is about this machine only (`--manifest-path`, `-j`, `--target-dir`).
  final List<String> args;

  /// It names tests.
  final bool filtered;

  /// Why only this machine can run it; null: another may.
  final String? here;

  bool get usesCargo => !verb.contains('-');

  bool get runsTests => heavyGuestRunsTests(verb, args);
}

const Map<String, String> _aliases = <String, String>{
  't': 'test',
  'c': 'check',
  'b': 'build',
  'r': 'run',
};

/// cargo's options another machine takes as they are, and those with a value.
const Set<String> _flags = <String>{
  '--all',
  '--all-features',
  '--all-targets',
  '--benches',
  '--bins',
  '--doc',
  '--examples',
  '--frozen',
  '--ignore-rust-version',
  '--keep-going',
  '--lib',
  '--locked',
  '--no-default-features',
  '--no-deps',
  '--no-fail-fast',
  '--no-run',
  '--offline',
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
const Set<String> _values = <String>{
  '--bench',
  '--bin',
  '--color',
  '--example',
  '--exclude',
  '--features',
  '--message-format',
  '--package',
  '--profile',
  '--test',
  '-F',
  '-p',
};

/// Options whose value is this machine's own affair: not sent, whatever it is.
const Set<String> _dropped = <String>{
  '--jobs',
  '--manifest-path',
  '--target-dir',
  '-j',
};

/// Whether [value] is a path that leaves the snapshot: absolute, of the home
/// directory, or through `..`.
bool _leavesSnapshot(String value) {
  final String v = _slash(value.contains('=') ? value.split('=').last : value);
  return v.startsWith('/') ||
      v.startsWith('~') ||
      RegExp(r'^[A-Za-z]:/').hasMatch(v) ||
      v.split('/').contains('..');
}

/// [name] is one of [patterns] (`X_*`: every name with that start).
bool _named(String name, Iterable<String> patterns) => patterns.any(
  (String x) => x.endsWith('*')
      ? name.startsWith(x.substring(0, x.length - 1))
      : name == x,
);

/// Variables that change what any cargo run builds or tests.
const List<String> _cargoEnv = <String>[
  'RUSTFLAGS',
  'RUSTDOCFLAGS',
  'RUSTC*',
  'RUSTUP_TOOLCHAIN',
  'RUST_TEST_*',
  'CARGO_BUILD_TARGET',
  'CARGO_BUILD_RUST*',
  'CARGO_ENCODED_RUSTFLAGS',
  'CARGO_PROFILE_*',
  'CARGO_TARGET_*_*',
  'CC',
  'CXX',
  'CFLAGS',
  'CXXFLAGS',
];

/// A crate that is empty on the Linux guest runner.
final RegExp _platformOnly = RegExp(
  r'^\s*#!\[cfg\(\s*(?:windows|target_os\s*=\s*"(?:windows|macos|ios|android)"|target_family\s*=\s*"windows")\s*\)\]',
  multiLine: true,
);

/// A source that is empty anywhere but on Windows.
final RegExp _windowsOnly = RegExp(
  r'^\s*#!\[cfg\(\s*(windows|target_os\s*=\s*"windows"|target_family\s*=\s*"windows")\s*\)\]',
  multiLine: true,
);

/// Portable Dart operations accept paths inside the snapshot, never SDK
/// paths, local package configurations, devices, defines or output files.
/// npm scripts are selected by exact name at the root, with no extra args.
HeavyGuestCommand heavyGuestCommand(
  List<String> command,
  HeavyGuestTarget target, {
  required Map<String, String> environment,
  bool checkOnly = false,
}) {
  if (target.repo.profile?.projectTool == true) {
    final resolved = target.tool;
    final bool same =
        resolved != null &&
        resolved.checkOnly == checkOnly &&
        command.length == resolved.original.length &&
        command.indexed.every(
          ((int, String) a) => a.$2 == resolved.original[a.$1],
        );
    if (!same ||
        !target.repo.allows(
          target.dir,
          resolved.spec.verb,
          resolved.spec.args,
        )) {
      return const HeavyGuestCommand(
        verb: 'invalid-project',
        args: <String>[],
        filtered: false,
        here: 'the project command changed',
      );
    }
    final HeavyToolSpec spec = resolved.spec;
    final bool local = environment.entries.any(
      (MapEntry<String, String> e) =>
          e.value.isNotEmpty &&
          _named(e.key.toUpperCase(), target.repo.hereEnv),
    );
    return HeavyGuestCommand(
      verb: spec.verb,
      args: local ? const <String>[] : spec.args,
      filtered: spec.args.isNotEmpty,
      here: local ? 'the command uses the local environment' : null,
    );
  }
  final String exe = _exe(command.first);
  final bool pinned = command.first != p.basename(_slash(command.first));
  if (exe == 'cargo') {
    return _cargoCommand(
      command,
      target,
      environment: environment,
      checkOnly: checkOnly,
      pinned: pinned,
    );
  }
  final String verb = switch (exe) {
    'node' => 'node-test',
    'python' || 'python3' || 'py' => 'python-unittest',
    'npm' => 'npm-${command.last}',
    _ => '$exe-${command[1]}',
  };
  final List<String> args = switch (exe) {
    'npm' => const <String>[],
    'python' || 'python3' || 'py' => command.sublist(3),
    _ => command.sublist(2),
  };
  String? here;
  if (pinned) {
    here = 'it names a particular tool installation';
  }
  if ((exe == 'npm' &&
          !((command.length == 2 && command.last == 'test') ||
              (command.length == 3 && command[1] == 'run'))) ||
      !target.repo.allows(target.dir, verb, args)) {
    here = 'arguments require this checkout or are not portable';
  }
  if (environment.entries.any(
    (MapEntry<String, String> e) =>
        e.value.isNotEmpty && _named(e.key.toUpperCase(), target.repo.hereEnv),
  )) {
    here = 'the command uses the local environment';
  }
  return HeavyGuestCommand(
    verb: verb,
    args: here == null ? args : const <String>[],
    filtered: args.isNotEmpty,
    here: here,
  );
}

/// [command]'s cargo run of [target]. [checkOnly]: heavy.dart `--check-only`,
/// so what a build makes is not wanted here.
HeavyGuestCommand _cargoCommand(
  List<String> command,
  HeavyGuestTarget target, {
  required Map<String, String> environment,
  bool checkOnly = false,
  required bool pinned,
}) {
  final HeavyGuestRepo repo = target.repo;
  final List<String> args = command.sublist(1);
  final int at = args.indexOf(_verb(args)!);
  final String verb = _aliases[args[at]] ?? args[at];
  final List<String> out = <String>[];
  bool filtered = false;
  String? here;
  void stays(String why) => here ??= why;

  if (pinned) {
    stays('it names a particular tool installation');
  } else if (args.take(at).any((String a) => a.startsWith('+'))) {
    stays('it names a toolchain of this machine');
  } else if (at > 0) {
    stays('options before `$verb` are not sent');
  }
  switch (verb) {
    case 'run' || 'bench':
      stays('`cargo $verb` runs what it builds here');
    case 'nextest':
      stays('no other machine has cargo-nextest');
    case 'build' when !checkOnly:
      stays(
        'what it builds is for use here (does it compile: cargo check, or '
        'heavy.dart --check-only)',
      );
  }
  final List<String> rest = args.sublist(at + 1);
  bool manifestSeen = false;
  int i = 0;
  for (; i < rest.length && rest[i] != '--'; i++) {
    final String a = rest[i];
    if (!a.startsWith('-')) {
      if (_leavesSnapshot(a)) stays('$a is outside the snapshot');
      filtered = true;
      out.add(a);
      continue;
    }
    final int eq = a.indexOf('=');
    final String name = eq < 0 ? a : a.substring(0, eq);
    if (RegExp(r'^-j[1-9]\d*$').hasMatch(a)) continue;
    if (_dropped.contains(name)) {
      final String value = eq < 0
          ? (i + 1 < rest.length ? rest[++i] : '')
          : a.substring(eq + 1);
      if (repo.profile != null) {
        if (name == '--manifest-path') {
          if (manifestSeen || value.isEmpty) stays('ambiguous manifest path');
          manifestSeen = true;
        } else if (name == '--target-dir' ||
            !RegExp(r'^[1-9]\d*$').hasMatch(value)) {
          stays('an option requires this checkout');
        }
      }
      continue;
    }
    if (_flags.contains(a)) {
      if (a == '--all-features' && repo.windowsFeatures.isNotEmpty) {
        stays('--all-features has ${repo.windowsFeatures.join(', ')}');
      }
      out.add(a);
      continue;
    }
    if (name == '--target') {
      final String v = eq < 0
          ? (i + 1 < rest.length ? rest[++i] : '')
          : a.substring(eq + 1);
      stays(
        v.contains('windows')
            ? 'it builds for Windows ($v)'
            : 'it names a target of this machine ($v)',
      );
      continue;
    }
    if (!_values.contains(name) || (eq < 0 && i + 1 >= rest.length)) {
      stays('$name is not an option other machines are sent');
      continue;
    }
    final String value = eq < 0 ? rest[++i] : a.substring(eq + 1);
    if (_leavesSnapshot(value)) stays('$name $value is outside the snapshot');
    if (name == '--features' || name == '-F') {
      for (final String f in value.split(RegExp('[ ,]'))) {
        if (repo.windowsFeatures.contains(f.split('/').last)) {
          stays('feature $f is for Windows only');
        }
      }
    }
    if (name == '--test' && _isWindowsTest(target, value)) {
      stays('tests/$value.rs is for Windows only');
    }
    out.add('$name=$value');
  }
  if (i < rest.length) {
    out.add('--');
    for (final String a in rest.sublist(i + 1)) {
      if (_leavesSnapshot(a)) stays('$a is outside the snapshot');
      if (verb == 'test' && !a.startsWith('-')) filtered = true;
      out.add(a);
    }
  }
  if (out.any((String a) => a.contains(RegExp(r'[\r\n]')))) {
    stays('an argument of several lines is not sent');
  }
  final List<String> env = <String>[
    for (final MapEntry<String, String> e in environment.entries)
      if (e.value.isNotEmpty &&
          (_named(e.key.toUpperCase(), repo.hereEnv) ||
              _named(e.key.toUpperCase(), _cargoEnv)))
        e.key,
  ]..sort();
  if (env.isNotEmpty) stays('${env.join(', ')} set: it goes by this machine');
  // -p x and --package=x are one form for the worker.
  final List<String> normalized = <String>[
    for (final String a in out)
      a.startsWith('-p=')
          ? '--package=${a.substring(3)}'
          : a.startsWith('-F=')
          ? '--features=${a.substring(3)}'
          : a,
  ];
  if (repo.profile != null && !repo.allows(target.dir, verb, normalized)) {
    stays('arguments require this checkout or are not portable');
  }
  return HeavyGuestCommand(
    verb: verb,
    args: here != null && repo.profile != null ? const <String>[] : normalized,
    filtered: filtered,
    here: here,
  );
}

/// Whether the integration test [name] of the package cargo works in, or of
/// any of the repository's crates, says that it is for Windows only.
bool _isWindowsTest(HeavyGuestTarget t, String name) {
  if (!RegExp(r'^[\w-]+$').hasMatch(name)) return false;
  final Directory crates = Directory('${t.root}/crates');
  return <String>[
    '${t.root}/${t.dir}',
    if (crates.existsSync())
      for (final FileSystemEntity e in crates.listSync()) e.path,
  ].any((String dir) {
    final File f = File('$dir/tests/$name.rs');
    return f.existsSync() &&
        _windowsOnly.hasMatch(
          t.repo.profile == null
              ? utf8.decode(f.readAsBytesSync(), allowMalformed: true)
              : _projectText(f.path),
        );
  });
}

/// Its name in --status and the logs: what is run, and of which checkout.
String heavyGuestLabel(HeavyGuestTarget t, HeavyGuestCommand cargo) {
  if (t.repo.profile != null) {
    return '${heavyGuestDisplay(cargo.verb)} (${t.repo.id})';
  }
  final String what = '${heavyGuestDisplay(cargo.verb)} ${cargo.args.join(' ')}'
      .trim();
  return '${what.length <= 90 ? what : '${what.substring(0, 90)}...'} '
      '(${t.repo.id}: ${p.basename(t.root)})';
}

// ------------------------------------------------------------------- heat

/// Up to this a run here is over before another machine has the snapshot: it
/// is not sent, and takes a light lane instead of a slot.
const int kHeavyGuestHotMs = 60 * 1000;

/// How much of a run cargo has done here before.
enum HeavyGuestHeat {
  /// Nothing it could use is known of: it compiles its dependencies too.
  cold,

  /// Built here, and sources changed since.
  changed,

  /// Built here, and no source changed since.
  built,
}

/// What each takes here while no run like it was timed.
const Map<HeavyGuestHeat, int> kHeavyGuestPriorMs = <HeavyGuestHeat, int>{
  HeavyGuestHeat.cold: 6 * 60 * 1000,
  HeavyGuestHeat.changed: 45 * 1000,
  HeavyGuestHeat.built: 20 * 1000,
};

/// The runs that ended here, one a line, in the scheduler's directory.
const String kHeavyGuestRunsFile = 'guest-runs.jsonl';

/// One of them.
typedef HeavyGuestRun = ({
  int atMs,
  String repo,
  String root,
  String build,
  bool filtered,
  HeavyGuestHeat heat,
  int ms,
});

/// What [cargo] builds, whichever tests of it then run: two runs alike in it
/// use each other's output.
String heavyGuestBuildKey(HeavyGuestTarget t, HeavyGuestCommand cargo) {
  if (!cargo.usesCargo) {
    return jsonEncode(<String>[cargo.verb, t.dir, ...cargo.args]);
  }
  final int end = cargo.args.indexOf('--');
  final List<String> built = <String>[
    for (final String a in end < 0 ? cargo.args : cargo.args.sublist(0, end))
      if (a.startsWith('-') && !a.startsWith('--color') && a != '-q') a,
  ]..sort();
  return <String>[
    cargo.verb,
    if (t.dir.isNotEmpty) 'in ${t.dir}',
    ...built,
  ].join(' ');
}

/// Where the logs of run [runId] go: beside the scheduler's, never into the
/// other repository. Those of a week ago are removed.
Directory heavyGuestRunDir(Directory stateDir, String repo, String runId) {
  final Directory runs = Directory('${stateDir.path}/runs');
  final DateTime old = DateTime.now().subtract(const Duration(days: 7));
  if (runs.existsSync()) {
    for (final Directory d in runs.listSync().whereType<Directory>()) {
      try {
        if (d.statSync().modified.isBefore(old)) d.deleteSync(recursive: true);
      } on FileSystemException {
        // Another run is removing it, or reading it.
      }
    }
  }
  return Directory('${runs.path}/$repo-$runId');
}

List<HeavyGuestRun> readHeavyGuestRuns(Directory stateDir) {
  final File f = File('${stateDir.path}/$kHeavyGuestRunsFile');
  if (!f.existsSync()) return <HeavyGuestRun>[];
  final List<HeavyGuestRun> out = <HeavyGuestRun>[];
  for (final String line in f.readAsLinesSync()) {
    try {
      final Map<String, Object?> j = jsonDecode(line) as Map<String, Object?>;
      out.add((
        atMs: j['at']! as int,
        repo: j['repo']! as String,
        root: j['root']! as String,
        build: j['build']! as String,
        filtered: j['filtered']! as bool,
        heat: HeavyGuestHeat.values.byName(j['heat']! as String),
        ms: j['ms']! as int,
      ));
    } on Object {
      // A line cut off by the end of its writer.
    }
  }
  return out;
}

void appendHeavyGuestRun(Directory stateDir, HeavyGuestRun r) {
  stateDir.createSync(recursive: true);
  appendBoundedLog(
    File('${stateDir.path}/$kHeavyGuestRunsFile'),
    '${jsonEncode(<String, Object?>{'at': r.atMs, 'repo': r.repo, 'root': r.root, 'build': r.build, 'filtered': r.filtered, 'heat': r.heat.name, 'ms': r.ms})}\n',
    maxBytes: 1024 * 1024,
  );
}

/// How long [cargo] takes on this machine now, and why: by what is built in
/// its target directory, whether a source is newer, and what such runs took.
({HeavyGuestHeat heat, int ms}) heavyGuestEstimate(
  HeavyGuestTarget t,
  HeavyGuestCommand cargo, {
  required List<String> command,
  required Map<String, String> environment,
  required String cwd,
  required List<HeavyGuestRun> runs,
}) {
  final String build = heavyGuestBuildKey(t, cargo);
  if (!cargo.usesCargo) {
    // A Rust target directory tells us nothing about other toolchains.
    // Until measured, prefer an available cloud machine for whole suites.
    final List<int> measured = <int>[
      for (final HeavyGuestRun r in runs.reversed)
        if (r.root == t.root && r.build == build) r.ms,
    ].take(5).toList()..sort();
    return (
      heat: HeavyGuestHeat.cold,
      ms: measured.isEmpty
          ? kHeavyGuestPriorMs[HeavyGuestHeat.cold]!
          : measured[measured.length ~/ 2],
    );
  }
  final Directory target = _targetDir(
    t,
    command,
    environment: environment,
    cwd: cwd,
  );
  final Directory profile = Directory('${target.path}/${_profileDir(cargo)}');
  int? last = _builtAtMs(profile, cargo);
  if (target.existsSync()) {
    for (final HeavyGuestRun r in runs) {
      if (r.root == t.root && r.build == build && r.atMs > (last ?? 0)) {
        last = r.atMs;
      }
    }
  }
  final HeavyGuestHeat heat = last != null
      ? _sourceNewerThan(Directory(t.root), last)
            ? HeavyGuestHeat.changed
            : HeavyGuestHeat.built
      // A test file nobody built yet, of a crate whose others were: what it
      // depends on is compiled.
      : _crateBuilt(t, profile, cargo)
      ? HeavyGuestHeat.changed
      : HeavyGuestHeat.cold;
  // Of runs just like it; with none, of the crate's other tests.
  List<int> like(bool Function(HeavyGuestRun r) same) => <int>[
    for (final HeavyGuestRun r in runs)
      if (r.repo == t.repo.id && r.heat == heat && same(r)) r.ms,
  ];
  List<int> took = like(
    (HeavyGuestRun r) => r.build == build && r.filtered == cargo.filtered,
  );
  if (took.isEmpty) {
    took = like((HeavyGuestRun r) => _anyTest(r.build) == _anyTest(build));
  }
  final List<int> recent = took.length <= 5
      ? took
      : took.sublist(took.length - 5);
  recent.sort();
  return (
    heat: heat,
    ms: recent.isEmpty ? kHeavyGuestPriorMs[heat]! : recent[recent.length ~/ 2],
  );
}

/// A build key ([heavyGuestBuildKey]) without which test file it is of.
String _anyTest(String build) =>
    build.replaceAll(RegExp(r' --test=[^ ]+'), ' --test');

/// Whether test binaries were built in [profile] of the crate that has the
/// `--test` file [cargo] names.
bool _crateBuilt(
  HeavyGuestTarget t,
  Directory profile,
  HeavyGuestCommand cargo,
) {
  final String? test = _option(cargo, '--test');
  if (cargo.verb != 'test' || test == null) return false;
  final Directory crates = Directory('${t.root}/crates');
  final String? package =
      _option(cargo, '--package') ??
      (!crates.existsSync()
          ? null
          : crates
                .listSync()
                .map((FileSystemEntity e) => e.path)
                .where((String d) => File('$d/tests/$test.rs').existsSync())
                .map(p.basename)
                .firstOrNull);
  final Directory marks = Directory('${profile.path}/.fingerprint');
  if (package == null || !marks.existsSync()) return false;
  return marks.listSync().whereType<Directory>().any((Directory d) {
    final String name = p.basename(d.path);
    final int dash = name.lastIndexOf('-');
    return dash > 0 &&
        name.substring(0, dash) == package &&
        d.listSync().any(
          (FileSystemEntity f) => p.basename(f.path).startsWith('test-'),
        );
  });
}

String? _option(HeavyGuestCommand cargo, String name) => cargo.args
    .where((String a) => a.startsWith('$name='))
    .map((String a) => a.substring(name.length + 1))
    .firstOrNull;

Directory _targetDir(
  HeavyGuestTarget t,
  List<String> command, {
  required Map<String, String> environment,
  required String cwd,
}) {
  for (int i = 1; i < command.length && command[i] != '--'; i++) {
    if (command[i] == '--target-dir' && i + 1 < command.length) {
      return Directory(p.join(cwd, command[i + 1]));
    }
    if (command[i].startsWith('--target-dir=')) {
      return Directory(
        p.join(cwd, command[i].substring('--target-dir='.length)),
      );
    }
  }
  final String? env = environment['CARGO_TARGET_DIR'];
  return env != null && env.isNotEmpty
      ? Directory(p.join(cwd, env))
      : Directory('${t.root}/target');
}

String _profileDir(HeavyGuestCommand cargo) {
  for (final String a in cargo.args) {
    if (a == '--release' || a == '-r') return 'release';
    if (a.startsWith('--profile=')) {
      final String name = a.substring('--profile='.length);
      return switch (name) {
        'dev' || 'test' => 'debug',
        'bench' => 'release',
        _ => name,
      };
    }
  }
  return 'debug';
}

/// When cargo last had the test binaries of [cargo] up to date in [profile],
/// by its own marks; null when it never built them -- or when they do not say:
/// a check's marks read like a build's, and no list says which binaries a
/// whole workspace has. Those go by the runs on record.
int? _builtAtMs(Directory profile, HeavyGuestCommand cargo) {
  if (cargo.verb != 'test') return null;
  final String? package = _option(cargo, '--package');
  final String? test = _option(cargo, '--test');
  if (package == null && test == null) return null;
  final Directory marks = Directory('${profile.path}/.fingerprint');
  if (!marks.existsSync()) return null;
  int? last;
  for (final Directory d in marks.listSync().whereType<Directory>()) {
    final String name = p.basename(d.path);
    final int dash = name.lastIndexOf('-');
    if (dash < 0 || (package != null && name.substring(0, dash) != package)) {
      continue;
    }
    final bool built = d.listSync().any((FileSystemEntity f) {
      final String n = p.basename(f.path);
      return test == null
          ? n.startsWith('test-') && !n.endsWith('.json')
          : n == 'test-integration-test-$test';
    });
    final FileStat mark = File('${d.path}/invoked.timestamp').statSync();
    if (!built || mark.type != FileSystemEntityType.file) continue;
    final int ms = mark.modified.millisecondsSinceEpoch;
    if (ms > (last ?? 0)) last = ms;
  }
  return last;
}

/// Directories no source of a crate is in.
const Set<String> _notSource = <String>{
  '.git',
  '.claude',
  'node_modules',
  'out',
  'files',
  'target',
};
final RegExp _source = RegExp(r'\.(rs|toml|lock|c|h|js)$');

/// Whether a file cargo compiles, or its directory (one was added or
/// removed), changed after [ms].
bool _sourceNewerThan(Directory root, int ms) {
  final List<Directory> open = <Directory>[root];
  while (open.isNotEmpty) {
    final List<FileSystemEntity> here;
    try {
      here = open.removeLast().listSync(followLinks: false);
    } on FileSystemException {
      continue;
    }
    for (final FileSystemEntity e in here) {
      if (e is Directory) {
        if (!_notSource.contains(p.basename(e.path))) open.add(e);
      } else if (e is File && _source.hasMatch(e.path)) {
        if (e.statSync().modified.millisecondsSinceEpoch > ms) return true;
      }
    }
  }
  return false;
}
