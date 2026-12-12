import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';

/// v54 游玩会话表的聚合查询。
///
/// 这几个 GROUP BY 是**刻意用来取代上游 ReinaManager 的 `game_statistics` 投影表**的
/// （设计取舍见 `docs/design/galgame-library-reina-parity.md` §1.4）：没有投影就没有
/// 「投影与事实表不一致」的一整类 bug，代价只是每次现算。所以这些聚合的正确性就是
/// 全部统计 UI 的正确性，必须钉死。
void main() {
  Future<FushiDatabase> openDb() async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    return db;
  }

  /// [day]（本地 `yyyy-MM-dd`）正午起 [offsetMs] 毫秒的时刻。会话行的日键由 DB 按
  /// endMs 派生（统计日），要落在哪天就把时刻放在那天。
  int at(String day, [int offsetMs = 0]) =>
      DateTime.parse('${day}T12:00:00').millisecondsSinceEpoch + offsetMs;

  Future<void> addGame(FushiDatabase db, String id) => db.upsertGalgame(
    GalgamesCompanion.insert(
      id: id,
      name: id,
      exePath: rootRegistry.toStored('/games/$id/$id.exe'),
      workdir: rootRegistry.toStored('/games/$id'),
      addedAt: 0,
    ),
  );

  Future<void> addSession(
    FushiDatabase db,
    String gameId, {
    required int startMs,
    required int endMs,
    required int durationSeconds,
  }) => db.insertGalgameSession(
    gameId: gameId,
    startMs: startMs,
    endMs: endMs,
    durationSeconds: durationSeconds,
  );

  test('getGalgamePlayTotals：按游戏聚合总时长/次数/最后游玩', () async {
    final FushiDatabase db = await openDb();
    await addGame(db, 'a');
    await addGame(db, 'b');
    await addGame(db, 'c'); // 一次都没玩过

    await addSession(
      db,
      'a',
      startMs: 1000,
      endMs: 601000,
      durationSeconds: 600,
    );
    await addSession(
      db,
      'a',
      startMs: 700000,
      endMs: 1000000,
      durationSeconds: 300,
    );
    await addSession(db, 'b', startMs: 5000, endMs: 65000, durationSeconds: 60);

    final Map<String, (int, int, int)> totals = await db.getGalgamePlayTotals();

    expect(totals['a']?.$1, 900); // 600 + 300 秒
    expect(totals['a']?.$2, 2); // 两次会话
    expect(totals['a']?.$3, 1000000); // MAX(end_ms)

    expect(totals['b']?.$1, 60);
    expect(totals['b']?.$2, 1);
    expect(totals['b']?.$3, 65000);

    // 没玩过的游戏根本不出现在结果里——消费方按 null 回落成 0，别指望有零值行。
    expect(totals.containsKey('c'), isFalse);
  });

  test('getGalgamePlayTotals：空表返回空 map 而不是抛异常', () async {
    final FushiDatabase db = await openDb();
    expect(await db.getGalgamePlayTotals(), isEmpty);
  });

  test('getGalgameDailySeconds：按天聚合且闭区间过滤', () async {
    final FushiDatabase db = await openDb();
    await addGame(db, 'a');
    await addGame(db, 'b');

    // 同一天两段，应合并。
    await addSession(
      db,
      'a',
      startMs: at('2026-07-20', 1),
      endMs: at('2026-07-20', 2),
      durationSeconds: 100,
    );
    await addSession(
      db,
      'a',
      startMs: at('2026-07-20', 3),
      endMs: at('2026-07-20', 4),
      durationSeconds: 200,
    );
    await addSession(
      db,
      'a',
      startMs: at('2026-07-22', 5),
      endMs: at('2026-07-22', 6),
      durationSeconds: 50,
    );
    // 区间外。
    await addSession(
      db,
      'a',
      startMs: at('2026-07-25', 7),
      endMs: at('2026-07-25', 8),
      durationSeconds: 999,
    );
    // 别的游戏，不该混进来。
    await addSession(
      db,
      'b',
      startMs: at('2026-07-20', 9),
      endMs: at('2026-07-20', 10),
      durationSeconds: 777,
    );

    final Map<String, int> daily = await db.getGalgameDailySeconds(
      'a',
      fromDateKey: '2026-07-20',
      toDateKey: '2026-07-22',
    );

    expect(daily, <String, int>{'2026-07-20': 300, '2026-07-22': 50});
    // 边界是闭区间：起止当天都算在内。
    expect(daily.containsKey('2026-07-25'), isFalse);
  });

  test('getGalgameDailySeconds：边界日包含在闭区间内', () async {
    final FushiDatabase db = await openDb();
    await addGame(db, 'a');
    await addSession(
      db,
      'a',
      startMs: at('2026-07-01', 1),
      endMs: at('2026-07-01', 2),
      durationSeconds: 10,
    );
    await addSession(
      db,
      'a',
      startMs: at('2026-07-31', 3),
      endMs: at('2026-07-31', 4),
      durationSeconds: 20,
    );

    final Map<String, int> daily = await db.getGalgameDailySeconds(
      'a',
      fromDateKey: '2026-07-01',
      toDateKey: '2026-07-31',
    );
    expect(daily, <String, int>{'2026-07-01': 10, '2026-07-31': 20});
  });

  // BUG-5700：游玩会话 / 活动行的日键由 DB 层按时刻派生成统计日（跟随重置整点），
  // 与学习段同一语义；此前调用方按日历日自算，重置整点不为 0 时凌晨的游玩落到
  // 日历「今天」，而同一次游玩的 hook 字数段在统计「昨天」。
  group('日键 = 时刻所属的统计日（BUG-5700）', () {
    // 写入侧历法现读激活配置的偏好表（resolveActiveStatCalendar），不经进程级静态量。
    Future<FushiDatabase> openDb4() async {
      final FushiDatabase db = await openDb();
      await db.setPref(kStatDayResetHourPrefKey, PrefCodec.encode(4));
      return db;
    }

    test('insertGalgameSession：凌晨 02:30 结束的会话记到前一个统计日', () async {
      final FushiDatabase db = await openDb4();
      await addGame(db, 'a');
      final int endMs = DateTime(2026, 9, 15, 2, 30).millisecondsSinceEpoch;
      await addSession(
        db,
        'a',
        startMs: endMs - 600000,
        endMs: endMs,
        durationSeconds: 600,
      );
      expect((await db.getGalgameSessions('a')).single.dateKey, '2026-09-14');
      expect(await db.getGalgameDailySecondsByGame(), <(String, String, int)>[
        ('a', '2026-09-14', 600),
      ]);
    });

    test('updateStudySession：改起止后骨架行日键按新结束时刻重派生', () async {
      final FushiDatabase db = await openDb4();
      await addGame(db, 'a');
      final int endMs = DateTime(2026, 9, 15, 12).millisecondsSinceEpoch;
      await addSession(
        db,
        'a',
        startMs: endMs - 600000,
        endMs: endMs,
        durationSeconds: 600,
      );
      final GalgameSessionRow row = (await db.getGalgameSessions('a')).single;
      expect(row.dateKey, '2026-09-15');
      final int movedEnd = DateTime(2026, 9, 20, 3).millisecondsSinceEpoch;
      await db.updateStudySession(
        segments: const <StudySegmentsCompanion>[],
        gameSessionId: row.id,
        gameStartMs: movedEnd - 600000,
        gameEndMs: movedEnd,
      );
      expect((await db.getGalgameSessions('a')).single.dateKey, '2026-09-19');
    });

    test('addActivityEvent：日键按 timestampMs 所属统计日派生', () async {
      final FushiDatabase db = await openDb4();
      await db.addActivityEvent(
        eventType: kActivityAdded,
        mediaType: kActivityMediaBook,
        title: 'b',
        timestampMs: DateTime(2026, 9, 15, 3, 59).millisecondsSinceEpoch,
      );
      await db.addActivityEvent(
        eventType: kActivityAdded,
        mediaType: kActivityMediaBook,
        title: 'c',
        timestampMs: DateTime(2026, 9, 15, 4).millisecondsSinceEpoch,
      );
      final Map<String, String> byTitle = <String, String>{
        for (final ActivityEventRow r in await db.getRecentActivityEvents())
          r.title: r.dateKey,
      };
      expect(byTitle, <String, String>{'b': '2026-09-14', 'c': '2026-09-15'});
    });
  });

  test('getGalgameSessions：按起始时间倒序并支持分页', () async {
    final FushiDatabase db = await openDb();
    await addGame(db, 'a');
    for (int i = 0; i < 5; i++) {
      await addSession(
        db,
        'a',
        startMs: i * 1000,
        endMs: i * 1000 + 500,
        durationSeconds: 60 + i,
      );
    }

    final List<GalgameSessionRow> firstPage = await db.getGalgameSessions(
      'a',
      limit: 2,
    );
    expect(firstPage, hasLength(2));
    expect(firstPage[0].startMs, 4000); // 倒序：最新在前
    expect(firstPage[1].startMs, 3000);

    final List<GalgameSessionRow> secondPage = await db.getGalgameSessions(
      'a',
      limit: 2,
      offset: 2,
    );
    expect(secondPage.map((GalgameSessionRow r) => r.startMs), <int>[
      2000,
      1000,
    ]);
  });

  test('deleteGalgameSession：删单条后聚合值同步变化（无投影表可失配）', () async {
    final FushiDatabase db = await openDb();
    await addGame(db, 'a');
    await addSession(db, 'a', startMs: 1000, endMs: 2000, durationSeconds: 600);
    await addSession(db, 'a', startMs: 3000, endMs: 4000, durationSeconds: 300);

    expect((await db.getGalgamePlayTotals())['a']?.$1, 900);

    // 注意 getGalgameSessions 是 startMs **倒序**，first = 最新那条（300 秒）。
    final List<GalgameSessionRow> sessions = await db.getGalgameSessions('a');
    expect(sessions.first.durationSeconds, 300);
    await db.deleteGalgameSession(sessions.first.id);

    // 这正是不建投影表的价值：删一条流水，总时长立刻正确，无需增量更新或重算。
    final Map<String, (int, int, int)> after = await db.getGalgamePlayTotals();
    expect(after['a']?.$1, 600); // 只剩最早那条 600 秒
    expect(after['a']?.$2, 1);
    expect(after['a']?.$3, 2000); // 最后游玩回退到剩下那条的 end_ms
  });

  test('clearAllGalgameStatistics：只清会话，保留游戏库与活动时间线', () async {
    final FushiDatabase db = await openDb();
    await addGame(db, 'a');
    await addSession(db, 'a', startMs: 1000, endMs: 2000, durationSeconds: 600);
    await db.addActivityEvent(
      eventType: kActivityGame,
      mediaType: kActivityMediaGame,
      title: 'a',
      mediaKey: 'a',
      timestampMs: 2000,
      durationMs: 600000,
      charsDelta: 100,
    );

    expect(await db.clearAllGalgameStatistics(), 1);

    expect(await db.getGalgameSessions('a'), isEmpty);
    expect(await db.getGalgameDailySecondsByGame(), isEmpty);
    expect(await db.getGalgame('a'), isNotNull);
    final List<ActivityEventRow> activities = await db
        .getRecentActivityEvents();
    expect(activities, hasLength(1));
    expect(activities.single.eventType, kActivityGame);
  });

  test('galgame_sources：同 (gameId, source) 覆盖而不是插重复行', () async {
    final FushiDatabase db = await openDb();
    await addGame(db, 'a');

    await db.upsertGalgameSource(
      GalgameSourcesCompanion.insert(
        gameId: 'a',
        source: 'bgm',
        dataJson: '{"name":"old"}',
        fetchedAt: 1,
      ),
    );
    await db.upsertGalgameSource(
      GalgameSourcesCompanion.insert(
        gameId: 'a',
        source: 'bgm',
        dataJson: '{"name":"new"}',
        fetchedAt: 2,
      ),
    );
    // 不同源共存。
    await db.upsertGalgameSource(
      GalgameSourcesCompanion.insert(
        gameId: 'a',
        source: 'vndb',
        dataJson: '{"name":"v"}',
        fetchedAt: 3,
      ),
    );

    final List<GalgameSourceRow> sources = await db.getGalgameSources('a');
    expect(sources, hasLength(2));
    final GalgameSourceRow bgm = sources.firstWhere(
      (GalgameSourceRow r) => r.source == 'bgm',
    );
    expect(bgm.dataJson, '{"name":"new"}');
    expect(bgm.fetchedAt, 2);

    await db.deleteGalgameSource('a', 'bgm');
    expect(await db.getGalgameSources('a'), hasLength(1));
  });

  test('getAllGalgameSources：按 gameId 分组，避免库页 N+1', () async {
    final FushiDatabase db = await openDb();
    await addGame(db, 'a');
    await addGame(db, 'b');
    await db.upsertGalgameSource(
      GalgameSourcesCompanion.insert(
        gameId: 'a',
        source: 'bgm',
        dataJson: '{}',
        fetchedAt: 1,
      ),
    );
    await db.upsertGalgameSource(
      GalgameSourcesCompanion.insert(
        gameId: 'a',
        source: 'vndb',
        dataJson: '{}',
        fetchedAt: 1,
      ),
    );
    await db.upsertGalgameSource(
      GalgameSourcesCompanion.insert(
        gameId: 'b',
        source: 'bgm',
        dataJson: '{}',
        fetchedAt: 1,
      ),
    );

    final Map<String, List<GalgameSourceRow>> grouped = await db
        .getAllGalgameSources();
    expect(grouped['a'], hasLength(2));
    expect(grouped['b'], hasLength(1));
  });

  test('playStatus / customData / cover / 刮削结果的定点更新互不干扰', () async {
    final FushiDatabase db = await openDb();
    await addGame(db, 'a');

    await db.setGalgamePlayStatus('a', 3); // 在玩
    await db.setGalgameCustomData('a', '{"userRating":8.5}');
    await db.setGalgameCover(
      'a',
      path: rootRegistry.toStored('/covers/a.png'),
      origin: GalgameCoverOrigin.userFile,
    );
    await db.setGalgameScrapeResult(
      'a',
      primarySource: 'bgm',
      releaseDate: '2020-01-31',
    );

    final GalgameRow? row = await db.getGalgame('a');
    expect(row, isNotNull);
    expect(row!.playStatus, 3);
    expect(row.customDataJson, '{"userRating":8.5}');
    expect(rootRegistry.resolveNullable(row.coverPath), '/covers/a.png');
    expect(row.coverOrigin, GalgameCoverOrigin.userFile);
    expect(row.primarySource, 'bgm');
    expect(row.releaseDate, '2020-01-31');
    // 本地字段没被这些定点更新踩坏。
    expect(row.name, 'a');
    expect(rootRegistry.resolveNullable(row.exePath), '/games/a/a.exe');

    // 清空自定义数据回落 null（展示回落到刮削值/本地默认名）。
    await db.setGalgameCustomData('a', null);
    expect((await db.getGalgame('a'))!.customDataJson, isNull);
  });
}
