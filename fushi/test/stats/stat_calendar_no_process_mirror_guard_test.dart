// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'package:flutter_test/flutter_test.dart';

import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

/// 拍板 design-widget-profile-stat-window 的结构守卫：统计的「周起始日」与「统计日界」
/// 是 **Profile 设置**，只按值（`StatCalendar`）随调用传递，不许再出现进程级静态镜像。
///
/// 此前 `StatWindow.weekStartDay` / `FushiDatabase.statDayResetHour` 是从激活配置镜像来的
/// 进程级静态量（偏好仓库与服务端各登记一条 `PrefMirror` 往里写），统计代码读它们——钉到
/// 非激活配置的桌面小组件只能按激活配置的周 / 日界算。镜像删掉后，任何一处把它加回来
/// 都会让「按配置各算各的」再次静默失效（行为测试只在两份配置设置不同时才看得出），
/// 所以用源码扫描钉住三条：
///
///   A. 不许有可变的静态量承载周起始日 / 日界（名字含 weekStart / dayReset / resetHour /
///      dayBoundary 的 `static` 非 const 非 final 字段）；
///   B. 不许登记以这两个偏好键为输入的 `PrefMirror`（镜像就是「进程级副本」本身）；
///   C. 这两个偏好键只在 `stat_calendar.dart`（`StatCalendar.fromPrefs` /
///      `resolveActiveStatCalendar` 的唯一读取点）、偏好仓库（getter / setter）与偏好键登记表
///      里出现，别处不许绕过 `StatCalendar` 自己读。
void main() {
  final List<SourceFile> sources = productDartSources();

  test('A. 周起始日 / 日界没有可变的静态量', () {
    final RegExp mutableStatic = RegExp(
      r'\bstatic\s+(?!const\b)(?!final\b)(?:late\s+)?[\w<>?, ]+\s+'
      r'_?\w*(?:weekStart|WeekStart|dayReset|DayReset|resetHour|ResetHour|'
      r'dayBoundary|DayBoundary)\w*\s*(?:=|;)',
    );
    final RegExp staticSetter = RegExp(
      r'\bstatic\s+set\s+\w*(?:weekStart|WeekStart|dayReset|DayReset|'
      r'resetHour|ResetHour)\w*\s*\(',
    );
    final List<String> hits = <String>[
      for (final SourceFile f in sources)
        for (final RegExp re in <RegExp>[mutableStatic, staticSetter])
          for (final RegExpMatch m in re.allMatches(f.masked))
            '${f.path}: ${m.group(0)}',
    ];
    expect(
      hits,
      isEmpty,
      reason:
          '周起始日 / 统计日界按值经 StatCalendar 传入（偏好仓库 / 设置视图的 '
          'statCalendar、FushiDatabase.resolveActiveStatCalendar），不许做成进程级静态量',
    );
  });

  test('B. 不许为这两个偏好键登记 PrefMirror', () {
    final RegExp mirror = RegExp(r'PrefMirror\s*\(', multiLine: true);
    final List<String> hits = <String>[];
    for (final SourceFile f in sources) {
      for (final RegExpMatch m in mirror.allMatches(f.masked)) {
        final int end = f.masked.length < m.start + 400
            ? f.masked.length
            : m.start + 400;
        final String body = f.text.substring(m.start, end);
        if (body.contains('kStatDayResetHourPrefKey') ||
            body.contains('kStatWeekStartPrefKey') ||
            body.contains("'stats_day_reset_hour'") ||
            body.contains("'stats_week_start'")) {
          hits.add(f.path);
        }
      }
    }
    expect(hits, isEmpty);
  });

  test('C. 两个偏好键只在 StatCalendar / 偏好仓库 / 键登记表里读写', () {
    const Set<String> allowed = <String>{
      '../packages/fushi_core/lib/src/database/stat_calendar.dart',
      '../packages/fushi_core/lib/src/database/database_tags_sync.part.dart',
      'lib/src/models/preferences_repository.dart',
      'lib/src/models/preference_keys.dart',
      // 首次开复习时「日界从没设过」才补默认 4 点：判的是键在不在，不是读值。
      'lib/src/models/app_model.dart',
    };
    final RegExp key = RegExp(
      r"kStatDayResetHourPrefKey|kStatWeekStartPrefKey|"
      r"'stats_day_reset_hour'|'stats_week_start'",
    );
    final List<String> hits = <String>[
      for (final SourceFile f in sources)
        if (!allowed.contains(f.path) && key.hasMatch(f.masked)) f.path,
    ];
    expect(
      hits,
      isEmpty,
      reason: '统计历法只经 StatCalendar.fromPrefs / resolveActiveStatCalendar 读出',
    );
  });
}
