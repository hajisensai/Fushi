/// 互联 host 的 progress-only 记录，在线源章节式漫画的每章状态（拍板台 pr4665-chain，外部 PR #4666
/// samutw，设计稿 `docs/specs/2026-11-28-progress-only-books-design.md` §7）：
/// - 判据：Mihon / 网页书架行、键可由身份推回的才收；旧 Aidoku / Kavita / 互联 / 本地卷不收；
/// - host：没有作品时按请求建记录（作品行 + 章行），已有记录不带请求也更新，GET 回记录，满了回
///   `progressOnlyLimitReached`（与书 / 播放位置共用上限，一部作品算一条）；host 收下同键作品后经
///   章状态仓收养；管理页一部作品一行、整部删除；
/// - client：两台设备经 host 的记录接力读同一部作品；host 自己有同键作品时落进它的章状态；
///   老 host 不发章级请求、本机有章进度时记一条「对端缺能力」；满了记进报告；退出书也推。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_shelf_row.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/progress_only_eligibility.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart'
    show syncExitedBookOnChannel;
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_peer_gap_ui.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/kinds/host_capability.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:path/path.dart' as p;
import '../support/app_host_test_assembly.dart';

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

const OnlineMangaChapter _ch1 = OnlineMangaChapter(
  key: '/chapter/1',
  name: 'Ch. 1',
  raw: <String, Object?>{'url': '/chapter/1'},
);
const OnlineMangaChapter _ch2 = OnlineMangaChapter(
  key: '/chapter/2',
  name: 'Ch. 2',
  raw: <String, Object?>{'url': '/chapter/2'},
);

OnlineMangaLibraryEntry _entry(
  OnlineMangaRuntimeKind runtime, {
  String extensionPackage = 'eu.kanade.tachiyomi.extension.en.example',
  String sourceId = '1234567890123456789',
  String seriesKey = '/manga/frieren',
}) => OnlineMangaLibraryEntry(
  runtime: runtime,
  extensionPackage: extensionPackage,
  sourceId: sourceId,
  series: OnlineMangaSeries(
    key: seriesKey,
    title: 'Frieren',
    raw: const <String, Object?>{},
  ),
  chapters: const <OnlineMangaChapter>[_ch2, _ch1],
);

OnlineMangaLibraryEntry _webEntry() => _entry(
  OnlineMangaRuntimeKind.web,
  extensionPackage: kWebComicMangaPackage,
  sourceId: 'comic.example',
  seriesKey: 'comic.example/frieren',
);

/// 在线漫画书架行（不经 `insertOnlineMangaShelfRow`：那条路还要写书目录侧车）。
Future<EpubBookRow> _shelve(
  FushiDatabase db,
  OnlineMangaLibraryEntry entry, {
  required String uid,
  String? bookKey,
}) async {
  final String key = bookKey ?? onlineMangaBookKeyOf(entry);
  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: key,
      uid: Value<String>(uid),
      title: entry.series.title,
      epubPath: 'manga.json',
      extractDir: StoredPath.external('/tmp/$uid'),
      chapterCount: entry.chapters.length,
      chaptersJson: onlineMangaChaptersJson(entry.chapters),
      sourceMetadata: Value<String?>(entry.encode()),
      importedAt: 1,
      format: const Value<String>('manga'),
    ),
  );
  return (await db.getEpubBook(key))!;
}

/// 按给定时间戳原样写一章（测试要控制 `updatedAt`）。
Future<void> _read(
  FushiDatabase db,
  EpubBookRow book,
  String chapterKey, {
  required int page,
  required int at,
  int? readAt,
}) => db.upsertMangaChapterStatesWhere(
  bookUid: book.uid,
  rows: <MangaChapterStateRow>[
    MangaChapterStateRow(
      bookUid: book.uid,
      chapterKey: chapterKey,
      lastPage: page,
      lastFraction: -1,
      readAt: readAt,
      updatedAt: at,
    ),
  ],
  replaces: (MangaChapterStateRow? existing, MangaChapterStateRow row) => true,
);

RemoteMangaChapterState _state(int page, int at, {int? readAt}) =>
    RemoteMangaChapterState(
      lastPage: page,
      lastFraction: -1,
      pageCount: null,
      readAt: readAt,
      updatedAtMs: at,
    );

/// 把 host 的 progress-only 记录数填到 [count]（书记录充数：上限按全部种类合计）。
Future<void> _fillRecords(FushiDatabase db, int count) => db.customStatement(
  'WITH RECURSIVE seq(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM seq '
  'WHERE i < $count) INSERT INTO progress_only_books (book_key, section_index, '
  "norm_char_offset, char_offset, updated_at, created_at) SELECT 'filler-' || "
  'i, 0, 0, -1, 1, 1 FROM seq',
);

LocalLibraryHostService _svc(FushiDatabase db, Directory work) =>
    partialLibraryHost(
      database: () => db,
      dictionaryResourceRoot: work,
      refreshDictionaryCache: () async {},
      runExclusive: (Future<void> Function() body) => body(),
    );

/// 有章级进度路由、但不替 client 记 progress-only 章记录的 host（能力位 false）：书库里什么都没有。
class _HostWithoutProgressOnlyChapters
    implements FushiLibraryHostService, MangaChapterProgressHost {
  int requests = 0;

  @override
  Future<Map<String, RemoteMangaChapterState>?> readMangaChapterProgress(
    String bookKey,
  ) async {
    requests++;
    return null;
  }

  @override
  Future<Map<String, RemoteMangaChapterState>?> mergeMangaChapterProgress(
    String bookKey,
    Map<String, RemoteMangaChapterState> incoming,
  ) async {
    requests++;
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not needed here');
}

void main() {
  group('判据（§7）', () {
    late FushiDatabase db;
    setUp(() => db = _memDb());
    tearDown(() => db.close());

    test('Mihon / 网页收；旧 Aidoku / Kavita / 互联 / 本地卷 / 键推不回来的不收', () async {
      final EpubBookRow mihon = await _shelve(
        db,
        _entry(OnlineMangaRuntimeKind.mihon),
        uid: 'u-mihon',
      );
      final EpubBookRow web = await _shelve(db, _webEntry(), uid: 'u-web');
      final EpubBookRow aidoku = await _shelve(
        db,
        _entry(OnlineMangaRuntimeKind.aidoku, sourceId: 'en.example'),
        uid: 'u-aidoku',
      );
      final EpubBookRow kavita = await _shelve(
        db,
        _entry(
          OnlineMangaRuntimeKind.kavita,
          extensionPackage: 'fushi.kavita',
          sourceId: 'server-config-1',
          seriesKey: '42',
        ),
        uid: 'u-kavita',
      );
      final EpubBookRow interconnect = await _shelve(
        db,
        _entry(
          OnlineMangaRuntimeKind.interconnect,
          extensionPackage: kInterconnectMangaPackage,
          sourceId: kInterconnectMangaSourceId,
          seriesKey: 'mihon-peer',
        ),
        uid: 'u-ic',
      );
      final EpubBookRow foreignKey = await _shelve(
        db,
        _entry(OnlineMangaRuntimeKind.mihon, seriesKey: '/manga/other'),
        uid: 'u-foreign',
        bookKey: 'legacy-key',
      );
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'Vol 1',
          title: 'Vol 1',
          epubPath: 'manga.json',
          extractDir: StoredPath.external('/tmp/vol1'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
          format: const Value<String>('manga'),
        ),
      );
      final EpubBookRow local = (await db.getEpubBook('Vol 1'))!;

      expect(progressOnlyEligibleMangaChapters(mihon), isTrue);
      expect(progressOnlyEligibleMangaChapters(web), isTrue);
      expect(progressOnlyEligibleMangaChapters(aidoku), isFalse);
      expect(progressOnlyEligibleMangaChapters(kavita), isFalse);
      expect(progressOnlyEligibleMangaChapters(interconnect), isFalse);
      expect(progressOnlyEligibleMangaChapters(foreignKey), isFalse);
      expect(progressOnlyEligibleMangaChapters(local), isFalse);
      // 书级 progress-only 照旧不收在线漫画（BUG-5352）。
      expect(progressOnlyEligibleBook(mihon), isFalse);
    });

    test('身份跨设备一致：两台设备从同一源加同一部作品，书键逐字相同', () {
      expect(
        onlineMangaBookKeyOf(_entry(OnlineMangaRuntimeKind.mihon)),
        onlineMangaBookKeyOf(_entry(OnlineMangaRuntimeKind.mihon)),
      );
      expect(
        onlineMangaBookKeyOf(_entry(OnlineMangaRuntimeKind.mihon)),
        isNot(
          onlineMangaBookKeyOf(
            _entry(OnlineMangaRuntimeKind.mihon, sourceId: '999'),
          ),
        ),
      );
    });
  });

  group('host', () {
    late Directory work;
    late FushiDatabase hostDb;
    late LocalLibraryHostService svc;
    const String key = 'mihon-0123456789abcdef0123456789abcdef';

    setUp(() async {
      work = await Directory.systemTemp.createTemp('po_manga_host_');
      hostDb = _memDb();
      svc = _svc(hostDb, work);
    });

    tearDown(() async {
      await hostDb.close();
      if (work.existsSync()) await work.delete(recursive: true);
    });

    test('只按请求建；已有记录不带请求也更新；GET 回记录，没有记录 null', () async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      expect(await svc.manga.readMangaChapterProgress(key), isNull);
      expect(
        await svc.manga.mergeMangaChapterProgress(
          key,
          <String, RemoteMangaChapterState>{'c1': _state(3, now - 100)},
        ),
        isNull,
        reason: '旧 client 的 PUT 不建记录',
      );
      expect(await hostDb.countProgressOnlyRecords(), 0);

      final MangaChapterProgressMerge empty = await svc.manga
          .mergeMangaChapterProgressChecked(
            key,
            const <String, RemoteMangaChapterState>{},
            createProgressOnly: true,
            title: 'Frieren',
          );
      expect(empty.states, isNull, reason: '没有章可写不建空记录');
      expect(await hostDb.countProgressOnlyRecords(), 0);

      final MangaChapterProgressMerge created = await svc.manga
          .mergeMangaChapterProgressChecked(
            key,
            <String, RemoteMangaChapterState>{'c1': _state(3, now - 100)},
            createProgressOnly: true,
            title: 'Frieren',
          );
      expect(created.states!['c1']!.lastPage, 3);
      expect((await hostDb.getProgressOnlyMangaSeries(key))!.title, 'Frieren');

      final Map<String, RemoteMangaChapterState>? updated = await svc.manga
          .mergeMangaChapterProgress(key, <String, RemoteMangaChapterState>{
            'c1': _state(9, now - 50),
            'c2': _state(1, now - 40),
          });
      expect(updated!['c1']!.lastPage, 9);
      expect(updated['c2']!.lastPage, 1);
      final Map<String, RemoteMangaChapterState>? stale = await svc.manga
          .mergeMangaChapterProgress(key, <String, RemoteMangaChapterState>{
            'c1': _state(2, now - 90),
          });
      expect(stale!['c1']!.lastPage, 9, reason: '按章 LWW，较旧的不盖');
      expect(
        (await svc.manga.readMangaChapterProgress(key))!.keys.toSet(),
        <String>{'c1', 'c2'},
      );
      expect(await hostDb.countProgressOnlyRecords(), 1);
      expect(await hostDb.getEpubBook(key), isNull, reason: 'host 不存作品');
    });

    test('host 书库有同键作品：落进它的章状态，不建记录', () async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      final EpubBookRow row = await _shelve(
        hostDb,
        _entry(OnlineMangaRuntimeKind.mihon),
        uid: 'host-uid',
      );
      final MangaChapterProgressMerge merged = await svc.manga
          .mergeMangaChapterProgressChecked(
            row.bookKey,
            <String, RemoteMangaChapterState>{'c1': _state(4, now)},
            createProgressOnly: true,
            title: 'Frieren',
          );
      expect(merged.states!['c1']!.lastPage, 4);
      expect(
        (await hostDb.getMangaChapterStates('host-uid'))['c1']!.lastPage,
        4,
      );
      expect(await hostDb.countProgressOnlyRecords(), 0);
    });

    test('之后 host 收下同键作品：书库写入后后台收养进它的章状态（较新者胜）', () async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      final OnlineMangaLibraryEntry entry = _entry(
        OnlineMangaRuntimeKind.mihon,
      );
      await svc.manga.mergeMangaChapterProgressChecked(
        onlineMangaBookKeyOf(entry),
        <String, RemoteMangaChapterState>{
          'c1': _state(6, now - 10, readAt: now - 10),
          'c2': _state(2, now - 500),
        },
        createProgressOnly: true,
        title: 'Frieren',
      );
      final EpubBookRow row = await _shelve(hostDb, entry, uid: 'host-uid');
      // host 自己读过第 2 章、比记录新：收养不盖它。
      await _read(hostDb, row, 'c2', page: 8, at: now - 5);
      await pumpEventQueue();
      await svc.progressOnly.adoptionSettledForTest();

      final Map<String, MangaChapterStateRow> states = await hostDb
          .getMangaChapterStates(row.uid);
      expect(states['c1']!.lastPage, 6);
      expect(states['c1']!.readAt, now - 10);
      expect(states['c2']!.lastPage, 8);
      expect(await hostDb.countProgressOnlyRecords(), 0);
      expect(await hostDb.getProgressOnlyMangaChapters(row.bookKey), isEmpty);
      expect(
        (await svc.manga.readMangaChapterProgress(
          row.bookKey,
        ))!['c1']!.lastPage,
        6,
      );
    });

    test('收养不依赖后台：读这个键时同事务先收养', () async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      final OnlineMangaLibraryEntry entry = _webEntry();
      final String bookKey = onlineMangaBookKeyOf(entry);
      await hostDb.upsertProgressOnlyMangaChaptersWhere(
        bookKey: bookKey,
        title: 'Frieren',
        createdAtMs: now,
        rows: <ProgressOnlyMangaChapterRow>[
          _state(5, now).toProgressOnlyRow(bookKey: bookKey, chapterKey: 'c1'),
        ],
        replaces: (_, _) => true,
      );
      // 不经 svc 建行：这条连接的后台收养还没建起来。
      final EpubBookRow row = await _shelve(hostDb, entry, uid: 'host-uid');
      expect(
        (await svc.manga.readMangaChapterProgress(
          row.bookKey,
        ))!['c1']!.lastPage,
        5,
      );
      expect(await hostDb.getProgressOnlyMangaSeries(bookKey), isNull);
    });

    test('上限：一部作品算一条，与书 / 播放位置共用；满了回 limitReached、已有记录照常更新', () async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      await svc.manga.mergeMangaChapterProgressChecked(
        key,
        <String, RemoteMangaChapterState>{'c1': _state(1, now - 10)},
        createProgressOnly: true,
        title: 'Frieren',
      );
      await _fillRecords(hostDb, kProgressOnlyRecordLimit - 1);
      expect(await hostDb.countProgressOnlyRecords(), kProgressOnlyRecordLimit);
      final MangaChapterProgressMerge refused = await svc.manga
          .mergeMangaChapterProgressChecked(
            'web-other',
            <String, RemoteMangaChapterState>{'c1': _state(1, now)},
            createProgressOnly: true,
            title: 'Other',
          );
      expect(refused.progressOnlyLimitReached, isTrue);
      expect(refused.states, isNull);
      final MangaChapterProgressMerge more = await svc.manga
          .mergeMangaChapterProgressChecked(
            key,
            <String, RemoteMangaChapterState>{'c2': _state(2, now)},
            createProgressOnly: true,
            title: 'Frieren',
          );
      expect(more.states!.keys, containsAll(<String>['c1', 'c2']));
      expect(await hostDb.countProgressOnlyRecords(), kProgressOnlyRecordLimit);
    });

    test('管理页：列出一部作品一行；按 manga_chapters 删整部', () async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      await svc.manga.mergeMangaChapterProgressChecked(
        key,
        <String, RemoteMangaChapterState>{
          'c1': _state(19, now - 20, readAt: now - 20),
          'c2': _state(3, now - 10),
        },
        createProgressOnly: true,
        title: 'Frieren',
      );
      final ProgressOnlyRecordInfo info =
          (await svc.progressOnly.listProgressOnlyRecords()).single;
      expect(info.kind, ProgressOnlyRecordKind.mangaChapters);
      expect(info.toJson(), containsPair('title', 'Frieren'));
      expect(info.chapterCount, 2);
      expect(info.readChapterCount, 1);
      expect(info.updatedAtMs, now - 10);
      expect(
        await svc.progressOnly.deleteProgressOnlyRecord(
          ProgressOnlyRecordKind.mangaChapters,
          key,
        ),
        isTrue,
      );
      expect(await svc.manga.readMangaChapterProgress(key), isNull);
      expect(
        await svc.progressOnly.deleteProgressOnlyRecord(
          ProgressOnlyRecordKind.mangaChapters,
          key,
        ),
        isFalse,
      );
    });
  });

  group('wire + client', () {
    late Directory work;
    late FushiDatabase hostDb;
    FushiSyncServer? server;
    late String base;
    const String token = 'progress-only-manga-token';

    Future<void> startServer(FushiLibraryHostService svc) async {
      server = partialSyncServer(
        syncDataDir: p.join(work.path, 'server_data'),
        port: 0,
        token: token,
        allowLan: false,
        libraryService: svc,
      );
      await server!.start();
      base = 'http://127.0.0.1:${server!.port}';
    }

    Future<void> startLocalHost() => startServer(_svc(hostDb, work));

    Future<InterconnectSyncBackend> client() async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);
      await repo.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(url: base, enabled: true),
      ]);
      await repo.applyManualFushiClientToken(token);
      final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
        (String u, String t) async => true,
      );
      await backend.restoreAuth(repo);
      await backend.authenticate(repo: repo);
      return backend;
    }

    Future<SyncRunReport> sweep(
      FushiDatabase db,
      InterconnectSyncBackend backend,
      String name,
    ) async {
      final Directory tmp = Directory(p.join(work.path, name))..createSync();
      final SyncRunReport report = SyncRunReport();
      await SyncOrchestrator(
        db: db,
        backend: backend,
        dictionaryResourceRoot: tmp,
        audioDatabaseRoot: tmp,
        tempDir: tmp,
        enabled: const <SyncToggle>{SyncToggle.favorites},
      ).runKinds(report, const <SyncKindId>{SyncKindId.mangaChapterProgress});
      return report;
    }

    setUp(() async {
      work = await Directory.systemTemp.createTemp('po_manga_client_');
      hostDb = _memDb();
    });

    tearDown(() async {
      await server?.stop();
      server = null;
      await hostDb.close();
      if (work.existsSync()) await work.delete(recursive: true);
    });

    test('能力位：LocalLibraryHostService 报；只有章路由的 host 报 false', () async {
      await startLocalHost();
      expect(
        (await (await client()).hostCapabilities()).stateOf(
          HostCapability.progressOnlyMangaChapters,
        ),
        HostCapabilityState.supported,
      );
      await server!.stop();
      await startServer(_HostWithoutProgressOnlyChapters());
      expect(
        (await (await client()).hostCapabilities()).stateOf(
          HostCapability.progressOnlyMangaChapters,
        ),
        HostCapabilityState.declaredOff,
      );
    });

    test(
      'PUT 带 createProgressOnly 才建；满了回 200 + progressOnlyLimitReached',
      () async {
        await startLocalHost();
        final InterconnectSyncBackend backend = await client();
        final int now = DateTime.now().millisecondsSinceEpoch;
        final Map<String, RemoteMangaChapterState> states =
            <String, RemoteMangaChapterState>{'c1': _state(2, now)};
        expect(await backend.getLiveMangaChapterProgress('mihon-x'), isNull);
        expect(
          await backend.putLiveMangaChapterProgress('mihon-x', states),
          isNull,
        );
        final MangaChapterProgressPut? put = await backend
            .putLiveMangaChapterProgress(
              'mihon-x',
              states,
              createProgressOnly: true,
              title: 'X',
            );
        expect(put!.progressOnlyLimitReached, isFalse);
        expect(put.states['c1']!.lastPage, 2);
        expect(
          (await hostDb.getProgressOnlyMangaSeries('mihon-x'))!.title,
          'X',
        );
        expect(
          (await backend.getLiveMangaChapterProgress('mihon-x'))!.keys,
          <String>['c1'],
        );

        await _fillRecords(hostDb, kProgressOnlyRecordLimit);
        final MangaChapterProgressPut? full = await backend
            .putLiveMangaChapterProgress(
              'mihon-y',
              states,
              createProgressOnly: true,
            );
        expect(full!.progressOnlyLimitReached, isTrue);
        expect(full.states, isEmpty);
        expect(await hostDb.getProgressOnlyMangaSeries('mihon-y'), isNull);
      },
    );

    test('PUT 体的 createProgressOnly 不是布尔 → 400', () async {
      await startLocalHost();
      final HttpClient http = HttpClient();
      addTearDown(http.close);
      final HttpClientRequest req = await http.putUrl(
        Uri.parse('$base$kMangaChapterProgressPath/mihon-x'),
      );
      req.headers.set(
        'Authorization',
        'Basic ${base64Encode(utf8.encode('x:$token'))}',
      );
      req.headers.contentType = ContentType.json;
      req.write(
        jsonEncode(<String, Object?>{
          kMangaChapterStatesKey: <String, Object?>{},
          kLiveCreateProgressOnlyKey: 'yes',
        }),
      );
      final HttpClientResponse res = await req.close();
      await res.drain<void>();
      expect(res.statusCode, 400);
    });

    test('两台设备经 host 的记录接力读同一部作品（host 不存作品）', () async {
      await startLocalHost();
      final OnlineMangaLibraryEntry entry = _entry(
        OnlineMangaRuntimeKind.mihon,
      );
      final FushiDatabase phone = _memDb();
      final FushiDatabase desktop = _memDb();
      addTearDown(phone.close);
      addTearDown(desktop.close);
      final EpubBookRow phoneBook = await _shelve(phone, entry, uid: 'p-uid');
      final EpubBookRow desktopBook = await _shelve(
        desktop,
        entry,
        uid: 'd-uid',
      );
      final int now = DateTime.now().millisecondsSinceEpoch;
      await _read(
        phone,
        phoneBook,
        _ch1.key,
        page: 20,
        at: now - 100,
        readAt: now - 100,
      );
      await _read(phone, phoneBook, _ch2.key, page: 5, at: now - 90);

      final InterconnectSyncBackend phoneBackend = await client();
      final SyncRunReport first = await sweep(phone, phoneBackend, 'a');
      expect(first.errors, isEmpty, reason: '${first.errors}');
      expect(first.bookProgressSent, 1);
      expect(
        (await hostDb.getProgressOnlyMangaSeries(phoneBook.bookKey))!.title,
        'Frieren',
      );

      final InterconnectSyncBackend desktopBackend = await client();
      final SyncRunReport second = await sweep(desktop, desktopBackend, 'b');
      expect(second.errors, isEmpty, reason: '${second.errors}');
      Map<String, MangaChapterStateRow> landed = await desktop
          .getMangaChapterStates('d-uid');
      expect(landed[_ch1.key]!.readAt, now - 100);
      expect(landed[_ch2.key]!.lastPage, 5);
      expect(landed[_ch2.key]!.updatedAt, now - 90, reason: '戳逐字保留');

      // 桌面接着读第 2 章，退出书时推上去；手机下一轮拉回。
      await _read(desktop, desktopBook, _ch2.key, page: 12, at: now - 10);
      expect(
        await syncExitedBookOnChannel(
          db: desktop,
          repo: SyncRepository(desktop),
          backend: desktopBackend,
          book: desktopBook,
        ),
        isNull,
      );
      final SyncRunReport third = await sweep(phone, phoneBackend, 'c');
      expect(third.errors, isEmpty, reason: '${third.errors}');
      landed = await phone.getMangaChapterStates('p-uid');
      expect(landed[_ch2.key]!.lastPage, 12);
      expect(await hostDb.getEpubBook(phoneBook.bookKey), isNull);
      expect(await hostDb.countProgressOnlyRecords(), 1);
    });

    test('host 书库有同键作品：client 的章进度落进 host 的作品，不建记录', () async {
      await startLocalHost();
      final OnlineMangaLibraryEntry entry = _webEntry();
      await _shelve(hostDb, entry, uid: 'host-uid');
      final FushiDatabase phone = _memDb();
      addTearDown(phone.close);
      final EpubBookRow book = await _shelve(phone, entry, uid: 'p-uid');
      final int now = DateTime.now().millisecondsSinceEpoch;
      await _read(phone, book, 'https://comic.example/c/1', page: 7, at: now);

      final SyncRunReport report = await sweep(phone, await client(), 'a');
      expect(report.errors, isEmpty, reason: '${report.errors}');
      expect(
        (await hostDb.getMangaChapterStates(
          'host-uid',
        ))['https://comic.example/c/1']!.lastPage,
        7,
      );
      expect(await hostDb.countProgressOnlyRecords(), 0);
    });

    test('host 记录满了：不建记录，报告带类型标记与本地化提示', () async {
      await startLocalHost();
      await _fillRecords(hostDb, kProgressOnlyRecordLimit);
      final FushiDatabase phone = _memDb();
      addTearDown(phone.close);
      final EpubBookRow book = await _shelve(
        phone,
        _entry(OnlineMangaRuntimeKind.mihon),
        uid: 'p-uid',
      );
      await _read(phone, book, _ch1.key, page: 3, at: 5);
      final SyncRunReport report = await sweep(phone, await client(), 'a');
      expect(await hostDb.getProgressOnlyMangaSeries(book.bookKey), isNull);
      expect(report.progressOnlyLimitReached, isTrue);
      expect(report.errors, <String>[kSyncProgressOnlyLimitReachedMessage]);
      expect(
        localizedSyncTaskError(report.errors.single),
        syncProgressOnlyLimitReachedLine(),
      );
    });

    test('不记章记录的 host：不发章级请求；本机有章进度才记一条「对端缺能力」', () async {
      final _HostWithoutProgressOnlyChapters old =
          _HostWithoutProgressOnlyChapters();
      await startServer(old);
      final FushiDatabase phone = _memDb();
      addTearDown(phone.close);
      final EpubBookRow book = await _shelve(
        phone,
        _entry(OnlineMangaRuntimeKind.mihon),
        uid: 'p-uid',
      );
      final InterconnectSyncBackend backend = await client();

      final SyncRunReport unread = await sweep(phone, backend, 'a');
      expect(unread.peerGaps, isEmpty, reason: '没读过的作品没什么可同步');
      expect(unread.errors, isEmpty);

      await _read(phone, book, _ch1.key, page: 3, at: 5);
      final SyncRunReport report = await sweep(phone, backend, 'b');
      expect(old.requests, 0);
      expect(
        report.peerGaps.map((SyncPeerGap g) => (g.dimension, g.outdated)),
        <(SyncPeerGapDimension, bool)>[
          (SyncPeerGapDimension.progressOnlyMangaChapters, false),
        ],
        reason: '${report.errors}',
      );
      expect(report.errors, <String>[report.peerGaps.single.message]);
      expect(
        localizedSyncTaskError(report.errors.single),
        isNot(report.errors.single),
        reason: '任务面板换成本地化说明',
      );

      // 退出书：GET 404 后问能力位，不支持就不发 PUT（老 host 会把它当 WebDAV 写文件）。
      expect(
        await syncExitedBookOnChannel(
          db: phone,
          repo: SyncRepository(phone),
          backend: backend,
          book: book,
        ),
        isNull,
      );
      expect(old.requests, 1, reason: '只有一次 GET');
    });
  });
}
