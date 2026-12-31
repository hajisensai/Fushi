/// 第 3 批（v183，一级迁移）新增的全部表（设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §2.2、§3、§10.1）。
///
/// 这里是 schema 冻结（P0）：表结构一次定下，各项 PR 只填自己的迁移段与运行期读写口，
/// 不再改本文件。新装库由 `createAll` 建；升级库由 v183 的 `s01/ddl` 段在一个事务里建
/// （`migrations/v183/s01_ddl.dart`，表与索引都从本文件生成的定义取，不手写 DDL）。
///
/// 时刻列一律 epoch 毫秒 INTEGER（不用 drift `DateTimeColumn`：它默认存秒）。
/// 每张表的备份去向登记在 app `backup_service/table_rules.part.dart`。
library;

import 'package:drift/drift.dart';

import '../storage/stored_path_values.dart';

import 'tables.dart';

// ── schema_migration_segments（§2.2 段账本） ─────────────────────────
/// v183 迁移段与宿主文件步骤的完成账本。
///
/// 每个库段 = 一个事务，**第一条语句**就是 `INSERT OR IGNORE` 本段的账本行：影响 1 行 =
/// 拿到写锁且本段没做过；0 行 = 已有已提交的行（只可能是做完了的），整段跳过。崩溃回滚
/// 时账本行随事务一起消失。段 id 与版本号无关（如 `d2/video_books`、`m2/lnreader_import`）。
@DataClassName('SchemaMigrationSegmentRow')
class SchemaMigrationSegments extends Table {
  /// 段 / 步骤 id。
  TextColumn get segmentId => text()();

  /// 段所属的 schema 台阶（本批恒 183）。
  IntColumn get schemaVersion => integer()();

  /// `db`（台阶内的库段）/ `host`（开库后的宿主文件步骤）。
  TextColumn get kind => text()();

  /// 完成时刻（毫秒）。
  IntColumn get completedAt => integer()();

  /// 诊断计数 JSON（改写了多少行、多少值落到 `fushi-ext:`、搬迁的源与目标），只写不读。
  TextColumn get detailJson => text().nullable()();

  @override
  Set<Column> get primaryKey => <Column>{segmentId};
}

// ── managed_files / managed_file_refs（§3.2 D3 受管文件账本） ─────────
/// 受管文件账本：Fushi 自己在受管根下产出的文件 / 目录。设备本地（不进备份 / 同步 /
/// Profile），恢复后由首轮对账按库里的 `StoredPath` 重建。
@DataClassName('ManagedFileRow')
@TableIndex(name: 'idx_managed_files_state', columns: <Symbol>{#state})
@TableIndex(name: 'idx_managed_files_area', columns: <Symbol>{#areaId})
class ManagedFiles extends Table {
  /// `StorageRootId.name`。
  TextColumn get rootId => text()();

  /// 根下相对路径，与 `StoredPath` 的 rel 同口径。
  TextColumn get relPath => text()();

  /// `StorageArea.id`（最长 `relativePath` 前缀命中）。
  TextColumn get areaId => text()();

  /// 书的解压目录、有声书音频目录按目录记一条。
  BoolColumn get isDir => boolean().withDefault(const Constant(false))();

  /// 字节数；NULL = 未测（由对账补，迁移不 stat）。
  IntColumn get bytes => integer().nullable()();

  /// `live` / `pending_delete` / `missing`。
  TextColumn get state => text().withDefault(const Constant('live'))();

  /// 进入当前 [state] 的时刻（毫秒）。
  IntColumn get stateSince => integer()();

  /// 回收失败次数（只记账，不原地重试）。
  IntColumn get attempts => integer().withDefault(const Constant(0))();

  /// 最近一次回收失败原因。
  TextColumn get lastError => text().nullable()();

  /// 登记时刻（毫秒）。
  IntColumn get createdAt => integer()();

  /// 最近一次对账确认存在的时刻（毫秒）。
  IntColumn get lastVerifiedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => <Column>{rootId, relPath};
}

/// 受管文件的引用：哪个属主（[ownerKind] + [ownerId]）指着这个文件。属主删除由
/// 每张属主表的 `AFTER DELETE` 触发器删引用（`migrations/v183/managed_file_triggers.dart`）；
/// 文件无引用时触发器把它置 `pending_delete`，由引擎回收器删。
@DataClassName('ManagedFileRefRow')
@TableIndex(
  name: 'idx_managed_file_refs_owner',
  columns: <Symbol>{#ownerKind, #ownerId},
)
class ManagedFileRefs extends Table {
  /// → `managed_files.root_id`。
  TextColumn get rootId => text()();

  /// → `managed_files.rel_path`。
  TextColumn get relPath => text()();

  /// 属主种类（封闭集合 `ManagedFileOwnerKind.sqlValue`）。
  TextColumn get ownerKind => text()();

  /// 属主主键的文本形态（复合主键为 `json_array(...)`）。
  TextColumn get ownerId => text()();

  /// 登记时刻（毫秒）。
  IntColumn get createdAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{rootId, relPath, ownerKind, ownerId};

  @override
  List<String> get customConstraints => const <String>[
    'FOREIGN KEY (root_id, rel_path) REFERENCES managed_files (root_id, '
        'rel_path) ON DELETE CASCADE',
  ];
}

/// 受管文件账本的待分类队列：属主表的 `AFTER INSERT` / `AFTER UPDATE` 触发器在**写属主行
/// 的同一个事务里**把账本列上指向受管根的新值记进来
/// （`migrations/v183/managed_file_triggers.dart`），引擎按宿主区域表分类、登记文件与引用
/// 后删掉（`ManagedFileLedger.drainIntake`）。属主行在分类前就被删掉（导入失败后补偿删行、导入后
/// 立刻删除、别的进程写库）时，队列里的值照样让文件进账本、因无引用直接转待删，不会漏。
///
/// 设备本地（不进备份 / 同步 / Profile），排空即删。
@DataClassName('ManagedFileIntakeRow')
class ManagedFileIntake extends Table {
  /// 入队顺序。
  IntColumn get seq => integer().autoIncrement()();

  /// 属主种类（`ManagedFileOwnerKind.sqlValue`）。
  TextColumn get ownerKind => text()();

  /// 属主主键的文本形态（与 `managed_file_refs.owner_id` 同一公式）。
  TextColumn get ownerId => text()();

  /// 值所在的账本列（属主表上的 SQL 列名）。
  TextColumn get columnName => text()();

  /// 入队时该列的值（形态由路径清单上该列的 `shape` 给出）。
  TextColumn get value => text()();
}

// ── source_entries（§3.3 E3 来源成员表） ──────────────────────────────
/// 来源根下每个文件 / 归组单元的成员事实（取代 `media_source_scan_index_` 偏好键族）。
/// 设备本地（排除出 Profile、同步、备份）。
@DataClassName('SourceEntryRow')
@TableIndex(
  name: 'idx_source_entries_media',
  columns: <Symbol>{#mediaType, #mediaUid},
)
@TableIndex(
  name: 'idx_source_entries_source_state',
  columns: <Symbol>{#sourceId, #state},
)
class SourceEntries extends Table {
  /// → `media_sources.id`（来源删除级联）。
  IntColumn get sourceId =>
      integer().references(MediaSources, #id, onDelete: KeyAction.cascade)();

  /// 相对来源根，`/` 分隔；整根是一卷时为 `.`。
  TextColumn get relPath => text()();

  /// `primary` / `sidecar` / `rejected` / `duplicate`（就是库里的某一条、但本来源没有认领权）/
  /// `dismissed`（用户从库里移除了，扫描跳过；各列在这种行上的用法见
  /// `database_source_dismissals.part.dart`）。
  TextColumn get entryRole => text()();

  /// `book` / `manga` / `audiobook` / `video` / `music` / `game`。
  TextColumn get mediaType => text()();

  /// `primary` / `sidecar` / `duplicate` 必填：条目的库身份（文本形态）。
  TextColumn get mediaUid => text().nullable()();

  /// 只在 `primary` 上：归组单元全部成员 `(rel, size, mtime)` 的签名。
  TextColumn get unitSignature => text().nullable()();

  /// 文件大小（字节）。
  IntColumn get sizeBytes => integer().nullable()();

  /// 文件修改时刻（毫秒）。
  IntColumn get mtimeMs => integer().nullable()();

  /// `rejected` 的判定指纹；`dismissed` 移除当时的内容指纹；传输声明 mtime 不可靠时 `primary` 也写。
  TextColumn get contentFp => text().nullable()();

  /// `present` / `missing`。
  TextColumn get state => text().withDefault(const Constant('present'))();

  /// 首次发现缺失的时刻（毫秒）；`dismissed` 行上是用户移除它的时刻。
  IntColumn get firstMissingAt => integer().nullable()();

  /// 最后一次见到它的扫描轮次（对应 `media_sources.last_scan_id`）。
  IntColumn get lastSeenScanId => integer().nullable()();

  @override
  Set<Column> get primaryKey => <Column>{sourceId, relPath};
}

// ── library_enrichment_jobs（§3.4 E5 入库后增强队列） ──────────────────
/// 入库后增强作业（封面 / 规格 / 指纹 / cue）。做完即删行；`failed` 是终态，直到单元
/// 签名变化或用户显式「重新获取」。设备本地。
@DataClassName('LibraryEnrichmentJobRow')
class LibraryEnrichmentJobs extends Table {
  /// 自增作业 id。
  IntColumn get jobId => integer().autoIncrement()();

  /// `video` / `audiobook` / `music` / `book`。
  TextColumn get unitType => text()();

  /// 归组单元的库身份。
  TextColumn get unitUid => text()();

  /// `cover` / `specs` / `fingerprint` / `cue`。
  TextColumn get jobKind => text()();

  /// `pending` / `running` / `failed`。
  TextColumn get state => text().withDefault(const Constant('pending'))();

  /// 入列时归组单元的签名。
  TextColumn get inputSignature => text().nullable()();

  /// 失败次数。
  IntColumn get attempts => integer().withDefault(const Constant(0))();

  /// 最近一次失败原因。
  TextColumn get lastError => text().nullable()();

  /// worker 标识；开库时把 `running` 复位为 `pending`。
  TextColumn get claimedBy => text().nullable()();

  /// 入列时刻（毫秒）。
  IntColumn get createdAt => integer()();

  /// 最近更新时刻（毫秒）。
  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => <Set<Column>>[
    <Column>{unitType, unitUid, jobKind},
  ];
}

// ── video_progress（§3.6 H1） ────────────────────────────────────────
/// 视频进度的唯一真相（本地视频与远端视频同一命名空间）。无外键：远端条目在本机没有行。
/// 类名带 `Records`：运行期值类型 `VideoProgress` 留给 H1 的 `VideoProgressStore`。
@DataClassName('VideoProgressRow')
class VideoProgressRecords extends Table {
  /// 本地 = `video_books.book_uid`；远端 = `RemoteVideoInfo.id`。
  TextColumn get videoUid => text()();

  /// 远端播放列表按集；本地合集成员各自是独立 uid，恒 0。
  IntColumn get episodeIndex => integer().withDefault(const Constant(0))();

  /// 断点（毫秒）。
  IntColumn get positionMs => integer().withDefault(const Constant(0))();

  /// 断点的 LWW 戳（毫秒）；0 = 时刻未知。只管「两份断点谁新」：标记已看 / 清除进度 /
  /// 互联抬戳都会动它，它不是观看时刻（[playedAt]）。
  IntColumn get positionAt => integer().withDefault(const Constant(0))();

  /// 这一集最近一次被播放的时刻（毫秒）；NULL = 没有观看痕迹。本机播放 = 当时；对端 /
  /// 媒体服务器 / 导入落地的断点 = 它留下时的那个时刻。标记已看 / 未看、互联抬戳不动它
  /// （v182 `video_books.last_played_at` 的语义，合集续播锚点，BUG-1542）；清除进度清掉。
  IntColumn get playedAt => integer().nullable()();

  /// 片长（毫秒）；未知为 NULL。
  IntColumn get durationMs => integer().nullable()();

  /// 看完时刻（毫秒）；NULL = 未看完。
  IntColumn get completedAt => integer().nullable()();

  /// 看完标记（含显式取消）的 LWW 戳（毫秒）。
  IntColumn get completedStampAt => integer().withDefault(const Constant(0))();

  @override
  String get tableName => 'video_progress';

  @override
  Set<Column> get primaryKey => <Column>{videoUid, episodeIndex};
}

// ── audiobook_identities（§3.7 I1） ──────────────────────────────────
/// 有声书的单一身份：`bk:<bookKey>`（有正文书）/ `srt:<uid>`（纯字幕书），建行时算一次。
@DataClassName('AudiobookIdentityRow')
class AudiobookIdentities extends Table {
  /// 稳定 id（派生规则见设计 §3.7）。
  TextColumn get audiobookId => text()();

  /// `book`（有正文书，EPUB / 漫画看 `epub_books.format`）/ `standalone_srt`。
  TextColumn get textBinding => text()();

  /// `book` 绑定的正文书。
  TextColumn get bookKey => text().nullable()();

  /// `standalone_srt` 的 `srt_books.uid`。
  TextColumn get srtUid => text().nullable()();

  /// 互联 / 云同步用的身份：`book_key` 非空取它，否则 `srt_uid`。
  TextColumn get progressKey => text().unique()();

  /// 建行时刻（毫秒）。
  IntColumn get createdAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{audiobookId};
}

// ── audiobook_progress / audiobook_playback_settings（§3.8 I2） ────────
/// 有声书播放位置（备份「进度」类别）。按 `progress_key` 键控、不加外键：远端有声书在
/// 本机可能没有行。
@DataClassName('AudiobookProgressRow')
class AudiobookProgressRecords extends Table {
  /// 与 `audiobook_identities.progress_key` 同口径。
  TextColumn get progressKey => text()();

  /// 全书毫秒。
  IntColumn get positionMs => integer().withDefault(const Constant(0))();

  /// LWW 戳（毫秒）。
  IntColumn get positionAt => integer().withDefault(const Constant(0))();

  @override
  String get tableName => 'audiobook_progress';

  @override
  Set<Column> get primaryKey => <Column>{progressKey};
}

/// 有声书逐本播放设置（备份「设置」类别）。值与戳同行原子写。
///
/// 没有「健康度浮层」列：v182 的 `audiobook_health_overlay_` 偏好存的不是开关，而是对齐
/// 健康度的一份 JSON 记录（kind / pct / reason / at），与 `audiobooks` 行上的 health
/// 四列是同一个量的两份真相；`i2/state` 把它并回 `audiobooks` 的 health 列（设计 §3.8 的
/// `health_overlay_hidden BOOLEAN` 是对该键语义的误读，I2 落地时更正）。
@DataClassName('AudiobookPlaybackSettingsRow')
class AudiobookPlaybackSettings extends Table {
  /// 与 `audiobook_identities.progress_key` 同口径。
  TextColumn get progressKey => text()();

  /// 字幕调轴（毫秒，可负）。
  IntColumn get delayMs => integer().nullable()();

  /// 调轴的 LWW 戳（毫秒）。
  IntColumn get delayAt => integer().withDefault(const Constant(0))();

  /// 倍速。
  RealColumn get speed => real().nullable()();

  /// 音量。
  RealColumn get volume => real().nullable()();

  /// 正文跟随音频。
  BoolColumn get followAudio => boolean().nullable()();

  /// 插图暂停秒数。
  IntColumn get imagePauseSec => integer().nullable()();

  /// 最近更新时刻（毫秒）。
  IntColumn get updatedAt => integer()();

  @override
  String get tableName => 'audiobook_playback_settings';

  @override
  Set<Column> get primaryKey => <Column>{progressKey};
}

// ── lnreader_*（§3.10 M2b LNReader 入库） ─────────────────────────────
/// LNReader 插件仓库。设备本地（与 `<support>/lnreader/` 目录去向一致）。
@DataClassName('LnreaderStoreRow')
class LnreaderStores extends Table {
  /// 仓库索引 URL。
  TextColumn get indexUrl => text()();

  /// 显示名。
  TextColumn get name => text()();

  /// 排序位。
  IntColumn get sortOrder => integer()();

  /// 添加时刻（毫秒）。
  IntColumn get addedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{indexUrl};
}

/// 已装 LNReader 插件（逐字段对应 `LnReaderInstalledPlugin`）。插件源码 `plugins/<id>.js`
/// 留在磁盘。设备本地。
@DataClassName('LnreaderPluginRow')
class LnreaderPlugins extends Table {
  /// 插件 id。
  TextColumn get pluginId => text()();

  /// 名称。
  TextColumn get name => text()();

  /// 站点。
  TextColumn get site => text()();

  /// 语言。
  TextColumn get lang => text()();

  /// 版本。
  TextColumn get version => text()();

  /// 插件脚本 URL。
  TextColumn get url => text()();

  /// 图标 URL。
  TextColumn get iconUrl => text()();

  /// 来自哪个仓库。
  TextColumn get storeUrl => text()();

  /// 启用。
  BoolColumn get enabled => boolean()();

  /// 置顶。
  BoolColumn get pinned => boolean()();

  /// 排序位。
  IntColumn get sortOrder => integer()();

  /// 安装时刻（毫秒）。
  IntColumn get installedAt => integer()();

  /// 源级开关「合并段内换行」（拍板台 zCkIxtnwcV；v182 `state.json` 的
  /// `mergeLineBreaks`）。
  BoolColumn get mergeLineBreaks =>
      boolean().withDefault(const Constant<bool>(false))();

  @override
  Set<Column> get primaryKey => <Column>{pluginId};
}

/// LNReader 插件的键值存储。设备本地。
///
/// **不挂外键到 `lnreader_plugins`**：卸载默认保留插件的登录态、重装接回（spec
/// 2026-10-26 §5.2），所以存储行比插件登记活得久；v182 卸载后留下的
/// `storage/<id>.json` 导入时也没有对应的插件行。与 `manga_source_preferences`
/// 不挂 `manga_extensions` 同一口径。清数据（或卸载时勾「同时清数据」）才删这里的行。
@DataClassName('LnreaderPluginStorageRow')
class LnreaderPluginStorage extends Table {
  /// 插件 id（与 `lnreader_plugins.plugin_id` 同值，不是外键，见类文档）。
  TextColumn get pluginId => text()();

  /// 存储键。
  TextColumn get storageKey => text()();

  /// 值（JSON）。
  TextColumn get valueJson => text()();

  /// 最近更新时刻（毫秒）。
  IntColumn get updatedAt => integer()();

  @override
  String get tableName => 'lnreader_plugin_storage';

  @override
  Set<Column> get primaryKey => <Column>{pluginId, storageKey};
}

// ── F5b：状态键族搬出偏好表（§10.1 第 3 条拍板） ────────────────────────
//
// 各键族搬表后的 Profile / 同步 / 备份语义（§10.1 第 3 条只拍了「搬表」，其余由集成方按
// 用户授权代拍，记在 #4752 正文「F5b 语义」与拍板台 `design-b3-f5b-backup-sync`，
// 用户可推翻）：
//
// - **不随 Profile**：这些都是「这条内容 / 这台设备」的状态（播放到哪条音轨、朗读停在
//   哪句、这首歌哪段已计过时长），不是某个人设的偏好；旧键族随 Profile 只是没登记时的默认
//   策略（`app_pref_keys.dart` 里多处注释写明「按现状默认策略登记」）。与 §10.1 第 2 条
//   视频进度不随 Profile 同理，主键不带 Profile 维度。迁移时当前 Profile 的值优先，其余
//   Profile 快照里的值只补空缺（F5b 段实现）。
// - **同步**：跨设备可达性不收窄——互联 LWW 字段（调轴 / 音轨 / 副字幕 / 副字幕调轴）
//   带逐字段戳列，其余可同步的族由 F5b 接进设置同步或互联通道；galgame 两族键是本机 exe
//   路径，与旧策略一样不同步。
// - **备份**：凡旧键族进过备份的，搬表后仍进备份（`table_rules.part.dart`），只按语义改了
//   类别：TTS 断点归「进度」、学习时长覆盖窗归「统计」（与它去重的计数表同进同出）；更新
//   流检查时刻与 `update_feed_entries` 同为设备本地；两种可重算的纯缓存不随包。
/// 每条视频（`video_books.book_uid` / 远端 `RemoteVideoInfo.id`）的播放状态：取代
/// `video_remote_delay_` / `video_remote_audio_track_` / `video_remote_secondary_subtitle_`
/// / `video_remote_secondary_delay_`（各带 `_at_` 戳孪生键）、`video_volume_<uid>`、
/// `video_speed_<uid>`、`video_orientation::<uid>`、`video_danmaku_episode/<uid>` 键族。
/// 值与戳同行原子写；值为 NULL 且戳非 0 = 显式清除过（跨设备同样收敛）。
@DataClassName('VideoPlaybackSettingsRow')
class VideoPlaybackSettings extends Table {
  /// 视频身份（与 `video_progress.video_uid` 同一命名空间）。
  TextColumn get videoUid => text()();

  /// 主字幕调轴（毫秒，可负）。
  IntColumn get delayMs => integer().nullable()();

  /// [delayMs] 的 LWW 戳（毫秒）。
  IntColumn get delayAt => integer().withDefault(const Constant(0))();

  /// 音轨 id（同一文件的轨 id 跨设备同义）。
  TextColumn get audioTrackId => text().nullable()();

  /// [audioTrackId] 的 LWW 戳（毫秒）。
  IntColumn get audioTrackAt => integer().withDefault(const Constant(0))();

  /// 副字幕来源（四态编码：本地字幕文件 / `embedded:<n>` / `off:`；本地文件那一态的
  /// 路径形态由 D2 清单管）。
  TextColumn get secondarySubtitle =>
      text().nullable().map(const StoredSubtitleSourceConverter())();

  /// [secondarySubtitle] 的 LWW 戳（毫秒）。
  IntColumn get secondarySubtitleAt =>
      integer().withDefault(const Constant(0))();

  /// 副字幕独立调轴（毫秒，可负）；NULL = 跟随主字幕。
  IntColumn get secondaryDelayMs => integer().nullable()();

  /// [secondaryDelayMs] 的 LWW 戳（毫秒）。
  IntColumn get secondaryDelayAt => integer().withDefault(const Constant(0))();

  /// 逐条记住的音量；NULL = 跟随系列 / 全局。
  RealColumn get volume => real().nullable()();

  /// [volume] 的 LWW 戳（毫秒；设置同步逐字段比较，0 = 没有可比的修改时刻）。
  IntColumn get volumeAt => integer().withDefault(const Constant(0))();

  /// 逐条记住的倍速；NULL = 跟随系列 / 全局。
  RealColumn get speed => real().nullable()();

  /// [speed] 的 LWW 戳（毫秒）。
  IntColumn get speedAt => integer().withDefault(const Constant(0))();

  /// 「记住每部作品的方向」：`landscape` / `portrait`。
  TextColumn get orientation => text().nullable()();

  /// [orientation] 的 LWW 戳（毫秒）。
  IntColumn get orientationAt => integer().withDefault(const Constant(0))();

  /// 弹幕绑定的剧集 id。
  IntColumn get danmakuEpisodeId => integer().nullable()();

  /// [danmakuEpisodeId] 的 LWW 戳（毫秒；值 NULL 且戳 > 0 = 解绑过）。
  IntColumn get danmakuEpisodeAt => integer().withDefault(const Constant(0))();

  /// 最近更新时刻（毫秒）。
  IntColumn get updatedAt => integer()();

  @override
  String get tableName => 'video_playback_settings';

  @override
  Set<Column> get primaryKey => <Column>{videoUid};
}

/// 每个视频合集（系列）记住的音量 / 倍速：取代 `video_volume_collection_<id>` /
/// `video_speed_collection_<id>`。合集删除级联。
@DataClassName('VideoCollectionPlaybackSettingsRow')
class VideoCollectionPlaybackSettings extends Table {
  /// → `media_collections.id`。
  IntColumn get collectionId => integer().references(
    MediaCollections,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// 系列音量；NULL = 跟随全局。
  RealColumn get volume => real().nullable()();

  /// [volume] 的 LWW 戳（毫秒；设置同步逐字段比较，0 = 没有可比的修改时刻）。
  IntColumn get volumeAt => integer().withDefault(const Constant(0))();

  /// 系列倍速；NULL = 跟随全局。
  RealColumn get speed => real().nullable()();

  /// [speed] 的 LWW 戳（毫秒）。
  IntColumn get speedAt => integer().withDefault(const Constant(0))();

  /// 最近更新时刻（毫秒）。
  IntColumn get updatedAt => integer()();

  @override
  String get tableName => 'video_collection_playback_settings';

  @override
  Set<Column> get primaryKey => <Column>{collectionId};
}

/// 已计入学习时长的播放时间窗并集（IntervalCoverage JSON）：取代
/// `video_watch_coverage_<uid>` 与 `music_lyric_coverage_<trackUid>` 两族。
@DataClassName('MediaPlayCoverageRow')
class MediaPlayCoverage extends Table {
  /// `video` / `music`。
  TextColumn get mediaType => text()();

  /// 视频 `book_uid` / 曲目 uid。
  TextColumn get mediaUid => text()();

  /// 时间窗并集（IntervalCoverage 的 JSON）。
  TextColumn get coverageJson => text()();

  /// 最近更新时刻（毫秒）。
  IntColumn get updatedAt => integer()();

  @override
  String get tableName => 'media_play_coverage';

  @override
  Set<Column> get primaryKey => <Column>{mediaType, mediaUid};
}

/// TTS 朗读断点（`TtsResumePoint`）：取代 `tts_resume_<bookKey>`。
@DataClassName('TtsResumePointRow')
class TtsResumePoints extends Table {
  /// 书身份（与旧键后缀同口径）。
  TextColumn get bookKey => text()();

  /// 章（section）。
  IntColumn get section => integer()();

  /// 句首匹配偏移。
  IntColumn get matchStart => integer()();

  /// 句内毫秒。
  IntColumn get offsetMs => integer()();

  /// 音频缓存键。
  TextColumn get audioKey => text()();

  /// 最近更新时刻（毫秒）。
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{bookKey};
}

/// 放送日历拉取缓存：取代 `airing_calendar_cache` 偏好键。纯缓存，写入时只留最近一次
/// 成功拉取（其余签名行同事务删）。
@DataClassName('AiringCalendarCacheRow')
class AiringCalendarCache extends Table {
  /// 缓存身份（`airingCacheSignature`）。
  TextColumn get signature => text()();

  /// 拉取完成时刻（毫秒）。
  IntColumn get fetchedAt => integer()();

  /// 周窗口的剧集列表 JSON。
  TextColumn get episodesJson => text()();

  @override
  String get tableName => 'airing_calendar_cache';

  @override
  Set<Column> get primaryKey => <Column>{signature};
}

/// 更新流各域上次后台检查完成的时刻：取代 `updates_last_check_<kind>`。
@DataClassName('UpdateFeedCheckRow')
class UpdateFeedChecks extends Table {
  /// `UpdateFeedKind.dbValue`。
  TextColumn get feedKind => text()();

  /// 上次检查完成时刻（毫秒；失败也照记）。
  IntColumn get lastCheckedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{feedKind};
}

/// EPUB 跨页配对分析缓存：取代 `spread_match:<bookId>`。
@DataClassName('EpubSpreadCacheRow')
class EpubSpreadCache extends Table {
  /// 书身份（与旧键后缀同口径）。
  TextColumn get bookId => text()();

  /// `{章序号: 与下一章成对}` 的 JSON。
  TextColumn get matchesJson => text()();

  /// 分析完成时刻（毫秒）。
  IntColumn get analyzedAt => integer()();

  @override
  String get tableName => 'epub_spread_cache';

  @override
  Set<Column> get primaryKey => <Column>{bookId};
}

/// 每个游戏的捕获选择记忆（`GalCaptureMemory` JSON）：取代 `gal_capture_memory::<exe>`。
/// 键是本机 exe 路径（小写）：不跨设备同步，但随备份「设置」类别走（同机重装后恢复找回）。
@DataClassName('GalgameCaptureMemoryRow')
class GalgameCaptureMemories extends Table {
  /// exe 路径（`_captureMemoryKeyForGame` 的口径）。
  TextColumn get exeKey => text()();

  /// `GalCaptureMemory.toJson()`。
  TextColumn get memoryJson => text()();

  /// 最近更新时刻（毫秒）。
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{exeKey};
}

/// 每个游戏的查词浮层方案（`GalLookupSurfaceProfileV1` JSON）：取代
/// `gal_lookup_surface_v1::<exe>`。键是规范化的本机 exe 路径：不跨设备同步，但随备份
/// 「设置」类别走。
@DataClassName('GalgameLookupSurfaceRow')
class GalgameLookupSurfaces extends Table {
  /// exe 路径（`GalLookupSurfaceProfileV1.normalizeExePath` 的口径）。
  TextColumn get exeKey => text()();

  /// 方案 JSON。
  TextColumn get profileJson => text()();

  /// 最近更新时刻（毫秒）。
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{exeKey};
}
