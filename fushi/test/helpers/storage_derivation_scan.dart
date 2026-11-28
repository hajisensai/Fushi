import 'dart:io';

/// 「从数据根手拼目录」派生点的源码扫描（`storage_area_derivation_guard_test.dart` 与
/// fushi_server 的同名守卫共用**同一条**判据，见 [rootDerivationsIn]）。
///
/// 受管目录只该从登记表（fushi_engine `storage_area.dart`）取：`AppPaths.areaDirectory`
/// / `EnginePaths.areaDirectory` / `StorageAreaPath.pathUnder`。本文件找的是绕开它的写法。

/// documents 根的三种手拼派生（被删掉的 `documents_whitelist_guard_test` 扫的那三种）。
/// 现在一处都不该有：`documentsSubdirectory(String)` 已不存在，`appDirectory.path` 后面
/// 只该跟登记区域的 `pathUnder`。
final List<RegExp> kDocumentsLiteralDerivations = <RegExp>[
  RegExp(r'documentsSubdirectory\('),
  RegExp(r'''appDirectory\.path,\s*['"]'''),
  RegExp(r'appDirectory\.path\}/[A-Za-z0-9_.\-]'),
];

// ── 「从数据根手拼目录 / 状态文件」的判据 ─────────────────────────────────────
//
// app 与 fushi_server 的守卫共用这**一条**，没有第二套口径。它是词法判据，认的是
// 「**根表达式** `.path` + **路径段**」。
//
// 根表达式（三种来源，任一即算）：
//  1. 名字像根的变量 / 字段 / 形参（可带前导 `_`）：`support*`、`doc*` / `docs*` /
//     `documents*`、`databaseDir*`、`appDir*`、`appDoc*`、`platformDocuments*`、
//     `dataDir*`（持久根）；`temp*`、`tmp*`、`cache*`（缓存根）。**这些名字留给根用**：
//     区域内部的目录叫它自己的名字（`runtimeDirectory`、`indexDir`…），不叫
//     `cacheDir` / `dataDirectory`。
//  2. 取根调用直接跟 `.path`：`xxxRoot()` / `xxxRootDirectory()` /
//     `getApplicationSupportDirectory()` / `getTemporaryDirectory()` 等。
//  3. 同一个文件里由取根调用绑定的变量，不论叫什么
//     （`final Directory dir = await getTemporaryDirectory();` 之后的 `dir.path`）。
//
// 路径段：字面量（`, 'x'`、`}/x`、`}${Platform.pathSeparator}x`、`+ '/x'`）或命名常量
// （`, _kFooDirName`、`}/$kFooFileName`、`Foo.barFileName`）。
//
// 两种**有证据**的排除（都不是按名字放过一类变量）：
//  - 变量在同一个文件里绑定自一次性目录工厂（`createTemp(…)`、
//    `createSourceScanTempDir(…)` 这类 `create…Temp…(`）或区域接口（`areaDirectory(` /
//    `pathUnder(` / `.area(`）：它是一次性目录或某个区域的目录，后面拼的是区域内部
//    子路径，不是根下的新目录。
//  - 名字是运行时拼出来的条目（字面量后面紧跟 `$` 插值，`'clip_$stamp.aac'`，含相邻
//    字面量 `'clip_' '${stamp}.aac'`）且根是
//    **缓存根**（由名字或取根调用可判）：这种条目没有固定名字、登记不了，而缓存根整根
//    都是缓存（`StorageRootId.wholeRootIsCache`），里面没登记的东西按登记表就是纯缓存。
//    持久根下运行时拼名字的条目照样算命中。
//
//    不带限定名、文件里也没有声明成 `const String` 的标识符段（`, fileName`，形参 /
//    局部变量）同样是运行时的名字，按同一条处理。
//
// 另：标识符后面紧跟 `:` 的是下一个命名实参（`x.path, fileName: …`）；字面量后面紧跟 `:` 的是 map 的下一个键（`'documents': docs.path, 'support': …`），
// 不是路径段。
//
// 认不出的写法（根经名字不像根的形参层层传下去再拼）要靠取根函数的返回类型封堵，
// 不是这条词法判据能做到的。

const String _persistentRootName =
    r'_?(?:[sS]upport|[dD]oc(?:s|uments)?|[dD]atabaseDir|appDir|appDoc|'
    r'platformDocuments|dataDir)\w*';
const String _cacheRootName = r'_?(?:[tT]emp|[tT]mp|[cC]ache)\w*';
const String _cacheRootAccessor =
    r'(?:getTemporaryDirectory|getApplicationCacheDirectory|'
    r'tempRootDirectory|appCacheRootDirectory)\(\)';
const String _rootAccessor =
    r'(?:\w*Root(?:Directory)?|get(?:ApplicationSupport|ApplicationDocuments|'
    r'Temporary|ApplicationCache)Directory)\(\)';
const String _segmentSeparator =
    r'(?:,\s*|\}/|\}\$\{(?:Platform\.pathSeparator|p\.separator)\}|'
    r'\s*\+\s*(?:Platform\.pathSeparator\s*\+\s*)?)';
const String _namedConstant =
    r'(?:\w+\.)?(?:_?k[A-Z]\w*|'
    r'\w*(?:[dD]ir|[dD]irectory|[fF]ile|[fF]older)Name)';
const String _quote = '[\'"]';

/// 倒数第 2 组 = 字面量段，最后一组 = 命名常量段。
const String _segment =
    '(?:(?:$_quote/?|(?<=[/}]))'
    r'([A-Za-z0-9_.\-]+)(?![A-Za-z0-9_.\-])'
    '(?!$_quote'
    r'\s*:)'
    r'|(?:(?<=[/}])\$\{?)?'
    '($_namedConstant)'
    r'(?![\w(.])(?!\s*:))';

final RegExp _identifierDerivation = RegExp(
  r'\b(\w+)\.path'
  '$_segmentSeparator$_segment',
);
final RegExp _inlineAccessorDerivation = RegExp(
  '($_rootAccessor)'
  r'\)?\.path'
  '$_segmentSeparator$_segment',
);
final RegExp _persistentRootNameOnly = RegExp('^$_persistentRootName\$');
final RegExp _cacheRootNameOnly = RegExp('^$_cacheRootName\$');
final RegExp _cacheRootAccessorOnly = RegExp('^$_cacheRootAccessor\$');
const String _nonRootEvidence =
    r'(?:\bcreate\w*Temp\w*\(|areaDirectory\(|pathUnder\(|\.area\()';

/// 字面量后面紧跟插值，或隔着一对相邻字面量的引号紧跟插值。
final RegExp _runtimeNameTail = RegExp('(?:$_quote\\s*$_quote)?\\\$');

/// 命名常量段其实是不是运行时的值：不带限定名、不是 `k…` 常量、同一个文件里也没有
/// 声明成 `const String`（形参、局部变量）。
bool _isRuntimeIdentifier(String code, String name) {
  if (name.contains('.') || RegExp(r'^_?k[A-Z]').hasMatch(name)) return false;
  return !RegExp('const\\s+String\\s+${RegExp.escape(name)}\\b').hasMatch(code);
}

typedef _RootVariable = ({bool root, bool cache, bool exempt});

/// [code] 里的全部「根 + 路径段」派生点（判据见上），返回每处的路径段。
Set<String> rootDerivationsIn(String code) {
  final Set<String> out = <String>{};
  void consider(RegExpMatch m, {required bool cacheRoot}) {
    final String? literal = m.group(m.groupCount - 1);
    final String segment = literal ?? m.group(m.groupCount)!;
    final bool runtimeName = literal != null
        ? _runtimeNameTail.matchAsPrefix(code, m.end) != null
        : _isRuntimeIdentifier(code, segment);
    if (runtimeName && cacheRoot) return;
    out.add(segment);
  }

  for (final RegExpMatch m in _inlineAccessorDerivation.allMatches(code)) {
    consider(m, cacheRoot: _cacheRootAccessorOnly.hasMatch(m.group(1)!));
  }
  final Map<String, _RootVariable> variables = <String, _RootVariable>{};
  for (final RegExpMatch m in _identifierDerivation.allMatches(code)) {
    final String name = m.group(1)!;
    final _RootVariable v = variables[name] ??= _classifyVariable(code, name);
    if (!v.root || v.exempt) continue;
    consider(m, cacheRoot: v.cache);
  }
  return out;
}

_RootVariable _classifyVariable(String code, String name) {
  final String escaped = RegExp.escape(name);
  final RegExpMatch? bound = RegExp(
    '\\b$escaped\\s*=(?!=)\\s*(?:await\\s+)?(?:\\w+\\.)*($_rootAccessor)\\s*;',
  ).firstMatch(code);
  final bool persistentName = _persistentRootNameOnly.hasMatch(name);
  final bool cacheName = _cacheRootNameOnly.hasMatch(name);
  return (
    root: persistentName || cacheName || bound != null,
    cache:
        !persistentName &&
        (cacheName ||
            (bound != null &&
                _cacheRootAccessorOnly.hasMatch(bound.group(1)!))),
    exempt: RegExp(
      '\\b$escaped\\s*=(?!=)[^;]*?$_nonRootEvidence',
    ).hasMatch(code),
  );
}

/// 路径构造的上下文：字面量前 120 个字符里出现过它，才算「在拼路径」。
final RegExp _pathContext = RegExp(
  r'(?:\b(?:p|path)\.join(?:All)?\(|Directory\(|File\()',
);

/// [root] 下全部手写 `.dart`（不含生成文件），路径用 `/`。
List<File> dartSourcesUnder(String root) {
  final Directory dir = Directory(root);
  if (!dir.existsSync()) return const <File>[];
  return dir
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .where(
        (File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'),
      )
      .toList();
}

/// 去掉整行注释后的源码（文档里举的目录名不算派生点）。
String codeOf(File file) => file
    .readAsLinesSync()
    .where((String line) => !line.trimLeft().startsWith('//'))
    .join('\n');

String posixPath(File file) => file.path.replaceAll(r'\', '/');

/// 每个文件里的「根 + 路径段」派生点（[rootDerivationsIn]）。
Map<String, Set<String>> rootDerivations(Iterable<File> sources) {
  final Map<String, Set<String>> out = <String, Set<String>>{};
  for (final File f in sources) {
    final Set<String> hits = rootDerivationsIn(codeOf(f));
    if (hits.isNotEmpty) out[posixPath(f)] = hits;
  }
  return out;
}

/// 直接调平台接口取 Application Support 目录的文件（应当只有 `AppPaths` 自己）。
List<String> directPlatformSupportCalls(Iterable<File> sources) => <String>[
  for (final File f in sources)
    if (codeOf(f).contains('getApplicationSupportDirectory(')) posixPath(f),
];

/// 每个文件里在路径构造上下文中手写出来的登记区域名（[areaNames] 来自登记表）。
/// [registryFiles]（登记表自己的定义文件）不算。
Map<String, Set<String>> registeredNameLiterals(
  Iterable<File> sources, {
  required Set<String> areaNames,
  required Set<String> registryFiles,
}) {
  final RegExp quoted = RegExp(
    '[\'"](${areaNames.map(RegExp.escape).join('|')})[\'"]',
  );
  final Map<String, Set<String>> out = <String, Set<String>>{};
  for (final File f in sources) {
    final String path = posixPath(f);
    if (registryFiles.any(path.endsWith)) continue;
    final String code = codeOf(f);
    for (final RegExpMatch m in quoted.allMatches(code)) {
      final int from = m.start < 120 ? 0 : m.start - 120;
      if (!_pathContext.hasMatch(code.substring(from, m.start))) continue;
      (out[path] ??= <String>{}).add(m.group(1)!);
    }
  }
  return out;
}

/// 清单的两个方向：[actual] 里清单没有的 = 新增（要拦）；[baseline] 里 [actual] 已经
/// 没有的 = 迁走了却没收紧清单（也要红，否则腾出来的额度会被新的字面量悄悄用掉）。
({Map<String, Set<String>> added, Map<String, Set<String>> stale}) ratchetDiff({
  required Map<String, Set<String>> actual,
  required Map<String, Set<String>> baseline,
}) {
  Map<String, Set<String>> minus(
    Map<String, Set<String>> a,
    Map<String, Set<String>> b,
  ) => <String, Set<String>>{
    for (final MapEntry<String, Set<String>> e in a.entries)
      if (e.value.difference(b[e.key] ?? const <String>{}).isNotEmpty)
        e.key: e.value.difference(b[e.key] ?? const <String>{}),
  };
  return (added: minus(actual, baseline), stale: minus(baseline, actual));
}
