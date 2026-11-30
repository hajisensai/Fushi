import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show readerPositionSaveArgs;
import 'package:fushi/src/reader/reader_saved_position_baseline.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

/// BUG-5630：小说阅读器开书落在已存位置、不读动就关，不写进度、不换 `updatedAt`。
///
/// 阅读器的两个落库口（进度刷新的防抖保存、关书 / 退后台 / 进程退出的 flush）共用
/// [ReaderSavedPositionBaseline] 判「动没动」，再经 [readerPositionSaveArgs] 归一化交给
/// [ReaderPositionRepository.save]。下面按阅读器的真实接线顺序走真 DB：恢复读的是
/// 存档（`normCharOffset / 10000`、`charOffset ?? -1`），落库走同一个归一化函数。
void main() {
  group('ReaderSavedPositionBaseline', () {
    test('no baseline: the first sample is saved and flushed', () {
      final ReaderSavedPositionBaseline b = ReaderSavedPositionBaseline();
      expect(b.shouldDebounceSave(section: 0, progress: 0), isTrue);
      expect(b.shouldFlush(section: 0, progress: 0), isTrue);
    });

    test('landing on the saved position absorbs relayout drift', () {
      final ReaderSavedPositionBaseline b = ReaderSavedPositionBaseline()
        ..adoptLanding(section: 3, progress: 0.25);
      expect(b.isLanding, isTrue);
      expect(b.shouldDebounceSave(section: 3, progress: 0.2504), isFalse);
      expect(b.shouldFlush(section: 3, progress: 0.2504), isFalse);
    });

    test('a real move from the landing is saved and flushed', () {
      final ReaderSavedPositionBaseline b = ReaderSavedPositionBaseline()
        ..adoptLanding(section: 3, progress: 0.25);
      expect(b.shouldDebounceSave(section: 3, progress: 0.26), isTrue);
      expect(b.shouldFlush(section: 3, progress: 0.26), isTrue);
      expect(b.shouldDebounceSave(section: 4, progress: 0.25), isTrue);
      expect(b.shouldFlush(section: 4, progress: 0.25), isTrue);
    });

    test('after a save in this session the flush always reaches the '
        'repository (it writes the exact final anchor)', () {
      final ReaderSavedPositionBaseline b = ReaderSavedPositionBaseline()
        ..adoptLanding(section: 3, progress: 0.25)
        ..markSaved(section: 3, progress: 0.30);
      expect(b.isLanding, isFalse);
      expect(b.shouldDebounceSave(section: 3, progress: 0.3004), isFalse);
      expect(b.shouldFlush(section: 3, progress: 0.3004), isTrue);
    });

    test('reset drops the landing baseline', () {
      final ReaderSavedPositionBaseline b = ReaderSavedPositionBaseline()
        ..adoptLanding(section: 3, progress: 0.25)
        ..reset();
      expect(b.isLanding, isFalse);
      expect(b.shouldFlush(section: 3, progress: 0.25), isTrue);
    });
  });

  group('reader save path on a real DB', () {
    late FushiDatabase db;
    late ReaderPositionRepository repo;
    const int oldStamp = 1000;

    setUp(() async {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      repo = ReaderPositionRepository(db);
      await db.upsertReaderPosition(
        const ReaderPositionsCompanion(
          bookUid: Value<String>('book'),
          sectionIndex: Value<int>(3),
          normCharOffset: Value<int>(2500),
          charOffset: Value<int>(640),
          updatedAt: Value<int>(oldStamp),
        ),
      );
    });

    tearDown(() async {
      await db.close();
    });

    /// 阅读器 `_persistPosition` 的落库段：归一化 → 仓储；返回是否换了新戳。
    Future<bool> persist(
      ReaderSavedPositionBaseline b, {
      required int section,
      required double progress,
      required int charOffset,
    }) {
      b.markSaved(section: section, progress: progress);
      final ({int normCharOffset, int? charOffset}) args =
          readerPositionSaveArgs(progress: progress, charOffset: charOffset);
      return repo.save(
        bookUid: 'book',
        sectionIndex: section,
        normCharOffset: args.normCharOffset,
        charOffset: args.charOffset,
      );
    }

    /// 阅读器开书恢复：读存档、把它当成已落盘基线。
    Future<
      ({ReaderSavedPositionBaseline baseline, double progress, int anchor})
    >
    open() async {
      final ReaderPosition saved = (await repo.findByBookUid('book'))!;
      final double progress = saved.normCharOffset / 10000.0;
      return (
        baseline: ReaderSavedPositionBaseline()
          ..adoptLanding(section: saved.sectionIndex, progress: progress),
        progress: progress,
        anchor: saved.charOffset ?? -1,
      );
    }

    test(
      'open, no paging, close: the row and its clock are untouched',
      () async {
        final (:baseline, :progress, :anchor) = await open();
        // 恢复落定后的实时采样（同一位置，带一点重排漂移）。
        final double live = progress + 0.0003;
        expect(
          baseline.shouldDebounceSave(section: 3, progress: live),
          isFalse,
        );
        // 关书 flush。
        if (baseline.shouldFlush(section: 3, progress: live)) {
          await persist(
            baseline,
            section: 3,
            progress: live,
            charOffset: anchor,
          );
        }
        final ReaderPositionRow r = (await db.getReaderPosition('book'))!;
        expect(r.updatedAt, oldStamp);
        expect(r.normCharOffset, 2500);
        expect(r.charOffset, 640);
      },
    );

    test('open and close at exactly the saved position: the repository '
        'itself refuses to restamp', () async {
      final (:baseline, :progress, :anchor) = await open();
      // 不经基线（例如其它入口直接落盘）原样再存也不换戳。
      final bool moved = await persist(
        baseline,
        section: 3,
        progress: progress,
        charOffset: anchor,
      );
      expect(moved, isFalse);
      expect((await db.getReaderPosition('book'))!.updatedAt, oldStamp);
    });

    test('a real page turn after opening writes and bumps the clock, and the '
        'close flush of that same spot does not restamp again', () async {
      final (:baseline, progress: _, anchor: _) = await open();
      const double turned = 0.31;
      expect(baseline.shouldDebounceSave(section: 3, progress: turned), isTrue);
      expect(
        await persist(baseline, section: 3, progress: turned, charOffset: 790),
        isTrue,
      );
      final ReaderPositionRow afterTurn = (await db.getReaderPosition('book'))!;
      expect(afterTurn.updatedAt, greaterThan(oldStamp));
      expect(afterTurn.normCharOffset, 3100);
      expect(afterTurn.charOffset, 790);

      // 关书 flush 同一位置：交给仓储，仓储比出没变，不再换戳。
      expect(baseline.shouldFlush(section: 3, progress: turned), isTrue);
      expect(
        await persist(baseline, section: 3, progress: turned, charOffset: 790),
        isFalse,
      );
      expect(
        (await db.getReaderPosition('book'))!.updatedAt,
        afterTurn.updatedAt,
      );
    });
  });
}
