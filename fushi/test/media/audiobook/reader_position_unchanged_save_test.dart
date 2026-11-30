import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// BUG-5630：`ReaderPositionRepository.save` 原样再存同一位置不换 `updatedAt`。
///
/// 阅读位置跨设备（互联实时进度、云同步）按 `updatedAt` 新者胜；只开书不读就关、
/// 原样再存一遍换上新戳，会让这台设备盖掉别的设备更远的进度，也会把书顶到「最近
/// 阅读」前面。真 DB：先放一行旧戳（1000），再按各阅读器的落库口径存。
void main() {
  late FushiDatabase db;
  late ReaderPositionRepository repo;

  const int oldStamp = 1000;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = ReaderPositionRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> seed({
    required int sectionIndex,
    required int normCharOffset,
    required int charOffset,
  }) => db.upsertReaderPosition(
    ReaderPositionsCompanion(
      bookUid: const Value<String>('book'),
      sectionIndex: Value<int>(sectionIndex),
      normCharOffset: Value<int>(normCharOffset),
      charOffset: Value<int>(charOffset),
      updatedAt: const Value<int>(oldStamp),
    ),
  );

  Future<ReaderPositionRow> row() async =>
      (await db.getReaderPosition('book'))!;

  group('identical position keeps the clock', () {
    test('EPUB: same section, fraction and precise anchor', () async {
      await seed(sectionIndex: 3, normCharOffset: 2500, charOffset: 640);
      final bool moved = await repo.save(
        bookUid: 'book',
        sectionIndex: 3,
        normCharOffset: 2500,
        charOffset: 640,
      );
      expect(moved, isFalse);
      final ReaderPositionRow r = await row();
      expect(r.updatedAt, oldStamp);
      expect(r.sectionIndex, 3);
      expect(r.normCharOffset, 2500);
      expect(r.charOffset, 640);
    });

    test('EPUB: same section and fraction, anchor unmeasured (null)', () async {
      await seed(sectionIndex: 3, normCharOffset: 2500, charOffset: 640);
      await repo.save(bookUid: 'book', sectionIndex: 3, normCharOffset: 2500);
      final ReaderPositionRow r = await row();
      expect(r.updatedAt, oldStamp);
      expect(r.charOffset, 640, reason: 'unmeasured anchor keeps the old one');
    });

    test('PDF / paged manga: same page with explicit 0 offset', () async {
      await seed(sectionIndex: 12, normCharOffset: 0, charOffset: 0);
      await repo.save(
        bookUid: 'book',
        sectionIndex: 12,
        normCharOffset: 0,
        charOffset: 0,
      );
      expect((await row()).updatedAt, oldStamp);
    });

    test('webtoon: same page and same per-mille offset', () async {
      await seed(sectionIndex: 4, normCharOffset: 0, charOffset: 375);
      await repo.save(
        bookUid: 'book',
        sectionIndex: 4,
        normCharOffset: 0,
        charOffset: 375,
      );
      expect((await row()).updatedAt, oldStamp);
    });
  });

  group('a real move still writes and bumps the clock', () {
    test('fraction moved within the section', () async {
      await seed(sectionIndex: 3, normCharOffset: 2500, charOffset: 640);
      final bool moved = await repo.save(
        bookUid: 'book',
        sectionIndex: 3,
        normCharOffset: 2600,
        charOffset: 700,
      );
      expect(moved, isTrue);
      final ReaderPositionRow r = await row();
      expect(r.updatedAt, greaterThan(oldStamp));
      expect(r.normCharOffset, 2600);
      expect(r.charOffset, 700);
    });

    test('section changed', () async {
      await seed(sectionIndex: 3, normCharOffset: 2500, charOffset: 640);
      await repo.save(bookUid: 'book', sectionIndex: 4, normCharOffset: 2500);
      final ReaderPositionRow r = await row();
      expect(r.updatedAt, greaterThan(oldStamp));
      expect(r.sectionIndex, 4);
      expect(r.charOffset, -1, reason: 'cross-section clears the old anchor');
    });

    test('webtoon offset moved on the same page', () async {
      await seed(sectionIndex: 4, normCharOffset: 0, charOffset: 375);
      await repo.save(
        bookUid: 'book',
        sectionIndex: 4,
        normCharOffset: 0,
        charOffset: 500,
      );
      final ReaderPositionRow r = await row();
      expect(r.updatedAt, greaterThan(oldStamp));
      expect(r.charOffset, 500);
    });

    test('precise anchor moved under the same quantized fraction', () async {
      await seed(sectionIndex: 3, normCharOffset: 2500, charOffset: 640);
      await repo.save(
        bookUid: 'book',
        sectionIndex: 3,
        normCharOffset: 2500,
        charOffset: 642,
      );
      final ReaderPositionRow r = await row();
      expect(r.updatedAt, greaterThan(oldStamp));
      expect(r.charOffset, 642);
    });

    test('first save of a book creates the row with a fresh stamp', () async {
      await repo.save(
        bookUid: 'book',
        sectionIndex: 0,
        normCharOffset: 0,
        charOffset: 0,
      );
      final ReaderPositionRow r = await row();
      expect(r.updatedAt, greaterThan(oldStamp));
    });
  });

  test('filling in an anchor that was unknown keeps the clock', () async {
    // 同步采用 / Kavita 采用来的位置只有分数（charOffset -1）；这台设备开书落在
    // 同一分数、量出了精确锚——同一个位置多了一项坐标，不是一次阅读。
    await seed(sectionIndex: 3, normCharOffset: 2500, charOffset: -1);
    final bool moved = await repo.save(
      bookUid: 'book',
      sectionIndex: 3,
      normCharOffset: 2500,
      charOffset: 655,
    );
    final ReaderPositionRow r = await row();
    expect(moved, isFalse);
    expect(r.charOffset, 655, reason: 'the measured anchor is still kept');
    expect(r.updatedAt, oldStamp);
  });

  test(
    'invalidating a known anchor at the same fraction keeps the clock',
    () async {
      await seed(sectionIndex: 3, normCharOffset: 2500, charOffset: 640);
      final bool moved = await repo.save(
        bookUid: 'book',
        sectionIndex: 3,
        normCharOffset: 2500,
        charOffset: -1,
      );
      final ReaderPositionRow r = await row();
      expect(moved, isFalse);
      expect(r.charOffset, -1);
      expect(r.updatedAt, oldStamp);
    },
  );

  test('inside an outer transaction (manga book + chapter write) the guard '
      'still applies', () async {
    await seed(sectionIndex: 4, normCharOffset: 0, charOffset: 0);
    await db.transaction(() async {
      await repo.save(
        bookUid: 'book',
        sectionIndex: 4,
        normCharOffset: 0,
        charOffset: 0,
      );
    });
    expect((await row()).updatedAt, oldStamp);
    await db.transaction(() async {
      await repo.save(
        bookUid: 'book',
        sectionIndex: 5,
        normCharOffset: 0,
        charOffset: 0,
      );
    });
    expect((await row()).updatedAt, greaterThan(oldStamp));
  });
}
