// 第 3 批 F5b：从偏好表搬出来的状态键族的专用表读写口（设计 §3.5、§10.1 第 3 条）。
// 表定义在 batch3_tables.dart 的 F5b 段；旧键族已退役（retired_pref_families.dart），
// 写它们抛 StateError，这里是唯一读写口。
part of 'database.dart';

/// `media_play_coverage.media_type`：视频（`video_books.book_uid` / 远端 id，远端按集带
/// `#ep<n>` 后缀）。
const String kMediaPlayCoverageVideo = 'video';

/// `media_play_coverage.media_type`：音乐曲目（`music_tracks.track_uid`）。
const String kMediaPlayCoverageMusic = 'music';

/// 远端 host-playlist 按集的覆盖身份（BUG-2587）：[episodeIndex] ≤ 0 = 整条本身，
/// 否则带 `#ep<index>` 后缀——与视频断点按集身份同一约定。各集片内区间从 0 起算，共用
/// 一份并集会把第 2 集起整段判成「已看过」。
String videoCoverageUid(String videoUid, int episodeIndex) =>
    episodeIndex <= 0 ? videoUid : '$videoUid#ep$episodeIndex';

/// SQLite 一条语句的绑定变量上限之内的分块大小（各读写口共用）。
const int _kStateTablesChunk = 500;

mixin _FushiDbStateTables on _$FushiDatabase {
  int _stateNowMs() => DateTime.now().millisecondsSinceEpoch;

  // ── video_playback_settings ───────────────────────────────────────────

  /// [videoUid] 的逐条播放设置；没有行时 null。
  Future<VideoPlaybackSettingsRow?> getVideoPlaybackSettings(String videoUid) =>
      (select(
        videoPlaybackSettings,
      )..where((t) => t.videoUid.equals(videoUid))).getSingleOrNull();

  /// 一批视频的逐条播放设置（没有行的不出现在结果里）。
  Future<Map<String, VideoPlaybackSettingsRow>> getVideoPlaybackSettingsFor(
    Iterable<String> videoUids,
  ) async {
    final List<String> uids = videoUids.toSet().toList(growable: false);
    final Map<String, VideoPlaybackSettingsRow> out =
        <String, VideoPlaybackSettingsRow>{};
    for (int i = 0; i < uids.length; i += _kStateTablesChunk) {
      final List<String> chunk = uids.sublist(
        i,
        i + _kStateTablesChunk > uids.length
            ? uids.length
            : i + _kStateTablesChunk,
      );
      for (final VideoPlaybackSettingsRow row in await (select(
        videoPlaybackSettings,
      )..where((t) => t.videoUid.isInKeys(chunk))).get()) {
        out[row.videoUid] = row;
      }
    }
    return out;
  }

  /// 观察 [videoUid] 的逐条播放设置（行变化即推一次当前值）。
  Stream<VideoPlaybackSettingsRow?> watchVideoPlaybackSettings(
    String videoUid,
  ) => (select(
    videoPlaybackSettings,
  )..where((t) => t.videoUid.equals(videoUid))).watchSingleOrNull();

  /// 只改 [patch] 里给了值的字段（没有行就建行，其余字段取缺省）。`updated_at` 恒盖成
  /// 现在。带戳字段（调轴 / 音轨 / 副字幕 / 副字幕调轴）的值与戳必须在同一个 [patch] 里
  /// 给——同行原子写，「值与戳分两次写」的中间态从结构上不存在。
  Future<void> patchVideoPlaybackSettings(
    String videoUid,
    VideoPlaybackSettingsCompanion patch,
  ) {
    final VideoPlaybackSettingsCompanion row = patch.copyWith(
      videoUid: Value<String>(videoUid),
      updatedAt: Value<int>(_stateNowMs()),
    );
    return into(videoPlaybackSettings).insert(
      row,
      onConflict: DoUpdate(
        (_) => row,
        target: <Column>[videoPlaybackSettings.videoUid],
      ),
    );
  }

  // ── video_collection_playback_settings ────────────────────────────────

  /// 合集（系列）记住的音量 / 倍速；没有行时 null。
  Future<VideoCollectionPlaybackSettingsRow?>
  getVideoCollectionPlaybackSettings(int collectionId) => (select(
    videoCollectionPlaybackSettings,
  )..where((t) => t.collectionId.equals(collectionId))).getSingleOrNull();

  /// 只改 [patch] 里给了值的字段（没有行就建行）。
  Future<void> patchVideoCollectionPlaybackSettings(
    int collectionId,
    VideoCollectionPlaybackSettingsCompanion patch,
  ) {
    final VideoCollectionPlaybackSettingsCompanion row = patch.copyWith(
      collectionId: Value<int>(collectionId),
      updatedAt: Value<int>(_stateNowMs()),
    );
    return into(videoCollectionPlaybackSettings).insert(
      row,
      onConflict: DoUpdate(
        (_) => row,
        target: <Column>[videoCollectionPlaybackSettings.collectionId],
      ),
    );
  }

  // ── media_play_coverage ───────────────────────────────────────────────

  /// 已计入学习时长的时间窗并集（IntervalCoverage JSON）；没有时 null。
  Future<String?> getMediaPlayCoverage(
    String mediaType,
    String mediaUid,
  ) async {
    final MediaPlayCoverageRow? row =
        await (select(mediaPlayCoverage)..where(
              (t) =>
                  t.mediaType.equals(mediaType) & t.mediaUid.equals(mediaUid),
            ))
            .getSingleOrNull();
    return row?.coverageJson;
  }

  /// 写时间窗并集。
  Future<void> setMediaPlayCoverage(
    String mediaType,
    String mediaUid,
    String coverageJson,
  ) => into(mediaPlayCoverage).insertOnConflictUpdate(
    MediaPlayCoverageCompanion.insert(
      mediaType: mediaType,
      mediaUid: mediaUid,
      coverageJson: coverageJson,
      updatedAt: _stateNowMs(),
    ),
  );

  /// 删这些条目的时间窗并集，连同远端按集的 `<uid>#ep<n>`（[videoCoverageUid]）。
  /// [mediaUids] 为 null = 删 [mediaType] 的全部（清空该域统计时）。
  Future<void> deleteMediaPlayCoverage(
    String mediaType, {
    Iterable<String>? mediaUids,
  }) async {
    if (mediaUids == null) {
      await (delete(
        mediaPlayCoverage,
      )..where((t) => t.mediaType.equals(mediaType))).go();
      return;
    }
    // 一块一条语句（语句数与条目数无关，BUG-4748 的 N+1 钉子）：整条精确匹配，按集行
    // 精确比前缀 `<uid>#ep`（不用 LIKE，uid 里的 `_` / `%` 不当通配）。
    final List<String> uids = mediaUids.toSet().toList(growable: false);
    const int chunkSize = _kStateTablesChunk ~/ 2;
    for (int i = 0; i < uids.length; i += chunkSize) {
      final List<String> chunk = uids.sublist(
        i,
        i + chunkSize < uids.length ? i + chunkSize : uids.length,
      );
      final String clauses = <String>[
        for (int j = 0; j < chunk.length; j++)
          '(media_uid = ?${j + 2} OR substr(media_uid, 1, length(?${j + 2}) + 3) '
              "= ?${j + 2} || '#ep')",
      ].join(' OR ');
      await customUpdate(
        'DELETE FROM media_play_coverage WHERE media_type = ?1 AND ($clauses)',
        variables: <Variable<Object>>[
          Variable<String>(mediaType),
          for (final String uid in chunk) Variable<String>(uid),
        ],
        updates: <TableInfo<Table, Object?>>{mediaPlayCoverage},
        updateKind: UpdateKind.delete,
      );
    }
  }

  // ── tts_resume_points ─────────────────────────────────────────────────

  /// [bookKey] 的 TTS 朗读断点；没有时 null。
  Future<TtsResumePointRow?> getTtsResumePoint(String bookKey) => (select(
    ttsResumePoints,
  )..where((t) => t.bookKey.equals(bookKey))).getSingleOrNull();

  /// 写 TTS 朗读断点（整行覆盖）。
  Future<void> setTtsResumePoint({
    required String bookKey,
    required int section,
    required int matchStart,
    required int offsetMs,
    required String audioKey,
  }) => into(ttsResumePoints).insertOnConflictUpdate(
    TtsResumePointsCompanion.insert(
      bookKey: bookKey,
      section: section,
      matchStart: matchStart,
      offsetMs: offsetMs,
      audioKey: audioKey,
      updatedAt: _stateNowMs(),
    ),
  );

  // ── airing_calendar_cache ─────────────────────────────────────────────

  /// 签名为 [signature] 的放送日历缓存；没有时 null（过期判断由调用方按 `fetched_at`）。
  Future<AiringCalendarCacheRow?> getAiringCalendarCache(String signature) =>
      (select(
        airingCalendarCache,
      )..where((t) => t.signature.equals(signature))).getSingleOrNull();

  /// 写放送日历缓存：只留最近一次成功拉取（其余签名的行同事务删）。
  Future<void> putAiringCalendarCache({
    required String signature,
    required int fetchedAt,
    required String episodesJson,
  }) => transaction(() async {
    await (delete(
      airingCalendarCache,
    )..where((t) => t.signature.equals(signature).not())).go();
    await into(airingCalendarCache).insertOnConflictUpdate(
      AiringCalendarCacheCompanion.insert(
        signature: signature,
        fetchedAt: fetchedAt,
        episodesJson: episodesJson,
      ),
    );
  });

  // ── update_feed_checks ────────────────────────────────────────────────

  /// 更新流域 [feedKind]（`UpdateFeedKind.dbValue`）上次后台检查完成的时刻；没查过 null。
  Future<int?> getUpdateFeedLastCheckedAt(String feedKind) async {
    final UpdateFeedCheckRow? row = await (select(
      updateFeedChecks,
    )..where((t) => t.feedKind.equals(feedKind))).getSingleOrNull();
    return row?.lastCheckedAt;
  }

  /// 记下 [feedKind] 这一轮检查完成的时刻（失败也照记）。
  Future<void> setUpdateFeedLastCheckedAt(String feedKind, int checkedAtMs) =>
      into(updateFeedChecks).insertOnConflictUpdate(
        UpdateFeedChecksCompanion.insert(
          feedKind: feedKind,
          lastCheckedAt: checkedAtMs,
        ),
      );

  // ── epub_spread_cache ─────────────────────────────────────────────────

  /// EPUB 跨页配对分析缓存（`{章序号: 与下一章成对}` JSON）；没有时 null。
  Future<String?> getEpubSpreadCache(String bookId) async {
    final EpubSpreadCacheRow? row = await (select(
      epubSpreadCache,
    )..where((t) => t.bookId.equals(bookId))).getSingleOrNull();
    return row?.matchesJson;
  }

  /// 写 EPUB 跨页配对分析缓存。
  Future<void> setEpubSpreadCache(String bookId, String matchesJson) =>
      into(epubSpreadCache).insertOnConflictUpdate(
        EpubSpreadCacheCompanion.insert(
          bookId: bookId,
          matchesJson: matchesJson,
          analyzedAt: _stateNowMs(),
        ),
      );

  // ── galgame_capture_memories / galgame_lookup_surfaces ────────────────

  /// 游戏 [exeKey] 的捕获选择记忆（`GalCaptureMemory` JSON）；没有时 null。
  Future<String?> getGalgameCaptureMemory(String exeKey) async {
    final GalgameCaptureMemoryRow? row = await (select(
      galgameCaptureMemories,
    )..where((t) => t.exeKey.equals(exeKey))).getSingleOrNull();
    return row?.memoryJson;
  }

  /// 全部游戏的捕获选择记忆（exe 键 → JSON；一款游戏一行，量很小）。
  Future<Map<String, String>> getAllGalgameCaptureMemories() async =>
      <String, String>{
        for (final GalgameCaptureMemoryRow row in await select(
          galgameCaptureMemories,
        ).get())
          row.exeKey: row.memoryJson,
      };

  /// 写捕获选择记忆；[memoryJson] 为 null = 忘掉。
  Future<void> setGalgameCaptureMemory(String exeKey, String? memoryJson) {
    if (memoryJson == null) {
      return (delete(
        galgameCaptureMemories,
      )..where((t) => t.exeKey.equals(exeKey))).go();
    }
    return into(galgameCaptureMemories).insertOnConflictUpdate(
      GalgameCaptureMemoriesCompanion.insert(
        exeKey: exeKey,
        memoryJson: memoryJson,
        updatedAt: _stateNowMs(),
      ),
    );
  }

  /// 游戏 [exeKey] 的查词浮层方案 JSON；没有时 null。
  Future<String?> getGalgameLookupSurface(String exeKey) async {
    final GalgameLookupSurfaceRow? row = await (select(
      galgameLookupSurfaces,
    )..where((t) => t.exeKey.equals(exeKey))).getSingleOrNull();
    return row?.profileJson;
  }

  /// 全部游戏的查词浮层方案（exe 键 → JSON）。
  Future<Map<String, String>> getAllGalgameLookupSurfaces() async =>
      <String, String>{
        for (final GalgameLookupSurfaceRow row in await select(
          galgameLookupSurfaces,
        ).get())
          row.exeKey: row.profileJson,
      };

  /// 写查词浮层方案；[profileJson] 为 null = 删掉。
  Future<void> setGalgameLookupSurface(String exeKey, String? profileJson) {
    if (profileJson == null) {
      return (delete(
        galgameLookupSurfaces,
      )..where((t) => t.exeKey.equals(exeKey))).go();
    }
    return into(galgameLookupSurfaces).insertOnConflictUpdate(
      GalgameLookupSurfacesCompanion.insert(
        exeKey: exeKey,
        profileJson: profileJson,
        updatedAt: _stateNowMs(),
      ),
    );
  }

  // ── 跨设备同步的状态字段（state_sync.dart，BUG-5780）──────────────────

  /// 本机全部可同步状态字段（[kStateSyncFields] 登记的表与字段）；从没设过也没清过
  /// （值 null 且戳 0）的字段不出。
  Future<List<StateSyncEntry>> readStateSyncEntries() async {
    final List<StateSyncEntry> out = <StateSyncEntry>[];
    void add(String table, String row, String field, Object? value, int at) {
      if (value == null && at <= 0) return;
      out.add(
        StateSyncEntry(
          table: table,
          row: row,
          field: field,
          value: value,
          at: at < 0 ? 0 : at,
        ),
      );
    }

    for (final VideoPlaybackSettingsRow row in await select(
      videoPlaybackSettings,
    ).get()) {
      _kVideoPlaybackSyncFields.forEach((
        String field,
        _VideoPlaybackSyncField f,
      ) {
        if (!f.exportable(row)) return;
        add(
          kStateSyncVideoPlayback,
          row.videoUid,
          field,
          f.value(row),
          f.at(row),
        );
      });
    }
    for (final QueryRow row in await customSelect(
      'SELECT c.name AS name, c.collection_type AS collection_type, '
      's.volume AS volume, s.volume_at AS volume_at, '
      's.speed AS speed, s.speed_at AS speed_at '
      'FROM video_collection_playback_settings s '
      'JOIN media_collections c ON c.id = s.collection_id',
      readsFrom: <ResultSetImplementation<Table, Object?>>{
        videoCollectionPlaybackSettings,
        mediaCollections,
      },
    ).get()) {
      final String key = stateSyncCollectionRowKey(
        row.read<String>('name'),
        row.read<String>('collection_type'),
      );
      add(
        kStateSyncCollectionPlayback,
        key,
        'volume',
        row.readNullable<double>('volume'),
        row.read<int>('volume_at'),
      );
      add(
        kStateSyncCollectionPlayback,
        key,
        'speed',
        row.readNullable<double>('speed'),
        row.read<int>('speed_at'),
      );
    }
    for (final MediaPlayCoverageRow row in await select(
      mediaPlayCoverage,
    ).get()) {
      add(
        kStateSyncCoverage,
        stateSyncCoverageRowKey(row.mediaType, row.mediaUid),
        'coverage',
        row.coverageJson,
        row.updatedAt,
      );
    }
    for (final TtsResumePointRow row in await select(ttsResumePoints).get()) {
      add(
        kStateSyncTtsResume,
        row.bookKey,
        'point',
        _ttsPointValue(row),
        row.updatedAt,
      );
    }
    return out;
  }

  /// 把对端（已折叠成每字段最新一份，[foldStateSyncEntries]）的状态字段按 LWW 落到本机
  /// （[stateSyncLandingStamp]：毒戳不胜出、落地戳截到未来余量内，BUG-3367），一个事务。
  /// [nowMs] 缺省 = 现在。值形状不对的字段跳过；
  /// 本机没有对应合集的系列设置跳过。返回实际落库的字段键。
  ///
  /// 删除不跨设备（与 v182 设置同步删偏好键同样不传播）：本机删掉的行，对端还有时下一轮
  /// 会按「本机没有就收」回来。
  Future<Set<String>> applyStateSyncEntries(
    Iterable<StateSyncEntry> remote, {
    int? nowMs,
  }) {
    final int now = nowMs ?? _stateNowMs();
    return transaction(() async {
      final Set<String> adopted = <String>{};
      final Map<String, Map<String, List<StateSyncEntry>>> byTable =
          <String, Map<String, List<StateSyncEntry>>>{};
      for (final StateSyncEntry e in remote) {
        if (!(kStateSyncFields[e.table]?.contains(e.field) ?? false)) {
          continue;
        }
        byTable
            .putIfAbsent(e.table, () => <String, List<StateSyncEntry>>{})
            .putIfAbsent(e.row, () => <StateSyncEntry>[])
            .add(e);
      }
      await _applyVideoPlaybackSync(
        byTable[kStateSyncVideoPlayback] ?? <String, List<StateSyncEntry>>{},
        adopted,
        now,
      );
      await _applyCollectionPlaybackSync(
        byTable[kStateSyncCollectionPlayback] ??
            <String, List<StateSyncEntry>>{},
        adopted,
        now,
      );
      await _applyCoverageSync(
        byTable[kStateSyncCoverage] ?? <String, List<StateSyncEntry>>{},
        adopted,
        now,
      );
      await _applyTtsResumeSync(
        byTable[kStateSyncTtsResume] ?? <String, List<StateSyncEntry>>{},
        adopted,
        now,
      );
      return adopted;
    });
  }

  /// `video_playback_settings`：同一行的字段攒成一次 patch。
  Future<void> _applyVideoPlaybackSync(
    Map<String, List<StateSyncEntry>> byRow,
    Set<String> adopted,
    int nowMs,
  ) async {
    if (byRow.isEmpty) return;
    final Map<String, VideoPlaybackSettingsRow> locals =
        await getVideoPlaybackSettingsFor(byRow.keys);
    for (final MapEntry<String, List<StateSyncEntry>> v in byRow.entries) {
      final VideoPlaybackSettingsRow? local = locals[v.key];
      VideoPlaybackSettingsCompanion patch =
          const VideoPlaybackSettingsCompanion();
      bool any = false;
      for (final StateSyncEntry e in v.value) {
        final _VideoPlaybackSyncField f = _kVideoPlaybackSyncFields[e.field]!;
        final (bool ok, Object? value) = f.parse(e.value);
        if (!ok) continue;
        final int? at = stateSyncLandingStamp(
          localValue: local == null ? null : f.value(local),
          localAt: local == null ? 0 : f.at(local),
          remote: e,
          nowMs: nowMs,
        );
        if (at == null) continue;
        patch = f.put(patch, value, at);
        adopted.add(e.key);
        any = true;
      }
      if (any) await patchVideoPlaybackSettings(v.key, patch);
    }
  }

  /// `video_collection_playback_settings`：按自然键找本机合集（同名同类型的都落）。
  Future<void> _applyCollectionPlaybackSync(
    Map<String, List<StateSyncEntry>> byRow,
    Set<String> adopted,
    int nowMs,
  ) async {
    if (byRow.isEmpty) return;
    final Map<String, List<int>> idsByKey = <String, List<int>>{};
    for (final QueryRow row in await customSelect(
      'SELECT id, name, collection_type FROM media_collections',
      readsFrom: <ResultSetImplementation<Table, Object?>>{mediaCollections},
    ).get()) {
      idsByKey
          .putIfAbsent(
            stateSyncCollectionRowKey(
              row.read<String>('name'),
              row.read<String>('collection_type'),
            ),
            () => <int>[],
          )
          .add(row.read<int>('id'));
    }
    for (final MapEntry<String, List<StateSyncEntry>> s in byRow.entries) {
      for (final int id in idsByKey[s.key] ?? const <int>[]) {
        final VideoCollectionPlaybackSettingsRow? local =
            await getVideoCollectionPlaybackSettings(id);
        VideoCollectionPlaybackSettingsCompanion patch =
            const VideoCollectionPlaybackSettingsCompanion();
        bool any = false;
        for (final StateSyncEntry e in s.value) {
          final (bool ok, double? value) = _parseSyncDouble(e.value);
          if (!ok) continue;
          final bool isVolume = e.field == 'volume';
          final int? at = stateSyncLandingStamp(
            localValue: isVolume ? local?.volume : local?.speed,
            localAt: (isVolume ? local?.volumeAt : local?.speedAt) ?? 0,
            remote: e,
            nowMs: nowMs,
          );
          if (at == null) continue;
          patch = isVolume
              ? patch.copyWith(
                  volume: Value<double?>(value),
                  volumeAt: Value<int>(at),
                )
              : patch.copyWith(
                  speed: Value<double?>(value),
                  speedAt: Value<int>(at),
                );
          adopted.add(e.key);
          any = true;
        }
        if (any) await patchVideoCollectionPlaybackSettings(id, patch);
      }
    }
  }

  /// `media_play_coverage`：整行一个值，戳 = `updated_at`。
  Future<void> _applyCoverageSync(
    Map<String, List<StateSyncEntry>> byRow,
    Set<String> adopted,
    int nowMs,
  ) async {
    for (final MapEntry<String, List<StateSyncEntry>> c in byRow.entries) {
      final Object? key = _tryJsonDecode(c.key);
      if (key is! List || key.length != 2) continue;
      final Object? mediaType = key[0];
      final Object? mediaUid = key[1];
      if (mediaType is! String || mediaUid is! String) continue;
      for (final StateSyncEntry e in c.value) {
        final Object? value = e.value;
        if (value is! String) continue;
        final MediaPlayCoverageRow? local =
            await (select(mediaPlayCoverage)..where(
                  (t) =>
                      t.mediaType.equals(mediaType) &
                      t.mediaUid.equals(mediaUid),
                ))
                .getSingleOrNull();
        final int? at = stateSyncLandingStamp(
          localValue: local?.coverageJson,
          localAt: local?.updatedAt ?? 0,
          remote: e,
          nowMs: nowMs,
        );
        if (at == null) continue;
        await into(mediaPlayCoverage).insertOnConflictUpdate(
          MediaPlayCoverageCompanion.insert(
            mediaType: mediaType,
            mediaUid: mediaUid,
            coverageJson: value,
            updatedAt: at,
          ),
        );
        adopted.add(e.key);
      }
    }
  }

  /// `tts_resume_points`：整行一个值，戳 = `updated_at`。
  Future<void> _applyTtsResumeSync(
    Map<String, List<StateSyncEntry>> byRow,
    Set<String> adopted,
    int nowMs,
  ) async {
    for (final MapEntry<String, List<StateSyncEntry>> t in byRow.entries) {
      for (final StateSyncEntry e in t.value) {
        final Object? m = e.value;
        if (m is! Map) continue;
        final Object? section = m['s'];
        final Object? matchStart = m['m'];
        final Object? offsetMs = m['o'];
        final Object? audioKey = m['k'];
        if (section is! int ||
            matchStart is! int ||
            offsetMs is! int ||
            audioKey is! String) {
          continue;
        }
        final TtsResumePointRow? local = await getTtsResumePoint(t.key);
        final int? at = stateSyncLandingStamp(
          localValue: local == null ? null : _ttsPointValue(local),
          localAt: local?.updatedAt ?? 0,
          // 按本机的键序重编，值相同 ⇔ 规范编码相同。
          remote: StateSyncEntry(
            table: e.table,
            row: e.row,
            field: e.field,
            value: <String, Object?>{
              's': section,
              'm': matchStart,
              'o': offsetMs,
              'k': audioKey,
            },
            at: e.at,
          ),
          nowMs: nowMs,
        );
        if (at == null) continue;
        await into(ttsResumePoints).insertOnConflictUpdate(
          TtsResumePointsCompanion.insert(
            bookKey: t.key,
            section: section,
            matchStart: matchStart,
            offsetMs: offsetMs,
            audioKey: audioKey,
            updatedAt: at,
          ),
        );
        adopted.add(e.key);
      }
    }
  }
}

/// TTS 断点的同步值（键序固定，规范编码稳定）。
Map<String, Object?> _ttsPointValue(TtsResumePointRow row) => <String, Object?>{
  's': row.section,
  'm': row.matchStart,
  'o': row.offsetMs,
  'k': row.audioKey,
};

Object? _tryJsonDecode(String text) {
  try {
    return jsonDecode(text);
  } on FormatException {
    return null;
  }
}

(bool, int?) _parseSyncInt(Object? v) {
  if (v == null) return (true, null);
  if (v is int) return (true, v);
  if (v is double && v == v.truncateToDouble()) return (true, v.toInt());
  return (false, null);
}

(bool, double?) _parseSyncDouble(Object? v) {
  if (v == null) return (true, null);
  if (v is num) return (true, v.toDouble());
  return (false, null);
}

bool _alwaysExportable(VideoPlaybackSettingsRow row) => true;

(bool, String?) _parseSyncString(Object? v) {
  if (v == null) return (true, null);
  if (v is String) return (true, v.isEmpty ? null : v);
  return (false, null);
}

(bool, Object?) _parseSyncOrientation(Object? v) =>
    v == null || v == 'landscape' || v == 'portrait'
    ? (true, v)
    : (false, null);

(bool, Object?) _parseSyncDanmakuEpisode(Object? v) {
  final (bool ok, int? id) = _parseSyncInt(v);
  return ok && (id == null || id > 0) ? (true, id) : (false, null);
}

/// `video_playback_settings` 的一个同步字段：读本机值 / 戳、校验对端值、写进 patch。
final class _VideoPlaybackSyncField {
  const _VideoPlaybackSyncField(
    this.value,
    this.at,
    this.parse,
    this.put, {
    this.exportable = _alwaysExportable,
  });

  /// 本机值的 wire 形态。
  final Object? Function(VideoPlaybackSettingsRow row) value;
  final int Function(VideoPlaybackSettingsRow row) at;

  /// 这一行的本字段能不能发：本机解析不了的路径值没有 wire 形态，不发（发 null 会把对端的
  /// 值清掉）。
  final bool Function(VideoPlaybackSettingsRow row) exportable;

  /// (ok, 值)：ok=false = 对端值形状不对，跳过。
  final (bool, Object?) Function(Object? raw) parse;

  final VideoPlaybackSettingsCompanion Function(
    VideoPlaybackSettingsCompanion patch,
    Object? value,
    int at,
  )
  put;
}

/// [kStateSyncFields] 里 `video_playback_settings` 各字段的读写（守卫核对两边同一组字段）。
final Map<String, _VideoPlaybackSyncField>
_kVideoPlaybackSyncFields = <String, _VideoPlaybackSyncField>{
  'delay': _VideoPlaybackSyncField(
    (VideoPlaybackSettingsRow r) => r.delayMs,
    (VideoPlaybackSettingsRow r) => r.delayAt,
    _parseSyncInt,
    (VideoPlaybackSettingsCompanion p, Object? v, int at) =>
        p.copyWith(delayMs: Value<int?>(v as int?), delayAt: Value<int>(at)),
  ),
  'audio_track': _VideoPlaybackSyncField(
    (VideoPlaybackSettingsRow r) => r.audioTrackId,
    (VideoPlaybackSettingsRow r) => r.audioTrackAt,
    _parseSyncString,
    (VideoPlaybackSettingsCompanion p, Object? v, int at) => p.copyWith(
      audioTrackId: Value<String?>(v as String?),
      audioTrackAt: Value<int>(at),
    ),
  ),
  // wire 值是本机文本形态（`off:` / `embedded:<n>` / 本机路径，[localSubtitleSourceText]）；
  // 收到的经写入边界换成库内模型。
  'secondary_subtitle': _VideoPlaybackSyncField(
    (VideoPlaybackSettingsRow r) => switch (r.secondarySubtitle) {
      final StoredSubtitleSource s => localSubtitleSourceText(s),
      null => null,
    },
    (VideoPlaybackSettingsRow r) => r.secondarySubtitleAt,
    _parseSyncString,
    (VideoPlaybackSettingsCompanion p, Object? v, int at) => p.copyWith(
      secondarySubtitle: Value<StoredSubtitleSource?>(
        v == null ? null : storedSubtitleSourceOf(v as String),
      ),
      secondarySubtitleAt: Value<int>(at),
    ),
    // 有来源但本机给不出文本（字幕文件读不出 / 本机解析不了）不发：发出去是「null + 戳」，
    // 对端当成显式清除。null 只表示「无偏好」（坏值读成带不可读元素的来源，不读成 null）。
    exportable: (VideoPlaybackSettingsRow r) => switch (r.secondarySubtitle) {
      final StoredSubtitleSource s => localSubtitleSourceText(s) != null,
      null => true,
    },
  ),
  'secondary_delay': _VideoPlaybackSyncField(
    (VideoPlaybackSettingsRow r) => r.secondaryDelayMs,
    (VideoPlaybackSettingsRow r) => r.secondaryDelayAt,
    _parseSyncInt,
    (VideoPlaybackSettingsCompanion p, Object? v, int at) => p.copyWith(
      secondaryDelayMs: Value<int?>(v as int?),
      secondaryDelayAt: Value<int>(at),
    ),
  ),
  'volume': _VideoPlaybackSyncField(
    (VideoPlaybackSettingsRow r) => r.volume,
    (VideoPlaybackSettingsRow r) => r.volumeAt,
    _parseSyncDouble,
    (VideoPlaybackSettingsCompanion p, Object? v, int at) => p.copyWith(
      volume: Value<double?>(v as double?),
      volumeAt: Value<int>(at),
    ),
  ),
  'speed': _VideoPlaybackSyncField(
    (VideoPlaybackSettingsRow r) => r.speed,
    (VideoPlaybackSettingsRow r) => r.speedAt,
    _parseSyncDouble,
    (VideoPlaybackSettingsCompanion p, Object? v, int at) => p.copyWith(
      speed: Value<double?>(v as double?),
      speedAt: Value<int>(at),
    ),
  ),
  'orientation': _VideoPlaybackSyncField(
    (VideoPlaybackSettingsRow r) => r.orientation,
    (VideoPlaybackSettingsRow r) => r.orientationAt,
    _parseSyncOrientation,
    (VideoPlaybackSettingsCompanion p, Object? v, int at) => p.copyWith(
      orientation: Value<String?>(v as String?),
      orientationAt: Value<int>(at),
    ),
  ),
  'danmaku_episode': _VideoPlaybackSyncField(
    (VideoPlaybackSettingsRow r) => r.danmakuEpisodeId,
    (VideoPlaybackSettingsRow r) => r.danmakuEpisodeAt,
    _parseSyncDanmakuEpisode,
    (VideoPlaybackSettingsCompanion p, Object? v, int at) => p.copyWith(
      danmakuEpisodeId: Value<int?>(v as int?),
      danmakuEpisodeAt: Value<int>(at),
    ),
  ),
};

/// 守卫用：`video_playback_settings` 读写实现覆盖的字段（必须等于 [kStateSyncFields]
/// 里登记的那组）。
@visibleForTesting
Set<String> get videoPlaybackSyncFieldsForTest =>
    _kVideoPlaybackSyncFields.keys.toSet();
