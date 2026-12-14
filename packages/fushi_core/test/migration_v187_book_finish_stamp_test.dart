// v187 段 4（外部 PR #4958）：书的读完标记 `epub_books.completed_at` 加 LWW 戳列
// `completed_stamp_at`，与视频的 `video_progress.completed_at` + `completed_stamp_at` 同一
// 纪律。这里钉两件事：
// - 迁移：186 形状的库（新装库拆掉戳列、user_version 置 186）升级后，已读完的书回填
//   戳 = 标记时刻毫秒，没读完的保持 0；
// - 数据库层的读完标记写口：本机写盖严格新于已存的戳，落地对端标记只在对端戳严格较新时写
//   （含显式取消），未来戳截到余量内。
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

EpubBooksCompanion _book(String key, {DateTime? completedAt}) =>
    EpubBooksCompanion.insert(
      bookKey: key,
      uid: Value<String>('u-$key'),
      title: 'T $key',
      epubPath: '/m/$key.epub',
      extractDir: StoredPath.external('/m/$key'),
      chapterCount: 1,
      chaptersJson: '[]',
      importedAt: 1,
      completedAt: Value<DateTime?>(completedAt),
    );

Future<({DateTime? completedAt, int stamp})> _mark(
  FushiDatabase db,
  String key,
) async {
  final EpubBookRow row = (await db.getEpubBook(key))!;
  return (completedAt: row.completedAt, stamp: row.completedStampAt);
}

void main() {
  group('v186 → v187 迁移（段 4）', () {
    late Directory tmp;

    setUp(
      () => tmp = Directory.systemTemp.createTempSync('fushi_v187_finish_'),
    );
    tearDown(() => tmp.deleteSync(recursive: true));

    test('已读完的书回填戳 = 标记时刻毫秒，没读完的保持 0', () async {
      final FushiDatabase seed = FushiDatabase(
        tmp.path,
        hostContext: DatabaseHostContext.forTests(),
      );
      // 直接写行（绕开会盖戳的 insertEpubBook），再拆掉戳列：模拟 v186 的存量库。
      final DateTime finishedAt = DateTime.fromMillisecondsSinceEpoch(
        1700000000000,
      );
      await seed
          .into(seed.epubBooks)
          .insert(_book('done', completedAt: finishedAt));
      await seed.into(seed.epubBooks).insert(_book('reading'));
      await seed.customStatement(
        'ALTER TABLE epub_books DROP COLUMN completed_stamp_at',
      );
      await seed.customStatement('PRAGMA user_version = 186');
      await seed.close();

      final FushiDatabase db = FushiDatabase(
        tmp.path,
        hostContext: DatabaseHostContext.forTests(),
      );
      addTearDown(db.close);
      expect(
        (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
          'user_version',
        ),
        kFushiDbSchemaVersion,
      );
      expect(await _mark(db, 'done'), (
        completedAt: finishedAt,
        stamp: 1700000000000,
      ));
      expect(await _mark(db, 'reading'), (completedAt: null, stamp: 0));
      // 回填过的标记进同步清单，没写过标记的书不进。
      expect(await db.getEpubBookFinishMarks(), {
        'done': (completedAtMs: 1700000000000, stampAt: 1700000000000),
      });
    });
  });

  group('读完标记写口', () {
    late FushiDatabase db;

    setUp(() async {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      await db.insertEpubBook(_book('b'));
    });
    tearDown(() => db.close());

    test('insertEpubBook：带标记的行盖戳，不带的戳为 0', () async {
      await db.insertEpubBook(
        _book('pre', completedAt: DateTime.fromMillisecondsSinceEpoch(5000)),
      );
      expect((await _mark(db, 'pre')).stamp, greaterThan(0));
      expect((await _mark(db, 'b')).stamp, 0);
    });

    test('本机标记 / 取消：戳严格前进，值不变的取消也盖戳', () async {
      final DateTime at = DateTime.fromMillisecondsSinceEpoch(10000000);
      expect(await db.setEpubBookCompleted('b', at, nowMs: 10000000), 1);
      expect(await _mark(db, 'b'), (completedAt: at, stamp: 10000000));
      // 时钟回拨（余量内）：戳仍严格新于已存的。
      await db.setEpubBookCompleted('b', null, nowMs: 9990000);
      expect(await _mark(db, 'b'), (completedAt: null, stamp: 10000001));
      // 取消一本本来就没读完的书：值不变，戳照样前进（用户此刻的意图要压过别处更早的标记）。
      await db.setEpubBookCompleted('b', null, nowMs: 20000000);
      expect(await _mark(db, 'b'), (completedAt: null, stamp: 20000000));
      // 不在库的书：不写、返回 0。
      expect(await db.setEpubBookCompleted('nope', at, nowMs: 1), 0);
    });

    test('读到末尾的自动标记只在未读完时写，写了就盖戳', () async {
      final DateTime first = DateTime.fromMillisecondsSinceEpoch(10000000);
      expect(
        await db.markEpubBookCompletedIfUnset('b', first, nowMs: 10000000),
        1,
      );
      expect(
        await db.markEpubBookCompletedIfUnset(
          'b',
          DateTime.fromMillisecondsSinceEpoch(30000000),
          nowMs: 30000000,
        ),
        0,
      );
      expect(await _mark(db, 'b'), (completedAt: first, stamp: 10000000));
    });

    test('落地对端标记：严格较新才写，相等 / 较旧不写', () async {
      await db.setEpubBookCompleted('b', null, nowMs: 10000000);
      expect(
        await db.landEpubBookCompleted(
          'b',
          completedAtMs: 9000000,
          stampAt: 9000000,
          nowMs: 20000000,
        ),
        isFalse,
      );
      expect(
        await db.landEpubBookCompleted(
          'b',
          completedAtMs: 9000000,
          stampAt: 10000000,
          nowMs: 20000000,
        ),
        isFalse,
      );
      expect(await _mark(db, 'b'), (completedAt: null, stamp: 10000000));
      expect(
        await db.landEpubBookCompleted(
          'b',
          completedAtMs: 15000000,
          stampAt: 15000000,
          nowMs: 20000000,
        ),
        isTrue,
      );
      expect(await _mark(db, 'b'), (
        completedAt: DateTime.fromMillisecondsSinceEpoch(15000000),
        stamp: 15000000,
      ));
    });

    test('落地对端的取消：较新的「未读完」清掉本机标记', () async {
      await db.setEpubBookCompleted(
        'b',
        DateTime.fromMillisecondsSinceEpoch(10000000),
        nowMs: 10000000,
      );
      expect(
        await db.landEpubBookCompleted(
          'b',
          completedAtMs: null,
          stampAt: 12000000,
          nowMs: 20000000,
        ),
        isTrue,
      );
      expect(await _mark(db, 'b'), (completedAt: null, stamp: 12000000));
      expect(await db.getCompletedEpubBookKeys(), isEmpty);
    });

    test('落地对端标记：超出未来余量的毒戳不落，余量内的照落；本机书不在库则不写', () async {
      const int now = 20000000;
      // 时钟走快一年的设备写下的戳（BUG-3367 毒戳）按 0 看，压不住任何东西。
      expect(
        await db.landEpubBookCompleted(
          'b',
          completedAtMs: now,
          stampAt: now + const Duration(days: 365).inMilliseconds,
          nowMs: now,
        ),
        isFalse,
      );
      expect(await _mark(db, 'b'), (completedAt: null, stamp: 0));
      // 余量内略快的戳照落；本机随后的取消仍严格新于它。
      const int slightlyAhead = now + 60 * 1000;
      expect(
        await db.landEpubBookCompleted(
          'b',
          completedAtMs: now,
          stampAt: slightlyAhead,
          nowMs: now,
        ),
        isTrue,
      );
      expect((await _mark(db, 'b')).stamp, slightlyAhead);
      await db.setEpubBookCompleted('b', null, nowMs: now + 1);
      expect(await _mark(db, 'b'), (
        completedAt: null,
        stamp: slightlyAhead + 1,
      ));
      expect(
        await db.landEpubBookCompleted(
          'missing',
          completedAtMs: now,
          stampAt: now,
          nowMs: now,
        ),
        isFalse,
      );
    });

    test('读完集合 / 戳的流：每个写口都会重发', () async {
      final List<Map<String, int>> stamps = <Map<String, int>>[];
      final List<Set<String>> keys = <Set<String>>[];
      final sub1 = db.watchEpubBookFinishMarkStamps().listen(stamps.add);
      final sub2 = db.watchCompletedEpubBookKeys().listen(keys.add);
      addTearDown(sub1.cancel);
      addTearDown(sub2.cancel);
      await pumpEventQueue();
      await db.setEpubBookCompleted(
        'b',
        DateTime.fromMillisecondsSinceEpoch(10000000),
        nowMs: 10000000,
      );
      await pumpEventQueue();
      await db.landEpubBookCompleted(
        'b',
        completedAtMs: null,
        stampAt: 12000000,
        nowMs: 20000000,
      );
      await pumpEventQueue();
      expect(stamps.first, isEmpty);
      expect(stamps, anyElement(equals(<String, int>{'b': 10000000})));
      expect(stamps.last, <String, int>{'b': 12000000});
      expect(keys, anyElement(equals(<String>{'b'})));
      expect(keys.last, isEmpty);
    });
  });
}
