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
    expect(() => f.gameNamesById['x'] = 'y', throwsUnsupportedError);
  });

  test('变更戳：读不改戳，写改戳', () async {
    final StatFactsChangeStamp s0 = await StatFactsChangeStamp.read(db);
    await db.customSelect('SELECT COUNT(*) FROM study_segments').get();
    expect(await StatFactsChangeStamp.read(db), s0);
    await _addSegment(db, chars: 1);
    expect(await StatFactsChangeStamp.read(db) == s0, isFalse);
  });
}
