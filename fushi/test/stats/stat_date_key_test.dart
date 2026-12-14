import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';

StatCalendar _cal(int resetHour, [int weekStart = DateTime.monday]) =>
    StatCalendar(dayResetHour: resetHour, weekStartDay: weekStart);

/// 「今日」重置时刻：dateKey 派生的唯一输入是所用配置的 [StatCalendar.dayResetHour]，
/// 写入时把时刻前移该小时数再取日历日；读取面全走 key 算术。历法按值传入，没有进程级
/// 静态量（拍板 design-widget-profile-stat-window）。
void main() {
  group('StatCalendar.dateKeyOf', () {
    test('重置 = 0：与日历日一致', () {
      expect(_cal(0).dateKeyOf(DateTime(2026, 9, 6, 0)), '2026-09-06');
      expect(_cal(0).dateKeyOf(DateTime(2026, 9, 6, 23, 59, 59)), '2026-09-06');
    });

    test('重置 = 4：凌晨 2 点属「昨日」、4 点整起属今日', () {
      final StatCalendar c = _cal(4);
      expect(c.dateKeyOf(DateTime(2026, 9, 6, 2)), '2026-09-05');
      expect(c.dateKeyOf(DateTime(2026, 9, 6, 3, 59, 59)), '2026-09-05');
      expect(c.dateKeyOf(DateTime(2026, 9, 6, 4)), '2026-09-06');
      expect(c.dateKeyOf(DateTime(2026, 9, 6, 23)), '2026-09-06');
    });

    test('重置跨月 / 跨年前移按日历', () {
      final StatCalendar c = _cal(6);
      expect(c.dateKeyOf(DateTime(2026, 3, 1, 5)), '2026-02-28');
      expect(c.dateKeyOf(DateTime(2026, 1, 1, 0, 30)), '2025-12-31');
    });

    test('两份历法互不影响（同一时刻各按各的日界）', () {
      final DateTime t = DateTime(2026, 9, 6, 2);
      expect(_cal(0).dateKeyOf(t), '2026-09-06');
      expect(_cal(4).dateKeyOf(t), '2026-09-05');
      expect(_cal(0).dateKeyOf(t), '2026-09-06');
    });
  });

  group('偏好原值换算', () {
    test('日界夹到 0..23、非 int 按 0', () {
      expect(StatCalendar.normalizeDayResetHour(99), 23);
      expect(StatCalendar.normalizeDayResetHour(-3), 0);
      expect(StatCalendar.normalizeDayResetHour(null), 0);
      expect(StatCalendar.normalizeDayResetHour('4'), 0);
    });

    test('周起始日不在 1..7 / 非 int 按周一', () {
      expect(StatCalendar.normalizeWeekStartDay(DateTime.sunday), 7);
      expect(StatCalendar.normalizeWeekStartDay(0), DateTime.monday);
      expect(StatCalendar.normalizeWeekStartDay(8), DateTime.monday);
      expect(StatCalendar.normalizeWeekStartDay(null), DateTime.monday);
    });

    test('fromPrefs：从一份偏好快照读出两项（非激活配置的设置视图同一条路）', () {
      final PrefsCore prefs = PrefsCore.fixed(<String, String>{
        kStatDayResetHourPrefKey: PrefCodec.encode(4),
        kStatWeekStartPrefKey: PrefCodec.encode(DateTime.sunday),
      }, liveValue: null);
      expect(StatCalendar.fromPrefs(prefs), _cal(4, DateTime.sunday));
      expect(
        StatCalendar.fromPrefs(
          PrefsCore.fixed(<String, String>{}, liveValue: null),
        ),
        _cal(0),
        reason: '两项都没设过 = 午夜 / 周一（用户设置的缺省，不是兜底）',
      );
    });
  });

  group('resolveActiveStatCalendar（写入侧，现读偏好表）', () {
    late FushiDatabase db;
    setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('不要求偏好缓存已装载，按表里的值派生', () async {
      expect(await db.resolveActiveStatCalendar(), _cal(0));
      await db.setPref(kStatDayResetHourPrefKey, PrefCodec.encode(5));
      await db.setPref(kStatWeekStartPrefKey, PrefCodec.encode(6));
      expect(await db.resolveActiveStatCalendar(), _cal(5, DateTime.saturday));
    });

    test('DB 层写入口按它派生 dateKey（活动事件、制卡）', () async {
      await db.setPref(kStatDayResetHourPrefKey, PrefCodec.encode(4));
      final int at = DateTime(2026, 9, 6, 2).millisecondsSinceEpoch;
      await db.addActivityEvent(
        eventType: kActivityAdded,
        mediaType: kActivityMediaBook,
        title: 't',
        timestampMs: at,
      );
      final List<ActivityEventRow> rows = await db
          .select(db.activityEvents)
          .get();
      expect(rows.single.dateKey, '2026-09-05');
    });
  });

  group('key 算术', () {
    test('statCalendarDayKeyOf 零填充、只看年月日', () {
      expect(
        FushiDatabase.statCalendarDayKeyOf(DateTime(2026, 7, 5)),
        '2026-07-05',
      );
      expect(
        FushiDatabase.statCalendarDayKeyOf(DateTime(2026, 7, 5, 1)),
        '2026-07-05',
        reason: '日历日 key 只看年月日，凌晨 1 点仍是 07-05',
      );
    });

    test('statDateKeyToDay 往返、非法格式抛 FormatException', () {
      expect(
        FushiDatabase.statDateKeyToDay('2026-09-06'),
        DateTime(2026, 9, 6),
      );
      expect(
        FushiDatabase.statCalendarDayKeyOf(
          FushiDatabase.statDateKeyToDay('2025-12-31'),
        ),
        '2025-12-31',
      );
      expect(
        () => FushiDatabase.statDateKeyToDay('2026-09'),
        throwsFormatException,
      );
    });

    test('statDateKeyPlusDays 跨月 / 跨年 / 负数', () {
      expect(FushiDatabase.statDateKeyPlusDays('2026-08-29', -6), '2026-08-23');
      expect(FushiDatabase.statDateKeyPlusDays('2026-01-03', -6), '2025-12-28');
      expect(FushiDatabase.statDateKeyPlusDays('2026-02-28', 1), '2026-03-01');
      expect(FushiDatabase.statDateKeyPlusDays('2026-12-31', 1), '2027-01-01');
      expect(FushiDatabase.statDateKeyPlusDays('2026-09-06', 0), '2026-09-06');
    });
  });

  group('untilNextBoundary', () {
    test('重置 = 0：等价于到次日 0 点', () {
      expect(
        _cal(0).untilNextBoundary(DateTime(2026, 8, 29, 15, 30)),
        const Duration(hours: 8, minutes: 30),
      );
      expect(
        _cal(0).untilNextBoundary(DateTime(2026, 8, 29)),
        const Duration(days: 1),
        reason: '恰在边界：下一次是次日，不是 0',
      );
    });

    test('重置 = 4：边界前取今日 4 点、边界后取次日 4 点', () {
      final StatCalendar c = _cal(4);
      expect(
        c.untilNextBoundary(DateTime(2026, 8, 29, 2)),
        const Duration(hours: 2),
      );
      expect(
        c.untilNextBoundary(DateTime(2026, 8, 29, 4)),
        const Duration(days: 1),
        reason: '恰在 4 点：下一次是次日 4 点',
      );
      expect(
        c.untilNextBoundary(DateTime(2026, 8, 29, 23)),
        const Duration(hours: 5),
      );
      expect(
        c.untilNextBoundary(DateTime(2026, 12, 31, 23)),
        const Duration(hours: 5),
        reason: '跨年',
      );
    });
  });
}
