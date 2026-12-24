// 守卫：main.yml 不判全量的文件，快门选测必须选中每一个点名它的应用测试。
//
// main.yml 的 plan 把一批路径留在快门（Android 源码、根 tool/、ci/ 的设备脚本、dist_test、耗时表、
// 原生目录的 .md、docs …），理由是「它们只会被应用测试当文本读，读它们的测试选得中」。这句话不成立时
// gate 照样绿，回归要到合并后的 develop 才红，所以在这里对真实仓库逐文件核对，而不是写在注释里：
// 2026-12-22 收窄时守卫只核对了正则字符串，实际有 37 个文件漏选（只写目录常量、文件名另外拼的守卫）。
//
// 「点名」由本文件自己从字面量推出来，不经过选测器的提取代码（不然是拿选测器证明选测器）：
// - 测试或它相对 import 的测试 helper 里有一个以该文件名结尾的字符串字面量；
// - 文件名在仓库里不唯一（AndroidManifest.xml、README.md …）时，还要有字面量写出它所在的目录。
//
// 扫描面：判定要全仓库文件清单与全部测试源码，随任何改动都跑（声明随 tests_for_changes.dart 带入）。
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart' show parseString;
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../../tool/local_gate.dart' show parseFullSuitePattern;
import '../../tool/test_flow/app_test_selector.dart';
import '../../tool/tests_for_changes.dart';
import '../helpers/dart_decl_ast.dart' show nodesOf;

final RegExp _fileName = RegExp(r'^[\w.+@-]+\.\w+$');
final RegExp _path = RegExp(r'^(?:[\w.+@-]+/)*[\w.+@-]+$');
final RegExp _leadingDots = RegExp(r'^/?(?:\.{1,2}/)*');

/// [source] 里的字符串字面量写出的文件名与路径（import / export / part 的 URI 不算）：
/// - 文件名：以它结尾的字面量，`'…/Foo.java'`、`'$_dir/Foo.java'`、`'Foo.java'`；
/// - 路径：去掉 `../` 与插值前缀的那段，用来判「写出了那个目录」。
(Set<String>, Set<String>) _literalsIn(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final Set<String> names = <String>{};
  final Set<String> paths = <String>{};
  for (final SingleStringLiteral literal in nodesOf<SingleStringLiteral>(
    unit,
  )) {
    if (literal.thisOrAncestorOfType<Directive>() != null) continue;
    final (String tail, bool whole) = switch (literal) {
      final SimpleStringLiteral s => (s.value, true),
      final StringInterpolation s => (s.lastString.value, false),
    };
    final int slash = tail.lastIndexOf('/');
    final String name = tail.substring(slash + 1);
    if ((whole || slash >= 0) && _fileName.hasMatch(name)) names.add(name);
    final String path =
        (tail.endsWith('/') ? tail.substring(0, tail.length - 1) : tail)
            .replaceFirst(_leadingDots, '');
    if (_path.hasMatch(path)) paths.add(path);
  }
  return (names, paths);
}

String _name(String path) => path.substring(path.lastIndexOf('/') + 1);

void main() {
  late final RepoFs fs;
  late final AppTestSelector selector;
  late final RegExp full;

  /// 不判全量的文件 → 点名它的测试。
  late final Map<RepoPath, Set<RepoPath>> named;

  AppTestSelection select(RepoPath file) =>
      selector.select(<RepoPath>[file], importKeys: <String>{}, hubLimit: 0);

  setUpAll(() {
    fs = RepoFs(locateRepoRoot(Directory.current));
    final List<RepoPath> tracked = gitTrackedFiles(fs.root.path);
    selector = AppTestSelector(fs, candidates: tracked, tracked: tracked);
    full = parseFullSuitePattern(
      File('${fs.root.path}/.github/workflows/main.yml').readAsStringSync(),
    )!;

    final Map<RepoPath, String?> sources = <RepoPath, String?>{
      ...selector.testSources,
    };
    String? read(RepoPath path) => sources.putIfAbsent(path, () {
      final File f = File('${fs.root.path}/$path');
      return f.existsSync() ? f.readAsStringSync() : null;
    });
    final Map<RepoPath, List<RepoPath>> imports = <RepoPath, List<RepoPath>>{};
    final Map<RepoPath, (Set<String>, Set<String>)> literals =
        <RepoPath, (Set<String>, Set<String>)>{};
    (Set<String>, Set<String>) literalsOf(RepoPath path) =>
        literals.putIfAbsent(path, () => _literalsIn(read(path)!));

    final Map<String, List<RepoPath>> byName = <String, List<RepoPath>>{};
    for (final RepoPath f in tracked) {
      (byName[_name(f)] ??= <RepoPath>[]).add(f);
    }
    named = <RepoPath, Set<RepoPath>>{};
    for (final RepoPath test in listAppTestFiles(fs)) {
      final Set<String> names = <String>{};
      final Set<String> paths = <String>{};
      for (final RepoPath f in relativeImportClosure(
        test,
        read,
        imports: imports,
      )) {
        if (!f.startsWith('fushi/test/')) continue;
        final (Set<String> n, Set<String> p) = literalsOf(f);
        names.addAll(n);
        paths.addAll(p);
      }
      final Set<RepoPath> fixtures = extractDeclaredIgnoredPaths(read(test)!);
      for (final String name in names) {
        final List<RepoPath> files = byName[name] ?? const <RepoPath>[];
        for (final RepoPath f in files) {
          if (full.hasMatch(f)) continue;
          if (fixtures.any((RepoPath p) => f == p || f.startsWith('$p/'))) {
            continue;
          }
          if (files.length > 1) {
            final int slash = f.lastIndexOf('/');
            if (slash < 0) continue;
            final String dir = f.substring(0, slash);
            // 测试的 cwd 是 fushi/：两种写法都算；整条路径写在一个字面量里也算。
            final String local = dir.startsWith('fushi/')
                ? dir.substring('fushi/'.length)
                : dir;
            if (!<String>[
              dir,
              local,
              f,
              '$local/$name',
            ].any((String p) => p.contains('/') && paths.contains(p))) {
              continue;
            }
          }
          (named[f] ??= <RepoPath>{}).add(test);
        }
      }
    }
  });

  test('不判全量的每个文件：点名它的测试全部选中', () {
    final List<String> missed = <String>[];
    named.forEach((RepoPath file, Set<RepoPath> tests) {
      final Set<RepoPath> gone = tests.difference(select(file).all);
      if (gone.isNotEmpty) missed.add('$file 漏选 ${gone.join('、')}');
    });
    expect(
      missed,
      isEmpty,
      reason:
          '改了这些文件时快门不跑点名它们的测试，gate 却会绿。修 '
          'tool/test_flow/app_test_selector.dart 的规则；修不了就把路径放回 main.yml plan 的全量 '
          'pattern。\n${missed.join('\n')}',
    );
  });

  test('核对不是空的：移出全量的每棵树都有被点名的文件', () {
    int count(RegExp tree) => named.keys.where(tree.hasMatch).length;
    expect(
      count(RegExp('^(fushi/android/|packages/[^/]+/android/)')),
      greaterThan(60),
    );
    expect(count(RegExp('^tool/')), greaterThan(30));
    expect(count(RegExp('^fushi/tool/dist_test/')), greaterThan(5));
    // 按文件名命中的规则在起作用：拿掉它，Android 源码就有守卫选不中。
    final int byNameOnly = named.keys
        .where((RepoPath f) => f.startsWith('fushi/android/'))
        .where((RepoPath f) {
          final AppTestSelection s = select(f);
          return named[f]!.any(
            (RepoPath t) =>
                s.byName.containsKey(t) &&
                !s.byPath.containsKey(t) &&
                !s.byHelper.contains(t) &&
                !s.byScope.containsKey(t),
          );
        })
        .length;
    expect(byNameOnly, greaterThan(20));
  });

  test('审查时漏掉的实例', () {
    const String java = 'fushi/android/app/src/main/java/app/fushi/reader';
    for (final (String file, String test) in <(String, String)>[
      (
        '$java/FloatingBallGeometry.java',
        'system_floating_ball_native_guard_test.dart',
      ),
      ('$java/AnkiDroidTarget.java', 'ankidroid_live_target_test.dart'),
      ('$java/AnkiUris.java', 'direct_anki_provider_contract_test.dart'),
    ]) {
      expect(full.hasMatch(file), isFalse, reason: file);
      expect(select(file).all.map(_name), contains(test), reason: file);
    }
  });
}
