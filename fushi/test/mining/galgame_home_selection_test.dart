import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/mining/galgame_home_selection.dart';
import 'package:fushi/src/stats/stat_window.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_facts.dart';

StatFact _game(String id, String dateKey, int seconds, {int chars = 0}) =>
    StatFact(
      mediaKind: kActivityMediaGame,
      mediaKey: id,
      title: id,
      format: '',
      dateKey: dateKey,
      hour: -1,
      ms: seconds * 1000,
      chars: chars,
      pages: 0,
      lastActiveMs: 0,
    );

void main() {
  group('galgameRecentDaySeconds（BUG-5699）', () {
    final DateTime now = DateTime(2026, 12, 1, 15);
    final List<String> keys = StatWindow(now).lastDayKeys(7);
    final String today = keys.last;
    final String sixDaysAgo = keys.first;
    final String eightDaysAgo = FushiDatabase.statDateKeyPlusDays(today, -8);

    test('只计可见游戏：上锁 / 隐藏 / 已移出库的游戏不进今日与近 7 天', () {
      final List<int> days = galgameRecentDaySeconds(
        <StatFact>[
          _game('visible', today, 100),
          _game('visible', sixDaysAgo, 40),
          _game('locked', today, 900),
          _game('removed', sixDaysAgo, 700),
        ],
        visibleIds: <String>{'visible'},
        now: now,
      );
      expect(days, hasLength(7));
      expect(days.last, 100, reason: '今日只含可见游戏');
      expect(days.first, 40);
      expect(days.fold<int>(0, (int a, int b) => a + b), 140);
    });

    test('窗口外的日子、非游戏事实不进；同日多条相加；按统计日升序', () {
      final List<int> days = galgameRecentDaySeconds(
        <StatFact>[
          _game('g', eightDaysAgo, 500),
          _game('g', today, 30),
          _game('g', today, 20, chars: 999),
          const StatFact(
            mediaKind: kActivityMediaBook,
            mediaKey: 'g',
            title: 'g',
            format: '',
            dateKey: '2026-12-01',
            hour: -1,
            ms: 60000,
            chars: 0,
            pages: 0,
            lastActiveMs: 0,
          ),
        ],
        visibleIds: <String>{'g'},
        now: now,
      );
      expect(days, <int>[0, 0, 0, 0, 0, 0, 50]);
    });
  });
}
