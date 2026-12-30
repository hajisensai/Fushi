import 'ledger.dart';

/// `fushi_stat_fact_reads_via_service` 的账。规则说明见
/// `lib/src/rules/stat_fact_reads_via_service.dart`。
///
/// 存量是 2026-12-01 纳入时的盘点（架构重构 Q2，stat-facts-no-resident-state）：
/// 都不是「自己读表算统计」——同步 / 导入要的是原始行本身（上 wire、按行合并、逐书
/// 对比），整库备份按表名搬行。只减不增，迁走就删行。
abstract final class StatFactReads {
  static const String ruleName = 'fushi_stat_fact_reads_via_service';

  /// 统计事实表：drift 表访问器名 → SQL 表名。两头按表划定：
  /// - `fushi_core` 数据库目录里碰到这些表的每个公开成员（`FushiDatabase` 的方法、
  ///   扩展方法、顶层函数、常量）都必须登记在 [factReads] 或 [nonFactReads]
  ///   （`test/stat_fact_reads_alignment_test.dart` 按表枚举）；
  /// - 目录之外直接碰表（表访问器、SQL 文本里的表名）由规则报，kind = SQL 表名
  ///   （[tableKinds]）。
  ///
  /// 不按「事实面调了谁」反推。收藏词 / 制卡句子表是内容本身（生词本、句库），不在其列；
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
    'readTableRevisions': '各表的写入修订号（缓存失效信号），不读统计行',
    'kStatFactTables': '各来源的表名（只给修订号点名用），不读统计行',
    'readRowChanges': '哪些行变过（只给行键，增量派生用），不读统计行',
    'getEpubBookMetas': '书表瘦投影，书架 / 阅读器共用',
    'getAllGalgames': '游戏库表',
    'hasGalgameSessionsForUndo': '撤销导入时的跨配置引用检查，只返回是否使用过，不向上层交付会话行',
    'bookStateRows': '下载书的撤销判据：两次取的行逐字比对有没有变过，不返回统计值给调用方汇总',
    'canUndoBookInsert': '书籍导入撤销的事务内保护，对阅读记录只判断有无，不返回或汇总统计行',
    'deleteMediaSource': '移除来源：经 canUndoBookInsert 判断未下载的占位书有没有使用痕迹，不返回或汇总统计行',
    'getGalgameSessionTitles': '已移除游戏的显示名快照',
    'getAllFavoriteWords': '收藏词本身（生词本 / 查词共用），事实面只数条数',
    'legacyStatsVisibleTo': 'legacy 可见性判据（清空统计也用）',
    'resolveActiveProfileId': '当前 Profile',
    'resolveActiveStatCalendar': '激活配置的统计历法（日界 / 周起始日）：读偏好表，不读统计行',
    'getOrCreateStudyDeviceId': '段的设备身份（写入方用）',
    'backgroundConnection': '后台 isolate 接同一个库',
    'close': '后台 isolate 用完关掉自己那份连接',
    // 写入面（计时器 / 计数器 / 同步写回 / 导入）。
    'addActivityEvent': _write,
    'addLookupCount': _write,
    'addMineCountPerBook': _write,
    'addMiningCount': _write,
    'recordMiningEvent': _write,
    'insertGalgameSession': _write,
    'insertManualStudyEntry': _write,
    'getStudyRecordsOverlapping': '手动补记写入前的查重：某个时段已有哪些记录，不汇总、不出统计数',
    'findManualStudyMediaKey': '手动补记沿用同名作品的身份键，不取任何统计数值',
    'upsertStudySegment': _write,
    'upsertStudySegmentsIfNewer': _syncWrite,
    'applyStudySegmentTombstone': _syncWrite,
    'applyStudySegmentTombstones': _syncWrite,
    'raiseLookupMiningCounters': _syncWrite,
    'raiseMiningCounts': _syncWrite,
    'raiseReadingHourlyLogs': _syncWrite,
    'raiseReadingStatistics': _syncWrite,
    'raiseVideoHourlyLogs': _syncWrite,
    'raiseVideoWatchStatistics': _syncWrite,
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
    'getFavoriteSentenceRowsAnchoredInBook': _favoriteSentence,
    'updateFavoriteSentenceAnchor': _favoriteSentence,
    'deleteAllFavoriteSentences': _favoriteSentence,
    'deleteFavoriteSentenceById': _favoriteSentence,
    // 变更信号 / 迁移。
    'watchDashboardDataChanges': _changeSignal,
    'watchFavoriteSentencesChanged': _changeSignal,
    'watchSavedEntriesChanged': _changeSignal,
    'migration': 'schema 迁移（建表 / 改列 / 回填）',
    // v187 台阶（段 7–9 加列 / 建表，#5049 / #5062 / #5063）：按名字的传递闭包经建表 / 表存在性探测
    // 连到统计表，本身不读统计行。
    'runV187Upgrade': 'schema 迁移：v187 台阶（加列 / 建表，不读统计行）',
    'runV188Upgrade': 'schema 迁移：v188 台阶（加列，不读统计行）',
    'runV189Upgrade': 'schema 迁移：v189 台阶（加列，不读统计行）',
    'runV190Upgrade': 'schema 迁移：v190 台阶（加列，不读统计行）',
    // 库体检 / 修复（database_check.dart）：设置页「检查数据库」的完整性检查与乱码
    // 书名修复，按行改写统计表（写）。
    'runDatabaseCheck': '库体检入口：完整性检查并调起统计行修复（写）',
    'repairLatin1MojibakeStatistics': '乱码书名修复：统计行逐字段 MAX 回剥层后的原桶（写）',
    // 名字与表同名的偏好键（v166 前收藏句存在偏好里），指的是偏好不是表。
    'kFavoriteSentencesPrefKey': '收藏句旧版偏好键名（与表同名，只给迁移阶梯与旧备份读偏好）',
    // 云同步的本地变更戳：没有书级进度的书（章节式漫画）按统计行最新修改时刻判「本书
    // 动没动过」，只取时刻、不出任何统计数。
    'getReadingStatisticsLatestModifiedByTitle':
        '云同步逐书变更戳：每个书名最新的统计修改时刻（不出统计数）',
    // 聚合同步的收取条件标记：报文里会出现哪些媒体（再问锁挡不挡），只取去重的媒体键。
    'getStudySyncMediaKeys': '同步收取条件：某种媒体有段 / 段墓碑的媒体键去重集合（不出统计行、不出统计数）',
    // v183 路径列盘点：登记不承载文件引用的文本列（表名 / 列名 + 理由），不读行。
    'kNotStoredPathTextColumns': '路径列盘点：列出不承载文件引用的文本列（只登记表名 / 列名，不读行）',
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

  static const String _backupMerge =
      '备份合并：按表把来源库的原始行 MERGE 进本库（整库备份的本职，搬行不派生统计）';

  static const String _backupMergeFacadeRow =
      '备份合并门面：把一行收藏句原始列解成模型（只借表访问器的行映射，不读行）';

  /// 备份合并门面（`BackupMergeTarget`）：它的可直写表登记（`BackupMergeTable`）就是
  /// 备份合并碰这几张统计表的定义处，只登记表名、不读行，这些表在这个文件里不计数。
  /// 不计数只盖定义处：引擎（`backup_merge/`）里每条读写这些表的 SQL 照常在使用处计数
  /// （[exemptions]）——写了字面表名的按字面量计，经登记常量转手的
  /// （`_mergeHourlyLogs(BackupMergeTable.readingHourlyLogs, …)` →
  /// `'UPDATE ${table.sql} …'`）由规则按常量值在引用处计（「经常量转手的表名」）。
  static const String backupMergeFacade =
      'fushi/lib/src/sync/backup_merge_target.dart';

  /// [backupMergeFacade] 的可直写表登记里列出的统计表。
  static const Set<String> backupMergeFacadeTables = <String>{
    'activity_events',
    'galgame_sessions',
    'lookup_mining_counters',
    'mining_statistics',
    'reading_hourly_logs',
    'reading_statistics',
    'study_segments',
    'video_hourly_logs',
    'video_watch_statistics',
  };

  static const String _backupService =
      '备份：按表名清单导出 / 分类，按游戏 / 媒体删统计行（整库备份的本职，不派生统计）';

  static const String _backupServiceFavoritePrefKey =
      '收藏句旧版存放的偏好键名恰好也叫 favorite_sentences（冻结的存量偏好键，'
      '指的是偏好不是表）';

  static const String _backupRestore = '恢复：按表名数行数做恢复前后核对、整表替换收藏句内容（整库备份的本职）';

  static const String _backupTableRules = '备份分类表：表名 → 备份类别（只登记表名，不读行）';

  static const String _migrationManifest = '迁移清单：列出随库核对行数的表名（只登记表名，不读行）';

  static const String _changeTrigger =
      '首页收藏面板只订阅收藏句表的变更信号（tableUpdates 触发重读），不读行';

  /// 规则里「直接碰表」那一类命中的 kind：SQL 表名（[statTables] 的值）。
  static final Set<String> tableKinds = statTables.values.toSet();

  /// `fushi_core` 的数据库目录：统计读取方法与表的定义处，两类命中都不计数（它自己
  /// 「碰表的公开成员都得登记」由对齐测试按表钉住）。
  static const String databaseDir = 'packages/fushi_core/lib/src/database/';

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
      1,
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
    Allowance(
      'fushi/lib/src/migration/migration_manifest.dart',
      'mining_statistics',
      1,
      _migrationManifest,
    ),
    Allowance(
      'fushi/lib/src/migration/migration_manifest.dart',
      'reading_hourly_logs',
      1,
      _migrationManifest,
    ),
    Allowance(
      'fushi/lib/src/migration/migration_manifest.dart',
      'reading_statistics',
      1,
      _migrationManifest,
    ),
    Allowance(
      'fushi/lib/src/migration/migration_manifest.dart',
      'video_watch_statistics',
      1,
      _migrationManifest,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/home_favorites_panel.dart',
      'favorite_sentences',
      1,
      _changeTrigger,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      'activity_events',
      2,
      _backupMerge,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      'favorite_sentences',
      2,
      _backupMerge,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      'galgame_sessions',
      1,
      _backupMerge,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      'lookup_mining_counters',
      2,
      _backupMerge,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      'mining_statistics',
      2,
      _backupMerge,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      'reading_hourly_logs',
      1,
      _backupMerge,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      'reading_statistics',
      2,
      _backupMerge,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      'study_segments',
      5,
      _backupMerge,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      'video_hourly_logs',
      1,
      _backupMerge,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      'video_watch_statistics',
      2,
      _backupMerge,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge_target.dart',
      'favorite_sentences',
      1,
      _backupMergeFacadeRow,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service.dart',
      'activity_events',
      2,
      _backupService,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service.dart',
      'favorite_sentences',
      1,
      _backupServiceFavoritePrefKey,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service.dart',
      'galgame_sessions',
      2,
      _backupService,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service.dart',
      'lookup_mining_counters',
      1,
      _backupService,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service.dart',
      'mining_statistics',
      1,
      _backupService,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service.dart',
      'reading_hourly_logs',
      1,
      _backupService,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service.dart',
      'reading_statistics',
      1,
      _backupService,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service.dart',
      'study_segments',
      2,
      _backupService,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service.dart',
      'video_hourly_logs',
      1,
      _backupService,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service.dart',
      'video_watch_statistics',
      1,
      _backupService,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/restore.part.dart',
      'favorite_sentences',
      3,
      _backupRestore,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/table_rules.part.dart',
      'activity_events',
      1,
      _backupTableRules,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/table_rules.part.dart',
      'favorite_sentences',
      1,
      _backupTableRules,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/table_rules.part.dart',
      'galgame_sessions',
      1,
      _backupTableRules,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/table_rules.part.dart',
      'lookup_mining_counters',
      1,
      _backupTableRules,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/table_rules.part.dart',
      'mining_statistics',
      1,
      _backupTableRules,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/table_rules.part.dart',
      'reading_hourly_logs',
      1,
      _backupTableRules,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/table_rules.part.dart',
      'reading_statistics',
      1,
      _backupTableRules,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/table_rules.part.dart',
      'study_segments',
      1,
      _backupTableRules,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/table_rules.part.dart',
      'video_hourly_logs',
      1,
      _backupTableRules,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/table_rules.part.dart',
      'video_watch_statistics',
      1,
      _backupTableRules,
    ),
    // ALLOWANCES-END
  ];

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    // 能拿到 FushiDatabase 的全部 Dart 层（都挂了本插件）：app、无头引擎、服务端，
    // 以及依赖 fushi_core 的各包（含 fushi_core 自己——数据库目录之外也不许直接碰
    // 统计表）。数据库目录是定义处，见 [databaseDir]。
    scope: <String>[
      'fushi/lib/',
      'packages/fushi_anki/lib/',
      'packages/fushi_audio/lib/',
      'packages/fushi_core/lib/',
      'packages/fushi_dictionary/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_music/lib/',
      'packages/fushi_rwkv/lib/',
      'packages/fushi_server/lib/',
    ],
    kinds: <String>{...factReads, ...tableKinds},
    allowances: exemptions,
    uncounted: <String, List<String>>{
      for (final String read in factReads)
        read: <String>[...statsModules, databaseDir],
      for (final String table in tableKinds)
        table: <String>[
          databaseDir,
          if (backupMergeFacadeTables.contains(table)) backupMergeFacade,
        ],
    },
  );
}
