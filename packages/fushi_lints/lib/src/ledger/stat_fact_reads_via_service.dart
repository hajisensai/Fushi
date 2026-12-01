import 'ledger.dart';

/// `fushi_stat_fact_reads_via_service` 的账。规则说明见
/// `lib/src/rules/stat_fact_reads_via_service.dart`。
///
/// 存量是 2026-12-01 纳入时的盘点（架构重构 Q2，stat-facts-no-resident-state）：
/// 都不是「自己读表算统计」——同步 / 导入要的是原始行本身（上 wire、按行合并、逐书
/// 对比），视频页「最近观看」是书架排序用的单表投影。只减不增，迁走就删行。
abstract final class StatFactReads {
  static const String ruleName = 'fushi_stat_fact_reads_via_service';

  /// 只为喂统计事实面而存在的整表 / 跨媒体读取（`FushiDatabase` 上的方法名）。后三个
  /// 是 legacy 小时表的按日读取与活动流读取，接替 `statistics_write_convergence_guard_test`
  /// 原 ③ 的源码扫描。
  static const Set<String> factReads = <String>{
    'getAllReadingStatistics',
    'getAllVideoWatchStatistics',
    'getAllReadingHourlyLogs',
    'getAllVideoHourlyLogs',
    'getStudySegments',
    'getGalgameDailySecondsByGame',
    'getAllMiningStatistics',
    'getAllLookupMiningCounters',
    'getStudySegmentLookupCounters',
    'getFavoriteSentenceStatRows',
    'getHourlyLogsForDate',
    'getVideoHourlyLogsForDate',
    'getRecentActivityEvents',
  };

  /// 统计模块本身：engine 的事实面（读库 + 派生 + 共享缓存）与 app 的统计口径层。
  static const List<String> statsModules = <String>[
    'packages/fushi_engine/lib/stats/',
    'fushi/lib/src/stats/',
  ];

  static const String _syncWire = '同步：原始行本身就是要上 wire / 按行合并的数据，不是统计派生';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/media/video/video_continue_watching.dart',
      'getAllVideoWatchStatistics',
      1,
      '「最近观看」书架排序投影（legacy 观看行的最后时刻），不是统计派生',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/home_video_page.dart',
      'getAllVideoWatchStatistics',
      2,
      '「最近观看」书架排序投影（与 video_continue_watching 同一个 buildVideoWatchRecency），不是统计派生',
    ),
    Allowance(
      'fushi/lib/src/sync/external_reader_import/external_reader_import_service.dart',
      'getAllReadingStatistics',
      1,
      '外部阅读器导入：与本地 legacy 行逐行合并',
    ),
    Allowance(
      'fushi/lib/src/sync/sync_compare_dialog.dart',
      'getAllReadingStatistics',
      1,
      '云同步对比框：按书数本地 legacy 行条数，与远端逐书对比',
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/aggregate_sync_service.dart',
      'getAllLookupMiningCounters',
      1,
      _syncWire,
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/aggregate_sync_service.dart',
      'getAllMiningStatistics',
      1,
      _syncWire,
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/aggregate_sync_service.dart',
      'getAllReadingHourlyLogs',
      2,
      _syncWire,
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/aggregate_sync_service.dart',
      'getAllReadingStatistics',
      1,
      _syncWire,
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/aggregate_sync_service.dart',
      'getAllVideoHourlyLogs',
      1,
      _syncWire,
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/aggregate_sync_service.dart',
      'getAllVideoWatchStatistics',
      1,
      _syncWire,
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/aggregate_sync_service.dart',
      'getStudySegments',
      1,
      _syncWire,
    ),
    // ALLOWANCES-END
  ];

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    // 读统计的全部 Dart 层：app、无头引擎、服务端（都挂了本插件）。fushi_core 是这些
    // 读取的定义处，不在作用域内。
    scope: <String>[
      'fushi/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_server/lib/',
    ],
    kinds: factReads,
    allowances: exemptions,
    uncounted: <String, List<String>>{
      for (final String read in factReads) read: statsModules,
    },
  );
}
