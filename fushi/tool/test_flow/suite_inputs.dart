/// What a test suite's green depends on, as something that can be asked again
/// of any later working tree: the half of the per-suite result cache
/// (suite_results.dart) that decides whether nothing relevant changed.
///
/// Two halves, because a suite takes in the tree two ways:
///
///  * What it compiles: the suite, the flutter_test_config.dart files above it
///    and everything they import, read from the source
///    ([SuiteInputs.compiled]). This and the run-wide inputs
///    ([SuiteInputs.common]: SDK, lock files, patches, build hooks, runner
///    options) are known before a run and make the key its results are filed
///    under.
///  * What it looks at while it runs: source files, documents, scripts, assets,
///    native libraries, directory listings, files that are not there. No
///    reading of the source can tell (a path is computed, handed over, read by a
///    child process), so none is tried: the operating system's own record of
///    the run (suite_reads.dart) says it, and [SuiteInputs.observe] turns that
///    into an [SuiteObservation], which holds as long as asking the same
///    questions gives the same answers.
///
/// Whatever has no answer here -- a look at an untracked file nobody knows the
/// origin of, git history, a process that could not be followed -- makes the
/// suite unrememberable ([SuiteUnkeyed]); it never makes a guess.
///
/// All of it is read off one git tree object (heavyWorkingTree: tracked and
/// untracked files, .gitignore honoured), so a question costs a map lookup and
/// thousands of suites are keyed in seconds.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../baked_secrets.dart'
    show bakedSecretTargetSuffix, bakedSecretTemplateSuffix;
import '../i18n_source.dart' show kI18nGeneratorInputs, kI18nSourceDir;
import 'dart_directives.dart';
import 'heavy_test_closure.dart'
    show TestPackageTable, directivesOfFile, testPackageTable;
import 'step_processes.dart' show StepProcesses, inStepProcesses;
import 'suite_assets.dart';
import 'suite_git.dart';
import 'suite_reads.dart';

String _sha(String text) => sha256.convert(utf8.encode(text)).toString();

/// The directives of every Dart blob seen, in the heavy state directory (null:
/// they could not be read).
const String kSuiteEdgesFile = 'suite-edges-v3.json';

/// What each native crate is built from, by the registry that said so, beside
/// [kSuiteEdgesFile].
const String kSuiteCratesFile = 'suite-crates-v1.json';

/// [SuiteUnkeyed.kind] when the asset bundle a suite ran against is not known to
/// be the one its tree makes.
const String kSuiteUnkeyedStaleBundle = 'stale bundle';

const String _assetManifestFile = 'AssetManifest.bin';
const String _fontManifestFile = 'FontManifest.json';

File _bundleFile(String checkout, String package, String name) =>
    File('$checkout/$package/build/unit_test_assets/$name');

/// Whether the disk of [checkout] has a bundle `flutter test` made for
/// [package].
bool checkoutHasUnitTestBundle(String checkout, String package) =>
    _bundleFile(checkout, package, _assetManifestFile).existsSync() ||
    _bundleFile(checkout, package, _fontManifestFile).existsSync();

/// Why the bundle [package] has on the disk of [inputs]' checkout is not known
/// to be the one that tree makes, or null (also when there is none). Of a run
/// on that very disk only: what another machine ran against, its record says
/// ([SuiteReads.bundleFiles]), and its checkout was got ready for the snapshot
/// (dist_test/worker_cache.sh `bundles`).
String? checkoutBundleMismatch(SuiteInputs? inputs, String package) {
  if (inputs == null) return 'the bundle of $package cannot be checked';
  final String root = inputs.content.root;
  if (!checkoutHasUnitTestBundle(root, package)) return null;
  try {
    final Map<String, Uint8List?> files = <String, Uint8List?>{
      for (final String name in const <String>[
        _assetManifestFile,
        _fontManifestFile,
      ])
        if (_bundleFile(root, package, name) case final File f)
          '$package/$name': f.existsSync() ? f.readAsBytesSync() : null,
    };
    if (inputs.bundleMismatch(package, files) case final String why) return why;
    // What a package of the pub cache puts there is not compared: the lock file
    // says which it is, and a file of it is no younger for being of another
    // version.
    final File lock = File('$root/pubspec.lock');
    return lock.existsSync() &&
            lock.lastModifiedSync().isAfter(
              _bundleFile(root, package, _assetManifestFile).lastModifiedSync(),
            )
        ? '$_assetManifestFile of $package is older than pubspec.lock'
        : null;
  } on SuiteUnkeyed catch (e) {
    return '$e';
  } on FileSystemException catch (e) {
    return '$e';
  }
}

/// [checkoutBundleMismatch], and the next `flutter test` of [package] in that
/// checkout makes the bundle anew when it says something: flutter_tools
/// (`_needsRebuild`) takes one older than the package's pubspec for outdated,
/// but not one that has a file too many. The bundle stays readable until then.
String? renewStaleBundle(SuiteInputs? inputs, String package) {
  final String? why = checkoutBundleMismatch(inputs, package);
  if (why == null || inputs == null) return why;
  final File manifest = _bundleFile(
    inputs.content.root,
    package,
    _assetManifestFile,
  );
  try {
    // Without one it makes the bundle anew by itself.
    if (manifest.existsSync()) manifest.setLastModifiedSync(DateTime.utc(1980));
  } on FileSystemException catch (e) {
    return '$why; it stays: $e';
  }
  return why;
}

/// Why the bundle a green run of [package] (null: of none) went by keeps the
/// run as a whole from being remembered, or null. [recordedStale]: a record of
/// its suites says so. [ranHere]: some of it ran on this machine: only then
/// does the bundle on the disk of [root] say anything about it. [inputs] opens
/// those of the tree it ran on.
Future<String?> greenBundleProblem({
  required String root,
  required String? package,
  required bool ranHere,
  required bool recordedStale,
  required Future<SuiteInputs?> Function() inputs,
}) async {
  if (package != null && ranHere && checkoutHasUnitTestBundle(root, package)) {
    if (renewStaleBundle(await inputs(), package) case final String why) {
      return why;
    }
  }
  return recordedStale ? 'a suite ran against a stale asset bundle' : null;
}

/// Why a suite's green cannot be remembered, or asked for.
class SuiteUnkeyed implements Exception {
  const SuiteUnkeyed(this.kind, this.what);

  /// A short class of reasons, for the statistics.
  final String kind;
  final String what;

  @override
  String toString() => '$kind: $what';
}

/// [path] with forward slashes, `.` / `..` folded, and no trailing slash
/// (except `/` or `<drive>:/`; empty stays empty).
String _normalRoot(String path) {
  if (path.isEmpty) return path;
  final String slash = path.replaceAll(r'\', '/');
  final bool unc = slash.startsWith('//');
  final bool absolute = !unc && slash.startsWith('/');
  final List<String> out = <String>[];
  for (final String seg in slash.split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..' && out.isNotEmpty && out.last != '..') {
      if (out.length == 1 && RegExp(r'^[A-Za-z]:$').hasMatch(out.first)) {
        continue;
      }
      out.removeLast();
    } else {
      out.add(seg);
    }
  }
  if (unc) return '//${out.join('/')}';
  if (absolute) return '/${out.join('/')}';
  if (out.length == 1 && RegExp(r'^[A-Za-z]:$').hasMatch(out.first)) {
    return '${out.first}/';
  }
  return out.join('/');
}

/// [path] relative to [root], `/`-separated; null when outside [root].
/// Compares case-insensitively on Windows drive paths while keeping [path]'s
/// own casing for the relative suffix.
String? _relInCheckout(String path, String root) {
  final String p = _normalRoot(path);
  final String r = _normalRoot(root);
  if (r.isEmpty) return null;
  final bool windows = Platform.isWindows || RegExp(r'^[A-Za-z]:').hasMatch(r);
  final String pp = windows ? p.toLowerCase() : p;
  final String rr = windows ? r.toLowerCase() : r;
  final String prefix = rr.endsWith('/') ? rr : '$rr/';
  if (!pp.startsWith(prefix)) return null;
  return p.substring(prefix.length);
}

/// The files and directories of one git tree object.
class CheckoutContent {
  CheckoutContent({
    required String root,
    required this.tree,
    required this.files,
    required this.dirs,
    this.indexNames = true,
    this.indexed = true,
  }) : root = _normalRoot(root);

  /// The checkout, forward slashes, no trailing slash (except `/` or `<drive>:/`).
  final String root;
  final String tree;

  /// Path -> mode and blob.
  final Map<String, String> files;

  /// Path -> tree object; the checkout itself is `.`.
  final Map<String, String> dirs;

  /// Whether git's index names the files of this tree, and holds what they
  /// hold. A new file nobody added is in the tree and not in the index: a
  /// suite that lists by git sees it on another machine, which has the tree as
  /// a commit, and not here.
  final bool indexNames;
  final bool indexed;

  /// Path -> names in it.
  late final Map<String, List<String>> _names = () {
    final Map<String, List<String>> out = <String, List<String>>{};
    void add(String path) {
      final int slash = path.lastIndexOf('/');
      (out[slash < 0 ? '.' : path.substring(0, slash)] ??= <String>[]).add(
        path.substring(slash + 1),
      );
    }

    files.keys.forEach(add);
    dirs.keys.where((String d) => d != '.').forEach(add);
    for (final List<String> n in out.values) {
      n.sort();
    }
    return out;
  }();

  List<String> namesIn(String dir) => _names[dir] ?? const <String>[];

  bool has(String path) => files.containsKey(path) || dirs.containsKey(path);

  /// The paths of every file, hashed.
  late final String allNames = _sha((files.keys.toList()..sort()).join('\n'));

  static Future<CheckoutContent?> readCheckout(String root, String tree) async {
    final String checkout = _normalRoot(Directory(root).absolute.path);
    final ProcessResult r = await Process.run(
      'git',
      <String>['-C', root, 'ls-tree', '-r', '-t', '-z', '--full-tree', tree],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (r.exitCode != 0) return null;
    final ProcessResult i = await Process.run(
      'git',
      <String>['ls-files', '-s', '-z'],
      workingDirectory: root,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (i.exitCode != 0) return null;
    return CheckoutContent.parse(
      '${r.stdout}',
      root: checkout,
      tree: tree,
      index: '${i.stdout}',
    );
  }

  /// [listing]: `git ls-tree -r -t -z`; [index]: `git ls-files -s -z`, null for
  /// that of a checkout of the tree.
  factory CheckoutContent.parse(
    String listing, {
    required String root,
    required String tree,
    String? index,
  }) {
    final Map<String, String> files = <String, String>{};
    final Map<String, String> dirs = <String, String>{'.': tree};
    for (final String e in listing.split('\x00')) {
      if (e.isEmpty) continue;
      final int tab = e.indexOf('\t');
      final List<String> head = e.substring(0, tab).split(' ');
      final String path = e.substring(tab + 1);
      if (head[1] == 'tree') {
        dirs[path] = head[2];
      } else {
        files[path] = '${head[0]} ${head[2]}';
      }
    }
    bool names = true;
    bool same = true;
    if (index != null) {
      int n = 0;
      for (final String e in index.split('\x00')) {
        if (e.isEmpty) continue;
        n++;
        final int tab = e.indexOf('\t');
        final String? there = files[e.substring(tab + 1)];
        if (there == null) names = false;
        // `<mode> <blob> <stage>`: a stage is a merge not done.
        if ('$there 0' != e.substring(0, tab)) same = false;
      }
      names = names && n == files.length;
      same = same && names;
    }
    return CheckoutContent(
      root: root,
      tree: tree,
      files: files,
      dirs: dirs,
      indexNames: names,
      indexed: same,
    );
  }

  /// The content of the blobs of [paths], as text.
  Future<Map<String, String>> texts(List<String> paths) async {
    if (paths.isEmpty) return const <String, String>{};
    final Uint8List all = await inStepProcesses((StepProcesses steps) async {
      final Process p = await steps.start('git', <String>[
        '-C',
        root,
        'cat-file',
        '--batch',
      ]);
      final Future<List<int>> err = p.stderr
          .expand((List<int> b) => b)
          .toList();
      final Future<BytesBuilder> out = p.stdout.fold(
        BytesBuilder(copy: false),
        (BytesBuilder b, List<int> chunk) => b..add(chunk),
      );
      for (final String path in paths) {
        p.stdin.writeln(files[path]!.split(' ').last);
      }
      await p.stdin.close();
      final Uint8List bytes = (await out).takeBytes();
      if (await p.exitCode != 0) {
        throw ProcessException(
          'git',
          const <String>['cat-file', '--batch'],
          utf8.decode(await err, allowMalformed: true),
          await p.exitCode,
        );
      }
      return bytes;
    });
    final Map<String, String> texts = <String, String>{};
    int at = 0;
    for (final String path in paths) {
      final int nl = all.indexOf(0x0A, at);
      final List<String> head = ascii
          .decode(Uint8List.sublistView(all, at, nl))
          .split(' ');
      if (head.length != 3) {
        throw FormatException('git cat-file --batch: ${head.join(' ')}');
      }
      final int size = int.parse(head[2]);
      texts[path] = utf8.decode(
        Uint8List.sublistView(all, nl + 1, nl + 1 + size),
        allowMalformed: true,
      );
      at = nl + 1 + size + 1;
    }
    return texts;
  }
}

/// What an untracked file of a checkout is made from: the questions whose
/// answers fix its content. Lock files, patches, pubspecs and the SDK are in
/// every key ([SuiteInputs.common]) and not repeated here.
typedef DerivedFrom = List<String> Function(SuiteInputs i, String path);

/// One line of [kDerivedFiles].
///
/// `renewed`: the runner itself (`dart test` and the Flutter tool, which run
/// inside what is recorded) holds what it finds there against its inputs before
/// a suite starts, and makes it anew when they differ. That it was there first,
/// or was not, says how warm the checkout was and nothing of the tree
/// ([SuiteInputs.observe]). What anybody else makes anew is not of this kind: a
/// suite that reads a stale one and then writes it over has read something no
/// tree says.
typedef DerivedFile = ({RegExp path, DerivedFrom from, bool renewed});

/// A directory of a pub package, as the start of a path in it.
const String _inPubPackage =
    r'^((?:packages|third_party|tool)/(?:[^/]+/)+|fushi/)?';

/// The untracked files a suite may read, and where each comes from. A look at
/// any other untracked file makes the suite unrememberable: whoever adds a
/// generated file adds its line here. A suite that found one missing asks the
/// same questions, and that it is missing still ([SuiteInputs._absent]).
///
/// The questions are [SuiteObservation]'s.
final List<DerivedFile> kDerivedFiles = <DerivedFile>[
  // tool/gen_i18n.dart (its stamp names the same inputs).
  (
    path: RegExp(r'^fushi/lib/i18n(/strings\.g\.dart)?$'),
    from: (SuiteInputs i, String p) => <String>[
      't:fushi/$kI18nSourceDir',
      for (final String f in kI18nGeneratorInputs)
        'b:${SuiteInputs._fold('fushi/$f')}',
    ],
    renewed: false,
  ),
  // tool/baked_secrets.dart: from the template beside it.
  (
    path: RegExp('^fushi/lib/.*${RegExp.escape(bakedSecretTargetSuffix)}\$'),
    from: (SuiteInputs i, String p) => <String>[
      'b:${p.substring(0, p.length - bakedSecretTargetSuffix.length)}'
          '$bakedSecretTemplateSuffix',
      'b:fushi/tool/baked_secrets.dart',
    ],
    renewed: false,
  ),
  // tool/native_libs.*: built from what tool/native_crates.py says goes into
  // the crate's key.
  (
    path: RegExp(r'^native/[^/]+/prebuilt(/|$)'),
    from: _crateSources,
    renewed: false,
  ),
  // What pub get, the patch linker and the SDK entry leave: the lock files,
  // pubspecs and patches.
  (
    path: RegExp(
      '$_inPubPackage'
      r'\.dart_tool'
      r'(/(package_config\.json|package_graph\.json|version|'
      r'fushi_flutter_root|fushi_patched(/.*)?|pub(/.*)?))?$',
    ),
    from: _resolution,
    renewed: false,
  ),
  // What pub get and the Flutter tool write into a platform's project from the
  // pubspecs; a link among them leads to a file that is asked for as well.
  (
    path: RegExp(
      r'(/[Ff]lutter/ephemeral(/.*)?|/\.flutter-plugins-dependencies'
      r'|/GeneratedPluginRegistrant\.(h|m|java|swift)|/Generated\.xcconfig'
      r'|/flutter_export_environment\.sh|/android/local\.properties)$',
    ),
    from: (SuiteInputs i, String p) => const <String>[],
    renewed: false,
  ),
  // Build hooks, whoever ran them (`dart test` for its whole workspace, the
  // Flutter tool in the package it tests): one of this repository is in every
  // key with what it reads ([kHookInputs]), a hosted package's is in the lock
  // file.
  (
    path: RegExp(
      '$_inPubPackage'
      r'(\.dart_tool/(hooks_runner|lib|native_assets\.yaml)'
      r'|build/(native_assets|shaderbundles))(/|$)',
    ),
    from: _resolution,
    renewed: true,
  ),
  // `dart test` and `dart run`: the program they run, compiled, and what the
  // compiler of an earlier run left to start the next one from.
  (
    path: RegExp(
      '$_inPubPackage'
      r'\.dart_tool/(dartdev(/(bin|tmp)(/.*)?)?|test(/incremental_kernel\..*)?)$',
    ),
    from: _compiledByDart,
    renewed: true,
  ),
  // Where the Flutter tool keeps the like: the directories, for who walks the
  // tree and sees their names. The files in them nobody reads but the tool.
  (
    path: RegExp(
      '$_inPubPackage'
      r'(\.dart_tool/flutter_build|build/test_cache(/build)?)$',
    ),
    from: _resolution,
    renewed: true,
  ),
  // The bundle `flutter test` makes of the declared assets.
  (
    path: RegExp(r'^(fushi|packages/[^/]+)/build(/unit_test_assets(/.*)?)?$'),
    from: _bundledAsset,
    renewed: false,
  ),
];

/// The resolution of the pub package [path] is in. Those of the workspace are
/// in every key; any other's are asked for.
List<String> _resolution(SuiteInputs i, String path) {
  final int at = path.indexOf(RegExp(r'(?<=^|/)(\.dart_tool|build)(/|$)'));
  final String dir = path.substring(0, at);
  if (dir.isEmpty || SuiteInputs._pubspec.hasMatch('${dir}pubspec.yaml')) {
    return const <String>[];
  }
  return <String>['b:${dir}pubspec.yaml', 'b:${dir}pubspec.lock'];
}

final RegExp _program = RegExp(r'/\.dart_tool/dartdev/bin/([^/]+)(/|$)');

/// A program of a hosted package is what the lock file says. One of this
/// repository is made of its sources, and nothing here says which.
List<String> _compiledByDart(SuiteInputs i, String path) {
  final String? package = _program.firstMatch('/$path')?.group(1);
  if (i._inRepo.containsKey(package)) {
    throw SuiteUnkeyed('untracked', '$path: a program of this repository');
  }
  return _resolution(i, path);
}

/// What the build hook of a package reads beyond what it imports. The Flutter
/// tool runs the hooks outside what is recorded, so a hook that is not here
/// leaves every suite without a key ([SuiteInputs.common]).
const Map<String, List<String>> kHookInputs = <String, List<String>>{
  // Compiled and listed by the app's hook.
  'fushi': <String>['t:fushi/shaders'],
};

/// Where the prebuilt binaries that are not in git are, and what each is.
const String _vendoredManifest = 'tool/vendored_binaries.json';

/// The binaries [manifest] (tool/vendored_binaries.json) names, and every
/// directory they make: tool/vendored_binaries.py puts there what has the hash
/// it says.
Set<String> _readVendored(String? manifest) {
  if (manifest == null) return const <String>{};
  final Object? j = jsonDecode(manifest);
  return <String>{
    for (final Object? f
        in (j! as Map<String, Object?>)['files']! as List<Object?>)
      if ((f! as Map<String, Object?>)['path'] case final String path)
        for (
          String p = path;
          p.contains('/');
          p = p.substring(0, p.lastIndexOf('/'))
        )
          p,
  };
}

List<String> _crateSources(SuiteInputs i, String path) {
  final String name = path.split('/')[1];
  final List<String>? sources = i._crates[name];
  if (sources == null || sources.isEmpty) {
    throw SuiteUnkeyed('untracked', '$path: nothing says what $name is of');
  }
  return <String>[
    for (final String p in sources)
      i.content.dirs.containsKey(p) ? 't:$p' : 'b:$p',
    // Who says so, and what every crate is built with.
    'b:$_crateRegistry',
    'b:$_crateRules',
    'b:rust-toolchain.toml',
    't:.cargo',
  ];
}

const String _crateRegistry = 'native/crates.json';
const String _crateRules = 'tool/native_crates.py';
final RegExp _crateManifest = RegExp(r'^native/[^/]+/Cargo\.toml$');

/// Crate -> the paths its libraries are built from, as native_crates.py, the
/// one that decides whether they have to be built again, has it for this tree
/// (`paths <crate>`); empty when it cannot be asked. [cache] remembers its
/// answers by what it reads.
Future<Map<String, List<String>>> _readCrates(
  CheckoutContent c,
  File? cache,
) async {
  final List<String> read = <String>[
    for (final String f in c.files.keys)
      if (f == _crateRegistry || f == _crateRules || _crateManifest.hasMatch(f))
        f,
  ];
  if (!read.contains(_crateRegistry) || !read.contains(_crateRules)) {
    return const <String, List<String>>{};
  }
  final String key = _sha(
    <String>[for (final String f in read) '$f ${c.files[f]}'].join('\n'),
  );
  Map<String, List<String>>? known(Object? j) => j is! Map<String, Object?>
      ? null
      : <String, List<String>>{
          for (final MapEntry<String, Object?> e in j.entries)
            e.key: (e.value! as List<Object?>).cast<String>().toList(),
        };
  Map<String, Object?> all = <String, Object?>{};
  try {
    all = jsonDecode(cache!.readAsStringSync()) as Map<String, Object?>;
    if (known(all[key]) case final Map<String, List<String>> k) return k;
  } on Object {
    // None yet, or not one.
  }
  // Asked of the tree, which the checkout may have moved on from.
  final Map<String, String> texts = await c.texts(read);
  final Directory at = Directory.systemTemp.createTempSync('suite_crates_');
  final Map<String, List<String>> out = <String, List<String>>{};
  try {
    texts.forEach((String path, String text) {
      File('${at.path}/$path')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
    });
    final Object? registry = jsonDecode(texts[_crateRegistry]!);
    for (final Object? e
        in (registry! as Map<String, Object?>)['crates']! as List<Object?>) {
      final String name = (e! as Map<String, Object?>)['name']! as String;
      final List<String>? paths = await _cratePaths(
        '${at.path}/$_crateRules',
        name,
      );
      if (paths == null) return const <String, List<String>>{};
      out[name] = paths;
    }
  } finally {
    at.deleteSync(recursive: true);
  }
  if (cache != null) {
    // The trees in use, not every one there was.
    _writeJson(cache, <String, Object?>{
      for (final MapEntry<String, Object?> e in all.entries.skip(
        all.length > 30 ? all.length - 30 : 0,
      ))
        e.key: e.value,
      key: out,
    });
  }
  return out;
}

Future<List<String>?> _cratePaths(String script, String crate) async {
  for (final String python in const <String>['python3', 'python']) {
    try {
      final ProcessResult r = await Process.run(python, <String>[
        script,
        'paths',
        crate,
      ], stdoutEncoding: utf8);
      if (r.exitCode == 0) {
        return <String>[
          for (final String l in const LineSplitter().convert('${r.stdout}'))
            if (l.isNotEmpty) l,
        ];
      }
    } on ProcessException {
      // Not by this name.
    }
  }
  return null;
}

final RegExp _bundle = RegExp(r'^(.+?)/build/unit_test_assets(?:/(.+))?$');

/// What the Flutter tool writes into every bundle itself: of the pubspecs,
/// which are in every key, and of what is named here.
List<String>? _writtenByTool(SuiteInputs i, String package, String name) =>
    switch (name) {
      'AssetManifest.bin' => <String>['i:$package'],
      'NOTICES.Z' => i._licenses,
      'FontManifest.json' || 'NativeAssetsManifest.json' => const <String>[],
      _ => null,
    };

List<String> _bundledAsset(SuiteInputs i, String path) {
  final RegExpMatch? m = _bundle.firstMatch(path);
  if (m == null) return const <String>[];
  if (_writtenByTool(i, m.group(1)!, m.group(2) ?? '')
      case final List<String> q) {
    return q;
  }
  final String asset = 'a:$path';
  if (const <String>{'-', 'there'}.contains(i.answer(asset))) {
    throw SuiteUnkeyed('untracked', '$path: no pubspec puts it there');
  }
  return <String>[asset];
}

/// Questions about a tree and the digest of their answers.
///
/// A question is `<letter>:<path>`:
///   b  the content of a file      t  everything in a directory
///   l  the names in a directory   m  that nothing is there
///   e  that a directory is there  f  that a file is there
///   a  what an asset bundle has at that path of it (suite_assets.dart): the
///      file it comes from, the names in a directory, or nothing
///   i  the asset manifest of a package's bundle
///   c  where each asset a package declares is found, if at all
/// and alone `g`, the names in git's index, and `x`, all it holds: where that is
/// not the tree, no suite that asked is remembered or answered for.
class SuiteObservation {
  const SuiteObservation(this.questions, this.digest);

  final List<String> questions;
  final String digest;
}

/// The answers of one tree, and what the suites of one run depend on.
class SuiteInputs {
  SuiteInputs._(
    this.content,
    this._packages,
    this._outside,
    this._edges,
    this._crates,
    this._assets,
    this._dependencies,
    this._inRepo,
    this._vendored,
  );

  final CheckoutContent content;

  /// Package -> its lib directory in the checkout; none for one outside.
  final Map<String, String> _packages;

  /// Every package the tree has a pubspec of, by name -> its lib directory:
  /// also those with a resolution of their own (`packages/fushi_lints`), which
  /// [_packages] does not know. Null: more than one has the name.
  final Map<String, String?> _inRepo;

  /// The binaries of tool/vendored_binaries.json and the directories they make.
  final Set<String> _vendored;

  /// The packages whose lock entry or patch says it all.
  final Set<String> _outside;

  /// Blob -> directive URIs, null when they could not be read.
  final Map<String, List<String>?> _edges;

  /// Crate -> what it is built from ([_readCrates]).
  final Map<String, List<String>> _crates;

  /// Directory of a package -> what its pubspec declares, null when that could
  /// not be read.
  final Map<String, DeclaredAssets?> _assets;

  /// Package -> those it depends on, its dev dependencies apart; null when the
  /// package graph could not be read.
  final Map<String, ({List<String> all, List<String> dev})>? _dependencies;

  String _rootOf(String package) {
    final String lib = _packages[package]!;
    final int slash = lib.lastIndexOf('/');
    return slash < 0 ? '.' : lib.substring(0, slash);
  }

  final Map<String, String> _answers = <String, String>{};

  /// Reads [tree] of the checkout [root]. [edgeCache] remembers the directives
  /// of every blob seen. Null when git or the package config cannot say.
  static Future<SuiteInputs?> openCheckout(
    String root,
    String tree, {
    File? edgeCache,
  }) async {
    final CheckoutContent? c = await CheckoutContent.readCheckout(root, tree);
    if (c == null) return null;
    return SuiteInputs.of(c, edgeCache: edgeCache);
  }

  /// These packages, imports and crates over the files of [other]: for asking
  /// what would be if one of them were not there.
  SuiteInputs on(CheckoutContent other) => SuiteInputs._(
    other,
    _packages,
    _outside,
    _edges,
    _crates,
    _assets,
    _dependencies,
    _inRepo,
    _vendored,
  );

  /// Workspace packages inside the checkout: package name -> lib directory
  /// relative to the checkout.
  Map<String, String> get workspacePackages =>
      Map<String, String>.unmodifiable(_packages);

  static Future<SuiteInputs?> of(CheckoutContent c, {File? edgeCache}) async {
    final String rootBase = c.root.endsWith('/')
        ? c.root.substring(0, c.root.length - 1)
        : c.root;
    final TestPackageTable? table = testPackageTable('$rootBase/fushi');
    if (table == null) return null;
    final Map<String, String> libs = table.libs;
    final Map<String, List<String>?> edges = _readEdges(edgeCache);
    final List<String> unread = <String>[
      for (final MapEntry<String, String> f in c.files.entries)
        if (_dart(f.key, f.value) && !edges.containsKey(_blob(f.value))) f.key,
    ];
    if (unread.isNotEmpty) {
      final Map<String, String> texts = await c.texts(unread);
      for (final String path in unread) {
        final ({List<String> uris, bool complete, bool cut}) d =
            dartDirectiveUris(texts[path]!);
        edges[_blob(c.files[path]!)] = d.cut ? null : d.uris;
      }
      if (edgeCache != null) _writeEdges(edgeCache, edges, c);
    }
    final Map<String, String> inside = <String, String>{
      for (final MapEntry<String, String> l in libs.entries)
        if (_relInCheckout(l.value, c.root) case final String rel
            when rel.isNotEmpty &&
                !rel.startsWith('.dart_tool/') &&
                !rel.contains('/.dart_tool/'))
          l.key: rel,
    };
    final List<String> pubspecs = <String>{
      for (final String lib in inside.values)
        if (lib.contains('/'))
          '${lib.substring(0, lib.lastIndexOf('/'))}/pubspec.yaml',
    }.where(c.files.containsKey).toList();
    final List<String> everyPubspec = <String>[
      for (final MapEntry<String, String> f in c.files.entries)
        if (f.key.endsWith('/pubspec.yaml') && f.value.startsWith('100')) f.key,
    ];
    final Map<String, String> texts = await c.texts(
      <String>{
        ...pubspecs,
        ...everyPubspec,
        if (c.files.containsKey(_vendoredManifest)) _vendoredManifest,
      }.toList(),
    );
    final Map<String, String?> inRepo = <String, String?>{};
    for (final String path in everyPubspec) {
      final String? name = _packageName.firstMatch(texts[path]!)?.group(1);
      if (name == null) continue;
      inRepo[name] = inRepo.containsKey(name)
          ? null
          : '${path.substring(0, path.lastIndexOf('/'))}/lib';
    }
    final Map<String, DeclaredAssets?> assets = <String, DeclaredAssets?>{};
    for (final String path in pubspecs) {
      final String text = texts[path]!;
      final String root = path.substring(0, path.lastIndexOf('/'));
      try {
        assets[root] = DeclaredAssets.parse(text);
      } on Exception {
        // Of a kind not known, or no yaml.
        assets[root] = null;
      }
    }
    return SuiteInputs._(
      c,
      inside,
      libs.keys.where((String p) => !inside.containsKey(p)).toSet(),
      edges,
      await _readCrates(
        c,
        edgeCache == null
            ? null
            : File('${edgeCache.parent.path}/$kSuiteCratesFile'),
      ),
      assets,
      _readGraph(File('${table.workspace}/.dart_tool/package_graph.json')),
      inRepo,
      _readVendored(texts[_vendoredManifest]),
    );
  }

  static final RegExp _packageName = RegExp(r'^name:\s*(\w+)', multiLine: true);

  /// pub's package graph, which follows from the pubspecs and the lock file.
  static Map<String, ({List<String> all, List<String> dev})>? _readGraph(
    File file,
  ) {
    try {
      final Object? j = jsonDecode(file.readAsStringSync());
      List<String> list(Object? v) =>
          (v as List<Object?>? ?? const <Object?>[]).cast<String>().toList();
      return <String, ({List<String> all, List<String> dev})>{
        for (final Object? p
            in (j! as Map<String, Object?>)['packages']! as List<Object?>)
          if (p
              case final Map<String, Object?> m && {'name': final String name})
            name: (
              all: list(m['dependencies']),
              dev: list(m['devDependencies']),
            ),
      };
    } on Object {
      return null;
    }
  }

  static String _blob(String entry) => entry.substring(entry.indexOf(' ') + 1);
  static bool _dart(String path, String entry) =>
      path.endsWith('.dart') && !entry.startsWith('160000');

  // --------------------------------------------------------------- answers

  /// The answer of this tree to [question].
  String answer(String question) => _answers[question] ??= _ask(question);

  String _ask(String question) {
    if (question == 'g') return content.indexNames ? content.allNames : '?';
    if (question == 'x') return content.indexed ? content.tree : '?';
    final String path = question.substring(2);
    switch (question[0]) {
      case 'b':
        return content.files[path] ?? '-';
      case 't':
        return content.dirs[path] ?? '-';
      case 'l':
        return content.dirs.containsKey(path)
            ? _sha(content.namesIn(path).join('\n'))
            : '-';
      case 'e':
        return content.dirs.containsKey(path) ? 'there' : '-';
      case 'f':
        return content.files.containsKey(path) ? 'there' : '-';
      case 'm':
        // An untracked file counts as well: it is there for the suite.
        if (content.has(path)) return 'there';
        return FileSystemEntity.typeSync('${content.root}/$path') ==
                FileSystemEntityType.notFound
            ? '-'
            : 'there';
      case 'a':
        final RegExpMatch m = _bundle.firstMatch(path)!;
        return _inBundle(m.group(1)!, m.group(2) ?? '');
      case 'i':
        final Map<String, List<String>> all = bundleOf(path).manifest;
        return _sha(
          (<String>[
            for (final MapEntry<String, List<String>> e in all.entries)
              '${e.key}: ${(e.value.toList()..sort()).join(' ')}',
          ]..sort()).join('\n'),
        );
      case 'c':
        return _sha(
          placedAssets(path).map((PlacedAsset p) => p.state).join('\n'),
        );
    }
    throw ArgumentError.value(question, 'question');
  }

  String digest(Iterable<String> questions) {
    final StringBuffer b = StringBuffer();
    for (final String q in questions) {
      b
        ..write(q)
        ..write('\x00')
        ..write(answer(q))
        ..write('\n');
    }
    return _sha(b.toString());
  }

  bool holds(SuiteObservation o) => digest(o.questions) == o.digest;

  // -------------------------------------------------------------- compiled

  final Map<String, int> _index = <String, int>{};
  final Map<String, int> _low = <String, int>{};
  final Map<String, _Component> _componentOf = <String, _Component>{};
  final List<String> _stack = <String>[];
  final Set<String> _onStack = <String>{};
  final Map<String, List<String>> _targets = <String, List<String>>{};

  /// The hash of everything [roots] (repository paths) compile, themselves
  /// included: contents and paths, over every import, export and part, each
  /// branch of a conditional one among them. Throws [SuiteUnkeyed] when it
  /// cannot be told: an untracked file of unknown origin, one whose directives
  /// cannot be read, one that names a file in a way not known here.
  String compiled(Iterable<String> roots) {
    final List<String> parts = <String>[];
    for (final String r in roots) {
      final _Component c = _componentOf[r] ?? _walk(r);
      if (c.unknown case final String u) {
        throw SuiteUnkeyed('source', u);
      }
      parts.add('$r ${c.hash}');
    }
    return _sha((parts..sort()).join('\n'));
  }

  /// The files [root] compiles.
  Set<String> closure(String root) {
    final Set<String> seen = <String>{root};
    final List<String> todo = <String>[root];
    while (todo.isNotEmpty) {
      for (final String t in _targetsOf(todo.removeLast())) {
        if (seen.add(t)) todo.add(t);
      }
    }
    return seen;
  }

  List<String> _targetsOf(String path) => _targets.putIfAbsent(path, () {
    final List<String>? uris = _urisOf(path);
    if (uris == null) {
      _untold[path] = 'its directives cannot be read';
      return const <String>[];
    }
    final List<String> out = <String>[];
    for (final String uri in uris) {
      final String? t = _resolve(path, uri);
      if (t != null) {
        out.add(t);
      } else if (!_elsewhere(uri)) {
        _untold[path] = 'it names $uri';
      }
    }
    return out;
  });

  /// Files whose imports cannot be told, and why.
  final Map<String, String> _untold = <String, String>{};

  /// The URIs in the directives of [path]; null when they cannot be read.
  List<String>? _urisOf(String path) {
    if (!path.endsWith('.dart')) return const <String>[];
    final String? entry = content.files[path];
    if (entry != null) {
      // A link says where, not what.
      return entry.startsWith('100') ? _edges[_blob(entry)] : null;
    }
    // A generated one: what it is made from does not say what it imports.
    if (!_isDerived(path)) return const <String>[];
    final ({List<String> uris, bool cut})? made = directivesOfFile(
      '${content.root}/$path',
    );
    return made == null
        ? const <String>[]
        : made.cut
        ? null
        : made.uris;
  }

  /// Whether [uri], which leads to no file of the checkout, needs none: the
  /// SDK, or a package that is in every key.
  bool _elsewhere(String uri) {
    if (uri.startsWith('dart:')) return true;
    if (!uri.startsWith('package:')) return false;
    final int slash = uri.indexOf('/');
    if (slash < 0) return false;
    final String package = uri.substring('package:'.length, slash);
    // One nobody knows does not compile; when it comes, a pubspec changed.
    return !_packages.containsKey(package) &&
        // Of several with the name, a resolution that knows it means none.
        (_inRepo[package] == null &&
            (_outside.contains(package) || !_inRepo.containsKey(package)));
  }

  String? _resolve(String from, String uri) {
    if (uri.startsWith('package:')) {
      final int slash = uri.indexOf('/');
      if (slash < 0 || uri.contains('%')) return null;
      final String package = uri.substring('package:'.length, slash);
      final String? lib = _packages[package] ?? _inRepo[package];
      return lib == null ? null : _fold('$lib/${uri.substring(slash + 1)}');
    }
    if (uri.contains(RegExp(r'[:%\\]')) || uri.startsWith('/')) return null;
    final int dir = from.lastIndexOf('/');
    return _fold(dir < 0 ? uri : '${from.substring(0, dir)}/$uri');
  }

  /// `.` / `..` folded; null for a path that leaves the checkout.
  static String? _fold(String path) {
    final List<String> out = <String>[];
    for (final String s in path.split('/')) {
      if (s.isEmpty || s == '.') continue;
      if (s == '..') {
        if (out.isEmpty) return null;
        out.removeLast();
      } else {
        out.add(s);
      }
    }
    return out.join('/');
  }

  /// What [path] itself adds: its content, or what it is made from; [unknown]
  /// when it is there and nobody knows from what, or what it imports.
  ({String value, String? unknown}) _own(String path) {
    _targetsOf(path);
    if (_untold[path] case final String why) {
      return (value: '-', unknown: '$path: $why');
    }
    final String? entry = content.files[path];
    if (entry != null) return (value: entry, unknown: null);
    if (_isDerived(path)) {
      return (value: digest(_derived(path)), unknown: null);
    }
    return (value: '-', unknown: answer('m:$path') == '-' ? null : path);
  }

  /// Tarjan's strongly connected components, without recursion: import cycles
  /// are common, and what a cycle compiles is one thing.
  _Component _walk(String root) {
    final List<({String path, int next})> frames =
        <({String path, int next})>[];
    void enter(String p) {
      _index[p] = _low[p] = _index.length;
      _stack.add(p);
      _onStack.add(p);
      frames.add((path: p, next: 0));
    }

    int min(int a, int b) => a < b ? a : b;
    enter(root);
    while (frames.isNotEmpty) {
      final ({String path, int next}) f = frames.removeLast();
      final List<String> targets = _targetsOf(f.path);
      if (f.next < targets.length) {
        frames.add((path: f.path, next: f.next + 1));
        final String t = targets[f.next];
        if (!_index.containsKey(t)) {
          enter(t);
        } else if (_onStack.contains(t)) {
          _low[f.path] = min(_low[f.path]!, _index[t]!);
        }
        continue;
      }
      if (_low[f.path] == _index[f.path]) _close(f.path);
      if (frames.isNotEmpty) {
        final String up = frames.last.path;
        _low[up] = min(_low[up]!, _low[f.path]!);
      }
    }
    return _componentOf[root]!;
  }

  void _close(String top) {
    final List<String> members = <String>[];
    while (true) {
      final String m = _stack.removeLast();
      _onStack.remove(m);
      members.add(m);
      if (m == top) break;
    }
    members.sort();
    final Set<String> inside = members.toSet();
    final Set<String> children = <String>{};
    final StringBuffer b = StringBuffer();
    String? unknown;
    for (final String m in members) {
      final ({String value, String? unknown}) own = _own(m);
      unknown ??= own.unknown;
      b
        ..write(m)
        ..write('\x00')
        ..write(own.value)
        ..write('\n');
      for (final String t in _targetsOf(m)) {
        if (inside.contains(t)) continue;
        final _Component c = _componentOf[t]!;
        unknown ??= c.unknown;
        children.add(c.hash);
      }
    }
    b.writeAll(children.toList()..sort(), '\n');
    final _Component c = _Component(_sha(b.toString()), unknown);
    for (final String m in members) {
      _componentOf[m] = c;
    }
  }

  // ---------------------------------------------------------------- common

  List<String> get _commonQuestions => <String>[
    'b:fushi/.fvmrc',
    't:ci/patches',
    'b:fushi/tool/patched_pub.dart',
    'b:pubspec.lock',
    'b:pubspec.yaml',
    'b:dart_test.yaml',
    for (final String root in _hookPackages)
      ...kHookInputs[root] ??
          (throw SuiteUnkeyed(
            'hook',
            '$root/hook: kHookInputs does not say what it reads',
          )),
    'b:$kSuiteReadsScript',
    'b:fushi/tool/test_flow/suite_reads.c',
    for (final String f in content.files.keys)
      if (_pubspec.hasMatch(f)) 'b:$f',
    ..._bundleParts,
  ];

  static final RegExp _hook = RegExp(r'^(.+)/hook/(build|link)\.dart$');

  late final List<String> _hookRoots = <String>[
    for (final String f in content.files.keys)
      if (_hook.firstMatch(f)?.group(1) case final String root
          when content.files.containsKey('$root/pubspec.yaml'))
        f,
  ]..sort();

  Set<String> get _hookPackages => <String>{
    for (final String f in _hookRoots) _hook.firstMatch(f)!.group(1)!,
  };

  /// What every suite of a run depends on that no single one shows: the SDK
  /// and its patches, the resolved packages, what the hooks and the asset
  /// bundle are made from (a failure there fails every suite), the package's
  /// own test configuration, and the recorder whose word the observations are.
  /// Throws [SuiteUnkeyed] when that cannot be told.
  late final String common = _sha(
    '${digest(_commonQuestions)}\n${compiled(_hookRoots)}',
  );

  // --------------------------------------------------------------- changes

  /// Repository paths (or concise input labels when no file path applies) that
  /// differ between this tree and [other] for [package]/[suite], covering its
  /// compiled closure, run-wide [common] inputs, and (when given) [observation].
  List<String> changedBetween(
    SuiteInputs other, {
    required String package,
    required String suite,
    SuiteObservation? observation,
  }) {
    final Set<String> changed = <String>{};
    final List<String> rootsBefore = rootsOf(package, suite);
    final List<String> rootsAfter = other.rootsOf(package, suite);
    if (compiled(rootsBefore) != other.compiled(rootsAfter)) {
      _diffCompiled(other, rootsBefore, rootsAfter, into: changed);
    }
    if (common != other.common) {
      _diffQuestions(other, <String>{
        ..._commonQuestions,
        ...other._commonQuestions,
      }, into: changed);
      if (compiled(_hookRoots) != other.compiled(other._hookRoots)) {
        _diffCompiled(other, _hookRoots, other._hookRoots, into: changed);
      }
    }
    if (observation != null && !other.holds(observation)) {
      _diffQuestions(
        other,
        observation.questions,
        into: changed,
        fromObservation: true,
      );
    }
    if (changed.isEmpty) {
      if (!_sameMap(_packages, other._packages)) {
        changed.add('.dart_tool/package_config.json');
      } else if (!_sameGraph(_dependencies, other._dependencies)) {
        changed.add('.dart_tool/package_graph.json');
      } else if (content.tree != other.content.tree) {
        final List<String> diffs = _diffFiles(other);
        if (diffs.isNotEmpty) {
          changed.addAll(diffs);
        } else {
          changed.add('tree ${content.tree} -> ${other.content.tree}');
        }
      }
    }
    return changed.toList()..sort();
  }

  void _diffCompiled(
    SuiteInputs other,
    Iterable<String> beforeRoots,
    Iterable<String> afterRoots, {
    required Set<String> into,
  }) {
    final Set<String> files = <String>{
      for (final String r in beforeRoots) ...closure(r),
      for (final String r in afterRoots) ...other.closure(r),
    };
    for (final String path in files) {
      final String? beforeEntry = content.files[path];
      final String? afterEntry = other.content.files[path];
      if (beforeEntry != afterEntry) {
        into.add(path);
        continue;
      }
      if (beforeEntry == null) {
        if (_isDerived(path)) {
          final Set<String> qs = <String>{
            ..._derived(path),
            ...other._derived(path),
          };
          final int beforeCount = into.length;
          _diffQuestions(other, qs, into: into);
          if (into.length == beforeCount &&
              !_sameStrings(_urisOf(path), other._urisOf(path))) {
            into.add(path);
          }
        } else if (answer('m:$path') != other.answer('m:$path')) {
          into.add(path);
        }
      }
    }
  }

  void _diffQuestions(
    SuiteInputs other,
    Iterable<String> questions, {
    required Set<String> into,
    bool fromObservation = false,
  }) {
    for (final String q in questions) {
      String? beforeAns;
      String? afterAns;
      try {
        beforeAns = answer(q);
      } on SuiteUnkeyed {
        beforeAns = null;
      }
      try {
        afterAns = other.answer(q);
      } on SuiteUnkeyed {
        afterAns = null;
      }
      if (fromObservation && beforeAns == 'there' && 'ma'.contains(q[0])) {
        // observe() committed to '-' for paths the run saw as missing.
        beforeAns = '-';
      }
      if (beforeAns == afterAns) continue;
      _recordChangedQuestion(other, q, into: into);
    }
  }

  void _recordChangedQuestion(
    SuiteInputs other,
    String q, {
    required Set<String> into,
  }) {
    if (q == 'g' || q == 'x') {
      final List<String> diffs = _diffFiles(other);
      if (diffs.isNotEmpty) {
        into.addAll(diffs);
      } else {
        into.add('git index');
      }
      return;
    }
    final String path = q.substring(2);
    switch (q[0]) {
      case 'b' || 'f' || 'e' || 'm':
        into.add(path);
      case 't':
        final List<String> diffs = _diffDir(other, path);
        if (diffs.isNotEmpty) {
          into.addAll(diffs);
        } else {
          into.add(path);
        }
      case 'l':
        final Set<String> beforeNames = content.namesIn(path).toSet();
        final Set<String> afterNames = other.content.namesIn(path).toSet();
        final Set<String> diffNames = <String>{
          ...beforeNames.difference(afterNames),
          ...afterNames.difference(beforeNames),
        };
        if (diffNames.isNotEmpty) {
          for (final String name in diffNames) {
            into.add(path == '.' ? name : '$path/$name');
          }
        } else {
          into.add(path);
        }
      case 'a':
        final RegExpMatch? m = _bundle.firstMatch(path);
        if (m == null) {
          into.add(path);
          return;
        }
        final String pkg = m.group(1)!;
        final String name = m.group(2) ?? '';
        PlannedBundle? b1;
        PlannedBundle? b2;
        try {
          b1 = bundleOf(pkg);
        } on SuiteUnkeyed {
          b1 = null;
        }
        try {
          b2 = other.bundleOf(pkg);
        } on SuiteUnkeyed {
          b2 = null;
        }
        final String? src1 = b1?.files[name];
        final String? src2 = b2?.files[name];
        if (src1 != null || src2 != null) {
          if (src1 != null) into.add(src1);
          if (src2 != null) into.add(src2);
          return;
        }
        final Set<String> n1 = b1?.names[name] ?? const <String>{};
        final Set<String> n2 = b2?.names[name] ?? const <String>{};
        final Set<String> diffNames = <String>{
          ...n1.difference(n2),
          ...n2.difference(n1),
        };
        if (diffNames.isNotEmpty) {
          for (final String child in diffNames) {
            final String full = name.isEmpty ? child : '$name/$child';
            into.add(b2?.files[full] ?? b1?.files[full] ?? '$pkg/$full');
          }
          return;
        }
        into.add(path);
      case 'i':
        try {
          final PlannedBundle b1 = bundleOf(path);
          final PlannedBundle b2 = other.bundleOf(path);
          final Set<String> keys = <String>{...b1.files.keys, ...b2.files.keys};
          final int beforeCount = into.length;
          for (final String k in keys) {
            if (b1.files[k] != b2.files[k]) {
              if (b1.files[k] != null) into.add(b1.files[k]!);
              if (b2.files[k] != null) into.add(b2.files[k]!);
            }
          }
          if (into.length == beforeCount) into.add('$path/pubspec.yaml');
        } on SuiteUnkeyed {
          into.add('$path/pubspec.yaml');
        }
      case 'c':
        try {
          final Map<String, PlacedAsset> p1 = <String, PlacedAsset>{
            for (final PlacedAsset p in placedAssets(path)) p.state: p,
          };
          final Map<String, PlacedAsset> p2 = <String, PlacedAsset>{
            for (final PlacedAsset p in other.placedAssets(path)) p.state: p,
          };
          final int beforeCount = into.length;
          for (final String s in <String>{
            ...p1.keys.toSet().difference(p2.keys.toSet()),
            ...p2.keys.toSet().difference(p1.keys.toSet()),
          }) {
            final PlacedAsset p = p2[s] ?? p1[s]!;
            into.add(p.source ?? '$path/${p.declared.uri.path}');
          }
          if (into.length == beforeCount) into.add('$path/pubspec.yaml');
        } on SuiteUnkeyed {
          into.add('$path/pubspec.yaml');
        }
      default:
        into.add(path);
    }
  }

  List<String> _diffDir(SuiteInputs other, String dir) {
    final String prefix = dir == '.' ? '' : '$dir/';
    final Set<String> paths = <String>{
      for (final String p in content.files.keys)
        if (prefix.isEmpty || p.startsWith(prefix)) p,
      for (final String p in other.content.files.keys)
        if (prefix.isEmpty || p.startsWith(prefix)) p,
    };
    return <String>[
      for (final String p in paths)
        if (content.files[p] != other.content.files[p]) p,
    ]..sort();
  }

  List<String> _diffFiles(SuiteInputs other) => _diffDir(other, '.');

  static bool _sameStrings(List<String>? a, List<String>? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null || a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _sameMap(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final MapEntry<String, String> e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  static bool _sameGraph(
    Map<String, ({List<String> all, List<String> dev})>? a,
    Map<String, ({List<String> all, List<String> dev})>? b,
  ) {
    if (identical(a, b)) return true;
    if (a == null || b == null || a.length != b.length) return false;
    for (final MapEntry<String, ({List<String> all, List<String> dev})> e
        in a.entries) {
      final ({List<String> all, List<String> dev})? other = b[e.key];
      if (other == null ||
          !_sameStrings(e.value.all, other.all) ||
          !_sameStrings(e.value.dev, other.dev)) {
        return false;
      }
    }
    return true;
  }

  // ---------------------------------------------------------------- bundle

  late final BundleRules _rules = BundleRules(
    isFile: (String path) {
      if (_plain(path)) return true;
      if (content.has(path)) return false;
      // Something above it that is no directory: what is there is elsewhere.
      _above(path).forEach(_plain);
      return _isDerived(path);
    },
    isDirectory: content.dirs.containsKey,
    namesIn: content.namesIn,
    libOf: (String package) => _packages[package],
    isOutside: _outside.contains,
  );

  /// Whether [path] is a file of the tree. What a link leads to, or a submodule
  /// holds, the tree does not say.
  bool _plain(String path) {
    final String? entry = content.files[path];
    if (entry != null && !entry.startsWith('100')) {
      throw SuiteUnkeyed('assets', '$path is a link');
    }
    return entry != null;
  }

  /// What the package in [root] declares, as far as it is in a bundle of its
  /// own or, with [dependency], its name, in another's.
  List<PlacedAsset> placedAssets(String root, {String? dependency}) {
    final DeclaredAssets? d = _assets[root];
    if (d == null) throw SuiteUnkeyed('pubspec', '$root/pubspec.yaml: assets');
    try {
      return _rules.place(root, d, dependency: dependency);
    } on FormatException catch (e) {
      throw SuiteUnkeyed('pubspec', '$root/pubspec.yaml: ${e.message}');
    }
  }

  /// What the package in [root] puts into `FontManifest.json`.
  List<PlannedFont> placedFonts(String root, {String? dependency}) {
    final DeclaredAssets? d = _assets[root];
    if (d == null) throw SuiteUnkeyed('pubspec', '$root/pubspec.yaml: assets');
    try {
      return _rules.placeFonts(root, d, dependency: dependency);
    } on FormatException catch (e) {
      throw SuiteUnkeyed('pubspec', '$root/pubspec.yaml: ${e.message}');
    }
  }

  final Map<String, PlannedBundle> _bundles = <String, PlannedBundle>{};

  /// The bundle `flutter test` makes for the package in [root]: of what it
  /// declares and what every package it needs does, dev dependencies of its own
  /// among them.
  PlannedBundle bundleOf(String root) => _bundles[root] ??= () {
    final Map<String, String> at = <String, String>{
      for (final String p in _packages.keys) p: _rootOf(p),
    };
    final String? name = at.keys.where((String p) => at[p] == root).firstOrNull;
    final ({List<String> all, List<String> dev})? own = _dependencies?[name];
    if (name == null || own == null) {
      throw SuiteUnkeyed('assets', '$root: no package graph names it');
    }
    final Set<String> needs = <String>{name};
    final List<String> todo = <String>[...own.all, ...own.dev];
    while (todo.isNotEmpty) {
      final String p = todo.removeLast();
      if (needs.add(p)) todo.addAll(_dependencies![p]?.all ?? <String>[]);
    }
    return PlannedBundle(
      <PlacedAsset>[
        ...placedAssets(root),
        for (final String p in needs)
          if (p != name && _assets.containsKey(at[p]))
            ...placedAssets(at[p]!, dependency: p),
      ],
      fonts: <PlannedFont>[
        ...placedFonts(root),
        for (final String p in needs)
          if (p != name && _assets.containsKey(at[p]))
            ...placedFonts(at[p]!, dependency: p),
      ],
    );
  }();

  /// Why [files], the manifests of the bundle [package] ran with
  /// (`<package>/AssetManifest.bin`, `<package>/FontManifest.json` -> bytes,
  /// null for one that was not there), are not those this tree makes
  /// ([bundleOf]); null when they are. A manifest [files] does not speak of is
  /// not known to be right.
  ///
  /// flutter_tools (`_needsRebuild`) leaves the bundle as it is when a file of a
  /// declared directory or a resolution variant goes, or a dependency's pubspec
  /// changes: a suite that passed against that one says nothing about this tree.
  String? bundleMismatch(String package, Map<String, Uint8List?> files) {
    final PlannedBundle planned = bundleOf(package);
    final Uint8List? manifest = files['$package/$_assetManifestFile'];
    if (manifest == null) return 'no $_assetManifestFile of $package on record';
    final Map<String, List<String>> made;
    try {
      made = decodeAssetManifestBin(manifest);
    } on FormatException catch (e) {
      return '$package/$_assetManifestFile: ${e.message}';
    }
    if (planned.manifestMismatch(made, isOutside: _outside.contains)
        case final String why) {
      return why;
    }
    final Uint8List? fonts = files['$package/$_fontManifestFile'];
    if (fonts == null) return 'no $_fontManifestFile of $package on record';
    try {
      return planned.fontManifestMismatch(
        utf8.decode(fonts),
        isOutside: _outside.contains,
      );
    } on FormatException catch (e) {
      return '$package/$_fontManifestFile: ${e.message}';
    }
  }

  /// What the bundle of the package in [root] has under [name], as it is
  /// spelled there; empty for the bundle itself.
  String _inBundle(String root, String name) {
    final PlannedBundle b = bundleOf(root);
    if (b.files[name] case final String source) {
      return '$source ${content.files[source] ?? digest(_derived(source))}';
    }
    // What the SDK and the packages outside add to it is in every key.
    if (b.names[name] case final Set<String> names) {
      return _sha((names.toList()..sort()).join('\n'));
    }
    if (name.isEmpty) return 'empty';
    if (sdkAssets(material: _assets[root]!.material).contains(name)) {
      return 'of the SDK';
    }
    final List<String> s = name.split('/');
    if (s.first == 'packages' && (s.length == 1 || _outside.contains(s[1]))) {
      return 'outside';
    }
    // An untracked file may be one of a directory that is declared.
    final List<String> sources = <String>[];
    try {
      final List<String> d = s.map(Uri.decodeComponent).toList();
      sources.add('$root/${d.join('/')}');
      if (s.first == 'packages' && _packages.containsKey(d[1])) {
        final String rest = d.skip(2).join('/');
        sources.addAll(<String>[
          '${_rootOf(d[1])}/$rest',
          '${_packages[d[1]]}/$rest',
        ]);
      }
    } on ArgumentError {
      // No name the tool writes.
    }
    return sources.any(
          (String p) => !content.has(p) && answer('m:$p') == 'there',
        )
        ? 'there'
        : '-';
  }

  /// That everything the pubspecs declare for the bundle is there, and the
  /// content of what the tool compiles or transforms.
  late final List<String> _bundleParts = () {
    final Set<String> q = <String>{};
    _assets.forEach((String root, DeclaredAssets? d) {
      q.add('c:$root');
      for (final PlacedAsset p in placedAssets(root)) {
        for (final String at in <String>[?p.source, ...p.variants.values]) {
          if (!content.has(at)) q.addAll(_derived(at));
          // With what it includes, which is beside it.
          if (p.declared.compiled && content.files.containsKey(at)) {
            q.add('t:${at.substring(0, at.lastIndexOf('/'))}');
          }
        }
      }
      for (final String l in d!.licenses) {
        q.add('f:${_fold('$root/$l')}');
      }
      for (final String p in d.programs) {
        if (_packages.containsKey(p)) q.add('t:${_rootOf(p)}');
      }
    });
    return q.toList()..sort();
  }();

  /// The license texts collected into the bundle.
  late final List<String> _licenses = <String>[
    for (final MapEntry<String, DeclaredAssets?> e
        in _assets.entries) ...<String>[
      'b:${e.key}/NOTICES',
      'b:${e.key}/LICENSE',
      for (final String l in e.value?.licenses ?? const <String>[])
        'b:${_fold('${e.key}/$l')}',
    ],
  ];

  static final RegExp _pubspec = RegExp(
    r'^(fushi|packages/[^/]+|third_party/[^/]+)/'
    r'(pubspec\.yaml|pubspec\.lock|dart_test\.yaml)$',
  );

  /// Where a suite of [package] starts to compile: itself and the nearest
  /// flutter_test_config.dart from its directory up to the package, the only
  /// one the Flutter tool wraps it in.
  List<String> rootsOf(String package, String suite) {
    final List<String> dirs = '$package/$suite'.split('/')..removeLast();
    final int top = package.split('/').length;
    for (int n = dirs.length; n >= top; n--) {
      final String config = <String>[
        ...dirs.take(n),
        'flutter_test_config.dart',
      ].join('/');
      if (content.files.containsKey(config)) {
        return <String>['$package/$suite', config];
      }
    }
    return <String>['$package/$suite'];
  }

  // -------------------------------------------------------------- observed

  /// The questions [reads] asked of the tree, with this tree's answers.
  /// Throws [SuiteUnkeyed] when the record is not whole or one of them has no
  /// answer that can be asked for again.
  SuiteObservation observe(SuiteReads reads) {
    if (reads.lost.isNotEmpty) {
      throw SuiteUnkeyed('not followed', reads.lost.first);
    }
    final Set<String> q = <String>{};
    final Set<String> made = reads.of(SuiteLook.made);
    // The packages whose bundle it looked into.
    final Set<String> bundles = <String>{};
    void noteBundle(String path) {
      if (_bundle.firstMatch(path)?.group(1) case final String package) {
        bundles.add(package);
      }
    }

    // What the suite made, and what is inside such a directory.
    bool own(String path) {
      if (content.has(path)) return false;
      for (String p = path; ; p = p.substring(0, p.lastIndexOf('/'))) {
        if (made.contains(p)) return true;
        if (!p.contains('/')) return false;
      }
    }

    // What it saw there first was not its own: in another checkout it sees
    // something else.
    for (final String path in reads.of(SuiteLook.found)) {
      if (!content.has(path) && !_isRenewed(path)) {
        throw SuiteUnkeyed('untracked', '$path, which it made anew');
      }
    }
    // A whole directory taken elsewhere.
    for (final String path in reads.of(SuiteLook.whole)) {
      if (path == '.git' || path.startsWith('.git/')) {
        throw SuiteUnkeyed('git history', 'moves $path');
      }
      if (content.dirs.containsKey(path)) {
        q.add('t:$path');
      } else if (!own(path)) {
        noteBundle(path);
        q.addAll(_derived(path));
      }
    }
    // Where the suite made something nothing was before: it may well do
    // otherwise when there is.
    for (final String path in made) {
      if (path == '.git' || path.startsWith('.git/')) {
        throw SuiteUnkeyed('git history', 'writes $path');
      }
      if (content.files.containsKey(path)) {
        q.add('b:$path');
      } else if (content.dirs.containsKey(path)) {
        q.add('e:$path');
      } else if (path.contains('/') &&
          own(path.substring(0, path.lastIndexOf('/')))) {
        continue;
      } else if (_isRenewed(path)) {
        q.addAll(_derived(path));
      } else {
        q.addAll(_absent(path));
      }
    }

    void ofFile(String path) {
      if (content.files.containsKey(path)) {
        q.add('b:$path');
      } else if (content.dirs.containsKey(path)) {
        // Opened as a file is, by something that lists it afterwards.
        q.add('l:$path');
      } else if (!own(path)) {
        noteBundle(path);
        q.addAll(_derived(path));
      }
    }

    for (final String a in reads.git) {
      switch (gitTold(a)) {
        case GitTold.nothing:
          break;
        case GitTold.names:
          if (!content.indexNames) {
            throw SuiteUnkeyed('git index', 'git $a: it is not the tree');
          }
          q.add('g');
        case GitTold.content:
          if (!content.indexed) {
            throw SuiteUnkeyed('git index', 'git $a: it is not the tree');
          }
          q.add('x');
        case null:
          throw SuiteUnkeyed('git history', 'git $a');
      }
    }
    for (final SuiteLook look in <SuiteLook>[SuiteLook.read, SuiteLook.asked]) {
      for (final String path in reads.of(look)) {
        if (path == '.git' || path.startsWith('.git/')) {
          // Asked whether it is a checkout: it always is. Read by something
          // that is not git: history.
          if (path == '.git' && look == SuiteLook.asked) continue;
          throw SuiteUnkeyed('git history', 'reads $path');
        }
        ofFile(path);
      }
    }
    for (final String path in reads.of(SuiteLook.directory)) {
      if (path == '.' || path == '.git') continue;
      if (path.startsWith('.git/')) {
        throw SuiteUnkeyed('git history', 'looks into $path');
      }
      if (content.dirs.containsKey(path)) {
        q.add('e:$path');
      } else if (!own(path)) {
        noteBundle(path);
        q.addAll(_derived(path));
      }
    }
    for (final String path in reads.of(SuiteLook.listed)) {
      if (path == '.git' || path.startsWith('.git/')) {
        throw SuiteUnkeyed('git history', 'lists $path');
      }
      if (content.dirs.containsKey(path)) {
        q.add('l:$path');
      } else if (!own(path)) {
        noteBundle(path);
        q.addAll(_derived(path));
      }
    }
    // By what was recorded where it ran, never by this disk: that may be
    // another machine's, and has been written to since.
    for (final String package in bundles) {
      if (bundleMismatch(package, reads.bundleFiles) case final String why) {
        throw SuiteUnkeyed(kSuiteUnkeyedStaleBundle, why);
      }
    }
    for (final String path in reads.of(SuiteLook.missing)) {
      if (path.startsWith('.git/')) {
        throw SuiteUnkeyed('git history', 'looks for $path');
      }
      if (content.has(path)) {
        // It took it away itself, and made it again.
        if (made.contains(path)) continue;
        throw SuiteUnkeyed('changed under it', '$path was not there');
      }
      // Below a missing directory nothing is.
      final int slash = path.lastIndexOf('/');
      if (slash > 0 && own(path.substring(0, slash))) continue;
      // The runner found none and made it: accounted for above.
      if (made.contains(path) && _isRenewed(path)) continue;
      q.addAll(_absent(path));
    }
    final List<String> asked = _collapsed(q)..sort();
    // The run saw nothing at these paths: whatever this checkout has there now
    // is not what it saw.
    final List<String> gone = <String>[
      for (final String s in asked)
        if ('ma'.contains(s[0]) && answer(s) == 'there') s,
    ];
    for (final String s in gone) {
      _answers[s] = '-';
    }
    final SuiteObservation o = SuiteObservation(asked, digest(asked));
    gone.forEach(_answers.remove);
    return o;
  }

  /// The questions whose answers say again that nothing was at [path], which is
  /// not in the tree.
  List<String> _absent(String path) {
    final RegExpMatch? m = _bundle.firstMatch(path);
    if (m?.group(2) case final String name) {
      // The bundle is made anew before a run, so what this disk has of it now
      // says nothing: what the tree puts there does.
      final String asset = 'a:$path';
      if (_writtenByTool(this, m!.group(1)!, name) != null ||
          !const <String>{'-', 'there', 'outside'}.contains(answer(asset))) {
        throw SuiteUnkeyed('changed under it', '$path was not there');
      }
      return <String>[asset];
    }
    // What would make another generated file, and that nothing has.
    return <String>[if (_isDerived(path)) ..._derived(path), 'm:$path'];
  }

  static DerivedFile? _derivedFile(String path) {
    for (final DerivedFile d in kDerivedFiles) {
      if (d.path.hasMatch(path)) return d;
    }
    return null;
  }

  bool _isDerived(String path) =>
      _vendored.contains(path) || _derivedFile(path) != null;

  /// Whether the runner keeps [path] up to date by itself ([kDerivedFiles]).
  bool _isRenewed(String path) => _derivedFile(path)?.renewed ?? false;

  List<String> _derived(String path) {
    if (_vendored.contains(path)) return const <String>['b:$_vendoredManifest'];
    if (_derivedFile(path) case final DerivedFile d) return d.from(this, path);
    throw SuiteUnkeyed('untracked', path);
  }

  /// A directory whose every file is asked for is one question.
  List<String> _collapsed(Set<String> q) {
    // How many files each directory has below it, and how many are asked for.
    final Map<String, int> all = _filesBelow;
    final Map<String, int> asked = <String, int>{};
    for (final String s in q) {
      if (!s.startsWith('b:')) continue;
      final String path = s.substring(2);
      if (!content.files.containsKey(path)) continue;
      for (final String d in _above(path)) {
        asked[d] = (asked[d] ?? 0) + 1;
      }
    }
    final Set<String> whole = <String>{
      for (final MapEntry<String, int> e in asked.entries)
        if (e.value > 1 && e.value == all[e.key]) e.key,
      for (final String s in q)
        if (s.startsWith('t:')) s.substring(2),
    };
    bool covered(String path) => _above(path).any(whole.contains);
    return <String>[
      for (final String d in whole)
        if (!covered(d)) 't:$d',
      for (final String s in q)
        if (s.length == 1 ||
            !(s.startsWith('t:') ||
                ('bel'.contains(s[0]) &&
                    (whole.contains(s.substring(2)) ||
                        covered(s.substring(2))) &&
                    content.has(s.substring(2)))))
          s,
    ];
  }

  late final Map<String, int> _filesBelow = () {
    final Map<String, int> out = <String, int>{};
    for (final String f in content.files.keys) {
      for (final String d in _above(f)) {
        out[d] = (out[d] ?? 0) + 1;
      }
    }
    return out;
  }();

  static Iterable<String> _above(String path) sync* {
    for (
      int i = path.lastIndexOf('/');
      i > 0;
      i = path.lastIndexOf('/', i - 1)
    ) {
      yield path.substring(0, i);
    }
    if (path != '.') yield '.';
  }
}

class _Component {
  const _Component(this.hash, this.unknown);
  final String hash;
  final String? unknown;
}

// ---------------------------------------------------------------- edge cache

/// Past this many blobs only those of the current tree are kept.
const int _kMaxEdges = 60000;

Map<String, List<String>?> _readEdges(File? file) {
  if (file == null) return <String, List<String>?>{};
  try {
    final Object? j = jsonDecode(file.readAsStringSync());
    return <String, List<String>?>{
      for (final MapEntry<String, Object?> e
          in (j! as Map<String, Object?>).entries)
        e.key: (e.value as List<Object?>?)?.cast<String>().toList(),
    };
  } on Object {
    // None yet, or not one: read the sources again.
    return <String, List<String>?>{};
  }
}

void _writeEdges(
  File file,
  Map<String, List<String>?> edges,
  CheckoutContent c,
) {
  Map<String, List<String>?> keep = edges;
  if (edges.length > _kMaxEdges) {
    keep = <String, List<String>?>{
      for (final String v in c.files.values)
        if (edges.containsKey(SuiteInputs._blob(v)))
          SuiteInputs._blob(v): edges[SuiteInputs._blob(v)],
    };
  }
  _writeJson(file, keep);
}

void _writeJson(File file, Object json) {
  try {
    file.parent.createSync(recursive: true);
    final File tmp = File('${file.path}.$pid.tmp')
      ..writeAsStringSync(jsonEncode(json));
    tmp.renameSync(file.path);
  } on FileSystemException {
    // Another run's is as good.
  }
}
