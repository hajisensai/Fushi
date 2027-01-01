// 互联域装配（F7 第三轮 2/2）：从 AppModel 拆出。见 [SyncHostAssembly]。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/src/restricted/downloads_feature.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/restricted/music_plugin_feature.dart';
import 'package:fushi/src/sync/shared_plugin_store.dart';
import 'package:fushi/src/anki/mined_card_tap_policy.dart';
import 'package:fushi/src/anki/mined_note_overwrite_undo.dart';
import 'package:fushi/src/media/music/music_disc_art.dart'
    show sampleMusicDiscFace;
import 'package:fushi/src/media/music/music_disc_art_store.dart';
import 'package:fushi_engine/media/music/host/music_host_disc_art.dart';
import 'package:fushi_engine/sync/remote_existing_card.dart';
import 'package:fushi_engine/sync/remote_mine_preview.dart';
import 'package:fushi/src/leaderboard/leaderboard_paired_login.dart';
import 'package:fushi/src/leaderboard/leaderboard_service.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/updates/host_self_update_service.dart';
import 'package:fushi/src/models/download_center.dart';
import 'package:fushi/src/models/online_sources_host.dart';
import 'package:fushi/src/models/audiobook_session_host.dart';
import 'package:fushi/src/models/music_host.dart';
import 'package:fushi/src/media/privacy/media_lock_auth.dart';
import 'package:fushi/src/models/browser_extension_host.dart';
import 'package:fushi/src/models/dictionary_lookup_service.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi_engine/media/video/video_member_file.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show videoBookDiscTitlePath, videoBookEpisodePath;
import 'package:fushi_engine/media/video/video_storage.dart' show VideoStorage;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as path;
import 'package:http/http.dart' as http;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/types/dictionary_media_type.dart';
import 'package:fushi/src/media/types/reader_media_type.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/tts_channel.dart';
import 'package:fushi/src/utils/misc/word_audio_resolver.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi/src/srs/lookup_event_recorder.dart';
import 'package:fushi/src/srs/srs_app_host.dart';
import 'package:fushi/src/srs/srs_generation_kind.dart';
import 'package:fushi/src/srs/srs_mining.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi_engine/models/content_language.dart'
    show resolveContentLanguage;
import 'package:fushi/src/anki/mining_chain.dart';
import 'package:fushi/src/anki/mining_loudness.dart' show MiningAudioPolicy;
import 'package:fushi/src/anki/mining_sentence_tts_repository.dart'
    show MiningSentenceTtsDeps;
import 'package:fushi/src/creator/mining_sentence_tts.dart'
    show miningSentenceTtsSynthesizer;
import 'package:fushi/src/creator/mining_tts_fallback.dart'
    show WordAudioUnavailable;
import 'package:fushi/src/srs/srs_profile_stores.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/startup/database_session.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/pages/implementations/dictionary_webview_media.dart'
    show writeDictionaryMediaCache;
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/anki/anki_media_dedup_runner.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/pdf/pdf_importer.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/dictionary/dictionary_attached_data.dart';
import 'package:fushi/src/models/media_history_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/manga/interconnect/interconnect_online_manga_host_reader.dart';
import 'package:fushi_engine/sync/online_library_sync.dart'
    show OnlineLibraryParticipant;
import 'package:fushi_engine/sync/online_manga_host_reader.dart'
    show OnlineMangaHostReader;
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi_engine/media/video/metadata/download_confirmed_identity.dart'
    show DownloadConfirmedIdentityResolver;
import 'package:fushi_engine/media/video/subtitle/library_video_subtitle_backfill.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart'
    show VideoSourceScrapeTaskController;
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi/src/asr_host/asr_host.dart'
    show
        MossBackendPreference,
        VideoSubtitleLanguage,
        VideoSubtitleSegmenterMode,
        appMossProvisionStatus,
        createAsrTranscriptionService,
        resolveAppVideoSubtitleRecognizer;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_host_job_runner.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart'
    show videoSubtitleJobsRootUnder;
import 'package:fushi/src/sync/online_library_items.dart'
    show AppOnlineLibraryParticipant;
import 'package:fushi/src/sync/interconnect_host_channel.dart'
    show kInterconnectConnectTimeout;
import 'package:fushi/src/ai/agent/ai_agent_assistant_host.dart'
    show AppAssistantHostContext, createAppAssistantHost;
import 'package:fushi/src/sync/deletion_prompt.dart';
import 'package:fushi_engine/asr/asr_host_job_runner.dart';
import 'package:fushi_asr_core/asr_core.dart' show AsrAudioProfile;
import 'package:fushi_engine/sync/host_jobs/file_content_hash_cache.dart';
import 'package:fushi_engine/sync/host_jobs/host_audiobook_inputs.dart';
import 'package:fushi_engine/sync/host_jobs/host_input_matcher.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_runner.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi/src/sync/app_host_services.dart';
import 'package:fushi/src/sync/fushi_server_controller.dart';
import 'package:fushi/src/sync/interconnect_source_share_sync.dart'
    show AppInterconnectSourceShareHost;
import 'package:fushi/src/sync/game_stream_library_host.dart';
import 'package:fushi/src/sync/game_stream_mining.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_conflict_prompter.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_state_apply_lock.dart';
import 'package:fushi/src/sync/video_remote_host.dart';
import 'package:fushi/src/sync/video_remote_library_port.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_gate.dart';
import 'package:fushi/src/media/music/music_remote_media.dart';
import 'package:fushi/src/media/music/metadata/music_video_service.dart'
    show AppMusicHostVideoMatcher, MusicVideoService;
import 'package:fushi/src/media/music/server/youtube_music_gate.dart'
    show isYoutubeMusicSourceAvailable;
import 'package:fushi/src/models/audio_source_config.dart';
import 'package:fushi/src/models/local_audio_manager.dart';
import 'package:fushi_engine/models/local_audio_content_id.dart';
import 'package:fushi/src/sync/fushi_remote_mining_client.dart';
import 'package:fushi/src/sync/remote_audio_lookup_bytes.dart';
import 'package:fushi/src/lookup/lookup_audio_playback.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart'
    show extractVideoCover;
import 'package:fushi_engine/sync/forwarded_mine_payload.dart';
import 'package:fushi_engine/sync/remote_mining_target.dart'
    show
        FushiRemoteMiningTargetService,
        RemoteMineLanding,
        RemoteMiningTarget,
        kRemoteMiningKindAnki,
        kRemoteMiningKindReview;
import 'package:fushi/src/sync/host_remote_mining_targets.dart';
import 'package:fushi/src/anki/forwarded_mine_codec.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/gal_mining_settings.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/mining/immersion_payload_mining.dart';
import 'package:fushi_engine/sync/manga_sync_package.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/sync/fushi_api_server.dart';
import 'package:fushi/src/sync/extension_profile_api.dart'
    show ExtensionRequestServices, ExtensionMiningButtons;
import 'package:fushi/src/models/popup_header_buttons.dart'
    show PopupHeaderButtonsConfig;
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi/src/profile/combo/combo_repository.dart'
    show ComboSrsLibraries, ComboSrsLibrary;
import 'package:fushi/src/profile/combo/srs_library_resolver.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show kMiningAnimatedPlayOnceZoneKey;
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/ai/agent/ai_agent_assistant_host.dart';
import 'package:fushi/src/sync/host_remote_service_factory.dart';
import 'package:fushi/src/sync/remote_mine_result.dart';

part 'sync_host_assembly/host_remote_lookup_service.part.dart';

/// [SyncHostAssembly] 对宿主（AppModel）的窄接口：每次用到时现读当前这一代的连接、偏好仓库与
/// 各域服务（不在构造时绑定某一代）。
///
/// 继承三份既有窄接口：AI 助手 host（[AppAssistantHostContext]，含 AI 下视频要的库 / 偏好 /
/// 模块开关 / 下载中心 / 界面语言）、远程自更新（[AppHostSelfUpdaterContext]）、查词音频
/// （[LookupAudioHost]，扩展 / 对端查词的单词音频与 app 内弹窗同一个解析器）。
abstract interface class SyncHostContext
    implements
        AppAssistantHostContext,
        AppHostSelfUpdaterContext,
        LookupAudioHost {
  /// 当前这一代的连接（三份父接口都有，这里钉一次读法）。
  @override
  FushiDatabase get database;

  /// 当前这一代的偏好仓库。
  @override
  PreferencesRepository get prefsRepo;

  /// 库会话开着（换库窗口里不开新的库工作）。
  @loadState
  bool get isDatabaseReady;

  /// 平台服务（Anki 后端工厂、设备信息）。
  PlatformServices get platformServices;

  /// 进程级资源（远程发音字节下载的 keep-alive client 登记在它上面）。
  ResourceScope get processLifetime;

  /// 数据库目录（host 任务根、配对数据目录、有声书转录队列都在它下面）。
  Directory get databaseDirectory;

  /// app 数据目录（上传视频 / 有声书根、配置导出的字体根）。
  Directory get appDirectory;

  /// 临时目录（对端推来的本地音频库暂存）。
  Directory get temporaryDirectory;

  /// 缩略图目录（删书时清 override 封面）。
  Directory get thumbnailsDirectory;

  /// 词典资源根（host 侧词典上传 / 删除）。
  Directory get dictionaryResourceDirectory;

  /// 默认内容语言（对端视频字幕语言的兜底）。
  String get defaultContentLanguage;

  /// 有作品页开着（同步冲突 / 删除确认弹窗据此换措辞）。
  bool get isMediaOpen;

  /// 本代词典仓库。
  DictionaryRepository get dictRepo;

  /// 查词服务。
  DictionaryLookupService get dictionaryLookup;

  /// 媒体 / 搜索历史仓库（对端查词记历史）。
  MediaHistoryRepository get mediaHistoryRepo;

  /// 在线源域（书架上的在线漫画由本机运行时现取给对端）。
  OnlineSourcesHost get onlineSourcesHost;

  /// 音乐域（插件中继）。
  MusicHost get musicHost;

  /// 有声书会话域（手机遥控点播前先停有声书）。
  AudiobookSessionHost get audiobookHost;

  /// 浏览器扩展域（按配置视图的主题色 / 词典 CSS）。
  BrowserExtensionHost get browserExtensionHost;

  /// 本地发音库（对端清单 / 导出 / 删除传播）。
  LocalAudioManager get localAudioManager;

  /// 本机文件内容哈希缓存（对端交来的有声书转录按内容找本机已有音频）。
  FileContentHashCache get contentHashCache;

  /// 首页登记的视频刮削控制器解析器（null = 没有首页，host 报「不支持远程刮削」）。
  Future<VideoSourceScrapeTaskController?> Function()?
  get videoScrapeControllerResolver;

  /// 游戏库（游戏串流的远程启动）。
  GalgameRepository get galgameRepo;

  /// 复习笔记写入器（替对端 / 扩展落复习）。
  SrsNoteWriter get srsNoteWriter;

  /// 替浏览器扩展 / 游戏串流等无本地制卡链的对端制卡的仓库（main.dart 注入的读委托）。
  BaseAnkiRepository get hostMiningAnkiRepository;

  /// 收已配对设备转发卡（`/api/mine/forward`）的仓库：跳过媒体制备（main.dart 注入的读委托）。
  BaseAnkiRepository get forwardedMiningAnkiRepository;

  /// 替别的设备制卡时的落点（激活配置的挖词目标）。
  MiningDestination get hostMiningDestination;

  /// 按 [view] 那份配置替浏览器扩展制卡时的落点。
  MiningDestination hostMiningDestinationForView(ProfileSettingsView view);

  /// 不叠本机作品会话的复习制卡落点。
  SrsMiningDestination get hostSrsMiningDestination;

  /// 某个游戏生效的 gal 制卡设置（游戏串流每张卡现读）。
  GalMiningSettings galMiningSettingsForGame(String? gameId);

  /// 按游戏条目登记查词语言（串流开始时）。
  void enterGameLookupLanguage(String? gameLanguage);

  /// 本机能共享插件包的插件体系（互联「来源共享」）。
  List<SharedPluginStore> sourceSharePluginStoresOf();

  /// 互联配置搬运 / 「保存到」用的配置仓库。
  ProfileRepository interconnectProfileRepository();

  /// 同步导入词典后从库整表重载。
  Future<void> reloadDictionariesFromDb();

  /// 对端推来的本地音频库落进本机登记。
  Future<void> importSyncedLocalAudioDb(LocalAudioPackageContents c);

  /// 词典菜单变更通知（同步导入词典后刷新）。
  ChangeNotifier get dictionaryMenuNotifier;

  /// 追番服务建了就通知它状态变了（同步导入了服务配置，令牌可能换人）；没建不建。
  void notifyMediaTrackingStatusChanged();

  /// 本次查词是否按中文简繁双向展开（对端请求可带对端用户的开关）。
  bool lookupChineseSimpToTradFor(
    String? requested, {
    PreferencesRepository? prefs,
    DictionarySelection? filters,
    bool? requestedScriptVariants,
  });

  /// 本次查词的扫描窗口：手动设置值，没设按查词语言取出厂值（英语 32、其余 16）；
  /// [requested] / [prefs] 同 [lookupChineseSimpToTradFor]（见
  /// `AppModel.lookupScanLengthFor`）。
  int lookupScanLengthFor(String? requested, {PreferencesRepository? prefs});

  /// 音频源配置 → 启用的源 URL 列表（扩展按配置视图取）。
  List<String> enabledAudioSourcesFrom(
    List<AudioSourceConfig> configs,
    List<String> legacySources,
  );

  /// 各配置复习副本的登记处读委托（main.dart 注入；null = 复习不可用）。
  SrsProfileStores Function()? get srsProfileStoresReader;

  /// 在复习里打开某份配置的笔记（main.dart 注入；null = 打不开）。
  Future<bool> Function(SrsMiner miner, String noteId)?
  get srsProfileNoteOpener;
}

/// 互联这一域（架构重构 F7 方案表第 10 项）：LAN 互联服务端（[FushiSyncServerController]）的整套
/// 装配（`AppHostServices` 的每条 host 钩子、库服务依赖、手机字幕遥控、远程自更新）、替对端 /
/// 浏览器扩展查词 / 挖词 / 记历史的服务、互联「保存到」、「制卡到服务端」的客户端发送器、游戏串流
/// 制卡与游戏库接线、同步冲突 / 删除确认弹窗与同步落库后的刷新、浏览器扩展按非激活配置视图
/// 处理请求。
///
/// 进程级：服务端控制器与手机遥控宿主懒建（[dispose] 只收建过的）；依赖经 [SyncHostContext]
/// （AppModel 实现）现取。状态变化（同步落库后的刷新、删除传播应用完、对端删了本地音频库）经本类
/// 自己的通知发出，AppModel 把它接到全局广播上，与拆分前的重建时机一致。
class SyncHostAssembly extends ChangeNotifier
    implements HostRemoteServiceFactory {
  SyncHostAssembly(this._context);

  final SyncHostContext _context;

  FushiDatabase? _musicDatabase() =>
      _context.isDatabaseReady ? _context.database : null;

  // 各域服务经宿主现取（每次读当前这一代），每个只在这里取一次。
  PreferencesRepository get _prefs => _context.prefsRepo;
  DictionaryRepository get _dictRepo => _context.dictRepo;
  DictionaryLookupService get _dictionaryLookup => _context.dictionaryLookup;
  MediaHistoryRepository get _mediaHistory => _context.mediaHistoryRepo;
  DownloadCenter get _downloadCenter => _context.downloadCenter;

  /// 代下载 / 订阅 / 出借引擎的模块工厂；本构建不带下载中心（iOS）时这几项不适用。
  HostSlot<T Function()> _downloadHostModule<T extends Object>(
    T Function() Function(DownloadHostModules modules) pick,
  ) {
    final DownloadsFeature? feature = downloadsFeature.orNull;
    return feature == null
        ? HostNotApplicable<T Function()>('本构建不带下载中心（App Store 合规）')
        : HostProvided<T Function()>(
            pick(feature.hostModules(_downloadCenter)),
          );
  }

  OnlineSourcesHost get _onlineSources => _context.onlineSourcesHost;
  MusicHost get _musicHost => _context.musicHost;
  AudiobookSessionHost get _audiobookHost => _context.audiobookHost;
  BrowserExtensionHost get _browserExtension => _context.browserExtensionHost;

  /// 同步收发的是激活配置登记的库，与本机此刻打开着哪部作品无关。
  LocalAudioManager get _localAudio => _context.localAudioManager.global;

  /// 全应用共享的冲突弹窗调度器：三处同步入口（手动 / 关书后 / app 启动）
  /// 共用同一份会话级 snooze + 单飞状态，避免冲突弹窗互相重入或反复打扰。
  final SyncConflictPrompter syncConflictPrompter = SyncConflictPrompter();

  /// 删除传播的「其他设备已删除，本地也删？」确认弹窗调度器（同冲突弹窗纪律：会话级
  /// snooze + 单飞）。同步消费到远端删除标记后经 [presentDeletionCandidates] 弹出。
  final DeletionPromptPrompter syncDeletionPrompter = DeletionPromptPrompter();

  /// 手机字幕遥控器的播放器适配宿主：当前视频页登记 / 注销播放绑定，互联服务端
  /// 经 [syncServerController] 把它注入为 `videoRemoteControlV1` 能力。
  VideoRemoteHost get videoRemoteHost =>
      _videoRemoteHost ??= _buildVideoRemoteHost();
  VideoRemoteHost? _videoRemoteHost;

  VideoRemoteHost _buildVideoRemoteHost() => VideoRemoteHost(
    favorites: () => FavoriteSentenceRepository(_context.database),
    // 手机点字幕行查词：电脑是否暂停跟「查词时暂停」走（BUG-5934）。
    pauseOnLookup: () => ReaderFushiSource.instance.pauseOnLookup,
    favoriteChanges: () =>
        FavoriteSentenceRepository(_context.database).watchChanges(),
    // 点播：手机遥控从电脑视频库里选片、让电脑播放（不必先在电脑上开视频）。
    library: createVideoRemoteLibrary(
      database: () => _context.database,
      navigatorKey: _context.navigatorKey,
      stopAudiobook: () => _audiobookHost.audiobookSession.stop(),
    ),
  );

  /// 互联 host 的远程自更新实现（见 [createAppHostSelfUpdater]）。
  late final AppHostSelfUpdater hostSelfUpdater = createAppHostSelfUpdater(
    _context,
  );

  /// App 级 Fushi LAN 同步服务端宿主：生命周期归 AppModel（整个会话），
  /// 不再绑在设置页 widget 上——否则切出「同步与备份」页就把服务端关了（BUG-085）。
  /// 启动时若用户启用了 host 则自动开，仅在用户关闭开关或退出 app 时停。配对批准
  /// 弹窗经全局 [navigatorKey]，故在任意界面都能弹。
  FushiSyncServerController get syncServerController =>
      _syncServerController ??= _buildSyncServerController();
  FushiSyncServerController? _syncServerController;

  FushiSyncServerController
  _buildSyncServerController() => FushiSyncServerController(
    navigatorKey: _context.navigatorKey,
    database: () => _context.database,
    syncDataDir: () => _context.databaseDirectory.path,
    // TODO-1356: advertise this device's real per-platform name (hardware model
    // on mobile, hostname on desktop) so peers never see "localhost".
    deviceInfo: _context.platformServices.deviceInfo,
    services: AppHostServices(
      remoteLookupServiceFactory: createRemoteLookupService,
      miningServiceFactory: HostProvided<FushiRemoteMiningService Function()>(
        createRemoteMiningService,
      ),
      videoRemoteServiceFactory: HostProvided<VideoRemoteService Function()>(
        () => videoRemoteHost,
      ),
      videoRemoteStopped: HostProvided<Future<void> Function()>(
        () => videoRemoteHost.releaseController(),
      ),
      historyServiceFactory: HostProvided<FushiRemoteHistoryService Function()>(
        createRemoteHistoryService,
      ),
      // 漫画 P3：互联 host 代跑 OCR（/api/ocr/* + capabilities.mangaOcr）。工厂来自
      // manga_ocr_provider（唯一引用 MangaOcrServiceImpl 的文件）；不支持内置 OCR 的
      // 平台（移动端）也接线——capability 会如实报 supported=false，client 据此隐藏。
      mangaOcrServiceFactory: HostProvided<MangaOcrService Function()>(
        () => createSelectedMangaOcrService(() => _prefs.mangaOcrLocalModel),
      ),
      // 对端（手机）可在引擎下拉里点名本机的某个模型跑，不必跟着本机当前选择走。
      mangaOcrModelServicesFactory:
          HostProvided<Map<String, MangaOcrService> Function()>(
            createMangaOcrHostModelServices,
          ),
      // 通用任务（ASR 转录）/ 代下载 / 内容订阅：此前只有无头 fushi_server 接线，
      // app 当 host 时这三条端点 404，对端「下载到 <电脑>」的选项因此不出现。
      // 全部挂在本机既有的服务上（ASR 服务工厂与转录弹层同一份；下载管线 / 订阅
      // 服务 / registry 经 [appDownloadHost] 每次现取）。
      hostJobsFactory: HostProvided<Future<HostJobManager> Function()>(
        () async {
          final HostJobManager jobs = HostJobManager(
            jobRoot: Directory(
              EngineStorageArea.hostJobs.pathUnder(
                _context.databaseDirectory.path,
              ),
            ),
            // 对端交来的有声书转录：本机有声书库里已有内容相同的音频就不必上传。
            inputMatcher: HostInputMatcher(
              candidates: () => hostAudiobookInputCandidates(_context.database),
              cache: _context.contentHashCache,
            ),
            runners: <HostJobRunner>[
              AsrHostJobRunner(
                serviceFactory: (AsrAudioProfile profile) =>
                    createAsrTranscriptionService(audioProfile: profile),
                resolveVideoPath: _resolveHostVideoPath,
              ),
              // 视频日语字幕管线（识别 + AI 校对 + 导出）：识别器挑选、AI 指派、作品
              // 上下文与专名表都与视频页面板同一份装配；管线缓存与面板共用同一个根，
              // 同一集从哪条入口跑都续同一份进度。
              VideoSubtitleHostJobRunner(
                resolveRecognizer:
                    (
                      VideoSubtitleSegmenterMode mode,
                      MossBackendPreference mossBackend,
                      VideoSubtitleLanguage language,
                    ) => resolveAppVideoSubtitleRecognizer(
                      mode: mode,
                      mossBackend: mossBackend,
                      language: language,
                    ),
                pipelineJobsRoot: videoSubtitleJobsRootUnder(
                  await AppPaths.supportRootDirectory(),
                ),
                database: () => _context.database,
                resolveVideoPath: _resolveHostVideoPath,
                resolveDiscTitlePath: _resolveHostDiscTitlePath,
                aiSettings: () => _prefs,
                mossStatus: appMossProvisionStatus,
              ),
            ],
          );
          await jobs.load();
          return jobs;
        },
      ),
      downloadsFactory: _downloadHostModule(
        (DownloadHostModules modules) => modules.downloads,
      ),
      subscriptionsFactory: _downloadHostModule(
        (DownloadHostModules modules) => modules.subscriptions,
      ),
      // 把本机 BT 引擎借给已配对设备（对端「下载后端 = 互联设备」）。
      torrentEngineFactory: _downloadHostModule(
        (DownloadHostModules modules) => modules.torrentEngine,
      ),
      // AI 助手会话：手机经互联把「下载 xxx」交给本机，用本机的 AI 指派 / 资源
      // 搜索 / 下载管线办（装配与首页对话页入口同一份）；另有整场 AI 助手会话
      // （feature `agent`，工具集是本机的操作目录，记账与撤销落本机）。
      assistantFactory: HostProvided<HostAssistantProvider Function()>(
        () => createAppAssistantHost(_context),
      ),
      // 互联共享音乐库（设计 2026-11-23，拍板 design-imusic-q2：与视频库 / 书库同级，跟着互联总开关走，
      // 不另设开关）：与无头服务端同一个引擎实现。
      musicLibraryFactory: HostProvided<EngineMusicLibraryHost Function()>(
        () => EngineMusicLibraryHost(
          // 仅 MusicLibraryHostModule 独立 TLS + ownerDevice 路由使用。
          verifyPasscode: (String input) async {
            final FushiDatabase? db = _musicDatabase();
            if (db == null) return false;
            final RemoteMediaVerification result =
                await MediaLockAuth.forDatabase(db).verifyRemote(input);
            if (result == RemoteMediaVerification.throttled) {
              throw const MusicHostWriteError(429, 'Too many attempts');
            }
            return result == RemoteMediaVerification.accepted &&
                identical(_musicDatabase(), db);
          },
          database: _musicDatabase,
          // 盘面图按内容判的结论与本机曲库共用（落盘），解码走引擎。
          discArt: MusicHostDiscArt(
            sampler: sampleMusicDiscFace,
            verdicts: MusicDiscArtStore.instance,
          ),
          // 网络来源（SFTP / WebDAV / AList）曲目由 host 用自己的来源解析器代读（design-imusic-q4），
          // 与本机播放同一个解析器（按来源缓存连接）。
          networkSource: (MusicTrackRow row) async {
            final MusicRemoteMediaResolver? resolver = musicRemoteMediaResolver;
            if (resolver == null) return null;
            final MusicRemoteStream? s = await resolver.resolve(
              MusicPlayItem(
                trackUid: row.trackUid,
                path: rootRegistry.localPathOrEmpty(row.path),
                title: row.title,
                sourceId: row.sourceId,
              ),
            );
            return s == null
                ? null
                : (url: Uri.parse(s.url), headers: s.headers);
          },
          // 客户端请这台 host 重新匹配 / 绑定 MV（design-imusic-q9）：host 用自己的 MV 服务对自己的
          // 文件跑；在线搜索受这台 host 自己的 YouTube 合规门约束。
          videoMatcher: AppMusicHostVideoMatcher(
            () => MusicVideoService(database: _context.database),
            online: () => isYoutubeMusicSourceAvailable,
          ),
        ),
      ),
      // 对端点名「给这个视频补字幕」：与刮削后自动补同一个服务（运行时随下载管线
      // 起停，每次现取）。
      videoSubtitleBackfill: HostProvided<VideoSubtitleBackfillRunner>(
        (String videoId, {String? language}) => backfillLibraryVideoSubtitle(
          database: _context.database,
          service: _downloadCenter.videoSubtitleBackfillService,
          videoId: videoId,
          confirmedIdentities: DownloadConfirmedIdentityResolver(
            _context.database,
          ),
          language: language,
          seriesLanguage: _downloadCenter.seriesSubtitleLanguage,
        ),
      ),
      // 引擎按请求实时读的 host 偏好（「允许为对端转码视频」）：给仓库本体而不是
      // 启动时的快照，用户改完设置不必重启互联服务。
      prefsStore: HostProvided<PrefStore Function()>(() => _prefs),
      // 「互联主机」AI 提供商：已配对设备把补全交给本机，用本机配的提供商执行。
      aiRelaySettings: HostProvided<AiSettingsSource Function()>(() => _prefs),
      // 已配对设备远程更新本机（反馈 Pp8XPyve0N）。同一个实例跨互联服务重启存活：
      // 在途下载的进度不因用户开关一次互联而丢。
      hostSelfUpdater: HostProvided<HostSelfUpdater Function()>(
        () => hostSelfUpdater,
      ),
      // 标记为「我的设备」的已配对设备跟随本机 Fushi 账户自动登录：对端只交来它自己的
      // 公钥，由本机账户代绑。
      // 排行榜服务是 Riverpod 单例（随 Profile 重建），经全局 navigatorKey 的容器现取。
      // 复习远程刷卡：已配对设备在本机复习上出卡 / 作答（复习模块关着时 SrsAppHost.current 为 null）。
      srsRemoteStore: HostProvided<SrsRemoteStoreService? Function()>(
        () => SrsAppHost.current?.remoteStore,
      ),
      // 已配对设备一轮复习同步跑完问本机加入了没有（BUG-4320）：与本机目录那一轮的闸门同一个判据
      // （srs_app_runtime.dart `firstSyncConfirmed`）。
      srsSync2Joined: HostProvided<bool Function()>(
        () => _prefs.srsSync2MergeConfirmed,
      ),
      leaderboardLinkHost:
          HostProvided<InterconnectLeaderboardLinkHost Function()>(
            () => AppLeaderboardLinkHost(
              enabled: () => SyncRepository(
                _context.database,
              ).isInterconnectLeaderboardLinkHostEnabled(),
              // 只认配对审批时选了「这是我的设备」/ 之后手动标记的 peer。
              isOwnerDevicePeer: (String token) => SyncRepository(
                _context.database,
              ).isOwnerDevicePeerToken(token),
              service: () {
                final BuildContext? context =
                    _context.navigatorKey.currentContext;
                if (context == null) return null;
                return ProviderScope.containerOf(
                  context,
                  listen: false,
                ).read(leaderboardServiceProvider);
              },
            ),
          ),
      // 互联「来源共享」：服务器来源与插件包只发给本机主人标过「我的设备」的 peer。
      sourceShareHost: HostProvided<InterconnectSourceShareHost Function()>(
        () => AppInterconnectSourceShareHost(
          database: () => _context.database,
          enabled: () => SyncRepository(
            _context.database,
          ).isInterconnectSourceShareHostEnabled(),
          isOwnerDevicePeer: (String token) =>
              SyncRepository(_context.database).isOwnerDevicePeerToken(token),
          pluginStores: _context.sourceSharePluginStoresOf,
        ),
      ),
      // 互联「插件中继」：替没有插件运行时的「我的设备」代跑本机插件。本机自己跑不了插件
      // （合规门 / 原生库）时不接线；开关与「我的设备」判据同来源共享，按请求现读。
      pluginRelayHost: HostProvided<InterconnectPluginRelayHost? Function()>(
        () => isMusicPluginSourcesAvailable
            ? musicPluginFeature.required.createRelayHost(
                manager: () => _musicHost.musicPluginManager,
                enabled: () => SyncRepository(
                  _context.database,
                ).isInterconnectSourceShareHostEnabled(),
                isOwnerDevicePeer: (String token) => SyncRepository(
                  _context.database,
                ).isOwnerDevicePeerToken(token),
                sharedItems: () => SyncRepository(
                  _context.database,
                ).getInterconnectSourceShareHostItems(),
              )
            : null,
      ),
      libraryFactory: HostProvided<AppLibraryHost>(
        AppLibraryHost(
          // 宿主可以不给的那几样：全是请求到了才读库的闭包，不开库也能构造。钩子表
          // （`syncServerController.hostSlots` → docs/agent/server-parity-gaps.md）读的就是这一份，
          // 控制器 start 时原样交给下面的 build，库服务装的与表里列的不会两样。
          dependencies: LibraryHostDependencies(
            // 反馈 Jq1_ujHa4t：对端推来的 PDF 原件（服务器按内容嗅探后交给 `pdfBooks` 模块）。
            // 接了它本 host 才有这个模块、才在 capabilities 宣称 `liveLibrary.pdfBooks`，client 据此推 PDF。
            pdfBookImporter: HostProvided<LibraryPdfBookImporter>(
              (File pdfFile, String title) =>
                  PdfImporter.importPushed(_context.database, pdfFile, title),
            ),
            // 对端删书时 host 上 DB 行以外、只有 app 知道放在哪的东西：override 书名与封面
            // （#3722 c37 审查遗留，同 BUG-4973）。解压目录与有声书持久目录归回收器（BUG-5825）。
            bookDiskCleanup: HostProvided<LibraryBookDiskCleanup>(
              (EpubBookRow row) =>
                  ReaderFushiSource.instance.cleanupBookFilesForHostDelete(
                    thumbnailsDirectory: _context.thumbnailsDirectory,
                    row: row,
                  ),
            ),
            // 对端删词典时清它的附属数据（词典自带设置页存下的选项等）：与本机删词典
            // （DictionaryMaintenanceService）调的是同一个实现，两条删除路径行为一致。
            dictionaryDeletedCleanup:
                HostProvided<LibraryDictionaryDeletedCleanup>(
                  DictionaryAttachedData.instance.forget,
                ),
            // 书架上的在线漫画没下载的章由本机运行时现取给对端（iPhone 没有在线源
            // 宿主，只能经互联读）。
            onlineMangaReader: HostProvided<OnlineMangaHostReader>(
              InterconnectOnlineMangaHostReader(
                _onlineSources.onlineMangaLibraryService,
              ),
            ),
            // 在线源条目跨设备同步（拍板台 mY5VWg1nD-）：对端交来的清单并进本机库，
            // GET 时附上本机自己的清单。
            onlineLibraryParticipant: HostProvided<OnlineLibraryParticipant>(
              AppOnlineLibraryParticipant(() => _context.database),
            ),
          ),
          build: (LibraryHostDependencies hostDependencies) => LocalLibraryHostService(
            database: () => _context.database,
            dictionaryResourceRoot: _context.dictionaryResourceDirectory,
            hostDependencies: hostDependencies,
            scrapeController: () async =>
                _context.videoScrapeControllerResolver?.call(),
            refreshDictionaryCache: () async {
              // host 侧（互联对端上传/删除词典）直接改 DB，Dart 侧内存 cache 不会自己
              // 跟上：不先 loadFromDb，引擎重装读的还是旧列表，刚被
              // 删掉的那本会被重新映射回引擎——幽灵词典，且它的目录再也删不掉
              // （BUG-1756）。
              await _dictRepo.loadFromDb();
              await _dictionaryLookup.reloadEngine();
              _dictRepo.clearDictionaryResultsCache();
            },
            runExclusive: runExclusiveWithSync,
            // BUG-2717：对端推来的聚合快照 / 合集清单只和「本地落库步骤」互斥，不排在
            // 本机整轮自动同步后面（整轮可能是几分钟的云备份，对端 15s 就超时）。本机
            // 出站同步的聚合 / 合集落库持的是同一把窄锁，见 sync_state_apply_lock.dart。
            runSyncStateExclusive: runExclusiveWithSyncStateApply,
            // BUG-714: 必须接线 importBookFromFile，否则 host 收到对端 client 的
            // PUT /api/library/books/<title> 时 importBook 抛 UnsupportedError，被
            // 服务端 catch 成 HTTP 500，互联/live 书籍推送（client→host）整体失效。
            // 生产实现即文档约定的 EpubImporter.importFromPath（[title] 经端点参数显式
            // 透传，不从临时文件名反推，避免 Windows 非法文件名字符导致临时文件写盘失败）。
            //
            // 互联完整支持批次：先做漫画包内容嗅探（zip 根含 manga.json = 漫画书目录整
            // 树包），命中走 MangaImporter 的既有两遍式校验落库（防穿越/缺图/同名策略/
            // 回滚全部复用）；否则按 EPUB。内容即真相。
            importBookFromFile: (File bookFile, {String? title}) async {
              final String resolvedTitle = (title != null && title.isNotEmpty)
                  ? title
                  : path.basenameWithoutExtension(bookFile.path);
              if (await isMangaPackage(bookFile)) {
                return importMangaPackageFile(
                  db: _context.database,
                  file: bookFile,
                  title: resolvedTitle,
                );
              }
              return EpubImporter.importFromPath(
                db: _context.database,
                filePath: bookFile.path,
                fileName: '$resolvedTitle.epub',
              );
            },
            // BUG-2815：现读而非快照——host 服务只在互联启动时构造一次，快照会让之后
            // 新增 / 删除的本地音频库在对端清单与导出里都看不见。
            // BUG-3702：path 是本机落点（偏好读边界按本机的根解析逻辑路径）。
            localAudioEntries: () => _localAudio.entries,
            localAudioStagingDir: _context.temporaryDirectory,
            onLocalAudioImported: _context.importSyncedLocalAudioDb,
            audioDatabaseRoot: Directory(
              EngineStorageArea.audiobooks.slashJoinedPathUnder(
                _context.appDirectory.path,
              ),
            ),
            // 互联「配置文件」（Profile）双向搬运（用户诉求：把一台设备调好的配置搬到另一台）。
            // 三条依赖都注入回调而不是把 ProfileRepository 拖进 host service：它的构造还要
            // anki repo 与「词典装没装」的磁盘判据，那两样只有 AppModel 这里凑得齐。
            isProfileTransferEnabled: () => SyncRepository(
              _context.database,
            ).isInterconnectProfileTransferEnabled(),
            exportActiveProfileJson: () async {
              final ProfileRepository repo = _context
                  .interconnectProfileRepository();
              final int activeId = await repo.getActiveProfileId();
              if (activeId < 0) {
                // 没有激活 Profile（理论上 ensureDefaultProfile 之后不该出现）：如实报错，
                // 别回一份空 JSON 让对端导入出一个空配置。
                throw StateError('no active profile to export');
              }
              return repo.exportProfileToJson(
                activeId,
                // 与「配置管理」页导出同参：把指向本机 custom_fonts/ 的绝对路径剥成相对，
                // 免得对端拿到一堆指向不存在目录的字体路径。
                fontsRootDirectory: AppStorageArea.customFonts.pathUnder(
                  _context.appDirectory.path,
                ),
              );
            },
            // 推送方随书带来的显示名：走 ReaderFushiSource（写穿 MediaSource 内存缓存，
            // 只写 DB 的话 host 书架会一直显示旧名直到重启）。
            adoptOverrideTitle:
                ({
                  required String bookKey,
                  required String title,
                  required int updatedAt,
                }) {
                  final ReaderFushiSource source = ReaderFushiSource.instance;
                  return source.adoptOverrideTitleIfNewer(
                    item: source.overrideTitleMediaItemForBookKey(bookKey),
                    title: title,
                    updatedAt: updatedAt,
                  );
                },
            importProfileJson: (String json) async {
              final ProfileRepository repo = _context
                  .interconnectProfileRepository();
              try {
                // 永远 createNew：入站配置不得覆盖本机任何既有 Profile，也不动当前激活的。
                final int id = await repo.importProfileFromJson(json);
                final ProfileRow? row = await repo.getProfileById(id);
                return row?.name ?? 'profile';
              } on ProfileImportException catch (e) {
                // wire 层只认 FormatException → 400（见 InterconnectProfileHost 的契约），
                // 不让 profile 层的异常类型漏进 sync 层。
                throw FormatException(e.toString());
              }
            },
            // 每个视频挑 sidecar 的目标语言由 host 按视频逐个解析（合集系列字幕语言 >
            // 字幕工作台默认语言 > 视频语言 > 刮削原语言 > 默认内容语言），不再全库固定日语。
            videoSubtitleExplicitLanguage: () => _prefs.jimakuDefaultLanguage,
            videoDefaultContentLanguage: () => _context.defaultContentLanguage,
            // client→host 视频上传（syncVideoFiles 开关驱动）：落 <documents>/remote_videos
            // （与 client 下载远端视频落点一致，AppPaths.remoteVideosDirectory 同目录）。
            videoCoversDirectory: VideoStorage.coversDir,
            uploadedVideoRoot: Directory(
              EngineStorageArea.remoteVideos.slashJoinedPathUnder(
                _context.appDirectory.path,
              ),
            ),
            // 上传视频封面 best-effort 抽帧（桌面 ffmpeg；移动端无则留空占位）。
            videoCoverExtractor:
                ({required String videoPath, required String bookUid}) =>
                    extractVideoCover(videoPath: videoPath, bookUid: bookUid),
            // 对端「从所有设备删除」：只按内容身份删（HBK-AUDIT-022），不存在则幂等跳过。
            removeLocalAudioEntry: (String contentId) async {
              if (await _localAudio.removeByContentId(contentId) > 0) {
                notifyListeners();
              }
            },
          ).modules,
        ),
      ),
    ),
  );

  /// 自动同步（关书后 / app 启动）拿到报告后，若有冲突则弹解决对话框。
  /// fire-and-forget：present 是 barrier 对话框，不阻塞调用方；异常兜住并记日志，
  /// 不让它逃成未捕获 async error。签名与 [SyncReportCallback] typedef 完全一致，
  /// 故两处自动同步入口可直接传方法引用，无需再包 lambda。
  void presentAutoConflicts(SyncRunReport report, SyncRemote backend) {
    if (report.conflicts.isEmpty) return;
    syncConflictPrompter
        .present(
          navigatorKey: _context.navigatorKey,
          db: _context.database,
          backend: backend,
          conflicts: report.conflicts,
          source: ConflictSource.auto,
          inBook: _context.isMediaOpen,
        )
        .catchError((Object e, StackTrace s) {
          debugPrint('[sync] auto conflict prompt failed: $e');
        });
  }

  /// 同步报告产出后的统一 UI 回调（onReport）：并列触发**冲突弹窗**与**删除传播确认
  /// 弹窗**。两者独立（无冲突时仍可能有删除候选，反之亦然），故不能嵌套在
  /// [presentAutoConflicts] 的 early-return 之内。签名与 [SyncReportCallback] 一致。
  void presentSyncPrompts(SyncRunReport report, SyncRemote backend) {
    presentAutoConflicts(report, backend);
    presentDeletionCandidates(report, backend);
  }

  /// 同步消费到「远端已删 ∧ 本地在库」候选后，弹逐条确认框让用户选是否本地也删。
  /// fire-and-forget（present 是 barrier 对话框，不阻塞）；解析 itemKey→展示标题后交
  /// [DeletionPromptPrompter]。删除应用与基线推进在 prompter 内完成。
  void presentDeletionCandidates(SyncRunReport report, SyncRemote backend) {
    if (report.deletionCandidates.isEmpty) return;
    _presentDeletionCandidatesAsync(report).catchError((
      Object e,
      StackTrace s,
    ) {
      debugPrint('[sync] deletion prompt failed: $e');
    });
  }

  Future<void> _presentDeletionCandidatesAsync(SyncRunReport report) async {
    final List<DeletionCandidateView> views = await _resolveDeletionViews(
      report.deletionCandidates,
    );
    if (views.isEmpty) return;
    await syncDeletionPrompter.present(
      navigatorKey: _context.navigatorKey,
      db: _context.database,
      views: views,
      highWaterMsByScope: report.deletionTombstonesHighWaterMsByScope,
      reviews: report.deletionReviews,
      applyDeletions: _applyConfirmedDeletions,
      source: ConflictSource.auto,
      inBook: _context.isMediaOpen,
    );
  }

  /// itemKey（bookKey/bookUid/displayName，用户看不懂）→ 展示标题（书名/视频名）。
  /// 查不到标题时退回 itemKey（绝不因缺标题吞掉候选）。
  Future<List<DeletionCandidateView>> _resolveDeletionViews(
    List<DeletionPropagationCandidate> candidates,
  ) async {
    final Map<String, String> bookTitles = <String, String>{
      for (final EpubBookMeta r in await _context.database.getEpubBookMetas())
        r.bookKey: r.title,
    };
    final Map<String, String> videoTitles = <String, String>{
      for (final VideoBookRow r in await _context.database.allVideoBooks())
        r.bookUid: r.title,
    };
    // 纯字幕书（standalone SRT）：itemKey 是 uid，展示其 title（TODO-2470 死角①）。
    final Map<String, String> srtTitles = <String, String>{
      for (final SrtBookRow r in await _context.database.getAllSrtBooks())
        r.uid: r.title,
    };
    // 音乐曲目：itemKey 是内容派生的 track_uid，展示曲名。
    final Map<String, String> musicTitles = <String, String>{
      for (final MusicTrackRow r in await _context.database.listMusicTracks())
        r.trackUid: r.title,
    };
    // 本地音频库：itemKey 是内容身份（HBK-AUDIT-022），展示本机这份库的显示名。
    final Map<String, String> localAudioTitles = <String, String>{};
    for (final LocalAudioDbEntry e in _localAudio.entries) {
      final String? id = await resolveLocalAudioContentId(e);
      if (id != null) localAudioTitles.putIfAbsent(id, () => e.displayName);
    }
    // 收藏句：itemKey 是内容键（用户看不懂），从本地在库收藏句解析回句子文本展示。
    // deleteLocal 候选必是本地仍在库者，映射通常命中；查不到退回 itemKey。
    final Map<String, String> favSentenceTexts = <String, String>{
      for (final FavoriteSentence s in await FavoriteSentenceRepository(
        _context.database,
      ).getAll())
        FavoriteSentenceRepository.itemKeyOf(s): s.text,
    };
    return <DeletionCandidateView>[
      for (final DeletionPropagationCandidate c in candidates)
        DeletionCandidateView(
          candidate: c,
          // 命名统一 Phase 3.4：墓碑 mediaType 经 [SyncTombstoneKind.tryParse]
          // 显式解析（未知种类 → null → 原样展示 itemKey，透传语义不变）。
          title: switch (SyncTombstoneKind.tryParse(c.mediaType)) {
            // 有声书与其 epub 共享 bookKey，借书名；查不到退回 itemKey。
            SyncTombstoneKind.book ||
            SyncTombstoneKind.audiobook => bookTitles[c.itemKey] ?? c.itemKey,
            SyncTombstoneKind.video => videoTitles[c.itemKey] ?? c.itemKey,
            SyncTombstoneKind.srtbook => srtTitles[c.itemKey] ?? c.itemKey,
            // 收藏词：itemKey 是 NUL 连接键，展示其中的 expression（词本身）。
            SyncTombstoneKind.favoriteword =>
              parseFavoriteWordItemKey(c.itemKey)?.expression ?? c.itemKey,
            SyncTombstoneKind.favoritesentence =>
              favSentenceTexts[c.itemKey] ?? c.itemKey,
            SyncTombstoneKind.music => musicTitles[c.itemKey] ?? c.itemKey,
            // localaudio：itemKey 是内容身份，展示本机这份库的显示名。
            SyncTombstoneKind.localaudio =>
              localAudioTitles[c.itemKey] ?? c.itemKey,
            // null = 未知种类原样展示。浏览器历史 / 书签只经聚合快照传播、不进
            // 确认清单，到不了这里，兜底原样展示。
            SyncTombstoneKind.webhistory ||
            SyncTombstoneKind.webbookmark ||
            null => c.itemKey,
          },
        ),
    ];
  }

  /// 应用用户确认的删除：逐条按 mediaType 删本地（[DeleteScope.keepLocalOnly] /
  /// propagateDeletion:false——绝不回写墓碑造成传播循环）。删完刷新书架/视频列表。
  Future<void> _applyConfirmedDeletions(
    List<DeletionPropagationCandidate> confirmed,
  ) async {
    bool deletedVideoBook = false;
    // 书逐本不回收数据库空间，整批结束后回收一次（与视频同一纪律）。
    bool deletedBook = false;
    for (final DeletionPropagationCandidate c in confirmed) {
      try {
        // 命名统一 Phase 3.4：墓碑 mediaType 经 [SyncTombstoneKind.tryParse]
        // 显式解析后穷尽 switch（加种类时编译器强制补分支）；未知种类 → null
        // 分支，跳过但留痕（语义与旧 default 一致）。
        switch (SyncTombstoneKind.tryParse(c.mediaType)) {
          case SyncTombstoneKind.book:
            final DeleteBookResult result = await ReaderFushiSource.instance
                .deleteBook(
                  db: _context.database,
                  bookKey: c.itemKey,
                  thumbnailsDirectory: _context.thumbnailsDirectory,
                  scope: DeleteScope.keepLocalOnly,
                  compactDatabase: false,
                );
            deletedBook = deletedBook || result.deleted;
          case SyncTombstoneKind.video:
            final bool deleted = await VideoBookRepository(_context.database)
                .deleteVideoBookAndReclaimAssets(
                  c.itemKey,
                  scope: DeleteScope.keepLocalOnly,
                  compactDatabase: false,
                  // 用户在别的设备上删了、在这里又确认过：本机来源扫描不再加回来。
                  dismissFromSources: true,
                );
            deletedVideoBook = deletedVideoBook || deleted;
          case SyncTombstoneKind.audiobook:
            // itemKey 是 wire 身份（= progress_key）：换算成单一身份后按身份删，与互联
            // host 消费同一条墓碑落成同一个终态。
            final AudiobookIdentityRows? rows =
                await loadAudiobookIdentityRowsByWireIdentity(
                  _context.database,
                  c.itemKey,
                );
            if (rows != null) {
              await AudiobookRepository(
                _context.database,
              ).deleteAudiobookIdentity(
                rows.identity.audiobookId,
                propagateDeletion: false,
              );
            }
          case SyncTombstoneKind.srtbook:
            // 纯字幕书：itemKey = srt_books.uid。propagateDeletion 默认 false——
            // 消费远端删除标记时绝不回写墓碑，否则形成传播循环。
            await SrtBookRepository(_context.database).delete(c.itemKey);
          case SyncTombstoneKind.localaudio:
            // 按内容身份找到本地音频源并移除（HBK-AUDIT-022；不回写墓碑：
            // keepLocalOnly 语义）。旧版本按显示名写的墓碑不是身份，不删。
            await _localAudio.removeByContentId(c.itemKey);
          case SyncTombstoneKind.favoriteword:
            // 解析 itemKey → 取消收藏。removeFavoriteWord 默认 propagateDeletion=true：
            // 本设备也需 favoriteword 墓碑抑制第三设备快照的并集复活（幂等，与源墓碑同键）。
            final parsed = parseFavoriteWordItemKey(c.itemKey);
            if (parsed != null) {
              await _context.database.removeFavoriteWord(
                expression: parsed.expression,
                reading: parsed.reading,
                sourceType: parsed.sourceType,
              );
            }
          case SyncTombstoneKind.favoritesentence:
            // 按内容键取消收藏。默认写墓碑（本设备也需抑制第三设备并集复活，与源墓碑同键）。
            await FavoriteSentenceRepository(
              _context.database,
            ).removeByItemKey(c.itemKey);
          case SyncTombstoneKind.webhistory:
          case SyncTombstoneKind.webbookmark:
            // v128 浏览器历史 / 书签的删除只经聚合快照仲裁落地，从不产生删除确认候选
            // （[SyncTombstoneKind.propagatesViaAggregateSnapshotOnly]）；万一出现也不在此删。
            debugPrint(
              '[sync] skip snapshot-only deletion ${c.mediaType}/${c.itemKey}',
            );
          case SyncTombstoneKind.music:
            // 音乐曲目：软删（与重扫发现文件消失同一语义），不回写墓碑。
            await _context.database.softDeleteMusicTrack(
              c.itemKey,
              deletedAt: DateTime.now().millisecondsSinceEpoch,
            );
          case null:
            // 未知类型：跳过，但留痕——用户确认了删除、这里静默吞掉会造成
            // 「以为删了实际没删」且无从排查（mediaType 审计 2026-07-25）。
            debugPrint(
              '[sync] skip deletion of unknown mediaType ${c.mediaType}/${c.itemKey}',
            );
        }
      } on Exception catch (e) {
        debugPrint('[sync] apply deletion ${c.mediaType}/${c.itemKey}: $e');
      }
    }
    if (deletedBook) {
      await ReaderFushiSource.compactAfterBookDeleteBestEffort(
        _context.database,
      );
    }
    if (deletedVideoBook) {
      await VideoBookRepository(
        _context.database,
      ).compactAfterVideoDeleteBestEffort();
    }
    // 删完刷新受影响的本地库缓存/书架（书 + 视频 + 有声书都可能变）。
    ReaderMediaType.instance.refreshTab();
    notifyListeners();
  }

  /// Refresh app-owned caches and visible home tabs after a sync run imports
  /// content into this device. Without this, pulled books/dictionaries/audio can
  /// be in Drift/on disk but stay invisible until a later rebuild or restart.
  Future<void> refreshAfterSyncRun(SyncRunReport report) async {
    if (!report.needsLocalLibraryRefresh) return;

    if (report.serviceConfigsImported > 0) {
      await _prefs.refreshFromDb(PrefsSnapshotCause.settingsImport);
      // 导入的服务配置不是「静态设置」，它们是 provider runtime 的构造入参：
      // Jimaku / OpenSubtitles / Torznab / TMDB 的 client 在
      // [prepareVideoDownloadProviders] 里按当时的 key 一次性建好，key 为空的
      // provider 干脆不进 registry。不重建 runtime，互联搬过来的字幕/索引器
      // 凭据要等到下次冷启动才生效（用户视角＝「同步了但还是搜不到字幕」）。
      await _downloadCenter.reloadVideoDownloadPipelineRuntime();
      // 追番令牌可能换人：设置页与首页的状态行监听 statusRevision，不 bump 就
      // 一直显示导入前的账号/未连接。
      _context.notifyMediaTrackingStatusChanged();
    }

    // 来源共享收下的服务器来源同样落在偏好里（OPDS / AList / Kavita / OpenSubsonic 清单），
    // 读的是偏好缓存；插件管理器自己发变更事件，不需要这里管。
    if ((report.settingsImported > 0 || report.sourcesShared > 0) &&
        report.serviceConfigsImported == 0) {
      // 「同步设置」（AWp-0BtDDv）写进了别的设备的设置：偏好缓存、各媒体源设置、
      // 主题、快捷键都要从 DB 重读，否则要等下次冷启动才生效。
      await _prefs.refreshFromDb(PrefsSnapshotCause.settingsImport);
      notifyListeners();
    }

    if (report.dictionariesImported > 0) {
      // BUG-2752：同步导入直接写 dictionary_metadata，内存缓存不知道新词典；
      // 必须从 DB 整表重载再重建引擎。此前先 clearDictionariesCache() 再按
      // （已空的）缓存重建，引擎被装成空集合——本地词典全部「消失」直到重启。
      await _context.reloadDictionariesFromDb();
      _context.dictionaryMenuNotifier.notifyListeners();
    }

    if (report.booksImported > 0 ||
        report.booksRecovered > 0 ||
        report.audiobooksImported > 0 ||
        report.localBookProgressPulled > 0 ||
        report.bookFinishMarksApplied > 0 ||
        report.collectionsUpdated > 0) {
      // 合集专属同步（仅 collectionsUpdated>0、无书内容导入）也必须刷新书架 tab：
      // 否则后台把合集成员落库后，书架非响应式的 _shelfMapsFuture 永不重载，合集
      // 不成组（书架合集不渲染，直到重启 app）。refreshTab 触发本 tab 的
      // tabRefreshNotifier，ReaderFushiHistoryPage 监听后重载合集折叠映射。
      ReaderMediaType.instance.refreshTab();
    }

    if (report.localAudioImported > 0) {
      DictionaryMediaType.instance.refreshTab();
    }

    notifyListeners();
  }

  /// `/api/jobs` ASR / 字幕任务的 `videoId`（+ 播放列表集下标 [episodeIndex]）→ 本机
  /// 视频文件（host 库）。按集取文件与播放端点同一判据（[videoBookEpisodePath]）。
  Future<String?> _resolveHostVideoPath(
    String videoId, {
    int episodeIndex = 0,
  }) async {
    final VideoBookRow? row = await VideoBookRepository(
      _context.database,
    ).getByBookUid(videoId);
    if (row == null) return null;
    final String? path = videoBookEpisodePath(
      videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
      playlistJson: row.playlistJson,
      episodeIndex: episodeIndex,
    );
    if (path == null) return null;
    // ASR 要本机读得到媒体（网络流 / .strm 没有）；DVD title 经 dvdvideo demuxer 读。
    return await hasLocalMediaFile(path) ? path : null;
  }

  /// `/api/jobs` 字幕任务的 (`videoId`, `discTitle`) → 那一行所在蓝光盘上那条 title 的
  /// 成员路径（远端原盘会话里库中没有行的 title）。判据是 [videoBookDiscTitlePath]，
  /// 与 fushi_server 同一份。
  Future<String?> _resolveHostDiscTitlePath(
    String videoId,
    String discTitle,
  ) async {
    final VideoBookRow? row = await VideoBookRepository(
      _context.database,
    ).getByBookUid(videoId);
    if (row == null) return null;
    final String? path = videoBookDiscTitlePath(
      videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
      discTitle: discTitle,
    );
    if (path == null) return null;
    return await hasLocalMediaFile(path) ? path : null;
  }

  // 下载远程发音源字节（Forvo / jpod / 远端查词解析出的 http(s) URL）用的 keep-alive
  // client：app 的普通出站 client（代理裁决与其余流量同一份）。互联请求不经它——
  // 查词 / 制卡 / 词典目录走互联通道，明文连接由通道层的共享 client 复用（TODO-744）。
  // 进程级常驻：随 [_context.processLifetime] 收尾（dispose 里不再手写 close）。
  late final OwnedSlot<http.Client> _remoteAudioHttpClientSlot =
      OwnedSlot<http.Client>(
        'remoteAudioHttpClient',
        (http.Client client) => client.close(),
      );
  http.Client get _remoteAudioClient => _remoteAudioHttpClientSlot.obtain(
    _context.processLifetime,
    () => createAppHttpIoClient(connectionTimeout: kInterconnectConnectTimeout),
  );

  @override
  FushiRemoteLookupService createRemoteLookupService() {
    return _HostRemoteLookupService(this);
  }

  @override
  FushiRemoteMiningService createRemoteMiningService() {
    return _HostRemoteLookupService(this);
  }

  /// 游戏串流主机侧制卡适配器：游戏工作台「开始串流」与接收端远程启动共用这一份，
  /// 两个入口读同一组 gal 制卡偏好。
  ///
  /// 串流卡是替接收端制的，与互联转发 / 浏览器扩展同走 [hostMiningAnkiRepository]：
  /// 遵守本机挖词目标（目标是 Fushi 复习时落复习）。曾直接用裸 Anki 后端，挖词目标
  /// 是复习、又没配 Anki 牌组的主机上每张串流卡都失败。
  FushiGameStreamMiningAdapter createGameStreamMiningAdapter() {
    return FushiGameStreamMiningAdapter(
      repository: () => _context.hostMiningAnkiRepository,
      compression: () => MiningMediaCompression.resolve(
        imageTier: _prefs.miningImageQuality,
        audioTier: _prefs.miningAudioQuality,
        audioFormat: _prefs.miningAudioFormat,
        format: _prefs.galMiningAnimatedFormat,
      ),
      imageMode: _prefs.galMiningImageMode,
      animatedFormat: _prefs.galMiningAnimatedFormat,
      stillFormat: _prefs.galMiningStillFormat,
      // 每张卡现读：全局改了 / 换了游戏，下一张串流卡就跟着走（含本游戏覆盖）。
      miningSettings: () => _context.galMiningSettingsForGame(
        GalHookSessionController.instance.activityGameKey,
      ),
      addTitleTag: () => _prefs.autoAddBookNameToTags,
    );
  }

  /// Windows 主机：把游戏库挂到互联串流服务上，已配对的接收端才能「从库里启动并串流」。
  /// 是否真的允许远程启动由 [PreferencesRepository.gameStreamRemoteLaunchEnabled]
  /// 每次请求实时判定（默认关）。
  void configureGameStreamLibrary() {
    if (!Platform.isWindows) return;
    final FushiGameStreamLibraryHost library = FushiGameStreamLibraryHost(
      loadGames: () => _context.galgameRepo.load(),
      isLaunchEnabled: () => _prefs.gameStreamRemoteLaunchEnabled,
      service: () => syncServerController.gameStreamService,
      startStream: syncServerController.startLaunchedGameStream,
    );
    syncServerController.configureGameStreamLibrary(
      library,
      miningFactory: createGameStreamMiningAdapter,
      // 串流查词的语言归 host：每次开串流按这场会话的游戏条目登记。
      onStreamStarting: ({String? gameId}) async =>
          _context.enterGameLookupLanguage(
            await library.streamGameLanguage(gameId: gameId),
          ),
    );
  }

  @override
  FushiRemoteHistoryService createRemoteHistoryService() {
    return _HostRemoteLookupService(this);
  }

  /// 构造互联「制卡到服务端」的客户端发送器（供 [ankiRepositoryProvider] 在开关开启时包装
  /// [RemoteMiningAnkiRepository]）。复用与远程查词同一 keep-alive http client + 同一配对目标
  /// （enabled 的 FushiClientUrls），明文 http 候选走复用连接、https 带指纹候选走钉扎 client。
  ///
  /// 卡落到主机的哪里（§4.8）：每台主机按用户的「保存到」，没选过 = 主机默认（带上本机此刻制卡落的那份
  /// 复习库的 uid：组合阶段 4 起是共享库 / 激活组合拆出的独立库，两边同步的是同一个集合 uid）。主机说所选的它没有时，这台主机的「保存到」退回主机默认，再交给 [onTargetUnavailable] 提示。
  FushiRemoteMiningClient createRemoteMiningClient({
    void Function(RemoteMiningTarget? landed)? onTargetUnavailable,
  }) {
    return FushiRemoteMiningClient(
      repo: SyncRepository(_context.database),
      activeProfileUid: () => resolveSrsLibraryUid(_context.database),
      chosenTarget: (String hostId) => _prefs.mineToServerTargets[hostId],
      onTargetUnavailable: (String hostId, RemoteMiningTarget? landed) {
        if (_prefs.mineToServerTargets[hostId] == null) return;
        unawaited(_prefs.setMineToServerTarget(hostId, null));
        onTargetUnavailable?.call(landed);
      },
    );
  }

  /// 反馈 biLEesNqWb：按 [view]（某个**非激活**配置的只读设置视图）处理一次浏览器扩展
  /// 请求的服务组。查词 / 制卡 / 查重 / 单词音频 / 在 Anki 中打开，以及随查词响应下发的
  /// 弹窗设置（主题 / 列数 / 字号 / 尺寸 / 自动朗读 / 统一样式 / 词典 CSS 与字体 / 音频源）
  /// 全部从 [view] 读；App 的激活配置、全局偏好与缓存里 App 自己的条目一概不动。
  ExtensionRequestServices extensionRequestServicesForView(
    ProfileSettingsView view,
  ) {
    final _HostRemoteLookupService service = _HostRemoteLookupService(
      this,
      view,
    );
    return ExtensionRequestServices(
      lookup: service,
      mining: service,
      themeColorsProvider: (String? colorScheme) => _browserExtension
          .browserExtensionThemeColorsForView(view, colorScheme),
      audioSourcesProvider: () => lookupWordAudioEntries(
        enabledSources: _context.enabledAudioSourcesFrom(
          _context
              .audioSourceConfigsFrom(view.prefs.audioSourceConfigs)
              .where((AudioSourceConfig source) => source.enabled)
              .toList(growable: false),
          view.prefs.audioSources,
        ),
        prefs: view.prefs,
        lookupLanguage: _context.effectiveLookupLanguage(prefs: view.prefs),
      ),
      autoReadOnLookupProvider: () =>
          ReaderFushiSource.instance.autoReadOnLookupIn(view.prefsMap),
      dictionaryUnifiedStyleProvider: () => view.prefs.dictionaryUnifiedStyle,
      popupDictionaryCssProvider: () =>
          _browserExtension.browserExtensionPopupDictionaryCssForView(view),
      srsApiProvider: () => extensionSrsApiForView(view),
    );
  }

  /// 浏览器扩展所选的非激活配置启用过的词典字体路径（规范化）。扩展按路径取字体字节
  /// （`/api/extension/fonts/dictionary`）时，白名单在 App 当前配置的字体之外也认它们。
  final Set<String> extensionProfileViewDictionaryFontPaths = <String>{};

  /// 按 [view] 替浏览器扩展制卡 / 查重 / 在 Anki 中打开用的仓库：同一个本机 Anki 后端，
  /// 设置（牌组 / 笔记类型 / 字段映射 / 标签 / 查重范围 / 例句 TTS / 响度）读 [view] 的只读存储。
  ///
  /// 与 [hostMiningAnkiRepository] 一样不套待发队列（扩展自己有队列），并走媒体制备（例句 TTS
  /// 兜底 + 响度统一）。[view] 的挖词目标是 Fushi 复习（且复习模块开着，模块开关是整台设备的）时，
  /// 与 `hostMiningAnkiRepositoryProvider` 同形地包一层 [SrsMiningAnkiRepository]：制卡 / 查重 /
  /// 同词反查 / 在复习里打开都走**那份配置**的复习副本（[extensionSrsMinerForView]），不碰 App
  /// 激活配置的复习、也不改发 Anki。
  BaseAnkiRepository hostMiningRepositoryForView(ProfileSettingsView view) =>
      _hostMiningChainForView(
        view,
        _context.hostMiningDestinationForView(view),
      );

  /// 按 [view] 落已配对设备转发卡（`/api/mine/forward`）用的仓库：跳过媒体制备。
  BaseAnkiRepository forwardedMiningRepositoryForView(
    ProfileSettingsView view,
  ) => _hostMiningChainForView(
    view,
    _context.hostMiningDestinationForView(view),
    role: MiningChainRole.forwarded,
  );

  /// 不论 [view] 自己的挖词目标，落进它那份配置复习副本的仓库（Anki 设置同样读 [view]）。
  BaseAnkiRepository _reviewMiningRepositoryForView(
    ProfileSettingsView view, {
    required MiningChainRole role,
  }) => _hostMiningChainForView(view, const ReviewDestination(), role: role);

  /// 主机侧媒体制备依赖（响度统一 + 例句 TTS 兜底）：按 [view] 或激活配置读偏好、默认内容语言
  /// 与词典源语言，不叠主机主窗口当前打开的作品会话。
  MiningLayerDeps _hostMiningLayerDeps({
    ProfileSettingsView? view,
    ReviewLayerDeps? review,
  }) => MiningLayerDeps(
    audioPolicy: () {
      final PreferencesRepository prefs = view?.prefs ?? _prefs;
      MiningAudioPolicy read() => MiningAudioPolicy(
        target: prefs.miningTargetLufs,
        format: prefs.miningAudioFormat,
        tier: prefs.miningAudioQuality,
      );
      return view == null ? prefs.withoutWorkScope(read) : read();
    },
    sentenceTts: MiningSentenceTtsDeps(
      synthesizer: () {
        if (view != null) {
          return miningSentenceTtsSynthesizer(
            prefs: view.prefs,
            contentLanguage: resolveContentLanguage(
              globalDefault: view.prefs.defaultContentLanguage,
            ),
            dictionaryLanguages: () => <String?>[
              for (final Dictionary d in view.dictionaries)
                d.effectiveSourceLanguage,
            ],
          );
        }
        return _prefs.withoutWorkScope(
          () => miningSentenceTtsSynthesizer(
            prefs: _prefs,
            contentLanguage: resolveContentLanguage(
              globalDefault: _prefs.defaultContentLanguage,
            ),
            dictionaryLanguages: () => <String?>[
              for (final Dictionary d in _dictRepo.dictionaries)
                d.effectiveSourceLanguage,
            ],
          ),
        );
      },
      reportFailure:
          (WordAudioUnavailable e, StackTrace st, {required bool notify}) =>
              ErrorLogService.instance.log('MiningSentenceTts', e, st),
    ),
    review: review,
  );

  /// 按 [view] 替对端制卡的链（与 `hostMiningAnkiRepositoryProvider` 同一个 [buildMiningChain]）：
  /// Anki 设置与例句 TTS / 响度读 [view]，复习层落 [view] 那份配置的复习副本。
  BaseAnkiRepository _hostMiningChainForView(
    ProfileSettingsView view,
    MiningDestination destination, {
    MiningChainRole role = MiningChainRole.host,
  }) => buildMiningChain(
    destination: destination,
    role: role,
    localBackend: _context.platformServices.createAnkiRepository(
      settingsStore: view.ankiSettingsStore,
    ),
    deps: _hostMiningLayerDeps(
      view: view,
      review: ReviewLayerDeps(
        miner: () => extensionSrsMinerForView(view),
        openNote: (String noteId) => extensionSrsOpenNote(view, noteId),
        writer: _context.srsNoteWriter,
      ),
    ),
  );

  /// 互联主机的「保存到」（§4.8）：手机挑本机的 Anki 牌组 / 各配置的复习与牌组。见
  /// [HostRemoteMiningTargets]。
  late final HostRemoteMiningTargets hostRemoteMiningTargets =
      HostRemoteMiningTargets(
        defaultKind: () => _context.hostMiningDestination.landsInLocalReview
            ? kRemoteMiningKindReview
            : kRemoteMiningKindAnki,
        defaultRepository: ({required bool prepared}) => prepared
            ? _context.forwardedMiningAnkiRepository
            : _context.hostMiningAnkiRepository,
        ankiRepository: ({required bool prepared}) => buildMiningChain(
          destination: const AnkiDestination(),
          role: prepared ? MiningChainRole.forwarded : MiningChainRole.host,
          localBackend: _context.platformServices.createAnkiRepository(),
          deps: _hostMiningLayerDeps(),
        ),
        reviewCatalog: _hostReviewMiningCatalog,
        reviewRepository: _hostReviewMiningRepository,
        reviewMiner: _hostReviewMiningMiner,
        toResult: remoteMineResultFromOutcome,
      );

  /// 本机复习此刻能落到的复习库：组合模型下 = 共享库 + 各组合拆出的独立库（组合阶段 4，名字写
  /// 「共享复习库」/ 组合名）；共享库还没定（迁移待定）时照旧 = 激活配置 + srs.db 里已有复习数据的其它
  /// 配置。复习模块关着 / 未装配时 null。
  Future<HostReviewMiningCatalog?> _hostReviewMiningCatalog() async {
    final SrsProfileStores Function()? reader = _context.srsProfileStoresReader;
    if (reader == null || !_context.moduleVisibility.isEnabled(ModuleId.srs)) {
      return null;
    }
    final SrsProfileStores stores = reader();
    final FushiDatabase db = _context.database;
    final String active = await resolveSrsLibraryUid(db);
    if (active.isEmpty) return null;
    final ComboSrsLibraries libraries = await loadComboSrsLibraries(db);
    final List<ProfileRow> rows = await db.getAllProfiles();
    final Map<int, String> names = <int, String>{
      for (final ProfileRow r in rows) r.id: r.name,
    };
    final List<HostReviewMiningProfile> profiles = <HostReviewMiningProfile>[];
    if (libraries.decided) {
      for (final ComboSrsLibrary l in libraries.libraries) {
        profiles.add(
          HostReviewMiningProfile(
            uid: l.uid,
            name: l.shared
                ? t.srs_library_shared
                : names[l.ownerProfileId] ?? l.uid,
          ),
        );
      }
    } else {
      for (final ({int profileId, String uid}) l
          in await undecidedProfileSrsLibraries(db)) {
        if (l.uid == active || await stores.hasReviewData(l.uid)) {
          profiles.add(
            HostReviewMiningProfile(
              uid: l.uid,
              name: names[l.profileId] ?? l.uid,
            ),
          );
        }
      }
    }
    return HostReviewMiningCatalog(activeProfile: active, profiles: profiles);
  }

  /// 落进复习库 [libraryUid] 时读哪份配置的设置（复习落点 / 日界）；是激活配置的库 / 找不到时 null。
  /// 独立库读拆出它的组合；共享库读默认组合；共享库还没定时按旧语义找 uid 相同的那份配置。
  Future<ProfileSettingsView?> _hostProfileViewForUid(String libraryUid) async {
    final FushiDatabase db = _context.database;
    final int activeId = await db.resolveActiveProfileId();
    final ComboSrsLibraries libraries = await loadComboSrsLibraries(db);
    int? owner;
    if (libraries.decided) {
      for (final ComboSrsLibrary l in libraries.libraries) {
        if (l.uid != libraryUid) continue;
        owner = l.shared ? libraries.defaultId : l.ownerProfileId;
        break;
      }
    } else {
      owner = await profileIdOfSrsLibrary(db, libraryUid);
    }
    if (owner == null || owner == activeId) return null;
    return _context.interconnectProfileRepository().loadSettingsView(owner);
  }

  /// 落进复习库 [profileUid] 的仓库：激活配置的库用激活配置的复习落点（不叠本机作品会话，与
  /// `hostMiningAnkiRepositoryProvider` 同口径）；别的库读它那份配置的设置视图。
  Future<BaseAnkiRepository?> _hostReviewMiningRepository(
    String profileUid, {
    required bool prepared,
  }) async {
    if (_context.srsProfileStoresReader == null) return null;
    final MiningChainRole role = prepared
        ? MiningChainRole.forwarded
        : MiningChainRole.host;
    if (profileUid == await resolveSrsLibraryUid(_context.database)) {
      return buildMiningChain(
        destination: const ReviewDestination(),
        role: role,
        localBackend: _context.platformServices.createAnkiRepository(),
        deps: _hostMiningLayerDeps(
          review: ReviewLayerDeps(
            miner: () => _hostReviewMiningMiner(profileUid),
            openNote: (String noteId) async =>
                await SrsAppHost.current?.openNote(noteId) ?? false,
            writer: _context.srsNoteWriter,
          ),
        ),
      );
    }
    final ProfileSettingsView? view = await _hostProfileViewForUid(profileUid);
    return view == null
        ? null
        : _reviewMiningRepositoryForView(view, role: role);
  }

  /// [profileUid] 那份复习的制卡器（落点读那份配置的设置）。打不开时 null；库在换代途中原样抛出代际异常
  /// （[SrsMinerResolver] 的契约，BUG-5085：替对端制卡回带分类码的失败，而不是「复习不可用」）。
  Future<SrsMiner?> _hostReviewMiningMiner(String profileUid) async {
    final SrsProfileStores Function()? reader = _context.srsProfileStoresReader;
    if (reader == null) return null;
    try {
      if (profileUid == await resolveSrsLibraryUid(_context.database)) {
        return await reader().minerFor(
          profileUid: profileUid,
          destination: _context.hostSrsMiningDestination,
          fallbackRolloverHour: () => _prefs.statDayResetHour,
        );
      }
      final ProfileSettingsView? view = await _hostProfileViewForUid(
        profileUid,
      );
      return view == null ? null : await extensionSrsMinerForView(view);
    } on Exception catch (e, stack) {
      if (isSrsGenerationBlocked(e)) rethrow;
      ErrorLogService.instance.log('hostReviewMiningMiner', e, stack);
      return null;
    }
  }

  /// [view] 那份配置的复习制卡器：同一个 srs.db 句柄上那个配置 uid 的副本 + 它的媒体目录，
  /// 落点 / 日界读 [view]。复习不可用（模块关着 / 未注入）时为 null；打开失败留痕后同样为 null
  /// （制卡回「复习不可用」失败、查重回不重复——与激活配置的 `_readSrsMiner` 同一契约）。库在换代途中
  /// 原样抛出代际异常（[SrsMinerResolver] 的契约，BUG-5085）：制卡据它回「去复习页完成升级」。
  Future<SrsMiner?> extensionSrsMinerForView(ProfileSettingsView view) async {
    final SrsProfileStores Function()? reader = _context.srsProfileStoresReader;
    if (reader == null) return null;
    try {
      // 那份配置解析出的复习库（组合阶段 4：没拆 `srs.library` 的是共享库）。
      final String libraryUid = await resolveSrsLibraryUid(
        _context.database,
        baseProfileId: view.profileId,
      );
      if (libraryUid.isEmpty) return null;
      return await reader().minerFor(
        profileUid: libraryUid,
        destination: srsMiningDestinationIn(view.prefs),
        fallbackRolloverHour: () => view.prefs.statDayResetHour,
      );
    } on Exception catch (e, stack) {
      if (isSrsGenerationBlocked(e)) rethrow;
      ErrorLogService.instance.log('extensionSrsMinerForView', e, stack);
      return null;
    }
  }

  /// 打开笔记 / 词状态这类探测用的 [extensionSrsMinerForView]：库在换代途中与复习不可用同一个答案（null → 打不开 /
  /// 没有状态），与激活配置那条链的探测同口径（`SrsMiningAnkiRepository._probeMiner`）。
  Future<SrsMiner?> _extensionSrsMinerProbe(ProfileSettingsView view) async {
    try {
      return await extensionSrsMinerForView(view);
    } on Exception catch (e) {
      if (isSrsGenerationBlocked(e)) return null;
      rethrow;
    }
  }

  /// 在复习里打开 [view] 那份配置的笔记 [noteId]。
  Future<bool> extensionSrsOpenNote(
    ProfileSettingsView view,
    String noteId,
  ) async {
    final Future<bool> Function(SrsMiner, String)? open =
        _context.srsProfileNoteOpener;
    if (open == null) return false;
    final SrsMiner? miner = await _extensionSrsMinerProbe(view);
    return miner != null && await open(miner, noteId);
  }

  /// 浏览器扩展复习标记（`/api/srs/*`）按 [view] 那份配置的复习处理：词状态读它的副本，点标记
  /// 打开它的笔记。复习模块关着时为 null（端点 404，与激活配置同一判据：[SrsAppHost.current]）。
  SrsExtensionApi? extensionSrsApiForView(ProfileSettingsView view) {
    if (SrsAppHost.current == null) return null;
    return SrsAppHost(
      readStore: () async => (await _extensionSrsMinerProbe(view))?.store,
      openNote: (String noteId) => extensionSrsOpenNote(view, noteId),
      // 扩展不经这个入口打开浏览页。
      openBrowse: () async => false,
    );
  }

  /// 收掉建过的常驻件：服务端（先停再销毁，stop 对并发调用幂等）与手机遥控宿主。没建过的不为
  /// 销毁而构造。
  @override
  void dispose() {
    final FushiSyncServerController? controller = _syncServerController;
    if (controller != null) {
      // BUG-1573：dispose() 自己拆掉广播 / server / LAN 发现浏览器，并在 `_disposed` 后把
      // notifyListeners 变成 no-op；这里先投递 stop 只是让关停在 dispose 之前就开始。
      unawaited(controller.stop());
      controller.dispose();
    }
    final VideoRemoteHost? remote = _videoRemoteHost;
    if (remote != null) unawaited(remote.dispose());
    super.dispose();
  }
}
