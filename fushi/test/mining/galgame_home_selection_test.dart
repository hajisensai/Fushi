import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/mining/galgame_home_selection.dart';
import 'package:fushi/src/stats/stat_window.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_facts.dart';

StatCalendar _kCal = const StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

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
    final List<String> keys = StatWindow(now, _kCal).lastDayKeys(7);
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
        window: StatWindow(now, _kCal),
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
        window: StatWindow(now, _kCal),
      );
      expect(days, <int>[0, 0, 0, 0, 0, 0, 50]);
    });

    // BUG-5700：重置整点 > 0 时，凌晨（00:00～重置整点）结束的游玩属于前一个
    // 统计日。会话日键由 DB 按统计日派生，指标窗口也按统计日切——两头同一语义，
    // 凌晨玩的这一局算进「今日」（此前写入按日历日，今日 / 本周都漏掉它）。
    test('重置整点 > 0：凌晨结束的会话经事实面计入今日', () async {
      final int savedResetHour = _kCal.dayResetHour;
      _kCal = StatCalendar(dayResetHour: 4, weekStartDay: _kCal.weekStartDay);
      addTearDown(
        () => _kCal = StatCalendar(
          dayResetHour: savedResetHour,
          weekStartDay: _kCal.weekStartDay,
        ),
      );
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      // 游玩会话行的日键由 DB 按激活配置的偏好派生。
      await db.setPref(kStatDayResetHourPrefKey, PrefCodec.encode(4));
      await db.upsertGalgame(
        GalgamesCompanion.insert(
          id: 'g',
          name: 'g',
          exePath: rootRegistry.toStored('/g/g.exe'),
          workdir: rootRegistry.toStored('/g'),
          addedAt: 0,
        ),
      );
      final DateTime end = DateTime(2026, 9, 15, 2, 30);
      await db.insertGalgameSession(
        gameId: 'g',
        startMs: end.millisecondsSinceEpoch - 600000,
        endMs: end.millisecondsSinceEpoch,
        durationSeconds: 600,
      );
      final StatFacts facts = await loadStatFacts(db, activityLimit: 0);
      final List<int> days = galgameRecentDaySeconds(
        facts.dailyGames,
        visibleIds: <String>{'g'},
        window: StatWindow(DateTime(2026, 9, 15, 3), _kCal),
      );
      expect(days.last, 600, reason: '03:00 仍是 9/14 这个统计日，02:30 那局算今日');
      expect(days.fold<int>(0, (int a, int b) => a + b), 600);
    });
  });
}
