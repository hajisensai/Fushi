// tests-for-changes: packages/fushi_engine/lib/media/manga/manga_volume_update.dart
// tests-for-changes: packages/fushi_engine/lib/ocr/manga_ocr_page_cache_store.dart
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/media/manga/manga_volume_update.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_cache_store.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_snapshot.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// BUG-6329：漫画卷就地更新时，正在跑的整卷 OCR 与已落盘的旧识别结果都不能落到
/// 「文件名相同、图已经换过」的页上。
void main() {
  late Directory tmp;
  late String book;
  late String staged;
  final DateTime sameTime = DateTime(2026, 1, 2, 3, 4, 6);

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('manga_snapshot_');
    book = p.join(tmp.path, 'book');
    staged = p.join(tmp.path, 'staged');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  MokuroPayload payloadOf(Map<String, String> texts, {MangaOcrMetadata? ocr}) =>
      MokuroPayload(
        ocr: ocr,
        images: <MokuroImage>[
          for (final MapEntry<String, String> page in texts.entries)
            MokuroImage(
              url: 'images/${page.key}',
              size: const MokuroSize(100, 150),
              blocks: <MokuroBlock>[
                if (page.value.isNotEmpty)
                  MokuroBlock(
                    rectangle: const MokuroRect.fromLTRB(1, 1, 5, 9),
                    isVertical: true,
                    fontSize: 4,
                    zIndex: 0,
                    lines: <String>[page.value],
                  ),
              ],
            ),
        ],
      );

  /// 一卷：页图内容 + 空文字层；所有页图同一个修改时间（整包解压的典型样子）。
  void writeVolume(String root, Map<String, String> pages) {
    for (final MapEntry<String, String> page in pages.entries) {
      File(p.join(root, 'images', page.key))
        ..createSync(recursive: true)
        ..writeAsStringSync(page.value)
        ..setLastModifiedSync(sameTime);
    }
    File(p.join(root, 'manga.json')).writeAsStringSync(
      jsonEncode(
        mangaPayloadToJson(
          payloadOf(<String, String>{
            for (final String name in pages.keys) name: '',
          }),
        ),
      ),
    );
  }

  Future<void> replaceInPlace() async {
    await carryMangaVolumeState(oldDir: book, stagedDir: staged);
    Directory(book).deleteSync(recursive: true);
    Directory(staged).renameSync(book);
  }

  MokuroPayload volume() =>
      parseMangaJson(File(p.join(book, 'manga.json')).readAsStringSync());

  List<String> textsOf(MokuroPayload payload) => <String>[
    for (final MokuroImage page in payload.images)
      page.blocks.map((MokuroBlock b) => b.lines.join()).join(),
  ];

  MangaOcrFilePageCache cacheOf(String root) => MangaOcrFilePageCache(
    cacheDir: mangaOcrPageCacheDirectory(root, 'sig'),
    pages: enumerateMangaPages(Directory(root)),
  );

  OcrPageResult recognized(String text) => OcrPageResult(
    pageIndex: 0,
    imageWidth: 100,
    imageHeight: 150,
    blocks: <OcrBlock>[
      OcrBlock(
        box: const OcrRect(left: 0, top: 0, right: 10, bottom: 10),
        vertical: true,
        lines: <String>[text],
      ),
    ],
  );

  final MangaOcrMetadata signed = MangaOcrMetadata(
    engine: 'local_onnx',
    engineSignature: 'sig',
    schemaVersion: 1,
    completedAt: DateTime.utc(2026),
  );

  // 三张图等长、同一修改时间：只看文件属性分不出来，靠就地更新逐字节比过之后拉开。
  test('识别期间插页顺次改名（图等大、同一修改时间）：只并入没换过的页，整卷不署名', () async {
    writeVolume(book, <String, String>{'1.jpg': 'AAA', '2.jpg': 'BBB'});
    writeVolume(staged, <String, String>{
      '1.jpg': 'AAA',
      '2.jpg': 'NEW',
      '3.jpg': 'BBB',
    });
    final MangaPageSnapshot sources = await MangaPageSnapshot.take(book);
    await replaceInPlace();

    final MangaOcrVolumeMerge merge = await mergeMangaOcrResult(
      volume: volume(),
      result: payloadOf(<String, String>{
        '1.jpg': '字A',
        '2.jpg': '字B',
      }, ocr: signed),
      sources: sources,
    );
    expect(textsOf(merge.payload), <String>['字A', '', '']);
    expect((merge.matched, merge.stale, merge.volumeChanged), (1, 1, true));
    expect(merge.payload.ocr, isNull, reason: '页表里还有没识别的页');
  });

  test('识别期间没人动过页图：整卷并入并署名', () async {
    writeVolume(book, <String, String>{'1.jpg': 'AAA', '2.jpg': 'BBB'});
    final MangaPageSnapshot sources = await MangaPageSnapshot.take(book);
    final MangaOcrVolumeMerge merge = await mergeMangaOcrResult(
      volume: volume(),
      result: payloadOf(<String, String>{
        '1.jpg': '字A',
        '2.jpg': '字B',
      }, ocr: signed),
      sources: sources,
    );
    expect(textsOf(merge.payload), <String>['字A', '字B']);
    expect(merge.volumeChanged, isFalse);
    expect(merge.payload.ocr?.engineSignature, 'sig');
  });

  test('已落盘的逐页缓存随就地更新带过去：没换的页继续命中，等大同时刻的新图不命中', () async {
    writeVolume(book, <String, String>{'1.jpg': 'AAA', '2.jpg': 'BBB'});
    final MangaOcrFilePageCache before = cacheOf(book);
    await before.fill(0, () async => recognized('字A'));
    await before.fill(1, () async => recognized('字B'));
    writeVolume(staged, <String, String>{
      '1.jpg': 'AAA',
      '2.jpg': 'NEW',
      '3.jpg': 'BBB',
    });
    await replaceInPlace();

    final MangaOcrFilePageCache after = cacheOf(book);
    expect((await after.read(0))?.blocks.single.text, '字A');
    expect(await after.read(1), isNull, reason: '2.jpg 现在是另一张图');
  });

  test('一页识别到一半页图被换掉：旧图的结果不成为新图的缓存', () async {
    writeVolume(book, <String, String>{'1.jpg': 'AAA'});
    final MangaOcrFilePageCache cache = cacheOf(book);
    await cache.fill(0, () async {
      File(p.join(book, 'images', '1.jpg')).writeAsStringSync('another image');
      return recognized('字A');
    });
    expect(await cache.read(0), isNull);
  });
}
