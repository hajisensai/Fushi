// The repository paths a gate item actually read, observed while it ran
// (tool/local_gate.dart browser-extension, 2026-12-09).
//
// Why: the browser-extension result was re-used by a key over a hand-written
// list of trees (tools/browser-extension/, fushi/assets/browser_extension/,
// fushi/assets/popup/), kept honest by a test that grepped the suites for
// `'../'` string literals. The suites build their paths with
// `path.join(__dirname, '..', '..', 'fushi', ...)`, which that test cannot
// see: they read fushi/lib/i18n/, fushi/lib/src/models/theme_notifier.dart,
// fushi/lib/src/utils/popup_theme_css.dart and the mirror script reads
// packages/fushi_server/lib/src/admin/web_kit.g.dart -- none in the list, so a
// change to any of them re-used a stale green result. A list someone has to
// remember to extend is the mechanism that failed; it is gone.
//
// test/js has no tracked dependency lock and always runs separately.
// Every node process of the reusable checks runs with [kGateReadRecorderJs]
// preloaded (NODE_OPTIONS=--require): it records each repository path read,
// probed (exists / stat / access / open), listed (readdir / opendir / glob),
// copied, and each module resolved or loaded (require and import alike, plus
// the directory it resolved in). The run's key is the toolchain, the tree the
// gate itself enumerates the suites from ([kGateObservedRoots]) and the state
// of every observed path in the commit's tree ([GateTree.stateOf]); the
// observed set is stored with the result. A later head re-uses the result
// only when the same observed paths have the same state in ITS tree -- so a
// suite that starts reading a new file is keyed on it from its first run,
// with nothing to register.
//
// When the observation cannot be trusted, the result is recorded without a
// key and never re-used: a process that started but wrote no record (killed,
// a worker that never reported), a node without `module.registerHooks`
// (module loads would go unseen), or a read of a path that exists in the
// worktree but not in the commit's tree (generated / untracked: the tree
// cannot say whether it changed). Directory listings are keyed by the
// directory's tracked children; an untracked child the run actually opened
// is a read of its own and falls under the previous rule.
//
// Pure apart from the files it is pointed at; unit-tested in
// test/tools/local_gate_reads_test.dart.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// The trees of an observed item the gate itself reads (it lists the suites
/// there and runs the mirror script from there): keyed whole, observed or
/// not.
const Map<String, List<String>> kGateObservedRoots = <String, List<String>>{
  'browser-extension': <String>['tools/browser-extension/', 'test/js/'],
};

/// The items with checks re-used by their observed reads.
List<String> get kGateObservedItems => kGateObservedRoots.keys.toList();

/// What a run read of the repository: [paths] (each keyed by its own state:
/// a file's blob, a directory's tracked children, or absence) and [trees]
/// (keyed by every tracked file under them: recursive listings, copies,
/// globs). Repository-relative, `/`-separated, `.` for the root.
class GateReads {
  GateReads({required Iterable<String> paths, required Iterable<String> trees})
    : paths = (paths.toSet().toList()..sort()),
      trees = (trees.toSet().toList()..sort());

  factory GateReads.fromJson(Map<String, Object?> j) => GateReads(
    paths: <String>[
      for (final Object? p in (j['paths'] as List<Object?>? ?? <Object?>[]))
        '$p',
    ],
    trees: <String>[
      for (final Object? p in (j['trees'] as List<Object?>? ?? <Object?>[]))
        '$p',
    ],
  );

  final List<String> paths;
  final List<String> trees;

  Map<String, Object?> toJson() => <String, Object?>{
    'paths': paths,
    'trees': trees,
  };
}

/// A commit's tree as `git ls-tree -r --full-tree` lists it.
class GateTree {
  GateTree._(this._entries, this._children);

  /// From `<mode> <type> <oid>\t<path>` lines.
  factory GateTree.parse(String lsTree) {
    final Map<String, String> entries = <String, String>{};
    final Map<String, Set<String>> children = <String, Set<String>>{};
    for (final String line in const LineSplitter().convert(lsTree)) {
      final int tab = line.indexOf('\t');
      if (tab < 0) continue;
      final String path = line.substring(tab + 1);
      entries[path] = line.substring(0, tab);
      final List<String> parts = path.split('/');
      for (int i = 0; i < parts.length; i++) {
        final String dir = i == 0 ? '.' : parts.sublist(0, i).join('/');
        final bool leaf = i == parts.length - 1;
        children
            .putIfAbsent(dir, () => <String>{})
            .add(leaf ? parts[i] : '${parts[i]}/');
      }
    }
    return GateTree._(entries, children);
  }

  final Map<String, String> _entries;
  final Map<String, Set<String>> _children;

  /// Whether [path] is a file or a directory of the tree.
  bool has(String path) =>
      _entries.containsKey(path) || _children.containsKey(path);

  /// The state of [path]: its entry (mode, type, blob id), a directory's
  /// sorted tracked children, or `-` when the tree has nothing there.
  String stateOf(String path) {
    final String? entry = _entries[path];
    if (entry != null) return 'f $entry';
    final Set<String>? kids = _children[path];
    if (kids != null) return 'd ${(kids.toList()..sort()).join('|')}';
    return '-';
  }

  /// Every entry under the directory [dir] (`path` + entry), sorted.
  List<String> entriesUnder(String dir) {
    final String prefix = dir == '.' ? '' : (dir.endsWith('/') ? dir : '$dir/');
    return <String>[
      for (final MapEntry<String, String> e in _entries.entries)
        if (e.key.startsWith(prefix)) '${e.value}\t${e.key}',
    ]..sort();
  }
}

/// The key of [item] at a commit whose tree is [tree], run with [toolchain],
/// given what a run of it read ([reads]): equal exactly when every input the
/// run was seen to read is the same.
String gateObservedKey({
  required String item,
  required GateTree tree,
  required String toolchain,
  required GateReads reads,
  required int version,
}) {
  final List<String> roots = kGateObservedRoots[item]!;
  return _sha256(
    jsonEncode(<String, Object>{
      'v': version,
      'item': item,
      'toolchain': toolchain,
      'roots': <String>[for (final String r in roots) ...tree.entriesUnder(r)],
      'paths': <String>[
        for (final String p in reads.paths) '$p\t${tree.stateOf(p)}',
      ],
      'trees': <String>[
        for (final String t in reads.trees) ...<String>[
          '$t\t${tree.stateOf(t)}',
          ...tree.entriesUnder(t),
        ],
      ],
    }),
  );
}

String _sha256(String text) => sha256.convert(utf8.encode(text)).toString();

/// The preloaded recorder (CommonJS, any node with `module.registerHooks`).
/// Environment: FUSHI_GATE_READS_ROOT (the checkout), FUSHI_GATE_READS_DIR
/// (where each process writes `<id>.start` when it starts and `<id>.reads`
/// when it exits: `p\t<path>` / `t\t<path>` lines, `!\t<why>` when it could
/// not see everything).
const String kGateReadRecorderJs = r'''
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const url = require('node:url');
const ROOT = process.env.FUSHI_GATE_READS_ROOT;
const OUT = process.env.FUSHI_GATE_READS_DIR;
if (ROOT && OUT) {
  let thread = 0;
  try { thread = require('node:worker_threads').threadId; } catch (_) {}
  const id = process.pid + '-' + thread + '-' + Math.random().toString(36).slice(2, 10);
  const writeFileSync = fs.writeFileSync;
  fs.mkdirSync(OUT, { recursive: true });
  writeFileSync(path.join(OUT, id + '.start'), '');
  const seen = new Set();
  const blind = [];
  const toPath = (p) => {
    if (p instanceof URL) return p.protocol === 'file:' ? url.fileURLToPath(p) : null;
    if (typeof p === 'string') return p.startsWith('file:') ? url.fileURLToPath(p) : p;
    if (Buffer.isBuffer(p)) return p.toString();
    return null; // a file descriptor: its open was recorded
  };
  const note = (kind, p) => {
    let s;
    try { s = toPath(p); } catch (_) { return; }
    if (s == null) return;
    const rel = path.relative(ROOT, path.resolve(s));
    if (rel.startsWith('..') || path.isAbsolute(rel)) return;
    seen.add(kind + '\t' + (rel === '' ? '.' : rel.split(path.sep).join('/')));
  };
  const wrap = (obj, name, kindOf) => {
    const f = obj[name];
    if (typeof f !== 'function') return;
    obj[name] = function (...args) {
      note(kindOf(args), args[0]);
      return f.apply(this, args);
    };
  };
  const one = () => 'p';
  const listing = (args) => (args[1] && typeof args[1] === 'object' && args[1].recursive ? 't' : 'p');
  for (const n of ['readFileSync', 'readFile', 'existsSync', 'exists', 'statSync', 'stat', 'lstatSync',
    'lstat', 'accessSync', 'access', 'openSync', 'open', 'createReadStream', 'realpathSync', 'realpath',
    'readlinkSync', 'readlink', 'copyFileSync', 'copyFile', 'watch', 'watchFile', 'openAsBlob']) wrap(fs, n, one);
  if (fs.realpathSync && fs.realpathSync.native) wrap(fs.realpathSync, 'native', one);
  for (const n of ['readdirSync', 'readdir', 'opendirSync', 'opendir']) wrap(fs, n, listing);
  for (const n of ['cpSync', 'cp']) wrap(fs, n, () => 't');
  for (const n of ['readFile', 'stat', 'lstat', 'access', 'open', 'realpath', 'readlink', 'copyFile', 'watch'])
    wrap(fs.promises, n, one);
  for (const n of ['readdir', 'opendir']) wrap(fs.promises, n, listing);
  wrap(fs.promises, 'cp', () => 't');
  for (const o of [fs, fs.promises]) {
    for (const n of ['glob', 'globSync']) {
      const f = o[n];
      if (typeof f !== 'function') continue;
      o[n] = function (...args) {
        const opt = args[1] && typeof args[1] === 'object' ? args[1] : {};
        note('t', opt.cwd || process.cwd());
        return f.apply(this, args);
      };
    }
  }
  const mod = require('node:module');
  if (typeof mod.registerHooks === 'function') {
    mod.registerHooks({
      resolve(specifier, context, next) {
        const r = next(specifier, context);
        if (r && typeof r.url === 'string' && r.url.startsWith('file:')) {
          note('p', r.url);
          // A new file beside it can change what the specifier resolves to,
          // and so can a package.json (module type, exports) or a
          // node_modules in any directory above it: node looks those up
          // without going through fs.
          let d = path.dirname(url.fileURLToPath(r.url));
          note('p', d);
          for (;;) {
            note('p', path.join(d, 'package.json'));
            note('p', path.join(d, 'node_modules'));
            const up = path.dirname(d);
            const rel = path.relative(ROOT, d);
            if (up === d || rel === '' || rel.startsWith('..') || path.isAbsolute(rel)) break;
            d = up;
          }
        }
        return r;
      },
      load(u, context, next) {
        if (typeof u === 'string' && u.startsWith('file:')) note('p', u);
        return next(u, context);
      },
    });
  } else {
    blind.push('module loads unseen: node ' + process.version + ' has no module.registerHooks');
  }
  if (process.argv[1]) note('p', process.argv[1]);
  process.on('exit', () => {
    const lines = [...blind.map((b) => '!\t' + b), ...seen];
    writeFileSync(path.join(OUT, id + '.reads'), lines.join('\n') + '\n');
  });
}
''';

/// Prepares [dir] for one observed run of a checkout at [root]: writes the
/// recorder, empties the output, and returns the environment every node
/// process of the run gets (on top of the inherited one).
Map<String, String> gateReadRecorderEnv({
  required Directory dir,
  required String root,
}) {
  final Directory out = Directory('${dir.path}/reads');
  if (out.existsSync()) out.deleteSync(recursive: true);
  out.createSync(recursive: true);
  final File recorder = File('${dir.path}/read-recorder.cjs')
    ..writeAsStringSync(kGateReadRecorderJs);
  // Forward slashes: NODE_OPTIONS treats a backslash inside quotes as an
  // escape.
  final String js = recorder.absolute.path.replaceAll(r'\', '/');
  final String? inherited = Platform.environment['NODE_OPTIONS'];
  return <String, String>{
    'FUSHI_GATE_READS_ROOT': Directory(root).absolute.path,
    'FUSHI_GATE_READS_DIR': out.absolute.path,
    'NODE_OPTIONS': <String>[
      if (inherited != null && inherited.trim().isNotEmpty) inherited.trim(),
      '--require "$js"',
    ].join(' '),
  };
}

/// What [gateReadRecorderEnv]'s run read, or why it cannot be trusted.
typedef GateReadsResult = ({GateReads? reads, String? blind});

/// Collects the records the recorder wrote into `<dir>/reads` during a run of
/// the checkout [workdir] whose commit tree is [tree].
GateReadsResult collectGateReads({
  required Directory dir,
  required String workdir,
  required GateTree tree,
}) {
  final Directory out = Directory('${dir.path}/reads');
  if (!out.existsSync()) {
    return (reads: null, blind: 'no read records (recorder never ran)');
  }
  final Set<String> started = <String>{};
  final Map<String, String> finished = <String, String>{};
  for (final File f in out.listSync().whereType<File>()) {
    final String name = f.uri.pathSegments.last;
    if (name.endsWith('.start')) {
      started.add(name.substring(0, name.length - '.start'.length));
    } else if (name.endsWith('.reads')) {
      finished[name.substring(0, name.length - '.reads'.length)] = f
          .readAsStringSync();
    }
  }
  if (started.isEmpty) {
    return (reads: null, blind: 'no node process recorded its reads');
  }
  final List<String> unfinished = <String>[
    for (final String id in started)
      if (!finished.containsKey(id)) id,
  ];
  if (unfinished.isNotEmpty) {
    return (
      reads: null,
      blind:
          '${unfinished.length} node process(es) started but recorded no '
          'reads',
    );
  }
  final Set<String> paths = <String>{};
  final Set<String> trees = <String>{};
  for (final String text in finished.values) {
    for (final String line in const LineSplitter().convert(text)) {
      final int tab = line.indexOf('\t');
      if (tab < 0) continue;
      final String kind = line.substring(0, tab);
      final String path = line.substring(tab + 1);
      switch (kind) {
        case '!':
          return (reads: null, blind: path);
        case 'p':
          paths.add(path);
        case 't':
          trees.add(path);
      }
    }
  }
  // Anything read that the commit's tree does not hold but the worktree
  // does: the tree cannot tell whether it changed.
  final List<String> untracked = <String>[
    for (final String p in <String>{...paths, ...trees})
      if (!tree.has(p) &&
          FileSystemEntity.typeSync('$workdir/$p', followLinks: false) !=
              FileSystemEntityType.notFound)
        p,
  ]..sort();
  if (untracked.isNotEmpty) {
    return (
      reads: null,
      blind:
          'read ${untracked.length} path(s) the commit does not track: '
          '${untracked.take(5).join(', ')}',
    );
  }
  return (reads: GateReads(paths: paths, trees: trees), blind: null);
}
