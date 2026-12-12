import '../prefs/prefs_core.dart';

/// 「统计日」重置整点的偏好键（int 0..23，默认 0 = 本地午夜）。随 Profile 走，
/// 读取只经 [StatCalendar.fromPrefs]。
const String kStatDayResetHourPrefKey = 'stats_day_reset_hour';

/// 「一周从星期几开始」的偏好键（int 1..7 = [DateTime.weekday]，默认 1 = 周一）。
/// 随 Profile 走，读取只经 [StatCalendar.fromPrefs]。
const String kStatWeekStartPrefKey = 'stats_week_start';

/// 一份 Profile 的统计历法：「今日」从几点开始（[dayResetHour]）与「一周」从星期几
/// 开始（[weekStartDay]）。时刻 → 统计日 dateKey、到下一个统计日边界的时长、自然周
/// 的第一天，全部只从这里派生。
///
/// **按值传递，没有进程级静态**（拍板 design-widget-profile-stat-window）：两项都是
/// Profile 设置，统计代码按「所用那份配置」取一个 [StatCalendar] 带着走——激活配置从
/// 偏好仓库 / 本连接的偏好缓存取，非激活配置（钉到别的配置的桌面小组件）从它的设置
/// 视图取，各算各的周与日界。此前它们是从激活配置镜像来的进程级静态量，钉到非激活
/// 配置的小组件只能按激活配置的周 / 日界算。
///
/// 纯日历算术（`statCalendarDayKeyOf` / `statDateKeyToDay` / `statDateKeyPlusDays`）
/// 与历法设置无关，仍是 `FushiDatabase` 的静态函数。
final class StatCalendar {
  /// [dayResetHour] 须在 0..23、[weekStartDay] 须在 1..7（偏好原值先经
  /// [normalizeDayResetHour] / [normalizeWeekStartDay]，[StatCalendar.fromPrefs] 已做）。
  const StatCalendar({required this.dayResetHour, required this.weekStartDay})
    : assert(
        dayResetHour >= dayResetHourMin && dayResetHour <= dayResetHourMax,
        'dayResetHour out of 0..23',
      ),
      assert(
        weekStartDay >= DateTime.monday && weekStartDay <= DateTime.sunday,
        'weekStartDay out of 1..7',
      );

  /// 从一份偏好（激活配置的 live 缓存，或非激活配置设置视图上的固定快照）读出历法。
  /// 偏好未装载时照 [PrefsCore] 的约定抛错，不拿默认值冒充用户设置。
  factory StatCalendar.fromPrefs(PrefsCore prefs) => StatCalendar(
    dayResetHour: normalizeDayResetHour(
      prefs.getUntyped(kStatDayResetHourPrefKey),
    ),
    weekStartDay: normalizeWeekStartDay(
      prefs.getUntyped(kStatWeekStartPrefKey),
    ),
  );

  /// 历法读自的偏好键（[StatCalendar.fromPrefs] 读的正是这两项）。按键订阅偏好变化的
  /// 一方（激活配置历法的 Riverpod 入口）只经这里认键，不另写键名。
  static const Set<String> prefKeys = <String>{
    kStatDayResetHourPrefKey,
    kStatWeekStartPrefKey,
  };

  static const int dayResetHourMin = 0;
  static const int dayResetHourMax = 23;

  /// 偏好原值 → 重置整点（缺省 / 非 int = 0，越界收进 0..23）。偏好仓库与
  /// [StatCalendar.fromPrefs] 共用这一个换算。
  static int normalizeDayResetHour(Object? raw) =>
      raw is int ? raw.clamp(dayResetHourMin, dayResetHourMax) : 0;

  /// 偏好原值 → 周起始日（缺省 / 非 int / 不在 1..7 = 周一）。
  static int normalizeWeekStartDay(Object? raw) =>
      raw is int && raw >= DateTime.monday && raw <= DateTime.sunday
      ? raw
      : DateTime.monday;

  /// 「今日」从几点开始（0..23，0 = 本地午夜）。
  final int dayResetHour;

  /// 一周从星期几开始（[DateTime.monday] … [DateTime.sunday]）。
  final int weekStartDay;

  /// 统计日分组键（`yyyy-MM-dd`）：时刻 [d] 所属的**统计日**——按本地墙钟把小时减去
  /// [dayResetHour] 后取日历日（墙钟减法而不是 Duration 减法，DST 切换日不会多算 /
  /// 少算一小时）。重置 = 4 时凌晨 2 点仍属前一天。
  ///
  /// **只给时刻用**。要拿「某个日历日」的键（热力图格子 / 近 N 天 / streak 回溯）走
  /// `FushiDatabase.statDateKeyPlusDays` 做键算术，别把 `DateTime(y,m,d)` 这种合成的
  /// 午夜塞进来——重置整点非 0 时它会落到前一天。
  String dateKeyOf(DateTime d) => _calendarDayKeyOf(
    DateTime(d.year, d.month, d.day, d.hour - dayResetHour, d.minute),
  );

  /// 从 [now] 起到下一个统计日边界（下一次 `dayResetHour:00`）的时长，恒 > 0。
  /// 统计页 / 首页 / 小组件用它排跨日重算（BUG-2181）。按日历取下一个整点（DST
  /// 切换日不是恰 24h）。
  Duration untilNextBoundary(DateTime now) {
    DateTime next = DateTime(now.year, now.month, now.day, dayResetHour);
    if (!next.isAfter(now)) {
      next = DateTime(now.year, now.month, now.day + 1, dayResetHour);
    }
    return next.difference(now);
  }

  /// [weekday]（[DateTime.weekday]，1 = 周一 … 7 = 周日）在本周里是第几天
  /// （0 = 周起始日 [weekStartDay] … 6）。热力图的行、趋势的周桶、小组件热力图的
  /// 首行偏移都从这里取，不各自假设周一。
  int dayOfWeek(int weekday) => (weekday - weekStartDay) % 7;

  /// [dateKey] 所在自然周的第一天（dateKey 口径）。「本周」、学习目标的周窗口与范围条
  /// 的「周」都从这一处取，「本周」只有一个定义。
  String weekStartOf(String dateKey) {
    final DateTime day = _dateKeyToDay(dateKey);
    return _calendarDayKeyOf(
      DateTime(day.year, day.month, day.day - dayOfWeek(day.weekday)),
    );
  }

  /// [day]（日历日，本地午夜）所在自然周的第一天（本地午夜）。按日历日做加减，不受
  /// 夏令时切换影响。
  DateTime weekStartOfDay(DateTime day) =>
      DateTime(day.year, day.month, day.day - dayOfWeek(day.weekday));

  static String _calendarDayKeyOf(DateTime day) =>
      '${day.year}-${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';

  static DateTime _dateKeyToDay(String dateKey) {
    final List<String> parts = dateKey.split('-');
    if (parts.length != 3) throw FormatException('bad dateKey', dateKey);
    return DateTime(
      int.parse(parts[0]),
      int.parse(parts[1]),
      int.parse(parts[2]),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is StatCalendar &&
      other.dayResetHour == dayResetHour &&
      other.weekStartDay == weekStartDay;

  @override
  int get hashCode => Object.hash(dayResetHour, weekStartDay);

  @override
  String toString() =>
      'StatCalendar(dayResetHour: $dayResetHour, weekStartDay: $weekStartDay)';
}
