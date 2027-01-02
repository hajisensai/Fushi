// 选测器自己的判定读整个仓库的目录布局（`RepoFs`）与 git 清单，仓库里改哪里都可能改变它的
// 输出：import 它的自测随任何改动都跑（kBroadScopeGlobs 登记了理由）。
// tests-for-changes: **
// 由改动文件推导「必须加跑哪些测试」。
//
// ## 为什么要有这个工具
//
// 扫 Dart 源码树的目录枚举型守卫在自己文件里用 `// tests-for-changes: <glob>` 声明
// 扫描面（下文 [extractDeclaredTriggerGlobs]；漏声明由
// `test/tools/scan_scope_declaration_guard_test.dart` 守）。真正会漏的是另一半：
// **读 native / 非 Dart 树的守卫**（`fushi/windows`、`fushi/android`、
// `packages/*/windows`、`native/`、`tools/browser-extension`、`.github/workflows`、
// `third_party/` …）。它们的触发面不在 Dart 树里，整批清单抓不到，于是文档里
// 长期挂着一份**手写的 9 个测试名**当「按触发条件加跑」清单。
//
// 那份名字表的分类维度是「资产种类」（workflow / 扩展 / 二进制 / native），
// 而真实触发面的维度是「哪棵源码树」。两者不对齐，结果是五棵最大的 native 树里
// 只有一棵被点了一个名——改一行 `fushi/windows/runner/*.cpp` 会牵动十几条守卫，
// 清单一条都没提。**这是「合入的 PR 把红带进 develop」的共同根因之一。**
//
// ## 判据：不再点名，改为从仓库现状推导
//
// 每条这类守卫都必须在源码里写出它要读的路径（否则它读不到东西）。所以
// **测试文件自己的路径字面量就是触发面的真相源**：
//
//   改动文件 F 触发测试 T  ⟺  T 的源码里引用了某个仓库路径 P，且 F 落在 P 底下。
//
// 这个判据比手写名字表稳，关键在于**耦合**：被提取的字符串和被守卫断言存在的
// 路径是同一个文件里的同一个字面量。树改名时，守卫必须改那个字面量（不然它自己
// 就红了），于是索引自动跟着走。名字表没有这种耦合，只会烂。
//
// ## 有意的偏置：过度触发，不漏触发
//
// 漏一条 ⇒ 红带进 develop（本仓已发生 3 次）；多跑一条 ⇒ 多花几秒。两者代价不
// 对称，所以所有取舍一律偏向多输出：
//
// - **不剥注释**。注释里点名一棵树，本身就是「这个测试和那棵树有关」的证据；
//   而且 `tool/` 下没法 import `test/helpers/source_guard.dart`（它依赖
//   `package:flutter_test`），自己再写一遍词法器只会多一处会烂的实现。
// - 路径候选取**后缀最长匹配**，并且允许补 `fushi/` 前缀（测试的 cwd 是
//   `fushi/`，`'windows/runner/x.cpp'` 这种写法指的是 `fushi/windows/...`）。
// - 引用到**文件**时，同目录的其它文件也算触发（新增文件才不会被漏掉）。
//
// 唯一的收敛手段是**磁盘存在性**：候选路径必须真的在仓库里存在。这既滤掉了 URL、
// 正则、临时目录，也让规则跟着仓库自动更新。
//
// ## 用法
//
//   cd fushi
//   dart tool/tests_for_changes.dart --base=origin/develop
//   dart tool/tests_for_changes.dart fushi/windows/runner/flutter_window.cpp
//   dart tool/tests_for_changes.dart --base=origin/develop --explain
//   dart tool/tests_for_changes.dart --stats
//   dart tool/tests_for_changes.dart --scope-guards   # 合并后必跑的目录枚举型守卫
//   dart tool/tests_for_changes.dart --scope-guards=all   # 声明了扫描面的全部测试
//
// 输出是相对 `fushi/` 的测试路径，每行一个，经管道交给 dist_test 的清单入口：
//
//   cd fushi && dart tool/tests_for_changes.dart --base=origin/develop \
//     | dart tool/dist_test.dart --files-from=-
//
// 不用 `$(…)` 展开到命令行：Windows 上的 `dart` 是 dart.bat，cmd.exe 一条命令
// 8191 字符封顶，几百条路径在那一层就「命令行太长」（test_flow/path_list_file.dart）。
//
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'test_flow/git_changed_paths.dart';

/// 仓库根相对路径，一律 POSIX 分隔符、无前导 `./`。
typedef RepoPath = String;

/// 「容器目录」：底下装的是互不相干的多个域，整棵树当一个触发单元没有意义。
///
/// 只有这两个是硬编码的名字，而且它们的腐烂是**响的**不是**哑的**——
/// `tests_for_changes_guard_test.dart` 断言两者都存在且各含 ≥5 个子目录，
/// 仓库真改了布局会当场红。
const Set<RepoPath> kContainerDirs = <RepoPath>{'fushi', 'packages'};

/// 非源码、且**各机器有无不一致**的目录名。
///
/// 它们必须被排除，理由不是「没用」而是「会让索引因机器而异」：本机有
/// `fushi/build/windows/x64/...`、CI 的干净 checkout 没有，同一条路径字面量
/// 在两处解析成不同深度，于是本机推导出的测试集和 CI 的不一样。索引必须只由
/// **入库内容**决定。
const Set<String> kNonSourceDirs = <String>{
  'build',
  '.dart_tool',
  '.gradle',
  '.codex-test',
  '.worktrees',
  'node_modules',
  'Pods',
};

/// 路径字面量触发时默认跳过的 Dart 源码树（`--include-dart` 关掉这层过滤）。
///
/// 这些树里的路径字面量几乎每条测试都有，按字面量同目录规则输出会把结果淹掉。
/// 扫这些树的守卫不靠字面量被选中：它们在文件里用 `// tests-for-changes:` 声明扫描面，
/// 声明的 glob 对任何改动都生效（[selectTestsForChanges]），声明齐不齐由
/// `test/tools/scan_scope_declaration_guard_test.dart` 守。
const List<String> kDefaultBatchCoveredGlobs = <String>[
  'fushi/lib/',
  'fushi/test/',
  'fushi/integration_test/',
];

/// 仓库磁盘视图。抽成对象是为了让守卫测试能对着真仓库跑同一份逻辑，
/// 而不必把 `Directory` 到处传。
class RepoFs {
  RepoFs(this.root);

  /// 仓库根目录（含 `fushi/pubspec.yaml` 与 `native/`）。
  final Directory root;

  final Map<RepoPath, bool> _existsCache = <RepoPath, bool>{};
  final Map<RepoPath, bool> _isDirCache = <RepoPath, bool>{};
  final Map<RepoPath, Set<String>> _entriesCache = <RepoPath, Set<String>>{};
  Set<RepoPath>? _topLevelCache;

  String _abs(RepoPath repoPath) =>
      repoPath.isEmpty ? root.path : '${root.path}/$repoPath';

  /// 某个目录下的直接子项名。**大小写按磁盘原样**。
  Set<String> _entriesOf(RepoPath dirRepoPath) =>
      _entriesCache.putIfAbsent(dirRepoPath, () {
        final Directory dir = Directory(_abs(dirRepoPath));
        if (!dir.existsSync()) return const <String>{};
        try {
          return dir
              .listSync(followLinks: false)
              .map(
                (FileSystemEntity e) =>
                    e.path.replaceAll('\\', '/').split('/').last,
              )
              .toSet();
        } on FileSystemException {
          return const <String>{};
        }
      });

  /// 仓库里是否真有这个路径（文件或目录），**逐段精确大小写比对**。
  ///
  /// 不能直接用 `existsSync`：Windows 的 NTFS 大小写不敏感，且会静默吃掉路径段
  /// 末尾的空格与点。于是注释里的「Android/iOS/macOS/Windows/Linux」会被判成
  /// `fushi/Linux` 存在——**在 Linux CI 上却不存在**，同一份索引两个平台两个样。
  /// 逐段比对目录列表把这两类幽灵一次性掐掉。
  bool exists(RepoPath repoPath) => _existsCache.putIfAbsent(repoPath, () {
    final List<String> segments = repoPath.split('/');
    RepoPath cursor = '';
    for (final String seg in segments) {
      if (seg.isEmpty) return false;
      if (!_entriesOf(cursor).contains(seg)) return false;
      cursor = cursor.isEmpty ? seg : '$cursor/$seg';
    }
    return true;
  });

  /// 这个路径是不是目录。
  bool isDirectory(RepoPath repoPath) => _isDirCache.putIfAbsent(
    repoPath,
    () => exists(repoPath) && Directory(_abs(repoPath)).existsSync(),
  );

  /// 仓库根下的一级目录名（含 `.github`）。**运行时枚举，不硬编码。**
  Set<RepoPath> topLevelDirs() => _topLevelCache ??= <RepoPath>{
    for (final String name in _entriesOf(''))
      if (name != '.git' && Directory(_abs(name)).existsSync()) name,
  };
}

/// git 跟踪的全部文件，仓库根相对。
List<RepoPath> gitTrackedFiles(String root) {
  final ProcessResult listed = Process.runSync(
    'git',
    <String>['ls-files', '-z'],
    workingDirectory: root,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (listed.exitCode != 0) {
    throw StateError('$root 里 git ls-files 失败：${listed.stderr}');
  }
  return <RepoPath>[
    for (final String f in (listed.stdout as String).split('\x00'))
      if (f.isNotEmpty) f,
  ];
}

/// 从 [start] 起向上找仓库根：以 `fushi/pubspec.yaml` + `native/` 同时存在为准。
Directory locateRepoRoot(Directory start) {
  Directory dir = start.absolute;
  for (int depth = 0; depth < 12; depth++) {
    final bool hasApp = File('${dir.path}/fushi/pubspec.yaml').existsSync();
    final bool hasNative = Directory('${dir.path}/native').existsSync();
    if (hasApp && hasNative) return dir;
    final Directory parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  throw StateError(
    '定位不到仓库根（找不到 fushi/pubspec.yaml + native/）：'
    '${start.absolute.path}',
  );
}

/// 把任意写法的路径候选归一成仓库根相对路径；无法归一则返回 `null`。
///
/// 归一规则（按顺序试，取第一个在磁盘上存在的）：
/// 1. 丢掉 `.` / `..` / 空段；
/// 2. 从最长后缀往最短试，要求首段是仓库一级目录；
/// 3. 同一后缀内，**从最长前缀往最短退**，落到最近的一个真实存在的祖先；
/// 4. 都不成时，给各级后缀补 `fushi/` 前缀再走一遍（测试 cwd 是 `fushi/`）。
///
/// 第 3 步不是可有可无的收尾，它兜住三类实测漏网：
/// - 指向**构建产物**的路径（`native/galgame_hook/dist` 磁盘上不存在）；
/// - 注释里的**省略写法**（`packages/flutter_inappwebview_windows/.../x.cpp`）；
/// - 被删/被改名的叶子文件。
/// 三类都属于「这个测试确实关心那棵树」，退到最近祖先是正确的过度触发。
///
/// 最后拒绝 [kContainerDirs]——它们太宽，等于「整个仓库」。
RepoPath? normalizeRepoPath(String candidate, RepoFs fs) {
  // `C:/x`、`a*b` 之类不可能是仓库路径，而且在 Windows 上 existsSync 会直接抛。
  if (_illegalPathChar.hasMatch(candidate)) return null;
  final List<String> segments = candidate
      .replaceAll('\\', '/')
      .split('/')
      .where((String s) => s.isNotEmpty && s != '.' && s != '..')
      .toList();
  if (segments.isEmpty) return null;

  final Set<RepoPath> topLevel = fs.topLevelDirs();
  RepoPath? best;
  int bestDepth = 0;

  void consider(RepoPath joined) {
    if (kContainerDirs.contains(joined)) return;
    final List<String> parts = joined.split('/');
    if (parts.any(kNonSourceDirs.contains)) return;
    if (!fs.exists(joined)) return;
    if (parts.length <= bestDepth) return;
    best = joined;
    bestDepth = parts.length;
  }

  for (int start = 0; start < segments.length; start++) {
    for (int end = segments.length; end > start; end--) {
      final String tail = segments.sublist(start, end).join('/');
      if (topLevel.contains(segments[start])) consider(tail);
      // 首段不是一级目录时，可能是相对 `fushi/` 写的（`windows/runner/x.cpp`）。
      consider('fushi/$tail');
    }
  }
  return best;
}

/// Windows / POSIX 都不可能出现在仓库路径里的字符。
final RegExp _illegalPathChar = RegExp(r'[:*?<>|"]');

/// 任意含 `/` 的路径形 token。故意不认 `$`/`{`，插值前缀会在后缀匹配里被丢掉。
/// 只从一段的开头试：最左匹配本来就从那里起，不写的话每个不带 `/` 的词要从它的
/// 每个字母各试一遍，扫全部测试源码慢几倍。
final RegExp _slashPathToken = RegExp(
  r'(?<![A-Za-z0-9_.\-])[A-Za-z0-9_.\-]+(?:/[A-Za-z0-9_.\-]+)+',
);

/// `join(` / `p.join(` / `path.join(` 调用起点。
final RegExp _joinCall = RegExp(r'\b(?:p|path)?\.?join\s*\(');

/// 单/双引号里的简单字面量（不含转义与插值，够用了：路径段本来就不该有）。
final RegExp _simpleQuoted = RegExp(
  "'([^'\\\\\\\$\\n]*)'|\"([^\"\\\\\\\$\\n]*)\"",
);

/// 从一段 Dart 源码里提取它引用到的仓库路径。
///
/// 两遍扫描取并集：
/// - **含斜杠字面量**：`'../packages/gamepads_windows/windows'`、
///   `'\${root.path}/fushi/windows/runner'`（插值前缀靠后缀匹配丢掉）。
/// - **join 段链**：`p.join(root.path, 'fushi', 'windows')` 这种一个斜杠都没有的
///   写法，只靠第一遍会全漏——本仓大多数 native 守卫正是这么写路径的。
Set<RepoPath> extractRepoPathReferences(String source, RepoFs fs) {
  final Set<RepoPath> refs = <RepoPath>{};

  for (final RegExpMatch m in _slashPathToken.allMatches(source)) {
    final RepoPath? p = normalizeRepoPath(m.group(0)!, fs);
    if (p != null) refs.add(p);
  }

  for (final RegExpMatch call in _joinCall.allMatches(source)) {
    final int open = call.end - 1;
    final int close = _matchingParen(source, open);
    if (close < 0) continue;
    final String args = source.substring(open + 1, close);
    final List<String> segments = <String>[];
    for (final RegExpMatch lit in _simpleQuoted.allMatches(args)) {
      final String text = lit.group(1) ?? lit.group(2) ?? '';
      if (text.isEmpty) continue;
      segments.add(text);
    }
    if (segments.isEmpty) continue;
    for (int start = 0; start < segments.length; start++) {
      final RepoPath? p = normalizeRepoPath(
        segments.sublist(start).join('/'),
        fs,
      );
      if (p != null) {
        refs.add(p);
        break;
      }
    }
  }

  return refs;
}

/// 从 [open]（`(` 的下标）找配对的 `)`；找不到返回 -1。
int _matchingParen(String source, int open) {
  int depth = 0;
  for (int i = open; i < source.length; i++) {
    final String c = source[i];
    if (c == '(') {
      depth++;
    } else if (c == ')') {
      depth--;
      if (depth == 0) return i;
    } else if (c == '\n' && depth > 0 && i - open > 4000) {
      return -1;
    }
  }
  return -1;
}

/// 显式声明的触发 glob：`// tests-for-changes: **/*.ps1`。
///
/// 少数守卫的扫描面是**运行时算出来**的，源码里根本没有那些路径的字面量，
/// 静态提取必然看不见。典型是 `powershell_51_compat_guard_test.dart`：它从
/// CI 的 YAML（workflows + composite actions）里解析 `powershell -File <脚本>`，被守的 `.ps1`
/// 清单是 yml 的内容决定的。
///
/// 这类守卫在自己文件里写一行声明。**规则住在拥有它的那个文件里**，改守卫的人
/// 一眼看得见；而 `tests_for_changes_guard_test.dart` 断言每条声明至少匹配到一个
/// 真实文件，所以声明烂掉是**响的**不是哑的——这正是它比文档里一行名字表强的地方。
/// **必须行首锚定**：不锚定的话，任何在句子中间提到这个标记的散文（包括本工具的
/// 守卫自己的注释与断言文案）都会被当成一条真声明，凭空造出一堆匹配不到文件的
/// 「死规则」。这不是假想——`tests_for_changes_guard_test.dart` 第一版就是被自己
/// 的 reason 文案匹配到而红的。
final RegExp _declaredTrigger = RegExp(
  r'^\s*//\s*tests-for-changes:\s*(\S[^\n]*)',
  multiLine: true,
);

/// 两种声明（[_declaredTrigger]、[_declaredIgnore]）都以它开头。绝大多数源码里没有，先按子串排除：
/// 正则要在每一行行首试一遍，上万个文件逐个扫要十几秒。
const String _declaredPrefix = 'tests-for-changes';

/// 提取一个测试文件里声明的触发 glob。
List<String> extractDeclaredTriggerGlobs(String source) {
  final List<String> globs = <String>[];
  if (!source.contains(_declaredPrefix)) return globs;
  for (final RegExpMatch m in _declaredTrigger.allMatches(source)) {
    for (final String g in m.group(1)!.trim().split(RegExp(r'\s+'))) {
      if (g.isNotEmpty) globs.add(g);
    }
  }
  return globs;
}

/// 显式声明「这个路径字面量只是 fixture，不是我守的东西」：
/// `// tests-for-changes-ignore: docs/BUGS.md`。
///
/// 与上面的触发声明方向相反。典型是 `bug_tool_*_test.dart`：它们在临时 git
/// 仓库里写 `docs/BUGS.md` 当 fixture，字面量恰好与真仓库的索引文件同名，于是
/// 每个走 BUG 流程的 PR（必加 `docs/bugs/` 下的文件）都会把这两套起 git 子进程、
/// 单跑近 5 分钟的测试拉进来。它们真正守的是 `tool/bug.dart`，那条引用不受影响。
///
/// 忽略只作用于**触发**，不改提取结果（[TestTriggerFace.referencedPaths] 照旧），
/// 所以 `tests_for_changes_guard_test.dart` 的规模哨兵不受影响；那边另有一条断言：
/// 每条忽略都必须对得上同一文件里真被提取到的引用，否则就是死声明。
final RegExp _declaredIgnore = RegExp(
  r'^\s*//\s*tests-for-changes-ignore:\s*(\S[^\n]*)',
  multiLine: true,
);

/// 提取一个测试文件里声明的忽略路径（仓库根相对）。
Set<RepoPath> extractDeclaredIgnoredPaths(String source) {
  final Set<RepoPath> paths = <RepoPath>{};
  if (!source.contains(_declaredPrefix)) return paths;
  for (final RegExpMatch m in _declaredIgnore.allMatches(source)) {
    for (final String p in m.group(1)!.trim().split(RegExp(r'\s+'))) {
      if (p.isNotEmpty) paths.add(p);
    }
  }
  return paths;
}

/// 最小 glob：`**` 跨目录、`*` 单层、`?` 单字符，其余按字面量转义。
/// glob 前缀 `:(icase)`（与 git pathspec 的同名 magic 一致）：不区分大小写匹配。
const String kIcaseGlobMagic = ':(icase)';

/// [glob] 去掉 [kIcaseGlobMagic] 前缀后的模式本身。
String globBody(String glob) => glob.startsWith(kIcaseGlobMagic)
    ? glob.substring(kIcaseGlobMagic.length)
    : glob;

RegExp globToRegExp(String raw) {
  final String glob = globBody(raw);
  final StringBuffer out = StringBuffer('^');
  for (int i = 0; i < glob.length; i++) {
    final String c = glob[i];
    if (c == '*') {
      if (i + 1 < glob.length && glob[i + 1] == '*') {
        // `**/` 是「零层或多层目录」：`**/pubspec.yaml` 也命中根下的 `pubspec.yaml`。
        if (i + 2 < glob.length && glob[i + 2] == '/') {
          out.write('(?:.*/)?');
          i += 2;
        } else {
          out.write('.*');
          i++;
        }
      } else {
        out.write('[^/]*');
      }
    } else if (c == '?') {
      out.write('[^/]');
    } else {
      out.write(RegExp.escape(c));
    }
  }
  out.write(r'$');
  return RegExp(out.toString(), caseSensitive: glob == raw);
}

/// 一个测试文件的触发面：源码里提取到的路径引用 + 显式声明的 glob。
class TestTriggerFace {
  const TestTriggerFace({
    required this.referencedPaths,
    required this.declaredGlobs,
    this.ignoredPaths = const <RepoPath>{},
  });

  /// 从源码里静态提取到的仓库路径引用。
  final Set<RepoPath> referencedPaths;

  /// `// tests-for-changes:` 声明的 glob（扫描面运行时才算得出来的守卫用）。
  final List<String> declaredGlobs;

  /// `// tests-for-changes-ignore:` 声明的 fixture 路径：提取得到，但不参与触发。
  final Set<RepoPath> ignoredPaths;

  /// 参与触发的引用 = 提取到的引用减去声明忽略的。
  Set<RepoPath> get triggeringPaths => ignoredPaths.isEmpty
      ? referencedPaths
      : referencedPaths.difference(ignoredPaths);

  bool get isEmpty => referencedPaths.isEmpty && declaredGlobs.isEmpty;
}

/// 枚举 `fushi/test/` 下全部 `*_test.dart`，返回仓库根相对路径。
List<RepoPath> listAppTestFiles(RepoFs fs) {
  final Directory testDir = Directory('${fs.root.path}/fushi/test');
  if (!testDir.existsSync()) {
    throw StateError('fushi/test 不存在，扫描面是空的');
  }
  final List<RepoPath> out = <RepoPath>[];
  for (final FileSystemEntity e in testDir.listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (e is! File) continue;
    final String rel = e.path
        .replaceAll('\\', '/')
        .replaceFirst('${fs.root.path.replaceAll('\\', '/')}/', '');
    if (!rel.endsWith('_test.dart')) continue;
    out.add(rel);
  }
  out.sort();
  return out;
}

/// A fixture-only directory is not a live input of a tool imported for
/// testing. Only suppress an inherited, exact one-level listing when the
/// tool declares itself as an input. Keep the suite's own declarations,
/// recursive scans, patterns on file types and other helpers intact.
Iterable<String> inheritedTriggerGlobs({
  required RepoPath dependency,
  required List<String> declarations,
  required Set<RepoPath> fixtures,
}) {
  if (fixtures.isEmpty || !declarations.contains(dependency)) {
    return declarations;
  }
  return declarations.where(
    (String glob) => !fixtures.any((String path) => glob == '$path/*'),
  );
}

/// 测试文件 → 它的触发面。
///
/// 声明的 glob 取测试文件自己的，加上它经相对 import / export / part（可传递）拉进来的
/// 本仓文件里的：扫描写在 helper 里（`test/pages/*_source_corpus.dart` 列 part 目录、
/// `tool/test_flow/ci_workflows.dart` 列 workflow 目录），声明就写在 helper 里，每个用它的
/// 测试都带上，不在上百个调用方各抄一行。
Map<RepoPath, TestTriggerFace> buildReferenceIndex(
  RepoFs fs, {
  void Function(RepoPath path, String source)? onTest,
  void Function(RepoPath test, List<RepoPath> closure)? onClosure,
  Map<RepoPath, String?>? sources,
}) {
  final Map<RepoPath, TestTriggerFace> index = <RepoPath, TestTriggerFace>{};
  // 调用方要正文（选测器按文件名找引用）就传入自己的表，读过的文件只读一次。
  sources ??= <RepoPath, String?>{};
  final Map<RepoPath, String?> texts = sources;
  String? read(RepoPath path) => texts.putIfAbsent(path, () {
    final File f = File('${fs.root.path}/$path');
    return f.existsSync() ? f.readAsStringSync() : null;
  });
  // Keep memoization local to this snapshot. Shared helpers can be
  // imported by thousands of suites, including through cycles.
  final Map<RepoPath, List<RepoPath>> imports = <RepoPath, List<RepoPath>>{};
  final Map<RepoPath, List<String>> globs = <RepoPath, List<String>>{};
  for (final RepoPath test in listAppTestFiles(fs)) {
    final String source = read(test)!;
    onTest?.call(test, source);
    final Set<RepoPath> fixtures = extractDeclaredIgnoredPaths(source);
    final List<RepoPath> closure = relativeImportClosure(
      test,
      read,
      imports: imports,
    );
    onClosure?.call(test, closure);
    index[test] = TestTriggerFace(
      referencedPaths: extractRepoPathReferences(source, fs),
      declaredGlobs: <String>{
        for (final RepoPath f in closure)
          ...inheritedTriggerGlobs(
            dependency: f,
            declarations: globs.putIfAbsent(
              f,
              () => extractDeclaredTriggerGlobs(read(f)!),
            ),
            fixtures: f == test ? const <RepoPath>{} : fixtures,
          ),
      }.toList(),
      ignoredPaths: fixtures,
    );
  }
  return index;
}

/// Dart 源码树的根：PR 往这些树里加文件，扫描面盖住它的测试就是「目录枚举型守卫」。
const List<String> _dartSourceTrees = <String>[
  'fushi/lib',
  'fushi/test',
  'fushi/integration_test',
  'packages/__x__/lib',
  'packages/__x__/test',
];

/// 各树里新文件可能落的位置：树根下、一层与两层子目录下的 `.dart`。
final List<String> _dartTreeProbes = <String>[
  for (final String t in _dartSourceTrees) ...<String>[
    '$t/__p__.dart',
    '$t/__d1__/__p__.dart',
    '$t/__d1__/__d2__/__p__.dart',
  ],
];

/// 写在 Dart 源码树里的扫描面：`fushi/{lib,test,integration_test}/…`、
/// `packages/<包或 *>/{lib,test}/…`（整棵树或其中的子树）。
final RegExp _dartSubtreeGlob = RegExp(
  r'^(fushi/(lib|test|integration_test)|packages/[^/]+/(lib|test))/',
);

/// [glob] 是否盖得住 Dart 源码树里的文件：写在树里的（整棵或子树），或宽到能匹配树里
/// 新文件的（`**`、`fushi/**`、`packages/**`、`**/*.dart` …，拿探针路径实测）。测试文件
/// 的有效声明里有这种扫描面就是「目录枚举型守卫」：PR 往那棵树里加文件会落进它的扫描面
/// （`docs/agent/fast-workflow.md`「合并后必跑」）。
bool isDartSourceTreeGlob(String glob) {
  if (_dartSubtreeGlob.hasMatch(glob)) return true;
  final RegExp re = globToRegExp(glob);
  return _dartTreeProbes.any(re.hasMatch);
}

/// `import` / `export` / `part` 指令里的相对 URI（`package:` / `dart:` 不算）。
final RegExp _relativeDirective = RegExp(
  r'''^\s*(?:import|export|part)\s+['"]([^'":]+)['"]''',
  multiLine: true,
);

/// [file]（仓库根相对）连同它经相对指令可传递拉进来的本仓文件，含 [file] 自己。
/// [read] 读不到的文件（被删、越出仓库）不进结果。
List<RepoPath> relativeImportClosure(
  RepoPath file,
  String? Function(RepoPath) read, {
  Map<RepoPath, List<RepoPath>>? imports,
}) {
  final List<RepoPath> out = <RepoPath>[];
  final Set<RepoPath> seen = <RepoPath>{};
  final List<RepoPath> queue = <RepoPath>[file];
  while (queue.isNotEmpty) {
    final RepoPath f = queue.removeLast();
    if (!seen.add(f)) continue;
    final String? text = read(f);
    if (text == null) continue;
    out.add(f);
    queue.addAll(
      imports == null
          ? _relativeEdges(f, text)
          : imports.putIfAbsent(f, () => _relativeEdges(f, text)),
    );
  }
  return out;
}

List<RepoPath> _relativeEdges(RepoPath f, String text) {
  final List<RepoPath> edges = <RepoPath>[];
  final int slash = f.lastIndexOf('/');
  final List<String> dir = slash < 0
      ? <String>[]
      : f.substring(0, slash).split('/');
  for (final RegExpMatch m in _relativeDirective.allMatches(text)) {
    final List<String> parts = <String>[...dir];
    bool escaped = false;
    for (final String seg in m.group(1)!.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (parts.isEmpty) {
          escaped = true;
          break;
        }
        parts.removeLast();
      } else {
        parts.add(seg);
      }
    }
    if (!escaped) edges.add(parts.join('/'));
  }
  return edges;
}

/// 这条改动是不是「默认整批 35 条 + 定向测试」已经覆盖的 Dart 源码树。
bool isDefaultBatchCoveredChange(RepoPath changed) {
  for (final String prefix in kDefaultBatchCoveredGlobs) {
    if (changed.startsWith(prefix)) return true;
  }
  final List<String> segments = changed.split('/');
  if (segments.length > 3 && segments.first == 'packages') {
    if (segments[2] == 'lib' || segments[2] == 'test') return true;
  }
  return false;
}

/// [changed] 是否落在引用路径 [ref] 的触发面里。
///
/// - `ref` 是目录 ⇒ 目录下全部文件都算；
/// - `ref` 是文件 ⇒ 该文件本身，外加**同目录**的其它文件（新增文件不能被漏掉），
///   但同目录必须有 ≥2 层深度，免得 `fushi/pubspec.yaml` 把整个 `fushi/` 拉进来。
bool changeTriggersReference(RepoPath changed, RepoPath ref, RepoFs fs) {
  if (changed == ref) return true;
  if (fs.isDirectory(ref)) return changed.startsWith('$ref/');
  final int slash = ref.lastIndexOf('/');
  if (slash < 0) return false;
  final RepoPath parent = ref.substring(0, slash);
  if (parent.split('/').length < 2) return false;
  if (kContainerDirs.contains(parent)) return false;
  return changed.startsWith('$parent/');
}

/// 推导结果：该跑的测试 → 是被哪几条引用路径 / 声明 glob 命中的。
Map<RepoPath, Set<String>> selectTestsForChanges({
  required Iterable<RepoPath> changedFiles,
  required Map<RepoPath, TestTriggerFace> index,
  required RepoFs fs,
  bool includeDartTrees = false,
}) {
  final List<RepoPath> all = changedFiles
      .map((RepoPath c) => c.replaceAll('\\', '/'))
      .toList();
  final Map<RepoPath, Set<String>> hits = <RepoPath, Set<String>>{};
  final Map<String, RegExp> patterns = <String, RegExp>{};
  for (final MapEntry<RepoPath, TestTriggerFace> entry in index.entries) {
    for (final RepoPath changed in all) {
      // 路径字面量触发按 [includeDartTrees] 过滤 Dart 树；声明的扫描面一律生效。
      if (includeDartTrees || !isDefaultBatchCoveredChange(changed)) {
        for (final RepoPath ref in entry.value.triggeringPaths) {
          if (!changeTriggersReference(changed, ref, fs)) continue;
          hits.putIfAbsent(entry.key, () => <String>{}).add(ref);
        }
      }
      for (final String glob in entry.value.declaredGlobs) {
        if (!patterns
            .putIfAbsent(glob, () => globToRegExp(glob))
            .hasMatch(changed)) {
          continue;
        }
        hits.putIfAbsent(entry.key, () => <String>{}).add('glob:$glob');
      }
    }
  }
  return hits;
}

/// 把命令行给的改动路径归一成仓库根相对。
///
/// 和 [normalizeRepoPath] 的区别：**不要求存在**。改动可以是删除或新增的文件，
/// 拿存在性当门会把「新加了一个 native 文件」这种最需要推导的场景整个吞掉。
RepoPath normalizeChangedPath(String raw, RepoFs fs) {
  final List<String> segments = raw
      .replaceAll('\\', '/')
      .split('/')
      .where((String s) => s.isNotEmpty && s != '.' && s != '..')
      .toList();
  if (segments.isEmpty) return raw;
  final Set<RepoPath> topLevel = fs.topLevelDirs();
  for (int start = 0; start < segments.length; start++) {
    if (topLevel.contains(segments[start])) {
      return segments.sublist(start).join('/');
    }
  }
  return 'fushi/${segments.join('/')}';
}

/// 把仓库路径归到「树」（前两段）——统计与哨兵的粒度。
RepoPath treeOf(RepoPath repoPath) {
  final List<String> seg = repoPath.split('/');
  return seg.length >= 2 ? '${seg[0]}/${seg[1]}' : seg.first;
}

/// 把仓库根相对的测试路径转成 `flutter test` 在 `fushi/` 下能直接吃的相对路径。
RepoPath toFlutterTestArg(RepoPath repoPath) => repoPath.startsWith('fushi/')
    ? repoPath.substring('fushi/'.length)
    : repoPath;

Iterable<String> _lines(String input) =>
    input.split(RegExp(r'\r?\n')).map((String s) => s.trim());

/// 从 [base] 求出**分叉点**再 diff。
///
/// 直接 `git diff --name-only origin/develop` 是错的：本机常有 5~10 个 agent 并发，
/// `origin/develop` 一直在动，那条 diff 会把**别人刚落地的东西**也算成「我改了什么」。
/// 实测本 PR 自举时就被污染成 43 个测试，里面全是 `.github/workflows` / `docs/bugs`
/// 这些我根本没碰的树。基准必须是 `git merge-base HEAD <base>`。
List<RepoPath> _changedFromGit(Directory root, String base) {
  final List<RepoPath> out = <RepoPath>[];
  final ProcessResult mergeBase = Process.runSync(
    'git',
    <String>['merge-base', 'HEAD', base],
    workingDirectory: root.path,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  final String diffBase = mergeBase.exitCode == 0
      ? (mergeBase.stdout as String).trim()
      : base;
  try {
    out.addAll(gitChangedPathsBetween(root.path, diffBase));
  } on ProcessException catch (e) {
    throw StateError('git diff $diffBase 失败：${e.message}');
  }
  final ProcessResult untracked = Process.runSync(
    'git',
    <String>['ls-files', '--others', '--exclude-standard'],
    workingDirectory: root.path,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (untracked.exitCode == 0) {
    out.addAll(_lines(untracked.stdout as String));
  }
  return out.where((String s) => s.trim().isNotEmpty).toList();
}

void main(List<String> args) {
  final RepoFs fs = RepoFs(locateRepoRoot(Directory.current));
  final bool explain = args.contains('--explain');
  final bool stats = args.contains('--stats');
  final bool includeDart = args.contains('--include-dart');

  final Map<RepoPath, TestTriggerFace> index = buildReferenceIndex(fs);

  final bool allScoped = args.contains('--scope-guards=all');
  if (allScoped || args.contains('--scope-guards')) {
    stdout.write(
      renderPathList(
        scopeGuardTests(index, all: allScoped).map(toFlutterTestArg),
      ),
    );
    return;
  }

  if (stats) {
    final Map<RepoPath, Set<RepoPath>> perTree = <RepoPath, Set<RepoPath>>{};
    for (final MapEntry<RepoPath, TestTriggerFace> e in index.entries) {
      for (final RepoPath ref in e.value.referencedPaths) {
        perTree.putIfAbsent(treeOf(ref), () => <RepoPath>{}).add(e.key);
      }
    }
    final List<MapEntry<RepoPath, Set<RepoPath>>> sorted =
        perTree.entries.toList()..sort(
          (
            MapEntry<RepoPath, Set<RepoPath>> a,
            MapEntry<RepoPath, Set<RepoPath>> b,
          ) => b.value.length.compareTo(a.value.length),
        );
    print(
      '索引：${index.length} 个测试文件，'
      '${index.values.where((TestTriggerFace f) => !f.isEmpty).length} 个有触发面',
    );
    print(
      '（下表是**引用该树的测试文件数**，不是实际触发数——'
      '实际触发要看改的是树里哪个文件）',
    );
    for (final MapEntry<RepoPath, Set<RepoPath>> e in sorted) {
      if (e.value.length < 2) continue;
      print('${e.value.length.toString().padLeft(4)}  ${e.key}');
    }
    return;
  }

  String? base;
  final List<RepoPath> literal = <RepoPath>[];
  for (final String a in args) {
    if (a.startsWith('--base=')) {
      base = a.substring('--base='.length);
    } else if (!a.startsWith('--')) {
      literal.add(a.replaceAll('\\', '/'));
    }
  }

  final List<RepoPath> changed =
      (base != null ? _changedFromGit(fs.root, base) : literal)
          .map((String raw) => normalizeChangedPath(raw, fs))
          .toList();
  if (changed.isEmpty) {
    stderr.writeln('没有改动文件输入；用 --base=<ref> 或直接给路径。');
    return;
  }

  final Map<RepoPath, Set<String>> hits = selectTestsForChanges(
    changedFiles: changed,
    index: index,
    fs: fs,
    includeDartTrees: includeDart,
  );
  final List<RepoPath> selected = hits.keys.toList()..sort();

  if (explain) {
    final int filtered = changed.where(isDefaultBatchCoveredChange).length;
    stderr.writeln(
      '改动 ${changed.length} 个文件，其中 $filtered 个落在默认整批'
      '已覆盖的 Dart 树（不再重复输出，用 --include-dart 关掉）。',
    );
    stderr.writeln('推导出 ${selected.length} 个必须加跑的测试：');
    for (final RepoPath t in selected) {
      stderr.writeln(
        '  ${toFlutterTestArg(t)}  ← ${hits[t]!.toList()..sort()}',
      );
    }
  }
  stdout.write(renderPathList(selected.map(toFlutterTestArg)));
}

/// 「合并后必跑」的目录枚举型守卫清单（`--scope-guards`）：测试的**有效**声明（自己、part、
/// 经相对 import / export 拉进来的 helper，与选测器 [buildReferenceIndex] 同一份闭包）里有
/// 扫描 Dart 源码树的（[isDartSourceTreeGlob]）。[all]（`--scope-guards=all`）：有效声明
/// 非空的全部测试。扫描面的唯一登记处是各文件里的 `// tests-for-changes:`，清单从它派生，
/// 不另抄一份。
List<RepoPath> scopeGuardTests(
  Map<RepoPath, TestTriggerFace> index, {
  bool all = false,
}) => <RepoPath>[
  for (final RepoPath t in index.keys.toList()..sort())
    if (all
        ? index[t]!.declaredGlobs.isNotEmpty
        : index[t]!.declaredGlobs.any(isDartSourceTreeGlob))
      t,
];

/// 清单输出：一行一个路径，只用 LF 断行。Windows 上 `print` 写 CRLF，Git Bash 的
/// `$(dart tool/tests_for_changes.dart …)` 只按空白切词、不去 CR，每个路径都会拖着 CR
/// 交给下游（`dist_test.dart` / `flutter test`）。
String renderPathList(Iterable<String> paths) =>
    paths.map((String p) => '$p\n').join();
