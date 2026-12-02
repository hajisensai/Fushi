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
typedef ScanScopeReport = ({List<String> problems, int scanned, int scanning});

/// 宽泛声明：一段字面段（不含通配的段）都没有的（`**`、`**/*.ps1`、`*`、`*/*`——仓库根下
/// 改什么都跑它），或带 `**`、字面段只有 `fushi` / `packages` 一段的（`fushi/**`、
/// `packages/**`、`fushi/*/**`——整个 app / 全部包里改什么都跑它）。
bool isBroadScopeGlob(String glob) {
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

/// 根里的通配段换成具体的占位名。
String _concrete(String pattern) => pattern
    .split('/')
    .map(
      (String s) => s == '**'
          ? s
          : s
                .replaceAll(RegExp(r'\[[^\]]*\]'), 'x')
                .replaceAll('*', '__any__')
                .replaceAll('?', 'x'),
    )
    .join('/');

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
  if (pattern != null) {
    List<String> acc = <String>[''];
    for (final String seg in pattern.split('/')) {
      // git pathspec 的 `*` 也匹配 `/`：带 `*` 的段另取「前面再深两层」。
      final List<String> options = seg == '**'
          ? <String>['', '__d1__', '__d1__/__d2__']
          : <String>[
              _concrete(seg),
              if (scan.pathspec && seg.contains('*')) ...<String>[
                '__d1__/${_concrete(seg)}',
                '__d1__/__d2__/${_concrete(seg)}',
              ],
            ];
      acc = <String>[
        for (final String a in acc)
          for (final String o in options)
            o.isEmpty ? a : (a.isEmpty ? o : '$a/$o'),
      ];
      if (acc.length > 16) acc = acc.take(16).toList();
    }
    // 末段是 `**` 时「零层」得到的是目录本身，补一个文件名。
    return <String>{
      for (final String a in acc)
        pattern.endsWith('**')
            ? (a.isEmpty ? '__scope_probe__' : '$a/__scope_probe__')
            : a,
    }.toList();
  }
  final String base = _concrete(root);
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

/// 跑一遍判定。[tests] 是要查的测试（仓库根相对）；[unscoped] / [broad] 是豁免账本。
ScanScopeReport checkScanScopes({
  required Iterable<String> tests,
  required RepoSourceReader read,
  required RepoDirProbe isDir,
  required List<String> Function(String root) filesUnder,
  required Map<String, UnscopedListing> unscoped,
  required Map<String, BroadScope> broad,
}) {
  final Map<String, String?> sources = <String, String?>{};
  String? cachedRead(String p) => sources.putIfAbsent(p, () => read(p));
  final Map<String, CompilationUnit?> parsed = <String, CompilationUnit?>{};
  final Map<String, List<RegExp>> globs = <String, List<RegExp>>{};
  List<RegExp> globsOf(String origin) => globs.putIfAbsent(
    origin,
    () => extractDeclaredTriggerGlobs(
      cachedRead(origin) ?? '',
    ).map(globToRegExp).toList(),
  );
  final Set<String> problems = <String>{};
  final Map<String, Set<int>> untraced = <String, Set<int>>{};
  int scanned = 0;
  int scanning = 0;
  for (final String test in tests) {
    final List<DirectoryScan> scans = repoDirectoryScans(
      test,
      read: cachedRead,
      isDir: isDir,
      parsed: parsed,
    );
    scanned++;
    if (scans.isEmpty) continue;
    scanning++;
    for (final DirectoryScan s in scans) {
      final String? root = s.root;
      if (root == null) {
        untraced.putIfAbsent(s.file, () => <int>{}).add(s.line);
        continue;
      }
      if (extractDeclaredIgnoredPaths(
        cachedRead(s.origin) ?? '',
      ).contains(root)) {
        continue;
      }
      final List<RegExp> declared = globsOf(s.origin);
      final List<String> missed = <String>[
        for (final String probe in scanProbes(s, filesUnder))
          if (!declared.any((RegExp re) => re.hasMatch(probe))) probe,
      ];
      if (missed.isEmpty) continue;
      // git pathspec 的 `*` 跨目录：建议的 glob 把带 `*` 的段写成 `**/<段>`。
      final String? pattern = s.pattern == null || !s.pathspec
          ? s.pattern
          : s.pattern!
                .split('/')
                .map((String g) => g != '**' && g.contains('*') ? '**/$g' : g)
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
  // 宽泛声明：被查到的文件里的每条宽泛 glob 都要在账本里，账本不留过期条目。
  final Map<String, Set<String>> seenBroad = <String, Set<String>>{};
  for (final MapEntry<String, CompilationUnit?> e in parsed.entries) {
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

/// 从 [tests]（仓库根相对）出发，沿 import / export / part 指令（相对路径与本仓库包的
/// `package:`，可传递）到得了的本仓库产品代码：`fushi/lib/**` 与 `packages/<包>/lib/**`。
///
/// [repoDirectoryScans] 只沿相对指令收程序，`package:` 引进来的代码里的列目录它看不见；
/// 守卫拿这个集合逐个求一遍，断言里面没有追得到仓库目录的列目录。
Set<String> packageReachableLibs(
  Iterable<String> tests,
  RepoSourceReader read,
) {
  final RegExp directive = RegExp(
    r"""^\s*(?:import|export|part)\s+['"]([^'"]+)['"]""",
    multiLine: true,
  );
  final Set<String> seen = <String>{};
  final Set<String> libs = <String>{};
  final List<String> queue = <String>[...tests];
  while (queue.isNotEmpty) {
    final String path = queue.removeLast();
    if (!seen.add(path)) continue;
    final String? text = read(path);
    if (text == null) continue;
    if (path.startsWith('fushi/lib/') ||
        RegExp(r'^packages/[^/]+/lib/').hasMatch(path)) {
      libs.add(path);
    }
    final int slash = path.lastIndexOf('/');
    final String dir = slash < 0 ? '' : path.substring(0, slash);
    for (final RegExpMatch m in directive.allMatches(text)) {
      final String uri = m.group(1)!;
      if (uri.startsWith('package:')) {
        final String rest = uri.substring('package:'.length);
        final int cut = rest.indexOf('/');
        if (cut < 0) continue;
        final String pkg = rest.substring(0, cut);
        final String file = rest.substring(cut + 1);
        queue.add(
          pkg == 'fushi' ? 'fushi/lib/$file' : 'packages/$pkg/lib/$file',
        );
      } else if (!uri.contains(':')) {
        queue.add(joinRepoPath(dir, uri));
      }
    }
  }
  return libs;
}
