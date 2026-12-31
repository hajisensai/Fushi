import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/controls/control_layout_cli.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/media/audiobook/audiobook_follow_style.dart';
import 'package:fushi/src/media/audiobook/audiobook_image_pause.dart';
import 'package:fushi/src/media/audiobook/audiobook_jump_threshold.dart';
import 'package:fushi/src/media/audiobook/audiobook_material_library_dialog.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_settings_page.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_channel.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_style.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_control_layout.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_control_layout_editor.dart'
    show LyricsControlLayoutTargetEditor;
import 'package:fushi/src/controls/control_layout_editor.dart'
    show controlLayoutEditorHintStyle;
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show isDesktopPlatform;
import 'package:fushi/src/media/listening_reminder.dart';
import 'package:fushi/src/media/listening_reminder_app.dart'
    show enableListeningReminder;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart'
    show kAudiobookRelistenNormalSpeedPref;
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/settings/settings_actions.dart';
import 'package:fushi/src/settings/overlay_color_setting_item.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_page_reset.dart'
    show settingsSectionModifiedSummary;
import 'package:fushi/src/settings/settings_schema_reading.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

/// 「听书」一级分类：有声书播放、朗读声音、素材与转录、悬浮字幕。
///
/// 听书统共十来项、其中大半是悬浮字幕一个子功能，但「听」的设置与「读」的排版 /
/// 翻页没有共用控件，混在阅读里只会让两边都变长，所以单独成类。item id
/// （`listening.*`）、持久化 key、各项的 visible 门控保持不变。
///
/// 「反转底栏前进后退按钮」的定义留在阅读文件（它有阅读器快捷面板的 ReaderPlacement，
/// 读 readerSource 上的偏好），这里经 [buildInvertAudiobookSkipDirectionItem] 引用。
///
/// 保持独立 library 而不是并进 settings_schema_reading.dart：领域文件边界不变，
/// settings_redesign_static_test 的「一域一文件」契约照旧成立。
SettingsDestination buildListeningDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.listening,
    title: t.settings_destination_listening,
    summary: t.settings_listening_summary,
    icon: FushiIcons.audiobook,
    sections: <SettingsSection>[
      // 播放：退出后的行为、通知、音量键与跳转，以及底栏按钮方向。
      SettingsSection(
        // 模块门由 destination 统一判；分区上留一道，防止单独引用分区时放开。
        requiresModules: const <ModuleId>[ModuleId.listening],
        id: 'listening.section.playback',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_listening_section_playback,
        items: <SettingsItem>[
          // TODO-702：有声书退出即停（默认 OFF）/ 后台续播（开启）。默认关 = 退出
          // 阅读页就停止有声书播放；开启后退书后会话继续在后台播。
          SettingsSwitchItem(
            id: 'listening.audiobook_background_play',
            title: t.audiobook_background_play,
            subtitle: t.audiobook_background_play_hint,
            icon: FushiIcons.playCircle,
            defaultValue: false,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.audiobookBackgroundPlay,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setAudiobookBackgroundPlay(value: value);
              settingsContext.refresh();
            },
          ),
          SettingsSwitchItem(
            id: 'listening.media_notification',
            title: t.show_media_notification,
            subtitle: t.show_media_notification_hint,
            icon: FushiIcons.notifications,
            defaultValue: true,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.showMediaNotification,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setShowMediaNotification(
                value,
              );
              // 退书后台听书时会话仍在播：当场换通知形态（完整 ↔ 最简），与阅读器
              // 快捷设置的开关走同一入口（BUG-3777 A）。
              settingsContext.appModel.audiobookHost.audiobookSession
                  .onMediaNotificationToggled(enabled: value);
              settingsContext.refresh();
            },
          ),
          SettingsSwitchItem(
            id: 'listening.volume_key_sentence_nav',
            title: t.volume_key_sentence_nav,
            subtitle: t.settings_listening_volume_key_nav_hint,
            icon: FushiIcons.skipNext,
            defaultValue: true,
            // VolumeKeyChannel 仅 Android 实现，桌面隐藏此项（TODO-1155）。
            visible: (_) => hostPlatform.isAndroid,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 10,
            ),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.volumeKeySentenceNavEnabled,
            onChanged: (SettingsContext settingsContext, bool value) {
              settingsContext.readerSource.toggleVolumeKeySentenceNavEnabled();
              notifyReaderSettingsChanged(settingsContext);
            },
          ),
          // 反馈 0AwuVqrNFn：「返回原位置」胶囊的跳转距离。旧值写死 15 秒，没听清往回拖
          // 一分钟也弹胶囊；出厂改 2 分钟、可在 15 秒–30 分钟间选。会话按闭包读实时值，
          // 改完对正在播的书立即生效。
          SettingsSegmentedItem<int>(
            id: 'listening.audiobook_jump_threshold',
            title: t.audiobook_jump_threshold,
            subtitle: t.audiobook_jump_threshold_hint,
            icon: FushiIcons.history,
            dropdown: true,
            defaultValue: kAudiobookJumpThresholdSecDefault,
            options: <SettingsSegmentOption<int>>[
              for (final int sec in kAudiobookJumpThresholdSecChoices)
                SettingsSegmentOption<int>(
                  value: sec,
                  label: audiobookJumpThresholdLabel(sec),
                ),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.audiobookJumpThresholdSec,
            onChanged: (SettingsContext settingsContext, int value) async {
              await settingsContext.appModel.prefsRepo
                  .setAudiobookJumpThresholdSec(value);
              settingsContext.refresh();
            },
          ),
          SettingsSwitchItem(
            id: 'listening.relisten_normal_speed',
            title: t.audiobook_relisten_normal_speed,
            subtitle: t.audiobook_relisten_normal_speed_hint,
            icon: FushiIcons.replay,
            defaultValue: kAudiobookRelistenNormalSpeedPref.defaultValue,
            value: (SettingsContext settingsContext) =>
                settingsContext.prefs.audiobookRelistenNormalSpeed,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.prefs.setAudiobookRelistenNormalSpeed(
                value: value,
              );
              settingsContext.refresh();
            },
          ),
          buildInvertAudiobookSkipDirectionItem(),
          buildAudiobookImagePauseItem(),
          // 「跟随音频」遇到跨页句子 / 连续滚动时怎么跟（反馈 tUJsiLpL9d，所有者拍板
          // A+B、两项默认新行为）。只在对应阅读模式下显示；VN 有自己的「有声句保持在
          // 同一屏」，不切句，不显示。见 media/audiobook/audiobook_follow_style.dart。
          SettingsSegmentedItem<String>(
            id: 'listening.page_split_follow',
            title: t.audiobook_page_split_title,
            subtitle: t.audiobook_page_split_hint,
            icon: FushiIcons.lastPage,
            controlBelow: true,
            visible: (SettingsContext c) =>
                c.readerSource.readerViewMode == ReaderViewMode.paginated,
            reader: const ReaderPlacement(
              group: ReaderGroup.audiobook,
              order: 2,
            ),
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: kAudiobookPageSplitNextSentence,
                label: t.audiobook_page_split_next_sentence,
                tooltip: t.audiobook_page_split_next_sentence,
              ),
              SettingsSegmentOption<String>(
                value: kAudiobookPageSplitPageEdge,
                label: t.audiobook_page_split_page_edge,
                tooltip: t.audiobook_page_split_page_edge,
              ),
              SettingsSegmentOption<String>(
                value: kAudiobookPageSplitLineAdvance,
                label: t.audiobook_page_split_line_advance,
                tooltip: t.audiobook_page_split_line_advance,
              ),
            ],
            selected: (SettingsContext c) =>
                c.readerSource.audiobookPageSplitFollow,
            onChanged: (SettingsContext c, String v) async {
              await c.readerSource.setAudiobookPageSplitFollow(v);
              notifyReaderSettingsChanged(c);
            },
            defaultValue: kAudiobookPageSplitPageEdge,
          ),
          SettingsSegmentedItem<String>(
            id: 'listening.scroll_follow',
            title: t.audiobook_scroll_follow_title,
            subtitle: t.audiobook_scroll_follow_hint,
            icon: FushiIcons.alignTop,
            controlBelow: true,
            visible: (SettingsContext c) =>
                c.readerSource.readerViewMode == ReaderViewMode.continuous,
            reader: const ReaderPlacement(
              group: ReaderGroup.audiobook,
              order: 3,
            ),
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: kAudiobookScrollFollowMargin,
                label: t.audiobook_scroll_follow_margin,
                tooltip: t.audiobook_scroll_follow_margin,
              ),
              SettingsSegmentOption<String>(
                value: kAudiobookScrollFollowLineAlign,
                label: t.audiobook_scroll_follow_line_align,
                tooltip: t.audiobook_scroll_follow_line_align,
              ),
            ],
            selected: (SettingsContext c) =>
                c.readerSource.audiobookScrollFollow,
            onChanged: (SettingsContext c, String v) async {
              await c.readerSource.setAudiobookScrollFollow(v);
              notifyReaderSettingsChanged(c);
            },
            defaultValue: kAudiobookScrollFollowLineAlign,
          ),
        ],
      ),
      // 朗读声音：没有录音有声书的书也能由阅读器朗读并逐句高亮，入口单独成组。
      SettingsSection(
        // 模块门由 destination 统一判；分区上留一道，防止单独引用分区时放开。
        requiresModules: const <ModuleId>[ModuleId.listening],
        id: 'listening.section.tts',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.audiobook_tts_voice_settings,
        items: <SettingsItem>[
          // 朗读声音（TTS）：没有录音有声书的书也能由阅读器朗读并逐句高亮。
          SettingsActionItem(
            id: 'listening.tts_voices',
            title: t.audiobook_tts_voice_settings,
            subtitle: t.audiobook_tts_voice_settings_hint,
            icon: FushiIcons.voice,
            cli: const SettingsCliAction.unsupported(
              '朗读声音的增删改与设默认用 fushi_cli voice ls/add/set/use/rm',
            ),
            onTap: (SettingsContext settingsContext) async {
              await openTtsVoiceSettingsPage(
                settingsContext.context,
                TtsServices.of(settingsContext.appModel.prefsRepo),
              );
              settingsContext.refresh();
            },
          ),
        ],
      ),
      // 素材与转录：下载后配对字幕 / 正文的素材目录，以及没有字幕时的自动转录。默认收起。
      _listeningMaterialsSection(),
      // 悬浮字幕：总开关 + 常用行为独立成组；外观 / 排版另起一组默认折叠
      // （与 galgame 台词浮窗「窗口与可读性」同构——两者是同一个原生窗类）。
      SettingsSection(
        // 模块门由 destination 统一判；分区上留一道，防止单独引用分区时放开。
        requiresModules: const <ModuleId>[ModuleId.listening],
        id: 'listening.section.floating_lyric',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.section_floating_lyric,
        items: <SettingsItem>[
          SettingsSwitchItem(
            id: 'listening.floating_lyric',
            title: t.show_floating_lyric,
            subtitle: t.floating_lyric_hint,
            icon: FushiIcons.subtitles,
            defaultValue: false,
            // 有原生后端的平台都要看得到这个开关（Android overlay / Windows
            // floating_lyric_window.cpp / macOS FushiFloatingLyric.swift）——当年只放
            // Android 时桌面用户找不到它，被当成「功能坏了 / 要权限」（TODO-038）。
            // 平台判据只认 channel 那一处。
            visible: (_) => FloatingLyricChannel.supported,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.showFloatingLyric,
            onChanged: (SettingsContext settingsContext, bool value) async {
              // TODO-1069/1070：走语义意图入口，置位（非翻转）+ 有会话时原子拉/隐
              // 原生悬浮窗 + 写意图 pref。旧实现只裸写 setShowFloatingLyric 旁路，
              // 不真正显隐窗，导致开关不即时、与书内翻转显隐反相。
              await settingsContext.appModel.audiobookHost
                  .setFloatingLyricEnabled(value);
              settingsContext.refresh();
            },
          ),
          // 同时显示句数（当前句居中，与歌词模式一致）。0 = 自动：桌面原生窗（Windows /
          // macOS）按窗口高度显示（拖高窗口看到更多句），Android 没有可裁的视口，自动档
          // 不提供。
          // 改值后调 resyncFloatingLyricText 即时重推文本。
          SettingsStepperItem(
            id: 'listening.floating_lyric_visible_lines',
            title: t.floating_lyric_visible_lines,
            subtitle: t.floating_lyric_visible_lines_hint,
            icon: Icons.format_line_spacing_outlined,
            visibleParentId: 'listening.floating_lyric',
            visible: _floatingLyricOn,
            defaultValue: PreferencesRepository.floatingLyricVisibleLinesDefault
                .toDouble(),
            min: floatingLyricDesktopWindowOn(Platform.operatingSystem) ? 0 : 1,
            max: PreferencesRepository.floatingLyricVisibleLinesMax.toDouble(),
            step: 1,
            value: (SettingsContext settingsContext) {
              final int lines =
                  settingsContext.appModel.prefsRepo.floatingLyricVisibleLines;
              // Android 上自动档按 3 句渲染（见 floatingLyricVisibleSpan）。
              final bool autoAvailable = floatingLyricDesktopWindowOn(
                Platform.operatingSystem,
              );
              return (!autoAvailable && lines == 0 ? 3 : lines).toDouble();
            },
            format: (double value) => value.round() == 0
                ? t.floating_lyric_visible_lines_auto
                : value.round().toString(),
            onChanged: (SettingsContext settingsContext, double value) async {
              await settingsContext.appModel.audiobookHost
                  .setFloatingLyricVisibleLines(value.round());
              await settingsContext.appModel.audiobookHost.audiobookSession
                  .resyncFloatingLyricText();
              settingsContext.refresh();
            },
          ),
          SettingsStepperItem(
            id: 'listening.floating_lyric_font_size',
            title: t.floating_lyric_font_size,
            icon: FushiIcons.fontSize,
            visibleParentId: 'listening.floating_lyric',
            visible: _floatingLyricOn,
            defaultValue: 20.0,
            min: 8,
            max: 64,
            step: 1,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.floatingLyricFontSize,
            format: (double value) => value.round().toString(),
            onChanged: (SettingsContext settingsContext, double value) async {
              await settingsContext.appModel.prefsRepo.setFloatingLyricFontSize(
                value,
              );
              // TODO-1069：改字号后把整支 style（含 fontSize）经 FloatingLyricChannel
              // .updateStyle 即时推给原生悬浮窗——与透明度三项对齐。漏掉这一步时字号
              // 只写了 pref，原生窗不刷新，得等改透明度才顺带把字号推过去。
              await settingsContext.appModel.audiobookHost.audiobookSession
                  .applyFloatingLyricStyle();
              settingsContext.refresh();
            },
          ),
          SettingsSwitchItem(
            id: 'listening.floating_lyric_click_lookup',
            title: t.floating_lyric_click_lookup,
            subtitle: t.floating_lyric_click_lookup_hint,
            icon: FushiIcons.touch,
            visibleParentId: 'listening.floating_lyric',
            visible: _floatingLyricOn,
            defaultValue: true,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.floatingLyricClickLookup,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setFloatingLyricClickLookup(value);
              settingsContext.refresh();
            },
          ),
        ],
      ),
      // 分区级只判模块门；平台与「悬浮字幕开没开」由每一项自己的 visible 判，项全不可见时
      // 分区整个被过滤掉。
      _listeningFloatingLyricAppearanceSection(),
    ],
  );
}

SettingsSection _listeningMaterialsSection() {
  return SettingsSection(
    // 模块门由 destination 统一判；分区上留一道，防止单独引用分区时放开。
    requiresModules: const <ModuleId>[ModuleId.listening],
    id: 'listening.section.materials',
    presentation: SettingsSectionPresentation.collapsed,
    title: t.settings_listening_section_materials,
    summaryBuilder: (SettingsContext c) =>
        settingsSectionModifiedSummary(_listeningMaterialsSection(), c),
    items: <SettingsItem>[
      // 有声书素材库：按作品身份命名的字幕/正文目录。下载完成后据此配齐
      // 「正文 + 字幕 + 音频」，配不齐时由用户在导入框里手动补。
      SettingsActionItem(
        id: 'listening.audiobook_material_library',
        title: t.audiobook_material_library,
        subtitle: t.audiobook_material_library_hint,
        icon: FushiIcons.dictionary,
        // CLI：加 / 删素材目录（代替目录选择器），每次都重扫并回报认出几部作品。
        cli: SettingsCliAction(
          params: const <SettingsCliParam>[
            SettingsCliParam(
              'add',
              help: '要加入的素材目录（绝对路径）',
              required: false,
              path: true,
            ),
            SettingsCliParam(
              'remove',
              help: '要移除的素材目录（与列表里的写法一致）',
              required: false,
            ),
          ],
          run: (SettingsContext c, Map<String, String> args) =>
              editAudiobookMaterialDirs(
                c.appModel,
                add: args['add'],
                remove: args['remove'],
              ),
        ),
        onTap: (SettingsContext settingsContext) async {
          await showAppDialog<void>(
            context: settingsContext.context,
            builder: (_) => AudiobookMaterialLibraryDialog(
              appModel: settingsContext.appModel,
            ),
          );
          settingsContext.refresh();
        },
      ),
      // 总开关：没有字幕的有声书下载完成后自动转录入库（默认开；关 = 一律
      // 不自动转录，不下模型、不跑推理）。有正文就转完对齐；没有正文要再开
      // 下面的子开关（见 routeTranscribeAudiobookPlan）。
      // 本机没有设备端 ASR 的平台这两条开关没有意义，不显示。
      SettingsSwitchItem(
        id: 'listening.audiobook_auto_transcribe',
        title: t.audiobook_auto_transcribe,
        subtitle: t.audiobook_auto_transcribe_align_hint,
        icon: FushiIcons.voice,
        defaultValue: true,
        visible: (_) => isAsrSupported,
        value: (SettingsContext settingsContext) =>
            settingsContext.appModel.prefsRepo.audiobookAutoTranscribe,
        onChanged: (SettingsContext settingsContext, bool value) async {
          await settingsContext.appModel.prefsRepo.setAudiobookAutoTranscribe(
            value: value,
          );
          settingsContext.refresh();
        },
      ),
      // 子开关：没有正文（EPUB / 文本）的下载也转录成独立字幕书（默认关：没有
      // 正文时字幕书质量差）。只在总开关开时生效，总开关关时隐藏。
      SettingsSwitchItem(
        id: 'listening.audiobook_auto_transcribe_without_text',
        title: t.audiobook_auto_transcribe_without_text,
        subtitle: t.audiobook_auto_transcribe_without_text_hint,
        icon: FushiIcons.voice,
        defaultValue: false,
        visibleParentId: 'listening.audiobook_auto_transcribe',
        visible: (SettingsContext settingsContext) =>
            isAsrSupported &&
            settingsContext.appModel.prefsRepo.audiobookAutoTranscribe,
        value: (SettingsContext settingsContext) => settingsContext
            .appModel
            .prefsRepo
            .audiobookAutoTranscribeWithoutText,
        onChanged: (SettingsContext settingsContext, bool value) async {
          await settingsContext.appModel.prefsRepo
              .setAudiobookAutoTranscribeWithoutText(value: value);
          settingsContext.refresh();
        },
      ),
      // 子开关：书架「导入文件夹」/ 本地书籍来源扫描时，书配上了有声书音频却没有
      // 字幕，就排转录、转完对齐到这本书（默认关）。只在总开关开时生效，总开关
      // 关时隐藏。网络来源与 iOS 书签来源不转录（见
      // folderImportSourceCanTranscribe）。设备本地偏好。
      SettingsSwitchItem(
        id: 'listening.audiobook_folder_import_transcribe',
        title: t.audiobook_folder_import_transcribe,
        subtitle: t.audiobook_folder_import_transcribe_hint,
        icon: FushiIcons.voice,
        defaultValue: false,
        visibleParentId: 'listening.audiobook_auto_transcribe',
        visible: (SettingsContext settingsContext) =>
            isAsrSupported &&
            settingsContext.appModel.prefsRepo.audiobookAutoTranscribe,
        value: (SettingsContext settingsContext) =>
            settingsContext.appModel.prefsRepo.audiobookFolderImportTranscribe,
        onChanged: (SettingsContext settingsContext, bool value) async {
          await settingsContext.appModel.prefsRepo
              .setAudiobookFolderImportTranscribe(value: value);
          settingsContext.refresh();
        },
      ),
    ],
  );
}

SettingsSection _listeningFloatingLyricAppearanceSection() {
  return SettingsSection(
    // 模块门由 destination 统一判；分区上留一道，防止单独引用分区时放开。
    requiresModules: const <ModuleId>[ModuleId.listening],
    id: 'listening.section.floating_lyric_appearance',
    presentation: SettingsSectionPresentation.collapsed,
    title: t.floating_lyric_appearance_section,
    summaryBuilder: (SettingsContext c) => settingsSectionModifiedSummary(
      _listeningFloatingLyricAppearanceSection(),
      c,
    ),
    items: <SettingsItem>[
      // 字体只有桌面原生窗（Windows DirectWrite / macOS TextKit）吃；Android
      // TextView 用系统字体。
      SettingsNavigationItem(
        id: 'listening.floating_lyric_font',
        title: t.floating_lyric_font,
        subtitle: t.floating_lyric_font_hint,
        icon: FushiIcons.font,
        showIcon: true,
        visibleParentId: 'listening.floating_lyric',
        visible: _floatingLyricDesktopOn,
        onTap: (SettingsContext settingsContext) async {
          await pushSettingsPage(
            settingsContext,
            (_) => const CustomFontsPage(target: FontTarget.floatingLyric),
          );
          await settingsContext.appModel.audiobookHost.audiobookSession
              .applyFloatingLyricStyle();
          settingsContext.refresh();
        },
      ),
      SettingsSwitchItem(
        id: 'listening.floating_lyric_vertical',
        title: t.floating_lyric_vertical,
        subtitle: t.floating_lyric_vertical_hint,
        icon: FushiIcons.textVertical,
        // 竖排只有 Windows 原生窗实现（macOS 后端没有竖排排版）。
        visibleParentId: 'listening.floating_lyric',
        visible: _floatingLyricVerticalOn,
        defaultValue: false,
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.floatingLyricVertical,
        onChanged: (SettingsContext c, bool value) => _commitFloatingLyricStyle(
          c,
          () => c.appModel.prefsRepo.setFloatingLyricVertical(value),
        ),
      ),
      SettingsSwitchItem(
        id: 'listening.floating_lyric_bold',
        title: t.gal_hook_text_bold,
        subtitle: t.settings_listening_floating_bold_hint,
        icon: FushiIcons.bold,
        visibleParentId: 'listening.floating_lyric',
        visible: _floatingLyricDesktopOn,
        defaultValue: true,
        value: (SettingsContext c) => c.appModel.prefsRepo.floatingLyricBold,
        onChanged: (SettingsContext c, bool value) => _commitFloatingLyricStyle(
          c,
          () => c.appModel.prefsRepo.setFloatingLyricBold(value),
        ),
      ),
      SettingsSliderItem(
        id: 'listening.floating_lyric_line_height',
        title: t.gal_hook_text_line_height,
        subtitle: t.gal_hook_text_line_height_hint,
        icon: FushiIcons.lineSpacing,
        visibleParentId: 'listening.floating_lyric',
        visible: _floatingLyricDesktopOn,
        defaultValue: PreferencesRepository.floatingLyricLineHeightDefault,
        min: PreferencesRepository.floatingLyricLineHeightMin,
        max: PreferencesRepository.floatingLyricLineHeightMax,
        divisions: 24,
        step: 0.05,
        titleReadout: true,
        label: (double value) => '${value.toStringAsFixed(2)}×',
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.floatingLyricLineHeight,
        onChanged: (SettingsContext c, double value) =>
            _commitFloatingLyricStyle(
              c,
              () => c.appModel.prefsRepo.setFloatingLyricLineHeight(value),
            ),
      ),
      SettingsSliderItem(
        id: 'listening.floating_lyric_letter_spacing',
        title: t.gal_hook_text_letter_spacing,
        subtitle: t.gal_hook_text_letter_spacing_hint,
        icon: FushiIcons.spaceBar,
        visibleParentId: 'listening.floating_lyric',
        visible: _floatingLyricDesktopOn,
        defaultValue: 0,
        min: PreferencesRepository.floatingLyricLetterSpacingMin,
        max: PreferencesRepository.floatingLyricLetterSpacingMax,
        divisions: 28,
        step: 0.5,
        titleReadout: true,
        label: (double value) => '${value.toStringAsFixed(1)} px',
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.floatingLyricLetterSpacing,
        onChanged: (SettingsContext c, double value) =>
            _commitFloatingLyricStyle(
              c,
              () => c.appModel.prefsRepo.setFloatingLyricLetterSpacing(value),
            ),
      ),
      SettingsSegmentedItem<int>(
        id: 'listening.floating_lyric_text_alignment',
        title: t.gal_hook_text_alignment,
        icon: FushiIcons.alignJustify,
        visibleParentId: 'listening.floating_lyric',
        visible: _floatingLyricDesktopOn,
        defaultValue: 0,
        options: <SettingsSegmentOption<int>>[
          SettingsSegmentOption<int>(
            value: 0,
            label: t.gal_hook_text_alignment_center,
          ),
          SettingsSegmentOption<int>(
            value: 1,
            label: t.gal_hook_text_alignment_left,
          ),
        ],
        selected: (SettingsContext c) =>
            c.appModel.prefsRepo.floatingLyricTextAlignment,
        onChanged: (SettingsContext c, int value) => _commitFloatingLyricStyle(
          c,
          () => c.appModel.prefsRepo.setFloatingLyricTextAlignment(value),
        ),
      ),
      SettingsSliderItem(
        id: 'listening.floating_lyric_text_padding',
        title: t.gal_hook_text_padding,
        subtitle: t.gal_hook_text_padding_hint,
        icon: FushiIcons.formatShapes,
        visibleParentId: 'listening.floating_lyric',
        visible: _floatingLyricDesktopOn,
        defaultValue: PreferencesRepository.floatingLyricTextPaddingDefault
            .toDouble(),
        min: 0,
        max: PreferencesRepository.floatingLyricTextPaddingMax.toDouble(),
        divisions: PreferencesRepository.floatingLyricTextPaddingMax ~/ 2,
        step: 2,
        titleReadout: true,
        label: (double value) => '${value.round()} px',
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.floatingLyricTextPadding.toDouble(),
        onChanged: (SettingsContext c, double value) =>
            _commitFloatingLyricStyle(
              c,
              () => c.appModel.prefsRepo.setFloatingLyricTextPadding(
                value.round(),
              ),
            ),
      ),
      _floatingLyricColorItem(
        id: 'listening.floating_lyric_color_text',
        visible: _floatingLyricOn,
        title: t.gal_hook_text_color,
        icon: FushiIcons.textFields,
        role: FloatingLyricColorRole.text,
      ),
      _floatingLyricColorItem(
        id: 'listening.floating_lyric_color_current',
        title: t.floating_lyric_current_line_color,
        icon: FushiIcons.lightbulb,
        role: FloatingLyricColorRole.current,
        visible: _floatingLyricDesktopOn,
      ),
      _floatingLyricColorItem(
        id: 'listening.floating_lyric_color_background',
        visible: _floatingLyricOn,
        title: t.gal_hook_text_background_color,
        icon: FushiIcons.blur,
        role: FloatingLyricColorRole.background,
      ),
      // TODO-576: 悬浮字幕/歌词条「背景透明度」自定义（0..100%，默认 70=更不挡
      // 视野）。
      _floatingLyricPercentItem(
        id: 'listening.floating_lyric_bg_opacity',
        visible: _floatingLyricOn,
        title: t.floating_lyric_bg_opacity,
        icon: Icons.gradient_outlined,
        defaultValue: 70,
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.floatingLyricBgOpacity,
        write: (SettingsContext c, int v) =>
            c.appModel.prefsRepo.setFloatingLyricBgOpacity(v),
      ),
      // TODO-370: 悬浮字幕「文字透明度」+「按钮底色透明度」自定义（0..100%，
      // 100=保持现观感）。
      _floatingLyricPercentItem(
        id: 'listening.floating_lyric_text_opacity',
        visible: _floatingLyricOn,
        title: t.floating_lyric_text_opacity,
        icon: Icons.opacity_outlined,
        defaultValue: 100,
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.floatingLyricTextOpacity,
        write: (SettingsContext c, int v) =>
            c.appModel.prefsRepo.setFloatingLyricTextOpacity(v),
      ),
      _floatingLyricPercentItem(
        id: 'listening.floating_lyric_context_opacity',
        title: t.floating_lyric_context_opacity,
        subtitle: t.floating_lyric_context_opacity_hint,
        icon: FushiIcons.blurLinear,
        visible: _floatingLyricDesktopOn,
        defaultValue: PreferencesRepository.floatingLyricContextOpacityDefault
            .toDouble(),
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.floatingLyricContextOpacity,
        write: (SettingsContext c, int v) =>
            c.appModel.prefsRepo.setFloatingLyricContextOpacity(v),
      ),
      _floatingLyricPercentItem(
        id: 'listening.floating_lyric_button_bg_opacity',
        visible: _floatingLyricOn,
        title: t.floating_lyric_button_bg_opacity,
        icon: Icons.smart_button_outlined,
        defaultValue: 100,
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.floatingLyricButtonBgOpacity,
        write: (SettingsContext c, int v) =>
            c.appModel.prefsRepo.setFloatingLyricButtonBgOpacity(v),
      ),
      SettingsSliderItem(
        id: 'listening.floating_lyric_outline_width',
        title: t.gal_hook_text_outline_width,
        subtitle: t.gal_hook_text_outline_width_hint,
        icon: FushiIcons.outline,
        visibleParentId: 'listening.floating_lyric',
        visible: _floatingLyricDesktopOn,
        defaultValue: 0,
        min: 0,
        max: PreferencesRepository.floatingLyricOutlineWidthMax,
        divisions: 24,
        step: 0.25,
        titleReadout: true,
        label: (double value) => '${value.toStringAsFixed(2)} px',
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.floatingLyricOutlineWidth,
        onChanged: (SettingsContext c, double value) =>
            _commitFloatingLyricStyle(
              c,
              () => c.appModel.prefsRepo.setFloatingLyricOutlineWidth(value),
            ),
      ),
      _floatingLyricColorItem(
        id: 'listening.floating_lyric_color_outline',
        title: t.gal_hook_text_outline_color,
        icon: FushiIcons.outlineColor,
        role: FloatingLyricColorRole.outline,
        visible: _floatingLyricDesktopOn,
        enableAlpha: true,
      ),
      // TODO-708 P2: 悬浮字幕/歌词条「圆角半径」自定义（dp，0=直角）。
      SettingsStepperItem(
        id: 'listening.floating_lyric_corner_radius',
        title: t.floating_lyric_corner_radius,
        subtitle: t.floating_lyric_corner_radius_hint,
        icon: Icons.rounded_corner_outlined,
        visibleParentId: 'listening.floating_lyric',
        visible: _floatingLyricOn,
        defaultValue: PreferencesRepository.floatingLyricCornerRadiusDefault
            .toDouble(),
        min: 0,
        max: 48,
        step: 2,
        value: (SettingsContext settingsContext) => settingsContext
            .appModel
            .prefsRepo
            .floatingLyricCornerRadius
            .toDouble(),
        format: (double value) => '${value.round()}',
        onChanged: (SettingsContext settingsContext, double value) async {
          await settingsContext.appModel.prefsRepo.setFloatingLyricCornerRadius(
            value.round(),
          );
          await settingsContext.appModel.audiobookHost.audiobookSession
              .applyFloatingLyricStyle();
          settingsContext.refresh();
        },
      ),
      // TODO-708 P2: 悬浮字幕/歌词条「宽度」自定义（dp，0=平台默认宽 / Windows
      // 拖角缩放后的宽度）。0 显示为「自动」，其余 200..1200 逐 40 dp 步进。
      SettingsStepperItem(
        id: 'listening.floating_lyric_width',
        title: t.floating_lyric_width,
        subtitle: t.floating_lyric_width_hint,
        icon: Icons.width_normal_outlined,
        visibleParentId: 'listening.floating_lyric',
        visible: _floatingLyricOn,
        defaultValue: PreferencesRepository.floatingLyricWidthDefault
            .toDouble(),
        min: 0,
        max: 1200,
        step: 40,
        value: (SettingsContext settingsContext) =>
            settingsContext.appModel.prefsRepo.floatingLyricWidth.toDouble(),
        format: (double value) =>
            value.round() == 0 ? t.audio_panel_auto : '${value.round()}',
        onChanged: (SettingsContext settingsContext, double value) async {
          // 0=自动；其余夹到 [200,1200]（<200 的步进值向上取到 200，保持哨兵语义只在 0）。
          final int rounded = value.round();
          final int width = rounded <= 0 ? 0 : (rounded < 200 ? 200 : rounded);
          await settingsContext.appModel.prefsRepo.setFloatingLyricWidth(width);
          await settingsContext.appModel.audiobookHost.audiobookSession
              .applyFloatingLyricStyle();
          settingsContext.refresh();
        },
      ),
    ],
  );
}

/// 跳转距离档位的显示文案：整分钟显示「N 分钟」，否则「N 秒」。
/// 有声书「图片暂停」：播放时遇到插图自动暂停 N 秒（0 = 关，1 秒一档，上限
/// [kAudiobookImagePauseSecMax]；从关往上调一档直接到 [kAudiobookImagePauseOnSec]）。
///
/// 全局设置，所有书共用（拍板台 SKqOPc00k6 选 a）：原先是阅读器面板「有声书」页里按书
/// 保存的 bespoke 步进器，现在是听书设置的一项，经 [ReaderPlacement] 投影进阅读器面板的
/// 「有声书」页；歌词模式页的「听力」组复用同一个定义（`reader_quick_settings_sheet`）。
/// 正在播的会话每次停留都经注入的闭包现读 `PreferencesRepository.audiobookImagePauseSec`，
/// 改完立即生效。
SettingsItem buildAudiobookImagePauseItem() => SettingsStepperItem(
  id: 'listening.image_pause',
  title: t.image_pause,
  subtitle: t.image_pause_hint,
  icon: FushiIcons.image,
  reader: const ReaderPlacement(group: ReaderGroup.audiobook, order: 4),
  defaultValue: kAudiobookImagePauseSecDefault.toDouble(),
  value: (SettingsContext c) => c.prefs.audiobookImagePauseSec.toDouble(),
  step: 1,
  min: 0,
  max: kAudiobookImagePauseSecMax.toDouble(),
  format: (double v) => v.round() == 0 ? t.image_pause_off : '${v.round()}s',
  onChanged: (SettingsContext c, double v) async {
    await c.prefs.setAudiobookImagePauseSec(
      audiobookImagePauseStepped(c.prefs.audiobookImagePauseSec, v.round()),
    );
    c.refresh();
  },
);

String audiobookJumpThresholdLabel(int seconds) => seconds % 60 == 0
    ? t.audiobook_jump_threshold_minutes(n: seconds ~/ 60)
    : t.audiobook_jump_threshold_seconds(n: seconds);

/// 悬浮字幕有原生后端（Android overlay / Windows 原生窗 / macOS NSPanel）且已开启。
bool _floatingLyricOn(SettingsContext c) =>
    FloatingLyricChannel.supported && c.appModel.prefsRepo.showFloatingLyric;

/// 只有桌面富文本原生窗吃的项（Windows DirectWrite，与 galgame 台词浮窗同一个
/// 窗类；macOS TextKit NSPanel）：字体 / 粗体 / 行高 / 字距 / 对齐 / 边距 / 描边 /
/// 当前句色 / 上下文透明度。
bool _floatingLyricDesktopOn(SettingsContext c) =>
    FloatingLyricChannel.supported &&
    floatingLyricDesktopWindowOn(Platform.operatingSystem) &&
    c.appModel.prefsRepo.showFloatingLyric;

/// 竖排：只有 Windows 原生窗实现。
bool _floatingLyricVerticalOn(SettingsContext c) =>
    FloatingLyricChannel.supported &&
    floatingLyricVerticalTextOn(Platform.operatingSystem) &&
    c.appModel.prefsRepo.showFloatingLyric;

/// 写偏好 → 整份样式重推给原生窗 → 刷新设置页。
Future<void> _commitFloatingLyricStyle(
  SettingsContext context,
  Future<void> Function() write,
) async {
  await write();
  await context.appModel.audiobookHost.audiobookSession
      .applyFloatingLyricStyle();
  context.refresh();
}

SettingsStepperItem _floatingLyricPercentItem({
  required String id,
  required String title,
  required IconData icon,
  required int Function(SettingsContext c) value,
  required Future<void> Function(SettingsContext c, int value) write,
  String? subtitle,
  required bool Function(SettingsContext c) visible,
  double? defaultValue,
}) {
  return SettingsStepperItem(
    id: id,
    title: title,
    subtitle: subtitle,
    icon: icon,
    visibleParentId: 'listening.floating_lyric',
    visible: visible,
    defaultValue: defaultValue,
    min: 0,
    max: 100,
    step: 5,
    value: (SettingsContext c) => value(c).toDouble(),
    format: (double v) => '${v.round()}%',
    onChanged: (SettingsContext c, double v) =>
        _commitFloatingLyricStyle(c, () => write(c, v.round())),
  );
}

/// 悬浮字幕颜色行：默认跟随主题（M3E 配对色，与浮窗下发同一个
/// [floatingLyricThemeColor]），可自选。与 galgame 台词浮窗共用同一个组件。
SettingsCustomItem _floatingLyricColorItem({
  required String id,
  required String title,
  required IconData icon,
  required FloatingLyricColorRole role,
  required bool Function(SettingsContext c) visible,
  bool enableAlpha = false,
}) {
  return overlayColorSettingItem(
    id: id,
    title: title,
    icon: icon,
    visibleParentId: 'listening.floating_lyric',
    visible: visible,
    enableAlpha: enableAlpha,
    followThemeValue: PreferencesRepository.floatingLyricColorFollowTheme,
    followsTheme: (int stored) =>
        stored == PreferencesRepository.floatingLyricColorFollowTheme,
    value: (SettingsContext c) => c.appModel.prefsRepo.floatingLyricColor(role),
    themedColor: (ThemeData theme) =>
        floatingLyricThemeColor(theme.colorScheme, role),
    commit: (SettingsContext c, int color) => _commitFloatingLyricStyle(
      c,
      () => c.appModel.prefsRepo.setFloatingLyricColor(role, color),
    ),
  );
}

/// 连续收听提醒（反馈 5_mzP54WVx）：音乐 / 有声书 / 视频都算，所以不挂在「听书」
/// 一级分类下（那里随听书模块门显隐），由「通用 › 听力保护」装配。默认关。
List<SettingsItem> buildListeningReminderItems() {
  return <SettingsItem>[
    SettingsSwitchItem(
      id: 'general.listening_reminder',
      title: t.listening_reminder_setting_title,
      subtitle: t.listening_reminder_setting_hint,
      icon: FushiIcons.audiobook,
      defaultValue: false,
      value: (SettingsContext c) =>
          c.appModel.prefsRepo.listeningReminderEnabled,
      onChanged: (SettingsContext c, bool value) async {
        await enableListeningReminder(c.appModel, value: value);
        c.refresh();
      },
    ),
    SettingsSegmentedItem<int>(
      id: 'general.listening_reminder_minutes',
      title: t.listening_reminder_interval_title,
      icon: FushiIcons.timer,
      dropdown: true,
      defaultValue: kListeningReminderMinutesDefault,
      // 开关关着时档位不生效：直接隐藏，只在开启提醒时露出。
      visibleParentId: 'general.listening_reminder',
      visible: (SettingsContext c) =>
          c.appModel.prefsRepo.listeningReminderEnabled,
      options: <SettingsSegmentOption<int>>[
        for (final int minutes in kListeningReminderMinutesChoices)
          SettingsSegmentOption<int>(
            value: minutes,
            label: t.listening_reminder_interval_option(n: minutes),
          ),
      ],
      selected: (SettingsContext c) =>
          c.appModel.prefsRepo.listeningReminderMinutes,
      onChanged: (SettingsContext c, int value) async {
        await c.appModel.prefsRepo.setListeningReminderMinutes(value);
        c.refresh();
      },
    ),
  ];
}

/// 「有声书 › 歌词模式按钮」子页（「外观 › 自定义布局」链入，反馈 JONk4qmF8V）：
/// 与歌词模式内「按钮布局」侧板同一个编辑器、同一份偏好（`lyrics_control_layout`
/// / `_compact`），手机与平板桌面两份分开编辑。开着的书经 chrome 重载即换布局。
/// 子页共用父分类 id。
SettingsDestination buildLyricsControlLayoutSettingsDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.listening,
    title: t.settings_custom_layouts_lyrics_controls,
    summary: t.settings_custom_layouts_lyrics_controls_hint,
    icon: FushiIcons.dashboardCustomize,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'listening.section.lyrics_control_layout',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'listening.lyrics.control_layout_editor',
            searchTitle: t.settings_custom_layouts_lyrics_controls,
            cliValue: lyricsControlLayoutCli,
            builder: buildLyricsControlLayoutSettingsEditor,
          ),
        ],
      ),
    ],
  );
}

/// 歌词模式按钮布局在控制通道上的读写：`{"wide": <布局 JSON>, "compact": <布局
/// JSON>}`（任一段可省略，省略的不改；与阅读器 `readerControlLayoutCli` 同形）。
/// 每份布局严格解码（坏输入报错，不会静默写成出厂布局）。读写与编辑器同一对
/// [ReaderFushiSource] 访问器，写完同样通知阅读器重载 chrome。
final SettingsCliValue lyricsControlLayoutCli = SettingsCliValue(
  help:
      '{"wide": <布局 JSON，含 version 与 slots>, "compact": <布局 JSON>}'
      '（config get 的输出可改后原样写回）',
  read: (SettingsContext c) => jsonEncode(<String, Object?>{
    'wide': jsonDecode(
      c.readerSource.lyricsControlLayoutFor(compact: false).encode(),
    ),
    'compact': jsonDecode(
      c.readerSource.lyricsControlLayoutFor(compact: true).encode(),
    ),
  }),
  write: (SettingsContext c, String raw) async {
    final ({LyricsControlLayout? wide, LyricsControlLayout? compact}) parsed =
        parseLyricsControlLayoutCli(raw);
    for (final (bool compact, LyricsControlLayout? layout)
        in <(bool, LyricsControlLayout?)>[
          (false, parsed.wide),
          (true, parsed.compact),
        ]) {
      if (layout == null) continue;
      await c.readerSource.setLyricsControlLayoutFor(
        compact: compact,
        layout: layout,
      );
    }
    notifyReaderChromeChanged(c);
  },
);

/// [lyricsControlLayoutCli] 的写法解析（纯函数，便于单测）；结构不对抛
/// [FormatException]（→ 400）。
({LyricsControlLayout? wide, LyricsControlLayout? compact})
parseLyricsControlLayoutCli(String raw) =>
    parseWideCompactControlLayoutCli<LyricsControlLayout>(
      raw,
      (Object? layout, bool compact) => LyricsControlLayout.decodeStrict(
        layout,
        fallback: compact
            ? LyricsControlLayout.compactDefaults
            : LyricsControlLayout.defaults,
      ),
    );

/// 歌词模式按钮布局编辑器（设置页版）：读写走 [ReaderFushiSource] 的同一对
/// 访问器（开着书时写书内设置层，否则写全局偏好），写完通知阅读器重载 chrome。
Widget buildLyricsControlLayoutSettingsEditor(SettingsContext context) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          t.lyrics_control_layout_hint,
          style: controlLayoutEditorHintStyle(context.context),
        ),
      ),
      LyricsControlLayoutTargetEditor(
        read: (bool compact) =>
            context.readerSource.lyricsControlLayoutFor(compact: compact),
        write: (bool compact, LyricsControlLayout layout) async {
          await context.readerSource.setLyricsControlLayoutFor(
            compact: compact,
            layout: layout,
          );
          notifyReaderChromeChanged(context);
        },
        isTouchControls: !isDesktopPlatform,
      ),
    ],
  );
}
