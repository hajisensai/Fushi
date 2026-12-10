import 'package:fushi/src/stats/stat_window.dart';
import 'package:fushi_core/fushi_core.dart';

// 统计来源标识 kStatSourceBook / kStatSourceVideo（命名统一 Phase 3.4）已挪进
// fushi_core 的 stat_source_kind.dart（同枚举 StatSourceKind）——它们是 schema
// 值域的一部分且写入点跨层。本文件只保留分桶/日期键等纯函数。

/// 把按日期分布的活动计数分桶到「今日 / 本周 / 本月 / 全部」。
///
/// 阅读统计与视频统计共用：收藏词条（每条 count=1）和制卡计数（每行已聚合的
/// count）都经此分桶，与 [computeVideoStats] 里完成数的区间判定保持同一套阈值。
class StatActivityBuckets {
  int today = 0;
  int week = 0;
  int month = 0;
  int all = 0;
}

/// 「今天」的统计 dateKey（按 [calendar] 的日界）。记账写入（[addMiningCount] 等）
/// 取此值：写的是激活配置，传激活配置的历法（偏好仓库的 `statCalendar`；只有库句柄
/// 时 `FushiDatabase.resolveActiveStatCalendar`）。
String statTodayKey(StatCalendar calendar) =>
    calendar.dateKeyOf(DateTime.now());

/// [now] 所属统计日的日历日（本地 0 点）：先按 [calendar] 的日界取 dateKey 再还原成
/// 日期。热力图等按「日历日」摆格子的地方用它当今日，不得用 `DateTime(y, m, d)` 合成
/// 午夜（重置时刻 = 4 点时凌晨 2 点仍属昨日）。
DateTime statTodayDay(DateTime now, StatCalendar calendar) =>
    FushiDatabase.statDateKeyToDay(calendar.dateKeyOf(now));

/// 纯函数：把 (dateKey, count) 事件按窗口 [w] 的今日/本周/本月/全部累加。
/// 窗口阈值只来自 [StatWindow]（v92：近 7 天恰 7 天、近 30 天恰 30 天）。
StatActivityBuckets bucketActivityByDateKey(
  Iterable<(String dateKey, int count)> events,
  StatWindow w,
) {
  final StatActivityBuckets b = StatActivityBuckets();
  for (final (String dateKey, int count) in events) {
    b.all += count;
    if (w.isToday(dateKey)) b.today += count;
    if (w.inWeek(dateKey)) b.week += count;
    if (w.inMonth(dateKey)) b.month += count;
  }
  return b;
}
