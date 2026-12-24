// Q2（stat-facts-no-resident-state）：统计事实面由 [StatFactsService] 一个库实例持有一份——
// 同一请求在库没变时共用结果、在途合并；库的任何变化（含不发 drift 表更新的
// customStatement、别的连接 / 进程的提交）都让缓存作废。
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:test/test.dart';

import '../../../fushi_core/test/support/file_test_database.dart';

const int _profile = 1;

int _seq = 0;

Future<void> _addSegment(
  FushiDatabase db, {
  required int chars,
  String dateKey = '2026-11-20',
  String mediaKind = kActivityMediaBook,
  String mediaKey = 'book-1',
}) async {
  final int start = DateTime.utc(2026, 11, 20, 3).millisecondsSinceEpoch + _seq;
  _seq += 1000;
  await db
      .into(db.studySegments)
      .insert(
        StudySegmentsCompanion.insert(
          uid: 'seg-$_seq',
          deviceId: 'dev',
          mediaKind: mediaKind,
          mediaKey: mediaKey,
          title: 'T',
          startAt: start,
          endAt: start + 60000,
          dateKey: dateKey,
          hour: 12,
          durationMs: const Value<int>(60000),
          chars: Value<int>(chars),
          updatedAt: start,
          profileId: const Value<int>(_profile),
        ),
      );
}

int _chars(StatFacts f) => f.daily.fold(0, (int a, StatFact x) => a + x.chars);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late FushiDatabase db;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await _addSegment(db, chars: 100);
  });

  tearDown(() async {
    await db.close();
  });

  Future<StatFacts> load({StatFactsScope scope = StatFactsScope.all}) =>
      loadStatFacts(db, activityLimit: 0, profileId: _profile, scope: scope);

  test('releaseAllCached 放掉缓存：之后同一请求重读（不经库实例）', () async {
    final StatFacts first = await load();
    expect(identical(await load(), first), isTrue);
    StatFactsService.releaseAllCached();
    final StatFacts again = await load();
    expect(identical(again, first), isFalse);
    expect(_chars(again), 100);
    expect(identical(await load(), again), isTrue);
  });

  test('loadStatRecency：每身份最近时刻、legacy 无身份行按标题', () async {
    await _addSegment(
      db,
      chars: 5,
      mediaKind: kActivityMediaVideo,
      mediaKey: 'v1',
    );
    await _addSegment(
      db,
      chars: 5,
      mediaKind: kActivityMediaVideo,
      mediaKey: 'v1',
    );
    await db
        .into(db.videoWatchStatistics)
        .insert(
          VideoWatchStatisticsCompanion.insert(
            title: 'Old EP',
            dateKey: '2026-07-04',
            subtitleChars: 0,
            watchTimeMs: 60000,
            lastModified: 300,
          ),
        );
    final List<StudySegmentRow> segs = await db.getStudySegments(
      profileId: _profile,
      mediaKind: kActivityMediaVideo,
    );
    final int lastEnd = segs
        .map((StudySegmentRow r) => r.endAt)
        .reduce((int a, int b) => a > b ? a : b);
    // loadStatRecency 取当前激活 Profile：库里唯一（最早建）的那个就是 [_profile]。
    expect(
      await db.insertProfile(
        ProfilesCompanion.insert(name: 'A', createdAt: 1, updatedAt: 1),
      ),
      _profile,
    );
    final StatRecency r = await loadStatRecency(db, kActivityMediaVideo);
    expect(r.byKey, <String, int>{'v1': lastEnd});
    expect(r.legacyByTitle, <String, int>{'Old EP': 300});
  });

  test('库没变时同一请求共用同一份结果；并发的同一请求只算一次', () async {
    final List<StatFacts> concurrent = await Future.wait(<Future<StatFacts>>[
      load(),
      load(),
    ]);
    expect(identical(concurrent[0], concurrent[1]), isTrue);
    expect(identical(await load(), concurrent[0]), isTrue);
    expect(_chars(concurrent[0]), 100);
    // 不同范围是不同的请求。
    final StatFacts books = await load(
      scope: const StatFactsScope.domain(kActivityMediaBook),
    );
    expect(identical(books, concurrent[0]), isFalse);
    expect(identical(await load(), concurrent[0]), isTrue);
  });

  test('drift 类型化写入后重新派生', () async {
    final StatFacts before = await load();
    await _addSegment(db, chars: 50);
    final StatFacts after = await load();
    expect(identical(before, after), isFalse);
    expect(_chars(after), 150);
  });

  test('不发表更新的 customStatement 写入同样作废缓存', () async {
    final StatFacts before = await load();
    await db.customStatement('UPDATE study_segments SET chars = chars + 7');
    final StatFacts after = await load();
    expect(identical(before, after), isFalse);
    expect(_chars(after), 107);
  });

  test('别的连接（别的进程）提交的写入作废缓存', () async {
    final Directory dir = await Directory.systemTemp.createTemp('stat_facts_');
    final File file = File('${dir.path}/main.db');
    final FushiDatabase a = FushiDatabase.forTesting(
      fileTestNativeDatabase(file),
    );
    final FushiDatabase b = FushiDatabase.forTesting(
      fileTestNativeDatabase(file),
    );
    try {
      await _addSegment(a, chars: 10);
      final StatFacts first = await loadStatFacts(
        a,
        activityLimit: 0,
        profileId: _profile,
      );
      expect(_chars(first), 10);
      await _addSegment(b, chars: 5);
      final StatFacts second = await loadStatFacts(
        a,
        activityLimit: 0,
        profileId: _profile,
      );
      expect(identical(first, second), isFalse);
      expect(_chars(second), 15);
    } finally {
      await a.close();
      await b.close();
      await dir.delete(recursive: true);
    }
  });

  test('共用的结果只读：原地改会当场抛错', () async {
    final StatFacts f = await load();
    expect(() => f.daily.add(f.daily.first), throwsUnsupportedError);
    expect(() => f.sessions.clear(), throwsUnsupportedError);
    expect(() => f.epubRows.clear(), throwsUnsupportedError);
  });

  group('只认读到的表', () {
    late _Recorder reads;
    late FushiDatabase rdb;

    setUp(() async {
      debugStatFactsInline = true; // 读库走本连接，拦截器数得到。
      reads = _Recorder();
      rdb = FushiDatabase.forTesting(
        NativeDatabase.memory().interceptWith(reads),
      );
      await _seedEveryTable(rdb);
    });

    tearDown(() async {
      debugStatFactsInline = false;
      await rdb.close();
    });

    final List<
      ({StatFactsScope scope, int activityLimit, bool includeCounters})
    >
    requests =
        <({StatFactsScope scope, int activityLimit, bool includeCounters})>[
          for (final StatFactsScope scope in <StatFactsScope>[
            StatFactsScope.all,
            const StatFactsScope.since('2026-01-01'),
            const StatFactsScope.domain(kActivityMediaBook),
            const StatFactsScope.domain(kActivityMediaVideo),
            const StatFactsScope.domain(kActivityMediaGame),
            const StatFactsScope.media(
              mediaKind: kActivityMediaBook,
              mediaKey: 'book-1',
              title: 'T',
            ),
            const StatFactsScope.media(
              mediaKind: kActivityMediaVideo,
              mediaKey: 'v1',
              title: 'T',
            ),
          ])
            for (final int limit in <int>[0, 50])
              for (final bool counters in <bool>[false, true])
                (scope: scope, activityLimit: limit, includeCounters: counters),
        ];

    Future<StatFacts> run(
      ({StatFactsScope scope, int activityLimit, bool includeCounters}) r,
    ) => loadStatFacts(
      rdb,
      profileId: _profile,
      scope: r.scope,
      activityLimit: r.activityLimit,
      includeCounters: r.includeCounters,
    );

    test('每种请求真实读到的表 = 登记的依赖表（漏登记 = 快了但旧了）', () async {
      for (final r in requests) {
        StatFactsService.releaseAllCached();
        reads.tables.clear();
        await run(r);
        // 归属偏好按值进缓存键，不是依赖表。
        reads.tables.remove('preferences');
        expect(
          reads.tables,
          StatFactsService.tablesReadBy(
            scope: r.scope,
            activityLimit: r.activityLimit,
            includeCounters: r.includeCounters,
          ),
          reason: '$r',
        );
      }
    });

    test('无关写入（偏好、别的表）后仍命中：一条事实表查询都不发', () async {
      final StatFacts first = await loadStatFacts(rdb, profileId: _profile);
      reads.tables.clear();
      await rdb.setPref('reader_font_size', '20');
      await rdb.customStatement(
        'INSERT INTO reader_positions (book_uid, section_index, '
        "norm_char_offset, updated_at) VALUES ('book-1', 0, 5, 1)",
      );
      // 计数面没要，查词计数变了也与它无关。
      await rdb.customStatement(
        'UPDATE lookup_mining_counters SET lookup_count = lookup_count + 1',
      );
      final StatFacts again = await loadStatFacts(rdb, profileId: _profile);
      expect(identical(again, first), isTrue);
      expect(
        reads.tables.intersection(
          StatFactsService.tablesReadBy(includeCounters: true),
        ),
        isEmpty,
      );
    });

    test('每一张依赖表的写入都让依赖它的请求重派生', () async {
      const ({StatFactsScope scope, int activityLimit, bool includeCounters})
      everything = (
        scope: StatFactsScope.all,
        activityLimit: 50,
        includeCounters: true,
      );
      for (final String table in StatFactsService.tablesReadBy(
        activityLimit: 50,
        includeCounters: true,
      )) {
        final StatFacts before = await run(everything);
        expect(identical(await run(everything), before), isTrue);
        await rdb.customStatement('UPDATE $table SET rowid = rowid');
        expect(
          identical(await run(everything), before),
          isFalse,
          reason: table,
        );
      }
    });

    test('首页 / 小组件 / 伴屏的缺省请求是同一份派生', () async {
      final StatFacts home = await loadStatFacts(rdb, profileId: _profile);
      expect(
        identical(
          await loadStatFacts(rdb, activityLimit: 0, profileId: _profile),
          home,
        ),
        isTrue,
      );
      expect(home.activityRows, isEmpty);
      expect(
        (await loadStatFacts(
          rdb,
          activityLimit: 50,
          profileId: _profile,
        )).activityRows,
        isNotEmpty,
      );
    });

    test('最近时刻：有整份事实面就切它，不再按域另派生一份；写入后跟上', () async {
      final int profile = await rdb.insertProfile(
        ProfilesCompanion.insert(name: 'A', createdAt: 1, updatedAt: 1),
      );
      expect(profile, _profile);
      final StatRecency byDomain = await loadStatRecency(
        rdb,
        kActivityMediaVideo,
      );
      StatFactsService.releaseAllCached();
      await loadStatFacts(rdb);
      reads.tables.clear();
      final StatRecency sliced = await loadStatRecency(
        rdb,
        kActivityMediaVideo,
      );
      expect(sliced.byKey, byDomain.byKey);
      expect(sliced.legacyByTitle, byDomain.legacyByTitle);
      expect(reads.tables.contains('study_segments'), isFalse);
      await _addSegment(
        rdb,
        chars: 1,
        mediaKind: kActivityMediaVideo,
        mediaKey: 'v-new',
      );
      expect(
        (await loadStatRecency(rdb, kActivityMediaVideo)).byKey,
        contains('v-new'),
      );
    });

    test('legacy 归属改变（只写偏好）后按新归属给', () async {
      final StatFacts visible = await loadStatFacts(rdb, profileId: _profile);
      expect(
        visible.daily.where((StatFact f) => f.title == 'Legacy'),
        hasLength(1),
      );
      await rdb.setPref(kStatLegacyProfileIdPrefKey, '${_profile + 1}');
      final StatFacts hidden = await loadStatFacts(rdb, profileId: _profile);
      expect(hidden.daily.where((StatFact f) => f.title == 'Legacy'), isEmpty);
    });
  });
}

/// 记下每条 SELECT 从哪些真实表读（忽略 TEMP / pragma / sqlite 内部表）。
final class _Recorder extends QueryInterceptor {
  final Set<String> tables = <String>{};

  static final RegExp _from = RegExp(
    r'\b(?:FROM|JOIN)\s+"?(\w+)"?(?!\s*[.(\w]*\()',
    caseSensitive: false,
  );

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    for (final RegExpMatch m in _from.allMatches(statement)) {
      final String name = m.group(1)!;
      if (name == 'temp' || name.startsWith(RegExp('sqlite_|pragma_'))) {
        continue;
      }
      tables.add(name);
    }
    return super.runSelect(executor, statement, args);
  }
}

/// 每张事实表至少一行（没有行的表上 UPDATE 不触发触发器）。
Future<void> _seedEveryTable(FushiDatabase db) async {
  await _addSegment(db, chars: 100);
  await _addSegment(
    db,
    chars: 5,
    mediaKind: kActivityMediaVideo,
    mediaKey: 'v1',
  );
  for (final String sql in <String>[
    'INSERT INTO epub_books (book_key, title, epub_path, extract_dir, '
        'chapter_count, chapters_json, imported_at) '
        "VALUES ('book-1', 'T', 'a', '', 1, '[]', 1)",
    'INSERT INTO reading_statistics (title, date_key, characters_read, '
        'reading_time_ms, last_statistic_modified) '
        "VALUES ('Legacy', '2026-07-01', 1, 1000, 1)",
    'INSERT INTO reading_hourly_logs (date_key, hour, reading_time_ms) '
        "VALUES ('2026-07-01', 3, 1000)",
    'INSERT INTO video_watch_statistics (title, book_uid, date_key, '
        'subtitle_chars, watch_time_ms, last_modified) '
        "VALUES ('T', 'v1', '2026-07-01', 1, 1000, 1)",
    'INSERT INTO video_hourly_logs (date_key, hour, watch_time_ms) '
        "VALUES ('2026-07-01', 3, 1000)",
    'INSERT INTO galgames (id, name, exe_path, workdir, added_at) '
        "VALUES ('g1', 'G', '', '', 1)",
    'INSERT INTO galgame_sessions (game_id, start_ms, end_ms, '
        'duration_seconds, date_key, profile_id) '
        "VALUES ('g1', 1, 60001, 60, '2026-07-02', $_profile)",
    'INSERT INTO activity_events (event_type, media_type, title, date_key, '
        "timestamp_ms) VALUES ('added', 'book', 'T', '2026-07-02', 5)",
    'INSERT INTO lookup_mining_counters (source_type, date_key, book_key, '
        "lookup_count) VALUES ('book', '2026-07-02', 'book-1', 2)",
    'INSERT INTO mining_statistics (source_type, date_key, count) '
        "VALUES ('book', '2026-07-02', 2)",
    'INSERT INTO favorite_words (expression, source_type, date_key, '
        "created_at) VALUES ('w', 'book', '2026-07-02', 1)",
    'INSERT INTO favorite_sentences (id, sentence, created_at_us) '
        "VALUES ('s', 'x', 1)",
  ]) {
    await db.customStatement(sql);
  }
}
