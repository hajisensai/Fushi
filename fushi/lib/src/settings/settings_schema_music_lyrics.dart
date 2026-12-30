/// 设置 › 音乐 › 歌词：歌词相关的全部设置收在这一页（设计稿 feedback_1210_design
/// lyrics_settings.html A 节，用户 2026-12-10 拍板）。
///
/// 四个页签（显示 / 背景 / 全屏动画 / 来源与行为）+ 实时预览（[MusicLyricsSettingsPreview]：
/// 有在放的歌用当前歌词，没有就用内置示例歌词；「背景」页签预览直接换背景，「全屏动画」
/// 页签预览切成动画小窗）。页签只是展示分页（[SettingsDestination.tabs]），搜索 / 控制通道 /
/// 伴屏照旧遍历全部行。
///
/// 这里是这些设置项的**唯一声明**：歌词页工具栏「歌词显示」快捷面板与全屏动画里的快捷
/// 面板都是这页的投影（[musicLyricsQuickSections]），不另写一套。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi/src/restricted/music_plugin_ui_feature.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart'
    show pickSystemFilePath;
import 'package:fushi/src/media/audiobook/floating_lyric_channel.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_display_options.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_stage_plan.dart'
    show MusicAssRenderPreference;
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_registry.dart';
import 'package:fushi/src/media/music/music_lyrics_backdrop_image.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_gate.dart';
import 'package:fushi/src/models/module_id.dart' show ModuleId;
import 'package:fushi/src/models/app_model.dart'
    show musicHostProvider, preferencesRepositoryProvider;
import 'package:fushi/src/models/music_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/music/music_analysis_models_dialog.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_backdrop.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_extras.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_providers.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_settings_preview.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show FushiChoiceOption, showFushiChoiceDialog;
import 'package:fushi/src/utils/fushi_icons.dart';

/// 页签 id（[SettingsSection.tab]）。
const String _kTabDisplay = 'display';
const String _kTabBackdrop = 'backdrop';
const String _kTabVisualizer = 'visualizer';
const String _kTabBehavior = 'behavior';

/// 「全屏动画」页签的 id（全屏动画里的快捷面板投影这一页签的全部分组）。
const String kMusicLyricsVisualizerTab = _kTabVisualizer;

/// 歌词页快捷面板投影的行（设计稿 B 节）：三条副行、字号、非当前行、背景。偏移是这首
/// 歌的页面状态、「全部歌词设置…」是入口，由面板自己接在后面。
const List<String> kMusicLyricsQuickItemIds = <String>[
  'music.lyrics_show_translation',
  'music.lyrics_show_romanization',
  'music.lyrics_show_ruby',
  'music.lyrics_font_scale',
  'music.lyrics_inactive_lines',
  'music.lyrics_backdrop_kind',
];

/// 本页各行读写的偏好仓库 / 音乐宿主：经 Riverpod 取服务本身，不经 AppModel 直取
/// （app_model_domain_access_ratchet_test）。
PreferencesRepository _prefs(SettingsContext c) =>
    c.ref.read(preferencesRepositoryProvider);
MusicPreferences _musicPrefs(SettingsContext c) => MusicPreferences(_prefs(c));
MusicHost _music(SettingsContext c) => c.ref.read(musicHostProvider);

/// 设置 › 音乐里通往本页的入口行。
SettingsItem buildMusicLyricsEntryItem() => SettingsNavigationItem(
  id: 'music.lyrics',
  title: t.music_lyrics_title,
  subtitle: t.music_lyrics_settings_hint,
  icon: FushiIcons.lyrics,
  showIcon: true,
  child: buildMusicLyricsDestination,
);

SettingsDestination buildMusicLyricsDestination() => SettingsDestination(
  id: SettingsDestinationId.music,
  title: t.music_lyrics_title,
  icon: FushiIcons.lyrics,
  tabs: <SettingsDestinationTab>[
    SettingsDestinationTab(id: _kTabDisplay, label: t.music_lyrics_tab_display),
    SettingsDestinationTab(
      id: _kTabBackdrop,
      label: t.music_lyrics_tab_backdrop,
    ),
    SettingsDestinationTab(
      id: _kTabVisualizer,
      label: t.music_lyrics_tab_visualizer,
    ),
    SettingsDestinationTab(
      id: _kTabBehavior,
      label: t.music_lyrics_tab_behavior,
    ),
  ],
  preview: (SettingsContext c, String? tab) => MusicLyricsSettingsPreview(
    prefs: _prefs(c),
    music: _music(c),
    mode: switch (tab) {
      _kTabBackdrop => MusicLyricsPreviewMode.backdrop,
      _kTabVisualizer => MusicLyricsPreviewMode.visualizer,
      _ => MusicLyricsPreviewMode.lyrics,
    },
  ),
  sections: <SettingsSection>[
    SettingsSection(
      tab: _kTabDisplay,
      title: t.music_lyrics_section_extras,
      items: <SettingsItem>[
        // 歌词副行：翻译（关 = 单语）/ 罗马音 / 注音（只显示歌词源自带的 ruby，不现算）。
        // 播放页顶栏「歌词显示」是同一组开关的快切。
        SettingsSwitchItem(
          id: 'music.lyrics_show_translation',
          title: t.music_lyrics_show_translation_title,
          subtitle: t.music_lyrics_show_translation_hint,
          // 歌词页快捷面板里按当前这首说明缺什么（设置页没有这首，用静态说明）。
          subtitleBuilder: (SettingsContext c) =>
              musicLyricsExtrasOf(c.context)?.translation == false
              ? t.music_lyrics_show_translation_missing
              : null,
          // 这首歌词没有这类副行时开关置灰（快捷面板；设置页不知道「这首」，恒可用）。
          enabled: (SettingsContext c) =>
              musicLyricsExtrasOf(c.context)?.translation != false,
          icon: FushiIcons.language,
          defaultValue: true,
          value: (SettingsContext c) =>
              _musicPrefs(c).musicLyricsShowTranslation,
          onChanged: (SettingsContext c, bool value) =>
              _musicPrefs(c).setMusicLyricsShowTranslation(value),
        ),
        SettingsSwitchItem(
          id: 'music.lyrics_show_romanization',
          title: t.music_lyrics_show_romanization_title,
          subtitle: t.music_lyrics_show_romanization_hint,
          // 歌词页快捷面板里按当前这首说明缺什么（设置页没有这首，用静态说明）。
          subtitleBuilder: (SettingsContext c) =>
              musicLyricsExtrasOf(c.context)?.romanization == false
              ? t.music_lyrics_show_romanization_missing
              : null,
          // 这首歌词没有这类副行时开关置灰（快捷面板；设置页不知道「这首」，恒可用）。
          enabled: (SettingsContext c) =>
              musicLyricsExtrasOf(c.context)?.romanization != false,
          icon: FushiIcons.textFields,
          defaultValue: true,
          value: (SettingsContext c) =>
              _musicPrefs(c).musicLyricsShowRomanization,
          onChanged: (SettingsContext c, bool value) =>
              _musicPrefs(c).setMusicLyricsShowRomanization(value),
        ),
        SettingsSwitchItem(
          id: 'music.lyrics_show_ruby',
          title: t.music_lyrics_show_ruby_title,
          subtitle: t.music_lyrics_show_ruby_hint,
          // 歌词页快捷面板里按当前这首说明缺什么（设置页没有这首，用静态说明）。
          subtitleBuilder: (SettingsContext c) =>
              musicLyricsExtrasOf(c.context)?.ruby == false
              ? t.music_lyrics_show_ruby_missing
              : null,
          // 这首歌词没有这类副行时开关置灰（快捷面板；设置页不知道「这首」，恒可用）。
          enabled: (SettingsContext c) =>
              musicLyricsExtrasOf(c.context)?.ruby != false,
          icon: FushiIcons.title,
          defaultValue: true,
          value: (SettingsContext c) => _musicPrefs(c).musicLyricsShowRuby,
          onChanged: (SettingsContext c, bool value) =>
              _musicPrefs(c).setMusicLyricsShowRuby(value),
        ),
      ],
    ),
    SettingsSection(
      tab: _kTabDisplay,
      title: t.music_lyrics_section_layout,
      items: <SettingsItem>[
        SettingsSliderItem(
          id: 'music.lyrics_font_scale',
          title: t.music_lyrics_font_scale_title,
          icon: FushiIcons.fontSize,
          min: kMusicLyricsFontScaleMin * 100,
          max: kMusicLyricsFontScaleMax * 100,
          divisions: 9,
          defaultValue: kMusicLyricsFontScaleDefault * 100,
          titleReadout: true,
          label: (double v) => '${v.round()}%',
          value: (SettingsContext c) =>
              _musicPrefs(c).musicLyricsFontScale * 100,
          // 拖动即写（预览 / 歌词页跟手）；档位只有 10 个，同档不重复写。
          onChanged: (SettingsContext c, double v) async {
            final double scale = (v / 10).round() / 10;
            if (scale == _musicPrefs(c).musicLyricsFontScale) return;
            await _musicPrefs(c).setMusicLyricsFontScale(scale);
          },
        ),
        SettingsSegmentedItem<KaraokeLyricsAlign>(
          id: 'music.lyrics_align',
          title: t.music_lyrics_align_title,
          subtitle: t.music_lyrics_align_hint,
          icon: FushiIcons.textFields,
          options: <SettingsSegmentOption<KaraokeLyricsAlign>>[
            SettingsSegmentOption<KaraokeLyricsAlign>(
              value: KaraokeLyricsAlign.start,
              label: t.music_lyrics_align_start,
            ),
            SettingsSegmentOption<KaraokeLyricsAlign>(
              value: KaraokeLyricsAlign.center,
              label: t.music_lyrics_align_center,
            ),
          ],
          defaultValue: KaraokeLyricsAlign.defaultValue,
          selected: (SettingsContext c) => _musicPrefs(c).musicLyricsAlign,
          onChanged: (SettingsContext c, KaraokeLyricsAlign v) =>
              _musicPrefs(c).setMusicLyricsAlign(v),
        ),
        // 非当前行三态（取代旧「模糊非当前行」开关，GitHub #3354：学日语要看清上一句 /
        // 下一句）。旧布尔值的兼容读取在 MusicPreferences.musicLyricsInactiveLines。
        SettingsSegmentedItem<KaraokeInactiveLines>(
          id: 'music.lyrics_inactive_lines',
          title: t.music_lyrics_inactive_lines_title,
          subtitle: t.music_lyrics_inactive_lines_hint,
          icon: FushiIcons.lyrics,
          options: <SettingsSegmentOption<KaraokeInactiveLines>>[
            SettingsSegmentOption<KaraokeInactiveLines>(
              value: KaraokeInactiveLines.clear,
              label: t.music_lyrics_inactive_lines_clear,
            ),
            SettingsSegmentOption<KaraokeInactiveLines>(
              value: KaraokeInactiveLines.blur,
              label: t.music_lyrics_inactive_lines_blur,
            ),
            SettingsSegmentOption<KaraokeInactiveLines>(
              value: KaraokeInactiveLines.hidden,
              label: t.music_lyrics_inactive_lines_hidden,
            ),
          ],
          defaultValue: KaraokeInactiveLines.defaultValue,
          selected: (SettingsContext c) =>
              _musicPrefs(c).musicLyricsInactiveLines,
          onChanged: (SettingsContext c, KaraokeInactiveLines v) =>
              _musicPrefs(c).setMusicLyricsInactiveLines(v),
        ),
        SettingsSwitchItem(
          id: 'music.lyrics_line_sweep',
          title: t.music_lyrics_line_sweep_title,
          subtitle: t.music_lyrics_line_sweep_hint,
          icon: FushiIcons.lyrics,
          defaultValue: true,
          value: (SettingsContext c) => _musicPrefs(c).musicLyricsLineSweep,
          onChanged: (SettingsContext c, bool v) =>
              _musicPrefs(c).setMusicLyricsLineSweep(v),
        ),
        SettingsSwitchItem(
          id: 'music.lyrics_syllable_highlight',
          title: t.music_lyrics_syllable_highlight_title,
          subtitle: t.music_lyrics_syllable_highlight_hint,
          icon: FushiIcons.mic,
          defaultValue: true,
          value: (SettingsContext c) =>
              _musicPrefs(c).musicLyricsSyllableHighlight,
          onChanged: (SettingsContext c, bool value) =>
              _musicPrefs(c).setMusicLyricsSyllableHighlight(value),
        ),
      ],
    ),
    SettingsSection(
      tab: _kTabDisplay,
      title: t.music_lyrics_section_elsewhere,
      items: <SettingsItem>[
        SettingsSwitchItem(
          id: 'music.desktop_lyrics',
          title: t.music_desktop_lyrics_title,
          subtitle: t.music_desktop_lyrics_hint,
          icon: FushiIcons.lyrics,
          defaultValue: false,
          // 原生悬浮字幕窗只有 Android / Windows / macOS（与有声书悬浮字幕同一个
          // 窗口）。
          visible: (SettingsContext c) => FloatingLyricChannel.supported,
          value: (SettingsContext c) => _musicPrefs(c).musicDesktopLyrics,
          onChanged: (SettingsContext c, bool value) =>
              _music(c).setMusicDesktopLyrics(value),
        ),
        SettingsSwitchItem(
          id: 'music.lyrics_media_session',
          title: t.music_lyrics_media_session_title,
          subtitle: t.music_lyrics_media_session_hint,
          icon: FushiIcons.lyrics,
          defaultValue: true,
          value: (SettingsContext c) => _musicPrefs(c).musicLyricsMediaSession,
          onChanged: (SettingsContext c, bool value) =>
              _music(c).setMusicLyricsMediaSession(value),
        ),
      ],
    ),
    SettingsSection(
      tab: _kTabBackdrop,
      title: t.music_lyrics_backdrop_title,
      items: <SettingsItem>[
        // MV / 流体 / 封面 / 图片：由存量两键派生（MusicLyricsBackdropKind），不另存一份。
        SettingsSegmentedItem<MusicLyricsBackdropKind>(
          id: 'music.lyrics_backdrop_kind',
          title: t.music_lyrics_backdrop_kind_title,
          subtitle: t.music_lyrics_backdrop_kind_hint,
          icon: FushiIcons.image,
          options: <SettingsSegmentOption<MusicLyricsBackdropKind>>[
            SettingsSegmentOption<MusicLyricsBackdropKind>(
              value: MusicLyricsBackdropKind.mv,
              label: t.music_lyrics_backdrop_kind_mv,
            ),
            SettingsSegmentOption<MusicLyricsBackdropKind>(
              value: MusicLyricsBackdropKind.fluid,
              label: t.music_lyrics_backdrop_kind_fluid,
            ),
            SettingsSegmentOption<MusicLyricsBackdropKind>(
              value: MusicLyricsBackdropKind.cover,
              label: t.music_lyrics_backdrop_kind_cover,
            ),
            SettingsSegmentOption<MusicLyricsBackdropKind>(
              value: MusicLyricsBackdropKind.image,
              label: t.music_lyrics_backdrop_kind_image,
            ),
          ],
          defaultValue: MusicLyricsBackdropKind.mv,
          selected: (SettingsContext c) => MusicLyricsBackdropKind.of(
            mvBackdrop: _musicPrefs(c).musicLyricsMvBackdrop,
            style: MusicLyricsBackdropStyle.fromPref(
              _musicPrefs(c).musicLyricsBackdropStyle,
            ),
          ),
          onChanged: _setBackdropKind,
        ),
        // 自选背景图（反馈 z4z3oO-4Il）：没有图时点了就选；有图时先问更换还是移除。
        SettingsActionItem(
          id: 'music.lyrics_backdrop_image',
          title: t.music_lyrics_backdrop_image_title,
          subtitle: t.music_lyrics_backdrop_image_hint,
          icon: FushiIcons.image,
          onTap: _editBackdropImage,
          // CLI：给图片文件（代替文件选择器）= 换成这张并切到图片背景；不给 = 移除。
          cli: const SettingsCliAction(
            run: _runBackdropImageCli,
            params: <SettingsCliParam>[
              SettingsCliParam(
                'path',
                help: '图片文件（png / jpg / webp / gif / bmp，绝对路径）；不给 = 移除当前背景图',
                required: false,
                path: true,
              ),
            ],
            offPageRunnable: true,
          ),
        ),
        SettingsSegmentedItem<bool>(
          id: 'music.lyrics_backdrop_animate',
          title: t.music_lyrics_backdrop_motion_title,
          icon: FushiIcons.lyrics,
          options: <SettingsSegmentOption<bool>>[
            SettingsSegmentOption<bool>(
              value: true,
              label: t.music_lyrics_backdrop_motion_dynamic,
            ),
            SettingsSegmentOption<bool>(
              value: false,
              label: t.music_lyrics_backdrop_motion_static,
            ),
          ],
          selected: (SettingsContext c) =>
              _musicPrefs(c).musicLyricsBackdropAnimate,
          onChanged: (SettingsContext c, bool value) =>
              _musicPrefs(c).setMusicLyricsBackdropAnimate(value),
          defaultValue: true,
        ),
        SettingsSegmentedItem<MusicLyricsBackdropStyle>(
          id: 'music.lyrics_backdrop_style',
          dropdown: true,
          title: t.music_lyrics_backdrop_style_title,
          subtitle: t.music_lyrics_backdrop_style_hint,
          icon: FushiIcons.lyrics,
          options: <SettingsSegmentOption<MusicLyricsBackdropStyle>>[
            for (final MusicLyricsBackdropStyle style
                in MusicLyricsBackdropStyle.fluidStyles)
              SettingsSegmentOption<MusicLyricsBackdropStyle>(
                value: style,
                label: musicLyricsBackdropStyleLabel(style),
              ),
          ],
          // 封面 / 图片是静态铺图，只从上面的「背景」分段进；选着它们时这个下拉没有对应项，不出。
          visible: (SettingsContext c) => !MusicLyricsBackdropStyle.fromPref(
            _musicPrefs(c).musicLyricsBackdropStyle,
          ).isStill,
          selected: (SettingsContext c) => MusicLyricsBackdropStyle.fromPref(
            _musicPrefs(c).musicLyricsBackdropStyle,
          ),
          onChanged: (SettingsContext c, MusicLyricsBackdropStyle value) =>
              _musicPrefs(c).setMusicLyricsBackdropStyle(value.prefValue),
          defaultValue: MusicLyricsBackdropStyle.defaultStyle,
          // 恢复默认 = 删行回到「跟出厂默认」，不把默认值钉成手选（BUG-5167）；
          // 手选回 Pixi 的显式行也能被页级恢复删掉（HBK-AUDIT-235）。
          storedChoice: SettingsStoredChoice(
            isStored: (SettingsContext c) =>
                _musicPrefs(c).hasStoredMusicLyricsBackdropStyle,
            clear: (SettingsContext c) =>
                _musicPrefs(c).clearMusicLyricsBackdropStyle(),
          ),
        ),
        // 静态铺图（封面 / 图片）的模糊强度；流体样式不读它，那时不出这一行。
        SettingsSliderItem(
          id: 'music.lyrics_backdrop_blur',
          title: t.music_lyrics_backdrop_blur_title,
          subtitle: t.music_lyrics_backdrop_blur_hint,
          icon: FushiIcons.image,
          min: kMusicLyricsBackdropBlurMin * 100,
          max: kMusicLyricsBackdropBlurMax * 100,
          divisions: 20,
          defaultValue: kMusicLyricsBackdropBlurDefault * 100,
          titleReadout: true,
          commitOnRelease: true,
          label: (double v) => '${v.round()}%',
          visible: (SettingsContext c) => MusicLyricsBackdropStyle.fromPref(
            _musicPrefs(c).musicLyricsBackdropStyle,
          ).isStill,
          value: (SettingsContext c) =>
              _musicPrefs(c).musicLyricsBackdropBlur * 100,
          onChanged: (SettingsContext c, double v) =>
              _musicPrefs(c).setMusicLyricsBackdropBlur((v / 10).round() / 10),
        ),
        SettingsSliderItem(
          id: 'music.lyrics_backdrop_saturation',
          title: t.music_lyrics_backdrop_saturation_title,
          subtitle: t.music_lyrics_backdrop_saturation_hint,
          icon: FushiIcons.lyrics,
          min: kMusicLyricsBackdropSaturationMin * 100,
          max: kMusicLyricsBackdropSaturationMax * 100,
          divisions: 15,
          defaultValue: kMusicLyricsBackdropSaturationDefault * 100,
          titleReadout: true,
          commitOnRelease: true,
          label: (double v) => '${v.round()}%',
          value: (SettingsContext c) =>
              _musicPrefs(c).musicLyricsBackdropSaturation * 100,
          onChanged: (SettingsContext c, double v) => _musicPrefs(
            c,
          ).setMusicLyricsBackdropSaturation((v / 10).round() / 10),
        ),
      ],
    ),
    SettingsSection(
      tab: _kTabVisualizer,
      title: t.music_lyrics_section_animation,
      items: <SettingsItem>[
        // 全屏歌词动画（歌词页工具栏「歌词动画」进入；各样式参数在选择面板里调）。
        SettingsSegmentedItem<LyricVisualizerMode>(
          id: 'music.visualizer_mode',
          dropdown: true,
          title: t.music_visualizer_title,
          icon: FushiIcons.animation,
          options: <SettingsSegmentOption<LyricVisualizerMode>>[
            for (final LyricVisualizerMode m in LyricVisualizerMode.values)
              SettingsSegmentOption<LyricVisualizerMode>(
                value: m,
                label: lyricVisualizerEntryOf(m).label(),
              ),
          ],
          selected: (SettingsContext c) =>
              LyricVisualizerMode.fromPref(_musicPrefs(c).musicVisualizerMode),
          onChanged: (SettingsContext c, LyricVisualizerMode value) =>
              _musicPrefs(c).setMusicVisualizerMode(value.prefValue),
          defaultValue: LyricVisualizerMode.defaultMode,
        ),
        SettingsSwitchItem(
          id: 'music.visualizer_random',
          title: t.music_visualizer_random,
          subtitle: t.music_visualizer_random_hint,
          icon: FushiIcons.shuffle,
          defaultValue: false,
          value: (SettingsContext c) => _musicPrefs(c).musicVisualizerRandom,
          onChanged: (SettingsContext c, bool value) =>
              _musicPrefs(c).setMusicVisualizerRandom(value),
        ),
        // AI 主题（AiFeature.musicVisualizerTheme）：AI 模块关着整行不出现。
        SettingsSwitchItem(
          id: 'music.visualizer_ai_theme_auto',
          title: t.music_visualizer_ai_theme_auto,
          subtitle: t.music_visualizer_ai_theme_auto_hint,
          icon: FushiIcons.aiAssistant,
          defaultValue: false,
          // 运行时同一判据：AI 模块关着时 AiFeature 指派投影成空，不发 AI 请求。
          requiresModules: const <ModuleId>[ModuleId.ai],
          value: (SettingsContext c) =>
              _musicPrefs(c).musicVisualizerAiThemeAuto,
          onChanged: (SettingsContext c, bool value) =>
              _musicPrefs(c).setMusicVisualizerAiThemeAuto(value),
        ),
        SettingsSegmentedItem<LyricVisualizerIntensity>(
          id: 'music.visualizer_intensity',
          intensity: true,
          title: t.music_visualizer_intensity,
          subtitle: t.music_visualizer_intensity_hint,
          icon: FushiIcons.animation,
          options: <SettingsSegmentOption<LyricVisualizerIntensity>>[
            SettingsSegmentOption<LyricVisualizerIntensity>(
              value: LyricVisualizerIntensity.calm,
              label: t.music_visualizer_intensity_calm,
            ),
            SettingsSegmentOption<LyricVisualizerIntensity>(
              value: LyricVisualizerIntensity.normal,
              label: t.music_visualizer_intensity_normal,
            ),
            SettingsSegmentOption<LyricVisualizerIntensity>(
              value: LyricVisualizerIntensity.chaotic,
              label: t.music_visualizer_intensity_chaotic,
            ),
          ],
          selected: (SettingsContext c) => LyricVisualizerIntensity.fromPref(
            _musicPrefs(c).musicVisualizerIntensity,
          ),
          onChanged: (SettingsContext c, LyricVisualizerIntensity value) =>
              _musicPrefs(c).setMusicVisualizerIntensity(value.prefValue),
          defaultValue: LyricVisualizerIntensity.defaultIntensity,
        ),
        SettingsSegmentedItem<String>(
          id: 'music.visualizer_background',
          dropdown: true,
          title: t.music_visualizer_background,
          subtitle: t.music_visualizer_background_hint,
          icon: FushiIcons.image,
          options: <SettingsSegmentOption<String>>[
            for (final LyricVisualizerBackgroundEntry b
                in lyricVisualizerBackgrounds)
              SettingsSegmentOption<String>(value: b.id, label: b.label()),
          ],
          selected: (SettingsContext c) => lyricVisualizerBackgroundOf(
            _musicPrefs(c).musicVisualizerBackground,
          ).id,
          onChanged: (SettingsContext c, String value) =>
              _musicPrefs(c).setMusicVisualizerBackground(value),
          defaultValue: lyricVisualizerFluidBackgroundId,
        ),
        SettingsSliderItem(
          id: 'music.visualizer_font_scale',
          title: t.music_visualizer_font_scale,
          icon: FushiIcons.fontSize,
          min: kLyricVisualizerMinFontScale * 100,
          max: kLyricVisualizerMaxFontScale * 100,
          divisions: 25,
          defaultValue: 100,
          titleReadout: true,
          commitOnRelease: true,
          label: (double v) => '${v.round()}%',
          value: (SettingsContext c) =>
              _musicPrefs(c).musicVisualizerFontScale * 100,
          onChanged: (SettingsContext c, double v) =>
              _musicPrefs(c).setMusicVisualizerFontScale((v / 10).round() / 10),
        ),
        SettingsActionItem(
          id: 'music.visualizer_models',
          title: t.music_visualizer_models_title,
          subtitle: t.music_visualizer_models_hint,
          icon: FushiIcons.download,
          cli: const SettingsCliAction.unsupported('模型下载 / 删除只在界面里做（带下载进度与确认）'),
          onTap: (SettingsContext c) =>
              showMusicAnalysisModelsDialog(c.context),
        ),
      ],
    ),
    SettingsSection(
      tab: _kTabVisualizer,
      title: t.music_lyrics_section_subtitles,
      items: <SettingsItem>[
        // 全局字幕偏好（folia subtitleContentMode / hideTranslationSubtitle / subtitleFontScale /
        // subtitleTheme）：共享底部字幕与自己排译文的样式（静止 / 莫奈 / 时计）都读。
        SettingsSwitchItem(
          id: 'music.visualizer_subtitle_hide',
          title: t.music_visualizer_subtitle_hide,
          subtitle: t.music_visualizer_subtitle_hide_hint,
          icon: FushiIcons.subtitlesOff,
          defaultValue: false,
          value: (SettingsContext c) =>
              _musicPrefs(c).musicVisualizerSubtitleHide,
          onChanged: (SettingsContext c, bool value) =>
              _musicPrefs(c).setMusicVisualizerSubtitleHide(value),
        ),
        SettingsSegmentedItem<LyricVisualizerSubtitleContent>(
          id: 'music.visualizer_subtitle_content',
          dropdown: true,
          title: t.music_visualizer_subtitle_content,
          subtitle: t.music_visualizer_subtitle_content_hint,
          icon: FushiIcons.subtitles,
          visibleParentId: 'music.visualizer_subtitle_hide',
          visible: (SettingsContext c) =>
              !_musicPrefs(c).musicVisualizerSubtitleHide,
          options: <SettingsSegmentOption<LyricVisualizerSubtitleContent>>[
            SettingsSegmentOption<LyricVisualizerSubtitleContent>(
              value: LyricVisualizerSubtitleContent.translation,
              label: t.music_visualizer_subtitle_content_translation,
            ),
            SettingsSegmentOption<LyricVisualizerSubtitleContent>(
              value: LyricVisualizerSubtitleContent.romanization,
              label: t.music_visualizer_subtitle_content_romanization,
            ),
            SettingsSegmentOption<LyricVisualizerSubtitleContent>(
              value: LyricVisualizerSubtitleContent.both,
              label: t.music_visualizer_subtitle_content_both,
            ),
            SettingsSegmentOption<LyricVisualizerSubtitleContent>(
              value: LyricVisualizerSubtitleContent.none,
              label: t.music_visualizer_subtitle_content_none,
            ),
          ],
          selected: (SettingsContext c) =>
              LyricVisualizerSubtitleContent.fromPref(
                _musicPrefs(c).musicVisualizerSubtitleContent,
              ),
          onChanged:
              (SettingsContext c, LyricVisualizerSubtitleContent value) =>
                  _musicPrefs(
                    c,
                  ).setMusicVisualizerSubtitleContent(value.prefValue),
          defaultValue: LyricVisualizerSubtitleContent.defaultContent,
        ),
        SettingsSliderItem(
          id: 'music.visualizer_subtitle_font_scale',
          title: t.music_visualizer_subtitle_font_scale,
          icon: FushiIcons.textFields,
          visibleParentId: 'music.visualizer_subtitle_hide',
          visible: (SettingsContext c) =>
              !_musicPrefs(c).musicVisualizerSubtitleHide,
          min: kLyricVisualizerMinFontScale * 100,
          max: kLyricVisualizerMaxFontScale * 100,
          divisions: 25,
          defaultValue: 100,
          titleReadout: true,
          commitOnRelease: true,
          label: (double v) => '${v.round()}%',
          value: (SettingsContext c) =>
              _musicPrefs(c).musicVisualizerSubtitleFontScale * 100,
          onChanged: (SettingsContext c, double v) => _musicPrefs(
            c,
          ).setMusicVisualizerSubtitleFontScale((v / 10).round() / 10),
        ),
        SettingsSegmentedItem<LyricVisualizerSubtitleFont>(
          id: 'music.visualizer_subtitle_font',
          dropdown: true,
          title: t.music_visualizer_subtitle_font,
          icon: FushiIcons.font,
          visibleParentId: 'music.visualizer_subtitle_hide',
          visible: (SettingsContext c) =>
              !_musicPrefs(c).musicVisualizerSubtitleHide,
          options: <SettingsSegmentOption<LyricVisualizerSubtitleFont>>[
            SettingsSegmentOption<LyricVisualizerSubtitleFont>(
              value: LyricVisualizerSubtitleFont.inherit,
              label: t.music_visualizer_subtitle_font_inherit,
            ),
            SettingsSegmentOption<LyricVisualizerSubtitleFont>(
              value: LyricVisualizerSubtitleFont.sans,
              label: t.music_visualizer_subtitle_font_sans,
            ),
            SettingsSegmentOption<LyricVisualizerSubtitleFont>(
              value: LyricVisualizerSubtitleFont.serif,
              label: t.music_visualizer_subtitle_font_serif,
            ),
            SettingsSegmentOption<LyricVisualizerSubtitleFont>(
              value: LyricVisualizerSubtitleFont.mono,
              label: t.music_visualizer_subtitle_font_mono,
            ),
          ],
          selected: (SettingsContext c) => LyricVisualizerSubtitleFont.fromPref(
            _musicPrefs(c).musicVisualizerSubtitleFont,
          ),
          onChanged: (SettingsContext c, LyricVisualizerSubtitleFont value) =>
              _musicPrefs(c).setMusicVisualizerSubtitleFont(value.prefValue),
          defaultValue: LyricVisualizerSubtitleFont.defaultFont,
        ),
      ],
    ),
    SettingsSection(
      tab: _kTabBehavior,
      title: t.music_lyrics_section_sources,
      items: <SettingsItem>[
        SettingsSwitchItem(
          id: 'music.lyrics_online',
          title: t.music_lyrics_online_title,
          subtitle: t.music_lyrics_online_hint,
          icon: FushiIcons.cloud,
          defaultValue: true,
          value: (SettingsContext settingsContext) =>
              _musicPrefs(settingsContext).musicLyricsOnline,
          onChanged: (SettingsContext settingsContext, bool value) async {
            await _musicPrefs(settingsContext).setMusicLyricsOnline(value);
          },
        ),
        SettingsNavigationItem(
          id: 'music.lyrics_providers',
          title: t.music_lyrics_providers_title,
          subtitle: t.music_lyrics_providers_hint,
          icon: FushiIcons.lyrics,
          showIcon: true,
          // 能「用」插件歌词就要能启停 / 排序（iOS 经互联中继用 host 的歌词插件，查歌词也
          // 走 isMusicPluginSourcesUsable）；安装入口与拖放只在本机能跑插件时出现。
          visible: (_) => isMusicPluginSourcesUsable,
          child: () => SettingsDestination(
            id: SettingsDestinationId.music,
            title: t.music_lyrics_providers_title,
            icon: FushiIcons.lyrics,
            sections: const <SettingsSection>[],
            // 设置里的歌词来源页同样收 .fushiplug 拖放（BUG-4712）。
            body: (SettingsContext c) => isMusicPluginSourcesAvailable
                ? musicPluginUiFeature.required.dropTarget(
                    manager: _music(c).musicPluginManager,
                    child: MusicLyricsProvidersBody(appModel: c.appModel),
                  )
                : MusicLyricsProvidersBody(
                    appModel: c.appModel,
                    canInstall: false,
                  ),
          ),
        ),
      ],
    ),
    SettingsSection(
      tab: _kTabBehavior,
      title: t.music_lyrics_section_behavior,
      items: <SettingsItem>[
        SettingsSwitchItem(
          id: 'music.lyrics_lookup_pause',
          title: t.music_lyrics_lookup_pause_title,
          subtitle: t.settings_music_lyrics_lookup_pause_hint,
          icon: FushiIcons.pause,
          defaultValue: true,
          value: (SettingsContext settingsContext) =>
              _musicPrefs(settingsContext).musicLyricsLookupPause,
          onChanged: (SettingsContext settingsContext, bool value) async {
            await _musicPrefs(settingsContext).setMusicLyricsLookupPause(value);
          },
        ),
        // 卡拉 OK 字幕页里 ASS 的默认显示（P3，设计 §6.3）：自动 = 按 Rust 特效检测。
        SettingsSegmentedItem<MusicAssRenderPreference>(
          id: 'music.karaoke_ass_render',
          dropdown: true,
          title: t.music_karaoke_ass_render_title,
          subtitle: t.music_karaoke_ass_render_hint,
          icon: FushiIcons.lyrics,
          options: <SettingsSegmentOption<MusicAssRenderPreference>>[
            for (final MusicAssRenderPreference p
                in MusicAssRenderPreference.values)
              SettingsSegmentOption<MusicAssRenderPreference>(
                value: p,
                label: switch (p) {
                  MusicAssRenderPreference.auto =>
                    t.music_karaoke_ass_render_auto,
                  MusicAssRenderPreference.original =>
                    t.music_karaoke_overlay_original,
                  MusicAssRenderPreference.structured =>
                    t.music_karaoke_overlay_structured,
                },
              ),
          ],
          selected: (SettingsContext c) => _musicPrefs(c).musicKaraokeAssRender,
          onChanged: (SettingsContext c, MusicAssRenderPreference value) =>
              _musicPrefs(c).setMusicKaraokeAssRender(value),
          defaultValue: MusicAssRenderPreference.auto,
        ),
      ],
    ),
  ],
);

/// 快捷面板投影：本页里 id 在 [ids] 中的行，按 [ids] 的顺序排成一个无题分组；行对象就是
/// 本页声明的那一份（标题、取值、写入、可见性都不另写）。
List<SettingsItem> musicLyricsQuickItems(List<String> ids) {
  final Map<String, SettingsItem> byId = <String, SettingsItem>{
    for (final SettingsSection s in buildMusicLyricsDestination().sections)
      for (final SettingsItem item in s.items) item.id: item,
  };
  return <SettingsItem>[
    for (final String id in ids)
      if (byId[id] case final SettingsItem item) item,
  ];
}

/// 快捷面板投影：本页某个页签的全部分组（全屏动画里的面板用「全屏动画」页签）。
List<SettingsSection> musicLyricsTabSections(String tabId) =>
    buildMusicLyricsDestination().tabPage(tabId).sections;

/// 背景四选一落到存量两键：MV = 打开 MV 背景；流体 = 关 MV，样式若是静态铺图（经典 /
/// 图片）就回到出厂默认的流体样式（删行，不把默认值钉成手选）；封面 = 关 MV + 经典样式；
/// 图片 = 关 MV + 图片样式，还没有自选图时先让用户选一张（取消就不切）。
Future<void> _setBackdropKind(
  SettingsContext c,
  MusicLyricsBackdropKind kind,
) async {
  final MusicPreferences prefs = _musicPrefs(c);
  switch (kind) {
    case MusicLyricsBackdropKind.mv:
      await prefs.setMusicLyricsMvBackdrop(true);
      // 打开时补一轮后台匹配（只对没对过的）。
      unawaited(_music(c).musicVideoAutoMatch.schedule());
    case MusicLyricsBackdropKind.fluid:
      await prefs.setMusicLyricsMvBackdrop(false);
      if (MusicLyricsBackdropStyle.fromPref(
        prefs.musicLyricsBackdropStyle,
      ).isStill) {
        await prefs.clearMusicLyricsBackdropStyle();
      }
    case MusicLyricsBackdropKind.cover:
      await prefs.setMusicLyricsMvBackdrop(false);
      await prefs.setMusicLyricsBackdropStyle(
        MusicLyricsBackdropStyle.classic.prefValue,
      );
    case MusicLyricsBackdropKind.image:
      final MusicLyricsBackdropImageStore store =
          await MusicLyricsBackdropImageStore.open();
      if (store.image.value == null && !await _pickBackdropImage(c, store)) {
        return;
      }
      await _useBackdropImage(prefs);
  }
}

/// 背景切到「图片」：关 MV + 图片样式。
Future<void> _useBackdropImage(MusicPreferences prefs) async {
  await prefs.setMusicLyricsMvBackdrop(false);
  await prefs.setMusicLyricsBackdropStyle(
    MusicLyricsBackdropStyle.image.prefValue,
  );
}

/// 让用户选一张图片存进自选背景图库；取消（或选的不是图片）返回 false。
Future<bool> _pickBackdropImage(
  SettingsContext c,
  MusicLyricsBackdropImageStore store,
) async {
  if (!c.context.mounted) return false;
  final String? path = await pickSystemFilePath(
    context: c.context,
    allowedExtensions: kMusicLyricsBackdropImageExtensions,
  );
  if (path == null) return false;
  await store.import(path);
  return true;
}

/// 移除自选背景图；背景正选着「图片」时回到出厂默认样式（删行）。
Future<void> _removeBackdropImage(
  MusicPreferences prefs,
  MusicLyricsBackdropImageStore store,
) async {
  await store.clear();
  if (MusicLyricsBackdropStyle.fromPref(prefs.musicLyricsBackdropStyle) ==
      MusicLyricsBackdropStyle.image) {
    await prefs.clearMusicLyricsBackdropStyle();
  }
}

enum _BackdropImageAction { replace, remove }

/// 「背景图片」行：没有图就选一张；有图先问更换还是移除。选好后背景切到「图片」。
Future<void> _editBackdropImage(SettingsContext c) async {
  final MusicPreferences prefs = _musicPrefs(c);
  final MusicLyricsBackdropImageStore store =
      await MusicLyricsBackdropImageStore.open();
  if (store.image.value != null) {
    if (!c.context.mounted) return;
    final _BackdropImageAction? action =
        await showFushiChoiceDialog<_BackdropImageAction>(
          context: c.context,
          title: t.music_lyrics_backdrop_image_title,
          options: <FushiChoiceOption<_BackdropImageAction>>[
            FushiChoiceOption<_BackdropImageAction>(
              value: _BackdropImageAction.replace,
              label: t.music_lyrics_backdrop_image_replace,
              icon: FushiIcons.image,
            ),
            FushiChoiceOption<_BackdropImageAction>(
              value: _BackdropImageAction.remove,
              label: t.music_lyrics_backdrop_image_remove,
              icon: FushiIcons.delete,
            ),
          ],
        );
    if (action == null) return;
    if (action == _BackdropImageAction.remove) {
      await _removeBackdropImage(prefs, store);
      c.refresh();
      return;
    }
  }
  if (!c.context.mounted) return;
  if (!await _pickBackdropImage(c, store)) return;
  await _useBackdropImage(prefs);
  c.refresh();
}

/// 控制通道上的「背景图片」：`path` = 换成这张图并切到图片背景；不给 = 移除。
Future<Object?> _runBackdropImageCli(
  SettingsContext c,
  Map<String, String> args,
) async {
  final MusicPreferences prefs = _musicPrefs(c);
  final MusicLyricsBackdropImageStore store =
      await MusicLyricsBackdropImageStore.open();
  final String? path = args['path'];
  if (path == null || path.isEmpty) {
    await _removeBackdropImage(prefs, store);
    return <String, Object?>{'image': null};
  }
  if (!File(path).existsSync()) {
    throw ArgumentError.value(path, 'path', 'file not found');
  }
  await store.import(path);
  await _useBackdropImage(prefs);
  return <String, Object?>{'image': store.image.value};
}

/// 流体样式的显示名（设置页下拉）。
String musicLyricsBackdropStyleLabel(MusicLyricsBackdropStyle style) =>
    switch (style) {
      MusicLyricsBackdropStyle.pixi => t.music_lyrics_backdrop_style_pixi,
      MusicLyricsBackdropStyle.meshGradient =>
        t.music_lyrics_backdrop_style_mesh,
      MusicLyricsBackdropStyle.classic => t.music_lyrics_backdrop_style_classic,
      MusicLyricsBackdropStyle.image => t.music_lyrics_backdrop_kind_image,
    };
