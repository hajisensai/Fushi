import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/detail/book_detail_actions.dart';
import 'package:fushi/src/media/detail/book_detail_data.dart';
import 'package:fushi/src/media/detail/book_detail_source.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/source_library/source_scan_temp.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../../helpers/memory_prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  test('书名拆分：卷号与版本标注挪出书名', () {
    final ({String title, num? volume, List<String> editions}) name =
        splitBookDetailTitle('無職転生 ～異世界行ったら本気だす～ 24【電子限定特典付き】');
    expect(name.title, '無職転生 ～異世界行ったら本気だす～');
    expect(name.volume, 24);
    expect(name.editions, <String>['電子限定特典付き']);

    final ({String title, num? volume, List<String> editions}) plain =
        splitBookDetailTitle('雪国');
    expect(plain.title, '雪国');
    expect(plain.volume, isNull);
    expect(plain.editions, isEmpty);
  });

  test('书名自己带【】：开头的【】是书名，不当版本标签摘掉', () {
    for (final (String raw, num? volume, List<String> editions)
        in const <(String, num?, List<String>)>[
          ('【推しの子】', null, <String>[]),
          ('【推しの子】 1', 1, <String>[]),
          ('【推しの子】 第1巻', 1, <String>[]),
          ('【推しの子】 1【特装版】', 1, <String>['特装版']),
        ]) {
      final ({String title, num? volume, List<String> editions}) name =
          splitBookDetailTitle(raw);
      expect(name.title, '【推しの子】', reason: raw);
      expect(name.volume, volume, reason: raw);
      expect(name.editions, editions, reason: raw);
    }
  });

  group('目录', () {
    final String chapters = jsonEncode(<Object?>[
      for (int i = 0; i < 5; i++) <String, Object?>{'href': 'c$i.xhtml'},
    ]);
    // 第一話跨 c1、c2 两个文件。
    final String toc = jsonEncode(<Object?>[
      <String, Object?>{'title': '第一話', 'href': 'c1.xhtml'},
      <String, Object?>{'title': '第二話', 'href': 'c3.xhtml'},
      <String, Object?>{'title': '第三話', 'href': 'c4.xhtml'},
    ]);
    List<BookTocEntry> entries({int? current, bool completed = false}) =>
        bookTocEntries(
          chaptersJson: chapters,
          tocJson: toc,
          characters: const <int>[10, 100, 200, 300, 400],
          currentSection: current,
          completed: completed,
        );
    List<BookTocState> states(List<BookTocEntry> e) =>
        e.map((BookTocEntry x) => x.state).toList();

    test('一话跨多个文件时字数合计，读到中间仍是「读到这里」', () {
      final List<BookTocEntry> e = entries(current: 2);
      expect(e.map((BookTocEntry x) => x.characters), <int>[300, 300, 400]);
      expect(states(e), <BookTocState>[
        BookTocState.current,
        BookTocState.unread,
        BookTocState.unread,
      ]);
    });

    test('没开始全未读，读完全已读', () {
      expect(states(entries()).toSet(), <BookTocState>{BookTocState.unread});
      expect(states(entries(completed: true)).toSet(), <BookTocState>{
        BookTocState.read,
      });
    });
  });

  group('分卷的目录', () {
    List<BookTocEntry> entries(List<Object?> toc, {int? current}) =>
        bookTocEntries(
          chaptersJson: jsonEncode(<Object?>[
            for (int i = 0; i < 6; i++) <String, Object?>{'href': 'c$i.xhtml'},
          ]),
          tocJson: jsonEncode(toc),
          characters: const <int>[1, 10, 100, 1000, 10000, 100000],
          currentSection: current,
          completed: false,
        );
    Map<String, Object?> item(
      String title,
      String href, [
      List<Object?> children = const <Object?>[],
    ]) => <String, Object?>{
      'title': title,
      'href': href,
      if (children.isNotEmpty) 'children': children,
    };

    test('章挂在卷下：卷的字数含全卷，读到的章与它的卷都是「当前」', () {
      final List<BookTocEntry> e = entries(<Object?>[
        item('序', 'c0.xhtml'),
        item('第一卷', 'c1.xhtml', <Object?>[
          item('第1章', 'c2.xhtml'),
          item('第2章', 'c3.xhtml'),
        ]),
        item('第二卷', 'c4.xhtml', <Object?>[item('第3章', 'c5.xhtml')]),
      ], current: 3);
      expect(
        e.map((BookTocEntry x) => (x.title, x.depth, x.characters, x.state)),
        <Object>[
          ('序', 0, 1, BookTocState.read),
          ('第一卷', 0, 1110, BookTocState.current),
          ('第1章', 1, 100, BookTocState.read),
          ('第2章', 1, 1000, BookTocState.current),
          ('第二卷', 0, 110000, BookTocState.unread),
          ('第3章', 1, 100000, BookTocState.unread),
        ],
      );
    });

    test('卷与第一章同一个文件时两行都留；整章一个文件的小节不出行', () {
      final List<BookTocEntry> e = entries(<Object?>[
        item('第一卷', 'c0.xhtml', <Object?>[
          item('第1章', 'c0.xhtml#a'),
          item('第2章', 'c1.xhtml', <Object?>[
            item('一', 'c1.xhtml#a'),
            item('二', 'c1.xhtml#b'),
          ]),
        ]),
      ]);
      expect(
        e.map((BookTocEntry x) => (x.title, x.depth, x.sectionIndex)),
        <Object>[('第一卷', 0, 0), ('第1章', 1, 0), ('第2章', 1, 1)],
      );
    });

    test('卷名不指向正文：不出行，章提到顶层', () {
      final List<BookTocEntry> e = entries(<Object?>[
        item('第一卷', 'missing.xhtml', <Object?>[item('第1章', 'c0.xhtml')]),
      ]);
      expect(e.single.title, '第1章');
      expect(e.single.depth, 0);
    });
  });

  test('漫画只给读过的页：没读到的页不进数据（防剧透）', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.prefsCore.load();
    final Directory dir = Directory.systemTemp.createTempSync('book_detail_');
    addTearDown(() => dir.deleteSync(recursive: true));
    Directory(p.join(dir.path, 'images')).createSync();
    for (int i = 0; i < 10; i++) {
      File(p.join(dir.path, 'images', 'p$i.jpg')).writeAsBytesSync(<int>[i]);
    }
    File(p.join(dir.path, 'manga.json')).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'pages': <Object?>[
          for (int i = 0; i < 10; i++)
            <String, Object?>{
              'url': 'images/p$i.jpg',
              'width': 10,
              'height': 15,
              'blocks': <Object?>[],
            },
        ],
      }),
    );
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'k',
        title: '漫画 1',
        epubPath: 'manga.json',
        extractDir: rootRegistry.toStored(dir.path),
        chapterCount: 10,
        chaptersJson: '[]',
        importedAt: 1,
        format: const Value<String>('manga'),
        uid: const Value<String>('u'),
      ),
    );
    Future<BookDetailExtras> load() =>
        loadBookDetailExtras(db, bookKey: 'k', title: '漫画 1');
    expect((await load()).readPages, isNull, reason: '没打开过');

    await ReaderProgressStore(db).commit(
      const LocalProgressWrite(
        bookUid: 'u',
        sectionIndex: 3,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.exact(0),
      ),
    );
    final BookDetailExtras extras = await load();
    expect(extras.currentPage, 4);
    expect(
      extras.readPages!.files.map((File f) => p.basename(f.path)),
      <String>['p0.jpg', 'p1.jpg', 'p2.jpg', 'p3.jpg'],
    );
  });

  test('页清单读不出来只缺「读过的页」，其余照常', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.prefsCore.load();
    final Directory dir = Directory.systemTemp.createTempSync('book_detail_');
    addTearDown(() => dir.deleteSync(recursive: true));
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'k',
        title: '漫画 1',
        epubPath: 'manga.json',
        extractDir: rootRegistry.toStored(dir.path),
        chapterCount: 10,
        chaptersJson: '[]',
        importedAt: 1,
        format: const Value<String>('manga'),
        uid: const Value<String>('u'),
      ),
    );
    await ReaderProgressStore(db).commit(
      const LocalProgressWrite(
        bookUid: 'u',
        sectionIndex: 3,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.exact(0),
      ),
    );
    Future<BookDetailExtras> load() =>
        loadBookDetailExtras(db, bookKey: 'k', title: '漫画 1');
    final BookDetailExtras missing = await load();
    expect(missing.readPages, isNull);
    expect(missing.currentPage, 4);

    File(p.join(dir.path, 'manga.json')).writeAsStringSync('{');
    final BookDetailExtras broken = await load();
    expect(broken.readPages, isNull);
    expect(broken.currentPage, 4);
  });

  test('从来源扫进来的书带上来源与它在来源里的位置；手动导入与临时来源没有', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.prefsCore.load();
    Future<int> source(String root, {String? config}) => db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: root,
        mediaKind: SourceLibraryKind.manga.dbValue,
        rootPath: root,
        createdAt: 1,
        configJson: Value<String?>(config),
      ),
    );
    Future<BookLibrarySource?> sourceOf(String key, int? sourceId) async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: key,
          title: key,
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored('/data/$key'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
          format: const Value<String>('manga'),
          uid: Value<String>('uid-$key'),
          sourceId: Value<int?>(sourceId),
        ),
      );
      return (await loadBookDetailExtras(
        db,
        bookKey: key,
        title: key,
      )).librarySource;
    }

    final int shelf = await source('/comics');
    for (final (String rel, String state) in <(String, String)>[
      ('旧位置/第1巻', 'missing'),
      ('三毛猫/第1巻', 'present'),
    ]) {
      await db
          .into(db.sourceEntries)
          .insert(
            SourceEntriesCompanion.insert(
              sourceId: shelf,
              relPath: rel,
              entryRole: 'primary',
              mediaType: SourceLibraryKind.manga.dbValue,
              mediaUid: const Value<String?>('uid-scanned'),
              state: Value<String>(state),
            ),
          );
    }
    final BookLibrarySource? scanned = await sourceOf('scanned', shelf);
    expect(scanned!.source.id, shelf);
    expect(scanned.fact, ('位置', '/comics/三毛猫/第1巻'));

    // 来源成员表里还没有这一卷：给来源根。
    expect((await sourceOf('no-entry', shelf))!.fact.$2, '/comics');
    expect(await sourceOf('manual', null), isNull);
    final int once = await source('/once', config: oneShotSourceConfig(null));
    expect(await sourceOf('one-shot', once), isNull);
  });

  test('只剩配对登记行的书也算有有声书', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.prefsCore.load();
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'n',
        title: '小说',
        epubPath: 'n.epub',
        extractDir: rootRegistry.toStored('/books/n'),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
        uid: const Value<String>('nu'),
      ),
    );
    Future<BookDetailExtras> load() =>
        loadBookDetailExtras(db, bookKey: 'n', title: '小说');
    expect((await load()).hasAudio, isFalse);
    await SrtBookRepository(db).save(
      SrtBook()
        ..uid = 'srtbook_epub_n'
        ..title = '小说'
        ..srtPath = '/src/align.srt'
        ..importedAt = 1
        ..bookKey = 'n',
    );
    expect(await db.getAudiobookByBookKey('n'), isNull);
    expect((await load()).hasAudio, isTrue);
  });

  group('库里的书', () {
    late FushiDatabase db;
    setUp(() async {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.prefsCore.load();
      await useMemoryMediaSourceDb(db: db);
    });

    /// 四章、每章 1000 字的书；[format] 原样落库。
    Future<void> seed(
      String key, {
      String title = '本',
      String format = 'epub',
      int chapters = 4,
    }) => db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: key,
        title: title,
        epubPath: '$key.epub',
        extractDir: rootRegistry.toStored('/tmp/$key'),
        chapterCount: chapters,
        chaptersJson: jsonEncode(<Object?>[
          for (int i = 0; i < chapters; i++)
            <String, Object?>{'href': 'c$i.xhtml', 'characters': 1000},
        ]),
        tocJson: Value<String?>(
          jsonEncode(<Object?>[
            for (int i = 0; i < chapters; i++)
              <String, Object?>{'title': '第$i話', 'href': 'c$i.xhtml'},
          ]),
        ),
        importedAt: 1,
        format: Value<String>(format),
        uid: Value<String>('uid-$key'),
      ),
    );

    Future<void> readTo(String key, int section, {int norm = 0}) =>
        ReaderProgressStore(db).commit(
          LocalProgressWrite(
            bookUid: 'uid-$key',
            sectionIndex: section,
            normCharOffset: norm,
            charAnchor: ReaderCharAnchor.exact(norm ~/ 10),
          ),
        );

    Future<List<BookTocState>> toc(String key) async => <BookTocState>[
      for (final BookTocEntry e in (await loadBookDetailExtras(
        db,
        bookKey: key,
        title: '本',
      )).toc)
        e.state,
    ];

    test('重读到一半：目录跟着保存位置走；停在末尾仍是全读完', () async {
      await seed('k');
      await db.setEpubBookCompleted('k', DateTime(2026, 12, 1));
      await readTo('k', 1, norm: 5000);
      expect(await toc('k'), <BookTocState>[
        BookTocState.read,
        BookTocState.current,
        BookTocState.unread,
        BookTocState.unread,
      ]);
      await readTo('k', 3, norm: 10000);
      expect((await toc('k')).toSet(), <BookTocState>{BookTocState.read});
    });

    test('未知 format 按流式书处理：目录与字数照出，不当成按页的书', () async {
      await seed('k', format: 'mobi');
      final BookDetailExtras extras = await loadBookDetailExtras(
        db,
        bookKey: 'k',
        title: '本',
      );
      expect(extras.pageCount, 0);
      expect(extras.totalCharacters, 4000);
      expect(extras.toc, hasLength(4));
    });

    test('同系列的卷名与卷号认用户改过的书名', () async {
      await seed('a', title: '〇〇 第2巻');
      await seed('b', title: 'scan_final');
      final int id = await db.createMediaCollection('〇〇');
      await db.addToCollection(id, MediaKind.epub, 'uid-a');
      await db.addToCollection(id, MediaKind.epub, 'uid-b');
      await ReaderFushiSource.instance.setOverrideTitleFromMediaItem(
        item: MediaItem(
          mediaIdentifier: ReaderFushiSource.mediaIdentifierFor('b'),
          title: 'scan_final',
          mediaTypeIdentifier: ReaderFushiSource.instance.mediaType.uniqueKey,
          mediaSourceIdentifier: ReaderFushiSource.instance.uniqueKey,
          position: 0,
          duration: 1,
          canDelete: false,
          canEdit: true,
        ),
        title: '〇〇 第3巻',
      );
      final BookSeriesVolume renamed = (await loadBookDetailExtras(
        db,
        bookKey: 'a',
        title: '〇〇 第2巻',
      )).series.singleWhere((BookSeriesVolume v) => v.bookKey == 'b');
      expect(renamed.title, '〇〇 第3巻');
      expect(renamed.volume, 3);
    });
  });

  test('小说与漫画的动作同序同图标，漫画只多「识别文字」「OCR 设置」', () {
    final BookDetailActionHandler h = BookDetailActionHandler(() {});
    List<MediaDetailMenuItem> table(BookDetailKind kind) {
      final bool manga = kind != BookDetailKind.book;
      return buildBookDetailActions(
        kind: kind,
        hasAudio: false,
        scraped: false,
        sourceLabel: null,
        importAudio: h,
        makeAudio: h,
        recognizeText: manga ? h : null,
        ocrSettings: manga ? h : null,
        scrape: h,
        banner: h,
        track: h,
        openSource: h,
        rescanLibrarySource: h,
        showLibrarySource: h,
        manage: h,
      );
    }

    final List<MediaDetailMenuItem> book = table(BookDetailKind.book);
    final List<MediaDetailMenuItem> manga = table(BookDetailKind.mangaVolume);
    expect(book.map((MediaDetailMenuItem i) => i.label).take(2), <String>[
      '导入有声书',
      '制作有声书',
    ]);
    expect(manga.map((MediaDetailMenuItem i) => i.label).take(2), <String>[
      '导入有声漫画',
      '制作有声漫画',
    ]);
    final List<MediaDetailMenuItem> shared = <MediaDetailMenuItem>[
      ...manga.take(2),
      ...manga.skip(4),
    ];
    expect(
      shared.map((MediaDetailMenuItem i) => i.icon),
      book.map((MediaDetailMenuItem i) => i.icon),
    );
    expect(
      shared.skip(2).take(4).map((MediaDetailMenuItem i) => i.label),
      book.skip(2).take(4).map((MediaDetailMenuItem i) => i.label),
    );
  });
}
