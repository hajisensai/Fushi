import 'dart:io';

import 'package:test/test.dart';

/// BUG-2219：统计页 / 首页在一轮加载里只许用**一个** `StatWindow`。
///
/// 此前聚合用加载时刻的窗口、时段卡谓词在点击时 `StatWindow(DateTime.now())` 现算
/// （首页反向：目标卡 build 时现取 todayKey、分子仍是旧聚合），跨午夜后「今日」卡有
/// 数、点开明细为空 / 首页目标环归零不再涨。修复：窗口存成字段（`_window` /
/// `_statWindow`），到下一个本地午夜排一次性 Timer 整页重聚合。
///
/// 守卫：四个页面文件里 `StatWindow(DateTime.now())` 只许出现在字段初值与加载入口
/// （`_loadFromDatabase` / `_load` / `_loadDashboardDataUnsafe`）里；「过去一周」
/// 与目标卡不得现算，且必须挂 `_midnightReload`。
void main() {
  const Map<String, String> pages = <String, String>{
    'reading_statistics_page.dart': '_loadFromDatabase',
    'video_statistics_page.dart': '_loadFromDatabase',
    'game_statistics_page.dart': '_load',
  };

  for (final MapEntry<String, String> e in pages.entries) {
    test('${e.key}：「过去一周」与聚合同一个窗口，跨午夜重聚合', () {
      final String src = File(
        'lib/src/pages/implementations/${e.key}',
      ).readAsStringSync();
      // 2026-10-09 时段卡删除后，页面上按「今日」切的只剩学习日历顶上的「过去
      // 一周」：它的 7 个统计日必须出自本轮加载时的 _window。
      expect(
        src,
        contains('window: _window,'),
        reason: 'BUG-2219：「过去一周」必须吃本轮加载时的 _window（日历段按它取 7 天）',
      );
      expect(
        src,
        contains('_midnightReload = Timer('),
        reason: 'BUG-2219：必须到下一个本地午夜整页重聚合',
      );
      expect(
        src,
        contains('_window.untilNextBoundary('),
        reason: 'BUG-2219：午夜时长只从本轮的 StatWindow（带所用配置的历法）取',
      );
      final RegExp anyNow = RegExp(r'StatWindow\(\s*DateTime\.now\(\),');
      // 只许字段初值一处（`StatWindow _window = StatWindow(DateTime.now(), …)`）。
      expect(
        anyNow.allMatches(src).length,
        1,
        reason: 'BUG-2219：${e.key} 里 StatWindow(DateTime.now()) 只许出现在字段初值',
      );
    });
  }

  test('home_dashboard_page.dart：目标卡 / 近 7 日日均吃 _statWindow，跨午夜重拉', () {
    final String src = File(
      'lib/src/pages/implementations/home_dashboard_page.dart',
    ).readAsStringSync();
    // 今日合计（_todayTotals，目标卡在 part 文件里取用）的今日键从字段窗口取，
    // 不现算 StatWindow.now。
    final String cells = File(
      'lib/src/pages/implementations/home_dashboard_widget_cells.part.dart',
    ).readAsStringSync();
    expect(src, contains('final String todayKey = _statWindow.todayKey;'));
    expect(cells, contains('= _todayTotals.chars;'));
    expect(cells, isNot(contains('StatWindow.now(')));
    // 午夜 Timer 经 StateResourceScope 的槽位登记（BUG-5604）：重排即取消上一个。
    expect(
      RegExp(
        r'ownTimer\(\s*Timer\(window\.untilNextBoundary\(window\.now\)',
      ).hasMatch(src),
      isTrue,
    );
    expect(src, contains('slot: #midnightReload'));
    // 窗口 = 本轮加载的锚时刻 + 此刻的历法：锚时刻只在字段初值与每轮载入时定，
    // 不在 build 里现取 DateTime.now() 建窗口。
    expect(
      RegExp(r'StatWindow\(\s*DateTime\.now\(\),').allMatches(src).length,
      0,
      reason: 'BUG-2219：首页的窗口只从锚时刻 _statAnchor 建',
    );
    expect(src, contains('StatWindow(_statAnchor, calendar)'));
    expect(src, contains('DateTime _statAnchor = DateTime.now();'));
  });
}
