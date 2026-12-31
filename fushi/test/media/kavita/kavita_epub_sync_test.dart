import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/kavita/kavita_book_binding.dart';
import 'package:fushi/src/media/kavita/kavita_book_service.dart';
import 'package:fushi/src/media/kavita/kavita_epub_sync.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/kavita/kavita_reachability.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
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

KavitaServerConfig _server({bool enabled = true}) => KavitaServerConfig(
  id: 'srv',
  name: 'n',
  serverUrl: Uri.parse('https://kavita.example.com'),
  apiKey: 'K',
  enabled: enabled,
);

KavitaBookBinding _binding({int? pushedAt, int? pulledAt, int? page}) =>
    KavitaBookBinding(
      serverConfigId: 'srv',
      seriesId: 477,
      volumeId: 4146,
      chapterId: 43011,
      libraryId: 5,
      lastPushedAt: pushedAt,
      lastPulledAt: pulledAt,
      lastPushedPage: page,
    );

class _Server {
  _Server({
    this.pageNum = 0,
    this.modifiedAt,
    this.offline = false,
    this.infoPages,
    this.hang,
  });

  int pageNum;
  int? modifiedAt;
  bool offline;

  /// 非空时 get-progress 一直挂到它完成（连上了但迟迟不答的服务器）。
  Completer<void>? hang;
  int progressCalls = 0;

  /// 非空时推进度挂到它完成，然后服务器才记下那一页（[saveModifiedAt] 为修改时刻）。
  Completer<void>? saveGate;
  int? saveModifiedAt;

  /// 推进度照收、但答复丢在路上。
  bool loseSaveResponse = false;
  final Completer<void> saveStarted = Completer<void>();

  /// `Reader/chapter-info` 报的页数；null = 答了但给不出（0 页）：按未知放行。
  int? infoPages;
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
        return http.Response(
          jsonEncode(
            kavitaProgressDto(
              chapterId: 43011,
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
        return http.Response(
          jsonEncode(<String, Object?>{'pages': infoPages ?? 0}),
          200,
        );
      }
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
        pageNum = infoPages ?? 12;
        modifiedAt = _base + 400 * _min;
      }
      writes.add(r);
      if (loseSaveResponse && r.url.path == '/api/Reader/progress') {
        throw http.ClientException('response lost');
      }
      return http.Response('', 200);
    }),
  );

  List<int> get pushedPages => <int>[
    for (final http.Request r in writes)
      if (r.url.path == '/api/Reader/progress')
        (jsonDecode(r.body) as Map<String, Object?>)['pageNum']! as int,
  ];
}

void main() {
  late FushiDatabase db;
  late KavitaReachability reachability;
  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    // 每个用例一份：进程级的那份会把上一个离线用例的「不可达」带到下一个用例。
    reachability = KavitaReachability();
  });
  tearDown(() => db.close());

  Future<EpubBookRow> insertBook({
    String? meta,
    int chapters = 12,
    int? localSection,
    int? localAt,
  }) async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'Book',
        title: 'Book',
        epubPath: '/x/Book.epub',
        extractDir: rootRegistry.toStored('/x/Book'),
        chapterCount: chapters,
        chaptersJson: '["c"]',
        importedAt: 0,
        sourceMetadata: Value<String?>(meta),
      ),
    );
    final EpubBookRow row = (await db.getEpubBook('Book'))!;
    if (localSection != null) {
      await db.upsertReaderPosition(
        ReaderPositionsCompanion(
          bookUid: Value(row.uid),
          sectionIndex: Value(localSection),
          normCharOffset: const Value(0),
          updatedAt: Value(localAt ?? _base),
        ),
      );
    }
    return row;
  }

  Future<KavitaEpubSyncSession?> attach(
    EpubBookRow row,
    _Server server, {
    KavitaConflictPrompt? prompt,
    List<KavitaServerConfig>? servers,
    Duration pullTimeout = const Duration(seconds: 2),
    int? nowMs,
    int Function()? clock,
    KavitaReaderJump? jumpTo,
    KavitaSectionHost? hostOf,
    void Function()? onSyncPaused,
  }) => KavitaEpubSyncSession.attach(
    db: db,
    row: row,
    servers: servers ?? <KavitaServerConfig>[_server()],
    apiFor: (KavitaServerConfig _) => server.api(),
    promptConflict: prompt,
    jumpTo: jumpTo,
    sectionHost: hostOf == null
        ? null
        : Future<KavitaSectionHost>.value(hostOf),
    onSyncPaused: onSyncPaused,
    reachability: reachability,
    debounce: const Duration(milliseconds: 20),
    pullTimeout: pullTimeout,
    nowMs: clock ?? () => nowMs ?? _base + 500 * _min,
  );

  test('plain books and unconfigured servers get no session', () async {
    final EpubBookRow plain = await insertBook();
    expect(await attach(plain, _Server()), isNull);
    await db.deleteEpubBook('Book');
    final EpubBookRow bound = await insertBook(meta: _binding().encode());
    expect(
      await attach(bound, _Server(), servers: <KavitaServerConfig>[]),
      isNull,
    );
    expect(
      await attach(
        bound,
        _Server(),
        servers: <KavitaServerConfig>[_server(enabled: false)],
      ),
      isNull,
    );
  });

  test('server ahead of an unread local copy: adopt its page', () async {
    final EpubBookRow row = await insertBook(meta: _binding().encode());
    final _Server server = _Server(pageNum: 7, modifiedAt: _base + 5 * _min);
    final KavitaEpubSyncSession? session = await attach(row, server);
    expect(session, isNotNull);
    final ReaderPositionRow? pos = await db.getReaderPosition(row.uid);
    expect(pos!.sectionIndex, 7);
    expect(pos.normCharOffset, 0);
    expect(
      (await db.getEpubBook('Book'))!.sourceMetadata,
      contains('lastPulledAt'),
    );
    expect(server.pushedPages, isEmpty, reason: 'adopting never writes back');
    await session!.close();
  });

  test('section count differs from Kavita page count: no session', () async {
    final EpubBookRow row = await insertBook(meta: _binding().encode());
    final _Server server = _Server(
      pageNum: 7,
      modifiedAt: _base + 5 * _min,
      infoPages: 13,
    );
    expect(await attach(row, server), isNull);
    expect(await db.getReaderPosition(row.uid), isNull);
    expect(server.pushedPages, isEmpty);
  });

  test('matching page count syncs normally', () async {
    final EpubBookRow row = await insertBook(meta: _binding().encode());
    final _Server server = _Server(
      pageNum: 7,
      modifiedAt: _base + 5 * _min,
      infoPages: 12,
    );
    final KavitaEpubSyncSession? session = await attach(row, server);
    expect(session, isNotNull);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 7);
    await session!.close();
  });

  test('adopted page is clamped to the last local section', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding().encode(),
      chapters: 5,
    );
    final _Server server = _Server(pageNum: 99, modifiedAt: _base);
    await attach(row, server);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 4);
  });

  test('local ahead and synced before: pushes the local page', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, pulledAt: _base, page: 2).encode(),
      localSection: 6,
      localAt: _base + 100 * _min,
    );
    final _Server server = _Server(pageNum: 2, modifiedAt: _base);
    final KavitaEpubSyncSession? session = await attach(row, server);
    await session!.close();
    expect(server.pushedPages, <int>[6]);
  });

  test('same page both sides: nothing is written either way', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding().encode(),
      localSection: 4,
      localAt: _base,
    );
    final _Server server = _Server(pageNum: 4, modifiedAt: _base);
    final KavitaEpubSyncSession? session = await attach(row, server);
    await session!.close();
    expect(server.pushedPages, isEmpty);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 4);
  });

  test('conflict asks the user; each answer is honoured', () async {
    final String meta = _binding(pushedAt: _base, pulledAt: _base).encode();
    KavitaProgress? asked;
    // adopt server
    EpubBookRow row = await insertBook(
      meta: meta,
      localSection: 3,
      localAt: _base + 60 * _min,
    );
    _Server server = _Server(pageNum: 9, modifiedAt: _base + 120 * _min);
    KavitaEpubSyncSession? session = await attach(
      row,
      server,
      prompt: (KavitaProgress s, ReaderPositionRow? l) async {
        asked = s;
        expect(l!.sectionIndex, 3);
        return KavitaSyncAction.adoptServer;
      },
    );
    expect(asked!.pageNum, 9);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 9);
    await session!.close();
    expect(server.pushedPages, isEmpty);

    // keep local -> push
    await db.deleteEpubBook('Book');
    row = await insertBook(
      meta: meta,
      localSection: 3,
      localAt: _base + 60 * _min,
    );
    server = _Server(pageNum: 9, modifiedAt: _base + 120 * _min);
    session = await attach(
      row,
      server,
      prompt: (KavitaProgress s, ReaderPositionRow? l) async =>
          KavitaSyncAction.pushLocal,
    );
    await session!.close();
    expect(server.pushedPages, <int>[3]);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 3);
  });

  test('in-section reading after the last push is not local movement: a newer '
      'server chapter is adopted without asking', () async {
    // 上次在第 3 章推成功；之后章内滚动把本地 updatedAt 推到 60 分钟后，另一台
    // 设备推进到第 9 章。本地没离开第 3 章，不该弹冲突。
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, pulledAt: _base, page: 3).encode(),
      localSection: 3,
      localAt: _base + 60 * _min,
    );
    final _Server server = _Server(pageNum: 9, modifiedAt: _base + 120 * _min);
    bool prompted = false;
    final KavitaEpubSyncSession? session = await attach(
      row,
      server,
      prompt: (KavitaProgress s, ReaderPositionRow? l) async {
        prompted = true;
        return KavitaSyncAction.none;
      },
    );
    expect(prompted, isFalse);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 9);
    // 采用服务器后，一致页基线随之更新为 9（下次开书的判断依据）。
    final KavitaBookBinding binding = KavitaBookBinding.tryParse(
      (await db.getEpubBook('Book'))!.sourceMetadata,
    )!;
    expect(binding.lastPushedPage, 9);
    await session!.close();
    expect(server.pushedPages, isEmpty);
  });

  test('conflict without a prompt keeps local and does not push', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, pulledAt: _base).encode(),
      localSection: 3,
      localAt: _base + 60 * _min,
    );
    final _Server server = _Server(pageNum: 9, modifiedAt: _base + 120 * _min);
    final KavitaEpubSyncSession? session = await attach(row, server);
    await session!.close();
    expect(server.pushedPages, isEmpty);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 3);
  });

  group('冲突没裁决（关掉弹窗）：两边原样保留', () {
    // 没有页级基线：两侧都在上次同步之后动过。
    Future<(EpubBookRow, _Server)> arrange() async => (
      await insertBook(
        meta: _binding(pushedAt: _base, pulledAt: _base).encode(),
        localSection: 3,
        localAt: _base + 60 * _min,
      ),
      _Server(pageNum: 9, modifiedAt: _base + 120 * _min),
    );
    Future<KavitaSyncAction> dismiss(KavitaProgress _, ReaderPositionRow? _) =>
        Future<KavitaSyncAction>.value(KavitaSyncAction.none);

    test('没翻页就关书：关书补报的那一章不推', () async {
      final (EpubBookRow row, _Server server) = await arrange();
      final KavitaEpubSyncSession session = (await attach(
        row,
        server,
        prompt: dismiss,
      ))!;
      session.onPositionSaved(3); // 关书补报最后一章。
      await session.close();
      expect(server.pushedPages, isEmpty);
    });

    test('用户接着翻页：不是选择，本会话不推', () async {
      final (EpubBookRow row, _Server server) = await arrange();
      final KavitaEpubSyncSession session = (await attach(
        row,
        server,
        prompt: dismiss,
      ))!;
      session.onPositionSaved(3);
      session.onPositionSaved(4);
      session.onPositionSaved(3);
      await session.close();
      expect(server.pushedPages, isEmpty);
    });

    test('下次打开还会问', () async {
      final (EpubBookRow row, _Server server) = await arrange();
      await (await attach(row, server, prompt: dismiss))!.close();
      bool asked = false;
      final KavitaEpubSyncSession again = (await attach(
        (await db.getEpubBook('Book'))!,
        server,
        prompt: (KavitaProgress _, ReaderPositionRow? _) async {
          asked = true;
          return KavitaSyncAction.none;
        },
      ))!;
      await again.close();
      expect(asked, isTrue);
    });

    test('随后离线重开、接手待推页：校验后也不推', () async {
      final (EpubBookRow row, _Server server) = await arrange();
      await (await attach(row, server, prompt: dismiss))!.close();
      server.hang = Completer<void>();
      final KavitaEpubSyncSession again = (await attach(
        (await db.getEpubBook('Book'))!,
        server,
        pullTimeout: const Duration(milliseconds: 50),
      ))!;
      server.hang!.complete();
      server.hang = null;
      await again.close();
      expect(server.pushedPages, isEmpty);
    });
  });

  test('采用过服务器进度后，别的设备又翻回本机写过的那一章：不当成本机写的', () async {
    final EpubBookRow row = await insertBook(meta: _binding().encode());
    final _Server server = _Server();
    final KavitaEpubSyncSession first = (await attach(row, server))!;
    first.onPositionSaved(3);
    await first.close();
    await pumpEventQueue();
    // 别的设备读到第 9 章，本机采用。
    server
      ..pageNum = 9
      ..modifiedAt = _base + 510 * _min;
    final KavitaEpubSyncSession second = (await attach(
      (await db.getEpubBook('Book'))!,
      server,
      nowMs: _base + 520 * _min,
    ))!;
    await second.close();
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 9);
    // 别的设备翻回第 3 章；本机离线读到第 6 章，拉取又超时。
    server
      ..pageNum = 3
      ..modifiedAt = _base + 600 * _min
      ..hang = Completer<void>();
    await db.upsertReaderPosition(
      ReaderPositionsCompanion(
        bookUid: Value(row.uid),
        sectionIndex: const Value(6),
        normCharOffset: const Value(0),
        updatedAt: Value(_base + 610 * _min),
      ),
    );
    final KavitaEpubSyncSession third = (await attach(
      (await db.getEpubBook('Book'))!,
      server,
      pullTimeout: const Duration(milliseconds: 50),
      nowMs: _base + 620 * _min,
    ))!;
    server.hang!.complete();
    server.hang = null;
    await third.close();
    expect(server.pushedPages, <int>[3]);
  });

  test(
    'offline at open still yields a session and local pos is untouched',
    () async {
      final EpubBookRow row = await insertBook(
        meta: _binding().encode(),
        localSection: 5,
        localAt: _base,
      );
      final _Server server = _Server(offline: true);
      final KavitaEpubSyncSession? session = await attach(row, server);
      expect(session, isNotNull);
      expect((await db.getReaderPosition(row.uid))!.sectionIndex, 5);
      server.offline = false;
      server.pageNum = 0; // 服务器无记录：首次推送放行
      session!.onPositionSaved(6);
      await session.close();
      expect(server.pushedPages, <int>[6]);
    },
  );

  test(
    'reading pushes the last saved section on close and stamps binding',
    () async {
      final EpubBookRow row = await insertBook(meta: _binding().encode());
      final _Server server = _Server();
      final KavitaEpubSyncSession? session = await attach(row, server);
      session!.onPositionSaved(1);
      session.onPositionSaved(2);
      session.onPositionSaved(3);
      await session.close();
      expect(server.pushedPages, <int>[3]);
      // 记账是 fire-and-forget，等它落库。
      await untilRealAsync(
        () async =>
            KavitaBookBinding.tryParse(
              (await db.getEpubBook('Book'))!.sourceMetadata,
            )!.lastPushedPage ==
            3,
        what: 'the push was recorded',
      );
      final KavitaBookBinding b = KavitaBookBinding.tryParse(
        (await db.getEpubBook('Book'))!.sourceMetadata,
      )!;
      expect(b.lastPushedPage, 3);
      expect(b.lastPushedAt, isNotNull);
    },
  );

  test('旧推送挂住时重开、拉取又超时：没翻页也把本地页推上去', () async {
    final EpubBookRow row = await insertBook(meta: _binding().encode());
    final _Server server = _Server();
    final KavitaEpubSyncSession old = (await attach(row, server))!;
    server
      ..saveGate = Completer<void>()
      ..saveModifiedAt = _base + 600 * _min;
    old.onPositionSaved(5);
    await server.saveStarted.future;
    old.onPositionSaved(8);
    await db.upsertReaderPosition(
      ReaderPositionsCompanion(
        bookUid: Value(row.uid),
        sectionIndex: const Value(8),
        normCharOffset: const Value(0),
        updatedAt: Value(_base),
      ),
    );
    final Future<void> closing = old.close();

    server.hang = Completer<void>();
    final KavitaEpubSyncSession fresh = (await attach(
      (await db.getEpubBook('Book'))!,
      server,
      pullTimeout: const Duration(milliseconds: 50),
    ))!;
    server.hang!.complete();
    server.hang = null;
    server.saveGate!.complete();
    await closing;
    await fresh.close();
    expect(server.pushedPages, <int>[5, 8]);
  });

  test('拉取失败、服务器其实被别的设备推进过：本地页校验后不推', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 2).encode(),
      localSection: 5,
      localAt: _base + _min,
    );
    final _Server server = _Server(
      pageNum: 9,
      modifiedAt: _base + 60 * _min,
      hang: Completer<void>(),
    );
    final KavitaEpubSyncSession session = (await attach(
      row,
      server,
      pullTimeout: const Duration(milliseconds: 50),
    ))!;
    server.hang!.complete();
    server.hang = null;
    await session.close();
    expect(server.pushedPages, isEmpty);
  });

  // 路线图 #3722 c12 遗留：漫画开章已记住不可达服务器（manga-d11），EPUB 开书原来
  // 每次仍把拉取超时等满（开书恢复位置前 await，离线时每本书都卡 4 秒）。
  group('unreachable server is remembered for EPUB too', () {
    setUp(() => ErrorLogService.instance.clear());

    test('second open does not wait for the pull again', () async {
      final EpubBookRow row = await insertBook(
        meta: _binding(page: 5).encode(),
        localSection: 5,
      );
      final Completer<void> hang = Completer<void>();
      final _Server server = _Server(pageNum: 7, modifiedAt: _base, hang: hang);
      final KavitaEpubSyncSession? first = await attach(
        row,
        server,
        pullTimeout: const Duration(milliseconds: 100),
      );
      expect(first, isNotNull);
      await first!.close();
      expect(
        reachability.isUnreachable(
          'srv',
          server.api(),
          within: const Duration(seconds: 2),
        ),
        isTrue,
      );

      // 预算给到 1 分钟，服务器照样挂着——等的话这条用例必超时。
      final KavitaEpubSyncSession? second = await attach(
        row,
        server,
        pullTimeout: const Duration(minutes: 1),
      );
      expect(hang.isCompleted, isFalse, reason: 'returned without the server');
      expect(second, isNotNull);
      await pumpEventQueue();
      expect(server.progressCalls, 2, reason: 'the pull still goes out');
      expect((await db.getReaderPosition(row.uid))!.sectionIndex, 5);
      await second!.close();
      hang.complete();
    }, timeout: const Timeout(Duration(seconds: 20)));

    test('a failed push leaves one diagnostic instead of vanishing', () async {
      final EpubBookRow row = await insertBook(meta: _binding().encode());
      final _Server server = _Server();
      final KavitaEpubSyncSession? session = await attach(row, server);
      server.offline = true;
      session!.onPositionSaved(3);
      await session.close();
      expect(server.pushedPages, isEmpty);
      final List<ErrorLogEntry> push = ErrorLogService
          .instance
          .diagnosticEntries
          .where((ErrorLogEntry e) => e.source == 'KavitaEpubSync.push')
          .toList();
      expect(push, hasLength(1));
      expect(
        reachability.isUnreachable(
          'srv',
          server.api(),
          within: const Duration(seconds: 2),
        ),
        isTrue,
      );
    });
  });

  group('标已读后服务器进度 = 总页数（末页的下一页）', () {
    Future<KavitaSyncAction> mustNotAsk(
      KavitaProgress s,
      ReaderPositionRow? _,
    ) => fail('没有别的设备动过，不该弹冲突（服务器页 ${s.pageNum}）');

    /// 读完 12 章的书：推第 11 章 + 标已读，服务器停在 12，基线是 11。
    Future<(EpubBookRow, _Server)> finished() async {
      final EpubBookRow row = await insertBook(
        meta: _binding(pushedAt: _base, page: 10).encode(),
        localSection: 10,
      );
      final _Server server = _Server(
        pageNum: 10,
        modifiedAt: _base,
        infoPages: 12,
      );
      final KavitaEpubSyncSession session = (await attach(row, server))!;
      session.onPositionSaved(11);
      await session.close();
      await pumpEventQueue();
      expect(server.pageNum, 12);
      return ((await db.getEpubBook('Book'))!, server);
    }

    test('重读时打开的拉取超时、之后网络恢复：翻到的页照常推上去', () async {
      final (EpubBookRow row, _Server server) = await finished();
      final Completer<void> hang = Completer<void>();
      server.hang = hang;
      final KavitaEpubSyncSession session = (await attach(
        row,
        server,
        pullTimeout: const Duration(milliseconds: 50),
      ))!;
      server.hang = null;
      hang.complete();
      session.onPositionSaved(3);
      await session.close();
      expect(server.pushedPages, <int>[11, 3]);
      expect(server.pageNum, 3);
    });

    test('全程离线重读，联网后打开：直接推本地页，不弹假冲突', () async {
      final (EpubBookRow row, _Server server) = await finished();
      await db.upsertReaderPosition(
        ReaderPositionsCompanion(
          bookUid: Value(row.uid),
          sectionIndex: const Value(3),
          normCharOffset: const Value(0),
          updatedAt: Value(_base + 450 * _min),
        ),
      );
      final KavitaEpubSyncSession session = (await attach(
        row,
        server,
        prompt: mustNotAsk,
      ))!;
      await session.close();
      expect(server.pushedPages, <int>[11, 3]);
    });

    test('没有基线、本地也停在最后一章：两侧一致，记基线', () async {
      final EpubBookRow row = await insertBook(
        meta: _binding().encode(),
        localSection: 11,
      );
      final _Server server = _Server(
        pageNum: 12,
        modifiedAt: _base,
        infoPages: 12,
      );
      final KavitaEpubSyncSession session = (await attach(
        row,
        server,
        prompt: mustNotAsk,
      ))!;
      await session.close();
      expect(server.pushedPages, isEmpty);
      expect(
        KavitaBookBinding.tryParse(
          (await db.getEpubBook('Book'))!.sourceMetadata,
        )!.lastPushedPage,
        11,
      );
    });
  });

  test('打开时没拉到、之后才发现章数对不上：章号一次也不推，并告诉用户', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 2).encode(),
      localSection: 7,
    );
    final _Server server = _Server(offline: true, infoPages: 13);
    final List<(int, int)> mismatches = <(int, int)>[];
    final KavitaEpubSyncSession session = (await KavitaEpubSyncSession.attach(
      db: db,
      row: row,
      servers: <KavitaServerConfig>[_server()],
      apiFor: (KavitaServerConfig _) => server.api(),
      onSectionCountMismatch: (int s, int l) => mismatches.add((s, l)),
      reachability: reachability,
      debounce: const Duration(milliseconds: 20),
      nowMs: () => _base + 500 * _min,
    ))!;
    server.offline = false;
    session.onPositionSaved(8);
    await session.close();
    expect(server.pushedPages, isEmpty);
    expect(mismatches, <(int, int)>[(13, 12)]);
  });

  test('服务器被标未读、用户选保留本机：本机停在基线那一章也推上去', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 6).encode(),
      localSection: 6,
    );
    final _Server server = _Server(pageNum: 0, modifiedAt: _base + 60 * _min);
    final KavitaEpubSyncSession session = (await attach(
      row,
      server,
      prompt: (KavitaProgress _, ReaderPositionRow? _) async =>
          KavitaSyncAction.pushLocal,
    ))!;
    await session.close();
    expect(server.pushedPages, <int>[6]);
  });

  test('冲突没裁决、用户翻回基线那一章：同样不推', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 5).encode(),
      localSection: 7,
      localAt: _base + 30 * _min,
    );
    final _Server server = _Server(pageNum: 9, modifiedAt: _base + 60 * _min);
    final KavitaEpubSyncSession session = (await attach(
      row,
      server,
      prompt: (KavitaProgress _, ReaderPositionRow? _) async =>
          KavitaSyncAction.none,
    ))!;
    session.onPositionSaved(5);
    await session.close();
    expect(server.pushedPages, isEmpty);
  });

  test('推送的答复丢了：证明不了是本机写的，下次打开问用户，不静默覆盖', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 5).encode(),
      localSection: 5,
    );
    final _Server server = _Server(
      pageNum: 5,
      modifiedAt: _base,
      infoPages: 12,
    );
    int now = _base + 300 * _min;
    final KavitaEpubSyncSession first = (await attach(
      row,
      server,
      clock: () => now++,
    ))!;
    server.loseSaveResponse = true;
    first.onPositionSaved(9);
    await untilReal(() => server.pageNum == 9, what: 'the push arrived');
    server.offline = true;
    first.onPositionSaved(11);
    await first.close();
    await db.upsertReaderPosition(
      ReaderPositionsCompanion(
        bookUid: Value(row.uid),
        sectionIndex: const Value(11),
        normCharOffset: const Value(0),
        updatedAt: Value(_base + 450 * _min),
      ),
    );

    server
      ..offline = false
      ..loseSaveResponse = false;
    reachability = KavitaReachability();
    int? asked;
    final KavitaEpubSyncSession second = (await attach(
      (await db.getEpubBook('Book'))!,
      server,
      prompt: (KavitaProgress s, ReaderPositionRow? _) async {
        asked = s.pageNum;
        return KavitaSyncAction.none;
      },
    ))!;
    await second.close();
    expect(asked, 9);
    expect(server.pushedPages, <int>[9]);
  });

  test('联网打开、停在存档那一章就关书：补报不推，服务器不变', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 11).encode(),
      localSection: 11,
    );
    final _Server server = _Server(
      pageNum: 12,
      modifiedAt: _base,
      infoPages: 12,
    );
    final KavitaEpubSyncSession session = (await attach(row, server))!;
    session.onPositionSaved(11);
    await session.close();
    expect(server.writes, isEmpty);
    expect(server.pageNum, 12);
  });

  group('采用了服务器的章、有声书没能过来', () {
    late _Server server;
    late KavitaEpubSyncSession session;
    late EpubBookRow row;
    int asks = 0;
    KavitaSyncAction answer = KavitaSyncAction.none;

    Future<KavitaEpubSyncSession> open() async => (await attach(
      (await db.getEpubBook('Book'))!,
      server,
      prompt: (KavitaProgress _, ReaderPositionRow? _) async {
        asks++;
        return answer;
      },
    ))!;

    Future<void> save(int section) async {
      await db.upsertReaderPosition(
        ReaderPositionsCompanion(
          bookUid: Value<String>(row.uid),
          sectionIndex: Value<int>(section),
          normCharOffset: const Value<int>(10),
          charOffset: const Value<int>(1),
          updatedAt: Value<int>(_base + 500 * _min),
        ),
      );
      session.onPositionSaved(section);
    }

    setUp(() async {
      asks = 0;
      answer = KavitaSyncAction.none;
      row = await insertBook(
        meta: _binding(pushedAt: _base, page: 2).encode(),
        localSection: 2,
      );
      server = _Server(pageNum: 9, modifiedAt: _base, infoPages: 12);
      session = await open();
      expect(session.audioBehindSection, 9);
    });

    test('音频把正文带回旧章：先问，选本机才推', () async {
      answer = KavitaSyncAction.pushLocal;
      session.onAudioLed(4);
      await save(4);
      await untilReal(() => asks > 0, what: 'the user was asked');
      await untilReal(() => server.pageNum == 4, what: 'the ruling was pushed');
      await session.close();
      expect(server.pushedPages, <int>[4]);
    });

    test('音频带回旧章后直接关书：不推，下次打开问', () async {
      session.onAudioLed(4);
      await save(4);
      await session.close();
      expect(server.pushedPages, isEmpty);
      asks = 0;
      session = await open();
      await session.close();
      expect(asks, 1);
      expect(server.pushedPages, isEmpty);
    });

    test('用户自己从那里翻走：照常推，不问', () async {
      await save(10);
      await session.close();
      expect(asks, 0);
      expect(server.pushedPages, <int>[10]);
    });

    test('安置好就是一致的页：别的设备再往后读，下次直接采用', () async {
      await session.settleLanding();
      await session.close();
      server
        ..pageNum = 11
        ..modifiedAt = _base + _min;
      session = await open();
      expect((asks, session.audioBehindSection), (0, 11));
      await session.close();
      expect(server.pushedPages, isEmpty);
    });
  });

  test('服务器停在被并进后一章的单图片章：存的是后一章，重开不推、不问', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 1).encode(),
      localSection: 1,
    );
    final _Server server = _Server(
      pageNum: 3,
      modifiedAt: _base,
      infoPages: 12,
    );
    int hostOf(int section) => section == 3 ? 4 : section;
    bool asked = false;
    Future<KavitaEpubSyncSession> open() async => (await attach(
      (await db.getEpubBook('Book'))!,
      server,
      hostOf: hostOf,
      prompt: (KavitaProgress _, ReaderPositionRow? _) async {
        asked = true;
        return KavitaSyncAction.none;
      },
    ))!;
    for (int i = 0; i < 2; i++) {
      final KavitaEpubSyncSession session = await open();
      expect((await db.getReaderPosition(row.uid))!.sectionIndex, 4);
      session.onPositionSaved(4);
      await session.close();
    }
    expect((asked, server.pageNum, server.writes.isEmpty), (false, 3, true));
    server
      ..pageNum = 7
      ..modifiedAt = _base + _min;
    await (await open()).close();
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 7);
    expect(asked, isFalse);
  });

  test('停在被并进后一章的单图片章，后台清理缓存：不把同屏的后一章推上去', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 1).encode(),
      localSection: 1,
    );
    final _Server server = _Server(
      pageNum: 3,
      modifiedAt: _base,
      infoPages: 12,
    );
    final KavitaEpubSyncSession session = (await attach(
      row,
      server,
      hostOf: (int section) => section == 3 ? 4 : section,
    ))!;
    await session.close();
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 4);
    final Directory tmp = Directory.systemTemp.createTempSync('kavita_epub_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    await KavitaBookService(
      db: db,
      tempRoot: tmp,
      deleteBook: (String key) async => await db.deleteEpubBook(key) > 0,
      hasCustomization: (String _) => false,
      compactDatabase: () async => 0,
      apiFor: (String _) => server.api(),
    ).clearCache();
    expect(server.writes, isEmpty);
    expect(server.pageNum, 3);
    expect(await db.getEpubBook('Book'), isNull, reason: '没有独有的进度，照常清掉');
  });
}
