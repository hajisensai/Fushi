import 'ledger.dart';

/// `fushi_stat_fact_reads_via_service` 的账。规则说明见
/// `lib/src/rules/stat_fact_reads_via_service.dart`。
///
/// 存量是 2026-12-01 纳入时的盘点（架构重构 Q2，stat-facts-no-resident-state）：
/// 都不是「自己读表算统计」——同步 / 导入要的是原始行本身（上 wire、按行合并、逐书
/// 对比）。只减不增，迁走就删行。
abstract final class StatFactReads {
  static const String ruleName = 'fushi_stat_fact_reads_via_service';

  /// 统计事实面读的全部统计行（`FushiDatabase` 上的方法名）：整表 / 跨媒体读、单书 /
  /// 单视频 / 单游戏的切片读、学习段的各种取法。别处要统计（含「最近观看」这类按
  /// 媒体的投影）一律走事实面。
  ///
  /// 与 [nonFactReads] 一起对齐 `packages/fushi_engine/lib/stats/` 实际调的库方法：
  /// 那里调到的每个 `FushiDatabase` 实例方法必须在两份清单之一
  /// （`test/stat_fact_reads_alignment_test.dart`），事实面新增一种读取不会漏进守卫。
  static const Set<String> factReads = <String>{
    // legacy 四表（v92 前，冻结只读）。
    'getAllReadingStatistics',
    'getReadingStatisticsForTitle',
    'getAllVideoWatchStatistics',
    'getVideoWatchStatisticsForMedia',
    'getAllReadingHourlyLogs',
    'getAllVideoHourlyLogs',
    'getHourlyLogsForDate',
    'getVideoHourlyLogsForDate',
    // 学习段（v92 起唯一写入面）。
    'getStudySegments',
    'getStudySegmentsForMedia',
    'getStudySegmentsByUids',
    'getStudySegmentLookupCounters',
    // 游玩（galgame_sessions）。
    'getGalgameDailySecondsByGame',
    'getRecentGalgameSessions',
    // 计数面。
    'getAllMiningStatistics',
    'getAllLookupMiningCounters',
    'getLookupMiningCountersForBook',
    'getFavoriteSentenceStatRows',
    // 活动流。
    'getRecentActivityEvents',
  };

  /// 事实面会调、但**不是**统计行读取的库方法：别处照常用（书表 / 游戏表 / 收藏词等
  /// 共享读取、Profile 与可见性判据、会话编辑的写入、后台连接）。名字 → 理由。
  static const Map<String, String> nonFactReads = <String, String>{
    'getEpubBookMetas': '书表瘦投影，书架 / 阅读器共用',
    'getAllGalgames': '游戏库表',
    'getGalgameSessionTitles': '已移除游戏的显示名快照',
    'getAllFavoriteWords': '收藏词本身（生词本 / 查词共用），事实面只数条数',
    'legacyStatsVisibleTo': 'legacy 可见性判据（清空统计也用）',
    'resolveActiveProfileId': '当前 Profile',
    'getOrCreateStudyDeviceId': '段的设备身份（写入方用）',
    'updateStudySession': '会话编辑（写）',
    'deleteStudySession': '会话编辑（写）',
    'deleteStudySessions': '会话编辑（写）',
    'backgroundConnection': '后台 isolate 接同一个库',
    'close': '后台 isolate 用完关掉自己那份连接',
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
      'fushi/lib/src/sync/sync_manager.dart',
      'getReadingStatisticsForTitle',
      1,
      '外部阅读器同步：本书 legacy 行与外部统计逐行合并',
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
