// tests-for-changes: ci/patches/flutter-sdk/**
// tests-for-changes: ci/patches/flutter-engine/**
// The Flutter SDK each checkout builds with: a content-addressed entry of a
// machine-wide store, never the installed SDK itself.
//
//   dart fushi/tool/flutter_sdk_store.dart ensure [--repo=<root>] [--base=<sdk>]
//       build / reuse this checkout's entry, record it, gc the store; prints
//       the entry's root (ci/apply-patches.sh runs it before every pub get;
//       tool/heavy.dart runs it in-process before every local command)
//   dart fushi/tool/flutter_sdk_store.dart root [--repo=<root>]
//       prints the recorded entry; exit 1 when it is missing / stale
//   dart fushi/tool/flutter_sdk_store.dart check [--repo=<root>]
//       diagnostic: exit 1 when the record is missing / stale
//   dart fushi/tool/flutter_sdk_store.dart gc
//   dart fushi/tool/flutter_sdk_store.dart android-engine --module=<abi>_<mode>
//        [--repo=<root>] [--out=<maven repository>]
//       puts one patched Android engine jar into a local Maven repository
//       ([installAndroidEngineModule]); Gradle runs it
//
// Why (decision board design-flutter-sdk-per-patchset, after #4696): the old
// ci/apply-flutter-sdk-patches.sh patched the one Flutter SDK every checkout
// on the machine shares (both dist slots included), and tool/engine_overlay.ps1
// copied the patched Windows engine over its bin/cache. Branches with
// different patch sets took turns rewriting it, so a test compiling in one
// checkout read framework sources another checkout was rewriting, and every
// checkout compiled into whichever engine was overlaid last. Locks and stamps
// only made that rarer.
//
// How: an entry is `<store>/<version>-<hash>`, where <hash> covers the
// installed ("base") SDK's revision, the flutter-sdk patch set and -- on
// Windows, where it applies -- the engine overlay's artifacts.json. It is
//   * a `git worktree` of the base SDK at its HEAD (framework sources, a few
//     MB; a copy of the tracked tree when the base is not a git checkout),
//     with the patch set applied to it ([applySdkPatchSet]);
//   * a bin/cache whose large immutable parts (dart-sdk, artifacts, pkg) are
//     hard links into a per-base snapshot in the store ([ensureCacheSeed]) and
//     whose mutable stamps are copies, so nothing an entry's flutter writes
//     reaches the base SDK or another entry;
//   * on Windows, the patched engine (ci/patches/flutter-engine/<version>/
//     artifacts.json, downloaded and verified once into `<store>/engines/`)
//     in place of the stock flutter_windows.dll.
// The patched Android engine (ci/patches/flutter-engine/<version>/android/) is
// not part of an entry: Gradle resolves libflutter.so as a Maven artifact, not
// from bin/cache, and nine modules (~700 MB) are not worth a download in every
// checkout that never builds an APK. It shares this store's verified, locked
// downloads (`<store>/engines/<sha>`); fushi/android/gradle/
// flutter_engine_patched.gradle asks for the one module a build resolves.
// An entry is built under a per-key lock and marked complete by [kEntryManifest],
// written last; an entry is never modified afterwards. A different patch set
// is a different entry; the old one stays for the checkouts still using it.
// The base SDK is never written (its git directory only gains the worktree's
// administrative files).
//
// A checkout records its entry in [kRecordFile] (one line: the entry's root)
// -- a plain file, not a link: Windows' RedirectionGuard refuses junctions a
// standard account made (BUG-5805). Every tool that runs flutter / dart for
// the checkout reads it: test_flow/flutter_sdk_executables.dart,
// tool/flutter_sdk_env.{sh,ps1} (bootstrap, dist workers, itest runner, server
// bundles) and, through `pub get`, package_config.json's flutterRoot (git
// hooks, IDE). CI exports it as FLUTTER_ROOT / PATH ($GITHUB_ENV / $GITHUB_PATH).
//
// Housekeeping is patched_pub.dart's: a checkout registers itself in
// `refs/`; entries no registered checkout records and idle for
// [kEntryMaxIdle] are removed (a git worktree is pruned from its base), and
// so are the cache snapshots and engines no remaining entry uses.
//
// Only dart:* imports (plus patched_pub.dart, itself dart:* only): this runs
// before pub get, on whatever dart is at hand.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'patched_pub.dart' show deleteTree;
import 'test_flow/flutter_sdk_paths.dart';
import 'test_flow/said_lock.dart';
import 'test_flow/self_program.dart' show selfDart;
import 'test_flow/sha256_hex.dart';

export 'test_flow/flutter_sdk_paths.dart' show kEntryManifest, kRecordFile;

/// Bumped when an entry's layout changes, so old entries are not reused.
const String kStoreFormat = 'fushi-flutter-sdk v1';

/// Unreferenced entries / snapshots / engines idle this long are collected.
const Duration kEntryMaxIdle = Duration(days: 14);

/// Engine files the overlay replaces in each Windows cache directory; every
/// one is required (flutter_tools copies the pdb on every Windows build).
const List<String> kOverlayFiles = <String>[
  'flutter_windows.dll',
  'flutter_windows.dll.lib',
  'flutter_windows.dll.exp',
  'flutter_windows.dll.pdb',
  'flutter_windows.h',
  'flutter_texture_registrar.h',
];

/// The Windows engine cache directories the overlay replaces files in.
const List<String> kOverlayModes = <String>[
  'windows-x64',
  'windows-x64-profile',
  'windows-x64-release',
];

/// Sub-directories of bin/cache that are shared as hard links: Flutter only
/// ever replaces them wholesale (delete + extract), never edits a file in
/// place. Everything else at the top of bin/cache (stamps, the tool snapshot,
/// flutter.version.json) is copied: the launcher rewrites those in place.
const List<String> kSharedCacheDirs = <String>['dart-sdk', 'artifacts', 'pkg'];

Future<void> main(List<String> args) async {
  final String command = args.isEmpty ? 'ensure' : args.first;
  final String repo = _argValue(args, '--repo') ?? _repoRootFromScript();
  final FlutterSdkStoreEnv env = FlutterSdkStoreEnv.fromEnvironment(repo);
  try {
    switch (command) {
      case 'ensure':
        final String entry = await ensureCheckoutSdk(
          env,
          base: _argValue(args, '--base'),
        );
        exportToGithub(env, entry);
        gcStore(env);
        stdout.writeln(entry);
      case 'root':
      case 'check':
        final String? problem = checkRecord(env);
        if (problem != null) {
          stderr.writeln('flutter_sdk_store: $problem');
          stderr.writeln(
            'flutter_sdk_store: run `bash ci/apply-patches.sh` '
            '(or tool/bootstrap.ps1 / tool/bootstrap.sh)',
          );
          exitCode = 1;
        } else if (command == 'root') {
          stdout.writeln(readRecord(env.repoRoot));
        } else {
          stdout.writeln(
            'flutter_sdk_store: ${readRecord(env.repoRoot)} is current',
          );
        }
      case 'gc':
        gcStore(env);
      case 'android-engine':
        final String? module = _argValue(args, '--module');
        if (module == null) {
          throw FlutterSdkStoreException('android-engine needs --module=');
        }
        stdout.writeln(
          await installAndroidEngineModule(
            env,
            module,
            out:
                _argValue(args, '--out') ??
                '${env.repoRoot}/$kAndroidEngineRepo',
          ),
        );
      default:
        stderr.writeln(
          'usage: dart fushi/tool/flutter_sdk_store.dart '
          'ensure|root|check|gc|android-engine [--repo=<root>] '
          '[--base=<sdk root>] [--module=<abi>_<mode>] [--out=<dir>]',
        );
        exitCode = 64;
    }
  } on FlutterSdkStoreException catch (e) {
    stderr.writeln('flutter_sdk_store: error: ${e.message}');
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
  // fushi/tool/flutter_sdk_store.dart -> repo root.
  final String script = File.fromUri(Platform.script).absolute.path;
  return File(script).parent.parent.parent.path;
}

class FlutterSdkStoreException implements Exception {
  FlutterSdkStoreException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Where things live and how the host behaves; tests build one over temp
/// directories (and force [overlayHost] to cover the Windows-only overlay).
class FlutterSdkStoreEnv {
  FlutterSdkStoreEnv({
    required this.repoRoot,
    required this.store,
    required this.environment,
    bool? isWindows,
    bool? overlayHost,
    this.log = _stderrLog,
    this.fetchEngine,
    this.precacheWindows,
    this.compileTool,
  }) : isWindows = isWindows ?? Platform.isWindows,
       overlayHost = overlayHost ?? (isWindows ?? Platform.isWindows);

  factory FlutterSdkStoreEnv.fromEnvironment(String repoRoot) {
    final Map<String, String> e = Platform.environment;
    return FlutterSdkStoreEnv(
      repoRoot: _absolute(repoRoot),
      store: defaultSdkStore(e),
      environment: e,
    );
  }

  final String repoRoot;
  final String store;
  final Map<String, String> environment;
  final bool isWindows;

  /// Whether the engine overlay applies (the Windows engine is the one it
  /// replaces): true on Windows.
  final bool overlayHost;
  final void Function(String) log;

  /// Downloads the published engine archive to a file (tests replace it).
  final Future<void> Function(Uri url, File to)? fetchEngine;

  /// Runs `flutter precache --windows` in an entry under construction (tests
  /// replace it).
  final Future<void> Function(String entry)? precacheWindows;

  /// Compiles the flutter tool's snapshot of an entry under construction
  /// (tests replace it; [_compileTool]).
  final Future<void> Function(String entry)? compileTool;
}

void _stderrLog(String line) => stderr.writeln(line);

/// Machine-wide store of SDK entries, next to the patched-pub store.
String defaultSdkStore(Map<String, String> e) {
  if ((e['FUSHI_FLUTTER_SDK_STORE'] ?? '').isNotEmpty) {
    return _absolute(e['FUSHI_FLUTTER_SDK_STORE']!);
  }
  if (Platform.isWindows && (e['LOCALAPPDATA'] ?? '').isNotEmpty) {
    return '${e['LOCALAPPDATA']}\\fushi\\flutter-sdk'.replaceAll(r'\', '/');
  }
  return '${e['HOME']}/.cache/fushi/flutter-sdk';
}

// ---------------------------------------------------------------------------
// The record: which entry a checkout uses.

/// The entry recorded for [repoRoot], or null when there is none.
String? readRecord(String repoRoot) {
  final File f = File('$repoRoot/$kRecordFile');
  if (!f.existsSync()) return null;
  final String line = f.readAsStringSync().trim();
  return line.isEmpty ? null : line;
}

void _writeRecord(String repoRoot, String entry) {
  final File f = File('$repoRoot/$kRecordFile');
  if (f.existsSync() && f.readAsStringSync() == '$entry\n') return;
  _writeAtomic(f, '$entry\n');
}

/// Null when [kRecordFile] names a complete entry built for this checkout's
/// current patch set, else what is wrong. Reads files only (no git, no
/// network), so callers may run it on every command.
String? checkRecord(FlutterSdkStoreEnv env) {
  final String? entry = readRecord(env.repoRoot);
  if (entry == null) return 'no $kRecordFile in ${env.repoRoot}';
  final Map<String, Object?>? manifest = readEntryManifest(entry);
  if (manifest == null) {
    return '$kRecordFile names $entry, which is not a complete SDK entry';
  }
  final String? base = manifest['base'] as String?;
  final String? version = manifest['version'] as String?;
  if (base == null || version == null) return '$entry has a damaged manifest';
  final SdkInputs inputs;
  try {
    inputs = readSdkInputs(
      env,
      version: version,
      revision: manifest['revision'] as String?,
      engineVersion: manifest['engineVersion'] as String? ?? '',
    );
  } on FlutterSdkStoreException catch (e) {
    return e.message;
  }
  if (manifest['key'] != inputs.key) {
    return '$entry was built for another patch set (ci/patches/flutter-sdk or '
        'flutter-engine changed since)';
  }
  return null;
}

/// The manifest of a complete entry at [entry], or null.
Map<String, Object?>? readEntryManifest(String entry) {
  final File f = File('$entry/$kEntryManifest');
  if (!f.existsSync()) return null;
  try {
    final Object? json = jsonDecode(f.readAsStringSync());
    if (json is! Map<String, Object?>) return null;
    if (json['format'] != kStoreFormat) return null;
    return json;
  } on FormatException {
    return null;
  }
}

/// When running in GitHub Actions: makes the following steps of the job use
/// [entry] (FLUTTER_ROOT via $GITHUB_ENV, its bin/ first via $GITHUB_PATH).
void exportToGithub(FlutterSdkStoreEnv env, String entry) {
  final String? ghEnv = env.environment['GITHUB_ENV'];
  final String? ghPath = env.environment['GITHUB_PATH'];
  if (env.environment['GITHUB_ACTIONS'] != 'true') return;
  if (ghEnv == null || ghEnv.isEmpty || ghPath == null || ghPath.isEmpty) {
    return;
  }
  final String native = env.isWindows ? entry.replaceAll('/', r'\') : entry;
  final String bin = env.isWindows ? '$native\\bin' : '$native/bin';
  File(
    ghEnv,
  ).writeAsStringSync('FLUTTER_ROOT=$native\n', mode: FileMode.append);
  File(ghPath).writeAsStringSync('$bin\n', mode: FileMode.append);
  env.log('flutter_sdk_store: exported FLUTTER_ROOT=$native and PATH+=$bin');
}

// ---------------------------------------------------------------------------
// Inputs and key.

/// What an entry is built from, and its key.
class SdkInputs {
  SdkInputs({
    required this.version,
    required this.revision,
    required this.engineVersion,
    required this.patches,
    required this.overlay,
  });

  /// The framework version (= the patch directory's name).
  final String version;

  /// The base SDK's git HEAD, or null for a non-git base.
  final String? revision;

  /// bin/internal/engine.version of the base.
  final String engineVersion;

  /// ci/patches/flutter-sdk/<version>/*.patch, in name order.
  final List<File> patches;

  /// The engine overlay to install, or null (not Windows / none published).
  final EngineOverlay? overlay;

  late final String key = () {
    final BytesBuilder b = BytesBuilder(copy: false)
      ..add(utf8.encode('$kStoreFormat\n$version\n${revision ?? 'no-git'}\n'))
      ..add(utf8.encode('engine $engineVersion\n'));
    for (final File p in patches) {
      final List<int> bytes = _lf(p.readAsBytesSync());
      b
        ..add(utf8.encode('patch ${_baseName(p.path)} ${bytes.length}\n'))
        ..add(bytes);
    }
    if (overlay != null) {
      b.add(utf8.encode('overlay ${overlay!.identity}\n'));
    }
    return '$version-${sha256Hex(b.takeBytes()).substring(0, 16)}';
  }();
}

/// A patched Windows engine: either the published archive
/// (ci/patches/flutter-engine/<version>/artifacts.json) or, for engine work,
/// a local stage directory (FUSHI_FLUTTER_ENGINE_ARTIFACT_DIR) -- each its own
/// entry key.
class EngineOverlay {
  EngineOverlay.published({
    required this.engineVersion,
    required this.patchVersion,
    required Uri this.url,
    required String this.sha256,
  }) : stageDir = null;

  EngineOverlay.local({
    required this.engineVersion,
    required this.patchVersion,
    required String this.stageDir,
  }) : url = null,
       sha256 = null;

  final String engineVersion;
  final String patchVersion;
  final Uri? url;
  final String? sha256;
  final String? stageDir;

  /// What the key covers: the archive's checksum, or every staged file.
  late final String identity = () {
    if (sha256 != null) return 'published $patchVersion $sha256';
    final BytesBuilder b = BytesBuilder(copy: false);
    final Directory d = Directory(stageDir!);
    for (final String rel in _relativeFiles(d)) {
      b
        ..add(utf8.encode('$rel\n'))
        ..add(File('${d.path}/$rel').readAsBytesSync());
    }
    return 'local $patchVersion ${sha256Hex(b.takeBytes())}';
  }();
}

/// Reads the patch set and overlay of [env]'s checkout for SDK [version].
SdkInputs readSdkInputs(
  FlutterSdkStoreEnv env, {
  required String version,
  required String? revision,
  required String engineVersion,
}) {
  final String patchesRoot = '${env.repoRoot}/ci/patches/flutter-sdk';
  // A version directory other than the SDK's is a port left undone: silently
  // dropping a framework patch would resurrect what it fixes (BUG-2839).
  for (final Directory d in _sdkStoreSubdirs(patchesRoot)) {
    final String name = _baseName(d.path);
    if (name != version) {
      throw FlutterSdkStoreException(
        'ci/patches/flutter-sdk/$name does not match the Flutter SDK $version; '
        'port or drop those patches when bumping Flutter',
      );
    }
  }
  final List<File> patches =
      _sdkStoreFiles(
        '$patchesRoot/$version',
      ).where((File f) => f.path.endsWith('.patch')).toList()..sort(
        (File a, File b) => _baseName(a.path).compareTo(_baseName(b.path)),
      );
  return SdkInputs(
    version: version,
    revision: revision,
    engineVersion: engineVersion,
    patches: patches,
    overlay: env.overlayHost ? readOverlay(env, version) : null,
  );
}

/// The engine overlay for [version] on an overlay host, or null.
EngineOverlay? readOverlay(FlutterSdkStoreEnv env, String version) {
  final String? local = env.environment['FUSHI_FLUTTER_ENGINE_ARTIFACT_DIR'];
  if (local != null && local.isNotEmpty) {
    final Map<String, Object?> meta = _readJson('$local/engine-overlay.json');
    return EngineOverlay.local(
      engineVersion: _required(meta, 'engineVersion', local),
      patchVersion: _required(meta, 'patchVersion', local),
      stageDir: _absolute(local),
    );
  }
  final String path =
      '${env.repoRoot}/ci/patches/flutter-engine/$version/artifacts.json';
  if (!File(path).existsSync()) return null;
  final Map<String, Object?> m = _readJson(path);
  return EngineOverlay.published(
    engineVersion: _required(m, 'engineVersion', path),
    patchVersion: _required(m, 'patchVersion', path),
    url: Uri.parse(_required(m, 'url', path)),
    sha256: _required(m, 'sha256', path).toLowerCase(),
  );
}

Map<String, Object?> _readJson(String path) {
  try {
    final Object? json = jsonDecode(File(path).readAsStringSync());
    if (json is Map<String, Object?>) return json;
  } on FileSystemException catch (e) {
    throw FlutterSdkStoreException('cannot read $path: ${e.message}');
  } on FormatException catch (e) {
    throw FlutterSdkStoreException('$path is not JSON: ${e.message}');
  }
  throw FlutterSdkStoreException('$path is not a JSON object');
}

String _required(Map<String, Object?> m, String key, String where) {
  final Object? v = m[key];
  if (v is String && v.isNotEmpty) return v;
  throw FlutterSdkStoreException('$where has no "$key"');
}

// ---------------------------------------------------------------------------
// The base SDK.

/// An installed Flutter SDK entries are made from.
class BaseSdk {
  BaseSdk({
    required this.root,
    required this.version,
    required this.revision,
    required this.engineVersion,
  });
  final String root;
  final String version;
  final String? revision;
  final String engineVersion;
}

/// The Flutter version `fushi/.fvmrc` pins, or null.
String? pinnedFlutterVersion(String repoRoot) {
  final File f = File('$repoRoot/fushi/.fvmrc');
  if (!f.existsSync()) return null;
  try {
    final Object? json = jsonDecode(f.readAsStringSync());
    final Object? v = json is Map ? json['flutter'] : null;
    return v is String ? v : null;
  } on FormatException {
    return null;
  }
}

/// The framework version an SDK at [root] reports, or null.
String? sdkVersionOf(String root) {
  final File json = File('$root/bin/cache/flutter.version.json');
  if (json.existsSync()) {
    try {
      final Object? v = jsonDecode(json.readAsStringSync());
      final Object? fv = v is Map ? v['frameworkVersion'] : null;
      if (fv is String && fv.isNotEmpty) return fv;
    } on FormatException {
      // Fall through to the plain version file.
    }
  }
  final File plain = File('$root/version');
  if (plain.existsSync()) {
    final String v = plain.readAsStringSync().trim();
    if (v.isNotEmpty) return v;
  }
  return null;
}

/// Candidate SDK roots, in precedence order: [explicit], FUSHI_FLUTTER's SDK,
/// FLUTTER_ROOT, the base of the checkout's recorded entry, the flutter on
/// PATH, the SDK whose dart runs this. An entry among them stands for its base.
List<String> baseCandidates(FlutterSdkStoreEnv env, {String? explicit}) {
  final List<String> raw = <String>[
    if (explicit != null && explicit.isNotEmpty) explicit,
  ];
  final String? override = env.environment['FUSHI_FLUTTER'];
  if (override != null && override.isNotEmpty) {
    final String? root = _sdkRootOfLauncher(override);
    if (root != null) raw.add(root);
  }
  final String? flutterRoot = env.environment['FLUTTER_ROOT'];
  if (flutterRoot != null && flutterRoot.isNotEmpty) raw.add(flutterRoot);
  final String? recorded = readRecord(env.repoRoot);
  if (recorded != null) raw.add(recorded);
  final String? onPath = _findOnPath(env, 'flutter');
  if (onPath != null) {
    final String? root = _sdkRootOfLauncher(_resolveLinks(onPath));
    if (root != null) raw.add(root);
  }
  final String self = selfDart.replaceAll(r'\', '/');
  final int at = self.lastIndexOf('/bin/cache/dart-sdk/');
  if (at > 0) raw.add(self.substring(0, at));

  final List<String> out = <String>[];
  for (final String r in raw) {
    String root = _absolute(r);
    final Map<String, Object?>? manifest = readEntryManifest(root);
    if (manifest != null) {
      final Object? base = manifest['base'];
      if (base is! String) continue;
      root = base;
    }
    if (!out.any((String o) => _samePath(o, root))) out.add(root);
  }
  return out;
}

/// The base SDK to build from: the first candidate with a launcher whose
/// version is the pinned one.
Future<BaseSdk> resolveBaseSdk(
  FlutterSdkStoreEnv env, {
  String? explicit,
}) async {
  final String? pinned = pinnedFlutterVersion(env.repoRoot);
  final List<String> seen = <String>[];
  for (final String root in baseCandidates(env, explicit: explicit)) {
    final String launcher =
        '$root/bin/${env.isWindows ? 'flutter.bat' : 'flutter'}';
    if (!File(launcher).existsSync()) continue;
    final String? version = sdkVersionOf(root);
    seen.add('$root (${version ?? 'version unknown'})');
    if (version == null) continue;
    if (pinned != null && version != pinned) continue;
    final File engine = File('$root/bin/internal/engine.version');
    return BaseSdk(
      root: root,
      version: version,
      revision: await _gitHead(env, root),
      engineVersion: engine.existsSync()
          ? engine.readAsStringSync().trim()
          : '',
    );
  }
  throw FlutterSdkStoreException(
    'no Flutter SDK ${pinned ?? ''} found '
    '(fushi/.fvmrc pins ${pinned ?? 'nothing'}; looked at: '
    '${seen.isEmpty ? 'none' : seen.join(', ')}). Install it, or point '
    'FLUTTER_ROOT / FUSHI_FLUTTER at it. A missing bin/cache/flutter.version.json '
    'is rebuilt by running "<sdk>/bin/flutter --version" from a normal shell '
    '(BUG-5749).',
  );
}

String? _sdkRootOfLauncher(String launcher) {
  final List<String> seg = launcher.replaceAll(r'\', '/').split('/');
  if (seg.length < 3 || seg[seg.length - 2] != 'bin') return null;
  final String name = seg.last.toLowerCase();
  if (!const <String>{
    'flutter',
    'flutter.bat',
    'dart',
    'dart.bat',
  }.contains(name)) {
    return null;
  }
  return seg.sublist(0, seg.length - 2).join('/');
}

String? _findOnPath(FlutterSdkStoreEnv env, String name) {
  final String path = env.environment['PATH'] ?? env.environment['Path'] ?? '';
  final List<String> exts = env.isWindows
      ? <String>['.bat', '.exe', '.cmd', '']
      : <String>[''];
  for (final String dir in path.split(env.isWindows ? ';' : ':')) {
    if (dir.isEmpty) continue;
    for (final String ext in exts) {
      final String c = '$dir/$name$ext';
      if (File(c).existsSync()) return c;
    }
  }
  return null;
}

String _resolveLinks(String path) {
  try {
    return File(path).resolveSymbolicLinksSync();
  } on FileSystemException {
    return path;
  }
}

// ---------------------------------------------------------------------------
// git, without the caller's repository-local variables.

/// The process environment minus git's repository-local variables. Run from a
/// git hook, merge driver or `rebase --exec` of a linked worktree, this tool
/// inherits an absolute GIT_DIR / GIT_WORK_TREE / GIT_INDEX_FILE, and
/// `git -C <sdk>` does not override them: every git command below would read
/// (and the worktree add would write) the caller's repository (BUG-5789).
Map<String, String> cleanGitEnvironment(Map<String, String> environment) {
  final ProcessResult r = Process.runSync(
    'git',
    <String>['rev-parse', '--local-env-vars'],
    runInShell: false,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  final List<String> vars = r.exitCode == 0
      ? LineSplitter.split(
          '${r.stdout}',
        ).map((String l) => l.trim()).where((String l) => l.isNotEmpty).toList()
      : <String>[];
  if (vars.isEmpty) {
    throw FlutterSdkStoreException(
      "'git rev-parse --local-env-vars' failed; not touching a Flutter SDK "
      "with the caller's git variables",
    );
  }
  final Set<String> drop = vars.map((String v) => v.toUpperCase()).toSet();
  return <String, String>{
    for (final MapEntry<String, String> e in environment.entries)
      if (!drop.contains(e.key.toUpperCase())) e.key: e.value,
  };
}

Future<ProcessResult> _git(
  FlutterSdkStoreEnv env,
  String dir,
  List<String> args,
) => Process.run(
  'git',
  <String>['-C', dir, '-c', 'safe.directory=*', ...args],
  environment: cleanGitEnvironment(env.environment),
  includeParentEnvironment: false,
  stdoutEncoding: utf8,
  stderrEncoding: utf8,
);

Future<String?> _gitHead(FlutterSdkStoreEnv env, String root) async {
  if (FileSystemEntity.typeSync('$root/.git') ==
      FileSystemEntityType.notFound) {
    return null;
  }
  final ProcessResult r = await _git(env, root, <String>['rev-parse', 'HEAD']);
  if (r.exitCode != 0) {
    throw FlutterSdkStoreException(
      'git rev-parse HEAD failed in $root: ${'${r.stderr}'.trim()}',
    );
  }
  return '${r.stdout}'.trim();
}

// ---------------------------------------------------------------------------
// Ensure.

/// Makes sure this checkout's entry exists, records it and registers the
/// checkout; returns the entry's root (forward slashes).
Future<String> ensureCheckoutSdk(FlutterSdkStoreEnv env, {String? base}) async {
  final BaseSdk sdk = await resolveBaseSdk(env, explicit: base);
  final SdkInputs inputs = readSdkInputs(
    env,
    version: sdk.version,
    revision: sdk.revision,
    engineVersion: sdk.engineVersion,
  );
  if (inputs.overlay != null &&
      inputs.overlay!.engineVersion != sdk.engineVersion) {
    // A patched engine built for another engine revision must never be mixed
    // with this SDK's Dart snapshot and other artifacts.
    throw FlutterSdkStoreException(
      'the engine overlay ${inputs.overlay!.patchVersion} is for engine '
      '${inputs.overlay!.engineVersion}, but ${sdk.root} uses '
      '${sdk.engineVersion}',
    );
  }
  // The record and the registration are written while the GC lock is still
  // held shared: an entry reused here may be idle past kEntryMaxIdle with no
  // checkout recording it yet, and a gc between "built / found" and
  // "recorded" would delete it under this checkout.
  return _withStoreShared(env, () async {
    final String entry = await ensureEntry(env, sdk, inputs);
    _writeRecord(env.repoRoot, entry);
    _registerCheckout(env, inputs.key);
    return entry;
  });
}

/// Makes sure a complete `<store>/<key>` exists for [inputs] made from [sdk]
/// and returns it. Built under the key's lock; an incomplete directory (a
/// killed build) is removed and built again.
Future<String> ensureEntry(
  FlutterSdkStoreEnv env,
  BaseSdk sdk,
  SdkInputs inputs,
) async {
  final String entry = '${env.store}/${inputs.key}';
  if (_complete(entry, inputs.key)) return entry;
  return _withLock(env, 'entry-${inputs.key}', () async {
    if (_complete(entry, inputs.key)) return entry;
    env.log('flutter_sdk_store: building ${inputs.key} from ${sdk.root} ...');
    await _removeEntry(env, entry, sdk.root);
    final String? seed;
    try {
      await _checkoutSource(env, sdk, entry);
      applySdkPatchSet(entry, inputs.patches, log: env.log);
      _carryToolLock(sdk.root, entry);
      seed = await ensureCacheSeed(env, sdk);
      if (seed != null) seedEntryCache(seed, entry);
      if (patchesTool(inputs.patches)) {
        await rebuildEntryTool(env, entry);
      }
      if (inputs.overlay != null) {
        await _installOverlay(env, entry, inputs.overlay!);
      }
    } on Object {
      // Never leave a half-built entry (nor its worktree registration in
      // the base) behind; the manifest is what marks one complete anyway.
      try {
        await _removeEntry(env, entry, sdk.root);
      } on Object {
        // The next build of this key removes it.
      }
      rethrow;
    }
    final Map<String, Object?> manifest = <String, Object?>{
      'format': kStoreFormat,
      'key': inputs.key,
      'base': sdk.root,
      'version': sdk.version,
      'revision': sdk.revision,
      'engineVersion': sdk.engineVersion,
      'patches': <String>[
        for (final File p in inputs.patches) _baseName(p.path),
      ],
      'cacheSeed': seed == null ? null : _baseName(seed),
      'engine': inputs.overlay?.identity,
      'built': DateTime.now().toUtc().toIso8601String(),
    };
    _writeAtomic(
      File('$entry/$kEntryManifest'),
      const JsonEncoder.withIndent('  ').convert(manifest),
    );
    env.log('flutter_sdk_store: built $entry');
    return entry;
  });
}

bool _complete(String entry, String key) =>
    readEntryManifest(entry)?['key'] == key;

/// The entry's source tree: a detached `git worktree` of the base at its HEAD
/// (objects shared with the base), or a copy of the base without bin/cache
/// when the base is not a git checkout.
Future<void> _checkoutSource(
  FlutterSdkStoreEnv env,
  BaseSdk sdk,
  String entry,
) async {
  Directory(entry).parent.createSync(recursive: true);
  if (sdk.revision != null) {
    final ProcessResult r = await _git(env, sdk.root, <String>[
      '-c',
      'core.longpaths=true',
      'worktree',
      'add',
      '--detach',
      '--force',
      entry,
      sdk.revision!,
    ]);
    if (r.exitCode != 0) {
      throw FlutterSdkStoreException(
        'git worktree add $entry failed in ${sdk.root}: '
        '${'${r.stderr}'.trim()}',
      );
    }
    return;
  }
  _copyTree(
    Directory(sdk.root),
    Directory(entry),
    skip: (String rel) {
      return rel == '.git' ||
          rel == 'bin/cache' ||
          rel.startsWith('bin/cache/');
    },
  );
}

/// The entry takes the base's tool snapshot ([seedEntryCache]), current for
/// its revision; the launcher (`shared.{bat,sh}`) still rebuilds it -- with a
/// `pub upgrade` over the network -- when packages/flutter_tools/pubspec.lock
/// is missing or older than pubspec.yaml. The lock is not tracked (pub writes
/// it on the base's first run), so the base's is carried over, newer than the
/// freshly checked-out pubspec.yaml.
void _carryToolLock(String base, String entry) {
  const String dir = 'packages/flutter_tools';
  final File from = File('$base/$dir/pubspec.lock');
  final File yaml = File('$entry/$dir/pubspec.yaml');
  if (!from.existsSync() || !yaml.existsSync()) return;
  final File lock = from.copySync('$entry/$dir/pubspec.lock');
  lock.setLastModifiedSync(
    yaml.lastModifiedSync().add(const Duration(seconds: 2)),
  );
}

/// The flutter tool's package, relative to the SDK root.
const String _kToolDir = 'packages/flutter_tools';

/// Whether [patches] change the flutter tool itself.
bool patchesTool(List<File> patches) => patches.any(
  (File p) => parseUnifiedDiff(
    utf8.decode(_lf(p.readAsBytesSync())),
    _baseName(p.path),
  ).any((FilePatch f) => f.path.startsWith('$_kToolDir/')),
);

/// Makes the entry's flutter tool the patched one. The snapshot it took from
/// the base ([seedEntryCache]) was compiled from the base's sources, and the
/// launcher rebuilds one only for another SDK revision: a patch to
/// packages/flutter_tools would change nothing (BUG-6915).
///
/// It is compiled here, with exactly the versions of the base's pubspec.lock
/// ([_carryToolLock]), not left to the launcher: that one starts with a
/// `pub upgrade` to whatever is newest. The base's package_config.json is no
/// source for them: the official archive ships the one of the machine that
/// built it, with that machine's pub cache paths. The stamp stays: same
/// revision, same arguments. A base without the lock never ran its flutter
/// and has no snapshot either: the launcher builds the entry's from the
/// patched sources.
Future<void> rebuildEntryTool(FlutterSdkStoreEnv env, String entry) async {
  final File snapshot = File('$entry/bin/cache/flutter_tools.snapshot');
  if (snapshot.existsSync()) snapshot.deleteSync();
  if (!File('$entry/$_kToolDir/pubspec.lock').existsSync()) return;
  await (env.compileTool ?? (String e) => _compileTool(env, e))(entry);
  if (!snapshot.existsSync()) {
    throw FlutterSdkStoreException(
      'compiling the patched flutter tool left no ${snapshot.path}',
    );
  }
}

/// Resolves the tool's packages and compiles it with the launcher's own
/// command (`bin/internal/shared.{sh,bat}`). Process.run: bounded commands,
/// like [_precacheWindows].
Future<void> _compileTool(FlutterSdkStoreEnv env, String entry) async {
  final String dart =
      '$entry/bin/cache/dart-sdk/bin/dart${env.isWindows ? '.exe' : ''}';
  final Map<String, String> environment = <String, String>{
    ...cleanGitEnvironment(env.environment),
    'FLUTTER_ROOT': entry,
  };
  Future<void> run(String what, List<String> args) async {
    env.log('flutter_sdk_store: $what ...');
    final ProcessResult r = await Process.run(
      dart,
      args,
      workingDirectory: '$entry/$_kToolDir',
      environment: environment,
      includeParentEnvironment: false,
    );
    if (r.exitCode != 0) {
      throw FlutterSdkStoreException(
        '$what failed (exit ${r.exitCode}): '
        '${'${r.stdout}\n${r.stderr}'.trim()}',
      );
    }
  }

  await run('resolving the flutter tool\'s locked packages', <String>[
    'pub',
    '--suppress-analytics',
    'get',
    '--enforce-lockfile',
  ]);
  await run('compiling the patched flutter tool', <String>[
    '--verbosity=error',
    '--snapshot=$entry/bin/cache/flutter_tools.snapshot',
    '--snapshot-kind=app-jit',
    '--packages=$entry/$_kToolDir/.dart_tool/package_config.json',
    '--no-enable-mirrors',
    '$entry/$_kToolDir/bin/flutter_tools.dart',
  ]);
}

Future<void> _removeEntry(
  FlutterSdkStoreEnv env,
  String entry,
  String? base,
) async {
  if (FileSystemEntity.typeSync(entry) != FileSystemEntityType.notFound) {
    deleteTree(Directory(entry));
  }
  if (base != null && Directory('$base/.git').existsSync()) {
    await _git(env, base, <String>['worktree', 'prune']);
  }
}

// ---------------------------------------------------------------------------
// Patches.

/// Applies [patches] (unified diffs relative to the SDK root, `-p1`, in
/// order) to the tree at [root]. Hunks must match exactly (they may move,
/// never fuzz); a patch that does not apply fails the build: a half-patched
/// SDK must never be used. Patches may only modify files the tree has. Each
/// file is patched as LF text and written back with its own line endings:
/// batch files MUST stay CR LF (cmd.exe misparses labels / GOTO in LF batch
/// files).
void applySdkPatchSet(
  String root,
  List<File> patches, {
  void Function(String)? log,
}) {
  final Map<String, List<String>> lf = <String, List<String>>{};
  final Map<String, bool> crlf = <String, bool>{};
  for (final File p in patches) {
    final String name = _baseName(p.path);
    for (final FilePatch fp in parseUnifiedDiff(
      utf8.decode(_lf(p.readAsBytesSync())),
      name,
    )) {
      final List<String>? lines =
          lf[fp.path] ??
          () {
            final File f = File('$root/${fp.path}');
            if (!f.existsSync()) return null;
            final String text = utf8.decode(f.readAsBytesSync());
            // Batch files are always written CR LF, whatever the file has
            // now (BUG-5824: a launcher that went LF made cmd.exe miss
            // `:do_ensure_engine_version` and `flutter --version` spin
            // forever; taking the line ending from the file itself kept it
            // LF). Others keep their own.
            crlf[fp.path] = _isBatchFile(fp.path) || text.contains('\r\n');
            return _splitLines(text.replaceAll('\r\n', '\n'));
          }();
      if (lines == null) {
        throw FlutterSdkStoreException(
          '$name touches ${fp.path}, which $root does not have',
        );
      }
      lf[fp.path] = fp.applyTo(lines, name);
    }
    log?.call('flutter_sdk_store: applied flutter-sdk/$name');
  }
  for (final MapEntry<String, List<String>> e in lf.entries) {
    final String text = e.value.join('\n');
    final File f = File('$root/${e.key}');
    final String out = crlf[e.key]! ? text.replaceAll('\n', '\r\n') : text;
    _writeAtomic(f, out, keepModeOf: f);
  }
}

/// Whether [path] is a Windows batch file (`.bat` / `.cmd`, any case).
bool _isBatchFile(String path) {
  final String p = path.toLowerCase();
  return p.endsWith('.bat') || p.endsWith('.cmd');
}

/// [text] split into lines; a final newline yields a trailing empty element,
/// so joining with '\n' gives [text] back.
List<String> _splitLines(String text) => text.split('\n');

/// One file's hunks of a unified diff.
class FilePatch {
  FilePatch(this.path, this.hunks);
  final String path;
  final List<Hunk> hunks;

  /// [lines] with every hunk applied (hunks in order; each may sit at another
  /// line than its header says, but must match exactly).
  List<String> applyTo(List<String> lines, String patchName) {
    final List<String> out = List<String>.of(lines);
    int offset = 0;
    for (final Hunk h in hunks) {
      final int want = (h.oldStart == 0 ? 0 : h.oldStart - 1) + offset;
      final int at = _find(out, h.oldLines, want);
      if (at < 0) {
        throw FlutterSdkStoreException(
          '$patchName does not apply to $path (hunk @@ -${h.oldStart} has no '
          'exact match; the base SDK or an earlier patch changed it)',
        );
      }
      out.replaceRange(at, at + h.oldLines.length, h.newLines);
      offset =
          at -
          (h.oldStart == 0 ? 0 : h.oldStart - 1) +
          h.newLines.length -
          h.oldLines.length;
    }
    return out;
  }

  static int _find(List<String> lines, List<String> needle, int want) {
    bool at(int i) {
      if (i < 0 || i + needle.length > lines.length) return false;
      for (int k = 0; k < needle.length; k++) {
        if (lines[i + k] != needle[k]) return false;
      }
      return true;
    }

    for (int d = 0; d <= lines.length; d++) {
      if (at(want - d)) return want - d;
      if (d > 0 && at(want + d)) return want + d;
    }
    return -1;
  }
}

/// One hunk: the lines it expects and the lines it leaves.
class Hunk {
  Hunk(this.oldStart, this.oldLines, this.newLines);
  final int oldStart;
  final List<String> oldLines;
  final List<String> newLines;
}

final RegExp _hunkHeader = RegExp(
  r'^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@',
);

/// Parses an LF unified diff; rejects file additions / deletions and
/// "no newline at end of file" markers (the SDK patches never need them, and
/// a silently mishandled one would corrupt a file).
List<FilePatch> parseUnifiedDiff(String text, String patchName) {
  final List<String> lines = text.split('\n');
  final List<FilePatch> out = <FilePatch>[];
  int i = 0;
  while (i < lines.length) {
    if (!lines[i].startsWith('--- ') ||
        i + 1 >= lines.length ||
        !lines[i + 1].startsWith('+++ ')) {
      i++;
      continue;
    }
    final String from = lines[i].substring(4).split('\t').first.trim();
    final String to = lines[i + 1].substring(4).split('\t').first.trim();
    if (from == '/dev/null' || to == '/dev/null') {
      throw FlutterSdkStoreException(
        '$patchName adds or deletes a file; flutter-sdk patches may only '
        'modify files the SDK tracks',
      );
    }
    final String path = to.startsWith('b/') ? to.substring(2) : to;
    i += 2;
    final List<Hunk> hunks = <Hunk>[];
    while (i < lines.length) {
      final RegExpMatch? m = _hunkHeader.firstMatch(lines[i]);
      if (m == null) break;
      final int oldStart = int.parse(m.group(1)!);
      int oldLeft = int.parse(m.group(2) ?? '1');
      int newLeft = int.parse(m.group(4) ?? '1');
      i++;
      final List<String> oldLines = <String>[];
      final List<String> newLines = <String>[];
      while (oldLeft > 0 || newLeft > 0) {
        if (i >= lines.length) {
          throw FlutterSdkStoreException('$patchName: truncated hunk in $path');
        }
        final String l = lines[i];
        if (l.startsWith(r'\')) {
          throw FlutterSdkStoreException(
            '$patchName: "\\ No newline at end of file" in $path is not '
            'supported',
          );
        }
        final String body = l.isEmpty ? '' : l.substring(1);
        final String tag = l.isEmpty ? ' ' : l[0];
        switch (tag) {
          case ' ':
            oldLines.add(body);
            newLines.add(body);
            oldLeft--;
            newLeft--;
          case '-':
            oldLines.add(body);
            oldLeft--;
          case '+':
            newLines.add(body);
            newLeft--;
          default:
            throw FlutterSdkStoreException(
              '$patchName: malformed hunk line in $path: $l',
            );
        }
        i++;
      }
      if (i < lines.length && lines[i].startsWith(r'\')) {
        throw FlutterSdkStoreException(
          '$patchName: "\\ No newline at end of file" in $path is not '
          'supported',
        );
      }
      hunks.add(Hunk(oldStart, oldLines, newLines));
    }
    if (hunks.isEmpty) {
      throw FlutterSdkStoreException('$patchName: no hunks for $path');
    }
    out.add(FilePatch(path, hunks));
  }
  return out;
}

// ---------------------------------------------------------------------------
// bin/cache: a per-base snapshot in the store, hard-linked into entries.

/// Makes sure `<store>/cache-seeds/<id>` holds a snapshot of [sdk]'s bin/cache
/// (stock engine files: an old overlay's `.stock-backup` wins over the files
/// it replaced) and returns it; null when the base has no usable cache yet
/// (the entry's own launcher then downloads one).
///
/// The snapshot is the base's cache as of its first use, hard-linked where
/// the volume allows it (else copied once): entries hard-link from it, so the
/// store holds one copy however many entries there are.
Future<String?> ensureCacheSeed(FlutterSdkStoreEnv env, BaseSdk sdk) async {
  final String cache = '${sdk.root}/bin/cache';
  final String dart = env.isWindows ? 'dart.exe' : 'dart';
  if (!File('$cache/dart-sdk/bin/$dart').existsSync() ||
      !File('$cache/flutter.version.json').existsSync()) {
    return null;
  }
  final String id = sha256Hex(
    utf8.encode(
      '${_norm(sdk.root)}\n${sdk.revision}\n${sdk.engineVersion}\n$kStoreFormat',
    ),
  ).substring(0, 16);
  final String seed = '${env.store}/cache-seeds/$id';
  final File done = File('$seed/.complete');
  if (done.existsSync()) return seed;
  return _withLock(env, 'seed-$id', () async {
    if (done.existsSync()) return seed;
    if (Directory(seed).existsSync()) deleteTree(Directory(seed));
    final Directory src = Directory(cache);
    for (final String dir in kSharedCacheDirs) {
      final Directory d = Directory('${src.path}/$dir');
      if (!d.existsSync()) continue;
      _linkTree(d, Directory('$seed/$dir'), skip: _notStock);
    }
    // Stock engine files an older engine_overlay.ps1 moved aside.
    for (final String mode in kOverlayModes) {
      final Directory backup = Directory(
        '$cache/artifacts/engine/$mode/.stock-backup',
      );
      if (!backup.existsSync()) continue;
      for (final File f in _sdkStoreFiles(backup.path)) {
        final String to = '$seed/artifacts/engine/$mode/${_baseName(f.path)}';
        final File t = File(to);
        if (t.existsSync()) t.deleteSync();
        f.copySync(to);
      }
    }
    for (final File f in _sdkStoreFiles(cache)) {
      final String name = _baseName(f.path);
      if (_mutableJunk(name)) continue;
      f.copySync('$seed/$name');
    }
    done.writeAsStringSync('${sdk.root}\n');
    return seed;
  });
}

bool _notStock(String rel) =>
    rel.endsWith('/.stock-backup') ||
    rel.contains('/.stock-backup/') ||
    rel.endsWith('/fushi-engine-overlay.json');

/// Top-level bin/cache files never carried over: locks, half-written temp
/// files, and the stamp of the old in-place patch script.
bool _mutableJunk(String name) =>
    name == 'lockfile' ||
    name.endsWith('.lock') ||
    name.contains('.tmp') ||
    name.startsWith('fushi-');

/// Fills [entry]'s bin/cache from [seed]: the shared directories as hard
/// links, the top-level files as copies (the launcher rewrites them in place).
void seedEntryCache(String seed, String entry) {
  final String cache = '$entry/bin/cache';
  Directory(cache).createSync(recursive: true);
  for (final String dir in kSharedCacheDirs) {
    final Directory d = Directory('$seed/$dir');
    if (d.existsSync()) _linkTree(d, Directory('$cache/$dir'));
  }
  for (final File f in _sdkStoreFiles(seed)) {
    final String name = _baseName(f.path);
    if (name == '.complete') continue;
    f.copySync('$cache/$name');
  }
}

/// Recreates [from] under [to] with every file hard-linked (copied where a
/// hard link cannot be made: another volume, a file system without them).
void _linkTree(
  Directory from,
  Directory to, {
  bool Function(String rel)? skip,
}) {
  final String base = from.path.replaceAll(r'\', '/');
  to.createSync(recursive: true);
  // Windows: links are followed and their targets copied, never recreated
  // (a directory link there is a junction / symlink that RedirectionGuard
  // processes refuse to traverse, BUG-5805; windows_junction_sites_guard).
  // macOS / Linux keep them as links (framework bundles in bin/cache rely on
  // Versions/Current-style symlinks).
  for (final FileSystemEntity e in from.listSync(
    recursive: true,
    followLinks: Platform.isWindows,
  )) {
    final String rel = e.path.replaceAll(r'\', '/').substring(base.length + 1);
    if (skip != null && skip(rel)) continue;
    final String dest = '${to.path}/$rel';
    if (e is Directory) {
      Directory(dest).createSync(recursive: true);
    } else if (e is File) {
      File(dest).parent.createSync(recursive: true);
      if (!hardLink(e.path, dest)) {
        e.copySync(dest);
        _copyMode(e, File(dest));
      }
    } else if (e is Link && !Platform.isWindows) {
      Link(dest).createSync(e.targetSync());
    }
  }
}

void _copyTree(
  Directory from,
  Directory to, {
  required bool Function(String rel) skip,
}) {
  final String base = from.path.replaceAll(r'\', '/');
  to.createSync(recursive: true);
  // Windows: links are followed and their targets copied, never recreated
  // (a directory link there is a junction / symlink that RedirectionGuard
  // processes refuse to traverse, BUG-5805; windows_junction_sites_guard).
  // macOS / Linux keep them as links (framework bundles in bin/cache rely on
  // Versions/Current-style symlinks).
  for (final FileSystemEntity e in from.listSync(
    recursive: true,
    followLinks: Platform.isWindows,
  )) {
    final String rel = e.path.replaceAll(r'\', '/').substring(base.length + 1);
    if (skip(rel)) continue;
    final String dest = '${to.path}/$rel';
    if (e is Directory) {
      Directory(dest).createSync(recursive: true);
    } else if (e is File) {
      File(dest).parent.createSync(recursive: true);
      e.copySync(dest);
      _copyMode(e, File(dest));
    } else if (e is Link && !Platform.isWindows) {
      Link(dest).createSync(e.targetSync());
    }
  }
}

void _copyMode(File from, File to) {
  if (Platform.isWindows) return;
  final int mode = from.statSync().mode & 0x1ff;
  if (mode & 0x49 != 0) {
    Process.runSync('chmod', <String>[mode.toRadixString(8), to.path]);
  }
}

// ---------------------------------------------------------------------------
// Hard links (dart:io has none): CreateHardLinkW on Windows, link(2) elsewhere.

typedef _CreateHardLinkNative =
    Int32 Function(Pointer<Uint16>, Pointer<Uint16>, Pointer<Void>);
typedef _CreateHardLinkDart =
    int Function(Pointer<Uint16>, Pointer<Uint16>, Pointer<Void>);
typedef _LocalAllocNative = Pointer<Void> Function(Uint32, IntPtr);
typedef _LocalAllocDart = Pointer<Void> Function(int, int);
typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Void>);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Void>);
typedef _LinkNative = Int32 Function(Pointer<Uint8>, Pointer<Uint8>);
typedef _LinkDart = int Function(Pointer<Uint8>, Pointer<Uint8>);
typedef _MallocNative = Pointer<Void> Function(IntPtr);
typedef _MallocDart = Pointer<Void> Function(int);
typedef _FreeNative = Void Function(Pointer<Void>);
typedef _FreeDart = void Function(Pointer<Void>);

class _HardLinker {
  _HardLinker() {
    if (Platform.isWindows) {
      final DynamicLibrary k32 = DynamicLibrary.open('kernel32.dll');
      _createW = k32.lookupFunction<_CreateHardLinkNative, _CreateHardLinkDart>(
        'CreateHardLinkW',
      );
      _localAlloc = k32.lookupFunction<_LocalAllocNative, _LocalAllocDart>(
        'LocalAlloc',
      );
      _localFree = k32.lookupFunction<_LocalFreeNative, _LocalFreeDart>(
        'LocalFree',
      );
    } else {
      final DynamicLibrary libc = DynamicLibrary.process();
      _link = libc.lookupFunction<_LinkNative, _LinkDart>('link');
      _malloc = libc.lookupFunction<_MallocNative, _MallocDart>('malloc');
      _free = libc.lookupFunction<_FreeNative, _FreeDart>('free');
    }
  }

  late final _CreateHardLinkDart _createW;
  late final _LocalAllocDart _localAlloc;
  late final _LocalFreeDart _localFree;
  late final _LinkDart _link;
  late final _MallocDart _malloc;
  late final _FreeDart _free;

  bool link(String existing, String created) {
    if (Platform.isWindows) {
      final Pointer<Uint16> a = _wide(_longPath(existing));
      final Pointer<Uint16> b = _wide(_longPath(created));
      try {
        return _createW(b, a, nullptr) != 0;
      } finally {
        _localFree(a.cast());
        _localFree(b.cast());
      }
    }
    final Pointer<Uint8> a = _cString(existing);
    final Pointer<Uint8> b = _cString(created);
    try {
      return _link(a, b) == 0;
    } finally {
      _free(a.cast());
      _free(b.cast());
    }
  }

  Pointer<Uint16> _wide(String s) {
    final List<int> units = s.codeUnits;
    final Pointer<Uint16> p = _localAlloc(
      0x40, // LPTR: fixed, zero-initialised
      (units.length + 1) * 2,
    ).cast<Uint16>();
    for (int i = 0; i < units.length; i++) {
      p[i] = units[i];
    }
    return p;
  }

  Pointer<Uint8> _cString(String s) {
    final List<int> bytes = utf8.encode(s);
    final Pointer<Uint8> p = _malloc(bytes.length + 1).cast<Uint8>();
    for (int i = 0; i < bytes.length; i++) {
      p[i] = bytes[i];
    }
    p[bytes.length] = 0;
    return p;
  }

  static String _longPath(String p) {
    final String abs = File(p).absolute.path.replaceAll('/', r'\');
    return abs.startsWith(r'\\') ? abs : '\\\\?\\$abs';
  }
}

_HardLinker? _linker;

/// Hard-links [existing] as [created]; false when the OS refused (another
/// volume, no hard-link support) -- the caller copies instead.
bool hardLink(String existing, String created) {
  try {
    return (_linker ??= _HardLinker()).link(existing, created);
  } on Object {
    return false;
  }
}

// ---------------------------------------------------------------------------
// The engine overlay.

Future<void> _installOverlay(
  FlutterSdkStoreEnv env,
  String entry,
  EngineOverlay overlay,
) async {
  final String engineDir = '$entry/bin/cache/artifacts/engine';
  if (!kOverlayModes.every(
    (String m) => File('$engineDir/$m/flutter_windows.dll').existsSync(),
  )) {
    await (env.precacheWindows ?? (String e) => _precacheWindows(env, e))(
      entry,
    );
  }
  final String stage = overlay.stageDir ?? await _ensureEngine(env, overlay);
  final Map<String, Object?> meta = _readJson('$stage/engine-overlay.json');
  if (meta['engineVersion'] != overlay.engineVersion ||
      meta['patchVersion'] != overlay.patchVersion) {
    throw FlutterSdkStoreException(
      'engine archive metadata (${meta['engineVersion']}/${meta['patchVersion']}) '
      'does not match ${overlay.engineVersion}/${overlay.patchVersion}',
    );
  }
  for (final String mode in kOverlayModes) {
    final String dir = '$engineDir/$mode';
    if (!Directory(dir).existsSync()) {
      throw FlutterSdkStoreException(
        '$dir is missing after `flutter precache --windows`',
      );
    }
    for (final String f in kOverlayFiles) {
      final File from = File('$stage/$mode/$f');
      if (!from.existsSync()) {
        throw FlutterSdkStoreException('engine overlay is missing $mode/$f');
      }
      // The entry's file is a hard link into the seed: unlink it first, so
      // the seed (and the base) keep the stock engine.
      final File to = File('$dir/$f');
      if (to.existsSync()) to.deleteSync();
      if (!hardLink(from.path, to.path)) from.copySync(to.path);
    }
    File(
      '$stage/engine-overlay.json',
    ).copySync('$dir/fushi-engine-overlay.json');
  }
  env.log(
    'flutter_sdk_store: installed patched engine ${overlay.patchVersion}',
  );
}

/// `flutter precache --windows` in the entry under construction (the base
/// had no Windows engine to seed it with). Process.run: a bounded command
/// whose output is read, not a step that outlives this tool
/// (step_processes_guard_test.dart).
Future<void> _precacheWindows(FlutterSdkStoreEnv env, String entry) async {
  final ProcessResult r = await Process.run(
    '$entry/bin/flutter.bat'.replaceAll('/', r'\'),
    <String>['precache', '--windows'],
    environment: <String, String>{
      ...cleanGitEnvironment(env.environment),
      'FLUTTER_ROOT': entry.replaceAll('/', r'\'),
    },
    includeParentEnvironment: false,
    runInShell: true,
  );
  if (r.exitCode != 0) {
    throw FlutterSdkStoreException(
      'flutter precache --windows failed in $entry (exit ${r.exitCode}): '
      '${'${r.stdout}${r.stderr}'.trim()}',
    );
  }
}

/// The published engine archive, downloaded, verified and extracted once into
/// `<store>/engines/<sha>`; returns that directory.
Future<String> _ensureEngine(FlutterSdkStoreEnv env, EngineOverlay overlay) =>
    _ensureDownload(
      env,
      url: overlay.url!,
      sha256: overlay.sha256!,
      install: (File zip, String dir) => _unzip(env, zip, dir),
    );

/// The file at [url], downloaded, checked against [sha256] and handed to
/// [install] once per machine; returns its directory, `<store>/engines/<sha>`.
Future<String> _ensureDownload(
  FlutterSdkStoreEnv env, {
  required Uri url,
  required String sha256,
  required Future<void> Function(File download, String dir) install,
}) async {
  final String id = sha256.substring(0, 16);
  final String dir = '${env.store}/engines/$id';
  final File done = File('$dir/.complete');
  if (done.existsSync()) return dir;
  return _withLock(env, 'engine-$id', () async {
    if (done.existsSync()) return dir;
    if (Directory(dir).existsSync()) deleteTree(Directory(dir));
    final File download = File('${env.store}/engines/$id.part');
    download.parent.createSync(recursive: true);
    env.log('flutter_sdk_store: downloading $url ...');
    await (env.fetchEngine ?? _download)(url, download);
    final String actual = sha256Hex(download.readAsBytesSync());
    if (actual != sha256) {
      download.deleteSync();
      throw FlutterSdkStoreException(
        'SHA-256 mismatch for $url: expected $sha256, got $actual',
      );
    }
    Directory(dir).createSync(recursive: true);
    await install(download, dir);
    if (download.existsSync()) download.deleteSync();
    done.writeAsStringSync('$url\n');
    return dir;
  });
}

Future<void> _download(Uri url, File to) async {
  if (url.isScheme('file')) {
    // A locally built engine (`--steps manifest --base-url file://...`).
    File.fromUri(url).copySync(to.path);
    return;
  }
  final HttpClient client = HttpClient()
    ..findProxy = HttpClient.findProxyFromEnvironment;
  try {
    final HttpClientRequest req = await client.getUrl(url);
    final HttpClientResponse res = await req.close();
    if (res.statusCode != 200) {
      throw FlutterSdkStoreException('GET $url: HTTP ${res.statusCode}');
    }
    final IOSink sink = to.openWrite();
    try {
      await res.timeout(const Duration(seconds: 120)).pipe(sink);
    } finally {
      await sink.close().catchError((Object _) {});
    }
  } finally {
    client.close(force: true);
  }
}

Future<void> _unzip(FlutterSdkStoreEnv env, File zip, String dir) async {
  // bsdtar reads zip; on Windows the system one (Git's GNU tar does not).
  final String tar = env.isWindows
      ? '${env.environment['SystemRoot'] ?? r'C:\Windows'}\\System32\\tar.exe'
      : 'tar';
  final ProcessResult r = await Process.run(tar, <String>[
    '-xf',
    zip.path,
    '-C',
    dir,
  ]);
  if (r.exitCode != 0) {
    throw FlutterSdkStoreException(
      'extracting ${zip.path} failed: ${'${r.stderr}'.trim()}',
    );
  }
}

// ---------------------------------------------------------------------------
// The patched Android engine.

/// Repo-relative Maven repository [installAndroidEngineModule] fills. Its name
/// ends like the official one, so fushi/android/gradle/
/// flutter_engine_repositories.gradle treats it as an engine repository.
const String kAndroidEngineRepo =
    '.dart_tool/fushi_flutter_engine/download.flutter.io';

/// The published patched Android engine: one jar per ABI and mode, each what
/// `io.flutter:<abi>_<mode>` is on download.flutter.io (libflutter.so alone;
/// the Java embedding and gen_snapshot stay the official ones).
class AndroidEngine {
  AndroidEngine({
    required this.engineVersion,
    required this.patchVersion,
    required this.baseUrl,
    required this.modules,
  });

  final String engineVersion;
  final String patchVersion;

  /// Directory URL the jars are under, without a trailing slash.
  final String baseUrl;

  /// SHA-256 of each published module's jar. A module missing here has no
  /// patched build: Gradle keeps the official one for it.
  final Map<String, String> modules;

  /// The Maven version of the patched modules. Never the official
  /// `1.0.0-<engine>`: Gradle caches by coordinates, and a build must be able
  /// to tell which engine it packaged.
  String get mavenVersion => '1.0.0-$engineVersion-$patchVersion';
}

/// Reads the patched Android engine of [env]'s checkout, or null when none is
/// published (ci/patches/flutter-engine/<version>/android/artifacts.json does
/// not exist): Android builds then use the official engine.
/// FUSHI_FLUTTER_ANDROID_ENGINE_ARTIFACTS names another artifacts.json, for
/// engine work.
AndroidEngine? readAndroidEngine(FlutterSdkStoreEnv env) {
  final String? local =
      env.environment['FUSHI_FLUTTER_ANDROID_ENGINE_ARTIFACTS'];
  final String path;
  if (local != null && local.isNotEmpty) {
    path = local;
  } else {
    path =
        '${env.repoRoot}/ci/patches/flutter-engine/'
        '${pinnedFlutterVersion(env.repoRoot)}/android/artifacts.json';
    if (!File(path).existsSync()) return null;
  }
  final Map<String, Object?> m = _readJson(path);
  final Object? modules = m['modules'];
  if (modules is! Map<String, Object?> || modules.isEmpty) {
    throw FlutterSdkStoreException('$path has no "modules"');
  }
  return AndroidEngine(
    engineVersion: _required(m, 'engineVersion', path),
    patchVersion: _required(m, 'patchVersion', path),
    baseUrl: _required(m, 'baseUrl', path),
    modules: <String, String>{
      for (final MapEntry<String, Object?> e in modules.entries)
        e.key: switch (e.value) {
          final Map<String, Object?> v => _required(
            v,
            'sha256',
            '$path (${e.key})',
          ).toLowerCase(),
          _ => throw FlutterSdkStoreException('$path: ${e.key} is no object'),
        },
    },
  );
}

/// Downloads (once per machine) and verifies the jar of [module] and installs
/// it with its POM into the Maven repository [out]; returns its version.
/// `<jar>.sha256` is written last: Gradle takes a jar whose sidecar holds the
/// published checksum without running this again.
Future<String> installAndroidEngineModule(
  FlutterSdkStoreEnv env,
  String module, {
  required String out,
}) async {
  final AndroidEngine? engine = readAndroidEngine(env);
  final String? sha256 = engine?.modules[module];
  if (engine == null || sha256 == null) {
    throw FlutterSdkStoreException(
      'no patched Android engine is published for $module',
    );
  }
  final String version = engine.mavenVersion;
  final String stem = '$out/io/flutter/$module/$version/$module-$version';
  final File sidecar = File('$stem.jar.sha256');
  await _withStoreShared(env, () async {
    final String dir = await _ensureDownload(
      env,
      url: Uri.parse('${engine.baseUrl}/$module.jar'),
      sha256: sha256,
      install: (File download, String dir) async {
        download.renameSync('$dir/$module.jar');
      },
    );
    if (sidecar.existsSync()) sidecar.deleteSync();
    final File jar = File('$stem.jar');
    final File part = File('$stem.jar.fushi-$pid.part');
    part.parent.createSync(recursive: true);
    if (part.existsSync()) part.deleteSync();
    if (!hardLink('$dir/$module.jar', part.path)) {
      File('$dir/$module.jar').copySync(part.path);
    }
    part.renameSync(jar.path);
    _writeAtomic(File('$stem.pom'), _androidEnginePom(module, version));
    _writeAtomic(sidecar, sha256);
  });
  env.log(
    'flutter_sdk_store: installed patched Android engine $module $version',
  );
  return version;
}

String _androidEnginePom(String module, String version) =>
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<project xmlns="http://maven.apache.org/POM/4.0.0">\n'
    '  <modelVersion>4.0.0</modelVersion>\n'
    '  <groupId>io.flutter</groupId>\n'
    '  <artifactId>$module</artifactId>\n'
    '  <version>$version</version>\n'
    '  <packaging>jar</packaging>\n'
    '</project>\n';

// ---------------------------------------------------------------------------
// Locks, registration, housekeeping.

/// Runs [body] holding `<store>/.locks/<name>.lock` exclusively (an OS lock:
/// gone with its process, so a killed build leaves none behind).
Future<T> _withLock<T>(
  FlutterSdkStoreEnv env,
  String name,
  Future<T> Function() body,
) async {
  final File f = File('${env.store}/.locks/$name.lock');
  f.parent.createSync(recursive: true);
  final RandomAccessFile lock = f.openSync(mode: FileMode.append);
  try {
    lockSaying(
      lock,
      path: f.path,
      what: 'the Flutter SDK store\'s $name being built',
      log: env.log,
      environment: env.environment,
    );
    return await body();
  } finally {
    lock.closeSync();
  }
}

const String _gcLockName = '.gc.lock';

/// Everything that builds or records entries holds the store's GC lock
/// shared, so [gcStore] (exclusive, non-blocking) never removes what is being
/// built or about to be recorded.
Future<T> _withStoreShared<T>(
  FlutterSdkStoreEnv env,
  Future<T> Function() body,
) async {
  Directory(env.store).createSync(recursive: true);
  final String lockPath = '${env.store}/$_gcLockName';
  final RandomAccessFile lock = File(lockPath).openSync(mode: FileMode.append);
  try {
    lockSaying(
      lock,
      path: lockPath,
      what: 'the Flutter SDK store being cleaned up',
      shared: true,
      log: env.log,
      environment: env.environment,
    );
    return await body();
  } finally {
    lock.closeSync();
  }
}

void _registerCheckout(FlutterSdkStoreEnv env, String key) {
  final String id = sha256Hex(
    utf8.encode(_norm(env.repoRoot)),
  ).substring(0, 16);
  final File ref = File('${env.store}/refs/$id');
  if (!ref.existsSync() || ref.readAsStringSync() != '${env.repoRoot}\n') {
    _writeAtomic(ref, '${env.repoRoot}\n');
  }
  final File used = File('${env.store}/used/$key');
  final DateTime now = DateTime.now();
  // One write a day is enough for a 14-day idle clock.
  if (used.existsSync() &&
      now.difference(used.lastModifiedSync()) < const Duration(days: 1)) {
    return;
  }
  used.parent.createSync(recursive: true);
  used.writeAsStringSync('${now.toUtc().toIso8601String()}\n');
}

const Set<String> _housekeeping = <String>{
  '.locks',
  'refs',
  'used',
  'cache-seeds',
  'engines',
};

/// Removes entries no registered checkout records that have been idle for
/// [kEntryMaxIdle] (a git worktree is pruned from its base too), then cache
/// snapshots and engines no remaining entry was built from. Skipped while any
/// ensure runs (it holds the GC lock shared). An entry whose files are in use
/// (Windows refuses to delete a running dart.exe) is left for the next run.
void gcStore(FlutterSdkStoreEnv env, {DateTime? now}) {
  final DateTime at = now ?? DateTime.now();
  if (!Directory(env.store).existsSync()) return;
  final RandomAccessFile lock = File(
    '${env.store}/$_gcLockName',
  ).openSync(mode: FileMode.append);
  try {
    try {
      lock.lockSync(FileLock.exclusive);
    } on FileSystemException {
      env.log('flutter_sdk_store: gc skipped (an ensure is running)');
      return;
    }
    final Set<String> live = <String>{};
    for (final File ref in _sdkStoreFiles('${env.store}/refs')) {
      if (ref.path.endsWith('.part')) continue;
      final String checkout = ref.readAsStringSync().trim();
      if (!Directory('$checkout/.dart_tool').existsSync()) {
        ref.deleteSync();
        continue;
      }
      final String? entry = readRecord(checkout);
      if (entry != null) live.add(_baseName(entry));
    }
    final Set<String> seeds = <String>{};
    final Set<String> engines = <String>{};
    final Set<String> prunable = <String>{};
    int removed = 0;
    for (final Directory d in _sdkStoreSubdirs(env.store)) {
      final String key = _baseName(d.path);
      if (key.startsWith('.') || _housekeeping.contains(key)) continue;
      final Map<String, Object?>? m = readEntryManifest(d.path);
      final File used = File('${env.store}/used/$key');
      final DateTime last = used.existsSync()
          ? used.lastModifiedSync()
          : d.statSync().modified;
      final bool keep =
          live.contains(key) || at.difference(last) <= kEntryMaxIdle;
      if (!keep) {
        try {
          deleteTree(d);
          if (used.existsSync()) used.deleteSync();
          if (m?['base'] case final String base) prunable.add(base);
          removed++;
          env.log('flutter_sdk_store: gc removed $key (no checkout uses it)');
          continue;
        } on FileSystemException {
          // In use: kept, and so are its seed and engine.
        }
      }
      if (m?['cacheSeed'] case final String s) seeds.add(s);
      if (m?['engine'] case final String e) engines.add(e);
    }
    for (final Directory s in _sdkStoreSubdirs('${env.store}/cache-seeds')) {
      final String id = _baseName(s.path);
      if (seeds.contains(id)) continue;
      if (at.difference(s.statSync().modified) <= kEntryMaxIdle) continue;
      try {
        deleteTree(s);
        removed++;
      } on FileSystemException {
        // Left for the next run.
      }
    }
    for (final Directory e in _sdkStoreSubdirs('${env.store}/engines')) {
      final String id = _baseName(e.path);
      if (engines.any((String identity) => identity.contains(' $id'))) continue;
      if (at.difference(e.statSync().modified) <= kEntryMaxIdle) continue;
      try {
        deleteTree(e);
        removed++;
      } on FileSystemException {
        // Left for the next run.
      }
    }
    for (final String base in prunable) {
      if (!Directory('$base/.git').existsSync()) continue;
      Process.runSync(
        'git',
        <String>['-C', base, '-c', 'safe.directory=*', 'worktree', 'prune'],
        environment: cleanGitEnvironment(env.environment),
        includeParentEnvironment: false,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
    }
    if (removed > 0) env.log('flutter_sdk_store: gc removed $removed item(s)');
  } finally {
    lock.closeSync();
  }
}

// ---------------------------------------------------------------------------
// Small file helpers.

void _writeAtomic(File f, String content, {File? keepModeOf}) {
  f.parent.createSync(recursive: true);
  final File part = File('${f.path}.fushi-$pid.part')
    ..writeAsBytesSync(utf8.encode(content));
  if (keepModeOf != null && keepModeOf.existsSync()) {
    _copyMode(keepModeOf, part);
  }
  part.renameSync(f.path);
}

List<int> _lf(List<int> bytes) => <int>[
  for (final int b in bytes)
    if (b != 13) b,
];

List<String> _relativeFiles(Directory dir) {
  final String base = dir.absolute.path.replaceAll(r'\', '/');
  final List<String> out = <String>[
    for (final FileSystemEntity e in dir.absolute.listSync(recursive: true))
      if (e is File) e.path.replaceAll(r'\', '/').substring(base.length + 1),
  ]..sort();
  return out;
}

List<Directory> _sdkStoreSubdirs(String path) {
  final Directory d = Directory(path);
  if (!d.existsSync()) return <Directory>[];
  return d.listSync(followLinks: false).whereType<Directory>().toList();
}

List<File> _sdkStoreFiles(String path) {
  final Directory d = Directory(path);
  if (!d.existsSync()) return <File>[];
  return d.listSync(followLinks: false).whereType<File>().toList();
}

String _baseName(String path) => path
    .replaceAll(r'\', '/')
    .split('/')
    .where((String s) => s.isNotEmpty)
    .last;

String _absolute(String p) {
  String s = Directory(p).absolute.path.replaceAll(r'\', '/');
  while (s.length > 1 && s.endsWith('/') && !s.endsWith(':/')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

String _norm(String p) {
  String s = p.replaceAll(r'\', '/');
  while (s.length > 1 && s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return Platform.isWindows ? s.toLowerCase() : s;
}

bool _samePath(String a, String b) => _norm(a) == _norm(b);
