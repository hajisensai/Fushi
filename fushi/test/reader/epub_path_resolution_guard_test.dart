import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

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
/// （[writesContainmentCheck]：`isWithin(`、`relative(…)` 后比前导 `..`、按分隔符做前缀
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

  test('判定函数认得 isWithin（内联 / 分步 / 裸调）、相对化比 .. 、分隔符前缀三类包含判据（变异自测）', () {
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
    // 不经 isWithin：按「根 + 分隔符」做字符串前缀比较。
    const String separatorPrefix = r'''
bool inside(String root, String c) => c.startsWith('$root${p.separator}');
''';
    // 只拒 `..` 段、不拿解析结果对根比的 key 归一（如 foldEpubImageKey）不算包含判据。
    const String keyFold = '''
String? fold(String s) => s == '..' || s.startsWith('../') ? null : s;
''';
    expect(writesContainmentCheck(stepwise), isTrue);
    expect(writesContainmentCheck(inline), isTrue);
    expect(writesContainmentCheck(bare), isTrue);
    expect(writesContainmentCheck(relativePrefix), isTrue);
    expect(writesContainmentCheck(relativeSegments), isTrue);
    expect(writesContainmentCheck(separatorPrefix), isTrue);
    expect(writesContainmentCheck(viaResolver), isFalse);
    expect(writesContainmentCheck(keyFold), isFalse);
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
    expect(
      page,
      contains('Map<EpubResolvedPath, Uint8List> _sanitizedCssCache'),
    );
    expect(
      page,
      contains(
        'LinkedHashMap<EpubResolvedPath, Uint8List> _sanitizedHtmlCache',
      ),
    );
    final String index = File(
      'lib/src/reader/reader_chapter_path_index.dart',
    ).readAsStringSync();
    expect(index, contains('int indexOf(EpubResolvedPath path)'));
  });
}

/// [source]（Dart 源码）是否自己写了路径包含判据。按能力判，不看实参是不是
/// canonicalize、是不是同一条语句，注释里的不算：
/// - 出现 `isWithin(`；
/// - 既有 `relative(` 又拿什么去比前导 `..`（`startsWith('..` / `== '..'`）——相对化后
///   看是否以 `..` 开头，就是不经 isWithin 的同一个判据；
/// - 按分隔符做字符串前缀比较（`startsWith('$root${p.separator}')`）。
///
/// 只拒 `..` 段而不相对化的 key 归一（`foldEpubImageKey` 那类）不在此列：它判的是一个
/// 相对 key 自身是否越界，不是把盘上路径对某个根比。
bool writesContainmentCheck(String source) {
  final String code = maskComments(source);
  if (_isWithinCall.hasMatch(code)) return true;
  if (_relativeCall.hasMatch(code) && _dotDotComparison.hasMatch(code)) {
    return true;
  }
  return _separatorPrefix.hasMatch(code);
}

/// [source] 是否摸到书的解压树：注释外出现书解压树的标识（解压根列 `extractDir`、
/// EPUB 包目录 `OEBPS`、解析结果 `EpubBook`、漫画书目录 `MangaStorage`）。
bool touchesBookTree(String source) =>
    _bookTreeIdentifier.hasMatch(maskComments(source));

final RegExp _isWithinCall = RegExp(r'\bisWithin\(');
final RegExp _relativeCall = RegExp(r'\brelative\(');
final RegExp _dotDotComparison = RegExp(
  r'''startsWith\(\s*['"]\.\.|==\s*(['"])\.\.\1|(['"])\.\.\2\s*==''',
);
final RegExp _separatorPrefix = RegExp(r'\.startsWith\([^;]*\bseparator\b');
final RegExp _bookTreeIdentifier = RegExp(
  r'\b(?:extractDir|OEBPS|EpubBook|MangaStorage)\b',
);
