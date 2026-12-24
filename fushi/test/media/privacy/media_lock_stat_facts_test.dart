import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi_audio/fushi_audio_core.dart'
    show kFavoriteSentenceSourceBook, kFavoriteSentenceSourceVideo;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_derive.dart' show StatDayTotal;
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/stats/study_sessions.dart';

/// 上锁作品与统计事实面：[MediaVisibility.visibleStatFacts] 给出的必须是「库里从来没有
/// 这几部作品」时会读到的那一份——既不多（泄漏标题或合计里的数值），也不少（没上锁的
/// 会话 / 活动流 / 按日合计跟着变空）。
const String _day1 = '2026-01-01';
const String _day2 = '2026-01-02';
const String _day3 = '2026-01-03';

final int _t0 = DateTime(2026, 1, 1, 9).millisecondsSinceEpoch;

/// 一部作品在统计面每一种来源里各留一笔。
Future<void> _seedWork(
  FushiDatabase db, {
  required String tag,
  required int scale,
}) async {
  final int profile = await db.resolveActiveProfileId();
  final String book = 'bk-$tag';
  final String video = 'v-$tag';
  final String game = 'g-$tag';
  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: book,
      title: 'Book $tag',
      epubPath: '/tmp/$book.epub',
      extractDir: rootRegistry.toStored('/tmp/$book'),
      chapterCount: 1,
      chaptersJson: '["ch1"]',
      importedAt: 0,
    ),
  );
  await db.upsertVideoBook(
    VideoBooksCompanion.insert(
      bookUid: video,
      title: 'Video $tag',
      videoPath: rootRegistry.toStored('/tmp/$video.mp4'),
    ),
  );
  await db
      .into(db.galgames)
      .insert(
        GalgamesCompanion.insert(
          id: game,
          name: 'Game $tag',
          exePath: rootRegistry.toStored('/g/$game.exe'),
          workdir: rootRegistry.toStored('/g/$game'),
          addedAt: 0,
        ),
      );
  for (final (String kind, String key, String title)
      in <(String, String, String)>[
        (kActivityMediaBook, book, 'Book $tag'),
        (kActivityMediaVideo, video, 'Video $tag'),
      ]) {
    final int start = _t0 + scale * 1000;
    await db.upsertStudySegment(
      StudySegmentsCompanion.insert(
        uid: 'seg-$key',
        deviceId: 'd',
        mediaKind: kind,
        mediaKey: key,
        title: title,
        startAt: start,
        endAt: start + 60000 * scale,
        dateKey: _day1,
        hour: 9,
        durationMs: Value<int>(60000 * scale),
        chars: Value<int>(100 * scale),
        updatedAt: 1,
        profileId: Value<int>(profile),
      ),
    );
  }
  final int gameStart = _t0 + 7200000 + scale * 1000;
  await db
      .into(db.galgameSessions)
      .insert(
        GalgameSessionsCompanion.insert(
          gameId: game,
          startMs: gameStart,
          endMs: gameStart + 60000 * scale,
          durationSeconds: 60 * scale,
          dateKey: _day1,
          profileId: Value<int>(profile),
        ),
      );
  // v92 前的日行：阅读只有标题，视频没有身份。
  await db
      .into(db.readingStatistics)
      .insert(
        ReadingStatisticsCompanion.insert(
          title: 'Book $tag',
          dateKey: _day2,
          charactersRead: 1000 * scale,
          readingTimeMs: 600000 * scale,
          lastStatisticModified: 1,
        ),
      );
  await db
      .into(db.videoWatchStatistics)
      .insert(
        VideoWatchStatisticsCompanion.insert(
          title: 'Video $tag',
          dateKey: _day2,
          subtitleChars: 10 * scale,
          watchTimeMs: 300000 * scale,
          lastModified: 1,
        ),
      );
  await db
      .into(db.activityEvents)
      .insert(
        ActivityEventsCompanion.insert(
          eventType: kActivityAdded,
          mediaType: kActivityMediaBook,
          title: 'Book $tag',
          mediaKey: Value<String?>(book),
          dateKey: _day1,
          timestampMs: _t0 + scale,
        ),
      );
  for (int i = 0; i < scale; i++) {
    await db.recordMiningEvent(
      bookKey: book,
      title: 'Book $tag',
      sourceType: kStatSourceBook,
      at: DateTime(2026, 1, 1, 12),
    );
  }
  await db
      .into(db.favoriteWords)
      .insert(
        FavoriteWordsCompanion.insert(
          expression: 'word-$tag',
          sourceType: kStatSourceVideo,
          bookKey: Value<String?>(video),
          title: Value<String>('Video $tag'),
          dateKey: _day1,
          createdAt: _t0,
        ),
      );
  for (final (String source, String key, String title)
      in <(String, String, String)>[
        (kFavoriteSentenceSourceBook, book, 'Book $tag'),
        (kFavoriteSentenceSourceVideo, video, 'Video $tag'),
      ]) {
    await db
        .into(db.favoriteSentences)
        .insert(
          FavoriteSentencesCompanion.insert(
            id: 'fav-$key',
            sentence: 'sentence $tag',
            bookTitle: Value<String>(title),
            bookKey: Value<String?>(key),
            source: Value<String>(source),
            dateKey: const Value<String?>(_day1),
            createdAtUs: _t0 * 1000,
          ),
        );
  }
}

Future<void> _hourly(FushiDatabase db, String dateKey, int ms) => db
    .into(db.readingHourlyLogs)
    .insert(
      ReadingHourlyLogsCompanion.insert(
        dateKey: dateKey,
        hour: 5,
        readingTimeMs: ms,
      ),
    );

Future<StatFacts> _load(FushiDatabase db) =>
    loadStatFacts(db, activityLimit: 100, includeCounters: true);

Object _fact(StatFact f) => <Object?>[
  f.mediaKind,
  f.mediaKey,
  f.title,
  f.format,
  f.dateKey,
  f.hour,
  f.ms,
  f.chars,
  f.pages,
  f.lastActiveMs,
];

List<Object> _totals(List<StatDayTotal> totals) => <Object>[
  for (final StatDayTotal t in totals) <Object>[t.dateKey, t.chars, t.ms],
];

/// [StatFacts] 每一面的可比较形状（自增 id 不比）。
Map<String, Object> _snapshot(StatFacts f) => <String, Object>{
  'daily': f.daily.map(_fact).toList(),
  'hourly': f.hourly.map(_fact).toList(),
  'sessions': <Object>[
    for (final StudySession s in f.sessions)
      <Object?>[s.mediaKind, s.mediaKey, s.title, s.startAt, s.endAt, s.chars],
  ],
  'activityRows': <Object>[
    for (final ActivityEventRow r in f.activityRows)
      <Object?>[r.eventType, r.mediaKey, r.title, r.timestampMs, r.durationMs],
  ],
  'dayTotals': _totals(f.dayTotals),
  'bookDayTotals': _totals(f.bookDayTotals),
  'epubRows': <Object>[for (final EpubBookMeta r in f.epubRows) r.bookKey],
  'mining': <Object>[
    for (final MiningStatisticRow r in f.counters.mining)
      <Object>[r.sourceType, r.dateKey, r.count],
  ],
  'lookupCounters': <Object>[
    for (final LookupMiningCounterRow r in f.counters.lookupCounters)
      <Object?>[r.bookKey, r.title, r.dateKey, r.lookupCount, r.mineCount],
  ],
  'favoriteWords': <Object>[
    for (final FavoriteWordRow r in f.counters.favoriteWords) r.expression,
  ],
  'favoriteSentences': <Object>[
    for (final FavoriteSentenceStatRow r in f.counters.favoriteSentences)
      <Object?>[r.source, r.dateKey, r.createdAt],
  ],
};

void main() {
  late FushiDatabase db;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    MediaLockSession.instance.resetForTest();
  });
  tearDown(() async {
    MediaLockSession.instance.resetForTest();
    await db.close();
  });

  Future<void> lockAll() async {
    await db.setMediaLocked(TagHostKind.epub, 'bk-locked', true);
    await db.setMediaLocked(TagHostKind.video, 'v-locked', true);
    await db.setMediaLocked(TagHostKind.game, 'g-locked', true);
  }

  test('有作品上锁：每一面都等于库里从来没有它时读到的那一份', () async {
    await _seedWork(db, tag: 'open', scale: 1);
    await _seedWork(db, tag: 'locked', scale: 7);
    await _hourly(db, _day3, 5000);
    await lockAll();

    final FushiDatabase onlyOpen = FushiDatabase.forTesting(
      NativeDatabase.memory(),
    );
    addTearDown(onlyOpen.close);
    await _seedWork(onlyOpen, tag: 'open', scale: 1);
    await _hourly(onlyOpen, _day3, 5000);

    final Map<String, Object> want = _snapshot(await _load(onlyOpen));
    final Map<String, Object> got = _snapshot(
      (await MediaVisibility.load(db)).visibleStatFacts(await _load(db)),
    );
    for (final MapEntry<String, Object> e in want.entries) {
      expect(e.value, isNotEmpty, reason: '用例里 ${e.key} 要真有内容');
    }
    for (final String part in want.keys) {
      expect(got[part], want[part], reason: part);
    }
  });

  test('读过之后又写了几段（增量更新）：上锁过滤照样等于库里从来没有它', () async {
    final FushiDatabase onlyOpen = FushiDatabase.forTesting(
      NativeDatabase.memory(),
    );
    addTearDown(onlyOpen.close);
    await _seedWork(db, tag: 'open', scale: 1);
    await _seedWork(db, tag: 'locked', scale: 7);
    await _seedWork(onlyOpen, tag: 'open', scale: 1);
    await lockAll();
    await _load(db);

    Future<void> tick(FushiDatabase on, String key, String uid, int chars) =>
        on.upsertStudySegment(
          StudySegmentsCompanion.insert(
            uid: uid,
            deviceId: 'd',
            mediaKind: kActivityMediaBook,
            mediaKey: key,
            title: key == 'bk-open' ? 'Book open' : 'Book locked',
            startAt: _t0 + 90000000,
            endAt: _t0 + 90000000 + chars * 1000,
            dateKey: _day2,
            hour: 10,
            durationMs: Value<int>(chars * 1000),
            chars: Value<int>(chars),
            lookups: Value<int>(chars),
            updatedAt: chars,
          ),
        );
    for (int i = 1; i <= 3; i++) {
      await tick(db, 'bk-locked', 'live-locked', i * 11);
      await tick(db, 'bk-open', 'live-open', i);
      await tick(onlyOpen, 'bk-open', 'live-open', i);
      final Map<String, Object> want = _snapshot(await _load(onlyOpen));
      final Map<String, Object> got = _snapshot(
        (await MediaVisibility.load(db)).visibleStatFacts(await _load(db)),
      );
      for (final String part in want.keys) {
        expect(got[part], want[part], reason: '第 $i 次写入后 $part');
      }
    }
    expect(
      StatFactsService.of(db).residentRebuilds,
      1,
      reason: '走的是增量，不是每次整份重算',
    );
  });

  test('没有上锁作品 / 已解锁：原对象返回；重新上锁、再解锁都当场生效', () async {
    await _seedWork(db, tag: 'open', scale: 1);
    await _seedWork(db, tag: 'locked', scale: 7);
    final StatFacts raw = await _load(db);
    Future<StatFacts> visible() async =>
        (await MediaVisibility.load(db)).visibleStatFacts(raw);

    expect(await visible(), same(raw));
    await lockAll();
    expect((await visible()).sessions, hasLength(3));
    MediaLockSession.instance.unlock();
    expect(await visible(), same(raw));
    expect(raw.sessions, hasLength(6));
    MediaLockSession.instance.relock();
    expect((await visible()).sessions, hasLength(3));
  });

  test('复习事实不属于任何作品：留在日面，也留在按日合计里', () async {
    await _seedWork(db, tag: 'open', scale: 1);
    await _seedWork(db, tag: 'locked', scale: 7);
    await lockAll();
    final StatFacts raw = await _load(db);
    const StatFact review = StatFact(
      mediaKind: kStatMediaReview,
      mediaKey: kStatReviewMediaKey,
      title: '',
      format: '',
      dateKey: _day3,
      hour: 8,
      ms: 4321,
      chars: 0,
      pages: 0,
      lastActiveMs: 1,
    );
    final StatFacts withReview = StatFacts(
      daily: <StatFact>[...raw.daily, review],
      hourly: <StatFact>[...raw.hourly, review],
      sessions: raw.sessions,
      activityRows: raw.activityRows,
      dayTotals: raw.dayTotals,
      bookDayTotals: raw.bookDayTotals,
      epubRows: raw.epubRows,
      counters: raw.counters,
      derivedOnIsolate: raw.derivedOnIsolate,
    );
    final StatFacts visible = (await MediaVisibility.load(
      db,
    )).visibleStatFacts(withReview);
    expect(visible.daily, contains(same(review)));
    expect(visible.hourly, contains(same(review)));
    expect(
      _totals(visible.dayTotals),
      contains(equals(<Object>[_day3, 0, 4321])),
    );
    expect(
      visible.bookDayTotals.map((StatDayTotal t) => t.dateKey),
      isNot(contains(_day3)),
    );
  });

  test('v92 前的小时行分不出是哪部作品：上锁作品有旧日行的那天整天不给', () async {
    await _seedWork(db, tag: 'open', scale: 1);
    await _seedWork(db, tag: 'locked', scale: 7);
    await _hourly(db, _day2, 4800000);
    await _hourly(db, _day3, 5000);
    await lockAll();
    final StatFacts visible = (await MediaVisibility.load(
      db,
    )).visibleStatFacts(await _load(db));
    final List<(String, int)> legacy = <(String, int)>[
      for (final StatFact f in visible.hourly)
        if (f.mediaKey.isEmpty) (f.dateKey, f.ms),
    ];
    expect(legacy, <(String, int)>[(_day3, 5000)]);
  });

  test('上锁快照还没读完：除复习外什么都不给', () async {
    await _seedWork(db, tag: 'open', scale: 1);
    await _hourly(db, _day3, 5000);
    final Map<String, Object> got = _snapshot(
      MediaVisibility.pending.visibleStatFacts(await _load(db)),
    );
    for (final MapEntry<String, Object> e in got.entries) {
      expect(e.value, isEmpty, reason: e.key);
    }
  });
}
