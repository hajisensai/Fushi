/// `process_local_id_guard_test.dart` 的登记：扫描面里命中判据、但不是「进程内发的
/// 对外 id」的东西，逐个写明它的来源 / 用途。登记是棘轮——不再命中的条目会红，改掉
/// 代码时顺手删。路径相对 `fushi/`。
library;

/// 操作层的 id 字段（键：`<文件>#<类名>.<字段名>`）：id 从哪来。
const Map<String, String> processLocalIdGuardIdSources = <String, String>{
  'lib/src/ops/tts_cast_submission.dart#TtsCueRow.id':
      'audio file index + cue start + sentence index of the subtitle',
  'lib/src/ops/ctl_tts_studio_routes.dart#TtsStudioOpsDeps.activePresetId':
      'persisted voice preset id (callback into the preset store)',
  'lib/src/ops/tts_cast_submission.dart#TtsCastSentences.byId':
      '<section>:<offset> of the sentence in the book text',
  // AI 下载会话的 id：引擎会话表 HostAssistantSessions 发的随机 id。
  'lib/src/ops/ctl_ai_download_session.dart#CtlAiDownloadSessionInfo.id':
      'random session id issued by HostAssistantSessions',
  // 正在补录的台词行：hook 会话里那一行台词自己的 id，不是这里发的。
  'lib/src/ops/ctl_game_routes.dart#GameCtlSessionSnapshot.recapturingLineId':
      'line id owned by the galgame hook session',
  // 条目键里的 bookKey / bookUid（数据库里的条目身份）。
  'lib/src/ops/ctl_library_entries.dart#LibraryCtlKey.id':
      'persistent library entry key (bookKey / bookUid)',
  // 演出稿里那一句的 id（落盘的稿子里的）。
  'lib/src/ops/ctl_tts_batch.dart#_ReplaceCheck.lineId':
      'line id stored in the persisted manga script',
  // 当前档案的 id：`GET /api/admin/profiles` 回包里的数据库主键。
  'lib/src/ops/op_descriptions_settings_more.dart#_ProfileList.activeId':
      'database primary key of the active profile',
  'lib/src/ops/ctl_video_support.dart#CtlVideoCollectionWorkId.collectionId':
      'database primary key',
  'lib/src/ops/ctl_video_support.dart#CtlVideoSourceTarget.sourceId':
      'database primary key',
  // 调用方给的作品 id 解析结果：书的 bookUid 或合集的数据库主键。
  'lib/src/ops/ctl_video_support.dart#CtlVideoWorkTarget.workId':
      'parsed caller-supplied work id (bookUid or collection primary key)',
  // 设置页目的地的枚举 id（代码里的固定清单）。
  'lib/src/ops/settings_index.dart#SettingsIndexEntry.destinationId':
      'static settings destination id',
  '../packages/fushi_server/lib/src/admin/admin_device_backups.dart#_Target.id':
      'persisted restore point id from the request path, validated by isScheduledRestorePointId',
  // 请求里带来的 BT 站点 id（找不到时带进异常）。
  '../packages/fushi_server/lib/src/admin/admin_api.dart#_BtSiteNotFound.id':
      'caller-supplied site id echoed in a not-found error',
  // 字幕来源的目录 id（代码里的固定清单）。
  '../packages/fushi_server/lib/src/admin/subtitle_provider_settings.dart#_Fields.id':
      'static subtitle provider catalog id',
  // 导入回执：新登记来源的 media_sources 主键；转录任务 id 是持久化队列
  // （audiobook_transcribe_import_queue）里的任务 id，跨进程稳定。
  'lib/src/ops/ctl_library_entries.dart#LibraryCtlImportResult.sourceId':
      'media_sources row id (database primary key)',
  'lib/src/ops/ctl_library_entries.dart#LibraryCtlImportResult.jobId':
      'persisted transcribe import queue job id',
};

/// 按字符串 / 整数键的表（键：`<文件>#<类名 / 函数名>.<变量名>`，顶层变量只有变量
/// 名）：表的键从哪来。
const Map<String, String> processLocalIdGuardTableKeys = <String, String>{
  // 「先找现成字幕、再识别」的账本：键是调用方点名的视频（数据库里的 bookUid，前面带语言），
  // 不是进程内发号。
  '../packages/fushi_engine/lib/media/video/subtitle/subtitle_user_choices.dart#SubtitleSearchLedger._searched':
      'language + database bookUid named by the caller',
  '../packages/fushi_engine/lib/media/video/subtitle/subtitle_user_choices.dart#SubtitleSearchLedger._answers':
      'database bookUid named by the caller',
  // YouTube 在线视频元数据补取失败退避账本：键是数据库里的 bookUid，不是进程内发号（#6306）。
  '../packages/fushi_engine/lib/media/video/youtube_metadata_backfill.dart#YoutubeMetadataBackfill._failures':
      'per-video backoff table keyed by database bookUid (not a minted process-local id)',
  'lib/src/media/discovery/user_servers/jellyfin_book_servers.dart#JellyfinBookServers._answers':
      'media server source id (persisted server address + user id)',
  'lib/src/media/audiobook/visualizer/audiobook_lyric_timeline.dart#AudiobookSpeakerIndex._cueLines':
      'audio file index + cue start + cue text (ttsCueKey)',
  '../packages/fushi_engine/lib/media/torrent/anti_leech.dart#AntiLeechEngine._peers':
      'torrent infohash + peer IP',
  '../packages/fushi_server/lib/src/admin/word_audio_settings.dart#WordAudioSettingsUpdate.localEnabled':
      'local audio database path (from the settings request)',
  '../packages/fushi_server/lib/src/word_audio_host.dart#WordAudioOutboundLimiter._sent':
      'remote host name',
  '../packages/fushi_server/lib/src/word_audio_host.dart#ServerWordAudio._cache':
      'audio URL',
  '../packages/fushi_server/lib/src/word_audio_host.dart#_LookupSession._bytes':
      'reference used only inside one lookup, never returned to the caller',
  'lib/src/models/app_updates_host.dart#AppUpdatesHost.notificationHandlers':
      'static notification payload',
  'lib/src/pages/implementations/video_fushi_page.dart#_VideoFushiPageState._playbackPrefReaders':
      'static preference key',
  'lib/src/sync/cloud_dictionaries.dart#CloudDictionaries.editions':
      'dictionary title',
  'lib/src/sync/cloud_dictionaries.dart#CloudDictionaries._markers':
      'dictionary title',
  // 选角写回：编一次提交时的对照表，键来自书的正文与角色表。
  'lib/src/ops/tts_cast_submission.dart#TtsCastView.roster':
      'character name in the cast table',
  'lib/src/ops/tts_cast_submission.dart#TtsCastSentences.bySection':
      'EPUB spine section index',
  'lib/src/ops/tts_cast_submission.dart#TtsCastSentences.byId':
      '<section>:<offset> of the sentence in the book text',
  'lib/src/ops/ctl_srs_layout_routes.dart#_LayoutPlan.fieldDescriptions':
      'persistent note type field id',
  // 跳动数字：一个渲染对象里每个显示字符排好的字形，键就是那个字符。
  'lib/src/utils/components/fushi_counter_text.dart#_RenderCounter._glyphs':
      'single displayed character (glyph painter cache of one render object)',
  // 退出诊断：本进程正占着的活动标记文件，键是标记文件路径。
  'lib/src/diagnostics/previous_exit_log.dart#ActivityBreadcrumb._held':
      'breadcrumb file path',
  // 浏览页共用左栏的窄屏横条：每个来源条目的 GlobalKey，用来把选中项滚进视野。
  'lib/src/utils/components/browse_rail.dart#_RailStripState._keys':
      'rail item id supplied by the page (source id)',
  // 角色头像进出导出包：一次导出 / 导入里的对照表，键是书、图片名、包内卷标，不是发的号。
  'lib/src/media/audiobook/tts/cast/cast_avatar_package.dart#CastAvatarExport._origins':
      'bookKey of a volume not exported together',
  'lib/src/media/audiobook/tts/cast/cast_avatar_package.dart#CastAvatarImport._reactions':
      'image file name in the avatar directory',
  'lib/src/media/audiobook/tts/cast/cast_avatar_package.dart#CastAvatarImport._sources':
      'image file name in the avatar directory',
  'lib/src/media/audiobook/tts/cast/cast_avatar_package.dart#CastAvatarImport._volumes':
      'volume label written in the package manifest',
  // 词典翻阅的分类条：代码里写死的几类专门辞书（漢和 / 古語 / 発音 / 文法 …）的书名判据。
  'lib/src/pages/implementations/dict_browse/dict_browse_group.dart#DictBrowseGroups._kinds':
      'static dictionary category id',
  // 有声书增量包：键是「书 + 收端已有哪些文件」的 SHA-256，同样的请求永远同一个值，重启后
  // 也不会指到别的包上。
  '../packages/fushi_engine/lib/sync/audiobook_partial_package.dart#AudiobookPartialPlans._plans':
      'SHA-256 of the book identity and the requested file list',
  '../packages/fushi_engine/lib/sync/audiobook_partial_package.dart#_known':
      'absolute file path',
  // 归档前批量解析真实路径的结果：键是调用方给的磁盘路径归一后的文本（platformPathKey）。
  '../packages/fushi_engine/lib/storage/real_path_resolver.dart#RealPathResolver._identities':
      'normalized absolute file path (platformPathKey)',
  // 漫画识别时的页清单快照：键是页图在书内的相对路径。
  '../packages/fushi_engine/lib/ocr/manga_ocr_page_snapshot.dart#MangaPageSnapshot._pages':
      'page image path relative to the book directory',
  // 有声漫画换页号没做完的卷：键是 bookKey，内容是盘上那份日志。
  '../packages/fushi_engine/lib/tts/manga_audio/manga_audio_page_update.dart#MangaAudioPageUpdates._pending':
      'bookKey of the volume',
  // 同上，欠着换页的外部清单。
  '../packages/fushi_engine/lib/tts/manga_audio/manga_audio_page_update.dart#MangaAudioPageUpdates._debts':
      'bookKey of the volume',
  // 制卡裁词典样式：键是 CSS 原文 / 选择器里的词典名，只活在缓存或一张卡里。
  '../packages/fushi_anki/lib/src/anki_glossary_css.dart#GlossaryRuleCache._entries':
      'dictionary CSS source text',
  '../packages/fushi_anki/lib/src/anki_glossary_css.dart#AnkiGlossaryCssSlimmer._parsed':
      'dictionary CSS source text',
  '../packages/fushi_anki/lib/src/anki_glossary_css.dart#_SelectorProbe._roots':
      'dictionary name from the glossary HTML',
  // 同步远端列过的目录。
  '../packages/fushi_engine/lib/srs/sync2/srs_location_store.dart#SrsAssetLocationStore._listed':
      'remote directory path in the sync layout',
  // 通知的已读 / 清除时刻：键是落库并跨设备同步的通知键。
  '../packages/fushi_engine/lib/updates/notice_state_ledger.dart#NoticeStateLedger._stamps':
      'persisted notice key shared across devices',
  '../packages/fushi_layout/lib/flow.dart#FlFlowReader._cache':
      'EPUB spine section index assigned by the source book, never a process-issued handle',
  'lib/src/reader/font_file_health.dart#FontFileHealth._cache':
      'canonical file path from the font catalog',
  // WebUI 内容页（#5051）：来源归属按 media_sources 的库主键索引。
  '../packages/fushi_server/lib/src/admin/admin_library_contents.dart#_OriginResolver._bySource':
      'content origins keyed by media_sources database id',
  // 按句存储：编一章时的对照表，键是句子的渲染键 / 声音预设 id，编完就丢。
  'lib/src/media/audiobook/tts/studio/tts_chapter_build.dart#TtsChapterBuilder._stable':
      'persisted TTS voice preset ids',
  'lib/src/media/audiobook/tts/studio/tts_chapter_build.dart#TtsChapterBuild._segments':
      'content hash of a rendered sentence, stored in the chapter manifest',
  'lib/src/media/audiobook/tts/studio/tts_chapter_build.dart#TtsChapterBuild._legacy':
      'content hash of a rendered sentence, stored in the chapter manifest',
  'lib/src/media/audiobook/tts/studio/tts_chapter_build.dart#TtsChapterBuild._gains':
      'persisted TTS voice preset ids',
  // 有声书制作台（#5060）：声音预设 id（持久化的设置值）→ 该预设支持的演出指令。
  'lib/src/media/audiobook/tts/studio/tts_render_keying.dart#TtsRenderKeying._support':
      'persisted TTS voice preset ids',
  // ── 操作层 ──
  // CLI 的 AI 助手会话：键是存档对话的 id（落盘的，`--resume` 用同一个）。
  'lib/src/ops/ctl_ai_agent_routes.dart#buildAiAgentCtlRoutesFor.sessions':
      'persisted agent conversation id',
  // 每场对话最近一句定下的「AI 由谁做」：键同上。
  'lib/src/ops/ctl_ai_agent_routes.dart#buildAiAgentCtlRoutesFor.aiRoutes':
      'persisted agent conversation id',
  // 最近接过的提问 id → 它进的那场对话（认重发）：键是提问方自己取的随机串
  // （`newAgentAskId`），不是本进程发的号。
  'lib/src/ops/ctl_ai_agent_routes.dart#buildAiAgentCtlRoutesFor.askSessions':
      'ask id chosen by the caller (random)',
  // 一场 AI 下载会话里各候选的状态 / 任务 / 提示：键是获取后端给的候选 id
  // （`<来源>:<源内 id>`）；_taskIds 的值是 ProcessLocalId。
  'lib/src/ops/ctl_ai_download_session.dart#CtlMediaAcquisitionSession._status':
      'candidate id from the acquisition backend',
  'lib/src/ops/ctl_ai_download_session.dart#CtlMediaAcquisitionSession._taskIds':
      'candidate id from the acquisition backend',
  'lib/src/ops/ctl_ai_download_session.dart#CtlMediaAcquisitionSession._messages':
      'candidate id from the acquisition backend',
  'lib/src/ops/ctl_ai_download_session.dart#CtlAiDownloadSessions._info':
      'random session id issued by HostAssistantSessions',
  // 最近一次 game scrape 的候选：键是 `<资料源>:<源内 id>`，对端给的。
  'lib/src/ops/ctl_game_routes.dart#_GameCtl._scrapeCandidates':
      'metadata source key + external id',
  'lib/src/ops/settings_flow_ops_custom_themes.dart#_colorRoles':
      'static catalog of colour role names',
  'lib/src/ops/ctl_settings_credential_endpoints.dart#CtlCredentialEndpoints.listFields':
      'settings list id from the settings catalog',
  'lib/src/ops/ctl_settings_credential_endpoints.dart#CtlCredentialEndpoints.actionParams':
      'settings action id from the settings catalog',
  // 导入撤销记账：一次导入写事务内 DAO 实际插入的行，键是条目键（book:/video:/srt:/
  // game: + 库内主键）与 media_sources 主键；只活在这次调用里，不出进程。
  'lib/src/ops/op_library_import_restore.dart#_Inserts.entries':
      'library entry key of rows inserted in this import',
  'lib/src/ops/op_library_import_restore.dart#_Inserts.sources':
      'media_sources primary key of rows inserted in this import',
  'lib/src/ops/settings_index.dart#settingsIndexVirtuals':
      'static catalog of virtual settings ids',
  // WebUI 登录会话：随表落盘，重启后同一个键仍指同一个会话。
  '../packages/fushi_server/lib/src/admin/admin_sessions.dart#AdminSessions._expiry':
      'HMAC of a random session value, persisted in admin_sessions.json',
  '../packages/fushi_server/lib/src/admin/admin_context.dart#AdminContext._environment':
      'process environment variable names',
  '../packages/fushi_server/lib/src/admin/subtitle_provider_settings.dart#SubtitleProviderSettingsUpdate._writes':
      'preference keys',
  '../packages/fushi_server/lib/src/admin/web_kit.dart#_versions':
      'bundled web asset file names',

  // ── 操作层 import 得到的文件（app） ──
  // 在装的模型资产：键是资产 id（模型包 id / OCR 模型 key / GPU 环境种类拼的单飞键）。
  '../packages/fushi_engine/lib/model_assets/model_asset_manager.dart#ModelAssetManager._flights':
      'model asset id derived from the pack / model catalogs',
  // 每份资产的写版本：键同上（资产 id）。版本号本身只在本进程内比较，撤销凭据里的
  // 旧版本在新进程里对不上（ModelWriteRevision 以启动时刻为种子）。
  '../packages/fushi_engine/lib/model_assets/model_asset_manager.dart#ModelAssetManager._versions':
      'model asset id derived from the pack / model catalogs',
  'lib/src/feedback/feedback_service.dart#FeedbackService._transfers':
      'feedback id issued by the feedback server',
  'lib/src/media/audiobook/audiobook_section_cue_index.dart#AudiobookSectionCueIndex._bySection':
      'section index of the open audiobook',
  // 声音设置页还没落盘的编辑：键是声音预设自己的 id（随清单存在偏好里）。
  'lib/src/media/audiobook/tts/tts_voice_settings_page.dart#_TtsVoiceSettingsPageState._unsaved':
      'persisted TTS voice preset id',
  'lib/src/media/audiobook/tts/tts_voice_settings_page.dart#_TtsVoiceEditorPageState._controllers':
      'form field names of the voice editor',
  // 每本小说最近一次说话人标注任务：键是 bookKey（一本同时只有一个）。
  'lib/src/media/audiobook/tts/studio/tts_cast_annotate_tasks.dart#TtsCastAnnotateTasks._latest':
      'bookKey of the book',
  // 每卷最近一次标注任务：键是 bookKey（一卷同时只有一个）。
  'lib/src/media/manga/audio/manga_audio_annotate_tasks.dart#MangaAnnotateTasks._latest':
      'bookKey of the volume',
  'lib/src/media/manga/download/manga_download_service.dart#MangaDownloadService._cloudflare':
      'persisted manga download job id',
  'lib/src/media/manga/ocr/manga_ocr_job_registry.dart#MangaOcrJobRegistry._jobs':
      'bookKey of the volume',
  'lib/src/media/manga/ocr/manga_ocr_job_registry.dart#MangaOcrJobRegistry._queued':
      'bookKey of the volume',
  'lib/src/media/manga/ocr/manga_ocr_job_registry.dart#MangaOcrJobRegistry._finishing':
      'bookKey of the volume',
  'lib/src/media/metadata/book_art_scrape_service.dart#BookArtScrapeService._searchCache':
      'search query text',
  'lib/src/media/metadata/book_art_scrape_service.dart#BookArtScrapeService._allVolumeCache':
      'MangaBaka series id (remote)',
  'lib/src/media/metadata/book_art_scrape_service.dart#BookArtScrapeService._volumeCache':
      'MangaBaka series id (remote)',
  'lib/src/media/metadata/book_art_store.dart#BookArtStore._instances':
      'store directory path',
  'lib/src/media/metadata/book_art_store.dart#BookArtStore._records':
      'persistent book key',
  'lib/src/media/audiobook/visualizer/audiobook_lyric_timeline.dart#AudiobookSpeakerIndex._sections':
      'spine section number of the book, from the persisted cast line keys',
  'lib/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_controller.dart#LyricVisualizerAiThemeController._untraced':
      'persistent track uid (database)',
  '../packages/fushi_engine/lib/media/music/metadata/music_video_auto_match.dart#EngineMusicVideoAutoMatcher._finished':
      'track directory path',
  'lib/src/media/music/music_library_data.dart#MusicLibrarySnapshot._deviceTracksByArtist':
      'artist uid derived from the artist name (same on every device)',
  'lib/src/media/music/music_library_data.dart#MusicLibrarySnapshot._trackByUid':
      'persistent track uid (database)',
  // 已配对设备的整库目录：键是配对记录里那台设备自报的 hostId（落盘，跨进程稳定）。
  'lib/src/media/music/server/interconnect_music_catalog.dart#InterconnectMusicCatalog._catalogs':
      'paired host id (persisted pairing identity)',
  'lib/src/media/music/server/interconnect_music_catalog.dart#InterconnectMusicCatalog._built':
      'paired host id (persisted pairing identity)',
  'lib/src/media/novel/online/lnreader_online_book.dart#LnReaderOnlineChapterLoader._unacknowledged':
      'chapter index of the open book',
  // 视频库的 YouTube 订阅：键是用户订阅的频道 / 播放列表 URL（随订阅一起落盘在偏好里）。
  'lib/src/media/video/youtube_subscriptions.dart#YoutubeSubscriptions._feeds':
      'persisted subscription URL entered by the user',
  '../packages/fushi_engine/lib/media/greader/greader_service.dart#GReaderService._entries':
      'article id issued by the RSS service (persisted there and in prefs)',
  '../packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart#_MangaSourceIdentity._entryByPath':
      'file path',
  '../packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart#_BookSourceIdentity._rowByUid':
      'persistent book uid (database)',
  '../packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart#_BookSourceIdentity._rowByTitleKey':
      'normalized title',
  '../packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart#_BookSourceIdentity._entryByPath':
      'file path',
  'lib/src/media/tags/tag_picker_sheet.dart#TagPickerPanelState._intents':
      'tag primary key (database)',
  'lib/src/media/tracking/page/tracking_row_facts.dart#TrackingRowFacts._byItem':
      'tracking item key (media type + library key)',
  'lib/src/media/video/online/anime_source_video_client.dart#AnimeSourceVideoClient._pinnedVideos':
      'episode url from the online source',
  'lib/src/media/video/online/anime_source_video_client.dart#AnimeSourceVideoClient._resolvedCandidates':
      'episode url from the online source',
  'lib/src/media/video/online/anime_source_video_client.dart#AnimeSourceVideoClient._chosenByEpisode':
      'episode url from the online source',
  // 每个目标最近一次字幕生成任务：键是目标的库内身份（bookUid 等），任务的对外 id
  // 是它的 VideoRemoteJob 镜像（ProcessLocalTable 发的）。
  'lib/src/media/video/subtitle/app_video_subtitle_service.dart#AppVideoSubtitleService._latestByTarget':
      'library identity of the subtitle target',
  'lib/src/media/video/url_stream_video.dart#UrlStreamVideoClient._captionCueCache':
      'caption track url',
  'lib/src/mining/tyrano_dom/gal_tyrano_dom_bridge.dart#GalTyranoDomBridge._voiceGroups':
      'line sequence number from the hook session',
  'lib/src/mining/tyrano_dom/gal_tyrano_dom_bridge.dart#GalTyranoDomBridge._voiceOwnedLines':
      'hook line id from the hook session',
  'lib/src/mining/gal_hook_session_controller.dart#GalHookSessionController._loopbackFreezeTimers':
      'hook line id from the hook session',
  'lib/src/mining/gal_hook_session_controller.dart#GalHookSessionController._lineVoiceCache':
      'hook line id from the hook session',
  'lib/src/models/music_host.dart#MusicHost._musicPluginQualityOverrides':
      'track path',
  'lib/src/models/browser_extension_host.dart#BrowserExtensionHost._popupCssByProfile':
      'profile primary key (database)',
  'lib/src/pages/implementations/bt_site_settings_section.dart#_BtSiteSettingsSectionState._status':
      'BT site id from the site catalog',
  'lib/src/pages/implementations/custom_fonts_page.dart#_CustomFontsPageState._metadata':
      'font file path',
  'lib/src/pages/implementations/video_fushi_page.dart#_VideoFushiPageState._controlPopoverItemLinks':
      'control bar item names (UI layout)',
  'lib/src/pages/implementations/video_fushi_page.dart#_VideoFushiPageState._controlPopoverTargetKeys':
      'control bar item names (UI layout)',
  'lib/src/pages/implementations/video_fushi/web_source.part.dart#_WebVideoPlaybackController._webNetflixMeta':
      'Netflix title id from the page',
  'lib/src/pages/implementations/video_fushi_page.dart#_VideoFushiPageState._playlistCoverMeta':
      'playlist file path',
  'lib/src/pages/implementations/video_fushi_page.dart#_VideoFushiPageState._episodePanelEntriesStills':
      'playlist file path',
  'lib/src/pages/implementations/video_fushi_page.dart#_VideoFushiPageState._episodePanelEntriesCoverMeta':
      'playlist file path',
  'lib/src/reader/reader_settings.dart#ReaderSettings._bookLayouts':
      'owner object of an open reader (in-process identity, not on the wire)',
  'lib/src/shortcuts/input_binding.dart#InputBinding._keyByLabel':
      'static keyboard key labels',
  'lib/src/shortcuts/input_binding.dart#InputBinding._keyByBridgeOnlyCode':
      'static keyboard key codes',
  'lib/src/srs/srs_providers.dart#SrsDeckDeleteController._deleting':
      'persistent deck id (SRS store)',
  'lib/src/sync/interconnect_host_channel.dart#InterconnectHostChannelPool._channels':
      'paired host id',
  // 互联下载：键是「主机 + 条目」拼出来的内容键，记录落盘、跨进程稳定。
  'lib/src/sync/interconnect_download_manager.dart#InterconnectDownloadManager._tasks':
      'content key (host + library entry), persisted download record',
  'lib/src/sync/interconnect_download_manager.dart#InterconnectDownloadManager._specs':
      'content key (host + library entry), persisted download record',
  'lib/src/sync/interconnect_download_manager.dart#InterconnectDownloadManager._batches':
      'content key (host + series), persisted download record',
  'lib/src/sync/interconnect_host_channel.dart#_capabilitiesSlots':
      'host key + binding token + fingerprint',
  'lib/src/sync/interconnect_host_channel.dart#InterconnectHostChannel._pinned':
      'host + pinned certificate fingerprint',
  // 有声书与各 host 的对齐记录：键是 `book:<bookKey>` / `srt:<uid>`，整张表存在偏好里。
  'lib/src/sync/remote_audiobook_revision.dart#RemoteAudiobookRevisionTable._byKey':
      'library audiobook key (book:<bookKey> / srt:<uid>), persisted in a preference',
  // 本次运行里被拒的 SSH 主机密钥，键是用户配置的服务器地址。
  'lib/src/sync/ssh_connection.dart#_refused':
      'SSH server host:port from user configuration',
  'lib/src/sync/sync_auto_trigger.dart#_exitChannelReruns': 'sync channel name',
  // 等待令牌是调用方手里的对象身份（Object），只在进程内比较，不出进程。
  'lib/src/sync/sync_task_board.dart#SyncTaskHandle._waits':
      'in-process wait token object, never leaves the process',
  'lib/src/sync/texthooker_service.dart#TexthookerService._discoveredTextThreads':
      'text thread key reported by the hook helper',
  'lib/src/sync/texthooker_service.dart#TexthookerService._threadPreviews':
      'native thread id reported by the hook helper',
  'lib/src/sync/texthooker_ws_client.dart#TexthookerWsClient._statuses':
      'websocket endpoint url',

  // 只经传递 import 可达的（扫描面从「操作层直接 import」扩成传递闭包后补登）。
  'lib/src/anki/ankimobile_repository.dart#_AnkiMobileMediaServer._files':
      'served media path of the local AnkiMobile media server',
  'lib/src/diagnostics/native_attribution_probe.dart#_lastThreads':
      'OS thread id',
  'lib/src/diagnostics/thread_cpu_sampler.dart#_windowsNames': 'OS thread id',
  'lib/src/diagnostics/video_diag_log.dart#VideoDiagLog._levels':
      'diagnostic channel name',
  'lib/src/focus/fushi_focus_controller.dart#FushiFocusController._entries':
      'focus target id (UI layout)',
  'lib/src/lookup/global_lookup_controller.dart#GlobalLookupController._entriesStores':
      'lookup host key',
  'lib/src/lookup/global_lookup_controller.dart#GlobalLookupController._frameAnchors':
      'popup frame id within the lookup stack, in process',
  'lib/src/lookup/global_lookup_controller.dart#GlobalLookupController._frameResults':
      'popup frame id within the lookup stack, in process',
  'lib/src/lookup/overlay_queued_mines.dart#OverlayQueuedMines._entries':
      'queued mining entry key (term + reading)',
  'lib/src/lookup/overlay_queued_mines.dart#OverlayQueuedMines._retries':
      'in-process retry ticket token',
  'lib/src/lookup/popup_bridge_manifest.dart#PopupBridge._byName':
      'static wire names declared by the PopupBridge enum',
  'lib/src/media/audiobook/audiobook_bridge.dart#SentenceAudioCueIndex._bySection':
      'section index of the open book',
  'lib/src/media/audiobook/lyrics_cue_text.dart#LyricsCueTextResolver._chapters':
      'section index of the open book',
  'lib/src/media/audiobook/lyrics_player/lyrics_illustration_view.dart#_LyricsIllustrationViewerState._zoom':
      'illustration index of the open page',
  'lib/src/media/audiobook/remote/audiobookshelf_api_registry.dart#AudiobookshelfApiRegistry._entries':
      'Audiobookshelf server config id (persisted setting)',
  'lib/src/media/audiobook/tts/tts_read_along.dart#TtsReadAlong._slotVoices':
      'voice slot name',
  'lib/src/media/kavita/kavita_manga_ledger.dart#InMemoryKavitaMangaSyncStampStore.stamps':
      'Kavita chapter key (remote)',
  'lib/src/media/kavita/kavita_open_books.dart#KavitaOpenBooks._books':
      'persistent book key',
  '../packages/fushi_engine/lib/media/links/theme_song/theme_song_detector.dart#ThemeSongDetector._mvPrints':
      'media file path',
  '../packages/fushi_engine/lib/media/links/theme_song/theme_song_detector.dart#ThemeSongDetector._songPrints':
      'media file path',
  'lib/src/media/links/work_graph_store.dart#WorkGraphSnapshot._seriesById':
      'series primary key (database)',
  'lib/src/media/manga/audio/manga_audio_render_backend.dart#AppMangaRenderBackend._batchFailures':
      'script line key of the volume',
  'lib/src/media/manga/audio/manga_audio_render_backend.dart#AppMangaRenderBackend._narrators':
      'persisted voice preset id',
  'lib/src/media/manga/audio/manga_drama_track_tasks.dart#MangaDramaTrackTasks._latest':
      'bookKey of the volume',
  'lib/src/media/manga/download/manga_download_page_ledger.dart#MangaDownloadPageLedgerWriter._entries':
      'page index of the chapter',
  'lib/src/media/manga/mihon/desktop_mihon_runtime.dart#DesktopMihonRuntime._apkCache':
      'extension APK path',
  'lib/src/media/manga/mihon/desktop_mihon_runtime.dart#_SidecarSession._imageClients':
      'image request id paired with the sidecar of this run',
  'lib/src/media/manga/mihon/mihon_cover_cache.dart#MihonCoverCache._inFlight':
      'cover url / source key',
  'lib/src/media/manga/reader/online_manga_reader_session.dart#OnlineMangaReaderSession._cached':
      'page index of the chapter',
  'lib/src/media/manga/ocr/google_lens_protocol.dart#_ProtobufMessage._fields':
      'protobuf field number',
  'lib/src/media/manga/ocr/manga_ai_ocr_stream.dart#MangaAiOcrJobFollower._pageFiles':
      'page name of the volume',
  'lib/src/media/manga/ocr/manga_ai_ocr_stream.dart#MangaAiOcrJobFollower._records':
      'page url of the volume',
  'lib/src/media/manga/reader/manga_read_aloud_controller.dart#MangaReadAloudController._plans':
      'page index of the open volume',
  'lib/src/media/manga/reader/manga_reader_stream_ocr.dart#MangaStreamPageOcr._results':
      'page index of the open volume',
  'lib/src/media/manga/reader/page/manga_controller_lookup_target.dart#MangaControllerLookupTarget._requests':
      'in-process lookup request token',
  'lib/src/media/manga/reader/page/manga_panel_navigator.dart#MangaPanelNavigator._results':
      'page index of the open volume',
  'lib/src/media/manga/web/web_comic_runtime_adapter.dart#WebComicLibraryAdapter._prefetched':
      'chapter key from the web source',
  'lib/src/media/music/analysis/music_audio_analysis_service.dart#MusicAudioAnalysisService._notifiers':
      'track identity (path / uid)',
  'lib/src/media/music/analysis/music_audio_analysis_service.dart#MusicAudioAnalysisService._wants':
      'owner object (by identity) -> track identity',
  'lib/src/media/music/apple_music/apple_music_favorites.dart#AppleMusicFavorites._ratings':
      'Apple Music song id (remote)',
  'lib/src/media/music/asr/music_asr_subtitle_sink.dart#MusicAsrSubtitleSink._slots':
      'track path',
  'lib/src/media/music/lyrics/visualizer/lyric_visualizer_theme_icons.dart#LyricVisualizerThemeIcon._byName':
      'static icon names',
  // 群唱图片池：键是插画表下标 / 时间轴 agents 下标，由打开的那本书的数据定。
  'lib/src/media/music/lyrics/visualizer/modes/cappella/cappella_illustrations.dart#CappellaLazyImagePool._loaders':
      'illustration table index / timeline agent index of the open book',
  'lib/src/media/music/lyrics/visualizer/modes/cappella/cappella_layout.dart#CappellaMeasureCache._metrics':
      'text layout cache key',
  'lib/src/media/music/lyrics/visualizer/modes/cappella/cappella_layout.dart#CappellaMeasureCache._sizes':
      'text layout cache key',
  'lib/src/media/music/lyrics/visualizer/modes/cappella/cappella_scene.dart#CappellaScene._painters':
      'text layout cache key',
  'lib/src/media/music/lyrics/visualizer/modes/cappella/cappella_scene.dart#CappellaScene._rows':
      'lyric row key of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/claddagh/claddagh_scene.dart#CladdaghScene._colorCache':
      'lyric line index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/claddagh/claddagh_scene.dart#CladdaghScene._lineCache':
      'lyric line index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/claddagh/claddagh_scene.dart#CladdaghScene._translationCache':
      'lyric line index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/claddagh/claddagh_visualizer.dart#CladdaghGlyphCache._map':
      'glyph render cache key',
  'lib/src/media/music/lyrics/visualizer/modes/diorama/diorama_particles.dart#_surfaceCache':
      'render cache key',
  'lib/src/media/music/lyrics/visualizer/modes/diorama/diorama_scene.dart#DioramaScene._rasters':
      'lyric line index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/fume/fume_article_layout.dart#FumeArticleCache._cache':
      'text layout cache key',
  'lib/src/media/music/lyrics/visualizer/modes/fume/fume_background.dart#FumeBackgroundPainter._gradients':
      'render cache key',
  'lib/src/media/music/lyrics/visualizer/modes/fume/fume_background.dart#FumeBackgroundPainter._paths':
      'render cache key',
  'lib/src/media/music/lyrics/visualizer/modes/fume/fume_stage.dart#FumeStage._painters':
      'text layout cache key',
  'lib/src/media/music/lyrics/visualizer/modes/hanabi/hanabi_ambient.dart#HanabiAmbient._distant':
      'animation slot index',
  'lib/src/media/music/lyrics/visualizer/modes/hanabi/hanabi_ambient.dart#HanabiOverlay._painters':
      'text layout cache key',
  'lib/src/media/music/lyrics/visualizer/modes/hanabi/hanabi_catalog.dart#_byKind':
      'static effect kind names',
  'lib/src/media/music/lyrics/visualizer/modes/hanabi/hanabi_collage.dart#HanabiCollageCache._cache':
      'render cache key',
  'lib/src/media/music/lyrics/visualizer/modes/hanabi/hanabi_scene.dart#HanabiScene._rigs':
      'lyric paragraph index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/hanabi/hanabi_scene.dart#_CreditsRig._painters':
      'text layout cache key',
  'lib/src/media/music/lyrics/visualizer/modes/hanabi/hanabi_scene.dart#_ParagraphRig.beats':
      'beat index within a lyric paragraph',
  'lib/src/media/music/lyrics/visualizer/modes/hanabi/hanabi_text.dart#HanabiText._atlas':
      'glyph atlas key',
  'lib/src/media/music/lyrics/visualizer/modes/hanabi/hanabi_text.dart#HanabiText._rigOf':
      'lyric line index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_catalog.dart#_byKind':
      'static effect kind names',
  'lib/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_scene.dart#LumiereScene._iconsByShot':
      'shot id of the lyric scene plan',
  'lib/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_scene.dart#LumiereScene._randoms':
      'glyph index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_scene.dart#LumiereScene._rigs':
      'shot id of the lyric scene plan',
  'lib/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_scene.dart#LumiereScene._shapes':
      'glyph index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/luminous/luminous_scene.dart#LuminousScene._lines':
      'lyric line index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/luminous/luminous_scene.dart#_GlyphGlow.painters':
      'glow level index',
  'lib/src/media/music/lyrics/visualizer/modes/luminous/luminous_scene.dart#_WordRender.bodies':
      'render cache key',
  'lib/src/media/music/lyrics/visualizer/modes/machi/machi_screen.dart#MachiLyricScreen._layouts':
      'text layout cache key',
  'lib/src/media/music/lyrics/visualizer/modes/machi/machi_text.dart#MachiTextCache._painters':
      'text layout cache key',
  'lib/src/media/music/lyrics/visualizer/modes/metaphor/metaphor_glyphs.dart#MetaphorGlyphSource._cache':
      'glyph render cache key',
  'lib/src/media/music/lyrics/visualizer/modes/metaphor/metaphor_painter.dart#MetaphorRenderer._keywordColors':
      'keyword index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/metaphor/metaphor_scene.dart#MetaphorScene._sets':
      'lyric cue index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/mindscape/mindscape_scene.dart#MindscapeScene._paints':
      'word id of the lyric scene plan',
  'lib/src/media/music/lyrics/visualizer/modes/mindscape/mindscape_scene.dart#MindscapeScene._prepared':
      'lyric line index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/mindscape/mindscape_scene.dart#MindscapeScene._sources':
      'lyric line index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/mindscape/mindscape_scene.dart#MindscapeScene._states':
      'word id of the lyric scene plan',
  'lib/src/media/music/lyrics/visualizer/modes/monet/monet_rail.dart#MonetRailController._items':
      'lyric line index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/monet/monet_rail.dart#MonetRailController._texts':
      'lyric line index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/nebbia/nebbia_glyphs.dart#NebbiaGlyphCache._traced':
      'glyph character',
  'lib/src/media/music/lyrics/visualizer/modes/nebbia/nebbia_painter.dart#NebbiaController._text':
      'text layout cache key',
  'lib/src/media/music/lyrics/visualizer/modes/nebbia/nebbia_window.dart#NebbiaWindow._buildings':
      'render cache key',
  'lib/src/media/music/lyrics/visualizer/modes/partita/partita_line_cache.dart#PartitaLineCache._map':
      'text layout cache key',
  'lib/src/media/music/lyrics/visualizer/modes/pendolo/pendolo_clockwork.dart#PendoloClockworkPaths._paths':
      'render cache key',
  'lib/src/media/music/lyrics/visualizer/modes/pendolo/pendolo_visualizer.dart#_PendoloStageState._blocks':
      'text layout cache key',
  'lib/src/media/music/lyrics/visualizer/modes/pendolo/pendolo_visualizer.dart#_PendoloStageState._chorus':
      'lyric line index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/sonnet/sonnet_painter.dart#SonnetDirector._scenes':
      'lyric scene index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/tempera/tempera_ink.dart#TemperaInkLayer._hitShapes':
      'lyric line index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/tempera/tempera_ink.dart#TemperaInkLayer._stainShapes':
      'lyric line index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/tempera/tempera_profiles.dart#_profiles':
      'static shot profile names',
  'lib/src/media/music/lyrics/visualizer/modes/tempera/tempera_scene.dart#TemperaEngine._scenes':
      'lyric scene index of the open track',
  'lib/src/media/music/lyrics/visualizer/modes/tempera/tempera_scene.dart#TemperaTextCache._painters':
      'text layout cache key',
  'lib/src/media/music/lyrics/visualizer/modes/tempera/tempera_scene.dart#_ShotView._tintShaders':
      'render cache key',
  'lib/src/media/music/lyrics/visualizer/modes/tilt/tilt_scene.dart#TiltScene._plans':
      'lyric line index of the open track',
  'lib/src/media/music/mpv_music_output_backend.dart#MpvMusicOutputBackend._fadeInFor':
      'persistent track uid',
  'lib/src/media/music/mpv_music_output_backend.dart#MpvMusicOutputBackend._serverLoudness':
      'persistent track uid (music server)',
  'lib/src/media/music/music_adopt_offers.dart#MusicAdoptOffers._pending':
      'video source id + music folder path',
  'lib/src/media/music/music_disc_art.dart#MusicDiscArtIndex._byRoot':
      'album folder path',
  'lib/src/media/music/music_disc_art.dart#MusicDiscFaceGeometryCache._done':
      'image file path',
  'lib/src/media/music/music_resume_points_watch.dart#MusicResumePointsWatch._duringLoad':
      'persistent track key',
  'lib/src/media/music/music_resume_points_watch.dart#MusicResumePointsWatch._rows':
      'persistent track key',
  'lib/src/media/music/music_routing_backend.dart#MusicRoutingBackend._children':
      'static output backend ids',
  'lib/src/media/music/plugin_client/music_plugin_favorites.dart#MusicPluginFavorites._playlists':
      'music plugin id',
  'lib/src/media/music/plugin_client/music_plugin_favorites.dart#MusicPluginFavorites._plugins':
      'music plugin id',
  'lib/src/media/music/plugin_client/music_plugin_relay_client.dart#InterconnectMusicPluginRelay._catalog':
      'plugin id from the paired host',
  'lib/src/media/music/plugin_client/music_plugin_relay_client.dart#InterconnectMusicPluginRelayTransport._channels':
      'paired host key',
  'lib/src/media/music/plugin_client/music_plugin_relay_client.dart#InterconnectMusicPluginRelayTransport._refs':
      'paired host key',
  'lib/src/media/music/server/interconnect_music_client.dart#InterconnectMusicHosts._browsers':
      'paired host key',
  'lib/src/media/music/server/music_server_download_index.dart#MusicServerDownloadIndex._loudness':
      'downloaded file path',
  'lib/src/media/novel/online/lnreader_cloudflare.dart#LnReaderCloudflare._challenges':
      'LNReader plugin id',
  'lib/src/media/novel/online/lnreader_runtime.dart#LnReaderPluginLedger._loaded':
      'LNReader plugin id',
  'lib/src/media/novel/online_book/online_novel_chapter_loader.dart#SerialOnlineNovelChapterLoader._jobs':
      'chapter index of the open book',
  'lib/src/media/panorama/panorama_stage.dart#_PanoramaPainter._pagePaints':
      'page index of the open book',
  'lib/src/media/source_library/source_scan_activity.dart#SourceScanActivity._progress':
      'source primary key (database)',
  'lib/src/media/tracking/book_tracking_dialog.dart#_BookTrackingDialogState._queries':
      'tracking provider id',
  'lib/src/media/tracking/book_tracking_dialog.dart#_BookTrackingDialogState._results':
      'tracking provider id',
  'lib/src/media/tracking/plugin/plugin_tracking_provider.dart#PluginTrackingProviders._byPlugin':
      'tracking plugin id',
  'lib/src/media/tracking/plugin/tracking_plugin_login_dialog.dart#_TrackingPluginLoginDialogState._fields':
      'form field names from the plugin manifest',
  'lib/src/media/video/graphic_subtitle_ocr.dart#GraphicSubtitleOcrSession._subtitleEntries':
      'subtitle frame key of the open video',
  'lib/src/media/video/iptv_playlist_import.dart#_activeLogoJobs':
      'IPTV source key (persisted setting)',
  'lib/src/media/video/stream_book_episodes.dart#YoutubePlaylistEpisodes._cache':
      'YouTube playlist id (remote)',
  'lib/src/media/video/subtitle/remote_video_subtitle_service.dart#RemoteVideoSubtitleService._latest':
      'subtitle target identity + language',
  'lib/src/media/video/subtitle/subtitle_version_language_probe.dart#SubtitleVersionLanguageProbe._cache':
      'subtitle file cache key',
  'lib/src/media/video/subtitle/video_stream_subtitle_audio.dart#VideoStreamSubtitleAudioStager._inflight':
      'stream url + track key',
  'lib/src/media/video/video_danmaku_lane_board.dart#VideoDanmakuLaneBoard._placementByIndex':
      'danmaku comment index',
  'lib/src/media/video/video_danmaku_overlay.dart#_VideoDanmakuOverlayState._texts':
      'danmaku comment index',
  'lib/src/media/video/video_graphic_subtitle_regions.dart#FfmpegGraphicSubtitleRegionLoader._inflight':
      'media file + track cache key',
  'lib/src/media/video/video_graphic_subtitle_regions.dart#FfmpegGraphicSubtitleRegionLoader._memory':
      'media file + track cache key',
  'lib/src/media/video/video_graphic_subtitle_regions.dart#GraphicSubtitleTrackExtractionHub._jobs':
      'media file + track cache key',
  'lib/src/media/video/video_live_chat_panel.dart#_VideoLiveChatPanelState._keyedMessages':
      'YouTube chat message id (remote)',
  'lib/src/media/video/video_live_chat_panel.dart#_VideoLiveChatPanelState._textKeys':
      'YouTube chat message id (remote)',
  'lib/src/media/video/video_remote_touchpad_gestures.dart#VideoRemotePadGestureTracker._pointers':
      'pointer id from the input event',
  'lib/src/media/video/video_specs_service.dart#VideoSpecsService._cache':
      'video file path',
  'lib/src/media/video/video_subtitle_jump_panel.dart#_VideoSubtitleJumpPanelState._cachedEffectSpanByRaw':
      'subtitle cue index of the open video',
  'lib/src/media/video/video_subtitle_jump_panel.dart#_VideoSubtitleJumpPanelState._rowHitCues':
      'subtitle cue index of the open video',
  'lib/src/media/video/video_subtitle_jump_panel.dart#_VideoSubtitleJumpPanelState._rowTextKeys':
      'subtitle cue index of the open video',
  'lib/src/media/video/video_subtitle_overlay.dart#_VideoSubtitleOverlayState._charSizeCache':
      'text layout cache key',
  'lib/src/media/video/video_subtitle_overlay.dart#_VideoSubtitleOverlayState._groupSlots':
      'subtitle group key of the open video',
  'lib/src/media/video/video_thumbnail_preview_controller.dart#OffscreenVideoFrameGrabber._frames':
      'frame position in milliseconds',
  'lib/src/media/video/web_video_track_selection.dart#WebVideoTrackSelection.tracks':
      'track id reported by the web page',
  'lib/src/media/video/youtube_range_relay.dart#YoutubeRangeRelay._entries':
      'secure-random relay token',
  'lib/src/media/video/youtube_stream_cache.dart#YoutubeStreamCache._entries':
      'YouTube video id (remote)',
  'lib/src/mining/advanced_mining/advanced_mining_controller.dart#AdvancedMiningController._fieldControllers':
      'card field names',
  'lib/src/mining/bilibili_clip_miner.dart#BilibiliClipMiner._cache':
      'Bilibili video key (remote)',
  'lib/src/mining/gal_voice_dump_index.dart#GalVoiceDumpIndex._entriesByPath':
      'voice file path',
  'lib/src/mining/gal_voice_dump_index.dart#GalVoiceDumpIndex._oggByEvent':
      'voice event number from the hook dump',
  'lib/src/mining/gal_voice_dump_index.dart#GalVoiceDumpIndex._oggUnmarkedByTick':
      'file timestamp tick',
  'lib/src/mining/gal_voice_dump_index.dart#GalVoiceDumpIndex._voicesByModified':
      'file modification time',
  'lib/src/mining/gal_voice_dump_index.dart#GalVoiceDumpIndex._voicesByPath':
      'voice file path',
  'lib/src/mining/gal_voice_dump_index.dart#GalVoiceDumpIndex._wavByEvent':
      'voice event number from the hook dump',
  'lib/src/mining/gal_voice_dump_index.dart#GalVoiceDumpIndex._wavByTick':
      'file timestamp tick',
  'lib/src/mining/web_mine_queue_run.dart#WebMineIdleGiveUps._videos':
      'persistent book uid',
  'lib/src/mining/youtube_clip_miner.dart#YoutubeClipMiner._cache':
      'YouTube video id (remote)',
  'lib/src/models/dictionary_import_manager.dart#DictionaryImportManager._formats':
      'static dictionary format names',
  'lib/src/pages/implementations/ai_provider_settings_section.dart#_AiProviderSettingsSectionState._modelControllers':
      'AI provider draft id (persisted setting)',
  'lib/src/pages/implementations/ai_provider_settings_section.dart#_AiProviderSettingsSectionState._models':
      'AI provider draft id (persisted setting)',
  'lib/src/pages/implementations/ai_provider_settings_section.dart#_AiProviderSettingsSectionState._pricingControllers':
      'AI provider draft id (persisted setting)',
  'lib/src/pages/implementations/ai_provider_settings_section.dart#_AiProviderSettingsSectionState._probes':
      'AI provider draft id (persisted setting)',
  'lib/src/pages/implementations/ai_provider_settings_section.dart#_AiProviderSettingsSectionState._relayProviders':
      'AI provider draft id (persisted setting)',
  'lib/src/pages/implementations/alist_site_settings_section.dart#_AListSiteSettingsSectionState._probes':
      'AList site draft id (persisted setting)',
  'lib/src/pages/implementations/download_relocate_dialog.dart#_DownloadRelocateDialogState._controllers':
      'file index inside the torrent (row of the dialog)',
  'lib/src/pages/implementations/audiobookshelf/audiobookshelf_item_page.dart#_AudiobookshelfItemPageState._progress':
      'Audiobookshelf item id (remote)',
  'lib/src/pages/implementations/audiobookshelf_server_settings_section.dart#_AudiobookshelfServerSettingsSectionState._probes':
      'server draft id (persisted setting)',
  'lib/src/pages/implementations/book_css_editor_page.dart#_BookCssEditorPageState._textControllers':
      'row index of the editor',
  'lib/src/pages/implementations/collections_page.dart#_CollectionsPageState._videoRowMap':
      'persistent book uid',
  'lib/src/utils/adaptive/nav_rail/apple_sidebar_tabs.part.dart#_AppleSidebarTabsShellState._nodes':
      'destination index of the sidebar',
  '../packages/fushi_engine/lib/stats/stat_resident.part.dart#_ResidentStats._activity':
      'activity stream row limit (request parameter)',
  'lib/src/pages/implementations/dictionary_dialog_page.dart#_DictionaryDialogPageState._rowFocusNodes':
      'dictionary name',
  'lib/src/pages/implementations/dictionary_popup_resource_source.dart#RemoteDictionaryPopupResources._media':
      'media url from the remote dictionary',
  // 高级制卡确认往返：键是 Random.secure 取的 128 位一次性标识，往返结束即删，不是自增号。
  'lib/src/pages/implementations/dictionary_popup_webview.dart#DictionaryPopupWebViewState._confirmRequests':
      'secure-random one-shot confirm token',
  'lib/src/pages/implementations/example_sentences_dialog_page.dart#_ExampleSentencesDialogPageState._valuesSelected':
      'row index of the dialog',
  'lib/src/pages/implementations/game_statistics_page.dart#_GameStatisticsPageState._byDay':
      'calendar day key',
  'lib/src/pages/implementations/game_stream_page.dart#_GameStreamPageState._heldSources':
      'input source object (in-process identity)',
  'lib/src/pages/implementations/home_dashboard_derived.dart#HomeDashboardVideoIndex._byCollection':
      'collection primary key (database)',
  'lib/src/pages/implementations/home_dashboard_derived.dart#HomeDashboardVideoIndex._sortedByCollection':
      'collection primary key (database)',
  'lib/src/pages/implementations/home_dashboard_page.dart#_HomeDashboardPageState._videoCoverCandidatesByEntry':
      'library entry cache key',
  'lib/src/pages/implementations/home_video_page.dart#_HomeVideoPageState._adoptedRemoteVideos':
      'remote video source id (persisted setting)',
  'lib/src/pages/implementations/home_video_page.dart#_HomeVideoPageState._lookedUpRemoteOwners':
      'remote video id from the source',
  'lib/src/pages/implementations/home_widget_grid.dart#_HomeWidgetGridState._focusNodes':
      'home widget kind names',
  'lib/src/pages/implementations/home_widget_grid.dart#_HomeWidgetGridState._tileKeys':
      'home widget kind names',
  'lib/src/pages/implementations/kavita/kavita_book_series_page.dart#_KavitaBookSeriesPageState._tokens':
      'Kavita chapter id (remote)',
  'lib/src/pages/implementations/kavita/kavita_server_settings_section.dart#_KavitaServerSettingsSectionState._probes':
      'server draft id (persisted setting)',
  'lib/src/pages/implementations/library_layout/library_grid_zoom.dart#_LibraryGridZoomState._pointers':
      'pointer id from the input event',
  'lib/src/pages/implementations/media_collection_detail_page.dart#_MediaCollectionDetailPageState._coverMetaByUid':
      'persistent book uid',
  'lib/src/pages/implementations/media_server/media_server_aggregate_search_view.dart#_MediaServerAggregateSearchViewState._outcomes':
      'media server id (persisted setting)',
  'lib/src/pages/implementations/media_server/media_server_detail_view.dart#_MediaServerDetailViewState._episodeVersions':
      'media server item id (remote)',
  'lib/src/pages/implementations/media_server/media_server_home_view.dart#_MediaServerHomeViewState._libraryRows':
      'media server library id (remote)',
  'lib/src/pages/implementations/media_sources_view.dart#MediaSourcesViewState._latestScrapeRuns':
      'source primary key (database)',
  'lib/src/pages/implementations/music/music_plugin_browse_pages.dart#_browseSchemaCache':
      'music plugin id + page key',
  'lib/src/media/music/plugin/music_plugin_login.dart#_MusicPluginLoginPageState._fields':
      'form field ids from the plugin manifest',
  'lib/src/pages/implementations/music/music_unified_search.dart#_MusicSearchOverviewState._best':
      'music plugin id',
  'lib/src/pages/implementations/music/music_unified_search.dart#_MusicSearchOverviewState._results':
      'music plugin id',
  'lib/src/pages/implementations/music/music_unified_search.dart#_MusicSearchOverviewState._serverResults':
      'music server id (persisted setting)',
  'lib/src/pages/implementations/music/music_unified_search.dart#_MusicSearchResultsViewState._feeds':
      'music plugin id',
  'lib/src/pages/implementations/music/music_unified_search.dart#_MusicSearchResultsViewState._serverFeeds':
      'music server id (persisted setting)',
  'lib/src/pages/implementations/opds_server_settings_section.dart#_OpdsServerSettingsSectionState._probes':
      'server draft id (persisted setting)',
  'lib/src/pages/implementations/popup_settings_injection.dart#_staticSettingsMemo':
      'popup slot key',
  'lib/src/pages/implementations/reader_fushi/controller_lookup.part.dart#ReaderControllerLookupRequests._pending':
      'in-process lookup request token',
  'lib/src/pages/implementations/reader_pdf_page.dart#_ReaderPdfPageState._normalizedPageText':
      'page index of the open PDF',
  'lib/src/pages/implementations/reader_pdf_page.dart#_ReaderPdfPageState._pageTextCache':
      'page index of the open PDF',
  'lib/src/pages/implementations/reading_statistics_page.dart#_ReadingStatisticsPageState._bookItemsByKey':
      'persistent book key',
  'lib/src/pages/implementations/reading_statistics_page.dart#_ReadingStatisticsPageState._byDay':
      'calendar day key',
  'lib/src/pages/implementations/remote_download_tasks_section.dart#_RemoteDownloadTasksSectionState._hosts':
      'paired host key',
  'lib/src/pages/implementations/remote_subscriptions_section.dart#_RemoteSubscriptionsSectionState._byHost':
      'paired host base url',
  'lib/src/pages/implementations/srs/srs_browse_inspector.dart#_EditTabState._models':
      'field id of a persisted note type',
  'lib/src/pages/implementations/srs/srs_library_merge_dialog.dart#_SrsLibraryMergeDialogState._choices':
      'persisted srs note id of a merge conflict',
  'lib/src/pages/implementations/srs/srs_note_editor_page.dart#_SrsNoteEditorPageState._fields':
      'field id of a persisted note type',
  'lib/src/pages/implementations/statistics_center_page.dart#_StatsOverviewTabState._bookItemsByKey':
      'persistent book key',
  'lib/src/pages/implementations/statistics_center_page.dart#_StatsOverviewTabState._byDay':
      'calendar day key',
  'lib/src/pages/implementations/storage_usage_view.dart#_StorageUsageViewState._usage':
      'static storage category id',
  'lib/src/pages/implementations/subtitle_collection_panel.dart#_SubtitleCollectionPanelState._statusByUid':
      'persistent book uid',
  'lib/src/pages/implementations/subtitle_search_panel.dart#_SubtitleSearchPanelState._probedGroupLanguages':
      'subtitle group key of the search result',
  'lib/src/pages/implementations/text_segmentation_dialog_page.dart#_TextSegmentationDialogPage._valuesSelected':
      'row index of the dialog',
  'lib/src/pages/implementations/video_statistics_page.dart#_VideoStatisticsPageState._byDay':
      'calendar day key',
  'lib/src/pages/shared/library_section_tabs.dart#_FushiSectionTabBarState._tabKeys':
      'tab index (UI layout)',
  'lib/src/pdf/pdf_page_ocr.dart#PdfPageOcrCache._ready':
      'page index of the open PDF; bounded OCR result cache, never an operation handle',
  'lib/src/platform/mobile/download_keep_alive_hub.dart#DownloadKeepAliveHub._active':
      'download source name holding the keep-alive',
  'lib/src/platform/mobile/ios_background_download.dart#IosBackgroundDownloadTransport._pending':
      'download id is dict-<microseconds>-<seq>: time-based',
  'lib/src/profile/work_profile_scope.dart#WorkProfileScope._contexts':
      'owner object (in-process identity)',
  'lib/src/profile/work_profile_scope.dart#WorkProfileScope._endWatchers':
      'owner object (in-process identity)',
  'lib/src/settings/settings_kit_core.dart#_SettingsSectionJumpBarState._chipKeys':
      'static settings section id',
  'lib/src/shortcuts/native_global_hotkey_backend.dart#NativeGlobalHotKeyBackend._hotKeys':
      'shortcut action id',
  'lib/src/shortcuts/portal_global_hotkey_backend.dart#PortalGlobalHotKeyBackend._requests':
      'shortcut action id',
  'lib/src/shortcuts/window_fullscreen_hosts.dart#WindowFullscreenHosts._hosts':
      'owner token object (in-process identity)',
  // Linux 卡面回环服务：键是登记卡面时 Random.secure 取的 128 位令牌，只认本进程这一个
  // 服务、进程重启即作废（就是要它作废），不是自增号。
  'lib/src/srs/srs_auto_reposition.dart#SrsAutoRepositioner._libraries':
      'persistent library uid',
  'lib/src/srs/srs_card_loopback_server.dart#SrsCardLoopbackServer._origins':
      'secure-random card face token',
  'lib/src/srs/srs_card_loopback_server.dart#SrsCardLoopbackServer._routes':
      'secure-random card face token',
  'lib/src/srs/srs_card_video_channel.dart#SrsCardVideoChannel._handles':
      'card video key of the open card',
  'lib/src/srs/srs_device_view.dart#SrsDeviceDirectory._byKey':
      'device key from the sync location',
  'lib/src/srs/srs_html_card.dart#SrsHtmlCardFace._layouts':
      'card template content key',
  'lib/src/srs/srs_html_card.dart#_Cascade._uaMemo': 'element tag name',
  'lib/src/srs/srs_native_template.dart#_memo': 'card template content key',
  'lib/src/srs/srs_profile_stores.dart#SrsProfileStores._rollover':
      'persistent profile uid',
  'lib/src/srs/srs_starter_pack_controller.dart#SrsStarterPackController._states':
      'starter pack id from the pack catalog',
  'lib/src/srs/srs_starter_pack_controller.dart#SrsStarterPackController._tokens':
      'starter pack id from the pack catalog',
  'lib/src/srs/srs_sync_scheduler.dart#SrsSyncScheduler._roundStats':
      'sync channel label',
  'lib/src/srs/srs_sync_scheduler.dart#SrsSyncScheduler.locationCrypto':
      'sync location id (persisted setting)',
  'lib/src/sync/cloud_remote_video_client.dart#CloudStreamVideoClient._videoAssets':
      'persistent asset uid (cloud listing)',
  'lib/src/sync/cloud_video_stream_relay.dart#CloudVideoStreamRelay._entries':
      'secure-random relay token',
  'lib/src/sync/fushi_extension_api_core.dart#FushiExtensionApiCore._subtitleCandidates':
      'candidate identity key (provider + file id)',
  'lib/src/sync/fushi_remote_mining_client.dart#FushiRemoteMiningClient._sourcePeers':
      'remote source id of the paired host',
  'lib/src/sync/game_stream_mining.dart#FushiGameStreamMiningAdapter._capturing':
      'hook line id from the hook session',
  'lib/src/sync/game_stream_mining.dart#FushiGameStreamMiningAdapter._snapshots':
      'hook line id from the hook session',
  'lib/src/sync/game_stream_touch.dart#GameStreamTouchInterpreter._starts':
      'pointer id from the input event',
  'lib/src/sync/game_stream_touch.dart#GameStreamTouchInterpreter._touches':
      'pointer id from the input event',
  'lib/src/sync/interconnect_sync_backend.dart#_InterconnectSession._conditionalSlots':
      'host route path',
  'lib/src/sync/interconnect_sync_backend/manifests.part.dart#_ManifestEndpoints._manifestFlights':
      'manifest route name',
  'lib/src/sync/interconnect_sync_backend/videos.part.dart#_VideoEndpoints._playbackSessions':
      'video id on the paired host',
  'lib/src/sync/interconnect_torrent_engine_backend.dart#_capabilityCache':
      'paired host key',
  'lib/src/sync/jellyfin_settings_widget.dart#_JellyfinConfigWidgetState._routeControllers':
      'Jellyfin route id (persisted setting)',
  'lib/src/sync/jellyfin_video_client.dart#JellyfinVideoClient._sessions':
      'Jellyfin item id (remote)',
  'lib/src/sync/lan_discovery_service.dart#LanDiscoveryService._discoveredDevices':
      'device endpoint (host + port) announced on the LAN',
  'lib/src/sync/media_server_books/jellyfin_account_apis.dart#JellyfinAccountApis._apis':
      'media server account id (Jellyfin user id, persisted setting)',
  'lib/src/sync/media_server_books/media_server_book_progress_sync.dart#MediaServerBookProgressSync._openings':
      'MediaServerBookLink.key (persisted link: host kind + book uid)',
  'lib/src/sync/media_server_books/media_server_book_progress_sync.dart#MediaServerBookProgressSync._rejected':
      'persistent media server account id',
  'lib/src/sync/media_server_books/media_server_book_sync_service.dart#MediaServerBookSyncService._gateways':
      'media server account id (Jellyfin user id, persisted setting)',
  'lib/src/sync/remote_dictionary_reachability.dart#RemoteDictionaryReachability._hosts':
      'paired host key',
  'lib/src/sync/remote_library_cache.dart#RemoteLibraryCache._itemSlots':
      'paired host + library slot key',
  'lib/src/sync/remote_library_cache.dart#RemoteLibraryCache._slots':
      'paired host + library slot key',
  'lib/src/sync/remote_library_cache.dart#_ItemSlot.entries':
      'item id on the paired host',
  'lib/src/sync/remote_library_cache.dart#_ItemSlot.inFlight':
      'item id on the paired host',
  'lib/src/sync/sync_compare_dialog.dart#_SyncCompareDialogState._choices':
      'book title',
  'lib/src/sync/sync_orchestrator/stage_runner.part.dart#SyncStageRunner._outcomes':
      'static sync stage id',
  'lib/src/sync/sync_remote_listing.dart#RemoteListingBuilder._folders':
      'remote folder name',
  'lib/src/sync/texthooker_word_cache.dart#TexthookerWordCache._cache':
      'hook line id from the hook session',
  'lib/src/sync/video_remote_client.dart#VideoRemoteClient._subtitleCache':
      'remote session id + subtitle version',
  'lib/src/sync/video_remote_host.dart#VideoRemoteHost._cueMap':
      'subtitle cue id of the open video',
  'lib/src/utils/adaptive/adaptive_navigation.dart#_SlidingIndicatorScopeState._slots':
      'focus target id (UI layout)',
  'lib/src/utils/adaptive/apple_sidebar_library_host.dart#AppleSidebarLibraryHost._entries':
      'owner object (in-process identity)',
  'lib/src/utils/adaptive/apple_sidebar_library_host.dart#AppleSidebarLibraryHost._tagEntries':
      'owner object (in-process identity)',
  'lib/src/utils/adaptive/nav_rail/nav_rail_peek.part.dart#_NavRailPeekScopeState._cache':
      'focus target id (UI layout)',
  'lib/src/utils/components/fushi_desktop_title_bar.dart#FushiDesktopTitleBar._pageColorOwners':
      'owner object (in-process identity)',
  'lib/src/utils/components/settings_section_anchor.dart#SettingsSectionSpy._anchors':
      'static settings section id',
  'lib/src/utils/misc/update_checker_release.dart#UpdateChecker._activeDownloadSessions':
      'release asset url',
  'lib/src/utils/net/app_native_proxy.dart#AppNativeProxy._originClients':
      'upstream origin (scheme + host + port)',
  'lib/src/utils/net/app_native_proxy.dart#AppNativeProxy._pinnedClients':
      'upstream origin + pinned certificate',
  'lib/src/utils/net/native_proxy_stream_resume.dart#RedirectOriginTable._entries':
      'canonical upstream url',
  'lib/src/utils/net/ffmpeg_relay_route.dart#_routes': 'ffmpeg input url',
  // 页面状态的撤销清单：键是调用方给的槽位键（Symbol / 对象），只在页面状态内换挂用。
  'lib/src/utils/state_resource_scope.dart#StateResourceScope._slots':
      'caller-supplied slot key (in-process, widget state)',
  'lib/src/web_browser/features/extension_host/web_browser_extension_host_feature.dart#WebBrowserExtensionHostFeature._surfaces':
      'browser tab id (time-based)',
  'lib/src/web_browser/features/extension_host/web_browser_extension_host_feature.dart#WebBrowserExtensionHostFeature._tabs':
      'browser tab id (time-based)',
  'lib/src/web_browser/features/extension_host/web_browser_extension_storage.dart#WebBrowserExtensionStorage._bridged':
      'extension storage key names',
  'lib/src/web_browser/features/extension_host/web_browser_extension_storage.dart#WebBrowserExtensionStorage._computed':
      'extension storage key names',
  'lib/src/web_browser/features/open_in_fushi/web_page_content.dart#WebPageContentFeature._kinds':
      'browser tab id (time-based)',
  'lib/src/web_browser/features/page_visibility/web_browser_page_visibility_feature.dart#WebBrowserPageVisibilityFeature._applied':
      'browser tab id (time-based)',
  'lib/src/web_browser/features/page_visibility/web_browser_page_visibility_feature.dart#WebBrowserPageVisibilityFeature._controllers':
      'browser tab id (time-based)',
  'lib/src/web_browser/features/play_in_fushi/play_in_fushi_feature.dart#PlayInFushiFeature._contexts':
      'browser tab id (time-based)',
  'lib/src/web_browser/features/reader_mode/web_reader_mode_feature.dart#WebBrowserReaderModeFeature._states':
      'browser tab id (time-based)',
  'lib/src/web_browser/features/study/web_study_feature.dart#WebBrowserStudyFeature._sessions':
      'browser tab id (time-based)',

  // ── 操作层 import 得到的文件（包） ──
  // 内置的 WebView2 插件（webview_new_window.dart 直接 import 它的控制器）：键是调用方给的
  // 菜单项 id / JS handler 名 / 注入脚本 id / DevTools 事件名，插件不发号。
  '../packages/flutter_inappwebview_windows/lib/src/in_app_browser/in_app_browser.dart#WindowsInAppBrowser._menuItems':
      'menu item id chosen by the caller',
  '../packages/flutter_inappwebview_windows/lib/src/in_app_webview/in_app_webview_controller.dart#WindowsInAppWebViewController._devToolsProtocolEventListenerMap':
      'DevTools protocol event name',
  '../packages/flutter_inappwebview_windows/lib/src/in_app_webview/in_app_webview_controller.dart#WindowsInAppWebViewController._injectedScriptsFromURL':
      'script tag id chosen by the caller',
  '../packages/flutter_inappwebview_windows/lib/src/in_app_webview/in_app_webview_controller.dart#WindowsInAppWebViewController._javaScriptHandlersMap':
      'JavaScript handler name chosen by the caller',
  // 内置的 Linux WPE WebKit 插件（audiobook_clip_webview_render.dart 直接 import 它的运行时
  // 探测 LinuxWebViewRuntime）：键是调用方给的菜单项 id / JS handler 名 / 注入脚本 id，
  // 或引擎给的指针 id，插件不发号。
  '../packages/flutter_inappwebview_linux/lib/src/in_app_browser/in_app_browser.dart#LinuxInAppBrowser._menuItems':
      'menu item id chosen by the caller',
  '../packages/flutter_inappwebview_linux/lib/src/in_app_webview/custom_platform_view.dart#_CustomPlatformViewState._activeTouchPoints':
      'pointer id assigned by the Flutter engine',
  '../packages/flutter_inappwebview_linux/lib/src/in_app_webview/custom_platform_view.dart#_CustomPlatformViewState._downButtons':
      'pointer id assigned by the Flutter engine',
  '../packages/flutter_inappwebview_linux/lib/src/in_app_webview/in_app_webview_controller.dart#LinuxInAppWebViewController._injectedScriptsFromURL':
      'script tag id chosen by the caller',
  '../packages/flutter_inappwebview_linux/lib/src/in_app_webview/in_app_webview_controller.dart#LinuxInAppWebViewController._javaScriptHandlersMap':
      'JavaScript handler name chosen by the caller',
  // AI 失败短码的查找表：键是枚举里写死的短码。
  '../packages/fushi_engine/lib/ai/ai_failure_code.dart#AiFailureCode._byCode':
      'static failure codes declared by the AiFailureCode enum',
  // 程序内的常量查找表：键是 wire 名 / 字段名，表在加载时就定下，进程里不发号（按名字
  // 反查枚举成员的表由 `values` 推导一次，K5 字段角色登记）。
  '../packages/fushi_anki/lib/src/anki_models.dart#AnkiHandlebar._byWire':
      'static lookup table keyed by the handlebar wire name',
  '../packages/fushi_anki/lib/src/fushi_field_role.dart#FushiFieldRole._byExactName':
      'static lookup table keyed by the note field name',
  '../packages/fushi_anki/lib/src/fushi_field_role.dart#_roleByNormalizedOwnName':
      'static lookup table keyed by the normalized note field name',
  '../packages/fushi_anki/lib/src/lapis_preset.dart#_lapisRoleByNormalizedName':
      'static lookup table keyed by the normalized Lapis field name',
  '../packages/fushi_anki/lib/src/ankiconnect/ankiconnect_repository.dart#_MediaUploadCoordinator._states':
      'media file name',
  '../packages/fushi_anki/lib/src/ankiconnect/ankiconnect_repository.dart#_DuplicateProbeQueue._active':
      'AnkiConnect endpoint (host, port, scheme, key) or the injected service',
  '../packages/fushi_anki/lib/src/fushi_card_blocks.dart#_layoutMemo':
      'card template content hash',
  // MCP 会话：键是 `Mcp-Session-Id`（安全随机），随连接存亡。
  '../packages/fushi_cli/lib/src/mcp/mcp_server.dart#McpServer._sessions':
      'secure-random MCP session id',
  '../packages/fushi_cli/lib/src/mcp/mcp_server.dart#McpServer._inFlight':
      'session id + JSON-RPC request id chosen by the client',
  '../packages/fushi_cli/lib/src/ops/op_catalog.dart#OpCatalog._ops':
      'static op ids from the catalog',
  // 换库租约表：键是规范化的库目录路径，值是本 isolate 持着的租约，不出进程。
  '../packages/fushi_core/lib/src/database/database_swap.dart#_heldLeases':
      'canonicalized database directory path',
  // 目录指定的季号：键是归一后的目录路径（库里存的那一列）。
  '../packages/fushi_engine/lib/media/video/metadata/assigned_directory_seasons.dart#AssignedDirectorySeasons._byKey':
      'directory path',
  // 视频集号映射：键是季号（元数据里的季），值是该季的映射锚点，不是发出去的 id。
  '../packages/fushi_engine/lib/media/video/download/video_library_presence.dart#VideoEpisodeNumbering._anchorsBySeason':
      'season number of the numbering anchors',
  '../packages/fushi_core/lib/src/prefs/pref_key.dart#PrefKeyRegistry._keys':
      'preference key names',
  // 偏好缓存：在途的乐观写、已解码值、按键监听，键都是偏好键名。
  '../packages/fushi_core/lib/src/prefs/prefs_core.dart#PrefsCore._pending':
      'preference key names',
  '../packages/fushi_core/lib/src/prefs/prefs_core.dart#PrefsCore._typed':
      'preference key names',
  '../packages/fushi_core/lib/src/prefs/prefs_core.dart#PrefsCore._untyped':
      'preference key names',
  '../packages/fushi_core/lib/src/prefs/prefs_core.dart#PrefsCore._keyListeners':
      'preference key names',
  // 一场 AI 对话里带 id 的提问的下场：键是提问方（命令行 / 互联远端界面）自己取的
  // 随机串（`newAgentAskId`），host 不发号。
  '../packages/fushi_engine/lib/ai/agent/agent_session.dart#AgentAskLedger._states':
      'ask id chosen by the caller (random)',
  // 远端调试收件箱：键是推送方的配对身份（凭据哈希），端点表的门认出来的，host 不发号。
  '../packages/fushi_engine/lib/sync/remote_debug/remote_debug_inbox.dart#RemoteDebugInbox._byIdentity':
      'paired device identity (credential hash)',
  '../packages/fushi_engine/lib/media/audiobook/book_audiobook_pairing.dart#_UnitIndex._units':
      'audiobook unit key (title / file path / disc)',
  '../packages/fushi_engine/lib/media/library_agent/library_changeset.dart#_Executor._colls':
      'collection primary key (database)',
  '../packages/fushi_engine/lib/media/library_agent/library_changeset.dart#_Executor._byRow':
      'row reference inside one changeset',
  '../packages/fushi_engine/lib/media/people/person_identity.dart#PersonGraph._records':
      'persistent person id',
  '../packages/fushi_engine/lib/media/torrent/torznab_client.dart#TorznabClient._capsCache':
      'indexer config id (persisted setting)',
  '../packages/fushi_engine/lib/media/tracking/media_tracking_repository.dart#TrackingSeriesIndex._byItem':
      'tracking item key (media type + library key)',
  '../packages/fushi_engine/lib/media/video/disc/disc_format.dart#DiscFormatResolver._byRoot':
      'disc root path',
  // 下载管线的阶段处理器表：键是任务行 `stage` 列的取值（代码里固定的
  // VideoDownloadJobStage 清单，落库的），构造时校验恰好覆盖、之后不可变。
  '../packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart#VideoDownloadPipelineService._stageRegistry':
      'static VideoDownloadJobStage catalog (persisted stage column)',
  '../packages/fushi_engine/lib/media/video/metadata/video_source_scrape_task.dart#VideoSourceScrapeBatchContext.works':
      'work stable key within one scrape batch',
  '../packages/fushi_engine/lib/media/video/organize/video_placement_audit.dart#_WorkSpecials.specials':
      'episode key of the metadata work (database)',
  '../packages/fushi_engine/lib/srs/srs_db_store.dart#_RefreshPrefetch.edits':
      'persistent SRS entity id',
  '../packages/fushi_engine/lib/srs/srs_db_store.dart#_NoteTypeCache.byId':
      'persistent note type id',
  '../packages/fushi_engine/lib/srs/srs_db_store.dart#_SrsUndoRecorder._items':
      'entity kind + persistent entity id + field key',
  // 引擎会话表：键是安全随机的会话 id（见 HostAssistantSessions）。
  '../packages/fushi_engine/lib/sync/assistant/host_assistant.dart#HostAssistantSessions._sessions':
      'secure-random session id',
  '../packages/fushi_engine/lib/sync/fushi_sync_server.dart#FushiSyncServer._transcodePrefetches':
      'media file path',
  '../packages/fushi_engine/lib/sync/fushi_sync_server.dart#FushiSyncServer._pairSessions':
      'secure-random pairing session id',
  '../packages/fushi_engine/lib/sync/fushi_sync_server.dart#ExportPackageCache._latest':
      'export content key (book key + variant)',
  '../packages/fushi_engine/lib/sync/fushi_sync_server.dart#FushiSyncServer._jsonHistories':
      'request path + query string',
  '../packages/fushi_engine/lib/sync/body_delta.dart#_PushedChunks._byContent':
      'content hash of a request body chunk',
  // 通用 host 任务：任务 id 由 Random.secure 生成并随记录落 `<jobRoot>/<id>/job.json`，
  // 进程重启后读盘接着认（不是进程内发号）；_runners 的键是 runner 自报的任务种类。
  '../packages/fushi_engine/lib/sync/host_jobs/host_job_manager.dart#HostJobManager._runners':
      'job kind declared by each HostJobRunner',
  '../packages/fushi_engine/lib/sync/host_jobs/host_job_manager.dart#HostJobManager._jobs':
      'random job id persisted in job.json',
  // 排队中的任务是谁在什么 AI 选择下启动的：键同上，轮到它跑、取消、删除时移除；不落盘，
  // 重启时在跑的任务一律读回成失败，要再启动就重新选。
  '../packages/fushi_engine/lib/sync/host_jobs/host_job_manager.dart#HostJobManager._callers':
      'random job id (Random.secure), persisted in job.json',
  // 任务 / 会话建立时的 AI 选择：键是「种类/id」，两种 id 都是引擎发的随机串，不会发给
  // 另一个对象；重启后表空了，再来的调用重新问一遍。
  '../packages/fushi_server/lib/src/admin/admin_host_proxy.dart#AdminHostAiGate._chosen':
      'random job id (HostJobManager) or random session id (HostAssistantSessions)',
  '../packages/fushi_server/lib/src/admin/admin_host_proxy.dart#AdminHostAiGate._latest':
      'random job id (HostJobManager) or random session id (HostAssistantSessions)',
  '../packages/fushi_engine/lib/sync/host_jobs/host_job_manager.dart#HostJobManager._cancels':
      'random job id persisted in job.json',
  '../packages/fushi_engine/lib/sync/pairing/fushi_pairing_protocol.dart#FushiPinRateLimiter._records':
      'remote peer address',
  '../packages/fushi_engine/lib/tts/manga_audio/manga_audio_script.dart#MangaAudioScriptStore._files':
      'script file path',
  '../packages/fushi_engine/lib/tts/tts_provider.dart#TtsProviderRegistry._byId':
      'static TTS provider ids',
  '../packages/fushi_music/lib/src/plugin/plugin_net_guard.dart#MusicPluginGuardedHttp._pins':
      'host name',
  '../packages/fushi_server/lib/src/headless_host.dart#HeadlessHost._pendingPairings':
      'secure-random pairing session id',
  '../packages/fushi_server/lib/src/server_ankiconnect.dart#ServerAnkiConnect._endpoints':
      'persistent profile uid',
  '../packages/fushi_server/lib/src/server_srs.dart#ServerSrs._profiles':
      'persistent profile uid',
  '../packages/fushi_srs/lib/src/causal_context.dart#SrsCausalContext._cloud':
      'replica id (persisted event log)',
  '../packages/fushi_srs/lib/src/deck.dart#SrsDeckTree._byId':
      'persistent deck id',
  '../packages/fushi_srs/lib/src/entities.dart#SrsEntityEdits._r':
      'field key of a persisted entity',
  '../packages/fushi_srs/lib/src/event_store.dart#SrsEventStore.entities':
      'persistent SRS entity id',
  '../packages/fushi_srs/lib/src/event_store.dart#SrsEventStore._edits':
      'persistent SRS entity id',
  '../packages/fushi_srs/lib/src/event_store.dart#SrsEventStore.logs':
      'persistent SRS entity id',
  '../packages/fushi_srs/lib/src/event_store.dart#SrsEventStore.unknown':
      'persistent event id',
  // 查词文档成形时的临时草稿：键是词条 extra 的内容签名，文档建完就丢，不出函数。
  '../packages/fushi_dictionary/lib/src/lookup/lookup_document.dart#_HeadwordDraft.sourceBySignature':
      'content signature of an entry extra, scratch state while building a document',
  // 只经传递 import 可达的（同上）。
  '../packages/fushi_engine/lib/ai/ai_key_rotation.dart#InMemoryAiKeyHealthStore._records':
      'API key fingerprint',
  '../packages/fushi_engine/lib/ai/mcp_client/mcp_client_toolbox.dart#McpClientToolbox._connections':
      'MCP server config id (persisted setting)',
  '../packages/fushi_engine/lib/ai/wire/anthropic_wire_adapter.dart#_AnthropicStreamAccumulator._partialJson':
      'content block index from the Anthropic SSE stream, scoped to one response',
  '../packages/fushi_engine/lib/epub/epub_book.dart#EpubBook._resources':
      'resource path inside the EPUB',
  '../packages/fushi_engine/lib/leaderboard/leaderboard_sync.dart#_ShelfSyncRun.byKey':
      'shelf entry key of the persisted local shelf',
  '../packages/fushi_engine/lib/leaderboard/local_shelf.dart#_Totals._byMedia':
      'media type name',
  // 视频书架单位索引：作品元数据行按书的 bookUid / 合集的数据库主键索引。
  '../packages/fushi_engine/lib/leaderboard/local_shelf.dart#_VideoUnitIndex._workByBook':
      'persistent book key (bookUid)',
  '../packages/fushi_engine/lib/leaderboard/local_shelf.dart#_VideoUnitIndex._workByCollection':
      'collection database primary key',
  // SRS Profile 离开通知：键是通知自带的 `<集合目录>/<设备 ID>/<离开时刻>`（读自同步位置上的文件）。
  '../packages/fushi_engine/lib/srs/srs_profile_departure.dart#SrsProfileDepartures._unseen':
      'departure notice key read from the sync location (dir/device/at)',
  '../packages/fushi_engine/lib/media/collections/book_series_grouper.dart#BookSeriesOrder._byMember':
      'persistent book key',
  '../packages/fushi_engine/lib/media/collections/book_series_key.dart#BookVolumeOrder._keys':
      'book title',
  '../packages/fushi_engine/lib/media/manga/manga_archive_importer.dart#_ArchiveImageIndex.exact':
      'normalized path inside the archive',
  '../packages/fushi_engine/lib/media/manga/manga_archive_importer.dart#_ArchiveImageIndex.folded':
      'case-folded path inside the archive',
  '../packages/fushi_engine/lib/media/manga/panel_detection.dart#PanelDetectionCache._entries':
      'page image cache key (path + size)',
  '../packages/fushi_engine/lib/media/music/music_disc_art_scan.dart#MemoryMusicDiscFaceVerdicts._faces':
      'image file path of a classification cache',
  '../packages/fushi_engine/lib/media/torrent/embedded_torrent_worker.dart#_EmbeddedTorrentWorkerState._views':
      'view id paired with the owning isolate, in process',
  '../packages/fushi_engine/lib/media/torrent/routed_torrent_backend.dart#RoutedTorrentBackend._owners':
      'torrent info hash (lowercased) -> backend holding it',
  '../packages/fushi_engine/lib/media/torrent/torrent_observation_hub.dart#TorrentObservationHub._bindings':
      'torrent info hash / binding key',
  '../packages/fushi_engine/lib/media/torrent/tracker_subscription.dart#TrackerSubscriptionService._cache':
      'subscription source url',
  '../packages/fushi_engine/lib/media/video/bitmap_subtitle/dvb_subtitle_decoder.dart#_DvbState._cluts':
      'CLUT id from the DVB stream',
  '../packages/fushi_engine/lib/media/video/bitmap_subtitle/dvb_subtitle_decoder.dart#_DvbState._objects':
      'object id from the DVB stream',
  '../packages/fushi_engine/lib/media/video/bitmap_subtitle/dvb_subtitle_decoder.dart#_DvbState._regions':
      'region id from the DVB stream',
  '../packages/fushi_engine/lib/asr/asr_transcript_write_lock.dart#AsrTranscriptWriteLock._lanes':
      'transcript file path',
  '../packages/fushi_engine/lib/media/video/bitmap_subtitle/graphic_subtitle_track_extract.dart#_tsSessions':
      'media file path',
  '../packages/fushi_engine/lib/media/video/bitmap_subtitle/pgs_subtitle_parser.dart#_PgsState._objects':
      'object id from the PGS stream',
  '../packages/fushi_engine/lib/media/video/bitmap_subtitle/pgs_subtitle_parser.dart#_PgsState._palettes':
      'palette id from the PGS stream',
  '../packages/fushi_engine/lib/media/video/bitmap_subtitle/pgs_subtitle_parser.dart#_PgsState._pending':
      'object id from the PGS stream',
  '../packages/fushi_engine/lib/media/video/download/video_resource_version_groups.dart#VideoResourceVersionGroup._manifests':
      'release key of a scraped resource',
  '../packages/fushi_engine/lib/media/video/dvd/dvd_disc.dart#_ImageVideoTs._entries':
      'file name inside the disc image',
  '../packages/fushi_engine/lib/media/video/live_transcode.dart#_workGroups':
      'transcode work key (source path + profile)',
  '../packages/fushi_engine/lib/media/video/metadata/anidb_hash_identity_service.dart#AnidbHashIdentityService._hashes':
      'absolute file path',
  '../packages/fushi_engine/lib/media/video/metadata/anidb_udp_file_client.dart#AnidbUdpFileClient._cache':
      'file size + ED2K hash',
  '../packages/fushi_engine/lib/media/video/metadata/anidb_udp_file_client.dart#AnidbUdpFileClient._episodes':
      'AniDB episode id (remote)',
  '../packages/fushi_engine/lib/media/video/metadata/anidb_video_metadata_provider.dart#AniDbVideoMetadataProvider._animeCache':
      'AniDB anime id (remote)',
  '../packages/fushi_engine/lib/media/video/metadata/anidb_video_metadata_provider.dart#AniDbVideoMetadataProvider._sharedRequestGates':
      'AniDB API url',
  '../packages/fushi_engine/lib/media/video/metadata/anime_episode_relations.dart#AnimeEpisodeRelations._rulesByMalId':
      'MAL anime id (remote)',
  '../packages/fushi_engine/lib/media/video/metadata/tmdb_video_metadata_provider.dart#TmdbVideoMetadataProvider._byLanguage':
      'language code',
  '../packages/fushi_engine/lib/media/video/metadata/video_metadata_work_loader.dart#_WorkAssembler._characters':
      'video_metadata_characters.character_key',
  '../packages/fushi_engine/lib/media/video/metadata/video_metadata_work_loader.dart#_WorkAssembler._people':
      'video_metadata_people.person_key',
  '../packages/fushi_engine/lib/media/video/metadata/video_metadata_transport.dart#VideoMetadataHttpClient._cache':
      'HTTP request cache key (url)',
  '../packages/fushi_engine/lib/media/video/metadata/video_sidecar_artifact_store.dart#DatabaseSidecarArtifactStore._contexts':
      'video file path',
  '../packages/fushi_engine/lib/media/video/metadata/video_source_metadata_indexer.dart#_VideoMetadataIndexTracker._settled':
      'media_sources row id (database primary key) or kSourcelessLocalVideoScrapeScopeId',
  '../packages/fushi_engine/lib/media/video/metadata/video_source_scrape_coordinator.dart#VideoSourceScrapeCoordinator._aiIdentityCache':
      'scrape cache key derived from file names',
  '../packages/fushi_engine/lib/media/video/metadata/video_source_scrape_coordinator.dart#VideoSourceScrapeCoordinator._externalOutcomes':
      'video source scrape run id (database)',
  '../packages/fushi_engine/lib/media/video/metadata/video_source_scrape_coordinator.dart#VideoSourceScrapeCoordinator._localeRegistries':
      'metadata language tag',
  '../packages/fushi_engine/lib/media/video/metadata/video_source_scrape_coordinator.dart#VideoSourceScrapeCoordinator._preIdentified':
      'video file path',
  '../packages/fushi_engine/lib/media/video/metadata/video_source_scrape_coordinator.dart#VideoSourceScrapeCoordinator._repairedPins':
      'video book uid (database)',
  '../packages/fushi_engine/lib/media/video/scraper/cover_meta_store.dart#CoverMetaStore._states':
      'store file path',
  '../packages/fushi_engine/lib/media/video/video_fingerprint_store.dart#VideoFingerprintStore._entries':
      'video file path (persisted fingerprint store)',
  '../packages/fushi_engine/lib/media/video/video_folder_group_coordinator.dart#_PlaylistSeriesIndex._byName':
      'video file name (basename)',
  '../packages/fushi_engine/lib/media/video/video_folder_group_coordinator.dart#_PlaylistSeriesIndex._infoByName':
      'video file name (basename)',
  '../packages/fushi_engine/lib/media/video/video_folder_group_coordinator.dart#_PlaylistSeriesIndex._sourcesBySeries':
      'normalized series name parsed from file names',
  '../packages/fushi_engine/lib/media/video/video_library_intake.dart#VideoContentProbe._full':
      'video file path',
  '../packages/fushi_engine/lib/media/video/video_library_intake.dart#VideoContentProbe._sampled':
      'video file path',
  '../packages/fushi_engine/lib/media/video/video_library_intake.dart#_AdmissionBatch._fingerprints':
      'video file path',
  '../packages/fushi_engine/lib/media/video/video_source_fingerprint.dart#VideoSourceFingerprint._asking':
      'absolute file path',
  '../packages/fushi_engine/lib/media/video/video_source_fingerprint.dart#VideoSourceFingerprint._cache':
      'absolute file path',
  '../packages/fushi_engine/lib/media/video/video_source_fingerprint.dart#VideoSourceFingerprint._inFlight':
      'absolute file path',
  '../packages/fushi_engine/lib/media/video/video_subtitle_source.dart#_embeddedExtractInFlight':
      'media file path + stream index',
  '../packages/fushi_engine/lib/profile/combo/settings_tree.dart#SettingsTree._nodes':
      'static settings node id',
  '../packages/fushi_engine/lib/srs/apkg/srs_anki_package.dart#SrsAnkiCollection.decks':
      'deck id from the Anki package',
  '../packages/fushi_engine/lib/srs/apkg/srs_anki_package.dart#SrsAnkiCollection.noteTypes':
      'note type id from the Anki package',
  '../packages/fushi_engine/lib/srs/apkg/srs_anki_package.dart#SrsAnkiCollection.presets':
      'preset id from the Anki package',
  '../packages/fushi_engine/lib/srs/apkg/srs_apkg_import.dart#_Importer._fsrsOfPreset':
      'preset id from the Anki package',
  '../packages/fushi_engine/lib/srs/apkg/srs_apkg_import.dart#_Importer._nts':
      'note type id from the Anki package',
  '../packages/fushi_engine/lib/srs/apkg/srs_import_report.dart#SrsImportReport.fsrsDecks':
      'deck name from the imported package',
  '../packages/fushi_engine/lib/srs/apkg/srs_import_report.dart#SrsImportReport.fsrsPresets':
      'preset name from the imported package',
  '../packages/fushi_engine/lib/srs/apkg/srs_protobuf.dart#SrsProtoMessage._fields':
      'protobuf field number',
  '../packages/fushi_engine/lib/srs/srs_browse.dart#SrsBrowseResult._rows':
      'row index of the browse result',
  '../packages/fushi_engine/lib/srs/srs_collection_ops.dart#SrsCollectionOp._byWire':
      'static op wire names',
  '../packages/fushi_engine/lib/srs/srs_core_workers.dart#SrsCoreWorkers._inlineCores':
      'native core address, in process',
  '../packages/fushi_engine/lib/srs/srs_core_workers.dart#_workerCores':
      'native core address, in process',
  '../packages/fushi_engine/lib/srs/srs_op_ledger.dart#SrsOpLedger._inflight':
      'in-flight op token, in process',
  '../packages/fushi_engine/lib/srs/srs_op_ledger.dart#SrsOpLedger._window':
      'op name',
  '../packages/fushi_engine/lib/srs/srs_rwkv_service.dart#SrsRwkvService._backends':
      'native backend handle, in process',
  '../packages/fushi_engine/lib/srs/srs_rwkv_service.dart#SrsRwkvService._calls':
      'native call id, in process',
  '../packages/fushi_engine/lib/srs/srs_rwkv_service.dart#SrsRwkvService._nativeOps':
      'native op id, in process',
  '../packages/fushi_engine/lib/storage/storage_usage_snapshot.dart#StorageUsageSnapshot._roots':
      'storage root id',
  '../packages/fushi_engine/lib/sync/assistant/agent_assistant_host.dart#CompositeHostAssistantProvider._byFeature':
      'static assistant feature names',
  '../packages/fushi_engine/lib/sync/bluray_clip_relay_pool.dart#BlurayClipRelayPool._sessions':
      'playback key of the disc being played',
  '../packages/fushi_engine/lib/sync/disc_share_routes.dart#DiscShareTokenStore._sessions':
      'secure-random share token',
  '../packages/fushi_engine/lib/sync/fushi_manga_ocr_host.dart#MangaOcrHostJob.knownPages':
      'page name of the volume',
  '../packages/fushi_engine/lib/sync/fushi_manga_ocr_host.dart#MangaOcrHostJobManager._jobs':
      'secure-random OCR job id',
  '../packages/fushi_engine/lib/sync/fushi_manga_ocr_host.dart#MangaOcrHostJobManager._modelServices':
      'OCR model name',
  '../packages/fushi_engine/lib/sync/game_stream/game_stream_service.dart#FushiRemoteGameStreamService._inputAcks':
      'input sequence number chosen by the peer',
  '../packages/fushi_engine/lib/sync/game_stream/game_stream_service.dart#FushiRemoteGameStreamService._lines':
      'hook line id from the hook session',
  '../packages/fushi_engine/lib/sync/host_jobs/file_content_hash_cache.dart#FileContentHashCache._entries':
      'file path',
  '../packages/fushi_engine/lib/sync/host_jobs/host_input_matcher.dart#HostInputMatcher._warmFailedAt':
      'file path',
  '../packages/fushi_engine/lib/sync/host_request_observer.dart#HostRequestObserver._stats':
      'route name',
  '../packages/fushi_engine/lib/sync/interconnect_plugin_relay.dart#InterconnectPluginRelayTickets._tickets':
      'secure-random relay ticket',
  '../packages/fushi_engine/lib/sync/library_media_streams.dart#LibraryMediaStreams._grants':
      'secure-random stream grant token',
  '../packages/fushi_engine/lib/sync/local_library_host_service/manga.part.dart#_MangaPayloadCache._entries':
      'manga json file path',
  '../packages/fushi_engine/lib/sync/local_library_host_service/manga.part.dart#_sourcePagesCache':
      'manga source file path',
  '../packages/fushi_engine/lib/sync/music_library_host_module.dart#MusicLibraryHostModule._holds':
      'paired peer identity (one playback hold per device)',
  '../packages/fushi_engine/lib/sync/music_library_host_module.dart#MusicLibraryHostModule._sessions':
      'secure-random music read ticket',
  '../packages/fushi_engine/lib/sync/remote_lookup_routes.dart#RemoteAudioTokenStore._tokens':
      'secure-random audio token',
  '../packages/fushi_engine/lib/sync/torrent_engine/host_torrent_engine.dart#PeerTorrentLeaseStore._leases':
      'peer id + torrent hash (persisted lease file)',
  '../packages/fushi_engine/lib/sync/video_remote_session_core.dart#VideoRemoteSessionCore._requests':
      'peer id + request id chosen by the peer',
  '../packages/fushi_engine/lib/tts/local/irodori_batch_worker.dart#_RunningJob.lines':
      'line id from the batch request',
  '../packages/fushi_engine/lib/tts/local/irodori_voice_pack_provider.dart#IrodoriRenderWindow._pending':
      'sentence cache key (sha256 of voice identity, direction and text)',
  '../packages/fushi_engine/lib/tts/tts_synthesis_scheduler.dart#TtsSynthesisScheduler._inFlight':
      'sentence index of the open text',
  '../packages/fushi_engine/lib/tts/tts_synthesis_scheduler.dart#TtsSynthesisScheduler._prefetchFailed':
      'sentence index of the open text',
  '../packages/fushi_engine/lib/tts/tts_synthesis_scheduler.dart#TtsSynthesisScheduler._ready':
      'sentence index of the open text',
  '../packages/fushi_engine/lib/utils/misc/source_speed_ledger.dart#SourceSpeedLedger._stats':
      'source url',
  '../packages/fushi_ffi_view/lib/src/native_library.dart#NativeLibraryLoader._failed':
      'native library name',
  '../packages/fushi_ffi_view/lib/src/native_library.dart#NativeLibraryLoader._loaded':
      'native library name',
  // 第 3 批（持久化模型重构）的表：键都不是进程内发给外部的号。
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart#_FushiDbPrefsMedia._pathPrefShapes':
      'preference key names (registry keys declaring a path shape)',
  '../packages/fushi_core/lib/src/database/migrations/v183/f5b_state.dart#_Parsed.videos':
      'v182 video uid read from legacy preference rows (one-shot migration)',
  '../packages/fushi_core/lib/src/database/migrations/v183/f5b_state.dart#_Parsed.collections':
      'collection row id (database) read from legacy preference rows',
  '../packages/fushi_core/lib/src/database/migrations/v183/f5b_state.dart#_Parsed.tts':
      'v182 book key read from legacy preference rows (one-shot migration)',
  '../packages/fushi_core/lib/src/database/migrations/v183/f5b_state.dart#_Parsed.spread':
      'v182 book key read from legacy preference rows (one-shot migration)',
  '../packages/fushi_core/lib/src/database/migrations/v183/f5b_state.dart#_Parsed.capture':
      'galgame exe key read from legacy preference rows (one-shot migration)',
  '../packages/fushi_core/lib/src/database/migrations/v183/f5b_state.dart#_Parsed.surface':
      'galgame exe key read from legacy preference rows (one-shot migration)',
  '../packages/fushi_core/lib/src/database/migrations/v183/f5b_state.dart#_Parsed.bookmarks':
      'v182 book key read from legacy preference rows (one-shot migration)',
  '../packages/fushi_core/lib/src/storage/managed_area.dart#ManagedAreaTable._byRoot':
      'StorageRootId enum (static storage roots)',
  '../packages/fushi_engine/lib/foundation/storage_area.dart#StorageAreaRegistry._byId':
      'static storage area ids declared in code',
  '../packages/fushi_engine/lib/media/source_library/source_entry_store.dart#SourceEntryIndex._entries':
      'entry path inside the source library (persisted row key)',
  '../packages/fushi_engine/lib/storage/storage_ledger_view.dart#StorageLedgerView._byPath':
      'normalized file path of a ledger entry',
  'lib/src/sync/backup_service/restore.part.dart#BackupRestoreService._snapshotRebinders':
      'static table names of the backup snapshot',
  '../packages/fushi_engine/lib/media/collections/remote_series_overlay.dart#VirtualCollectionRegistry._rowsByKey':
      'natural key (name + collection type) of a remote series; rows stay in the UI / video library, never reach ops',
  '../packages/fushi_engine/lib/media/collections/remote_series_overlay.dart#VirtualCollectionRegistry._rowsById':
      'session virtual (negative) collection id, resolved only by the in-process video library pages; materialization goes by natural key',
  'lib/src/media/music/lyrics/visualizer/modes/claddagh/claddagh_blur_mask.dart#CladdaghBlurMaskCache._masks':
      'render cache key of a blur mask (size / style), not an id',
  'lib/src/media/music/lyrics/visualizer/modes/fume/fume_blur_mask.dart#FumeBlurMaskCache._masks':
      'render cache key of a blur mask (size / style), not an id',
  'lib/src/media/music/lyrics/visualizer/modes/machi/machi_blur_mask.dart#MachiBlurMaskCache._masks':
      'render cache key of a blur mask (size / style), not an id',
  'lib/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_scene.dart#LumiereScene._units':
      'render cache key of a lyric unit layer, repaint only',
  'lib/src/media/music/lyrics/visualizer/modes/nebbia/nebbia_window.dart#NebbiaGlowSprites._sprites':
      'quantized glow radius bucket of a sprite cache, repaint only',
  'lib/src/media/music/lyrics/visualizer/modes/sonnet/sonnet_scene.dart#SonnetSceneView._glows':
      'render cache key of a glow sprite, repaint only',
  'lib/src/media/music/music_library_data.dart#MusicLibrarySnapshot._tracksByAlbum':
      'persisted album uid, index derived from one library snapshot',
  'lib/src/settings/popup_header_buttons_list.dart#_PopupMiningSchemeEditorState._fields':
      'form field names of the popup mining scheme editor',
  'lib/src/srs/kanji_stroke_library.dart#KanjiStrokeLibrary._cache':
      'kanji character of a stroke-data cache',
  // 来源设置弹窗：每个文本项一份输入控制器，键是扩展自己声明的设置项 key。
  'lib/src/media/manga/mihon/mihon_preferences_dialog.dart#_MihonPreferencesDialogState._texts':
      'preference key declared by the extension',
  // 「要登录 / 要验证」的来源：键是来源身份（扩展包 + 来源 id）。
  'lib/src/media/online/host/online_source_attention.dart#OnlineSourceAttentionBoard._entries':
      'persistent online source key (extension package + source id)',
  // 值类型是带具名字段的 record、或类型折行写的表：旧的逐行正则看不见，改按语法树后补登。
  '../packages/fushi_core/lib/src/database/collection_content_language.dart#WorkContentLanguages._byEntry':
      'persisted collection member key of a library entry',
  '../packages/fushi_core/lib/src/database/database_state_tables.part.dart#_kVideoPlaybackSyncFields':
      'static wire field name of a playback setting',
  '../packages/fushi_dictionary/lib/src/engine/background_lookup.dart#FushiLookupFfiCache._entries':
      'lookup query text and options of a result cache',
  '../packages/fushi_engine/lib/media/collections/remote_series_overlay.dart#VirtualCollectionRegistry._materializedSeries':
      'normalized series name taken over by a real collection',
  '../packages/fushi_engine/lib/media/links/wikidata_anime_bridge.dart#WikidataAnimeBridge._cache':
      'external anime id on Wikidata',
  '../packages/fushi_engine/lib/media/torrent/torrent_observation_hub.dart#TorrentObservationHub._wrappers':
      'torrent backend binding key from the download config',
  '../packages/fushi_engine/lib/media/tracking/media_tracking_repository.dart#MediaServerLibraryCoverage._byLibraryKey':
      'media type plus persisted library key',
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart#MediaTrackingService._lastQueued':
      'persisted media key of the last queued progress',
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart#MediaTrackingService._autoMappingRetry':
      'persisted media key waiting for an automatic mapping retry',
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart#MediaTrackingService._bookLinkInFlight':
      'persisted book key, in-flight dedup',
  '../packages/fushi_engine/lib/media/video/bluray/bluray_disc_extras.dart#_planCache':
      'disc root path of a playlist-plan cache',
  '../packages/fushi_engine/lib/media/video/metadata/mal_video_metadata_provider.dart#MalVideoMetadataRequestGate._cache':
      'request URL of a response cache',
  '../packages/fushi_engine/lib/media/video/subtitle/video_subtitle_language_resolver.dart#VideoSubtitleLanguageEvidence._seriesLanguages':
      'persisted book uid',
  '../packages/fushi_engine/lib/media/video/subtitle/video_subtitle_language_resolver.dart#VideoSubtitleLanguageEvidence._collectionOriginalLanguages':
      'persisted book uid',
  '../packages/fushi_engine/lib/models/local_audio_content_id.dart#_cache':
      'database file path of a content-id cache',
  '../packages/fushi_engine/lib/srs/srs_remote_store.dart#SrsRemoteStoreService._treeTags':
      'persisted profile uid',
  '../packages/fushi_engine/lib/sync/assistant/agent_assistant_host.dart#AgentAssistantHost._hosted':
      'agent session id: start time plus secure random suffix, unique across restarts',
  '../packages/fushi_engine/lib/sync/host_update/host_update_protocol.dart#HostUpdateNonceStore._issued':
      'secure random one-shot nonce',
  '../packages/fushi_engine/lib/tts/providers/openai_compatible_tts_provider.dart#OpenAiCompatibleTtsProvider._instructionsSupportCache':
      'endpoint and model of a capability cache',
  'lib/src/diagnostics/interaction_trail.dart#InteractionTrail._downs':
      'framework pointer number of a pressed pointer',
  'lib/src/media/downloads/video_download_pipeline_runtime.dart#VideoDownloadBackendCache._byKind':
      'static backend kind name',
  'lib/src/media/kavita/kavita_api_registry.dart#KavitaApiRegistry._entries':
      'persisted server config id',
  'lib/src/media/kavita/kavita_reachability.dart#KavitaReachability._unreachable':
      'persisted server config id',
  'lib/src/media/manga/reader/online_manga_reader_session.dart#OnlineMangaReaderSession._dimensions':
      'page index in the chapter',
  'lib/src/media/metadata/book_art_store.dart#BookArtStore._bannerDigests':
      'banner file path of a digest cache',
  'lib/src/media/music/lyrics/music_lyrics_service.dart#MusicLyricsService._pendingAutoSync':
      'persisted track uid',
  'lib/src/media/music/music_disc_art_store.dart#MusicDiscArtStore._faces':
      'image file path of a classification cache',
  'lib/src/media/music/music_disc_art_store.dart#MusicDiscArtStore._geometry':
      'image file path of a geometry cache',
  'lib/src/media/music/server/music_server_offline_queue.dart#MusicServerOfflineQueue._unconfirmed':
      'persisted track uid',
  'lib/src/media/novel/online/lnreader_runtime.dart#LnReaderPluginLedger._sources':
      'plugin id from the plugin manifest',
  'lib/src/media/tracking/plugin/tracking_plugin_manager.dart#TrackingPluginManager._gates':
      'plugin id from the plugin manifest',
  'lib/src/media/tracking/plugin/tracking_plugin_manager.dart#TrackingPluginManager._bundled':
      'reserved site id declared by a bundled plugin',
  'lib/src/media/tracking/plugin/tracking_plugin_manager.dart#TrackingPluginManager._included':
      'plugin id from the plugin manifest',
  'lib/src/media/video/remote_series_catalog.dart#RemoteSeriesCatalog._bySource':
      'persisted source id',
  'lib/src/media/video/video_specs_service.dart#VideoSpecsService._wakes':
      'volume root of an offline storage',
  'lib/src/media/video/video_specs_service.dart#VideoSpecsDemand._deferred':
      'video file path',
  'lib/src/media/video/web_mine_return_state.dart#WebMineRestoreTracker._sent':
      'static command name (text / audio / play)',
  'lib/src/mining/gal_hook_session_controller.dart#GalHookSessionController._pendingResourceMatches':
      'hook line id within one game session, in-flight match only',
  'lib/src/mining/gal_voice_dump_index.dart#GalVoiceDumpIndex._pendingMutations':
      'normalized dump file path',
  'lib/src/lookup/overlay_mine_tickets.dart#OverlayMineTickets._tickets':
      'random 128-bit submission id generated by the popup page',
  'lib/src/mining/pending_mine_overwrites.dart#PendingMineOverwrites._queued':
      'mined-entry key given by the caller',
  'lib/src/mining/tyrano_dom/tyrano_dom_voice.dart#TyranoDomVoiceReader._archives':
      'asar archive path',
  'lib/src/pages/implementations/dictionary_dialog_page.dart#_DictionaryDialogPageState._pendingEnabled':
      'dictionary kind plus dictionary name',
  'lib/src/pages/implementations/home_dashboard_page.dart#_HomeDashboardPageState._resumeTargetByCollection':
      'persisted collection id',
  'lib/src/pages/implementations/home_dashboard_page.dart#_HomeDashboardPageState._languageImmersionMemos':
      'language code of a memo',
  'lib/src/pages/implementations/reading_statistics_page.dart#_ReadingStatisticsPageState._bookCounters':
      'book title',
  'lib/src/pages/implementations/srs/srs_card_face.dart#_extractMemo':
      'card HTML text of a memo',
  'lib/src/pages/implementations/srs/srs_card_face.dart#_preparedBodyMemo':
      'card HTML text of a memo',
  'lib/src/pages/implementations/web_browser/pages/web_browser_site_settings_page.dart#_WebBrowserSiteSettingsPageState._sites':
      'site origin',
  'lib/src/reader/dictionary_font_css.dart#DictionaryFontCss._dataUrlCache':
      'font file path',
  'lib/src/reader/reader_settings.dart#ReaderCustomFontCss._faceWeightCache':
      'font file path',
  'lib/src/srs/srs_fushi_card_items.dart#_memo': 'card content key of a memo',
  'lib/src/srs/srs_html_card.dart#_cardMemo': 'card content key of a memo',
  'lib/src/srs/srs_remote_store_client.dart#SrsRemoteStore._types':
      'persisted note type id',
  'lib/src/srs/srs_sync_scheduler.dart#SrsSyncScheduler._linkDecided':
      'sync location plus persisted profile uid',
  'lib/src/sync/interconnect_download_manager.dart#InterconnectDownloadManager._lastProgressNotify':
      'download task id derived from the persisted resource key',
  'lib/src/sync/interconnect_peer_addresses.dart#_raceCache':
      'persisted peer device id',
  'lib/src/sync/interconnect_playback_position_sync.dart#LivePositionReporter._pending':
      'persisted media key',
  'lib/src/sync/sync_asset_range_reader.dart#PresignedLinkCache._entries':
      'remote asset id',
  'lib/src/updates/update_feed_service.dart#UpdateFeedService._shown':
      'system notification id derived from the feed group',
  'lib/src/utils/components/glass/fushi_glass_bars.dart#FushiShellActionsSlot._claims':
      'owner object identity',
  'lib/src/utils/misc/dashboard_server_continue_feed.dart#ServerContinueFeed._browsers':
      'server config key',
  'lib/src/web_browser/data/web_browser_site_settings.dart#WebBrowserSiteSettings._cache':
      'site origin',
  'lib/src/web_browser/features/extension_host/web_browser_video_remote.dart#_WebVideoRemoteSession.searchHandles':
      'option id derived from the subtitle handle, cleared on the next search',
};

/// 计数器（键：`<文件>#<所在声明>:<标识符>(<规则>)`，同一个声明里同一个计数器按同一规则
/// 第 n 处记 `(<规则> #n)`）：操作层的私有计数器的自增 / 自加（`counter` / `value` /
/// `self-add`），和扫描面里私有计数器的值流进字符串 / id（`interpolated` / `id`）——
/// 它数的是什么、为什么不是进程内对象的对外 id。规则写在键里：只为某种用法登记过的
/// 计数器，同一个声明里新冒出另一种用法（例：防过期回调的代次被拿去拼 id）是新的一处。
const Map<String, String> processLocalIdGuardCounters = <String, String>{
  '../packages/fushi_engine/lib/srs/text/srs_xlsx_writer.dart#SrsXlsxWriter._writeRow:_row(interpolated)':
      'spreadsheet row number written into the sheet XML',
  '../packages/fushi_engine/lib/srs/text/srs_xlsx_writer.dart#SrsXlsxWriter._writeRow:_row(interpolated #2)':
      'spreadsheet row number written into a cell reference',
  '../packages/fushi_engine/lib/srs/text/srs_xlsx_writer.dart#SrsXlsxWriter._endSheet:_row(interpolated)':
      'last spreadsheet row, end of the filter range',
  '../packages/fushi_server/lib/src/admin/word_audio_settings.dart#parseWordAudioSettingsUpdate:online(value)':
      'count of online sources checked against the limit',
  // 浏览内核回忆率表的缓存钥匙：RWKV 服务换过几次，只用来判缓存失效，不是身份。
  '../packages/fushi_engine/lib/srs/srs_db_store.dart#SrsDbStore._browseRecallKey:_rwkvAttached(interpolated)':
      'cache-invalidation key part (RWKV attach count), never leaves the process',
  // 搜索代次：只在进程内比较「这次回调是不是过期的」，不进任何回包。
  'lib/src/ops/ctl_ai_download_session.dart#CtlMediaAcquisitionSession._cancel:_generation(counter)':
      'stale-callback guard, never leaves the process',
  'lib/src/ops/ctl_ai_download_session.dart#CtlMediaAcquisitionSession._startSearch:_generation(counter)':
      'stale-callback guard, never leaves the process',
  'lib/src/ops/ctl_ai_download_session.dart#CtlMediaAcquisitionSession.act:_generation(counter)':
      'stale-callback guard, never leaves the process',
  'lib/src/ops/ctl_ai_download_session.dart#CtlMediaAcquisitionSession.close:_generation(counter)':
      'stale-callback guard, never leaves the process',
  // 会话状态的版本号：同一个会话对象的「变没变」，不是给某个对象发的身份；
  // 会话随进程结束而关闭。
  'lib/src/ops/ctl_ai_download_session.dart#CtlMediaAcquisitionSession._changed:_revision(counter)':
      'state revision of one live session object, not an identity',
  'lib/src/lookup/gal_attached_text_controller.dart#GalAttachedTextController._logCalibrationState:_textGeneration(interpolated)':
      'stale-callback generation, printed in a debug log line',
  'lib/src/lookup/gal_attached_text_controller.dart#GalAttachedTextController._logCalibrationState:_calibrationLogCount(interpolated)':
      'debug log line counter',
  // 漫画页图诊断窗口的统计量（页数 / 降采样数 / 在飞数）：只拼进内存采样时间轴的
  // `mpg=[…]` 一行，数的是次数，不是给任何对象发的身份。
  'lib/src/diagnostics/manga_page_diag.dart#MangaPageDiag.probe:_pages(interpolated)':
      'diagnostic window tally (page requests), printed in a memory timeline line',
  'lib/src/diagnostics/manga_page_diag.dart#MangaPageDiag.probe:_fitted(interpolated)':
      'diagnostic window tally (downsampled pages), printed in a memory timeline line',
  'lib/src/diagnostics/manga_page_diag.dart#MangaPageDiag.probe:_raw(interpolated)':
      'diagnostic window tally (pages served raw), printed in a memory timeline line',
  'lib/src/diagnostics/manga_page_diag.dart#MangaPageDiag.probe:_rawNoFit(interpolated)':
      'diagnostic window tally (raw because no fit was needed), printed in a memory timeline line',
  'lib/src/diagnostics/manga_page_diag.dart#MangaPageDiag.probe:_fitFailed(interpolated)':
      'diagnostic window tally (downsample failures), printed in a memory timeline line',
  'lib/src/diagnostics/manga_page_diag.dart#MangaPageDiag.probe:_active(interpolated)':
      'diagnostic gauge (in-flight page requests), printed in a memory timeline line',
  // 给 Mihon 运行时的翻页请求号：一次阅读会话内配对请求 / 回调，不出进程。
  'lib/src/media/manga/mihon/mihon_library_adapter.dart#MihonLibraryAdapter.mihonPageRequestId:_nextPageRequestId(interpolated)':
      'request id pairing page requests with the source runtime, in process',
  // hook 事件流的序号：界面按它去重 / 排序，操作层回包不带它。
  'lib/src/mining/gal_hook_session_controller.dart#GalHookSessionController._record:_eventId(id)':
      'sequence number of in-process hook events, not on the wire',
  // 同步任务板的句柄号：只给界面按它认行，操作层 / 管理 API 都不引用任务板。
  'lib/src/sync/sync_task_board.dart#_SyncTaskBoard.begin:_nextId(id)':
      'UI row handle on the sync task board, not reachable from ops',
  'lib/src/sync/texthooker_service.dart#TexthookerService.appendLine:_nextId(interpolated)':
      'line id is <microseconds>-<seq>: time-based, cannot repeat after restart',
  '../packages/fushi_audio/lib/src/audiobook/favorite_sentence_repository.dart#FavoriteSentence._generateFavoriteId:_idCounter(interpolated)':
      'persisted highlight id is hl_<microseconds>_<seq>: time-based',
  '../packages/fushi_core/lib/src/database/database.dart#generateEpubBookUid:_epubBookUidCounter(interpolated)':
      'persisted book uid is book_<microseconds>_<seq>: time-based',
  '../packages/fushi_core/lib/src/database/db_disk_space.dart#dbVolumeIsOutOfSpace:_probeSerial(interpolated)':
      'temporary probe file name',
  '../packages/fushi_engine/lib/media/audiobook/audiobook_transcribe_import_queue.dart#AudiobookTranscribeImportQueue.enqueue:_idSeq(interpolated)':
      'persisted queue id is <milliseconds>-<seq>: time-based',
  '../packages/fushi_engine/lib/media/cover_file_writer.dart#copyCoverFileAtomically:_temporarySerial(interpolated)':
      'temporary file name suffix',
  '../packages/fushi_engine/lib/media/cover_file_writer.dart#stagedCoverPath:_temporarySerial(interpolated)':
      'temporary file name suffix',
  '../packages/fushi_engine/lib/media/cover_file_writer.dart#writeCoverBytesAtomically:_temporarySerial(interpolated)':
      'temporary file name suffix',
  '../packages/fushi_engine/lib/media/video/metadata/video_work_claim_snapshot.dart#_FileJournal._stage:_next(interpolated)':
      'staging file name inside one snapshot directory',
  '../packages/fushi_engine/lib/sync/fushi_sync_server.dart#ExportPackageCache._produce:_seq(interpolated)':
      'temporary export file name',
  // 有声书一次安装的版本目录 `rev-<微秒>-<序号>`：路径落库，时间戳保证重启后不重名；
  // 没有谁拿这个名字回来查进程内的对象。
  '../packages/fushi_engine/lib/sync/sync_asset_package_service.dart#_StagedAudiobook.use:_sequence(interpolated)':
      'version directory name is rev-<microseconds>-<seq>: time-based',
  '../packages/fushi_engine/lib/tts/render/tts_render_queue.dart#TtsRenderQueue.enqueue:_idSeq(interpolated)':
      'persisted render job id is <milliseconds>-<seq>: time-based',
  '../packages/fushi_music/lib/src/plugin/plugin_instance.dart#MusicPluginInstance._storageWrite:_storageWrites(interpolated)':
      'temporary file name suffix',
  '../packages/fushi_music/lib/src/plugin/plugin_manager.dart#LocalMusicPluginManager._writeEnabled:_stateWrites(interpolated)':
      'temporary file name suffix',
  '../packages/fushi_music/lib/src/scan_wire.dart#_Reader._need:_pos(interpolated)':
      'byte offset of a parser, printed in an error message',
  // 只经传递 import 可达的（同上）。
  '../packages/fushi_engine/lib/ai/mcp_client/mcp_client_session.dart#McpClientSession._message:_nextId(id)':
      'JSON-RPC request id within one MCP client connection, pairs replies in process',
  '../packages/fushi_engine/lib/anki_sync/fushi_anki_sync_client.dart#FushiAnkiSyncClient._call:_nextId(id)':
      'request id pairing replies on one sync connection, in process',
  '../packages/fushi_engine/lib/epub/epub_storage.dart#EpubStorage.nextStagingDirName:_stagingSeq(interpolated)':
      'staging directory name suffix (<milliseconds>-<seq>)',
  '../packages/fushi_engine/lib/media/video/metadata/anidb_udp_file_client.dart#AnidbUdpFileClient._request:_tag(interpolated)':
      'AniDB UDP request tag pairing replies within one UDP session',
  '../packages/fushi_engine/lib/media/video/scraper/cover_meta_store.dart#CoverMetaStore._persist:_tempSerial(interpolated)':
      'temporary file name suffix',
  '../packages/fushi_engine/lib/srs/srs_browse.dart#SrsBrowseSession.SrsBrowseSession:_owners(interpolated)':
      'browse session owner key handed to the in-process SRS kernel',
  '../packages/fushi_engine/lib/sync/local_library_host_service/manga.part.dart#LocalMangaLibraryHost._fetchOnlinePage:_onlinePageStagingSeq(interpolated)':
      'temporary page staging file name suffix',
  '../packages/fushi_engine/lib/tts/local/irodori_voice_pack_provider.dart#_IrodoriVoicePackProvider.synthesizeDirected:_seq(interpolated)':
      'batch job id for one request to the local TTS worker, paired in process',
  '../packages/fushi_engine/lib/utils/misc/atomic_text_file.dart#temporaryFileForAtomicWrite:_temporarySequence(interpolated)':
      'temporary file name suffix',
  // 跨 isolate 请求 / 回信的唯一实现（BUG-5640）：各 worker 的请求配对号都由它发，号只在
  // 同一进程的两个 isolate 之间配对回信。
  '../packages/fushi_isolate_reply/lib/fushi_isolate_reply.dart#PendingIsolateReplies.open:_next(id)':
      'request id pairing isolate requests with replies, in process',
  'lib/src/ai/agent/remote_ai_agent_session.dart#RemoteAiAgentSession._markUnavailable:_noticeSeq(interpolated)':
      'local notice entry id in this client\'s transcript, never sent to the host',
  'lib/src/anki/ankimobile_repository.dart#_AnkiMobileMediaServer.addFile:_nextId(id)':
      'media slot in the URL of the local AnkiMobile media server, valid while that server runs',
  'lib/src/lookup/gal_ingame_lookup_controller.dart#GalIngameLookupController._terminateCurrentLookup:_sessionRouteEpoch(interpolated)':
      'stale-callback epoch, printed in a debug log line',
  'lib/src/lookup/gal_line_tts_settings_page.dart#_GalLineTtsRulesPageState._fixSection:_generation(interpolated #2)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/lookup/gal_line_tts_settings_page.dart#_GalLineTtsRulesPageState._fixSection:_generation(interpolated #3)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/lookup/gal_line_tts_settings_page.dart#_GalLineTtsRulesPageState._fixSection:_generation(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/lookup/gal_line_tts_settings_page.dart#_GalLineTtsRulesPageState._ruleSection:_generation(interpolated #2)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/lookup/gal_line_tts_settings_page.dart#_GalLineTtsRulesPageState._ruleSection:_generation(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/lookup/gal_line_tts_settings_page.dart#_GalLineTtsRulesPageState._speakerSection:_generation(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/lookup/gal_line_tts_settings_page.dart#_GalLineTtsRulesPageState.build:_generation(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/lookup/gal_line_tts_voice_overrides_page.dart#_GalLineTtsVoiceOverridesPageState.build:_generation(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/lookup/global_lookup_controller.dart#GlobalLookupController._nextFrameId:_frameSeq(interpolated)':
      'popup frame id within the lookup stack, in process',
  'lib/src/media/manga/discovery/manga_discovery_page.dart#_MangaDiscoveryPageState._buildSelectedSource:_generation(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/media/manga/mihon/android_mihon_runtime.dart#AndroidMihonRuntime.fetchImage:_imageRequestSequence(interpolated)':
      'image request id paired with the Mihon runtime, in process',
  'lib/src/media/manga/mihon/desktop_mihon_runtime.dart#DesktopMihonRuntime.fetchImage:_imageRequestSequence(interpolated)':
      'image request id paired with the Mihon sidecar of this run',
  'lib/src/media/manga/reader/online_manga_reader_session.dart#OnlineMangaReaderSession.open:_sessionSequence(interpolated)':
      'temporary chapter cache directory name suffix',
  'lib/src/media/manga/web/web_comic_scanner.dart#WebComicScanDriver.scan:_counter(interpolated)':
      'scan request id paired with the page script in one webview',
  'lib/src/media/novel/online_book/online_novel_chapter_loader.dart#writeOnlineNovelFileAtomically:_tempSeq(interpolated)':
      'temporary file name suffix',
  'lib/src/media/tracking/plugin/tracking_plugin_manager.dart#TrackingPluginManager._writeState:_stateWrites(interpolated)':
      'temporary file name suffix',
  'lib/src/media/video/graphic_subtitle_ocr.dart#GraphicSubtitleOcrSession._recognizeOne:_frameSeq(interpolated)':
      'frame name handed to the OCR engine within one session',
  'lib/src/media/video/graphic_subtitle_ocr.dart#GraphicSubtitleOcrSession._recognizeSubtitleLocal:_frameSeq(interpolated)':
      'frame name handed to the OCR engine within one session',
  'lib/src/media/video/subtitle/remote_video_subtitle_service.dart#RemoteVideoSubtitleService._run:_seq(interpolated)':
      'job id is <microseconds>_<seq>: time-based',
  'lib/src/media/video/video_audio_output_recovery.dart#VideoAudioOutputRecovery._attempt:_attempts(interpolated)':
      'retry attempt count, printed in a log line',
  'lib/src/media/video/video_graphic_subtitle_regions.dart#GraphicSubtitleTrackExtractionHub._start:_seq(interpolated)':
      'work file name is <microseconds>_<seq>: time-based',
  'lib/src/media/video/video_player_controller.dart#VideoPlayerController._writeLuaSubtitleMirrorFile:_luaSubtitleMirrorFileSeq(interpolated)':
      'temporary subtitle mirror file name suffix',
  'lib/src/media/video/video_thumbnail_preview_controller.dart#OffscreenVideoFrameGrabber._grabViaFfmpeg:_ffmpegSeq(interpolated)':
      'temporary frame file name suffix',
  'lib/src/media/video/web_video_seek_ledger.dart#WebVideoSeekLedger.begin:_seq(id)':
      'in-flight seek command id, compared in process',
  'lib/src/mining/pending_mine_overwrites.dart#PendingMineOverwrites.addStarted:_nextAddId(id)':
      'in-flight background write id, compared in process',
  'lib/src/mining/tyrano_dom/tyrano_dom_cdp.dart#CdpConnection.send:_nextId(id)':
      'CDP message id within one DevTools connection',
  'lib/src/pages/implementations/crop_image_dialog_page.dart#_newCropFile:_cropSerial(interpolated)':
      'temporary crop output file name is <microseconds>_<seq> inside the per-process scratch directory',
  'lib/src/pages/implementations/dictionary_popup_webview.dart#DictionaryPopupWebViewState._callbackFor:_renderToken(interpolated)':
      'stale-render token, printed in a debug log line',
  'lib/src/pages/implementations/kavita/kavita_books_view.dart#_KavitaBooksViewState._loadMore:_libraryIndex(id)':
      'index into the fetched library list; the id sent is the server library id',
  'lib/src/pages/implementations/media_server/media_server_home_view.dart#_MediaServerHomeViewState._buildBody:_generation(interpolated #2)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/pages/implementations/media_server/media_server_home_view.dart#_MediaServerHomeViewState._buildBody:_generation(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/pages/implementations/media_server/media_server_home_view.dart#_MediaServerHomeViewState._buildSkeleton:_generation(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/pages/implementations/media_server/media_server_server_list_view.dart#_MediaServerListViewState._buildBody:_epoch(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/pages/implementations/media_server/media_server_server_list_view.dart#_MediaServerListViewState._buildEmpty:_epoch(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/pages/implementations/media_server/media_server_server_list_view.dart#_MediaServerListViewState._buildList:_epoch(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/pages/implementations/media_server/media_server_server_list_view.dart#_MediaServerListViewState._buildSkeleton:_epoch(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/pages/implementations/music/music_plugin_browse_pages.dart#_MusicPluginBrowseListPageState._buildPage:_queryRevision(interpolated #2)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/pages/implementations/music/music_plugin_browse_pages.dart#_MusicPluginBrowseListPageState._buildPage:_queryRevision(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/pages/implementations/srs/srs_browse_page.dart#_SrsBrowsePageState._refreshMeta:_revision(interpolated)':
      'query revision in a UI memo key, in process',
  'lib/src/pages/implementations/srs/srs_card_face.dart#_SrsWebCardFaceState._noteViewCreated:_liveFaces(interpolated)':
      'live view count, printed in a debug log line',
  'lib/src/pages/implementations/srs/srs_card_face.dart#_SrsWebCardFaceState._noteViewCreated:_viewsCreated(interpolated)':
      'created view count, printed in a debug log line',
  'lib/src/pages/implementations/srs/srs_html_card_view.dart#_Painter.block:_detailsIndex(interpolated)':
      'per-build ordinal used in a ValueKey',
  'lib/src/pages/implementations/srs/srs_visual_template_panel.dart#_SrsVisualTemplatePanelState._props:_generation(interpolated #2)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/pages/implementations/srs/srs_visual_template_panel.dart#_SrsVisualTemplatePanelState._props:_generation(interpolated)':
      'widget rebuild generation used in a ValueKey',
  'lib/src/pages/implementations/texthooker_page.dart#_TexthookerPageState._buildLiveLinesPanel:_unreadLines(interpolated)':
      'unread line count shown in the UI',
  'lib/src/platform/mobile/ios_background_download.dart#IosBackgroundDownloadTransport.download:_sequence(interpolated)':
      'download id is dict-<microseconds>-<seq>: time-based',
  'lib/src/second_screen/second_screen_pipe.dart#SecondScreenPipe.send:_spillCount(interpolated)':
      'spill file name is <microseconds>-<seq>: time-based',
  'lib/src/shortcuts/global_shortcuts_portal.dart#DBusGlobalShortcutsPortal._nextToken:_tokenSerial(interpolated)':
      'portal handle token behind a random per-process prefix',
  'lib/src/srs/srs_import_task.dart#SrsImportController.enqueueJob:_nextId(id)':
      'import task row id for the in-app task bar, never leaves the process',
  'lib/src/sync/game_stream_companion_bridge.dart#GameStreamCompanionLink.request:_nextId(id)':
      'request id pairing replies on one companion channel',
  'lib/src/sync/interconnect_host_client.dart#InterconnectHostClient.requestId:_sequence(interpolated)':
      'request id is <microseconds>-<seq>: time-based',
  'lib/src/sync/sync_orchestrator.dart#SyncOrchestrator._tmpFile:_tmpCounter(interpolated)':
      'temporary file name suffix',
  'lib/src/sync/video_remote_host.dart#VideoRemoteHost._refresh:_serial(interpolated)':
      'remote session id is <microseconds>_<seq>: time-based',
  'lib/src/utils/misc/windows_speech_worker.dart#WindowsSpeechWorker.request:_nextId(id)':
      'request id pairing replies from the speech worker process of this run',
  'lib/src/web_browser/features/extension_host/web_browser_extension_host_feature.dart#WebBrowserExtensionHostFeature.request:_requestSeq(interpolated)':
      'request id paired with the extension script in one webview',
  'lib/src/web_browser/tab_view/web_browser_incognito_profile.dart#WebBrowserIncognitoProfiles.sessionProfileName:_serial(interpolated)':
      'incognito profile name is <prefix><microseconds>_<seq>: time-based',
  'lib/src/web_browser/tabs/web_browser_tabs_controller.dart#WebBrowserTabsController._newId:_nextId(interpolated)':
      'tab id is t<microseconds>_<seq>: time-based',
  'lib/src/webview/webview_death_guard.dart#WebViewDeathGuard._handle:_deathCount(interpolated)':
      'crash count, printed in a diagnostic report',
  'lib/src/webview/webview_death_guard.dart#WebViewDeathGuard.rebuildKey:_epoch(interpolated)':
      'webview rebuild generation used in a Key',
  // 解不开的路径值计数：只拼进诊断日志，不是任何对象的 id（第 3 批 StoredPath）。
  '../packages/fushi_core/lib/src/storage/stored_path_values.dart#PathValueReadDiagnostics.record:_undecodable(interpolated)':
      'diagnostic count in a debug log line',
  'lib/src/diagnostics/jank_black_box.dart#JankBlackBox._onEpisodeClosed:_suppressed(interpolated)':
      'count of suppressed stutter episodes, printed in a diagnostics file',
  'lib/src/diagnostics/manga_ocr_diag.dart#MangaOcrJobDiagTrace.begin:_nextId(id)':
      'diagnostic trace label of one OCR job, printed in debug logs only',
  'lib/src/diagnostics/manga_ocr_diag.dart#MangaOcrJobDiagTrace.ended:_pages(interpolated)':
      'page count of one OCR job, printed in a debug log line',
  'lib/src/media/manga/reader/page/manga_reader_ocr_controller.dart#MangaReaderOcrController._diagTurn:_diagBacklog(interpolated)':
      'backlog size printed in a debug log line',
  'lib/src/media/manga/reader/page/manga_reader_ocr_controller.dart#MangaReaderOcrController._diagApplied:_diagBacklog(interpolated)':
      'backlog size printed in a debug log line',
  'lib/src/platform/gal_hook_text_overlay_channel.dart#GalHookTextOverlayChannel.flashNotice:_noticeSeq(id)':
      'tap-callback id pairing the single native flash notice with its Dart handler, in process (the overlay is a local window)',
};

/// 「字母前缀 + 集合长度」形状的字符串（键：`<文件>#<所在声明>(length id)`，同一个声明里
/// 第 n 处记 `(length id #n)`；不带字面量原文与集合名）：它是什么。
const Map<String, String> processLocalIdGuardLengthIds = <String, String>{
  // 导出包清单里系列的序号：写进包文件，包内自洽，不是进程内对象的 id。
  '../packages/fushi_engine/lib/ai/wire/anthropic_wire_adapter.dart#AnthropicWireAdapter.parseToolCalls(length id)':
      'fallback tool-call id when the provider omits one: index within one model response, paired only inside that response',
  '../packages/fushi_engine/lib/ai/wire/gemini_wire_adapter.dart#GeminiWireAdapter.parseToolCalls(length id)':
      'fallback tool-call id when the provider omits one: index within one model response, paired only inside that response',
  '../packages/fushi_engine/lib/ai/wire/openai_wire_adapter.dart#OpenAiWireAdapter.parseToolCalls(length id)':
      'fallback tool-call id when the provider omits one: index within one model response, paired only inside that response',
  // 没有 OPF（解析失败又没有书行）时按目录扫出来的章节：id 是它在按文件名排序后的
  // 书脊里的位置，由解压目录内容决定、每次开书按同一顺序重算，不是给进程内对象发的号
  // （86b036aeb7 把这段从阅读器页面搬进引擎的 OpenedEpubBook）。
  '../packages/fushi_engine/lib/epub/opened_epub_book.dart#OpenedEpubBook._bookFromDirectoryScan(length id)':
      'spine position of a fallback chapter, derived from the extracted book directory; same book -> same ids across restarts',
  'lib/src/media/manga/audio/manga_audio_package_export.dart#planMangaAudioPackageExport(length id)':
      'series ordinal inside one exported package manifest',
  'lib/src/media/novel/online_book/lnreader_epub_assembler.dart#LnReaderEpubAssembler.build(length id)':
      'OPF image manifest ordinal scoped to the assembled EPUB file',
};
