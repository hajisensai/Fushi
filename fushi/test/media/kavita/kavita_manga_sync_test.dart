import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/kavita/kavita_manga_sync.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/media/manga/kavita/kavita_library_adapter.dart';
import 'package:fushi/src/media/manga/library/manga_resume_point.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:fushi_engine/media/kavita/kavita_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/kavita_progress_dto.dart';
import '../../helpers/real_until.dart';

const int _min = 60 * 1000;
final int _base = DateTime.utc(2026, 10, 26, 8).millisecondsSinceEpoch;
const String _uid = 'book-uid-1';
const String _chapterKey = '201';

KavitaServerConfig _server({bool enabled = true}) => KavitaServerConfig(
  id: 'srv',
  name: 'n',
  serverUrl: Uri.parse('https://kavita.example.com'),
  apiKey: 'K',
  enabled: enabled,
);

OnlineMangaChapter _chapter({bool withIds = true, String key = _chapterKey}) =>
    OnlineMangaChapter(
      key: key,
      name: 'Ch. 5',
      number: 5,
      raw: <String, Object?>{
        'chapterId': int.tryParse(key),
        if (withIds) 'volumeId': 11,
        if (withIds) 'pages': 10,
      },
    );

OnlineMangaLibraryEntry _entry({
  OnlineMangaRuntimeKind runtime = OnlineMangaRuntimeKind.kavita,
  bool withIds = true,
}) => OnlineMangaLibraryEntry(
  runtime: runtime,
  extensionPackage: kKavitaMangaPackage,
  sourceId: 'srv',
  series: OnlineMangaSeries(
    key: '42',
    title: 'Series',
    raw: <String, Object?>{'seriesId': 42, if (withIds) 'libraryId': 1},
  ),
  chapters: <OnlineMangaChapter>[_chapter(withIds: withIds)],
);

class _Server {
  _Server({
    this.pageNum = 0,
    this.modifiedAt,
    this.offline = false,
    this.hang,
    this.progressStatus = 200,
  });

  int pageNum;
  int? modifiedAt;
  bool offline;

  /// 非空时 get-progress 一直挂到它完成（模拟连上了但迟迟不答的服务器）。
  Completer<void>? hang;

  /// get-progress 的 HTTP 状态（非 200 = 服务器在、但出错）。
  int progressStatus;
  int progressCalls = 0;

  /// 非空时推进度挂到它完成，然后服务器才记下那一页（[saveModifiedAt] 为修改时刻）。
  Completer<void>? saveGate;
  int? saveModifiedAt;

  /// 推进度照收、但答复丢在路上。
  bool loseSaveResponse = false;
  final Completer<void> saveStarted = Completer<void>();

  /// chapter-info 报的总页数。
  int pages = 10;
  int chapterInfoCalls = 0;

  /// 写请求（推进度 / 标已读）的 HTTP 状态（非 200 = 服务器在、但拒绝）。
  int writeStatus = 200;
  final List<http.Request> writes = <http.Request>[];

  /// 同一台服务器始终是同一个协议层实例（生产里由 `KavitaApiRegistry` 保证）。
  KavitaApi api() => _api ??= _newApi();
  KavitaApi? _api;

  KavitaApi _newApi() => KavitaApi(
    serverUrl: 'https://kavita.example.com',
    apiKey: 'K',
    client: MockClient((http.Request r) async {
      if (r.url.path == '/api/Plugin/authenticate') {
        return http.Response('{"token":"jwt"}', 200);
      }
      if (offline) throw http.ClientException('offline');
      if (r.url.path == '/api/Reader/get-progress') {
        progressCalls++;
        final Completer<void>? gate = hang;
        if (gate != null) await gate.future;
        if (progressStatus != 200) return http.Response('', progressStatus);
        return http.Response(
          jsonEncode(
            kavitaProgressDto(
              chapterId: 201,
              pageNum: pageNum,
              modifiedAt: switch (modifiedAt) {
                final int at => DateTime.fromMillisecondsSinceEpoch(
                  at,
                  isUtc: true,
                ),
                null => null,
              },
            ),
          ),
          200,
        );
      }
      if (r.url.path == '/api/Reader/chapter-info') {
        chapterInfoCalls++;
        return http.Response(
          jsonEncode(<String, Object?>{
            'pages': pages,
            'seriesId': 42,
            'volumeId': 11,
            'libraryId': 1,
            'seriesFormat': 1,
          }),
          200,
        );
      }
      if (writeStatus != 200) return http.Response('', writeStatus);
      if (r.url.path == '/api/Reader/progress') {
        final Completer<void>? gate = saveGate;
        if (gate != null) {
          if (!saveStarted.isCompleted) saveStarted.complete();
          await gate.future;
        }
        pageNum =
            (jsonDecode(r.body) as Map<String, Object?>)['pageNum']! as int;
        modifiedAt = saveModifiedAt ?? _base + 400 * _min;
      } else if (r.url.path == '/api/Reader/mark-multiple-read') {
        // 上游 `ReaderService.MarkChaptersAsRead`：`PagesRead = chapter.Pages`。
        pageNum = pages;
        modifiedAt = _base + 400 * _min;
      }
      writes.add(r);
      if (loseSaveResponse && r.url.path == '/api/Reader/progress') {
        throw http.ClientException('response lost');
      }
      return http.Response('', 200);
    }),
  );

  List<Map<String, Object?>> get pushed => <Map<String, Object?>>[
    for (final http.Request r in writes)
      if (r.url.path == '/api/Reader/progress')
        jsonDecode(r.body) as Map<String, Object?>,
  ];

  List<int> get pushedPages => <int>[
    for (final Map<String, Object?> body in pushed) body['pageNum']! as int,
  ];

  int get markReadCalls => writes
      .where((http.Request r) => r.url.path == '/api/Reader/mark-multiple-read')
      .length;
}

/// 取章表请求发出得比任何记账都晚：手里这份服务器状态是新的。
const int _later = 1 << 60;

void main() {
  late FushiDatabase db;
  late InMemoryKavitaMangaSyncStampStore stamps;
  late KavitaReachability reachability;
  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    // 生产里 Kavita 漫画恒是书架上带 Kavita 描述符的一行（章节式）：章状态的写路径
    // （`MangaProgressStore`）按书的形态分派，不在库里的 uid 不收章状态。
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'kavita-series-42',
        uid: const Value<String>(_uid),
        title: 'Series',
        epubPath: '',
        extractDir: null,
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
        format: const Value<String>('manga'),
        sourceMetadata: Value<String?>(_entry().encode()),
      ),
    );
    stamps = InMemoryKavitaMangaSyncStampStore();
    // 每个用例一份：进程级的那份会把上一个离线用例的「不可达」带到下一个用例。
    reachability = KavitaReachability();
  });
  tearDown(() => db.close());

  Future<void> setLocal(int page) => db.saveMangaChapterState(
    bookUid: _uid,
    chapterKey: _chapterKey,
    lastPage: page,
    pageCount: 10,
  );

  Future<int?> localPage() async => (await db.getMangaChapterState(
    bookUid: _uid,
    chapterKey: _chapterKey,
  ))?.lastPage;

  Future<KavitaMangaSyncSession?> attach(
    _Server server, {
    OnlineMangaLibraryEntry? entry,
    KavitaMangaConflictPrompt? prompt,
    List<KavitaServerConfig>? servers,
    int? nowMs,
    Duration pullTimeout = const Duration(seconds: 2),
  }) {
    final OnlineMangaLibraryEntry e = entry ?? _entry();
    return KavitaMangaSyncSession.attach(
      db: db,
      bookUid: _uid,
      entry: e,
      chapter: e.chapters.single,
      servers: servers ?? <KavitaServerConfig>[_server()],
      apiFor: (KavitaServerConfig _) => server.api(),
      stamps: stamps,
      promptConflict: prompt,
      reachability: reachability,
      debounce: const Duration(milliseconds: 20),
      pullTimeout: pullTimeout,
      nowMs: () => nowMs ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  test('non-Kavita entries and unusable servers get no session', () async {
    expect(
      await attach(
        _Server(),
        entry: _entry(runtime: OnlineMangaRuntimeKind.interconnect),
      ),
      isNull,
    );
    expect(await attach(_Server(), servers: <KavitaServerConfig>[]), isNull);
    expect(
      await attach(
        _Server(),
        servers: <KavitaServerConfig>[_server(enabled: false)],
      ),
      isNull,
    );
  });

  test('server ahead of an unread chapter: adopt its page', () async {
    final _Server server = _Server(pageNum: 6, modifiedAt: _base);
    final KavitaMangaSyncSession? session = await attach(server);
    expect(session, isNotNull);
    expect(session!.adoptedPage, 6);
    expect(await localPage(), 6);
    expect(stamps.lastSyncAt(_uid, _chapterKey), isNotNull);
    await session.close();
    expect(server.pushedPages, isEmpty, reason: 'adopting never writes back');
    expect(server.chapterInfoCalls, 0, reason: 'descriptor ids suffice');
  });

  test('adopted page is clamped to the chapter page count', () async {
    final _Server server = _Server(pageNum: 99, modifiedAt: _base);
    final KavitaMangaSyncSession? session = await attach(server);
    expect(session!.adoptedPage, 9);
    final MangaChapterStateRow state = (await db.getMangaChapterState(
      bookUid: _uid,
      chapterKey: _chapterKey,
    ))!;
    expect(state.lastPage, 9);
    expect(state.readAt, isNotNull, reason: 'server finished the chapter');
    await session.close();
  });

  test('missing descriptor ids fall back to chapter-info', () async {
    final _Server server = _Server(pageNum: 99, modifiedAt: _base)..pages = 8;
    final KavitaMangaSyncSession? session = await attach(
      server,
      entry: _entry(withIds: false),
    );
    expect(server.chapterInfoCalls, 1);
    expect(session!.pageCount, 8);
    expect(session.adoptedPage, 7);
    await session.close();
  });

  test('local ahead and synced before: pushes the local page', () async {
    await setLocal(7);
    final int now = DateTime.now().millisecondsSinceEpoch;
    // 上次同步在本地这次推进之前很久；服务器自那以后没动。
    await stamps.record(_uid, _chapterKey, now - 100 * _min, page: 2);
    final _Server server = _Server(pageNum: 2, modifiedAt: now - 101 * _min);
    final KavitaMangaSyncSession? session = await attach(server);
    expect(session!.adoptedPage, isNull);
    await session.close();
    expect(server.pushedPages, <int>[7]);
    expect(server.pushed.single['seriesId'], 42);
    expect(server.pushed.single['volumeId'], 11);
    expect(server.pushed.single['libraryId'], 1);
    expect(server.pushed.single['chapterId'], 201);
    expect(await localPage(), 7);
  });

  test('same page both sides: nothing is written', () async {
    await setLocal(4);
    final _Server server = _Server(pageNum: 4, modifiedAt: _base);
    final KavitaMangaSyncSession? session = await attach(server);
    await session!.close();
    expect(server.pushedPages, isEmpty);
    expect(await localPage(), 4);
  });

  test('local still on the last agreed page: a newer server page is adopted '
      'without a conflict prompt (same-page saves are not movement)', () async {
    // 本地上次与服务器在第 3 页一致；之后同页标已读等落库把 updatedAt 推到现在，
    // 另一台设备读到第 8 页。本地没离开一致的页，不该弹冲突。
    await setLocal(3);
    final int now = DateTime.now().millisecondsSinceEpoch;
    await stamps.record(_uid, _chapterKey, now - 100 * _min, page: 3);
    final _Server server = _Server(pageNum: 8, modifiedAt: now);
    bool prompted = false;
    final KavitaMangaSyncSession? session = await attach(
      server,
      prompt: (KavitaProgress s, MangaChapterStateRow l) async {
        prompted = true;
        return KavitaSyncAction.none;
      },
    );
    expect(prompted, isFalse);
    expect(session!.adoptedPage, 8);
    expect(await localPage(), 8);
    expect(stamps.stampOf(_uid, _chapterKey)?.page, 8);
    await session.close();
    expect(server.pushedPages, isEmpty);
  });

  test('pref stamp store keeps the agreed page across records', () async {
    String stored = '';
    final PrefKavitaMangaSyncStampStore store = PrefKavitaMangaSyncStampStore(
      readUnanswered: () => '',
      writeUnanswered: (String _) async {},
      read: () => stored,
      write: (String v) async => stored = v,
    );
    await store.record('a', '1', 10, page: 4);
    expect(store.stampOf('a', '1'), (at: 10, page: 4));
    // 拉取后两侧仍不一致（page 为 null）：只刷时刻，保留旧的页级基线。
    await store.record('a', '1', 20);
    expect(store.stampOf('a', '1'), (at: 20, page: 4));
  });

  group('conflict asks the user', () {
    // 两侧都在上次同步之后动过、页号不同。
    Future<_Server> arrange() async {
      await setLocal(3);
      final int now = DateTime.now().millisecondsSinceEpoch;
      await stamps.record(_uid, _chapterKey, now - 100 * _min);
      return _Server(pageNum: 8, modifiedAt: now);
    }

    final List<({KavitaSyncAction answer, int local, List<int> pushed})> cases =
        <({KavitaSyncAction answer, int local, List<int> pushed})>[
          (answer: KavitaSyncAction.adoptServer, local: 8, pushed: <int>[]),
          (answer: KavitaSyncAction.pushLocal, local: 3, pushed: <int>[3]),
          (answer: KavitaSyncAction.none, local: 3, pushed: <int>[]),
        ];
    for (final c in cases) {
      test('answer ${c.answer.name}', () async {
        final _Server server = await arrange();
        KavitaProgress? asked;
        final KavitaMangaSyncSession? session = await attach(
          server,
          prompt: (KavitaProgress s, MangaChapterStateRow l) async {
            asked = s;
            expect(l.lastPage, 3);
            return c.answer;
          },
        );
        expect(asked!.pageNum, 8);
        await session!.close();
        expect(await localPage(), c.local);
        expect(server.pushedPages, c.pushed);
      });
    }

    test('without a prompt keeps local and does not push', () async {
      final _Server server = await arrange();
      final KavitaMangaSyncSession? session = await attach(server);
      await session!.close();
      expect(await localPage(), 3);
      expect(server.pushedPages, isEmpty);
    });

    Future<KavitaSyncAction> dismiss(
      KavitaProgress _,
      MangaChapterStateRow _,
    ) => Future<KavitaSyncAction>.value(KavitaSyncAction.none);

    test('没裁决、没翻页就关章：关章补报的那一页不推，下次还问', () async {
      final _Server server = await arrange();
      final KavitaMangaSyncSession session = (await attach(
        server,
        prompt: dismiss,
      ))!;
      session.onPageSaved(_chapterKey, 3);
      await session.close();
      expect(server.pushedPages, isEmpty);
      bool asked = false;
      await (await attach(
        server,
        prompt: (KavitaProgress _, MangaChapterStateRow _) async {
          asked = true;
          return KavitaSyncAction.none;
        },
      ))!.close();
      expect(asked, isTrue);
    });

    test('没裁决、开章落点与本地页不同（读完的章从头看）：补报落点不推，翻页后也不推', () async {
      final _Server server = await arrange();
      final KavitaMangaSyncSession landed = (await attach(
        server,
        prompt: dismiss,
      ))!;
      landed.onPageSaved(_chapterKey, 0, atLanding: true);
      await landed.close();
      expect(server.pushedPages, isEmpty);

      final KavitaMangaSyncSession turned = (await attach(
        server,
        prompt: dismiss,
      ))!;
      turned
        ..onPageSaved(_chapterKey, 1)
        ..onPageSaved(_chapterKey, 0, atLanding: true);
      await turned.close();
      expect(server.pushedPages, isEmpty);
    });

    test('没裁决、接着翻页：不是选择，本会话不推', () async {
      final _Server server = await arrange();
      final KavitaMangaSyncSession session = (await attach(
        server,
        prompt: dismiss,
      ))!;
      session.onPageSaved(_chapterKey, 4);
      await session.close();
      expect(server.pushedPages, isEmpty);
    });

    test('没裁决后离线重开、接手待推页：校验后也不推', () async {
      final _Server server = await arrange();
      await (await attach(server, prompt: dismiss))!.close();
      server.hang = Completer<void>();
      final KavitaMangaSyncSession again = (await attach(
        server,
        pullTimeout: const Duration(milliseconds: 50),
      ))!;
      server.hang!.complete();
      server.hang = null;
      await again.close();
      expect(server.pushedPages, isEmpty);
    });

    test('探针迟到才对上账、没裁决：已报上来的落点页也不推', () async {
      final _Server server = await arrange();
      server.offline = true;
      await (await attach(server))!.close();
      server.offline = false;
      final KavitaMangaSyncSession session = (await attach(
        server,
        prompt: dismiss,
      ))!;
      session.onPageSaved(_chapterKey, 3);
      await session.lateReconcileDone;
      session.onPageSaved(_chapterKey, 3);
      await session.close();
      expect(server.pushedPages, isEmpty);
    });
  });

  test('采用过服务器进度后，别的设备又翻回本机写过的那一页：不当成本机写的', () async {
    final _Server server = _Server();
    final KavitaMangaSyncSession first = (await attach(server, nowMs: _base))!;
    first.onPageSaved(_chapterKey, 3);
    await first.close();
    await setLocal(3);
    server
      ..pageNum = 8
      ..modifiedAt = _base + 10 * _min;
    await (await attach(server, nowMs: _base + 20 * _min))!.close();
    expect(await localPage(), 8);
    server
      ..pageNum = 3
      ..modifiedAt = _base + 60 * _min
      ..hang = Completer<void>();
    await setLocal(6);
    final KavitaMangaSyncSession third = (await attach(
      server,
      pullTimeout: const Duration(milliseconds: 50),
      nowMs: _base + 70 * _min,
    ))!;
    server.hang!.complete();
    server.hang = null;
    await third.close();
    expect(server.pushedPages, <int>[3]);
  });

  group('server marked the chapter unread', () {
    // 本机读完（末页 + 已读标记），上次同步停在末页；服务器随后被标未读回 0。
    Future<_Server> arrange() async {
      await setLocal(9);
      await db.markMangaChaptersRead(
        bookUid: _uid,
        chapterKeys: <String>[_chapterKey],
      );
      final int now = DateTime.now().millisecondsSinceEpoch;
      await stamps.record(_uid, _chapterKey, now - 100 * _min, page: 9);
      return _Server(pageNum: 0, modifiedAt: now);
    }

    Future<MangaChapterStateRow?> state() =>
        db.getMangaChapterState(bookUid: _uid, chapterKey: _chapterKey);

    test('user adopts the server: read flag cleared, back to page 0', () async {
      final _Server server = await arrange();
      final KavitaMangaSyncSession? session = await attach(
        server,
        prompt: (KavitaProgress s, MangaChapterStateRow l) async =>
            KavitaSyncAction.adoptServer,
      );
      await session!.close();
      final MangaChapterStateRow row = (await state())!;
      expect(row.lastPage, 0);
      expect(row.readAt, isNull);
      expect(server.pushedPages, isEmpty);
    });

    test('no prompt (or keep local): stays read, nothing pushed', () async {
      final _Server server = await arrange();
      final KavitaMangaSyncSession? session = await attach(server);
      await session!.close();
      final MangaChapterStateRow row = (await state())!;
      expect(row.lastPage, 9);
      expect(row.readAt, isNotNull);
      expect(server.pushedPages, isEmpty);
    });

    test('series page reconcile leaves a locally read chapter alone', () async {
      await arrange();
      await reconcileKavitaChapterStates(
        db: db,
        bookUid: _uid,
        chapters: <OnlineMangaChapter>[
          OnlineMangaChapter(
            key: _chapterKey,
            name: 'c',
            raw: const <String, Object?>{'pages': 10, 'pagesRead': 0},
          ),
        ],
        fetchedAt: _later,
        stamps: InMemoryKavitaMangaSyncStampStore(),
      );
      expect((await state())!.readAt, isNotNull);
    });
  });

  group('alignKavitaMangaChapterMark', () {
    test('unread: clears read, page 0, baseline 0', () async {
      await setLocal(9);
      await db.markMangaChaptersRead(
        bookUid: _uid,
        chapterKeys: <String>[_chapterKey],
      );
      await alignKavitaMangaChapterMark(
        db: db,
        stamps: stamps,
        bookUid: _uid,
        chapterKey: _chapterKey,
        read: false,
        totalPages: 10,
        nowMs: () => _base,
      );
      final MangaChapterStateRow row = (await db.getMangaChapterState(
        bookUid: _uid,
        chapterKey: _chapterKey,
      ))!;
      expect(row.readAt, isNull);
      expect(row.lastPage, 0);
      expect(stamps.stampOf(_uid, _chapterKey), (at: _base, page: 0));
    });

    test('read: marks read, last page, baseline last page', () async {
      await alignKavitaMangaChapterMark(
        db: db,
        stamps: stamps,
        bookUid: _uid,
        chapterKey: _chapterKey,
        read: true,
        totalPages: 10,
        nowMs: () => _base,
      );
      final MangaChapterStateRow row = (await db.getMangaChapterState(
        bookUid: _uid,
        chapterKey: _chapterKey,
      ))!;
      expect(row.readAt, _base);
      expect(row.lastPage, 9);
      expect(stamps.stampOf(_uid, _chapterKey), (at: _base, page: 9));
    });

    test('server not updated (offline): local still marks read, baseline stays '
        'on the last known server page, next open pushes the mark', () async {
      await setLocal(3);
      await stamps.record(_uid, _chapterKey, _base, page: 3);
      await alignKavitaMangaChapterMark(
        db: db,
        stamps: stamps,
        bookUid: _uid,
        chapterKey: _chapterKey,
        read: true,
        totalPages: 10,
        serverConfirmed: false,
        knownServerPage: 3,
        nowMs: () => _base + _min,
      );
      final MangaChapterStateRow row = (await db.getMangaChapterState(
        bookUid: _uid,
        chapterKey: _chapterKey,
      ))!;
      expect(row.readAt, _base + _min, reason: 'local mark takes effect');
      expect(row.lastPage, 9);
      expect(stamps.stampOf(_uid, _chapterKey)?.page, 3);

      // 回到线上、服务器仍停在 3：本地离开了基线 → 开章时推本机的标记。
      final _Server server = _Server(pageNum: 3, modifiedAt: _base);
      final KavitaMangaSyncSession? session = await attach(server);
      expect(session!.adoptedPage, isNull);
      await session.close();
      expect(server.pushedPages, <int>[9]);
    });

    test(
      'offline unread without a prior baseline: the known server page becomes '
      'the baseline and the series refresh does not re-mark it read',
      () async {
        await setLocal(9);
        await db.markMangaChaptersRead(
          bookUid: _uid,
          chapterKeys: <String>[_chapterKey],
        );
        await alignKavitaMangaChapterMark(
          db: db,
          stamps: stamps,
          bookUid: _uid,
          chapterKey: _chapterKey,
          read: false,
          totalPages: 10,
          serverConfirmed: false,
          knownServerPage: 9,
          nowMs: () => _base,
        );
        expect(stamps.stampOf(_uid, _chapterKey)?.page, 9);
        // 作品页刷新拿到服务器的旧状态（仍读完）：本机未推的标未读不被改回去。
        await reconcileKavitaChapterStates(
          db: db,
          bookUid: _uid,
          chapters: <OnlineMangaChapter>[
            OnlineMangaChapter(
              key: _chapterKey,
              name: 'c',
              raw: const <String, Object?>{'pages': 10, 'pagesRead': 10},
            ),
          ],
          stamps: stamps,
          nowMs: () => _base + _min,
          fetchedAt: _later,
        );
        final MangaChapterStateRow row = (await db.getMangaChapterState(
          bookUid: _uid,
          chapterKey: _chapterKey,
        ))!;
        expect(row.readAt, isNull);
        expect(row.lastPage, 0);
      },
    );
  });

  test('offline at open: session still opens, local untouched', () async {
    await setLocal(5);
    final _Server server = _Server(offline: true);
    final Stopwatch watch = Stopwatch()..start();
    final KavitaMangaSyncSession? session = await attach(server);
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    expect(session, isNotNull);
    expect(session!.adoptedPage, isNull);
    expect(await localPage(), 5);
    // 回到在线：服务器无记录，首次推送前校验放行。
    server.offline = false;
    session.onPageSaved(_chapterKey, 6);
    await session.close();
    expect(server.pushedPages, <int>[6]);
  });

  test('旧推送挂住时重开、拉取又超时：没翻页也把本地页推上去', () async {
    final _Server server = _Server();
    final KavitaMangaSyncSession old = (await attach(server))!;
    server
      ..saveGate = Completer<void>()
      ..saveModifiedAt = DateTime.now().millisecondsSinceEpoch + 600000;
    old.onPageSaved(_chapterKey, 3);
    await server.saveStarted.future;
    old.onPageSaved(_chapterKey, 5);
    await setLocal(5);
    final Future<void> closing = old.close();

    server.hang = Completer<void>();
    final KavitaMangaSyncSession fresh = (await attach(
      server,
      pullTimeout: const Duration(milliseconds: 50),
    ))!;
    server.hang!.complete();
    server.hang = null;
    server.saveGate!.complete();
    await closing;
    await fresh.close();
    expect(server.pushedPages, <int>[3, 5]);
  });

  test('按离线放行、探针没来得及对账就关章：本地页照样推', () async {
    final _Server server = _Server(offline: true);
    await (await attach(server))!.close();
    await setLocal(5);
    server
      ..offline = false
      ..hang = Completer<void>();
    final KavitaMangaSyncSession session = (await attach(server))!;
    final Future<void> closing = session.close();
    server.hang!.complete();
    server.hang = null;
    await closing;
    expect(server.pushedPages, <int>[5]);
  });

  group('unreachable server is remembered (manga-d11)', () {
    setUp(() => ErrorLogService.instance.clear());

    bool unreachable(
      _Server server, {
      Duration within = const Duration(seconds: 2),
    }) => reachability.isUnreachable('srv', server.api(), within: within);

    List<ErrorLogEntry> pullDiagnostics() => ErrorLogService
        .instance
        .diagnosticEntries
        .where((ErrorLogEntry e) => e.source == 'KavitaMangaSync.pull')
        .toList();

    // 推送失败原来在 KavitaProgressSync 里被整个吞掉，关章 close() 也不记：离线 /
    // 服务器报错时进度没推出去却无迹可查（路线图 #3722 c12 遗留）。
    test('a failed push leaves one diagnostic and marks the server', () async {
      final _Server server = _Server();
      final KavitaMangaSyncSession? session = await attach(server);
      server.offline = true;
      session!.onPageSaved(_chapterKey, 3);
      await session.close();
      expect(server.pushedPages, isEmpty);
      expect(
        ErrorLogService.instance.diagnosticEntries
            .where((ErrorLogEntry e) => e.source == 'KavitaMangaSync.push')
            .length,
        1,
      );
      expect(unreachable(server), isTrue);
    });

    test('a push the server rejects is logged as an error', () async {
      final _Server server = _Server();
      final KavitaMangaSyncSession? session = await attach(server);
      server.writeStatus = 500;
      session!.onPageSaved(_chapterKey, 3);
      await session.close();
      expect(
        ErrorLogService.instance.entries
            .where((ErrorLogEntry e) => e.source == 'KavitaMangaSync.push')
            .length,
        1,
      );
      expect(unreachable(server), isFalse);
    });

    test('second open does not wait for the pull again', () async {
      final Completer<void> hang = Completer<void>();
      final _Server server = _Server(pageNum: 6, modifiedAt: _base, hang: hang);
      // 第一次：把拉取预算等满，记为不可达。
      final KavitaMangaSyncSession? first = await attach(
        server,
        pullTimeout: const Duration(milliseconds: 100),
      );
      expect(first, isNotNull);
      expect(first!.adoptedPage, isNull);
      expect(unreachable(server), isTrue);
      await first.close();

      // 第二次：预算给到 1 分钟，服务器照样挂着——等的话这条用例必超时。
      final KavitaMangaSyncSession? second = await attach(
        server,
        pullTimeout: const Duration(minutes: 1),
      );
      expect(hang.isCompleted, isFalse, reason: 'returned without the server');
      expect(second, isNotNull);
      expect(second!.adoptedPage, isNull);
      await pumpEventQueue();
      expect(hang.isCompleted, isFalse);
      expect(server.progressCalls, 2, reason: 'the pull still goes out');
      expect(await localPage(), isNull, reason: 'local untouched');
      await second.close();
      hang.complete();
    }, timeout: const Timeout(Duration(seconds: 20)));

    test(
      'a probe answered in time clears the mark; the next open syncs fully',
      () async {
        final _Server server = _Server(
          pageNum: 6,
          modifiedAt: _base,
          offline: true,
        );
        final KavitaMangaSyncSession? first = await attach(server);
        await first!.close();
        expect(unreachable(server), isTrue);

        // 服务器回来了：这次开章不等（不采用服务器进度），但探针让标记失效。
        server.offline = false;
        final KavitaMangaSyncSession? second = await attach(server);
        expect(second!.adoptedPage, isNull);
        await second.close();
        await pumpEventQueue();
        expect(unreachable(server), isFalse);

        final KavitaMangaSyncSession? third = await attach(server);
        expect(third!.adoptedPage, 6);
        expect(await localPage(), 6);
        await third.close();
      },
    );

    test('a probe that also fails keeps the mark', () async {
      final _Server server = _Server(offline: true);
      await (await attach(server))!.close();
      await (await attach(server))!.close();
      await pumpEventQueue();
      expect(unreachable(server), isTrue);
      expect(
        pullDiagnostics(),
        hasLength(1),
        reason: 'one diagnostic per outage, not one per chapter',
      );
      expect(
        ErrorLogService.instance.entries,
        isEmpty,
        reason: 'offline is not an app error',
      );
    });

    test('a server that answers with an error is not unreachable', () async {
      final _Server server = _Server(progressStatus: 500);
      final KavitaMangaSyncSession? session = await attach(server);
      expect(session, isNotNull);
      await session!.close();
      expect(unreachable(server), isFalse);
      expect(pullDiagnostics(), isEmpty);
      final List<ErrorLogEntry> errors = ErrorLogService.instance.entries;
      expect(errors, hasLength(1));
      expect(errors.single.source, 'KavitaMangaSync.pull');
      expect(errors.single.error, contains('500'));
    });

    test(
      'any answer from the server ends the outage: the very next open syncs',
      () async {
        final _Server server = _Server(
          pageNum: 6,
          modifiedAt: _base,
          offline: true,
        );
        await (await attach(server))!.close();
        expect(unreachable(server), isTrue);

        // 服务器回来后，开章之前先有别的请求成功了（作品页刷新、浏览、取页图
        // 走的都是同一个协议层）：这一次开章就该完整对账，而不是再按离线放行。
        server.offline = false;
        await server.api().getChapterInfo(201);

        final KavitaMangaSyncSession? next = await attach(server);
        expect(next!.adoptedPage, 6);
        expect(await localPage(), 6);
        await next.close();
      },
    );

    test('an answer slower than the pull budget does not end it', () async {
      const Duration budget = Duration(milliseconds: 100);
      final Completer<void> hang = Completer<void>();
      final _Server server = _Server(pageNum: 6, modifiedAt: _base, hang: hang);
      await (await attach(server, pullTimeout: budget))!.close();
      expect(unreachable(server, within: budget), isTrue);

      // 那次拉取过了预算才答上来：等了也用不上，继续不等。
      await Future<void>.delayed(budget * 3);
      hang.complete();
      await pumpEventQueue();
      expect(unreachable(server, within: budget), isTrue);

      // 之后答得快了才算恢复。
      server.hang = null;
      await server.api().getProgress(201, totalPages: 10);
      expect(unreachable(server, within: const Duration(seconds: 30)), isFalse);
    });

    test('a replaced api instance (connection settings changed) starts '
        'fresh', () async {
      final _Server old = _Server(offline: true);
      await (await attach(old))!.close();
      expect(unreachable(old), isTrue);
      final _Server server = _Server(pageNum: 6, modifiedAt: _base);
      final KavitaMangaSyncSession? session = await attach(server);
      expect(session!.adoptedPage, 6);
      await session.close();
    });

    for (final int status in <int>[502, 503, 504]) {
      test('a gateway $status counts as unreachable: one diagnostic, no error '
          'entries', () async {
        final _Server server = _Server(progressStatus: status);
        await (await attach(server))!.close();
        await (await attach(server))!.close();
        await (await attach(server))!.close();
        await pumpEventQueue();
        expect(unreachable(server), isTrue);
        expect(pullDiagnostics(), hasLength(1));
        expect(ErrorLogService.instance.entries, isEmpty);
        expect(server.progressCalls, 3, reason: 'the probe still goes out');

        // Kavita 起来了：探针答上话，再下一次开章恢复对账。
        server
          ..progressStatus = 200
          ..pageNum = 6
          ..modifiedAt = _base;
        await (await attach(server))!.close();
        await pumpEventQueue();
        final KavitaMangaSyncSession? back = await attach(server);
        expect(back!.adoptedPage, 6);
        await back.close();
      });
    }

    test('the mark is per server', () async {
      reachability.markUnreachable('other', _Server().api());
      final _Server server = _Server(pageNum: 6, modifiedAt: _base);
      final KavitaMangaSyncSession? session = await attach(server);
      expect(session!.adoptedPage, 6);
      await session.close();
    });
  });

  group('swallowed store failures are logged', () {
    setUp(() => ErrorLogService.instance.clear());

    List<String> sources() => <String>[
      for (final ErrorLogEntry e in ErrorLogService.instance.entries) e.source,
    ];

    // 让章进度表的读写都抛库错误。
    Future<void> breakChapterStates() =>
        db.customStatement('DROP TABLE manga_chapter_states');

    test('reconcile', () async {
      await breakChapterStates();
      final int written = await reconcileKavitaChapterStates(
        db: db,
        bookUid: _uid,
        chapters: <OnlineMangaChapter>[
          OnlineMangaChapter(
            key: _chapterKey,
            name: 'c',
            raw: const <String, Object?>{'pages': 10, 'pagesRead': 4},
          ),
        ],
        fetchedAt: _later,
        stamps: InMemoryKavitaMangaSyncStampStore(),
      );
      expect(written, 0);
      expect(sources(), <String>['KavitaMangaSync.reconcile']);
    });

    test('align mark', () async {
      await breakChapterStates();
      await alignKavitaMangaChapterMark(
        db: db,
        stamps: stamps,
        bookUid: _uid,
        chapterKey: _chapterKey,
        read: true,
        totalPages: 10,
      );
      expect(sources(), <String>['KavitaMangaSync.alignMark']);
    });

    test('stamp write, with credentials redacted', () async {
      final PrefKavitaMangaSyncStampStore store = PrefKavitaMangaSyncStampStore(
        readUnanswered: () => '',
        writeUnanswered: (String _) async {},
        read: () => '',
        write: (String v) async => throw StateError(
          'write failed for https://kavita.example.com/x?apiKey=SECRET-KEY',
        ),
      );
      await store.record('a', '1', 10, page: 4);
      expect(sources(), <String>['KavitaMangaSync.recordStamp']);
      expect(
        ErrorLogService.instance.entries.single.error,
        isNot(contains('SECRET-KEY')),
      );
    });
  });

  test('offline and no descriptor ids: no session (cannot push)', () async {
    final _Server server = _Server(offline: true);
    expect(await attach(server, entry: _entry(withIds: false)), isNull);
  });

  test(
    'reading pushes the last page only and ignores other chapters',
    () async {
      final _Server server = _Server();
      final KavitaMangaSyncSession? session = await attach(server);
      session!.onPageSaved(_chapterKey, 1);
      session.onPageSaved(_chapterKey, 2);
      session.onPageSaved('999', 5);
      session.onPageSaved(_chapterKey, 3);
      await session.close();
      expect(server.pushedPages, <int>[3]);
      expect(server.markReadCalls, 0);
    },
  );

  test('reaching the last page marks the chapter read on Kavita', () async {
    final _Server server = _Server();
    final KavitaMangaSyncSession? session = await attach(server);
    session!.onPageSaved(_chapterKey, 9);
    await session.close();
    expect(server.pushedPages, <int>[9]);
    expect(server.markReadCalls, 1);
    await untilReal(
      () => stamps.lastSyncAt(_uid, _chapterKey) != null,
      what: 'the push was recorded',
    );
  });

  test('pref stamp store round-trips and caps its size', () async {
    String stored = '';
    final PrefKavitaMangaSyncStampStore store = PrefKavitaMangaSyncStampStore(
      readUnanswered: () => '',
      writeUnanswered: (String _) async {},
      read: () => stored,
      write: (String v) async => stored = v,
      maxEntries: 2,
    );
    expect(store.lastSyncAt('a', '1'), isNull);
    await store.record('a', '1', 10);
    await store.record('a', '2', 20);
    await store.record('a', '3', 30);
    expect(store.lastSyncAt('a', '1'), isNull, reason: 'oldest dropped');
    expect(store.lastSyncAt('a', '2'), 20);
    expect(store.lastSyncAt('a', '3'), 30);
    expect(stored, isNot(contains('K')), reason: 'no credentials');
    stored = 'not json';
    expect(store.lastSyncAt('a', '2'), isNull);
  });

  test('没收到答复的页单独存一个键：记下、清掉、坏数据当空，不动同步基线', () async {
    String stored = '';
    String unanswered = '';
    final PrefKavitaMangaSyncStampStore store = PrefKavitaMangaSyncStampStore(
      read: () => stored,
      write: (String v) async => stored = v,
      readUnanswered: () => unanswered,
      writeUnanswered: (String v) async => unanswered = v,
    );
    expect(store.unansweredPages('a', '1'), isEmpty, reason: '旧数据没有这个键');
    await store.noteSending('a', '1', 9);
    await store.noteSending('a', '1', 7);
    await store.noteSending('a', '2', 3);
    expect(store.unansweredPages('a', '1'), <int>{9, 7});
    expect(jsonDecode(unanswered), <String, Object?>{
      'a|1': <int>[9, 7],
      'a|2': <int>[3],
    });
    await store.clearUnanswered('a', <String>['1', '404']);
    expect(store.unansweredPages('a', '1'), isEmpty);
    expect(store.unansweredPages('a', '2'), <int>{3});
    await store.clearUnanswered('a', <String>['2']);
    expect(unanswered, '');
    expect(stored, '');
    for (final String bad in <String>['not json', '[1]', '{"a|1":5}']) {
      unanswered = bad;
      expect(store.unansweredPages('a', '1'), isEmpty);
    }
  });

  group('book deleted mid-sync is skipped, not an error', () {
    setUp(() async {
      ErrorLogService.instance.clear();
      await db.deleteEpubBook('kavita-series-42');
    });

    List<String> diagnostics() => <String>[
      for (final ErrorLogEntry e in ErrorLogService.instance.diagnosticEntries)
        e.source,
    ];

    test('reconcile writes nothing and logs no error', () async {
      final int written = await reconcileKavitaChapterStates(
        db: db,
        bookUid: _uid,
        chapters: <OnlineMangaChapter>[
          OnlineMangaChapter(
            key: _chapterKey,
            name: 'c',
            raw: const <String, Object?>{'pages': 10, 'pagesRead': 4},
          ),
        ],
        fetchedAt: _later,
        stamps: InMemoryKavitaMangaSyncStampStore(),
      );
      expect(written, 0);
      expect(await db.getMangaChapterStates(_uid), isEmpty);
      expect(ErrorLogService.instance.entries, isEmpty);
      expect(diagnostics(), <String>['KavitaMangaSync.reconcile']);
    });

    test('align mark records no baseline for the gone book', () async {
      await alignKavitaMangaChapterMark(
        db: db,
        stamps: stamps,
        bookUid: _uid,
        chapterKey: _chapterKey,
        read: true,
        totalPages: 10,
      );
      expect(await db.getMangaChapterStates(_uid), isEmpty);
      expect(stamps.stampOf(_uid, _chapterKey), isNull);
      expect(ErrorLogService.instance.entries, isEmpty);
      expect(diagnostics(), <String>['KavitaMangaSync.alignMark']);
    });
  });

  group('reconcileKavitaChapterStates', () {
    OnlineMangaChapter ch(String key, int pages, int pagesRead) =>
        OnlineMangaChapter(
          key: key,
          name: key,
          raw: <String, Object?>{'pages': pages, 'pagesRead': pagesRead},
        );

    test('adopts server progress for chapters never opened here', () async {
      final int written = await reconcileKavitaChapterStates(
        db: db,
        bookUid: _uid,
        chapters: <OnlineMangaChapter>[
          ch('1', 10, 0),
          ch('2', 10, 4),
          ch('3', 10, 10),
        ],
        nowMs: () => _base,
        fetchedAt: _later,
        stamps: InMemoryKavitaMangaSyncStampStore(),
      );
      expect(written, 2);
      expect(
        await db.getMangaChapterState(bookUid: _uid, chapterKey: '1'),
        isNull,
      );
      final MangaChapterStateRow two = (await db.getMangaChapterState(
        bookUid: _uid,
        chapterKey: '2',
      ))!;
      expect(two.lastPage, 4);
      expect(two.readAt, isNull);
      final MangaChapterStateRow three = (await db.getMangaChapterState(
        bookUid: _uid,
        chapterKey: '3',
      ))!;
      expect(three.lastPage, 9);
      expect(three.readAt, _base);
    });

    test('keeps local mid-chapter progress, marks finished read', () async {
      await db.saveMangaChapterState(
        bookUid: _uid,
        chapterKey: '2',
        lastPage: 7,
        pageCount: 10,
      );
      await db.saveMangaChapterState(
        bookUid: _uid,
        chapterKey: '3',
        lastPage: 2,
        pageCount: 10,
      );
      await reconcileKavitaChapterStates(
        db: db,
        bookUid: _uid,
        chapters: <OnlineMangaChapter>[ch('2', 10, 4), ch('3', 10, 10)],
        nowMs: () => _base,
        fetchedAt: _later,
        stamps: InMemoryKavitaMangaSyncStampStore(),
      );
      expect(
        (await db.getMangaChapterState(
          bookUid: _uid,
          chapterKey: '2',
        ))!.lastPage,
        7,
      );
      final MangaChapterStateRow three = (await db.getMangaChapterState(
        bookUid: _uid,
        chapterKey: '3',
      ))!;
      expect(three.readAt, _base);
    });
  });

  // BUG-5032（gap-mangamisc-2 / -3）：批量写进度逐章各取时间戳，「继续阅读」落到
  // 最后写的最旧那章；对账逐章整份解码基线偏好。
  group('batch writes share one timestamp', () {
    // 章表新 → 旧：下标 0 是最新一话（与源一致）。
    const int count = 300;
    List<OnlineMangaChapter> chaptersNewestFirst(int pagesRead) =>
        <OnlineMangaChapter>[
          for (int i = count; i >= 1; i--)
            OnlineMangaChapter(
              key: '$i',
              name: 'c$i',
              raw: <String, Object?>{'pages': 10, 'pagesRead': pagesRead},
            ),
        ];

    OnlineMangaLibraryEntry entryOf(List<OnlineMangaChapter> chapters) =>
        OnlineMangaLibraryEntry(
          runtime: OnlineMangaRuntimeKind.kavita,
          extensionPackage: kKavitaMangaPackage,
          sourceId: 'srv',
          series: const OnlineMangaSeries(
            key: '42',
            title: 'Series',
            raw: <String, Object?>{},
          ),
          chapters: chapters,
        );

    test('reconcile: one updatedAt for every imported chapter, continue '
        'reading lands after the newest read chapter', () async {
      final List<OnlineMangaChapter> chapters = chaptersNewestFirst(10)
        // 最新一话服务器上没读过。
        ..[0] = const OnlineMangaChapter(
          key: '$count',
          name: 'latest',
          raw: <String, Object?>{'pages': 10, 'pagesRead': 0},
        );
      final int written = await reconcileKavitaChapterStates(
        db: db,
        bookUid: _uid,
        chapters: chapters,
        nowMs: () => _base,
        fetchedAt: _later,
        stamps: InMemoryKavitaMangaSyncStampStore(),
      );
      expect(written, count - 1);
      final Map<String, MangaChapterStateRow> states = await db
          .getMangaChapterStates(_uid);
      expect(
        states.values.map((MangaChapterStateRow r) => r.updatedAt).toSet(),
        hasLength(1),
        reason: '逐章写时每章各一个时间戳，最旧那章最大',
      );
      // 读过的最新一话是下标 1（第 299 话）→ 继续阅读去下标 0（最新一话）。
      expect(continueMangaChapterIndex(entryOf(chapters), states), 0);
    });

    test('batch mark read (Kavita): one updatedAt, continue reading goes to '
        'the chapter after the newest marked one', () async {
      final List<OnlineMangaChapter> chapters = chaptersNewestFirst(0);
      // 多选标已读：下标 100..299（第 200 话及更早）。
      final List<OnlineMangaChapter> marked = chapters.sublist(100);
      await alignKavitaMangaChapterMarks(
        db: db,
        stamps: stamps,
        bookUid: _uid,
        chapters: <KavitaChapterMarkTarget>[
          for (final OnlineMangaChapter c in marked)
            (chapterKey: c.key, totalPages: 10, knownServerPage: null),
        ],
        read: true,
        nowMs: () => _base,
      );
      final Map<String, MangaChapterStateRow> states = await db
          .getMangaChapterStates(_uid);
      expect(states, hasLength(marked.length));
      expect(
        states.values.map((MangaChapterStateRow r) => r.updatedAt).toSet(),
        hasLength(1),
      );
      expect(
        states.values.every((MangaChapterStateRow r) => r.readAt == _base),
        isTrue,
      );
      expect(continueMangaChapterIndex(entryOf(chapters), states), 99);
      for (final OnlineMangaChapter c in marked) {
        expect(stamps.stampOf(_uid, c.key), (at: _base, page: 9));
      }
    });

    test(
      'batch mark unread clears read marks in the same transaction',
      () async {
        await db.markMangaChaptersRead(
          bookUid: _uid,
          chapterKeys: <String>['1', '2'],
        );
        await alignKavitaMangaChapterMarks(
          db: db,
          stamps: stamps,
          bookUid: _uid,
          chapters: const <KavitaChapterMarkTarget>[
            (chapterKey: '1', totalPages: 10, knownServerPage: null),
            (chapterKey: '2', totalPages: 10, knownServerPage: null),
          ],
          read: false,
          nowMs: () => _base,
        );
        final Map<String, MangaChapterStateRow> states = await db
            .getMangaChapterStates(_uid);
        expect(states['1']!.readAt, isNull);
        expect(states['2']!.readAt, isNull);
        expect(states['1']!.lastPage, 0);
        expect(stamps.stampOf(_uid, '2'), (at: _base, page: 0));
      },
    );

    test('pref stamp store: reconcile decodes the preference once, batch '
        'align writes it once', () async {
      String value = '';
      int reads = 0;
      int writes = 0;
      final PrefKavitaMangaSyncStampStore pref = PrefKavitaMangaSyncStampStore(
        readUnanswered: () => '',
        writeUnanswered: (String _) async {},
        read: () {
          reads++;
          return value;
        },
        write: (String v) async {
          writes++;
          value = v;
        },
      );
      final List<OnlineMangaChapter> chapters = chaptersNewestFirst(4);
      await reconcileKavitaChapterStates(
        db: db,
        bookUid: _uid,
        chapters: chapters,
        stamps: pref,
        nowMs: () => _base,
        fetchedAt: _later,
      );
      expect(reads, 2, reason: '整本读一次、登记基线合成一次；逐章 stampOf 时每章整份解码一次');
      reads = writes = 0;
      await alignKavitaMangaChapterMarks(
        db: db,
        stamps: pref,
        bookUid: _uid,
        chapters: <KavitaChapterMarkTarget>[
          for (final OnlineMangaChapter c in chapters.take(50))
            (chapterKey: c.key, totalPages: 10, knownServerPage: null),
        ],
        read: true,
        nowMs: () => _base,
      );
      expect(writes, 1, reason: '逐章 record 时每章一次读改写偏好');
      expect(reads, 1);
      expect(pref.stampOf(_uid, chapters.first.key), (at: _base, page: 9));
      // 对账把 300 章都登记过了，标已读只改其中 50 章。
      expect(pref.stampsOfBook(_uid), hasLength(count));
      expect(pref.stampOf(_uid, chapters.last.key), (at: _base, page: 4));
      expect(pref.stampsOfBook('other'), isEmpty);
    });
  });

  group('probe answered in time reconciles the open chapter late '
      '(decision design-nmv-fyi-behavior item 4)', () {
    /// 先断开一次把服务器记成不可达，再让它回来：之后的开章不等、只发探针。
    Future<void> markDown(_Server server) async {
      server.offline = true;
      await (await attach(server))!.close();
      expect(
        reachability.isUnreachable(
          'srv',
          server.api(),
          within: const Duration(seconds: 2),
        ),
        isTrue,
      );
      server.offline = false;
    }

    test('reader still on the landing page: adopts the server page and '
        'does not push it back', () async {
      final _Server server = _Server(pageNum: 6, modifiedAt: _base);
      await markDown(server);
      final KavitaMangaSyncSession session = (await attach(server))!;
      expect(session.adoptedPage, isNull, reason: 'did not wait');
      final List<int> asked = <int>[];
      session.onLateAdopt = (int page) async {
        asked.add(page);
        return true;
      };
      await session.lateReconcileDone;
      expect(asked, <int>[6]);
      expect(await localPage(), 6);
      expect(stamps.stampOf(_uid, _chapterKey)?.page, 6);
      // 阅读器跳页后把这一页报回来：已一致，不推。
      session.onPageSaved(_chapterKey, 6);
      await session.close();
      expect(server.pushedPages, isEmpty);
    });

    test('reader declines (moved / not loaded): nothing is written', () async {
      final _Server server = _Server(pageNum: 6, modifiedAt: _base);
      await markDown(server);
      final KavitaMangaSyncSession session = (await attach(server))!;
      final List<int> asked = <int>[];
      session.onLateAdopt = (int page) async {
        asked.add(page);
        return false;
      };
      await session.lateReconcileDone;
      expect(asked, <int>[6]);
      expect(await localPage(), isNull);
      expect(stamps.stampOf(_uid, _chapterKey), isNull);
      await session.close();
    });

    test('no handler set: same as declining', () async {
      final _Server server = _Server(pageNum: 6, modifiedAt: _base);
      await markDown(server);
      final KavitaMangaSyncSession session = (await attach(server))!;
      await session.lateReconcileDone;
      expect(await localPage(), isNull);
      expect(stamps.stampOf(_uid, _chapterKey), isNull);
      await session.close();
    });

    test('local progress the server never saw is pushed late', () async {
      // 服务器没有这章的记录，本机读到第 4 页：对账结论是推本地。
      final _Server server = _Server();
      await markDown(server);
      await setLocal(4);
      final KavitaMangaSyncSession session = (await attach(server))!;
      session.onLateAdopt = (int _) async => fail('nothing to adopt');
      await session.lateReconcileDone;
      await session.close();
      expect(server.pushedPages, <int>[4]);
    });

    test('a probe slower than the pull budget does not reconcile', () async {
      final Completer<void> hang = Completer<void>();
      final _Server server = _Server(pageNum: 6, modifiedAt: _base, hang: hang);
      const Duration budget = Duration(milliseconds: 100);
      // 第一次把预算等满，记为不可达。
      await (await attach(server, pullTimeout: budget))!.close();
      final KavitaMangaSyncSession session = (await attach(
        server,
        pullTimeout: budget,
      ))!;
      session.onLateAdopt = (int _) async => fail('answered too late to adopt');
      await Future<void>.delayed(const Duration(milliseconds: 250));
      hang.complete();
      await session.lateReconcileDone;
      expect(await localPage(), isNull);
      await session.close();
    }, timeout: const Timeout(Duration(seconds: 20)));

    test('closed before the probe answers: nothing happens', () async {
      final _Server server = _Server(pageNum: 6, modifiedAt: _base);
      await markDown(server);
      final KavitaMangaSyncSession session = (await attach(server))!;
      session.onLateAdopt = (int _) async => fail('session already closed');
      await session.close();
      await session.lateReconcileDone;
      expect(await localPage(), isNull);
    });
  });

  group('标已读后服务器进度 = 总页数（末页的下一页）', () {
    /// 读完 10 页的章：推第 9 页 + 标已读，服务器停在 10，基线是 9。
    Future<_Server> finished() async {
      await setLocal(8);
      await stamps.record(_uid, _chapterKey, _base, page: 8);
      final _Server server = _Server(pageNum: 8, modifiedAt: _base);
      final KavitaMangaSyncSession session = (await attach(server))!;
      session.onPageSaved(_chapterKey, 9);
      await session.close();
      await pumpEventQueue();
      expect(server.pageNum, 10);
      expect(stamps.stampOf(_uid, _chapterKey)?.page, 9);
      return server;
    }

    test('重读时打开的拉取超时、之后网络恢复：翻到的页照常推上去', () async {
      final _Server server = await finished();
      final Completer<void> hang = Completer<void>();
      server.hang = hang;
      final KavitaMangaSyncSession session = (await attach(
        server,
        pullTimeout: const Duration(milliseconds: 50),
      ))!;
      server.hang = null;
      hang.complete();
      session.onPageSaved(_chapterKey, 3);
      await session.close();
      expect(server.pushedPages, <int>[9, 3]);
      expect(server.pageNum, 3);
    });

    for (final bool withIds in <bool>[true, false]) {
      test('全程离线重读，联网后打开：直接推本地页，不弹假冲突'
          '（页数来自${withIds ? '描述符' : 'chapter-info'}）', () async {
        // chapter-info 报 8 页：读完 = 服务器停在 8，基线 7。
        final int total = withIds ? 10 : 8;
        await setLocal(3);
        await stamps.record(_uid, _chapterKey, _base, page: total - 1);
        final _Server server = _Server(pageNum: total, modifiedAt: _base + _min)
          ..pages = total;
        final KavitaMangaSyncSession session = (await attach(
          server,
          entry: _entry(withIds: withIds),
          prompt: (KavitaProgress s, MangaChapterStateRow _) =>
              fail('没有别的设备动过，不该弹冲突（服务器页 ${s.pageNum}）'),
        ))!;
        await session.close();
        expect(server.pushedPages, <int>[3]);
      });
    }
  });

  test('推送的答复丢了：证明不了是本机写的，下次打开问用户，不静默覆盖', () async {
    await setLocal(5);
    await stamps.record(_uid, _chapterKey, _base, page: 5);
    final _Server server = _Server(pageNum: 5, modifiedAt: _base);
    final KavitaMangaSyncSession first = (await attach(server))!;
    server.loseSaveResponse = true;
    first.onPageSaved(_chapterKey, 7);
    await untilReal(() => server.pageNum == 7, what: 'the push arrived');
    server.offline = true;
    first.onPageSaved(_chapterKey, 8);
    await first.close();
    await setLocal(8);

    server
      ..offline = false
      ..loseSaveResponse = false;
    reachability = KavitaReachability();
    int? asked;
    final KavitaMangaSyncSession second = (await attach(
      server,
      prompt: (KavitaProgress s, MangaChapterStateRow _) async {
        asked = s.pageNum;
        return KavitaSyncAction.none;
      },
    ))!;
    await second.close();
    expect(asked, 7);
    expect(server.pushedPages, <int>[7]);
  });
}
