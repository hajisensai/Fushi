// 统计域：阅读 / 视频 / 活动事件 / 游戏库 / 收藏 / 制卡 / 计数（God 类拆分 2026-08：part+mixin，仓库 reader_fushi
// part 先例；mixin 是真类成员——可被测试子类 override、虚分派正常
// （extension 方案在此翻车过）；私有 mixin 不进公共 API 面。
part of 'database.dart';

/// `galgames.play_status` 里「玩过」的值（Bangumi 收藏 type 2，见 [Galgames.playStatus]）。
const int kGalgamePlayStatusPlayed = 2;

/// v115：`galgames.completed_at` 的**唯一**判据（排行榜「读完时刻」）。
///
/// - 从非「玩过」变成「玩过」→ [now]（新行按上一状态 0 处理）；
/// - 保持「玩过」→ 原值不动（含 null：迁移回填不出日期的存量「玩过」保持日期未知，
///   不能因为用户随手重存一次就被盖成今天）；
/// - 离开「玩过」→ null。
///
/// 游戏库的状态写口和整行 upsert 共用此判据；
/// 调用方不直接写 `completedAt`。
int? resolveGalgameCompletedAt({
  required int previousStatus,
  required int? previousCompletedAt,
  required int nextStatus,
  required int now,
}) {
  if (nextStatus != kGalgamePlayStatusPlayed) return null;
  if (previousStatus == kGalgamePlayStatusPlayed) return previousCompletedAt;
  return now;
}

/// 激活 Profile 的偏好键（与 fushi 层 `ProfileRepository` 同一把 key）。统计
/// 分区键 `profile_id` 的写入时来源，见 [FushiDatabase.resolveActiveProfileId]。
const String kActiveProfileIdPrefKey = 'active_profile_id';

/// v105：legacy 统计家族（`reading_statistics` / `video_watch_statistics` /
/// `*_hourly_logs` / `activity_events` 的 read|watch|game 行）归属的 Profile id。
/// legacy 表冻结不加列，升级那一刻激活的 Profile 认领全部旧历史；读取面只对这个
/// Profile 露出 legacy 行。缺失（fresh 库从没升级过）= 没有归属 = 对所有 Profile
/// 可见（legacy 行只可能经旧端同步 / 备份进来，本就无从归属）。
///
/// 设备本地键：值是本库自增 id，绝不随 Profile 快照 / 备份 / 同步出境
/// （fushi 层 `ProfileKeys` / `SyncRepository.deviceLocalPrefKeys` 各排除一次）。
const String kStatLegacyProfileIdPrefKey = 'stats_legacy_profile_id';

/// BUG-3644：同步落地时「对端 Profile 名字 → 本机 Profile」的回退别名。对端某个
/// Profile 名在本机没有同名 Profile 时，它的段落进当时激活的 Profile；这里记下
/// `本机 Profile id → {对端名字}`，导出时该 Profile 的碑再以这些名字各发一份，碑
/// 才能在对端压到当初那批段（否则名字对不上的碑在对端被丢弃，两端永久分叉）。
/// JSON：`{"<profileId>": ["名字", ...]}`。
///
/// 设备本地键：值是本库自增 id，同 [kStatLegacyProfileIdPrefKey] 一样绝不出境。
const String kStudyProfileNameAliasesPrefKey = 'stats_profile_name_aliases';

mixin _FushiDbStatistics
    on
        _$FushiDatabase,
        _FushiDbPrefsMedia,
        _FushiDbContentMisc,
        _FushiDbTagsSync,
        _FushiDbMediaLinks {
  /// 读 [kStudyProfileNameAliasesPrefKey]：本机 Profile id → 落进它的对端名字。
  /// 坏值当空（只影响碑的别名副本，不影响数据本身）。
  Future<Map<int, Set<String>>> getStudyProfileNameAliases() async {
    final String? raw = await getPref(kStudyProfileNameAliasesPrefKey);
    if (raw == null || raw.isEmpty) return <int, Set<String>>{};
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return <int, Set<String>>{};
    }
    if (decoded is! Map<String, Object?>) return <int, Set<String>>{};
    final Map<int, Set<String>> out = <int, Set<String>>{};
    for (final MapEntry<String, Object?> e in decoded.entries) {
      final int? id = int.tryParse(e.key);
      final Object? names = e.value;
      if (id == null || names is! List<Object?>) continue;
      out[id] = <String>{
        for (final Object? n in names)
          if (n is String && n.isNotEmpty) n,
      };
    }
    return out;
  }

  /// 并入别名（只增不减；没有新名字时不写）。
  Future<void> addStudyProfileNameAliases(Map<int, Set<String>> added) async {
    if (added.isEmpty) return;
    final Map<int, Set<String>> current = await getStudyProfileNameAliases();
    bool changed = false;
    for (final MapEntry<int, Set<String>> e in added.entries) {
      final Set<String> names = current.putIfAbsent(e.key, () => <String>{});
      for (final String n in e.value) {
        if (n.isNotEmpty && names.add(n)) changed = true;
      }
    }
    if (!changed) return;
    await setPref(
      kStudyProfileNameAliasesPrefKey,
      jsonEncode(<String, List<String>>{
        for (final MapEntry<int, Set<String>> e in current.entries)
          '${e.key}': (e.value.toList()..sort()),
      }),
    );
  }

  // ── reading statistics ──────────────────────────────────────────
  /// OVERWRITE semantics: sets the row for (title, dateKey) to the absolute
  /// values in [stat]. Use this when the caller already holds the final total
  /// (e.g. sync merge). For incremental session deltas use
  /// [addReadingStatistic], which accumulates. Passing a delta here would
  /// silently reset the totals.
  /// 绝对值覆盖（同步/备份合并用）。**刻意不写 `pagesRead`**：页数是 v60 新增的本机
  /// 维度，跨设备 wire 契约不带它（[StatBucket] 要求两端字段集一致）。冲突更新只覆盖
  /// 三个老列，本地已记的页数不会被对端的「没有页数」抹成 0。
  Future<void> setReadingStatistic(ReadingStatisticsCompanion stat) =>
      into(readingStatistics).insert(
        stat,
        onConflict: DoUpdate(
          (old) => ReadingStatisticsCompanion(
            charactersRead: stat.charactersRead,
            readingTimeMs: stat.readingTimeMs,
            lastStatisticModified: stat.lastStatisticModified,
          ),
          target: [readingStatistics.title, readingStatistics.dateKey],
        ),
      );

  /// 同步落地：把一批 (title, dateKey) 逐列抬到 `max(已存, 给定)`，只增不减、幂等。
  ///
  /// 现值在同一事务里一次读齐、变化的行一次 [batch] 写回：判定与写入之间本机写不进来，
  /// 所以调用方先前算好的合并值即便已经陈旧，也盖不掉这期间本机刚记下的更大值。
  /// `pagesRead` 同 [setReadingStatistic] 不动。
  Future<void> raiseReadingStatistics(
    Iterable<ReadingStatisticsCompanion> stats,
  ) => transaction(() async {
    final List<ReadingStatisticsCompanion> inputs = stats.toList();
    if (inputs.isEmpty) return;
    final Map<(String, String), (int, int, int)> held =
        <(String, String), (int, int, int)>{
          for (final ReadingStatisticRow r in await getAllReadingStatistics())
            (r.title, r.dateKey): (
              r.charactersRead,
              r.readingTimeMs,
              r.lastStatisticModified,
            ),
        };
    final Set<(String, String)> changed = <(String, String)>{};
    for (final ReadingStatisticsCompanion s in inputs) {
      final (String, String) key = (s.title.value, s.dateKey.value);
      final (int, int, int)? old = held[key];
      final (int, int, int) next = (
        max(old?.$1 ?? 0, s.charactersRead.value),
        max(old?.$2 ?? 0, s.readingTimeMs.value),
        max(old?.$3 ?? 0, s.lastStatisticModified.value),
      );
      if (next == old) continue;
      held[key] = next;
      changed.add(key);
    }
    if (changed.isEmpty) return;
    await batch((Batch b) {
      for (final (String, String) key in changed) {
        final (int chars, int ms, int modified) = held[key]!;
        b.insert(
          readingStatistics,
          ReadingStatisticsCompanion.insert(
            title: key.$1,
            dateKey: key.$2,
            charactersRead: chars,
            readingTimeMs: ms,
            lastStatisticModified: modified,
          ),
          onConflict: DoUpdate<$ReadingStatisticsTable, ReadingStatisticRow>(
            (_) => ReadingStatisticsCompanion(
              charactersRead: Value(chars),
              readingTimeMs: Value(ms),
              lastStatisticModified: Value(modified),
            ),
            target: [readingStatistics.title, readingStatistics.dateKey],
          ),
        );
      }
    });
  });

  /// 全部逐日阅读统计行；[fromDateKey] 非 null 时只取统计日 ≥ 它的行。
  Future<List<ReadingStatisticRow>> getAllReadingStatistics({
    String? fromDateKey,
  }) {
    final SimpleSelectStatement<$ReadingStatisticsTable, ReadingStatisticRow>
    q = select(readingStatistics);
    if (fromDateKey != null) {
      q.where((t) => t.dateKey.isBiggerOrEqualValue(fromDateKey));
    }
    return (this as FushiDatabase)._runReadOnlySelect(q, readingStatistics);
  }

  /// 一本书（按统计行的 `title`）的全部逐日统计行。走 (title, dateKey) 唯一键的
  /// 前缀，不扫整表——同步每导入 / 导出一本书都要读它一次（jHQpTfjrNB）。
  Future<List<ReadingStatisticRow>> getReadingStatisticsForTitle(
    String title,
  ) => (select(
    readingStatistics,
  )..where(($ReadingStatisticsTable t) => t.title.equals(title))).get();

  /// 每个统计书名（行的 `title`）最新的 `lastStatisticModified`，一条分组查询读齐。
  ///
  /// 云同步给没有书级进度的书（章节式漫画）做「本书有没有变」的本地戳：它们只交换
  /// 阅读统计，统计文件名里的时间戳就是同一口径（各行 `lastStatisticModified` 取大）。
  Future<Map<String, int>> getReadingStatisticsLatestModifiedByTitle() async {
    final Expression<int> latest = readingStatistics.lastStatisticModified
        .max();
    final List<TypedResult> rows =
        await (selectOnly(readingStatistics)
              ..addColumns(<Expression<Object>>[
                readingStatistics.title,
                latest,
              ])
              ..groupBy(<Expression<Object>>[readingStatistics.title]))
            .get();
    return <String, int>{
      for (final TypedResult row in rows)
        row.read(readingStatistics.title)!: row.read(latest) ?? 0,
    };
  }

  // ── reading hourly logs ─────────────────────────────────────────
  /// 聚合同步落地阅读小时桶，只增不减、幂等；现值在同一事务里一次读齐、变化的桶一次
  /// [batch] 写回（理由同 [raiseReadingStatistics]）。两步顺序有意：
  ///
  /// ① [buckets]：按写入面拆分的桶，逐桶抬到 `max(已存, 给定)`。`format` 收裸串而非
  ///    [BookFormat]：wire 快照可能来自带未来新格式值的新版本端，逐字节保存、不折叠成
  ///    已知枚举。
  /// ② [totals]：某小时不分写入面的总量（旧端快照只有它）。超出本机该小时全部桶之和的
  ///    部分无法归因到任何写入面，累加进 `''`（未区分）桶。sum_f MAX_d ≥ MAX_d sum_f，
  ///    全新端环境差额恒 ≤ 0（绝不虚增）；重复应用同一快照差额为 0。
  Future<void> raiseReadingHourlyLogs({
    Iterable<({String dateKey, int hour, String format, int readingTimeMs})>
        buckets =
        const <
          ({String dateKey, int hour, String format, int readingTimeMs})
        >[],
    Iterable<({String dateKey, int hour, int readingTimeMs})> totals =
        const <({String dateKey, int hour, int readingTimeMs})>[],
  }) => transaction(() async {
    if (buckets.isEmpty && totals.isEmpty) return;
    final Map<(String, int, String), int> held = <(String, int, String), int>{};
    final Map<(String, int), int> sums = <(String, int), int>{};
    for (final ReadingHourlyLogRow r in await getAllReadingHourlyLogs()) {
      held[(r.dateKey, r.hour, r.format)] = r.readingTimeMs;
      final (String, int) slot = (r.dateKey, r.hour);
      sums[slot] = (sums[slot] ?? 0) + r.readingTimeMs;
    }
    final Set<(String, int, String)> changed = <(String, int, String)>{};
    void raise((String, int, String) key, int value) {
      final int? old = held[key];
      if (old != null && value <= old) return;
      held[key] = value;
      final (String, int) slot = (key.$1, key.$2);
      sums[slot] = (sums[slot] ?? 0) + value - (old ?? 0);
      changed.add(key);
    }

    for (final b in buckets) {
      raise((b.dateKey, b.hour, b.format), b.readingTimeMs);
    }
    for (final t in totals) {
      final int deficit = t.readingTimeMs - (sums[(t.dateKey, t.hour)] ?? 0);
      if (deficit <= 0) continue;
      final (String, int, String) key = (t.dateKey, t.hour, '');
      raise(key, (held[key] ?? 0) + deficit);
    }
    if (changed.isEmpty) return;
    await batch((Batch b) {
      for (final (String, int, String) key in changed) {
        final int value = held[key]!;
        b.insert(
          readingHourlyLogs,
          ReadingHourlyLogsCompanion.insert(
            dateKey: key.$1,
            hour: key.$2,
            readingTimeMs: value,
            format: Value(key.$3),
          ),
          onConflict: DoUpdate<$ReadingHourlyLogsTable, ReadingHourlyLogRow>(
            (_) => ReadingHourlyLogsCompanion(readingTimeMs: Value(value)),
            target: [
              readingHourlyLogs.dateKey,
              readingHourlyLogs.hour,
              readingHourlyLogs.format,
            ],
          ),
        );
      }
    });
  });

  Future<List<ReadingHourlyLogRow>> getHourlyLogsForDate(String dateKey) =>
      (select(
        readingHourlyLogs,
      )..where((t) => t.dateKey.equals(dateKey))).get();

  /// 逐行读取全部阅读小时日志，供云聚合同步 materialize 快照（TODO-1056 phase B）
  /// 与统计事实面；[fromDateKey] 非 null 时只取统计日 ≥ 它的行。
  Future<List<ReadingHourlyLogRow>> getAllReadingHourlyLogs({
    String? fromDateKey,
  }) {
    final SimpleSelectStatement<$ReadingHourlyLogsTable, ReadingHourlyLogRow>
    q = select(readingHourlyLogs);
    if (fromDateKey != null) {
      q.where((t) => t.dateKey.isBiggerOrEqualValue(fromDateKey));
    }
    return q.get();
  }

  /// [raiseReadingHourlyLogs] 的单桶形态。
  Future<void> setReadingHourlyLog({
    required String dateKey,
    required int hour,
    required int readingTimeMs,
    required String format,
  }) => raiseReadingHourlyLogs(
    buckets: [
      (
        dateKey: dateKey,
        hour: hour,
        format: format,
        readingTimeMs: readingTimeMs,
      ),
    ],
  );

  // ── video watch statistics ──────────────────────────────────────
  /// 全部逐日观看统计行；[fromDateKey] 非 null 时只取统计日 ≥ 它的行。
  Future<List<VideoWatchStatisticRow>> getAllVideoWatchStatistics({
    String? fromDateKey,
  }) {
    final SimpleSelectStatement<
      $VideoWatchStatisticsTable,
      VideoWatchStatisticRow
    >
    q = select(videoWatchStatistics);
    if (fromDateKey != null) {
      q.where((t) => t.dateKey.isBiggerOrEqualValue(fromDateKey));
    }
    return (this as FushiDatabase)._runReadOnlySelect(q, videoWatchStatistics);
  }

  /// 一个视频的 legacy 逐日观看行：`book_uid` 命中，无身份行（NULL / ''）按
  /// [orTitle] 回退——与 `statFactBelongsToBook` 同一口径（[orTitle] 为 null / 空 =
  /// 不回退）。统计侧栏按视频读，不再把全表拉回来再丢掉。
  Future<List<VideoWatchStatisticRow>> getVideoWatchStatisticsForMedia({
    required String bookUid,
    String? orTitle,
  }) =>
      (select(videoWatchStatistics)..where(
            (t) => orTitle == null || orTitle.isEmpty
                ? t.bookUid.equals(bookUid)
                : t.bookUid.equals(bookUid) |
                      ((t.bookUid.isNull() | t.bookUid.equals('')) &
                          t.title.equals(orTitle)),
          ))
          .get();

  // ── activity events (v49) ───────────────────────────────────────
  /// 追加一条活动事件（每次阅读/观看 session 结束或导入完成时写一行）。纯追加，
  /// 不去重、不累加——同书同日多次 session = 多行，读取端按需分组/计数。
  /// 日历日 → `yyyy-MM-dd`（不看重置整点，只取年月日）。
  static String statCalendarDayKeyOf(DateTime day) =>
      '${day.year}-${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';

  /// dateKey → 该统计日对应的日历日（本地午夜的 DateTime；只用于日历算术，
  /// 如求星期几 / 与另一个键相差几天）。非法键抛 [FormatException]。
  static DateTime statDateKeyToDay(String dateKey) {
    final List<String> parts = dateKey.split('-');
    if (parts.length != 3) throw FormatException('bad dateKey', dateKey);
    return DateTime(
      int.parse(parts[0]),
      int.parse(parts[1]),
      int.parse(parts[2]),
    );
  }

  /// 键算术：[dateKey] 往后 [days] 天（负数往前）的 dateKey，按日历加减、跨月跨年
  /// 自动进位。近 N 天窗口 / streak 回溯 / 热力图格子一律走这里，不经时刻换算。
  static String statDateKeyPlusDays(String dateKey, int days) {
    final DateTime day = statDateKeyToDay(dateKey);
    return statCalendarDayKeyOf(DateTime(day.year, day.month, day.day + days));
  }

  /// 追加一条活动事件。`date_key` 由 DB 层从 [timestampMs] 经 [resolveActiveStatCalendar]
  /// 派生（统计日，跟随重置整点），与学习段 / 游玩会话同一语义——调用方不传日键，
  /// 也就没法再按日历日自算一份（BUG-5700）。
  Future<void> addActivityEvent({
    required String eventType,
    required String mediaType,
    required String title,
    required int timestampMs,
    String? mediaKey,
    int? durationMs,
    int? charsDelta,
  }) async => into(activityEvents).insert(
    ActivityEventsCompanion.insert(
      eventType: eventType,
      mediaType: mediaType,
      title: title,
      dateKey: (await resolveActiveStatCalendar()).dateKeyOf(
        DateTime.fromMillisecondsSinceEpoch(timestampMs),
      ),
      timestampMs: timestampMs,
      mediaKey: Value(mediaKey),
      durationMs: Value(durationMs),
      charsDelta: Value(charsDelta),
    ),
  );

  /// 取最近 [limit] 条活动事件，按精确时刻倒序（首页 Activity 面板消费）。
  /// [eventTypes] 非空时只取这些类别（如只看 'read'），null = 全部类别。
  /// [fromDateKey] 非 null 时只取统计日 ≥ 它的行。
  Future<List<ActivityEventRow>> getRecentActivityEvents({
    int limit = 200,
    List<String>? eventTypes,
    String? fromDateKey,
  }) {
    final SimpleSelectStatement<$ActivityEventsTable, ActivityEventRow> query =
        select(activityEvents)
          ..orderBy([
            (t) => OrderingTerm(
              expression: t.timestampMs,
              mode: OrderingMode.desc,
            ),
          ])
          ..limit(limit);
    if (eventTypes != null && eventTypes.isNotEmpty) {
      query.where((t) => t.eventType.isInKeys(eventTypes));
    }
    if (fromDateKey != null) {
      query.where((t) => t.dateKey.isBiggerOrEqualValue(fromDateKey));
    }
    return query.get();
  }

  // ── 活动事件的删除对称性(P4 B2,2026-08-10 用户拍板) ──────────────
  // 决策:活动时间轴是**历史事实日志**,不是现存库的视图——删书/删视频
  // **不**连带删其活动事件("我上个月读过什么"的历史不随删库改写)。
  // 下面两个清理函数因此**刻意零生产调用**,不是漏接线;保留是给将来
  // 可能的显式清理入口(用户主动"清除活动历史")备用,勿在删除路径接线。

  /// 删除某标题的全部活动事件。刻意无生产调用方(见上方决策注释)。
  Future<int> deleteActivityEventsForTitle(String title) =>
      (delete(activityEvents)..where((t) => t.title.equals(title))).go();

  /// 清空全部活动事件。刻意无生产调用方(见上方决策注释)。
  Future<int> clearAllActivityEvents() => delete(activityEvents).go();

  // ── study_segments (v92 统计域唯一事实表) ───────────────────────
  //
  // 写法只有一种：[upsertStudySegment] 绝对值 upsert（表注释见 tables.dart）。
  // 本地写入面自 v92 起**只写本表**；上面的 reading_statistics /
  // video_watch_statistics / *_hourly_logs / activity_events(read|watch|game) 累加
  // DAO 已删除，剩下的 set* OVERWRITE 版只服务 legacy wire 的同步落地。

  /// `sync_device_id` 偏好键（与 fushi 层 SyncRepository 同一把 key，同一张
  /// preferences 表）：段的 provenance 列从这里取。
  static const String studyDeviceIdPrefKey = 'sync_device_id';

  static final Random _studyUidRandom = Random.secure();

  /// 新段的幂等键：32 位 hex（128 bit 随机）。写入方在**打开段时**生成一次并持有，
  /// 之后每个 tick 用同一 uid 写绝对值。
  static String newStudySegmentUid() {
    final StringBuffer sb = StringBuffer();
    for (int i = 0; i < 16; i++) {
      sb.write(_studyUidRandom.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  /// 本机设备身份（段的 provenance）。无则生成并落 `sync_device_id`（与互联 /
  /// 云同步取同一把 key，先到先建，两边格式都是不透明字符串）。
  Future<String> getOrCreateStudyDeviceId() async {
    final String? existing = await getPref(studyDeviceIdPrefKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final String id = newStudySegmentUid();
    await setPref(studyDeviceIdPrefKey, id);
    return id;
  }

  // ── Profile 分区（v105：统计按 Profile 隔离）────────────────────
  // resolveActiveProfileId / getStatLegacyProfileId / legacyStatsVisibleTo /
  // _stampStudySegmentProfile 住 _FushiDbTagsSync（Profile CRUD 所在层；
  // _FushiDbContentMisc 的删除原语也要用，mixin 只能向下看）。

  /// v105 迁移专用：存量统计行认领的 Profile。激活的 > 最早建的 > 新建 'Default'
  /// （迁移里没有 fushi 层，没法连带快照；'Default' 是 `ensureDefaultProfile`
  /// 同名默认，它随后看到已有 Profile 就只校验激活 id，不会再建第二个）。
  /// 只用裸 SQL：迁移时的 drift 生成查询未必与磁盘形态一致。
  Future<int> _statOwnerProfileForV105() async {
    if (!await _tableExists('profiles')) return 0;
    Future<int?> existingId(int id) async {
      final List<QueryRow> rows = await customSelect(
        'SELECT id FROM profiles WHERE id = ?',
        variables: <Variable<Object>>[Variable.withInt(id)],
      ).get();
      return rows.isEmpty ? null : rows.first.read<int>('id');
    }

    if (await _tableExists('preferences')) {
      final List<QueryRow> prefRows = await customSelect(
        'SELECT "value" FROM preferences WHERE "key" = ?',
        variables: <Variable<Object>>[
          Variable.withString(kActiveProfileIdPrefKey),
        ],
      ).get();
      final int fromPref = prefRows.isEmpty
          ? -1
          : (int.tryParse(prefRows.first.read<String>('value')) ?? -1);
      if (fromPref > 0 && await existingId(fromPref) != null) return fromPref;
    }
    final List<QueryRow> first = await customSelect(
      'SELECT id FROM profiles ORDER BY created_at ASC, id ASC LIMIT 1',
    ).get();
    if (first.isNotEmpty) return first.first.read<int>('id');
    final int now = DateTime.now().millisecondsSinceEpoch;
    await customStatement(
      'INSERT INTO profiles (name, created_at, updated_at) VALUES (?, ?, ?)',
      <Object>['Default', now, now],
    );
    final List<QueryRow> created = await customSelect(
      'SELECT id FROM profiles ORDER BY id DESC LIMIT 1',
    ).get();
    final int id = created.first.read<int>('id');
    if (await _tableExists('preferences')) {
      await customStatement(
        'INSERT OR REPLACE INTO preferences ("key", "value", updated_at) '
        'VALUES (?, ?, ?)',
        <Object>[kActiveProfileIdPrefKey, id.toString(), now],
      );
    }
    return id;
  }

  /// **唯一写入口**：按 [uid] 绝对值 upsert。同 uid 重复写同值 = no-op；
  /// 写入方持有段累计器，绝不在这里做 `+=`。
  ///
  /// v105：`profile_id` 缺席时盖当前激活 Profile；**冲突更新不改归属**（段的
  /// Profile 在开段那一刻定死，见 tables.dart）。
  ///
  /// BUG-2214 / BUG-2220：墓碑语义 = 「删除 `startAt < deletedAt` 的段」。同身份
  /// 若有墓碑且本行 `startAt < deletedAt`，本次写**静默丢弃**（返回不抛）：用户删
  /// 该媒体统计时仍在跑的时钟，其开放段（startAt 在删除之前）的后续 tick 不得把已
  /// 删的段写回；时钟下一次开新段（`startAt >= deletedAt`）天然存活，墓碑不需要、
  /// 也永不因后来的段退场。
  Future<void> upsertStudySegment(StudySegmentsCompanion input) => transaction(
    () async {
      final StudySegmentsCompanion row = await _stampStudySegmentProfile(input);
      if (await _isStudySegmentTombstoned(row)) return;
      await into(studySegments).insert(
        row,
        onConflict: DoUpdate(
          (old) => row.copyWith(profileId: const Value.absent()),
          target: [studySegments.uid],
        ),
      );
    },
  );

  /// [row] 是否被**同 Profile** 同身份墓碑压制（`startAt < deletedAt`）。身份 /
  /// startAt 缺席的行不判压制（写入方契约要求三者必填，缺席只会出现在测试桩）；
  /// [row] 须已盖好 profileId（[_stampStudySegmentProfile]）。
  Future<bool> _isStudySegmentTombstoned(StudySegmentsCompanion row) async {
    if (!row.mediaKind.present ||
        !row.mediaKey.present ||
        !row.startAt.present) {
      return false;
    }
    final int profileId = row.profileId.present ? row.profileId.value : 0;
    final StudySegmentTombstoneRow? tomb =
        await (select(studySegmentTombstones)..where(
              (t) =>
                  t.profileId.equals(profileId) &
                  t.mediaKind.equals(row.mediaKind.value) &
                  t.mediaKey.equals(row.mediaKey.value),
            ))
            .getSingleOrNull();
    return tomb != null && row.startAt.value < tomb.deletedAt;
  }

  /// [_isStudySegmentTombstoned] 的批量形态：墓碑表已一次读进
  /// `(profileId, mediaKind, mediaKey) → deletedAt`，判据逐字相同。
  static bool _isStudySegmentTombstonedIn(
    Map<(int, String, String), int> tombstones,
    StudySegmentsCompanion row,
  ) {
    if (!row.mediaKind.present ||
        !row.mediaKey.present ||
        !row.startAt.present) {
      return false;
    }
    final int profileId = row.profileId.present ? row.profileId.value : 0;
    final int? deletedAt =
        tombstones[(profileId, row.mediaKind.value, row.mediaKey.value)];
    return deletedAt != null && row.startAt.value < deletedAt;
  }

  /// 闭区间 [fromDateKey, toDateKey]（`yyyy-MM-dd` 字典序即时间序）内的全部段；
  /// 任一端 null = 不设界。
  ///
  /// v105：默认只取 [profileId]（null = 当前激活 Profile）的段；只有同步 / 备份
  /// 导出这种要搬**整库**的调用方传 `allProfiles: true`。
  ///
  /// [mediaKind] 只取一个域；再给 [mediaKey] 就只取一个媒体：身份行按
  /// `media_key` 命中，无身份行（`media_key = ''`）按 [orTitle] 回退——与
  /// `statFactBelongsToBook` 同一口径（[orTitle] 为 null / 空 = 不回退）。
  ///
  /// [includeManual] 为 false 时不含手动补记的段（[StudyEntryOrigin.manual]；排行榜用）。
  Future<List<StudySegmentRow>> getStudySegments({
    String? fromDateKey,
    String? toDateKey,
    int? profileId,
    bool allProfiles = false,
    String? mediaKind,
    String? mediaKey,
    String? orTitle,
    bool includeManual = true,
  }) async {
    final int? scope = allProfiles
        ? null
        : profileId ?? await resolveActiveProfileId();
    SimpleSelectStatement<$StudySegmentsTable, StudySegmentRow> base() {
      final SimpleSelectStatement<$StudySegmentsTable, StudySegmentRow> q =
          select(studySegments);
      if (scope != null) {
        q.where((t) => t.profileId.equals(scope));
      }
      if (mediaKind != null) {
        q.where((t) => t.mediaKind.equals(mediaKind));
      }
      if (fromDateKey != null) {
        q.where((t) => t.dateKey.isBiggerOrEqualValue(fromDateKey));
      }
      if (toDateKey != null) {
        q.where((t) => t.dateKey.isSmallerOrEqualValue(toDateKey));
      }
      if (!includeManual) {
        q.where((t) => t.deviceId.like('$kManualStudyDevicePrefix%').not());
      }
      return q;
    }

    final FushiDatabase self = this as FushiDatabase;
    if (mediaKey == null) return self._runReadOnlySelect(base(), studySegments);
    // 单媒体（HBK-AUDIT-042）：「身份行 OR 无身份同名行」拆成两支各自全等值的
    // 查询，每支都整段命中 idx_study_segments_profile_media 的
    // (profile_id, media_kind, media_key[, title]) 前缀。合成一个 OR 时 SQLite
    // 会把两支共有的 profile_id / media_kind 提到外面、OR 本身用不上索引，只能
    // 扫本 Profile 的全部段。两支按 media_key 互斥（mediaKey 非空时），拼起来
    // 不重不漏；mediaKey 为空时第二支是第一支的子集，不发。
    final Future<List<StudySegmentRow>> byKey = self._runReadOnlySelect(
      base()..where((t) => t.mediaKey.equals(mediaKey)),
      studySegments,
    );
    if (orTitle == null || orTitle.isEmpty || mediaKey.isEmpty) return byKey;
    final Future<List<StudySegmentRow>> byTitle = self._runReadOnlySelect(
      base()..where((t) => t.mediaKey.equals('') & t.title.equals(orTitle)),
      studySegments,
    );
    final List<List<StudySegmentRow>> parts =
        await Future.wait<List<StudySegmentRow>>(
          <Future<List<StudySegmentRow>>>[byKey, byTitle],
        );
    return <StudySegmentRow>[...parts[0], ...parts[1]];
  }

  /// 按 uid 取段（会话流编辑「这一次会话」时要读回每段的**现有**字数与起止时刻，
  /// 才能把新的总字数按比例分摊、把时刻整体平移；[StudySession] 只带会话级求和）。
  Future<List<StudySegmentRow>> getStudySegmentsByUids(Set<String> uids) {
    // 空集也返回**可增长**的空列表，不是 `const []`：本表其余查询走 drift 的
    // `.get()`，拿到的恒是可变 List，调用方（`applyStudySessionEdit` 拿去 sort）
    // 按那个契约写。返回不可变常量会让「uid 集为空」这条路径——也就是纯时长
    // 游戏会话——在 sort 上抛 `Cannot modify an unmodifiable list`。
    if (uids.isEmpty) {
      return Future<List<StudySegmentRow>>.value(<StudySegmentRow>[]);
    }
    return (select(studySegments)..where((t) => t.uid.isInKeys(uids))).get();
  }

  /// 某媒体在 [profileId]（null = 当前激活 Profile）下的全部段（详情 / 删除前预览）。
  Future<List<StudySegmentRow>> getStudySegmentsForMedia({
    required String mediaKind,
    required String mediaKey,
    int? profileId,
  }) async {
    final int scope = profileId ?? await resolveActiveProfileId();
    return (select(studySegments)..where(
          (t) =>
              t.profileId.equals(scope) &
              t.mediaKind.equals(mediaKind) &
              t.mediaKey.equals(mediaKey),
        ))
        .get();
  }

  /// 同步 / 备份落地用：按 uid 批量 upsert，**只在对端 `updatedAt` 严格更新时覆盖**
  /// （LWW；同值重放 no-op、旧值不降级）。一次事务。
  ///
  /// v105：新行的 profile_id 由调用方按对端 Profile **名字**解析好传进来（缺席盖
  /// 当前激活）；已有行的归属不随 LWW 改（段第一次落到哪个 Profile 就是哪个）。
  ///
  /// 批量形态（聚合同步首轮要落上万段）：墓碑表与激活 Profile 在事务内各读一次，
  /// upsert 走一次 [batch]，不再逐行跨 isolate 查碑 + 插入。事务内只写段、不写碑，
  /// 所以一次读出的墓碑集合与逐行查询看到的完全相同。
  ///
  /// 「更新」按 [storedSyncStampOlderThan] 判、落地戳截到 [capFutureSyncStamp]
  /// （BUG-3367 毒戳纪律，与聚合同步的并集、备份合并同一口径）：对端的毒戳段压不住
  /// 本机已有段，本机已存的毒戳段会被下一次正常值盖掉。
  ///
  /// 返回真正落地（新插入或覆盖了较旧的段）的 uid：被墓碑压制、或已存段不旧于对端的
  /// 不在里面。调用方据此报告「导入了多少」，重复导入同一份数据时为空集。落地判定用
  /// [syncStampNewer]——与 `ON CONFLICT ... WHERE` 的 [storedSyncStampOlderThan] 逐值
  /// 相同的 Dart 版，所以返回的集合就是数据库里实际被写的那些行。
  Future<Set<String>> upsertStudySegmentsIfNewer(
    Iterable<StudySegmentsCompanion> rows, {
    int? nowMs,
  }) => transaction(() async {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final List<StudySegmentsCompanion> inputs = rows.toList();
    if (inputs.isEmpty) return const <String>{};
    final int? activeProfileId =
        inputs.any((StudySegmentsCompanion r) => !r.profileId.present)
        ? await resolveActiveProfileId()
        : null;
    final Map<(int, String, String), int> tombstones =
        <(int, String, String), int>{
          for (final StudySegmentTombstoneRow t in await select(
            studySegmentTombstones,
          ).get())
            (t.profileId, t.mediaKind, t.mediaKey): t.deletedAt,
        };
    final List<StudySegmentsCompanion> writable =
        <StudySegmentsCompanion>[
          for (final StudySegmentsCompanion input in inputs)
            input.profileId.present
                ? input
                : input.copyWith(profileId: Value(activeProfileId!)),
        ]..removeWhere(
          (StudySegmentsCompanion row) =>
              _isStudySegmentTombstonedIn(tombstones, row),
        );
    if (writable.isEmpty) return const <String>{};
    // 通过集合绑定一次读出所有已存戳。同批重复的 uid 按输入顺序使用已落地的戳。
    final Set<String> uids = <String>{
      for (final StudySegmentsCompanion row in writable) row.uid.value,
    };
    final List<TypedResult> found =
        await (selectOnly(studySegments)
              ..addColumns(<Expression<Object>>[
                studySegments.uid,
                studySegments.updatedAt,
              ])
              ..where(studySegments.uid.isInKeys(uids)))
            .get();
    final Map<String, int> storedAt = <String, int>{
      for (final TypedResult row in found)
        row.read(studySegments.uid)!: row.read(studySegments.updatedAt)!,
    };
    final Set<String> landed = <String>{};
    final List<(StudySegmentsCompanion, int)> toWrite =
        <(StudySegmentsCompanion, int)>[];
    for (final StudySegmentsCompanion input in writable) {
      final String uid = input.uid.value;
      final int incomingAt = input.updatedAt.value;
      final int? have = storedAt[uid];
      if (have != null && !syncStampNewer(incomingAt, have, nowMs: now)) {
        continue;
      }
      final int landAt = capFutureSyncStamp(incomingAt, nowMs: now);
      storedAt[uid] = landAt;
      landed.add(uid);
      toWrite.add((input, incomingAt));
    }
    if (toWrite.isEmpty) return const <String>{};
    await batch((Batch b) {
      for (final (StudySegmentsCompanion input, int incomingAt) in toWrite) {
        final StudySegmentsCompanion row = input.copyWith(
          updatedAt: Value(capFutureSyncStamp(incomingAt, nowMs: now)),
        );
        b.insert(
          studySegments,
          row,
          onConflict: DoUpdate<$StudySegmentsTable, StudySegmentRow>(
            (old) => row.copyWith(profileId: const Value.absent()),
            target: [studySegments.uid],
            where: (old) =>
                storedSyncStampOlderThan(old.updatedAt, incomingAt, nowMs: now),
          ),
        );
      }
    });
    return landed;
  });

  // zeroStudySegmentsOnDays / deleteStatFactsOnDays 住 _FushiDbContentMisc（同
  // deleteStudySegmentsForMedia：legacy 删行在那层连带调用，mixin 只能向下看）。

  /// 同步 / 备份落地用：写入一条对端墓碑（只在 deletedAt 严格更新时覆盖，碑戳只增
  /// 不减），并删掉本地该身份下 `startAt < deletedAt` 的段（删除跨端传播；删除之后
  /// 开始的段不动）。判据用段的 `startAt` 而不是 `updatedAt`：后者随 tick 前进，
  /// 一个跨越删除时刻仍在跑的段会靠它「复活」整块历史（BUG-2214）。
  ///
  /// v105：碑与被删的段都限定在 [profileId]（null = 当前激活 Profile）之内。
  Future<void> applyStudySegmentTombstone({
    required String mediaKind,
    required String mediaKey,
    required int deletedAt,
    int? profileId,
    int? nowMs,
  }) => transaction(
    () async => applyStudySegmentTombstones(<StudySegmentTombstonesCompanion>[
      _studySegmentTombstoneRow(
        profileId ?? await resolveActiveProfileId(),
        mediaKind,
        mediaKey,
        deletedAt,
      ),
    ], nowMs: nowMs),
  );

  /// [applyStudySegmentTombstone] 的批量形态（[tombstones] 须带 profileId）：已存碑一次
  /// 读齐，抬戳与删段走一次 [batch]。收藏 / 段有任何变化时整族碑都会重放一遍，逐块
  /// 「写碑 → 读回 → 删段」是每块三次往返。
  ///
  /// 按碑实际存着的删除戳压段：对端的毒戳碑没压过已存碑时不多删，落地时也已截过，不会把
  /// 删除之后才开始的段一并删掉。
  Future<void> applyStudySegmentTombstones(
    Iterable<StudySegmentTombstonesCompanion> tombstones, {
    int? nowMs,
  }) => transaction(() async {
    final List<StudySegmentTombstonesCompanion> inputs = tombstones.toList();
    if (inputs.isEmpty) return;
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final Map<(int, String, String), int> stored = <(int, String, String), int>{
      for (final StudySegmentTombstoneRow t
          in await getStudySegmentTombstones())
        (t.profileId, t.mediaKind, t.mediaKey): t.deletedAt,
    };
    await batch((Batch b) {
      for (final StudySegmentTombstonesCompanion t in inputs) {
        final int profileId = t.profileId.value;
        final String mediaKind = t.mediaKind.value;
        final String mediaKey = t.mediaKey.value;
        final (int, String, String) key = (profileId, mediaKind, mediaKey);
        final int? held = stored[key];
        final int landed;
        if (held == null ||
            syncStampNewer(t.deletedAt.value, held, nowMs: now)) {
          landed = capFutureSyncStamp(t.deletedAt.value, nowMs: now);
          stored[key] = landed;
          b.insert(
            studySegmentTombstones,
            _studySegmentTombstoneRow(profileId, mediaKind, mediaKey, landed),
            onConflict: _studySegmentTombstoneRaise(
              t.deletedAt.value,
              nowMs: now,
            ),
          );
        } else {
          landed = held;
        }
        b.deleteWhere(
          studySegments,
          ($StudySegmentsTable s) =>
              s.profileId.equals(profileId) &
              s.mediaKind.equals(mediaKind) &
              s.mediaKey.equals(mediaKey) &
              s.startAt.isSmallerThanValue(landed),
        );
      }
    });
  });

  // deleteStudySegmentsForMedia / clearStudySegments 住 _FushiDbContentMisc
  // （legacy 的 delete*Statistics* / clearAll* 在那层连带调用，mixin 只能向下看）。

  Future<List<StudySegmentTombstoneRow>> getStudySegmentTombstones() =>
      select(studySegmentTombstones).get();

  /// [mediaKind] 这一种媒体里，有学习段或段墓碑的全部媒体键（跨 Profile，去重）。
  ///
  /// 只回答「同步报文里会出现哪些媒体」，不带任何时长 / 次数；聚合同步拿它算收取条件的
  /// 标记（哪些上锁的曲目不对外发）。
  Future<Set<String>> getStudySyncMediaKeys(String mediaKind) async => <String>{
    for (final QueryRow row in await customSelect(
      'SELECT media_key FROM study_segments WHERE media_kind = ?1 '
      'UNION SELECT media_key FROM study_segment_tombstones '
      'WHERE media_kind = ?1',
      variables: <Variable<Object>>[Variable<String>(mediaKind)],
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        studySegments,
        studySegmentTombstones,
      },
    ).get())
      row.read<String>('media_key'),
  };

  /// v178：段内查词（`study_segments.lookups`）按（媒体种类, 媒体, 统计日）聚合成与
  /// `lookup_mining_counters` **同形**的行（拍板台 4KOWK3c2mn）。
  ///
  /// 查词有两处互斥的写入：媒体时钟在跑时记进当前段（随会话编辑平移、随段写零、
  /// 走段的 uid LWW 同步），其余仍记按天计数表。统计读取面把这里的行与计数表的行
  /// **相加**即得全部查词，消费方（按日分桶、按书 tile、来源切片）不必知道两处来源。
  ///
  /// 行形：`id` = 0（合成行，没有库内 id）、`bookKey` = `media_key`、`title` =
  /// 该组任一段的标题快照、`sourceType` = `media_kind`（两个值域逐字节同值：
  /// book / video / game / music）、`mineCount` = 0（制卡不进段，仍只在计数表）。
  ///
  /// 只看 [profileId] 的段（null = 当前激活 Profile，与段的其余读取面同一分区）。
  /// [mediaKey] 非空时只取这个媒体（单媒体统计侧栏）。
  Future<List<LookupMiningCounterRow>> getStudySegmentLookupCounters({
    int? profileId,
    String? mediaKey,
  }) async {
    final int profile = profileId ?? await resolveActiveProfileId();
    final bool oneMedia = mediaKey != null && mediaKey.isNotEmpty;
    final String sql =
        'SELECT media_kind, media_key, MAX(title) AS title, date_key, '
        'SUM(lookups) AS lookups FROM study_segments '
        'WHERE profile_id = ? AND lookups > 0'
        '${oneMedia ? ' AND media_key = ?' : ''} '
        'GROUP BY media_kind, media_key, date_key';
    final List<Map<String, Object?>>? roRows = await (this as FushiDatabase)
        ._trySelectReadOnly(
          sql,
          args: <Object?>[profile, if (oneMedia) mediaKey],
        );
    if (roRows != null) {
      return <LookupMiningCounterRow>[
        for (final Map<String, Object?> row in roRows)
          LookupMiningCounterRow(
            id: 0,
            bookKey: row['media_key'] as String,
            title: row['title'] as String,
            sourceType: row['media_kind'] as String,
            dateKey: row['date_key'] as String,
            lookupCount: (row['lookups'] as num).toInt(),
            mineCount: 0,
          ),
      ];
    }
    final List<QueryRow> rows = await customSelect(
      sql,
      variables: <Variable<Object>>[
        Variable<int>(profile),
        if (oneMedia) Variable<String>(mediaKey),
      ],
      readsFrom: {studySegments},
    ).get();
    return <LookupMiningCounterRow>[
      for (final QueryRow row in rows)
        LookupMiningCounterRow(
          id: 0,
          bookKey: row.read<String>('media_key'),
          title: row.read<String>('title'),
          sourceType: row.read<String>('media_kind'),
          dateKey: row.read<String>('date_key'),
          lookupCount: row.read<int>('lookups'),
          mineCount: 0,
        ),
    ];
  }

  /// galgame_sessions 按 (game_id, date_key) 的时长合计（秒）：喂统一事实面
  /// （日明细按游戏分节、热力图游戏时长）。
  /// v105：只取 [profileId]（null = 当前激活 Profile）的会话。
  ///
  /// v113：游戏已从库移除的孤儿会话照样计入；[getGalgameSessionTitles] 给它们的
  /// 显示名快照。
  ///
  /// [includeManual] 为 false 时不含手动补记的会话。
  Future<List<(String gameId, String dateKey, int totalSeconds)>>
  getGalgameDailySecondsByGame({
    int? profileId,
    String? fromDateKey,
    bool includeManual = true,
  }) async {
    final int scope = profileId ?? await resolveActiveProfileId();
    final String sql =
        'SELECT game_id, date_key, COALESCE(SUM(duration_seconds), 0) AS s '
        'FROM galgame_sessions WHERE profile_id = ?'
        '${fromDateKey == null ? '' : ' AND date_key >= ?'}'
        "${includeManual ? '' : " AND device_id NOT LIKE '$kManualStudyDevicePrefix%'"} "
        'GROUP BY game_id, date_key';
    final List<Map<String, Object?>>? roRows = await (this as FushiDatabase)
        ._trySelectReadOnly(
          sql,
          args: <Object?>[scope, if (fromDateKey != null) fromDateKey],
        );
    if (roRows != null) {
      return <(String, String, int)>[
        for (final Map<String, Object?> row in roRows)
          (
            row['game_id'] as String,
            row['date_key'] as String,
            (row['s'] as num).toInt(),
          ),
      ];
    }
    final List<QueryRow> rows = await customSelect(
      sql,
      variables: <Variable<Object>>[
        Variable.withInt(scope),
        if (fromDateKey != null) Variable.withString(fromDateKey),
      ],
      readsFrom: {galgameSessions},
    ).get();
    return <(String, String, int)>[
      for (final QueryRow row in rows)
        (
          row.read<String>('game_id'),
          row.read<String>('date_key'),
          row.read<int>('s'),
        ),
    ];
  }

  /// v113：游玩会话行上的游戏显示名快照（`game_id -> game_title`，只含非空快照，
  /// 即已从库移除的游戏）。统计读取端在库内反查不到游戏时用它显示名字。
  Future<Map<String, String>> getGalgameSessionTitles() async {
    const String sql =
        'SELECT game_id, MAX(game_title) AS title FROM galgame_sessions '
        "WHERE game_title != '' GROUP BY game_id";
    final List<Map<String, Object?>>? roRows = await (this as FushiDatabase)
        ._trySelectReadOnly(sql);
    if (roRows != null) {
      return <String, String>{
        for (final Map<String, Object?> row in roRows)
          row['game_id'] as String: row['title'] as String,
      };
    }
    final List<QueryRow> rows = await customSelect(
      sql,
      readsFrom: {galgameSessions},
    ).get();
    return <String, String>{
      for (final QueryRow row in rows)
        row.read<String>('game_id'): row.read<String>('title'),
    };
  }

  // upsertStudySegmentTombstone 住 _FushiDbContentMisc（deleteStudySegmentsForMedia /
  // clearStudySegments 在那层调用，mixin 只能向下看；本层的
  // applyStudySegmentTombstone 向下调它）。

  // ── galgames / galgame_sources / galgame_sessions (v55 游戏库) ──────
  //
  // 设计见 `docs/design/galgame-library-reina-parity.md`。这里刻意没有统计投影表：
  // 时长/次数/最后游玩全部现算 GROUP BY（见下面聚合方法），一次消掉「投影与
  // 事实表不一致」的整类 bug。单机规模是几百游戏 × 几千会话，SQLite 毫秒级。

  /// 全部游戏，按添加时间升序（与旧 JSON 列表的天然顺序一致，Never break userspace）。
  Future<List<GalgameRow>> getAllGalgames() =>
      (select(galgames)..orderBy([(t) => OrderingTerm.asc(t.addedAt)])).get();

  /// 监听全部游戏（库页实时刷新）。
  Stream<List<GalgameRow>> watchAllGalgames() =>
      (select(galgames)..orderBy([(t) => OrderingTerm.asc(t.addedAt)])).watch();

  Future<GalgameRow?> getGalgame(String id) =>
      (select(galgames)..where((t) => t.id.equals(id))).getSingleOrNull();

  /// 新增或整行覆盖一条游戏。
  ///
  /// v115：`completedAt` 不由调用方给——[entry] 带了 `playStatus` 时经
  /// [resolveGalgameCompletedAt] 按库内旧行重算（调用方携带的 `completedAt` 一律被
  /// 覆盖）；没带 `playStatus` 时整列不动。
  Future<void> upsertGalgame(GalgamesCompanion entry) =>
      upsertGalgames(<GalgamesCompanion>[entry]);

  /// [upsertGalgame] 的整批版（整表覆写、追加、来源扫描）：旧行一次读完，写入一次批写、
  /// 一次提交。[entries] 的 id 不得重复。
  Future<void> upsertGalgames(List<GalgamesCompanion> entries) async {
    if (entries.isEmpty) return;
    await transaction(() async {
      final LibraryInsertCapture? capture = LibraryInsertCapture._of(this);
      final List<String> ids = <String>[
        for (final GalgamesCompanion e in entries) e.id.value,
      ];
      Future<Map<String, GalgameRow>> stored(List<String> wanted) async =>
          <String, GalgameRow>{
            for (final GalgameRow row in await (select(
              galgames,
            )..where((t) => t.id.isInKeys(wanted))).get())
              row.id: row,
          };
      final Map<String, GalgameRow> previous =
          capture != null ||
              entries.any((GalgamesCompanion e) => e.playStatus.present)
          ? await stored(ids)
          : const <String, GalgameRow>{};
      final int now = DateTime.now().millisecondsSinceEpoch;
      await batch(
        (Batch b) => b.insertAllOnConflictUpdate(galgames, <GalgamesCompanion>[
          for (final GalgamesCompanion e in entries)
            e.copyWith(
              completedAt: e.playStatus.present
                  ? Value<int?>(
                      resolveGalgameCompletedAt(
                        previousStatus: previous[e.id.value]?.playStatus ?? 0,
                        previousCompletedAt: previous[e.id.value]?.completedAt,
                        nextStatus: e.playStatus.value,
                        now: now,
                      ),
                    )
                  : const Value<int?>.absent(),
            ),
        ]),
      );
      // 用户自己把某个「已移除」的游戏目录里的 exe 加回了库：标记改回认领。
      for (final GalgamesCompanion e in entries) {
        if (!e.exePath.present) continue;
        await reclaimDismissedGameSource(
          path: rootRegistry.localPathOrEmpty(e.exePath.value),
          uid: e.id.value,
        );
      }
      if (capture == null) return;
      final List<String> created = <String>[
        for (final String id in ids)
          if (!previous.containsKey(id)) id,
      ];
      final Map<String, GalgameRow> rows = await stored(created);
      for (final String id in created) {
        await capture._record(rows[id]);
      }
    });
  }

  /// 撤销登记时任意 Profile 的游玩都会阻止删除，不能只看活跃配置。
  Future<bool> hasGalgameSessionsForUndo(String id) async =>
      await (select(galgameSessions)
            ..where((t) => t.gameId.equals(id))
            ..limit(1))
          .getSingleOrNull() !=
      null;

  /// 删除一条游戏。`galgame_sources` 经 FK cascade 连带清理；标签映射 v77 起是
  /// 逻辑外键，同事务显式清。
  ///
  /// `galgame_sessions`（游玩时长）v113 起**不**随游戏删：会话属于统计，只有
  /// [deleteGameStatisticsForId] / 统计页的显式删除才删。这里同事务把显示名快照进
  /// 该游戏全部 Profile 的会话行（`game_title`），游戏行没了统计页仍有名字可显示。
  /// [sessionTitle] 是调用方握着的当前显示名（含用户改名 / 刮削名覆盖层）；为空
  /// 时回落 `galgames.name`（exe 推导的本地默认名）。
  ///
  /// [dismissFromSources]：用户从游戏库移除时为真——同事务在来源成员表记「已移除」，扫描
  /// 游戏来源不再把这个目录加回来；导入撤销不传。
  Future<int> deleteGalgame(
    String id, {
    String? sessionTitle,
    bool dismissFromSources = false,
  }) {
    final Set<String> games = <String>{SourceLibraryKind.game.dbValue};
    Future<int> remove() => transaction(() async {
      if (dismissFromSources) {
        await dismissSourceEntriesOf(mediaTypes: games, uids: <String>[id]);
      }
      final String? fallback = (sessionTitle == null || sessionTitle.isEmpty)
          ? (await getGalgame(id))?.name
          : sessionTitle;
      if (fallback != null && fallback.isNotEmpty) {
        await (update(galgameSessions)..where((t) => t.gameId.equals(id)))
            .write(GalgameSessionsCompanion(gameTitle: Value(fallback)));
      }
      await deleteTagAssignmentsForHost(TagHostKind.game, id);
      // v135 配音表缓存（设备本地、无外键）同事务清掉。
      await (delete(gameVoiceCasts)..where((t) => t.gameId.equals(id))).go();
      // v155：单个游戏的刮削资料 / 横版背景图（逻辑外键）同事务清。
      await _purgeItemScrapeRows(this, MediaKind.game, <String>[id]);
      // 游戏 id 删了不再出现：作品图谱里连着它的行同事务清（BUG-5457）。
      await purgeMediaLinksForEndpoint((kind: MediaLinkKind.game, key: id));
      return (delete(galgames)..where((t) => t.id.equals(id))).go();
    });
    return dismissFromSources
        ? withSourceDismissalFingerprints(
            mediaTypes: games,
            uids: <String>[id],
            action: remove,
          )
        : remove();
  }

  /// 只改游玩状态（0=未设置 / 1=想玩 / 2=玩过 / 3=在玩 / 4=搁置 / 5=弃坑）。
  ///
  /// v115：同事务按 [resolveGalgameCompletedAt] 维护 `completedAt`。[now] 只给测试
  /// 钉时刻用，生产取当前时刻。
  Future<int> setGalgamePlayStatus(String id, int status, {int? now}) =>
      transaction(() async {
        final GalgameRow? previous = await getGalgame(id);
        if (previous == null) return 0;
        return _writeGalgamePlayStatus(
          id,
          status,
          previous.playStatus,
          previous.completedAt,
          now ?? DateTime.now().millisecondsSinceEpoch,
        );
      });

  /// 还原旧账本中的状态和完成时刻。曾玩过但日期未知时，仍应保持未知。
  Future<int> restoreGalgamePlayStatus(
    String id,
    int status,
    int? completedAt,
  ) => _writeGalgamePlayStatus(
    id,
    status,
    status,
    completedAt,
    DateTime.now().millisecondsSinceEpoch,
  );

  Future<int> _writeGalgamePlayStatus(
    String id,
    int status,
    int previousStatus,
    int? previousCompletedAt,
    int now,
  ) => (update(galgames)..where((t) => t.id.equals(id))).write(
    GalgamesCompanion(
      playStatus: Value<int>(status),
      completedAt: Value<int?>(
        resolveGalgameCompletedAt(
          previousStatus: previousStatus,
          previousCompletedAt: previousCompletedAt,
          nextStatus: status,
          now: now,
        ),
      ),
    ),
  );

  /// 只改用户覆盖层 JSON（null = 清空全部自定义，展示回落到刮削值/本地默认名）。
  Future<int> setGalgameCustomData(String id, String? json) =>
      (update(galgames)..where((t) => t.id.equals(id))).write(
        GalgamesCompanion(customDataJson: Value<String?>(json)),
      );

  /// 换游戏封面：指针与来源**成对**写（`galgames.cover_path` / `cover_origin`，v187）。
  /// 这是改这两列的唯一写口——来源只能跟着指针一起变，指针换了而来源还是旧的，存储页就会
  /// 把用户挑的图当成生成物删掉。[path] 为 null = 回落默认手柄图标，此时 [origin] 必须也是
  /// null；[origin] 为 null 而 [path] 非空只给撤销写回存量（来源没记录的）封面用。
  Future<int> setGalgameCover(
    String id, {
    required StoredPath? path,
    required GalgameCoverOrigin? origin,
  }) {
    if (path == null && origin != null) {
      throw ArgumentError.value(origin, 'origin', '没有封面时不能有来源');
    }
    return (update(galgames)..where((t) => t.id.equals(id))).write(
      GalgamesCompanion(
        coverPath: Value<StoredPath?>(path),
        coverOrigin: Value<GalgameCoverOrigin?>(origin),
      ),
    );
  }

  /// 有封面指针的游戏的瘦投影（存储页「封面」类目按条目列游戏封面）：`id` / 显示名用的
  /// 本地名与覆盖层 JSON / 封面的本机绝对路径 / 来源。指针解析不出本机路径的行不在结果里。
  Future<
    List<
      ({
        String id,
        String name,
        String? customDataJson,
        String coverPath,
        GalgameCoverOrigin? origin,
      })
    >
  >
  allGalgameCoverRows() async {
    final List<GalgameRow> rows = await (select(
      galgames,
    )..where((t) => t.coverPath.isNotNull())).get();
    return <
      ({
        String id,
        String name,
        String? customDataJson,
        String coverPath,
        GalgameCoverOrigin? origin,
      })
    >[
      for (final GalgameRow row in rows)
        if (rootRegistry.localPathOrEmpty(row.coverPath) case final String path
            when path.isNotEmpty)
          (
            id: row.id,
            name: row.name,
            customDataJson: row.customDataJson,
            coverPath: path,
            origin: row.coverOrigin,
          ),
    ];
  }

  /// 释放一张 app 生成的游戏封面（存储页按条目删的数据库一步）：同一个事务里重读这一行，
  /// 指针仍等于 [coverPath]、来源仍是生成物（[GalgameCoverOrigin.isGenerated]）才把指针与
  /// 来源一起清空。文件不在这里删：`cover_path` 声明了受管文件账本，清指针的那次写由库
  /// 触发器释放引用，回收器在无人引用后删掉它。
  Future<CoverReleaseOutcome> releaseGeneratedGalgameCover({
    required String gameId,
    required StoredPath coverPath,
  }) => transaction(() async {
    final GalgameRow? row = await getGalgame(gameId);
    if (row == null || row.coverPath != coverPath) {
      return CoverReleaseOutcome.pointerChanged;
    }
    if (!(row.coverOrigin?.isGenerated ?? false)) {
      return CoverReleaseOutcome.notGenerated;
    }
    await setGalgameCover(gameId, path: null, origin: null);
    return CoverReleaseOutcome.released;
  });

  /// 只改该游戏的窗口超分档位（'auto' / 'installed_only' / 'off'；空串 = 未设置，
  /// 解析层回落到关闭）。列非空，所以清空是写空串而不是写 null。
  Future<int> setGalgameUpscalingMode(String id, String modeKey) =>
      (update(galgames)..where((t) => t.id.equals(id))).write(
        GalgamesCompanion(upscalingMode: Value<String>(modeKey)),
      );

  /// 只改该游戏的日语区域（转区）档位（'auto' / 'on' / 'off'；空串 = 未设置，
  /// 解析层回落 auto）。列非空，所以清空是写空串而不是写 null。
  Future<int> setGalgameJapaneseLocaleMode(String id, String modeKey) =>
      (update(galgames)..where((t) => t.id.equals(id))).write(
        GalgamesCompanion(japaneseLocaleMode: Value<String>(modeKey)),
      );

  /// 刮削成功后回写主显示源与发行日（发行日上提成列是为了 SQL 排序）。
  Future<int> setGalgameScrapeResult(
    String id, {
    required String? primarySource,
    required String? releaseDate,
  }) => (update(galgames)..where((t) => t.id.equals(id))).write(
    GalgamesCompanion(
      primarySource: Value<String?>(primarySource),
      releaseDate: Value<String?>(releaseDate),
    ),
  );

  /// 某游戏的全部元数据源快照。
  Future<List<GalgameSourceRow>> getGalgameSources(String gameId) =>
      (select(galgameSources)..where((t) => t.gameId.equals(gameId))).get();

  /// 全库元数据源快照，按 gameId 分组（库页一次取全量，避免 N+1）。
  Future<Map<String, List<GalgameSourceRow>>> getAllGalgameSources() async {
    final List<GalgameSourceRow> rows = await select(galgameSources).get();
    final Map<String, List<GalgameSourceRow>> out =
        <String, List<GalgameSourceRow>>{};
    for (final GalgameSourceRow row in rows) {
      (out[row.gameId] ??= <GalgameSourceRow>[]).add(row);
    }
    return out;
  }

  /// 写入/刷新一个源的快照（同 `(gameId, source)` 覆盖）。
  Future<void> upsertGalgameSource(GalgameSourcesCompanion entry) =>
      into(galgameSources).insertOnConflictUpdate(entry);

  /// 移除某游戏的某个源（「换数据源」时清掉旧源）。
  Future<int> deleteGalgameSource(String gameId, String source) => (delete(
    galgameSources,
  )..where((t) => t.gameId.equals(gameId) & t.source.equals(source))).go();

  /// 落一条游玩会话。返回自增 id。v105：[profileId] 缺省时盖当前激活 Profile。
  ///
  /// `date_key` 由 DB 层从 [endMs] 经 [resolveActiveStatCalendar] 派生（统计日，跟随重置整点），
  /// 与学习段（含同一次游玩的 hook 字数段）同一语义：调用方不传日键，同一次游玩的
  /// 时长与字数不会因一边按日历日、一边按统计日而落到相邻两天（BUG-5700）。
  Future<int> insertGalgameSession({
    required String gameId,
    required int startMs,
    required int endMs,
    required int durationSeconds,
    int? profileId,
  }) async => into(galgameSessions).insert(
    GalgameSessionsCompanion.insert(
      gameId: gameId,
      startMs: startMs,
      endMs: endMs,
      durationSeconds: durationSeconds,
      dateKey: await galgameSessionDateKeyOf(endMs),
      profileId: Value(profileId ?? await resolveActiveProfileId()),
    ),
  );

  /// 游玩会话行的 `date_key`：会话结束时刻所属的统计日。落库与编辑会话
  /// （[updateStudySession]）共用这一个派生，别处不另算。
  @override
  Future<String> galgameSessionDateKeyOf(int endMs) async =>
      (await resolveActiveStatCalendar()).dateKeyOf(
        DateTime.fromMillisecondsSinceEpoch(endMs),
      );

  /// 某游戏的会话流水，按起始时间倒序（详情页时间线，支持分页）。v105：只看
  /// [profileId]（null = 当前激活 Profile）。
  Future<List<GalgameSessionRow>> getGalgameSessions(
    String gameId, {
    int limit = 50,
    int offset = 0,
    int? profileId,
  }) async {
    final int scope = profileId ?? await resolveActiveProfileId();
    return (select(galgameSessions)
          ..where((t) => t.profileId.equals(scope) & t.gameId.equals(gameId))
          ..orderBy([(t) => OrderingTerm.desc(t.startMs)])
          ..limit(limit, offset: offset))
        .get();
  }

  /// 最近 [limit] 条游玩会话（按结束时刻倒序）：v92 起游玩不再写 activity 行，
  /// 首页活动流 / 游戏首页时间线从这里合成「游玩」事件。v105：只看 [profileId]
  /// （null = 当前激活 Profile）。
  ///
  /// [includeManual] 为 false 时不含手动补记的会话。
  Future<List<GalgameSessionRow>> getRecentGalgameSessions({
    int limit = 200,
    int? profileId,
    bool includeManual = true,
  }) async {
    final int scope = profileId ?? await resolveActiveProfileId();
    final SimpleSelectStatement<$GalgameSessionsTable, GalgameSessionRow> q =
        select(galgameSessions)..where((t) => t.profileId.equals(scope));
    if (!includeManual) {
      q.where((t) => t.deviceId.like('$kManualStudyDevicePrefix%').not());
    }
    return (q
          ..orderBy([(t) => OrderingTerm.desc(t.endMs)])
          ..limit(limit))
        .get();
  }

  // ── 手动补记（反馈 9NDvo0LHas）──────────────────────────────────

  /// 当前激活 Profile 里与 `[startMs, endMs)` 相交的学习段与游玩会话（写零的段不算）。
  /// 只首尾相接不算相交。legacy 按天记录没有起止时刻，不在这里。
  Future<({List<StudySegmentRow> segments, List<GalgameSessionRow> games})>
  getStudyRecordsOverlapping({required int startMs, required int endMs}) async {
    final int scope = await resolveActiveProfileId();
    final List<StudySegmentRow> segments =
        await (select(studySegments)..where(
              (t) =>
                  t.profileId.equals(scope) &
                  t.startAt.isSmallerThanValue(endMs) &
                  t.endAt.isBiggerThanValue(startMs) &
                  (t.durationMs.isBiggerThanValue(0) |
                      t.chars.isBiggerThanValue(0) |
                      t.pages.isBiggerThanValue(0)),
            ))
            .get();
    final List<GalgameSessionRow> games =
        await (select(galgameSessions)..where(
              (t) =>
                  t.profileId.equals(scope) &
                  t.startMs.isSmallerThanValue(endMs) &
                  t.endMs.isBiggerThanValue(startMs),
            ))
            .get();
    return (segments: segments, games: games);
  }

  /// 不在库里的作品以前补记过的话，它当时用的 `media_key`（[kManualStudyMediaKeyPrefix]）；
  /// 没有返回 null。同名作品的多次补记由此归到同一个身份下。
  Future<String?> findManualStudyMediaKey({
    required String mediaKind,
    required String title,
  }) async {
    final int scope = await resolveActiveProfileId();
    final StudySegmentRow? row =
        await (select(studySegments)
              ..where(
                (t) =>
                    t.profileId.equals(scope) &
                    t.mediaKind.equals(mediaKind) &
                    t.mediaKey.like('$kManualStudyMediaKeyPrefix%') &
                    t.title.equals(title),
              )
              ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)])
              ..limit(1))
            .getSingleOrNull();
    return row?.mediaKey;
  }

  /// 写入一次手动补记（唯一调用方：引擎的 `saveManualStudyEntry`）：[segments] 与
  /// [gameSession] 同一事务，要么都落、要么都不落。
  ///
  /// 段墓碑照旧生效：用户清空过这部作品的统计、而补记的时段早于那一刻时，同步会在每台
  /// 设备上把它压掉，所以这里一行都不写并返回 `suppressed: true`，由界面说明原因。
  Future<({bool suppressed, int? gameSessionId})> insertManualStudyEntry({
    required List<StudySegmentsCompanion> segments,
    GalgameSessionsCompanion? gameSession,
  }) async {
    // Profile 与日键在事务之外派生：deferred 事务里先读后写会在升写锁时撞上别的进程
    // 直接回 SQLITE_BUSY（见 [recordMiningEvent]）。
    final int profileId = await resolveActiveProfileId();
    final List<StudySegmentsCompanion> rows = <StudySegmentsCompanion>[
      for (final StudySegmentsCompanion row in segments)
        row.copyWith(profileId: Value<int>(profileId)),
    ];
    for (final StudySegmentsCompanion row in rows) {
      if (await _isStudySegmentTombstoned(row)) {
        return (suppressed: true, gameSessionId: null);
      }
    }
    final GalgameSessionsCompanion? game = gameSession?.copyWith(
      profileId: Value<int>(profileId),
      dateKey: Value<String>(
        await galgameSessionDateKeyOf(gameSession.endMs.value),
      ),
    );
    final int? gameSessionId = await transaction(() async {
      for (final StudySegmentsCompanion row in rows) {
        await into(studySegments).insert(row);
      }
      return game == null ? null : await into(galgameSessions).insert(game);
    });
    return (suppressed: false, gameSessionId: gameSessionId);
  }

  /// 删除单条会话（详情页「删掉这次记录」）。
  Future<int> deleteGalgameSession(int id) =>
      (delete(galgameSessions)..where((t) => t.id.equals(id))).go();

  /// 清空游戏统计，只删除游玩会话事实。
  ///
  /// 游戏库（[galgames]）与首页活动时间线（[activityEvents]）是独立用户数据，
  /// 不能因统计页的「清空」操作被连带删除。
  ///
  /// v105：只清当前激活 Profile 的那份（别的 Profile 的游玩史不是本 Profile 的
  /// 「全部」）。
  Future<int> clearAllGalgameStatistics() => transaction(() async {
    final int profileId = await resolveActiveProfileId();
    // v92：hook 字数段（chars-only）与游玩会话同属「游戏统计」，一起清。
    await clearStudySegments(kActivityMediaGame, profileId: profileId);
    return (delete(
      galgameSessions,
    )..where((t) => t.profileId.equals(profileId))).go();
  });

  /// 当前激活 Profile 下每个游戏的时长合计（秒）+ 会话次数 + 最后游玩毫秒戳。
  ///
  /// 库页排序（按总时长 / 按最后游玩）与详情页 KPI 都吃这一个查询，取代上游的
  /// `game_statistics` 投影表。
  Future<Map<String, (int totalSeconds, int sessionCount, int lastPlayedMs)>>
  getGalgamePlayTotals() async {
    final int profileId = await resolveActiveProfileId();
    final List<QueryRow> rows = await customSelect(
      'SELECT game_id, '
      'COALESCE(SUM(duration_seconds), 0) AS total_seconds, '
      'COUNT(*) AS session_count, '
      'COALESCE(MAX(end_ms), 0) AS last_played_ms '
      'FROM galgame_sessions WHERE profile_id = ? GROUP BY game_id',
      variables: [Variable.withInt(profileId)],
      readsFrom: {galgameSessions},
    ).get();
    return <String, (int, int, int)>{
      for (final QueryRow row in rows)
        row.read<String>('game_id'): (
          row.read<int>('total_seconds'),
          row.read<int>('session_count'),
          row.read<int>('last_played_ms'),
        ),
    };
  }

  /// 某游戏按天的时长合计（秒），供详情页每日柱状图。
  /// [fromDateKey] / [toDateKey] 是闭区间的 'YYYY-MM-DD'（字典序即时间序）。
  Future<Map<String, int>> getGalgameDailySeconds(
    String gameId, {
    required String fromDateKey,
    required String toDateKey,
  }) async {
    final int profileId = await resolveActiveProfileId();
    const String sql =
        'SELECT date_key, COALESCE(SUM(duration_seconds), 0) AS total_seconds '
        'FROM galgame_sessions '
        'WHERE profile_id = ? AND game_id = ? '
        'AND date_key >= ? AND date_key <= ? '
        'GROUP BY date_key';
    final List<Map<String, Object?>>? roRows = await (this as FushiDatabase)
        ._trySelectReadOnly(
          sql,
          args: <Object?>[profileId, gameId, fromDateKey, toDateKey],
        );
    if (roRows != null) {
      return <String, int>{
        for (final Map<String, Object?> row in roRows)
          row['date_key'] as String: (row['total_seconds'] as num).toInt(),
      };
    }
    final List<QueryRow> rows = await customSelect(
      sql,
      variables: [
        Variable.withInt(profileId),
        Variable.withString(gameId),
        Variable.withString(fromDateKey),
        Variable.withString(toDateKey),
      ],
      readsFrom: {galgameSessions},
    ).get();
    return <String, int>{
      for (final QueryRow row in rows)
        row.read<String>('date_key'): row.read<int>('total_seconds'),
    };
  }

  /// 首页仪表盘的「数据变了」信号：activity_events / reading_statistics /
  /// video_watch_statistics 等表任一变更即 emit（视频库行见下方表集注释）（不带数据，消费方自行
  /// 重查聚合）。首页据此在阅读/观看/导入落库后**自动刷新**热力图 + 时长 + 活动
  /// 时间轴——否则首页在 pushed 阅读器路由下不重建，读完回来仍是旧数据（用户报
  /// 「打开一本书 Activity 还是空的」）。
  ///
  /// 用手动 [StreamController] + [tableUpdates]，**不用** drift keyed `.watch()`：
  /// 后者取消订阅会遗留缓存保留 `Timer.run`，触发 flutter_test `!timersPending`
  /// 让 flutter_tester 永不退出（BUG-834）。
  /// tableUpdates 流取消时不安排该 Timer，widget 测试可正常收敛。
  Stream<void> watchDashboardDataChanges() {
    late final StreamController<void> controller;
    StreamSubscription<void>? updatesSub;
    controller = StreamController<void>(
      onListen: () {
        updatesSub =
            tableUpdates(
              TableUpdateQuery.onAllTables(
                <ResultSetImplementation<dynamic, dynamic>>[
                  activityEvents,
                  readingStatistics,
                  videoWatchStatistics,
                  // v92：学习统计唯一事实表；本地写入面只写它，首页热力图 / 今日 /
                  // 活动流全部从它派生。
                  studySegments,
                  galgameSessions,
                  // 视频库行不在这里：`video_books` 的表级监听只许书库行读缓存
                  // （fushi_engine `VideoLibraryProjection`）一家挂，app 的首页信号
                  // 在 `watchHomeDataChanges` 里把读缓存的展示变化并进来。
                  // v183 H1：视频进度不再写 video_books，「继续」的视频断点在这里。
                  videoProgressRecords,
                  // 合集归属与合集封面（「继续」的合并卡 / 封面）。从前靠各写入方
                  // 写完合集后手动 `notifyVideoLibraryChanged` 借 video_books 的表级
                  // 信号带动首页；现在按数据订阅，写入方不用记得通知谁。合集写入
                  // 都是低频的整理动作。
                  mediaCollections,
                  mediaCollectionItems,
                  // 阅读位置是首页「继续」的数据源（MediaItem.position 与最近阅读时刻
                  // 均派生自它）。此前不在表集里：互联/云同步把更远的对端进度写回
                  // reader_positions 后，首页「继续」不刷新、要重启 app 才生效——
                  // 同步回灌与本机关书是同一张表的写入，理应同一条失效通道。
                  readerPositions,
                  // v183（设计 §3.9）：漫画的书级进度是章状态的投影，`reader_positions`
                  // 里没有漫画行，漫画的「继续」随这张表失效。
                  mangaChapterStates,
                  // BUG-2918：读完标记 `completedAt` 的真相源。「继续」区按它剔除读完
                  // 的书（末页位置永远 < duration，不能只看进度），手动标记 / 阅读器
                  // 自动置完成 / 同步回灌都写这张表，必须同一条失效通道。写入都是低频
                  // 的元数据编辑（导入、改名、完成标记），不随翻页触发。
                  epubBooks,
                ],
              ),
            ).listen((_) {
              if (!controller.isClosed) controller.add(null);
            });
      },
      onCancel: () async {
        await updatesSub?.cancel();
      },
    );
    return controller.stream;
  }

  /// [raiseVideoWatchStatistics] 的单桶形态。
  Future<void> setVideoWatchStatistic(VideoWatchStatisticsCompanion stat) =>
      raiseVideoWatchStatistics(<VideoWatchStatisticsCompanion>[stat]);

  /// 聚合同步落地视频观看桶（(title, dateKey) 粒度；[addVideoWatchStatistic] 是累加，
  /// 聚合合并禁用会重复计数）。现值在同一事务里一次读齐、变化的桶一次 [batch] 写回。
  ///
  /// v39：本地行按 bookUid 键控，但互通聚合线协议仍是 title 粒度。wire 真知道更多时
  /// 「删该 (title,dateKey) 全部行（含 per-uid 行）→ 写单一 NULL-uid 权威行」——避免与
  /// per-uid 行叠加双计；代价是启用互通统计同步的库该日行退化回 title 粒度（协议升级
  /// per-uid 前的已知限制，见 UI v2 计划文档）。
  ///
  /// v76（review3-5，与 [raiseLookupMiningCounters] 的 review-5 守卫同律）：wire 值不
  /// 超过本地全部行之和 → 完全 no-op。物化端按 title 求和上行（_foldVideoStatRows）后，
  /// sync 自回声恒等 → 不塌缩，per-uid 行不再被每轮同步周期性抹掉（塌缩还会顺带毁掉按
  /// bookUid 收历史 title 的删除墓碑考古）。塌缩只发生在 wire 真知道更多时。
  ///
  /// 塌缩时逐列取 max(wire, 本地和)（review4-2）：守卫是两列 AND，单列超出就整体塌缩
  /// ——若照抄 wire 值，另一列在「物化→往返→应用」窗口里的本地新增（还没上过行）会被
  /// 砍掉，违反 MAX-union 单调。lastModified 同取 max。
  Future<void> raiseVideoWatchStatistics(
    Iterable<VideoWatchStatisticsCompanion> stats,
  ) => transaction(() async {
    final List<VideoWatchStatisticsCompanion> inputs = stats.toList();
    if (inputs.isEmpty) return;
    final Map<(String, String), (int, int, int)> sums =
        <(String, String), (int, int, int)>{};
    for (final VideoWatchStatisticRow r in await getAllVideoWatchStatistics()) {
      final (String, String) key = (r.title, r.dateKey);
      final (int chars, int ms, int modified) = sums[key] ?? (0, 0, 0);
      sums[key] = (
        chars + r.subtitleChars,
        ms + r.watchTimeMs,
        max(modified, r.lastModified),
      );
    }
    final Map<(String, String), VideoWatchStatisticsCompanion> writes =
        <(String, String), VideoWatchStatisticsCompanion>{};
    for (final VideoWatchStatisticsCompanion s in inputs) {
      final (String, String) key = (s.title.value, s.dateKey.value);
      final int wireChars = s.subtitleChars.present ? s.subtitleChars.value : 0;
      final int wireMs = s.watchTimeMs.present ? s.watchTimeMs.value : 0;
      final (int, int, int)? held = sums[key];
      if (held != null && wireChars <= held.$1 && wireMs <= held.$2) continue;
      final (int chars, int ms, int modified) = sums[key] = (
        max(wireChars, held?.$1 ?? 0),
        max(wireMs, held?.$2 ?? 0),
        max(s.lastModified.present ? s.lastModified.value : 0, held?.$3 ?? 0),
      );
      writes[key] = VideoWatchStatisticsCompanion.insert(
        title: key.$1,
        bookUid: s.bookUid,
        dateKey: key.$2,
        subtitleChars: chars,
        watchTimeMs: ms,
        lastModified: modified,
      );
    }
    if (writes.isEmpty) return;
    await batch((Batch b) {
      writes.forEach(((String, String) key, VideoWatchStatisticsCompanion row) {
        b.deleteWhere(
          videoWatchStatistics,
          ($VideoWatchStatisticsTable t) =>
              t.title.equals(key.$1) & t.dateKey.equals(key.$2),
        );
        b.insert(videoWatchStatistics, row);
      });
    });
  });

  // ── video hourly logs ───────────────────────────────────────────
  Future<List<VideoHourlyLogRow>> getVideoHourlyLogsForDate(String dateKey) =>
      (select(videoHourlyLogs)..where((t) => t.dateKey.equals(dateKey))).get();

  /// 逐行读取全部视频小时日志，供云聚合同步 materialize 快照（TODO-1056 phase B）
  /// 与统计事实面；[fromDateKey] 非 null 时只取统计日 ≥ 它的行。
  Future<List<VideoHourlyLogRow>> getAllVideoHourlyLogs({String? fromDateKey}) {
    final SimpleSelectStatement<$VideoHourlyLogsTable, VideoHourlyLogRow> q =
        select(videoHourlyLogs);
    if (fromDateKey != null) {
      q.where((t) => t.dateKey.isBiggerOrEqualValue(fromDateKey));
    }
    return q.get();
  }

  /// 聚合同步落地视频小时桶：逐桶抬到 `max(已存, 给定)`（理由同 [raiseReadingStatistics]）。
  Future<void> raiseVideoHourlyLogs(
    Iterable<({String dateKey, int hour, int watchTimeMs})> buckets,
  ) => transaction(() async {
    if (buckets.isEmpty) return;
    final Map<(String, int), int> held = <(String, int), int>{
      for (final VideoHourlyLogRow r in await getAllVideoHourlyLogs())
        (r.dateKey, r.hour): r.watchTimeMs,
    };
    final Set<(String, int)> changed = <(String, int)>{};
    for (final b in buckets) {
      final (String, int) key = (b.dateKey, b.hour);
      final int? old = held[key];
      if (old != null && b.watchTimeMs <= old) continue;
      held[key] = b.watchTimeMs;
      changed.add(key);
    }
    if (changed.isEmpty) return;
    await batch((Batch b) {
      for (final (String, int) key in changed) {
        final int value = held[key]!;
        b.insert(
          videoHourlyLogs,
          VideoHourlyLogsCompanion.insert(
            dateKey: key.$1,
            hour: key.$2,
            watchTimeMs: value,
          ),
          onConflict: DoUpdate<$VideoHourlyLogsTable, VideoHourlyLogRow>(
            (_) => VideoHourlyLogsCompanion(watchTimeMs: Value(value)),
            target: [videoHourlyLogs.dateKey, videoHourlyLogs.hour],
          ),
        );
      }
    });
  });

  /// [raiseVideoHourlyLogs] 的单桶形态。
  Future<void> setVideoHourlyLog({
    required String dateKey,
    required int hour,
    required int watchTimeMs,
  }) => raiseVideoHourlyLogs([
    (dateKey: dateKey, hour: hour, watchTimeMs: watchTimeMs),
  ]);

  // ── favorite words ──────────────────────────────────────────────
  /// 收藏一个词条（幂等：(expression, reading, sourceType) 已存在则跳过）。
  /// 返回 true 表示这次新增了收藏，false 表示已收藏过。
  Future<bool> addFavoriteWord({
    required String expression,
    required String reading,
    required String glossary,
    required String sourceType,
    required String dateKey,
    String? bookKey,
    String title = '',
    String sentence = '',
    int? sectionIndex,
    int? normCharOffset,
    int? normCharLength,
    String? primarySubtitle,
    String? secondarySubtitle,
    int? createdAt,
  }) async {
    // TODO-1252：[bookKey] / [title] 记「首次收藏归属书」——收藏时若在阅读器 / 视频
    // 页有书上下文则传入，供 per-book/video tile 聚合；无书来源保持 null / ''（只进
    // 汇总）。uniqueKey 仍 {expression, reading, sourceType} 全局去重，归属标签是新增
    // 旁路信息，不改去重 / 汇总语义（BUG-2421 起随同步 wire 跨端保留）。
    final int added = await addFavoriteWords(<FavoriteWordsCompanion>[
      FavoriteWordsCompanion.insert(
        expression: expression,
        reading: Value(reading),
        glossary: Value(glossary),
        sourceType: sourceType,
        bookKey: Value(bookKey),
        title: Value(title),
        // v114：收藏上下文（原句 + 定位锚点），口径见 [FavoriteWords.sentence]。
        sentence: Value(sentence),
        sectionIndex: Value(sectionIndex),
        normCharOffset: Value(normCharOffset),
        normCharLength: Value(normCharLength),
        // v187：收藏那一刻 [sentence] 时间窗内的主 / 副字幕原文（只有视频页给），空串存 NULL。
        primarySubtitle: Value(
          primarySubtitle == null || primarySubtitle.isEmpty
              ? null
              : primarySubtitle,
        ),
        secondarySubtitle: Value(
          secondarySubtitle == null || secondarySubtitle.isEmpty
              ? null
              : secondarySubtitle,
        ),
        dateKey: dateKey,
        createdAt: createdAt ?? DateTime.now().millisecondsSinceEpoch,
      ),
    ]);
    return added > 0;
  }

  /// [addFavoriteWord] 的批量形态（聚合同步落地对端收藏）：已收藏过的跳过，其余一次
  /// [batch] 清墓碑 + 插入。返回新增条数。
  Future<int> addFavoriteWords(Iterable<FavoriteWordsCompanion> words) =>
      transaction(() async {
        final Map<(String, String, String), FavoriteWordsCompanion> wanted =
            <(String, String, String), FavoriteWordsCompanion>{};
        for (final FavoriteWordsCompanion w in words) {
          wanted.putIfAbsent((
            w.expression.value,
            w.reading.present ? w.reading.value : '',
            w.sourceType.value,
          ), () => w);
        }
        if (wanted.isEmpty) return 0;
        for (final TypedResult r
            in await (selectOnly(favoriteWords)
                  ..addColumns(<Expression<Object>>[
                    favoriteWords.expression,
                    favoriteWords.reading,
                    favoriteWords.sourceType,
                  ])
                  ..where(
                    favoriteWords.expression.isInKeys(<String>{
                      for (final (String, String, String) key in wanted.keys)
                        key.$1,
                    }),
                  ))
                .get()) {
          wanted.remove((
            r.read(favoriteWords.expression)!,
            r.read(favoriteWords.reading)!,
            r.read(favoriteWords.sourceType)!,
          ));
        }
        if (wanted.isEmpty) return 0;
        await batch((Batch b) {
          wanted.forEach((
            (String, String, String) key,
            FavoriteWordsCompanion row,
          ) {
            // 删除传播：重新收藏同 (expression,reading,sourceType) → 清其 sync 删除墓碑，
            // 防「取消了又收藏、墓碑还在」被 aggregate 抑制或跨端误删（范式仿插书清碑）。
            b.deleteWhere(
              syncDeletionTombstones,
              ($SyncDeletionTombstonesTable t) =>
                  t.mediaType.equals(SyncTombstoneKind.favoriteword.dbValue) &
                  t.itemKey.equals(
                    FushiDatabase.favoriteWordItemKey(key.$1, key.$2, key.$3),
                  ),
            );
            b.insert(favoriteWords, row);
          });
        });
        return wanted.length;
      });

  /// 取消收藏（按 (expression, reading, sourceType) 删除）。返回删除的行数。
  ///
  /// [propagateDeletion]（默认 true）：收藏是跨设备 aggregate 并集同步的集合，取消收藏
  /// 若不记墓碑，下次同步会被 peer 快照并回（复活）。故默认写一条 `favoriteword` sync
  /// 删除墓碑——既供 aggregate 消费端抑制并集复活（[AggregateSyncService.applySnapshotToLocal]
  /// 跳过有墓碑的收藏），也发布到远端标记让其他设备逐条确认后也删。消费端删除时传 false 亦可
  /// （幂等：墓碑已存在），此处保留参数以备内部非用户删除路径按需关闭。
  Future<int> removeFavoriteWord({
    required String expression,
    required String reading,
    required String sourceType,
    bool propagateDeletion = true,
  }) async {
    final int removed =
        await (delete(favoriteWords)..where(
              (t) =>
                  t.expression.equals(expression) &
                  t.reading.equals(reading) &
                  t.sourceType.equals(sourceType),
            ))
            .go();
    if (removed > 0 && propagateDeletion) {
      await writeSyncDeletionTombstone(
        SyncTombstoneKind.favoriteword.dbValue,
        FushiDatabase.favoriteWordItemKey(expression, reading, sourceType),
        DateTime.now().millisecondsSinceEpoch,
      );
    }
    return removed;
  }

  Future<bool> isFavoriteWord({
    required String expression,
    required String reading,
    required String sourceType,
  }) async {
    final row =
        await (select(favoriteWords)..where(
              (t) =>
                  t.expression.equals(expression) &
                  t.reading.equals(reading) &
                  t.sourceType.equals(sourceType),
            ))
            .getSingleOrNull();
    return row != null;
  }

  /// 取某来源（'book' / 'video'）的全部收藏行，供统计页按 dateKey 分桶计数。
  Future<List<FavoriteWordRow>> getFavoriteWordsBySource(String sourceType) =>
      (select(
        favoriteWords,
      )..where((t) => t.sourceType.equals(sourceType))).get();

  /// 取全部收藏词，按 createdAt 倒序（最近在前），供收藏夹导出（TODO-829）。
  /// 同一毫秒按 id 倒序。纯 select，不动 schema。
  Future<List<FavoriteWordRow>> getAllFavoriteWords() =>
      (select(favoriteWords)..orderBy([
            (t) => OrderingTerm.desc(t.createdAt),
            (t) => OrderingTerm.desc(t.id),
          ]))
          .get();

  /// 最近 [limit] 条收藏词（createdAt 倒序）。桌面小组件「每日词汇」用：只取头部几行，
  /// 不要为它把整张收藏表读进内存（[getAllFavoriteWords] 给收藏夹导出用）。
  Future<List<FavoriteWordRow>> getRecentFavoriteWords(int limit) =>
      (select(favoriteWords)
            ..orderBy([
              (t) => OrderingTerm.desc(t.createdAt),
              (t) => OrderingTerm.desc(t.id),
            ])
            ..limit(limit))
          .get();

  // ── mining statistics ───────────────────────────────────────────
  /// 制卡成功计数 +[delta]：累加到 (sourceType, dateKey) 现有计数。
  ///
  /// 写在前（BUG-4283 跨进程查词计数丢失同一病）：事务第一条语句就是写，见
  /// [_addLookupMiningCounter] 的说明。
  Future<void> addMiningCount({
    required String sourceType,
    required String dateKey,
    int delta = 1,
  }) => transaction(() async {
    final int inserted = await customUpdate(
      'INSERT OR IGNORE INTO mining_statistics (source_type, date_key, count) '
      'VALUES (?, ?, ?)',
      variables: <Variable<Object>>[
        Variable<String>(sourceType),
        Variable<String>(dateKey),
        Variable<int>(delta),
      ],
      updates: <TableInfo<Table, Object?>>{miningStatistics},
      updateKind: UpdateKind.insert,
    );
    if (inserted == 1) return;
    await customUpdate(
      'UPDATE mining_statistics SET count = count + ? '
      'WHERE source_type = ? AND date_key = ?',
      variables: <Variable<Object>>[
        Variable<int>(delta),
        Variable<String>(sourceType),
        Variable<String>(dateKey),
      ],
      updates: <TableInfo<Table, Object?>>{miningStatistics},
      updateKind: UpdateKind.update,
    );
  });

  /// MAX-union semantics: sets the (sourceType, dateKey) bucket to
  /// `max(existing, count)` rather than accumulating. Use this for backup-merge
  /// import — accumulating with [addMiningCount] would double-count on a
  /// re-import of the same backup, breaking the "merge is idempotent" invariant
  /// (mirrors [setReadingStatistic]'s absolute / `mergeStatistics` max
  /// semantics).
  Future<void> setMiningCount({
    required String sourceType,
    required String dateKey,
    required int count,
  }) => raiseMiningCounts([
    (sourceType: sourceType, dateKey: dateKey, count: count),
  ]);

  /// [setMiningCount] 的批量形态：现值在同一事务里一次读齐、变化的桶一次 [batch] 写回。
  Future<void> raiseMiningCounts(
    Iterable<({String sourceType, String dateKey, int count})> counts,
  ) => transaction(() async {
    if (counts.isEmpty) return;
    final Map<(String, String), int> held = <(String, String), int>{
      for (final MiningStatisticRow r in await getAllMiningStatistics())
        (r.sourceType, r.dateKey): r.count,
    };
    final Set<(String, String)> changed = <(String, String)>{};
    for (final c in counts) {
      final (String, String) key = (c.sourceType, c.dateKey);
      final int? old = held[key];
      if (old != null && c.count <= old) continue;
      held[key] = c.count;
      changed.add(key);
    }
    if (changed.isEmpty) return;
    await batch((Batch b) {
      for (final (String, String) key in changed) {
        final int value = held[key]!;
        b.insert(
          miningStatistics,
          MiningStatisticsCompanion.insert(
            sourceType: key.$1,
            dateKey: key.$2,
            count: Value(value),
          ),
          onConflict: DoUpdate<$MiningStatisticsTable, MiningStatisticRow>(
            (_) => MiningStatisticsCompanion(count: Value(value)),
            target: [miningStatistics.sourceType, miningStatistics.dateKey],
          ),
        );
      }
    });
  });

  /// 取某来源（'book' / 'video'）的全部制卡计数行。统计行读取：生产代码一律经事实面
  /// （`fushi_stat_fact_reads_via_service`），这里只剩库测试按来源断言用。
  Future<List<MiningStatisticRow>> getMiningStatisticsBySource(
    String sourceType,
  ) => (select(
    miningStatistics,
  )..where((t) => t.sourceType.equals(sourceType))).get();

  /// 逐行读取全部制卡计数行（所有来源），供云聚合同步 materialize 快照
  /// （TODO-1056 phase B）。写回用 [raiseMiningCounts]（MAX 语义、幂等）。
  Future<List<MiningStatisticRow>> getAllMiningStatistics() =>
      select(miningStatistics).get();

  // ── lookup / mining per-book counters (TODO-1204) ────────────────
  /// 查词计数 +[delta]：累加到 (title, sourceType, dateKey) 现有行的 [lookupCount]。
  /// 无书查词（首页 / 独立窗 / 歌词）传 [bookKey] = null、[title] = ''（只进全局汇总）。
  /// [bookKey] 仅首次 insert 时落库（供将来同步 / 展示书身份），后续累加不覆盖。
  Future<void> addLookupCount({
    String? bookKey,
    String title = '',
    required String sourceType,
    required String dateKey,
    int delta = 1,
  }) => _addLookupMiningCounter(
    column: 'lookup_count',
    bookKey: bookKey,
    title: title,
    sourceType: sourceType,
    dateKey: dateKey,
    delta: delta,
  );

  /// 制卡计数 +[delta]（per-book）：累加到 (title, sourceType, dateKey) 现有行的
  /// [mineCount]。与全局 [addMiningCount] **并行**写（后者不动），只算成功制卡。
  Future<void> addMineCountPerBook({
    String? bookKey,
    String title = '',
    required String sourceType,
    required String dateKey,
    int delta = 1,
  }) => _addLookupMiningCounter(
    column: 'mine_count',
    bookKey: bookKey,
    title: title,
    sourceType: sourceType,
    dateKey: dateKey,
    delta: delta,
  );

  /// [addLookupCount] / [addMineCountPerBook] 的共同实现：给 [column]
  /// （`lookup_count` / `mine_count`）+[delta]。
  ///
  /// BUG-4283（跨进程查词计数丢失）：同一个库还有别的进程在写（`:popup` 浮窗、
  /// `:second_screen` 副屏面板写查词历史），旧实现是 deferred 事务里先 SELECT
  /// 再 UPDATE / INSERT——SELECT 拿到的 WAL 快照一旦被别的进程的提交作废，升级
  /// 写锁就立刻 `SqliteException(5) database is locked`，busy_timeout 不生效
  /// （SQLite 对已持读事务的连接不调 busy handler，见
  /// [insertPrefIfAbsent] 的同款说明）。所以事务的**第一条语句就是写**：
  /// `INSERT OR IGNORE` 先拿写锁（受 busy_timeout 保护），存在性判断交给唯一键
  /// {title, sourceType, dateKey, bookKey} 的冲突本身；没插进去才在已持写锁的
  /// 事务里原地 `col = col + ?`。
  ///
  /// v76：匹配键含身份（null 归一 ''）——同名不同视频各记各行，不再互串。
  /// 遗留 '' 行与新带身份行并存时各自独立累加，读取端按身份分组归并
  /// （v39 的 NULL 遗留行共存语义，见 stat_shared）。
  Future<void> _addLookupMiningCounter({
    required String column,
    required String? bookKey,
    required String title,
    required String sourceType,
    required String dateKey,
    required int delta,
  }) {
    assert(column == 'lookup_count' || column == 'mine_count');
    final String identity = bookKey ?? '';
    return transaction(() async {
      final int inserted = await customUpdate(
        'INSERT OR IGNORE INTO lookup_mining_counters '
        '(book_key, title, source_type, date_key, $column) '
        'VALUES (?, ?, ?, ?, ?)',
        variables: <Variable<Object>>[
          Variable<String>(identity),
          Variable<String>(title),
          Variable<String>(sourceType),
          Variable<String>(dateKey),
          Variable<int>(delta),
        ],
        updates: <TableInfo<Table, Object?>>{lookupMiningCounters},
        updateKind: UpdateKind.insert,
      );
      if (inserted == 1) {
        // 重新查词 / 制卡该书或视频 = 新活动：清其统计删除墓碑（无书 title=''
        // 不立碑也无碑可清，跳过；TODO-1204 后续）。
        if (title.isNotEmpty) {
          await clearStatisticsTombstone(title, sourceType);
        }
        return;
      }
      await customUpdate(
        'UPDATE lookup_mining_counters SET $column = $column + ? '
        'WHERE title = ? AND source_type = ? AND date_key = ? AND book_key = ?',
        variables: <Variable<Object>>[
          Variable<int>(delta),
          Variable<String>(title),
          Variable<String>(sourceType),
          Variable<String>(dateKey),
          Variable<String>(identity),
        ],
        updates: <TableInfo<Table, Object?>>{lookupMiningCounters},
        updateKind: UpdateKind.update,
      );
    });
  }

  /// P4 写侧收敛（2026-08 数据层重构）：一次成功制卡的**唯一记账入口**。
  ///
  /// 同一事务写全局按日汇总（mining_statistics 经 [addMiningCount]）与 per-book
  /// 计数（lookup_mining_counters 经 [addMineCountPerBook]），dateKey 从 [at]
  /// 经 [resolveActiveStatCalendar] 派生一次。此前各制卡面两表各自 await、各自吞异常（半写
  /// 即让恒等式 `MiningStatistics.count == Σ mineCount` 漂移），另有 PDF/漫画
  /// 只写全局漏 per-book（确定性单边偏差）——收敛后数字与时刻只进一次，新写入
  /// 下恒等式结构性成立（存量删除不对称属 B 组议题，不在此修）。
  ///
  /// [bookKey]/[title] 身份键域同 [addMineCountPerBook]（v76 per-identity）：
  /// 无书来源传 null/''，只进全局汇总桶。[title] 是统计聚合键，**恒 raw**
  /// （书行原始 title），不得过 display-title 门面——否则改名前后计数分叉两桶。
  Future<void> recordMiningEvent({
    String? bookKey,
    String title = '',
    required String sourceType,
    required DateTime at,
  }) async {
    // 历法在事务**之外**读：deferred 事务里先读偏好表会先拿 SHARED 锁，再升 RESERVED
    // 时撞上别的进程的写锁，SQLite 为防死锁直接回 SQLITE_BUSY、不走 busy_timeout
    // （BUG-4283 的跨进程等锁就此失效）。
    final String dateKey = (await resolveActiveStatCalendar()).dateKeyOf(at);
    await transaction(() async {
      await addMiningCount(sourceType: sourceType, dateKey: dateKey);
      await addMineCountPerBook(
        bookKey: bookKey,
        title: title,
        sourceType: sourceType,
        dateKey: dateKey,
      );
    });
  }

  /// [raiseLookupMiningCounters] 只抬查词数的单桶形态。
  Future<void> setLookupCount({
    String? bookKey,
    String title = '',
    required String sourceType,
    required String dateKey,
    required int count,
  }) => raiseLookupMiningCounters([
    (
      bookKey: bookKey,
      title: title,
      sourceType: sourceType,
      dateKey: dateKey,
      lookupCount: count,
      mineCount: 0,
    ),
  ]);

  /// [raiseLookupMiningCounters] 只抬制卡数的单桶形态。
  Future<void> setMineCountPerBook({
    String? bookKey,
    String title = '',
    required String sourceType,
    required String dateKey,
    required int count,
  }) => raiseLookupMiningCounters([
    (
      bookKey: bookKey,
      title: title,
      sourceType: sourceType,
      dateKey: dateKey,
      lookupCount: 0,
      mineCount: count,
    ),
  ]);

  /// 聚合同步落地查词 / 制卡计数：把 (title, sourceType, dateKey) 桶的两列各自抬到
  /// `max(本地和, 给定)`（MAX-union，非累加；幂等）。现值在同一事务里一次读齐、变化的
  /// 桶一次 [batch] 写回。
  ///
  /// v76：wire 协议冻结在 title 粒度（合并键不含 bookKey），本地行 v76 起 per-identity
  /// 可多行。逐桶分支（review-5 / review3-4）：
  ///  - 无行：落单行（带 wire metadata 身份，peer-only 桶保住身份）；
  ///  - 两列都不超过本地和：完全 no-op（不塌缩，防 sync 自回声周期性把 per-identity 行
  ///    抹回 `''` 行、tile 数字震荡）；
  ///  - 单行且身份与 wire 一致：行内抬升，身份保留；
  ///  - 其余（身份错配 / 多行）：塌成单一 `''` 权威行——归因不可判，`''` 如实标未归因
  ///    （身份错配时行内抬会把别的视频的查词记到那一行头上）。启用同步的库该日行退化回
  ///    title 粒度，与视频统计同为已知限制。
  Future<void> raiseLookupMiningCounters(
    Iterable<
      ({
        String? bookKey,
        String title,
        String sourceType,
        String dateKey,
        int lookupCount,
        int mineCount,
      })
    >
    counters,
  ) => transaction(() async {
    if (counters.isEmpty) return;
    final Map<(String, String, String), Map<String, (int, int)>> held =
        <(String, String, String), Map<String, (int, int)>>{};
    for (final LookupMiningCounterRow r in await getAllLookupMiningCounters()) {
      (held[(r.title, r.sourceType, r.dateKey)] ??=
          <String, (int, int)>{})[r.bookKey] = (
        r.lookupCount,
        r.mineCount,
      );
    }
    final Set<(String, String, String)> changed = <(String, String, String)>{};
    for (final c in counters) {
      final (String, String, String) key = (c.title, c.sourceType, c.dateKey);
      final String identity = c.bookKey ?? '';
      final Map<String, (int, int)>? rows = held[key];
      if (rows == null) {
        held[key] = <String, (int, int)>{
          identity: (c.lookupCount, c.mineCount),
        };
        changed.add(key);
        continue;
      }
      int lookups = 0, mines = 0;
      for (final (int, int) r in rows.values) {
        lookups += r.$1;
        mines += r.$2;
      }
      if (c.lookupCount <= lookups && c.mineCount <= mines) continue;
      held[key] = <String, (int, int)>{
        rows.length == 1 && rows.containsKey(identity) ? identity : '': (
          max(c.lookupCount, lookups),
          max(c.mineCount, mines),
        ),
      };
      changed.add(key);
    }
    if (changed.isEmpty) return;
    await batch((Batch b) {
      for (final (String, String, String) key in changed) {
        // 变过的桶一定只剩一行：同身份行内抬升（行 id 不变），其余身份的旧行删掉。
        final MapEntry<String, (int, int)> row = held[key]!.entries.single;
        b.deleteWhere(
          lookupMiningCounters,
          ($LookupMiningCountersTable t) =>
              t.title.equals(key.$1) &
              t.sourceType.equals(key.$2) &
              t.dateKey.equals(key.$3) &
              t.bookKey.equals(row.key).not(),
        );
        b.insert(
          lookupMiningCounters,
          LookupMiningCountersCompanion.insert(
            bookKey: Value(row.key),
            title: Value(key.$1),
            sourceType: key.$2,
            dateKey: key.$3,
            lookupCount: Value(row.value.$1),
            mineCount: Value(row.value.$2),
          ),
          onConflict:
              DoUpdate<$LookupMiningCountersTable, LookupMiningCounterRow>(
                (_) => LookupMiningCountersCompanion(
                  lookupCount: Value(row.value.$1),
                  mineCount: Value(row.value.$2),
                ),
                target: [
                  lookupMiningCounters.title,
                  lookupMiningCounters.sourceType,
                  lookupMiningCounters.dateKey,
                  lookupMiningCounters.bookKey,
                ],
              ),
        );
      }
    });
  });

  /// 取某来源（'book' / 'video'）的全部查词/制卡计数行。统计行读取：生产代码一律经
  /// 事实面（`fushi_stat_fact_reads_via_service`），这里只剩库测试按来源断言用。
  Future<List<LookupMiningCounterRow>> getLookupMiningCountersBySource(
    String sourceType,
  ) => (select(
    lookupMiningCounters,
  )..where((t) => t.sourceType.equals(sourceType))).get();

  /// 逐行读取全部查词/制卡计数行（所有来源），供将来云聚合同步 materialize 快照。
  /// 写回用 [raiseLookupMiningCounters]（MAX 语义、幂等）。
  Future<List<LookupMiningCounterRow>> getAllLookupMiningCounters() =>
      (this as FushiDatabase)._runReadOnlySelect(
        select(lookupMiningCounters),
        lookupMiningCounters,
      );

  /// 一本书 / 一个视频的查词 / 制卡计数行（不分来源）：`book_key` 命中，`book_key`
  /// 为空的旧行按 [orTitle] 回退（[orTitle] 为 null / 空 = 不回退）——与
  /// `summarizeReaderBookStats` 切本书计数同一口径。
  Future<List<LookupMiningCounterRow>> getLookupMiningCountersForBook({
    required String bookKey,
    String? orTitle,
  }) =>
      (select(lookupMiningCounters)..where(
            (t) => orTitle == null || orTitle.isEmpty
                ? t.bookKey.equals(bookKey)
                : t.bookKey.equals(bookKey) |
                      (t.bookKey.equals('') & t.title.equals(orTitle)),
          ))
          .get();

  // ── mined sentences ──────────────────────────────────────────────

  /// 记录一次成功制卡：插入一条历史，并在事务内 trim 掉超额的最旧行。
  /// 定位列按来源可空——独立查词页 / 首页词典制卡无书无章，传 null（展示为不可跳转
  /// 条目）。v132 起每种定位各占一列、不再一列两义：
  /// - 书 / 有声书 / 歌词模式：[sectionIndex] + [normCharOffset] / [normCharLength]；
  /// - 视频：[sectionIndex]（集下标）+ [positionMs] / [durationMs]；
  /// - 音乐：[positionMs] / [durationMs]（[bookKey] = track uid）；
  /// - 漫画：[pageIndex]；
  /// - 游戏：只有 [bookKey]（`galgames.id`），台词在文本钩子历史里。
  ///
  /// 时间轴来源误传字符偏移会被断言拦下（[source] 为 video / music 时
  /// [normCharOffset] / [normCharLength] 必须为 null）。
  ///
  /// [note] 是制出的那张卡的句柄（`AnkiNoteHandle` 的两半，拍板台 pr5240a）：id 与收藏
  /// 成对传、成对存，不能只存 id。
  Future<void> addMinedSentence({
    required String source,
    required String dateKey,
    String expression = '',
    String reading = '',
    String glossary = '',
    String sentence = '',
    String? documentTitle,
    String? chapterLabel,
    String? bookKey,
    int? sectionIndex,
    int? normCharOffset,
    int? normCharLength,
    int? positionMs,
    int? durationMs,
    int? pageIndex,
    ({int noteId, String? collection})? note,
  }) {
    assert(
      !((source == 'video' || source == 'music') &&
          (normCharOffset != null || normCharLength != null)),
      'time-axis mined sentences carry positionMs / durationMs, '
      'not character offsets',
    );
    return transaction(() async {
      final int id = await into(minedSentences).insert(
        MinedSentencesCompanion.insert(
          source: source,
          dateKey: dateKey,
          expression: Value(expression),
          reading: Value(reading),
          sentence: Value(sentence),
          documentTitle: Value(documentTitle),
          chapterLabel: Value(chapterLabel),
          bookKey: Value(bookKey),
          sectionIndex: Value(sectionIndex),
          normCharOffset: Value(normCharOffset),
          normCharLength: Value(normCharLength),
          positionMs: Value(positionMs),
          durationMs: Value(durationMs),
          pageIndex: Value(pageIndex),
          noteId: Value(note?.noteId),
          ankiCollection: Value(note?.collection),
          createdAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await insertMinedGlossaries(this as FushiDatabase, <int, String>{
        id: glossary,
      });
      await _trimMinedSentences();
    });
  }

  /// 全部制卡历史（不含释义），按 createdAt 倒序（最近在前；同一毫秒按 id 倒序）。
  Future<List<MinedSentenceRow>> getAllMinedSentences() =>
      (this as FushiDatabase)._runReadOnlySelect(
        select(minedSentences)..orderBy([
          (t) => OrderingTerm.desc(t.createdAt),
          (t) => OrderingTerm.desc(t.id),
        ]),
        minedSentences,
      );

  /// 制卡历史 [ids] 里还在的那些。
  Future<Set<int>> existingMinedSentenceIds(Iterable<int> ids) async {
    final $MinedSentencesTable t = minedSentences;
    return (await (selectOnly(t)
              ..addColumns(<Expression<Object>>[t.id])
              ..where(t.id.isInKeys(ids)))
            .map((TypedResult r) => r.read(t.id)!)
            .get())
        .toSet();
  }

  /// 制卡历史 [ids] 的释义原文，按 id；没有释义的不在里面。一条约 86 KB：只给导出、导入
  /// Fushi 复习这类真要释义的地方用，几百条以上分批取。
  Future<Map<int, String>> minedGlossariesOf(Iterable<int> ids) =>
      loadMinedGlossaries(this as FushiDatabase, ids, withStyles: true);

  /// [minedGlossariesOf] 的不带样式版：长 `<style>` 的正文留空，其余一样。只要释义文字的
  /// 地方（桌面小组件）用。
  Future<Map<int, String>> minedGlossaryMarkupsOf(Iterable<int> ids) =>
      loadMinedGlossaries(this as FushiDatabase, ids, withStyles: false);

  /// 收藏夹列的三张表（收藏句 / 收藏词 / 制卡历史）任一有写入就发一次；不带数据，订阅方
  /// 自己重读。
  Stream<void> watchSavedEntriesChanged() => tableUpdates(
    TableUpdateQuery.onAllTables(<ResultSetImplementation<dynamic, dynamic>>[
      favoriteSentences,
      favoriteWords,
      minedSentences,
    ]),
  );

  /// 原句（去首尾空白）落在 [sentences] 里的制卡历史的「原句 + 出处」（原句已去首尾
  /// 空白）。首页「收藏句子」小组件判几句收藏有没有制过卡用：只查这几句，不读整张
  /// 制卡历史。[sentences] 为空直接返回空。
  Future<List<({String sentence, String? bookKey})>> getMinedSentenceOrigins(
    Iterable<String> sentences,
  ) async {
    final List<String> wanted = <String>{
      for (final String s in sentences)
        if (s.trim().isNotEmpty) s.trim(),
    }.toList();
    if (wanted.isEmpty) return const <({String sentence, String? bookKey})>[];
    final $MinedSentencesTable t = minedSentences;
    final Expression<String> trimmed = t.sentence.trim();
    final List<TypedResult> rows =
        await (selectOnly(t)
              ..addColumns(<Expression<Object>>[trimmed, t.bookKey])
              ..where(trimmed.isInKeys(wanted)))
            .get();
    return <({String sentence, String? bookKey})>[
      for (final TypedResult r in rows)
        (sentence: r.read(trimmed)!, bookKey: r.read(t.bookKey)),
    ];
  }

  /// 最近 [limit] 条制卡历史（createdAt 倒序，不含释义）。桌面小组件用，见
  /// [getRecentFavoriteWords]。不能省掉排序改按 id 取头部——备份合并进来的旧行拿的是新 id，
  /// id 序不等于时间序。
  Future<List<MinedSentenceRow>> getRecentMinedSentences(int limit) =>
      (select(minedSentences)
            ..orderBy([
              (t) => OrderingTerm.desc(t.createdAt),
              (t) => OrderingTerm.desc(t.id),
            ])
            ..limit(limit))
          .get();

  /// 改写一条制卡历史的章内锚点（拍板 hSZjfrcejt：存量小说出处坐标迁移）。只在锚点仍是
  /// [expectedOffset] / [expectedLength] 时改——读到之后被别的写入动过就不覆盖。返回改到的
  /// 行数（0 = 行没了或已被改过）。
  Future<int> updateMinedSentenceCharAnchor(
    int id, {
    required int? expectedOffset,
    required int? expectedLength,
    required int normCharOffset,
    required int normCharLength,
  }) =>
      (update(minedSentences)..where(
            (t) =>
                t.id.equals(id) &
                t.normCharOffset.equalsNullable(expectedOffset) &
                t.normCharLength.equalsNullable(expectedLength),
          ))
          .write(
            MinedSentencesCompanion(
              normCharOffset: Value(normCharOffset),
              normCharLength: Value(normCharLength),
            ),
          );

  /// 删除一条制卡历史（按 id）。返回删除的行数。
  Future<int> removeMinedSentence(int id) =>
      (delete(minedSentences)..where((t) => t.id.equals(id))).go();

  /// 清空全部制卡历史。返回删除的行数。
  Future<int> clearMinedSentences() => delete(minedSentences).go();

  /// 清空全部收藏词（FavoriteWords 表）。返回删除的行数。收藏夹「清空」面板的
  /// 收藏词范围走这里，与 [clearMinedSentences] 对称，仅删本表不触碰其它收藏。
  Future<int> clearAllFavoriteWords() => delete(favoriteWords).go();

  /// 事务内 trim：超过 [FushiDatabase.kMinedSentenceHistoryLimit] 时按 id 升序删除最旧的超额行。
  Future<void> _trimMinedSentences() async {
    final int total = await minedSentences.count().getSingle();
    final int excess = total - FushiDatabase.kMinedSentenceHistoryLimit;
    if (excess <= 0) return;
    // 只在主键上挑行、一条语句删完；释义随行级联删掉。
    final $MinedSentencesTable oldest = alias(minedSentences, 'oldest');
    await (delete(minedSentences)..where(
          (t) => t.id.isInQuery(
            selectOnly(oldest)
              ..addColumns(<Expression<Object>>[oldest.id])
              ..orderBy(<OrderingTerm>[OrderingTerm.asc(oldest.id)])
              ..limit(excess),
          ),
        ))
        .go();
  }
}
