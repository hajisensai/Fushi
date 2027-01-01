import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter/foundation.dart';
import 'package:fushi_engine/media/video/video_member_file.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show replaceFileAtomically, replaceFileAtomicallySync;
import 'package:fushi_engine/models/audio_source_config.dart'
    show kAudioSourceConfigsPrefKey;
import 'package:fushi_engine/models/local_audio_library_health.dart';
import 'package:fushi_engine/media/video/strm_file.dart'
    show isNetworkOnlyVideoPath, kSourceLibrarySftpScheme;
import 'package:fushi_engine/sync/local_audio_library_store.dart'
    show
        LocalAudioLibraryStore,
        kLocalAudioCopyDbName,
        kLocalAudioCopyFileName,
        kLocalAudioDbsPrefKey;
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/prefs/pref_path_shapes.dart';
import 'package:fushi/src/sync/backup_merge/backup_merge_engine.dart';
import 'package:fushi/src/sync/backup_merge_target.dart';
import 'package:fushi/src/sync/backup_srs_merge.dart';
import 'package:fushi/src/sync/backup_srs_tables.dart';
import 'package:fushi/src/sync/pref_redaction_policy.dart';
import 'package:fushi_engine/srs/srs_media_store.dart' show SrsMediaStore;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudiobookRepository;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/srs/srs_backup_bundle.dart';
import 'package:fushi_engine/srs/srs_backup_merge.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_srs/fushi_srs.dart'
    show
        SrsCore,
        SrsGen4Migration,
        SrsGen4MigrationStatus,
        SrsGenState,
        SrsStoreOpenBlocked;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:fushi_engine/media/video/anime_source_video_path.dart';
import 'package:fushi/src/storage/app_database_host_context.dart';
import 'package:fushi_engine/storage/path_containment.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/download_layout.dart';
import 'package:fushi/src/storage/v182_local_audio_copies.dart';
import 'package:fushi_engine/storage/long_path_tree.dart';

part 'backup_service/blob_paths.part.dart';
part 'backup_service/music_privacy.part.dart';
part 'backup_service/fs_retry.part.dart';
part 'backup_service/restore.part.dart';
part 'backup_service/srs_restore.part.dart';
part 'backup_service/table_rules.part.dart';

/// 备份 / 恢复流程开的库不归存储只读门（`fushi_storage_write_access` 账本逐文件登记）：
/// 它们开的是备份暂存副本、待合并的备份库，或恢复流程里主连接已关之后的库目录——都是
/// 用户显式发起的备份 / 恢复，只读态（「数据已迁移到新版」）下仍要能导出与恢复。
const StorageWriteAccess _backupAccess = StorageWriteAccess.exempt(
  '备份暂存副本 / 待合并的备份库 / 恢复流程独占的库目录',
);

/// Optional file-tree categories a backup export can include. The database
/// (`fushi.db`) is NOT a category - it carries every table's metadata
/// (books / stats / favorites / profiles / settings / dictionary records) whose
/// rows FK into each other, so it is ALWAYS exported as one consistent blob;
/// only the bulky sidecar file trees below are individually selectable.
///
/// When [BackupService.createBackup] is called with a [categories] set, only the
/// listed trees are packed; an unselected tree's root is skipped exactly as if
/// the user had no such content. A null set means "everything" (the legacy
/// all-in export), so existing callers are unchanged.
enum BackupCategory {
  /// Imported dictionary resource files (`dictionaryResources/`).
  dictionary,

  /// Extracted book content tree (`hoshi_books/`: epub + html/images/fonts +
  /// covers).
  books,

  /// Audiobook audio + alignment files (`audiobooks/`).
  audiobooks,

  /// User-imported custom font files (`custom_fonts/`).
  fonts,

  /// Video files referenced by `video_books.video_path` / playlist episodes.
  ///
  /// Videos can be very large and are often stored outside the app documents
  /// directory, so the UI leaves this category opt-in by default.
  videos,

  /// Local audio pronunciation databases (`local_audio_*.db` + `-wal`/`-shm`),
  /// stored flat in the support/database directory alongside `fushi.db`. The
  /// `local_audio_dbs` preference stores their absolute paths, so without
  /// packing the files a restore points at databases that never crossed over
  /// and the local audio sources silently disappear (TODO-941). Packed under
  /// the `localAudio/` archive prefix; these sets can be large (Forvo-style
  /// audio), so the UI leaves this opt-in by default like videos.
  localAudio,

  /// Galgame library (`galgames` + its `galgame_sources` scrape snapshots) and
  /// the game cover files (`<documents>/game_covers/<id>.<ext>`, packed under
  /// the `game_covers/` archive prefix). Before this category existed the game
  /// rows always rode the whole-DB blob (never excludable, never skippable on
  /// import) while the covers never travelled at all. Play-session facts
  /// (`galgame_sessions`, game-kind `study_segments` / `activity_events`) are
  /// STATISTICS and follow that category, not this one. Included by default.
  games,

  /// 音乐用户数据（音乐模块 §10）：歌单 + 条目、歌词缓存与编辑、MV 绑定、播放流。
  /// 曲库目录本身（曲目 / 专辑 / 艺人 / 署名 / 光盘来源）是本机重扫出来的、装的是
  /// 本机绝对路径，属设备本地、不随这个类别走；封面缓存同样不进备份。
  music,

  /// Reading progress: where you left off in every book. Covers every table
  /// the table rules file under this category (`backupTablesFollowing`):
  /// `reader_positions`, `bookmarks`, the in-app browser history / bookmarks,
  /// and the v183 playback-progress tables (`audiobook_progress`, …). When
  /// unticked these rows are stripped from the exported DB copy, so the backup
  /// carries the library WITHOUT any position/bookmark. Included by default.
  progress,

  /// Reading / video / mining statistics. Covers
  /// `reading_statistics`, `reading_hourly_logs`, `video_watch_statistics`,
  /// `video_hourly_logs`, `mining_statistics`, `lookup_mining_counters`,
  /// `mined_sentences`, plus the two fact streams
  /// `activity_events` (home Activity timeline) and `galgame_sessions`
  /// (play-session facts; the `galgames` library rows themselves are content,
  /// not statistics, and always travel). `favorite_words` is user favorites
  /// content gated on [books] alongside `favorite_sentences` (BUG-2421).
  /// Stripped from the DB copy when unticked. Included by default.
  statistics,

  /// App + reader settings -- the `preferences` table's pure-settings rows
  /// (everything EXCEPT favorite sentences and the content-registry prefs owned
  /// by the fonts / local-audio / audio categories; see
  /// [BackupService.settingsPrefPredicate]) plus the tables the table rules
  /// file under this category (`anki_mappings`, per-book playback settings…). Stripped from the
  /// DB copy when unticked; on import the LOCAL device's settings are preserved
  /// instead of being wiped to empty (never turn "exclude settings" into "wipe
  /// settings"). Included by default.
  settings,

  /// Configuration profiles -- the `profiles`, `profile_settings`,
  /// `media_type_profiles`, `book_profiles` and `language_profiles` tables.
  /// Stripped from the DB
  /// copy when unticked; on import the LOCAL device's profiles are preserved
  /// instead of being wiped to empty. Included by default.
  profiles,

  /// 复习（SRS）：内核按集合导出的操作流（`srs/manifest.json` + `srs/<n>.bin`，G11-4，
  /// srs_backup_bundle.dart）+ 媒体目录 `<support>/srs_media/`（按 profile 子目录原样打包，
  /// 归档前缀 `srs_media/`，文件名 = 内容 sha1）。旧形态照样认：协议 3 的 `srs.db` 条目
  /// （2026-10-23 起）、SRS 表在 `fushi.db` 条目里的老备份（见 backup_srs_tables.dart）。
  ///
  /// **依赖 `profiles` 的 uid**：复习数据按 profile 归属。覆盖恢复 = 新建一份空的新代库、把备份的
  /// 复习数据落进去、再换下本机的（本机的旧库改名留作回退，不删）；落库时按 uid / 名字对上本机
  /// 档案（同 uid / 同名且无数据未发布则认领备份的集合 / 否则新建「（备份）」档案），不留孤儿。导出时不勾
  /// `profiles` 但勾了本类别，仍保留拥有 SRS 数据的那几行 `profiles`（只有名字与 uid，
  /// 档案设置照样剥离），否则恢复端无从得知这些数据该归到哪个档案。
  ///
  /// SRS 是默认关闭的模块：本机没有 SRS 数据（无用户笔记、媒体目录为空）时，导出 /
  /// 导入界面都不显示这一项（见 [BackupContentSummary.present]）。
  srs,
}

/// 带**文件树**的类别（书 / 有声书 / 视频 / 词典 / 字体 / 本地音频 / 游戏封面）。整库备份
/// （[BackupService.createBackup] 的 `fullDatabase`）里只有它们可挑：库里的数据（书库行、进度、
/// 统计、设置、配置档案、音乐、复习笔记与记录）一律都在，挑的只是这些文件带不带。
const Set<BackupCategory> kBackupFileCategories = <BackupCategory>{
  BackupCategory.dictionary,
  BackupCategory.books,
  BackupCategory.audiobooks,
  BackupCategory.fonts,
  BackupCategory.videos,
  BackupCategory.localAudio,
  BackupCategory.games,
};

/// 覆盖前快照（`BackupRestoreService.overwriteSnapshotPath`）的预览：快照文件本身
/// 与其中「当前库没有」的书（BUG-4701）。
class OverwriteSnapshotPreview {
  const OverwriteSnapshotPreview({
    required this.path,
    required this.sizeBytes,
    required this.createdAt,
    required this.missingBooks,
    required this.missingVideoCount,
  });

  final String path;
  final int sizeBytes;

  /// 覆盖导入完成的时刻（保留期起点，读自起点记录而不是快照文件的修改时刻）。
  final DateTime createdAt;

  /// 快照里有、当前库没有（也没被删除墓碑挡住）的书，含书文件已不在盘上的。
  final List<OverwriteSnapshotBook> missingBooks;

  /// 快照里有、当前库没有、且本机还能播放的视频条数。
  final int missingVideoCount;

  /// 到这一刻快照会在启动时被自动删除
  /// （`BackupRestoreService.overwriteSnapshotRetention`）。
  DateTime get expiresAt =>
      BackupRestoreService.overwriteSnapshotExpiresAt(createdAt);

  /// 恢复时真正会补回来的书（书文件还在盘上）。
  List<OverwriteSnapshotBook> get restorableBooks => <OverwriteSnapshotBook>[
    for (final OverwriteSnapshotBook b in missingBooks)
      if (b.filesPresent) b,
  ];

  /// 书文件已不在盘上的书：恢复时**跳过**（插回来只是打不开的空壳），
  /// 界面列出书名、提示重新导入。
  List<OverwriteSnapshotBook> get booksWithoutFiles => <OverwriteSnapshotBook>[
    for (final OverwriteSnapshotBook b in missingBooks)
      if (!b.filesPresent) b,
  ];

  /// 从快照恢复会不会补回任何书 / 视频。
  bool get hasRestorableContent =>
      restorableBooks.isNotEmpty || missingVideoCount > 0;
}

/// 覆盖前快照里的一本书。
class OverwriteSnapshotBook {
  const OverwriteSnapshotBook({
    required this.bookKey,
    required this.title,
    required this.filesPresent,
  });

  final String bookKey;
  final String title;

  /// 书目录（`extract_dir`）还在盘上。
  final bool filesPresent;
}

/// 本版写出的备份格式版本（第 3 批设计 §4.1，[BackupMeta.formatVersion]）。
///
/// - 1：v182 及以前（清单里没有 `formatVersion` 字段）。包内库存**源设备的绝对路径**；清单记
///   源设备的内容根（`booksRoot` / `audiobooksRoot` / `fontsRoot` / `localAudioRoot` /
///   `gameCoversRoot`）与随包视频 `videoFiles`（源绝对路径 → `videos/` 下的相对路径）。新版
///   导入时包内库按这些根做一遍 v183（[BackupMeta.sourceRoots]），之后与 2 无差别。
/// - 2：包内库存逻辑路径（`StoredPath`），换设备不改写一个字节；清单不再记内容根，随包散文件
///   记在 [BackupMeta.externalFiles]（库内路径文本 → 包内路径）。
///
/// 读到比本值大的包显式拒绝（[BackupMeta.isFromNewerApp]、[UnsupportedBackupFormatException]）。
const int kBackupFormatVersion = 2;

/// 备份包的格式比本版认识的新（[BackupMeta.formatVersion] > [kBackupFormatVersion]）。
/// 恢复 / 合并在动任何文件之前抛它；界面与 ctl 入口在校验阶段按
/// [BackupMeta.isFromNewerApp] 先拦。
final class UnsupportedBackupFormatException implements Exception {
  /// 见字段。
  const UnsupportedBackupFormatException(this.formatVersion);

  /// 包里的格式版本。
  final int formatVersion;

  @override
  String toString() =>
      'UnsupportedBackupFormatException: backup format $formatVersion is newer '
      'than this app supports ($kBackupFormatVersion)';
}

/// 上一次覆盖导入已经换进了主库、但本机层的回灌还没做完（标记与换库前快照都在）：这一步
/// 只能在开库之前由启动恢复（[BackupRestoreService.recoverPendingRestore]）做完，活库开着时
/// 不能重放。新的导入在动任何文件之前拒绝，提示重启 app。没走到提交点的失败现场不走这里，
/// 导入当场收尾。
final class RestoreRecoveryPendingException implements Exception {
  const RestoreRecoveryPendingException();

  @override
  String toString() =>
      'RestoreRecoveryPendingException: the previous restore still has to be '
      'finished at startup; restart the app before importing again';
}

class BackupMeta {
  BackupMeta({
    required this.appVersion,
    required this.schemaVersion,
    required this.createdAt,
    required this.bookCount,
    required this.statsCount,
    this.formatVersion = kBackupFormatVersion,
    this.externalFiles = const <String, String>{},
    this.booksRoot,
    this.audiobooksRoot,
    this.fontsRoot,
    this.localAudioRoot,
    this.gameCoversRoot,
    this.videoFiles = const <String, String>{},
    this.excludedCategories = const <String>{},
    this.videoBookCount,
    this.audiobookCount,
    this.gameCount,
    this.progressCount,
    this.srsNoteCount,
    this.musicCount,
    this.fullDatabase = false,
  }) : assert(
         formatVersion == 1 ||
             (booksRoot == null &&
                 audiobooksRoot == null &&
                 fontsRoot == null &&
                 localAudioRoot == null &&
                 gameCoversRoot == null &&
                 videoFiles.isEmpty),
         'source content roots / videoFiles only exist in format-1 backups',
       ),
       assert(
         formatVersion >= 2 || externalFiles.isEmpty,
         'externalFiles only exists from format 2 on',
       );

  final String appVersion;
  final int schemaVersion;
  final DateTime createdAt;
  final int bookCount;
  final int statsCount;

  /// 备份格式版本（见 [kBackupFormatVersion]）。清单里没有这个字段的旧包为 1。
  final int formatVersion;

  /// 包是不是比本机这版 app 新：格式版本更大，或包内库 schema 比本机库新。校验阶段（导入
  /// 界面、ctl `backup validate` / `backup restore`）按它拒绝，提示先升级 app。
  bool isFromNewerApp(int localSchemaVersion) =>
      formatVersion > kBackupFormatVersion ||
      schemaVersion > localSchemaVersion;

  /// 格式比本版新时抛 [UnsupportedBackupFormatException]（恢复 / 合并在动任何文件前调）。
  void checkFormatSupported() {
    if (formatVersion > kBackupFormatVersion) {
      throw UnsupportedBackupFormatException(formatVersion);
    }
  }

  /// Number of `video_books` rows carried in this backup's DB blob (0 when the
  /// video category was unticked → every row was stripped on export). Lets the
  /// import dialog offer the video toggle even for a backup that packed NO video
  /// FILES (streaming/http videos, or a video whose file could not be packed) —
  /// videos live in the overwrite DB blob regardless of files, so a files-only
  /// count would hide them and import them uninvited (BUG-779). Null for older
  /// backups that predate this field; import falls back to a DB-blob peek.
  final int? videoBookCount;

  /// Number of `audiobooks` rows carried in this backup's DB blob (0 when the
  /// audiobooks category was unticked → every row stripped on export). Same role
  /// as [videoBookCount]: lets the import dialog offer the audiobooks toggle even
  /// when no audiobook FILES were packed. Null for older backups → import falls
  /// back to a DB-blob peek (BUG-781).
  final int? audiobookCount;

  /// Number of `galgames` rows carried in this backup's DB blob (0 when the
  /// games category was unticked → every row stripped on export). Same role as
  /// [videoBookCount]: lets the import dialog offer the games toggle even when
  /// no cover FILES were packed. Null for older backups → import falls back to
  /// a DB-blob peek.
  final int? gameCount;

  /// Number of progress rows (`reader_positions` + `manga_chapter_states` +
  /// `bookmarks`) carried in this
  /// backup's DB blob (0 when the progress category was unticked). Progress is
  /// DB-only — it has no archive file tree to count — so without this the
  /// import dialog could never tell whether the backup carries any progress and
  /// never offered the toggle. Null for older backups → DB-blob peek.
  final int? progressCount;

  /// 本备份里的 SRS 用户笔记数（kind = note 的身份记录；复习类别未勾时为 0——SRS 不随包）。与 [progressCount] 同一角色：让导入对话框
  /// 不必窥探 DB 就知道是否该给「复习」开关。老备份为 null → 导入回退 DB 窥探。
  final int? srsNoteCount;

  /// 本备份 DB 里的音乐用户数据行数（[musicUserTables] 合计；类别未勾时为 0）。
  /// 与 [srsNoteCount] 同一角色；老备份为 null → 导入回退 DB 窥探。
  final int? musicCount;

  /// 整库备份（定时还原点，用户 2026-11-25 拍板）：主库是整库、没按类别剥过行（只剥了凭据与
  /// 设备本地表，覆盖恢复照常从本机回灌）。[excludedCategories] 这时只列**没带文件**的文件类别
  /// （[kBackupFileCategories]）与这会儿读不了的数据类别。覆盖恢复据此：整库换入、不跑任何按
  /// 类别的剥行；只换包里带着的文件树，没带的文件树与本机文件原样不动。老备份 / 手动导出为 false。
  final bool fullDatabase;

  /// 清单记了行数、导入按行数决定是否出开关的 DB 内容类别（[currentRuleRowCount] 的定义域）。
  static const List<BackupCategory> rowCountedCategories = <BackupCategory>[
    BackupCategory.videos,
    BackupCategory.audiobooks,
    BackupCategory.games,
    BackupCategory.progress,
    BackupCategory.statistics,
    BackupCategory.srs,
    BackupCategory.music,
  ];

  /// 清单里 [category]（[rowCountedCategories] 之一）的行数，**仅当**它是按本版类别口径数出
  /// 来的；字段缺失（老格式），或导出方 schema 早于该类别表集合最近一次变动
  /// （[backupCategoryRulesSince]）时返回 null，导入回退窥探：把包内库的临时副本用导入同一个
  /// 开库入口迁到当前 schema，再按本版口径现数（迁移失败则该类别按「存在」处理，不当成 0）。
  ///
  /// 例：v182 导出时 `manga_chapter_states` 随「书」走，不勾「进度」的包照样带着章状态，
  /// 而清单的 [progressCount] 不数它（= 0）。信了这个 0，覆盖导入就不出「进度」开关、把
  /// 章状态整表剥掉。
  int? currentRuleRowCount(BackupCategory category) {
    if (schemaVersion < (backupCategoryRulesSince[category] ?? 0)) return null;
    return switch (category) {
      BackupCategory.videos => videoBookCount,
      BackupCategory.audiobooks => audiobookCount,
      BackupCategory.games => gameCount,
      BackupCategory.progress => progressCount,
      BackupCategory.statistics => statsCount,
      BackupCategory.srs => srsNoteCount,
      BackupCategory.music => musicCount,
      _ => throw ArgumentError.value(
        category,
        'category',
        'not a row-counted backup category',
      ),
    };
  }

  /// 随包的**散文件 / 散目录**（格式 2 起）：库内路径文本（[StoredPath.encode]，导出时这一行
  /// 存的值）→ 包内路径（`videos/<书 uid>/<序号>-<文件名>`、`download_manga/<bookKey>`）。
  ///
  /// 按类目整树打包的内容（书、有声书、字体、游戏封面、复习媒体、本地发音库）落回本机同一个
  /// 区域，库里的逻辑路径原样就能解析，不需要记。这里只记**不按树打包**、恢复后落点与原值
  /// 不同的那些：导入视频（用户自己的文件，库里多是 `fushi-ext:`，恢复进本机的
  /// `videos/` 区域）与下载根里的在线漫画（恢复进本机当前下载根）。恢复时**只改这些值**
  /// （[BackupRestoreService] 的 `_relocatePackedPaths`），不是旧意义上的全库路径改写。
  final Map<String, String> externalFiles;

  /// 格式 1 才有：源设备上书库正文根 `<documents>/fushi_books`（更老的包是 `hoshi_books`）。
  /// 只用来拼 [sourceRoots]；格式 2 不再写。
  final String? booksRoot;

  /// 格式 1 才有：源设备上的 `<documents>/audiobooks`（同上）。
  final String? audiobooksRoot;

  /// 格式 1 才有：源设备上的 `<documents>/custom_fonts`（同上）。
  final String? fontsRoot;

  /// 格式 1 才有：源设备上本地发音库（`local_audio_*.db`）所在的支持目录（同上）。
  final String? localAudioRoot;

  /// 格式 1 才有：源设备上的 `<documents>/game_covers`（同上）。
  final String? gameCoversRoot;

  /// 格式 1 才有：随包视频的源绝对路径 → `videos/` 下的相对路径。导入时经包内库同一个换算器
  /// 归一成 [externalFiles] 的形态（`_PackedPaths`），之后与格式 2 无差别。
  final Map<String, String> videoFiles;

  /// 随包视频文件个数（导入对话框的「视频」计数回退）。
  int get packedVideoFileCount => formatVersion >= 2
      ? externalFiles.values
            .where((String v) => slashPathUnder(_videosPrefix, v) != null)
            .length
      : videoFiles.length;

  /// 格式 1 的包内库做 v183 时用的**源设备**根表（第 3 批设计 §4.1 `forBackupBlob`）。
  ///
  /// documents 取任何一个记了的 documents 子区域根的父目录（书库根、有声书根、字体根、游戏
  /// 封面根都是 `<documents>/<一段>`：只勾了有声书的包也认得出 documents），support 取
  /// [localAudioRoot]。几个根给出的 documents 不一致（清单坏了）时不认 documents，相应的
  /// 值落 `fushi-ext:`（无损，与「前缀对不上原样保留」一致）。字段都缺的包只剩旧容器提示。
  /// 格式 2 的包内库已是逻辑路径，v183 的 D2 段对它是空操作，这里返回空表。
  ///
  /// 打开包内库（会触发 v183 改写）时用 `AppDatabaseHostContexts.backupBlob(sourceRoots)`。
  StorageRootTable get sourceRoots {
    if (formatVersion >= 2) return StorageRootTable.none;
    final Set<String> documents = <String>{
      for (final String? child in <String?>[
        booksRoot,
        audiobooksRoot,
        fontsRoot,
        gameCoversRoot,
      ])
        if (child != null && child.isNotEmpty)
          foreignPathContext(child).dirname(child),
    };
    return StorageRootTable(<StorageRootId, String>{
      if (documents.length == 1) StorageRootId.documents: documents.single,
      if (localAudioRoot case final String support when support.isNotEmpty)
        StorageRootId.support: support,
    });
  }

  /// Enum names ([BackupCategory.name]) of the categories the user UNTICKED for
  /// this export (TODO-1193). Import reads `settings` / `profiles` from here to
  /// know a layer is empty BY CHOICE and must be preserved from the local
  /// device rather than restored empty. Empty for a legacy backup (all-in).
  final Set<String> excludedCategories;

  Map<String, dynamic> toJson() => {
    'appVersion': appVersion,
    'schemaVersion': schemaVersion,
    // 格式 1 的清单没有这个字段（读侧缺省即 1）；写格式 1 只发生在测试夹具里。
    if (formatVersion >= 2) 'formatVersion': formatVersion,
    'createdAt': createdAt.toIso8601String(),
    'bookCount': bookCount,
    'statsCount': statsCount,
    if (externalFiles.isNotEmpty) 'externalFiles': externalFiles,
    if (booksRoot != null) 'booksRoot': booksRoot,
    if (audiobooksRoot != null) 'audiobooksRoot': audiobooksRoot,
    if (fontsRoot != null) 'fontsRoot': fontsRoot,
    if (localAudioRoot != null) 'localAudioRoot': localAudioRoot,
    if (gameCoversRoot != null) 'gameCoversRoot': gameCoversRoot,
    if (videoFiles.isNotEmpty) 'videoFiles': videoFiles,
    if (excludedCategories.isNotEmpty)
      'excludedCategories': excludedCategories.toList(),
    if (videoBookCount != null) 'videoBookCount': videoBookCount,
    if (audiobookCount != null) 'audiobookCount': audiobookCount,
    if (gameCount != null) 'gameCount': gameCount,
    if (progressCount != null) 'progressCount': progressCount,
    if (srsNoteCount != null) 'srsNoteCount': srsNoteCount,
    if (musicCount != null) 'musicCount': musicCount,
    if (fullDatabase) 'fullDatabase': true,
  };

  /// 解析清单。格式 1 的字段（内容根、`videoFiles`）只在格式 1 的包里读；格式 2 起的包里
  /// 出现它们是坏包，按缺失处理（不拿它们去拼根）。
  factory BackupMeta.fromJson(Map<String, dynamic> json) {
    final int formatVersion = json['formatVersion'] as int? ?? 1;
    final bool legacy = formatVersion == 1;
    Map<String, String> stringMap(Object? raw) =>
        (raw as Map?)?.map(
          (dynamic k, dynamic v) => MapEntry(k as String, v as String),
        ) ??
        const <String, String>{};
    return BackupMeta(
      appVersion: json['appVersion'] as String,
      schemaVersion: json['schemaVersion'] as int,
      createdAt: DateTime.parse(json['createdAt'] as String),
      formatVersion: formatVersion,
      // Optional for backward compatibility with older backups.
      bookCount: json['bookCount'] as int? ?? 0,
      statsCount: json['statsCount'] as int? ?? 0,
      externalFiles: legacy
          ? const <String, String>{}
          : stringMap(json['externalFiles']),
      booksRoot: legacy ? json['booksRoot'] as String? : null,
      audiobooksRoot: legacy ? json['audiobooksRoot'] as String? : null,
      fontsRoot: legacy ? json['fontsRoot'] as String? : null,
      localAudioRoot: legacy ? json['localAudioRoot'] as String? : null,
      gameCoversRoot: legacy ? json['gameCoversRoot'] as String? : null,
      videoFiles: legacy
          ? stringMap(json['videoFiles'])
          : const <String, String>{},
      excludedCategories:
          (json['excludedCategories'] as List?)
              ?.map((dynamic e) => e as String)
              .toSet() ??
          const <String>{},
      videoBookCount: json['videoBookCount'] as int?,
      audiobookCount: json['audiobookCount'] as int?,
      gameCount: json['gameCount'] as int?,
      progressCount: json['progressCount'] as int?,
      srsNoteCount: json['srsNoteCount'] as int?,
      musicCount: json['musicCount'] as int?,
      fullDatabase: json['fullDatabase'] as bool? ?? false,
    );
  }

  static BackupMeta? tryParse(String source) {
    try {
      return BackupMeta.fromJson(jsonDecode(source) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }
}

/// Per-category presence + item counts describing what a backup carries, driving
/// the "what's inside" manifest and the import "choose what to restore" toggles
/// (TODO-1358). Counts use the natural unit per category (dictionaries / books /
/// audiobooks / video files / font files / local-audio DBs). A category with no
/// countable content is simply absent from both [counts] and [present].
class BackupContentSummary {
  const BackupContentSummary({
    this.counts = const <BackupCategory, int>{},
    this.present = const <BackupCategory>{},
    this.needsUpgrade = const <BackupCategory>{},
  });

  /// Item count per category that carries countable content in this backup.
  final Map<BackupCategory, int> counts;

  /// Every category this backup / device carries content for.
  final Set<BackupCategory> present;

  /// 本机有这类数据、但要先升级才能导出的类别（导出侧）：目前只有复习——本机只有协议 3 的复习库、还没迁移成新代
  /// （[SrsStoreOpenBlocked]）时打不开、数不了，也打不进备份。导出界面把这一行显示成「需先升级」、不可勾选，其余
  /// 类别照常导出；它也在 [present] 里（数据在，不能让这一行凭空消失），[counts] 里没有它。
  final Set<BackupCategory> needsUpgrade;

  int countFor(BackupCategory c) => counts[c] ?? 0;
  bool has(BackupCategory c) => present.contains(c);
}

// ── 导出侧与恢复侧共用的常量 / 纯 SQL helper ───────────────────────────
// 归属拆分见 docs/plans/2026-09-06-sync-interconnect-refactor.md B1：两侧都用的
// 东西提到库级顶层，导出类（本文件）与恢复类（restore.part.dart）引用零改动。

/// 备份归档里主库条目名 = 活库文件名（fushi_core 单一真相源）。写侧（导出/
/// bak/临时提取路径）一律用它；读老归档（Hibiki 时代备份 / 迁移压缩包，条目名
/// `hibiki.db`）经 [_findDbEntry] 做 legacy 回退（Never break userspace）。
const String _dbName = fushiDatabaseFileName;

/// [BackupService.createBackup] 开压缩时单个条目 deflate 的上限：超过这个大小的条目（大库 /
/// 大文件）照旧 STORE。内存早已有界（`addFileNativeDeflate` 把大条目的压缩结果流式写进临时
/// 文件），这条上限只限住空闲时段一次备份的 CPU 时间与临时空间。
const int kBackupDeflateMaxEntryBytes = 512 * 1024 * 1024;
const String _metaName = 'backup_meta.json';

/// 按树打包的类目：包内前缀 ↔ 存储区域的**单一映射**（第 3 批设计 §4.1「类目 ↔
/// `StorageArea` 的对应从 D1 登记表派生，不再手写」）。
///
/// 包内前缀就是区域的 `relativePath`（读旧包时再认区域的 `legacyNames`，如书库的
/// `hoshi_books`）；导出从区域目录打包、覆盖恢复 / 合并落回同一个区域目录
/// （[directoryIn]，根表见 [backupTreeRoots]）。库里指向这些文件的值是
/// `fushi-root://<区域的根>/<区域的 relativePath>/…`，内容落回这里，值原样就能解析——
/// 调用方不再各自传内容根，没有「传错根、库里的值悬空」这条路。前缀是持久化名（冻结），
/// `backup_tree_import_targets_test.dart` 钉住它们与区域的对应。
enum BackupArchiveTree {
  /// 词典资源（`<documents>/dictionaryResources/<词典名>/…`）。
  dictionaries(BackupCategory.dictionary),

  /// 书库（`<documents>/fushi_books/…`）。
  books(BackupCategory.books),

  /// 有声书音频（`<documents>/audiobooks/…`）。
  audiobooks(BackupCategory.audiobooks),

  /// 自定义字体（`<documents>/custom_fonts/…`）。
  fonts(BackupCategory.fonts),

  /// 随包视频的恢复落点（`<documents>/videos/…`；导出侧按 [BackupMeta.externalFiles] 逐个打包）。
  videos(BackupCategory.videos),

  /// 游戏封面（`<documents>/game_covers/<galgames.id>.<ext>`）。
  gameCovers(BackupCategory.games),

  /// 复习媒体（`<support>/srs_media/<profileUid>/<sha1>.<ext>`）。
  srsMedia(BackupCategory.srs);

  const BackupArchiveTree(this.category);

  /// 这棵树归哪个备份类目（勾选 / 剥离按它）。
  final BackupCategory category;

  /// 这棵树在 D1 登记表里的区域。
  StorageArea get area => switch (this) {
    dictionaries => EngineStorageArea.dictionaryResources,
    books => EngineStorageArea.epubBooks,
    audiobooks => EngineStorageArea.audiobooks,
    fonts => AppStorageArea.customFonts,
    videos => AppStorageArea.restoredVideos,
    gameCovers => AppStorageArea.gameCovers,
    srsMedia => EngineStorageArea.srsMedia,
  };

  /// 包内前缀（= 区域的 `relativePath`）。
  String get prefix => area.relativePath;

  /// 读旧包时也认的前缀（= 区域的 `legacyNames`）。
  List<String> get legacyPrefixes => area.legacyNames;

  /// 这棵树在 [roots] 上的目录；[roots] 没有区域所在的根时 null（这棵树在本宿主不存在，
  /// 不打包也不恢复）。
  String? directoryIn(StorageRootTable roots) {
    final String? root = roots.pathOf(area.root);
    return root == null ? null : area.pathUnder(root);
  }
}

/// 备份 / 恢复这一次操作的根表：本宿主登记的受管根（[RootRegistry.hostRoots]），`support`
/// 换成这次操作的库目录 [dbDirectory]——主库是 `support` 根下的区域
/// （[AppStorageArea.mainDatabase]），操作的库目录就是它的 `support` 根。
StorageRootTable backupTreeRoots(String dbDirectory) {
  final StorageRootTable host = rootRegistry.hostRoots;
  return host.withRoots(<StorageRootId, String>{
    ...host.roots,
    StorageRootId.support: dbDirectory,
  });
}

final String _dictionaryResourcesPrefix = BackupArchiveTree.dictionaries.prefix;

/// 书树条目在归档里的前缀。写侧一律用它；读侧经 [archiveBooksPrefix] 对旧
/// Hibiki 归档（前缀 `hoshi_books`）做 legacy 回退（Never break userspace，
/// 同 [_dbName] 的 `_findDbEntry` 先例）。
final String _booksPrefix = BackupArchiveTree.books.prefix;

/// 在线漫画书目录的归档前缀：`download_manga/<bookKey>/<书目录内相对路径>`。
///
/// 在线漫画住在下载根 `<下载根>/manga/<bookKey>`（不在书库根下，下载根还可能是
/// 用户自选的外置目录），书库树打包碰不到它们。单独一个前缀、按 bookKey 分目录，
/// 恢复时落进**本机**当前下载根的 manga 域（[DownloadRoot]），与源设备的下载根在哪
/// 无关。归档前缀是持久化名，冻结。
const String _downloadMangaPrefix = 'download_manga';

/// 旧 Hibiki 时代备份/迁移归档的书树前缀（W2-7 读侧回退输入；= 书库区域的旧名）。
final String _legacyBooksPrefix = BackupArchiveTree.books.legacyPrefixes.single;
final String _audiobooksPrefix = BackupArchiveTree.audiobooks.prefix;
final String _fontsPrefix = BackupArchiveTree.fonts.prefix;
final String _videosPrefix = BackupArchiveTree.videos.prefix;
const String _localAudioPrefix = 'localAudio';

/// Game cover files (`<documents>/game_covers/<galgames.id>.<ext>`) in the
/// archive. Same name as the on-disk directory so the tree restores 1:1.
final String _gameCoversPrefix = BackupArchiveTree.gameCovers.prefix;

/// 复习媒体（`<support>/srs_media/<profileUid>/<sha1>.<ext>`）在归档里的前缀。
/// 与磁盘目录同名（[SrsMediaStore.mediaRootFor]），各 profile 子目录原样往返。
final String _srsMediaPrefix = BackupArchiveTree.srsMedia.prefix;

/// 协议 3 时代备份（2026-10-23 起、这一版之前）的 SRS 库快照条目名（与磁盘上的 `srs.db` 同名）：只读，这一版
/// 不再写它（新形态见 [kSrsBackupManifestEntry]）。更老的备份 SRS 表在 `fushi.db` 条目里（见 backup_srs_tables.dart）。
const String _srsDbName = kSrsDatabaseFileName;

/// 媒体存储写入中途的临时文件（`<name>.<rand>.tmp`，见 [SrsMediaStore.store]）：
/// 不打包、不计数。
bool _isSrsMediaTempFile(String path) => path.endsWith('.tmp');

/// Preference key (in the `preferences` table) whose JSON value is the
/// local-audio library list `[{path, displayName, enabled, sources}]`. The
/// `path` of each entry points at a `local_audio_*.db` file in the support
/// directory and is rebased onto this device's root on import (TODO-941).
const String _localAudioDbsPrefKey = LocalAudioLibraryStore.entriesPrefKey;
const String _audioSourceConfigsPrefKey = LocalAudioReferenceKeys.sources;

/// 本地发音库副本（文件名 [kLocalAudioCopyFileName]，引擎的唯一声明；计数只认库文件本身
/// [kLocalAudioCopyDbName]）的目录（[EngineStorageArea.localAudioLibraries]）在支持目录 [supportDirectory]
/// 下的位置：打包、预览计数、恢复落点都只从这个区域派生（`local_audio_copy_dir_guard_test`
/// 守着，不许拿 support 根拼）。
Directory _localAudioLibraryDirectory(String supportDirectory) => Directory(
  EngineStorageArea.localAudioLibraries.pathUnder(supportDirectory),
);

/// Persisted preference key (ReaderSettings prefix included) whose JSON
/// value is the canonical catalog `{version, fonts:[{id, name, path}]}`.
const String _fontCatalogPrefKey = 'src:reader_fushi:font_catalog';

/// Persisted legacy shadow preference keys (ReaderSettings prefix included)
/// whose JSON value is a font list `[{name, path, enabled}]`. These remain
/// import-compatible while `font_catalog` is the canonical model.
const List<String> _legacyFontPrefKeys = <String>[
  'src:reader_fushi:custom_fonts',
  'src:reader_fushi:app_ui_fonts',
  'src:reader_fushi:dict_fonts',
  'src:reader_fushi:video_sub_fonts',
  'src:reader_fushi:game_lookup_fonts',
  'src:reader_fushi:floating_lyric_fonts',
  'src:reader_fushi:srs_card_fonts',
];

/// Preference key holding the favorite-sentence JSON list (mirrors
/// `FavoriteSentenceRepository._key` / `BackupMergeEngine`). It is CONTENT
/// (favorite sentences travel / merge as content), so the `settings` category
/// strip must never delete it.
const String _favoriteSentencesPrefKey = 'favorite_sentences';

/// Device-local tables that must NEVER travel in a shared backup and are
/// always restored from this device's pre-restore bak on an overwrite import
/// (BUG-816). Same philosophy as [SyncRepository.deviceLocalPrefKeys]:
///   - `fushi_paired_peers` — LAN pairing rows including the plaintext auth
///     `token` (a live credential the HBK-AUDIT-012 pref-key sweep missed
///     because it lives in its own table, not `preferences`).
///   - `sync_baselines`      — per-asset incremental-sync causality; carrying
///     it to another device corrupts later fork detection (mirrors why
///     `_keyCollectionsBaselineMs` is device-local).
///   - `manga_*`             — Mihon repositories, executable-extension
///     identities, signer trust decisions, source state and arbitrary
///     extension preferences. APKs and runtime cookies deliberately do not
///     travel, so exporting these rows would both create broken ghost
///     extensions and risk leaking source credentials stored as preferences.
///   - `video_download_*`    — durable jobs/subscriptions are tied to this
///     installation's backend fingerprint, local paths and source-library
///     ids. Sending them to another device could enqueue work against the
///     wrong backend. Their five-table FK graph is ordered explicitly below.
///   - `clipboard_history`   — this device's copied text; a private usage
///     trace like search history, but kept across an overwrite import.
///
/// [_deviceLocalTables] is CHILD-first and is the only order allowed for a
/// wipe. [_deviceLocalTablesParentFirst] is the inverse dependency order used
/// for restore. Keeping two named lists is intentional: reusing one loop for
/// both directions silently worked before the v78 graph existed, but now
/// fails with `foreign_keys=ON`.
const List<String> _deviceLocalTables = <String>[
  'video_download_subscription_items',
  'video_download_job_subtitles',
  'video_download_job_files',
  'video_download_subscriptions',
  'video_download_jobs',
  'manga_source_preferences',
  'manga_online_sources',
  'manga_extensions',
  'manga_extension_stores',
  'manga_trusted_signers',
  'sync_baselines',
  'fushi_paired_peers',
  'web_mine_queue',
  'video_file_specs',
  'update_feed_entries',
  'manga_download_jobs',
  'pending_mine_queue',
  // v137：字幕书与远端音频的绑定。指向本机设置里的服务器配置 id，别的设备上没有意义。
  'remote_audio_bindings',
  // v194：书架条目与媒体服务器条目的归属 + 进度对齐基线。账号只在本机登录着。
  'media_server_book_links',
  // v187：本机作为互联 host 替 client 记着的 progress-only 进度。client 会重建；带到别的
  // 设备会给那台设备可能用别的键存的条目种下进度。
  'progress_only_books',
  'progress_only_positions',
  // v187 段 10：同上，在线源漫画章状态记录（作品行 + 章行）。
  'progress_only_manga_series',
  'progress_only_manga_chapters',
  'clipboard_history',
  // v124：AI 整理记录（子表先删）。描述「这台设备做过哪些整理」，撤销按合集名找，
  // 恢复后对不上的记录只是撤销时找不到目标，不会误删。
  'library_organize_changes',
  'library_organize_runs',
  // v136：AI 助手对话与操作记录，设备本地，见 2026-10-26 设计稿 §5.3。无外键（操作
  // 记录的 session_id 是逻辑引用），删除 / 回灌顺序无约束。
  'ai_agent_actions',
  'ai_agent_sessions',
  // v128：内置浏览器的标签页会话 / 最近关闭 / 下载记录（下载记录带本机落盘路径）。
  'web_browser_session_tabs',
  'web_browser_closed_tabs',
  'web_browser_downloads',
  // v130 音乐曲库目录：可由重扫重建、装的是本机绝对路径，设备本地（不出境，覆盖
  // 恢复后从本机 bak 回灌）。歌单 / 歌词 / MV 绑定 / 播放流是 BackupCategory.music。
  'music_track_credits',
  'music_tracks',
  'music_albums',
  'music_artists',
  'music_disc_sources',
  // v131：OP / ED 声纹比对的按集缓存。纯缓存、可重算；本机文件的实测结果（另一台设备
  // 可能是另一份片源，OP 位置不同），设备本地。无外键，删除 / 回灌顺序无约束。
  'video_theme_song_spans',
  // v163：作品图谱 AI 裁决缓存。纯缓存（AI 配置本身就是设备本地的），无外键。
  'media_link_ai_verdicts',
  // v165：视频内容指纹（搬家识别）。纯缓存、可由本机文件重算；另一台设备同一个
  // book_uid 可能是另一份片源，设备本地。无外键，删除 / 回灌顺序无约束。
  'video_content_fingerprints',
  // v172：本地 MV 自动匹配的视频声纹 / 已对齐记录。纯缓存、由本机文件算出，键是本机
  // 路径与 track_uid，设备本地。v191 起配对外键指着视频表，子表在前。
  'music_video_prints',
  'music_video_match_checks',
  'music_video_match_files',
  // v185：自动导入歌单的列表文件指纹（本机那份文件的修改时刻 / 大小 / 摘要 + 导入基线），
  // 设备本地。无外键，删除 / 回灌顺序无约束。
  'music_playlist_file_imports',
  // v135：游戏 VNDB 配音表缓存。纯缓存、可由 VNDB 重新取得，设备本地。无外键。
  'game_voice_casts',
  // v133：音乐刮削三表。键是 track_uid（含本机路径）、内容可由重刮重建，与曲库目录
  // 同属设备本地。无外键。
  'music_scrape_meta',
  'music_metadata_raw_snapshots',
  'music_locked_fields',
  // v145：曲目 uid 别名（同一文件的重复行并掉后，败者 uid → 胜者 uid）。uid 含本机
  // 路径，设备本地；覆盖恢复后回灌，再由 applyMusicTrackUidAliases 改指恢复进来的
  // 歌单 / 播放记录。无外键。
  'music_track_uid_aliases',
  // v153：已配对服务器上托管词典的本机目录行（键含本机配对记下的 hostId，配置列是本机
  // live 值）。配对本身（sync_hibiki_client_urls）就是设备本地的，换台设备 hostId 对不上
  // 任何配对；覆盖恢复后从本机 bak 回灌，下次目录刷新再对账。无外键。
  'remote_dictionary_metadata',
  // v175：服务器曲目（Jellyfin / Subsonic）的离线副本。装的是本机文件路径，另一台设备上
  // 没有这些文件；覆盖恢复后从本机 bak 回灌。无外键。
  'music_server_downloads',
  // v176：服务器曲目没送达的播放 / 收藏（补发队列）与客户端状态（收藏最后已知值、客户端测的
  // 响度）。都是这台设备的事：恢复别的设备的备份不能把那台的播放再补报一遍；覆盖恢复后从
  // 本机 bak 回灌。无外键。
  'music_server_pending_actions',
  'music_server_track_states',
  // 第 3 批（v183）：段账本（这台设备的迁移 / 宿主文件步骤历史）、更新流检查时刻（与
  // update_feed_entries 同去向）、LNReader（与 <support>/lnreader/ 目录同去向，子表在前）。
  'schema_migration_segments',
  'update_feed_checks',
  'lnreader_plugin_storage',
  'lnreader_plugins',
  'lnreader_stores',
];

const List<String> _deviceLocalTablesParentFirst = <String>[
  'clipboard_history',
  'progress_only_manga_chapters',
  'progress_only_manga_series',
  'progress_only_positions',
  'progress_only_books',
  'media_server_book_links',
  'remote_audio_bindings',
  'pending_mine_queue',
  'manga_download_jobs',
  'update_feed_entries',
  'video_file_specs',
  'web_mine_queue',
  'sync_baselines',
  'fushi_paired_peers',
  'manga_extension_stores',
  'manga_extensions',
  'manga_online_sources',
  'manga_source_preferences',
  'manga_trusted_signers',
  'video_download_jobs',
  'video_download_subscriptions',
  'video_download_job_files',
  'video_download_job_subtitles',
  'video_download_subscription_items',
  'library_organize_runs',
  'library_organize_changes',
  'ai_agent_sessions',
  'ai_agent_actions',
  'web_browser_session_tabs',
  'web_browser_closed_tabs',
  'web_browser_downloads',
  'music_disc_sources',
  'music_artists',
  'music_albums',
  'music_tracks',
  'music_track_credits',
  'video_theme_song_spans',
  'media_link_ai_verdicts',
  'video_content_fingerprints',
  'music_video_prints',
  'music_video_match_files',
  'music_video_match_checks',
  'music_playlist_file_imports',
  'game_voice_casts',
  'music_scrape_meta',
  'music_metadata_raw_snapshots',
  'music_locked_fields',
  'music_track_uid_aliases',
  'remote_dictionary_metadata',
  'music_server_downloads',
  'music_server_pending_actions',
  'music_server_track_states',
  'schema_migration_segments',
  'update_feed_checks',
  'lnreader_stores',
  'lnreader_plugins',
  'lnreader_plugin_storage',
];

/// Content tables stripped from the exported DB copy when the `statistics`
/// category is unticked (TODO-1193). None is FK-targeted by another content
/// table, so a wholesale DELETE is safe (nothing references `galgame_sessions`,
/// so deleting it trips nothing).
///
/// `activity_events` / `galgame_sessions` are session-granularity FACT
/// streams, not aggregates, but they are what the statistics pages render
/// from — the untick promise ("my stats don't travel") must cover them too.
/// The `galgames` library rows stay: games are content (the `games`
/// category), their sessions are statistics (mirrors
/// `clearAllGalgameStatistics`, which deletes only the session facts).
///
/// v92 added `study_segments` (the ONLY study-time fact table the statistics
/// pages read from since then) and its identity tombstones; both were missing
/// here, so an "exclude statistics" export still leaked every study segment.
/// 「音乐」类别的用户数据表（子表在前，删除顺序）。曲库目录表不在其中（设备本地）；
/// 远程曲目（v148）身份与设备无关、被歌单条目引用，随歌单走。
const List<String> musicUserTables = <String>[
  'music_playlist_entries',
  'music_playlists',
  'music_remote_tracks',
  'music_lyrics',
  'music_videos',
  'music_play_events',
  'music_resume_points',
];

const List<String> _statisticsTables = <String>[
  'reading_statistics',
  'reading_hourly_logs',
  'video_watch_statistics',
  'video_hourly_logs',
  'mining_statistics',
  'lookup_mining_counters',
  'mined_sentences',
  'activity_events',
  'galgame_sessions',
  'study_segments',
  'study_segment_tombstones',
  // v183（F5b）：学习时长覆盖窗口（取代 video_watch_coverage_ / music_lyric_coverage_
  // 偏好键族），统计页的时长来源。
  'media_play_coverage',
];

/// The five profile-layer tables in CHILD-first order, so a DELETE sweep of
/// the `profiles` category (TODO-1193) never trips an enforced FK to
/// `profiles`. The reverse of [_settingsLayerTables] (which is parent-first
/// for INSERT).
const List<String> _profilesLayerTablesChildFirst = <String>[
  'profile_settings',
  'media_type_profiles',
  'book_profiles',
  'language_profiles',
  'profiles',
];

/// SQL predicate selecting the `preferences` rows the `settings` backup
/// category governs (TODO-1193): the PURE app/reader settings only. It
/// EXCLUDES (preserves) the rows owned by other categories or that are
/// content, so an "exclude settings" export never collaterally drops them:
///   - `favorite_sentences`      -> favorites content, gated on `books`
///     (BUG-816, stripped/restored separately by the content-registry path)
///   - `local_audio_dbs`         -> local-audio registry (`localAudio`, BUG-816)
///   - `audio_source_configs`    -> audio-source config (`localAudio`, BUG-816)
///   - font catalog + legacy font prefs -> font registry (`fonts`, BUG-816)
///   - `*override_title://*`     -> 用户给书改的名字，是**内容**不是设置
///     (BUG-1488)。`ProfileKeys.isExcludedPref` 早就这么归类（改名不进 Profile
///     快照），这里却把它当 app 设置 strip 掉 —— 不勾 `settings` 导出，用户
///     所有书的改名一并消失（视频改名落在 `video_books.title` 列上，不受影响，
///     所以这条不对称只砸书）。
/// BUG-816: `sync_*` behaviour toggles ARE settings (see `sync_repository.dart`
/// — they are treated as user settings that travel), so they are NO LONGER
/// excepted here: unticking `settings` now strips them from the export and the
/// import restores them from bak. The device-local sync CONFIG / credentials
/// (`deviceLocalPrefKeys`) are handled out-of-band by `_stripCredentials`
/// (export) + `_applyPreservedConfig` (import, authoritative last word), so
/// letting this predicate also touch them on a settings-excluded restore is a
/// harmless no-op that `_applyPreservedConfig` overrides.
/// Used SYMMETRICALLY by the export strip and the import preserve-from-bak so
/// a `settings`-excluded backup and its restore never diverge.
final String settingsPrefPredicate = _buildSettingsPrefPredicate();

/// 住在 `preferences` 里、但属于**内容注册表**而不是设置的 key 的登记：收藏句、本地音频库
/// 清单、音频来源配置、字体目录（含旧字体键）。它们各有自己的资产通道（并且值里是本机
/// 文件路径），所以备份归 [PrefBackup.content]、不跨设备同步；仍随 Profile 快照走（现状）。
///
/// 这些键是它们**唯一**的登记处：值里带路径的同时在这里声明值形态（`pathShape`，见
/// `pref_path_shapes.dart`），v183 `d2/preferences` 与偏好读写边界按它换算。本地音频库
/// 清单 `local_audio_dbs` 的声明在引擎（[kLocalAudioDbsPrefKey]：无头服务端存同一个键，
/// 两个宿主的登记表引用同一份声明）。
///
/// 列表顺序就是备份 SQL 排除条件里的键序（`settingsPrefPredicate`），与迁移前的文本逐字一致。
final List<PrefKeyDef> backupContentPrefKeyDefs = <PrefKeyDef>[
  _contentPrefKey(_favoriteSentencesPrefKey, null),
  kLocalAudioDbsPrefKey,
  kAudioSourceConfigsPrefKey,
  _contentPrefKey(_fontCatalogPrefKey, kFontCatalogPathShape),
  for (final String legacy in _legacyFontPrefKeys)
    _contentPrefKey(legacy, kFontListPathShape),
];

PrefKeyDef _contentPrefKey(String key, PathValueShape? shape) =>
    PrefKey.untyped(
      key,
      policy: PrefPolicy.profileContent,
      kind: PrefKind.setting,
      pathShape: shape,
    );

/// 由登记表拼出「不归 `settings` 类别管」的 SQL 排除条件：备份归进度 / 内容
/// （[PrefTrait.outsideSettingsBackup]）的固定键与键族，一视同仁。
String _buildSettingsPrefPredicate() => prefSelectionSql(
  kFushiPrefRegistry.select(PrefTrait.outsideSettingsBackup),
  matching: false,
);

/// 把登记表的一条通道选择（[PrefKeySelection]）翻译成 `preferences.key` 上的 SQL 条件。
/// [matching] 为 true 给「属于这条通道」（各子句 `OR`），false 给「不属于」（各子句取反后
/// `AND`）。两种写法由同一份枚举生成，和 [PrefKeySelection.contains] 判的是同一个集合。
///
/// 固定键出 `IN (...)`，前缀族出 `LIKE '<前缀>%'`（沿用既有 SQL 形态：前缀里的 `_` 在
/// LIKE 里是单字符通配、ASCII 不分大小写，只会比逐键判定多匹配、不会少），子串族出
/// `instr(...)`；被另一个入选键族整个包住的键族不重复出子句。SQL 表达不了的形状——带后缀
/// 的族、既有前缀又有子串的族、前缀里带 `%`、带形状兜底或包含未登记键的选择——直接抛
/// [ContractError]（调用方传了登记表外形状的选择，是编程错误），绝不静默漏掉。
String prefSelectionSql(PrefKeySelection selection, {required bool matching}) {
  if (!selection.isEnumerable) {
    throw ContractError(
      'prefSelectionSql: ${selection.trait.name} cannot be enumerated '
      '(shape rules / unregistered keys)',
    );
  }
  String quote(String v) => v.replaceAll("'", "''");
  final List<String> prefixClauses = <String>[];
  final List<String> markerClauses = <String>[];
  for (final PrefKeyFamily<Object?> f in selection.families) {
    if (f.suffix.isNotEmpty || (f.prefix.isNotEmpty && f.marker.isNotEmpty)) {
      throw ContractError('prefSelectionSql: unsupported family ${f.pattern}');
    }
    if (selection.families.any(
      (PrefKeyFamily<Object?> o) => !identical(o, f) && o.encloses(f),
    )) {
      continue;
    }
    if (f.marker.isNotEmpty) {
      markerClauses.add(
        matching
            ? "instr(key, '${quote(f.marker)}') > 0"
            : "instr(key, '${quote(f.marker)}') = 0",
      );
      continue;
    }
    if (f.prefix.contains('%')) {
      throw ContractError('prefSelectionSql: "%" in prefix of ${f.pattern}');
    }
    prefixClauses.add(
      matching
          ? "key LIKE '${quote(f.prefix)}%'"
          : "key NOT LIKE '${quote(f.prefix)}%'",
    );
  }
  final List<String> clauses = <String>[
    ...prefixClauses,
    if (selection.keys.isNotEmpty)
      'key ${matching ? 'IN' : 'NOT IN'} '
          "(${selection.keys.map((String k) => "'${quote(k)}'").join(', ')})",
    ...markerClauses,
  ];
  if (clauses.isEmpty) return matching ? '0' : '1';
  return clauses.join(matching ? ' OR ' : ' AND ');
}

/// Strips the four DB-only data categories (TODO-1193) from the standalone
/// exported DB copy in [dbDirectory] when the user unticked them. Opened via
/// [FushiDatabase] (the copy is already at the current schema, so no
/// migration runs). Operates ONLY on the export copy — the live user DB is
/// never touched.
///
/// - [stripProgress]   : every table following the `progress` category
///   ([backupTablesFollowing]) plus the browser deletion tombstones.
/// - [stripStatistics] : [_statisticsTables].
/// - [stripSettings]   : the pure-settings `preferences` rows
///   ([settingsPrefPredicate]) — progress / favorites / content-registry /
///   sync prefs are deliberately preserved.
/// - [stripProfiles]   : the four profile-layer tables (child-first so an
///   enforced FK to `profiles` never blocks the sweep). 例外：[stripSrs] 为 false
///   时保留拥有 SRS 数据的 `profiles` 行（只剩名字与 uid——子表照删），SRS 行按
///   `profiles.uid` 归属，没有这几行恢复端就无从归位（见 [BackupCategory.srs]）。
/// - [stripSrs]        : `srs` 类别未勾（不保留 SRS 归属档案；副本里老形态的 SRS 表删掉）。
/// - [dropLegacySrs]   : 删掉副本里老形态的 SRS 表（[stripSrs]，或 SRS 另以 `srs.db` 快照随包）。
///   新形态副本里本来就没有这些表，是空操作。默认随 [stripSrs]。
/// - [keepSrsProfileUids]: [stripProfiles] 且不 [stripSrs] 时要留下的 SRS 归属档案 uid；null =
///   从副本里老形态的 SRS 表读（SRS 仍在主库里的老形态）。
///
/// A single VACUUM + checkpoint afterwards keeps the deleted rows out of the
/// freelist pages so they cannot be recovered from the shared backup.
Future<void> _stripExcludedDataCategories(
  String dbDirectory, {
  required bool stripProgress,
  required bool stripStatistics,
  required bool stripSettings,
  required bool stripProfiles,
  required bool stripSrs,
  bool? dropLegacySrs,
  Set<String>? keepSrsProfileUids,
}) async {
  final FushiDatabase db = FushiDatabase.open(
    dbDirectory,
    access: _backupAccess,
    hostContext: AppDatabaseHostContexts.live,
  );
  try {
    if (stripProgress) {
      // 跟「进度」走的表一律从规则表派生（与导出侧 [_stripTablesOfExcludedCategories]、
      // 计数 [_countProgressRows] 同一份）：阅读位置、书签、内置浏览器历史 / 书签、
      // v183 的有声书 / 视频 / 朗读进度表。
      for (final String table in backupTablesFollowing(
        BackupCategory.progress,
      )) {
        await db.customStatement('DELETE FROM $table');
      }
      // v128 内置浏览器历史 / 书签的删除墓碑（逻辑键，不随表 cascade）同样只在勾了
      // 进度时出境——否则「没导出浏览数据」的备份仍带着删过的网址。
      await db.customStatement(
        'DELETE FROM sync_deletion_tombstones WHERE media_type IN '
        "('webhistory', 'webbookmark')",
      );
    }
    if (stripStatistics) {
      for (final String table in _statisticsTables) {
        await db.customStatement('DELETE FROM $table');
      }
    }
    if (stripSettings) {
      await db.customStatement(
        'DELETE FROM preferences WHERE $settingsPrefPredicate',
      );
    }
    // 档案 uid 要在删老形态 SRS 表之前读（老形态下归属只记在那几张表里）。
    final Set<String> keepUids = stripProfiles && !stripSrs
        ? (keepSrsProfileUids ?? await srsProfileUids(db))
        : const <String>{};
    if (dropLegacySrs ?? stripSrs) await dropLegacySrsTables(db);
    if (stripProfiles) {
      for (final String table in _profilesLayerTablesChildFirst) {
        if (table == 'profiles' && !stripSrs) {
          // SRS 随包走：留下 SRS 数据的归属档案（只有身份行，设置已随子表剥离）。
          // uid 集合来自 srs.db（新形态）或副本里的老 SRS 表，在 Dart 里拼参数。
          final List<String> uids = keepUids.toList()..sort();
          await db.customStatement(
            uids.isEmpty
                ? 'DELETE FROM profiles'
                : 'DELETE FROM profiles WHERE uid IS NULL OR uid NOT IN '
                      '(${List<String>.filled(uids.length, '?').join(', ')})',
            uids,
          );
          continue;
        }
        await db.customStatement('DELETE FROM $table');
      }
    }
    await db.customStatement('VACUUM');
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    await db.close();
  }
}

/// Deletes from the exported DB copy in [dbDirectory] every epub book whose
/// `book_key` is NOT in [keep], plus all of that book's dependent rows via the
/// canonical [FushiDatabase.deleteEpubBook] cascade (reader position,
/// bookmarks, tag mappings, audiobook + cues, srt rows, shelf entry). [keep]
/// empty strips every book (the "book content" category was unticked);
/// a non-empty set keeps only the user-selected books (per-book export).
///
/// Root fix for the "ghost book" bug (TODO-1195 part C/A): the whole DB is
/// exported as one VACUUM-INTO blob, so without this every book's `epub_books`
/// row travelled even when its `hoshi_books/` files were left out — a
/// restore/merge then inserted book rows with no content = un-openable books.
/// Filtering the rows here makes the "book content" switch / per-book
/// selection consistent: a book that isn't packed never appears after import.
Future<void> _retainBooks(String dbDirectory, Set<String> keep) async {
  final FushiDatabase db = FushiDatabase.open(
    dbDirectory,
    access: _backupAccess,
    hostContext: AppDatabaseHostContexts.live,
  );
  try {
    // Default (tombstone: false): stripping a book from an export copy is
    // NOT a user deletion, so it must never write a resurrection tombstone
    // into the backup DB (TODO-1195 part B interaction).
    await db.deleteEpubBooks(<String>[
      for (final EpubBookRow b in await db.getAllEpubBooks())
        if (!keep.contains(b.bookKey)) b.bookKey,
    ]);
    await db.customStatement('VACUUM');
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    await db.close();
  }
}

/// Per-video analogue of [_retainBooks]: DELETEs every `video_books` row whose
/// `book_uid` is NOT in [keep] (plus its dependent rows — subtitle cues, tag
/// mappings, shelf entry — via the canonical [FushiDatabase.deleteVideoBook]
/// cascade). [keep] empty strips every video (the video category was
/// unticked); a non-empty set keeps only the user-selected videos (per-video
/// export). Same root fix as books: without stripping the row a restore/merge
/// would insert a video record whose file never travelled = an un-openable
/// "ghost video".
///
/// 第 3 批 H1：断点在 `video_progress`（删视频行不连带删进度——同 uid 重新导入要
/// 接上），所以被剪掉的视频的进度行在这里一并剪，否则包里留下没有视频的进度。
Future<void> _retainVideos(String dbDirectory, Set<String> keep) async {
  final FushiDatabase db = FushiDatabase.open(
    dbDirectory,
    access: _backupAccess,
    hostContext: AppDatabaseHostContexts.live,
  );
  try {
    final List<String> dropped = <String>[
      for (final VideoBookRow v in await db.allVideoBooks())
        if (!keep.contains(v.bookUid)) v.bookUid,
    ];
    await db.transaction(() async {
      await db.deleteVideoBooks(dropped, removeFromCollections: false);
      await db.deleteVideoProgressOf(dropped);
    });
    await db.customStatement('VACUUM');
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    await db.close();
  }
}

/// Audiobook analogue of [_retainVideos] (BUG-781): removes every audiobook whose
/// `bookKey` is NOT in [keep], through the single identity delete
/// [AudiobookRepository.deleteAudiobookIdentity] (I1) — the same cascade the
/// delete dialog, the sync tombstone consumer and the interconnect host use:
/// the `audiobooks` row, every `srt_books` row of that identity (the paired
/// `srtbook_epub_*` rows), the cues and the `srt` shelf entry. Deleting only the
/// `audiobooks` half left the paired row behind, and on restore it kept
/// shadowing the book card as an audiobook card whose audio never travelled
/// (BUG-5955 class). No tombstone (bare backup copy), no file deletion.
/// [keep] empty strips every audiobook (the audiobooks category was unticked). Same root fix as books/videos: an audiobook whose
/// audio never travelled must not survive as a "ghost audiobook" (a shelf entry
/// + alignment rows pointing at audio files that are not on this device). Does
/// NOT touch standalone `srt_books` rows — those are their own shelf items, not
/// counted in the audiobooks category (which is `getAllAudiobooks()` = the
/// epub-attached `Audiobooks` table).
Future<void> _retainAudiobooks(String dbDirectory, Set<String> keep) async {
  final FushiDatabase db = FushiDatabase.open(
    dbDirectory,
    access: _backupAccess,
    hostContext: AppDatabaseHostContexts.live,
  );
  try {
    final AudiobookRepository audiobooks = AudiobookRepository(db);
    await db.transaction(() async {
      for (final AudiobookRow a in await db.getAllAudiobooks()) {
        if (keep.contains(a.bookKey)) continue;
        await audiobooks.deleteAudiobookIdentity(audiobookIdForBook(a.bookKey));
      }
    });
    await db.customStatement('VACUUM');
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    await db.close();
  }
}

/// Games analogue of [_retainVideos]: DELETEs every `galgames` row whose `id`
/// is NOT in [keep] (its `galgame_sources` follow via FK cascade; its
/// `galgame_sessions` are deleted explicitly first — v113 made that FK logical
/// so a library removal keeps play time, but a stripped game must still take
/// its sessions with it, exactly as the old cascade did) plus the game-kind rows of the logical-FK tables that never cascade
/// (`tag_assignments`, `media_collection_items`, `study_segments`,
/// `study_segment_tombstones`, `activity_events`, keyed by
/// `media_kind`/`media_type` = 'game'). [keep]
/// empty strips every game (the games category was unticked). Shared by the
/// export strip and the overwrite-import strip so the two never diverge.
Future<void> _retainGames(String dbDirectory, Set<String> keep) async {
  final FushiDatabase db = FushiDatabase.open(
    dbDirectory,
    access: _backupAccess,
    hostContext: AppDatabaseHostContexts.live,
  );
  try {
    final String notKept = keep.isEmpty
        ? ''
        : ' WHERE id NOT IN '
              '(${List<String>.filled(keep.length, '?').join(', ')})';
    // v113：game_id 不再 FK cascade——先按「即将被删的游戏」删会话，与旧 cascade
    // 逐行等价（早已是孤儿的会话不在 galgames 里，不受影响）。
    await db.customStatement(
      'DELETE FROM galgame_sessions WHERE game_id IN '
      '(SELECT id FROM galgames$notKept)',
      keep.toList(),
    );
    await db.customStatement('DELETE FROM galgames$notKept', keep.toList());
    // Logical (non-FK) game references: orphaned once their host is gone.
    await db.customStatement(
      'DELETE FROM tag_assignments WHERE media_kind = ? AND entry_key '
      'NOT IN (SELECT id FROM galgames)',
      <Object>[TagHostKind.game.dbValue],
    );
    await db.customStatement(
      'DELETE FROM media_collection_items WHERE media_type = ? AND '
      'entry_key NOT IN (SELECT id FROM galgames)',
      <Object>[MediaKind.game.dbValue],
    );
    // 作品图谱里的游戏端点是本机 id：游戏不在了连接就是死行（BUG-5457）。
    await db.purgeDanglingMediaLinks();
    await _stripBackupActivity(db, games: true);
    await db.customStatement('VACUUM');
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    await db.close();
  }
}

/// 仅改导出副本。游戏按保留集合反选，音乐按本次导出事务里的受保护集合正选。
Future<void> _stripBackupActivity(
  FushiDatabase db, {
  required bool games,
}) async {
  final String kind = games ? kActivityMediaGame : kActivityMediaMusic;
  final String predicate = games
      ? 'media_key NOT IN (SELECT id FROM galgames)'
      : '(media_key IN (SELECT uid FROM protected_tracks) OR media_key IN (SELECT uid FROM protected_albums))';
  final String eventPredicate = games
      ? '(media_key IS NULL OR $predicate)'
      : predicate;
  await db.customStatement(
    'DELETE FROM study_segments WHERE media_kind = ? AND $predicate',
    <Object>[kind],
  );
  await db.customStatement(
    'DELETE FROM study_segment_tombstones WHERE media_kind = ? AND $predicate',
    <Object>[kind],
  );
  await db.customStatement(
    'DELETE FROM activity_events WHERE media_type = ? AND $eventPredicate',
    <Object>[kind],
  );
}

/// 一次导出里词典的**逐本**打包计划（BUG-2193）。
///
/// 存在的理由：以前判据是一个 bool（`_hasCompleteDictionaryResources`），语义是
/// 「**每一行** dictionary_metadata 都在磁盘上有文件才打包」。这条不变式本身是对的
/// （不能让恢复端造出查不了的幽灵词典），但把它实现成**全表 AND 门**意味着：
/// 库里只要有一条幽灵行（profile 切换误删过目录、导入中断、`.pending_delete` 残留
/// 都会造出来），**全部**词典就一本都不打包，还顺手把 DB 副本里的词典行整表清空，
/// 而导出照样报成功。用户勾了「词典」，拿到手的 zip 里只有 backup_meta.json 和
/// fushi.db。
///
/// 改法是把「全表 AND」换成「逐本分区」：有文件的照打，幽灵行只删它自己那一行。
/// 不变式依然成立——出包里的每一行都有对应文件——但代价从「全部」降到「那一条」。
class _DictionaryPackPlan {
  const _DictionaryPackPlan({required this.packable, required this.ghosts});

  const _DictionaryPackPlan.empty()
    : packable = const <String>[],
      ghosts = const <String>[];

  /// 磁盘上确有文件、这次会被打进 zip 的词典名。
  final List<String> packable;

  /// 元数据在、磁盘资源缺失的词典名。它们的 DB 行会从导出副本里删掉，
  /// **只删这些行**，其余词典不受牵连。
  final List<String> ghosts;
}

class BackupService {
  /// 按树打包的内容（词典、书、有声书、字体、游戏封面、复习媒体）都从 [dbDirectory] 与本宿主
  /// 登记的受管根派生（[backupTreeRoots] → [BackupArchiveTree.directoryIn]），调用方不传内容根。
  BackupService({
    required FushiDatabase db,
    required String dbDirectory,
    required String appVersion,
    Future<SrsStorage?> Function()? srsStorage,
  }) : this._(
         db: db,
         dbDirectory: dbDirectory,
         appVersion: appVersion,
         srsStorage: srsStorage,
         treeRoots: backupTreeRoots(dbDirectory),
       );

  BackupService._({
    required FushiDatabase db,
    required String dbDirectory,
    required String appVersion,
    required Future<SrsStorage?> Function()? srsStorage,
    required StorageRootTable treeRoots,
  }) : _db = db,
       _dbDirectory = dbDirectory,
       _treeRoots = treeRoots,
       _srsStorage = srsStorage,
       _dictionaryResourceDirectory = BackupArchiveTree.dictionaries
           .directoryIn(treeRoots),
       _booksRootDirectory = BackupArchiveTree.books.directoryIn(treeRoots),
       _audiobooksRootDirectory = BackupArchiveTree.audiobooks.directoryIn(
         treeRoots,
       ),
       _fontsRootDirectory = BackupArchiveTree.fonts.directoryIn(treeRoots),
       _gameCoversRootDirectory = BackupArchiveTree.gameCovers.directoryIn(
         treeRoots,
       ),
       _srsMediaDirectory = BackupArchiveTree.srsMedia.directoryIn(treeRoots)!,
       _appVersion = appVersion;

  final FushiDatabase _db;
  final String _dbDirectory;

  /// 这次导出的根表（[backupTreeRoots]，只拼一次）：按树打包、导出副本上删来源时的改判
  /// （[_stripOrphanUserDataTables]）与解析活库路径（[_liveMapper]）都从它取——support 根
  /// 只有这一个来源（[_dbDirectory]），不读进程根注册表登记的那份。
  final StorageRootTable _treeRoots;

  /// 解析活库里库内路径用的换算器：受管根是 [_treeRoots]，库定义的根（来源根、下载根）读活库
  /// （[_LiveRoots]，恢复侧同一个）。每次导出 / 计数开头拼一次。
  Future<StoredPathMapper> _liveMapper() async =>
      (await _LiveRoots.of(_db, _treeRoots)).mapper;

  /// 路径类偏好 [key] 的库内原始值 [stored] 按 [mapper] 换成本机形态（同
  /// [FushiDatabase.localPrefValue]，只是根取 [_liveMapper]）。解不开的值原样。
  String _localPrefValueIn(StoredPathMapper mapper, String key, String stored) {
    final PathValueShape? shape = pathPrefShapesOf(_db.prefRegistry)[key];
    if (shape == null) return stored;
    try {
      return rewritePrefPathValue(
        stored,
        shape,
        ResolvingPathElements(mapper.tryResolve),
      );
    } on FormatException {
      return stored;
    }
  }

  /// 本机 SRS 存储（`srs.db`）；null 或返回 null = 本机没有可读的 srs.db（复习从没用过 /
  /// 非主进程）。SRS 仍在主库老表里（还没搬迁）时由主库副本按老形态带走。
  final Future<SrsStorage?> Function()? _srsStorage;

  /// 词典资源根（`<documents>/dictionaryResources`）；宿主没有该根时 null（不打包）。
  final String? _dictionaryResourceDirectory;

  /// 书库根（`<documents>/fushi_books`）：书的全部内容（epub、解出的 html / 图 / 字体、
  /// 封面）随它打包；宿主没有该根时 null。
  final String? _booksRootDirectory;

  /// 有声书音频根（`<documents>/audiobooks`）。
  final String? _audiobooksRootDirectory;

  /// 自定义字体根（`<documents>/custom_fonts`）：导入的字体文件随字体配置一起走
  /// （BUG-183：否则配置指着从没过来的文件）。
  final String? _fontsRootDirectory;

  /// 游戏封面根（`<documents>/game_covers`）：封面文件随 `galgames` 行一起打包。
  final String? _gameCoversRootDirectory;

  /// 复习媒体根（`<support>/srs_media`；support 是 [_dbDirectory]，见 [backupTreeRoots]）。
  final String _srsMediaDirectory;

  final String _appVersion;

  String get _dbPath => AppStorageArea.mainDatabase.pathUnder(_dbDirectory);

  /// A streaming (URL) video book — its `video_path` is a network stream
  /// address ([isNetworkOnlyVideoPath]: http(s) and the live protocols such as
  /// rtsp / rtmp / udp used by IPTV channels) and it is self-contained (re-opens
  /// by URL, needs no packed file). A local `.strm` pointer is NOT streaming here:
  /// it is a real file on disk and is packed like any other local video. Mirrors
  /// the merge engine's SQL predicate so export counts and import filtering stay
  /// aligned (TODO-1261).
  /// Online video source episodes (`anime-source://`, re-fetched from the
  /// extension at play time) are streaming rows as well.
  static bool _isStreamingVideoPath(String videoPath) =>
      isNetworkOnlyVideoPath(videoPath);

  /// COUNT(*) of a table on the live DB (used to report honest export totals).
  Future<int> _countRows(String table) async {
    final row = await _db
        .customSelect('SELECT COUNT(*) AS c FROM $table')
        .getSingle();
    return row.read<int>('c');
  }

  /// Progress rows on the live DB — counted over **exactly** what the
  /// `progress` category strips (`_stripExcludedDataCategories`): every table
  /// [backupTablesFollowing] the category.
  ///
  /// 判据面必须等于裁剪面。少数一样东西，纯有声书用户就会被算成「没有进度数据」，
  /// 类别不出现在导入 UI 上 → 不进 chosen set → 覆盖导入按「用户没选 progress」
  /// 把包里的听书进度裁掉。静默丢数据。两面都从同一份规则表派生，结构上不会再漂。
  Future<int> _countProgressRows() async {
    int total = 0;
    for (final String table in backupTablesFollowing(BackupCategory.progress)) {
      total += await _countRows(table);
    }
    return total;
  }

  /// Statistics records on the live DB: the legacy day aggregates the old
  /// `statsCount` already summed PLUS the v92 `study_segments` fact table —
  /// since v92 new study time lands ONLY there, so a count that ignored it
  /// reported "0 statistics" for every post-v92 library.
  ///
  /// 数的是 `_statisticsTables` 整份清单——与 `_stripExcludedDataCategories` 裁掉的
  /// 完全同一组表。原来只数其中 4 张，于是「只有 mined_sentences /
  /// activity_events 的库」会被算成 0 → statistics 类别不出现在导入 UI 上 →
  /// 不进 chosen set → 覆盖导入把包里这些行裁掉。判据面与裁剪面必须是同一份清单。
  Future<int> _countStatisticsRows() async {
    int total = 0;
    for (final String table in _statisticsTables) {
      total += await _countRows(table);
    }
    return total;
  }

  /// Builds the export "what's inside" summary from the live DB + this device's
  /// content roots (TODO-1358). Counts are the natural unit per category; a root
  /// this service was built without counts as zero. Reads only counts, so it is
  /// cheap even on a large library.
  Future<BackupContentSummary> summarizeLiveContent() async {
    final int books = (await _db.getAllEpubBooks()).length;
    final int audiobooks = (await _db.getAllAudiobooks()).length;
    final int videos = (await _db.allVideoBooks()).length;
    // BUG-2193：**只数打得出来的那些**。旧实现数的是 dictionary_metadata 行数，
    // 与打包判据不同源，于是勾选框显示「词典 (12)」、导出后一本都没有，用户完全
    // 无从察觉。与下面字体那一条同一条纪律：预览计数 = 实际打包内容。
    final int dictionaries = (await _planDictionaryPack(
      _dictionaryResourceDirectory == null
          ? null
          : Directory(_dictionaryResourceDirectory),
    )).packable.length;
    // Count the fonts the USER manages (catalog entries whose file lives under
    // custom_fonts/), not every file in the tree: failed `_tmp_*` downloads and
    // replaced-but-unreferenced old files inflated the count (a user with 2
    // fonts saw 7). This is also exactly what the export packs, so the preview
    // count, the packed content and the import readback all agree.
    final int fonts = (await _referencedFontFiles()).length;
    final int localAudio = await _countLocalAudioDbs();
    final int games = await _countRows('galgames');
    final int progress = await _countProgressRows();
    final int statistics = await _countStatisticsRows();
    // 复习：用户笔记数 + 媒体文件数（预览计数 = 实际打包内容）。两者都为 0 时
    // 不进 present，导出界面不显示这一项（SRS 是默认关闭的模块）。本机的复习库还没升级成新代（打开抛
    // [SrsStoreOpenBlocked]）时数不了、也导不出：这一类记成「需先升级」，不让整个预览抛错——其余类别照常备份。
    int? srsNotes;
    try {
      srsNotes = await _countSrsNotes();
    } on SrsStoreOpenBlocked {
      srsNotes = null;
    }
    final int? srs = srsNotes == null
        ? null
        : srsNotes + (await _srsMediaFiles()).length;
    final int music = await _countMusicRows();
    final Map<BackupCategory, int> counts = <BackupCategory, int>{
      BackupCategory.dictionary: dictionaries,
      BackupCategory.books: books,
      BackupCategory.audiobooks: audiobooks,
      BackupCategory.fonts: fonts,
      BackupCategory.videos: videos,
      BackupCategory.localAudio: localAudio,
      BackupCategory.games: games,
      BackupCategory.progress: progress,
      BackupCategory.statistics: statistics,
      BackupCategory.srs: ?srs,
      BackupCategory.music: music,
    };
    return BackupContentSummary(
      counts: counts,
      present: <BackupCategory>{
        ...counts.entries
            .where((MapEntry<BackupCategory, int> e) => e.value > 0)
            .map((MapEntry<BackupCategory, int> e) => e.key),
        if (srs == null) BackupCategory.srs,
      },
      needsUpgrade: <BackupCategory>{if (srs == null) BackupCategory.srs},
    );
  }

  /// The custom-font files under [_fontsRootDirectory] the user actually
  /// manages: every `path` referenced by the canonical font catalog (or its
  /// legacy shadow lists) that resolves to an existing file under the fonts
  /// root. Orphan/temp leftovers in the tree (failed `_tmp_*` downloads,
  /// replaced-but-unreferenced old files) are excluded, so the export count and
  /// the packed content match the custom-fonts page instead of the raw file
  /// total (root fix for "2 fonts shown as 7"). System fonts, whose catalog
  /// entries point outside custom_fonts/, are excluded because no file travels.
  /// Returned paths are local (resolved from the stored form), deduped by their
  /// forward-slash-normalized value.
  Future<List<String>> _referencedFontFiles() async {
    final String? root = _fontsRootDirectory;
    if (root == null) return const <String>[];
    final Directory rootDir = Directory(root);
    if (!await rootDir.exists()) return const <String>[];
    final String rootNorm = rootDir.path.replaceAll(r'\', '/');
    final StoredPathMapper mapper = await _liveMapper();
    final Set<String> seen = <String>{};
    final List<String> result = <String>[];
    for (final String key in <String>[
      _fontCatalogPrefKey,
      ..._legacyFontPrefKeys,
    ]) {
      // 低层读口交库内形态（字体路径是逻辑路径文本）；按本机文件判断前换成本机形态。
      final String? stored = await _db.getPref(key);
      if (stored == null || stored.isEmpty) continue;
      final String json = _localPrefValueIn(mapper, key, stored);
      for (final String path in _fontPathsFromPrefJson(json)) {
        if (path.isEmpty) continue;
        if (!_isUnderRoot(path, rootNorm)) continue;
        if (!await File(path).exists()) continue;
        if (seen.add(path.replaceAll(r'\', '/'))) result.add(path);
      }
    }
    return result;
  }

  /// Extracts font-file `path` strings from a persisted font pref [json]: the
  /// canonical catalog `{version, fonts:[{id, name, path}]}` or a legacy list
  /// `[{name, path, enabled}]`. A malformed value yields nothing rather than
  /// throwing (a corrupt pref never aborts an export summary).
  static Iterable<String> _fontPathsFromPrefJson(String json) sync* {
    dynamic decoded;
    try {
      decoded = jsonDecode(json);
    } catch (_) {
      return;
    }
    final Iterable<dynamic>? entries =
        decoded is Map && decoded['fonts'] is List
        ? decoded['fonts'] as List<dynamic>
        : decoded is List
        ? decoded
        : null;
    if (entries == null) return;
    for (final dynamic e in entries) {
      if (e is Map && e['path'] is String) yield e['path'] as String;
    }
  }

  /// Packs ONLY the custom-font files the catalog references (see
  /// [_referencedFontFiles]) into [into] under the `custom_fonts/` prefix, keyed
  /// by each file's path relative to the fonts root (mirrors [_collectTreeFiles]
  /// so import restores identically). Orphan/temp leftovers are skipped so the
  /// backup carries only the fonts the user manages, and the archive font-file
  /// count matches the export preview.
  Future<void> _collectReferencedFontFiles(Map<String, String> into) async {
    final String? root = _fontsRootDirectory;
    if (root == null) return;
    for (final String abs in await _referencedFontFiles()) {
      final String rel = p.relative(abs, from: root).replaceAll(r'\', '/');
      into[p.posix.join(_fontsPrefix, rel)] = abs;
    }
  }

  /// SRS 用户笔记数（本机 srs.db；还没搬迁时读主库里的老表）。
  Future<int> _countSrsNotes() async {
    final SrsStorage? srs = await _srsStorage?.call();
    return srs != null ? srsUserNoteCountIn(srs.core) : srsUserNoteCount(_db);
  }

  /// 音乐用户数据行数（活库）：[musicUserTables] 合计。
  Future<int> _countMusicRows() async {
    int total = 0;
    for (final String table in musicUserTables) {
      total += await _countRows(table);
    }
    return total;
  }

  /// 主库里有 uid 的 profile（复习导出按它们找集合；按自增 id 排，确定性）。
  Future<List<SrsBackupProfile>> _srsBackupProfiles() async =>
      <SrsBackupProfile>[
        for (final QueryRow r
            in await _db
                .customSelect(
                  'SELECT name, uid FROM profiles '
                  "WHERE uid IS NOT NULL AND uid != '' ORDER BY id",
                )
                .get())
          SrsBackupProfile(
            uid: r.read<String>('uid'),
            name: r.read<String>('name'),
          ),
      ];

  /// 复习媒体根（`<support>/srs_media`，[BackupArchiveTree.srsMedia]）。支持目录即
  /// [_dbDirectory]（活库所在目录，[backupTreeRoots]），与 [SrsMediaStore.mediaRootFor]
  /// 同一个位置。
  Directory get _srsMediaRoot => Directory(_srsMediaDirectory);

  /// `srs_media/` 下要打包的文件（绝对路径），跳过写入中途的临时文件。
  Future<List<String>> _srsMediaFiles() async {
    final Directory root = _srsMediaRoot;
    if (!await root.exists()) return const <String>[];
    final List<String> out = <String>[];
    await for (final FileSystemEntity e in listTree(
      root.path,
      followLinks: true,
    )) {
      if (e is File && !_isSrsMediaTempFile(e.path)) out.add(e.path);
    }
    return out;
  }

  /// 把 [_srsMediaFiles] 按相对媒体根的路径收进 [into]（前缀 `srs_media/`，
  /// 与 [_collectTreeFiles] 同一键法，profile 子目录原样保留）。
  Future<void> _collectSrsMediaFiles(Map<String, String> into) async {
    final String root = _srsMediaRoot.path;
    for (final String abs in await _srsMediaFiles()) {
      final String rel = p.relative(abs, from: root).replaceAll(r'\', '/');
      into[p.posix.join(_srsMediaPrefix, rel)] = abs;
    }
  }

  Future<int> _countLocalAudioDbs() async {
    final Directory root = _localAudioLibraryDirectory(_dbDirectory);
    if (!await root.exists()) return 0;
    int n = 0;
    await for (final FileSystemEntity e in root.list()) {
      if (e is File && kLocalAudioCopyDbName.hasMatch(p.basename(e.path))) n++;
    }
    return n;
  }

  /// Create a backup ZIP file at [outputPath].
  ///
  /// [categories] selects which optional file trees are packed. A null set
  /// (default) packs every tree this service was constructed with - the legacy
  /// all-in export, so existing callers are unchanged. A non-null set packs
  /// ONLY the listed trees; an omitted tree is skipped (its root treated as if
  /// it carried no content), exactly the same as constructing the service
  /// without that root. The database (`fushi.db`) is always included
  /// regardless, since it holds every table's metadata. [BackupMeta] still
  /// records the source roots of the trees that were actually packed so import
  /// can rebase them; an omitted tree's root is left null in the meta.
  ///
  /// [bookKeys] optionally restricts the export to specific books (TODO-1195
  /// part A): null (default) exports every book (legacy); a non-null set exports
  /// ONLY those books — both their `epub_books` records (every unselected book's
  /// row is stripped from the DB copy) AND their `hoshi_books/` content. Other
  /// categories (dictionaries / statistics / settings / videos / local audio)
  /// are unaffected. When the [BackupCategory.books] category itself is excluded
  /// no book records or content travel at all, regardless of [bookKeys].
  ///
  /// [videoKeys] is the per-video analogue (by `video_books.book_uid`): null
  /// (default) exports every video (legacy); a non-null set exports ONLY those
  /// videos — both their `video_books` records (every unselected row is stripped
  /// from the DB copy so restore never resurrects a "ghost video" with no file)
  /// AND their `videos/` content. Ignored when the [BackupCategory.videos]
  /// category itself is excluded (then no video rows or files travel at all).
  ///
  /// [onProgress] 报打包阶段的确定进度（0..1，已写入字节 / 待打包总字节）。它只在
  /// 真正写 zip 时才开始走 —— 之前的 VACUUM INTO、按分类裁剪行、枚举待打包文件
  /// 都没有可分的量，调用方在收到第一次回调前应显示不确定动画。
  ///
  /// [compress]：条目用原生 zlib deflate（已是压缩格式的扩展名、压不小的、以及超过
  /// [kBackupDeflateMaxEntryBytes] 的条目仍 STORE）。定时还原点开它（库文件压缩比高）；手动导出
  /// 保持 STORE（导出后通常立刻被分享 / 另存，打包快比体积小更要紧）。
  ///
  /// [fullDatabase]：整库备份（定时还原点）。主库副本不按类别剥任何行（书 / 视频 / 有声书 /
  /// 游戏库行、进度、统计、设置、配置档案、音乐、复习都在；凭据与设备本地表照剥，覆盖恢复从
  /// 本机回灌），[categories] 只决定哪些**文件树**（[kBackupFileCategories]）随包。meta 记
  /// [BackupMeta.fullDatabase]，恢复侧据此不剥行。不能与 [bookKeys] / [videoKeys] 同用。缺省
  /// false = 手动导出的原有行为，一字不改。
  ///
  /// [includeSrsMedia]：复习类别在时要不要带 `srs_media/` 文件树（定时备份默认不带，笔记与复习
  /// 记录照带）。不带媒体的包覆盖恢复时本机媒体目录原样保留（恢复侧只在包里有 `srs_media/`
  /// 条目时才换那棵树）。
  ///
  /// [unavailableData]：整库备份里这会儿读不了的数据类别（复习库还在等升级时的
  /// [BackupCategory.srs]）。它们不进包、记进 meta 的 `excludedCategories`，覆盖恢复据此保留
  /// 本机那一份，不当成「备份里是空的」。
  Future<BackupMeta> createBackup(
    String outputPath, {
    Set<BackupCategory>? categories,
    Set<String>? bookKeys,
    Set<String>? videoKeys,
    void Function(double progress)? onProgress,
    void Function(List<String> names)? onDictionariesSkipped,
    bool compress = false,
    bool includeSrsMedia = true,
    bool fullDatabase = false,
    Set<BackupCategory> unavailableData = const <BackupCategory>{},
  }) async {
    if (fullDatabase && (bookKeys != null || videoKeys != null)) {
      throw ContractError('fullDatabase backups cannot select single items');
    }
    bool wants(BackupCategory c) =>
        !unavailableData.contains(c) &&
        (categories == null || categories.contains(c));
    // 整库备份：数据类别一律在（读不了的除外），[categories] 只挑文件树。
    bool keepsData(BackupCategory c) =>
        !unavailableData.contains(c) && (fullDatabase || wants(c));
    final tmpDir = await createScratchTemp('fushi_backup_');
    try {
      final cleanDbPath = p.join(tmpDir.path, _dbName);
      try {
        final safePath = cleanDbPath
            .replaceAll(r'\', '/')
            .replaceAll("'", "''");
        await _db.customStatement("VACUUM INTO '$safePath'");
      } catch (e, st) {
        // HBK-AUDIT-028: do NOT swallow the VACUUM INTO failure. The original
        // reason (disk full, locked, read-only temp, unsupported SQLite) is
        // the only diagnostic we have, so surface it before falling back.
        debugPrint(
          'BackupService: VACUUM INTO failed, '
          'falling back to checkpoint+copy: $e\n$st',
        );
        // Best-effort fallback: flush the WAL into the main DB file, then copy.
        // A raw copy of a still-open WAL database cannot be made fully torn-free
        // from Dart (that needs the SQLite C backup API or a closed DB); the
        // TRUNCATE checkpoint substantially reduces the window. We do an extra
        // PASSIVE checkpoint after the truncate to flush any frames committed
        // between the two awaits before reading bytes.
        await _db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
        await _db.customStatement('PRAGMA wal_checkpoint(PASSIVE)');
        await File(_dbPath).copy(cleanDbPath);
      }

      // 复习（G11-4，新代）：内核按集合导出操作流（`srs/<n>.bin`，FSRS4EXP）+ 清单
      // `srs/manifest.json`（srs_backup_bundle.dart）；不再写 `srs.db` 快照条目，也不带签名私钥。主库副本里不带
      // SRS（老形态的残表在下面剥掉）。本机复习库没开（SRS 仍在主库老表里）时没有流，老表照旧随主库副本走。
      final bool includeSrs = keepsData(BackupCategory.srs);
      final SrsStorage? srs = includeSrs ? await _srsStorage?.call() : null;
      final Map<String, String> srsEntries = <String, String>{};
      Set<String>? srsProfileUidSet;
      if (srs != null) {
        final Directory srsDir = Directory(p.join(tmpDir.path, 'srs'));
        await srsDir.create();
        final SrsBackupBundleManifest? manifest = await srsExportBackupStreams(
          core: srs.core,
          profiles: await _srsBackupProfiles(),
          outDir: srsDir.path,
          nowMs: DateTime.now().millisecondsSinceEpoch,
        );
        srsProfileUidSet = <String>{};
        if (manifest != null) {
          final String manifestPath = p.join(srsDir.path, 'manifest.json');
          await File(
            manifestPath,
          ).writeAsString(jsonEncode(manifest.toJson()), flush: true);
          srsEntries[kSrsBackupManifestEntry] = manifestPath;
          for (final SrsBackupUnit u in manifest.units) {
            srsEntries[srsBackupStreamEntry(u.n)] = p.join(
              srsDir.path,
              '${u.n}.bin',
            );
            srsProfileUidSet.addAll(<String>[
              for (final SrsBackupProfile pr in u.profiles) pr.uid,
            ]);
          }
        }
      }

      // Strip sync credentials from the copy before it leaves the device.
      // The backup ZIP is shared/saved anywhere the user picks, and the
      // preferences table holds OAuth refresh tokens and FTP/SFTP/WebDAV/SMB/
      // server passwords (base64 = encoding, not encryption). VACUUM after the
      // delete so the secrets are not recoverable from freelist pages.
      // (HBK-AUDIT-012)
      final Directory? dictionaryResourceRoot =
          _dictionaryResourceDirectory == null
          ? null
          : Directory(_dictionaryResourceDirectory);
      // Full-data backup includes dictionary resources whenever they exist on
      // disk — no longer gated on dictionary-sync being enabled (the user asked
      // for everything). Still strip dictionary DB rows when the resource files
      // are absent, so the restore never resurrects un-queryable ghost
      // dictionaries.
      // Honor the category selection: when the user unticked Dictionaries,
      // exclude them entirely (and strip their DB rows below) even if the
      // resource files are present on disk.
      // BUG-2193：判据从「全表 AND 门」换成「逐本分区」。以前一条幽灵行就让全部
      // 词典不打包（且静默），用户勾了词典却拿到一个只有 db 的 zip。
      final bool wantsDictionary = wants(BackupCategory.dictionary);
      final _DictionaryPackPlan dictionaryPlan = wantsDictionary
          ? await _planDictionaryPack(dictionaryResourceRoot)
          : const _DictionaryPackPlan.empty();
      final bool includeDictionary =
          wantsDictionary && dictionaryPlan.packable.isNotEmpty;
      // Whether the "book content" category is packed. When it is NOT, the
      // hoshi_books/ tree is skipped below AND the epub_books rows must be
      // stripped from the DB copy — otherwise a restore/merge would insert book
      // records whose content files never travelled = un-openable "ghost" books
      // (TODO-1195 part C). This keeps the switch consistent: a book that isn't
      // packed never appears after import.
      final bool includeBooks = wants(BackupCategory.books);
      await _stripCredentials(
        tmpDir.path,
        liveRoot: _dbDirectory,
        hostRoots: _treeRoots,
      );
      if (fullDatabase) {
        // 整库：词典行原样留着。没带词典文件时覆盖恢复从本机回灌词典行（BUG-454 路径），
        // 与原样不动的本机词典文件一致。
      } else if (!wantsDictionary) {
        // 用户没勾词典 → 整表清空（行为不变）。
        await _stripDictionaryState(tmpDir.path);
      } else if (dictionaryPlan.packable.isEmpty) {
        // 勾了，但一本都打不出来 → 与上同（避免恢复端造出全是幽灵的词典库）。
        await _stripDictionaryState(tmpDir.path);
      } else {
        // 勾了且有得打 → **只**删缺文件的那几行，其余词典照常出包。
        await _stripGhostDictionaryRows(tmpDir.path, dictionaryPlan.ghosts);
      }
      // 无论哪条分支，跳过的词典都必须让调用方知道——这正是本 bug 里
      // 「导出报成功、包里没词典」的那半个真相。
      if (wantsDictionary && dictionaryPlan.ghosts.isNotEmpty) {
        onDictionariesSkipped?.call(
          List<String>.unmodifiable(dictionaryPlan.ghosts),
        );
      }
      // Which books' records survive in the exported DB copy:
      //  - book content unticked      → keep NONE (strip every epub_books row).
      //  - a per-book selection given  → keep ONLY the selected book_keys.
      //  - otherwise                   → keep all (null = legacy full export).
      final Set<String>? retainBookKeys = fullDatabase
          ? null // 整库：每本书的行都留着，文件带不带另说
          : !includeBooks
          ? const <String>{}
          : bookKeys; // null = every book
      if (retainBookKeys != null) {
        await _retainBooks(tmpDir.path, retainBookKeys);
      }
      // Which video records survive in the exported DB copy — mirrors books:
      //  - video category unticked     → keep NONE (strip every video_books row).
      //  - a per-video selection given → keep ONLY the selected book_uids.
      //  - otherwise                   → keep all (null = legacy full export).
      // Stripping the row (not just skipping the file) is what stops a restore
      // from resurrecting a "ghost video" whose file never travelled.
      final bool includeVideos = wants(BackupCategory.videos);
      final Set<String>? retainVideoKeys = fullDatabase
          ? null
          : !includeVideos
          ? const <String>{}
          : videoKeys; // null = every video
      if (retainVideoKeys != null) {
        await _retainVideos(tmpDir.path, retainVideoKeys);
      }
      // Audiobooks mirror books/videos (BUG-781): unticking the category strips
      // every `audiobooks` row from the DB COPY so a restore never resurrects a
      // ghost audiobook whose audio never travelled. (No per-audiobook selection
      // yet, so it is all-or-nothing.)
      final bool includeAudiobooks = wants(BackupCategory.audiobooks);
      if (!includeAudiobooks && !fullDatabase) {
        await _retainAudiobooks(tmpDir.path, const <String>{});
      }
      // Games mirror videos/audiobooks: unticking strips every `galgames` row
      // (+ FK cascade + the logical game-kind rows) from the DB COPY, so the
      // game library never travels uninvited (before this category existed it
      // ALWAYS rode the whole-DB blob).
      final bool includeGames = wants(BackupCategory.games);
      if (!includeGames && !fullDatabase) {
        await _retainGames(tmpDir.path, const <String>{});
      }

      // TODO-1193: the four data categories (progress / statistics / settings /
      // profiles) live only in the DB blob, so when the user unticks any of
      // them the matching rows are DELETEd from the standalone DB COPY (never
      // the live user DB). Excluding settings/profiles is made safe on import
      // by _reapplyExcludedSettingsLayers preserving the LOCAL layer from bak.
      final bool includeProgress = keepsData(BackupCategory.progress);
      final bool includeStatistics = keepsData(BackupCategory.statistics);
      final bool includeSettings = keepsData(BackupCategory.settings);
      final bool includeProfiles = keepsData(BackupCategory.profiles);
      // 复习：操作流 + srs_media/ 文件树，一起随勾选走。主库副本里老形态的 SRS 表只在
      // 「勾了复习、本机复习库没开」时保留（那时它们就是 SRS 数据本身）。
      final bool stripLegacySrs = !includeSrs || srs != null;
      if (!includeProgress ||
          !includeStatistics ||
          !includeSettings ||
          !includeProfiles ||
          stripLegacySrs) {
        await _stripExcludedDataCategories(
          tmpDir.path,
          stripProgress: !includeProgress,
          stripStatistics: !includeStatistics,
          stripSettings: !includeSettings,
          stripProfiles: !includeProfiles,
          // 勾了复习：按 srs.db（或副本里老表）的 uid 保留 SRS 归属档案；有快照时副本里的
          // 老形态残表一并删掉。
          stripSrs: !includeSrs,
          dropLegacySrs: stripLegacySrs,
          keepSrsProfileUids: srsProfileUidSet,
        );
      }

      // BUG-828: strip the "orphan" user-data tables that NO backup category
      // governed — before this they leaked unconditionally into every backup
      // (a "dictionary + local-audio only" export still carried the user's
      // collections, shelf, tags, search history and deletion tombstones).
      // Gated on the CATEGORY choice, not on row-resolution: a full export keeps
      // every collection/tag/tombstone (so the cross-device merge-union in
      // [BackupMergeEngine] still propagates memberships whose book lives on
      // another device), while a content-excluding export drops the rows that
      // belong to the unticked content.
      // 整库备份到此为止：下面三段都是「离开本机的包」才要的按类别 / 隐私裁剪（搜索与查词
      // 历史、没勾类别的表、内容登记偏好）。整库点是本机还原点，库原样留着；没带文件的
      // 类别，其内容登记偏好由覆盖恢复从本机回灌，与原样不动的本机文件一致。
      if (!fullDatabase) {
        await _stripOrphanUserDataTables(
          tmpDir.path,
          hostRoots: _treeRoots,
          includeBooks: includeBooks,
          includeVideos: includeVideos,
          includeStatistics: includeStatistics,
        );

        // 统一兜底：schema 里每张表都在 [backupTableRules] 登记了归属，归属类别全没
        // 勾的表整表清空。以前没被任何剥离逻辑点名的表（剪贴板历史、最近打开流、
        // 视频刮削缓存与本地路径……）无论勾什么都随包出境。
        await _stripTablesOfExcludedCategories(tmpDir.path, <BackupCategory>{
          for (final BackupCategory c in BackupCategory.values)
            if (wants(c)) c,
        });

        // BUG-816: content-registry preference rows follow their OWNING content
        // category, not `settings` — the font registry when `fonts` is unticked,
        // and the local-audio registry (incl. the localAudio entries of
        // `audio_source_configs`) when `localAudio` is. Favorites (v166 a table
        // following `books`) went with the table-rule strip above.
        await _stripExcludedContentRegistry(
          tmpDir.path,
          stripFonts: !wants(BackupCategory.fonts),
          stripLocalAudio: !wants(BackupCategory.localAudio),
        );
      }

      final books = await _db.getAllEpubBooks();
      // The count reported to the import confirm dialog must reflect what is
      // actually exported, not the live library — a book whose record was
      // stripped above must not be counted (TODO-1195 part C/A).
      final int exportedBookCount = retainBookKeys == null
          ? books.length
          : books
                .where((EpubBookRow b) => retainBookKeys.contains(b.bookKey))
                .length;

      // Build the flat "zip-path → disk-path" map, then stream every file into
      // the ZIP off the UI isolate. The old path read each file fully into a
      // single in-memory Archive and ran a synchronous ZipEncoder().encode() on
      // the UI isolate — that froze the app (ANR) on any non-trivial library.
      final Map<String, String> files = <String, String>{
        _dbName: cleanDbPath,
        ...srsEntries,
      };
      // 文件类别与复习媒体：与 [estimateFileCategoryBytes] 同一个收集器，估算不会与真打包走岔。
      // 随包散文件（[BackupMeta.externalFiles]）：库内路径文本 → 包内路径。
      final Map<String, String> externalFiles = <String, String>{};
      final StoredPathMapper liveMapper = await _liveMapper();
      await _collectFileCategories(
        files,
        externalFiles,
        liveMapper,
        wants: wants,
        srsMedia: includeSrs && includeSrsMedia,
        dictionaryPlan: includeDictionary
            ? dictionaryPlan
            : const _DictionaryPackPlan.empty(),
        books: books,
        bookKeys: bookKeys,
        videoKeys: videoKeys,
      );

      // TODO-1261: the confirm dialog's "N books" must count EVERY shelf item
      // that will travel usably, not just EPUBs. A video book travels usably iff
      // it is selected (video category on + not filtered out by [videoKeys]) AND
      // either its file was packed (in [externalFiles]) or it is a streaming book
      // (network stream URL — http(s) / rtsp …, self-contained) — the SAME
      // reachability the merge/preview enforce, so a video-only backup no
      // longer reports "0 books" while 19 videos land, and an
      // unticked/deselected video is not counted.
      bool videoTravels(VideoBookRow v) {
        if (!includeVideos) return false;
        if (videoKeys != null && !videoKeys.contains(v.bookUid)) return false;
        final StoredPath? path = v.videoPath;
        return _isStreamingVideoPath(_localPathOrEmptyIn(liveMapper, path)) ||
            (path != null && externalFiles.containsKey(path.encode()));
      }

      final List<VideoBookRow> allVideos = await _db.allVideoBooks();
      final int usableVideoCount = allVideos.where(videoTravels).length;
      // Rows that actually REMAIN in the exported DB blob after [_retainVideos]:
      // 0 when video was unticked (all stripped), all rows when video is on with
      // no per-video filter, else the selected subset. Recorded in meta so the
      // import dialog can offer the video toggle even when NO video files were
      // packed (streaming videos), independent of [usableVideoCount] which counts
      // only videos whose media travels (BUG-779).
      final int blobVideoBookCount = retainVideoKeys == null
          ? allVideos.length
          : allVideos
                .where((VideoBookRow v) => retainVideoKeys.contains(v.bookUid))
                .length;
      // Audiobook rows remaining in the exported DB blob after [_retainAudiobooks]
      // (0 when unticked → all stripped). Recorded so import can offer the
      // audiobooks toggle even with no packed audiobook files (BUG-781).
      final int blobAudiobookCount = includeAudiobooks || fullDatabase
          ? (await _db.getAllAudiobooks()).length
          : 0;

      // "Statistics records" spans reading + video + mining buckets + the v92
      // study-segment facts, not reading alone, so a video-watcher's (or any
      // post-v92) backup no longer reports "0 statistics".
      final int totalStatsCount = includeStatistics
          ? await _countStatisticsRows()
          : 0;
      // Rows remaining in the exported DB blob for the DB-only categories, so
      // the import dialog can offer their toggles without peeking the blob.
      final int blobGameCount = keepsData(BackupCategory.games)
          ? await _countRows('galgames')
          : 0;
      final int blobProgressCount = includeProgress
          ? await _countProgressRows()
          : 0;
      final int blobSrsNoteCount = includeSrs ? await _countSrsNotes() : 0;
      // 音乐用户表的导出裁剪走 backupTableRules 的统一兜底（follows music）。
      final int blobMusicCount = keepsData(BackupCategory.music)
          ? await _countMusicRows()
          : 0;

      // 格式 2：库里是逻辑路径，换设备不改写，清单不记内容根；只记随包散文件的落点（[externalFiles]）。
      final meta = BackupMeta(
        appVersion: _appVersion,
        schemaVersion: _db.schemaVersion,
        createdAt: DateTime.now(),
        bookCount: exportedBookCount + usableVideoCount,
        // Honest to what actually travels: a statistics-excluded backup reports
        // zero even though the live library has stats (mirrors bookCount).
        statsCount: totalStatsCount,
        externalFiles: externalFiles,
        videoBookCount: blobVideoBookCount,
        audiobookCount: blobAudiobookCount,
        gameCount: blobGameCount,
        progressCount: blobProgressCount,
        srsNoteCount: blobSrsNoteCount,
        musicCount: blobMusicCount,
        // Record every unticked category by enum name so import knows a layer is
        // empty BY CHOICE (vs a genuinely empty DB). Only settings/profiles are
        // acted on at import; the rest is diagnostic / future-proofing.
        // 整库备份只列没带文件的文件类别与读不了的数据类别（其余数据类别都在）。
        excludedCategories: <String>{
          for (final BackupCategory c in BackupCategory.values)
            if (!wants(c) &&
                (!fullDatabase ||
                    kBackupFileCategories.contains(c) ||
                    unavailableData.contains(c)))
              c.name,
        },
        fullDatabase: fullDatabase,
      );

      final String metaJson = const JsonEncoder.withIndent(
        '  ',
      ).convert(meta.toJson());
      // 分母：files 已经是一张平铺的 archivePath→磁盘路径表，逐项求大小即可。
      final int totalBytes = _totalSourceBytes(files);
      int writtenBytes = 0;
      await _writeBackupZipInIsolate(
        outputPath: outputPath,
        metaName: _metaName,
        metaJson: metaJson,
        archivePathToSource: files,
        deflate: compress,
        onBytes: onProgress == null
            ? null
            : (int deltaBytes) {
                writtenBytes += deltaBytes;
                final double fraction = writtenBytes / totalBytes;
                onProgress(fraction > 1.0 ? 1.0 : fraction);
              },
      );

      return meta;
    } finally {
      await _deleteDirectoryIfPresent(tmpDir);
    }
  }

  static Future<void> _deleteDirectoryIfPresent(Directory directory) async {
    await deleteDirectoryWithRetry(
      exists: directory.exists,
      delete: () => directory.delete(recursive: true),
      sleep: (int ms) => Future<void>.delayed(Duration(milliseconds: ms)),
      isWindows: Platform.isWindows,
    );
  }

  /// 「这条 `preferences` key 不得离开本设备」的备份侧唯一判据：
  /// [PrefRedactionPolicy]（凭据 + 同步/设备本地配置）**加上**「功能模块」的 11
  /// 个 `module_*_enabled` 开关。
  ///
  /// 模块开关放这里、而**不是**放进 [settingsPrefPredicate] 的保留名单：那份名单
  /// 的语义是「不归 `settings` 类别管」＝**不勾 settings 也照样跟着备份走**
  /// （书名 override 正是这么处理的），加进去只会让开关更难拦。模块开关要的是
  /// 反过来的性质——**任何类别组合下都不出境、导入时从本机保留**，那正是本谓词
  /// 的语义。
  ///
  /// 不这么做的实际后果：勾了 `settings` 的备份把 `module_books_enabled=false`
  /// 带到新设备，恢复完首屏只剩首页 + 设置，用户第一反应是「我的书没恢复」。而
  /// pref 缺省全 true，**不带过去**才是安全方向。
  ///
  /// 对称性红线（见 [PrefRedactionPolicy] 文档）照旧：导出剔除什么，
  /// [_readDeviceLocalPrefs] 就用**同一个**谓词从本机捞出来、由
  /// `_applyPreservedConfig` 在导入后写回，两侧绝不各写一份清单。
  static bool _isDeviceLocalPrefKey(String key) =>
      kFushiPrefRegistry.has(key, PrefTrait.notBackedUp);

  /// 把一份**原始主库副本**（还原点里升级前 / 回滚前 / 覆盖前的 `fushi.db` 拷贝）剥成可以离开本机的
  /// 样子，写到 [destPath]：先复制到临时目录里的同名文件，再跑与备份导出同一个 [_stripCredentials]
  /// （同步令牌 / 密码、设备本地偏好、配对与同步基线表、老形态 SRS 本机表），原文件一个字节不动。
  /// 还原点页「导出」只走这一条：原始库不经它就不许拷到设备外。
  ///
  /// 剥不成（库损坏、版本比本程序新、打不开）就抛出，[destPath] 不会留下半成品：宁可不给导出，
  /// 也不把没剥的库交出去。
  static Future<void> writeSanitizedDatabaseCopy({
    required String sourcePath,
    required String destPath,
  }) async {
    final Directory scratch = await createScratchTemp('fushi_export_db_');
    try {
      await File(sourcePath).copy(p.join(scratch.path, _dbName));
      await _stripCredentials(scratch.path);
      await File(p.join(scratch.path, _dbName)).copy(destPath);
    } catch (_) {
      try {
        final File partial = File(destPath);
        if (partial.existsSync()) await partial.delete();
      } on FileSystemException {
        // 半成品删不掉也要把原错误抛出去。
      }
      rethrow;
    } finally {
      try {
        await scratch.delete(recursive: true);
      } on FileSystemException {
        // 临时目录删不掉只占空间。
      }
    }
  }

  /// Strips device-local config and credentials from the standalone DB copy in
  /// [dbDirectory] before it leaves the device. Opened via [FushiDatabase]
  /// (the copy is already at the current schema, so no migration runs).
  ///
  /// What counts as "must not leave this device" is [_isDeviceLocalPrefKey] =
  /// [PrefRedactionPolicy]（凭据/设备本地）+ 「功能模块」开关 —
  /// the single predicate shared by all three outbound channels (backup zip,
  /// Profile snapshot, Profile share JSON) and by the import-side preserve
  /// ([_readDeviceLocalPrefs]). It subsumes the old two layers here (the
  /// `deviceLocalPrefKeys` whitelist + a `sync_%` secret-shaped LIKE sweep);
  /// the sweep was strictly narrower — being anchored on the `sync_` prefix it
  /// missed every credential belonging to another subsystem
  /// (`media_source_secret_*`, `qb_connection_config`, the `*_api_key` family).
  ///
  /// **Two tables, both required.** Stripping `preferences` alone was the leak:
  /// `ProfileRepository.snapshotCurrentSettings` copies *every* Drift pref into
  /// `profile_settings` as `category='pref'` rows, and `profiles` is ticked by
  /// default on export (`defaultBackupExportCategories()`). So on any device
  /// that ever switched profiles, the credentials deleted from `preferences`
  /// were still sitting in the exported `fushi.db` under `profile_settings`.
  /// The snapshot writer/reader now applies the same policy
  /// ([ProfileKeys.isExcludedPref]) so no NEW credential rows are produced, but
  /// pre-existing snapshots on an upgrading device still carry them — this
  /// strip is what keeps those out of the exported copy, with no migration.
  ///
  /// VACUUM + checkpoint so values are not recoverable from freelist/WAL pages.
  static Future<void> _stripCredentials(
    String dbDirectory, {
    String? liveRoot,
    StorageRootTable? hostRoots,
  }) async {
    final db = FushiDatabase.open(
      dbDirectory,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      final Map<String, String> allPrefs = await db.getAllPrefs();
      final List<String> redactedPrefKeys = allPrefs.keys
          .where(_isDeviceLocalPrefKey)
          .toList(growable: false);
      if (redactedPrefKeys.isNotEmpty) {
        await (db.delete(
          db.preferences,
        )..where((t) => t.key.isIn(redactedPrefKeys))).go();
      }
      await _stripCredentialRowsFromProfileSnapshots(db);
      await stripLockedMusicForBackup(
        db,
        hostRoots: hostRoots,
        lockedPlugins: liveRoot == null
            ? null
            : MusicPluginLock.lockedIdsIn(
                Directory(AppStorageArea.musicPlugins.pathUnder(liveRoot)),
              ),
      );
      // BUG-816: device-local tables (LAN pairing token + sync baselines) live
      // outside `preferences`, so the key sweeps above never touched them and a
      // shared backup leaked the plaintext pairing `token`. Wipe them from the
      // export copy unconditionally — they are meaningless (or harmful) on any
      // other device and are restored from bak on an overwrite import.
      for (final String table in _deviceLocalTables) {
        await db.customStatement('DELETE FROM $table');
      }
      // 老形态（SRS 表还在主库里）的 SRS 本机状态 / 缓存：同样不离开本机。新形态由 Rust
      // 快照时清空（[_snapshotSrs]）。
      await clearLegacySrsDeviceLocalTables(db);
      await db.customStatement('VACUUM');
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await db.close();
    }
  }

  /// Deletes the credential-bearing `category='pref'` rows from every Profile
  /// snapshot in the export copy (see [_stripCredentials] for why this table is
  /// a second, independent outbound channel).
  ///
  /// Gated on `category='pref'` on purpose: the `anki` category holds deck /
  /// note-type / field-mapping values and `dictionary_meta` is keyed by
  /// dictionary NAME, so an unfiltered sweep could drop a dictionary that merely
  /// happens to be named e.g. "secret". Only the `pref` rows mirror
  /// `preferences` and are therefore the ones the policy is written for.
  ///
  /// The keys are resolved in Dart (one predicate, no SQL LIKE dialect of it)
  /// and deleted in a single parameterised statement.
  static Future<void> _stripCredentialRowsFromProfileSnapshots(
    FushiDatabase db,
  ) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT DISTINCT key FROM profile_settings WHERE category = ?',
          variables: <Variable<Object>>[Variable<String>(profilePrefCategory)],
        )
        .get();
    final List<String> redacted = rows
        .map((QueryRow row) => row.read<String>('key'))
        .where(_isDeviceLocalPrefKey)
        .toList(growable: false);
    if (redacted.isEmpty) return;
    final String placeholders = List<String>.filled(
      redacted.length,
      '?',
    ).join(', ');
    await db.customStatement(
      'DELETE FROM profile_settings '
      'WHERE category = ? AND key IN ($placeholders)',
      <Object>[profilePrefCategory, ...redacted],
    );
  }

  /// `ProfileKeys.categoryPref`. Duplicated as a literal rather than imported so
  /// `backup_service` (which `profile_repository` already imports) does not gain
  /// a back-edge into the profile layer; a test pins the two to stay equal.
  @visibleForTesting
  static const String profilePrefCategory = 'pref';

  /// Removes dictionary rows from the exported DB copy when dictionary sync is
  /// disabled. Keeping DB metadata without matching `dictionaryResources/`
  /// files would restore ghost dictionaries that cannot be queried.
  static Future<void> _stripDictionaryState(String dbDirectory) async {
    final db = FushiDatabase.open(
      dbDirectory,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      await db.clearDictionaryHistory();
      await db.clearAllDictionaryMeta();
      await db.customStatement('VACUUM');
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await db.close();
    }
  }

  /// Strips the "orphan" user-data tables that no [BackupCategory] governs from
  /// the standalone DB copy (BUG-828). Before this they leaked unconditionally
  /// into every backup, so a "dictionary + local-audio only" export still
  /// carried the user's collections, shelf, tags, search history and deletion
  /// tombstones.
  ///
  /// The strip is gated on the user's CATEGORY choice, NOT on row-resolution —
  /// this is the crux. A membership can legitimately point at a book that lives
  /// on ANOTHER device: [BackupMergeEngine] reads `media_collections` /
  /// `media_collection_items` / `book_tags` FROM THE BACKUP to propagate the
  /// multi-device union, so a full export must keep them even when the pointed-at
  /// book has no local row. Row-resolution stripping would gut exactly that
  /// feature. Gating on the ticked categories instead means:
  ///   - full export (books + videos ticked) → nothing content-following is
  ///     stripped, the union still travels;
  ///   - content-excluding export → only the rows belonging to the UNTICKED
  ///     content are dropped.
  ///
  /// Groups:
  /// 1. ALWAYS wiped — `search_history_items` and `dictionary_history`: private
  ///    usage traces (search terms / recent lookups + rendered result JSON) with
  ///    no content to follow, never wanted on another device (BUG-832).
  /// 2. CATEGORY-GATED, `media_kind`/`media_type`-keyed rows — collection memberships, shelf
  ///    entries and the per-item deletion markers (`book_tag_membership_tombstones`,
  ///    `sync_deletion_tombstones`) are logical (non-DB-FK) references, so
  ///    stripping a book does NOT cascade to them. When a content category is
  ///    unticked we drop its `media_type` rows explicitly, plus its
  ///    `media_sources` library-root rows (`media_kind` 'book'/'video'; local
  ///    paths that leak the device's folder layout). `srt` has no category,
  ///    but since `srt_books` is never category-stripped a content-excluding
  ///    export drops only srt member/shelf rows that DON'T resolve to an
  ///    `srt_books` row (dangling); a full export keeps every srt row for the
  ///    merge-union. A collection is dropped ONLY when the strip left it with no
  ///    members (tracked via
  ///    [hadMembers]) — a legitimately member-less, tag-only collection is
  ///    preserved (its `collection_tag_mappings` cascade with it if it IS
  ///    dropped). `book_tags` is drained of pool rows no longer referenced by any
  ///    surviving mapping, INCLUDING `collection_tag_mappings` (a tag may label a
  ///    collection without labelling a book); the per-content mapping tables were
  ///    FK-cascade-cleared by [_retainBooks] / [_retainVideos].
  /// 3. CATEGORY-GATED whole-table deletion tombstones — `book_tombstones`
  ///    (books), `statistics_tombstones` (statistics), `collection_member_tombstones`
  ///    (once no book/video content travels). Merge reads the IMPORTING device's
  ///    OWN tombstones (not the backup's), so this never weakens resurrection
  ///    suppression.
  ///
  /// Runs AFTER [_retainBooks] / [_retainVideos] so tag-mapping cascades and the
  /// pool drain observe the final content set. Every DELETE is FK-safe (verified
  /// with `foreign_key_check` against a real v44 export copy).
  static Future<void> _stripOrphanUserDataTables(
    String dbDirectory, {
    required StorageRootTable hostRoots,
    required bool includeBooks,
    required bool includeVideos,
    required bool includeStatistics,
  }) async {
    final FushiDatabase db = FushiDatabase.open(
      dbDirectory,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      // (1) Always-wipe: search history and recent dictionary lookups are
      // private usage traces (BUG-832) — no content to follow, never wanted on
      // another device (dictionary_history also stores each lookup's rendered
      // result JSON, so it is both private and bulky).
      await db.customStatement('DELETE FROM search_history_items');
      await db.customStatement('DELETE FROM dictionary_history');
      // v151: this device's log of sends to tracking sites, same kind of trace.
      await db.customStatement('DELETE FROM media_tracking_activity');

      // Snapshot which collections had members BEFORE the gated member strip so
      // we can drop only the ones the strip emptied (never an always-empty,
      // tag-only collection).
      final hadMembersRows = await db
          .customSelect(
            'SELECT DISTINCT collection_id AS id FROM media_collection_items',
          )
          .get();
      final List<int> hadMembers = hadMembersRows
          .map((r) => r.read<int>('id'))
          .toList();

      // (2) Category-gated content rows. Each unticked content category drops
      // its own `media_type`-keyed rows across the shared tables (collection
      // memberships, shelf entries, and the per-item deletion markers). srt has
      // no category (always exported), so its rows always stay.
      Future<void> stripForMediaType(MediaKind mediaType) async {
        for (final String table in const <String>[
          'media_collection_items',
          'shelf_entries',
          'book_tag_membership_tombstones',
          'sync_deletion_tombstones',
        ]) {
          await db.customStatement('DELETE FROM $table WHERE media_type = ?', [
            mediaType.dbValue,
          ]);
        }
      }

      if (!includeBooks) await stripForMediaType(MediaKind.epub);
      if (!includeVideos) await stripForMediaType(MediaKind.video);
      // media_sources holds local library ROOT PATHS (e.g. D:/books, D:/videos)
      // — a privacy leak in a content-excluding backup and useless without the
      // content it indexes (BUG-832). Drop every source kind whose items follow
      // an unticked category (book / manga / audiobook roots with books, video
      // roots with videos; see [_sourceItemsFollowing]). `epub_books`/`video_books.source_id
      // → media_sources` is `onDelete: setNull` and those content rows are
      // already stripped when the category is excluded, so this is FK-safe.
      //
      // 删来源走运行期同一个写入口 [FushiDatabase.deleteMediaSource]（来源表的根只经写入口
      // 改，`fushi_source_root_via_registry`），传这次操作的根表：删之前先把库里
      // `fushi-src://<这条来源>/…` 改判到剩下的根（[rehomeStoredPathsOfSource]：别的来源、
      // 受管根或 `fushi-ext:`），同一事务。不跟这两个类目走、照样留在包里的行（跟设置走的
      // `video_playback_settings.secondary_subtitle`、跟音乐走的 `music_videos.ref`、恒随包的
      // `srt_books`……）里不会剩下指向已删来源的值——导入侧按契约把这种值当错误
      // （[_sourcePathTranslator]）。
      // 哪些种类的来源跟着被裁掉：按种类登记的条目落点（[SourceLibraryKind.itemStore]）
      // 判条目随哪个类别走（[_sourceItemsFollowing]），不再手列书 / 视频——有声书来源、
      // 漫画来源的正文同在 `epub_books`，书类不勾时它们的根一样是泄露。
      final List<SourceLibraryKind> droppedKinds = <SourceLibraryKind>[
        for (final SourceLibraryKind kind in SourceLibraryKind.values)
          if (switch (_sourceItemsFollowing(kind.itemStore)) {
            _SourceItemsCategory.books => !includeBooks,
            _SourceItemsCategory.videos => !includeVideos,
            _SourceItemsCategory.deviceLocal => false,
          })
            kind,
      ];
      if (droppedKinds.isNotEmpty) {
        await db.transaction(() async {
          if (!includeVideos) {
            // 视频来源自动登记的音乐来源（v145 auto_owner_source_id）：音乐库本身不随视频
            // 类别裁剪，这些来源照常导出，但 owner 不在包里——显式清空归属（不依赖导出库
            // 是否开着外键 setNull），恢复后它们是普通的手动音乐来源；挂在被裁视频来源上
            // 的「不再登记」清单一并去掉（没有 owner，清单无意义）。
            await db.customStatement(
              'UPDATE media_sources SET auto_owner_source_id = NULL '
              'WHERE auto_owner_source_id IN '
              '(SELECT id FROM media_sources WHERE media_kind = ?)',
              <Object?>[SourceLibraryKind.video.dbValue],
            );
            await db.customStatement(
              'DELETE FROM music_auto_source_dismissals WHERE owner_source_id IN '
              '(SELECT id FROM media_sources WHERE media_kind = ?)',
              <Object?>[SourceLibraryKind.video.dbValue],
            );
          }
          final List<MediaSourceRow> dropped =
              await (db.select(db.mediaSources)..where(
                    (t) => t.mediaKind.isIn(<String>[
                      for (final SourceLibraryKind k in droppedKinds) k.dbValue,
                    ]),
                  ))
                  .get();
          // 逐条改判再删：改判按库里当下还在的来源判根，先删的来源名下的值落到后删的
          // 来源时，轮到后者再改判一次，删完不剩任何指向已删来源的值。
          for (final MediaSourceRow source in dropped) {
            await db.deleteMediaSource(source.id, hostRoots: hostRoots);
          }
        });
      }
      // srt has no category checkbox, but `srt_books` is never category-stripped,
      // so a srt member/shelf row whose `entry_key` has no `srt_books.uid` match
      // is genuinely dangling (deleted, or cross-device srt content absent from
      // this backup). In a CONTENT-EXCLUDING export drop those to honour
      // "collections carry only exported content"; a FULL export keeps them so
      // the merge-union still propagates cross-device srt memberships.
      if (!includeBooks || !includeVideos) {
        // P5：'srt' 改参数绑定（值来自 MediaKind.srt.dbValue，串不变）。
        const String srtDangling =
            'media_type = ? AND entry_key NOT IN '
            '(SELECT uid FROM srt_books WHERE uid IS NOT NULL)';
        await db.customStatement(
          'DELETE FROM media_collection_items WHERE $srtDangling',
          [MediaKind.srt.dbValue],
        );
        await db.customStatement(
          'DELETE FROM shelf_entries WHERE $srtDangling',
          [MediaKind.srt.dbValue],
        );
      }
      // Drop collections the strip emptied — but keep always-empty tag-only
      // collections (a member-less collection is a valid tag-union carrier).
      if (hadMembers.isNotEmpty && (!includeBooks || !includeVideos)) {
        final String ids = hadMembers.join(',');
        await db.customStatement(
          'DELETE FROM media_collections WHERE id IN ($ids) AND id NOT IN '
          '(SELECT DISTINCT collection_id FROM media_collection_items)',
        );
      }
      // v77：标签映射是逻辑外键，被裁剪内容的映射行不再随 FK cascade 消失——
      // 先按「宿主在本份导出里已不存在」显式收敛（与旧 cascade 语义精确等价，
      // 且顺带清掉任何历史悬垂行），再排干无引用的共享标签池（合集可以只有
      // 标签没有成员，drain 必须以统一表为准，否则 collection-only 标签会被
      // 误排掉）。
      await db.customStatement(
        'DELETE FROM tag_assignments WHERE '
        "(media_kind = 'epub' AND entry_key NOT IN "
        '(SELECT book_key FROM epub_books)) '
        "OR (media_kind = 'srt' AND entry_key NOT IN "
        '(SELECT uid FROM srt_books)) '
        "OR (media_kind = 'video' AND entry_key NOT IN "
        '(SELECT book_uid FROM video_books)) '
        "OR (media_kind = 'collection' AND entry_key NOT IN "
        '(SELECT CAST(id AS TEXT) FROM media_collections)) '
        "OR (media_kind = 'game' AND entry_key NOT IN "
        '(SELECT id FROM galgames))',
      );
      // 作品图谱：合集 / 游戏端点是本机 id，宿主被裁掉的连接是死行（BUG-5457）；
      // 书 / 视频 / 音乐端点键跨端稳定，保留（详情页显示「未入库」）。
      await db.purgeDanglingMediaLinks();
      await db.customStatement(
        'DELETE FROM book_tags WHERE id NOT IN ('
        'SELECT tag_id FROM tag_assignments)',
      );
      // v122 私密标记：同一套宿主逻辑外键，同口径收敛（不随包导出别人看不到的
      // 内容的标记）。
      await db.customStatement(
        'DELETE FROM media_privacy_flags WHERE '
        "(media_kind = 'epub' AND entry_key NOT IN "
        '(SELECT book_key FROM epub_books)) '
        "OR (media_kind = 'srt' AND entry_key NOT IN "
        '(SELECT uid FROM srt_books)) '
        "OR (media_kind = 'video' AND entry_key NOT IN "
        '(SELECT book_uid FROM video_books)) '
        "OR (media_kind = 'collection' AND entry_key NOT IN "
        '(SELECT CAST(id AS TEXT) FROM media_collections)) '
        "OR (media_kind = 'game' AND entry_key NOT IN "
        '(SELECT id FROM galgames))',
      );
      // v161 条目刮削资料 / 附加图：键与合集成员同一套（epub=uid / srt=uid /
      // game=galgames.id），宿主不在本份导出里的行一并收敛。
      for (final String table in const <String>[
        'item_scrape_meta',
        'item_images',
      ]) {
        await db.customStatement(
          'DELETE FROM $table WHERE '
          "(media_type = 'epub' AND entry_key NOT IN "
          '(SELECT uid FROM epub_books)) '
          "OR (media_type = 'srt' AND entry_key NOT IN "
          '(SELECT uid FROM srt_books)) '
          "OR (media_type = 'game' AND entry_key NOT IN "
          '(SELECT id FROM galgames))',
        );
      }

      // v156 NSFW 标记：同一套宿主逻辑外键，同口径收敛。
      await db.customStatement(
        'DELETE FROM media_nsfw_flags WHERE '
        "(media_kind = 'epub' AND entry_key NOT IN "
        '(SELECT book_key FROM epub_books)) '
        "OR (media_kind = 'srt' AND entry_key NOT IN "
        '(SELECT uid FROM srt_books)) '
        "OR (media_kind = 'video' AND entry_key NOT IN "
        '(SELECT book_uid FROM video_books)) '
        "OR (media_kind = 'collection' AND entry_key NOT IN "
        '(SELECT CAST(id AS TEXT) FROM media_collections)) '
        "OR (media_kind = 'game' AND entry_key NOT IN "
        '(SELECT id FROM galgames))',
      );
      // v171 上锁标记：同一套宿主逻辑外键，同口径收敛（不随包导出本份导出里
      // 没有的作品的上锁记录）。
      await db.customStatement(
        'DELETE FROM media_locked_flags WHERE '
        "(media_kind = 'epub' AND entry_key NOT IN "
        '(SELECT book_key FROM epub_books)) '
        "OR (media_kind = 'srt' AND entry_key NOT IN "
        '(SELECT uid FROM srt_books)) '
        "OR (media_kind = 'video' AND entry_key NOT IN "
        '(SELECT book_uid FROM video_books)) '
        "OR (media_kind = 'collection' AND entry_key NOT IN "
        '(SELECT CAST(id AS TEXT) FROM media_collections)) '
        "OR (media_kind = 'game' AND entry_key NOT IN "
        '(SELECT id FROM galgames))',
      );
      // 解锁口令摘要只为上锁记录服务：导出副本里没有上锁记录了就不带（免得只
      // 导出词典的包里也夹着口令摘要）。
      await db.customStatement(
        'DELETE FROM media_lock_credentials WHERE NOT EXISTS '
        '(SELECT 1 FROM media_locked_flags)',
      );

      // (3) Category-gated deletion tombstones.
      if (!includeBooks) {
        await db.customStatement('DELETE FROM book_tombstones');
      }
      if (!includeStatistics) {
        await db.customStatement('DELETE FROM statistics_tombstones');
      }
      if (!includeBooks && !includeVideos) {
        // Collection member-removal markers carry no signal once no book/video
        // content travels.
        await db.customStatement('DELETE FROM collection_member_tombstones');
      }

      await db.customStatement('VACUUM');
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await db.close();
    }
  }

  /// BUG-816: strips the content-registry preference rows whose OWNING content
  /// category the user unticked, from the standalone export DB copy. Each key is
  /// governed by the feature it belongs to, NOT `settings`:
  ///  - favorites: v166 起是 `favorite_sentences` 表，归 `books`，由
  ///    [backupTableRules] 的统一兜底整表清空（不再在这里）
  ///  - font catalog + legacy font prefs          -> `fonts`
  ///  - local-audio registry (`local_audio_dbs`)  -> `localAudio`
  ///  - `audio_source_configs` localAudio entries -> `localAudio` (option B:
  ///    only the `kind == 'localAudio'` entries carrying this device's absolute
  ///    `.db` paths are dropped; remote audio-source entries are kept).
  /// Mirrored on an overwrite import by [_reapplyExcludedContentRegistry].
  static Future<void> _stripExcludedContentRegistry(
    String dbDirectory, {
    required bool stripFonts,
    required bool stripLocalAudio,
  }) async {
    if (!stripFonts && !stripLocalAudio) return;
    final FushiDatabase db = FushiDatabase.open(
      dbDirectory,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      if (stripFonts) {
        for (final String k in <String>[
          _fontCatalogPrefKey,
          ..._legacyFontPrefKeys,
        ]) {
          await db.customStatement("DELETE FROM preferences WHERE key = '$k'");
        }
      }
      if (stripLocalAudio) {
        await db.customStatement(
          "DELETE FROM preferences WHERE key = '$_localAudioDbsPrefKey'",
        );
        await _filterLocalAudioFromAudioSourceConfigs(db);
      }
      await db.customStatement('VACUUM');
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await db.close();
    }
  }

  /// Rewrites the `audio_source_configs` pref (BUG-816 option B): removes only
  /// its `kind == 'localAudio'` entries (they carry this device's absolute `.db`
  /// paths), keeping remote audio-source entries. Preserves the [PrefCodec] tag
  /// on write. No-op if the pref is absent, unparseable, or has no local-audio
  /// entry.
  static Future<void> _filterLocalAudioFromAudioSourceConfigs(
    FushiDatabase db,
  ) async {
    final rows = await db
        .customSelect(
          'SELECT value FROM preferences '
          "WHERE key = '$_audioSourceConfigsPrefKey'",
        )
        .get();
    if (rows.isEmpty) return;
    final String? raw = rows.first.read<String?>('value');
    if (raw == null) return;
    final dynamic decoded = PrefCodec.decodeUntyped(raw);
    if (decoded is! List) return;
    final List<dynamic> kept = decoded
        .where((dynamic e) => !(e is Map && e['kind'] == 'localAudio'))
        .toList();
    if (kept.length == decoded.length) return; // no local-audio entry to strip
    if (kept.isEmpty) {
      await db.customStatement(
        'DELETE FROM preferences '
        "WHERE key = '$_audioSourceConfigsPrefKey'",
      );
      return;
    }
    await db.customStatement(
      'UPDATE preferences SET value = ? WHERE key = ?',
      <Object?>[PrefCodec.encode(kept), _audioSourceConfigsPrefKey],
    );
  }

  /// Walks [root] and adds every file to [into] keyed by its zip path
  /// (`<archivePrefix>/<relative>`, always posix separators). Does not read file
  /// contents — only paths — so it is cheap regardless of tree size.
  static Future<void> _collectTreeFiles(
    Directory root,
    String archivePrefix,
    Map<String, String> into,
  ) async {
    if (!await root.exists()) return;
    await for (final FileSystemEntity entity in listTree(
      root.path,
      followLinks: true,
    )) {
      if (entity is! File) continue;
      final String relativePath = p.relative(entity.path, from: root.path);
      final String archivePath = p.posix.join(
        archivePrefix,
        relativePath.replaceAll(r'\', '/'),
      );
      into[archivePath] = entity.path;
    }
  }

  /// Packs ONLY the selected [bookKeys]' book content into [into] (per-book
  /// export, TODO-1195 part A). For each selected [EpubBookRow] its extracted
  /// content directory subtree plus the epub file and cover file are added,
  /// each keyed by its path RELATIVE to [booksRootDirectory] under the
  /// `hoshi_books/` prefix — identical to what the full-tree export would emit
  /// for those files, so import (which restores the whole prefix) is unchanged.
  /// A book whose paths are not under the books root, or whose files are gone,
  /// is silently skipped (its DB row is likewise stripped by [_retainBooks]).
  static Future<void> _collectSelectedBookFiles(
    Set<String> bookKeys,
    List<EpubBookRow> allBooks,
    String booksRootDirectory,
    Map<String, String> into,
    StoredPathMapper mapper,
  ) async {
    final Directory booksRoot = Directory(booksRootDirectory);
    if (!await booksRoot.exists()) return;
    final String rootNorm = booksRoot.path.replaceAll(r'\', '/');
    for (final EpubBookRow b in allBooks) {
      if (!bookKeys.contains(b.bookKey)) continue;
      // The book's extracted directory subtree (epub + html/images/fonts +
      // in-tree cover) — the bulk of its content.
      await _collectSubtreeUnderRoot(
        _localPathOrEmptyIn(mapper, b.extractDir),
        booksRootDirectory,
        rootNorm,
        into,
      );
      // The epub file and cover file explicitly, in case either lives directly
      // under the books root rather than inside extractDir.
      await _collectSingleFileUnderRoot(
        b.epubPath,
        booksRootDirectory,
        rootNorm,
        into,
      );
      if (b.coverPath != null) {
        await _collectSingleFileUnderRoot(
          b.coverPath!,
          booksRootDirectory,
          rootNorm,
          into,
        );
      }
    }
  }

  /// 打包下载根里的在线漫画书目录（[_downloadMangaPrefix]）。只收书目录形如
  /// `<某个下载根>/manga/<bookKey>`（[DownloadLayout.isMangaBookDirectory]）且不在
  /// 书库根下的行——还在 `fushi_books` 里的旧条目已随书库树打包。[bookKeys] 非空时
  /// 只收选中的书（按书导出）。收进来的书目录记进 [externalFiles]（`extract_dir` 的库内
  /// 文本 → `download_manga/<bookKey>`）：恢复时落进本机当前下载根，只改这些行。
  static Future<void> _collectDownloadMangaFiles(
    Set<String>? bookKeys,
    List<EpubBookRow> allBooks,
    String? booksRootDirectory,
    Map<String, String> into,
    Map<String, String> externalFiles,
    StoredPathMapper mapper,
  ) async {
    final String? rootNorm = booksRootDirectory?.replaceAll(r'\', '/');
    for (final EpubBookRow b in allBooks) {
      if (bookKeys != null && !bookKeys.contains(b.bookKey)) continue;
      final StoredPath? extractDir = b.extractDir;
      if (extractDir == null) continue;
      final String? local = mapper.tryResolve(extractDir);
      if (local == null ||
          !DownloadLayout.isMangaBookDirectory(local, b.bookKey)) {
        continue;
      }
      if (rootNorm != null && _isUnderRoot(local, rootNorm)) continue;
      final Directory dir = Directory(local);
      if (!await dir.exists()) continue;
      externalFiles[extractDir.encode()] = p.posix.join(
        _downloadMangaPrefix,
        b.bookKey,
      );
      await for (final FileSystemEntity entity in listTree(
        dir.path,
        followLinks: true,
      )) {
        if (entity is! File) continue;
        final String relative = p
            .relative(entity.path, from: local)
            .replaceAll(r'\', '/');
        into[p.posix.join(_downloadMangaPrefix, b.bookKey, relative)] =
            entity.path;
      }
    }
  }

  /// Walks [subtreePath] and adds every file to [into] keyed by its path
  /// relative to [booksRootDirectory] under the `hoshi_books/` prefix. No-op
  /// when the subtree is missing or is not located under the books root
  /// ([rootNorm] is the forward-slash-normalized root, precomputed by the
  /// caller). Used by per-book export to pack one book's extracted directory.
  static Future<void> _collectSubtreeUnderRoot(
    String subtreePath,
    String booksRootDirectory,
    String rootNorm,
    Map<String, String> into,
  ) async {
    final Directory dir = Directory(subtreePath);
    if (!await dir.exists()) return;
    if (!_isUnderRoot(subtreePath, rootNorm)) return;
    await for (final FileSystemEntity entity in listTree(
      dir.path,
      followLinks: true,
    )) {
      if (entity is! File) continue;
      _addFileRelativeToRoot(entity.path, booksRootDirectory, rootNorm, into);
    }
  }

  /// Adds one file at [filePath] to [into] keyed by its path relative to the
  /// books root under the `hoshi_books/` prefix. No-op when the file is missing
  /// or not under the root. Idempotent via the map key (a file already added by
  /// the subtree walk is simply overwritten with the same value).
  static Future<void> _collectSingleFileUnderRoot(
    String filePath,
    String booksRootDirectory,
    String rootNorm,
    Map<String, String> into,
  ) async {
    if (!_isUnderRoot(filePath, rootNorm)) return;
    if (!await File(filePath).exists()) return;
    _addFileRelativeToRoot(filePath, booksRootDirectory, rootNorm, into);
  }

  /// Whether [path] is located within [rootNorm] (a forward-slash-normalized
  /// directory), using a separator-boundary prefix test so `/a/books_extra` is
  /// not treated as under `/a/books`.
  static bool _isUnderRoot(String path, String rootNorm) {
    final String pNorm = path.replaceAll(r'\', '/');
    return pNorm == rootNorm || slashPathUnder(rootNorm, pNorm) != null;
  }

  /// Maps [filePath] to its `hoshi_books/<relative-to-root>` archive key and
  /// records it in [into]. Mirrors [_collectTreeFiles]'s keying so a per-book
  /// export and a full-tree export produce identical archive paths.
  static void _addFileRelativeToRoot(
    String filePath,
    String booksRootDirectory,
    String rootNorm,
    Map<String, String> into,
  ) {
    final String relativePath = p.relative(filePath, from: booksRootDirectory);
    final String archivePath = p.posix.join(
      _booksPrefix,
      relativePath.replaceAll(r'\', '/'),
    );
    into[archivePath] = filePath;
  }

  /// Adds every local-audio pronunciation database file (`local_audio_*.db`
  /// plus its `-wal`/`-shm` siblings) from the local-audio library directory
  /// ([_localAudioLibraryDirectory]) to [into], keyed by its zip path
  /// (`localAudio/<filename>`). Only files matching [kLocalAudioCopyFileName] are
  /// packed (TODO-941).
  Future<void> _collectLocalAudioFiles(Map<String, String> into) async {
    final Directory root = _localAudioLibraryDirectory(_dbDirectory);
    if (!await root.exists()) return;
    await for (final FileSystemEntity entity in root.list()) {
      if (entity is! File) continue;
      final String name = p.basename(entity.path);
      if (!kLocalAudioCopyFileName.hasMatch(name)) continue;
      into[p.posix.join(_localAudioPrefix, name)] = entity.path;
    }
  }

  /// Packs the referenced video files into [into] under the `videos/` prefix
  /// and records each in [externalFiles] (库内路径文本 → 包内路径，
  /// [BackupMeta.externalFiles])。[videoKeys] (by `video_books.book_uid`)
  /// restricts packing to the selected videos (per-video export); null packs
  /// every video (legacy full export).
  Future<void> _collectVideoFiles(
    Map<String, String> into,
    Map<String, String> externalFiles,
    StoredPathMapper mapper, {
    Set<String>? videoKeys,
  }) async {
    final Set<String> usedArchiveRelativePaths = <String>{};
    // 读库内原文（不经列转换器）：键就是库内路径文本，解析只按 [mapper]。
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT book_uid, video_path, playlist_json FROM video_books',
        )
        .get();
    for (final QueryRow row in rows) {
      final String bookUid = row.read<String>('book_uid');
      if (videoKeys != null && !videoKeys.contains(bookUid)) continue;
      int index = 0;
      for (final StoredPath stored in _storedVideoPaths(
        row.readNullable<String>('video_path'),
        row.readNullable<String>('playlist_json'),
      )) {
        final String key = stored.encode();
        if (externalFiles.containsKey(key)) continue;
        final String? videoPath = mapper.tryResolve(stored);
        if (videoPath == null || videoPath.isEmpty) continue;
        // 打包的是这个路径上的文件本身（本地 .strm 指针照打）；DVD title 是虚拟路径，没有可打包的文件。
        if (!await videoPathFileExists(videoPath)) continue;
        final String archivePath = p.posix.join(
          _videosPrefix,
          _videoArchiveRelativePath(
            bookUid: bookUid,
            sourcePath: videoPath,
            index: index,
            used: usedArchiveRelativePaths,
          ),
        );
        externalFiles[key] = archivePath;
        into[archivePath] = videoPath;
        index++;
      }
    }
  }

  /// 一行视频引用的本地文件（主文件 + 播放列表各集），按库内形态给出：随包散文件以库内路径
  /// 文本为键（[BackupMeta.externalFiles]），与恢复侧改写的值逐字节相同。[videoPath] /
  /// [playlistJson] 是库内原文，按列的类型化模型解码（[OptionalStoredPathConverter] /
  /// [StoredPlaylistConverter]，不经根注册表）；解不开的播放列表当没有，读不出路径的单集
  /// （[UnreadablePathElement]）不指向任何文件、跳过。
  static Iterable<StoredPath> _storedVideoPaths(
    String? videoPath,
    String? playlistJson,
  ) sync* {
    final StoredPath? main = videoPath == null
        ? null
        : const OptionalStoredPathConverter().fromSql(videoPath);
    if (main != null) yield main;
    for (final StoredPlaylistEntry entry
        in const StoredPlaylistConverter().fromSql(playlistJson) ??
            const <StoredPlaylistEntry>[]) {
      if (entry.path case final StoredPath path) yield path;
    }
  }

  static String _videoArchiveRelativePath({
    required String bookUid,
    required String sourcePath,
    required int index,
    required Set<String> used,
  }) {
    final String folder = _safeArchiveSegment(bookUid);
    final String basename = _safeArchiveSegment(
      _crossPlatformBasename(sourcePath).isEmpty
          ? 'video'
          : _crossPlatformBasename(sourcePath),
    );
    String candidate = p.posix.join(folder, '${index + 1}-$basename');
    int suffix = 2;
    while (used.contains(candidate)) {
      candidate = p.posix.join(folder, '${index + 1}-$suffix-$basename');
      suffix++;
    }
    used.add(candidate);
    return candidate;
  }

  static String _crossPlatformBasename(String path) {
    final int sep = path.lastIndexOf(RegExp(r'[\\/]'));
    return sep >= 0 ? path.substring(sep + 1) : path;
  }

  static String _safeArchiveSegment(String value) {
    final String safe = value.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
    return safe.isEmpty ? 'item' : safe;
  }

  /// 文件类别（词典 / 书 / 下载的漫画 / 有声书 / 字体 / 视频 / 本地音频 / 游戏封面）与复习媒体要进包的文件：
  /// zip 内路径 → 磁盘路径收进 [into]，随包散文件（视频、下载根里的漫画书目录）的落点记进 [externalFiles]（写进 meta）。[createBackup] 与
  /// [estimateFileCategoryBytes] 共用这一处：估算与真打包是同一张表，不会各算各的。
  Future<void> _collectFileCategories(
    Map<String, String> into,
    Map<String, String> externalFiles,
    StoredPathMapper liveMapper, {
    required bool Function(BackupCategory) wants,
    required bool srsMedia,
    required _DictionaryPackPlan dictionaryPlan,
    required List<EpubBookRow> books,
    Set<String>? bookKeys,
    Set<String>? videoKeys,
  }) async {
    if (wants(BackupCategory.videos)) {
      await _collectVideoFiles(
        into,
        externalFiles,
        liveMapper,
        videoKeys: videoKeys,
      );
    }
    if (wants(BackupCategory.localAudio)) {
      await _collectLocalAudioFiles(into);
    }
    final String? dictionaryRoot = _dictionaryResourceDirectory;
    if (dictionaryRoot != null &&
        wants(BackupCategory.dictionary) &&
        dictionaryPlan.packable.isNotEmpty) {
      await _collectDictionaryTrees(
        Directory(dictionaryRoot),
        dictionaryPlan.packable,
        into,
      );
    }
    final bool includeBooks = wants(BackupCategory.books);
    if (_booksRootDirectory != null && includeBooks) {
      if (bookKeys == null) {
        // Legacy full export: pack the whole books tree.
        await _collectTreeFiles(
          Directory(_booksRootDirectory),
          _booksPrefix,
          into,
        );
      } else {
        // Per-book export (TODO-1195 part A): pack ONLY the selected books'
        // content, keyed by each file's path relative to the books root so
        // the archive layout matches the full-tree export (import restores
        // the whole hoshi_books/ prefix onto this device's root either way).
        await _collectSelectedBookFiles(
          bookKeys,
          books,
          _booksRootDirectory,
          into,
          liveMapper,
        );
      }
    }
    if (includeBooks) {
      await _collectDownloadMangaFiles(
        bookKeys,
        books,
        _booksRootDirectory,
        into,
        externalFiles,
        liveMapper,
      );
    }
    if (_audiobooksRootDirectory != null && wants(BackupCategory.audiobooks)) {
      await _collectTreeFiles(
        Directory(_audiobooksRootDirectory),
        _audiobooksPrefix,
        into,
      );
    }
    if (_fontsRootDirectory != null && wants(BackupCategory.fonts)) {
      await _collectReferencedFontFiles(into);
    }
    if (_gameCoversRootDirectory != null && wants(BackupCategory.games)) {
      await _collectTreeFiles(
        Directory(_gameCoversRootDirectory),
        _gameCoversPrefix,
        into,
      );
    }
    if (srsMedia) {
      await _collectSrsMediaFiles(into);
    }
  }

  /// 一份整库备份里文件类别与复习媒体要打包的文件（zip 内路径 → 磁盘路径）：与 [createBackup] 走同一个收集器
  /// （[_collectFileCategories]），所以视频（库里引用的每个文件）、本地音频（库目录下的 `local_audio_*.db`）这些
  /// 散在各处的大文件一样在里面。自动备份拿它同时算「有没有变化」的指纹与写之前的空间估算（第五期），两边都
  /// 不会与真打包走岔。[categories] 只看文件类别；库本身不在里面。
  Future<Map<String, String>> collectFileCategorySources({
    required Set<BackupCategory> categories,
    required bool includeSrsMedia,
  }) async {
    bool wants(BackupCategory c) => categories.contains(c);
    final _DictionaryPackPlan plan = wants(BackupCategory.dictionary)
        ? await _planDictionaryPack(
            _dictionaryResourceDirectory == null
                ? null
                : Directory(_dictionaryResourceDirectory),
          )
        : const _DictionaryPackPlan.empty();
    final Map<String, String> files = <String, String>{};
    await _collectFileCategories(
      files,
      <String, String>{},
      await _liveMapper(),
      wants: wants,
      srsMedia: includeSrsMedia,
      dictionaryPlan: plan,
      books: wants(BackupCategory.books)
          ? await _db.getAllEpubBooks()
          : const <EpubBookRow>[],
    );
    return files;
  }

  /// [collectFileCategorySources] 收出来的文件不压缩共多少字节（缺失 / 无权限的按 0 计，与打包时跳过同口径）；
  /// 空表为 0。在后台 isolate 里 stat。
  static Future<int> sourceBytesOf(Map<String, String> sources) async {
    if (sources.isEmpty) return 0;
    return runIsolateWithRoots(() => _totalSourceBytes(sources));
  }

  /// 一份整库备份里文件类别与复习媒体会打包多少字节（不压缩，第五期）：[collectFileCategorySources] +
  /// [sourceBytesOf]。库本身不算（调用方按库文件大小另算）。
  Future<int> estimateFileCategoryBytes({
    required Set<BackupCategory> categories,
    required bool includeSrsMedia,
  }) async => sourceBytesOf(
    await collectFileCategorySources(
      categories: categories,
      includeSrsMedia: includeSrsMedia,
    ),
  );

  /// Streams every file in [archivePathToSource] into a ZIP at [outputPath] on a
  /// background isolate, plus [metaJson] as [metaName]. Uses STORE (no deflate):
  /// epub/audio are already compressed and a full library can be GB-scale, so
  /// streaming-store keeps memory flat and the UI isolate free. A mid-way
  /// failure deletes the half-written archive so it is never mistaken for valid.
  /// 待打包总字节。缺失 / 无权限的源按 0 计，与 worker 里 `existsSync` 跳过同口径；
  /// 恒 ≥1 以免空备份除零（与导入侧 [_totalContentBytes] 同款）。
  static int _totalSourceBytes(Map<String, String> archivePathToSource) {
    int total = 0;
    for (final String source in archivePathToSource.values) {
      try {
        final File file = File(source);
        if (file.existsSync()) total += file.lengthSync();
      } catch (_) {
        // 扫描期被删 / 无权限：worker 同样会跳过它，分母不计它。
      }
    }
    return total > 0 ? total : 1;
  }

  static Future<void> _writeBackupZipInIsolate({
    required String outputPath,
    required String metaName,
    required String metaJson,
    required Map<String, String> archivePathToSource,
    bool deflate = false,
    void Function(int deltaBytes)? onBytes,
  }) async {
    // 进度回传口：闭包捕获 SendPort（SendPort 可跨 isolate 传递），runIsolateWithRoots 的
    // 错误传播与 crash-safety 一字不改。archive 3.6.1 的 addFile 没有 chunk 级
    // 回调，所以粒度只能到「每个文件写完」——对单个超大视频仍会停一段时间。
    ReceivePort? port;
    SendPort? sendPort;
    if (onBytes != null) {
      port = ReceivePort();
      port.listen((dynamic message) {
        if (message is int) onBytes(message);
      });
      sendPort = port.sendPort;
    }
    try {
      await _runBackupZipWorker(
        outputPath: outputPath,
        metaName: metaName,
        metaJson: metaJson,
        archivePathToSource: archivePathToSource,
        deflate: deflate,
        sendPort: sendPort,
      );
    } finally {
      port?.close();
    }
  }

  /// [_writeBackupZipInIsolate] 的 worker，**必须留在这个独立作用域里**。
  ///
  /// Dart 按**作用域**分配 Context，闭包序列化时整个 Context 一起发往子 isolate。
  /// 把 `runIsolateWithRoots(...)` 内联回调用方，闭包就会连带捕获那里的 `port`
  /// （`_ReceivePortImpl`，native 句柄）和 `onBytes`（一路捕获到 `AppModel` →
  /// `FushiDatabase` → `DynamicLibrary`）—— 两者都不可发送，spawn 当场抛
  /// `Illegal argument in isolate message`，导出备份 100% 失效（BUG-1929）。
  ///
  /// 本函数的 Context 只有下面六个形参，全部可跨 isolate 传递（String / Map / bool /
  /// SendPort）。**别把它内联回去**，也别在这里引用任何外层变量。
  static Future<void> _runBackupZipWorker({
    required String outputPath,
    required String metaName,
    required String metaJson,
    required Map<String, String> archivePathToSource,
    required bool deflate,
    required SendPort? sendPort,
  }) {
    return runIsolateWithRoots(() async {
      final ZipFileEncoder encoder = ZipFileEncoder();
      encoder.create(outputPath);
      try {
        final List<int> metaBytes = utf8.encode(metaJson);
        encoder.addArchiveFile(nativeDeflatedArchiveFile(metaName, metaBytes));
        for (final MapEntry<String, String> entry
            in archivePathToSource.entries) {
          final File file = File(entry.value);
          if (!file.existsSync()) continue;
          final int size = file.lengthSync();
          if (deflate && size <= kBackupDeflateMaxEntryBytes) {
            addFileNativeDeflate(encoder, file, entry.key);
          } else {
            addFileStored(encoder, file, entry.key);
          }
          sendPort?.send(size);
        }
        encoder.closeSync();
      } catch (_) {
        encoder.closeSync();
        try {
          final File partial = File(outputPath);
          if (partial.existsSync()) partial.deleteSync();
        } catch (_) {
          // best-effort cleanup; rethrow the real export failure below.
        }
        rethrow;
      }
    });
  }

  /// 逐本盘点词典资源，产出 [_DictionaryPackPlan]（BUG-2193）。
  ///
  /// 资源根不存在 = 这台设备一本词典的文件都没有，所有行都是幽灵。
  Future<_DictionaryPackPlan> _planDictionaryPack(Directory? root) async {
    final List<DictionaryMetaRow> dictionaries = await _db
        .getAllDictionaryMetadata();
    if (root == null || !await root.exists()) {
      return _DictionaryPackPlan(
        packable: const <String>[],
        ghosts: <String>[
          for (final DictionaryMetaRow d in dictionaries) d.name,
        ],
      );
    }
    final List<String> packable = <String>[];
    final List<String> ghosts = <String>[];
    for (final DictionaryMetaRow dictionary in dictionaries) {
      final Directory dictionaryDir = Directory(
        p.join(root.path, dictionary.name),
      );
      if (await _directoryHasFiles(dictionaryDir)) {
        packable.add(dictionary.name);
      } else {
        ghosts.add(dictionary.name);
      }
    }
    return _DictionaryPackPlan(packable: packable, ghosts: ghosts);
  }

  /// 只把 [names] 这几本词典的目录打进 zip（BUG-2193）。
  ///
  /// 顺带修掉旧实现的一个副作用：`_collectTreeFiles` 会把整棵
  /// `dictionaryResources/` 无差别打包，连 `download_temp` / `import_temp` /
  /// `update_temp` / `.pending_delete` 这些运行期临时目录一起塞进备份包白白撑大。
  /// 按词典名枚举天然把它们排除在外。
  static Future<void> _collectDictionaryTrees(
    Directory root,
    List<String> names,
    Map<String, String> into,
  ) async {
    for (final String name in names) {
      await _collectTreeFiles(
        Directory(p.join(root.path, name)),
        p.posix.join(_dictionaryResourcesPrefix, name),
        into,
      );
    }
  }

  /// 从导出副本里删掉 [names] 这几本词典的元数据行（BUG-2193）。
  ///
  /// 与 [_stripDictionaryState] 的区别是**不动词典查询历史、也不清空整表**：
  /// 这里处理的是「个别行没有对应文件」，不是「这次不导出词典」。
  static Future<void> _stripGhostDictionaryRows(
    String dbDirectory,
    List<String> names,
  ) async {
    if (names.isEmpty) return;
    final db = FushiDatabase.open(
      dbDirectory,
      access: _backupAccess,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      await db.transaction(() async {
        for (final String name in names) {
          await db.deleteDictionaryMeta(name);
        }
      });
      await db.customStatement('VACUUM');
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await db.close();
    }
  }

  static Future<bool> _directoryHasFiles(Directory directory) async {
    if (!await directory.exists()) return false;
    await for (final FileSystemEntity entity in listTree(
      directory.path,
      followLinks: true,
    )) {
      if (entity is File) return true;
    }
    return false;
  }

  /// 导出对话框预填的建议文件名（**纯写侧**）。
  ///
  /// 改名安全的前提是读侧从不按文件名识别备份：导入用的是 `allowedExtensions:
  /// ['zip']`，归档内容识别走 [_findDbEntry]（新条目名 `fushi.db`，旧归档
  /// `hibiki.db` 有回退），云端后端也没有按 `hibiki-backup*` 列举/轮转的逻辑。
  /// 所以用户手上 Hibiki 时代的 `*.hibiki.zip` 老包照样能导入（Never break
  /// userspace），只是今后新导出的包叫 `fushi-backup-*.fushi.zip`。
  String defaultFilename() {
    final String date = FushiTimeFormat.dayKey(DateTime.now());
    return 'fushi-backup-$date.fushi.zip';
  }
}

/// 来源条目在「去掉内容类别的备份」里跟哪个类别走（[_stripOrphanUserDataTables] 据此裁
/// `media_sources` 的根路径，BUG-832）。穷举 [SourceItemStore]：新落点不表态就编译不过。
enum _SourceItemsCategory {
  /// 落 `epub_books`（书 / 漫画 / 有声书正文）：「书」类不勾时行被剥掉，根一并裁掉。
  books,

  /// 落 `video_books`：「视频」类不勾时同理。
  videos,

  /// 本机重扫出来的目录（音乐曲库、游戏库）：不随内容类别裁，行为与以前一致。
  deviceLocal,
}

_SourceItemsCategory _sourceItemsFollowing(SourceItemStore store) =>
    switch (store) {
      SourceItemStore.bookRows ||
      SourceItemStore.mangaRows => _SourceItemsCategory.books,
      SourceItemStore.videoRows => _SourceItemsCategory.videos,
      SourceItemStore.musicTracks ||
      SourceItemStore.galgameEntries => _SourceItemsCategory.deviceLocal,
    };
