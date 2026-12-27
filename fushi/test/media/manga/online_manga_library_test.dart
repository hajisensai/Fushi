import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_navigation_guard.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/manga/interconnect/interconnect_manga_source.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:path/path.dart' as p;
import 'package:transparent_image/transparent_image.dart';
import 'package:fushi/src/media/manga/mihon/mihon_library_adapter.dart';

/// 身份串的分隔符是 NUL。测试里也用 `String.fromCharCode(0)` 而不是源码字面量：
/// 裸 NUL 会让 git 把 .dart 判成 binary，diff/merge 会静默丢改动。
final String _nul = String.fromCharCode(0);

void main() {
  // 封面经收口落盘后要驱逐 PaintingBinding.imageCache：没有 binding 会在写完之后抛，
  // 被 add 的 on Object 吞掉，表现为「文件在、coverPath 却是 null」的假红。
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late FushiDatabase database;
  late OnlineMangaLibraryService service;

  OnlineMangaLibraryEntry entryFor({
    List<OnlineMangaChapter> chapters = const <OnlineMangaChapter>[],
    int? currentChapterIndex,
  }) => OnlineMangaLibraryEntry(
    runtime: OnlineMangaRuntimeKind.mihon,
    extensionPackage: 'org.example.fixture',
    sourceId: '9223372036854775807',
    series: const OnlineMangaSeries(
      key: '/series/fixture',
      title: 'Fixture series',
      author: 'Fixture author',
      coverUrl: 'https://example.test/cover',
      raw: <String, Object?>{'url': '/series/fixture'},
    ),
    chapters: chapters,
    currentChapterIndex: currentChapterIndex,
  );

  const List<OnlineMangaChapter> chapters = <OnlineMangaChapter>[
    OnlineMangaChapter(
      key: '/chapter/2',
      name: 'Chapter 2',
      number: 2,
      uploadedAt: 2,
      raw: <String, Object?>{'url': '/chapter/2'},
    ),
    OnlineMangaChapter(
      key: '/chapter/1',
      name: 'Chapter 1',
      number: 1,
      uploadedAt: 1,
      raw: <String, Object?>{'url': '/chapter/1'},
    ),
  ];

  late _FixtureAdapter adapter;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fushi-online-manga-');
    // 2026-09-12 起在线条目直接落 `<fushi_books>/<bookKey>`；测试里把书根钉到临时目录。
    EpubStorage.debugBaseDirectoryOverride = root.path;
    database = FushiDatabase.forTesting(NativeDatabase.memory());
    adapter = _FixtureAdapter();
    service = OnlineMangaLibraryService(
      database: database,
      rootDirectory: root,
      adapter: adapter,
    );
  });

  tearDown(() async {
    EpubStorage.debugBaseDirectoryOverride = null;
    await database.close();
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('入库写出漫画身份、封面与描述符，重复入库不建第二行', () async {
    final EpubBookRow row = await service.add(entryFor(chapters: chapters));

    expect(row.bookKey, startsWith('mihon-'));
    expect(row.format, 'manga');
    expect(row.coverPath, 'cover.png');
    expect(
      File(
        p.join(rootRegistry.localPathOrEmpty(row.extractDir), 'cover.png'),
      ).existsSync(),
      isTrue,
      reason: '封面必须落盘，否则作品页首屏就得依赖网络',
    );

    final OnlineMangaLibraryEntry parsed = OnlineMangaLibraryEntry.tryParse(
      row.sourceMetadata,
    )!;
    expect(parsed.runtime, OnlineMangaRuntimeKind.mihon);
    expect(parsed.sourceId, '9223372036854775807');
    expect(parsed.chapters, hasLength(2));
    expect(
      OnlineMangaLibraryService.initialChapterIndex(parsed),
      1,
      reason: '源按新→旧返回，新读者从列表末尾（最旧那话）开始',
    );

    final EpubBookRow again = await service.add(entryFor(chapters: chapters));
    expect(again.bookKey, row.bookKey);
    expect(await database.getAllEpubBooks(), hasLength(1));
  });

  test('BUG-2496：源返回 HTML 错误页当封面 → 不落盘、coverPath 为空、入库照常', () async {
    adapter.coverBytes = utf8.encode('<html><body>403 Forbidden</body></html>');

    final EpubBookRow row = await service.add(entryFor(chapters: chapters));

    expect(row.coverPath, isNull);
    final List<String> coverFiles =
        Directory(rootRegistry.localPathOrEmpty(row.extractDir))
            .listSync()
            .map((FileSystemEntity e) => p.basename(e.path))
            .where((String name) => name.startsWith('cover'))
            .toList();
    expect(
      coverFiles,
      isEmpty,
      reason:
          'HTML 不得再以 cover.jpg 落盘——渲染层只判 existsSync，'
          '坏文件每次重建都报 Invalid image data',
    );
    expect(row.format, 'manga', reason: '封面坏了不能挡住「追这部作品」');
  });

  test('BUG-2496：截断 PNG（只有魔数）同样不落盘', () async {
    adapter.coverBytes = kTransparentImage.sublist(0, 8);

    final EpubBookRow row = await service.add(entryFor(chapters: chapters));

    expect(row.coverPath, isNull);
    expect(
      File(
        p.join(rootRegistry.localPathOrEmpty(row.extractDir), 'cover.png'),
      ).existsSync(),
      isFalse,
    );
  });

  test('互联在线漫画加入书架用实际 UID 收养主合集且重复加入幂等', () async {
    final OnlineMangaLibraryEntry entry = InterconnectMangaCatalog.entryFor(
      const RemoteBookInfo(
        title: 'Remote manga',
        bookKey: 'host-manga-key',
        hasContent: false,
        hasMangaChapters: true,
        format: 'manga',
        collection: RemoteCollectionMembership(
          collectionName: 'Remote series',
          collectionType: 'collection',
          sortIndex: 7,
        ),
      ),
    );
    final EpubBookRow row = await service.add(entry);
    expect(row.bookKey, isNot('host-manga-key'));
    final List<MediaCollectionRow> collections = await database
        .getAllMediaCollections();
    expect(collections, hasLength(1));
    final List<MediaCollectionItemRow> members = await database
        .getCollectionItems(collections.single.id);
    expect(members.single.entryKey, row.uid);
    expect(members.single.sortIndex, 7);
    await service.add(entry);
    expect(
      await database.getCollectionItems(collections.single.id),
      hasLength(1),
    );
  });

  test('BUG-3443：重新收下经互联来的漫画撤销此前写的对端键删除墓碑，'
      '不碰无关墓碑', () async {
    final OnlineMangaLibraryEntry entry = InterconnectMangaCatalog.entryFor(
      const RemoteBookInfo(
        title: 'Remote manga',
        bookKey: 'host-manga-key',
        hasContent: false,
        hasMangaChapters: true,
        format: 'manga',
      ),
    );
    // 上一次「从所有设备删除」写的是对端键（本机 interconnect- 键对端认不出），
    // 还没推出去就又收下了：留着它，下一轮会把 host 上的书删掉。
    await database.writeSyncDeletionTombstone(
      SyncTombstoneKind.book.dbValue,
      'host-manga-key',
      100,
    );
    await database.writeSyncDeletionTombstone(
      SyncTombstoneKind.book.dbValue,
      'unrelated',
      100,
    );

    await service.add(entry);

    expect(
      <String>{
        for (final SyncDeletionTombstoneRow r
            in await database.getSyncDeletionTombstonesOfType(
              SyncTombstoneKind.book.dbValue,
            ))
          r.itemKey,
      },
      <String>{'unrelated'},
    );
  });

  test('刷出空章节列表不得覆盖书架：抛失败、库里旧描述符原样保留', () async {
    final EpubBookRow row = await service.add(entryFor(chapters: chapters));
    final OnlineMangaLibraryEntry stored = OnlineMangaLibraryEntry.tryParse(
      row.sourceMetadata,
    )!;
    expect(stored.chapters, hasLength(2));

    // Mihon 的 chapterListParse 撞 Cloudflare 拦截页时**返回空列表而不抛**。
    await expectLater(
      service.refresh(
        bookKey: row.bookKey,
        existing: stored,
        series: stored.series,
        chapters: const <OnlineMangaChapter>[],
      ),
      throwsA(isA<OnlineMangaUnavailable>()),
    );

    final EpubBookRow? after = await database.getEpubBook(row.bookKey);
    final OnlineMangaLibraryEntry kept = OnlineMangaLibraryEntry.tryParse(
      after!.sourceMetadata,
    )!;
    expect(kept.chapters, hasLength(2), reason: '一次没抛异常的失败刷新不得把书架里的章节清空');
    expect(after.chapterCount, 2);
  });

  test('刷新本来就空的条目仍照常落库（守卫只挡「有变没有」）', () async {
    final EpubBookRow row = await service.add(entryFor());
    final OnlineMangaLibraryEntry stored = OnlineMangaLibraryEntry.tryParse(
      row.sourceMetadata,
    )!;
    expect(stored.chapters, isEmpty);

    final OnlineMangaLibraryEntry? updated = await service.refresh(
      bookKey: row.bookKey,
      existing: stored,
      series: stored.series,
      chapters: chapters,
    );
    expect(updated?.chapters, hasLength(2));
  });

  test('bookKey 与 v88 的推导逐字节一致（存量书架条目不能变孤儿）', () async {
    // v88 的公式（fushi/lib/src/media/manga/mihon/mihon_library.dart 原文）：
    //   sha256(packageName NUL sourceId NUL manga.url)[0:32]，前缀 'mihon-'
    // 这里独立重算一遍，而不是调被测代码——两侧同源取值的比较恒真。
    final String identity = <String>[
      'org.example.fixture',
      '9223372036854775807',
      '/series/fixture',
    ].join(_nul);
    final String expected =
        'mihon-${sha256.convert(utf8.encode(identity)).toString().substring(0, 32)}';

    expect(
      OnlineMangaLibraryService.bookKeyOf(entryFor()),
      expected,
      reason:
          'bookKey 既是 epub_books 主键也是磁盘目录名；改一个字符就等于把'
          '所有已入库的在线漫画变成找不到的孤儿',
    );
  });

  test('v1 描述符（hibiki-mihon）仍能解析——存量条目零改动继续可用', () {
    final String legacy = jsonEncode(<String, Object?>{
      'type': 'hibiki-mihon',
      'version': 1,
      'extensionPackage': 'org.example.fixture',
      'sourceId': '9223372036854775807',
      'manga': <String, Object?>{
        'url': '/series/fixture',
        'title': 'Fixture series',
        'author': 'Fixture author',
        'thumbnail_url': 'https://example.test/cover',
      },
      'chapters': <Map<String, Object?>>[
        <String, Object?>{
          'url': '/chapter/2',
          'name': 'Chapter 2',
          'chapter_number': 2,
          'date_upload': 2,
        },
        <String, Object?>{
          'url': '/chapter/1',
          'name': 'Chapter 1',
          'chapter_number': 1,
          'date_upload': 1,
        },
      ],
      'currentChapterIndex': 1,
    });

    final OnlineMangaLibraryEntry parsed = OnlineMangaLibraryEntry.tryParse(
      legacy,
    )!;
    expect(parsed.runtime, OnlineMangaRuntimeKind.mihon);
    expect(parsed.series.key, '/series/fixture');
    expect(parsed.series.coverUrl, 'https://example.test/cover');
    expect(parsed.chapters.map((OnlineMangaChapter c) => c.key), <String>[
      '/chapter/2',
      '/chapter/1',
    ]);
    expect(parsed.currentChapter?.name, 'Chapter 1');
    expect(
      parsed.chapters.first.raw['url'],
      '/chapter/2',
      reason: 'raw 必须原样保留，否则回灌 getPages 时拿不到源认识的 payload',
    );
  });

  test('无 key 的章节被丢弃，不会挤进同一个空 chapterKey 主键', () {
    final String payload = jsonEncode(<String, Object?>{
      'type': 'hibiki-online-manga',
      'version': 2,
      'runtime': 'mihon',
      'extensionPackage': 'org.example.fixture',
      'sourceId': '1',
      'series': <String, Object?>{
        'key': '/s',
        'title': 'S',
        'raw': <String, Object?>{},
      },
      'chapters': <Map<String, Object?>>[
        <String, Object?>{
          'key': '',
          'name': 'broken',
          'raw': <String, Object?>{},
        },
        <String, Object?>{
          'key': '/c/1',
          'name': 'ok',
          'raw': <String, Object?>{},
        },
      ],
    });
    final OnlineMangaLibraryEntry parsed = OnlineMangaLibraryEntry.tryParse(
      payload,
    )!;
    expect(parsed.chapters, hasLength(1));
    expect(parsed.chapters.single.key, '/c/1');
  });

  // BUG-5729：来源回看结束时 `_continueSourceReading` fire-and-forget 地选章；章已被源刷新移出章表时
  // selectChapter 抛 OnlineMangaChapterNotListed，以前没人接，成了未处理异步错误、用户什么也看不到。
  // 现在走导航边界：不冒未处理错误、给出提示。
  testWidgets('选的章已不在章表上：导航边界接住、提示「章节已不在列表」，不冒未处理异步错误', (
    WidgetTester tester,
  ) async {
    final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
    FushiToast.navigatorKey = navigator;
    addTearDown(FushiToast.debugReset);
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: const SizedBox()),
    );
    await tester.runAsync(() async {
      final EpubBookRow row = await service.add(entryFor(chapters: chapters));
      final OnlineMangaLibraryEntry parsed = OnlineMangaLibraryEntry.tryParse(
        row.sourceMetadata,
      )!;
      // 和页面一样 fire-and-forget；边界漏接的话这里就是区外的未处理异步错误，测试红。
      final Future<void> navigation = guardMangaChapterNavigation(
        'continueSourceReading',
        () => service.selectChapter(
          bookKey: row.bookKey,
          entry: parsed,
          chapterKey: '/chapter/removed-by-refresh',
        ),
        mounted: () => true,
      );
      unawaited(navigation);
      await navigation;
    });
    await tester.pump();
    expect(find.text(t.manga_reader_chapter_not_listed), findsOneWidget);
    FushiToast.debugReset();
    await tester.pumpAndSettle();
  });

  test('导航边界只接运行期失败：编程错误（Error）照常上抛', () async {
    await expectLater(
      guardMangaChapterNavigation(
        'x',
        () async => throw StateError('bug'),
        mounted: () => false,
      ),
      throwsStateError,
    );
  });

  test('选章不动章状态（换章不丢上一章进度）', () async {
    final EpubBookRow row = await service.add(entryFor(chapters: chapters));
    final OnlineMangaLibraryEntry parsed = OnlineMangaLibraryEntry.tryParse(
      row.sourceMetadata,
    )!;
    await database.saveMangaChapterState(
      bookUid: row.uid,
      chapterKey: parsed.chapters[1].key,
      lastPage: 7,
    );
    final OnlineMangaLibraryEntry selected = await service.selectChapter(
      bookKey: row.bookKey,
      entry: parsed,
      chapterKey: parsed.chapters[0].key,
    );
    expect(selected.currentChapter?.name, 'Chapter 2');

    final MangaChapterStateRow? previous = await database.getMangaChapterState(
      bookUid: row.uid,
      chapterKey: parsed.chapters[1].key,
    );
    expect(
      previous?.lastPage,
      7,
      reason:
          'v88 前 selectChapter 会把这一行清零，于是换章即永久丢掉上一章'
          '的位置；每章进度归 manga_chapter_states 之后，选章不该再破坏它',
    );
  });

  test('刷新按 chapterKey 重定位当前章，而不是沿用下标', () async {
    final EpubBookRow row = await service.add(entryFor(chapters: chapters));
    final OnlineMangaLibraryEntry parsed = OnlineMangaLibraryEntry.tryParse(
      row.sourceMetadata,
    )!;
    // 当前停在最旧那话（下标 1）。
    final OnlineMangaLibraryEntry selected = await service.selectChapter(
      bookKey: row.bookKey,
      entry: parsed,
      chapterKey: parsed.chapters[1].key,
    );

    // 源更新：最前面插了一话新的，于是原来那话的下标从 1 变成 2。
    const OnlineMangaChapter fresh = OnlineMangaChapter(
      key: '/chapter/3',
      name: 'Chapter 3',
      number: 3,
      uploadedAt: 3,
      raw: <String, Object?>{'url': '/chapter/3'},
    );
    final OnlineMangaLibraryEntry? refreshed = await service.refresh(
      bookKey: row.bookKey,
      existing: selected,
      series: selected.series,
      chapters: <OnlineMangaChapter>[fresh, ...chapters],
    );

    expect(refreshed!.currentChapterIndex, 2);
    expect(
      refreshed.currentChapter?.name,
      'Chapter 1',
      reason: '刷新后必须还停在同一话上；沿用旧下标会把用户挪到别的章',
    );
  });

  test('新条目直接落 <下载根>/manga/<bookKey>，带 chapters/ 与占位 manga.json', () async {
    final EpubBookRow row = await service.add(entryFor(chapters: chapters));
    expect(
      rootRegistry.resolveNullable(row.extractDir),
      p.join(root.path, 'anime_downloads', 'content', 'manga', row.bookKey),
      reason: '没改过下载目录时落默认下载根 <documents>/anime_downloads/content',
    );
    expect(
      Directory(
        p.join(rootRegistry.localPathOrEmpty(row.extractDir), 'chapters'),
      ).existsSync(),
      isTrue,
    );
    expect(
      File(
        p.join(rootRegistry.localPathOrEmpty(row.extractDir), 'manga.json'),
      ).readAsStringSync(),
      '{"pages":[]}',
    );
    expect(await service.ensureBookDirectory(row), row, reason: '已在标准位置：零改动');
  });

  test('ensureBookDirectory 把旧 <runtimeRoot>/library 目录整个搬进下载根', () async {
    final EpubBookRow added = await service.add(entryFor(chapters: chapters));
    // 造一条 2026-09-12 前的旧行：目录住在 <runtimeRoot>/library/<bookKey>。
    final Directory legacy = Directory(
      p.join(root.path, 'library', added.bookKey),
    );
    await legacy.parent.create(recursive: true);
    await Directory(
      rootRegistry.localPathOrEmpty(added.extractDir),
    ).rename(legacy.path);
    File(p.join(legacy.path, 'note.txt')).writeAsStringSync('keep me');
    await database.updateEpubBookContentPaths(
      added.bookKey,
      extractDir: rootRegistry.toStored(legacy.path),
    );
    final Directory staleCache = Directory(
      p.join(root.path, 'reader-cache', 'chapters', added.bookKey, 'x'),
    )..createSync(recursive: true);

    final EpubBookRow migrated = await service.ensureBookDirectory(
      (await database.getEpubBook(added.bookKey))!,
    );

    expect(
      rootRegistry.resolveNullable(migrated.extractDir),
      p.join(root.path, 'anime_downloads', 'content', 'manga', added.bookKey),
    );
    expect(migrated.uid, added.uid, reason: '身份不变，进度零迁移');
    expect(legacy.existsSync(), isFalse, reason: '旧目录搬走，不是复制一份');
    expect(
      File(
        p.join(rootRegistry.localPathOrEmpty(migrated.extractDir), 'cover.png'),
      ).existsSync(),
      isTrue,
    );
    expect(
      File(
        p.join(rootRegistry.localPathOrEmpty(migrated.extractDir), 'note.txt'),
      ).readAsStringSync(),
      'keep me',
    );
    expect(
      Directory(
        p.join(rootRegistry.localPathOrEmpty(migrated.extractDir), 'chapters'),
      ).existsSync(),
      isTrue,
    );
    expect(
      (await database.getEpubBook(added.bookKey))!.extractDir,
      migrated.extractDir,
      reason: '行必须真的改了 extractDir',
    );
    expect(staleCache.existsSync(), isFalse, reason: '旧阅读期页缓存顺手清掉');
  });

  group('resumeChapterIndex', () {
    test('一次没读过 → 回退到最旧那话', () {
      final OnlineMangaLibraryEntry entry = entryFor(chapters: chapters);
      expect(
        OnlineMangaLibraryService.resumeChapterIndex(
          entry,
          const <String, MangaChapterStateRow>{},
        ),
        1,
      );
    });

    test('最近读过且没读完 → 落回那一话', () {
      final OnlineMangaLibraryEntry entry = entryFor(chapters: chapters);
      expect(
        OnlineMangaLibraryService.resumeChapterIndex(
          entry,
          <String, MangaChapterStateRow>{
            '/chapter/1': _state(chapterKey: '/chapter/1', updatedAt: 10),
          },
        ),
        1,
      );
    });

    test('最近那话已读完 → 前进到更新的一话（列表新→旧，所以下标 -1）', () {
      final OnlineMangaLibraryEntry entry = entryFor(chapters: chapters);
      expect(
        OnlineMangaLibraryService.resumeChapterIndex(
          entry,
          <String, MangaChapterStateRow>{
            '/chapter/1': _state(
              chapterKey: '/chapter/1',
              updatedAt: 10,
              readAt: 11,
            ),
          },
        ),
        0,
      );
    });

    test('最新一话也读完了 → 停在原地，不越界', () {
      final OnlineMangaLibraryEntry entry = entryFor(chapters: chapters);
      expect(
        OnlineMangaLibraryService.resumeChapterIndex(
          entry,
          <String, MangaChapterStateRow>{
            '/chapter/2': _state(
              chapterKey: '/chapter/2',
              updatedAt: 20,
              readAt: 21,
            ),
          },
        ),
        0,
      );
    });
  });

  group('运行时归一化', () {
    test('Mihon：url 即身份，raw 能被 MihonChapter.fromJson 吃回来', () {
      const MihonChapter native = MihonChapter(
        url: '/chapter/9',
        name: 'Chapter 9',
        uploadedAt: 99,
        number: 9,
        scanlator: 'Fixture scans',
      );
      final OnlineMangaChapter normalized = MihonLibraryAdapter.chapterOf(
        native,
      );
      expect(normalized.key, '/chapter/9');
      expect(normalized.scanlator, 'Fixture scans');
      expect(normalized.number, 9);
      expect(MihonChapter.fromJson(normalized.raw).url, '/chapter/9');
    });

    test('Mihon：详情增量不带 url 时，身份回退到已知 key（BUG-1767 同族）', () {
      const MihonManga delta = MihonManga(url: '', title: 'Delta only');
      final OnlineMangaSeries series = MihonLibraryAdapter.seriesOf(delta);
      // seriesOf 的 fallback 就是 manga.url 本身；这里验证的是「raw 里一定补得出
      // 一个 url」，否则回灌 MihonManga.fromJson 会造出无身份的对象。
      expect(series.raw.containsKey('url'), isTrue);
    });

    test('旧 Aidoku 条目：适配器一律回报本平台不可用，不发任何网络请求', () async {
      const LegacyAidokuLibraryAdapter adapter = LegacyAidokuLibraryAdapter();
      expect(adapter.kind, OnlineMangaRuntimeKind.aidoku);
      expect(adapter.isSupportedOnThisPlatform, isFalse);
      await expectLater(
        adapter.fetchChapterPage(
          const HttpMangaPageRef(
            index: 0,
            url: 'https://cdn.example/p.jpg',
            referer: 'https://cdn.example',
          ),
        ),
        throwsA(
          isA<OnlineMangaUnavailable>().having(
            (OnlineMangaUnavailable e) => e.reason,
            'reason',
            OnlineMangaUnavailableReason.platformUnsupported,
          ),
        ),
      );
    });
  });
}

MangaChapterStateRow _state({
  required String chapterKey,
  required int updatedAt,
  int? readAt,
  int lastPage = 3,
}) => MangaChapterStateRow(
  bookUid: 'uid',
  chapterKey: chapterKey,
  lastPage: lastPage,
  lastFraction: -1,
  readAt: readAt,
  updatedAt: updatedAt,
);

/// 只做「取封面」这一件事的适配器。
///
/// 服务层的契约（身份、落盘、去重、刷新重定位）与具体运行时无关，用真
/// MihonManager 反而要先把扩展登记进库才能走到 fetchCover。
class _FixtureAdapter implements OnlineMangaRuntimeAdapter {
  @override
  OnlineMangaRuntimeKind get kind => OnlineMangaRuntimeKind.mihon;

  @override
  bool get isSupportedOnThisPlatform => true;

  @override
  Future<String?> sourceLabel(OnlineMangaLibraryEntry entry) async => 'Fixture';

  @override
  Future<OnlineMangaRefreshResult> refresh(
    OnlineMangaLibraryEntry entry,
  ) async =>
      OnlineMangaRefreshResult(series: entry.series, chapters: entry.chapters);

  @override
  Future<List<OnlineMangaPageRef>> resolveChapterPages({
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
  }) => throw UnimplementedError();

  @override
  Future<Uint8List> fetchChapterPage(OnlineMangaPageRef page) =>
      throw UnimplementedError();

  @override
  Future<List<int>> fetchCover(
    OnlineMangaLibraryEntry entry,
    String url,
  ) async => coverBytes;

  /// 默认是完整 1×1 PNG（BUG-2496 起写侧收口拒收只有魔数的截断 PNG）；用例可换成
  /// HTML / 截断字节验证「不落盘、coverPath 为空」。
  List<int> coverBytes = kTransparentImage;
}
