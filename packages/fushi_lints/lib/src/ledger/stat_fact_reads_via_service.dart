import 'ledger.dart';

/// `fushi_stat_fact_reads_via_service` 的账。规则说明见
/// `lib/src/rules/stat_fact_reads_via_service.dart`。
///
/// 存量是 2026-12-01 纳入时的盘点（架构重构 Q2，stat-facts-no-resident-state）：
/// 都不是「自己读表算统计」——同步 / 导入要的是原始行本身（上 wire、按行合并、逐书
/// 对比）。只减不增，迁走就删行。
abstract final class StatFactReads {
  static const String ruleName = 'fushi_stat_fact_reads_via_service';

  /// 统计事实表：drift 表访问器名 → SQL 表名。`fushi_core` 库里碰到这些表的每个
  /// 公开方法都必须登记在 [factReads] 或 [nonFactReads]
  /// （`test/stat_fact_reads_alignment_test.dart` 按表枚举），守卫范围按表划定、不按
  /// 「事实面调了谁」反推。收藏词 / 制卡句子表是内容本身（生词本、句库），不在其列；
  /// 收藏句表的统计读取只有来源 / 收藏日三列（[factReads] 里的
  /// `getFavoriteSentenceStatRows`），其余是收藏句内容的增删改查。
  static const Map<String, String> statTables = <String, String>{
    'readingStatistics': 'reading_statistics',
    'readingHourlyLogs': 'reading_hourly_logs',
    'videoWatchStatistics': 'video_watch_statistics',
    'videoHourlyLogs': 'video_hourly_logs',
    'studySegments': 'study_segments',
    'galgameSessions': 'galgame_sessions',
    'activityEvents': 'activity_events',
    'miningStatistics': 'mining_statistics',
    'lookupMiningCounters': 'lookup_mining_counters',
    'favoriteSentences': 'favorite_sentences',
  };

  /// 统计行读取（`FushiDatabase` 上的方法名）：事实面读的整表 / 跨媒体读、单书 /
  /// 单视频 / 单游戏的切片读、学习段的各种取法，以及事实面之外仍有记账调用方的同表
  /// 聚合读（游戏库条目的游玩合计 / 详情页时间线与柱状图）。别处要统计（含「最近
  /// 观看」这类按媒体的投影）一律走事实面；记账的存量见 [exemptions]。
  ///
  /// 范围按表划定（[statTables]），不按「事实面调了谁」反推：
  /// `test/stat_fact_reads_alignment_test.dart` 枚举库里碰到统计表的每个公开方法，
  /// 要求它在本清单或 [nonFactReads] 之一，同时核对事实面实际调到的库方法。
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
    'getGalgamePlayTotals',
    'getGalgameSessions',
    'getGalgameDailySeconds',
    // 计数面。
    'getAllMiningStatistics',
    'getMiningStatisticsBySource',
    'getAllLookupMiningCounters',
    'getLookupMiningCountersBySource',
    'getLookupMiningCountersForBook',
    'getFavoriteSentenceStatRows',
    // 活动流。
    'getRecentActivityEvents',
  };

  /// 碰到统计表（或被事实面调到）、但**不是**统计行读取的库方法：名字 → 理由。
  /// 统计表的写入 / 删除 / 墓碑、同步原始行的写回、收藏句内容的增删改查、变更信号、
  /// 迁移，以及事实面要用的共享读取（书表 / 游戏表 / 收藏词、Profile 与可见性判据、
  /// 后台连接）。这些照常在哪都能调。
  static const Map<String, String> nonFactReads = <String, String>{
    // 事实面要用的共享读取 / 判据。
    'getEpubBookMetas': '书表瘦投影，书架 / 阅读器共用',
    'getAllGalgames': '游戏库表',
    'getGalgameSessionTitles': '已移除游戏的显示名快照',
    'getAllFavoriteWords': '收藏词本身（生词本 / 查词共用），事实面只数条数',
    'legacyStatsVisibleTo': 'legacy 可见性判据（清空统计也用）',
    'resolveActiveProfileId': '当前 Profile',
    'getOrCreateStudyDeviceId': '段的设备身份（写入方用）',
    'backgroundConnection': '后台 isolate 接同一个库',
    'close': '后台 isolate 用完关掉自己那份连接',
    // 写入面（计时器 / 计数器 / 同步写回 / 导入）。
    'addActivityEvent': _write,
    'addLookupCount': _write,
    'addMineCountPerBook': _write,
    'addMiningCount': _write,
    'addUnattributedHourlyReadingTime': _write,
    'recordMiningEvent': _write,
    'insertGalgameSession': _write,
    'upsertStudySegment': _write,
    'upsertStudySegmentsIfNewer': _syncWrite,
    'applyStudySegmentTombstone': _syncWrite,
    'setLookupCount': _syncWrite,
    'setMineCountPerBook': _syncWrite,
    'setMiningCount': _syncWrite,
    'setReadingHourlyLog': _syncWrite,
    'setReadingStatistic': _syncWrite,
    'setVideoHourlyLog': _syncWrite,
    'setVideoWatchStatistic': _syncWrite,
    // 会话编辑 / 删除 / 清空（写）。
    'updateStudySession': _delete,
    'deleteStudySession': _delete,
    'deleteStudySessions': _delete,
    'zeroStudySegmentsByUids': _delete,
    'zeroStudySegmentsOnDays': _delete,
    'deleteStatFactsOnDays': _delete,
    'deleteStudySegmentsForMedia': _delete,
    'deleteStudySegmentsForMediaKeys': _delete,
    'clearStudySegments': _delete,
    'clearAllActivityEvents': _delete,
    'clearAllGalgameStatistics': _delete,
    'clearAllReadingStatistics': _delete,
    'clearAllVideoStatistics': _delete,
    'deleteActivityEventsForTitle': _delete,
    'deleteGalgameSession': _delete,
    'deleteGameStatisticsForId': _delete,
    'deleteReadingStatisticsForTitle': _delete,
    'deleteVideoStatisticsForIdentities': _delete,
    'deleteVideoStatisticsForIdentity': _delete,
    'deleteGalgame': '删游戏：会话行留着、写显示名快照（写）',
    // 身份合并（写）：改写统计行上的媒体身份。
    'applyMusicTrackUidAliases': _identityMerge,
    'mergeDuplicateMusicTracks': _identityMerge,
    'mergeMusicTrackInto': _identityMerge,
    // 收藏句内容本身（句库的增删改查与条数），统计只读 getFavoriteSentenceStatRows。
    'countFavoriteSentences': _favoriteSentence,
    'findFavoriteSentenceByContent': _favoriteSentence,
    'getAllFavoriteSentenceRows': _favoriteSentence,
    'getFavoriteSentenceLockRows': _favoriteSentence,
    'getFavoriteSentenceRowById': _favoriteSentence,
    'getRecentFavoriteSentenceRows': _favoriteSentence,
    'insertFavoriteSentenceRow': _favoriteSentence,
    'replaceAllFavoriteSentenceRows': _favoriteSentence,
    'updateFavoriteSentenceColor': _favoriteSentence,
    'deleteAllFavoriteSentences': _favoriteSentence,
    'deleteFavoriteSentenceById': _favoriteSentence,
    // 变更信号 / 迁移。
    'watchDashboardDataChanges': _changeSignal,
    'watchFavoriteSentencesChanged': _changeSignal,
    'migration': 'schema 迁移（建表 / 改列 / 回填）',
  };

  static const String _write = '写入面：计时器 / 计数器落一条事实（写）';
  static const String _syncWrite = '同步 / 导入写回原始行（MAX / LWW 语义，写）';
  static const String _delete = '统计的编辑 / 删除 / 清空（写）';
  static const String _identityMerge = '媒体身份合并时改写统计行上的身份（写）';
  static const String _favoriteSentence = '收藏句内容本身（句库的增删改查与条数），不是统计计数';
  static const String _changeSignal = '只发「表变了」信号、不带数据（消费方再经事实面读）';

  /// 统计模块本身：engine 的事实面（读库 + 派生 + 共享缓存）与 app 的统计口径层。
  static const List<String> statsModules = <String>[
    'packages/fushi_engine/lib/stats/',
    'fushi/lib/src/stats/',
  ];

  static const String _galgameLibrary =
      '游戏库仓储：库条目的游玩合计（排序 / 卡片 / 详情 KPI）与详情页逐条会话时间线、'
      '单游戏柱状图。要的是每局会话次数与最后一局的结束时刻，事实面的游戏日面只有'
      '每日秒数（无会话数、无结束时刻），迁移需先给事实面加这两列';

  static const String _syncWire = '同步：原始行本身就是要上 wire / 按行合并的数据，不是统计派生';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/mining/galgame_repository.dart',
      'getGalgameDailySeconds',
      1,
      _galgameLibrary,
    ),
    Allowance(
      'fushi/lib/src/mining/galgame_repository.dart',
      'getGalgamePlayTotals',
      1,
      _galgameLibrary,
    ),
    Allowance(
      'fushi/lib/src/mining/galgame_repository.dart',
      'getGalgameSessions',
      1,
      _galgameLibrary,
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
