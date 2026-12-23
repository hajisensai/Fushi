import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 导入 / 书架加载路径的「全列全表读」与 N+1 守卫（性能三轮优化第一轮）。
///
/// 根因：`epub_books` 的 `chaptersJson` / `tocJson` 是每本几十到几百 KB 的大列，
/// 而 `getAllEpubBooks()` 把整库全列拉出来。只要 title / uid / importedAt 的调用方
/// （三个导入器的重复检查、书架映射、统计事实面、远端去重、来源库扫描）此前全走它，
/// 每导入一本书就把整个库的章节 JSON 从 SQLite 读一遍再丢掉。这些调用方必须走瘦
/// 投影 `getEpubBookMetas()`；`watchEpubBookKeys` 只投影 key 列。
///
/// 书架列书曾对每本各查一次阅读位置（`findByBookUid`，Drift 单连接串行，
/// `Future.wait` 重叠不了 SQL），现在一次 `findAllByBookUid()` 取完；有声书健康度
/// 就在已读出的 `audiobooks` 行上（v183 `i2/state` 起偏好里不再有健康度覆盖），
/// 不另查。源码级守卫是这些私有方法的最强可落地层。
void main() {
  String read(String rel) => File(rel).readAsStringSync();

  group('metadata-only callers do not pull chaptersJson', () {
    const List<String> thinCallers = <String>[
      '../packages/fushi_engine/lib/epub/epub_importer.dart',
      '../packages/fushi_engine/lib/pdf/pdf_importer.dart',
      '../packages/fushi_engine/lib/media/manga/manga_importer.dart',
      '../packages/fushi_engine/lib/epub/book_content_restore.dart',
      '../packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart',
      '../packages/fushi_engine/lib/stats/stat_resident.part.dart',
      'lib/src/pages/implementations/reader_fushi_history_page.dart',
      'lib/src/pages/implementations/reader_history/books.part.dart',
      'lib/src/pages/implementations/reader_history/remote.part.dart',
      'lib/src/media/collections/collection_one_key_sort.dart',
      '../packages/fushi_engine/lib/media/tracking/media_tracking_repository.dart',
      'lib/src/pages/implementations/collections_page.dart',
      'lib/src/media/manga/online/mokuro_moe_catalog_view.dart',
    ];
    // 已不再读整张书表的调用方：只禁全行读，不要求出现瘦投影。来源库扫描自
    // 613d85abc6 起按「标题 + 来源路径」认身份、去重不再枚举书库，强求它出现
    // getEpubBookMetas() 等于逼它为了过守卫把整表读回来。
    const Set<String> noLibraryEnumeration = <String>{
      '../packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart',
    };
    // 判重 / 目录归属的书库快照交给共用编排去取的调用方 → 必须出现的委托调用。
    // 漫画导入自 BUG-4840 起走 EpubImporter.placeUnderResolvedTitle（锁外定书名、
    // 锁内重取快照），快照由 epub_importer.dart 取，那一侧仍受本组的瘦投影约束。
    const Map<String, String> delegatesLibrarySnapshot = <String, String>{
      '../packages/fushi_engine/lib/media/manga/manga_importer.dart':
          'EpubImporter.placeUnderResolvedTitle(',
      // PDF 的跳过预检与落位判重自 UXtYShn4Yj 起都交给共用实现（预检在
      // book_content_restore.dart，那一侧同样在本组受瘦投影约束）。
      '../packages/fushi_engine/lib/pdf/pdf_importer.dart':
          'EpubImporter.placeUnderResolvedTitle(',
    };
    for (final String rel in thinCallers) {
      test(rel, () {
        final String src = read(rel);
        expect(
          src.contains('getAllEpubBooks()'),
          isFalse,
          reason: '$rel 只要元数据列，必须走 getEpubBookMetas()',
        );
        final String? delegate = delegatesLibrarySnapshot[rel];
        if (delegate != null) {
          expect(
            src.contains(delegate),
            isTrue,
            reason: '$rel 的书库快照应经 $delegate 取（瘦投影在那一侧）',
          );
        } else if (!noLibraryEnumeration.contains(rel)) {
          // 带过滤参数的瘦投影同样合格（统计事实面按书读时只取同名判定那几行，m5）。
          expect(src.contains('getEpubBookMetas('), isTrue);
        }
      });
    }

    test('reader_fushi_source: the shelf reads the shelf projection', () {
      final String src = read('lib/src/media/sources/reader_fushi_source.dart');
      // novel-9：书架只要每章字数，SQLite 侧 json_each 抽好（getEpubBookShelfRows），
      // 不再整表读 chaptersJson / tocJson 再在 UI isolate 上逐本 jsonDecode。
      expect(
        src.contains('getAllEpubBooks()'),
        isFalse,
        reason: '书架与单本重建都走 getEpubBookShelfRows',
      );
      expect(src.contains('getEpubBookShelfRows('), isTrue);
      expect(src.contains('getEpubBookMetas()'), isTrue);
    });

    test('book_series_grouper reads the series projection', () {
      final String src = read(
        '../packages/fushi_engine/lib/media/collections/book_series_grouper.dart',
      );
      expect(src.contains('getAllEpubBooks()'), isFalse);
      expect(src.contains('getEpubBookSeriesFacts()'), isTrue);
    });
  });

  group('watchEpubBookKeys projects only the key column', () {
    test('no full-row select behind the key stream', () {
      final String src = read(
        '../packages/fushi_core/lib/src/database/database_content_misc.part.dart',
      );
      final int start = src.indexOf('Stream<List<String>> watchEpubBookKeys()');
      expect(start, greaterThan(0));
      // 折叠空白（并掩注释）后匹配：dart format 可能把 `selectOnly(epubBooks)`
      // 拆成多行并补尾逗号，守卫钉语义而不是排版。
      final String body = compactCode(
        src.substring(start, src.indexOf(';', start)),
      );
      expect(
        RegExp(r'selectOnly\(epubBooks,?\)').hasMatch(body),
        isTrue,
        reason: '流在每次写入时重跑，全列 select 会把整库大列读一遍只为取 key',
      );
      expect(RegExp(r'\bselect\(epubBooks,?\)').hasMatch(body), isFalse);
    });
  });

  group('shelf load has no per-book query', () {
    test('reader positions are read once for the whole shelf', () {
      final String src = read('lib/src/media/sources/reader_fushi_source.dart');
      expect(src.contains('findAllByBookUid()'), isTrue);
      final int start = src.indexOf('Future<MediaItem> _bookToMediaItem(');
      expect(start, greaterThan(0));
      final String body = src.substring(start, src.indexOf('\n  }\n', start));
      expect(
        body.contains('findByBookUid('),
        isFalse,
        reason: '_bookToMediaItem 不得再按本查位置（N+1）',
      );
    });

    test('audiobook health comes from the already-loaded rows', () {
      final String src = read(
        'lib/src/pages/implementations/reader_fushi_history_page.dart',
      );
      final int start = src.indexOf('_loadAllAudiobookInfo()');
      expect(start, greaterThan(0));
      final String body = src.substring(start, src.indexOf('\n  }\n', start));
      expect(
        body.contains('AudiobookHealth.fromAudiobook(entry.value)'),
        isTrue,
      );
      expect(
        RegExp(r'\bawait\b').allMatches(body).length,
        1,
        reason: '只有 buildBookKeyMap 一次查询；循环里再 await 就是 N+1',
      );
    });

    test('local source listing does not stat every file', () {
      final String src = read(
        '../packages/fushi_engine/lib/media/library_scan/source_file_system.dart',
      );
      final int start = src.indexOf('class LocalSourceFileSystem');
      final int end = src.indexOf('listSiblingNames', start);
      final String body = src.substring(start, end);
      expect(
        body.contains('.length()'),
        isFalse,
        reason: 'sizeBytes 无消费方；递归枚举时每文件一次 length() 是纯浪费',
      );
    });
  });
}
