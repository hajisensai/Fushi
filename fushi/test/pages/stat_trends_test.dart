import 'package:fushi_core/fushi_core.dart';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/stat_charts.dart';
import 'package:fushi/src/pages/implementations/stat_trends.dart';
import 'package:fushi/src/stats/stat_window.dart';

StatCalendar _kCal = const StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

StatDayData _day(String dateKey, int chars, int ms) =>
    StatDayData(dateKey: dateKey)
      ..chars = chars
      ..ms = ms;

/// 公历日期 → 1970-01-01 起的天数（Howard Hinnant 的 days_from_civil，纯整数，
/// 不碰 DateTime / 时区）。
int _daysFromCivil(int y, int m, int d) {
  final int yy = m <= 2 ? y - 1 : y;
  final int era = (yy >= 0 ? yy : yy - 399) ~/ 400;
  final int yoe = yy - era * 400;
  final int doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) ~/ 5 + d - 1;
  final int doe = yoe * 365 + yoe ~/ 4 - yoe ~/ 100 + doy;
  return era * 146097 + doe - 719468;
}

/// [_daysFromCivil] 的逆运算。
(int, int, int) _civilFromDays(int z) {
  final int zz = z + 719468;
  final int era = (zz >= 0 ? zz : zz - 146096) ~/ 146097;
  final int doe = zz - era * 146097;
  final int yoe = (doe - doe ~/ 1460 + doe ~/ 36524 - doe ~/ 146096) ~/ 365;
  final int doy = doe - (365 * yoe + yoe ~/ 4 - yoe ~/ 100);
  final int mp = (5 * doy + 2) ~/ 153;
  final int d = doy - (153 * mp + 2) ~/ 5 + 1;
  final int m = mp < 10 ? mp + 3 : mp - 9;
  return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d);
}

/// 纯整数的 ISO 周参照：周四所在年份即 ISO 周年，周号 = 周四在该年的第几天 / 7。
String _referenceIsoWeekKey(int day) {
  // 1970-01-01 是周四：ISO 星期（周一 = 1）。
  final int weekday = (day + 3) % 7 + 1;
  final int thursday = day + 4 - weekday;
  final int isoYear = _civilFromDays(thursday).$1;
  final int week = (thursday - _daysFromCivil(isoYear, 1, 1)) ~/ 7 + 1;
  return '$isoYear-W${week.toString().padLeft(2, '0')}';
}

void main() {
  group('computeCph', () {
    test('chars per hour from chars + ms', () {
      // 3600 字 / 1 小时 = 3600 cph。
      expect(computeCph(3600, 3600000), closeTo(3600, 0.001));
      // 1800 字 / 0.5 小时 = 3600 cph。
      expect(computeCph(1800, 1800000), closeTo(3600, 0.001));
    });

    test('zero ms yields null (no div-by-zero, no speed)', () {
      expect(computeCph(500, 0), isNull);
      expect(computeCph(0, 0), isNull);
    });

    test('zero chars with valid duration yields 0', () {
      expect(computeCph(0, 3600000), 0);
    });

    // BUG-1107：样本时长门槛。用户实况「1.1 万字 · 几十秒脏行」外推出
    // 1619597 字/时的爆表速度——不足 kMinCphSampleMs（1 分钟）一律 null。
    test('sub-minute sample yields null (BUG-1107 爆表根因)', () {
      // 11000 字 / 25 秒 → 旧口径外推 158 万 cph，新口径无有效速度。
      expect(computeCph(11000, 25000), isNull);
      expect(computeCph(2213, 1), isNull);
    });

    test('exactly kMinCphSampleMs passes the gate', () {
      expect(computeCph(100, kMinCphSampleMs), closeTo(6000, 0.001));
    });

    test('minMs is overridable', () {
      expect(computeCph(100, 1000, minMs: 1000), closeTo(360000, 0.001));
      expect(computeCph(100, 999, minMs: 1000), isNull);
    });

    test('StatTrendPoint.cph folds sub-threshold samples to 0 for charts', () {
      final StatTrendPoint dirty = StatTrendPoint(
        bucketKey: '2026-07-25',
        label: '07-25',
        chars: 11000,
        ms: 25000,
      );
      expect(dirty.cph, 0);
      final StatTrendPoint ok = StatTrendPoint(
        bucketKey: '2026-07-24',
        label: '07-24',
        chars: 3600,
        ms: 3600000,
      );
      expect(ok.cph, closeTo(3600, 0.001));
    });
  });

  group('isoWeekKey', () {
    test('mid-year date maps to ISO week', () {
      // 2026-06-15 是周一，属第 25 周。
      expect(isoWeekKey('2026-06-15'), '2026-W25');
      // 同周周日 2026-06-21 仍是第 25 周。
      expect(isoWeekKey('2026-06-21'), '2026-W25');
    });

    test('early January may belong to previous ISO year', () {
      // 2021-01-01 是周五，属 2020 年第 53 周（ISO）。
      expect(isoWeekKey('2021-01-01'), '2020-W53');
    });

    test('first ISO week of a year', () {
      // 2026-01-01 是周四 -> 2026 第 1 周。
      expect(isoWeekKey('2026-01-01'), '2026-W01');
    });

    test('malformed key returns input unchanged', () {
      expect(isoWeekKey('garbage'), 'garbage');
    });

    // BUG-5070：本地时间算日差时，夏令时那 23 小时被 `inDays` 向下取整，夏令时期间
    // 每周的周号少一、开始夏令时的那周与下一周并成一桶（只在有夏令时的时区复现）。
    // 用纯整数日历算的参照逐日对照 2000–2040 年，任何时区都必须一致。
    test('every day 2000-2040 matches an integer-only ISO week reference', () {
      final List<String> mismatches = <String>[];
      for (
        int day = _daysFromCivil(2000, 1, 1);
        day <= _daysFromCivil(2040, 12, 31);
        day++
      ) {
        final (int y, int m, int d) = _civilFromDays(day);
        final String key =
            '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}'
            '-${d.toString().padLeft(2, '0')}';
        final String expected = _referenceIsoWeekKey(day);
        final String actual = isoWeekKey(key);
        if (actual != expected) mismatches.add('$key: $actual != $expected');
      }
      expect(mismatches, isEmpty);
    });

    test('weeks around DST starts stay separate buckets', () {
      // 2026-03-08 美国 / 2026-03-29 欧洲开始夏令时：前后各一周必须是两个桶。
      final List<StatTrendPoint> us = aggregateTrend(
        <StatDayData>[
          _day('2026-03-05', 1, 0), // W10（周四，夏令时前）
          _day('2026-03-12', 2, 0), // W11（周四，夏令时后）
        ],
        StatTrendGranularity.weekly,
        _kCal,
      );
      // 周桶键 = 该周第一天（默认周一，[StatWindow.weekStartOf]），横轴标签仍是 ISO 周号。
      expect(us.map((StatTrendPoint p) => p.bucketKey), <String>[
        '2026-03-02',
        '2026-03-09',
      ]);
      expect(us.map((StatTrendPoint p) => p.label), <String>['W10', 'W11']);
      final List<StatTrendPoint> eu = aggregateTrend(
        <StatDayData>[
          _day('2026-03-26', 1, 0), // W13
          _day('2026-04-02', 2, 0), // W14
        ],
        StatTrendGranularity.weekly,
        _kCal,
      );
      expect(eu.map((StatTrendPoint p) => p.bucketKey), <String>[
        '2026-03-23',
        '2026-03-30',
      ]);
      expect(eu.map((StatTrendPoint p) => p.label), <String>['W13', 'W14']);
    });

    // CI 机器多是 UTC、没有夏令时，上面两条在那里测不出回退；源码层再钉死
    // isoWeekKey 不构造本地时间（只许 DateTime.utc）。
    test('isoWeekKey never builds a local DateTime', () {
      final String source = File(
        'lib/src/pages/implementations/stat_trends.dart',
      ).readAsStringSync();
      final int start = source.indexOf('String isoWeekKey(');
      expect(start, isNonNegative);
      final int end = source.indexOf('\n}\n', start);
      final String body = source.substring(start, end);
      expect(
        RegExp(r'(?<![.\w])DateTime\(').hasMatch(body),
        isFalse,
        reason: '本地 DateTime 跨夏令时 difference().inDays 会少一天（BUG-5070）',
      );
    });
  });

  group('monthKey', () {
    test('extracts YYYY-MM', () {
      expect(monthKey('2026-06-07'), '2026-06');
      expect(monthKey('2026-12-31'), '2026-12');
    });

    test('malformed key returns input unchanged', () {
      expect(monthKey('2026'), '2026');
    });
  });

  group('aggregateTrend', () {
    final List<StatDayData> daily = <StatDayData>[
      _day('2026-06-15', 100, 3600000), // W25
      _day('2026-06-16', 200, 3600000), // W25
      _day('2026-06-22', 300, 3600000), // W26
    ];

    test('daily granularity keeps every day', () {
      final List<StatTrendPoint> pts = aggregateTrend(
        daily,
        StatTrendGranularity.daily,
        _kCal,
      );
      expect(pts.length, 3);
      expect(pts[0].chars, 100);
      expect(pts[0].label, '06-15');
      expect(pts[2].bucketKey, '2026-06-22');
    });

    test(
      'weekly granularity buckets by Monday weeks (ISO labels), sorted ascending',
      () {
        final List<StatTrendPoint> pts = aggregateTrend(
          daily,
          StatTrendGranularity.weekly,
          _kCal,
        );
        expect(pts.length, 2);
        expect(pts[0].bucketKey, '2026-06-15');
        expect(pts[0].chars, 300); // 100 + 200
        expect(pts[0].ms, 7200000);
        expect(pts[0].label, 'W25');
        expect(pts[1].bucketKey, '2026-06-22');
        expect(pts[1].chars, 300);
      },
    );

    test('weekly buckets follow the week start setting (Sunday)', () {
      _kCal = StatCalendar(
        dayResetHour: _kCal.dayResetHour,
        weekStartDay: DateTime.sunday,
      );
      addTearDown(
        () => _kCal = StatCalendar(
          dayResetHour: _kCal.dayResetHour,
          weekStartDay: DateTime.monday,
        ),
      );
      // 周日起：06-14（日）… 06-20（六）一周，06-21（日）起下一周。
      final List<StatTrendPoint> pts = aggregateTrend(
        <StatDayData>[
          _day('2026-06-15', 100, 0),
          _day('2026-06-20', 200, 0),
          _day('2026-06-21', 300, 0),
        ],
        StatTrendGranularity.weekly,
        _kCal,
      );
      expect(pts.map((StatTrendPoint p) => p.bucketKey), <String>[
        '2026-06-14',
        '2026-06-21',
      ]);
      expect(pts.map((StatTrendPoint p) => p.chars), <int>[300, 300]);
      expect(pts.map((StatTrendPoint p) => p.label), <String>[
        '06-14',
        '06-21',
      ]);
    });

    test('monthly granularity buckets by month', () {
      final List<StatDayData> twoMonths = <StatDayData>[
        _day('2026-05-31', 10, 0),
        _day('2026-06-01', 20, 0),
        _day('2026-06-15', 30, 0),
      ];
      final List<StatTrendPoint> pts = aggregateTrend(
        twoMonths,
        StatTrendGranularity.monthly,
        _kCal,
      );
      expect(pts.length, 2);
      expect(pts[0].bucketKey, '2026-05');
      expect(pts[0].chars, 10);
      expect(pts[0].label, '05');
      expect(pts[1].bucketKey, '2026-06');
      expect(pts[1].chars, 50);
    });

    test('cph getter on trend point uses aggregated chars/ms', () {
      final List<StatTrendPoint> pts = aggregateTrend(
        daily,
        StatTrendGranularity.weekly,
        _kCal,
      );
      // W25: 300 字 / 2 小时 = 150 cph。
      expect(pts[0].cph, closeTo(150, 0.001));
    });

    test('empty input yields empty', () {
      expect(
        aggregateTrend(<StatDayData>[], StatTrendGranularity.weekly, _kCal),
        isEmpty,
      );
    });
  });

  group('movingAverage', () {
    test('trailing average with full and partial windows', () {
      final List<double> out = movingAverage(<double>[1, 2, 3, 4], 2);
      // [1, (1+2)/2, (2+3)/2, (3+4)/2]
      expect(out, <double>[1.0, 1.5, 2.5, 3.5]);
    });

    test('window covers all earlier points when smaller than window', () {
      final List<double> out = movingAverage(<double>[2, 4, 6], 3);
      // [2, (2+4)/2, (2+4+6)/3]
      expect(out[0], 2.0);
      expect(out[1], 3.0);
      expect(out[2], 4.0);
    });

    test('window <= 1 returns a copy', () {
      final List<double> input = <double>[1, 2, 3];
      final List<double> out = movingAverage(input, 1);
      expect(out, input);
      expect(identical(out, input), isFalse);
    });

    test('empty input yields empty', () {
      expect(movingAverage(<double>[], 3), isEmpty);
    });
  });

  group('detectAnomalies', () {
    test('flags a clear outlier beyond mu + 2 sigma', () {
      // 一堆相近值 + 一个极端高值。
      final List<double> v = <double>[100, 102, 98, 101, 99, 1000];
      final List<bool> flags = detectAnomalies(v);
      expect(flags.last, isTrue);
      // 正常值不被标记。
      expect(flags.sublist(0, 5).any((bool b) => b), isFalse);
    });

    test('no anomalies when all values are similar', () {
      final List<bool> flags = detectAnomalies(<double>[
        100,
        101,
        99,
        100,
        102,
      ]);
      expect(flags.every((bool b) => !b), isTrue);
    });

    test('too few non-zero samples -> no flags', () {
      // 只有 2 个非零样本，不足 3 -> 全 false。
      expect(
        detectAnomalies(<double>[0, 5, 0, 9000]).every((bool b) => !b),
        isTrue,
      );
    });

    test('zero values never flagged as anomalies', () {
      final List<double> v = <double>[100, 102, 98, 0, 101];
      final List<bool> flags = detectAnomalies(v);
      expect(flags[3], isFalse);
    });

    test('all-zero yields all false without crashing', () {
      expect(
        detectAnomalies(<double>[0, 0, 0, 0]).every((bool b) => !b),
        isTrue,
      );
    });
  });

  group('bookProgressFraction', () {
    test('fills proportionally by the active sort metric', () {
      // 排序维度可为字数/时长/速度；纯函数只看传入的 metric 与 topMetric。
      expect(bookProgressFraction(50, 100), closeTo(0.5, 1e-9));
      expect(bookProgressFraction(100, 100), closeTo(1.0, 1e-9));
      expect(bookProgressFraction(0, 100), 0);
    });

    test('time metric (ms) and speed metric (cph) use same ratio rule', () {
      // 时长维度：30 分钟 / 60 分钟。
      expect(bookProgressFraction(1800000, 3600000), closeTo(0.5, 1e-9));
      // 速度维度：150 cph / 300 cph。
      expect(bookProgressFraction(150, 300), closeTo(0.5, 1e-9));
    });

    test('zero topMetric yields 0 (no div-by-zero when sort metric is 0)', () {
      // 例如按速度排序但第一名也无有效时长 -> topMetric 0。
      expect(bookProgressFraction(0, 0), 0);
      expect(bookProgressFraction(5, 0), 0);
    });

    test('clamps to [0, 1]', () {
      expect(bookProgressFraction(150, 100), 1);
      expect(bookProgressFraction(-10, 100), 0);
    });
  });
}
