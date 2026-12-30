part of '../backup_service.dart';

/// 覆盖前快照可达性判定（`BackupRestoreService._overwriteSnapshotReachability`）的
/// 结果：与输入的书目录 / 视频路径按下标对齐。
typedef _OverwriteSnapshotReachability = ({
  List<bool> bookFiles,
  List<bool> videos,
});

/// Row counts peeked from a backup's DB blob for the import "what's inside"
/// manifest when the meta predates the corresponding count field.
typedef _ContentRowCounts = ({
  int videos,
  int audiobooks,
  int games,
  int progress,
  int statistics,
  int srsNotes,
  int music,
});

/// 备份的恢复 / 合并 / 预览 / 崩溃恢复 / 读包摘要（B1 从 [BackupService] 分家）。
///
/// 全部 static：恢复侧不需要导出侧的实例状态（库目录等都是参数）。共用的常量与
/// 纯 helper 在主文件顶层；包内库与本机之间的路径换算在 blob_paths.part.dart。
/// 从恢复前快照回灌一张表、并按语义身份改指其外键的写法（[schema] 是 ATTACH 名）。
typedef _SnapshotRebinder =
    Future<void> Function(FushiDatabase db, String schema);

class BackupRestoreService {
  BackupRestoreService._();

  /// Item counts per file-tree category present in a backup's [archiveFileNames]
  /// (posix or windows separators). Pure over the name list + [meta] so it is
  /// trivially unit-testable and never opens the archive body / DB (TODO-1358).
  ///
  /// Counting unit per category: dictionaries / books / audiobooks = distinct
  /// first path segment under the prefix (one directory each); fonts = font
  /// files; videos = packed video files ([BackupMeta.packedVideoFileCount], else leaf
  /// files); localAudio = `local_audio_<n>.db` files (the `-wal`/`-shm` siblings
  /// are not separate databases).
  ///
  /// The DB-blob categories (videos / audiobooks / games / progress /
  /// statistics) are decided by ROW counts: [meta] first, else the `db*Count`
  /// peek. [peekFailed] = the caller needed the peek and it did not run — then
  /// every such category whose count is still unknown is marked PRESENT
  /// (offered as a ticked toggle) with no count. Fail-safe by construction:
  /// an absent DB-blob category is not offered → not in the chosen set →
  /// `!wants(c)` → the overwrite path STRIPS it (`_retainGames` & co.), so
  /// "unknown" collapsing to "absent" would turn a failed temp-file extraction
  /// into deleting the device's own games / progress / statistics.
  static BackupContentSummary summarizeBackupEntries(
    Iterable<String> archiveFileNames,
    BackupMeta? meta, {
    int? dbVideoBookCount,
    int? dbAudiobookCount,
    int? dbGameCount,
    int? dbProgressCount,
    int? dbStatisticsCount,
    int? dbSrsNoteCount,
    int? dbMusicCount,
    bool peekFailed = false,
  }) {
    final Set<String> dictDirs = <String>{};
    final Set<String> bookDirs = <String>{};
    final Set<String> audioDirs = <String>{};
    int fontFiles = 0;
    int videoFiles = 0;
    int localAudioDbs = 0;
    int gameCoverFiles = 0;
    int srsMediaFiles = 0;
    for (final String raw in archiveFileNames) {
      final String name = raw.replaceAll(r'\', '/');
      final String? dictSeg = _firstSegmentUnder(
        name,
        _dictionaryResourcesPrefix,
      );
      if (dictSeg != null) {
        dictDirs.add(dictSeg);
        continue;
      }
      final String? bookSeg =
          _firstSegmentUnder(name, _booksPrefix) ??
          _firstSegmentUnder(name, _legacyBooksPrefix);
      if (bookSeg != null) {
        bookDirs.add(bookSeg);
        continue;
      }
      final String? audioSeg = _firstSegmentUnder(name, _audiobooksPrefix);
      if (audioSeg != null) {
        audioDirs.add(audioSeg);
        continue;
      }
      if (slashPathUnder(_fontsPrefix, name) case final String rest) {
        if (rest.isNotEmpty) fontFiles++;
        continue;
      }
      if (slashPathUnder(_videosPrefix, name) case final String rest) {
        if (rest.isNotEmpty) videoFiles++;
        continue;
      }
      if (slashPathUnder(_localAudioPrefix, name) case final String base) {
        if (kLocalAudioCopyDbName.hasMatch(base)) localAudioDbs++;
        continue;
      }
      if (slashPathUnder(_gameCoversPrefix, name) case final String rest) {
        if (rest.isNotEmpty) gameCoverFiles++;
        continue;
      }
      if (slashPathUnder(_srsMediaPrefix, name) case final String rest) {
        if (rest.isNotEmpty) srsMediaFiles++;
      }
    }
    // Video presence is decided by DB rows, NOT packed files: videos live in the
    // overwrite DB blob and restore wholesale, so a files-only count would hide a
    // streaming-video (no file) or old-backup video and import it uninvited
    // (BUG-779). Priority: meta.videoBookCount (authoritative row count, new
    // backups) → dbVideoBookCount (a DB-blob peek for old backups lacking the
    // field) → packed-file fallback (legacy).
    final int videoCount =
        meta?.currentRuleRowCount(BackupCategory.videos) ??
        dbVideoBookCount ??
        (meta != null && meta.packedVideoFileCount > 0
            ? meta.packedVideoFileCount
            : videoFiles);
    // Audiobooks decided by DB rows too (BUG-781), same priority chain: the
    // audiobooks table rides the overwrite blob, so a files-only count would hide
    // a row-only / old backup and import ghost audiobooks un-skippably.
    final int audiobookCount =
        meta?.currentRuleRowCount(BackupCategory.audiobooks) ??
        dbAudiobookCount ??
        audioDirs.length;
    // Games decided by DB rows too: the `galgames` table rides the overwrite
    // blob whether or not any cover file was packed. Same priority chain.
    final int gameCount =
        meta?.currentRuleRowCount(BackupCategory.games) ??
        dbGameCount ??
        gameCoverFiles;
    // Progress / statistics are DB-ONLY categories (no archive tree at all),
    // so without a row count the dialog could never show their toggles and
    // they imported uninvited & un-skippable. meta first (new backups), else
    // the DB-blob peek; a legacy backup with neither stays absent. meta 只在按本版
    // 类别口径数出时才算数（[BackupMeta.currentRuleRowCount]）：v182 包的 progressCount
    // 不含随「书」走的章状态，信它会把章状态当成「没有进度」剥掉。
    final int progressCount =
        meta?.currentRuleRowCount(BackupCategory.progress) ??
        dbProgressCount ??
        0;
    // The peek counts every table the rules file under statistics (current
    // rules); an old meta's `statsCount` was counted under its exporter's rules
    // (v183 added `media_play_coverage`), so prefer the peek when it ran and
    // fall back to a current-rule meta count (new backups, no peek needed).
    final int statisticsCount =
        dbStatisticsCount ??
        meta?.currentRuleRowCount(BackupCategory.statistics) ??
        0;
    // 复习 = 用户笔记数（meta 优先，老备份窥探 DB）+ 随包媒体文件数——与导出预览
    // 同一口径。
    final int srsCount =
        (meta?.currentRuleRowCount(BackupCategory.srs) ?? dbSrsNoteCount ?? 0) +
        srsMediaFiles;
    final int musicCount =
        meta?.currentRuleRowCount(BackupCategory.music) ?? dbMusicCount ?? 0;
    final Map<BackupCategory, int> counts = <BackupCategory, int>{
      if (dictDirs.isNotEmpty) BackupCategory.dictionary: dictDirs.length,
      if (bookDirs.isNotEmpty) BackupCategory.books: bookDirs.length,
      if (audiobookCount > 0) BackupCategory.audiobooks: audiobookCount,
      if (fontFiles > 0) BackupCategory.fonts: fontFiles,
      if (videoCount > 0) BackupCategory.videos: videoCount,
      if (localAudioDbs > 0) BackupCategory.localAudio: localAudioDbs,
      if (gameCount > 0) BackupCategory.games: gameCount,
      if (progressCount > 0) BackupCategory.progress: progressCount,
      if (statisticsCount > 0) BackupCategory.statistics: statisticsCount,
      if (srsCount > 0) BackupCategory.srs: srsCount,
      if (musicCount > 0) BackupCategory.music: musicCount,
    };
    // Peek needed but absent → the row counts meta lacks (or counted under an
    // older exporter's category rules, [BackupMeta.currentRuleRowCount]) are
    // UNKNOWN, and unknown must read as present (see doc): these tables ride
    // the overwrite DB blob wholesale, so "unknown" collapsing to "absent"
    // would strip the backup's rows.
    final Set<BackupCategory> unknownPresent = <BackupCategory>{
      if (peekFailed)
        for (final BackupCategory c in BackupMeta.rowCountedCategories)
          if (meta?.currentRuleRowCount(c) == null) c,
    };
    return BackupContentSummary(
      counts: counts,
      present: <BackupCategory>{...counts.keys, ...unknownPresent},
    );
  }

  /// First path segment directly under `<prefix>/` in [posixName], or null when
  /// [posixName] is not under [prefix].
  static String? _firstSegmentUnder(String posixName, String prefix) {
    final String? rest = slashPathUnder(prefix, posixName);
    if (rest == null || rest.isEmpty) return null;
    return rest.split('/').first;
  }

  /// Reads a backup ZIP's central directory (never its file bodies) and returns
  /// the "what's inside" manifest for the import dialog (TODO-1358). Streams like
  /// [validateBackup]; returns an empty summary on any read error.
  ///
  /// 窥探时把包内库迁到当前 schema 用的开库上下文与覆盖 / 合并导入同一个入口
  /// （`_backupBlobContext(meta.sourceRoots)`）。
  static Future<BackupContentSummary> summarizeBackupFile(
    String zipPath,
  ) async {
    InputFileStream? input;
    try {
      input = InputFileStream(zipPath);
      final Archive archive = ZipDecoder().decodeBuffer(input);
      final BackupMeta? meta = _readBackupMeta(archive);
      final List<String> names = archive.files
          .where((ArchiveFile f) => f.isFile)
          .map((ArchiveFile f) => f.name)
          .toList();
      // Old backups (no video/audiobook row count in meta) that packed NO video
      // or audiobook FILES would otherwise hide those categories even though the
      // DB blob carries their rows → they import uninvited & un-skippable
      // (BUG-779 video / BUG-781 audiobooks). Peek the DB blob for the row counts
      // so the dialog can still offer the toggles. New backups carry the counts
      // in meta, so the (one-time) peek is skipped for them.
      _ContentRowCounts? peek;
      final ArchiveFile? dbEntry = _findDbEntry(archive);
      // 清单行数缺失、或按旧版类别口径数的（[BackupMeta.currentRuleRowCount]）同样要窥探。
      final bool needPeek =
          (meta == null ||
              BackupMeta.rowCountedCategories.any(
                (BackupCategory c) => meta.currentRuleRowCount(c) == null,
              )) &&
          dbEntry != null;
      if (needPeek) {
        peek = await _peekContentRowCounts(
          zipPath,
          dbEntry.name,
          hostContext: _backupBlobContext(
            meta?.sourceRoots ?? StorageRootTable.none,
          ),
        );
      }
      return summarizeBackupEntries(
        names,
        meta,
        dbVideoBookCount: peek?.videos,
        dbAudiobookCount: peek?.audiobooks,
        dbGameCount: peek?.games,
        dbProgressCount: peek?.progress,
        dbStatisticsCount: peek?.statistics,
        dbSrsNoteCount: peek?.srsNotes,
        dbMusicCount: peek?.music,
        // A failed peek must never read as "the backup has none" — that
        // would hide the toggles and the overwrite import would strip the
        // device's own rows (see summarizeBackupEntries doc).
        peekFailed: needPeek && peek == null,
      );
    } on NativeLibraryUnavailableError {
      // 解包跑在 [runIsolateJobWithRoots] 里，原生 zlib 加载失败以原 Error 带回，属于硬依赖缺失，原样上抛，
      // 不洗成「空清单」（BUG-5813 复审）。其余兜底待收窄成 `on Exception`（BUG-5816）。
      rethrow;
    } catch (e, st) {
      debugPrint(
        'BackupRestoreService.summarizeBackupFile failed for $zipPath: $e\n$st',
      );
      return const BackupContentSummary();
    } finally {
      await input?.close();
    }
  }

  /// Streams the backup's main-DB blob (entry [dbEntryName]; the small metadata
  /// DB — media lives in separate zip entries) to a temp file and returns the
  /// current row counts of every row-counted category
  /// ([BackupMeta.rowCountedCategories]: videos, audiobooks, games, progress,
  /// statistics, music, SRS notes), or null on any failure. Used by
  /// [summarizeBackupFile] to offer the import toggles for backups whose
  /// manifest counts are missing or were counted under an older category rule
  /// ([BackupMeta.currentRuleRowCount]; BUG-779 / BUG-781). Reuses the
  /// isolate-backed [_extractEntriesStreaming] so a large metadata DB never
  /// materializes on the UI isolate.
  ///
  /// 数之前先用 [hostContext]（与覆盖 / 合并导入打开包内库同一个入口）把临时副本迁到当前
  /// schema：计数用的是本版规则表的表名（[backupTablesFollowing]），覆盖导入剥离的也是迁移
  /// 之后的库，窥探必须看到同一形状。旧库不迁就数不到 v183 才搬进表里的数据（v182 的
  /// `audiobook_pos_*` / `tts_resume_*` 偏好键 → `audiobook_progress` / `tts_resume_points`，
  /// `*_coverage_*` → `media_play_coverage`），会把只有这些数据的包判成「没有进度 / 统计」。
  /// 迁移失败（包内库损坏、来源契约违背等）返回 null，调用方按未知处理。
  static Future<_ContentRowCounts?> _peekContentRowCounts(
    String zipPath,
    String dbEntryName, {
    required DatabaseHostContext hostContext,
  }) async {
    final Directory tmp = await createScratchTemp('fushi_content_peek_');
    final String dbTmp = p.join(tmp.path, _dbName);
    try {
      await _extractEntriesStreaming(
        zipPath: zipPath,
        entries: <MapEntry<String, String>>[
          MapEntry<String, String>(dbEntryName, dbTmp),
        ],
      );
      // 迁到当前 schema（已是当前版本时开库即关，无改写）。
      final FushiDatabase migrate = FushiDatabase.openFile(
        dbTmp,
        access: _backupAccess,
        hostContext: hostContext,
      );
      try {
        await migrate.customStatement('PRAGMA user_version');
      } finally {
        await migrate.close();
      }
      final sqlite.Database db = sqlite.sqlite3.open(
        dbTmp,
        mode: sqlite.OpenMode.readOnly,
      );
      try {
        return (
          videos: _countTableIfPresent(db, 'video_books'),
          audiobooks: _countTableIfPresent(db, 'audiobooks'),
          games: _countTableIfPresent(db, 'galgames'),
          // 与导出侧剥离 / 本机计数同一份表清单（规则表派生）。
          progress:
              <String>[
                for (final String t in backupTablesFollowing(
                  BackupCategory.progress,
                ))
                  t,
              ].fold<int>(
                0,
                (int sum, String t) => sum + _countTableIfPresent(db, t),
              ),
          // 与进度同理从规则表派生：窥探数的必须是覆盖导入不勾时会剥掉的那组表，
          // 只数其中几张会把只带其余表（如 galgame_sessions）的旧包判成「没有统计」。
          statistics:
              <String>[
                for (final String t in backupTablesFollowing(
                  BackupCategory.statistics,
                ))
                  t,
              ].fold<int>(
                0,
                (int sum, String t) => sum + _countTableIfPresent(db, t),
              ),
          music: <String>[for (final String t in musicUserTables) t].fold<int>(
            0,
            (int sum, String t) => sum + _countTableIfPresent(db, t),
          ),
          // 老形态备份的 SRS 在主库里；新形态的 meta 必带 srsNoteCount，不走这里。
          srsNotes: srsUserNoteCountInLegacyBlob(db),
        );
      } finally {
        db.dispose();
      }
    } on NativeLibraryUnavailableError {
      // 原生 zlib（[_extractEntriesStreaming] 的 isolate 解包）加载失败原样上抛，不当成「peek 失败」
      // （BUG-5813 复审）。其余兜底待收窄成 `on Exception`（BUG-5816）。
      rethrow;
    } catch (e, st) {
      debugPrint('BackupRestoreService._peekContentRowCounts failed: $e\n$st');
      return null;
    } finally {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {
        // Best-effort temp cleanup; a leftover temp dir is harmless.
      }
    }
  }

  /// 从 [dbDirectory] 的库里删掉「音乐」类别的用户数据表（子表在前）。
  static Future<void> _stripMusicUserData(String dbDirectory) async {
    final FushiDatabase db = FushiDatabase.open(
      dbDirectory,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      await db.transaction(() async {
        for (final String table in musicUserTables) {
          await db.customStatement('DELETE FROM $table');
        }
      });
    } finally {
      await db.close();
    }
  }

  /// `SELECT COUNT(*)` of [table] on an open read-only sqlite [db], or 0 when the
  /// table is absent (older-schema backup blob). [where] 可选的行过滤条件。
  static int _countTableIfPresent(
    sqlite.Database db,
    String table, {
    String? where,
  }) {
    final sqlite.ResultSet has = db.select(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      <Object?>[table],
    );
    if (has.isEmpty) return 0;
    final String filter = where == null ? '' : ' WHERE $where';
    return db.select('SELECT COUNT(*) AS c FROM $table$filter').first['c']
        as int;
  }

  /// 恢复进来的库：清洗播放流快照里带账号凭据的服务器地址（BUG-5290，
  /// [FushiDatabase.scrubMusicPlayEventCredentials]，幂等）。
  /// 低层调用方换进来的不是 SQLite 库（测试夹具）时没有可清洗的行，跳过。
  static Future<void> _scrubRestoredMusicCredentials(String dbDirectory) async {
    final String dbPath = AppStorageArea.mainDatabase.pathUnder(dbDirectory);
    if (!File(dbPath).existsSync() || !await _hasSqliteHeader(dbPath)) return;
    final FushiDatabase db = FushiDatabase.open(
      dbDirectory,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      await db.scrubMusicPlayEventCredentials();
    } finally {
      await db.close();
    }
  }

  /// Restores [_deviceLocalTables] from [localLayerPath] (this device's pre-import
  /// snapshot) into the freshly-overwritten DB in [dbDirectory] (BUG-816). The
  /// backup carries these tables EMPTY by design (`_stripCredentials`), so
  /// without this the overwrite would wipe this device's LAN pairings and sync
  /// baselines. Runs inline during import while both DBs are at the current
  /// schema (bak is a copy of the live DB), so `SELECT *` columns align. No-op
  /// (logged) if bak is gone.
  static Future<bool> _reapplyDeviceLocalTablesFromBak(
    String dbDirectory,
    String localLayerPath,
  ) async {
    if (!File(localLayerPath).existsSync()) {
      debugPrint(
        'BackupRestoreService._reapplyDeviceLocalTablesFromBak: '
        'restore-local copy missing — local pairing/baselines could not be '
        'preserved on import.',
      );
      return false;
    }
    late final bool hasSqliteHeader;
    try {
      hasSqliteHeader = await _hasSqliteHeader(localLayerPath);
    } on Exception catch (e, st) {
      debugPrint(
        'BackupRestoreService._reapplyDeviceLocalTablesFromBak: '
        'restore-local copy could not be inspected: $e\n$st',
      );
      return false;
    }
    if (!hasSqliteHeader) {
      // A few low-level restore callers intentionally swap opaque fixture
      // bytes rather than a Fushi database. Such a snapshot cannot contain
      // device-local rows, so there is nothing to retry or retain.
      debugPrint(
        'BackupRestoreService._reapplyDeviceLocalTablesFromBak: '
        'restore-local copy is not a SQLite database; no local tables to '
        'preserve.',
      );
      return true;
    }
    FushiDatabase? db;
    try {
      db = FushiDatabase.open(
        dbDirectory,
        access: _backupAccess,
        hostContext: AppDatabaseHostContexts.live,
      );
      final String safeBak = localLayerPath
          .replaceAll(r'\', '/')
          .replaceAll("'", "''");
      await db.customStatement("ATTACH DATABASE '$safeBak' AS devbak");
      await db.transaction(() async {
        for (final String t in _deviceLocalTables) {
          await db!.customStatement('DELETE FROM $t');
        }
        for (final String t in _deviceLocalTablesParentFirst) {
          await _reapplyTableFromSnapshot(db!, schema: 'devbak', table: t);
        }
        // 老形态备份（SRS 表随主库覆盖进来）的 SRS 本机状态 / 缓存：既不沿用备份里的
        // （导出时已清空，这里兜底更老 / 外来的备份），也不从 bak 回灌——搬进 srs.db 后
        // SRS 引擎须按「无本机状态」换新化身并重建缓存。新形态主库里没有这些表，空操作。
        await clearLegacySrsDeviceLocalTables(db!);
        // 曲目 uid 别名随本机回灌回来（v145）：备份里的歌单 / 播放记录 / 收藏句可能
        // 还挂着本机已并掉的重复曲目 uid，改指胜者。
        await db!.applyMusicTrackUidAliases();
        // 服务器曲目的离线副本（v175）是本机的事实，备份换掉了 `music_remote_tracks`：
        // 副本对应的行从恢复前的本机库原样搬回（备份里没有的），再把不在库的放回曲库——
        // 恢复从不让本机下好的文件变成孤儿（启动时 [MusicServerDownloadIndex] 也会再对一次）。
        await db!.copyMusicRemoteTracksOfDownloadsFrom('devbak');
        await db!.reconcileMusicServerDownloadsIntoLibrary(
          at: DateTime.now().millisecondsSinceEpoch,
        );
      });
      await db.customStatement('DETACH DATABASE devbak');
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
      return true;
    } on Exception catch (e, st) {
      // Best-effort preservation: a corrupt/unreadable imported DB must not
      // abort the whole restore (the primary overwrite already landed).
      debugPrint(
        'BackupRestoreService._reapplyDeviceLocalTablesFromBak failed: '
        '$e\n$st',
      );
      return false;
    } finally {
      try {
        await db?.close();
      } catch (_) {
        /* db may have failed to open */
      }
    }
  }

  static Future<bool> _hasSqliteHeader(String path) async {
    const List<int> expected = <int>[
      0x53,
      0x51,
      0x4c,
      0x69,
      0x74,
      0x65,
      0x20,
      0x66,
      0x6f,
      0x72,
      0x6d,
      0x61,
      0x74,
      0x20,
      0x33,
      0x00,
    ];
    final RandomAccessFile file = await File(path).open();
    try {
      if (await file.length() < expected.length) return false;
      final List<int> actual = await file.read(expected.length);
      for (int index = 0; index < expected.length; index++) {
        if (actual[index] != expected[index]) return false;
      }
      return true;
    } finally {
      await file.close();
    }
  }

  /// 从本机快照整表回灌 [table]——所有「覆盖导入后从恢复前快照回灌」路径（设备本地表、
  /// 保留本机设置 / 配置档案 / 词典 / 收藏句）的唯一入口。[schema] 是 ATTACH 进来的
  /// 恢复前快照。
  ///
  /// 表里有整数外键指向**随包恢复**的表（自增 id 已换成备份包里的）时，原样拷回要么撞
  /// 外键（整个回灌事务回滚）、要么挂到别的行上，所以这类表必须在 [_snapshotRebinders]
  /// 登记按语义身份改指的回灌法；守卫 `backup_table_rules_guard_test.dart` 用
  /// `PRAGMA foreign_key_list` 核对「有出界外键」与「登记了改指」两边一致。
  static Future<void> _reapplyTableFromSnapshot(
    FushiDatabase db, {
    required String schema,
    required String table,
  }) async {
    final _SnapshotRebinder? rebind = _snapshotRebinders[table];
    if (rebind != null) {
      await rebind(db, schema);
      return;
    }
    await _copyTableByColumnNames(db, schema: schema, table: table);
  }

  /// 回灌时要按语义身份改指外键的表（见 [_reapplyTableFromSnapshot]）。
  static final Map<String, _SnapshotRebinder> _snapshotRebinders =
      <String, _SnapshotRebinder>{
        'video_download_jobs': _insertVideoDownloadJobsFromSnapshot,
        'video_download_subscriptions':
            _insertVideoDownloadSubscriptionsFromSnapshot,
        'video_collection_playback_settings':
            _insertVideoCollectionPlaybackSettingsFromSnapshot,
      };

  /// 快照里 `[ref]` 这个来源 id 在当前库里的对应来源（同媒体类型、传输与根路径）。
  /// 数字 id 是各设备自己的自增值，撞号不代表同一个来源，所以按语义身份找。
  static String _reboundSourceIdSql(String schema, String ref) =>
      'SELECT current_source.id FROM media_sources AS current_source '
      'JOIN $schema.media_sources AS old_source '
      'ON current_source.media_kind = old_source.media_kind '
      'AND current_source.transport = old_source.transport '
      'AND current_source.root_path = old_source.root_path '
      'WHERE old_source.id = $ref '
      'ORDER BY current_source.id LIMIT 1';

  /// 快照里 `[ref]` 这个合集 id 在当前库里的对应合集（同名同类型）。
  static String _reboundCollectionIdSql(String schema, String ref) =>
      'SELECT current_collection.id '
      'FROM media_collections AS current_collection '
      'JOIN $schema.media_collections AS old_collection '
      'ON current_collection.name = old_collection.name '
      'AND current_collection.collection_type = '
      'old_collection.collection_type '
      'WHERE old_collection.id = $ref '
      'ORDER BY current_collection.id LIMIT 1';

  /// Rebind a local job only when the imported DB still has the same semantic
  /// source/collection. Numeric ids are device-local autoincrements and may
  /// collide with an unrelated row from the backup device, so id existence by
  /// itself is not sufficient. A missing target is nulled and the job becomes
  /// actionable instead of aborting the whole FK-checked restore.
  static Future<void> _insertVideoDownloadJobsFromSnapshot(
    FushiDatabase db,
    String schema,
  ) async {
    final List<String> columns = await _tableColumns(db, 'video_download_jobs');
    final String sourceLookup = _reboundSourceIdSql(
      schema,
      'j.target_source_id',
    );
    final String collectionLookup = _reboundCollectionIdSql(
      schema,
      'j.collection_id',
    );
    final String sourceMissing =
        'j.target_source_id IS NOT NULL AND NOT EXISTS ($sourceLookup)';
    final String collectionMissing =
        'j.collection_id IS NOT NULL AND NOT EXISTS ($collectionLookup)';
    final String referenceMissing =
        '(($sourceMissing) OR ($collectionMissing))';
    const String attentionMessage =
        'needsAttention: restored target source or collection is unavailable '
        'on this device';
    final List<String> selectExpressions = columns
        .map((String column) {
          switch (column) {
            case 'target_source_id':
              return 'CASE WHEN j.target_source_id IS NULL THEN NULL '
                  'ELSE ($sourceLookup) END';
            case 'collection_id':
              return 'CASE WHEN j.collection_id IS NULL THEN NULL '
                  'ELSE ($collectionLookup) END';
            case 'lifecycle':
              return "CASE WHEN $referenceMissing THEN 'needsAttention' "
                  'ELSE j.lifecycle END';
            case 'claimed_by':
            case 'claim_expires_at':
              return 'NULL';
            case 'next_attempt_at':
              return 'CASE WHEN $referenceMissing THEN NULL '
                  'ELSE j.next_attempt_at END';
            case 'last_error':
              return 'CASE WHEN $referenceMissing THEN CASE '
                  'WHEN j.last_error IS NULL OR j.last_error = \'\' '
                  "THEN '$attentionMessage' "
                  "ELSE j.last_error || '; $attentionMessage' END "
                  'ELSE j.last_error END';
            default:
              return 'j.${_quoteIdentifier(column)}';
          }
        })
        .toList(growable: false);
    await db.customStatement(
      'INSERT INTO video_download_jobs '
      '(${columns.map(_quoteIdentifier).join(', ')}) '
      'SELECT ${selectExpressions.join(', ')} '
      'FROM $schema.video_download_jobs AS j',
    );
  }

  /// Subscriptions have no lifecycle field. Missing local targets are surfaced
  /// by disabling the schedule, clearing its lease, and persisting the same
  /// `needsAttention:` marker consumed by the task UI.
  static Future<void> _insertVideoDownloadSubscriptionsFromSnapshot(
    FushiDatabase db,
    String schema,
  ) async {
    final List<String> columns = await _tableColumns(
      db,
      'video_download_subscriptions',
    );
    final String sourceLookup = _reboundSourceIdSql(
      schema,
      's.target_source_id',
    );
    final String collectionLookup = _reboundCollectionIdSql(
      schema,
      's.collection_id',
    );
    final String sourceMissing =
        's.target_source_id IS NOT NULL AND NOT EXISTS ($sourceLookup)';
    final String collectionMissing =
        's.collection_id IS NOT NULL AND NOT EXISTS ($collectionLookup)';
    final String referenceMissing =
        '(($sourceMissing) OR ($collectionMissing))';
    const String attentionMessage =
        'needsAttention: restored target source or collection is unavailable '
        'on this device';
    final List<String> selectExpressions = columns
        .map((String column) {
          switch (column) {
            case 'target_source_id':
              return 'CASE WHEN s.target_source_id IS NULL THEN NULL '
                  'ELSE ($sourceLookup) END';
            case 'collection_id':
              return 'CASE WHEN s.collection_id IS NULL THEN NULL '
                  'ELSE ($collectionLookup) END';
            case 'enabled':
              return 'CASE WHEN $referenceMissing THEN 0 ELSE s.enabled END';
            case 'next_check_at':
              return 'CASE WHEN $referenceMissing THEN NULL '
                  'ELSE s.next_check_at END';
            case 'claimed_by':
            case 'claim_expires_at':
              return 'NULL';
            case 'last_error':
              return 'CASE WHEN $referenceMissing THEN CASE '
                  'WHEN s.last_error IS NULL OR s.last_error = \'\' '
                  "THEN '$attentionMessage' "
                  "ELSE s.last_error || '; $attentionMessage' END "
                  'ELSE s.last_error END';
            default:
              return 's.${_quoteIdentifier(column)}';
          }
        })
        .toList(growable: false);
    await db.customStatement(
      'INSERT INTO video_download_subscriptions '
      '(${columns.map(_quoteIdentifier).join(', ')}) '
      'SELECT ${selectExpressions.join(', ')} '
      'FROM $schema.video_download_subscriptions AS s',
    );
  }

  /// 逐系列播放设置（键是合集的本机自增 id）：按合集语义身份（同名同类型）改指到当前
  /// 库里的合集；当前库里没有对应合集的设置无处可挂，丢弃（合集本身不在恢复后的库里，
  /// 系列设置也就无从谈起）。几个旧合集改指到同一个合集时留最近改过的那份。
  static Future<void> _insertVideoCollectionPlaybackSettingsFromSnapshot(
    FushiDatabase db,
    String schema,
  ) async {
    const String table = 'video_collection_playback_settings';
    final List<String> columns = await _tableColumns(db, table);
    final String collectionLookup = _reboundCollectionIdSql(
      schema,
      's.collection_id',
    );
    final List<String> selectExpressions = columns
        .map(
          (String column) => column == 'collection_id'
              ? '($collectionLookup) AS collection_id'
              : 's.${_quoteIdentifier(column)}',
        )
        .toList(growable: false);
    final String list = columns.map(_quoteIdentifier).join(', ');
    await db.customStatement(
      'INSERT OR IGNORE INTO $table ($list) '
      'SELECT $list FROM (SELECT ${selectExpressions.join(', ')} '
      'FROM $schema.$table AS s) '
      'WHERE collection_id IS NOT NULL ORDER BY updated_at DESC',
    );
  }

  static Future<List<String>> _tableColumns(
    FushiDatabase db,
    String table,
  ) async {
    final List<QueryRow> rows = await db
        .customSelect('PRAGMA table_info($table)')
        .get();
    return rows
        .map((QueryRow row) => row.read<String>('name'))
        .toList(growable: false);
  }

  /// 把附加库 [schema] 里的 [table] 按**列名**复制进主库同名表（BUG：推荐包导入后
  /// 启动 `FormatException: Invalid radix-10 number`）。
  ///
  /// 过去一律 `INSERT INTO t SELECT * FROM schema.t`——按**位置**复制。两边 schema 版本
  /// 相同不代表物理列序相同：新装库由 onCreate 按 Dart 定义建表（profiles 是 id, name,
  /// uid, created_at, updated_at），旧库经 v117 `addColumn` 把 uid 补在表尾（id, name,
  /// created_at, updated_at, uid）。按位置复制就把 UUID 写进了 created_at，drift 读
  /// ProfileRow 时 `int.parse` 当场抛，库已写坏、每次启动都炸。
  ///
  /// 现在取两边列名交集（以主库列序为准），生成显式列清单。[where] 是不带 `WHERE` 的
  /// 谓词，列名按源表解析。只存在于一边的列：主库多出的取默认值，源库多出的丢弃。
  static Future<void> _copyTableByColumnNames(
    FushiDatabase db, {
    required String schema,
    required String table,
    String? where,
  }) async {
    final List<QueryRow> targetRows = await db
        .customSelect('PRAGMA main.table_info($table)')
        .get();
    final List<QueryRow> sourceRows = await db
        .customSelect('PRAGMA $schema.table_info($table)')
        .get();
    final Set<String> sourceColumns = <String>{
      for (final QueryRow row in sourceRows) row.read<String>('name'),
    };
    final List<String> columns = <String>[
      for (final QueryRow row in targetRows)
        if (sourceColumns.contains(row.read<String>('name')))
          _quoteIdentifier(row.read<String>('name')),
    ];
    if (columns.isEmpty) {
      throw StateError(
        'restore: no common columns between main.$table and $schema.$table',
      );
    }
    final String list = columns.join(', ');
    await db.customStatement(
      'INSERT INTO $table ($list) SELECT $list FROM $schema.$table'
      '${where == null ? '' : ' WHERE $where'}',
    );
  }

  static String _quoteIdentifier(String value) =>
      '"${value.replaceAll('"', '""')}"';

  /// 将未导入的内容登记在暂存主库中原子替换为本机版本。全新安装没有对应的本机行，
  /// 只移除未导入的登记。回灌出错时中止覆盖，不能把缺失登记的库换进来。
  static Future<void> _reapplyExcludedContentRegistry(
    String stagedDbPath,
    String? localLayerPath, {
    required bool reapplyFavorites,
    required bool reapplyFonts,
    required bool reapplyLocalAudio,
  }) async {
    final List<String> keys = <String>[
      if (reapplyFavorites) _favoriteSentencesPrefKey,
      if (reapplyFonts) ...<String>[
        _fontCatalogPrefKey,
        ..._legacyFontPrefKeys,
      ],
      if (reapplyLocalAudio) ...<String>[
        _localAudioDbsPrefKey,
        if (localLayerPath != null) _audioSourceConfigsPrefKey,
      ],
    ];
    if (keys.isEmpty) return;
    final FushiDatabase db = FushiDatabase.openFile(
      stagedDbPath,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      if (localLayerPath != null) {
        if (!File(localLayerPath).existsSync()) {
          throw StateError('Missing restore-local database');
        }
        await db.customStatement('ATTACH DATABASE ? AS crbak', <Object>[
          localLayerPath,
        ]);
      }
      final String inList = keys
          .map((String k) => "'${k.replaceAll("'", "''")}'")
          .join(', ');
      await db.transaction(() async {
        await db.customStatement(
          'DELETE FROM preferences WHERE key IN ($inList)',
        );
        if (localLayerPath == null) {
          // 全新设备没有本机音源可回灌，去掉本地登记时保留包内远程音源。
          if (reapplyLocalAudio) {
            await BackupService._filterLocalAudioFromAudioSourceConfigs(db);
          }
          return;
        }
        await _copyTableByColumnNames(
          db,
          schema: 'crbak',
          table: 'preferences',
          where: 'key IN ($inList)',
        );
        // v166 起收藏句与收藏词都是表、同归 `books`（BUG-2421）：整表换回本机的。
        // 收藏词此前归「统计」：那时不勾书籍、勾着统计导出的包，排除了书却带着收藏词，
        // 版本号上也认不出来（归类改动不升 schema）。所以看包里实际有没有：带了就是用户
        // 要恢复的内容，不能换掉。
        if (reapplyFavorites) {
          for (final String table in const <String>[
            _favoriteSentencesTable,
            _favoriteWordsTable,
          ]) {
            final bool exists = await db
                .customSelect(
                  'SELECT 1 FROM crbak.sqlite_master '
                  "WHERE type = 'table' AND name = ?",
                  variables: <Variable<Object>>[Variable.withString(table)],
                )
                .get()
                .then((List<QueryRow> r) => r.isNotEmpty);
            if (!exists) continue;
            if (table == _favoriteWordsTable &&
                (await db.customSelect('SELECT 1 FROM $table LIMIT 1').get())
                    .isNotEmpty) {
              continue;
            }
            await db.customStatement('DELETE FROM $table');
            await _reapplyTableFromSnapshot(db, schema: 'crbak', table: table);
          }
        }
      });
      if (localLayerPath != null) {
        await db.customStatement('DETACH DATABASE crbak');
      }
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await db.close();
    }
  }

  /// 归档里主库条目的解析（读侧唯一入口）：新备份条目名是 [_dbName]（fushi.db），
  /// 老 Hibiki 时代的备份 / Android 迁移压缩包条目名是
  /// [legacyHibikiDatabaseFileName]（hibiki.db）。旧条目名属于「读旧数据的迁移
  /// 代码」豁免；写侧（导出/提取目标路径）永远只落新名。
  static ArchiveFile? _findDbEntry(Archive archive) =>
      archive.findFile(_dbName) ??
      archive.findFile(legacyHibikiDatabaseFileName);

  /// 协议 3 时代（这一版之前）覆盖还原的暂存文件（`srs.db` 旁）：只在启动恢复里认旧 sidecar 时用
  /// （[_recoverSrsRestorePlan]），这一版不再写它。
  static String _srsStagedPath(String dbDirectory) =>
      AppStorageArea.legacySrsRestoreStaged.pathUnder(dbDirectory);

  /// 删 [srsPath] 及其 -wal / -shm（-wal 先删）。只用于还原自己解出来的临时副本，绝不用于本机的复习库。
  static Future<void> _deleteSrsDbFiles(String srsPath) async {
    await _safeDelete('$srsPath-wal');
    await _safeDelete('$srsPath-shm');
    await _safeDelete(srsPath);
  }

  /// 备份归档里主库的 schema 若低于 [kMinSupportedSchemaVersion]，抛
  /// [UnsupportedLegacySchemaException]（与开库时同一类型，UI 同一句提示）。
  ///
  /// 只读 SQLite 文件头（`user_version` 在偏移 60）：Fushi 备份的条目是 STORE，
  /// 原始窗口就是文件字节，直接取前 100 字节，不解压整库；DEFLATE 条目（老归档 /
  /// 测试夹具）流式解到 [probePath] 再读头，读完即删。文件头不是 SQLite（坏包）时
  /// 不在这里判，交给后续原有的打开校验。
  static Future<void> _checkArchivedDbSchemaSupported({
    required String zipPath,
    required ArchiveFile dbFile,
    required String probePath,
  }) async {
    final int? version = await _peekArchivedDbUserVersion(
      zipPath: zipPath,
      dbFile: dbFile,
      probePath: probePath,
    );
    if (version != null) {
      checkSupportedSchemaVersion(version, dbPath: dbFile.name);
    }
  }

  static Future<int?> _peekArchivedDbUserVersion({
    required String zipPath,
    required ArchiveFile dbFile,
    required String probePath,
  }) async {
    const int headerSize = 100;
    final InputStreamBase? raw = dbFile.rawContent;
    if (raw != null && !dbFile.isCompressed) {
      raw.reset();
      final int available = raw.length;
      if (available < headerSize) return null;
      return sqliteUserVersionFromHeader(
        raw.peekBytes(headerSize).toUint8List(),
      );
    }
    try {
      await _safeDelete(probePath);
      await _extractEntriesStreaming(
        zipPath: zipPath,
        entries: <MapEntry<String, String>>[
          MapEntry<String, String>(dbFile.name, probePath),
        ],
      );
      final RandomAccessFile f = await File(probePath).open();
      try {
        return sqliteUserVersionFromHeader(await f.read(headerSize));
      } finally {
        await f.close();
      }
    } finally {
      await _safeDelete(probePath);
    }
  }

  /// Validate a backup ZIP. Returns metadata if valid.
  ///
  /// Streams the central directory via [InputFileStream] instead of reading the
  /// whole archive into memory — a full-data backup can be many GB (book + audio
  /// trees), so there is no size cap and the whole file must never be buffered.
  /// Only the small `backup_meta.json` entry is decompressed; the db presence
  /// check is metadata-only.
  static Future<BackupMeta?> validateBackup(String zipPath) async {
    InputFileStream? input;
    try {
      input = InputFileStream(zipPath);
      final archive = ZipDecoder().decodeBuffer(input);
      final BackupMeta? meta = _readBackupMeta(archive);
      if (meta == null) return null;
      if (_findDbEntry(archive) == null) return null;
      return meta;
    } catch (e, st) {
      // A null result tells the UI "invalid backup". Surface the real reason
      // (corrupt zip / read error / OOM) so it is not silently indistinguishable
      // from a genuinely malformed archive (review W4).
      debugPrint(
        'BackupRestoreService.validateBackup failed for $zipPath: $e\n$st',
      );
      return null;
    } finally {
      await input?.close();
    }
  }

  /// Settings-layer tables restored from THIS device when [restoreBackup]
  /// runs with importSettings=false. Order matters: `profiles` first (FK target
  /// of the rest). `preferences` is handled separately (audiobook positions are
  /// content and follow the backup). No content table FKs into these, and
  /// `book_profiles.bookUid` is plain text, so a wholesale swap is FK-safe.
  static const List<String> _settingsLayerTables = <String>[
    'profiles',
    'profile_settings',
    'media_type_profiles',
    'book_profiles',
    'language_profiles',
  ];

  /// Restore a backup (overwrite mode), replacing the current database files.
  /// 用户视角的「恢复备份」顶层入口；merge 模式见 [mergeRestoreBackup]，内部
  /// 子步骤一律 reapply* 动词（restore 保留给本顶层语义）。
  ///
  /// This is a static method because the database must already be closed
  /// before calling — the caller is responsible for closing the DB first.
  ///
  /// [importSettings] (default true = full restore):
  /// - true: everything comes from the backup, EXCEPT device-local sync config
  ///   ([SyncRepository.deviceLocalPrefKeys]) which is always preserved (the
  ///   backup has none — they're stripped on export — so a naive swap would log
  ///   you out). Re-applied immediately; crash-recoverable via the sidecar.
  /// - false: keep THIS device's settings layer (preferences + profiles +
  ///   bindings = fonts/appearance/reading/profiles); only CONTENT comes from
  ///   the backup. Done inline: opening the imported DB migrates it to the
  ///   current schema, then the settings layer is copied back from
  ///   pre-restore.bak (both at current schema → column-aligned, FK-safe). The
  ///   sidecar + bak written before the overwrite are a crash-recovery net so
  ///   [recoverPendingRestore] can finish the restore if this crashes mid-way.
  ///
  /// 换库的唯一入口 [runDatabaseSwap] 里做：别的进程（Android `:popup` 等）还开着库时先请它
  /// 交出，交不出抛 [DatabaseSwapBusyException]、什么都不动。
  static Future<void> restoreBackup({
    required String dbDirectory,
    required String zipPath,
    bool importSettings = true,
    Set<BackupCategory>? categories,
    void Function(double progress)? onProgress,
  }) => runDatabaseSwap<void>(
    dbDirectory,
    (_) => _restoreBackupSwapped(
      dbDirectory: dbDirectory,
      zipPath: zipPath,
      importSettings: importSettings,
      categories: categories,
      onProgress: onProgress,
    ),
  );

  /// [restoreBackup] 的本体（持着换库租约）。
  static Future<void> _restoreBackupSwapped({
    required String dbDirectory,
    required String zipPath,
    required bool importSettings,
    required Set<BackupCategory>? categories,
    required void Function(double progress)? onProgress,
  }) async {
    final dbPath = AppStorageArea.mainDatabase.pathUnder(dbDirectory);
    // 按树打包的内容落回各自的区域目录（[BackupArchiveTree]，第 3 批设计 §4.1）：库里
    // 指向它们的是逻辑路径，落点就是值解析到的地方，调用方不传内容根。
    final StorageRootTable treeRoots = backupTreeRoots(dbDirectory);
    final String? dictionaryResourceDirectory = BackupArchiveTree.dictionaries
        .directoryIn(treeRoots);
    final String? booksRootDirectory = BackupArchiveTree.books.directoryIn(
      treeRoots,
    );
    final String? audiobooksRootDirectory = BackupArchiveTree.audiobooks
        .directoryIn(treeRoots);
    final String? fontsRootDirectory = BackupArchiveTree.fonts.directoryIn(
      treeRoots,
    );
    final String? videosRootDirectory = BackupArchiveTree.videos.directoryIn(
      treeRoots,
    );
    final String? gameCoversRootDirectory = BackupArchiveTree.gameCovers
        .directoryIn(treeRoots);
    // Stream the central directory instead of buffering the whole (GB-scale)
    // archive in memory. Each entry's bytes are read lazily on `.content`; the
    // stream stays open until every read completes (closed in `finally`).
    final InputFileStream input = InputFileStream(zipPath);
    try {
      final archive = ZipDecoder().decodeBuffer(input);
      final ArchiveFile? dbFile = _findDbEntry(archive);
      if (dbFile == null) throw StateError('No $_dbName in backup archive');
      // 格式比本版新的包在动任何文件之前拒绝（第 3 批设计 §4.1）。
      _readBackupMeta(archive)?.checkFormatSupported();

      // 最低 schema 门槛：备份里的库低于本版本能升级的下限时，必须在**任何**破坏性
      // 动作（快照、删 -wal/-shm、覆盖主库、换内容树）之前拒绝，当前库原样不动。
      // 放到覆盖之后再由开库的 onUpgrade 拒绝就晚了：那时活库已经被老库顶掉。
      await _checkArchivedDbSchemaSupported(
        zipPath: zipPath,
        dbFile: dbFile,
        probePath: AppStorageArea.restoreSchemaProbe.pathUnder(dbDirectory),
      );

      // TODO-1183: determinate progress across every streamed byte.
      final void Function(int deltaBytes) reportBytes = _archiveByteProgress(
        archive,
        onProgress,
      );

      final BackupMeta? meta = _readBackupMeta(archive);

      // 包内库先解到暂存位置、迁到当前 schema（格式 1 的包按包里记录的**源设备**根做 v183，
      // 路径在这一步变成逻辑路径），迁好了才换进主库（第 2 步）：迁移失败在任何破坏性动作
      // 之前抛，本机什么都没动；换进去的库此后按本机开库是空操作，不会拿本机根去判源设备的
      // 绝对路径。
      final String stagedDbPath = AppStorageArea.restoreSourceDatabase
          .pathUnder(dbDirectory);
      final File sidecar = File(
        AppStorageArea.restorePendingMarker.pathUnder(dbDirectory),
      );
      // 上一次覆盖导入没走到提交点（失败后的现场）：当场按启动恢复的同一套逻辑收尾。
      // 已提交、只差回灌的那种要在开库前由启动恢复做完，此时活库开着，不能在这里重放。
      await _abandonUncommittedRestore(dbDirectory);
      if (sidecar.existsSync()) {
        throw const RestoreRecoveryPendingException();
      }
      await _deleteDbFileSet(stagedDbPath);
      final _BackupBlobPaths blobPaths;
      try {
        await _extractEntriesStreaming(
          zipPath: zipPath,
          entries: <MapEntry<String, String>>[
            MapEntry<String, String>(dbFile.name, stagedDbPath),
          ],
          onBytes: reportBytes,
        );
        blobPaths = await _migrateBackupBlob(
          dbPath: stagedDbPath,
          meta: meta,
          archive: archive,
          supportDirectory: dbDirectory,
        );
      } on Object {
        await _deleteDbFileSet(stagedDbPath);
        rethrow;
      }
      try {
        // 整库备份（定时还原点，[BackupMeta.fullDatabase]）：整库换入，不跑任何按类别的剥行与
        // 「没勾就保留本机那一层」的回灌——库里每一类数据都在。导入勾选只管文件树：包里带着、又勾着
        // 的文件树才换，其余本机文件原样不动（数据类别恒恢复，见下面的 [wants]）。
        final bool fullDatabase = meta?.fullDatabase ?? false;
        bool archiveCarries(String prefix) => archive.files.any(
          (ArchiveFile f) =>
              f.isFile &&
              slashPathUnder(prefix, f.name.replaceAll(r'\', '/')) != null,
        );
        // TODO-1358: honour a per-category IMPORT selection (overwrite path only;
        // merge always combines everything). A null [categories] restores every
        // category the backup carries (legacy). Unticking a category on import:
        //  - dictionary -> treat as if the backup carries no dictionaries so the
        //    BUG-454 path preserves THIS device dictionaries (re-seated from bak).
        //  - audiobooks / fonts / videos / localAudio -> skip restoring those files
        //    (and skip rebasing their paths); the DB library index still restores.
        // Books / progress / statistics always restore (the core library index in
        // the overwrite DB blob); settings / profiles stay governed by
        // [importSettings]. A full-database backup restores every data category
        // regardless of the selection.
        bool wants(BackupCategory c) =>
            (fullDatabase && !kBackupFileCategories.contains(c)) ||
            categories == null ||
            categories.contains(c);
        // TODO-1193: a backup that unticked `settings` / `profiles` carries an
        // EMPTY settings / profiles layer BY CHOICE. On an overwrite import the DB
        // is replaced wholesale, so without a guard those empty layers would WIPE
        // this device's settings/profiles. Detect the choice from the meta and
        // preserve the LOCAL layer from bak below (mirrors BUG-454's dictionary
        // preserve-on-absent). importSettings=false already keeps the whole
        // settings layer from bak, so it is inherently safe.
        final bool backupSettingsExcluded =
            !fullDatabase &&
            (meta?.excludedCategories.contains(BackupCategory.settings.name) ??
                false);
        final bool backupProfilesExcluded =
            !fullDatabase &&
            (meta?.excludedCategories.contains(BackupCategory.profiles.name) ??
                false);
        // BUG-816: content-registry prefs (favorites / fonts / local-audio) travel
        // EMPTY when their owning category was unticked, so an overwrite import
        // must preserve THIS device's rows from bak instead of wiping them.
        // 整库备份：收藏随书库行一起在库里（不回灌）；字体 / 本地音频的登记偏好描述的是盘上的
        // 文件，这次恢复不换那些文件（包里没带或没勾）时就从本机回灌，与原样不动的文件一致。
        final bool backupBooksExcluded =
            !fullDatabase &&
            (meta?.excludedCategories.contains(BackupCategory.books.name) ??
                false);
        // 文件与登记只能使用同一个导入决定。普通备份也要尊重本次取消勾选；
        // 普通包允许仅含引用模式的发音库或系统字体，整库还原点则只随实际带来的文件换登记。
        bool restoreFiles(BackupCategory category) =>
            wants(category) &&
            (fullDatabase ||
                !(meta?.excludedCategories.contains(category.name) ?? false));
        final bool restoreFonts =
            restoreFiles(BackupCategory.fonts) &&
            (!fullDatabase ||
                (fontsRootDirectory != null && archiveCarries(_fontsPrefix)));
        final bool restoreLocalAudio =
            restoreFiles(BackupCategory.localAudio) &&
            (!fullDatabase || _archiveLocalAudioCopyNames(archive).isNotEmpty);

        final List<_LocalAudioRestore> localAudioPlan = restoreLocalAudio
            ? await _planLocalAudioRestore(
                archive,
                dbDirectory,
                overwrite: true,
              )
            : const <_LocalAudioRestore>[];

        final String? dictionaryReapplyDirectory = dictionaryResourceDirectory;
        List<MapEntry<ArchiveFile, String>>? dictionaryReapplyPlan;
        if (dictionaryReapplyDirectory != null) {
          dictionaryReapplyPlan = _buildDictionaryReapplyPlan(
            archive: archive,
            dictionaryResourceDirectory: dictionaryReapplyDirectory,
          );
        }
        // BUG-454: a backup exported WITHOUT the dictionary category carries no
        // `dictionaryResources/` files AND has its dictionary DB rows stripped on
        // export (`_stripDictionaryState`). Detecting "the backup has no
        // dictionary files" lets the overwrite import PRESERVE this device's
        // existing dictionaries (metadata rows + resource files) instead of
        // wiping them — the backup simply didn't include that category, the same
        // selective-preserve contract the device-local sync prefs already follow.
        final bool backupHasDictionaries = archive.files.any(
          (ArchiveFile f) =>
              f.isFile &&
              slashPathUnder(
                    _dictionaryResourcesPrefix,
                    f.name.replaceAll(r'\', '/'),
                  ) !=
                  null,
        );

        final bool effectiveHasDictionaries =
            backupHasDictionaries && wants(BackupCategory.dictionary);
        final String? effAudiobooksRoot = wants(BackupCategory.audiobooks)
            ? audiobooksRootDirectory
            : null;
        final String? effFontsRoot = restoreFonts ? fontsRootDirectory : null;
        final String? effVideosRoot = wants(BackupCategory.videos)
            ? videosRootDirectory
            : null;
        final String? effGameCoversRoot = wants(BackupCategory.games)
            ? gameCoversRootDirectory
            : null;
        // 复习（srs）：四张数据表 + `srs_media/` 文件树。媒体根在支持目录（= 活库所在的
        // [dbDirectory]）下，与 [SrsMediaStore.directoryFor] 同一规则，恢复后复习页直接
        // 读得到。
        final bool wantsSrs = wants(BackupCategory.srs);
        final String? effSrsMediaRoot = wantsSrs
            ? BackupArchiveTree.srsMedia.directoryIn(treeRoots)
            : null;

        final String bakPath = AppStorageArea.preRestoreSnapshot.pathUnder(
          dbDirectory,
        );
        final currentDb = File(dbPath);
        final bool haveCurrent = currentDb.existsSync();
        // 本机旧库的回灌副本：`fushi-src://` 已换成换进来的库的来源 id（[_prepareLocalLayer]）。
        // 下面所有从本机回灌的步骤与启动恢复只读它；`pre-restore.bak` 留作原样快照。在任何
        // 破坏性动作之前做好，失败时本机什么都没动。
        final String localLayerPath = AppStorageArea.restoreLocalLayer
            .pathUnder(dbDirectory);
        if (haveCurrent) {
          await _prepareLocalLayer(
            sourcePath: dbPath,
            localLayerPath: localLayerPath,
            hostRoots: treeRoots,
            incomingSources: blobPaths.sources,
          );
        }
        // 在主库的原子换入之前回灌。即使刚换库就退出，未选择的文件与登记也已成对。
        await _reapplyExcludedContentRegistry(
          stagedDbPath,
          haveCurrent ? localLayerPath : null,
          reapplyFavorites: backupBooksExcluded,
          reapplyFonts: !restoreFonts,
          reapplyLocalAudio: !restoreLocalAudio,
        );
        // 复习按 profile 归属。配置档案来自备份（全新安装，或勾了导入设置且备份带着档案）时，复习数据落进备份里的那些
        // profile；否则本机档案被保留（bak 回灌），复习数据按 uid / 名字对上本机档案（对不上的新建「（备份）」）。
        final bool srsProfilesFromBackup =
            !haveCurrent || (importSettings && !backupProfilesExcluded);
        bool deviceLocalTablesReapplied = !haveCurrent;
        // 复习（G11-4，替换语义 = 空库加并入）：在任何破坏性动作之前把备份的复习数据落进暂存的新代库；本机复习库
        // 状态不对 / 备份坏 / 落库失败都在这里抛，本机什么都没动。复习未勾 = 本机复习库原样保留。
        Map<String, Object?>? srsPlan;
        if (wantsSrs) {
          final _SrsRestoreUnits? srsUnits = await _prepareSrsRestoreUnits(
            zipPath: zipPath,
            archive: archive,
            dbFile: dbFile,
            meta: meta,
            backupDbPath: stagedDbPath,
            onBytes: reportBytes,
          );
          if (srsUnits != null) {
            try {
              await _checkSrsLibraryRestorable(dbDirectory);
              final List<SrsLocalProfile> finalProfiles = srsProfilesFromBackup
                  ? <SrsLocalProfile>[
                      for (final SrsBackupProfile bp in srsUnits.profiles)
                        (id: 0, name: bp.name, uid: bp.uid),
                    ]
                  : await _currentProfiles(dbDirectory);
              final List<Map<String, String>> pending = await _stageSrsRestore(
                dbDirectory: dbDirectory,
                units: srsUnits,
                finalProfiles: finalProfiles,
              );
              srsPlan = _srsGen4PlanJson(
                _srsRollbackName(DateTime.now()),
                pending,
              );
            } finally {
              await srsUnits.dispose();
            }
          }
        }

        // 1) Snapshot the current DB (crash safety) + record what to preserve.
        //    Fresh installs have no local layer, but still need an SRS plan.
        Map<String, String> preservedSync = const <String, String>{};
        if (haveCurrent) {
          late final Map<String, dynamic> sidecarPayload;
          if (importSettings) {
            preservedSync = await _readDeviceLocalPrefs(localLayerPath);
            sidecarPayload = <String, dynamic>{
              'mode': 'prefs',
              'prefs': preservedSync,
              'preserveDeviceLocalTables': true,
              if (backupSettingsExcluded) 'preserveSettings': true,
              if (backupProfilesExcluded) 'preserveProfiles': true,
              if (srsPlan != null) 'srs': srsPlan,
            };
          } else {
            sidecarPayload = <String, dynamic>{
              'mode': 'settings',
              'preserveDeviceLocalTables': true,
              if (srsPlan != null) 'srs': srsPlan,
            };
          }
          // The v78 download graph is device-local even when there are no sync
          // preferences to preserve, so every destructive overwrite needs both
          // artifacts. Copy the database first: a sidecar must never advertise a
          // recoverable restore before its corresponding snapshot exists.
          await copyFileToDisk(currentDb, bakPath);
          await sidecar.writeAsString(jsonEncode(sidecarPayload), flush: true);
        } else if (srsPlan != null) {
          // 全新安装也需要跨库提交；没有本机层可回灌，只有复习计划。
          await sidecar.writeAsString(
            jsonEncode(<String, Object?>{'mode': 'prefs', 'srs': srsPlan}),
            flush: true,
          );
        }

        // Must delete -wal/-shm AFTER reading prefs (step 1 opened+closed a WAL
        // connection) and BEFORE overwriting the main .db: leftover WAL frames
        // from the old DB would otherwise be replayed against the imported file
        // and corrupt it.
        final walFile = File('$dbPath-wal');
        if (walFile.existsSync()) await walFile.delete();
        final shmFile = File('$dbPath-shm');
        if (shmFile.existsSync()) await shmFile.delete();

        // 2) Overwrite with the backup DB — the copy staged and migrated above
        //    (streamed on a background isolate so a multi-GB DB never
        //    materializes in the heap, TODO-1183). Same directory → a rename.
        await File(stagedDbPath).rename(dbPath);

        // 2a) 主库换好后立刻换上暂存的新代库（与主库同属「数据本体」；崩在这之后由启动恢复按
        //     sidecar 的 `srs` 键重放）。本机原来的 `srs4.db` 改名留作回退，封存的 `srs.db` 不碰。
        final Map<String, Object?>? srsPlanNow = srsPlan;
        if (srsPlanNow != null) {
          await _swapInStagedSrsLibrary(
            dbDirectory,
            srsPlanNow['rollback']! as String,
          );
        }

        if (effectiveHasDictionaries &&
            dictionaryReapplyPlan != null &&
            dictionaryReapplyDirectory != null) {
          // Backup carries dictionaries → replace this device's resources with
          // the backup's (the DB overwrite already brought the matching rows).
          await _reapplyDictionaryResources(
            zipPath: zipPath,
            reapplyPlan: dictionaryReapplyPlan,
            dictionaryResourceDirectory: dictionaryReapplyDirectory,
            onBytes: reportBytes,
          );
        } else if (!effectiveHasDictionaries &&
            haveCurrent &&
            dictionaryReapplyDirectory != null) {
          // BUG-454: backup has NO dictionaries → keep this device's. The DB was
          // just overwritten with the backup's (dictionary tables empty), so
          // re-seat the local dictionary rows from pre-restore.bak. The resource
          // FILES on disk were never touched (we skipped the unconditional wipe
          // in _reapplyDictionaryResources), so rows + files stay consistent.
          // Gated on a managed dictionary dir: the live app always supplies it;
          // a null dir means the caller isn't managing dictionaries at all, so
          // there is nothing to preserve (and bak may not even be a real DB in
          // such minimal call sites).
          await _reapplyDictionaryTablesFromBak(dbDirectory, localLayerPath);
        }

        // 2b) Restore the book + audiobook content trees (full-data backup).
        //     PREPARE both (write to sibling `.import-tmp` dirs) BEFORE COMMITTING
        //     either (fast rename-swap), so a failure during the GB-scale write
        //     phase swaps nothing and leaves both existing trees intact — a user's
        //     whole library must never be half-destroyed. Only runs when the
        //     host has that root AND the backup carries that tree.
        final List<String> toCommit = <String>[];
        try {
          if (booksRootDirectory != null &&
              wants(BackupCategory.books) &&
              await _prepareTreeReapply(
                zipPath,
                archive,
                archiveBooksPrefix(archive),
                booksRootDirectory,
                onBytes: reportBytes,
              )) {
            toCommit.add(booksRootDirectory);
          }
          if (effAudiobooksRoot != null &&
              await _prepareTreeReapply(
                zipPath,
                archive,
                _audiobooksPrefix,
                effAudiobooksRoot,
                onBytes: reportBytes,
              )) {
            toCommit.add(effAudiobooksRoot);
          }
          if (effFontsRoot != null &&
              await _prepareTreeReapply(
                zipPath,
                archive,
                _fontsPrefix,
                effFontsRoot,
                onBytes: reportBytes,
              )) {
            toCommit.add(effFontsRoot);
          }
          if (effVideosRoot != null &&
              await _prepareTreeReapply(
                zipPath,
                archive,
                _videosPrefix,
                effVideosRoot,
                onBytes: reportBytes,
              )) {
            toCommit.add(effVideosRoot);
          }
          if (effGameCoversRoot != null &&
              await _prepareTreeReapply(
                zipPath,
                archive,
                _gameCoversPrefix,
                effGameCoversRoot,
                onBytes: reportBytes,
              )) {
            toCommit.add(effGameCoversRoot);
          }
          if (effSrsMediaRoot != null &&
              await _prepareTreeReapply(
                zipPath,
                archive,
                _srsMediaPrefix,
                effSrsMediaRoot,
                onBytes: reportBytes,
              )) {
            toCommit.add(effSrsMediaRoot);
          }
        } catch (_) {
          // A write failed: drop every staged temp dir; no tree was swapped.
          if (booksRootDirectory != null) {
            await _abortPreparedTree(booksRootDirectory);
          }
          if (effAudiobooksRoot != null) {
            await _abortPreparedTree(effAudiobooksRoot);
          }
          if (effFontsRoot != null) {
            await _abortPreparedTree(effFontsRoot);
          }
          if (effVideosRoot != null) {
            await _abortPreparedTree(effVideosRoot);
          }
          if (effGameCoversRoot != null) {
            await _abortPreparedTree(effGameCoversRoot);
          }
          if (effSrsMediaRoot != null) {
            await _abortPreparedTree(effSrsMediaRoot);
          }
          rethrow;
        }
        // All writes succeeded → commit each prepared tree (fast renames).
        for (final String root in toCommit) {
          await _commitPreparedTree(root);
        }

        // 2c) Restore local-audio databases into the local-audio library
        //     directory (`<support>/local_audio/`, where the registry points).
        //     They are extracted file-by-file (never the destructive tree swap). When the
        //     backup carries no localAudio/ prefix the existing local-audio DBs
        //     are left untouched (same preserve-on-absent contract as the trees).
        await _restoreLocalAudio(
          zipPath,
          localAudioPlan,
          dbDirectory,
          onBytes: reportBytes,
        );

        // 2d) BUG-5290：备份里的播放流快照可能带着旧版本落的服务器凭据（Jellyfin
        //     api_key、Subsonic u + t + s / apiKey）。打开时迁移（< v172）会清洗一遍；
        //     同版本 / 外来拼出的备份迁移不跑，这里不论版本再清洗一次。
        await _scrubRestoredMusicCredentials(dbDirectory);

        // 3) Restore what must stay on this device — inline, not deferred to
        //    startup, so the common path never depends on bak surviving a restart.
        if (importSettings) {
          // TODO-1193: the backup EXCLUDED settings and/or profiles → its DB blob
          // has those layers empty by choice. Preserve THIS device's layer from
          // bak FIRST so the overwrite never wipes settings/profiles to empty.
          // Runs before the sync re-apply so _applyPreservedConfig stays the
          // authoritative last word on sync config (and clears the folder cache).
          if ((backupSettingsExcluded || backupProfilesExcluded) &&
              haveCurrent) {
            await _reapplyExcludedSettingsLayers(
              dbDirectory,
              localLayerPath,
              reapplySettings: backupSettingsExcluded,
              reapplyProfiles: backupProfilesExcluded,
            );
          }
          // Re-apply device-local sync config (preferences is schema-stable).
          if (preservedSync.isNotEmpty) {
            await _applyPreservedConfig(dbDirectory, preservedSync);
          }
          // 本安装的一次性判定键：设置层换成了备份的，判定所依据的数据也随之换了——
          // 外来值与本机旧值都不留，下次启动按恢复后的数据重判（全新安装
          // haveCurrent=false 时也必须走这一步）。必须排在上面两步之后：它们会把本机
          // 旧值写回来。
          await _clearInstallScopedPrefs(dbDirectory);
        } else if (haveCurrent) {
          // Keep this device's whole settings layer.
          await _reapplySettingsLayer(dbDirectory, localLayerPath);
        }

        // 3a) BUG-816: the export wipes device-local tables (LAN pairing token +
        //     sync baselines) unconditionally, so they arrive EMPTY. Restore this
        //     device's rows from bak on any overwrite import (both importSettings
        //     branches) — else the overwrite would wipe the device's pairings and
        //     baselines. No-op on a fresh install (no bak).
        if (haveCurrent) {
          deviceLocalTablesReapplied = await _reapplyDeviceLocalTablesFromBak(
            dbDirectory,
            localLayerPath,
          );
        }

        // 3b) 库里是逻辑路径：按类目整树打包的内容落回本机同一区域，值原样就能解析（第 3 批
        //     设计 §4.1）。只有随包散文件（导入视频、下载根漫画）落点与原值不同，改这些值。
        final String? downloadMangaRoot = wants(BackupCategory.books)
            ? await _restoreDownloadManga(
                zipPath: zipPath,
                archive: archive,
                onBytes: reportBytes,
              )
            : null;
        await _relocatePackedPaths(
          dbDirectory: dbDirectory,
          hostRoots: treeRoots,
          packed: blobPaths.packed,
          targets: <String, String>{
            _videosPrefix: ?effVideosRoot,
            _downloadMangaPrefix: ?downloadMangaRoot,
          },
        );

        // 3c) Honour the per-category IMPORT selection for the DB-content
        //     categories the overwrite blob carries wholesale (TODO-1358). The
        //     file categories are already gated above (skipped file restore), but
        //     books / statistics / progress live in the swapped-in DB, so strip
        //     the unticked ones here. Overwrite semantics: unticking = that
        //     category's data does not end up on this device (the DB was replaced
        //     wholesale, so there is no local layer to preserve — mirrors how the
        //     statistics/progress strip already works on the export side).
        //     整库备份不剥：库是整的，没带文件的类别保留行、本机文件原样不动（用户 2026-11-25
        //     拍板），由 meta 标记驱动，不靠猜。
        if (!fullDatabase && !wants(BackupCategory.books)) {
          // Strip every book row (+ its cascade) so no book from the backup
          // travels; the hoshi_books tree restore was skipped above too.
          await _retainBooks(dbDirectory, const <String>{});
        }
        if (!fullDatabase && !wants(BackupCategory.videos)) {
          // Videos live in the overwrite DB blob (video_books + cascade), so
          // unticking the video category must strip those rows too — skipping the
          // FILE restore (effVideosRoot=null) alone left every video_books row in
          // the swapped-in DB, so the videos imported uninvited & un-skippable even
          // when the dialog did offer the toggle (BUG-779). Mirrors the books strip
          // and the export-side [_retainVideos].
          await _retainVideos(dbDirectory, const <String>{});
        }
        if (!fullDatabase && !wants(BackupCategory.audiobooks)) {
          // Same class as videos (BUG-781): audiobook rows (audiobooks + audio_cues
          // + srt shelf entry) ride the overwrite DB blob, so unticking the
          // audiobooks category must strip them — the skipped FILE restore
          // (effAudiobooksRoot=null) alone left ghost audiobooks (shelf + alignment
          // rows pointing at audio that never travelled).
          await _retainAudiobooks(dbDirectory, const <String>{});
        }
        if (!fullDatabase && !wants(BackupCategory.games)) {
          // Games ride the overwrite DB blob like videos/audiobooks (galgames +
          // FK cascade + logical game-kind rows); the cover tree restore was
          // skipped above (effGameCoversRoot=null), so strip the rows too or the
          // library would land as cover-less ghosts.
          await _retainGames(dbDirectory, const <String>{});
        }
        if (!wants(BackupCategory.music)) {
          // 音乐用户数据随覆盖 DB 整体落地：未勾「音乐」时从换入的 DB 里剥掉，
          // 与 games / videos 同一覆盖语义。曲库目录是设备本地表，另由 bak 回灌。
          await _stripMusicUserData(dbDirectory);
        }
        if (!wants(BackupCategory.statistics) ||
            !wants(BackupCategory.progress) ||
            !wantsSrs) {
          await _stripExcludedDataCategories(
            dbDirectory,
            stripProgress: !wants(BackupCategory.progress),
            stripStatistics: !wants(BackupCategory.statistics),
            // settings / profiles stay governed by the importSettings toggle and
            // the excluded-layer preserve above — never touched by this strip.
            stripSettings: false,
            stripProfiles: false,
            // 复习未勾：老形态备份随主库覆盖进来的 SRS 表不落地（删表；本机 srs.db 不动）。
            stripSrs: !wantsSrs,
          );
        }

        // 3d) 复习：插落库时新建的「（备份）」profile，删掉主库里老形态的 SRS 表（数据已在新代库里）。放在 3a 之后：
        //     档案层回灌之后再插，不被回灌冲掉。
        if (srsPlanNow != null) {
          await _finishSrsRestoreInMainDb(
            dbDirectory,
            (srsPlanNow['profiles']! as List<Map<String, String>>),
          );
        }

        // 4) Success: drop the sidecar; the pre-restore copy is RETAINED as the
        // pre-overwrite snapshot (BUG-4701: deleting it made an accidental
        // overwrite unrecoverable). A failed device-local replay is recoverable
        // at the next startup, but only while BOTH artifacts survive. The replay
        // transaction starts with a child-first wipe and is therefore safe to
        // run again.
        if (deviceLocalTablesReapplied) {
          if (haveCurrent || srsPlanNow != null) await sidecar.delete();
          await _retainOverwriteSnapshot(dbDirectory, bakPath);
          await _deleteDbFileSet(localLayerPath);
        } else {
          debugPrint(
            'BackupRestoreService.restoreBackup: device-local tables were not '
            'reapplied; retaining restore sidecar, pre-restore.bak and the '
            'restore-local copy for '
            'startup recovery.',
          );
        }
      } finally {
        // 主库与暂存文件同目录，rename 是唯一提交点：暂存主库还在 = 没提交，撤标记、清暂存与
        // 换库前快照（[_abandonUncommittedRestore]），下一次导入不必等重启。已提交但标记还在
        // （回灌没做完）的现场原样留给启动恢复。
        if (!await _abandonUncommittedRestore(dbDirectory) &&
            !sidecar.existsSync()) {
          await _cleanRestoreStaging(dbDirectory);
        }
      }
    } finally {
      await input.close();
    }
  }

  /// 覆盖导入成功后保留的「覆盖前」整库快照路径（BUG-4701）。
  static String overwriteSnapshotPath(String dbDirectory) =>
      AppStorageArea.preOverwriteSnapshot.pathUnder(dbDirectory);

  /// 覆盖前快照的保留期（维护者 2026-11-16 拍板「加过期」）：整份旧主库和主库
  /// 一样大，无期限留在支持目录里既占空间，也让「有意清空旧数据」的用户的旧书库、
  /// 进度、统计静默留在盘上。30 天足够发现「覆盖导入是误操作」，过期后启动时删除
  /// （[pruneExpiredOverwriteSnapshot]）。计时起点是 [AppStorageArea.overwriteSnapshotCreated]
  /// 记录的覆盖导入完成时刻，不是快照文件的修改时刻。
  static const Duration overwriteSnapshotRetention = Duration(days: 30);

  /// 快照到期时刻（保留期起点 + [overwriteSnapshotRetention]）。
  static DateTime overwriteSnapshotExpiresAt(DateTime createdAt) =>
      createdAt.add(overwriteSnapshotRetention);

  /// 本机主库最近一次被整库替换的时刻（覆盖导入的快照还留着，或「回滚前」还原点还在），
  /// 两者都没有时为 null。受管文件回收器据此留住替换前才入库的内容。
  static Future<DateTime?> libraryReplacedAt(String dbDirectory) async {
    final DateTime? rolledBack = RestorePointStore(
      dbDirectory,
    ).libraryReplacedAt();
    if (!File(overwriteSnapshotPath(dbDirectory)).existsSync()) {
      return rolledBack;
    }
    // 起点记录没写成的快照从「现在」算：只会多留。
    final DateTime overwritten =
        await _readOverwriteSnapshotCreatedAt(dbDirectory) ?? DateTime.now();
    return rolledBack != null && rolledBack.isAfter(overwritten)
        ? rolledBack
        : overwritten;
  }

  /// 读保留期起点记录；没有记录 / 内容读不出时返回 null。
  static Future<DateTime?> _readOverwriteSnapshotCreatedAt(
    String dbDirectory,
  ) async {
    final File record = File(
      AppStorageArea.overwriteSnapshotCreated.pathUnder(dbDirectory),
    );
    if (!record.existsSync()) return null;
    try {
      return DateTime.tryParse((await record.readAsString()).trim())?.toLocal();
    } on FileSystemException catch (e) {
      debugPrint(
        'BackupRestoreService: unreadable overwrite snapshot record: $e',
      );
      return null;
    }
  }

  /// 写保留期起点记录，返回是否写成。写不成只记日志：快照本身已保住，
  /// 没有记录的快照在下次启动时由 [pruneExpiredOverwriteSnapshot] 从那一刻起计时
  /// （只会让快照多留，不会让它提前被删）。
  static Future<bool> _writeOverwriteSnapshotCreatedAt(
    String dbDirectory,
    DateTime createdAt,
  ) async {
    try {
      await File(
        AppStorageArea.overwriteSnapshotCreated.pathUnder(dbDirectory),
      ).writeAsString(createdAt.toUtc().toIso8601String(), flush: true);
      return true;
    } on FileSystemException catch (e, st) {
      debugPrint(
        'BackupRestoreService: writing overwrite snapshot record failed: '
        '$e\n$st',
      );
      return false;
    }
  }

  /// 覆盖导入成功收尾：`pre-restore.bak`（只在恢复流程进行中有意义，由
  /// `sync-preserve.json` 持有）改名成 [overwriteSnapshotPath]，只留最近一份。
  ///
  /// 此前这里直接删掉 bak：覆盖导入一旦把书库换成了别的库（例如推荐包的空库），
  /// 书库行、阅读进度、统计就再也找不回来。改名而不是原地保留：原名是「恢复进行中」
  /// 的信号（存储页的所有权门控按它 + sidecar 判活），成功后的快照要换一个没有
  /// 持有者、可随时删除的名字。改名失败只记日志并删掉 bak——导入本身已成功，丢掉
  /// 的只是这次恢复机会，不能把成功的导入翻成失败。
  ///
  /// 改名成功后的两步各自独立：保留期起点记录（[AppStorageArea.overwriteSnapshotCreated]）
  /// 与下次进首页的提示标记（[takeOverwriteSnapshotNotice]）。任何一步失败都不影响
  /// 另一步，也绝不回头删已经保住的快照。
  static Future<void> _retainOverwriteSnapshot(
    String dbDirectory,
    String bakPath,
  ) async {
    final File bak = File(bakPath);
    if (!bak.existsSync()) return;
    final String target = overwriteSnapshotPath(dbDirectory);
    // 上一份快照连同它的起点记录一起作废：新记录万一写不成，也不能让新快照
    // 沿用上一份的（更早的）起点。
    await _safeDelete(target);
    await _safeDelete(
      AppStorageArea.overwriteSnapshotCreated.pathUnder(dbDirectory),
    );
    try {
      await bak.rename(target);
    } on FileSystemException catch (e, st) {
      debugPrint(
        'BackupRestoreService._retainOverwriteSnapshot: renaming the '
        'pre-restore bak failed: $e\n$st',
      );
      await _safeDelete(bakPath);
      return;
    }
    await _writeOverwriteSnapshotCreatedAt(dbDirectory, DateTime.now());
    try {
      await File(
        AppStorageArea.overwriteSnapshotNotice.pathUnder(dbDirectory),
      ).writeAsString('');
    } on FileSystemException catch (e, st) {
      debugPrint(
        'BackupRestoreService._retainOverwriteSnapshot: writing the notice '
        'marker failed: $e\n$st',
      );
    }
  }

  /// 启动时删掉过了保留期的覆盖前快照（连同未消费的提示标记与起点记录）。[now] 只给
  /// 测试注入。返回是否删了快照。
  ///
  /// 快照在但没有起点记录（收尾时记录没写成，或快照来自引入记录之前的版本）时，
  /// 从这一刻补记起点，不删：保留期只会被延长，不会让快照提前消失。快照不在时
  /// 顺手清掉孤儿记录（存储页删快照时不认识它）。
  static Future<bool> pruneExpiredOverwriteSnapshot(
    String dbDirectory, {
    DateTime? now,
  }) async {
    final DateTime current = now ?? DateTime.now();
    final File snapshot = File(overwriteSnapshotPath(dbDirectory));
    final String recordPath = AppStorageArea.overwriteSnapshotCreated.pathUnder(
      dbDirectory,
    );
    if (!snapshot.existsSync()) {
      await _safeDelete(recordPath);
      return false;
    }
    final DateTime? createdAt = await _readOverwriteSnapshotCreatedAt(
      dbDirectory,
    );
    if (createdAt == null) {
      await _writeOverwriteSnapshotCreatedAt(dbDirectory, current);
      return false;
    }
    if (current.isBefore(overwriteSnapshotExpiresAt(createdAt))) return false;
    await _safeDelete(snapshot.path);
    await _safeDelete(
      AppStorageArea.overwriteSnapshotNotice.pathUnder(dbDirectory),
    );
    await _safeDelete(recordPath);
    return true;
  }

  /// 消费「覆盖导入完成」提示标记：标记在、快照也在、且快照里确实有当前库缺的东西
  /// （[previewOverwriteSnapshot] 的 `hasRestorableContent`）时返回预览，否则 null。
  /// 标记无论如何都先删——提示只是告知，弹框期间杀进程也不该下次再弹。
  ///
  /// 「快照里没有当前库缺的东西」时不提示：例如全新安装导入推荐包，覆盖掉的是空库，
  /// 告诉用户「旧书库已另存」只是噪音。
  static Future<OverwriteSnapshotPreview?> takeOverwriteSnapshotNotice({
    required String dbDirectory,
    required FushiDatabase liveDb,
  }) async {
    final File marker = File(
      AppStorageArea.overwriteSnapshotNotice.pathUnder(dbDirectory),
    );
    if (!marker.existsSync()) return null;
    await _safeDelete(marker.path);
    final OverwriteSnapshotPreview? preview = await previewOverwriteSnapshot(
      dbDirectory: dbDirectory,
      liveDb: liveDb,
    );
    if (preview == null || !preview.hasRestorableContent) return null;
    return preview;
  }

  /// 「从覆盖导入前的快照恢复书库」只补缺合并的类别：书库行（书 / 有声书 / 视频）、
  /// 阅读进度、统计。设置、词典、复习（SRS 不随覆盖导入丢失）不在内。
  static const Set<BackupCategory> overwriteSnapshotCategories =
      <BackupCategory>{
        BackupCategory.books,
        BackupCategory.audiobooks,
        BackupCategory.videos,
        BackupCategory.progress,
        BackupCategory.statistics,
      };

  /// 预览覆盖前快照里「当前库没有」的书（不改任何库）。快照不存在返回 null。
  ///
  /// 快照先复制到预览临时文件并迁到当前 schema（与 [previewMergeRestore] 同一口径），
  /// 快照本身一个字节不动。[liveDb] 是 app 正在用的连接（只读查询）。
  ///
  /// [snapshotPath] 缺省 = 覆盖前快照；还原点页对任意一份原始主库副本（更新前 / 操作前还原点、
  /// 检查数据库的备份、从定时备份 zip 里解出的 `fushi.db`）走同一条「只补缺」预览，那时
  /// [createdAt] 由调用方给（缺省取文件修改时刻）。
  static Future<OverwriteSnapshotPreview?> previewOverwriteSnapshot({
    required String dbDirectory,
    required FushiDatabase liveDb,
    String? snapshotPath,
    DateTime? createdAt,
  }) async {
    final File snapshot = File(
      snapshotPath ?? overwriteSnapshotPath(dbDirectory),
    );
    if (!snapshot.existsSync()) return null;
    final FileStat stat = snapshot.statSync();
    // 没有起点记录时按「现在」显示，与 [pruneExpiredOverwriteSnapshot] 补记同口径。
    final DateTime snapshotCreatedAt = snapshotPath == null
        ? await _readOverwriteSnapshotCreatedAt(dbDirectory) ?? DateTime.now()
        : createdAt ?? stat.modified;
    final String srcPath = AppStorageArea.mergePreviewSourceDatabase.pathUnder(
      dbDirectory,
    );
    await _safeDelete(srcPath);
    await _safeDelete('$srcPath-wal');
    await _safeDelete('$srcPath-shm');
    await snapshot.copy(srcPath);
    final FushiDatabase src = FushiDatabase.openFile(
      srcPath,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.localCopy,
    );
    try {
      // 快照的 `fushi-src://` 是本机旧来源表的 id：先换成本机库的，再按本机库解析
      // （与 [mergeFromOverwriteSnapshot] 同一个入口，预览说补回 N 本就补回 N 本）。
      final StoredPathMapper liveMapper = await _alignSnapshotCopyWithLive(
        srcPath,
        await _LiveRoots.of(liveDb, backupTreeRoots(dbDirectory)),
      );
      final Set<String> liveBookKeys = <String>{
        for (final EpubBookMeta b in await liveDb.getEpubBookMetas()) b.bookKey,
      };
      final Set<String> tombstones = (await liveDb.getBookTombstoneKeys())
          .toSet();
      final List<EpubBookMeta> missing = <EpubBookMeta>[
        for (final EpubBookMeta b in await src.getEpubBookMetas())
          if (!liveBookKeys.contains(b.bookKey) &&
              !tombstones.contains(b.bookKey))
            b,
      ];
      final Set<String> liveVideoUids = <String>{
        for (final VideoBookRow v in await liveDb.allVideoBooks()) v.bookUid,
      };
      final List<String> missingVideoPaths = <String>[
        for (final VideoBookRow v in await src.allVideoBooks())
          if (!liveVideoUids.contains(v.bookUid))
            _localPathOrEmptyIn(liveMapper, v.videoPath),
      ];
      final _OverwriteSnapshotReachability reachable =
          await _overwriteSnapshotReachability(
            extractDirs: <String>[
              for (final EpubBookMeta b in missing)
                _localPathOrEmptyIn(liveMapper, b.extractDir),
            ],
            videoPaths: missingVideoPaths,
          );
      return OverwriteSnapshotPreview(
        path: snapshot.path,
        sizeBytes: stat.size,
        createdAt: snapshotCreatedAt,
        missingBooks: <OverwriteSnapshotBook>[
          for (int i = 0; i < missing.length; i++)
            OverwriteSnapshotBook(
              bookKey: missing[i].bookKey,
              title: missing[i].title,
              filesPresent: reachable.bookFiles[i],
            ),
        ],
        missingVideoCount: reachable.videos.where((bool r) => r).length,
      );
    } finally {
      await src.close();
      await _safeDelete(srcPath);
      await _safeDelete('$srcPath-wal');
      await _safeDelete('$srcPath-shm');
    }
  }

  /// 快照里的一条视频在本机还能不能放：网络流 / 在线源自包含；本地文件还在盘上。
  /// 与合并引擎的「可达视频」同一判据，只是「随包文件」换成「盘上文件」。
  static bool _overwriteSnapshotVideoReachable(String videoPath) =>
      isNetworkOnlyVideoPath(videoPath) ||
      videoPath.startsWith('$kAnimeSourceVideoPathScheme://') ||
      videoPath.startsWith('$kSourceLibrarySftpScheme://') ||
      videoMemberExistsSync(videoPath);

  /// 快照里的一本书在本机还能不能打开：书目录（`extract_dir`）还在盘上。
  /// 预览与合并同一判据，预览说「会补回 N 本」就补回 N 本。
  static bool _overwriteSnapshotBookFilesPresent(String extractDir) =>
      extractDir.isNotEmpty && Directory(extractDir).existsSync();

  /// 对 [extractDirs] / [videoPaths] 逐条做 [_overwriteSnapshotBookFilesPresent] /
  /// [_overwriteSnapshotVideoReachable]，结果与输入按下标对齐。
  ///
  /// 这些是同步的文件存在检查（`existsSync`），条数随书库规模走，视频在 SMB / UNC
  /// 共享上时单次就可能阻塞数秒；预览在首页首帧（覆盖导入完成提示）与恢复书库页
  /// 调用，跑在 UI isolate 上会卡住界面。整批交给后台 isolate，只传路径、回传布尔。
  static Future<_OverwriteSnapshotReachability> _overwriteSnapshotReachability({
    required List<String> extractDirs,
    required List<String> videoPaths,
  }) => runIsolateWithRoots<_OverwriteSnapshotReachability>(
    () => (
      bookFiles: <bool>[
        for (final String dir in extractDirs)
          _overwriteSnapshotBookFilesPresent(dir),
      ],
      videos: <bool>[
        for (final String path in videoPaths)
          _overwriteSnapshotVideoReachable(path),
      ],
    ),
  );

  /// 把覆盖前快照里的书库行、阅读进度、统计**只补缺**合并进当前库（BUG-4701）：
  /// 当前库缺的行插入，已有的行一律不动（[BackupMergeEngine] 的 `fillMissingOnly`），
  /// bookKey 原样。复用合并导入的整套引擎（快照副本先迁到当前 schema 再 ATTACH），
  /// 同一个事务、同一套崩溃清理协议（merge sidecar + `pre-merge.bak`）。
  ///
  /// 书文件已不在盘上的书**不恢复**（维护者 2026-11-16「应该怎么做就怎么做」，
  /// 与视频按可达性过滤同一原则）：插回来只是打不开的空壳，它的阅读进度也会挂在
  /// 一个不存在的书身份上。这些书经 [BackupMergeEngine] 的 `excludedBookKeys`
  /// 按删除墓碑同样处理（书库行、进度、有声书对齐都不落）；统计按书名记、是历史
  /// 事实，照常补回。预览把它们单独列出来，提示用户重新导入。
  ///
  /// 调用方须先关掉 app 的数据库连接（与 [mergeRestoreBackup] 同一遮罩协议），
  /// 完成后重启。快照文件保留不删（存储页可删），重复执行幂等。
  ///
  /// [snapshotPath] 缺省 = 覆盖前快照；还原点页的「补回缺少的内容」传任意一份原始主库副本
  /// （见 [previewOverwriteSnapshot]）。
  ///
  /// 在换库的唯一入口 [runDatabaseSwap] 里做（同 [restoreBackup]）。
  static Future<void> mergeFromOverwriteSnapshot({
    required String dbDirectory,
    String? snapshotPath,
  }) => runDatabaseSwap<void>(
    dbDirectory,
    (_) => _mergeFromOverwriteSnapshotSwapped(
      dbDirectory: dbDirectory,
      snapshotPath: snapshotPath,
    ),
  );

  /// [mergeFromOverwriteSnapshot] 的本体（持着换库租约）。
  static Future<void> _mergeFromOverwriteSnapshotSwapped({
    required String dbDirectory,
    String? snapshotPath,
  }) async {
    final File snapshot = File(
      snapshotPath ?? overwriteSnapshotPath(dbDirectory),
    );
    if (!snapshot.existsSync()) {
      throw StateError('No database snapshot at ${snapshot.path}');
    }
    final String dbPath = AppStorageArea.mainDatabase.pathUnder(dbDirectory);
    final String mergeSrcPath = AppStorageArea.mergeSourceDatabase.pathUnder(
      dbDirectory,
    );
    final String bakPath = AppStorageArea.preMergeSnapshot.pathUnder(
      dbDirectory,
    );
    final File sidecar = File(
      AppStorageArea.mergePendingMarker.pathUnder(dbDirectory),
    );

    await _safeDelete(mergeSrcPath);
    await _safeDelete('$mergeSrcPath-wal');
    await _safeDelete('$mergeSrcPath-shm');
    await snapshot.copy(mergeSrcPath);

    // 迁到当前 schema（快照可能来自升级前的版本），`fushi-src://` 换成本机库的来源 id
    // （覆盖之后本机的来源表是换进来的库的，合并引擎按值原样插行）；之后可达性与插行都只看
    // 换过的值、按本机库解析。
    final StoredPathMapper liveMapper = await _alignSnapshotCopyWithLive(
      mergeSrcPath,
      await _LiveRoots.read(dbDirectory, backupTreeRoots(dbDirectory)),
    );
    // 顺带取出还能播放的本地视频与书文件已不在盘上的书。
    final Set<StoredPath> reachableVideos = <StoredPath>{};
    final Set<String> booksWithoutFiles = <String>{};
    final FushiDatabase srcMigrate = FushiDatabase.openFile(
      mergeSrcPath,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.localCopy,
    );
    try {
      final List<StoredPath> storedVideoPaths = <StoredPath>[
        for (final VideoBookRow v in await srcMigrate.allVideoBooks())
          ?v.videoPath,
      ];
      final List<String> videoPaths = <String>[
        for (final StoredPath path in storedVideoPaths)
          _localPathOrEmptyIn(liveMapper, path),
      ];
      final List<EpubBookMeta> books = await srcMigrate.getEpubBookMetas();
      final _OverwriteSnapshotReachability reachable =
          await _overwriteSnapshotReachability(
            extractDirs: <String>[
              for (final EpubBookMeta b in books)
                _localPathOrEmptyIn(liveMapper, b.extractDir),
            ],
            videoPaths: videoPaths,
          );
      for (int i = 0; i < videoPaths.length; i++) {
        if (reachable.videos[i]) reachableVideos.add(storedVideoPaths[i]);
      }
      for (int i = 0; i < books.length; i++) {
        if (!reachable.bookFiles[i]) booksWithoutFiles.add(books[i].bookKey);
      }
    } on Object {
      await srcMigrate.close();
      rethrow;
    }

    // 迁好的备份库连接一直开到合并结束，包成只读视图交给引擎（[BackupMergeSource]）。
    try {
      final File currentDb = File(dbPath);
      if (currentDb.existsSync()) await copyFileToDisk(currentDb, bakPath);
      await sidecar.writeAsString(
        jsonEncode(<String, dynamic>{
          'mode': 'merge',
          'mergeSrc': mergeSrcPath,
        }),
      );

      final FushiDatabase db = FushiDatabase.open(
        dbDirectory,
        access: _backupAccess,
        hostContext: AppDatabaseHostContexts.live,
      );
      try {
        final String safeSrc = mergeSrcPath
            .replaceAll(r'\', '/')
            .replaceAll("'", "''");
        await db.customStatement("ATTACH DATABASE '$safeSrc' AS mergesrc");
        try {
          await BackupMergeEngine(
            BackupMergeTarget(db),
            source: BackupMergeSource(srcMigrate),
            carriedVideoSourcePaths: reachableVideos,
            enabledCategoryNames: overwriteSnapshotCategories
                .map((BackupCategory c) => c.name)
                .toSet(),
            fillMissingOnly: true,
            excludedBookKeys: booksWithoutFiles,
          ).merge();
        } finally {
          await db.customStatement('DETACH DATABASE mergesrc');
        }
        await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
      } finally {
        await db.close();
      }
    } finally {
      await srcMigrate.close();
    }

    await _safeDelete(mergeSrcPath);
    await _safeDelete('$mergeSrcPath-wal');
    await _safeDelete('$mergeSrcPath-shm');
    await _safeDelete(bakPath);
    await _safeDelete(sidecar.path);
  }

  /// 把备份 zip [zipPath] 里的主库条目流式解到 [destPath]（还原点页对定时备份做「补回缺少的
  /// 内容」时先解出主库，再交给 [previewOverwriteSnapshot] / [mergeFromOverwriteSnapshot]）。
  /// 包里没有主库条目抛 [StateError]。
  static Future<void> extractBackupDatabase({
    required String zipPath,
    required String destPath,
  }) async {
    final InputFileStream input = InputFileStream(zipPath);
    String? entryName;
    try {
      entryName = _findDbEntry(ZipDecoder().decodeBuffer(input))?.name;
    } finally {
      await input.close();
    }
    if (entryName == null) throw StateError('No $_dbName in backup archive');
    await _safeDelete(destPath);
    await _extractEntriesStreaming(
      zipPath: zipPath,
      entries: <MapEntry<String, String>>[
        MapEntry<String, String>(entryName, destPath),
      ],
    );
  }

  /// MERGE a backup into the current database instead of overwriting it
  /// (TODO-888). The device keeps everything it has; the backup only ADDS what
  /// is missing and MAX-unions statistics, so re-importing the same backup is
  /// idempotent. Unlike [restoreBackup] this NEVER touches the destructive
  /// overwrite path (`writeAsBytes`) or the two-phase tree swap; content trees
  /// are restored copy-if-absent (existing files are never replaced or deleted).
  ///
  /// The caller must close the app's DB first (same contract as
  /// [restoreBackup]); this opens its own connections. Crash safety: the
  /// whole row merge is ONE [FushiDatabase.transaction] (rolled back on any
  /// failure) plus a `pre-merge.bak` snapshot for manual recovery, and a
  /// `mode:'merge'` sidecar so [recoverPendingRestore] cleans up temp files.
  ///
  /// 复习（G11-4）：主库合并提交之后，把备份的复习数据逐份落进本机新代库（[mergeSrsIntoLocal]）。并入另一个复习库、
  /// 记下新的旧 profile 标识 / 设备公钥要用户确认：[srsConfirmed] 为假时这样的那一份不落、本机不动，回包里记成
  /// [SrsBackupMergeAction.declined]。本机复习库状态不对时在动任何文件之前抛 [SrsRestoreBlockedException]。
  ///
  /// [onSourceMigrated]：包内库已迁到**当前** schema、还没 ATTACH 合并时，以那份副本的路径同步回调一次（回调返回后
  /// 副本才被合并、最后删掉，回调里只许只读）。合并的输入是这份副本而不是包里原样的库：迁移会删行、搬表（如 v183
  /// 把漫画的 `reader_positions` 行搬进章状态），按导出时 schema 数出来的行数不能当合并后的下限，要核对「合并有没有
  /// 丢行」的调用方（同机换包名迁移）从这里数。
  ///
  /// 在换库的唯一入口 [runDatabaseSwap] 里做（同 [restoreBackup]）：合并前要拍整库的
  /// `pre-merge.bak`、可能换掉复习库，别的进程不能同时开着库写。
  static Future<List<SrsBackupMergeResult>> mergeRestoreBackup({
    required String dbDirectory,
    required String zipPath,
    Set<BackupCategory>? categories,
    void Function(double progress)? onProgress,
    bool adoptSourcePreferences = false,
    bool mergePortableSettings = false,
    bool srsConfirmed = false,
    void Function(String migratedSourceDbPath)? onSourceMigrated,
  }) => runDatabaseSwap<List<SrsBackupMergeResult>>(
    dbDirectory,
    (_) => _mergeRestoreBackupSwapped(
      dbDirectory: dbDirectory,
      zipPath: zipPath,
      categories: categories,
      onProgress: onProgress,
      adoptSourcePreferences: adoptSourcePreferences,
      mergePortableSettings: mergePortableSettings,
      srsConfirmed: srsConfirmed,
      onSourceMigrated: onSourceMigrated,
    ),
  );

  /// [mergeRestoreBackup] 的本体（持着换库租约）。
  static Future<List<SrsBackupMergeResult>> _mergeRestoreBackupSwapped({
    required String dbDirectory,
    required String zipPath,
    required Set<BackupCategory>? categories,
    required void Function(double progress)? onProgress,
    required bool adoptSourcePreferences,
    required bool mergePortableSettings,
    required bool srsConfirmed,
    required void Function(String migratedSourceDbPath)? onSourceMigrated,
  }) async {
    // Per-category merge selection (import dialog, merge mode). null = merge
    // every category (legacy full merge). Gates BOTH the DB row merge (via the
    // engine) AND the content-tree copies below, so an unticked category adds
    // nothing — neither rows nor files.
    bool wants(BackupCategory c) =>
        categories == null || categories.contains(c);
    final Set<String>? enabledCategoryNames = categories
        ?.map((BackupCategory c) => c.name)
        .toSet();
    final String dbPath = AppStorageArea.mainDatabase.pathUnder(dbDirectory);
    // 内容树 copy-if-absent 落回各自的区域目录（[BackupArchiveTree]），调用方不传内容根。
    final StorageRootTable treeRoots = backupTreeRoots(dbDirectory);
    final String? dictionaryResourceDirectory = BackupArchiveTree.dictionaries
        .directoryIn(treeRoots);
    final String? booksRootDirectory = BackupArchiveTree.books.directoryIn(
      treeRoots,
    );
    final String? audiobooksRootDirectory = BackupArchiveTree.audiobooks
        .directoryIn(treeRoots);
    final String? fontsRootDirectory = BackupArchiveTree.fonts.directoryIn(
      treeRoots,
    );
    final String? videosRootDirectory = BackupArchiveTree.videos.directoryIn(
      treeRoots,
    );
    final String? gameCoversRootDirectory = BackupArchiveTree.gameCovers
        .directoryIn(treeRoots);
    final String mergeSrcPath = AppStorageArea.mergeSourceDatabase.pathUnder(
      dbDirectory,
    );
    final String mergeSrcSrsPath = AppStorageArea.mergeSourceSrsDatabase
        .pathUnder(dbDirectory);
    final String bakPath = AppStorageArea.preMergeSnapshot.pathUnder(
      dbDirectory,
    );
    final File sidecar = File(
      AppStorageArea.mergePendingMarker.pathUnder(dbDirectory),
    );

    final InputFileStream input = InputFileStream(zipPath);
    try {
      final Archive archive = ZipDecoder().decodeBuffer(input);
      final ArchiveFile? dbFile = _findDbEntry(archive);
      if (dbFile == null) throw StateError('No $_dbName in backup archive');

      // 最低 schema 门槛：先于解压 / 迁移 / 快照 / 合并拒绝（第 2 步开 merge-src
      // 时 onUpgrade 也会拒绝，这里提前判定省掉一次整库解压，且失败面更干净）。
      await _checkArchivedDbSchemaSupported(
        zipPath: zipPath,
        dbFile: dbFile,
        probePath: AppStorageArea.mergeSourceSchemaProbe.pathUnder(dbDirectory),
      );

      // TODO-1183: determinate progress across every streamed byte.
      final void Function(int deltaBytes) reportBytes = _archiveByteProgress(
        archive,
        onProgress,
      );

      final BackupMeta? meta = _readBackupMeta(archive);
      // 格式比本版新的包在动任何文件之前拒绝（第 3 批设计 §4.1）。
      meta?.checkFormatSupported();
      // 复习：清单坏 / 来自更新版本在动任何文件之前拒绝。本机复习库能不能接受合并要等知道备份里**真有**复习数据
      // 之后才判（第 2b 步），与覆盖还原同一口径：只勾了「复习」、备份里却没有复习数据时不因本机没迁移而拒绝。
      final bool mayCarrySrs =
          wants(BackupCategory.srs) &&
          !(meta?.excludedCategories.contains(BackupCategory.srs.name) ??
              false);
      if (mayCarrySrs) {
        final ArchiveFile? m = archive.findFile(kSrsBackupManifestEntry);
        if (m != null) SrsBackupBundleManifest.parse(m.content as List<int>);
      }
      final List<_LocalAudioRestore> localAudioPlan =
          wants(BackupCategory.localAudio)
          ? await _planLocalAudioRestore(archive, dbDirectory, overwrite: false)
          : const <_LocalAudioRestore>[];

      // 1) Extract the backup DB to a sibling temp file (NEVER overwrite the
      //    live DB). Drop any stale merge-src/-wal/-shm from a prior crash.
      await _safeDelete(mergeSrcPath);
      await _safeDelete('$mergeSrcPath-wal');
      await _safeDelete('$mergeSrcPath-shm');
      await _deleteSrsDbFiles(mergeSrcSrsPath);
      await _extractEntriesStreaming(
        zipPath: zipPath,
        entries: <MapEntry<String, String>>[
          MapEntry<String, String>(dbFile.name, mergeSrcPath),
        ],
        onBytes: reportBytes,
      );

      // 2) Migrate the backup DB up to the current schema so its columns align
      //    with the live DB for the ATTACH-based row merge (its schemaVersion
      //    is <= current — validated by the caller; a format-1 backup's paths
      //    become logical paths against the SOURCE device's roots here), then
      //    re-key its `fushi-src://` values onto this device's media sources:
      //    the engine inserts path values verbatim (BUG-5392 class).
      _BackupBlobPaths blobPaths;
      try {
        blobPaths = await _migrateBackupBlob(
          dbPath: mergeSrcPath,
          meta: meta,
          archive: archive,
          supportDirectory: dbDirectory,
        );
        blobPaths = await _alignBlobSourcePathsWithLive(
          mergeSrcPath,
          blobPaths,
          await _LiveRoots.read(dbDirectory, treeRoots),
        );
      } on Object {
        await _deleteDbFileSet(mergeSrcPath);
        rethrow;
      }
      // 迁好的包内库开着一直到主库合并结束，包成只读视图交给引擎（[BackupMergeSource]）。
      // 包内库一律按包里记录的源设备根开（上面已迁过，再开是空操作）。
      final FushiDatabase srcMigrate = FushiDatabase.openFile(
        mergeSrcPath,
        access: _backupAccess,
        hostContext: _backupBlobContext(
          meta?.sourceRoots ?? StorageRootTable.none,
        ),
      );

      // 2b) 复习：解出备份里的复习数据（新形态清单 / 协议 3 `srs.db` / 主库老表里有数据的 profile；都没有 = null，
      //     不打开本机复习库），有才要求本机复习库能接受合并（[_checkSrsLibraryRestorable]）。都在快照 / 改主库之前：
      //     失败时删掉刚解出的临时备份主库，本机什么都没动。
      final _SrsRestoreUnits? srsUnits;
      try {
        onSourceMigrated?.call(mergeSrcPath);
        srsUnits = mayCarrySrs
            ? await _prepareSrsRestoreUnits(
                zipPath: zipPath,
                archive: archive,
                dbFile: dbFile,
                meta: meta,
                backupDbPath: mergeSrcPath,
                onBytes: reportBytes,
              )
            : null;
        if (srsUnits != null) {
          try {
            await _checkSrsLibraryRestorable(dbDirectory);
          } on Object {
            await srsUnits.dispose();
            rethrow;
          }
        }
      } on Object {
        await srcMigrate.close();
        await _safeDelete(mergeSrcPath);
        await _safeDelete('$mergeSrcPath-wal');
        await _safeDelete('$mergeSrcPath-shm');
        rethrow;
      }

      List<SrsBackupMergeResult> srsResults = const <SrsBackupMergeResult>[];
      try {
        try {
          // 3) Snapshot the live DB for manual recovery + drop the crash-cleanup
          //    sidecar BEFORE mutating the live DB.
          final File currentDb = File(dbPath);
          if (currentDb.existsSync()) {
            await copyFileToDisk(currentDb, bakPath);
          }
          await sidecar.writeAsString(
            jsonEncode(<String, dynamic>{
              'mode': 'merge',
              'mergeSrc': mergeSrcPath,
            }),
          );

          // 4) Open the live DB, ATTACH the backup, run the whole row merge in one
          //    transaction (rolled back on any failure -> DB unchanged).
          final FushiDatabase db = FushiDatabase.open(
            dbDirectory,
            access: _backupAccess,
            hostContext: AppDatabaseHostContexts.live,
          );
          try {
            final String safeSrc = mergeSrcPath
                .replaceAll(r'\', '/')
                .replaceAll("'", "''");
            await db.customStatement("ATTACH DATABASE '$safeSrc' AS mergesrc");
            try {
              // TODO-1261: only import video rows whose file travelled (or streaming
              // URLs) so a backup never lands a dead "empty video" shell. The carried
              // set is the exact video files packed by export.
              await BackupMergeEngine(
                BackupMergeTarget(db),
                source: BackupMergeSource(srcMigrate),
                carriedVideoSourcePaths: blobPaths.packedVideos,
                enabledCategoryNames: enabledCategoryNames,
                adoptSourcePreferences: adoptSourcePreferences,
                mergePortableSettings: mergePortableSettings,
              ).merge();
            } finally {
              await db.customStatement('DETACH DATABASE mergesrc');
            }
            await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
          } finally {
            await db.close();
          }
        } finally {
          await srcMigrate.close();
        }

        // 4b) 复习：主库提交之后逐份落进本机新代库（内核命令，各自一个写事务；幂等，中途失败重跑即收敛）。备份不带
        //     复习数据时不打开本机复习库（复习从没用过的设备不凭空建库）。
        if (srsUnits != null) {
          final SrsCore core = await SrsCore.openInBackground(dbDirectory);
          final FushiDatabase sdb = FushiDatabase.open(
            dbDirectory,
            access: _backupAccess,
            hostContext: AppDatabaseHostContexts.live,
          );
          try {
            srsResults = await mergeSrsIntoLocal(
              db: sdb,
              localSrs: core,
              units: srsUnits.units,
              confirmed: srsConfirmed,
            );
          } finally {
            await sdb.close();
            await core.close();
          }
        }
      } finally {
        await srsUnits?.dispose();
      }

      // 5) Restore content trees COPY-IF-ABSENT (never delete/replace existing
      //    files — the device's own library must stay intact). Each tree is
      //    gated by its category so an unticked category copies no files (its
      //    rows were likewise skipped by the engine above).
      if (dictionaryResourceDirectory != null &&
          wants(BackupCategory.dictionary)) {
        await _copyTreeIfAbsent(
          zipPath,
          archive,
          _dictionaryResourcesPrefix,
          dictionaryResourceDirectory,
          onBytes: reportBytes,
        );
      }
      if (booksRootDirectory != null && wants(BackupCategory.books)) {
        await _copyTreeIfAbsent(
          zipPath,
          archive,
          archiveBooksPrefix(archive),
          booksRootDirectory,
          onBytes: reportBytes,
        );
      }
      if (audiobooksRootDirectory != null && wants(BackupCategory.audiobooks)) {
        await _copyTreeIfAbsent(
          zipPath,
          archive,
          _audiobooksPrefix,
          audiobooksRootDirectory,
          onBytes: reportBytes,
        );
      }
      if (fontsRootDirectory != null && wants(BackupCategory.fonts)) {
        await _copyTreeIfAbsent(
          zipPath,
          archive,
          _fontsPrefix,
          fontsRootDirectory,
          onBytes: reportBytes,
        );
      }
      if (videosRootDirectory != null && wants(BackupCategory.videos)) {
        await _copyTreeIfAbsent(
          zipPath,
          archive,
          _videosPrefix,
          videosRootDirectory,
          onBytes: reportBytes,
        );
      }
      if (gameCoversRootDirectory != null && wants(BackupCategory.games)) {
        await _copyTreeIfAbsent(
          zipPath,
          archive,
          _gameCoversPrefix,
          gameCoversRootDirectory,
          onBytes: reportBytes,
        );
      }
      // 复习媒体按文件名取并集：文件名 = 内容 sha1，同名必同内容，本机已有的跳过。
      // 落在支持目录（= [dbDirectory]）下，与 [SrsMediaStore.directoryFor] 同一规则。
      if (wants(BackupCategory.srs)) {
        await _copyTreeIfAbsent(
          zipPath,
          archive,
          _srsMediaPrefix,
          BackupArchiveTree.srsMedia.directoryIn(treeRoots)!,
          onBytes: reportBytes,
        );
      }
      // 本机能用的发音库保留；没有的、坏掉的由包里那份补上。
      await _restoreLocalAudio(
        zipPath,
        localAudioPlan,
        dbDirectory,
        onBytes: reportBytes,
      );

      // 6) 合并进来的行是逻辑路径，整树内容原样就能解析；随包散文件（导入视频、下载根
      //    漫画）落点与原值不同，改引用它们的值（第 3 批设计 §4.1）。
      final String? downloadMangaRoot = wants(BackupCategory.books)
          ? await _restoreDownloadManga(
              zipPath: zipPath,
              archive: archive,
              onBytes: reportBytes,
            )
          : null;
      await _relocatePackedPaths(
        dbDirectory: dbDirectory,
        hostRoots: treeRoots,
        packed: blobPaths.packed,
        targets: <String, String>{
          if (wants(BackupCategory.videos)) _videosPrefix: ?videosRootDirectory,
          _downloadMangaPrefix: ?downloadMangaRoot,
        },
      );

      // 7) Success: drop the merge-src temp, the bak, and the sidecar.
      await _safeDelete(mergeSrcPath);
      await _safeDelete('$mergeSrcPath-wal');
      await _safeDelete('$mergeSrcPath-shm');
      await _deleteSrsDbFiles(mergeSrcSrsPath);
      await _safeDelete(bakPath);
      await _safeDelete(sidecar.path);
      return srsResults;
    } finally {
      await input.close();
    }
  }

  /// 本机主库此刻的 profile（覆盖还原在主库换掉之前读：档案留本机时复习数据按它们对上）。
  static Future<List<SrsLocalProfile>> _currentProfiles(
    String dbDirectory,
  ) async {
    final FushiDatabase db = FushiDatabase.open(
      dbDirectory,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      return await srsLocalProfilesOf(db);
    } finally {
      await db.close();
    }
  }

  /// Read-only estimate of what a MERGE import of [zipPath] would change on this
  /// device, for the import confirm dialog (TODO-1195 part B). Extracts ONLY the
  /// backup's main-DB entry to a temp file, migrates it to the current schema,
  /// ATTACHes it to the still-open [liveDb] and runs [BackupMergeEngine.preview]
  /// (no mutation, no transaction), then detaches and cleans up. Best-effort:
  /// any failure returns null so the caller shows a generic dialog and the
  /// import is never blocked by a preview problem. The content trees are NOT
  /// extracted (only row counts matter), so this stays cheap even for a
  /// multi-GB backup.
  static Future<BackupMergePreview?> previewMergeRestore({
    required FushiDatabase liveDb,
    required String dbDirectory,
    required String zipPath,
  }) async {
    final String tmpSrc = AppStorageArea.mergePreviewSourceDatabase.pathUnder(
      dbDirectory,
    );
    try {
      final InputFileStream input = InputFileStream(zipPath);
      final Archive archive;
      final BackupMeta? meta;
      try {
        archive = ZipDecoder().decodeBuffer(input);
        // archive 3.x 的条目内容是惰性读取的：关流之后再读 meta 条目，超出 InputFileStream
        // 首个 1MB 缓冲的部分会读出负长度 / 乱码（v117 起空库就超过 1MB，这里随时会踩到），
        // 所以 meta 必须在关流之前读。
        // TODO-1261: the merge only materialises REACHABLE video rows (streaming
        // or a local file the backup carried), so the preview must count with the
        // same predicate. The carried set is the packed video files.
        meta = _readBackupMeta(archive);
      } finally {
        await input.close();
      }
      // 格式比本版新的包不预览（与恢复 / 合并同一道门，第 3 批设计 §4.1）：按本版的格式读出的
      // 计数没有意义。抛出后按本方法的约定返回 null。
      meta?.checkFormatSupported();
      final ArchiveFile? dbFile = _findDbEntry(archive);
      if (dbFile == null) return null;

      await _safeDelete(tmpSrc);
      await _safeDelete('$tmpSrc-wal');
      await _safeDelete('$tmpSrc-shm');
      await _extractEntriesStreaming(
        zipPath: zipPath,
        entries: <MapEntry<String, String>>[
          MapEntry<String, String>(dbFile.name, tmpSrc),
        ],
      );

      // Migrate the extracted DB up to the current schema so its columns align
      // for the ATTACH-based COUNT queries (same contract as the real merge,
      // including the `fushi-src://` re-key onto this device's sources).
      final _BackupBlobPaths blobPaths = await _alignBlobSourcePathsWithLive(
        tmpSrc,
        await _migrateBackupBlob(
          dbPath: tmpSrc,
          meta: meta,
          archive: archive,
          supportDirectory: dbDirectory,
        ),
        await _LiveRoots.of(liveDb, backupTreeRoots(dbDirectory)),
      );
      final Set<StoredPath> carriedVideoSourcePaths = blobPaths.packedVideos;
      await _safeDelete('$tmpSrc-wal');
      await _safeDelete('$tmpSrc-shm');

      final String safeSrc = tmpSrc.replaceAll(r'\', '/').replaceAll("'", "''");
      await liveDb.customStatement("ATTACH DATABASE '$safeSrc' AS previewsrc");
      try {
        // 预览只拿本库的只读面：不落库由类型保证（[BackupMergePreviewer]）。
        return await BackupMergePreviewer(
          BackupMergeReader(liveDb),
          srcAlias: 'previewsrc',
          carriedVideoSourcePaths: carriedVideoSourcePaths,
        ).preview();
      } finally {
        await liveDb.customStatement('DETACH DATABASE previewsrc');
      }
    } on NativeLibraryUnavailableError {
      // 原生 zlib 加载失败原样上抛，不退回通用确认框（BUG-5813 复审）。其余兜底待收窄成
      // `on Exception`（BUG-5816）。
      rethrow;
    } catch (e, st) {
      // Never block the import on a preview failure — fall back to a generic
      // confirm dialog.
      debugPrint('BackupRestoreService.previewMergeRestore failed: $e\n$st');
      return null;
    } finally {
      await _safeDelete(tmpSrc);
      await _safeDelete('$tmpSrc-wal');
      await _safeDelete('$tmpSrc-shm');
    }
  }

  /// 恢复在线漫画书目录（[_downloadMangaPrefix]）到**本机**当前下载根的 manga 域，
  /// 返回落点目录；归档里没有这个前缀时零 IO 返回 null（旧备份 / 没有在线漫画）。
  ///
  /// 两种导入模式都用 copy-if-absent：下载根里可能有本机自己下的、备份里没有的漫画，整树
  /// 替换会把它们删掉。引用这些书目录的值由调用方经 [_relocatePackedPaths] 改到落点
  /// （随包散文件，[BackupMeta.externalFiles]），这里不碰库。
  static Future<String?> _restoreDownloadManga({
    required String zipPath,
    required Archive archive,
    void Function(int deltaBytes)? onBytes,
  }) async {
    if (!archive.files.any(
      (ArchiveFile f) => slashPathUnder(_downloadMangaPrefix, f.name) != null,
    )) {
      return null;
    }
    final String mangaRoot = (await DownloadRoot.current()).mangaRoot;
    await _copyTreeIfAbsent(
      zipPath,
      archive,
      _downloadMangaPrefix,
      mangaRoot,
      onBytes: onBytes,
    );
    return mangaRoot;
  }

  /// 删掉一个 SQLite 库文件连同 `-wal` / `-shm`（暂存 / 临时副本）。
  static Future<void> _deleteDbFileSet(String dbPath) async {
    await _safeDelete(dbPath);
    await _safeDelete('$dbPath-wal');
    await _safeDelete('$dbPath-shm');
  }

  /// Copies every file under `<prefix>/` in [archive] into [targetRootPath],
  /// SKIPPING any whose destination already exists (the merge-import invariant:
  /// never delete or overwrite the device's own content). Reuses the same path
  /// traversal safety checks as the overwrite path's [_buildTreeReapplyPlan].
  ///
  /// 本机那份比包里的短时再看一步：它若正好是包里内容的开头一段，就是以前直接解到最终路径、
  /// 中途被杀留下的半截文件，不是本机自己的内容，换成完整的那份（[_repairTornCopy]）。
  static Future<void> _copyTreeIfAbsent(
    String zipPath,
    Archive archive,
    String prefix,
    String targetRootPath, {
    void Function(int deltaBytes)? onBytes,
  }) async {
    final List<MapEntry<ArchiveFile, String>> plan = _buildTreeReapplyPlan(
      archive: archive,
      prefix: prefix,
      targetRootPath: targetRootPath,
    );
    final List<MapEntry<String, String>> toWrite = <MapEntry<String, String>>[];
    final List<MapEntry<String, String>> maybeTorn =
        <MapEntry<String, String>>[];
    for (final MapEntry<ArchiveFile, String> entry in plan) {
      final FileStat existing = await FileStat.stat(entry.value);
      if (existing.type == FileSystemEntityType.notFound) {
        toWrite.add(MapEntry<String, String>(entry.key.name, entry.value));
      } else if (existing.type == FileSystemEntityType.file &&
          existing.size < entry.key.size) {
        maybeTorn.add(MapEntry<String, String>(entry.key.name, entry.value));
      }
    }
    await _extractEntriesStreaming(
      zipPath: zipPath,
      entries: toWrite,
      repairIfTorn: maybeTorn,
      onBytes: onBytes,
    );
  }

  /// Cleans up a crashed/finished MERGE import's temp files (TODO-888). Returns
  /// true when a merge sidecar was present (and was handled), false otherwise.
  /// The DB itself is untouched: the merge transaction is all-or-nothing, so the
  /// live DB is already consistent regardless of when a crash happened.
  static Future<bool> _recoverMergeRestore(String dbDirectory) async {
    final File sidecar = File(
      AppStorageArea.mergePendingMarker.pathUnder(dbDirectory),
    );
    if (!sidecar.existsSync()) return false;
    await _clearLocalAudioStaging(dbDirectory);
    // 标记只用来找额外的暂存库；读不懂（坏 JSON / 不是对象）就只清固定位置的那些。
    try {
      if (jsonDecode(await sidecar.readAsString()) case <String, Object?>{
        'mergeSrc': final String mergeSrc,
      }) {
        await _safeDelete(mergeSrc);
        await _safeDelete('$mergeSrc-wal');
        await _safeDelete('$mergeSrc-shm');
      }
    } on Exception catch (e, st) {
      debugPrint('BackupRestoreService.recoverMergeRestore failed: $e\n$st');
    }
    await _safeDelete(
      AppStorageArea.mergeSourceDatabase.pathUnder(dbDirectory),
    );
    await _safeDelete(
      '${AppStorageArea.mergeSourceDatabase.pathUnder(dbDirectory)}-wal',
    );
    await _safeDelete(
      '${AppStorageArea.mergeSourceDatabase.pathUnder(dbDirectory)}-shm',
    );
    await _deleteSrsDbFiles(
      AppStorageArea.mergeSourceSrsDatabase.pathUnder(dbDirectory),
    );
    await _safeDelete(AppStorageArea.preMergeSnapshot.pathUnder(dbDirectory));
    await _safeDelete(sidecar.path);
    return true;
  }

  /// 只在没有待处理覆盖标记时清理。暂存复习库只包含本次导入生成的副本，
  /// 不触及活库、回退副本和旧协议留存的文件。
  static Future<void> _cleanRestoreStaging(String dbDirectory) async {
    await _deleteDbFileSet(
      AppStorageArea.restoreSourceDatabase.pathUnder(dbDirectory),
    );
    await _deleteDbFileSet(
      AppStorageArea.restoreLocalLayer.pathUnder(dbDirectory),
    );
    await _discardStagedSrsLibrary(dbDirectory);
    await _clearLocalAudioStaging(dbDirectory);
  }

  /// 覆盖导入没走到提交点（暂存主库还在 = 主库 rename 没发生）的收尾：先撤标记、后清暂存，
  /// 即使清到一半再次退出，也绝不会把这个复习计划重放到旧主库；换库前快照
  /// （[AppStorageArea.preRestoreSnapshot]，整份主库的拷贝）一并删掉——没提交时活库就是本机库，
  /// 快照已没有用途。导入的 finally、下一次导入之前与启动恢复共用这一处。
  /// 返回 false = 现场不是「未提交」（没有暂存主库），什么都没动。
  static Future<bool> _abandonUncommittedRestore(String dbDirectory) async {
    if (!File(
      AppStorageArea.restoreSourceDatabase.pathUnder(dbDirectory),
    ).existsSync()) {
      return false;
    }
    final File sidecar = File(
      AppStorageArea.restorePendingMarker.pathUnder(dbDirectory),
    );
    if (sidecar.existsSync()) await sidecar.delete();
    await _cleanRestoreStaging(dbDirectory);
    await _deleteDbFileSet(
      AppStorageArea.preRestoreSnapshot.pathUnder(dbDirectory),
    );
    return true;
  }

  /// Finish a pending import at startup, before any sync code reads prefs.
  /// Handles both: (a) re-applying device-local sync prefs if a full-restore
  /// import crashed mid-way; (b) restoring this device's settings layer for a
  /// keep-settings import. No-op when no sidecar is present.
  static Future<void> recoverPendingRestore(String dbDirectory) async {
    // 正常启动不要为清理不存在的暂存文件驱逐仍在使用数据库的辅助进程。
    // 这里只作快筛，排他锁内重新判定。若快筛后另一个进程换库崩溃，
    // DatabaseOpenLock 会在持共享锁时拒绝开库。
    bool hasFiles(AppStorageArea area) {
      final String path = area.pathUnder(dbDirectory);
      return File(path).existsSync() ||
          File('$path-wal').existsSync() ||
          File('$path-shm').existsSync();
    }

    if (!File(
          AppStorageArea.restorePendingMarker.pathUnder(dbDirectory),
        ).existsSync() &&
        !File(
          AppStorageArea.mergePendingMarker.pathUnder(dbDirectory),
        ).existsSync() &&
        !hasFiles(AppStorageArea.restoreSourceDatabase) &&
        !hasFiles(AppStorageArea.restoreLocalLayer) &&
        !Directory(_srsStagedDir(dbDirectory)).existsSync()) {
      return;
    }
    await runDatabaseSwap<void>(
      dbDirectory,
      (DatabaseSwapLease lease) =>
          _recoverPendingRestoreLocked(lease.dbDirectory),
    );
  }

  static Future<void> _recoverPendingRestoreLocked(String dbDirectory) async {
    // 合并与覆盖有独立标记，清完合并残留后仍要处理覆盖现场。
    await _recoverMergeRestore(dbDirectory);
    final File sidecar = File(
      AppStorageArea.restorePendingMarker.pathUnder(dbDirectory),
    );
    final String localLayerPath = AppStorageArea.restoreLocalLayer.pathUnder(
      dbDirectory,
    );
    if (await _abandonUncommittedRestore(dbDirectory)) return;
    if (!sidecar.existsSync()) {
      await _cleanRestoreStaging(dbDirectory);
      return;
    }
    final String bakPath = AppStorageArea.preRestoreSnapshot.pathUnder(
      dbDirectory,
    );
    // 失败分两类（与 v183 宿主步骤同一口径，设计 §2.5）：
    // - 库 / 文件系统故障（`Exception`：SQLite 错误、IO 错误）可重来：标记、bak 都留着，
    //   下次启动重放同一组幂等操作。
    // - 确定性的契约违背（`Error`：bak 里有指向不存在来源的 `fushi-src://`
    //   [_sourcePathTranslator] 等）重来也一样：
    //   不吞、原样上抛，宿主中止这次启动并留下错误，标记与 bak 原样留着等修复——按可重来处理
    //   只会让每次启动都静默卡在同一处，后面的设置回灌与复习库收尾永远不跑。
    //
    // 已换库：回灌副本按「bak + 此刻主库的来源」重做，不沿用内联路径留下的那份。
    // bak 不在时没有可回灌的东西，下面各步按「副本不在」记日志。
    if (File(bakPath).existsSync()) {
      try {
        final _LiveRoots incoming = await _LiveRoots.read(
          dbDirectory,
          backupTreeRoots(dbDirectory),
        );
        await _prepareLocalLayer(
          sourcePath: bakPath,
          localLayerPath: localLayerPath,
          hostRoots: incoming.hostRoots,
          incomingSources: incoming.defined.sources,
        );
      } on Exception catch (e, st) {
        debugPrint(
          'BackupRestoreService.recoverPendingRestore: restore-local copy '
          'could not be prepared; retaining sidecar and pre-restore.bak: '
          '$e\n$st',
        );
        return;
      }
    }
    final String raw;
    try {
      raw = await sidecar.readAsString();
    } on FileSystemException catch (e, st) {
      debugPrint(
        'BackupRestoreService.recoverPendingRestore: sidecar unreadable; '
        'retaining it: $e\n$st',
      );
      return;
    }
    // 标记读不懂（不是 JSON 对象、字段类型不对）：它描述不了设置 / 偏好 / 复习库要怎么处置，
    // 这几步跳过、标记丢掉，bak 原样留作覆盖前快照（用户可从快照补回）。设备本地表的回灌只看
    // `preserveDeviceLocalTables` 这一个布尔，它单独能读出来就照做
    // （[_PendingRestoreMarker.readPreserveDeviceLocalTables]）：别的字段坏了，不连累已经能
    // 确定的回灌。
    final _PendingRestoreMarker? marker = _PendingRestoreMarker.parse(raw);
    final bool preserveDeviceLocalTables =
        marker?.preserveDeviceLocalTables ??
        _PendingRestoreMarker.readPreserveDeviceLocalTables(raw);
    if (marker == null) {
      debugPrint(
        'BackupRestoreService.recoverPendingRestore: corrupt sidecar dropped '
        '(device-local tables replayed: $preserveDeviceLocalTables)',
      );
    } else {
      try {
        if (marker.settingsMode) {
          await _reapplySettingsLayer(dbDirectory, localLayerPath);
        } else {
          // 'prefs' mode, or a legacy bare-map sidecar (no 'mode' field).
          // TODO-1193: preserve the LOCAL settings/profiles layer from bak first
          // (a settings/profiles-excluded backup crashed mid-import), then
          // re-apply device-local sync config — same order as the inline path.
          if (marker.preserveSettings || marker.preserveProfiles) {
            await _reapplyExcludedSettingsLayers(
              dbDirectory,
              localLayerPath,
              reapplySettings: marker.preserveSettings,
              reapplyProfiles: marker.preserveProfiles,
            );
          }
          if (marker.prefs.isNotEmpty) {
            await _applyPreservedConfig(dbDirectory, marker.prefs);
          }
          await _clearInstallScopedPrefs(dbDirectory);
        }
        // 复习库的处置（幂等；见 [_recoverSrsRestorePlan]）。早于一切复习库打开；放在档案层
        // 回灌之后，与内联路径 3d 同序（新建的「（备份）」profile 不被回灌冲掉）。
        await _recoverSrsRestorePlan(dbDirectory, marker.srs);
      } on Exception catch (e, st) {
        debugPrint(
          'BackupRestoreService.recoverPendingRestore failed: $e\n$st',
        );
        return;
      }
    }
    if (preserveDeviceLocalTables) {
      final bool deviceLocalTablesReapplied =
          await _reapplyDeviceLocalTablesFromBak(dbDirectory, localLayerPath);
      if (!deviceLocalTablesReapplied) {
        debugPrint(
          'BackupRestoreService.recoverPendingRestore: retaining sidecar and '
          'pre-restore.bak / restore-local copy because device-local table '
          'replay did not finish.',
        );
        return;
      }
    }
    // 标记是开库屏障。删除失败时保留回灌所需的原始快照，不能提前改名。
    await sidecar.delete();
    await _retainOverwriteSnapshot(dbDirectory, bakPath);
    await _deleteDbFileSet(localLayerPath);
  }

  /// Restores the settings layer (preferences + profiles + bindings) from
  /// [localLayerPath] (this device's pre-import DB with its `fushi-src://` ids
  /// re-keyed onto the imported DB, [_prepareLocalLayer]) into the freshly-imported DB, keeping the backup's content.
  /// Runs at startup, so both DBs are at the current schema → `SELECT *` columns
  /// align. audiobook positions are content and stay from the backup.
  static Future<void> _reapplySettingsLayer(
    String dbDirectory,
    String localLayerPath,
  ) async {
    if (!File(localLayerPath).existsSync()) {
      // bak is the only copy of this device's settings layer (the main DB was
      // already overwritten with the backup). If it's gone we cannot restore —
      // surface it loudly rather than silently dropping the user's settings.
      // (Normal flow restores inline while bak definitely exists; reaching here
      // means a crash + external deletion of bak before the next launch.)
      debugPrint(
        'BackupRestoreService._reapplySettingsLayer: restore-local copy missing '
        '— local settings/profiles could not be preserved on import.',
      );
      return;
    }
    final db = FushiDatabase.open(
      dbDirectory,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      final String safeBak = localLayerPath
          .replaceAll(r'\', '/')
          .replaceAll("'", "''");
      await db.customStatement("ATTACH DATABASE '$safeBak' AS bak");
      await db.transaction(() async {
        // preferences: keep this device's SETTINGS from bak, but let CONTENT
        // prefs (favorites, local-audio / audio-source registry, font registry,
        // 书名改名) follow the imported backup — the
        // same content-vs-settings split as the export strip
        // ([settingsPrefPredicate], derived from the pref-key registry), so the
        // two restore paths stay symmetric. Device-local `sync_*` config is
        // never exported and is matched by the predicate, so it stays restored
        // from bak here (BUG-780).
        await db.customStatement(
          'DELETE FROM preferences WHERE $settingsPrefPredicate',
        );
        await _copyTableByColumnNames(
          db,
          schema: 'bak',
          table: 'preferences',
          where: settingsPrefPredicate,
        );
        // 跟「设置」走的表（制卡映射、逐本播放设置……，[backupTablesFollowing]）：
        // 保留本机设置时一并保留。
        for (final String t in backupTablesFollowing(BackupCategory.settings)) {
          await db.customStatement('DELETE FROM $t');
          await _reapplyTableFromSnapshot(db, schema: 'bak', table: t);
        }
        // profiles before its FK dependents.
        for (final String t in _settingsLayerTables) {
          await db.customStatement('DELETE FROM $t');
          await _reapplyTableFromSnapshot(db, schema: 'bak', table: t);
        }
      });
      await db.customStatement('DETACH DATABASE bak');
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await db.close();
    }
  }

  /// Restores ONLY the excluded settings and/or profiles layers from [localLayerPath]
  /// (this device's pre-import snapshot) into the freshly-overwritten DB, so a
  /// backup that UNTICKED the `settings` / `profiles` category never wipes this
  /// device's settings/profiles to empty (TODO-1193). The exact mirror of the
  /// export strip:
  ///  - [reapplySettings]: the pure-settings preference rows
  ///    ([settingsPrefPredicate]) plus the tables following the `settings`
  ///    category — favorites / content-registry / sync prefs stay from the
  ///    backup (they are content or handled elsewhere).
  ///  - [reapplyProfiles]: the four profile-layer tables (child-first DELETE
  ///    then parent-first INSERT for FK-safety).
  /// Runs while both DBs are at the current schema (bak is a copy of the live
  /// DB); columns are copied by name ([_copyTableByColumnNames]) because the two
  /// files' physical column order can differ. No-op (logged) if bak is gone.
  static Future<void> _reapplyExcludedSettingsLayers(
    String dbDirectory,
    String localLayerPath, {
    required bool reapplySettings,
    required bool reapplyProfiles,
  }) async {
    if (!reapplySettings && !reapplyProfiles) return;
    if (!File(localLayerPath).existsSync()) {
      // bak is the only copy of this device's settings/profiles after the
      // overwrite. Missing it means a crash + external deletion before this ran;
      // surface loudly rather than silently wiping the layer to empty.
      debugPrint(
        'BackupRestoreService._reapplyExcludedSettingsLayers: '
        'restore-local copy missing — local settings/profiles could not be '
        'preserved for a settings/profiles-excluded backup.',
      );
      return;
    }
    final FushiDatabase db = FushiDatabase.open(
      dbDirectory,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      final String safeBak = localLayerPath
          .replaceAll(r'\', '/')
          .replaceAll("'", "''");
      await db.customStatement("ATTACH DATABASE '$safeBak' AS setbak");
      await db.transaction(() async {
        if (reapplySettings) {
          await db.customStatement(
            'DELETE FROM preferences WHERE $settingsPrefPredicate',
          );
          await _copyTableByColumnNames(
            db,
            schema: 'setbak',
            table: 'preferences',
            where: settingsPrefPredicate,
          );
          // 跟「设置」走的表（制卡映射、逐本播放设置……，[backupTablesFollowing]）：
          // 导出侧整表剥离，这里对称回灌。
          for (final String t in backupTablesFollowing(
            BackupCategory.settings,
          )) {
            await db.customStatement('DELETE FROM $t');
            await _reapplyTableFromSnapshot(db, schema: 'setbak', table: t);
          }
        }
        if (reapplyProfiles) {
          // Child-first DELETE so an enforced FK to `profiles` never blocks the
          // wipe; parent-first INSERT ([_settingsLayerTables]) so children land
          // after their profile row.
          for (final String t in _profilesLayerTablesChildFirst) {
            await db.customStatement('DELETE FROM $t');
          }
          for (final String t in _settingsLayerTables) {
            await _reapplyTableFromSnapshot(db, schema: 'setbak', table: t);
          }
        }
      });
      await db.customStatement('DETACH DATABASE setbak');
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await db.close();
    }
  }

  /// Tables holding this device's imported dictionaries. Re-seated from
  /// pre-restore.bak when a backup that carries NO dictionaries is imported in
  /// overwrite mode (BUG-454), so an unselected-dictionary backup never wipes
  /// the device's dictionary library. `dictionary_metadata` is the queryable
  /// dictionary set; `dictionary_history` is its recent-lookup list. Neither is
  /// FK-targeted by content tables, so a wholesale per-table swap is FK-safe.
  static const List<String> _dictionaryLayerTables = <String>[
    'dictionary_metadata',
    'dictionary_history',
  ];

  /// Restores [_dictionaryLayerTables] from [localLayerPath] (this device's pre-import
  /// snapshot) into the freshly-overwritten DB in [dbDirectory]. Runs inline
  /// during import while both DBs are at the current schema (bak is a copy of
  /// the live DB), so `SELECT *` columns align. No-op (logged) if bak is gone.
  static Future<void> _reapplyDictionaryTablesFromBak(
    String dbDirectory,
    String localLayerPath,
  ) async {
    if (!File(localLayerPath).existsSync()) {
      // bak is the only copy of this device's dictionary rows after the
      // overwrite. Missing it means a crash + external deletion before this
      // ran; surface loudly rather than silently dropping the dictionaries.
      debugPrint(
        'BackupRestoreService._reapplyDictionaryTablesFromBak: '
        'restore-local copy missing — local dictionaries could not be '
        'preserved on import.',
      );
      return;
    }
    final FushiDatabase db = FushiDatabase.open(
      dbDirectory,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      final String safeBak = localLayerPath
          .replaceAll(r'\', '/')
          .replaceAll("'", "''");
      await db.customStatement("ATTACH DATABASE '$safeBak' AS dictbak");
      await db.transaction(() async {
        for (final String t in _dictionaryLayerTables) {
          await db.customStatement('DELETE FROM $t');
          await _reapplyTableFromSnapshot(db, schema: 'dictbak', table: t);
        }
      });
      await db.customStatement('DETACH DATABASE dictbak');
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await db.close();
    }
  }

  /// Reads this device's device-local / credential prefs from the restore-local
  /// copy of the pre-import DB ([_prepareLocalLayer]: its `fushi-src://` ids
  /// already re-keyed onto the imported DB) so an import can write them back
  /// afterwards.
  ///
  /// Filters by [BackupService._isDeviceLocalPrefKey] (the [PrefRedactionPolicy]
  /// shape plus the module switches) rather than enumerating
  /// [SyncRepository.deviceLocalPrefKeys]: the policy also matches by prefix and
  /// shape (`media_source_secret_<id>` is one key PER SOURCE ROW and could never
  /// be listed), and — decisively — it is the SAME predicate the export strip
  /// uses. Enumerating a fixed list here while the strip matched by shape is
  /// exactly how the two sides would drift: every key the strip removed but the
  /// list did not name would be deleted from the imported DB and never restored,
  /// silently wiping this device's own SFTP passwords / API keys on import.
  ///
  /// Reads the whole table and keeps what the predicate matches: [dbDirectory]
  /// picks the database, not a key, so the call site cannot see which keys
  /// come back ([rawPrefOpaqueAccess]).
  @rawPrefOpaqueAccess
  static Future<Map<String, String>> _readDeviceLocalPrefs(
    String localLayerPath,
  ) async {
    FushiDatabase? db;
    try {
      db = FushiDatabase.openFile(
        localLayerPath,
        access: _backupAccess,
        hostContext: AppDatabaseHostContexts.localCopy,
      );
      final all = await db.getAllPrefs();
      final out = <String, String>{};
      for (final MapEntry<String, String> entry in all.entries) {
        if (BackupService._isDeviceLocalPrefKey(entry.key)) {
          out[entry.key] = entry.value;
        }
      }
      return out;
    } on Exception catch (e, st) {
      // Current DB unreadable/corrupt: nothing to preserve. Import the backup
      // as-is rather than aborting — a broken local DB shouldn't block restore.
      debugPrint('BackupRestoreService._readDeviceLocalPrefs failed: $e\n$st');
      return const <String, String>{};
    } finally {
      try {
        await db?.close();
      } catch (_) {
        /* db may have failed to open */
      }
    }
  }

  /// Writes the preserved device-local [prefs] into the imported DB, clears the
  /// stale (backup-origin) folder cache so the next sync rebuilds it against the
  /// preserved backend account, then durably flushes.
  static Future<void> _applyPreservedConfig(
    String dbDirectory,
    Map<String, String> prefs,
  ) async {
    final db = FushiDatabase.open(
      dbDirectory,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      await db.setPrefs(prefs);
      // The imported DB carries the BACKUP's folder cache (title → source
      // account folder ids), which is wrong for the preserved local backend.
      // BUG-1576：清**所有**通道那几格（含解耦前的旧全局键）。导入库里带的是备份
      // 来源机的目录布局，对本机保留下来的后端账号一条都不成立。
      await SyncRepository(db).clearAllFolderCaches();
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await db.close();
    }
  }

  /// 导入设置的覆盖恢复（含崩溃恢复重放）收尾：删掉导入库里全部
  /// [SyncRepository.installScopedPrefKeys]，让下次启动按恢复后的数据重新判定。
  ///
  /// 两种值都不能留：外来值是另一台机器（或打包机）的结论；本机旧值依据的是恢复
  /// **前**的数据——新装判成 'srs' 后恢复一份老 Anki 用户的完整备份，留着旧值就会
  /// 把这位老用户的卡送进复习。重判时推荐包回执照旧只认制卡数据信号；用户显式设过
  /// 的 `srs_mining_target` 是普通偏好、随设置恢复，判定只给它兜默认值，不覆盖。
  /// 不导入设置的恢复（设置层整层写回本机）不调本方法，本机判定原样保留。
  static Future<void> _clearInstallScopedPrefs(String dbDirectory) async {
    FushiDatabase? db;
    try {
      db = FushiDatabase.open(
        dbDirectory,
        access: _backupAccess,
        hostContext: AppDatabaseHostContexts.live,
      );
      // 逐键按生效策略判（与导出剔除 [_stripCredentials] 同一写法）：安装级的键族和固定键
      // 一样被清掉，不靠一份只列得出固定键的名单。
      final List<String> keys = (await db.getAllPrefs()).keys
          .where(SyncRepository.installScopedPrefKeys.contains)
          .toList(growable: false);
      if (keys.isNotEmpty) {
        await (db.delete(db.preferences)..where((t) => t.key.isIn(keys))).go();
      }
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } on Exception catch (e, st) {
      // 导入的库打不开（不是 SQLite / 已损坏）：与 [_readDeviceLocalPrefs] 同口径，
      // 不因这一步把整次恢复判失败——那样的库本来就读不出任何偏好。
      debugPrint(
        'BackupRestoreService._clearInstallScopedPrefs failed: $e\n$st',
      );
    } finally {
      try {
        await db?.close();
      } catch (_) {
        /* db may have failed to open */
      }
    }
  }

  static List<ArchiveFile> _dictionaryResourceFiles(Archive archive) {
    return archive.files.where((ArchiveFile file) {
      if (!file.isFile) return false;
      return slashPathUnder(
            _dictionaryResourcesPrefix,
            file.name.replaceAll(r'\', '/'),
          ) !=
          null;
    }).toList();
  }

  static List<MapEntry<ArchiveFile, String>> _buildDictionaryReapplyPlan({
    required Archive archive,
    required String dictionaryResourceDirectory,
  }) {
    final List<MapEntry<ArchiveFile, String>> reapplyPlan =
        <MapEntry<ArchiveFile, String>>[];
    final PathContainment target = PathContainment.local(
      dictionaryResourceDirectory,
    );
    for (final ArchiveFile file in _dictionaryResourceFiles(archive)) {
      final String? targetPath = target.untrustedTarget(
        slashPathUnder(
          _dictionaryResourcesPrefix,
          file.name.replaceAll(r'\', '/'),
        )!,
      );
      if (targetPath == null) {
        throw FormatException('Invalid dictionary resource path: ${file.name}');
      }
      reapplyPlan.add(MapEntry<ArchiveFile, String>(file, targetPath));
    }
    return reapplyPlan;
  }

  static Future<void> _reapplyDictionaryResources({
    required String zipPath,
    required List<MapEntry<ArchiveFile, String>> reapplyPlan,
    required String dictionaryResourceDirectory,
    void Function(int deltaBytes)? onBytes,
  }) async {
    final Directory targetRoot = Directory(dictionaryResourceDirectory);
    // 引擎常驻映射着每本词典的索引与记录文件（key.index / blobs.bin 等，native
    // map_rd）；Windows 上
    // 只要 view 还活着，删资源根一律 ERROR_USER_MAPPED_FILE，整个恢复流程就断在
    // 这一行（BUG-1756）。恢复流程收尾必定重启 app（backupImportRestart），故这里
    // 把引擎清空不需要再装回来。删 + 解压整段在映射释放的作用域里：作用域先等
    // 后台借用（扩展分词）归还，期间排下的引擎装载也推迟到解压完成之后。
    await FushiDicts.withMappingsReleased(() async {
      if (await targetRoot.exists()) {
        await targetRoot.delete(recursive: true);
      }
      await targetRoot.create(recursive: true);
      await _extractEntriesStreaming(
        zipPath: zipPath,
        entries: reapplyPlan
            .map(
              (MapEntry<ArchiveFile, String> e) =>
                  MapEntry<String, String>(e.key.name, e.value),
            )
            .toList(),
        onBytes: onBytes,
      );
    });
  }

  /// 解包本地发音库的暂存目录 `<库目录>.import-tmp`（登记在 `kAppStorageAreas`）。中途被杀
  /// 留下的由下一次恢复开头、或启动恢复清掉。
  static Directory _localAudioStagingDirectory(String dbDirectory) => Directory(
    TreeImportStaging.staged.siblingOf(
      _localAudioLibraryDirectory(dbDirectory).path,
    ),
  );

  static Future<void> _clearLocalAudioStaging(String dbDirectory) =>
      deleteWriteResidue(
        _localAudioStagingDirectory(dbDirectory),
        WriteResidueKind.staging,
      );

  /// 包里（`localAudio/<文件>`，v182 的包同样是这个扁平布局）哪些发音库这次要落到本机，按库
  /// 分组（库文件连同它的 `-wal` / `-shm` 一起走）。在动任何文件之前算：坏路径、空间不够都在
  /// 这里拒绝，不留下恢复到一半的现场。包里没有发音库时返回空，本机的库原样不动。
  ///
  /// 文件名只认 [kLocalAudioCopyFileName]（在 `localAudio/` 下放 `fushi.db` 之类的包直接判坏）。
  ///
  /// [overwrite] 为 false（合并导入）时本机已有的库保留——前提是它还能用。不完整 / 损坏的同名
  /// 文件不算「已有」：早先直接解到最终文件名，中途被系统杀掉就留下半截库，之后每次合并导入又
  /// 因同名跳过，再也修不好（BUG-6481）。旁文件跟着库走：不给本机保留的库配上包里那份的 `-wal`。
  static Future<List<_LocalAudioRestore>> _planLocalAudioRestore(
    Archive archive,
    String dbDirectory, {
    required bool overwrite,
  }) async {
    final String targetRoot = _localAudioLibraryDirectory(dbDirectory).path;
    final Map<String, List<ArchiveFile>> byLibrary =
        <String, List<ArchiveFile>>{};
    for (final ArchiveFile file in archive.files) {
      if (!file.isFile) continue;
      final String? name = slashPathUnder(
        _localAudioPrefix,
        file.name.replaceAll(r'\', '/'),
      );
      if (name == null) continue;
      if (!kLocalAudioCopyFileName.hasMatch(name)) {
        throw FormatException('Invalid local audio backup path: ${file.name}');
      }
      final String library = name.replaceFirst(RegExp(r'-(wal|shm)$'), '');
      (byLibrary[library] ??= <ArchiveFile>[]).add(file);
    }
    final List<_LocalAudioRestore> plan = <_LocalAudioRestore>[];
    // 逐个库解包、落位：峰值 = 正在解的这个，加上前面已经落位的净增量。
    int grown = 0;
    int peak = 0;
    String baseName(ArchiveFile f) =>
        p.posix.basename(f.name.replaceAll(r'\', '/'));
    for (final MapEntry<String, List<ArchiveFile>> e in byLibrary.entries) {
      // 只有旁文件、没有库文件的不成一份库。
      if (!e.value.any((ArchiveFile f) => baseName(f) == e.key)) {
        continue;
      }
      final String target = p.join(targetRoot, e.key);
      final LocalAudioLibraryHealth existing =
          await probeLocalAudioLibraryInBackground(target);
      if (!overwrite && !existing.needsReplacement) continue;
      plan.add(
        _LocalAudioRestore(
          targetPath: target,
          entries: <String, String>{
            for (final ArchiveFile f in e.value) f.name: baseName(f),
          },
          existing: existing,
          overwrite: overwrite,
        ),
      );
      final int size = e.value.fold<int>(
        0,
        (int sum, ArchiveFile f) => sum + f.size,
      );
      if (grown + size > peak) peak = grown + size;
      grown += size - fileBytesOrZero(target);
    }
    if (plan.isNotEmpty) {
      ensureFreeSpace(<SpaceNeed>[SpaceNeed(dbDirectory, peak)]);
    }
    return plan;
  }

  /// 执行 [_planLocalAudioRestore] 的结果：每个库先整份解进暂存目录、看过能不能用，再改名到库
  /// 目录。逐个文件替换而不是整树换入：库目录里可能有这个包没带的库。
  static Future<void> _restoreLocalAudio(
    String zipPath,
    List<_LocalAudioRestore> plan,
    String dbDirectory, {
    void Function(int deltaBytes)? onBytes,
  }) async {
    await _clearLocalAudioStaging(dbDirectory);
    if (plan.isEmpty) return;
    final String staging = _localAudioStagingDirectory(dbDirectory).path;
    try {
      for (final _LocalAudioRestore library in plan) {
        await _extractEntriesStreaming(
          zipPath: zipPath,
          entries: <MapEntry<String, String>>[
            for (final MapEntry<String, String> e in library.entries.entries)
              MapEntry<String, String>(e.key, p.join(staging, e.value)),
          ],
          onBytes: onBytes,
        );
        await library.publishFrom(staging);
      }
    } finally {
      await _clearLocalAudioStaging(dbDirectory);
    }
  }

  /// Files in [archive] under `<prefix>/`, validated against path traversal and
  /// mapped to absolute targets under [targetRootPath]. Mirrors the dictionary
  /// plan's safety checks (reject absolute / `..` escapes, `p.isWithin` gate).
  static List<MapEntry<ArchiveFile, String>> _buildTreeReapplyPlan({
    required Archive archive,
    required String prefix,
    required String targetRootPath,
  }) {
    final List<MapEntry<ArchiveFile, String>> plan =
        <MapEntry<ArchiveFile, String>>[];
    final PathContainment target = PathContainment.local(targetRootPath);
    for (final ArchiveFile file in archive.files) {
      if (!file.isFile) continue;
      final String? relativePath = slashPathUnder(
        prefix,
        file.name.replaceAll(r'\', '/'),
      );
      if (relativePath == null) continue;
      final String? targetPath = target.untrustedTarget(relativePath);
      if (targetPath == null) {
        throw FormatException('Invalid backup content path: ${file.name}');
      }
      plan.add(MapEntry<ArchiveFile, String>(file, targetPath));
    }
    return plan;
  }

  /// 目标树旁边的两个同级暂存目录。名字的唯一定义在引擎的 [TreeImportStaging]，
  /// 登记表按同一个定义把它们登记成区域（`kTreeImportTargetAreas`）。
  static String _importTmpPath(String root) =>
      TreeImportStaging.staged.siblingOf(root);
  static String _importOldPath(String root) =>
      TreeImportStaging.aside.siblingOf(root);

  /// Removes any stale `.import-tmp` / `.import-old` siblings left by a prior
  /// import that crashed mid-swap. Called on entry to every prepare so a stale
  /// `.import-old` can never be mistaken for a valid rollback target by a later
  /// import (review W1).
  static Future<void> _clearImportLeftovers(String targetRootPath) async {
    for (final String path in <String>[
      _importTmpPath(targetRootPath),
      _importOldPath(targetRootPath),
    ]) {
      final Directory d = Directory(path);
      if (await d.exists()) await d.delete(recursive: true);
    }
  }

  /// PHASE 1 of the content-tree restore: write every file under `<prefix>/`
  /// into the sibling `<root>.import-tmp` (NO swap yet). Returns true when there
  /// is something staged to commit; false when the backup carries no files under
  /// [prefix] (db-only / audio-less backup) so the existing tree is left alone.
  ///
  /// Splitting write (slow, GB-scale, failure-prone) from the swap (fast rename)
  /// lets the caller stage ALL trees before committing ANY — a write failure
  /// then swaps nothing and leaves every existing tree intact (review W2).
  /// 该归档实际使用的书树前缀：任一条目落在新前缀（[_booksPrefix]）下即用新，
  /// 否则回退旧前缀 [_legacyBooksPrefix]（旧 Hibiki app 导出的备份/迁移归档）。
  /// 一份归档只会有一代前缀，不存在混排。`@visibleForTesting`：读侧回退是
  /// 跨版本契约，测试直接对两代归档断言。
  @visibleForTesting
  static String archiveBooksPrefix(Archive archive) {
    for (final ArchiveFile file in archive) {
      if (slashPathUnder(_booksPrefix, file.name) != null) return _booksPrefix;
    }
    return _legacyBooksPrefix;
  }

  static Future<bool> _prepareTreeReapply(
    String zipPath,
    Archive archive,
    String prefix,
    String targetRootPath, {
    void Function(int deltaBytes)? onBytes,
  }) async {
    final String tmpRoot = _importTmpPath(targetRootPath);
    final List<MapEntry<ArchiveFile, String>> plan = _buildTreeReapplyPlan(
      archive: archive,
      prefix: prefix,
      targetRootPath: tmpRoot,
    );
    await _clearImportLeftovers(targetRootPath);
    if (plan.isEmpty) return false;

    final Directory tmpDir = Directory(tmpRoot);
    await tmpDir.create(recursive: true);
    try {
      await _extractEntriesStreaming(
        zipPath: zipPath,
        entries: plan
            .map(
              (MapEntry<ArchiveFile, String> e) =>
                  MapEntry<String, String>(e.key.name, e.value),
            )
            .toList(),
        onBytes: onBytes,
      );
    } catch (_) {
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      rethrow; // nothing swapped; existing tree untouched
    }
    return true;
  }

  /// PHASE 2: swap the staged `<root>.import-tmp` into place. tmp and target are
  /// siblings → rename is atomic on the same filesystem. Caller invokes this for
  /// each prepared tree back-to-back; only the (rare) rename failure between two
  /// trees leaves a cross-tree half-state, which is far smaller than the old
  /// write-between-swaps window.
  static Future<void> _commitPreparedTree(String targetRootPath) async {
    final String asideRoot = _importOldPath(targetRootPath);
    final Directory aside = Directory(asideRoot);
    final Directory target = Directory(targetRootPath);
    final Directory tmpDir = Directory(_importTmpPath(targetRootPath));
    // Every swap rename retries transient Windows FS-busy (errno 5/32/145): an
    // antivirus/indexer scanning the freshly-written tree briefly locks it, so
    // a bare rename fails with "拒绝访问" even though nothing is really wrong.
    Future<void> renameDir(Directory dir, String to) =>
        renameDirectoryWithRetry(
          rename: () => dir.rename(to),
          sleep: (int ms) => Future<void>.delayed(Duration(milliseconds: ms)),
          isWindows: Platform.isWindows,
        );
    if (await aside.exists()) await aside.delete(recursive: true);
    if (await target.exists()) await renameDir(target, asideRoot);
    try {
      await renameDir(tmpDir, targetRootPath);
    } catch (_) {
      // Roll back: put the old tree back if the new one didn't land.
      if (await aside.exists() && !await target.exists()) {
        await renameDir(aside, targetRootPath);
      }
      rethrow;
    }
    if (await aside.exists()) await aside.delete(recursive: true);
  }

  /// Drops a staged-but-not-committed `<root>.import-tmp` (idempotent).
  static Future<void> _abortPreparedTree(String targetRootPath) async {
    final Directory tmpDir = Directory(_importTmpPath(targetRootPath));
    if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
  }

  static Future<void> _safeDelete(String path) async {
    try {
      final f = File(path);
      if (f.existsSync()) await f.delete();
    } catch (_) {
      // Best-effort cleanup; a leftover sidecar/bak is harmless and swept later.
    }
  }

  /// Total uncompressed byte size of every content entry in [archive] (the DB +
  /// packed trees + local-audio DBs), excluding the tiny meta json. Used as the
  /// denominator for the import progress bar. Read from the central directory,
  /// so it never decompresses anything. Never returns 0 (avoids /0).
  static int _totalContentBytes(Archive archive) {
    int total = 0;
    for (final ArchiveFile f in archive.files) {
      if (!f.isFile) continue;
      if (f.name == _metaName) continue;
      total += f.size;
    }
    return total > 0 ? total : 1;
  }

  /// TODO-1183: determinate progress across every streamed byte. Total is the
  /// sum of all content entry sizes ([_totalContentBytes]); each streamed
  /// chunk advances the bar, clamped at 1.0. Returns the `onBytes` callback
  /// shared by the overwrite- and merge-import extraction helpers.
  static void Function(int deltaBytes) _archiveByteProgress(
    Archive archive,
    void Function(double progress)? onProgress,
  ) {
    final int totalBytes = _totalContentBytes(archive);
    int writtenBytes = 0;
    return (int deltaBytes) {
      writtenBytes += deltaBytes;
      final double fraction = writtenBytes / totalBytes;
      onProgress?.call(fraction > 1.0 ? 1.0 : fraction);
    };
  }

  /// Parses the source-device manifest (`backup_meta.json`) carried by
  /// [archive]. Null for a legacy backup without one (or an unparseable one).
  /// Only the tiny meta entry is materialized.
  static BackupMeta? _readBackupMeta(Archive archive) {
    final ArchiveFile? metaFile = archive.findFile(_metaName);
    if (metaFile == null) return null;
    return BackupMeta.tryParse(utf8.decode(metaFile.content as List<int>));
  }

  // ── TODO-1183: streaming, off-UI-isolate backup extraction ───────────────
  //
  // The import/merge paths used to `dest.writeAsBytes(archiveFile.content)`,
  // which decodes a whole archive entry into ONE Uint8List. A full-data backup's
  // local-audio DB alone can be many GB, so that single allocation OOM-killed the
  // app mid-import (TODO-1183); even when it fit, the synchronous write froze the
  // UI isolate for the whole copy (progress bar stuck → looked like a hang).
  //
  // Extraction now runs on a BACKGROUND isolate and STREAMS each entry to disk in
  // bounded chunks (never materializing a whole entry), reporting bytes written
  // through a port so the overlay shows real progress. Only pure file IO +
  // archive decoding runs in the isolate (no sqlite / platform channels), so it
  // is isolate-safe — the DB work stays on the caller's isolate. archive 3.6.1's
  // `ArchiveFile.writeContent` is NOT usable here: for a `decodeBuffer`-produced
  // file it still fully materializes (`_content is FileContent` → `.content` →
  // `toUint8List()`), so we stream the raw file-backed window directly instead.

  /// Streams the entries in [entries] (archive entry name → absolute dest path)
  /// out of the zip at [zipPath] on a background isolate ([runIsolateJobWithRoots]: the
  /// shared reply envelope). [onBytes] is invoked on THIS isolate with each
  /// chunk's byte count as it lands, so callers accumulate determinate progress.
  /// A worker failure is rethrown here as the worker's original error object
  /// (a native zlib load failure stays an `Error`), preserving the caller's
  /// existing try/catch crash-safety. [repairIfTorn] entries already exist on
  /// disk and are only replaced when [_repairTornCopy] finds them truncated.
  static Future<void> _extractEntriesStreaming({
    required String zipPath,
    required List<MapEntry<String, String>> entries,
    List<MapEntry<String, String>> repairIfTorn =
        const <MapEntry<String, String>>[],
    void Function(int deltaBytes)? onBytes,
  }) async {
    if (entries.isEmpty && repairIfTorn.isEmpty) return;
    await runIsolateJobWithRoots<_BackupExtractRequest, void>(
      _backupExtractWorker,
      (zipPath: zipPath, entries: entries, repairIfTorn: repairIfTorn),
      onProgress: (Object? bytes) => onBytes?.call(bytes! as int),
      debugName: 'backup-extract',
    );
  }

  /// Background-isolate job for [_extractEntriesStreaming]. Re-opens the zip by
  /// path (the decoded [Archive] from the caller's isolate cannot cross the
  /// boundary), then streams each requested entry to disk, reporting progress
  /// through [emit].
  static void _backupExtractWorker(
    _BackupExtractRequest request,
    void Function(Object? progress) emit,
  ) {
    InputFileStream? input;
    try {
      input = InputFileStream(request.zipPath);
      final Archive archive = ZipDecoder().decodeBuffer(input);
      final Map<String, ArchiveFile> byName = <String, ArchiveFile>{
        for (final ArchiveFile file in archive.files) file.name: file,
      };
      ArchiveFile entryOf(String name) =>
          byName[name] ??
          (throw StateError('Backup archive missing entry: $name'));
      for (final MapEntry<String, String> entry in request.entries) {
        _streamArchiveFileToDisk(entryOf(entry.key), entry.value, emit);
      }
      for (final MapEntry<String, String> entry in request.repairIfTorn) {
        _repairTornCopy(entryOf(entry.key), entry.value, emit);
      }
    } finally {
      input?.closeSync();
    }
  }

  /// Streams one [file]'s uncompressed bytes to [destPath] without buffering the
  /// whole entry: STORE is copied and DEFLATE is inflated by the native zlib,
  /// both in bounded 4 MB chunks ([extractZipEntryToFile]), each written chunk's
  /// uncompressed size reported via [onBytes] so the progress bar keeps moving.
  ///
  /// Do NOT go back to archive 3.6.1's `Inflate.stream(raw, OutputFileStream)`:
  /// it resolves every LZ77 back-reference through `OutputFileStream.subset`
  /// (flush + seek + read per match). Measured 1.13 MB/s on desktop, i.e. hours
  /// for the deflated recommended pack.
  static void _streamArchiveFileToDisk(
    ArchiveFile file,
    String destPath,
    void Function(int bytes) onBytes,
  ) {
    extractZipEntryToFile(file, destPath, onBytes: onBytes);
  }

  /// [destPath] 若是 [file] 内容的开头一段（写到一半的残留），换成完整的 [file]；内容不同就是
  /// 本机自己的文件，不碰。先整份解到旁边再比：内容只能顺序解出来，边解边比到头还得再解一遍。
  static void _repairTornCopy(
    ArchiveFile file,
    String destPath,
    void Function(int bytes) onBytes,
  ) {
    final File full = File('${zipEntryStagingPath(destPath)}-full');
    try {
      _streamArchiveFileToDisk(file, full.path, onBytes);
      if (_isPrefixOf(File(destPath), full)) {
        replaceFileAtomicallySync(full, File(destPath));
      }
    } finally {
      if (full.existsSync()) full.deleteSync();
    }
  }

  static bool _isPrefixOf(File part, File whole) {
    final RandomAccessFile a = part.openSync();
    try {
      final RandomAccessFile b = whole.openSync();
      try {
        while (true) {
          final Uint8List x = a.readSync(1 << 20);
          if (x.isEmpty) return true;
          if (!listEquals(x, b.readSync(x.length))) return false;
        }
      } finally {
        b.closeSync();
      }
    } finally {
      a.closeSync();
    }
  }
}

/// [BackupRestoreService._extractEntriesStreaming] 交给后台 isolate 的活（条目名 → 落点）。
typedef _BackupExtractRequest = ({
  String zipPath,
  List<MapEntry<String, String>> entries,
  List<MapEntry<String, String>> repairIfTorn,
});

/// 恢复里要落到本机的一个发音库（[BackupRestoreService._planLocalAudioRestore]）。
final class _LocalAudioRestore {
  const _LocalAudioRestore({
    required this.targetPath,
    required this.entries,
    required this.existing,
    required this.overwrite,
  });

  /// 库文件在库目录里的最终路径。
  final String targetPath;

  /// 包内条目名 → 文件名（库文件与它的旁文件）。
  final Map<String, String> entries;

  /// 动手前本机同名库的状况。
  final LocalAudioLibraryHealth existing;
  final bool overwrite;

  /// 把解在 [staging] 里的这个库换到 [targetPath]。包里那份自己就是坏的时，不拿它换掉本机
  /// 能用的库，合并导入也不用一份坏的换另一份坏的。
  Future<void> publishFrom(String staging) async {
    final String name = p.basename(targetPath);
    final File staged = File(p.join(staging, name));
    if (existing != LocalAudioLibraryHealth.missing) {
      final LocalAudioLibraryHealth incoming =
          await probeLocalAudioLibraryInBackground(staged.path);
      if (incoming.needsReplacement &&
          !(overwrite && existing.needsReplacement)) {
        return;
      }
    }
    await Directory(p.dirname(targetPath)).create(recursive: true);
    final List<String> sidecars = <String>[
      for (final String suffix in const <String>['-wal', '-shm'])
        if (File('${staged.path}$suffix').existsSync() &&
            entries.containsValue('$name$suffix'))
          suffix,
    ];
    // 旁文件只对它自己那份库成立：旧库的日志留在新库旁边会被重放进去。包里自带日志时先撤掉旧
    // 库再放日志，中途被杀只会是「库不在」（下次恢复照常补上），不会是旧库配新日志。
    if (sidecars.isNotEmpty) await _deleteIfPresent(targetPath);
    for (final String suffix in const <String>['-wal', '-shm', '-journal']) {
      await _deleteIfPresent('$targetPath$suffix');
    }
    for (final String suffix in sidecars) {
      await replaceFileAtomically(
        File('${staged.path}$suffix'),
        File('$targetPath$suffix'),
      );
    }
    await replaceFileAtomically(staged, File(targetPath));
  }

  static Future<void> _deleteIfPresent(String path) async {
    final File file = File(path);
    if (await file.exists()) await file.delete();
  }
}

/// 覆盖导入的待恢复标记（`restorePendingMarker` sidecar）解析后的形态
/// （[BackupRestoreService.recoverPendingRestore]）。
final class _PendingRestoreMarker {
  const _PendingRestoreMarker({
    required this.settingsMode,
    required this.preserveDeviceLocalTables,
    required this.preserveSettings,
    required this.preserveProfiles,
    required this.prefs,
    required this.srs,
  });

  /// `mode: settings`：不导入设置，整层设置从本机回灌。否则是 `prefs` 模式（或没有 `mode`
  /// 的老形态：整个对象就是要保留的偏好）。
  final bool settingsMode;
  final bool preserveDeviceLocalTables;
  final bool preserveSettings;
  final bool preserveProfiles;

  /// 要写回的设备本地偏好（原始值）。
  final Map<String, String> prefs;

  /// 复习库的处置（`srs` 键）。
  final _SrsRecoveryPlan srs;

  /// 解析标记正文 [raw]。不是 JSON 对象、或字段类型不对时返回 null：只做类型检查、不做类型
  /// 断言，坏标记不变成 `Error`（设计 §2.5），由调用方按「读不懂」处理。
  static _PendingRestoreMarker? parse(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, Object?>) return null;
    final _SrsRecoveryPlan? srs = _SrsRecoveryPlan.parse(decoded['srs']);
    if (srs == null) return null;
    final Object? mode = decoded['mode'];
    // 老形态（没有 `mode`）：整个对象就是偏好。
    final Object prefsRaw =
        decoded['prefs'] ??
        (mode == null ? decoded : const <String, Object?>{});
    if (prefsRaw is! Map<String, Object?>) return null;
    final Map<String, String> prefs = <String, String>{};
    for (final MapEntry<String, Object?> e in prefsRaw.entries) {
      final Object? value = e.value;
      if (value is! String) return null;
      prefs[e.key] = value;
    }
    return _PendingRestoreMarker(
      settingsMode: mode == 'settings',
      preserveDeviceLocalTables: decoded['preserveDeviceLocalTables'] == true,
      preserveSettings: decoded['preserveSettings'] == true,
      preserveProfiles: decoded['preserveProfiles'] == true,
      prefs: prefs,
      srs: srs,
    );
  }

  /// 只读 `preserveDeviceLocalTables`（[parse] 判坏的标记也读）：它是独立的布尔，与别的字段
  /// 无关；读不出（不是 JSON 对象、没有这个键、不是 `true`）就是 false。
  static bool readPreserveDeviceLocalTables(String raw) {
    try {
      return switch (jsonDecode(raw)) {
        <String, Object?>{'preserveDeviceLocalTables': true} => true,
        _ => false,
      };
    } on FormatException {
      return false;
    }
  }
}
