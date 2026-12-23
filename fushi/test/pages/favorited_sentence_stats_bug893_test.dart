import 'dart:io';

import 'package:fushi/src/stats/stat_window.dart';
import 'package:test/test.dart';
import 'package:fushi/src/pages/implementations/stat_activity.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

const StatCalendar _kCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

// BUG-893：阅读统计「收藏语句」计数恒为 0。根因——reader 书内收藏写入端不带 dateKey，
// 读取端又用 `dateKey != null` 过滤，把所有书内收藏滤光。修复：写入补 dateKey +
// 读取端回退 `dateKey ?? statDateKey(createdAt)`（createdAt 恒非空，已存无 dateKey 收藏也计入）。

/// 收藏句 → 计数面的行（生产读口 `getFavoriteSentenceStatRows` 的形状）。
List<FavoriteSentenceStatRow> _statRows(List<FavoriteSentence> favs) =>
    <FavoriteSentenceStatRow>[
      for (final FavoriteSentence s in favs)
        (
          source: s.source,
          dateKey: s.dateKey,
          createdAt: s.createdAt,
          bookKey: s.bookKey,
          bookTitle: s.bookTitle,
        ),
    ];

StatCounterFacts _facts(List<FavoriteSentenceStatRow> rows) => StatCounterFacts(
  mining: const <MiningStatisticRow>[],
  lookupCounters: const <LookupMiningCounterRow>[],
  favoriteWords: const <FavoriteWordRow>[],
  favoriteSentences: rows,
);

/// 阅读侧收藏语句的分桶：直接走生产判据（[StatCounterFacts.favoriteSentenceEvents]，
/// 三个统计 tab 共用的那一个），不再在测试里复刻一份——复刻件与实现漂移时，测试会
/// 在实现已经坏掉的情况下继续绿。
StatActivityBuckets bucketFavoritedSentences(
  List<FavoriteSentence> favSentences,
  DateTime now,
) {
  return bucketActivityByDateKey(
    _facts(
      _statRows(favSentences),
    ).favoriteSentenceEvents(_kCal, source: StatSourceKind.book),
    StatWindow(now, _kCal),
  );
}

/// 视频侧同判据（BUG-893 的读取端回退此前只修了阅读侧）。
StatActivityBuckets bucketVideoFavoritedSentences(
  List<FavoriteSentence> favSentences,
  DateTime now,
) {
  return bucketActivityByDateKey(
    _facts(
      _statRows(favSentences),
    ).favoriteSentenceEvents(_kCal, source: StatSourceKind.video),
    StatWindow(now, _kCal),
  );
}

void main() {
  final DateTime now = DateTime(2026, 7, 18, 20, 0, 0);

  group('favorited sentence bucketing (read-side fallback)', () {
    test('无 dateKey 的书内收藏按 createdAt 计入（修复前恒 0）', () {
      final favs = <FavoriteSentence>[
        FavoriteSentence(
          text: 'あ',
          bookTitle: 'B',
          createdAt: DateTime(2026, 7, 18, 9),
        ),
        FavoriteSentence(
          text: 'い',
          bookTitle: 'B',
          createdAt: DateTime(2026, 7, 18, 10),
        ),
        FavoriteSentence(
          text: 'う',
          bookTitle: 'B',
          createdAt: DateTime(2026, 7, 17, 22),
        ),
      ];
      final b = bucketFavoritedSentences(favs, now);
      expect(b.all, 3, reason: '全部三条都应计入（修复前 dateKey==null 被滤 → 0）');
      expect(b.today, 2, reason: '今日创建两条');
      expect(b.week, 3);
    });

    test('显式 dateKey 优先于 createdAt', () {
      final favs = <FavoriteSentence>[
        FavoriteSentence(
          text: 'x',
          bookTitle: 'B',
          createdAt: DateTime(2026, 7, 10),
          dateKey: '2026-07-18', // 显式今天
        ),
      ];
      final b = bucketFavoritedSentences(favs, now);
      expect(b.today, 1);
    });

    test('视频来源收藏被排除（归视频统计）', () {
      final favs = <FavoriteSentence>[
        FavoriteSentence(
          text: 'v',
          bookTitle: 'V',
          createdAt: DateTime(2026, 7, 18),
          source: kFavoriteSentenceSourceVideo,
          dateKey: '2026-07-18',
        ),
        FavoriteSentence(
          text: 'b',
          bookTitle: 'B',
          createdAt: DateTime(2026, 7, 18),
        ),
      ];
      final b = bucketFavoritedSentences(favs, now);
      expect(b.all, 1, reason: '只书内那条计入');
    });

    // REGRESSION：旧读取逻辑（保留 dateKey != null 过滤）会把无 dateKey 的收藏全滤掉 → 0。
    test('旧过滤逻辑复刻：无 dateKey 收藏被滤成 0（坐实根因）', () {
      final favs = <FavoriteSentence>[
        FavoriteSentence(
          text: 'a',
          bookTitle: 'B',
          createdAt: DateTime(2026, 7, 18),
        ),
      ];
      final oldBuckets = bucketActivityByDateKey(
        favs
            .where(
              (s) =>
                  s.source != kFavoriteSentenceSourceVideo && s.dateKey != null,
            )
            .map((s) => (s.dateKey!, 1)),
        StatWindow(now, _kCal),
      );
      expect(oldBuckets.all, 0, reason: '旧逻辑漏掉无 dateKey 收藏');
      // 新逻辑修好。
      expect(bucketFavoritedSentences(favs, now).all, 1);
    });
  });

  group('video side shares the same fallback', () {
    test('无 dateKey 的视频收藏按 createdAt 计入（此前视频侧仍在漏）', () {
      final favs = <FavoriteSentence>[
        FavoriteSentence(
          text: 'v1',
          bookTitle: 'V',
          createdAt: DateTime(2026, 7, 18, 9),
          source: kFavoriteSentenceSourceVideo,
        ),
        FavoriteSentence(
          text: 'b1',
          bookTitle: 'B',
          createdAt: DateTime(2026, 7, 18, 9),
        ),
      ];
      final b = bucketVideoFavoritedSentences(favs, now);
      expect(b.today, 1, reason: '视频那条无 dateKey 也要计入');
      expect(b.all, 1, reason: '书内那条不算进视频域');
    });

    test('跨域（source 不传）= 两个域之和', () {
      final favs = <FavoriteSentence>[
        FavoriteSentence(
          text: 'v1',
          bookTitle: 'V',
          createdAt: DateTime(2026, 7, 18, 9),
          source: kFavoriteSentenceSourceVideo,
        ),
        FavoriteSentence(
          text: 'b1',
          bookTitle: 'B',
          createdAt: DateTime(2026, 7, 18, 9),
        ),
        FavoriteSentence(
          text: 'b2',
          bookTitle: 'B',
          createdAt: DateTime(2026, 7, 17, 9),
        ),
      ];
      final StatActivityBuckets all = bucketActivityByDateKey(
        _facts(_statRows(favs)).favoriteSentenceEvents(_kCal),
        StatWindow(now, _kCal),
      );
      expect(
        all.all,
        bucketFavoritedSentences(favs, now).all +
            bucketVideoFavoritedSentences(favs, now).all,
        reason: '总览 tab 的跨域数字必须恰好是两个域 tab 之和',
      );
      expect(all.all, 3);
    });
  });

  group('source guards (lock the fix)', () {
    test('reader 书内收藏写入端补了 dateKey', () {
      final String src = File(
        'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
      ).readAsStringSync();
      // 锚定方法「定义」（`Future<void> _toggleFavoriteSentence()`），不是它的调用点。
      final int def = src.indexOf('Future<void> _toggleFavoriteSentence(');
      expect(def, greaterThanOrEqualTo(0));
      // 锚定构造赋值（`= FavoriteSentence(`），避开方法名本身含 "FavoriteSentence("。
      final int ctor = src.indexOf('= FavoriteSentence(', def);
      expect(ctor, greaterThanOrEqualTo(0));
      // 构造块内（下一处 `);` 之前）出现 dateKey，取写入侧激活配置的统计日
      // （`FushiDatabase.resolveActiveStatDateKey`，与 DB 层派生 dateKey 同一来源）。
      final int ctorEnd = src.indexOf(');', ctor);
      final String region = src
          .substring(ctor, ctorEnd)
          .replaceAll(RegExp(r'\s+'), '');
      expect(
        region.contains(
          'dateKey:awaitappModel.database.resolveActiveStatDateKey(',
        ),
        isTrue,
        reason: 'BUG-893 回归：书内收藏不带 dateKey → 统计恒 0',
      );
    });

    test('读取端回退 createdAt，不再用 dateKey != null 过滤收藏语句', () {
      // 判据已从两个统计页收敛进 StatCounterFacts（总览 tab 也要同一份）。
      final String src =
          // stat_facts 已随引擎抽取搬走（cwd 是 fushi/，所以往上一级）。
          File(
            '../packages/fushi_engine/lib/stats/stat_facts.dart',
          ).readAsStringSync();
      expect(
        src.contains('s.dateKey ?? calendar.dateKeyOf(s.createdAt)'),
        isTrue,
        reason: 'BUG-893：读取端须回退 createdAt，兼容已存无 dateKey 收藏',
      );
      for (final String page in <String>[
        'lib/src/pages/implementations/reading_statistics_page.dart',
        'lib/src/pages/implementations/video_statistics_page.dart',
      ]) {
        expect(
          File(page).readAsStringSync().contains('s.dateKey != null'),
          isFalse,
          reason: '$page 不许再自己按 dateKey 非空过滤收藏语句',
        );
      }
    });
  });
}
