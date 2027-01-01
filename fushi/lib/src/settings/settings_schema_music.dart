import 'dart:async';

import 'package:fushi/src/models/module_id.dart' show ModuleId;
import 'package:fushi/src/media/music/metadata/music_scrape_service.dart';
import 'package:fushi/src/media/music/mpv_music_output_backend.dart';
import 'package:fushi/src/media/music/music_adopt_offers.dart';
import 'package:fushi/src/media/music/music_adopt_prompt.dart';
import 'package:fushi/src/media/music/music_crossfade.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/music/music_resume.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_gate.dart';
import 'package:fushi/src/pages/implementations/music/music_audio_effects_page.dart';
import 'package:fushi/src/pages/implementations/music/music_quality_sheet.dart'
    show musicPluginQualityLabel;
import 'package:fushi_music/fushi_music.dart' show MusicPluginQuality;
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_page_reset.dart'
    show settingsSectionModifiedSummary;
import 'package:fushi/src/settings/settings_schema_music_lyrics.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 「音乐」一级设置分类（音乐模块，docs/specs/2026-10-23-music-module-design.md §11.1）：
/// 与 music 顶层 tab 同一个模块门。
///
/// 每个分区都有标题（与视频 / 有声书等分类一致；反馈 983broef-P：前三组无标题，
/// 第一个有标题的「识别」要滚下去才看到）。不放「打开曲库」这种跳页捷径——它不是
/// 设置，其他媒体分类也没有，进曲库走底栏 / 侧栏的音乐 tab 这一个主入口。
///
/// 也不放**来源管理**（本地文件夹、插件音源）：视频 / 书 / 漫画 / 有声书的设置分类里
/// 都没有来源或扩展管理，它们只在模块页里（库页导航壳的「来源」「扩展」视图、浏览模块），
/// 设置只管行为与凭据。音乐同理：本地文件夹在曲库页的「导入」视图，在线音源的排序 /
/// 开关与歌词来源在「在线 › 来源」（`MusicOnlineSourcesView`），插件在「在线 › 插件」
/// （`MusicPluginsView`），与其它库页「在线」组同位（拍板台 4GBgF6TrNr）。
/// 服务器曲库（OpenSubsonic / Apple Music 增删、混排开关、串流音质）也不在这里：它和
/// Jellyfin / Plex / Audiobookshelf 一样是用户自填地址的服务器凭据，住设置 › 在线服务 ›
/// 媒体服务器（`services.music_servers`，`buildMusicServersDestination`）。歌词来源留在
/// 这里，对应视频的字幕来源。
MusicPreferences _musicPrefs(SettingsContext c) => MusicPreferences(c.prefs);

MusicCrossfadeAvailability _musicCrossfadeAvailability(SettingsContext c) =>
    musicCrossfadeAvailability(
      c.appModel.musicHost.musicSession.engine.currentSettings,
      platform: musicOutputPlatformOfHost(),
    );

bool _musicCrossfadeChosen(SettingsContext c) =>
    _musicPrefs(c).musicTransitionMode == MusicTransitionMode.crossfade;

SettingsDestination buildMusicDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.music,
    title: t.nav_music,
    summary: t.music_settings_summary,
    // 图标与底栏 / 侧栏同一真值。
    icon: homeNavItemFor(HomeTab.music).icon,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'music.section.playback',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.music_playback_section,
        items: <SettingsItem>[
          SettingsSwitchItem(
            id: 'music.gapless',
            title: t.music_gapless_title,
            subtitle: t.music_gapless_hint,
            icon: FushiIcons.playlist,
            defaultValue: true,
            value: (SettingsContext settingsContext) =>
                _musicPrefs(settingsContext).musicGapless,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.musicHost.setMusicGapless(value);
            },
          ),
          // 点播放直接进播放页（反馈 OS0rqfT2Yf）：默认关，只在底部播放条里放。
          SettingsSwitchItem(
            id: 'music.play_opens_player',
            title: t.music_play_opens_player_title,
            subtitle: t.music_play_opens_player_hint,
            icon: FushiIcons.play,
            defaultValue: false,
            value: (SettingsContext c) => _musicPrefs(c).musicPlayOpensPlayer,
            onChanged: (SettingsContext c, bool value) =>
                _musicPrefs(c).setMusicPlayOpensPlayer(value),
          ),
          // 逐曲断点续播（music_resume.dart）：只影响之后打开的曲目。
          SettingsSegmentedItem<MusicResumeMode>(
            id: 'music.resume_mode',
            title: t.music_resume_mode_title,
            subtitle: t.music_resume_mode_hint,
            icon: FushiIcons.history,
            options: <SettingsSegmentOption<MusicResumeMode>>[
              SettingsSegmentOption<MusicResumeMode>(
                value: MusicResumeMode.off,
                label: t.music_resume_mode_off,
              ),
              SettingsSegmentOption<MusicResumeMode>(
                value: MusicResumeMode.longTracks,
                label: t.music_resume_mode_long_tracks,
              ),
              SettingsSegmentOption<MusicResumeMode>(
                value: MusicResumeMode.all,
                label: t.music_resume_mode_all,
              ),
            ],
            defaultValue: MusicResumeMode.longTracks,
            selected: (SettingsContext c) => _musicPrefs(c).musicResumeMode,
            onChanged: (SettingsContext c, MusicResumeMode v) =>
                c.appModel.musicHost.setMusicResumeMode(v),
          ),
          // 歌曲衔接（设计 §7.2）：交叉淡入 = 双 libmpv 实例、逐样本等功率曲线；智能衔接 = 同一套
          // 执行，位置由分析结果选（music_smart_transition.dart）。独占 / 硬件直出时后端自动
          // 停用（musicCrossfadeAvailability），这里与信号路径面板都标出来。
          SettingsSegmentedItem<MusicTransitionMode>(
            id: 'music.transition',
            title: t.music_transition_title,
            subtitleBuilder: (SettingsContext c) =>
                switch (_musicCrossfadeAvailability(c)) {
                  MusicCrossfadeAvailability.disabledByExclusive =>
                    t.music_crossfade_disabled_exclusive,
                  MusicCrossfadeAvailability.disabledByDirectDevice =>
                    t.music_crossfade_disabled_direct,
                  MusicCrossfadeAvailability.off ||
                  MusicCrossfadeAvailability.available => switch (_musicPrefs(
                    c,
                  ).musicTransitionMode) {
                    MusicTransitionMode.off => t.music_transition_off_hint,
                    MusicTransitionMode.crossfade => t.music_crossfade_hint,
                    MusicTransitionMode.smart => t.music_transition_smart_hint,
                  },
                },
            icon: FushiIcons.playlist,
            options: <SettingsSegmentOption<MusicTransitionMode>>[
              SettingsSegmentOption<MusicTransitionMode>(
                value: MusicTransitionMode.off,
                label: t.music_transition_off,
              ),
              SettingsSegmentOption<MusicTransitionMode>(
                value: MusicTransitionMode.crossfade,
                label: t.music_crossfade_title,
              ),
              SettingsSegmentOption<MusicTransitionMode>(
                value: MusicTransitionMode.smart,
                label: t.music_transition_smart,
              ),
            ],
            defaultValue: MusicTransitionMode.off,
            selected: (SettingsContext c) => _musicPrefs(c).musicTransitionMode,
            onChanged: (SettingsContext c, MusicTransitionMode v) =>
                c.appModel.musicHost.setMusicTransitionMode(v),
          ),
          SettingsSliderItem(
            id: 'music.crossfade_length',
            title: t.music_crossfade_length_title,
            icon: FushiIcons.timer,
            min: 1,
            max: 12,
            divisions: 11,
            defaultValue: kMusicDefaultCrossfadeMs / 1000,
            titleReadout: true,
            commitOnRelease: true,
            visibleParentId: 'music.transition',
            visible: _musicCrossfadeChosen,
            label: (double v) => '${v.round()} s',
            value: (SettingsContext c) =>
                _musicPrefs(c).musicCrossfadeMs / 1000,
            onChanged: (SettingsContext c, double v) =>
                c.appModel.musicHost.setMusicCrossfadeMs(v.round() * 1000),
          ),
          SettingsSwitchItem(
            id: 'music.crossfade_continuous',
            title: t.music_crossfade_continuous_title,
            subtitle: t.music_crossfade_continuous_hint,
            icon: FushiIcons.playlist,
            defaultValue: false,
            visibleParentId: 'music.transition',
            visible: _musicCrossfadeChosen,
            // 处于独占 / 硬件直出时置灰，原因见「歌曲衔接」的副标题。
            enabled: (SettingsContext c) =>
                _musicCrossfadeAvailability(c) ==
                MusicCrossfadeAvailability.available,
            value: (SettingsContext c) =>
                _musicPrefs(c).musicCrossfadeContinuous,
            onChanged: (SettingsContext c, bool value) =>
                c.appModel.musicHost.setMusicCrossfadeContinuous(value),
          ),
          // 在线插件取流音质：本机能用插件音源时出现（自己跑或经互联中继，中继时同样
          // 按这一档向 host 上的插件要流）。媒体服务器的转码码率是另一回事，在设置 ›
          // 在线服务 › 媒体服务器。
          SettingsSegmentedItem<String>(
            id: 'music.plugin_quality',
            visible: (SettingsContext c) => isMusicPluginSourcesUsable,
            title: t.music_quality_plugin_default_title,
            subtitle: t.music_quality_plugin_default_hint,
            icon: FushiIcons.highQuality,
            defaultValue: MusicPluginQuality.lossless.wire,
            options: <SettingsSegmentOption<String>>[
              for (final MusicPluginQuality q in MusicPluginQuality.values)
                SettingsSegmentOption<String>(
                  value: q.wire,
                  label: musicPluginQualityLabel(q),
                ),
            ],
            selected: (SettingsContext c) =>
                c.appModel.musicHost.musicPluginQuality.wire,
            onChanged: (SettingsContext c, String v) => c.appModel.musicHost
                .setMusicPluginQuality(MusicPluginQuality.fromWire(v)),
          ),
        ],
      ),
      // 收进音乐库：视频来源里随发布附带的 CD / OST 要不要收（拍板台 GOQq6K6NOE）。
      SettingsSection(
        id: 'music.section.intake',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.music_intake_section,
        items: <SettingsItem>[
          SettingsSegmentedItem<MusicAdoptMode>(
            id: 'music.adopt_discovered',
            title: t.music_adopt_setting_title,
            subtitle: t.music_adopt_setting_hint,
            icon: FushiIcons.storage,
            defaultValue: MusicAdoptMode.ask,
            options: <SettingsSegmentOption<MusicAdoptMode>>[
              SettingsSegmentOption<MusicAdoptMode>(
                value: MusicAdoptMode.ask,
                label: t.music_adopt_mode_ask,
              ),
              SettingsSegmentOption<MusicAdoptMode>(
                value: MusicAdoptMode.always,
                label: t.music_adopt_mode_always,
              ),
              SettingsSegmentOption<MusicAdoptMode>(
                value: MusicAdoptMode.never,
                label: t.music_adopt_mode_never,
              ),
            ],
            selected: (SettingsContext c) => _musicPrefs(c).musicAdoptMode,
            onChanged: (SettingsContext c, MusicAdoptMode v) async {
              await _musicPrefs(c).setMusicAdoptMode(v);
              unawaited(settlePendingMusicAdoptOffers(c.appModel.database, v));
            },
          ),
        ],
      ),
      // 响度单独成组：ReplayGain 与响度测量都是让不同曲目听起来一样响，不属于播放行为。
      _musicLoudnessSection(),
      _musicOutputSection(),
      // 识别（P4，设计 §8.1）：MusicBrainz 主源；AcoustID 需要用户自己的应用 key（本仓
      // 不内置任何 key），没填时声纹这一步跳过并在这里说明；VGMdb 默认关。
      _musicIdentifySection(),
      // 歌词：显示 / 背景 / 全屏动画 / 来源与行为收在一个带实时预览的子页
      // （settings_schema_music_lyrics.dart，用户 2026-12-10 拍板）。
      SettingsSection(
        id: 'music.section.lyrics',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.music_lyrics_title,
        items: <SettingsItem>[buildMusicLyricsEntryItem()],
      ),
    ],
  );
}

SettingsSection _musicLoudnessSection() => SettingsSection(
  id: 'music.section.loudness',
  presentation: SettingsSectionPresentation.collapsed,
  title: t.settings_music_loudness_section_title,
  summaryBuilder: (SettingsContext c) =>
      settingsSectionModifiedSummary(_musicLoudnessSection(), c),
  items: <SettingsItem>[
    SettingsSwitchItem(
      id: 'music.replaygain',
      title: t.music_replaygain_title,
      subtitle: t.music_replaygain_hint,
      icon: FushiIcons.volumeUp,
      defaultValue: true,
      value: (SettingsContext settingsContext) =>
          _musicPrefs(settingsContext).musicReplayGain,
      onChanged: (SettingsContext settingsContext, bool value) async {
        await settingsContext.appModel.musicHost.setMusicReplayGain(value);
      },
    ),
    SettingsSliderItem(
      id: 'music.replaygain_preamp',
      title: t.music_replaygain_preamp_title,
      subtitle: t.settings_music_replaygain_preamp_hint,
      icon: FushiIcons.volumeUp,
      visibleParentId: 'music.replaygain',
      visible: (SettingsContext c) => _musicPrefs(c).musicReplayGain,
      min: -15,
      max: 15,
      divisions: 30,
      defaultValue: 0,
      titleReadout: true,
      commitOnRelease: true,
      label: (double v) => '${v >= 0 ? '+' : ''}${v.round()} dB',
      value: (SettingsContext c) => _musicPrefs(c).musicReplayGainPreampDb,
      onChanged: (SettingsContext c, double v) =>
          c.appModel.musicHost.setMusicReplayGainPreampDb(v.roundToDouble()),
    ),
    SettingsSwitchItem(
      id: 'music.loudness_scan',
      title: t.music_loudness_scan_title,
      subtitle: t.music_loudness_scan_hint,
      icon: FushiIcons.highQuality,
      defaultValue: true,
      value: (SettingsContext c) => _musicPrefs(c).musicLoudnessScan,
      onChanged: (SettingsContext c, bool value) =>
          c.appModel.musicHost.setMusicLoudnessScan(value),
    ),
    SettingsActionItem(
      id: 'music.loudness_scan_now',
      title: t.music_loudness_scan_now,
      subtitle: t.settings_music_loudness_scan_now_hint,
      icon: FushiIcons.highQuality,
      cli: const SettingsCliAction.tap(),
      onTap: (SettingsContext c) =>
          unawaited(c.appModel.musicHost.musicLoudness.schedule(force: true)),
    ),
  ],
);

SettingsSection _musicOutputSection() => SettingsSection(
  id: 'music.section.output',
  presentation: SettingsSectionPresentation.collapsed,
  title: t.music_output_section,
  summaryBuilder: (SettingsContext c) =>
      settingsSectionModifiedSummary(_musicOutputSection(), c),
  items: <SettingsItem>[
    SettingsSwitchItem(
      id: 'music.exclusive',
      title: t.music_exclusive_title,
      subtitle: t.music_exclusive_hint,
      icon: FushiIcons.verified,
      defaultValue: false,
      value: (SettingsContext c) => _musicPrefs(c).musicExclusiveOutput,
      onChanged: (SettingsContext c, bool value) =>
          c.appModel.musicHost.setMusicExclusiveOutput(value),
    ),
    SettingsActionItem(
      id: 'music.audio_device',
      title: t.music_audio_device_title,
      icon: FushiIcons.volumeUp,
      subtitleBuilder: (SettingsContext c) =>
          _musicPrefs(c).musicAudioDevice == 'auto'
          ? t.music_audio_device_auto
          : _musicPrefs(c).musicAudioDevice,
      cli: SettingsCliAction(
        params: const <SettingsCliParam>[
          SettingsCliParam(
            'device',
            help:
                'mpv audio-device name, e.g. wasapi/{guid}; auto = system default',
          ),
        ],
        run: (SettingsContext c, Map<String, String> args) async {
          await c.appModel.musicHost.setMusicAudioDevice(args['device']!);
          return null;
        },
      ),
      onTap: _pickAudioDevice,
    ),
    // 音效（P5，可选；id 沿用图示均衡器时代）：子页里总开关、预设、均衡 + 前级、
    // 音色、声场、限幅器。任何一项生效即非 bit-perfect（信号路径面板单独标「音效」），
    // 关 / 全部中性时不挂任何滤镜。
    SettingsNavigationItem(
      id: 'music.equalizer',
      title: t.music_effects_title,
      subtitleBuilder: (SettingsContext c) => musicAudioEffectsStatusLabel(
        c.appModel.musicHost.musicAudioEffects,
        c.appModel.musicHost.musicEqPreset,
      ),
      icon: FushiIcons.barChart,
      showIcon: true,
      child: buildMusicAudioEffectsDestination,
    ),
    SettingsSegmentedItem<int>(
      id: 'music.dsd_rate',
      title: t.music_dsd_rate_title,
      subtitle: t.settings_music_dsd_rate_hint,
      icon: FushiIcons.highQuality,
      defaultValue: MusicDsdPcmRate.khz176.hz,
      options: <SettingsSegmentOption<int>>[
        for (final MusicDsdPcmRate r in MusicDsdPcmRate.values)
          SettingsSegmentOption<int>(
            value: r.hz,
            label: '${(r.hz / 1000).toStringAsFixed(1)} kHz',
          ),
      ],
      selected: (SettingsContext c) => _musicPrefs(c).musicDsdPcmRate,
      onChanged: (SettingsContext c, int v) =>
          c.appModel.musicHost.setMusicDsdPcmRate(v),
    ),
  ],
);

SettingsSection _musicIdentifySection() => SettingsSection(
  id: 'music.section.identify',
  presentation: SettingsSectionPresentation.collapsed,
  title: t.settings_music_scrape_section_title,
  summaryBuilder: (SettingsContext c) =>
      settingsSectionModifiedSummary(_musicIdentifySection(), c),
  items: <SettingsItem>[
    SettingsTextItem(
      id: 'music.acoustid_api_key',
      title: t.music_setting_acoustid_key,
      // 随包内置了应用 key 时，这里只是「填自己的 key 覆盖」；没内置（fork / 无 secret
      // 的构建）才说明不填就没有声纹识别。
      subtitle: musicAcoustidBuiltinKeyAvailable
          ? t.music_setting_acoustid_key_builtin_hint
          : t.music_setting_acoustid_key_hint,
      icon: FushiIcons.key,
      secret: true,
      value: (SettingsContext c) => _musicPrefs(c).musicAcoustidApiKey,
      onChanged: (SettingsContext c, String v) =>
          _musicPrefs(c).setMusicAcoustidApiKey(v),
    ),
    SettingsSwitchItem(
      id: 'music.vgmdb',
      title: t.music_setting_vgmdb,
      subtitle: t.music_setting_vgmdb_hint,
      icon: FushiIcons.cloud,
      defaultValue: false,
      value: (SettingsContext c) => _musicPrefs(c).musicVgmdbEnabled,
      onChanged: (SettingsContext c, bool v) =>
          _musicPrefs(c).setMusicVgmdbEnabled(v),
    ),
    SettingsActionItem(
      id: 'music.identify_library',
      title: t.music_setting_identify_library,
      subtitle: t.music_setting_identify_library_hint,
      icon: FushiIcons.refresh,
      onTap: _identifyLibrary,
      cli: SettingsCliAction(
        offPageRunnable: true,
        run: (SettingsContext c, Map<String, String> args) async {
          final MusicLibraryScrapeReport r = await c
              .appModel
              .musicHost
              .musicScrape
              .scrapeLibrary();
          return <String, Object?>{
            'total': r.total,
            'matched': r.matched,
            'unmatched': r.unmatched,
            'failed': r.failed,
            'byMethod': r.byMethod,
            'dlsite': r.dlsite.toJson(),
          };
        },
      ),
    ),
  ],
);

/// 「听歌计入学习」开关。它是学习统计口径，主家在设置 › 通用；这里只持有 id、偏好键与
/// 回调，由通用分类调用。离开音乐分类后要自带模块门：音乐模块关掉时不显示。
SettingsItem buildMusicListeningCountsAsStudyItem() {
  return SettingsSwitchItem(
    id: 'music.listening_counts_as_study',
    requiresModules: const <ModuleId>[ModuleId.music],
    title: t.music_listening_study_title,
    subtitle: t.music_listening_study_hint,
    icon: FushiIcons.timer,
    defaultValue: false,
    value: (SettingsContext c) => _musicPrefs(c).musicListeningCountsAsStudy,
    onChanged: (SettingsContext c, bool value) =>
        c.appModel.musicHost.setMusicListeningCountsAsStudy(value),
  );
}

/// 音效子页：正文是自绘的 [MusicAudioEffectsBody]（曲线 / 竖推子 / 宽屏双栏，schema 行
/// 表达不了）；控制通道条目在 `ops/ctl_settings_body_music_effects.dart` 用同一套 item
/// 声明，搜索元数据在 [SettingsDestination.bodySearchEntries]。
SettingsDestination buildMusicAudioEffectsDestination() => SettingsDestination(
  id: SettingsDestinationId.music,
  title: t.music_effects_title,
  icon: FushiIcons.barChart,
  sections: const <SettingsSection>[],
  body: (SettingsContext c) =>
      MusicAudioEffectsBody(host: c.appModel.musicHost),
  bodySearchEntries: <SettingsBodySearchEntry>[
    SettingsBodySearchEntry(
      id: 'music.effects.enabled',
      title: t.music_effects_enabled_title,
      subtitle: t.music_effects_enabled_hint,
    ),
    SettingsBodySearchEntry(
      id: 'music.effects.preset',
      title: t.music_eq_preset_title,
    ),
    SettingsBodySearchEntry(
      id: 'music.effects.equalizer',
      title: t.music_eq_title,
    ),
    SettingsBodySearchEntry(
      id: 'music.effects.preamp',
      title: t.music_eq_preamp_title,
    ),
    SettingsBodySearchEntry(
      id: 'music.effects.bass',
      title: t.music_effects_bass_title,
    ),
    SettingsBodySearchEntry(
      id: 'music.effects.treble',
      title: t.music_effects_treble_title,
    ),
    SettingsBodySearchEntry(
      id: 'music.effects.balance',
      title: t.music_effects_balance_title,
    ),
    SettingsBodySearchEntry(
      id: 'music.effects.width',
      title: t.music_effects_width_title,
    ),
    SettingsBodySearchEntry(
      id: 'music.effects.mono',
      title: t.music_effects_mono_title,
    ),
    SettingsBodySearchEntry(
      id: 'music.effects.swap',
      title: t.music_effects_swap_title,
    ),
    SettingsBodySearchEntry(
      id: 'music.effects.limiter',
      title: t.music_effects_limiter_title,
    ),
  ],
);

/// 识别整个曲库：串行跑（MusicBrainz 1 req/s），进度与结果走 toast。
Future<void> _identifyLibrary(SettingsContext c) async {
  FushiToast.show(msg: t.music_scrape_identifying);
  final MusicLibraryScrapeReport r = await c.appModel.musicHost.musicScrape
      .scrapeLibrary();
  if (r.dlsite.matched > 0) {
    FushiToast.show(
      msg: t.music_dlsite_library_done(count: r.dlsite.matched),
      severity: ToastSeverity.success,
    );
  }
  FushiToast.show(
    msg: t.music_scrape_library_done(matched: r.matched, total: r.total),
    severity: r.failed > 0 ? ToastSeverity.warning : ToastSeverity.success,
  );
}

/// 输出设备选择：设备清单来自 mpv `audio-device-list`（含 `auto`）。
Future<void> _pickAudioDevice(SettingsContext c) async {
  final List<MusicAudioDevice> devices = await c
      .appModel
      .musicHost
      .musicSession
      .engine
      .listAudioDevices();
  if (!c.context.mounted) return;
  final String? picked = await showFushiChoiceDialog<String>(
    context: c.context,
    title: t.music_audio_device_title,
    selected: _musicPrefs(c).musicAudioDevice,
    options: <FushiChoiceOption<String>>[
      for (final MusicAudioDevice d in devices)
        FushiChoiceOption<String>(
          value: d.name,
          label: d.isAuto ? t.music_audio_device_auto : d.description,
          subtitle: d.isAuto ? null : d.name,
        ),
    ],
  );
  if (picked == null) return;
  await c.appModel.musicHost.setMusicAudioDevice(picked);
  c.refresh();
}
