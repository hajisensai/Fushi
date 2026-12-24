import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/manual_study_entry.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/stats/study_sessions.dart';

/// 反馈 9NDvo0LHas：统计中心手动补记。真内存库 + 真的 Rust 派生，核对落库形状、查重、
/// 撤销、墓碑与来源标识。
void main() {
  late FushiDatabase db;
  final DateTime now = DateTime(2026, 12, 20, 22);
  const ManualStudyWork paper = ManualStudyWork.titled(
    mediaKind: kActivityMediaBook,
    title: '紙の本',
  );
  const ManualStudyWork libraryBook = ManualStudyWork.library(
    mediaKind: kActivityMediaBook,
    mediaKey: 'k1',
    title: '本',
    format: 'epub',
  );
  const ManualStudyWork game = ManualStudyWork.library(
    mediaKind: kActivityMediaGame,
    mediaKey: 'g1',
    title: 'G',
  );

  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  ManualStudyEntry entry(
    ManualStudyWork work, {
    DateTime? start,
    int minutes = 60,
    int chars = 0,
    int pages = 0,
  }) => ManualStudyEntry(
    work: work,
    start: start ?? DateTime(2026, 12, 20, 9, 30),
    duration: Duration(minutes: minutes),
    chars: chars,
    pages: pages,
  );

  Future<ManualStudyEntrySaved> save(ManualStudyEntry e) async =>
      await saveManualStudyEntry(db, e, now: now) as ManualStudyEntrySaved;

  Future<List<StudySession>> sessions() async =>
      (await loadStatFacts(db, activityLimit: 0)).sessions;

  /// 计时器记下的一段。
  Future<void> timed(String key, DateTime start, int minutes) =>
      db.upsertStudySegment(
        StudySegmentsCompanion.insert(
          uid: 'timed-$key-${start.millisecondsSinceEpoch}',
          deviceId: 'dev',
          mediaKind: kActivityMediaBook,
          mediaKey: key,
          title: key,
          startAt: start.millisecondsSinceEpoch,
          endAt: start.add(Duration(minutes: minutes)).millisecondsSinceEpoch,
          dateKey: FushiDatabase.statCalendarDayKeyOf(start),
          hour: start.hour,
          durationMs: Value<int>(minutes * 60000),
          updatedAt: 1,
        ),
      );

  Future<void> addGame() => db.upsertGalgame(
    GalgamesCompanion.insert(
      id: 'g1',
      name: 'G',
      exePath: rootRegistry.toStored('g1.exe'),
      workdir: rootRegistry.toStored('.'),
      addedAt: 0,
    ),
  );

  test('跨整点切段：每段不跨小时、合计精确，仍是一次会话，标成手动补记', () async {
    await save(entry(paper, minutes: 100, chars: 1001, pages: 7));
    final List<StudySegmentRow> rows = await db.getStudySegments();
    expect(rows, hasLength(3), reason: '9:30–11:10 跨 9 / 10 / 11 点');
    for (final StudySegmentRow r in rows) {
      expect(r.hour, DateTime.fromMillisecondsSinceEpoch(r.startAt).hour);
      expect(
        DateTime.fromMillisecondsSinceEpoch(r.endAt - 1).hour,
        r.hour,
        reason: '段不跨本地整点',
      );
      expect(r.dateKey, '2026-12-20');
      expect(StudyEntryOrigin.of(r.deviceId), StudyEntryOrigin.manual);
    }
    final StudySession s = (await sessions()).single;
    expect(s.isManual, isTrue);
    expect((s.durationMs, s.chars, s.pages), (100 * 60000, 1001, 7));
    expect(s.title, '紙の本');
  });

  test('记在当前 Profile 下', () async {
    await save(entry(paper));
    expect(
      (await db.getStudySegments()).map((StudySegmentRow r) => r.profileId),
      everyElement(await db.resolveActiveProfileId()),
    );
  });

  test('撤销只动自己：紧挨着的另一条补记和计时器会话都在', () async {
    await timed('k1', DateTime(2026, 12, 20, 8, 30), 60);
    final ManualStudyEntrySaved a = await save(entry(libraryBook));
    await save(entry(libraryBook, start: DateTime(2026, 12, 20, 10, 30)));
    expect(await sessions(), hasLength(3), reason: '首尾相接也不与别的会话粘成一条');

    await undoManualStudyEntry(db, a);
    final List<StudySession> left = await sessions();
    expect(left.map((StudySession s) => s.isManual), <bool>[true, false]);
    expect(
      left.first.startAt,
      DateTime(2026, 12, 20, 10, 30).millisecondsSinceEpoch,
    );
    // 撤销之后同一时段能重新补记（写零的段不算占用）。
    await save(entry(libraryBook));
  });

  test('同一部作品同一时段已有记录：拒绝，allowOverlap 也放不过', () async {
    await timed('k1', DateTime(2026, 12, 20, 10), 10);
    for (final bool allow in <bool>[false, true]) {
      final ManualStudyEntryResult r = await saveManualStudyEntry(
        db,
        entry(libraryBook),
        allowOverlap: allow,
        now: now,
      );
      expect(r, isA<ManualStudyEntryOverlaps>());
      expect((r as ManualStudyEntryOverlaps).sameWork, isTrue);
      expect(r.sessions.single.mediaKey, 'k1');
    }
    expect(await db.getStudySegments(), hasLength(1));
  });

  test('同一条补记提交两次只记一次（手填标题沿用同一身份）', () async {
    await save(entry(paper));
    final ManualStudyEntryResult again = await saveManualStudyEntry(
      db,
      entry(paper),
      allowOverlap: true,
      now: now,
    );
    expect((again as ManualStudyEntryOverlaps).sameWork, isTrue);
    await save(entry(paper, start: DateTime(2026, 12, 19, 9)));
    final Set<String> keys = <String>{
      for (final StudySegmentRow r in await db.getStudySegments()) r.mediaKey,
    };
    expect(keys, hasLength(1), reason: '同名再补记归到同一部作品');
    expect(keys.single, startsWith(kManualStudyMediaKeyPrefix));
  });

  test('别的作品占着这个时段：先提示、不写；确认后才写', () async {
    await timed('other', DateTime(2026, 12, 20, 10), 10);
    final ManualStudyEntryResult first = await saveManualStudyEntry(
      db,
      entry(libraryBook),
      now: now,
    );
    expect((first as ManualStudyEntryOverlaps).sameWork, isFalse);
    expect(await db.getStudySegments(), hasLength(1));
    expect(
      await saveManualStudyEntry(
        db,
        entry(libraryBook),
        allowOverlap: true,
        now: now,
      ),
      isA<ManualStudyEntrySaved>(),
    );
  });

  test('清空过这部作品之后不能补更早的记录：不写、不谎报成功', () async {
    // 墓碑时刻是真的 now，补记时段在它之前。
    await timed('k1', DateTime(2025, 1, 1, 9), 10);
    await db.clearAllReadingStatistics();
    final ManualStudyEntryResult r = await saveManualStudyEntry(
      db,
      entry(libraryBook, start: DateTime(2025, 1, 2, 9)),
      now: now,
    );
    expect(r, isA<ManualStudyEntrySuppressed>());
    expect(await sessions(), isEmpty);
  });

  test('游戏：时长进 galgame_sessions、字数进段，合成一次会话；撤销两处都清', () async {
    await addGame();
    final ManualStudyEntrySaved saved = await save(
      entry(game, minutes: 90, chars: 500),
    );
    final GalgameSessionRow row = (await db.getGalgameSessions('g1')).single;
    expect(row.durationSeconds, 90 * 60);
    expect(row.dateKey, '2026-12-20');
    final StudySession s = (await sessions()).single;
    expect(s.isManual, isTrue);
    expect((s.durationMs, s.chars), (90 * 60000, 500));

    await undoManualStudyEntry(db, saved);
    expect(await db.getGalgameSessions('g1'), isEmpty);
    expect(await sessions(), isEmpty);
  });

  test('没有字数的游戏补记也标得出来源；补字数后来源不变', () async {
    await addGame();
    await save(entry(game));
    final StudySession s = (await sessions()).single;
    expect(s.segmentUids, isEmpty);
    expect(s.isManual, isTrue);

    await applyStudySessionEdit(db, s, const StudySessionEdit(chars: 300));
    final StudySession edited = (await sessions()).single;
    expect(edited.chars, 300);
    expect(edited.isManual, isTrue);
    expect(
      StudyEntryOrigin.of((await db.getStudySegments()).single.deviceId),
      StudyEntryOrigin.manual,
    );
  });

  test('includeManual: false 只剩计时器记下的，两种口径各有各的缓存', () async {
    await addGame();
    await timed('k1', DateTime(2026, 12, 18, 9), 10);
    await db.insertGalgameSession(
      gameId: 'g1',
      startMs: DateTime(2026, 12, 18, 12).millisecondsSinceEpoch,
      endMs: DateTime(2026, 12, 18, 13).millisecondsSinceEpoch,
      durationSeconds: 3600,
    );
    await save(entry(libraryBook, chars: 10));
    await save(
      entry(game, start: DateTime(2026, 12, 20, 12), minutes: 60, chars: 20),
    );
    int ms(StatFacts f) =>
        f.daily.fold<int>(0, (int a, StatFact x) => a + x.ms);
    int chars(StatFacts f) =>
        f.daily.fold<int>(0, (int a, StatFact x) => a + x.chars);
    for (int i = 0; i < 2; i++) {
      final StatFacts all = await loadStatFacts(db, activityLimit: 0);
      final StatFacts recorded = await loadStatFacts(
        db,
        activityLimit: 0,
        includeManual: false,
      );
      expect((ms(all), chars(all)), (190 * 60000, 30));
      expect((ms(recorded), chars(recorded)), (70 * 60000, 0));
      expect(recorded.sessions.any((StudySession s) => s.isManual), isFalse);
    }

    // 两份常驻状态都装好之后再写：增量补段走的是按 uid 读的另一条路。
    await save(
      entry(
        libraryBook,
        start: DateTime(2026, 12, 20, 15),
        minutes: 30,
        chars: 7,
      ),
    );
    await timed('k1', DateTime(2026, 12, 19, 9), 5);
    final StatFacts all = await loadStatFacts(db);
    final StatFacts recorded = await loadStatFacts(db, includeManual: false);
    expect((ms(all), chars(all)), (225 * 60000, 37));
    expect((ms(recorded), chars(recorded)), (75 * 60000, 0));
    expect(recorded.sessions.any((StudySession s) => s.isManual), isFalse);

    // 单域取数借用全域缓存时不能借到排行榜那份。
    final StatFacts games = await StatFactsService.of(
      db,
    ).loadDomain(kActivityMediaGame);
    expect(
      games.daily
          .where((StatFact x) => x.mediaKind == kActivityMediaGame)
          .fold<int>(0, (int a, StatFact x) => a + x.ms),
      120 * 60000,
    );
  });

  test('issueAt：未来 / 时长 / 数量 / 标题', () {
    expect(entry(paper).issueAt(now), isNull);
    expect(
      entry(paper, start: DateTime(2026, 12, 20, 21, 30)).issueAt(now),
      ManualStudyEntryIssue.inFuture,
    );
    expect(
      entry(paper, minutes: 0).issueAt(now),
      ManualStudyEntryIssue.badDuration,
    );
    expect(
      entry(
        paper,
        start: DateTime(2026, 12, 18),
        minutes: 24 * 60 + 1,
      ).issueAt(now),
      ManualStudyEntryIssue.badDuration,
    );
    expect(
      entry(paper, chars: -1).issueAt(now),
      ManualStudyEntryIssue.badAmount,
    );
    expect(
      entry(
        const ManualStudyWork.titled(
          mediaKind: kActivityMediaBook,
          title: '  ',
        ),
      ).issueAt(now),
      ManualStudyEntryIssue.noWork,
    );
  });
}
