import 'dart:io';

import 'source_mask.dart';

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

// ── 「从数据根拼出下一级路径」的判据 ─────────────────────────────────────────
//
// app 与 fushi_server 的守卫共用这**一条**，没有第二套口径。它是词法判据，认的是
// 「**根的路径** + 分隔 + **任意段**」：段写成什么都算（字面量、命名常量、局部变量、
// 形参、函数调用、插值），因为受管目录只该从区域接口取，根后面根本不该再手拼一段。
//
// 根的路径（[_Scan.isRootPath]）：
//  1. `<根目录>.path`，根目录是下面任一种：
//     - 名字像根的变量 / 字段 / 形参（[_rootName]：`support*`、`doc*`、`databaseDir*`、
//       `appDir*`、`appDoc*`、`dataDir*`、`temp*`、`tmp*`、`cache*`，以及带前缀的
//       `oldSupportRoot`、`platformDocumentsDir` 这类）。**这些名字留给根用**：区域内部
//       的目录叫它自己的名字（`runtimeDirectory`、`indexDir`…），不叫 `cacheDir`。
//     - 取根调用（[_rootAccessorName]）与 `Directory.systemTemp`；同一个文件里函数体
//       就是根的无参函数 / getter 也算。
//     - 同一个文件里绑定自上面两种的变量，不论叫什么
//       （`final Directory dir = await getTemporaryDirectory();` 之后的 `dir`）。
//  2. 同一个文件里绑定自「根的路径」的 String 变量，不论叫什么
//     （`final String base = (await AppPaths.supportRootDirectory()).path;` 之后的 `base`）。
//  3. 同一个文件里函数体就是「根的路径」的无参函数 / getter 调用
//     （`String _dataDir() => support.path;` 之后的 `_dataDir()`）。
//
// 分隔（三种拼法）：`p.join(根, 段…)` / `p.joinAll([根, 段…])`；字符串插值
// `'${根}/段'`、`'$根${Platform.pathSeparator}段'`（含 `\\`、`p.separator`、名字里带
// sep 的局部变量）；字符串相加 `根 + '/段'`、`根 + Platform.pathSeparator + 段`。
//
// 唯一的排除有证据、不看名字：变量在同一个文件里绑定自一次性目录工厂
// （`createTemp(…)`、`createSourceScanTempDir(…)` 这类 `create…Temp…(`）或区域接口
// （`areaDirectory(` / `pathUnder(` / `.area(`）——它是一次性目录或某个区域的目录，
// 后面拼的是区域内部子路径，不是根下的新条目。
//
// 认不出的写法：根以形参传进来、且形参名字不像根（`void f(String directory)`），或者
// 根经别的文件的函数 / 字段转一手。那要靠取根函数的返回类型封堵，不是词法判据能做到的；
// 这类已知落点在登记表里逐个登记，不靠守卫发现。

const String _rootToken =
    r'(?:[sS]upport|[dD]oc(?:s|uments)?|[dD]atabaseDir|[aA]ppDir|[aA]ppDoc|'
    r'[dD]ataDir|[tT]emp|[tT]mp|[cC]ache)';
const String _rootName =
    '_?(?:$_rootToken'
    r'\w*|[a-z]+(?:[A-Z][a-z]+)*?'
    '(?=[A-Z])$_rootToken'
    r'(?:Root|Dir|Directory|Folder)\w*)';

/// 取根函数的名字：path_provider 的四个取目录函数，或者「限定词* + 根 + Root[Directory]」
/// （`supportRootDirectory`、`_resolveTempRoot`、`platformSupportRootDirectory`、
/// `androidExternalDocumentsRoot`…）。带别的词的（`onlineMangaPageCacheRoot`、
/// `browserExtensionSupportRoot`）是某个子系统自己的目录，不是根。
final RegExp _rootAccessorName = RegExp(
  r'^(?:get(?:ApplicationSupport|ApplicationDocuments|Temporary|'
  r'ApplicationCache)Directory|_?(?:resolve|default|platform|app|ios|android|'
  r'internal|external|location|unassigned)*'
  r'(?:support|documents|temp|cache|data)root(?:directory)?)$',
  caseSensitive: false,
);
const String _nonRootEvidence =
    r'(?:\bcreate\w*Temp\w*\(|areaDirectory\(|pathUnder\(|\.area\()';
const String _separatorExpression =
    r'(?:Platform\.pathSeparator|(?:p|path)\.separator|\w*[sS]ep(?:arator)?)';

final RegExp _rootNameOnly = RegExp('^$_rootName\$');
final RegExp _callTail = RegExp(r'(?:^|\.)(\w+)\(\)$');
final RegExp _memberChain = RegExp(r'^[\w.!?]*?(\w+)[!?]?$');
final RegExp _bareIdentifier = RegExp(r'^\w+$');
final RegExp _directoryOf = RegExp(r'^Directory\((.+)\)$', dotAll: true);
final RegExp _alternativeSplit = RegExp(r'\?\?|\s\?\s|\s:\s');
final RegExp _constructedPath = RegExp(r'''join\(|Directory\(|File\(|['"]''');
final RegExp _bareCall = RegExp(r'^(\w+)\(\)$');
final RegExp _joinCall = RegExp(
  r'(?<![\w.])(?:(?:p|path)\.)?join(All)?\(\s*(?:<String>\s*)?',
);
final RegExp _interpolatedRoot = RegExp(
  r'\$(?:\{([^{}]+)\}|(\w+))'
  r'(?:/|\\\\|\$\{?'
  '$_separatorExpression'
  r'\}?)',
);
final RegExp _interpolatedSegment = RegExp(
  r'(?:[A-Za-z0-9_.\-]|\$\w+|\$\{[^{}]*\})*',
);
final RegExp _concatenatedRoot = RegExp(
  r'((?:\(\s*await\s+)?[\w.!?]+(?:\(\))?\)?\.path|\b\w+(?:\(\))?)\s*\+\s*'
  '(?:($_separatorExpression)'
  r'''\s*\+\s*|(?=['"][/\\]))''',
);
final RegExp _continuedLiteral = RegExp(r'''['"]\s*(?:\+|['"])''');
final RegExp _concatenatedLiteral = RegExp(r'''['"][/\\]+([^'"/\\]*)''');

/// [code] 里的全部「根 + 分隔 + 段」派生点（判据见上），返回每处的段（原样的表达式
/// 文本；纯字面量去掉引号）。
Set<String> rootDerivationsIn(String code) => <String>{
  for (final RootDerivationSite site in rootDerivationSitesIn(code))
    site.segment,
};

/// 一处派生点：段文本与它所在的行号（从 1 起）。
typedef RootDerivationSite = ({int line, String segment});

/// 同 [rootDerivationsIn]，带行号（守卫报红时指到具体那一行）。
List<RootDerivationSite> rootDerivationSitesIn(String code) =>
    _Scan(code).derivations();

class _Scan {
  _Scan(this.code);

  final String code;
  final Map<String, bool> _directories = <String, bool>{};
  final Map<String, bool> _paths = <String, bool>{};
  final Map<String, bool> _pathCalls = <String, bool>{};
  final Map<String, bool> _directoryCalls = <String, bool>{};

  List<RootDerivationSite> derivations() {
    final List<RootDerivationSite> out = <RootDerivationSite>[];
    void add(int offset, String segment) => out.add((
      line: '\n'.allMatches(code.substring(0, offset)).length + 1,
      segment: segment,
    ));
    for (final RegExpMatch m in _joinCall.allMatches(code)) {
      int start = m.end;
      if (m.group(1) != null && start < code.length && code[start] == '[') {
        start++;
      }
      final List<String> arguments = _argumentsFrom(start);
      if (arguments.length < 2 || !isRootPath(arguments.first)) continue;
      add(m.start, _segmentText(arguments[1]));
    }
    for (final RegExpMatch m in _interpolatedRoot.allMatches(code)) {
      if (!isRootPath(m.group(1) ?? m.group(2)!)) continue;
      final Match segment = _interpolatedSegment.matchAsPrefix(code, m.end)!;
      // `'${root.path}/'` 自己不是派生点（前缀比较用）；后面紧跟相邻字面量 / `+` 才是。
      if (segment.end == m.end &&
          _continuedLiteral.matchAsPrefix(code, m.end) == null) {
        continue;
      }
      add(m.start, segment.group(0)!.isEmpty ? '<拼接>' : segment.group(0)!);
    }
    for (final RegExpMatch m in _concatenatedRoot.allMatches(code)) {
      if (!isRootPath(m.group(1)!)) continue;
      if (m.group(2) == null) {
        add(
          m.start,
          _concatenatedLiteral.matchAsPrefix(code, m.end)!.group(1)!,
        );
      } else {
        add(m.start, _segmentText(_argumentsFrom(m.end).first));
      }
    }
    return out;
  }

  /// [raw] 是不是某个根的路径字符串。
  bool isRootPath(String raw, [int depth = 0]) {
    if (depth > 4) return false;
    final String e = _unwrap(raw);
    if (e.endsWith('.path')) {
      return isRootDirectory(e.substring(0, e.length - '.path'.length), depth);
    }
    if (_bareIdentifier.hasMatch(e)) {
      return _paths[e] ??= _classify(
        e,
        (String rhs) => isRootPath(rhs, depth + 1),
      );
    }
    final RegExpMatch? call = _bareCall.firstMatch(e);
    if (call != null) {
      return _pathCalls[call.group(1)!] ??= _classifyCall(
        call.group(1)!,
        (String body) => isRootPath(body, depth + 1),
        orElse: false,
      );
    }
    return false;
  }

  /// [raw] 是不是某个根目录（`Directory`）。
  bool isRootDirectory(String raw, [int depth = 0]) {
    if (depth > 4) return false;
    final String e = _unwrap(raw);
    if (e == 'Directory.systemTemp') return true;
    final RegExpMatch? call = _callTail.firstMatch(e);
    if (call != null) {
      final String name = call.group(1)!;
      return _directoryCalls[name] ??= _classifyCall(
        name,
        (String body) => isRootDirectory(body, depth + 1),
        orElse: _rootAccessorName.hasMatch(name),
      );
    }
    final RegExpMatch? wrapped = _directoryOf.firstMatch(e);
    if (wrapped != null) return isRootPath(wrapped.group(1)!, depth + 1);
    final RegExpMatch? chain = _memberChain.firstMatch(e);
    if (chain == null) return false;
    final String name = chain.group(1)!;
    return _directories[name] ??= _classify(
      name,
      (String rhs) => isRootDirectory(rhs, depth + 1),
    );
  }

  /// 变量 [name] 是不是根（[isRoot] 判它的绑定右侧）。按证据强弱：
  ///  1. 绑定自一次性目录工厂 / 区域接口 → 不是；
  ///  2. 任一处绑定的右侧（`??`、三目的任一分支）是根 → 是；
  ///  3. 每一处绑定的右侧都是就地拼出来的路径（`join(` / `Directory(` / 字符串）→ 不是：
  ///     它是根下面的某个目录，拼它的那一处自己会按「根 + 段」被查；
  ///  4. 没有绑定（形参、字段）或右侧看不透（别的函数的返回值）→ 看名字像不像根。
  bool _classify(String name, bool Function(String rhs) isRoot) {
    final String escaped = RegExp.escape(name);
    if (RegExp('\\b$escaped\\s*=(?!=)[^;]*?$_nonRootEvidence').hasMatch(code)) {
      return false;
    }
    final List<String> bindings = <String>[
      for (final RegExpMatch m in RegExp(
        '\\b$escaped\\s*=(?!=)\\s*([^;=]+);',
      ).allMatches(code))
        m.group(1)!,
      // getter 的函数体同样是它的「绑定」。
      for (final RegExpMatch m in RegExp(
        '\\bget\\s+$escaped\\s*(?:async\\s*)?=>\\s*([^;]+);',
      ).allMatches(code))
        m.group(1)!,
    ];
    if (bindings.any(
      (String rhs) => rhs.split(_alternativeSplit).any(isRoot),
    )) {
      return true;
    }
    if (bindings.isNotEmpty && bindings.every(_constructedPath.hasMatch)) {
      return false;
    }
    return _rootNameOnly.hasMatch(name);
  }

  /// 无参函数 / getter [name] 的返回值是不是根。函数体写在同一个文件里
  /// （`=> x;` 或 `{ return x; }`）就按函数体判；看不到函数体时用 [orElse]。
  bool _classifyCall(
    String name,
    bool Function(String body) isRoot, {
    required bool orElse,
  }) {
    final List<String> bodies = <String>[
      for (final RegExpMatch m in RegExp(
        '\\b${RegExp.escape(name)}\\b(?:\\(\\))?\\s*(?:async\\s*)?'
        r'(?:=>\s*|\{\s*return\s+)([^;]+);',
      ).allMatches(code))
        m.group(1)!,
    ];
    if (bodies.isEmpty) return orElse;
    return bodies.any(
      (String body) => body.split(_alternativeSplit).any(isRoot),
    );
  }

  /// 去掉 `await`、包着的一层括号、尾部的 `!`。
  static String _unwrap(String raw) {
    String e = raw.trim();
    while (true) {
      final String before = e;
      if (e.startsWith('await ')) e = e.substring('await '.length).trim();
      if (e.endsWith('!')) e = e.substring(0, e.length - 1).trim();
      if (e.startsWith('(') && _closes(e, 0) == e.length - 1) {
        e = e.substring(1, e.length - 1).trim();
      }
      if (e == before) return e;
    }
  }

  /// [text] 里 [open] 处那个左括号对应的右括号下标（找不到返回 -1）。
  static int _closes(String text, int open) {
    int depth = 0;
    for (int i = open; i < text.length; i++) {
      if (text[i] == '(') depth++;
      if (text[i] == ')' && --depth == 0) return i;
    }
    return -1;
  }

  /// 从 [start] 起按顶层逗号切出的实参文本，到所在的括号 / 方括号收口、或语句结束为止。
  List<String> _argumentsFrom(int start) {
    final List<String> out = <String>[];
    final StringBuffer current = StringBuffer();
    int depth = 0;
    String quote = '';
    int i = start;
    for (; i < code.length; i++) {
      final String c = code[i];
      if (quote.isNotEmpty) {
        current.write(c);
        if (c == r'\' && i + 1 < code.length) {
          current.write(code[++i]);
        } else if (c == quote) {
          quote = '';
        }
        continue;
      }
      if (c == "'" || c == '"') {
        quote = c;
      } else if (c == '(' || c == '[' || c == '{') {
        depth++;
      } else if (c == ')' || c == ']' || c == '}') {
        if (depth == 0) break;
        depth--;
      } else if (depth == 0 && (c == ',' || c == ';')) {
        out.add(current.toString());
        current.clear();
        if (c == ';') return out;
        continue;
      }
      current.write(c);
    }
    if (current.toString().trim().isNotEmpty) out.add(current.toString());
    return out;
  }

  static String _segmentText(String raw) {
    final String e = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    final RegExpMatch? literal = RegExp(
      r'''^['"]([^'"$]*)['"]$''',
    ).firstMatch(e);
    return literal?.group(1) ?? e;
  }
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

/// 注释换成等长空白后的源码（文档里举的目录名不算派生点）。
String codeOf(File file) => maskComments(file.readAsStringSync());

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

/// [hits]（文件 → 段）里每一处的 `文件:行号  段`，守卫报红时直接指到那一行。
String describeRootDerivations(
  Iterable<File> sources,
  Map<String, Set<String>> hits,
) => <String>[
  for (final File f in sources)
    if (hits.containsKey(posixPath(f)))
      for (final RootDerivationSite site in rootDerivationSitesIn(codeOf(f)))
        if (hits[posixPath(f)]!.contains(site.segment))
          '${posixPath(f)}:${site.line}  ${site.segment}',
].join('\n');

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
