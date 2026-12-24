import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi/src/utils/misc/decimal_input.dart';
import 'package:fushi/src/settings/created_file_undo.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:flutter/services.dart';
import 'package:fushi/src/controls/control_layout_cli.dart';
import 'package:fushi/src/media/video/video_asbplayer_config.dart';
import 'package:fushi/src/media/video/video_danmaku_model.dart';
import 'package:fushi/src/media/video/video_double_tap_zone.dart';
import 'package:fushi/src/media/video/video_horizontal_seek_gesture.dart';
import 'package:fushi/src/media/video/video_immersive_mode.dart';
import 'package:fushi/src/media/video/video_playlist_order.dart';
import 'package:fushi/src/media/video/video_lua_script_manager.dart';
import 'package:fushi/src/media/video/video_hdr_output.dart';
import 'package:fushi/src/media/video/video_clip_export_preferences.dart';
import 'package:fushi/src/media/video/video_screenshot_destination.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart';
import 'package:fushi/src/media/video/video_orientation_policy.dart'
    show VideoEntryOrientation;
import 'package:fushi/src/media/video/video_remote_control_layout.dart';
import 'package:fushi/src/media/video/video_resume.dart';
import 'package:fushi/src/media/video/video_settings_actions.dart';
import 'package:fushi/src/media/video/video_settings_cli.dart';
import 'package:fushi/src/media/video/video_settings_cli_ops.dart'
    show
        readVideoSubtitleSyncForCli,
        videoQualityForCli,
        videoSubtitleAutoAlignForCli,
        videoSubtitlePositionForCli,
        writeVideoSubtitleSyncForCli;
import 'package:fushi/src/media/video/video_subtitle_mask_config.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/video/video_subtitle_obscure_mode.dart';
import 'package:fushi/src/media/video/video_pause_ocr_scope.dart';
import 'package:fushi/src/media/video/subtitle_style_preview.dart';
import 'package:fushi/src/media/video/subtitle_touch_lookup.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi/src/media/video/metadata/video_scrape_cleanup_action.dart';
import 'package:fushi/src/media/video/metadata/video_scrape_cleanup_service.dart'
    show VideoScrapeCleanupBusyException, VideoScrapeCleanupResult;
import 'package:fushi_engine/media/video/scraper/scrape_identifier_words.dart';
import 'package:fushi/src/media/video/video_subtitle_style.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/pages/implementations/shortcut_settings_page.dart';
import 'package:fushi/src/pages/implementations/video_remote/video_remote_control_editor.dart'
    show VideoRemoteControlEditor;
import 'package:fushi/src/shortcuts/shortcut_action.dart' show ShortcutScope;
import 'package:fushi/src/reader/reader_settings.dart' show FontTarget;
import 'package:fushi/src/settings/settings_actions.dart' show pushSettingsPage;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_schema_services.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi/src/media/video/metadata/video_metadata_provider_label.dart';

/// 视频设置唯一真相源（阶段 B）：每个条目声明一次，同时服务两个宿主——
/// 全局设置页（本 destination 的 sections 直接渲染；无 host 时读写纯 pref、下次
/// 播放生效）与播放页快捷面板（按 [VideoPlacement] group/order/section 投影，
/// `buildVideoGroupDestination` 复刻旧手写面板的分组/排序/小节结构；host 在场时
/// 经页面回调实时应用）。双路写穿细节见 video_settings_actions.dart。
/// 仅播放中有意义的控制器绑定行集中在末尾的 host 门控 section（全局设置页恒隐藏，
/// 不设 searchTitle——全局搜索命中它们只会是死胡同）。
SettingsDestination buildVideoDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.video,
    title: t.settings_destination_video,
    summary: t.video_settings_summary,
    // 图标与底栏 / 侧栏同一真值（homeNavItemFor），不在设置里另写一份。
    icon: homeNavItemFor(HomeTab.video).icon,
    sections: <SettingsSection>[
      // 分组（2026-11 重排）：顶层只放「打开就会找」的行为分区；画面与画质、字幕
      // 这两大块项数多且同质，收成两个子页（各自按缩放 / 画质 / HDR / 色彩、外观 /
      // 位置 / 轨道 / 听力 / 硬字幕 / 获取细分），免得一页十几个分区找不到东西。
      // 只调全局设置页的归属与顺序；播放页快捷面板按各条目的 VideoPlacement 投影
      // （递归进子页），与这里的 section 无关、像素不变。
      SettingsSection(
        id: 'video.section.playback',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.section_video_playback,
        items: <SettingsItem>[
          // 自动连播开关（TODO-639）：纯 pref（appModel 直接读写 prefsRepo），默认开。
          // 关掉后一集播完停在本集结束、不自动进下一集；开则倒计时自动进下一集（倒计时
          // 期间画面会出现「取消」按钮，点了本次不进下一集）。播放页面板不单列（无
          // VideoPlacement），行为与旧面板一致。
          SettingsSwitchItem(
            id: 'video.playback.auto_play_next',
            title: t.video_setting_auto_play_next,
            icon: Icons.playlist_play_outlined,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoAutoPlayNext,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setVideoAutoPlayNext(
                value,
              );
            },
            defaultValue: true,
          ),
          // 断点续播（拍板台 IVRHvZ3pmd，三档与音乐 `music.resume_mode` 对齐）：只影响之后
          // 打开的视频；进度照常记，制卡回看 / 画质重载的明确起点不受影响。
          SettingsSegmentedItem<VideoResumeMode>(
            id: 'video.playback.resume_mode',
            title: t.video_resume_mode_title,
            subtitle: t.video_resume_mode_hint,
            icon: FushiIcons.history,
            options: <SettingsSegmentOption<VideoResumeMode>>[
              SettingsSegmentOption<VideoResumeMode>(
                value: VideoResumeMode.off,
                label: t.video_resume_mode_off,
              ),
              SettingsSegmentOption<VideoResumeMode>(
                value: VideoResumeMode.longVideos,
                label: t.video_resume_mode_long_videos,
              ),
              SettingsSegmentOption<VideoResumeMode>(
                value: VideoResumeMode.all,
                label: t.video_resume_mode_all,
              ),
            ],
            defaultValue: VideoResumeMode.all,
            selected: (SettingsContext c) =>
                c.appModel.prefsRepo.videoResumeMode,
            onChanged: (SettingsContext c, VideoResumeMode v) =>
                c.appModel.setVideoResumeMode(v),
          ),
          // 连播顺序（拍板台 QHbRRctQdW）：自动连播时下一集按合集顺序还是随机挑
          // （一轮内不重复、播完一轮再开一轮）。与「自动连播」「单文件循环」合起来就是
          // 音乐播放器的顺序 / 随机 / 单曲循环。纯 pref，播放页快捷面板也能切（不加控制栏
          // 常驻按钮）；手动上 / 下一集仍按合集顺序。
          SettingsSegmentedItem<VideoPlaylistOrder>(
            id: 'video.playback.playlist_order',
            title: t.video_setting_playlist_order,
            subtitle: t.video_setting_playlist_order_hint,
            icon: FushiIcons.shuffle,
            video: VideoPlacement(group: VideoGroup.playback, order: 98),
            options: <SettingsSegmentOption<VideoPlaylistOrder>>[
              SettingsSegmentOption<VideoPlaylistOrder>(
                value: VideoPlaylistOrder.sequential,
                label: t.video_playlist_order_sequential,
              ),
              SettingsSegmentOption<VideoPlaylistOrder>(
                value: VideoPlaylistOrder.shuffle,
                label: t.video_playlist_order_shuffle,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoPlaylistOrder,
            onChanged:
                (
                  SettingsContext settingsContext,
                  VideoPlaylistOrder order,
                ) async {
                  await settingsContext.appModel.prefsRepo
                      .setVideoPlaylistOrder(order);
                },
            defaultValue: VideoPlaylistOrder.fallback,
          ),
          // 作品图谱 L2：音乐库里的 OP / ED 经声纹识别出每集起止后自动跳过。纯 pref，
          // 播放页面板不单列（与原盘会话三项同理：它们决定的是进入 OP 时怎么办）。
          SettingsSwitchItem(
            id: 'video.playback.theme_song_auto_skip',
            title: t.video_setting_theme_song_auto_skip,
            subtitle: t.video_setting_theme_song_auto_skip_hint,
            icon: FushiIcons.skipNext,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoThemeSongAutoSkip,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setVideoThemeSongAutoSkip(value);
            },
            defaultValue: false,
          ),
          // 底部细进度条：控制条淡出后在视频最下方留一条主题色细线（B 站 / YouTube
          // 同款）。纯 pref、**默认关**——控制条淡出本身就是「把画面让干净」，常亮的
          // 细线会把这个意图撤回一半；要的人在这里开。
          // 小窗档不受它管（那里完整进度条已被收起，细线是唯一进度指示），判据统一在
          // `videoSlimProgressBarVisible`。播放页面板不单列（无 VideoPlacement）。
          SettingsSwitchItem(
            id: 'video.playback.slim_progress_bar',
            title: t.video_setting_slim_progress_bar,
            subtitle: t.video_setting_slim_progress_bar_hint,
            icon: Icons.linear_scale_outlined,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoSlimProgressBar,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setVideoSlimProgressBar(
                value,
              );
            },
            defaultValue: false,
          ),
          // YouTube 显式画质目标（0=自动=默认策略：编码优先、≤1080p）。非 0 起播即选
          // ≤目标 的最高档（画质菜单同语义），4K 档在 YouTube 侧只有 vp9/av01——无硬解
          // 设备可能软解掉帧，故默认仍是「自动」。长标签多档 → dropdown 渲染。
          SettingsSegmentedItem<int>(
            id: 'video.playback.youtube_quality',
            title: t.video_setting_youtube_quality,
            subtitle: t.video_setting_youtube_quality_hint,
            icon: Icons.high_quality_outlined,
            dropdown: true,
            video: VideoPlacement(group: VideoGroup.playback, order: 15),
            options: <SettingsSegmentOption<int>>[
              SettingsSegmentOption<int>(value: 0, label: t.video_quality_auto),
              for (final int height in <int>[480, 720, 1080, 1440, 2160])
                SettingsSegmentOption<int>(value: height, label: '${height}p'),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.youtubeQualityTargetHeight,
            // 播放中经页面回调：网页档（Windows 上 YouTube 走站点播放器）当场重选画质。
            onChanged: (SettingsContext settingsContext, int height) async {
              await setYoutubeQualityTargetHeightDual(settingsContext, height);
            },
            defaultValue: 0,
          ),
          // 「单文件循环」从「画质」分区移到「播放」分区（语义归属播放行为，紧随自动
          // 连播）。VideoPlacement（mpv/playback order 200）不变——面板投影位置照旧，
          // 仅调全局设置页所属 SettingsSection。
          _videoMpvSwitchItem(
            id: 'video.quality.loop',
            title: t.video_setting_mpv_loop,
            icon: Icons.repeat_outlined,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 200,
              section: t.video_setting_mpv_group_playback,
            ),
            read: (VideoMpvConfig c) => c.loopFile,
            write: (VideoMpvConfig c, bool v) => c.copyWith(loopFile: v),
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.immersive',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.video_setting_immersive_mode,
        items: <SettingsItem>[
          // 沉浸锁定相关的四行自成一组：锁定后还允许什么、点画面显字幕、侧栏按钮
          // 布局（编辑器只在播放中出现）与它的重置。
          // 沉浸/画面缩放都是长标签四态：dropdown 渲染（TODO-209，分段条在窄 pane
          // 只能横向滚动裁断）。
          SettingsSegmentedItem<VideoImmersiveMode>(
            id: 'video.playback.immersive_mode',
            title: t.video_setting_immersive_mode,
            subtitle: t.video_setting_immersive_mode_hint,
            icon: FushiIcons.lock,
            dropdown: true,
            video: VideoPlacement(group: VideoGroup.playback, order: 70),
            options: <SettingsSegmentOption<VideoImmersiveMode>>[
              for (final VideoImmersiveMode mode in VideoImmersiveMode.values)
                SettingsSegmentOption<VideoImmersiveMode>(
                  value: mode,
                  label: _videoImmersiveModeLabel(mode),
                ),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoImmersiveMode,
            onChanged:
                (
                  SettingsContext settingsContext,
                  VideoImmersiveMode mode,
                ) async {
                  await setVideoImmersiveModeDual(settingsContext, mode);
                },
            defaultValue: VideoImmersiveMode.fallback,
          ),
          // 沉浸锁定 + 字幕遮蔽中点画面任意处显示当前句（默认开）。判据见
          // `videoImmersiveTapRevealsSubtitle`；点击时现读偏好，不需要宿主双写。
          SettingsSwitchItem(
            id: 'video.playback.immersive_tap_reveal',
            title: t.video_setting_immersive_tap_reveal,
            subtitle: t.video_setting_immersive_tap_reveal_hint,
            icon: FushiIcons.touch,
            video: VideoPlacement(group: VideoGroup.playback, order: 72),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoImmersiveTapReveal,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setVideoImmersiveTapReveal(value);
            },
            defaultValue: true,
          ),
          // 沉浸布局（锁定后屏幕左右侧栏的按钮）：编辑器只在播放中出现，重置走
          // 同一小节。
          SettingsCustomItem(
            id: 'video.player.immersive_controls_editor',
            visible: (SettingsContext settingsContext) =>
                videoHostVisible(settingsContext) &&
                videoQuickSettingsHostOf(
                      settingsContext,
                    )?.immersiveControlLayout !=
                    null,
            video: VideoPlacement(
              group: VideoGroup.controls,
              order: 22,
              section: t.video_control_immersive_layout_title,
            ),
            cliValue: videoImmersiveControlLayoutCli,
            builder: buildVideoImmersiveControlLayoutEditor,
          ),
          SettingsActionItem(
            id: 'video.controls.reset_immersive_layout',
            title: t.video_control_reset_immersive_layout,
            icon: FushiIcons.restart,
            video: VideoPlacement(
              group: VideoGroup.controls,
              order: 24,
              section: t.video_control_immersive_layout_title,
            ),
            cli: const SettingsCliAction.tap(),
            onTap: (SettingsContext settingsContext) async {
              await resetVideoImmersiveControlLayoutDual(settingsContext);
            },
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.disc',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_video_disc_section,
        items: <SettingsItem>[
          // 原盘会话三项（2026-10-24 BD/DVD 原盘交互改造）：纯 pref，默认都开。播放页
          // 面板不单列（无 VideoPlacement）——它们决定的是「怎么进原盘会话」，进了会话
          // 再改没有意义，下一次进入生效。
          SettingsSwitchItem(
            id: 'video.playback.disc_auto_fullscreen',
            title: t.video_setting_disc_auto_fullscreen,
            subtitle: t.video_setting_disc_auto_fullscreen_hint,
            icon: FushiIcons.fullscreen,
            // 移动端视频页全程横屏沉浸，没有窗口全屏这回事。
            visible: (_) => isDesktopPlatform,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoDiscAutoFullscreen,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setVideoDiscAutoFullscreen(value);
            },
            defaultValue: true,
          ),
          SettingsSwitchItem(
            id: 'video.playback.disc_launch_animation',
            title: t.video_setting_disc_launch_animation,
            subtitle: t.settings_video_disc_launch_animation_hint,
            icon: FushiIcons.animation,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoDiscLaunchAnimation,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setVideoDiscLaunchAnimation(value);
            },
            defaultValue: true,
          ),
          SettingsSwitchItem(
            id: 'video.playback.disc_open_menu_by_default',
            title: t.video_setting_disc_open_menu_by_default,
            subtitle: t.video_setting_disc_open_menu_by_default_hint,
            icon: FushiIcons.menuOpen,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoDiscOpenMenuByDefault,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setVideoDiscOpenMenuByDefault(value);
            },
            defaultValue: true,
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.picture_subtitle',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_video_picture_subtitle_section,
        items: <SettingsItem>[
          SettingsNavigationItem(
            id: 'video.picture.open',
            title: t.settings_video_picture_title,
            subtitle: t.settings_video_picture_hint,
            icon: FushiIcons.settings,
            child: buildVideoPictureDestination,
          ),
          SettingsNavigationItem(
            id: 'video.subtitle.open',
            title: t.section_video_subtitles,
            subtitle: t.settings_video_subtitle_hint,
            icon: FushiIcons.subtitles,
            child: buildVideoSubtitleDestination,
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.audio',
        presentation: SettingsSectionPresentation.collapsed,
        title: t.video_setting_mpv_group_audio,
        items: <SettingsItem>[
          SettingsSegmentedItem<String>(
            id: 'video.audio.channels',
            title: t.video_setting_mpv_channels,
            subtitle: t.settings_video_audio_channels_hint,
            icon: Icons.surround_sound_outlined,
            dropdown: true,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 180,
              section: t.video_setting_mpv_group_audio,
            ),
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: 'auto-safe',
                label: t.video_setting_mpv_channels_auto,
              ),
              SettingsSegmentOption<String>(
                value: 'stereo',
                label: t.video_setting_mpv_channels_stereo,
              ),
              SettingsSegmentOption<String>(
                value: 'mono',
                label: t.video_setting_mpv_channels_mono,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                currentVideoMpvConfig(settingsContext).audioChannels,
            onChanged: (SettingsContext settingsContext, String value) async {
              await commitVideoMpvConfig(
                settingsContext,
                (VideoMpvConfig c) => c.copyWith(audioChannels: value),
              );
            },
            defaultValue: VideoMpvConfig.defaults.audioChannels,
          ),
          // 音量上限（用户反馈 W-qZRr3lwK：片源响度不够，要 200%）。默认 100 = 不放大，
          // 与以往一致；调高后音量滑条 / 滚轮 / 音量键 / 竖滑手势都能推过 100%，由
          // mpv `volume-max` + 软件增益放大。见 [VideoMpvConfig.volumeMax]。
          SettingsSegmentedItem<int>(
            id: 'video.audio.volume_max',
            title: t.video_setting_mpv_volume_max,
            subtitle: t.video_setting_mpv_volume_max_hint,
            icon: Icons.volume_up_outlined,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 185,
              section: t.video_setting_mpv_group_audio,
            ),
            options: <SettingsSegmentOption<int>>[
              for (final int max in kVideoVolumeMaxValues)
                SettingsSegmentOption<int>(value: max, label: '$max%'),
            ],
            selected: (SettingsContext settingsContext) =>
                currentVideoMpvConfig(settingsContext).volumeMax,
            onChanged: (SettingsContext settingsContext, int value) async {
              await commitVideoMpvConfig(
                settingsContext,
                (VideoMpvConfig c) => c.copyWith(volumeMax: value),
              );
            },
            defaultValue: VideoMpvConfig.defaults.volumeMax,
          ),
          _videoMpvSwitchItem(
            id: 'video.audio.pitch',
            title: t.video_setting_mpv_pitch,
            icon: Icons.graphic_eq_outlined,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 170,
              section: t.video_setting_mpv_group_audio,
            ),
            read: (VideoMpvConfig c) => c.audioPitchCorrection,
            write: (VideoMpvConfig c, bool v) =>
                c.copyWith(audioPitchCorrection: v),
          ),
          _videoMpvSwitchItem(
            id: 'video.audio.normalize_downmix',
            title: t.video_setting_mpv_normalize,
            icon: Icons.volume_up_outlined,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 190,
              section: t.video_setting_mpv_group_audio,
            ),
            read: (VideoMpvConfig c) => c.normalizeDownmix,
            write: (VideoMpvConfig c, bool v) =>
                c.copyWith(normalizeDownmix: v),
          ),
          // 杜比 / DTS 直通：默认关，不做「自动」——为什么见
          // [VideoMpvConfig.audioPassthrough]。
          _videoMpvSwitchItem(
            id: 'video.audio.passthrough',
            title: t.video_setting_mpv_passthrough,
            subtitle: t.video_setting_mpv_passthrough_hint,
            icon: FushiIcons.audio,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 195,
              section: t.video_setting_mpv_group_audio,
            ),
            read: (VideoMpvConfig c) => c.audioPassthrough,
            write: (VideoMpvConfig c, bool v) =>
                c.copyWith(audioPassthrough: v),
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.controls',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.section_video_controls,
        items: <SettingsItem>[
          SettingsSegmentedItem<int>(
            id: 'video.playback.double_tap',
            title: t.video_setting_double_tap,
            subtitle: t.video_setting_double_tap_hint,
            icon: Icons.touch_app_outlined,
            video: VideoPlacement(group: VideoGroup.playback, order: 90),
            options: <SettingsSegmentOption<int>>[
              SettingsSegmentOption<int>(
                value: 0,
                label: t.video_setting_double_tap_off,
              ),
              for (final int seconds in <int>[3, 5, 10])
                SettingsSegmentOption<int>(
                  value: seconds,
                  label: '${seconds}s',
                ),
              SettingsSegmentOption<int>(
                value: VideoAsbplayerConfig.kDoubleTapSubtitle,
                label: t.video_setting_double_tap_subtitle,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                currentVideoAsbConfig(settingsContext).doubleTapSeekSeconds,
            onChanged: (SettingsContext settingsContext, int value) async {
              await commitVideoAsbConfig(
                settingsContext,
                (VideoAsbplayerConfig c) =>
                    c.copyWith(doubleTapSeekSeconds: value),
              );
            },
            defaultValue: VideoAsbplayerConfig.defaults.doubleTapSeekSeconds,
          ),
          // 双击快进区宽度（拍板 3g6YdW5W91-rest）。双击快进关着时没有分区，置灰；
          // 播放页里改时画面上把左右两块闪一下（[VideoDoubleTapZoneFlash]）。
          SettingsSegmentedItem<int>(
            id: 'video.playback.double_tap_zone',
            title: t.video_setting_double_tap_zone,
            subtitle: t.video_setting_double_tap_zone_hint,
            icon: FushiIcons.touch,
            video: VideoPlacement(group: VideoGroup.playback, order: 91),
            enabled: (SettingsContext settingsContext) =>
                currentVideoAsbConfig(settingsContext).doubleTapSeekSeconds !=
                0,
            options: <SettingsSegmentOption<int>>[
              for (final int percent in kVideoDoubleTapZonePercents)
                SettingsSegmentOption<int>(value: percent, label: '$percent%'),
            ],
            selected: (SettingsContext settingsContext) =>
                currentVideoAsbConfig(settingsContext).doubleTapZonePercent,
            onChanged: (SettingsContext settingsContext, int value) async {
              await commitVideoAsbConfig(
                settingsContext,
                (VideoAsbplayerConfig c) =>
                    c.copyWith(doubleTapZonePercent: value),
              );
            },
            defaultValue: VideoAsbplayerConfig.defaults.doubleTapZonePercent,
          ),
          // 鼠标单击画面是否切换播放/暂停（默认开 = 旧行为），对应桌面控制条主题的
          // `playAndPauseOnTap`。关掉后单击只唤醒/收起控制条；空格键、控制条按钮、
          // 右键菜单的播放/暂停是独立入口，不受影响。
          // BUG-3310：只在桌面可见——移动端单击从不改播放态，本开关在移动端已无任何
          // 效果（双击暂停改归下面的 `double_tap_toggles_playback`），露出来就是假开关。
          SettingsSwitchItem(
            id: 'video.playback.tap_toggles_playback',
            title: t.video_setting_tap_toggles_playback,
            subtitle: t.video_setting_tap_toggles_playback_hint,
            icon: FushiIcons.touch,
            visible: (_) => isDesktopPlatform,
            video: VideoPlacement(group: VideoGroup.playback, order: 14),
            value: (SettingsContext settingsContext) =>
                currentVideoAsbConfig(settingsContext).tapTogglesPlayback,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await commitVideoAsbConfig(
                settingsContext,
                (VideoAsbplayerConfig c) =>
                    c.copyWith(tapTogglesPlayback: value),
              );
            },
            defaultValue: VideoAsbplayerConfig.defaults.tapTogglesPlayback,
          ),
          // 触屏双击画面（中带 / 双击快退快进关闭时任意位置）切换播放/暂停（BUG-221 /
          // BUG-3310）。移动端与桌面触屏共用，故全平台可见；桌面鼠标双击是切全屏，
          // 不读本开关。紧挨「双击快退快进」（order 90），两条双击设置放在一起。
          SettingsSwitchItem(
            id: 'video.playback.double_tap_toggles_playback',
            title: t.video_setting_double_tap_toggles_playback,
            subtitle: t.video_setting_double_tap_toggles_playback_hint,
            icon: FushiIcons.touch,
            video: VideoPlacement(group: VideoGroup.playback, order: 92),
            value: (SettingsContext settingsContext) =>
                currentVideoAsbConfig(settingsContext).doubleTapTogglesPlayback,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await commitVideoAsbConfig(
                settingsContext,
                (VideoAsbplayerConfig c) =>
                    c.copyWith(doubleTapTogglesPlayback: value),
              );
            },
            defaultValue:
                VideoAsbplayerConfig.defaults.doubleTapTogglesPlayback,
          ),
          // 触屏在画面字幕上用哪个手势查词（反馈 3g6YdW5W91）。全平台可见：桌面触屏
          // 同样消费；鼠标恒为单击。手势归属见 [SubtitleTouchLookup]。
          SettingsSegmentedItem<VideoSubtitleLookupTrigger>(
            id: 'video.playback.subtitle_lookup_trigger',
            title: t.video_setting_subtitle_lookup_trigger,
            subtitle: t.video_setting_subtitle_lookup_trigger_hint,
            icon: FushiIcons.touch,
            video: VideoPlacement(group: VideoGroup.playback, order: 93),
            options: <SettingsSegmentOption<VideoSubtitleLookupTrigger>>[
              SettingsSegmentOption<VideoSubtitleLookupTrigger>(
                value: VideoSubtitleLookupTrigger.tap,
                label: t.video_setting_subtitle_lookup_trigger_tap,
              ),
              SettingsSegmentOption<VideoSubtitleLookupTrigger>(
                value: VideoSubtitleLookupTrigger.longPress,
                label: t.video_setting_subtitle_lookup_trigger_long_press,
              ),
              SettingsSegmentOption<VideoSubtitleLookupTrigger>(
                value: VideoSubtitleLookupTrigger.doubleTap,
                label: t.video_setting_subtitle_lookup_trigger_double_tap,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                currentVideoAsbConfig(settingsContext).subtitleLookupTrigger,
            onChanged:
                (
                  SettingsContext settingsContext,
                  VideoSubtitleLookupTrigger value,
                ) async {
                  await commitVideoAsbConfig(
                    settingsContext,
                    (VideoAsbplayerConfig c) =>
                        c.copyWith(subtitleLookupTrigger: value),
                  );
                },
            defaultValue: VideoAsbplayerConfig.defaults.subtitleLookupTrigger,
          ),
          // 长按倍速 / 跳转步长 / 句末暂停都落在 videoAsbplayerConfig；无 host 时是
          // 全局默认（下次播放生效），host 在场经页面回调即时生效（与播放页内调一致）。
          SettingsSliderItem(
            id: 'video.playback.long_press_speed',
            title: t.video_setting_long_press_speed,
            subtitle: t.video_setting_long_press_speed_hint,
            icon: Icons.touch_app_outlined,
            video: VideoPlacement(group: VideoGroup.playback, order: 60),
            min: 1.0,
            max: 4.0,
            divisions: 30,
            step: 0.1,
            label: (double v) => '${v.toStringAsFixed(1)}x',
            value: (SettingsContext settingsContext) =>
                currentVideoAsbConfig(settingsContext).longPressSpeed,
            // 拖动只本地预览、松手一次性落盘（旧面板语义）。该值仅在下次长按手势
            // 时消费，拖动中写穿毫无实时收益，反而每 0.1x 档触发播放页全页
            // rebuild 掉帧（BUG-963 同款抖动）。
            commitOnRelease: true,
            onChanged: (SettingsContext settingsContext, double v) async {
              await commitVideoAsbConfig(
                settingsContext,
                (VideoAsbplayerConfig c) =>
                    c.copyWith(longPressSpeed: snapVideoLongPressSpeed(v)),
              );
            },
            defaultValue: VideoAsbplayerConfig.defaults.longPressSpeed,
          ),
          // 键盘长按快进键（默认 →）临时倍速，倍速取上面的「长按倍速」。全平台可见：
          // 平板外接键盘、电视遥控器的方向键右也走这条键盘通道。
          SettingsSwitchItem(
            id: 'video.playback.hold_seek_forward_speed',
            title: t.video_setting_hold_seek_forward_speed,
            subtitle: t.video_setting_hold_seek_forward_speed_hint,
            icon: FushiIcons.keyboard,
            video: VideoPlacement(group: VideoGroup.playback, order: 61),
            value: (SettingsContext settingsContext) =>
                currentVideoAsbConfig(settingsContext).holdSeekForwardSpeed,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await commitVideoAsbConfig(
                settingsContext,
                (VideoAsbplayerConfig c) =>
                    c.copyWith(holdSeekForwardSpeed: value),
              );
            },
            defaultValue: VideoAsbplayerConfig.defaults.holdSeekForwardSpeed,
          ),
          SettingsStepperItem(
            id: 'video.playback.seek_seconds',
            title: t.video_setting_seek_seconds,
            icon: Icons.keyboard_double_arrow_right_outlined,
            video: VideoPlacement(group: VideoGroup.playback, order: 80),
            value: (SettingsContext settingsContext) =>
                currentVideoAsbConfig(settingsContext).seekSeconds.toDouble(),
            step: 1,
            min: VideoAsbplayerConfig.seekStepSecondsMin,
            max: VideoAsbplayerConfig.seekSecondsMax.toDouble(),
            inputDecimals: VideoAsbplayerConfig.seekStepDecimals,
            format: _formatSeekStepSeconds,
            onChanged: (SettingsContext settingsContext, double v) async {
              await commitVideoAsbConfig(
                settingsContext,
                (VideoAsbplayerConfig c) => c.copyWith(
                  seekSeconds: VideoAsbplayerConfig.normalizeSeekStepSeconds(
                    v,
                    max: VideoAsbplayerConfig.seekSecondsMax,
                  ),
                ),
              );
            },
            defaultValue: VideoAsbplayerConfig.defaults.seekSeconds.toDouble(),
          ),
          // 第二档「长步进」：快捷键 Shift+←/→ 与控制条长步进按钮用。区间宽，
          // 按钮按 5 秒一档走，免得 stepper 点几十下；要 3 秒、0.125 秒这类值点读数
          // 直接输入。
          SettingsStepperItem(
            id: 'video.playback.long_seek_seconds',
            title: t.video_setting_long_seek_seconds,
            icon: Icons.fast_forward_outlined,
            video: VideoPlacement(group: VideoGroup.playback, order: 81),
            value: (SettingsContext settingsContext) => currentVideoAsbConfig(
              settingsContext,
            ).longSeekSeconds.toDouble(),
            step: 5,
            min: VideoAsbplayerConfig.seekStepSecondsMin,
            max: VideoAsbplayerConfig.longSeekSecondsMax.toDouble(),
            inputDecimals: VideoAsbplayerConfig.seekStepDecimals,
            format: _formatSeekStepSeconds,
            onChanged: (SettingsContext settingsContext, double v) async {
              await commitVideoAsbConfig(
                settingsContext,
                (VideoAsbplayerConfig c) => c.copyWith(
                  longSeekSeconds:
                      VideoAsbplayerConfig.normalizeSeekStepSeconds(
                        v,
                        max: VideoAsbplayerConfig.longSeekSecondsMax,
                      ),
                ),
              );
            },
            defaultValue: VideoAsbplayerConfig.defaults.longSeekSeconds
                .toDouble(),
          ),
          // BUG-1485：触屏横滑调进度的灵敏度。旧实现把「每像素跨多少时间」按视频总
          // 时长比例换算，长片一拽就起飞；换算模型改成「拖过整屏 = 固定一段时长」
          // （[VideoHorizontalSeekGesture]），这里让用户在三档之间选。仅移动端可见
          // ——桌面无横滑手势（鼠标拖进度条 + 键盘 seek 键），显出来是假开关。
          SettingsSegmentedItem<VideoSeekSensitivity>(
            id: 'video.playback.drag_seek_sensitivity',
            title: t.video_setting_drag_seek_sensitivity,
            subtitle: t.video_setting_drag_seek_sensitivity_hint,
            icon: Icons.swipe_outlined,
            visible: (_) => isMobilePlatform,
            video: VideoPlacement(group: VideoGroup.playback, order: 95),
            options: <SettingsSegmentOption<VideoSeekSensitivity>>[
              for (final VideoSeekSensitivity value
                  in VideoSeekSensitivity.values)
                SettingsSegmentOption<VideoSeekSensitivity>(
                  value: value,
                  label: _videoDragSeekSensitivityLabel(value),
                ),
            ],
            selected: (SettingsContext settingsContext) =>
                currentVideoAsbConfig(settingsContext).dragSeekSensitivity,
            onChanged:
                (
                  SettingsContext settingsContext,
                  VideoSeekSensitivity value,
                ) async {
                  await commitVideoAsbConfig(
                    settingsContext,
                    (VideoAsbplayerConfig c) =>
                        c.copyWith(dragSeekSensitivity: value),
                  );
                },
            defaultValue: VideoAsbplayerConfig.defaults.dragSeekSensitivity,
          ),
          // issue #1525：移动端左半区竖滑调亮度 / 右半区竖滑调音量各自可关（默认开 =
          // 旧行为），常误触的用户改用系统亮度条与实体音量键。仅移动端可见——桌面控制条
          // 本无这两个手势，显出来是假开关。播放页在场时经 host 回调即时生效。
          SettingsSwitchItem(
            id: 'video.playback.subtitle_browser_swipe_gesture',
            title: t.video_setting_subtitle_browser_swipe,
            subtitle: t.video_setting_subtitle_browser_swipe_hint,
            icon: Icons.swipe_up_outlined,
            visible: (_) => isMobilePlatform,
            video: VideoPlacement(group: VideoGroup.playback, order: 99),
            value: (SettingsContext settingsContext) => currentVideoAsbConfig(
              settingsContext,
            ).subtitleBrowserSwipeGesture,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await commitVideoAsbConfig(
                settingsContext,
                (VideoAsbplayerConfig c) =>
                    c.copyWith(subtitleBrowserSwipeGesture: value),
              );
            },
            defaultValue:
                VideoAsbplayerConfig.defaults.subtitleBrowserSwipeGesture,
          ),
          SettingsSwitchItem(
            id: 'video.playback.brightness_swipe_gesture',
            title: t.video_setting_brightness_swipe_gesture,
            subtitle: t.video_setting_brightness_swipe_gesture_hint,
            icon: Icons.brightness_6_outlined,
            visible: (_) => isMobilePlatform,
            video: VideoPlacement(group: VideoGroup.playback, order: 96),
            value: (SettingsContext settingsContext) =>
                currentVideoAsbConfig(settingsContext).brightnessSwipeGesture,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await commitVideoAsbConfig(
                settingsContext,
                (VideoAsbplayerConfig c) =>
                    c.copyWith(brightnessSwipeGesture: value),
              );
            },
            defaultValue: VideoAsbplayerConfig.defaults.brightnessSwipeGesture,
          ),
          SettingsSwitchItem(
            id: 'video.playback.volume_swipe_gesture',
            title: t.video_setting_volume_swipe_gesture,
            subtitle: t.video_setting_volume_swipe_gesture_hint,
            icon: Icons.volume_up_outlined,
            visible: (_) => isMobilePlatform,
            video: VideoPlacement(group: VideoGroup.playback, order: 97),
            value: (SettingsContext settingsContext) =>
                currentVideoAsbConfig(settingsContext).volumeSwipeGesture,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await commitVideoAsbConfig(
                settingsContext,
                (VideoAsbplayerConfig c) =>
                    c.copyWith(volumeSwipeGesture: value),
              );
            },
            defaultValue: VideoAsbplayerConfig.defaults.volumeSwipeGesture,
          ),
          // 「重置控件布局」原独占一个「控件」section（仅此一项）；单项撑一个分区
          // 是欠填充结构，并入「控制与手势」尾部。面板里归「控制」分类、排在拖拽编辑器后。
          // 不在播放器里时（设置页）也能改控制条布局：host-less 编辑器收在子页，
          // 「设置 › 外观 › 自定义布局」链到同一子页（反馈 JONk4qmF8V）。播放中面板
          // 里仍是就地编辑器（video.player.controls_editor，改动当场生效）。
          SettingsNavigationItem(
            id: 'video.controls.open_control_layout',
            title: t.settings_custom_layouts_video_controls,
            subtitle: t.settings_custom_layouts_video_controls_hint,
            icon: FushiIcons.dashboardCustomize,
            visible: (SettingsContext c) => !videoHostVisible(c),
            child: buildVideoControlLayoutSettingsDestination,
          ),
          SettingsActionItem(
            id: 'video.controls.reset_layout',
            title: t.video_control_reset_layout,
            icon: Icons.restart_alt_outlined,
            video: VideoPlacement(group: VideoGroup.controls, order: 20),
            cli: const SettingsCliAction.tap(),
            onTap: (SettingsContext settingsContext) async {
              await resetVideoControlLayoutDual(settingsContext);
            },
          ),
          // 播放器里直达快捷键设置并定位到「视频」分域：播放快捷键（F 全屏 / M 静音……）
          // 原本只能从「设置 · 系统」进，看片时找不到。只在播放器面板里出现——全局
          // 设置的「系统」分区已有同一个入口，这里再放一条会在设置搜索里重复。
          SettingsNavigationItem(
            id: 'video.controls.keyboard_shortcuts',
            title: t.shortcut_settings_title,
            subtitle: t.video_setting_shortcuts_hint,
            icon: FushiIcons.keyboard,
            showIcon: true,
            visible: videoHostVisible,
            video: VideoPlacement(group: VideoGroup.controls, order: 30),
            onTap: (SettingsContext settingsContext) async {
              await pushSettingsPage(
                settingsContext,
                (_) => const ShortcutSettingsPage(
                  initialScope: ShortcutScope.video,
                ),
              );
            },
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.danmaku',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.section_video_danmaku,
        items: <SettingsItem>[
          // 弹幕开关 / 在线匹配 / 同屏上限都是纯 pref，与播放页内弹幕设置语义一致；
          // 无 host 下次播放生效，host 在场即时重载/清空弹幕层。
          SettingsSwitchItem(
            id: 'video.danmaku.enabled',
            title: t.video_setting_danmaku_enabled,
            subtitle: t.video_setting_danmaku_enabled_hint,
            icon: Icons.forum_outlined,
            video: VideoPlacement(group: VideoGroup.danmaku, order: 10),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoDanmakuEnabled,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await setVideoDanmakuEnabledDual(settingsContext, value);
            },
            defaultValue: false,
          ),
          SettingsSwitchItem(
            id: 'video.danmaku.online',
            visible: (SettingsContext c) =>
                c.appModel.prefsRepo.videoDanmakuEnabled,
            title: t.video_setting_danmaku_online,
            subtitle: t.video_setting_danmaku_online_hint,
            icon: Icons.cloud_sync_outlined,
            video: VideoPlacement(group: VideoGroup.danmaku, order: 20),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoDanmakuOnlineEnabled,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await setVideoDanmakuOnlineEnabledDual(settingsContext, value);
            },
          ),
          SettingsStepperItem(
            id: 'video.danmaku.max_active',
            visible: (SettingsContext c) =>
                c.appModel.prefsRepo.videoDanmakuEnabled,
            title: t.video_setting_danmaku_max_active,
            subtitle: t.video_setting_danmaku_max_active_hint,
            icon: Icons.speed_outlined,
            video: VideoPlacement(group: VideoGroup.danmaku, order: 40),
            value: (SettingsContext settingsContext) => settingsContext
                .appModel
                .prefsRepo
                .videoDanmakuMaxActive
                .toDouble(),
            step: 10,
            min: 10,
            max: kMaxVideoDanmakuActive.toDouble(),
            format: (double v) => v.round().toString(),
            onChanged: (SettingsContext settingsContext, double v) async {
              await setVideoDanmakuMaxActiveDual(settingsContext, v.round());
            },
            defaultValue: kDefaultVideoDanmakuMaxActive.toDouble(),
          ),
          // YouTube 直播回放的聊天回放栏（拍板台 zTedU_pOQF，方案 b）：主入口是控制条「聊天」
          // 按钮（只在有聊天回放的视频上出现），这里只放两条行为偏好；与弹幕开关无关，
          // 不挂在「显示弹幕」的 visible 门下。
          SettingsSwitchItem(
            id: 'video.live_chat.auto_open',
            title: t.video_setting_live_chat_auto_open,
            subtitle: t.video_setting_live_chat_auto_open_hint,
            icon: FushiIcons.forum,
            video: VideoPlacement(group: VideoGroup.danmaku, order: 100),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoLiveChatAutoOpen,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setVideoLiveChatAutoOpen(
                value,
              );
            },
            defaultValue: false,
          ),
          SettingsSwitchItem(
            id: 'video.live_chat.show_author',
            title: t.video_setting_live_chat_show_author,
            subtitle: t.video_setting_live_chat_show_author_hint,
            icon: FushiIcons.person,
            video: VideoPlacement(group: VideoGroup.danmaku, order: 110),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoLiveChatShowAuthor,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setVideoLiveChatShowAuthor(value);
            },
            defaultValue: true,
          ),
          // 自建/镜像 Dandanplay 服务器地址是第三方端点，已迁到「在线服务」分区
          // （settings_schema_services.dart）；弹幕行为开关留在这里。
        ],
      ),
      SettingsSection(
        id: 'video.section.capture',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.section_video_capture,
        items: <SettingsItem>[
          // 截图去向（两个截图快捷键共用这一个偏好）：默认「每次询问」＝历史行为，
          // 老用户升级后按键手感不变。
          SettingsSegmentedItem<VideoScreenshotDestination>(
            id: 'video.playback.screenshot_destination',
            title: t.video_setting_screenshot_destination,
            subtitle: t.video_setting_screenshot_destination_hint,
            icon: Icons.photo_camera_outlined,
            dropdown: true,
            video: VideoPlacement(group: VideoGroup.playback, order: 110),
            options: <SettingsSegmentOption<VideoScreenshotDestination>>[
              for (final VideoScreenshotDestination destination
                  in VideoScreenshotDestination.values)
                SettingsSegmentOption<VideoScreenshotDestination>(
                  value: destination,
                  label: _videoScreenshotDestinationLabel(destination),
                ),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoScreenshotDestination,
            onChanged:
                (
                  SettingsContext settingsContext,
                  VideoScreenshotDestination destination,
                ) async {
                  await settingsContext.appModel.prefsRepo
                      .setVideoScreenshotDestination(destination);
                  settingsContext.refresh();
                },
            defaultValue: VideoScreenshotDestination.ask,
          ),
          // 目录行常驻可见（不按去向 gate）：用户通常先把目录选好、再把去向切到
          // 「保存到目录」，gate 掉会逼出「先切去向才能设目录」的鸡生蛋。
          SettingsActionItem(
            id: 'video.playback.screenshot_directory',
            title: t.video_setting_screenshot_directory,
            subtitleBuilder: (SettingsContext settingsContext) {
              final String dir = settingsContext
                  .appModel
                  .prefsRepo
                  .videoScreenshotDirectory
                  .trim();
              return dir.isEmpty ? t.video_screenshot_directory_not_set : dir;
            },
            icon: Icons.folder_open_outlined,
            // CLI 直接给目录（代替系统目录选择器）；同一个 setter。
            cli: SettingsCliAction(
              params: const <SettingsCliParam>[
                SettingsCliParam(
                  'value',
                  help: '截图保存目录（已存在的本机目录绝对路径）',
                  path: true,
                ),
              ],
              run: (SettingsContext c, Map<String, String> args) async {
                final String dir = args['value']!;
                if (!Directory(dir).existsSync()) {
                  throw ArgumentError('目录不存在：$dir');
                }
                await c.appModel.prefsRepo.setVideoScreenshotDirectory(dir);
                return <String, Object?>{'directory': dir};
              },
            ),
            onTap: (SettingsContext settingsContext) async {
              // 截图目录长期承载写入，必须是真实文件系统路径（安卓上
              // getDirectoryPath() 只给 SAF tree URI，dart:io 读不了）——走统一入口。
              final String? picked = await pickRealDirectoryPath(
                context: settingsContext.context,
                appModel: settingsContext.appModel,
                dialogTitle: t.video_setting_screenshot_directory,
                initialDirectory:
                    settingsContext.appModel.prefsRepo.videoScreenshotDirectory
                        .trim()
                        .isEmpty
                    ? null
                    : settingsContext
                          .appModel
                          .prefsRepo
                          .videoScreenshotDirectory
                          .trim(),
              );
              if (picked == null || picked.isEmpty) return;
              await settingsContext.appModel.prefsRepo
                  .setVideoScreenshotDirectory(picked);
              settingsContext.refresh();
            },
          ),
          // 片段导出的视频码率：0 = 跟随源（默认，能 copy 就 copy、不为改码率而重编
          // 码），其它值把视频重编码到该码率。给一个自由输入框而不是预设档位：用户的
          // 诉求是「发到 IM / 上传站点前把体积压到某个上限」，上限各家不同，档位永远
          // 对不上。放进播放页快捷面板（VideoPlacement）是因为码率通常在按下导出前
          // 临时调，不该为此退出播放去翻全局设置。
          SettingsNumberItem(
            id: 'video.playback.clip_export_video_bitrate',
            title: t.video_setting_clip_export_video_bitrate,
            subtitle: t.video_setting_clip_export_video_bitrate_hint,
            icon: Icons.movie_creation_outlined,
            integer: true,
            min: kVideoClipExportVideoBitrateFollowSource,
            max: kVideoClipExportVideoBitrateMaxKbps,
            suffixText: t.unit_kbps,
            video: VideoPlacement(group: VideoGroup.playback, order: 111),
            value: (SettingsContext settingsContext) => settingsContext
                .appModel
                .prefsRepo
                .videoClipExportVideoBitrateKbps,
            resetValue: (SettingsContext settingsContext) =>
                kVideoClipExportVideoBitrateFollowSource,
            onChanged: (SettingsContext settingsContext, num value) async {
              await settingsContext.appModel.prefsRepo
                  .setVideoClipExportVideoBitrateKbps(value.toInt());
              settingsContext.refresh();
            },
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.library',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.section_video_library,
        items: <SettingsItem>[
          // AniDB 文件识别凭据 / TMDB key 已迁到「在线服务」分区（第三方凭据一个家，
          // 见 settings_schema_services.dart）；这里只留刮削行为本身的偏好。
          //
          // 库内自动补刮的总闸。这项会联网请求 MAL / TMDB，所以必须有一个
          // 用户看得见、关得掉的开关：早先它挂
          // 在 video_auto_scrape 上，而那个键的契约明写「不发元数据网络请求」且已
          // 从设置页撤下——等于给一项后台联网行为配了个不存在的开关。
          SettingsSwitchItem(
            id: 'video.library.scrape_auto_backfill',
            title: t.video_library_scrape_auto_backfill,
            subtitle: t.video_library_scrape_auto_backfill_hint,
            icon: Icons.auto_fix_high_outlined,
            value: (SettingsContext settingsContext) => settingsContext
                .appModel
                .prefsRepo
                .videoLibraryAutoBackfillScrape,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setVideoLibraryAutoBackfillScrape(value);
            },
            defaultValue: true,
          ),
          // 主资料源由引擎的可选清单生成，默认 AniDB。来源级可在来源
          // 刮削设置里覆盖。改后经 commitVideoMetadataRuntimePreference 重建
          // 刮削快照，下一批即用新主源。
          SettingsSegmentedItem<String>(
            id: 'video.library.metadata_primary_provider',
            title: t.video_metadata_primary_provider,
            subtitle: t.video_metadata_primary_provider_hint,
            icon: Icons.travel_explore_outlined,
            dropdown: true,
            options: <SettingsSegmentOption<String>>[
              for (final VideoMetadataProviderKind kind
                  in kSelectableVideoMetadataProviders)
                SettingsSegmentOption<String>(
                  value: kind.name,
                  label: videoMetadataProviderLabel(kind),
                ),
            ],
            selected: (SettingsContext settingsContext) =>
                (parseSelectableVideoMetadataProvider(
                          settingsContext.appModel.prefsRepo.prefOf<String>(
                            kVideoMetadataPrimaryProviderPref,
                            kDefaultVideoMetadataPrimaryProvider.name,
                          ),
                        ) ??
                        kDefaultVideoMetadataPrimaryProvider)
                    .name,
            onChanged: (SettingsContext settingsContext, String value) async {
              await commitVideoMetadataRuntimePreference(
                settingsContext,
                kVideoMetadataPrimaryProviderPref,
                value,
              );
            },
          ),
          // 资料语言留空 = 每部作品按**它自己的原语言**刮（BUG-4056：日本动画拿日文
          // 资料，不因界面是中文就变中文）；界面语言只在原语言推不出时兜底。更早
          // 的 BUG-2454 定的是「留空跟随界面语言」，已被 BUG-4056 覆盖。
          //
          // 这里曾经硬编码 'zh-CN'（默认值与 placeholder 各一份），于是每个德语、
          // 韩语、阿拉伯语用户装上就默认拉中文简介和中文海报。app 出 17 种语言，
          // 没有哪种配当隐含默认值。
          //
          // 输入框显示的是**存的值**：空 = 按作品原语言，占位文案说明这一点。不把
          // 界面语言的具体串预填进去——预填后用户在没动过的框上按回车就会把
          // `en-US` 这种具体串写进偏好，「跟随」从此变成「钉死」，而界面上看不出
          // 区别。resetValue 写空串 = 一键回到跟随。
          SettingsTextItem(
            id: 'video.library.metadata_locale',
            title: t.video_source_scrape_locale,
            subtitle: t.video_source_scrape_locale_hint,
            icon: Icons.language_outlined,
            placeholder: t.video_source_scrape_locale_follow_original,
            value: (SettingsContext settingsContext) =>
                (settingsContext.appModel.prefsRepo.prefOf<String>(
                  kVideoMetadataLocalePref,
                  '',
                )).trim(),
            resetValue: (SettingsContext settingsContext) => '',
            onChanged: (SettingsContext settingsContext, String value) async {
              await commitVideoMetadataRuntimePreference(
                settingsContext,
                kVideoMetadataLocalePref,
                value,
              );
            },
          ),
          // 图片保留张数（Shoko TMDB.MaxAutoPosters / Backdrops / Logos，默认 10，
          // 0 = 不限）与演职员头像落地（AutoDownloadStaffImages）。改后经
          // commitVideoMetadataRuntimePreference 同款路径重建刮削快照。
          for (final (String key, String title, IconData icon) limit
              in <(String, String, IconData)>[
                (
                  kVideoMetadataMaxCoversPref,
                  t.video_metadata_max_covers,
                  Icons.image_outlined,
                ),
                (
                  kVideoMetadataMaxBackdropsPref,
                  t.video_metadata_max_backdrops,
                  Icons.panorama_outlined,
                ),
                (
                  kVideoMetadataMaxLogosPref,
                  t.video_metadata_max_logos,
                  Icons.title_outlined,
                ),
              ])
            SettingsStepperItem(
              id: 'video.library.${limit.$1}',
              title: limit.$2,
              subtitle: t.video_metadata_image_limit_hint,
              icon: limit.$3,
              value: (SettingsContext settingsContext) {
                final Object? raw = settingsContext.appModel.prefsRepo.getPref(
                  limit.$1,
                  defaultValue: kVideoMetadataDefaultMaxImages,
                );
                return (raw is int
                        ? raw
                        : int.tryParse('$raw') ??
                              kVideoMetadataDefaultMaxImages)
                    .toDouble();
              },
              step: 1,
              min: 0,
              max: 30,
              format: (double v) => '${v.round()}',
              onChanged: (SettingsContext settingsContext, double v) async {
                await settingsContext.appModel.prefsRepo.setPref(
                  limit.$1,
                  v.round(),
                );
                await settingsContext.appModel.downloadCenter
                    .reloadVideoDownloadPipelineRuntime();
              },
            ),
          SettingsSwitchItem(
            id: 'video.library.metadata_download_staff_images',
            title: t.video_metadata_download_staff_images,
            subtitle: t.video_metadata_download_staff_images_hint,
            icon: Icons.people_outline,
            value: (SettingsContext settingsContext) => settingsContext
                .appModel
                .prefsRepo
                .prefOf<bool>(kVideoMetadataStaffImagesPref, false),
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setPref(
                kVideoMetadataStaffImagesPref,
                value,
              );
              await settingsContext.appModel.downloadCenter
                  .reloadVideoDownloadPipelineRuntime();
            },
          ),
          // 识别词（设计稿 C 二期，对标 MoviePilot WordsMatcher）：用户词表在
          // 识别前改写标题、屏蔽发布组等噪声块、偏移集号。词表是多行文本，
          // 单行的 SettingsTextItem 装不下，所以走 action + 编辑对话框。
          SettingsActionItem(
            id: 'video.library.metadata_identifier_words',
            title: t.video_metadata_identifier_words,
            subtitle: t.video_metadata_identifier_words_hint,
            subtitleBuilder: videoScrapeIdentifierWordsSubtitle,
            icon: Icons.rule_outlined,
            cli: SettingsCliAction(
              params: const <SettingsCliParam>[
                SettingsCliParam(
                  'value',
                  help: '整份识别词表（多行文本，每行一条；空串 = 清空）',
                  required: false,
                ),
              ],
              run: commitVideoScrapeIdentifierWords,
            ),
            onTap: showVideoScrapeIdentifierWordsDialog,
          ),
          SettingsActionItem(
            id: 'video.library.scrape_records_clear_all',
            title: t.video_source_scrape_clear_all,
            subtitle: t.video_source_scrape_clear_all_summary,
            icon: Icons.delete_sweep_outlined,
            destructive: true,
            cli: SettingsCliAction(
              confirm: true,
              params: const <SettingsCliParam>[
                SettingsCliParam(
                  'files',
                  help:
                      'delete（默认）= 同时删除 Fushi 生成且未改动的 NFO 与图片；'
                      'keep = 只清记录，磁盘文件一个不动',
                  required: false,
                ),
              ],
              run: (SettingsContext c, Map<String, String> args) async {
                final String files = args['files'] ?? 'delete';
                if (files != 'delete' && files != 'keep') {
                  throw ArgumentError.value(
                    files,
                    'files',
                    'expected delete or keep',
                  );
                }
                try {
                  final VideoScrapeCleanupResult result =
                      await clearAllVideoScrapeRecords(
                        c.appModel.database,
                        mode: videoScrapeCleanupModeFor(
                          deleteGeneratedFiles: files == 'delete',
                        ),
                      );
                  return <String, Object?>{
                    'cleared': true,
                    'mode': result.mode.name,
                    'preservedFiles': result.preservedFiles,
                    'deletedGeneratedFiles': result.deletedGeneratedFiles,
                    'retainedGeneratedFiles': result.retainedGeneratedFiles,
                  };
                } on VideoScrapeCleanupBusyException {
                  throw StateError(t.video_source_scrape_clear_all_busy);
                }
              },
            ),
            onTap: (SettingsContext settingsContext) async {
              await showClearAllVideoScrapeRecordsAction(
                context: settingsContext.context,
                database: settingsContext.appModel.database,
                onCompleted: settingsContext.refresh,
              );
            },
          ),
        ],
      ),
      // mpv Lua 脚本（不 host 门控，全局设置页也可管理）：原先混在下面「播放中专属」
      // 的无标题分组里，在全局设置页显得来历不明；单独收进折叠的「高级」组。
      SettingsSection(
        id: 'video.section.advanced',
        presentation: SettingsSectionPresentation.collapsed,
        title: t.video_setting_mpv_group_advanced,
        items: <SettingsItem>[
          // mpv Lua 脚本：`<documents>/mpv_scripts` 整目录装载，对齐 mpv `scripts/`
          // 目录语义——目录里有就装、删文件即禁用，没有单独的启用开关。mpv 无
          // unload-script，删除一律下次进入视频页生效（见 video_lua_script_manager.dart）。
          // BUG-2032：随包 libmpv 没编 Lua 的平台（Windows / Android 随包自 BUG-3325
          // 起均已编入；iOS / macOS 未验证）在副标题如实说明，导入照样可做。
          SettingsActionItem(
            id: 'video.player.mpv_lua_scripts_import',
            title: t.video_setting_mpv_lua_scripts_import,
            subtitle: t.video_setting_mpv_lua_scripts_import_hint,
            subtitleBuilder: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoMpvLuaCapability ==
                    MpvLuaCapability.unavailable
                ? '${t.video_setting_mpv_lua_scripts_unavailable}\n'
                      '${t.video_setting_mpv_lua_scripts_import_hint}'
                : t.video_setting_mpv_lua_scripts_import_hint,
            icon: Icons.note_add_outlined,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 214,
              section: t.video_setting_mpv_group_advanced,
            ),
            // CLI 直接给脚本路径（代替系统文件选择器），同一个导入函数。
            cli: SettingsCliAction(
              params: const <SettingsCliParam>[
                SettingsCliParam(
                  'value',
                  help: '要导入的 .lua 文件绝对路径（多个用 | 分隔；同名覆盖）',
                ),
              ],
              run: (SettingsContext c, Map<String, String> args) async {
                final List<String> paths = <String>[
                  for (final String raw in args['value']!.split('|'))
                    if (raw.trim().isNotEmpty) raw.trim(),
                ];
                for (final String path in paths) {
                  if (!p.isAbsolute(path) ||
                      !path.toLowerCase().endsWith('.lua')) {
                    throw ArgumentError('不是 .lua 文件的绝对路径：$path');
                  }
                  if (!File(path).existsSync()) {
                    throw ArgumentError('文件不存在：$path');
                  }
                }
                final List<String> imported = <String>[
                  for (final String path in paths)
                    await importLuaScriptFile(path),
                ];
                await videoQuickSettingsHostOf(c)?.onLuaScriptsChanged?.call();
                return <String, Object?>{'imported': imported};
              },
            ),
            onTap: (SettingsContext settingsContext) async {
              final FilePickerResult? result = await pickFilesByExtensions(
                context: settingsContext.context,
                allowedExtensions: const <String>['lua'],
                allowMultiple: true,
              );
              if (result == null) return;
              bool imported = false;
              for (final PlatformFile f in result.files) {
                final String? path = f.path;
                if (path == null) continue;
                await importLuaScriptFile(path);
                imported = true;
              }
              if (!imported) return;
              // BUG-2032：导入即生效。host 在场把目录（含刚导入的）即时装进活播放器
              // （幂等）；不在场时下次进入视频页按目录装载。
              await videoQuickSettingsHostOf(
                settingsContext,
              )?.onLuaScriptsChanged?.call();
              _showVideoSettingsSnackBar(
                settingsContext,
                t.video_setting_mpv_lua_scripts_imported,
              );
              settingsContext.refresh();
            },
          ),
          // BUG-2032：脚本清单 + 每脚本运行态（播放中：已装载 / 报错原文；无播放器
          // 只列文件名）+ 输入边界说明。"貌似用不了"在这里变成"哪个脚本报了什么"。
          SettingsCustomItem(
            id: 'video.player.mpv_lua_scripts_list',
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 215,
              section: t.video_setting_mpv_group_advanced,
            ),
            // 目录即真相：列表 = 目录里的 *.lua，增 = 导入（复制进目录），删 = 删掉
            // 目录里的那个文件（mpv 无 unload-script，下次进入视频页生效）。
            cliList: SettingsCliList(
              creationUndo: (
                add:
                    (
                      SettingsContext c,
                      Map<String, String> fields,
                      Map<String, Object?> receipt,
                    ) async {
                      final String source = fields['path']!;
                      final String name = p.basename(source);
                      if (!name.toLowerCase().endsWith(kLuaScriptExtension) ||
                          !await File(source).exists()) {
                        throw ArgumentError('不是存在的 .lua 文件：$source');
                      }
                      final Directory dir = await mpvLuaScriptDirectory();
                      final File file = File(p.join(dir.path, name));
                      final List<int> data = await File(source).readAsBytes();
                      try {
                        await file.create(exclusive: true);
                      } on PathExistsException {
                        throw ArgumentError('同名脚本已存在，不能覆盖：$name');
                      }
                      await file.writeAsBytes(data);
                      receipt.addAll(<String, Object?>{
                        'name': name,
                        'digest': sha256.convert(data).toString(),
                      });
                      await videoQuickSettingsHostOf(
                        c,
                      )?.onLuaScriptsChanged?.call();
                      return <String, Object?>{'id': name, 'path': name};
                    },
                restore:
                    (SettingsContext c, Map<String, Object?> receipt) async {
                      final Object? name = receipt['name'],
                          digest = receipt['digest'];
                      if (name is! String ||
                          digest is! String ||
                          p.basename(name) != name ||
                          !name.toLowerCase().endsWith(kLuaScriptExtension)) {
                        return false;
                      }
                      final Directory dir = await mpvLuaScriptDirectory();
                      final File file = File(p.join(dir.path, name));
                      if (!p.isWithin(dir.path, file.path) ||
                          !await removeCreatedFileIfCurrent(file, digest)) {
                        return false;
                      }
                      await videoQuickSettingsHostOf(
                        c,
                      )?.onLuaScriptsChanged?.call();
                      return true;
                    },
              ),
              fields: const <SettingsCliParam>[
                SettingsCliParam('path', help: '要导入的 .lua 文件绝对路径', path: true),
              ],
              list: (SettingsContext c) async {
                final Map<String, String?> states =
                    videoQuickSettingsHostOf(c)?.luaScriptStates?.value ??
                    const <String, String?>{};
                return <Map<String, Object?>>[
                  for (final String path in await listLuaScriptPaths())
                    <String, Object?>{
                      'id': p.basename(path),
                      'path': path,
                      if (states.containsKey(path))
                        'state': states[path] ?? 'loaded',
                    },
                ];
              },
              add: (SettingsContext c, Map<String, String> fields) async {
                final String path = fields['path']!;
                if (!path.toLowerCase().endsWith('.lua') ||
                    !File(path).existsSync()) {
                  throw ArgumentError('不是存在的 .lua 文件：$path');
                }
                final String imported = await importLuaScriptFile(path);
                await videoQuickSettingsHostOf(c)?.onLuaScriptsChanged?.call();
                return <String, Object?>{
                  'id': p.basename(imported),
                  'path': imported,
                };
              },
              remove: (SettingsContext c, String id) async {
                final Directory dir = await mpvLuaScriptDirectory();
                final File file = File(p.join(dir.path, id));
                if (!p.isWithin(dir.path, file.path) || !file.existsSync()) {
                  throw ArgumentError('脚本目录里没有 $id');
                }
                await file.delete();
              },
            ),
            builder: buildVideoLuaScriptList,
          ),
          // 复制目录路径（全平台一致，不做平台分支的文件管理器跳转）：用户拿路径
          // 自行增删/编辑脚本文件。
          SettingsActionItem(
            id: 'video.player.mpv_lua_scripts_dir',
            title: t.video_setting_mpv_lua_scripts_dir_copy,
            icon: Icons.folder_copy_outlined,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 216,
              section: t.video_setting_mpv_group_advanced,
            ),
            // CLI 直接回报目录路径（不经剪贴板）。
            cli: SettingsCliAction(
              run: (SettingsContext c, Map<String, String> args) async =>
                  <String, Object?>{
                    'path': (await mpvLuaScriptDirectory()).path,
                  },
            ),
            onTap: (SettingsContext settingsContext) async {
              final String dirPath = (await mpvLuaScriptDirectory()).path;
              await Clipboard.setData(ClipboardData(text: dirPath));
              _showVideoSettingsSnackBar(
                settingsContext,
                '${t.video_setting_mpv_lua_scripts_dir_copied}\n$dirPath',
              );
            },
          ),
        ],
      ),
      // ── 播放中专属（控制器绑定 / 仅播放页有意义）───────────────────────────
      // 全部 host 门控：全局设置页 `SettingsContext.video == null` 恒隐藏（本 section
      // 渲染为空被丢弃），播放页面板经 VideoPlacement 投影到对应分类。builder 集中在
      // video_settings_actions.dart（settings/ 不引播放器依赖）。
      SettingsSection(
        id: 'video.section.session',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        items: <SettingsItem>[
          // TODO-1158：多档画质入口（HLS master 或 YouTube 流时显示）。
          //
          // BUG-1268：判据**只看 [onOpenQuality] 是否接线**，不再叠加
          // `qualityOptionCount > 0`。页面侧 `onOpenQuality` 已经是
          // `_hasQualityMenu ? _showQualityMenu : null`（HLS master 或 YouTube 流才非
          // null），已是「有画质菜单」的准确语义；而 [qualityOptionCount] 对 YouTube 是
          // **懒解析**结果——档位要等用户点开菜单触发 `getManifest` 才有，点开之前恒 0。
          // 两个条件与一起就成了自锁：要显示入口得先有档位、要有档位得先点入口，于是
          // YouTube 播放时这一行**永远不出现**，桌面端只剩右键菜单（它用的是
          // `_hasQualityMenu`，判据本就不一致），移动端则彻底没有调画质的入口。
          SettingsCustomItem(
            id: 'video.player.quality_entry',
            visible: (SettingsContext c) =>
                videoQuickSettingsHostOf(c)?.onOpenQuality != null,
            video: VideoPlacement(group: VideoGroup.playback, order: 10),
            // 控制通道：列出 / 切换当前视频的画质档；不在播放或没有多档时 409。
            cliAction: SettingsCliAction(
              offPageRunnable: true,
              params: const <SettingsCliParam>[
                SettingsCliParam(
                  'select',
                  help:
                      '切到哪一档（id 见不带参数时列出的 choices，如 hls:0 / '
                      'youtube:auto / server:original）；不给 = 只列出',
                  required: false,
                ),
              ],
              run: (SettingsContext c, Map<String, String> args) =>
                  videoQualityForCli(c, args['select']),
            ),
            builder: buildVideoQualityEntryRow,
          ),
          // 倍速：MD3 全长滑条（0.5–2.0，0.1 步）；拖动实时预览（下发真实播放倍速，
          // 不落盘），松手提交并持久化。
          SettingsSliderItem(
            id: 'video.player.speed',
            title: t.video_setting_speed,
            icon: Icons.speed_outlined,
            visible: videoHostVisible,
            video: VideoPlacement(group: VideoGroup.playback, order: 50),
            min: 0.5,
            max: 2.0,
            divisions: 15,
            label: (double v) => '${v.toStringAsFixed(1)}x',
            value: (SettingsContext c) =>
                snapVideoSpeed(videoQuickSettingsHostOf(c)!.speed()),
            onChanged: (SettingsContext c, double v) async {
              await videoQuickSettingsHostOf(
                c,
              )!.onPreviewSpeed(snapVideoSpeed(v));
            },
            onChangeEnd: (SettingsContext c, double v) async {
              await videoQuickSettingsHostOf(c)!.onSetSpeed(snapVideoSpeed(v));
            },
          ),
          // 倍速快捷键步进（+/- 每按一次的增量）。
          SettingsStepperItem(
            id: 'video.playback.speed_step',
            title: t.video_setting_speed_step,
            icon: Icons.speed_outlined,
            visible: videoHostVisible,
            video: VideoPlacement(group: VideoGroup.playback, order: 100),
            value: (SettingsContext c) => currentVideoAsbConfig(c).speedStep,
            step: 0.05,
            min: 0.05,
            max: 0.5,
            format: (double v) => v.toStringAsFixed(2),
            onChanged: (SettingsContext c, double v) async {
              await commitVideoAsbConfig(
                c,
                (VideoAsbplayerConfig a) =>
                    a.copyWith(speedStep: double.parse(v.toStringAsFixed(2))),
              );
            },
            defaultValue: VideoAsbplayerConfig.defaults.speedStep,
          ),
          // TODO-1351：音频轨切换区（「音频」分类，参考「检查器」音频 tab）。
          SettingsCustomItem(
            id: 'video.player.audio_track',
            cliAction: const SettingsCliAction.unsupported(
              '播放中在命令行用 `fushi_cli video audio` 列出音轨，`fushi_cli video audio <id>` 切换',
            ),
            visible: videoHostVisible,
            video: VideoPlacement(
              group: VideoGroup.audio,
              order: 10,
              section: t.video_audio_track,
            ),
            builder: buildVideoAudioTrackSection,
          ),
          // TODO-1351：字幕轨/字幕源切换区（「字幕」分类顶部）。
          SettingsCustomItem(
            id: 'video.player.subtitle_track',
            cliAction: const SettingsCliAction.unsupported(
              '播放中在命令行用 `fushi_cli video subs` 列出字幕，`video sub <id>` / `video sub2 <id>` 选主 / 副字幕，`video sub-import <文件>` 导入',
            ),
            visible: (SettingsContext c) =>
                videoQuickSettingsHostOf(c)?.subtitleTrackSection != null,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 10,
              section: t.video_menu_subtitle_track,
            ),
            builder: buildVideoSubtitleTrackSection,
          ),
          // 字幕调轴（A/V 延迟 + 自动对轴 + 波形对轴入口）。
          SettingsCustomItem(
            id: 'video.player.subtitle_sync',
            visible: videoHostVisible,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 20,
              section: t.video_setting_av_delay,
            ),
            // 控制通道：值 = 主 / 副轨延迟，动作 = 自动对轴；都只在播放中有效（不在
            // 播放时 409），行在全局设置页按 host 隐藏，所以声明 offPage。
            cliValue: const SettingsCliValue(
              help:
                  '整数毫秒（主字幕延迟），或 {"delayMs": 主, "secondaryDelayMs": 副 | '
                  'null}（副轨 null = 跟随主字幕）；只在播放中可用',
              offPageWritable: true,
              read: readVideoSubtitleSyncForCli,
              write: writeVideoSubtitleSyncForCli,
            ),
            cliAction: SettingsCliAction(
              offPageRunnable: true,
              run: (SettingsContext c, Map<String, String> _) =>
                  videoSubtitleAutoAlignForCli(c),
            ),
            builder: buildVideoSubtitleSyncRow,
          ),
          // 一键无背景：与相邻 bg_opacity 滑到 0 等效的便捷动作，全局设置页有意不
          // 单列（冗余），播放页快捷面板保留。
          SettingsActionItem(
            id: 'video.subtitle.no_background',
            title: t.video_setting_subtitle_no_background,
            subtitle: t.video_setting_subtitle_no_background_hint,
            icon: Icons.format_color_reset_outlined,
            visible: videoHostVisible,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 120,
              section: t.video_setting_subtitle_appearance,
            ),
            cli: const SettingsCliAction.tap(offPageRunnable: true),
            onTap: (SettingsContext c) async {
              await commitVideoSubtitleStyle(
                c,
                (VideoSubtitleStyle s) => s.copyWith(backgroundOpacity: 0),
              );
            },
          ),
          SettingsActionItem(
            id: 'video.player.subtitle_style_reset',
            title: t.video_setting_subtitle_reset,
            icon: Icons.restart_alt_outlined,
            visible: videoHostVisible,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 150,
              section: t.video_setting_subtitle_appearance,
            ),
            cli: const SettingsCliAction.tap(offPageRunnable: true),
            onTap: (SettingsContext c) async {
              await commitVideoSubtitleStyle(
                c,
                (VideoSubtitleStyle _) => VideoSubtitleStyle.defaults,
              );
            },
          ),
          // 着色器内嵌管理视图（导入/发现/下载/勾选/一键选档，需文件系统 + 实时应用）。
          SettingsCustomItem(
            id: 'video.player.shaders',
            visible: videoHostVisible,
            video: VideoPlacement(group: VideoGroup.shaders, order: 10),
            cliList: videoShadersCliList,
            builder: buildVideoShaderManager,
          ),
          // 原始 mpv.conf 多行逃生口（高级）。
          SettingsCustomItem(
            id: 'video.player.mpv_raw',
            visible: videoHostVisible,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 210,
              section: t.video_setting_mpv_group_advanced,
            ),
            cliValue: videoMpvRawConfCli,
            builder: buildVideoMpvRawConfField,
          ),
          // 重置：全部回 mpv 默认（含清空原始 conf 框，经 pref 回填输入框）。
          SettingsActionItem(
            id: 'video.player.mpv_reset',
            title: t.video_setting_mpv_reset,
            icon: Icons.restart_alt_outlined,
            visible: videoHostVisible,
            video: VideoPlacement(group: VideoGroup.mpv, order: 220),
            cli: const SettingsCliAction.tap(offPageRunnable: true),
            onTap: (SettingsContext c) async {
              await commitVideoMpvConfig(
                c,
                (VideoMpvConfig _) => VideoMpvConfig.defaults,
              );
            },
          ),
          // TODO-1376：自动匹配失败/错集时的手动搜索选集入口（回调由视频页开搜索侧栏）。
          SettingsNavigationItem(
            id: 'video.player.danmaku_manual_match',
            title: t.video_setting_danmaku_manual_match,
            subtitle: t.video_setting_danmaku_manual_match_hint,
            icon: Icons.manage_search_outlined,
            showIcon: true,
            visible: (SettingsContext c) =>
                videoQuickSettingsHostOf(c)?.onManualDanmakuMatch != null,
            video: VideoPlacement(group: VideoGroup.danmaku, order: 30),
            onTap: (SettingsContext c) {
              videoQuickSettingsHostOf(c)!.onManualDanmakuMatch!();
            },
          ),
          // TODO-1376：弹幕样式（字号/不透明度/速度/显示区域）。拖动即时预览，松手落盘。
          _videoDanmakuStyleSliderItem(
            id: 'video.danmaku.font_scale',
            title: t.video_setting_danmaku_font_scale,
            subtitle: t.video_setting_danmaku_font_scale_hint,
            icon: Icons.format_size_outlined,
            order: 50,
            min: VideoDanmakuStyle.minFontScale,
            max: VideoDanmakuStyle.maxFontScale,
            divisions: 15,
            step: 0.1,
            label: (double v) => '${v.toStringAsFixed(1)}x',
            read: (VideoDanmakuStyle s) => s.fontScale,
            write: (VideoDanmakuStyle s, double v) => s.copyWith(fontScale: v),
          ),
          _videoDanmakuStyleSliderItem(
            id: 'video.danmaku.opacity',
            title: t.video_setting_danmaku_opacity,
            subtitle: t.video_setting_danmaku_opacity_hint,
            icon: Icons.opacity_outlined,
            order: 60,
            min: VideoDanmakuStyle.minOpacity,
            max: VideoDanmakuStyle.maxOpacity,
            divisions: 9,
            step: 0.1,
            label: (double v) => '${(v * 100).round()}%',
            read: (VideoDanmakuStyle s) => s.opacity,
            write: (VideoDanmakuStyle s, double v) => s.copyWith(opacity: v),
          ),
          _videoDanmakuStyleSliderItem(
            id: 'video.danmaku.speed',
            title: t.video_setting_danmaku_speed,
            subtitle: t.video_setting_danmaku_speed_hint,
            icon: Icons.fast_forward_outlined,
            order: 70,
            min: VideoDanmakuStyle.minSpeedScale,
            max: VideoDanmakuStyle.maxSpeedScale,
            divisions: 15,
            step: 0.1,
            label: (double v) => '${v.toStringAsFixed(1)}x',
            read: (VideoDanmakuStyle s) => s.speedScale,
            write: (VideoDanmakuStyle s, double v) => s.copyWith(speedScale: v),
          ),
          _videoDanmakuStyleSliderItem(
            id: 'video.danmaku.area',
            title: t.video_setting_danmaku_area,
            subtitle: t.video_setting_danmaku_area_hint,
            icon: Icons.vertical_align_top_outlined,
            order: 80,
            min: VideoDanmakuStyle.minAreaFraction,
            max: VideoDanmakuStyle.maxAreaFraction,
            divisions: 15,
            step: 0.05,
            label: (double v) => '${(v * 100).round()}%',
            read: (VideoDanmakuStyle s) => s.areaFraction,
            write: (VideoDanmakuStyle s, double v) =>
                s.copyWith(areaFraction: v),
          ),
          // TODO-1376：弹幕屏蔽词/正则过滤（多行文本）。
          SettingsCustomItem(
            id: 'video.player.danmaku_block_rules',
            visible: videoHostVisible,
            video: VideoPlacement(
              group: VideoGroup.danmaku,
              order: 90,
              section: t.video_setting_danmaku_block_rules,
            ),
            cliValue: videoDanmakuBlockRulesCli,
            builder: buildVideoDanmakuBlockRulesField,
          ),
          // 控制条 9 槽位拖拽编辑器（TODO-274/312 phase 2）。
          SettingsCustomItem(
            id: 'video.player.controls_editor',
            visible: videoHostVisible,
            video: VideoPlacement(group: VideoGroup.controls, order: 10),
            cliValue: videoControlLayoutCli,
            builder: buildVideoControlLayoutEditor,
          ),
        ],
      ),
    ],
  );
}

/// 「视频 › 控制条布局」子页（不在播放器里时用）：编辑器直接读写偏好，下次打开
/// 视频生效。子页共用父分类 id。
SettingsDestination buildVideoControlLayoutSettingsDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.video,
    title: t.settings_custom_layouts_video_controls,
    summary: t.settings_custom_layouts_video_controls_hint,
    icon: FushiIcons.dashboardCustomize,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'video.section.control_layout',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'video.controls.layout_editor',
            searchTitle: t.settings_custom_layouts_video_controls,
            cliValue: videoControlLayoutCli,
            builder: buildVideoControlLayoutSettingsEditor,
          ),
        ],
      ),
    ],
  );
}

/// 「视频 › 沉浸模式按钮」子页（不在播放器里时用，「外观 › 自定义布局」链入）：
/// 编辑器直接读写偏好，下次打开视频生效。子页共用父分类 id。
SettingsDestination buildVideoImmersiveLayoutSettingsDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.video,
    title: t.video_control_immersive_layout_title,
    summary: t.settings_custom_layouts_video_immersive_hint,
    icon: FushiIcons.dashboardCustomize,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'video.section.immersive_layout',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'video.controls.immersive_layout_editor',
            searchTitle: t.video_control_immersive_layout_title,
            cliValue: videoImmersiveControlLayoutCli,
            builder: buildVideoImmersiveControlLayoutSettingsEditor,
          ),
        ],
      ),
    ],
  );
}

/// 「视频 › 遥控器按钮」子页（「外观 › 自定义布局」链入）：遥控页控制卡的按钮
/// 布局，与遥控页 ⋯ 菜单「自定义按钮」同一个编辑器、同一份偏好
/// `video_remote_control_layout`。子页共用父分类 id。
SettingsDestination buildVideoRemoteLayoutSettingsDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.video,
    title: t.settings_custom_layouts_video_remote,
    summary: t.video_remote_control_editor_hint,
    icon: FushiIcons.dashboardCustomize,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'video.section.remote_layout',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'video.remote.control_layout_editor',
            searchTitle: t.settings_custom_layouts_video_remote,
            cliValue: videoRemoteControlLayoutCli,
            builder: buildVideoRemoteControlLayoutSettingsEditor,
          ),
        ],
      ),
    ],
  );
}

/// 遥控器按钮布局在控制通道上的读写：布局 JSON（`{"version":1,"slots":{"primary":
/// [...],"secondary":[...]},"removed":[...]}`，config get 的输出可改后原样写回）。
/// 严格解码（坏输入报错，不会静默写成出厂布局）；落盘与编辑器同一个
/// `setVideoRemoteControlLayout`（开着的遥控页经偏好通知重建）。
final SettingsCliValue videoRemoteControlLayoutCli = SettingsCliValue(
  help: '<遥控器布局 JSON，含 version 与 slots>（config get 的输出可改后原样写回）',
  read: (SettingsContext c) => c.prefs.videoRemoteControlLayout.encode(),
  write: (SettingsContext c, String raw) => c.prefs.setVideoRemoteControlLayout(
    parseVideoRemoteControlLayoutCli(raw),
  ),
);

/// [videoRemoteControlLayoutCli] 的写法解析（纯函数，便于单测）；结构不对抛
/// [FormatException]（→ 400）。
VideoRemoteControlLayout parseVideoRemoteControlLayoutCli(String raw) =>
    VideoRemoteControlLayout.decodeStrict(decodeControlLayoutCliJson(raw));

/// 遥控器按钮布局编辑器（设置页版）：直接读写偏好，开着的遥控页经偏好通知重建。
/// 与遥控页 sheet 同一写法：本地先换布局再异步落盘。
Widget buildVideoRemoteControlLayoutSettingsEditor(SettingsContext context) {
  final PreferencesRepository prefs = context.prefs;
  VideoRemoteControlLayout current = prefs.videoRemoteControlLayout;
  return StatefulBuilder(
    builder: (BuildContext buildContext, StateSetter setState) {
      return VideoRemoteControlEditor(
        layout: current,
        isTouchControls: !isDesktopPlatform,
        onLayoutChanged: (VideoRemoteControlLayout next) {
          if (next == current) return;
          setState(() => current = next);
          unawaited(prefs.setVideoRemoteControlLayout(next));
        },
      );
    },
  );
}

/// 「视频 › 画面与画质」子页：画面填充、画质增强 / 解码、HDR、色彩四组。零参、
/// 构造期只读 i18n 常量（schema 树按 locale 缓存）；子页共用父分类 id。
SettingsDestination buildVideoPictureDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.video,
    title: t.settings_video_picture_title,
    summary: t.settings_video_picture_hint,
    icon: FushiIcons.settings,
    sections: <SettingsSection>[
      // 缩放与比例：画面怎么填进播放区域（缩放模式、窗口比例）与 mpv 几何（比例 /
      // 旋转 / 缩放 / 平移裁切）是同一件事的两层，放在一处调。几何项与首页同源
      // （同一 videoMpvConfig；无 host 下次开视频应用，host 在场即改即生效）。
      SettingsSection(
        id: 'video.section.display',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_video_scaling_section,
        items: <SettingsItem>[
          SettingsSegmentedItem<VideoFitMode>(
            id: 'video.playback.picture_fit',
            title: t.video_setting_picture_fit,
            subtitle: t.video_setting_picture_fit_hint,
            icon: Icons.fit_screen_outlined,
            dropdown: true,
            video: VideoPlacement(group: VideoGroup.playback, order: 30),
            options: <SettingsSegmentOption<VideoFitMode>>[
              SettingsSegmentOption<VideoFitMode>(
                value: VideoFitMode.cover,
                label: t.video_setting_picture_fit_cover,
              ),
              SettingsSegmentOption<VideoFitMode>(
                value: VideoFitMode.contain,
                label: t.video_setting_picture_fit_contain,
              ),
              SettingsSegmentOption<VideoFitMode>(
                value: VideoFitMode.fill,
                label: t.video_setting_picture_fit_fill,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoFitMode,
            onChanged:
                (SettingsContext settingsContext, VideoFitMode mode) async {
                  await setVideoFitModeDual(settingsContext, mode);
                },
            defaultValue: VideoFitMode.contain,
          ),
          SettingsSwitchItem(
            id: 'video.playback.lock_window_aspect',
            title: t.video_setting_lock_window_aspect,
            subtitle: t.settings_video_lock_window_aspect_hint,
            icon: Icons.aspect_ratio_outlined,
            visible: (_) => isDesktopPlatform,
            video: VideoPlacement(group: VideoGroup.playback, order: 40),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoLockWindowAspectRatio,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await setVideoLockWindowAspectRatioDual(settingsContext, value);
            },
            defaultValue: false,
          ),
          // 拍板台 P9AS-fvjJh：竖屏播放三项，仅手机 / 平板（桌面窗口不走设备方向）。
          // 进入方向只在下次打开视频时生效；播放中转屏用控件栏的转屏按钮。
          SettingsSegmentedItem<String>(
            id: 'video.playback.entry_orientation',
            title: t.video_setting_entry_orientation,
            subtitle: t.video_setting_entry_orientation_hint,
            icon: FushiIcons.screenRotation,
            visible: (_) => isMobilePlatform,
            video: VideoPlacement(group: VideoGroup.playback, order: 41),
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: VideoEntryOrientation.landscape.storageValue,
                label: t.video_setting_entry_orientation_landscape,
              ),
              SettingsSegmentOption<String>(
                value: VideoEntryOrientation.videoAspect.storageValue,
                label: t.video_setting_entry_orientation_video,
              ),
              SettingsSegmentOption<String>(
                value: VideoEntryOrientation.sensor.storageValue,
                label: t.video_setting_entry_orientation_sensor,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                VideoEntryOrientation.fromStorage(
                  settingsContext.appModel.prefsRepo.videoEntryOrientation,
                ).storageValue,
            onChanged: (SettingsContext settingsContext, String value) async {
              await settingsContext.appModel.prefsRepo.setVideoEntryOrientation(
                value,
              );
            },
            defaultValue: VideoEntryOrientation.landscape.storageValue,
          ),
          SettingsSwitchItem(
            id: 'video.playback.portrait_subtitle_list',
            title: t.video_setting_portrait_subtitle_list,
            subtitle: t.video_setting_portrait_subtitle_list_hint,
            icon: FushiIcons.splitscreen,
            visible: (_) => isMobilePlatform,
            video: VideoPlacement(group: VideoGroup.playback, order: 42),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoPortraitSubtitleList,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setVideoPortraitSubtitleList(value);
            },
            defaultValue: true,
          ),
          SettingsSwitchItem(
            id: 'video.playback.background_play',
            title: t.video_setting_background_play,
            subtitle: t.video_setting_background_play_hint,
            icon: FushiIcons.audiobook,
            // 桌面最小化本来就不暂停视频（BUG-2544 只在移动端的 `paused` 暂停），
            // 这个开关只对手机 / 平板有意义（拍板台 42UUu_kcwD）。
            visible: (_) => isMobilePlatform,
            video: VideoPlacement(group: VideoGroup.playback, order: 44),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoBackgroundPlay,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setVideoBackgroundPlay(
                value,
              );
            },
            defaultValue: false,
          ),
          SettingsSwitchItem(
            id: 'video.playback.remember_orientation',
            title: t.video_setting_remember_orientation,
            subtitle: t.video_setting_remember_orientation_hint,
            icon: FushiIcons.bookmark,
            visible: (_) => isMobilePlatform,
            video: VideoPlacement(group: VideoGroup.playback, order: 43),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoRememberOrientation,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setVideoRememberOrientation(value);
            },
            defaultValue: false,
          ),
          SettingsSegmentedItem<String>(
            id: 'video.geometry.aspect',
            title: t.video_setting_mpv_aspect,
            icon: Icons.aspect_ratio_outlined,
            dropdown: true,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 90,
              section: t.video_setting_mpv_group_geometry,
            ),
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: '-1',
                label: t.video_setting_mpv_aspect_auto,
              ),
              const SettingsSegmentOption<String>(value: '16:9', label: '16:9'),
              const SettingsSegmentOption<String>(value: '4:3', label: '4:3'),
              const SettingsSegmentOption<String>(
                value: '2.35:1',
                label: '2.35:1',
              ),
              const SettingsSegmentOption<String>(value: '1:1', label: '1:1'),
            ],
            selected: (SettingsContext settingsContext) =>
                currentVideoMpvConfig(settingsContext).aspectOverride,
            onChanged: (SettingsContext settingsContext, String value) async {
              await commitVideoMpvConfig(
                settingsContext,
                (VideoMpvConfig c) => c.copyWith(aspectOverride: value),
              );
            },
            defaultValue: VideoMpvConfig.defaults.aspectOverride,
          ),
          SettingsSegmentedItem<int>(
            id: 'video.geometry.rotate',
            title: t.video_setting_mpv_rotate,
            icon: FushiIcons.screenRotation,
            dropdown: true,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 80,
              section: t.video_setting_mpv_group_geometry,
            ),
            options: const <SettingsSegmentOption<int>>[
              SettingsSegmentOption<int>(value: 0, label: '0°'),
              SettingsSegmentOption<int>(value: 90, label: '90°'),
              SettingsSegmentOption<int>(value: 180, label: '180°'),
              SettingsSegmentOption<int>(value: 270, label: '270°'),
            ],
            selected: (SettingsContext settingsContext) =>
                currentVideoMpvConfig(settingsContext).videoRotate,
            onChanged: (SettingsContext settingsContext, int value) async {
              await commitVideoMpvConfig(
                settingsContext,
                (VideoMpvConfig c) => c.copyWith(videoRotate: value),
              );
            },
            defaultValue: VideoMpvConfig.defaults.videoRotate,
          ),
          SettingsSliderItem(
            id: 'video.geometry.zoom',
            title: t.video_setting_mpv_zoom,
            icon: Icons.zoom_out_map_outlined,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 100,
              section: t.video_setting_mpv_group_geometry,
            ),
            min: -2,
            max: 2,
            divisions: 40,
            label: (double v) => v.toStringAsFixed(2),
            value: (SettingsContext settingsContext) =>
                currentVideoMpvConfig(settingsContext).videoZoom.clamp(-2, 2),
            // 播放中拖动逐 tick 写穿实时生效（旧面板行为）；全局设置页松手才落盘。
            onChanged: (SettingsContext settingsContext, double v) async {
              if (!videoHostVisible(settingsContext)) return;
              await commitVideoMpvConfig(
                settingsContext,
                (VideoMpvConfig c) => c.copyWith(videoZoom: v),
              );
            },
            onChangeEnd: (SettingsContext settingsContext, double v) async {
              await commitVideoMpvConfig(
                settingsContext,
                (VideoMpvConfig c) => c.copyWith(videoZoom: v),
              );
            },
            defaultValue: VideoMpvConfig.defaults.videoZoom,
          ),
          SettingsSliderItem(
            id: 'video.geometry.panscan',
            title: t.video_setting_mpv_panscan,
            icon: Icons.crop_outlined,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 110,
              section: t.video_setting_mpv_group_geometry,
            ),
            min: 0,
            max: 1,
            divisions: 20,
            label: (double v) => v.toStringAsFixed(2),
            value: (SettingsContext settingsContext) =>
                currentVideoMpvConfig(settingsContext).panscan.clamp(0, 1),
            onChanged: (SettingsContext settingsContext, double v) async {
              if (!videoHostVisible(settingsContext)) return;
              await commitVideoMpvConfig(
                settingsContext,
                (VideoMpvConfig c) => c.copyWith(panscan: v),
              );
            },
            onChangeEnd: (SettingsContext settingsContext, double v) async {
              await commitVideoMpvConfig(
                settingsContext,
                (VideoMpvConfig c) => c.copyWith(panscan: v),
              );
            },
            defaultValue: VideoMpvConfig.defaults.panscan,
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.quality',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.video_setting_mpv_group_quality,
        items: <SettingsItem>[
          // 画质增强（mpv 内置高质量缩放开关）+ 解码 / 去色带 / 循环：这些 mpv 配置项
          // 都序列化进 videoMpvConfig，无 host 时下次打开视频 applyMpvConfigToPlayer
          // 应用，host 在场即改即生效。着色器档位选择需下载 + 文件系统，仍只在播放页
          // 「画质增强」分类里调（本开关在面板里由着色器管理视图承载，无 placement）。
          SettingsSwitchItem(
            id: 'video.quality.enhancement',
            title: t.video_shader_quality_tier,
            subtitle: t.video_quality_enhancement_hint,
            icon: Icons.auto_fix_high_outlined,
            value: (SettingsContext settingsContext) =>
                currentVideoMpvConfig(settingsContext).highQuality,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await commitVideoMpvConfig(
                settingsContext,
                (VideoMpvConfig c) => c.copyWith(highQuality: value),
              );
            },
            defaultValue: VideoMpvConfig.defaults.highQuality,
          ),
          SettingsSegmentedItem<String>(
            id: 'video.quality.hwdec',
            title: t.video_setting_mpv_hwdec,
            subtitle: t.settings_video_hwdec_hint,
            icon: FushiIcons.chip,
            dropdown: true,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 10,
              section: t.video_setting_mpv_group_decode,
            ),
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: 'no',
                label: t.video_setting_mpv_hwdec_off,
              ),
              SettingsSegmentOption<String>(
                value: 'auto-safe',
                label: t.video_setting_mpv_hwdec_auto,
              ),
              SettingsSegmentOption<String>(
                value: 'auto-copy',
                label: t.video_setting_mpv_hwdec_copy,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                currentVideoMpvConfig(settingsContext).hwdec,
            onChanged: (SettingsContext settingsContext, String value) async {
              await commitVideoMpvConfig(
                settingsContext,
                (VideoMpvConfig c) => c.copyWith(hwdec: value),
              );
            },
            defaultValue: VideoMpvConfig.defaults.hwdec,
          ),
          // S 形上采样（sigmoid-upscaling）：与「画质增强/着色器等级」并列的一档可选画质
          // 开关（TODO-1120/BUG-538）。默认关（性能占用偏大，见 VideoMpvConfig.defaults）。
          _videoMpvSwitchItem(
            id: 'video.quality.sigmoid',
            title: t.video_setting_mpv_sigmoid,
            subtitle: t.video_setting_mpv_sigmoid_hint,
            icon: Icons.show_chart_outlined,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 60,
              section: t.video_setting_mpv_group_quality,
            ),
            read: (VideoMpvConfig c) => c.sigmoidUpscaling,
            write: (VideoMpvConfig c, bool v) =>
                c.copyWith(sigmoidUpscaling: v),
          ),
          _videoMpvSwitchItem(
            id: 'video.quality.deband',
            title: t.video_setting_mpv_deband,
            icon: Icons.gradient_outlined,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 20,
              section: t.video_setting_mpv_group_quality,
            ),
            read: (VideoMpvConfig c) => c.deband,
            write: (VideoMpvConfig c, bool v) => c.copyWith(deband: v),
          ),
          // TODO-1247：把播放页内 mpv 画质组里的其余布尔项平移到首页（纯 pref），与播放
          // 页内设置同源，消除「首页改不了」。（「单文件循环」已移到「播放」分区。）
          _videoMpvSwitchItem(
            id: 'video.quality.dither',
            title: t.video_setting_mpv_dither,
            icon: Icons.grain_outlined,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 30,
              section: t.video_setting_mpv_group_quality,
            ),
            read: (VideoMpvConfig c) => c.dither,
            write: (VideoMpvConfig c, bool v) => c.copyWith(dither: v),
          ),
          _videoMpvSwitchItem(
            id: 'video.quality.interpolation',
            title: t.video_setting_mpv_interpolation,
            icon: FushiIcons.animation,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 40,
              section: t.video_setting_mpv_group_quality,
            ),
            read: (VideoMpvConfig c) => c.interpolation,
            write: (VideoMpvConfig c, bool v) => c.copyWith(interpolation: v),
          ),
          _videoMpvSwitchItem(
            id: 'video.quality.deinterlace',
            title: t.video_setting_mpv_deinterlace,
            icon: Icons.view_stream_outlined,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 50,
              section: t.video_setting_mpv_group_quality,
            ),
            read: (VideoMpvConfig c) => c.deinterlace,
            write: (VideoMpvConfig c, bool v) => c.copyWith(deinterlace: v),
          ),
          _videoMpvSwitchItem(
            id: 'video.quality.correct_downscale',
            title: t.video_setting_mpv_correct_downscale,
            icon: Icons.photo_size_select_small_outlined,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 70,
              section: t.video_setting_mpv_group_quality,
            ),
            read: (VideoMpvConfig c) => c.correctDownscaling,
            write: (VideoMpvConfig c, bool v) =>
                c.copyWith(correctDownscaling: v),
          ),
          // 已知问题说明（TODO-1116/1119 / BUG-545）：Windows 渲染链在高显卡占用时
          // 可能黑屏闪烁；hwdec 真修属 device-gated 后续项，本轮先在画质组内明示，
          // 并指向上面真实存在的画质控件降低 GPU 负载。仅 Windows 展示。
          SettingsCustomItem(
            id: 'video.quality.windows_black_flash_notice',
            visible: (SettingsContext settingsContext) => isWindowsPlatform,
            builder: _buildWindowsBlackFlashNotice,
          ),
        ],
      ),
      // HDR：第一行是 Windows 的 HDR / 10-bit 直通开关；其余两行控制的是「HDR 片源
      // 压到 SDR 屏幕上」那一次映射做得好不好（直通关闭或非 Windows 时生效）。
      SettingsSection(
        id: 'video.section.hdr',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.video_setting_mpv_group_hdr,
        items: <SettingsItem>[
          // Windows HDR 直通 / 10-bit 输出（docs/plans/2026-08-30-video-hdr-passthrough.md）：
          // auto = 显示器 HDR 开着且片源 HDR 才走宿主窗直通；always = 只要在 Windows
          // 就走宿主窗（10-bit）；off = 纹理路径（现状）。只有 Windows 有这条链路。
          SettingsSegmentedItem<VideoHdrOutputMode>(
            id: 'video.playback.hdr_output',
            title: t.video_setting_hdr_output,
            subtitle: t.video_setting_hdr_output_mode_hint,
            icon: Icons.hdr_on_outlined,
            dropdown: true,
            visible: (_) => isWindowsPlatform,
            video: VideoPlacement(group: VideoGroup.playback, order: 31),
            options: <SettingsSegmentOption<VideoHdrOutputMode>>[
              SettingsSegmentOption<VideoHdrOutputMode>(
                value: VideoHdrOutputMode.auto,
                label: t.video_setting_hdr_output_auto,
              ),
              SettingsSegmentOption<VideoHdrOutputMode>(
                value: VideoHdrOutputMode.always,
                label: t.video_setting_hdr_output_always,
              ),
              SettingsSegmentOption<VideoHdrOutputMode>(
                value: VideoHdrOutputMode.off,
                label: t.video_setting_hdr_output_off,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoHdrOutputMode,
            onChanged:
                (
                  SettingsContext settingsContext,
                  VideoHdrOutputMode mode,
                ) async {
                  await setVideoHdrOutputModeDual(settingsContext, mode);
                },
            defaultValue: VideoHdrOutputMode.auto,
          ),
          SettingsSegmentedItem<String>(
            id: 'video.hdr.tone_mapping',
            title: t.video_setting_hdr_tone_mapping,
            subtitle: t.video_setting_hdr_tone_mapping_hint,
            icon: Icons.hdr_auto_outlined,
            dropdown: true,
            video: VideoPlacement(
              // 72/74 而不是 70/71：mpv 组的扁平 order 已被占用（画质小节止于
              // 70 = video.quality.correct_downscale，几何小节起于 80），而
              // buildVideoGroupDestination 是把**相邻**同名 section 合并成小节。
              // 撞号会让播放器快捷面板里出现「画质 → HDR → 画质 → 几何」这种
              // 标题重复，且撞号两者的相对次序取决于不稳定的 List.sort。
              // 全量设置页看不出来（那边 HDR 是独立声明的 section）。
              group: VideoGroup.mpv,
              order: 72,
              section: t.video_setting_mpv_group_hdr,
            ),
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: 'auto',
                label: t.video_setting_hdr_auto,
              ),
              // 曲线名直接用 mpv 的标识符：这些是行业术语（BT.2390 等），翻译反而
              // 让人对不上 mpv 文档和别处的教程。
              //
              // **从白名单派生，不要在这里再抄一份**：另一份清单意味着「UI 多列
              // 一条、decode 白名单没有」这种分叉随时可能发生，而那条分叉是静默的
              // （选了就被 decode 打回默认值，用户只看到「选了没保存」）。
              // `Set` 字面量在 Dart 里是插入序，所以显示顺序仍由白名单那份决定。
              for (final String curve in kHdrToneMappingValues.where(
                (String c) => c != 'auto',
              ))
                SettingsSegmentOption<String>(value: curve, label: curve),
            ],
            selected: (SettingsContext settingsContext) =>
                currentVideoMpvConfig(settingsContext).hdrToneMapping,
            onChanged: (SettingsContext settingsContext, String value) async {
              await commitVideoMpvConfig(
                settingsContext,
                (VideoMpvConfig c) => c.copyWith(hdrToneMapping: value),
              );
            },
            defaultValue: VideoMpvConfig.defaults.hdrToneMapping,
          ),
          SettingsSegmentedItem<String>(
            id: 'video.hdr.compute_peak',
            title: t.video_setting_hdr_compute_peak,
            subtitle: t.video_setting_hdr_compute_peak_hint,
            icon: Icons.brightness_7_outlined,
            dropdown: true,
            video: VideoPlacement(
              group: VideoGroup.mpv,
              order: 74,
              section: t.video_setting_mpv_group_hdr,
            ),
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: 'auto',
                label: t.video_setting_hdr_auto,
              ),
              SettingsSegmentOption<String>(
                value: 'yes',
                label: t.video_setting_hdr_on,
              ),
              SettingsSegmentOption<String>(
                value: 'no',
                label: t.video_setting_hdr_off,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                currentVideoMpvConfig(settingsContext).hdrComputePeak,
            onChanged: (SettingsContext settingsContext, String value) async {
              await commitVideoMpvConfig(
                settingsContext,
                (VideoMpvConfig c) => c.copyWith(hdrComputePeak: value),
              );
            },
            defaultValue: VideoMpvConfig.defaults.hdrComputePeak,
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.color',
        presentation: SettingsSectionPresentation.collapsed,
        title: t.video_setting_mpv_group_color,
        items: <SettingsItem>[
          _videoMpvColorSliderItem(
            id: 'video.color.brightness',
            title: t.video_setting_mpv_brightness,
            icon: Icons.brightness_6_outlined,
            order: 120,
            read: (VideoMpvConfig c) => c.brightness,
            write: (VideoMpvConfig c, int v) => c.copyWith(brightness: v),
          ),
          _videoMpvColorSliderItem(
            id: 'video.color.contrast',
            title: t.video_setting_mpv_contrast,
            icon: Icons.contrast_outlined,
            order: 130,
            read: (VideoMpvConfig c) => c.contrast,
            write: (VideoMpvConfig c, int v) => c.copyWith(contrast: v),
          ),
          _videoMpvColorSliderItem(
            id: 'video.color.saturation',
            title: t.video_setting_mpv_saturation,
            icon: Icons.invert_colors_outlined,
            order: 140,
            read: (VideoMpvConfig c) => c.saturation,
            write: (VideoMpvConfig c, int v) => c.copyWith(saturation: v),
          ),
          _videoMpvColorSliderItem(
            id: 'video.color.gamma',
            title: t.video_setting_mpv_gamma,
            icon: Icons.tonality_outlined,
            order: 150,
            read: (VideoMpvConfig c) => c.gamma,
            write: (VideoMpvConfig c, int v) => c.copyWith(gamma: v),
          ),
          _videoMpvColorSliderItem(
            id: 'video.color.hue',
            title: t.video_setting_mpv_hue,
            icon: Icons.colorize_outlined,
            order: 160,
            read: (VideoMpvConfig c) => c.hue,
            write: (VideoMpvConfig c, int v) => c.copyWith(hue: v),
          ),
        ],
      ),
    ],
  );
}

/// 「视频 › 字幕」子页：外观、位置、轨道选择、听力练习、硬字幕、获取与对齐。
/// 外观分区顶部是实时预览，所以位置等几何项单列一组、不和样式挤在一起。
SettingsDestination buildVideoSubtitleDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.video,
    title: t.section_video_subtitles,
    summary: t.settings_video_subtitle_hint,
    icon: FushiIcons.subtitles,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'video.section.subtitles',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_video_subtitle_appearance_section,
        footer: t.section_video_subtitles_footer,
        items: <SettingsItem>[
          // 字幕样式预览（分组顶部）：16:9 模拟画面按当前生效的字幕设置画一行
          // 示例台词，下面每个外观滑条拖动时实时跟着变（拖动预览态见
          // videoSubtitleStyleDraft）。纯展示，不进播放页面板（无 VideoPlacement）
          // ——播放中背后就是真字幕。
          SettingsCustomItem(
            id: 'video.subtitle.preview',
            searchTitle: t.video_subtitle_preview_label,
            builder: _buildSubtitleStylePreviewRow,
          ),
          // 字幕字体：以视频字幕作用域打开字体库（新加的字体挂到字幕、预览区默认显示
          // 字幕样张）。只在全局设置里出现——播放中的快捷设置面板不适合跳整页。
          SettingsNavigationItem(
            id: 'video.subtitle.font',
            title: t.settings_video_subtitle_font_title,
            subtitle: t.video_setting_subtitle_font_hint,
            icon: Icons.font_download_outlined,
            showIcon: true,
            visible: (SettingsContext c) => videoQuickSettingsHostOf(c) == null,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 65,
              section: t.video_setting_subtitle_appearance,
            ),
            onTap: (SettingsContext settingsContext) async {
              await pushSettingsPage(
                settingsContext,
                (_) => const CustomFontsPage(target: FontTarget.videoSubtitle),
              );
              settingsContext.refresh();
            },
          ),
          // 字幕外观（字号/字重/阴影/背景不透明度/位置）全序列化进 videoSubtitleStyle。
          // 全局设置页拖动时由分组顶部的字幕样式预览实时呈现（拖动预览态，不落盘），
          // 松手落盘、下次播放生效；播放中拖动经 host 实时预览、松手落盘。字重/阴影粗细在 style 里以 null=「跟随界面缩放」
          // 存储，这里只在用户显式拖动时写显式值，不主动把默认折成显式值。
          SettingsSliderItem(
            id: 'video.subtitle.font_size',
            title: t.video_setting_subtitle_font_size,
            icon: Icons.format_size_outlined,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 70,
              section: t.video_setting_subtitle_appearance,
            ),
            min: kVideoSubtitleMinFontSize,
            max: kVideoSubtitleBaseMaxFontSize,
            divisions:
                (kVideoSubtitleBaseMaxFontSize - kVideoSubtitleMinFontSize)
                    .round(),
            // CcT_7VQIQr：上限随视口（逻辑像素，已折算 DPI）放大，高 DPI / 大屏全屏不再
            // 卡在写死的 48；1 逻辑像素一档。视口取设置宿主所在窗口，与播放页 overlay、
            // 设置页字幕预览量的是同一个 MediaQuery 尺寸。
            boundsOf: _videoSubtitleFontSizeBounds,
            label: (double v) => v.round().toString(),
            value: (SettingsContext settingsContext) =>
                currentVideoSubtitleStyle(settingsContext).fontSize.clamp(
                  kVideoSubtitleMinFontSize,
                  _videoSubtitleFontSizeBounds(settingsContext).max,
                ),
            onChanged: (SettingsContext settingsContext, double v) {
              previewVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(fontSize: v),
              );
            },
            onChangeEnd: (SettingsContext settingsContext, double v) async {
              await commitVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(fontSize: v),
              );
            },
            defaultValue: VideoSubtitleStyle.defaults.fontSize,
          ),
          SettingsStepperItem(
            id: 'video.subtitle.font_weight',
            title: t.video_setting_subtitle_font_weight,
            icon: Icons.format_bold,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 80,
              section: t.video_setting_subtitle_appearance,
            ),
            value: (SettingsContext settingsContext) =>
                currentVideoSubtitleStyle(settingsContext)
                    .resolveFontWeight(videoSubtitleUiScale(settingsContext))
                    .toDouble(),
            step: 100,
            min: 100,
            max: 900,
            format: (double v) => v.round().toString(),
            onChanged: (SettingsContext settingsContext, double v) async {
              await commitVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(fontWeight: v.round()),
              );
            },
          ),
          // 字幕**文字**颜色调色盘行（TODO-1326）。四个颜色行全局设置页也显示
          // （PM-iIH9G0b，此前 host 门控只在播放页出现）：builder 无 host 时经拖动
          // 预览态驱动分组顶部的样式预览、关闭时直接落 pref，不依赖播放器。
          SettingsCustomItem(
            id: 'video.player.subtitle_text_color',
            searchTitle: t.video_setting_subtitle_text_color,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 90,
              section: t.video_setting_subtitle_appearance,
            ),
            cliValue: videoSubtitleTextColorCli,
            builder: buildVideoSubtitleTextColorRow,
          ),
          SettingsSliderItem(
            id: 'video.subtitle.shadow',
            title: t.video_setting_subtitle_shadow,
            icon: Icons.format_color_text_outlined,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 100,
              section: t.video_setting_subtitle_appearance,
            ),
            min: 0,
            max: 12,
            divisions: 12,
            label: (double v) => '${v.round()}px',
            value: (SettingsContext settingsContext) =>
                currentVideoSubtitleStyle(settingsContext)
                    .resolveShadowThickness(
                      videoSubtitleUiScale(settingsContext),
                    )
                    .clamp(0, 12),
            onChanged: (SettingsContext settingsContext, double v) {
              previewVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(shadowThickness: v),
              );
            },
            onChangeEnd: (SettingsContext settingsContext, double v) async {
              await commitVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(shadowThickness: v),
              );
            },
          ),
          // 字幕阴影颜色调色盘行（#xif6-gtSz7），紧跟阴影粗细滑条。
          SettingsCustomItem(
            id: 'video.player.subtitle_shadow_color',
            searchTitle: t.video_setting_subtitle_shadow_color,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 101,
              section: t.video_setting_subtitle_appearance,
            ),
            cliValue: videoSubtitleShadowColorCli,
            builder: buildVideoSubtitleShadowColorRow,
          ),
          // 字幕描边粗细（#xif6-gtSz7）：沿字形轮廓的真描边，与上面的柔和投影是两层。
          // 0 = 不描边（默认）。只作用于统一外观，「尊重 .ass 自带样式」时由文件决定。
          SettingsSliderItem(
            id: 'video.subtitle.outline',
            title: t.video_setting_subtitle_outline,
            icon: FushiIcons.outline,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 102,
              section: t.video_setting_subtitle_appearance,
            ),
            min: 0,
            max: kVideoSubtitleMaxOutline,
            divisions: (kVideoSubtitleMaxOutline * 2).round(),
            label: (double v) => '${v.toStringAsFixed(1)}px',
            value: (SettingsContext settingsContext) =>
                currentVideoSubtitleStyle(
                  settingsContext,
                ).outlineThickness.clamp(0, kVideoSubtitleMaxOutline),
            onChanged: (SettingsContext settingsContext, double v) {
              previewVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(outlineThickness: v),
              );
            },
            onChangeEnd: (SettingsContext settingsContext, double v) async {
              await commitVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(outlineThickness: v),
              );
            },
            defaultValue: VideoSubtitleStyle.defaults.outlineThickness,
          ),
          // 字幕描边颜色调色盘行（#xif6-gtSz7），紧跟描边粗细滑条；对话框带「无描边」。
          SettingsCustomItem(
            id: 'video.player.subtitle_outline_color',
            searchTitle: t.video_setting_subtitle_outline_color,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 103,
              section: t.video_setting_subtitle_appearance,
            ),
            cliValue: videoSubtitleOutlineColorCli,
            builder: buildVideoSubtitleOutlineColorRow,
          ),
          SettingsSliderItem(
            id: 'video.subtitle.bg_opacity',
            title: t.video_setting_subtitle_bg_opacity,
            icon: Icons.opacity_outlined,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 110,
              section: t.video_setting_subtitle_appearance,
            ),
            divisions: 20,
            value: (SettingsContext settingsContext) =>
                currentVideoSubtitleStyle(
                  settingsContext,
                ).backgroundOpacity.clamp(0, 1),
            onChanged: (SettingsContext settingsContext, double v) {
              previewVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(backgroundOpacity: v),
              );
            },
            onChangeEnd: (SettingsContext settingsContext, double v) async {
              await commitVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(backgroundOpacity: v),
              );
            },
            defaultValue: VideoSubtitleStyle.defaults.backgroundOpacity,
          ),
          // 字幕背景颜色调色盘行（TODO-1059），紧跟背景不透明度滑条。
          SettingsCustomItem(
            id: 'video.player.subtitle_bg_color',
            searchTitle: t.video_setting_subtitle_bg_color,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 130,
              section: t.video_setting_subtitle_appearance,
            ),
            cliValue: videoSubtitleBackgroundColorCli,
            builder: buildVideoSubtitleBgColorRow,
          ),
          // TODO-1105：尊重 .ass 自带样式开关。开时字幕优先用 .ass 的字体/主色/描边/
          // 阴影，缺失回退统一外观；关时全走统一外观。默认开。
          SettingsSwitchItem(
            id: 'video.subtitle.respect_ass_style',
            title: t.video_setting_subtitle_respect_ass,
            subtitle: t.video_setting_subtitle_respect_ass_hint,
            icon: Icons.style_outlined,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 60,
              section: t.video_setting_subtitle_appearance,
            ),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoRespectAssStyle,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await setVideoRespectAssStyleDual(settingsContext, value);
              settingsContext.refresh();
            },
            defaultValue: true,
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.subtitle_position',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_video_subtitle_position_section,
        items: <SettingsItem>[
          // 主字幕垂直锚定（TODO-2838）：底部（默认，历史行为）/ 顶部。顶锚时下面的
          // 「垂直位置」量纲变为**离顶距离**（镜像副字幕置顶的既有消费路径）；ASS 自带
          // 位置（respectAssStyle 开）仍各遵其位，优先级见 resolveLayerForcedAnchor。
          SettingsSegmentedItem<String>(
            id: 'video.subtitle.anchor',
            title: t.video_setting_subtitle_anchor,
            icon: Icons.vertical_align_top_outlined,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 138,
              section: t.video_setting_subtitle_appearance,
            ),
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: SubtitleLayerVAnchor.bottom.name,
                label: t.video_subtitle_anchor_bottom,
                icon: Icons.vertical_align_bottom_outlined,
              ),
              SettingsSegmentOption<String>(
                value: SubtitleLayerVAnchor.top.name,
                label: t.video_subtitle_anchor_top,
                icon: Icons.vertical_align_top_outlined,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                currentVideoSubtitleStyle(settingsContext).mainAnchor.name,
            onChanged: (SettingsContext settingsContext, String v) async {
              await commitVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(
                  mainAnchor: v == SubtitleLayerVAnchor.top.name
                      ? SubtitleLayerVAnchor.top
                      : SubtitleLayerVAnchor.bottom,
                ),
              );
            },
            defaultValue: VideoSubtitleStyle.defaults.mainAnchor.name,
          ),
          SettingsSliderItem(
            id: 'video.subtitle.position',
            title: t.video_setting_subtitle_position,
            icon: Icons.height_outlined,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 140,
              section: t.video_setting_subtitle_appearance,
            ),
            min: 0,
            // TODO-2838：上限 240 → 400（kVideoSubtitleMaxPadding，与存储 clamp 同源）。
            // 旧上限让字幕最高只能到画面下 1/3，用户想放到上 1/6 够不着。
            max: kVideoSubtitleMaxPadding,
            divisions: 40,
            value: (SettingsContext settingsContext) =>
                currentVideoSubtitleStyle(
                  settingsContext,
                ).bottomPadding.clamp(0, kVideoSubtitleMaxPadding),
            onChanged: (SettingsContext settingsContext, double v) {
              previewVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(bottomPadding: v),
              );
            },
            onChangeEnd: (SettingsContext settingsContext, double v) async {
              await commitVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(bottomPadding: v),
              );
            },
            defaultValue: VideoSubtitleStyle.defaults.bottomPadding,
          ),
          // 副字幕垂直位置：与上面的主字幕位置**同量纲、各自独立**（此前两层共用
          // `bottomPadding` 一个字段——主字幕拿它当底距、置顶的副字幕拿它当顶距，调一个
          // 必然把另一个也拽走）。value 在用户没单独调过时回落到主字幕位置（显示成
          // 「当前跟随主字幕」的那个值），一拖即写入 secondaryBottomPadding、从此解耦。
          SettingsSliderItem(
            id: 'video.subtitle.position_secondary',
            title: t.video_setting_subtitle_position_secondary,
            icon: Icons.height_outlined,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 145,
              section: t.video_setting_subtitle_appearance,
            ),
            min: 0,
            // TODO-2838：与主字幕位置同步拉高上限（kVideoSubtitleMaxPadding）。
            max: kVideoSubtitleMaxPadding,
            divisions: 40,
            value: (SettingsContext settingsContext) {
              final VideoSubtitleStyle s = currentVideoSubtitleStyle(
                settingsContext,
              );
              return (s.secondaryBottomPadding ?? s.bottomPadding).clamp(
                0,
                kVideoSubtitleMaxPadding,
              );
            },
            onChanged: (SettingsContext settingsContext, double v) {
              previewVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(secondaryBottomPadding: v),
              );
            },
            onChangeEnd: (SettingsContext settingsContext, double v) async {
              await commitVideoSubtitleStyle(
                settingsContext,
                (VideoSubtitleStyle s) => s.copyWith(secondaryBottomPadding: v),
              );
            },
          ),
          // 拖拽调整字幕位置入口（TODO-2838）：进入播放器内可视化拖拽模式——字幕盒
          // 显示可拖边框、竖直拖动实时预览、落点自动定锚（上半屏顶锚/下半屏底锚）、
          // 松手写回偏好。仅播放中有意义（要有真字幕 overlay 可拖），全局设置页隐藏；
          // 入口放位置滑条旁而非长按字幕：字级查词已占用字幕的 tap 指针面（BUG-553/838
          // 竞技场纪律），再叠长按手势会与查词/显形抢竞技场，按钮进入零冲突。
          SettingsActionItem(
            id: 'video.subtitle.drag_adjust',
            title: t.video_setting_subtitle_drag_adjust,
            subtitle: t.video_subtitle_drag_adjust_hint,
            icon: Icons.open_with_outlined,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 148,
              section: t.video_setting_subtitle_appearance,
            ),
            visible: (SettingsContext c) =>
                videoQuickSettingsHostOf(c)?.onEnterSubtitleDragAdjust != null,
            // 拖动松手写入的那几项（锚定边 + 距离，主 / 副字幕）改成参数，走同一条
            // commitVideoSubtitleStyle（播放中 = 页面 _persistSubtitleStyle）。
            cli: const SettingsCliAction(
              run: videoSubtitlePositionForCli,
              offPageRunnable: true,
              params: <SettingsCliParam>[
                SettingsCliParam(
                  'position',
                  help: '主字幕离锚定边的距离 0…400（顶锚时 = 离顶）',
                  required: false,
                ),
                SettingsCliParam(
                  'anchor',
                  help: '主字幕锚定边 bottom / top',
                  required: false,
                ),
                SettingsCliParam(
                  'secondary_position',
                  help: '副字幕距离 0…400',
                  required: false,
                ),
                SettingsCliParam(
                  'secondary_anchor',
                  help: '副字幕锚定边 bottom / top',
                  required: false,
                ),
              ],
            ),
            onTap: (SettingsContext settingsContext) async {
              videoQuickSettingsHostOf(
                settingsContext,
              )?.onEnterSubtitleDragAdjust?.call();
            },
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.subtitle_tracks',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_video_subtitle_tracks_section,
        items: <SettingsItem>[
          // 主 / 副字幕轨默认语言（反馈 Fz9HXThdSW，参考 PotPlayer）：按顺序挑第一条
          // 命中的轨，见 parseSubtitleLanguagePreferences。schema 项 → MD3 与 Apple
          // 两套渲染器同一份。下次打开视频生效。
          SettingsTextItem(
            id: 'video.subtitle.preferred_languages',
            title: t.video_setting_subtitle_preferred_languages,
            subtitle: t.video_setting_subtitle_preferred_languages_hint,
            icon: FushiIcons.language,
            placeholder: 'jpn, ja, japanese',
            value: (SettingsContext c) =>
                c.appModel.prefsRepo.videoSubtitlePreferredLanguages,
            resetValue: (SettingsContext c) => '',
            onChanged: (SettingsContext c, String value) async {
              await c.appModel.prefsRepo.setVideoSubtitlePreferredLanguages(
                value,
              );
              c.refresh();
            },
          ),
          SettingsTextItem(
            id: 'video.subtitle.secondary_preferred_languages',
            title: t.video_setting_secondary_subtitle_preferred_languages,
            subtitle:
                t.video_setting_secondary_subtitle_preferred_languages_hint,
            icon: FushiIcons.subtitles,
            placeholder: 'chs, chi, zh, eng',
            value: (SettingsContext c) =>
                c.appModel.prefsRepo.videoSecondarySubtitlePreferredLanguages,
            resetValue: (SettingsContext c) => '',
            onChanged: (SettingsContext c, String value) async {
              await c.appModel.prefsRepo
                  .setVideoSecondarySubtitlePreferredLanguages(value);
              c.refresh();
            },
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.subtitle_listening',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_video_subtitle_listening_section,
        items: <SettingsItem>[
          // TODO-840 Part B：遮蔽模式三态选择器——不遮蔽 / 模糊（听力沉浸）/ 隐藏。
          // 持久化是 preferences 层 lazy 投影（见
          // [PreferencesRepository.videoSubtitleObscureMode]），无新 Drift schema。
          SettingsSegmentedItem<VideoSubtitleObscureMode>(
            id: 'video.subtitle.obscure',
            title: t.video_setting_subtitle_obscure,
            subtitle: t.video_setting_subtitle_obscure_hint,
            icon: Icons.blur_on_outlined,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 40,
              section: t.section_video_subtitle_behavior,
            ),
            options: <SettingsSegmentOption<VideoSubtitleObscureMode>>[
              for (final VideoSubtitleObscureMode mode
                  in VideoSubtitleObscureMode.values)
                SettingsSegmentOption<VideoSubtitleObscureMode>(
                  value: mode,
                  label: _videoSubtitleObscureModeLabel(mode),
                ),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoSubtitleObscureMode,
            onChanged:
                (
                  SettingsContext settingsContext,
                  VideoSubtitleObscureMode mode,
                ) async {
                  await setVideoSubtitleObscureModeDual(settingsContext, mode);
                },
            defaultValue: VideoSubtitleObscureMode.none,
          ),
          // 从遮蔽模式里拆出来的独立开关（默认开 = 历史行为）：遮蔽模式管「遮什么」
          // （模糊 / 隐藏），本开关管「能不能临时看一眼」。关掉后遮蔽在整句期间恒定
          // 生效，不被路过的鼠标或误触揭开。主 / 副字幕分开配置（用户 2026-10-19：
          // 常见用法是主字幕暂停时显形、副字幕翻译始终遮住），副字幕那条紧随其后。
          SettingsSwitchItem(
            id: 'video.subtitle.obscure_reveal',
            title: t.video_setting_subtitle_obscure_reveal,
            subtitle: t.video_setting_subtitle_obscure_reveal_hint,
            icon: Icons.visibility_outlined,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 55,
              section: t.section_video_subtitle_behavior,
            ),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoSubtitleObscureReveal,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await setVideoSubtitleObscureRevealDual(settingsContext, value);
              settingsContext.refresh();
            },
            defaultValue: true,
          ),
          // TODO-1382：副字幕遮蔽三态（镜像主字幕，独立开关）。快捷键 Shift+G 循环、
          // Shift+H 隐藏。
          SettingsSegmentedItem<VideoSubtitleObscureMode>(
            id: 'video.secondary_subtitle.obscure',
            title: t.video_setting_secondary_subtitle_obscure,
            subtitle: t.video_setting_secondary_subtitle_obscure_hint,
            icon: Icons.blur_on_outlined,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 50,
              section: t.section_video_subtitle_behavior,
            ),
            options: <SettingsSegmentOption<VideoSubtitleObscureMode>>[
              for (final VideoSubtitleObscureMode mode
                  in VideoSubtitleObscureMode.values)
                SettingsSegmentOption<VideoSubtitleObscureMode>(
                  value: mode,
                  label: _videoSubtitleObscureModeLabel(mode),
                ),
            ],
            selected: (SettingsContext settingsContext) => settingsContext
                .appModel
                .prefsRepo
                .videoSecondarySubtitleObscureMode,
            onChanged:
                (
                  SettingsContext settingsContext,
                  VideoSubtitleObscureMode mode,
                ) async {
                  await setVideoSecondarySubtitleObscureModeDual(
                    settingsContext,
                    mode,
                  );
                },
            defaultValue: VideoSubtitleObscureMode.none,
          ),
          SettingsSwitchItem(
            id: 'video.secondary_subtitle.obscure_reveal',
            title: t.video_setting_secondary_subtitle_obscure_reveal,
            subtitle: t.video_setting_secondary_subtitle_obscure_reveal_hint,
            icon: Icons.visibility_outlined,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 56,
              section: t.section_video_subtitle_behavior,
            ),
            value: (SettingsContext settingsContext) => settingsContext
                .appModel
                .prefsRepo
                .videoSecondarySubtitleObscureReveal,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await setVideoSecondarySubtitleObscureRevealDual(
                settingsContext,
                value,
              );
              settingsContext.refresh();
            },
            defaultValue: true,
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.subtitle_hardsub',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_video_subtitle_hardsub_section,
        items: <SettingsItem>[
          // 字幕遮布（用户 2026-11-07）：一块自己摆放的矩形盖住烧进画面的硬字幕（典型是
          // 内嵌中文字幕），挂在画面之上、Fushi 字幕之下。全局一份；位置在播放器里
          // 拖动 / 缩放（「调整位置」入口），这里管开关、外观与强度。
          SettingsSwitchItem(
            id: 'video.subtitle.mask_enabled',
            title: t.video_setting_subtitle_mask,
            subtitle: t.video_setting_subtitle_mask_hint,
            icon: FushiIcons.subtitleMask,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 151,
              section: t.video_setting_subtitle_mask,
            ),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoSubtitleMask.enabled,
            onChanged: (SettingsContext settingsContext, bool value) async {
              final AppModel m = settingsContext.appModel;
              await m.prefsRepo.setVideoSubtitleMask(
                m.prefsRepo.videoSubtitleMask.copyWith(enabled: value),
              );
              settingsContext.refresh();
            },
            defaultValue: false,
          ),
          // 智能遮布（所有者 2026-11-20，设计 docs/specs/2026-11-20-video-desub-design.md
          // §3）：框变成搜索区域，播放中本机 OCR 找字，只在有字时盖住那几行。
          SettingsSegmentedItem<VideoSubtitleMaskMode>(
            id: 'video.subtitle.mask_mode',
            title: t.video_setting_subtitle_mask_mode,
            subtitle: t.video_setting_subtitle_mask_mode_hint,
            icon: FushiIcons.subtitleMask,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 152,
              section: t.video_setting_subtitle_mask,
            ),
            options: <SettingsSegmentOption<VideoSubtitleMaskMode>>[
              SettingsSegmentOption<VideoSubtitleMaskMode>(
                value: VideoSubtitleMaskMode.manual,
                label: t.video_setting_subtitle_mask_mode_manual,
              ),
              SettingsSegmentOption<VideoSubtitleMaskMode>(
                value: VideoSubtitleMaskMode.smart,
                label: t.video_setting_subtitle_mask_mode_smart,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoSubtitleMask.mode,
            onChanged:
                (
                  SettingsContext settingsContext,
                  VideoSubtitleMaskMode mode,
                ) async {
                  final AppModel m = settingsContext.appModel;
                  await m.prefsRepo.setVideoSubtitleMask(
                    m.prefsRepo.videoSubtitleMask.copyWith(mode: mode),
                  );
                  settingsContext.refresh();
                },
            defaultValue: VideoSubtitleMaskMode.manual,
          ),
          SettingsSegmentedItem<VideoSubtitleMaskStyle>(
            id: 'video.subtitle.mask_style',
            title: t.video_setting_subtitle_mask_style,
            icon: FushiIcons.blur,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 153,
              section: t.video_setting_subtitle_mask,
            ),
            options: <SettingsSegmentOption<VideoSubtitleMaskStyle>>[
              SettingsSegmentOption<VideoSubtitleMaskStyle>(
                value: VideoSubtitleMaskStyle.blur,
                label: t.video_setting_subtitle_mask_style_blur,
              ),
              SettingsSegmentOption<VideoSubtitleMaskStyle>(
                value: VideoSubtitleMaskStyle.solid,
                label: t.video_setting_subtitle_mask_style_solid,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoSubtitleMask.style,
            onChanged:
                (
                  SettingsContext settingsContext,
                  VideoSubtitleMaskStyle style,
                ) async {
                  final AppModel m = settingsContext.appModel;
                  await m.prefsRepo.setVideoSubtitleMask(
                    m.prefsRepo.videoSubtitleMask.copyWith(style: style),
                  );
                  settingsContext.refresh();
                },
            defaultValue: VideoSubtitleMaskStyle.blur,
          ),
          SettingsSliderItem(
            id: 'video.subtitle.mask_strength',
            title: t.video_setting_subtitle_mask_strength,
            icon: FushiIcons.opacity,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 154,
              section: t.video_setting_subtitle_mask,
            ),
            min: 0.1,
            max: 1,
            divisions: 18,
            label: (double v) => '${(v * 100).round()}%',
            value: (SettingsContext settingsContext) => settingsContext
                .appModel
                .prefsRepo
                .videoSubtitleMask
                .strength
                .clamp(0.1, 1.0),
            onChanged: (SettingsContext settingsContext, double v) async {
              final AppModel m = settingsContext.appModel;
              await m.prefsRepo.setVideoSubtitleMask(
                m.prefsRepo.videoSubtitleMask.copyWith(strength: v),
              );
            },
          ),
          SettingsActionItem(
            id: 'video.subtitle.mask_adjust',
            title: t.video_setting_subtitle_mask_adjust,
            subtitle: t.video_subtitle_mask_edit_hint,
            icon: FushiIcons.move,
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 155,
              section: t.video_setting_subtitle_mask,
            ),
            visible: (SettingsContext c) =>
                videoQuickSettingsHostOf(c)?.onEnterSubtitleMaskEdit != null,
            // 控制通道：直接给画面比例矩形（0..1，越界自动钳回画面内）。
            cli: SettingsCliAction(
              offPageRunnable: true,
              params: const <SettingsCliParam>[
                SettingsCliParam('left', help: '遮布左缘，画面宽度比例 0…1'),
                SettingsCliParam('top', help: '遮布上缘，画面高度比例 0…1'),
                SettingsCliParam('width', help: '遮布宽度，画面宽度比例 0.03…1'),
                SettingsCliParam('height', help: '遮布高度，画面高度比例 0.03…1'),
              ],
              run: (SettingsContext c, Map<String, String> args) async {
                double arg(String k) {
                  final double? v = double.tryParse(args[k] ?? '');
                  if (v == null || !v.isFinite) {
                    throw FormatException('$k 必须是 0…1 的数');
                  }
                  return v;
                }

                final AppModel m = c.appModel;
                final VideoSubtitleMaskConfig next = m
                    .prefsRepo
                    .videoSubtitleMask
                    .copyWith(
                      rect: Rect.fromLTWH(
                        arg('left'),
                        arg('top'),
                        arg('width'),
                        arg('height'),
                      ),
                    );
                await m.prefsRepo.setVideoSubtitleMask(next);
                final Rect r = next.rect;
                return <String, double>{
                  'left': r.left,
                  'top': r.top,
                  'width': r.width,
                  'height': r.height,
                };
              },
            ),
            onTap: (SettingsContext settingsContext) async {
              videoQuickSettingsHostOf(
                settingsContext,
              )?.onEnterSubtitleMaskEdit?.call();
            },
          ),
          // 暂停 OCR 点字查词的范围：以前只在图形字幕时识别，2026-10-13 用户要求扩大到
          // 所有视频（硬字幕 / 画面文字）。每次暂停都跑整帧识别，所以可以收窄或关掉。
          // BUG-3342（2026-10-14 用户）：默认关闭、由用户手动开启；暂停到图片字幕帧时
          // 播放页会提示一键开启（只开到「仅图片字幕」）。
          SettingsSegmentedItem<VideoPauseOcrScope>(
            id: 'video.subtitle.pause_ocr_scope',
            title: t.video_setting_pause_ocr_scope,
            subtitle: t.video_setting_pause_ocr_scope_hint,
            icon: FushiIcons.ocr,
            // 接替被它取代的「无字幕轨也暂停 OCR」开关的位置（字幕行为小节、显形开关
            // 之后的 58）；60 已是外观小节的「遵循 ASS 样式」。
            video: VideoPlacement(
              group: VideoGroup.subtitle,
              order: 58,
              section: t.section_video_subtitle_behavior,
            ),
            options: <SettingsSegmentOption<VideoPauseOcrScope>>[
              SettingsSegmentOption<VideoPauseOcrScope>(
                value: VideoPauseOcrScope.all,
                label: t.video_setting_pause_ocr_scope_all,
              ),
              SettingsSegmentOption<VideoPauseOcrScope>(
                value: VideoPauseOcrScope.graphicSubtitles,
                label: t.video_setting_pause_ocr_scope_graphic,
              ),
              SettingsSegmentOption<VideoPauseOcrScope>(
                value: VideoPauseOcrScope.off,
                label: t.video_setting_pause_ocr_scope_off,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoPauseOcrScope,
            onChanged:
                (
                  SettingsContext settingsContext,
                  VideoPauseOcrScope scope,
                ) async {
                  await settingsContext.appModel.prefsRepo
                      .setVideoPauseOcrScope(scope);
                  settingsContext.refresh();
                },
            defaultValue: VideoPauseOcrScope.defaultScope,
          ),
        ],
      ),
      SettingsSection(
        id: 'video.section.subtitle_behavior',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_video_subtitle_fetch_section,
        items: <SettingsItem>[
          // ── 在线字幕来源 → 「在线服务」分区 ─────────────────────────────
          // Jimaku / OpenSubtitles 曾在这里与下载页各挂一份同一组件（BUG-1712 的
          // 「一个能力两个家」修法是双挂载——那是把症状固化）。第三方凭据现在只
          // 有一个家：settings_schema_services.dart；这里留一条跳转，用户在字幕
          // 分区仍能一步到达，且「刮削后自动补字幕」的依赖（要配 Jimaku key）
          // 同屏可见。媒体服务器（Jellyfin/Emby）同理迁走。
          buildOpenServicesItem('video.subtitle.online_sources'),
          // 搜索字幕用的语言：凭据与来源在「在线服务」，但「搜哪种语言」是看片时的
          // 字幕偏好，与下面的自动对齐 / 自动补字幕放在一处。
          buildSubtitleSearchLanguageItem(),
          // 下载字幕按内嵌字幕轨自动对齐（embedded_reference_subtitle_sync.dart）。
          // 纯下载期行为，不进播放页面板（无 VideoPlacement）。
          SettingsSwitchItem(
            id: 'video.subtitle.reference_sync',
            title: t.video_setting_subtitle_reference_sync,
            subtitle: t.video_setting_subtitle_reference_sync_hint,
            icon: Icons.sync_alt_outlined,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.subtitleReferenceSyncEnabled,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setSubtitleReferenceSyncEnabled(value);
            },
            defaultValue: true,
          ),
          // ── 自动获取字幕 ─────────────────────────────────────────────────
          // 这个开关的主要价值是**让用户知道这件事存在**（BUG-1698）。
          //
          // 自动配字幕其实一直开着（下载流水线的字幕阶段默认 bestEffort），但它
          // 从来没有名字、没有位置、失败只落在任务行一句英文 note 里——用户没有
          // 任何途径发现这个能力，更不知道要去配 Jimaku key 才能用上。给它一个
          // 有名字的条目放在字幕来源配置**正上方**，设置搜索（settings_search）
          // 就能命中「字幕」搜到它，配置项也在同屏可见。
          SettingsSwitchItem(
            id: 'video.subtitle.backfill_after_scrape',
            title: t.video_setting_subtitle_backfill,
            subtitle: t.video_setting_subtitle_backfill_hint,
            icon: FushiIcons.subtitles,
            value: (SettingsContext settingsContext) => settingsContext
                .appModel
                .prefsRepo
                .videoSubtitleBackfillAfterScrape,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel
                  .setVideoSubtitleBackfillAfterScrape(value);
            },
            defaultValue: true,
          ),
          // BUG-2728 的自动上传：远端（互联 host）视频上导入 / 重定时的字幕上传到
          // host 并设为该集默认——会改掉所有 peer 看到的默认字幕，所以要能关。
          // 关掉时字幕只在本机生效（见 _uploadRemoteSubtitleToHost 的进场门）。
          SettingsSwitchItem(
            id: 'video.subtitle.auto_upload_to_host',
            title: t.video_setting_subtitle_auto_upload_to_host,
            subtitle: t.video_setting_subtitle_auto_upload_to_host_hint,
            icon: Icons.cloud_upload_outlined,
            value: (SettingsContext settingsContext) => settingsContext
                .appModel
                .prefsRepo
                .videoSubtitleAutoUploadToHost,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.setVideoSubtitleAutoUploadToHost(
                value,
              );
            },
            defaultValue: true,
          ),
        ],
      ),
    ],
  );
}

/// 轻量提示条（与 settings_schema_lookup.dart 的 `_showSettingsSnackBar` 同款）。
void _showVideoSettingsSnackBar(
  SettingsContext settingsContext,
  String message,
) {
  final BuildContext ctx = settingsContext.context;
  if (!ctx.mounted) return;
  ScaffoldMessenger.of(ctx).showSnackBar(FushiSnackBar(content: Text(message)));
}

/// mpv 布尔开关的声明模板：读写同一 [AppModel.videoMpvConfig]，无 host 落 pref
/// 下次生效，host 在场即改即生效（commitVideoMpvConfig 双路写穿）。
SettingsSwitchItem _videoMpvSwitchItem({
  required String id,
  required String title,
  required IconData icon,
  required bool Function(VideoMpvConfig config) read,
  required VideoMpvConfig Function(VideoMpvConfig config, bool value) write,
  String? subtitle,
  VideoPlacement? video,
}) {
  return SettingsSwitchItem(
    id: id,
    title: title,
    subtitle: subtitle,
    icon: icon,
    video: video,
    value: (SettingsContext settingsContext) =>
        read(currentVideoMpvConfig(settingsContext)),
    onChanged: (SettingsContext settingsContext, bool value) async {
      await commitVideoMpvConfig(
        settingsContext,
        (VideoMpvConfig config) => write(config, value),
      );
    },
    defaultValue: read(VideoMpvConfig.defaults),
  );
}

/// 视频字幕字号滑条的运行期范围（反馈 CcT_7VQIQr）：上限 =
/// [videoSubtitleMaxBaseFontSize]（随视口短边），视口未知（无 MediaQuery 的无头
/// 入口）时退回历史上限 [kVideoSubtitleBaseMaxFontSize]。
SettingsSliderBounds _videoSubtitleFontSizeBounds(
  SettingsContext settingsContext,
) {
  final Size viewport =
      MediaQuery.maybeSizeOf(settingsContext.context) ?? Size.zero;
  final double max = videoSubtitleMaxBaseFontSize(viewport);
  return (
    min: kVideoSubtitleMinFontSize,
    max: max,
    divisions: (max - kVideoSubtitleMinFontSize).round(),
  );
}

/// mpv 色彩均衡滑条（-100..100 整数）：全局设置页松手（onChangeEnd）才落盘避免每
/// tick 写 DB；播放中拖动逐 tick 写穿实时生效（旧面板行为）。
SettingsSliderItem _videoMpvColorSliderItem({
  required String id,
  required String title,
  required IconData icon,
  required int order,
  required int Function(VideoMpvConfig config) read,
  required VideoMpvConfig Function(VideoMpvConfig config, int value) write,
}) {
  return SettingsSliderItem(
    id: id,
    title: title,
    icon: icon,
    video: VideoPlacement(
      group: VideoGroup.mpv,
      order: order,
      section: t.video_setting_mpv_group_color,
    ),
    min: -100,
    max: 100,
    divisions: 200,
    label: (double v) => v.round().toString(),
    value: (SettingsContext settingsContext) => read(
      currentVideoMpvConfig(settingsContext),
    ).toDouble().clamp(-100, 100),
    onChanged: (SettingsContext settingsContext, double v) async {
      if (!videoHostVisible(settingsContext)) return;
      await commitVideoMpvConfig(
        settingsContext,
        (VideoMpvConfig config) => write(config, v.round()),
      );
    },
    onChangeEnd: (SettingsContext settingsContext, double v) async {
      await commitVideoMpvConfig(
        settingsContext,
        (VideoMpvConfig config) => write(config, v.round()),
      );
    },
    defaultValue: read(VideoMpvConfig.defaults).toDouble(),
  );
}

/// 弹幕样式滑条的声明模板（TODO-1376）：拖动经 host 即时预览，松手落盘。仅播放中
/// 可见（全局设置页无弹幕层可预览；纯 pref 化入首页留给阶段 C 决策）。
SettingsSliderItem _videoDanmakuStyleSliderItem({
  required String id,
  required String title,
  required String subtitle,
  required IconData icon,
  required int order,
  required double min,
  required double max,
  required int divisions,
  required double step,
  required String Function(double value) label,
  required double Function(VideoDanmakuStyle style) read,
  required VideoDanmakuStyle Function(VideoDanmakuStyle style, double value)
  write,
}) {
  return SettingsSliderItem(
    id: id,
    title: title,
    subtitle: subtitle,
    icon: icon,
    visible: videoHostVisible,
    video: VideoPlacement(group: VideoGroup.danmaku, order: order),
    min: min,
    max: max,
    divisions: divisions,
    step: step,
    label: label,
    titleReadout: true,
    value: (SettingsContext c) => read(currentVideoDanmakuStyle(c)),
    onChanged: (SettingsContext c, double v) {
      previewVideoDanmakuStyle(c, (VideoDanmakuStyle s) => write(s, v));
    },
    onChangeEnd: (SettingsContext c, double v) async {
      await commitVideoDanmakuStyle(c, (VideoDanmakuStyle s) => write(s, v));
    },
    defaultValue: read(VideoDanmakuStyle.defaults),
  );
}

/// 「Windows 高显卡占用黑屏闪烁」已知问题说明行（TODO-1116/1119 / BUG-545）。
/// 纯说明文案，不写偏好、不改默认值；仅 Windows 平台在画质组内展示，指向上面真实
/// 存在的画质控件（画质增强 / S 形上采样 / 去色带 / 硬件解码）降低 GPU 负载。
Widget _buildWindowsBlackFlashNotice(SettingsContext settingsContext) {
  return AdaptiveSettingsRow(
    title: t.video_windows_black_flash_notice_title,
    subtitle: t.video_windows_black_flash_notice_body,
    icon: Icons.info_outline,
    showIcon: true,
  );
}

/// 「字幕」分组顶部的样式预览行：预览自带外框，这里只给与分组卡边缘的留白。
Widget _buildSubtitleStylePreviewRow(SettingsContext settingsContext) {
  return Padding(
    padding: const EdgeInsets.all(8),
    child: SubtitleStylePreview(appModel: settingsContext.appModel),
  );
}

String _videoScreenshotDestinationLabel(
  VideoScreenshotDestination destination,
) {
  switch (destination) {
    case VideoScreenshotDestination.ask:
      return t.video_screenshot_destination_ask;
    case VideoScreenshotDestination.clipboard:
      return t.video_screenshot_destination_clipboard;
    case VideoScreenshotDestination.directory:
      return t.video_screenshot_destination_directory;
  }
}

String _videoImmersiveModeLabel(VideoImmersiveMode mode) {
  switch (mode) {
    case VideoImmersiveMode.full:
      return t.video_immersive_mode_full;
    case VideoImmersiveMode.shortcutAndLookup:
      return t.video_immersive_mode_seek_lookup;
    case VideoImmersiveMode.lookupOnly:
      return t.video_immersive_mode_lookup_only;
    case VideoImmersiveMode.unlockOnly:
      return t.video_immersive_mode_unlock_only;
  }
}

/// 字幕遮蔽模式三态的本地化标签（TODO-840 Part B）。穷举枚举无 default，新增态
/// 编译期强制补齐。
String _videoSubtitleObscureModeLabel(VideoSubtitleObscureMode mode) {
  switch (mode) {
    case VideoSubtitleObscureMode.none:
      return t.video_setting_subtitle_obscure_none;
    case VideoSubtitleObscureMode.blur:
      return t.video_setting_subtitle_obscure_blur;
    case VideoSubtitleObscureMode.hide:
      return t.video_setting_subtitle_obscure_hide;
  }
}

/// 横滑调进度灵敏度三档的本地化标签（BUG-1485）。穷举枚举无 default，新增档编译期
/// 强制补齐。
String _videoDragSeekSensitivityLabel(VideoSeekSensitivity value) {
  switch (value) {
    case VideoSeekSensitivity.low:
      return t.video_setting_drag_seek_sensitivity_low;
    case VideoSeekSensitivity.medium:
      return t.video_setting_drag_seek_sensitivity_medium;
    case VideoSeekSensitivity.high:
      return t.video_setting_drag_seek_sensitivity_high;
  }
}

/// 识别词行的副标题：规则条数 + 非法行条数。非法行不静默吞，用户必须看得见。
String videoScrapeIdentifierWordsSubtitle(SettingsContext settingsContext) {
  final ScrapeIdentifierWordParseResult parsed = ScrapeIdentifierWords.parse(
    settingsContext.appModel.prefsRepo.prefOf<String>(
      kVideoMetadataIdentifierWordsPref,
      '',
    ),
  );
  if (parsed.words.isEmpty && parsed.errors.isEmpty) {
    return t.video_metadata_identifier_words_empty;
  }
  final String rules =
      '${t.video_metadata_identifier_words_hint} \u00b7 ${parsed.words.length}';
  return parsed.errors.isEmpty
      ? rules
      : '$rules \u00b7 ${t.video_metadata_identifier_words_invalid}: '
            '${parsed.errors.length}';
}

/// 识别词表的无界面写入（控制通道 `config run video.library.metadata_identifier_words
/// --value …`）：与编辑对话框同一个写入口；对话框里只是展示的非法行，这里直接
/// 拒绝（CLI 看不到实时校验，静默写进一行无效规则只会让用户以为生效了）。
Future<Object?> commitVideoScrapeIdentifierWords(
  SettingsContext settingsContext,
  Map<String, String> args,
) async {
  final String text = args['value'] ?? '';
  final ScrapeIdentifierWordParseResult parsed = ScrapeIdentifierWords.parse(
    text,
  );
  if (parsed.errors.isNotEmpty) {
    throw FormatException(
      '识别词表有 ${parsed.errors.length} 行无法解析：${parsed.errors.join('；')}',
    );
  }
  await _writeVideoScrapeIdentifierWords(settingsContext, text);
  return <String, Object?>{'rules': parsed.words.length};
}

/// 识别词表的唯一写入口（对话框与控制通道共用）：词表里的换行与缩进是语义的
/// 一部分，不能走默认的 trim。
Future<void> _writeVideoScrapeIdentifierWords(
  SettingsContext settingsContext,
  String text,
) => commitVideoMetadataRuntimePreference(
  settingsContext,
  kVideoMetadataIdentifierWordsPref,
  text,
  trimValue: false,
);

/// 识别词编辑对话框：多行词表 + 实时非法行提示。取消不写任何偏好。
Future<void> showVideoScrapeIdentifierWordsDialog(
  SettingsContext settingsContext,
) async {
  final String? saved = await showAppDialog<String>(
    context: settingsContext.context,
    builder: (BuildContext dialogContext) => _IdentifierWordsDialog(
      initialText: settingsContext.appModel.prefsRepo.prefOf<String>(
        kVideoMetadataIdentifierWordsPref,
        '',
      ),
    ),
  );
  if (saved == null) return;
  await _writeVideoScrapeIdentifierWords(settingsContext, saved);
  settingsContext.refresh();
}

/// 编辑框自己持有 TextEditingController：对话框退场动画还会重建 TextField，
/// 由 showDialog 的调用者在 await 返回后 dispose 会撞上「controller 已释放」。
class _IdentifierWordsDialog extends StatefulWidget {
  const _IdentifierWordsDialog({required this.initialText});

  final String initialText;

  @override
  State<_IdentifierWordsDialog> createState() => _IdentifierWordsDialogState();
}

class _IdentifierWordsDialogState extends State<_IdentifierWordsDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ScrapeIdentifierWordParseResult parsed = ScrapeIdentifierWords.parse(
      _controller.text,
    );
    return FushiAlertDialog(
      title: Text(t.video_metadata_identifier_words),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              t.video_metadata_identifier_words_syntax,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            FushiTextFieldControl(
              key: const ValueKey<String>(
                'video.library.metadata_identifier_words.field',
              ),
              controller: _controller,
              minLines: 6,
              maxLines: 12,
              autofocus: true,
              keyboardType: TextInputType.multiline,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (String _) => setState(() {}),
            ),
            if (parsed.errors.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                '${t.video_metadata_identifier_words_invalid}: '
                '${parsed.errors.length}',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              for (final String error in parsed.errors)
                Text(error, style: Theme.of(context).textTheme.bodySmall),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        FushiTextButton(
          key: const ValueKey<String>(
            'video.library.metadata_identifier_words.cancel',
          ),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t.dialog_cancel),
        ),
        FushiTextButton(
          key: const ValueKey<String>(
            'video.library.metadata_identifier_words.save',
          ),
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(t.dialog_save),
        ),
      ],
    );
  }
}

/// 短 / 长步进秒数的读数（`3s`、`0.125s`）：与按钮标注、实际跳转同一精度。
String _formatSeekStepSeconds(double seconds) =>
    '${formatDecimalInput(seconds, decimals: VideoAsbplayerConfig.seekStepDecimals)}s';
