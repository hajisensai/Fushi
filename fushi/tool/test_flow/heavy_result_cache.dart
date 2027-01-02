// Green results of heavy.dart test / analyze runs, keyed by what they ran on
// (2026-11-22).
//
// The heavy history of 11-15..11-21 had 30 % of the test commands with
// explicit files re-run on the identical file set inside the same agent, and
// 1200+ more re-running files another agent of the same session had already
// run (reviewers re-checking the implementer's green tests), while local runs
// queued twice as long as they ran (86 h queued against 45 h run). A run of
// the same command on the same content cannot come out differently except
// for flakiness, so a green one is remembered and the next identical run
// answers from it at once: no queue, no slot.
//
// The key is the content, not the worktree: the tree object of the working
// tree as it is (tracked + untracked, .gitignore honoured, written through a
// throw-away copy of the index so the real one is never touched), the command
// as resolved (SDK path included), the directory it ran from relative to
// the checkout, and the project variables that gate or point tests at real
// libraries / data (FUSHI_* / SRS_* minus the heavy / dist / sched / bug
// tooling knobs). So two worktrees on the same content share a result.
//
// Only exit 0 is kept (a red run always runs again), only for test / analyze
// kinds and never for a command whose files or machine output the caller
// reads (--coverage, --update-goldens, --file-reporter, a JSON reporter,
// --machine, analyze --write, *_WRITE / *_OUT / preview / shot variables).
// heavy.dart --no-cache, FUSHI_HEAVY_CACHE=off,
// CI and FUSHI_HEAVY=off skip it.
//
// Pure apart from the files and git; unit-tested
// (test/tools/heavy_result_cache_test.dart).
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'heavy_budget.dart';
import 'heavy_exit_codes.dart';

/// Directory under the heavy state directory holding one file per result.
const String kHeavyResultDir = 'results';

/// How long a green result answers for its content. The key holds the tree, the
/// command and the SDK, so the limit only bounds what the key cannot see (the
/// machine itself); an entry is a few KB.
const Duration kHeavyResultTtl = Duration(days: 30);

/// How many trailing output lines are kept to repeat on a hit.
const int kHeavyResultTailLines = 15;

/// Arguments whose run writes files or machine output the caller reads: never
/// answered from the cache (a hit only repeats a text tail, so a
/// `--file-reporter json:x` file would be missing or stale, and a JSON
/// reporter's stdout would not be JSON).
const List<String> kHeavyUncacheableArgs = <String>[
  '--coverage',
  '--update-goldens',
  '--update-golden',
  '--merge-coverage',
  '--file-reporter',
  '--machine',
  '--write',
];

/// Environment-variable name prefixes whose variables steer only how heavy /
/// dist / bug tooling and the scheduler run, never what a test or analyze run concludes: left
/// out of the key so they do not split it. A variable that a test or the code
/// under test reads has no name of these (the test of this list looks).
const List<String> kHeavyKeyIgnoredEnvPrefixes = <String>[
  'FUSHI_HEAVY',
  'FUSHI_DIST_',
  'FUSHI_SCHED_',
  'FUSHI_COMPILE_',
  'FUSHI_BUG_',
  'FUSHI_READS_',
];

bool _projectEnvName(String name) =>
    name.startsWith('FUSHI_') || name.startsWith('SRS_');

/// Variables without the project's name that point tests or the code under test
/// at libraries, data and services, by the start of their names, or gate them:
/// in the key like the project's own. The test of this list finds the names our
/// Dart code reads and has each here or in its list of what is the machine's.
const List<String> kHeavyKeyEnvPrefixes = <String>[
  'ASR_',
  'CHROME_',
  'CI',
  'DUMP_OUT',
  'GALDRIVER_',
  'GALTEST_',
  'GALV_',
  'GITHUB_ACTIONS',
  'HANABI_',
  'HF_',
  'HIBIKI_',
  'IRODORI_',
  'KAVITA_',
  'MPV_HOME',
  'RELEASE_MATRIX_',
  'SEASON_MATRIX_',
];

bool _envSet(String? v) {
  if (v == null) return false;
  final String s = v.trim().toLowerCase();
  return s.isNotEmpty && s != '0' && s != 'false' && s != 'off';
}

/// Whether the project variable [name] makes a run write files the caller
/// wants (golden vectors, previews, screenshots, reports): `*_WRITE`,
/// `*_OUT`, preview and shot switches.
bool heavyEnvWritesFiles(String name) =>
    _projectEnvName(name) &&
    (name.endsWith('_WRITE') ||
        name.endsWith('_OUT') ||
        name.contains('_SHOTS') ||
        name.startsWith('FUSHI_PREVIEW') ||
        name.startsWith('FUSHI_SRS_PREVIEW') ||
        name.startsWith('FUSHI_DESIGN_PREVIEW'));

/// The project variables that can change what a run concludes (they gate or
/// point tests at real libraries / data: FUSHI_TEST_FFMPEG, FUSHI_SRS_REAL_DB,
/// FUSHI_FSRS_ID_AUDIT, FUSHI_FLUTTER ...), sorted by name. Whoever sets one
/// means this run by it (heavy_offload.dart heavyEnvReadHere).
Map<String, String> heavyProjectEnvironment(Map<String, String> env) =>
    _envOf(env, _projectEnvName);

/// Those and [kHeavyKeyEnvPrefixes], which a machine may have set for good, for
/// the key. A green run without such a switch says nothing about a run with it.
Map<String, String> heavyResultKeyEnvironment(Map<String, String> env) =>
    _envOf(
      env,
      (String n) =>
          _projectEnvName(n) || kHeavyKeyEnvPrefixes.any(n.startsWith),
    );

Map<String, String> _envOf(
  Map<String, String> env,
  bool Function(String name) counts,
) {
  final List<String> names =
      env.keys
          .where(counts)
          .where((String n) => !kHeavyKeyIgnoredEnvPrefixes.any(n.startsWith))
          .toList()
        ..sort();
  return <String, String>{for (final String n in names) n: env[n]!};
}

bool _jsonReporter(List<String> argv) {
  for (int i = 0; i < argv.length; i++) {
    final String a = argv[i];
    if (a == '--reporter=json' || a == '-rjson') return true;
    if ((a == '-r' || a == '--reporter') &&
        i + 1 < argv.length &&
        argv[i + 1] == 'json') {
      return true;
    }
  }
  return false;
}

/// Whether a run of [kind] with [argv] may be answered from / stored in the
/// cache, given heavy.dart's own options [own] and [environment].
bool heavyResultCacheable({
  required HeavyKind kind,
  required List<String> argv,
  required List<String> own,
  required Map<String, String> environment,
  required String? leaseSkipReason,
}) {
  if (kind != HeavyKind.test && kind != HeavyKind.analyze) return false;
  if (own.contains('--no-cache')) return false;
  if ((environment['FUSHI_HEAVY_CACHE'] ?? '').toLowerCase() == 'off') {
    return false;
  }
  if (leaseSkipReason == 'CI' || leaseSkipReason == 'FUSHI_HEAVY=off') {
    return false;
  }
  for (final String a in argv) {
    for (final String bad in kHeavyUncacheableArgs) {
      if (a == bad || a.startsWith('$bad=')) return false;
    }
  }
  if (_jsonReporter(argv)) return false;
  for (final MapEntry<String, String> e in environment.entries) {
    if (heavyEnvWritesFiles(e.key) && _envSet(e.value)) return false;
  }
  return true;
}

/// Whether a test run of [argv] reads the asset bundle `flutter test` makes
/// before it starts: all but `dart test`, which has none.
bool heavyReadsAssetBundle(List<String> argv) =>
    !(argv.length > 1 &&
        argv[1] == 'test' &&
        RegExp(
          r'(?:^|[\\/])dart(?:\.exe|\.bat)?$',
          caseSensitive: false,
        ).hasMatch(argv.first));

/// The cache key of [argv] run from [cwdInCheckout] (relative, `/`-separated,
/// '' for the root) on the working tree [tree] with the project variables
/// [environment] (only [heavyResultKeyEnvironment] of it counts).
String heavyResultKey({
  required String tree,
  required List<String> argv,
  required String cwdInCheckout,
  Map<String, String> environment = const <String, String>{},
}) {
  final String raw = jsonEncode(<String, Object>{
    // 3 (2026-11-30): from then on a run here first makes the prebuilt
    // native libraries match the source (host_native_libs.dart); a green of
    // v2 may have come from an older library and is not reused.
    // 4 (2027-01-02): green test runs are verified against on-disk / captured
    // build/unit_test_assets manifests; a v3 entry may have come from a stale
    // AssetManifest.bin left behind after deleting an asset.
    'v': 4,
    'tree': tree,
    'cwd': cwdInCheckout,
    'argv': argv,
    'env': heavyResultKeyEnvironment(environment),
  });
  return sha256.convert(utf8.encode(raw)).toString();
}

/// [cwd] relative to [checkout], `/`-separated; null when outside it.
String? heavyCwdInCheckout(String cwd, String checkout) {
  String norm(String p) {
    String s = p.replaceAll(r'\', '/');
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return Platform.isWindows ? s.toLowerCase() : s;
  }

  final String c = norm(cwd);
  final String root = norm(checkout);
  if (c == root) return '';
  if (!c.startsWith('$root/')) return null;
  // Keep the original casing of the relative part for readability; the
  // comparison above is what decides.
  return cwd
      .replaceAll(r'\', '/')
      .substring(root.length + 1)
      .replaceAll(RegExp(r'/+$'), '');
}

/// One remembered green run.
class HeavyCachedResult {
  const HeavyCachedResult({
    required this.at,
    required this.label,
    required this.ranS,
    required this.where,
    required this.checkout,
    required this.tail,
  });

  final DateTime at;
  final String label;
  final int ranS;

  /// `here` / `elsewhere` (heavy_history.dart's names).
  final String where;
  final String checkout;

  /// The run's last output lines ('' when the output was not captured).
  final String tail;

  Map<String, Object> toJson() => <String, Object>{
    'at': at.toUtc().toIso8601String(),
    'label': label,
    'ranS': ranS,
    'where': where,
    'checkout': checkout,
    'tail': tail,
  };

  static HeavyCachedResult? fromJson(Object? j) {
    if (j is! Map) return null;
    final Object? at = j['at'];
    final Object? label = j['label'];
    final Object? ranS = j['ranS'];
    if (at is! String || label is! String || ranS is! int) return null;
    final DateTime? when = DateTime.tryParse(at);
    if (when == null) return null;
    return HeavyCachedResult(
      at: when,
      label: label,
      ranS: ranS,
      where: (j['where'] as String?) ?? 'here',
      checkout: (j['checkout'] as String?) ?? '',
      tail: (j['tail'] as String?) ?? '',
    );
  }

  /// What heavy.dart prints instead of running the command again.
  String describe(DateTime now) {
    final int ago = now.difference(at).inMinutes;
    final StringBuffer b = StringBuffer();
    if (tail.isNotEmpty) {
      b.writeln('heavy: --- output of the remembered run (last lines) ---');
      b.writeln(tail.trimRight());
      b.writeln('heavy: ---');
    }
    b.write(
      'heavy: CACHED PASS -- `$label` already exited 0 on this exact content '
      '$ago min ago (ran ${ranS}s ${where == 'here' ? 'here' : 'on another machine'}'
      '${checkout.isEmpty ? '' : ', in $checkout'}); not running it again. '
      'Same content + same command cannot differ except for flakiness; '
      'add --no-cache (heavy.dart option, before --) to force a run.',
    );
    return b.toString();
  }
}

File _fileFor(Directory stateDir, String key) =>
    File('${stateDir.path}/$kHeavyResultDir/$key.json');

/// The green result remembered under [key], or null (none, unreadable, or
/// older than [kHeavyResultTtl]). Never throws.
HeavyCachedResult? readHeavyResult(
  Directory stateDir,
  String key, {
  required DateTime now,
}) {
  try {
    final File f = _fileFor(stateDir, key);
    if (!f.existsSync()) return null;
    final HeavyCachedResult? r = HeavyCachedResult.fromJson(
      jsonDecode(f.readAsStringSync()),
    );
    if (r == null || now.difference(r.at) > kHeavyResultTtl) return null;
    return r;
  } on Object {
    return null;
  }
}

/// Remembers [result] under [key] and drops entries past [kHeavyResultTtl].
/// Never throws: a run's result does not depend on the cache.
void writeHeavyResult(
  Directory stateDir,
  String key,
  HeavyCachedResult result, {
  required DateTime now,
}) {
  try {
    final Directory dir = Directory('${stateDir.path}/$kHeavyResultDir')
      ..createSync(recursive: true);
    final File tmp = File('${dir.path}/$key.$pid.tmp');
    tmp.writeAsStringSync(jsonEncode(result.toJson()));
    tmp.renameSync(_fileFor(stateDir, key).path);
    for (final FileSystemEntity e in dir.listSync()) {
      if (e is! File) continue;
      try {
        if (now.difference(e.statSync().modified) > kHeavyResultTtl) {
          e.deleteSync();
        }
      } on FileSystemException {
        // Another run pruned or replaced it.
      }
    }
  } on Object {
    // Cache only.
  }
}

/// Past this many kept lines ([HeavyOutputTail.keep]) the rest is dropped.
const int kHeavyResultKeptLines = 5000;

final RegExp _ansi = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');

/// What a cache hit repeats of a green run's output [lines]: every line
/// [keep] accepts (an analyze's issue lines, heavy_analyze_split.dart
/// HeavyAnalyzeIssue: a green dart analyze can still list infos, and a hit
/// must list them as the run did -- review of #4794: a split analyze's part
/// answered from the cache lost them from the merged verdict), then the last
/// [kHeavyResultTailLines] lines (the summary, a test count). Without ANSI
/// codes and blank lines. One rule for every path a run's output takes
/// ([HeavyOutputTail] here, a job's run.log, a split analyze's verdict).
String heavyRememberedOutput(
  Iterable<String> lines, {
  bool Function(String line)? keep,
}) {
  final HeavyOutputTail t = HeavyOutputTail(keep: keep);
  lines.forEach(t.addLine);
  return t.text;
}

/// What passes through, as [heavyRememberedOutput] keeps it: the last
/// [kHeavyResultTailLines] lines, and before them every earlier line [keep]
/// accepts (at most [kHeavyResultKeptLines]).
class HeavyOutputTail {
  HeavyOutputTail({this.keep});

  final bool Function(String line)? keep;
  final List<String> _kept = <String>[];
  final List<String> _last = <String>[];
  final List<int> _partial = <int>[];

  /// Raw output bytes, split into lines here.
  void add(List<int> data) {
    int from = 0;
    for (int i = 0; i < data.length; i++) {
      if (data[i] != 0x0A) continue;
      _partial.addAll(data.sublist(from, i));
      _line(utf8.decode(_partial, allowMalformed: true));
      _partial.clear();
      from = i + 1;
    }
    _partial.addAll(data.sublist(from));
  }

  /// One whole line.
  void addLine(String line) => _line(line);

  void _line(String raw) {
    final String l = raw.replaceAll(_ansi, '').replaceAll('\r', '');
    if (l.trim().isEmpty) return;
    _last.add(l);
    if (_last.length <= kHeavyResultTailLines) return;
    final String out = _last.removeAt(0);
    final bool Function(String line)? k = keep;
    if (k != null && _kept.length < kHeavyResultKeptLines && k(out)) {
      _kept.add(out);
    }
  }

  String get text {
    final List<String> last = <String>[
      ..._last,
      if (_partial.isNotEmpty)
        utf8
            .decode(_partial, allowMalformed: true)
            .replaceAll(_ansi, '')
            .replaceAll('\r', ''),
    ].where((String l) => l.trim().isNotEmpty).toList();
    final int over = last.length - kHeavyResultTailLines;
    final bool Function(String line)? k = keep;
    return <String>[
      ..._kept,
      if (over > 0 && k != null) ...last.take(over).where(k),
      ...last.skip(over > 0 ? over : 0),
    ].join('\n');
  }
}

/// The tree object of [checkout]'s working tree as it is now (tracked and
/// untracked files, .gitignore honoured), or null when git cannot tell.
/// Works on a copy of the index, so the checkout's own index is untouched;
/// the copy keeps the stat cache, so only changed files are hashed.
Future<String?> heavyWorkingTree(
  String checkout, {
  required Directory scratch,
}) async {
  File? copy;
  try {
    final ProcessResult where = await Process.run('git', <String>[
      '-C',
      checkout,
      'rev-parse',
      '--path-format=absolute',
      '--git-path',
      'index',
    ]);
    if (where.exitCode != 0) return null;
    final File index = File((where.stdout as String).trim());
    scratch.createSync(recursive: true);
    copy = File('${scratch.path}/index.$pid');
    if (index.existsSync()) {
      index.copySync(copy.path);
      // Keep the index's own mtime on the copy. git trusts a cached stat only
      // when the entry is older than the index file ("racy git"); a copy
      // stamped "now" would make an entry written in the same second as the
      // real index look settled, so a same-size edit within that second
      // (same mtime second, same size) goes unhashed. File.copySync keeps
      // the mtime on Windows / macOS but not on Linux. setLastModified may
      // round down, which only makes more entries racy (re-hashed): safe.
      copy.setLastModifiedSync(index.lastModifiedSync());
    } else if (copy.existsSync()) {
      copy.deleteSync();
    }
    final Map<String, String> env = <String, String>{
      'GIT_INDEX_FILE': copy.path,
      // Never wait on / take the checkout's own index lock.
      'GIT_OPTIONAL_LOCKS': '0',
    };
    final ProcessResult add = await Process.run('git', <String>[
      '-C',
      checkout,
      'add',
      '-A',
      '--',
      '.',
    ], environment: env);
    if (add.exitCode != 0) return null;
    final ProcessResult tree = await Process.run('git', <String>[
      '-C',
      checkout,
      'write-tree',
    ], environment: env);
    if (tree.exitCode != 0) return null;
    final String sha = (tree.stdout as String).trim();
    return RegExp(r'^[0-9a-f]{40,64}$').hasMatch(sha) ? sha : null;
  } on Object {
    return null;
  } finally {
    try {
      if (copy != null && copy.existsSync()) copy.deleteSync();
    } on Object {
      // Left for the next run to overwrite.
    }
  }
}

/// Repository paths that differ between git tree objects [before] and [after]
/// in [checkout], sorted; empty when git cannot tell.
Future<List<String>> heavyChangedFiles(
  String checkout,
  String before,
  String after,
) async {
  try {
    final ProcessResult r = await Process.run('git', <String>[
      '-C',
      checkout,
      'diff-tree',
      '--no-commit-id',
      '--name-only',
      '-r',
      '-z',
      before,
      after,
    ], stdoutEncoding: utf8);
    if (r.exitCode != 0) return const <String>[];
    return <String>[
      for (final String p in '${r.stdout}'.split('\x00'))
        if (p.isNotEmpty) p,
    ]..sort();
  } on Object {
    return const <String>[];
  }
}

/// Concise summary of changed repository paths for log lines.
String formatHeavyChangedFiles(List<String> files, {int limit = 5}) {
  if (files.isEmpty) return '';
  if (files.length <= limit) return files.join(', ');
  return '${files.take(limit).join(', ')}, ... (+${files.length - limit} more)';
}

/// What became of the tree a run started on, checked once it ended
/// (heavy.dart _Heavy.settle). The cache key is taken when the run starts;
/// a tree edited or removed while the run went on would otherwise have its
/// green remembered for content it was not (2026-12-02: a reference
/// worktree removed mid-run answered `No issues found!` and that green was
/// kept).
enum HeavyTreeAfterRun {
  /// No tree was fingerprinted at the start (not cacheable, no git): only
  /// [gone] can be told.
  unchecked,

  /// The same tree at the end as at the start.
  same,

  /// Different content at the end, or it could no longer be fingerprinted.
  changed,

  /// The checkout (or its `.git`) is gone.
  gone,
}

/// [before] / [after]: the working tree's object at the start / end
/// (heavyWorkingTree; null when not taken or git could not tell);
/// [exists]: the checkout and its `.git` are still there.
HeavyTreeAfterRun heavyTreeAfterRun({
  required String? before,
  required String? after,
  required bool exists,
}) {
  if (!exists) return HeavyTreeAfterRun.gone;
  if (before == null) return HeavyTreeAfterRun.unchecked;
  return after == before ? HeavyTreeAfterRun.same : HeavyTreeAfterRun.changed;
}

/// The exit code a run that ended with [code] reports, given what became of
/// its tree [t]: a run on a tree that is gone failed, whatever it said; a
/// green on a tree that changed under it is no verdict (it may be about
/// neither the old content nor the new). A red stays red (never
/// remembered).
int heavySettledExit(int code, HeavyTreeAfterRun t) => switch (t) {
  HeavyTreeAfterRun.gone => kHeavyTreeGoneExit,
  HeavyTreeAfterRun.changed when code == kHeavyOkExit => kHeavyTreeChangedExit,
  _ => code,
};

/// Whether a green that ended with tree [t] may be remembered: only when
/// the tree it started on is, provably, the one it ended on.
bool heavyMayRemember(HeavyTreeAfterRun t) => t == HeavyTreeAfterRun.same;
