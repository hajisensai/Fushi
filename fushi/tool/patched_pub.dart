// tests-for-changes: ci/patches/git/**
// tests-for-changes: ci/patches/hosted/**
// Patched third-party pub packages, isolated per checkout.
//
//   dart fushi/tool/patched_pub.dart sync    # heal the pub cache + link (bootstrap / prepare / CI)
//   dart fushi/tool/patched_pub.dart link    # link only (git hooks after a branch switch)
//   dart fushi/tool/patched_pub.dart check   # diagnostic: exit 1 when a link is missing / stale or the
//                                            # pub cache holds patch files (no network; CI calls it)
//   dart fushi/tool/patched_pub.dart gc      # store housekeeping only (sync does it too)
//
// Called through `bash ci/apply-patches.sh`, which every flow runs BEFORE its
// first pub get in the workspace (bootstrap, dist worker prepare, every CI job).
//
// Why: the old ci/apply-patches.sh copied ci/patches/hosted/<pkg>-<ver>/ over
// the machine-wide pub cache and never restored it. One branch's bootstrap
// then compiled into every checkout on the machine (and into both dist slots),
// and a branch without that patch never got the upstream files back.
//
// How: the root pubspec.yaml overrides every patched package with a path
// dependency on `.dart_tool/fushi_patched/<name>` (a git repository's packages:
// `.dart_tool/fushi_patched/<repo>/<subdir>`). That path is this checkout's
// view of an immutable, content-addressed copy in a machine-wide store
// outside the pub cache -- a symlink to it on macOS / Linux, a full copy of
// it on Windows ([placeEntry]: Windows' RedirectionGuard refuses junctions a
// standard account made, BUG-5805): `<store>/<name>-<version>-<hash>` = the verified
// upstream archive (git: the pinned commit) + the overlay in ci/patches, where
// <hash> covers the upstream identity and every overlay file. An entry is
// built in a temp dir and renamed into place, so it exists only complete and
// is reused as is by every checkout that has the same patch set; another
// patch set is another entry. Pub resolves the override itself, so the lock,
// `--enforce-lockfile`, pub's own up-to-date check (`dart run` / `dart test` /
// `dart build`) and Flutter's implicit pub get all agree with the patched copy
// -- nothing rewrites package_config after pub get, so nothing can undo it.
//
// The pub cache is never written by the patch step. `sync` additionally heals
// it once a checkout of this kind runs on a machine an older branch polluted:
// a hosted package directory whose files were touched after pub extracted it
// (pub writes a package in one burst) is compared with its verified upstream
// archive, and files that differ or that the archive does not have are put
// back. Packages that turn out pristine are stamped, so the comparison (and
// the download) happens once per change.
//
// Only dart:* imports: this runs before pub get, when no package_config exists.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

/// Repo-relative directory holding the per-checkout links (gitignored via `.dart_tool/`).
const String kLinkDir = '.dart_tool/fushi_patched';

/// Bumped when the layout of a store entry changes, so old entries are not reused.
/// v2: every entry carries [kEntryManifest], written last (after the build was
/// checked against the archive's file list) and before the rename into place.
const String kStoreFormat = 'fushi-patched-pub v2';

/// Written into an entry as the last step of a build that was checked complete;
/// an entry without it (or with another key / format) is rebuilt.
const String kEntryManifest = '.fushi-patched-entry';

/// Shown in `.dart_tool/fushi_patched/` (next to the links) for whoever lands
/// there from pub's "could not find package ... at .dart_tool/fushi_patched/...".
const String kLinkDirReadme = 'README.txt';

Future<void> main(List<String> args) async {
  final String command = args.isEmpty ? 'sync' : args.first;
  final String repo = _argValue(args, '--repo') ?? _repoRootFromScript();
  final PatchedPubEnv env = PatchedPubEnv.fromEnvironment(repo);
  try {
    switch (command) {
      case 'sync':
        await healPubCache(env);
        await linkAll(env);
        gcStore(env);
      case 'link':
        await linkAll(env);
      case 'heal':
        await healPubCache(env);
      case 'gc':
        gcStore(env);
      case 'check':
        final List<String> problems = <String>[
          ...checkLinks(env),
          for (final String f in pubCacheResidue(env))
            'pub cache holds a patch file (an older branch\'s ci/apply-patches.sh '
                'copied it there): $f',
        ];
        for (final String p in problems) {
          stderr.writeln('patched_pub: $p');
        }
        if (problems.isNotEmpty) {
          stderr.writeln(
            'patched_pub: run `bash ci/apply-patches.sh` (links + pub cache heal)',
          );
          exitCode = 1;
        } else {
          stdout.writeln(
            'patched_pub: links current, no patch file in the pub cache (${env.pubCache})',
          );
        }
      default:
        stderr.writeln(
          'usage: dart fushi/tool/patched_pub.dart sync|link|heal|gc|check [--repo=<root>]',
        );
        exitCode = 64;
    }
  } on PatchedPubException catch (e) {
    stderr.writeln('patched_pub: error: ${e.message}');
    exitCode = 1;
  }
}

String? _argValue(List<String> args, String name) {
  for (final String a in args) {
    if (a.startsWith('$name=')) return a.substring(name.length + 1);
  }
  return null;
}

String _repoRootFromScript() {
  // fushi/tool/patched_pub.dart -> repo root.
  final String script = File.fromUri(Platform.script).absolute.path;
  return File(script).parent.parent.parent.path;
}

class PatchedPubException implements Exception {
  PatchedPubException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Where things live. Tests build one with temp directories and a local hosted server.
class PatchedPubEnv {
  PatchedPubEnv({
    required this.repoRoot,
    required this.pubCache,
    required this.store,
    required this.hostedUrl,
    this.log = _stdoutLog,
    this.httpStall = const Duration(seconds: 60),
    bool? copyEntries,
  }) : copyEntries = copyEntries ?? Platform.isWindows {
    if (_isWithin(pubCache, store) || _samePath(pubCache, store)) {
      throw PatchedPubException(
        'the patched-package store ($store) must not be inside the pub cache ($pubCache)',
      );
    }
  }

  factory PatchedPubEnv.fromEnvironment(String repoRoot) {
    final Map<String, String> e = Platform.environment;
    return PatchedPubEnv(
      repoRoot: repoRoot,
      pubCache: defaultPubCache(e),
      store: defaultStore(e),
      hostedUrl: _trimSlash(
        (e['PUB_HOSTED_URL'] ?? '').isNotEmpty
            ? e['PUB_HOSTED_URL']!
            : 'https://pub.dev',
      ),
    );
  }

  final String repoRoot;
  final String pubCache;
  final String store;
  final String hostedUrl;
  final void Function(String) log;

  /// A download with no progress for this long fails (instead of hanging
  /// while it holds its temp build and the store's shared lock).
  final Duration httpStall;

  /// Whether a checkout gets a full copy of each store entry instead of a
  /// symlink to it ([placeEntry]). Windows always copies; tests set it to
  /// cover both layouts on any host.
  final bool copyEntries;
}

void _stdoutLog(String line) => stdout.writeln(line);

/// The pub cache pub itself uses (same rules as `dart pub`).
String defaultPubCache(Map<String, String> e) {
  if ((e['PUB_CACHE'] ?? '').isNotEmpty) return e['PUB_CACHE']!;
  if (Platform.isWindows && (e['LOCALAPPDATA'] ?? '').isNotEmpty) {
    return '${e['LOCALAPPDATA']}\\Pub\\Cache';
  }
  return '${e['HOME']}/.pub-cache';
}

/// Machine-wide store of patched copies; next to tool/vendored_binaries.py's cache.
String defaultStore(Map<String, String> e) {
  if ((e['FUSHI_PATCHED_PUB_STORE'] ?? '').isNotEmpty) {
    return e['FUSHI_PATCHED_PUB_STORE']!;
  }
  if (Platform.isWindows && (e['LOCALAPPDATA'] ?? '').isNotEmpty) {
    return '${e['LOCALAPPDATA']}\\fushi\\patched-pub';
  }
  return '${e['HOME']}/.cache/fushi/patched-pub';
}

// ---------------------------------------------------------------------------
// Targets: which links the root pubspec asks for, and their patch dirs.

sealed class PatchTarget {
  PatchTarget(this.link, this.patchDir);

  /// First segment under [kLinkDir].
  final String link;

  /// ci/patches/{hosted,git}/<dir>.
  final Directory patchDir;

  /// Identity of the pristine upstream source (part of the content hash).
  String get upstreamId;
  String get keyPrefix;
}

class HostedTarget extends PatchTarget {
  HostedTarget(super.link, super.patchDir, this.version, this.sha256);
  final String version;

  /// Pinned archive hash (ci/patches/hosted.sha256).
  final String sha256;
  String get name => link;
  @override
  String get upstreamId => 'hosted $name $version $sha256';
  @override
  String get keyPrefix => '$name-$version';
}

class GitTarget extends PatchTarget {
  GitTarget(super.link, super.patchDir, this.sha, this.url);
  final String sha;
  final String url;
  @override
  String get upstreamId => 'git $url $sha';
  @override
  String get keyPrefix => '$link-${sha.substring(0, 12)}';
}

/// Link names the root pubspec's overrides point into [kLinkDir].
Set<String> overrideLinks(String pubspecText) {
  final RegExp re = RegExp(
    r'''^\s+path:\s*["']?\.dart_tool/fushi_patched/([^/\s"']+)''',
    multiLine: true,
  );
  return <String>{
    for (final RegExpMatch m in re.allMatches(pubspecText)) m.group(1)!,
  };
}

/// `<package>-<version>` -> pinned archive sha256, from ci/patches/hosted.sha256.
Map<String, String> readPins(String repoRoot) {
  final File f = File('$repoRoot/ci/patches/hosted.sha256');
  if (!f.existsSync()) return <String, String>{};
  final Map<String, String> pins = <String, String>{};
  for (final String raw in f.readAsLinesSync()) {
    final String line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final List<String> parts = line.split(RegExp(r'\s+'));
    if (parts.length != 2 || !RegExp(r'^[0-9a-f]{64}$').hasMatch(parts[0])) {
      throw PatchedPubException('ci/patches/hosted.sha256: bad line "$line"');
    }
    pins[parts[1]] = parts[0];
  }
  return pins;
}

/// Resolves every override link to exactly one patch dir.
List<PatchTarget> readTargets(String repoRoot) {
  final String pubspec = File('$repoRoot/pubspec.yaml').readAsStringSync();
  final Set<String> links = overrideLinks(pubspec);
  final Map<String, String> pins = readPins(repoRoot);
  final List<PatchTarget> targets = <PatchTarget>[];
  for (final String link in links.toList()..sort()) {
    final List<Directory> hosted = _patchDirs(repoRoot, 'hosted', link);
    final List<Directory> gitDirs = _patchDirs(repoRoot, 'git', link);
    if (hosted.length + gitDirs.length != 1) {
      throw PatchedPubException(
        'pubspec.yaml overrides a package with path $kLinkDir/$link, which needs exactly one '
        'ci/patches/hosted/$link-<version>/ or ci/patches/git/$link-<sha>/ (found '
        '${<Directory>[...hosted, ...gitDirs].map(_baseName).join(', ')})',
      );
    }
    if (hosted.isNotEmpty) {
      final String id = _baseName(hosted.single);
      final String? sha = pins[id];
      if (sha == null) {
        throw PatchedPubException(
          'ci/patches/hosted.sha256 has no line for $id: pin the sha256 of its pub.dev archive '
          '(the old pubspec.lock entry, or archive_sha256 of the pub.dev API)',
        );
      }
      targets.add(
        HostedTarget(link, hosted.single, id.substring(link.length + 1), sha),
      );
    } else {
      final String sha = _baseName(gitDirs.single).substring(link.length + 1);
      targets.add(
        GitTarget(link, gitDirs.single, sha, gitUrlFor(repoRoot, link)),
      );
    }
  }
  return targets;
}

/// `<repo>` -> upstream git URL, from ci/patches/git.urls.
///
/// The Dart side writes a git dependency's sha in exactly one place (the
/// `ci/patches/git/<repo>-<sha>/` dir name) and its URL in exactly one place
/// (this file): workspace members depend on the overridden packages with
/// `any`, so no pubspec carries a `git:` block for them.
Map<String, String> readGitUrls(String repoRoot) {
  final File f = File('$repoRoot/ci/patches/git.urls');
  if (!f.existsSync()) return <String, String>{};
  final Map<String, String> urls = <String, String>{};
  for (final String raw in f.readAsLinesSync()) {
    final String line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final List<String> parts = line.split(RegExp(r'\s+'));
    if (parts.length != 2 || !parts[0].contains('://')) {
      throw PatchedPubException('ci/patches/git.urls: bad line "$line"');
    }
    urls[parts[1]] = parts[0];
  }
  return urls;
}

/// The git URL of [repo], from ci/patches/git.urls.
String gitUrlFor(String repoRoot, String repo) {
  final String? url = readGitUrls(repoRoot)[repo];
  if (url == null) {
    throw PatchedPubException(
      'ci/patches/git/$repo-<sha>/ has no `<url> $repo` line in ci/patches/git.urls',
    );
  }
  return url;
}

/// `ci/patches/<source>/` 下属于 override [link] 的补丁目录（`<link>-<版本 / sha>`）；
/// [source] 是 `hosted` 或 `git`。
List<Directory> _patchDirs(String repoRoot, String source, String link) =>
    _dirsWithPrefix('$repoRoot/ci/patches/$source', '$link-');

List<Directory> _dirsWithPrefix(String parent, String prefix) {
  final List<Directory> dirs = _listDirs(parent) ?? <Directory>[];
  return dirs.where((Directory d) => _baseName(d).startsWith(prefix)).toList();
}

List<Directory>? _listDirs(String path) {
  final Directory d = Directory(path);
  if (!d.existsSync()) return null;
  return d.listSync().whereType<Directory>().toList()
    ..sort((Directory a, Directory b) => a.path.compareTo(b.path));
}

// ---------------------------------------------------------------------------
// Content hash and store entries.

/// Every file of [dir], repo-style relative paths (forward slashes), sorted.
List<String> relativeFiles(Directory dir) {
  final String root = dir.absolute.path;
  final List<String> out = <String>[];
  for (final FileSystemEntity e in dir.listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (e is! File) continue;
    out.add(e.absolute.path.substring(root.length + 1).replaceAll(r'\', '/'));
  }
  out.sort();
  return out;
}

/// Hash of the upstream identity + every overlay file (path and bytes).
String patchHash(PatchTarget t) {
  final BytesBuilder b = BytesBuilder(copy: false)
    ..add(utf8.encode('$kStoreFormat\n${t.upstreamId}\n'));
  for (final String rel in relativeFiles(t.patchDir)) {
    final Uint8List bytes = File('${t.patchDir.path}/$rel').readAsBytesSync();
    b
      ..add(utf8.encode('$rel\x00${bytes.length}\x00'))
      ..add(bytes);
  }
  return sha256Hex(b.takeBytes()).substring(0, 16);
}

String storeKey(PatchTarget t) => '${t.keyPrefix}-${patchHash(t)}';

/// Makes sure a complete `<store>/<key>` exists and returns it.
///
/// Built in an [OwnedTemp] (gc never removes it while this process lives),
/// checked file by file against the archive + overlay it came from, marked
/// complete with [kEntryManifest], and only then renamed into place: an entry
/// directory either carries the manifest of its own key or is rebuilt.
Future<Directory> ensureStoreEntry(PatchedPubEnv env, PatchTarget t) async {
  final String key = storeKey(t);
  final Directory entry = Directory('${env.store}/$key');
  if (entry.existsSync()) {
    if (entryComplete(entry, key)) return entry;
    _retireIncomplete(env, entry);
  }
  final OwnedTemp owned = OwnedTemp.create(env, key);
  final Directory tmp = owned.dir;
  try {
    final TarTree files = switch (t) {
      HostedTarget() => readTarGz(
        await hostedArchive(env, t.name, t.version, expectSha256: t.sha256),
      ),
      GitTarget() => await gitTree(env, t),
    };
    writeTree(tmp, files);
    final Map<String, int> expected = <String, int>{
      for (final MapEntry<String, Uint8List> f in files.files.entries)
        f.key: f.value.length,
    };
    for (final String rel in relativeFiles(t.patchDir)) {
      final File src = File('${t.patchDir.path}/$rel');
      final File dest = File('${tmp.path}/$rel');
      dest.parent.createSync(recursive: true);
      src.copySync(dest.path);
      expected[rel] = src.lengthSync();
    }
    final List<String> bad = <String>[
      for (final MapEntry<String, int> f in expected.entries)
        if (!File('${tmp.path}/${f.key}').existsSync() ||
            File('${tmp.path}/${f.key}').lengthSync() != f.value)
          f.key,
    ];
    if (bad.isNotEmpty) {
      throw PatchedPubException(
        'build of $key is incomplete: ${bad.length} file(s) missing or short '
        '(first: ${bad.first}); not putting it into the store',
      );
    }
    File(
      '${tmp.path}/$kEntryManifest',
    ).writeAsStringSync(_manifest(key, expected.length));
    try {
      tmp.renameSync(entry.path);
      env.log(
        'patched_pub: built ${_baseName(entry)} (${relativeFiles(t.patchDir).length} overlay file(s))',
      );
    } on FileSystemException {
      // Another checkout finished the same entry first: same content, use it.
      if (!entryComplete(entry, key)) rethrow;
    }
  } finally {
    owned.release();
  }
  return entry;
}

String _manifest(String key, int files) =>
    '$kStoreFormat\n$key\n$files files\n';

/// True when [entry] was renamed into place by a build that checked itself
/// complete (its manifest names this format and [key]).
bool entryComplete(Directory entry, String key) {
  final File m = File('${entry.path}/$kEntryManifest');
  if (!m.existsSync()) return false;
  final List<String> lines;
  try {
    lines = m.readAsLinesSync();
  } on FileSystemException {
    return false;
  } on FormatException {
    return false;
  }
  return lines.length >= 2 && lines[0] == kStoreFormat && lines[1] == key;
}

/// Moves an entry without a valid manifest out of the way (into `.tmp/`, which
/// gc clears) so it can be rebuilt under the same key.
void _retireIncomplete(PatchedPubEnv env, Directory entry) {
  final Directory aside = Directory(
    '${env.store}/.tmp/${_baseName(entry)}-incomplete-$pid-${DateTime.now().microsecondsSinceEpoch}',
  );
  aside.parent.createSync(recursive: true);
  try {
    entry.renameSync(aside.path);
  } on FileSystemException {
    // Another process retired it first, or it is still open (Windows).
    if (entry.existsSync() && !entryComplete(entry, _baseName(entry))) {
      throw PatchedPubException(
        'store entry ${entry.path} is incomplete and cannot be moved aside',
      );
    }
    return;
  }
  env.log('patched_pub: ${_baseName(entry)} was incomplete; rebuilding it');
  try {
    deleteTree(aside);
  } on FileSystemException {
    // gc removes it later (its owner is gone).
  }
}

/// A temp build directory under `<store>/.tmp/` that gc leaves alone while its
/// process lives: `<name>.owner` next to it is locked for the directory's whole
/// life, and an OS lock goes away with its process. gc removes the directory
/// only once it can take that lock itself (the owner exited or was killed) --
/// never just because it is old, so a slow download can not lose its files
/// under it.
class OwnedTemp {
  OwnedTemp._(this.dir, this._ownerFile, this._owner);

  /// Creates `.tmp/<prefix>-<pid>-<micros>` with its owner lock taken first.
  factory OwnedTemp.create(PatchedPubEnv env, String prefix) {
    final Directory root = Directory('${env.store}/.tmp')
      ..createSync(recursive: true);
    final String name = '$prefix-$pid-${DateTime.now().microsecondsSinceEpoch}';
    final File ownerFile = File('${root.path}/$name$kOwnerSuffix');
    final RandomAccessFile owner = ownerFile.openSync(mode: FileMode.write)
      ..lockSync(FileLock.exclusive);
    final Directory dir = Directory('${root.path}/$name')..createSync();
    return OwnedTemp._(dir, ownerFile, owner);
  }

  final Directory dir;
  final File _ownerFile;
  final RandomAccessFile _owner;

  void release() {
    try {
      if (dir.existsSync()) deleteTree(dir);
    } finally {
      _owner.closeSync();
      try {
        _ownerFile.deleteSync();
      } on FileSystemException {
        // gc removes an unlocked owner file.
      }
    }
  }
}

const String kOwnerSuffix = '.owner';

/// True when nobody holds [ownerFile]'s lock any more (its process is gone).
bool _ownerGone(File ownerFile) {
  final RandomAccessFile f;
  try {
    f = ownerFile.openSync(mode: FileMode.append);
  } on FileSystemException {
    return false;
  }
  try {
    f.lockSync(FileLock.exclusive);
    return true;
  } on FileSystemException {
    return false;
  } finally {
    f.closeSync();
  }
}

/// Writes [tree] under [dir], keeping the executable bit (POSIX) as pub does.
void writeTree(Directory dir, TarTree tree) {
  for (final MapEntry<String, Uint8List> f in tree.files.entries) {
    final File out = File('${dir.path}/${f.key}');
    out.parent.createSync(recursive: true);
    out.writeAsBytesSync(f.value);
  }
  _markExecutable(dir, tree.executables);
}

void _markExecutable(Directory dir, Iterable<String> rels) {
  if (Platform.isWindows) return;
  final List<String> paths = <String>[
    for (final String r in rels) '${dir.path}/$r',
  ];
  for (int i = 0; i < paths.length; i += 200) {
    Process.runSync('chmod', <String>[
      '+x',
      ...paths.sublist(i, (i + 200).clamp(0, paths.length)),
    ]);
  }
}

/// Deletes a tree; git object files are read-only, which Windows refuses to unlink.
void deleteTree(Directory dir) {
  try {
    dir.deleteSync(recursive: true);
  } on FileSystemException {
    if (!Platform.isWindows) rethrow;
    Process.runSync('cmd', <String>['/c', 'rd', '/s', '/q', dir.path]);
    if (dir.existsSync()) rethrow;
  }
}

// ---------------------------------------------------------------------------
// Links.

/// Places every override's store entry ([placeEntry]); reports what changed.
///
/// Serialized per checkout: two runs in the same checkout (two `heavy.dart`
/// commands, a git hook next to a heavy run) would otherwise interleave the
/// remove + create of one link / copy, which is not atomic (neither can be
/// renamed over another), and fail on each other's half-done swap. The OS
/// file lock goes away with the process, so a killed run leaves none behind.
/// Store entries are built under unique temp names; the store's GC lock, held
/// shared here (see [gcStore]), keeps an entry from being collected between
/// being found and being linked.
Future<void> linkAll(PatchedPubEnv env) async {
  final List<PatchTarget> targets = readTargets(env.repoRoot);
  final Directory linkDir = Directory('${env.repoRoot}/$kLinkDir')
    ..createSync(recursive: true);
  final RandomAccessFile lock = File(
    '${env.repoRoot}/$kLinkDir.lock',
  ).openSync(mode: FileMode.append);
  try {
    lock.lockSync(FileLock.blockingExclusive);
    await withStoreShared(env, () async {
      await _linkAllLocked(env, targets, linkDir);
      _registerCheckout(env, targets);
    });
    _writeLinkDirReadme(linkDir);
  } finally {
    lock.closeSync();
  }
}

Future<void> _linkAllLocked(
  PatchedPubEnv env,
  List<PatchTarget> targets,
  Directory linkDir,
) async {
  final Set<String> wanted = <String>{};
  for (final PatchTarget t in targets) {
    wanted.add(t.link);
    final String path = '${linkDir.path}/${t.link}';
    // A complete copy of this key IS the entry ([placeEntry]): it needs
    // nothing from the store, which may have collected the entry since
    // (gcStore counts only links) or be out of reach (offline).
    if (env.copyEntries &&
        !FileSystemEntity.isLinkSync(path) &&
        FileSystemEntity.isDirectorySync(path) &&
        entryComplete(Directory(path), storeKey(t))) {
      continue;
    }
    final Directory entry = await ensureStoreEntry(env, t);
    placeEntry(path, entry.path, env.log, copy: env.copyEntries);
  }
  // Links of packages this checkout no longer patches.
  for (final FileSystemEntity e in linkDir.listSync(followLinks: false)) {
    if (wanted.contains(_baseName(e)) || _baseName(e) == kLinkDirReadme) {
      continue;
    }
    _removeLinkOrDir(e.path);
    env.log('patched_pub: removed stale link $kLinkDir/${_baseName(e)}');
  }
  env.log(
    'patched_pub: ${targets.length} patched package(s) linked from ${env.store}',
  );
}

/// Makes [path] this checkout's view of store entry [target]: a symlink to
/// it, or -- [copy], always on Windows -- a full copy of it.
///
/// Why Windows copies (BUG-5805): a directory link made there without the
/// symlink privilege is a junction, and RedirectionGuard
/// (PROCESS_MITIGATION_REDIRECTION_TRUST_POLICY) makes every process that
/// enforces it refuse junctions a non-admin account made, with errno 448
/// ERROR_UNTRUSTED_MOUNT_POINT. Enforcement is a property of each consumer
/// process (inherited by the processes it starts), not of the junction or of
/// whoever made it: pub, the analyzer, the IDE, CMake each have their own, so
/// nothing this process checks says whether they will go through it. On
/// wight-win (an OpenSSH logon of a standard account) every prepare failed on
/// these junctions (BUG-5745). A copy has no reparse point to refuse.
///
/// An entry is immutable and carries its key in [kEntryManifest], so a copy
/// with that manifest IS the entry: reused as is while the key stays,
/// replaced when it changes. The copy is built under a temp name, manifest
/// last, and renamed into place: it exists only complete. Whatever else is
/// at [path] (a junction an older version made, a copy of another key, a
/// link to another entry) is replaced.
void placeEntry(
  String path,
  String target,
  void Function(String) log, {
  required bool copy,
}) {
  final String key = target.replaceAll(r'\', '/').split('/').last;
  final bool isLink = FileSystemEntity.isLinkSync(path);
  if (copy) {
    if (!isLink &&
        FileSystemEntity.isDirectorySync(path) &&
        entryComplete(Directory(path), key)) {
      return;
    }
  } else if (isLink && _samePath(Link(path).targetSync(), target)) {
    return;
  }
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    // A copy is first made no longer an entry (its manifest goes), then
    // removed: a removal cut short leaves a directory nothing takes for one.
    final File manifest = File('$path/$kEntryManifest');
    if (!isLink && manifest.existsSync()) manifest.deleteSync();
    _removeLinkOrDir(path);
  }
  final String name = '$kLinkDir/${_baseName(Directory(path))}';
  if (copy) {
    _copyEntry(Directory(target), path);
    log('patched_pub: $name = a copy of $target');
    return;
  }
  Link(path).createSync(target);
  log('patched_pub: $name -> $target');
}

/// Copies store entry [entry] to [path] (absent): every file under a temp
/// name next to it, [kEntryManifest] last, then one rename.
void _copyEntry(Directory entry, String path) {
  final Directory tmp = Directory('$path.copy-$pid');
  if (tmp.existsSync()) deleteTree(tmp);
  tmp.createSync(recursive: true);
  final String from = entry.path;
  File? manifest;
  for (final FileSystemEntity e in entry.listSync(recursive: true)) {
    final String rel = e.path.substring(from.length + 1);
    if (e is Directory) {
      Directory('${tmp.path}/$rel').createSync(recursive: true);
    } else if (e is File) {
      if (rel == kEntryManifest) {
        manifest = e;
        continue;
      }
      File('${tmp.path}/$rel').parent.createSync(recursive: true);
      e.copySync('${tmp.path}/$rel');
    }
  }
  if (manifest == null) {
    deleteTree(tmp);
    throw FileSystemException('store entry has no $kEntryManifest', from);
  }
  manifest.copySync('${tmp.path}/$kEntryManifest');
  tmp.renameSync(path);
}

void _removeLinkOrDir(String path) {
  if (FileSystemEntity.isLinkSync(path)) {
    Link(path).deleteSync();
  } else if (FileSystemEntity.isDirectorySync(path)) {
    deleteTree(Directory(path));
  } else {
    File(path).deleteSync();
  }
}

/// Problems with the current links / copies ([placeEntry]), without touching
/// the network or the disk.
List<String> checkLinks(PatchedPubEnv env) {
  final List<String> problems = <String>[];
  for (final PatchTarget t in readTargets(env.repoRoot)) {
    final String path = '${env.repoRoot}/$kLinkDir/${t.link}';
    final String key = storeKey(t);
    final String want = '${env.store}/$key';
    final bool isLink = FileSystemEntity.isLinkSync(path);
    if (env.copyEntries) {
      if (isLink) {
        problems.add(
          '$kLinkDir/${t.link} is a link; this platform uses a copy of $want '
          '(processes under RedirectionGuard refuse a junction, BUG-5805)',
        );
      } else if (!FileSystemEntity.isDirectorySync(path)) {
        problems.add('$kLinkDir/${t.link} is missing (want a copy of $want)');
      } else if (!entryComplete(Directory(path), key)) {
        problems.add(
          '$kLinkDir/${t.link} is not a complete copy of $want '
          '(another patch set, or an interrupted copy)',
        );
      }
      continue;
    }
    if (!isLink) {
      problems.add('$kLinkDir/${t.link} is missing (want $want)');
    } else if (!_samePath(Link(path).targetSync(), want)) {
      problems.add(
        '$kLinkDir/${t.link} -> ${Link(path).targetSync()} is stale (want $want)',
      );
    } else if (!Directory(want).existsSync()) {
      problems.add('store entry $want is gone');
    } else if (!entryComplete(Directory(want), key)) {
      problems.add('store entry $want is incomplete (no $kEntryManifest)');
    }
  }
  return problems;
}

/// Files in the real pub cache that are byte-identical to a patch overlay file:
/// what an older branch's ci/apply-patches.sh (which copied the overlay into the
/// cache) leaves behind. `check` reports them; `sync` / `heal` restore them.
/// Reads only this host's state, so it is a diagnostic for a clean CI runner
/// (`patched_pub.dart check` after pub get), not a unit-test assertion.
List<String> pubCacheResidue(PatchedPubEnv env) {
  final List<String> residue = <String>[];
  for (final PatchTarget t in readTargets(env.repoRoot)) {
    final String cacheDir = switch (t) {
      HostedTarget() =>
        '${env.pubCache}/hosted/${_hostedDirName(env.hostedUrl)}/${t.name}-${t.version}',
      GitTarget() => '${env.pubCache}/git/${_baseName(t.patchDir)}',
    };
    if (!Directory(cacheDir).existsSync()) continue;
    for (final String rel in relativeFiles(t.patchDir)) {
      final File inCache = File('$cacheDir/$rel');
      if (!inCache.existsSync()) continue;
      final File patch = File('${t.patchDir.path}/$rel');
      if (inCache.lengthSync() != patch.lengthSync()) continue;
      if (_bytesEqual(inCache.readAsBytesSync(), patch.readAsBytesSync())) {
        residue.add('$cacheDir/$rel');
      }
    }
  }
  return residue;
}

// ---------------------------------------------------------------------------
// Store housekeeping.
//
// The store only grows otherwise: every patch-set change is a new entry, and a
// killed build leaves its half-written `.tmp/<key>-<pid>-<micros>` behind.
// Entries are collected only when no registered checkout links them any more
// and they have been idle for [kEntryMaxIdle]; a checkout registers itself
// (`refs/<hash of its path>`) on every link and is forgotten once its link
// directory is gone. A collected entry that some unregistered checkout still
// needed is rebuilt by its next `link` (heavy.dart, the git hooks and every
// bootstrap run it), from the archive cache or the network. A checkout that
// holds copies (Windows, [placeEntry]) pins nothing here: `link` takes a
// complete copy of the wanted key as it is and never reads the store for it
// ([_linkAllLocked]), so its entry being collected costs nothing until the
// patch set changes (then a new entry is built anyway).

const String _gcLockName = '.gc.lock';

/// Runs [body] holding the store's GC lock shared: everything that reads store
/// entries or archives (link, heal) does, so [gcStore] (exclusive, non-blocking)
/// never deletes what is being read.
Future<T> withStoreShared<T>(
  PatchedPubEnv env,
  Future<T> Function() body,
) async {
  Directory(env.store).createSync(recursive: true);
  final RandomAccessFile lock = File(
    '${env.store}/$_gcLockName',
  ).openSync(mode: FileMode.append);
  try {
    lock.lockSync(FileLock.blockingShared);
    return await body();
  } finally {
    lock.closeSync();
  }
}

void _writeLinkDirReadme(Directory linkDir) {
  final File readme = File('${linkDir.path}/$kLinkDirReadme');
  const String text =
      '''Patched third-party packages of this checkout (fushi/tool/patched_pub.dart).

Every directory here is a symlink into the machine-wide store of patched copies
(outside the pub cache) on macOS / Linux, and a full copy of a store entry on
Windows (junctions are refused by processes under RedirectionGuard, BUG-5805).
The root pubspec.yaml overrides these packages with
`path: .dart_tool/fushi_patched/<name>`, so pub, `flutter run|test|build` and the
IDE all need them to exist BEFORE the first pub get.

If pub says "could not find package <name> at .dart_tool/fushi_patched/...":
the link / copy is missing or points at a store entry that is gone. Run, at the
repo root:

    bash ci/apply-patches.sh

(or tool/bootstrap.sh / tool/bootstrap.ps1), then resolve again.
''';
  if (readme.existsSync() && readme.readAsStringSync() == text) return;
  readme.writeAsStringSync(text);
}

/// A temp directory WITHOUT an owner file (an incomplete entry moved aside, a
/// v1 build) older than this is removed; one with an owner file goes only when
/// its owner process is gone (see [OwnedTemp]).
const Duration kTmpMaxAge = Duration(hours: 1);

/// Temp builds younger than this are never touched (their owner may not have
/// taken its lock yet).
const Duration kTmpGrace = Duration(minutes: 1);

/// Unreferenced entries / archives idle this long are collected.
const Duration kEntryMaxIdle = Duration(days: 14);

const Set<String> _storeHousekeeping = <String>{
  '.tmp',
  'archives',
  'verified',
  'refs',
  'used',
};

void _registerCheckout(PatchedPubEnv env, List<PatchTarget> targets) {
  final String id = sha256Hex(
    utf8.encode(_norm(env.repoRoot)),
  ).substring(0, 16);
  _writeAtomic(File('${env.store}/refs/$id'), '${env.repoRoot}\n');
  final DateTime now = DateTime.now();
  for (final PatchTarget t in targets) {
    final File used = File('${env.store}/used/${storeKey(t)}');
    // One write a day per entry is enough for a 14-day idle clock.
    if (used.existsSync() &&
        now.difference(used.lastModifiedSync()) < const Duration(days: 1)) {
      continue;
    }
    used.parent.createSync(recursive: true);
    used.writeAsStringSync('${now.toUtc().toIso8601String()}\n');
  }
}

void _writeAtomic(File f, String content) {
  f.parent.createSync(recursive: true);
  final File part = File('${f.path}.$pid.part')..writeAsStringSync(content);
  part.renameSync(f.path);
}

/// Removes stale temp builds, then entries / archives no registered checkout
/// uses. Skips the entry / archive part (the temp cleanup still runs) while
/// another process links: it holds the store's GC lock shared.
void gcStore(PatchedPubEnv env, {DateTime? now}) {
  final DateTime at = now ?? DateTime.now();
  if (!Directory(env.store).existsSync()) return;
  int removed = 0;

  // 1. Temp builds whose process is gone (see [OwnedTemp]): a live build is
  //    never removed, however long its download takes. Directories without an
  //    owner file are no build's (an incomplete entry moved aside, or a build of
  //    the v1 tool): they go once old.
  //    Anything younger than [kTmpGrace] is left alone: a build creates its
  //    owner file, then locks it, then its directory.
  final String tmpRoot = '${env.store}/.tmp';
  DateTime startedAt(FileSystemEntity e, String name) {
    final int? micros = int.tryParse(name.split('-').last);
    return micros != null
        ? DateTime.fromMicrosecondsSinceEpoch(micros)
        : e.statSync().modified;
  }

  for (final Directory d in _listDirs(tmpRoot) ?? <Directory>[]) {
    final DateTime started = startedAt(d, _baseName(d));
    if (at.difference(started) < kTmpGrace) continue;
    final File ownerFile = File('${d.path}$kOwnerSuffix');
    final bool gone = ownerFile.existsSync()
        ? _ownerGone(ownerFile)
        : at.difference(started) > kTmpMaxAge;
    if (gone && _tryDelete(d, env)) removed++;
  }
  // Owner files of builds that are gone and whose directory is gone too.
  for (final File f in _listFiles(tmpRoot)) {
    if (!f.path.endsWith(kOwnerSuffix)) continue;
    final String dir = f.path.substring(0, f.path.length - kOwnerSuffix.length);
    final String name = _baseName(Directory(dir));
    if (at.difference(startedAt(f, name)) < kTmpGrace) continue;
    if (Directory(dir).existsSync() || !_ownerGone(f)) continue;
    try {
      f.deleteSync();
    } on FileSystemException {
      // Taken again in between: leave it.
    }
  }
  for (final File f in _listFiles('${env.store}/archives')) {
    if (f.path.endsWith('.part') &&
        at.difference(f.lastModifiedSync()) > kTmpMaxAge) {
      f.deleteSync();
      removed++;
    }
  }

  final RandomAccessFile lock = File(
    '${env.store}/$_gcLockName',
  ).openSync(mode: FileMode.append);
  try {
    try {
      lock.lockSync(FileLock.exclusive);
    } on FileSystemException {
      env.log('patched_pub: store gc skipped entries (a link is running)');
      return;
    }
    // 2. Entries still linked from a registered checkout.
    final Set<String> live = <String>{};
    for (final File ref in _listFiles('${env.store}/refs')) {
      if (ref.path.endsWith('.part')) continue;
      final String checkout;
      try {
        checkout = utf8.decode(ref.readAsBytesSync()).trim();
      } on FormatException {
        // Not a path (a damaged file): it protects nothing. The checkout it
        // stood for registers again on its next link, and until then its
        // entries still have the idle clock.
        env.log('patched_pub: store gc dropped unreadable ref ${ref.path}');
        ref.deleteSync();
        continue;
      }
      final Directory links = Directory('$checkout/$kLinkDir');
      if (!links.existsSync()) {
        ref.deleteSync();
        continue;
      }
      for (final FileSystemEntity e in links.listSync(followLinks: false)) {
        if (e is! Link) continue;
        final String target = e.targetSync();
        if (_isWithin(env.store, target)) {
          live.add(_baseName(Directory(target)));
        }
      }
    }
    // 3. Unreferenced, idle entries.
    final List<String> kept = <String>[];
    for (final Directory d in _listDirs(env.store) ?? <Directory>[]) {
      final String key = _baseName(d);
      if (key.startsWith('.') || _storeHousekeeping.contains(key)) continue;
      final File used = File('${env.store}/used/$key');
      final DateTime last = used.existsSync()
          ? used.lastModifiedSync()
          : d.statSync().modified;
      if (live.contains(key) || at.difference(last) <= kEntryMaxIdle) {
        kept.add(key);
        continue;
      }
      if (_tryDelete(d, env)) {
        removed++;
        if (used.existsSync()) used.deleteSync();
        env.log('patched_pub: store gc removed $key (no checkout links it)');
      } else {
        kept.add(key);
      }
    }
    // 4. Archives no kept entry is built from, idle as long.
    for (final File f in _listFiles('${env.store}/archives')) {
      final String name = _baseName(f);
      if (!name.endsWith('.tar.gz')) continue;
      final String id = name.substring(0, name.length - '.tar.gz'.length);
      if (kept.any((String k) => k.startsWith('$id-'))) continue;
      if (at.difference(f.lastModifiedSync()) > kEntryMaxIdle) {
        f.deleteSync();
        removed++;
      }
    }
  } finally {
    lock.closeSync();
  }
  if (removed > 0) env.log('patched_pub: store gc removed $removed item(s)');
}

bool _tryDelete(Directory d, PatchedPubEnv env) {
  try {
    deleteTree(d);
    return true;
  } on FileSystemException catch (e) {
    // Still open somewhere (Windows): try again on the next sync.
    env.log('patched_pub: store gc could not remove ${d.path}: ${e.message}');
    return false;
  }
}

List<File> _listFiles(String dir) {
  if (!Directory(dir).existsSync()) return <File>[];
  return Directory(dir).listSync(followLinks: false).whereType<File>().toList();
}

// ---------------------------------------------------------------------------
// Upstream sources.

HttpClient _httpClient() =>
    HttpClient()..findProxy = HttpClient.findProxyFromEnvironment;

Future<Uint8List> _httpGet(
  String url, {
  required Duration stall,
  Map<String, String> headers = const <String, String>{},
}) async {
  final HttpClient client = _httpClient()..connectionTimeout = stall;
  try {
    final HttpClientRequest req = await client
        .getUrl(Uri.parse(url))
        .timeout(stall);
    headers.forEach(req.headers.set);
    final HttpClientResponse res = await req.close().timeout(stall);
    final BytesBuilder b = BytesBuilder(copy: false);
    // No bytes for [stall] = a hung transfer: fail instead of holding the
    // temp build and the store lock forever.
    await for (final List<int> chunk in res.timeout(stall)) {
      b.add(chunk);
    }
    if (res.statusCode != 200) {
      throw PatchedPubException('GET $url: HTTP ${res.statusCode}');
    }
    return b.takeBytes();
  } on SocketException catch (e) {
    throw PatchedPubException(
      'GET $url: $e (set HTTPS_PROXY if pub.dev is not reachable directly)',
    );
  } on TimeoutException {
    throw PatchedPubException(
      'GET $url: no progress for ${stall.inSeconds} s; giving up '
      '(set HTTPS_PROXY if pub.dev is not reachable directly)',
    );
  } finally {
    client.close(force: true);
  }
}

/// The pristine archive of [name] [version], kept under `<store>/archives/`.
/// Verified against [expectSha256] (ci/patches/hosted.sha256 or the lock's
/// pin) when known, else against the hosted server's `archive_sha256`.
Future<Uint8List> hostedArchive(
  PatchedPubEnv env,
  String name,
  String version, {
  String? expectSha256,
}) async {
  final File cached = File('${env.store}/archives/$name-$version.tar.gz');
  if (cached.existsSync()) {
    final Uint8List bytes = cached.readAsBytesSync();
    if (expectSha256 == null || sha256Hex(bytes) == expectSha256) return bytes;
    cached.deleteSync();
  }
  final Map<String, Object?> info =
      jsonDecode(
            utf8.decode(
              await _httpGet(
                stall: env.httpStall,
                '${env.hostedUrl}/api/packages/$name/versions/${Uri.encodeComponent(version)}',
                headers: <String, String>{
                  'accept': 'application/vnd.pub.v2+json',
                },
              ),
            ),
          )
          as Map<String, Object?>;
  final String? archiveUrl = info['archive_url'] as String?;
  final String? want =
      expectSha256 ?? (info['archive_sha256'] as String?)?.toLowerCase();
  if (archiveUrl == null || want == null) {
    throw PatchedPubException(
      '${env.hostedUrl} gave no archive_url / archive_sha256 for $name $version',
    );
  }
  final Uint8List bytes = await _httpGet(archiveUrl, stall: env.httpStall);
  final String got = sha256Hex(bytes);
  if (got != want) {
    throw PatchedPubException(
      '$name $version: archive sha256 $got, expected $want '
      '(${expectSha256 != null ? 'pinned' : 'from ${env.hostedUrl}'})',
    );
  }
  cached.parent.createSync(recursive: true);
  final File part = File('${cached.path}.$pid.part')..writeAsBytesSync(bytes);
  try {
    part.renameSync(cached.path);
  } on FileSystemException {
    if (!cached.existsSync()) rethrow;
    part.deleteSync();
  }
  return bytes;
}

/// The tree of a git target at its pinned commit: from pub's own bare clone
/// when it has the commit, else a shallow fetch of just that commit.
Future<TarTree> gitTree(PatchedPubEnv env, GitTarget t) async {
  for (final Directory bare in _dirsWithPrefix(
    '${env.pubCache}/git/cache',
    '${t.link}-',
  )) {
    final ProcessResult r = Process.runSync('git', <String>[
      '--git-dir=${bare.path}',
      'archive',
      '--format=tar',
      t.sha,
    ], stdoutEncoding: null);
    if (r.exitCode == 0) {
      return readTar(Uint8List.fromList(r.stdout as List<int>));
    }
  }
  final OwnedTemp owned = OwnedTemp.create(env, '${t.keyPrefix}-git');
  final Directory tmp = owned.dir;
  try {
    void git(List<String> args) {
      final ProcessResult r = Process.runSync('git', <String>[
        '--git-dir=${tmp.path}',
        ...args,
      ]);
      if (r.exitCode != 0) {
        throw PatchedPubException('git ${args.join(' ')}: ${r.stderr}'.trim());
      }
    }

    git(<String>['init', '-q', '--bare']);
    // A stalled transfer aborts instead of hanging (same budget as downloads).
    git(<String>[
      '-c',
      'http.lowSpeedLimit=1',
      '-c',
      'http.lowSpeedTime=${env.httpStall.inSeconds}',
      'fetch',
      '-q',
      '--depth',
      '1',
      t.url,
      t.sha,
    ]);
    final ProcessResult r = Process.runSync('git', <String>[
      '--git-dir=${tmp.path}',
      'archive',
      '--format=tar',
      t.sha,
    ], stdoutEncoding: null);
    if (r.exitCode != 0) {
      throw PatchedPubException('git archive ${t.sha}: ${r.stderr}');
    }
    return readTar(Uint8List.fromList(r.stdout as List<int>));
  } finally {
    owned.release();
  }
}

// ---------------------------------------------------------------------------
// Healing the pub cache.

/// A hosted package directory in the pub cache.
class CachedHosted {
  CachedHosted(this.name, this.version, this.dir, this.sha256);
  final String name;
  final String version;
  final String dir;

  /// Archive hash pinned by a lock or ci/patches/hosted.sha256, if any.
  final String? sha256;
  String get id => '$name-$version';
}

/// Hosted pub.dev packages of every tracked pubspec.lock, plus the upstream
/// versions of every hosted patch dir (packages an older branch may have patched).
List<CachedHosted> healCandidates(PatchedPubEnv env) {
  final String hostDir = _hostedDirName(env.hostedUrl);
  final Map<String, CachedHosted> byId = <String, CachedHosted>{};
  final Map<String, String> pins = readPins(env.repoRoot);
  void add(String name, String version, String? sha) {
    final String dir = '${env.pubCache}/hosted/$hostDir/$name-$version';
    if (!Directory(dir).existsSync()) return;
    final String? known = sha ?? byId['$name-$version']?.sha256;
    byId['$name-$version'] = CachedHosted(name, version, dir, known);
  }

  for (final File lock in _lockFiles(env.repoRoot)) {
    for (final HostedLockEntry e in hostedLockEntries(
      lock.readAsStringSync(),
    )) {
      add(e.name, e.version, e.sha256);
    }
  }
  for (final Directory d
      in _listDirs('${env.repoRoot}/ci/patches/hosted') ?? <Directory>[]) {
    final String n = _baseName(d);
    final int dash = n.indexOf('-');
    if (dash > 0) add(n.substring(0, dash), n.substring(dash + 1), pins[n]);
  }
  return byId.values.toList()
    ..sort((CachedHosted a, CachedHosted b) => a.id.compareTo(b.id));
}

/// `pub.dev` for https://pub.dev; other hosts as pub names their cache dir.
String _hostedDirName(String url) {
  final Uri u = Uri.parse(url);
  final String host = u.hasPort ? '${u.host}%58${u.port}' : u.host;
  final String path = u.path.replaceAll(RegExp(r'/+$'), '');
  return path.isEmpty ? host : '$host${path.replaceAll('/', '%47')}';
}

List<File> _lockFiles(String repoRoot) {
  final List<File> out = <File>[File('$repoRoot/pubspec.lock')];
  // Packages outside the workspace keep their own lock (tool/pub_get_standalone.sh).
  final File standalone = File('$repoRoot/tool/pub_get_standalone.sh');
  if (standalone.existsSync()) {
    final RegExpMatch? m = RegExp(
      r'standalone_packages=\(([^)]*)\)',
    ).firstMatch(standalone.readAsStringSync());
    for (final String p in (m?.group(1) ?? '').split(RegExp(r'\s+'))) {
      if (p.isEmpty || p.startsWith('#')) continue;
      out.add(File('$repoRoot/$p/pubspec.lock'));
    }
  }
  return out.where((File f) => f.existsSync()).toList();
}

/// A `source: hosted` entry of a pubspec.lock.
typedef HostedLockEntry = ({String name, String version, String? sha256});

/// Every `source: hosted` entry of a pubspec.lock.
List<HostedLockEntry> hostedLockEntries(String lock) {
  final List<HostedLockEntry> out = <HostedLockEntry>[];
  String? name;
  String? version;
  String? source;
  String? sha;
  void flush() {
    if (name != null && source == 'hosted' && version != null) {
      out.add((name: name, version: version, sha256: sha));
    }
  }

  for (final String raw in const LineSplitter().convert(lock)) {
    final RegExpMatch? pkg = RegExp(r'^  ([A-Za-z0-9_]+):\s*$').firstMatch(raw);
    if (pkg != null) {
      flush();
      name = pkg.group(1);
      version = null;
      source = null;
      sha = null;
      continue;
    }
    if (!raw.startsWith('    ')) {
      if (raw.isNotEmpty && !raw.startsWith(' ')) {
        flush();
        name = null;
      }
      continue;
    }
    final RegExpMatch? v = RegExp(r'^    version: "([^"]+)"').firstMatch(raw);
    if (v != null) version = v.group(1);
    final RegExpMatch? s = RegExp(r'^    source: (\S+)').firstMatch(raw);
    if (s != null) source = s.group(1);
    final RegExpMatch? h = RegExp(
      r'^      sha256: "?([0-9a-f]{64})"?',
    ).firstMatch(raw);
    if (h != null) sha = h.group(1);
  }
  flush();
  return out;
}

/// Directory names a build may create inside a package (Gradle, CMake, tools).
bool _ignoredDir(String name) => name.startsWith('.') || name == 'build';

/// What a scan of one package directory found.
class DirScan {
  DirScan(this.dir, this.fingerprint, this.touchedAfterExtract);
  final String dir;

  /// File count, total size and newest mtime: changes whenever a file does.
  final String fingerprint;

  /// Some file was written well after the burst in which pub extracted the package.
  final bool touchedAfterExtract;
}

/// Gap between two consecutive file mtimes that pub's one-burst extraction never leaves.
const int kExtractGapMs = 3000;

DirScan scanDir(String dir) {
  final List<int> mtimes = <int>[];
  int size = 0;
  void walk(Directory d) {
    for (final FileSystemEntity e in d.listSync(followLinks: false)) {
      if (e is Directory) {
        if (!_ignoredDir(_baseName(e))) walk(e);
      } else if (e is File) {
        final FileStat st = e.statSync();
        mtimes.add(st.modified.millisecondsSinceEpoch);
        size += st.size;
      }
    }
  }

  walk(Directory(dir));
  mtimes.sort();
  bool gap = false;
  for (int i = 1; i < mtimes.length; i++) {
    if (mtimes[i] - mtimes[i - 1] > kExtractGapMs) {
      gap = true;
      break;
    }
  }
  return DirScan(
    dir,
    '${mtimes.length}:$size:${mtimes.isEmpty ? 0 : mtimes.last}',
    gap,
  );
}

/// Restores polluted hosted packages and dirty git checkouts in the pub cache.
Future<void> healPubCache(PatchedPubEnv env) =>
    withStoreShared(env, () => _healPubCache(env));

Future<void> _healPubCache(PatchedPubEnv env) async {
  final List<CachedHosted> candidates = healCandidates(env);
  final Map<String, CachedHosted> byDir = <String, CachedHosted>{
    for (final CachedHosted c in candidates) c.dir: c,
  };
  final List<DirScan> scans = await _scanAll(byDir.keys.toList());
  int verified = 0;
  int restored = 0;
  for (final DirScan s in scans) {
    if (!s.touchedAfterExtract) continue;
    final CachedHosted c = byDir[s.dir]!;
    final File stamp = File(
      '${env.store}/verified/${_hostedDirName(env.hostedUrl)}/${c.id}',
    );
    if (stamp.existsSync() && stamp.readAsStringSync() == s.fingerprint) {
      continue;
    }
    verified++;
    final TarTree pristine = readTarGz(
      await hostedArchive(env, c.name, c.version, expectSha256: c.sha256),
    );
    final (int rewritten, int removed) = restoreTree(
      Directory(c.dir),
      pristine.files,
    );
    if (rewritten + removed > 0) {
      restored++;
      env.log(
        'patched_pub: restored pub cache ${c.id} to its pub.dev archive '
        '($rewritten file(s) rewritten, $removed extra file(s) removed)',
      );
    }
    stamp.parent.createSync(recursive: true);
    stamp.writeAsStringSync(scanDir(c.dir).fingerprint);
  }
  restored += _healGitCheckouts(env);
  env.log(
    'patched_pub: pub cache checked (${scans.length} hosted package(s), $verified compared '
    'with their archive, $restored restored)',
  );
}

Future<List<DirScan>> _scanAll(List<String> dirs) async {
  if (dirs.isEmpty) return <DirScan>[];
  final int n = Platform.numberOfProcessors.clamp(1, 8);
  final List<List<String>> chunks = <List<String>>[
    for (int i = 0; i < n; i++)
      <String>[for (int j = i; j < dirs.length; j += n) dirs[j]],
  ];
  final List<List<DirScan>> parts = await Future.wait(<Future<List<DirScan>>>[
    for (final List<String> c in chunks)
      if (c.isNotEmpty)
        Isolate.run(() => <DirScan>[for (final String d in c) scanDir(d)]),
  ]);
  return parts.expand((List<DirScan> p) => p).toList();
}

/// Puts every file of [pristine] back into [dir] and removes extra files an
/// overlay left next to upstream files; returns (files rewritten or added,
/// extra files removed).
///
/// An extra file is removed only when its directory holds upstream files: an
/// overlay patches or adds sources inside the package's own tree, while what a
/// build writes into a package goes into directories the archive does not
/// have (flutter_webrtc's CMake downloads libwebrtc into third_party/libwebrtc/,
/// Gradle and CMake create .gradle/, .cxx/, build/) and stays.
(int, int) restoreTree(Directory dir, Map<String, Uint8List> pristine) {
  int rewritten = 0;
  int removed = 0;
  final String root = dir.absolute.path;
  final Set<String> upstreamDirs = <String>{
    for (final String rel in pristine.keys)
      rel.contains('/') ? rel.substring(0, rel.lastIndexOf('/')) : '',
  };
  void walk(Directory d) {
    for (final FileSystemEntity e in d.listSync(followLinks: false)) {
      if (e is Directory) {
        if (!_ignoredDir(_baseName(e))) walk(e);
        continue;
      }
      if (e is! File) continue;
      final String rel = e.absolute.path
          .substring(root.length + 1)
          .replaceAll(r'\', '/');
      final String parent = rel.contains('/')
          ? rel.substring(0, rel.lastIndexOf('/'))
          : '';
      if (!pristine.containsKey(rel) && upstreamDirs.contains(parent)) {
        e.deleteSync();
        removed++;
      }
    }
  }

  walk(dir);
  for (final MapEntry<String, Uint8List> f in pristine.entries) {
    final File file = File('$root/${f.key}');
    if (file.existsSync() && _bytesEqual(file.readAsBytesSync(), f.value)) {
      continue;
    }
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(f.value);
    rewritten++;
  }
  return (rewritten, removed);
}

/// Git dependencies pub checked out (`<cache>/git/<repo>-<sha>`) are real
/// clones: a dirty one is put back with git itself.
int _healGitCheckouts(PatchedPubEnv env) {
  final Set<String> dirs = <String>{};
  for (final Directory d
      in _listDirs('${env.repoRoot}/ci/patches/git') ?? <Directory>[]) {
    dirs.add('${env.pubCache}/git/${_baseName(d)}');
  }
  final String lock = File('${env.repoRoot}/pubspec.lock').existsSync()
      ? File('${env.repoRoot}/pubspec.lock').readAsStringSync()
      : '';
  for (final RegExpMatch m in RegExp(
    r'resolved-ref: "([0-9a-f]{40})"\s*\n\s*url: "([^"]+)"',
  ).allMatches(lock)) {
    final String repo = m
        .group(2)!
        .split('/')
        .last
        .replaceAll(RegExp(r'\.git$'), '');
    dirs.add('${env.pubCache}/git/$repo-${m.group(1)}');
  }
  int restored = 0;
  for (final String dir in dirs.toList()..sort()) {
    if (!Directory('$dir/.git').existsSync() &&
        !File('$dir/.git').existsSync()) {
      continue;
    }
    final ProcessResult st = Process.runSync('git', <String>[
      '-C',
      dir,
      '-c',
      'safe.directory=*',
      'status',
      '--porcelain',
      '--untracked-files=all',
    ]);
    if (st.exitCode != 0 || (st.stdout as String).trim().isEmpty) continue;
    Process.runSync('git', <String>[
      '-C',
      dir,
      '-c',
      'safe.directory=*',
      'checkout',
      '--',
      '.',
    ]);
    Process.runSync('git', <String>[
      '-C',
      dir,
      '-c',
      'safe.directory=*',
      'clean',
      '-fdq',
    ]);
    restored++;
    env.log(
      'patched_pub: restored pub cache git checkout ${_baseName(Directory(dir))}',
    );
  }
  return restored;
}

// ---------------------------------------------------------------------------
// tar (ustar + pax + GNU long names), as pub.dev and `git archive` write it.

/// Regular files of a tar stream.
class TarTree {
  TarTree(this.files, this.executables);

  /// Relative path (forward slashes) -> bytes.
  final Map<String, Uint8List> files;

  /// Paths whose mode has an executable bit.
  final Set<String> executables;
}

TarTree readTarGz(Uint8List gz) => readTar(Uint8List.fromList(gzip.decode(gz)));

/// Regular files of a tar stream. Directories, links and global headers are
/// skipped; `..` paths are rejected.
TarTree readTar(Uint8List data) {
  final Map<String, Uint8List> out = <String, Uint8List>{};
  final Set<String> executables = <String>{};
  int off = 0;
  String? longName;
  while (off + 512 <= data.length) {
    final Uint8List h = Uint8List.sublistView(data, off, off + 512);
    if (h.every((int b) => b == 0)) break;
    final int size = _tarNumber(h, 124, 12);
    final int type = h[156];
    String name = _cString(h, 0, 100);
    if (_cString(h, 257, 5) == 'ustar') {
      final String prefix = _cString(h, 345, 155);
      if (prefix.isNotEmpty) name = '$prefix/$name';
    }
    final int start = off + 512;
    final Uint8List body = Uint8List.sublistView(data, start, start + size);
    off = start + ((size + 511) ~/ 512) * 512;
    switch (type) {
      case 0x78: // 'x' pax header for the next entry
        final String? path = _paxPath(body);
        if (path != null) longName = path;
        continue;
      case 0x4c: // 'L' GNU long name
        longName = utf8.decode(body).replaceAll('\x00', '');
        continue;
      case 0x67: // 'g' pax global header (git archive's commit id)
        continue;
    }
    if (longName != null) {
      name = longName;
      longName = null;
    }
    // regular files only
    if (type != 0x30 && type != 0 && type != 0x37) continue;
    final List<String> parts = name
        .replaceAll(r'\', '/')
        .split('/')
        .where((String p) => p.isNotEmpty && p != '.')
        .toList();
    if (parts.isEmpty) continue;
    if (parts.contains('..')) {
      throw PatchedPubException('tar entry escapes its root: $name');
    }
    final String rel = parts.join('/');
    out[rel] = Uint8List.fromList(body);
    if (_tarNumber(h, 100, 8) & 0x49 != 0) executables.add(rel);
  }
  return TarTree(out, executables);
}

String _cString(Uint8List h, int start, int len) {
  int end = start;
  while (end < start + len && h[end] != 0) {
    end++;
  }
  return utf8.decode(h.sublist(start, end), allowMalformed: true);
}

int _tarNumber(Uint8List h, int start, int len) {
  if (h[start] & 0x80 != 0) {
    int v = 0;
    for (int i = start + 1; i < start + len; i++) {
      v = (v << 8) | h[i];
    }
    return v;
  }
  final String s = _cString(h, start, len).trim();
  return s.isEmpty ? 0 : int.parse(s, radix: 8);
}

String? _paxPath(Uint8List body) {
  int i = 0;
  while (i < body.length) {
    int sp = i;
    while (sp < body.length && body[sp] != 0x20) {
      sp++;
    }
    if (sp >= body.length) break;
    final int len = int.parse(ascii.decode(body.sublist(i, sp)));
    final String record = utf8.decode(body.sublist(sp + 1, i + len - 1));
    if (record.startsWith('path=')) return record.substring(5);
    i += len;
  }
  return null;
}

// ---------------------------------------------------------------------------
// SHA-256 (FIPS 180-4); dart:* has none and this runs before pub get.

const List<int> _k = <int>[
  0x428a2f98,
  0x71374491,
  0xb5c0fbcf,
  0xe9b5dba5,
  0x3956c25b,
  0x59f111f1,
  0x923f82a4,
  0xab1c5ed5, //
  0xd807aa98,
  0x12835b01,
  0x243185be,
  0x550c7dc3,
  0x72be5d74,
  0x80deb1fe,
  0x9bdc06a7,
  0xc19bf174, //
  0xe49b69c1,
  0xefbe4786,
  0x0fc19dc6,
  0x240ca1cc,
  0x2de92c6f,
  0x4a7484aa,
  0x5cb0a9dc,
  0x76f988da, //
  0x983e5152,
  0xa831c66d,
  0xb00327c8,
  0xbf597fc7,
  0xc6e00bf3,
  0xd5a79147,
  0x06ca6351,
  0x14292967, //
  0x27b70a85,
  0x2e1b2138,
  0x4d2c6dfc,
  0x53380d13,
  0x650a7354,
  0x766a0abb,
  0x81c2c92e,
  0x92722c85, //
  0xa2bfe8a1,
  0xa81a664b,
  0xc24b8b70,
  0xc76c51a3,
  0xd192e819,
  0xd6990624,
  0xf40e3585,
  0x106aa070, //
  0x19a4c116,
  0x1e376c08,
  0x2748774c,
  0x34b0bcb5,
  0x391c0cb3,
  0x4ed8aa4a,
  0x5b9cca4f,
  0x682e6ff3, //
  0x748f82ee,
  0x78a5636f,
  0x84c87814,
  0x8cc70208,
  0x90befffa,
  0xa4506ceb,
  0xbef9a3f7,
  0xc67178f2, //
];

String sha256Hex(List<int> message) {
  final List<int> h = <int>[
    0x6a09e667,
    0xbb67ae85,
    0x3c6ef372,
    0xa54ff53a,
    0x510e527f,
    0x9b05688c,
    0x1f83d9ab,
    0x5be0cd19, //
  ];
  final int bitLen = message.length * 8;
  final int padded = ((message.length + 9 + 63) ~/ 64) * 64;
  final Uint8List m = Uint8List(padded)
    ..setRange(0, message.length, message)
    ..[message.length] = 0x80;
  final ByteData bd = ByteData.sublistView(m);
  bd.setUint32(padded - 8, (bitLen ~/ 0x100000000) & 0xffffffff);
  bd.setUint32(padded - 4, bitLen & 0xffffffff);
  final Uint32List w = Uint32List(64);
  int rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & 0xffffffff;
  for (int chunk = 0; chunk < padded; chunk += 64) {
    for (int i = 0; i < 16; i++) {
      w[i] = bd.getUint32(chunk + i * 4);
    }
    for (int i = 16; i < 64; i++) {
      final int s0 =
          rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      final int s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }
    int a = h[0],
        b = h[1],
        c = h[2],
        d = h[3],
        e = h[4],
        f = h[5],
        g = h[6],
        hh = h[7];
    for (int i = 0; i < 64; i++) {
      final int s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      final int ch = (e & f) ^ ((~e & 0xffffffff) & g);
      final int t1 = (hh + s1 + ch + _k[i] + w[i]) & 0xffffffff;
      final int s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      final int maj = (a & b) ^ (a & c) ^ (b & c);
      final int t2 = (s0 + maj) & 0xffffffff;
      hh = g;
      g = f;
      f = e;
      e = (d + t1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & 0xffffffff;
    }
    h[0] = (h[0] + a) & 0xffffffff;
    h[1] = (h[1] + b) & 0xffffffff;
    h[2] = (h[2] + c) & 0xffffffff;
    h[3] = (h[3] + d) & 0xffffffff;
    h[4] = (h[4] + e) & 0xffffffff;
    h[5] = (h[5] + f) & 0xffffffff;
    h[6] = (h[6] + g) & 0xffffffff;
    h[7] = (h[7] + hh) & 0xffffffff;
  }
  return h.map((int x) => x.toRadixString(16).padLeft(8, '0')).join();
}

// ---------------------------------------------------------------------------
// Small path helpers.

String _baseName(FileSystemEntity e) => e.path
    .replaceAll(r'\', '/')
    .split('/')
    .where((String s) => s.isNotEmpty)
    .last;

String _norm(String p) {
  String s = p.replaceAll(r'\', '/');
  if (s.startsWith('//?/')) s = s.substring(4);
  while (s.length > 1 && s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return Platform.isWindows ? s.toLowerCase() : s;
}

bool _samePath(String a, String b) => _norm(a) == _norm(b);

bool _isWithin(String parent, String child) =>
    _norm(child).startsWith('${_norm(parent)}/');

String _trimSlash(String s) =>
    s.endsWith('/') ? s.substring(0, s.length - 1) : s;

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
