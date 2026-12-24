/// 备份合并引擎碰数据库的唯一门面（架构重构 B7 收口，backup-merge-reimplements-sync）。
///
/// 不变量：备份合并不直接写同步内核的表（清单类种类落地的表，
/// [HostedManifestKind.landingTables]），只经内核的落地函数写。以前这条靠 lint 追写法
/// （DAO 标注、包装层、动态表名、接口派发……），追不完；现在靠结构：
///
/// - 引擎（`backup_merge/`）不持有 `FushiDatabase`，只拿 [BackupMergeTarget]（本库）与
///   [BackupMergeSource]（备份库的只读视图）；只读的导入预览只拿 [BackupMergeReader]
///   （本库的只读面，[BackupMergeTarget] 的超类），类型上就没有写入口。数据库对象在本库里
///   是私有字段，引擎在类型上就拿不到任何 drift 写入口或 DAO。
/// - 引擎能碰到的别的东西也收住：`fushi_backup_merge_database_handle` 规则（fushi_lints，
///   analyze 时报，不是编译器）守着引擎作用域里不出现数据库类型的值（换回 `FushiDatabase`
///   参数、读全局单例），并且引擎只许 import 一张点名的白名单（本库、`dart:convert`，
///   其余库逐个符号点名、必须 `show`）——自己内部持库、对外不露句柄类型的包装层（全局
///   host、`appOpContext` → `AppModel` → 服务）在 import 这一步就红。
/// - 原始 SQL 写入（[write]）先给目标：只能是 [BackupMergeWriteTarget] 的值——一个本库内
///   sealed 的类型，只有 [BackupMergeTable]（可直写的非内核表）与 [BackupMergeScratchTable]
///   （连接级临时表）两个枚举实现它，引擎造不出指向内核表的目标。语句本身要以「动词 +
///   这个目标」开头（`INSERT [OR …] INTO <目标>` / `UPDATE <目标>` / `DELETE FROM <目标>`），
///   不许有语句分隔符 `;`：没有 `;` 的文本 SQLite 只当一条语句执行，SQLite 的表达式 /
///   子查询里写不出 DML，所以一条 [write] 只能写它的目标表。SQL 原文留在调用处，按表名
///   查原始 SQL 的规则（偏好表、视频条目表）照样看得见。
/// - 同步内核的表只经 [applyTagManifest] / [applyMediaLinkManifest] /
///   [applyCollectionChanges]（内核落地函数）与下面三个点名的入口写：
///   [reconcileEpubCollectionMemberKeys]、[setMediaPrivate]、[carryCollectionCreation]，
///   各自的理由写在方法上。新增一个写内核表的入口 = 改这个文件，审查只看这里。
/// - 读不受限：[BackupMergeReader.select] 只收 `SELECT` 开头的单条语句（预编译、拒尾随语句）。
///
/// 可直写表与内核表不相交、门面拒 `;` / 目标不符的写 / 非 SELECT 读：
/// `fushi/test/sync/backup_merge_target_test.dart`。
library;

import 'package:drift/drift.dart' show QueryRow, Selectable, Variable;
import 'package:fushi/src/sync/settings_sync.dart' as settings;
import 'package:fushi/src/sync/settings_sync.dart' show PortableSettingValue;
import 'package:fushi_audio/fushi_audio.dart'
    show
        FavoriteSentence,
        FavoriteSentenceRepository,
        ReaderProgressGuard,
        ReaderProgressStore,
        ReaderProgressWrite;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_progress_store.dart'
    show MangaProgressStore;
import 'package:fushi_engine/sync/collection_book_identity_index.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/collection_sync_engine.dart' as collections;
import 'package:fushi_engine/sync/collection_sync_engine.dart'
    show CollectionLocalChanges, CollectionRuleOrder;
import 'package:fushi_engine/sync/game_identity_index.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/media_link_sync.dart' as media_links;
import 'package:fushi_engine/sync/media_link_sync.dart' show MediaLinkManifest;
import 'package:fushi_engine/sync/sync_manifest_codec.dart'
    show CanonicalJsonManifest;
import 'package:fushi_engine/sync/tag_sync.dart' as tags;
import 'package:fushi_engine/sync/tag_sync.dart' show TagManifest;

/// 原始 SQL 写入的目标。sealed：只有本库里的 [BackupMergeTable] 与
/// [BackupMergeScratchTable] 实现它，备份合并引擎造不出别的目标。
sealed class BackupMergeWriteTarget {
  /// SQL 里的表名（临时表带 `temp.` 前缀）。
  String get sql;
}

/// 备份合并可直写的表：不是同步内核的表（与 [HostedManifestKind.landingTables] 不相交，
/// 测试守），也不是有落地广播的进度仓所有的表（`reader_positions` 归书级进度仓、
/// `manga_chapter_states` 归章状态仓：直写不广播，开着的阅读器会话关书 flush 会把合并进来
/// 的更新进度盖回去，BUG-5655 / BUG-5841；它们只经 [BackupMergeTarget.commitReaderPositions]
/// / [BackupMergeTarget.commitMangaChapterStates] 落）。新增一张要直写的表就在这里加一项。
enum BackupMergeTable implements BackupMergeWriteTarget {
  activityEvents('activity_events'),
  ankiMappings('anki_mappings'),
  audioCues('audio_cues'),
  audiobookPlaybackSettings('audiobook_playback_settings'),
  audiobookProgress('audiobook_progress'),
  audiobooks('audiobooks'),
  bookCustomCss('book_custom_css'),
  bookProfiles('book_profiles'),
  bookmarks('bookmarks'),
  dictionaryMetadata('dictionary_metadata'),
  epubBooks('epub_books'),
  favoriteWords('favorite_words'),
  galgameSessions('galgame_sessions'),
  galgameSources('galgame_sources'),
  galgames('galgames'),
  languageProfiles('language_profiles'),
  lookupMiningCounters('lookup_mining_counters'),
  mangaReaderOverrides('manga_reader_overrides'),
  mediaOpenHistory('media_open_history'),
  mediaTypeProfiles('media_type_profiles'),
  minedGlossaries('mined_glossaries'),
  minedGlossaryStyleRefs('mined_glossary_style_refs'),
  minedGlossaryStyles('mined_glossary_styles'),
  minedSentences('mined_sentences'),
  miningStatistics('mining_statistics'),
  musicLyrics('music_lyrics'),
  musicPlayEvents('music_play_events'),
  musicPlaylistEntries('music_playlist_entries'),
  musicPlaylists('music_playlists'),
  musicRemoteTracks('music_remote_tracks'),
  musicResumePoints('music_resume_points'),
  musicVideos('music_videos'),
  preferences('preferences'),
  profileSettings('profile_settings'),
  profiles('profiles'),
  readingHourlyLogs('reading_hourly_logs'),
  readingStatistics('reading_statistics'),
  revealedImages('revealed_images'),
  searchHistoryItems('search_history_items'),
  srtBooks('srt_books'),
  studySegmentTombstones('study_segment_tombstones'),
  studySegments('study_segments'),
  videoBooks('video_books'),
  videoHourlyLogs('video_hourly_logs'),
  videoProgress('video_progress'),
  videoWatchStatistics('video_watch_statistics');

  const BackupMergeTable(this.sql);

  @override
  final String sql;
}

/// 备份合并用的连接级临时表（[BackupMergeTarget.createScratch] 建、
/// [BackupMergeTarget.dropScratch] 删，[BackupMergeReader.select] 可读）。
enum BackupMergeScratchTable implements BackupMergeWriteTarget {
  /// src `media_sources.id` → 本机同一来源的 id（BUG-5392）。
  sourceMap(
    'merge_source_map',
    'src_id INTEGER PRIMARY KEY, dst_id INTEGER NOT NULL',
  ),

  /// src `galgames.id` → 本机同一款游戏的 id。
  gameMap('merge_game_map', 'src_id TEXT PRIMARY KEY, dst_id TEXT NOT NULL'),

  /// 在本机认不出唯一一款的 src 游戏。
  gameAmbiguous('merge_game_ambiguous', 'src_id TEXT PRIMARY KEY'),

  /// 这次要整份换成员的歌单 uid。
  musicPlaylists('merge_music_pl', 'uid TEXT PRIMARY KEY'),

  /// 这次搬进来的制卡历史：src id → 新行的 id。
  minedMap('merge_mined_map', 'src_id INTEGER PRIMARY KEY, dst_id INTEGER'),

  /// src `profiles.id` → 本机对应的 Profile id；`is_new` = 这份是合并时新建的（本机原先
  /// 没有对应的）。
  profileMap(
    'merge_profile_map',
    'src_id INTEGER PRIMARY KEY, dst_id INTEGER NOT NULL, '
        'is_new INTEGER NOT NULL',
  );

  const BackupMergeScratchTable(this.name, this.columns);

  /// 不带 schema 的表名。
  final String name;

  /// `CREATE TEMP TABLE` 的列定义。
  final String columns;

  @override
  String get sql => 'temp.$name';
}

/// 本库的只读面：只有读。导入预览（`BackupMergePreviewer`）只拿这个类型，预览不落库由
/// 类型保证；合并用的 [BackupMergeTarget] 在它之上加写入口。
final class BackupMergeReader {
  BackupMergeReader(FushiDatabase db) : _db = db;

  final FushiDatabase _db;

  /// 只读查询：[sql] 必须是 `SELECT` 开头的单条语句（预编译、拒尾随语句）。
  Selectable<QueryRow> select(
    String sql, {
    List<Variable<Object>> variables = const <Variable<Object>>[],
  }) {
    if (!sql.trimLeft().toUpperCase().startsWith('SELECT ') ||
        sql.contains(';')) {
      throw ArgumentError.value(sql, 'sql', 'backup merge reads are SELECTs');
    }
    return _db.customSelect(sql, variables: variables);
  }

  Future<GameIdentityIndex> gameIdentityIndex() => GameIdentityIndex.load(_db);

  Future<CollectionBookIdentityIndex> collectionBookIdentityIndex() =>
      CollectionBookIdentityIndex.load(_db, withGames: false);

  Future<List<MediaCollectionRow>> allMediaCollections() =>
      _db.getAllMediaCollections();

  Future<TagManifest> loadLocalTagManifest() => tags.loadLocalTagManifest(_db);

  Future<MediaLinkManifest> loadLocalMediaLinkManifest() =>
      media_links.loadLocalMediaLinkManifest(_db);

  Future<CollectionManifest> loadLocalCollectionManifest() =>
      collections.loadLocalCollectionManifest(_db);

  Future<CollectionRuleOrder> loadBookSeriesRuleOrder() =>
      collections.loadBookSeriesRuleOrder(_db);

  Future<MediaPrivacyClock> mediaPrivacyClock(TagHostKind kind, String key) =>
      _db.mediaPrivacyClock(kind, key);

  Future<int> resolveActiveProfileId() => _db.resolveActiveProfileId();

  Future<List<SyncDeletionTombstoneRow>> syncDeletionTombstonesOfType(
    String type,
  ) => _db.getSyncDeletionTombstonesOfType(type);

  Future<Map<String, PortableSettingValue>> loadLocalPortableSettings() =>
      settings.loadLocalPortableSettings(_db);

  /// 一行 `favorite_sentences`（源库或本库的原始列）解成收藏句。
  FavoriteSentence favoriteSentenceFromRow(Map<String, Object?> data) =>
      FavoriteSentenceRepository.fromRow(_db.favoriteSentences.map(data));

  /// 阅读进度仓对 [writes] 的裁决里会落地几条（只算不写）。
  Future<int> countReaderPositionLandings(List<ReaderProgressWrite> writes) =>
      ReaderProgressStore(_db).countLandings(writes);

  /// 章状态仓对备份章状态 [rows] 的裁决里会落几章（只算不写，与
  /// [BackupMergeTarget.commitMangaChapterStates] 同一套分派与裁决）。
  Future<int> countMangaChapterLandings(
    List<MangaChapterStateRow> rows, {
    required ReaderProgressGuard guard,
  }) => MangaProgressStore(_db).countBackupLandings(rows, guard: guard);

  /// 本库全部收藏句。
  Future<List<FavoriteSentence>> favoriteSentences() =>
      FavoriteSentenceRepository(_db).getAll();
}

/// 备份合并的本库门面（见库注释）：[BackupMergeReader] 的读 + 下面点名的写入口。
final class BackupMergeTarget extends BackupMergeReader {
  BackupMergeTarget(super.db);

  /// 整个合并跑在这一个事务里（中途失败整库回滚）。
  Future<T> transaction<T>(Future<T> Function() action) =>
      _db.transaction(action);

  // ---- 非内核表的写 -------------------------------------------------------

  /// 写 [target] 的一条原始 SQL：[sql] 必须以 `INSERT [OR IGNORE|REPLACE] INTO <target>` /
  /// `UPDATE <target>` / `DELETE FROM <target>` 开头、不含 `;`（见库注释），否则整条拒绝、
  /// 什么都不执行。
  Future<void> write(
    BackupMergeWriteTarget target,
    String sql, {
    List<Object?> args = const <Object?>[],
  }) async {
    if (sql.contains(';') || !_writeHead(target).hasMatch(sql)) {
      throw ArgumentError.value(
        sql,
        'sql',
        'a backup merge write is one statement on ${target.sql}',
      );
    }
    await _db.customStatement(sql, args);
  }

  static RegExp _writeHead(BackupMergeWriteTarget target) => RegExp(
    r'^\s*(?:INSERT(?:\s+OR\s+(?:IGNORE|REPLACE))?\s+INTO|UPDATE|DELETE\s+FROM)'
    '\\s+"?${RegExp.escape(target.sql)}"?(?:\\s|\\(|\$)',
    caseSensitive: false,
  );

  /// 建（先删同名的）连接级临时表 [table]。
  Future<void> createScratch(BackupMergeScratchTable table) async {
    await dropScratch(table);
    await _db.customStatement(
      'CREATE TEMP TABLE ${table.name} (${table.columns})',
    );
  }

  /// 删连接级临时表 [table]（不存在时什么都不做）。
  Future<void> dropScratch(BackupMergeScratchTable table) =>
      _db.customStatement('DROP TABLE IF EXISTS ${table.sql}');

  Future<void> applyMusicTrackUidAliases() => _db.applyMusicTrackUidAliases();

  Future<int> scrubMusicPlayEventCredentials() =>
      _db.scrubMusicPlayEventCredentials();

  Future<int> reconcileMusicServerDownloadsIntoLibrary({required int at}) =>
      _db.reconcileMusicServerDownloadsIntoLibrary(at: at);

  Future<void> mergeWebBrowserHistoryEntry({
    required String url,
    required String title,
    required int lastVisitedAt,
    required int visitCount,
  }) => _db.mergeWebBrowserHistoryEntry(
    url: url,
    title: title,
    lastVisitedAt: lastVisitedAt,
    visitCount: visitCount,
  );

  Future<int> upsertWebBrowserBookmarkFromSync({
    required String uid,
    required String title,
    required String? url,
    required String? parentUid,
    required int position,
    required int createdAt,
    required int updatedAt,
  }) => _db.upsertWebBrowserBookmarkFromSync(
    uid: uid,
    title: title,
    url: url,
    parentUid: parentUid,
    position: position,
    createdAt: createdAt,
    updatedAt: updatedAt,
  );

  /// 可移植设置经同步页「同步设置」同一个落库函数写进来（`preferences`）。键是 [adopt]
  /// 的各个键（与 `settings_sync.applyAdoptedSettings` 同一语义）。
  @rawPrefOpaqueAccess
  Future<int> applyAdoptedSettings(
    Map<String, PortableSettingValue> adopt, {
    required int nowMs,
  }) => settings.applyAdoptedSettings(_db, adopt, nowMs: nowMs);

  /// 阅读位置经进度仓落地（裁决与广播都在进度仓，BUG-5655）。
  Future<int> commitReaderPositions(List<ReaderProgressWrite> writes) =>
      ReaderProgressStore(_db).commitAll(writes);

  /// 漫画章状态经章状态仓落地（按书的形态分派、裁决与广播都在仓里，BUG-5841）。
  Future<int> commitMangaChapterStates(
    List<MangaChapterStateRow> rows, {
    required ReaderProgressGuard guard,
  }) => MangaProgressStore(_db).adoptBackupStates(rows, guard: guard);

  /// 收藏句整表写回（`favorite_sentences`）。
  Future<void> replaceFavoriteSentences(List<FavoriteSentence> sentences) =>
      FavoriteSentenceRepository(_db).replaceAll(sentences);

  // ---- 同步内核的表 -------------------------------------------------------

  /// 内核落地：标签清单（在线同步同一个函数）。
  Future<int> applyTagManifest(TagManifest remote, {required int nowMs}) =>
      tags.applyTagManifest(_db, remote, nowMs: nowMs);

  /// 内核落地：作品图谱清单（在线同步同一个函数）。
  Future<int> applyMediaLinkManifest(
    MediaLinkManifest remote, {
    required int nowMs,
  }) => media_links.applyMediaLinkManifest(_db, remote, nowMs: nowMs);

  /// 内核落地：合集变更集（在线同步同一个应用器）。
  Future<int> applyCollectionChanges(CollectionLocalChanges changes) =>
      collections.applyCollectionLocalChanges(_db, changes);

  /// 合集成员里滞留的 EPUB 透传键升格成本机 uid：备份用 SQL 插书绕过了 `insertEpubBook`
  /// 的入口自愈，插完书先自愈一次，合集清单才读得到本机 uid（与在线同步落书同一个 DAO）。
  /// 写 `media_collection_items` 的成员键，不改成员集合。
  Future<int> reconcileEpubCollectionMemberKeys() =>
      _db.reconcileEpubCollectionMemberKeys();

  /// 作品级私密标记：备份带进来的条目在源设备属于隐私来源、本机没有承接的隐私来源时补上，
  /// 与本机删隐私来源（`deleteMediaSource`）同一个用户意图 DAO——不是合并对侧的私密时钟
  /// （那经 [applyTagManifest] 按时钟落地）。
  Future<void> setMediaPrivate(
    TagHostKind kind,
    String key, {
    required int at,
  }) => _db.setMediaPrivate(kind, key, true, at: at);

  /// 备份新建的合集带过备份里的建行时刻与封面借用：在线同步不同步这两样（封面是设备本地
  /// 路径），清单表达不了。只写这一行的这两列，不碰成员 / 墓碑 / 序。
  Future<void> carryCollectionCreation(
    int collectionId, {
    required int createdAt,
    required String? coverSource,
  }) => _db.customStatement(
    'UPDATE media_collections SET created_at = ?, cover_source = ? '
    'WHERE id = ?',
    <Object?>[createdAt, coverSource, collectionId],
  );
}

/// 待合并备份库的只读视图：合并前在它上面物化清单类种类的清单。
///
/// 库由恢复流程自己开、自己关：它本来就要先开一次备份库把它迁到当前 schema，同一个
/// 连接一直开到合并结束、包成这个视图交给引擎，备份库不再为合并另开一次。开库没有只读
/// 模式，所以只读靠这个类型：视图上只有读。
final class BackupMergeSource {
  BackupMergeSource(this._db);

  final FushiDatabase _db;

  /// [kind] 在备份库上的清单（与在线同步读本机清单是同一个 loader）。
  Future<M> loadManifest<M extends CanonicalJsonManifest>(
    HostedManifestKind<M> kind,
  ) => kind.loadLocal(_db);

  Future<CollectionBookIdentityIndex> collectionBookIdentityIndex() =>
      CollectionBookIdentityIndex.load(_db, withGames: false);

  Future<List<MediaCollectionRow>> allMediaCollections() =>
      _db.getAllMediaCollections();

  Future<GameIdentityIndex> gameIdentityIndex() => GameIdentityIndex.load(_db);
}
