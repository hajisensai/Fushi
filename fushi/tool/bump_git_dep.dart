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
// checks that every place agrees afterwards.
//
// Only dart:* imports (plus patched_pub.dart, itself dart:* only): it may run
// before pub get.

import 'dart:io';

import 'patched_pub.dart' show gitUrlFor;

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

  pinned.single.renameSync('${patches.path}/$repo-$sha');
  stdout.writeln('ci/patches/git/$repo-$old -> $repo-$sha');

  final List<Directory> crates = <Directory>[
    for (final FileSystemEntity e in Directory('$root/native').listSync())
      if (e is Directory) e,
  ]..sort((Directory a, Directory b) => a.path.compareTo(b.path));

  for (final Directory crate in crates) {
    final File toml = File('${crate.path}/Cargo.toml');
    if (!toml.existsSync()) continue;
    final String before = toml.readAsStringSync();
    final String after = rewriteCargoRev(before, url, old, sha);
    if (after != before) {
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
    final List<String> stale = lockRevsFrom(
      lock.readAsStringSync(),
      url,
    ).where((String r) => r != sha).toList();
    if (stale.isNotEmpty) {
      stderr.writeln(
        'bump_git_dep: native/${_baseName(crate.path)}/Cargo.lock still resolves $repo at $stale',
      );
      exit(1);
    }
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

/// Rewrites every `git = "<url>", rev = "<old>"` of [url] in a Cargo.toml to [sha].
String rewriteCargoRev(String toml, String url, String old, String sha) {
  final RegExp re = RegExp(
    '(git\\s*=\\s*"${RegExp.escape(_urlStem(url))}(?:\\.git)?"\\s*,\\s*rev\\s*=\\s*")'
    '${RegExp.escape(old)}(")',
  );
  return toml.replaceAllMapped(
    re,
    (Match m) => '${m.group(1)}$sha${m.group(2)}',
  );
}

final RegExp _lockPackage = RegExp(
  r'\[\[package\]\]\s*\nname\s*=\s*"([^"]+)"[^\[]*?\nsource\s*=\s*"git\+([^"?#]+)\?rev=([0-9a-f]+)#',
);

/// Names of the packages a Cargo.lock resolves from [url] (sorted, distinct).
List<String> lockPackagesFrom(String lock, String url) {
  final String stem = _urlStem(url);
  return <String>{
    for (final RegExpMatch m in _lockPackage.allMatches(lock))
      if (_urlStem(m.group(2)!) == stem) m.group(1)!,
  }.toList()..sort();
}

/// The `rev=` values a Cargo.lock resolves [url] at (distinct).
List<String> lockRevsFrom(String lock, String url) {
  final String stem = _urlStem(url);
  return <String>{
    for (final RegExpMatch m in _lockPackage.allMatches(lock))
      if (_urlStem(m.group(2)!) == stem) m.group(3)!,
  }.toList()..sort();
}

String _baseName(String path) => path.replaceAll(r'\', '/').split('/').last;

Future<void> _run(String exe, List<String> args, String cwd) async {
  final Process p = await Process.start(
    exe,
    args,
    workingDirectory: cwd,
    mode: ProcessStartMode.inheritStdio,
    runInShell: Platform.isWindows && exe == 'cargo',
  );
  final int code = await p.exitCode;
  if (code != 0) {
    stderr.writeln('bump_git_dep: $exe ${args.join(' ')} exited $code');
    exit(code);
  }
}
