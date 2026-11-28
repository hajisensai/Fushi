import 'dart:io';

/// 「根 + 字面量」目录派生点的源码扫描（`storage_area_derivation_guard_test.dart` 与
/// fushi_server 的同名守卫共用同一套口径）。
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

/// 「某个数据根变量 `.path` 后面直接拼字面量」：`p.join(support.path, 'x')`、
/// `'${docs.path}/x'`、`(await AppPaths.supportRootDirectory()).path, 'x'`。
/// 第 1 组 = 字面量的第一段。
final RegExp kRootLiteralDerivation = RegExp(
  r'(?:\b(?:[sS]upport|[dD]oc(?:s|uments)?|[dD]atabaseDir|appDir|appDoc|'
  r'platformDocuments|[tT]emp|dataDir|[cC]ache)\w*|\w*Root(?:Directory)?\(\)\))'
  r'''\.path(?:,\s*['"]|\}/)([A-Za-z0-9_.\-]+)''',
);

/// app 侧零容忍用的口径：「**持久**数据根（documents / support / 平台 support）的
/// `.path` 后面直接拼字面量」。与 [kRootLiteralDerivation] 的差别，都是为了让它能
/// 做到一处不留、不需要基线：
///
/// - 不按变量名猜 `temp*` / `cache*` / `dataDir*`：app 里叫这些名字的几乎都是
///   `createTemp` 出来的一次性目录、某个视频自己的缓存目录、某个区域目录本身，不是
///   数据根。缓存 / 临时根用取根函数的写法（`…RootDirectory()).path, 'x'`）照样会被
///   抓到；而那两种根整根都是缓存（`StorageRootId.wholeRootIsCache`），里面没登记的
///   东西按登记表就是纯缓存，不存在「漏登记所以归类错」。
/// - 字面量后面紧跟 `:` 的是 map 的下一个键（`'documents': docs.path, 'support': …`），
///   不是路径段。
final RegExp kPersistentRootLiteralDerivation = RegExp(
  r'(?:\b(?:[sS]upport|[dD]oc(?:s|uments)?|[dD]atabaseDir|appDir|appDoc|'
  r'platformDocuments)\w*|\w*Root(?:Directory)?\(\)\))'
  r"""\.path(?:,\s*['"]|\}/)([A-Za-z0-9_.\-]+)(?![A-Za-z0-9_.\-])(?!['"]\s*:)""",
);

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

/// 每个文件里「数据根 `.path` + 字面量」拼出来的第一段名字。[pattern] 的第 1 组是
/// 那个名字（默认 [kRootLiteralDerivation]）。
Map<String, Set<String>> rootLiteralDerivations(
  Iterable<File> sources, {
  RegExp? pattern,
}) {
  final RegExp re = pattern ?? kRootLiteralDerivation;
  final Map<String, Set<String>> out = <String, Set<String>>{};
  for (final File f in sources) {
    final String code = codeOf(f);
    for (final RegExpMatch m in re.allMatches(code)) {
      (out[posixPath(f)] ??= <String>{}).add(m.group(1)!);
    }
  }
  return out;
}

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

/// 棘轮的两个方向：[actual] 里基线没有的 = 新增（要拦）；[baseline] 里 [actual] 已经
/// 没有的 = 迁走了却没收紧基线（也要红，否则腾出来的额度会被新的字面量悄悄用掉）。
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
