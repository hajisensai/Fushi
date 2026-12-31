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

import 'dart_directives.dart';
import 'heavy_test_closure.dart' show testPackageTable;
import 'step_processes.dart' show StepProcesses, inStepProcesses;
import 'suite_reads.dart';

String _sha(String text) => sha256.convert(utf8.encode(text)).toString();

/// The directives of every Dart blob seen, in the heavy state directory.
const String kSuiteEdgesFile = 'suite-edges-v1.json';

/// Why a suite's green cannot be remembered, or asked for.
class SuiteUnkeyed implements Exception {
  const SuiteUnkeyed(this.kind, this.what);

  /// A short class of reasons, for the statistics.
  final String kind;
  final String what;

  @override
  String toString() => '$kind: $what';
}

/// The files and directories of one git tree object.
class CheckoutContent {
  CheckoutContent({
    required this.root,
    required this.tree,
    required this.files,
    required this.dirs,
  });

  /// The checkout, forward slashes.
  final String root;
  final String tree;

  /// Path -> mode and blob.
  final Map<String, String> files;

  /// Path -> tree object; the checkout itself is `.`.
  final Map<String, String> dirs;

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

  static Future<CheckoutContent?> read(String root, String tree) async {
    final ProcessResult r = await Process.run('git', <String>[
      '-C',
      root,
      'ls-tree',
      '-r',
      '-t',
      '-z',
      '--full-tree',
      tree,
    ], stdoutEncoding: utf8);
    if (r.exitCode != 0) return null;
    return CheckoutContent.parse('${r.stdout}', root: root, tree: tree);
  }

  /// [listing]: `git ls-tree -r -t -z`.
  factory CheckoutContent.parse(
    String listing, {
    required String root,
    required String tree,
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
    return CheckoutContent(root: root, tree: tree, files: files, dirs: dirs);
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
typedef DerivedFrom = List<String> Function(CheckoutContent c, String path);

/// The untracked files a suite may read, and where each comes from. A look at
/// any other untracked file makes the suite unrememberable: whoever adds a
/// generated file adds its line here.
///
/// The questions are [SuiteObservation]'s.
final List<({RegExp path, DerivedFrom from})>
kDerivedFiles = <({RegExp path, DerivedFrom from})>[
  // tool/gen_i18n.dart (its stamp names the same inputs).
  (
    path: RegExp(r'^fushi/lib/i18n(/strings\.g\.dart)?$'),
    from: (CheckoutContent c, String p) => const <String>[
      't:fushi/i18n_src',
      'b:fushi/slang.yaml',
      'b:fushi/tool/gen_i18n.dart',
      'b:fushi/tool/i18n_source.dart',
    ],
  ),
  // tool/baked_secrets.dart: from the template beside it.
  (
    path: RegExp(r'^fushi/lib/.*_secret\.dart$'),
    from: (CheckoutContent c, String p) => <String>[
      'b:${p.replaceFirst(RegExp(r'\.dart$'), '.example.dart')}',
      'b:fushi/tool/baked_secrets.dart',
    ],
  ),
  // tool/native_libs.*: built from the crate and what native/crates.json
  // says goes into it.
  (path: RegExp(r'^native/[^/]+/prebuilt(/|$)'), from: _crateSources),
  // What pub get, the patch linker and the SDK entry leave: the lock files,
  // pubspecs and patches of every key.
  (
    path: RegExp(
      r'^((packages|third_party)/([^/]+/)+|fushi/)?\.dart_tool'
      r'(/(package_config\.json|package_graph\.json|version|'
      r'fushi_flutter_root|fushi_patched(/.*)?|pub(/.*)?))?$',
    ),
    from: (CheckoutContent c, String p) => const <String>[],
  ),
  // What pub get and the Flutter tool write into a platform's project from the
  // pubspecs; a link among them leads to a file that is asked for as well.
  (
    path: RegExp(
      r'(/[Ff]lutter/ephemeral(/.*)?|/\.flutter-plugins-dependencies'
      r'|/GeneratedPluginRegistrant\.(h|m|java|swift)|/Generated\.xcconfig'
      r'|/flutter_export_environment\.sh|/android/local\.properties)$',
    ),
    from: (CheckoutContent c, String p) => const <String>[],
  ),
  // Build hooks: the app's own is in every key, a hosted package's is in the
  // lock file.
  (
    path: RegExp(
      r'^(fushi/)?(\.dart_tool/(hooks_runner|lib|native_assets\.yaml)'
      r'|build/(native_assets|shaderbundles))(/|$)',
    ),
    from: (CheckoutContent c, String p) => const <String>[],
  ),
  // The bundle `flutter test` makes of the declared assets.
  (
    path: RegExp(r'^(fushi|packages/[^/]+)/build(/unit_test_assets(/.*)?)?$'),
    from: _bundledAsset,
  ),
];

List<String> _crateSources(CheckoutContent c, String path) {
  final String name = path.split('/')[1];
  final Object? registry = jsonDecode(
    File('${c.root}/native/crates.json').readAsStringSync(),
  );
  for (final Object? e
      in (registry! as Map<String, Object?>)['crates']! as List<Object?>) {
    final Map<String, Object?> crate = e! as Map<String, Object?>;
    if (crate['name'] != name) continue;
    return <String>[
      't:native/$name',
      'b:native/crates.json',
      'b:rust-toolchain.toml',
      't:.cargo',
      for (final String key in const <String>[
        'external_sources',
        'key_extra_inputs',
      ])
        for (final Object? p in (crate[key] as List<Object?>?) ?? <Object?>[])
          c.dirs.containsKey('$p') ? 't:$p' : 'b:$p',
    ];
  }
  throw SuiteUnkeyed(
    'untracked',
    '$path: no crate $name in native/crates.json',
  );
}

final RegExp _bundle = RegExp(r'^(.+)/build/unit_test_assets/(.+)$');

List<String> _bundledAsset(CheckoutContent c, String path) {
  final RegExpMatch? m = _bundle.firstMatch(path);
  if (m == null) return const <String>[];
  final String package = m.group(1)!;
  final String asset = Uri.decodeFull(m.group(2)!);
  // What the tool writes itself of the pubspecs and the names of the assets.
  if (RegExp(
    r'^(AssetManifest\.|FontManifest\.json$|NOTICES|NativeAssetsManifest)',
  ).hasMatch(asset)) {
    return <String>[
      if (asset.startsWith('AssetManifest.')) 'n:$package/assets',
      if (asset.startsWith('NOTICES')) 'b:LICENSE',
    ];
  }
  // Of a package in the repository; a hosted one's is in the lock file.
  final RegExpMatch? of = RegExp(r'^packages/([^/]+)/(.+)$').firstMatch(asset);
  if (of != null) {
    final List<String> at = <String>[
      for (final String d in <String>['packages', 'third_party'])
        for (final String l in <String>['', 'lib/'])
          '$d/${of.group(1)}/$l${of.group(2)}',
    ].where(c.files.containsKey).toList();
    return <String>[for (final String p in at) 'b:$p'];
  }
  if (c.files.containsKey('$package/$asset')) {
    return <String>['b:$package/$asset'];
  }
  // Compiled on the way (shaders), the SDK's own (fonts), or built by the
  // hook: in every key.
  if (asset.startsWith('shaders/') ||
      asset.startsWith('build/shaderbundles/') ||
      asset.startsWith('fonts/') ||
      asset == 'shaders') {
    return const <String>[];
  }
  return <String>['b:$package/$asset'];
}

/// Questions about a tree and the digest of their answers.
///
/// A question is `<letter>:<path>`:
///   b  the content of a file      t  everything in a directory
///   l  the names in a directory   n  the names in it, at any depth
///   e  that a directory is there  m  that nothing is there
/// and `g` alone: the names of all files of the tree.
class SuiteObservation {
  const SuiteObservation(this.questions, this.digest);

  final List<String> questions;
  final String digest;
}

/// The answers of one tree, and what the suites of one run depend on.
class SuiteInputs {
  SuiteInputs._(this.content, this._packages, this._edges);

  final CheckoutContent content;

  /// Package -> its lib directory in the checkout; none for one outside.
  final Map<String, String> _packages;

  /// Blob -> directive URIs.
  final Map<String, List<String>> _edges;

  final Map<String, String> _answers = <String, String>{};

  /// Reads [tree] of the checkout [root]. [edgeCache] remembers the directives
  /// of every blob seen. Null when git or the package config cannot say.
  static Future<SuiteInputs?> open(
    String root,
    String tree, {
    File? edgeCache,
  }) async {
    final CheckoutContent? c = await CheckoutContent.read(root, tree);
    if (c == null) return null;
    return SuiteInputs.of(c, edgeCache: edgeCache);
  }

  static Future<SuiteInputs?> of(CheckoutContent c, {File? edgeCache}) async {
    final Map<String, String>? libs = testPackageTable('${c.root}/fushi')?.libs;
    if (libs == null) return null;
    final Map<String, List<String>> edges = _readEdges(edgeCache);
    final List<String> unread = <String>[
      for (final MapEntry<String, String> f in c.files.entries)
        if (_dart(f.key, f.value) && !edges.containsKey(_blob(f.value))) f.key,
    ];
    if (unread.isNotEmpty) {
      final Map<String, String> texts = await c.texts(unread);
      for (final String path in unread) {
        edges[_blob(c.files[path]!)] = dartDirectiveUris(texts[path]!).uris;
      }
      if (edgeCache != null) _writeEdges(edgeCache, edges, c);
    }
    final String prefix = '${c.root}/';
    return SuiteInputs._(c, <String, String>{
      for (final MapEntry<String, String> l in libs.entries)
        if (l.value.startsWith(prefix) && !l.value.contains('/.dart_tool/'))
          l.key: l.value.substring(prefix.length),
    }, edges);
  }

  static String _blob(String entry) => entry.substring(entry.indexOf(' ') + 1);
  static bool _dart(String path, String entry) =>
      path.endsWith('.dart') && !entry.startsWith('160000');

  // --------------------------------------------------------------- answers

  /// The answer of this tree to [question].
  String answer(String question) => _answers.putIfAbsent(question, () {
    if (question == 'g') return content.allNames;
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
      case 'n':
        return _sha(
          (<String>[
            for (final String f in content.files.keys)
              if (f.startsWith('$path/')) f,
          ]..sort()).join('\n'),
        );
      case 'e':
        return content.dirs.containsKey(path) ? 'there' : '-';
      case 'm':
        // An untracked file counts as well: it is there for the suite.
        if (content.has(path)) return 'there';
        return FileSystemEntity.typeSync('${content.root}/$path') ==
                FileSystemEntityType.notFound
            ? '-'
            : 'there';
    }
    throw ArgumentError.value(question, 'question');
  });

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
  /// branch of a conditional one among them. Throws [SuiteUnkeyed] when an
  /// untracked file of unknown origin is in it.
  String compiled(Iterable<String> roots) {
    final List<String> parts = <String>[];
    for (final String r in roots) {
      final _Component c = _componentOf[r] ?? _walk(r);
      if (c.unknown case final String u) {
        throw SuiteUnkeyed('untracked source', u);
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
    final String? entry = content.files[path];
    if (entry == null || !_dart(path, entry)) return const <String>[];
    final List<String> out = <String>[];
    for (final String uri in _edges[_blob(entry)]!) {
      final String? t = _resolve(path, uri);
      if (t != null) out.add(t);
    }
    return out;
  });

  String? _resolve(String from, String uri) {
    if (uri.startsWith('package:')) {
      final int slash = uri.indexOf('/');
      if (slash < 0) return null;
      final String? lib = _packages[uri.substring('package:'.length, slash)];
      return lib == null ? null : _fold('$lib/${uri.substring(slash + 1)}');
    }
    if (uri.contains(':')) return null;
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
  /// when it is there and nobody knows from what.
  ({String value, String? unknown}) _own(String path) {
    final String? entry = content.files[path];
    if (entry != null) return (value: entry, unknown: null);
    for (final ({RegExp path, DerivedFrom from}) d in kDerivedFiles) {
      if (d.path.hasMatch(path)) {
        return (value: digest(d.from(content, path)), unknown: null);
      }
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

  /// What every suite of a run depends on that no single one shows: the SDK
  /// and its patches, the resolved packages, what builds the assets and hooks
  /// (a failure there fails every suite), the package's own test
  /// configuration, and the recorder whose word the observations are.
  late final String common = digest(<String>[
    'b:fushi/.fvmrc',
    't:ci/patches',
    'b:pubspec.lock',
    'b:pubspec.yaml',
    'b:dart_test.yaml',
    'b:fushi/hook/build.dart',
    't:fushi/shaders',
    'b:$kSuiteReadsScript',
    'b:fushi/tool/test_flow/suite_reads.c',
    for (final String f in content.files.keys)
      if (_pubspec.hasMatch(f)) 'b:$f',
  ]);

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
    // What the suite made, and what is inside such a directory.
    bool own(String path) {
      if (content.has(path)) return false;
      for (String p = path; ; p = p.substring(0, p.lastIndexOf('/'))) {
        if (made.contains(p)) return true;
        if (!p.contains('/')) return false;
      }
    }

    void ofFile(String path) {
      if (content.files.containsKey(path)) {
        q.add('b:$path');
      } else if (content.dirs.containsKey(path)) {
        // Opened as a file is, by something that lists it afterwards.
        q.add('l:$path');
      } else if (!own(path)) {
        q.addAll(_derived(path));
      }
    }

    for (final String a in reads.git) {
      q.addAll(_gitQuestions(a));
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
        q.addAll(_derived(path));
      }
    }
    for (final String path in reads.of(SuiteLook.missing)) {
      if (path.startsWith('.git/') || made.contains(path)) continue;
      if (content.has(path)) {
        throw SuiteUnkeyed('changed under it', '$path was not there');
      }
      // Below a missing directory nothing is.
      final int slash = path.lastIndexOf('/');
      if (slash > 0 && own(path.substring(0, slash))) continue;
      // A library that was not built there may be here.
      if (!path.startsWith('native/') && _isDerived(path)) continue;
      q.add('m:$path');
    }
    final List<String> asked = _collapsed(q)..sort();
    // The run saw nothing at the `m:` paths: whatever this checkout has there
    // now is not what it saw.
    for (final String s in asked) {
      if (s.startsWith('m:')) _answers[s] = '-';
    }
    final SuiteObservation o = SuiteObservation(asked, digest(asked));
    asked.where((String s) => s.startsWith('m:')).forEach(_answers.remove);
    return o;
  }

  bool _isDerived(String path) =>
      kDerivedFiles.any((({RegExp path, DerivedFrom from}) d) {
        return d.path.hasMatch(path);
      });

  List<String> _derived(String path) {
    for (final ({RegExp path, DerivedFrom from}) d in kDerivedFiles) {
      if (d.path.hasMatch(path)) return d.from(content, path);
    }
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
        if (s == 'g' ||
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

/// Options of git itself, before its command.
const Set<String> _gitValueOptions = <String>{
  '-C',
  '-c',
  '--git-dir',
  '--work-tree',
};

/// What a `git [arguments]` on the checkout depends on beyond the files it is
/// recorded to have read itself. Throws [SuiteUnkeyed] for one that looks at
/// commits, refs or the index's own state: none of that is in a tree.
List<String> _gitQuestions(String arguments) {
  final List<String> a = arguments.split(' ');
  int i = 0;
  while (i < a.length && a[i].startsWith('-')) {
    i += _gitValueOptions.contains(a[i]) ? 2 : 1;
  }
  final String verb = i < a.length ? a[i] : '';
  final List<String> rest = i < a.length ? a.sublist(i + 1) : <String>[];
  switch (verb) {
    case '' ||
        'version' ||
        'config' ||
        'check-ignore' ||
        'check-attr' ||
        'init':
      return const <String>[];
    case 'rev-parse':
      const Set<String> where = <String>{
        '--show-toplevel',
        '--show-cdup',
        '--show-prefix',
        '--git-dir',
        '--git-common-dir',
        '--absolute-git-dir',
        '--is-inside-work-tree',
        '--is-bare-repository',
        '--path-format=absolute',
      };
      if (rest.every(where.contains)) return const <String>[];
    case 'ls-files':
      const Set<String> state = <String>{
        '-s', '--stage', '-m', '--modified', '-u', '--unmerged', '-t', '-v', //
        '-f', '--debug', '--eol', '-d', '--deleted', '--resolve-undo',
      };
      // Names only, of the files the tree is made of.
      final int end = rest.indexOf('--');
      if (!(end < 0 ? rest : rest.take(end)).any(state.contains)) {
        return const <String>['g'];
      }
      return const <String>['t:.'];
    case 'grep':
      return const <String>['g'];
    case 'hash-object':
      return const <String>[];
  }
  throw SuiteUnkeyed('git history', 'git $verb');
}

// ---------------------------------------------------------------- edge cache

/// Past this many blobs only those of the current tree are kept.
const int _kMaxEdges = 60000;

Map<String, List<String>> _readEdges(File? file) {
  if (file == null) return <String, List<String>>{};
  try {
    final Object? j = jsonDecode(file.readAsStringSync());
    return <String, List<String>>{
      for (final MapEntry<String, Object?> e
          in (j! as Map<String, Object?>).entries)
        e.key: (e.value! as List<Object?>).cast<String>().toList(),
    };
  } on Object {
    // None yet, or not one: read the sources again.
    return <String, List<String>>{};
  }
}

void _writeEdges(
  File file,
  Map<String, List<String>> edges,
  CheckoutContent c,
) {
  try {
    Map<String, List<String>> keep = edges;
    if (edges.length > _kMaxEdges) {
      keep = <String, List<String>>{
        for (final String v in c.files.values)
          if (edges[SuiteInputs._blob(v)] case final List<String> e)
            SuiteInputs._blob(v): e,
      };
    }
    file.parent.createSync(recursive: true);
    final File tmp = File('${file.path}.$pid.tmp')
      ..writeAsStringSync(jsonEncode(keep));
    tmp.renameSync(file.path);
  } on FileSystemException {
    // Another run's is as good.
  }
}
