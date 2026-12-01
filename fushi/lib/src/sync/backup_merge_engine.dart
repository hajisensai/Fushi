import 'dart:convert';

import 'package:fushi/src/models/audio_source_config.dart' show AudioSourceKind;
import 'package:fushi/src/sync/backup_path_rebase.dart'
    show joinPrefTag, splitPrefTag;
import 'package:fushi/src/sync/settings_sync.dart';
import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:fushi_engine/media/override_title_key.dart';
import 'package:fushi_engine/media/video/strm_file.dart'
    show
        isNetworkOnlyVideoPath,
        kNetworkStreamSchemes,
        kSourceLibrarySftpScheme;
import 'package:fushi_engine/sync/aggregate_merge_service.dart';
import 'package:fushi_engine/sync/collection_book_identity_index.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/collection_sync_engine.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/media_link_sync.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart'
    show CanonicalJsonManifest;
import 'package:fushi_engine/sync/tag_sync.dart';
import 'package:fushi/src/models/preference_keys.dart'
    show kProfileFallbackIdPrefKey, kWorkProfileSessionPrefKey;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show FavoriteSentence, FavoriteSentenceRepository;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/anime_source_video_path.dart';
import 'package:fushi_engine/srs/srs_backup_merge.dart'
    show
        SrsBackupLandUnit,
        SrsBackupMergeResult,
        mergeSrsFromBackup,
        srsLocalProfilesOf;
import 'package:fushi_srs/fushi_srs.dart' show SrsCore;
import 'package:meta/meta.dart' show visibleForTesting;

/// ATTACH-then-upsert merge engine for backup "merge" import (TODO-888).
///
/// The current device DB is the live target; a backup DB (already migrated to
/// the current schema and ATTACHed as [_srcAlias]) is the source. Every table
/// is merged row-by-row by its BUSINESS key, never by autoincrement `id` (two
/// DBs' ids collide and carry no cross-device meaning). The whole run executes
/// inside ONE [FushiDatabase.transaction] so a mid-merge failure rolls the
/// target back to byte-for-byte its pre-merge state (the caller also keeps a
/// `pre-merge.bak` copy as a belt-and-braces net).
///
/// Conflict resolution mirrors the existing sync semantics:
/// - content lists (books / videos / dictionaries / audio) -> push-only UNION.
/// - progress (reader positions) -> LWW by `updatedAt` (larger wins). Every
///   LWW comparison uses the sync side's future-stamp rule ([_srcStampNewer] /
///   [_landedStamp], BUG-5612): a poisoned future stamp counts as 0 and is
///   capped when landed, so it never pins a row forever.
/// - statistics (reading / video / hourly / mining / lookup+mine counters) ->
///   per-bucket MAX-union, so re-importing the same backup is idempotent and
///   never double-counts.
/// - favorites / mined sentences / activity events -> dedupe-UNION (both kept,
///   duplicates dropped).
/// - galgames -> push-only UNION keyed by a cross-device game identity (same
///   id / same scrape identity / same exe path, see [_buildGameIdMap]); every
///   game-keyed child row (sources, sessions, study segments, activity rows,
///   tags) is remapped through that one map.
/// - favorite SENTENCES (the `favorite_sentences` table since v166; a
///   preference JSON blob before) -> content dedupe-UNION, delegated to
///   [AggregateMergeService] (identity is the content key, not the local id).
/// - tags / profiles -> UNION by name with cross-DB id REMAPPING for every child
///   row referencing the autoincrement id.
///
/// The aggregate MAX-union / dedupe-union families are the relational
/// projection of the pure folds defined in [AggregateMergeService]; that class
/// is the single source of truth for those semantics and is what online sync
/// (TODO-1056 phase B/C) calls directly on materialised snapshots. The
/// favorite-sentence pref blob is merged here by literally calling that pure
/// service, so its logic lives in exactly one place.
///
/// Device-local rows are deliberately skipped: `media_sources` (device-local
/// scan paths), `sync_baselines` (would corrupt later incremental sync fork
/// detection), the five durable video-download tables (backend fingerprints,
/// local paths and schedule leases), and device-local sync prefs
/// ([SyncRepository.deviceLocalPrefKeys]). Rows that DO travel but carry an
/// integer FK into a skipped table (`epub_books` / `video_books.source_id` →
/// `media_sources`) get that FK remapped by the referenced row's cross-device
/// identity, or NULL when this device has no such row — never the src integer
/// verbatim ([_buildSourceIdMap], guarded by
/// [_assertIntegerForeignKeysRemapped], BUG-5392).
class BackupMergeEngine {
  BackupMergeEngine(
    this._db, {
    String srcAlias = 'mergesrc',
    Set<String> carriedVideoSourcePaths = const <String>{},
    Set<String>? enabledCategoryNames,
    bool adoptSourcePreferences = false,
    bool mergePortableSettings = false,
    bool fillMissingOnly = false,
    Set<String> excludedBookKeys = const <String>{},
    @visibleForTesting bool legacyRelationalKinds = false,
  }) : _legacyRelationalKinds = legacyRelationalKinds,
       _srcAlias = srcAlias,
       _mergePortableSettings = mergePortableSettings,
       _fillMissingOnly = fillMissingOnly,
       _excludedBookKeys = excludedBookKeys,
       _carriedVideoSourcePaths = carriedVideoSourcePaths,
       _enabledCategoryNames = enabledCategoryNames,
       _adoptSourcePreferences = adoptSourcePreferences;

  final FushiDatabase _db;
  final String _srcAlias;

  /// 对拍用（架构重构 B7）：走旧的手写 SQL 合并合集 / 标签 / 作品图谱，与内核路径逐项
  /// 对照。对照一致后连同旧 SQL 一起删掉。
  final bool _legacyRelationalKinds;

  /// 是否把源库的 `preferences` 整体接管过来（**只有同机换包名的迁移**该开）。
  ///
  /// 平时关着是对的：备份 merge 的语义是「把**另一台**设备的内容并进来，不动
  /// 本机设置」。但迁移不是那个场景——它是同一台机器、同一个用户、只换了包名，
  /// 用户期望「一切原样搬过来」。关着的后果是实测过的：11.4GB 库迁移成功后
  /// `preferences` 只剩 21 行，且没有一条是用户设置（阅读器、视频、Anki、
  /// 快捷键、界面、互联、同步后端全丢），因为下面那四处点名的 pref 合并
  /// （收藏句 / 有声书位置 / 音频来源 / 书名 override）就是 merge 对
  /// `preferences` 的全部处理，
  /// 而迁移声明的 `BackupCategory.settings` 在这条路径上从来没有消费方。
  final bool _adoptSourcePreferences;

  /// 备份页「合并导入时包含设置」（反馈 AWp-0BtDDv）：把源库里的**可移植**设置
  /// （`PortableSettingsPolicy`）按修改时刻 LWW 并进来。默认关 = 合并导入一贯的
  /// 「不动本机设置」。
  final bool _mergePortableSettings;

  /// 只补缺（「从覆盖导入前的快照恢复书库」用）：只插入本机缺的行，**不改任何既有
  /// 行**——跳过全部 LWW / MAX-union 的 UPDATE、源库删除碑与合集身份合并。默认关 =
  /// 备份合并导入的一贯语义（进度 LWW、统计 MAX-union）。
  final bool _fillMissingOnly;

  /// 这次合并里按删除墓碑同样处理的书（bookKey）：书库行、阅读进度、有声书 /
  /// 字幕书行一律不落。「从覆盖前快照恢复书库」用它跳过书文件已不在盘上的书——
  /// 插回来只是打不开的空壳（维护者 2026-11-16）。空 = 只认 `book_tombstones`。
  final Set<String> _excludedBookKeys;

  /// [_excludedBookKeys] 的连接级临时表，[_mergeMainDatabase] 事务开头建、结尾删。
  static const String _excludedBookKeysTable = 'temp.merge_excluded_book_keys';

  /// 本次合并比较时间戳用的「现在」（毫秒）。一次合并只取一次，所有 LWW 语句同一口径。
  late final int _nowMs = DateTime.now().millisecondsSinceEpoch;

  /// 备份合并的 LWW 判据（BUG-5612）：src 行的戳 [srcStamp] 严格新于目标行的戳
  /// [targetStamp]（两者都是 SQL 列表达式）。就是同步侧 [syncStampNewer] 的 SQL 版
  /// [syncStampNewerSql]——超出未来余量的毒戳（时钟走快的设备写下的）按 0 比较：备份
  /// 里的毒戳不会压住本机真实的较新值，本机已有的毒戳也会被备份里的正常值盖掉
  /// （自愈）；平局保留本机。
  String _srcStampNewer(String srcStamp, String targetStamp) =>
      syncStampNewerSql(srcStamp, targetStamp, nowMs: _nowMs);

  /// src 行落进本库时写的戳：截到 [capFutureSyncStampSql]，毒戳不随合并扩散进本库。
  String _landedStamp(String srcStamp) =>
      capFutureSyncStampSql(srcStamp, nowMs: _nowMs);

  /// 「这本书不得落进本库」的 bookKey 子查询：删除墓碑，加上 [_excludedBookKeys]。
  /// 只在 [_mergeMainDatabase] 内使用（临时表只在那里存在）。
  String get _blockedBookKeysSubquery => _excludedBookKeys.isEmpty
      ? '(SELECT book_key FROM book_tombstones)'
      : '(SELECT book_key FROM book_tombstones '
            'UNION ALL SELECT book_key FROM $_excludedBookKeysTable)';

  Future<void> _createExcludedBookKeysTable() async {
    if (_excludedBookKeys.isEmpty) return;
    await _db.customStatement('DROP TABLE IF EXISTS $_excludedBookKeysTable');
    await _db.customStatement(
      'CREATE TEMP TABLE merge_excluded_book_keys '
      '(book_key TEXT PRIMARY KEY)',
    );
    for (final String key in _excludedBookKeys) {
      await _db.customStatement(
        'INSERT OR IGNORE INTO $_excludedBookKeysTable (book_key) VALUES (?)',
        <Object?>[key],
      );
    }
  }

  /// Per-category merge gate (the `BackupCategory.name`s the user kept ticked in
  /// the import dialog); null = merge every category (legacy full merge). Only
  /// the user-facing content categories are gated here — favorites / tags /
  /// profiles / history rows have no dialog toggle and always merge.
  final Set<String>? _enabledCategoryNames;

  /// Whether category [name] (a `BackupCategory.name`) should be merged.
  bool _wants(String name) =>
      _enabledCategoryNames == null || _enabledCategoryNames.contains(name);

  /// Source-device absolute video paths whose file actually travelled inside the
  /// backup (= `BackupMeta.videoFiles.keys`). A merged `video_books` row is only
  /// materialised when it is REACHABLE on this device: either a streaming book
  /// (its `video_path` is a network stream URL — http(s) / rtsp … —
  /// self-contained, re-opens by URL) or a local-file book whose file is in this
  /// set (so `_copyTreeIfAbsent` lands it and `_rebaseVideoPaths` re-points
  /// it). A local video whose file never
  /// travelled would otherwise import as a dead "empty video" shell that can
  /// never play (TODO-1261). The preview counter applies the SAME predicate so
  /// the confirm dialog's "will add N" matches what the merge actually inserts.
  final Set<String> _carriedVideoSourcePaths;

  /// SQL fragment (on the src alias `s`) selecting only REACHABLE video rows —
  /// streaming URLs plus local files carried by the backup. Empty carried set →
  /// streaming only. Callers append this to the row's own NOT EXISTS guard.
  String get _reachableVideoPredicate {
    final StringBuffer buf = StringBuffer('($_networkOnlyVideoPathSql');
    if (_carriedVideoSourcePaths.isNotEmpty) {
      final String placeholders = List<String>.filled(
        _carriedVideoSourcePaths.length,
        '?',
      ).join(', ');
      buf.write(' OR s.video_path IN ($placeholders)');
    }
    buf.write(')');
    return buf.toString();
  }

  /// 「网络流视频行」的 SQL 片段（src 别名 `s`）：[kNetworkStreamSchemes] 每个协议一条
  /// `s.video_path LIKE '<scheme>://%'`，OR 起来。与导出侧
  /// `BackupService._isStreamingVideoPath`（= [isNetworkOnlyVideoPath]）是**同一判据**
  /// ——http(s) 之外，IPTV 频道的 rtsp / rtmp / udp … 地址同样自包含、按 URL 重开，
  /// 不需要随包文件；本地 `.strm` 是磁盘上的真实文件，照常走「随包文件」分支。
  /// SQLite 的 LIKE 对 ASCII 大小写不敏感，与 Dart 侧的小写化比较一致。协议集是
  /// 编译期常量、只含小写字母，直接拼进 SQL 不涉及转义（`_` / `%` 都不出现）。
  /// 在线视频源入库集（`anime-source://`，起播时向扩展取流）与来源库 SFTP 条目
  /// （`sftp://`，起播时经回环中继取字节）同属网络行。
  static final String _networkOnlyVideoPathSql = <String>[
    ...kNetworkStreamSchemes,
    kAnimeSourceVideoPathScheme,
    kSourceLibrarySftpScheme,
  ].map((String scheme) => "s.video_path LIKE '$scheme://%'").join(' OR ');

  /// Positional args matching the `?` placeholders in [_reachableVideoPredicate]
  /// (the carried local-file paths, in a stable order). Same order as the set is
  /// iterated when the predicate's placeholders are built.
  List<String> get _reachableVideoArgs => _carriedVideoSourcePaths.toList();

  /// Content-config preference keys carrying the local-audio registry (their
  /// referenced `.db` files travel in the backup), merged by
  /// [_mergeAudioSourcePrefs] instead of being dropped as device settings.
  static const List<String> _audioSourcePrefKeys = <String>[
    'local_audio_dbs',
    'audio_source_configs',
  ];

  /// Runs the whole merge inside a single transaction. The backup DB must
  /// already be ATTACHed as [_srcAlias] on [_db]'s connection by the caller.
  ///
  /// 复习数据不在这里并：它落进另一个文件（新代库 `srs4.db`，内核的连接），两个文件不能一起原子提交。调用方在主库
  /// 事务**提交之后**另走 [mergeSrsIntoLocal]（主库回滚时复习一行都没写；复习落库本身幂等，中途失败重跑即收敛）。
  Future<void> merge() async {
    final _SourceManifests? source = _legacyRelationalKinds
        ? null
        : await _materializeSourceManifests();
    await _mergeMainDatabase(source);
  }

  Future<void> _mergeMainDatabase(_SourceManifests? source) async {
    await _db.transaction(() async {
      await _createExcludedBookKeysTable();
      // 书 / 视频行的 source_id 是两库各自的 media_sources 自增 id，先建好
      // src → 本机来源的身份映射，插行时逐行换（BUG-5392）。
      await _buildSourceIdMap();
      // Content categories are gated by the import dialog's per-category
      // selection (merge mode). Rows with no dialog toggle (favorites / tags /
      // profiles / history / collections) always merge — they carry no bulk
      // content and their FK/EXISTS guards no-op harmlessly when their owners
      // were skipped.
      if (_wants('books')) {
        await _insertMissingEpubBooks();
        // srt_books dedups on `uid` but must honour the deleted book's tombstone
        // via its own `book_key` — else deleting a book then merging an old
        // backup resurrects an orphan srt row (no epub) = an "empty book".
        await _insertMissing(
          'srt_books',
          'uid',
          skipBookTombstones: true,
          tombstoneKeyColumn: 'book_key',
        );
      }
      if (_wants('videos')) await _insertMissingVideoBooks();
      if (_wants('dictionary')) {
        await _insertMissing('dictionary_metadata', 'name');
      }
      if (_wants('audiobooks')) {
        await _insertMissing(
          'audiobooks',
          'book_key',
          skipBookTombstones: true,
        );
        await _insertAudioCues();
      }
      // Game identity map (src game id → target game id) is built for EVERY
      // merge: it is what every game-keyed child row (tags / study segments /
      // activity rows / sessions) resolves through, whether or not the games
      // category itself is ticked. Ticking games additionally inserts the
      // unmatched src games (extending the map) + their scrape snapshots.
      await _buildGameIdMap();
      if (_wants('games')) {
        await _insertMissingGalgames();
      }
      // Media collections (unified-collections Phase 5) have no dialog toggle:
      // always merge the grouping itself; orphan members are kept and folded in
      // the UI. Self-guards against missing src tables (pre-migration backups).
      if (_legacyRelationalKinds) await _mergeMediaCollections();
      if (_wants('progress')) await _mergeReaderPositions();
      // v105：Profile 先于统计并入——段 / 游玩会话按 Profile **名字**落到本机
      // 同名 Profile，src 独有的 Profile 得先按名建出来，统计才有归属可落。
      await _mergeProfilesAndChildren();
      if (_wants('statistics')) {
        await _mergeReadingStatistics();
        await _mergeVideoWatchStatistics();
        // 阅读时段表 v67 起多一维 format（备份 DB 在 ATTACH 前已迁到当前
        // schema，两侧必有此列）；视频时段表仍是 {dateKey, hour} 两维。
        await _mergeHourlyLogs(
          'reading_hourly_logs',
          'reading_time_ms',
          keyColumns: const <String>['date_key', 'hour', 'format'],
        );
        await _mergeHourlyLogs(
          'video_hourly_logs',
          'watch_time_ms',
          keyColumns: const <String>['date_key', 'hour'],
        );
        await _mergeMiningStatistics();
        await _mergeLookupMiningCounters();
        await _mergeFavoriteWords();
        await _mergeMinedSentences();
        await _mergeActivityEvents();
        // v92：学习事实段按 uid LWW + 按身份墓碑（与 legacy 统计家族并行、互不触碰）。
        await _mergeStudySegments();
        // 游玩会话事实随统计类别走：src 的 game_id 经 [_buildGameIdMap] 落到
        // 目标库对应的游戏行上（2026-09 用户推翻旧的「游戏不参与合并」决策）。
        await _mergeGalgameSessions();
      }
      await _mergeFavoriteSentences();
      if (_legacyRelationalKinds) {
        await _mergeTagsAndMappings();
        await _mergeCollectionTags();
        await _mergeMediaLinks();
      } else {
        // 清单类同步种类（合集 / 标签 / 作品图谱）与在线同步同一个内核落地：内容行、
        // 游戏映射都已就位，宿主解析得到（[_applyKernelKinds]）。
        await _applyKernelKinds(source!);
      }
      // v80：media_items → media_open_history，PK 是 (media_source, media_id)
      // 双列，_insertMissing 的单键形装不下，展开写。
      await _db.customStatement(
        'INSERT INTO media_open_history '
        '(media_type, media_source, media_id, opened_at, position, duration, '
        'snapshot_json) '
        'SELECT media_type, media_source, media_id, opened_at, position, '
        'duration, snapshot_json FROM $_srcAlias.media_open_history AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM media_open_history AS t '
        'WHERE t.media_source = s.media_source AND t.media_id = s.media_id)',
      );
      await _insertMissing('search_history_items', 'unique_key');
      await _insertMissing('anki_mappings', 'label');
      if (_wants('progress')) {
        await _mergeBookmarks();
        await _mergeAudiobookPositionPrefs();
        await _mergeWebBrowserHistory();
        await _mergeWebBrowserBookmarks();
      }
      // v82：书自定义 CSS / 图片揭开状态（uid 键 LWW）。无 dialog toggle——
      // 存在性 guard 让「书没随备份来」时自然 no-op（与 collections/tags 同规）。
      await _mergeBookCustomCss();
      await _mergeMangaReaderOverrides();
      await _mergeRevealedImages();
      // BUG-1488：用户给书改的名字（override_title pref）是内容，跟着书走。
      await _mergeOverrideTitlePrefs();
      if (_wants('localAudio')) await _mergeAudioSourcePrefs();
      if (_wants('music')) await _mergeMusicUserData();
      // 迁移专用，放在全部点名 pref 合并之后：那几处是「按内容语义合并」（可能
      // 覆盖/取较新），这里只补它们没管的 key，不能反过来盖掉它们的结果。
      if (_mergePortableSettings && _wants('settings')) {
        await _mergePortableSettingsFromSource();
      }
      if (_adoptSourcePreferences) await _adoptMissingPreferences();
      // 本机曲库并掉过重复曲目（v145）：合进来的歌单项 / 歌词 / 播放记录 / 收藏句可能
      // 还挂着败者 uid（别的设备或旧备份），按别名表改指胜者。放在全部合并之后。
      await _db.applyMusicTrackUidAliases();
      // BUG-5290：合进来的播放流快照可能带旧版本落的服务器凭据（备份库迁移到当前
      // schema 时已清洗过一遍；同版本 / 外来拼出的备份不走迁移），合并后再清洗一次。
      if (_wants('music')) await _db.scrubMusicPlayEventCredentials();
      // 合进来的较新远程曲目行可能清了入库时刻（别的设备移出过）：本机有离线副本（v175，
      // 设备本地的事实）的放回曲库，副本文件从不因合并被删。
      if (_wants('music')) {
        await _db.reconcileMusicServerDownloadsIntoLibrary(
          at: DateTime.now().millisecondsSinceEpoch,
        );
      }
      await _db.customStatement('DROP TABLE IF EXISTS $_gameMapTable');
      await _db.customStatement('DROP TABLE IF EXISTS $_sourceMapTable');
      await _db.customStatement('DROP TABLE IF EXISTS $_excludedBookKeysTable');
    });
  }

  /// 备份库在本连接上 ATTACH 成 [_srcAlias] 的那个文件。
  Future<String> _srcFilePath() async {
    final QueryRow row = await _db
        .customSelect(
          'SELECT file FROM pragma_database_list WHERE name = ?',
          variables: <Variable<Object>>[Variable<String>(_srcAlias)],
        )
        .getSingle();
    final String path = row.read<String>('file');
    if (path.isEmpty) {
      throw StateError('backup merge source "$_srcAlias" is not a file');
    }
    return path;
  }

  /// 在备份库的只读视图上物化清单类种类的清单（架构重构 B7）：与在线同步读本机清单
  /// 是同一个 loader（[HostedManifestKind.loadLocal]），只是读的是另一份库。视图在主库
  /// 事务开始**之前**打开、读完即关：备份库在合并期间不变，物化与落地之间没有竞态。
  ///
  /// 物化的是跨端身份（书 wire 键、合集自然键、游戏跨端身份），所以两库各自的自增
  /// id 不需要映射表；只有合集成员里的游戏键按内核契约是裸 `galgames.id`，落地前经
  /// [_buildGameIdMap] 换（[_applyKernelKinds]）。
  Future<_SourceManifests> _materializeSourceManifests() async {
    final FushiDatabase view = FushiDatabase.atFile(
      await _srcFilePath(),
      isMainProcess: false,
    );
    try {
      final Map<SyncKindId, CanonicalJsonManifest> manifests =
          <SyncKindId, CanonicalJsonManifest>{};
      for (final SyncKind kind in kSyncKinds) {
        if (backupMergeCoverageOf(kind.id) is! BackupMergeViaKernel) continue;
        manifests[kind.id] = switch (kind.manifest) {
          final HostedManifestKind<CanonicalJsonManifest> hosted =>
            await hosted.loadLocal(view),
          _ => throw StateError(
            'backup merge: ${kind.id.name} is declared kernel-merged but has '
            'no hosted manifest kind',
          ),
        };
      }
      final CollectionBookIdentityIndex ids =
          await CollectionBookIdentityIndex.load(view, withGames: false);
      final Set<int> withMembers = <int>{
        for (final QueryRow r
            in await view
                .customSelect(
                  'SELECT DISTINCT collection_id AS id FROM media_collection_items',
                )
                .get())
          r.read<int>('id'),
      };
      final Map<(String, String), _CollectionCarry> carry =
          <(String, String), _CollectionCarry>{};
      final List<MediaCollectionRow> collections = List<MediaCollectionRow>.of(
        await view.getAllMediaCollections(),
      )..sort((MediaCollectionRow a, MediaCollectionRow b) => a.id - b.id);
      for (final MediaCollectionRow c in collections) {
        final String? cover = c.coverSource;
        final int bar = cover?.indexOf('|') ?? -1;
        carry.putIfAbsent(
          (c.name, c.collectionType),
          () => _CollectionCarry(
            empty: !withMembers.contains(c.id),
            origin: CollectionOrigin.parse(c.origin),
            organizeKey: c.organizeKey,
            createdAt: c.createdAt,
            coverMediaType: bar > 0 ? cover!.substring(0, bar) : null,
            coverWireKey: bar > 0
                ? ids.wireKey(
                    cover!.substring(0, bar),
                    cover.substring(bar + 1),
                  )
                : null,
            coverVerbatim: bar > 0 ? null : cover,
          ),
        );
      }
      return _SourceManifests(manifests, carry);
    } finally {
      await view.close();
    }
  }

  /// 清单类种类按登记表顺序落地（合集先于标签 / 作品图谱：后两者的合集宿主要先存在）。
  /// 每种都是在线同步的同一个落地函数；备份只决定两件自己的事：合集按「只并集」模式
  /// 并（没有共同基线，[CollectionSyncEngine.mergeUnionOnly]），以及只补缺模式下先
  /// 滤掉本机已有的知识（`…MissingFrom`）。
  Future<void> _applyKernelKinds(_SourceManifests source) async {
    for (final SyncKind kind in kSyncKinds) {
      final CanonicalJsonManifest? src = source.manifests[kind.id];
      if (src == null) continue;
      switch (kind.manifest!) {
        case CollectionsManifestKind():
          await _applyCollections(src as CollectionManifest, source.carry);
        case TagsManifestKind():
          final TagManifest tags = src as TagManifest;
          await applyTagManifest(
            _db,
            _fillMissingOnly
                ? tagManifestMissingFrom(tags, await loadLocalTagManifest(_db))
                : tags,
          );
        case MediaLinksManifestKind():
          final MediaLinkManifest links = src as MediaLinkManifest;
          await applyMediaLinkManifest(
            _db,
            _fillMissingOnly
                ? mediaLinkManifestMissingFrom(
                    links,
                    await loadLocalMediaLinkManifest(_db),
                  )
                : links,
          );
        case OnlineLibraryManifestKind():
          throw StateError('online library is not merged from backups');
      }
    }
  }

  /// 合集：备份清单里的游戏成员（裸 src `galgames.id`）经 [_gameMapTable] 换成本机
  /// 游戏、落不了地的丢掉；再与本机清单「只并集」合并，变更集经在线同步同一个应用器
  /// [applyCollectionLocalChanges] 落地。
  ///
  /// 同步清单表达不了的三样由备份自己带（[_CollectionCarry]）：新建合集的创建时刻、
  /// 封面借用，以及**空合集**——清单把无成员的活合集当成「移空自删」的壳剪掉，备份里
  /// 用户建了还没放东西的合集照样建出来（本机删过的不复活）。
  Future<void> _applyCollections(
    CollectionManifest src,
    Map<(String, String), _CollectionCarry> carry,
  ) async {
    final Map<String, String> gameIdMap = await _readGameIdMap();
    final String game = MediaKind.game.dbValue;
    final CollectionManifest remote = CollectionManifest(
      collections: <CollectionManifestEntry>[
        for (final CollectionManifestEntry e in src.collections)
          CollectionManifestEntry(
            name: e.name,
            collectionType: e.collectionType,
            orderUpdatedAt: e.orderUpdatedAt,
            deletedAt: e.deletedAt,
            deletedPublishedAt: e.deletedPublishedAt,
            members: <CollectionManifestMember>[
              for (final CollectionManifestMember m in e.members)
                if (m.mediaType != game)
                  m
                else if (gameIdMap[m.entryKey] case final String dst)
                  CollectionManifestMember(
                    mediaType: m.mediaType,
                    entryKey: dst,
                    sortIndex: m.sortIndex,
                    pinned: m.pinned,
                  ),
            ],
            tagNames: e.tagNames,
            episodeOrdered: e.episodeOrdered,
            origin: e.origin,
            organizeKey: e.organizeKey,
            organizeAliases: e.organizeAliases,
            organizeMerged: e.organizeMerged,
          ),
      ],
    );
    await _db.reconcileEpubCollectionMemberKeys();
    final Set<(String, String)> before = <(String, String)>{
      for (final MediaCollectionRow c in await _db.getAllMediaCollections())
        (c.name, c.collectionType),
    };
    final CollectionSyncOutcome outcome = CollectionSyncEngine.mergeUnionOnly(
      local: await loadLocalCollectionManifest(_db),
      remote: remote,
      fillMissingOnly: _fillMissingOnly,
      ruleOrder: await loadBookSeriesRuleOrder(_db),
    );
    await applyCollectionLocalChanges(_db, outcome.changes);
    final Set<(String, String)> deletedHere = <(String, String)>{
      for (final CollectionMemberTombstoneRow t
          in await _db.getAllCollectionMemberTombstones())
        if (t.mediaType == FushiDatabase.collectionTombstoneSentinel &&
            t.entryKey == FushiDatabase.collectionTombstoneSentinel)
          (t.collectionName, t.collectionType),
    };
    for (final MapEntry<(String, String), _CollectionCarry> e
        in carry.entries) {
      if (!e.value.empty ||
          before.contains(e.key) ||
          deletedHere.contains(e.key)) {
        continue;
      }
      await _db.createMediaCollection(
        e.key.$1,
        collectionType: e.key.$2,
        origin: e.value.origin,
        organizeKey: e.value.organizeKey,
      );
    }
    final CollectionBookIdentityIndex ids =
        await CollectionBookIdentityIndex.load(_db, withGames: false);
    for (final MediaCollectionRow c in await _db.getAllMediaCollections()) {
      final (String, String) key = (c.name, c.collectionType);
      if (before.contains(key)) continue;
      final _CollectionCarry? from = carry[key];
      if (from == null) continue;
      final String? cover = switch (from.coverMediaType) {
        null => from.coverVerbatim,
        final String type when type == game =>
          gameIdMap[from.coverWireKey!] == null
              ? null
              : '$type|${gameIdMap[from.coverWireKey!]}',
        final String type => '$type|${ids.localKey(type, from.coverWireKey!)}',
      };
      await _db.customStatement(
        'UPDATE media_collections SET created_at = ?, cover_source = ? '
        'WHERE id = ?',
        <Object?>[from.createdAt, cover, c.id],
      );
    }
  }

  /// TEMP table `(src_id, dst_id)`：src `media_sources.id` → 本机代表**同一个
  /// 来源**的 `media_sources.id`。连接级，[merge] 结束时删除。
  static const String _sourceMapTable = 'temp.merge_source_map';

  /// 建 [_sourceMapTable]（BUG-5392）。`media_sources` 是设备本地的扫描根，合并
  /// 不搬它；但 `epub_books` / `video_books` 的 `source_id` 是指向它的**自增整数**
  /// 外键，两库的 id 互不相干，原样搬进来就挂到本机碰巧同号的另一个来源上（或
  /// 悬空）。来源的跨库身份是 `(media_kind, transport, root_path)`——与覆盖导入
  /// 回填下载任务目标来源（`_insertVideoDownloadJobsFromBak`）同一判据；
  /// `root_path` 落库时已按 `normalizeSourceRootPath` 归一，直接比字符串。多个本机
  /// 候选取最小 id，结果确定。映射不到的 src 来源不进表，行上的 `source_id` 落 NULL
  /// （见 [_mappedSourceIdSql]）。
  Future<void> _buildSourceIdMap() async {
    await _db.customStatement('DROP TABLE IF EXISTS $_sourceMapTable');
    await _db.customStatement(
      'CREATE TEMP TABLE merge_source_map '
      '(src_id INTEGER PRIMARY KEY, dst_id INTEGER NOT NULL)',
    );
    _srcHasSources = await _srcTableExists('media_sources');
    if (!_srcHasSources) return;
    _srcSourcesHavePrivacy = await _srcColumnExists(
      'media_sources',
      'is_private',
    );
    await _db.customStatement(
      'INSERT INTO $_sourceMapTable (src_id, dst_id) '
      'SELECT s.id, MIN(t.id) FROM $_srcAlias.media_sources AS s '
      'JOIN media_sources AS t ON t.media_kind = s.media_kind '
      'AND t.transport = s.transport AND t.root_path = s.root_path '
      'GROUP BY s.id',
    );
  }

  /// src 库有没有 `media_sources` 表（手搓的旧库可能没有）。[_buildSourceIdMap] 写。
  bool _srcHasSources = false;

  /// src 库的 `media_sources` 有没有 `is_private` 列（v140）。[_buildSourceIdMap] 写。
  bool _srcSourcesHavePrivacy = false;

  /// src 行（别名 `s`）的 `source_id` 换成本机来源 id 的 SQL 表达式：映射到了用本机
  /// 那一行，src 本就无来源 / 本机没有同一个来源时为 NULL——绝不落 src 的整数 id。
  String get _mappedSourceIdSql => _srcHasSources
      ? '(SELECT m.dst_id FROM $_sourceMapTable AS m '
            'WHERE m.src_id = s.source_id)'
      : 'NULL';

  /// 「src 行原本有来源、本机却没有同一个来源」的 SQL 条件（别名 `s`）。这类行的
  /// 来源归属在本机等同于「来源已移除」，按 [FushiDatabase.deleteMediaSource] 的
  /// 语义保留来源留下的意图（视频的分组方式、隐私来源的私密）。
  String get _sourceDroppedSql =>
      's.source_id IS NOT NULL AND $_mappedSourceIdSql IS NULL';

  /// 跨库整搬一张表之前的结构守卫（BUG-5392）：表里每个指向**整数主键**（自增
  /// id，只在本库内有意义）的外键列都必须在 [remapped] 里——也就是调用方已经
  /// 显式换过。新 schema 给被整搬的表加了这种外键而合并没跟上时，这里大声失败
  /// （整个合并事务回滚），而不是把别的库的 id 静默落进来。指向文本键（book_key /
  /// book_uid 这类跨库稳定身份）的外键不受限。
  Future<void> _assertIntegerForeignKeysRemapped(
    String table, {
    Set<String> remapped = const <String>{},
  }) async {
    for (final QueryRow fk
        in await _db.customSelect('PRAGMA foreign_key_list($table)').get()) {
      final String from = fk.read<String>('from');
      if (remapped.contains(from)) continue;
      final String refTable = fk.read<String>('table');
      final String? refColumn = fk.readNullable<String>('to');
      final bool pointsAtIntegerKey =
          (await _db.customSelect('PRAGMA table_info($refTable)').get()).any(
            (QueryRow c) =>
                c.read<int>('pk') > 0 &&
                (refColumn == null || c.read<String>('name') == refColumn) &&
                c.read<String>('type').toUpperCase().contains('INT'),
          );
      if (pointsAtIntegerKey) {
        throw StateError(
          'BackupMergeEngine: $table.$from references the local integer key '
          '$refTable.${refColumn ?? 'rowid'} and would be copied verbatim from '
          'the backup DB; remap it by a cross-device identity first.',
        );
      }
    }
  }

  /// 本次合并新插入、而它在 src 设备上属于**隐私来源**、本机又没有同一个隐私
  /// 来源承接的条目：照 [FushiDatabase.deleteMediaSource] 的做法写作品级私密
  /// 标记，「别上排行榜」的意图跟着条目走，不因换了设备突然公开。本机已有该作品
  /// 的私密时钟行（用户在本机表过态）就不动。[insertedKeys] 是插入前算好的
  /// 候选（src 隐私来源下、这次会插入的行的键）。
  Future<void> _carrySourcePrivacy(
    TagHostKind kind,
    String table,
    String keyColumn,
    List<String> insertedKeys,
  ) async {
    if (insertedKeys.isEmpty) return;
    final int now = DateTime.now().millisecondsSinceEpoch;
    for (final String key in insertedKeys) {
      final QueryRow? row = await _db
          .customSelect(
            'SELECT 1 FROM $table AS t WHERE t.$keyColumn = ? '
            'AND NOT EXISTS (SELECT 1 FROM media_sources AS ts '
            'WHERE ts.id = t.source_id AND ts.is_private = 1) '
            'AND NOT EXISTS (SELECT 1 FROM media_privacy_flags AS f '
            'WHERE f.media_kind = ? AND f.entry_key = t.$keyColumn)',
            variables: <Variable<Object>>[
              Variable<String>(key),
              Variable<String>(kind.dbValue),
            ],
          )
          .getSingleOrNull();
      if (row == null) continue;
      await _db.setMediaPrivate(kind, key, true, at: now);
    }
  }

  /// 「这次会插入、且 src 来源是隐私来源」的 src 行键（别名 `s`，[whereSql] 与
  /// 插入语句的 WHERE 逐字相同，[args] 是它的占位参数）。
  Future<List<String>> _privateSourceKeysToInsert(
    String table,
    String keyColumn,
    String whereSql,
    List<Object?> args,
  ) async {
    if (!_srcHasSources || !_srcSourcesHavePrivacy) return const <String>[];
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT s.$keyColumn AS k FROM $_srcAlias.$table AS s '
          'JOIN $_srcAlias.media_sources AS ss ON ss.id = s.source_id '
          'AND ss.is_private = 1 '
          'WHERE $whereSql',
          variables: args
              .map((Object? a) => Variable<String>(a as String?))
              .toList(),
        )
        .get();
    return rows.map((QueryRow r) => r.read<String>('k')).toList();
  }

  /// TEMP table `(src_id, dst_id)` mapping every src `galgames.id` that has a
  /// counterpart on this device to that counterpart's id. Connection-local and
  /// dropped at the end of [merge].
  static const String _gameMapTable = 'temp.merge_game_map';

  /// Builds [_gameMapTable] — the ONE cross-device game identity every
  /// game-keyed row resolves through. A src game maps to a target game when,
  /// in priority order:
  ///  1. the same `id` exists on the target (same-device restore / re-merge of
  ///     a backup that was itself merged before — ids are µs-timestamp strings
  ///     minted once per game, so an id collision IS the same game);
  ///  2. any scrape identity `(source, external_id)` in `galgame_sources`
  ///     matches — a bgm/vndb subject id is the stable cross-device identity
  ///     (two machines scraping the same game get the same id);
  ///  3. the exact `exe_path` matches (same install path on both sides).
  /// A src game with several target candidates (the user added the same game
  /// twice) maps to the smallest id, deterministically. Unmatched src games
  /// stay out of the map until [_insertMissingGalgames] inserts them; while
  /// games are unticked their child rows therefore have no host and are
  /// skipped instead of dangling.
  Future<void> _buildGameIdMap() async {
    await _db.customStatement('DROP TABLE IF EXISTS $_gameMapTable');
    await _db.customStatement(
      'CREATE TEMP TABLE merge_game_map '
      '(src_id TEXT PRIMARY KEY, dst_id TEXT NOT NULL)',
    );
    await _db.customStatement(
      'INSERT INTO $_gameMapTable (src_id, dst_id) '
      'SELECT s.id, s.id FROM $_srcAlias.galgames AS s '
      'WHERE EXISTS (SELECT 1 FROM galgames AS t WHERE t.id = s.id)',
    );
    await _db.customStatement(
      'INSERT OR IGNORE INTO $_gameMapTable (src_id, dst_id) '
      'SELECT ss.game_id, MIN(ts.game_id) '
      'FROM $_srcAlias.galgame_sources AS ss '
      'JOIN galgame_sources AS ts '
      'ON ts.source = ss.source AND ts.external_id = ss.external_id '
      "WHERE ss.external_id IS NOT NULL AND ss.external_id != '' "
      'AND NOT EXISTS '
      '(SELECT 1 FROM $_gameMapTable AS m WHERE m.src_id = ss.game_id) '
      'GROUP BY ss.game_id',
    );
    await _db.customStatement(
      'INSERT OR IGNORE INTO $_gameMapTable (src_id, dst_id) '
      'SELECT s.id, MIN(t.id) FROM $_srcAlias.galgames AS s '
      'JOIN galgames AS t ON t.exe_path = s.exe_path '
      'WHERE NOT EXISTS '
      '(SELECT 1 FROM $_gameMapTable AS m WHERE m.src_id = s.id) '
      'GROUP BY s.id',
    );
  }

  /// Galgames push-only UNION: inserts every src game that [_buildGameIdMap]
  /// could not match (keeping its src id — the id is a stable string minted
  /// once, not an autoincrement), extends the map with the identity mapping
  /// for those rows, then unions `galgame_sources` under the remapped game id
  /// (the target keeps its own snapshot for a `(game, source)` it already has).
  /// `cover_path` is inserted verbatim (source-device path) and re-homed by the
  /// caller's `_rebaseGameCoverPaths` after the covers are copied in.
  Future<void> _insertMissingGalgames() async {
    await _assertIntegerForeignKeysRemapped('galgames');
    final List<String> cols = await _allColumns('galgames');
    final String colList = cols.join(', ');
    await _db.customStatement(
      'INSERT INTO galgames ($colList) '
      'SELECT $colList FROM $_srcAlias.galgames AS s '
      'WHERE NOT EXISTS '
      '(SELECT 1 FROM $_gameMapTable AS m WHERE m.src_id = s.id)',
    );
    await _db.customStatement(
      'INSERT OR IGNORE INTO $_gameMapTable (src_id, dst_id) '
      'SELECT s.id, s.id FROM $_srcAlias.galgames AS s',
    );
    // OR IGNORE: several src games can map to ONE target game (duplicate
    // library entries on the source), yielding the same (game, source) twice
    // within this single INSERT — the PK then keeps the first.
    await _db.customStatement(
      'INSERT OR IGNORE INTO galgame_sources '
      '(game_id, source, external_id, data_json, score, rank, fetched_at) '
      'SELECT m.dst_id, ss.source, ss.external_id, ss.data_json, ss.score, '
      'ss.rank, ss.fetched_at '
      'FROM $_srcAlias.galgame_sources AS ss '
      'JOIN $_gameMapTable AS m ON m.src_id = ss.game_id '
      'WHERE NOT EXISTS (SELECT 1 FROM galgame_sources AS t '
      'WHERE t.game_id = m.dst_id AND t.source = ss.source)',
    );
  }

  /// Play-session facts dedupe-UNION under the remapped game id. Natural key =
  /// `(game, start_ms, end_ms)`: a session is one launch with an exact start
  /// and end instant, so re-importing the same backup is idempotent. Src
  /// sessions whose game has no host on this device are skipped (never a
  /// dangling `game_id`).
  ///
  /// v105：`profile_id` 经 [_profileMapJoin] 按 Profile 名落到本机 id；src 里没有
  /// 归属（0）的行落进当前激活 Profile。
  Future<void> _mergeGalgameSessions() async {
    final String profileId = await _mappedProfileId('s', 'sp', 'tp');
    await _db.customStatement(
      'INSERT INTO galgame_sessions '
      '(game_id, start_ms, end_ms, duration_seconds, date_key, profile_id) '
      'SELECT m.dst_id, s.start_ms, s.end_ms, s.duration_seconds, s.date_key, '
      '$profileId '
      'FROM $_srcAlias.galgame_sessions AS s '
      'JOIN $_gameMapTable AS m ON m.src_id = s.game_id '
      '${_profileMapJoin('s', 'sp', 'tp')}'
      'WHERE NOT EXISTS (SELECT 1 FROM galgame_sessions AS t '
      'WHERE t.game_id = m.dst_id AND t.start_ms = s.start_ms '
      'AND t.end_ms = s.end_ms)',
    );
  }

  /// v105：把 src 行（别名 [s]，列 `profile_id`）的 Profile 经名字映射到本机
  /// `profiles.id` 的 LEFT JOIN 片段：src profiles 别名 [sp]、本机 profiles 别名
  /// [tp]。src 里 profile_id = 0 / Profile 已删的行两侧都 NULL。
  String _profileMapJoin(String s, String sp, String tp) =>
      'LEFT JOIN $_srcAlias.profiles AS $sp ON $sp.id = $s.profile_id '
      'LEFT JOIN profiles AS $tp ON $tp.name = $sp.name ';

  /// v105：配合 [_profileMapJoin] 的目标 profile_id 表达式——映射到了用本机同名
  /// Profile，否则落当前激活 Profile（`_mergeProfilesAndChildren` 已先按名建出
  /// src 独有的 Profile，所以只有 src 无归属的行会走兜底）。
  Future<String> _mappedProfileId(String s, String sp, String tp) async {
    final int active = await _db.resolveActiveProfileId();
    return 'COALESCE($tp.id, $active)';
  }

  /// SQL fragment (src alias [s]) resolving a `media_kind`/`media_key` pair to
  /// this device's key: game keys go through [_gameMapTable] (LEFT JOIN alias
  /// [m], see [_gameMapJoin]); every other kind is its own cross-device key.
  static String _mappedMediaKey(String s, String m) =>
      'COALESCE($m.dst_id, $s.media_key)';

  /// LEFT JOIN of [_gameMapTable] as [m] for the game rows of src alias [s]
  /// (`media_kind` column [kindColumn]). Non-game rows get a NULL [m] side.
  String _gameMapJoin(String s, String m, {String kindColumn = 'media_kind'}) =>
      'LEFT JOIN $_gameMapTable AS $m '
      "ON $s.$kindColumn = '$kActivityMediaGame' AND $m.src_id = $s.media_key ";

  /// WHERE fragment keeping every non-game row plus the game rows whose host
  /// resolved through the map (an unmatched game row would dangle).
  static String _hasHost(
    String s,
    String m, {
    String kindColumn = 'media_kind',
  }) => "($s.$kindColumn <> '$kActivityMediaGame' OR $m.dst_id IS NOT NULL)";

  /// Every column of [table] (quoted), for tables whose primary key is a
  /// stable business string rather than an autoincrement `id`.
  Future<List<String>> _allColumns(String table) async {
    final rows = await _db.customSelect('PRAGMA table_info($table)').get();
    return rows.map((r) => '"${r.data['name'] as String}"').toList();
  }

  /// 把源库里的可移植设置按修改时刻并进来（反馈 AWp-0BtDDv）。
  ///
  /// 判定与落库都和同步页「同步设置」是同一份：[settingsToAdopt] 选出该采纳的项（本机
  /// 没有、或备份那份**严格更新**，毒戳按 0、采纳时截戳），[applyAdoptedSettings] 经
  /// [FushiDatabase.setPrefIfNewer] 落库。放在点名内容 pref 合并之后：判定已把那几类
  /// 内容键排除在外，两者不会争同一行。
  Future<void> _mergePortableSettingsFromSource() async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT "key", "value", "updated_at" FROM $_srcAlias.preferences',
        )
        .get();
    final Map<String, PortableSettingValue> source =
        <String, PortableSettingValue>{
          for (final QueryRow r in rows)
            if (PortableSettingsPolicy.isPortable(r.read<String>('key')))
              r.read<String>('key'): PortableSettingValue(
                r.read<String>('value'),
                r.read<int>('updated_at'),
              ),
        };
    final Map<String, PortableSettingValue> adopt = settingsToAdopt(
      local: await loadLocalPortableSettings(_db),
      remote: source,
      nowMs: _nowMs,
    );
    await applyAdoptedSettings(_db, adopt, nowMs: _nowMs);
  }

  /// 把源库里**本机还没有**的 `preferences` 行补进来（insert-if-absent）。
  ///
  /// 只补不覆盖是刻意的，而且是这个操作能安全存在的前提：目标库是刚建的新包，
  /// 已经写入了属于**它自己**的标记（`prefs_version`、`first_time_setup`、
  /// `active_profile_id`、各种 `*_migrated`）。这些描述的是「本库处于什么状态」，
  /// 拿老包的值去盖会让新库自称成另一个 schema 状态，是真正会毁库的一步。
  /// `NOT EXISTS` 守卫天然把它们挡在外面，同时放行老包独有的用户设置。
  ///
  /// 但「本库还没有」挡不住**值是源库自增 id** 的键：profiles 按名字合并、id 重新
  /// 分配，源库的 id 原样落进本库只会指向另一份（或不存在的）配置。这类键见
  /// [mergeSkippedLocalIdPrefKeys]，一律不接管。
  Future<void> _adoptMissingPreferences() async {
    final List<String> skipped = mergeSkippedLocalIdPrefKeys();
    final String placeholders = List<String>.filled(
      skipped.length,
      '?',
    ).join(', ');
    await _db.customStatement(
      'INSERT INTO preferences ("key", "value") '
      'SELECT s."key", s."value" FROM $_srcAlias.preferences AS s '
      'WHERE s."key" NOT IN ($placeholders) '
      'AND NOT EXISTS '
      '(SELECT 1 FROM preferences AS t WHERE t."key" = s."key")',
      skipped,
    );
  }

  /// Read-only estimate of what [merge] would change, for the import confirm
  /// dialog (TODO-1195 part B). Runs no mutations and opens no transaction, so
  /// the caller may ATTACH the backup DB to the LIVE connection and call this
  /// before deciding to import. Counts the user-meaningful deltas: books that
  /// would newly appear (epub + video + audiobook, excluding tombstoned keys)
  /// and reading positions that would be inserted or advanced by LWW.
  Future<BackupMergePreview> preview() async {
    final int epub = await _countMissing(
      'epub_books',
      'book_key',
      skipBookTombstones: true,
    );
    final int video = await _countMissingVideoBooks();
    final int audio = await _countMissing(
      'audiobooks',
      'book_key',
      skipBookTombstones: true,
    );
    final int positions = await _countReaderPositionChanges();
    return BackupMergePreview(
      newEpubBooks: epub,
      newVideoBooks: video,
      newAudiobooks: audio,
      updatedReaderPositions: positions,
    );
  }

  /// Counts src rows whose [keyColumn] is absent from the target (and, when
  /// [skipBookTombstones], not tombstoned) — mirrors [_insertMissing]'s WHERE.
  Future<int> _countMissing(
    String table,
    String keyColumn, {
    bool skipBookTombstones = false,
  }) async {
    final String tombstoneGuard = skipBookTombstones
        ? 'AND s.$keyColumn NOT IN (SELECT book_key FROM book_tombstones) '
        : '';
    final row = await _db
        .customSelect(
          'SELECT COUNT(*) AS c FROM $_srcAlias.$table AS s '
          'WHERE NOT EXISTS (SELECT 1 FROM $table AS t '
          'WHERE t.$keyColumn = s.$keyColumn) $tombstoneGuard',
        )
        .getSingle();
    return row.data['c'] as int;
  }

  /// Counts `video_books` rows the merge would ADD: absent from the target AND
  /// REACHABLE ([_reachableVideoPredicate]) — streaming books or local files the
  /// backup carried. Mirrors [_insertMissingVideoBooks]'s WHERE exactly so the
  /// preview's "will add N" equals what the merge actually inserts (TODO-1261).
  Future<int> _countMissingVideoBooks() async {
    final row = await _db
        .customSelect(
          'SELECT COUNT(*) AS c FROM $_srcAlias.video_books AS s '
          'WHERE NOT EXISTS (SELECT 1 FROM video_books AS t '
          'WHERE t.book_uid = s.book_uid) '
          'AND $_reachableVideoPredicate',
          variables: _reachableVideoArgs
              .map((String p) => Variable<String>(p))
              .toList(),
        )
        .getSingle();
    return row.data['c'] as int;
  }

  /// v82 双侧 JOIN 换键：src 子表行的 book_uid（源库随机 uid）经
  /// src.epub_books（uid→book_key）→ 本库 epub_books（book_key→uid）换成本库
  /// uid。JOIN 不上（SRT 等非 epub 域，两库键同为派生串仍可比；或书还没插进
  /// 来）COALESCE 回落原值。表达式内的 `s` 是调用方 SQL 里的 src 行别名。
  String get _srcBookUidRekey =>
      "COALESCE((SELECT tb.uid FROM epub_books AS tb WHERE tb.uid != '' "
      'AND tb.book_key = (SELECT sb.book_key FROM $_srcAlias.epub_books AS sb '
      'WHERE sb.uid = s.book_uid)), s.book_uid)';

  /// 墓碑 guard 键仍冻结在 book_key：src 行的 uid 反查 src 库 book_key，
  /// 非 epub 域回落键值本身。
  String get _srcBookKeyForTombstone =>
      'COALESCE((SELECT sb.book_key FROM $_srcAlias.epub_books AS sb '
      'WHERE sb.uid = s.book_uid), s.book_uid)';

  /// Counts reader positions the merge would touch: a src book the target lacks
  /// (new) or a src position strictly newer than the target's (LWW update).
  /// 与 [_mergeReaderPositions] 逐字镜像（含换键表达式）。
  Future<int> _countReaderPositionChanges() async {
    final row = await _db
        .customSelect(
          'SELECT COUNT(*) AS c FROM $_srcAlias.reader_positions AS s '
          'WHERE NOT EXISTS (SELECT 1 FROM reader_positions AS t '
          'WHERE t.book_uid = $_srcBookUidRekey) '
          'OR EXISTS (SELECT 1 FROM reader_positions AS t '
          'WHERE t.book_uid = $_srcBookUidRekey '
          'AND ${_srcStampNewer('s.updated_at', 't.updated_at')})',
        )
        .getSingle();
    return row.data['c'] as int;
  }

  /// Column names of [table] excluding autoincrement `id` (so INSERT...SELECT
  /// lets SQLite assign fresh ids). Both DBs are at the current schema so the
  /// target's column set matches src.
  Future<List<String>> _columnsExceptId(String table) async {
    final rows = await _db.customSelect('PRAGMA table_info($table)').get();
    return rows
        .map((r) => r.data['name'] as String)
        .where((String c) => c != 'id')
        // Quote identifiers so SQL reserved words (order / key / value / ...)
        // used as column names don't break the generated statements.
        .map((String c) => '"$c"')
        .toList();
  }

  /// UNION push-only: insert every src row whose [keyColumn] value is not
  /// already present in the target. Explicit column list (minus `id`) so SQLite
  /// assigns fresh autoincrement ids and never reuses the src id.
  ///
  /// [skipBookTombstones] additionally excludes any src row whose book key is
  /// tombstoned in the target — i.e. the user deleted that book on this device,
  /// so an old backup must never resurrect it (TODO-1195 part B). The tombstoned
  /// column is [keyColumn] by default, but a table that dedups on a non-book-key
  /// column (e.g. `srt_books` dedups on `uid` yet carries its own `book_key`)
  /// passes [tombstoneKeyColumn] so the guard still matches `book_tombstones`.
  /// Overwrite import does not go through here.
  Future<void> _insertMissing(
    String table,
    String keyColumn, {
    bool skipBookTombstones = false,
    String? tombstoneKeyColumn,
  }) async {
    await _assertIntegerForeignKeysRemapped(table);
    final List<String> cols = await _columnsExceptId(table);
    final String colList = cols.join(', ');
    final String tombCol = tombstoneKeyColumn ?? keyColumn;
    final String tombstoneGuard = skipBookTombstones
        ? 'AND s.$tombCol NOT IN $_blockedBookKeysSubquery '
        : '';
    await _db.customStatement(
      'INSERT INTO $table ($colList) '
      'SELECT $colList FROM $_srcAlias.$table AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM $table AS t '
      'WHERE t.$keyColumn = s.$keyColumn) $tombstoneGuard',
    );
  }

  /// epub_books 专用 insert-missing（v82）：uid 列不能直搬——两库各自生成的
  /// `book_<rowid>_<epoch>` 形 uid 可能撞本库 partial 唯一索引，撞上会炸掉整个
  /// merge 事务。撞时按同命名空间重生成（src rowid + 当前 epoch + `_m` 后缀，
  /// 批内唯一；万一再撞由唯一索引大声失败，绝不静默错配）。
  Future<void> _insertMissingEpubBooks() async {
    await _assertIntegerForeignKeysRemapped(
      'epub_books',
      remapped: const <String>{'source_id'},
    );
    final List<String> cols = await _columnsExceptId('epub_books');
    final String colList = cols.join(', ');
    final String selList = cols
        .map((String c) {
          // BUG-5392：source_id 是 src 库 media_sources 的自增 id，按来源身份换成
          // 本机 id，映射不到落 NULL（= 手动导入、无来源）。
          if (c == '"source_id"') return _mappedSourceIdSql;
          if (c != '"uid"') return 's.$c';
          return "CASE WHEN s.uid != '' AND EXISTS "
              '(SELECT 1 FROM epub_books AS e WHERE e.uid = s.uid) '
              "THEN 'book_' || s.rowid || '_' || strftime('%s','now') || '_m' "
              'ELSE s.uid END';
        })
        .join(', ');
    final String where =
        'NOT EXISTS (SELECT 1 FROM epub_books AS t '
        'WHERE t.book_key = s.book_key) '
        'AND s.book_key NOT IN $_blockedBookKeysSubquery';
    final List<String> privateKeys = await _privateSourceKeysToInsert(
      'epub_books',
      'book_key',
      where,
      const <Object?>[],
    );
    await _db.customStatement(
      'INSERT INTO epub_books ($colList) '
      'SELECT $selList FROM $_srcAlias.epub_books AS s '
      'WHERE $where',
    );
    await _carrySourcePrivacy(
      TagHostKind.epub,
      'epub_books',
      'book_key',
      privateKeys,
    );
  }

  /// Inserts every backup `video_books` row the target lacks, but ONLY when it
  /// is REACHABLE on this device ([_reachableVideoPredicate]): a streaming book
  /// (self-contained network stream URL) or a local file the backup actually
  /// carried.
  /// A local-file video whose file never travelled is skipped so it never lands
  /// as a dead "empty video" shell that can't play (TODO-1261). `video_books`
  /// has no autoincrement id (PK is `book_uid`), so every column travels —
  /// except `source_id`, an integer FK into the device-local `media_sources`,
  /// which is remapped by source identity ([_buildSourceIdMap], BUG-5392).
  Future<void> _insertMissingVideoBooks() async {
    await _assertIntegerForeignKeysRemapped(
      'video_books',
      remapped: const <String>{'source_id'},
    );
    final List<String> cols = await _columnsExceptId('video_books');
    final String colList = cols.join(', ');
    // BUG-5392：source_id 按来源身份换成本机 id（映射不到落 NULL）。来源在本机
    // 没有对应行时，等同「来源已移除」：照 [FushiDatabase.deleteMediaSource] 把
    // src 来源的分组方式（作品 / 目录）落到行上——有来源时分组以来源设置为准，
    // 来源没了就靠这一列保住，否则视频会换一种分组方式归组。
    final String groupingWhenDropped = _srcHasSources
        ? 'CASE WHEN $_sourceDroppedSql THEN COALESCE('
              '(SELECT ss.video_grouping_mode FROM $_srcAlias.media_sources '
              'AS ss WHERE ss.id = s.source_id), s.video_grouping_mode) '
              'ELSE s.video_grouping_mode END'
        : 's.video_grouping_mode';
    final String selList = cols
        .map(
          (String c) => switch (c) {
            '"source_id"' => _mappedSourceIdSql,
            '"video_grouping_mode"' => groupingWhenDropped,
            _ => 's.$c',
          },
        )
        .join(', ');
    final String where =
        'NOT EXISTS (SELECT 1 FROM video_books AS t '
        'WHERE t.book_uid = s.book_uid) '
        'AND $_reachableVideoPredicate';
    final List<String> privateKeys = await _privateSourceKeysToInsert(
      'video_books',
      'book_uid',
      where,
      _reachableVideoArgs,
    );
    await _db.customStatement(
      'INSERT INTO video_books ($colList) '
      'SELECT $selList FROM $_srcAlias.video_books AS s '
      'WHERE $where',
      _reachableVideoArgs,
    );
    await _carrySourcePrivacy(
      TagHostKind.video,
      'video_books',
      'book_uid',
      privateKeys,
    );
  }

  /// media_collections + media_collection_items 合并（统一合集 Phase 5）。合集主键是
  /// 自增 `id`，跨库必冲突，故不能像其它表那样 INSERT...SELECT 直搬——按自然键
  /// (name, collection_type) 幂等对齐：src 合集若目标已有同名同类型则复用其 id，否则
  /// 新插得新 id；再把 src 成员的 collection_id 经 src→target id 映射改写后
  /// INSERT OR IGNORE（成员复合主键 {collection_id, media_type, entry_key} 天然去重）。
  ///
  /// 尊重本地成员/合集墓碑（多端库联合视图 §2.3 任务7，同书墓碑 [_insertMissing]
  /// `skipBookTombstones` 一律「旧备份不复活已删」）：本地 `collection_member_tombstones`
  /// 是「用户在本设备移出某成员 / 删除某合集」的证据。备份是（通常更旧的）快照且
  /// **不带成员的时间证据**（成员行无 addedAt），故本地墓碑直接生效——
  /// - 命中成员移出墓碑（同自然键 + media_type + entry_key）的 src 成员：跳过不插入
  ///   （否则并入会复活用户已移出的成员，与在线合集同步的移出墓碑防复活同一律）；
  /// - 命中合集级删除墓碑（空哨兵行，同自然键）的整个 src 合集：跳过——不新建目标
  ///   合集、不映射其 id、不插入其任何成员（否则复活用户已删的合集）。
  /// 用户日后可手动重加成员 / 重建合集（[FushiDatabase.addToCollection] /
  /// [FushiDatabase.createMediaCollection] 会清对应墓碑），撤销「不复活」。
  ///
  /// 说明：备份 DB 已在 ATTACH 前迁到当前 schema，故其 series/playlist 已经过 v38
  /// 迁移落进 media_collections，这里搬的就是「合集分组」本身。孤儿成员引用（其条目文件
  /// 未随备份到达、未插入 target）保留不删——UI 折叠时按实际条目跳过孤儿，日后条目补回
  /// 即自动归位（保留用户分组意图）。
  Future<void> _mergeMediaCollections() async {
    if (!await _srcTableExists('media_collections') ||
        !await _srcTableExists('media_collection_items')) {
      return; // 迁移前的旧备份无合集表：无可合并。
    }
    // v124：来源 / 分组键 / 别名随合集走。正常导入时备份库已迁到当前 schema；
    // 手搓的旧 schema 源库缺这几列就按默认（user / 无键）落库。
    final bool srcHasOrganize = await _srcColumnExists(
      'media_collections',
      'organize_aliases',
    );
    final List<QueryRow> srcCols = await _db
        .customSelect(
          'SELECT id, name, collection_type, cover_source, sort_order, '
          'created_at'
          '${srcHasOrganize ? ', origin, organize_key, organize_aliases' : ''} '
          'FROM $_srcAlias.media_collections',
        )
        .get();
    if (srcCols.isEmpty) return;

    // v83：成员表 epub 域 entry_key = 各库自己的 epub_books.uid（本地书）或对端
    // bookKey（透传行）。uid 是每库随机生成的本机局域串，跨库直搬必错——照
    // Stage 1b 的 [_srcBookUidRekey] 双侧换键，但本函数是 Dart 逐行循环，改用两
    // 张查表 map。本 map 在 [_insertMissingEpubBooks] **之后**构建（merge() 顺序
    // 保证）：src 书刚插进本库（含 uid 撞库重生成 `_m` 后缀的）也在映射里，成员
    // 自动 remap 到重生成后的 uid。仅 mediaType=='epub' 门控——srt/video/game
    // 键天然稳定，误换算即数据损坏。
    final Map<String, String> srcBookKeyByUid = <String, String>{};
    if (await _srcTableExists('epub_books')) {
      for (final QueryRow r
          in await _db
              .customSelect('SELECT uid, book_key FROM $_srcAlias.epub_books')
              .get()) {
        final String uid = r.read<String>('uid');
        if (uid.isNotEmpty) srcBookKeyByUid[uid] = r.read<String>('book_key');
      }
    }
    final Map<String, String> localUidByBookKey = <String, String>{};
    for (final QueryRow r
        in await _db
            .customSelect(
              "SELECT uid, book_key FROM epub_books WHERE uid != ''",
            )
            .get()) {
      localUidByBookKey[r.read<String>('book_key')] = r.read<String>('uid');
    }
    // epub 键归一到 bookKey 域（墓碑匹配用——本地成员墓碑冻结在 bookKey 域）：
    // src uid → src bookKey；查不上 = entry_key 本就在 bookKey 域（src 的透传行）
    // 或 src 书已删的游离 uid，照抄。uid 值域 `book_<rowid>_<epoch>[_m]` 与
    // bookKey 值域 sanitize(title) 仅在病态标题恰为 `book_<n>_<n>` 形时碰撞
    // （§7.4 已记：概率忽略）。
    String normalizeEpubToBookKey(String entryKey) =>
        srcBookKeyByUid[entryKey] ?? entryKey;
    // epub 三级回落换键（落库用）：本库有书 → 本库 uid；本库无书 → 回落
    // bookKey 域（保持 wire 可续接，日后 sync/下载落地自动收敛）；src 也无书行
    // → 照抄原值。无需 uid 撞库防线追加：成员表无 uid 唯一索引（复合 PK
    // INSERT OR IGNORE 天然去重），epub_books 的 uid 重生成防线 Stage 1b 已做。
    String rekeyEpubEntryKey(String entryKey) {
      final String bookKey = normalizeEpubToBookKey(entryKey);
      return localUidByBookKey[bookKey] ?? bookKey;
    }

    // 本地墓碑（防复活，任务7）：合集级删除哨兵按自然键 (name, type)、成员移出墓碑按
    // (name, type, mediaType, entryKey)。用 record 集合（结构相等），避免拼接分隔符歧义。
    // 备份 DB 早于该表 schema 时无此表（防 SELECT 崩溃）——空集即无墓碑约束。
    final Set<(String, String)> deletedCollectionKeys = <(String, String)>{};
    final Set<(String, String, String, String)> removedMemberKeys =
        <(String, String, String, String)>{};
    if (await _tableExists('collection_member_tombstones')) {
      final List<QueryRow> tombs = await _db
          .customSelect(
            'SELECT collection_name, collection_type, media_type, entry_key '
            'FROM collection_member_tombstones',
          )
          .get();
      for (final QueryRow t in tombs) {
        final String name = t.read<String>('collection_name');
        final String type = t.read<String>('collection_type');
        final String mediaType = t.read<String>('media_type');
        final String entryKey = t.read<String>('entry_key');
        // 空哨兵 (media_type=='' && entry_key=='') = 合集级删除墓碑。
        if (mediaType.isEmpty && entryKey.isEmpty) {
          deletedCollectionKeys.add((name, type));
        } else {
          removedMemberKeys.add((name, type, mediaType, entryKey));
        }
      }
    }

    // 目标现有 (name, collection_type) → id，用于幂等对齐。
    final List<QueryRow> tgtCols = await _db
        .customSelect('SELECT id, name, collection_type FROM media_collections')
        .get();
    final Map<String, int> targetIdByKey = <String, int>{
      for (final QueryRow r in tgtCols)
        _collectionKey(
          r.read<String>('name'),
          r.read<String>('collection_type'),
        ): r.read<int>(
          'id',
        ),
    };
    int nextSort = await _nextTargetCollectionSortOrder();

    // src.id → target.id 映射（复用或新插）。命中合集级删除墓碑的 src 合集直接跳过：
    // 不建目标合集、不映射 id（下面成员循环因 srcToTargetId 缺键连带跳过其全部成员）。
    final Map<int, int> srcToTargetId = <int, int>{};
    // src.id → 合集自然键 (name, type)，成员循环查成员墓碑用（record，避免拼接歧义）。
    final Map<int, (String, String)> srcIdToNatural = <int, (String, String)>{};
    for (final QueryRow c in srcCols) {
      final int srcId = c.read<int>('id');
      final String name = c.read<String>('name');
      final String type = c.read<String>('collection_type');
      srcIdToNatural[srcId] = (name, type);
      if (deletedCollectionKeys.contains((name, type))) {
        continue; // 合集级删除墓碑命中：整个合集跳过（防复活已删合集）。
      }
      final String key = _collectionKey(name, type);
      final int? existing = targetIdByKey[key];
      if (existing != null) {
        srcToTargetId[srcId] = existing;
        // v124：同名合集复用时整理身份也合并——来源按秩取大（用户接手过就是用户的）、
        // 分组键取规范键、别名并集，与合集同步同一套规则。
        if (srcHasOrganize) {
          await _mergeOrganizeIdentityInto(existing, c);
        }
        continue;
      }
      // v83：cover_source='<mediaType>|<entryKey>' 是隐藏 entryKey 载体（合集借
      // 成员封面，tables.dart:841）。epub 借用键与成员行同律换键，否则借用断链、
      // 封面静默回退占位（§7 风险5）。非 epub 前缀（video|/srt|/game|、NULL）
      // 原样直搬。目标已有同名合集时不走此分支，保留目标自己的 cover_source。
      final String? srcCover = c.read<String?>('cover_source');
      final String epubCoverPrefix = '${MediaKind.epub.dbValue}|';
      final String? coverForInsert =
          (srcCover != null && srcCover.startsWith(epubCoverPrefix))
          ? epubCoverPrefix +
                rekeyEpubEntryKey(srcCover.substring(epubCoverPrefix.length))
          : srcCover;
      final int newId = await _db.customInsert(
        'INSERT INTO media_collections '
        '(name, collection_type, cover_source, sort_order, created_at, '
        'origin, organize_key, organize_aliases) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        variables: <Variable<Object>>[
          Variable<String>(name),
          Variable<String>(type),
          // cover_source 可空：Variable<String> 接受 null 值 → 落 SQL NULL。
          Variable<String>(coverForInsert),
          Variable<int>(nextSort++),
          Variable<int>(c.read<int>('created_at')),
          Variable<String>(
            srcHasOrganize
                ? c.read<String>('origin')
                : CollectionOrigin.user.dbValue,
          ),
          Variable<String>(
            srcHasOrganize ? c.read<String?>('organize_key') : null,
          ),
          Variable<String>(
            srcHasOrganize ? c.read<String>('organize_aliases') : '',
          ),
        ],
      );
      srcToTargetId[srcId] = newId;
      targetIdByKey[key] = newId;
    }

    // 成员：collection_id 经映射改写后 INSERT OR IGNORE（复合主键去重）。命中本地成员
    // 移出墓碑（同自然键 + 成员键）的成员跳过——防旧备份复活用户已移出的成员（任务7）。
    final bool srcHasPinned = await _srcColumnExists(
      'media_collection_items',
      'pinned_by_user',
    );
    final List<QueryRow> srcItems = await _db
        .customSelect(
          'SELECT collection_id, media_type, entry_key, sort_index'
          '${srcHasPinned ? ', pinned_by_user' : ''} '
          'FROM $_srcAlias.media_collection_items',
        )
        .get();
    // game 成员的 entry_key 是 src 的 galgames.id：与标签 / 会话 / 学习段同律，经
    // [_gameMapTable] 落到本机游戏 id；无宿主的成员跳过（否则落成永久孤儿）。
    final Map<String, String> gameIdMap = await _readGameIdMap();
    for (final QueryRow it in srcItems) {
      final int srcCollectionId = it.read<int>('collection_id');
      final int? tgt = srcToTargetId[srcCollectionId];
      if (tgt == null) continue; // 合集被删除墓碑跳过或未映射：连带跳过成员。
      final String mediaType = it.read<String>('media_type');
      String entryKey = it.read<String>('entry_key');
      if (mediaType == MediaKind.game.dbValue) {
        final String? mapped = gameIdMap[entryKey];
        if (mapped == null) continue;
        entryKey = mapped;
      }
      final bool isEpub = mediaType == MediaKind.epub.dbValue;
      // 墓碑匹配在 bookKey 域：本地成员墓碑 entry_key 冻结在 bookKey 域（§4），
      // src epub 成员先归一再比；非 epub 键值自身即稳定键，直比。
      final String tombstoneKey = isEpub
          ? normalizeEpubToBookKey(entryKey)
          : entryKey;
      final (String, String)? natural = srcIdToNatural[srcCollectionId];
      if (natural != null &&
          removedMemberKeys.contains((
            natural.$1,
            natural.$2,
            mediaType,
            tombstoneKey,
          ))) {
        continue; // 成员移出墓碑命中：跳过（防复活已移出成员）。
      }
      // 落库键：epub 三级回落换到本库键域；同书的 uid 行与透传 bookKey 行换键后
      // 可能收敛为同一键——复合 PK 上的 INSERT OR IGNORE 顺带去重。
      // v159 pinned_by_user 取或：备份里是 1 就升到 1，本机已是 1 的不降（旧备份
      // 没有这一列按 0）。
      await _db.customStatement(
        'INSERT INTO media_collection_items '
        '(collection_id, media_type, entry_key, sort_index, pinned_by_user) '
        'VALUES (?, ?, ?, ?, ?) '
        'ON CONFLICT (collection_id, media_type, entry_key) DO UPDATE SET '
        'pinned_by_user = MAX(pinned_by_user, excluded.pinned_by_user)',
        <Object?>[
          tgt,
          mediaType,
          isEpub ? rekeyEpubEntryKey(entryKey) : entryKey,
          it.read<int>('sort_index'),
          srcHasPinned && (it.read<int>('pinned_by_user') != 0) ? 1 : 0,
        ],
      );
    }
  }

  /// [_gameMapTable] 读成 Dart 映射（src game id → 本机 game id），给逐行 Dart
  /// 侧合并（合集成员）用；SQL 侧合并直接 JOIN 该表。
  Future<Map<String, String>> _readGameIdMap() async {
    final List<QueryRow> rows = await _db
        .customSelect('SELECT src_id, dst_id FROM $_gameMapTable')
        .get();
    return <String, String>{
      for (final QueryRow r in rows)
        r.read<String>('src_id'): r.read<String>('dst_id'),
    };
  }

  /// 目标（当前设备）DB 是否有名为 [table] 的表。与 [_srcTableExists] 对称，但查
  /// 目标库 `sqlite_master`（合集墓碑表 collection_member_tombstones 是本地防复活证据；
  /// merge 前两库都已迁到当前 schema，正常必有此表——防御性判存，与 src 侧同纪律）。
  Future<bool> _tableExists(String table) async {
    final QueryRow? row = await _db
        .customSelect(
          "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
          variables: <Variable<Object>>[Variable<String>(table)],
        )
        .getSingleOrNull();
    return row != null;
  }

  /// 自然键：name 与 collection_type 以 NUL 分隔（两者都不含 NUL），避免拼接歧义。
  static String _collectionKey(String name, String type) => '$name\u0000$type';

  /// 目标 media_collections 的下一个 sort_order（现有最大 +1，空表 0）。
  Future<int> _nextTargetCollectionSortOrder() async {
    final QueryRow row = await _db
        .customSelect(
          'SELECT COALESCE(MAX(sort_order), -1) AS m FROM media_collections',
        )
        .getSingle();
    return row.read<int>('m') + 1;
  }

  /// 把备份里同名合集行 [src] 的整理身份并进本库合集 [targetId]。
  Future<void> _mergeOrganizeIdentityInto(int targetId, QueryRow src) async {
    // 只补缺：不改本机既有合集的身份。
    if (_fillMissingOnly) return;
    final QueryRow? t = await _db
        .customSelect(
          'SELECT origin, organize_key, organize_aliases FROM media_collections '
          'WHERE id = ?',
          variables: <Variable<Object>>[Variable<int>(targetId)],
        )
        .getSingleOrNull();
    if (t == null) return;
    final ({String? key, Set<String> aliases}) identity = mergeOrganizeIdentity(
      keyA: t.read<String?>('organize_key'),
      aliasesA: decodeOrganizeAliases(t.read<String>('organize_aliases')),
      keyB: src.read<String?>('organize_key'),
      aliasesB: decodeOrganizeAliases(src.read<String>('organize_aliases')),
    );
    await _db.customUpdate(
      'UPDATE media_collections SET origin = ?, organize_key = ?, '
      'organize_aliases = ? WHERE id = ?',
      variables: <Variable<Object>>[
        Variable<String>(
          CollectionOrigin.merge(
            CollectionOrigin.parse(t.read<String>('origin')),
            CollectionOrigin.parse(src.read<String>('origin')),
          ).dbValue,
        ),
        Variable<String>(identity.key),
        Variable<String>(encodeOrganizeAliases(identity.aliases)),
        Variable<int>(targetId),
      ],
    );
  }

  /// src(备份)库的 [table] 是否有 [column] 列。
  Future<bool> _srcColumnExists(String table, String column) async {
    final List<QueryRow> rows = await _db
        .customSelect('PRAGMA $_srcAlias.table_info($table)')
        .get();
    return rows.any((QueryRow r) => r.read<String>('name') == column);
  }

  /// src(备份)库是否有名为 [table] 的表（防旧备份缺合集表时 SELECT 崩溃）。
  Future<bool> _srcTableExists(String table) async {
    final QueryRow? row = await _db
        .customSelect(
          'SELECT 1 FROM $_srcAlias.sqlite_master '
          "WHERE type = 'table' AND name = ?",
          variables: <Variable<Object>>[Variable<String>(table)],
        )
        .getSingleOrNull();
    return row != null;
  }

  /// AudioCues: import only cues for book_keys with no existing cues in the
  /// target (idempotent, no duplicate streams).
  Future<void> _insertAudioCues() async {
    await _assertIntegerForeignKeysRemapped('audio_cues');
    final List<String> cols = await _columnsExceptId('audio_cues');
    final String colList = cols.join(', ');
    await _db.customStatement(
      'INSERT INTO audio_cues ($colList) '
      'SELECT $colList FROM $_srcAlias.audio_cues AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM audio_cues AS t '
      'WHERE t.book_key = s.book_key) '
      // TODO-1195 part B: never bring back a deleted book's cues.
      'AND s.book_key NOT IN $_blockedBookKeysSubquery',
    );
  }

  /// Reader positions LWW: a src row wins only when the target lacks a row for
  /// that book(uid), or the src `updated_at` is strictly greater. v82 起
  /// book_uid 经 [_srcBookUidRekey] 双侧换键（两库随机 uid 不可直比）。
  /// 「更新」按 [_srcStampNewer]（毒戳按 0），落地的戳经 [_landedStamp] 截断（BUG-5612）。
  Future<void> _mergeReaderPositions() async {
    final List<String> cols = await _columnsExceptId('reader_positions');
    final String colList = cols.join(', ');
    String srcValue(String c) => switch (c) {
      '"book_uid"' => _srcBookUidRekey,
      '"updated_at"' => _landedStamp('s.$c'),
      _ => 's.$c',
    };
    final String selList = cols.map(srcValue).join(', ');
    await _db.customStatement(
      'INSERT INTO reader_positions ($colList) '
      'SELECT $selList FROM $_srcAlias.reader_positions AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM reader_positions AS t '
      'WHERE t.book_uid = $_srcBookUidRekey) '
      // TODO-1195 part B: never re-add a deleted book's reading position.
      'AND $_srcBookKeyForTombstone NOT IN $_blockedBookKeysSubquery',
    );
    final String setClause = cols
        .where((String c) => c != '"book_uid"')
        .map(
          (String c) =>
              '$c = ('
              'SELECT ${srcValue(c)} FROM $_srcAlias.reader_positions AS s '
              'WHERE $_srcBookUidRekey = reader_positions.book_uid)',
        )
        .join(', ');
    if (_fillMissingOnly) return;
    await _db.customStatement(
      'UPDATE reader_positions SET $setClause '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.reader_positions AS s '
      'WHERE $_srcBookUidRekey = reader_positions.book_uid '
      'AND ${_srcStampNewer('s.updated_at', 'reader_positions.updated_at')})',
    );
  }

  /// ReadingStatistics MAX-union per {title, dateKey} bucket. Grouping is by
  /// {title, date_key} so a dateKey with many titles is never folded into one.
  Future<void> _mergeReadingStatistics() async {
    await _db.customStatement(
      'INSERT INTO reading_statistics '
      '(title, date_key, characters_read, reading_time_ms, '
      'last_statistic_modified) '
      'SELECT title, date_key, characters_read, reading_time_ms, '
      'last_statistic_modified FROM $_srcAlias.reading_statistics AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM reading_statistics AS t '
      'WHERE t.title = s.title AND t.date_key = s.date_key) '
      // TODO-1204 后续：用户删过该书统计（book 墓碑）→ 旧备份不得复活它。
      'AND s.title NOT IN (SELECT title FROM statistics_tombstones '
      "WHERE source_type = 'book')",
    );
    if (_fillMissingOnly) return;
    await _db.customStatement(
      'UPDATE reading_statistics SET '
      'characters_read = MAX(characters_read, ('
      'SELECT s.characters_read FROM $_srcAlias.reading_statistics AS s '
      'WHERE s.title = reading_statistics.title '
      'AND s.date_key = reading_statistics.date_key)), '
      'reading_time_ms = MAX(reading_time_ms, ('
      'SELECT s.reading_time_ms FROM $_srcAlias.reading_statistics AS s '
      'WHERE s.title = reading_statistics.title '
      'AND s.date_key = reading_statistics.date_key)), '
      'last_statistic_modified = MAX(last_statistic_modified, ('
      'SELECT s.last_statistic_modified FROM $_srcAlias.reading_statistics AS s '
      'WHERE s.title = reading_statistics.title '
      'AND s.date_key = reading_statistics.date_key)) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.reading_statistics AS s '
      'WHERE s.title = reading_statistics.title '
      'AND s.date_key = reading_statistics.date_key)',
    );
  }

  /// VideoWatchStatistics MAX-union。v39 合并键 = (mergeKey, dateKey)，其中
  /// mergeKey = book_uid（新行）/ 'title:'+title（迁移遗留 NULL-uid 行回退）——
  /// 同名不同视频各行独立合并，不再按裸 (title,dateKey) 互相吞并。备份源可能是
  /// v39 前导出（无 book_uid 列值 → NULL → 回退 title 键，与旧行为一致）。
  /// 'title:' 前缀防 NULL 回退键与真实 uid 空间相撞（uid 形如 'video/...'）。
  static const String _watchKeyT = "COALESCE(t.book_uid, 'title:' || t.title)";
  static const String _watchKeyS = "COALESCE(s.book_uid, 'title:' || s.title)";

  Future<void> _mergeVideoWatchStatistics() async {
    await _db.customStatement(
      'INSERT INTO video_watch_statistics '
      '(title, book_uid, date_key, subtitle_chars, watch_time_ms, '
      'last_modified) '
      'SELECT title, book_uid, date_key, subtitle_chars, watch_time_ms, '
      'last_modified '
      'FROM $_srcAlias.video_watch_statistics AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM video_watch_statistics AS t '
      'WHERE $_watchKeyT = $_watchKeyS AND t.date_key = s.date_key) '
      // TODO-1204 后续：用户删过该视频统计（video 墓碑）→ 旧备份不得复活它。
      'AND s.title NOT IN (SELECT title FROM statistics_tombstones '
      "WHERE source_type = 'video')",
    );
    if (_fillMissingOnly) return;
    await _db.customStatement(
      'UPDATE video_watch_statistics AS t SET '
      'subtitle_chars = MAX(t.subtitle_chars, ('
      'SELECT s.subtitle_chars FROM $_srcAlias.video_watch_statistics AS s '
      'WHERE $_watchKeyS = $_watchKeyT '
      'AND s.date_key = t.date_key)), '
      'watch_time_ms = MAX(t.watch_time_ms, ('
      'SELECT s.watch_time_ms FROM $_srcAlias.video_watch_statistics AS s '
      'WHERE $_watchKeyS = $_watchKeyT '
      'AND s.date_key = t.date_key)), '
      'last_modified = MAX(t.last_modified, ('
      'SELECT s.last_modified FROM $_srcAlias.video_watch_statistics AS s '
      'WHERE $_watchKeyS = $_watchKeyT '
      'AND s.date_key = t.date_key)) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.video_watch_statistics AS s '
      'WHERE $_watchKeyS = $_watchKeyT '
      'AND s.date_key = t.date_key)',
    );
  }

  /// Hourly logs MAX-union per [keyColumns]（阅读表 {date_key, hour, format}，
  /// 视频表 {date_key, hour}）。[valueColumn] is the single duration column
  /// (reading_time_ms / watch_time_ms).
  Future<void> _mergeHourlyLogs(
    String table,
    String valueColumn, {
    required List<String> keyColumns,
  }) async {
    final String keyList = keyColumns.join(', ');
    final String tEqS = keyColumns
        .map((String c) => 't.$c = s.$c')
        .join(' AND ');
    final String sEqTable = keyColumns
        .map((String c) => 's.$c = $table.$c')
        .join(' AND ');
    await _db.customStatement(
      'INSERT INTO $table ($keyList, $valueColumn) '
      'SELECT $keyList, $valueColumn FROM $_srcAlias.$table AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM $table AS t '
      'WHERE $tEqS)',
    );
    if (_fillMissingOnly) return;
    await _db.customStatement(
      'UPDATE $table SET '
      '$valueColumn = MAX($valueColumn, ('
      'SELECT s.$valueColumn FROM $_srcAlias.$table AS s '
      'WHERE $sEqTable)) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.$table AS s '
      'WHERE $sEqTable)',
    );
  }

  /// MiningStatistics MAX-union per {sourceType, dateKey} -- MAX, never SUM, so
  /// a re-import of the same backup stays idempotent (mirrors setMiningCount).
  Future<void> _mergeMiningStatistics() async {
    await _db.customStatement(
      'INSERT INTO mining_statistics (source_type, date_key, "count") '
      'SELECT source_type, date_key, "count" FROM $_srcAlias.mining_statistics '
      'AS s WHERE NOT EXISTS (SELECT 1 FROM mining_statistics AS t '
      'WHERE t.source_type = s.source_type AND t.date_key = s.date_key)',
    );
    if (_fillMissingOnly) return;
    await _db.customStatement(
      'UPDATE mining_statistics SET "count" = MAX("count", ('
      'SELECT s."count" FROM $_srcAlias.mining_statistics AS s '
      'WHERE s.source_type = mining_statistics.source_type '
      'AND s.date_key = mining_statistics.date_key)) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.mining_statistics AS s '
      'WHERE s.source_type = mining_statistics.source_type '
      'AND s.date_key = mining_statistics.date_key)',
    );
  }

  /// LookupMiningCounters MAX-union（TODO-1204；v76 起身份感知）。
  ///
  /// v76 把 book_key 收进唯一键 {book_key, title, source_type, date_key} 后，
  /// 同 title 可以有多行（per-uid 行 + '' 无身份行），旧的三列键合并会双向出错：
  /// src 身份行被 NOT EXISTS 静默丢弃；UPDATE 把同 title 每一行抬到标量子查询值
  /// → 计数膨胀且不确定。修法与 [_mergeVideoWatchStatistics] 的 v39 身份感知
  /// **完全同律**：桶身份 = 表唯一键（'' 无身份桶就是普通桶，只与对侧的 '' 桶
  /// MAX 合并，绝不跨桶比较/塌缩）——INSERT 缺失桶、逐列 MAX 既有桶，重导幂等。
  /// src 侧在 ATTACH 前已迁到当前 schema（book_key 已 NOT NULL），COALESCE 仅
  /// 防御性归一。
  ///
  /// 迁移边界的已知精度限制（与 v39 watch 合并同款、同理由）：同一段活动在两侧
  /// 落在不同桶里（一侧迁移回填出身份、另一侧仍是 '' 桶）时按两个桶各自并入，
  /// 汇总可能偏高——桶间归属不可判，宁可保留全部数据也不瞎塌；展示层的身份分组
  /// 会把歧义 '' 桶按 unique-title 判据归并或单列。
  ///
  /// This has NO book_tombstones guard (per-title activity, not per-book_key
  /// content), but DOES honour statistics_tombstones (TODO-1204 后续): once the
  /// user explicitly deleted a book/video's stats in the stats page, an old
  /// backup must not resurrect its lookup/mine counters. The INSERT below skips
  /// tombstoned (title, source_type); the UPDATE only touches buckets the
  /// target already has (deleted buckets are gone), so it needs no guard.
  Future<void> _mergeLookupMiningCounters() async {
    const String srcKey = "COALESCE(s.book_key, '')";
    await _db.customStatement(
      'INSERT INTO lookup_mining_counters '
      '(book_key, title, source_type, date_key, lookup_count, mine_count) '
      'SELECT $srcKey, title, source_type, date_key, '
      'lookup_count, mine_count '
      'FROM $_srcAlias.lookup_mining_counters AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM lookup_mining_counters AS t '
      'WHERE t.book_key = $srcKey AND t.title = s.title '
      'AND t.source_type = s.source_type AND t.date_key = s.date_key) '
      // TODO-1204 后续：用户删过该 (title, sourceType) 统计 → 旧备份不得复活其计数。
      'AND NOT EXISTS (SELECT 1 FROM statistics_tombstones st '
      'WHERE st.title = s.title AND st.source_type = s.source_type)',
    );
    if (_fillMissingOnly) return;
    await _db.customStatement(
      'UPDATE lookup_mining_counters SET '
      'lookup_count = MAX(lookup_count, ('
      'SELECT s.lookup_count FROM $_srcAlias.lookup_mining_counters AS s '
      'WHERE $srcKey = lookup_mining_counters.book_key '
      'AND s.title = lookup_mining_counters.title '
      'AND s.source_type = lookup_mining_counters.source_type '
      'AND s.date_key = lookup_mining_counters.date_key)), '
      'mine_count = MAX(mine_count, ('
      'SELECT s.mine_count FROM $_srcAlias.lookup_mining_counters AS s '
      'WHERE $srcKey = lookup_mining_counters.book_key '
      'AND s.title = lookup_mining_counters.title '
      'AND s.source_type = lookup_mining_counters.source_type '
      'AND s.date_key = lookup_mining_counters.date_key)) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.lookup_mining_counters AS s '
      'WHERE $srcKey = lookup_mining_counters.book_key '
      'AND s.title = lookup_mining_counters.title '
      'AND s.source_type = lookup_mining_counters.source_type '
      'AND s.date_key = lookup_mining_counters.date_key)',
    );
  }

  /// FavoriteWords dedupe-UNION by {expression, reading, sourceType} (declared
  /// unique key -> the duplicate is dropped, the earlier createdAt kept).
  Future<void> _mergeFavoriteWords() async {
    final List<String> cols = await _columnsExceptId('favorite_words');
    final String colList = cols.join(', ');
    await _db.customStatement(
      'INSERT INTO favorite_words ($colList) '
      'SELECT $colList FROM $_srcAlias.favorite_words AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM favorite_words AS t '
      'WHERE t.expression = s.expression AND t.reading = s.reading '
      'AND t.source_type = s.source_type)',
    );
  }

  /// v128 内置浏览器历史：按 url 并集（与聚合快照 `mergeWebHistory` 同律：次数取大、
  /// 最近访问取大、标题跟较新的访问走）。本机删过的（被本机 `webhistory` 墓碑压制，判据
  /// [isWebHistorySuppressed]）不从旧备份复活——与 book_tombstones「旧备份不复活已删」
  /// 同一纪律，读的是**本机**墓碑。
  Future<void> _mergeWebBrowserHistory() async {
    if (!await _srcTableExists('web_browser_history')) return;
    final Map<String, int> tombstones = <String, int>{
      for (final SyncDeletionTombstoneRow row
          in await _db.getSyncDeletionTombstonesOfType(
            SyncTombstoneKind.webhistory.dbValue,
          ))
        row.itemKey: row.deletedAt,
    };
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT url, title, last_visited_at, visit_count '
          'FROM $_srcAlias.web_browser_history',
        )
        .get();
    for (final QueryRow r in rows) {
      final String url = r.read<String>('url');
      final int lastVisitedAt = r.read<int>('last_visited_at');
      if (isWebHistorySuppressed(
        url: url,
        lastVisitedAt: lastVisitedAt,
        tombstones: tombstones,
      )) {
        continue;
      }
      await _db.mergeWebBrowserHistoryEntry(
        url: url,
        title: r.read<String>('title'),
        lastVisitedAt: lastVisitedAt,
        visitCount: r.read<int>('visit_count'),
      );
    }
  }

  /// v128 内置浏览器书签 / 文件夹：按 uid LWW 并入（父级按 uid 换成本机 id，父级先落），
  /// 本机墓碑严格压制（`deletedAt > updatedAt`）的不复活。
  Future<void> _mergeWebBrowserBookmarks() async {
    if (!await _srcTableExists('web_browser_bookmarks')) return;
    final Map<String, int> tombstones = <String, int>{
      for (final SyncDeletionTombstoneRow row
          in await _db.getSyncDeletionTombstonesOfType(
            SyncTombstoneKind.webbookmark.dbValue,
          ))
        row.itemKey: row.deletedAt,
    };
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT s.uid, s.title, s.url, p.uid AS parent_uid, s.position, '
          's.created_at, s.updated_at '
          'FROM $_srcAlias.web_browser_bookmarks AS s '
          'LEFT JOIN $_srcAlias.web_browser_bookmarks AS p ON p.id = s.parent_id',
        )
        .get();
    final List<QueryRow> pending = <QueryRow>[
      for (final QueryRow r in rows)
        if ((tombstones[r.read<String>('uid')] ?? 0) <=
            r.read<int>('updated_at'))
          r,
    ];
    final Set<String> inBackup = <String>{
      for (final QueryRow r in pending) r.read<String>('uid'),
    };
    final Set<String> placed = <String>{};
    Future<void> place(QueryRow r) async {
      await _db.upsertWebBrowserBookmarkFromSync(
        uid: r.read<String>('uid'),
        title: r.read<String>('title'),
        url: r.read<String?>('url'),
        parentUid: r.read<String?>('parent_uid'),
        position: r.read<int>('position'),
        createdAt: r.read<int>('created_at'),
        updatedAt: r.read<int>('updated_at'),
      );
      placed.add(r.read<String>('uid'));
    }

    bool progressed = true;
    while (pending.isNotEmpty && progressed) {
      progressed = false;
      for (final QueryRow r in List<QueryRow>.of(pending)) {
        final String? parent = r.read<String?>('parent_uid');
        if (parent != null &&
            inBackup.contains(parent) &&
            !placed.contains(parent)) {
          continue;
        }
        await place(r);
        pending.remove(r);
        progressed = true;
      }
    }
    for (final QueryRow r in pending) {
      await place(r);
    }
  }

  /// MinedSentences have NO unique constraint, so INSERT OR IGNORE would never
  /// dedupe. Dedupe by content fingerprint {source, date_key, expression,
  /// reading, created_at} via NOT EXISTS (select-then-insert at SQL scope).
  Future<void> _mergeMinedSentences() async {
    final List<String> cols = await _columnsExceptId('mined_sentences');
    final String colList = cols.join(', ');
    await _db.customStatement(
      'INSERT INTO mined_sentences ($colList) '
      'SELECT $colList FROM $_srcAlias.mined_sentences AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM mined_sentences AS t '
      'WHERE t.source = s.source AND t.date_key = s.date_key '
      'AND t.expression = s.expression AND t.reading = s.reading '
      'AND t.created_at = s.created_at)',
    );
  }

  /// ActivityEvents dedupe-UNION（session 粒度事实流，与 [_mergeMinedSentences]
  /// 同形：无唯一约束，按内容指纹 NOT EXISTS 去重插入）。
  ///
  /// 自然键 = {event_type, media_type, title, timestamp_ms}：timestamp_ms 是
  /// session 落库的精确毫秒时刻，同型、同媒体、同题、同毫秒即同一事件——重导
  /// 同一备份幂等，两台设备各自的真实 session 几乎不可能四元全撞。media_key
  /// 刻意不进键：它是 nullable 的打开锚点（书=bookKey、视频=bookUid），跨库/
  /// 跨版本身份空间可能不同，进键会把同一事件在两侧判成两条。行本身原样搬运
  /// （含 media_key），dateKey 与 timestamp_ms 同行同源，无需重算。
  ///
  /// 不产投影：activity 行只是时间线事实，投影表（reading_statistics 等）由
  /// 上面各自的 MAX-union 独立合并，绝不从这里派生（防双计）。
  ///
  /// 无 statistics_tombstones 守卫：activity 删除对称性是尚未拍板的独立任务
  /// （P4 B2——本地删除路径 deleteActivityEventsForTitle 目前零生产调用方），
  /// 本地都不删，合并侧守卫没有语义可对齐；B2 落地时同步补。
  ///
  /// 代价：target 无 {event_type, ...} 复合索引，NOT EXISTS 对每条 src 行走
  /// 全表扫描（O(src×target)）。activity 是 session 粒度（每天几行~几十行），
  /// 年级数据也在万行内，SQLite 毫秒级，不值得为 merge 加索引。
  /// v92 学习事实段（`study_segments`）+ 按身份墓碑（`study_segment_tombstones`）。
  ///
  /// 语义与在线同步 [AggregateMergeService.mergeStudySegments] /
  /// [AggregateMergeService.arbitrateStudySegments] 完全一致，只是写成 SQL：
  ///  ① 墓碑并集取 max deletedAt（碑戳只增不减，永不退场）；
  ///  ② 段按 uid：目标没有 → 插；两边都有且 src.updated_at 严格更新 → 整行覆盖
  ///     （LWW，同值重放 no-op）；
  ///  ③ 删掉目标里被（合并后）墓碑压制的段（`start_at < deleted_at`，
  ///     BUG-2214 / BUG-2220：删除之前开始的段出局，之后开始的存活）。
  /// 游戏段 / 碑的 media_key 是 src 的 galgames.id，经 [_gameMapTable] 落到本机
  /// 对应游戏；没有宿主的游戏行跳过（不造悬空键）。
  /// 旧备份（v92 前）没有这两张表：ATTACH 前已迁到当前 schema，两侧必有表。
  ///
  /// v105：段与碑都带 `profile_id`，经 [_profileMapJoin] 按 Profile 名落到本机
  /// id（src 无归属的落当前激活 Profile）；LWW 覆盖**不改**已有段的归属（与 DAO
  /// `upsertStudySegmentsIfNewer` 同律）；碑只压同 Profile 的段。
  Future<void> _mergeStudySegments() async {
    final String key = _mappedMediaKey('s', 'm');
    final String join = _gameMapJoin('s', 'm');
    final String hasHost = _hasHost('s', 'm');
    final String profileJoin = _profileMapJoin('s', 'sp', 'tp');
    final String profileId = await _mappedProfileId('s', 'sp', 'tp');
    // 只补缺：不引入源库的删除碑（会删掉本机既有段）。
    if (!_fillMissingOnly) {
      // 几个 src 游戏可能映射到同一个本机游戏 → 同 (profile, kind, key) 多条碑，取 MAX。
      // 碑戳与段戳同一毒戳纪律（[_srcStampNewer] / [_landedStamp]，与 DAO
      // `upsertStudySegmentTombstone` 同口径）：备份里的未来删除戳截断后落地，不会
      // 把删除之后才开始的段一并压掉；本机已存的毒戳碑被备份里的正常碑盖掉。
      await _db.customStatement(
        'INSERT OR IGNORE INTO study_segment_tombstones '
        '(profile_id, media_kind, media_key, deleted_at) '
        'SELECT $profileId, s.media_kind, $key, '
        '${_landedStamp('MAX(s.deleted_at)')} '
        'FROM $_srcAlias.study_segment_tombstones AS s $join$profileJoin'
        'WHERE $hasHost '
        'GROUP BY $profileId, s.media_kind, $key',
      );
      await _db.customStatement(
        'UPDATE study_segment_tombstones SET deleted_at = ('
        'SELECT ${_landedStamp('MAX(s.deleted_at)')} '
        'FROM $_srcAlias.study_segment_tombstones AS s $join$profileJoin'
        'WHERE $profileId = study_segment_tombstones.profile_id '
        'AND s.media_kind = study_segment_tombstones.media_kind '
        'AND $key = study_segment_tombstones.media_key '
        'AND ${_srcStampNewer('s.deleted_at', 'study_segment_tombstones.deleted_at')}) '
        'WHERE EXISTS (SELECT 1 '
        'FROM $_srcAlias.study_segment_tombstones AS s $join$profileJoin'
        'WHERE $profileId = study_segment_tombstones.profile_id '
        'AND s.media_kind = study_segment_tombstones.media_kind '
        'AND $key = study_segment_tombstones.media_key '
        'AND ${_srcStampNewer('s.deleted_at', 'study_segment_tombstones.deleted_at')})',
      );
    }
    final List<String> cols = <String>[
      'uid',
      'device_id',
      'media_kind',
      'media_key',
      'format',
      'title',
      'start_at',
      'end_at',
      'date_key',
      'hour',
      'duration_ms',
      'chars',
      'pages',
      'lookups',
      'updated_at',
      'profile_id',
    ];
    // v178 前的备份没有 lookups 列：按 0 并入（那时查词全在按天计数表里）。
    final bool srcHasLookups = await _srcColumnExists(
      'study_segments',
      'lookups',
    );
    String srcCol(String c) => switch (c) {
      'media_key' => '$key AS media_key',
      'profile_id' => '$profileId AS profile_id',
      'lookups' when !srcHasLookups => '0 AS lookups',
      'updated_at' => '${_landedStamp('s.updated_at')} AS updated_at',
      _ => 's.$c',
    };
    final String colList = cols.join(', ');
    final String srcColList = cols.map(srcCol).join(', ');
    await _db.customStatement(
      'INSERT INTO study_segments ($colList) '
      'SELECT $srcColList FROM $_srcAlias.study_segments AS s $join$profileJoin'
      'WHERE $hasHost '
      'AND NOT EXISTS (SELECT 1 FROM study_segments AS t WHERE t.uid = s.uid)',
    );
    // 归属不随 LWW 改：profile_id 不在 SET 列里。
    final String setClause = cols
        .where((String c) => c != 'uid' && c != 'profile_id')
        .map(
          (String c) =>
              '$c = (SELECT ${srcCol(c)} FROM $_srcAlias.study_segments AS s '
              '${c == 'media_key' ? join : ''}'
              'WHERE s.uid = study_segments.uid)',
        )
        .join(', ');
    if (!_fillMissingOnly) {
      await _db.customStatement(
        'UPDATE study_segments SET $setClause '
        'WHERE EXISTS (SELECT 1 FROM $_srcAlias.study_segments AS s $join'
        'WHERE s.uid = study_segments.uid AND $hasHost '
        'AND ${_srcStampNewer('s.updated_at', 'study_segments.updated_at')})',
      );
    }
    await _db.customStatement(
      'DELETE FROM study_segments WHERE EXISTS ('
      'SELECT 1 FROM study_segment_tombstones AS t '
      'WHERE t.profile_id = study_segments.profile_id '
      'AND t.media_kind = study_segments.media_kind '
      'AND t.media_key = study_segments.media_key '
      'AND t.deleted_at > study_segments.start_at)',
    );
  }

  /// ActivityEvents dedupe-UNION（语义见 [_mergeStudySegments] 上方的成段说明）。
  /// game 行的 media_key 是 src 的 galgames.id：经 [_gameMapTable] 落到本机游戏；
  /// 带 key 却无宿主的跳过，legacy 的无 key（只有 title）行原样并入。
  Future<void> _mergeActivityEvents() async {
    final List<String> cols = await _columnsExceptId('activity_events');
    final String colList = cols.join(', ');
    final String key = _mappedMediaKey('s', 'm');
    final String srcColList = cols
        .map((String c) => c == '"media_key"' ? '$key AS media_key' : 's.$c')
        .join(', ');
    await _db.customStatement(
      'INSERT INTO activity_events ($colList) '
      'SELECT $srcColList FROM $_srcAlias.activity_events AS s '
      '${_gameMapJoin('s', 'm', kindColumn: 'media_type')}'
      "WHERE (s.media_type <> '$kActivityMediaGame' OR s.media_key IS NULL "
      'OR m.dst_id IS NOT NULL) '
      'AND NOT EXISTS (SELECT 1 FROM activity_events AS t '
      'WHERE t.event_type = s.event_type AND t.media_type = s.media_type '
      'AND t.title = s.title AND t.timestamp_ms = s.timestamp_ms)',
    );
  }

  /// Favorite SENTENCES dedupe-UNION（v166 起是 `favorite_sentences` 表；备份库在
  /// ATTACH 前已迁到当前 schema，旧备份偏好里的 JSON 列表已由 v166 搬进表）。去重
  /// 并集只由纯函数 [AggregateMergeService.mergeFavoriteSentences] 决定（与在线同步
  /// 同一语义），结果整表写回（与现有内容相同则不写）。
  ///
  /// 备份没有收藏句 = 不动本机。跑在合并事务里，失败随整个合并回滚。
  Future<void> _mergeFavoriteSentences() async {
    if (!await _srcTableExists('favorite_sentences')) return;
    final List<FavoriteSentence> remote = <FavoriteSentence>[
      for (final QueryRow row
          in await _db
              .customSelect('SELECT * FROM $_srcAlias.favorite_sentences')
              .get())
        FavoriteSentenceRepository.fromRow(_db.favoriteSentences.map(row.data)),
    ];
    if (remote.isEmpty) return;
    final FavoriteSentenceRepository repo = FavoriteSentenceRepository(_db);
    await repo.replaceAll(
      AggregateMergeService.mergeFavoriteSentences(await repo.getAll(), remote),
    );
  }

  /// BookTags UNION by name (device keeps its own tag row + id on a name clash),
  /// then the unified tag_assignments with the src tagId REMAPPED to the target
  /// id resolved by tag name. Owner rows must already be merged.
  ///
  /// v79（五表合一 + 用户令全 kind 合并）：src 在 ATTACH 前已迁到当前 schema，
  /// 五张旧映射表已并成 tag_assignments——这里按 kind 分三路：
  ///  - epub/srt/video 直键：entry_key 本身跨库可比（bookKey / srt uid /
  ///    bookUid），宿主存在性逐 kind 校验后直插；
  ///  - game：entry_key 是 src 的 galgames.id，经 [_gameMapTable]（同 id /
  ///    刮削身份 / exe 路径三级匹配 + games 勾选时新插入的游戏）落到本机游戏。
  ///    旧版这里有「直键 + 刮削身份二跳」两条路，现在与游戏行合并共用一张映射
  ///    表；无宿主的游戏标签行仍丢（按名猜会打到别的游戏头上，宁缺毋错）；
  ///  - collection：src 本地 id 无跨库意义，经 media_collections
  ///    (name, collection_type) 自然键映射到 target id（JOIN 不命中——被删除
  ///    墓碑跳过、target 无同名合集——天然不插入）。
  /// added_at 随行携带（缺失桶落 src 时钟；已存在桶保 target 时钟，additive
  /// union 语义同旧版）。
  Future<void> _mergeTagsAndMappings() async {
    await _db.customStatement(
      'INSERT INTO book_tags (name, color_value, sort_order, created_at) '
      'SELECT name, color_value, sort_order, created_at '
      'FROM $_srcAlias.book_tags AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM book_tags AS t WHERE t.name = s.name)',
    );
    await _db.customStatement(
      'INSERT INTO tag_assignments (media_kind, entry_key, tag_id, added_at) '
      'SELECT sm.media_kind, sm.entry_key, tt.id, sm.added_at '
      'FROM $_srcAlias.tag_assignments AS sm '
      'JOIN $_srcAlias.book_tags AS st ON st.id = sm.tag_id '
      'JOIN book_tags AS tt ON tt.name = st.name '
      'WHERE ('
      "(sm.media_kind = 'epub' AND EXISTS "
      '(SELECT 1 FROM epub_books AS b WHERE b.book_key = sm.entry_key)) '
      "OR (sm.media_kind = 'srt' AND EXISTS "
      '(SELECT 1 FROM srt_books AS sb WHERE sb.uid = sm.entry_key)) '
      "OR (sm.media_kind = 'video' AND EXISTS "
      '(SELECT 1 FROM video_books AS v WHERE v.book_uid = sm.entry_key))'
      ') '
      'AND NOT EXISTS (SELECT 1 FROM tag_assignments AS m '
      'WHERE m.media_kind = sm.media_kind AND m.entry_key = sm.entry_key '
      'AND m.tag_id = tt.id)',
    );
    // game：经映射表落到本机游戏。几个 src 游戏可能映射到同一本机游戏 → 同
    // (game, tag) 多行，INSERT OR IGNORE 吃掉重复（PK = kind+entry+tag）。
    await _db.customStatement(
      'INSERT OR IGNORE INTO tag_assignments '
      '(media_kind, entry_key, tag_id, added_at) '
      "SELECT '${TagHostKind.game.dbValue}', gm.dst_id, tt.id, "
      'MIN(sm.added_at) '
      'FROM $_srcAlias.tag_assignments AS sm '
      'JOIN $_gameMapTable AS gm ON gm.src_id = sm.entry_key '
      'JOIN $_srcAlias.book_tags AS st ON st.id = sm.tag_id '
      'JOIN book_tags AS tt ON tt.name = st.name '
      "WHERE sm.media_kind = '${TagHostKind.game.dbValue}' "
      'GROUP BY gm.dst_id, tt.id',
    );
  }

  /// 合集标签映射 UNION by (合集自然键 + 标签名)——v77 起读统一表的
  /// collection kind（详见 [_mergeTagsAndMappings] doc）。owner 合集与
  /// book_tags 须已合并（本方法在 [_mergeMediaCollections] 与
  /// [_mergeTagsAndMappings] 之后调用）。
  Future<void> _mergeCollectionTags() async {
    await _db.customStatement(
      'INSERT INTO tag_assignments (media_kind, entry_key, tag_id, added_at) '
      "SELECT 'collection', CAST(tc.id AS TEXT), tt.id, sm.added_at "
      'FROM $_srcAlias.tag_assignments AS sm '
      'JOIN $_srcAlias.media_collections AS sc '
      'ON CAST(sc.id AS TEXT) = sm.entry_key '
      'JOIN media_collections AS tc '
      'ON tc.name = sc.name AND tc.collection_type = sc.collection_type '
      'JOIN $_srcAlias.book_tags AS st ON st.id = sm.tag_id '
      'JOIN book_tags AS tt ON tt.name = st.name '
      "WHERE sm.media_kind = 'collection' "
      'AND NOT EXISTS (SELECT 1 FROM tag_assignments AS m '
      "WHERE m.media_kind = 'collection' "
      'AND m.entry_key = CAST(tc.id AS TEXT) AND m.tag_id = tt.id)',
    );
  }

  /// v129 作品图谱连接：整行 LWW 并入（与互联同步同一内核
  /// [FushiDatabase.mergeRemoteMediaLink]，含否决墓碑）。端点按种类重映射到本机
  /// 身份：合集 id 经合集自然键、游戏 id 经 [_gameMapTable]；书 / 视频 / 音乐 /
  /// 有声书键本就跨端稳定，原样保留。本机落不了地的合集 / 游戏端点跳过。
  Future<void> _mergeMediaLinks() async {
    if (!await _srcTableExists('media_links')) return;
    final Map<String, String> collectionIdMap = <String, String>{};
    if (await _srcTableExists('media_collections')) {
      final List<QueryRow> pairs = await _db
          .customSelect(
            'SELECT CAST(sc.id AS TEXT) AS src_id, MIN(tc.id) AS dst_id '
            'FROM $_srcAlias.media_collections AS sc '
            'JOIN media_collections AS tc '
            'ON tc.name = sc.name AND tc.collection_type = sc.collection_type '
            'GROUP BY sc.id',
          )
          .get();
      for (final QueryRow r in pairs) {
        collectionIdMap[r.read<String>('src_id')] = r
            .read<int>('dst_id')
            .toString();
      }
    }
    final Map<String, String> gameIdMap = await _readGameIdMap();
    String? mapKey(String kind, String key) =>
        switch (MediaLinkKind.tryParse(kind)) {
          MediaLinkKind.videoCollection => collectionIdMap[key],
          MediaLinkKind.game => gameIdMap[key],
          null => null,
          _ => key,
        };
    // v159：旧备份没有 confirmed_by——只认 is_user_confirmed，未确认的当「未知」
    // 并入（不冲掉本机的 AI 生效，见 [FushiDatabase.mergeRemoteMediaLink]）。
    final bool srcHasConfirmedBy = await _srcColumnExists(
      'media_links',
      'confirmed_by',
    );
    final List<QueryRow> rows = await _db
        .customSelect('SELECT * FROM $_srcAlias.media_links')
        .get();
    for (final QueryRow r in rows) {
      final MediaLinkRelation? relation = MediaLinkRelation.tryParse(
        r.read<String>('relation'),
      );
      final MediaLinkKind? fromKind = MediaLinkKind.tryParse(
        r.read<String>('from_kind'),
      );
      final MediaLinkKind? toKind = MediaLinkKind.tryParse(
        r.read<String>('to_kind'),
      );
      if (relation == null || fromKind == null || toKind == null) continue;
      final String? fromKey = mapKey(
        fromKind.dbValue,
        r.read<String>('from_key'),
      );
      final String? toKey = mapKey(toKind.dbValue, r.read<String>('to_key'));
      if (fromKey == null || toKey == null) continue;
      if (fromKind == toKind && fromKey == toKey) continue;
      final MediaLinkId id = mediaLinkIdFor(
        relation,
        (kind: fromKind, key: fromKey),
        (kind: toKind, key: toKey),
      );
      await _db.mergeRemoteMediaLink(
        MediaLinkRow(
          fromKind: id.fromKind,
          fromKey: id.fromKey,
          relation: id.relation,
          toKind: id.toKind,
          toKey: id.toKey,
          role: r.readNullable<String>('role'),
          episodeRange: r.readNullable<String>('episode_range'),
          source: r.read<String>('source'),
          confidence: r.readNullable<double>('confidence'),
          isUserConfirmed: r.read<int>('is_user_confirmed') != 0,
          confirmedBy: srcHasConfirmedBy
              ? r.readNullable<String>('confirmed_by')
              : null,
          reason: r.readNullable<String>('reason'),
          createdAt: r.read<int>('created_at'),
          updatedAt: r.read<int>('updated_at'),
          deletedAt: r.readNullable<int>('deleted_at'),
        ),
        confirmerKnown: srcHasConfirmedBy,
      );
    }
    // 否决管一整对（不分关系与方向）：逐 id 合并完再按不变量收掉落在被否决一对上的
    // AI 生效（[FushiDatabase.enforceMediaLinkVetoes]）。
    await _db.enforceMediaLinkVetoes();
  }

  /// Profiles UNION by name (device keeps its own profile + id on a name clash),
  /// then the three child tables with src profile_id REMAPPED to the target id
  /// resolved by profile name (necessary because Profiles.id is autoincrement --
  /// FK children would otherwise dangle / cross).
  Future<void> _mergeProfilesAndChildren() async {
    await _db.customStatement(
      'INSERT INTO profiles (name, created_at, updated_at) '
      'SELECT name, created_at, updated_at FROM $_srcAlias.profiles AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM profiles AS t WHERE t.name = s.name)',
    );
    await _db.customStatement(
      'INSERT INTO profile_settings (profile_id, category, "key", "value") '
      'SELECT tp.id, sps.category, sps."key", sps."value" '
      'FROM $_srcAlias.profile_settings AS sps '
      'JOIN $_srcAlias.profiles AS sp ON sp.id = sps.profile_id '
      'JOIN profiles AS tp ON tp.name = sp.name '
      'WHERE NOT EXISTS (SELECT 1 FROM profile_settings AS m '
      'WHERE m.profile_id = tp.id AND m.category = sps.category '
      'AND m."key" = sps."key")',
    );
    await _db.customStatement(
      'INSERT INTO media_type_profiles (media_type, profile_id) '
      'SELECT smtp.media_type, tp.id '
      'FROM $_srcAlias.media_type_profiles AS smtp '
      'JOIN $_srcAlias.profiles AS sp ON sp.id = smtp.profile_id '
      'JOIN profiles AS tp ON tp.name = sp.name '
      'WHERE NOT EXISTS (SELECT 1 FROM media_type_profiles AS m '
      'WHERE m.media_type = smtp.media_type)',
    );
    await _db.customStatement(
      'INSERT INTO book_profiles (book_key, profile_id) '
      'SELECT sbp.book_key, tp.id '
      'FROM $_srcAlias.book_profiles AS sbp '
      'JOIN $_srcAlias.profiles AS sp ON sp.id = sbp.profile_id '
      'JOIN profiles AS tp ON tp.name = sp.name '
      'WHERE NOT EXISTS (SELECT 1 FROM book_profiles AS m '
      'WHERE m.book_key = sbp.book_key)',
    );
    await _db.customStatement(
      'INSERT INTO language_profiles (language_tag, profile_id) '
      'SELECT slp.language_tag, tp.id '
      'FROM $_srcAlias.language_profiles AS slp '
      'JOIN $_srcAlias.profiles AS sp ON sp.id = slp.profile_id '
      'JOIN profiles AS tp ON tp.name = sp.name '
      'WHERE NOT EXISTS (SELECT 1 FROM language_profiles AS m '
      'WHERE m.language_tag = slp.language_tag)',
    );
  }

  /// Bookmarks dedupe-union by {book_uid, section_index, norm_char_offset,
  /// created_at}, existence-guarded on epub_books(uid) so a bookmark for a book
  /// the backup omitted is skipped（v82 换键后 guard 语义不变）.
  Future<void> _mergeBookmarks() async {
    final List<String> cols = await _columnsExceptId('bookmarks');
    final String colList = cols.join(', ');
    final String selList = cols
        .map((String c) => c == '"book_uid"' ? _srcBookUidRekey : 's.$c')
        .join(', ');
    await _db.customStatement(
      'INSERT INTO bookmarks ($colList) '
      'SELECT $selList FROM $_srcAlias.bookmarks AS s '
      'WHERE EXISTS '
      '(SELECT 1 FROM epub_books AS b WHERE b.uid = $_srcBookUidRekey) '
      'AND NOT EXISTS (SELECT 1 FROM bookmarks AS t '
      'WHERE t.book_uid = $_srcBookUidRekey '
      'AND t.section_index = s.section_index '
      'AND t.norm_char_offset = s.norm_char_offset '
      'AND t.created_at = s.created_at)',
    );
  }

  /// v82：书自定义 CSS LWW 合并（per {book_uid, relative_path}，updatedAt 取
  /// 较新；重置墓碑 deleted 行同样传播）。此前该表不进 merge（src 静默丢弃）。
  /// 音乐用户数据（v130，「音乐」类别）：
  /// - 歌单：按 `playlist_uid` LWW（`updated_at` 大者胜，含软删）；备份胜出的歌单
  ///   整组替换条目（条目没有独立身份，顺序就是内容）。
  /// - 歌词：按 (track_uid, source) LWW（`updated_at`）。
  /// - MV 绑定：按 (track_uid, kind, ref) LWW（`updated_at`）。
  /// - 播放流：按 (track_uid, started_at) 去重并集。
  /// - 远程曲目（v148）：按 `track_uid` LWW（`updated_at`，含「移出音乐库」）。
  /// 曲目身份是内容派生 uid，两边同一首歌同一个 uid，无需重映射。
  Future<void> _mergeMusicUserData() async {
    if (await _srcTableExists('music_playlists')) {
      await _db.customStatement(
        'CREATE TEMP TABLE IF NOT EXISTS merge_music_pl (uid TEXT PRIMARY KEY)',
      );
      await _db.customStatement('DELETE FROM temp.merge_music_pl');
      await _db.customStatement(
        'INSERT INTO temp.merge_music_pl (uid) '
        'SELECT s.playlist_uid FROM $_srcAlias.music_playlists AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM music_playlists AS t '
        'WHERE t.playlist_uid = s.playlist_uid '
        'AND NOT (${_srcStampNewer('s.updated_at', 't.updated_at')}))',
      );
      await _db.customStatement(
        'INSERT INTO music_playlists '
        '(playlist_uid, name, rules_json, created_at, updated_at, deleted_at) '
        'SELECT s.playlist_uid, s.name, s.rules_json, s.created_at, '
        '${_landedStamp('s.updated_at')}, s.deleted_at '
        'FROM $_srcAlias.music_playlists AS s '
        'WHERE s.playlist_uid IN (SELECT uid FROM temp.merge_music_pl) '
        'ON CONFLICT (playlist_uid) DO UPDATE SET name = excluded.name, '
        'rules_json = excluded.rules_json, updated_at = excluded.updated_at, '
        'deleted_at = excluded.deleted_at',
      );
      if (await _srcTableExists('music_playlist_entries')) {
        await _db.customStatement(
          'DELETE FROM music_playlist_entries WHERE playlist_uid IN '
          '(SELECT uid FROM temp.merge_music_pl)',
        );
        await _db.customStatement(
          'INSERT INTO music_playlist_entries '
          '(playlist_uid, track_uid, position, added_at) '
          'SELECT s.playlist_uid, s.track_uid, s.position, s.added_at '
          'FROM $_srcAlias.music_playlist_entries AS s '
          'WHERE s.playlist_uid IN (SELECT uid FROM temp.merge_music_pl) '
          'ORDER BY s.playlist_uid, s.position',
        );
      }
      await _db.customStatement('DROP TABLE IF EXISTS temp.merge_music_pl');
    }
    if (await _srcTableExists('music_remote_tracks')) {
      // 远程曲目（v148）：歌单条目可能引用它们，与歌单同一类别。按 track_uid LWW：元数据
      // 与入库状态（library_added_at，移出曲库时置 NULL）一起取较新的一方；created_at 留
      // 先到的那份。v149 的 cover_ref / album_id / artist_refs 随元数据一起走（备份库合并前
      // 已迁到当前版本，列一定在）；服务器曲目的行本身不含凭据，跨设备合并安全。
      await _db.customStatement(
        'INSERT INTO music_remote_tracks (track_uid, kind, source_key, '
        'item_id, title, artist, album, duration_ms, cover_url, cover_ref, '
        'album_id, artist_refs, library_added_at, created_at, updated_at) '
        'SELECT s.track_uid, s.kind, s.source_key, s.item_id, s.title, '
        's.artist, s.album, s.duration_ms, s.cover_url, s.cover_ref, '
        's.album_id, s.artist_refs, s.library_added_at, '
        's.created_at, ${_landedStamp('s.updated_at')} '
        'FROM $_srcAlias.music_remote_tracks AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM music_remote_tracks AS t '
        'WHERE t.track_uid = s.track_uid '
        'AND NOT (${_srcStampNewer('s.updated_at', 't.updated_at')})) '
        'ON CONFLICT (track_uid) DO UPDATE SET '
        'kind = excluded.kind, source_key = excluded.source_key, '
        'item_id = excluded.item_id, title = excluded.title, '
        'artist = excluded.artist, album = excluded.album, '
        'duration_ms = excluded.duration_ms, cover_url = excluded.cover_url, '
        'cover_ref = excluded.cover_ref, album_id = excluded.album_id, '
        'artist_refs = excluded.artist_refs, '
        'library_added_at = excluded.library_added_at, '
        'updated_at = excluded.updated_at',
      );
    }
    if (await _srcTableExists('music_lyrics')) {
      await _db.customStatement(
        'INSERT INTO music_lyrics (track_uid, source, format, raw, '
        'timeline_cache, timeline_version, offset_ms, timing_quality, '
        'is_user_edited, updated_at) '
        'SELECT s.track_uid, s.source, s.format, s.raw, s.timeline_cache, '
        's.timeline_version, s.offset_ms, s.timing_quality, s.is_user_edited, '
        '${_landedStamp('s.updated_at')} FROM $_srcAlias.music_lyrics AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM music_lyrics AS t '
        'WHERE t.track_uid = s.track_uid AND t.source = s.source '
        'AND NOT (${_srcStampNewer('s.updated_at', 't.updated_at')})) '
        'ON CONFLICT (track_uid, source) DO UPDATE SET '
        'format = excluded.format, raw = excluded.raw, '
        'timeline_cache = excluded.timeline_cache, '
        'timeline_version = excluded.timeline_version, '
        'offset_ms = excluded.offset_ms, '
        'timing_quality = excluded.timing_quality, '
        'is_user_edited = excluded.is_user_edited, '
        'updated_at = excluded.updated_at',
      );
    }
    if (await _srcTableExists('music_videos')) {
      await _db.customStatement(
        'INSERT INTO music_videos (track_uid, kind, ref, offset_ms, '
        'confidence, is_user_bound, updated_at) '
        'SELECT s.track_uid, s.kind, s.ref, s.offset_ms, s.confidence, '
        's.is_user_bound, ${_landedStamp('s.updated_at')} '
        'FROM $_srcAlias.music_videos AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM music_videos AS t '
        'WHERE t.track_uid = s.track_uid AND t.kind = s.kind '
        'AND t.ref = s.ref '
        'AND NOT (${_srcStampNewer('s.updated_at', 't.updated_at')})) '
        'ON CONFLICT (track_uid, kind, ref) DO UPDATE SET '
        'offset_ms = excluded.offset_ms, confidence = excluded.confidence, '
        'is_user_bound = excluded.is_user_bound, '
        'updated_at = excluded.updated_at',
      );
    }
    if (await _srcTableExists('music_play_events')) {
      // v139 起事件带播放项快照与来源（在线曲目的最近播放全靠它）；备份已迁到当前
      // schema，列检查只防手工拼出的旧库。
      const List<String> snapshotColumns = <String>[
        'path',
        'cue_start_ms',
        'cue_end_ms',
        'title',
        'artist',
        'album',
        'album_uid',
        'duration_ms',
        'cover_path',
        'source_kind',
        'source_id',
        'source_title',
        'source_cover',
      ];
      final bool srcHasSnapshot = await _srcColumnExists(
        'music_play_events',
        'source_cover',
      );
      final String extraCols = srcHasSnapshot
          ? ', ${snapshotColumns.join(', ')}'
          : '';
      final String extraSel = srcHasSnapshot
          ? ', ${snapshotColumns.map((String c) => 's.$c').join(', ')}'
          : '';
      await _db.customStatement(
        'INSERT INTO music_play_events '
        '(track_uid, started_at, listened_ms, completed$extraCols) '
        'SELECT s.track_uid, s.started_at, s.listened_ms, s.completed$extraSel '
        'FROM $_srcAlias.music_play_events AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM music_play_events AS t '
        'WHERE t.track_uid = s.track_uid AND t.started_at = s.started_at)',
      );
    }
    if (await _srcTableExists('music_resume_points')) {
      // 逐曲断点（v146）：同一首两边都有时按 updated_at 取较新的一方。删除不同步（听完
      // 就删行、没有墓碑）：本机已听完删掉的，合并一份更旧的备份会让旧断点回来——只是
      // 下次打开从那里接着放，可接受。
      await _db.customStatement(
        'INSERT INTO music_resume_points '
        '(track_uid, position_ms, duration_ms, updated_at) '
        'SELECT s.track_uid, s.position_ms, s.duration_ms, '
        '${_landedStamp('s.updated_at')} '
        'FROM $_srcAlias.music_resume_points AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM music_resume_points AS t '
        'WHERE t.track_uid = s.track_uid '
        'AND NOT (${_srcStampNewer('s.updated_at', 't.updated_at')})) '
        'ON CONFLICT (track_uid) DO UPDATE SET '
        'position_ms = excluded.position_ms, '
        'duration_ms = excluded.duration_ms, '
        'updated_at = excluded.updated_at',
      );
    }
  }

  Future<void> _mergeBookCustomCss() async {
    if (!await _srcTableExists('book_custom_css')) return;
    await _db.customStatement(
      'INSERT INTO book_custom_css '
      '(book_uid, relative_path, content, deleted, updated_at) '
      'SELECT $_srcBookUidRekey, s.relative_path, s.content, s.deleted, '
      '${_landedStamp('s.updated_at')} FROM $_srcAlias.book_custom_css AS s '
      'WHERE EXISTS '
      '(SELECT 1 FROM epub_books AS b WHERE b.uid = $_srcBookUidRekey) '
      'AND NOT EXISTS (SELECT 1 FROM book_custom_css AS t '
      'WHERE t.book_uid = $_srcBookUidRekey '
      'AND t.relative_path = s.relative_path)',
    );
    if (_fillMissingOnly) return;
    await _db.customStatement(
      'UPDATE book_custom_css SET '
      'content = (SELECT s.content FROM $_srcAlias.book_custom_css AS s '
      'WHERE $_srcBookUidRekey = book_custom_css.book_uid '
      'AND s.relative_path = book_custom_css.relative_path), '
      'deleted = (SELECT s.deleted FROM $_srcAlias.book_custom_css AS s '
      'WHERE $_srcBookUidRekey = book_custom_css.book_uid '
      'AND s.relative_path = book_custom_css.relative_path), '
      'updated_at = (SELECT ${_landedStamp('s.updated_at')} '
      'FROM $_srcAlias.book_custom_css AS s '
      'WHERE $_srcBookUidRekey = book_custom_css.book_uid '
      'AND s.relative_path = book_custom_css.relative_path) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.book_custom_css AS s '
      'WHERE $_srcBookUidRekey = book_custom_css.book_uid '
      'AND s.relative_path = book_custom_css.relative_path '
      'AND ${_srcStampNewer('s.updated_at', 'book_custom_css.updated_at')})',
    );
  }

  /// v109：漫画按作品覆盖设置 LWW 合并（按稳定 uid 换键）。
  Future<void> _mergeMangaReaderOverrides() async {
    if (!await _srcTableExists('manga_reader_overrides')) return;
    await _db.customStatement(
      'INSERT INTO manga_reader_overrides '
      '(book_uid, overrides_json, updated_at, deleted) '
      'SELECT $_srcBookUidRekey, s.overrides_json, '
      '${_landedStamp('s.updated_at')}, s.deleted '
      'FROM $_srcAlias.manga_reader_overrides AS s '
      'WHERE EXISTS (SELECT 1 FROM epub_books AS b WHERE b.uid = $_srcBookUidRekey) '
      'AND NOT EXISTS (SELECT 1 FROM manga_reader_overrides AS t '
      'WHERE t.book_uid = $_srcBookUidRekey)',
    );
    if (_fillMissingOnly) return;
    await _db.customStatement(
      'UPDATE manga_reader_overrides SET '
      'overrides_json = (SELECT s.overrides_json FROM '
      '$_srcAlias.manga_reader_overrides AS s '
      'WHERE $_srcBookUidRekey = manga_reader_overrides.book_uid), '
      'deleted = (SELECT s.deleted FROM $_srcAlias.manga_reader_overrides AS s '
      'WHERE $_srcBookUidRekey = manga_reader_overrides.book_uid), '
      'updated_at = (SELECT ${_landedStamp('s.updated_at')} '
      'FROM $_srcAlias.manga_reader_overrides AS s '
      'WHERE $_srcBookUidRekey = manga_reader_overrides.book_uid) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.manga_reader_overrides AS s '
      'WHERE $_srcBookUidRekey = manga_reader_overrides.book_uid '
      'AND ${_srcStampNewer('s.updated_at', 'manga_reader_overrides.updated_at')})',
    );
  }

  /// v82：图片揭开状态合并（per {book_uid, image_key}，revealedAt 取较新；
  /// 语义上「任一端揭开即揭开」，union + LWW 刷新时刻）。此前不进 merge。
  Future<void> _mergeRevealedImages() async {
    if (!await _srcTableExists('revealed_images')) return;
    await _db.customStatement(
      'INSERT INTO revealed_images (book_uid, image_key, revealed_at) '
      'SELECT $_srcBookUidRekey, s.image_key, s.revealed_at '
      'FROM $_srcAlias.revealed_images AS s '
      'WHERE EXISTS '
      '(SELECT 1 FROM epub_books AS b WHERE b.uid = $_srcBookUidRekey) '
      'AND NOT EXISTS (SELECT 1 FROM revealed_images AS t '
      'WHERE t.book_uid = $_srcBookUidRekey AND t.image_key = s.image_key)',
    );
    if (_fillMissingOnly) return;
    await _db.customStatement(
      'UPDATE revealed_images SET '
      'revealed_at = (SELECT s.revealed_at '
      'FROM $_srcAlias.revealed_images AS s '
      'WHERE $_srcBookUidRekey = revealed_images.book_uid '
      'AND s.image_key = revealed_images.image_key) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.revealed_images AS s '
      'WHERE $_srcBookUidRekey = revealed_images.book_uid '
      'AND s.image_key = revealed_images.image_key '
      'AND s.revealed_at > revealed_images.revealed_at)',
    );
  }

  /// Preferences are device settings -> kept (non-merge by default). The single
  /// exception is audiobook positions (per-book content): UNION push-only so the
  /// backup positions for books the device lacks are added, without clobbering
  /// the device's existing positions.
  ///
  /// 与书库行同一道「这本书不得落进本库」闸（[_blockedBookKeysSubquery]：删除墓碑 +
  /// `excludedBookKeys`）：被挡住的书，它的进度也不落，否则恢复后留下没有书的孤儿
  /// 进度，按同一 key 重新导入时还会捡回删除前的旧进度。
  Future<void> _mergeAudiobookPositionPrefs() async {
    await _db.customStatement(
      'INSERT INTO preferences ("key", "value") '
      'SELECT "key", "value" FROM $_srcAlias.preferences AS s '
      "WHERE s.\"key\" LIKE 'audiobook_pos_%' "
      'AND NOT EXISTS (SELECT 1 FROM preferences AS t WHERE t."key" = s."key") '
      'AND $_audiobookPositionBookKey NOT IN $_blockedBookKeysSubquery',
    );
  }

  /// `audiobook_pos_<身份>` / `audiobook_pos_at_<身份>`（位置与它的 LWW 时间戳孪生
  /// 键）行 `s` 所属书的 bookKey。身份对普通有声书就是 bookKey
  /// （`AudiobookRepository`），对字幕书是 `srt_books.uid`（`SrtBookRepository`），
  /// 经源库 `srt_books` 换成该行的 `book_key` 再比。
  static const String _audiobookPositionIdentity =
      "CASE WHEN substr(s.\"key\", 1, 17) = 'audiobook_pos_at_' "
      'THEN substr(s."key", 18) ELSE substr(s."key", 15) END';

  String get _audiobookPositionBookKey =>
      'COALESCE((SELECT sb.book_key FROM $_srcAlias.srt_books AS sb '
      'WHERE sb.uid = $_audiobookPositionIdentity), '
      '$_audiobookPositionIdentity)';

  /// 用户给书改的名字（BUG-1488）。
  ///
  /// 改名不写 `epub_books.title`（那一列派生主键 `bookKey`，改列 = 换身份），而是
  /// 往 `preferences` 写一行 `…override_title://fushi://book/<bookKey>` 覆盖。
  /// 于是它撞上了本引擎「preferences 是设备设置 → 不合并」的默认律：母设备改过名
  /// 的书合并到子设备后，子设备显示的仍是导入时的原始书名。它和 `audiobook_pos_%`
  /// 一样是**内容**（跟着书走，不是这台设备的偏好），必须合并。
  ///
  /// 裁决 last-write-wins（BUG-1502），与 [_mergeReaderPositions] /
  /// [_mergeRevealedImages] 同形：insert-missing + update-strictly-newer 两条语句。
  /// 比较键是 v84 新增的 `preferences.updated_at`。
  ///
  /// 平局（`>` 不成立）保留本机。旧备份的行经 merge 前的 schema 迁移拿到
  /// `updated_at = 0`（备份库先被开一次升到当前 schema，见
  /// `BackupRestoreService.mergeRestoreBackup` 的第 2 步），于是与本机存量行平局 →
  /// 行为逐字等于本轮之前的 insert-if-absent，零回归；而任一侧真正改过一次名
  /// （戳 > 0）之后立刻胜出，母设备的第二次改名终于能并进来。
  Future<void> _mergeOverrideTitlePrefs() async {
    await _db.customStatement(
      'INSERT INTO preferences ("key", "value", "updated_at") '
      'SELECT s."key", s."value", ${_landedStamp('s."updated_at"')} '
      'FROM $_srcAlias.preferences AS s '
      "WHERE instr(s.\"key\", '$kOverrideTitleKeyMarker') > 0 "
      'AND NOT EXISTS (SELECT 1 FROM preferences AS t WHERE t."key" = s."key")',
    );
    if (_fillMissingOnly) return;
    await _db.customStatement(
      'UPDATE preferences SET '
      '"value" = (SELECT s."value" FROM $_srcAlias.preferences AS s '
      'WHERE s."key" = preferences."key"), '
      '"updated_at" = (SELECT ${_landedStamp('s."updated_at"')} '
      'FROM $_srcAlias.preferences AS s '
      'WHERE s."key" = preferences."key") '
      "WHERE instr(preferences.\"key\", '$kOverrideTitleKeyMarker') > 0 "
      'AND EXISTS (SELECT 1 FROM $_srcAlias.preferences AS s '
      'WHERE s."key" = preferences."key" '
      'AND ${_srcStampNewer('s."updated_at"', 'preferences."updated_at"')})',
    );
  }

  /// The audio-source registry prefs are CONTENT config, not device settings:
  /// the local-audio `.db` files they reference DO travel in the backup (packed
  /// under `localAudio/` and copied by [BackupRestoreService.mergeRestoreBackup]),
  /// so their config must travel too — otherwise the restored files are orphaned
  /// and "音频来源" is silently lost on a merge (the pref-non-merge default
  /// dropped them).
  ///
  /// * Device has none / an empty list (a fresh app writes an empty `[]`
  ///   placeholder, so a bare NOT-EXISTS on the key is not enough): adopt the
  ///   backup's raw value verbatim (typed prefix preserved).
  /// * Device has its own list: keep every local entry as-is (order = priority,
  ///   never clobbered) and APPEND only the backup's FILE-BACKED local-audio
  ///   entries this device does not have yet (see [_unionLocalAudioEntries]).
  ///   Before this union the whole backup list was skipped as soon as the device
  ///   had any entry (e.g. the always-present `fushiRemote` row once the user
  ///   touched audio settings), so merging the recommended pack copied its
  ///   `local_audio_*.db` files yet never registered them — the pack's
  ///   pronunciation audio silently never worked.
  ///
  /// [BackupService] re-homes the embedded paths onto this device's support dir
  /// afterwards (by filename), for adopted and appended entries alike.
  Future<void> _mergeAudioSourcePrefs() async {
    for (final String key in _audioSourcePrefKeys) {
      final String? src = await _readPrefValue(key, isSrc: true);
      if (_isEmptyListPref(src)) continue; // backup carries no audio sources
      final String? local = await _readPrefValue(key, isSrc: false);
      final String? next = _isEmptyListPref(local)
          ? src
          : _unionLocalAudioEntries(
              local: local!,
              src: src!,
              onlyLocalAudioKind: key == 'audio_source_configs',
            );
      if (next == null || next == local) continue;
      await _db.customStatement(
        'INSERT OR REPLACE INTO preferences ("key", "value") VALUES (?, ?)',
        <Object?>[key, next],
      );
    }
  }

  /// Internal local-audio copies are named `local_audio_<digits>.db` and land
  /// flat in the support dir with the SAME name on every device, so the
  /// filename is their identity across machines (timestamp + pid naming makes
  /// two different files with one name practically impossible).
  static final RegExp _internalLocalAudioName = RegExp(
    r'^local_audio_\d+\.db$',
  );

  /// Identity of a local-audio registry entry's [path]: the filename for an
  /// internal copy (paths differ per device, the name does not), the full path
  /// for an external reference. Null when there is no usable path.
  static String? _localAudioIdentity(Object? path) {
    if (path is! String || path.isEmpty) return null;
    final String name = path.replaceAll(r'\', '/').split('/').last;
    return _internalLocalAudioName.hasMatch(name) ? name : path;
  }

  /// Appends to the device's [local] list (a PrefCodec-tagged JSON list) every
  /// entry of the backup's [src] list that points at a local-audio DB the
  /// device does not already register. [onlyLocalAudioKind] restricts the
  /// typed `audio_source_configs` union to `kind: localAudio` rows — remote /
  /// built-in sources are this device's own settings and are never imported by
  /// a merge. Entries without a path are skipped (nothing to point at). Returns
  /// [local] unchanged when nothing is added or either value is unparsable
  /// (never clobber local with a guess).
  static String _unionLocalAudioEntries({
    required String local,
    required String src,
    required bool onlyLocalAudioKind,
  }) {
    final ({String tag, String body}) localSplit = splitPrefTag(local);
    try {
      final Object? localDecoded = jsonDecode(localSplit.body);
      final Object? srcDecoded = jsonDecode(splitPrefTag(src).body);
      if (localDecoded is! List || srcDecoded is! List) return local;
      bool isLocalAudio(Object? e) =>
          !onlyLocalAudioKind ||
          (e is Map && e['kind'] == AudioSourceKind.localAudio.wireName);
      final Set<String> have = <String>{
        for (final Object? e in localDecoded)
          if (e is Map && isLocalAudio(e)) ?_localAudioIdentity(e['path']),
      };
      final List<Object?> added = <Object?>[];
      for (final Object? e in srcDecoded) {
        if (e is! Map || !isLocalAudio(e)) continue;
        final String? id = _localAudioIdentity(e['path']);
        if (id == null || !have.add(id)) continue;
        added.add(e);
      }
      if (added.isEmpty) return local;
      return joinPrefTag(
        localSplit.tag,
        jsonEncode(<Object?>[...localDecoded, ...added]),
      );
    } on FormatException {
      return local;
    }
  }

  /// Reads an arbitrary preference [key] value from the target ([isSrc] false)
  /// or the ATTACHed src ([isSrc] true); null when the row is absent.
  Future<String?> _readPrefValue(String key, {required bool isSrc}) async {
    final String table = isSrc ? '$_srcAlias.preferences' : 'preferences';
    final rows = await _db
        .customSelect(
          'SELECT "value" FROM $table WHERE "key" = ?',
          variables: <Variable<Object>>[Variable<String>(key)],
        )
        .get();
    if (rows.isEmpty) return null;
    return rows.first.data['value'] as String?;
  }

  /// Whether a typed list-pref value is absent or an empty list. Tolerates the
  /// typed prefix (`s:`/`j:`) by parsing from the first `[`; a value we cannot
  /// parse as a non-empty list counts as empty (never worth clobbering with).
  static bool _isEmptyListPref(String? raw) {
    if (raw == null || raw.isEmpty) return true;
    final int i = raw.indexOf('[');
    if (i < 0) return true;
    try {
      final dynamic decoded = jsonDecode(raw.substring(i));
      return decoded is! List || decoded.isEmpty;
    } catch (_) {
      return true;
    }
  }
}

/// 备份库视图上物化出来的清单类种类清单（[BackupMergeEngine._materializeSourceManifests]）。
final class _SourceManifests {
  const _SourceManifests(this.manifests, this.carry);

  final Map<SyncKindId, CanonicalJsonManifest> manifests;

  /// 备份里每个合集（自然键）的创建时刻与封面借用：同步清单不带这两样，备份新建合集
  /// 时随行带过来。封面借用的条目键已换成跨端身份（epub 是 wire 书键）。
  final Map<(String, String), _CollectionCarry> carry;
}

final class _CollectionCarry {
  const _CollectionCarry({
    required this.empty,
    required this.origin,
    required this.organizeKey,
    required this.createdAt,
    required this.coverMediaType,
    required this.coverWireKey,
    required this.coverVerbatim,
  });

  /// 备份里这个合集没有成员（同步清单不带空合集，见 [BackupMergeEngine._applyCollections]）。
  final bool empty;

  /// 空合集新建时的来源与分组键（有成员的合集由清单带）。
  final CollectionOrigin origin;
  final String? organizeKey;

  final int createdAt;

  /// `cover_source` 是 `<mediaType>|<entryKey>` 借用形时的种类与跨端条目键。
  final String? coverMediaType;
  final String? coverWireKey;

  /// 不是借用形的 `cover_source`（自有封面路径 / NULL），原样带。
  final String? coverVerbatim;
}

/// 同步种类登记表里一个种类在备份合并导入里怎么落（架构重构 B7）。
///
/// 每个 [SyncKindId] 都必须在 [backupMergeCoverageOf] 里有一个结论（穷尽 switch：新增
/// 种类不表态就编不过）。[BackupMergeViaKernel] 的种类由 [BackupMergeEngine] 自动在备份
/// 库视图上物化清单、经同步内核落地——新增一个清单类种类，登记进来就参与备份合并。
sealed class BackupMergeCoverage {
  const BackupMergeCoverage();
}

/// 与在线同步同一个清单内核落地（[ManifestKind]）。
final class BackupMergeViaKernel extends BackupMergeCoverage {
  const BackupMergeViaKernel();
}

/// 备份合并自己的关系型步骤：内容行只增并集、统计 MAX 并集、进度 LWW 等。判据与同步
/// 侧共用（时间戳纪律 [syncStampNewerSql]、[AggregateMergeService]、[settingsToAdopt]），
/// 输入是 ATTACH 的另一份库。[step] 写明是哪一步。
final class BackupMergeOwnStep extends BackupMergeCoverage {
  const BackupMergeOwnStep(this.step);

  final String step;
}

/// 不进备份合并。[reason] 写明为什么。
final class BackupMergeExcluded extends BackupMergeCoverage {
  const BackupMergeExcluded(this.reason);

  final String reason;
}

/// [id] 在备份合并导入里的落法（见 [BackupMergeCoverage]）。
BackupMergeCoverage backupMergeCoverageOf(SyncKindId id) => switch (id) {
  SyncKindId.rootSpillPrune => const BackupMergeExcluded(
    'housekeeping of a sync root; a backup has no sync root',
  ),
  SyncKindId.serviceConfig => const BackupMergeExcluded(
    'handed down by an interconnect host; not user content',
  ),
  SyncKindId.sourceShare => const BackupMergeExcluded(
    'served live by an interconnect host; nothing stored to merge',
  ),
  SyncKindId.bookRecovery => const BackupMergeExcluded(
    're-downloads books this device lost from a sync peer; the backup '
    'carries the book rows and files themselves (bookContent)',
  ),
  SyncKindId.bookContent => const BackupMergeOwnStep(
    'push-only union of epub_books / srt_books (+ carried files)',
  ),
  SyncKindId.bookProgress => const BackupMergeOwnStep(
    'reader_positions LWW under syncStampNewerSql, bookmarks union',
  ),
  SyncKindId.mangaChapterProgress => const BackupMergeOwnStep(
    'chapter states live in the book rows carried by bookContent',
  ),
  SyncKindId.dictionaries => const BackupMergeOwnStep(
    'push-only union of dictionary_metadata (+ carried files)',
  ),
  SyncKindId.localAudio => const BackupMergeOwnStep(
    'local-audio registry prefs union (_mergeAudioSourcePrefs)',
  ),
  SyncKindId.fonts => const BackupMergeOwnStep(
    'font files travel in the backup tree, copied if absent',
  ),
  SyncKindId.audiobookFiles => const BackupMergeOwnStep(
    'push-only union of audiobooks / audio_cues (+ carried files)',
  ),
  SyncKindId.videoFiles => const BackupMergeOwnStep(
    'push-only union of reachable video_books (+ carried files)',
  ),
  SyncKindId.videoProgress => const BackupMergeOwnStep(
    'positions ride on the video_books rows (bookContent-style union)',
  ),
  SyncKindId.audiobookProgress => const BackupMergeOwnStep(
    'audiobook position prefs union (_mergeAudiobookPositionPrefs)',
  ),
  SyncKindId.aggregate => const BackupMergeOwnStep(
    'statistics MAX-union, study segments LWW, favorites dedupe-union — '
    'the relational projection of AggregateMergeService',
  ),
  SyncKindId.settings => const BackupMergeOwnStep(
    'portable settings through settingsToAdopt / applyAdoptedSettings '
    '(opt-in: mergePortableSettings)',
  ),
  SyncKindId.onlineLibrary => const BackupMergeExcluded(
    'online-source entries are book / video rows; they travel with '
    'bookContent / videoFiles',
  ),
  SyncKindId.collections => const BackupMergeViaKernel(),
  SyncKindId.tags => const BackupMergeViaKernel(),
  SyncKindId.mediaLinks => const BackupMergeViaKernel(),
  SyncKindId.videoMetadata => const BackupMergeOwnStep(
    'scrape metadata rides on the video_books rows',
  ),
  SyncKindId.deletionTombstones => const BackupMergeOwnStep(
    "this device's book_tombstones gate every content insert; a backup's "
    'own tombstones are not imported (no causal baseline)',
  ),
  SyncKindId.pendingMines => const BackupMergeExcluded(
    'device-local queue (mergeSkippedDeviceLocalTableNames)',
  ),
};

/// 值是**本库**自增 id 的偏好键：接管源库偏好（同机换包名迁移）时不能照搬——
/// profiles 按名字合并、id 重新分配，源库的 id 在本库指向的是别的配置。
/// 整份恢复不受影响（那时 profiles 表与这些键来自同一个库，彼此一致）。
List<String> mergeSkippedLocalIdPrefKeys() => List<String>.unmodifiable(
  const <String>[kProfileFallbackIdPrefKey, kWorkProfileSessionPrefKey],
);

/// Tables that a merge import must never copy from its attached backup DB.
///
/// [BackupMergeEngine.merge] is an explicit allowlist of content operations;
/// this catalog makes the negative contract reviewable and lets tests guard a
/// future generic-table merge from accidentally admitting device-bound work.
List<String> mergeSkippedDeviceLocalTableNames() =>
    List<String>.unmodifiable(const <String>[
      'fushi_paired_peers',
      'sync_baselines',
      'manga_extension_stores',
      'manga_extensions',
      'manga_online_sources',
      'manga_source_preferences',
      'manga_trusted_signers',
      'video_download_jobs',
      'video_download_job_files',
      'video_download_job_subtitles',
      'video_download_subscriptions',
      'video_download_subscription_items',
      'web_mine_queue',
      // v95：ffprobe 规格探测缓存。键是本机绝对路径、内容是本机文件的实测结果，
      // 换台设备既命不中也可能与对端的同名文件规格不同——必须现探，不能合并进来。
      'video_file_specs',
      // v101：统一更新提醒的事件流。「这台设备还没告诉过用户」是本机状态——
      // 对端已读的条目在本机同样该提醒一次，合并进来只会让本机漏提醒。
      'update_feed_entries',
      // v103：漫画下载队列。任务指向的是本机磁盘上的章目录（半成品），另一台
      // 设备既没有那份目录也不该替它续跑，合并进来只会造一堆永远跑不完的任务。
      'manga_download_jobs',
      // v116：设备端待发制卡队列。载荷文件只在本机 <support>/pending_mine_queue/，
      // 补发目标也是本机配置的后端——合并进来只会造出没有载荷、发不出去的空行。
      'pending_mine_queue',
      // v124：AI 整理记录，设备本地。
      'library_organize_runs',
      'library_organize_changes',
      // v136：AI 助手对话与操作记录，设备本地，见 2026-10-26 设计稿 §5.3。
      'ai_agent_sessions',
      'ai_agent_actions',
      // v128：内置浏览器标签页会话 / 最近关闭 / 下载记录，设备本地（会话与最近关闭
      // 描述这台设备开着什么；下载记录指向本机磁盘上的文件）。
      'web_browser_session_tabs',
      'web_browser_closed_tabs',
      'web_browser_downloads',
      // v130 音乐曲库目录：本机重扫产物（绝对路径），设备本地。音乐用户数据走
      // [BackupMergeEngine._mergeMusicUserData]。
      'music_track_credits',
      'music_tracks',
      'music_albums',
      'music_artists',
      'music_disc_sources',
      // v131：OP / ED 声纹比对缓存——本机文件的实测结果，必须本机重算。
      'video_theme_song_spans',
      // v163：作品图谱 AI 裁决缓存——本机配的模型给的结论，设备本地。
      'media_link_ai_verdicts',
      // v165：视频内容指纹——本机文件算出来的，必须本机重算。
      'video_content_fingerprints',
      // v172：本地 MV 自动匹配缓存——本机文件算出来的，必须本机重算。
      'music_video_prints',
      'music_video_match_checks',
      // v135：游戏 VNDB 配音表缓存——本机取得的缓存，按需重取。
      'game_voice_casts',
      // v133：音乐刮削三表（键含本机路径派生的 track_uid），设备本地。
      'music_scrape_meta',
      'music_metadata_raw_snapshots',
      'music_locked_fields',
      // v145：曲目 uid 别名（本机曲库合并重复行的记录），设备本地。
      'music_track_uid_aliases',
      // v137：字幕书与远端音频的绑定。服务器配置 id 只在本机设置里有意义，合并进来
      // 只会造出指向不存在服务器的绑定。
      'remote_audio_bindings',
      // v153：服务器托管词典的本机目录。键含本机配对的 hostId（老配对是本机记的服务器
      // 地址），目录列由本机刷新建立；顺序 / 开关随配置快照走，不靠备份合并。
      'remote_dictionary_metadata',
    ]);

/// 把备份里的复习数据（[units]）按 profile uid / 名字对上本机 profile 落进本机新代库 [localSrs]（铁律 E 新代口径，规则
/// 见 [mergeSrsFromBackup]）：profile 行写主库 [db]。合并导入与覆盖还原（[freshLibrary]：目标是新建的空库）共用这一个
/// 入口。新建的「（备份）」profile 与通用路径一样直接插 profiles 行。[confirmed] 见 [mergeSrsFromBackup]。
Future<List<SrsBackupMergeResult>> mergeSrsIntoLocal({
  required FushiDatabase db,
  required SrsCore localSrs,
  required List<SrsBackupLandUnit> units,
  required bool confirmed,
  bool freshLibrary = false,
}) => mergeSrsFromBackup(
  units: units,
  localProfiles: () => srsLocalProfilesOf(db),
  localSrs: localSrs,
  confirmed: confirmed,
  freshLibrary: freshLibrary,
  nowMs: DateTime.now().millisecondsSinceEpoch,
  createProfile: (String name, String uid) =>
      insertSrsRestoredProfile(db, name: name, uid: uid),
);

/// 插一个 profile 行「[name]」并让它用 uid [uid]（备份复习数据新建的「（备份）」profile），回自增 id。这个 uid 已经
/// 有行时不重复插（覆盖还原的启动恢复会重放），回那一行的 id。
Future<int> insertSrsRestoredProfile(
  FushiDatabase db, {
  required String name,
  required String uid,
}) async {
  final QueryRow? existing = await db
      .customSelect(
        'SELECT id FROM main.profiles WHERE uid = ?',
        variables: <Variable<Object>>[Variable<String>(uid)],
      )
      .getSingleOrNull();
  if (existing != null) return existing.read<int>('id');
  final int now = DateTime.now().millisecondsSinceEpoch;
  await db.customStatement(
    'INSERT INTO main.profiles (name, created_at, updated_at) '
    'VALUES (?, ?, ?)',
    <Object>[name, now, now],
  );
  final int id =
      (await db.customSelect('SELECT last_insert_rowid() AS id').getSingle())
          .read<int>('id');
  await db.adoptProfileUid(id, uid);
  return id;
}

/// Read-only summary of what a backup MERGE import would change on this device
/// (TODO-1195 part B), shown in the import confirm dialog. Produced by
/// [BackupMergeEngine.preview]; counts only the user-meaningful deltas.
class BackupMergePreview {
  const BackupMergePreview({
    required this.newEpubBooks,
    required this.newVideoBooks,
    required this.newAudiobooks,
    required this.updatedReaderPositions,
  });

  /// EPUB books present in the backup but not on this device (and not
  /// tombstoned), that the merge would add.
  final int newEpubBooks;

  /// Video books the merge would add.
  final int newVideoBooks;

  /// Audiobooks the merge would add (their EPUB shell is counted in
  /// [newEpubBooks]; this is the audio-alignment rows).
  final int newAudiobooks;

  /// Reading positions the merge would insert or advance (LWW).
  final int updatedReaderPositions;

  /// Total books that would newly appear on the shelf (EPUB + video).
  int get newBooks => newEpubBooks + newVideoBooks;
}
