/// `scan_scope_declaration_guard_test.dart` 的判定：每处列目录要么被声明覆盖整个根，要么
/// （追不到根的）登记进豁免账本；宽泛声明（整个仓库 / 整个 `fushi/` / 整个 `packages/`）要
/// 登记理由。纯 Dart，守卫与合成语料自校验共用同一份判定。
///
/// 判定要全仓库的文件清单（[gitFilesUnder]），用它的测试随任何改动都跑。
// tests-for-changes: **
library;

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';

import '../../tool/tests_for_changes.dart';
import 'scan_scope_scan.dart';

/// 追不到根的列目录豁免：文件 → 该文件里追不到根的列目录处数与理由。
typedef UnscopedListing = ({int sites, String reason});

/// 宽泛声明豁免：文件 → 该文件里的宽泛 glob 与理由。
typedef BroadScope = ({Set<String> globs, String reason});

/// 判定结果。
///
/// [corpusUsers]：经共享语料（[checkScanScopes] 的 `sharedCorpus`）扫整棵源码树的测试数；
/// 不查共享语料时恒为 0。
typedef ScanScopeReport = ({
  List<String> problems,
  int scanned,
  int scanning,
  int corpusUsers,
});

/// 整棵源码树的根（仓库根相对）：app 的 `fushi/lib`、`fushi/lib/src`，各包的
/// `packages/<包>/lib`（含 `packages/*/lib` 这种按包枚举出的根）。递归列它们的只许是共享语料
/// （`test/helpers/source_corpus.dart`）。
bool isWholeSourceTreeRoot(String root) =>
    root == 'fushi/lib' ||
    root == 'fushi/lib/src' ||
    RegExp(r'^packages/[^/]+/lib$').hasMatch(root);

/// 这处列目录是不是「扫整棵源码树」：根是 [isWholeSourceTreeRoot]，且递归列（或按跨目录的
/// 模式列：带 `**` 的 glob、git pathspec）。只列根下一层的不算（读的是十几个文件，不是整树）。
bool isWholeSourceTreeScan(DirectoryScan s) {
  final String? root = s.root;
  if (root == null || !isWholeSourceTreeRoot(root)) return false;
  final String? pattern = s.pattern;
  if (pattern == null) return s.recursive;
  return s.pathspec || pattern.contains('**');
}

/// 宽泛声明：一段字面段（不含通配的段）都没有的（`**`、`**/*.ps1`、`*`、`*/*`——仓库根下
/// 改什么都跑它），或带 `**`、字面段只有 `fushi` / `packages` 一段的（`fushi/**`、
/// `packages/**`、`fushi/*/**`——整个 app / 全部包里改什么都跑它）。
bool isBroadScopeGlob(String raw) {
  final String glob = globBody(raw);
  final List<String> literal = <String>[
    for (final String s in glob.split('/'))
      if (s.isNotEmpty && !_wild(s)) s,
  ];
  if (literal.isEmpty) return true;
  return glob.contains('**') &&
      literal.length == 1 &&
      (literal.single == 'fushi' || literal.single == 'packages');
}

bool _wild(String s) => s.contains('*') || s.contains('?') || s.contains('[');

String _ext(String path) {
  final String name = path.substring(path.lastIndexOf('/') + 1);
  final int dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(dot) : '';
}

/// 一处扫描的探针：声明必须命中每一个，才算「覆盖整个根」。
///
/// - 列目录（[DirectoryScan.pattern] 为 null）：根下实际出现的每种扩展名各一个探针，放在
///   根下一层；递归列的再在深一层、深两层各放一个。非递归列目录而根下有子目录的，再加一个
///   子目录里的探针（子目录的增删改变列出的结果）；只取文件的（`.whereType<File>()`）
///   看不见子目录，不加。
/// - glob / `ls-files` pathspec：按模式本身造探针，`**` 段取零层、一层、两层三种。
///
/// [filesUnder] 给出根（可含 `*` 段）下的现存文件（仓库根相对，递归）。
List<String> scanProbes(
  DirectoryScan scan,
  List<String> Function(String root) filesUnder,
) {
  final String root = scan.root!;
  final String? pattern = scan.pattern;
  if (pattern != null) return patternProbes(scan);
  final String base = concreteGlob(root);
  final RegExp direct = globToRegExp(root.isEmpty ? '*' : '$root/*');
  final Set<String> exts = <String>{
    for (final String f in filesUnder(root))
      if (scan.recursive || direct.hasMatch(f)) _ext(f),
  };
  String at(String rel) => base.isEmpty ? rel : '$base/$rel';
  // 非递归列目录也看得见子目录的增删：根下有子目录的，加一个「新子目录里的文件」探针
  // （`packages/*/*` 这样的声明就盖得住，新增一个包会选中它）。
  final bool hasSubdirs =
      !scan.recursive &&
      !scan.filesOnly &&
      filesUnder(root).any((String f) => !direct.hasMatch(f));
  return <String>[
    for (final String ext in exts.toList()..sort()) ...<String>[
      at('__scope_probe__$ext'),
      if (scan.recursive) ...<String>[
        at('__d1__/__scope_probe__$ext'),
        at('__d1__/__d2__/__scope_probe__$ext'),
      ],
    ],
    if (hasSubdirs) at('__any__/__scope_probe__'),
  ];
}

/// [file] 顶上声明的 [globs] 里的死声明：仓库里一个文件都匹配不到（[repoFiles]，仓库根相对），
/// 也不盖住 [file] 自己写出根的任何一处列目录的探针。[scans] 只在有 glob 匹配不到文件时才取
/// （追根要读整个 import 闭包）。
///
/// 「声明」只有这一份判据：[checkScanScopes] 要求写出根的文件的声明盖住 [scanProbes] 造的
/// 探针（建议的 glob 也按探针给），这里把盖住同一批探针的 glob 判成活的（它管的是「以后根下
/// 出现这类文件也选中」，眼下一个都没有不算死）。扫描面守卫要求写的声明，tests_for_changes
/// 守卫就不会判它死——以前那边只认按模式列目录的探针，非递归列目录而子目录下没有直接文件
/// 时，扫描面守卫要的 `<根>/*/*` 被判成死声明，两边互相矛盾。
List<String> deadDeclarations(
  String file, {
  required Iterable<String> globs,
  required List<DirectoryScan> Function() scans,
  required Iterable<String> repoFiles,
  required List<String> Function(String root) filesUnder,
}) {
  List<String>? probes;
  return <String>[
    for (final String glob in globs)
      if (!_declarationIsLive(
        globToRegExp(glob),
        repoFiles,
        () => probes ??= <String>[
          for (final DirectoryScan s in scans())
            if (s.origin == file && s.root != null)
              ...scanProbes(s, filesUnder),
        ],
      ))
        glob,
  ];
}

bool _declarationIsLive(
  RegExp glob,
  Iterable<String> repoFiles,
  List<String> Function() probes,
) => repoFiles.any(glob.hasMatch) || probes().any(glob.hasMatch);

/// 跑一遍判定。[tests] 是要查的测试（仓库根相对）；[unscoped] / [broad] 是豁免账本；
/// [summaries] 是测试经 `package:` 引到的产品代码里列目录函数的形参摘要（[listingSummaries]）；
/// [parsed] 是与生成摘要共用的语法树缓存（不给就自建一份）。
ScanScopeReport checkScanScopes({
  required Iterable<String> tests,
  required RepoSourceReader read,
  required RepoDirProbe isDir,
  required List<String> Function(String root) filesUnder,
  required Map<String, UnscopedListing> unscoped,
  required Map<String, BroadScope> broad,
  ListingSummaries summaries = const <String, List<ListingSummary>>{},
  Map<String, CompilationUnit?>? parsed,
  String? sharedCorpus,
  Map<String, UnscopedListing> treeListings = const <String, UnscopedListing>{},
}) {
  final Map<String, String?> sources = <String, String?>{};
  String? cachedRead(String p) => sources.putIfAbsent(p, () => read(p));
  final Map<String, CompilationUnit?> units =
      parsed ?? <String, CompilationUnit?>{};
  final Map<String, List<RegExp>> globs = <String, List<RegExp>>{};
  List<RegExp> globsOf(String origin) => globs.putIfAbsent(
    origin,
    () => extractDeclaredTriggerGlobs(
      cachedRead(origin) ?? '',
    ).map(globToRegExp).toList(),
  );
  final Map<String, Set<String>> ignored = <String, Set<String>>{};
  Set<String> ignoredBy(String origin) => ignored.putIfAbsent(
    origin,
    () => extractDeclaredIgnoredPaths(cachedRead(origin) ?? ''),
  );
  final Set<String> problems = <String>{};
  final Map<String, Set<int>> untraced = <String, Set<int>>{};
  int scanned = 0;
  int scanning = 0;
  int corpusUsers = 0;
  // 不经共享语料、自己递归列整棵源码树的列目录：文件 → 行。
  final Map<String, Set<int>> ownTreeListings = <String, Set<int>>{};
  for (final String test in tests) {
    final List<DirectoryScan> scans = repoDirectoryScans(
      test,
      read: cachedRead,
      isDir: isDir,
      parsed: units,
      summaries: summaries,
    );
    scanned++;
    if (scans.isEmpty) continue;
    scanning++;
    if (sharedCorpus != null) {
      bool viaCorpus = false;
      for (final DirectoryScan s in scans) {
        if (!isWholeSourceTreeScan(s)) continue;
        if (s.file == sharedCorpus) {
          viaCorpus = true;
        } else {
          ownTreeListings.putIfAbsent(s.file, () => <int>{}).add(s.line);
        }
      }
      if (viaCorpus) corpusUsers++;
    }
    for (final DirectoryScan s in scans) {
      final String? root = s.root;
      if (root == null) {
        untraced.putIfAbsent(s.file, () => <int>{}).add(s.line);
        continue;
      }
      if (ignoredBy(s.origin).contains(root)) continue;
      final List<RegExp> declared = globsOf(s.origin);
      final List<String> missed = <String>[
        for (final String probe in scanProbes(s, filesUnder))
          if (!declared.any((RegExp re) => re.hasMatch(probe))) probe,
      ];
      if (missed.isEmpty) continue;
      // git pathspec 的 `*` 跨目录：建议的 glob 把带 `*` 的段写成 `**/<段>`。
      final String? pattern = s.pattern == null || !s.pathspec
          ? s.pattern
          : s.pattern!.substring(
                  0,
                  s.pattern!.length - globBody(s.pattern!).length,
                ) +
                globBody(s.pattern!)
                    .split('/')
                    .map(
                      (String g) => g != '**' && g.contains('*') ? '**/$g' : g,
                    )
                    .join('/');
      final String want =
          pattern ??
          (s.recursive
              ? (root.isEmpty ? '**' : '$root/**')
              : missed.any((String m) => m.endsWith('__any__/__scope_probe__'))
              ? (root.isEmpty ? '*/*' : '$root/*/*')
              : (root.isEmpty ? '*' : '$root/*'));
      problems.add(
        '${s.file}:${s.line} 列了 ${s.pattern ?? (root.isEmpty ? '仓库根' : root)}'
        '${s.recursive ? '（递归）' : ''}，${s.origin} 的声明没有覆盖整个根'
        '（没命中：${missed.take(3).join('、')}）——在 ${s.origin} 加 '
        '`// tests-for-changes: $want`',
      );
    }
  }
  // 追不到根的列目录：处数与账本逐文件对齐（多了、少了、账本里多出来的都红）。
  for (final MapEntry<String, Set<int>> e in untraced.entries) {
    final UnscopedListing? entry = unscoped[e.key];
    final List<int> lines = e.value.toList()..sort();
    if (entry == null) {
      problems.add(
        '${e.key} 有 ${lines.length} 处列目录追不到根（行 ${lines.join('、')}）：改成追得到的'
        '写法并声明扫描面，或登记进 kUnscopedListings 写明为什么不用声明',
      );
    } else if (entry.sites != lines.length) {
      problems.add(
        '${e.key} 追不到根的列目录现在是 ${lines.length} 处（行 ${lines.join('、')}），'
        'kUnscopedListings 记的是 ${entry.sites}：新增的要么改写要么说明，减少的把账本改小',
      );
    } else if (entry.reason.trim().isEmpty) {
      problems.add('kUnscopedListings 里 ${e.key} 没写理由');
    }
  }
  for (final String file in unscoped.keys) {
    if (!untraced.containsKey(file)) {
      problems.add('kUnscopedListings 里的 $file 已经没有追不到根的列目录：删掉这条');
    }
  }
  // 自己递归列整棵源码树的：处数与豁免账本逐文件对齐（棘轮：新增红、减少了要把账本改小）。
  if (sharedCorpus != null) {
    for (final MapEntry<String, Set<int>> e in ownTreeListings.entries) {
      final UnscopedListing? entry = treeListings[e.key];
      final List<int> lines = e.value.toList()..sort();
      if (entry == null) {
        problems.add(
          '${e.key} 自己递归列了整棵源码树（行 ${lines.join('、')}）：改用共享语料 '
          '$sharedCorpus 的 dartSourcesUnder（进程内只读一次、'
          '默认不读生成文件），或登记进 kWholeTreeListings 写明为什么不能用',
        );
      } else if (entry.sites != lines.length) {
        problems.add(
          '${e.key} 自己递归列整棵源码树的现在是 ${lines.length} 处（行 ${lines.join('、')}），'
          'kWholeTreeListings 记的是 ${entry.sites}：新增的改用共享语料，减少的把账本改小',
        );
      } else if (entry.reason.trim().isEmpty) {
        problems.add('kWholeTreeListings 里 ${e.key} 没写理由');
      }
    }
    for (final String file in treeListings.keys) {
      if (!ownTreeListings.containsKey(file)) {
        problems.add('kWholeTreeListings 里的 $file 已经不自己列整棵源码树了：删掉这条');
      }
    }
  }
  // 宽泛声明：被查到的文件里的每条宽泛 glob 都要在账本里，账本不留过期条目。
  final Map<String, Set<String>> seenBroad = <String, Set<String>>{};
  for (final MapEntry<String, CompilationUnit?> e in units.entries) {
    if (e.value == null) continue;
    final Set<String> wide = <String>{
      for (final String g in extractDeclaredTriggerGlobs(
        cachedRead(e.key) ?? '',
      ))
        if (isBroadScopeGlob(g)) g,
    };
    if (wide.isNotEmpty) seenBroad[e.key] = wide;
  }
  for (final MapEntry<String, Set<String>> e in seenBroad.entries) {
    final BroadScope? entry = broad[e.key];
    final Set<String> listed = entry?.globs ?? <String>{};
    final Set<String> extra = e.value.difference(listed);
    if (extra.isNotEmpty) {
      problems.add(
        '${e.key} 声明了宽泛的扫描面 ${extra.join('、')}（这棵树里改什么都会选中它）：'
        '收窄到真正扫的目录，或登记进 kBroadScopeGlobs 写明理由',
      );
    }
    if (entry != null && entry.reason.trim().isEmpty) {
      problems.add('kBroadScopeGlobs 里 ${e.key} 没写理由');
    }
  }
  for (final MapEntry<String, BroadScope> e in broad.entries) {
    final Set<String> stale = e.value.globs.difference(
      seenBroad[e.key] ?? <String>{},
    );
    if (stale.isNotEmpty) {
      problems.add(
        'kBroadScopeGlobs 里 ${e.key} 的 ${stale.join('、')} 已经不在声明里：删掉',
      );
    }
  }
  return (
    problems: problems.toList()..sort(),
    scanned: scanned,
    scanning: scanning,
    corpusUsers: corpusUsers,
  );
}

/// 仓库里的文件（已跟踪 + 未忽略的未跟踪，仓库根相对）按根（可含 `*` 段）取，递归。
/// 用 git 的清单而不是走磁盘：构建产物、下载缓存这类被忽略的文件不算「根下出现的扩展名」。
List<String> Function(String root) gitFilesUnder(String repoRoot) {
  final ProcessResult r = Process.runSync('git', <String>[
    'ls-files',
    '-z',
    '--cached',
    '--others',
    '--exclude-standard',
  ], workingDirectory: repoRoot);
  if (r.exitCode != 0) {
    throw StateError('git ls-files 失败：${r.stderr}');
  }
  final List<String> all = (r.stdout as String)
      .split(String.fromCharCode(0))
      .where((String f) => f.isNotEmpty)
      .toList();
  final Map<String, List<String>> cache = <String, List<String>>{};
  return (String root) => cache.putIfAbsent(root, () {
    final RegExp re = globToRegExp(root.isEmpty ? '**' : '$root/**');
    return <String>[
      for (final String f in all)
        if (re.hasMatch(f)) f,
    ];
  });
}
