/// app 侧偏好键登记（架构重构 F1）：不归某个模块自带登记的固定键与全部动态键族。
///
/// 设备本地 / 安装级的固定键由 `SyncRepository.prefKeyDefs` 登记，功能模块开关、内置
/// 浏览器、页面背景、备份内容注册表各在自己的文件里登记，全部经
/// `fushi_pref_registry.dart` 的 [kFushiPrefRegistry] 汇总。各通道（Profile 快照、
/// 备份、设置同步、ctl 打码）只从登记表派生，不再各写一份名单——新增一个键只改一处声明。
///
/// 没进登记表的键（`kKnownPreferenceKeys` 里那批只登记了名字的）按 [PrefPolicy.profile]
/// 处理，名字像凭据的照旧按凭据拦（[PrefKeyRegistry.policyOf] 的形状兜底）。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/media_pref_keys.dart'
    show kLyricsModeBookPrefDbPrefix;
import 'package:fushi_engine/media/override_title_key.dart';
import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';
import 'package:fushi_engine/media/tracking/media_tracking_service.dart'
    show kTrackingSeriesMergeDeclinedPrefSuffix;
import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart'
    show kSubtitleFormatChoicePref, kSubtitleMissingChoicePref;
import 'package:fushi_engine/media/video/youtube_metadata_backfill.dart'
    show kYoutubeMetadataBackfillBackoffPrefKey;
import 'package:fushi_engine/profile/profile_document.dart'
    show kObsoleteGalgameUpscalingModePrefKey;
import 'package:fushi_engine/sync/online_library_sync.dart'
    show OnlineLibraryMailbox;
import 'package:fushi_engine/updates/update_feed_kind.dart'
    show UpdateFeedKind, kUpdateSystemNotificationsPref;
import 'package:fushi/src/dictionary/dict_style_rules.dart'
    show dictStyleRulesPrefKey;
import 'package:fushi/src/media/audiobook/audiobook_image_pause.dart'
    show kAudiobookImagePauseSecDefault;
import 'package:fushi/src/media/video/video_online_services_preferences.dart';
import 'package:fushi/src/media/video/video_screenshot_destination.dart'
    show kVideoScreenshotDirectoryPref;
import 'package:fushi/src/mining/untimed_sentence_audio.dart'
    show UntimedSentenceAudioMode, kUntimedSentenceAudioWindowDefaultMs;
import 'package:fushi/src/models/preference_keys.dart'
    show
        kLibraryManualOrderPrefKeyPrefix,
        kMihonExtensionAutoUpdatePref,
        kMiningTtsFallbackVoiceProfilePrefKeyPrefix,
        kSentenceTtsLanguageVoicesParkedPrefix,
        kSentenceTtsLanguageVoicesPref,
        kSentenceTtsVoiceParkedPrefix,
        kSentenceTtsVoicePref,
        kTtsLanguageVoicesPref,
        kTtsLanguageVoicesParkedPrefix,
        kMusicScanParserRevisionPrefKeyPrefix,
        kSectionTabOrderPrefKeyPrefix,
        kSrsDayRolloverPendingPrefKeyPrefix,
        kSrsDayRolloverSeenPrefKeyPrefix,
        kSrsLapisMigrationReminderPrefKey;
import 'package:fushi/src/lookup/popup_nav_options.dart';
import 'package:fushi/src/models/popup_header_buttons.dart'
    show kPopupHeaderButtonsPref, kPopupHeaderOverflowWrapPref;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/prefs/pref_path_shapes.dart';
import 'package:fushi/src/reader/reader_floating_ball.dart'
    show kReaderFloatingBallIdleOpacity, kReaderFloatingBallSize;
import 'package:fushi/src/models/theme_notifier.dart'
    show kCustomThemeDefaultSeed;
import 'package:fushi/src/utils/misc/update_check_cache.dart'
    show updateCheckCachePrefKey;

/// iOS 复习角标绑定这台设备的系统授权，不同步、不进备份。
const PrefKey<bool> kReviewAppBadgePref = PrefKey<bool>(
  'srs_review_app_badge',
  defaultValue: false,
  policy: PrefPolicy.local,
  kind: PrefKind.setting,
);

/// 已经弹窗问过的重建库（集合标识，逗号分隔；srs_rebuild_app.dart）：这台设备问没问过，不同步、不随 Profile。
const PrefKey<String> kSrsRebuildAskedPref = PrefKey<String>(
  'srs_sync2_rebuild_asked',
  defaultValue: '',
  policy: PrefPolicy.unscoped,
  kind: PrefKind.state,
);

/// iOS：播放单词发音 / 复习卡音频时压低其他 app 的声音（`learning_audio_ducking.dart`）。
/// 只有 iOS 起作用，是这台设备与别的 app 怎么共用声音的事，不同步、不随 Profile。
const PrefKey<bool> kLearningAudioDuckOthersPref = PrefKey<bool>(
  'learning_audio_duck_others',
  defaultValue: false,
  policy: PrefPolicy.unscoped,
  kind: PrefKind.setting,
);

/// Windows 上点关闭按钮 / Alt+F4 时把主窗口收进托盘而不是退出（`desktop_tray.dart`）。
/// 根组件按键订阅它（`prefProvider`）来同步托盘菜单，不靠全局广播。进备份、不跨设备同步、
/// 不随 Profile（`desktop_` 设备通道形状：别的平台没有托盘，关窗行为是这台电脑的事，
/// BUG-5990）。
const PrefKey<bool> kDesktopCloseToTrayPref = PrefKey<bool>(
  'desktop_close_to_tray',
  defaultValue: false,
  policy: PrefPolicy.unscoped,
  kind: PrefKind.setting,
);

/// 应用内悬浮球球径（dp，设置 → 悬浮球 → 大小）与收起态不透明度。存的是用户拖到的原值，
/// 读出时由 `PreferencesRepository.floatingBallSize` / `floatingBallIdleOpacity` 夹进
/// 可调范围。应用外原生球不读这两项（原生几何固定 48）。随 Profile、可同步，与
/// `floating_ball.*` 其余外观设置同一策略。
const PrefKey<double> kFloatingBallSizePref = PrefKey<double>(
  'floating_ball.size',
  defaultValue: kReaderFloatingBallSize,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

const PrefKey<double> kFloatingBallIdleOpacityPref = PrefKey<double>(
  'floating_ball.idle_opacity',
  defaultValue: kReaderFloatingBallIdleOpacity,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// PDF 阅读器「锁定横向滚动」（拍板台 bL6GJbaxsI）：放大后只许上下滚。阅读习惯类设置，
/// 跨书生效（横屏放大读一本，下一本照样想锁）；随 Profile、可同步。视口参数怎么从它
/// 派生见 `pdf_horizontal_scroll_lock.dart`。
const PrefKey<bool> kPdfLockHorizontalScrollPref = PrefKey<bool>(
  'pdf_lock_horizontal_scroll',
  defaultValue: false,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 没有字幕时间时的句子音频（拍板台 lmJyeqpCaO）：无字幕轨视频（galgame 实况、硬字幕）
/// 做画面 OCR 查词制卡时句子音频怎么截。值是 [UntimedSentenceAudioMode.wireName]
/// （`off` 默认 = 只附静图 / `fixed_window` / `voice_detection`），未知值读回 `off`。
/// 普通制卡设置：随 Profile、可同步。
final PrefKey<String> kMiningUntimedAudioModePref = PrefKey<String>(
  'mining_untimed_audio_mode',
  defaultValue: UntimedSentenceAudioMode.off.wireName,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 上一项的固定窗口长度 / 人声检测最长上限（毫秒）。存用户拖到的值，读出时由
/// `normalizeUntimedSentenceAudioWindowMs` 规整进 2–15 秒、按秒取整。
const PrefKey<int> kMiningUntimedAudioWindowMsPref = PrefKey<int>(
  'mining_untimed_audio_span_ms',
  defaultValue: kUntimedSentenceAudioWindowDefaultMs,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 有声书「图片暂停」：播放时遇到插图自动暂停的秒数（0 = 关，上限
/// `kAudiobookImagePauseSecMax`）。全局设置，所有书共用（拍板台 SKqOPc00k6 选 a）；
/// 此前按书存在 `audiobook_playback_settings.image_pause_sec`（冻结列，不再读写），
/// 首次启动由 `PreferencesRepository.settleAudiobookImagePauseGlobal` 接续。键名不能以
/// `audiobook_image_pause_` 开头：那是 v183 退役的逐书键族前缀，写它直接抛。随 Profile、
/// 可同步（与「返回原位置」跳转距离等其余全局听书设置同一策略）。
const PrefKey<int> kAudiobookImagePauseSecPref = PrefKey<int>(
  'audiobook_pause_on_image_sec',
  defaultValue: kAudiobookImagePauseSecDefault,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 有声书「往回跳时用原速重听」：倍速高于 1× 时往回跳一小段（不到「返回原位置的跳转
/// 距离」），跳到的那一句按 1× 播，念完这句恢复倍速。随 Profile、可同步。
///
/// 默认关：没开过它的人只会看到「倍速突然没了」（BUG-6791）。
const PrefKey<bool> kAudiobookRelistenNormalSpeedPref = PrefKey<bool>(
  'audiobook_relisten_normal_speed',
  defaultValue: false,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 统一更新提醒（v101）每个域一个「要不要提醒」开关，键名冻结在
/// [UpdateFeedKind.enabledPrefKey]。按 [UpdateFeedKind.values] 穷举派生：新增一个域
/// 自动带上类型化登记，不再往 `kKnownPreferenceKeys` 手加名字（PR #4716 给小说插件域
/// 手加一个名字，把那份只减不增的名单顶破了上限）。默认全开（装了订阅功能就是想被告知）；
/// [PrefPolicy.profile]——与登记前按名字兜底的生效策略相同（名字不命中任何形状规则）。
final Map<UpdateFeedKind, PrefKey<bool>> kUpdateFeedEnabledPrefs =
    Map<UpdateFeedKind, PrefKey<bool>>.unmodifiable(
      <UpdateFeedKind, PrefKey<bool>>{
        for (final UpdateFeedKind feed in UpdateFeedKind.values)
          feed: PrefKey<bool>(
            feed.enabledPrefKey,
            defaultValue: true,
            policy: PrefPolicy.profile,
            kind: PrefKind.setting,
          ),
      },
    );

/// [feed] 域的提醒开关（[kUpdateFeedEnabledPrefs]，穷举派生、恒有值）。
PrefKey<bool> updateFeedEnabledPref(UpdateFeedKind feed) =>
    kUpdateFeedEnabledPrefs[feed]!;

/// 更新提醒的系统通知总开关（键名冻结在 [kUpdateSystemNotificationsPref]）：关掉后仍照常
/// 投递、照常出红点，只是不弹系统通知。默认开；策略同 [kUpdateFeedEnabledPrefs]。
const PrefKey<bool> kUpdateSystemNotificationsEnabledPref = PrefKey<bool>(
  kUpdateSystemNotificationsPref,
  defaultValue: true,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 复习朗读的开关（`SrsReviewTts.encode()` 的 JSON：`{"v":1,"tags":…,"selection":…,
/// "autoplay":…}`，默认 '' = 默认开关；拍板台 YmWT1x57XV，srs_review_tts.dart）：认模板
/// `{{tts}}`、选中文字朗读、自动播放也念朗读键。「没有音频的字段出朗读键」是牌组选项，不在这里。
/// 随 Profile、可同步、进备份设置类（非凭据、与设备无关）。
const PrefKey<String> kSrsReviewTtsPref = PrefKey<String>(
  'srs_review_tts',
  defaultValue: '',
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 歌词显示（设置 › 音乐 › 歌词「显示」分段，歌词页快捷面板同一组键）。与同组存量键
/// （`music_lyrics_show_*` 等，[kKnownPreferenceKeys] 里按默认策略处理）同一策略：随 Profile、
/// 可同步的观感设置。读取 / 规整在 `MusicPreferences.musicLyricsDisplay`。
///
/// 歌词主行字号倍数（0.7–1.6，乘在各布局自己的基准字号上）。
const PrefKey<double> kMusicLyricsFontScalePref = PrefKey<double>(
  'music_lyrics_font_scale',
  defaultValue: 1.0,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 歌词对齐（`KaraokeLyricsAlign.prefValue`：start / center）。
const PrefKey<String> kMusicLyricsAlignPref = PrefKey<String>(
  'music_lyrics_align',
  defaultValue: 'start',
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 非当前行三态（`KaraokeInactiveLines.prefValue`：clear / blur / hidden），取代存量布尔
/// `music_lyrics_blur_inactive`：本键没有行时按旧布尔读（true = blur，false = clear）。
const PrefKey<String> kMusicLyricsInactiveLinesPref = PrefKey<String>(
  'music_lyrics_inactive_lines',
  defaultValue: 'blur',
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 歌词页静态铺图背景（封面 / 自选图片）的模糊强度倍数（0–2；1 = 原来经典样式的模糊，
/// 0 = 不模糊；反馈 z4z3oO-4Il）。
const PrefKey<double> kMusicLyricsBackdropBlurPref = PrefKey<double>(
  'music_lyrics_backdrop_blur',
  defaultValue: 1.0,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 无逐字时间的歌词是否沿整行时间渐进填色。关闭时整句一起点亮。
const PrefKey<bool> kMusicLyricsLineSweepPref = PrefKey<bool>(
  'music_lyrics_line_sweep',
  defaultValue: true,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 逐字高亮：有逐字时间轴时按字擦色；false = 当前行整行一起亮。
const PrefKey<bool> kMusicLyricsSyllableHighlightPref = PrefKey<bool>(
  'music_lyrics_syllable_highlight',
  defaultValue: true,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 点曲目 / 专辑 / 歌单播放时直接打开播放页（反馈 OS0rqfT2Yf）；默认关 = 只在底部播放条里放。
const PrefKey<bool> kMusicPlayOpensPlayerPref = PrefKey<bool>(
  'music_play_opens_player',
  defaultValue: false,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 视频来源里发现音乐（BD 附带的 CD / OST）时先问、直接加入还是不加入：`ask` / `always` /
/// `never`（`MusicAdoptMode`，拍板台 GOQq6K6NOE）。
const PrefKey<String> kMusicAdoptDiscoveredPref = PrefKey<String>(
  'music_adopt_discovered',
  defaultValue: 'ask',
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 不并进本机曲库的已配对设备（配对身份的 JSON 数组；默认空 = 全部并入）。配对本身就是设备
/// 本地的，跟着设备本地。
const PrefKey<String> kMusicDeviceLibraryHiddenPref = PrefKey<String>(
  'music_device_library_hidden',
  defaultValue: '',
  policy: PrefPolicy.local,
  kind: PrefKind.setting,
);

/// 用户订阅及观看记录是设备本地的内容状态，不进入备份、同步或 Profile。
const PrefKey<String> kYoutubeSubscriptionsPref = PrefKey<String>(
  'youtube_subscriptions_json',
  defaultValue: '',
  policy: PrefPolicy.local,
  kind: PrefKind.state,
);

/// YouTube 在线视频元数据补取的失败退避记录（JSON：bookUid → 失败次数 / 下次重试时刻）。
/// 设备本地的网络 / 下架观察状态，不进入备份、同步或 Profile。
const PrefKey<String?> kYoutubeMetadataBackfillBackoffPref = PrefKey<String?>(
  kYoutubeMetadataBackfillBackoffPrefKey,
  defaultValue: null,
  policy: PrefPolicy.local,
  kind: PrefKind.state,
  codec: PrefRawStringCodec(),
);

/// 上次打不开的 IPTV 频道（JSON：bookUid → 毫秒时刻）。这台设备 / 这条网络上的观察
/// 结果，不进入备份、同步或 Profile；读写只经 `IptvUnavailableChannels`。
const PrefKey<String> kIptvUnavailableChannelsPref = PrefKey<String>(
  'iptv_unavailable_channels_json',
  defaultValue: '',
  policy: PrefPolicy.local,
  kind: PrefKind.state,
);

/// 只记录用户手动选择的库页签，设备本地状态，不随配置同步。
enum LibraryLanding {
  music(
    PrefKey<String>(
      'music_last_library_section',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
  ),
  video(
    PrefKey<String>(
      'video_last_library_section',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
  ),
  game(
    PrefKey<String>(
      'game_last_library_section',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
  );

  const LibraryLanding(this.key);
  final PrefKey<String> key;
}

/// 有声书歌词模式的全屏歌词动画用哪个样式（[LyricVisualizerMode.prefValue]），与音乐分开记：
/// 念台词默认用群唱（聊天气泡）。字号 / 强度 / 背景 / 各样式参数与音乐共用一份。
const PrefKey<String> kAudiobookVisualizerModePref = PrefKey<String>(
  'audiobook_visualizer_mode',
  defaultValue: 'cappella',
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 有声书全屏歌词动画：每本书随机换一个样式。
const PrefKey<bool> kAudiobookVisualizerRandomPref = PrefKey<bool>(
  'audiobook_visualizer_random',
  defaultValue: false,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 制卡「作品名标签挂在分类标签下」的本安装出厂判定（`nested` = 新装默认开启，
/// `flat` = 存量老用户升级保留关闭，空串 = 尚未判定）。
///
/// 描述这台设备这次安装的出厂基线，不得随备份 / 推荐包 / 同步 / Profile 快照出境；
/// 恢复带设置的备份时由 [PrefPolicy.installScopedLocal] 策略自动清除，下次启动按恢复后的
/// 数据重判。实际开关仍落在 `kAnkiSettingsPrefKey`（`:popup` 独立进程直读它），本键只由
/// 主进程启动判定读写，不抬跨进程水位。
const PrefKey<String> kAnkiTagNestTitleInstallDefaultPref = PrefKey<String>(
  'anki_tag_nest_title_install_default',
  defaultValue: '',
  policy: PrefPolicy.installScopedLocal,
  kind: PrefKind.state,
);

/// 双语字幕（每句两行）播放时怎么拆成主副：`VideoBilingualSplitMode.name`
/// （拍板 3g6YdW5W91-rest，默认不拆）。
const PrefKey<String> kVideoBilingualSplitPref = PrefKey<String>(
  'video_bilingual_split',
  defaultValue: 'none',
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 播放器「字幕」面板里主 / 副字幕折叠行上次是展开还是收起（拍板 3g6YdW5W91-rest）。面板
/// 记忆，不随 Profile、不跨设备。
const PrefKey<bool> kVideoPrimarySubtitleSectionExpandedPref = PrefKey<bool>(
  'video_primary_subtitle_section_expanded',
  defaultValue: false,
  policy: PrefPolicy.unscoped,
  kind: PrefKind.state,
);
const PrefKey<bool> kVideoSecondarySubtitleSectionExpandedPref = PrefKey<bool>(
  'video_secondary_subtitle_section_expanded',
  defaultValue: false,
  policy: PrefPolicy.unscoped,
  kind: PrefKind.state,
);

/// app 侧固定键与键族的登记（见文件头）。
final List<PrefKeyDef> kAppPrefKeyDefs = <PrefKeyDef>[
  for (final LibraryLanding landing in LibraryLanding.values) landing.key,
  kAnkiTagNestTitleInstallDefaultPref,
  kDesktopCloseToTrayPref,
  kVideoBilingualSplitPref,
  kVideoPrimarySubtitleSectionExpandedPref,
  kVideoSecondarySubtitleSectionExpandedPref,
  kLearningAudioDuckOthersPref,
  kSrsRebuildAskedPref,
  kYoutubeSubscriptionsPref,
  kYoutubeMetadataBackfillBackoffPref,
  kIptvUnavailableChannelsPref,
  kFloatingBallSizePref,
  kFloatingBallIdleOpacityPref,
  kPdfLockHorizontalScrollPref,
  kAudiobookVisualizerModePref,
  kAudiobookVisualizerRandomPref,
  kMiningUntimedAudioModePref,
  kMiningUntimedAudioWindowMsPref,
  kMusicLyricsFontScalePref,
  kMusicLyricsAlignPref,
  kMusicLyricsInactiveLinesPref,
  kMusicLyricsSyllableHighlightPref,
  kMusicLyricsLineSweepPref,
  kMusicPlayOpensPlayerPref,
  kMusicAdoptDiscoveredPref,
  kMusicDeviceLibraryHiddenPref,
  kMusicPlaylistSortPref,
  kMusicLyricsBackdropBlurPref,
  kAudiobookImagePauseSecPref,
  kAudiobookRelistenNormalSpeedPref,
  kPopupHeaderButtonsPref,
  kPopupHeaderOverflowWrapPref,
  kPopupNavTabsPref,
  kPopupNavLeftPref,
  kPopupNavPositionPref,
  kPopupNavSizePref,
  kPopupNavDictionariesPref,
  kPopupNavEntriesPref,
  kPopupNavEndsPref,
  // ── 路径类键（第 3 批 D2）：值在库里存逻辑路径文本，形态见 pref_path_shapes.dart ──
  // 策略 / 类别与登记前的生效值相同（未登记键 = 随 Profile 的设置，名字命中「不可移植」
  // 形状的按 profileUnsynced），只是补上形态。
  // 下载根两键在 SyncRepository.prefKeyDefs、字体 / 发音库 / 音频来源配置在
  // backupContentPrefKeyDefs 登记。
  ..._pathPrefKeyDefs,
  ...kUpdateFeedEnabledPrefs.values,
  kUpdateSystemNotificationsEnabledPref,
  kSrsReviewTtsPref,
  kSubtitleFormatChoicePref,
  kSubtitleMissingChoicePref,
  PrefKey<String>(
    kTtsLanguageVoicesPref,
    defaultValue: '',
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    kSentenceTtsVoicePref,
    defaultValue: '',
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    kSentenceTtsLanguageVoicesPref,
    defaultValue: '',
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
  ),
  // 可视化样式规则表（JSON，键名冻结在 [dictStyleRulesPrefKey]）与 app 自更新检查结果缓存
  // （JSON，键名冻结在 [updateCheckCachePrefKey]）。两者原先经不带 k 前缀的常量读写，登记
  // 守卫的旧解析器看不见，一直没登记（PR #4818 键名解析收成一套后扫出）。策略都取登记前
  // 按名字兜底的生效策略，行为不变：样式规则不命中任何形状规则 → [PrefPolicy.profile]；
  // 更新缓存命中 `update_` 设备通道前缀（不跨设备同步、不随 Profile）→ [PrefPolicy.unscoped]。
  PrefKey<String>(
    dictStyleRulesPrefKey,
    defaultValue: '',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  // 词典翻阅里隐藏的键前缀（spec 2026-12-10-mdx-browse-mode D17）：`{词典名: [前缀, ...]}`
  // JSON。按词典配置的阅读偏好，随 Profile；设置界面在第 4 批。
  PrefKey<String>(
    'dict_browse_hidden_key_prefixes',
    defaultValue: '',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  // 词典翻阅的页面与阅读偏好（spec 2026-12-10-mdx-browse-mode §7.4），随 Profile。
  // 「打开词典页时」只有手机读。
  PrefKey<String>(
    'dict_browse_open_mode',
    defaultValue: 'lookup',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'dict_browse_default_dictionary',
    defaultValue: '',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'dict_browse_match_mode',
    defaultValue: 'prefix',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<double>(
    'dict_browse_font_scale',
    defaultValue: 1.0,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  // 已停用（2026-12-24 起排向按词典声明呈现，不给切换）：旧版用户设过「竖排」的词典名单与
  // 总开关，只在启动时读来给这些词典补上竖排标记（carryOverVerticalDictionaries）。
  PrefKey<bool>(
    'dict_browse_vertical_enabled',
    defaultValue: true,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'dict_browse_vertical_dictionaries',
    defaultValue: '',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  // Galgame 文本窗的续行缩进（字宽倍数，-4..4），与同族 gal_hook_text_* 一起进样式预设；
  // gal_hook 前缀是不可移植设置（non_portable_setting_shape.dart），随 Profile、不跨设备同步。
  PrefKey<double>(
    'gal_hook_text_continuation_indent',
    defaultValue: 0.0,
    policy: PrefPolicy.profileUnsynced,
    kind: PrefKind.setting,
  ),
  // Galgame 文本窗平时怎么收起（0 一直显示 / 1 变淡 / 2 隐藏），同族同策略。
  PrefKey<int>(
    'gal_hook_text_idle_mode',
    defaultValue: 0,
    policy: PrefPolicy.profileUnsynced,
    kind: PrefKind.setting,
  ),
  // Galgame 文本窗的文字方向（'horizontal' / 'vertical-rl'），同族同策略。
  PrefKey<String>(
    'gal_hook_text_direction',
    defaultValue: 'horizontal',
    policy: PrefPolicy.profileUnsynced,
    kind: PrefKind.setting,
  ),
  // 游戏资料源 IGDB / SteamGridDB：默认关；开关与凭据都只对这台设备成立，不同步、不进备份。
  PrefKey<bool>(
    'galgame_igdb_enabled',
    defaultValue: false,
    policy: PrefPolicy.deviceVisible,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'galgame_igdb_client_id',
    defaultValue: '',
    policy: PrefPolicy.localCredential,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'galgame_igdb_client_secret',
    defaultValue: '',
    policy: PrefPolicy.localCredential,
    kind: PrefKind.setting,
  ),
  PrefKey<bool>(
    'galgame_steamgriddb_enabled',
    defaultValue: false,
    policy: PrefPolicy.deviceVisible,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'galgame_steamgriddb_api_key',
    defaultValue: '',
    policy: PrefPolicy.localCredential,
    kind: PrefKind.setting,
  ),
  // 制卡：游戏动图保留原画分辨率 / 视频卡静态封面合成选中的主副字幕，随 Profile。
  PrefKey<bool>(
    'gal_mining_animated_original',
    defaultValue: false,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<bool>(
    'video_mining_screenshot_subtitles',
    defaultValue: false,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  // SRS 捐赠的词与查词数据（docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C」），与其余
  // srs_donation_* 同粒度（跟随 Profile、非凭据）：选择（SrsDonationContentChoice 下标，
  // 0 = 还没选）、已捐赠者的提示已处理、内容文件里只留卡片 id 的排除牌组（JSON 字符串数组）。
  PrefKey<int>(
    'srs_donation_content_choice',
    defaultValue: 0,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<bool>(
    'srs_donation_content_prompted',
    defaultValue: false,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'srs_donation_content_excluded_decks',
    defaultValue: '',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    updateCheckCachePrefKey,
    defaultValue: '',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  PrefKey<String>(
    'update_manifest_signed_at',
    defaultValue: '',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  // ── 固定键：不随 Profile 的本安装状态、凭据 ──────────────────────────────
  // qBittorrent WebUI 连接配置：{host, port, username, password} JSON，密码明文。
  PrefKey<String>(
    'qb_connection_config',
    defaultValue: '',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  // 手动 HTTP 代理登录名；密码由 `password` 形状兜底命中，两者都不得随备份出境。
  PrefKey<String>(
    'network_proxy_username',
    defaultValue: '',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'video_anidb_username',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'video_anidb_password',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'video_anidb_udp_api_key',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  // 第三方服务 API key（都被 `api_key` 子串覆盖，显式列出以便审计时一眼看全）。
  PrefKey<String>(
    'yomitan_api_key',
    defaultValue: '',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'jimaku_api_key',
    defaultValue: '',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'video_subtitle_subdl_api_key',
    defaultValue: '',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'manga_cloud_ocr_api_key',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'video_scraper_tmdb_api_key',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'music_acoustid_api_key',
    defaultValue: '',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'video_metadata_fanart_api_key',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'video_metadata_bangumi_token',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'video_metadata_douban_authorized_token',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  // Bangumi 追番同步 access token（media_tracking_service.dart）。此前只靠
  // `token` 子串兜底才被拦——形状兜底是防漏网的最后一道，真凭据必须点名
  //（apikey 同步设定重设计 2026-08-17：名单对称性审计）。
  PrefKey.untyped(
    'media_tracking_bangumi_access_token',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  // 授权端点可能是私有服务 URL，也可能携带 query credential；它的名字没有
  // token/api_key 形状，必须显式点名，避免备份/Profile 分享时旁路出境。
  PrefKey.untyped(
    'video_metadata_douban_authorized_endpoint',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'active_profile_id',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  // 绑定临时切换前用户自己选的配置 id：与 active_profile_id 同族。
  PrefKey.untyped(
    'profile_fallback_id',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  PrefKey<bool>(
    'first_time_setup',
    defaultValue: true,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  // 新手引导完成标志与 first_time_setup 同族：描述本安装的状态，不随 Profile 切换。
  PrefKey<bool>(
    'onboarding_completed',
    defaultValue: true,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  PrefKey<bool>(
    'onboarding_finished',
    defaultValue: true,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  PrefKey<bool>(
    'onboarding_home_card_dismissed',
    defaultValue: false,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  // 「下载 → 浏览」一次性搬迁提示的已处理标记：同族。进快照的话，切到一个
  // 标记落地前建的老 Profile 会把它删掉，关着浏览的用户又被提示一遍。
  PrefKey<bool>(
    'browse_moved_notice_handled',
    defaultValue: false,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  // 已删除的「库页现在默认封面网格」一次性提示的已处理标记（BUG-5060，不再读写）：
  // 存量库里还留着这一行，仍按同族排除，免得把描述本安装的死键带进 Profile 快照。
  PrefKey.untyped(
    'library_layout_default_notice_handled',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  // BT / 磁力下载的 P2P 说明「不再提示」：同族（描述本安装看过说明，不随
  // Profile 切换重新弹出）。
  PrefKey<bool>(
    'p2p_download_notice_dismissed',
    defaultValue: false,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  // 「已收进托盘」一次性系统通知提示过了：同族（描述本安装见过提示，不随 Profile
  // 切换重新弹出）。
  PrefKey<bool>(
    'desktop_tray_hint_shown',
    defaultValue: false,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  // 「词典格式可以升级」提示的「以后再说」：描述本机词典目录的状态，同族。
  PrefKey<bool>(
    'dict_format_upgrade_prompt_dismissed',
    defaultValue: false,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  PrefKey<bool>(
    'game_resource_notice_dismissed',
    defaultValue: false,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  // 复习页旧 Lapis 迁移横幅的「不再提醒」：同族。进快照的话，切到这个键落地前建的
  // 老 Profile（含媒体绑定的临时切换）会把它删掉，横幅下次启动又弹出来。
  PrefKey<bool>(
    kSrsLapisMigrationReminderPrefKey,
    defaultValue: true,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  // 封面模式迁到片段默认的一次性标记：同族。进快照的话，切 Profile 会把旧值 gif
  // 带回来，下次启动迁移重跑，把用户此后自己选的 GIF 又改成片段。
  PrefKey.untyped(
    'mining_image_mode_install_default',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  // 「工具栏样式强制悬浮」一次性迁移标记：同族（迁移本身会改写各 Profile 快照
  // 里的 reader_toolbar_style，标记只描述本安装）。
  PrefKey<bool>(
    PreferencesRepository.readerToolbarStyleFloatingMigratedKey,
    defaultValue: false,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  PrefKey.untyped(
    kVideoOnlineServicesSetupDismissedPref,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  PrefKey<int>(
    'current_home_tab_index',
    defaultValue: 0,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  // 宽屏导航 rail 的展开 / 收起记的是本机窗口布局，与 current_home_tab_index
  // 同族；进快照的话切 Profile 会把侧栏忽宽忽窄地翻过去。
  PrefKey<String>(
    'nav_rail_expanded',
    defaultValue: '',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  PrefKey.untyped(
    'startup_default_dictionary_tab',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'app_ui_scale',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'app_ui_scale_mode',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'app_locale',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  // E-ink mode describes the physical display the app is running on (same
  // family as app_ui_scale), never a per-profile reading preference —
  // snapshotting it would flip the whole app's colors on profile switch.
  PrefKey.untyped(
    'eink_mode',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  // 墨水屏「每 N 页全刷」的间隔 / 方式：同样描述这块屏幕（厂商通道可不可用是
  // 设备属性），与 eink_mode 同族。
  PrefKey.untyped(
    'eink_full_refresh_interval',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'eink_full_refresh_method',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'last_selected_deck',
    defaultValue: 'Default',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  PrefKey.untyped(
    'last_selected_dictionary_format',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  PrefKey.untyped(
    'last_selected_model',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  PrefKey<bool>(
    'update_never_remind',
    defaultValue: false,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  PrefKey<bool>(
    'update_auto_install',
    defaultValue: false,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  // 扩展后台自动更新与 update_auto_install 同族：扩展装在本机、不分 Profile，
  // 切 Profile 把安装策略翻掉没有意义。
  PrefKey.untyped(
    kMihonExtensionAutoUpdatePref,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  PrefKey<bool>(
    'update_beta_channel',
    defaultValue: false,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  // HBK-AUDIT-045: keep ALL update-channel/policy keys app-global so the
  // debug channel isn't asymmetrically profile-scoped vs the others.
  PrefKey<bool>(
    'update_debug_channel',
    defaultValue: false,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  // The app-wide network proxy (TODO-871; the only proxy setting since the
  // download-specific mode was folded into it) describes this device's
  // network, not a reading profile — never per-profile snapshot.
  PrefKey<String>(
    'update_custom_proxy',
    defaultValue: '',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  PrefKey<bool>(
    'network_proxy_p2p_enabled',
    defaultValue: false,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'network_proxy_p2p_mode',
    defaultValue: '',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  // BUG-1980 同族：出口模式（自动/直连/手动）描述的是这台设备的网络，地址已经是
  // 设备本地的，模式却跟着 Profile 走 = 切一次 Profile 就把全局网络出口翻掉，
  // 事后极难归因。
  PrefKey<String?>(
    'network_proxy_mode',
    defaultValue: null,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  // GitHub 加速镜像开关同族：描述的是这台设备所处的网络 / 安全软件环境，跟着
  // Profile 走会让切 Profile 悄悄改掉下载出口。
  PrefKey<bool>(
    'network_github_mirrors_enabled',
    defaultValue: true,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  // 更新下载源与 update_beta_channel / update_debug_channel / update_auto_install
  // 同族（HBK-AUDIT-045：所有更新通道/策略键保持 app-global）。
  PrefKey<String>(
    'update_download_source',
    defaultValue: 'auto',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  // 截图目录与 download_save_root 同族同理：它描述的是这台设备的磁盘，不是阅读
  // Profile。随 Profile 走会让切 Profile 后截图落到本机不存在的路径上。
  // 去向枚举（对话框/剪贴板/目录）是真偏好，照常随 Profile。
  PrefKey<String>(
    kVideoScreenshotDirectoryPref,
    defaultValue: '',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    kObsoleteGalgameUpscalingModePrefKey,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  // TODO-855: the monotonic prefs-version counter is the cross-process signal
  // the :popup process reads to decide whether to refresh its warm-reuse
  // pref cache. It must stay app-global and monotonic — snapshotting it
  // into a profile (and restoring/wiping it on profile switch) would make
  // the counter non-monotonic and break change detection.
  PrefKey.untyped(
    PreferencesRepository.prefsVersionKey,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  PrefKey<String>(
    'network_proxy_password',
    defaultValue: '',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.setting,
  ),
  // 视频归档标记的同步账本（fushi_core `video_archive_marks.dart`，拍板台
  // design-video-archive-sync-ask1）：设备本地，跨设备只走归档标记清单。
  kVideoArchiveMarksPrefKey,
  // ── 动态键族 ───────────────────────────────────────────────────────────
  // BUG-1018 (A4) / BUG-1317 / BUG-1488：按条目的书名改名是**内容**不是阅读偏好，持久形态
  // `src:<sourceId>:override_title://<mediaIdentifier>`（旧形态
  // `src:<sourceId>:override_title://<sourceId>/<uniqueKey>` 在读时回退迁移前并存），所以按
  // [kOverrideTitleKeyMarker] 子串认：不进 Profile 快照（改名跨 Profile 可见），备份不归
  // 设置类别（不勾设置导出时改名不丢），互联 host 清单与合并导入也认作内容。
  PrefKeyFamily.untyped(
    marker: kOverrideTitleKeyMarker,
    policy: PrefPolicy.content,
    kind: PrefKind.setting,
  ),
  // 导入记忆 `<uniqueKey>/last_picked_file`：这台设备上次选的文件路径，不随 Profile。
  PrefKeyFamily.untyped(
    suffix: '/last_picked_file',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  PrefKeyFamily.untyped(
    prefix: 'current_source/',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  // 合集详情页每合集排序偏好：键里是本机合集自增 id（设备本地状态），换
  // Profile 不该剪掉或串到别的合集上。
  PrefKeyFamily.untyped(
    prefix: 'collection_detail_sort_',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  // 每本书独立记忆的歌词模式：按书的阅读状态，不是
  // 阅读偏好。进快照的话切 Profile（进出歌词模式本身就会切到 lyrics 媒体类型
  // 的 Profile）会把这本书刚写下的模式剪掉或换回旧值。
  PrefKeyFamily.untyped(
    prefix: kLyricsModeBookPrefDbPrefix,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  // 库页顶部页签的用户顺序与底栏模块顺序同族：描述这台设备的入口布局。进快照
  // 的话切 Profile 会把刚排好的顺序剪掉或换回旧值。
  PrefKeyFamily.untyped(
    prefix: kSectionTabOrderPrefKeyPrefix,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  PrefKeyFamily.untyped(
    prefix: kLibraryManualOrderPrefKeyPrefix,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  PrefKeyFamily<String>(
    prefix: kTtsLanguageVoicesParkedPrefix,
    defaultValue: '',
    policy: PrefPolicy.local,
    kind: PrefKind.state,
  ),
  PrefKeyFamily<String>(
    prefix: kSentenceTtsVoiceParkedPrefix,
    defaultValue: '',
    policy: PrefPolicy.local,
    kind: PrefKind.state,
  ),
  PrefKeyFamily<String>(
    prefix: kSentenceTtsLanguageVoicesParkedPrefix,
    defaultValue: '',
    policy: PrefPolicy.local,
    kind: PrefKind.state,
  ),
  PrefKeyFamily.untyped(
    prefix: kMiningTtsFallbackVoiceProfilePrefKeyPrefix,
    policy: PrefPolicy.local,
    kind: PrefKind.state,
  ),
  PrefKeyFamily.untyped(
    prefix: kMusicScanParserRevisionPrefKeyPrefix,
    policy: PrefPolicy.local,
    kind: PrefKind.state,
  ),
  PrefKeyFamily.untyped(
    prefix: kSrsDayRolloverPendingPrefKeyPrefix,
    policy: PrefPolicy.local,
    kind: PrefKind.state,
  ),
  PrefKeyFamily.untyped(
    prefix: kSrsDayRolloverSeenPrefKeyPrefix,
    policy: PrefPolicy.local,
    kind: PrefKind.state,
  ),
  // JSON：`sync_online_library_peer:<设备 id>`——互联 host 的在线源条目清单信箱
  // （`OnlineLibraryMailbox.keyPrefix`，fushi_engine `online_library_sync.dart`，拍板台
  // mY5VWg1nD-）。设备本地（偏好键登记表的设备本地键族）。
  PrefKeyFamily.untyped(
    prefix: OnlineLibraryMailbox.keyPrefix,
    policy: PrefPolicy.local,
    kind: PrefKind.state,
  ),
  PrefKeyFamily.untyped(
    prefix: 'media_source_secret_',
    policy: PrefPolicy.credentialOnly,
    kind: PrefKind.state,
  ),
  // JSON：单游戏 gal 制卡设置覆盖层（后缀 = galgames.id，GalGameMiningOverrides，
  // 反馈 3dRZdakRdJ）。没覆盖的项跟随全局 gal_mining_* 键。
  PrefKeyFamily.untyped(
    prefix: 'gal_mining_overrides::',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  // `src:<来源 uniqueKey>:<设置名>`（`dbSourcePrefKey`）：每个来源自己起名的设置，上百个，
  // 还没逐个登记。这是开放命名空间而不是内容键族——末段是**键名**不是内容标识，所以名字
  // 形状兜底照常管着它（哪个来源写了 `…:api_token` / `…:cache_dir` 不会因此出境或同步）。
  // 落在里面的内容键各有自己的声明：书名改名（`override_title://` 族）、每本书的歌词模式
  // （`kLyricsModeBookPrefDbPrefix` 族）、字体目录（`backupContentPrefKeyDefs`）。
  PrefKeyFamily.openNamespace(
    prefix: 'src:',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKeyFamily.untyped(
    suffix: kTrackingSeriesMergeDeclinedPrefSuffix,
    policy: PrefPolicy.local,
    kind: PrefKind.state,
  ),
  // 拍板 KVaud-OVEf：制卡句子音频编码格式（'aac' 默认 / 'mp3'）。与音频质量档同属
  // 制卡偏好：随 Profile、可同步。值域见 `SentenceAudioFormat.prefValue`。
  PrefKey<String>(
    'mining_audio_format',
    defaultValue: 'aac',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  // ── 旧的单份自定义主题（TODO-930 前的 11 个平铺键）─────────────────────────
  // 现在只读：首次读时迁成 `custom_themes` 列表里的一条，之后不再写（theme_notifier.dart
  // 「Custom theme prefs」）。随 Profile、可同步，与登记前按缺省策略生效的一致。颜色键
  // 0 = 没设（`_colorPref`）。
  PrefKey<int>(
    'custom_theme_seed',
    defaultValue: kCustomThemeDefaultSeed,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<bool>(
    'custom_theme_dark',
    defaultValue: false,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<int>(
    'custom_theme_font_color',
    defaultValue: 0,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<int>(
    'custom_theme_bg_color',
    defaultValue: 0,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<int>(
    'custom_theme_selection_color',
    defaultValue: 0,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<int>(
    'custom_theme_primary_color',
    defaultValue: 0,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<int>(
    'custom_theme_secondary_color',
    defaultValue: 0,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<int>(
    'custom_theme_tertiary_color',
    defaultValue: 0,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<int>(
    'custom_theme_container_color',
    defaultValue: 0,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<int>(
    'custom_theme_sentence_audio_color',
    defaultValue: 0,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<int>(
    'custom_theme_link_color',
    defaultValue: 0,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  // ── Discord 动态（docs/specs/2026-11-28-discord-presence.md）─────────────
  // 普通设置：随 Profile、可同步、进备份。私密 / 上锁 / NSFW 不发是硬规则，不是偏好。
  // 总开关默认关（拍板 pr4659）。
  PrefKey<bool>(
    'discord_presence_enabled',
    defaultValue: false,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'discord_presence_detail',
    defaultValue: 'full',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'discord_presence_name',
    defaultValue: 'fushi',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<String>(
    'discord_presence_kinds_off',
    defaultValue: '',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<bool>(
    'discord_presence_cover',
    defaultValue: true,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<bool>(
    'discord_presence_elapsed',
    defaultValue: true,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey<bool>(
    'discord_presence_buttons',
    defaultValue: true,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  // 「检测到 Discord 在运行，可以开启」提示弹过没有：本安装的状态，不随 Profile 切换
  // （切 Profile 不该再弹一次）。
  PrefKey<bool>(
    'discord_presence_offer_shown',
    defaultValue: false,
    policy: PrefPolicy.unscoped,
    kind: PrefKind.state,
  ),
  // 歌曲衔接 off / crossfade / automix（MusicTransitionMode.wire）；没存过为 null，按
  // music_crossfade_ms 推。
  PrefKey<String?>(
    'music_transition_mode',
    defaultValue: null,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  // Fushi 复习「制卡后自动按词频重排新卡」，只排「新卡顺序 = 按位置」的牌组
  // （SrsAutoRepositioner）；与 AnkiSettings.autoRepositionEnabled 互相独立。
  PrefKey<bool>(
    'srs_auto_reposition',
    defaultValue: false,
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
];

/// 路径类偏好键。另有两处登记带形态：下载根两键在 `SyncRepository.prefKeyDefs`（设备本地），
/// 字体目录 / 旧字体列表 / 本地发音库清单 / 音频来源配置在 `backupContentPrefKeyDefs`
/// （备份内容通道，`backup_service.dart`）——一个键只在一处登记。
final List<PrefKeyDef> _pathPrefKeyDefs = <PrefKeyDef>[
  // 外部 mokuro 程序的位置，漫画 OCR 会直接启动它：是本机装在哪的事实，不随 Profile 走——
  // 否则一份外来的 Profile 文件就能换掉要启动的程序（BUG-6457）。
  PrefKey<String>(
    'manga_external_mokuro_path',
    defaultValue: '',
    policy: PrefPolicy.unscoped,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'local_audio_db_path',
    policy: PrefPolicy.profileUnsynced,
    kind: PrefKind.setting,
    pathShape: kLocalAudioDbPathShape,
  ),
  PrefKey.untyped(
    'galgame_library',
    policy: PrefPolicy.profileUnsynced,
    kind: PrefKind.setting,
    pathShape: kLegacyGalgameLibraryPathShape,
  ),
  PrefKey.untyped(
    'video_remote_subtitle',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
    pathShape: kVideoRemoteSubtitlePathShape,
  ),
  // JSON map `{remoteSubtitleKey: RemoteSubtitleChoiceDescriptor.toJson}`：远端视频按集
  // 记下的字幕选择附带的轨描述（语言 + 标题 + 文本 / 图形，或 host 外挂字幕的尾巴），
  // 带着它描述的选择值；远端合集里没选过字幕的成员按它沿用兄弟成员最近的选择
  // （BUG-5464）。值里没有路径，不需要 pathShape。
  PrefKey<String>(
    'video_remote_subtitle_descriptor',
    defaultValue: '',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
  ),
  PrefKey.untyped(
    'video_remote_subtitle_files',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
    pathShape: kVideoRemoteSubtitleFilesPathShape,
  ),
];
