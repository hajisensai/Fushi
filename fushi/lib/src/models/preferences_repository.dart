import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show kDefaultReadingIdleTimeout, kStudyIdleTimeoutPrefKey;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/dictionary/dictionary_hidden_prefixes.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show DictionaryUpdateInterval, FushiDicts, HeadwordMatch;
import 'package:fushi/src/mining/metadata/galgame_source_credentials.dart';
import 'package:fushi/src/models/dictionary_page_mode.dart';
import 'package:fushi/src/mining/gal_mining_settings.dart';
import 'package:fushi/src/mining/untimed_sentence_audio.dart';
import 'package:fushi/src/models/prefs_core_access.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart'
    show
        kAudiobookImagePauseSecPref,
        kAudiobookRelistenNormalSpeedPref,
        kDesktopCloseToTrayPref,
        kFloatingBallIdleOpacityPref,
        kFloatingBallSizePref,
        kMiningUntimedAudioModePref,
        kMiningUntimedAudioWindowMsPref,
        kMusicDeviceLibraryHiddenPref,
        kMusicLyricsAlignPref,
        kMusicLyricsBackdropBlurPref,
        kMusicLyricsFontScalePref,
        kMusicLyricsInactiveLinesPref,
        kMusicLyricsSyllableHighlightPref,
        kMusicPlayOpensPlayerPref,
        kMusicLyricsLineSweepPref,
        kSrsReviewTtsPref;
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi_engine/sync/local_audio_library_store.dart'
    show reclaimLocalAudioCopies;
import 'package:fushi/src/stats/stat_window.dart';
import 'package:fushi_engine/ai/ai_settings.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart'
    show
        SentenceAudioEncoderSupport,
        SentenceAudioFormat,
        kMiningAudioFormatPrefKey,
        miningAudioFormatChoiceOf,
        miningAudioFormatOf;
import 'package:fushi_engine/media/tracking/media_tracking_service.dart'
    show kBangumiAccessTokenPref;
import 'package:fushi_engine/srs/sync2/srs_folder_location.dart';
import 'package:fushi_engine/srs/sync2/srs_host_directory.dart'
    show srsInterconnectLocationIds, srsInterconnectLocationOf;
import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart';
import 'package:fushi_engine/sync/remote_mining_target.dart'
    show RemoteMiningTarget;
import 'package:fushi_engine/profile/profile_document.dart'
    show kProfileSettingCategoryPref;
import 'package:fushi_engine/media/video/acquisition/video_acquisition_prefs.dart';
import 'package:fushi_engine/media/video/video_subtitle_inherit.dart'
    show RemoteSubtitleChoiceDescriptor;
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart'
    show kLookupChineseScriptVariantsPrefKey;
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/mcp_client/mcp_client_config.dart';
import 'package:fushi_engine/ai/web_search.dart' show WebSearchConfig;
import 'package:fushi_engine/ai/web_knowledge.dart'
    show
        WebKnowledgeSite,
        encodeWebKnowledgeCustomSites,
        kBuiltinWebKnowledgeSites,
        kLegacyWebKnowledgeSiteIds,
        parseWebKnowledgeCustomSites,
        parseWebKnowledgeEnabledIds;
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi/src/models/preference_keys.dart'
    show
        kAiAgentWebSearchAllow,
        kAiAgentWebSearchOff,
        kAiAgentWebSearchPref,
        kAiWebSearchPageFetchAllow,
        kAiWebSearchPageFetchDeny,
        kAiWebSearchPageFetchPref,
        kLibraryManualOrderPrefKeyPrefix,
        kMihonExtensionAutoUpdatePref,
        kWhatsNewCardDismissedVersionPrefKey,
        kWhatsNewSeenSeqPrefKey,
        kWhatsNewSeenVersionPrefKey;
import 'package:fushi/src/models/library_grid_columns.dart';
import 'package:fushi/src/stats/study_goal_record.dart';
import 'package:fushi_engine/stats/study_goal_language.dart'
    show StudyGoalUnitChoice;
import 'package:fushi/src/utils/misc/platform_utils.dart' show WindowSizeClass;
import 'package:fushi/src/utils/adaptive/nav_bar_style.dart';
import 'package:fushi/src/ai/ai_saved_prompts.dart';
import 'package:fushi/src/ai/ai_srs_field_actions.dart'
    show
        AiSrsFieldActionStore,
        AiSrsFieldActions,
        decodeAiSrsFieldActions,
        encodeAiSrsFieldActions;
import 'package:fushi/src/dictionary/dict_style_rules.dart';
import 'package:fushi/src/floating_ball/floating_ball_config.dart';
import 'package:fushi/src/reader/reader_floating_ball.dart';
import 'package:fushi/src/media/video/download/video_download_target_source.dart'
    show kVideoDownloadTargetSourceIdPrefKey;
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_display_options.dart';
import 'package:fushi/src/media/music/music_resume.dart';
import 'package:fushi/src/media/audiobook/audiobook_image_pause.dart';
import 'package:fushi/src/media/audiobook/audiobook_jump_threshold.dart';
import 'package:fushi/src/media/listening_reminder.dart'
    show kListeningReminderMinutesDefault, normalizeListeningReminderMinutes;
import 'package:fushi/src/media/discovery/alist_site_config.dart';
import 'package:fushi/src/media/discovery/audiobookshelf_server_config.dart';
import 'package:fushi/src/media/discovery/opds_server_config.dart';
import 'package:fushi_engine/media/audiobook/audiobookshelf/audiobookshelf_models.dart'
    show AudiobookshelfTokens;
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_folder_memory.dart';
import 'package:fushi/src/media/video/video_resume.dart';
import 'package:fushi/src/utils/misc/jump_history.dart'
    show migrateLegacyJumpPillAutoHide;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_layout.dart';
import 'package:fushi/src/lookup/popup_ui_scale.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart'
    show MineToastStatus, mineToastShown;
import 'package:fushi/src/sync/sync_repository.dart'
    show FushiClientUrl, SyncRepository;
import 'package:fushi/src/sync/hidden_remote_book.dart'
    show
        HiddenRemoteBook,
        decodeHiddenRemoteBooks,
        encodeHiddenRemoteBooks,
        hiddenRemoteBookKey;
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteBookInfo;
import 'package:fushi_engine/sync/host_identity.dart' show HostIdentityBook;
import 'package:fushi/src/sync/host_keyed_scope.dart' show HostKeyedScope;
import 'package:fushi/src/sync/host_keyed_state.dart'
    show
        kHiddenRemoteBooksPrefKey,
        kSrsDisabledLocationsPrefKey,
        kSrsLocationKeysPrefKey;
import 'package:fushi/src/media/manga/mihon/mihon_cover_cache.dart'
    show
        kMangaCoverCacheDefaultMaxAgeDays,
        kMangaCoverCacheMaxDays,
        kMangaCoverCacheMinDays;
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart'
    show kMangaOcrMaxSelectableTasks;
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart'
    show kDefaultMangaOcrLocalModel, MangaOcrLocalModel;
import 'package:fushi_engine/media/music/apple_music/apple_music_catalog_client.dart'
    show appleMusicStorefrontForCountry, normalizeAppleMusicStorefront;
import 'package:fushi_engine/media/music/server/subsonic_server_config.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/torznab_client.dart';
import 'package:fushi_engine/media/video/download/video_resource_prefs.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/sync/ai_relay_routes.dart'
    show kInterconnectAiRelayEnabledPref, readInterconnectAiRelayEnabled;
import 'package:fushi_engine/sync/interconnect_transcode_prefs.dart';
import 'package:fushi_engine/sync/game_stream/game_stream_protocol.dart'
    show GameStreamVideoSettings;
import 'package:fushi/src/models/game_stream_button_profile.dart';
import 'package:fushi/src/models/game_stream_lookup_layout.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart'
    show kLookupPopupDefaultHeight, kLookupPopupDefaultWidth;
import 'package:fushi/src/media/video/dandanplay_client.dart';
import 'package:fushi/src/media/video/media_server/media_server_browser.dart'
    show MediaServerVersionMemory, mediaServerVersionMemory;
import 'package:fushi_engine/ai/ai_key_rotation.dart'
    show AiKeyHealth, AiKeyHealthStore, AiKeyHealthUpdate, aiKeyHealthStore;
import 'package:fushi_engine/media/video/download/video_download_path_mapping.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/subtitle/open_subtitles_client.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart'
    show MossBackendPreference, VideoSubtitleSegmenterMode;
import 'package:fushi/src/media/video/video_danmaku_model.dart';
import 'package:fushi/src/media/video/video_hdr_output.dart'
    show VideoHdrOutputMode, kVideoHdrOutputPref;
import 'package:fushi/src/media/video/video_orientation_policy.dart'
    show VideoEntryOrientation;
import 'package:fushi/src/media/video/video_control_customization.dart';
import 'package:fushi/src/reader/eink_full_refresh.dart';
import 'package:fushi/src/reader/reader_control_layout.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/src/media/video/video_remote_control_layout.dart';
import 'package:fushi/src/stats/reader_study_clock_start_mode.dart';
import 'package:fushi/src/media/video/video_custom_action_bindings.dart';
import 'package:fushi/src/media/video/video_immersive_mode.dart';
import 'package:fushi/src/media/video/video_immersive_control_layout.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_stage_plan.dart'
    show MusicAssRenderPreference;
import 'package:fushi/src/models/home_dashboard_panel.dart';
import 'package:fushi/src/models/home_widget_layout.dart'
    show HomeWidgetLayout, decodeHomeWidgetLayout, encodeHomeWidgetLayout;
import 'package:fushi/src/srs/srs_card_appearance.dart' show SrsCardAppearance;
import 'package:fushi/src/srs/srs_review_gestures.dart'
    show SrsReviewGestureMap;
import 'package:fushi/src/srs/srs_review_layout.dart'
    show SrsReviewImageSize, SrsReviewReplayButton;
import 'package:fushi/src/sync/fushi_api_access_policy.dart';
import 'package:fushi_engine/mining/mining_destination.dart'
    show MiningDestinationChoiceState;
import 'package:fushi_engine/srs/srs_mining_target.dart'
    show SrsMiningDestination, SrsMiningTarget;
import 'package:fushi/src/media/video/video_playlist_order.dart';
import 'package:fushi/src/media/video/video_lua_capability.dart';
import 'package:fushi/src/media/video/video_clip_export_preferences.dart';
import 'package:fushi/src/media/video/video_screenshot_destination.dart';
import 'package:fushi/src/mining/video_online_mining_mode.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart'
    show normalizeAdvancedMiningAudioNudgeStepMs;
import 'package:fushi_engine/mining/sentence_audio_source.dart'
    show SentenceAudioSourcePick;
import 'package:fushi/src/media/video/video_subtitle_mask_config.dart';
import 'package:fushi/src/utils/derived_value_listenable.dart';
import 'package:fushi/src/media/video/video_subtitle_obscure_mode.dart';
import 'package:fushi/src/media/video/video_pause_ocr_scope.dart';
import 'package:fushi/src/media/audiobook/mining_audio_clip.dart'
    show kMiningHeadPadMs, kMiningPadMaxMs, kMiningTailPadMs;
import 'package:fushi/src/mining/galgame_library.dart';
// 迁移判据要用「这个存量代理地址归一得出来吗」，与 applyAppProxy 同一份实现，
// 不在这里重写一遍（重写就会漂移，而漂移的后果是存量用户升级即断网）。
import 'package:fushi/src/utils/net/github_mirrors.dart'
    show gitHubMirrorsEnabledReader;
import 'package:fushi_engine/utils/net/app_proxy.dart'
    show
        appUserProxyModeReader,
        appUserProxyPasswordReader,
        appUserProxyReader,
        appUserProxyUsernameReader,
        kProxyModeAuto,
        kProxyModeDirect,
        kProxyModeManual,
        normalizeUserProxyHostPort;
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show
        MiningAnimatedFormat,
        MiningClipFormat,
        MiningStillFormat,
        VideoMiningImageMode;
import 'package:fushi/src/models/audio_source_config.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show MiningMediaCompression, miningAnimatedPlayOnceReader;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/update_check_cache.dart';
import 'package:fushi/src/media/manga/manga_swipe_thresholds.dart';
import 'package:fushi/src/media/manga/manga_view_prefs.dart';
import 'package:fushi/src/media/manga/library/manga_resume_point.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/ocr/screen_ocr_engine.dart';
import 'package:fushi/src/ocr/screen_ocr_language.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
// 类型化读（prefOf / prefOrNull）跟着仓库走：拿到 PreferencesRepository 的地方就能类型化读。
export 'package:fushi_engine/foundation/pref_store.dart' show TypedPrefRead;
import 'package:fushi/src/platform/host_platform.dart';

/// 视频画面缩放/比例模式（作用于 Flutter 层 [Video] widget 的 [BoxFit]，TODO-152 子B）。
///
/// 与 mpv 内置几何（`video_setting_mpv_aspect`/`zoom`/`panscan`）是两个不同层：这里只决定
/// 解码后的画面如何映射进媒体框，不改 mpv 渲染管线。窗口模式与全屏路由共用本偏好。
/// - [cover]：保持比例铺满媒体框、超出部分裁切（无 letterbox/pillarbox 黑边）。
/// - [contain]：默认。保持比例完整显示，比例不匹配时上下/左右补黑边（画面缩窄时
///   加黑，即用户要的「适应」）。
/// - [fill]：拉伸填满整个媒体框、不保持比例（变形）。
enum VideoFitMode {
  cover('cover'),
  contain('contain'),
  fill('fill');

  const VideoFitMode(this.storageValue);

  final String storageValue;

  static VideoFitMode fromStorage(String value) {
    for (final VideoFitMode mode in VideoFitMode.values) {
      if (mode.storageValue == value) return mode;
    }
    return VideoFitMode.contain;
  }
}

/// 把 [VideoFitMode] 映射成 Flutter [BoxFit]（纯函数，是窗口/全屏 [Video] fit 与单测的
/// 共享真相源）。穷举枚举无 default 分支，新增模式编译期强制补齐。
BoxFit videoFitModeToBoxFit(VideoFitMode mode) {
  switch (mode) {
    case VideoFitMode.cover:
      return BoxFit.cover;
    case VideoFitMode.contain:
      return BoxFit.contain;
    case VideoFitMode.fill:
      return BoxFit.fill;
  }
}

/// [PreferencesRepository.aiAgentExecutor] 的取值：本机执行 / 远端（下载执行设备）执行。
const String kAiAgentExecutorLocal = 'local';
const String kAiAgentExecutorRemote = 'remote';

/// 「新下载任务交给哪台互联 host 执行」的偏好键（空 = 本机）。
/// 设备本地（见 `SyncRepository.deviceLocalPrefKeys`）。
const String kDownloadExecutionHostPrefKey = 'download_execution_host';

/// 主机侧「允许已配对设备从游戏库远程启动游戏并串流」。默认关：开启即允许配对
/// 设备在本机起进程。设备本地（见 `SyncRepository.deviceLocalPrefKeys`），不能随
/// 备份把这扇门带到另一台电脑上。
const String kGameStreamRemoteLaunchPrefKey = 'game_stream_remote_launch';

/// 接收端的串流参数，只存与默认值不同的字段（`toOverridesJson`）：没动过的
/// 字段一律跟随当前默认，默认值改了对所有人生效。旧键 `game_stream_video_settings`
/// 存的是整张表（连隐式默认一起固化），已弃用不读。
const String kGameStreamVideoSettingsPrefKey = 'game_stream_video_overrides';

/// 串流页查词栏的尺寸（侧边栏宽度 + 台词区高度，JSON）。设备本地（见
/// `SyncRepository.deviceLocalPrefKeys`）：合适的尺寸取决于这台设备的屏幕，
/// 平板上调大的值随备份到手机 / 电脑只会不合身。
const String kGameStreamLookupLayoutPrefKey = 'game_stream_lookup_layout';

/// 串流时实体手柄按键的映射（只存改过的键，JSON）。设备本地（见
/// `SyncRepository.deviceLocalPrefKeys`）：有哪些键、哪个键顺手取决于这台设备
/// 的手柄，掌机上的映射恢复到手机上没有意义。
const String kGameStreamButtonProfilePrefKey = 'game_stream_button_profile';

/// 串流时是否把查词面板放到第二块屏幕（双屏掌机的下屏 / 手机外接的显示器）。
/// 设备本地（见 `SyncRepository.deviceLocalPrefKeys`）：有没有第二块屏取决于这台
/// 设备，掌机上的选择恢复到手机上没有意义。
const String kGameStreamSecondScreenPrefKey = 'game_stream_second_screen';

/// Windows 悬浮字幕窗口矩形（本机**物理像素**坐标 JSON）。设备本地（见
/// `SyncRepository.deviceLocalPrefKeys`）：坐标只对这台机器的显示器布局 / DPI
/// 有意义，随备份 / 同步 / Profile 带到别的设备会把窗口放到屏幕外或尺寸错位。
const String kFloatingLyricWindowRectPrefKey = 'floating_lyric_window_rect';

/// 悬浮字幕可自选的四种颜色。键缺省 / 偏好值
/// [PreferencesRepository.floatingLyricColorFollowTheme]（-1）= 跟随主题（见
/// `floating_lyric_style.dart`）；0 是合法的完全透明黑。
enum FloatingLyricColorRole {
  /// 底板。
  background('floating_lyric_color_background'),

  /// 非当前句（及单行时整行）的字色。
  text('floating_lyric_color_text'),

  /// 多行时当前句的字色。
  current('floating_lyric_color_current'),

  /// 描边色（描边宽 > 0 时才可见）。
  outline('floating_lyric_color_outline');

  const FloatingLyricColorRole(this.prefKey);

  final String prefKey;
}

class PreferencesRepository extends ChangeNotifier
    implements
        DurablePrefStore,
        AiSettingsSource,
        GalgameSourceCredentials,
        AiSavedPromptStore,
        AiSrsFieldActionStore,
        StateKeyListenable {
  PreferencesRepository(this._db)
    : _readOnly = false,
      _core = appPrefsCore(_db) {
    _core.addSnapshotListener(_onSnapshotReplaced);
  }

  @override
  Future<void> flushCommitsToDisk() => _db.flushCommitsToDisk();

  /// 反馈 biLEesNqWb：某个配置（Profile）的**只读**偏好视图——浏览器扩展选了一个不是
  /// App 当前激活的配置时，按它处理请求用。[prefs] 是「切到这个配置后会生效」的整份
  /// 偏好（由 `ProfileRepository.loadSettingsView` 从 `profile_settings` 快照合成），
  /// 全部 getter 照常可用；任何写入（[setPref] / [setPrefs] / 迁移 / 重载）一律抛
  /// [InvariantError]——视图绝不能改动 App 当前生效的偏好。
  PreferencesRepository.readOnlySnapshot(this._db, Map<String, String> prefs)
    : _readOnly = true,
      _core = _db.fixedPrefsCore(prefs);

  /// 与 [base] 同一份偏好（同一个库、同一个 [PrefsCore]、同样的可写性）的另一个仓库对象：
  /// 测试替身继承它、只覆写个别 getter，其余读写落到 [base] 背后那份偏好上。
  @visibleForTesting
  PreferencesRepository.sharing(PreferencesRepository base)
    : _db = base._db,
      _readOnly = base._readOnly,
      _core = base._core {
    _core.addSnapshotListener(_onSnapshotReplaced);
  }

  /// true = [PreferencesRepository.readOnlySnapshot] 建的只读视图。
  final bool _readOnly;

  /// 是否只读视图（见 [PreferencesRepository.readOnlySnapshot]）。
  bool get isReadOnlySnapshot => _readOnly;

  void _ensureWritable(String operation) {
    if (_readOnly) {
      throw InvariantError(
        'PreferencesRepository.$operation on a read-only profile view',
      );
    }
  }

  static const String videoOnlineServicesSetupDismissedKey =
      'video_online_services_setup_dismissed';

  bool get videoOnlineServicesSetupDismissed =>
      prefOf<bool>(videoOnlineServicesSetupDismissedKey, false);

  Future<void> dismissVideoOnlineServicesSetup() async {
    await setPref(videoOnlineServicesSetupDismissedKey, true);
    notifyListeners();
  }

  static const String videoAnime4kPromptShownKey = 'video_anime4k_prompt_shown';

  /// TODO-855: persisted monotonic counter, the cross-process change signal the
  /// separate :popup process reads via [readPrefsVersionFromDb] to decide
  /// whether to reload its warm-reuse pref cache, instead of unconditionally
  /// re-scanning the whole preferences table on every lookup. The bump itself
  /// lives at the single lowest write choke point [FushiDatabase.setPref], so
  /// EVERY writer (this repository, ThemeNotifier, MediaSource, profile switch,
  /// sync/backup restore) advances it automatically. This is an alias to that
  /// DB-layer key so app-layer call sites (ProfileKeys, tests) share one truth.
  /// Excluded from profile snapshots (see ProfileKeys) so it stays app-global
  /// and monotonic.
  static const String prefsVersionKey = FushiDatabase.prefsVersionKey;

  final FushiDatabase _db;

  /// 只允许从可写的当前配置发起回收；引擎在写锁内另核对所有持久配置。
  Future<void> reclaimAudioCopies({
    required Directory directory,
    required Iterable<String> candidates,
    required Iterable<String> keep,
    required Future<void> Function(String) delete,
  }) {
    if (isReadOnlySnapshot) throw StateError('read-only profile');
    return reclaimLocalAudioCopies(
      _db,
      directory: directory,
      candidates: candidates,
      keep: keep,
      delete: delete,
    );
  }

  /// 本连接唯一的偏好缓存（只读视图 = 那份快照上的固定实例）。本仓库不存任何偏好副本：
  /// 全部 getter 现读它，写入经它落盘并按键发信号。
  final PrefsCore _core;

  /// 偏好缓存本身：按键订阅（[PrefsCore.addKeyListener]）、类型化读写、快照替换事件、
  /// [PrefMirror] 登记都在它上面。
  PrefsCore get core => _core;

  @override
  bool listensTo(String key) => !key.startsWith(kAppModelStateKeyPrefix);

  /// 类型化读（[PrefKey] 自带类型、默认值与编解码）。
  T get<T>(PrefKey<T> key) => _core.get(key);

  /// 类型化写；只通知订阅了 [key] 的消费方，不做全局广播。
  Future<void> set<T>(PrefKey<T> key, T value) {
    _ensureWritable('set');
    return _core.set(key, value);
  }

  /// [key] 生效值的精确订阅（单键写入 / 整表重载 / 作品叠加层进出，值真的变了才通知）。
  ValueListenable<T> listenable<T>(PrefKey<T> key) =>
      PrefValueListenable<T>(_core, key);

  /// 偏好快照被整体换掉（切 Profile、设置同步导入、别的进程改过、作品叠加层进出、备份
  /// 恢复）：每个 getter 的生效值都可能变了，通知整仓监听者重读。
  void _onSnapshotReplaced(PrefsSnapshotReplaced event) => notifyListeners();

  @override
  void dispose() {
    _core.removeSnapshotListener(_onSnapshotReplaced);
    super.dispose();
  }

  /// 从偏好派生、活在进程级静态里的状态。登记一次，此后单键变化与快照替换都由
  /// [PrefsCore] 重放，没有「切 Profile 要记得刷新谁」的名单。
  void _ensureProcessMirrors() {
    final Set<String> registered = _core.mirrorNames.toSet();
    void ensure(PrefMirror mirror) {
      if (!registered.contains(mirror.name)) _core.registerMirror(mirror);
    }

    // 句子音频选了 MP3（拍板 KVaud-OVEf）：在偏好变得可读 / 被改 / 被别的进程改过的那一刻
    // 就探本进程 ffmpeg 有没有 LAME，制卡时 [miningAudioFormat] 同步读到的就是探明的结果。
    // `:popup` 等副进程靠这条快照替换重放拿到主进程刚做的选择，不必等到制卡才探。
    ensure(
      PrefMirror(
        name: 'mining.sentenceAudioEncoders',
        keys: const <String>{kMiningAudioFormatPrefKey},
        causes: PrefsSnapshotCause.all,
        apply: (_) {
          if (miningAudioFormatChoice != SentenceAudioFormat.aac) {
            unawaited(SentenceAudioEncoderSupport.instance.ensureProbed());
          }
        },
      ),
    );
    // 弹幕来源配置：播放页里无参构造的 DandanplayClient 读进程级静态。
    ensure(
      PrefMirror(
        name: 'video.danmakuConfig',
        keys: const <String>{'video_danmaku_config'},
        causes: PrefsSnapshotCause.all,
        apply: (_) => DandanplayConfig.current = videoDanmakuConfig,
      ),
    );
  }

  Future<void> loadFromDb() => _load(null);

  Future<void> _load(PrefsSnapshotCause? cause) async {
    _ensureWritable('loadFromDb');
    // 先整表读进来（[cause] 非 null 走快照替换管线：顺带按登记顺序重放已有镜像、发快照
    // 替换事件），再登记本进程的镜像（按名幂等，登记时按刚读到的偏好推导一次）。不问
    // 「装载过没有」：第一次与之后走同一条路径，每次都整表读一遍。
    if (cause != null) {
      await _core.reload(cause);
    } else {
      await _core.load();
    }
    _ensureProcessMirrors();
    await _repairOpenSubtitlesEnabledOnce();
    await _migrateAiWebSearchKeyStorage();
    // 上面那次修复写会经 setPref 抬高持久化版本号，而缓存是**在它之前**读的。
    // 不把版本重读回来，loadFromDb 一结束进程内值就比 DB 少一个，
    // 「版本不同 = 别的进程改过」于是每次启动误报一次、白重载一次。
    await _core.syncVersionWatermark();
    _installAppProxyReaders();
    // 媒体服务器多版本选择的记忆落偏好表（进程级装配点，取流时由 client 读）；
    // 理由同上：挂在偏好变得可读的那一刻，所有入口都拿到同一份。
    mediaServerVersionMemory = _PrefsMediaServerVersionMemory(this);
    // AI 多 key 轮换的冷却记录（引擎全局装配点）：落偏好表，app 重启后被拒 /
    // 限流的 key 仍在冷却里，不会一启动就把同一把坏 key 再打一遍。
    aiKeyHealthStore = _PrefsAiKeyHealthStore(this);
  }

  /// BUG-2429 的存量数据修复标记。跑过一次就再也不跑。
  static const String openSubtitlesEnabledRepairedKey =
      'video_subtitle_opensubtitles_enabled_repaired';

  /// 把「空草稿」写下的 `enabled=false` 一次性归一回默认启用。
  ///
  /// 设置页的 OpenSubtitles 详情草稿曾把未配置态的开关初值硬写成 false（与
  /// [OpenSubtitlesConfig] 的构造默认相反），于是用户只要在该页碰过任意一个字段，
  /// debounce 保存就把这个**没人选过的 false** 落盘，内置应用密钥从此形同虚设，
  /// 而设置列表还照样显示「已内置」。判据取「一条自有凭据都没有（apiKey /
  /// username / password 全空）却是关闭态」——这正是空草稿的指纹。真正手动关掉
  /// 且没填过任何凭据的用户会被打开一次，但标记键保证只发生一次；此后再关就一直
  /// 是关的。挂在 [loadFromDb]（偏好变得可读的那一刻）而不是某个 entry point 的
  /// initialise，理由同 [_installAppProxyReaders]。
  Future<void> _repairOpenSubtitlesEnabledOnce() async {
    if (prefOf<bool>(openSubtitlesEnabledRepairedKey, false)) {
      return;
    }
    final String raw = prefOf<String>(
      'video_subtitle_opensubtitles_config',
      '',
    );
    // 没写过配置的用户没有需要修的东西，但同样打标记：这条修复只针对存量脏数据，
    // 不该在此后每次启动都重新解析一遍。
    if (raw.trim().isNotEmpty) {
      final OpenSubtitlesConfig config = videoSubtitleOpenSubtitlesConfig;
      final bool hasOwnCredentials =
          config.apiKey.trim().isNotEmpty ||
          (config.username?.trim().isNotEmpty ?? false) ||
          (config.password?.isNotEmpty ?? false);
      if (!config.enabled && !hasOwnCredentials) {
        await setPref(
          'video_subtitle_opensubtitles_config',
          jsonEncode(
            OpenSubtitlesConfig(
              apiKey: config.apiKey,
              username: config.username,
              password: config.password,
              userAgent: config.userAgent,
              baseUrl: config.baseUrl,
              enabled: true,
              priority: config.priority,
              allowInsecureHttp: config.allowInsecureHttp,
            ).toJson(),
          ),
        );
      }
    }
    await setPref(openSubtitlesEnabledRepairedKey, true);
  }

  /// 联网搜索配置里旧版明文 `apiKey` → 与 `ai_providers` 同一存法的 `apiKeyB64`。
  /// 读侧本来就兼容旧形状（[WebSearchConfig.fromJson]），这里把存量值就地重写一次，
  /// 不让明文 key 一直躺到用户下次改设置。已是新形状（或没配）时什么都不写。
  Future<void> _migrateAiWebSearchKeyStorage() async {
    final String? raw = prefOrNull<String>('ai_web_search');
    if (!WebSearchConfig.needsStorageMigration(raw)) return;
    await setPref(
      'ai_web_search',
      WebSearchConfig.tryParse(raw)?.encode() ?? '',
    );
  }

  /// 把进程级代理读取器接到本仓库上。**绑定点必须是「偏好变得可读的那一刻」**，不是
  /// 某一个调用点：以前只有 `AppModel.initialise()` 绑，而弹窗词典进程
  /// （`AppModel.initialiseForDictionaryPopup`）同样建了本仓库、同样读了偏好，却没绑，
  /// 于是那个进程整段生命周期都落在 [kProxyModeUnresolved] 兜底上——选了「直连」的用户
  /// 在弹窗里照样走系统代理（哨兵表达不了 direct）。绑在这里，任何读得到偏好的入口都
  /// 自动拿到用户的真实选择，不必各自记得补一行。
  ///
  /// 读取器是闭包而非快照：设置页改完立刻生效，`findProxy` 请求时才求值。
  void _installAppProxyReaders() {
    appUserProxyReader = () => updateCustomProxy;
    appUserProxyModeReader = () => networkProxyMode;
    appUserProxyUsernameReader = () => networkProxyUsername;
    appUserProxyPasswordReader = () => networkProxyPassword;
    // GitHub 加速镜像开关同属进程级网络出口策略，同一时机绑定：词典下载、Mihon 扩展
    // 仓库、字体、着色器、更新检查都在拿不到 AppModel 的地方生成候选。
    gitHubMirrorsEnabledReader = () => gitHubMirrorsEnabled;
    // 同一时机、同一理由：引擎里真正跑 ffmpeg 的动图抽取函数读它决定 `-loop`。
    miningAnimatedPlayOnceReader = () => miningAnimatedPlayOnce;
    // 词典扫描窗口（反馈 ezCjUoU2QM）：查词、匹配长度、分词散在拿不到 AppModel 的
    // 语言层（JapaneseLanguage）与语料服务里，同一时机绑到偏好，改完下一次调用即生效。
    // 查词 / 分词按当前查词语言取出厂值（英语 32、其余 16），语料与语言无关。
    FushiDicts.scanLengthReader = () => lookupScanLengthFor(lookupLanguage);
    FushiDicts.corpusScanLengthReader = () => lookupScanLengthFor(null);
  }

  /// 当前查词语言（AppModel 装配为 `effectiveLookupLanguage()`）；没装配（弹窗进程等）
  /// 落全局默认内容语言。只给拿不到 AppModel 的地方按语言选出厂值用（[lookupLanguage]）。
  String? Function()? lookupLanguageReader;

  /// 当前查词语言：[lookupLanguageReader]，没装配落 [defaultContentLanguage]。按语言分
  /// 出厂值的设置在拿不到 AppModel 处读它：扫描窗口（[FushiDicts.scanLengthReader]）、
  /// 设置页 TTS 兜底声音的生效值。
  String? get lookupLanguage =>
      lookupLanguageReader?.call() ?? defaultContentLanguage;

  /// 整份生效偏好（全局值叠上当前作品会话；只读视图 = 那份快照）：任何键都读得到
  /// （[rawPrefAccess]）。
  @rawPrefAccess
  Map<String, String> get prefsSnapshot => _core.effectiveSnapshot();

  /// 同步执行 [read]，期间作品级键读的是**全局**（激活配置）值，不叠本机作品会话。给替别的
  /// 设备 / 浏览器扩展制卡的链路用（`hostMiningAnkiRepositoryProvider`）：主机此刻打开着哪本书
  /// 与对端无关。[read] 必须是同步的（Dart 单线程，期间不会有别的读交错进来）。
  T withoutWorkScope<T>(T Function() read) => _core.withoutOverlay(read);

  /// 主进程发布的当前作品会话（见 [kWorkProfileSessionPrefKey]；空串 = 没有会话）。
  String get workProfileSession =>
      prefOf<String>(kWorkProfileSessionPrefKey, '');

  /// 主进程发布作品会话；与已存值相同就不写（不白白递增 `prefs_version` 让弹窗重载）。
  Future<void> setWorkProfileSession(String value) async {
    if (workProfileSession == value) return;
    await setPref(kWorkProfileSessionPrefKey, value);
  }

  /// `preferences` 表被整体换过（[cause]：切 Profile、设置同步导入、备份恢复……）：整表
  /// 重读，生效值变了的键各自发信号，登记的 [PrefMirror] 重放，再通知整仓监听者。
  Future<void> refreshFromDb([
    PrefsSnapshotCause cause = PrefsSnapshotCause.reload,
  ]) => _load(cause);

  /// 别的进程改过偏好才重载（`prefs_version` 一行读门控）；返回是否重载过。
  Future<bool> refreshFromDbIfChanged() async {
    _ensureWritable('refreshFromDbIfChanged');
    // 只在已装载的仓库上对账（AppModel 只交出已装载的仓库）：没装载就抛，不在这里顺手
    // 装载、不另走一条「第一次」的路径。
    _core.requireLoaded();
    return _core.reloadIfVersionChanged();
  }

  @override
  @rawPrefAccess
  Object? getPref(String key, {Object? defaultValue}) {
    final String? raw = _core.rawOf(key);
    if (raw == null) {
      return defaultValue;
    }
    return PrefCodec.decode(raw, defaultValue);
  }

  /// 作品级配置会话接管的键写进会话覆盖层（[PrefsCore] 改道），全局偏好不动。
  ///
  /// [FushiDatabase.setPref] also bumps the persisted prefs-version (TODO-855)
  /// when the key's class asks for it (F5 step 1: settings and cross-process
  /// state do, app state does not — `PrefKeyRegistry.signalsOtherProcesses`);
  /// no explicit bump needed here. The in-memory [prefsVersion] getter intentionally does NOT track
  /// that same-process bump — change detection is cross-process and goes
  /// through [readPrefsVersionFromDb] / a full [loadFromDb] reload.
  @override
  Future<void> setPref(String key, dynamic value) {
    _ensureWritable('setPref');
    return _core.setRaw(key, PrefCodec.encode(value));
  }

  /// Deletes the row of [key] (cache and database), so it reads as never set.
  /// Unlike writing an empty value, a missing row is not exported by the
  /// interconnect service config snapshot (it means "never configured here").
  Future<void> removePref(String key) async {
    _ensureWritable('removePref');
    if (_core.isOverlaid(key)) {
      throw ArgumentError.value(key, 'key', 'work-scoped keys are not removed');
    }
    await _core.remove(key);
  }

  /// 一个**逻辑设置**由多个 key 承载时（三态投影成两个 bool 键、值 + 判别键……）的写入
  /// 入口：全部 key 一次性进内存缓存、再走 [FushiDatabase.setPrefs] 的**单事务**落盘。
  ///
  /// 对比逐个 [setPref]：省掉每键一次事务提交（Windows/WAL 实测 12.3ms → 5.1ms），并且
  /// 消除「半个设置已落盘」的可观察窗口——:popup 进程不会读到 blur=true / hide 尚未写入
  /// 的中间态。同样重要的是**同步段**：返回的 Future 之前，缓存里所有 key 已是新值，故
  /// 调用方可以先刷 UI 再落盘，getter 立即返回一致的完整设置。
  Future<void> setPrefs(Map<String, dynamic> values) {
    _ensureWritable('setPrefs');
    return _core.setRawMany(<String, String>{
      for (final MapEntry<String, dynamic> e in values.entries)
        e.key: PrefCodec.encode(e.value),
    });
  }

  /// 只在持久化原值仍匹配快照时提交更新。耗时迁移在事务外准备文件，
  /// 此处仅短事务比较/写入，避免覆盖其它进程或用户期间的新配置。
  /// [expectedRaw] 使用 [prefsSnapshot] 的原始编码值；null 表示 key 不存在。
  @rawPrefOpaqueAccess
  Future<bool> compareAndSetPrefs({
    required Map<String, String?> expectedRaw,
    required Map<String, dynamic> updates,
  }) async {
    _ensureWritable('compareAndSetPrefs');
    final Map<String, String> encoded = <String, String>{
      for (final MapEntry<String, dynamic> entry in updates.entries)
        entry.key: PrefCodec.encode(entry.value),
    };
    final bool applied = await _db.transaction(() async {
      for (final MapEntry<String, String?> entry in expectedRaw.entries) {
        if (await _db.getPref(entry.key) != entry.value) return false;
      }
      await _db.setPrefs(encoded);
      return true;
    });
    // 写成了：提交报告已经把新值推进缓存（提交前不改缓存）。冲突：后续绑定必须使用赢家
    // 配置——参与比较 / 要写的键按行重读；赢家是别的进程时它抬过版本号，走跨进程那条快照
    // 替换管线把它一并写下的其余键也收进来。
    if (!applied) {
      await _core.reloadKeys(<String>{...expectedRaw.keys, ...encoded.keys});
      await refreshFromDbIfChanged();
    }
    return applied;
  }

  /// The prefs-version value currently held in this process's in-memory cache,
  /// as last populated by [loadFromDb]/[refreshFromDb] (0 when never loaded).
  /// Cheap synchronous read; NOT a cross-process check and NOT advanced by this
  /// process's own [setPref] calls (the bump is sunk into the DB layer and only
  /// re-enters the cache on the next full reload). [AppModel] uses it solely to
  /// prime its watermark right after a reload; live change detection goes
  /// through [readPrefsVersionFromDb]. Stored as a PrefCodec int, so
  /// [PrefCodec.decode] tolerates both the tagged (`i:N`) and legacy raw (`N`)
  /// form.
  int get prefsVersion => _core.loadedVersion;

  /// Read the prefs-version straight from the DB (single indexed row lookup),
  /// bypassing this process's in-memory cache. The :popup process uses this to
  /// detect that the main app mutated a preference or switched profile while the
  /// warm-reuse popup was alive, without a full preferences-table reload.
  Future<int> readPrefsVersionFromDb() async {
    final String? raw = await _db.getPref(prefsVersionKey);
    return raw == null ? 0 : PrefCodec.decode<int>(raw, 0);
  }

  /// 运行中会被 Android 查词弹窗（`:popup` 进程）写入、主进程又要读的偏好键。
  ///
  /// 跨进程对账原本只有一个方向：弹窗按 `prefs_version` 重载主进程的改动
  /// （[readPrefsVersionFromDb]）；主进程的缓存只在启动时装一次，弹窗写进库的值它看不见。
  /// 这里列出的键由主进程回到前台时按行重读（[reloadPopupWrittenPrefs]），它们的读改写也先从
  /// 库里取当前行（[_freshRaw]），陈旧缓存不会把另一个进程清掉的条目写回去（BUG-4289）。
  ///
  /// - [mineToServerTargetsKey]：弹窗里制卡时主机回 `targetUnavailable`，弹窗把这台主机的
  ///   「保存到」退回主机默认。
  /// - [miningDestinationChoiceKey]：弹窗里制卡时去向还没选、弹窗问不了，记下「下次打开 app
  ///   时问」（拍板台 pr5045a），主进程回到前台据此问。
  static const Set<String> popupWrittenKeys = <String>{
    mineToServerTargetsKey,
    miningDestinationChoiceKey,
  };

  /// 按行从库里重读 [popupWrittenKeys]（每键一次索引读），有变化才通知监听者。返回是否变过。
  /// 主进程回到前台时调用（弹窗关掉后主 Activity 会 resume）。
  @rawPrefOpaqueAccess
  Future<bool> reloadPopupWrittenPrefs() async {
    final bool changed = (await _core.reloadKeys(popupWrittenKeys)).isNotEmpty;
    if (changed) notifyListeners();
    return changed;
  }

  /// [key] 在库里的当前原始值（同时刷新本进程缓存）；给 [popupWrittenKeys] 的读改写用。
  @rawPrefOpaqueAccess
  Future<String?> _freshRaw(String key) async {
    await _core.reloadKeys(<String>[key]);
    return _core.baseRawOf(key);
  }

  /// [key] 有没有值：键由调用方给（[rawPrefAccess]）。
  @rawPrefAccess
  bool containsKey(String key) => _core.containsKey(key);

  // ── player preferences ───────────────────────────────────────────────

  bool get playerHardwareAcceleration =>
      prefOf<bool>('player_hardware_acceleration', true);

  void setPlayerHardwareAcceleration({required bool value}) async {
    await setPref('player_hardware_acceleration', value);
    notifyListeners();
  }

  /// TODO-702：有声书「退出阅读页后是否继续后台播放」。默认 **false** = 退出即停
  /// （detachReader 卸回调后 [AudiobookSession.stop] 真正止声/释放解码器，符合多数
  /// 用户「关掉书就别再响」的预期）。开启后退书只 detachReader、会话留在进程级常驻
  /// 持有者里继续后台播放（保 TODO-291 阶段2 的后台续播能力）。这是独立的偏好，
  /// **不复用**旧 `player_background_play` 死 pref（其代码通道已删除，复用会把语义
  /// 搅混）。getPref 仅在 key 从未写过时返回默认 false，已切过开关的用户保留其存值。
  bool get audiobookBackgroundPlay =>
      prefOf<bool>('audiobook_background_play', false);

  Future<void> setAudiobookBackgroundPlay({required bool value}) async {
    await setPref('audiobook_background_play', value);
    notifyListeners();
  }

  /// 有声书「返回原位置」跳转距离（秒）：显式音频 seek 挪动至少这么远才进跳转回退
  /// 历史（反馈 0AwuVqrNFn）。没写过取出厂默认 2 分钟；存值归到 15 秒–30 分钟间最近
  /// 的档位。普通偏好：随 Profile 快照与备份走（不是设备本地）。
  int get audiobookJumpThresholdSec {
    final Object? stored = getPref('audiobook_jump_threshold_sec');
    if (stored is num) return normalizeAudiobookJumpThresholdSec(stored);
    return kAudiobookJumpThresholdSecDefault;
  }

  Future<void> setAudiobookJumpThresholdSec(int value) async {
    await setPref(
      'audiobook_jump_threshold_sec',
      normalizeAudiobookJumpThresholdSec(value),
    );
    notifyListeners();
  }

  /// 有声书「往回跳时用原速重听」：倍速高于 1× 时往回跳一小段先按 1× 播，听回跳走
  /// 之前的位置后恢复倍速。默认开。
  bool get audiobookRelistenNormalSpeed =>
      get(kAudiobookRelistenNormalSpeedPref);

  Future<void> setAudiobookRelistenNormalSpeed({required bool value}) async {
    await set(kAudiobookRelistenNormalSpeedPref, value);
    notifyListeners();
  }

  /// 有声书「图片暂停」：播放时遇到插图自动暂停的秒数（0 = 关）。全局设置，所有书共用
  /// （拍板台 SKqOPc00k6 选 a，不再有逐书覆盖）；读出时规整进 0–60 秒。
  int get audiobookImagePauseSec =>
      normalizeAudiobookImagePauseSec(get(kAudiobookImagePauseSecPref));

  Future<void> setAudiobookImagePauseSec(int sec) =>
      set(kAudiobookImagePauseSecPref, normalizeAudiobookImagePauseSec(sec));

  /// 启动时（`AppModel.initialise()`）接续逐书时代的「图片暂停」：全局键还没写过时，取
  /// 冻结列 `audiobook_playback_settings.image_pause_sec` 里最近改过设置的那本书的值
  /// （[AudiobookStateStore.legacyImagePauseSec]）写成全局值；没有任何书设过就不写，按
  /// 出厂默认（关）读。
  ///
  /// 以「全局键在不在」为已跑判据，不另立标记：恢复改版前的老备份 / 切到没有这个键的
  /// Profile 时，全局键随之缺失、逐书列随备份回到当时的值，重跑接续的正是那份设置里用户
  /// 最近一次的选择。改版后逐书列不再有写入方，重跑只会得到同一个值。
  Future<void> settleAudiobookImagePauseGlobal(
    AudiobookStateStore store,
  ) async {
    _ensureWritable('settleAudiobookImagePauseGlobal');
    if (_core.containsKey(kAudiobookImagePauseSecPref.name)) return;
    final int? legacy = await store.legacyImagePauseSec();
    if (legacy == null) return;
    await setAudiobookImagePauseSec(legacy);
  }

  /// 有声书 / 书籍导入对话框「引用原文件（不复制）」开关的上次选择（仅桌面有这个
  /// 开关）。默认 false = 复制进应用目录（原有行为）。两个导入对话框共用这一个键：
  /// 同一个用户对「音频要不要复制」的取向不随入口变（反馈 qLuedSmAnt：每次打开都
  /// 回到关，像被回退了）。
  bool get audiobookImportReferenceOriginal =>
      prefOf<bool>('audiobook_import_reference_original', false);

  Future<void> setAudiobookImportReferenceOriginal({
    required bool value,
  }) async {
    await setPref('audiobook_import_reference_original', value);
    notifyListeners();
  }

  // ── search & dictionary display ──────────────────────────────────────

  bool get autoSearchEnabled => prefOf<bool>('auto_search', true);

  void toggleAutoSearchEnabled() async {
    await setPref('auto_search', !autoSearchEnabled);
    notifyListeners();
  }

  /// 已删除的全局「远程查词」开关的存量键（bool，默认 false）。键名冻结、留在
  /// `preference_keys.dart` 只为兼容：用户拍板（2026-11-09）由每台 host 的「用这台
  /// 服务器查词典」（`FushiClientUrl.lookupEnabled`）独掌，总闸改成派生值
  /// （`AppModel.remoteLookupEnabled`）。没有任何 UI 再读写这个键；只有
  /// [settleRemoteLookupHostSwitches] 读它，并在迁移跑过后把它写成 true——此后它的含义是
  /// 「host 开关就是真相源」，不再是一个开关。
  static const String legacyRemoteLookupEnabledKey = 'remote_lookup_enabled';

  /// [settleRemoteLookupHostSwitches] 的已跑标记（bool）。本键不随 Profile 走
  /// （`ProfileKeys` 排除）：描述本安装是否迁过；进快照的话切到老 Profile 会把它删掉，
  /// 迁移重跑、把用户此后打开的 host 开关又关掉。它是安装级键，导入设置的恢复会清掉
  /// 它（`_clearInstallScopedPrefs`），所以真正挡住重跑的是 [legacyRemoteLookupEnabledKey]
  /// 已为 true（随设置走，见 [settleRemoteLookupHostSwitches]）。
  static const String remoteLookupHostSwitchesMigratedKey =
      'remote_lookup_host_switches_migrated';

  /// 启动时（`AppModel.initialise()` 目录服务启动之前；`:popup` 进程的
  /// `initialiseForDictionaryPopup()` 也跑）调用：全局「远程查词」并入每台 host 的开关。
  /// 存量全局开关关着（或从没设过 = 默认关）时，把已配对 host 的「用这台服务器查词典」
  /// 全部关掉——否则更新后 host 开关（默认开）立刻生效，没让查过服务器的用户突然开始
  /// 向服务器查词；全局开着就原样保留 host 开关。
  ///
  /// 跑完把存量全局键写成 true（= host 开关是真相源）。导入设置的恢复会清掉安装级的
  /// 标记、配对列表却留着：之后的重跑读到 true 就是 no-op，不会把用户此后打开的 host
  /// 开关全部关掉。（恢复的是迁移前的老备份时，全局键随它回到老值，重跑照老值判——
  /// 与恢复那份设置的语义一致。）
  ///
  /// 顺序：配对列表 → 全局键 → 标记。中途中断下次重跑也只是把同一批开关再关一遍。
  /// 幂等，两个进程都跑无妨。返回是否改了配对列表。
  Future<bool> settleRemoteLookupHostSwitches(SyncRepository sync) async {
    _ensureWritable('settleRemoteLookupHostSwitches');
    if (getPref(remoteLookupHostSwitchesMigratedKey, defaultValue: false) ==
        true) {
      return false;
    }
    if (getPref(legacyRemoteLookupEnabledKey, defaultValue: false) == true) {
      // 迁移跑过（或全局本来就开着）：host 开关原样，只补上标记。
      await setPref(remoteLookupHostSwitchesMigratedKey, true);
      return false;
    }
    bool changed = false;
    await sync.updateFushiClientUrls((List<FushiClientUrl> current) {
      if (!current.any((FushiClientUrl u) => u.lookupEnabled)) return current;
      changed = true;
      return <FushiClientUrl>[
        for (final FushiClientUrl u in current)
          u.lookupEnabled ? u.copyWith(lookupEnabled: false) : u,
      ];
    });
    await setPref(legacyRemoteLookupEnabledKey, true);
    await setPref(remoteLookupHostSwitchesMigratedKey, true);
    return changed;
  }

  // TODO-861②（移植 Hoshi `07b5c09`）：是否扫描非日文文本进选区/查词。默认 true =
  // 现状（注入端原硬编码 true）。关闭时选区遇非日文码点即停（见
  // reader_selection_scripts.dart 的 isDelimiter 消费端）。
  bool get scanNonJapaneseText => prefOf<bool>('scan_non_japanese_text', true);

  Future<void> setScanNonJapaneseText(bool value) async {
    await setPref('scan_non_japanese_text', value);
    notifyListeners();
  }

  // ── dictionary auto-update (TODO-861③, ported from Hoshi 94d0c41) ────
  //
  // 启动时 check-due 自动更新词典。interval 存 enum `.name`（daily/weekly/monthly），
  // lastUpdate 存上次完整成功检查的 ISO8601 字符串（'' = 从未成功检查）。沿用既有
  // 持久化 key 兼容旧数据。默认 autoUpdate=false（opt-in，
  // 向后兼容，不在升级后静默联网/自动下载重导词典；用户须主动开启）、weekly。
  // MVP 只做启动 check-due，无计费网络门控（本仓库无 connectivity 依赖）。

  bool get autoUpdateDictionaries =>
      prefOf<bool>('auto_update_dictionaries', false);

  Future<void> setAutoUpdateDictionaries(bool value) async {
    await setPref('auto_update_dictionaries', value);
    notifyListeners();
  }

  /// 词典自动更新的检查周期，持久化为 `.name`（daily/weekly/monthly）。默认 weekly。
  DictionaryUpdateInterval get dictionaryUpdateInterval =>
      DictionaryUpdateInterval.fromName(
        prefOf<String>('dictionary_update_interval', 'weekly'),
      );

  Future<void> setDictionaryUpdateInterval(
    DictionaryUpdateInterval interval,
  ) async {
    await setPref('dictionary_update_interval', interval.name);
    notifyListeners();
  }

  /// 上次完整成功检查时间（ISO8601）；解析失败/未设 → null（= 从未成功检查）。
  DateTime? get lastDictionaryUpdateAt {
    final String raw = prefOf<String>('last_dictionary_update_at', '');
    if (raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  Future<void> setLastDictionaryUpdateAt(DateTime when) async {
    await setPref('last_dictionary_update_at', when.toIso8601String());
    notifyListeners();
  }

  // ── 内容语言（内容字体链）────────────────────────────────────────────

  /// **全局默认内容语言**（BCP-47，如 `ja` / `zh-Hant`）。空串 = 未设置。
  ///
  /// 它是内容字体链优先级里的第三档，兜在资源级之后：
  /// `资源手动指定 > 内容自带元数据 > 本项 > 硬编码兜底链`（见
  /// `content_font_chain.dart` 的 [resolveContentLanguage]）。
  ///
  /// 存在的理由：前两档覆盖不全——外挂 SRT 不带语言标记、自制 EPUB 常缺
  /// `dc:language`、hook 出来的 galgame 文本更没有任何声明。逐个资源手动指定能解
  /// 决，但用户装的内容通常以某一种语言为主，给一个默认值比让他点几十次省事。
  /// 默认空串而不是 `ja`：本仓不做「内容恒为日语」这种全局假设。
  String get defaultContentLanguage =>
      prefOf<String>('default_content_language', '');

  Future<void> setDefaultContentLanguage(String language) async {
    await setPref('default_content_language', language);
    notifyListeners();
  }

  /// 截屏识字（悬浮球 / 桌面冻结层 / 拍照 / 浏览器图片 / AI 读屏）送给系统 OCR
  /// 的语言：跟随 [defaultContentLanguage]，没设时日语（[resolveScreenOcrLanguage]）。
  String get screenOcrLanguage =>
      resolveScreenOcrLanguage(defaultContentLanguage);

  // ── 库页排序方式（排序交互重设计 2026-07-12）──────────────────────────

  /// 书架排序方式 `.name`（recent/title/imported）。默认 recent（=历史序，现状零变化）。
  String get shelfSortModeName => prefOf<String>('shelf_sort_mode', 'recent');

  Future<void> setShelfSortModeName(String name) async {
    await setPref('shelf_sort_mode', name);
    notifyListeners();
  }

  /// 库页「手动」排序的顺序（`decodeShelfManualOrder` 的输入），[library] 取
  /// `book` / `manga` / `video` / `game`。
  String libraryManualOrder(String library) =>
      prefOf<String>('$kLibraryManualOrderPrefKeyPrefix$library', '');

  Future<void> setLibraryManualOrder(String library, String encoded) async {
    await setPref('$kLibraryManualOrderPrefKeyPrefix$library', encoded);
    notifyListeners();
  }

  /// 书架搜索栏「阅读状态」筛选的 [ShelfReadStatus] `.name`（unread/reading/
  /// finished）；空串 = 全部。跨重启保留（与游戏库页游玩状态筛选同一决定）。
  String get shelfReadStatusFilterName =>
      prefOf<String>('shelf_read_status_filter', '');

  Future<void> setShelfReadStatusFilterName(String name) async {
    await setPref('shelf_read_status_filter', name);
    notifyListeners();
  }

  /// 视频库排序方式 `.name`。默认 recent（最近观看，用户拍板；一键可切回导入时间）。
  String get videoSortModeName => prefOf<String>('video_sort_mode', 'recent');

  Future<void> setVideoSortModeName(String name) async {
    await setPref('video_sort_mode', name);
    notifyListeners();
  }

  /// 「全部视频」系列归属筛选 `.name`（all / inSeries / standalone）。默认
  /// standalone：合集里的视频在系列页折成卡片，平铺视图默认只看散片（BUG-2835）。
  String get videoAllSeriesFilterName =>
      prefOf<String>('video_all_series_filter', 'standalone');

  Future<void> setVideoAllSeriesFilterName(String name) async {
    await setPref('video_all_series_filter', name);
    notifyListeners();
  }

  /// 已折叠的合集横排行 collectionId 集（书架/视频页共用；折叠 = 行只剩行头）。
  /// 逗号串存储；解析对空串/脏值宽容（tryParse 过滤）。
  Set<int> get collapsedCollectionIds {
    final String raw = prefOf<String>('collapsed_collection_ids', '');
    return <int>{
      for (final String part in raw.split(','))
        if (int.tryParse(part) case final int id) id,
    };
  }

  Future<void> setCollapsedCollectionIds(Set<int> ids) async {
    final List<int> sorted = ids.toList()..sort();
    await setPref('collapsed_collection_ids', sorted.join(','));
    notifyListeners();
  }

  /// 游戏库合集横排行的折叠集（独立命名空间：同一个合集在书架折叠不应连带游戏库
  /// 折叠，两页各记各的）。存储格式与 [collapsedCollectionIds] 相同。
  Set<int> get gamesCollapsedCollectionIds {
    final String raw = prefOf<String>('games_collapsed_collection_ids', '');
    return <int>{
      for (final String part in raw.split(','))
        if (int.tryParse(part) case final int id) id,
    };
  }

  Future<void> setGamesCollapsedCollectionIds(Set<int> ids) async {
    final List<int> sorted = ids.toList()..sort();
    await setPref('games_collapsed_collection_ids', sorted.join(','));
    notifyListeners();
  }

  /// 游戏库是否用列表布局（`games_library_layout` == 'list'）；默认海报网格。
  bool get gamesLibraryListLayout =>
      (prefOf<String>('games_library_layout', 'grid')) == 'list';

  Future<void> setGamesLibraryListLayout(bool list) async {
    await setPref('games_library_layout', list ? 'list' : 'grid');
    notifyListeners();
  }

  /// 库页「每行数量」：[domain] 在 [sizeClass] 档下的固定列数，null = 自动
  /// （见 [kLibraryGridColumnsPrefKey]，设备本地）。
  int? libraryGridColumns(
    LibraryGridDomain domain,
    WindowSizeClass sizeClass,
  ) => libraryGridFixedColumnsFrom(
    decodeLibraryGridColumns(prefOrNull<String>(kLibraryGridColumnsPrefKey)),
    domain,
    sizeClass,
  );

  /// 写「每行数量」；[columns] 为 null = 恢复自动。内存缓存在第一个 await 之前
  /// 就已更新，调用方同步 setState 后读到的就是新值。
  Future<void> setLibraryGridColumns(
    LibraryGridDomain domain,
    WindowSizeClass sizeClass,
    int? columns,
  ) async {
    final Map<String, int> next = withLibraryGridColumns(
      decodeLibraryGridColumns(prefOrNull<String>(kLibraryGridColumnsPrefKey)),
      domain,
      sizeClass,
      columns,
    );
    await setPref(kLibraryGridColumnsPrefKey, encodeLibraryGridColumns(next));
    notifyListeners();
  }

  /// 多端库联合视图（spec 2026-07-12 §2.1/§2.4）：书架/视频页主网格是否把「远端有、
  /// 本地无」的条目渲染成占位卡（云角标 + 远端封面，点击下载/流播）。**默认 true**——
  /// 用户拍板远端混排默认开。关闭时占位卡全部不渲染，两页只剩本地库。离线/未配对/
  /// 后端不可达时占位卡本就不出现（远端目录拉取失败态），与本开关正交。
  bool get showRemoteEntries => prefOf<bool>('show_remote_entries', true);

  Future<void> setShowRemoteEntries(bool value) async {
    await setPref('show_remote_entries', value);
    notifyListeners();
  }

  /// 「仅从本机移除」的远端书（反馈 nvlhtczbro）：只在本机书架隐藏、对端那份不动。
  /// 按「来源身份 + 远端身份键」记（[HiddenRemoteBook.key]）——同名书在另一台
  /// host / 云盘上不受牵连。找回列表在 设置 › 同步 › 已从本机移除的远端书。
  /// 设备本地（`SyncRepository.deviceLocalPrefKeys`），不随备份 / 同步带到别的设备。
  ///
  /// 互联来源按 host 键（`HostIdentity.key`）记，属按 host 记账的状态
  /// （`host_keyed_state.dart`）：配对列表加载 / 写入时的键归并在配对的库事务里改这一
  /// 行，提交报告把它推进同一份偏好缓存（`PrefsCore`），这里读到的就是规范键。写口只有
  /// [hideRemoteBook]（新增，host 键经 [HostKeyedScope]）与
  /// [removeHiddenRemoteBooks] / [clearHiddenRemoteBooks]（只删），都在库事务里读改写，
  /// 不与归并交错。
  List<HiddenRemoteBook> get hiddenRemoteBooks =>
      decodeHiddenRemoteBooks(prefOrNull<String>(kHiddenRemoteBooksPrefKey));

  /// 把来源 [sourceId] 上的远端书 [book] 记进隐藏清单（同一本已在清单里就换成新条目），
  /// 返回记下的那一条。条目的来源 host 由这里定，调用方不传裸 host。
  ///
  /// 互联来源（[hostKey] 非空）属按 host 记账的状态：经
  /// [SyncRepository.updateHostKeyedState] 在库事务里按现读的配对账本把 [hostKey] 规范化
  /// 后再记（[_putHiddenRemoteBook]），不把会话里可能已被配对写口并走的旧键写进清单；
  /// 这台 host 已不在配对列表里 → 不记，返回 null。[hostKey] 为 null（云盘来源、会话
  /// 还没解析出 host 身份）→ 条目不分 host。
  Future<HiddenRemoteBook?> hideRemoteBook({
    required String sourceId,
    required RemoteBookInfo book,
    String? sourceLabel,
    String? hostKey,
  }) async {
    _ensureWritable('hideRemoteBook');
    Future<HiddenRemoteBook> put(HostKeyedScope? scope) => _putHiddenRemoteBook(
      scope,
      sourceId: sourceId,
      book: book,
      sourceLabel: sourceLabel,
    );
    final HiddenRemoteBook? hidden = hostKey == null
        ? await _db.transaction(() => put(null))
        : await SyncRepository(_db).updateHostKeyedState(hostKey, put);
    notifyListeners();
    return hidden;
  }

  /// 隐藏清单唯一的新增口：条目的来源 host 只取 [scope] 规范化过的键（null = 不分
  /// host）。调用方负责开库事务。
  Future<HiddenRemoteBook> _putHiddenRemoteBook(
    HostKeyedScope? scope, {
    required String sourceId,
    required RemoteBookInfo book,
    String? sourceLabel,
  }) async {
    final HiddenRemoteBook hidden = HiddenRemoteBook.of(
      sourceId: sourceId,
      book: book,
      sourceHost: scope?.key,
      sourceLabel: sourceLabel,
    );
    await _rewriteHiddenRemoteBooks(
      (List<HiddenRemoteBook> current) => <HiddenRemoteBook>[
        for (final HiddenRemoteBook h in current)
          if (h.key != hidden.key) h,
        hidden,
      ],
    );
    return hidden;
  }

  /// 从隐藏清单删掉 [books]（找回列表「恢复 / 清除记录」、隐藏后的「撤销」）。
  ///
  /// [books] 是调用方早先拿到的条目，它的来源 host 可能已被配对写口并走（例如学到了
  /// hostId）：在同一个库事务里按现读的配对账本把每条的 host 规范化
  /// （[HostIdentityBook.canonicalKeyOf]，与 [hideRemoteBook] 同一口径）后再比对，
  /// 不拿调用方手里的键直接比字符串。只删不增。
  Future<void> removeHiddenRemoteBooks(Iterable<HiddenRemoteBook> books) async {
    _ensureWritable('removeHiddenRemoteBooks');
    await _db.transaction(() async {
      final HostIdentityBook<FushiClientUrl> pairing = await SyncRepository(
        _db,
      ).getHostIdentityBook();
      final Set<String> drop = <String>{};
      for (final HiddenRemoteBook b in books) {
        drop.add(b.key);
        final String? host = b.sourceHost;
        if (host == null) continue;
        final String? canonical = pairing.canonicalKeyOf(host);
        if (canonical == null || canonical == host) continue;
        drop.add(
          hiddenRemoteBookKey(
            sourceId: b.sourceId,
            sourceHost: canonical,
            remoteId: b.remoteId,
          ),
        );
      }
      await _rewriteHiddenRemoteBooks(
        (List<HiddenRemoteBook> current) => <HiddenRemoteBook>[
          for (final HiddenRemoteBook h in current)
            if (!drop.contains(h.key)) h,
        ],
      );
    });
    notifyListeners();
  }

  /// 清空隐藏清单（找回列表「全部恢复」）。
  Future<void> clearHiddenRemoteBooks() async {
    _ensureWritable('clearHiddenRemoteBooks');
    await _db.transaction(
      () => _rewriteHiddenRemoteBooks((_) => const <HiddenRemoteBook>[]),
    );
    notifyListeners();
  }

  /// 隐藏清单的读改写本体：调用方负责开库事务。
  Future<void> _rewriteHiddenRemoteBooks(
    List<HiddenRemoteBook> Function(List<HiddenRemoteBook> current) transform,
  ) async {
    final List<HiddenRemoteBook> current = decodeHiddenRemoteBooks(
      await _db.getPrefTyped<String>(kHiddenRemoteBooksPrefKey, ''),
    );
    await _db.setPrefTyped<String>(
      kHiddenRemoteBooksPrefKey,
      encodeHiddenRemoteBooks(transform(current)),
    );
  }

  // ── Jellyfin / Emby 媒体服务器 ───────────────────────────────────────

  /// BUG-1891：进视频页（含切回视频 tab）时是否**自动**向已登录的 Jellyfin/Emby
  /// 服务器枚举条目。
  ///
  /// **默认 true**——绝大多数用户的服务器是自建小库，几百到几千条，自动列出正是他们
  /// 要的体验，改默认等于把所有人的远端卡片关掉去迁就少数人（Never break userspace）。
  /// 关掉之后进页面一个请求都不发，只复用上一次拉到的清单；要更新走视频页下拉刷新
  /// （手动 = 用户自己按的，风控无从抱怨）。这条开关只管 Jellyfin/Emby：互联对端与
  /// 云盘清单是自家后端，没有这种滥用检测问题，仍归 [showRemoteEntries] 管。
  bool get jellyfinAutoListVideos =>
      prefOf<bool>('jellyfin_auto_list_videos', true);

  Future<void> setJellyfinAutoListVideos(bool value) async {
    await setPref('jellyfin_auto_list_videos', value);
    notifyListeners();
  }

  /// 系列详情页在宽屏上用「海报横幅」版式（与竖屏同形：fanart 横幅在顶、hero
  /// 叠在上面）而不是两栏（左栏信息、右栏选集）。默认 false = 两栏。
  bool get videoDetailPosterLayout =>
      prefOf<bool>('video_detail_poster_layout', false);

  Future<void> setVideoDetailPosterLayout(bool value) async {
    await setPref('video_detail_poster_layout', value);
    notifyListeners();
  }

  /// 是否把 Jellyfin/Emby 条目混排进首页 / 系列 / 全部视频（B4）。默认 false：
  /// 媒体服务器条目只在视频页「媒体服务器」分区按服务器自己的树浏览，不再一进
  /// 视频页就整库拍平枚举；[jellyfinAutoListVideos] 只在本开关开着时才有意义。
  bool get jellyfinShowInLibrary =>
      prefOf<bool>('jellyfin_show_in_library', false);

  Future<void> setJellyfinShowInLibrary(bool value) async {
    await setPref('jellyfin_show_in_library', value);
    notifyListeners();
  }

  /// Windows：点关闭按钮 / Alt+F4 时把主窗口收进托盘继续运行，而不是退出。默认关
  /// （沿用「关闭 = 退出」）；托盘图标本身始终在，菜单里有「退出 Fushi」。
  bool get desktopCloseToTray => get(kDesktopCloseToTrayPref);

  Future<void> setDesktopCloseToTray(bool value) async {
    await set(kDesktopCloseToTrayPref, value);
    notifyListeners();
  }

  /// 第一次收进托盘时弹过「仍在后台运行」的系统通知了（只提示一次）。
  bool get desktopTrayHintShown =>
      prefOf<bool>('desktop_tray_hint_shown', false);

  Future<void> setDesktopTrayHintShown(bool value) async {
    await setPref('desktop_tray_hint_shown', value);
  }

  /// 后台为媒体库里的在线视频作品（在线视频源 / 媒体服务器的剧）补新集。默认开；
  /// 与「番剧新集提醒」是两个开关（那个只管通知）。
  bool get videoLibraryAutoUpdate =>
      prefOf<bool>('video_library_auto_update', true);

  Future<void> setVideoLibraryAutoUpdate(bool value) async {
    await setPref('video_library_auto_update', value);
    notifyListeners();
  }

  /// 媒体服务器（Jellyfin/Emby）串流画质档下标；-1 = 自动（服务器允许时直播放原
  /// 文件）。选档 = 向服务器声明码率 / 宽度上限，超限由服务器转码到该档。
  int get mediaServerQualityPresetIndex =>
      prefOf<int>('video_media_server_quality_preset', -1);

  Future<void> setMediaServerQualityPresetIndex(int index) async {
    await setPref('video_media_server_quality_preset', index);
    notifyListeners();
  }

  /// 媒体服务器多版本选择的记忆上限（按写入先后淘汰最旧的）。
  static const int kMediaServerVersionChoiceLimit = 500;

  /// 媒体服务器多版本条目「选哪个版本」的记忆（见 [MediaServerVersionMemory]）。
  /// 单一 JSON map 落 KV 表；解析失败回退空 map。
  Map<String, String> get mediaServerVersionChoices {
    final String raw = prefOf<String>('video_media_server_version_choices', '');
    if (raw.isEmpty) return <String, String>{};
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map) {
        return <String, String>{
          for (final MapEntry<dynamic, dynamic> e in decoded.entries)
            e.key.toString(): e.value.toString(),
        };
      }
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.mediaServerVersionChoices.decode',
        e,
        stack,
      );
    }
    return <String, String>{};
  }

  /// 记一条版本选择：删后重插让它排到最新，超出 [kMediaServerVersionChoiceLimit]
  /// 从最旧的开始丢。不 notifyListeners：没有界面监听它，取流时按需读。
  Future<void> setMediaServerVersionChoice(String key, String value) async {
    final Map<String, String> map = mediaServerVersionChoices
      ..remove(key)
      ..[key] = value;
    while (map.length > kMediaServerVersionChoiceLimit) {
      map.remove(map.keys.first);
    }
    await setPref('video_media_server_version_choices', jsonEncode(map));
  }

  /// AI 多 key 轮换的冷却记录上限（超出按写入先后丢最旧的）。正常情况下成功一次
  /// 就清掉，留存的只有还在失败的 key，这个上限只防删掉的提供商留下的孤儿无界增长。
  static const int kAiKeyHealthLimit = 200;

  /// 冷却记录的偏好键（设备本地）。
  static const String aiKeyHealthPrefKey = 'ai_key_health';

  /// AI 多 key 轮换的冷却记录：`{指纹: AiKeyHealth.toJson()}`（指纹见
  /// `aiKeyFingerprint`，不含 key 本身）。设备本地。解析失败回退空 map——冷却
  /// 记录丢了只等于「这些 key 下次照常再试」，不能挡住请求。
  Map<String, AiKeyHealth> get aiKeyHealth =>
      _decodeAiKeyHealth(prefOf<String>(aiKeyHealthPrefKey, ''));

  /// 改一条冷却记录（[AiKeyHealthStore.update] 的偏好表实现）。不 notifyListeners：
  /// 设置页在自己的探测结束时重建，没有别的界面监听它。
  ///
  /// 对同一条记录分两处各算一次 [update]（所以它必须是纯函数）：
  /// 1. 进程内缓存**同步**生效（[PrefsCore.optimistic]）——请求热路径上的下一次 read 立刻
  ///    看得到；
  /// 2. 落库在一个事务里**重读最新持久值**、只改 [fingerprint] 这一条再写回。
  ///    弹窗词典 `:popup` 进程与主进程各有一份偏好缓存，拿自己缓存里的整份 map
  ///    覆盖写回会抹掉对方刚记的冷却；按条合并则互不影响，[update] 看到的也是
  ///    别的进程写过之后的当前值。
  /// 落库有结论后缓存就是持久值（顺带收进别的进程记的条目）。
  Future<void> updateAiKeyHealth(
    String fingerprint,
    AiKeyHealthUpdate update,
  ) async {
    _ensureWritable('updateAiKeyHealth');
    final Map<String, AiKeyHealth> cached = aiKeyHealth;
    final bool cacheChanged = _applyAiKeyHealthUpdate(
      cached,
      fingerprint,
      update,
    );
    // 缓存里没变也照样去持久值上算一遍：别的进程可能刚写过这一条（例如缓存里
    // 没有、持久值里有），只看缓存就跳过会漏掉该做的清除 / 合并。没变时事务里
    // 只有一次读、不写不抬版本号。
    Future<String?> mergeIntoPersisted() => _db.transaction(() async {
      final String? raw = await _db.getPref(aiKeyHealthPrefKey);
      final Map<String, AiKeyHealth> persisted = _decodeAiKeyHealth(
        raw == null ? '' : PrefCodec.decode<String>(raw, ''),
      );
      if (!_applyAiKeyHealthUpdate(persisted, fingerprint, update)) {
        return raw;
      }
      final String encoded = PrefCodec.encode(_encodeAiKeyHealth(persisted));
      await _db.setPref(aiKeyHealthPrefKey, encoded);
      return encoded;
    });
    // 乐观值盖到这次落库有结论为止；落库写下的合并结果由连接的提交报告进缓存。
    final String? persistedRaw = cacheChanged
        ? await _core.optimistic<String?>(<String, String?>{
            aiKeyHealthPrefKey: PrefCodec.encode(_encodeAiKeyHealth(cached)),
          }, mergeIntoPersisted)
        : await mergeIntoPersisted();
    // 事务里没写（持久值上算出来没变）而缓存与持久值不同 = 别的进程记过别的条目：按行
    // 重读收进来。
    if (_core.baseRawOf(aiKeyHealthPrefKey) != persistedRaw) {
      await _core.reloadKeys(const <String>[aiKeyHealthPrefKey]);
    }
  }

  /// 对 [map] 里 [fingerprint] 这一条套用 [update]；值没变返回 false（不必落库）。
  /// 改过的条目挪到末尾，超出 [kAiKeyHealthLimit] 时丢最旧的。
  static bool _applyAiKeyHealthUpdate(
    Map<String, AiKeyHealth> map,
    String fingerprint,
    AiKeyHealthUpdate update,
  ) {
    final AiKeyHealth? current = map[fingerprint];
    final AiKeyHealth? next = update(current);
    if (next == current) return false;
    map.remove(fingerprint);
    if (next != null) map[fingerprint] = next;
    while (map.length > kAiKeyHealthLimit) {
      map.remove(map.keys.first);
    }
    return true;
  }

  static Map<String, AiKeyHealth> _decodeAiKeyHealth(String raw) {
    if (raw.isEmpty) return <String, AiKeyHealth>{};
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map) {
        return <String, AiKeyHealth>{
          for (final MapEntry<dynamic, dynamic> e in decoded.entries)
            if (AiKeyHealth.fromJson(e.value) case final AiKeyHealth health)
              e.key.toString(): health,
        };
      }
    } on FormatException catch (e, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.aiKeyHealth.decode',
        e,
        stack,
      );
    }
    return <String, AiKeyHealth>{};
  }

  static String _encodeAiKeyHealth(Map<String, AiKeyHealth> map) => map.isEmpty
      ? ''
      : jsonEncode(<String, Object?>{
          for (final MapEntry<String, AiKeyHealth> e in map.entries)
            e.key: e.value.toJson(),
        });

  /// 本机当 host 时是否允许为对端实时转码（弱网降码率播放）。默认开。
  ///
  /// 默认值与解码规则收在引擎侧的 [readInterconnectTranscodeEnabled]——无头服务端
  /// 读的是同一张 `preferences` 表，默认值只能有一份。
  bool get interconnectTranscodeEnabled =>
      readInterconnectTranscodeEnabled(this);

  Future<void> setInterconnectTranscodeEnabled(bool enabled) async {
    await setPref(kInterconnectTranscodeEnabledPref, enabled);
    notifyListeners();
  }

  /// 本机当 host 时是否允许已配对设备使用本机的 AI 提供商（「互联主机」提供商，
  /// key 不出本机）。默认开；默认值与解码规则在引擎侧 [readInterconnectAiRelayEnabled]。
  bool get interconnectAiRelayEnabled => readInterconnectAiRelayEnabled(this);

  Future<void> setInterconnectAiRelayEnabled(bool enabled) async {
    await setPref(kInterconnectAiRelayEnabledPref, enabled);
    notifyListeners();
  }

  /// 互联远端视频的画质档下标；-1 = 自动（局域网原画、走公网压到中档，判据在
  /// `interconnect_video_quality.dart`）。
  ///
  /// 与媒体服务器那档**分开存**：两边的档位阶梯不同（互联整体更低，因为它要解决的
  /// 就是人在外面用手机网络），共用一个下标会让同一个数字在两处指向不同画质。
  int get interconnectQualityPresetIndex =>
      prefOf<int>('video_interconnect_quality_preset', -1);

  Future<void> setInterconnectQualityPresetIndex(int index) async {
    await setPref('video_interconnect_quality_preset', index);
    notifyListeners();
  }

  // ── yomitan-api server ───────────────────────────────────────────────
  //
  // 「本机开 Fushi API 服务」与它的端口 / 访问范围 / 网段白名单是这台设备的服务角色
  // （同互联主机的 `sync_server_enabled` / `sync_server_port`），设备本地
  // （`SyncRepository.prefKeyDefs`）：不跨设备同步、不随 Profile、备份导入不覆盖。
  // 跟着同步 / Profile 走时，别的设备上点的「局域网可连」会落到这台机器上，切 Profile
  // 又会改掉存着的开关 / 端口而不重启正在跑的服务。

  /// 「本机开 Fushi API 服务」开关的偏好键（键名冻结）。
  static const String fushiApiServerEnabledKey = 'yomitan_api_server_enabled';

  /// Fushi API 服务端口的偏好键（键名冻结）。
  static const String fushiApiPortKey = 'yomitan_api_port';

  /// Fushi API「允许谁连」的偏好键。
  static const String fushiApiAccessModeKey = 'fushi_api_access_mode';

  /// Fushi API「指定网段」白名单的偏好键。
  static const String fushiApiAllowedNetworksKey = 'fushi_api_allowed_networks';

  bool get fushiApiServerEnabled =>
      prefOf<bool>(fushiApiServerEnabledKey, false);

  Future<void> setFushiApiServerEnabled(bool value) async {
    await setPref(fushiApiServerEnabledKey, value);
    notifyListeners();
  }

  int get fushiApiPort => prefOf<int>(fushiApiPortKey, 19633);

  Future<void> setFushiApiPort(int value) async {
    await setPref(fushiApiPortKey, value);
    notifyListeners();
  }

  String get fushiApiKey => prefOf<String>('yomitan_api_key', '');

  Future<void> setFushiApiKey(String value) async {
    await setPref('yomitan_api_key', value);
    notifyListeners();
  }

  /// Fushi API「允许谁连」（[FushiApiAccessMode.wireName]）。缺省 = `lan`：改造前
  /// 服务恒绑 0.0.0.0，升级的老用户保持原样不断连（用户 2026-10-20 拍板）。
  FushiApiAccessMode get fushiApiAccessMode => FushiApiAccessMode.fromWireName(
    prefOf<String>(fushiApiAccessModeKey, 'lan'),
  );

  Future<void> setFushiApiAccessMode(FushiApiAccessMode value) async {
    await setPref(fushiApiAccessModeKey, value.wireName);
    notifyListeners();
  }

  /// 由偏好拼出的网络层访问策略。白名单写入前已在设置里校验过，这里遇到非法条目
  /// （手改偏好 / 旧数据）只丢弃该条——丢弃只会收紧放行范围，不会放宽。
  FushiApiAccessPolicy get fushiApiAccessPolicy => FushiApiAccessPolicy(
    mode: fushiApiAccessMode,
    allowedNetworks: parseFushiIpNetworks(fushiApiAllowedNetworks).networks,
  );

  /// 「指定网段」模式的白名单原文（每行一个 IP / CIDR）。
  String get fushiApiAllowedNetworks =>
      prefOf<String>(fushiApiAllowedNetworksKey, '');

  Future<void> setFushiApiAllowedNetworks(String value) async {
    await setPref(fushiApiAllowedNetworksKey, value);
    notifyListeners();
  }

  // ── 实验性：键盘/手柄焦点导航 ──────────────────────────────────────────
  // 整套自定义焦点导航（FushiFocusRoot/Ring + 手柄/方向键焦点移动）默认关闭，
  // 关闭时回退到 Flutter 原生焦点遍历。空格不再确认焦点的行为不受此开关影响。

  bool get experimentalFocusNavigationEnabled =>
      prefOf<bool>('experimental_focus_navigation_enabled', false);

  Future<void> setExperimentalFocusNavigationEnabled(bool value) async {
    await setPref('experimental_focus_navigation_enabled', value);
    notifyListeners();
  }

  // ── texthooker ───────────────────────────────────────────────────────

  static const String _texthookerDefaultUrls =
      'ws://localhost:6677\nws://localhost:9001\nws://localhost:2333';

  bool get texthookerEnabled => prefOf<bool>('texthooker_enabled', false);

  Future<void> setTexthookerEnabled(bool value) async {
    await setPref('texthooker_enabled', value);
    notifyListeners();
  }

  List<String> get texthookerUrls {
    final String raw = prefOf<String>(
      'texthooker_urls',
      _texthookerDefaultUrls,
    );
    return raw
        .split('\n')
        .map((String s) => s.trim())
        .where((String s) => s.isNotEmpty)
        .toList();
  }

  Future<void> setTexthookerUrls(List<String> urls) async {
    await setPref('texthooker_urls', urls.join('\n'));
    notifyListeners();
  }

  /// 捕获工作台「新句自动查词」（反馈 q9Jcu_Zr2_）：新台词到达且列表在跟随实时时，
  /// 自动从该句第一个可查字起弹查词。默认关——自动弹窗会挡画面、频繁打扰。
  bool get texthookerAutoLookupNewLines =>
      prefOf<bool>('texthooker_auto_lookup_new_lines', false);

  Future<void> setTexthookerAutoLookupNewLines(bool value) async {
    await setPref('texthooker_auto_lookup_new_lines', value);
    notifyListeners();
  }

  // ── galgame 游戏库（首页「游戏」tab）─────────────────────────────────────

  /// legacy：v55 之前用户添加的 galgame 列表（单一 JSON 数组落 KV 表）。
  ///
  /// 真相源自 v55 起是 Drift 表 `galgames`（迁移已一次性回填，见契约 §1.7），app 侧
  /// 读写走 `GalgameRepository`。这两个访问器**只**留作回滚兜底/诊断，新代码别再用。
  List<GalgameEntry> get legacyGalgames =>
      decodeGalgameLibrary(prefOf<String>('galgame_library', ''));

  /// 见 [legacyGalgames]。
  Future<void> setLegacyGalgames(List<GalgameEntry> games) async {
    await setPref('galgame_library', encodeGalgameLibrary(games));
    notifyListeners();
  }

  /// 游戏库页的排序/筛选视图偏好（`GalgameLibraryView.encode()` 的 JSON 串）。
  /// 空串 = 默认视图。走现有偏好体系，不为一个视图状态新建表。
  String get galgameLibraryView => prefOf<String>('galgame_library_view', '');

  Future<void> setGalgameLibraryView(String encoded) async {
    await setPref('galgame_library_view', encoded);
    notifyListeners();
  }

  // ── desktop global lookup ────────────────────────────────────────────

  // TODO-1030 M0 — 全局查词（应用外）是否抓取选中文本周围的上下文句。默认 false：
  // 抓取要读前台应用的 UIA 文本，隐私敏感，用户显式开启才启用；关闭时全局查词只用
  // 剪贴板拿到的纯选中串（现状），不接触前台应用文本。
  bool get globalContextCaptureEnabled =>
      prefOf<bool>('lookup.global_context_capture', false);

  Future<void> setGlobalContextCaptureEnabled(bool value) async {
    await setPref('lookup.global_context_capture', value);
    notifyListeners();
  }

  /// 查词输入框希望输入法切到哪种语言（BCP-47，`ja` / `zh-Hans` / `ko`…）。
  /// 空串 = 未设置，不碰输入法——默认不动用户的系统输入法状态。
  ///
  /// 这**不是**「查词的目标语言」：查词流水线语言无关（18 种变换表全量加载是有意
  /// 设计），`AppModel.targetLanguage` 那个恒定单值的假抽象已于 2026-07-26 删除且
  /// 有守卫钉着。本偏好只决定输入法/软键盘切到哪种语言，不进查询链路。
  String get lookupImeLanguage => prefOf<String>('lookup.ime_language', '');

  Future<void> setLookupImeLanguage(String value) async {
    await setPref('lookup.ime_language', value);
    notifyListeners();
  }

  /// 应用内悬浮球（设置 → 悬浮球，`docs/specs/2026-09-28-floating-ball.md`）。
  /// 默认开。旧版三态 `floating_ball.mode` 里显式选过「关」的用户保持关。
  bool get floatingBallInApp {
    final Object? value = getPref('floating_ball.in_app', defaultValue: null);
    if (value is bool) return value;
    return getPref('floating_ball.mode', defaultValue: '') != 'off';
  }

  Future<void> setFloatingBallInApp(bool value) async {
    await setPref('floating_ball.in_app', value);
    notifyListeners();
  }

  /// 展开按钮旁的可见文字；tooltip / 无障碍名称不受此偏好影响。
  bool get floatingBallShowLabels =>
      prefOf<bool>('floating_ball.show_labels', true);

  Future<void> setFloatingBallShowLabels(bool value) async {
    await setPref('floating_ball.show_labels', value);
    notifyListeners();
  }

  /// 应用内悬浮球球径（dp）与收起态不透明度；读出时夹进可调范围，坏值落回出厂。
  /// 应用外原生球不读这两项（原生几何另有常量）。
  double get floatingBallSize {
    final double d = get(kFloatingBallSizePref);
    if (!d.isFinite) return kReaderFloatingBallSize;
    return d.clamp(kReaderFloatingBallMinSize, kReaderFloatingBallMaxSize);
  }

  Future<void> setFloatingBallSize(double value) async {
    await set(kFloatingBallSizePref, value);
    notifyListeners();
  }

  double get floatingBallIdleOpacity {
    final double d = get(kFloatingBallIdleOpacityPref);
    if (!d.isFinite) return kReaderFloatingBallIdleOpacity;
    return d.clamp(
      kReaderFloatingBallMinIdleOpacity,
      kReaderFloatingBallMaxIdleOpacity,
    );
  }

  Future<void> setFloatingBallIdleOpacity(double value) async {
    await set(kFloatingBallIdleOpacityPref, value);
    notifyListeners();
  }

  /// 应用外悬浮球（Android）收起态点一下做什么（[FloatingBallTapAction]）：出厂
  /// 展开按钮；选了剪贴板查词 / 截屏识字时直接执行、长按才展开。旧版 bool
  /// `floating_ball.tap_clipboard`（「点球查剪贴板」）在新键没写过时折成剪贴板。
  FloatingBallTapAction get floatingBallTapAction =>
      FloatingBallTapAction.fromStorage(
        getPref('floating_ball.tap_action', defaultValue: null),
        legacyTapClipboard:
            getPref('floating_ball.tap_clipboard', defaultValue: false) == true,
      );

  Future<void> setFloatingBallTapAction(FloatingBallTapAction value) async {
    await setPref('floating_ball.tap_action', value.storageValue);
    notifyListeners();
  }

  /// 截屏识字 / 拍照查词制卡时把所点文字所在文本块的截图放进卡片图片字段（与漫画卡图
  /// 同一通道，反馈 Gz7z6Y6Mbr）。默认开。
  bool get screenOcrCardImage => prefOf<bool>('screen_ocr.card_image', true);

  Future<void> setScreenOcrCardImage(bool value) async {
    await setPref('screen_ocr.card_image', value);
    notifyListeners();
  }

  /// 截屏识字 / 拍照查词每次点「+」制卡前先推出截图框选页（拍板 EuOLprw_dV 选 b：
  /// 用户想让卡图带上文字旁边的发帖人、时间等上下文）。「制卡」按框出图，「×」不制这张
  /// 卡。只在 [screenOcrCardImage] 开着时生效。默认关：一键「+」照旧自动裁到文本块。
  bool get screenOcrCardFrameOnMine =>
      prefOf<bool>('screen_ocr.card_frame_on_mine', false);

  Future<void> setScreenOcrCardFrameOnMine(bool value) async {
    await setPref('screen_ocr.card_frame_on_mine', value);
    notifyListeners();
  }

  /// Android 截屏识字「保持截屏会话」：第一次同意后录屏会话常驻，之后截屏识字直接取
  /// 最新帧，不再弹系统确认框（反馈 9bdhVTgq3A / LHyeNKyYjH）。默认关。
  bool get screenOcrKeepCaptureSession =>
      prefOf<bool>('screen_ocr.keep_capture_session', false);

  Future<void> setScreenOcrKeepCaptureSession(bool value) async {
    await setPref('screen_ocr.keep_capture_session', value);
    notifyListeners();
  }

  /// 电脑端（Windows）「缓存其他应用的声音」开关的偏好键（设备本地）。
  static const String crossAppAudioCaptureDesktopKey =
      'mining_app_audio_capture_desktop';

  /// 电脑端「缓存其他应用的声音」（拍板 design-cross-app-audio-desktop）：开着时启动即
  /// 常驻录系统混音环（与 galgame 会话共用同一路 loopback），应用外查词制卡带查词前最后
  /// 一句语音。默认关。Android 不持久化（每次都要用户重新同意屏幕共享）。
  bool get crossAppAudioCaptureDesktop =>
      prefOf<bool>(crossAppAudioCaptureDesktopKey, false);

  Future<void> setCrossAppAudioCaptureDesktop(bool value) async {
    await setPref(crossAppAudioCaptureDesktopKey, value);
    notifyListeners();
  }

  /// 桌面截屏识字的 OCR 引擎设置（反馈 Eemf0HOZhj）：出厂跟随全局 OCR 引擎偏好
  /// （[mangaOcrEnginePreference]），解析见 [resolveScreenOcrEngine]。
  ScreenOcrEngineSetting get screenOcrEngine =>
      ScreenOcrEngineSetting.fromStorage(
        prefOf<String>(
          'screen_ocr.engine',
          ScreenOcrEngineSetting.followGlobal.storageValue,
        ),
      );

  Future<void> setScreenOcrEngine(ScreenOcrEngineSetting value) async {
    await setPref('screen_ocr.engine', value.storageValue);
    notifyListeners();
  }

  /// OCR 游戏模式上次框选的台词区域（`GalOcrRegion.toJson` 的 JSON 串）；没框过为 null。
  String? get galOcrRegionJson => prefOrNull<String>('gal_ocr_region');

  Future<void> setGalOcrRegionJson(String json) =>
      setPref('gal_ocr_region', json);

  /// 应用外悬浮球菜单里有没有「打开 Fushi」。默认有；习惯切屏回 Fushi 的人可以
  /// 关掉（反馈 9bdhVTgq3A）。
  bool get floatingBallSystemOpenApp =>
      prefOf<bool>('floating_ball.system_open_app', true);

  Future<void> setFloatingBallSystemOpenApp(bool value) async {
    await setPref('floating_ball.system_open_app', value);
    notifyListeners();
  }

  /// 应用外悬浮球（Android 悬浮窗服务 / Windows、macOS 置顶窗口）。默认关。旧版
  /// 选过 `system` 的用户保持开。不支持的平台（iOS / Linux）读到 true 也不起球。
  bool get floatingBallSystem {
    final Object? value = getPref('floating_ball.system', defaultValue: null);
    if (value is bool) return value;
    return getPref('floating_ball.mode', defaultValue: '') == 'system';
  }

  Future<void> setFloatingBallSystem(bool value) async {
    await setPref('floating_ball.system', value);
    notifyListeners();
  }

  /// 关掉的悬浮球回到 Fushi 时自动恢复哪些（见 [FloatingBallAutoRestore]）。
  /// 默认「仅应用内」：与引入本设置前的行为一致。
  FloatingBallAutoRestore get floatingBallAutoRestore =>
      FloatingBallAutoRestore.fromStorage(
        getPref('floating_ball.auto_restore', defaultValue: null),
      );

  Future<void> setFloatingBallAutoRestore(FloatingBallAutoRestore value) async {
    await setPref('floating_ball.auto_restore', value.storageValue);
    notifyListeners();
  }

  /// 某个场景的悬浮球按钮 id（目录顺序）；从没设过 =
  /// [FloatingBallScope.defaultButtons]。旧版只有一份全局按钮勾选
  /// （`floating_ball.actions`）：没单独设过的场景沿用它对全局按钮的取舍。
  List<String> floatingBallButtons(FloatingBallScope scope) {
    final String raw = prefOf<String>(_floatingBallButtonsKey(scope), '');
    if (raw.isEmpty) {
      final String legacy = prefOf<String>('floating_ball.actions', '');
      if (legacy.isNotEmpty) {
        final Set<String> kept = legacy == '-'
            ? <String>{}
            : legacy.split(',').map((String s) => s.trim()).toSet();
        // 专属按钮按出厂，全局按钮完全按旧勾选：它是用户明确选过的，不能被
        // 按场景收窄的出厂值（[FloatingBallGlobalAction.onByDefaultIn]）筛掉。
        final Set<String> sceneDefaults = scope.defaultButtons.toSet();
        return <String>[
          for (final String id in scope.catalog)
            if (FloatingBallGlobalAction.fromStorage(id) == null
                ? sceneDefaults.contains(id)
                : kept.contains(id))
              id,
        ];
      }
    }
    return scope.decodeButtons(raw);
  }

  Future<void> setFloatingBallButtons(
    FloatingBallScope scope,
    Iterable<String> ids,
  ) async {
    await setPref(_floatingBallButtonsKey(scope), scope.encodeButtons(ids));
    notifyListeners();
  }

  static String _floatingBallButtonsKey(FloatingBallScope scope) =>
      switch (scope) {
        FloatingBallScope.reader => 'floating_ball.buttons.reader',
        FloatingBallScope.manga => 'floating_ball.buttons.manga',
        FloatingBallScope.video => 'floating_ball.buttons.video',
        FloatingBallScope.general => 'floating_ball.buttons.general',
        FloatingBallScope.system => 'floating_ball.buttons.system',
      };

  /// 桌面应用外悬浮球的停靠边与纵向比例（与应用内球分开存：两颗球可以同时在）。
  /// Android 原生球的位置存在原生偏好里，不走这里。
  String get floatingBallSystemDock =>
      prefOf<String>('floating_ball.system_dock', 'right');

  double get floatingBallSystemVerticalFraction =>
      (prefOf<num>('floating_ball.system_y', 0.35)).toDouble();

  Future<void> setFloatingBallSystemPosition(String dock, double fraction) =>
      // 一个逻辑位置、两个键：同一事务落盘，不会只写进一半。
      setPrefs(<String, dynamic>{
        'floating_ball.system_dock': dock,
        'floating_ball.system_y': fraction,
      });

  /// 应用内悬浮球停靠边（`left` / `right`）与球心纵向比例。
  String get floatingBallDock => prefOf<String>('floating_ball.dock', 'right');

  double get floatingBallVerticalFraction =>
      (prefOf<num>('floating_ball.y', 0.62)).toDouble();

  Future<void> setFloatingBallPosition(String dock, double fraction) async {
    await setPref('floating_ball.dock', dock);
    await setPref('floating_ball.y', fraction);
    // 不 notifyListeners：位置只在松手时落库，球自己已持有新值，广播只会让
    // 宿主多重建一次。
  }

  /// 防截屏（桌面查词浮窗，Windows）—— 覆盖窗设 SetWindowDisplayAffinity
  /// (WDA_EXCLUDEFROMCAPTURE)，对用户可见但从截图 / 录屏 / 屏幕共享排除。
  /// 默认 false（用户要求默认关闭，2026-07）。
  /// 存储键 `clipboard_panel_block_capture` 是历史名（该偏好最初随剪贴板面板引入，
  /// 面板已删；持久化键冻结不追改，避免用户已存的开关值丢失）。
  bool get lookupBlockCapture =>
      prefOf<bool>('clipboard_panel_block_capture', false);

  Future<void> setLookupBlockCapture(bool value) async {
    await setPref('clipboard_panel_block_capture', value);
    notifyListeners();
  }

  /// 应用外快捷键总开关（桌面）：OS 级热键、鼠标侧键、手柄这三条在别的程序
  /// 前台时也生效的触发源是否装上。默认开；与查词页模块（`ModuleId.lookup`）
  /// 无关——维护者拍板 pr3605：热键单独一个开关。
  bool get appExternalHotkeysEnabled =>
      prefOf<bool>('app_external_hotkeys_enabled', true);

  Future<void> setAppExternalHotkeysEnabled(bool value) async {
    await setPref('app_external_hotkeys_enabled', value);
    notifyListeners();
  }

  final int defaultSearchDebounceDelay = 100;

  int get searchDebounceDelay =>
      prefOf<int>('auto_search_debounce_delay', defaultSearchDebounceDelay);

  void setSearchDebounceDelay(int debounceDelay) async {
    await setPref('auto_search_debounce_delay', debounceDelay);
    notifyListeners();
  }

  final double defaultDictionaryFontSize = 16;

  double get dictionaryFontSize =>
      prefOf<double>('dictionary_entry_font_size', defaultDictionaryFontSize);

  void setDictionaryFontSize(double fontSize) async {
    await setPref('dictionary_entry_font_size', fontSize);
    notifyListeners();
  }

  /// 查词弹窗独立缩放系数（反馈 2jGkpD-iD6），乘在界面大小之上；读写都夹进
  /// [kPopupUiScaleMin]..[kPopupUiScaleMax]，非法值回落 1.0。
  double get popupUiScale => clampPopupUiScaleFactor(
    (prefOf<num>('popup_ui_scale', kPopupUiScaleDefault)).toDouble(),
  );

  Future<void> setPopupUiScale(double factor) async {
    await setPref('popup_ui_scale', clampPopupUiScaleFactor(factor));
    notifyListeners();
  }

  final double defaultPopupMaxWidth = kLookupPopupDefaultWidth;

  double get popupMaxWidth =>
      prefOf<double>('popup_max_width', defaultPopupMaxWidth);

  void setPopupMaxWidth(double width) async {
    await setPref('popup_max_width', width);
    notifyListeners();
  }

  final double defaultPopupMaxHeight = kLookupPopupDefaultHeight;

  double get popupMaxHeight =>
      prefOf<double>('popup_max_height', defaultPopupMaxHeight);

  void setPopupMaxHeight(double height) async {
    await setPref('popup_max_height', height);
    notifyListeners();
  }

  // 查词弹窗尺寸精细化（2026-07-13 设计）：app 外覆盖窗 / 浏览器扩展各自可「独立尺寸」。
  // 默认 independent=false → 跟随 app 内 popupMaxWidth/Height；用户显式解锁后用各自键。
  // 各自宽/高默认值等于 app 内默认（400×360），保证解锁瞬间不跳尺寸。

  bool get overlayLookupIndependentSize =>
      prefOf<bool>('overlay_lookup_independent_size', false);

  Future<void> setOverlayLookupIndependentSize(bool value) async {
    await setPref('overlay_lookup_independent_size', value);
    notifyListeners();
  }

  double get overlayLookupMaxWidth =>
      prefOf<double>('overlay_lookup_max_width', defaultPopupMaxWidth);

  void setOverlayLookupMaxWidth(double width) async {
    await setPref('overlay_lookup_max_width', width);
    notifyListeners();
  }

  double get overlayLookupMaxHeight =>
      prefOf<double>('overlay_lookup_max_height', defaultPopupMaxHeight);

  void setOverlayLookupMaxHeight(double height) async {
    await setPref('overlay_lookup_max_height', height);
    notifyListeners();
  }

  // 游戏内查词卡（galgame hook 直接贴进游戏画面的那张）是**第三个形态**。它与 app 外
  // 覆盖窗曾共用 overlay 那组键，于是「游戏里合适」和「桌面上合适」只能二选一——真机上
  // 表现为一个过小、另一个过大。合适尺寸本就不同：覆盖窗浮在整块桌面上，游戏内卡片要
  // 挤在游戏客户区里且不能遮住正文，所以给它自己的键。默认同样 independent=false，
  // 跟随 app 内共享值，解锁后才用自己的宽高（解锁瞬间不跳尺寸）。
  bool get galCardLookupIndependentSize =>
      prefOf<bool>('gal_card_lookup_independent_size', false);

  Future<void> setGalCardLookupIndependentSize(bool value) async {
    await setPref('gal_card_lookup_independent_size', value);
    notifyListeners();
  }

  double get galCardLookupMaxWidth =>
      prefOf<double>('gal_card_lookup_max_width', defaultPopupMaxWidth);

  void setGalCardLookupMaxWidth(double width) async {
    await setPref('gal_card_lookup_max_width', width);
    notifyListeners();
  }

  double get galCardLookupMaxHeight =>
      prefOf<double>('gal_card_lookup_max_height', defaultPopupMaxHeight);

  void setGalCardLookupMaxHeight(double height) async {
    await setPref('gal_card_lookup_max_height', height);
    notifyListeners();
  }

  bool get extensionPopupIndependentSize =>
      prefOf<bool>('extension_popup_independent_size', false);

  Future<void> setExtensionPopupIndependentSize(bool value) async {
    await setPref('extension_popup_independent_size', value);
    notifyListeners();
  }

  double get extensionPopupMaxWidth =>
      prefOf<double>('extension_popup_max_width', defaultPopupMaxWidth);

  void setExtensionPopupMaxWidth(double width) async {
    await setPref('extension_popup_max_width', width);
    notifyListeners();
  }

  double get extensionPopupMaxHeight =>
      prefOf<double>('extension_popup_max_height', defaultPopupMaxHeight);

  void setExtensionPopupMaxHeight(double height) async {
    await setPref('extension_popup_max_height', height);
    notifyListeners();
  }

  // TODO-776: number of dictionary blocks rendered per row inside one entry's
  // glossary section (experimental). Default 1 = the classic single vertical
  // column; clamped to 1..4 both on read and write so a corrupt/out-of-range
  // stored value can never reach the CSS grid as an absurd column count.
  int get popupDictionaryColumns =>
      (prefOf<int>('popup_dictionary_columns', 1)).clamp(1, 4);

  /// TODO-1357: 用户是否显式设过弹窗列数。区分「从未设→用平台默认（桌面 2 / 移动 1，
  /// 在 `PopupDictionaryEntry.popupDictionaryColumns` 解析）」与「显式设过→遵从其值」（三态）。
  bool get hasExplicitPopupDictionaryColumns =>
      containsKey('popup_dictionary_columns');

  Future<void> setPopupDictionaryColumns(int columns) async {
    await setPref('popup_dictionary_columns', columns.clamp(1, 4));
    notifyListeners();
  }

  // TODO-845: how many leading *rows* of dictionary blocks the lookup popup
  // auto-expands (force-open <details>) even when "collapse dictionaries" is on.
  // The unit is rows, not blocks: popup.js expands `rows × effective columns`
  // (see autoExpandCount there), so the expanded region is always whole top rows
  // and never fights the --dict-columns masonry. Default 1 preserves the
  // historical "only the first dictionary is expanded" behaviour, because the
  // default column count is 1 (1 row × 1 column === 1 block).
  //
  // The storage key keeps its legacy `popup_auto_expand_dictionaries` name so
  // existing stored values carry over untouched. Clamped to 0..6 on read and
  // write so a corrupt/out-of-range stored value can never reach popup.js as an
  // absurd expand threshold; the clamp range is identical to the lookup settings
  // slider min/max.
  int get popupAutoExpandDictionaries =>
      (prefOf<int>('popup_auto_expand_dictionaries', 1)).clamp(0, 6);

  /// TODO-1357: 用户是否显式设过自动展开词典数（三态，同 [hasExplicitPopupDictionaryColumns]）。
  bool get hasExplicitPopupAutoExpandDictionaries =>
      containsKey('popup_auto_expand_dictionaries');

  Future<void> setPopupAutoExpandDictionaries(int count) async {
    await setPref('popup_auto_expand_dictionaries', count.clamp(0, 6));
    notifyListeners();
  }

  /// 查词弹窗词条头按钮的排布与额外制卡按钮（拍板台 b1JDe8McbS）。按原始串 memo 解析
  /// 结果：每次查词注入都要读它，不能每次都 jsonDecode。
  PopupHeaderButtonsConfig get popupHeaderButtons {
    final String text = get(kPopupHeaderButtonsPref);
    final ({String raw, PopupHeaderButtonsConfig config})? memo =
        _popupHeaderButtonsMemo;
    if (memo != null && memo.raw == text) return memo.config;
    final PopupHeaderButtonsConfig config = PopupHeaderButtonsConfig.parse(
      text,
    );
    _popupHeaderButtonsMemo = (raw: text, config: config);
    return config;
  }

  ({String raw, PopupHeaderButtonsConfig config})? _popupHeaderButtonsMemo;

  Future<void> setPopupHeaderButtons(PopupHeaderButtonsConfig config) async {
    final PopupHeaderButtonsConfig normalized = config.normalized();
    await set(
      kPopupHeaderButtonsPref,
      normalized.isDefault ? '' : normalized.encode(),
    );
    notifyListeners();
  }

  // Default OFF (smooth/animated popup scrolling). Instant (no-animation)
  // jump scrolling is an e-ink opt-in enabled only by the dedicated lookup
  // setting. getPref returns this default solely when the key was never set,
  // so existing users who already toggled the switch keep their stored value.
  bool get popupInstantScroll => prefOf<bool>('popup_instant_scroll', false);

  Future<void> setPopupInstantScroll(bool value) async {
    await setPref('popup_instant_scroll', value);
    notifyListeners();
  }

  // 瞬时滚动步长：一次跳被滚表面视口高度的多大比例。BUG-2284 / BUG-2415 里写死在
  // popup.js 的 POPUP_EINK_WHEEL_VIEWPORT_FRACTION(0.5) / POPUP_EINK_TOUCH_VIEWPORT_
  // FRACTION(0.25) 现在只是默认值；墨水屏尺寸与刷新特性差异大，用户按自己的屏调。
  // 两条路径各一个旋钮：滚轮是离散 notch（一格跳半屏顺手），触摸是量化的 1:1 跟手
  // （手指滑满一步才跳一步，1/4 屏更跟手）——默认值本就不同，硬合成一个会改掉其中
  // 一边的现有行为。clamp 到 [0.1, 1.0]：popup.js 侧同样夹在 [MIN_STEP, 一屏] 内，
  // 永不一步跳过整屏内容。下发通道与 popupInstantScroll 完全同法（in-app 注入
  // window.__fushiPopupInstantScroll{Wheel,Touch}Step；扩展经 theme
  // --fushi-instant-scroll-wheel-step，触摸半边扩展侧不挂所以不下发）。
  static const double kPopupInstantScrollWheelStepDefault = 0.5;
  static const double kPopupInstantScrollTouchStepDefault = 0.25;
  static const double kPopupInstantScrollStepMin = 0.1;
  static const double kPopupInstantScrollStepMax = 1.0;

  static double _clampInstantScrollStep(Object? raw, double fallback) {
    if (raw is! num) return fallback;
    final double v = raw.toDouble();
    if (!v.isFinite) return fallback;
    return v.clamp(kPopupInstantScrollStepMin, kPopupInstantScrollStepMax);
  }

  double get popupInstantScrollWheelStep => _clampInstantScrollStep(
    getPref(
      'popup_instant_scroll_wheel_step',
      defaultValue: kPopupInstantScrollWheelStepDefault,
    ),
    kPopupInstantScrollWheelStepDefault,
  );

  Future<void> setPopupInstantScrollWheelStep(double value) async {
    await setPref(
      'popup_instant_scroll_wheel_step',
      _clampInstantScrollStep(value, kPopupInstantScrollWheelStepDefault),
    );
    notifyListeners();
  }

  double get popupInstantScrollTouchStep => _clampInstantScrollStep(
    getPref(
      'popup_instant_scroll_touch_step',
      defaultValue: kPopupInstantScrollTouchStepDefault,
    ),
    kPopupInstantScrollTouchStepDefault,
  );

  Future<void> setPopupInstantScrollTouchStep(double value) async {
    await setPref(
      'popup_instant_scroll_touch_step',
      _clampInstantScrollStep(value, kPopupInstantScrollTouchStepDefault),
    );
    notifyListeners();
  }

  // BUG-1026：查词弹窗滚轮速度倍率。popup.js 的粗鼠标 notch 用 0.24 降速系数（BUG-260），
  // 部分用户觉得太慢；此倍率乘进 popup.js 的 factor（同乘粗鼠标 0.24 与触控板 1.0），
  // 作为统一「滚轮速度」旋钮。默认 1.0 与改前逐帧一致。clamp 0.5–5.0 防越界值把滚动放飞。
  // 一处存储驱动全部弹窗：in-app 三种弹窗经 popup_settings_injection 注入
  // window.__fushiPopupWheelSpeed；浏览器扩展弹窗经查词响应 theme 的 --fushi-wheel-speed 下发。
  double get popupWheelSpeed {
    final double v = (prefOf<num>('popup_wheel_speed', 1.0)).toDouble();
    return v.isFinite ? v.clamp(0.5, 5.0) : 1.0;
  }

  Future<void> setPopupWheelSpeed(double value) async {
    final double v = value.isFinite ? value.clamp(0.5, 5.0) : 1.0;
    await setPref('popup_wheel_speed', v);
    notifyListeners();
  }

  // TODO-108：查词弹窗显示模式。默认 OFF（跟随被查词位置，即现状的左/右/上/下避让）。
  // ON 时弹窗固定为屏幕底部一条全宽面板，忽略选区位置——适合需要稳定固定弹窗落点的
  // 用户。getPref 仅在 key 从未写过时返回默认 false，已切过开关的用户保留其存值。
  //
  // BUG-4713 起它只管**不属于四个媒体模块的宿主**（查词页 / 外部弹窗 / 悬浮歌词），
  // 不再是各模块的总开关；模块各自的值见 [popupBottomDockedIn]。键名冻结不改。
  bool get popupBottomDocked => prefOf<bool>('popup_bottom_docked', false);

  Future<void> setPopupBottomDocked(bool value) async {
    await setPrefs(<String, dynamic>{
      ..._popupBottomDockedPerModuleUpgrade(),
      'popup_bottom_docked': value,
    });
    notifyListeners();
  }

  /// 底部停靠数据的语义版本（bool，缺省 = 旧语义）。
  ///
  /// - 旧语义（缺省 / false）：模块 X 的有效值 = `popup_bottom_docked`（总开关）
  ///   ∧ `popup_bottom_docked_<X>`（细分开关，缺省 true）。
  /// - 新语义（true，BUG-4713）：模块 X 的有效值就是 `popup_bottom_docked_<X>`
  ///   （缺省 false），`popup_bottom_docked` 只管非模块宿主。
  ///
  /// 标记与那几个键**同住一处**：随 Profile 快照 / 备份 / 同步一起走，所以老快照、
  /// 老备份恢复回来时标记缺失，读侧按旧语义解释，有效值与它被保存时一致——不需要
  /// 只跑一次的启动迁移，也就没有「迁移标记被清后重跑把新数据再转一遍」的窗口。
  /// 第一次写任一相关键时（[_popupBottomDockedPerModuleUpgrade]）把旧语义的有效值
  /// 物化成新语义的各模块值，与标记、新写入同一次 [setPrefs] 落盘。
  ///
  /// 兼容层范围与清理条件：旧语义读路径只为「BUG-4713 之前保存的偏好 / Profile
  /// 快照 / 备份」服务。同步合并（`BackupMergeEngine`）不跨设备合并普通设置，只有
  /// 同机换包名迁移的 `adoptSourcePreferences` 会逐键取较新者——那条路径上标记与
  /// 模块键可能来自两份数据，结果按标记那一份的语义解释，属已知边界。等不再支持
  /// 恢复 BUG-4713 之前的快照 / 备份时，删掉旧语义分支与
  /// [_popupBottomDockedPerModuleUpgrade]，读侧只留新语义（标记键随之可废弃）。
  static const String popupBottomDockedPerModuleKey =
      'popup_bottom_docked_per_module';

  bool get _popupBottomDockedPerModule =>
      getPref(popupBottomDockedPerModuleKey, defaultValue: false) == true;

  /// 数据仍是旧语义时，返回把它原样（有效值不变）改写成新语义需要写入的键值；
  /// 已是新语义返回空表。调用方把它与自己的新值合进同一次 [setPrefs]。
  Map<String, dynamic> _popupBottomDockedPerModuleUpgrade() {
    if (_popupBottomDockedPerModule) return const <String, dynamic>{};
    return <String, dynamic>{
      for (final ModuleId module in kPopupBottomDockedModules)
        popupBottomDockedKeyFor(module)!: popupBottomDockedIn(module),
      popupBottomDockedPerModuleKey: true,
    };
  }

  /// 底部停靠在各媒体页里是否生效：每个模块一个独立开关，互不牵连，也不受
  /// [popupBottomDocked] 影响（BUG-4713）。不是所有场景都需要停靠：例如只想在
  /// 视频里固定弹窗、小说里仍跟随选区。顺序 = 设置页展示顺序。
  static const List<ModuleId> kPopupBottomDockedModules = <ModuleId>[
    ModuleId.books,
    ModuleId.manga,
    ModuleId.video,
    ModuleId.games,
  ];

  /// 按模块细分的持久化键。显式列出而不是拼 `module.name`（[ModuleId.prefKey]
  /// 的纪律：键永不随枚举改名漂移）；不在 [kPopupBottomDockedModules] 里的模块
  /// 返回 `null`，听非模块宿主的 [popupBottomDocked]。
  static String? popupBottomDockedKeyFor(ModuleId module) => switch (module) {
    ModuleId.books => 'popup_bottom_docked_books',
    ModuleId.manga => 'popup_bottom_docked_manga',
    ModuleId.video => 'popup_bottom_docked_video',
    ModuleId.games => 'popup_bottom_docked_games',
    _ => null,
  };

  /// [module] 的媒体页里查词弹窗实际是否底部停靠。新语义默认 OFF（与旧版总开关
  /// 默认 OFF 时的有效值一致）；旧语义数据按 [popupBottomDockedPerModuleKey] 的
  /// 说明解释。
  bool popupBottomDockedIn(ModuleId module) {
    final String? key = popupBottomDockedKeyFor(module);
    if (key == null) return popupBottomDocked;
    if (_popupBottomDockedPerModule) {
      return prefOf<bool>(key, false);
    }
    return popupBottomDocked && (prefOf<bool>(key, true));
  }

  Future<void> setPopupBottomDockedIn(ModuleId module, bool value) async {
    final String? key = popupBottomDockedKeyFor(module);
    if (key == null) {
      await setPopupBottomDocked(value);
      return;
    }
    await setPrefs(<String, dynamic>{
      ..._popupBottomDockedPerModuleUpgrade(),
      key: value,
    });
    notifyListeners();
  }

  /// 用户请求（Flow Launcher 式用法）：app 外热键把主窗置顶到查词页、查完按「返回
  /// 上一级」（默认 Esc）直接把窗口收回去，不用碰鼠标就回到之前的程序。默认 OFF——
  /// 首页根路由上 globalBack 原本是 no-op，开了才把这一步接成「最小化主窗」；只对
  /// 桌面有意义（移动端没有「最小化」这回事，消费端按平台早退）。
  bool get lookupPageEscapeMinimizesWindow =>
      prefOf<bool>('lookup_page_escape_minimizes_window', false);

  Future<void> setLookupPageEscapeMinimizesWindow(bool value) async {
    await setPref('lookup_page_escape_minimizes_window', value);
    notifyListeners();
  }

  /// 中文查词时是否简体 ↔ 繁體双向互查（键 [kLookupChineseScriptVariantsPrefKey]）。默认
  /// OFF：只查原文字形；打开后查 这个 也会出按 這個 建索引的词条（反之亦然）。只在查词
  /// 按中文处理时生效，判据见 `lookupUsesChineseScriptVariants`。
  bool get lookupChineseScriptVariants =>
      prefOf<bool>(kLookupChineseScriptVariantsPrefKey, false);

  Future<void> setLookupChineseScriptVariants(bool value) async {
    await setPref(kLookupChineseScriptVariantsPrefKey, value);
    notifyListeners();
  }

  /// 查词结果滚到顶后继续下拉 = 清空查询、回到搜索历史。默认 ON（原行为）；用户
  /// 往上翻结果时常顶到头被甩回历史（反馈 3D-JH966Kr），关掉后下拉什么都不做。
  bool get lookupPagePullToClear =>
      prefOf<bool>('lookup_page_pull_to_clear', true);

  Future<void> setLookupPagePullToClear(bool value) async {
    await setPref('lookup_page_pull_to_clear', value);
    notifyListeners();
  }

  /// 进入查词页（导航点「查词」）与查询被清空时，是否自动聚焦搜索框（移动端随之
  /// 弹出软键盘，BUG-2687 的有意行为）。默认 ON；键盘在小屏上占掉大半屏（反馈
  /// cczhbM7ZOI），关掉后只有用户自己点搜索框才弹。显式「聚焦搜索框」热键不受影响。
  bool get lookupPageAutoShowKeyboard =>
      prefOf<bool>('lookup_page_auto_show_keyboard', true);

  Future<void> setLookupPageAutoShowKeyboard(bool value) async {
    await setPref('lookup_page_auto_show_keyboard', value);
    notifyListeners();
  }

  bool get isFirstTimeSetup => prefOf<bool>('first_time_setup', true);

  void setFirstTimeSetupFlag() async {
    await setPref('first_time_setup', false);
  }

  /// 「功能模块」显隐：用户意愿的**唯一存储**，一个 [ModuleId] 一个键。
  ///
  /// 默认开（与旧版行为一致；复习 [ModuleId.srs] 老用户由一次性迁移写成关）；新手引导的功能选择与 设置 → 外观 → 功能模块
  /// 写同一真值。games（Windows）与浏览器扩展（桌面）的平台门控**不在这里**——
  /// 这里只存用户意愿，平台判据统一在 [ModuleId.availableOn] 判一次，合成见
  /// [ModuleVisibility.resolve]。首页/设置恒在，是全部关闭后的安全回退面，
  /// 没有对应 [ModuleId]。
  ///
  /// 此前这里是七对手写 getter/setter（22 行/模块），加一个模块要在 prefs /
  /// AppModel / 设置 schema / 引导 / 底栏 / macOS 侧栏各抄一遍，少抄一处就静默
  /// 漏一处门控。现在读写都走枚举，加模块只加一个 enum 值。
  ///
  /// 缺省值按模块取 [ModuleId.defaultEnabled]（全部默认开）。
  ///
  /// 复习例外：本安装的老 / 新用户判定（[settleSrsMiningTargetInstallDefault]）还没跑过
  /// 时按关读——与 [srsMiningTarget] 判定前按 'anki' 同一方向，老用户升级后在主进程
  /// 首启之前（:popup 进程、整层恢复老备份后）不会冒出复习入口。
  bool moduleEnabled(ModuleId module) {
    if (module == ModuleId.srs &&
        getPref(module.prefKey, defaultValue: null) == null &&
        getPref(srsMiningTargetInstallDefaultKey, defaultValue: null) == null) {
      return false;
    }
    return prefOf<bool>(module.prefKey, module.defaultEnabled);
  }

  Future<void> setModuleEnabled(ModuleId module, bool value) async {
    await setPref(module.prefKey, value);
    notifyListeners();
  }

  /// 「功能模块」的用户排序（底栏 / 侧栏 tab 顺序）。与开关同为设备本地键
  /// （[ModuleId.prefKeyDefs]）；缺省空 = 枚举顺序。
  List<ModuleId> get moduleOrder =>
      ModuleId.parseOrder(prefOf<String>(ModuleId.orderPrefKey, ''));

  /// 「设置」tab 在用户排序里的位置（[ModuleId.parseSettingsSlot]）；null = 最后。
  int? get moduleSettingsSlot =>
      ModuleId.parseSettingsSlot(prefOf<String>(ModuleId.orderPrefKey, ''));

  /// 写模块顺序。[settingsSlot] 必须显式给（保留现状就传 [moduleSettingsSlot]）：
  /// 顺序与设置位置存在同一个键里，漏传就会把用户排好的设置位置悄悄抹掉。
  Future<void> setModuleOrder(
    List<ModuleId> order, {
    required int? settingsSlot,
  }) async {
    await setPref(
      ModuleId.orderPrefKey,
      ModuleId.encodeOrder(order, settingsSlot: settingsSlot),
    );
    notifyListeners();
  }

  /// 新手引导完成标志。缺省值刻意取 **true**：既有安装升级上来不重弹引导；
  /// 全新安装在 HomePage 的 `first_time_setup` 首帧分支里显式写 false，向导
  /// 关闭后写回 true——中途杀进程下次启动值仍是 false，会重新弹出。备份合并的
  /// insert-if-absent 天然不会覆盖本键（描述本库自身状态，同 `first_time_setup`）。
  bool get onboardingCompleted => prefOf<bool>('onboarding_completed', true);

  Future<void> setOnboardingCompleted({required bool value}) async {
    await setPref('onboarding_completed', value);
  }

  /// 新手引导是否**走完**（最后一步点了「开始使用」）。与 [onboardingCompleted]
  /// 的区别：后者是「首启自动弹过了」，跳过 / 返回关掉向导也算；本键只认走完。
  /// 缺省 true（老安装不出首页引导卡），全新安装首帧显式写 false。
  bool get onboardingFinished => prefOf<bool>('onboarding_finished', true);

  Future<void> setOnboardingFinished({required bool value}) async {
    await setPref('onboarding_finished', value);
    notifyListeners();
  }

  /// 首页「新手引导」卡被点了「不再显示」。
  bool get onboardingHomeCardDismissed =>
      prefOf<bool>('onboarding_home_card_dismissed', false);

  Future<void> setOnboardingHomeCardDismissed({required bool value}) async {
    await setPref('onboarding_home_card_dismissed', value);
    notifyListeners();
  }

  final int defaultMaximumDictionaryTermsInResult = 10;

  int get maximumTerms =>
      prefOf<int>('maximum_terms', defaultMaximumDictionaryTermsInResult);

  void setMaximumTerms(int value) async {
    await setPref('maximum_terms', value);
    notifyListeners();
  }

  /// 词典扫描窗口长度（码点，反馈 ezCjUoU2QM）：查词与分词从查询串开头最多取几个码点
  /// 当最长候选。用户手动设过的值（夹到 [FushiDicts.minScanLength]..
  /// [FushiDicts.maxScanLength]，库里存了越界值也不外泄）；没设过为 null，此时按语言
  /// 取出厂值（[lookupScanLengthFor]）。
  int? get lookupScanLengthOverride {
    if (getPref('lookup_scan_length') == null) return null;
    return FushiDicts.clampScanLength(
      prefOf<int>('lookup_scan_length', FushiDicts.defaultScanLength),
    );
  }

  /// [languageTag] 下生效的扫描窗口：手动设置值优先，否则该语言的出厂值
  /// （[FushiDicts.defaultScanLengthFor]：英语 32、其余 16）。
  int lookupScanLengthFor(String? languageTag) =>
      lookupScanLengthOverride ?? FushiDicts.defaultScanLengthFor(languageTag);

  Future<void> setLookupScanLength(int value) async {
    await setPref('lookup_scan_length', FushiDicts.clampScanLength(value));
    notifyListeners();
  }

  /// 清掉手动设置，回到按语言的出厂值（设置页「恢复默认」）。
  Future<void> clearLookupScanLength() async {
    await removePref('lookup_scan_length');
    notifyListeners();
  }

  // ── home tab ─────────────────────────────────────────────────────────

  int get currentHomeTabIndex => prefOf<int>('current_home_tab_index', 0);

  Future<void> setCurrentHomeTabIndex(int index) async {
    await setPref('current_home_tab_index', index);
  }

  /// 旧开关「启动时打开查词」的持久化键，已由 [ModuleId.startupPrefKey] 取代。
  /// 只读不写：[ModuleId.startupPrefKey] 从未写过时据此迁移（开着 = 查词）。
  static const String legacyStartupDictionaryTabKey =
      'startup_default_dictionary_tab';

  /// 启动页模块；`null` = 默认（底栏第一个可见页）。只是用户意愿：所选模块此刻
  /// 是否可见由 `homeInitialTab` 判，不可见时回退默认。
  ///
  /// 迁移：新键从未写过（`getPref` 返回 null）时读旧开关——升级前开了「启动时打开
  /// 查词」的用户启动页 = 查词。新键一旦写过（含写成默认的空串），旧开关不再读。
  ModuleId? get startupModule {
    final Object? stored = getPref(ModuleId.startupPrefKey);
    if (stored is String) return ModuleId.tryParsePrefKey(stored);
    final bool legacyLookup = prefOf<bool>(
      legacyStartupDictionaryTabKey,
      false,
    );
    return legacyLookup ? ModuleId.lookup : null;
  }

  Future<void> setStartupModule(ModuleId? module) async {
    await setPref(ModuleId.startupPrefKey, module?.prefKey ?? '');
    notifyListeners();
  }

  bool get reverseNavigationBar =>
      prefOf<bool>('reverse_navigation_bar', false);

  void toggleReverseNavigationBar() async {
    await setPref('reverse_navigation_bar', !reverseNavigationBar);
    notifyListeners();
  }

  /// 宽屏主导航 rail（MD3 / M3 Expressive）用户手动选的展开 / 收起：
  /// `''` = 未选过（按窗口尺寸档：expanded 档展开、medium 档收起）、
  /// `'expanded'` / `'collapsed'`。由 rail 顶部的菜单钮切换并记忆。
  bool? get navRailExpanded {
    final String value = prefOf<String>('nav_rail_expanded', '');
    if (value == 'expanded') return true;
    if (value == 'collapsed') return false;
    return null;
  }

  Future<void> setNavRailExpanded(bool expanded) async {
    await setPref('nav_rail_expanded', expanded ? 'expanded' : 'collapsed');
  }

  /// MD3 悬浮底栏是否在图标下显示标签。默认关 = M3E floating toolbar 的纯图标
  /// 形态（标签进 tooltip / 语义；用户 2026-10-06「底部栏的文字砍掉」）。只有
  /// 显式打开过开关、库里存了 true 的用户才继续显示标签。
  bool get navBarLabelsVisible => prefOf<bool>('nav_bar_labels_visible', false);

  Future<void> setNavBarLabelsVisible(bool value) async {
    await setPref('nav_bar_labels_visible', value);
    notifyListeners();
  }

  /// 手机底栏形态（[AdaptiveNavBarStyle]）：平铺 / 分页滑动。没写过时取
  /// [AdaptiveNavBarStyle.defaultStyle]（2026-10-16 起为分页滑动）；只在用户
  /// 显式选择时落库，所以「没选过」与「选了平铺」可区分。
  AdaptiveNavBarStyle get navBarStyle =>
      AdaptiveNavBarStyle.fromPref(prefOf<String>('nav_bar_style', ''));

  Future<void> setNavBarStyle(AdaptiveNavBarStyle value) async {
    await setPref('nav_bar_style', value.prefValue);
    notifyListeners();
  }

  bool get reverseReaderBottomBar =>
      prefOf<bool>('reverse_reader_bottom_bar', false);

  void toggleReverseReaderBottomBar() async {
    await setPref('reverse_reader_bottom_bar', !reverseReaderBottomBar);
    notifyListeners();
  }

  /// 启用的 mpv 着色器（JSON 字符串数组的文件名，相对着色器目录）。空串=未启用。
  /// 解析/编码见 video_shader_manager.dart 的 encode/decodeEnabledShaders。
  String get videoShadersEnabled => prefOf<String>('video_shaders_enabled', '');

  Future<void> setVideoShadersEnabled(String json) async {
    await setPref('video_shaders_enabled', json);
    notifyListeners();
  }

  /// BUG-2032：随包 libmpv 是否编入 Lua（视频页建 Player 后读 `mpv-configuration`
  /// 探到的结果缓存，存 [MpvLuaCapability.name]）。全局设置页没有播放器，靠这份
  /// 缓存如实说明脚本开关在本平台是否可用。默认 unknown = 从未播过视频。
  MpvLuaCapability get videoMpvLuaCapability => MpvLuaCapability.fromName(
    prefOf<String>('video_mpv_lua_capability', 'unknown'),
  );

  Future<void> setVideoMpvLuaCapability(MpvLuaCapability value) async {
    if (videoMpvLuaCapability == value) return;
    await setPref('video_mpv_lua_capability', value.name);
    notifyListeners();
  }

  /// 用户手动指定的本机 mpv 配置/着色器目录（「从本机 mpv 导入」自动找不到时指定后
  /// 记住，下次优先扫它）。空串=未指定，走自动候选目录。
  String get videoMpvShaderDir => prefOf<String>('video_mpv_shader_dir', '');

  Future<void> setVideoMpvShaderDir(String dir) async {
    await setPref('video_mpv_shader_dir', dir);
    notifyListeners();
  }

  /// 视频字幕模糊（听力沉浸）开关：默认关闭。开启后字幕默认打码，悬停/点击显形。
  ///
  /// TODO-840 Part B：这是遮蔽模式三态的**历史 bool 投影**——[VideoSubtitleObscureMode.blur]
  /// / [VideoSubtitleObscureMode.hide] 都让本 getter 返回 true（旧版本回滚读到的就是
  /// 「开着遮蔽」、退化成模糊，不丢遮蔽意图）。真正的精确三态请读
  /// [videoSubtitleObscureMode]；本 getter 只是派生兼容层。
  bool get videoSubtitleBlur => prefOf<bool>('video_subtitle_blur', false);

  Future<void> setVideoSubtitleBlur(bool value) async {
    await setPref('video_subtitle_blur', value);
    notifyListeners();
  }

  /// 视频字幕「遮蔽模式」三态（TODO-840 Part B）：不遮蔽 / 模糊 / 隐藏。
  ///
  /// preferences 层 lazy 投影（非新 Drift schema）：历史键 `video_subtitle_blur`
  /// （[VideoSubtitleObscureMode.blurFlag]）+ 判别键 `video_subtitle_obscure_hide`
  /// （[VideoSubtitleObscureMode.hideFlag]）。还原走纯函数
  /// [VideoSubtitleObscureMode.fromFlags]，是读取与单测的共享真相源；写入两键一并落盘，
  /// 使旧版本只读历史键时退化成 blur。
  VideoSubtitleObscureMode get videoSubtitleObscureMode =>
      VideoSubtitleObscureMode.fromFlags(
        blurFlag: prefOf<bool>('video_subtitle_blur', false),
        hideFlag: prefOf<bool>('video_subtitle_obscure_hide', false),
      );

  /// 两个 key 是**同一个**三态设置，故走 [setPrefs] 单事务落盘（省一次事务提交，且
  /// 不留「blur 已落盘、hide 未落盘」的跨进程可观察中间态）。
  ///
  /// **刻意不 [notifyListeners]**（与本类多数 setter 不同，这是有意的例外）：遮蔽模式
  /// 只被视频页字幕层与视频设置面板读取，而 [AppModel] 把本仓库的通知转成全局广播
  /// （`prefsRepo.addListener(notifyListeners)`）——整体订阅它的页面（阅读器、查词页等，见
  /// `AppModelScope.everything`）会跟着重建一次，其余页面也要重算自己订的状态。B / Shift+B / H 是播放中的高频快捷键，为一个字幕开关重建整个
  /// app 正是「切换遮罩模式好卡」的主要成本。两个读取方各有自己的刷新路径：视频页
  /// `_setSubtitleObscureMode` 的 setState、设置面板 `_segmented` 的
  /// `settingsContext.refresh()`。**新增读取方必须自带刷新**，别在这里加回广播。
  Future<void> setVideoSubtitleObscureMode(
    VideoSubtitleObscureMode mode,
  ) async {
    await setPrefs(<String, dynamic>{
      'video_subtitle_blur': mode.blurFlag,
      'video_subtitle_obscure_hide': mode.hideFlag,
    });
  }

  /// 视频**副字幕**「遮蔽模式」三态（TODO-1382，镜像主字幕 [videoSubtitleObscureMode]）：
  /// 不遮蔽 / 模糊 / 隐藏，与主字幕相互独立。preferences 层 lazy 投影（非新 Drift
  /// schema）：键 `video_secondary_subtitle_blur`（[VideoSubtitleObscureMode.blurFlag]）
  /// + 判别键 `video_secondary_subtitle_obscure_hide`（[VideoSubtitleObscureMode.hideFlag]），
  /// 还原走同一纯函数 [VideoSubtitleObscureMode.fromFlags]（读取与单测共享真相源）。
  /// 默认 none：副字幕历史行为=正常显示、不遮蔽。
  VideoSubtitleObscureMode get videoSecondarySubtitleObscureMode =>
      VideoSubtitleObscureMode.fromFlags(
        blurFlag: prefOf<bool>('video_secondary_subtitle_blur', false),
        hideFlag: prefOf<bool>('video_secondary_subtitle_obscure_hide', false),
      );

  /// 单事务落盘 + 刻意不广播，理由与主字幕 [setVideoSubtitleObscureMode] 完全同构
  /// （Shift+G / Shift+H 同样是播放中高频快捷键）。
  Future<void> setVideoSecondarySubtitleObscureMode(
    VideoSubtitleObscureMode mode,
  ) async {
    await setPrefs(<String, dynamic>{
      'video_secondary_subtitle_blur': mode.blurFlag,
      'video_secondary_subtitle_obscure_hide': mode.hideFlag,
    });
  }

  /// 遮蔽态「悬停 / 点击临时显形」总闸；**默认 true**（历史行为：显形是遮蔽的内建
  /// 行为、关不掉）。关掉后模糊 / 隐藏在整句期间恒定生效——听力沉浸时鼠标恰好停在
  /// 字幕上或手指扫过盒面不再破功。只管**主字幕**，副字幕见
  /// [videoSecondarySubtitleObscureReveal]。
  ///
  /// 与遮蔽模式两个 setter 不同，本 setter **照常广播**：它是设置页 / 面板里的低频
  /// 开关（没有快捷键路径），一次全局重建换来所有读取方（overlay、面板回显）无条件
  /// 同步，不必各自补刷新。
  bool get videoSubtitleObscureReveal =>
      prefOf<bool>('video_subtitle_obscure_reveal', true);

  Future<void> setVideoSubtitleObscureReveal(bool value) async {
    await setPref('video_subtitle_obscure_reveal', value);
    notifyListeners();
  }

  /// 字幕遮布（盖住烧进画面的硬字幕，见 [VideoSubtitleMaskConfig]）。低频设置，
  /// setter 照常广播：播放页遮布层与设置面板回显无条件同步。
  VideoSubtitleMaskConfig get videoSubtitleMask =>
      VideoSubtitleMaskConfig.fromJson(
        prefOrNull<String>('video_subtitle_mask', defaultValue: ''),
      );

  Future<void> setVideoSubtitleMask(VideoSubtitleMaskConfig value) async {
    await setPref('video_subtitle_mask', value.toJson());
    notifyListeners();
  }

  /// [videoSubtitleMask] 的精确订阅：播放页的遮布层 / 编辑层据此跟随设置面板、控制
  /// 通道（`mask_adjust`）与作品级配置切换，只在遮布配置真的变了时才重建。
  late final ValueListenable<VideoSubtitleMaskConfig>
  videoSubtitleMaskListenable = DerivedValueListenable<VideoSubtitleMaskConfig>(
    this,
    () => videoSubtitleMask,
  );

  /// 副字幕的「临时显形」开关（用户要求主 / 副分开配置）。**未写过时继承主字幕的
  /// 值**：拆分前这是主副共用的一个总闸，关过它的老用户副字幕也得继续保持遮蔽。
  bool get videoSecondarySubtitleObscureReveal => prefOf<bool>(
    'video_secondary_subtitle_obscure_reveal',
    videoSubtitleObscureReveal,
  );

  Future<void> setVideoSecondarySubtitleObscureReveal(bool value) async {
    await setPref('video_secondary_subtitle_obscure_reveal', value);
    notifyListeners();
  }

  /// 视频字幕列表「自动滚动到当前播放句」开关（TODO-613）：默认开启，与
  /// [VideoSubtitleJumpPanel] 头部自动滚动按钮一一对应。旧版本这是面板的纯内存状态、
  /// 每次打开都重置成开；现在落 Drift `preferences`，用户关掉后跨开关 / 跨重启都记住。
  /// getPref 仅在该 key 从未写过时返回默认 true，已切过开关的用户保留其存值。
  bool get videoSubtitleListAutoScroll =>
      prefOf<bool>('video_subtitle_list_auto_scroll', true);

  Future<void> setVideoSubtitleListAutoScroll(bool value) async {
    await setPref('video_subtitle_list_auto_scroll', value);
    notifyListeners();
  }

  /// 视频字幕列表「点字幕查词」开关：默认开（与旧行为一致）；关掉后列表行只做跳转，
  /// 与 [VideoSubtitleJumpPanel] 头部的切换钮一一对应，跨开关 / 跨重启记住。
  bool get videoSubtitleListTapLookup =>
      prefOf<bool>('video_subtitle_list_tap_lookup', true);

  Future<void> setVideoSubtitleListTapLookup(bool value) async {
    await setPref('video_subtitle_list_tap_lookup', value);
    notifyListeners();
  }

  /// 视频字幕列表里**特效字幕**（歌词特效 / 屏幕字，拍板台 H7r4mf_z2n）是否按字幕自带
  /// 样式着色（left3545：显示样式，不筛选——两态列出的行相同），默认 false。与
  /// [VideoSubtitleJumpPanel] 的「显示特效字幕」切换钮一一对应，跨开关 / 跨重启记住；
  /// 只影响列表，不影响播放画面上的字幕。键名沿用（存量偏好键冻结）。
  bool get videoSubtitleListShowEffects =>
      prefOf<bool>('video_subtitle_list_show_effects', false);

  Future<void> setVideoSubtitleListShowEffects(bool value) async {
    await setPref('video_subtitle_list_show_effects', value);
    notifyListeners();
  }

  /// 视频字幕列表上次打开的页签（xlzGuK5YmD）：`VideoSubtitleListFilter.name`
  /// （`all` / `favorites`），默认 `all`。下次打开列表恢复到它，跨开关 / 跨重启记住。
  String get videoSubtitleListFilter =>
      prefOf<String>('video_subtitle_list_filter', 'all');

  Future<void> setVideoSubtitleListFilter(String value) async {
    await setPref('video_subtitle_list_filter', value);
    notifyListeners();
  }

  /// 视频字幕列表**行字号档位**（BUG-878）：档位下标（见 [VideoSubtitleJumpPanel] 的
  /// `_kFontScaleSteps`），默认 1（1.0x）。旧版本这是面板纯内存 State、每次重开都重置成
  /// 默认档；现在落 Drift `preferences`，用户放大后跨开关 / 跨重启都记住。仅在该 key 从未
  /// 写过时返回默认；越界由面板 seed 时 clamp（档位数组扩容后旧存值仍安全）。
  int get videoSubtitleListFontScaleIndex =>
      prefOf<int>('video_subtitle_list_font_scale_index', 1);

  Future<void> setVideoSubtitleListFontScaleIndex(int value) async {
    await setPref('video_subtitle_list_font_scale_index', value);
    notifyListeners();
  }

  /// 视频字幕列表**面板宽度**（逻辑像素，BUG-877）：默认 0 = 未自定义，页面按屏宽自适应
  /// （`screenWidth*0.28` 钳制）算宽；用户拖拽面板左边缘把手改宽后存实际像素值，跨开关 /
  /// 跨重启都记住。0 语义即「跟随自适应」，故清除自定义只需存回 0。页面读取时对存值再做
  /// 一次 clamp（防跨设备屏宽差异下存值超出合理范围）。
  double get videoSubtitleListWidth =>
      (prefOf<num>('video_subtitle_list_width', 0)).toDouble();

  Future<void> setVideoSubtitleListWidth(double value) async {
    await setPref('video_subtitle_list_width', value);
    notifyListeners();
  }

  /// 播放列表自动连播开关（TODO-639）：默认开启。一集播完后，开则倒计时自动进下一集
  /// （倒计时期间可点「取消」按钮停在本集），关则停在本集结束不自动推进。
  /// getPref 仅在该 key 从未写过时返回默认 true，已切过开关的用户保留其存值。
  bool get videoAutoPlayNext => prefOf<bool>('video_auto_play_next', true);

  Future<void> setVideoAutoPlayNext(bool value) async {
    await setPref('video_auto_play_next', value);
    notifyListeners();
  }

  /// 视频断点续播（video_resume.dart）。默认每个视频都续播（加开关前的行为）；
  /// 关掉只影响打开时的起点，进度照常记。
  VideoResumeMode get videoResumeMode => VideoResumeMode.fromWire(
    prefOrNull<String>(
      'video_resume_mode',
      defaultValue: VideoResumeMode.all.wire,
    ),
  );

  Future<void> setVideoResumeMode(VideoResumeMode value) async {
    await setPref('video_resume_mode', value.wire);
    notifyListeners();
  }

  /// 合集自动连播的选集顺序（拍板台 QHbRRctQdW）：顺序 / 随机。旧库没有该 key
  /// 时按顺序（历史行为），不需要迁移。
  VideoPlaylistOrder get videoPlaylistOrder => VideoPlaylistOrder.fromStorage(
    prefOf<String>(
      'video_playlist_order',
      VideoPlaylistOrder.fallback.storageValue,
    ),
  );

  Future<void> setVideoPlaylistOrder(VideoPlaylistOrder order) async {
    await setPref('video_playlist_order', order.storageValue);
    notifyListeners();
  }

  /// 原盘会话自动全屏（仅桌面端，默认开）：进原盘会话时窗口切全屏，退出时恢复进入前
  /// 的窗口状态（最大化 / 尺寸 / 位置）。
  bool get videoDiscAutoFullscreen =>
      prefOf<bool>('video_disc_auto_fullscreen', true);

  Future<void> setVideoDiscAutoFullscreen(bool value) async {
    await setPref('video_disc_auto_fullscreen', value);
    notifyListeners();
  }

  /// 原盘启动动画（默认开）：封面从卡片位置放大铺满再淡入盘菜单；减弱动态效果 /
  /// 墨水屏下时长本就归零。
  bool get videoDiscLaunchAnimation =>
      prefOf<bool>('video_disc_launch_animation', true);

  /// 作品图谱 L2：进入识别出的片头 / 片尾时自动跳过（默认关：识别是推断，让用户
  /// 自己决定开不开）。
  bool get videoThemeSongAutoSkip =>
      prefOf<bool>('video_theme_song_auto_skip', false);

  Future<void> setVideoThemeSongAutoSkip(bool value) async {
    await setPref('video_theme_song_auto_skip', value);
    notifyListeners();
  }

  Future<void> setVideoDiscLaunchAnimation(bool value) async {
    await setPref('video_disc_launch_animation', value);
    notifyListeners();
  }

  /// 原盘默认进入菜单（默认开）：原盘作品详情页的主按钮打开原盘菜单；关掉后主按钮
  /// 直接播放正片，菜单入口留在次按钮。
  bool get videoDiscOpenMenuByDefault =>
      prefOf<bool>('video_disc_open_menu_by_default', true);

  Future<void> setVideoDiscOpenMenuByDefault(bool value) async {
    await setPref('video_disc_open_menu_by_default', value);
    notifyListeners();
  }

  /// 底部细进度条开关：控制条淡出后，在视频最下方留一条主题色细线
  /// （B 站 / YouTube 同款）。**默认关**——控制条淡出本身就是「把画面让干净」，
  /// 再留一条常亮的线等于把这个意图撤回一半；想要的人去设置里开。getPref 仅在
  /// 该 key 从未写过时返回默认值，已切过的用户保留存值（首版默认开期间手动
  /// 关掉的人不会因为这次改默认被重新打开）。
  ///
  /// 小窗档不受它管：那里完整进度条已被 theme 收起，细线是唯一的进度指示，
  /// 判据统一在 `videoSlimProgressBarVisible`（video_controls_density.dart）。
  bool get videoSlimProgressBar =>
      prefOf<bool>('video_slim_progress_bar', false);

  Future<void> setVideoSlimProgressBar(bool value) async {
    await setPref('video_slim_progress_bar', value);
    notifyListeners();
  }

  /// 「跳转记录」顶栏返回 / 前进图标的自动隐藏秒数（0 = 不自动隐藏，默认）。到时
  /// 只隐藏图标，记录、面板与进度条刻度保留；下一次跳转再出现。
  ///
  /// 迁移：新键缺失时读一次旧的视频专用键 `video_jump_pill_auto_hide_seconds`
  /// ——用户显式设过「不隐藏」(0) 保留 0，设过任意秒数折到最短的新档位；旧键
  /// 也缺失（从没改过，旧默认 10 秒）= 新默认 0。
  int get jumpHistoryAutoHideSeconds {
    final Object? current = getPref('jump_history_auto_hide_seconds');
    if (current is int) return current;
    final Object? legacy = getPref('video_jump_pill_auto_hide_seconds');
    return migrateLegacyJumpPillAutoHide(legacy is int ? legacy : null);
  }

  Future<void> setJumpHistoryAutoHideSeconds(int value) async {
    await setPref('jump_history_auto_hide_seconds', value);
    notifyListeners();
  }

  /// 顶栏显示返回 / 前进图标（默认开）。关掉照样记录跳转。
  bool get jumpHistoryToolbar => prefOf<bool>('jump_history_toolbar', true);

  Future<void> setJumpHistoryToolbar(bool value) async {
    await setPref('jump_history_toolbar', value);
    notifyListeners();
  }

  /// 进度条 / 页码滑块上画跳转点刻度（默认开）。
  bool get jumpHistoryProgressMarks =>
      prefOf<bool>('jump_history_progress_marks', true);

  Future<void> setJumpHistoryProgressMarks(bool value) async {
    await setPref('jump_history_progress_marks', value);
    notifyListeners();
  }

  /// 播放器底栏时间显示「剩余时长」（`-12:34 / 24:00`）而不是已播时长。
  /// 默认 false；点按底栏时间切换并记住。
  bool get videoTimeDisplayRemaining =>
      prefOf<bool>('video_time_display_remaining', false);

  Future<void> setVideoTimeDisplayRemaining(bool value) async {
    await setPref('video_time_display_remaining', value);
    notifyListeners();
  }

  /// 旧本地封面补齐开关。现只控制 sidecar / 本地封面 sweep，不会发起元数据
  /// 网络请求；保留该偏好用于兼容已有设备设置。在线刮削统一由
  /// `VideoSourceScrapeCoordinator` 管理。
  bool get videoAutoScrape => prefOf<bool>('video_auto_scrape', true);

  Future<void> setVideoAutoScrape(bool value) async {
    await setPref('video_auto_scrape', value);
    notifyListeners();
  }

  /// 库内自动补刮总闸（默认开）。
  ///
  /// 与上面的 [videoAutoScrape] **不是**一件事，也不能复用它：那个键的契约明写
  /// 「不会发起元数据网络请求」，且早已从设置页撤下、用户无从更改。库内自动补刮
  /// 会下载 AniDB 每日标题包、并在配了客户端身份时打 AniDB/TMDB，是一项会联网的
  /// 后台行为，必须有自己的、用户可见可关的开关。
  bool get videoLibraryAutoBackfillScrape =>
      prefOf<bool>('video_library_auto_backfill_scrape', true);

  Future<void> setVideoLibraryAutoBackfillScrape(bool value) async {
    await setPref('video_library_auto_backfill_scrape', value);
    notifyListeners();
  }

  /// TODO-1119 / BUG-545：用户是否已在「Windows 黑屏闪烁」运行时提示里点了「不再提示」。
  /// 默认 false = 允许提示。置 true 后播放器不再弹该运行时提示条（静态「已知问题」说明行
  /// 仍在画质设置里）。getPref 仅在该 key 从未写过时返回默认 false。
  /// 远端原盘流式播放「反复缓冲 → 建议下载到本机」提示的「不再提示」。默认 false。
  bool get videoDiscRemoteBufferingNoticeSuppressed =>
      prefOf<bool>('video_disc_remote_buffering_notice_suppressed', false);

  Future<void> setVideoDiscRemoteBufferingNoticeSuppressed(bool value) async {
    await setPref('video_disc_remote_buffering_notice_suppressed', value);
    notifyListeners();
  }

  bool get videoBlackFlickerNoticeSuppressed =>
      prefOf<bool>('video_black_flicker_notice_suppressed', false);

  Future<void> setVideoBlackFlickerNoticeSuppressed(bool value) async {
    await setPref('video_black_flicker_notice_suppressed', value);
    notifyListeners();
  }

  /// 视频弹幕 overlay 开关：**默认关闭**，用户显式开启后才显示（且需有本地/在线弹幕源）。
  bool get videoDanmakuEnabled => prefOf<bool>('video_danmaku_enabled', false);

  Future<void> setVideoDanmakuEnabled(bool value) async {
    await setPref('video_danmaku_enabled', value);
    notifyListeners();
  }

  /// 是否在本地 sidecar 不可用时尝试在线 Dandanplay 精确匹配。
  bool get videoDanmakuOnlineEnabled =>
      prefOf<bool>('video_danmaku_online_enabled', true);

  Future<void> setVideoDanmakuOnlineEnabled(bool value) async {
    await setPref('video_danmaku_online_enabled', value);
    notifyListeners();
  }

  int get videoDanmakuMaxActive => normalizeVideoDanmakuMaxActive(
    prefOf<int>('video_danmaku_max_active', kDefaultVideoDanmakuMaxActive),
  );

  Future<void> setVideoDanmakuMaxActive(int value) async {
    await setPref(
      'video_danmaku_max_active',
      normalizeVideoDanmakuMaxActive(value),
    );
    notifyListeners();
  }

  /// Dandanplay 弹幕来源配置（自建服务器地址 + 可选 API 凭据，JSON；见
  /// [DandanplayConfig]）。进程级 [DandanplayConfig.current]（播放页里无参构造的
  /// [DandanplayClient] 读它）是这个键的登记镜像（[_ensureProcessMirrors]）：写入、切
  /// Profile、别的进程改过都自动跟上。
  DandanplayConfig get videoDanmakuConfig =>
      DandanplayConfig.decode(prefOf<String>('video_danmaku_config', ''));

  Future<void> setVideoDanmakuConfig(DandanplayConfig config) async {
    await setPref('video_danmaku_config', DandanplayConfig.encode(config));
    notifyListeners();
  }

  /// qBittorrent WebUI 连接配置（地址/账密/分类，JSON；见 [QbConnectionConfig]）。
  /// 番剧下载走外部 qb 实例，本配置为空视为功能未启用。
  QbConnectionConfig? get qbConnectionConfig =>
      decodeQbConnectionConfig(prefOf<String>(kQbConnectionConfigPrefKey, ''));

  Future<void> setQbConnectionConfig(QbConnectionConfig? config) async {
    await setPref(
      kQbConnectionConfigPrefKey,
      config == null ? '' : encodeQbConnectionConfig(config),
    );
    notifyListeners();
  }

  /// 多个 Torznab indexer 的设备本地配置。API key 与 endpoint 分栏保存，读取旧
  /// Jackett/Prowlarr `?apikey=` URL 时由 codec 拆开，避免含密钥 URL 流出本机。
  List<TorznabIndexerConfig> get videoResourceTorznabConfigs =>
      readTorznabIndexerConfigs(
        this,
        onDecodeError: (Object error, StackTrace stack) =>
            ErrorLogService.instance.log(
              'PreferencesRepository.videoResourceTorznabConfigs.decode',
              error,
              stack,
            ),
      );

  Future<void> setVideoResourceTorznabConfigs(
    Iterable<TorznabIndexerConfig> configs,
  ) async {
    await setPref(
      kVideoResourceTorznabConfigPref,
      jsonEncode(encodeTorznabIndexerConfigs(configs)),
    );
    notifyListeners();
  }

  /// 用户自配的 OPDS 书目服务器清单（设备本地；含 base64 密码）。
  ///
  /// 逐条容错在 [decodeOpdsServerConfigs] 里：一条记录坏掉只丢那一条，不让
  /// 整份服务器列表消失（否则用户会看到「我的书库全没了」）。
  List<OpdsServerConfig> get discoveryOpdsServers {
    final String raw = prefOf<String>('discovery_opds_servers', '');
    if (raw.trim().isEmpty) return const <OpdsServerConfig>[];
    try {
      return decodeOpdsServerConfigs(raw);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.discoveryOpdsServers.decode',
        error,
        stack,
      );
      return const <OpdsServerConfig>[];
    }
  }

  /// 互联「来源共享」把 host 的服务器来源合并进本机清单（OPDS / AList / Kavita /
  /// OpenSubsonic 各一个键）后整份写回：缓存与库同一步更新并通知监听者。只写库的话，
  /// 整轮同步结束前设置页 setter 会拿旧缓存把刚收下的条目抹掉。
  Future<void> replaceSharedSourceListPref(String key, String json) async {
    await setPref(key, json);
    notifyListeners();
  }

  Future<void> setDiscoveryOpdsServers(
    Iterable<OpdsServerConfig> servers,
  ) async {
    await setPref('discovery_opds_servers', encodeOpdsServerConfigs(servers));
    notifyListeners();
  }

  /// 用户自配的 Kavita 服务器清单（设备本地；含 base64 API key）。
  /// 逐条容错同 [discoveryOpdsServers]。
  List<KavitaServerConfig> get kavitaServers {
    final String raw = prefOf<String>(kKavitaServersPref, '');
    if (raw.trim().isEmpty) return const <KavitaServerConfig>[];
    try {
      return decodeKavitaServerConfigs(raw);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.kavitaServers.decode',
        error,
        stack,
      );
      return const <KavitaServerConfig>[];
    }
  }

  Future<void> setKavitaServers(Iterable<KavitaServerConfig> servers) async {
    await setPref(kKavitaServersPref, encodeKavitaServerConfigs(servers));
    notifyListeners();
  }

  /// 用户自配的 AList / OpenList 站点清单（设备本地；含 base64 密码）。
  /// 逐条容错同 [discoveryOpdsServers]。
  List<AListSiteConfig> get discoveryAListSites {
    final String raw = prefOf<String>('discovery_alist_sites', '');
    if (raw.trim().isEmpty) return const <AListSiteConfig>[];
    try {
      return decodeAListSiteConfigs(raw);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.discoveryAListSites.decode',
        error,
        stack,
      );
      return const <AListSiteConfig>[];
    }
  }

  Future<void> setDiscoveryAListSites(Iterable<AListSiteConfig> sites) async {
    await setPref('discovery_alist_sites', encodeAListSiteConfigs(sites));
    notifyListeners();
  }

  /// 用户自配的 Audiobookshelf 服务器清单（设备本地；含 base64 令牌）。
  /// 逐条容错同 [discoveryOpdsServers]。
  /// 协议层刷新令牌后的持久化：refresh token 每次刷新都轮换，不写回的话下次冷
  /// 启动拿的是已作废的旧值，宽限期一过就只能重新登录。
  ///
  /// 只落偏好、**不**重建注册表：调用方就是注册表里正在跑请求的那个源实例，
  /// 重建会把它 close 掉。它手上已经是新令牌，不需要重建来「生效」。
  Future<void> setDiscoveryAudiobookshelfTokens(
    String configId,
    AudiobookshelfTokens tokens,
  ) => setDiscoveryAudiobookshelfServers(
    replaceAudiobookshelfTokens(
      discoveryAudiobookshelfServers,
      configId,
      tokens,
    ),
  );

  /// OPDS 地址探测（BUG-3525）打通了另一条目录地址时的写回：只改那一台服务器
  /// 的 `catalogUrl` 并落偏好；不重建注册表（同 [setDiscoveryAudiobookshelfTokens]
  /// 的取舍——调用方就是正在跑请求的源实例，它已在内存里记住了打通的地址）。
  Future<void> setDiscoveryOpdsCatalogUrl(String configId, Uri catalogUrl) =>
      setDiscoveryOpdsServers(<OpdsServerConfig>[
        for (final OpdsServerConfig server in discoveryOpdsServers)
          server.id == configId
              ? server.copyWith(catalogUrl: catalogUrl)
              : server,
      ]);

  List<AudiobookshelfServerConfig> get discoveryAudiobookshelfServers {
    final String raw = prefOf<String>('discovery_audiobookshelf_servers', '');
    if (raw.trim().isEmpty) return const <AudiobookshelfServerConfig>[];
    try {
      return decodeAudiobookshelfServerConfigs(raw);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.discoveryAudiobookshelfServers.decode',
        error,
        stack,
      );
      return const <AudiobookshelfServerConfig>[];
    }
  }

  /// 是否把 Audiobookshelf 上收听中的条目混排进首页「继续」。默认 false：与媒体
  /// 服务器的 `jellyfin_show_in_library` 同一原则——用户自配服务器的条目混进本地
  /// 视图是显式 opt-in，关着时首页根本不去问服务器。
  bool get audiobookshelfShowInHome =>
      prefOf<bool>('audiobookshelf_show_in_home', false);

  Future<void> setAudiobookshelfShowInHome(bool value) async {
    await setPref('audiobookshelf_show_in_home', value);
    notifyListeners();
  }

  /// 「模糊 NSFW 封面」：标成 NSFW 的作品（`media_nsfw_flags`、NSFW 合集成员、
  /// 成人向游戏）封面在库页 / 继续卡等处打模糊。默认开——用户标 NSFW 就是为了
  /// 不露封面；想临时看清再到设置里关。
  bool get blurNsfwCovers => prefOf<bool>('blur_nsfw_covers', true);

  Future<void> setBlurNsfwCovers(bool value) async {
    await setPref('blur_nsfw_covers', value);
    notifyListeners();
  }

  /// 「制卡图片也模糊」：从 NSFW 作品制卡时，卡上的封面 / 页图用模糊后的副本。
  /// 默认关：卡里存的是模糊图，以后取消也恢复不了已制的卡（拍板台 w04vrhUAaX 建议）。
  bool get blurNsfwCardImages => prefOf<bool>('blur_nsfw_card_images', false);

  Future<void> setBlurNsfwCardImages(bool value) async {
    await setPref('blur_nsfw_card_images', value);
    notifyListeners();
  }

  // ---- Discord 动态（docs/specs/2026-11-28-discord-presence.md）----------------
  // 私密 / 上锁 / NSFW 作品一律不发是硬规则，不在这些偏好里。

  /// 「在 Discord 上显示我的动态」：默认关（拍板 pr4659：要用户自己开；检测到本机
  /// Discord 在运行时只提示一次可以开，见 `discord_presence_wiring.dart`）。
  bool get discordPresenceEnabled =>
      getPref('discord_presence_enabled', defaultValue: false) as bool;

  Future<void> setDiscordPresenceEnabled(bool value) async {
    await setPref('discord_presence_enabled', value);
    notifyListeners();
  }

  /// 显示多少：`full`（标题和进度，默认）/ `title` / `kind`。
  String get discordPresenceDetail =>
      getPref('discord_presence_detail', defaultValue: 'full') as String;

  Future<void> setDiscordPresenceDetail(String value) async {
    await setPref('discord_presence_detail', value);
    notifyListeners();
  }

  /// 状态里的名字：`fushi`（默认）/ `title` / `none`（D8）。
  String get discordPresenceName =>
      getPref('discord_presence_name', defaultValue: 'fushi') as String;

  Future<void> setDiscordPresenceName(String value) async {
    await setPref('discord_presence_name', value);
    notifyListeners();
  }

  /// 用户关掉的动态种类（`PresenceKind.name` 列表）；默认全开。
  List<String> get discordPresenceKindsOff =>
      (getPref('discord_presence_kinds_off', defaultValue: '') as String)
          .split(',')
          .map((String s) => s.trim())
          .where((String s) => s.isNotEmpty)
          .toList();

  Future<void> setDiscordPresenceKindsOff(List<String> value) async {
    await setPref('discord_presence_kinds_off', value.join(','));
    notifyListeners();
  }

  /// 显示封面（只用刮削来的远程封面，默认开）。
  bool get discordPresenceCover =>
      getPref('discord_presence_cover', defaultValue: true) as bool;

  Future<void> setDiscordPresenceCover(bool value) async {
    await setPref('discord_presence_cover', value);
    notifyListeners();
  }

  /// 显示已用时（阅读类；播放类总是带自己的进度条），默认开。
  bool get discordPresenceElapsed =>
      getPref('discord_presence_elapsed', defaultValue: true) as bool;

  Future<void> setDiscordPresenceElapsed(bool value) async {
    await setPref('discord_presence_elapsed', value);
    notifyListeners();
  }

  /// Discord 动态下面放「我的主页 / 获取 Fushi」「查看作品」按钮（默认开）。
  bool get discordPresenceButtons =>
      getPref('discord_presence_buttons', defaultValue: true) as bool;

  Future<void> setDiscordPresenceButtons(bool value) async {
    await setPref('discord_presence_buttons', value);
    notifyListeners();
  }

  /// 「检测到 Discord 在运行，可以开启动态」的提示是否已经弹过（只弹一次，不论用户
  /// 点没点开启）。
  bool get discordPresenceOfferShown =>
      getPref('discord_presence_offer_shown', defaultValue: false) as bool;

  Future<void> setDiscordPresenceOfferShown(bool value) async {
    await setPref('discord_presence_offer_shown', value);
    notifyListeners();
  }

  Future<void> setDiscoveryAudiobookshelfServers(
    Iterable<AudiobookshelfServerConfig> servers,
  ) async {
    await setPref(
      'discovery_audiobookshelf_servers',
      encodeAudiobookshelfServerConfigs(servers),
    );
    notifyListeners();
  }

  /// 用户自配的 AI 提供商清单（设备本地；含 base64 API key）。
  ///
  /// 与 [discoveryOpdsServers] 同范式：逐条容错在 [decodeAiProviderConfigs] 里，
  /// 一条记录坏掉只丢那一条，不让整份清单消失。
  @override
  List<AiProviderConfig> get aiProviders {
    final String raw = prefOf<String>('ai_providers', '');
    if (raw.trim().isEmpty) return const <AiProviderConfig>[];
    try {
      return decodeAiProviderConfigs(raw);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.aiProviders.decode',
        error,
        stack,
      );
      return const <AiProviderConfig>[];
    }
  }

  Future<void> setAiProviders(Iterable<AiProviderConfig> providers) async {
    await setPref('ai_providers', encodeAiProviderConfigs(providers));
    notifyListeners();
  }

  /// 用户保存的 AI 提示词（反馈 _LLhOKwmI3；全部场景，按保存顺序）。
  ///
  /// 逐条容错在 [decodeAiSavedPrompts] 里；整串坏掉记日志并当空列表，不让输入框
  /// 旁的按钮打不开。
  @override
  List<AiSavedPrompt> get aiSavedPrompts {
    final String raw = prefOf<String>('ai_saved_prompts', '');
    try {
      return decodeAiSavedPrompts(raw);
    } on FormatException catch (error, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.aiSavedPrompts.decode',
        error,
        stack,
      );
      return const <AiSavedPrompt>[];
    }
  }

  @override
  Future<void> setAiSavedPrompts(Iterable<AiSavedPrompt> prompts) async {
    await setPref('ai_saved_prompts', encodeAiSavedPrompts(prompts));
    notifyListeners();
  }

  /// 卡片字段 AI 的提示词覆盖与变体（`ai/ai_srs_field_actions.dart`）。逐条容错在
  /// [decodeAiSrsFieldActions] 里；整串坏掉记日志并当没有改动（用内置）。
  @override
  AiSrsFieldActions get aiFieldActions {
    final String raw = prefOf<String>('ai_field_actions', '');
    try {
      return decodeAiSrsFieldActions(raw);
    } on FormatException catch (error, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.aiFieldActions.decode',
        error,
        stack,
      );
      return AiSrsFieldActions.empty;
    }
  }

  @override
  Future<void> setAiFieldActions(AiSrsFieldActions actions) async {
    await setPref('ai_field_actions', encodeAiSrsFieldActions(actions));
    notifyListeners();
  }

  /// 「AI 输出语言」的语言标签；`''` = 跟随界面语言。
  String get aiOutputLanguage => prefOf<String>('ai_output_language', '');

  Future<void> setAiOutputLanguage(String tag) async {
    await setPref('ai_output_language', tag);
    notifyListeners();
  }

  /// 运行时**生效**的「哪个功能用哪家 AI」：AI 模块（[ModuleId.ai]）关掉时投影成
  /// 空指派，于是每个 `AiFeature` 都解析不到提供商——行为与「从没配过 AI」完全
  /// 一致，后台刮削 / 补字幕 / AI 下载 / 漫画 OCR 重读一个请求都不发。
  ///
  /// 这是 AI 调用层（[AiSettingsSource] 的全部消费方）的唯一门：入口 UI 另由
  /// `isAiModuleEnabled` 藏，但即使某个入口漏藏，这里也兜住不发请求。设置页编辑
  /// 用户真实存的指派一律读 [storedAiFeatureAssignments]，不读本 getter——否则模块
  /// 关着时编辑再保存会把真实指派清空。
  @override
  AiFeatureAssignments get aiFeatureAssignments => moduleEnabled(ModuleId.ai)
      ? storedAiFeatureAssignments
      : const AiFeatureAssignments();

  /// 用户真实存的「哪个功能用哪家 AI」映射（设备本地），不看 AI 模块开关。
  /// 只给设置 › AI 编辑用；运行时解析走 [aiFeatureAssignments]。
  AiFeatureAssignments get storedAiFeatureAssignments {
    final String raw = prefOf<String>('ai_feature_providers', '');
    return AiFeatureAssignments.fromJson(raw);
  }

  Future<void> setAiFeatureAssignments(AiFeatureAssignments value) async {
    await setPref('ai_feature_providers', value.toJson());
    notifyListeners();
  }

  /// [resolveAiFeatureProvider] 的解码缓存，键是两份**原始**偏好串。
  ({
    String? providersRaw,
    String? assignmentsRaw,
    List<AiProviderConfig> providers,
    AiFeatureAssignments assignments,
  })?
  _aiResolveCache;

  /// 「[feature] 当前该用哪家 AI」，与
  /// `aiFeatureAssignments.resolve(feature, aiProviders)` 同义。
  ///
  /// 调用方可能在热路径上反复问，而 [aiProviders] 每读一次都要
  /// 解 JSON + base64。这里以 `ai_providers` / `ai_feature_providers` 的原始串为
  /// 缓存键：任何写入（[setPref]、[loadFromDb] 换整份缓存、跨进程刷新）都会换串，
  /// 串一变就重新解码——判据就是数据本身，不存在漏掉失效通知而读到陈旧值的路径。
  AiProviderConfig? resolveAiFeatureProvider(AiFeature feature) {
    // 模块门在缓存之外判：缓存键只有两份原始串，翻模块开关不会换串。
    if (!moduleEnabled(ModuleId.ai)) return null;
    final String? providersRaw = _core.baseRawOf('ai_providers');
    final String? assignmentsRaw = _core.baseRawOf('ai_feature_providers');
    var cache = _aiResolveCache;
    if (cache == null ||
        cache.providersRaw != providersRaw ||
        cache.assignmentsRaw != assignmentsRaw) {
      cache = _aiResolveCache = (
        providersRaw: providersRaw,
        assignmentsRaw: assignmentsRaw,
        providers: aiProviders,
        assignments: storedAiFeatureAssignments,
      );
    }
    return cache.assignments.resolve(feature, cache.providers);
  }

  /// OpenSubtitles 的设备本地配置。登录 token 只存在 client 内存中，绝不写入本键。
  ///
  /// **永不返回 null**：没配置过 = [OpenSubtitlesConfig.unconfigured]（启用 + 内置
  /// 应用密钥）。BUG-2429：此前返回 null，于是「没配置过」这个特殊情况要由每个消费方
  /// 各自解释一遍，而三处解释互相矛盾——运行时装配当它「不装配」（内置密钥形同虚设），
  /// 设置页列表当它「已内置」（谎报可用），详情页草稿当它「开关关闭」（用户一碰字段
  /// 就把 enabled=false 落盘）。默认值收敛到一处，特殊情况随之消失。
  OpenSubtitlesConfig get videoSubtitleOpenSubtitlesConfig {
    final String raw = prefOf<String>(
      'video_subtitle_opensubtitles_config',
      '',
    );
    if (raw.trim().isEmpty) return OpenSubtitlesConfig.unconfigured();
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) {
        return OpenSubtitlesConfig.unconfigured();
      }
      return OpenSubtitlesConfig.fromJson(<String, Object?>{
        for (final MapEntry<Object?, Object?> entry in decoded.entries)
          entry.key.toString(): entry.value,
      });
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.videoSubtitleOpenSubtitlesConfig.decode',
        error,
        stack,
      );
      return OpenSubtitlesConfig.unconfigured();
    }
  }

  Future<void> setVideoSubtitleOpenSubtitlesConfig(
    OpenSubtitlesConfig? config,
  ) async {
    await setPref(
      'video_subtitle_opensubtitles_config',
      config == null ? '' : jsonEncode(config.toJson()),
    );
    notifyListeners();
  }

  /// qB remote path -> 本机可访问路径映射，按 backend profile id 隔离。
  List<VideoDownloadBackendPathMappingConfig>
  get videoDownloadBackendPathMappings =>
      decodeVideoDownloadBackendPathMappings(
        prefOf<String>('video_download_backend_path_mappings', ''),
      );

  Future<void> setVideoDownloadBackendPathMappings(
    Iterable<VideoDownloadBackendPathMappingConfig> mappings,
  ) async {
    await setPref(
      'video_download_backend_path_mappings',
      encodeVideoDownloadBackendPathMappings(mappings),
    );
    notifyListeners();
  }

  /// 新任务默认使用的本机受管视频来源；0 表示尚未选择。
  int? get videoDownloadTargetSourceId {
    final int value = prefOf<int>(kVideoDownloadTargetSourceIdPrefKey, 0);
    return value > 0 ? value : null;
  }

  Future<void> setVideoDownloadTargetSourceId(int? sourceId) async {
    await setPref(kVideoDownloadTargetSourceIdPrefKey, sourceId ?? 0);
    notifyListeners();
  }

  /// 内置下载器的本机安装身份。第一次读取时生成并持久化，之后只读复用；旧任务据此
  /// 判断是否仍由同一个内置实例管理，不能被另一台机器的引擎隐式接管。
  Future<String> ensureVideoDownloadEmbeddedInstallationId() async {
    final String existing = prefOf<String>(
      kVideoDownloadEmbeddedInstallationIdPrefKey,
      '',
    );
    if (existing.trim().isNotEmpty) return existing.trim();
    final String created = generateVideoDownloadInstallationId();
    await setPref(kVideoDownloadEmbeddedInstallationIdPrefKey, created);
    return created;
  }

  /// 安装统计（`updates/usage_heartbeat.dart`）：是否每天发一次心跳。关掉后反馈也不再
  /// 附带安装 id。设备本地（[SyncRepository.deviceLocalPrefKeys]）：同意只对这台设备成立。
  bool get usageStatsEnabled => prefOf<bool>('usage_stats_enabled', true);

  Future<void> setUsageStatsEnabled(bool value) async {
    await setPref('usage_stats_enabled', value);
    notifyListeners();
  }

  /// 安装统计的**回退随机种子**（随机 UUID v4，与下载器安装身份同一个生成器，但各自独立）。
  /// 2026-10-17 起上报的 installId 由系统机器标识派生（updates/install_attestation.dart），
  /// 只有取不到机器标识时才用它做种子（重装即变，等同旧行为）；它本身不再直接上报。
  /// 第一次读取时生成并持久化。设备本地：不进备份 / 同步 / Profile 快照，恢复备份到另一台
  /// 设备不会克隆它（两台设备被算成一个安装）。持久化键名沿用 `usage_stats_install_id`（冻结）。
  Future<String> ensureUsageStatsInstallId() async {
    final String existing = prefOf<String>('usage_stats_install_id', '');
    if (existing.trim().isNotEmpty) return existing.trim();
    final String created = generateVideoDownloadInstallationId();
    await setPref('usage_stats_install_id', created);
    return created;
  }

  /// 安装证明的工作量证明 nonce 缓存（`<installId>:<nonce>`）。只在属于 [installId] 时返回，
  /// 否则 null（installId 变了就该重算）。设备本地。
  String? usageStatsInstallPowFor(String installId) {
    final String raw = prefOf<String>('usage_stats_install_pow', '');
    final String prefix = '$installId:';
    if (!raw.startsWith(prefix)) return null;
    final String nonce = raw.substring(prefix.length);
    return nonce.isEmpty ? null : nonce;
  }

  Future<void> setUsageStatsInstallPow(String installId, String nonce) async {
    await setPref('usage_stats_install_pow', '$installId:$nonce');
  }

  /// 上次心跳成功的时刻（毫秒；0 = 从没成功过）。设备本地。
  int get usageStatsLastPingAt => prefOf<int>('usage_stats_last_ping_at', 0);

  Future<void> setUsageStatsLastPingAt(int at) async {
    await setPref('usage_stats_last_ping_at', at);
  }

  /// 是否已展示过「上传/做种」首用提示（默认 false = 未展示）。首次下载时弹
  /// 一次性对话框提醒上传默认关并询问是否开启（见下载对话框），之后置真不再弹。
  bool get torrentUploadIntroShown =>
      prefOf<bool>('torrent_upload_intro_shown', false);

  Future<void> setTorrentUploadIntroShown() async {
    await setPref('torrent_upload_intro_shown', true);
  }

  /// BT / 磁力下载前的 P2P 说明是否已被勾选「不再提示」（默认 false = 每次
  /// 发起 BT 下载前都说明一次，见 `p2p_download_notice.dart`）。
  bool get p2pDownloadNoticeDismissed =>
      prefOf<bool>('p2p_download_notice_dismissed', false);

  Future<void> setP2pDownloadNoticeDismissed() async {
    await setPref('p2p_download_notice_dismissed', true);
  }

  /// 启动期「词典格式可以升级」提示是否点过「以后再说」（默认 false = 有待升级的
  /// 词典就在启动时问一次；点过之后只在词典页留升级入口，拍板台 pr3554）。
  bool get dictFormatUpgradePromptDismissed =>
      prefOf<bool>('dict_format_upgrade_prompt_dismissed', false);

  Future<void> setDictFormatUpgradePromptDismissed() async {
    await setPref('dict_format_upgrade_prompt_dismissed', true);
  }

  /// 从第三方游戏资源站下载前的风险说明是否已勾「不再提示」（默认 false）。
  bool get gameResourceNoticeDismissed =>
      prefOf<bool>('game_resource_notice_dismissed', false);

  Future<void> setGameResourceNoticeDismissed() async {
    await setPref('game_resource_notice_dismissed', true);
  }

  /// 「下载」改名「浏览」（2026-09-27）的一次性搬迁提示是否已处理：弹过，或首次
  /// 启动新版时判定本安装不需要弹（全新安装 / 升级前开着下载）。默认 false。
  bool get browseMovedNoticeHandled =>
      prefOf<bool>('browse_moved_notice_handled', false);

  Future<void> setBrowseMovedNoticeHandled() async {
    await setPref('browse_moved_notice_handled', true);
  }

  /// 弹幕样式（字号/不透明度/速度/显示区域，JSON；见 [VideoDanmakuStyle]，TODO-1376）。
  /// 读盘经 [VideoDanmakuStyle.decode] 已 clamp 到合法区间。
  VideoDanmakuStyle get videoDanmakuStyle =>
      VideoDanmakuStyle.decode(prefOf<String>('video_danmaku_style', ''));

  Future<void> setVideoDanmakuStyle(VideoDanmakuStyle style) async {
    await setPref(
      'video_danmaku_style',
      VideoDanmakuStyle.encode(style.normalized()),
    );
    notifyListeners();
  }

  /// 弹幕屏蔽规则原始多行文本（每行一条，`/pattern/` 为正则，其余纯文本子串；
  /// 解析见 [parseVideoDanmakuBlockRules]，TODO-1376）。原样存文本，编译在消费端做。
  String get videoDanmakuBlockRulesText =>
      prefOf<String>('video_danmaku_block_rules', '');

  Future<void> setVideoDanmakuBlockRulesText(String value) async {
    await setPref('video_danmaku_block_rules', value);
    notifyListeners();
  }

  /// 桌面视频页按视频原始比例锁定原生窗口；移动端窗口不可改尺寸，不使用此项。
  ///
  /// 默认 false（回归修复）：用户没要求时不主动把 app 窗口尺寸贴成视频宽高比，
  /// 视频区适配走 [videoFitMode] 的 BoxFit；想锁窗口比例的用户可在设置里手动开启。
  bool get videoLockWindowAspectRatio =>
      prefOf<bool>('video_lock_window_aspect_ratio', false);

  Future<void> setVideoLockWindowAspectRatio(bool value) async {
    await setPref('video_lock_window_aspect_ratio', value);
    notifyListeners();
  }

  /// 手机 / 平板进入视频时的方向（拍板台 P9AS-fvjJh）：`VideoEntryOrientation`
  /// 的落库值，默认 [VideoEntryOrientation.defaultOrientation]（按视频比例：横屏视频横放、
  /// 竖屏视频竖放）。
  String get videoEntryOrientation => prefOf<String>(
    'video_entry_orientation',
    VideoEntryOrientation.defaultOrientation.storageValue,
  );

  Future<void> setVideoEntryOrientation(String value) async {
    await setPref('video_entry_orientation', value);
    notifyListeners();
  }

  /// 手机竖屏看横版视频时用「视频在上、当前句 + 字幕列表在下」的学习版式（默认开）。
  bool get videoPortraitSubtitleList =>
      prefOf<bool>('video_portrait_subtitle_list', true);

  Future<void> setVideoPortraitSubtitleList(bool value) async {
    await setPref('video_portrait_subtitle_list', value);
    notifyListeners();
  }

  /// 拍板台 zTedU_pOQF：YouTube 直播回放带聊天回放时，开始播放就打开聊天栏（默认关）。
  bool get videoLiveChatAutoOpen =>
      prefOf<bool>('video_live_chat_auto_open', false);

  Future<void> setVideoLiveChatAutoOpen(bool value) async {
    await setPref('video_live_chat_auto_open', value);
    notifyListeners();
  }

  /// 拍板台 zTedU_pOQF：聊天栏每条消息上方显示发送者（默认开）。
  bool get videoLiveChatShowAuthor =>
      prefOf<bool>('video_live_chat_show_author', true);

  Future<void> setVideoLiveChatShowAuthor(bool value) async {
    await setPref('video_live_chat_show_author', value);
    notifyListeners();
  }

  /// 拍板台 42UUu_kcwD：手机 / 平板切出 app 或锁屏后视频声音继续播（默认关）。
  /// 关着时进后台暂停、回前台续播（BUG-2544）。
  bool get videoBackgroundPlay => prefOf<bool>('video_background_play', false);

  Future<void> setVideoBackgroundPlay(bool value) async {
    await setPref('video_background_play', value);
    notifyListeners();
  }

  /// 记住每部作品上次手动转到的方向（默认开）。
  static const bool videoRememberOrientationDefault = true;

  bool get videoRememberOrientation => prefOf<bool>(
    'video_remember_orientation',
    videoRememberOrientationDefault,
  );

  Future<void> setVideoRememberOrientation(bool value) async {
    await setPref('video_remember_orientation', value);
    notifyListeners();
  }

  /// YouTube 显式画质目标高度（如 720/1080/2160）；0 = 自动（默认策略：编码优先、
  /// ≤1080p，见 pickPlaybackVideoStream）。消费方把 0 换算成 null 传解析器。
  int get youtubeQualityTargetHeight =>
      prefOf<int>('video_youtube_quality_height', 0);

  Future<void> setYoutubeQualityTargetHeight(int height) async {
    await setPref('video_youtube_quality_height', height < 0 ? 0 : height);
    notifyListeners();
  }

  /// 视频画面缩放/比例模式（窗口模式 + 全屏的 [Video] fit；默认 [VideoFitMode.contain]
  /// = 保持比例完整适应媒体框；已有 cover/fill 持久化值仍按原值恢复）。
  VideoFitMode get videoFitMode => VideoFitMode.fromStorage(
    prefOf<String>('video_fit_mode', VideoFitMode.contain.storageValue),
  );

  Future<void> setVideoFitMode(VideoFitMode mode) async {
    await setPref('video_fit_mode', mode.storageValue);
    notifyListeners();
  }

  /// Windows HDR 直通 / 10-bit 输出模式（默认 auto：显示器 HDR 开着且片源 HDR 时直通）。
  VideoHdrOutputMode get videoHdrOutputMode => VideoHdrOutputMode.fromStorage(
    prefOf<String>(kVideoHdrOutputPref, VideoHdrOutputMode.auto.storageValue),
  );

  Future<void> setVideoHdrOutputMode(VideoHdrOutputMode mode) async {
    await setPref(kVideoHdrOutputPref, mode.storageValue);
    notifyListeners();
  }

  String get videoAsbplayerConfig =>
      prefOf<String>('video_asbplayer_config', '');

  Future<void> setVideoAsbplayerConfig(String json) async {
    await setPref('video_asbplayer_config', json);
    notifyListeners();
  }

  /// 视频控制按钮 9-槽位布局（TODO-274/312 phase 2）。持久化键
  /// `video_control_customization` 沿用旧三档模型时期的键名：
  /// [VideoControlLayout.decode] 自动识别 v1（旧三档 placements）并迁移成 v2 槽位，
  /// 故老用户配置无损升级、不需要新 schema。新写入一律是 v2/v3 JSON。
  VideoControlLayout get videoControlLayout => VideoControlLayout.decode(
    prefOf<String>('video_control_customization', ''),
  );

  Future<void> setVideoControlLayout(VideoControlLayout layout) async {
    await setPref('video_control_customization', layout.encode());
    notifyListeners();
  }

  /// 手机字幕遥控器控制卡的按钮布局（主组 / 次组 / 移出）。持久化键
  /// `video_remote_control_layout`，空 / 坏值回出厂布局。
  VideoRemoteControlLayout get videoRemoteControlLayout =>
      VideoRemoteControlLayout.decode(
        prefOf<String>('video_remote_control_layout', ''),
      );

  Future<void> setVideoRemoteControlLayout(
    VideoRemoteControlLayout layout,
  ) async {
    await setPref('video_remote_control_layout', layout.encode());
    notifyListeners();
  }

  /// 阅读器顶栏 / 底栏按钮布局（与视频页同一套泛型模型，2026-09-13）。持久化键
  /// `reader_control_layout`，空 / 坏值回出厂布局。
  ReaderControlLayout get readerControlLayout =>
      ReaderControlLayout.decode(prefOf<String>('reader_control_layout', ''));

  Future<void> setReaderControlLayout(ReaderControlLayout layout) async {
    await setPref('reader_control_layout', layout.encode());
    notifyListeners();
  }

  /// 窄窗（手机竖屏）的按钮布局（2026-10：手机与桌面分别可配）。持久化键
  /// `reader_control_layout_compact`。兼容存量：没存过窄窗布局、但存过（宽窗）
  /// 布局的用户——此前一份布局两端共用——继续沿用那份自定义，不丢；两份都没有
  /// 才落窄窗出厂布局 [ReaderControlLayout.compactDefaults]。
  ReaderControlLayout get readerCompactControlLayout {
    final String compact = prefOf<String>('reader_control_layout_compact', '');
    if (compact.trim().isNotEmpty) {
      return ReaderControlLayout.decode(
        compact,
        fallback: ReaderControlLayout.compactDefaults,
      );
    }
    final String wide = prefOf<String>('reader_control_layout', '');
    if (wide.trim().isNotEmpty) return ReaderControlLayout.decode(wide);
    return ReaderControlLayout.compactDefaults;
  }

  Future<void> setReaderCompactControlLayout(ReaderControlLayout layout) async {
    await setPref('reader_control_layout_compact', layout.encode());
    notifyListeners();
  }

  /// 阅读器工具栏样式（2026-10，M3 Expressive toolbars）：`floating`（默认：
  /// 悬浮胶囊 + 底部悬浮工具栏，正文满屏）/ `docked`（贴边整宽实体条，旧形态）。
  /// 未知值按默认。
  String get readerToolbarStyle {
    final String v = prefOf<String>('reader_toolbar_style', 'floating');
    return v == 'docked' ? 'docked' : 'floating';
  }

  Future<void> setReaderToolbarStyle(String style) async {
    await setPref(
      'reader_toolbar_style',
      style == 'docked' ? 'docked' : 'floating',
    );
    notifyListeners();
  }

  /// 「工具栏样式强制悬浮」一次性迁移的已跑标记（bool）。本键不随 Profile 走
  /// （`ProfileKeys` 排除）：描述的是本安装是否迁过，进快照的话切到老 Profile
  /// 会把它删掉、迁移重跑，用户事后手动选的贴边又被改回悬浮。
  static const String readerToolbarStyleFloatingMigratedKey =
      'reader_toolbar_style_floating_migrated';

  /// 启动时（`AppModel.initialise()`）跑一次：所有者 2026-10-06「工具栏样式默认
  /// 悬浮，老用户更新也强制先悬浮」。把 live 偏好**和每个 Profile 快照里**的
  /// `reader_toolbar_style` 一起改成 `floating`——只改 live 的话，切一次 Profile
  /// 快照就把旧的 `docked` 带回来。标记与新值同一次 [setPrefs] 落盘；此后用户
  /// 再手动选贴边，标记已在，不会被改回。快照先改、标记后写：中途中断下次重跑
  /// 也只是把同一个值再写一遍。
  Future<void> settleReaderToolbarStyleFloating() async {
    _ensureWritable('settleReaderToolbarStyleFloating');
    if (getPref(readerToolbarStyleFloatingMigratedKey, defaultValue: false) ==
        true) {
      return;
    }
    await _db.customStatement(
      'UPDATE profile_settings SET value = ? WHERE category = ? AND key = ?',
      <Object>[
        PrefCodec.encode('floating'),
        kProfileSettingCategoryPref,
        'reader_toolbar_style',
      ],
    );
    await setPrefs(<String, dynamic>{
      'reader_toolbar_style': 'floating',
      readerToolbarStyleFloatingMigratedKey: true,
    });
  }

  /// 视频「快捷键 1..4」自定义动作按钮的绑定（用户请求）：槽位序号 → 视频动作。
  ///
  /// 与 [videoControlLayout] **分开存**：布局管「按钮在哪个槽位、显不显示」，本表管
  /// 「按钮按下去干什么」。两者正交——用户可以只改位置不改动作，反之亦然；混进同一个
  /// JSON 只会让那个已经在扛 v1→v2→v3 迁移的 payload 再多一层版本。
  /// 空串 = 一个都没绑（[VideoCustomActionBindings.empty]）。此时按钮仍显示在控制条上，
  /// 点它就地弹动作选择器——空槽位是配置入口，不是死按钮。
  VideoCustomActionBindings get videoCustomActionBindings =>
      VideoCustomActionBindings.decode(
        prefOf<String>('video_custom_action_bindings', ''),
      );

  Future<void> setVideoCustomActionBindings(
    VideoCustomActionBindings bindings,
  ) async {
    await setPref('video_custom_action_bindings', bindings.encode());
    notifyListeners();
  }

  /// 视频字幕外观（JSON；解析见 VideoSubtitleStyle.encode/decode）。空串=默认外观。
  String get videoSubtitleStyle => prefOf<String>('video_subtitle_style', '');

  Future<void> setVideoSubtitleStyle(String json) async {
    await setPref('video_subtitle_style', json);
    notifyListeners();
  }

  /// 是否尊重 .ass 字幕自带样式（字体 / 主色 / 描边 / 阴影，TODO-1105）。**默认 true**——
  /// 用户期望「默认尊重字幕自带样式」；关闭时字幕全走用户统一外观设置。
  bool get videoRespectAssStyle =>
      prefOf<bool>('video_respect_ass_style', true);

  Future<void> setVideoRespectAssStyle(bool value) async {
    await setPref('video_respect_ass_style', value);
    notifyListeners();
  }

  /// 主 / 副字幕轨默认语言偏好原文（反馈 Fz9HXThdSW）。空串 = 不表态（旧行为）。
  String get videoSubtitlePreferredLanguages =>
      prefOf<String>('video_subtitle_preferred_languages', '');

  Future<void> setVideoSubtitlePreferredLanguages(String value) async {
    await setPref('video_subtitle_preferred_languages', value.trim());
    notifyListeners();
  }

  String get videoSecondarySubtitlePreferredLanguages =>
      prefOf<String>('video_secondary_subtitle_preferred_languages', '');

  Future<void> setVideoSecondarySubtitlePreferredLanguages(String value) async {
    await setPref('video_secondary_subtitle_preferred_languages', value.trim());
    notifyListeners();
  }

  /// 视频 mpv 配置（JSON；解析见 VideoMpvConfig.encode/decode）。空串=默认全 mpv 默认值。
  String get videoMpvConfig => prefOf<String>('video_mpv_config', '');

  Future<void> setVideoMpvConfig(String json) async {
    await setPref('video_mpv_config', json);
    notifyListeners();
  }

  /// 侧边锁进入后的沉浸交互级别。旧库没有该 key 时默认仅查词，不需要迁移。
  VideoImmersiveMode get videoImmersiveMode => VideoImmersiveMode.fromStorage(
    prefOf<String>(
      'video_immersive_mode',
      VideoImmersiveMode.fallback.storageValue,
    ),
  );

  Future<void> setVideoImmersiveMode(VideoImmersiveMode mode) async {
    await setPref('video_immersive_mode', mode.storageValue);
    notifyListeners();
  }

  /// 沉浸锁定 + 字幕遮蔽中「点画面任意处显示当前句」（默认开，见
  /// `videoImmersiveTapRevealsSubtitle`）。
  bool get videoImmersiveTapReveal =>
      prefOf<bool>('video_immersive_tap_reveal', true);

  Future<void> setVideoImmersiveTapReveal(bool value) async {
    await setPref('video_immersive_tap_reveal', value);
    notifyListeners();
  }

  /// 沉浸布局的存值（JSON）；空串 = 没改过。播放页存这份原值而不是解码结果：「没改过」
  /// 要跟着页面上实时变化的普通布局派生（见 [videoImmersiveControlLayout]）。
  String get videoImmersiveControlLayoutJson =>
      prefOf<String>('video_immersive_control_layout', '');

  /// 当前生效的沉浸布局：没改过时按当前普通布局（[videoControlLayout]）派生（锁按钮
  /// 跟着普通布局走）。
  VideoImmersiveControlLayout get videoImmersiveControlLayout =>
      VideoImmersiveControlLayout.decode(
        videoImmersiveControlLayoutJson,
        base: videoControlLayout,
      );

  /// 落盘沉浸布局；null = 恢复默认（清空存值，回到派生）。
  Future<void> setVideoImmersiveControlLayout(
    VideoImmersiveControlLayout? layout,
  ) async {
    await setPref('video_immersive_control_layout', layout?.encode() ?? '');
    notifyListeners();
  }

  /// 截图去向：保存对话框 / 剪贴板 / 指定目录。旧库没有该 key 时落到
  /// [VideoScreenshotDestination.ask]，即这个偏好出现之前的行为，不需要迁移。
  VideoScreenshotDestination get videoScreenshotDestination =>
      VideoScreenshotDestination.fromStorage(
        prefOf<String>(
          kVideoScreenshotDestinationPref,
          VideoScreenshotDestination.ask.storageValue,
        ),
      );

  Future<void> setVideoScreenshotDestination(
    VideoScreenshotDestination destination,
  ) async {
    await setPref(kVideoScreenshotDestinationPref, destination.storageValue);
    notifyListeners();
  }

  /// [VideoScreenshotDestination.directory] 的目标目录；空串 = 未设置。
  String get videoScreenshotDirectory =>
      prefOf<String>(kVideoScreenshotDirectoryPref, '');

  Future<void> setVideoScreenshotDirectory(String path) async {
    await setPref(kVideoScreenshotDirectoryPref, path);
    notifyListeners();
  }

  /// 片段导出的视频目标码率（kbps）；0 = 跟随源（默认，旧库没有该 key 时的行为，
  /// 不需要迁移）。写入前夹到 `[0, kVideoClipExportVideoBitrateMaxKbps]`。
  int get videoClipExportVideoBitrateKbps => prefOf<int>(
    kVideoClipExportVideoBitrateKbpsPref,
    kVideoClipExportVideoBitrateFollowSource,
  );

  Future<void> setVideoClipExportVideoBitrateKbps(int kbps) async {
    await setPref(
      kVideoClipExportVideoBitrateKbpsPref,
      kbps.clamp(
        kVideoClipExportVideoBitrateFollowSource,
        kVideoClipExportVideoBitrateMaxKbps,
      ),
    );
    notifyListeners();
  }

  /// Whether the first-use Anime4K recommendation prompt has been shown.
  bool get videoAnime4kPromptShown =>
      prefOf<bool>(videoAnime4kPromptShownKey, false);

  Future<void> setVideoAnime4kPromptShown() async {
    await setPref(videoAnime4kPromptShownKey, true);
    notifyListeners();
  }

  /// Jimaku（jimaku.cc）API key：自动获取日语字幕用（用户在视频字幕菜单里填）。
  String get jimakuApiKey => prefOf<String>('jimaku_api_key', '');

  Future<void> setJimakuApiKey(String key) async {
    await setPref('jimaku_api_key', key);
    notifyListeners();
  }

  /// Jimaku 是否参与字幕搜索。与 [jimakuApiKey] 组成 `enabled && key` 双门控，
  /// 形状对齐 OpenSubtitles（那家的 `enabled` 长在它的 config JSON 里）。
  ///
  /// **默认 true 是兼容性要求**：这个键出现之前，「填了 key」就等于「启用」。
  /// 默认 false 会让所有已填 key 的存量用户在升级后 Jimaku 突然失效，且他们
  /// 无从知道是新加了一个开关。默认 true + key 仍为空则不注册，语义与本键出现
  /// 之前逐字一致，不需要任何迁移写入。
  bool get jimakuEnabled => prefOf<bool>('jimaku_enabled', true);

  Future<void> setJimakuEnabled(bool value) async {
    await setPref('jimaku_enabled', value);
    notifyListeners();
  }

  /// 自动下载的外挂字幕是否按视频内嵌文本字幕轨对时间轴（见
  /// embedded_reference_subtitle_sync.dart）。默认开：只在证据足够时才改，
  /// 其余一律原样，关掉它等于回到此前的行为。
  bool get subtitleReferenceSyncEnabled =>
      prefOf<bool>('subtitle_reference_sync_enabled', true);

  Future<void> setSubtitleReferenceSyncEnabled(bool value) async {
    await setPref('subtitle_reference_sync_enabled', value);
    notifyListeners();
  }

  /// 每系列（番名）记住的 Jimaku 字幕语言偏好：`{ "<series 小写归一>": "<langCode>" }`。
  ///
  /// 单一 JSON map 落 KV 表（避免每系列一个 key 撑爆表）；解析失败回退空 map
  /// （与 [customDictCSS] 同款容错）。
  Map<String, String> get jimakuPreferredLanguages {
    final String raw = prefOf<String>('jimaku_pref_langs', '');
    if (raw.isEmpty) return <String, String>{};
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map(
          (dynamic k, dynamic v) =>
              MapEntry<String, String>(k.toString(), v.toString()),
        );
      }
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.jimakuPreferredLanguages.decode',
        e,
        stack,
      );
    }
    return <String, String>{};
  }

  /// 记住某系列（[seriesKey]）选的字幕语言（[langCode]，读改写整 map）。
  Future<void> setJimakuPreferredLanguage(
    String seriesKey,
    String langCode,
  ) async {
    final Map<String, String> map = jimakuPreferredLanguages;
    map[seriesKey] = langCode;
    await setPref('jimaku_pref_langs', jsonEncode(map));
    notifyListeners();
  }

  /// Jimaku 默认字幕语言（`ja` / `zh` / `en` / `ko`；`''` = 不限，按语言权重默认排序）。
  ///
  /// [jimakuPreferredLanguages] 是**每系列**的记忆（用户在某部番里选过就记住那部），
  /// 本项是没有系列记忆时的全局默认，设置页统一配置，字幕对话框 / 番剧下载 /
  /// 批量匹配三处共用。
  String get jimakuDefaultLanguage =>
      prefOf<String>('jimaku_default_language', '');

  Future<void> setJimakuDefaultLanguage(String langCode) async {
    await setPref('jimaku_default_language', langCode);
    notifyListeners();
  }

  /// 「AI 下视频」的默认画质。三态：`''` 未设置（对话里第一次问、按「以后默认」
  /// 勾选写回）/ `ask` 每次询问 / 固定档（`best` `2160p` `1440p` `1080p` `720p`
  /// `480p` `any`）。
  /// 类型化读法见 `ai_video_acquisition_preferences.dart`。
  String get aiVideoDownloadQuality =>
      prefOf<String>(kAiVideoDownloadQualityPref, '');

  Future<void> setAiVideoDownloadQuality(String value) async {
    await setPref(kAiVideoDownloadQualityPref, value);
    notifyListeners();
  }

  /// 「AI 下视频」的片源偏好（只排序不过滤）：`''` 不限 / `best` / `bluray` / `web`。
  /// 类型化读法 `VideoAcquisitionSourcePref.parse`。
  String get aiVideoDownloadSource =>
      prefOf<String>(kAiVideoDownloadSourcePref, '');

  Future<void> setAiVideoDownloadSource(String value) async {
    await setPref(kAiVideoDownloadSourcePref, value);
    notifyListeners();
  }

  /// 「AI 下视频」的码率偏好（只排序不过滤）：`''` 不限 / `high` / `low`。
  /// 类型化读法 `VideoAcquisitionBitratePref.parse`。
  String get aiVideoDownloadBitrate =>
      prefOf<String>(kAiVideoDownloadBitratePref, '');

  Future<void> setAiVideoDownloadBitrate(String value) async {
    await setPref(kAiVideoDownloadBitratePref, value);
    notifyListeners();
  }

  /// 「AI 下视频」的字幕语言。取值：`''` 未设置（第一次问、按勾选写回）/ `ask`
  /// 每次询问 / `original` 跟随作品语言 / 语言码（见
  /// `kVideoAcquisitionSubtitleLanguageCodes`）/
  /// `none` 不配字幕。与 [jimakuDefaultLanguage] 分开：那是字幕面板的全局默认，
  /// 这是 AI 对话流程自己的默认。类型化读法见 `ai_video_acquisition_preferences.dart`。
  String get aiVideoDownloadSubtitleLanguage =>
      prefOf<String>(kAiVideoDownloadSubtitleLanguagePref, '');

  Future<void> setAiVideoDownloadSubtitleLanguage(String value) async {
    await setPref(kAiVideoDownloadSubtitleLanguagePref, value);
    notifyListeners();
  }

  /// 「设置 › AI › 联网搜索」里存的后端（SearXNG / Brave）；没配或坏 JSON → null。
  /// 只给设置页读写用；AI 功能读生效值 [aiWebSearch]。
  WebSearchConfig? get aiWebSearchConfig =>
      WebSearchConfig.tryParse(prefOrNull<String>('ai_web_search'));

  /// AI 功能实际用的联网搜索后端：存了配置**且**用户同意过「抓搜索结果网页交给 AI」
  /// （[aiWebSearchPageFetchDecision] 为 [kAiWebSearchPageFetchAllow]）才生效。没答过 /
  /// 拒绝 → null（只查 LRCLIB）。现在唯一的消费方（字幕歌词补齐）就是抓页给 AI，
  /// 不抓页的搜索对它没有用处，所以同意闸门在整个后端上。
  @override
  WebSearchConfig? get aiWebSearch =>
      aiWebSearchPageFetchDecision == kAiWebSearchPageFetchAllow
      ? aiWebSearchConfig
      : null;

  /// 「抓前几页网页交给 AI」的一次性确认：`''` 没问过 / [kAiWebSearchPageFetchAllow] /
  /// [kAiWebSearchPageFetchDeny]。首次确认见 `ai_web_search_consent.dart`，之后在
  /// 「设置 › AI › 联网搜索」里改。
  String get aiWebSearchPageFetchDecision =>
      prefOf<String>(kAiWebSearchPageFetchPref, '');

  Future<void> setAiWebSearchPageFetchAllowed(bool allowed) async {
    await setPref(
      kAiWebSearchPageFetchPref,
      allowed ? kAiWebSearchPageFetchAllow : kAiWebSearchPageFetchDeny,
    );
    notifyListeners();
  }

  /// 「AI 助手自主联网搜索」的首次确认状态：`''` 还没同意 / [kAiAgentWebSearchAllow] /
  /// [kAiAgentWebSearchOff]（见 [kAiAgentWebSearchPref]）。
  String get aiAgentWebSearchConsent =>
      prefOf<String>(kAiAgentWebSearchPref, '');

  /// 用户在助手的确认卡上点了同意（由 `web.search` / `web.read` 路由经表态参数写）。
  Future<void> grantAiAgentWebSearch() async {
    await setPref(kAiAgentWebSearchPref, kAiAgentWebSearchAllow);
    notifyListeners();
  }

  /// 设置页开关：关 = [kAiAgentWebSearchOff]（两条操作不可用）；开 = 回到 `''`
  /// （还没同意，助手下次用时重新确认），不直接写成已同意。
  Future<void> setAiAgentWebSearchEnabled(bool enabled) async {
    await setPref(kAiAgentWebSearchPref, enabled ? '' : kAiAgentWebSearchOff);
    notifyListeners();
  }

  /// 写入联网搜索后端；null = 清空（写空串，读侧 [WebSearchConfig.tryParse] 视空串
  /// 为没配；偏好层没有带缓存与 LWW 戳的删键入口）。
  Future<void> setAiWebSearch(WebSearchConfig? config) async {
    await setPref('ai_web_search', config?.encode() ?? '');
    notifyListeners();
  }

  /// AI 联网资料：用户自加的 MediaWiki 站点（读时逐条校验，坏条目丢弃）。
  List<WebKnowledgeSite> get aiWebKnowledgeCustomSites =>
      parseWebKnowledgeCustomSites(
        prefOrNull<String>('ai_web_knowledge_custom_sites'),
      );

  Future<void> setAiWebKnowledgeCustomSites(
    List<WebKnowledgeSite> sites,
  ) async {
    await setPref(
      'ai_web_knowledge_custom_sites',
      encodeWebKnowledgeCustomSites(sites),
    );
    notifyListeners();
  }

  /// 启用的站点 id（内置 + 自定义）。
  ///
  /// 落盘记的是**关掉了哪些**（`ai_web_knowledge_disabled_sites`），不是开了哪些：
  /// 记「开了哪些」时，以后新增的内置站对任何动过开关的用户都默认关；旧版客户端
  /// 经同步写回它认识的 id 子集，还会把新站一起关掉。记「关了哪些」，新站默认开、
  /// 旧客户端不认识的 id 也不会被它抹掉。
  ///
  /// 迁移：还没有新键时读旧键 `ai_web_knowledge_sources`（只可能含三个维基 id）——
  /// 旧键里没列的维基视为关掉，其余一律开。
  Set<String> get aiWebKnowledgeEnabledSiteIds {
    final Set<String> all = <String>{
      for (final WebKnowledgeSite site in kBuiltinWebKnowledgeSites) site.id,
      for (final WebKnowledgeSite site in aiWebKnowledgeCustomSites) site.id,
    };
    final Set<String>? disabled = parseWebKnowledgeEnabledIds(
      prefOrNull<String>('ai_web_knowledge_disabled_sites'),
    );
    if (disabled != null) return all.difference(disabled);
    final Set<String>? legacyEnabled = parseWebKnowledgeEnabledIds(
      prefOrNull<String>('ai_web_knowledge_sources'),
    );
    if (legacyEnabled == null) return all;
    return all.difference(kLegacyWebKnowledgeSiteIds.difference(legacyEnabled));
  }

  Future<void> setAiWebKnowledgeEnabledSiteIds(Set<String> ids) async {
    // 按「内置顺序 + 自定义顺序」写出关掉的那些，同一组选择写出的值恒相同；已删掉
    // 的站点 id 顺手清掉，不在偏好里越攒越多。
    final List<String> disabled = <String>[
      for (final WebKnowledgeSite site in <WebKnowledgeSite>[
        ...kBuiltinWebKnowledgeSites,
        ...aiWebKnowledgeCustomSites,
      ])
        if (!ids.contains(site.id)) site.id,
    ];
    await setPref('ai_web_knowledge_disabled_sites', disabled.join(','));
    notifyListeners();
  }

  /// 实际要查的站点：启用的内置站（内置顺序）+ 启用的自定义站（添加顺序）。
  @override
  List<WebKnowledgeSite> get aiWebKnowledgeSites {
    final Set<String> enabled = aiWebKnowledgeEnabledSiteIds;
    return <WebKnowledgeSite>[
      for (final WebKnowledgeSite site in <WebKnowledgeSite>[
        ...kBuiltinWebKnowledgeSites,
        ...aiWebKnowledgeCustomSites,
      ])
        if (enabled.contains(site.id)) site,
    ];
  }

  /// 刮削完成后，自动为**仍缺字幕**的视频补一条在线字幕。默认开。
  ///
  /// 为什么默认开：下载流水线的字幕阶段本来就默认 `bestEffort`（自动配字幕一直
  /// 是开着的），只是从来没有名字、没有开关、失败只落在任务行一句英文里，用户
  /// 无从知道这个能力存在。给它一个名字放进设置页（可被设置搜索命中），是这个
  /// 能力第一次变得可发现。
  ///
  /// 只在配好了在线字幕来源（Jimaku key / OpenSubtitles）时才有任何动作；
  /// 且**绝不覆盖**任何已有字幕。
  bool get videoSubtitleBackfillAfterScrape =>
      prefOf<bool>('video_subtitle_backfill_after_scrape', true);

  Future<void> setVideoSubtitleBackfillAfterScrape(bool enabled) async {
    await setPref('video_subtitle_backfill_after_scrape', enabled);
    notifyListeners();
  }

  /// 生成日语字幕时是否用 AI 校对（spec `2026-10-19-video-asr-llm-subtitle-pipeline`
  /// 第 7 节：**默认关**）。设备本地：开着就是「把 ASR 文本与专名表发给所选
  /// 提供商并按量计费」，这种同意只对点它的那台设备成立。
  bool get videoSubtitleAiProofread =>
      prefOf<bool>('video_subtitle_ai_proofread', false);

  Future<void> setVideoSubtitleAiProofread(bool enabled) async {
    await setPref('video_subtitle_ai_proofread', enabled);
    notifyListeners();
  }

  /// 视频页「生成字幕」是否把字幕文件写到视频旁边（反馈 6Tj3ECtB0Q 合并两个入口后
  /// 的选项）：开 = 走生成字幕管线（`<视频名>.<语言>.srt` 写在视频旁、可选专名表 AI
  /// 校对）；关 = 只在 Fushi 里转录使用（转录弹层，语言 / 引擎更多，可再导出）。默认开。
  bool get videoSubtitleSaveBesideVideo =>
      prefOf<bool>('video_subtitle_save_beside_video', true);

  Future<void> setVideoSubtitleSaveBesideVideo(bool enabled) async {
    await setPref('video_subtitle_save_beside_video', enabled);
    notifyListeners();
  }

  /// 用户是否已看过并同意「AI 校对会发送什么」的说明（首次开启 AI 校对时弹一次；
  /// CLI 用 `--consent-ai` 写同一个键）。设备本地，理由同上。
  bool get videoSubtitleAiConsented =>
      prefOf<bool>('video_subtitle_ai_consented', false);

  Future<void> setVideoSubtitleAiConsented(bool consented) async {
    await setPref('video_subtitle_ai_consented', consented);
    notifyListeners();
  }

  /// AI 校对时是否附上视频画面（画面参考，spec
  /// `2026-11-11-video-subtitle-ai-reference`）。**默认关**（所有者 2026-12-23 改）；
  /// 设备本地：开着就是「把视频画面发给所选提供商」，这种选择只对点它的那台设备成立。
  /// 真的发图还要两个条件：指派的提供商开了图片输入，且用户看过写明「会发画面」的
  /// 说明（[videoSubtitleAiFramesConsented]）。
  bool get videoSubtitleAiFrames =>
      prefOf<bool>('video_subtitle_ai_frames', false);

  Future<void> setVideoSubtitleAiFrames(bool enabled) async {
    await setPref('video_subtitle_ai_frames', enabled);
    notifyListeners();
  }

  /// AI 校对时对照视频已有的其它语言字幕 / 使用本作专名表。都**默认开**（所有者
  /// 2026-12-23）；与上一条一样设备本地。
  bool get videoSubtitleAiOtherSubtitles =>
      prefOf<bool>('video_subtitle_ai_other_subtitles', true);

  Future<void> setVideoSubtitleAiOtherSubtitles(bool enabled) async {
    await setPref('video_subtitle_ai_other_subtitles', enabled);
    notifyListeners();
  }

  bool get videoSubtitleAiGlossary =>
      prefOf<bool>('video_subtitle_ai_glossary', true);

  Future<void> setVideoSubtitleAiGlossary(bool enabled) async {
    await setPref('video_subtitle_ai_glossary', enabled);
    notifyListeners();
  }

  /// 用户是否已看过写明「会发画面」的说明：首次开 AI 校对的说明里就有（同意即记下）；
  /// 在旧版说明（写着「不发送画面」）下同意过的用户，第一次真要发画面前补看一次。
  bool get videoSubtitleAiFramesConsented =>
      prefOf<bool>('video_subtitle_ai_frames_consented', false);

  Future<void> setVideoSubtitleAiFramesConsented(bool consented) async {
    await setPref('video_subtitle_ai_frames_consented', consented);
    notifyListeners();
  }

  /// 生成日语字幕的分段方式（`VideoSubtitleSegmenterMode.name`：auto / moss /
  /// window）；不认识的值按 auto。设备本地：能不能跑 MOSS 取决于这台机器的显卡。
  VideoSubtitleSegmenterMode get videoSubtitleSegmenter {
    final String raw = prefOf<String>('video_subtitle_segmenter', 'auto');
    return VideoSubtitleSegmenterMode.values.firstWhere(
      (VideoSubtitleSegmenterMode m) => m.name == raw,
      orElse: () => VideoSubtitleSegmenterMode.auto,
    );
  }

  Future<void> setVideoSubtitleSegmenter(
    VideoSubtitleSegmenterMode mode,
  ) async {
    await setPref('video_subtitle_segmenter', mode.name);
    notifyListeners();
  }

  /// MOSS（audio.cpp）的推理后端偏好（`MossBackendPreference.name`：auto / cuda /
  /// vulkan / cpu）；不认识的值按 auto。设备本地，理由同上。
  MossBackendPreference get videoSubtitleMossBackend {
    final String raw = prefOf<String>('video_subtitle_moss_backend', 'auto');
    return MossBackendPreference.values.firstWhere(
      (MossBackendPreference b) => b.name == raw,
      orElse: () => MossBackendPreference.auto,
    );
  }

  Future<void> setVideoSubtitleMossBackend(
    MossBackendPreference backend,
  ) async {
    await setPref('video_subtitle_moss_backend', backend.name);
    notifyListeners();
  }

  /// 下载进受管视频来源时跳过特典（PV / CM / NCOP / NCED / 菜单…）。默认关：
  /// 整颗种子全下（旧行为）。下载管线每轮现读，改了对还没拿到文件表的任务生效。
  bool get videoDownloadSkipExtras => readVideoDownloadSkipExtras(this);

  Future<void> setVideoDownloadSkipExtras(bool enabled) async {
    await setPref(kVideoDownloadSkipExtrasPref, enabled);
    notifyListeners();
  }

  /// 远端（互联 host）视频上导入 / 重定时得到的字幕是否自动上传到 host 并设为该集
  /// 默认字幕（BUG-2728 的自动上传）。上传会改掉**所有** peer 在这一集看到的默认
  /// 字幕，所以给用户一个开关；关掉时字幕只在本机应用与记忆，不发任何上传请求。
  ///
  /// 为什么默认开：BUG-2728 是所有者本人报的「字幕导入应该自动上传到服务端」，
  /// PR #1688 按此默认上传后合入；开关是 2026-09-27 所有者追加的「加开关」，没有
  /// 要求改默认。默认开让已在用的行为不因升级而静默变化。
  bool get videoSubtitleAutoUploadToHost =>
      prefOf<bool>('video_subtitle_auto_upload_to_host', true);

  Future<void> setVideoSubtitleAutoUploadToHost(bool enabled) async {
    await setPref('video_subtitle_auto_upload_to_host', enabled);
    notifyListeners();
  }

  /// AJATT 日语字幕库（`subtitles.ajatt.top`，kitsunekko 镜像）是否参与字幕搜索。
  ///
  /// 零配置：无 API key、无配额，所以只有这一个开关（不像 Jimaku / OpenSubtitles
  /// 的 `enabled && key` 双门控）。默认 true——它是没填任何 key 的用户唯一能用的源。
  bool get videoSubtitleAjattEnabled =>
      prefOf<bool>('video_subtitle_ajatt_enabled', true);

  Future<void> setVideoSubtitleAjattEnabled(bool enabled) async {
    await setPref('video_subtitle_ajatt_enabled', enabled);
    notifyListeners();
  }

  /// 楽天ブックス书籍检索 applicationId（设备本地凭据）。
  String get bookScrapeRakutenApplicationId =>
      prefOf<String>('book_scrape_rakuten_application_id', '');

  Future<void> setBookScrapeRakutenApplicationId(String value) async {
    await setPref('book_scrape_rakuten_application_id', value.trim());
    notifyListeners();
  }

  /// 楽天ブックス书籍检索 accessKey（2026 年新端点必填，设备本地凭据）。
  String get bookScrapeRakutenAccessKey =>
      prefOf<String>('book_scrape_rakuten_access_key', '');

  Future<void> setBookScrapeRakutenAccessKey(String value) async {
    await setPref('book_scrape_rakuten_access_key', value.trim());
    notifyListeners();
  }

  /// SubDL（subdl.com）API key：搜索必须带 key（站点 panel 免费生成）。
  String get videoSubtitleSubdlApiKey =>
      prefOf<String>('video_subtitle_subdl_api_key', '');

  Future<void> setVideoSubtitleSubdlApiKey(String key) async {
    await setPref('video_subtitle_subdl_api_key', key);
    notifyListeners();
  }

  /// SubDL 是否参与字幕搜索。与 [videoSubtitleSubdlApiKey] 组成 `enabled && key`
  /// 双门控（形状对齐 Jimaku）。默认 true：key 为空即不装配，默认开不产生请求，
  /// 用户填了 key 就直接生效，不必再找一次开关。
  bool get videoSubtitleSubdlEnabled =>
      prefOf<bool>('video_subtitle_subdl_enabled', true);

  Future<void> setVideoSubtitleSubdlEnabled(bool enabled) async {
    await setPref('video_subtitle_subdl_enabled', enabled);
    notifyListeners();
  }

  /// 远端/流媒体视频用户手选的字幕来源（按 `<bookUid>#ep<index>` 记忆）：
  /// `{ "<key>": "<subtitleSource 四态编码>" }`。
  ///
  /// 远端视频没有本地 `VideoBooks` 行可写 `subtitleSource` 列，字幕退出即丢（用户报
  /// 「下载字幕没持久化退出影片就没了」的根因）。这里比照远端播放进度的 prefs 化范式，
  /// 用稳定的 `bookUid`（= `RemoteVideoInfo.id`）+ 集下标做 key 把选择落 KV，重进
  /// `_loadRemoteEpisode` 时优先重放。值是 `_currentSubtitleSource` 的四态编码：
  /// 本地已下载文件绝对路径 / host `subtitleUrl` / `embedded:<n>` / `off:` 哨兵。
  ///
  /// 单一 JSON map 落 KV 表；解析失败回退空 map（与 [jimakuPreferredLanguages] 同款容错）。
  Map<String, String> get remoteSubtitleSources {
    final String raw = prefOf<String>('video_remote_subtitle', '');
    if (raw.isEmpty) return <String, String>{};
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map(
          (dynamic k, dynamic v) =>
              MapEntry<String, String>(k.toString(), v.toString()),
        );
      }
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.remoteSubtitleSources.decode',
        e,
        stack,
      );
    }
    return <String, String>{};
  }

  /// 远端字幕来源的记忆 key：`<bookUid>#ep<index>`。集下标 0（单集/整书）省略 `#ep`
  /// 后缀，与远端播放进度 key 的约定一致，避免单集视频徒增后缀。纯函数，便于单测。
  static String remoteSubtitleKey(String bookUid, int episodeIndex) =>
      episodeIndex > 0 ? '$bookUid#ep$episodeIndex' : bookUid;

  /// 读某远端视频（[bookUid] + [episodeIndex]）记住的字幕来源；无记忆返回 null。
  String? remoteSubtitleSource(String bookUid, {int episodeIndex = 0}) =>
      remoteSubtitleSources[remoteSubtitleKey(bookUid, episodeIndex)];

  /// 记住/清除某远端视频的字幕来源。[source] 为 null 时删除该 key（读改写整 map）。
  Future<void> setRemoteSubtitleSource(
    String bookUid,
    int episodeIndex,
    String? source,
  ) async {
    final Map<String, String> map = remoteSubtitleSources;
    final String key = remoteSubtitleKey(bookUid, episodeIndex);
    if (source == null) {
      if (!map.containsKey(key)) return;
      map.remove(key);
    } else {
      if (map[key] == source) return;
      map[key] = source;
    }
    await setPref('video_remote_subtitle', jsonEncode(map));
    notifyListeners();
  }

  /// BUG-5464 远端合集：[remoteSubtitleSources] 里每条选择附带的轨描述，同样按
  /// [remoteSubtitleKey] 记：`{ "<key>": <RemoteSubtitleChoiceDescriptor.toJson> }`。
  ///
  /// 选择本身的值是冻结格式（旧版本 / 同步对端照样读写），描述只能另起一个键：兄弟成员
  /// 没有自己的选择时，视频页按描述把最近那一集的选择落到本成员的轨表上（语言 + 标题，
  /// 不按序号照搬）。描述带着它描述的选择值，对不上（别处改了选择没改描述）即作废。
  /// 解析失败的整份 / 单条一律当没有（与 [remoteSubtitleSources] 同款容错）。
  Map<String, RemoteSubtitleChoiceDescriptor> get remoteSubtitleDescriptors {
    final String raw = prefOf<String>('video_remote_subtitle_descriptor', '');
    if (raw.isEmpty) return <String, RemoteSubtitleChoiceDescriptor>{};
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is Map) {
        return <String, RemoteSubtitleChoiceDescriptor>{
          for (final MapEntry<dynamic, dynamic> e in decoded.entries)
            if (RemoteSubtitleChoiceDescriptor.fromJson(e.value)
                case final RemoteSubtitleChoiceDescriptor d)
              e.key.toString(): d,
        };
      }
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.remoteSubtitleDescriptors.decode',
        e,
        stack,
      );
    }
    return <String, RemoteSubtitleChoiceDescriptor>{};
  }

  /// 记住 / 清除某远端集（[bookUid] + [episodeIndex]）字幕选择的轨描述；[descriptor]
  /// 为 null 时删除该 key。
  Future<void> setRemoteSubtitleDescriptor(
    String bookUid,
    int episodeIndex,
    RemoteSubtitleChoiceDescriptor? descriptor,
  ) async {
    final Map<String, RemoteSubtitleChoiceDescriptor> map =
        remoteSubtitleDescriptors;
    final String key = remoteSubtitleKey(bookUid, episodeIndex);
    if (descriptor == null) {
      if (!map.containsKey(key)) return;
      map.remove(key);
    } else {
      if (map[key] == descriptor) return;
      map[key] = descriptor;
    }
    await setPref(
      'video_remote_subtitle_descriptor',
      jsonEncode(<String, Object?>{
        for (final MapEntry<String, RemoteSubtitleChoiceDescriptor> e
            in map.entries)
          e.key: e.value.toJson(),
      }),
    );
    notifyListeners();
  }

  /// Xt3RCTPKhX：远端视频**本机落盘**的字幕档（在线下载 / 手动导入，存在
  /// `video_subtitles/`），按集（[remoteSubtitleKey]）记成路径列表。
  ///
  /// 与 [remoteSubtitleSources]（「当前选中哪一条」）是两份互不覆盖的真相：重进 /
  /// 换集回来时播放页据此重建字幕轨列表里的「本机字幕」行，不再只剩当前那一条、
  /// 也不再把它挂到「服务端默认字幕」行上。
  Map<String, List<String>> get _remoteSubtitleFileLists {
    final String raw = prefOf<String>('video_remote_subtitle_files', '');
    if (raw.isEmpty) return <String, List<String>>{};
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is Map) {
        return <String, List<String>>{
          for (final MapEntry<dynamic, dynamic> e in decoded.entries)
            if (e.value is List)
              e.key.toString(): <String>[
                for (final dynamic v in e.value as List) v.toString(),
              ],
        };
      }
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.remoteSubtitleFiles.decode',
        e,
        stack,
      );
    }
    return <String, List<String>>{};
  }

  /// 读某远端集记下的本机字幕档路径（按登记先后，新的在前）；无记录返回空。
  List<String> remoteSubtitleFiles(String bookUid, {int episodeIndex = 0}) =>
      _remoteSubtitleFileLists[remoteSubtitleKey(bookUid, episodeIndex)] ??
      const <String>[];

  /// 整体写回某远端集的本机字幕档列表；空列表删除该 key。
  Future<void> setRemoteSubtitleFiles(
    String bookUid,
    int episodeIndex,
    List<String> paths,
  ) async {
    final Map<String, List<String>> map = _remoteSubtitleFileLists;
    final String key = remoteSubtitleKey(bookUid, episodeIndex);
    if (paths.isEmpty) {
      if (!map.containsKey(key)) return;
      map.remove(key);
    } else {
      map[key] = List<String>.of(paths);
    }
    await setPref('video_remote_subtitle_files', jsonEncode(map));
  }

  /// 反馈 0PZAhFd1RO：按系列记住的字幕文件夹（系列键见
  /// [videoSubtitleFolderSeriesKey]）。坏值记诊断后当空表。
  Map<String, VideoSubtitleFolder> get _videoSubtitleFolders {
    final String raw = prefOf<String>('video_subtitle_series_dirs', '');
    try {
      return decodeVideoSubtitleFolders(raw);
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.videoSubtitleFolders.decode',
        e,
        stack,
      );
      return <String, VideoSubtitleFolder>{};
    }
  }

  /// 读系列 [seriesKey] 记住的字幕文件夹；没记过返回 null。
  VideoSubtitleFolder? videoSubtitleFolder(String seriesKey) =>
      _videoSubtitleFolders[seriesKey];

  /// 记住 / 清除（[folder] 为 null）系列 [seriesKey] 的字幕文件夹（读改写整 map）。
  Future<void> setVideoSubtitleFolder(
    String seriesKey,
    VideoSubtitleFolder? folder,
  ) async {
    final Map<String, VideoSubtitleFolder> map = _videoSubtitleFolders;
    if (folder == null) {
      if (!map.containsKey(seriesKey)) return;
      map.remove(seriesKey);
    } else {
      if (map[seriesKey] == folder) return;
      map[seriesKey] = folder;
    }
    await setPref(
      'video_subtitle_series_dirs',
      encodeVideoSubtitleFolders(map),
    );
    notifyListeners();
  }

  // ── tags & card export ───────────────────────────────────────────────

  String get savedTags => prefOf<String>('saved_tags', '');

  void setSavedTags(String value) async {
    await setPref('saved_tags', value);
  }

  bool get autoAddBookNameToTags =>
      prefOf<bool>('auto_add_book_name_to_tags', true);

  void toggleAutoAddBookNameToTags() async {
    await setPref('auto_add_book_name_to_tags', !autoAddBookNameToTags);
    notifyListeners();
  }

  /// 小说阅读器制卡时是否把制卡位置（全书绝对学习字数位置，countStudyChars 口径）写进
  /// 卡片的 MiscInfo（等价）字段。默认关（2026-09-26 用户要求砍掉当时的默认
  /// `chars_` 标签）；需要的人在制卡设置里自己打开。
  ///
  /// 「制卡位置写入 MiscInfo」开关。偏好键 `auto_add_char_position_to_tags` 是冻结的
  /// 持久化名：它原本的语义是「打 `chars_12345` 标签」，反馈 MhQHXQI-sB 改为写进
  /// MiscInfo 字段，键名不追改（开过的用户开关状态照旧）。
  bool get autoAddCharPositionToTags =>
      prefOf<bool>('auto_add_char_position_to_tags', false);

  void toggleAutoAddCharPositionToTags() async {
    await setPref('auto_add_char_position_to_tags', !autoAddCharPositionToTags);
    notifyListeners();
  }

  // TODO-1650 制卡图片/GIF 清晰度档（0..3，见 [MiningMediaCompression.imageTiers]）。
  // 替代旧的单一「压缩」开关。未显式设过时从旧 `compress_mining_media` 布尔迁移：
  // 开(默认)→标准档 1（= TODO-646 现状，零行为破坏）；关→高清档 2。读写都夹到 0..3，
  // 防止损坏/越界值进到底层编码。
  int get miningImageQuality {
    final int? explicit = prefOrNull<int>('mining_image_quality');
    if (explicit != null) {
      return explicit.clamp(0, MiningMediaCompression.imageTierCount - 1);
    }
    final bool oldCompress = prefOf<bool>('compress_mining_media', true);
    return oldCompress
        ? MiningMediaCompression.defaultImageTier
        : 2; // 旧「关闭压缩」= 高保真档 = 图片高清档 2
  }

  void setMiningImageQuality(int tier) async {
    await setPref(
      'mining_image_quality',
      tier.clamp(0, MiningMediaCompression.imageTierCount - 1),
    );
    notifyListeners();
  }

  // TODO-1650 制卡音频质量档（0..2，见 [MiningMediaCompression.audioTiers]）。未显式设过时
  // 从旧「压缩」开关迁移：开(默认)→标准档 0（单声道 64k，现状）；关→高音质档 1（立体声
  // 128k）。Android 句子音频本就无损 re-mux，不受此档影响。
  int get miningAudioQuality {
    final int? explicit = prefOrNull<int>('mining_audio_quality');
    if (explicit != null) {
      return explicit.clamp(0, MiningMediaCompression.audioTierCount - 1);
    }
    final bool oldCompress = prefOf<bool>('compress_mining_media', true);
    return oldCompress
        ? MiningMediaCompression.defaultAudioTier
        : 1; // 旧「关闭压缩」= 高保真档 = 音频高音质档 1
  }

  void setMiningAudioQuality(int tier) async {
    await setPref(
      'mining_audio_quality',
      tier.clamp(0, MiningMediaCompression.audioTierCount - 1),
    );
    notifyListeners();
  }

  // 拍板 KVaud-OVEf：句子音频编码格式（AAC 默认 / MP3，AnkiWeb 不播 AAC·M4A）。存的是
  // 用户的**选择**；没设过 / 未知值 = AAC（[SentenceAudioFormat.fromPref]，现状零破坏）。
  SentenceAudioFormat get miningAudioFormatChoice =>
      miningAudioFormatChoiceOf(this);

  /// 本进程**实际生效**的句子音频格式：选了 MP3 但这台设备的 ffmpeg 没有 LAME（或还没
  /// 探明）时落回 AAC（[SentenceAudioEncoderSupport.effective]）。制卡调用点只读它。
  SentenceAudioFormat get miningAudioFormat => miningAudioFormatOf(this);

  void setMiningAudioFormat(SentenceAudioFormat format) async {
    await setPref(kMiningAudioFormatPrefKey, format.prefValue);
    // 选了 MP3 就探一次本机编码器（已探过直接返回缓存），结果到了再通知设置页刷新。
    if (format != SentenceAudioFormat.aac) {
      await SentenceAudioEncoderSupport.instance.ensureProbed();
    }
    notifyListeners();
  }

  /// 互联「制卡到已配对设备」开关的偏好键。设备本地（`SyncRepository.prefKeyDefs`）：
  /// 不跨设备同步、不随 Profile、备份导入不覆盖（#4911）。
  static const String mineToServerKey = 'mine_to_server';

  /// 「制卡到已配对设备」开关**存着的值**：开启后 app 内制卡（查词/阅读器/视频）不落本地
  /// Anki，而是把制卡内容 + 全部媒体字节转发给已配对主机。默认 false = 本地制卡。
  ///
  /// 只有设置里那个开关读它。开关只在转发能起作用时显示（互联开着、本机不是主机……），
  /// 所以存着的 true 不等于「会转发」：制卡去向、查重来源、ctl 一律读生效值
  /// `mineToServerForwards`（`mine_to_server_gate.dart`），看不见的开关不能悄悄起作用。
  bool get mineToServerSwitch => prefOf<bool>(mineToServerKey, false);

  Future<void> setMineToServer(bool value) async {
    await setPref(mineToServerKey, value);
    notifyListeners();
  }

  /// 「制卡去向」选择的偏好键（拍板台 pr5045a）。设备本地（`SyncRepository.prefKeyDefs`），
  /// 与 [mineToServerKey] 同一策略（不同步、不随 Profile、不进备份）：问的是「这台设备的卡
  /// 存到哪里」。
  ///
  /// 编码：`chosen` = 选过，本机落卡照挖词目标（`srs_mining_target`）；`local_anki` / `review`
  /// = 选过，而且选的就是这台设备的本机落卡目标（[deviceMiningTarget]，拍板台 pr5205a）；
  /// `prompt_due` = 没选过，且有一次制卡在没法弹窗的入口被拦下；`unchosen` = 没选过（问过但
  /// 用户关掉了提醒）。**键缺失**时按存量判（[miningDestinationChoice]）。
  ///
  /// 「选过」与「选的是什么」写在同一个键里，作用域必然一致（设备本地、全局）：此前选的内容
  /// 写进 `srs_mining_target`（作品级、随 Profile / 设置同步），在带作品级配置的书里选只对那
  /// 本书生效，离开后去向变回去却已记成选过、再也不问；手机上选还会经同步改掉主机的挖词目标。
  static const String miningDestinationChoiceKey = 'mining_destination_choice';

  static const String _miningDestinationLocalAnkiWire = 'local_anki';
  static const String _miningDestinationReviewWire = 'review';

  /// 去向选择里给这台设备定下的本机落卡目标；没定（没选过 / 选的是交给已配对设备 / 升级前就
  /// 存着去向偏好的老设备）为 null，本机落卡照 `srs_mining_target`。
  ///
  /// 设备本地、不叠作品会话、不随 Profile：定了以后这台设备的挖词目标就是它
  /// （[srsMiningTarget] 读它、[setSrsMiningTarget] 改它），别的设备同步来的挖词目标、作品 /
  /// 配置里的挖词目标都不再改这台设备的去向。
  SrsMiningTarget? get deviceMiningTarget =>
      switch (getPref(miningDestinationChoiceKey, defaultValue: null)) {
        _miningDestinationLocalAnkiWire => SrsMiningTarget.anki,
        _miningDestinationReviewWire => SrsMiningTarget.srs,
        _ => null,
      };

  /// 把这台设备的本机落卡目标定成 [target]，并记「选过」（同一个键，见
  /// [miningDestinationChoiceKey]）。
  Future<void> setDeviceMiningTarget(SrsMiningTarget target) async {
    await setPref(miningDestinationChoiceKey, switch (target) {
      SrsMiningTarget.anki => _miningDestinationLocalAnkiWire,
      SrsMiningTarget.srs => _miningDestinationReviewWire,
    });
    notifyListeners();
  }

  /// 这台设备有没有选过制卡去向（显式三态，见 [MiningDestinationChoiceState]）。
  ///
  /// 键缺失 = 升级前的设备或新装：存过「制卡到已配对设备」开关（[mineToServerKey]，不论开关）
  /// 的设备已经就去向做过选择，算 [MiningDestinationChoiceState.chosen]、永远不问；其余算
  /// [MiningDestinationChoiceState.unchosen]。挖词目标（`srs_mining_target`）不算：它随
  /// Profile / 设置同步从别的设备带过来，不说明这台设备选过。
  MiningDestinationChoiceState get miningDestinationChoice {
    final Object? stored = getPref(
      miningDestinationChoiceKey,
      defaultValue: null,
    );
    if (stored == _miningDestinationLocalAnkiWire ||
        stored == _miningDestinationReviewWire) {
      return MiningDestinationChoiceState.chosen;
    }
    for (final MiningDestinationChoiceState state
        in MiningDestinationChoiceState.values) {
      if (stored == _miningDestinationChoiceWire(state)) return state;
    }
    return containsKey(mineToServerKey)
        ? MiningDestinationChoiceState.chosen
        : MiningDestinationChoiceState.unchosen;
  }

  static String _miningDestinationChoiceWire(MiningDestinationChoiceState s) =>
      switch (s) {
        MiningDestinationChoiceState.unchosen => 'unchosen',
        MiningDestinationChoiceState.promptDue => 'prompt_due',
        MiningDestinationChoiceState.chosen => 'chosen',
      };

  /// 记这台设备「选过没有」。写 [MiningDestinationChoiceState.chosen] 表示选过、本机落卡照
  /// 挖词目标（会清掉 [deviceMiningTarget]）；选的是本机落卡目标时用 [setDeviceMiningTarget]。
  Future<void> setMiningDestinationChoice(
    MiningDestinationChoiceState state,
  ) async {
    await setPref(
      miningDestinationChoiceKey,
      _miningDestinationChoiceWire(state),
    );
    notifyListeners();
  }

  /// 「制卡到已配对设备」每台主机的「保存到」（按 hostId；没有条目 = 主机默认）。设备本地
  /// （`SyncRepository.deviceLocalPrefKeys`）。值：`{<hostId>: {kind?, profile?, deck?, label?}}`，
  /// `label` 是选的时候拼好的显示名（设置行副标题用，不必为它连主机）。
  static const String mineToServerTargetsKey = 'mine_to_server_targets';

  Map<String, Map<Object?, Object?>> _mineToServerTargetsRaw() {
    final Object? raw = getPref(mineToServerTargetsKey, defaultValue: '');
    if (raw is! String || raw.isEmpty) {
      return const <String, Map<Object?, Object?>>{};
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const <String, Map<Object?, Object?>>{};
    }
    if (decoded is! Map) return const <String, Map<Object?, Object?>>{};
    return <String, Map<Object?, Object?>>{
      for (final MapEntry<Object?, Object?> e in decoded.entries)
        if (e.key case final String host)
          if (e.value case final Map<Object?, Object?> v) host: v,
    };
  }

  Map<String, RemoteMiningTarget> get mineToServerTargets =>
      <String, RemoteMiningTarget>{
        for (final MapEntry<String, Map<Object?, Object?>> e
            in _mineToServerTargetsRaw().entries)
          if (RemoteMiningTarget.fromJson(e.value)
              case final RemoteMiningTarget t)
            e.key: t,
      };

  /// 选的时候存下的显示名（hostId → 名字）。
  Map<String, String> get mineToServerTargetLabels => <String, String>{
    for (final MapEntry<String, Map<Object?, Object?>> e
        in _mineToServerTargetsRaw().entries)
      if (e.value['label'] case final String label when label.isNotEmpty)
        e.key: label,
  };

  /// [target] 为 null = 这台主机回到主机默认。
  Future<void> setMineToServerTarget(
    String hostId,
    RemoteMiningTarget? target, {
    String? label,
  }) async {
    // 另一个进程（查词弹窗）可能刚改过这一行：从库里取当前值再改，不拿陈旧缓存覆盖（BUG-4289）。
    await _freshRaw(mineToServerTargetsKey);
    final Map<String, Map<Object?, Object?>> next =
        Map<String, Map<Object?, Object?>>.of(_mineToServerTargetsRaw());
    if (target == null || target.isEmpty) {
      next.remove(hostId);
    } else {
      next[hostId] = <String, Object?>{
        ...target.toJson(),
        if (label != null && label.isNotEmpty) 'label': label,
      };
    }
    await setPref(mineToServerTargetsKey, next.isEmpty ? '' : jsonEncode(next));
    notifyListeners();
  }

  // 复习模块（SRS）的「挖词目标」：'anki' / 'srs'（见 SrsMiningTarget；存量 'both'
  // 读成 'anki'）。只有复习模块开着时才被读取；模块关着时制卡链路不看它。
  //
  // 没设过时取本安装的出厂默认 [srsMiningTargetInstallDefaultKey]（所有者 2026-10-16：
  // 新装默认 Fushi 复习、老用户继续发 Anki，由 [settleSrsMiningTargetInstallDefault]
  // 一次性判定）。判定还没跑过（标记缺失：升级后主进程尚未启动过的 :popup 进程、
  // 刚整层恢复了一份老备份）一律按 'anki'——宁可照旧发 Anki，也不把老用户的卡误送进
  // 复习。
  //
  // 这台设备在制卡去向选择里定过本机落卡目标（[deviceMiningTarget]，设备本地）时读写的都是
  // 它：读不看 `srs_mining_target`（含作品会话那层），写不动 `srs_mining_target`（不随同步
  // 出境）。配置快照的只读视图里没有设备本地键，读到的是那份配置自己的值。
  SrsMiningTarget get srsMiningTarget {
    final SrsMiningTarget? device = deviceMiningTarget;
    if (device != null) return device;
    final Object? stored = getPref(srsMiningTargetKey, defaultValue: null);
    if (stored is String) return SrsMiningTarget.fromWire(stored);
    final Object? installDefault = getPref(
      srsMiningTargetInstallDefaultKey,
      defaultValue: null,
    );
    return SrsMiningTarget.fromWire(
      installDefault is String ? installDefault : 'anki',
    );
  }

  Future<void> setSrsMiningTarget(SrsMiningTarget target) async {
    if (deviceMiningTarget != null) return setDeviceMiningTarget(target);
    await setPref(srsMiningTargetKey, target.wire);
    notifyListeners();
  }

  // 复习页顶栏悬浮（不占布局、默认收起，点卡面空白 / 右键唤出），与小说、漫画阅读器
  // 同一口径。默认 true；false = 固定页头常驻。
  bool get srsReviewChromeFloating =>
      prefOf<bool>('srs_review_chrome_floating', true);

  Future<void> setSrsReviewChromeFloating(bool value) async {
    await setPref('srs_review_chrome_floating', value);
    notifyListeners();
  }

  // 复习页评分栏只留「重来 / 良好」（对齐 AnkiDroid hideHardAndEasy）。默认 false。
  bool get srsReviewHideHardEasy =>
      prefOf<bool>('srs_review_hide_hard_easy', false);

  Future<void> setSrsReviewHideHardEasy(bool value) async {
    await setPref('srs_review_hide_hard_easy', value);
    notifyListeners();
  }

  // 复习页卡面手势映射（SrsReviewGestureMap.encode() 的 JSON）。默认 '' = 默认映射
  // （点空白切换顶栏，其余不绑）。
  SrsReviewGestureMap get srsReviewGestures =>
      SrsReviewGestureMap.decode(prefOf<String>('srs_review_gestures', ''));

  Future<void> setSrsReviewGestures(SrsReviewGestureMap value) async {
    await setPref('srs_review_gestures', value.encode());
    notifyListeners();
  }

  // 复习卡面图片大小（SrsReviewImageSize.wire）。默认 'original'。
  SrsReviewImageSize get srsReviewImageSize => SrsReviewImageSize.fromWire(
    prefOf<String>('srs_review_image_size', 'original'),
  );

  Future<void> setSrsReviewImageSize(SrsReviewImageSize value) async {
    await setPref('srs_review_image_size', value.wire);
    notifyListeners();
  }

  // 复习页底部重播键的位置（SrsReviewReplayButton.wire）。默认 'off'。
  SrsReviewReplayButton get srsReviewReplayButton =>
      SrsReviewReplayButton.fromWire(
        prefOf<String>('srs_review_replay_button', 'off'),
      );

  Future<void> setSrsReviewReplayButton(SrsReviewReplayButton value) async {
    await setPref('srs_review_replay_button', value.wire);
    notifyListeners();
  }

  // 复习页评分按钮显示下次间隔。默认 true。
  bool get srsReviewShowIntervals =>
      prefOf<bool>('srs_review_show_intervals', true);

  Future<void> setSrsReviewShowIntervals(bool value) async {
    await setPref('srs_review_show_intervals', value);
    notifyListeners();
  }

  // 复习页页头显示剩余卡数（新 / 学习 / 复习）。默认 true。
  bool get srsReviewShowCounts => prefOf<bool>('srs_review_show_counts', true);

  Future<void> setSrsReviewShowCounts(bool value) async {
    await setPref('srs_review_show_counts', value);
    notifyListeners();
  }

  // 复习时直接编辑（卡面选中文字 → 加粗 / 高亮 / 清除，字段 AI 改写）。默认 false。
  bool get srsReviewInlineEdit => prefOf<bool>('srs_review_inline_edit', false);

  Future<void> setSrsReviewInlineEdit(bool value) async {
    await setPref('srs_review_inline_edit', value);
    notifyListeners();
  }

  // 复习朗读（SrsReviewTts.encode() 的 JSON，[kSrsReviewTtsPref]）。默认 '' = 默认开关。
  String get srsReviewTts => get(kSrsReviewTtsPref);

  Future<void> setSrsReviewTts(String json) async {
    await set(kSrsReviewTtsPref, json);
    notifyListeners();
  }

  // 复习卡面音频音量（0–1，手动点播与自动连播共用）。默认 1.0。
  double get srsReviewVolume {
    final Object? v = getPref('srs_review_volume', defaultValue: 1.0);
    return v is num ? v.toDouble().clamp(0.0, 1.0) : 1.0;
  }

  Future<void> setSrsReviewVolume(double value) async {
    await setPref('srs_review_volume', value.clamp(0.0, 1.0));
    notifyListeners();
  }

  // 复习页卡面缩放倍率。默认 1.0。
  double get srsReviewZoom => (prefOf<num>('srs_review_zoom', 1.0)).toDouble();

  Future<void> setSrsReviewZoom(double value) async {
    await setPref('srs_review_zoom', value);
    notifyListeners();
  }

  /// 复习同步 v2 用户自己加的文件夹存储位置（JSON 数组，[SrsFolderLocation]）。设备本地：路径只在这台设备上有意义。
  static const String srsFolderLocationsKey = 'srs_sync2_folder_locations';

  List<SrsFolderLocation> get srsFolderLocations {
    final Object? raw = getPref(srsFolderLocationsKey, defaultValue: '');
    if (raw is! String || raw.isEmpty) return const <SrsFolderLocation>[];
    try {
      final Object? j = jsonDecode(raw);
      if (j is! List) return const <SrsFolderLocation>[];
      return <SrsFolderLocation>[
            for (final Object? e in j)
              if (e is Map)
                SrsFolderLocation.fromJson(e.cast<String, Object?>()),
          ]
          .where((SrsFolderLocation l) => l.id.isNotEmpty && l.path.isNotEmpty)
          .toList();
    } on FormatException {
      return const <SrsFolderLocation>[];
    }
  }

  Future<void> setSrsFolderLocations(List<SrsFolderLocation> value) async {
    await setPref(
      srsFolderLocationsKey,
      jsonEncode(<Object?>[
        for (final SrsFolderLocation l in value) l.toJson(),
      ]),
    );
    notifyListeners();
  }

  /// 移除了、复习内核还没忘掉的同步位置（JSON 字符串数组，元素是位置身份 `SrsFolderLocation.locationId`）。设备本地。
  ///
  /// 移除文件夹位置时与 [srsFolderLocationsKey] 在**同一个事务**里写（[removeSrsFolderLocation]）：配置里去掉、
  /// 同时记下「内核要忘掉它」；同步调度器起来后（以及每一轮开头）逐个 `location_forget`，忘掉一个划掉一个
  /// （[markSrsLocationForgotten]）。复习模块没起（没有运行时）、卡片库没打开、内核一时忘不掉都不挡移除，
  /// 也不会让内核里留下没人能清的状态：这份清单和位置配置一样是设备级的（所有 profile 共用），内核的
  /// `location_forget` 也在库文件里**每一个** profile 的集合里各忘一次，所以随便哪个 profile 忘掉一次就可以划掉。
  static const String srsForgetPendingKey = 'srs_sync2_forget_pending';

  Set<String> get srsPendingLocationForgets {
    final Object? raw = getPref(srsForgetPendingKey, defaultValue: '');
    if (raw is! String || raw.isEmpty) return const <String>{};
    try {
      final Object? j = jsonDecode(raw);
      if (j is! List) return const <String>{};
      return <String>{
        for (final Object? e in j)
          if (e is String && e.isNotEmpty) e,
      };
    } on FormatException {
      return const <String>{};
    }
  }

  /// 从文件夹位置里去掉 [id]，同一个事务里把它的位置身份记进待忘清单（[srsForgetPendingKey]）。没有这个位置 =
  /// 什么都不写。
  Future<void> removeSrsFolderLocation(String id) async {
    final List<SrsFolderLocation> folders = srsFolderLocations;
    final SrsFolderLocation? gone = folders
        .where((SrsFolderLocation l) => l.id == id)
        .firstOrNull;
    if (gone == null) return;
    await setPrefs(<String, dynamic>{
      srsFolderLocationsKey: jsonEncode(<Object?>[
        for (final SrsFolderLocation l in folders)
          if (l.id != id) l.toJson(),
      ]),
      srsForgetPendingKey: jsonEncode(
        (<String>{...srsPendingLocationForgets, gone.locationId}.toList()
          ..sort()),
      ),
    });
    notifyListeners();
  }

  /// 内核已经忘掉 [locationId]：从待忘清单里划掉。
  Future<void> markSrsLocationForgotten(String locationId) async {
    final Set<String> pending = <String>{...srsPendingLocationForgets};
    if (!pending.remove(locationId)) return;
    await setPref(srsForgetPendingKey, jsonEncode(pending.toList()..sort()));
  }

  /// 复习同步 v2 里这台设备关掉的同步通道位置（JSON 字符串数组，元素是位置身份 = `srs_directory_key.dart`）。
  /// 只管复习同步：通道本身（书 / 视频等常规同步）照常跑。设备本地：是这台设备「在不在那里同步」的选择。
  static const String srsDisabledLocationsKey = kSrsDisabledLocationsPrefKey;

  Set<String> get srsDisabledLocations {
    final Object? raw = getPref(srsDisabledLocationsKey, defaultValue: '');
    return raw is String ? _decodeSrsDisabledLocations(raw) : <String>{};
  }

  /// 开 / 关位置 [locationId] 的复习同步。互联位置按所连 host 的键记账，经
  /// [_updateSrsLocation] 在库事务里按现读的配对账本规范化后再读改写。
  Future<void> setSrsLocationEnabled(String locationId, bool enabled) async {
    _ensureWritable('setSrsLocationEnabled');
    await _updateSrsLocation(locationId, (String id) async {
      final Set<String> disabled = _decodeSrsDisabledLocations(
        await _db.getPrefTyped<String>(srsDisabledLocationsKey, ''),
      );
      final bool changed = enabled ? disabled.remove(id) : disabled.add(id);
      if (!changed) return;
      await _db.setPrefTyped<String>(
        srsDisabledLocationsKey,
        jsonEncode(disabled.toList()..sort()),
      );
    });
    notifyListeners();
  }

  /// 复习同步位置偏好（[srsDisabledLocationsKey] / [srsLocationKeysKey]）唯一的读改写口
  /// （批 3 B5 复审）。
  ///
  /// 互联位置（`interconnect:<host 键>`，可带混淆前缀）属按 host 记账的状态
  /// （`host_keyed_state.dart` 的 srsLocationPrefs）：调用方（复习页、同步调度器隔了一次
  /// 网络往返的回写）手里的位置身份可能已被配对写口并进了规范键。所以经
  /// [SyncRepository.updateHostKeyedState] 在库事务里现读配对账本，把位置身份规范化
  /// （[_srsLocationIdIn]）后交给 [write]；这台 host 已不在配对列表里 → 不写，不在已消失
  /// 的键下造孤儿。文件夹 / 云盘位置、本机作为 host 时自己的目录（键是本机设备 id，
  /// 不是所连 host）不按 host 记账，直接在一个库事务里读改写。[write] 收到的是要读改写
  /// 的位置身份，读改写都在库里做（提交报告把结果推进偏好缓存）。
  Future<void> _updateSrsLocation(
    String locationId,
    Future<void> Function(String id) write,
  ) async {
    final ({String hostKey, bool obfuscated})? at = srsInterconnectLocationOf(
      locationId,
    );
    final SyncRepository sync = SyncRepository(_db);
    if (at == null || at.hostKey == await sync.getOrCreateDeviceId()) {
      await _db.transaction(() => write(locationId));
      return;
    }
    await sync.updateHostKeyedState<void>(
      at.hostKey,
      (HostKeyedScope scope) =>
          write(_srsLocationIdIn(scope, obfuscated: at.obfuscated)),
    );
  }

  /// [scope] 那台 host 的互联位置身份（规范键；[obfuscated] = 混淆后端那一个）。
  static String _srsLocationIdIn(
    HostKeyedScope scope, {
    required bool obfuscated,
  }) => srsInterconnectLocationIds(scope.key)[obfuscated ? 1 : 0];

  static Set<String> _decodeSrsDisabledLocations(String raw) {
    if (raw.isEmpty) return <String>{};
    try {
      final Object? j = jsonDecode(raw);
      if (j is! List) return <String>{};
      return <String>{
        for (final Object? e in j)
          if (e is String && e.isNotEmpty) e,
      };
    } on FormatException {
      return <String>{};
    }
  }

  /// 复习同步 v2 各存储位置的端到端加密密钥（JSON：位置身份 → [SrsLocationKey]）。**凭据**：设备本地，
  /// 不进备份 / 同步 / Profile 快照，不写日志。
  static const String srsLocationKeysKey = kSrsLocationKeysPrefKey;

  Map<String, SrsLocationKey> get srsLocationKeys {
    final Object? raw = getPref(srsLocationKeysKey, defaultValue: '');
    return raw is String
        ? _decodeSrsLocationKeys(raw)
        : <String, SrsLocationKey>{};
  }

  /// 设位置 [locationId] 的密钥；[key] 为 null = 删掉。互联位置经 [_updateSrsLocation]
  /// 按现读的配对账本规范化。
  Future<void> setSrsLocationKey(String locationId, SrsLocationKey? key) =>
      _rewriteSrsLocationKey(locationId, (SrsLocationKey? _) => key);

  /// 同步调度器回报：位置 [locationId] 上本机刚开的加密已写进 `meta.json`，把本机那把
  /// 密钥标成已生效。只在库里现存的密钥就是 [key] 那一把（同一份密钥材料）时才改——
  /// 调度器在一轮开头读到 [key]，隔了网络往返才回报，期间用户可能已换了口令、或这个
  /// 位置身份已被并进规范键而那里另有一把；不拿一把过期的密钥盖掉现存的。
  Future<void> markSrsLocationKeyEnabled(
    String locationId,
    SrsLocationKey key,
  ) => _rewriteSrsLocationKey(
    locationId,
    (SrsLocationKey? current) => current != null && current.keyHex == key.keyHex
        ? current.enabled()
        : current,
  );

  Future<void> _rewriteSrsLocationKey(
    String locationId,
    SrsLocationKey? Function(SrsLocationKey? current) update,
  ) async {
    _ensureWritable('setSrsLocationKey');
    await _updateSrsLocation(locationId, (String id) async {
      // 只换 [id] 这一项，别的条目（含归并冲突时留下的旧位置身份的密钥）原样写回。
      final Map<String, Object?> all = _decodeJsonObject(
        await _db.getPrefTyped<String>(srsLocationKeysKey, ''),
      );
      final SrsLocationKey? before = _srsLocationKeyOf(all[id]);
      final SrsLocationKey? after = update(before);
      if (identical(before, after)) return;
      if (after == null) {
        all.remove(id);
      } else {
        all[id] = after.toJson();
      }
      await _db.setPrefTyped<String>(srsLocationKeysKey, jsonEncode(all));
    });
    notifyListeners();
  }

  /// JSON 对象；空串 / 坏值 / 不是对象 → 空表。
  static Map<String, Object?> _decodeJsonObject(String raw) {
    if (raw.isEmpty) return <String, Object?>{};
    try {
      final Object? j = jsonDecode(raw);
      return j is Map ? j.cast<String, Object?>() : <String, Object?>{};
    } on FormatException {
      return <String, Object?>{};
    }
  }

  /// 逐项解码：坏的一项只丢它自己，不连累别的位置的密钥。
  static Map<String, SrsLocationKey> _decodeSrsLocationKeys(
    String raw,
  ) => <String, SrsLocationKey>{
    for (final MapEntry<String, Object?> e in _decodeJsonObject(raw).entries)
      if (_srsLocationKeyOf(e.value) case final SrsLocationKey k) e.key: k,
  };

  static SrsLocationKey? _srsLocationKeyOf(Object? json) {
    if (json is! Map) return null;
    try {
      return SrsLocationKey.fromJson(json.cast<String, Object?>());
    } on FormatException {
      return null;
    }
  }

  /// 升级到同步 v2 后，用户确认过「首次同步把各设备的数据并到一起」（设备本地：每台设备各确认一次）。
  static const String srsSync2MergeConfirmedKey = 'srs_sync2_merge_confirmed';

  bool get srsSync2MergeConfirmed =>
      prefOf<bool>(srsSync2MergeConfirmedKey, false);

  Future<void> setSrsSync2MergeConfirmed(bool value) async {
    await setPref(srsSync2MergeConfirmedKey, value);
    notifyListeners();
  }

  static const String srsMiningTargetKey = 'srs_mining_target';

  /// 本安装「挖词目标」的出厂默认（'anki' / 'srs'），兼一次性判定的已跑标记。
  ///
  /// 设备本地（`SyncRepository.installScopedPrefKeys`）：它描述的是**本安装**属于老用户
  /// 还是新用户，不进 Profile 快照 / 分享。
  /// 用它而不是把判定结果写进 `srs_mining_target` 本身，是因为 Profile 快照里**没有**
  /// 某键时，切 Profile 会把 live 键删掉（`ProfileRepository.applyProfile` 的 prune）——
  /// 老用户切到一份 SRS 之前建的快照、或导入一份旧的 Profile 分享，键一删就回落默认；
  /// 回落值取这里，老用户落回 'anki'，新用户落回 'srs'，不会被新默认误切。
  ///
  /// 也不随备份 / 推荐包走：导出时剔除（维护者用装了新版的机器打推荐包会带上 'anki'，
  /// 新用户一导入就会被误判成老 Anki 用户）。导入设置的恢复会把它清掉（外来值、本机
  /// 旧值都不留），下次启动按恢复后的数据重判——新装后恢复老 Anki 用户的完整备份会
  /// 判回 'anki'，引导里导入推荐包仍只认制卡数据信号；显式设过的 [srsMiningTargetKey]
  /// 随设置恢复、不受影响。判定前读取按 'anki'（见 [srsMiningTarget]）。
  static const String srsMiningTargetInstallDefaultKey =
      'srs_mining_target_install_default';

  /// 启动时（`AppModel.initialise()`）跑一次：判定本安装是老用户还是新用户，定下
  /// 「挖词目标」与复习模块的出厂默认（所有者 2026-10-16「默认就是 fushi srs」+
  /// 「老用户继续发 Anki、不提醒」）。
  ///
  /// 老用户信号（任一即是）：
  /// - `first_time_setup` / `onboarding_completed` 已落过盘——首页首帧会写前者，向导
  ///   结束会写后者；全新安装第一次走到这里时两者都不存在（本方法先于首页跑）。
  /// - `last_selected_deck` / `last_selected_model` 已落过盘（选过 Anki 牌组 / 笔记类型）。
  /// - 有制卡历史（`mined_sentences`）或待发 Anki 的卡（`pending_mine_queue`）。
  ///
  /// [freshOnboardingPackImport]：本安装是在新手引导里导入了推荐包后重启上来的（推荐包
  /// 是一份含设置类目的备份，导入会把 `preferences` 整层换成包里那份，前两类信号随包
  /// 而来、并不代表这台设备的用户用过 Anki）。此时只认制卡数据这一类信号。
  ///
  /// 老用户：出厂默认记 'anki'；复习模块的开关若从没设过，显式写成关——升级上来**完全
  /// 静默**，不出新 tab、不弹任何提示，只有自己去设置里打开才看得到 Fushi 复习。
  /// 新用户：出厂默认记 'srs'，模块按 [ModuleId.defaultEnabled]（开）。
  ///
  /// 例外：`srs_mining_target` 显式为 'srs' 时按「在用 Fushi 复习」处理，模块从没设过就
  /// 写成开（老用户也一样）。
  ///
  /// 已显式选过的 `srs_mining_target` 与模块开关一概不改。标记已在则直接返回（幂等）；
  /// 标记与模块开关同一次 [setPrefs] 落盘。
  Future<void> settleSrsMiningTargetInstallDefault({
    bool freshOnboardingPackImport = false,
  }) async {
    if (getPref(srsMiningTargetInstallDefaultKey, defaultValue: null) != null) {
      return;
    }
    bool stored(String key) => getPref(key, defaultValue: null) != null;
    final bool prefSignal =
        stored('first_time_setup') ||
        stored('onboarding_completed') ||
        stored('last_selected_deck') ||
        stored('last_selected_model');
    final bool existingUser =
        (!freshOnboardingPackImport && prefSignal) ||
        await _hasAnkiMiningData();
    // 模块开关经与 [setModuleEnabled] 同一组按 [ModuleId] 的存储原语写入：这里是存储层
    // 的一次性落盘，只问「落没落过盘」、不读用户意愿；门控一律问模块可见性。
    final bool moduleUnset = !_moduleStored(ModuleId.srs);
    // 显式选过「发往 Fushi 复习」= 在用复习（常见于恢复一份老用户备份：挖词目标随设置
    // 恢复，而模块开关是设备本地键、新设备上没设过）。此时不论判成老用户与否都不能关
    // 模块——关着就不读挖词目标，卡实际仍发 Anki；模块没设过就显式写成开。
    final bool explicitSrs =
        getPref(srsMiningTargetKey, defaultValue: null) == 'srs';
    await setPrefs(<String, dynamic>{
      srsMiningTargetInstallDefaultKey: existingUser ? 'anki' : 'srs',
      if (moduleUnset && explicitSrs)
        ..._moduleEntry(ModuleId.srs, true)
      else if (moduleUnset && existingUser)
        ..._moduleEntry(ModuleId.srs, false),
    });
  }

  /// First run with the Media tracking module ([ModuleId.tracking], off by
  /// default): an install that already signed in to a tracking site keeps
  /// tracking, so nobody loses a working setup silently.
  ///
  /// Signed in = a stored Bangumi token or [hasPluginSignIn] (a tracking
  /// plugin with a stored sign-in, read by the caller from the plugin
  /// folder). The decision is written as the module switch itself, once: a
  /// switch already stored (decided before, or set by the user) is never
  /// touched, so a later sign-out does not flip it.
  Future<void> settleTrackingModuleInstallDefault({
    required bool hasPluginSignIn,
  }) async {
    if (_moduleStored(ModuleId.tracking)) return;
    bool hasText(String key) {
      final Object? value = getPref(key, defaultValue: null);
      return value is String && value.trim().isNotEmpty;
    }

    final bool signedIn = hasPluginSignIn || hasText(kBangumiAccessTokenPref);
    await setPrefs(_moduleEntry(ModuleId.tracking, signedIn));
  }

  /// 模块开关是否显式落过盘（没落过 = 读出厂默认 / 判定规则）。键由 [module] 派生，
  /// 调用处看不出读的是哪个键（[rawPrefOpaqueAccess]）。
  @rawPrefOpaqueAccess
  bool _moduleStored(ModuleId module) =>
      getPref(module.prefKey, defaultValue: null) != null;

  /// 模块开关的一条待写记录（与 [setModuleEnabled] 同一个键），供批量 [setPrefs]。
  Map<String, dynamic> _moduleEntry(ModuleId module, bool value) =>
      <String, dynamic>{module.prefKey: value};

  Future<bool> _hasAnkiMiningData() async {
    return (await _db
            .customSelect(
              'SELECT EXISTS(SELECT 1 FROM mined_sentences) '
              'OR EXISTS(SELECT 1 FROM pending_mine_queue) AS used',
            )
            .getSingle())
        .read<bool>('used');
  }

  // 首页 dashboard 面板显示档（JSON map，见 models/home_dashboard_panel.dart）。
  // 空串 = 全部面板按各自的默认判据（auto）。
  // 只读：首页小组件网格迁移首个布局时读（`migrateHomeWidgetLayout`），不再写。
  Map<HomeDashboardPanel, HomeDashboardPanelMode> get homeDashboardPanelModes =>
      decodeHomeDashboardPanelModes(
        prefOf<String>('home_dashboard_panels', ''),
      );

  Future<void> setHomeDashboardPanels(String json) async {
    await setPref('home_dashboard_panels', json);
    notifyListeners();
  }

  // 首页小组件网格布局（JSON，见 models/home_widget_layout.dart）。空串 = 没编辑过。
  HomeWidgetLayout get homeWidgetLayout =>
      decodeHomeWidgetLayout(prefOf<String>('home_widget_layout', ''));

  Future<void> setHomeWidgetLayout(HomeWidgetLayout layout) async {
    await setPref('home_widget_layout', encodeHomeWidgetLayout(layout));
    notifyListeners();
  }

  // 复习卡片浏览器的保存视图（JSON 数组，见 SrsBrowseSavedView）。空串 = 没有。
  String get srsBrowseSavedViews =>
      prefOf<String>('srs_browse_saved_views', '');

  Future<void> setSrsBrowseSavedViews(String json) async {
    await setPref('srs_browse_saved_views', json);
    notifyListeners();
  }

  // 复习卡片浏览器表格的列（列名按显示顺序逗号连接，见 encodeSrsBrowseColumns）。空串 = 默认列。
  String get srsBrowseTableColumns =>
      prefOf<String>('srs_browse_table_columns', '');

  Future<void> setSrsBrowseTableColumns(String columns) async {
    await setPref('srs_browse_table_columns', columns);
    notifyListeners();
  }

  // 复习卡面外观（JSON，见 SrsCardAppearance）。空串 = 模板默认外观。
  // 词频聚合不是卡面自己的设置，跟随查词的「词频聚合」叠上去（见
  // SrsCardAppearance.aggregateFrequency）。
  SrsCardAppearance get srsCardAppearance => SrsCardAppearance.decode(
    prefOf<String>('srs_card_appearance', ''),
  ).copyWith(aggregateFrequency: harmonicFrequency);

  Future<void> setSrsCardAppearance(SrsCardAppearance appearance) async {
    await setPref('srs_card_appearance', appearance.encode());
    notifyListeners();
  }

  // 挖词目标 = Fushi 复习时的「后台制卡」（反馈 Rl00Di264R）：开着时制卡请求冻结进后台
  // 写入队列立即返回，不等截图之后的媒体存盘 / 单词音频下载 / 落库。默认关：关着时制卡
  // 照旧同步返回笔记句柄（弹窗可立即覆写 / 撤销）。
  bool get srsMiningBackground => prefOf<bool>('srs_mining_background', false);

  Future<void> setSrsMiningBackground({required bool value}) async {
    await setPref('srs_mining_background', value);
    notifyListeners();
  }

  // 挖词目标 = Fushi 复习时，卡落进哪个 SRS 牌组 / 用哪个笔记类型（SRS 实体 id；
  // 空串 = 默认牌组 / 内置 Fushi 卡片）。id 自带 profileUid，随 Profile 快照走。
  String get srsMiningDeckId => prefOf<String>('srs_mining_deck_id', '');

  Future<void> setSrsMiningDeckId(String id) async {
    await setPref('srs_mining_deck_id', id);
    notifyListeners();
  }

  String get srsMiningNoteTypeId =>
      prefOf<String>('srs_mining_note_type_id', '');

  Future<void> setSrsMiningNoteTypeId(String id) async {
    await setPref('srs_mining_note_type_id', id);
    notifyListeners();
  }

  // 非 Lapis 笔记类型的字段映射：JSON `{noteTypeId: {fieldId: 模板}}`（模板与 Anki
  // 字段映射同一套 handlebar）。坏 JSON / 形状不对的项当没映射过。
  Map<String, Map<String, String>> get srsMiningFieldMappings {
    final String raw = prefOf<String>('srs_mining_field_mappings', '');
    if (raw.isEmpty) return const <String, Map<String, String>>{};
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) return const <String, Map<String, String>>{};
      return <String, Map<String, String>>{
        for (final MapEntry<Object?, Object?> e in decoded.entries)
          if (e.key is String && e.value is Map)
            e.key! as String: <String, String>{
              for (final MapEntry<Object?, Object?> f
                  in (e.value! as Map).entries)
                if (f.key is String && f.value is String)
                  f.key! as String: f.value! as String,
            },
      };
    } on FormatException {
      return const <String, Map<String, String>>{};
    }
  }

  Future<void> setSrsMiningFieldMappings(
    Map<String, Map<String, String>> mappings,
  ) async {
    await setPref('srs_mining_field_mappings', jsonEncode(mappings));
    notifyListeners();
  }

  // 视频制卡封面图片模式（音画同步片段 / 动图 / 制卡时当前帧 / 字幕开头帧）。没显式
  // 设过时取 videoClip（存量安装由 [settleMiningImageModeInstallDefault] 迁过来）。
  // 存稳定字符串键（[VideoMiningImageMode.wireName]），解析 null / 未知值回退 videoClip
  // （[VideoMiningImageMode.fromWireName]）。
  VideoMiningImageMode get videoMiningImageMode =>
      _miningImageMode('video_mining_image_mode');

  void setVideoMiningImageMode(VideoMiningImageMode mode) async {
    await _setImageModePinningClipFormat(
      'video_mining_clip_format',
      'video_mining_image_mode',
      mode,
    );
    notifyListeners();
  }

  // 视频制卡句子音频来源（反馈 pNF2ZL7Kfc，见 [SentenceAudioSourcePick]）。默认当前
  // 播放音轨（= 改动前）；解析不了的值同样回退默认。
  SentenceAudioSourcePick get videoMiningAudioSource =>
      SentenceAudioSourcePick.fromWireName(
        prefOrNull<String>('video_mining_audio_source'),
      );

  Future<void> setVideoMiningAudioSource(SentenceAudioSourcePick pick) async {
    await setPref('video_mining_audio_source', pick.wireName);
    notifyListeners();
  }

  // 在线视频点制卡后卡往哪去（见 [VideoOnlineMiningMode]）。默认 background。
  VideoOnlineMiningMode get videoOnlineMiningMode =>
      VideoOnlineMiningMode.fromWireName(
        prefOrNull<String>('video_online_mining_mode'),
      );

  Future<void> setVideoOnlineMiningMode(VideoOnlineMiningMode mode) async {
    await setPref('video_online_mining_mode', mode.wireName);
    notifyListeners();
  }

  // 暂停时识别画面文字的范围（见 [VideoPauseOcrScope]）。默认 off（BUG-3342：用户
  // 手动开启；存过 all / graphic_subtitles 的用户照旧）。
  VideoPauseOcrScope get videoPauseOcrScope => VideoPauseOcrScope.fromWireName(
    prefOrNull<String>('video_pause_ocr_scope'),
  );

  Future<void> setVideoPauseOcrScope(VideoPauseOcrScope scope) async {
    await setPref('video_pause_ocr_scope', scope.wireName);
    notifyListeners();
  }

  // galgame 场景卡封面模式，与视频**分开存**：视频的动图能拍出口型和动作，galgame
  // 画面在一句台词内基本静止，动图多半只是把同一帧存二十遍。两者的取舍不同，共用一
  // 个开关会逼用户为一边将就另一边。2026-10-29 用户拍板按来源给默认：视频 = videoClip，
  // galgame = gif（动图）；没显式设过的 galgame 取 gif。galgame 没有「字幕区间」，故只在
  // gif / currentFrame / videoClip 三档间取值，其余值按 [VideoMiningImageMode.isStill]
  // 归入静态截图。
  VideoMiningImageMode get galMiningImageMode => _miningImageMode(
    'gal_mining_image_mode',
    fallback: VideoMiningImageMode.gif,
  );

  /// 封面模式迁移标记（wireName）。键名是历史名（冻结），现在只当「迁到片段默认」的
  /// 一次性标记用。
  ///
  /// 历史：PR #1717 让片段成为默认时只给全新安装，2026-09-28 的迁移给升级用户记 `gif`
  /// 并把没设过的视频 / gal 封面模式键**显式写成 gif**。所有者 2026-10-01 改口：老用户
  /// 也用片段。那次写进去的 gif 和用户自己选的 gif 在数据里分不开，按所有者决定一并迁走。
  /// 本键不随 Profile 走（`ProfileKeys` 排除），描述的是本安装是否已迁过。
  static const String miningImageModeInstallDefaultKey =
      'mining_image_mode_install_default';

  /// 封面模式键（视频 / gal）与各自片段格式键的配对，迁移时一起处理。
  static const List<(String, String)> _miningImageModeKeys = <(String, String)>[
    ('video_mining_image_mode', 'video_mining_clip_format'),
    ('gal_mining_image_mode', 'gal_mining_clip_format'),
  ];

  @rawPrefAccess
  VideoMiningImageMode _miningImageMode(
    String key, {
    VideoMiningImageMode fallback = VideoMiningImageMode.videoClip,
  }) => VideoMiningImageMode.fromWireName(
    prefOrNull<String>(key),
    fallback: fallback,
  );

  /// 启动时（`AppModel.initialise()`）跑一次封面模式迁移；标记已是 videoClip 直接返回。
  ///
  /// 标记为 gif（被 2026-09-28 迁移钉过）的安装：仍是 gif 的封面模式改成 videoClip，
  /// 格式从没设过就把**改模式前**推导出的平台默认一起钉死——否则显式 video_clip 会被
  /// [_miningClipFormat] 当成 MP4 时代的老用户推成 MP4。其它显式值（当前帧 / 字幕开头帧 /
  /// 片段）一律不碰。标记缺失（全新安装，或从 09-28 之前的版本直接升上来）只写标记：没设过
  /// 的模式键按各自来源的默认取（视频 videoClip，galgame gif，见 [galMiningImageMode]）。与标记同一次 [setPrefs] 落盘，此后用户再选 gif 不会被改回。
  Future<void> settleMiningImageModeInstallDefault() {
    final Object? marker = getPref(
      miningImageModeInstallDefaultKey,
      defaultValue: null,
    );
    if (marker == VideoMiningImageMode.videoClip.wireName) {
      return Future<void>.value();
    }
    final bool pinnedToGif = marker == VideoMiningImageMode.gif.wireName;
    final Map<String, dynamic> values = <String, dynamic>{
      miningImageModeInstallDefaultKey: VideoMiningImageMode.videoClip.wireName,
      if (pinnedToGif)
        for (final (String modeKey, String formatKey) in _miningImageModeKeys)
          if (getPref(modeKey, defaultValue: null) ==
              VideoMiningImageMode.gif.wireName) ...<String, dynamic>{
            if (getPref(formatKey, defaultValue: null) == null)
              formatKey: _miningClipFormat(
                formatKey: formatKey,
                modeKey: modeKey,
              ).wireName,
            modeKey: VideoMiningImageMode.videoClip.wireName,
          },
    };
    return setPrefs(values);
  }

  void setGalMiningImageMode(VideoMiningImageMode mode) async {
    await _setImageModePinningClipFormat(
      'gal_mining_clip_format',
      'gal_mining_image_mode',
      mode,
    );
    notifyListeners();
  }

  // 动图**编码格式**，与上面两个「封面模式」正交：模式选「用不用动图 / 静态帧取哪一帧」，
  // 格式选「动图用什么编码」。视频与 gal 同样分开存，理由与 image mode 一致（两边画面
  // 特性不同，共用一个开关会逼用户为一边将就另一边）。
  //
  // 默认值不写在这里，由 [MiningAnimatedFormat.fromWireName] 对 null 给出（= avif），
  // 保证解析未知历史值与「从没设过」走同一条路径。
  MiningAnimatedFormat get videoMiningAnimatedFormat =>
      MiningAnimatedFormat.fromWireName(
        prefOrNull<String>('video_mining_animated_format'),
      );

  void setVideoMiningAnimatedFormat(MiningAnimatedFormat format) async {
    await setPref('video_mining_animated_format', format.wireName);
    notifyListeners();
  }

  /// 卡片静态封面是否合成选中的主副字幕。与手动截图快捷键独立。
  bool get videoMiningScreenshotSubtitles =>
      prefOf<bool>('video_mining_screenshot_subtitles', false);

  Future<void> setVideoMiningScreenshotSubtitles(bool value) async {
    await setPref('video_mining_screenshot_subtitles', value);
    notifyListeners();
  }

  // 静图（截图）**编码格式**，与上面两轴正交：模式选「用不用动图 / 静态帧取哪一帧」，
  // 本项选「那帧用什么编码」。默认由 [MiningStillFormat.fromWireName] 对 null 给出（= jpg，
  // 现状零破坏），不写在这里：解析未知历史值与「从没设过」走同一条路径。
  //
  // galgame 侧不取本项：那条链的静图来自窗口抓图（本就是 PNG），不经本格式轴。
  MiningStillFormat get videoMiningStillFormat =>
      MiningStillFormat.fromWireName(
        prefOrNull<String>('video_mining_still_format'),
      );

  void setVideoMiningStillFormat(MiningStillFormat format) async {
    await setPref('video_mining_still_format', format.wireName);
    notifyListeners();
  }

  // galgame 侧单存一份（同 image mode / animated format 的分法）：那边的静图来自
  // 窗口抓图（本身是 PNG），与视频帧的取舍不同，共用一个开关会逼用户为一边将就另一边。
  // 默认同样是 jpg：BUG-1473 已把 gal 截图接进降采样（原本 1.5~4 MB 的无压缩 PNG），
  // “小图原样返回 PNG”只是不值得重编码的捐径，不是意图。
  MiningStillFormat get galMiningStillFormat => MiningStillFormat.fromWireName(
    prefOrNull<String>('gal_mining_still_format'),
  );

  void setGalMiningStillFormat(MiningStillFormat format) async {
    await setPref('gal_mining_still_format', format.wireName);
    notifyListeners();
  }

  /// 「高级制卡」卡片字段分区里显示（可编辑）的 Anki 字段名（反馈 -K86qlwBg6）。
  /// null = 用户从没选过（对话框按字段映射挑默认）；空列表 = 用户明确一个都不显示。
  List<String>? get advancedMiningVisibleFields {
    final Object? raw = getPref('advanced_mining_visible_fields');
    if (raw is! String || raw.isEmpty) return null;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return <String>[
        for (final Object? e in decoded)
          if (e is String && e.isNotEmpty) e,
      ];
    } catch (e) {
      fushiDebugPrint('advancedMiningVisibleFields: bad pref ($e)');
      return null;
    }
  }

  Future<void> setAdvancedMiningVisibleFields(List<String> names) async {
    await setPref('advanced_mining_visible_fields', jsonEncode(names));
  }

  /// 「高级制卡」对话框的分区布局（反馈 aZ99bm9R6K）。缺键 / 坏值 = 默认布局。
  AdvancedMiningLayout get advancedMiningLayout {
    final Object? raw = getPref('advanced_mining_layout');
    return AdvancedMiningLayout.tryParse(raw is String ? raw : null) ??
        AdvancedMiningLayout.defaults;
  }

  Future<void> setAdvancedMiningLayout(AdvancedMiningLayout layout) async {
    await setPref('advanced_mining_layout', layout.toJson());
  }

  /// 制卡动图只播放一次（反馈 ZxyIMK-C5V）。默认 false = 无限循环（存量行为）。
  /// 两条动图链（视频 cue、galgame 窗口）共用；见 `animatedLoopArgs`。
  bool get miningAnimatedPlayOnce =>
      prefOf<bool>('mining_animated_play_once', false);

  Future<void> setMiningAnimatedPlayOnce(bool value) async {
    await setPref('mining_animated_play_once', value);
    notifyListeners();
  }

  bool get galMiningAnimatedOriginal =>
      prefOf<bool>('gal_mining_animated_original', false);

  Future<void> setGalMiningAnimatedOriginal(bool value) async {
    await setPref('gal_mining_animated_original', value);
    notifyListeners();
  }

  MiningAnimatedFormat get galMiningAnimatedFormat =>
      MiningAnimatedFormat.fromWireName(
        prefOrNull<String>('gal_mining_animated_format'),
      );

  void setGalMiningAnimatedFormat(MiningAnimatedFormat format) async {
    await setPref('gal_mining_animated_format', format.wireName);
    notifyListeners();
  }

  // 音画同步片段的容器/编码（见 [MiningClipFormat]），视频与 gal 分开存（同上两轴）。
  //
  // 没显式设过时的默认值**不是常量**，而是从旧偏好推导（同 [miningAudioQuality] 的迁移
  // 手法）：此前「带声音的视频片段」只有 MP4 一种形态、走 Anki 原生播放器——显式选过它
  // 的老用户（多为要在 iPhone 上复习的）升级后必须仍是 MP4，否则新卡变成 AnkiMobile 放不了
  // 的 WebM（Never break userspace）。其余人（含从没设过模式、吃新默认 videoClip 的）取
  // 平台默认：iOS MP4，其余 WebM VP9。
  MiningClipFormat get videoMiningClipFormat => _miningClipFormat(
    formatKey: 'video_mining_clip_format',
    modeKey: 'video_mining_image_mode',
  );

  void setVideoMiningClipFormat(MiningClipFormat format) async {
    await setPref('video_mining_clip_format', format.wireName);
    notifyListeners();
  }

  MiningClipFormat get galMiningClipFormat => _miningClipFormat(
    formatKey: 'gal_mining_clip_format',
    modeKey: 'gal_mining_image_mode',
  );

  void setGalMiningClipFormat(MiningClipFormat format) async {
    await setPref('gal_mining_clip_format', format.wireName);
    notifyListeners();
  }

  // galgame 制卡句子音频长度策略（反馈 II3jOBIhT5）：无配音游戏的兜底链只能截到
  // 整机混音，停在一句上越久卡里的 BGM 越长。全局默认；单游戏可在游戏详情页覆盖
  // （[galMiningOverrides]）。默认 auto = 现状（按捕获窗口原样入卡）。
  GalMiningAudioMode get galMiningAudioMode =>
      GalMiningAudioMode.tryParse(
        prefOrNull<String>('gal_mining_audio_mode'),
      ) ??
      GalMiningAudioMode.auto;

  Future<void> setGalMiningAudioMode(GalMiningAudioMode mode) async {
    await setPref('gal_mining_audio_mode', mode.wireName);
    notifyListeners();
  }

  /// 最长 / 固定时长两档共用的秒数（int，默认 [kGalMiningAudioSecondsDefault]）。
  int get galMiningAudioSeconds {
    final Object? raw = getPref(
      'gal_mining_audio_seconds',
      defaultValue: kGalMiningAudioSecondsDefault,
    );
    return clampGalMiningAudioSeconds(
      raw is num ? raw.round() : kGalMiningAudioSecondsDefault,
    );
  }

  Future<void> setGalMiningAudioSeconds(int seconds) async {
    await setPref(
      'gal_mining_audio_seconds',
      clampGalMiningAudioSeconds(seconds),
    );
    notifyListeners();
  }

  /// 单个游戏的 gal 制卡设置覆盖层（反馈 3dRZdakRdJ）；没设过 = 全部跟随全局。
  /// 键 `gal_mining_overrides::<galgames.id>`，值是 [GalGameMiningOverrides] 的 JSON。
  GalGameMiningOverrides galMiningOverrides(String gameId) =>
      GalGameMiningOverrides.decode(
        getPref(galMiningOverridesPrefKey(gameId), defaultValue: ''),
      );

  /// 写回覆盖层；全部清空时写空串（= 这个游戏完全跟随全局）。
  Future<void> setGalMiningOverrides(
    String gameId,
    GalGameMiningOverrides overrides,
  ) async {
    await setPref(galMiningOverridesPrefKey(gameId), overrides.encode());
    notifyListeners();
  }

  @rawPrefAccess
  MiningClipFormat _miningClipFormat({
    required String formatKey,
    required String modeKey,
  }) {
    final String? legacyMode = prefOrNull<String>(modeKey);
    return MiningClipFormat.fromWireName(
      prefOrNull<String>(formatKey),
      fallback: legacyMode == VideoMiningImageMode.videoClip.wireName
          ? MiningClipFormat.mp4H264
          : MiningClipFormat.defaultFor(isIOS: hostPlatform.isIOS),
    );
  }

  /// 写封面模式；格式从没显式设过时，把**切换前**推导出的格式与新模式一起写死。
  ///
  /// - 任何一次切换都钉（不只是切到片段模式）：老 MP4 片段用户先切走再切回来时，推导
  ///   依据已经不是 video_clip，不钉就会被悄悄换成 WebM。
  /// - 与模式同一次 [setPrefs]：缓存在第一个 await 之前同步更新，调用方紧接着读到的就是
  ///   新值；两次快速切换按调用顺序落盘（分两次 await 写会让先发的那次后落盘）。
  Future<void> _setImageModePinningClipFormat(
    String formatKey,
    String modeKey,
    VideoMiningImageMode mode,
  ) {
    final Map<String, dynamic> values = <String, dynamic>{
      if (getPref(formatKey, defaultValue: null) == null)
        formatKey: _miningClipFormat(
          formatKey: formatKey,
          modeKey: modeKey,
        ).wireName,
      modeKey: mode.wireName,
    };
    return setPrefs(values);
  }

  // 制卡句子音频的头/尾 padding（毫秒）。对齐 asbplayer 的 audio padding：字幕 cue 的
  // 时间窗通常比实际发声短，尾音/助词/呼吸直接被硬切。视频字幕与有声书两条制卡链共用
  // 这一对值（同一个人听同一种语言，句首/句尾余量的需求不随媒体种类变），裁剪时都走
  // [padSentenceRange] 夹相邻 cue 边界，所以填大了也不会把下一句混进来。
  // 默认值 = 原有声书硬编码常量（头 120 / 尾 200，[kMiningHeadPadMs]/[kMiningTailPadMs]），
  // 有声书用户行为零变化；视频链此前完全没 padding，默认即获得余量。
  /// 高级制卡句子音频起止微调步长（反馈 3_VB7kAeHj），未知值回退 250 ms。
  int get advancedMiningAudioNudgeStepMs =>
      normalizeAdvancedMiningAudioNudgeStepMs(
        prefOrNull<int>('advanced_mining_audio_nudge_step_ms'),
      );

  Future<void> setAdvancedMiningAudioNudgeStepMs(int ms) async {
    await setPref(
      'advanced_mining_audio_nudge_step_ms',
      normalizeAdvancedMiningAudioNudgeStepMs(ms),
    );
    notifyListeners();
  }

  int get miningAudioHeadPadMs => (prefOf<int>(
    'mining_audio_head_pad_ms',
    kMiningHeadPadMs,
  )).clamp(0, kMiningPadMaxMs);

  void setMiningAudioHeadPadMs(int ms) async {
    await setPref('mining_audio_head_pad_ms', ms.clamp(0, kMiningPadMaxMs));
    notifyListeners();
  }

  int get miningAudioTailPadMs => (prefOf<int>(
    'mining_audio_tail_pad_ms',
    kMiningTailPadMs,
  )).clamp(0, kMiningPadMaxMs);

  void setMiningAudioTailPadMs(int ms) async {
    await setPref('mining_audio_tail_pad_ms', ms.clamp(0, kMiningPadMaxMs));
    notifyListeners();
  }

  /// 没有字幕时间时的句子音频（拍板台 lmJyeqpCaO）：无字幕轨视频做画面 OCR 查词制卡
  /// 时怎么截句子音频。默认 [UntimedSentenceAudioMode.off]（= 只附静图，与以前一样）。
  UntimedSentenceAudioMode get miningUntimedAudioMode =>
      UntimedSentenceAudioMode.fromWireName(get(kMiningUntimedAudioModePref));

  Future<void> setMiningUntimedAudioMode(UntimedSentenceAudioMode mode) async {
    await set(kMiningUntimedAudioModePref, mode.wireName);
    notifyListeners();
  }

  /// 上一项的固定窗口长度 / 人声检测最长上限（毫秒，2–15 秒，默认 6 秒）。
  int get miningUntimedAudioWindowMs => normalizeUntimedSentenceAudioWindowMs(
    get(kMiningUntimedAudioWindowMsPref),
  );

  Future<void> setMiningUntimedAudioWindowMs(int ms) async {
    await set(
      kMiningUntimedAudioWindowMsPref,
      normalizeUntimedSentenceAudioWindowMs(ms),
    );
    notifyListeners();
  }

  /// 有声书倍速制卡：句子音频是否跟随当前播放倍速（变速不变调）。默认开——用户开着
  /// 1.5× 听书，卡片里的句子音频就是 1.5× 的，与阅读时听到的一致；关掉则一律裁原速。
  /// 只对小说有声书制卡链生效（视频链没有「播放倍速」这个制卡语境，不读它）。
  bool get miningAudioFollowPlaybackSpeed =>
      prefOf<bool>('mining_audio_follow_playback_speed', true);

  void toggleMiningAudioFollowPlaybackSpeed() async {
    await setPref(
      'mining_audio_follow_playback_speed',
      !miningAudioFollowPlaybackSpeed,
    );
    notifyListeners();
  }

  /// 零保留旧制卡逻辑，其他值是目标 LUFS。
  int get miningTargetLufs {
    final int target = prefOf<int>('mining_target_lufs', 0);
    return const <int>[-23, -19, -16].contains(target) ? target : 0;
  }

  Future<void> setMiningTargetLufs(int target) async {
    await setPref('mining_target_lufs', target);
    notifyListeners();
  }

  /// 制卡句子音频跟随播放音量（反馈 d7mXlstcv9，维护者拍板默认开）：歌曲卡施加与播放
  /// 相同的 ReplayGain + 音量滑块，有声书卡施加音量滑块，卡里的响度与当时听到的一致；
  /// 关掉则一律按源文件原始电平裁。见 `mining_playback_volume_gain.dart`。
  bool get miningAudioFollowPlaybackVolume =>
      miningTargetLufs == 0 &&
      prefOf<bool>('mining_audio_follow_playback_volume', true);

  void toggleMiningAudioFollowPlaybackVolume() async {
    await setPref(
      'mining_audio_follow_playback_volume',
      !miningAudioFollowPlaybackVolume,
    );
    notifyListeners();
  }

  bool get deduplicatePitchAccents =>
      prefOf<bool>('deduplicate_pitch_accents', true);

  void toggleDeduplicatePitchAccents() async {
    await setPref('deduplicate_pitch_accents', !deduplicatePitchAccents);
    notifyListeners();
  }

  bool get harmonicFrequency => prefOf<bool>('harmonic_frequency', true);

  void toggleHarmonicFrequency() async {
    await setPref('harmonic_frequency', !harmonicFrequency);
    notifyListeners();
  }

  bool get showExpressionTags => prefOf<bool>('show_expression_tags', false);

  void toggleShowExpressionTags() async {
    await setPref('show_expression_tags', !showExpressionTags);
    notifyListeners();
  }

  bool get collapseDictionaries => prefOf<bool>('collapse_dictionaries', true);

  void toggleCollapseDictionaries() async {
    await setPref('collapse_dictionaries', !collapseDictionaries);
    notifyListeners();
  }

  /// 制卡提示：成功 / 制卡中 / 已存入待发卡片的 toast 是否弹出（反馈 zNuGKLIhmT）。
  /// 默认开 = 存量行为。见 [mineToastShown]。
  bool get mineNoticeSuccess => prefOf<bool>('mine_notice_success', true);

  Future<void> setMineNoticeSuccess(bool value) async {
    await setPref('mine_notice_success', value);
    notifyListeners();
  }

  /// 制卡提示：查重拦下时的「重复卡片」toast 是否弹出（反馈 aK5wv0CnWf）。
  bool get mineNoticeDuplicate => prefOf<bool>('mine_notice_duplicate', true);

  Future<void> setMineNoticeDuplicate(bool value) async {
    await setPref('mine_notice_duplicate', value);
    notifyListeners();
  }

  /// 按上面两个开关判断这条制卡结果 toast 该不该弹。
  bool mineNoticeShown(MineToastStatus status) => mineToastShown(
    status,
    showSuccess: mineNoticeSuccess,
    showDuplicate: mineNoticeDuplicate,
  );

  // 对齐 Hoshi Reader Android 的 "Compact Glossaries"：释义列表由每条一行改成
  // inline + ` | ` 分隔的紧凑排版（popup.js createDictionaryBlock 的 compactCss）。
  // 渲染器早就支持 window.compactGlossaries，只是从来没有偏好写入它。默认 false =
  // 保持现状（Android 那边默认 true，但改默认会让所有存量用户的弹窗观感突变）。
  bool get compactGlossaries => prefOf<bool>('popup_compact_glossaries', false);

  void toggleCompactGlossaries() async {
    await setPref('popup_compact_glossaries', !compactGlossaries);
    notifyListeners();
  }

  // 词典样式统一：查词弹窗把导入词典自带的颜色（styles.css / 结构化内容 inline
  // style）按语义重映射到当前 ColorScheme（M3E）。默认 false（用户 10-09：统一着色会盖掉
  // 词典自带配色，改为显式开启；存量用户写过的偏好值原样保留）；关掉 = 保留词典原样式。
  // popup.js 读 window.__fushiDictUnifiedStyle。
  bool get dictionaryUnifiedStyle =>
      prefOf<bool>('popup_dictionary_unified_style', false);

  void toggleDictionaryUnifiedStyle() async {
    await setPref('popup_dictionary_unified_style', !dictionaryUnifiedStyle);
    notifyListeners();
  }

  // ── custom CSS ───────────────────────────────────────────────────────

  Map<String, String> get customDictCSS {
    final raw = prefOf<String>('custom_dict_css', '');
    if (raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.customDictCSS.decode',
        e,
        stack,
      );
    }
    return {};
  }

  String getCustomCSSForDict(String dictName) => customDictCSS[dictName] ?? '';

  Future<void> setCustomCSSForDict(String dictName, String css) async {
    final map = customDictCSS;
    if (css.isEmpty) {
      map.remove(dictName);
    } else {
      map[dictName] = css;
    }
    await setPref('custom_dict_css', jsonEncode(map));
  }

  String get globalDictCSS => prefOf<String>('global_dict_css', '');

  Future<void> setGlobalDictCSS(String css) async {
    await setPref('global_dict_css', css);
  }

  // ── 可视化样式规则（结构化真相源 + CSS 编译产物缓存）────────────────
  //
  // 与上面的手写 CSS **分开存**：可视化面板改规则表，手写框改 CSS 文本，注入时
  // 拼接。共用一份文本就得反向解析手写 CSS 才能回填面板，往返编辑必坏。

  String get dictStyleRulesRaw => prefOf<String>(dictStyleRulesPrefKey, '');

  Future<void> setDictStyleRulesRaw(String raw) async {
    await setPref(dictStyleRulesPrefKey, raw);
  }

  // ── 词典翻阅：隐藏的键前缀（spec 2026-12-10-mdx-browse-mode D17）──────────
  //
  // 按词典名存 `{词典名: [前缀, ...]}`。前缀按原始键的字节前缀、区分大小写匹配，只影响
  // 翻阅（检索 / 列表 / 分段 / 付録），不影响查词与按键取释义；原样传给
  // `FushiDicts.headword*` 的 `hiddenKeyPrefixes`。默认全空（不内置任何前缀）。

  /// 全部词典的隐藏前缀（没配的词典不出现）。坏值记诊断后当空表。
  Map<String, List<String>> get dictBrowseHiddenKeyPrefixes {
    final String raw = prefOf<String>(dictionaryHiddenPrefixesKey, '');
    try {
      return decodeDictionaryHiddenPrefixes(raw);
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.dictBrowseHiddenKeyPrefixes.decode',
        e,
        stack,
      );
    }
    return <String, List<String>>{};
  }

  /// 隐藏前缀偏好的原值（翻阅页据此判断「隐藏前缀变了没有」，与词典组无关）。
  String get dictBrowseHiddenKeyPrefixesRaw =>
      prefOf<String>(dictionaryHiddenPrefixesKey, '');

  /// 删除词典时：清掉翻阅里按词典名存的设置（隐藏前缀、竖排名单、默认词典）。
  Future<void> forgetDictBrowseDictionaries(Iterable<String> names) async {
    final Set<String> gone = names.toSet();
    if (gone.isEmpty) return;
    bool changed = false;
    final Map<String, List<String>> hidden = dictBrowseHiddenKeyPrefixes;
    final int hiddenBefore = hidden.length;
    hidden.removeWhere((String name, List<String> _) => gone.contains(name));
    if (hidden.length != hiddenBefore) {
      await setPref(
        dictionaryHiddenPrefixesKey,
        hidden.isEmpty ? '' : jsonEncode(hidden),
      );
      changed = true;
    }
    final Set<String> vertical = dictBrowseVerticalDictionaries;
    final int verticalBefore = vertical.length;
    vertical.removeAll(gone);
    if (vertical.length != verticalBefore) {
      final List<String> sorted = vertical.toList()..sort();
      await setPref(
        'dict_browse_vertical_dictionaries',
        sorted.isEmpty ? '' : jsonEncode(sorted),
      );
      changed = true;
    }
    if (gone.contains(dictBrowseDefaultDictionary)) {
      await setPref('dict_browse_default_dictionary', '');
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// [dictionaryName] 的隐藏前缀；没配返回空表。
  List<String> dictBrowseHiddenKeyPrefixesOf(String dictionaryName) =>
      dictBrowseHiddenKeyPrefixes[dictionaryName] ?? const <String>[];

  /// 整体写回 [dictionaryName] 的隐藏前缀（去掉空串、去重、保持顺序）；空表删除该词典。
  Future<void> setDictBrowseHiddenKeyPrefixes(
    String dictionaryName,
    List<String> prefixes,
  ) async {
    final Map<String, List<String>> map = dictBrowseHiddenKeyPrefixes;
    final List<String> cleaned = <String>[
      ...<String>{
        for (final String p in prefixes)
          if (p.isNotEmpty) p,
      },
    ];
    if (cleaned.isEmpty) {
      if (map.remove(dictionaryName) == null) return;
    } else {
      map[dictionaryName] = cleaned;
    }
    await setPref(
      dictionaryHiddenPrefixesKey,
      map.isEmpty ? '' : jsonEncode(map),
    );
    // 翻阅页按它重取索引分段 / 窗口（DictBrowseSession 监听）。
    notifyListeners();
  }

  // ── 词典翻阅：页面与阅读偏好（spec 2026-12-10-mdx-browse-mode §7.4）────────

  /// 手机「打开词典页时」：查词（默认）/ 翻阅。宽屏不读它（宽屏在词典页顶部直接切换，
  /// 会话内记住上次的模式，D15）。按枚举名落盘（`lookup` / `browse`），认不出的值按查词。
  DictionaryPageMode get dictBrowseOpenMode {
    final String raw = prefOf<String>(
      'dict_browse_open_mode',
      DictionaryPageMode.lookup.name,
    );
    return raw == DictionaryPageMode.browse.name
        ? DictionaryPageMode.browse
        : DictionaryPageMode.lookup;
  }

  Future<void> setDictBrowseOpenMode(DictionaryPageMode mode) async {
    await setPref('dict_browse_open_mode', mode.name);
    notifyListeners();
  }

  /// 「默认词典」（真名）；空 = 词典顺序里第一本可翻阅的。
  String get dictBrowseDefaultDictionary =>
      prefOf<String>('dict_browse_default_dictionary', '');

  Future<void> setDictBrowseDefaultDictionary(String name) async {
    await setPref('dict_browse_default_dictionary', name);
    notifyListeners();
  }

  /// 「竖排词典按竖排显示」总开关：关掉时阅读区一律横排（每本词典的「竖排」不生效）。
  bool get dictBrowseVerticalEnabled =>
      prefOf<bool>('dict_browse_vertical_enabled', true);

  Future<void> setDictBrowseVerticalEnabled(bool value) async {
    await setPref('dict_browse_vertical_enabled', value);
    notifyListeners();
  }

  /// 记住上次的匹配方式：前方一致（默认）/ 完全一致。按枚举名落盘（`prefix` / `exact`）；
  /// 后方 / 部分一致属第 3 批，现在不记，认不出的值按前方一致。
  HeadwordMatch get dictBrowseMatchMode {
    final String raw = prefOf<String>(
      'dict_browse_match_mode',
      HeadwordMatch.prefix.name,
    );
    return raw == HeadwordMatch.exact.name
        ? HeadwordMatch.exact
        : HeadwordMatch.prefix;
  }

  Future<void> setDictBrowseMatchMode(HeadwordMatch mode) async {
    await setPref(
      'dict_browse_match_mode',
      mode == HeadwordMatch.exact
          ? HeadwordMatch.exact.name
          : HeadwordMatch.prefix.name,
    );
  }

  /// 阅读区字号倍数（工具栏「Aa」，独立于查词弹窗字号），0.7–2.0。
  double get dictBrowseFontScale =>
      prefOf<double>('dict_browse_font_scale', 1.0).clamp(0.7, 2.0);

  Future<void> setDictBrowseFontScale(double scale) async {
    await setPref('dict_browse_font_scale', scale.clamp(0.7, 2.0));
    notifyListeners();
  }

  /// 按竖排显示的词典（真名）。每本词典的「竖排」是用户设置（spec §6.3 不做自动探测）；
  /// spec 待决 D12 建议的 `DictionaryMetadata` 新列要改数据库，随书签 / 历史那次 schema
  /// 升级再搬，搬时从这里迁过去。
  Set<String> get dictBrowseVerticalDictionaries {
    final String raw = prefOf<String>('dict_browse_vertical_dictionaries', '');
    if (raw.isEmpty) return <String>{};
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is List) {
        return <String>{
          for (final Object? v in decoded)
            if (v is String && v.isNotEmpty) v,
        };
      }
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.dictBrowseVerticalDictionaries.decode',
        e,
        stack,
      );
    }
    return <String>{};
  }

  bool dictBrowseVerticalOf(String dictionaryName) =>
      dictBrowseVerticalDictionaries.contains(dictionaryName);

  Future<void> setDictBrowseVertical(String dictionaryName, bool value) async {
    final Set<String> names = dictBrowseVerticalDictionaries;
    final bool changed = value
        ? names.add(dictionaryName)
        : names.remove(dictionaryName);
    if (!changed) return;
    final List<String> sorted = names.toList()..sort();
    await setPref(
      'dict_browse_vertical_dictionaries',
      sorted.isEmpty ? '' : jsonEncode(sorted),
    );
    notifyListeners();
  }

  // ── audio sources ────────────────────────────────────────────────────

  /// 已退役的内置远端音频源 URL。曾经随新装默认写入用户的音频源列表；2026-09-13
  /// 用户拍板不再依赖任何第三方网络音频库，内置默认远端源整个删掉。老用户列表里
  /// 残留的这些 URL 在读取时剔除——只删默认值而不清持久化，就等于只对新装生效。
  /// 消费方一律经 [audioSourceConfigs] 读，这里是唯一咽喉。
  static const Set<String> retiredAudioSourceUrls = <String>{
    'https://fushi-reader.manhhaoo-do.workers.dev/?term={term}&reading={reading}',
  };

  /// Anki 本地音频服务器（local-audio-yomichan，默认端口 5050）的内置预设 URL。
  /// 用户装了该服务器后，在「管理音频来源」里打开开关即用；默认关闭——本地第三方
  /// 服务不经用户同意不参与查词发音（与 fushiRemote 同策）。
  /// 由 [_withDefaultAudioSources] 对所有用户「缺则补」为一条 disabled 源。
  static const String ankiLocalAudioUrl =
      'http://localhost:5050/?term={term}&reading={reading}';

  /// legacy `audio_sources`（只存已启用的远端 URL）。无内置默认远端源，未写过即空。
  List<String> get audioSources {
    final result = getPref('audio_sources', defaultValue: const <String>[]);
    if (result is List<String>) return result;
    if (result is List) return result.cast<String>();
    return <String>[];
  }

  List<AudioSourceConfig> get audioSourceConfigs {
    final result = getPref('audio_source_configs', defaultValue: null);
    if (result is List) {
      final configs = result
          .whereType<Map>()
          .map(
            (Map json) =>
                AudioSourceConfig.fromJson(Map<String, dynamic>.from(json)),
          )
          .where(
            (AudioSourceConfig source) =>
                source.kind != AudioSourceKind.remoteAudio ||
                (source.url?.isNotEmpty ?? false),
          )
          .toList();
      if (configs.isNotEmpty) return _withDefaultAudioSources(configs);
    }
    // 没写过 typed config 就按 legacy audio_sources 装配（fromLegacyUrls 默认
    // enabled，保留老用户已启用的 URL）；纯新装两个 pref 都空，走同一条路。
    return _withDefaultAudioSources(
      AudioSourceConfig.fromLegacyUrls(audioSources),
    );
  }

  List<AudioSourceConfig> _withDefaultAudioSources(
    List<AudioSourceConfig> sources,
  ) {
    // 已退役的内置远端源（见 [retiredAudioSourceUrls]）从老用户列表里剔除。
    final List<AudioSourceConfig> result = <AudioSourceConfig>[
      for (final AudioSourceConfig source in sources)
        if (source.kind != AudioSourceKind.remoteAudio ||
            !retiredAudioSourceUrls.contains(source.url))
          source,
    ];

    // fushiRemote 恒在列首（缺则补），历史行为不变。
    final bool hasFushiRemote = result.any(
      (AudioSourceConfig source) => source.kind == AudioSourceKind.fushiRemote,
    );
    if (!hasFushiRemote) {
      result.insert(0, AudioSourceConfig.fushiRemote());
    }

    // Anki 本地音频服务器（5050）内置预设：对所有用户「缺则补」为一条 disabled 源，
    // 追加在列尾。用户装了服务器打开开关即用；删掉后下次读取会 disabled 重生，与
    // fushiRemote 恒补策略一致（TODO-083 范式）。
    final bool hasAnki = result.any(
      (AudioSourceConfig source) =>
          source.kind == AudioSourceKind.remoteAudio &&
          source.url == ankiLocalAudioUrl,
    );
    if (!hasAnki) {
      result.add(
        AudioSourceConfig.remoteAudio(
          url: ankiLocalAudioUrl,
          label: 'Anki',
          enabled: false,
        ),
      );
    }

    return result;
  }

  void setAudioSources(List<String> sources) async {
    await setPref('audio_sources', sources);
    notifyListeners();
  }

  Future<void> setAudioSourceConfigs(List<AudioSourceConfig> sources) async {
    await setPref(
      'audio_source_configs',
      sources.map((AudioSourceConfig source) => source.toJson()).toList(),
    );
    await setPref(
      'audio_sources',
      sources
          .where(
            (AudioSourceConfig source) =>
                source.kind == AudioSourceKind.remoteAudio && source.enabled,
          )
          .map((AudioSourceConfig source) => source.url ?? '')
          .where((String url) => url.isNotEmpty)
          .toList(),
    );
    notifyListeners();
  }

  // ── UI visibility ────────────────────────────────────────────────────

  bool get showMediaNotification =>
      prefOf<bool>('show_media_notification', true);

  void toggleShowMediaNotification() async {
    await setPref('show_media_notification', !showMediaNotification);
    notifyListeners();
  }

  Future<void> setShowMediaNotification(bool value) async {
    await setPref('show_media_notification', value);
    notifyListeners();
  }

  /// 连续收听提醒（反馈 5_mzP54WVx）：音乐 / 有声书 / 视频连续在播满 N 分钟提醒一次。
  /// 默认关。
  bool get listeningReminderEnabled =>
      getPref('listening_reminder_enabled', defaultValue: false) == true;

  Future<void> setListeningReminderEnabled({required bool value}) async {
    await setPref('listening_reminder_enabled', value);
    notifyListeners();
  }

  /// 连续收听提醒的间隔（分钟）：存值归到最近的档位，没写过取出厂 60 分钟。
  int get listeningReminderMinutes {
    final Object? stored = getPref('listening_reminder_minutes');
    if (stored is num) return normalizeListeningReminderMinutes(stored);
    return kListeningReminderMinutesDefault;
  }

  Future<void> setListeningReminderMinutes(int value) async {
    await setPref(
      'listening_reminder_minutes',
      normalizeListeningReminderMinutes(value),
    );
    notifyListeners();
  }

  bool get showFloatingLyric => prefOf<bool>('show_floating_lyric', false);

  Future<void> setShowFloatingLyric(bool value) async {
    await setPref('show_floating_lyric', value);
    notifyListeners();
  }

  double get floatingLyricFontSize =>
      prefOf<double>('floating_lyric_font_size', 20.0);

  Future<void> setFloatingLyricFontSize(double value) async {
    await setPref('floating_lyric_font_size', value.clamp(8, 64).toDouble());
    notifyListeners();
  }

  // BUG-1095: galgame Hook 台词浮窗字号（逻辑 px）。以前这个值没有真值来源——native
  // 按浮窗高度对基准 30 做 0.9~2.5 倍缩放，于是「把浮窗拖高」和「把字放大」是同一个
  // 手势，用户「放不下想拖高」永远拖不出更多行。现在窗高只管窗高，字号是这条独立
  // 偏好。默认 30 == 旧基准在默认窗高（140dip）下的实际字号，没拖过窗的用户观感不变。
  static const double galHookTextFontSizeMin = 12.0;
  static const double galHookTextFontSizeMax = 72.0;
  static const double galHookTextFontSizeDefault = 30.0;
  static const double galHookTextLetterSpacingMin = -2.0;
  static const double galHookTextLetterSpacingMax = 12.0;
  static const double galHookTextLetterSpacingDefault = 0.0;
  static const double galHookTextLineHeightMin = 0.8;
  static const double galHookTextLineHeightMax = 2.0;
  static const double galHookTextLineHeightDefault = 1.0;
  // 续行缩进（拍板台 OX0GaMWn7M-ask1）：同一段台词折出来的第二行起相对第一行平移
  // 多少个字（全角字宽 + 字距），负值 = 第一行相对续行右移。只在靠左对齐时生效。
  // 上下限与 native floating_lyric_window.cpp 的 kMaxContinuationIndentChars 同值。
  static const double galHookTextContinuationIndentMin = -4.0;
  static const double galHookTextContinuationIndentMax = 4.0;
  static const double galHookTextContinuationIndentDefault = 0.0;
  static const double galHookTextOutlineWidthMin = 0.0;
  static const double galHookTextOutlineWidthMax = 6.0;
  static const double galHookTextOutlineWidthDefault = 1.6;
  static const double galHookTextPaddingMin = 0.0;
  static const double galHookTextPaddingMax = 80.0;
  static const double galHookTextPaddingDefault = 20.0;
  static const double galHookTextCornerRadiusMin = 0.0;
  static const double galHookTextCornerRadiusMax = 40.0;
  static const double galHookTextCornerRadiusDefault = 14.0;
  static const int galHookTextColorDefault = 0xFFFFFFFF;
  static const int galHookTextBackgroundColorDefault = 0xFF000000;
  static const int galHookTextOutlineColorDefault = 0xE0000000;
  static const double galHookTextBackgroundOpacityDefault = 0.0;

  @rawPrefAccess
  double _galHookDouble(
    String key, {
    required double fallback,
    required double min,
    required double max,
  }) {
    final Object? stored = getPref(key, defaultValue: fallback);
    final double value = stored is num ? stored.toDouble() : fallback;
    return value.clamp(min, max);
  }

  @rawPrefAccess
  int _galHookColor(String key, int fallback) {
    final Object? stored = getPref(key, defaultValue: fallback);
    return ((stored is num ? stored.toInt() : fallback) & 0xFFFFFFFF).toInt();
  }

  double get galHookTextFontSize {
    final Object? stored = getPref(
      'gal_hook_text_font_size',
      defaultValue: galHookTextFontSizeDefault,
    );
    final double value = stored is num
        ? stored.toDouble()
        : galHookTextFontSizeDefault;
    return value.clamp(galHookTextFontSizeMin, galHookTextFontSizeMax);
  }

  Future<void> setGalHookTextFontSize(double value) async {
    await setPref(
      'gal_hook_text_font_size',
      value.clamp(galHookTextFontSizeMin, galHookTextFontSizeMax).toDouble(),
    );
    notifyListeners();
  }

  double get galHookTextLetterSpacing => _galHookDouble(
    'gal_hook_text_letter_spacing',
    fallback: galHookTextLetterSpacingDefault,
    min: galHookTextLetterSpacingMin,
    max: galHookTextLetterSpacingMax,
  );

  Future<void> setGalHookTextLetterSpacing(double value) async {
    await setPref(
      'gal_hook_text_letter_spacing',
      value
          .clamp(galHookTextLetterSpacingMin, galHookTextLetterSpacingMax)
          .toDouble(),
    );
    notifyListeners();
  }

  double get galHookTextLineHeight => _galHookDouble(
    'gal_hook_text_line_height',
    fallback: galHookTextLineHeightDefault,
    min: galHookTextLineHeightMin,
    max: galHookTextLineHeightMax,
  );

  Future<void> setGalHookTextLineHeight(double value) async {
    await setPref(
      'gal_hook_text_line_height',
      value
          .clamp(galHookTextLineHeightMin, galHookTextLineHeightMax)
          .toDouble(),
    );
    notifyListeners();
  }

  double get galHookTextContinuationIndent => _galHookDouble(
    'gal_hook_text_continuation_indent',
    fallback: galHookTextContinuationIndentDefault,
    min: galHookTextContinuationIndentMin,
    max: galHookTextContinuationIndentMax,
  );

  Future<void> setGalHookTextContinuationIndent(double value) async {
    await setPref(
      'gal_hook_text_continuation_indent',
      value
          .clamp(
            galHookTextContinuationIndentMin,
            galHookTextContinuationIndentMax,
          )
          .toDouble(),
    );
    notifyListeners();
  }

  bool get galHookTextBold =>
      getPref('gal_hook_text_bold', defaultValue: true) == true;

  Future<void> setGalHookTextBold(bool value) async {
    await setPref('gal_hook_text_bold', value);
    notifyListeners();
  }

  String get galHookTextAlignment {
    final Object? value = getPref(
      'gal_hook_text_alignment',
      defaultValue: 'center',
    );
    return value == 'left' ? 'left' : 'center';
  }

  Future<void> setGalHookTextAlignment(String value) async {
    await setPref(
      'gal_hook_text_alignment',
      value == 'left' ? 'left' : 'center',
    );
    notifyListeners();
  }

  /// BUG-1890：台词浮窗**垂直**对齐。与水平对齐同形的白名单二值收敛
  /// （'center' / 'top'），非法值一律回落 'center'（= 修前的唯一行为，
  /// 老配置读出来还是老样子）。
  ///
  /// 'top' 不只是「不居中」：native 侧此前已有 NEAR（顶对齐）分支，但只在文字**溢出**
  /// 窗口时才走，放得下就强制居中。长短句交替时台词会上下跳，这个偏好让用户把它钉死
  /// 在顶部。
  String get galHookTextVerticalAlignment {
    final Object? value = getPref(
      'gal_hook_text_vertical_alignment',
      defaultValue: 'center',
    );
    return value == 'top' ? 'top' : 'center';
  }

  Future<void> setGalHookTextVerticalAlignment(String value) async {
    await setPref(
      'gal_hook_text_vertical_alignment',
      value == 'top' ? 'top' : 'center',
    );
    notifyListeners();
  }

  /// 台词浮窗的文字方向：'horizontal' 横排（默认）/ 'vertical-rl' 竖排、列从右往左。
  /// 非法值一律回落横排。只管台词浮窗怎么画，不影响文本采集。
  static const String galHookTextDirectionHorizontal = 'horizontal';
  static const String galHookTextDirectionVerticalRl = 'vertical-rl';

  static String _galHookTextDirectionOf(Object? value) =>
      value == galHookTextDirectionVerticalRl
      ? galHookTextDirectionVerticalRl
      : galHookTextDirectionHorizontal;

  bool get galgameIgdbEnabled => prefOf<bool>('galgame_igdb_enabled', false);

  Future<void> setGalgameIgdbEnabled(bool value) async {
    await setPref('galgame_igdb_enabled', value);
    notifyListeners();
  }

  /// Twitch 应用的 Client ID / Client Secret（用户自备，只存本机）。
  String get galgameIgdbClientId =>
      prefOf<String>('galgame_igdb_client_id', '');

  Future<void> setGalgameIgdbClientId(String value) async {
    await setPref('galgame_igdb_client_id', value.trim());
    notifyListeners();
  }

  String get galgameIgdbClientSecret =>
      prefOf<String>('galgame_igdb_client_secret', '');

  Future<void> setGalgameIgdbClientSecret(String value) async {
    await setPref('galgame_igdb_client_secret', value.trim());
    notifyListeners();
  }

  bool get galgameSteamGridDbEnabled =>
      prefOf<bool>('galgame_steamgriddb_enabled', false);

  Future<void> setGalgameSteamGridDbEnabled(bool value) async {
    await setPref('galgame_steamgriddb_enabled', value);
    notifyListeners();
  }

  /// SteamGridDB API key（用户自备，只存本机）。设置页显示用；取数走 [steamGridDbApiKey]。
  String get galgameSteamGridDbApiKey =>
      prefOf<String>('galgame_steamgriddb_api_key', '');

  Future<void> setGalgameSteamGridDbApiKey(String value) async {
    await setPref('galgame_steamgriddb_api_key', value.trim());
    notifyListeners();
  }

  @override
  IgdbAppCredentials? get igdbCredentials {
    final String clientId = galgameIgdbClientId;
    final String clientSecret = galgameIgdbClientSecret;
    return galgameIgdbEnabled && clientId.isNotEmpty && clientSecret.isNotEmpty
        ? IgdbAppCredentials(clientId: clientId, clientSecret: clientSecret)
        : null;
  }

  @override
  String? get steamGridDbApiKey {
    final String key = galgameSteamGridDbApiKey;
    return galgameSteamGridDbEnabled && key.isNotEmpty ? key : null;
  }

  String get galHookTextDirection => _galHookTextDirectionOf(
    getPref(
      'gal_hook_text_direction',
      defaultValue: galHookTextDirectionHorizontal,
    ),
  );

  Future<void> setGalHookTextDirection(String value) async {
    await setPref('gal_hook_text_direction', _galHookTextDirectionOf(value));
    notifyListeners();
  }

  int get galHookTextColor =>
      _galHookColor('gal_hook_text_color', galHookTextColorDefault);

  Future<void> setGalHookTextColor(int value) async {
    await setPref('gal_hook_text_color', value & 0xFFFFFFFF);
    notifyListeners();
  }

  int get galHookTextBackgroundColor => _galHookColor(
    'gal_hook_text_background_color',
    galHookTextBackgroundColorDefault,
  );

  Future<void> setGalHookTextBackgroundColor(int value) async {
    await setPref('gal_hook_text_background_color', value & 0xFFFFFFFF);
    notifyListeners();
  }

  double get galHookTextBackgroundOpacity => _galHookDouble(
    'gal_hook_text_window_bg_opacity',
    fallback: galHookTextBackgroundOpacityDefault,
    min: 0.0,
    max: 1.0,
  );

  Future<void> setGalHookTextBackgroundOpacity(double value) async {
    await setPref(
      'gal_hook_text_window_bg_opacity',
      value.clamp(0.0, 1.0).toDouble(),
    );
    notifyListeners();
  }

  int get galHookTextOutlineColor => _galHookColor(
    'gal_hook_text_outline_color',
    galHookTextOutlineColorDefault,
  );

  Future<void> setGalHookTextOutlineColor(int value) async {
    await setPref('gal_hook_text_outline_color', value & 0xFFFFFFFF);
    notifyListeners();
  }

  double get galHookTextOutlineWidth => _galHookDouble(
    'gal_hook_text_outline_width',
    fallback: galHookTextOutlineWidthDefault,
    min: galHookTextOutlineWidthMin,
    max: galHookTextOutlineWidthMax,
  );

  Future<void> setGalHookTextOutlineWidth(double value) async {
    await setPref(
      'gal_hook_text_outline_width',
      value
          .clamp(galHookTextOutlineWidthMin, galHookTextOutlineWidthMax)
          .toDouble(),
    );
    notifyListeners();
  }

  double get galHookTextPadding => _galHookDouble(
    'gal_hook_text_padding',
    fallback: galHookTextPaddingDefault,
    min: galHookTextPaddingMin,
    max: galHookTextPaddingMax,
  );

  Future<void> setGalHookTextPadding(double value) async {
    await setPref(
      'gal_hook_text_padding',
      value.clamp(galHookTextPaddingMin, galHookTextPaddingMax).toDouble(),
    );
    notifyListeners();
  }

  double get galHookTextCornerRadius => _galHookDouble(
    'gal_hook_text_corner_radius',
    fallback: galHookTextCornerRadiusDefault,
    min: galHookTextCornerRadiusMin,
    max: galHookTextCornerRadiusMax,
  );

  Future<void> setGalHookTextCornerRadius(double value) async {
    await setPref(
      'gal_hook_text_corner_radius',
      value
          .clamp(galHookTextCornerRadiusMin, galHookTextCornerRadiusMax)
          .toDouble(),
    );
    notifyListeners();
  }

  /// 「游戏内查词」（KiriKiri in-game lookup）默认**开**。
  ///
  /// 代价只在真发生命中时才付：注入侧的传感器要等 `lookup_enabled=1` **且**引擎
  /// 导出表里查得到那几个 TJS 入口才装，装不上就整条链静默不启动；卡片层也是延迟到
  /// 第一帧才建。所以对非 KiriKiri 或不具备入口的游戏，开着与关着的运行期开销一致。
  /// 反过来默认关的代价是实打实的：用户不知道有这个功能，知道了也要先退出这一局、
  /// 去设置里翻开关、再重开一局才生效。
  static const bool galIngameLookupEnabledDefault = true;

  /// hook 台词浮窗「单击查词」。native 侧一直支持（`clickLookupEnabled`），Dart
  /// 侧此前写死 true，于是设置里根本没有这个开关。用户「至少开启穿透的时候我不是
  /// 很想单击点到单词，还是习惯用侧键查」。
  static const bool galHookClickLookupDefault = true;

  bool get galHookClickLookup =>
      getPref(
        'gal_hook_click_lookup',
        defaultValue: galHookClickLookupDefault,
      ) ==
      true;

  Future<void> setGalHookClickLookup(bool value) async {
    await setPref('gal_hook_click_lookup', value);
    notifyListeners();
  }

  /// 查词触发方式：0 = 左键单击（默认）/ 1 = 鼠标中键 / 2 = 鼠标侧键。
  ///
  /// 与 [galHookClickLookup] **正交**：前者决定「查不查」，本项决定「用哪个键查」。
  /// 两者都关 = 浮窗上完全不查词，只用工具条。
  static const int galHookLookupTriggerDefault = 0;

  int get galHookLookupTrigger {
    final Object? stored = getPref(
      'gal_hook_lookup_trigger',
      defaultValue: galHookLookupTriggerDefault,
    );
    final int value = stored is num
        ? stored.toInt()
        : galHookLookupTriggerDefault;
    // 值域收在读这一层：越界值直接退回默认，别让一个坏值把 native 的分派打成
    // 「哪个键都不触发」。
    return value >= 0 && value <= 2 ? value : galHookLookupTriggerDefault;
  }

  Future<void> setGalHookLookupTrigger(int value) async {
    await setPref('gal_hook_lookup_trigger', value.clamp(0, 2));
    notifyListeners();
  }

  /// 工具条自动隐藏（LunaHook 式）：平时整条隐藏，鼠标进入台词框才现身。
  static const bool galHookToolbarAutoHideDefault = true;

  bool get galHookToolbarAutoHide =>
      getPref(
        'gal_hook_toolbar_auto_hide',
        defaultValue: galHookToolbarAutoHideDefault,
      ) ==
      true;

  Future<void> setGalHookToolbarAutoHide(bool value) async {
    await setPref('gal_hook_toolbar_auto_hide', value);
    notifyListeners();
  }

  /// 工具条每个按钮图标下显示短文字说明（默认开）。浮窗比整排窄时 native 自动
  /// 退回纯图标，悬停提示照常。
  static const bool galHookToolbarLabelsDefault = true;

  bool get galHookToolbarLabels =>
      getPref(
        'gal_hook_toolbar_labels',
        defaultValue: galHookToolbarLabelsDefault,
      ) ==
      true;

  Future<void> setGalHookToolbarLabels(bool value) async {
    await setPref('gal_hook_toolbar_labels', value);
    notifyListeners();
  }

  /// 穿透态下浮窗是否仍拦截落在**文字行盒**上的鼠标（默认 true = 拦截，点字查词才
  /// 成立）。关掉后整窗对游戏彻底透明——用户原话「穿透不彻底等于彻底不穿透」。
  static const bool galHookPassThroughBlocksMouseDefault = true;

  bool get galHookPassThroughBlocksMouse =>
      getPref(
        'gal_hook_passthrough_blocks_mouse',
        defaultValue: galHookPassThroughBlocksMouseDefault,
      ) ==
      true;

  Future<void> setGalHookPassThroughBlocksMouse(bool value) async {
    await setPref('gal_hook_passthrough_blocks_mouse', value);
    notifyListeners();
  }

  /// 折叠「同一句台词的多次快照」（Zato 症状：一句台词分多次点击显示，工作台里
  /// 第二句出现两次）。默认开——引擎逐段重绘是 galgame 常态；留开关是给「某个引擎的
  /// 两句不同台词真的构成前缀关系」这种情形一个不改代码就能退回旧行为的逃生口。
  static const bool galHookFoldProgressiveLinesDefault = true;

  bool get galHookFoldProgressiveLines =>
      getPref(
        'gal_hook_fold_progressive_lines',
        defaultValue: galHookFoldProgressiveLinesDefault,
      ) ==
      true;

  Future<void> setGalHookFoldProgressiveLines(bool value) async {
    await setPref('gal_hook_fold_progressive_lines', value);
    notifyListeners();
  }

  /// 游戏内查词总开关（仅 Windows 生效）。
  bool get galIngameLookupEnabled =>
      getPref(
        'gal_hook_ingame_lookup_enabled',
        defaultValue: galIngameLookupEnabledDefault,
      ) ==
      true;

  Future<void> setGalIngameLookupEnabled(bool value) async {
    await setPref('gal_hook_ingame_lookup_enabled', value);
    notifyListeners();
  }

  /// 音乐无缝播放（mpv `gapless-audio=weak` + 预取下一首，设计 §7.2）。默认开。
  bool get musicGapless => getPref('music_gapless', defaultValue: true) == true;

  Future<void> setMusicGapless(bool value) async {
    await setPref('music_gapless', value);
    notifyListeners();
  }

  /// 音乐逐曲断点续播（music_resume.dart）。默认只给长曲目续播。
  MusicResumeMode get musicResumeMode => MusicResumeMode.fromWire(
    prefOrNull<String>(
      'music_resume_mode',
      defaultValue: MusicResumeMode.longTracks.wire,
    ),
  );

  Future<void> setMusicResumeMode(MusicResumeMode value) async {
    await setPref('music_resume_mode', value.wire);
    notifyListeners();
  }

  /// 音乐 ReplayGain（专辑顺序播 album / 其它 track，设计 §7.2）。默认开。
  bool get musicReplayGain =>
      getPref('music_replaygain', defaultValue: true) == true;

  Future<void> setMusicReplayGain(bool value) async {
    await setPref('music_replaygain', value);
    notifyListeners();
  }

  /// 本地没有歌词时去 LRCLIB 精确匹配（设计 §5.4，D3 只装配 LRCLIB）。默认开。
  bool get musicLyricsOnline =>
      getPref('music_lyrics_online', defaultValue: true) == true;

  Future<void> setMusicLyricsOnline(bool value) async {
    await setPref('music_lyrics_online', value);
    notifyListeners();
  }

  /// 歌词插件来源列表的原始 JSON（解析 / 与已装插件求并见 `lyrics_provider_list.dart`）。
  String get musicLyricsProvidersRaw =>
      prefOf<String>('music_lyrics_providers', '');

  Future<void> setMusicLyricsProvidersRaw(String value) async {
    await setPref('music_lyrics_providers', value);
    notifyListeners();
  }

  /// AcoustID 应用 API key（音乐刮削 §8.1）。本仓不内置任何 key；空 = AcoustID 不可用。
  String get musicAcoustidApiKey =>
      (prefOrNull<String>('music_acoustid_api_key', defaultValue: '')) ?? '';

  Future<void> setMusicAcoustidApiKey(String value) async {
    await setPref('music_acoustid_api_key', value.trim());
    notifyListeners();
  }

  /// 图示均衡器开关（P5，可选；开且不平直时即非 bit-perfect）。默认关。
  bool get musicEqEnabled =>
      getPref('music_eq_enabled', defaultValue: false) == true;

  Future<void> setMusicEqEnabled(bool value) async {
    await setPref('music_eq_enabled', value);
    notifyListeners();
  }

  /// 图示均衡器各段增益（dB，逗号分隔，与 `kMusicEqualizerBandsHz` 一一对应）；空 = 平直。
  String get musicEqGains =>
      (prefOrNull<String>('music_eq_gains', defaultValue: '')) ?? '';

  Future<void> setMusicEqGains(String value) async {
    await setPref('music_eq_gains', value);
    notifyListeners();
  }

  /// 选中的均衡预设（`MusicEqPreset.wire`；空 = 没选过，按增益认）。
  String get musicEqPreset =>
      (prefOrNull<String>('music_eq_preset', defaultValue: '')) ?? '';

  Future<void> setMusicEqPreset(String value) async {
    await setPref('music_eq_preset', value);
    notifyListeners();
  }

  /// 音效前级（dB，±12）。
  double get musicEqPreampDb =>
      (prefOf<num>('music_eq_preamp_db', 0.0)).toDouble();

  Future<void> setMusicEqPreampDb(double value) async {
    await setPref('music_eq_preamp_db', value);
    notifyListeners();
  }

  /// 低音搁架增益（dB，±12）。
  double get musicEffectsBassDb =>
      (prefOf<num>('music_effects_bass_db', 0.0)).toDouble();

  Future<void> setMusicEffectsBassDb(double value) async {
    await setPref('music_effects_bass_db', value);
    notifyListeners();
  }

  /// 低音搁架转折频率（Hz）。
  int get musicEffectsBassHz =>
      (prefOf<num>('music_effects_bass_hz', 100)).toInt();

  Future<void> setMusicEffectsBassHz(int value) async {
    await setPref('music_effects_bass_hz', value);
    notifyListeners();
  }

  /// 高音搁架增益（dB，±12）。
  double get musicEffectsTrebleDb =>
      (prefOf<num>('music_effects_treble_db', 0.0)).toDouble();

  Future<void> setMusicEffectsTrebleDb(double value) async {
    await setPref('music_effects_treble_db', value);
    notifyListeners();
  }

  /// 高音搁架转折频率（Hz）。
  int get musicEffectsTrebleHz =>
      (prefOf<num>('music_effects_treble_hz', 8000)).toInt();

  Future<void> setMusicEffectsTrebleHz(int value) async {
    await setPref('music_effects_treble_hz', value);
    notifyListeners();
  }

  /// 声道平衡（−1 左 … 0 居中 … 1 右）。
  double get musicEffectsBalance =>
      (prefOf<num>('music_effects_balance', 0.0)).toDouble();

  Future<void> setMusicEffectsBalance(double value) async {
    await setPref('music_effects_balance', value);
    notifyListeners();
  }

  /// 立体声宽度（0 … 2，1 = 原样）。
  double get musicEffectsWidth =>
      (prefOf<num>('music_effects_width', 1.0)).toDouble();

  Future<void> setMusicEffectsWidth(double value) async {
    await setPref('music_effects_width', value);
    notifyListeners();
  }

  /// 单声道下混。
  bool get musicEffectsMono =>
      getPref('music_effects_mono', defaultValue: false) == true;

  Future<void> setMusicEffectsMono(bool value) async {
    await setPref('music_effects_mono', value);
    notifyListeners();
  }

  /// 左右声道互换。
  bool get musicEffectsSwapChannels =>
      getPref('music_effects_swap_channels', defaultValue: false) == true;

  Future<void> setMusicEffectsSwapChannels(bool value) async {
    await setPref('music_effects_swap_channels', value);
    notifyListeners();
  }

  /// 音效防削波限幅器。
  bool get musicEffectsLimiter =>
      getPref('music_effects_limiter', defaultValue: false) == true;

  Future<void> setMusicEffectsLimiter(bool value) async {
    await setPref('music_effects_limiter', value);
    notifyListeners();
  }

  /// 用户自配的 OpenSubsonic 服务器清单（服务器曲库，音乐方案 §13 P5；设备本地，条目里
  /// 带 base64 的密码 / API key）。坏条目逐条丢弃（`decodeSubsonicServerConfigs`）。
  List<SubsonicServerConfig> get musicSubsonicServers {
    final String raw = prefOf<String>('music_subsonic_servers', '');
    if (raw.trim().isEmpty) return const <SubsonicServerConfig>[];
    try {
      return decodeSubsonicServerConfigs(raw);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.musicSubsonicServers.decode',
        error,
        stack,
      );
      return const <SubsonicServerConfig>[];
    }
  }

  Future<void> setMusicSubsonicServers(
    Iterable<SubsonicServerConfig> servers,
  ) async {
    await setPref(
      'music_subsonic_servers',
      encodeSubsonicServerConfigs(servers),
    );
    notifyListeners();
  }

  /// 混排进本地曲库的服务器（`MusicServerBrowser.serverId` 集合）：显式 opt-in，与视频
  /// `jellyfin_show_in_library` 同模式。设备本地（服务器配置本身就是设备本地的）。
  Set<String> get musicServerLibraryMix {
    final Object? raw = getPref('music_server_library_mix', defaultValue: '');
    if (raw is! String || raw.trim().isEmpty) return const <String>{};
    try {
      final Object? list = jsonDecode(raw);
      return <String>{
        if (list is List<Object?>)
          for (final Object? id in list)
            if (id is String && id.isNotEmpty) id,
      };
    } on FormatException {
      return const <String>{};
    }
  }

  Future<void> setMusicServerLibraryMix(Set<String> serverIds) async {
    await setPref(
      'music_server_library_mix',
      jsonEncode((serverIds.toList()..sort())),
    );
    notifyListeners();
  }

  /// 不并进本机曲库的已配对设备（配对身份集合，默认空 = 全部并入）。
  Set<String> get musicDeviceLibraryHidden {
    final String raw = get(kMusicDeviceLibraryHiddenPref);
    if (raw.trim().isEmpty) return const <String>{};
    try {
      final Object? list = jsonDecode(raw);
      return <String>{
        if (list is List<Object?>)
          for (final Object? id in list)
            if (id is String && id.isNotEmpty) id,
      };
    } on FormatException {
      return const <String>{};
    }
  }

  Future<void> setMusicDeviceLibraryHidden(Set<String> hostIds) async {
    await set(
      kMusicDeviceLibraryHiddenPref,
      jsonEncode((hostIds.toList()..sort())),
    );
    notifyListeners();
  }

  /// 点播放时直接打开播放页（默认关）。
  bool get musicPlayOpensPlayer => get(kMusicPlayOpensPlayerPref);

  Future<void> setMusicPlayOpensPlayer(bool value) async {
    await set(kMusicPlayOpensPlayerPref, value);
    notifyListeners();
  }

  /// 音乐库生成字幕前「先分离人声」按条目记住的选择（拍板 W_wrz-ZPU8）：条目身份
  /// （`AppVideoSubtitleTarget.settingScopes` 里的一项）→ 开 / 关。没记过的条目不在
  /// map 里（按默认开）。解析失败回退空 map。设备本地。
  Map<String, bool> get musicSubtitleVocalSeparation {
    final Object? raw = getPref(
      'music_subtitle_vocal_separation',
      defaultValue: '',
    );
    if (raw is! String || raw.trim().isEmpty) return <String, bool>{};
    try {
      final Object? decoded = jsonDecode(raw);
      return <String, bool>{
        if (decoded is Map<String, Object?>)
          for (final MapEntry<String, Object?> e in decoded.entries)
            if (e.value case final bool on) e.key: on,
      };
    } on FormatException {
      return <String, bool>{};
    }
  }

  /// 记下条目 [scope] 的「先分离人声」选择（读改写整 map）。
  Future<void> setMusicSubtitleVocalSeparation(String scope, bool on) async {
    final Map<String, bool> map = musicSubtitleVocalSeparation;
    if (map[scope] == on) return;
    map[scope] = on;
    await setPref('music_subtitle_vocal_separation', jsonEncode(map));
    notifyListeners();
  }

  /// 服务器曲库的码率上限（kbps）：0 = 原样直出（direct play，缺省），其余请服务器转码。
  int get musicServerMaxBitrate {
    final Object? raw = getPref('music_server_max_bitrate', defaultValue: 0);
    final int v = raw is num ? raw.toInt() : 0;
    return v < 0 ? 0 : v;
  }

  Future<void> setMusicServerMaxBitrate(int kbps) async {
    await setPref('music_server_max_bitrate', kbps < 0 ? 0 : kbps);
    notifyListeners();
  }

  /// 在线插件取流音质档（`MusicPluginQuality.wire`：standard / high / lossless / hires）。
  /// null = 没单独设过，由 [musicServerMaxBitrate] 反推（两者以前共用一个设置）。
  String? get musicPluginQualityWire {
    final Object? raw = getPref('music_plugin_quality', defaultValue: null);
    return raw is String && raw.isNotEmpty ? raw : null;
  }

  Future<void> setMusicPluginQualityWire(String wire) async {
    await setPref('music_plugin_quality', wire);
    notifyListeners();
  }

  /// 服务器曲库里显示 Apple Music catalog 来源（只浏览 + 30 秒试听）。默认关（显式 opt-in：
  /// 开了才会向 Worker 取 developer token、向 Apple 发请求）。
  bool get musicAppleMusicEnabled =>
      getPref('music_apple_music_enabled', defaultValue: false) == true;

  Future<void> setMusicAppleMusicEnabled(bool value) async {
    await setPref('music_apple_music_enabled', value);
    notifyListeners();
  }

  /// 在线来源里显示 YouTube 内置音源（反馈 0tRY-D2JgG）。默认关（显式 opt-in：开了统一搜索才会
  /// 向 YouTube 发请求）；iOS 上不论取值都不存在（合规门 `isYoutubeMusicSourceAvailable`）。
  bool get musicYoutubeEnabled =>
      getPref('music_youtube_enabled', defaultValue: false) == true;

  Future<void> setMusicYoutubeEnabled(bool value) async {
    await setPref('music_youtube_enabled', value);
    notifyListeners();
  }

  /// 本机已把 Apple Music 账号连接到 Fushi（整曲播放 + 资料库）。设备本地。
  bool get musicAppleMusicConnected =>
      getPref('music_apple_music_connected', defaultValue: false) == true;

  Future<void> setMusicAppleMusicConnected(bool value) async {
    await setPref('music_apple_music_connected', value);
    notifyListeners();
  }

  /// Apple Music catalog 的 storefront（两位小写国家码，缺省 `jp`）。
  String get musicAppleMusicStorefront {
    final Object? raw = getPref(
      'music_apple_music_storefront',
      defaultValue: '',
    );
    // 没选过：跟系统地区（不在可选表里就落 jp）。
    if (raw is! String || raw.trim().isEmpty) {
      return appleMusicStorefrontForCountry(
        PlatformDispatcher.instance.locale.countryCode,
      );
    }
    return normalizeAppleMusicStorefront(raw);
  }

  /// 音乐在线来源（插件音源 + 服务器）的顺序与「推荐 / 搜索里显示」开关（JSON `[{id, enabled}]`）。
  String get musicOnlineSourcesRaw =>
      prefOf<String>('music_online_sources', '');

  Future<void> setMusicOnlineSourcesRaw(String value) async {
    await setPref('music_online_sources', value);
    notifyListeners();
  }

  Future<void> setMusicAppleMusicStorefront(String storefront) async {
    await setPref(
      'music_apple_music_storefront',
      normalizeAppleMusicStorefront(storefront),
    );
    notifyListeners();
  }

  /// VGMdb 补充开关（社区镜像，无官方 API）。默认关。
  bool get musicVgmdbEnabled =>
      getPref('music_vgmdb_enabled', defaultValue: false) == true;

  Future<void> setMusicVgmdbEnabled(bool value) async {
    await setPref('music_vgmdb_enabled', value);
    notifyListeners();
  }

  /// 歌词页查词时自动暂停（设计 §6.1「查词时自动暂停可配」）。默认开。
  bool get musicLyricsLookupPause =>
      getPref('music_lyrics_lookup_pause', defaultValue: true) == true;

  Future<void> setMusicLyricsLookupPause(bool value) async {
    await setPref('music_lyrics_lookup_pause', value);
    notifyListeners();
  }

  /// 歌词非当前行清晰 / 模糊 / 隐藏（[KaraokeInactiveLines]，默认模糊）。取代存量布尔
  /// `music_lyrics_blur_inactive`（GitHub #3354 的「模糊非当前行」开关）：新键没有行时按
  /// 旧布尔读——旧版关掉模糊的用户升级后仍是「清晰」。旧键名冻结、只读不写：新键一旦
  /// 写过就以新键为准。
  KaraokeInactiveLines get musicLyricsInactiveLines {
    if (containsKey(kMusicLyricsInactiveLinesPref.name)) {
      return KaraokeInactiveLines.fromPref(get(kMusicLyricsInactiveLinesPref));
    }
    return getPref('music_lyrics_blur_inactive', defaultValue: true) == true
        ? KaraokeInactiveLines.blur
        : KaraokeInactiveLines.clear;
  }

  Future<void> setMusicLyricsInactiveLines(KaraokeInactiveLines value) async {
    await set(kMusicLyricsInactiveLinesPref, value.prefValue);
    notifyListeners();
  }

  /// 歌词主行字号倍数（规整进 [kMusicLyricsFontScaleMin]–[kMusicLyricsFontScaleMax]）。
  double get musicLyricsFontScale =>
      normalizeMusicLyricsFontScale(get(kMusicLyricsFontScalePref));

  Future<void> setMusicLyricsFontScale(double value) async {
    await set(kMusicLyricsFontScalePref, normalizeMusicLyricsFontScale(value));
    notifyListeners();
  }

  /// 歌词对齐（[KaraokeLyricsAlign]，默认靠左）。
  KaraokeLyricsAlign get musicLyricsAlign =>
      KaraokeLyricsAlign.fromPref(get(kMusicLyricsAlignPref));

  Future<void> setMusicLyricsAlign(KaraokeLyricsAlign value) async {
    await set(kMusicLyricsAlignPref, value.prefValue);
    notifyListeners();
  }

  /// 逐字高亮（有逐字时间轴时按字擦色；关 = 整行一起亮）。默认开。
  bool get musicLyricsSyllableHighlight =>
      get(kMusicLyricsSyllableHighlightPref);

  Future<void> setMusicLyricsSyllableHighlight(bool value) async {
    await set(kMusicLyricsSyllableHighlightPref, value);
    notifyListeners();
  }

  bool get musicLyricsLineSweep => get(kMusicLyricsLineSweepPref);
  Future<void> setMusicLyricsLineSweep(bool value) async {
    await set(kMusicLyricsLineSweepPref, value);
    notifyListeners();
  }

  /// 歌词显示偏好的一份快照：歌词页 / MV 页 / 卡拉 OK 页 / 设置页预览都经
  /// `KaraokeLyricsAppearance.withDisplay` 消费它，不各自读单项。
  KaraokeLyricsDisplay get musicLyricsDisplay => KaraokeLyricsDisplay(
    fontScale: musicLyricsFontScale,
    align: musicLyricsAlign,
    inactiveLines: musicLyricsInactiveLines,
    syllableHighlight: musicLyricsSyllableHighlight,
    lineLevelSweep: musicLyricsLineSweep,
    showTranslation: musicLyricsShowTranslation,
    showRomanization: musicLyricsShowRomanization,
    showRuby: musicLyricsShowRuby,
  );

  /// 歌词翻译副行（双语 / 单语，[KaraokeLyricsAppearance.showTranslation]）。默认开。
  bool get musicLyricsShowTranslation =>
      getPref('music_lyrics_show_translation', defaultValue: true) == true;

  Future<void> setMusicLyricsShowTranslation(bool value) async {
    await setPref('music_lyrics_show_translation', value);
    notifyListeners();
  }

  /// 歌词罗马音副行（[KaraokeLyricsAppearance.showRomanization]）。默认开。
  bool get musicLyricsShowRomanization =>
      getPref('music_lyrics_show_romanization', defaultValue: true) == true;

  Future<void> setMusicLyricsShowRomanization(bool value) async {
    await setPref('music_lyrics_show_romanization', value);
    notifyListeners();
  }

  /// 歌词注音（音节 ruby，[KaraokeLyricsAppearance.showRuby]）。默认开。
  bool get musicLyricsShowRuby =>
      getPref('music_lyrics_show_ruby', defaultValue: true) == true;

  Future<void> setMusicLyricsShowRuby(bool value) async {
    await setPref('music_lyrics_show_ruby', value);
    notifyListeners();
  }

  /// 桌面歌词（设计 §6.2：Android 悬浮窗 / Windows 置顶穿透窗）。默认关。
  bool get musicDesktopLyrics =>
      getPref('music_desktop_lyrics', defaultValue: false) == true;

  Future<void> setMusicDesktopLyrics(bool value) async {
    await setPref('music_desktop_lyrics', value);
    notifyListeners();
  }

  /// 锁屏 / 媒体通知副标题显示当前歌词行（设计 §6.2）。默认开。
  bool get musicLyricsMediaSession =>
      getPref('music_lyrics_media_session', defaultValue: true) == true;

  Future<void> setMusicLyricsMediaSession(bool value) async {
    await setPref('music_lyrics_media_session', value);
    notifyListeners();
  }

  /// 「听歌计入学习」（决策 D4）：关着时只有歌词页上的学习动作之后才计时。默认关。
  bool get musicListeningCountsAsStudy =>
      getPref('music_listening_counts_as_study', defaultValue: false) == true;

  Future<void> setMusicListeningCountsAsStudy(bool value) async {
    await setPref('music_listening_counts_as_study', value);
    notifyListeners();
  }

  /// 卡拉 OK 字幕页里 ASS 歌词的默认显示：`auto`（按特效检测）/ `original`（libass 原样）/
  /// `structured`（逐字歌词）。默认 `auto`（音乐 P3，设计 §6.3）。
  MusicAssRenderPreference get musicKaraokeAssRender =>
      MusicAssRenderPreference.fromPref(
        (prefOrNull<String>(
              'music_karaoke_ass_render',
              defaultValue: 'auto',
            )) ??
            'auto',
      );

  Future<void> setMusicKaraokeAssRender(MusicAssRenderPreference value) async {
    await setPref('music_karaoke_ass_render', value.prefValue);
    notifyListeners();
  }

  /// 歌词页流体背景是否动态流动（false = 静态，只渲染一次），默认 true。
  bool get musicLyricsBackdropAnimate =>
      getPref('music_lyrics_backdrop_animate', defaultValue: true) == true;

  Future<void> setMusicLyricsBackdropAnimate(bool value) async {
    await setPref('music_lyrics_backdrop_animate', value);
    notifyListeners();
  }

  /// 曲目有本机 MV（绑定的 MV 或曲目本身是 MV 视频）时，歌词页与全屏歌词动画的背景放
  /// MV 画面（静音，跟曲库音轨按偏移对齐），默认 true；false = 始终用动画背景。
  bool get musicLyricsMvBackdrop =>
      getPref('music_lyrics_mv_backdrop', defaultValue: true) == true;

  Future<void> setMusicLyricsMvBackdrop(bool value) async {
    await setPref('music_lyrics_mv_backdrop', value);
    notifyListeners();
  }

  /// 歌词页流体背景算法（`pixi` / `mesh` / `classic`），默认 `pixi`（反馈
  /// l1ERGmWxjF）。只在用户手选时落库：没有行 = 跟着出厂默认走，所以默认从 `mesh`
  /// 改成 `pixi` 后，没手选过的老用户自动切过去，手选过 `mesh` 的保持不变。
  String get musicLyricsBackdropStyle =>
      (prefOrNull<String>(
        'music_lyrics_backdrop_style',
        defaultValue: 'pixi',
      )) ??
      'pixi';

  Future<void> setMusicLyricsBackdropStyle(String value) async {
    await setPref('music_lyrics_backdrop_style', value);
    notifyListeners();
  }

  /// 库里是否存着显式选择（手选过，哪怕选的正是出厂默认）；没存 = 跟出厂默认走。
  bool get hasStoredMusicLyricsBackdropStyle =>
      containsKey('music_lyrics_backdrop_style');

  /// 「恢复默认」：删掉这一行回到「跟着出厂默认走」，而不是把此刻的默认值钉死成
  /// 显式选择（钉死后再改出厂默认就分不清「手选」与「默认」，BUG-5167）。
  Future<void> clearMusicLyricsBackdropStyle() async {
    await removePref('music_lyrics_backdrop_style');
    notifyListeners();
  }

  /// 歌词页流体背景饱和度倍数（0.5–2.0），默认 1.0。
  double get musicLyricsBackdropSaturation =>
      (prefOf<num>('music_lyrics_backdrop_saturation', 1.0)).toDouble();

  Future<void> setMusicLyricsBackdropSaturation(double value) async {
    await setPref('music_lyrics_backdrop_saturation', value);
    notifyListeners();
  }

  /// 歌词页静态铺图背景（封面 / 自选图片）的模糊强度倍数（0–2），默认 1.0。
  double get musicLyricsBackdropBlur => get(kMusicLyricsBackdropBlurPref);

  Future<void> setMusicLyricsBackdropBlur(double value) async {
    await set(kMusicLyricsBackdropBlurPref, value);
    notifyListeners();
  }

  /// 歌词页布局（`split` / `stage` / `disc`），默认 `split`。
  String get musicLyricsLayout =>
      (prefOrNull<String>('music_lyrics_layout', defaultValue: 'split')) ??
      'split';

  Future<void> setMusicLyricsLayout(String value) async {
    await setPref('music_lyrics_layout', value);
    notifyListeners();
  }

  /// 全屏歌词动画样式（`LyricVisualizerMode.prefValue`），默认 `classic`（流光）。
  String get musicVisualizerMode =>
      (prefOrNull<String>('music_visualizer_mode', defaultValue: 'classic')) ??
      'classic';

  Future<void> setMusicVisualizerMode(String value) async {
    await setPref('music_visualizer_mode', value);
    notifyListeners();
  }

  /// 每首歌随机换一个全屏歌词动画样式，默认关。
  bool get musicVisualizerRandom =>
      getPref('music_visualizer_random', defaultValue: false) == true;

  Future<void> setMusicVisualizerRandom(bool value) async {
    await setPref('music_visualizer_random', value);
    notifyListeners();
  }

  /// 打开全屏歌词动画时给还没有 AI 主题的歌自动生成（`AiFeature.musicVisualizerTheme`），默认关。
  bool get musicVisualizerAiThemeAuto =>
      getPref('music_visualizer_ai_theme_auto', defaultValue: false) == true;

  Future<void> setMusicVisualizerAiThemeAuto(bool value) async {
    await setPref('music_visualizer_ai_theme_auto', value);
    notifyListeners();
  }

  /// 全屏歌词动画字号倍数（0.6–2.0），默认 1.0。
  double get musicVisualizerFontScale =>
      (prefOf<num>('music_visualizer_font_scale', 1.0)).toDouble();

  Future<void> setMusicVisualizerFontScale(double value) async {
    await setPref('music_visualizer_font_scale', value);
    notifyListeners();
  }

  /// 全屏歌词动画强度（`LyricVisualizerIntensity.prefValue`），默认 `normal`。
  String get musicVisualizerIntensity =>
      (prefOrNull<String>(
        'music_visualizer_intensity',
        defaultValue: 'normal',
      )) ??
      'normal';

  Future<void> setMusicVisualizerIntensity(String value) async {
    await setPref('music_visualizer_intensity', value);
    notifyListeners();
  }

  /// 全屏歌词动画的副字幕内容（`LyricVisualizerSubtitleContent.prefValue`），默认 `translation`。
  String get musicVisualizerSubtitleContent =>
      (prefOrNull<String>(
        'music_visualizer_subtitle_content',
        defaultValue: 'translation',
      )) ??
      'translation';

  Future<void> setMusicVisualizerSubtitleContent(String value) async {
    await setPref('music_visualizer_subtitle_content', value);
    notifyListeners();
  }

  /// 全屏歌词动画隐藏副字幕（folia `hideTranslationSubtitle`），默认关。
  bool get musicVisualizerSubtitleHide =>
      getPref('music_visualizer_subtitle_hide', defaultValue: false) == true;

  Future<void> setMusicVisualizerSubtitleHide(bool value) async {
    await setPref('music_visualizer_subtitle_hide', value);
    notifyListeners();
  }

  /// 全屏歌词动画副字幕字号倍数（0.6–2.0），默认 1.0。
  double get musicVisualizerSubtitleFontScale =>
      (prefOf<num>('music_visualizer_subtitle_font_scale', 1.0)).toDouble();

  Future<void> setMusicVisualizerSubtitleFontScale(double value) async {
    await setPref('music_visualizer_subtitle_font_scale', value);
    notifyListeners();
  }

  /// 全屏歌词动画副字幕字体（`LyricVisualizerSubtitleFont.prefValue`），默认 `inherit`。
  String get musicVisualizerSubtitleFont =>
      (prefOrNull<String>(
        'music_visualizer_subtitle_font',
        defaultValue: 'inherit',
      )) ??
      'inherit';

  Future<void> setMusicVisualizerSubtitleFont(String value) async {
    await setPref('music_visualizer_subtitle_font', value);
    notifyListeners();
  }

  /// 全屏歌词动画的共享背景（`LyricVisualizerBackgroundEntry.id`），默认 `fluid`（歌词页背景）。
  String get musicVisualizerBackground =>
      (prefOrNull<String>(
        'music_visualizer_background',
        defaultValue: 'fluid',
      )) ??
      'fluid';

  Future<void> setMusicVisualizerBackground(String value) async {
    await setPref('music_visualizer_background', value);
    notifyListeners();
  }

  /// 各样式的可调参数：`{样式 prefValue: {参数 key: 值}}`（JSON 串）。只存用户改过的项，
  /// 读时按样式声明规整、缺的取默认。坏 JSON 当空表。
  Map<String, Map<String, Object?>> get musicVisualizerTunings {
    final Object? raw = getPref('music_visualizer_tunings', defaultValue: '');
    if (raw is! String || raw.isEmpty) {
      return const <String, Map<String, Object?>>{};
    }
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) return const <String, Map<String, Object?>>{};
      return <String, Map<String, Object?>>{
        for (final MapEntry<Object?, Object?> e in decoded.entries)
          if (e.key is String && e.value is Map)
            e.key! as String: Map<String, Object?>.from(e.value! as Map),
      };
    } on FormatException {
      return const <String, Map<String, Object?>>{};
    }
  }

  /// 改某个样式的参数；[values] 为空 = 恢复该样式默认。
  Future<void> setMusicVisualizerTuning(
    String mode,
    Map<String, Object?> values,
  ) async {
    final Map<String, Map<String, Object?>> all =
        <String, Map<String, Object?>>{...musicVisualizerTunings};
    if (values.isEmpty) {
      all.remove(mode);
    } else {
      all[mode] = values;
    }
    await setPref('music_visualizer_tunings', jsonEncode(all));
    notifyListeners();
  }

  /// ReplayGain 预放大（dB，-15…+15，设计 §7.3）。默认 0。
  double get musicReplayGainPreampDb =>
      (prefOf<num>('music_replaygain_preamp_db', 0.0)).toDouble();

  Future<void> setMusicReplayGainPreampDb(double value) async {
    await setPref('music_replaygain_preamp_db', value);
    notifyListeners();
  }

  /// 缺 ReplayGain 标签时后台用 EBU R128 测响度写曲库（设计 §7.3，不改文件）。默认开。
  bool get musicLoudnessScan =>
      getPref('music_loudness_scan', defaultValue: true) == true;

  Future<void> setMusicLoudnessScan(bool value) async {
    await setPref('music_loudness_scan', value);
    notifyListeners();
  }

  /// 独占 / bit-perfect 输出（设计 §7.4）。默认关：独占会让别的程序在播放期间没有声音。
  bool get musicExclusiveOutput =>
      getPref('music_exclusive_output', defaultValue: false) == true;

  Future<void> setMusicExclusiveOutput(bool value) async {
    await setPref('music_exclusive_output', value);
    notifyListeners();
  }

  /// 音乐输出设备（mpv `audio-device` 名，`auto` = 系统默认）。
  String get musicAudioDevice => prefOf<String>('music_audio_device', 'auto');

  Future<void> setMusicAudioDevice(String value) async {
    await setPref('music_audio_device', value);
    notifyListeners();
  }

  /// 音乐软件音量（0–100；100 = 不改样本，bit-perfect 的前提）。
  double get musicVolume => (prefOf<num>('music_volume', 100.0)).toDouble();

  Future<void> setMusicVolume(double value) async {
    await setPref('music_volume', value);
    notifyListeners();
  }

  /// 音乐播放速度（变速不变调，scaletempo2）。
  double get musicSpeed => (prefOf<num>('music_speed', 1.0)).toDouble();

  Future<void> setMusicSpeed(double value) async {
    await setPref('music_speed', value);
    notifyListeners();
  }

  /// DSD → PCM 目标采样率（Hz，176400 / 352800，设计 §7.1）。
  int get musicDsdPcmRate => prefOf<int>('music_dsd_pcm_rate', 176400);

  Future<void> setMusicDsdPcmRate(int value) async {
    await setPref('music_dsd_pcm_rate', value);
    notifyListeners();
  }

  /// 交叉淡入时长（毫秒；0 = 关，默认关，设计 §7.2）。
  int get musicCrossfadeMs => prefOf<int>('music_crossfade_ms', 0);

  Future<void> setMusicCrossfadeMs(int value) async {
    await setPref('music_crossfade_ms', value);
    notifyListeners();
  }

  /// 专辑连续曲目 / CUE 拆轨也交叉淡入（默认关：真无缝优先，设计 §7.2）。
  bool get musicCrossfadeContinuous =>
      prefOf<bool>('music_crossfade_continuous', false);

  Future<void> setMusicCrossfadeContinuous(bool value) async {
    await setPref('music_crossfade_continuous', value);
    notifyListeners();
  }

  bool get floatingLyricClickLookup =>
      prefOf<bool>('floating_lyric_click_lookup', true);

  Future<void> setFloatingLyricClickLookup(bool value) async {
    await setPref('floating_lyric_click_lookup', value);
    notifyListeners();
  }

  // TODO-370: 悬浮字幕「按钮底色透明度」+「文字透明度」自定义。两值都是 0..100 的
  // 百分比，作用于基础 ARGB 的 alpha 通道——100 = 保持各主题原有观感（默认），调小变更
  // 透明。按钮底色基色按主题（深色白/浅色黑）随明暗变，故用百分比缩放其原 alpha 保证
  // 默认 100 时与历史像素一致；文字 alpha 默认满（100）。

  static int normalizeFloatingLyricOpacity(num value) =>
      value.round().clamp(0, 100).toInt();

  int get floatingLyricButtonBgOpacity => normalizeFloatingLyricOpacity(
    prefOf<int>('floating_lyric_button_bg_opacity', 100),
  );

  Future<void> setFloatingLyricButtonBgOpacity(int value) async {
    await setPref(
      'floating_lyric_button_bg_opacity',
      normalizeFloatingLyricOpacity(value),
    );
    notifyListeners();
  }

  int get floatingLyricTextOpacity => normalizeFloatingLyricOpacity(
    prefOf<int>('floating_lyric_text_opacity', 100),
  );

  Future<void> setFloatingLyricTextOpacity(int value) async {
    await setPref(
      'floating_lyric_text_opacity',
      normalizeFloatingLyricOpacity(value),
    );
    notifyListeners();
  }

  // TODO-576: 悬浮字幕/歌词条「背景透明度」自定义（0..100 百分比），作用于条本身的
  // 背景 ARGB alpha 通道。用户反馈默认背景太不透明、挡视野，故默认下调到 70（≈背景
  // 230/220 alpha ×0.7），既明显更透又保持可读；调小更透，调大更实。
  int get floatingLyricBgOpacity => normalizeFloatingLyricOpacity(
    prefOf<int>('floating_lyric_bg_opacity', 70),
  );

  Future<void> setFloatingLyricBgOpacity(int value) async {
    await setPref(
      'floating_lyric_bg_opacity',
      normalizeFloatingLyricOpacity(value),
    );
    notifyListeners();
  }

  // TODO-708 P2: 悬浮字幕/歌词条「圆角半径」自定义（逻辑 dp）。0 = 直角；两端都按该
  // dp 值渲染背景与按钮圆角。上界 48 足够覆盖胶囊化诉求。默认 24 = M3E 大号容器圆角
  // （用户 2026-10-14：默认样式改 M3E）。
  static const int floatingLyricCornerRadiusDefault = 24;
  static const int floatingLyricCornerRadiusMax = 48;

  static int normalizeFloatingLyricCornerRadius(num value) =>
      value.round().clamp(0, floatingLyricCornerRadiusMax).toInt();

  int get floatingLyricCornerRadius => normalizeFloatingLyricCornerRadius(
    prefOf<int>(
      'floating_lyric_corner_radius',
      floatingLyricCornerRadiusDefault,
    ),
  );

  Future<void> setFloatingLyricCornerRadius(int value) async {
    await setPref(
      'floating_lyric_corner_radius',
      normalizeFloatingLyricCornerRadius(value),
    );
    notifyListeners();
  }

  // TODO-708 P2: 悬浮字幕/歌词条「宽度」自定义（逻辑 dp）。0 = 平台原生默认宽度
  // （Android 撑满屏宽 MATCH_PARENT / Windows 720dip 起始宽 + 可拖拽），默认不改动时
  // 视觉与历史一致；>0 时两端都按该 dp 值设窗口宽（居中）。范围 200..1200 覆盖窄条到
  // 宽横幅。
  static const int floatingLyricWidthDefault = 0;
  static const int floatingLyricWidthMin = 200;
  static const int floatingLyricWidthMax = 1200;

  /// 归一悬浮窗宽度：0 保持为「自动/平台默认」哨兵，其余夹到 [min, max]。
  static int normalizeFloatingLyricWidth(num value) {
    final int rounded = value.round();
    if (rounded <= 0) return 0;
    return rounded.clamp(floatingLyricWidthMin, floatingLyricWidthMax).toInt();
  }

  int get floatingLyricWidth => normalizeFloatingLyricWidth(
    prefOf<int>('floating_lyric_width', floatingLyricWidthDefault),
  );

  Future<void> setFloatingLyricWidth(int value) async {
    await setPref('floating_lyric_width', normalizeFloatingLyricWidth(value));
    notifyListeners();
  }

  // TODO-708 P4: 悬浮字幕/歌词条「上下文行数」——在当前行上下各显示 N 行前后文
  // （对称单值）。0 = 只当前行 = 今天的单行观感（默认），确保默认不改动时逐字节一致；
  // 1..3 时 Dart 端组装多行文本推给原生渲染（路线 A）。上界 3 足够铺满一小条上下文而
  // 不喧宾夺主；per-Profile 自动快照（不加排除集）。
  static const int floatingLyricContextLinesDefault = 0;
  static const int floatingLyricContextLinesMax = 3;

  static int normalizeFloatingLyricContextLines(num value) =>
      value.round().clamp(0, floatingLyricContextLinesMax).toInt();

  int get floatingLyricContextLines => normalizeFloatingLyricContextLines(
    prefOf<int>(
      'floating_lyric_context_lines',
      floatingLyricContextLinesDefault,
    ),
  );

  Future<void> setFloatingLyricContextLines(int value) async {
    await setPref(
      'floating_lyric_context_lines',
      normalizeFloatingLyricContextLines(value),
    );
    notifyListeners();
  }

  // 悬浮字幕「同时显示句数」（取代上面的对称上下文 N）。1..15 = 固定显示这么多句，
  // 当前句居中（偶数时下文多一句，与歌词模式「往下看」的阅读方向一致）；0 = 自动：
  // 前后各送 12 句（`floatingLyricVisibleSpan`），原生窗把当前句滚到视口中央、超出
  // 窗高的裁掉——拖高窗口就看到更多句（Windows）。新键没写过、旧 N 键**显式写过**
  // （含显式 0）时按 2N+1 换算（0 → 1 句），改过这项的老用户观感不变；两个键都没写
  // 过就用默认 3 句。偏好默认值从不落库，所以从没动过这项的老用户也会从 1 句变成
  // 3 句（圆角同理从 0 变 24）——所有者 2026-10-15 拍板接受这一变化，不另做老用户判别。
  static const int floatingLyricVisibleLinesAuto = 0;
  static const int floatingLyricVisibleLinesDefault = 3;
  static const int floatingLyricVisibleLinesMax = 15;

  static int normalizeFloatingLyricVisibleLines(num value) =>
      value.round().clamp(0, floatingLyricVisibleLinesMax).toInt();

  int get floatingLyricVisibleLines {
    final Object? stored = getPref('floating_lyric_visible_lines');
    if (stored is num) return normalizeFloatingLyricVisibleLines(stored);
    final Object? legacy = getPref('floating_lyric_context_lines');
    if (legacy is num) {
      return normalizeFloatingLyricVisibleLines(
        normalizeFloatingLyricContextLines(legacy) * 2 + 1,
      );
    }
    return floatingLyricVisibleLinesDefault;
  }

  Future<void> setFloatingLyricVisibleLines(int value) async {
    await setPref(
      'floating_lyric_visible_lines',
      normalizeFloatingLyricVisibleLines(value),
    );
    notifyListeners();
  }

  // 悬浮字幕排版（Windows 原生窗 DirectWrite；Android TextView 只吃其中能表达的
  // 几项）。字段与 galgame hook 台词浮窗同一套原生 Style，取值区间也与之对齐。
  static const double floatingLyricLineHeightDefault = 1.25;
  static const double floatingLyricLineHeightMin = 0.8;
  static const double floatingLyricLineHeightMax = 2.0;
  static const double floatingLyricLetterSpacingMin = -2.0;
  static const double floatingLyricLetterSpacingMax = 12.0;
  static const double floatingLyricOutlineWidthMax = 6.0;
  static const int floatingLyricTextPaddingDefault = 16;
  static const int floatingLyricTextPaddingMax = 60;
  static const int floatingLyricContextOpacityDefault = 55;

  /// 竖排（Windows 原生窗：字从上往下、行从右往左，与竖排歌词同向）。默认横排。
  bool get floatingLyricVertical {
    final Object? stored = getPref('floating_lyric_vertical');
    return stored is bool && stored;
  }

  Future<void> setFloatingLyricVertical(bool value) async {
    await setPref('floating_lyric_vertical', value);
    notifyListeners();
  }

  bool get floatingLyricBold {
    final Object? stored = getPref('floating_lyric_bold');
    return stored is bool ? stored : true;
  }

  Future<void> setFloatingLyricBold(bool value) async {
    await setPref('floating_lyric_bold', value);
    notifyListeners();
  }

  double get floatingLyricLineHeight {
    final Object? stored = getPref('floating_lyric_line_height');
    final double value = stored is num
        ? stored.toDouble()
        : floatingLyricLineHeightDefault;
    return value.clamp(floatingLyricLineHeightMin, floatingLyricLineHeightMax);
  }

  Future<void> setFloatingLyricLineHeight(double value) async {
    await setPref(
      'floating_lyric_line_height',
      value.clamp(floatingLyricLineHeightMin, floatingLyricLineHeightMax),
    );
    notifyListeners();
  }

  double get floatingLyricLetterSpacing {
    final Object? stored = getPref('floating_lyric_letter_spacing');
    final double value = stored is num ? stored.toDouble() : 0.0;
    return value.clamp(
      floatingLyricLetterSpacingMin,
      floatingLyricLetterSpacingMax,
    );
  }

  Future<void> setFloatingLyricLetterSpacing(double value) async {
    await setPref(
      'floating_lyric_letter_spacing',
      value.clamp(floatingLyricLetterSpacingMin, floatingLyricLetterSpacingMax),
    );
    notifyListeners();
  }

  /// 描边宽（逻辑 px）。默认 0：M3E 卡片底上的字不需要描边；底板调透明后
  /// 想要桌面歌词式描边再打开。
  double get floatingLyricOutlineWidth {
    final Object? stored = getPref('floating_lyric_outline_width');
    final double value = stored is num ? stored.toDouble() : 0.0;
    return value.clamp(0.0, floatingLyricOutlineWidthMax);
  }

  Future<void> setFloatingLyricOutlineWidth(double value) async {
    await setPref(
      'floating_lyric_outline_width',
      value.clamp(0.0, floatingLyricOutlineWidthMax),
    );
    notifyListeners();
  }

  /// 水平对齐：0 = 居中（默认），1 = 左对齐。
  int get floatingLyricTextAlignment {
    final Object? stored = getPref('floating_lyric_text_alignment');
    return stored is num && stored.round() == 1 ? 1 : 0;
  }

  Future<void> setFloatingLyricTextAlignment(int value) async {
    await setPref('floating_lyric_text_alignment', value == 1 ? 1 : 0);
    notifyListeners();
  }

  int get floatingLyricTextPadding {
    final Object? stored = getPref('floating_lyric_text_padding');
    final int value = stored is num
        ? stored.round()
        : floatingLyricTextPaddingDefault;
    return value.clamp(0, floatingLyricTextPaddingMax);
  }

  Future<void> setFloatingLyricTextPadding(int value) async {
    await setPref(
      'floating_lyric_text_padding',
      value.clamp(0, floatingLyricTextPaddingMax),
    );
    notifyListeners();
  }

  /// 多行时非当前句的不透明度（0..100，相对文字色）。
  int get floatingLyricContextOpacity {
    final Object? stored = getPref('floating_lyric_context_opacity');
    return normalizeFloatingLyricOpacity(
      stored is num ? stored : floatingLyricContextOpacityDefault,
    );
  }

  Future<void> setFloatingLyricContextOpacity(int value) async {
    await setPref(
      'floating_lyric_context_opacity',
      normalizeFloatingLyricOpacity(value),
    );
    notifyListeners();
  }

  /// 悬浮字幕四色（ARGB）。键缺省或存 [floatingLyricColorFollowTheme] = 跟随主题
  /// （M3E 配对色，见 `floating_lyric_style.dart`）；其余值 = 用户自选色。
  ///
  /// 哨兵取 -1 而不是 0：ARGB 经 `Color.toARGB32()` 恒落在 0..0xFFFFFFFF，-1 永远
  /// 不会与合法颜色撞值；0 是合法的「完全透明黑」（描边色开了 alpha 通道，用户
  /// 真能选到它），若拿 0 当哨兵，选完全透明会被误判成跟随主题。
  static const int floatingLyricColorFollowTheme = -1;

  int floatingLyricColor(FloatingLyricColorRole role) {
    final Object? stored = getPref(role.prefKey);
    return stored is num ? stored.toInt() : floatingLyricColorFollowTheme;
  }

  Future<void> setFloatingLyricColor(
    FloatingLyricColorRole role,
    int argb,
  ) async {
    await setPref(role.prefKey, argb);
    notifyListeners();
  }

  /// Windows 悬浮字幕窗口矩形（物理 px JSON，`{left,top,width,height}`）；空 =
  /// 平台默认位置。用户拖动 / 拖角缩放后由原生 `windowRectChanged` 回写。
  String get floatingLyricWindowRect {
    final Object? stored = getPref(kFloatingLyricWindowRectPrefKey);
    return stored is String ? stored : '';
  }

  Future<void> setFloatingLyricWindowRect(String json) async {
    await setPref(kFloatingLyricWindowRectPrefKey, json);
  }

  // ── update preferences ───────────────────────────────────────────────

  /// P2P（torrent）传输的代理档位：`direct`（**默认**，直连）/ `proxy`
  /// （peer/tracker/DNS 全代理，可能降速，且不少代理服务商禁止 BT 流量：
  /// 限速/警告/封号）/ `mixed`（tracker 经代理、DHT 与 peer 直连——节点获取
  /// 范围最大，但真实 IP 暴露给 DHT/peer/tracker，只是连通性工具）。
  /// 只对内置引擎生效（外接 qBittorrent 自管）。
  ///
  /// 三态键未写过时沿用旧布尔开关 `network_proxy_p2p_enabled`（冻结，
  /// PR#1051 引入）的语义：true → 全代理。
  String get p2pProxyMode {
    final String raw = prefOf<String>('network_proxy_p2p_mode', '');
    if (raw == 'direct' || raw == 'proxy' || raw == 'mixed') return raw;
    final bool legacyEnabled = prefOf<bool>('network_proxy_p2p_enabled', false);
    return legacyEnabled ? 'proxy' : 'direct';
  }

  Future<void> setP2pProxyMode(String mode) async {
    assert(mode == 'direct' || mode == 'proxy' || mode == 'mixed');
    await setPref('network_proxy_p2p_mode', mode);
    // 写穿旧布尔键：降级回老版本后语义一致（mixed 按「开」处理）。
    await setPref('network_proxy_p2p_enabled', mode != 'direct');
    notifyListeners();
  }

  /// 全局公网出口模式：auto = 环境/系统代理自动探测；direct = 强制直连；
  /// manual = 使用 [updateCustomProxy]。旧安装没有本键时，已有手填地址自动沿用
  /// manual，否则沿用历史 auto 语义。
  String get networkProxyMode {
    final String? stored = prefOrNull<String>('network_proxy_mode');
    if (stored == kProxyModeAuto ||
        stored == kProxyModeDirect ||
        stored == kProxyModeManual) {
      return stored!;
    }
    // 迁移判据是「这个存量地址归一得出来吗」，不是「非空吗」。设置页对非法地址只
    // 弹 SnackBar 但仍存原串，非空判据会把这类值推成 manual，而 manual 归一失败
    // 时硬走 DIRECT —— 存量用户升级即断网。只有「显式选了 manual」才该 fail-closed。
    return normalizeUserProxyHostPort(updateCustomProxy) == null
        ? kProxyModeAuto
        : kProxyModeManual;
  }

  Future<void> setNetworkProxyMode(String value) async {
    final String normalized =
        value == kProxyModeDirect || value == kProxyModeManual
        ? value
        : kProxyModeAuto;
    await setPref('network_proxy_mode', normalized);
    notifyListeners();
  }

  /// 是否允许 GitHub 下载（更新、词典、字体、着色器、Mihon 扩展仓库）在直连失败后
  /// 走第三方加速镜像（ghproxy 等，`kGitHubMirrorPrefixes`）。默认开；关掉后只剩
  /// GitHub 直连与 jsDelivr——给安全软件拦截代理域名、或不愿请求经第三方代理的用户。
  bool get gitHubMirrorsEnabled =>
      prefOf<bool>('network_github_mirrors_enabled', true);

  Future<void> setGitHubMirrorsEnabled(bool value) async {
    await setPref('network_github_mirrors_enabled', value);
    notifyListeners();
  }

  String get networkProxyUsername =>
      prefOf<String>('network_proxy_username', '');

  Future<void> setNetworkProxyUsername(String value) async {
    await setPref('network_proxy_username', value);
    notifyListeners();
  }

  String get networkProxyPassword =>
      prefOf<String>('network_proxy_password', '');

  Future<void> setNetworkProxyPassword(String value) async {
    await setPref('network_proxy_password', value);
    notifyListeners();
  }

  bool get updateNeverRemind => prefOf<bool>('update_never_remind', false);

  Future<void> setUpdateNeverRemind(bool value) async {
    await setPref('update_never_remind', value);
    notifyListeners();
  }

  bool get updateAutoInstall => prefOf<bool>('update_auto_install', false);

  Future<void> setUpdateAutoInstall(bool value) async {
    await setPref('update_auto_install', value);
    notifyListeners();
  }

  bool get updateBetaChannel => prefOf<bool>('update_beta_channel', false);

  Future<void> setUpdateBetaChannel(bool value) async {
    await setPref('update_beta_channel', value);
    notifyListeners();
  }

  bool get updateDebugChannel => prefOf<bool>('update_debug_channel', false);

  Future<void> setUpdateDebugChannel(bool value) async {
    await setPref('update_debug_channel', value);
    notifyListeners();
  }

  /// 「本版新内容」基线：本机最近一次看过的版本串（空串 = 还没定基线）。
  String get whatsNewSeenVersion =>
      prefOf<String>(kWhatsNewSeenVersionPrefKey, '');

  /// 与 [whatsNewSeenVersion] 配对的 release sequence（0 = 未知）。
  int get whatsNewSeenSeq => prefOf<int>(kWhatsNewSeenSeqPrefKey, 0);

  Future<void> setWhatsNewSeen({
    required String version,
    required int seq,
  }) async {
    await setPref(kWhatsNewSeenVersionPrefKey, version);
    await setPref(kWhatsNewSeenSeqPrefKey, seq);
  }

  /// 首页「本版新内容」卡片在哪个版本上被关掉（空串 = 没关过）。
  String get whatsNewCardDismissedVersion =>
      prefOf<String>(kWhatsNewCardDismissedVersionPrefKey, '');

  Future<void> setWhatsNewCardDismissedVersion(String version) =>
      setPref(kWhatsNewCardDismissedVersionPrefKey, version);

  /// 用户手填的「自定义更新代理」（`host:port`，空串=未设）。fake-ip/TUN 模式下系统
  /// 代理只写注册表、Dart HttpClient 读不到时的兜底入口（TODO-871/862）：非空时检查/下载
  /// 直接走它，优先于 env/GUI 系统代理。空串=清除（回退默认 env>GUI>DIRECT 逻辑）。
  String get updateCustomProxy => prefOf<String>('update_custom_proxy', '');

  Future<void> setUpdateCustomProxy(String value) async {
    await setPref('update_custom_proxy', value);
    notifyListeners();
  }

  /// 更新资产首选下载源。auto = 既有智能顺序；r2 / github / proxy:<prefix>
  /// 只改变首选顺序，失败时仍保留完整回退链。
  String get updateDownloadSource =>
      prefOf<String>('update_download_source', 'auto');

  Future<void> setUpdateDownloadSource(String value) async {
    await setPref('update_download_source', value);
    notifyListeners();
  }

  /// 外部 mokuro CLI 可执行路径（漫画 OCR 后备；空串=未设）。内置 ONNX 引擎在本平台不可用
  /// 或用户偏好外部工具时，OCR 导入向导据此调用系统 mokuro（见 [ExternalMokuroRunner]）。
  /// 空串=未指定，运行时退回 `FUSHI_MOKURO` 环境变量 / PATH 探测。
  String get mangaExternalMokuroPath =>
      prefOf<String>('manga_external_mokuro_path', '');

  Future<void> setMangaExternalMokuroPath(String value) async {
    await setPref('manga_external_mokuro_path', value);
    notifyListeners();
  }

  /// 0 自动；桌面可手动选择跨书 OCR 任务数。存储只按硬顶截断，本机实际上限
  /// （按核数推导）由 `resolveMangaOcrJobConcurrency` 在排队时再收。偏好已是设备本地
  /// （`device_capability_pref_keys.dart`），但旧版本的备份 / Profile 快照里可能还带着
  /// 别的机器的值，所以照旧不在这里按本机核数截掉。
  int get mangaOcrParallelTasks => (prefOf<int>(
    'manga_ocr_parallel_tasks',
    0,
  )).clamp(0, kMangaOcrMaxSelectableTasks);

  Future<void> setMangaOcrParallelTasks(int value) async {
    await setPref(
      'manga_ocr_parallel_tasks',
      value.clamp(0, kMangaOcrMaxSelectableTasks),
    );
    notifyListeners();
  }

  /// 「OCR 忽略振假名」（反馈 ZBJTgLuPIb）：本机逐列 CTC 识别前裁掉贴在正文旁的
  /// 注音带。默认关：裁剪是按墨迹投影判的，对没有注音的页是空操作，但它改变
  /// 识别结果与缓存目录，由用户在注音密集的作品上自己打开。
  bool get mangaOcrIgnoreFurigana =>
      prefOf<bool>('manga_ocr_ignore_furigana', false);

  Future<void> setMangaOcrIgnoreFurigana(bool value) async {
    await setPref('manga_ocr_ignore_furigana', value);
    notifyListeners();
  }

  /// 本机 OCR 模型 key。经典 manga-ocr（`'manga_ocr'`）与 Baberu（`'baberu'`）
  /// 已于 2026-10 删除：存着它们的旧偏好由 [MangaOcrLocalModel.fromKey] 统一映射到
  /// 默认模型，偏好键与存量值都不改写。
  String get mangaOcrLocalModel =>
      prefOf<String>('manga_ocr_local_model', kDefaultMangaOcrLocalModel.key);

  Future<void> setMangaOcrLocalModel(String value) async {
    await setPref('manga_ocr_local_model', value);
    notifyListeners();
  }

  /// OCR 的大模型纠错档位（`MangaAiOcrMode.storageKey`）：`off` /
  /// `low_confidence`（只重读没把握的块）/ `all`（全部块），漫画与视频图形字幕
  /// 共用。用哪家模型走「设置 › 模型 › LLM」的功能指派 `AiFeature.mangaOcr`。
  /// 设备本地：这是「上传裁图并按量计费」的开关，不能随同步漂到别的设备上。
  ///
  /// 空串 = 用户还没选过：默认意图是 `low_confidence`（2026-10-13 用户拍板），但
  /// 第一次真要发送时先确认一次（`ensureMangaAiOcrDefaultDecided`），确认前按
  /// `off` 处理、不发任何请求。
  String get mangaOcrAiMode => prefOf<String>('manga_ocr_ai_mode', '');

  Future<void> setMangaOcrAiMode(String value) async {
    await setPref('manga_ocr_ai_mode', value);
    notifyListeners();
  }

  /// 引擎选「Fushi 互联服务端」时点名服务端跑的模型（`MangaOcrLocalModel.key`）；
  /// 空串 = 服务端自己当前的选择。
  String get mangaOcrPairedHostModel =>
      prefOf<String>('manga_ocr_paired_host_model', '');

  Future<void> setMangaOcrPairedHostModel(String value) async {
    await setPref('manga_ocr_paired_host_model', value);
    notifyListeners();
  }

  /// PC 漫画整卷 OCR 默认引擎。稳定字符串而非 enum index，避免重排枚举破坏偏好。
  /// `auto` 的解析顺序由漫画模块统一控制，且永不自动跨到 Google Lens。
  ///
  /// 出厂默认是 `local_onnx`（本机逐列 CTC 模型，2026-10-21 用户拍板从
  /// `google_lens` 改回）：离线、不上传页图；模型未下载时走「没有引擎」提示与
  /// 下载入口。选 Lens 的用户仍过 [ensureGoogleLensDisclosure] 的逐设备同意弹窗。
  String get mangaOcrEnginePreference => prefOf<String>(
    'manga_ocr_engine_preference',
    kDefaultMangaOcrEnginePreference.key,
  );

  Future<void> setMangaOcrEnginePreference(String value) async {
    await setPref('manga_ocr_engine_preference', value);
    notifyListeners();
  }

  /// Google Lens 整卷 OCR 的识别语言（本地书/无源语言时的兜底）。在线阅读的
  /// Lens OCR 优先用源自身声明的语言，本偏好只在源语言未知时回退。存主子标签
  /// （`ja`/`en`/`zh`…），进请求前统一过 normalizeLensLanguage。
  String get mangaOcrLensLanguage =>
      prefOf<String>('manga_ocr_lens_language', 'ja');

  Future<void> setMangaOcrLensLanguage(String value) async {
    await setPref('manga_ocr_lens_language', value);
    notifyListeners();
  }

  /// 有声书设备端转录上次选的语音语言（`AsrLanguage.tag`：`ja` / `en`）。
  /// 只是转录弹层的记忆值；不认识的标签由弹层自己回退日语。
  String get asrTranscribeLanguage =>
      prefOf<String>('asr_transcribe_language', 'ja');

  Future<void> setAsrTranscribeLanguage(String value) async {
    await setPref('asr_transcribe_language', value);
    notifyListeners();
  }

  /// 总开关：没有字幕的有声书下载完成后是否自动转录入库（默认开）。关 = 一律
  /// 不自动转录（不下语音模型、不跑长时间推理），带不带正文都停在「缺字幕」。
  bool get audiobookAutoTranscribe =>
      prefOf<bool>('audiobook_auto_transcribe', true);

  Future<void> setAudiobookAutoTranscribe({required bool value}) async {
    await setPref('audiobook_auto_transcribe', value);
    notifyListeners();
  }

  /// 子开关：下载里没有正文（EPUB / 文本）时也转录成独立字幕书（默认关：没有
  /// 正文时字幕书质量差，正常流程是有 EPUB 后搭配转录对齐）。只在总开关
  /// [audiobookAutoTranscribe] 开时生效。
  bool get audiobookAutoTranscribeWithoutText =>
      prefOf<bool>('audiobook_auto_transcribe_without_text', false);

  Future<void> setAudiobookAutoTranscribeWithoutText({
    required bool value,
  }) async {
    await setPref('audiobook_auto_transcribe_without_text', value);
    notifyListeners();
  }

  /// 子开关：书架「导入文件夹」/ 本地来源扫描时，书配上了有声书音频但找不到字幕，
  /// 就把音频排进转录队列、转完对齐到这本书（默认关：一本书几个小时的推理，要用户
  /// 明确要）。只在总开关 [audiobookAutoTranscribe] 开时生效。设备本地：本机有没有
  /// 算力跑转录是这台设备的事（见 `SyncRepository.deviceLocalPrefKeys`）。
  static const String audiobookFolderImportTranscribeKey =
      'audiobook_folder_import_transcribe';

  bool get audiobookFolderImportTranscribe =>
      prefOf<bool>(audiobookFolderImportTranscribeKey, false);

  Future<void> setAudiobookFolderImportTranscribe({required bool value}) async {
    await setPref(audiobookFolderImportTranscribeKey, value);
    notifyListeners();
  }

  String get mangaSpreadPreference =>
      prefOf<String>('manga_spread_preference', 'auto');

  Future<void> setMangaSpreadPreference(String value) async {
    await setPref('manga_spread_preference', value);
    notifyListeners();
  }

  String get mangaReadingDirection =>
      prefOf<String>('manga_reading_direction', 'rtl');

  Future<void> setMangaReadingDirection(String value) async {
    await setPref('manga_reading_direction', value);
    notifyListeners();
  }

  /// 在线漫画封面磁盘缓存的保留天数（BUG-2450，默认 180）。
  int get mangaCoverCacheMaxAgeDays {
    final int days = prefOf<int>(
      'manga_cover_cache_max_age_days',
      kMangaCoverCacheDefaultMaxAgeDays,
    );
    return days.clamp(kMangaCoverCacheMinDays, kMangaCoverCacheMaxDays);
  }

  Future<void> setMangaCoverCacheMaxAgeDays(int value) async {
    await setPref(
      'manga_cover_cache_max_age_days',
      value.clamp(kMangaCoverCacheMinDays, kMangaCoverCacheMaxDays),
    );
    notifyListeners();
  }

  int get mangaZoomPercent =>
      normalizeStoredMangaZoomPercent(prefOf<int>('manga_zoom_percent', 100));

  Future<void> setMangaZoomPercent(int value) async {
    await setPref(
      'manga_zoom_percent',
      value.clamp(kMangaZoomMinPercent, kMangaZoomMaxPercent),
    );
    notifyListeners();
  }

  /// 滚轮/捏合缩放灵敏度倍率（百分比，100 = 基准）。
  int get mangaZoomSensitivity =>
      prefOf<int>('manga_zoom_sensitivity', kMangaZoomSensitivityDefault);

  Future<void> setMangaZoomSensitivity(int value) async {
    await setPref(
      'manga_zoom_sensitivity',
      value.clamp(kMangaZoomSensitivityMin, kMangaZoomSensitivityMax),
    );
    notifyListeners();
  }

  /// 翻页动画样式（[PageTurnAnimation.key]：`none` / `slide` / `cover` / `fade`）。
  ///
  /// 这是漫画阅读器翻页动画的**唯一真相源**；
  /// [MangaReaderPreferences.animateTransitions] 只是它的只读投影（见
  /// [mangaReaderPreferences]），为旧数据 / 备份 / Profile 兼容保留。键从未写过时
  /// （早于本键的安装 / 只恢复了 JSON 的备份）按旧 JSON 里的 `animateTransitions`
  /// 迁移：显式关过过渡 = `none`，其余回落默认 `slide`。落盘值不认识时同样回落
  /// `slide`，读出值恒为合法 key。
  String get mangaPageAnimation {
    final Object? stored = getPref('manga_page_animation');
    if (stored is String) return mangaPageAnimationFromKey(stored).key;
    return _legacyMangaAnimateTransitions() == false
        ? PageTurnAnimation.none.key
        : kMangaPageAnimationDefault.key;
  }

  Future<void> setMangaPageAnimation(String value) async {
    await setPref('manga_page_animation', mangaPageAnimationFromKey(value).key);
    notifyListeners();
  }

  /// 旧 `manga_reader_preferences` JSON 里的 `animateTransitions`（没有 / 解析
  /// 失败 = null）。
  bool? _legacyMangaAnimateTransitions() {
    final Object? raw = getPref('manga_reader_preferences');
    if (raw is! String || raw.isEmpty) return null;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map && decoded['animateTransitions'] is bool) {
        return decoded['animateTransitions'] as bool;
      }
    } on FormatException {
      // 坏 JSON 等价于没有旧值。
    }
    return null;
  }

  /// 翻页动画速度（[PageTurnAnimationSpeed.key]，默认 `normal`）。
  String get mangaPageAnimationSpeed => PageTurnAnimationSpeed.fromKey(
    prefOrNull<String>('manga_page_animation_speed'),
  ).key;

  Future<void> setMangaPageAnimationSpeed(String value) async {
    await setPref(
      'manga_page_animation_speed',
      PageTurnAnimationSpeed.fromKey(value).key,
    );
    notifyListeners();
  }

  /// 单 / 双页模式滑动翻页「拖动跟手」（默认开）。
  bool get mangaPageTurnFollowDrag => prefOf<bool>(
    'manga_page_turn_follow_drag',
    kMangaPageTurnFollowDragDefault,
  );

  Future<void> setMangaPageTurnFollowDrag(bool value) async {
    await setPref('manga_page_turn_follow_drag', value);
    notifyListeners();
  }

  /// 漫画滑动翻页灵敏度（R721ZgWVSB，值越大越灵敏，默认 1.0）。读写都夹回值域。
  double get mangaSwipePageTurnSensitivity =>
      normalizeMangaSwipePageTurnSensitivity(
        prefOrNull<num>(kMangaSwipePageTurnSensitivityKey),
      );

  Future<void> setMangaSwipePageTurnSensitivity(double value) async {
    await setPref(
      kMangaSwipePageTurnSensitivityKey,
      normalizeMangaSwipePageTurnSensitivity(value),
    );
    notifyListeners();
  }

  /// 漫画「反转方向键翻页」（默认关）：键盘裸 ← / → 在按跨页方向校正后的结果上整体
  /// 左右对调。与小说的 `reverse_arrow_page_turn` 分开各一个（维护者 2026-11-23 拍板，
  /// 反馈 uz_2m0E_Eu ④），手柄 D-pad 不受影响。
  bool get mangaReverseArrowPageTurn =>
      prefOf<bool>('manga_reverse_arrow_page_turn', false);

  Future<void> setMangaReverseArrowPageTurn(bool value) async {
    await setPref('manga_reverse_arrow_page_turn', value);
    notifyListeners();
  }

  /// 音量键翻页（漫画阅读器）。默认开：与 EPUB 阅读器的音量键翻页一致。
  bool get mangaVolumeKeyPaging =>
      prefOf<bool>('manga_volume_key_paging', true);

  Future<void> setMangaVolumeKeyPaging(bool value) async {
    await setPref('manga_volume_key_paging', value);
    notifyListeners();
  }

  /// 漫画阅读器顶栏是否悬浮（默认开，与 EPUB 阅读器「点空白隐藏控制栏」同默认）。
  /// 悬浮 = 顶栏不占布局、默认收起、点页面中央 / 顶边悬停唤出并自动收起；
  /// 关 = 顶栏常驻并占 48px 布局高，页图在它下方排布。
  /// 网页漫画：章末二维码广告页剔除（`lib/src/media/manga/web/`）。默认开。
  bool get webComicAdFilter => prefOf<bool>('web_comic_ad_filter', true);

  Future<void> setWebComicAdFilter(bool value) async {
    await setPref('web_comic_ad_filter', value);
    notifyListeners();
  }

  /// app 内浏览器的站点书签（JSON 数组，见 `web_browser_sites.dart`）。空串 =
  /// 从没改过，用预置站点。
  String get webBrowserSitesJson => prefOf<String>('web_browser_sites', '');

  Future<void> setWebBrowserSitesJson(String value) async {
    await setPref('web_browser_sites', value);
    notifyListeners();
  }

  /// 最近打开的设置一级分类（JSON 字符串数组，最近的在前；见
  /// `settings_recent_destinations.dart`）。空串 = 还没打开过。
  String get settingsRecentDestinationsJson =>
      prefOf<String>('settings_recent_destinations', '');

  Future<void> setSettingsRecentDestinationsJson(String value) =>
      setPref('settings_recent_destinations', value);

  bool get mangaChromeFloating => prefOf<bool>('manga_chrome_floating', true);

  /// 漫画阅读器工具栏按钮布局（宽窗）。持久化键 `manga_control_layout`，空 / 坏值
  /// 回出厂布局（与布局化之前的固定排布视觉等价）。
  MangaControlLayout get mangaControlLayout =>
      MangaControlLayout.decode(prefOf<String>('manga_control_layout', ''));

  Future<void> setMangaControlLayout(MangaControlLayout layout) async {
    await setPref('manga_control_layout', layout.encode());
    notifyListeners();
  }

  /// 漫画阅读器窄窗（手机竖屏）按钮布局。持久化键 `manga_control_layout_compact`；
  /// 没存过窄窗布局但存过宽窗布局时沿用宽窗那份（与小说阅读器同一口径）。
  MangaControlLayout get mangaCompactControlLayout {
    final String compact = prefOf<String>('manga_control_layout_compact', '');
    if (compact.trim().isNotEmpty) {
      return MangaControlLayout.decode(
        compact,
        fallback: MangaControlLayout.compactDefaults,
      );
    }
    final String wide = prefOf<String>('manga_control_layout', '');
    if (wide.trim().isNotEmpty) return MangaControlLayout.decode(wide);
    return MangaControlLayout.compactDefaults;
  }

  Future<void> setMangaCompactControlLayout(MangaControlLayout layout) async {
    await setPref('manga_control_layout_compact', layout.encode());
    notifyListeners();
  }

  Future<void> setMangaChromeFloating(bool value) async {
    await setPref('manga_chrome_floating', value);
    notifyListeners();
  }

  /// 点击页面左右边缘翻页。默认开：触屏此前完全没有点击翻页手段。
  bool get mangaTapZonePaging => prefOf<bool>('manga_tap_zone_paging', true);

  Future<void> setMangaTapZonePaging(bool value) async {
    await setPref('manga_tap_zone_paging', value);
    notifyListeners();
  }

  /// 「后台自动更新扩展」开关（漫画与视频扩展共用，默认关）。
  bool get mihonExtensionAutoUpdate =>
      getPref(kMihonExtensionAutoUpdatePref, defaultValue: false) as bool;

  Future<void> setMihonExtensionAutoUpdate(bool value) async {
    await setPref(kMihonExtensionAutoUpdatePref, value);
  }

  bool get mangaPanelNavigation =>
      prefOf<bool>('manga_panel_navigation', kMangaPanelNavigationDefault);

  Future<void> setMangaPanelNavigation(bool value) async {
    await setPref('manga_panel_navigation', value);
    notifyListeners();
  }

  /// 一键制卡的卡图默认裁到所在分镜（只在分镜模型可用且非条漫时生效）。
  bool get mangaMiningCropToPanel => prefOf<bool>(
    'manga_mining_crop_to_panel',
    kMangaMiningCropToPanelDefault,
  );

  Future<void> setMangaMiningCropToPanel(bool value) async {
    await setPref('manga_mining_crop_to_panel', value);
    notifyListeners();
  }

  /// 漫画制卡例句截取范围（`MangaMiningSentenceScope.key`）。
  String get mangaMiningSentenceScope => prefOf<String>(
    'manga_mining_sentence_scope',
    kMangaMiningSentenceScopeDefault,
  );

  Future<void> setMangaMiningSentenceScope(String value) async {
    await setPref('manga_mining_sentence_scope', value);
    notifyListeners();
  }

  Future<void> setMangaPanelNavigationEnabled(bool value) =>
      setMangaPanelNavigation(value);

  /// 点击翻页的热区布局（[MangaTapZoneLayout] 的字符串键）。默认 `left_right`
  /// = 旧行为（左右各一条 25% 竖条）。只在 [mangaTapZonePaging] 开启时有意义。
  String get mangaTapZoneLayout =>
      prefOf<String>('manga_tap_zone_layout', kMangaTapZoneLayoutDefault);

  Future<void> setMangaTapZoneLayout(String value) async {
    await setPref('manga_tap_zone_layout', value);
    notifyListeners();
  }

  /// 漫画阅读器底色（[MangaBackground] 的字符串键）。默认 `black` = 旧行为。
  String get mangaBackground =>
      prefOf<String>('manga_background', kMangaBackgroundDefault);

  Future<void> setMangaBackground(String value) async {
    await setPref('manga_background', value);
    notifyListeners();
  }

  /// 双页模式的跨页偏移：1 = 封面独占单页后再两两配对（日漫惯例，旧行为）；
  /// 0 = 从第一页起就配对。扫描来源不同，封面算不算「第 0 页」并不统一，选错会让
  /// 整卷左右页全反。
  int get mangaSpreadOffset =>
      prefOf<int>('manga_spread_offset', kMangaSpreadOffsetDefault);

  Future<void> setMangaSpreadOffset(int value) async {
    await setPref('manga_spread_offset', value);
    notifyListeners();
  }

  /// Existing individual keys stay authoritative for shared legacy controls.
  /// This prevents an older settings surface from being shadowed by JSON.
  MangaReaderPreferences get mangaReaderPreferences {
    Map<String, Object?> values = <String, Object?>{};
    final Object? raw = getPref('manga_reader_preferences');
    if (raw is String && raw.isNotEmpty) {
      try {
        final Object? decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) values = decoded;
      } on FormatException {
        // A malformed optional value is equivalent to absent defaults.
      }
    }
    if (!values.containsKey('mode') && !values.containsKey('autoMode')) {
      final String legacyMode = mangaSpreadPreference;
      values = <String, Object?>{
        ...values,
        'autoMode': legacyMode == 'auto',
        if (legacyMode == 'spread' || legacyMode == 'webtoon')
          'mode': legacyMode,
      };
    }
    return MangaReaderPreferences.fromJson(<String, Object?>{
      ...values,
      'direction': mangaReadingDirection,
      'background': mangaBackground,
      'zoomStart': mangaZoomPercent,
      'animateTransitions': mangaPageAnimation != 'none',
      'tapZones': !mangaTapZonePaging
          ? 'disabled'
          : mangaTapZoneLayout == 'left_right'
          ? 'right_left'
          : mangaTapZoneLayout,
      'volumeKeys': mangaVolumeKeyPaging,
      'spreadOffset': mangaSpreadOffset,
    });
  }

  Future<void> setMangaReaderPreferences(MangaReaderPreferences value) async {
    await setPref('manga_reader_preferences', jsonEncode(value.toJson()));
    await setPref(
      'manga_spread_preference',
      value.autoMode ? 'auto' : value.mode.storageKey,
    );
    await setPref('manga_reading_direction', value.direction);
    await setPref('manga_background', value.background);
    await setPref('manga_zoom_percent', value.zoomStart);
    await setPref(
      'manga_tap_zone_paging',
      value.tapZones != MangaTapZonePreset.disabled,
    );
    await setPref(
      'manga_tap_zone_layout',
      value.tapZones == MangaTapZonePreset.rightAndLeft
          ? 'left_right'
          : value.tapZones.key,
    );
    await setPref('manga_volume_key_paging', value.volumeKeys);
    await setPref('manga_spread_offset', value.spreadOffset);
    // `manga_page_animation` 不再从 animateTransitions 反写：翻页动画只由四选一
    // （[setMangaPageAnimation]）决定，animateTransitions 只是读出时的投影。反写会
    // 让任何拿着旧对象整份写回的调用方把刚选的「淡入淡出 / 覆盖」打回成 slide。
    notifyListeners();
  }

  /// 宽页（见开き）自动独占一屏。默认开：宽页被塞进半个槽既缩成一半宽，又会把
  /// 它之后所有页的配对错开一位。
  bool get mangaWidePageSolo =>
      prefOf<bool>('manga_wide_page_solo', kMangaWidePageSoloDefault);

  Future<void> setMangaWidePageSolo(bool value) async {
    await setPref('manga_wide_page_solo', value);
    notifyListeners();
  }

  /// 在线漫画重新打开时回到哪里（`MangaResumeTarget` 的字符串键）。默认
  /// `furthest` = 旧行为（读完过的章算过去了，按进度往前推）；`last` = 和书一样
  /// 回到最后停下的那一页。
  String get mangaResumeTarget =>
      prefOf<String>('manga_resume_target', kMangaResumeTargetDefault);

  Future<void> setMangaResumeTarget(String value) async {
    await setPref('manga_resume_target', value);
    notifyListeners();
  }

  /// 漫画章节列表（作品页 + 阅读器章节抽屉共用）的排序：true = 新→旧（源顺序，
  /// 旧行为），false = 第 1 话在前。用户切一次两处都记住。
  bool get mangaChapterListNewestFirst =>
      prefOf<bool>('manga_chapter_list_newest_first', true);

  Future<void> setMangaChapterListNewestFirst(bool value) async {
    await setPref('manga_chapter_list_newest_first', value);
    notifyListeners();
  }

  /// 漫画「在线目录」站点根 URL（O1：mokuro.moe 目录源；`MokuroMoeClient` 消费，
  /// 空串/尾斜杠由 client 侧 `normalizeMokuroMoeBaseUrl` 归一回默认站点）。
  String get mangaOnlineCatalogBaseUrl =>
      prefOf<String>('manga_online_catalog_base_url', 'https://mokuro.moe');

  Future<void> setMangaOnlineCatalogBaseUrl(String value) async {
    await setPref('manga_online_catalog_base_url', value);
    notifyListeners();
  }

  /// Whether the mokuro.moe internet catalog participates in manga browsing.
  /// Defaults to true to preserve the pre-source-toggle behaviour.
  bool get mangaOnlineCatalogEnabled =>
      prefOf<bool>('manga_online_catalog_enabled', true);

  /// 作品页「完成后自动识别」：章节下载任务入队时的 `auto_ocr` 取值（设计稿
  /// 2026-09-12 §5）。默认关——自动 OCR 要么占本机算力要么走已配对主机，
  /// 不该在用户没点过的情况下悄悄开始。
  bool get mangaDownloadAutoOcr =>
      prefOf<bool>('manga_download_auto_ocr', false);

  Future<void> setMangaDownloadAutoOcr(bool value) async {
    await setPref('manga_download_auto_ocr', value);
    notifyListeners();
  }

  /// 「导入后自动识别文字」（拍板 xermqKZnVP）：新入库的漫画卷自动排整卷 OCR
  /// （`manga_import_auto_ocr.dart`）。默认关，理由同 [mangaDownloadAutoOcr]——
  /// 自动 OCR 占本机算力或走已配对主机，要用户自己打开。
  bool get mangaImportAutoOcr => prefOf<bool>('manga_import_auto_ocr', false);

  Future<void> setMangaImportAutoOcr(bool value) async {
    await setPref('manga_import_auto_ocr', value);
    notifyListeners();
  }

  /// 本机当互联 host 时，是否允许已配对设备远程使用 AI 助手（`/api/assistant` 的
  /// `agent` feature）。默认关，与服务端 `ai.agent_for_peers` 同一判据：远端会话会用
  /// 本机的 AI 指派、调本机操作目录，比配对本身给的权限多，只能由用户在设置页打开。
  bool get aiAgentForPeers => prefOf<bool>('ai_agent_for_peers', false);

  Future<void> setAiAgentForPeers(bool value) =>
      setPref('ai_agent_for_peers', value);

  /// AI 助手在哪执行（AI 助手界面上的「本地 AI / 远端 AI」切换，BUG-4067）：
  /// [kAiAgentExecutorLocal] / [kAiAgentExecutorRemote]；空串 = 自动（本机配了 AI 就
  /// 本机，否则「下载执行设备」）。
  String get aiAgentExecutor => prefOf<String>('ai_agent_executor', '');

  Future<void> setAiAgentExecutor(String value) =>
      setPref('ai_agent_executor', value);

  /// 外部 AI 访问（MCP，`fushi_cli mcp` / 控制通道 `/mcp`）。默认关：打开后本机的
  /// MCP 客户端凭配对令牌能调操作目录，只能由用户在设置页亲手打开（设备本地）。
  bool get aiMcpEnabled => prefOf<bool>('ai_mcp_enabled', false);

  Future<void> setAiMcpEnabled(bool value) async {
    await setPref('ai_mcp_enabled', value);
    notifyListeners();
  }

  /// AI 助手接入的外部 MCP server（spec
  /// `docs/specs/2026-11-05-ai-mcp-client-design.md`；设备本地，请求头 / 环境变量值
  /// base64）。逐条容错在 [decodeMcpServerConfigs] 里；整串坏掉记日志并当空列表。
  List<McpServerConfig> get aiMcpClientServers {
    final String raw = prefOf<String>('ai_mcp_client_servers', '');
    if (raw.trim().isEmpty) return const <McpServerConfig>[];
    try {
      return decodeMcpServerConfigs(raw);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'PreferencesRepository.aiMcpClientServers.decode',
        error,
        stack,
      );
      return const <McpServerConfig>[];
    }
  }

  Future<void> setAiMcpClientServers(Iterable<McpServerConfig> servers) async {
    await setPref('ai_mcp_client_servers', encodeMcpServerConfigs(servers));
    notifyListeners();
  }

  /// 外部 AI 配对令牌的 SHA-256（hex）。只存摘要：令牌只在生成那一刻给用户看一次，
  /// 偏好库泄露也拿不到能用的令牌。空串 = 还没生成。
  String get aiMcpTokenSha256 => prefOf<String>('ai_mcp_token_sha256', '');

  Future<void> setAiMcpTokenSha256(String value) async {
    await setPref('ai_mcp_token_sha256', value);
    notifyListeners();
  }

  /// AI 整理库「导入后自动整理」（spec docs/specs/2026-10-20-ai-library-organize-design.md
  /// §10.2）。默认关：按量计费，绝不静默开启。
  bool get libraryOrganizeAuto => prefOf<bool>('library_organize_auto', false);

  /// 打开时同时记下打开时刻（自动整理只看此后新入库的条目），并记为已同意：开关
  /// 的副标题就是「会发送什么」的完整说明，用户亲手打开即同意。
  Future<void> setLibraryOrganizeAuto(bool value) async {
    await setPref('library_organize_auto', value);
    if (value) {
      await setPref(
        'library_organize_auto_since',
        DateTime.now().millisecondsSinceEpoch,
      );
      await setPref('library_organize_consented', true);
    }
    notifyListeners();
  }

  /// 最近一次打开自动整理的时刻（毫秒；0 = 没开过）。
  int get libraryOrganizeAutoSince =>
      prefOf<int>('library_organize_auto_since', 0);

  /// 本机「允许再次建议」的被拒分组键（AI 整理记录页）。
  Set<String> get libraryOrganizeAllowedKeys {
    final String raw = prefOf<String>('library_organize_allowed_keys', '');
    if (raw.isEmpty) return const <String>{};
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is List) {
        return <String>{
          for (final Object? k in decoded)
            if (k is String && k.isNotEmpty) k,
        };
      }
    } on FormatException {
      // 坏值当空。
    }
    return const <String>{};
  }

  Future<void> addLibraryOrganizeAllowedKey(String key) async {
    final List<String> next = <String>{
      ...libraryOrganizeAllowedKeys,
      key,
    }.toList()..sort();
    await setPref('library_organize_allowed_keys', jsonEncode(next));
    notifyListeners();
  }

  /// 用户同意过 AI 整理「会发送什么」的说明。
  bool get libraryOrganizeConsented =>
      prefOf<bool>('library_organize_consented', false);

  Future<void> setLibraryOrganizeConsented(bool value) async {
    await setPref('library_organize_consented', value);
    notifyListeners();
  }

  /// AI 库管家自动路径（spec docs/specs/2026-11-18-ai-library-curator-design.md §9）：
  /// 入库 / 扫描后去抖跑一趟库管家（合集归属 → 认身份 → 关系推断 → 作品层）。
  /// **默认关**：用户 2026-11-26 改拍板（原所有者 2026-11-18 定的默认开作废）——
  /// 「不要自动开，要问了用户才开」，默认只有手动触发（设置里的「立即整理」/ CLI），
  /// 用户自己打开这个开关后才自动跑。没给任何一步指派 AI 提供商时不发任何 AI 请求；
  /// 开着时它取代旧的「导入后自动整理」（[libraryOrganizeAuto] 只在它关掉时生效，
  /// 两套自动任务不会重复跑）。设备本地。
  bool get libraryCurateAuto => prefOf<bool>('library_curate_auto', false);

  Future<void> setLibraryCurateAuto(bool value) async {
    await setPref('library_curate_auto', value);
    notifyListeners();
  }

  /// AI 库管家的本机状态（JSON：运行记录、增量水位、进度、抑制清单，见
  /// `LibraryCurateState`）。设备本地，丢了只是下一趟当首趟全量跑。
  String get libraryCurateState => prefOf<String>('library_curate_state', '');

  Future<void> setLibraryCurateState(String value) =>
      setPref('library_curate_state', value);

  /// AI 管库自动复查（spec docs/specs/2026-11-22-ai-library-agent-design.md §7，所有者
  /// 2026-11-22 拍板「流水线打底 + agent 自动复查」）：库管家自动路径跑完后起一场
  /// 无人值守的 AI 助手会话复查新条目，首次 / 累积改动较多 / 隔一个月复查全库。
  /// **默认关**：用户 2026-11-26 改拍板（原 2026-11-22 的默认开作废），用户自己打开
  /// 后才自动跑，默认只有手动（「整库重排」/ 助手对话）。没指派「AI 助手」提供商时
  /// 不发请求。设备本地。
  bool get libraryAgentReviewAuto =>
      prefOf<bool>('library_agent_review_auto', false);

  Future<void> setLibraryAgentReviewAuto(bool value) async {
    await setPref('library_agent_review_auto', value);
    notifyListeners();
  }

  /// 自动复查的本机状态（JSON，见 `LibraryAgentReviewState`）。设备本地，丢了只是
  /// 下一次按首次（全库）复查。
  String get libraryAgentReviewState =>
      prefOf<String>('library_agent_review_state', '');

  Future<void> setLibraryAgentReviewState(String value) =>
      setPref('library_agent_review_state', value);

  Future<void> setMangaOnlineCatalogEnabled(bool value) async {
    await setPref('manga_online_catalog_enabled', value);
    notifyListeners();
  }

  // 旧版单框 Gemini 云端识别的三对 getter/setter（`manga_cloud_ocr_enabled` /
  // `manga_cloud_ocr_api_key` / `manga_cloud_ocr_model`）随 PR#474 删掉框选补扫
  // 实现后已零消费方，本轮一并清掉（BUG-1164）。
  //
  // ⚠️ 存量设备的 Drift `preferences` 行**不删**（没有迁移方案就别动持久化数据），
  // 而 `manga_cloud_ocr_api_key` 仍然留在
  // 偏好键登记表里声明成凭据 —— 老用户库里已经写
  // 过的那个 key 必须继续被备份/Profile 快照/Profile 分享三条出境通道剔除。
  // 删代码不等于删数据，脱敏名单不能跟着删。

  // galgame 窗口超分**不再有全局偏好**（BUG-1191）。原来的
  // `galgame_magpie_upscaling_mode` 是个一刀切开关，而超分该不该开完全取决于**这个
  // 游戏**的原生分辨率：同一个人手上既有 800×600 的老 gal，也有本身就 1080p 的新作。
  // 档位已改为每游戏一档，存在 galgame 库那一行（`galgames.upscaling_mode`）。
  //
  // v63 精确删除存量 `galgame_magpie_upscaling_mode` live 行及其 pref Profile
  // 副本，不迁移到任何游戏；旧 Profile apply/JSON import 也会拒绝它复活。全局值
  // 无法映射成「每个游戏各自开不开」，新结构仍一律从关闭起步，用户按游戏自己开。

  // 下载域曾有独立的代理三态（`download_network_proxy_mode` /
  // `download_custom_proxy`），2026-08-29 合并进唯一的全局代理项
  // [updateCustomProxy]；存量行由 schema v90 迁移归并后删除，这里不再有读写器。

  /// TODO-1961：内置下载引擎的下载根（新任务落点）。空串 = 未设置 → 用默认根
  /// `<documents>/anime_downloads/content`（与本 key 出现之前逐字节一致）。
  /// 设备本地路径，不进 Profile 快照（见 偏好键登记表 `kFushiPrefRegistry`）。
  /// 发现页「全部源」聚合排除的**内置**源 id（逗号分隔，默认空）。用户 BT 站
  /// 展开的发现源各自带 `enabled`，不进这里（旧版默认排除的内置成人站已不存在）。
  String get discoveryDisabledSources =>
      prefOf<String>('discovery_disabled_sources', '');

  Future<void> setDiscoveryDisabledSources(String value) async {
    await setPref('discovery_disabled_sources', value);
    notifyListeners();
  }

  /// 发现页隐藏 0 做种的种子条目。**默认开**（用户 2026-09-08 拍板；调研里
  /// 交互式 UI 的通行做法是只沉底不隐藏，记录为反对意见）。
  bool get discoveryHideZeroSeeders =>
      prefOf<bool>('discovery_hide_zero_seeders', true);

  Future<void> setDiscoveryHideZeroSeeders(bool value) async {
    await setPref('discovery_hide_zero_seeders', value);
    notifyListeners();
  }

  /// 发现页隐藏疑似漫画（只隐藏 `DiscoveryContentHint.manga` 档，undecided
  /// 保留）。默认开。
  bool get discoveryHideSuspectedManga =>
      prefOf<bool>('discovery_hide_suspected_manga', true);

  Future<void> setDiscoveryHideSuspectedManga(bool value) async {
    await setPref('discovery_hide_suspected_manga', value);
    notifyListeners();
  }

  /// 发现页 Nyaa 过滤三态（0 全部 / 1 排除 remake / 2 仅 trusted），透传为
  /// nyaa `f`。默认 0，与 Nyaa UI / Prowlarr / Flexget 一致。
  int get discoveryNyaaQualityFilter =>
      prefOf<int>('discovery_nyaa_quality_filter', 0);

  Future<void> setDiscoveryNyaaQualityFilter(int value) async {
    await setPref('discovery_nyaa_quality_filter', value);
    notifyListeners();
  }

  /// 用户自己添加的 BT 站（资源搜索 / 订阅 / 发现页的 torrent 来源；设备本地，
  /// 地址可能带站点 passkey 故按凭据处理）。编码在引擎 `bt_site_config.dart`，
  /// 与无头服务端同一份。坏 JSON 记错误日志、按空表处理。
  List<BtSiteConfig> get btSites => readBtSiteConfigs(
    this,
    onDecodeError: (Object error, StackTrace stack) => ErrorLogService.instance
        .log('PreferencesRepository.btSites.decode', error, stack),
  );

  Future<void> setBtSites(Iterable<BtSiteConfig> sites) async {
    await writeBtSiteConfigs(this, sites);
    notifyListeners();
  }

  /// 新下载任务默认交给哪台设备执行：空 = 本机；否则是已配对互联 host 的地址
  /// （`FushiClientUrl.url`），任务经 `/api/downloads` 投过去、下到 host 自己的
  /// 库里。手动添加任务 / 发现页 / 资源搜索页共用这一个默认值（各自仍可当次改）。
  /// 设备本地键：指向的是「这台设备配的 host」，随备份到别的设备只会指错。
  String get downloadExecutionHostUrl =>
      (prefOf<String>(kDownloadExecutionHostPrefKey, '')).trim();

  Future<void> setDownloadExecutionHostUrl(String value) async {
    await setPref(kDownloadExecutionHostPrefKey, value.trim());
    notifyListeners();
  }

  bool get gameStreamRemoteLaunchEnabled =>
      prefOf<bool>(kGameStreamRemoteLaunchPrefKey, false);

  Future<void> setGameStreamRemoteLaunchEnabled(bool value) async {
    await setPref(kGameStreamRemoteLaunchPrefKey, value);
    notifyListeners();
  }

  GameStreamVideoSettings get gameStreamVideoSettings {
    final String raw = prefOf<String>(kGameStreamVideoSettingsPrefKey, '');
    if (raw.isEmpty) return const GameStreamVideoSettings();
    try {
      return GameStreamVideoSettings.fromJson(jsonDecode(raw));
    } on FormatException {
      return const GameStreamVideoSettings();
    }
  }

  Future<void> setGameStreamVideoSettings(GameStreamVideoSettings value) async {
    await setPref(
      kGameStreamVideoSettingsPrefKey,
      jsonEncode(value.toOverridesJson()),
    );
    notifyListeners();
  }

  GameStreamLookupLayout get gameStreamLookupLayout {
    final String raw = prefOf<String>(kGameStreamLookupLayoutPrefKey, '');
    if (raw.isEmpty) return const GameStreamLookupLayout();
    try {
      return GameStreamLookupLayout.fromJson(jsonDecode(raw));
    } on FormatException {
      return const GameStreamLookupLayout();
    }
  }

  Future<void> setGameStreamLookupLayout(GameStreamLookupLayout value) async {
    await setPref(kGameStreamLookupLayoutPrefKey, jsonEncode(value.toJson()));
    notifyListeners();
  }

  GameStreamButtonProfile get gameStreamButtonProfile {
    final String raw = prefOf<String>(kGameStreamButtonProfilePrefKey, '');
    if (raw.isEmpty) return const GameStreamButtonProfile();
    try {
      return GameStreamButtonProfile.fromJson(jsonDecode(raw));
    } on FormatException {
      return const GameStreamButtonProfile();
    }
  }

  Future<void> setGameStreamButtonProfile(GameStreamButtonProfile value) async {
    await setPref(kGameStreamButtonProfilePrefKey, jsonEncode(value.toJson()));
    notifyListeners();
  }

  GameStreamSecondScreen get gameStreamSecondScreen =>
      GameStreamSecondScreen.fromName(
        prefOf<String>(kGameStreamSecondScreenPrefKey, ''),
      );

  Future<void> setGameStreamSecondScreen(GameStreamSecondScreen value) async {
    await setPref(kGameStreamSecondScreenPrefKey, value.name);
    notifyListeners();
  }

  /// 当前是否在用默认下载根（设置页据此禁用「恢复默认」）。
  bool get downloadSaveRootIsDefault => downloadSaveRoot.trim().isEmpty;

  String get downloadSaveRoot => prefOf<String>('download_save_root', '');

  Future<void> setDownloadSaveRoot(String value) async {
    await setPref('download_save_root', value);
    notifyListeners();
  }

  /// 有声书素材库目录（JSON 字符串数组）。库里放按作品身份命名的字幕/正文，
  /// 下载完成后据此自动配齐「正文 + 字幕 + 音频」；解码见
  /// `decodeAudiobookMaterialDirs`。
  String get audiobookMaterialDirs =>
      prefOf<String>('audiobook_material_dirs', '');

  Future<void> setAudiobookMaterialDirs(String value) async {
    await setPref('audiobook_material_dirs', value);
    notifyListeners();
  }

  /// TODO-1961：用过的历史下载根（JSON 字符串数组，新的在前，见
  /// `encodeSaveRootHistory`）。**只**用于让改目录之前的旧任务在下载页仍被认出，
  /// 永不作为写入目标。旧任务不迁移是刻意的：迁移=移动几十 GB 且掐断做种。
  String get downloadSaveRootHistory =>
      prefOf<String>('download_save_root_history', '');

  Future<void> setDownloadSaveRootHistory(String value) async {
    await setPref('download_save_root_history', value);
    notifyListeners();
  }

  /// 换下载根：根与历史根一次落盘（同一事务，见 [setPrefs]）。调用方在自己的库事务里调时
  /// （`AppModel._commitDownloadSaveRoot`：不搬内容时先改书库的行），一起提交或一起回滚。
  Future<void> setDownloadSaveRootWithHistory({
    required String root,
    required String history,
  }) async {
    await setPrefs(<String, dynamic>{
      'download_save_root': root,
      'download_save_root_history': history,
    });
    notifyListeners();
  }

  /// TODO-1024 / BUG-479：上次更新检查结果缓存（解码后；无/畸形 → null）。检查时先读它
  /// 乐观即时反馈，网络刷新在后台跑完再写回——不再每次冷查 GitHub 才知道结果（恒快）。
  UpdateCheckCacheEntry? get updateCheckCache =>
      UpdateCheckCacheEntry.decode(prefOf<String>(updateCheckCachePrefKey, ''));

  /// 写回更新检查结果缓存（落 `preferences` 表单 key）。不 `notifyListeners`——缓存是
  /// 后台静默刷新的产物，不驱动 UI 重建，避免无谓 rebuild。
  Future<void> setUpdateCheckCache(UpdateCheckCacheEntry entry) =>
      setPref(updateCheckCachePrefKey, entry.encode());

  // ── anki deck/model selection ────────────────────────────────────────

  String get lastSelectedDeckName =>
      prefOf<String>('last_selected_deck', 'Default');

  Future<void> setLastSelectedDeck(String deckName) async {
    await setPref('last_selected_deck', deckName);
  }

  String? get lastSelectedModel => prefOrNull<String>('last_selected_model');

  Future<void> setLastSelectedModelName(String modelName) async {
    await setPref('last_selected_model', modelName);
    notifyListeners();
  }

  // ── low memory mode (raw pref only; side effect in AppModel) ─────────

  /// 某媒体类型（`MediaType.uniqueKey`）上次选中的来源（`MediaSource.uniqueKey`）；没选过 = null。
  String? currentSourceKeyFor(String mediaTypeKey) =>
      prefOrNull<String>('current_source/$mediaTypeKey');

  Future<void> setCurrentSourceKey(String mediaTypeKey, String sourceKey) =>
      setPref('current_source/$mediaTypeKey', sourceKey);

  bool get lowMemoryMode => prefOf<bool>('low_memory_mode', false);

  /// 查词历史最多保留几条（低内存模式下收紧）。
  int get maximumDictionaryHistoryItems => lowMemoryMode ? 5 : 10;

  // ── reading goals (TODO-1046) ────────────────────────────────────────
  // Daily/weekly reading targets measured in characters. 0 = unset/off,
  // which the statistics page treats as "no goal" (goal card hidden). Read
  // and write clamped so a corrupt/out-of-range stored value can never reach
  // the progress UI as an absurd goal. Per-Profile (not excluded in
  // ProfileKeys), so each profile keeps its own targets.

  /// v90 阅读空闲门（分钟）：这么久没有翻页 / 滚动 / 查词等输入就视为没在读，
  /// 之后的时长不入账。只对阅读面（小说 / PDF / 漫画）生效，视频以播放态为准
  /// （用户拍板）。偏好键与 fushi_audio 的 [kStudyIdleTimeoutPrefKey] 同名。
  static const int readingIdleTimeoutMinutesMin = 1;
  static const int readingIdleTimeoutMinutesMax = 120;

  int get readingIdleTimeoutMinutes => (prefOf<int>(
    kStudyIdleTimeoutPrefKey,
    kDefaultReadingIdleTimeout.inMinutes,
  )).clamp(readingIdleTimeoutMinutesMin, readingIdleTimeoutMinutesMax);

  Duration get readingIdleTimeout =>
      Duration(minutes: readingIdleTimeoutMinutes);

  Future<void> setReadingIdleTimeoutMinutes(int value) async {
    await setPref(
      kStudyIdleTimeoutPrefKey,
      value.clamp(readingIdleTimeoutMinutesMin, readingIdleTimeoutMinutesMax),
    );
    notifyListeners();
  }

  /// 墨水屏「每 N 页全刷」的间隔（翻页次数，0 = 关）。与 `eink_mode` 同族：描述的是
  /// 这台设备的屏幕，不随 Profile 快照（见 ProfileKeys 排除表）。
  static const String einkFullRefreshIntervalKey = 'eink_full_refresh_interval';

  /// 墨水屏全刷方式（[EinkFullRefreshMethod.storageKey]），设备本地。
  static const String einkFullRefreshMethodKey = 'eink_full_refresh_method';

  int get einkFullRefreshInterval => normalizeEinkFullRefreshInterval(
    prefOf<int>(einkFullRefreshIntervalKey, kEinkFullRefreshIntervalDefault),
  );

  Future<void> setEinkFullRefreshInterval(int value) async {
    await setPref(
      einkFullRefreshIntervalKey,
      normalizeEinkFullRefreshInterval(value),
    );
    notifyListeners();
  }

  EinkFullRefreshMethod get einkFullRefreshMethod =>
      EinkFullRefreshMethod.fromStorageKey(
        prefOf<String>(
          einkFullRefreshMethodKey,
          EinkFullRefreshMethod.auto.storageKey,
        ),
      );

  Future<void> setEinkFullRefreshMethod(EinkFullRefreshMethod method) async {
    await setPref(einkFullRefreshMethodKey, method.storageKey);
    notifyListeners();
  }

  /// 小说阅读器阅读计时的开始方式（手动 / 打开即开始 / 翻页后开始），默认打开即
  /// 开始。普通偏好（随 Profile 快照）；下次打开书生效。
  ReaderStudyClockStartMode get readerStudyClockStartMode =>
      ReaderStudyClockStartMode.parse(
        prefOrNull<String>(kReaderStudyClockStartModePrefKey),
      );

  Future<void> setReaderStudyClockStartMode(
    ReaderStudyClockStartMode mode,
  ) async {
    await setPref(kReaderStudyClockStartModePrefKey, mode.storageValue);
    notifyListeners();
  }

  /// 本配置的统计历法（「今日」从几点开始 + 一周从星期几开始）。统计代码按值带着它走
  /// （[StatWindow] / 目标周窗口 / 热力图 / 跨日重算），没有进程级静态镜像：非激活配置的
  /// 设置视图上读出的就是那份配置自己的历法（拍板 design-widget-profile-stat-window）。
  StatCalendar get statCalendar =>
      StatCalendar(dayResetHour: statDayResetHour, weekStartDay: statWeekStart);

  /// 统计「今日」重置时刻（整点 0..23，默认 0 = 本地午夜）：写入时把 dateKey 前移
  /// 该小时数（凌晨 2 点读的书在重置 = 4 时记到「昨日」）。历史段不重分桶（用户改设置
  /// 只影响之后写入）。统计代码经 [statCalendar] 取，不单读这一项。
  static const int statDayResetHourMin = StatCalendar.dayResetHourMin;
  static const int statDayResetHourMax = StatCalendar.dayResetHourMax;

  int get statDayResetHour => StatCalendar.normalizeDayResetHour(
    prefOf<int>(kStatDayResetHourPrefKey, 0),
  );

  Future<void> setStatDayResetHour(int value) async {
    await setPref(
      kStatDayResetHourPrefKey,
      value.clamp(statDayResetHourMin, statDayResetHourMax),
    );
    notifyListeners();
  }

  /// 一周从星期几开始（[DateTime.weekday]，1 = 周一 … 7 = 周日；缺省周一）。
  /// 统计代码经 [statCalendar] 取，不单读这一项。
  int get statWeekStart => StatCalendar.normalizeWeekStartDay(
    getPref(kStatWeekStartPrefKey, defaultValue: DateTime.monday),
  );

  Future<void> setStatWeekStart(int day) async {
    await setPref(
      kStatWeekStartPrefKey,
      StatCalendar.normalizeWeekStartDay(day),
    );
    notifyListeners();
  }

  int get readingGoalDailyChars =>
      (prefOf<int>('reading_goal_daily_chars', 0)).clamp(0, 1000000);

  Future<void> setReadingGoalDailyChars(int value) async {
    await setPref('reading_goal_daily_chars', value.clamp(0, 1000000));
    notifyListeners();
  }

  /// 每周字数目标上限 = 每日上限 × 7。
  static const int readingGoalWeeklyCharsMax = 7000000;

  /// 每周字数目标（0 = 未设）。只在 [readingGoalPeriod] 为 weekly 时生效。
  int get readingGoalWeeklyChars => (prefOf<int>(
    'reading_goal_weekly_chars',
    0,
  )).clamp(0, readingGoalWeeklyCharsMax);

  Future<void> setReadingGoalWeeklyChars(int value) async {
    await setPref(
      'reading_goal_weekly_chars',
      value.clamp(0, readingGoalWeeklyCharsMax),
    );
    notifyListeners();
  }

  /// 字数目标周期（日 / 周二选一，反馈 CjIr9RGSCe）。缺省 / 未知值 = daily。
  StudyGoalPeriod get readingGoalPeriod => StudyGoalPeriod.fromWire(
    prefOrNull<String>('reading_goal_period', defaultValue: 'daily'),
  );

  Future<void> setReadingGoalPeriod(StudyGoalPeriod value) async {
    await setPref('reading_goal_period', value.wire);
    notifyListeners();
  }

  /// 旧偏好里当前周期生效的字数目标值（0 = 未设）。迁移源，目标代码读 [studyGoals]。
  int get readingGoalActiveChars => switch (readingGoalPeriod) {
    StudyGoalPeriod.weekly => readingGoalWeeklyChars,
    StudyGoalPeriod.daily || StudyGoalPeriod.monthly => readingGoalDailyChars,
  };

  /// 分支期偏好 `reading_goal_language`（只算某语言，'' = 全部）：2026-11 起语言
  /// 跟着每条目标走，只在迁移旧目标时读一次（[studyGoals]）。
  String get _legacyReadingGoalLanguage =>
      prefOf<String>('reading_goal_language', '');

  /// 文字目标的单位选择（auto = 按目标语言）。全局，不分目标。
  StudyGoalUnitChoice get readingGoalTextUnit => StudyGoalUnitChoice.fromWire(
    prefOrNull<String>('reading_goal_text_unit', defaultValue: 'auto'),
  );

  Future<void> setReadingGoalTextUnit(StudyGoalUnitChoice value) async {
    await setPref('reading_goal_text_unit', value.wire);
    notifyListeners();
  }

  /// 学习目标记录（`study_goal_record.dart`）。键 `study_goals` 缺失 = 用户还没编辑过
  /// 目标列表：由旧的逐项目标偏好现算（[migrateLegacyStudyGoals]，不落盘；旧偏好
  /// 一个都没设 = 没有目标，和改版前一样）；之后目标代码不再读旧偏好。
  List<StudyGoal> get studyGoals =>
      decodeStudyGoals(
        prefOrNull<String>('study_goals', defaultValue: '') ?? '',
      ) ??
      _legacyStudyGoals;

  List<StudyGoal> get _legacyStudyGoals => migrateLegacyStudyGoals(
    totalMinutes: studyGoalDailyMinutes,
    readingMinutes: studyGoalDailyReadingMinutes,
    listeningMinutes: studyGoalDailyListeningMinutes,
    videoMinutes: studyGoalDailyVideoMinutes,
    reviews: srsGoalDailyReviews,
    minedCards: miningGoalDailyCards,
    dailyChars: readingGoalDailyChars,
    weeklyChars: readingGoalWeeklyChars,
    charsPeriod: readingGoalPeriod,
    language: _legacyReadingGoalLanguage,
  );

  /// 整表写回（增删改都走这里；第一次写入后迁移态就固定下来）。
  Future<void> setStudyGoals(List<StudyGoal> goals) async {
    await setPref('study_goals', encodeStudyGoals(goals));
    notifyListeners();
  }

  /// 追加一条目标（列表末尾）。
  Future<void> addStudyGoal(StudyGoal goal) =>
      setStudyGoals(<StudyGoal>[...studyGoals, goal]);

  /// 按 id 整条替换；id 不在列表里时什么都不做。
  Future<void> updateStudyGoal(StudyGoal goal) async {
    final List<StudyGoal> goals = studyGoals;
    final int index = goals.indexWhere((StudyGoal g) => g.id == goal.id);
    if (index < 0) return;
    await setStudyGoals(<StudyGoal>[...goals]..[index] = goal);
  }

  /// 按 id 删除。
  Future<void> removeStudyGoal(String id) => setStudyGoals(<StudyGoal>[
    for (final StudyGoal g in studyGoals)
      if (g.id != id) g,
  ]);

  /// 把 [goal] 放回第 [index] 位（删除后「撤销」：回到原来的位置）。id 已在列表里时
  /// 什么都不做；[index] 超出范围时夹到末尾。
  Future<void> insertStudyGoal(StudyGoal goal, int index) async {
    final List<StudyGoal> goals = studyGoals;
    if (goals.any((StudyGoal g) => g.id == goal.id)) return;
    await setStudyGoals(
      <StudyGoal>[...goals]..insert(index.clamp(0, goals.length), goal),
    );
  }

  /// 按 [ids] 的先后重排目标记录（设置 › 目标的组内拖动 / 上移下移）。顺序只有记录
  /// 列表这一份真值：[ids] 里没有的记录按原先后排在末尾，不认识的 id 忽略，记录本身
  /// 一条不增不减；顺序没变时不写偏好。
  Future<void> reorderStudyGoals(List<String> ids) async {
    final List<StudyGoal> goals = studyGoals;
    final Map<String, StudyGoal> byId = <String, StudyGoal>{
      for (final StudyGoal g in goals) g.id: g,
    };
    final List<StudyGoal> next = <StudyGoal>[
      for (final String id in ids.toSet())
        if (byId[id] case final StudyGoal g) g,
    ];
    final Set<String> placed = <String>{for (final StudyGoal g in next) g.id};
    next.addAll(goals.where((StudyGoal g) => !placed.contains(g.id)));
    bool same = true;
    for (int i = 0; i < goals.length; i++) {
      if (goals[i].id != next[i].id) {
        same = false;
        break;
      }
    }
    if (same) return;
    await setStudyGoals(next);
  }

  /// 首页「今日」格的主目标：记录 id（[StudyGoal.id]）；'' / 指不到记录 = 第一页。
  /// 只由设置「主目标」改；左右滑动不写它（滑动位置在 [homeTodayPageGoal]），所以
  /// 周 / 月主目标在「左右滑动 = 每日」时也一直留在翻页里。
  String get homeTodayMainGoal =>
      prefOrNull<String>('home_today_main_goal', defaultValue: '') ?? '';

  /// 改主目标 = 翻页跳到它：同时清掉滑动位置 [homeTodayPageGoal]。
  Future<void> setHomeTodayMainGoal(String goalId) async {
    await setPref('home_today_main_goal', goalId);
    await setPref('home_today_page_goal', '');
    notifyListeners();
  }

  /// 首页「今日」格翻页当前停在哪条目标（记录 id，左右滑动 / 点圆点时写）；
  /// '' / 不在当前页集合里 = 回到主目标 [homeTodayMainGoal] 那页。
  String get homeTodayPageGoal =>
      prefOrNull<String>('home_today_page_goal', defaultValue: '') ?? '';

  Future<void> setHomeTodayPageGoal(String goalId) async {
    await setPref('home_today_page_goal', goalId);
    notifyListeners();
  }

  /// 首页「今日」格左右滑显示哪些目标（缺省只有每日目标）。
  StudyGoalSwipeScope get homeTodaySwipeGoals => StudyGoalSwipeScope.fromWire(
    prefOrNull<String>('home_today_swipe_goals', defaultValue: 'daily'),
  );

  Future<void> setHomeTodaySwipeGoals(StudyGoalSwipeScope value) async {
    await setPref('home_today_swipe_goals', value.wire);
    notifyListeners();
  }

  /// 首页「今日」格的版式：聚焦（缺省）/ 总览。
  StudyGoalTodayLayout get homeTodayLayout => StudyGoalTodayLayout.fromWire(
    prefOrNull<String>('home_today_layout', defaultValue: 'focus'),
  );

  Future<void> setHomeTodayLayout(StudyGoalTodayLayout value) async {
    await setPref('home_today_layout', value.wire);
    notifyListeners();
  }

  // ── 每日目标（桌面小组件「目标」卡；0 = 关，随 Profile）─────────────────
  /// 目标上限：分钟 24h、张数 / 复习数 100 万，防误输入。
  static const int _kGoalMinutesMax = 24 * 60;
  static const int _kGoalCountMax = 1000000;

  @rawPrefAccess
  int _goal(String key, int max) => (prefOf<int>(key, 0)).clamp(0, max);

  Future<void> _setGoal(String key, int value, int max) async {
    await setPref(key, value.clamp(0, max));
    notifyListeners();
  }

  int get studyGoalDailyMinutes =>
      _goal('study_goal_daily_minutes', _kGoalMinutesMax);
  Future<void> setStudyGoalDailyMinutes(int value) =>
      _setGoal('study_goal_daily_minutes', value, _kGoalMinutesMax);

  int get studyGoalDailyReadingMinutes =>
      _goal('study_goal_daily_reading_minutes', _kGoalMinutesMax);
  Future<void> setStudyGoalDailyReadingMinutes(int value) =>
      _setGoal('study_goal_daily_reading_minutes', value, _kGoalMinutesMax);

  int get studyGoalDailyListeningMinutes =>
      _goal('study_goal_daily_listening_minutes', _kGoalMinutesMax);
  Future<void> setStudyGoalDailyListeningMinutes(int value) =>
      _setGoal('study_goal_daily_listening_minutes', value, _kGoalMinutesMax);

  int get studyGoalDailyVideoMinutes =>
      _goal('study_goal_daily_video_minutes', _kGoalMinutesMax);
  Future<void> setStudyGoalDailyVideoMinutes(int value) =>
      _setGoal('study_goal_daily_video_minutes', value, _kGoalMinutesMax);

  int get srsGoalDailyReviews =>
      _goal('srs_goal_daily_reviews', _kGoalCountMax);
  Future<void> setSrsGoalDailyReviews(int value) =>
      _setGoal('srs_goal_daily_reviews', value, _kGoalCountMax);

  int get miningGoalDailyCards =>
      _goal('mining_goal_daily_cards', _kGoalCountMax);
  Future<void> setMiningGoalDailyCards(int value) =>
      _setGoal('mining_goal_daily_cards', value, _kGoalCountMax);

  // ── 桌面小组件默认隐私（设备本地，默认全显示）───────────────────────────
  static const String widgetPrivacyHideTitlesKey = 'widget_privacy_hide_titles';
  static const String widgetPrivacyHideDefinitionsKey =
      'widget_privacy_hide_definitions';
  static const String widgetPrivacyHideProfileKey =
      'widget_privacy_hide_profile';

  /// 复习小组件在待复习数旁显示「做完还要多久」（设备本地，默认显示）。
  static const String widgetShowSrsEtaKey = 'widget_show_srs_eta';

  bool get widgetPrivacyHideTitles =>
      prefOf<bool>(widgetPrivacyHideTitlesKey, false);
  Future<void> setWidgetPrivacyHideTitles(bool value) async {
    await setPref(widgetPrivacyHideTitlesKey, value);
    notifyListeners();
  }

  bool get widgetPrivacyHideDefinitions =>
      prefOf<bool>(widgetPrivacyHideDefinitionsKey, false);
  Future<void> setWidgetPrivacyHideDefinitions(bool value) async {
    await setPref(widgetPrivacyHideDefinitionsKey, value);
    notifyListeners();
  }

  bool get widgetPrivacyHideProfile =>
      prefOf<bool>(widgetPrivacyHideProfileKey, false);
  Future<void> setWidgetPrivacyHideProfile(bool value) async {
    await setPref(widgetPrivacyHideProfileKey, value);
    notifyListeners();
  }

  bool get widgetShowSrsEta => prefOf<bool>(widgetShowSrsEtaKey, true);
  Future<void> setWidgetShowSrsEta(bool value) async {
    await setPref(widgetShowSrsEtaKey, value);
    notifyListeners();
  }
}

/// [AiKeyHealthStore] 的偏好表实现（[PreferencesRepository.loadFromDb] 装配）。
/// 读走偏好缓存（同步，请求热路径上不等 IO）；更新在缓存里同步生效、后台按条
/// 合并落库（见 [PreferencesRepository.updateAiKeyHealth]），失败只记日志——
/// 丢一次冷却记录只等于那把 key 下次照常再试，不该打断这次 AI 请求。
class _PrefsAiKeyHealthStore implements AiKeyHealthStore {
  _PrefsAiKeyHealthStore(this._prefs);

  final PreferencesRepository _prefs;

  @override
  AiKeyHealth? read(String fingerprint) => _prefs.aiKeyHealth[fingerprint];

  @override
  void update(String fingerprint, AiKeyHealthUpdate update) {
    _prefs
        .updateAiKeyHealth(fingerprint, update)
        .catchError(
          (Object e, StackTrace stack) => ErrorLogService.instance.log(
            'PreferencesRepository.updateAiKeyHealth',
            e,
            stack,
          ),
        );
  }
}

/// [MediaServerVersionMemory] 的偏好表实现（[PreferencesRepository.loadFromDb]
/// 装配）。读走偏好缓存；写入是后台落库，失败只记日志——丢一次版本记忆不该
/// 打断播放。
class _PrefsMediaServerVersionMemory implements MediaServerVersionMemory {
  _PrefsMediaServerVersionMemory(this._prefs);

  final PreferencesRepository _prefs;

  @override
  String? read(String key) => _prefs.mediaServerVersionChoices[key];

  @override
  void write(String key, String value) {
    _prefs
        .setMediaServerVersionChoice(key, value)
        .catchError(
          (Object e, StackTrace stack) => ErrorLogService.instance.log(
            'PreferencesRepository.setMediaServerVersionChoice',
            e,
            stack,
          ),
        );
  }
}

/// [prefs] 里的复习制卡落点（牌组 / 笔记类型 / 字段映射）。
SrsMiningDestination srsMiningDestinationIn(PreferencesRepository prefs) =>
    SrsMiningDestination(
      deckId: prefs.srsMiningDeckId,
      noteTypeId: prefs.srsMiningNoteTypeId,
      fieldMappingsByType: prefs.srsMiningFieldMappings,
    );
