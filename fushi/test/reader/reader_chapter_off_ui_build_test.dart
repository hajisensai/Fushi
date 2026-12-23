import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_chapter_text_maps.dart';
import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:path/path.dart' as p;

/// 章节净化 / 坐标映射表的后台 isolate 入口：成品与同步入口逐字节相同，映射表同章同
/// 版本只建一次、换了正文就重建。
void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('reader_off_ui_'));
  tearDown(() => dir.deleteSync(recursive: true));

  File write(String name, String body) => File(p.join(dir.path, name))
    ..writeAsStringSync('<html><head></head><body><p>$body</p></body></html>');

  EpubChapter chapterOf(File file) => EpubChapter.lazy(
    id: 'c',
    href: 'c.xhtml',
    mediaType: 'application/xhtml+xml',
    filePath: file.path,
  );

  test('buildChapterFileOffUi 与同步链逐字节相同，占位页标记随之回报', () async {
    final File file = write('a.xhtml', '本文<ruby>漢字<rt>かんじ</rt></ruby>。');
    final SanitizedChapterHtml here = ReaderResourceSanitizer.buildChapterHtml(
      file.readAsBytesSync(),
      mergedImagesHtml: '<img src="x.png"/>',
      headStart: '<style>a{}</style>',
      headEnd: '<style>b{}</style>',
      contentLanguage: 'ja',
    );
    final BuiltChapterHtml off =
        await ReaderResourceSanitizer.buildChapterFileOffUi(
          file.path,
          mergedImagesHtml: '<img src="x.png"/>',
          headStart: '<style>a{}</style>',
          headEnd: '<style>b{}</style>',
          contentLanguage: 'ja',
          pendingMarker: 'data-nope',
        );
    expect(off.chapter.bytes, here.bytes);
    expect(off.chapter.textMap!.matchableText, here.textMap!.matchableText);
    expect(off.chapter.textMap!.studyUnitCount, here.textMap!.studyUnitCount);
    expect(off.pending, isFalse);
    final BuiltChapterHtml marked =
        await ReaderResourceSanitizer.buildChapterFileOffUi(
          file.path,
          mergedImagesHtml: '',
          headStart: '',
          headEnd: '',
          contentLanguage: null,
          pendingMarker: '本文',
        );
    expect(marked.pending, isTrue);
  });

  test('sanitizeCssFileOffUi 与同步链相同', () async {
    final File css = File(p.join(dir.path, 's.css'))
      ..writeAsStringSync('p{\n-epub-writing-mode: vertical-rl;\ncolor:red}');
    expect(
      await ReaderResourceSanitizer.sanitizeCssFileOffUi(css.path),
      ReaderResourceSanitizer.sanitizeCssBytes(css.readAsBytesSync()),
    );
  });

  group('ReaderChapterTextMaps', () {
    test('预热同章同版本只起一次；备好之后同步取的就是它', () async {
      final EpubChapter chapter = chapterOf(write('a.xhtml', '一二三'));
      int builds = 0;
      final ReaderChapterTextMaps maps = ReaderChapterTextMaps(
        buildInBackground: (EpubChapter c) {
          builds++;
          return ReaderResourceSanitizer.chapterTextMapOffUi(c);
        },
      );
      await Future.wait(<Future<void>>[maps.warm(chapter), maps.warm(chapter)]);
      await maps.warm(chapter);
      expect(builds, 1);
      // 盘上文件没了还取得到 = 没有当场重建。
      File(chapter.filePath!).deleteSync();
      expect(maps.of(chapter)!.matchableText, '一二三');
    });

    test('没预热 / 正在预热时同步取：当场建，不缺席', () {
      final EpubChapter chapter = chapterOf(write('a.xhtml', '一二三'));
      final ReaderChapterTextMaps maps = ReaderChapterTextMaps(
        buildInBackground: (EpubChapter _) =>
            Completer<ChapterTextMap?>().future,
      );
      unawaited(maps.warm(chapter));
      expect(maps.of(chapter)!.matchableText, '一二三');
    });

    test('正文换了：旧表与在飞的旧结果都作废', () async {
      final EpubChapter chapter = chapterOf(write('a.xhtml', '旧'));
      final Completer<ChapterTextMap?> stale = Completer<ChapterTextMap?>();
      int builds = 0;
      final ReaderChapterTextMaps maps = ReaderChapterTextMaps(
        buildInBackground: (EpubChapter c) => builds++ == 0
            ? stale.future
            : ReaderResourceSanitizer.chapterTextMapOffUi(c),
      );
      final ChapterTextMap? oldMap = maps.of(chapterOf(write('b.xhtml', '旧')));
      final Future<void> first = maps.warm(chapter);
      write('a.xhtml', '新しい');
      chapter.discardCachedHtml();
      final Future<void> second = maps.warm(chapter);
      expect(builds, 2, reason: '新版本不搭旧任务的车');
      stale.complete(oldMap);
      await first;
      await second;
      expect(maps.of(chapter)!.matchableText, '新しい');
      write('a.xhtml', '三');
      chapter.discardCachedHtml();
      expect(maps.of(chapter)!.matchableText, '三');
    });
  });
}
