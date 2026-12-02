// tests-for-changes: ci/patches/git/**
// Bumps a patched git dependency (today: fushi-subtitles) to another commit.
//
//   dart fushi/tool/bump_git_dep.dart <repo> <sha>     # from the repo root
//   dart fushi/tool/bump_git_dep.dart fushi-subtitles 0123abcd...  (full 40-hex sha)
//
// The sha of a git dependency is written once per side:
//
// - Dart: the `ci/patches/git/<repo>-<sha>/` dir name. The root pubspec
//   overrides the repo's packages with the patched copy patched_pub.dart builds
//   from `ci/patches/git.urls` + that sha; workspace members depend on them with
//   `any`.
// - Rust: the `rev` of the repo's crates in `native/*/Cargo.toml`, plus the
//   `native/*/Cargo.lock` entries cargo resolves from it.
//
// This tool moves both in one go (rename the patch dir, rewrite every Cargo.toml
// rev, `cargo update -p` every lock that resolves a crate of the repo), rebuilds
// the patched copy (patched_pub.dart sync -- fails if the overlay no longer
// applies to the new commit) and regenerates the native license bundle
// (fushi/tool/native_licenses.dart). git_dep_sha_single_source_guard_test.dart
// checks every place agrees afterwards, through the same parser
// ([cargoTomlGitDepsOf], [cargoLockGitPackagesOf], [cargoGitPinProblems]).
//
// Only dart:* imports (plus patched_pub.dart, itself dart:* only): it may run
// before pub get.

import 'dart:io';

import 'patched_pub.dart' show gitUrlFor;
import 'test_flow/step_processes.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('usage: dart fushi/tool/bump_git_dep.dart <repo> <sha>');
    exit(64);
  }
  final String repo = args[0];
  final String sha = args[1].toLowerCase();
  if (!isFullSha(sha)) {
    stderr.writeln('bump_git_dep: "$sha" is not a full 40-hex commit sha');
    exit(64);
  }
  final String root = File.fromUri(
    Platform.script,
  ).parent.parent.parent.path.replaceAll(r'\', '/');
  final String url = gitUrlFor(root, repo);

  final Directory patches = Directory('$root/ci/patches/git');
  final List<Directory> pinned = <Directory>[
    for (final FileSystemEntity e in patches.listSync())
      if (e is Directory && _baseName(e.path).startsWith('$repo-')) e,
  ];
  if (pinned.length != 1) {
    stderr.writeln(
      'bump_git_dep: expected exactly one ci/patches/git/$repo-<sha>/, found ${pinned.length}',
    );
    exit(1);
  }
  final String old = _baseName(pinned.single.path).substring(repo.length + 1);
  if (old == sha) {
    stdout.writeln('bump_git_dep: $repo already at $sha');
    return;
  }

  final List<Directory> crates = <Directory>[
    for (final FileSystemEntity e in Directory('$root/native').listSync())
      if (e is Directory) e,
  ]..sort((Directory a, Directory b) => a.path.compareTo(b.path));

  // Refuse before touching anything when the tree is not in the shape this tool
  // can move (a branch / tag pin, a rev other than the patch dir's sha): the
  // rewrite only moves `rev = "<old>"`, anything else would be left behind.
  final List<String> before = cargoGitPinProblems(
    url: url,
    sha: old,
    cargoTomls: _readCrateFiles(root, crates, 'Cargo.toml'),
    cargoLocks: _readCrateFiles(root, crates, 'Cargo.lock'),
  );
  if (before.isNotEmpty) {
    stderr.writeln(
      'bump_git_dep: the Rust side does not pin $repo at $old the way this tool '
      'expects; fix these first:\n  ${before.join('\n  ')}',
    );
    exit(1);
  }

  pinned.single.renameSync('${patches.path}/$repo-$sha');
  stdout.writeln('ci/patches/git/$repo-$old -> $repo-$sha');

  for (final Directory crate in crates) {
    final File toml = File('${crate.path}/Cargo.toml');
    if (!toml.existsSync()) continue;
    final String text = toml.readAsStringSync();
    final String after = rewriteCargoRev(text, url, old, sha);
    if (after != text) {
      toml.writeAsStringSync(after);
      stdout.writeln('native/${_baseName(crate.path)}/Cargo.toml: rev -> $sha');
    }
  }

  for (final Directory crate in crates) {
    final File lock = File('${crate.path}/Cargo.lock');
    if (!lock.existsSync()) continue;
    final List<String> names = lockPackagesFrom(lock.readAsStringSync(), url);
    if (names.isEmpty) continue;
    final List<String> cargoArgs = <String>[
      'update',
      for (final String n in names) ...<String>['-p', n],
    ];
    stdout.writeln(
      'native/${_baseName(crate.path)}: cargo ${cargoArgs.join(' ')}',
    );
    await _run('cargo', cargoArgs, crate.path);
  }

  final List<String> after = cargoGitPinProblems(
    url: url,
    sha: sha,
    cargoTomls: _readCrateFiles(root, crates, 'Cargo.toml'),
    cargoLocks: _readCrateFiles(root, crates, 'Cargo.lock'),
  );
  if (after.isNotEmpty) {
    stderr.writeln(
      'bump_git_dep: the Rust side still disagrees with $sha:\n  ${after.join('\n  ')}',
    );
    exit(1);
  }

  await _run(Platform.resolvedExecutable, <String>[
    '$root/fushi/tool/patched_pub.dart',
    'sync',
    '--repo=$root',
  ], root);
  await _run(Platform.resolvedExecutable, <String>[
    'run',
    'tool/native_licenses.dart',
  ], '$root/fushi');

  stdout.writeln(
    'bump_git_dep: $repo $old -> $sha. Stage ci/patches/git/, native/*/Cargo.toml, '
    'native/*/Cargo.lock and fushi/assets/licenses/native/.',
  );
}

/// Whether [sha] is a full lowercase 40-hex commit id.
bool isFullSha(String sha) => RegExp(r'^[0-9a-f]{40}$').hasMatch(sha);

/// [url] without a trailing `.git`: Cargo.toml / Cargo.lock write it either way.
String _urlStem(String url) => url.replaceAll(RegExp(r'\.git$'), '');

/// One Cargo.toml dependency whose `git` source is a given repo url: the span of
/// its table (an inline `{ ... }`, or a `[dependencies.<name>]` section) and the
/// string keys written in it. Key order does not matter.
final class CargoGitDep {
  const CargoGitDep({
    required this.start,
    required this.end,
    required this.keys,
  });

  /// Span of the table text in the Cargo.toml (`[start, end)`).
  final int start;
  final int end;

  /// String-valued keys of the table (`git`, `rev`, `branch`, `tag`, ...).
  final Map<String, String> keys;

  /// The pinned commit, if the table writes one.
  String? get rev => keys['rev'];

  /// Pinned to exactly one commit: a `rev`, and no `branch` / `tag`.
  bool get pinnedByRev =>
      rev != null && !keys.containsKey('branch') && !keys.containsKey('tag');

  /// How the table pins the repo, for diagnostics.
  String get pinText {
    final String text = <String>[
      for (final String k in const <String>['rev', 'branch', 'tag'])
        if (keys.containsKey(k)) '$k = "${keys[k]}"',
    ].join(', ');
    return text.isEmpty ? 'no rev/branch/tag' : text;
  }
}

// A TOML string value: basic (`"..."`, group 1) or literal (`'...'`, group 2).
const String _tomlString = r'''(?:"((?:[^"\\]|\\.)*)"|'([^']*)')''';
final RegExp _tomlGitKey = RegExp(
  '(?:^|[\\s,{])git\\s*=\\s*$_tomlString',
  multiLine: true,
);
final RegExp _tomlStringKey = RegExp(
  '(?:^|[\\s,{])([A-Za-z0-9_-]+)\\s*=\\s*$_tomlString',
  multiLine: true,
);
final RegExp _tomlRevKey = RegExp(
  '(?:^|[\\s,{])rev\\s*=\\s*$_tomlString',
  multiLine: true,
);
final RegExp _tomlHeader = RegExp(r'^\s*\[', multiLine: true);

/// The value of a [_tomlString] match whose string alternatives start at
/// group [first].
String _tomlValue(RegExpMatch m, int first) =>
    m.group(first) ?? m.group(first + 1)!;

/// [toml] with every comment (`#` outside a string, to end of line) blanked to
/// spaces: same length and offsets, so spans found in it index the original.
/// A commented-out pin is not a pin -- without this a stale `# x = { git = ...,
/// rev = ... }` line would count as the Rust side's pin while the real one is
/// written some way the parser misses.
String _tomlCode(String toml) {
  final StringBuffer out = StringBuffer();
  String? quote;
  bool comment = false;
  for (int i = 0; i < toml.length; i++) {
    final String c = toml[i];
    if (c == '\n') {
      comment = false;
      quote = null; // single-line strings end at the line end at the latest
      out.write(c);
    } else if (comment) {
      out.write(c == '\r' ? c : ' ');
    } else if (quote != null) {
      out.write(c);
      if (quote == '"' && c == r'\' && i + 1 < toml.length) {
        out.write(toml[++i]);
      } else if (c == quote) {
        quote = null;
      }
    } else if (c == '#') {
      comment = true;
      out.write(' ');
    } else {
      if (c == '"' || c == "'") quote = c;
      out.write(c);
    }
  }
  return out.toString();
}

/// Every dependency of a Cargo.toml that names [url] as its `git` source, in
/// file order, whatever the key order, table style, quote style or comments.
/// The guard and [rewriteCargoRev] share this parser, so a pin the rewrite
/// cannot move is a pin the guard reports.
List<CargoGitDep> cargoTomlGitDepsOf(String source, String url) {
  final String toml = _tomlCode(source);
  final String stem = _urlStem(url);
  final List<CargoGitDep> deps = <CargoGitDep>[];
  for (final RegExpMatch m in _tomlGitKey.allMatches(toml)) {
    if (_urlStem(_tomlValue(m, 1)) != stem) continue;
    final int lineStart = toml.lastIndexOf('\n', m.start) + 1;
    final int brace = toml.lastIndexOf('{', m.end);
    int start;
    int end;
    if (brace >= lineStart) {
      // Inline table: TOML 1.0 keeps it on one line, up to its closing brace.
      start = brace;
      final int close = toml.indexOf('}', m.end);
      end = close < 0 ? toml.length : close + 1;
    } else {
      // A `[dependencies.<name>]` section: from its header to the next one.
      start = 0;
      for (final RegExpMatch h in _tomlHeader.allMatches(toml)) {
        if (h.start > m.start) break;
        start = h.start;
      }
      end = toml.length;
      for (final RegExpMatch h in _tomlHeader.allMatches(toml, m.end)) {
        end = h.start;
        break;
      }
    }
    deps.add(
      CargoGitDep(
        start: start,
        end: end,
        keys: <String, String>{
          for (final RegExpMatch k in _tomlStringKey.allMatches(
            toml.substring(start, end),
          ))
            k.group(1)!: _tomlValue(k, 2),
        },
      ),
    );
  }
  return deps;
}

/// Rewrites the `rev` of every [url] dependency of a Cargo.toml from [old] to
/// [sha] (any key order, inline or section table, either quote style; comments
/// untouched). Other repos are untouched.
String rewriteCargoRev(String toml, String url, String old, String sha) {
  final String code = _tomlCode(toml);
  String out = toml;
  // Back to front: earlier spans keep their offsets while later ones change.
  for (final CargoGitDep dep in cargoTomlGitDepsOf(toml, url).reversed) {
    if (dep.rev != old) continue;
    final List<RegExpMatch> revs = _tomlRevKey
        .allMatches(code.substring(dep.start, dep.end))
        .toList();
    for (final RegExpMatch m in revs.reversed) {
      if (_tomlValue(m, 1) != old) continue;
      // The value sits right before the closing quote the match ends on.
      final int valueEnd = dep.start + m.end - 1;
      out = out.replaceRange(valueEnd - old.length, valueEnd, sha);
    }
  }
  return out;
}

/// One `[[package]]` of a Cargo.lock resolved from a git source.
final class CargoLockGitPackage {
  const CargoLockGitPackage({
    required this.name,
    required this.query,
    required this.commit,
  });

  final String name;

  /// What Cargo.toml asked for (`rev=<sha>`, `branch=main`, `tag=v1`, or empty).
  final String query;

  /// The `#<commit>` fragment: the commit cargo actually resolved, whatever
  /// [query] was. Empty only if the lock is malformed.
  final String commit;
}

final RegExp _lockName = RegExp(r'^name\s*=\s*"([^"]+)"', multiLine: true);
final RegExp _lockSource = RegExp(
  r'^source\s*=\s*"git\+([^"]+)"',
  multiLine: true,
);

/// Every package a Cargo.lock resolves from [url], in file order, whatever form
/// its source takes (`?rev=`, `?branch=`, `?tag=`, bare).
List<CargoLockGitPackage> cargoLockGitPackagesOf(String lock, String url) {
  final String stem = _urlStem(url);
  final List<CargoLockGitPackage> out = <CargoLockGitPackage>[];
  for (final String block in lock.split('[[package]]').skip(1)) {
    final RegExpMatch? source = _lockSource.firstMatch(block);
    final RegExpMatch? name = _lockName.firstMatch(block);
    if (source == null || name == null) continue;
    final String spec = source.group(1)!;
    final int hash = spec.indexOf('#');
    final String located = hash < 0 ? spec : spec.substring(0, hash);
    final int q = located.indexOf('?');
    final String base = q < 0 ? located : located.substring(0, q);
    if (_urlStem(base) != stem) continue;
    out.add(
      CargoLockGitPackage(
        name: name.group(1)!,
        query: q < 0 ? '' : located.substring(q + 1),
        commit: hash < 0 ? '' : spec.substring(hash + 1),
      ),
    );
  }
  return out;
}

/// Names of the packages a Cargo.lock resolves from [url] (sorted, distinct).
List<String> lockPackagesFrom(String lock, String url) => <String>{
  for (final CargoLockGitPackage pkg in cargoLockGitPackagesOf(lock, url))
    pkg.name,
}.toList()..sort();

/// The commits a Cargo.lock actually resolved [url] at (sorted, distinct).
List<String> lockRevsFrom(String lock, String url) => <String>{
  for (final CargoLockGitPackage pkg in cargoLockGitPackagesOf(lock, url))
    pkg.commit,
}.toList()..sort();

/// Everything on the Rust side that disagrees with pinning [url] at [sha].
///
/// [cargoTomls] / [cargoLocks] map a crate dir (e.g. `native/fushi_compute`) to
/// the text of its Cargo.toml / Cargo.lock. Empty = the Rust side pins exactly
/// [sha]. Checks:
/// - every Cargo.toml table naming [url] writes `rev = "<sha>"` and no
///   `branch` / `tag`;
/// - every Cargo.lock package from [url] resolved commit [sha] (the `#`
///   fragment, whatever the `?` query);
/// - a crate whose Cargo.toml pins [url] has a Cargo.lock that resolves it;
/// - at least one Cargo.toml pins [url]: if the pin is rewritten into a shape
///   this parser misses, the scan must go red, not silently find nothing.
List<String> cargoGitPinProblems({
  required String url,
  required String sha,
  required Map<String, String> cargoTomls,
  required Map<String, String> cargoLocks,
}) {
  final List<String> problems = <String>[];
  int tomlPins = 0;
  for (final MapEntry<String, String> toml in cargoTomls.entries) {
    final List<CargoGitDep> deps = cargoTomlGitDepsOf(toml.value, url);
    if (deps.isEmpty) continue;
    tomlPins += deps.length;
    for (final CargoGitDep dep in deps) {
      if (!dep.pinnedByRev) {
        problems.add(
          '${toml.key}/Cargo.toml: must pin with rev only (${dep.pinText})',
        );
      } else if (dep.rev != sha) {
        problems.add('${toml.key}/Cargo.toml: rev = "${dep.rev}" != $sha');
      }
    }
    final String? lock = cargoLocks[toml.key];
    if (lock == null || cargoLockGitPackagesOf(lock, url).isEmpty) {
      problems.add(
        '${toml.key}/Cargo.lock: does not resolve $url that its Cargo.toml pins',
      );
    }
  }
  if (tomlPins == 0) {
    problems.add('no native/*/Cargo.toml pins $url (Rust side not found)');
  }
  for (final MapEntry<String, String> lock in cargoLocks.entries) {
    for (final CargoLockGitPackage pkg in cargoLockGitPackagesOf(
      lock.value,
      url,
    )) {
      if (pkg.commit != sha) {
        problems.add(
          '${lock.key}/Cargo.lock: ${pkg.name} resolved at '
          '"${pkg.commit}" (${pkg.query}) != $sha',
        );
      }
    }
  }
  return problems;
}

/// Crate dir (relative to [root]) -> text of its [file], for crates that have one.
Map<String, String> _readCrateFiles(
  String root,
  List<Directory> crates,
  String file,
) => <String, String>{
  for (final Directory crate in crates)
    if (File('${crate.path}/$file').existsSync())
      'native/${_baseName(crate.path)}': File(
        '${crate.path}/$file',
      ).readAsStringSync(),
};

String _baseName(String path) => path.replaceAll(r'\', '/').split('/').last;

Future<void> _run(String exe, List<String> args, String cwd) async {
  // Tied to all it starts (test_flow/step_processes.dart): cargo's rustc /
  // build scripts end with it.
  final int code = await inStepProcesses((StepProcesses steps) async {
    final Process p = await steps.start(
      exe,
      args,
      workingDirectory: cwd,
      mode: ProcessStartMode.inheritStdio,
      shellOnWindows: exe == 'cargo',
    );
    return p.exitCode;
  });
  if (code != 0) {
    stderr.writeln('bump_git_dep: $exe ${args.join(' ')} exited $code');
    exit(code);
  }
}
