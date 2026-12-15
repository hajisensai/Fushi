/// Pure selection logic for `tool/pre_push_check.dart`: which local checks a set
/// of changed files needs so that what CI would turn red is caught before push.
///
/// Measured 2026-09-20..30 on upstream: of 36 PRs whose CI caught a regression
/// the PR itself introduced, 15 were red ONLY on source-scan guards and 3 more
/// on guards plus other tests; `flutter analyze` failed once in 10 days. Agents
/// ran analyze + hand-picked targeted tests, so the guards that scan the files
/// they touched (named by path literal in the guard) and the directory-scanning
/// guards never ran before push. Directory-scanning guards are now selected by
/// the scan scope they declare (`// tests-for-changes:`, tool/tests_for_changes.dart).
library;

/// Budget mode (the default) for path-literal matching: [changed] triggers
/// [ref] only when [ref] IS that file, or a directory with at most
/// [maxDirFiles] files that contains it. tests_for_changes' wide rule also
/// fires on same-directory siblings and on directories of any size -- right for
/// "which guards could care", far too wide to run locally: replaying 36
/// regression PRs, a typical PR selected 600-1500 test files that way (3 files
/// changed under pages/implementations selected 782). A guard that enumerates a
/// large tree declares it as its scan scope instead, which always triggers.
bool budgetTrigger(
  String changed,
  String ref, {
  required bool Function(String) isDirectory,
  required int Function(String) dirFileCount,
  int maxDirFiles = 60,
}) {
  if (changed == ref) return true;
  if (!changed.startsWith('$ref/') || !isDirectory(ref)) return false;
  return dirFileCount(ref) <= maxDirFiles;
}

/// Match the same quoted substrings as the original per-key search, including
/// occurrences in comments. A many-file PR should not reread the entire source
/// for every changed package URI. Unusual keys retain literal matching.
class _QuotedKeys {
  _QuotedKeys(this.keys)
    : literal = <String>{
        for (final String k in keys)
          if (!k.startsWith('package:') || k.contains("'") || k.contains('"'))
            k,
      };

  final Set<String> keys;
  final Set<String> literal;

  Iterable<String> inSource(String source) sync* {
    for (final String k in literal) {
      if (source.contains("'$k'") || source.contains('"$k"')) yield k;
    }
    if (literal.length == keys.length) return;
    int start = 0;
    while ((start = source.indexOf('package:', start)) != -1) {
      final int uri = start;
      start += 'package:'.length;
      if (uri == 0) continue;
      final String quote = source[uri - 1];
      if (quote != "'" && quote != '"') continue;
      final int end = source.indexOf(quote, start);
      if (end < 0) continue;
      final String key = source.substring(uri, end);
      if (keys.contains(key) && !literal.contains(key)) yield key;
    }
  }
}

/// Splits [keys] into libraries imported by at most [hubLimit] of the tests in
/// [testSources] and "hubs" imported by more (app_model.dart,
/// preference_keys.dart, generated i18n ...). A hub change touches most of the
/// suite; locally it only keeps same-name tests and the guards, the sharded CI
/// suite covers the rest -- and the tool says so.
({Set<String> kept, Set<String> hubs}) splitHubImportKeys(
  Set<String> keys,
  Map<String, String> testSources, {
  int hubLimit = 40,
}) {
  if (hubLimit >= testSources.length || keys.isEmpty) {
    return (kept: keys.toSet(), hubs: <String>{});
  }
  final _QuotedKeys matcher = _QuotedKeys(keys);
  final Map<String, int> counts = <String, int>{};
  for (final String src in testSources.values) {
    for (final String key in matcher.inSource(src).toSet()) {
      counts[key] = (counts[key] ?? 0) + 1;
    }
  }
  final Set<String> kept = <String>{};
  final Set<String> hubs = <String>{};
  for (final String key in keys) {
    ((counts[key] ?? 0) > hubLimit ? hubs : kept).add(key);
  }
  return (kept: kept, hubs: hubs);
}

/// Packages whose tests CI never runs from the package loop (vendored / forks /
/// stubs, and fushi_torrent which needs a real DLL). Mirrors main.yml's `skip`.
const Set<String> kCiSkippedPackages = <String>{
  'flutter_inappwebview_windows',
  'gamepads_windows',
  'gamepads_android_stub',
  'fushi_torrent',
};

/// How CI lists the packages it also `dart analyze`s on their own (main.yml's
/// "Analyze packages that mount fushi_lints" step, from the repository root):
/// every package that mounts the fushi_lints analyzer plugin, whose
/// diagnostics only appear when that package itself is analyzed (`flutter
/// analyze` in fushi/ does not cover them). pre_push_check runs the same
/// command instead of keeping a copy of the list (a copy of four went stale
/// when fushi_anki / fushi_dictionary / fushi_music / fushi_rwkv mounted the
/// plugin); the parity guard pins that the step still runs it.
const List<String> kListLintMountsArgs = <String>[
  'run',
  'packages/fushi_lints/tool/gate.dart',
  '--list-mounts',
];

/// The packages a `--list-mounts` listing ([kListLintMountsArgs]) names: its
/// `packages/<name>` lines. `fushi` is left out, as CI's step leaves it out:
/// `flutter analyze` already covers it.
Set<String> separatelyAnalyzedPackagesOf(String listing) => <String>{
  for (final String line in listing.split('\n'))
    if (line.trim().startsWith('packages/'))
      line.trim().substring('packages/'.length),
};

/// `package:` URIs that import the library a changed file belongs to.
///
/// [packageNames] maps a `packages/<dir>` directory to its pubspec name.
/// [partOwner] is the `part of '<uri>'` target of the changed file when it is a
/// part (read by the caller; null for libraries or deleted files): a part is
/// never imported itself, its owning library is.
Set<String> importKeysForChange(
  String repoPath, {
  required Map<String, String> packageNames,
  String? partOwner,
}) {
  String libraryPath = repoPath;
  if (partOwner != null) {
    final int slash = repoPath.lastIndexOf('/');
    libraryPath = _normalize('${repoPath.substring(0, slash)}/$partOwner');
  }
  if (!libraryPath.endsWith('.dart')) return <String>{};
  final List<String> seg = libraryPath.split('/');
  if (seg.length > 2 && seg[0] == 'fushi' && seg[1] == 'lib') {
    return <String>{'package:fushi/${seg.sublist(2).join('/')}'};
  }
  if (seg.length > 3 && seg[0] == 'packages' && seg[2] == 'lib') {
    final String? name = packageNames[seg[1]];
    if (name == null) return <String>{};
    return <String>{'package:$name/${seg.sublist(3).join('/')}'};
  }
  return <String>{};
}

String _normalize(String path) {
  final List<String> out = <String>[];
  for (final String s in path.split('/')) {
    if (s == '..') {
      if (out.isNotEmpty) out.removeLast();
    } else if (s.isNotEmpty && s != '.') {
      out.add(s);
    }
  }
  return out.join('/');
}

/// `part of '<uri>';` target in [source], or null.
String? partOfTarget(String source) {
  final Match? m = RegExp(
    r'''^part of ['"]([^'"]+)['"];''',
    multiLine: true,
  ).firstMatch(source);
  return m?.group(1);
}

/// App tests (repo-root relative, under fushi/test/) affected through Dart
/// imports by [changed]:
/// * a changed `_test.dart` file itself;
/// * tests that import a changed library by its `package:` URI ([importKeys]);
/// * tests that import a changed non-test helper under fushi/test/ (matched by
///   `/<basename>'` in an import, over-selecting on name clashes on purpose);
/// * `<name>_test.dart` for a changed `<name>.dart`.
/// Barrel re-exports are deliberately NOT followed (they would select most of
/// the suite); the full sharded suite on CI stays the backstop for those.
Set<String> directImpactTests({
  required Iterable<String> changed,
  required Map<String, String> testSources,
  required Set<String> importKeys,
}) {
  final Set<String> out = <String>{};
  final Set<String> helperNames = <String>{};
  final Set<String> sameNameTests = <String>{};
  for (final String c in changed) {
    if (c.startsWith('fushi/test/') && c.endsWith('_test.dart')) {
      if (testSources.containsKey(c)) out.add(c);
      continue;
    }
    final String base = c.split('/').last;
    if (c.startsWith('fushi/test/') && base.endsWith('.dart')) {
      helperNames.add(base);
    }
    if (base.endsWith('.dart')) {
      sameNameTests.add('${base.substring(0, base.length - 5)}_test.dart');
    }
  }
  final _QuotedKeys matcher = _QuotedKeys(importKeys);
  for (final MapEntry<String, String> t in testSources.entries) {
    final String src = t.value;
    if (sameNameTests.contains(t.key.split('/').last) ||
        matcher.inSource(src).isNotEmpty ||
        helperNames.any(
          (String h) => src.contains("/$h'") || src.contains("'$h'"),
        )) {
      out.add(t.key);
    }
  }
  return out;
}

/// Packages under packages/ touched by [changed] whose tests CI runs.
Set<String> changedTestablePackages(Iterable<String> changed) => <String>{
  for (final String c in changed)
    if (c.startsWith('packages/') && c.split('/').length > 2) c.split('/')[1],
}..removeAll(kCiSkippedPackages);

/// Whether the JS behaviour suites CI runs in the build job are affected.
bool touchesJsSuites(Iterable<String> changed) => changed.any(
  (String c) =>
      c.startsWith('test/js/') ||
      c.startsWith('tools/browser-extension/') ||
      c.startsWith('fushi/assets/') ||
      c.endsWith('.js') ||
      c.endsWith('.mjs'),
);

/// Linux runners can take a longer argv than cmd.exe. Keep the number
/// of invocations minimal but avoid a final process for just one suite.
/// Re-check the actual command length after balancing the file count.
List<List<String>> appTestBatches(
  List<String> files, {
  required bool linux,
  required int maxFiles,
}) {
  if (!linux) return chunkByCommandLength(files, maxFiles: maxFiles);
  const int maxChars = 96000;
  final List<List<String>> initial = chunkByCommandLength(
    files,
    maxFiles: maxFiles,
    maxChars: maxChars,
  );
  if (initial.length < 2) return initial;
  final List<List<String>> balanced = chunkByCommandLength(
    files,
    maxFiles: (files.length / initial.length).ceil(),
    maxChars: maxChars,
  );
  return balanced.length == initial.length ? balanced : initial;
}

/// Share a kernel on large Linux CI batches only. Estimate the break-even
/// from the full shards' 1.4 s per-file compile cost and ~80 s cold startup.
/// The lightweight engines share a UI thread, so run one suite at a time.
({int concurrency, List<String> args}) appTestExecution({
  required bool linux,
  required bool sharedKernel,
  required int concurrency,
  required int files,
}) {
  final bool shared = linux && sharedKernel && files * 1.4 >= 80;
  return (
    concurrency: shared ? 1 : concurrency,
    args: <String>[
      '--exclude-tags',
      'golden',
      if (shared) '--experimental-faster-testing',
    ],
  );
}

/// Splits test paths into batches whose joined length stays under [maxChars]:
/// `flutter.bat` goes through cmd.exe on Windows (8191-char command line; the
/// rest of the flutter test invocation fits in the remaining ~690 chars).
/// [maxFiles] > 0 also caps each batch's file count, so a long selection is run
/// as several `flutter test` calls with the machine gate re-checked in between.
List<List<String>> chunkByCommandLength(
  List<String> paths, {
  int maxChars = 7500,
  int maxFiles = 0,
}) {
  final List<List<String>> batches = <List<String>>[];
  List<String> cur = <String>[];
  int len = 0;
  for (final String p in paths) {
    final bool full = maxFiles > 0 && cur.length >= maxFiles;
    if (cur.isNotEmpty && (full || len + p.length + 1 > maxChars)) {
      batches.add(cur);
      cur = <String>[];
      len = 0;
    }
    cur.add(p);
    len += p.length + 1;
  }
  if (cur.isNotEmpty) batches.add(cur);
  return batches;
}

/// Every descendant of [root] in a `(pid, parent pid)` table, deepest first,
/// [root] itself excluded: what has to go when a run is cut off, so that no
/// flutter_tester / frontend_server outlives the tool as an orphan.
List<int> descendantPids(int root, Iterable<(int, int)> table) {
  final Map<int, List<int>> children = <int, List<int>>{};
  for (final (int pid, int parent) in table) {
    if (pid == parent) continue;
    children.putIfAbsent(parent, () => <int>[]).add(pid);
  }
  final List<int> out = <int>[];
  // Reused pids can make the table cyclic: mark before descending.
  final Set<int> seen = <int>{root};
  void walk(int pid) {
    for (final int child in children[pid] ?? const <int>[]) {
      if (!seen.add(child)) continue;
      walk(child);
      out.add(child);
    }
  }

  walk(root);
  return out;
}
