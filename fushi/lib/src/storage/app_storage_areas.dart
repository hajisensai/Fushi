/// app 的受管存储区域登记（架构重构 D1，模型见 fushi_engine `storage_area.dart`）。
///
/// [AppStorageArea] 的每个值就是一个登记项，[kAppStorageAreas] 是 app 进程的登记表
/// = 引擎区域 + app 区域。以下清单全部由它派生，不再另写：
///
/// - 数据根迁移白名单 `AppPaths.fushiOwnedDocumentsEntries`（迁移 / Android 迷途库
///   合并 / 沙盒重定位 / 库见证的判据）；
/// - 书库证据豁免 `AppPaths.libraryEvidenceIgnoredEntries` 与
///   `AppPaths.isLibraryEvidenceFileName`（书库根里 app 自己的记账物）；
/// - 存储页类目到目录的映射与区域级可删性（`storage_usage_service.dart`）。
///
/// 新增一个 Fushi 自己的目录：在这里（或引擎的 [EngineStorageArea]）加一个值，写明类目、
/// 性质与可删性，所有者用 `AppPaths.areaDirectory` / [StorageAreaPath.pathUnder] 取目录，
/// 别处不用再改。绕开登记表从数据根手拼目录由 `storage_area_derivation_guard_test.dart`
/// 拦：它是**词法**守卫（按「根的路径 + 分隔 + 任意段」认，段写成字面量、常量、变量、
/// 函数调用都算），app 与 fushi_server 用同一条判据；认不出的写法（根经名字不像根的
/// 形参传下去再拼）要靠取根函数的返回类型封堵，那是另一条流。
///
/// 可删性分两层：这里登记的是**区域级**默认值（拿不准、或运行中会被占着的一律
/// 不可删）；要按条目放开（「这个引擎装好了且没在跑才能删」），由那个子系统写一个
/// `StorageAreaOwner` 认领条目（`settings/storage_owners.dart`）。
library;

import 'package:fushi_core/fushi_core.dart'
    show
        databaseMergePendingMarkerFileName,
        kInboxImportsArea,
        MusicPluginLock,
        databasePreMergeSnapshotFileName,
        databasePreOverwriteSnapshotFileName,
        databasePreRestoreSnapshotFileName,
        databaseRestorePendingMarkerFileName,
        fushiDatabaseFileName,
        kDatabaseOpenLockFileName,
        kRestorePointsDirName,
        legacyHibikiDatabaseFileName;
import 'package:fushi_engine/foundation/storage_area.dart';

import 'package:fushi/src/storage/export_directory.dart'
    show kExportDirectoryName, kLegacyExportDirectoryName;

export 'package:fushi_engine/foundation/storage_area.dart';

/// 书库消失哨兵的文件名（BUG-5492，`LibrarySentinel`；冻结名）。
const String kLibrarySentinelFileName = '.fushi_library_sentinel';

/// 书库哨兵记录的文件名（冻结名）。
const String kLibrarySentinelRecordFileName = 'library_sentinel.json';

/// 书库内容丢失取证现场的文件名（冻结名）。
const String kLibraryContentAuditFileName = 'library_content_audit.json';

/// 「临时文件 + 改名」整份替换时，写到一半的那份接在正式名后面的后缀。
const String kAtomicWritePendingSuffix = '.tmp';

/// app 独有的区域。两个宿主都有的在引擎（[EngineStorageArea]，两边落点相同）。
enum AppStorageArea implements StorageArea {
  /// 游戏库封面 `<documents>/game_covers`：手选与自动获取同名混放，还进备份包。
  gameCovers(
    id: 'game_covers',
    relativePath: 'game_covers',
    category: StorageCategoryId.covers,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 音乐专辑封面 `<documents>/music_covers/<发行 MBID>.jpg`（`music_albums.cover_path` 指着）。
  /// 全是 app 生成的图，按条目放开删除由封面岛 `MusicCoverStorageOwner` 给出。
  musicCovers(
    id: 'music_covers',
    relativePath: 'music_covers',
    category: StorageCategoryId.covers,
    lifecycle: StorageLifecycle.userData,
  ),

  /// `<documents>/thumbnails`：用户手设的书籍封面（override 缩略图）与刮削图 / 撤销备份。
  thumbnails(
    id: 'thumbnails',
    relativePath: 'thumbnails',
    category: StorageCategoryId.covers,
    lifecycle: StorageLifecycle.userData,
  ),

  /// mpv 着色器 `<documents>/mpv_shaders`：Anime4K 下载与用户自导入混放（Anime4K 预设由
  /// 着色器所有者 `Anime4kPresetsStorageOwner` 聚成一条明细、按清单回收；用户导入的只读）。
  mpvShaders(
    id: 'mpv_shaders',
    relativePath: 'mpv_shaders',
    category: StorageCategoryId.shaders,
    lifecycle: StorageLifecycle.userData,
  ),

  /// mpv Lua 脚本 `<documents>/mpv_scripts`（全是用户导入的）。
  mpvScripts(
    id: 'mpv_scripts',
    relativePath: 'mpv_scripts',
    category: StorageCategoryId.shaders,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 备份恢复的视频落点 / iOS 收件箱旧扁平布局 `<documents>/videos`。
  restoredVideos(
    id: 'videos',
    relativePath: 'videos',
    category: StorageCategoryId.videoDownloads,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 动画下载 `<documents>/anime_downloads`（`DownloadCenterHost.startDownloadCenter`）：
  /// 对端种子租约直接放在里面（旧版的 `plans/` / `subscriptions/` 由宿主步骤
  /// `n1/legacy_plans_final` 最后导入一次）；内置引擎的默认落盘根 `content/` 与续传目录 `resume/`
  /// 是它里面的两个子目录，两个宿主都有，声明在引擎的
  /// [EngineStorageArea.downloadSaveRoot] / [EngineStorageArea.torrentFastResume]。
  animeDownloads(
    id: 'anime_downloads',
    relativePath: 'anime_downloads',
    category: StorageCategoryId.videoDownloads,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 音频 CD 抓轨产物（BUG-3312，`<documents>/audio_cd/<卷标> (<光盘id>)/`）。
  audioCd(
    id: 'audio_cd',
    relativePath: 'audio_cd',
    category: StorageCategoryId.videoDownloads,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 在线音源插件曲目下载的旧落点（`<documents>/music_downloads/<插件>/<专辑>/`）。
  musicDownloads(
    id: 'music_downloads',
    relativePath: 'music_downloads',
    category: StorageCategoryId.videoDownloads,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 改下载根时「搬已下载内容」的进行中记录 `<support>/download_root_move.json`
  /// （`DownloadRootMigrator.move`）：动任何文件之前写下，搬完删掉。中途崩溃留下的由启动时
  /// `DownloadRootMigrator.recoverInterruptedMove` 按库里的下载根是否已提交续完或撤回。
  downloadRootMoveJournal(
    id: 'download_root_move_journal',
    root: StorageRootId.support,
    relativePath: 'download_root_move.json',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// iOS「文件」App 收件箱收进来的文件（拍板台 nLXhu0d7gV，`inbox_imports/<域>/<批次>/`）。
  inboxImports(
    id: kInboxImportsArea,
    relativePath: 'inbox_imports',
    category: StorageCategoryId.videoDownloads,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 自定义字体 `<documents>/custom_fonts`（字体配置指着）。
  customFonts(
    id: 'custom_fonts',
    relativePath: 'custom_fonts',
    category: StorageCategoryId.customFonts,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 导出目录 `<documents>/fushiExport`（W2-4 前叫 [kLegacyExportDirectoryName]）。
  /// 冷启动会往里放 `.nomedia`，不算书库证据（#4366）。
  exports(
    id: 'fushi_export',
    relativePath: kExportDirectoryName,
    legacyNames: <String>[kLegacyExportDirectoryName],
    category: StorageCategoryId.exports,
    lifecycle: StorageLifecycle.userData,
    deletabilityOverride: StorageEntryDeletability.confirm,
    countsAsLibraryEvidence: false,
  ),

  /// 卡片来源回看的待回写草稿（`card_source_drafts/<sourceId>`）。
  cardSourceDrafts(
    id: 'card_source_drafts',
    relativePath: 'card_source_drafts',
    category: StorageCategoryId.exports,
    lifecycle: StorageLifecycle.userData,
    deletabilityOverride: StorageEntryDeletability.confirm,
  ),

  /// 内置浏览器数据（登录态 / Cookie）。
  browser(
    id: 'browser',
    relativePath: 'browser',
    category: StorageCategoryId.web,
    lifecycle: StorageLifecycle.userData,
    deletabilityOverride: StorageEntryDeletability.confirm,
  ),

  /// 网页存档（用户存的）。
  webArchive(
    id: 'web_archive',
    relativePath: 'webArchive',
    category: StorageCategoryId.web,
    lifecycle: StorageLifecycle.userData,
    deletabilityOverride: StorageEntryDeletability.confirm,
  ),

  /// 词典导入工作目录（过程物，不算书库证据）。
  dictionaryImportWorking(
    id: 'dictionary_import_working',
    relativePath: 'dictionaryImportWorkingDirectory',
    category: StorageCategoryId.dictionaries,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
    countsAsLibraryEvidence: false,
  ),

  /// 新手引导推荐包的下载暂存（含 `.part` 续传半截，导入成功后整目录删除）。
  recommendedPack(
    id: 'recommended_pack',
    relativePath: 'recommended_pack',
    category: StorageCategoryId.dictionaries,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.no,
    countsAsLibraryEvidence: false,
  ),

  /// 新手引导进度（过程物，不算书库证据）。
  onboardingTutorial(
    id: 'onboarding_tutorial',
    relativePath: 'onboarding_tutorial',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
    countsAsLibraryEvidence: false,
  ),

  /// 旧版复习自动备份（同步 v2 后留 30 天，`srs_legacy_backup_cleanup.dart`）。
  srsBackups(
    id: 'srs_backups',
    relativePath: 'srs_backups',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 旧版复习自动备份第一版的落点 `<support>/srs_backups`（与 [srsBackups] 同名不同根；
  /// 只由 `srs_legacy_backup_cleanup.dart` 到期回收，不再写入）。
  srsBackupsFirstGen(
    id: 'srs_backups_first_gen',
    root: StorageRootId.support,
    relativePath: 'srs_backups',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 删 Profile 前自动做的复习数据备份（撤销途径，BUG-3818）。
  srsProfileBackups(
    id: 'srs_profile_backups',
    relativePath: 'srs_profile_backups',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 删 Profile 之后给同步对端的离开通知记账 `<support>/srs_departures.json`（单个状态文件，
  /// `fushi_engine` 的 `srs_profile_departure.dart`）：还没在各同步位置上投递的离开记录 + 别的设备的
  /// 通知里用户确认过的。设备本地，不进偏好表（不能随偏好同步到别的设备）。
  srsDepartureLedger(
    id: 'srs_departure_ledger',
    root: StorageRootId.support,
    relativePath: 'srs_departures.json',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 配置改成「组合」时迁移前的原快照备份 `<support>/combo_migration_backups/combo_<ms>.json`
  /// （拍板台 design-combo-node-split 阶段 3，`ProfileRepository.normalizeCombos`；剔除凭据
  /// 偏好）：迁移出错时手动找回原配置的唯一途径。
  comboMigrationBackups(
    id: 'combo_migration_backups',
    root: StorageRootId.support,
    relativePath: 'combo_migration_backups',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 词典自带脚本的 localStorage `<support>/dictionary_script_storage/<词典名的 SHA-256>.json`
  /// （拍板台 c3n-b6Qmjg，`DictScriptStorage`）：用户在词典自带设置页（maldpeconfig /
  /// oaldcfg 一类）选的选项。删词典时由词典删除链清掉对应的那一份，存储页不放开删除。
  dictionaryScriptStorage(
    id: 'dictionary_script_storage',
    root: StorageRootId.support,
    relativePath: 'dictionary_script_storage',
    category: StorageCategoryId.dictionaries,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 视频剪辑导出 `<导出基目录>/video_clips`：交给用户的导出物，直连平台目录，
  /// 刻意不随数据根走（[StorageRootId.userExports]）。
  videoClips(
    id: 'video_clips',
    root: StorageRootId.userExports,
    relativePath: 'video_clips',
    category: StorageCategoryId.exports,
    lifecycle: StorageLifecycle.userData,
  ),

  // ── support / 平台 support / 缓存根下各子系统自己的目录（拍板台
  //    design-arch-b1-storage-areas）。可删性按所有者能保证的最粗粒度登记：拿不准、
  //    或运行中会被占着的一律不可删（`deletabilityOverride: no`）。──────────────

  /// Anki 侧批量操作前的自动快照 `<support>/backups/<用途>`（牌组重排、媒体去重、
  /// 笔记模板改写的撤销途径）。
  ankiBackups(
    id: 'anki_backups',
    root: StorageRootId.support,
    relativePath: 'backups',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// GPU 加速运行时 `<support>/gpu_runtime`：下载的运行库能重新下载，但同一个目录里还放着
  /// 用户的加速偏好文件，转写进行中运行库被进程占着——区域级不放开删除。
  gpuRuntime(
    id: 'gpu_runtime',
    root: StorageRootId.support,
    relativePath: 'gpu_runtime',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 语音识别模型 `<support>/asr_models/<模型包 id>`。目录由上游 `fushi_subtitles` 的
  /// `AsrModelStore` 派生（本仓只登记名字）；转写进行中模型被进程占着，删除走设置里
  /// 模型管理自己的入口，存储页不放开。
  asrModels(
    id: 'asr_models',
    root: StorageRootId.support,
    relativePath: 'asr_models',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 语音识别运行时 `<support>/asr_runtimes/<版本>`（同 [asrModels]：上游派生，只登记名字）。
  asrRuntimes(
    id: 'asr_runtimes',
    root: StorageRootId.support,
    relativePath: 'asr_runtimes',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 漫画超分模型 `<support>/manga_upscale_models/<版本>`（阅读中被超分引擎占着，不放开删除）。
  mangaUpscaleModels(
    id: 'manga_upscale_models',
    root: StorageRootId.support,
    relativePath: 'manga_upscale_models',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 汉字笔顺数据 `<support>/kanji_strokes/<KanjiVG 版本>/kanji/*.svg`（复习卡笔顺格，
  /// 能重新下载；下载进行中归下载器，区域级不放开删除，删除走外观页「笔顺数据」行，
  /// 删完笔顺库立刻回到未就绪）。
  kanjiStrokes(
    id: 'kanji_strokes',
    root: StorageRootId.support,
    relativePath: 'kanji_strokes',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 音乐分析模型 `<support>/music_analysis_models/<版本>`（分析进行中被占着，不放开删除）。
  musicAnalysisModels(
    id: 'music_analysis_models',
    root: StorageRootId.support,
    relativePath: 'music_analysis_models',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 朗读合成音频缓存 `<support>/tts_cache`（`TtsAudioCache`：缺了重新合成）。正在朗读 /
  /// 制卡引用着的句子被缓存自己钉着，裸删路径会删掉正在用的音频——区域级只读，删除只
  /// 经它的所有者（`TtsCacheStorageOwner`：走缓存自己的清空原语，逐条确认；重新合成
  /// 云端声音要花额度，所以不进一键清缓存）。
  ttsCache(
    id: 'tts_cache',
    root: StorageRootId.support,
    relativePath: 'tts_cache',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 有声书 / 漫画有声的选角与台本 `<support>/tts_cast`（用户做的）。
  ttsCast(
    id: 'tts_cast',
    root: StorageRootId.support,
    relativePath: 'tts_cast',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 有声书制作台的渲染工作目录 `<support>/tts_render`（排队 / 做了一半的成品）。
  ttsRender(
    id: 'tts_render',
    root: StorageRootId.support,
    relativePath: 'tts_render',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// Linux 卡面回环服务上次用的端口 `<support>/srs_card_loopback_port`（单个状态文件，
  /// `SrsCardLoopbackServer`，BUG-5964）：下次启动先试同一个端口，卡片模板按源（含端口）存的
  /// `localStorage` 才留得住；丢了只是换个端口。
  srsCardLoopbackPort(
    id: 'srs_card_loopback_port',
    root: StorageRootId.support,
    relativePath: 'srs_card_loopback_port',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 复习历史捐赠待补传的附加文件 `<support>/srs_donation_pending/<donorId>-<updatedAt>.extras.json.gz`
  /// （`srs/donation/srs_donation_flow.dart`）：附加文件上传失败时留下，下次查服务端状态补传，对不上
  /// 服务端那份 `.revlog` 就删（补传的续传状态，归 control）。丢了只是那份捐赠缺附加文件，下次捐赠重新带上。
  srsDonationPending(
    id: 'srs_donation_pending',
    root: StorageRootId.support,
    relativePath: 'srs_donation_pending',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 有声书渲染队列 `<support>/tts_render_jobs.json`（单个状态文件）。
  ttsRenderJobs(
    id: 'tts_render_jobs',
    root: StorageRootId.support,
    relativePath: 'tts_render_jobs.json',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 声音包清单 `<support>/tts_voice_packs.json`（单个文件，用户配的）。
  ttsVoicePacks(
    id: 'tts_voice_packs',
    root: StorageRootId.support,
    relativePath: 'tts_voice_packs.json',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 声音预设的参考音频 `<support>/tts_reference_audio`（用户选的原件副本）。
  ttsReferenceAudio(
    id: 'tts_reference_audio',
    root: StorageRootId.support,
    relativePath: 'tts_reference_audio',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 漫画有声成品 `<support>/manga_audio/<书>`。
  mangaAudio(
    id: 'manga_audio',
    root: StorageRootId.support,
    relativePath: 'manga_audio',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 漫画广播剧轨 `<support>/manga_drama/<书>`。
  mangaDrama(
    id: 'manga_drama',
    root: StorageRootId.support,
    relativePath: 'manga_drama',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 有声书转写导入队列 `<support>/audiobook_transcribe_jobs.json`（单个状态文件）。
  audiobookTranscribeJobs(
    id: 'audiobook_transcribe_jobs',
    root: StorageRootId.support,
    relativePath: 'audiobook_transcribe_jobs.json',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 应用内反馈 `<support>/feedback`：草稿、待发附件、工单与回复状态。
  feedback(
    id: 'feedback',
    root: StorageRootId.support,
    relativePath: 'feedback',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// Galgame 查词校准草稿 `<support>/gal_lookup_calibration`。
  galLookupCalibration(
    id: 'gal_lookup_calibration',
    root: StorageRootId.support,
    relativePath: 'gal_lookup_calibration',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// Galgame Hook 的本机档案 `<support>/galgame`（各游戏的 hook code 记录）。
  galgame(
    id: 'galgame',
    root: StorageRootId.support,
    relativePath: 'galgame',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// Mihon 漫画源运行时数据 `<support>/mihon`（装的扩展、偏好、Cookie）。
  mihon(
    id: 'mihon',
    root: StorageRootId.support,
    relativePath: 'mihon',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// Mihon 动画源运行时数据 `<support>/mihon_anime`。
  mihonAnime(
    id: 'mihon_anime',
    root: StorageRootId.support,
    relativePath: 'mihon_anime',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// LNReader 小说源数据 `<support>/lnreader`（装的插件、Cookie）。
  lnreader(
    id: 'lnreader',
    root: StorageRootId.support,
    relativePath: 'lnreader',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// Aidoku 源的本机书库根 `<support>/aidoku`。
  aidoku(
    id: 'aidoku',
    root: StorageRootId.support,
    relativePath: 'aidoku',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 网页漫画的本机书库根 `<support>/web_comic`。
  webComic(
    id: 'web_comic',
    root: StorageRootId.support,
    relativePath: 'web_comic',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// Kavita 漫画的本机书库根 `<support>/kavita_manga`。
  kavitaManga(
    id: 'kavita_manga',
    root: StorageRootId.support,
    relativePath: 'kavita_manga',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 互联漫画的本机书库根 `<support>/interconnect_manga`。
  interconnectManga(
    id: 'interconnect_manga',
    root: StorageRootId.support,
    relativePath: 'interconnect_manga',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 在线音源插件 `<support>/music_plugins`（用户装的）。
  musicPlugins(
    id: 'music_plugins',
    root: StorageRootId.support,
    relativePath: MusicPluginLock.directory,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 进度追踪插件 `<support>/tracking_plugins`（用户装的）。
  trackingPlugins(
    id: 'tracking_plugins',
    root: StorageRootId.support,
    relativePath: 'tracking_plugins',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 歌词可视化的 AI 主题 `<support>/music_visualizer_ai_themes`（生成一次要花额度）。
  musicVisualizerAiThemes(
    id: 'music_visualizer_ai_themes',
    root: StorageRootId.support,
    relativePath: 'music_visualizer_ai_themes',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 字幕站目录的本机副本 `<support>/subtitle_catalogs`（能重新拉，但拉取方有自己的
  /// 刷新节奏，不放开删除）。
  subtitleCatalogs(
    id: 'subtitle_catalogs',
    root: StorageRootId.support,
    relativePath: 'subtitle_catalogs',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 批量补字幕的撤销数据 `<support>/subtitle_fill`。
  subtitleFill(
    id: 'subtitle_fill',
    root: StorageRootId.support,
    relativePath: 'subtitle_fill',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 远程查词取回的发音文件 `<support>/remote_lookup_audio_cache`。制卡时卡片字段可能直接
  /// 指着这里的文件，不放开删除。
  remoteLookupAudioCache(
    id: 'remote_lookup_audio_cache',
    root: StorageRootId.support,
    relativePath: 'remote_lookup_audio_cache',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 同步的本机清单缓存 `<support>/sync_cache`（清单 / 聚合；丢了会触发整轮重新对账，
  /// 不放开删除）。
  syncCache(
    id: 'sync_cache',
    root: StorageRootId.support,
    relativePath: 'sync_cache',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 书库语料索引 `<support>/corpus`（重建很慢，不放开删除）。
  corpus(
    id: 'corpus',
    root: StorageRootId.support,
    relativePath: 'corpus',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 视频稍后制卡队列的截图 / 音频 `<support>/video_mine_queue`。
  videoMineQueue(
    id: 'video_mine_queue',
    root: StorageRootId.support,
    relativePath: 'video_mine_queue',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 制卡「拍照」的暂存 `<平台 support>/camera`（制卡对话框开着时引用着，不放开删除；
  /// 下面的选择音频 / 选择图片同理）。
  creatorCamera(
    id: 'creator_camera',
    root: StorageRootId.platformSupport,
    relativePath: 'camera',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 旧版制卡「裁剪图片」的暂存 `<平台 support>/copyCrop`：不再写入，残留可以清。
  creatorCopyCrop(
    id: 'creator_copy_crop',
    root: StorageRootId.platformSupport,
    relativePath: 'copyCrop',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.confirm,
  ),

  /// 旧版裁剪对话框的暂存 `<平台 support>/crop`：不再写入（每次裁剪各写一份进程会话里的
  /// 临时件），残留可以清。
  creatorCrop(
    id: 'creator_crop',
    root: StorageRootId.platformSupport,
    relativePath: 'crop',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.confirm,
  ),

  /// 制卡「选择音频」的暂存 `<平台 support>/audioRecorder`。
  creatorPickAudio(
    id: 'creator_pick_audio',
    root: StorageRootId.platformSupport,
    relativePath: 'audioRecorder',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 制卡「选择图片」的暂存 `<平台 support>/imagePicker`。
  creatorPickImage(
    id: 'creator_pick_image',
    root: StorageRootId.platformSupport,
    relativePath: 'imagePicker',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 制卡录音的工作目录 `<平台 support>/audio_recorder/<字段 key>`。旧版每个音频字段在
  /// 平台目录顶层各占一个目录（`audio` / `audio_sentence`），远程发音也散在顶层
  /// （`word_audio_remote.*`）。
  creatorAudioRecorder(
    id: 'creator_audio_recorder',
    root: StorageRootId.platformSupport,
    relativePath: 'audio_recorder',
    legacyNames: <String>['audio', 'audio_sentence'],
    looseNamePatterns: <String>['word_audio_remote.*'],
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 歌词可视化素材 `<平台 support>/visualizer_assets`。
  visualizerAssets(
    id: 'visualizer_assets',
    root: StorageRootId.platformSupport,
    relativePath: 'visualizer_assets',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 歌词页的自选背景图 `<平台 support>/music_lyrics_backdrop`（用户挑的图片的副本）。
  musicLyricsBackdrop(
    id: 'music_lyrics_backdrop',
    root: StorageRootId.platformSupport,
    relativePath: 'music_lyrics_backdrop',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 桌面小组件用的封面副本 `<平台 support>/widget_covers`（小组件进程读着，不放开删除）。
  widgetCovers(
    id: 'widget_covers',
    root: StorageRootId.platformSupport,
    relativePath: 'widget_covers',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 已制卡词条的本机索引 `<平台 support>/anki_mined_expression_cache`。
  minedExpressionCache(
    id: 'anki_mined_expression_cache',
    root: StorageRootId.platformSupport,
    relativePath: 'anki_mined_expression_cache',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// Galgame Hook 运行时的展开目录 `<平台 support>/voice_hook_runtime`（注入进游戏的 DLL
  /// 被游戏进程占着，不放开删除）。
  galgameHookRuntimeStage(
    id: 'voice_hook_runtime',
    root: StorageRootId.platformSupport,
    relativePath: 'voice_hook_runtime',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 诊断日志 `<平台 support>/logs`（桌面 / iOS 的诊断目录，Android 的持久取证落点）：
  /// 当前日志文件一直开着，丢数据后的取证也在这里，不放开删除。
  diagnosticsLogs(
    id: 'logs',
    root: StorageRootId.platformSupport,
    relativePath: 'logs',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 内置浏览器广告拦截的规则列表与编译产物 `<documents>/web_adblock`（下载来的列表，
  /// 缺了重新拉；拉取方有自己的刷新节奏，不放开删除）。过程数据，不算书库证据。
  webAdblock(
    id: 'web_adblock',
    relativePath: 'web_adblock',
    category: StorageCategoryId.web,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
    countsAsLibraryEvidence: false,
  ),

  /// 用户选的页面背景图 `<support>/page_backdrop`（主题配置指着）。
  pageBackdrop(
    id: 'page_backdrop',
    root: StorageRootId.support,
    relativePath: 'page_backdrop',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 主库 `<support>/fushi.db`（它的 `-wal` / `-shm` 与快照残留由数据库自己和
  /// `DatabaseSnapshotsOwner` 管）。
  mainDatabase(
    id: 'main_database',
    root: StorageRootId.support,
    relativePath: fushiDatabaseFileName,
    legacyNames: <String>[legacyHibikiDatabaseFileName],
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 更新前 / 定时还原点 `<support>/restore_points`（fushi_core `RestorePointStore`，目录名
  /// [kRestorePointsDirName]）：还原点在主库与复习库旁边，回滚靠同盘改名换回，只能与主库
  /// 同目录。删除 / 回滚归还原点自己的流程（保留策略自动清旧点），存储页只读
  /// （`RestorePointsStorageOwner` 给它起名字）。
  restorePoints(
    id: 'restore_points',
    root: StorageRootId.support,
    relativePath: kRestorePointsDirName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  // ── 备份导入（覆盖 / 合并）放在主库旁边的固定名伴生文件。名字都以主库名开头，
  //    换库是同盘改名，所以它们只能与主库同目录。带时间戳 / 序号的快照
  //    （`.corrupt-bak-<戳>`、`.check-bak-<戳>.db`、复习库的 `.pre-restore-<戳>`）没有
  //    固定名字，由 fushi_core 的快照形态白名单与 `DatabaseSnapshotsOwner` 认领。──

  /// 覆盖导入的待恢复标记 `<support>/fushi.db.sync-preserve.json`
  /// （`BackupRestoreService`：先于破坏性覆盖写下，启动恢复读它）。
  restorePendingMarker(
    id: 'restore_pending_marker',
    root: StorageRootId.support,
    relativePath: databaseRestorePendingMarkerFileName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 覆盖导入动手前的整库快照 `<support>/fushi.db.pre-restore.bak`（半途失败时的回退
  /// 副本；可删与否由 `DatabaseSnapshotsOwner` 按恢复流程是否还持有它来定）。
  preRestoreSnapshot(
    id: 'pre_restore_snapshot',
    root: StorageRootId.support,
    relativePath: databasePreRestoreSnapshotFileName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 覆盖导入成功后保留的覆盖前快照 `<support>/fushi.db.pre-overwrite.bak`（BUG-4701）。
  preOverwriteSnapshot(
    id: 'pre_overwrite_snapshot',
    root: StorageRootId.support,
    relativePath: databasePreOverwriteSnapshotFileName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 「覆盖导入完成」提示的待显示标记 `<support>/fushi.db.overwrite-snapshot-notice`
  /// （覆盖导入保住快照时落、下次进首页的提示消费）。不是快照形态，存储页的快照白名单
  /// 不认它；名字里不含 `pre-overwrite`，不会被当成快照本体。
  overwriteSnapshotNotice(
    id: 'overwrite_snapshot_notice',
    root: StorageRootId.support,
    relativePath: '$fushiDatabaseFileName.overwrite-snapshot-notice',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 覆盖前快照的保留期起点 `<support>/fushi.db.overwrite-snapshot-created`：内容是
  /// 覆盖导入完成时刻的 ISO-8601 UTC 字符串，是「快照留到哪天」的唯一真相（过期清理
  /// 与快照预览都读它）。
  ///
  /// 不用快照文件的修改时刻：改名保留的是旧主库最后一次写入的时刻，此前靠改名后
  /// `setLastModified` 钉成「现在」，而钉失败时快照就带着旧主库的时刻，很久没写过库
  /// 的用户下次启动快照就被当成过期删掉（误操作的覆盖导入本可找回的书库随之丢失）。
  /// 与提示标记一样不是快照形态、名字不含 `pre-overwrite`。
  overwriteSnapshotCreated(
    id: 'overwrite_snapshot_created',
    root: StorageRootId.support,
    relativePath: '$fushiDatabaseFileName.overwrite-snapshot-created',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 合并导入的待清理标记 `<support>/fushi.db.merge-preserve.json`（TODO-888）。合并在
  /// 一个 Drift 事务里跑，崩了库也是一致的（要么提交要么回滚）；这个标记只驱动启动时
  /// 清掉 `merge-src` 与 `pre-merge.bak`。
  mergePendingMarker(
    id: 'merge_pending_marker',
    root: StorageRootId.support,
    relativePath: databaseMergePendingMarkerFileName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 合并导入动手前的整库快照 `<support>/fushi.db.pre-merge.bak`。
  preMergeSnapshot(
    id: 'pre_merge_snapshot',
    root: StorageRootId.support,
    relativePath: databasePreMergeSnapshotFileName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 合并导入时从备份包解出的主库副本 `<support>/fushi.db.merge-src`（合并进行中开着，
  /// 完成 / 启动清理时删；不放开删除）。
  mergeSourceDatabase(
    id: 'merge_source_database',
    root: StorageRootId.support,
    relativePath: '$fushiDatabaseFileName.merge-src',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 合并导入时从备份包解出的复习库副本 `<support>/fushi.db.merge-src-srs`（同上）。
  mergeSourceSrsDatabase(
    id: 'merge_source_srs_database',
    root: StorageRootId.support,
    relativePath: '$fushiDatabaseFileName.merge-src-srs',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 合并预览时从备份包解出的主库副本 `<support>/fushi.db.merge-preview-src`（同上）。
  mergePreviewSourceDatabase(
    id: 'merge_preview_source_database',
    root: StorageRootId.support,
    relativePath: '$fushiDatabaseFileName.merge-preview-src',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 覆盖导入暂存的包内库 `<support>/fushi.db.restore-src`：备份里的主库先解到这里、迁到
  /// 当前 schema（格式 1 的包按源设备根做 v183），迁好了才改名换进主库；换进去之前崩掉
  /// 留下的由启动恢复清掉（第 3 批 D2-backup）。
  restoreSourceDatabase(
    id: 'restore_source_database',
    root: StorageRootId.support,
    relativePath: '$fushiDatabaseFileName.restore-src',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 覆盖导入时本机旧库的回灌副本 `<support>/fushi.db.restore-local`：与
  /// `pre-restore.bak` 同一份内容，但 `fushi-src://<来源 id>` 已换成换进来的库的来源 id；
  /// 设备本地表、设置层、档案、内容注册表偏好、保留的设备本地偏好、词典表的回灌与启动恢复
  /// 都只读它（`pre-restore.bak` 本体原样留作覆盖前快照）。待恢复标记在时归启动恢复，标记
  /// 不在时是残留、由启动恢复清掉（第 3 批 D2-backup）。
  restoreLocalLayer(
    id: 'restore_local_layer',
    root: StorageRootId.support,
    relativePath: '$fushiDatabaseFileName.restore-local',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 从定时还原点（zip）补回 / 替换时解出的主库副本 `<support>/fushi.db.restore-point-src`
  /// （`restore_point_actions.dart`：用完即删；崩在中途才留得下来，下次补回前先覆盖）。
  restorePointSourceDatabase(
    id: 'restore_point_source_database',
    root: StorageRootId.support,
    relativePath: '$fushiDatabaseFileName.restore-point-src',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 从用户文件夹 / 云端取回还原点副本时的暂存目录 `<support>/.restore_point_download`
  /// （`backup_folder_mirror.dart`：复制完整、写好元数据后整个改名进还原点存储，用完即删）。
  restorePointDownloadStaging(
    id: 'restore_point_download_staging',
    root: StorageRootId.support,
    relativePath: '.restore_point_download',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 覆盖导入动手前验备份库 schema 版本用的探针副本 `<support>/fushi.db.restore-probe`
  /// （只解出库文件头那一段，验完就删；崩在中途才留得下来）。
  restoreSchemaProbe(
    id: 'restore_schema_probe',
    root: StorageRootId.support,
    relativePath: '$fushiDatabaseFileName.restore-probe',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 合并导入动手前的同一种探针 `<support>/fushi.db.merge-src.probe`（同上）。
  mergeSourceSchemaProbe(
    id: 'merge_source_schema_probe',
    root: StorageRootId.support,
    relativePath: '$fushiDatabaseFileName.merge-src.probe',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 协议 3 时代覆盖还原的复习库暂存文件 `<support>/srs.db.restore-new`：这一版不再写
  /// 它，只在启动恢复认到旧版留下的待恢复标记时处理（改名成
  /// [legacySrsRestoreUnapplied] 留着，不删）。
  legacySrsRestoreStaged(
    id: 'legacy_srs_restore_staged',
    root: StorageRootId.support,
    relativePath: '$kSrsDatabaseFileName.restore-new',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 上面那份没能应用、改名留底的副本 `<support>/srs.db.restore-new-unapplied`。
  legacySrsRestoreUnapplied(
    id: 'legacy_srs_restore_unapplied',
    root: StorageRootId.support,
    relativePath: '$kSrsDatabaseFileName.restore-new-unapplied',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 覆盖还原新代复习库时的暂存目录 `<support>/srs-restore-staged`（换库是同盘改名，
  /// 还原进行中占着，不放开删除）。
  srsRestoreStaging(
    id: 'srs_restore_staging',
    root: StorageRootId.support,
    relativePath: 'srs-restore-staged',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 卡片来源搬迁的进度 `<support>/card_source_relocation_v1.json`（单个状态文件；
  /// 版本号随迁移算法走）。
  cardSourceRelocationState(
    id: 'card_source_relocation_state',
    root: StorageRootId.support,
    relativePath: 'card_source_relocation_v1.json',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 本地音频库存量迁移的跨进程锁文件 `<support>/local_audio_migration.lock`
  /// （`LocalAudioManager`：主进程与弹窗进程抢同一把锁）。
  localAudioMigrationLock(
    id: 'local_audio_migration_lock',
    root: StorageRootId.support,
    relativePath: 'local_audio_migration.lock',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 自定义数据根的身份标记 `<数据根>/support/data_root_identity`：一个随机 ID，与平台偏好里
  /// 登记的对上才算本机用过（`data_root_provenance.dart`）。不随数据根搬、不进备份。
  dataRootMarker(
    id: 'data_root_identity',
    root: StorageRootId.support,
    relativePath: 'data_root_identity',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 主库旁的开库 / 换库锁 `<support>/fushi.db.open.lock`（fushi_core `database_swap.dart`：
  /// 每条活连接持共享锁、换库流程持排他锁，主进程与 `:popup` / `:second_screen` 共用）。
  databaseOpenLock(
    id: 'database_open_lock',
    root: StorageRootId.support,
    relativePath: kDatabaseOpenLockFileName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 语音识别模型目录 `<support>/asr_models.json`（单个状态文件）。
  asrModelCatalog(
    id: 'asr_model_catalog',
    root: StorageRootId.support,
    relativePath: 'asr_models.json',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// YouTube 流地址缓存 `<support>/youtube_stream_cache.json`（单个文件，可丢弃重建；
  /// 播放中读着，不放开删除）。
  youtubeStreamCache(
    id: 'youtube_stream_cache',
    root: StorageRootId.support,
    relativePath: 'youtube_stream_cache.json',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 书库哨兵记录 `<support>/library_sentinel.json`（丢数据取证用的单个状态文件）。
  librarySentinelRecord(
    id: 'library_sentinel_record',
    root: StorageRootId.support,
    relativePath: kLibrarySentinelRecordFileName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 书库哨兵记录写到一半的那份 `<support>/library_sentinel.json.tmp`（写完改名成
  /// [librarySentinelRecord]；崩在半途才留得下来）。
  librarySentinelRecordPending(
    id: 'library_sentinel_record_pending',
    root: StorageRootId.support,
    relativePath: '$kLibrarySentinelRecordFileName$kAtomicWritePendingSuffix',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 书库消失哨兵 `<documents>/.fushi_library_sentinel`（BUG-5492：书库根里的隐藏文件，
  /// 内容是随机 token，与 [librarySentinelRecord] 里记的对不上 / 文件没了就是书库根被
  /// 换过或清过）。它是 app 自己放的标记，不是书（不算书库证据）；它描述的是**这个根**，
  /// 共享 Documents 根的白名单迁移不带它走——带到新根就成了新根「从来有书」的假证据。
  librarySentinel(
    id: 'library_sentinel',
    relativePath: kLibrarySentinelFileName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
    countsAsLibraryEvidence: false,
    staysBehindOnDataRootMove: true,
  ),

  /// 书库消失哨兵写到一半的那份 `<documents>/.fushi_library_sentinel.tmp`（同上）。
  librarySentinelPending(
    id: 'library_sentinel_pending',
    relativePath: '$kLibrarySentinelFileName$kAtomicWritePendingSuffix',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
    countsAsLibraryEvidence: false,
    staysBehindOnDataRootMove: true,
  ),

  /// 书库内容丢失的取证现场 `<support>/library_content_audit.json`（单个状态文件）。
  libraryContentAudit(
    id: 'library_content_audit',
    root: StorageRootId.support,
    relativePath: kLibraryContentAuditFileName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 取证现场写到一半的那份 `<support>/library_content_audit.json.tmp`（写完改名成
  /// [libraryContentAudit]；崩在半途才留得下来）。
  libraryContentAuditPending(
    id: 'library_content_audit_pending',
    root: StorageRootId.support,
    relativePath: '$kLibraryContentAuditFileName$kAtomicWritePendingSuffix',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// Android 书库位置锚点 `<support>/android_library_location.json`（单个状态文件）。
  androidLibraryAnchor(
    id: 'android_library_anchor',
    root: StorageRootId.support,
    relativePath: 'android_library_location.json',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 浏览器扩展的展开副本 `<平台 support>/fushi-browser-extension`（Android 落公共
  /// Download 下的 `Fushi/`，同名）。用户的浏览器按绝对路径指着它，不放开删除；改名前的
  /// 旧目录仍会被覆盖写入（老用户浏览器里装的是那一份）。
  browserExtension(
    id: 'browser_extension',
    root: StorageRootId.platformSupport,
    relativePath: 'fushi-browser-extension',
    legacyNames: <String>['hibiki-browser-extension'],
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 上面那份副本打成的 `.crx`（与目录并排；Android 同样落公共 Download 下的 `Fushi/`）。
  /// 「准备扩展文件」随时能重新生成。
  browserExtensionCrx(
    id: 'browser_extension_crx',
    root: StorageRootId.platformSupport,
    relativePath: 'fushi-browser-extension.crx',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 给 `.crx` 签名的本机私钥 `<平台 support>/browser_extension_crx.key`（单个文件，始终在
  /// app 私有目录）。扩展 ID 由它算出，丢了浏览器会把下一版当成另一个扩展。
  browserExtensionCrxKey(
    id: 'browser_extension_crx_key',
    root: StorageRootId.platformSupport,
    relativePath: 'browser_extension_crx.key',
    // 迁移误搬后与现用钥匙不同的那把，改名留在旁边（`platform_fixed_restore.dart`）。
    looseNamePatterns: <String>['browser_extension_crx.key.*'],
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 更新包下载暂存 `<平台 support>/updates`（Windows；安装器运行时读着，更新器自己
  /// 回收，不放开删除）。其它平台落缓存根，见 [updateDownloadsCache]。
  updateDownloads(
    id: 'update_downloads',
    root: StorageRootId.platformSupport,
    relativePath: 'updates',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 下载下来的复习入门卡包 `<平台 support>/srs_starter_packs`（能重新下载；导入进行中
  /// 读着，不放开删除）。
  srsStarterPacks(
    id: 'srs_starter_packs',
    root: StorageRootId.platformSupport,
    relativePath: 'srs_starter_packs',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 桌面的偏好文件 `<平台 support>/shared_preferences.json`（Windows / Linux 的持久化
  /// 偏好存储；测试根隔离运行时也是这个名字）。
  sharedPreferences(
    id: 'shared_preferences',
    root: StorageRootId.platformSupport,
    relativePath: 'shared_preferences.json',
    // 备份 / 隔离的坏文件 / 写到一半的临时文件，和插件可能派生的旁文件。
    looseNamePatterns: <String>['shared_preferences*'],
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 数据根搬移的持久化账本 `<平台 support>/data_root_move.json`（BUG-6371）：与
  /// `shared_preferences.json` 同目录、不随数据根搬走。每搬一项前先记录意图并刷盘，
  /// 改写 fast-resume 前记录原字节，提交前写 `committing`、提交后写 `committed`；
  /// 启动时在 `AppPaths.resolve()` 与开库之前按它恢复。
  dataRootMoveJournal(
    id: 'data_root_move_journal',
    root: StorageRootId.platformSupport,
    relativePath: 'data_root_move.json',
    looseNamePatterns: <String>['data_root_move.json*'],
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 从 AnkiMobile 备份导入的已制卡词条快照
  /// `<平台 support>/ankimobile_imported_expressions.json`（单个文件，用户导入的）。
  ankiMobileImportedExpressions(
    id: 'ankimobile_imported_expressions',
    root: StorageRootId.platformSupport,
    relativePath: 'ankimobile_imported_expressions.json',
    looseNamePatterns: <String>['ankimobile_imported_expressions.json.*'],
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 窗口图标目录 `<平台 support>/window_icons`：用户自选的图标 `custom.png` 与预设图标的
  /// 导出副本 `preset_<预设>.png`（Windows 原生 `setWindowIcon` 从文件路径解码，
  /// `app_icon_preferences.dart`）。v182 散在平台 support 顶层（`window_icon_*.png`），由
  /// v183 宿主步骤 `d2/layout_app` 收进来。
  windowIcons(
    id: 'window_icons',
    root: StorageRootId.platformSupport,
    relativePath: 'window_icons',
    looseNamePatterns: <String>['window_icon_*.png'],
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// Windows 快捷方式图标 `<平台 support>/shortcut_icons/shortcut_icon_<内容哈希>.ico`
  /// （`shortcut_icon_sync.dart`）。桌面 / 开始菜单的 .lnk 按绝对路径指着它，不放开删除。
  /// 旧版直接放在平台目录顶层；已经指着旧落点的继续用，换图标时才改到目录里。
  shortcutIcons(
    id: 'shortcut_icons',
    root: StorageRootId.platformSupport,
    relativePath: 'shortcut_icons',
    looseNamePatterns: <String>['shortcut_icon_*.ico'],
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 系统加密存储在 Windows 上的落盘文件 `<平台 support>/flutter_secure_storage.dat`
  /// （`flutter_secure_storage_windows` 自己取平台目录，旧版一个键一个 `.secure`）：记住的
  /// 压缩包密码、隐私锁输错口令的冷却记录。丢了找不回。误搬后换下来的
  /// 解不开的那份改名留在旁边（`platform_fixed_restore.dart`）。
  secureStorage(
    id: 'secure_storage',
    root: StorageRootId.platformSupport,
    relativePath: 'flutter_secure_storage.dat',
    looseNamePatterns: <String>['*.secure', 'flutter_secure_storage.dat.*'],
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 网络图片缓存的索引（`flutter_cache_manager` 自己取平台目录；图片本身在缓存根）：
  /// Windows / Linux 是 `libCachedImageData.json`，macOS / iOS 是同名 `.db`。
  cachedImageIndex(
    id: 'cached_image_index',
    root: StorageRootId.platformSupport,
    relativePath: 'libCachedImageData.json',
    looseNamePatterns: <String>['libCachedImageData.db*'],
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 跨盘把误搬走的平台固定项复制回来时的半成品 `<平台 support>/platform_fixed_restore`
  /// （`platform_fixed_restore.dart`）：复制完才改名就位，中断留下的下次开头清掉。
  platformFixedRestore(
    id: 'platform_fixed_restore',
    root: StorageRootId.platformSupport,
    relativePath: 'platform_fixed_restore',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 内置浏览器下载的私有落点 `<导出基目录>/Download`（Android 公共 Download 写不进去时
  /// 才用）。交给用户的文件，直连平台目录。
  browserDownloads(
    id: 'browser_downloads',
    root: StorageRootId.userExports,
    relativePath: 'Download',
    category: StorageCategoryId.exports,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 漫画超分结果缓存 `<缓存根>/manga_upscale`。
  mangaUpscaleCache(
    id: 'manga_upscale_cache',
    root: StorageRootId.appCache,
    relativePath: 'manga_upscale',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 音乐分析结果缓存 `<缓存根>/music_analysis`。
  musicAnalysisCache(
    id: 'music_analysis_cache',
    root: StorageRootId.appCache,
    relativePath: 'music_analysis',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 更新包下载暂存 `<缓存根>/updates`（Windows 以外的平台；Windows 见 [updateDownloads]）。
  updateDownloadsCache(
    id: 'update_downloads_cache',
    root: StorageRootId.appCache,
    relativePath: 'updates',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 音乐的本机缓存 `<缓存根>/music`（碟面图索引等，缺了重取）。
  musicCache(
    id: 'music_cache',
    root: StorageRootId.appCache,
    relativePath: 'music',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 远端视频列表的落盘缓存 `<缓存根>/remote_video_lists`（离线时照样能列出远端库）。
  remoteVideoLists(
    id: 'remote_video_lists',
    root: StorageRootId.appCache,
    relativePath: 'remote_video_lists',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 云同步混淆的中间文件 `<缓存根>/fushi_sync_obf`。
  syncObfuscationTemp(
    id: 'sync_obfuscation_temp',
    root: StorageRootId.appCache,
    relativePath: 'fushi_sync_obf',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  // ── 临时根下固定名字的目录（名字是运行时拼出来的一次性文件放
  //    专属临时根 `StorageRootId.scratch`）。──────────────────────────────────────────

  /// 制卡的朗读合成产物与取回的远程发音 `<临时根>/fushi_mining_tts`。
  miningTtsTemp(
    id: 'mining_tts_temp',
    root: StorageRootId.temp,
    relativePath: 'fushi_mining_tts',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 查词发音的朗读合成产物 `<临时根>/fushi_lookup_tts`。
  lookupTtsTemp(
    id: 'lookup_tts_temp',
    root: StorageRootId.temp,
    relativePath: 'fushi_lookup_tts',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 复习卡片字段的朗读合成产物 `<临时根>/fushi_srs_tts`。
  srsTtsTemp(
    id: 'srs_tts_temp',
    root: StorageRootId.temp,
    relativePath: 'fushi_srs_tts',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 字幕对轴抽出来的音频 `<临时根>/fushi_timing_audio`。
  timingAudioTemp(
    id: 'timing_audio_temp',
    root: StorageRootId.temp,
    relativePath: 'fushi_timing_audio',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 桌面小组件「正在播放」的封面 `<临时根>/widget_now_playing`。
  widgetNowPlayingTemp(
    id: 'widget_now_playing_temp',
    root: StorageRootId.temp,
    relativePath: 'widget_now_playing',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 交给锁屏 / 小组件 / 实时活动 / 伴屏的内嵌封面图片（有上限）`<临时根>/music_embedded_cover`。
  musicEmbeddedCoverTemp(
    id: 'music_embedded_cover_temp',
    root: StorageRootId.temp,
    relativePath: 'music_embedded_cover',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 已配对设备的音乐目录缓存（设备离线时照样列得出来）`<临时根>/music_device_catalog`。
  musicDeviceCatalogTemp(
    id: 'music_device_catalog_temp',
    root: StorageRootId.temp,
    relativePath: 'music_device_catalog',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 系统分享面板要交出去的文件副本 `<临时根>/fushi_share`。
  shareTemp(
    id: 'share_temp',
    root: StorageRootId.temp,
    relativePath: 'fushi_share',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 复习写入中继的暂存 `<临时根>/srs_write_relay`。
  srsWriteRelayTemp(
    id: 'srs_write_relay_temp',
    root: StorageRootId.temp,
    relativePath: 'srs_write_relay',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 远程复习取回的卡片媒体 `<临时根>/srs_remote_media`。
  srsRemoteMediaTemp(
    id: 'srs_remote_media_temp',
    root: StorageRootId.temp,
    relativePath: 'srs_remote_media',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// Android WebView 拦截响应体的落盘交接 `<临时根>/fushi_webview_body`（BUG-5671）：
  /// 大响应体写成一次性文件，原生侧打开后即删，字节不过平台通道。目录名与 vendored
  /// `flutter_inappwebview_android` 的 `FushiResponseBody.SPILL_DIR_NAME` 一致。
  webViewResponseBodyTemp(
    id: 'webview_response_body_temp',
    root: StorageRootId.temp,
    relativePath: 'fushi_webview_body',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 「选目录导入」的暂存根 `<临时根>/import_staging`。
  importStagingTemp(
    id: 'import_staging_temp',
    root: StorageRootId.temp,
    relativePath: 'import_staging',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 在线漫画边看边下的页图缓存 `<临时根>/manga_stream_cache`。
  mangaStreamCacheTemp(
    id: 'manga_stream_cache_temp',
    root: StorageRootId.temp,
    relativePath: 'manga_stream_cache',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 互联下载的有声书包暂存 `<临时根>/hibiki_remote_audiobooks`（按任务身份分目录，
  /// 导入完就删；目录名是冻结的存量名）。
  remoteAudiobookDownloadsTemp(
    id: 'remote_audiobook_downloads_temp',
    root: StorageRootId.temp,
    relativePath: 'hibiki_remote_audiobooks',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 互联下载的书包暂存 `<临时根>/hibiki_remote_books`（同上）。
  remoteBookDownloadsTemp(
    id: 'remote_book_downloads_temp',
    root: StorageRootId.temp,
    relativePath: 'hibiki_remote_books',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 复制到剪贴板的图片 `<临时根>/clipboard_image`。
  clipboardImageTemp(
    id: 'clipboard_image_temp',
    root: StorageRootId.temp,
    relativePath: 'clipboard_image',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 互联 / 远端书架封面的本机缓存 `<临时根>/remote_cover_cache`。
  remoteCoverCacheTemp(
    id: 'remote_cover_cache_temp',
    root: StorageRootId.temp,
    relativePath: 'remote_cover_cache',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  // ── 专属临时根（`StorageRootId.scratch`，fushi_core `scratchRootDirectory()`）下固定
  //    名字的目录：同步取（`appScratchDirectory`），任何 isolate 一致。名字运行时才定的
  //    一次性工作目录用 `createScratchTemp`，不登记。──────────────────────────────

  /// 有声书字幕导出交给系统分享面板的暂存（每次导出前清空） `<专属临时根>/fushi_srt_share`。
  audiobookSubtitleShareStaging(
    id: 'audiobook_subtitle_share_staging',
    root: StorageRootId.scratch,
    relativePath: 'fushi_srt_share',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 朗读有声书导出交给系统分享面板的暂存（每次导出前清空） `<专属临时根>/fushi_m4b_share`。
  ttsAudiobookShareStaging(
    id: 'tts_audiobook_share_staging',
    root: StorageRootId.scratch,
    relativePath: 'fushi_m4b_share',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 主题曲识别抽出来的音频片段 `<专属临时根>/fushi_theme_song`。
  themeSongTemp(
    id: 'theme_song_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_theme_song',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 漫画有声包导出交给系统分享面板的暂存（每次导出一个子目录） `<专属临时根>/fushi_manga_audio_share`。
  mangaAudioShareTemp(
    id: 'manga_audio_share_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_manga_audio_share',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// mokuro.moe 卷下载的断点续传暂存（`<系列>/<卷>/`） `<专属临时根>/fushi_mokuro_moe`。
  mokuroMoeTemp(
    id: 'mokuro_moe_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_mokuro_moe',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 音乐分析解码出来的 PCM 中间文件（结果缓存另在 [musicAnalysisCache]） `<专属临时根>/fushi_music_analysis`。
  musicAnalysisTemp(
    id: 'music_analysis_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_music_analysis',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 音乐声纹识别解码出来的 PCM 中间文件 `<专属临时根>/fushi_music_acoustid`。
  musicAcoustidTemp(
    id: 'music_acoustid_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_music_acoustid',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 制卡用的打码图片副本（按内容寻址） `<专属临时根>/fushi_nsfw_card_images`。
  nsfwCardImagesTemp(
    id: 'nsfw_card_images_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_nsfw_card_images',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 远端视频字幕生成任务的工作目录 `<专属临时根>/fushi_remote_subtitle_jobs`。
  remoteSubtitleJobsTemp(
    id: 'remote_subtitle_jobs_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_remote_subtitle_jobs',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 图形字幕区域识别结果的缓存（按内容键命名） `<专属临时根>/fushi_graphic_sub_regions`。
  graphicSubRegionsTemp(
    id: 'graphic_sub_regions_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_graphic_sub_regions',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 交给 mpv 脚本读的当前字幕镜像文件 `<专属临时根>/fushi_lua_subtitle_mirror`。
  luaSubtitleMirrorTemp(
    id: 'lua_subtitle_mirror_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_lua_subtitle_mirror',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// Galgame 语音轨 / 台词试听片段 `<专属临时根>/fushi_gal_track_preview`。
  galTrackPreviewTemp(
    id: 'gal_track_preview_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_gal_track_preview',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 本机截屏识字的工作目录（互联 host 的那份见 `EngineStorageArea.screenOcr`） `<专属临时根>/fushi_screen_ocr`。
  localScreenOcrTemp(
    id: 'local_screen_ocr_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_screen_ocr',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 控制通道没指定输出路径时的落点（`fushi game screenshot` 等） `<专属临时根>/fushi_cli`。
  cliOutputTemp(
    id: 'cli_output_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_cli',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 第二块屏伴屏两端之间放不进一条消息的大消息 `<专属临时根>/second_screen_companion`
  /// （主引擎与伴屏面板是两个进程，落点要两边一致，所以不在进程会话目录里）。
  secondScreenCompanionSpill(
    id: 'second_screen_companion_spill',
    root: StorageRootId.scratch,
    relativePath: 'second_screen_companion',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 游戏串流副屏两端之间的大消息（同上） `<专属临时根>/game_stream_companion`。
  gameStreamCompanionSpill(
    id: 'game_stream_companion_spill',
    root: StorageRootId.scratch,
    relativePath: 'game_stream_companion',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 卡拉 OK 画布 / ASS 的落盘缓存（按内容哈希命名） `<专属临时根>/fushi_karaoke`。
  karaokeTemp(
    id: 'karaoke_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_karaoke',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 播放列表导出交给系统分享面板的暂存 `<专属临时根>/fushi_playlist_export`。
  playlistExportTemp(
    id: 'playlist_export_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_playlist_export',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 系统通知附图的副本 `<专属临时根>/fushi_notification_attachments`。
  notificationAttachmentsTemp(
    id: 'notification_attachments_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_notification_attachments',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 单词发音的播放缓存（按内容寻址，按 mtime 淘汰） `<专属临时根>/fushi_word_audio`。
  wordAudioTemp(
    id: 'word_audio_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_word_audio',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 收藏页试听裁出来的句子音频（单个文件，每次覆盖） `<专属临时根>/collections_audio_segment.aac`。
  collectionsAudioSegmentTemp(
    id: 'collections_audio_segment_temp',
    root: StorageRootId.scratch,
    relativePath: 'collections_audio_segment.aac',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 复习卡片字段录音的落点（每次录音一个子目录） `<专属临时根>/srs_record`。
  srsRecordTemp(
    id: 'srs_record_temp',
    root: StorageRootId.scratch,
    relativePath: 'srs_record',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 桌面音频输出预热用的静音片段（单个文件） `<专属临时根>/fushi_audio_warmup.wav`。
  audioWarmupTemp(
    id: 'audio_warmup_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_audio_warmup.wav',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  );

  const AppStorageArea({
    required this.id,
    required this.relativePath,
    required this.category,
    required this.lifecycle,
    this.root = StorageRootId.documents,
    this.legacyNames = const <String>[],
    this.deletabilityOverride,
    this.countsAsLibraryEvidence = true,
    this.staysBehindOnDataRootMove = false,
    this.looseNamePatterns = const <String>[],
  });

  @override
  final String id;
  @override
  final StorageRootId root;
  @override
  final String relativePath;
  @override
  final List<String> legacyNames;
  @override
  final StorageCategoryId category;
  @override
  final StorageLifecycle lifecycle;
  @override
  final StorageEntryDeletability? deletabilityOverride;
  @override
  final bool countsAsLibraryEvidence;
  @override
  final bool staysBehindOnDataRootMove;

  /// 属于本区域、但散在根顶层的文件名（一个 `*` 通配）：旧版的落点、和文件本身并排的
  /// 备份 / 临时文件。只对直接挂在平台 support 根下的区域有意义。
  final List<String> looseNamePatterns;

  bool _claimsTopLevel(String name) =>
      topLevelNames.contains(name) ||
      looseNamePatterns.any((String pattern) {
        final int star = pattern.indexOf('*');
        final String head = pattern.substring(0, star);
        final String tail = pattern.substring(star + 1);
        return name.length >= head.length + tail.length &&
            name.startsWith(head) &&
            name.endsWith(tail);
      });
}

/// 平台 support 目录顶层的 [name] 归哪个平台固定区域；不是平台固定的（主库、模型……随
/// 数据根走的）为 null。
///
/// 「平台固定项」只有这一份定义：挂在 [StorageRootId.platformSupport] 下的区域。读写方按
/// 平台目录找它们，默认位置下那个目录又恰好就是 support 根，所以数据根迁移、目标校验、
/// 误搬恢复（`platform_fixed_restore.dart`）都必须问这里，不另列名单（BUG-6372）。
AppStorageArea? platformFixedAreaOf(String name) {
  for (final AppStorageArea area in _platformFixedAreas) {
    if (area._claimsTopLevel(name)) return area;
  }
  return null;
}

final List<AppStorageArea> _platformFixedAreas = <AppStorageArea>[
  for (final AppStorageArea area in AppStorageArea.values)
    if (area.root == StorageRootId.platformSupport) area,
];

/// 备份恢复整树覆盖导入的目标区域（`BackupRestoreService.restoreBackup` 把归档里的
/// 对应目录树换进去）。每个目标旁边会出现 [TreeImportStaging] 的两个同级暂存目录，
/// 登记表从这张表派生它们（[TreeImportStagingArea]）。恢复的落点由备份的
/// `BackupArchiveTree` 从区域派生（不收调用方传的根）；`backup_tree_import_targets_test.dart`
/// 钉住这张表与它的整树替换目标一致。
const List<StorageArea> kTreeImportTargetAreas = <StorageArea>[
  EngineStorageArea.epubBooks,
  EngineStorageArea.audiobooks,
  AppStorageArea.customFonts,
  AppStorageArea.restoredVideos,
  AppStorageArea.gameCovers,
  EngineStorageArea.srsMedia,
];

/// app 进程的区域登记表（两个宿主共有的引擎区域 + app 区域 + 覆盖导入目标旁边的暂存
/// 目录；构造期校验唯一性与可删性约束）。
final StorageAreaRegistry kAppStorageAreas = StorageAreaRegistry(<StorageArea>[
  ...EngineStorageArea.values,
  ...AppStorageArea.values,
  for (final StorageArea target in kTreeImportTargetAreas)
    ...TreeImportStagingArea.allOf(target),
]);
