import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';
import 'package:fushi/src/stats/stat_window.dart';
import 'package:fushi/src/stats/study_goal_period.dart';
import 'package:fushi/src/stats/study_goal_record.dart'
    show StudyGoal, StudyGoalId;
import 'package:fushi/src/stats/study_goals.dart'
    show studyGoalStatsCharsFactsFrom;

StatCalendar _kCal = const StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

/// 目标周期的窗口：每日 = 当天；每周 = 本自然周（周一起，与 [StatWindow.inWeek] /
/// [StatWindow.weekStartOf] 同一个「本周」）；每月 = 本日历月 1 日起。
void main() {
  group('StudyGoalPeriod wire', () {
    test('round-trips every value', () {
      for (final StudyGoalPeriod p in StudyGoalPeriod.values) {
        expect(StudyGoalPeriod.fromWire(p.wire), p);
      }
    });

    test('missing / unknown wire falls back to daily', () {
      expect(StudyGoalPeriod.fromWire(null), StudyGoalPeriod.daily);
      expect(StudyGoalPeriod.fromWire(''), StudyGoalPeriod.daily);
      expect(StudyGoalPeriod.fromWire('fortnightly'), StudyGoalPeriod.daily);
    });
  });

  group('studyGoalWindowStart / Contains', () {
    test(
      'year follows statistical today at the reset hour and includes leap day',
      () {
        const StatCalendar calendar = StatCalendar(
          dayResetHour: 4,
          weekStartDay: DateTime.sunday,
        );
        const StudyGoalPeriod year = StudyGoalPeriod.yearly;
        final String before = calendar.dateKeyOf(DateTime(2025, 1, 1, 3, 59));
        final String after = calendar.dateKeyOf(DateTime(2025, 1, 1, 4));
        expect(
          studyGoalWindowStart(year, before, calendar: calendar),
          '2024-01-01',
        );
        expect(
          studyGoalWindowEnd(year, before, calendar: calendar),
          '2024-12-31',
        );
        expect(
          studyGoalWindowDays(year, before, calendar: calendar),
          hasLength(366),
        );
        expect(
          studyGoalWindowDays(year, after, calendar: calendar),
          hasLength(365),
        );
        expect(
          studyGoalWindowContains(
            year,
            before,
            '2024-02-29',
            calendar: calendar,
          ),
          isTrue,
        );
        expect(
          studyGoalWindowContains(year, after, before, calendar: calendar),
          isFalse,
        );
        expect(
          studyGoalWindowContains(
            year,
            after,
            '2025-01-02',
            calendar: calendar,
          ),
          isFalse,
        );
      },
    );

    test('daily = the day itself', () {
      expect(
        studyGoalWindowStart(
          StudyGoalPeriod.daily,
          '2026-08-29',
          calendar: _kCal,
        ),
        '2026-08-29',
      );
      expect(
        studyGoalWindowContains(
          StudyGoalPeriod.daily,
          '2026-08-29',
          '2026-08-28',
          calendar: _kCal,
        ),
        isFalse,
      );
    });

    test('weekly = Monday..day (2026-08-29 is a Saturday)', () {
      expect(
        studyGoalWindowStart(
          StudyGoalPeriod.weekly,
          '2026-08-29',
          calendar: _kCal,
        ),
        '2026-08-24',
      );
      expect(
        studyGoalWindowStart(
          StudyGoalPeriod.weekly,
          '2026-08-24',
          calendar: _kCal,
        ),
        '2026-08-24',
      );
      // 周日仍属上周一开始的那周。
      expect(
        studyGoalWindowStart(
          StudyGoalPeriod.weekly,
          '2026-08-30',
          calendar: _kCal,
        ),
        '2026-08-24',
      );
      expect(
        studyGoalWindowStart(
          StudyGoalPeriod.weekly,
          '2026-08-29',
          calendar: _kCal,
        ),
        _kCal.weekStartOf('2026-08-29'),
      );
      for (final (String key, bool inside) in <(String, bool)>[
        ('2026-08-23', false),
        ('2026-08-24', true),
        ('2026-08-29', true),
        ('2026-08-30', false), // 未来日期不算
      ]) {
        expect(
          studyGoalWindowContains(
            StudyGoalPeriod.weekly,
            '2026-08-29',
            key,
            calendar: _kCal,
          ),
          inside,
          reason: key,
        );
      }
    });

    test('weekly window crosses a month boundary', () {
      // 2026-09-02 是周三 → 本周一 = 2026-08-31。
      expect(
        studyGoalWindowStart(
          StudyGoalPeriod.weekly,
          '2026-09-02',
          calendar: _kCal,
        ),
        '2026-08-31',
      );
    });

    test('monthly = 1st of the calendar month..day', () {
      expect(
        studyGoalWindowStart(
          StudyGoalPeriod.monthly,
          '2026-08-29',
          calendar: _kCal,
        ),
        '2026-08-01',
      );
      expect(
        studyGoalWindowStart(
          StudyGoalPeriod.monthly,
          '2026-09-01',
          calendar: _kCal,
        ),
        '2026-09-01',
      );
      expect(
        studyGoalWindowContains(
          StudyGoalPeriod.monthly,
          '2026-09-01',
          '2026-08-31',
          calendar: _kCal,
        ),
        isFalse,
      );
      expect(
        studyGoalWindowContains(
          StudyGoalPeriod.monthly,
          '2026-12-31',
          '2026-12-01',
          calendar: _kCal,
        ),
        isTrue,
      );
    });
  });

  group('week start (_kCal.weekStartDay)', () {
    tearDown(
      () => _kCal = StatCalendar(
        dayResetHour: _kCal.dayResetHour,
        weekStartDay: DateTime.monday,
      ),
    );

    // 2026-08-29 是周六，2026-08-30 是周日。
    test('Sunday start: the week of a Saturday begins the Sunday before', () {
      _kCal = StatCalendar(
        dayResetHour: _kCal.dayResetHour,
        weekStartDay: DateTime.sunday,
      );
      expect(_kCal.weekStartOf('2026-08-29'), '2026-08-23');
      expect(_kCal.weekStartOf('2026-08-30'), '2026-08-30');
      expect(
        studyGoalWindowStart(
          StudyGoalPeriod.weekly,
          '2026-08-29',
          calendar: _kCal,
        ),
        '2026-08-23',
      );
    });

    test('Saturday start: a Saturday starts its own week', () {
      _kCal = StatCalendar(
        dayResetHour: _kCal.dayResetHour,
        weekStartDay: DateTime.saturday,
      );
      expect(_kCal.weekStartOf('2026-08-29'), '2026-08-29');
      expect(_kCal.weekStartOf('2026-08-28'), '2026-08-22');
      expect(
        studyGoalWindowContains(
          StudyGoalPeriod.weekly,
          '2026-08-30',
          '2026-08-28',
          calendar: _kCal,
        ),
        isFalse,
      );
    });

    test('StatWindow.weekFromKey follows the week start', () {
      _kCal = StatCalendar(
        dayResetHour: _kCal.dayResetHour,
        weekStartDay: DateTime.sunday,
      );
      final StatWindow w = StatWindow(DateTime(2026, 8, 29, 12), _kCal);
      expect(w.weekFromKey, '2026-08-23');
      expect(w.prevWeekFromKey, '2026-08-16');
      expect(w.inWeek('2026-08-23'), isTrue);
      expect(w.inWeek('2026-08-22'), isFalse);
    });
  });

  test('HBK-AUDIT-219：统计页字数环读日面的起点 = 那条目标自己周期窗口的起点', () {
    StudyGoal chars(StudyGoalPeriod period) => StudyGoal(
      id: period.wire,
      metric: StudyGoalId.chars,
      period: period,
      target: 1000,
    );
    // 2026-08-29 是周六：周窗口从 08-24（周一）起，月窗口从 08-01 起。
    expect(
      studyGoalStatsCharsFactsFrom(null, '2026-08-29', _kCal),
      '2026-08-29',
    );
    expect(
      studyGoalStatsCharsFactsFrom(
        chars(StudyGoalPeriod.daily),
        '2026-08-29',
        _kCal,
      ),
      '2026-08-29',
    );
    expect(
      studyGoalStatsCharsFactsFrom(
        chars(StudyGoalPeriod.weekly),
        '2026-08-29',
        _kCal,
      ),
      studyGoalWindowStart(
        StudyGoalPeriod.weekly,
        '2026-08-29',
        calendar: _kCal,
      ),
    );
    expect(
      studyGoalStatsCharsFactsFrom(
        chars(StudyGoalPeriod.monthly),
        '2026-08-29',
        _kCal,
      ),
      '2026-08-01',
    );
  });
}
