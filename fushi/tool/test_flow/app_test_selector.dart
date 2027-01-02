/// Which app tests a set of changed files needs: the one implementation behind
/// `tool/pre_push_check.dart` (local pre-push run, CI's affected-tests job,
/// local_gate's fast selection) and the guard that keeps main.yml from sending
/// files to the fast gate it cannot select tests for
/// (test/build/fast_gate_selection_premise_guard_test.dart).
///
/// Five independent rules, a test is selected when any of them hits:
///
/// * scan scope: a declared `// tests-for-changes:` glob of the test or of a
///   file it imports matches a changed file;
/// * path literal: the test spells the path of a changed file, or of a small
///   directory holding it ([budgetTrigger]);
/// * helper: the same, one hop through a test helper;
/// * name: the test (or a file in its relative import closure) names the
///   changed file, whatever way it puts the directory together ([_byName]);
/// * import impact: Dart imports of the changed library
///   ([indexedImpactTests]).
library;

import 'dart:io';

import '../tests_for_changes.dart';
import 'pre_push_batches.dart';
import 'pre_push_selection.dart';

/// The tests one change set selects, by the rule that found them.
class AppTestSelection {
  const AppTestSelection({
    required this.byScope,
    required this.byPath,
    required this.byHelper,
    required this.byName,
    required this.byImport,
    required this.hubs,
  });

  /// Test -> the declared globs that matched.
  final Map<RepoPath, Set<String>> byScope;

  /// Test -> the path literals that matched.
  final Map<RepoPath, Set<RepoPath>> byPath;
  final Set<RepoPath> byHelper;

  /// Test -> the changed files it names.
  final Map<RepoPath, Set<RepoPath>> byName;
  final Set<RepoPath> byImport;

  /// Changed libraries skipped as import hubs ([splitHubImportKeys]).
  final Set<String> hubs;

  Set<RepoPath> get all => <RepoPath>{
    ...byScope.keys,
    ...byPath.keys,
    ...byHelper,
    ...byName.keys,
    ...byImport,
  };
}

/// Selects tests against one snapshot of the working tree. Reading and
/// indexing the suite costs seconds, [select] afterwards milliseconds.
class AppTestSelector {
  /// [candidates]: every file a later [select] may be asked about (the change
  /// set; the guard passes all tracked files). [tracked]: the files of the
  /// repository, to tell a file name that means one file from a common one.
  AppTestSelector(
    this.fs, {
    required Iterable<RepoPath> candidates,
    required Iterable<RepoPath> tracked,
    this.maxDirFiles = 60,
  }) {
    index = buildReferenceIndex(
      fs,
      onTest: (RepoPath path, String source) => testSources[path] = source,
      onClosure: (RepoPath test, List<RepoPath> files) =>
          _closures[test] = files,
      sources: _sources,
    );
    _files = <RepoPath>{...tracked, ...candidates}.toList();
    for (final RepoPath f in _files) {
      _filesNamed.update(_baseName(f), (int n) => n + 1, ifAbsent: () => 1);
    }
    _names = _NameIndex(candidates.map(_baseName));
    final Set<RepoPath> seen = <RepoPath>{};
    _closures.forEach((RepoPath test, List<RepoPath> files) {
      for (final RepoPath f in files) {
        (_importers[f] ??= <RepoPath>{}).add(test);
        if (seen.add(f)) _names.add(f, _sources[f]!);
      }
    });
    index.forEach((RepoPath test, TestTriggerFace face) {
      for (final RepoPath ref in face.triggeringPaths) {
        (_testsByRef[ref] ??= <RepoPath>{}).add(test);
      }
      for (final String glob in face.declaredGlobs) {
        (_testsByGlob[glob] ??= <RepoPath>{}).add(test);
      }
    });
    for (final RepoPath path in _files) {
      if (!path.startsWith('fushi/test/') ||
          !path.endsWith('.dart') ||
          path.endsWith('_test.dart')) {
        continue;
      }
      final String? source = _sources.putIfAbsent(path, () {
        final File file = File('${fs.root.path}/$path');
        return file.existsSync() ? file.readAsStringSync() : null;
      });
      if (source == null) continue;
      _testsByHelper[_baseName(path)] = <RepoPath>{};
      for (final RepoPath ref in _refsOf(path)) {
        (_helpersByRef[ref] ??= <String>{}).add(_baseName(path));
      }
    }
    testSources.forEach((RepoPath test, String source) {
      for (final RegExpMatch m in _dartUriEnd.allMatches(source)) {
        _testsByHelper[m[1]!]?.add(test);
      }
    });
  }

  /// The file name an import URI ends in.
  static final RegExp _dartUriEnd = RegExp(r"(?<=['/])([^'/\n]+\.dart)'");

  final RepoFs fs;
  final int maxDirFiles;

  /// Test -> its source.
  final Map<RepoPath, String> testSources = <RepoPath, String>{};

  /// Test -> its trigger face (tests_for_changes.dart).
  late final Map<RepoPath, TestTriggerFace> index;

  final Map<RepoPath, String?> _sources = <RepoPath, String?>{};

  /// Test -> itself and the repository files it pulls in by relative imports.
  final Map<RepoPath, List<RepoPath>> _closures = <RepoPath, List<RepoPath>>{};

  /// File -> the tests whose closure holds it.
  final Map<RepoPath, Set<RepoPath>> _importers = <RepoPath, Set<RepoPath>>{};

  /// The tracked files and the candidates (which may be new or deleted).
  late final List<RepoPath> _files;

  /// Base name -> how many of [_files] carry it.
  final Map<String, int> _filesNamed = <String, int>{};
  late final _NameIndex _names;

  /// Path literal / declared glob -> the tests it triggers.
  final Map<RepoPath, Set<RepoPath>> _testsByRef = <RepoPath, Set<RepoPath>>{};
  final Map<String, Set<RepoPath>> _testsByGlob = <String, Set<RepoPath>>{};

  /// Path literal -> the base names of the test helpers spelling it, and
  /// helper base name -> the tests importing it.
  final Map<RepoPath, Set<String>> _helpersByRef = <RepoPath, Set<String>>{};
  final Map<String, Set<RepoPath>> _testsByHelper = <String, Set<RepoPath>>{};
  final Map<RepoPath, int> _dirFiles = <RepoPath, int>{};
  final Map<RepoPath, Set<RepoPath>> _refs = <RepoPath, Set<RepoPath>>{};
  final Map<String, RegExp> _globs = <String, RegExp>{};

  AppTestSelection select(
    Iterable<RepoPath> changed, {
    required Set<String> importKeys,
    required int hubLimit,
    bool wide = false,
  }) {
    bool triggers(RepoPath c, RepoPath ref) => wide
        ? changeTriggersReference(c, ref, fs)
        : budgetTrigger(
            c,
            ref,
            isDirectory: fs.isDirectory,
            dirFileCount: _dirFileCount,
            maxDirFiles: maxDirFiles,
          );
    // Path literals go through the budget rule; a declared scan scope
    // (`// tests-for-changes: <glob>` in the test or a helper it imports
    // relatively) always triggers: that is how a directory-enumerating guard is
    // selected whatever tree it scans. Which guards must declare is enforced by
    // test/tools/scan_scope_declaration_guard_test.dart (2026-12-02: the
    // hand-kept batch table in docs/agent/fast-workflow.md missed
    // regex_declaration_body_guard_test, which scans test/, so a PR that only
    // added a test file did not select it).
    final Map<RepoPath, Set<RepoPath>> byPath = <RepoPath, Set<RepoPath>>{};
    // One hop through shared test helpers: many guards read their target via a
    // corpus helper (e.g. test/pages/video_fushi_page_source_corpus.dart), so
    // the path literal lives in the helper, not the test, and the per-test
    // index cannot see it (replay of 36 regression PRs missed
    // video_orientation_fullscreen_guard_test this way).
    final Set<RepoPath> byHelper = <RepoPath>{};
    for (final RepoPath c in changed) {
      // The budget rule only accepts the file itself or a directory above it;
      // the wide one also a sibling, so it looks at every literal.
      final Iterable<RepoPath> refs = wide
          ? <RepoPath>{..._testsByRef.keys, ..._helpersByRef.keys}
          : _selfAndAncestors(c);
      for (final RepoPath ref in refs) {
        final Set<RepoPath>? tests = _testsByRef[ref];
        final Set<String>? helpers = _helpersByRef[ref];
        if ((tests == null && helpers == null) || !triggers(c, ref)) continue;
        for (final RepoPath test in tests ?? const <RepoPath>{}) {
          (byPath[test] ??= <RepoPath>{}).add(ref);
        }
        for (final String helper in helpers ?? const <String>{}) {
          byHelper.addAll(_testsByHelper[helper]!);
        }
      }
    }
    final Map<RepoPath, Set<String>> byScope = <RepoPath, Set<String>>{};
    _testsByGlob.forEach((String glob, Set<RepoPath> tests) {
      final RegExp pattern = _globs.putIfAbsent(glob, () => globToRegExp(glob));
      if (!changed.any(pattern.hasMatch)) return;
      for (final RepoPath test in tests) {
        (byScope[test] ??= <String>{}).add(glob);
      }
    });
    // What names a changed test or helper comes from the indexes below; only
    // the imports of [importKeys] are left to look for.
    final ({Set<String> tests, Set<String> hubs}) impact = indexedImpactTests(
      changed: const <RepoPath>[],
      testSources: testSources,
      importKeys: importKeys,
      hubLimit: hubLimit,
    );
    return AppTestSelection(
      byScope: byScope,
      byPath: byPath,
      byHelper: byHelper,
      byName: _byName(changed),
      byImport: <RepoPath>{...impact.tests, ..._directlyTied(changed)},
      hubs: impact.hubs,
    );
  }

  /// [directImpactTests] of [changed] itself, by the indexes: the changed tests,
  /// those of the same name as a changed file, and those importing a changed
  /// helper. It goes through every test source for each call; the guard asks
  /// about every tracked file.
  Set<RepoPath> _directlyTied(Iterable<RepoPath> changed) {
    final Set<RepoPath> out = <RepoPath>{};
    for (final RepoPath c in changed) {
      final String base = _baseName(c);
      final bool inTest = c.startsWith('fushi/test/');
      if (inTest && c.endsWith('_test.dart')) {
        if (testSources.containsKey(c)) out.add(c);
        continue;
      }
      if (!base.endsWith('.dart')) continue;
      final String stem = base.substring(0, base.length - '.dart'.length);
      out.addAll(_testsNamed['${stem}_test.dart'] ?? const <RepoPath>[]);
      if (!inTest) continue;
      // A helper that is gone is in no index.
      out.addAll(
        _testsByHelper[base] ??
            directImpactTests(
              changed: <RepoPath>[c],
              testSources: testSources,
              importKeys: const <String>{},
            ),
      );
    }
    return out;
  }

  late final Map<String, List<RepoPath>> _testsNamed = () {
    final Map<String, List<RepoPath>> out = <String, List<RepoPath>>{};
    for (final RepoPath test in testSources.keys) {
      (out[_baseName(test)] ??= <RepoPath>[]).add(test);
    }
    return out;
  }();

  /// Tests that name a changed file. The path rules need the whole path (or a
  /// small directory) in one literal; a guard that keeps the directory in a
  /// constant and appends the file name (`'$_dir/$name.java'`, a list of
  /// names, a class member) only shows them "a directory with hundreds of
  /// files", which triggers nothing. 2026-12-22: changing
  /// FloatingBallGeometry.java did not select the one test that compares it
  /// with the Dart side, and 36 more files were missed the same way.
  ///
  /// The file name decides: a test hits when its source, or a file in its
  /// relative import closure, contains it. A name several tracked files share
  /// (AndroidManifest.xml, README.md) additionally needs a path literal in the
  /// same closure that is an ancestor directory of the changed file.
  Map<RepoPath, Set<RepoPath>> _byName(Iterable<RepoPath> changed) {
    final Map<RepoPath, Set<RepoPath>> out = <RepoPath, Set<RepoPath>>{};
    for (final RepoPath c in changed) {
      final String name = _baseName(c);
      final bool common = (_filesNamed[name] ?? 1) > 1;
      final Set<RepoPath> tests = <RepoPath>{
        for (final RepoPath f in _names.filesNaming(name)) ...?_importers[f],
      };
      for (final RepoPath test in tests) {
        final Set<RepoPath> fixtures = index[test]!.ignoredPaths;
        if (fixtures.any((RepoPath p) => c == p || c.startsWith('$p/'))) {
          continue;
        }
        if (common &&
            !_closures[test]!.any(
              (RepoPath f) =>
                  _refsOf(f).any((RepoPath r) => c == r || c.startsWith('$r/')),
            )) {
          continue;
        }
        (out[test] ??= <RepoPath>{}).add(c);
      }
    }
    return out;
  }

  Set<RepoPath> _refsOf(RepoPath file) =>
      index[file]?.referencedPaths ??
      _refs.putIfAbsent(
        file,
        () => extractRepoPathReferences(_sources[file]!, fs),
      );

  int _dirFileCount(RepoPath dir) => _dirFiles.putIfAbsent(
    dir,
    () => _files.where((RepoPath f) => f.startsWith('$dir/')).length,
  );
}

Iterable<RepoPath> _selfAndAncestors(RepoPath path) sync* {
  for (int end = path.length; end > 0; end = path.lastIndexOf('/', end - 1)) {
    yield path.substring(0, end);
  }
}

String _baseName(String path) => path.substring(path.lastIndexOf('/') + 1);

/// Which source files contain which of a fixed set of file names.
class _NameIndex {
  _NameIndex(Iterable<String> names) {
    for (final String name in names) {
      if (!_wanted.add(name)) continue;
      final int dot = name.lastIndexOf('.');
      if (dot > 0) {
        (_stems[name.substring(0, dot)] ??= <String>{}).add(name);
      }
      if (!name.codeUnits.every(_isNameChar)) _unusual.add(name);
    }
  }

  final Set<String> _wanted = <String>{};

  /// `FloatingBall` -> `FloatingBall.java`.
  final Map<String, Set<String>> _stems = <String, Set<String>>{};

  /// Wanted names with characters outside [_isNameChar]: searched literally.
  final Set<String> _unusual = <String>{};
  final Map<String, Set<RepoPath>> _files = <String, Set<RepoPath>>{};

  Set<RepoPath> filesNaming(String name) => _files[name] ?? const <RepoPath>{};

  /// `import` / `export` / `part` directives: import impact, not a name.
  static final RegExp _directive = RegExp(
    r'''^(?:import|export|part)\s[^;]*;''',
    multiLine: true,
  );
  static final RegExp _commentLine = RegExp(r'^\s*//.*$', multiLine: true);

  void add(RepoPath file, String source) {
    String text = source.replaceAll(_directive, '');
    // A comment in a test counts, as in tests_for_changes.dart (it says what
    // the test is about); a tool a test imports mentions its neighbours in
    // comments all the time.
    if (!file.startsWith('fushi/test/')) {
      text = text.replaceAll(_commentLine, '');
    }
    void hit(String name) => (_files[name] ??= <RepoPath>{}).add(file);
    // Interpolated names (`'$name.java'`) with the stems listed elsewhere.
    final Set<String> extensions = <String>{};
    final Set<String> quoted = <String>{};
    final int length = text.length;
    int i = 0;
    while (i < length) {
      if (!_isNameChar(text.codeUnitAt(i))) {
        i++;
        continue;
      }
      final int start = i;
      while (i < length && _isNameChar(text.codeUnitAt(i))) {
        i++;
      }
      int end = i;
      // The full stop of a sentence.
      while (end > start && text.codeUnitAt(end - 1) == 0x2e) {
        end--;
      }
      if (end == start) continue;
      final String token = text.substring(start, end);
      if (_wanted.contains(token)) hit(token);
      final int before = start == 0 ? 0 : text.codeUnitAt(start - 1);
      if (before == 0x24 /* $name.ext */ || before == 0x7d /* ${..}.ext */ ) {
        final int dot = token.indexOf('.');
        if (dot >= 0) extensions.add(token.substring(dot));
      } else if ((before == 0x27 || before == 0x22) &&
          end < length &&
          text.codeUnitAt(end) == before &&
          _stems.containsKey(token)) {
        quoted.add(token);
      }
    }
    if (extensions.isNotEmpty) {
      for (final String stem in quoted) {
        for (final String name in _stems[stem]!) {
          if (extensions.contains(name.substring(stem.length))) hit(name);
        }
      }
    }
    for (final String name in _unusual) {
      if (text.contains(name)) hit(name);
    }
  }

  static bool _isNameChar(int c) =>
      (c >= 0x61 && c <= 0x7a) ||
      (c >= 0x41 && c <= 0x5a) ||
      (c >= 0x30 && c <= 0x39) ||
      c == 0x5f || // _
      c == 0x2e || // .
      c == 0x2d || // -
      c == 0x2b; // +
}
