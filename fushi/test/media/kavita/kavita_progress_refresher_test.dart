import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/kavita/kavita_book_binding.dart';
import 'package:fushi/src/media/kavita/kavita_open_books.dart';
import 'package:fushi/src/media/kavita/kavita_progress_refresher.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/media/remote_progress_ownership.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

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
    this.onPull,
  });

  /// 拉进度时的插队写入（模拟拉取期间阅读器 / 互联对端落地的本地进度）。
  final Future<void> Function()? onPull;

  int pageNum;
  int? modifiedAt;
  bool offline;

  /// `Reader/chapter-info` 报的页数；null = 该接口不可用（旧行为：放行）。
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
        await onPull?.call();
        return http.Response(
          jsonEncode(<String, Object?>{
            'chapterId': 43011,
            'pageNum': pageNum,
            if (modifiedAt != null)
              'lastModifiedUtc': DateTime.fromMillisecondsSinceEpoch(
                modifiedAt!,
                isUtc: true,
              ).toIso8601String(),
          }),
          200,
        );
      }
      if (r.url.path == '/api/Reader/chapter-info' && infoPages != null) {
        return http.Response(
          jsonEncode(<String, Object?>{'pages': infoPages}),
          200,
        );
      }
      writes.add(r);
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
  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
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

  int clock = _base + 500 * _min;
  KavitaProgressRefresher refresher() =>
      KavitaProgressRefresher(nowMs: () => clock);

  Future<int> run(
    KavitaProgressRefresher r,
    _Server server, {
    bool force = false,
    List<KavitaServerConfig>? servers,
  }) => r.refresh(
    db: db,
    servers: servers ?? <KavitaServerConfig>[_server()],
    apiFor: (KavitaServerConfig _) => server.api(),
    force: force,
  );

  test('server moved since last sync: adopts page and records pull', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 3).encode(),
      localSection: 3,
    );
    final _Server server = _Server(pageNum: 9, modifiedAt: _base + 60 * _min);
    expect(await run(refresher(), server), 1);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 9);
    final String meta = (await db.getEpubBook('Book'))!.sourceMetadata!;
    expect(meta, contains('lastPulledAt'));
    expect(server.pushedPages, isEmpty);
  });

  test('conflict (both moved) is left untouched', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 3).encode(),
      localSection: 5,
      localAt: _base + 30 * _min,
    );
    final _Server server = _Server(pageNum: 9, modifiedAt: _base + 60 * _min);
    expect(await run(refresher(), server), 0);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 5);
  });

  test('服务器停在本机自己写的页（答复丢了）、本地又翻回基线：不拿它盖本地', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 3).encode(),
      localSection: 3,
    );
    final _Server server = _Server(pageNum: 9, modifiedAt: _base + 60 * _min);
    RemoteProgressOwnership.join(
      server.api(),
      43011,
    ).noteWritten(9, _base + 60 * _min);
    expect(await run(refresher(), server), 0);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 3);
  });

  test('server reset to page 0 is a conflict, not adopted', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 6).encode(),
      localSection: 6,
    );
    final _Server server = _Server(pageNum: 0, modifiedAt: _base + 60 * _min);
    expect(await run(refresher(), server), 0);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 6);
  });

  test('spine count mismatch is skipped', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 3).encode(),
      localSection: 3,
    );
    final _Server server = _Server(
      pageNum: 9,
      modifiedAt: _base + 60 * _min,
      infoPages: 13,
    );
    expect(await run(refresher(), server), 0);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 3);
  });

  test('offline is a silent no-op', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 3).encode(),
      localSection: 3,
    );
    final _Server server = _Server(offline: true);
    expect(await run(refresher(), server), 0);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 3);
  });

  test('plain books and missing servers are ignored', () async {
    await insertBook(localSection: 2);
    final _Server server = _Server(pageNum: 9, modifiedAt: _base + 60 * _min);
    expect(await run(refresher(), server), 0);
    await db.deleteEpubBook('Book');
    await insertBook(meta: _binding().encode());
    expect(await run(refresher(), server, servers: <KavitaServerConfig>[]), 0);
  });

  test('throttled within the interval, runs again after it', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 3).encode(),
      localSection: 3,
    );
    final KavitaProgressRefresher r = refresher();
    final _Server stale = _Server(pageNum: 3, modifiedAt: _base);
    expect(await run(r, stale), 0);
    final _Server moved = _Server(pageNum: 9, modifiedAt: _base + 60 * _min);
    clock += _min;
    expect(await run(r, moved), 0, reason: 'inside 3 minute window');
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 3);
    clock += 5 * _min;
    expect(await run(r, moved), 1);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 9);
  });

  test('adopted position carries the server progress time, not local now, '
      'so the recent-reading order is not disturbed', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 3).encode(),
      localSection: 3,
    );
    // 另一本本机书在服务器那次进度之后读过：它应仍排在 Kavita 书前面。
    final int serverAt = _base + 60 * _min;
    final int otherAt = _base + 90 * _min;
    await db.upsertReaderPosition(
      ReaderPositionsCompanion(
        bookUid: const Value('other-uid'),
        sectionIndex: const Value(1),
        normCharOffset: const Value(0),
        updatedAt: Value(otherAt),
      ),
    );
    final _Server server = _Server(pageNum: 9, modifiedAt: serverAt);
    expect(await run(refresher(), server), 1);
    final ReaderPositionRow adopted = (await db.getReaderPosition(row.uid))!;
    expect(adopted.sectionIndex, 9);
    expect(adopted.updatedAt, serverAt, reason: 'not the local clock');
    expect(adopted.updatedAt, lessThan(clock));
    final List<ReaderPositionRow> recent = (await db.getAllReaderPositions())
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    expect(recent.first.bookUid, 'other-uid');
    // 互联同步按 updatedAt 后写者赢：别的设备在服务器那次之后的真实进度
    // （serverAt < peerAt < 本机现在）仍然更新，不会被这次后台采用压过。
    final int peerAt = _base + 120 * _min;
    expect(peerAt, greaterThan(adopted.updatedAt));
  });

  test('server time older than the local row: stamp is local + 1', () async {
    // 页基线判定采用服务器（本地停在基线页，只是章内滚动刷新了时间），服务器时刻
    // 反而更早：只让新行严格新于旧行，不往前跳到本机现在。
    final int localAt = _base + 200 * _min;
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 3).encode(),
      localSection: 3,
      localAt: localAt,
    );
    final _Server server = _Server(pageNum: 9, modifiedAt: _base + 60 * _min);
    expect(await run(refresher(), server), 1);
    final ReaderPositionRow adopted = (await db.getReaderPosition(row.uid))!;
    expect(adopted.sectionIndex, 9);
    expect(adopted.updatedAt, localAt + 1);
  });

  test(
    'a local write landing during the pull wins over the stale decision',
    () async {
      final EpubBookRow row = await insertBook(
        meta: _binding(pushedAt: _base, page: 3).encode(),
        localSection: 3,
      );
      final int laterLocal = _base + 400 * _min;
      final _Server server = _Server(
        pageNum: 9,
        modifiedAt: _base + 60 * _min,
        onPull: () => db.upsertReaderPosition(
          ReaderPositionsCompanion(
            bookUid: Value(row.uid),
            sectionIndex: const Value(5),
            normCharOffset: const Value(0),
            updatedAt: Value(laterLocal),
          ),
        ),
      );
      // 锁内按最新本地（5 页、已离开基线 3）重新决策 = 两侧都动过 → 不采用。
      expect(await run(refresher(), server), 0);
      final ReaderPositionRow local = (await db.getReaderPosition(row.uid))!;
      expect(local.sectionIndex, 5);
      expect(local.updatedAt, laterLocal);
    },
  );

  test('book open in the reader is never rewritten by the refresher', () async {
    final EpubBookRow row = await insertBook(
      meta: _binding(pushedAt: _base, page: 3).encode(),
      localSection: 3,
    );
    final _Server server = _Server(pageNum: 9, modifiedAt: _base + 60 * _min);
    KavitaOpenBooks.opened('Book');
    try {
      expect(await run(refresher(), server, force: true), 0);
      expect((await db.getReaderPosition(row.uid))!.sectionIndex, 3);
    } finally {
      KavitaOpenBooks.closed('Book');
    }
    expect(await run(refresher(), server, force: true), 1);
    expect((await db.getReaderPosition(row.uid))!.sectionIndex, 9);
  });
}
