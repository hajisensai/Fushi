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
/// 服务只收它。本守卫禁止 epub / reader 目录再手写 `p.isWithin(p.canonicalize(...))`。
void main() {
  /// 受守卫的源码根（相对 fushi/）。
  const List<String> roots = <String>[
    '../packages/fushi_engine/lib/epub',
    'lib/src/epub',
    'lib/src/reader',
    'lib/src/pages/implementations/reader_fushi',
    'lib/src/pages/implementations/reader_fushi_page.dart',
    'lib/src/pages/implementations/illustrations_viewer_page.dart',
  ];

  /// 允许出现的文件与理由。
  const Map<String, String> allowed = <String, String>{
    '../packages/fushi_engine/lib/epub/epub_extract_root.dart': '唯一的越界解析器本体',
    '../packages/fushi_engine/lib/epub/book_content_restore.dart':
        '`bookDirWithinLibrary` 判书目录是否在书库根下，不是书内 href 解析',
  };

  // 同一条语句里 isWithin 的实参带 canonicalize（含先把根 canonicalize 存进字段 /
  // 变量、只对被测路径现场 canonicalize 的写法）。
  final RegExp handWritten = RegExp(r'isWithin\([^;]*canonicalize\(');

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

  String key(File f) => p.posix.joinAll(p.split(p.normalize(f.path)));

  test('epub / reader 目录不手写 isWithin(canonicalize(...)) 越界判据', () {
    final List<String> offenders = <String>[];
    final Set<String> allowedHits = <String>{};
    for (final String root in roots) {
      for (final File f in dartFiles(root)) {
        final String src = maskComments(f.readAsStringSync());
        if (!handWritten.hasMatch(src)) continue;
        final String rel = key(f);
        final String? allow = allowed.keys
            .map((String a) => p.posix.joinAll(p.split(p.normalize(a))))
            .where((String a) => a == rel)
            .firstOrNull;
        if (allow != null) {
          allowedHits.add(allow);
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
    expect(
      allowedHits,
      allowed.keys
          .map((String a) => p.posix.joinAll(p.split(p.normalize(a))))
          .toSet(),
    );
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
