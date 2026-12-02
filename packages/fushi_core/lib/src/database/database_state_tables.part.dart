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
      )..where((t) => t.videoUid.isIn(chunk))).get()) {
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

  /// 删这些视频的逐条播放设置（视频从库里删掉时）。
  Future<void> deleteVideoPlaybackSettings(Iterable<String> videoUids) async {
    final List<String> uids = videoUids.toSet().toList(growable: false);
    for (int i = 0; i < uids.length; i += _kStateTablesChunk) {
      final List<String> chunk = uids.sublist(
        i,
        i + _kStateTablesChunk > uids.length
            ? uids.length
            : i + _kStateTablesChunk,
      );
      await (delete(
        videoPlaybackSettings,
      )..where((t) => t.videoUid.isIn(chunk))).go();
    }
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
}
