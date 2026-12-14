import 'dart:math' as math;

import 'package:fushi/src/pages/implementations/stat_charts.dart';
import 'package:fushi_core/fushi_core.dart' show StatCalendar;

/// 趋势聚合的粒度：日 / 周 / 月。阅读统计与视频统计共用。
enum StatTrendGranularity { daily, weekly, monthly }

/// 一个趋势数据点（按某粒度聚合后）：标签 + 字数 + 时长 + 阅读速度（cph）。
/// [label] 是该桶在横轴上的简短标签（日=MM-DD，周=周一起时 ISO 周号 `W25`、
/// 其余起始日为该周第一天 MM-DD，月=MM）。
/// [bucketKey] 是排序用的可字典序比较键（保证桶按时间升序）。
class StatTrendPoint {
  StatTrendPoint({
    required this.bucketKey,
    required this.label,
    required this.chars,
    required this.ms,
  });

  final String bucketKey;
  final String label;
  final int chars;
  final int ms;

  /// 该桶的阅读速度：字/小时（characters per hour）。样本不足（时长 <
  /// [kMinCphSampleMs]）折叠为 0——折线图纵轴需要 double，0 = 无有效速度，
  /// 不再让几秒的脏样本在速度维度画出爆表尖峰。
  double get cph => computeCph(chars, ms) ?? 0;
}

/// cph 计算的最小样本时长（ms）：不足 1 分钟的时长样本外推「字/小时」毫无统计
/// 意义（BUG-1107 用户截图「1619597 字/时」= 1.1 万字 ÷ 几十秒脏行外推），一律
/// 视为无有效速度。汇总卡、极值日、今日速度、按书行共用此一门槛。
const int kMinCphSampleMs = 60000;

/// 纯函数：阅读速度（字/小时）。样本时长不足 [minMs]（默认 [kMinCphSampleMs]，
/// 1 分钟）时返回 null——调用方显示占位符而不是把脏样本外推成爆表数字（BUG-1107）。
/// 汇总卡、按书、趋势点都经此一处计算，口径统一。
double? computeCph(int chars, int ms, {int minMs = kMinCphSampleMs}) {
  if (ms <= 0 || ms < minMs) return null;
  return chars / (ms / 3600000.0);
}

/// 纯函数：把 `2026-06-07` 形式的 dateKey 解析成 (year, month, day)。
/// 非法格式返回 null。统计行 dateKey 由 statDateKey 生成，恒为零填充合法格式，
/// 但解析仍做防御。
({int year, int month, int day})? parseStatDateKey(String dateKey) {
  final List<String> parts = dateKey.split('-');
  if (parts.length != 3) return null;
  final int? y = int.tryParse(parts[0]);
  final int? m = int.tryParse(parts[1]);
  final int? d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return null;
  if (m < 1 || m > 12 || d < 1 || d > 31) return null;
  return (year: y, month: m, day: d);
}

/// 纯函数：dateKey -> ISO 8601 周键 `YYYY-Www`（如 `2026-W25`）。
/// ISO 周：周一为一周首日，第 1 周是含当年第一个周四的那一周；故 1 月初的几天
/// 可能归属上一年的最后一周，年份用「ISO 周年」而非日历年。可字典序排序。
String isoWeekKey(String dateKey) {
  final parsed = parseStatDateKey(dateKey);
  if (parsed == null) return dateKey;
  // 用 UTC 日历日算：本地时间跨夏令时的那周 `difference().inDays` 会少一天（23 小时
  // 向下取整），把 6 月的日期算进上一周（stat_trends_test 在有夏令时的时区里红）。
  final DateTime date = DateTime.utc(parsed.year, parsed.month, parsed.day);
  // ISO weekday：周一=1 ... 周日=7。
  final int weekday = date.weekday;
  // 把日期挪到本周的周四（ISO 周年由周四所在年份决定）。
  final DateTime thursday = date.add(Duration(days: 4 - weekday));
  final int isoYear = thursday.year;
  // 该 ISO 周年第一个周四所在的 ISO 第 1 周。
  final DateTime jan1 = DateTime.utc(isoYear, 1, 1);
  final DateTime firstThursday = jan1.add(
    Duration(days: (4 - jan1.weekday + 7) % 7),
  );
  final int week = 1 + (thursday.difference(firstThursday).inDays ~/ 7);
  return '$isoYear-W${week.toString().padLeft(2, '0')}';
}

/// 纯函数：dateKey -> 月键 `YYYY-MM`（如 `2026-06`）。可字典序排序。
String monthKey(String dateKey) {
  final parsed = parseStatDateKey(dateKey);
  if (parsed == null) return dateKey;
  return '${parsed.year}-${parsed.month.toString().padLeft(2, '0')}';
}

/// 纯函数：把每日数据聚合到趋势点列表，按 [granularity] 决定桶大小。
/// [daily] 是按日期升序的 StatDayData（reading_statistics_page 的 _dailyData /
/// video 的 agg.daily 都已是升序 30 天）。空桶（chars==0 && ms==0）也保留以呈现
/// 完整时间轴。结果按 bucketKey 升序。
///
/// 周桶从 [calendar]（所看配置的统计历法）的周起始日起。
List<StatTrendPoint> aggregateTrend(
  List<StatDayData> daily,
  StatTrendGranularity granularity,
  StatCalendar calendar,
) {
  if (granularity == StatTrendGranularity.daily) {
    return daily
        .map(
          (StatDayData d) => StatTrendPoint(
            bucketKey: d.dateKey,
            label: d.dateKey.length >= 10 ? d.dateKey.substring(5) : d.dateKey,
            chars: d.chars,
            ms: d.ms,
          ),
        )
        .toList();
  }

  final Map<String, StatTrendPoint> buckets = <String, StatTrendPoint>{};
  final List<String> order = <String>[];
  for (final StatDayData d in daily) {
    final String key = granularity == StatTrendGranularity.weekly
        ? calendar.weekStartOf(d.dateKey)
        : monthKey(d.dateKey);
    final StatTrendPoint? existing = buckets[key];
    if (existing == null) {
      order.add(key);
      buckets[key] = StatTrendPoint(
        bucketKey: key,
        label: _trendLabel(key, granularity, calendar),
        chars: d.chars,
        ms: d.ms,
      );
    } else {
      buckets[key] = StatTrendPoint(
        bucketKey: key,
        label: existing.label,
        chars: existing.chars + d.chars,
        ms: existing.ms + d.ms,
      );
    }
  }
  order.sort();
  return order.map((String k) => buckets[k]!).toList();
}

/// 周/月桶的横轴短标签。周键是该周第一天的 dateKey（[StatCalendar.weekStartOf]，
/// 与「本周」/ 热力图同一个周起始日）：周一起时取 ISO 周号 `W25`（周一起的自然周
/// 恰是 ISO 周），其余起始日没有通行周号，取第一天 `MM-DD`。月键 `2026-06` 取 `06`。
String _trendLabel(
  String bucketKey,
  StatTrendGranularity granularity,
  StatCalendar calendar,
) {
  if (granularity == StatTrendGranularity.weekly) {
    if (calendar.weekStartDay == DateTime.monday) {
      final String iso = isoWeekKey(bucketKey);
      final int idx = iso.indexOf('W');
      return idx >= 0 ? iso.substring(idx) : iso;
    }
    return bucketKey.length >= 10 ? bucketKey.substring(5) : bucketKey;
  }
  final int dash = bucketKey.indexOf('-');
  return dash >= 0 ? bucketKey.substring(dash + 1) : bucketKey;
}

/// 纯函数：简单移动平均（trailing，窗口 [window]）。
/// 第 i 个输出 = values[max(0,i-window+1)..i] 的均值（前期窗口不足时用已有数据）。
/// [window] <= 1 时原样返回拷贝。空输入返回空。
List<double> movingAverage(List<double> values, int window) {
  if (values.isEmpty) return <double>[];
  if (window <= 1) return List<double>.of(values);
  final List<double> out = List<double>.filled(values.length, 0);
  for (int i = 0; i < values.length; i++) {
    final int start = math.max(0, i - window + 1);
    double sum = 0;
    for (int j = start; j <= i; j++) {
      sum += values[j];
    }
    out[i] = sum / (i - start + 1);
  }
  return out;
}

/// 纯函数：异常日检测。对非零样本求均值 mu 与总体标准差 sigma，标记偏离
/// 超过 mu ± [sigmaMultiple]*sigma 的点为异常（true）。
/// 全零或有效样本 < 3 或 sigma==0 时不标记任何点（返回全 false），
/// 避免在数据稀疏时误报。
List<bool> detectAnomalies(List<double> values, {double sigmaMultiple = 2.0}) {
  final List<bool> flags = List<bool>.filled(values.length, false);
  final List<double> nonZero = values
      .where((double v) => v > 0)
      .toList(growable: false);
  if (nonZero.length < 3) return flags;
  final double mu =
      nonZero.reduce((double a, double b) => a + b) / nonZero.length;
  double variance = 0;
  for (final double v in nonZero) {
    variance += (v - mu) * (v - mu);
  }
  variance /= nonZero.length;
  final double sigma = math.sqrt(variance);
  if (sigma == 0) return flags;
  final double hi = mu + sigmaMultiple * sigma;
  final double lo = mu - sigmaMultiple * sigma;
  for (int i = 0; i < values.length; i++) {
    final double v = values[i];
    if (v <= 0) continue; // 零值（无阅读）不算异常。
    if (v > hi || v < lo) flags[i] = true;
  }
  return flags;
}

/// 纯函数：按书列表进度条的填充比例（W1）。
/// [metric] 是该书在当前排序维度下的度量值，[topMetric] 是同维度下第一名（最大值）
/// 的度量值。保证填充维度与排序维度一致（字数/时长/速度）。
/// [topMetric] <= 0（无数据或速度为 0）时返回 0，避免除零；否则裁剪到 [0, 1]。
double bookProgressFraction(double metric, double topMetric) {
  if (topMetric <= 0) return 0;
  final double f = metric / topMetric;
  if (f < 0) return 0;
  if (f > 1) return 1;
  return f;
}

/// 纯函数：阅读目标进度比例（TODO-1046）。
/// [read] 为当前已读字符数，[goal] 为目标字符数。
/// [goal] <= 0 表示未设定/关闭，返回 null（调用方不渲染进度）。
/// [read] < 0 视作 0；否则返回 read/goal 并封顶到 [0, 1]。
double? goalProgressFraction(int read, int goal) {
  if (goal <= 0) return null;
  final int clampedRead = read < 0 ? 0 : read;
  final double f = clampedRead / goal;
  if (f > 1) return 1;
  return f;
}

/// 纯函数：是否达成阅读目标（TODO-1046）。
/// [goal] > 0 且 [read] >= [goal] 才算达成；[goal] <= 0 恒为 false。
bool goalReached(int read, int goal) {
  if (goal <= 0) return false;
  return read >= goal;
}
