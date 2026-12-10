import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 有声书播放状态的唯一读写口 [AudiobookStateStore]（第 3 批 I2，设计 §3.8）。
///
/// v182 的位置 / 调轴是「值键 + 戳键」两条偏好，BUG-4825 / BUG-5610 要靠专门的事务
/// 原语保证两键同一次提交；搬表后值与戳是同一行的两列。这里钉住搬表后仍要成立的
/// 语义：值没变不重盖戳（BUG-2328）、本机戳严格晚于已存戳、对端落地严格较新才写且
/// 平局保留本机、比较后写入（BUG-3537）、换编码不盖戳（BUG-3197）、设置逐列写不互相
/// 覆盖。
void main() {
  late FushiDatabase db;
  late AudiobookStateStore store;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    store = AudiobookStateStore(db);
  });

  tearDown(() => db.close());

  group('位置 recordLocalPosition', () {
    test('无记录读成 (0, 0)', () async {
      expect(await store.position('Book'), (positionMs: 0, updatedAtMs: 0));
    });

    test('位置与戳一行写下；位置没变什么都不写（BUG-2328）', () async {
      expect(await store.recordLocalPosition('Book', 1000), isTrue);
      final AudiobookPosition first = await store.position('Book');
      expect(first.positionMs, 1000);
      expect(first.updatedAtMs, greaterThan(0));

      expect(await store.recordLocalPosition('Book', 1000), isFalse);
      expect(await store.position('Book'), first);
    });

    test('写 0 到无记录的书不建行（无记录本来就读成 0）', () async {
      expect(await store.recordLocalPosition('Book', 0), isFalse);
      expect(await store.allPositions(), isEmpty);
    });

    test('已存戳来自时钟偏快的对端时，本机新位置的戳仍严格更新', () async {
      final int future = DateTime.now().millisecondsSinceEpoch + 4 * 60 * 1000;
      await store.putPosition('Book', positionMs: 800, stampMs: future);

      await store.recordLocalPosition('Book', 1200);

      final AudiobookPosition p = await store.position('Book');
      expect(p.positionMs, 1200);
      expect(p.updatedAtMs, greaterThan(future));
    });
  });

  group('位置 applyPositionIfNewer / compareAndSetPosition', () {
    test('旧戳与平局不覆盖，严格较新连同戳一起落地', () async {
      await store.putPosition('Book', positionMs: 300, stampMs: 100);

      expect(
        await store.applyPositionIfNewer('Book', positionMs: 9, stampMs: 99),
        isFalse,
      );
      expect(
        await store.applyPositionIfNewer('Book', positionMs: 9, stampMs: 100),
        isFalse,
      );
      expect(await store.position('Book'), (positionMs: 300, updatedAtMs: 100));

      expect(
        await store.applyPositionIfNewer('Book', positionMs: 9, stampMs: 101),
        isTrue,
      );
      expect(await store.position('Book'), (positionMs: 9, updatedAtMs: 101));
    });

    test('与本机写并发：拿着过期快照的比较后写入作废（BUG-3537）', () async {
      await store.recordLocalPosition('Book', 1000);
      final int snapshot = (await store.position('Book')).updatedAtMs;

      final Future<bool> local = store.recordLocalPosition('Book', 2000);
      final Future<bool> remote = store.compareAndSetPosition(
        'Book',
        expectedStampMs: snapshot,
        positionMs: 9000,
        stampMs: snapshot + 1,
      );

      expect(await local, isTrue);
      expect(await remote, isFalse);
      expect((await store.position('Book')).positionMs, 2000);
    });

    test('compareAndSetPosition 只给一项时另一项保持原值', () async {
      await store.putPosition('Book', positionMs: 500, stampMs: 10);

      expect(
        await store.compareAndSetPosition(
          'Book',
          expectedStampMs: 10,
          stampMs: 20,
        ),
        isTrue,
      );
      expect(await store.position('Book'), (positionMs: 500, updatedAtMs: 20));

      expect(
        await store.compareAndSetPosition(
          'Book',
          expectedStampMs: 20,
          positionMs: 700,
        ),
        isTrue,
      );
      expect(await store.position('Book'), (positionMs: 700, updatedAtMs: 20));
    });

    test('无记录时预期戳 0 命中、写下新行', () async {
      expect(
        await store.compareAndSetPosition(
          'Fresh',
          expectedStampMs: 0,
          positionMs: 42,
        ),
        isTrue,
      );
      expect(await store.position('Fresh'), (positionMs: 42, updatedAtMs: 0));
    });
  });

  group('位置 rebasePosition（BUG-3197）', () {
    test('换编码不盖戳；无记录 / 0 / 结果相同都不写', () async {
      expect(await store.rebasePosition('Book', (int c) => c + 1), isNull);
      await store.putPosition('Book', positionMs: 1000, stampMs: 55);

      expect(await store.rebasePosition('Book', (int c) => c + 500), (
        before: 1000,
        after: 1500,
      ));
      expect(await store.position('Book'), (positionMs: 1500, updatedAtMs: 55));
      expect(await store.rebasePosition('Book', (int c) => c), isNull);
    });
  });

  group('调轴', () {
    test('本机写：值没变不重盖戳；戳严格晚于已存戳', () async {
      final int future = DateTime.now().millisecondsSinceEpoch + 4 * 60 * 1000;
      await store.applyDelayIfNewer('Book', delayMs: 800, stampMs: future);

      expect(await store.recordLocalDelay('Book', -200), isTrue);
      final AudiobookDelay d = await store.delay('Book');
      expect(d.delayMs, -200);
      expect(d.updatedAtMs, greaterThan(future));

      expect(await store.recordLocalDelay('Book', -200), isFalse);
      expect(await store.delay('Book'), d);
    });

    test('对端落地：旧戳 / 平局不写，严格较新写', () async {
      await store.applyDelayIfNewer('Book', delayMs: 300, stampMs: 100);
      expect(
        await store.applyDelayIfNewer('Book', delayMs: 9, stampMs: 100),
        isFalse,
      );
      expect(
        await store.applyDelayIfNewer('Book', delayMs: 9, stampMs: 101),
        isTrue,
      );
      expect(await store.delay('Book'), (delayMs: 9, updatedAtMs: 101));
      expect(await store.allDelays(), <String, AudiobookDelay>{
        'Book': (delayMs: 9, updatedAtMs: 101),
      });
    });
  });

  group('播放设置', () {
    test('从未设置过的书读缺省值', () async {
      final AudiobookPlaybackPrefs p = await store.playbackPrefs('Never');
      expect(p.delayMs, 0);
      expect(p.speed, 1.0);
      expect(p.volume, 1.0);
      expect(p.followAudio, isTrue);
    });

    test('逐列写：写一列不动同一行的其它列，也不动调轴的戳', () async {
      await store.recordLocalDelay('Book', 250);
      final AudiobookDelay delay = await store.delay('Book');

      await store.setSpeed('Book', 1.5);
      await store.setVolume('Book', 0.4);
      await store.setFollowAudio('Book', false);

      final AudiobookPlaybackPrefs p = await store.playbackPrefs('Book');
      expect(p.speed, 1.5);
      expect(p.volume, 0.4);
      expect(p.followAudio, isFalse);
      expect(p.delayMs, 250);
      expect(await store.delay('Book'), delay);
    });
  });

  // 拍板台 SKqOPc00k6：「图片暂停」改成全局偏好，逐书列冻结、只剩一次性接续读。
  group('冻结列 image_pause_sec 的接续读', () {
    Future<void> writeLegacy(String key, int? sec, int updatedAt) => db
        .into(db.audiobookPlaybackSettings)
        .insertOnConflictUpdate(
          AudiobookPlaybackSettingsCompanion.insert(
            progressKey: key,
            imagePauseSec: Value<int?>(sec),
            updatedAt: updatedAt,
          ),
        );

    test('没有任何书写过 → null（调用方落出厂默认）', () async {
      expect(await store.legacyImagePauseSec(), isNull);
      await store.setSpeed('Book', 1.5);
      expect(await store.legacyImagePauseSec(), isNull, reason: '列为 NULL 的行不算');
    });

    test('取最近改过设置的那本书的值；显式写下的 0 也算', () async {
      await writeLegacy('Old', 12, 100);
      await writeLegacy('Newest', 0, 300);
      await writeLegacy('Mid', 7, 200);
      await writeLegacy('Unset', null, 400);
      expect(await store.legacyImagePauseSec(), 0);
    });

    test('同刻并列按 progress key 定序，结果确定', () async {
      await writeLegacy('b', 9, 100);
      await writeLegacy('a', 4, 100);
      expect(await store.legacyImagePauseSec(), 4);
    });
  });
}
