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
/// 判据按**能力**、不按写法形态：epub / reader 目录里除白名单外一律不许出现
/// `isWithin(`。只认「同一条语句里 isWithin 套 canonicalize」挡不住最常见的分步写法
/// （先把根和被测路径各自 canonicalize 进局部变量，再 `p.isWithin(root, cand)`）。
void main() {
  /// 受守卫的源码根（相对 fushi/）。
  const List<String> roots = <String>[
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

  /// 允许出现 `isWithin(` 的文件与理由。书内 href 的越界解析只有解析器本体一处；另外
  /// 两处判的根不是解压根，与书内 href 无关，各自的根语义不能借道 `EpubExtractRoot`。
  /// 某个文件不再需要豁免就从表里删掉（死条目报红）。
  const Map<String, String> allowed = <String, String>{
    '../packages/fushi_engine/lib/epub/epub_extract_root.dart':
        '唯一的书内 href 越界解析器本体',
    '../packages/fushi_engine/lib/epub/book_content_restore.dart':
        '`bookDirWithinLibrary` 判书目录是否在书库根下，不是书内 href 解析',
    'lib/src/reader/reader_settings.dart':
        '`safeFontPath` 判字体文件是否在允许的字体目录下，不是书内 href 解析',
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

  test('判定函数认得内联、分步与裸调三种手写越界判据（变异自测）', () {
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
    expect(writesContainmentCheck(stepwise), isTrue);
    expect(writesContainmentCheck(inline), isTrue);
    expect(writesContainmentCheck(bare), isTrue);
    expect(writesContainmentCheck(viaResolver), isFalse);
  });

  test('epub / reader / 漫画页图目录除白名单外不出现 isWithin( 越界判据', () {
    final Set<String> allowedKeys = allowed.keys.map(key).toSet();
    final List<String> offenders = <String>[];
    final Set<String> allowedHits = <String>{};
    for (final String root in roots) {
      for (final File f in dartFiles(root)) {
        if (!writesContainmentCheck(f.readAsStringSync())) continue;
        final String rel = key(f.path);
        if (allowedKeys.contains(rel)) {
          allowedHits.add(rel);
        } else {
          offenders.add(rel);
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '书内路径一律经 EpubExtractRoot.resolve 解析成 EpubResolvedPath，'
          '不要在调用点手写越界判据：$offenders',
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

/// [source]（Dart 源码）是否自己写了路径包含判据：注释外出现 `isWithin(`。按能力判，
/// 不看实参是不是 canonicalize、是不是同一条语句。
bool writesContainmentCheck(String source) =>
    RegExp(r'\bisWithin\(').hasMatch(maskComments(source));
