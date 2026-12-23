import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/aggregate_snapshot.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart';
import 'package:fushi_engine/sync/aggregate_wire_codec.dart';
import 'package:test/test.dart';

// 互联聚合同步的收敛性：
//  * 上行只含 host 缺的行；一轮之后双方内容不再变化，就不再 PUT、不再写库；
//  * 「内容不逐条相等但 host 写不下任何东西」的几种常态（本机墓碑压制的行、同戳平手、
//    Profile 名落地后改名、身份 / 时间戳旁注不同）也算收敛；
//  * 丢不掉数据：旧 host、墓碑、同步途中两端各自又写、PUT 失败重试；
//  * 落地是一个事务，语句条数与行数无关。

const String _day = '2026-08-29';

/// 数语句（批量里的每条语句算一条）与提交；[failOn] 命中的写语句抛错。
class _Sql extends QueryInterceptor {
  int statements = 0;
  int writes = 0;
  int commits = 0;
  String? failOn;

  void reset() => statements = writes = commits = 0;

  void _write(String sql) {
    statements++;
    writes++;
    final String? needle = failOn;
    if (needle != null && sql.contains(needle)) {
      throw StateError('injected: $needle');
    }
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor e,
    String s,
    List<Object?> a,
  ) {
    statements++;
    return e.runSelect(s, a);
  }

  @override
  Future<int> runInsert(QueryExecutor e, String s, List<Object?> a) {
    _write(s);
    return e.runInsert(s, a);
  }

  @override
  Future<int> runUpdate(QueryExecutor e, String s, List<Object?> a) {
    _write(s);
    return e.runUpdate(s, a);
  }

  @override
  Future<int> runDelete(QueryExecutor e, String s, List<Object?> a) {
    _write(s);
    return e.runDelete(s, a);
  }

  @override
  Future<void> runBatched(QueryExecutor e, BatchedStatements b) {
    b.statements.forEach(_write);
    return e.runBatched(b);
  }

  /// 最外层事务；嵌套事务只是 savepoint，不落盘。
  final Set<TransactionExecutor> _outermost =
      Set<TransactionExecutor>.identity();

  @override
  TransactionExecutor beginTransaction(QueryExecutor parent) {
    final TransactionExecutor tx = parent.beginTransaction();
    if (parent is! TransactionExecutor) _outermost.add(tx);
    return tx;
  }

  @override
  Future<void> commitTransaction(TransactionExecutor inner) {
    if (_outermost.remove(inner)) commits++;
    return inner.send();
  }
}

Future<(FushiDatabase, _Sql)> _open(String profile) async {
  final _Sql sql = _Sql();
  final FushiDatabase db = FushiDatabase.forTesting(
    DatabaseConnection(NativeDatabase.memory().interceptWith(sql)),
  );
  addTearDown(db.close);
  final int id = await db.insertProfile(
    ProfilesCompanion.insert(name: profile, createdAt: 1, updatedAt: 1),
  );
  await db.setPref(kActiveProfileIdPrefKey, id.toString());
  sql.reset();
  return (db, sql);
}

Future<void> _reading(FushiDatabase db, String title, int chars) =>
    db.setReadingStatistic(
      ReadingStatisticsCompanion.insert(
        title: title,
        dateKey: _day,
        charactersRead: chars,
        readingTimeMs: chars * 10,
        lastStatisticModified: chars,
      ),
    );

Future<void> _segment(FushiDatabase db, String uid, {int at = 1000}) =>
    db.upsertStudySegment(
      StudySegmentsCompanion.insert(
        uid: uid,
        deviceId: 'dev',
        mediaKind: kActivityMediaVideo,
        mediaKey: 'v-$uid',
        title: 'T',
        startAt: at,
        endAt: at + 100,
        dateKey: _day,
        hour: 12,
        durationMs: const Value<int>(60000),
        updatedAt: at + 100,
      ),
    );

Future<void> _word(FushiDatabase db, String expression, String glossary) =>
    db.addFavoriteWord(
      expression: expression,
      reading: 'r',
      glossary: glossary,
      sourceType: 'book',
      dateKey: _day,
    );

Future<Map<String, int>> _chars(FushiDatabase db) async => <String, int>{
  for (final ReadingStatisticRow r in await db.getAllReadingStatistics())
    r.title: r.charactersRead,
};

/// 一轮同步；返回 PUT 出去的快照（没 PUT 为 null）。host 侧就是真折叠。
Future<AggregateSnapshot?> _round(
  FushiDatabase client,
  FushiDatabase host, {
  Map<String, Object?> Function(Map<String, Object?> json)? hostWire,
  Future<void> Function()? afterFetch,
  Future<void> Function()? beforeHostFold,
  bool failPut = false,
  bool shareWebHistory = false,
}) async {
  final AggregateSyncService hostService = AggregateSyncService(host);
  AggregateSnapshot? pushed;
  await AggregateSyncService(client).syncOverClient(
    shareWebHistory: shareWebHistory,
    fetchRemote: ({String? ifNoneMatch}) async {
      final Map<String, Object?> json =
          (await hostService.materializeLocalSnapshot()).toJson();
      await afterFetch?.call();
      return AggregateRemoteSnapshot(
        encodeAggregateWireJson(hostWire?.call(json) ?? json),
      );
    },
    pushMerged: (Uint8List body, {String? heldEtag}) async {
      if (failPut) throw StateError('PUT failed');
      pushed = decodeAggregateWireSnapshot(body);
      await beforeHostFold?.call();
      await hostService.foldIntoLocal(pushed!);
      return null;
    },
  );
  return pushed;
}

int _rows(AggregateSnapshot s) => <int>[
  for (final Object? v in s.toJson().values)
    if (v is List) v.length,
].fold<int>(0, (int a, int b) => a + b);

void main() {
  test('上行只含 host 缺的行；下一轮不 PUT、两端都零写入', () async {
    final (FushiDatabase client, _Sql clientSql) = await _open('P');
    final (FushiDatabase host, _Sql hostSql) = await _open('P');
    for (final FushiDatabase db in <FushiDatabase>[client, host]) {
      for (int i = 0; i < 10; i++) {
        await _reading(db, 'shared$i', 100);
        await _segment(db, 'shared$i');
      }
    }
    await _reading(client, 'mine', 7);
    await _segment(client, 'mine');
    await _reading(host, 'theirs', 9);

    final AggregateSnapshot? pushed = await _round(client, host);
    expect(pushed!.readingStats.single.title, 'mine');
    expect(pushed.studySegments.single.uid, 'mine');
    expect(_rows(pushed), 2);
    expect(await _chars(client), await _chars(host));
    expect((await host.getStudySegments(allProfiles: true)).length, 11);

    clientSql.reset();
    hostSql.reset();
    expect(await _round(client, host), isNull);
    expect(clientSql.writes, 0);
    expect(hostSql.writes, 0);

    // 收敛之后任一端再有变化，下一轮照样传过去。
    await _reading(client, 'mine', 8);
    await _reading(host, 'theirs', 10);
    expect(_rows((await _round(client, host))!), 1);
    expect((await _chars(host))['mine'], 8);
    expect((await _chars(client))['theirs'], 10);
  });

  test('host 写不下任何东西的差异不算缺：统计墓碑、平手、Profile 名、身份旁注', () async {
    final (FushiDatabase client, _Sql _) = await _open('Client');
    final (FushiDatabase host, _Sql _) = await _open('Host');
    // ① 本机删了这本书的统计，host 仍留着（统计墓碑不上 wire）。
    await _reading(client, 'deleted', 5);
    await client.deleteReadingStatisticsForTitle('deleted');
    await _reading(host, 'deleted', 5);
    // ② 同一个词两端各自收藏，释义 / 收藏时刻不同。
    await _word(client, 'w', 'client gloss');
    await _word(host, 'w', 'host gloss');
    // ③ 同一段在两端归属不同名字的 Profile。
    await _segment(client, 'seg');
    await _segment(host, 'seg');
    // ④ 计数相同、身份旁注不同。
    for (final (FushiDatabase db, String key) in <(FushiDatabase, String)>[
      (client, 'client-key'),
      (host, 'host-key'),
    ]) {
      await db.setLookupCount(
        bookKey: key,
        title: 'T',
        sourceType: 'book',
        dateKey: _day,
        count: 3,
      );
    }
    // ⑤ 观看量相同、修改时刻不同。
    for (final (FushiDatabase db, int at) in <(FushiDatabase, int)>[
      (client, 20),
      (host, 10),
    ]) {
      await db.setVideoWatchStatistic(
        VideoWatchStatisticsCompanion.insert(
          title: 'V',
          dateKey: _day,
          subtitleChars: 1,
          watchTimeMs: 1,
          lastModified: at,
        ),
      );
    }

    expect(await _round(client, host), isNull);
    expect(await _chars(client), isEmpty);
    expect(await _chars(host), <String, int>{'deleted': 5});
    expect((await host.getAllFavoriteWords()).single.glossary, 'host gloss');
    expect(
      (await client.getAllFavoriteWords()).single.glossary,
      'client gloss',
    );
  });

  test('浏览历史同刻不同标题（一端没拿到标题）：标题传到对端，下一轮不再 PUT', () async {
    final (FushiDatabase client, _Sql clientSql) = await _open('P');
    final (FushiDatabase host, _Sql _) = await _open('P');
    const String toHost = 'https://to-host/';
    const String toClient = 'https://to-client/';
    for (final (FushiDatabase db, String url, String title)
        in <(FushiDatabase, String, String)>[
          (client, toHost, 'Title'),
          (host, toHost, ''),
          (client, toClient, ''),
          (host, toClient, 'Title'),
        ]) {
      await db.mergeWebBrowserHistoryEntry(
        url: url,
        title: title,
        lastVisitedAt: 1000,
        visitCount: 1,
      );
    }
    final AggregateSnapshot? pushed = await _round(
      client,
      host,
      shareWebHistory: true,
    );
    expect(pushed!.webHistory.single.url, toHost);
    for (final FushiDatabase db in <FushiDatabase>[client, host]) {
      expect(
        <String>[
          for (final WebBrowserHistoryRow r in await db.getWebBrowserHistory())
            r.title,
        ],
        <String>['Title', 'Title'],
      );
    }
    clientSql.reset();
    expect(await _round(client, host, shareWebHistory: true), isNull);
    expect(clientSql.writes, 0);
  });

  test('旧 host（快照没有段 / 墓碑 / 浏览器家族）：该族照推，别的族不陪跑', () async {
    final (FushiDatabase client, _Sql _) = await _open('P');
    final (FushiDatabase host, _Sql _) = await _open('P');
    for (final FushiDatabase db in <FushiDatabase>[client, host]) {
      await _reading(db, 'shared', 100);
    }
    await _segment(client, 'mine');
    Map<String, Object?> legacy(Map<String, Object?> json) => json
      ..removeWhere(
        (String key, Object? _) =>
            key.startsWith('studySegment') ||
            key.startsWith('web') ||
            key.endsWith('Tombstones'),
      );
    final AggregateSnapshot? pushed = await _round(
      client,
      host,
      hostWire: legacy,
    );
    expect(pushed!.studySegments.single.uid, 'mine');
    expect(_rows(pushed), 1);
    // host 随后升级（同一个库、快照带上段）：已收下的不再重推。
    expect(await _round(client, host), isNull);
  });

  test('取消收藏传到 host 并收敛；host 之后重收藏能压过墓碑传回来', () async {
    final (FushiDatabase client, _Sql _) = await _open('P');
    final (FushiDatabase host, _Sql _) = await _open('P');
    await _word(client, 'w', 'g');
    await _word(host, 'w', 'g');
    await _word(host, 'keep', 'g');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await client.removeFavoriteWord(
      expression: 'w',
      reading: 'r',
      sourceType: 'book',
    );

    final AggregateSnapshot? pushed = await _round(client, host);
    expect(pushed!.favoriteWords, isEmpty);
    expect(pushed.favoriteWordTombstones, hasLength(1));
    expect((await host.getAllFavoriteWords()).single.expression, 'keep');
    expect(await _round(client, host), isNull);

    await Future<void>.delayed(const Duration(milliseconds: 5));
    await _word(host, 'w', 'again');
    await _round(client, host);
    expect(
      <String>{
        for (final FavoriteWordRow r in await client.getAllFavoriteWords())
          r.expression,
      },
      <String>{'w', 'keep'},
    );
    expect(await _round(client, host), isNull);
  });

  test('同步途中两端各自又有写入：谁都不缩小，下一轮补齐', () async {
    final (FushiDatabase client, _Sql _) = await _open('P');
    final (FushiDatabase host, _Sql _) = await _open('P');
    await _reading(client, 'a', 50);
    await _reading(client, 'b', 10);
    await _reading(host, 'a', 10);
    await _reading(host, 'b', 50);

    await _round(
      client,
      host,
      // host 快照已取走之后，本机又读了更多。
      afterFetch: () async {
        await _reading(client, 'b', 80);
        await _segment(client, 'during');
      },
      // 差集已算好、host 落库之前，host 本机又读了更多。
      beforeHostFold: () => _reading(host, 'a', 90),
    );
    expect(await _chars(client), <String, int>{'a': 50, 'b': 80});
    expect((await _chars(host))['a'], 90);

    await _round(client, host);
    expect(await _chars(client), <String, int>{'a': 90, 'b': 80});
    expect(await _chars(host), <String, int>{'a': 90, 'b': 80});
    expect(
      (await host.getStudySegments(allProfiles: true)).single.uid,
      'during',
    );
    expect(await _round(client, host), isNull);
  });

  test('组装之后、落库之前本机写进的更大值不被旧快照盖回去', () async {
    final (FushiDatabase db, _Sql _) = await _open('P');
    final AggregateSyncService svc = AggregateSyncService(db);
    await _reading(db, 'a', 50);
    await db.setMiningCount(sourceType: 'book', dateKey: _day, count: 5);
    await db.setVideoHourlyLog(dateKey: _day, hour: 1, watchTimeMs: 5);
    final AggregateSnapshot stale = await svc.materializeLocalSnapshot();
    await _reading(db, 'a', 70);
    await db.setMiningCount(sourceType: 'book', dateKey: _day, count: 9);
    await db.setVideoHourlyLog(dateKey: _day, hour: 1, watchTimeMs: 9);
    await svc.applySnapshotToLocal(stale);
    final AggregateSnapshot now = await svc.materializeLocalSnapshot();
    expect(now.readingStats.single.charactersRead, 70);
    expect(now.miningStats.single.count, 9);
    expect(now.videoHourly.single.durationMs, 9);
  });

  test('PUT 失败：不留状态，下一轮推的仍是同一份差集', () async {
    final (FushiDatabase client, _Sql _) = await _open('P');
    final (FushiDatabase host, _Sql _) = await _open('P');
    await _reading(client, 'mine', 7);
    await _reading(host, 'theirs', 9);
    await expectLater(_round(client, host, failPut: true), throwsStateError);
    expect((await _chars(host)).keys, <String>['theirs']);
    // 下行已经落地（与上行各自独立）。
    expect((await _chars(client)).keys, unorderedEquals(['mine', 'theirs']));
    final AggregateSnapshot? pushed = await _round(client, host);
    expect(pushed!.readingStats.single.title, 'mine');
    expect(await _chars(host), await _chars(client));
  });

  group('落地', () {
    Future<AggregateSnapshot> snapshotOf(int rows) async {
      final (FushiDatabase src, _Sql _) = await _open('P');
      for (int i = 0; i < rows; i++) {
        await _reading(src, 'b$i', i + 1);
        await _segment(src, 's$i');
        await _word(src, 'w$i', 'g');
        await src.setMiningCount(
          sourceType: 'book',
          dateKey: 'd$i',
          count: i + 1,
        );
        await src.setLookupCount(
          title: 'b$i',
          sourceType: 'book',
          dateKey: _day,
          count: i + 1,
        );
        await src.setVideoWatchStatistic(
          VideoWatchStatisticsCompanion.insert(
            title: 'v$i',
            dateKey: _day,
            subtitleChars: 1,
            watchTimeMs: i + 1,
            lastModified: 1,
          ),
        );
        await src.setReadingHourlyLog(
          dateKey: 'd$i',
          hour: 1,
          readingTimeMs: i + 1,
          format: 'epub',
        );
        await src.setVideoHourlyLog(dateKey: 'd$i', hour: 1, watchTimeMs: 1);
        await src.upsertStudySegmentTombstone(
          mediaKind: kActivityMediaVideo,
          mediaKey: 'gone$i',
          deletedAt: 5,
        );
      }
      return AggregateSyncService(src).materializeLocalSnapshot();
    }

    test('首次落地只提交一次，语句条数与行数无关', () async {
      final List<int> counts = <int>[];
      for (final int rows in <int>[3, 60]) {
        final AggregateSnapshot incoming = await snapshotOf(rows);
        final (FushiDatabase db, _Sql sql) = await _open('P');
        await AggregateSyncService(db).applySnapshotToLocal(incoming);
        expect(sql.commits, 1);
        counts.add(sql.statements);
        final AggregateSnapshot landed = await AggregateSyncService(
          db,
        ).materializeLocalSnapshot();
        expect(
          AggregateSyncService.localDelta(
            AggregateSyncService.mergeSnapshots(landed, incoming),
            landed,
          ),
          isNull,
        );
        expect(landed.studySegments, hasLength(rows));
        expect(landed.favoriteWords, hasLength(rows));
      }
      expect(counts[1], counts[0]);
    });

    test('中途失败整体回滚，重试后完整落地', () async {
      final AggregateSnapshot incoming = await snapshotOf(4);
      final (FushiDatabase db, _Sql sql) = await _open('P');
      final AggregateSyncService svc = AggregateSyncService(db);
      await _reading(db, 'b0', 999);
      sql.failOn = '"favorite_words"';
      await expectLater(svc.applySnapshotToLocal(incoming), throwsStateError);
      expect(await _chars(db), <String, int>{'b0': 999});
      expect(await db.getStudySegments(allProfiles: true), isEmpty);
      expect(await db.getStudySegmentTombstones(), isEmpty);

      sql.failOn = null;
      await svc.foldIntoLocal(incoming);
      expect((await _chars(db))['b0'], 999);
      expect(await _chars(db), hasLength(4));
      expect(await db.getAllFavoriteWords(), hasLength(4));
    });
  });
}
