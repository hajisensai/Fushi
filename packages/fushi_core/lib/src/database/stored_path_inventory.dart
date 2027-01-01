/// 库里每一列文本的路径声明——v183 `d2/*` 改写与运行期列类型的唯一来源（第 3 批
/// D2-core，设计 `docs/specs/2026-12-01-batch3-single-migration.md` §3.1「清单」）。
///
/// 取代 app 层 `path_rebase_coverage.dart` 的字符串表名声明（那份只服务数据根迁移的
/// rebaser，随 D2-app 删除）：路径列按生成的 `GeneratedColumn` 键控（列改名 / 删列编译
/// 不过），服务端也用得到。
///
/// **每一列文本**都必须在这里有一条声明（结构守卫 `stored_path_inventory_guard_test.dart`
/// 遍历 `allTables` 的全部文本列，不按列名筛）：
///
/// - [storedPathColumnsAt]：承载文件引用的列，带值的形态（[PathValueShape]）与空串的处置
///   （[EmptyStoredPath]）。整值是路径的列（[StoredPathColumn.typed]）的 Dart 类型是
///   `StoredPath`（`StoredPathConverter` / `OptionalStoredPathConverter`），绝对路径字符串
///   在类型上写不进去；编码 / JSON 列的路径元素是 `StoredPath` 文本，由形态在读写边界换算。
/// - [kNotStoredPathTextColumns]：不承载文件引用的文本列，各写理由（根定义、相对路径、
///   身份键、历史快照、URL、名称 / 枚举 / 正文……）。
library;

import 'package:drift/drift.dart';

import '../storage/stored_path_shape.dart';
import 'database.dart';
import 'managed_file_ledger.dart';
import 'migrations/v183/managed_file_triggers.dart';

/// 路径列上空串（`''`）怎么处置。
enum EmptyStoredPath {
  /// 可空列：空串与 NULL 在这些列上都是「没有」，v183 改成 NULL（逻辑路径没有空串形态）。
  toNull,

  /// NOT NULL 列上沿用至今的空串哨兵 = 「没有」（`OptionalStoredPathConverter`：读出 null）。
  sentinel,

  /// NOT NULL 列上的空串行没有意义（缓存 / 索引行指不到任何文件）：v183 删掉这些行。
  deleteRow,

  /// 编码 / JSON 列：空串归各自的读者（「没有」），不动。
  keep,
}

/// 一列路径列。
final class StoredPathColumn {
  /// 见字段。
  const StoredPathColumn(
    this.of,
    this.shape, {
    required this.empty,
    this.unique,
    this.rowFilter,
    this.ledger,
    this.sinceSchema = 183,
  });

  /// 哪个 schema 版本起库里才有这一列（清单从 v183 启用）。[storedPathColumnsAt] 按它筛，
  /// 更早的台阶拿不到这一列；漏标的由 `stored_path_inventory_guard_test.dart` 从 v182 逐版
  /// 升级判红。
  final int sinceSchema;

  /// 从库实例取这一列（按生成的列键控）。
  final GeneratedColumn<Object> Function(FushiDatabase db) of;

  /// 值里路径的位置。
  final PathValueShape shape;

  /// 空串的处置。
  final EmptyStoredPath empty;

  /// 这一列在唯一约束 / 主键里时，改写后撞键怎么合并（null = 不在任何唯一约束里）。
  ///
  /// 两种旧写法可能归一成同一个逻辑路径（Android `/data/user/0` 与 `/data/data` 互为别名、
  /// Windows 大小写差异、iOS 不同容器 UUID）。v183 在同一事务里先按新值分组找出冲突，按
  /// [UniquePathKey.keepOrder] 每组留第一行、删其余，删掉的行数写进 `detail_json`
  /// （`collisionRowsMerged`），再改写——不交给 `UPDATE OR REPLACE` 随机删行。
  final UniquePathKey? unique;

  /// 只有满足这个 SQL 条件（同一行上）的值是路径（`music_videos.ref` 只在
  /// `kind = 'local'` 时是本机路径，其余是视频 id / 盘 uid）。给了条件的列不是
  /// [typed]：读写端按同一条件判定后经 `StoredPath` 换算。
  final String? rowFilter;

  /// 受管文件账本（D3）声明：这一列落在 [ManagedLedgerSpec.areas] 里的值是属主
  /// [ManagedLedgerSpec.owner] 自有的文件（属主删除 / 改值后无人引用即回收）。null = 这一列
  /// 不登记账本（用户的原件、来源里的文件、缓存……删属主不删它们）。
  final ManagedLedgerSpec? ledger;

  /// 整列都是一条路径：Dart 类型是 `StoredPath`（[EmptyStoredPath.sentinel] 用
  /// `OptionalStoredPathConverter`，其余用 `StoredPathConverter`）。
  bool get typed => shape is BarePathShape && rowFilter == null;
}

/// 路径列所在的唯一约束，以及改写后撞键时留哪一行（见 [StoredPathColumn.unique]）。
final class UniquePathKey {
  /// 见字段。
  const UniquePathKey({
    this.otherColumns = const <String>[],
    required this.keepOrder,
    required this.reason,
  });

  /// 同一唯一约束里路径列以外的列（SQL 名）；撞键 = 这些列相同且改写后的路径相同。
  final List<String> otherColumns;

  /// 一组撞键的行里按这个 SQL 排序（`ORDER BY` 子句正文）留第一行。必须是全序（末尾带
  /// 主键 / rowid），留哪行才确定。
  final String keepOrder;

  /// 为什么这样留（必填）。
  final String reason;
}

/// 一组不承载文件引用的文本列（SQL 名）。
final class NotStoredPathText {
  /// 见字段。
  const NotStoredPathText(this.table, this.columns, this.reason);

  /// 表名（SQL）。
  final String table;

  /// 列名（SQL）。
  final List<String> columns;

  /// 为什么不是文件引用（必填：豁免一列必须给得出理由）。
  final String reason;
}

const PathValueShape _bare = BarePathShape();
const PathValueShape _subtitle = kSubtitleSourceShape;
const PathValueShape _stringList = kPathListJsonShape;

// ── 受管文件账本（D3）声明用的区域 id（`StorageArea.id`，冻结的落库值）──
// 区域 id 由引擎 / app 的区域登记表定义；守卫（fushi `test/storage/app_storage_areas_test.dart`、
// 服务端 `test/storage_area_derivation_guard_test.dart`）核对这些 id 在宿主登记表里都存在、且落在受管根上。
const Set<String> _kCoverAreas = <String>{'video_covers'};
const Set<String> _kSubtitleAreas = <String>{'video_subtitles'};
const Set<String> _kBookAreas = <String>{'epub_books'};
const Set<String> _kAudiobookAreas = <String>{kAudiobookPersistArea};
const Set<String> _kGameCoverAreas = <String>{'game_covers'};
// 选择器副本与收件箱批次：视频行指着的 app 自有副本只可能落在这两处（守卫
// fushi `test/storage/picked_video_copy_landing_guard_test.dart`）。
const Set<String> _kPickedVideoCopyAreas = <String>{
  kPickedVideoCopiesArea,
  kInboxImportsArea,
};

ManagedLedgerSpec _ledger(
  ManagedFileOwnerKind owner,
  Set<String> areas, {
  bool isDir = false,
  bool releaseOnChange = true,
}) => ManagedLedgerSpec(
  owner,
  areas: areas,
  isDir: isDir,
  releaseOnChange: releaseOnChange,
);

/// 结构停在 [schemaVersion] 的库里有的路径列（按表定义文件出现顺序）。
///
/// 清单的**唯一入口**，没有不带版本的整份：迁移台阶传自己的版本号——那时后面台阶的表和列还
/// 没建，访问就是 `no such table`，升级中断、库打不开；开好的库传 [kFushiDbSchemaVersion]。
List<StoredPathColumn> storedPathColumnsAt(int schemaVersion) =>
    <StoredPathColumn>[
      for (final StoredPathColumn column in _storedPathColumns)
        if (column.sinceSchema <= schemaVersion) column,
    ];

final List<StoredPathColumn>
_storedPathColumns = List<StoredPathColumn>.unmodifiable(<StoredPathColumn>[
  // ── 有声书 / 字幕书 ──
  StoredPathColumn(
    (FushiDatabase db) => db.audiobooks.audioRoot,
    _bare,
    empty: EmptyStoredPath.toNull,
    ledger: _ledger(
      ManagedFileOwnerKind.audiobook,
      _kAudiobookAreas,
      isDir: true,
    ),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.audiobooks.audioPathsJson,
    _stringList,
    empty: EmptyStoredPath.keep,
    ledger: _ledger(ManagedFileOwnerKind.audiobook, _kAudiobookAreas),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.audiobooks.alignmentPath,
    _bare,
    empty: EmptyStoredPath.sentinel,
    ledger: _ledger(ManagedFileOwnerKind.audiobook, _kAudiobookAreas),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.srtBooks.audioRoot,
    _bare,
    empty: EmptyStoredPath.toNull,
    ledger: _ledger(
      ManagedFileOwnerKind.srtBook,
      _kAudiobookAreas,
      isDir: true,
    ),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.srtBooks.audioPathsJson,
    _stringList,
    empty: EmptyStoredPath.keep,
    ledger: _ledger(ManagedFileOwnerKind.srtBook, _kAudiobookAreas),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.srtBooks.srtPath,
    _bare,
    empty: EmptyStoredPath.sentinel,
    ledger: _ledger(ManagedFileOwnerKind.srtBook, _kAudiobookAreas),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.srtBooks.coverPath,
    _bare,
    empty: EmptyStoredPath.toNull,
    ledger: _ledger(ManagedFileOwnerKind.srtBook, _kAudiobookAreas),
  ),
  // I1 段把它们写成逻辑路径文本；这里再按清单过一遍（已是逻辑路径的值原样），任何
  // 一条路线漏换算都不会留下绝对路径。
  StoredPathColumn(
    (FushiDatabase db) => db.srtBooks.audioMissingDismissedPathsJson,
    _stringList,
    empty: EmptyStoredPath.keep,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.srtBooks.detachedAudioPathsJson,
    _stringList,
    empty: EmptyStoredPath.keep,
  ),
  // ── EPUB / 漫画 ──
  // 在线漫画的书行没有本地正文：空串 = 没有（online_manga_library_service）。
  StoredPathColumn(
    (FushiDatabase db) => db.epubBooks.extractDir,
    _bare,
    empty: EmptyStoredPath.sentinel,
    ledger: _ledger(ManagedFileOwnerKind.epubBook, _kBookAreas, isDir: true),
  ),
  // ── 视频 ──
  // 外挂字幕副本（主 / 副）只在属主删除时释放、改值不释放：播放列表换集每选一集字幕
  // 就拷一份进 `video_subtitles/`，库里只记最后选中的那一份；换回前一集时还要用前一份
  // （`VideoStorage` 类文档）。每次写下的值都在写入事务里入队登记，属主删掉时这些副本一并回收。
  // 播放列表书行（`video/playlist/…`）没有单一主文件：空串 = 没有，各集路径在
  // playlist_json（sync_root_spill_prune_test 里的「与用户 DB 现象一致」）。
  // 选择器副本（`imported_videos`，v185 起 iOS / 安卓缓存里的存量副本也已搬进来）与 iOS
  // 收件箱批次（`inbox_imports`）是属主自有文件，只由账本回收；用户原件不在受管区域，账本
  // 不碰——删原件只有「同时删除本地文件」这一种用户意图（拍板台 `design-b3-d3-playlist-ledger`）。
  StoredPathColumn(
    (FushiDatabase db) => db.videoBooks.videoPath,
    _bare,
    empty: EmptyStoredPath.sentinel,
    ledger: _ledger(ManagedFileOwnerKind.videoBook, _kPickedVideoCopyAreas),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.videoBooks.subtitleSource,
    _subtitle,
    empty: EmptyStoredPath.keep,
    ledger: _ledger(
      ManagedFileOwnerKind.videoBook,
      _kSubtitleAreas,
      releaseOnChange: false,
    ),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.videoBooks.coverPath,
    _bare,
    empty: EmptyStoredPath.toNull,
    ledger: _ledger(ManagedFileOwnerKind.videoBook, _kCoverAreas),
  ),
  // 播放列表各集逐成员记账（设计 §3.2）：同 `video_path`，只有落在副本区域的成员归账本。
  StoredPathColumn(
    (FushiDatabase db) => db.videoBooks.playlistJson,
    kPlaylistJsonShape,
    empty: EmptyStoredPath.keep,
    ledger: _ledger(ManagedFileOwnerKind.videoBook, _kPickedVideoCopyAreas),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.videoPlaybackSettings.secondarySubtitle,
    _subtitle,
    empty: EmptyStoredPath.keep,
    ledger: _ledger(
      ManagedFileOwnerKind.videoPlaybackSetting,
      _kSubtitleAreas,
      releaseOnChange: false,
    ),
  ),
  // ── 合集 / 刮削图 ──
  StoredPathColumn(
    (FushiDatabase db) => db.mediaCollections.sourceFolderPath,
    _bare,
    empty: EmptyStoredPath.toNull,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.mediaCollections.coverPath,
    _bare,
    empty: EmptyStoredPath.toNull,
    ledger: _ledger(ManagedFileOwnerKind.mediaCollection, _kCoverAreas),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.collectionScrapeMeta.backdropPath,
    _bare,
    empty: EmptyStoredPath.toNull,
    ledger: _ledger(ManagedFileOwnerKind.collectionScrapeMeta, _kCoverAreas),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.collectionRelations.coverPath,
    _bare,
    empty: EmptyStoredPath.toNull,
    ledger: _ledger(ManagedFileOwnerKind.collectionRelation, _kCoverAreas),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.mediaImages.path,
    _bare,
    empty: EmptyStoredPath.deleteRow,
    ledger: _ledger(ManagedFileOwnerKind.mediaImage, _kCoverAreas),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.itemImages.path,
    _bare,
    empty: EmptyStoredPath.deleteRow,
    ledger: _ledger(ManagedFileOwnerKind.itemImage, _kCoverAreas),
  ),
  // ── 视频元数据 ──
  StoredPathColumn(
    (FushiDatabase db) => db.videoMetadataPeople.profilePath,
    _bare,
    empty: EmptyStoredPath.toNull,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.videoMetadataCharacters.imagePath,
    _bare,
    empty: EmptyStoredPath.toNull,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.videoMetadataImages.localPath,
    _bare,
    empty: EmptyStoredPath.toNull,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.videoMetadataExtras.thumbnailPath,
    _bare,
    empty: EmptyStoredPath.toNull,
    ledger: _ledger(ManagedFileOwnerKind.videoMetadataExtra, _kCoverAreas),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.videoSidecarArtifacts.path,
    _bare,
    empty: EmptyStoredPath.deleteRow,
    unique: const UniquePathKey(
      keepOrder: 'updated_at DESC, id DESC',
      reason: '同一个物理 sidecar 只该有一条所有权记录：留最近更新的那条。',
    ),
  ),
  // ── 下载 ──
  StoredPathColumn(
    (FushiDatabase db) => db.videoDownloadJobs.observedSavePath,
    _bare,
    empty: EmptyStoredPath.toNull,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.videoDownloadJobFiles.finalAbsolutePath,
    _bare,
    empty: EmptyStoredPath.toNull,
  ),
  // 下载字幕的暂存 / 落位副本（`video_subtitles/staging/…`、`video_subtitles/…`）：任务行
  // 活着时留着，任务行删掉、或暂存路径落位后清空时释放（落位副本同时被视频行的
  // `subtitle_source` 指着时留到两边都放手）。
  StoredPathColumn(
    (FushiDatabase db) => db.videoDownloadJobSubtitles.stagedPath,
    _bare,
    empty: EmptyStoredPath.toNull,
    ledger: _ledger(ManagedFileOwnerKind.videoDownloadJob, _kSubtitleAreas),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.videoDownloadJobSubtitles.finalPath,
    _bare,
    empty: EmptyStoredPath.toNull,
    ledger: _ledger(ManagedFileOwnerKind.videoDownloadJob, _kSubtitleAreas),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.webBrowserDownloads.savedPath,
    _bare,
    empty: EmptyStoredPath.toNull,
  ),
  // ── 游戏 ──
  // 空串 = 「仅元数据」的游戏（`GalgameEntry.hasLocalExe`、库筛选 metadataOnly；详情页
  // 清空 exe 路径就写空串）。
  StoredPathColumn(
    (FushiDatabase db) => db.galgames.exePath,
    _bare,
    empty: EmptyStoredPath.sentinel,
  ),
  // 空串 = 用 exe 所在目录。
  StoredPathColumn(
    (FushiDatabase db) => db.galgames.workdir,
    _bare,
    empty: EmptyStoredPath.sentinel,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.galgames.coverPath,
    _bare,
    empty: EmptyStoredPath.toNull,
    ledger: _ledger(ManagedFileOwnerKind.galgame, _kGameCoverAreas),
  ),
  // ── 按路径键控的视频缓存 ──
  StoredPathColumn(
    (FushiDatabase db) => db.videoFileSpecs.filePath,
    _bare,
    empty: EmptyStoredPath.deleteRow,
    unique: const UniquePathKey(
      keepOrder: 'probed_at DESC, rowid DESC',
      reason: '规格探测缓存：留最近探测的那条（其余是同一文件的旧快照）。',
    ),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.anidbFileIdentities.filePath,
    _bare,
    empty: EmptyStoredPath.toNull,
  ),
  // ── 按目录指定的季号 ──
  StoredPathColumn(
    (FushiDatabase db) => db.videoDirectorySeasons.directoryPath,
    _bare,
    sinceSchema: 193,
    empty: EmptyStoredPath.deleteRow,
    unique: const UniquePathKey(
      keepOrder: 'updated_at DESC, rowid DESC',
      reason: '用户给同一个目录指定的季号：留最近一次的选择。',
    ),
  ),
  // ── 最近打开 ──
  StoredPathColumn(
    (FushiDatabase db) => db.mediaOpenHistory.snapshotJson,
    kMediaSnapshotJsonShape,
    empty: EmptyStoredPath.keep,
  ),
  // ── 音乐 ──
  // 曲目行就是一个音频文件：空路径的行指不到任何文件、也不可能被重扫认回（path_key
  // 由路径算出），删掉。
  StoredPathColumn(
    (FushiDatabase db) => db.musicTracks.path,
    _bare,
    empty: EmptyStoredPath.deleteRow,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.musicAlbums.coverPath,
    _bare,
    empty: EmptyStoredPath.toNull,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.musicVideos.ref,
    _bare,
    empty: EmptyStoredPath.keep,
    unique: const UniquePathKey(
      otherColumns: <String>['track_uid', 'kind'],
      keepOrder: 'is_user_bound DESC, updated_at DESC, id DESC',
      reason:
          '用户数据（绑定、调过的偏移）：用户绑定的优先，其次最近更新的；'
          '被并掉的行数记进 detail_json。',
    ),
    rowFilter: "kind = 'local'",
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.musicDiscSources.path,
    _bare,
    empty: EmptyStoredPath.deleteRow,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.musicServerDownloads.filePath,
    _bare,
    empty: EmptyStoredPath.deleteRow,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.musicServerDownloads.coverPath,
    _bare,
    empty: EmptyStoredPath.toNull,
  ),
  // 最近播放的快照：插件曲目 / 服务器曲目只能靠它重播，本地曲目被删 / 重扫换 uid 后
  // 靠它兜底——是要重开的引用，不是纯历史。插件 URI、流地址原样（`UriPath`）。
  StoredPathColumn(
    (FushiDatabase db) => db.musicPlayEvents.path,
    _bare,
    empty: EmptyStoredPath.toNull,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.musicPlayEvents.coverPath,
    _bare,
    empty: EmptyStoredPath.toNull,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.musicPlayEvents.sourceCover,
    _bare,
    empty: EmptyStoredPath.toNull,
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.musicVideoPrints.path,
    _bare,
    empty: EmptyStoredPath.deleteRow,
    unique: const UniquePathKey(
      keepOrder: 'computed_at DESC, rowid DESC',
      reason: '声纹缓存：留最近算的那条。',
    ),
  ),
  StoredPathColumn(
    (FushiDatabase db) => db.musicVideoMatchFiles.path,
    _bare,
    empty: EmptyStoredPath.deleteRow,
    unique: const UniquePathKey(
      keepOrder: 'id DESC',
      reason: '对齐记录缓存：留最近登记的那个版本，另一行的配对随它级联删掉、下次重对。',
    ),
  ),
]);

const String _kPlain = '标识 / 键、名称、枚举、正文、URL、远端 id 或元数据文本，不指向本机文件。';

/// 不承载文件引用的文本列（按表名排序；结构守卫要求全部文本列都在这里或
/// [storedPathColumnsAt] 里，且这里列出的列都真实存在）。
const List<NotStoredPathText> kNotStoredPathTextColumns = <NotStoredPathText>[
  NotStoredPathText('activity_events', <String>[
    'event_type',
    'media_type',
    'title',
    'media_key',
    'date_key',
  ], _kPlain),
  NotStoredPathText('adaptation_progress_anchors', <String>[
    'source_kind',
    'source_key',
    'adaptation_kind',
    'adaptation_key',
    'source_unit',
  ], _kPlain),
  NotStoredPathText(
    'ai_agent_actions',
    <String>['undo_payload_json'],
    '撤销载荷：操作目录的类型化参数（书 / 视频 uid 等）。视频认领快照里抓下的表行带路径列，'
        '但那是撤销时整行写回的数据，不是本列的文件引用：写回经 `storeRawPathColumns` 按清单换算'
        '（v183 前抓的绝对路径换成逻辑路径），本列不改写。',
  ),
  NotStoredPathText('ai_agent_actions', <String>[
    'session_id',
    'op_id',
    'args_json',
    'risk',
    'confirmation',
    'result_code',
    'before_text',
    'after_text',
    'undo_status',
  ], _kPlain),
  NotStoredPathText('ai_agent_sessions', <String>[
    'id',
    'title',
    'scene',
    'payload_json',
    'profile_uid',
    'origin_peer_id',
  ], _kPlain),
  NotStoredPathText('airing_calendar_cache', <String>[
    'signature',
    'episodes_json',
  ], _kPlain),
  NotStoredPathText('anidb_file_identities', <String>[
    'ed2k',
    'episode_number',
    'romaji_title',
    'kanji_title',
    'english_title',
    'episode_title',
    'episode_romaji_title',
    'episode_kanji_title',
    'other_episodes',
    'anime_type',
  ], _kPlain),
  NotStoredPathText('anki_mappings', <String>[
    'label',
    'model',
    'export_field_keys_json',
    'creator_field_keys_json',
    'creator_collapsed_field_keys_json',
    'tags_json',
    'enhancements_json',
    'actions_json',
  ], _kPlain),
  NotStoredPathText('audio_cues', <String>[
    'book_key',
    'chapter_href',
    'text_fragment_id',
    'cue_text',
    'token_timing_json',
  ], _kPlain),
  NotStoredPathText('audiobook_identities', <String>[
    'audiobook_id',
    'text_binding',
    'book_key',
    'srt_uid',
    'progress_key',
  ], _kPlain),
  NotStoredPathText('audiobook_playback_settings', <String>[
    'progress_key',
  ], _kPlain),
  NotStoredPathText('audiobook_progress', <String>['progress_key'], _kPlain),
  NotStoredPathText('audiobooks', <String>[
    'book_key',
    'alignment_format',
    'health_kind_raw',
    'health_reason',
    'audiobook_id',
  ], _kPlain),
  NotStoredPathText('book_custom_css', <String>[
    'relative_path',
  ], '相对 extract_dir 的相对路径。'),
  NotStoredPathText('book_custom_css', <String>[
    'book_uid',
    'content',
  ], _kPlain),
  NotStoredPathText('book_profiles', <String>['book_key'], _kPlain),
  NotStoredPathText('book_tag_membership_tombstones', <String>[
    'item_key',
    'media_type',
    'tag_name',
  ], _kPlain),
  NotStoredPathText('book_tags', <String>['name'], _kPlain),
  NotStoredPathText('book_tombstones', <String>['book_key'], _kPlain),
  NotStoredPathText('bookmarks', <String>[
    'custom_title',
    'note',
    'book_uid',
    'label',
    'book_title',
    'chapter_key',
  ], _kPlain),
  NotStoredPathText('clipboard_history', <String>['content'], _kPlain),
  NotStoredPathText('collection_book_aliases', <String>[
    'local_uid',
    'remote_key',
  ], _kPlain),
  NotStoredPathText('collection_member_tombstones', <String>[
    'collection_name',
    'collection_type',
    'media_type',
    'entry_key',
    'organize_key',
  ], _kPlain),
  NotStoredPathText('collection_relations', <String>[
    'book_uid',
    'relation_type',
    'target_book_uid',
    'source',
    'subject_id',
    'title',
    'cover_url',
  ], _kPlain),
  NotStoredPathText('collection_scrape_meta', <String>[
    'source',
    'subject_id',
    'title',
    'original_title',
    'summary',
    'air_date',
    'tags_json',
    'infobox_json',
    'detail_url',
  ], _kPlain),
  NotStoredPathText('dictionary_history', <String>['result_json'], _kPlain),
  NotStoredPathText('dictionary_metadata', <String>[
    'name',
    'format_key',
    'type',
    'metadata_json',
    'hidden_languages_json',
    'collapsed_languages_json',
    'expanded_languages_json',
    'language_override',
    'display_name',
  ], _kPlain),
  NotStoredPathText('epub_books', <String>[
    'cover_path',
  ], '相对 extract_dir 的 href / PDF 的 cover.png / 漫画的相对路径（随 extract_dir 解析）。'),
  NotStoredPathText(
    'epub_books',
    <String>['epub_path'],
    '多语义：裸 basename / document.pdf / manga.json / 来源扫描时的原件路径；来源成员关系归 E3 的 source_entries，打开书只认 extract_dir。',
  ),
  NotStoredPathText('epub_books', <String>[
    'book_key',
    'uid',
    'title',
    'author',
    'chapters_json',
    'toc_json',
    'text_chapter_rule',
    'source_metadata',
    'language',
    'format',
    'manga_reading_mode',
    'isbn',
  ], _kPlain),
  NotStoredPathText('epub_spread_cache', <String>[
    'book_id',
    'matches_json',
  ], _kPlain),
  NotStoredPathText('favorite_sentences', <String>[
    'origin_locator',
  ], '远端条目的重开规格（与 stream_spec_json 同形，URL），不是本机文件。'),
  NotStoredPathText('favorite_sentences', <String>[
    'id',
    'sentence',
    'book_title',
    'chapter_label',
    'book_key',
    'color',
    'source',
    'date_key',
    'expression',
    'reading',
    'origin_source_id',
    'primary_subtitle',
    'secondary_subtitle',
  ], _kPlain),
  NotStoredPathText('favorite_words', <String>[
    'expression',
    'reading',
    'glossary',
    'source_type',
    'book_key',
    'title',
    'date_key',
    'sentence',
    'primary_subtitle',
    'secondary_subtitle',
  ], _kPlain),
  NotStoredPathText('fushi_paired_peers', <String>[
    'peer_id',
    'device_name',
    'token',
    'last_seen_ip',
  ], _kPlain),
  NotStoredPathText('galgame_capture_memories', <String>[
    'exe_key',
    'memory_json',
  ], _kPlain),
  NotStoredPathText('galgame_lookup_surfaces', <String>[
    'profile_json',
  ], '含 exePath 的副本，只作 exe 身份（与 exe_key 同源）比对；启动游戏只认 galgames.exe_path。'),
  NotStoredPathText('galgame_lookup_surfaces', <String>['exe_key'], _kPlain),
  NotStoredPathText('galgame_sessions', <String>[
    'game_id',
    'date_key',
    'game_title',
    'device_id',
  ], _kPlain),
  NotStoredPathText('galgame_sources', <String>[
    'game_id',
    'source',
    'external_id',
    'data_json',
  ], _kPlain),
  NotStoredPathText('galgames', <String>[
    'id',
    'name',
    'language',
    'launch_args',
    'upscaling_mode',
    'japanese_locale_mode',
    'primary_source',
    'release_date',
    'custom_data_json',
    'cover_origin',
  ], _kPlain),
  NotStoredPathText('game_voice_casts', <String>[
    'game_id',
    'vndb_id',
    'cast_json',
  ], _kPlain),
  NotStoredPathText('item_images', <String>[
    'media_type',
    'entry_key',
    'kind',
    'source_url',
  ], _kPlain),
  NotStoredPathText('item_scrape_meta', <String>[
    'media_type',
    'entry_key',
    'source',
    'subject_id',
    'title',
    'original_title',
    'summary',
    'air_date',
    'tags_json',
    'detail_url',
    'locked_fields',
  ], _kPlain),
  NotStoredPathText('language_profiles', <String>['language_tag'], _kPlain),
  NotStoredPathText('library_enrichment_jobs', <String>[
    'unit_type',
    'unit_uid',
    'job_kind',
    'state',
    'input_signature',
    'last_error',
    'claimed_by',
  ], _kPlain),
  NotStoredPathText('library_organize_changes', <String>[
    'payload_json',
  ], '整理动作的历史快照（只读回顾，不供重开）。'),
  NotStoredPathText('library_organize_changes', <String>[
    'kind',
    'collection_name',
    'collection_type',
    'organize_key',
    'source',
    'confidence',
  ], _kPlain),
  NotStoredPathText('library_organize_runs', <String>[
    'domain',
    'trigger',
    'status',
    'provider_name',
    'model',
    'error',
  ], _kPlain),
  NotStoredPathText('lnreader_plugin_storage', <String>[
    'plugin_id',
    'storage_key',
    'value_json',
  ], _kPlain),
  NotStoredPathText('lnreader_plugins', <String>[
    'plugin_id',
    'name',
    'site',
    'lang',
    'version',
    'url',
    'icon_url',
    'store_url',
  ], _kPlain),
  NotStoredPathText('lnreader_stores', <String>['index_url', 'name'], _kPlain),
  NotStoredPathText('lookup_mining_counters', <String>[
    'book_key',
    'title',
    'source_type',
    'date_key',
  ], _kPlain),
  NotStoredPathText(
    'managed_file_intake',
    <String>['value'],
    '账本待分类队列里属主账本列值的瞬时快照（D3）：设备本地、排空即删，不是事实来源，'
        '不换算（事实来源是属主列本身，已在清单里）。',
  ),
  NotStoredPathText('managed_file_intake', <String>[
    'owner_kind',
    'owner_id',
    'column_name',
  ], _kPlain),
  NotStoredPathText('managed_file_refs', <String>[
    'rel_path',
  ], '根下相对路径，根由同行 root_id 给出（D3）。'),
  NotStoredPathText('managed_file_refs', <String>[
    'root_id',
    'owner_kind',
    'owner_id',
  ], _kPlain),
  NotStoredPathText('managed_files', <String>[
    'rel_path',
  ], '根下相对路径，根由同行 root_id 给出（D3）。'),
  NotStoredPathText('managed_files', <String>[
    'root_id',
    'area_id',
    'state',
    'last_error',
  ], _kPlain),
  NotStoredPathText('manga_chapter_states', <String>[
    'book_uid',
    'chapter_key',
  ], _kPlain),
  NotStoredPathText('manga_download_jobs', <String>[
    'job_id',
    'kind',
    'book_key',
    'chapter_key',
    'runtime',
    'title',
    'chapter_title',
    'status',
    'last_error',
  ], _kPlain),
  NotStoredPathText('manga_extension_stores', <String>[
    'index_url',
    'name',
    'badge_label',
    'signing_key',
    'contact_json',
    'format',
    'extension_list_url',
    'etag',
    'last_modified',
    'last_error',
    'media_kind',
  ], _kPlain),
  NotStoredPathText('manga_extensions', <String>[
    'apk_path',
  ], '相对 Mihon 扩展根的相对路径。'),
  NotStoredPathText('manga_extensions', <String>[
    'package_name',
    'store_url',
    'name',
    'version_name',
    'lib_version',
    'language',
    'apk_sha256',
    'signer_sha256',
    'media_kind',
  ], _kPlain),
  NotStoredPathText('manga_online_sources', <String>[
    'extension_package',
    'source_id',
    'name',
    'language',
    'base_url',
    'media_kind',
  ], _kPlain),
  NotStoredPathText('manga_reader_overrides', <String>[
    'book_uid',
    'overrides_json',
  ], _kPlain),
  NotStoredPathText('manga_source_preferences', <String>[
    'extension_package',
    'source_id',
    'preference_key',
    'preference_type',
    'value_json',
  ], _kPlain),
  NotStoredPathText('manga_trusted_signers', <String>[
    'fingerprint',
    'label',
    'origin',
  ], _kPlain),
  NotStoredPathText('media_collection_items', <String>[
    'media_type',
    'entry_key',
  ], _kPlain),
  NotStoredPathText('media_collections', <String>[
    'cover_source',
  ], '封面来源种类（枚举）。'),
  NotStoredPathText('media_collections', <String>[
    'name',
    'collection_type',
    'audio_track_id',
    'subtitle_language',
    'subtitle_release_group',
    'content_language',
    'origin',
    'organize_key',
    'organize_aliases',
  ], _kPlain),
  NotStoredPathText('media_images', <String>[
    'book_uid',
    'kind',
    'source_url',
  ], _kPlain),
  NotStoredPathText('media_link_ai_verdicts', <String>[
    'a_kind',
    'a_key',
    'b_kind',
    'b_key',
    'fingerprint',
    'relation',
    'reason',
  ], _kPlain),
  NotStoredPathText('media_links', <String>[
    'from_kind',
    'from_key',
    'relation',
    'to_kind',
    'to_key',
    'role',
    'episode_range',
    'source',
    'confirmed_by',
    'reason',
  ], _kPlain),
  NotStoredPathText('media_lock_credentials', <String>[
    'credential_key',
    'verifier',
  ], _kPlain),
  NotStoredPathText('media_locked_flags', <String>[
    'media_kind',
    'entry_key',
  ], _kPlain),
  NotStoredPathText('media_nsfw_flags', <String>[
    'media_kind',
    'entry_key',
  ], _kPlain),
  NotStoredPathText('media_open_history', <String>[
    'media_type',
    'media_source',
    'media_id',
  ], _kPlain),
  NotStoredPathText('media_play_coverage', <String>[
    'media_type',
    'media_uid',
    'coverage_json',
  ], _kPlain),
  NotStoredPathText('media_privacy_flags', <String>[
    'media_kind',
    'entry_key',
  ], _kPlain),
  NotStoredPathText('media_sources', <String>[
    'root_path',
  ], '来源根的定义本身（fushi-src://<id>/ 的根），不是引用；经 DatabaseDefinedRoots 登记。'),
  NotStoredPathText('media_sources', <String>[
    'config_json',
  ], '网络连接参数 / iOS 安全作用域书签，不是文件引用。'),
  NotStoredPathText('media_sources', <String>[
    'label',
    'media_kind',
    'transport',
    'last_scan_error',
    'video_grouping_mode',
  ], _kPlain),
  NotStoredPathText('media_tracking_activity', <String>[
    'provider',
    'media_type',
    'media_key',
    'media_title',
    'kind',
    'progress_mode',
    'error',
  ], _kPlain),
  NotStoredPathText('media_tracking_ignored', <String>[
    'media_type',
    'media_key',
    'media_title',
    'kind',
  ], _kPlain),
  NotStoredPathText('media_tracking_mappings', <String>[
    'provider',
    'media_type',
    'media_key',
    'media_title',
    'kind',
    'subject_name',
    'progress_mode',
    'link_source',
  ], _kPlain),
  NotStoredPathText('media_tracking_outbox', <String>['last_error'], _kPlain),
  NotStoredPathText('media_tracking_remote_episodes', <String>[
    'media_key',
    'group_key',
    'series_title',
    'title',
    'server_name',
  ], _kPlain),
  NotStoredPathText('media_tracking_suggestions', <String>[
    'provider',
    'media_type',
    'media_key',
    'subject_name',
    'subject_kind',
    'details_json',
  ], _kPlain),
  NotStoredPathText('media_type_profiles', <String>['media_type'], _kPlain),
  NotStoredPathText('mined_glossaries', <String>['markup'], _kPlain),
  NotStoredPathText('mined_glossary_styles', <String>[
    'content_hash',
    'css',
  ], _kPlain),
  NotStoredPathText('mined_sentences', <String>[
    'expression',
    'reading',
    'sentence',
    'source',
    'document_title',
    'chapter_label',
    'book_key',
    'date_key',
    'anki_collection',
  ], _kPlain),
  NotStoredPathText('mining_statistics', <String>[
    'source_type',
    'date_key',
  ], _kPlain),
  NotStoredPathText('music_albums', <String>[
    'album_uid',
    'title',
    'title_sort',
    'album_artist_credit',
    'mb_release_id',
    'mb_release_group_id',
    'catalog_no',
    'release_date',
    'cover_track_uid',
    'disc_uid',
  ], _kPlain),
  NotStoredPathText('music_artists', <String>[
    'artist_uid',
    'name',
    'sort_name',
    'mb_artist_id',
    'kind',
  ], _kPlain),
  NotStoredPathText('music_auto_source_dismissals', <String>[
    'root_path',
  ], '被用户拒绝的自动来源根（与 media_sources.root_path 同语义的根定义）。'),
  NotStoredPathText('music_disc_sources', <String>[
    'disc_uid',
    'kind',
    'volume_id',
    'title_map_json',
  ], _kPlain),
  NotStoredPathText('music_locked_fields', <String>[
    'entity_kind',
    'entity_uid',
    'field',
  ], _kPlain),
  NotStoredPathText('music_lyrics', <String>[
    'track_uid',
    'source',
    'format',
    'timing_quality',
  ], _kPlain),
  NotStoredPathText('music_metadata_raw_snapshots', <String>[
    'provider',
    'snapshot_kind',
    'external_id',
    'raw_json',
  ], _kPlain),
  NotStoredPathText('music_play_events', <String>[
    'track_uid',
    'title',
    'artist',
    'album',
    'album_uid',
    'source_kind',
    'source_id',
    'source_title',
  ], _kPlain),
  NotStoredPathText('music_playlist_entries', <String>[
    'playlist_uid',
    'track_uid',
  ], _kPlain),
  NotStoredPathText('music_playlist_file_imports', <String>[
    'playlist_uid',
    'file_digest',
    'entries_digest',
  ], _kPlain),
  NotStoredPathText('music_playlists', <String>[
    'playlist_uid',
    'name',
    'rules_json',
  ], _kPlain),
  NotStoredPathText('music_remote_tracks', <String>[
    'cover_ref',
  ], '服务器 / 插件侧的封面引用（不是本机路径）。'),
  NotStoredPathText('music_remote_tracks', <String>[
    'track_uid',
    'kind',
    'source_key',
    'item_id',
    'title',
    'artist',
    'album',
    'cover_url',
    'album_id',
    'artist_refs',
  ], _kPlain),
  NotStoredPathText('music_resume_points', <String>['track_uid'], _kPlain),
  NotStoredPathText('music_scrape_meta', <String>[
    'track_uid',
    'status',
    'method',
    'mb_recording_id',
    'mb_release_id',
    'mb_release_group_id',
    'mb_work_id',
    'mb_artist_id',
    'acoustid',
    'title',
    'artist_credit',
    'album_title',
    'album_artist_credit',
    'release_date',
    'catalog_no',
    'original_recording_id',
    'original_title',
    'original_artist_credit',
    'original_release_date',
    'versions_json',
    'music_videos_json',
    'cover_url',
    'vgmdb_json',
    'candidates_json',
    'warnings',
  ], _kPlain),
  NotStoredPathText('music_server_downloads', <String>[
    'track_uid',
    'source_key',
    'item_id',
    'server_kind',
    'codec',
  ], _kPlain),
  NotStoredPathText('music_server_pending_actions', <String>[
    'dedupe_key',
    'action',
    'server_kind',
    'server_id',
    'item_id',
    'track_uid',
  ], _kPlain),
  NotStoredPathText('music_server_track_states', <String>[
    'track_uid',
    'server_kind',
    'server_id',
    'item_id',
  ], _kPlain),
  NotStoredPathText('music_track_credits', <String>[
    'track_uid',
    'artist_uid',
    'role',
    'credit_name',
  ], _kPlain),
  NotStoredPathText('music_track_uid_aliases', <String>[
    'alias_uid',
    'track_uid',
  ], _kPlain),
  NotStoredPathText('music_tracks', <String>[
    'path_key',
  ], '由解析后的绝对路径算出的比较键（不是引用；运行期从 resolve 后的路径重算，与现状同值）。'),
  NotStoredPathText('music_tracks', <String>[
    'track_uid',
    'codec',
    'title',
    'title_sort',
    'artist_credit',
    'album_uid',
    'scan_album_uid',
    'genre',
    'mb_recording_id',
    'mb_work_id',
    'acoustid',
  ], _kPlain),
  NotStoredPathText('music_video_match_checks', <String>['track_uid'], _kPlain),
  NotStoredPathText('music_videos', <String>['track_uid', 'kind'], _kPlain),
  NotStoredPathText('pending_mine_queue', <String>[
    'id',
    'expression',
    'reading',
    'status',
    'last_error',
    'origin_device_id',
  ], _kPlain),
  NotStoredPathText('person_identity_bridges', <String>[
    'subject',
    'object',
    'source',
  ], _kPlain),
  NotStoredPathText('preferences', <String>[
    'value',
  ], '偏好值：路径类键的值形态登记在 PrefKey.pathShape 上，由 d2/preferences 段改写、仓库边界换算。'),
  NotStoredPathText('preferences', <String>['key'], _kPlain),
  NotStoredPathText('profile_settings', <String>[
    'value',
  ], 'Profile 快照里的偏好值：同 preferences.value，由 d2/profile_settings 段改写。'),
  NotStoredPathText('profile_settings', <String>['category', 'key'], _kPlain),
  NotStoredPathText('profiles', <String>['name', 'uid'], _kPlain),
  NotStoredPathText('progress_only_books', <String>[
    'book_key',
  ], 'client 上报的 wire 书键（sanitize 过的书名），不是路径。'),
  NotStoredPathText('progress_only_positions', <String>[
    'kind',
    'item_key',
  ], '条目种类名，与有声书 bookKey / 视频 bookUid（文件名派生的身份，不含目录），不是路径。'),
  NotStoredPathText('progress_only_manga_series', <String>[
    'book_key',
    'title',
  ], 'client 在线漫画书架行的 wire 书键（运行时前缀 + 身份摘要）与上报的作品名，不是路径。'),
  NotStoredPathText(
    'progress_only_manga_chapters',
    <String>['book_key', 'chapter_key'],
    '同 progress_only_manga_series.book_key；章键是源内章节身份（章 url / 网页章节 URL），是远端标识不是本机路径。',
  ),
  NotStoredPathText('reader_positions', <String>['book_uid'], _kPlain),
  NotStoredPathText('reading_hourly_logs', <String>[
    'date_key',
    'format',
  ], _kPlain),
  NotStoredPathText('reading_statistics', <String>[
    'title',
    'date_key',
  ], _kPlain),
  NotStoredPathText('media_server_book_links', <String>[
    'host_kind',
    'host_uid',
    'provider',
    'account_id',
    'item_id',
    'position_unit',
    'tracks_json',
    'synced_server_mark',
  ], _kPlain),
  NotStoredPathText('remote_audio_bindings', <String>[
    'srt_book_uid',
    'provider',
    'server_config_id',
    'item_id',
    'episode_id',
    'tracks_json',
    'subtitle_origin',
  ], _kPlain),
  NotStoredPathText('remote_dictionary_metadata', <String>[
    'host_id',
    'name',
    'type',
    'format_key',
    'revision',
    'display_name',
    'source_language',
    'local_display_name',
  ], _kPlain),
  NotStoredPathText('revealed_images', <String>[
    'book_uid',
    'image_key',
  ], _kPlain),
  NotStoredPathText('schema_migration_segments', <String>[
    'detail_json',
  ], '迁移诊断计数（只写不读）。'),
  NotStoredPathText('schema_migration_segments', <String>[
    'segment_id',
    'kind',
  ], _kPlain),
  NotStoredPathText('search_history_items', <String>[
    'history_key',
    'search_term',
    'unique_key',
  ], _kPlain),
  NotStoredPathText('series', <String>['cover_source'], '封面来源种类（枚举，预留）。'),
  NotStoredPathText('series', <String>['name'], _kPlain),
  NotStoredPathText('shelf_entries', <String>[
    'media_type',
    'entry_key',
  ], _kPlain),
  NotStoredPathText('source_entries', <String>[
    'rel_path',
  ], '来源根下相对路径，来源由同行 source_id 给出（E3）。'),
  NotStoredPathText('source_entries', <String>[
    'entry_role',
    'media_type',
    'media_uid',
    'unit_signature',
    'content_fp',
    'state',
  ], _kPlain),
  NotStoredPathText('srt_books', <String>[
    'uid',
    'title',
    'author',
    'book_key',
    'language',
    'audiobook_id',
  ], _kPlain),
  NotStoredPathText(
    'srt_books',
    <String>['cues_not_split_files_json'],
    'cue 没能分到各音频文件时探不出时长的那几个**文件名**（basename 的 JSON 数组，只用来给用户'
        '说是哪几个文件），不是文件引用：不经根解析、不随根搬家改写（拍板台 pr4882b）。',
  ),
  NotStoredPathText('statistics_tombstones', <String>[
    'title',
    'source_type',
  ], _kPlain),
  NotStoredPathText('study_segment_tombstones', <String>[
    'media_kind',
    'media_key',
  ], _kPlain),
  NotStoredPathText('study_segments', <String>[
    'uid',
    'device_id',
    'media_kind',
    'media_key',
    'format',
    'title',
    'date_key',
  ], _kPlain),
  NotStoredPathText('sync_baselines', <String>[
    'asset_key',
    'dimension',
  ], _kPlain),
  NotStoredPathText('sync_deletion_tombstones', <String>[
    'media_type',
    'item_key',
    'cloud_folder_name',
  ], _kPlain),
  NotStoredPathText('tag_assignments', <String>[
    'media_kind',
    'entry_key',
  ], _kPlain),
  NotStoredPathText('tts_resume_points', <String>['audio_key'], '音频缓存键（不是路径）。'),
  NotStoredPathText('tts_resume_points', <String>['book_key'], _kPlain),
  NotStoredPathText('update_feed_checks', <String>['feed_kind'], _kPlain),
  NotStoredPathText('update_feed_entries', <String>[
    'entry_id',
    'kind',
    'target_key',
    'title',
    'subtitle',
    'detail_json',
  ], _kPlain),
  NotStoredPathText('video_books', <String>[
    'stream_spec_json',
  ], '流媒体重开规格（URL / header），本地视频恒 NULL。'),
  NotStoredPathText('video_books', <String>[
    'video_grouping_mode',
    'book_uid',
    'title',
    'language',
    'subtitle_format',
  ], _kPlain),
  NotStoredPathText('video_collection_section_overrides', <String>[
    'book_uid',
    'section_key',
  ], _kPlain),
  NotStoredPathText('video_content_fingerprints', <String>[
    'book_uid',
    'fingerprint',
  ], _kPlain),
  NotStoredPathText('video_download_job_files', <String>[
    'original_relative_path',
  ], '种子 / 任务内的相对路径。'),
  NotStoredPathText('video_download_job_files', <String>[
    'current_relative_path',
  ], '种子 / 任务内的相对路径。'),
  NotStoredPathText('video_download_job_files', <String>[
    'target_relative_path',
  ], '相对下载根的目标相对路径。'),
  NotStoredPathText('video_download_job_files', <String>[
    'job_id',
    'kind',
    'status',
    'error',
  ], _kPlain),
  NotStoredPathText('video_download_job_subtitles', <String>[
    'original_file_name',
  ], '文件名（不含目录）。'),
  NotStoredPathText('video_download_job_subtitles', <String>[
    'subtitle_id',
    'job_id',
    'provider',
    'selected_subtitle_id',
    'language',
    'status',
    'error',
  ], _kPlain),
  NotStoredPathText('video_download_jobs', <String>[
    'target_relative_root',
  ], '相对下载根的目标子目录。'),
  NotStoredPathText('video_download_jobs', <String>[
    'job_id',
    'resource_provider',
    'selected_resource_id',
    'magnet_uri',
    'resource_title',
    'torrent_hash',
    'metadata_provider',
    'external_id',
    'media_kind',
    'discovery_category',
    'title',
    'cover_url',
    'identity_json',
    'backend_kind',
    'backend_task_id',
    'backend_profile_id',
    'fingerprint',
    'category',
    'organization_policy',
    'subtitle_policy',
    'release_payload',
    'subtitle_pin_json',
    'lifecycle',
    'stage',
    'claimed_by',
    'last_error',
  ], _kPlain),
  NotStoredPathText('video_download_subscription_items', <String>[
    'subscription_id',
    'logical_item_key',
    'resource_provider',
    'selected_resource_id',
    'torrent_hash',
    'title',
    'job_id',
    'status',
    'error',
  ], _kPlain),
  NotStoredPathText('video_download_subscriptions', <String>[
    'subscription_id',
    'resource_provider',
    'metadata_provider',
    'external_id',
    'media_kind',
    'discovery_category',
    'title',
    'cover_url',
    'identity_json',
    'search_query',
    'filter_json',
    'mode',
    'backend_kind',
    'backend_profile_id',
    'fingerprint',
    'category',
    'organization_policy',
    'subtitle_policy',
    'subtitle_pin_json',
    'claimed_by',
    'last_error',
  ], _kPlain),
  NotStoredPathText('video_episode_binding_overrides', <String>[
    'book_uid',
  ], _kPlain),
  NotStoredPathText('video_file_specs', <String>[
    'video_codec',
    'pixel_format',
    'color_primaries',
    'color_transfer',
    'color_space',
    'audio_tracks_json',
    'subtitle_tracks_json',
  ], _kPlain),
  NotStoredPathText('video_hourly_logs', <String>['date_key'], _kPlain),
  NotStoredPathText('video_metadata_characters', <String>[
    'character_key',
    'name',
    'original_name',
    'description',
    'image_url',
  ], _kPlain),
  NotStoredPathText('video_metadata_credits', <String>[
    'person_key',
    'character_key',
    'credit_kind',
    'role_name',
    'department',
    'job',
    'language',
    'provider_credit_id',
  ], _kPlain),
  NotStoredPathText('video_metadata_episodes', <String>[
    'book_uid',
    'title',
    'overview',
    'air_date',
    'anidb_episode_number',
    'anidb_match_rating',
  ], _kPlain),
  NotStoredPathText('video_metadata_extras', <String>[
    'extra_key',
    'book_uid',
    'kind',
    'source_kind',
    'title',
    'provider',
    'provider_video_id',
    'site',
    'remote_url',
    'thumbnail_url',
    'language',
    'published_at',
  ], _kPlain),
  NotStoredPathText('video_metadata_images', <String>[
    'person_key',
    'character_key',
    'provider',
    'kind',
    'language',
    'remote_url',
    'sha256',
  ], _kPlain),
  NotStoredPathText('video_metadata_people', <String>[
    'person_key',
    'name',
    'original_name',
    'biography',
    'birthday',
    'deathday',
    'place_of_birth',
    'profile_url',
  ], _kPlain),
  NotStoredPathText('video_metadata_provider_identities', <String>[
    'identity_key',
    'person_key',
    'character_key',
    'provider',
    'external_id',
    'external_url',
  ], _kPlain),
  NotStoredPathText('video_metadata_raw_snapshots', <String>[
    'identity_key',
    'snapshot_kind',
    'locale',
    'etag',
    'raw_json',
  ], _kPlain),
  NotStoredPathText('video_metadata_seasons', <String>[
    'title',
    'overview',
    'premiere_date',
    'end_date',
  ], _kPlain),
  NotStoredPathText('video_metadata_terms', <String>[
    'term_key',
    'kind',
    'name',
    'normalized_name',
  ], _kPlain),
  NotStoredPathText('video_metadata_work_terms', <String>['term_key'], _kPlain),
  NotStoredPathText('video_metadata_works', <String>[
    'book_uid',
    'media_type',
    'title',
    'original_title',
    'overview',
    'tagline',
    'premiere_date',
    'end_date',
    'content_rating',
    'status',
    'original_language',
    'homepage',
    'episode_group_id',
    'locked_fields',
  ], _kPlain),
  NotStoredPathText('video_playback_settings', <String>[
    'video_uid',
    'audio_track_id',
    'orientation',
  ], _kPlain),
  NotStoredPathText('video_progress', <String>['video_uid'], _kPlain),
  NotStoredPathText('video_scrape_meta', <String>[
    'book_uid',
    'source',
    'subject_id',
    'title',
    'original_title',
    'summary',
    'air_date',
    'tags_json',
    'infobox_json',
    'detail_url',
  ], _kPlain),
  NotStoredPathText('video_sidecar_artifacts', <String>[
    'artifact_kind',
    'sha256',
    'generator_version',
    'write_policy',
  ], _kPlain),
  NotStoredPathText('video_source_scrape_runs', <String>[
    'scope',
    'status',
    'provider',
    'phase',
    'current_work_title',
    'summary_json',
    'last_error',
  ], _kPlain),
  NotStoredPathText('video_source_scrape_settings', <String>[
    'provider_override',
    'metadata_locale',
    'nfo_policy',
    'image_policy',
  ], _kPlain),
  NotStoredPathText('video_subtitle_glossaries', <String>[
    'work_key',
    'glossary_json',
    'source_fingerprint',
  ], _kPlain),
  NotStoredPathText('video_subtitle_text_overrides', <String>[
    'video_key',
    'source_key',
    'original_text',
    'edited_text',
  ], _kPlain),
  NotStoredPathText('video_theme_song_spans', <String>[
    'book_uid',
    'track_uid',
  ], _kPlain),
  NotStoredPathText('video_watch_statistics', <String>[
    'title',
    'book_uid',
    'date_key',
  ], _kPlain),
  NotStoredPathText('web_browser_bookmarks', <String>[
    'uid',
    'title',
    'url',
  ], _kPlain),
  NotStoredPathText('web_browser_closed_tabs', <String>[
    'url',
    'title',
  ], _kPlain),
  NotStoredPathText('web_browser_downloads', <String>[
    'file_name',
  ], '文件名（不含目录）。'),
  NotStoredPathText('web_browser_downloads', <String>[
    'url',
    'mime_type',
    'state',
  ], _kPlain),
  NotStoredPathText('web_browser_history', <String>['url', 'title'], _kPlain),
  NotStoredPathText('web_browser_session_tabs', <String>[
    'tab_id',
    'url',
    'title',
  ], _kPlain),
  NotStoredPathText('web_mine_queue', <String>[
    'book_uid',
    'video_key',
    'href',
    'sentence',
    'cue_sentence',
    'primary_subtitle',
    'secondary_subtitle',
    'fields_json',
    'status',
    'error',
  ], _kPlain),
];
