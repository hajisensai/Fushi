import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_engine/media/collections/shelf_sort.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show JapaneseLanguage;

import '../helpers/test_platform_services.dart';
import '../helpers/real_until.dart';

/// BUG-777：继续阅读 hero 与书架「最近阅读」曾按 provider 列表序（=
/// `getAllEpubBooks` 的 importedAt 倒序）当「最近访问序」用——刚读过的老书永远
/// 选不中/排不前。锁死修复的两层：
/// ① [mostRecentlyReadCandidate] 纯选择器（hero 选「最后阅读时间」最大者）；
/// ② [bookLastReadAtProvider] 从真 DB 读 `reader_positions.updatedAt` 建映射，
///    invalidate 后能拿到重读书的新时间戳（关书 onSourceExit 的失效语义）。
/// 页面接线（hero/排序都消费该映射、假名次 seq 不回潮）由
/// `unified_collections_architecture_guard_test.dart` 的源码守卫锁。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('mostRecentlyReadCandidate（hero 选书纯选择器）', () {
    test('选最后阅读时间最大者，而非列表首位（列表首位=最近导入）', () {
      final String? hero = mostRecentlyReadCandidate(<String>[
        '新导入在读',
        '刚读过的老书',
      ], (String s) => s == '刚读过的老书' ? 200 : 100);
      expect(hero, '刚读过的老书', reason: '刚读的书必须赢过更晚导入的书（BUG-777 原症状）');
    });

    test('全部无时间戳（0）保留首个候选 = 旧行为退化（映射未加载时不闪变）', () {
      expect(
        mostRecentlyReadCandidate(<String>['a', 'b'], (String _) => 0),
        'a',
      );
    });

    test('空候选返回 null（无在读书 → 整块只剩统计）', () {
      expect(mostRecentlyReadCandidate(<String>[], (String _) => 0), isNull);
    });
  });

  group('lastReadAtForBookKey（bookKey → uid 换算一跳，BUG-2904）', () {
    const Map<String, int> lastReadAtByUid = <String, int>{
      'uid-imouto': 100,
      'uid-new': 200,
      'legacy-key': 50,
    };
    const Map<String, String> uidByKey = <String, String>{
      'imouto-life': 'uid-imouto',
      'new-book': 'uid-new',
    };

    test('bookKey 经换算表查 uid 键（裸 bookKey 直查恒为空即原症状）', () {
      expect(lastReadAtForBookKey(lastReadAtByUid, uidByKey, 'new-book'), 200);
      expect(lastReadAtByUid['new-book'], isNull);
    });

    test('hero 选刚读的新书，而非列表首位（= 最近导入的在读书）', () {
      final String? hero = mostRecentlyReadCandidate(
        <String>['imouto-life', 'new-book'],
        (String key) =>
            lastReadAtForBookKey(lastReadAtByUid, uidByKey, key) ?? 0,
      );
      expect(hero, 'new-book');
    });

    test('换算不上退回原键；null 键返回 null', () {
      expect(lastReadAtForBookKey(lastReadAtByUid, uidByKey, 'legacy-key'), 50);
      expect(lastReadAtForBookKey(lastReadAtByUid, uidByKey, null), isNull);
    });
  });

  group('bookLastReadAtProvider（真 DB 读 reader_positions.updatedAt）', () {
    late FushiDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      final AppModel appModel = AppModel(testPlatformServices())
        ..wireDatabaseForTesting(db);
      container = ProviderContainer(
        overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
      );
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('映射 = bookUid → updatedAt（EPUB 行走 uid、SRT 行沿用原键，一次批量查询）', () async {
      await db.upsertReaderPosition(
        const ReaderPositionsCompanion(
          bookUid: Value('老书'),
          sectionIndex: Value(3),
          normCharOffset: Value(5000),
          updatedAt: Value(200),
        ),
      );
      await db.upsertReaderPosition(
        const ReaderPositionsCompanion(
          bookUid: Value('新导入'),
          sectionIndex: Value(0),
          normCharOffset: Value(10),
          updatedAt: Value(100),
        ),
      );

      final Map<String, int> map = await container.read(
        bookLastReadAtProvider.future,
      );
      expect(map, <String, int>{'老书': 200, '新导入': 100});
    });

    test('重读后 invalidate 重取拿到新 updatedAt（关书 onSourceExit 失效语义）', () async {
      await db.upsertReaderPosition(
        const ReaderPositionsCompanion(
          bookUid: Value('书'),
          sectionIndex: Value(0),
          normCharOffset: Value(1),
          updatedAt: Value(1),
        ),
      );
      expect(
        await container.read(bookLastReadAtProvider.future),
        containsPair('书', 1),
      );

      await db.upsertReaderPosition(
        const ReaderPositionsCompanion(
          bookUid: Value('书'),
          sectionIndex: Value(2),
          normCharOffset: Value(9),
          updatedAt: Value(999),
        ),
      );
      container.invalidate(bookLastReadAtProvider);
      expect(
        await container.read(bookLastReadAtProvider.future),
        containsPair('书', 999),
        reason: '刚读完的书必须立即反映新时间戳，hero/最近阅读才不陈旧',
      );
    });

    // BUG-5332 G5：在线漫画只在作品页「标记已读」过的章不写 reader_positions，
    // 时刻表要并进章 readAt，且标记后（经 fushiBooksProvider 转手）即时失效重算。
    test('并进章 readAt（取大）；标记章已读后时刻表即时失效', () async {
      await db.upsertReaderPosition(
        const ReaderPositionsCompanion(
          bookUid: Value('书'),
          sectionIndex: Value(0),
          normCharOffset: Value(1),
          updatedAt: Value(5),
        ),
      );
      final ProviderSubscription<AsyncValue<List<MediaItem>>> books = container
          .listen(
            fushiBooksProvider(JapaneseLanguage.instance),
            (AsyncValue<List<MediaItem>>? _, AsyncValue<List<MediaItem>> _) {},
          );
      final ProviderSubscription<AsyncValue<Map<String, int>>> recency =
          container.listen(
            bookLastReadAtProvider,
            (
              AsyncValue<Map<String, int>>? _,
              AsyncValue<Map<String, int>> _,
            ) {},
          );
      await container.read(
        fushiBooksProvider(JapaneseLanguage.instance).future,
      );
      expect(await container.read(bookLastReadAtProvider.future), <String, int>{
        '书': 5,
      });

      await db.markMangaChaptersRead(
        bookUid: '在线漫画',
        chapterKeys: <String>['c1', 'c2'],
      );
      Map<String, int>? latest;
      await untilReal(
        () {
          latest = container.read(bookLastReadAtProvider).valueOrNull;
          return latest?.containsKey('在线漫画') ?? false;
        },
        what: 'bookLastReadAtProvider includes the online manga',
        interval: const Duration(milliseconds: 20),
      );
      expect(latest, containsPair('书', 5));
      expect(latest!['在线漫画'], greaterThan(0));
      books.close();
      recency.close();
    });
  });
}
