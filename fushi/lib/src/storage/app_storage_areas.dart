/// app 的受管存储区域登记（架构重构 D1，模型见 fushi_engine `storage_area.dart`）。
///
/// [AppStorageArea] 的每个值就是一个登记项，[kAppStorageAreas] 是 app 进程的登记表
/// = 引擎区域 + app 区域。以下清单全部由它派生，不再另写：
///
/// - 数据根迁移白名单 `AppPaths.fushiOwnedDocumentsEntries`（迁移 / Android 迷途库
///   合并 / 沙盒重定位 / 库见证的判据）；
/// - 书库证据豁免 `AppPaths.libraryEvidenceIgnoredEntries`；
/// - 存储页类目到目录的映射与区域级可删性（`storage_usage_service.dart`）。
///
/// 新增一个 Fushi 自己的目录：在这里（或引擎的 [EngineStorageArea]）加一个值，写明类目、
/// 性质与可删性，所有者用 `AppPaths.areaDirectory` / [StorageAreaPath.pathUnder] 取目录，
/// 别处不用再改。持久数据根下不经登记表手拼的目录写不进来：
/// `storage_area_derivation_guard_test.dart` 对「数据根 + 字面量」零容忍、没有基线。
///
/// 可删性分两层：这里登记的是**区域级**默认值（拿不准、或运行中会被占着的一律
/// 不可删）；要按条目放开（「这个引擎装好了且没在跑才能删」），由那个子系统写一个
/// `StorageAreaOwner` 认领条目（`settings/storage_owners.dart`）。
library;

import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart'
    show kInterconnectSyncDataDirName;

import 'package:fushi/src/storage/export_directory.dart'
    show kLegacyExportDirectoryName;

export 'package:fushi_engine/foundation/storage_area.dart';

/// app 独有的区域（引擎派生的那几个在 [EngineStorageArea]）。
enum AppStorageArea implements StorageArea {
  /// 游戏库封面 `<documents>/game_covers`：手选与自动获取同名混放，还进备份包。
  gameCovers(
    id: 'game_covers',
    relativePath: 'game_covers',
    category: StorageCategoryId.covers,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 音乐专辑封面 `<documents>/music_covers/<发行 MBID>.jpg`（`music_albums.cover_path` 指着）。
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

  /// mpv 着色器 `<documents>/mpv_shaders`：Anime4K 下载与用户自导入混放（Anime4K 由
  /// 它的拥有方原语 `deleteAnime4kShaderFiles` 按清单回收）。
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

  /// 动画下载 `<documents>/anime_downloads`（`AppModel.startAnimeDownloadService`）。
  animeDownloads(
    id: 'anime_downloads',
    relativePath: 'anime_downloads',
    category: StorageCategoryId.videoDownloads,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 下载页「手动添加任务」的 .torrent 元数据（随任务长期持久化）。
  manualTorrents(
    id: 'manual_torrents',
    relativePath: 'manual_torrents',
    category: StorageCategoryId.videoDownloads,
    lifecycle: StorageLifecycle.control,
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

  /// iOS「文件」App 收件箱收进来的文件（拍板台 nLXhu0d7gV，`inbox_imports/<域>/<批次>/`）。
  inboxImports(
    id: 'inbox_imports',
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
    relativePath: 'fushiExport',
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

  /// 词典资源 `<documents>/dictionaryResources/<词典名>`（每部词典有库行）。
  dictionaryResources(
    id: 'dictionary_resources',
    relativePath: 'dictionaryResources',
    category: StorageCategoryId.dictionaries,
    lifecycle: StorageLifecycle.libraryContent,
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

  /// 互联 host 的 WebDAV 根与配对 / TLS 身份 `<support>/sync-data`（`FushiSyncServer`）。
  interconnectSyncData(
    id: 'interconnect_sync_data',
    root: StorageRootId.support,
    relativePath: kInterconnectSyncDataDirName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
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

  /// 音乐分析模型 `<support>/music_analysis_models/<版本>`（分析进行中被占着，不放开删除）。
  musicAnalysisModels(
    id: 'music_analysis_models',
    root: StorageRootId.support,
    relativePath: 'music_analysis_models',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 漫画分格检测模型 `<support>/manga_panel_detector`（开着的书持有检测器，不放开删除）。
  mangaPanelDetector(
    id: 'manga_panel_detector',
    root: StorageRootId.support,
    relativePath: 'manga_panel_detector',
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

  /// 排行榜的本机状态 `<support>/leaderboard/profile_<id>.*`（身份 / 上传标记）。
  leaderboard(
    id: 'leaderboard',
    root: StorageRootId.support,
    relativePath: 'leaderboard',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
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
    relativePath: 'music_plugins',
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

  /// 互联 host 代跑任务的工作目录 `<support>/host_jobs`（任务在跑时占着，不放开删除）。
  hostJobs(
    id: 'host_jobs',
    root: StorageRootId.support,
    relativePath: 'host_jobs',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 互联 host 的远程漫画 OCR 任务 `<support>/manga_ocr_jobs`（上传的页图，按 TTL 自己回收）。
  mangaOcrJobs(
    id: 'manga_ocr_jobs',
    root: StorageRootId.support,
    relativePath: 'manga_ocr_jobs',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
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

  /// 内置 Anki 同步客户端的集合与媒体 `<support>/anki_sync`。
  ankiSync(
    id: 'anki_sync',
    root: StorageRootId.support,
    relativePath: 'anki_sync',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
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
  /// 下同四项）。
  creatorCamera(
    id: 'creator_camera',
    root: StorageRootId.platformSupport,
    relativePath: 'camera',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 制卡「裁剪图片」的暂存 `<平台 support>/copyCrop`。
  creatorCopyCrop(
    id: 'creator_copy_crop',
    root: StorageRootId.platformSupport,
    relativePath: 'copyCrop',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 裁剪对话框的暂存 `<平台 support>/crop`。
  creatorCrop(
    id: 'creator_crop',
    root: StorageRootId.platformSupport,
    relativePath: 'crop',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.no,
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

  /// 歌词可视化素材 `<平台 support>/visualizer_assets`。
  visualizerAssets(
    id: 'visualizer_assets',
    root: StorageRootId.platformSupport,
    relativePath: 'visualizer_assets',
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

  /// 词典过滤器缓存 `<缓存根>/fushidicts`。
  dictionaryFilterCache(
    id: 'fushidicts_cache',
    root: StorageRootId.appCache,
    relativePath: 'fushidicts',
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
}

/// app 进程的区域登记表（引擎区域 + app 区域；构造期校验唯一性与可删性约束）。
final StorageAreaRegistry kAppStorageAreas = StorageAreaRegistry(<StorageArea>[
  ...EngineStorageArea.values,
  ...AppStorageArea.values,
]);
