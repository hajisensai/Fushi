import 'package:fushi_audio/fushi_audio_core.dart' show FavoriteSentence;
import 'package:fushi_core/fushi_core.dart' show unwrapLatin1Mojibake;

/// A materialised, backend-agnostic snapshot of one device's aggregate state.
/// It carries the exact families AggregateMergeService folds (statistics +
/// favorites), the wire form the cloud backend stores as a per-device JSON
/// asset under the reserved `__aggregate__` namespace (TODO-1056 phase B):
/// the four statistic tables (reading / video watch / reading-hourly /
/// video-hourly), mining counts, favorite words, and the favorite-sentence
/// collection, each a flat row list keyed by the business identity the merge
/// folds use.
///
/// The snapshot is a pure value object: toJson / fromJson round-trip it, and
/// AggregateSyncService materialises it from a FushiDatabase and applies a
/// merged snapshot back. Keeping the shape here (not inline in the orchestrator)
/// makes the round-trip and the merge unit-testable without any backend, and
/// pins the wire format under one guard.
class AggregateSnapshot {
  const AggregateSnapshot({
    this.readingStats = const <ReadingStatRecord>[],
    this.videoStats = const <VideoStatRecord>[],
    this.readingHourly = const <HourlyRecord>[],
    this.readingHourlyByFormat = const <HourlyFormatRecord>[],
    this.videoHourly = const <HourlyRecord>[],
    this.miningStats = const <MiningRecord>[],
    this.lookupMiningCounters = const <LookupMiningRecord>[],
    this.favoriteWords = const <FavoriteWordRecord>[],
    this.favoriteSentences = const <FavoriteSentence>[],
    this.favoriteWordTombstones = const <AggregateTombstoneRecord>[],
    this.favoriteSentenceTombstones = const <AggregateTombstoneRecord>[],
    this.studySegments = const <StudySegmentRecord>[],
    this.studySegmentTombstones = const <StudyTombstoneRecord>[],
    this.webHistory = const <WebHistoryRecord>[],
    this.webBookmarks = const <WebBookmarkRecord>[],
    this.webHistoryTombstones = const <AggregateTombstoneRecord>[],
    this.webBookmarkTombstones = const <AggregateTombstoneRecord>[],
  });

  /// Wire format version. It is reserved for a genuinely BREAKING change (one
  /// that would make an old build mis-parse the payload); [fromJson] rejects a
  /// strictly-higher version by degrading to an empty snapshot. It is therefore
  /// deliberately NOT bumped for an ADDITIVE optional field.
  ///
  /// Forward/backward compatibility for additive fields (e.g. TODO-1204's
  /// `lookupMiningCounters`) rides on two invariants instead of the version:
  ///   - an OLD build reads a NEW payload and simply ignores the extra key it
  ///     does not know (it only reads the keys it asks for);
  ///   - a NEW build reads an OLD payload whose key is absent and defaults that
  ///     list to empty ([_decodeList] returns `[]` for a missing/non-list).
  /// Every family still folds either way. Bumping the version for an additive
  /// field would instead make every older peer reject the WHOLE snapshot, so the
  /// version stays put until a real incompatible reshape lands.
  static const int currentVersion = 1;

  final List<ReadingStatRecord> readingStats;
  final List<VideoStatRecord> videoStats;

  /// 阅读逐时**总量**（{dateKey, hour} 每桶一行 = 该小时全部阅读面之和）。
  /// 旧 wire 形状原样保留：不带 format 的旧端只认识这个 key，合并语义逐字节
  /// 不变（Never break userspace）。新端把它当「旧世界视角的小时总量」，应用
  /// 时只用来做差额归因（见 AggregateSyncService.applySnapshotToLocal）。
  final List<HourlyRecord> readingHourly;

  /// 阅读逐时**按写入面拆分**（{dateKey, hour, format} 每桶一行，v67）。加字段
  /// 走 additive-field 兼容不变量（见 [currentVersion] 注释）：旧端忽略本 key
  /// 且其上传不携带 → 新端把缺失当空列表，靠 [readingHourly] 差额归因兜底。
  final List<HourlyFormatRecord> readingHourlyByFormat;
  final List<HourlyRecord> videoHourly;
  final List<MiningRecord> miningStats;

  /// Per-book / per-video lookup + mine counters keyed by {title, sourceType,
  /// dateKey} (TODO-1204). Each row carries BOTH counts (lookupCount, mineCount)
  /// so the two columns of one `lookup_mining_counters` row travel together.
  final List<LookupMiningRecord> lookupMiningCounters;
  final List<FavoriteWordRecord> favoriteWords;
  final List<FavoriteSentence> favoriteSentences;

  /// 收藏词/收藏句的**删除墓碑**（互联完整支持批次：取消收藏此前只本地防复活、
  /// 不跨端传播——对端那台设备上永远删不掉）。additive 字段：旧端忽略、缺失当
  /// 空。仲裁在 [AggregateSyncService.mergeSnapshots]：墓碑 `deletedAt` 严格
  /// 大于收藏 `createdAt` → 删除胜（对端也删）；否则重收藏胜（墓碑退场，防
  /// 「删除僵尸」反向复活）。itemKey 与本地 `sync_deletion_tombstones` 同公式。
  final List<AggregateTombstoneRecord> favoriteWordTombstones;
  final List<AggregateTombstoneRecord> favoriteSentenceTombstones;

  /// v92 统计域 wire v2（additive 字段，走 [currentVersion] 注释的兼容不变量：
  /// 旧端忽略本 key、缺失当空）：学习事实段全量 + 按媒体身份的删除墓碑。
  ///
  /// 合并语义与 legacy 统计家族**不同**：不是 MAX-union，而是按 `uid` 并集、同 uid
  /// 取 `updatedAt` 大者（LWW）；墓碑 `deletedAt > segment.updatedAt` → 删除胜。
  /// 段有幂等键，两台设备各写各的 uid，并集天然不重复、不塌缩、不需要 deficit-lift。
  /// legacy 四张表的字段冻结（本地不再写），旧端仍靠它们；新端之间的新统计只走这里。
  final List<StudySegmentRecord> studySegments;
  final List<StudyTombstoneRecord> studySegmentTombstones;

  /// v128 内置浏览器（additive 字段，走 [currentVersion] 注释的兼容不变量）：
  /// 历史全量（按 url 并集：次数取大、最近访问取大、标题跟较新的访问走）与书签 /
  /// 文件夹全量（按 uid LWW `updatedAt`，父级用父文件夹 uid 表示）。
  ///
  /// 墓碑与本地 `sync_deletion_tombstones` 的 `webhistory` / `webbookmark` 同键：
  /// 历史 itemKey = url（`deletedAt > lastVisitedAt` 压制）或区间墓碑
  /// `~clear:<since>`（`since <= lastVisitedAt < deletedAt` 压制，永不退场）；书签
  /// itemKey = uid（`deletedAt > updatedAt` 压制）。属「收藏」族（[select] 的
  /// `favorites` 许可一并裁剪）。
  final List<WebHistoryRecord> webHistory;
  final List<WebBookmarkRecord> webBookmarks;
  final List<AggregateTombstoneRecord> webHistoryTombstones;
  final List<AggregateTombstoneRecord> webBookmarkTombstones;

  /// True when nothing in the snapshot would change a peer: used to skip an
  /// empty upload on a device that has no aggregate state yet.
  bool get isEmpty =>
      studySegments.isEmpty &&
      studySegmentTombstones.isEmpty &&
      readingStats.isEmpty &&
      videoStats.isEmpty &&
      readingHourly.isEmpty &&
      readingHourlyByFormat.isEmpty &&
      videoHourly.isEmpty &&
      miningStats.isEmpty &&
      lookupMiningCounters.isEmpty &&
      favoriteWords.isEmpty &&
      favoriteSentences.isEmpty &&
      // 只有墓碑也必须上传：纯删除同样要传播到对端。
      favoriteWordTombstones.isEmpty &&
      favoriteSentenceTombstones.isEmpty &&
      webHistory.isEmpty &&
      webBookmarks.isEmpty &&
      webHistoryTombstones.isEmpty &&
      webBookmarkTombstones.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': currentVersion,
    'readingStats': readingStats
        .map((ReadingStatRecord r) => r.toJson())
        .toList(),
    'videoStats': videoStats.map((VideoStatRecord r) => r.toJson()).toList(),
    'readingHourly': readingHourly.map((HourlyRecord r) => r.toJson()).toList(),
    'readingHourlyByFormat': readingHourlyByFormat
        .map((HourlyFormatRecord r) => r.toJson())
        .toList(),
    'videoHourly': videoHourly.map((HourlyRecord r) => r.toJson()).toList(),
    'miningStats': miningStats.map((MiningRecord r) => r.toJson()).toList(),
    'lookupMiningCounters': lookupMiningCounters
        .map((LookupMiningRecord r) => r.toJson())
        .toList(),
    'favoriteWords': favoriteWords
        .map((FavoriteWordRecord r) => r.toJson())
        .toList(),
    'favoriteSentences': favoriteSentences
        .map((FavoriteSentence s) => s.toJson())
        .toList(),
    'favoriteWordTombstones': favoriteWordTombstones
        .map((AggregateTombstoneRecord r) => r.toJson())
        .toList(),
    'favoriteSentenceTombstones': favoriteSentenceTombstones
        .map((AggregateTombstoneRecord r) => r.toJson())
        .toList(),
    'studySegments': studySegments
        .map((StudySegmentRecord r) => r.toJson())
        .toList(),
    'studySegmentTombstones': studySegmentTombstones
        .map((StudyTombstoneRecord r) => r.toJson())
        .toList(),
    'webHistory': webHistory.map((WebHistoryRecord r) => r.toJson()).toList(),
    'webBookmarks': webBookmarks
        .map((WebBookmarkRecord r) => r.toJson())
        .toList(),
    'webHistoryTombstones': webHistoryTombstones
        .map((AggregateTombstoneRecord r) => r.toJson())
        .toList(),
    'webBookmarkTombstones': webBookmarkTombstones
        .map((AggregateTombstoneRecord r) => r.toJson())
        .toList(),
  };

  /// Decodes a snapshot from a backend JSON asset. A null / non-map payload, or
  /// one whose version is strictly HIGHER than [currentVersion] (a future
  /// breaking reshape this build cannot understand), yields an empty snapshot —
  /// a peer snapshot the device cannot understand must degrade to a no-op, never
  /// abort the sweep. An equal / older version, or an additive key this build
  /// does not know, is read best-effort: known families fold, missing lists
  /// default to empty, and malformed individual rows are skipped, not fatal.
  static AggregateSnapshot fromJson(Object? json) {
    if (json is! Map) return const AggregateSnapshot();
    final Object? version = json['version'];
    if (version is int && version > currentVersion) {
      // A future device wrote a shape this build does not know: skip it rather
      // than mis-parse. Older/equal versions are read best-effort below.
      return const AggregateSnapshot();
    }
    return AggregateSnapshot(
      readingStats: _foldReadingStats(
        _decodeList(json['readingStats'], ReadingStatRecord.fromJson),
      ),
      videoStats: _decodeList(json['videoStats'], VideoStatRecord.fromJson),
      readingHourly: _decodeList(json['readingHourly'], HourlyRecord.fromJson),
      readingHourlyByFormat: _decodeList(
        json['readingHourlyByFormat'],
        HourlyFormatRecord.fromJson,
      ),
      videoHourly: _decodeList(json['videoHourly'], HourlyRecord.fromJson),
      miningStats: _decodeList(json['miningStats'], MiningRecord.fromJson),
      lookupMiningCounters: _foldLookupMining(
        _decodeList(json['lookupMiningCounters'], LookupMiningRecord.fromJson),
      ),
      favoriteWords: _decodeList(
        json['favoriteWords'],
        FavoriteWordRecord.fromJson,
      ),
      favoriteSentences: _decodeFavoriteSentences(json['favoriteSentences']),
      favoriteWordTombstones: _decodeList(
        json['favoriteWordTombstones'],
        AggregateTombstoneRecord.fromJson,
      ),
      favoriteSentenceTombstones: _decodeList(
        json['favoriteSentenceTombstones'],
        AggregateTombstoneRecord.fromJson,
      ),
      studySegments: _decodeList(
        json['studySegments'],
        StudySegmentRecord.fromJson,
      ),
      studySegmentTombstones: _decodeList(
        json['studySegmentTombstones'],
        StudyTombstoneRecord.fromJson,
      ),
      webHistory: _decodeList(json['webHistory'], WebHistoryRecord.fromJson),
      webBookmarks: _decodeList(
        json['webBookmarks'],
        WebBookmarkRecord.fromJson,
      ),
      webHistoryTombstones: _decodeList(
        json['webHistoryTombstones'],
        AggregateTombstoneRecord.fromJson,
      ),
      webBookmarkTombstones: _decodeList(
        json['webBookmarkTombstones'],
        AggregateTombstoneRecord.fromJson,
      ),
    );
  }

  /// 按用户的共享许可裁掉整族数据：互联通道的「共享统计 / 共享收藏夹」两个开关，
  /// 以及两条通道共用的设备级「同步浏览历史」开关。
  ///
  /// 快照的字段天然分成两族且不重叠：统计族（四张统计表 + 逐时桶 + 制卡计数 +
  /// 查词/制卡计数）与收藏族（收藏词 / 收藏句 + 两类删除墓碑）。裁剪就是把不许
  /// 共享的那一族整族置空，而不是在下游撒 if——下游的 merge / apply 面对空列表
  /// 已经是正确的 no-op（并集折叠里空集是单位元），无需任何特例分支。
  ///
  /// 墓碑跟着它保护的那一族走：收藏关掉时连「取消收藏」也不该外流，否则本设备的
  /// 删除意图仍在改写对端。
  ///
  /// 浏览器历史（及其墓碑）是**单独一族**，由 [webHistory] 许可代管（设备级
  /// 「同步浏览历史」，默认关，见 `kSyncWebHistoryPrefKey`）：浏览轨迹的隐私分量
  /// 远高于收藏，不能让「已开共享收藏」的存量用户升级后零操作就把整份历史推出去。
  /// 书签是用户主动收藏的网址，仍归收藏族。
  ///
  /// 三个许可都为真时返回入参本身（零拷贝，`identical` 仍成立，与
  /// [AggregateSyncService.filterTombstoned] 同纪律）。
  AggregateSnapshot select({
    required bool stats,
    required bool favorites,
    required bool webHistory,
  }) {
    if (stats && favorites && webHistory) return this;
    return AggregateSnapshot(
      readingStats: stats ? readingStats : const <ReadingStatRecord>[],
      videoStats: stats ? videoStats : const <VideoStatRecord>[],
      readingHourly: stats ? readingHourly : const <HourlyRecord>[],
      readingHourlyByFormat: stats
          ? readingHourlyByFormat
          : const <HourlyFormatRecord>[],
      videoHourly: stats ? videoHourly : const <HourlyRecord>[],
      miningStats: stats ? miningStats : const <MiningRecord>[],
      lookupMiningCounters: stats
          ? lookupMiningCounters
          : const <LookupMiningRecord>[],
      favoriteWords: favorites ? favoriteWords : const <FavoriteWordRecord>[],
      favoriteSentences: favorites
          ? favoriteSentences
          : const <FavoriteSentence>[],
      favoriteWordTombstones: favorites
          ? favoriteWordTombstones
          : const <AggregateTombstoneRecord>[],
      favoriteSentenceTombstones: favorites
          ? favoriteSentenceTombstones
          : const <AggregateTombstoneRecord>[],
      // 段与其墓碑属统计族：「共享统计」关掉时一起置空（墓碑跟着它保护的族走）。
      studySegments: stats ? studySegments : const <StudySegmentRecord>[],
      studySegmentTombstones: stats
          ? studySegmentTombstones
          : const <StudyTombstoneRecord>[],
      // v128 浏览器历史自成一族（[webHistory] 许可，连同墓碑）；书签归「收藏」族。
      webHistory: webHistory ? this.webHistory : const <WebHistoryRecord>[],
      webBookmarks: favorites ? webBookmarks : const <WebBookmarkRecord>[],
      webHistoryTombstones: webHistory
          ? webHistoryTombstones
          : const <AggregateTombstoneRecord>[],
      webBookmarkTombstones: favorites
          ? webBookmarkTombstones
          : const <AggregateTombstoneRecord>[],
    );
  }

  /// BUG-4243 遗留：旧端 / 未升级的 peer 上传的聚合里带 Latin-1 乱码书名行，
  /// [ReadingStatRecord.fromJson] 解码时已剥层，剥完可能与同一快照里的原桶撞键。
  /// 按合并同款 MAX-union 逐字段折叠（乱码行是原桶的拷贝，不能相加），否则下游
  /// 按键建 map 时后者覆盖前者、丢掉较大值。
  static List<ReadingStatRecord> _foldReadingStats(
    List<ReadingStatRecord> rows,
  ) {
    final Map<String, ReadingStatRecord> byKey = <String, ReadingStatRecord>{};
    for (final ReadingStatRecord r in rows) {
      final ReadingStatRecord? prev = byKey[r.key];
      byKey[r.key] = prev == null
          ? r
          : ReadingStatRecord(
              title: r.title,
              dateKey: r.dateKey,
              charactersRead: _max(prev.charactersRead, r.charactersRead),
              readingTimeMs: _max(prev.readingTimeMs, r.readingTimeMs),
              lastStatisticModified: _max(
                prev.lastStatisticModified,
                r.lastStatisticModified,
              ),
            );
    }
    return byKey.length == rows.length ? rows : byKey.values.toList();
  }

  /// 同 [_foldReadingStats]；撞键行的 bookKey 不一致时按跨端合并同款规则置 null
  /// （「无法唯一归因」，见 AggregateSyncService._mergeLookupMining）。
  static List<LookupMiningRecord> _foldLookupMining(
    List<LookupMiningRecord> rows,
  ) {
    final Map<String, LookupMiningRecord> byKey =
        <String, LookupMiningRecord>{};
    for (final LookupMiningRecord r in rows) {
      final LookupMiningRecord? prev = byKey[r.key];
      byKey[r.key] = prev == null
          ? r
          : LookupMiningRecord(
              bookKey: prev.bookKey == r.bookKey ? r.bookKey : null,
              title: r.title,
              sourceType: r.sourceType,
              dateKey: r.dateKey,
              lookupCount: _max(prev.lookupCount, r.lookupCount),
              mineCount: _max(prev.mineCount, r.mineCount),
            );
    }
    return byKey.length == rows.length ? rows : byKey.values.toList();
  }

  static int _max(int a, int b) => a > b ? a : b;

  static List<T> _decodeList<T>(
    Object? raw,
    T? Function(Map<String, Object?> row) decode,
  ) {
    if (raw is! List) return <T>[];
    final List<T> out = <T>[];
    for (final Object? e in raw) {
      if (e is! Map) continue;
      final Map<String, Object?> row = e.cast<String, Object?>();
      final T? decoded = decode(row);
      if (decoded != null) out.add(decoded);
    }
    return out;
  }

  static List<FavoriteSentence> _decodeFavoriteSentences(Object? raw) {
    if (raw is! List) return <FavoriteSentence>[];
    final List<FavoriteSentence> out = <FavoriteSentence>[];
    for (final Object? e in raw) {
      if (e is! Map) continue;
      try {
        out.add(FavoriteSentence.fromJson(e.cast<String, dynamic>()));
      } catch (_) {
        // Skip a malformed sentence rather than abort the whole snapshot.
      }
    }
    return out;
  }
}

/// One reading-statistics bucket keyed by {title, dateKey}.
class ReadingStatRecord {
  const ReadingStatRecord({
    required this.title,
    required this.dateKey,
    required this.charactersRead,
    required this.readingTimeMs,
    required this.lastStatisticModified,
  });

  final String title;
  final String dateKey;
  final int charactersRead;
  final int readingTimeMs;
  final int lastStatisticModified;

  /// Business identity for the MAX-union fold: two rows with the same key are
  /// the same bucket and get field-wise MAX-ed. Length-prefixed title so a
  /// separator inside the title cannot forge the field boundary.
  String get key => '${title.length}:$title|$dateKey';

  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    'dateKey': dateKey,
    'charactersRead': charactersRead,
    'readingTimeMs': readingTimeMs,
    'lastStatisticModified': lastStatisticModified,
  };

  static ReadingStatRecord? fromJson(Map<String, Object?> json) {
    final Object? title = json['title'];
    final Object? dateKey = json['dateKey'];
    if (title is! String || dateKey is! String) return null;
    return ReadingStatRecord(
      // BUG-4243：剥掉旧传输 bug 留下的 Latin-1 乱码层（撞键由
      // AggregateSnapshot._foldReadingStats 折叠）。
      title: unwrapLatin1Mojibake(title),
      dateKey: dateKey,
      charactersRead: _asInt(json['charactersRead']),
      readingTimeMs: _asInt(json['readingTimeMs']),
      lastStatisticModified: _asInt(json['lastStatisticModified']),
    );
  }
}

/// One video-watch-statistics bucket keyed by {title, dateKey}.
class VideoStatRecord {
  const VideoStatRecord({
    required this.title,
    required this.dateKey,
    required this.subtitleChars,
    required this.watchTimeMs,
    required this.lastModified,
  });

  final String title;
  final String dateKey;
  final int subtitleChars;
  final int watchTimeMs;
  final int lastModified;

  String get key => '${title.length}:$title|$dateKey';

  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    'dateKey': dateKey,
    'subtitleChars': subtitleChars,
    'watchTimeMs': watchTimeMs,
    'lastModified': lastModified,
  };

  static VideoStatRecord? fromJson(Map<String, Object?> json) {
    final Object? title = json['title'];
    final Object? dateKey = json['dateKey'];
    if (title is! String || dateKey is! String) return null;
    return VideoStatRecord(
      title: title,
      dateKey: dateKey,
      subtitleChars: _asInt(json['subtitleChars']),
      watchTimeMs: _asInt(json['watchTimeMs']),
      lastModified: _asInt(json['lastModified']),
    );
  }
}

/// One hourly-log bucket keyed by {dateKey, hour}. Shared shape for both the
/// reading and video hourly tables (each carries one duration column).
class HourlyRecord {
  const HourlyRecord({
    required this.dateKey,
    required this.hour,
    required this.durationMs,
  });

  final String dateKey;
  final int hour;
  final int durationMs;

  String get key => '$dateKey|$hour';

  Map<String, Object?> toJson() => <String, Object?>{
    'dateKey': dateKey,
    'hour': hour,
    'durationMs': durationMs,
  };

  static HourlyRecord? fromJson(Map<String, Object?> json) {
    final Object? dateKey = json['dateKey'];
    if (dateKey is! String) return null;
    return HourlyRecord(
      dateKey: dateKey,
      hour: _asInt(json['hour']),
      durationMs: _asInt(json['durationMs']),
    );
  }
}

/// One reading hourly-log bucket keyed by {dateKey, hour, format} (v67 拆分维度
/// 的 wire 形状)。[format] 是写入面身份（`BookFormat.dbValue`；`''` = 历史未区分
/// 桶），逐字节透传——未来新增格式值在旧端也原样保留、不折叠。
class HourlyFormatRecord {
  const HourlyFormatRecord({
    required this.dateKey,
    required this.hour,
    required this.format,
    required this.durationMs,
  });

  final String dateKey;
  final int hour;
  final String format;
  final int durationMs;

  /// 长度前缀防歧义（风格同 [MiningRecord.key]）：format 是自由串。
  String get key => '${format.length}:$format|$dateKey|$hour';

  Map<String, Object?> toJson() => <String, Object?>{
    'dateKey': dateKey,
    'hour': hour,
    'format': format,
    'durationMs': durationMs,
  };

  static HourlyFormatRecord? fromJson(Map<String, Object?> json) {
    final Object? dateKey = json['dateKey'];
    final Object? format = json['format'];
    if (dateKey is! String || format is! String) return null;
    return HourlyFormatRecord(
      dateKey: dateKey,
      hour: _asInt(json['hour']),
      format: format,
      durationMs: _asInt(json['durationMs']),
    );
  }
}

/// One mining-statistics bucket keyed by {sourceType, dateKey}.
class MiningRecord {
  const MiningRecord({
    required this.sourceType,
    required this.dateKey,
    required this.count,
  });

  final String sourceType;
  final String dateKey;
  final int count;

  String get key => '${sourceType.length}:$sourceType|$dateKey';

  Map<String, Object?> toJson() => <String, Object?>{
    'sourceType': sourceType,
    'dateKey': dateKey,
    'count': count,
  };

  static MiningRecord? fromJson(Map<String, Object?> json) {
    final Object? sourceType = json['sourceType'];
    final Object? dateKey = json['dateKey'];
    if (sourceType is! String || dateKey is! String) return null;
    return MiningRecord(
      sourceType: sourceType,
      dateKey: dateKey,
      count: _asInt(json['count']),
    );
  }
}

/// One lookup/mining counter bucket keyed by {title, sourceType, dateKey}
/// (TODO-1204). Mirrors one `lookup_mining_counters` row: both counters
/// (lookupCount, mineCount) travel together and are MAX-ed independently on
/// merge. [bookKey] is optional metadata (the book/video identity) that is NOT
/// part of the dedupe key (a no-book lookup has title='' and bookKey=null); it
/// travels so a peer-only bucket lands with its book identity, and on a key
/// collision the merge keeps whichever side has a non-null bookKey.
class LookupMiningRecord {
  const LookupMiningRecord({
    required this.bookKey,
    required this.title,
    required this.sourceType,
    required this.dateKey,
    required this.lookupCount,
    required this.mineCount,
  });

  final String? bookKey;
  final String title;
  final String sourceType;
  final String dateKey;
  final int lookupCount;
  final int mineCount;

  /// Business identity for the MAX-union fold, exactly the table's unique key
  /// {title, sourceType, dateKey}. Length-prefixed title / sourceType so a
  /// separator inside a field cannot forge the boundary.
  String get key =>
      '${title.length}:$title|${sourceType.length}:$sourceType|$dateKey';

  Map<String, Object?> toJson() => <String, Object?>{
    'bookKey': bookKey,
    'title': title,
    'sourceType': sourceType,
    'dateKey': dateKey,
    'lookupCount': lookupCount,
    'mineCount': mineCount,
  };

  static LookupMiningRecord? fromJson(Map<String, Object?> json) {
    final Object? title = json['title'];
    final Object? sourceType = json['sourceType'];
    final Object? dateKey = json['dateKey'];
    if (title is! String || sourceType is! String || dateKey is! String) {
      return null;
    }
    final String? bookKey = json['bookKey'] as String?;
    return LookupMiningRecord(
      // BUG-4243：同 ReadingStatRecord.fromJson。
      bookKey: bookKey == null ? null : unwrapLatin1Mojibake(bookKey),
      title: unwrapLatin1Mojibake(title),
      sourceType: sourceType,
      dateKey: dateKey,
      lookupCount: _asInt(json['lookupCount']),
      mineCount: _asInt(json['mineCount']),
    );
  }
}

/// One favorite word keyed by {expression, reading, sourceType}. createdAt /
/// glossary / dateKey travel so a peer-only word lands with its own metadata,
/// but they are NOT part of the dedupe identity (mirrors favorite_words' unique
/// key).
class FavoriteWordRecord {
  const FavoriteWordRecord({
    required this.expression,
    required this.reading,
    required this.glossary,
    required this.sourceType,
    required this.dateKey,
    required this.createdAt,
    this.bookKey,
    this.title = '',
    this.sentence = '',
  });

  final String expression;
  final String reading;
  final String glossary;
  final String sourceType;
  final String dateKey;
  final int createdAt;

  /// 收藏归属的书 / 视频身份与标题（BUG-2421）。wire 上可选（null / 空串不发）：
  /// 老对端不认这两个键照常解析，老对端发来的记录缺键回落 null / ''。
  /// 不进 [uniqueKey]（仍与 `favorite_words` 唯一键 `{expression, reading, sourceType}` 对齐）。
  final String? bookKey;
  final String title;

  /// v114 收藏上下文里的原句。wire 上可选（空串不发）：旧对端不认该键照常解析，
  /// 旧对端发来的记录缺键回落 ''。本机定位锚点（章节 / 字符偏移）仍不上行。
  final String sentence;

  /// Dedupe identity: {expression, reading, sourceType}, exactly the table's
  /// unique key. Length-prefixed so a separator inside a field cannot forge a
  /// boundary.
  String get uniqueKey =>
      '${expression.length}:$expression|${reading.length}:$reading|$sourceType';

  Map<String, Object?> toJson() => <String, Object?>{
    'expression': expression,
    'reading': reading,
    'glossary': glossary,
    'sourceType': sourceType,
    'dateKey': dateKey,
    'createdAt': createdAt,
    if (bookKey != null && bookKey!.isNotEmpty) 'bookKey': bookKey,
    if (title.isNotEmpty) 'title': title,
    if (sentence.isNotEmpty) 'sentence': sentence,
  };

  static FavoriteWordRecord? fromJson(Map<String, Object?> json) {
    final Object? expression = json['expression'];
    final Object? sourceType = json['sourceType'];
    if (expression is! String || sourceType is! String) return null;
    final Object? rawBookKey = json['bookKey'];
    return FavoriteWordRecord(
      expression: expression,
      reading: (json['reading'] as String?) ?? '',
      glossary: (json['glossary'] as String?) ?? '',
      sourceType: sourceType,
      dateKey: (json['dateKey'] as String?) ?? '',
      createdAt: _asInt(json['createdAt']),
      bookKey: rawBookKey is String && rawBookKey.isNotEmpty
          ? rawBookKey
          : null,
      title: (json['title'] as String?) ?? '',
      sentence: (json['sentence'] as String?) ?? '',
    );
  }
}

/// v128 内置浏览器一条历史的 wire 形状（`web_browser_history` 去掉本机 id）。
/// 跨端身份是 [url]。
class WebHistoryRecord {
  const WebHistoryRecord({
    required this.url,
    required this.title,
    required this.lastVisitedAt,
    required this.visitCount,
  });

  final String url;
  final String title;
  final int lastVisitedAt;
  final int visitCount;

  Map<String, Object?> toJson() => <String, Object?>{
    'url': url,
    'title': title,
    'lastVisitedAt': lastVisitedAt,
    'visitCount': visitCount,
  };

  static WebHistoryRecord? fromJson(Map<String, Object?> json) {
    final Object? url = json['url'];
    if (url is! String || url.isEmpty) return null;
    return WebHistoryRecord(
      url: url,
      title: (json['title'] as String?) ?? '',
      lastVisitedAt: _asInt(json['lastVisitedAt']),
      visitCount: _asInt(json['visitCount']),
    );
  }
}

/// v128 内置浏览器一条书签 / 书签文件夹的 wire 形状。跨端身份是 [uid]；[url] 为
/// null = 文件夹；[parentUid] 为 null = 根目录（本机自增 parentId 不跨端）。
class WebBookmarkRecord {
  const WebBookmarkRecord({
    required this.uid,
    required this.title,
    required this.url,
    required this.parentUid,
    required this.position,
    required this.createdAt,
    required this.updatedAt,
  });

  final String uid;
  final String title;
  final String? url;
  final String? parentUid;
  final int position;
  final int createdAt;
  final int updatedAt;

  /// 换掉 [updatedAt] 的副本（合并落地截戳用）；戳没变时原样返回。
  WebBookmarkRecord withUpdatedAt(int at) => at == updatedAt
      ? this
      : WebBookmarkRecord(
          uid: uid,
          title: title,
          url: url,
          parentUid: parentUid,
          position: position,
          createdAt: createdAt,
          updatedAt: at,
        );

  Map<String, Object?> toJson() => <String, Object?>{
    'uid': uid,
    'title': title,
    if (url != null) 'url': url,
    if (parentUid != null) 'parentUid': parentUid,
    'position': position,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };

  static WebBookmarkRecord? fromJson(Map<String, Object?> json) {
    final Object? uid = json['uid'];
    if (uid is! String || uid.isEmpty) return null;
    final Object? url = json['url'];
    final Object? parentUid = json['parentUid'];
    return WebBookmarkRecord(
      uid: uid,
      title: (json['title'] as String?) ?? '',
      url: url is String ? url : null,
      parentUid: parentUid is String && parentUid.isNotEmpty ? parentUid : null,
      position: _asInt(json['position']),
      createdAt: _asInt(json['createdAt']),
      updatedAt: _asInt(json['updatedAt']),
    );
  }
}

/// Tolerant int coercion: a JSON int survives; a double or numeric string (from
/// a lenient encoder) is floored/parsed; anything else is 0.
int _asInt(Object? v) {
  if (v is int) return v;
  if (v is double) return v.toInt();
  if (v is String) return int.tryParse(v) ?? 0;
  return 0;
}

/// 收藏删除墓碑的 wire 行（互联完整支持批次）。[itemKey] 与本地
/// `sync_deletion_tombstones.itemKey` 同公式（词 =
/// `FushiDatabase.favoriteWordItemKey`；句 =
/// `FavoriteSentenceRepository.itemKeyOf`）；[deletedAt] 为删除毫秒戳，仲裁
/// 「删除 vs 重收藏」用（见 `AggregateSyncService.mergeSnapshots`）。
/// v92 学习事实段的 wire 形状（`study_segments` 一行一条，全字段透传）。
///
/// [uid] 是幂等键（写入方生成）；[updatedAt] 是 LWW 水位；其余字段是事实本身。
/// 字段集与本地表一一对应，同步落地按 uid `INSERT ... ON CONFLICT DO UPDATE WHERE
/// excluded.updated_at > local.updated_at`——同值重放是 no-op。
class StudySegmentRecord {
  const StudySegmentRecord({
    required this.uid,
    required this.deviceId,
    required this.mediaKind,
    required this.mediaKey,
    required this.format,
    required this.title,
    required this.startAt,
    required this.endAt,
    required this.dateKey,
    required this.hour,
    required this.durationMs,
    required this.chars,
    required this.pages,
    required this.updatedAt,
    this.profileName = '',
    this.lookups = 0,
  });

  final String uid;
  final String deviceId;
  final String mediaKind;
  final String mediaKey;
  final String format;
  final String title;
  final int startAt;
  final int endAt;
  final String dateKey;
  final int hour;
  final int durationMs;
  final int chars;
  final int pages;
  final int updatedAt;

  /// v105（统计按 Profile 隔离）：产生本段的 Profile **名字**（additive 字段；
  /// 旧端不发 = ''）。本机自增 `profile_id` 不跨端，名字是两端唯一能对上的
  /// 身份（备份合并 `_mergeProfilesAndChildren` 同一套按名映射）。落地时按名字
  /// 找本机同名 Profile；找不到 / 为空落进当前激活 Profile。
  final String profileName;

  /// v178：段内查词次数（`study_segments.lookups`，拍板台 4KOWK3c2mn）。additive
  /// 字段：旧端不发 = 0，0 也不发（无查词的段 JSON 逐字节不变）。随段 uid LWW 走，
  /// 所以会话编辑把段挪到别的日期时，查词跟着传到对端。
  final int lookups;

  /// 墓碑键（与 [StudyTombstoneRecord.key] 同公式）：v105 起带 Profile 名，A
  /// Profile 的碑只压 A 的段。
  String get mediaIdentity => '$profileName|$mediaKind|$mediaKey';

  /// 同一段换一个 LWW 戳（毒戳截断用，见 [AggregateMergeService.mergeStudySegments]）。
  StudySegmentRecord withUpdatedAt(int at) => StudySegmentRecord(
    uid: uid,
    deviceId: deviceId,
    mediaKind: mediaKind,
    mediaKey: mediaKey,
    format: format,
    title: title,
    startAt: startAt,
    endAt: endAt,
    dateKey: dateKey,
    hour: hour,
    durationMs: durationMs,
    chars: chars,
    pages: pages,
    updatedAt: at,
    profileName: profileName,
    lookups: lookups,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'uid': uid,
    'deviceId': deviceId,
    'mediaKind': mediaKind,
    'mediaKey': mediaKey,
    'format': format,
    'title': title,
    'startAt': startAt,
    'endAt': endAt,
    'dateKey': dateKey,
    'hour': hour,
    'durationMs': durationMs,
    'chars': chars,
    'pages': pages,
    'updatedAt': updatedAt,
    if (profileName.isNotEmpty) 'profileName': profileName,
    if (lookups != 0) 'lookups': lookups,
  };

  static StudySegmentRecord? fromJson(Map<String, Object?> json) {
    final Object? uid = json['uid'];
    final Object? mediaKind = json['mediaKind'];
    final Object? mediaKey = json['mediaKey'];
    final Object? dateKey = json['dateKey'];
    if (uid is! String ||
        uid.isEmpty ||
        mediaKind is! String ||
        mediaKey is! String ||
        dateKey is! String) {
      return null;
    }
    return StudySegmentRecord(
      uid: uid,
      deviceId: json['deviceId'] is String ? json['deviceId']! as String : '',
      mediaKind: mediaKind,
      mediaKey: mediaKey,
      format: json['format'] is String ? json['format']! as String : '',
      title: json['title'] is String ? json['title']! as String : '',
      startAt: _asInt(json['startAt']),
      endAt: _asInt(json['endAt']),
      dateKey: dateKey,
      hour: _asInt(json['hour']),
      durationMs: _asInt(json['durationMs']),
      chars: _asInt(json['chars']),
      pages: _asInt(json['pages']),
      updatedAt: _asInt(json['updatedAt']),
      profileName: json['profileName'] is String
          ? json['profileName']! as String
          : '',
      lookups: _asInt(json['lookups']),
    );
  }
}

/// v92 按媒体身份的统计删除墓碑（`study_segment_tombstones` 一行一条）。
///
/// v105：带 [profileName]（同 [StudySegmentRecord.profileName]）。落地时名字对不上
/// 本机任何 Profile 的碑**丢弃**而不是落进激活 Profile——碑会压制该媒体删除之前
/// 的全部段，落错 Profile 就是把别人的历史删了。
class StudyTombstoneRecord {
  const StudyTombstoneRecord({
    required this.mediaKind,
    required this.mediaKey,
    required this.deletedAt,
    this.profileName = '',
  });

  final String mediaKind;
  final String mediaKey;
  final int deletedAt;
  final String profileName;

  String get key => '$profileName|$mediaKind|$mediaKey';

  /// 同一块碑换一个删除戳（毒戳截断用，见 [AggregateMergeService.mergeStudyTombstones]）。
  StudyTombstoneRecord withDeletedAt(int at) => StudyTombstoneRecord(
    mediaKind: mediaKind,
    mediaKey: mediaKey,
    deletedAt: at,
    profileName: profileName,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'mediaKind': mediaKind,
    'mediaKey': mediaKey,
    'deletedAt': deletedAt,
    if (profileName.isNotEmpty) 'profileName': profileName,
  };

  static StudyTombstoneRecord? fromJson(Map<String, Object?> json) {
    final Object? mediaKind = json['mediaKind'];
    final Object? mediaKey = json['mediaKey'];
    if (mediaKind is! String || mediaKey is! String || mediaKey.isEmpty) {
      return null;
    }
    return StudyTombstoneRecord(
      mediaKind: mediaKind,
      mediaKey: mediaKey,
      deletedAt: _asInt(json['deletedAt']),
      profileName: json['profileName'] is String
          ? json['profileName']! as String
          : '',
    );
  }
}

class AggregateTombstoneRecord {
  const AggregateTombstoneRecord({
    required this.itemKey,
    required this.deletedAt,
  });

  final String itemKey;
  final int deletedAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'itemKey': itemKey,
    'deletedAt': deletedAt,
  };

  static AggregateTombstoneRecord? fromJson(Map<String, Object?> json) {
    final Object? itemKey = json['itemKey'];
    if (itemKey is! String || itemKey.isEmpty) return null;
    return AggregateTombstoneRecord(
      itemKey: itemKey,
      deletedAt: _asInt(json['deletedAt']),
    );
  }
}
