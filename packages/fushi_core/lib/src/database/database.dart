import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:convert';
import 'dart:math' show Random, max;

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:drift/isolate.dart' show DriftIsolate, ComputeWithDriftIsolate;
// drift/remote.dart 标了 experimental，但 DriftRemoteException 是后台 isolate 连接
// 抛错的唯一载体，迁移钩子里抛的开库拒绝要靠它还原类型（见 _TypedOpenErrorInterceptor）。
// ignore: experimental_member_use
import 'package:drift/remote.dart' show DriftRemoteException;
// 事务帧要按「提交 / 丢弃」扣住 drift 的表更新（[FushiDatabase.transaction]），drift 没有公开
// 这个类型（StreamQueryStore，用到处各自 ignore）；drift 版本在 pubspec 里钉死在
// 一个小版本内，升级时编译与守卫测试会先红。
// ignore: implementation_imports
import 'package:drift/src/runtime/executor/stream_queries.dart';
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';
import 'package:meta/meta.dart' show immutable, nonVirtual, visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:sqlite3/common.dart' show CommonDatabase;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:fushi_failures/fushi_failures.dart' show ContractError;

import '../utils/flush_file.dart';
import '../utils/fushi_debug_print.dart';
import '../utils/owned_isolate.dart';
import '../utils/ttu_sanitize.dart';
import '../utils/media_title_clean.dart';
import '../prefs/raw_pref_access.dart';
import 'activity_event_types.dart';
import 'batch3_tables.dart';
import 'book_format.dart';
import 'book_progress_shape.dart';
import 'collection_order.dart';
import 'collection_organize.dart';
import 'collection_book_identity.dart';
import 'database_background_work.dart';
import 'database_host_context.dart';
import 'database_sql_keys.dart';
import 'db_disk_space.dart';
import 'drift_remote_cause.dart';
import 'storage_write_gate.dart';
import 'study_entry_origin.dart';
import 'db_schema_version.dart';
import 'epub_book_meta.dart';
import 'galgame_cover_origin.dart';
import 'media_kind.dart';
import 'media_kind_mappings.dart';
import 'media_image_kind.dart';
import 'media_link_kind.dart';
import 'mined_glossary_store.dart';
import 'mined_glossary_tables.dart';
import 'partial_index_keys.dart';
import 'migrations/v183/i1_audiobook_identity_sql.dart'
    show audiobookIdForBook, bookKeyOfAudiobookId, kEpubBackedSrtUidPrefix;
import 'migrations/v183/ledger.dart' show kBatch3SchemaVersion;
import 'migrations/v183/retired_pref_families.dart'
    show RetiredPrefSlice, retiredPrefWriteError, v183RetiredPrefFamilyOf;
import 'migrations/v183/h1_progress.dart' show createVideoProgressRowTrigger;
import 'migrations/v183/runner.dart';
import 'migrations/v183/segment.dart' show V183UpgradeBusyException;
import 'migrations/v184_release_payload.dart';
import 'migrations/v185/runner.dart';
import 'migrations/v187/runner.dart';
import 'migrations/v188/runner.dart';
import 'migrations/v189/runner.dart';
import 'migrations/v190/runner.dart';
import 'migrations/v191/runner.dart';
import 'migrations/v192/runner.dart';
import 'migrations/v193/runner.dart';
import 'migrations/v194/runner.dart';
import 'migrations/v195/runner.dart';
import 'stat_calendar.dart';
import 'music_scrape_tables.dart';
import 'music_server_ref.dart';
import 'music_tables.dart';
import 'music_video_match_cache_tables.dart';
import 'video_download_subtitle_pin.dart';
import '../prefs/pref_key.dart';
import '../prefs/prefs_core.dart';
import '../storage/root_registry.dart';
import '../storage/storage_root_id.dart';
import '../storage/stored_path.dart';
import 'stored_path_rewrite.dart';
import 'stored_path_roots.dart';
import '../storage/stored_path_shape.dart';
import '../storage/stored_path_values.dart';
import 'pref_codec.dart';
import 'restore_points.dart';
import 'database_swap.dart' show DatabaseOpenLock;
import 'upgrade_lock.dart';
import 'sql_functions.dart';
import 'video_metadata_identity.dart';
import 'sqlite_busy_timeout.dart';
import 'read_only_connection.dart';
import 'music_plugin_lock.dart';
import 'media_source_util.dart';
import 'source_content_fingerprint.dart';
import 'source_entry_rel.dart';
import 'source_library_kind.dart';
import 'state_sync.dart';
import 'sync_stamp.dart';
import 'sync_tombstone_kind.dart';
import 'tables.dart';
import 'tag_host_kind.dart';
import 'media_link_ai_verdict_tables.dart';
import 'people_tables.dart';
import 'theme_song_span_tables.dart';
import 'video_archive_marks.dart';
import 'video_content_fingerprint_tables.dart';

part 'database.g.dart';
part 'database_infra.part.dart';
part 'database_prefs_media.part.dart';
part 'database_video_domain.part.dart';
part 'database_row_journal.part.dart';
part 'database_row_undo.part.dart';
part 'database_video_metadata_batch.part.dart';
part 'database_table_revisions.part.dart';
part 'database_video_scrape_journal.part.dart';
part 'database_library.part.dart';
part 'database_library_insert_capture.part.dart';
part 'database_collection_identity.part.dart';
part 'database_remote_series_prune.part.dart';
part 'database_statistics.part.dart';
part 'database_content_misc.part.dart';
part 'database_tags_sync.part.dart';
part 'database_item_scrape.part.dart';
part 'database_update_feed.part.dart';
part 'database_manga_download.part.dart';
part 'database_srs.part.dart';
part 'database_web_browser.part.dart';
part 'database_media_links.part.dart';
part 'database_music.part.dart';
part 'database_music_library_journal.part.dart';
part 'database_music_identity.part.dart';
part 'database_music_scrape.part.dart';
part 'database_theme_song_spans.part.dart';
part 'database_video_content_fingerprints.part.dart';
part 'database_music_video_match_cache.part.dart';
part 'database_media_link_ai_verdicts.part.dart';
part 'database_people.part.dart';
part 'database_ai_agent.part.dart';
part 'database_favorite_sentences.part.dart';
part 'database_progress_only.part.dart';
part 'database_source_dismissals.part.dart';
part 'database_state_tables.part.dart';

/// 开库被**按类型拒绝**的异常（降级、低于最低版本、主库坏了、v183 升级被拒……）的共同
/// 标记。app 层按具体类型分派各自的专屏 / 提示，所以这类异常必须以原类型到达调用方：
/// 开库 isolate 里定好类型的拒绝在 open future 里原样抛出；迁移钩子里抛的经 drift
/// 请求通道回到调用方时被包成（可能多层）`DriftRemoteException`，
/// [_TypedOpenErrorInterceptor] 按本标记统一剥回原类型。
///
/// 新增开库拒绝类型时实现本接口即可自动还原，不在拦截器里逐个补名单。
abstract interface class FushiDatabaseOpenRefusal {}

/// Thrown when the on-disk database was created by a NEWER build of Fushi than
/// the one currently running (`db user_version > code schemaVersion`).
///
/// 降级保护：当用户用旧版应用打开由新版创建的库时，绝不 DROP/迁移/重建，而是抛出此
/// 异常让打开失败、事务回滚、库文件原样保留，并由 UI 提示用户更新应用。这是修复
/// 「旧 app 启动把用户数据库降级破坏」整类事故的根因拦截。
class FushiDatabaseDowngradeException
    implements Exception, FushiDatabaseOpenRefusal {
  /// The schema version stored in the on-disk DB file (created by a newer app).
  final int dbVersion;

  /// The schema version this (older) build of the code knows about.
  final int appSchemaVersion;

  const FushiDatabaseDowngradeException({
    required this.dbVersion,
    required this.appSchemaVersion,
  });

  @override
  String toString() =>
      'FushiDatabaseDowngradeException: database was created by a newer '
      'version of Fushi (schema v$dbVersion); this app only understands '
      'schema v$appSchemaVersion. Opening was refused to protect your data.';
}

/// 本版本仍能原地升级的最低库 schema（含）。低于它的迁移阶梯（Hibiki 时代的
/// `hibiki_paired_peers` / `reader_ttu` / `sasayaki` / `hoshi://` /
/// `s:hibikiServer` 等存量改写，最高到 v74）已从本版本删除。
///
/// 选 75 的依据：最后一条改写旧字面量的台阶是 v74；改名后首个正式版 v2.2.4
/// 出货的已是 schema v94，此后所有正式版都 ≥ 94，只有停在改名前（Hibiki v2.1.1
/// 及更早，schema ≤ 68）或从未升级过的库会落到门槛以下。这类库要先装
/// [kLegacySchemaBridgeAppVersion]（仍带完整阶梯）打开一次升级，再装本版本。
const int kMinSupportedSchemaVersion = 75;

/// 仍带完整迁移阶梯、可把门槛以下老库升上来的最新正式版（UI 提示用户先装它）。
const String kLegacySchemaBridgeAppVersion = '2.9.1';

/// [kLegacySchemaBridgeAppVersion] 的 GitHub Release 页（门槛提示里的下载链接）。
/// 2026-10-14 经 `gh release view v2.9.1` 核实：正式版、非预发布。
const String kLegacySchemaBridgeReleaseUrl =
    'https://github.com/hajisensai/fushi/releases/tag/'
    'v$kLegacySchemaBridgeAppVersion';

/// 库的 schema 低于 [kMinSupportedSchemaVersion]（或目录里只有改名前的
/// `hibiki.db`），本版本已不含能把它升上来的迁移代码。
///
/// 与 [FushiDatabaseDowngradeException] 同一套拦截方式：在 drift 最早的迁移钩子里
/// 抛出，迁移事务不提交、`user_version` 不前移、库文件原样保留；绝不建空库顶替。
/// app 层识别这个类型，提示用户先装 [kLegacySchemaBridgeAppVersion] 打开一次再更新。
/// 备份恢复 / 合并导入在覆盖或合并前用 [checkSupportedSchemaVersion] 做同样的判定。
class UnsupportedLegacySchemaException
    implements Exception, FushiDatabaseOpenRefusal {
  /// 库里的 schema（`PRAGMA user_version`）；只发现旧文件名 `hibiki.db` 而未读
  /// 版本时为 null。
  final int? dbVersion;

  /// 本版本支持的最低 schema（[kMinSupportedSchemaVersion]）。
  final int minSupportedVersion;

  /// 触发拒绝的文件路径（诊断用；可为 null）。
  final String? dbPath;

  const UnsupportedLegacySchemaException({
    required this.dbVersion,
    this.minSupportedVersion = kMinSupportedSchemaVersion,
    this.dbPath,
  });

  @override
  String toString() =>
      'UnsupportedLegacySchemaException: database '
      '${dbPath == null ? '' : '"$dbPath" '}'
      '(schema ${dbVersion == null ? 'pre-rename hibiki.db' : 'v$dbVersion'}) '
      'is older than the minimum this version can upgrade '
      '(schema v$minSupportedVersion). Install Fushi '
      'v$kLegacySchemaBridgeAppVersion, open it once to upgrade the data, then '
      'install this version ($kLegacySchemaBridgeReleaseUrl). The database '
      'was left untouched.';
}

/// 判定一个外来库的 schema 能否被本版本接手（备份恢复 / 合并导入 / 迁移导入在
/// 覆盖或合并之前调用）。`0`（非 drift 库 / 空文件）不归本函数管，交给原有校验。
void checkSupportedSchemaVersion(int userVersion, {String? dbPath}) {
  if (userVersion > 0 && userVersion < kMinSupportedSchemaVersion) {
    throw UnsupportedLegacySchemaException(
      dbVersion: userVersion,
      dbPath: dbPath,
    );
  }
}

/// 从 SQLite 文件头读 `user_version`（偏移 60，4 字节大端）。[header] 不足 64
/// 字节或不是 SQLite 文件头时返回 null。只读文件头，不开连接、不碰 `-wal`。
int? sqliteUserVersionFromHeader(List<int> header) {
  const List<int> magic = <int>[
    0x53, 0x51, 0x4c, 0x69, 0x74, 0x65, 0x20, 0x66, //
    0x6f, 0x72, 0x6d, 0x61, 0x74, 0x20, 0x33, 0x00,
  ];
  if (header.length < 64) return null;
  for (int i = 0; i < magic.length; i++) {
    if (header[i] != magic[i]) return null;
  }
  return (header[60] << 24) |
      (header[61] << 16) |
      (header[62] << 8) |
      header[63];
}

/// Thrown when the database could NOT be opened even after the full WAL/IOERR
/// recovery ladder (checkpoint → DELETE journal → physical sidecar rebuild)
/// ran — i.e. the main `fushi.db` file itself is corrupt, not just a stale
/// `-wal` / `-shm` sidecar. Mirrors [FushiDatabaseDowngradeException]: it is a
/// dedicated, app-recognisable terminal type so the app layer can show an
/// actionable "import a backup / clear data" notice INSTEAD of looping the
/// generic init-error Retry button forever (TODO-905 root cause: a stale
/// sidecar made `PRAGMA journal_mode=WAL` raise SqliteException(1546), and Retry
/// re-ran open against the same untouched bad sidecar = infinite "can't open").
/// BUG-1899：终态失败的两种**根本不同**的成因。此前它们共用一句「likely corrupt,
/// must be restored from a backup or cleared」，把「路径压根打不开」说成了「数据坏了」，
/// 并把用户引向清空数据——而那种情况下磁盘上一个字节都没损坏。
enum FushiDatabaseFailureKind {
  /// 文件在，但内容不是合法的 SQLite（或恢复阶梯已穷尽）。真的坏了：只能恢复备份或清空。
  corrupt,

  /// 根本打不开：父目录不存在、无权限、只读介质、盘断链。
  /// **磁盘上什么都没坏**，让用户去清空数据是有害的误导。
  cannotOpen,

  /// BUG-5076：库所在卷写满了（`SQLITE_FULL` / ENOSPC，或卷探测写不进去）。此时 sqlite
  /// 报的 IOERR / CORRUPT 都可能只是「写不进去」的表象，分不出真坏还是假坏——唯一正确
  /// 的引导是「先腾空间再重试」；让用户恢复备份 / 清空数据会把可能完好的数据删掉。
  insufficientSpace,
}

/// BUG-5076：开库终态失败的**唯一**分类判据（开库 isolate 里恢复阶梯的各层都只调这一处）。
/// 顺序有意义：
///  1. 空间不足优先——`SQLITE_FULL`(13)、带 ENOSPC 的文件系统异常（如侧车快照复制
///     失败），或库目录所在卷探测写不进去（[dbVolumeIsOutOfSpace]）。卷写满时 sqlite
///     报的 IOERR / CORRUPT 都不可信，不能据此判「损坏」；
///  2. 文件不存在 → [FushiDatabaseFailureKind.cannotOpen]（sqlite 在父目录可写时会自己
///     建库，走到终态还不存在只能是路径本身打不开，BUG-1899）；
///  3. 其余才是 [FushiDatabaseFailureKind.corrupt]。
FushiDatabaseFailureKind classifyFushiDatabaseOpenFailure(
  Object cause, {
  required String dbPath,
}) {
  if (_isSqliteFullError(cause) ||
      isOutOfSpaceError(cause) ||
      dbVolumeIsOutOfSpace(p.dirname(dbPath))) {
    return FushiDatabaseFailureKind.insufficientSpace;
  }
  if (!File(dbPath).existsSync()) return FushiDatabaseFailureKind.cannotOpen;
  return FushiDatabaseFailureKind.corrupt;
}

/// 按 [classifyFushiDatabaseOpenFailure] 定 kind 的终态异常；开库路径上所有终态都经它构造。
FushiDatabaseUnrecoverableException _terminalOpenFailure(
  Object cause,
  String dbPath,
) => FushiDatabaseUnrecoverableException(
  dbPath: dbPath,
  cause: cause,
  kind: classifyFushiDatabaseOpenFailure(cause, dbPath: dbPath),
);

class FushiDatabaseUnrecoverableException
    implements Exception, FushiDatabaseOpenRefusal {
  /// Absolute path of the database file that could not be recovered.
  final String dbPath;

  /// The underlying error from the final open attempt (kept for diagnostics).
  final Object cause;

  /// 区分「文件坏了」与「路径打不开」，见 [FushiDatabaseFailureKind]。
  final FushiDatabaseFailureKind kind;

  const FushiDatabaseUnrecoverableException({
    required this.dbPath,
    required this.cause,
    this.kind = FushiDatabaseFailureKind.corrupt,
  });

  @override
  String toString() => switch (kind) {
    FushiDatabaseFailureKind.corrupt =>
      'FushiDatabaseUnrecoverableException: the database file at "$dbPath" '
          'could not be opened even after WAL/sidecar recovery. It is '
          'likely corrupt and must be restored from a backup or cleared. '
          'Cause: $cause',
    FushiDatabaseFailureKind.cannotOpen =>
      'FushiDatabaseUnrecoverableException: the database file at "$dbPath" '
          'could not be opened and does not exist on disk — the folder is '
          'missing, unwritable, or on a disconnected/read-only volume. '
          'Nothing is corrupt; check the data location. Cause: $cause',
    FushiDatabaseFailureKind.insufficientSpace =>
      'FushiDatabaseUnrecoverableException: the database file at "$dbPath" '
          'could not be opened because the storage volume is full. The data '
          'was not deleted; free up space and retry. Do not clear app data. '
          'Cause: $cause',
  };
}

/// SQLite primary result codes that a stale/locked/corrupt `-wal`/`-shm`
/// sidecar surfaces as when opening + switching to WAL after a hard kill:
///   - 10 = `SQLITE_IOERR` family (1546 = `SQLITE_IOERR_SHMOPEN`, SHMMAP, …) —
///     the exact code reported in TODO-905 (Windows mmap-lock residue);
///   - 14 = `SQLITE_CANTOPEN` family (526 = `SQLITE_CANTOPEN_*`) — the same
///     hard-kill residue surfaces here on other OS/state combinations
///     (e.g. a sidecar SQLite can't open/recreate).
/// Both mean "the MAIN db may be fine but a sidecar is the problem". Recovery
/// triggers on either, then PROVES the main db is healthy (read-only open) before
/// touching anything — so a genuinely missing/corrupt/permission-denied main db
/// is NOT mistaken for a sidecar problem (it falls through to unrecoverable).
const int _kSqliteIoErr = 10; // SQLITE_IOERR
const int _kSqliteCorrupt = 11; // SQLITE_CORRUPT
const int _kSqliteFull = 13; // SQLITE_FULL
const int _kSqliteCantOpen = 14; // SQLITE_CANTOPEN
const int _kSqliteNotADb = 26; // SQLITE_NOTADB

bool _isSidecarOpenError(Object e) {
  if (e is! sqlite3.SqliteException) return false;
  final int primary = e.extendedResultCode & 0xFF;
  // IOERR(10) / CANTOPEN(14): the classic hard-kill sidecar residue. NOTADB(26):
  // a non-SQLite-header file — could be a corrupt MAIN db, so it also enters the
  // ladder, where _mainDbIsHealthy() proves whether the main db is fine (recover)
  // or itself bad (terminal). All three are gated by the health probe below, so
  // a corrupt main db is never mistaken for a stale sidecar.
  return primary == _kSqliteIoErr ||
      primary == _kSqliteCantOpen ||
      primary == _kSqliteNotADb;
}

/// BUG-4509：`SQLITE_CORRUPT`(11)——「database disk image is malformed」。它与上面的
/// 侧车类错误**根本不同**：WAL 帧带校验和（坏帧在回放时被丢弃），`-shm` 的 wal-index
/// 头带校验和（不一致就从 `-wal` 重建），所以开库阶段报 CORRUPT 意味着主库页（或校验
/// 通过、内容却坏的 WAL 帧——检查点会把它写进主库）本身坏了。恢复阶梯对它**无事可做**：
/// Layer 1 的 checkpoint 会把坏帧折进主库、Layer 2 删侧车会丢掉手工恢复要用的最后
/// 写入。所以它直接成为终态 [FushiDatabaseUnrecoverableException]（kind=corrupt），
/// 磁盘上什么都不动；此前它原样 rethrow 成裸 [sqlite3.SqliteException]，app 层落进通用
/// 错误屏，「重试」对着同一个坏文件无限循环。
bool _isMainDbCorruptError(Object e) =>
    e is sqlite3.SqliteException &&
    (e.extendedResultCode & 0xFF) == _kSqliteCorrupt;

/// BUG-5076：`SQLITE_FULL`(13)「database or disk is full」。
bool _isSqliteFullError(Object e) =>
    e is sqlite3.SqliteException &&
    (e.extendedResultCode & 0xFF) == _kSqliteFull;

/// 开库时**不进恢复阶梯、直接终态**的错误：主库损坏（CORRUPT，BUG-4509）与卷写满
/// （FULL，BUG-5076）。恢复阶梯对两者都无事可做，且在写满的卷上跑阶梯是有害的。
bool _isTerminalOpenError(Object e) =>
    _isMainDbCorruptError(e) || _isSqliteFullError(e);

/// The 16-byte magic header every SQLite database file starts with
/// ("SQLite format 3\u0000"). See https://www.sqlite.org/fileformat.html .
final List<int> _kSqliteMagic = 'SQLite format 3\u0000'.codeUnits; // 16 bytes

/// Whether the MAIN `fushi.db` file is itself a structurally valid SQLite
/// database, judged ONLY by its file header — deliberately WITHOUT opening a
/// connection (a read-only open of a WAL db still engages the `-wal`/`-shm`
/// sidecar, which is the very thing that is broken here, so it would falsely
/// report a healthy main db as bad). Gates sidecar recovery: we only ever delete
/// `-wal`/`-shm` when the main db's header is intact, so a corrupt/missing main
/// db can never be mistaken for a stale sidecar (it stays unrecoverable instead
/// of triggering a destructive delete).
bool _mainDbHeaderIsValid(String path) {
  final File file = File(path);
  if (!file.existsSync()) return false;
  try {
    final RandomAccessFile raf = file.openSync();
    try {
      if (raf.lengthSync() < _kSqliteMagic.length) return false;
      final List<int> head = raf.readSync(_kSqliteMagic.length);
      for (int i = 0; i < _kSqliteMagic.length; i++) {
        if (head[i] != _kSqliteMagic[i]) return false;
      }
      return true;
    } finally {
      raf.closeSync();
    }
  } catch (_) {
    return false;
  }
}

/// 开库（F8 单次打开）：在**一个**后台 isolate 里一次做完头部校验、侧车恢复阶梯、
/// PRAGMA、版本门槛与失败分类，打开的那条 sqlite 连接原地交给同一 isolate 里的 drift
/// 服务端。调用方 isolate 上没有任何同步 sqlite 调用（BUG-772 那类 UI isolate 上的同步
/// 开库阻塞没有了出现的位置）。
///
/// 结果是有类型的：成功时返回连上该服务端的 [DatabaseConnection]（`connectionData` 是
/// 那个 isolate 的 [DriftIsolate]，[FushiDatabase.backgroundConnection] 直接交出它）；
/// 失败时在 open future 完成之前原样抛出开库 isolate 里定好类型的异常——
/// [FushiDatabaseUnrecoverableException]（kind 由 [classifyFushiDatabaseOpenFailure] 定）、
/// [FushiDatabaseDowngradeException]、[UnsupportedLegacySchemaException]，或恢复阶梯无事
/// 可做的原始错误。不会推迟到第一条查询，也不经 drift 请求通道被包成远端异常。
///
/// 取代此前的「调用方 isolate 同步探测一次 + drift 后台连接再开一次」：两次开库之间
/// 侧车状态会变（BUG-4954：探测过了、后台连接撞上 IOERR_DELETE），于是每发现一种失败
/// 形态就再包一层恢复执行器 / 类型还原拦截器（BUG-4509）。现在同一个文件只开一次，
/// 恢复阶梯在任何连接建立之前于同一 isolate 里串行跑完，这一类失败没有了出现的位置。
///
/// [allowSidecarDelete] 只给主进程：`:popup` 进程撞上侧车错误时退避（终态异常），不与
/// 主进程抢删同一个侧车（TODO-905 D3）。
/// [_openFushiDatabase] 的结果：连接，以及开库 isolate（这条连接的 drift 服务端）退出的
/// 时刻——它退出时 sqlite 连接已经关掉（[FushiDatabase.close] 等它，持着的开库锁随之放掉）。
typedef _OpenedFushiDatabase = ({
  DatabaseConnection connection,
  Future<void> isolateExited,
});

Future<_OpenedFushiDatabase> _openFushiDatabase(
  File dbFile, {
  required bool allowSidecarDelete,
}) async {
  final ReceivePort port = ReceivePort('fushi-db-open');
  // 开库 isolate 退出的通知（成功开库后才挂上；开库失败的路径不等它）。
  final RawReceivePort exitPort = RawReceivePort();
  final Completer<void> exited = Completer<void>();
  exitPort.handler = (Object? _) {
    exitPort.close();
    if (!exited.isCompleted) exited.complete();
  };
  // 回信走共享信封（package:fushi_isolate_reply）：开库成功回 drift 服务端的连接端口，失败回
  // 开库 isolate 里定好类型的原异常对象与栈；isolate 自己崩了 / 没回信就退出（`onError` /
  // `onExit` 挂在同一端口）以 [isolateDeath] 结束。
  final PendingIsolateReplies<SendPort> pending =
      PendingIsolateReplies<SendPort>();
  final ({IsolateRequestId id, Future<SendPort> result}) opened = pending
      .open();
  port.listen((Object? message) {
    if (message is IsolateReply) {
      pending.deliver(message);
    } else {
      pending.failAll(isolateDeath(message, 'fushi.db open isolate'));
    }
  });
  try {
    // 开库 isolate 之后就是这条连接的 drift 服务端，与库同寿（不是按任务起、自己退出的），
    // 所以绑到起它的 isolate 上：所有者退出（`dart test` 每个测试文件一个 isolate、跑完
    // kill）时服务端随之退出，不留下整个 isolate 组（helper_isolate_lifetime_guard_test）。
    // 正常收尾仍是 [FushiDatabase.close] 断开最后一个客户端 → `shutdownAfterLastDisconnect`。
    final Isolate isolate = await spawnOwnedIsolate<_FushiDbOpenRequest>(
      _fushiDbIsolateMain,
      _FushiDbOpenRequest(
        path: dbFile.absolute.path,
        allowSidecarDelete: allowSidecarDelete,
        reply: port.sendPort,
        replyId: opened.id,
        sidecarSnapshotCopy: debugSidecarSnapshotCopyForTesting,
        volumeOutOfSpace: debugDbVolumeOutOfSpaceForTesting,
      ),
      debugName: 'fushi-db ${p.basename(dbFile.path)}',
      onError: port.sendPort,
      onExit: port.sendPort,
    );
    final SendPort connectPort = await opened.result;
    // 开库成功后 isolate 作为服务端一直活到连接关掉（[DriftIsolate.inCurrent] 关完 sqlite
    // 连接才 kill 自己），这时挂上退出监听不会错过。
    isolate.addOnExitListener(exitPort.sendPort);
    final DatabaseConnection connection = await DriftIsolate.fromConnectPort(
      connectPort,
      serialize: false,
    ).connect(singleClientMode: true);
    return (connection: connection, isolateExited: exited.future);
  } on Object {
    exitPort.close();
    rethrow;
  } finally {
    port.close();
  }
}

/// 送进开库 isolate 的全部输入。isolate 看不到调用方 isolate 的全局变量，测试钩子
/// （[debugSidecarSnapshotCopyForTesting] / `debugDbVolumeOutOfSpaceForTesting`）随请求
/// 带过去，在那边原样装上。
final class _FushiDbOpenRequest {
  const _FushiDbOpenRequest({
    required this.path,
    required this.allowSidecarDelete,
    required this.reply,
    required this.replyId,
    required this.sidecarSnapshotCopy,
    required this.volumeOutOfSpace,
  });

  final String path;
  final bool allowSidecarDelete;
  final SendPort reply;

  /// 回信编号（[PendingIsolateReplies.open] 发的）。
  final IsolateRequestId replyId;
  final Future<void> Function(File src, String destPath)? sidecarSnapshotCopy;
  final bool Function(String directory)? volumeOutOfSpace;
}

/// 开库 isolate 的入口：跑恢复阶梯拿到配置好的连接，就地起 drift 服务端交出端口（成功回信的值
/// 是服务端的连接端口）。
/// 服务端在最后一个客户端断开后关闭、isolate 随之结束（与 `createInBackground` 同一
/// 生命周期）；开库失败时只回一条失败，isolate 没有活的端口，自然退出。
Future<void> _fushiDbIsolateMain(_FushiDbOpenRequest request) async {
  debugSidecarSnapshotCopyForTesting = request.sidecarSnapshotCopy;
  debugDbVolumeOutOfSpaceForTesting = request.volumeOutOfSpace;
  final sqlite3.Database db;
  try {
    db = await _openSqliteWithRecovery(
      request.path,
      allowSidecarDelete: request.allowSidecarDelete,
    );
  } catch (e, stack) {
    // 原异常对象过边界；带着发不过去的成员时信封退成保留类型名与原文的 RemoteError。
    IsolateReply.sendError(request.reply, request.replyId, e, stack);
    return;
  }
  final DriftIsolate server = DriftIsolate.inCurrent(
    () => DatabaseConnection(NativeDatabase.opened(db)),
    shutdownAfterLastDisconnect: true,
    killIsolateWhenDone: true,
  );
  IsolateReply.sendValue(request.reply, request.replyId, server.connectPort);
}

/// 恢复阶梯（只在开库 isolate 里跑，见 [_openFushiDatabase]）。Layer 0 是正常路径；只有
/// 侧车类开库错误（硬杀后残留 / 被锁 / 损坏的 `-wal`/`-shm`）才往下走，每一层都用
/// [_throwUnlessRecoverableSidecarError] 同一套判据分流。阶梯在任何连接建立之前串行跑完：
/// 删侧车（Layer 2）时本进程没有别的连接开着这个库。
///
/// Throws [FushiDatabaseUnrecoverableException] when the main DB file itself is
/// corrupt (recovery exhausted) so the app layer can stop the Retry loop.
Future<sqlite3.Database> _openSqliteWithRecovery(
  String path, {
  required bool allowSidecarDelete,
}) async {
  // ── Layer 0 — normal path.
  try {
    return _openConfiguredSqlite(path);
  } catch (e, stack) {
    _throwUnlessRecoverableSidecarError(e, stack, path);
    fushiDebugPrint(
      '[fushi-db] sidecar open error on "$path" '
      '(main db healthy → recovering): $e\n$stack',
    );
  }

  // ── Layer 1 — checkpoint the WAL back into the main DB, then leave WAL mode.
  //    A raw connection that does NOT pre-set WAL can usually still open even
  //    when a stale -shm is poisoned; wal_checkpoint(TRUNCATE) flushes every
  //    already-committed WAL frame into fushi.db (NO DATA LOSS), then
  //    journal_mode=DELETE drops the -wal/-shm cleanly. MUST run before any
  //    physical sidecar delete (Layer 2) so committed-but-uncheckpointed
  //    transactions are preserved.
  try {
    final sqlite3.Database recover = sqlite3.sqlite3.open(path);
    try {
      recover.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      recover.execute('PRAGMA journal_mode=DELETE');
    } finally {
      recover.close();
    }
    fushiDebugPrint(
      '[fushi-db] Layer 1 recovery OK (checkpoint+DELETE) for "$path"',
    );
    return _openConfiguredSqlite(path);
  } catch (e, stack) {
    if (_isTerminalOpenError(e)) throw _terminalOpenFailure(e, path);
    if (!_isSidecarOpenError(e)) rethrow;
    fushiDebugPrint('[fushi-db] Layer 1 still failing on "$path": $e\n$stack');
  }

  // ── Layer 2 — physical sidecar rebuild. Layer 1 could not get a healthy
  //    connection (sidecar too poisoned). Only the MAIN process is allowed to
  //    delete; the :popup process backs off so the two never race.
  if (!allowSidecarDelete) {
    throw _terminalOpenFailure(
      'sidecar open error in a non-main (:popup) process; backing off '
      'so the main process performs sidecar recovery first',
      path,
    );
  }
  await _rebuildSidecar(File(path));
  try {
    return _openConfiguredSqlite(path);
  } catch (e, stack) {
    if (_isTerminalOpenError(e)) throw _terminalOpenFailure(e, path);
    if (!_isSidecarOpenError(e)) rethrow;
    // ── Layer 3 — sidecar gone yet still failing ⇒ the main fushi.db is
    //    corrupt after all. Terminal: hand the app a recognisable type so it can
    //    stop the Retry loop and offer restore/clear instead of looping.
    fushiDebugPrint(
      '[fushi-db] Layer 2 rebuild failed, DB unrecoverable: $e\n$stack',
    );
    throw _terminalOpenFailure(e, path);
  }
}

/// 开一条配置好、可交给 drift 的连接：PRAGMA 齐（[_applyOpenPragmas]）、版本在本 app
/// 能接的范围内、schema 页读得通。任何一步失败都先关掉这条连接再抛，阶梯的下一层不会
/// 撞上本进程自己留着的句柄。
sqlite3.Database _openConfiguredSqlite(String path) {
  final sqlite3.Database db = sqlite3.sqlite3.open(path);
  try {
    _applyOpenPragmas(db);
    _checkOpenedSchemaVersion(db, path);
    // 读一遍 sqlite_master：主库 schema 页坏了（SQLITE_CORRUPT，BUG-4509）在开库这一步
    // 就按类型报出来，而不是等迁移 / 第一条查询撞上。
    db.select('SELECT count(*) FROM sqlite_master');
    return db;
  } catch (_) {
    db.close();
    rethrow;
  }
}

/// 版本门槛：库比本 app 新（降级）或比最低可升级版本老，都在开库这一步按类型拒绝，
/// 库文件不做任何迁移（迁移钩子里的同样判断保留为兜底）。
void _checkOpenedSchemaVersion(CommonDatabase db, String path) {
  final int version = db.userVersion;
  if (version > kFushiDbSchemaVersion) {
    throw FushiDatabaseDowngradeException(
      dbVersion: version,
      appSchemaVersion: kFushiDbSchemaVersion,
    );
  }
  checkSupportedSchemaVersion(version, dbPath: path);
}

/// 开库 isolate 里每次打开连接（[_openConfiguredSqlite]）都跑同一组 PRAGMA。
void _applyOpenPragmas(CommonDatabase db) {
  // BUG-772：busy 超时前置，让下面的 journal_mode=WAL 切换本身也受 5s busy 超时
  // 约束——视频硬崩留脏 -wal/-shm 时，WAL 切换可能因锁争用长阻塞（开库已整体移到
  // 后台 isolate，不再阻塞 UI，但开库 future 仍不能无限等）。
  // BUG-4241：不用 SQLite 内置的 busy_timeout pragma——它按调用次数算超时，Linux 上 VM
  // profiler 的 SIGPROF 打断每次睡眠，5s 实际只剩几十毫秒；改装按墙钟计时的 handler。
  installWallClockBusyTimeout(db);
  db.execute('PRAGMA journal_mode=WAL');
  // WAL + NORMAL：提交只追加 `-wal`、不等落盘，检查点才 fsync；默认的 FULL 每次提交都
  // fsync 一次，逐条提交的写入（下载进度、偏好、合集成员）时间几乎全花在等盘上。
  // 断电语义：app 崩溃 / 被杀不丢任何已提交的事务（内容已在系统缓存里）；断电或系统崩溃
  // 可能丢掉最近若干次提交，库回到更早的一个一致状态，不会损坏、也不会只剩半个事务。
  // 提交之后要做库外不可重做的事（删文件等）的地方，先调
  // [FushiDatabase.flushCommitsToDisk]。产品代码里只有这一处设 synchronous。
  db.execute('PRAGMA synchronous=NORMAL');
  db.execute('PRAGMA foreign_keys = ON');
  // 「检查数据库」修乱码行用的自定义函数（见 sql_functions.dart）。连接开在开库
  // isolate 里、drift 服务端也在那里，函数体在那个 isolate 执行。
  registerFushiSqlFunctions(db);
}

/// 仅供测试：替换 Layer 2 快照的文件复制（BUG-5076）。测试里无法真把卷写满，用它让
/// 快照复制像 ENOSPC 那样写了半截后失败，验证「快照失败 → 清半截快照、不删侧车」。
/// 生产代码从不设置它。开库在后台 isolate 里跑：调用方设的值随开库请求带过去。
Future<void> Function(File src, String destPath)?
debugSidecarSnapshotCopyForTesting;

/// 开库错误分流（恢复阶梯各层共用一套判据）：
///  - 主库自身损坏（CORRUPT）→ 终态，不进恢复阶梯、不碰任何文件（见
///    [_isMainDbCorruptError]）；
///  - 不是侧车类错误 → 恢复阶梯无事可做，原样抛出；
///  - 侧车类错误但主库文件头不合法 → 主库坏了 / 根本打不开，终态，绝不删侧车；
///  - 侧车类错误但库所在卷已写满 → 终态（BUG-5076），不进阶梯：写满时扩 `-shm` 报的
///    IOERR 不是侧车坏了，阶梯的检查点写不进去、快照复制不了，删掉的 `-wal` 却是已提交
///    事务的唯一副本；
///  - 其余（侧车类且主库头完好、卷有空间）正常返回，由调用方进恢复阶梯。
/// 终态的 kind 一律由 [classifyFushiDatabaseOpenFailure] 定。
void _throwUnlessRecoverableSidecarError(
  Object e,
  StackTrace stack,
  String path,
) {
  if (_isTerminalOpenError(e)) throw _terminalOpenFailure(e, path);
  if (!_isSidecarOpenError(e)) Error.throwWithStackTrace(e, stack);
  // The error class is ambiguous (a corrupt MAIN db can also raise
  // CANTOPEN/NOTADB): only recover if the main db's header is a valid SQLite
  // file. Otherwise it is a corrupt/missing main db → terminal, do NOT delete
  // any sidecar. BUG-1899：文件不存在（连创建都失败）是路径问题不是损坏——这一分辨
  // 与 BUG-5076 的空间判据一起收在 [classifyFushiDatabaseOpenFailure]。
  if (!_mainDbHeaderIsValid(path) || dbVolumeIsOutOfSpace(p.dirname(path))) {
    throw _terminalOpenFailure(e, path);
  }
}

/// Layer 2 helper: snapshot then physically remove the stale `-wal` / `-shm`
/// sidecars so SQLite rebuilds them from a clean `fushi.db`.
///
/// 🔴 Data-safety invariant (TODO-905 red line): this NEVER touches the main
/// `.db` file — it only deletes the `$path-wal` / `$path-shm` suffixes. A
/// `.corrupt-bak` snapshot of the main DB + each sidecar is taken first (mirrors
/// backup_service's `.pre-restore.bak`) so a user can hand-recover the last
/// un-checkpointed writes if needed.
///
/// Exact names produced (the whitelist in [databaseSnapshotMainFileName] must
/// match these verbatim): `fushi.db.corrupt-bak-<stamp>.db`,
/// `fushi.db.corrupt-bak-<stamp>.db-wal`, `fushi.db.corrupt-bak-<stamp>.db-shm`
/// — the copied file's own extension is appended AFTER the stamp, so a snapshot
/// never ends in a bare `-wal` / `-shm`.
Future<void> _rebuildSidecar(File dbFile) async {
  final String path = dbFile.path;
  final File wal = File('$path-wal');
  final File shm = File('$path-shm');

  // Snapshot the main DB + sidecars before deleting anything (D1: 数据安全兜底).
  //
  // BUG-5076：快照是删侧车的**前提**，不是可选项。`-wal` 里是已提交、未检查点的事务
  // 的唯一副本；此前快照失败只记一行 debugPrint 就照删，卷写满（快照恰恰因 ENOSPC
  // 失败）时等于无备份删掉最后的写入。现在任一快照失败就清掉本次已写的半截快照、
  // 以终态异常停下，侧车与主库原样不动。
  final String stamp = DateTime.now().millisecondsSinceEpoch.toString();
  final List<File> written = <File>[];
  Future<void> snapshot(File src, String suffix) async {
    if (!await src.exists()) return;
    final File dest = File('$path.corrupt-bak-$stamp$suffix');
    written.add(dest);
    final Future<void> Function(File src, String destPath)? copyOverride =
        debugSidecarSnapshotCopyForTesting;
    if (copyOverride != null) {
      await copyOverride(src, dest.path);
    } else {
      await src.copy(dest.path);
    }
  }

  try {
    await snapshot(dbFile, '.db');
    await snapshot(wal, '.db-wal');
    await snapshot(shm, '.db-shm');
  } on FileSystemException catch (e) {
    for (final File f in written) {
      try {
        if (await f.exists()) await f.delete();
      } on FileSystemException catch (cleanupError) {
        fushiDebugPrint(
          '[fushi-db] could not remove partial snapshot "${f.path}": '
          '$cleanupError',
        );
      }
    }
    fushiDebugPrint(
      '[fushi-db] Layer 2 aborted: snapshot failed, sidecars NOT deleted: $e',
    );
    throw _terminalOpenFailure(e, path);
  }

  // Delete ONLY the sidecar PATHS; the main .db is left byte-for-byte intact.
  // Handles either a normal sidecar file OR a stray directory occupying the
  // path (a hard kill can leave the path unusable as a file — the cause of the
  // CANTOPEN); both are removed so SQLite can recreate a clean sidecar.
  Future<void> deleteSidecar(String sidecarPath) async {
    final FileSystemEntityType type = await FileSystemEntity.type(sidecarPath);
    if (type == FileSystemEntityType.file) {
      await File(sidecarPath).delete();
    } else if (type == FileSystemEntityType.directory) {
      await Directory(sidecarPath).delete(recursive: true);
    }
  }

  await deleteSidecar('$path-wal');
  await deleteSidecar('$path-shm');
  fushiDebugPrint(
    '[fushi-db] Layer 2: deleted stale -wal/-shm for "$path" '
    '(main .db untouched, .corrupt-bak-$stamp snapshot kept)',
  );
}

/// 主库在 support 根下的文件名。唯一真相源：除了 [_openDb] 自身，app 层判定「这台机器
/// 上是否已经有一个跑过的安装」时也要认这个文件（见 `AppPaths` 的默认 documents
/// 布局判据），故抽成导出常量而不是各处重复字面量。
const String fushiDatabaseFileName = 'fushi.db';

/// 主库在数据库目录 [dbDirectory] 下的路径（[_openDb] 打开的就是它）。宿主要读主库文件本身
/// （备份指纹等）时经这里取，不在各处自己拼文件名。
String fushiDatabasePathIn(String dbDirectory) =>
    p.join(dbDirectory, fushiDatabaseFileName);

/// 旧主库文件名（Fushi 改名前的 Hibiki 时代）。本版本不再改名迁移它：[_openDb] 发现
/// 目录里只有它时抛 [UnsupportedLegacySchemaException]（见
/// [_rejectPreRenameDatabase]）。app 层「本机是否已有安装」的判据也要兼看它，
/// 否则老安装会被当成全新安装、换到别的数据根上建空库；存储页仍按它识别改名前
/// 留下的快照残留（`hibiki.db.bak.v*` 等）供用户清理。
const String legacyHibikiDatabaseFileName = 'hibiki.db';

/// 主库**快照残留**的识别口径（BUG-1870；存储页「数据库备份快照」条目与
/// [deleteDatabaseSnapshotFiles] 共用，展示什么就删什么）。
///
/// 判据是**两层**，缺一层就会误删活数据：
///
/// **层 (a) 形态白名单（本函数）** —— 只认代码**真的产过**的「整文件副本」命名，
/// 逐条列举，不做「不在排除表里就算残留」的黑名单推断：
///
/// - [_rebuildSidecar] 的崩溃恢复快照：`<主库名>.corrupt-bak-<毫秒戳>.db`
///   / `.db-wal` / `.db-shm`（副本名以 `.db*` 结尾，不是 `-wal`/`-shm`）；
/// - 旧版降级救援副本（`from > to` 的销毁式分支早已删除，只在老用户盘上留着）：
///   `<主库名>[-wal|-shm].bak.v<旧schema>.<毫秒戳>`；
/// - `backup_service` 的导入前快照：`<主库名>.pre-restore.bak`
///   / `<主库名>.pre-merge.bak`；覆盖导入成功后保留的覆盖前快照
///   [databasePreOverwriteSnapshotFileName]（没有持有它的恢复流程，可随时删）。
/// - 「检查数据库」动手前的备份：`<主库名>.check-bak-<毫秒戳>.db`
///   （[databaseCheckBackupFileName]）。
///
/// 黑名单在这里是**危险**的：`backup_service` 把一整族**活控制文件**放在同一个
/// support 根、且同样以主库名开头 —— `fushi.db.sync-preserve.json`（待恢复标记）、
/// `fushi.db.merge-preserve.json`、`fushi.db.merge-src[-wal|-shm]`、
/// `fushi.db.merge-preview-src`。它们不是副本，删掉会让 `recoverPendingRestore`
/// 在下次启动时静默 `return`，用户的 LAN 配对 / 同步基线 / 被排除的 settings、
/// profiles 层永久丢失。白名单让「新加一个控制文件」默认安全（不认识 ⇒ 不碰），
/// 黑名单则默认危险（忘了补一行 ⇒ 可删）。
///
/// **层 (b) 所有权门控（[isDeletableDatabaseSnapshot]）** —— 形态命中也未必是
/// 残留：`pre-restore.bak` 由 `sync-preserve.json` 持有、`pre-merge.bak` 由
/// `merge-preserve.json` 持有。恢复流程半途失败时**两个文件都会被刻意保留**，
/// 下次启动靠它们补完（见 `backup_service.recoverPendingRestore`）。只要 sidecar
/// 还在，被它拥有的副本就是活的恢复输入，不得列出、不得删除；sidecar 不在时它
/// 才是孤儿。「能不能删」因此由「有没有活的恢复流程指向它」这个真实关系决定，
/// 而不是由文件名碰巧不在某个排除表里决定。
///
/// 活库本体与 `-wal` / `-shm` / `-journal` 侧车形态上就不在白名单里，结构上永远
/// 不可能命中（改名前的活库 `hibiki.db` 同样不命中——它会被 [_openDb] 拒绝打开，
/// 绝不能被当成残留删掉）。
bool isDatabaseSnapshotFileName(final String name) =>
    databaseSnapshotMainFileName(name) != null;

/// 崩溃恢复快照后缀（[_rebuildSidecar]：`.corrupt-bak-<stamp>` + 被复制文件的
/// `.db` / `.db-wal` / `.db-shm`）。
final RegExp _kCorruptBakSuffix = RegExp(
  r'^\.corrupt-bak-\d+\.db(-wal|-shm)?$',
);

/// 「检查数据库」动手前的整库备份后缀（`.check-bak-<毫秒戳>.db`，`VACUUM INTO`
/// 产出的单文件，没有侧车）。产出方用 [databaseCheckBackupFileName]，与这里同源。
final RegExp _kCheckBakSuffix = RegExp(r'^\.check-bak-\d+\.db$');

/// 「检查数据库」备份文件名：`<主库名>.check-bak-<毫秒戳>.db`。命中快照白名单，
/// 存储页「数据库备份快照」条目会列出它、可一键删除。
String databaseCheckBackupFileName(final int stampMs) =>
    '$fushiDatabaseFileName.check-bak-$stampMs.db';

/// [name] 是否「检查数据库」产出的备份（只认 [fushiDatabaseFileName] 名下的）。
bool isDatabaseCheckBackupFileName(final String name) =>
    name.startsWith(fushiDatabaseFileName) &&
    _kCheckBakSuffix.hasMatch(name.substring(fushiDatabaseFileName.length));

/// 旧降级救援副本后缀（`.bak.v<旧schema>.<毫秒戳>`）。
final RegExp _kLegacyDowngradeBakSuffix = RegExp(r'^\.bak\.v\d+\.\d+$');

/// `backup_service` 导入前快照的后缀（只挂主库名，不挂侧车名）。
const List<String> _kImportBakSuffixes = <String>[
  '.pre-restore.bak',
  '.pre-merge.bak',
  _kPreOverwriteSnapshotSuffix,
];

const String _kPreOverwriteSnapshotSuffix = '.pre-overwrite.bak';

/// 覆盖导入**成功后**保留的「覆盖前」整库快照（BUG-4701）：覆盖导入动手前的
/// `pre-restore.bak` 在成功后改名成它，只留最近一份（下一次覆盖导入成功时替换）。
/// 存储页「数据库备份快照」条目列出它、可删；备份页「从覆盖导入前的快照恢复书库」
/// 从它只补缺合并书库行。不在 [_kSnapshotOwnerSidecar] 里——没有任何启动恢复流程
/// 依赖它，删掉只是放弃这次恢复机会。
const String databasePreOverwriteSnapshotFileName =
    '$fushiDatabaseFileName$_kPreOverwriteSnapshotSuffix';

/// 覆盖导入动手前的整库快照 `<主库名>.pre-restore.bak`（`backup_service`；成功后改名成
/// [databasePreOverwriteSnapshotFileName]，半途失败时留着给启动恢复用）。
const String databasePreRestoreSnapshotFileName =
    '$fushiDatabaseFileName.pre-restore.bak';

/// 合并导入动手前的整库快照 `<主库名>.pre-merge.bak`。
const String databasePreMergeSnapshotFileName =
    '$fushiDatabaseFileName.pre-merge.bak';

/// 覆盖导入的待恢复标记 `<主库名>.sync-preserve.json`（先于破坏性覆盖写下，启动恢复
/// 读它重放本机的同步配置；持有 [databasePreRestoreSnapshotFileName]）。
const String databaseRestorePendingMarkerFileName =
    '$fushiDatabaseFileName.sync-preserve.json';

/// 合并导入的待清理标记 `<主库名>.merge-preserve.json`（持有
/// [databasePreMergeSnapshotFileName]）。
const String databaseMergePendingMarkerFileName =
    '$fushiDatabaseFileName.merge-preserve.json';

/// 层 (b) 的所有权表：**快照文件名 → 持有它的恢复流程标记文件名**。产出方是
/// `backup_service`（`recoverPendingRestore` / `recoverMergeRestore` 成对删除），两边
/// 用的是上面同一组名字常量。
const Map<String, String> _kSnapshotOwnerSidecar = <String, String>{
  databasePreRestoreSnapshotFileName: databaseRestorePendingMarkerFileName,
  databasePreMergeSnapshotFileName: databaseMergePendingMarkerFileName,
};

/// 层 (a)：[name] 命中快照白名单时返回它所属的主库名（[fushiDatabaseFileName] 或
/// [legacyHibikiDatabaseFileName]），否则返回 null。存储页用它给聚合条目起
/// 「实际命中的是哪个库名」的标题，形态判定因此只有这一份实现。
String? databaseSnapshotMainFileName(final String name) {
  for (final String db in const <String>[
    fushiDatabaseFileName,
    legacyHibikiDatabaseFileName,
  ]) {
    if (!name.startsWith(db)) continue;
    // 旧降级救援把活库的 `-wal` / `-shm` 也整份复制过，所以词干允许带侧车后缀；
    // 长的先试，否则 `hibiki.db-wal.bak.v20.1` 会先被裸库名截走。
    for (final String stem in <String>['$db-wal', '$db-shm', db]) {
      if (!name.startsWith(stem)) continue;
      final String rest = name.substring(stem.length);
      if (_kLegacyDowngradeBakSuffix.hasMatch(rest)) return db;
      if (stem == db &&
          (_kCorruptBakSuffix.hasMatch(rest) ||
              _kCheckBakSuffix.hasMatch(rest) ||
              _kImportBakSuffixes.contains(rest))) {
        return db;
      }
      break;
    }
    return null;
  }
  return null;
}

/// 层 (b)：返回**可能**持有 [name] 的恢复流程标记文件名；null = 没有任何流程会
/// 持有它（形态上就是纯残留副本）。
String? databaseSnapshotOwnerFileName(final String name) =>
    _kSnapshotOwnerSidecar[name];

/// 「这个文件现在可以列出/删除吗」的**唯一**对外判据：形态命中白名单，且没有活
/// 的恢复流程持有它。[siblingFileNames] 是该文件所在目录的直接子项名集合
/// （存储页在扫描 isolate 里已经有这份清单，无需二次 IO）。
bool isDeletableDatabaseSnapshot(
  final String name,
  final Set<String> siblingFileNames,
) {
  if (!isDatabaseSnapshotFileName(name)) return false;
  final String? owner = databaseSnapshotOwnerFileName(name);
  return owner == null || !siblingFileNames.contains(owner);
}

/// [supportRoot] **直接**子层里可删的主库快照残留（同步、不递归、不追 symlink；
/// 存储页在扫描 isolate 里调用）。所有权门控的兄弟名集合取自同一次 listSync，
/// 所以「列出」与「删除」看到的是同一个目录快照。
List<File> listDatabaseSnapshotFiles(final Directory supportRoot) {
  if (!supportRoot.existsSync()) return const <File>[];
  final List<FileSystemEntity> children = supportRoot.listSync(
    followLinks: false,
  );
  final Set<String> names = <String>{
    for (final FileSystemEntity e in children) p.basename(e.path),
  };
  return <File>[
    for (final FileSystemEntity e in children)
      if (e is File && isDeletableDatabaseSnapshot(p.basename(e.path), names))
        e,
  ];
}

/// [deleteDatabaseSnapshotFiles] 的结果。删除是**逐文件容错**的：Windows 上
/// Defender / 索引器临时占住某个副本是常态，一个失败就整批中止会让用户点了删除
/// 却几十个文件一个没少。
class DatabaseSnapshotDeletionResult {
  const DatabaseSnapshotDeletionResult({
    required this.deleted,
    required this.failures,
  });

  /// 已删除的绝对路径。
  final List<String> deleted;

  /// 删不掉的：路径 → 失败原因（原样带给 UI 提示，不吞）。
  final Map<String, String> failures;

  bool get hasFailures => failures.isNotEmpty;
}

/// 删除 [supportRoot] 下全部可删的主库快照残留。识别口径与
/// [listDatabaseSnapshotFiles] 同源（含所有权门控），故活库/侧车/待恢复副本结构
/// 上不可能被删到。单个文件删不掉不中止整批：收集失败原因后继续删剩下的。
Future<DatabaseSnapshotDeletionResult> deleteDatabaseSnapshotFiles(
  final Directory supportRoot,
) async {
  final List<String> deleted = <String>[];
  final Map<String, String> failures = <String, String>{};
  for (final File f in listDatabaseSnapshotFiles(supportRoot)) {
    try {
      await f.delete();
      deleted.add(f.path);
    } on FileSystemException catch (e) {
      failures[f.path] = e.osError?.message ?? e.message;
    }
  }
  return DatabaseSnapshotDeletionResult(deleted: deleted, failures: failures);
}

/// 改名前的 Hibiki 安装只有 `hibiki.db`：它的 schema 必然低于
/// [kMinSupportedSchemaVersion]（改名迁移与库内改写阶梯都已从本版本删除），所以
/// 不再改名，而是在**打开任何连接之前**拒绝：`fushi.db` 不存在且 `hibiki.db`
/// 存在时抛 [UnsupportedLegacySchemaException]。绝不能放行到 [_openFushiDatabase]——
/// 那会在旁边建一个空 `fushi.db`，用户看到的是「数据全没了」，下一次启动连这条
/// 判据都不再命中（`fushi.db` 已存在）。
///
/// 回滚日志（[RestorePointStore.hasPendingRollback]）在的目录是改名之后的目录：回滚崩在
/// 「活库已挪进回滚前还原点、快照还没复制回来」那一步时 `fushi.db` 暂时不在，紧接着的
/// [RestorePointStore.recoverPendingRollback] 会把它换回来，不能当成「只有旧库」拒掉。
Future<void> _rejectPreRenameDatabase(String dbDirectory) async {
  final File newDb = File(fushiDatabasePathIn(dbDirectory));
  final File oldDb = File(p.join(dbDirectory, legacyHibikiDatabaseFileName));
  if (await newDb.exists() || !await oldDb.exists()) return;
  if (RestorePointStore(dbDirectory).hasPendingRollback) return;
  throw UnsupportedLegacySchemaException(dbVersion: null, dbPath: oldDb.path);
}

/// 迁移钩子里抛的开库拒绝（[FushiDatabaseOpenRefusal]，如 v183 的 `V183UpgradeRefusal`）
/// 是 app 层**按类型分派**的契约：各自对应一块专屏 / 一句提示。
///
/// 开库 isolate 里定好类型的失败（降级、低于最低版本、主库坏了）在 open future 完成之前
/// 就原样抛出（[_openFushiDatabase]），不经这里。但迁移钩子在**调用方** isolate 里跑：
/// drift 服务端在开库 isolate 里调 `beforeOpen` / 迁移时经请求通道回调调用方，钩子抛的
/// 异常绕一圈回来，到调用方手里已被包成（可能多层）[DriftRemoteException]——
/// `on PreUpgradeSnapshotNoSpaceException` 永远接不住，用户只看到通用错误屏和一个无效的
/// 「重试」。这里在开库这一步把开库拒绝原样还原；别的远端异常不动。
class _TypedOpenErrorInterceptor extends QueryInterceptor {
  @override
  Future<bool> ensureOpen(
    QueryExecutor executor,
    QueryExecutorUser user,
  ) async {
    try {
      return await executor.ensureOpen(user);
    } on DriftRemoteException catch (e, stack) {
      final (Object cause, StackTrace causeStack) = unwrapDriftRemote(e, stack);
      if (cause is FushiDatabaseOpenRefusal) {
        Error.throwWithStackTrace(cause, causeStack);
      }
      rethrow;
    }
  }
}

LazyDatabase _openDb(
  String dbDirectory, {
  bool isMainProcess = true,
  _OpenedConnectionRef? ref,
}) {
  return LazyDatabase(() async {
    await _rejectPreRenameDatabase(dbDirectory);
    // 上次「恢复更新前的数据」崩在中途 / 有 v183 时期的旧快照：持升级锁补完、收编（换回来的库
    // 要在任何连接之前就位）。只有主进程动文件；别的进程（`:popup`）见到回滚日志就拒绝开库——
    // 活库这时可能正躺在回滚前还原点里，在原处开库会建一个空库。
    if (isMainProcess) {
      await RestorePointStore(dbDirectory).settleBeforeOpen();
    }
    // 活连接整个寿命持开库共享锁（`database_swap.dart`）：换库流程据此知道还有谁开着库；
    // 别的进程正在换库时这里被拒，不在被换走的文件上开库。
    final DatabaseOpenLock openLock = DatabaseOpenLock.acquireShared(
      dbDirectory,
    );
    final _OpenedFushiDatabase opened;
    try {
      opened = await _openFushiDatabase(
        File(fushiDatabasePathIn(dbDirectory)),
        allowSidecarDelete: isMainProcess,
      );
    } on Object {
      openLock.release();
      rethrow;
    }
    final Future<void> released = opened.isolateExited.whenComplete(
      openLock.release,
    );
    ref?.connection = opened.connection;
    ref?.closed = released;
    return opened.connection.interceptWith(_TypedOpenErrorInterceptor());
  });
}

/// 能发给别的 isolate 的库连接（[FushiDatabase.backgroundConnection] 产出，可跨
/// isolate 发送）：drift 的连接端口 + 原连接的只读门归属 + 原库的开库上下文与受管根表。别的 isolate 上接同一个库
/// 只有 [open] 这一条路——新连接的只读门继承原连接，不由接的一方另说。
final class FushiSharedConnection {
  const FushiSharedConnection._(
    this._isolate,
    this._readonly,
    this._hostContext,
    this._storageRoots,
    this._dbFilePath,
  );

  final DriftIsolate _isolate;
  final StorageReadonlyLink _readonly;

  /// 原库的开库上下文（对端开库时原样带上）。
  final DatabaseHostContext _hostContext;

  /// 原 isolate 登记的受管根表（没登记时 null）。
  final StorageRootTable? _storageRoots;
  final String? _dbFilePath;

  /// 在当前 isolate 上接上这个库（用完 `close()`）。带着受管根表时先登记进本 isolate 的
  /// `rootRegistry`，开库后绑定库里定义的根（来源根、下载根偏好）——与开库进程同一套
  /// 装配，本 isolate 里读写路径列不会因没登记而抛 [StateError]。绑定随这条连接关闭解除。
  Future<FushiDatabase> open() async {
    final StorageRootTable? roots = _storageRoots;
    if (roots != null) rootRegistry.registerRoots(roots);
    final FushiDatabase db = FushiDatabase._sharedWith(
      await _isolate.connect(),
      _hostContext,
      DatabaseBackgroundWork(),
      StorageWriteGate.linked(_readonly),
      _dbFilePath,
    );
    if (roots != null) db._rootsBinding = await bindDatabaseDefinedRoots(db);
    return db;
  }
}

/// [_openDb] 连上的开库 isolate 连接，供 [FushiDatabase.backgroundConnection] 取出该
/// isolate 的 [DriftIsolate]。开库是惰性的：首个查询之前为 null。
final class _OpenedConnectionRef {
  DatabaseConnection? connection;

  /// 开库 isolate 退出、开库锁已放的时刻（[FushiDatabase.close] 等它）；没开过时为 null。
  Future<void>? closed;
}

/// Opens an arbitrary `.db` FILE (not a directory). Used by the backup MERGE
/// import (TODO-888) to migrate an extracted backup DB up to the current schema
/// before ATTACHing it to the live DB. Same single background open as [_openDb].
LazyDatabase _openDbFile(String dbFilePath, {bool isMainProcess = true}) {
  return LazyDatabase(() async {
    final _OpenedFushiDatabase opened = await _openFushiDatabase(
      File(dbFilePath),
      allowSidecarDelete: isMainProcess,
    );
    return opened.connection.interceptWith(_TypedOpenErrorInterceptor());
  });
}

/// LWW-element-set 合并结果：[present]=名→加入戳（当前生效标签），[tombstones]=名→移除
/// 戳（移除胜出、需保留墓碑防复活的标签）。
class _MergedTagState {
  const _MergedTagState(this.present, this.tombstones);
  final Map<String, int> present;
  final Map<String, int> tombstones;
}

/// LWW-element-set 逐名裁决：并集两端 add 时钟与墓碑时钟（各自按 [newerSyncStamp] 取新），
/// 某标签名 add 严格新于移除（[compareSyncStamps]）⇒ present，否则 removed（含相等——
/// remove-wins on tie，确定性）。present 名清其墓碑（add 戳已持久，未来第三端旧移除仍会
/// 被 add 戳压过），removed 名保留墓碑防复活。
///
/// 毒戳纪律（BUG-3367）由这里持有：超出未来余量的戳按 0 比、落成 0（成对时钟的落地
/// 口径，理由见 [mergeSyncClockStamps]）。对端带来的未来戳墓碑压不住本机真实的加入，
/// 本机已存的毒戳也会被下一次正常的加入 / 移除盖掉；在线同步与备份合并都经这里落地。
_MergedTagState _mergeTagClocks(
  Map<String, int> localAdded,
  Map<String, int> remoteAdded,
  Map<String, int> localTomb,
  Map<String, int> remoteTomb, {
  required int nowMs,
}) {
  final Map<String, int> present = <String, int>{};
  final Map<String, int> tombstones = <String, int>{};
  for (final String name in <String>{
    ...localAdded.keys,
    ...remoteAdded.keys,
    ...localTomb.keys,
    ...remoteTomb.keys,
  }) {
    // 先按原始戳裁决（毒戳要以 0 参与比较），胜者落地时毒戳落成 0。
    final int? a = newerSyncStamp(
      localAdded[name],
      remoteAdded[name],
      nowMs: nowMs,
    );
    final int? r = newerSyncStamp(
      localTomb[name],
      remoteTomb[name],
      nowMs: nowMs,
    );
    if (a != null && (r == null || compareSyncStamps(a, r, nowMs: nowMs) > 0)) {
      present[name] = trustedStoredSyncStamp(a, nowMs: nowMs);
    } else if (r != null) {
      tombstones[name] = trustedStoredSyncStamp(r, nowMs: nowMs);
    }
  }
  return _MergedTagState(present, tombstones);
}

void _requireOneVideoMetadataOwner({
  int? workId,
  int? seasonId,
  int? episodeId,
  String? personKey,
  String? characterKey,
}) {
  final int count = <Object?>[
    workId,
    seasonId,
    episodeId,
    personKey,
    characterKey,
  ].where((Object? value) => value != null).length;
  if (count != 1) {
    throw ContractError('exactly one video metadata owner is required');
  }
}

/// 主库。
///
/// `base`：库外只能继承（测试替身靠覆写领域方法注入故障 / 计数），不能 `implements` 出一份
/// 不经本类构造的「数据库」；子类自己也得是 `base` / `final` / `sealed`。事务入口
/// [transaction] 是 `@nonVirtual`：交给它的 action（进度仓的落库闭包等）只由 drift 的事务
/// 实现跑，子类覆写它把 action 截留下来是分析错误（BUG-5905 复审）。
@DriftDatabase(
  tables: [
    MediaOpenHistory,
    AnkiMappings,
    SearchHistoryItems,
    Audiobooks,
    AudioCues,
    SrtBooks,
    ReaderPositions,
    Bookmarks,
    ReadingStatistics,
    ReadingHourlyLogs,
    Preferences,
    DictionaryMetadata,
    RemoteDictionaryMetadata,
    DictionaryHistory,
    EpubBooks,
    BookTags,
    TagAssignments,
    Profiles,
    ProfileSettings,
    MediaTypeProfiles,
    BookProfiles,
    LanguageProfiles,
    SyncBaselines,
    VideoBooks,
    VideoWatchStatistics,
    VideoHourlyLogs,
    FavoriteWords,
    FavoriteSentences,
    MiningStatistics,
    MinedSentences,
    MinedGlossaries,
    MinedGlossaryStyles,
    MinedGlossaryStyleRefs,
    MediaSources,
    MusicAutoSourceDismissals,
    Series,
    ShelfEntries,
    MediaCollections,
    MediaCollectionItems,
    CollectionMemberTombstones,
    CollectionBookAliases,
    FushiPairedPeers,
    BookTombstones,
    LookupMiningCounters,
    StatisticsTombstones,
    BookTagMembershipTombstones,
    BookCustomCss,
    MangaReaderOverrides,
    SyncDeletionTombstones,
    RevealedImages,
    ActivityEvents,
    ClipboardHistory,
    VideoScrapeMeta,
    CollectionScrapeMeta,
    MediaTrackingMappings,
    MediaTrackingOutbox,
    MediaTrackingSuggestions,
    MediaTrackingIgnored,
    MediaTrackingActivity,
    MediaTrackingRemoteEpisodes,
    Galgames,
    GalgameSources,
    GalgameSessions,
    MangaExtensionStores,
    MangaExtensions,
    MangaOnlineSources,
    MangaSourcePreferences,
    MangaTrustedSigners,
    CollectionRelations,
    MediaImages,
    ItemScrapeMeta,
    ItemImages,
    VideoMetadataWorks,
    VideoMetadataSeasons,
    VideoMetadataEpisodes,
    VideoMetadataPeople,
    VideoMetadataCharacters,
    VideoMetadataProviderIdentities,
    VideoMetadataRawSnapshots,
    VideoMetadataTerms,
    VideoMetadataWorkTerms,
    VideoMetadataCredits,
    VideoMetadataImages,
    VideoMetadataExtras,
    VideoSourceScrapeSettings,
    VideoSourceScrapeRuns,
    VideoSidecarArtifacts,
    VideoDownloadJobs,
    VideoDownloadJobFiles,
    VideoDownloadJobSubtitles,
    VideoDownloadSubscriptions,
    VideoDownloadSubscriptionItems,
    MangaChapterStates,
    StudySegmentTombstones,
    StudySegments,
    WebMineQueue,
    VideoFileSpecs,
    UpdateFeedEntries,
    MangaDownloadJobs,
    AnidbFileIdentities,
    VideoEpisodeBindingOverrides,
    VideoDirectorySeasons,
    VideoCollectionSectionOverrides,
    PendingMineQueue,
    VideoSubtitleGlossaries,
    VideoSubtitleTextOverrides,
    MediaPrivacyFlags,
    MediaNsfwFlags,
    MediaLockedFlags,
    MediaLockCredentials,
    LibraryOrganizeRuns,
    LibraryOrganizeChanges,
    WebBrowserHistory,
    WebBrowserBookmarks,
    WebBrowserSessionTabs,
    WebBrowserClosedTabs,
    WebBrowserDownloads,
    MediaLinks,
    MusicTracks,
    MusicTrackUidAliases,
    MusicAlbums,
    MusicArtists,
    MusicTrackCredits,
    MusicLyrics,
    MusicVideos,
    MusicDiscSources,
    MusicPlaylists,
    MusicPlaylistEntries,
    MusicPlaylistFileImports,
    MusicRemoteTracks,
    MusicServerDownloads,
    MusicServerPendingActions,
    MusicServerTrackStates,
    MusicPlayEvents,
    MusicResumePoints,
    VideoThemeSongSpans,
    VideoContentFingerprints,
    MusicVideoPrints,
    MusicVideoMatchFiles,
    MusicVideoMatchChecks,
    MediaLinkAiVerdicts,
    MusicScrapeMeta,
    MusicMetadataRawSnapshots,
    MusicLockedFields,
    GameVoiceCasts,
    PersonIdentityBridges,
    AdaptationProgressAnchors,
    AiAgentSessions,
    AiAgentActions,
    RemoteAudioBindings,
    MediaServerBookLinks,
    // ── 第 3 批（v183，batch3_tables.dart） ──
    SchemaMigrationSegments,
    ManagedFiles,
    ManagedFileRefs,
    ManagedFileIntake,
    SourceEntries,
    LibraryEnrichmentJobs,
    VideoProgressRecords,
    AudiobookIdentities,
    AudiobookProgressRecords,
    AudiobookPlaybackSettings,
    LnreaderStores,
    LnreaderPlugins,
    LnreaderPluginStorage,
    VideoPlaybackSettings,
    VideoCollectionPlaybackSettings,
    MediaPlayCoverage,
    TtsResumePoints,
    AiringCalendarCache,
    UpdateFeedChecks,
    EpubSpreadCache,
    GalgameCaptureMemories,
    GalgameLookupSurfaces,
    ProgressOnlyBooks,
    ProgressOnlyPositions,
    ProgressOnlyMangaSeries,
    ProgressOnlyMangaChapters,
  ],
  // 第 3 批 H1：视频库读模型 `video_book_entries`（`video_books` 左连 `(book_uid, 0)`
  // 的进度投影，见 video_book_entries_view.dart）。
  include: {'video_book_entries.drift'},
)
base class FushiDatabase extends _$FushiDatabase
    with
        _FushiDbInfra,
        _FushiDbSrs,
        _FushiDbTagsSync,
        // 删合集 / 游戏要同事务清作品图谱连接（BUG-5457）：排在两者之前。
        _FushiDbMediaLinks,
        _FushiDbLibrary,
        _FushiDbCollectionIdentity,
        _FushiDbRemoteSeriesPrune,
        _FushiDbPrefsMedia,
        _FushiDbProgressOnly,
        _FushiDbContentMisc,
        _FushiDbStatistics,
        _FushiDbVideoDomain,
        _FushiDbVideoMetadataBatch,
        _FushiDbVideoScrapeJournal,
        _FushiDbTableRevisions,
        _FushiDbUpdateFeed,
        _FushiDbMangaDownload,
        _FushiDbWebBrowser,
        _FushiDbMusic,
        _FushiDbMusicLibraryJournal,
        _FushiDbRowUndo,
        _FushiDbMusicIdentity,
        _FushiDbMusicScrape,
        _FushiDbThemeSongSpans,
        _FushiDbVideoContentFingerprints,
        _FushiDbMusicVideoMatchCache,
        _FushiDbMediaLinkAiVerdicts,
        _FushiDbPeople,
        _FushiDbAiAgent,
        _FushiDbItemScrape,
        _FushiDbFavoriteSentences,
        _FushiDbStateTables {
  /// 按目录开主库（生产）。[access]：这个连接归不归只读门（必填，见 [StorageWriteAccess]）。
  ///
  /// [isMainProcess] gates the TODO-905 sidecar rebuild: the main app passes
  /// the default `true` (it may physically delete a poisoned `-wal`/`-shm`),
  /// while the separate `:popup` process passes `false` so it backs off on an
  /// IOERR instead of racing the main process to delete the same sidecar.
  ///
  /// [hostContext] 是开库宿主给的根表与偏好登记表（v183 迁移与 F5 写入口用，见
  /// [DatabaseHostContext]）。每个生产构造器都必填，漏传编译不过。
  FushiDatabase.open(
    String dbDirectory, {
    required StorageWriteAccess access,
    required DatabaseHostContext hostContext,
    bool isMainProcess = true,
  }) : this._opened(
         dbDirectory,
         isMainProcess,
         hostContext,
         _OpenedConnectionRef(),
         DatabaseBackgroundWork(),
         StorageWriteGate(access),
         bindsDefinedRootsOnOpen: false,
       );

  /// 测试专用：按目录开库，不归只读门；[hostContext] 缺省为
  /// [DatabaseHostContext.forTests]。产品代码一律用 [FushiDatabase.open] 并写明归属与
  /// 上下文（`fushi_storage_write_access` 规则：产品代码里调本构造直接红）。
  ///
  /// 测试开库按生产宿主的装配**默认**绑定库里定义的根（见 [_bindsDefinedRootsOnOpen]）。
  @visibleForTesting
  FushiDatabase(
    String dbDirectory, {
    DatabaseHostContext? hostContext,
    bool isMainProcess = true,
  }) : this._opened(
         dbDirectory,
         isMainProcess,
         // 只从本身标了 @visibleForTesting 的测试构造器里取默认测试上下文，链条仍只对
         // 测试开放。
         // ignore: invalid_use_of_visible_for_testing_member
         _testOpenContext(hostContext),
         _OpenedConnectionRef(),
         DatabaseBackgroundWork(),
         StorageWriteGate(const StorageWriteAccess.exempt('测试库')),
         bindsDefinedRootsOnOpen: true,
       );

  // 每个库实例自带一份 [DatabaseBackgroundWork]，拦截器绑在它上面：库封口（[close]）后
  // 发给**这个**实例的 SQL 一律被拦下，不分登记与否（BUG-5387 审查遗留）。
  FushiDatabase._opened(
    String dbDirectory,
    bool isMainProcess,
    this.hostContext,
    _OpenedConnectionRef ref,
    this.backgroundWork,
    this.writeGate, {
    required bool bindsDefinedRootsOnOpen,
  }) : _bindsDefinedRootsOnOpen = bindsDefinedRootsOnOpen,
       _openedRef = ref,
       _dbFilePath = p.join(dbDirectory, fushiDatabaseFileName),
       super(
         _openDb(dbDirectory, isMainProcess: isMainProcess, ref: ref)
             .interceptWith(DatabaseWorkInterceptor(backgroundWork))
             .interceptWith(StorageWriteGateInterceptor(writeGate)),
       );

  /// Opens a specific `.db` FILE (not a directory). Backup MERGE import
  /// (TODO-888) uses this to migrate an extracted backup DB to the current
  /// schema before merging it into the live DB. [access] 同 [FushiDatabase.open]。
  ///
  /// 备份恢复 / 合并打开包内库时 [hostContext] 用 [DatabaseHostContext.forBackupBlob]
  /// （包里记录的源设备根）。
  FushiDatabase.openFile(
    String dbFilePath, {
    required StorageWriteAccess access,
    required DatabaseHostContext hostContext,
    bool isMainProcess = true,
  }) : this._intercepted(
         _openDbFile(dbFilePath, isMainProcess: isMainProcess),
         isMainProcess,
         hostContext,
         dbFilePath,
         DatabaseBackgroundWork(),
         StorageWriteGate(access),
         bindsDefinedRootsOnOpen: false,
       );

  /// 测试专用：[FushiDatabase.openFile] 的不归只读门版（产品代码里调它直接红）。
  /// [hostContext] 缺省为 [DatabaseHostContext.forTests]；默认绑定库里定义的根（同
  /// [FushiDatabase.new]）。
  @visibleForTesting
  FushiDatabase.atFile(
    String dbFilePath, {
    DatabaseHostContext? hostContext,
    bool isMainProcess = true,
  }) : this._intercepted(
         _openDbFile(dbFilePath, isMainProcess: isMainProcess),
         isMainProcess,
         // 同上：默认测试上下文只经本测试构造器取得。
         // ignore: invalid_use_of_visible_for_testing_member
         _testOpenContext(hostContext),
         dbFilePath,
         DatabaseBackgroundWork(),
         StorageWriteGate(const StorageWriteAccess.exempt('测试库')),
         bindsDefinedRootsOnOpen: true,
       );

  /// 在给定执行器上开库（内存库等）。[access] / [hostContext] 同 [FushiDatabase.open]。
  /// 没有库文件，不做升级前快照。
  FushiDatabase.openExecutor(
    QueryExecutor executor, {
    required StorageWriteAccess access,
    required DatabaseHostContext hostContext,
  }) : this._intercepted(
         executor,
         true,
         hostContext,
         null,
         DatabaseBackgroundWork(),
         StorageWriteGate(access),
         bindsDefinedRootsOnOpen: false,
       );

  /// 测试专用：任意执行器开库（内存库等），归属默认不归只读门（测只读门的用例传
  /// [access]）；[hostContext] 缺省为 [DatabaseHostContext.forTests]。没有库文件，不做
  /// 升级前快照。默认绑定库里定义的根（同 [FushiDatabase.new]）。产品代码里调它直接红。
  @visibleForTesting
  FushiDatabase.forTesting(
    QueryExecutor e, {
    DatabaseHostContext? hostContext,
    StorageWriteAccess access = const StorageWriteAccess.exempt('测试库'),
  }) : this._intercepted(
         e,
         true,
         // 同上：默认测试上下文只经本测试构造器取得。
         // ignore: invalid_use_of_visible_for_testing_member
         _testOpenContext(hostContext),
         null,
         DatabaseBackgroundWork(),
         StorageWriteGate(access),
         bindsDefinedRootsOnOpen: true,
       );

  FushiDatabase._intercepted(
    QueryExecutor executor,
    bool isMainProcess,
    this.hostContext,
    this._dbFilePath,
    this.backgroundWork,
    this.writeGate, {
    required bool bindsDefinedRootsOnOpen,
  }) : _bindsDefinedRootsOnOpen = bindsDefinedRootsOnOpen,
       _openedRef = null,
       super(
         executor
             .interceptWith(DatabaseWorkInterceptor(backgroundWork))
             .interceptWith(StorageWriteGateInterceptor(writeGate)),
       );

  /// 在**另一个 isolate** 里接上同一个库（[FushiSharedConnection.open]）。语句与事务
  /// 都经同一个 drift 服务端串行（与本库原连接同一把 sqlite 连接，不另开库），写入的
  /// 表更新会通知回其它连接上的 stream 查询。库早已由原连接开好、迁移跑完，这里不会
  /// 再跑迁移。只读门继承原连接的归属（[StorageWriteGate.linked]），开库上下文随连接
  /// 一起交过来。
  FushiDatabase._sharedWith(
    DatabaseConnection connection,
    this.hostContext,
    this.backgroundWork,
    this.writeGate,
    this._dbFilePath,
  ) : _bindsDefinedRootsOnOpen = false,
      _openedRef = null,
      super(
        connection
            .interceptWith(DatabaseWorkInterceptor(backgroundWork))
            .interceptWith(StorageWriteGateInterceptor(writeGate)),
      );

  /// 开库后（`beforeOpen` 末尾）由本库自己把库里定义的根绑定进根注册表、关库时解除并清掉。
  ///
  /// 只有测试构造器（[FushiDatabase.new]、`atFile`、`forTesting`）为 true：生产上这一步由
  /// 开库宿主做（app `AppModel`、服务端 `server_runtime.dart`、后台 isolate
  /// [FushiSharedConnection.open]），
  /// 测试里没有宿主，库替它做，测试库与生产装配同一张根表——`insertMediaSource` 把已有
  /// 路径收编成 `fushi-src://` 后，写口与查找口（[rootRegistry.toStored]）也认得这个来源。
  /// 不再由用例逐个调绑定 helper（漏调就测到生产不会出现的形态）。生产构造器（[FushiDatabase.open]、
  /// [FushiDatabase.openFile]、[FushiDatabase.openExecutor]）为 false：包内库 / 临时副本不绑定，绑定权在宿主。
  final bool _bindsDefinedRootsOnOpen;

  /// 开库宿主给的上下文（见 [DatabaseHostContext]）。
  final DatabaseHostContext hostContext;

  /// 偏好键登记表：偏好写库入口按键类别（[PrefKeyRegistry.signalsOtherProcesses]）决定
  /// 这次写要不要抬跨进程水位 [prefsVersionKey]（架构重构 F5 第一步）。唯一来源是开库
  /// 上下文（设计 §3.5「类别从 `DatabaseHostContext.prefRegistry` 读」），不另设构造参数：
  /// 没有登记表的开库方（无头服务端、测试、包内库）给的是空登记表，每个键都按未登记的设置
  /// 抬——保守，别的进程最多多重载一次。
  @override
  PrefKeyRegistry get prefRegistry => hostContext.prefRegistry;

  /// 库文件路径（v183 升级前快照用）；内存库为 null。
  final String? _dbFilePath;

  /// 本机用户锁定的插件，即使会话已解锁也不对外分享。
  Set<String> lockedMusicPluginIds() {
    final String? path = _dbFilePath;
    if (path == null) return <String>{};
    return MusicPluginLock.lockedIdsIn(
      Directory(p.join(p.dirname(path), MusicPluginLock.directory)),
    );
  }

  /// 本库实例上的后台写库工作（换库的生命周期边界，见 [DatabaseBackgroundWork]）。
  ///
  /// 扫描、刮削、哈希升级、封面回填、响度测量、下载入库、媒体服务器 / 在线源入库等
  /// 后台写手一律经 [runBackgroundWork] 跑；[close] 先封口（此后发给本库的 SQL 不论
  /// 谁发一律拦下），再取消并等登记的工作全部退出，最后关连接。
  final DatabaseBackgroundWork backgroundWork;

  /// 本库实例的只读门（存储写入层的唯一判据与执行点，见 [StorageWriteGate]）：宿主
  /// 开库后绑判据，此后发给本库的写语句（本机偏好表除外）在只读时一律抛
  /// [StorageReadonlyException]。
  final StorageWriteGate writeGate;

  /// 见 [DatabaseBackgroundWork.run]。
  Future<T> runBackgroundWork<T>(
    String label,
    Future<T> Function(DatabaseWorkToken token) body,
  ) => backgroundWork.run<T>(label, body);

  /// 关库前的「换库」边界：取消本库名下的后台工作并等它们退出（幂等）。
  ///
  /// [close] 会自动调用；关库方可以提前调用，让后台工作与其它收尾并行停下。
  Future<void> quiesceBackgroundWork() => backgroundWork.quiesce(
    onSlow: (List<String> stillRunning) => fushiDebugPrint(
      '[fushi-db] close is waiting for background work: '
      '${stillRunning.join(', ')}',
    ),
  );

  /// 关库：先封口——此后发给本库的 SQL 不论出自哪里（登记过的后台工作、漏登记的写手、
  /// 晚到的异步续体）一律抛 [DatabaseWorkCancelledException]，不会再撞上已关的连接、
  /// 也不会有半截事务提交；再取消并等登记的后台工作退出（它们手里的 FFmpeg 子进程、
  /// 网络请求同时被中断），最后关连接（含独立只读连接 isolate，等其句柄释放）。
  @override
  Future<void> close() async {
    // 解除根绑定、封口、开始取消后台工作都在调用 close 的那一刻同步做完，之间不让出：
    // 让出一次，封口前漏登记的写手就还能发 SQL、后台工作要到下一轮才收到取消（第 3 批
    // 把解绑放到封口前并 await 了它，曾让这两条契约失效）。测试库自己绑的根随库一起清掉
    // （[_bindsDefinedRootsOnOpen]），不漏到后面的用例；生产上解除绑定后保留最后读到的根。
    final Future<void>? unbound = _rootsBinding?.cancel(
      forgetRoots: _bindsDefinedRootsOnOpen,
    );
    _prefsCore?.dispose();
    _readOnlyClosed = true;
    final Future<FushiReadOnlyConnection?>? pendingReadOnly = _readOnlyOpening;
    final FushiReadOnlyConnection? openedReadOnly = _readOnlyConn;
    _readOnlyConn = null;
    backgroundWork.seal();
    final Future<void> quiesced = quiesceBackgroundWork();
    await unbound;
    await quiesced;
    try {
      await _closeReadOnlyConnection(pendingReadOnly, openedReadOnly);
      await super.close();
      // 等开库 isolate 真的退出（sqlite 连接已关、开库锁已放）：关库的调用方随后要换 /
      // 挪库文件（[runDatabaseSwap]），drift 的 close 在服务端收尾之前就返回。
      await _openedRef?.closed;
    } finally {
      writeGate.close();
    }
  }

  // ── 独立只读连接（#5592 / BUG-5687） ──────────────────────────────
  //
  // 统计与列表类长查询走独立后台 isolate 的只读连接（PRAGMA query_only = ON），
  // 避免在主连接上挡住 UI 短读与写事务。
  // 严格不变量：
  // 1) 损坏检测与侧车恢复阶梯必须先于只读连接打开：首次建只读连接前先等主连接完成
  //    开库与迁移；
  // 2) 事务内（_openPrefTxFrame() != null）与内存库一律走主连接，保证读己之写；
  // 3) 单次只读查询有墙钟时长上限（[readOnlyQueryTimeout]），超时立即释放 WAL 快照；
  // 4) close() 同步封口并等待只读 isolate 退出，Windows 换库/备份不留句柄。

  FushiReadOnlyConnection? _readOnlyConn;
  Future<FushiReadOnlyConnection?>? _readOnlyOpening;
  bool _readOnlyClosed = false;
  bool _primaryReadyForReadOnly = false;

  /// 是否允许将统计与列表类长查询分流至独立只读连接（磁盘库默认 true；可关闭用于
  /// 同套代码做前后基准对照）。
  bool useReadOnlyConnection = true;

  /// 单次只读查询的最长执行时长（默认 5 秒），避免长时间持有 WAL 读快照。
  Duration readOnlyQueryTimeout = kDefaultReadOnlyQueryTimeout;

  @visibleForTesting
  int get readOnlyCompletedQueries => _readOnlyConn?.completedQueries ?? 0;

  @visibleForTesting
  bool get hasOpenReadOnlyConnection => _readOnlyConn?.isOpen ?? false;

  bool get _canUseReadOnlyConnection =>
      useReadOnlyConnection &&
      !_readOnlyClosed &&
      _dbFilePath != null &&
      _openPrefTxFrame() == null;

  Future<FushiReadOnlyConnection?> _ensureReadOnlyConnection() async {
    if (!_canUseReadOnlyConnection) return null;
    final FushiReadOnlyConnection? existing = _readOnlyConn;
    if (existing != null && existing.isOpen) return existing;
    return _readOnlyOpening ??= _openReadOnlyConnectionAfterPrimary()
        .whenComplete(() {
          _readOnlyOpening = null;
        });
  }

  Future<FushiReadOnlyConnection?> _openReadOnlyConnectionAfterPrimary() async {
    // 损坏检测与侧车恢复阶梯 + Drift 迁移必须在只读连接打开前全部跑完。
    if (!_primaryReadyForReadOnly) {
      await customSelect('SELECT 1').get();
      _primaryReadyForReadOnly = true;
    }
    if (_readOnlyClosed || backgroundWork.isSealed) return null;
    final String? path = _dbFilePath;
    if (path == null) return null;
    final FushiReadOnlyConnection conn = await FushiReadOnlyConnection.open(
      path,
    );
    if (_readOnlyClosed || backgroundWork.isSealed) {
      await conn.close();
      return null;
    }
    return _readOnlyConn = conn;
  }

  Future<void> _closeReadOnlyConnection(
    Future<FushiReadOnlyConnection?>? pending,
    FushiReadOnlyConnection? opened,
  ) async {
    FushiReadOnlyConnection? conn = opened;
    if (pending != null) {
      try {
        conn ??= await pending;
      } catch (_) {}
    }
    if (conn != null) {
      await conn.close();
    }
  }

  /// 在独立只读连接上执行单条只读 SQL；若当前在事务内、为内存库或已禁用只读连接，
  /// 返回 null 由调用方回落主连接。
  Future<List<Map<String, Object?>>?> _trySelectReadOnly(
    String sql, {
    List<Object?> args = const <Object?>[],
    Duration? timeout,
  }) async {
    if (backgroundWork.isSealed ||
        (DatabaseWorkToken.current?.isCancelled ?? false)) {
      throw DatabaseWorkCancelledException(
        DatabaseWorkToken.current?.label ?? 'read-only-query',
      );
    }
    if (!_canUseReadOnlyConnection) return null;
    final FushiReadOnlyConnection? conn = await _ensureReadOnlyConnection();
    if (conn == null) return null;
    if (backgroundWork.isSealed ||
        (DatabaseWorkToken.current?.isCancelled ?? false)) {
      throw DatabaseWorkCancelledException(
        DatabaseWorkToken.current?.label ?? 'read-only-query',
      );
    }
    return conn.select(
      sql,
      args: args,
      timeout: timeout ?? readOnlyQueryTimeout,
    );
  }

  /// 把一条 Drift 单表 `SimpleSelectStatement` 分流至独立只读连接，并通过
  /// [TableInfo.map] 还原强类型行对象；在事务内或内存库时无缝回落 `query.get()`。
  Future<List<T>> _runReadOnlySelect<Tbl extends Table, T>(
    SimpleSelectStatement<Tbl, T> query,
    TableInfo<Tbl, T> table, {
    Duration? timeout,
  }) async {
    if (!_canUseReadOnlyConnection) return query.get();
    final GenerationContext ctx = query.constructQuery();
    final List<Map<String, Object?>>? rows = await _trySelectReadOnly(
      ctx.sql,
      args: ctx.boundVariables,
      timeout: timeout,
    );
    if (rows == null) return query.get();
    return <T>[
      for (final Map<String, Object?> row in rows) await table.map(row),
    ];
  }

  /// 仅供集成测试 / 基准直接向只读连接发一条自定义只读 SQL。
  @visibleForTesting
  Future<List<Map<String, Object?>>?> selectReadOnlyForTesting(
    String sql, {
    List<Object?> args = const <Object?>[],
    Duration? timeout,
  }) => _trySelectReadOnly(sql, args: args, timeout: timeout);

  /// 见 [_OpenedConnectionRef]；只有按目录开的主库有。
  final _OpenedConnectionRef? _openedRef;

  /// [FushiSharedConnection.open] 在后台 isolate 里绑定的库定义根（随本连接关闭解除）。
  DatabaseRootsBinding? _rootsBinding;

  /// 能发给别的 isolate 的本库连接（在那边 `await c.open()` 拿到库）。只读门的归属与
  /// 开库上下文随它一起过去（[FushiSharedConnection]）。
  ///
  /// 按目录开的库直接给 drift 后台 isolate 的端口：对端的语句不经本 isolate 中转，
  /// 查询结果也不在本 isolate 解码——整份读取 / 写入的工作量都不落在调用方
  /// （HBK-AUDIT-028 聚合同步的后台所有者靠这一点）。其它连接（测试的内存库）退回
  /// drift 的 [serializableConnection]：在本 isolate 起一个转发服务端，语义相同，
  /// 只是语句经本 isolate 转一手。
  ///
  /// 不要在 drift 事务里调用（转发服务端会排在事务后面等）。
  ///
  /// 一份只接一次：转发服务端随它的那一个客户端关闭而退出，关掉之后再 `open()` 永远等
  /// 不到应答。先后要两次就取两份。
  ///
  /// 本 isolate 登记过根注册表时，受管根表也随连接交过去：对端
  /// [FushiSharedConnection.open] 时登记进它自己的 `rootRegistry` 并绑定库里定义的根（每个
  /// isolate 一份注册表，后台 isolate 读写路径列同样要换算）。
  Future<FushiSharedConnection> backgroundConnection() async {
    // 开库是惰性的：先让原连接把库开好（迁移跑完），再交出端口。
    await customSelect('SELECT 1').get();
    final DatabaseConnection? background = _openedRef?.connection;
    if (background != null) {
      final Object? data = await background.connectionData;
      if (data is DriftIsolate) {
        _forwardBackgroundTableUpdates(background);
        return FushiSharedConnection._(
          data,
          writeGate.link,
          hostContext,
          rootRegistry.isRegistered ? rootRegistry.hostRoots : null,
          _dbFilePath,
        );
      }
    }
    return FushiSharedConnection._(
      await serializableConnection(),
      writeGate.link,
      hostContext,
      rootRegistry.isRegistered ? rootRegistry.hostRoots : null,
      _dbFilePath,
    );
  }

  /// 已在转发表更新的那条后台连接（见 [_forwardBackgroundTableUpdates]）。
  DatabaseConnection? _tableUpdatesForwardedFrom;

  /// 把别的 isolate 经 [backgroundConnection] 写入时、drift 服务端广播回本 isolate
  /// 的表更新转进**本库**的 stream 查询（`tableUpdates` / `.watch()`）。
  ///
  /// 本库的执行器是「惰性库 → 拦截器 → 开库 isolate 连接」，`GeneratedDatabase`
  /// 因此另建了自己的 stream 存储；服务端广播的更新只进后台连接自己那个存储，没人
  /// 听。不转的话，后台所有者写回的统计 / 收藏 / 浏览历史不会让首页、小组件、伴屏
  /// 这些监听者刷新（[FushiSharedConnection] 文档承诺的「通知回其它连接」也不成立）。
  /// 本库自己的写入不经后台连接的存储，转发不会回环、不会重复。库关闭时后台连接的存储关闭，订阅随之结束。
  void _forwardBackgroundTableUpdates(DatabaseConnection background) {
    if (identical(_tableUpdatesForwardedFrom, background)) return;
    _tableUpdatesForwardedFrom = background;
    background.streamQueries
        .updatesForSync(TableUpdateQuery.any())
        .listen(notifyUpdates);
  }

  @override
  int get schemaVersion {
    final int? target = hostContext.migrateToVersion;
    if (target == null) return kFushiDbSchemaVersion;
    if (target < kMinSupportedSchemaVersion || target > kFushiDbSchemaVersion) {
      throw ContractError(
        'migrateToVersion=$target 越界：只能在 '
        '[$kMinSupportedSchemaVersion, $kFushiDbSchemaVersion] 之间',
      );
    }
    return target;
  }

  /// 本次开库的目标版就是当前版（生产恒真；只有测试传了
  /// [DatabaseHostContext.migrateToVersion] 停在旧版时为假）。按当前 schema 对账 / 建索引 /
  /// 绑根这些开库收尾只对当前版形状成立。
  bool get _opensAtCurrentSchema => schemaVersion == kFushiDbSchemaVersion;

  /// v125–v128 四步的产物（全部幂等）：SRS 写路径索引、
  /// `collection_member_tombstones.published_at`、`bookmarks.char_offset` /
  /// `chapter_key`、内置浏览器五张表。两条并行迁移史争用 v125–v131，onUpgrade
  /// 对 `from < 132` 的库一律调它（见 onUpgrade 里该段的说明）。
  Future<void> _ensureV125ToV128Artifacts(Migrator m) async {
    {
      // v125（SRS 写入路径读放大）：idx_srs_field_edits_profile_register（同步冲突角标的
      // 分组只扫索引）、idx_srs_notes_cache_type（笔记类型成员查找）、
      // idx_srs_notes_cache_pending（待裁决笔记的部分索引），见 _ensureSrsIndexes。只加
      // 索引、不动数据；全部 IF NOT EXISTS，幂等。表在阶梯上不存在（合成库）则跳过。
      if (await _tableExists('srs_field_edits') &&
          await _tableExists('srs_notes_cache')) {
        await _ensureSrsIndexes();
      }
    }
    {
      // v126：collection_member_tombstones.published_at——墓碑知识进入本库的时刻，
      // 本机作互联 host 时作清单 publishedAt / deletedPublishedAt 输出（BUG-3743
      // 后续：host 不存它时 GET 永远回 null，对端只能回退移出时刻判新旧，离线早移出、
      // 晚同步的墓碑会被基线更新的对端判成旧闻、成员复活）。存量行留 NULL（回退
      // deleted_at，与升级前行为一致）。幂等守卫同 v119。
      if (await _tableExists('collection_member_tombstones') &&
          !await _columnExists(
            'collection_member_tombstones',
            'published_at',
          )) {
        await m.addColumn(
          collectionMemberTombstones,
          collectionMemberTombstones.publishedAt,
        );
      }
    }
    {
      // v127（阅读器书签回归）：bookmarks.char_offset——书签页首字符的章内精确
      // 偏移（改字号后页码会变、字符不变，存量 -1 = 回退 norm_char_offset 分数）；
      // bookmarks.chapter_key——在线漫画书签所在章的稳定键（存量 NULL）。
      // 幂等守卫同 v119。
      if (await _tableExists('bookmarks') &&
          !await _columnExists('bookmarks', 'char_offset')) {
        await m.addColumn(bookmarks, bookmarks.charOffset);
      }
      if (await _tableExists('bookmarks') &&
          !await _columnExists('bookmarks', 'chapter_key')) {
        await m.addColumn(bookmarks, bookmarks.chapterKey);
      }
    }
    {
      // v128（内置浏览器完整化）：历史 / 书签（含文件夹）/ 标签页会话 / 最近关闭 /
      // 下载记录五张新表。纯新表、不动存量数据；幂等守卫同 v119。历史与书签随备份
      // 走、经聚合快照跨端同步，其余三张设备本地。
      if (!await _tableExists('web_browser_history')) {
        await m.createTable(webBrowserHistory);
      }
      if (!await _tableExists('web_browser_bookmarks')) {
        await m.createTable(webBrowserBookmarks);
      }
      if (!await _tableExists('web_browser_session_tabs')) {
        await m.createTable(webBrowserSessionTabs);
      }
      if (!await _tableExists('web_browser_closed_tabs')) {
        await m.createTable(webBrowserClosedTabs);
      }
      if (!await _tableExists('web_browser_downloads')) {
        await m.createTable(webBrowserDownloads);
      }
    }
  }

  /// 还原被「按位置复制」写错位的 profiles 行（备份覆盖恢复的旧实现
  /// `INSERT INTO profiles SELECT * FROM bak.profiles`，源库与目标库物理列序不同：
  /// onCreate 建的表 uid 在中间，v117 `addColumn` 补的 uid 在表尾）。
  ///
  /// - 目标 uid 在尾、源 uid 在中：created_at = UUID（INTEGER 亲和列存成 text），
  ///   updated_at = 源 created_at，uid = 源 updated_at（TEXT 亲和列存成数字串）。
  /// - 目标 uid 在中、源 uid 在尾：uid = 源 created_at（数字串），created_at = 源
  ///   updated_at，updated_at = UUID（text）。
  ///
  /// UUID 带 `-`，绝不是合法整数；判据只命中真被写错位的行，正常库零行受影响。
  /// UPDATE 右侧读的是旧值，三列轮换一次完成。
  Future<void> _repairProfilesColumnShift() async {
    if (!await _tableExists('profiles') ||
        !await _columnExists('profiles', 'uid')) {
      return;
    }
    const String uidIsDigits =
        "uid IS NOT NULL AND uid <> '' AND uid NOT GLOB '*[^0-9]*'";
    await customStatement(
      'UPDATE profiles SET uid = created_at, created_at = updated_at, '
      'updated_at = CAST(uid AS INTEGER) '
      "WHERE typeof(created_at) = 'text' AND typeof(updated_at) = 'integer' "
      'AND $uidIsDigits',
    );
    await customStatement(
      'UPDATE profiles SET uid = updated_at, created_at = CAST(uid AS INTEGER), '
      'updated_at = created_at '
      "WHERE typeof(updated_at) = 'text' AND typeof(created_at) = 'integer' "
      'AND $uidIsDigits',
    );
  }

  /// v97：把 v52 / v57 / v87 / v88 四级台阶里「加列 / 改列名」的幂等语句重放一次，
  /// 补齐漂移库（版本号先于这些台阶被写高的库）。每条都先查 `_columnExists`，
  /// 正常库全部 no-op。只改当时存在的列，后续台阶各自补齐新增列。
  Future<void> _replayColumnStepsForDriftedSchema(Migrator m) async {
    // v52：合集级音轨 / 调轴记忆。
    if (await _tableExists('media_collections')) {
      if (!await _columnExists('media_collections', 'audio_track_id')) {
        await m.addColumn(mediaCollections, mediaCollections.audioTrackId);
      }
      if (!await _columnExists('media_collections', 'subtitle_delay_ms')) {
        await m.addColumn(mediaCollections, mediaCollections.subtitleDelayMs);
      }
    }
    // v87 / v88：内容语言字体链的五个 language 列。
    if (await _tableExists('dictionary_metadata') &&
        !await _columnExists('dictionary_metadata', 'language_override')) {
      await m.addColumn(
        dictionaryMetadata,
        dictionaryMetadata.languageOverride,
      );
    }
    if (await _tableExists('epub_books') &&
        !await _columnExists('epub_books', 'language')) {
      await m.addColumn(epubBooks, epubBooks.language);
    }
    if (await _tableExists('video_books') &&
        !await _columnExists('video_books', 'language')) {
      await m.addColumn(videoBooks, videoBooks.language);
    }
    if (await _tableExists('srt_books') &&
        !await _columnExists('srt_books', 'language')) {
      await m.addColumn(srtBooks, srtBooks.language);
    }
    if (await _tableExists('galgames') &&
        !await _columnExists('galgames', 'language')) {
      await m.addColumn(galgames, galgames.language);
    }
    // BUG-6129：v57 的两张墓碑表只需改列名。按当前表定义重建会尝试从旧库
    // 读取 v124、v126、v186 才增加的列，并丢掉另一条迁移史的扩展列。
    // SQLite 原位改名会更新关联索引，保留约束与额外列，无需改动外键开关。
    for (final String table in const <String>[
      'collection_member_tombstones',
      'book_tag_membership_tombstones',
    ]) {
      // 两列并存时沿用既有 deleted_at，不能让过期的旧列覆盖新值。
      if (await _tableExists(table) &&
          await _columnExists(table, 'removed_at') &&
          !await _columnExists(table, 'deleted_at')) {
        await customStatement(
          'ALTER TABLE $table RENAME COLUMN removed_at TO deleted_at',
        );
      }
    }
  }

  /// 开库迁移策略：升级阶梯（[_upgradeLadderMigration]）整条在跨进程升级锁里跑——主进程与
  /// `:popup` 同时开同一个旧库时只有一方升级，另一方得到类型化的
  /// [V183UpgradeBusyException]（见 [runUnderUpgradeLock]）。阶梯里 v184 以后的加列 /
  /// 重建触发器是「存在性探测 + DDL」，不在 v183 段事务里，两个进程交错会撞「duplicate column
  /// name」或把对象顺序弄乱。
  @override
  MigrationStrategy get migration {
    final MigrationStrategy ladder = _upgradeLadderMigration;
    return MigrationStrategy(
      onCreate: ladder.onCreate,
      beforeOpen: ladder.beforeOpen,
      onUpgrade: (Migrator m, int from, int to) => runUnderUpgradeLock(
        db: this,
        dbFilePath: _dbFilePath,
        from: from,
        body: () => ladder.onUpgrade(m, from, to),
      ),
    );
  }

  /// 库按当前版开成、这次没有升级：上次升级已成功（drift 在 `beforeOpen` 之后才写
  /// `user_version`，所以只能在下一次开库时确认），它留下的「待完成升级」标记作废——之后
  /// 再升级要重拍更新前还原点，不能沿用那份旧副本（`restore_points.dart`）。一次性文件操作。
  void _settlePendingUpgradeMarker() {
    final String? dbFilePath = _dbFilePath;
    if (!hostContext.snapshotBeforeUpgrade || dbFilePath == null) return;
    RestorePointStore(
      p.dirname(dbFilePath),
    ).clearPendingUpgrade(RestorePointDatabase.fushi);
  }

  MigrationStrategy get _upgradeLadderMigration => MigrationStrategy(
    onUpgrade: (m, from, to) async {
      // 一步该不该跑：库低于这一版、且这一版没超过本次目标版 [to]。生产里 [to] 恒是当前版；
      // 只有旧版本阶梯测试用 [DatabaseHostContext.migrateToVersion] 停在自己守的那一版
      // （BUG-5790）。
      bool due(int version) => from < version && version <= to;
      if (from > to) {
        // DOWNGRADE PROTECTION (root-cause fix for the recurring "old app
        // downgrades & destroys the user DB" incidents). drift dispatches
        // onUpgrade whenever the stored user_version != code schemaVersion,
        // INCLUDING when the DB is NEWER than the code (from > to). This is
        // the EARLIEST hook drift gives us, and it runs BEFORE any DROP /
        // migration / customStatement below. We refuse the open here by
        // throwing, which aborts beforeOpen: drift never advances
        // user_version and the DB file is left byte-for-byte intact. NEVER
        // drop / migrate / rebuild in this branch — a previous build did
        // exactly that and wiped users' libraries twice. The app layer
        // catches this exception and shows an "update your app" notice.
        throw FushiDatabaseDowngradeException(
          dbVersion: from,
          appSchemaVersion: to,
        );
      }
      // 最低版本门槛：低于 [kMinSupportedSchemaVersion] 的阶梯（Hibiki 时代的
      // 改名 / 存量改写，v2–v75）已删除。与降级保护同理，在任何迁移语句之前
      // 抛出，迁移事务不提交、user_version 不前移、库文件原样保留；app 层识别
      // 类型后提示先装 [kLegacySchemaBridgeAppVersion] 升级一次。
      if (from < kMinSupportedSchemaVersion) {
        throw UnsupportedLegacySchemaException(dbVersion: from);
      }
      // 第 3 批（v183）：还有没实现的段时拒绝升级真实旧库（第 3 批设计 §2.2）。
      if (due(kBatch3SchemaVersion)) checkV183Implemented(hostContext);
      // 更新前还原点（每次升级都拍，`restore_points.dart`）：与上面几道门同理，在任何迁移
      // 语句（含 182 以前的旧阶梯）之前、升级锁内拍——是用户原库的原样副本（带它原本的
      // user_version）。拍不成就拒绝升级（空间不足抛 PreUpgradeSnapshotNoSpaceException），
      // 库原样不动，不跳过快照照常升级。
      final String? dbFilePath = _dbFilePath;
      if (hostContext.snapshotBeforeUpgrade && dbFilePath != null) {
        await takePreUpgradeRestorePoint(
          db: this,
          host: hostContext,
          dbFilePath: dbFilePath,
          from: from,
          to: to,
        );
      }
      // v191 段 3：MV 匹配记录换成「视频表 + 编号」。放在整条阶梯最前面——后面按路径清单
      // 逐列改写的台阶（v183 / v185 / v187）认的是当前形状。旧列不在时是空操作。
      await reshapeMusicVideoMatchChecks(this, m, columnExists: _columnExists);
      // v84（BUG-1502）：给 preferences 一列 updated_at，让「是内容的偏好行」
      // （书改名的 `override_title://` 覆盖行）能跨端 last-write-wins。
      //
      // ⚠️ **这一步必须排在整条阶梯最前**，而不是按版本号排在末尾：迁移步一旦
      // 用 drift 的**类型化** API 读写 preferences（`getAllPrefs()` 等），类型化行
      // 映射按代码里的列集取值——列还没加时它对缺失列做 null 断言，直接把整条
      // onUpgrade 炸掉。加列是纯 additive 且带 `_columnExists` 幂等守卫，提前
      // 执行对任何版本的老库都等价。
      //
      // 存量行**刻意留 0**（=「时刻未知」），不填迁移时刻：填迁移时刻会让跨端
      // 「谁赢」由两台设备各自的升级时间决定——后升级的一侧会无条件覆盖先升级
      // 一侧的所有存量改名，而用户什么操作都没做。取 0 则存量行彼此平局，LWW
      // 平局规则「保留本机」正好等于升级前的 insert-if-absent 行为（零回归）；
      // 任一侧真正改过一次名后立刻胜出。取舍全文见 [Preferences.updatedAt]。
      if (due(84) &&
          await _tableExists('preferences') &&
          !await _columnExists('preferences', 'updated_at')) {
        await m.addColumn(preferences, preferences.updatedAt);
      }
      if (due(76)) {
        // v76（v39 的另一半）：lookup_mining_counters 的 book_key 进唯一键，
        // 根治同名不同视频的查词/制卡计数互串（旧唯一键 {title,source_type,
        // date_key} 不含身份，addLookupCount/addMineCountPerBook 匹配现有行时
        // 忽略 bookKey → 同名视频合进同一行）。三步：
        // ① NULL → ''（新列定义 NOT NULL DEFAULT ''；先归一再重建，避免
        //    TableMigration 拷贝时违反非空约束）；
        // ② alterTable 按当前 Dart 定义重建（唯一键换 {title,source_type,
        //    date_key,book_key}，title 打头保三列前缀查询的索引——新键是旧键
        //    超集，既有行必仍唯一，重建不可能撞约束）；
        // ③ 按 title 唯一匹配回填身份（v39 同判据、同 SQL 形状）：book 行
        //    JOIN epub_books、video 行 JOIN video_books；同名多条目/无匹配
        //    保持 ''（读取端按 title 回退归并，见 stat_shared 的身份分组）。
        // 回填用库表 JOIN 而非重算派生函数：sanitizeTtuFilename 在 app 层，
        // fushi_core 不该复制一份实现出双真相源。
        if (await _tableExists('lookup_mining_counters')) {
          await customStatement(
            'UPDATE lookup_mining_counters SET book_key = '
            "''"
            ' WHERE book_key IS NULL',
          );
          await m.alterTable(TableMigration(lookupMiningCounters));
          if (await _tableExists('epub_books')) {
            await customStatement(
              'UPDATE lookup_mining_counters SET book_key = COALESCE(('
              ' SELECT eb.book_key FROM epub_books eb'
              ' WHERE eb.title = lookup_mining_counters.title'
              ' AND NOT EXISTS (SELECT 1 FROM epub_books eb2'
              '  WHERE eb2.title = eb.title'
              '  AND eb2.book_key != eb.book_key)'
              "), '') WHERE book_key = '' AND title != ''"
              " AND source_type = 'book'",
            );
          }
          if (await _tableExists('video_books')) {
            await customStatement(
              'UPDATE lookup_mining_counters SET book_key = COALESCE(('
              ' SELECT vb.book_uid FROM video_books vb'
              ' WHERE vb.title = lookup_mining_counters.title'
              ' AND NOT EXISTS (SELECT 1 FROM video_books vb2'
              '  WHERE vb2.title = vb.title'
              '  AND vb2.book_uid != vb.book_uid)'
              "), '') WHERE book_key = '' AND title != ''"
              " AND source_type = 'video'",
            );
          }
        }
      }
      if (due(77)) {
        // v77：视频来源规范刮削与 NFO sidecar 的结构化宿主（PR #792，
        // 开发期编号 v69/v70 两步在合入 develop 时收拢为一步）。全部是
        // 可重建缓存/任务审计表，不改写既有视频、合集、进度或兼容刮削
        // 资料：旧库升级后新表为空，既有行为逐像素不变；第一次来源刮削
        // 再逐步回填。
        //
        // 建表顺序严格按 FK 父子关系排列。每张表独立存在性守卫既允许完整旧库
        // 升级，也允许开发期中断后重试，不会重复建表或清掉已成功写入的数据。
        if (!await _tableExists('video_metadata_works')) {
          await m.createTable(videoMetadataWorks);
        }
        if (!await _tableExists('video_metadata_seasons')) {
          await m.createTable(videoMetadataSeasons);
        }
        if (!await _tableExists('video_metadata_episodes')) {
          await m.createTable(videoMetadataEpisodes);
        }
        if (!await _tableExists('video_metadata_people')) {
          await m.createTable(videoMetadataPeople);
        }
        if (!await _tableExists('video_metadata_characters')) {
          await m.createTable(videoMetadataCharacters);
        }
        if (!await _tableExists('video_metadata_provider_identities')) {
          await m.createTable(videoMetadataProviderIdentities);
        }
        if (!await _tableExists('video_metadata_raw_snapshots')) {
          await m.createTable(videoMetadataRawSnapshots);
        }
        if (!await _tableExists('video_metadata_terms')) {
          await m.createTable(videoMetadataTerms);
        }
        if (!await _tableExists('video_metadata_work_terms')) {
          await m.createTable(videoMetadataWorkTerms);
        }
        if (!await _tableExists('video_metadata_credits')) {
          await m.createTable(videoMetadataCredits);
        }
        if (!await _tableExists('video_metadata_images')) {
          await m.createTable(videoMetadataImages);
        }
        if (!await _tableExists('video_metadata_extras')) {
          await m.createTable(videoMetadataExtras);
        }
        if (!await _tableExists('video_source_scrape_settings')) {
          await m.createTable(videoSourceScrapeSettings);
        }
        if (!await _tableExists('video_source_scrape_runs')) {
          await m.createTable(videoSourceScrapeRuns);
        }
        if (!await _tableExists('video_sidecar_artifacts')) {
          await m.createTable(videoSidecarArtifacts);
        }
        await _createDeclaredIndexes();
      }
      if (due(78)) {
        // v78：通用视频下载/订阅持久层（PR #794 增量，收拢为一步迁移；
        // 上游 fork 编号 v71）。建表顺序严格遵循 FK：任务父表 →
        // 文件 → 字幕、订阅父表 → 订阅条目。旧的 JSON 计划由 app 层一次性导入，
        // 本迁移只建立空真相源，不猜磁盘文件语义，也不改变既有下载行为。
        if (!await _tableExists('video_download_jobs')) {
          await m.createTable(videoDownloadJobs);
        }
        if (!await _tableExists('video_download_job_files')) {
          await m.createTable(videoDownloadJobFiles);
        }
        if (!await _tableExists('video_download_job_subtitles')) {
          await m.createTable(videoDownloadJobSubtitles);
        }
        if (!await _tableExists('video_download_subscriptions')) {
          await m.createTable(videoDownloadSubscriptions);
        }
        if (!await _tableExists('video_download_subscription_items')) {
          await m.createTable(videoDownloadSubscriptionItems);
        }
        await _createDeclaredIndexes();
      }
      if (due(79)) {
        // v79（五张标签映射表合一，2026-08 数据层重构·用户拍板）：
        // book/srt/video/collection/galgame *_tag_mappings → tag_assignments
        // （统一 (media_kind, entry_key, tag_id, added_at)，设计取舍见
        // tables.dart 的 [TagAssignments] doc）。逐表搬移后 DROP：
        //  - epub/video：entry_key 与 added_at 原样平移；
        //  - srt：弃本机自增 int id，JOIN srt_books 换跨设备稳定的 uid
        //    （孤儿映射行 JOIN 天然丢弃）；
        //  - collection：id 字符串化；game：id 原样。三者旧表无 added_at，
        //    落 0（最古 add，同 v41 给 book/video 补列的语义）。
        // INSERT OR IGNORE 防 PK 撞（正常数据不会撞，防御性幂等）；每路
        // SELECT 都带 tag_id IN (SELECT id FROM book_tags) 过滤——迁移在
        // PRAGMA foreign_keys=ON 下跑，OR IGNORE 压不住 FK 违规，pre-v10
        // FK-off 时代的悬空 tag_id（v10 曾专门清理过，野库确有）会把升级
        // 整个 abort（review5-2）。悬空行本就指向不存在的标签，丢弃即正确。
        // 守卫幂等：fresh DB 走 onCreate（无旧表，全部 _tableExists 短路）。
        if (!await _tableExists('tag_assignments')) {
          await m.createTable(tagAssignments);
        }
        // 极老/极简库可能连 book_tags 都没有（v1 基线表只在 onCreate 建）：
        // 没有标签定义表就不可能有有效映射，跳过搬移只做 DROP；tag_assignments
        // 的 tag_id FK 在 INSERT 时要解析父表，缺表会直接抛。
        final bool hasBookTags = await _tableExists('book_tags');
        if (hasBookTags && await _tableExists('book_tag_mappings')) {
          await customStatement(
            'INSERT OR IGNORE INTO tag_assignments '
            '(media_kind, entry_key, tag_id, added_at) '
            "SELECT 'epub', book_key, tag_id, added_at "
            'FROM book_tag_mappings '
            'WHERE tag_id IN (SELECT id FROM book_tags)',
          );
          await customStatement('DROP TABLE book_tag_mappings');
        }
        if (hasBookTags && await _tableExists('srt_book_tag_mappings')) {
          // uid 换键要 JOIN srt_books（v1 基线表，极简合成库可能没有——
          // 没有宿主表映射就不可解析，跳过搬移只 DROP）。
          if (await _tableExists('srt_books')) {
            await customStatement(
              'INSERT OR IGNORE INTO tag_assignments '
              '(media_kind, entry_key, tag_id, added_at) '
              "SELECT 'srt', sb.uid, sm.tag_id, 0 "
              'FROM srt_book_tag_mappings sm '
              'JOIN srt_books sb ON sb.id = sm.srt_book_id '
              'WHERE sm.tag_id IN (SELECT id FROM book_tags)',
            );
          }
          await customStatement('DROP TABLE srt_book_tag_mappings');
        }
        if (hasBookTags && await _tableExists('video_book_tag_mappings')) {
          // 真实旧库存在 schema-version 已推进、但 v57 列改名未落地的分支血统：
          // 表仍是 video_book_uid。v79 不能假定 book_uid 必然存在，否则启动迁移
          // 直接报 no such column、整库打不开。按物理 schema 选键列；added_at
          // 同样对 v41 前形态兜底为 0，保证已知两代旧表都能无损/可解释地并表。
          final String videoEntryColumn =
              await _columnExists('video_book_tag_mappings', 'book_uid')
              ? 'book_uid'
              : await _columnExists('video_book_tag_mappings', 'video_book_uid')
              ? 'video_book_uid'
              : throw StateError(
                  'video_book_tag_mappings has no known video key column',
                );
          final String videoAddedAt =
              await _columnExists('video_book_tag_mappings', 'added_at')
              ? 'added_at'
              : '0';
          await customStatement(
            'INSERT OR IGNORE INTO tag_assignments '
            '(media_kind, entry_key, tag_id, added_at) '
            "SELECT 'video', $videoEntryColumn, tag_id, $videoAddedAt "
            'FROM video_book_tag_mappings '
            'WHERE tag_id IN (SELECT id FROM book_tags)',
          );
          await customStatement('DROP TABLE video_book_tag_mappings');
        }
        if (hasBookTags && await _tableExists('collection_tag_mappings')) {
          await customStatement(
            'INSERT OR IGNORE INTO tag_assignments '
            '(media_kind, entry_key, tag_id, added_at) '
            "SELECT 'collection', CAST(collection_id AS TEXT), tag_id, 0 "
            'FROM collection_tag_mappings '
            'WHERE tag_id IN (SELECT id FROM book_tags)',
          );
          await customStatement('DROP TABLE collection_tag_mappings');
        }
        if (hasBookTags && await _tableExists('galgame_tag_mappings')) {
          await customStatement(
            'INSERT OR IGNORE INTO tag_assignments '
            '(media_kind, entry_key, tag_id, added_at) '
            "SELECT 'game', game_id, tag_id, 0 "
            'FROM galgame_tag_mappings '
            'WHERE tag_id IN (SELECT id FROM book_tags)',
          );
          await customStatement('DROP TABLE galgame_tag_mappings');
        }
        // 升级路径也要拿到 idx_tag_assignments_tag_id（review5-5）：建当前形状上
        // 能建的已声明索引（`@TableIndex`，幂等）。
        await _createDeclaredIndexes();
        if (!hasBookTags) {
          for (final String legacy in <String>[
            'book_tag_mappings',
            'srt_book_tag_mappings',
            'video_book_tag_mappings',
            'collection_tag_mappings',
            'galgame_tag_mappings',
          ]) {
            if (await _tableExists(legacy)) {
              await customStatement('DROP TABLE ' + legacy);
            }
          }
        }
      }
      if (due(80)) {
        // v80（media_items → media_open_history，2026-08 数据层重构·用户令
        // 弃 jidoujisho 血统重设计）：19 列摊平的旧最近打开表收敛为
        // 身份 (media_source, media_id) + opened_at + 进度两列 + snapshot
        // JSON（title/封面/URL/作者/extra 等展示与重开载荷）。逐行 Dart 搬移
        // （行数被 trim 钉在每类型 ≤100，循环无量级问题）；遗留 base64 图片
        // 原样进 snapshot（无活写入方，随行被 trim 自然消亡）。旧表 DROP。
        if (!await _tableExists('media_open_history')) {
          await m.createTable(mediaOpenHistory);
        }
        if (await _tableExists('media_items')) {
          final List<QueryRow> legacyRows = await customSelect(
            'SELECT media_identifier, title, media_type_identifier, '
            'media_source_identifier, base64_image, image_url, audio_url, '
            'author, author_identifier, extra_url, extra, source_metadata, '
            'position, duration, imported_at FROM media_items',
          ).get();
          for (final QueryRow r in legacyRows) {
            final Map<String, Object?> snapshot = <String, Object?>{
              'title': r.read<String>('title'),
              if (r.read<String?>('base64_image') case final String v)
                'base64Image': v,
              if (r.read<String?>('image_url') case final String v)
                'imageUrl': v,
              if (r.read<String?>('audio_url') case final String v)
                'audioUrl': v,
              if (r.read<String?>('author') case final String v) 'author': v,
              if (r.read<String?>('author_identifier') case final String v)
                'authorIdentifier': v,
              if (r.read<String?>('extra_url') case final String v)
                'extraUrl': v,
              if (r.read<String?>('extra') case final String v) 'extra': v,
              if (r.read<String?>('source_metadata') case final String v)
                'sourceMetadata': v,
            };
            await customStatement(
              'INSERT OR REPLACE INTO media_open_history '
              '(media_type, media_source, media_id, opened_at, position, '
              'duration, snapshot_json) VALUES (?, ?, ?, ?, ?, ?, ?)',
              <Object?>[
                r.read<String>('media_type_identifier'),
                r.read<String>('media_source_identifier'),
                r.read<String>('media_identifier'),
                r.read<int>('imported_at'),
                r.read<int>('position'),
                r.read<int>('duration'),
                jsonEncode(snapshot),
              ],
            );
          }
          await customStatement('DROP TABLE media_items');
        }
      }
      if (due(81)) {
        // v81（P3 Stage 1：书身份地基）：epub_books 加本机稳定 uid 列。
        // 存量回填 `book_<rowid>_<epoch>`——rowid 保批内唯一，与导入路径
        // 的 [generateEpubBookUid]（时刻+计数器）同一命名空间不同后缀形，
        // 不可能撞。回填后建独立唯一索引（ADD COLUMN 不能带 UNIQUE；索引
        // 声明在 EpubBooks 上，[_createDeclaredIndexes] 按列存在性建，早期台阶
        // 上列还不在就跳过）。
        if (await _tableExists('epub_books')) {
          if (!await _columnExists('epub_books', 'uid')) {
            await customStatement(
              "ALTER TABLE epub_books ADD COLUMN uid TEXT NOT NULL "
              "DEFAULT ''",
            );
            await customStatement(
              "UPDATE epub_books SET uid = 'book_' || rowid || '_' || "
              "strftime('%s','now') WHERE uid = ''",
            );
          }
          await _createDeclaredIndexes();
        }
      }
      if (due(82)) {
        // v82（P3 Stage 1b）：四张子表书键从 book_key(=sanitize(title))
        // 切到本机稳定 uid（v81 地基）。create-copy-drop-rename（v24 同形，
        // 裸 SQL 保证与 drift 生成形一致）：
        // - reader_positions 跨书族：epub 命中换 uid，JOIN 不上的行（SRT
        //   等非 epub 域）照抄原键值（该域键本就稳定）；
        // - bookmarks / book_custom_css / revealed_images 纯 epub 域：
        //   INNER JOIN 顺带清孤儿（css 历史无 FK 会积孤儿行）。
        // 列级重入守卫：book_key 列还在才重建（v82 后建的库/已迁完直接跳过）。
        // epub_books 守卫与阶梯其它触碰步同风格（合成/partial 测试库防炸；
        // 真实阶梯库 from<5 必建 epub_books）。
        final bool hasEpubBooks = await _tableExists('epub_books');
        if (hasEpubBooks &&
            await _tableExists('reader_positions') &&
            await _columnExists('reader_positions', 'book_key')) {
          await customStatement('''
              CREATE TABLE reader_positions_v82 (
                id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
                book_uid TEXT NOT NULL UNIQUE,
                section_index INTEGER NOT NULL,
                norm_char_offset INTEGER NOT NULL,
                char_offset INTEGER NOT NULL DEFAULT -1,
                updated_at INTEGER NOT NULL)''');
          await customStatement('''
              INSERT INTO reader_positions_v82
                (id, book_uid, section_index, norm_char_offset, char_offset,
                 updated_at)
              SELECT rp.id,
                     COALESCE((SELECT eb.uid FROM epub_books eb
                               WHERE eb.book_key = rp.book_key
                                 AND eb.uid != ''),
                              rp.book_key),
                     rp.section_index, rp.norm_char_offset, rp.char_offset,
                     rp.updated_at
              FROM reader_positions rp''');
          await customStatement('DROP TABLE reader_positions');
          await customStatement(
            'ALTER TABLE reader_positions_v82 RENAME TO reader_positions',
          );
        }
        if (hasEpubBooks &&
            await _tableExists('bookmarks') &&
            await _columnExists('bookmarks', 'book_key')) {
          await customStatement('''
              CREATE TABLE bookmarks_v82 (
                id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
                book_uid TEXT NOT NULL,
                section_index INTEGER NOT NULL,
                norm_char_offset INTEGER NOT NULL,
                label TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                book_title TEXT,
                page_in_chapter INTEGER,
                total_pages_in_chapter INTEGER)''');
          await customStatement('''
              INSERT INTO bookmarks_v82
                (id, book_uid, section_index, norm_char_offset, label,
                 created_at, book_title, page_in_chapter,
                 total_pages_in_chapter)
              SELECT bm.id, eb.uid, bm.section_index, bm.norm_char_offset,
                     bm.label, bm.created_at, bm.book_title,
                     bm.page_in_chapter, bm.total_pages_in_chapter
              FROM bookmarks bm
              JOIN epub_books eb
                ON eb.book_key = bm.book_key AND eb.uid != ''
              ''');
          await customStatement('DROP TABLE bookmarks');
          await customStatement(
            'ALTER TABLE bookmarks_v82 RENAME TO bookmarks',
          );
        }
        if (hasEpubBooks &&
            await _tableExists('book_custom_css') &&
            await _columnExists('book_custom_css', 'book_key')) {
          await customStatement('''
              CREATE TABLE book_custom_css_v82 (
                book_uid TEXT NOT NULL,
                relative_path TEXT NOT NULL,
                content TEXT NOT NULL DEFAULT '',
                deleted INTEGER NOT NULL DEFAULT 0 CHECK (deleted IN (0, 1)),
                updated_at INTEGER NOT NULL,
                PRIMARY KEY (book_uid, relative_path))''');
          await customStatement('''
              INSERT INTO book_custom_css_v82
                (book_uid, relative_path, content, deleted, updated_at)
              SELECT eb.uid, c.relative_path, c.content, c.deleted,
                     c.updated_at
              FROM book_custom_css c
              JOIN epub_books eb
                ON eb.book_key = c.book_key AND eb.uid != ''
              ''');
          await customStatement('DROP TABLE book_custom_css');
          await customStatement(
            'ALTER TABLE book_custom_css_v82 RENAME TO book_custom_css',
          );
        }
        if (hasEpubBooks &&
            await _tableExists('revealed_images') &&
            await _columnExists('revealed_images', 'book_key')) {
          await customStatement('''
              CREATE TABLE revealed_images_v82 (
                book_uid TEXT NOT NULL,
                image_key TEXT NOT NULL,
                revealed_at INTEGER NOT NULL,
                PRIMARY KEY (book_uid, image_key))''');
          await customStatement('''
              INSERT INTO revealed_images_v82
                (book_uid, image_key, revealed_at)
              SELECT eb.uid, r.image_key, r.revealed_at
              FROM revealed_images r
              JOIN epub_books eb
                ON eb.book_key = r.book_key AND eb.uid != ''
              ''');
          await customStatement('DROP TABLE revealed_images');
          await customStatement(
            'ALTER TABLE revealed_images_v82 RENAME TO revealed_images',
          );
        }
        // 书签索引换列重建（旧 idx 已随 DROP TABLE 消亡；新索引声明在
        // Bookmarks 上，按列存在性建）。
        if (await _tableExists('bookmarks') &&
            await _columnExists('bookmarks', 'book_uid')) {
          await _createDeclaredIndexes();
        }
      }
      if (due(83) && await _tableExists('epub_books')) {
        // v83（P3 Stage 2）：shelf_entries / media_collection_items 的
        // epub 域 entryKey 从 bookKey 换稳定 uid；media_collections 的
        // cover_source 'epub|<key>' 同步换键。
        // - 远端透传行（epub 无本地行）**照抄保留**——与 v82 清孤儿刻意
        //   不同：合集清单是跨端 union，epub 无主行可能是「替对端转发」
        //   的远端归属，清了丢数据。
        // - 两表 PK 含 entry_key，直 UPDATE 可能撞 PK（脏数据 bookKey 行
        //   与 uid 行并存）→ create-copy-drop-rename + INSERT OR IGNORE
        //   顺带去重（v82 同形）。
        // - 重入/幂等：uid 值（book_<..>形）不落 sanitize(title) 值域，
        //   重跑 COALESCE 不再命中（病态标题恰为 book_<n>_<n> 形的碰撞
        //   概率忽略，记档于此）。
        if (await _tableExists('shelf_entries')) {
          await customStatement('''
              CREATE TABLE shelf_entries_v83 (
                media_type TEXT NOT NULL,
                entry_key TEXT NOT NULL,
                sort_order INTEGER NOT NULL DEFAULT 0,
                series_id INTEGER REFERENCES series (id) ON DELETE SET NULL,
                PRIMARY KEY (media_type, entry_key))''');
          await customStatement('''
              INSERT OR IGNORE INTO shelf_entries_v83
                (media_type, entry_key, sort_order, series_id)
              SELECT s.media_type,
                     CASE WHEN s.media_type = 'epub' THEN
                       COALESCE((SELECT eb.uid FROM epub_books eb
                                 WHERE eb.book_key = s.entry_key
                                   AND eb.uid != ''),
                                s.entry_key)
                     ELSE s.entry_key END,
                     s.sort_order, s.series_id
              FROM shelf_entries s''');
          await customStatement('DROP TABLE shelf_entries');
          await customStatement(
            'ALTER TABLE shelf_entries_v83 RENAME TO shelf_entries',
          );
        }
        if (await _tableExists('media_collection_items')) {
          await customStatement('''
              CREATE TABLE media_collection_items_v83 (
                collection_id INTEGER NOT NULL
                  REFERENCES media_collections (id) ON DELETE CASCADE,
                media_type TEXT NOT NULL,
                entry_key TEXT NOT NULL,
                sort_index INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (collection_id, media_type, entry_key))''');
          await customStatement('''
              INSERT OR IGNORE INTO media_collection_items_v83
                (collection_id, media_type, entry_key, sort_index)
              SELECT i.collection_id, i.media_type,
                     CASE WHEN i.media_type = 'epub' THEN
                       COALESCE((SELECT eb.uid FROM epub_books eb
                                 WHERE eb.book_key = i.entry_key
                                   AND eb.uid != ''),
                                i.entry_key)
                     ELSE i.entry_key END,
                     i.sort_index
              FROM media_collection_items i''');
          await customStatement('DROP TABLE media_collection_items');
          await customStatement(
            'ALTER TABLE media_collection_items_v83 '
            'RENAME TO media_collection_items',
          );
        }
        if (await _tableExists('media_collections')) {
          // frozen-migration-literal（BUG-1489）：下面这两处 `'epub|'` 是
          // **冻结历史串**，绝不能换成 `MediaKind.epub.dbValue`。迁移步读写的
          // 是「升到 v83 那一刻磁盘上真实存在」的形态：`LIKE 'epub|%'` 认老行、
          // `substr(cover_source, 6)`（6 = len('epub|') + 1）切 bookKey。引用
          // 运行时枚举串后，谁改了 dbValue 这段历史迁移就跟着漂——老库匹配不上、
          // 换键静默不做，而同一步里不带前缀的 shelf_entries /
          // media_collection_items 照常换成了 uid，cover_source 从此永久悬空。
          await customStatement('''
              UPDATE media_collections SET cover_source = 'epub|' ||
                (SELECT eb.uid FROM epub_books eb
                 WHERE eb.book_key = substr(cover_source, 6)
                   AND eb.uid != '')
              WHERE cover_source LIKE 'epub|%'
                AND EXISTS (SELECT 1 FROM epub_books eb
                            WHERE eb.book_key = substr(cover_source, 6)
                              AND eb.uid != '')''');
        }
      }
      // v85（BUG-1542）：video_books 加 last_played_at，给「有进度」这个事实
      // 补上时刻维度——合集续播锚点从此是「用户刚才在看哪一集」，不再靠「排序
      // 位置最靠后的有痕迹成员」瞎猜。
      //
      // 存量回填：从 video_watch_statistics 取每个 bookUid 的 max(last_modified)
      // （v39 起该表按 bookUid 键控）。这是磁盘上唯一可得的历史近似——不回填的话
      // 老库要等每一集都被重看一遍才恢复正确，而回填后用户现有库当场就对。回填不
      // 到的成员留 NULL，[continueMemberIndex] 对「全员无时刻」自动退回旧的位置
      // 口径（逐字节等价旧行为），对「部分有时刻」优先信有时刻的一侧。
      if (due(85) &&
          await _tableExists('video_books') &&
          !await _columnExists('video_books', 'last_played_at')) {
        // 列定义已随 v183 H1 删掉（进度搬进 video_progress）：阶梯这一步按 v85 的形状
        // 写死 DDL，v183 的 `h1/progress` 段读完它再删。
        await customStatement(
          'ALTER TABLE video_books ADD COLUMN last_played_at INTEGER NULL',
        );
        if (await _tableExists('video_watch_statistics')) {
          await customStatement('''
              UPDATE video_books SET last_played_at = (
                SELECT MAX(w.last_modified) FROM video_watch_statistics w
                WHERE w.book_uid = video_books.book_uid
                  AND w.last_modified > 0)
              WHERE EXISTS (
                SELECT 1 FROM video_watch_statistics w
                WHERE w.book_uid = video_books.book_uid
                  AND w.last_modified > 0)''');
        }
      }
      if (due(86)) {
        // v86（TODO-2837 主副字幕分开调轴）：video_books 加 secondary_delay_ms、
        // media_collections 加 secondary_subtitle_delay_ms，给副字幕一套独立于
        // 主字幕的两层调轴（per-book + 系列级，镜像 v52 的 delay_ms /
        // subtitle_delay_ms 结构）。无损迁移：两列 nullable 无 default → 旧库
        // 既有行全 NULL = 副字幕继续跟随主字幕调轴（v86 前主副共用一个 offset
        // 的行为逐字节保留，Never break userspace）；用户单独调过副轨后才落
        // 非 NULL 值。守卫幂等（fresh DB 已由 onCreate 建好，重复升级
        // _columnExists 短路 no-op）。
        if (await _tableExists('video_books') &&
            !await _columnExists('video_books', 'secondary_delay_ms')) {
          // 列定义已随 v183 F5b 删掉（并进 video_playback_settings）：阶梯这一步按
          // v86 的形状写死 DDL，v183 的 `f5b/state` 段读完它再删。
          await customStatement(
            'ALTER TABLE video_books ADD COLUMN secondary_delay_ms INTEGER NULL',
          );
        }
        if (await _tableExists('media_collections') &&
            !await _columnExists(
              'media_collections',
              'secondary_subtitle_delay_ms',
            )) {
          await m.addColumn(
            mediaCollections,
            mediaCollections.secondarySubtitleDelayMs,
          );
        }
      }
      if (due(87)) {
        // v87（内容语言字体链）：dictionary_metadata 加 language_override、
        // epub_books 加 language，给「这份内容是什么语言」一个可持久化的真值，
        // 供 content_font_chain 选字体链。
        //
        // 无损：两列 nullable 无 default → 旧库既有行全 NULL = 语言未知 =
        // 不写 font-family = 逐字节保留 v87 前的渲染（Never break userspace）。
        // 书的 language 由导入时的 dc:language 回填，存量书在下次打开时不会
        // 自动回填（不扫全库），用户可手动指定；词典的自动值走 metadataJson
        // 的 sourceLanguage，重导即有。守卫幂等（fresh DB 由 onCreate 建好，
        // 重复升级 _columnExists 短路 no-op）。
        if (await _tableExists('dictionary_metadata') &&
            !await _columnExists('dictionary_metadata', 'language_override')) {
          await m.addColumn(
            dictionaryMetadata,
            dictionaryMetadata.languageOverride,
          );
        }
        if (await _tableExists('epub_books') &&
            !await _columnExists('epub_books', 'language')) {
          await m.addColumn(epubBooks, epubBooks.language);
        }
      }
      if (due(88)) {
        // v88（内容语言字体链·其余三类资源）：视频（字幕字体链）、字幕书/
        // 有声书、galgame 各加同款 language 覆盖列。
        //
        // **必须是 v88 而不是并进上面的 v87**：v87 已经随内容语言字体链那批
        // 改动落在 develop 上跑了一整天，预发布/debug 通道与本机开发库都已经
        // 把 user_version 写成 87。塞进 `from < 87` 的列对这些库永远不会执行。
        // 实测（变异测试）下的表现是两种都很坏：读路径不抛，`language` 一律
        // 读成 NULL——功能像「设了没反应」一样静默死掉；而写路径
        // （updateVideoBookLanguage 等生成 `SET language = ?`）直接撞
        // no such column。已发布的版本号是只读的，加列只能往上开新台阶。
        //
        // 无损：三列 nullable 无 default → 旧库既有行全 NULL = 语言未知 =
        // 各消费方保持原有渲染，零破坏。守卫幂等（fresh DB 由 onCreate 建好，
        // 重复升级 _columnExists 短路 no-op）。
        if (await _tableExists('video_books') &&
            !await _columnExists('video_books', 'language')) {
          await m.addColumn(videoBooks, videoBooks.language);
        }
        if (await _tableExists('srt_books') &&
            !await _columnExists('srt_books', 'language')) {
          await m.addColumn(srtBooks, srtBooks.language);
        }
        if (await _tableExists('galgames') &&
            !await _columnExists('galgames', 'language')) {
          await m.addColumn(galgames, galgames.language);
        }
      }
      if (due(89)) {
        // v89（漫画作品页·每章状态）：新表 manga_chapter_states，把「章」从
        // `MihonLibraryEntry.currentChapterIndex` 这个单 int 升成一等实体。
        //
        // 无损：纯新增表，不动任何既有表和列。旧库升级后表为空 = 所有章都
        // 「无状态」= 作品页章节列表全显示未读、继续阅读回退到
        // `currentChapterIndex`（沿 v88 前的行为），零破坏。
        //
        // 幂等：fresh DB 由 onCreate 的 createAll 建好；重复升级被
        // `_tableExists` 短路 no-op。
        if (!await _tableExists('manga_chapter_states')) {
          await m.createTable(mangaChapterStates);
        }
      }
      if (due(90)) {
        // v90（统一代理）：下载域独立的代理三态（`download_network_proxy_mode`
        // auto/direct/custom + `download_custom_proxy`）已删除，全应用只剩系统
        // 设置里的一个代理项（`update_custom_proxy`，键名历史遗留、冻结不改），
        // 留空 = 自动（env > 系统代理 > 直连）。
        //
        // 归并规则（never break userspace）：用户在下载页显式选了 custom 且填了
        // 地址、而全局项仍为空 → 把地址搬进全局项，升级后搜番剧/字幕继续走
        // 同一个代理。全局已有值以全局为准；mode 是 auto/direct 的没有可搬的
        // 东西（direct 用户升级后跟随「自动」——这是产品决定，不是数据丢失）。
        // 搬完删两行死键及其 pref Profile 副本，迁移一次性、幂等。
        //
        // 与 v63 同范式：读 + 写 + 删同一个事务，任一步失败整体回滚、
        // user_version 停在旧版供重试。值编码沿用 PreferencesRepository 的
        // `s:` 字符串前缀。
        await transaction(() async {
          if (await _tableExists('preferences')) {
            final List<QueryRow> rows = await customSelect(
              'SELECT key, value FROM preferences WHERE key IN '
              "('download_network_proxy_mode', 'download_custom_proxy', "
              "'update_custom_proxy')",
            ).get();
            final Map<String, String> legacy = <String, String>{
              for (final QueryRow row in rows)
                row.read<String>('key'): row.read<String>('value'),
            };
            final String downloadProxy =
                (legacy['download_custom_proxy'] ?? 's:').substring(2).trim();
            final bool globalEmpty = (legacy['update_custom_proxy'] ?? 's:')
                .substring(2)
                .trim()
                .isEmpty;
            if (legacy['download_network_proxy_mode'] == 's:custom' &&
                downloadProxy.isNotEmpty &&
                globalEmpty) {
              await customStatement(
                'INSERT OR REPLACE INTO preferences (key, value) '
                "VALUES ('update_custom_proxy', ?)",
                <Object?>['s:$downloadProxy'],
              );
            }
            await customStatement(
              'DELETE FROM preferences WHERE key IN '
              "('download_network_proxy_mode', 'download_custom_proxy')",
            );
          }
          if (await _tableExists('profile_settings')) {
            await customStatement(
              'DELETE FROM profile_settings '
              "WHERE category = 'pref' AND key IN "
              "('download_network_proxy_mode', 'download_custom_proxy')",
            );
          }
        });
      }
      if (due(91)) {
        // v91（合集级字幕偏好）：media_collections 加 subtitle_language、
        // subtitle_release_group，给「这个系列默认用哪种语言 / 哪个字幕组的
        // 字幕」一个系列级真值（镜像 v52 subtitle_delay_ms 的「系列共享、
        // nullable」结构）。无损迁移：两列 nullable 无 default → 旧库既有行
        // 全 NULL = 没人配过 = 消费方回退视频内容语言链 / 默认选轨，逐字节
        // 保留 v91 前行为（Never break userspace）；绝不回填 ja。守卫幂等
        // （fresh DB 已由 onCreate 建好，重复升级 _columnExists 短路 no-op）。
        if (await _tableExists('media_collections') &&
            !await _columnExists('media_collections', 'subtitle_language')) {
          await m.addColumn(
            mediaCollections,
            mediaCollections.subtitleLanguage,
          );
        }
        if (await _tableExists('media_collections') &&
            !await _columnExists(
              'media_collections',
              'subtitle_release_group',
            )) {
          await m.addColumn(
            mediaCollections,
            mediaCollections.subtitleReleaseGroup,
          );
        }
      }
      if (due(92)) {
        // v92（统计域根本性重构）：学习统计唯一事实表 study_segments +
        // 按媒体身份的删除墓碑 study_segment_tombstones（表注释见 tables.dart）。
        //
        // 无损：纯新增两表，旧四张投影表（reading_statistics / video_watch_statistics
        // / reading_hourly_logs / video_hourly_logs）与 activity_events **原样保留、
        // 冻结为 legacy**——不迁移、不改写、不删。读取侧并集 legacy + 新表；写入面
        // 自本版起只写新表。不迁移的理由：日汇总行没 hour、小时行没 title，任何
        // 合成都得丢一维或双计（Never break userspace = 老数字一个字节不动）。
        //
        // 幂等：fresh DB 由 onCreate 的 createAll 建好；重复升级被 _tableExists
        // 短路 no-op；索引按声明幂等补建（[_createDeclaredIndexes]）。
        if (!await _tableExists('study_segments')) {
          await m.createTable(studySegments);
        }
        if (!await _tableExists('study_segment_tombstones')) {
          await m.createTable(studySegmentTombstones);
        }
        await _createDeclaredIndexes();
      }
      if (due(93)) {
        // v93（网页播放器自动制卡队列）：新表 web_mine_queue，设备本地、无 FK、
        // 无索引（队列量级为几十行）。守卫幂等（fresh DB 由 onCreate 建好）。
        if (!await _tableExists('web_mine_queue')) {
          await m.createTable(webMineQueue);
        }
      }
      if (due(94)) {
        // v94（刮削重设计 P1，BUG-2003）：video_download_jobs /
        // video_download_subscriptions 各加 identity_json——发现页完整身份
        // （原名/别名/全部外部 id）的 JSON 快照，让刮削与字幕不再从
        // 「显示名 + 单 id」的残渣里重新猜身份。无损：nullable 无 default，
        // 旧行全 NULL = 走旧行为。守卫幂等（fresh DB 由 onCreate 建好）。
        if (await _tableExists('video_download_jobs') &&
            !await _columnExists('video_download_jobs', 'identity_json')) {
          await m.addColumn(videoDownloadJobs, videoDownloadJobs.identityJson);
        }
        if (await _tableExists('video_download_subscriptions') &&
            !await _columnExists(
              'video_download_subscriptions',
              'identity_json',
            )) {
          await m.addColumn(
            videoDownloadSubscriptions,
            videoDownloadSubscriptions.identityJson,
          );
        }
      }
      if (due(95)) {
        // v95（库页/详情页技术规格标注）：新表 video_file_specs，缓存 ffprobe 探到的
        // 分辨率 / HDR 色彩标签 / 编码 / 色深 / 帧率 / 音轨 / 字幕轨。身份键是**文件
        // 路径**而非 bookUid——一个 video_books 行可能是多集播放列表，各集规格不同
        // （详见 tables.dart 的表注释）。
        // 无损：纯新增表，不动任何既有表和列；旧库升级后表为空 = 规格未探，UI 不显示
        // 角标，与升级前行为一致，探测队列会按需回填。
        // 幂等：fresh DB 由 onCreate 的 createAll 建好；重复升级被 `_tableExists` 短路。
        if (!await _tableExists('video_file_specs')) {
          await m.createTable(videoFileSpecs);
        }
      }
      if (due(96)) {
        // v96（BUG-2158 词典折叠三态）：dictionary_metadata 加
        // expanded_languages_json，给「用户显式展开」一个可持久化的态。
        //
        // 为什么只能开新台阶而不是塞进 from < 95：已发布的版本号是只读的
        // （v88 那步的注释里记着这条教训的实测代价）——已经跑过 95 的库不会再
        // 执行 `from < 95`，那批用户的写路径会直接撞 no such column。
        //
        // 无损：列有 default '[]' → 旧库既有行升级后全是空名单 = 全部「继承」
        // = 逐字节保持 v96 前的折叠行为（Never break userspace）。
        // 幂等：fresh DB 由 onCreate 的 createAll 建好；重复升级被
        // _columnExists 短路。
        if (await _tableExists('dictionary_metadata') &&
            !await _columnExists(
              'dictionary_metadata',
              'expanded_languages_json',
            )) {
          await m.addColumn(
            dictionaryMetadata,
            dictionaryMetadata.expandedLanguagesJson,
          );
        }
      }
      if (due(97)) {
        // v97（schema 漂移修补，BUG-2162）：真实用户库 user_version 已是 95，却缺
        // v52 / v57 / v87 / v88 四级台阶的产物——epub_books / dictionary_metadata /
        // video_books / srt_books / galgames 的 language 系列列、media_collections 的
        // audio_track_id + subtitle_delay_ms、两张墓碑表的 removed_at 没改名
        // deleted_at。这个库的版本号是在另一条并行迁移史上被写到那些数字之上的
        // （本仓与上游的 schema 号曾重号），`from < N` 对它永远不会再进；表现是
        // 导入书 INSERT epub_books(... language) 直接 no such column，整个导入失败。
        // 已发布的版本号只读（v88 注释的规则），唯一修法是开新台阶把那几步**幂等
        // 重放**一次：每条都有 _columnExists 守卫，正常升级路径上来的库全部短路
        // no-op；漂移库补齐后与 fresh 库同形。多余列（漂移库里另一条史留下的
        // video_download_jobs.episode 等）不动——SQLite 多一列无害，删列有丢数据风险。
        await _replayColumnStepsForDriftedSchema(m);
      }
      if (due(98)) {
        if (await _tableExists('video_books') &&
            !await _columnExists('video_books', 'video_grouping_mode')) {
          await m.addColumn(videoBooks, videoBooks.videoGroupingMode);
        }
        // 来源分组偏好独立于网络配置；已有来源继续按作品识别。
        if (await _tableExists('media_sources') &&
            !await _columnExists('media_sources', 'video_grouping_mode')) {
          await m.addColumn(mediaSources, mediaSources.videoGroupingMode);
        }
        if (await _tableExists('media_collections') &&
            !await _columnExists('media_collections', 'source_folder_path')) {
          await m.addColumn(
            mediaCollections,
            mediaCollections.sourceFolderPath,
          );
        }
      }
      if (due(99)) {
        // 刮削 C 二期：来源级资料语言覆盖 + 作品级字段锁。两列都是可空
        // 文本，NULL = 沿用既有行为（跟随全局 locale / 无锁），存量库无需回填。
        if (await _tableExists('video_source_scrape_settings') &&
            !await _columnExists(
              'video_source_scrape_settings',
              'metadata_locale',
            )) {
          await m.addColumn(
            videoSourceScrapeSettings,
            videoSourceScrapeSettings.metadataLocale,
          );
        }
        if (await _tableExists('video_metadata_works') &&
            !await _columnExists('video_metadata_works', 'locked_fields')) {
          await m.addColumn(
            videoMetadataWorks,
            videoMetadataWorks.lockedFields,
          );
        }
      }
      if (due(100)) {
        // v100（语言级 Profile 绑定）：新表 language_profiles，把「这种内容语言用
        // 哪个 Profile」补进 Profile 的自动解析链（book > language > mediaType >
        // active）。与 v95 同款的纯新增表范式。
        //
        // 无损：旧库升级后表为空 = 没有任何语言绑定 = 解析链在语言这一级恒空转、
        // 直接落到 mediaType，与升级前逐字节一致（Never break userspace）。
        // 幂等：fresh DB 由 onCreate 的 createAll 建好；重复升级被 _tableExists 短路。
        if (!await _tableExists('language_profiles')) {
          await m.createTable(languageProfiles);
        }
        // 索引声明在表类上（`@TableIndex`），建表后按声明补建。
        await _createDeclaredIndexes();
      }
      if (due(101)) {
        // v101（词典改名）：dictionary_metadata 加 display_name——用户给词典
        // 起的显示名。真名 `name` 是主键 + 磁盘目录名 + 引擎装载路径 + 一串
        // 外键（CSS map key / 样式规则 / data-dictionary 选择器 / 媒体 URL /
        // Anki token / 同步资产名），冻结不动，只加显示层覆盖（见 tables.dart
        // 该列的注释）。
        //
        // 无损：nullable 无 default → 旧库既有行全 NULL = 没改过名 = 显示真名
        // = 逐字节保留 v101 前的渲染。守卫幂等（fresh DB 由 onCreate 建好，
        // 重复升级 _columnExists 短路 no-op）。
        if (await _tableExists('dictionary_metadata') &&
            !await _columnExists('dictionary_metadata', 'display_name')) {
          await m.addColumn(dictionaryMetadata, dictionaryMetadata.displayName);
        }
      }
      if (due(102)) {
        // v102（统一更新提醒）：新表 update_feed_entries，四个域（番剧新集 /
        // 漫画新章 / 漫画扩展新版 / app 新版）投递到同一条事件流。与 v95、v100
        // 同款的纯新增表范式。
        //
        // 无损：旧库升级后表为空 = 一条提醒都没有 = 红点恒 0、更新页空列表，
        // 与升级前逐字节一致；已有的首页「已更新未看」行是独立现算逻辑，不读本表。
        // 幂等：fresh DB 由 onCreate 的 createAll 建好；重复升级被 _tableExists 短路。
        if (!await _tableExists('update_feed_entries')) {
          await m.createTable(updateFeedEntries);
        }
        // 未读计数与按域分组是仅有的两种读法，一条复合索引兜住；索引声明在
        // UpdateFeedEntries 上，建表后按声明补建。
        await _createDeclaredIndexes();
      }
      if (due(103)) {
        // v103（漫画先下载再读）：新表 manga_download_jobs——在线章节 /
        // mokuro.moe 卷的持久化下载队列。与 v100、v102 同款的纯新增表范式。
        //
        // 无损：旧库升级后表为空 = 一个任务都没有 = 下载 worker 空转，与升级前
        // 逐字节一致；在线阅读改走本地目录是 B2 阶段的事，本步只加表。
        // 幂等：fresh DB 由 onCreate 的 createAll 建好；重复升级被 _tableExists 短路。
        if (!await _tableExists('manga_download_jobs')) {
          await m.createTable(mangaDownloadJobs);
        }
        // 索引声明在表类上（`@TableIndex`），建表后按声明补建。
        await _createDeclaredIndexes();
      }
      if (due(104)) {
        if (!await _tableExists('collection_book_aliases')) {
          await m.createTable(collectionBookAliases);
        }
      }
      if (due(105)) {
        // v105（统计按 Profile 隔离）：`study_segments` / `galgame_sessions`
        // 加分区列 profile_id；`study_segment_tombstones` 主键并入 profile_id
        // （PK 变 = 重建表）。存量行全部归到升级那一刻激活的 Profile（没有
        // 激活的取最早建的；一个都没有就建 'Default'——升级前的历史必须有
        // 归属，否则新 Profile 一建，旧统计对谁都不可见）。
        //
        // legacy 四张投影表 + activity_events 不加列（冻结只读）：同一 Profile
        // 记进偏好 `stats_legacy_profile_id`，读取面只对它露出 legacy 行。
        final int owner = await _statOwnerProfileForV105();
        if (await _tableExists('study_segments') &&
            !await _columnExists('study_segments', 'profile_id')) {
          await m.addColumn(studySegments, studySegments.profileId);
          await customStatement(
            'UPDATE study_segments SET profile_id = ?',
            <Object>[owner],
          );
        }
        if (await _tableExists('galgame_sessions') &&
            !await _columnExists('galgame_sessions', 'profile_id')) {
          await m.addColumn(galgameSessions, galgameSessions.profileId);
          await customStatement(
            'UPDATE galgame_sessions SET profile_id = ?',
            <Object>[owner],
          );
        }
        if (await _tableExists('study_segment_tombstones') &&
            !await _columnExists('study_segment_tombstones', 'profile_id')) {
          await customStatement('''
              CREATE TABLE study_segment_tombstones_v105 (
                profile_id INTEGER NOT NULL DEFAULT 0,
                media_kind TEXT NOT NULL,
                media_key TEXT NOT NULL,
                deleted_at INTEGER NOT NULL,
                PRIMARY KEY (profile_id, media_kind, media_key))''');
          await customStatement(
            'INSERT OR IGNORE INTO study_segment_tombstones_v105 '
            '(profile_id, media_kind, media_key, deleted_at) '
            'SELECT ?, media_kind, media_key, deleted_at '
            'FROM study_segment_tombstones',
            <Object>[owner],
          );
          await customStatement('DROP TABLE study_segment_tombstones');
          await customStatement(
            'ALTER TABLE study_segment_tombstones_v105 '
            'RENAME TO study_segment_tombstones',
          );
        }
        // 分区索引（声明在 StudySegments / GalgameSessions 上）随加列补建；
        // 部分迁移的老库可能缺这两张表，按表与列存在性跳过。
        await _createDeclaredIndexes();
        if (owner > 0 && await _tableExists('preferences')) {
          await customStatement(
            'INSERT OR REPLACE INTO preferences ("key", "value", updated_at) '
            'VALUES (?, ?, ?)',
            <Object>[
              kStatLegacyProfileIdPrefKey,
              owner.toString(),
              DateTime.now().millisecondsSinceEpoch,
            ],
          );
        }
      }
      if (due(106)) {
        // v106（AniDB 文件级身份持久化）：新表 anidb_file_identities，与
        // v103 / v104 同款的纯新增表范式。无损：旧库升级后表为空，下一次
        // 刮削按需回填。幂等：fresh DB 由 onCreate 的 createAll 建好；重复
        // 升级被 _tableExists 短路。
        if (!await _tableExists('anidb_file_identities')) {
          await m.createTable(anidbFileIdentities);
        }
        // 索引声明在表类上（`@TableIndex`），建表后按声明补建。
        await _createDeclaredIndexes();
      }
      if (due(107)) {
        // v107（视频在线源扩展）：Mihon 扩展三张表加 media_kind 列，把
        // Aniyomi 视频扩展与漫画扩展分片在同一套表里（仓库索引格式同源、
        // 宿主运行时同一个）。存量行全是漫画，列默认值 'manga' 即历史事实，
        // 无需回填。幂等：fresh 库由 createAll 带列建表；重复升级被
        // _columnExists 短路；部分表形态的种子库先查 _tableExists。
        if (await _tableExists('manga_extension_stores') &&
            !await _columnExists('manga_extension_stores', 'media_kind')) {
          await m.addColumn(
            mangaExtensionStores,
            mangaExtensionStores.mediaKind,
          );
        }
        if (await _tableExists('manga_extensions') &&
            !await _columnExists('manga_extensions', 'media_kind')) {
          await m.addColumn(mangaExtensions, mangaExtensions.mediaKind);
        }
        if (await _tableExists('manga_online_sources') &&
            !await _columnExists('manga_online_sources', 'media_kind')) {
          await m.addColumn(mangaOnlineSources, mangaOnlineSources.mediaKind);
        }
      }
      if (due(108)) {
        // v108（AniDB 对齐 Shoko）：anidb_file_identities 加 miss_attempts，
        // 记 AniDB FILE 回 320「未收录」的连续复查次数（对齐 Shoko
        // MaxAutoScanAttemptsPerFile 上限，识别成功时归零）。存量行默认 0
        // 即「尚未计数」，无需回填。幂等：fresh 库由 createAll 带列建表；
        // 重复升级被 _columnExists 短路；缺表的种子库先查 _tableExists。
        if (await _tableExists('anidb_file_identities') &&
            !await _columnExists('anidb_file_identities', 'miss_attempts')) {
          await m.addColumn(
            anidbFileIdentities,
            anidbFileIdentities.missAttempts,
          );
        }
      }
      if (due(109)) {
        // v109（AniDB 对齐 Shoko，集级）：anidb_file_identities 加
        // episode_aired_at（UDP EPISODE 的集播出日，供 AniDB 集 → TMDB 集按
        // 「播出日 + 标题」逐集链接；存量行 null，sweep 时补问一次回填），
        // 以及 FILE 掩码扩展后多出的 other_episodes（一文件多集）/
        // is_deprecated / file_state（CRC 正误、文件版本）。存量行取默认值即
        // 「未知」，下次识别时随 FILE 应答一起落。幂等守卫同 v108。
        if (await _tableExists('anidb_file_identities')) {
          if (!await _columnExists(
            'anidb_file_identities',
            'episode_aired_at',
          )) {
            await m.addColumn(
              anidbFileIdentities,
              anidbFileIdentities.episodeAiredAt,
            );
          }
          if (!await _columnExists('anidb_file_identities', 'other_episodes')) {
            await m.addColumn(
              anidbFileIdentities,
              anidbFileIdentities.otherEpisodes,
            );
          }
          if (!await _columnExists('anidb_file_identities', 'is_deprecated')) {
            await m.addColumn(
              anidbFileIdentities,
              anidbFileIdentities.isDeprecated,
            );
          }
          if (!await _columnExists('anidb_file_identities', 'file_state')) {
            await m.addColumn(
              anidbFileIdentities,
              anidbFileIdentities.fileState,
            );
          }
        }
        // 分集行带上绑定文件的 AniDB 集身份（eid / 原生集号 / TMDB 链接评级），
        // Shoko 的 CrossRef_AniDB_TMDB_Episode 在本仓的落点；存量行 null，
        // 下次刮削时随绑定一起写。
        if (await _tableExists('video_metadata_episodes')) {
          if (!await _columnExists(
            'video_metadata_episodes',
            'anidb_episode_id',
          )) {
            await m.addColumn(
              videoMetadataEpisodes,
              videoMetadataEpisodes.anidbEpisodeId,
            );
          }
          if (!await _columnExists(
            'video_metadata_episodes',
            'anidb_episode_number',
          )) {
            await m.addColumn(
              videoMetadataEpisodes,
              videoMetadataEpisodes.anidbEpisodeNumber,
            );
          }
          if (!await _columnExists(
            'video_metadata_episodes',
            'anidb_match_rating',
          )) {
            await m.addColumn(
              videoMetadataEpisodes,
              videoMetadataEpisodes.anidbMatchRating,
            );
          }
        }
      }
      if (due(110)) {
        // v110：video_metadata_episodes.book_uid 去掉列级 UNIQUE——AniDB
        // FILE 给出的「一文件多集」（`01-02` 合集文件）要绑到两条分集行，
        // Shoko `CrossRef_File_Episode` 一文件多集。列级 UNIQUE 是内联约束、
        // SQLite 不能单独 DROP，走 alterTable 按当前 Dart 定义重建 + 按列名拷
        // 贝（v67 先例），`id` 原值保留所以四张以 id 引用的子表（identities /
        // credits / images CASCADE、sidecar SET NULL）不悬空；FK OFF/ON 夹住
        // 重建（v57 先例），否则 DROP 旧表会级联清空子表。幂等守卫：只在
        // 自动唯一索引仍只覆盖 book_uid 时才重建，mid-ladder 由 createTable
        // fresh 建出的表已是新 shape 直接短路。
        if (await _tableExists('video_metadata_episodes') &&
            await _hasUniqueIndexOnColumn(
              'video_metadata_episodes',
              'book_uid',
            )) {
          final bool foreignKeysWereOn = await _foreignKeysEnabled();
          await customStatement('PRAGMA foreign_keys = OFF');
          try {
            await m.alterTable(TableMigration(videoMetadataEpisodes));
            if (await _tableExists('video_metadata_seasons') &&
                await _tableExists('video_books')) {
              final List<QueryRow> violations = await customSelect(
                'PRAGMA foreign_key_check(video_metadata_episodes)',
              ).get();
              if (violations.isNotEmpty) {
                throw StateError(
                  'v110 migration left ${violations.length} FK '
                  'violations in video_metadata_episodes',
                );
              }
            }
          } finally {
            if (foreignKeysWereOn) {
              await customStatement('PRAGMA foreign_keys = ON');
            }
          }
        }
        await _createDeclaredIndexes();
      }
      if (due(111)) {
        // v111：① anidb_file_identities.anime_type——FILE amask 取回的 AniDB
        // 动画类型，Shoko 的作品形态来源（存量行 ''，下次 FILE 命中时补）；
        // ② video_episode_binding_overrides——用户手动钉死的文件 → 季集绑定
        // （Shoko UserVerified），刮削时最高优先级、每次重刮都保留。
        if (await _tableExists('anidb_file_identities') &&
            !await _columnExists('anidb_file_identities', 'anime_type')) {
          await m.addColumn(anidbFileIdentities, anidbFileIdentities.animeType);
        }
        if (!await _tableExists('video_episode_binding_overrides')) {
          await m.createTable(videoEpisodeBindingOverrides);
        }
      }
      if (due(112)) {
        // v112：manga_reader_overrides——漫画阅读器的每作品稀疏覆盖（Mihon
        // 对齐的阅读模式/缩放/裁边等），全局默认仍落 preferences。存量的
        // epub_books.manga_reading_mode 不改写，按书搬成一条稀疏覆盖，旧列
        // 留给旧版本读。幂等守卫同 v108。
        if (!await _tableExists('manga_reader_overrides')) {
          await m.createTable(mangaReaderOverrides);
        }
        if (await _tableExists('epub_books') &&
            await _columnExists('epub_books', 'manga_reading_mode') &&
            await _columnExists('epub_books', 'uid')) {
          final List<QueryRow> legacy = await customSelect(
            "SELECT uid, manga_reading_mode FROM epub_books "
            "WHERE uid != '' AND format = 'manga'",
          ).get();
          for (final QueryRow row in legacy) {
            final String? mode = row.readNullable<String>('manga_reading_mode');
            // `manga_reading_mode` 为 NULL / 空 = 这本书从没被单独设过，语义是
            // 「跟随全局」。给它写一行 `{'autoMode': true}` 等于把每一本存量漫画
            // 都钉成自动判定：此后用户改全局阅读模式，对全部存量书永久不再生效。
            // 而且覆盖表本该是**稀疏**的（PR 说明也这么写），逐本写行会让每本书
            // 各多一次 sidecar 资产上传与一条互联 wire 条目。
            if (mode != 'spread' && mode != 'webtoon') continue;
            await into(mangaReaderOverrides).insert(
              MangaReaderOverridesCompanion.insert(
                bookUid: row.read<String>('uid'),
                overridesJson: Value(
                  jsonEncode(<String, Object?>{
                    'autoMode': false,
                    'mode': mode,
                  }),
                ),
                updatedAt: 0,
              ),
              mode: InsertMode.insertOrIgnore,
            );
          }
        }
      }
      if (due(113)) {
        // v113：galgame_sessions.game_id 去掉 `REFERENCES galgames ON DELETE
        // CASCADE`（改逻辑外键），并加 game_title 快照列。此前从库移除游戏会经
        // cascade 删光它在**所有 Profile** 下的游玩会话——不勾「同时删除统计数据」
        // 也丢游玩时长。内联 FK 约束 SQLite 不能单独 DROP，走 alterTable 按当前
        // Dart 定义重建 + 按列名拷贝（v110 先例），`id` 原值保留，表上既有索引
        // 由 alterTable 按 sqlite_master 原文重建；存量会话的游戏都还在库里（旧
        // cascade 保证没有孤儿），game_title 取默认空串即可。
        // 没有表引用 galgame_sessions，FK OFF/ON 夹住只是沿用重建惯例。幂等
        // 守卫：只在还挂着 FK 或缺 game_title 时重建，mid-ladder 由 createTable
        // fresh 建出的表已是新 shape 直接短路。
        if (await _tableExists('galgame_sessions') &&
            (await _hasForeignKeys('galgame_sessions') ||
                !await _columnExists('galgame_sessions', 'game_title'))) {
          final bool foreignKeysWereOn = await _foreignKeysEnabled();
          await customStatement('PRAGMA foreign_keys = OFF');
          try {
            await m.alterTable(
              TableMigration(
                galgameSessions,
                // device_id 是 v189 才加的列：老表重建成当前形状时同样没有源列可抄。
                newColumns: [
                  galgameSessions.gameTitle,
                  galgameSessions.deviceId,
                ],
              ),
            );
          } finally {
            if (foreignKeysWereOn) {
              await customStatement('PRAGMA foreign_keys = ON');
            }
          }
        }
      }
      if (due(114)) {
        // v114：favorite_words 加收藏上下文（原句 + 定位锚点四列）。存量行
        // 取默认 '' / null——旧收藏本来就没记，不回填。幂等守卫同 v111。
        if (await _tableExists('favorite_words')) {
          if (!await _columnExists('favorite_words', 'sentence')) {
            await m.addColumn(favoriteWords, favoriteWords.sentence);
          }
          if (!await _columnExists('favorite_words', 'section_index')) {
            await m.addColumn(favoriteWords, favoriteWords.sectionIndex);
          }
          if (!await _columnExists('favorite_words', 'norm_char_offset')) {
            await m.addColumn(favoriteWords, favoriteWords.normCharOffset);
          }
          if (!await _columnExists('favorite_words', 'norm_char_length')) {
            await m.addColumn(favoriteWords, favoriteWords.normCharLength);
          }
        }
      }
      if (due(115)) {
        // v115（排行榜的两个本地事实；原定 v114，被并行合入的收藏上下文占用后顺延）：
        // ① epub_books.isbn——OPF dc:identifier 规范化后的 ISBN-13。存量书不在
        //   迁移里读文件（慢且解压目录可能不在），由引擎侧 backfillEpubIsbns
        //   只读 OPF 回填；这里只加列。
        // ② galgames.completed_at——进入「玩过」(play_status=2) 的毫秒戳。存量
        //   「玩过」取该游戏最后一次游玩会话的 end_ms（跨全部 Profile；v113 起
        //   会话不随游戏删，但此处按 game_id 关联的只会是仍在库的游戏）；一条
        //   会话都没有的留 NULL（= 日期未知）。
        // 幂等守卫：mid-ladder 由 createTable 按当前 Dart 定义建出的表已带列。
        if (await _tableExists('epub_books') &&
            !await _columnExists('epub_books', 'isbn')) {
          await m.addColumn(epubBooks, epubBooks.isbn);
        }
        if (await _tableExists('galgames') &&
            !await _columnExists('galgames', 'completed_at')) {
          await m.addColumn(galgames, galgames.completedAt);
        }
        if (await _tableExists('galgames') &&
            await _tableExists('galgame_sessions')) {
          await customStatement(
            'UPDATE galgames SET completed_at = '
            '(SELECT MAX(s.end_ms) FROM galgame_sessions AS s '
            'WHERE s.game_id = galgames.id) '
            'WHERE play_status = 2 AND completed_at IS NULL',
          );
        }
      }
      if (due(116)) {
        // v116（待发制卡队列；原定 v114，被并行合入的收藏上下文 v114 / 排行榜 v115
        // 占用后顺延）：设备端 pending_mine_queue（后端不可达/批量模式先入队
        // 稍后补发；载荷在 <support>/pending_mine_queue/<id>.json）。设备本地、
        // 无 FK；fresh DB 已由 onCreate 的 createAll 建好，_tableExists 守卫幂等。
        if (!await _tableExists('pending_mine_queue')) {
          await m.createTable(pendingMineQueue);
        }
      }
      if (due(117)) {
        // v117（Fushi SRS，docs/specs/2026-10-14-fushi-srs-design.md）：
        // profiles.uid（全局身份，存量行生成 UUIDv7）+ 八张 srs_* 表（三张同步事件表、
        // 不认识事件表、本机元信息 / 状态、两张可重建缓存）。全部幂等守卫。
        // profiles 表在迁移阶梯上可能不存在（老库在建它的那一步之后才补 / 合成库），
        // 与其它加列步同形：表不在就跳过加列 / 回填 / 索引，不得炸掉整条迁移。
        if (await _tableExists('profiles')) {
          if (!await _columnExists('profiles', 'uid')) {
            await m.addColumn(profiles, profiles.uid);
          }
          await _backfillProfileUids();
          await _createDeclaredIndexes();
        }
        // srs_* 表从 2026-10-23 起归 Rust 独占的 srs.db（docs/specs/2026-10-23-srs-rust-store.md），
        // 不再在 Drift 里声明；老库仍按当年的形状建出来（旧版本的一次性搬迁搬走后删除；新代不搬，
        // 主库里还有这些表时 SrsStorage.open 明确拒绝，见 fushi_engine srs_storage.dart）。
        await _createLegacySrsTables(kLegacySrsV117Tables);
        await _ensureSrsIndexes();
      }
      if (due(118)) {
        // v118：epub_books / srt_books / video_books 各加 local_added_at——「本机
        // 开始拥有该条目的时刻」，从 imported_at（原始入库时刻）里拆出来。此前
        // 一列两义：BUG-3452 / BUG-2463 让互联下载把 imported_at 写成对端入库
        // 时刻（展示 / 排序要的），而删除墓碑仲裁与首页「最近添加」要的是本机
        // 落地时刻，两者在下载行上不再相等。
        //
        // 回填 = imported_at：存量行里两者本就同义（本地导入 / 云同步拉下都写
        // 当时 now）。唯一例外是 BUG-3452（epub）/ BUG-2463（视频）合入后经互联
        // 下载的少量行——它们的 imported_at 已是对端时刻，库里没有任何列还记得
        // 本机落地时刻，无从区分，只能同样按 imported_at 回填（效果与升级前一致，
        // 不会更糟）；此后新落地的行由写入单点记真实的本机时刻。
        //
        // `WHERE local_added_at IS NULL` 让本步幂等，也覆盖迁移阶梯上按当前 Dart
        // 定义 createTable / 重建、列已在但值为空的表。表在阶梯上可能不存在
        // （合成库），与其它加列步同形跳过。
        // 三张表逐条写 addColumn（不收进循环）：schema doc 守卫按 `m.addColumn(x,
        // x.y)` 字面形态认列的落地版本。
        if (await _tableExists('epub_books')) {
          if (!await _columnExists('epub_books', 'local_added_at')) {
            await m.addColumn(epubBooks, epubBooks.localAddedAt);
          }
          await _backfillLocalAddedAt('epub_books');
        }
        if (await _tableExists('srt_books')) {
          if (!await _columnExists('srt_books', 'local_added_at')) {
            await m.addColumn(srtBooks, srtBooks.localAddedAt);
          }
          await _backfillLocalAddedAt('srt_books');
        }
        if (await _tableExists('video_books')) {
          if (!await _columnExists('video_books', 'local_added_at')) {
            await m.addColumn(videoBooks, videoBooks.localAddedAt);
          }
          await _backfillLocalAddedAt('video_books');
        }
      }
      if (due(119)) {
        // v119（视频字幕 AI 校对，docs/specs/2026-10-19-video-asr-llm-subtitle-
        // pipeline.md 第 3 节 S0）：
        // ① video_metadata_characters.original_name——角色日文原名（MAL
        //   name_kanji）。存量行留 NULL，下次刮削补上（upsert 只补空）。
        // ② video_subtitle_glossaries——作品级专名表（JSON + 来源指纹 +
        //   userEditedAt）。
        // 幂等守卫：表在阶梯上可能不存在（合成库）就跳过加列；mid-ladder 由
        // createTable 按当前 Dart 定义建出的表已带列。
        if (await _tableExists('video_metadata_characters') &&
            !await _columnExists(
              'video_metadata_characters',
              'original_name',
            )) {
          await m.addColumn(
            videoMetadataCharacters,
            videoMetadataCharacters.originalName,
          );
        }
        if (!await _tableExists('video_subtitle_glossaries')) {
          await m.createTable(videoSubtitleGlossaries);
        }
      }
      if (due(120)) {
        // v120（BUG-3543）：srs_field_edits 加前身链接的部分覆盖索引
        // idx_srs_field_edits_history_from（见 _ensureSrsIndexes）。只加索引、不动数据；
        // 全部 IF NOT EXISTS，幂等。v117 之前的库在 v117 步已建表连同全部索引，这里再
        // 跑一次也无害；表在阶梯上不存在（合成库）则跳过。
        if (await _tableExists('srs_field_edits')) {
          await _ensureSrsIndexes();
        }
      }
      if (due(121)) {
        // v121（Fushi SRS 多目录同步；原定 v119 / v120，被并行合入的视频字幕 AI 校对与
        // SRS 批量修复的索引步占用后顺延）：
        // srs_sent_batches——本机已冻结批次的留存，同一批次逐字节相同地传到每个同步目录
        // （云盘 / 互联 host / 本机 host 目录），到最近同步过的目录都确认为止。设备本地、
        // 不进备份、无外键；存量库没有留存可迁（旧版本冻结中的批次由 SrsDbStore 读本机
        // 状态时搬进来）。
        if (await _tableExists('srs_entities')) {
          await _createLegacySrsTables(const <String>['srs_sent_batches']);
        }
      }
      if (due(122)) {
        // v122：作品级「私密」标记表 media_privacy_flags（不上传排行榜、不推
        // Bangumi）。纯新表、不动数据；幂等守卫同 v119。
        if (!await _tableExists('media_privacy_flags')) {
          await m.createTable(mediaPrivacyFlags);
        }
      }
      if (due(123)) {
        // v123：srs_cards_cache.new_position——新卡出卡位置（卡片修改记录 `newPos`
        // 的生效值，「按词频重排新卡」写它）。这里只加列、留 NULL：旧版本设备可能已从
        // 对端收下 `newPos` 修改记录，那些卡由 SrsDbStore 打开时按本机缓存版本定向重算
        // （fushi_engine `SrsDbStore._upgradeCaches`）。幂等守卫同 v119。
        if (await _tableExists('srs_cards_cache') &&
            !await _columnExists('srs_cards_cache', 'new_position')) {
          await customStatement(
            'ALTER TABLE srs_cards_cache ADD COLUMN new_position INTEGER NULL',
          );
        }
      }
      if (due(124)) {
        // v124（AI 整理库，docs/specs/2026-10-20-ai-library-organize-design.md §5）：
        // ① media_collections.origin / organize_key / organize_aliases——合集由谁建
        //   归谁管 + 整理分组身份。存量行一律 `user`（分不清的宁可当用户的，整理器
        //   永不改它），目录自动合集（source_folder_path 非空）回填 `folder`。
        // ② collection_member_tombstones.organize_key / organize_merged——合集级删除
        //   哨兵上的分组键与「是被并掉还是用户删的」。存量 NULL / false。
        // ③ library_organize_runs / library_organize_changes——本机整理记录（设备本地）。
        // 幂等守卫同 v119。
        if (await _tableExists('media_collections')) {
          if (!await _columnExists('media_collections', 'origin')) {
            await m.addColumn(mediaCollections, mediaCollections.origin);
            await customStatement(
              "UPDATE media_collections SET origin = 'folder' "
              'WHERE source_folder_path IS NOT NULL',
            );
          }
          if (!await _columnExists('media_collections', 'organize_key')) {
            await m.addColumn(mediaCollections, mediaCollections.organizeKey);
          }
          if (!await _columnExists('media_collections', 'organize_aliases')) {
            await m.addColumn(
              mediaCollections,
              mediaCollections.organizeAliases,
            );
          }
        }
        if (await _tableExists('collection_member_tombstones') &&
            !await _columnExists(
              'collection_member_tombstones',
              'organize_key',
            )) {
          await m.addColumn(
            collectionMemberTombstones,
            collectionMemberTombstones.organizeKey,
          );
        }
        if (await _tableExists('collection_member_tombstones') &&
            !await _columnExists(
              'collection_member_tombstones',
              'organize_merged',
            )) {
          await m.addColumn(
            collectionMemberTombstones,
            collectionMemberTombstones.organizeMerged,
          );
        }
        if (!await _tableExists('library_organize_runs')) {
          await m.createTable(libraryOrganizeRuns);
        }
        if (!await _tableExists('library_organize_changes')) {
          await m.createTable(libraryOrganizeChanges);
        }
      }
      // v125–v131 是两条并行迁移史争用过的版本号（同 BUG-2335 / v97 的教训）：
      // develop 用 v125–v128 给了 SRS 索引 / 墓碑 published_at / 书签列 / 内置浏览器
      // 五张表；音乐 / 作品图谱分支（PR #2534）合入前在自己的阶梯上把 v125–v131 用给了
      // media_links / 音乐表 / 主题曲区间 / mined_sentences 定位列，合入时整体后移到
      // v129–v135。同一个库可能在两条阶梯之间来回被打开过，user_version 落在 125–131
      // 时无法判断走的是哪一条、缺的是哪一侧（develop 的 125–128 产物，或分支在
      // 128→131 时跳过的 media_links / 音乐表 / 主题曲区间）。所以这一段一律按
      // `from < 132` 补跑两侧的全部产物——每步都先判表 / 列 / 索引是否已存在，对按本
      // 阶梯正常走过来的库是空操作；mined_sentences 定位列由下面的 v132 补。
      if (due(132)) {
        // v125–v128，四步全部幂等，收在 _ensureV125ToV128Artifacts。
        await _ensureV125ToV128Artifacts(m);
      }
      if (due(132)) {
        // v129（跨模块作品图谱，docs/specs/2026-10-24-cross-media-links.md）：
        // media_links——本地条目之间的连接（手动连接 + 推断建议 + 否决墓碑），
        // 随互联同步与备份走。幂等守卫同 v119。
        if (!await _tableExists('media_links')) {
          await m.createTable(mediaLinks);
        }
      }
      if (due(132)) {
        // v130（音乐模块 P0，docs/specs/2026-10-23-music-module-design.md §10）：
        // 曲库目录 / 署名 / 歌词缓存 / MV 绑定 / 光盘来源 / 歌单 / 播放流十张新表。
        // 纯建表、不动既有数据；幂等守卫同 v119。
        for (final TableInfo<Table, Object?> table
            in <TableInfo<Table, Object?>>[
              musicTracks,
              musicAlbums,
              musicArtists,
              musicTrackCredits,
              musicLyrics,
              musicVideos,
              musicDiscSources,
              musicPlaylists,
              musicPlaylistEntries,
              musicPlayEvents,
            ]) {
          if (!await _tableExists(table.actualTableName)) {
            await m.createTable(table);
          }
        }
        await _createDeclaredIndexes();
      }
      if (due(132)) {
        // v131（作品图谱 L2，docs/specs/2026-10-24-cross-media-links.md §2）：
        // video_theme_song_spans——OP / ED 声纹比对结果的按集缓存（设备本地、纯缓存）。
        // 纯建表；幂等守卫同 v119。
        if (!await _tableExists('video_theme_song_spans')) {
          await m.createTable(videoThemeSongSpans);
        }
      }
      if (due(132)) {
        // v132（卡片「回到出处」，docs/specs/2026-10-24-cross-media-links.md §4）：
        // mined_sentences 加显式定位列 position_ms / duration_ms（视频 / 音乐时间轴）
        // 与 page_index（漫画页）。此前视频来源把 norm_char_offset / norm_char_length
        // 复用成 cue 起点 / 时长毫秒（同一列语义随 source 变）：把 source='video' 的
        // 旧值搬进新列，并清空旧列——旧列从此只表示字符偏移。
        //
        // 清空而不是保留双写：这张表只经本机写入与备份文件流转（不进在线聚合同步
        // wire）；旧备份打开时先走本迁移再 ATTACH 合并，新备份被旧版本拒收
        // （schemaVersion 门），所以不存在仍按旧口径读这一列的消费方。
        // 幂等：列存在即跳过加列；搬迁只动 position_ms 仍为 NULL 的视频行。
        if (await _tableExists('mined_sentences')) {
          for (final GeneratedColumn<Object> column
              in <GeneratedColumn<Object>>[
                minedSentences.positionMs,
                minedSentences.durationMs,
                minedSentences.pageIndex,
              ]) {
            if (!await _columnExists('mined_sentences', column.name)) {
              await m.addColumn(minedSentences, column);
            }
          }
          await customStatement(
            'UPDATE mined_sentences SET '
            'position_ms = norm_char_offset, '
            'duration_ms = norm_char_length, '
            'norm_char_offset = NULL, norm_char_length = NULL '
            "WHERE source = 'video' AND position_ms IS NULL "
            'AND (norm_char_offset IS NOT NULL OR norm_char_length IS NOT NULL)',
          );
        }
      }
      if (due(133)) {
        // v133（音乐 P4 刮削，docs/specs/2026-10-23-music-module-design.md §8 / §10）：
        // music_scrape_meta / music_metadata_raw_snapshots / music_locked_fields
        // 三张新表（设备本地）。纯建表、不动既有数据；幂等守卫同 v119。
        for (final TableInfo<Table, Object?> table
            in <TableInfo<Table, Object?>>[
              musicScrapeMeta,
              musicMetadataRawSnapshots,
              musicLockedFields,
            ]) {
          if (!await _tableExists(table.actualTableName)) {
            await m.createTable(table);
          }
        }
      }
      // v134 曾建游戏台词表 galgame_text_lines（「我库里的例句」的游戏来源）。该功能
      // 2026-11-07 下架后表已没有读写者，v147 把它删掉；这里不再建，免得老库先建后删。
      if (due(135)) {
        // v135（作品图谱 L5，docs/specs/2026-10-24-cross-media-links.md §5 / §6）：
        // game_voice_casts（游戏 VNDB 配音表缓存，设备本地）、person_identity_bridges
        // （人物身份桥：Wikidata 桥接缓存 + 用户确认 / 否决的「同一人」）、
        // adaptation_progress_anchors（动画集 ↔ 原作卷 / 章的手动对应点）。
        // 纯建表；幂等守卫同 v119。
        for (final TableInfo<Table, Object?> table
            in <TableInfo<Table, Object?>>[
              gameVoiceCasts,
              personIdentityBridges,
              adaptationProgressAnchors,
            ]) {
          if (!await _tableExists(table.actualTableName)) {
            await m.createTable(table);
          }
        }
      }
      if (due(136)) {
        // v136（AI 助手，docs/specs/2026-10-26-ai-operations-agent-design.md §5.3 /
        // D3 / D5）：ai_agent_sessions（对话存档）/ ai_agent_actions（操作记录）。
        // 设备本地（同 library_organize_*：不同步、不进备份、不分 Profile）。
        // 纯建表 + 索引；幂等守卫同 v119。
        for (final TableInfo<Table, Object?> table
            in <TableInfo<Table, Object?>>[aiAgentSessions, aiAgentActions]) {
          if (!await _tableExists(table.actualTableName)) {
            await m.createTable(table);
          }
        }
        await _createDeclaredIndexes();
      }
      if (due(137)) {
        // v137：字幕书与远端（流式）音频的绑定表。纯新增、无回填；幂等守卫，
        // 迁移阶梯上按当前 Dart 定义已建过的库直接跳过。
        if (!await _tableExists('remote_audio_bindings')) {
          await m.createTable(remoteAudioBindings);
        }
      }
      if (due(138)) {
        // v138：remote_audio_bindings 加进度同步的两个基线时刻——
        // server_progress_at（上次对齐时服务器的 lastUpdate，服务器时钟）与
        // progress_synced_at（上次对齐的本机时刻，本机时钟）。续播判定从此不跨
        // 两台机器的时钟比较。存量行两列 NULL = 从没对齐过（判定退回冲突规则，
        // 与升级前行为一致）。幂等：v137 步按当前定义建表时已带这两列，跳过。
        if (await _tableExists('remote_audio_bindings')) {
          for (final GeneratedColumn<Object> column
              in <GeneratedColumn<Object>>[
                remoteAudioBindings.serverProgressAt,
                remoteAudioBindings.progressSyncedAt,
              ]) {
            if (!await _columnExists('remote_audio_bindings', column.name)) {
              await m.addColumn(remoteAudioBindings, column);
            }
          }
        }
      }
      if (due(139)) {
        // v139：music_play_events 加播放项快照（path / cue 起止 / 标题 / 艺人 / 专辑 /
        // 时长 / 封面）与播放来源（source_kind / source_id / source_title /
        // source_cover）。在线插件 / 服务器曲目不进 music_tracks，最近播放从此靠快照
        // 显示与重播；来源驱动「最近播放的歌单 / 专辑」。存量行全部 NULL（无快照、
        // 来源未知）。幂等：v130 步按当前定义建表时已带这些列，跳过。
        if (await _tableExists('music_play_events')) {
          for (final GeneratedColumn<Object> column
              in <GeneratedColumn<Object>>[
                musicPlayEvents.path,
                musicPlayEvents.cueStartMs,
                musicPlayEvents.cueEndMs,
                musicPlayEvents.title,
                musicPlayEvents.artist,
                musicPlayEvents.album,
                musicPlayEvents.albumUid,
                musicPlayEvents.durationMs,
                musicPlayEvents.coverPath,
                musicPlayEvents.sourceKind,
                musicPlayEvents.sourceId,
                musicPlayEvents.sourceTitle,
                musicPlayEvents.sourceCover,
              ]) {
            if (!await _columnExists('music_play_events', column.name)) {
              await m.addColumn(musicPlayEvents, column);
            }
          }
        }
      }
      if (due(140)) {
        // v140：media_sources 加隐私来源开关 is_private（反馈 kEAgATi1LF）。
        // 存量来源 false（照旧上传排行榜）；幂等：早期步骤按当前定义建表时
        // 已带这一列，跳过。
        if (await _tableExists('media_sources') &&
            !await _columnExists('media_sources', 'is_private')) {
          await m.addColumn(mediaSources, mediaSources.isPrivate);
        }
      }
      if (due(141)) {
        // v141：AI 助手多会话——ai_agent_sessions 加 profile_uid（会话所属 Profile 的
        // 全局身份，会话列表按它过滤）。存量存档按迁移时的激活 Profile 回填（与
        // resolveActiveProfileId 同一判据：偏好里的 id 仍存在就用它，否则最早建的
        // Profile）；那个 Profile 还没有 uid 时留空串 = 归属不明、对所有 Profile 可见。
        // 幂等：v136 步按当前定义建表时已带这一列，跳过加列；回填只碰空串行。
        if (await _tableExists('ai_agent_sessions')) {
          if (!await _columnExists(
            'ai_agent_sessions',
            aiAgentSessions.profileUid.name,
          )) {
            await m.addColumn(aiAgentSessions, aiAgentSessions.profileUid);
          }
          await _backfillAiAgentSessionProfiles();
          await _createDeclaredIndexes();
        }
      }
      if (due(142)) {
        // v142：sync_deletion_tombstones 加 cloud_folder_name（删书时记下的云盘书
        // 文件夹名）与 cloud_folder_state（文件夹处置结论：0 未处置 / 1 已删 / 2 本就
        // 没有）。存量墓碑一律 NULL / 0 = 未处置：旧版本发布「从所有设备删除」时从不
        // 删云盘文件夹，残留还在，云盘书库占位卡必须继续藏（不能把「已发布」当成
        // 「文件夹已删」）。幂等：早期步骤按当前定义建表时已带这两列，跳过。
        if (await _tableExists('sync_deletion_tombstones')) {
          for (final GeneratedColumn<Object> column
              in <GeneratedColumn<Object>>[
                syncDeletionTombstones.cloudFolderName,
                syncDeletionTombstones.cloudFolderState,
              ]) {
            if (!await _columnExists('sync_deletion_tombstones', column.name)) {
              await m.addColumn(syncDeletionTombstones, column);
            }
          }
        }
      }
      if (due(143)) {
        // v143：video_subtitle_text_overrides——用户在字幕列表里手改的单条字幕文本
        // （反馈 gleDreKAvo / dpAsMkUjKT）。纯新增、无回填；幂等守卫同 v137。
        if (!await _tableExists('video_subtitle_text_overrides')) {
          await m.createTable(videoSubtitleTextOverrides);
        }
      }
      if (due(144)) {
        // v144：ai_agent_sessions 加 origin_peer_id（远端会话由哪台已配对设备发起，
        // BUG-4067：手机经互联列 / 续接自己在 host 上的会话，host 端标「来自 X」）。
        // 存量会话一律空串 = 认不出发起设备：老版本存远端会话时没记身份，宁可不给任何
        // 设备列出来，也不能猜着把别人的对话交给某台设备。幂等：早期步骤按当前定义建表
        // 时已带这一列，跳过。
        if (await _tableExists('ai_agent_sessions') &&
            !await _columnExists(
              'ai_agent_sessions',
              aiAgentSessions.originPeerId.name,
            )) {
          await m.addColumn(aiAgentSessions, aiAgentSessions.originPeerId);
        }
        if (await _tableExists('ai_agent_sessions')) {
          await _createDeclaredIndexes();
        }
      }
      if (due(145)) {
        // v145（反馈 QAondMh4M5）：
        // - media_sources.auto_owner_source_id：音乐来源由哪个视频来源自动登记（NULL =
        //   手动添加），删视频来源时连带移除；
        // - music_auto_source_dismissals：用户单独删掉的自动来源，不再登记回来；
        // - music_tracks.path_key + 回填：同一个文件只有一行，存量重复行并成一行
        //   （败者 uid 记进 music_track_uid_aliases，跨设备的歌单 / 播放记录据此改指）。
        // 全部幂等：早期步骤按当前定义建表时已带这些列 / 表，跳过；回填只补 NULL，
        // 合并之后每个文件只剩一行，再跑是空操作。
        if (await _tableExists('media_sources') &&
            !await _columnExists(
              'media_sources',
              mediaSources.autoOwnerSourceId.name,
            )) {
          await m.addColumn(mediaSources, mediaSources.autoOwnerSourceId);
        }
        if (!await _tableExists('music_auto_source_dismissals')) {
          await m.createTable(musicAutoSourceDismissals);
        }
        if (!await _tableExists('music_track_uid_aliases')) {
          await m.createTable(musicTrackUidAliases);
        }
        if (await _tableExists('music_tracks')) {
          if (!await _columnExists('music_tracks', musicTracks.pathKey.name)) {
            await m.addColumn(musicTracks, musicTracks.pathKey);
          }
          await _createDeclaredIndexes();
          await backfillMusicTrackPathKeys();
          await mergeDuplicateMusicTracks();
        }
      }
      if (due(146)) {
        // v146：music_resume_points——音乐逐曲断点续播（反馈 QAondMh4M5：广播剧 CD
        // 迁进音乐库后不能丢续播）。纯新增、无回填（视频库带过来的断点由 app 侧迁移
        // video_audio_to_music_migration.dart 写）；幂等守卫同 v143。排在 v145 的曲目
        // 身份合并之后：建表时曲库已是一文件一行，不会有挂在败者 uid 上的断点。
        if (!await _tableExists('music_resume_points')) {
          await m.createTable(musicResumePoints);
        }
      }
      if (due(147)) {
        // v147：删游戏台词表 galgame_text_lines（v134 建）。它唯一的读者「我库里的
        // 例句」已按反馈 4S2_J80DfK 下架，app 也不再写入；表与存量台词一并清掉。
        // DROP ... IF EXISTS 幂等：从 v134 之前升上来的库从没建过这张表，重跑也安全。
        // 旧备份里带这张表时，恢复 / 合并导入都先用 FushiDatabase.atFile 把备份库迁到
        // 当前版本（restore.part.dart），走到这一步就删掉了，不会报错。
        await customStatement('DROP TABLE IF EXISTS galgame_text_lines');
      }
      if (due(148)) {
        // v148：music_remote_tracks——只能串流的远程曲目（YouTube 内置音源 / 在线插件）
        // 加入音乐库与本地歌单（反馈 0tRY-D2JgG）。纯新增、无回填；幂等守卫同 v146。
        if (!await _tableExists('music_remote_tracks')) {
          await m.createTable(musicRemoteTracks);
        }
      }
      if (due(149)) {
        // v149（反馈 se3Fw8HmOX）：music_remote_tracks 收 Jellyfin / Subsonic 服务器曲目
        // （kind = 'server'，只存服务器配置身份 + 服务器侧条目 id + 元数据，不存带凭据的
        // 地址），并补插件曲目的艺人引用与专辑 id。三列都是可空新增、无回填。幂等守卫同
        // v145：v148 步按当前定义建表时已带这些列，跳过。
        if (await _tableExists('music_remote_tracks')) {
          for (final GeneratedColumn<Object> c in <GeneratedColumn<Object>>[
            musicRemoteTracks.coverRef,
            musicRemoteTracks.albumId,
            musicRemoteTracks.artistRefs,
          ]) {
            if (!await _columnExists('music_remote_tracks', c.name)) {
              await m.addColumn(musicRemoteTracks, c);
            }
          }
        }
      }
      if (due(150)) {
        // v150：追番/追书的标题匹配（MangaBaka / AniList 漫画与小说）。
        // media_tracking_mappings 加 link_source（manual / id / auto / suggestion）
        // 与 confidence（标题匹配分）；存量映射两列皆 NULL = v150 前建立、来源不明。
        // 新表 media_tracking_suggestions 存待用户确认的候选。幂等：早期步骤按当前
        // 定义建表时已带这两列 / 这张表，跳过。
        if (await _tableExists('media_tracking_mappings')) {
          for (final GeneratedColumn<Object> column
              in <GeneratedColumn<Object>>[
                mediaTrackingMappings.linkSource,
                mediaTrackingMappings.confidence,
              ]) {
            if (!await _columnExists('media_tracking_mappings', column.name)) {
              await m.addColumn(mediaTrackingMappings, column);
            }
          }
        }
        if (!await _tableExists('media_tracking_suggestions')) {
          await m.createTable(mediaTrackingSuggestions);
        }
      }
      if (due(151)) {
        // v151：追番/追书三张新表——不追踪清单 media_tracking_ignored、发送记录
        // media_tracking_activity（只留最新 500 行）、未能按服务器 id 关联的媒体
        // 服务器剧集 media_tracking_remote_episodes。纯新增，幂等按表存在性守卫。
        if (!await _tableExists('media_tracking_ignored')) {
          await m.createTable(mediaTrackingIgnored);
        }
        if (!await _tableExists('media_tracking_activity')) {
          await m.createTable(mediaTrackingActivity);
        }
        if (!await _tableExists('media_tracking_remote_episodes')) {
          await m.createTable(mediaTrackingRemoteEpisodes);
        }
      }
      if (due(152)) {
        // v152：media_tracking_mappings 加 sent_progress / sent_completed（该映射
        // 上次发送成功的进度），补发按「本地进度 vs 已发进度」逐映射判定，不再靠
        // 全局时间水位（旧时间戳晚到的进度会被永久跳过）。存量映射记 -1 = v152 前
        // 建立、未记录；首轮补发在旧水位已覆盖时直接采信当前进度，不整库重发。
        // 幂等：列已存在（早期步骤按当前定义建表）时不动，也不改写已有值。
        if (await _tableExists('media_tracking_mappings') &&
            !await _columnExists('media_tracking_mappings', 'sent_progress')) {
          await m.addColumn(
            mediaTrackingMappings,
            mediaTrackingMappings.sentProgress,
          );
          await customStatement(
            'UPDATE media_tracking_mappings SET sent_progress = -1',
          );
        }
        if (await _tableExists('media_tracking_mappings') &&
            !await _columnExists('media_tracking_mappings', 'sent_completed')) {
          await m.addColumn(
            mediaTrackingMappings,
            mediaTrackingMappings.sentCompleted,
          );
        }
      }
      if (due(153)) {
        // v153：remote_dictionary_metadata——已配对服务器上托管的词典在本机的目录行，
        // 每个配置按名字选用而不下载（顺序 / 开关是配置拥有的列）。纯新增、无回填：
        // 目录由下一次刷新填；幂等守卫同 v148。
        if (!await _tableExists('remote_dictionary_metadata')) {
          await m.createTable(remoteDictionaryMetadata);
        }
      }
      if (due(154)) {
        // v154：remote_dictionary_metadata.local_display_name——本机给服务器词典起的
        // 显示名（设备本地，不归配置）。v153 刚建的表已经由 createTable 带上这一列，
        // 所以按列存在性守卫，幂等。
        if (!await _columnExists(
          'remote_dictionary_metadata',
          'local_display_name',
        )) {
          await m.addColumn(
            remoteDictionaryMetadata,
            remoteDictionaryMetadata.localDisplayName,
          );
        }
      }
      if (due(155)) {
        // v155：manga_download_jobs.status 值域加 'paused'（拍板台 7LwxAtJ6r0：
        // 漫画下载可暂停 / 恢复，暂停态跨重启保持）。CHECK 是建表内联约束，SQLite
        // 不能单独改，走 alterTable 按当前 Dart 定义重建 + 按列名拷贝（v110 先例），
        // 存量行原样保留。表没有外键、也没有表引用它，不需要 FK OFF/ON 夹住；两条
        // 索引由 alterTable 按 sqlite_master 原文重建，下面再按 v103 的同一 SQL 幂等
        // 补一次。幂等守卫：只在建表 SQL 还不认 'paused' 时重建，mid-ladder 由 v103
        // createTable fresh 建出的表已是新 shape 直接短路。
        if (await _tableExists('manga_download_jobs') &&
            !(await _tableCreateSql(
              'manga_download_jobs',
            )).contains("'paused'")) {
          await m.alterTable(TableMigration(mangaDownloadJobs));
          await _createDeclaredIndexes();
        }
      }
      if (due(156)) {
        // v156：作品级「NSFW」标记表 media_nsfw_flags（模糊封面 / 制卡图片，拍板台
        // w04vrhUAaX）。纯新表、不动数据；幂等守卫同 v122。
        if (!await _tableExists('media_nsfw_flags')) {
          await m.createTable(mediaNsfwFlags);
        }
      }
      if (due(157)) {
        // v157：media_sources.auto_scan——来源的「自动扫描」开关（拍板台
        // C_8oheua0H / ICOLa6LZLU / enSm2GOuFA）。默认关、存量来源 false；
        // 设备本地。早期步骤按当前定义建表时已带这一列，按列存在性守卫，幂等。
        if (await _tableExists('media_sources') &&
            !await _columnExists('media_sources', 'auto_scan')) {
          await m.addColumn(mediaSources, mediaSources.autoScan);
        }
      }
      if (due(158)) {
        // v158：music_tracks.hidden_at——用户「从音乐库移除」本地曲目的墓碑（拍板台
        // IDeN5PYaI7）：重扫不复活。纯加列、存量 NULL（都没隐藏）；早期步骤（v130
        // createTable）按当前定义建的表已带这一列，按列存在性守卫，幂等。
        if (await _tableExists('music_tracks') &&
            !await _columnExists('music_tracks', 'hidden_at')) {
          await m.addColumn(musicTracks, musicTracks.hiddenAt);
        }
      }
      if (due(159)) {
        // v159（AI 库管家设计稿 §5.3 / §7）：
        // - media_links.confirmed_by——谁让连接生效（user / ai / NULL=建议）。存量
        //   is_user_confirmed = 1 的行回填 'user'；is_user_confirmed 保留为
        //   `confirmed_by == 'user'` 的镜像（持久化名冻结，旧对端 / 备份还在读写）。
        // - media_collection_items.pinned_by_user——用户亲手放进合集的成员，AI 整理
        //   不再移出。存量行 0（老合集的成员 AI 可以整理一次，用户加回后锁定）。
        // 早期步骤（v132 createTable）按当前定义建的表已带新列，按列存在性守卫；
        // 回填只碰 confirmed_by 仍为 NULL 的行，重跑幂等。
        if (await _tableExists('media_links')) {
          if (!await _columnExists('media_links', 'confirmed_by')) {
            await m.addColumn(mediaLinks, mediaLinks.confirmedBy);
          }
          await customStatement(
            "UPDATE media_links SET confirmed_by = 'user' "
            'WHERE is_user_confirmed = 1 AND confirmed_by IS NULL',
          );
        }
        if (await _tableExists('media_collection_items') &&
            !await _columnExists('media_collection_items', 'pinned_by_user')) {
          await m.addColumn(
            mediaCollectionItems,
            mediaCollectionItems.pinnedByUser,
          );
        }
      }
      if (due(160)) {
        // v160：audio_cues.token_timing_json——转录产物的逐 token 时间随 cue 落库，
        // 运行时（漫画台词半句命中按 token 裁区间）从库里就能取到；此前它是导入时
        // 的瞬态字段，落库即丢。纯加列、存量 NULL（要重新匹配才有）；按列存在性守卫，幂等。
        if (await _tableExists('audio_cues') &&
            !await _columnExists('audio_cues', 'token_timing_json')) {
          await m.addColumn(audioCues, audioCues.tokenTimingJson);
        }
      }
      if (due(161)) {
        // v161：item_scrape_meta / item_images——单本书 / 漫画 / 字幕书 / 游戏的
        // 刮削资料与横版背景图（2026-11-16 所有者：刮削过的条目都走系列色块）。
        // 纯新增、无回填：重刮 / 脚本写入时填；幂等守卫同 v151。
        if (!await _tableExists('item_scrape_meta')) {
          await m.createTable(itemScrapeMeta);
        }
        if (!await _tableExists('item_images')) {
          await m.createTable(itemImages);
        }
      }
      if (due(162)) {
        // v162：collection_relations 的起点与已绑定目标可以是单视频（挂在单个视频
        // 上的作品，散装电影）——加 book_uid（起点，FK video_books cascade）与
        // target_book_uid（已绑定目标，FK video_books setNull），collection_id 放宽
        // 为可空，CHECK 起点二选一 / 目标至多一个，唯一键补 (book_uid, source,
        // subject_id)。NOT NULL 与内联约束 SQLite 不能单独改，走 alterTable 按当前
        // Dart 定义重建 + 按列名拷贝（v113 先例）：存量行（起点全是合集）的 `id`
        // 与各列原值保留，新两列 NULL，原有外键语义（删合集 cascade、目标合集被删
        // setNull）不变。没有表引用 collection_relations，FK OFF/ON 夹住只是沿用
        // 重建惯例。幂等守卫：只在还缺 book_uid 时重建，mid-ladder 由 v66
        // createTable 按当前定义建出的表已是新 shape 直接短路。
        if (await _tableExists('collection_relations') &&
            !await _columnExists('collection_relations', 'book_uid')) {
          final bool foreignKeysWereOn = await _foreignKeysEnabled();
          await customStatement('PRAGMA foreign_keys = OFF');
          try {
            await m.alterTable(
              TableMigration(
                collectionRelations,
                newColumns: [
                  collectionRelations.bookUid,
                  collectionRelations.targetBookUid,
                ],
              ),
            );
          } finally {
            if (foreignKeysWereOn) {
              await customStatement('PRAGMA foreign_keys = ON');
            }
          }
        }
      }
      if (due(163)) {
        // v163：media_link_ai_verdicts——作品图谱 AI 裁决的本机缓存（一对端点 + AI
        // 当时看到的内容的摘要 → 结论），同样的问题不再问第二遍。设备本地、纯缓存、
        // 无外键（见 media_link_ai_verdict_tables.dart）。纯建表；幂等守卫同 v131。
        if (!await _tableExists('media_link_ai_verdicts')) {
          await m.createTable(mediaLinkAiVerdicts);
        }
      }
      // v164：表结构不变（空迁移；W3 合流时由 v156 顺延到 v159，第六波合流再顺延到 develop 的
      // v159–v161 之后，整批合入时再顺延到 v162 collection_relations / v163 media_link_ai_verdicts 之后）。
      // 复习换代第二段（协议 4，G11-4 / D33）把整包备份的复习部分换成按集合导出的
      // 操作流、服务端备份换成新代复习库：主库 schema 升一档是旧版本拒收新备份的唯一闸门（旧版本见到更新的主库，
      // 在动任何文件之前拒绝整份备份），本身不改任何表。
      if (due(165)) {
        // v165：video_content_fingerprints——视频内容指纹（book_uid → 文件大小 / 修改
        // 时刻 / 指纹），来源扫描据此认「同名文件挪了位置」是不是同一个文件（拍板台
        // design-nmv-video-move-fingerprint）。设备本地、纯缓存、无外键（见
        // video_content_fingerprint_tables.dart）。纯建表，存量行由扫描 / 视频书架的
        // 后台回填算出；幂等守卫同 v131。
        if (!await _tableExists('video_content_fingerprints')) {
          await m.createTable(videoContentFingerprints);
        }
      }
      if (due(166)) {
        // v166：收藏句从偏好 `favorite_sentences` 的整段 JSON 搬进 favorite_sentences
        // 表（拍板台 design-nmv-stats-main-isolate：统计页签每次在主 isolate 解码整段，
        // 大库 27.6 ms）。建表 + 搬数据 + 删偏好行；幂等（重跑跳过已搬过的行）。
        // 旧备份恢复 / 合并导入都先迁移备份库，走的也是这一步。
        if (!await _tableExists('favorite_sentences')) {
          await m.createTable(favoriteSentences);
        }
        await _migrateFavoriteSentencesPrefToTable();
      }
      if (due(167)) {
        // v167：favorite_sentences.color_updated_at_us——收藏句颜色的 LWW 时钟
        // （BUG-5081）。同步 / 备份合并按内容键去重，同一条收藏两端 createdAt 相同，
        // 没有颜色时钟就只能各留本机行，改色传不出去。纯加列、存量 NULL（= 没改过色，
        // 时钟按 created_at_us 算）；按列存在性守卫，幂等。
        if (await _tableExists('favorite_sentences') &&
            !await _columnExists('favorite_sentences', 'color_updated_at_us')) {
          await m.addColumn(
            favoriteSentences,
            favoriteSentences.colorUpdatedAtUs,
          );
        }
      }
      // v168：表结构不变，只加单媒体统计读路径的四条索引（HBK-AUDIT-042：统计侧栏
      // 只看一本书时，段 / 计数 / 视频 legacy 行 / 书表的等值条件没有可用索引，
      // 扫本 Profile 全部段与整张计数表）。索引以 `@TableIndex` 声明在表类上，
      // 存量库由阶梯收尾的 [_createDeclaredIndexes] 补上（F8；原先靠阶梯末尾的
      // `_ensureStatIndexes`，升这一档是为了让已在 v167 的存量库走一次 onUpgrade）。
      if (due(169)) {
        // v169：video_collection_section_overrides——用户 / AI 钉死的「文件 → 合集
        // 分栏」（拍板台 iR6ccUys9H：短篇被文件名集号推进正片栏、指定第 0 季后分栏
        // 不动）。稀疏覆盖、FK 随视频删除；纯建表，没有行 = 照旧按文件名派生。
        // 幂等守卫同 v131。
        if (!await _tableExists('video_collection_section_overrides')) {
          await m.createTable(videoCollectionSectionOverrides);
        }
      }
      if (due(170)) {
        // v170：music_tracks.scan_album_uid——扫描时按标签算出的专辑 uid（归组前的原始
        // 归属，HBK-AUDIT-027）。存量行回填为当前 album_uid（升级前没有归组步骤，
        // album_uid 就是按标签算的值），再整库归组一次：BUG-5164 拆开的专辑存量也并回
        // 一张，之后只在扫描改动到的目录上重算。按列存在性守卫加列；回填只补 NULL、
        // 归组按当前状态重算，重跑幂等。
        if (await _tableExists('music_tracks')) {
          if (!await _columnExists('music_tracks', 'scan_album_uid')) {
            await m.addColumn(musicTracks, musicTracks.scanAlbumUid);
          }
          await customStatement(
            'UPDATE music_tracks SET scan_album_uid = album_uid '
            'WHERE scan_album_uid IS NULL',
          );
          await regroupAllMusicAlbums();
        }
      }
      if (due(171)) {
        // v171：作品级「上锁」标记表 media_locked_flags（作品隐私分级的最高一级，
        // 拍板台 qiqSbvdxrk）。纯新表、不动数据；幂等守卫同 v122 / v156。
        if (!await _tableExists('media_locked_flags')) {
          await m.createTable(mediaLockedFlags);
        }
        // 同版本的解锁口令摘要表（随上锁标记同步 / 备份）。
        if (!await _tableExists('media_lock_credentials')) {
          await m.createTable(mediaLockCredentials);
        }
      }
      if (due(172)) {
        // v172：存量 video_books.title 清掉文件名残留的末尾 CRC 标签 / 扩展名
        // （BUG：media-title-crc-suffix-not-cleaned）。写入单点 upsertVideoBook 起
        // 已过同一个 [cleanImportedTitle]，这里把之前入库的行清一次。表结构不变；
        // 只改「清洗后确有变化」的行，重跑幂等。
        // 只动视频：视频身份是 book_uid、标题只是显示名（用户改名直写本列）。
        // epub_books / srt_books 的 title 是身份（bookKey = sanitizeTtuFilename(title)、
        // 统计聚合键、同步资产键、来源扫描「已导入」判定），绝不改写，显示层清洗。
        if (await _tableExists('video_books')) {
          await cleanStoredVideoBookTitles();
        }
      }
      if (due(173)) {
        // v173：本地 MV 自动匹配的两张缓存 music_video_prints（视频音轨声纹）/
        // music_video_match_checks（某首歌已和某个视频版本对齐过）。设备本地、纯缓存、
        // 无外键（见 music_video_match_cache_tables.dart）；纯建表，幂等守卫同 v165。
        if (!await _tableExists('music_video_prints')) {
          await m.createTable(musicVideoPrints);
        }
        if (!await _tableExists('music_video_match_checks')) {
          await m.createTable(musicVideoMatchFiles);
          await m.createTable(musicVideoMatchChecks);
        }
      }
      if (due(174)) {
        // v174：表结构不变，清洗 music_play_events 快照里带账号凭据的服务器地址
        // （BUG-5290：服务器曲目的播放流 / 封面地址原样落库，Jellyfin 带 api_key、
        // Subsonic 带 u + t + s / apiKey）。认得出曲目 / 封面 id 的换成身份占位
        // （`fushi-music-server://…`，重播时由当前配置的服务器现算地址），认不出的置
        // NULL。v139 之前的库没有快照列，跳过；幂等。
        if (await _tableExists('music_play_events') &&
            await _columnExists('music_play_events', 'source_cover')) {
          await scrubMusicPlayEventCredentials();
        }
      }
      if (due(175)) {
        // v175：music_server_downloads——Jellyfin / Subsonic 曲目的离线副本（设备本地，
        // 一首一行：本机文件路径 + 服务器身份 + 条目 id，不存带凭据的地址）。纯新表、
        // 不动数据；幂等守卫同 v148。
        if (!await _tableExists('music_server_downloads')) {
          await m.createTable(musicServerDownloads);
        }
      }
      if (due(176)) {
        // v176：服务器曲目离线 / 删配置时的播放上报与收藏、客户端响度（设备本地）。
        // - music_server_downloads.server_kind：离线副本的播放项带上完整服务器身份；存量行
        //   按服务器配置身份的前缀回填（Jellyfin 家族 `jellyfin:`、Subsonic `subsonic-`，
        //   两种身份格式都是代码里写死的、互不重叠），认不出的留 NULL。
        // - music_server_pending_actions：没送达的播放 / 收藏切换（补发队列）。
        // - music_server_track_states：收藏的最后已知状态 + 客户端测的响度。
        // 列存在性 / 表存在性守卫，回填只补 NULL，重跑幂等。
        if (await _tableExists('music_server_downloads')) {
          if (!await _columnExists('music_server_downloads', 'server_kind')) {
            await m.addColumn(
              musicServerDownloads,
              musicServerDownloads.serverKind,
            );
          }
          await customStatement(
            "UPDATE music_server_downloads SET server_kind = CASE "
            "WHEN source_key LIKE 'jellyfin:%' THEN 'jellyfin' "
            "WHEN source_key LIKE 'subsonic-%' THEN 'subsonic' END "
            'WHERE server_kind IS NULL',
          );
        }
        if (!await _tableExists('music_server_pending_actions')) {
          await m.createTable(musicServerPendingActions);
        }
        if (!await _tableExists('music_server_track_states')) {
          await m.createTable(musicServerTrackStates);
        }
      }
      if (due(177)) {
        // v177：item_scrape_meta.locked_fields——条目资料的字段锁（书的简介手填后
        // 条目刮削不再覆盖，BUG-5111）。纯加列、存量 NULL = 无锁；按列存在性守卫，
        // 重跑幂等。
        if (await _tableExists('item_scrape_meta') &&
            !await _columnExists('item_scrape_meta', 'locked_fields')) {
          await m.addColumn(itemScrapeMeta, itemScrapeMeta.lockedFields);
        }
      }
      if (due(178)) {
        // v178：study_segments.lookups——段内查词次数（拍板台 4KOWK3c2mn，查词随会话
        // 编辑平移）。存量段 0；存量按天的 lookup_mining_counters 不动。按列存在性
        // 守卫加列，重跑幂等。
        if (await _tableExists('study_segments') &&
            !await _columnExists('study_segments', 'lookups')) {
          await m.addColumn(studySegments, studySegments.lookups);
        }
      }
      if (due(179)) {
        // v179：favorite_sentences.origin_source_id——远端条目（媒体服务器直接串流 /
        // 互联对端）收藏时的来源身份（BUG-5402：Plex / Emby 条目 id 跨服务器撞号，
        // 跳回原处要按它找回那一台）。纯加列、存量 NULL = 本机库条目或旧收藏；按列
        // 存在性守卫，重跑幂等。
        if (await _tableExists('favorite_sentences') &&
            !await _columnExists('favorite_sentences', 'origin_source_id')) {
          await m.addColumn(
            favoriteSentences,
            favoriteSentences.originSourceId,
          );
        }
      }
      if (due(180)) {
        // v180：favorite_sentences.origin_locator——在线视频源收藏的重开规格（哪部
        // 作品的哪一集），收藏夹 / 手机遥控据此跳回源条目。纯加列、存量 NULL；按列
        // 存在性守卫，重跑幂等。
        if (await _tableExists('favorite_sentences') &&
            !await _columnExists('favorite_sentences', 'origin_locator')) {
          await m.addColumn(favoriteSentences, favoriteSentences.originLocator);
        }
      }
      if (due(181)) {
        // v181：表结构不变，清掉端点已不存在的合集 / 游戏连接（BUG-5457：删合集 /
        // 游戏之前不清 media_links，「同一作品」里留下标题是一串 id 的「未入库」
        // 死卡）。删除路径起已同事务清理，这里清存量；幂等。清理语句要读两张宿主表：
        // 真实库（≥ v75）三张表都在，只有迁移测试的局部建表夹具会缺。
        if (await _tableExists('media_links') &&
            await _tableExists('media_collections') &&
            await _tableExists('galgames')) {
          await purgeDanglingMediaLinks();
        }
      }
      if (due(182)) {
        // v182：表结构不变，清掉 book_uid 指向已不存在视频的作品 / 刮削快照 / 花絮等
        // 孤儿行（BUG-5545：页级撕裂留下的，库管家 ⑤ 系列关系补填拿孤儿作品当
        // owner 插 collection_relations 撞外键）。作品子树随外键级联；幂等。只有迁移
        // 测试的局部建表夹具会缺表。
        if (await _tableExists('video_books') &&
            await _tableExists('video_metadata_works') &&
            await _tableExists('video_metadata_extras') &&
            await _tableExists('video_metadata_episodes') &&
            await _tableExists('collection_relations') &&
            await _tableExists('video_episode_binding_overrides') &&
            await _tableExists('video_collection_section_overrides') &&
            await _tableExists('media_images') &&
            await _tableExists('video_scrape_meta')) {
          await purgeDanglingVideoBookRefs();
        }
      }
      if (due(kBatch3SchemaVersion)) {
        // v183（第 3 批，一级迁移）：段账本 + 每段一个事务，见
        // migrations/v183/runner.dart。只假设输入是 182 的形状，不写存在性守卫。更新前
        // 还原点已在 onUpgrade 开头拍完（takePreUpgradeRestorePoint）。本批新索引也是 `@TableIndex` 声明，
        // `s01/ddl` 按生成的定义建（与下面的收尾同一来源）。
        await runV183Upgrade(db: this, migrator: m, host: hostContext);
      }
      if (due(184)) {
        // v184（第 6 批 N5）：`video_download_jobs.release_payload`——整理阶段认出的发布
        // 载荷形态；已过整理的存量任务按文件行回填，见 migrations/v184_release_payload.dart。
        // 加列按列存在性守卫：从 v78 以前升上来的库在 v78 用当前表定义 createTable，
        // 那时已经带着这一列（同一趟阶梯里新建的表没有存量要回填）。新索引（种子身份 /
        // 目标来源）是 `@TableIndex`，由下面的收尾建。
        await runV184ReleasePayload(
          addColumn: () async {
            if (!await _columnExists(
              'video_download_jobs',
              'release_payload',
            )) {
              await m.addColumn(
                videoDownloadJobs,
                videoDownloadJobs.releasePayload,
              );
            }
          },
          db: this,
        );
      }
      if (due(185)) {
        // v185（第 7 批）：本批全部持久化变化的唯一台阶——字幕条目钉选 / 提前入库标记 /
        // 歌单列表文件指纹表、视频路径列的选择器副本账本声明（触发器重建）、缓存根里的存量
        // 选择器副本搬进受管区域、互联配对列表的认领与全局回落凭据实体化。见
        // migrations/v185/runner.dart；各段可重跑。
        await runV185Upgrade(
          db: this,
          migrator: m,
          host: hostContext,
          columnExists: _columnExists,
          tableExists: _tableExists,
        );
      }
      if (due(186)) {
        // v186：collection_member_tombstones.auto_pruned——合集级删除哨兵是存量清理删的
        // 「没人动过的媒体服务器剧名合集」（BUG-5601），视频库临时分组不被它挡下。纯加
        // 列、存量 0（全是用户 / 整理器删的）。按列存在性守卫，重复升级时保留已有值。
        // 清理本身不在迁移里做（要读多张表、写同步墓碑，见
        // pruneUnusedRemoteSeriesCollections）。
        if (!await _columnExists(
          'collection_member_tombstones',
          'auto_pruned',
        )) {
          await m.addColumn(
            collectionMemberTombstones,
            collectionMemberTombstones.autoPruned,
          );
        }
      }
      if (due(187)) {
        // v187：本批尚未发版的持久化变化的唯一台阶——网页档 / 本地「看完再制卡」队列的
        // 主 / 副字幕原文列（拍板台 design-di6Ket2Np7-web-queue）与游戏封面来源列
        // `galgames.cover_origin`（拍板台 design-arch-b1-cover-anime4k；存量 NULL = 来源没
        // 记录，只读）、根外路径收成规范形 + `video_books(video_path)` 索引（拍板台
        // design-bug5878-video-path-index）、书读完标记的 LWW 戳列 `epub_books.completed_stamp_at`
        // + 存量回填（外部 PR #4958，段 4）、删有声书漏下的配对行存量修复（BUG-5955 同类，
        // 段 5）、收藏句 / 收藏词的主 / 副字幕原文列（拍板台
        // design-favorite-mining-subtitle-tracks，存量 NULL 不回填，段 6）、字幕书「cue 没能分到
        // 各音频文件」列 `srt_books.cues_not_split_files_json`（拍板台 pr4882b，段 7）、附加图来源锁
        // `item_images.user_chosen` / `media_images.user_chosen`（拍板台 pr4608-chain，
        // 存量 0 = 刮削来源，段 8）、互联 host 的
        // progress-only 记录两表（拍板台 pr4665-chain，外部 PR #4665，段 9）、在线源章节式漫画
        // 章状态的 progress-only 记录两表（同一拍板，外部 PR #4666，段 10）、手改字幕覆盖层的
        // 终点列 `video_subtitle_text_overrides.edited_end_ms`（拍板台 N1s4veFrjT，段 11）、
        // 制卡历史 note id 的收藏身份列 `mined_sentences.anki_collection`（拍板台 pr5240a，段 12）、
        // 视频「已归档」列 `video_books.archived_at` + 读模型视图重建（段 13）。见
        // migrations/v187/runner.dart；各段可重跑。
        await runV187Upgrade(
          db: this,
          migrator: m,
          host: hostContext,
          columnExists: _columnExists,
          tableExists: _tableExists,
        );
      }
      if (due(188)) {
        // v188：尚未发版的持久化变化的唯一台阶——书签的用户标题 / 备注 / 编辑戳三列
        // （反馈 8li6TW_S6h，段 1）。见 migrations/v188/runner.dart；各段可重跑。
        await runV188Upgrade(
          db: this,
          migrator: m,
          columnExists: _columnExists,
        );
      }
      if (due(189)) {
        // v189：作品级内容语言两列（反馈 b-dEyxLcFh）、游玩会话来源列（反馈
        // 9NDvo0LHas）。v188 已被集成构建跑过，新列另开台阶，已在 v188 的库才补得上。
        // 见 migrations/v189/runner.dart；各段可重跑。
        await runV189Upgrade(
          db: this,
          migrator: m,
          columnExists: _columnExists,
        );
      }
      if (due(190)) {
        // v190：手改字幕覆盖层的起点列（字幕工作台打轴）。v189 已被滚动构建跑过，新列
        // 另开台阶，已在 v189 的库才补得上。见 migrations/v190/runner.dart；各段可重跑。
        await runV190Upgrade(
          db: this,
          migrator: m,
          columnExists: _columnExists,
        );
      }
      if (due(191)) {
        // v191：制卡释义拆表、样式去重，合集成员反查索引换掉重复的字幕索引，MV 匹配记录
        // 改存编号（用户 2026-12-23 拍板）。见 migrations/v191/runner.dart；各段可重跑。
        await runV191Upgrade(
          db: this,
          migrator: m,
          columnExists: _columnExists,
        );
      }
      if (due(192)) {
        // v192：歌单列表的手动次序两列（反馈 E6JyQQf6Qy）。v191 已被滚动构建跑过，新列
        // 另开台阶。见 migrations/v192/runner.dart；各段可重跑。
        await runV192Upgrade(
          db: this,
          migrator: m,
          columnExists: _columnExists,
        );
      }
      if (due(193)) {
        // v193：按目录指定季号的表 `video_directory_seasons`。见 migrations/v193/runner.dart；
        // 可重跑。
        await runV193Upgrade(db: this, migrator: m, tableExists: _tableExists);
      }
      if (due(194)) {
        // v194：TXT 书的章节写法 `epub_books.text_chapter_rule`（反馈 6pVYxy1cZg）。见
        // migrations/v194/runner.dart；可重跑。
        await runV194Upgrade(
          db: this,
          migrator: m,
          columnExists: _columnExists,
        );
      }
      if (due(195)) {
        // v195：书架条目与媒体服务器条目的归属表 `media_server_book_links`。见
        // migrations/v195/runner.dart；可重跑。
        await runV195Upgrade(db: this, migrator: m, tableExists: _tableExists);
      }
      // 阶梯收尾（F8）：已声明索引按当前形状建齐、旧定义按声明重建。索引的唯一来源
      // 是表类上的 `@TableIndex`，台阶不再各写各的 CREATE INDEX；从任何起点升上来的
      // 库都在这一步与新装同一组索引，开库对账（[_reconcileSchemaShape]）只剩同版本
      // 漂移库会动到索引。声明按当前形状写，阶梯停在旧版（测试的 migrateToVersion）时不建。
      if (to == kFushiDbSchemaVersion) {
        await _createDeclaredIndexes(replaceDiffering: true);
      }
    },
    // 新装库：表与索引只靠 createAll（索引一律以 `@TableIndex` 声明在表类上，F8，不再手串
    // 任何 CREATE INDEX）；触发器不是 drift 能声明的实体，与升级路径共用同一份建法。
    onCreate: (Migrator m) async {
      // createAll 建的是当前版形状，不能标成旧版号。
      if (!_opensAtCurrentSchema) {
        throw ContractError('migrateToVersion 只用于把已有的旧版夹具升到指定版，不能拿来新建库');
      }
      // 建库要么整份在、要么一样都不在，版本号也在同一个事务里：几百条建表语句逐条提交的话，
      // 半路被杀留下的是「版本 0、表视图建了一半」的库，下次开库重新建库，撞上已有的视图
      // （CREATE VIEW 没有 IF NOT EXISTS）就再也打不开。
      await transaction(() async {
        await m.createAll();
        // v183：受管文件触发器 + 全部 v183 段记为完成（新库没有存量可搬）。
        await completeV183OnCreate(this, m);
        // v183 H1：本地视频行插入即带 `(book_uid, 0)` 进度行。插入触发器只是写口便利，
        // 视图 `video_book_entries` 左连接进度表、不依赖它。
        await createVideoProgressRowTrigger(m);
        await createMinedGlossaryTriggers(m);
        await createMusicVideoMatchTriggers(m);
        await customStatement('PRAGMA user_version = $schemaVersion');
      });
    },
    beforeOpen: (details) async {
      // Second, belt-and-suspenders downgrade guard. drift calls beforeOpen
      // on every open with the on-disk version (`versionBefore`, null for a
      // freshly created DB) and the code version (`versionNow`). On a real
      // downgrade onUpgrade already threw above (hadUpgrade is true when
      // versionBefore != versionNow), but if that branch is ever weakened
      // this independent check still refuses the open before any query runs.
      // No DROP / migration here — just throw to abort the open with the DB
      // untouched.
      final int? before = details.versionBefore;
      if (before != null && before > schemaVersion) {
        throw FushiDatabaseDowngradeException(
          dbVersion: before,
          appSchemaVersion: schemaVersion,
        );
      }
      // 同理的最低版本门槛兜底（onUpgrade 里已先抛过一次）。
      if (before != null && before > 0 && before < kMinSupportedSchemaVersion) {
        throw UnsupportedLegacySchemaException(dbVersion: before);
      }
      // 这次开库没有升级：上次升级的「待完成」标记作废（见 [_settlePendingUpgradeMarker]）。
      if (!details.hadUpgrade) _settlePendingUpgradeMarker();

      // 测试把阶梯停在旧版（[DatabaseHostContext.migrateToVersion]）：库是那一版的形状，
      // 下面的对账 / 修复 / 绑根都按当前版形状写，不做。
      if (!_opensAtCurrentSchema) return;

      // 形状对账（F8）：版本号与真实形状对不上的库（并行迁移史撞号，如 BUG-2335 的
      // 同版本 v97 缺 dictionary_metadata.expanded_languages_json；BUG-2162 一类
      // 版本号先被写高的漂移库）走不到 onUpgrade。每次开库按生成的 schema 补齐缺表 /
      // 缺列 / 缺或走样的已声明索引，补了什么记日志；正常库只读两条元数据查询、零写入。
      // 必须在降级拒绝之后、任何生成的查询之前。
      await _reconcileSchemaShape(createMigrator());

      // 覆盖恢复曾按位置复制 profiles，把 uid / created_at / updated_at 写错了位
      // （推荐包导入后每次启动 `Invalid radix-10 number`）。必须在任何生成的
      // ProfileRow 读取之前把已写坏的行还原。
      await _repairProfilesColumnShift();

      // 测试库替宿主绑定库里定义的根（见 [_bindsDefinedRootsOnOpen]）。放在最后：此时表已
      // 迁到当前版本、形状已对账，来源表与下载根偏好可读。
      if (_bindsDefinedRootsOnOpen && _rootsBinding == null) {
        // 首读走开库中的执行器；此后的重读留在开库方的 Zone、换回本库的常规执行器（见
        // [bindDatabaseDefinedRoots]）。
        _rootsBinding = await bindDatabaseDefinedRoots(this);
      }
    },
  );

  // ── 类级常量/静态键（被 `FushiDatabase.x` 形式跨库引用，extension 的
  // static 需 extension 名限定，故集中留在类体；方法本体在各 part）──

  /// TODO-855: persisted monotonic counter, bumped on every preference write
  /// at this single lowest-level write choke point ([setPref]). It is the
  /// cross-process change signal the separate :popup process reads (via a cheap
  /// indexed row lookup) to decide whether to reload its warm-reuse pref cache,
  /// instead of unconditionally re-scanning the whole preferences table on each
  /// lookup. Sinking the bump here means EVERY path that writes a preference —
  /// PreferencesRepository, ThemeNotifier (theme / app_ui_scale), MediaSource
  /// (per-source font sizes etc.), profile switch, sync/backup restore —
  /// automatically advances it; no caller can forget to bump.
  static const String prefsVersionKey = 'prefs_version';

  /// 合集级删除墓碑的哨兵值：mediaType 与 entryKey 皆为 ''（真实成员键恒非空，
  /// 无歧义）。
  static const String collectionTombstoneSentinel = '';

  /// 收藏词跨设备稳定身份键（= uniqueKey {expression, reading, sourceType} 的 NUL 连接串），
  /// 用作 `favoriteword` sync 删除墓碑的 itemKey。NUL 分隔符文本几乎不可能出现（同项目
  /// NUL 分组键约定），可逆解析见 app 层 `parseFavoriteWordItemKey`。
  static String favoriteWordItemKey(
    String expression,
    String reading,
    String sourceType,
  ) => '$expression\u0000$reading\u0000$sourceType';

  /// 上限：保留最近 [kMinedSentenceHistoryLimit] 条制卡历史，避免无限增长。
  static const int kMinedSentenceHistoryLimit = 1000;

  /// sourceType 常量：与统计聚合 / lookup_mining_counters 的 source_type 同值。
  static const String statSourceBook = 'book';
  static const String statSourceVideo = 'video';

  /// 日历日 → `yyyy-MM-dd`（不看重置整点）。
  static String statCalendarDayKeyOf(DateTime day) =>
      _FushiDbStatistics.statCalendarDayKeyOf(day);

  /// dateKey → 对应日历日（本地午夜 DateTime，只用于日历算术）。
  static DateTime statDateKeyToDay(String dateKey) =>
      _FushiDbStatistics.statDateKeyToDay(dateKey);

  /// 键算术：[dateKey] 往后 [days] 天（负数往前）。窗口 / streak / 热力图一律走
  /// 这里，不要把合成的午夜 DateTime 喂给 [StatCalendar.dateKeyOf]。
  static String statDateKeyPlusDays(String dateKey, int days) =>
      _FushiDbStatistics.statDateKeyPlusDays(dateKey, days);

  /// v92 学习事实段的幂等键生成（转发 [_FushiDbStatistics.newStudySegmentUid]；
  /// mixin 的 static 不经类继承，这里给调用方一个稳定入口）。
  static String newStudySegmentUid() => _FushiDbStatistics.newStudySegmentUid();

  /// 段 provenance 用的设备身份偏好键（与 fushi 层 SyncRepository 同一把 key）。
  static const String studyDeviceIdPrefKey =
      _FushiDbStatistics.studyDeviceIdPrefKey;
}

int _epubBookUidCounter = 0;

/// 书的本机稳定 uid 生成（v81 / P3 Stage 1）：`book_<微秒时刻>_<进程内计数>`。
/// 与迁移回填的 `book_<rowid>_<秒时刻>` 同命名空间不同后缀形，互不相撞；
/// 进程内计数器兜同微秒批量导入。**机器局域**身份，不进 wire（那边仍是
/// bookKey）；跨设备无需一致。
String generateEpubBookUid() =>
    'book_${DateTime.now().microsecondsSinceEpoch}_'
    '${_epubBookUidCounter++}';

/// 测试开库（[FushiDatabase.new] / `atFile` / `forTesting`）的上下文：缺省 [DatabaseHostContext.forTests]。
///
/// 本 isolate 还没登记受管根时先登记一张空根表——与生产宿主「开库前 `registerRoots`」
/// 同一套装配，测试库读写路径列不会因没登记而抛 [StateError]。空根表下本机路径存成外部
/// 路径（`fushi-ext:`）、读回原样。要验判根的测试在开库前自己登记根表（已登记的不动）。
DatabaseHostContext _testOpenContext(DatabaseHostContext? hostContext) {
  if (!rootRegistry.isRegistered) {
    rootRegistry.registerRoots(StorageRootTable.none);
  }
  // 本函数只被标了 @visibleForTesting 的测试构造器调用。
  // ignore: invalid_use_of_visible_for_testing_member
  return hostContext ?? DatabaseHostContext.forTests();
}
