import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/field_declaration_scan.dart';
import '../helpers/source_guard.dart';

/// 架构守卫（G5 `OpenedEpubBook`，审查项 epub-model-logic-in-page）：书内 href → 解压根
/// 下真实路径的越界解析只有一份实现，`EpubExtractRoot.resolve`
/// （packages/fushi_engine/lib/epub/epub_extract_root.dart）。
///
/// 收编前这条规则手写了 6 处（阅读器资源服务、章节预取、预热配额、图片查看器、合集卷、
/// 解析器），每处各自记「校验用 canonicalize、真实路径用 normalize」（BUG-1218），漏一处
/// 就是大小写敏感平台整本 404 或 `../` 越界读文件；LRU 缓存键也因为两边算法不同而永不
/// 命中（BUG-270）。现在解析结果是 extension type `EpubResolvedPath`，缓存 / 反查表 / 资源
/// 服务只收它。
///
/// 判据按**能力**、不按写法形态：受守卫的文件里除白名单外，一律不许自己写路径包含判据
/// （[writesContainmentCheck]：`isWithin(`、`relative(…)` 后查 `..` 段、拿路径做字符串前缀
/// 比较）。只认「同一条语句里 isWithin 套 canonicalize」挡不住最常见的分步写法。
///
/// 受守卫范围也不只靠手列目录：除了书 / 漫画阅读与解析模块，`fushi/lib` 与
/// `packages/*/lib` 下凡是摸到书的解压树的文件（[touchesBookTree]：代码里出现
/// `extractDir` / `OEBPS` / `EpubBook` / `MangaStorage`）都进范围——书内 href 解析写到
/// 别的目录里同样扫得到。
void main() {
  /// 书 / 漫画阅读与解析模块（相对 fushi/），整片受守卫。
  const List<String> moduleRoots = <String>[
    '../packages/fushi_engine/lib/epub',
    'lib/src/epub',
    'lib/src/reader',
    'lib/src/pages/implementations/reader_fushi',
    'lib/src/pages/implementations/reader_fushi_page.dart',
    'lib/src/pages/implementations/illustrations_viewer_page.dart',
    // 漫画页图解析（BUG-1221 同一条规则）：`MangaStorage.pageFileCandidate` 也只经
    // `EpubExtractRoot.resolve`，阅读器拦截器的 403 判别与 Mihon 本地页源都复用它。
    '../packages/fushi_engine/lib/media/manga',
    'lib/src/media/manga/reader',
    'lib/src/media/manga/mihon/manga_page_provider.dart',
  ];

  /// 按 [touchesBookTree] 派生范围时扫的源码树（相对 fushi/）：app 本体 + 每个包的 lib。
  List<String> derivedScanRoots() => <String>[
    'lib',
    for (final Directory pkg in Directory(
      '../packages',
    ).listSync().whereType<Directory>())
      if (Directory(p.join(pkg.path, 'lib')).existsSync())
        p.join(pkg.path, 'lib'),
  ];

  /// 允许自己写包含判据的文件与理由：书内 href 的越界解析只有解析器本体一处；其余判的
  /// 根都不是书的解压根（书库根、持久化目录、数据根、备份 / 同步包的目标目录…），与书内
  /// href 无关，各自的根语义不能借道 `EpubExtractRoot`。某个文件不再需要豁免就从表里删掉
  /// （死条目报红）。
  const Map<String, String> allowed = <String, String>{
    '../packages/fushi_engine/lib/epub/epub_extract_root.dart':
        '唯一的书内 href 越界解析器本体',
    '../packages/fushi_engine/lib/epub/book_content_restore.dart':
        '`bookDirWithinLibrary` 判书目录是否在书库根下（书库根判据的唯一实现）',
    'lib/src/reader/reader_settings.dart':
        '`safeFontPath` 判字体文件是否在允许的字体目录下，不是书内 href 解析',
    '../packages/fushi_engine/lib/media/manga/manga_folder_plan.dart':
        '文件夹导入把扫描到的页图按扫描根相对化分组，判的是扫描根归属',
    '../packages/fushi_engine/lib/media/audiobook/audiobook_alignment_service.dart':
        '删旧字幕副本前判它在有声书持久化目录下（引用导入的用户原件不删）',
    '../packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart':
        '有声书持久化目录归属、视频文件是否在来源根下',
    '../packages/fushi_engine/lib/sync/sync_asset_package_service.dart':
        '同步资产包解包：对端 manifest 给的目录名 / 相对路径落在目标目录下（zip-slip）',
    'lib/src/media/manga/audio/manga_audio_package_export.dart':
        '漫画有声包导出：成品清单引用的音频落在清单目录下',
    'lib/src/settings/storage_owners.dart': '本地 TTS 引擎安装目录是否在可删的存储根下',
    'lib/src/storage/data_root_migrator.dart': '数据根迁移：新旧根 / 可执行文件的嵌套判断',
    'lib/src/storage/sandbox_relocation.dart': '沙盒迁移：两个数据根互相嵌套的判断',
    'lib/src/sync/backup_service/path_rebase.part.dart':
        '备份恢复：备份里的相对路径重定位后落在视频根下',
    'lib/src/sync/backup_service/restore.part.dart': '备份恢复：备份里的相对路径落在目标根下',
    'lib/src/sync/backup_service.dart':
        '备份导出：`_isUnderRoot` 判待打包文件 / 书目录是否在书库根、资源根下（决定走整树打包还是单独补录）',
  };

  List<File> dartFiles(String root) {
    final FileSystemEntityType type = FileSystemEntity.typeSync(root);
    expect(type, isNot(FileSystemEntityType.notFound), reason: '$root 不存在');
    if (type == FileSystemEntityType.file) return <File>[File(root)];
    return Directory(root)
        .listSync(recursive: true)
        .whereType<File>()
        .where((File f) => f.path.endsWith('.dart'))
        .toList();
  }

  String key(String path) => p.posix.joinAll(p.split(p.normalize(path)));

  test('判定函数认得 isWithin（内联 / 分步 / 裸调）、相对化查 .. 段、路径前缀比较三类包含判据（变异自测）', () {
    // 分步：根和被测路径先各自 canonicalize 进局部变量（manga_fushi_page 的写法）。
    const String stepwise = '''
String? resolveA(String dir, String href) {
  final String root = p.canonicalize(dir);
  final String cand = p.canonicalize(p.join(dir, href));
  if (!p.isWithin(root, cand)) return null;
  return p.normalize(p.join(dir, href));
}
''';
    // 内联：根存字段、被测路径现场 canonicalize。
    const String inline = '''
String? resolveB(String dir, String href) {
  if (!p.isWithin(_canonRoot, p.canonicalize(p.join(dir, href)))) return null;
  return null;
}
''';
    // 不带 path 前缀的裸调。
    const String bare = 'bool f(String a, String b) => isWithin(a, b);';
    // 走解析器的正当写法；只在注释里提到的不算。
    const String viaResolver = '''
// 不要手写 p.isWithin(root, cand)，走 EpubExtractRoot。
File? f(EpubExtractRoot root, String href) => root.resolve(href)?.file;
''';
    // 不经 isWithin：相对化后看前导 `..`（内联与分步两种）。
    const String relativePrefix = '''
String? resolveC(String dir, String cand) {
  if (p.relative(cand, from: dir).startsWith('..')) return null;
  return cand;
}
''';
    const String relativeSegments = '''
String? resolveD(String dir, String cand) {
  final String rel = ctx.relative(cand, from: dir);
  if (ctx.split(rel).first == '..') return null;
  return cand;
}
''';
    // 相对化后不比较、而是查有没有 `..` 段（split 后 contains / 首段比较）。
    const String relativeSplitContains = '''
bool out(String a, String b) => p.split(p.relative(b, from: a)).contains('..');
''';
    const String relativeSlashSegments = '''
bool out(String a, String b) {
  final String r = p.relative(b, from: a);
  return r.split('/').first == '..';
}
''';
    const String relativeSeparatorPrefix = r'''
bool out(String a, String b) =>
    p.relative(b, from: a).startsWith('..${p.separator}');
''';
    // 不经 isWithin：按「根 + 分隔符」做字符串前缀比较。
    const String separatorPrefix = r'''
bool inside(String root, String c) => c.startsWith('$root${p.separator}');
''';
    // 字面量 `/` 当分隔符，根是现场 canonicalize 的结果。
    const String literalSlashPrefix = r'''
bool inside(String a, String b) =>
    p.canonicalize(b).startsWith('${p.canonicalize(a)}/');
''';
    // 不带分隔符的前缀比较（会把同前缀的兄弟目录误判成在根内的经典写法）。
    const String bareCanonicalPrefix = '''
bool inside(String a, String b) =>
    p.canonicalize(b).startsWith(p.canonicalize(a));
''';
    // 根存在以 Dir / Root / Base / Norm 结尾的变量里，再做前缀比较。
    const String rootVariablePrefix = r'''
bool a(String rootDir, String c) => c.startsWith('$rootDir/');
bool b(String extractRoot, String c) => c.startsWith(extractRoot);
''';
    // 只拒 `..` 段、不拿解析结果对根比的 key 归一（如 foldEpubImageKey）不算包含判据。
    const String keyFold = '''
String? fold(String s) => s == '..' || s.startsWith('../') ? null : s;
''';
    // 拿常量目录名剥前缀（MangaStorage.pageRelativePath）、拿任意前缀变量比，都不是
    // 对某个根做包含判断。
    const String constantPrefixStrip = r'''
bool g(String n) => n.toLowerCase().startsWith('$kImagesDirName/');
bool h(String n, String prefix) => n.startsWith(prefix);
bool i(String href) => href.startsWith('data:');
''';
    expect(writesContainmentCheck(stepwise), isTrue);
    expect(writesContainmentCheck(inline), isTrue);
    expect(writesContainmentCheck(bare), isTrue);
    expect(writesContainmentCheck(relativePrefix), isTrue);
    expect(writesContainmentCheck(relativeSegments), isTrue);
    expect(writesContainmentCheck(relativeSplitContains), isTrue);
    expect(writesContainmentCheck(relativeSlashSegments), isTrue);
    expect(writesContainmentCheck(relativeSeparatorPrefix), isTrue);
    expect(writesContainmentCheck(separatorPrefix), isTrue);
    expect(writesContainmentCheck(literalSlashPrefix), isTrue);
    expect(writesContainmentCheck(bareCanonicalPrefix), isTrue);
    expect(writesContainmentCheck(rootVariablePrefix), isTrue);
    expect(writesContainmentCheck(viaResolver), isFalse);
    expect(writesContainmentCheck(keyFold), isFalse);
    expect(writesContainmentCheck(constantPrefixStrip), isFalse);
  });

  test('派生范围认得摸到书解压树的文件（变异自测）', () {
    expect(
      touchesBookTree('File? f(String extractDir, String n) => null;'),
      isTrue,
    );
    expect(touchesBookTree("final String d = p.join(root, 'OEBPS');"), isTrue);
    expect(touchesBookTree('void g(EpubBook book) {}'), isTrue);
    expect(touchesBookTree('void h(String root) {}'), isFalse);
    // 只在注释里提到不算。
    expect(touchesBookTree('// extractDir\nvoid h(String root) {}'), isFalse);
  });

  test('书 / 漫画模块与摸到书解压树的文件除白名单外不自己写包含判据', () {
    final Map<String, String> guarded = <String, String>{
      for (final String root in moduleRoots)
        for (final File f in dartFiles(root)) key(f.path): f.readAsStringSync(),
    };
    for (final String root in derivedScanRoots()) {
      for (final File f in dartFiles(root)) {
        final String rel = key(f.path);
        if (guarded.containsKey(rel)) continue;
        final String source = f.readAsStringSync();
        if (touchesBookTree(source)) guarded[rel] = source;
      }
    }
    // 派生范围确实把模块外摸到解压树的文件带进来了（网文插图落盘、备份恢复…）。
    expect(
      guarded.keys,
      containsAll(<String>[
        'lib/src/media/novel/online/lnreader_missing_images.dart',
        'lib/src/sync/backup_service/restore.part.dart',
      ]),
    );
    final Set<String> allowedKeys = allowed.keys.map(key).toSet();
    final List<String> offenders = <String>[];
    final Set<String> allowedHits = <String>{};
    for (final MapEntry<String, String> e in guarded.entries) {
      if (!writesContainmentCheck(e.value)) continue;
      if (allowedKeys.contains(e.key)) {
        allowedHits.add(e.key);
      } else {
        offenders.add(e.key);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '书内路径一律经 EpubExtractRoot.resolve 解析成 EpubResolvedPath，'
          '不要在调用点手写越界判据（判的不是书内 href 就进白名单写明根语义）：'
          '$offenders',
    );
    // 白名单不留死条目：某个文件不再需要豁免就从表里删掉。
    expect(allowedHits, allowedKeys);
  });

  test('缓存键与反查表只收 EpubResolvedPath', () {
    final String page = File(
      'lib/src/pages/implementations/reader_fushi_page.dart',
    ).readAsStringSync();
    // 按语法树取字段的声明类型（field_declaration_scan）：dart format 折行、
    // 注释、别处同名的类型串都不影响判据。
    expect(declaredFieldTypes(page, '_sanitizedCssCache'), <String>[
      'Map<EpubResolvedPath, Uint8List>',
    ]);
    expect(declaredFieldTypes(page, '_sanitizedHtmlCache'), <String>[
      'LinkedHashMap<EpubResolvedPath, SanitizedChapterHtml>',
    ]);
    final String index = File(
      'lib/src/reader/reader_chapter_path_index.dart',
    ).readAsStringSync();
    expect(index, contains('int indexOf(EpubResolvedPath path)'));
  });
}

/// [source]（Dart 源码）是否自己写了路径包含判据。按能力判，不看实参是不是
/// canonicalize、是不是同一条语句，注释里的不算：
/// - 出现 `isWithin(`；
/// - 同一文件里既有 `relative(` 又出现以 `..` 起头的字符串字面量（`'..'`、`'../`、
///   `'..${p.separator}`）——相对化后不论用 startsWith、`==`、split 后 contains 还是
///   取首段比，查的都是「有没有 `..` 段」，就是不经 isWithin 的同一个判据；
/// - 拿路径做字符串前缀比较（[_pathPrefixComparison]）：startsWith 的实参里有分隔符
///   `separator` 或 canonicalize / normalize / absolute 的结果；接收者是这三者的结果；
///   实参是「根变量（`…Dir` / `…Root` / `…Base` / `…Norm`）+ `/` 或分隔符」的插值；
///   实参就是一个根变量（不带分隔符的前缀比较，还会把同前缀的兄弟目录误判成在根内）。
///
/// 只拒 `..` 段而不相对化的 key 归一（`foldEpubImageKey` 那类）不在此列：它判的是一个
/// 相对 key 自身是否越界，不是把盘上路径对某个根比；拿常量目录名剥前缀
/// （`startsWith('$kImagesDirName/')`）也不在此列。
bool writesContainmentCheck(String source) {
  final String code = maskComments(source);
  if (_isWithinCall.hasMatch(code)) return true;
  if (_relativeCall.hasMatch(code) && _dotDotLiteral.hasMatch(code)) {
    return true;
  }
  return _pathPrefixComparison.hasMatch(code);
}

/// [source] 是否摸到书的解压树：注释外出现书解压树的标识（解压根列 `extractDir`、
/// EPUB 包目录 `OEBPS`、解析结果 `EpubBook`、漫画书目录 `MangaStorage`）。
bool touchesBookTree(String source) =>
    _bookTreeIdentifier.hasMatch(maskComments(source));

final RegExp _isWithinCall = RegExp(r'\bisWithin\(');
final RegExp _relativeCall = RegExp(r'\brelative\(');
final RegExp _dotDotLiteral = RegExp(r'''(['"])\.\.(?:\1|[/\\$])''');

/// 会产出规范化路径的调用。
const String _pathCall = r'\b(?:canonicalize|normalize|absolute)\(';

/// 装着某个根目录的变量名。
const String _rootIdent = r'(?:\w*(?:Dir|Root|Base|Norm)|dir|root|base)\b';
final RegExp _pathPrefixComparison = RegExp(
  <String>[
    r'\.startsWith\([^;]*(?:\bseparator\b|' + _pathCall + ')',
    _pathCall + r'[^;]*\)\.startsWith\(',
    r'''\.startsWith\(\s*['"]\$\{?''' +
        _rootIdent +
        r'''\}?(?:[/\\]|\$\{?\w*\.?separator)''',
    r'\.startsWith\(\s*' + _rootIdent + r'\s*\)',
  ].join('|'),
);
final RegExp _bookTreeIdentifier = RegExp(
  r'\b(?:extractDir|OEBPS|EpubBook|MangaStorage)\b',
);
