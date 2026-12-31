import 'dart:convert';

import 'package:fushi_audio/fushi_audio.dart' show kDefaultReadingIdleTimeout;
import 'package:fushi/src/controls/control_layout_cli.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/text_leads_page_stop.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart';
import 'package:fushi/src/pages/implementations/highlight_style_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/reader/continuous_chapter_turn_resistance.dart';
import 'package:fushi/src/reader/page_turn_animation.dart';
import 'package:fushi/src/reader/reader_chrome_floating.dart'
    show
        kDefaultAutoHideChromeMillis,
        readerBarsFloatOverText,
        readerToolbarsFloating;
import 'package:fushi/src/reader/reader_control_layout.dart';
import 'package:fushi/src/reader/reader_control_layout_editor.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_status_bar_actions.dart';
import 'package:fushi/src/reader/reader_status_bar_layout.dart';
import 'package:fushi/src/reader/reader_status_bar_layout_editor.dart';
import 'package:fushi/src/reader/reader_tap_zones.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_labels.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/reader/reader_vertical_quote_font.dart';
import 'package:fushi/src/reader/vertical_glyph_features.dart';
import 'package:fushi/src/settings/settings_actions.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_page_reset.dart'
    show settingsSectionModifiedSummary;
import 'package:fushi/src/stats/reader_study_clock_start_mode.dart';
import 'package:fushi/src/utils/adaptive/fushi_fold_posture.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/volume_key_channel.dart';
import 'package:material_ui/material_ui.dart';

bool _isVertical(SettingsContext c) =>
    c.readerSource.readerWritingMode.startsWith('vertical');

/// 「直角引号」只在会真的注入引号字体的平台显示（见 [ReaderVerticalQuoteFont.supported]）。
bool _cornerQuotesApply(SettingsContext c) =>
    _isVertical(c) && ReaderVerticalQuoteFont.supported();

/// 「竖排比例字距」只在会真的下发 vpal 的平台显示（Linux 上不发，见 [VerticalGlyphFeatures]）。
bool _vpalApplies(SettingsContext c) =>
    _isVertical(c) && VerticalGlyphFeatures.supportsProportional();

// 「单双页」只在翻页(paginated)模式生效：CSS multicol 列模型只存在于
// _paginatedLayoutCss，连续(continuous)滚动与 VN 模式恒单页（resolveReaderSpreadLayout）。
// 故非翻页模式下把该项隐藏，避免用户改了没反应、误判「功能坏了」。
bool _isPaginated(SettingsContext c) =>
    c.readerSource.readerViewMode == ReaderViewMode.paginated;

// 「中缝折痕」只在本次排版实际一屏两页时有效果（与正文 CSS 同一判据
// resolveReaderSpreadLayout）。「自动」看窗口尺寸与折叠状态，所以把当前窗口算进去
// （读 MediaQuery，姿态 / 尺寸变化时宿主重建）。
bool _pageCreaseApplies(SettingsContext c) {
  final ReaderFushiSource source = c.readerSource;
  return resolveReaderSpreadLayout(
    preference: source.readerPageSpread,
    viewMode: source.readerViewMode,
    writingMode: source.readerWritingMode,
    hasFoldSpine: FushiFoldState.of(c.context).hasSpine,
    window: MediaQuery.sizeOf(c.context),
  ).isDouble;
}

bool _isContinuous(SettingsContext c) =>
    c.readerSource.readerViewMode == ReaderViewMode.continuous;

bool _isVisualNovel(SettingsContext c) =>
    c.readerSource.readerViewMode == ReaderViewMode.vn;

bool _isVisualNovelSentenceMode(SettingsContext c) =>
    _isVisualNovel(c) &&
    c.readerSource.readerVisualNovelScreenMode == 'sentences';

SettingsDestination buildReadingDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.reading,
    title: t.settings_destination_reading,
    summary: t.settings_reading_summary,
    // 图标与底栏「书架」同一真值（homeNavItemFor），不在设置里另写一份；
    // 此前与漫画分类同用 auto_stories，两条分类撞图标、又都对不上底栏。
    icon: homeNavItemFor(HomeTab.books).icon,
    sections: <SettingsSection>[
      // 翻页 / 滚动、排版方向与振假名：决定「怎么呈现」的几个选择，放最前。
      SettingsSection(
        id: 'reading.section.mode',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.reading_section_mode,
        items: <SettingsItem>[
          SettingsSegmentedItem<ReaderViewMode>(
            id: 'reading_display.view_mode',
            title: t.reader_view_mode_label,
            icon: FushiIcons.readerMode,
            controlBelow: true,
            defaultValue: ReaderViewMode.paginated,
            // TODO-725：翻页/滚动从「外观」迁到「布局与显示」组（用户最直指的
            // 「滚动/翻页应放进布局与显示」）。仅改展示分类/排序，onChanged 不变。
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 0),
            options: <SettingsSegmentOption<ReaderViewMode>>[
              SettingsSegmentOption<ReaderViewMode>(
                value: ReaderViewMode.paginated,
                label: t.reader_paginated,
                tooltip: t.reader_paginated,
              ),
              SettingsSegmentOption<ReaderViewMode>(
                value: ReaderViewMode.continuous,
                label: t.reader_scroll,
                tooltip: t.reader_scroll,
              ),
              SettingsSegmentOption<ReaderViewMode>(
                value: ReaderViewMode.vn,
                label: t.reader_vn,
                tooltip: t.reader_vn,
              ),
            ],
            selected: (SettingsContext c) => c.readerSource.readerViewMode,
            onChanged: (SettingsContext c, ReaderViewMode v) async {
              // Persist the structural mode before asking the live reader to
              // reload.  The setter is asynchronous; firing the reload first
              // lets the WebView rebuild with the previous mode (especially
              // visible on iOS where the old vertical paged shell remains on
              // screen), and the later persistence callback only reapplies CSS.
              await c.readerSource.setReaderViewMode(v);
              notifyReaderLayoutChanged(c);
            },
          ),
          // 反馈 sYPkmtitOM「跟随原书」：开着时打开的书自带的排版 / 翻页方向
          // （EPUB page-progression-direction / primary-writing-mode）优先于下面两项；
          // 书没声明的项照旧用下面的设置。
          SettingsSwitchItem(
            id: 'reading_display.follow_book_layout',
            title: t.reader_book_layout_follow,
            subtitle: t.reader_book_layout_follow_subtitle,
            icon: FushiIcons.link,
            defaultValue: ReaderSettings.defaultFollowBookLayout,
            // order 只要求 layout 组连续不撞号；侧板里的实际位置由
            // reader_settings_ia.dart 的 itemIds 决定（紧挨排版方向之前）。
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 29),
            value: (SettingsContext c) => c.readerSource.readerFollowBookLayout,
            onChanged: (SettingsContext c, bool v) async {
              await c.readerSource.setReaderFollowBookLayout(v);
              notifyReaderLayoutChanged(c);
            },
          ),
          SettingsSegmentedItem<String>(
            id: 'reading_display.writing_mode',
            title: t.reader_writing_direction,
            icon: FushiIcons.textVertical,
            controlBelow: true,
            defaultValue: 'vertical-rl',
            // 当前书正按「跟随原书」决定排版方向时，这一项此刻不生效：置灰并说明。
            enabled: (SettingsContext c) =>
                !c.readerSource.readerWritingModeFromBook,
            subtitleBuilder: (SettingsContext c) =>
                c.readerSource.readerWritingModeFromBook
                ? t.reader_book_layout_from_book
                : null,
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 5),
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: 'horizontal-tb',
                label: t.reader_horizontal,
                tooltip: t.reader_horizontal,
              ),
              SettingsSegmentOption<String>(
                value: 'vertical-rl',
                label: t.reader_vertical,
                tooltip: t.reader_vertical,
              ),
            ],
            selected: (SettingsContext c) => c.readerSource.readerWritingMode,
            onChanged: (SettingsContext c, String v) async {
              await c.readerSource.setReaderWritingMode(v);
              notifyReaderLayoutChanged(c);
            },
          ),
          SettingsSegmentedItem<String>(
            id: 'reading_display.vert_text_orient',
            title: t.reader_vert_text_orient,
            icon: FushiIcons.textHorizontal,
            controlBelow: true,
            defaultValue: 'mixed',
            visible: _isVertical,
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 15),
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: 'mixed',
                label: t.reader_orient_mixed,
                tooltip: t.reader_orient_mixed,
              ),
              SettingsSegmentOption<String>(
                value: 'upright',
                label: t.reader_orient_upright,
                tooltip: t.reader_orient_upright,
              ),
            ],
            selected: (SettingsContext c) =>
                c.readerSource.readerVerticalTextOrientation,
            onChanged: (SettingsContext c, String v) {
              c.readerSource.setReaderVerticalTextOrientation(v);
              notifyReaderSettingsChanged(c);
            },
          ),
          SettingsSegmentedItem<String>(
            id: 'reading_display.furigana_mode',
            title: t.reader_furigana_mode,
            subtitle: t.settings_reading_furigana_mode_hint,
            icon: FushiIcons.language,
            controlBelow: true,
            defaultValue: 'off',
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 14),
            // 四态：Off / Toggle / Hidden（对齐 Hoshi Reader iOS）+ Dimmed
            // （2026-09-12 用户追加的「显示但淡」）。
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: 'off',
                label: t.reader_furigana_off,
                tooltip: t.reader_furigana_off,
              ),
              SettingsSegmentOption<String>(
                value: 'toggle',
                label: t.reader_furigana_toggle,
                tooltip: t.reader_furigana_toggle,
              ),
              SettingsSegmentOption<String>(
                value: 'hidden',
                label: t.reader_furigana_hidden,
                tooltip: t.reader_furigana_hidden,
              ),
              SettingsSegmentOption<String>(
                value: 'dimmed',
                label: t.reader_furigana_dimmed,
                tooltip: t.reader_furigana_dimmed,
              ),
            ],
            selected: (SettingsContext c) => c.readerSource.readerFuriganaMode,
            onChanged: (SettingsContext c, String v) {
              c.readerSource.setReaderFuriganaMode(v);
              notifyReaderSettingsChanged(c);
            },
          ),
        ],
      ),
      _readingPagesSection(),
      // VN 模式专属设置，仅 VN 模式出现。
      SettingsSection(
        id: 'reading.section.visual_novel',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_reading_section_visual_novel,
        visible: _isVisualNovel,
        items: <SettingsItem>[
          SettingsSliderItem(
            id: 'reading_vn.reveal_speed',
            title: t.reader_vn_reveal_speed,
            icon: FushiIcons.animation,
            min: 0,
            max: 120,
            divisions: 24,
            step: 5,
            defaultValue: 45,
            titleReadout: true,
            commitOnRelease: true,
            visible: _isVisualNovel,
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 23),
            value: (SettingsContext c) =>
                c.readerSource.readerVisualNovelRevealSpeed.toDouble(),
            label: (double v) =>
                v.round() == 0 ? t.reader_vn_reveal_instant : '${v.round()}/s',
            onChanged: (SettingsContext c, double v) async {
              await c.readerSource.setReaderVisualNovelRevealSpeed(v.round());
              notifyReaderLayoutChanged(c);
            },
          ),
          SettingsSegmentedItem<String>(
            id: 'reading_vn.screen_mode',
            title: t.reader_vn_screen_mode,
            icon: FushiIcons.viewAgenda,
            controlBelow: true,
            defaultValue: 'block',
            visible: _isVisualNovel,
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 24),
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: 'block',
                label: t.reader_vn_screen_block,
                tooltip: t.reader_vn_screen_block,
              ),
              SettingsSegmentOption<String>(
                value: 'sentences',
                label: t.reader_vn_screen_sentences,
                tooltip: t.reader_vn_screen_sentences,
              ),
            ],
            selected: (SettingsContext c) =>
                c.readerSource.readerVisualNovelScreenMode,
            onChanged: (SettingsContext c, String v) async {
              await c.readerSource.setReaderVisualNovelScreenMode(v);
              notifyReaderLayoutChanged(c);
            },
          ),
          SettingsStepperItem(
            id: 'reading_vn.sentences_per_screen',
            title: t.reader_vn_sentences_per_screen,
            icon: FushiIcons.numberedList,
            visible: _isVisualNovelSentenceMode,
            min: 1,
            max: 12,
            step: 1,
            defaultValue: 1,
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 25),
            value: (SettingsContext c) =>
                c.readerSource.readerVisualNovelSentencesPerScreen.toDouble(),
            format: (double v) => '${v.round()}',
            onChanged: (SettingsContext c, double v) async {
              await c.readerSource.setReaderVisualNovelSentencesPerScreen(
                v.round(),
              );
              notifyReaderLayoutChanged(c);
            },
          ),
          SettingsSwitchItem(
            id: 'reading_vn.preserve_dialogue',
            title: t.reader_vn_preserve_dialogue,
            icon: FushiIcons.quote,
            defaultValue: false,
            visible: _isVisualNovelSentenceMode,
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 26),
            value: (SettingsContext c) =>
                c.readerSource.readerVisualNovelPreserveDialogue,
            onChanged: (SettingsContext c, bool v) async {
              await c.readerSource.setReaderVisualNovelPreserveDialogue(v);
              notifyReaderLayoutChanged(c);
            },
          ),
          SettingsSwitchItem(
            id: 'reading_vn.click_advance',
            title: t.reader_vn_click_advance,
            icon: FushiIcons.touch,
            defaultValue: false,
            visible: _isVisualNovel,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 20,
            ),
            value: (SettingsContext c) =>
                c.readerSource.readerVisualNovelClickAdvance,
            onChanged: (SettingsContext c, bool v) async {
              await c.readerSource.setReaderVisualNovelClickAdvance(v);
              notifyReaderLayoutChanged(c);
            },
          ),
          SettingsSwitchItem(
            id: 'reading_vn.merge_spoken_sentence',
            title: t.reader_vn_merge_spoken_sentence,
            icon: FushiIcons.audio,
            defaultValue: false,
            visible: _isVisualNovel,
            reader: const ReaderPlacement(
              group: ReaderGroup.audiobook,
              order: 0,
            ),
            value: (SettingsContext c) =>
                c.readerSource.readerVisualNovelMergeSpokenSentence,
            onChanged: (SettingsContext c, bool v) async {
              await c.readerSource.setReaderVisualNovelMergeSpokenSentence(v);
              notifyReaderLayoutChanged(c);
            },
          ),
          // 「跟随音频」开着时由谁领读：音频领读（文字跟着翻）/ 文字领读（音频停在本屏
          // 末句、翻屏续播）。只有 VN 有逐屏上报，其它模式不显示。选文字领读时顺带打开
          // 「合并跨屏朗读句」，保证每屏都结束在句末。
          SettingsSegmentedItem<String>(
            id: 'listening.page_end_audio',
            title: t.audiobook_page_end_title,
            subtitle: t.audiobook_page_end_hint,
            icon: FushiIcons.link,
            controlBelow: true,
            visible: _isVisualNovel,
            reader: const ReaderPlacement(
              group: ReaderGroup.audiobook,
              order: 1,
            ),
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: kAudiobookLinkDirectionAudio,
                label: t.audiobook_page_end_keep_playing,
                tooltip: t.audiobook_page_end_keep_playing,
              ),
              SettingsSegmentOption<String>(
                value: kAudiobookLinkDirectionText,
                label: t.audiobook_page_end_pause,
                tooltip: t.audiobook_page_end_pause,
              ),
            ],
            selected: (SettingsContext c) =>
                c.readerSource.audiobookLinkDirection,
            onChanged: (SettingsContext c, String v) async {
              await c.readerSource.setAudiobookLinkDirection(v);
              if (v == kAudiobookLinkDirectionText &&
                  !c.readerSource.readerVisualNovelMergeSpokenSentence) {
                await c.readerSource.setReaderVisualNovelMergeSpokenSentence(
                  true,
                );
                notifyReaderLayoutChanged(c);
                return;
              }
              notifyReaderSettingsChanged(c);
            },
            defaultValue: kAudiobookLinkDirectionAudio,
          ),
        ],
      ),
      SettingsSection(
        id: 'reading.section.typography',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_reading_section_typography,
        items: <SettingsItem>[
          // 正文字体切换：复用全 app 唯一的字体库（[CustomFontsPage]，导入 / 下载 /
          // 用途勾选 / 排序都在那里），以「正文」作用域打开——新加的字体默认挂到
          // 小说正文，副标题显示当前正文字体链。字体库落库后自己触发
          // `onSettingsChangedLive` 热替换正文 CSS，回来再刷一次面板副标题。
          SettingsNavigationItem(
            id: 'reading_display.body_font',
            title: t.reader_body_font,
            subtitleBuilder: (SettingsContext c) => readerBodyFontSummary(
              ReaderFushiSource.readerSettings?.customFonts ??
                  const <Map<String, dynamic>>[],
            ),
            icon: FushiIcons.font,
            // order 接在 layout 组末尾（组内 order 须连续无洞、无撞号，见
            // reader_settings_reorg_guard_test）；侧板里的位置由 IA 表决定。
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 27),
            onTap: (SettingsContext c) async {
              await pushSettingsPage(
                c,
                (_) => const CustomFontsPage(target: FontTarget.body),
              );
              notifyReaderSettingsChanged(c);
            },
          ),
          SettingsStepperItem(
            id: 'reading_display.font_size',
            title: t.reader_font_size,
            icon: FushiIcons.fontSize,
            min: 8,
            // 64 was a conservative UI cap, not a technical one (TODO-299):
            // `font-size: ${settings.fontSize}px` 直接喂 CSS，ruby 用相对
            // `0.45em`、column-gap/padding-bottom 也只是按字号加几像素，
            // 字号再大 WebView/分页都按渲染高度重新换行，没有上限依赖。
            // 抬到 128 给低视力/大屏用户留足空间（128px 已是任何屏上的超大字）。
            max: 128,
            step: 1,
            defaultValue: ReaderSettings.defaultFontSize,
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 1),
            value: (SettingsContext c) => c.readerSource.readerFontSize,
            format: (double v) => '${v.round()}',
            onChanged: (SettingsContext c, double v) {
              c.readerSource.setReaderFontSize(v);
              notifyReaderSettingsChanged(c);
            },
          ),
          // 正文字重。纯 CSS 键（只改 body 的 `font-weight`，不动几何），故走
          // notifyReaderSettingsChanged 的活样式热替换，不需要重排章节。
          // 400 = CSS `normal` 是默认值，落到生成器是「不发声明」= 书自带样式原样。
          SettingsStepperItem(
            id: 'reading_display.font_weight',
            title: t.reader_font_weight,
            icon: FushiIcons.bold,
            min: 100,
            max: 900,
            step: 100,
            defaultValue: 400,
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 2),
            value: (SettingsContext c) => c.readerSource.readerFontWeight,
            format: (double v) => '${v.round()}',
            onChanged: (SettingsContext c, double v) {
              c.readerSource.setReaderFontWeight(v);
              notifyReaderSettingsChanged(c);
            },
          ),
          SettingsStepperItem(
            id: 'reading_display.line_height',
            title: t.reader_line_height,
            icon: FushiIcons.lineSpacing,
            min: 1,
            max: 3,
            step: 0.1,
            defaultValue: 1.65,
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 3),
            value: (SettingsContext c) => c.readerSource.readerLineHeight,
            format: (double v) => v.toStringAsFixed(2),
            onChanged: (SettingsContext c, double v) {
              c.readerSource.setReaderLineHeight(
                (v * 100).roundToDouble() / 100,
              );
              notifyReaderSettingsChanged(c);
            },
          ),
          SettingsStepperItem(
            id: 'reading_display.text_indentation',
            title: t.reader_text_indentation,
            icon: FushiIcons.indent,
            min: 0,
            max: 10,
            step: 1,
            defaultValue: 0,
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 4),
            value: (SettingsContext c) => c.readerSource.readerTextIndentation,
            format: (double v) => '${v.round()}',
            onChanged: (SettingsContext c, double v) {
              c.readerSource.setReaderTextIndentation(v);
              notifyReaderSettingsChanged(c);
            },
          ),
          // TODO-861①（移植 Hoshi `ebf5423`）：段落间距（em）。纯 CSS，走 live
          // re-inject（notifyReaderSettingsChanged）。范围 0..3 step 0.1，对齐 iOS。
          SettingsStepperItem(
            id: 'reading_display.paragraph_spacing',
            title: t.reader_paragraph_spacing,
            icon: FushiIcons.lineSpacing,
            min: 0,
            max: 3,
            step: 0.1,
            defaultValue: 0,
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 20),
            value: (SettingsContext c) => c.readerSource.readerParagraphSpacing,
            format: (double v) => '${v.toStringAsFixed(1)}em',
            onChanged: (SettingsContext c, double v) {
              c.readerSource.setReaderParagraphSpacing(
                (v * 10).roundToDouble() / 10,
              );
              notifyReaderSettingsChanged(c);
            },
          ),
          SettingsSwitchItem(
            id: 'reading_display.text_justify',
            title: t.reader_text_justify,
            subtitle: t.settings_reading_text_justify_hint,
            icon: FushiIcons.alignJustify,
            defaultValue: false,
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 16),
            value: (SettingsContext c) =>
                c.readerSource.readerEnableTextJustification,
            onChanged: (SettingsContext c, bool value) {
              c.readerSource.setReaderEnableTextJustification(value);
              notifyReaderSettingsChanged(c);
            },
          ),
          // 高亮样式：收藏 / 查词 / 有声书当前句 / 搜索四类高亮各自的笔触样式 + 粗细 / 浓度 / 抖动 /
          // 盖住振假名 / 落笔动画，子页带实时预览。子页写偏好经
          // ReaderFushiSource.setHighlightStrokeConfig 触发正文样式热替换。
          SettingsNavigationItem(
            id: 'reading_display.highlight_style',
            title: t.reader_highlight_title,
            subtitleBuilder: (SettingsContext c) =>
                highlightStyleSummary(c.readerSource),
            icon: kHighlightStyleIcon,
            reader: const ReaderPlacement(group: ReaderGroup.layout, order: 28),
            onTap: (SettingsContext c) async {
              await pushSettingsPage(
                c,
                (_) => HighlightStylePage(
                  source: c.readerSource,
                  initiallyVertical: c.readerSource.readerWritingMode
                      .startsWith('vertical'),
                  lineHeight: c.readerSource.readerLineHeight,
                ),
              );
              notifyReaderSettingsChanged(c);
            },
          ),
        ],
      ),
      _readingMarginsSection(),
      // 翻页与手势：输入方式、动画、章节衔接，以及三个翻页方向反转开关（并在末尾，反转的对象
      // 就是前面这些输入）。
      SettingsSection(
        id: 'reading.section.page_turn_input',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_section_page_turn_input,
        items: <SettingsItem>[
          // indZkg2A0I：点击翻页区域模板。三种 view mode 都生效（滚动 = 滚一屏、
          // VN = 上一屏 / 下一屏），只作用于没点到文字的点击——点词查词优先。
          // 消费端在点击时现读 ReaderFushiSource，不需要重注脚本。
          SettingsSegmentedItem<ReaderTapZoneLayout>(
            id: 'reading_controls.tap_zone_layout',
            title: t.reader_tap_zone_layout,
            icon: FushiIcons.touch,
            defaultValue: ReaderSettings.defaultTapZoneLayout,
            subtitleBuilder: (SettingsContext c) =>
                switch (c.readerSource.tapZoneLayout) {
                  ReaderTapZoneLayout.disabled =>
                    t.reader_tap_zone_layout_disabled_description,
                  ReaderTapZoneLayout.leftRight =>
                    t.reader_tap_zone_layout_left_right_description,
                  ReaderTapZoneLayout.allForward =>
                    t.reader_tap_zone_layout_all_forward_description,
                  ReaderTapZoneLayout.topBottom =>
                    t.reader_tap_zone_layout_top_bottom_description,
                },
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 25,
            ),
            options: <SettingsSegmentOption<ReaderTapZoneLayout>>[
              SettingsSegmentOption<ReaderTapZoneLayout>(
                value: ReaderTapZoneLayout.disabled,
                label: t.reader_tap_zone_layout_disabled,
              ),
              SettingsSegmentOption<ReaderTapZoneLayout>(
                value: ReaderTapZoneLayout.leftRight,
                label: t.reader_tap_zone_layout_left_right,
              ),
              SettingsSegmentOption<ReaderTapZoneLayout>(
                value: ReaderTapZoneLayout.allForward,
                label: t.reader_tap_zone_layout_all_forward,
              ),
              SettingsSegmentOption<ReaderTapZoneLayout>(
                value: ReaderTapZoneLayout.topBottom,
                label: t.reader_tap_zone_layout_top_bottom,
              ),
            ],
            selected: (SettingsContext c) => c.readerSource.tapZoneLayout,
            onChanged: (SettingsContext c, ReaderTapZoneLayout value) async {
              await c.readerSource.setTapZoneLayout(value);
              notifyReaderSettingsChanged(c);
            },
          ),
          // BUG-2563：这条 slider 的值以前是**阈值倍数**（越大越迟钝），与标题
          // 「滑动翻页灵敏度」正好相反，且没有 titleReadout（上面的滚轮间隔有），
          // 用户既看不到数值、也无从发现「想更灵敏要往左拖」。语义已在 ReaderSettings
          // 侧翻正（值即灵敏度，越大越灵敏），这里只需跟上新的取值域并把读数打开。
          SettingsSliderItem(
            id: 'reading_controls.swipe_page_turn_sensitivity',
            titleReadout: true,
            title: t.swipe_page_turn_sensitivity,
            icon: FushiIcons.swipe,
            min: ReaderSettings.minSwipePageTurnSensitivity,
            max: ReaderSettings.maxSwipePageTurnSensitivity,
            divisions: 25,
            defaultValue: ReaderSettings.defaultSwipePageTurnSensitivity,
            // 拖动只跟手预览、松手提交一次：逐 tick 写穿会每帧写库 + 推正文
            // WebView 重注样式 / 重建阅读器页，Android 上压着平台视图拖动掉帧。
            commitOnRelease: true,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 9,
            ),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.swipePageTurnSensitivity,
            label: (double value) => value.toStringAsFixed(1),
            onChanged: (SettingsContext settingsContext, double value) async {
              await settingsContext.readerSource.setSwipePageTurnSensitivity(
                value,
              );
              notifyReaderSettingsChanged(settingsContext);
            },
          ),
          SettingsSliderItem(
            id: 'reading_controls.wheel_page_turn_interval',
            titleReadout: true,
            title: t.wheel_page_turn_interval,
            // 滚动模式的滚轮是无极滚动、不翻页（install.js 的 CONTINUOUS_WHEEL_SCROLL 段），
            // 「翻页间隔」在那里无从谈起；分页与 VN 仍按它限速。
            visible: (SettingsContext c) => !_isContinuous(c),
            icon: FushiIcons.mouse,
            min: 150,
            max: 1000,
            divisions: 17,
            defaultValue: 450,
            // 拖动只跟手预览、松手提交一次：逐 tick 写穿会每帧写库 + 推正文
            // WebView 重注样式 / 重建阅读器页，Android 上压着平台视图拖动掉帧。
            commitOnRelease: true,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 8,
            ),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.wheelPageTurnInterval.toDouble(),
            label: (double value) => value.round().toString(),
            onChanged: (SettingsContext settingsContext, double value) async {
              await settingsContext.readerSource.setWheelPageTurnInterval(
                value.round(),
              );
              notifyReaderSettingsChanged(settingsContext);
            },
          ),
          SettingsSwitchItem(
            id: 'reading_controls.volume_page_turning',
            title: t.volume_button_page_turning,
            // VolumeKeyChannel 仅 Android 实现，桌面隐藏此项（TODO-1155）。
            visible: (_) => hostPlatform.isAndroid,
            icon: FushiIcons.volumeUp,
            defaultValue: true,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 1,
            ),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.volumePageTurningEnabled,
            onChanged: (SettingsContext settingsContext, bool value) {
              settingsContext.readerSource.toggleVolumePageTurningEnabled();
              VolumeKeyChannel.instance.setInterceptEnabled(
                settingsContext.readerSource.volumePageTurningEnabled,
              );
              notifyReaderSettingsChanged(settingsContext);
            },
          ),
          // 翻页动画（View Transitions 快照翻页，见 assets/reader_engine/part_page_turn.js）。只在
          // 翻页模式生效：滚动 / VN 模式下置灰并说明原因（不隐藏——让用户知道有这项、
          // 切回翻页模式就能用）。改值走 notifyReaderSettingsChanged → updateLive 热下发。
          SettingsSegmentedItem<PageTurnAnimation>(
            id: 'reading_controls.page_turn_animation',
            title: t.page_turn_animation,
            icon: FushiIcons.animation,
            enabled: _isPaginated,
            subtitleBuilder: (SettingsContext c) =>
                _isPaginated(c) ? null : t.page_turn_animation_paginated_only,
            defaultValue: ReaderSettings.defaultPageTurnAnimation,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 22,
            ),
            options: <SettingsSegmentOption<PageTurnAnimation>>[
              SettingsSegmentOption<PageTurnAnimation>(
                value: PageTurnAnimation.none,
                label: t.page_turn_animation_none,
              ),
              SettingsSegmentOption<PageTurnAnimation>(
                value: PageTurnAnimation.slide,
                label: t.page_turn_animation_slide,
              ),
              SettingsSegmentOption<PageTurnAnimation>(
                value: PageTurnAnimation.cover,
                label: t.page_turn_animation_cover,
              ),
              SettingsSegmentOption<PageTurnAnimation>(
                value: PageTurnAnimation.fade,
                label: t.page_turn_animation_fade,
              ),
              SettingsSegmentOption<PageTurnAnimation>(
                value: PageTurnAnimation.curl,
                label: t.page_turn_animation_curl,
              ),
            ],
            selected: (SettingsContext c) => c.readerSource.pageTurnAnimation,
            onChanged: (SettingsContext c, PageTurnAnimation value) async {
              await c.readerSource.setPageTurnAnimation(value);
              notifyReaderSettingsChanged(c);
            },
          ),
          SettingsSegmentedItem<PageTurnAnimationSpeed>(
            id: 'reading_controls.page_turn_animation_speed',
            title: t.page_turn_animation_speed,
            icon: FushiIcons.speed,
            enabled: _isPaginated,
            subtitleBuilder: (SettingsContext c) =>
                _isPaginated(c) ? null : t.page_turn_animation_paginated_only,
            defaultValue: ReaderSettings.defaultPageTurnAnimationSpeed,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 23,
            ),
            options: <SettingsSegmentOption<PageTurnAnimationSpeed>>[
              SettingsSegmentOption<PageTurnAnimationSpeed>(
                value: PageTurnAnimationSpeed.fast,
                label: t.page_turn_animation_speed_fast,
              ),
              SettingsSegmentOption<PageTurnAnimationSpeed>(
                value: PageTurnAnimationSpeed.normal,
                label: t.page_turn_animation_speed_normal,
              ),
              SettingsSegmentOption<PageTurnAnimationSpeed>(
                value: PageTurnAnimationSpeed.slow,
                label: t.page_turn_animation_speed_slow,
              ),
            ],
            selected: (SettingsContext c) =>
                c.readerSource.pageTurnAnimationSpeed,
            onChanged: (SettingsContext c, PageTurnAnimationSpeed value) async {
              await c.readerSource.setPageTurnAnimationSpeed(value);
              notifyReaderSettingsChanged(c);
            },
          ),
          // 跟手只对有位移的效果（平移 / 覆盖）有意义；淡入淡出 / 无也置灰。
          SettingsSwitchItem(
            id: 'reading_controls.page_turn_follow_drag',
            title: t.page_turn_follow_drag,
            icon: FushiIcons.swipe,
            enabled: (SettingsContext c) =>
                _isPaginated(c) &&
                c.readerSource.pageTurnAnimation.isDirectional,
            subtitleBuilder: (SettingsContext c) => _isPaginated(c)
                ? t.page_turn_follow_drag_description
                : t.page_turn_animation_paginated_only,
            defaultValue: ReaderSettings.defaultPageTurnFollowDrag,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 24,
            ),
            value: (SettingsContext c) => c.readerSource.pageTurnFollowDrag,
            onChanged: (SettingsContext c, bool value) async {
              await c.readerSource.setPageTurnFollowDrag(value);
              notifyReaderSettingsChanged(c);
            },
          ),
          // 反馈 R7k887yaJI：滚动模式拉过章首 / 章末切章的阻尼。只在滚动模式有意义
          // （翻页 / VN 没有「拉过边界」这回事），其它模式不显示。改值经
          // notifyReaderSettingsChanged → updateLive 热下发，不重载正文。
          SettingsSegmentedItem<ContinuousChapterTurnResistance>(
            id: 'reading_controls.continuous_chapter_turn_resistance',
            title: t.reader_continuous_turn_resistance,
            subtitle: t.reader_continuous_turn_resistance_description,
            icon: FushiIcons.swipe,
            visible: _isContinuous,
            defaultValue: ContinuousChapterTurnResistance.standard,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 16,
            ),
            options: <SettingsSegmentOption<ContinuousChapterTurnResistance>>[
              SettingsSegmentOption<ContinuousChapterTurnResistance>(
                value: ContinuousChapterTurnResistance.low,
                label: t.reader_continuous_turn_resistance_low,
              ),
              SettingsSegmentOption<ContinuousChapterTurnResistance>(
                value: ContinuousChapterTurnResistance.standard,
                label: t.reader_continuous_turn_resistance_standard,
              ),
              SettingsSegmentOption<ContinuousChapterTurnResistance>(
                value: ContinuousChapterTurnResistance.high,
                label: t.reader_continuous_turn_resistance_high,
              ),
            ],
            selected: (SettingsContext c) =>
                c.readerSource.continuousChapterTurnResistance,
            onChanged:
                (
                  SettingsContext c,
                  ContinuousChapterTurnResistance value,
                ) async {
                  await c.readerSource.setContinuousChapterTurnResistance(
                    value,
                  );
                  notifyReaderSettingsChanged(c);
                },
          ),
          // 反馈 R7k887yaJI ③：滚动模式章节无缝衔接（默认关）。前后章挂在同一文档里一起
          // 滚动；改值要重建文档（挂 / 卸邻章），走 notifyReaderLayoutChanged 整章重载。
          SettingsSwitchItem(
            id: 'reading_controls.continuous_seamless_chapters',
            title: t.reader_continuous_seamless_chapters,
            subtitle: t.reader_continuous_seamless_chapters_description,
            icon: FushiIcons.link,
            defaultValue: false,
            visible: _isContinuous,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 17,
            ),
            value: (SettingsContext c) =>
                c.readerSource.continuousSeamlessChapters,
            onChanged: (SettingsContext c, bool v) async {
              await c.readerSource.setContinuousSeamlessChapters(v);
              notifyReaderLayoutChanged(c);
            },
          ),
          SettingsSwitchItem(
            // GitHub #3088：这个开关管的是「单击正文查词」（关掉后单击正文与点空白
            // 同语义，查词只剩长按选词 / Shift），旧标题「点击时高亮文本」让人找不到它。
            // 持久化 key `highlight_on_tap` 与条目 id 冻结不改。
            id: 'reading_controls.highlight_on_tap',
            title: t.reader_tap_lookup_enabled,
            subtitle: t.reader_tap_lookup_description,
            icon: FushiIcons.touch,
            defaultValue: true,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 0,
            ),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.highlightOnTap,
            onChanged: (SettingsContext settingsContext, bool value) {
              settingsContext.readerSource.toggleHighlightOnTap();
              notifyReaderSettingsChanged(settingsContext);
            },
          ),
          SettingsSwitchItem(
            id: 'reading_controls.invert_volume_buttons',
            title: t.invert_volume_buttons,
            visibleParentId: 'reading_controls.volume_page_turning',
            visible: (SettingsContext c) =>
                hostPlatform.isAndroid &&
                c.readerSource.volumePageTurningEnabled,
            icon: FushiIcons.swapVert,
            defaultValue: false,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 2,
            ),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.volumePageTurningInverted,
            onChanged: (SettingsContext settingsContext, bool value) {
              settingsContext.readerSource.toggleVolumePageTurningInverted();
              notifyReaderSettingsChanged(settingsContext);
            },
          ),
          SettingsSwitchItem(
            id: 'reading_controls.invert_swipe_direction',
            title: t.invert_swipe_direction,
            icon: FushiIcons.swipe,
            defaultValue: true,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 3,
            ),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.invertSwipeDirection,
            onChanged: (SettingsContext settingsContext, bool value) {
              settingsContext.readerSource.toggleInvertSwipeDirection();
              notifyReaderSettingsChanged(settingsContext);
            },
          ),
          // TODO-120: 反转键盘方向键翻页方向（仅键盘方向键，与滑动反转独立）。
          SettingsSwitchItem(
            id: 'reading_controls.reverse_arrow_page_turn',
            title: t.reverse_arrow_page_turn,
            icon: FushiIcons.swap,
            defaultValue: false,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 4,
            ),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.reverseArrowPageTurn,
            onChanged: (SettingsContext settingsContext, bool value) {
              settingsContext.readerSource.toggleReverseArrowPageTurn();
              notifyReaderSettingsChanged(settingsContext);
            },
          ),
        ],
      ),
      _readingToolbarSection(),
      _readingChromeSection(),
      _readingAdvancedTypographySection(),
    ],
  );
}

// 分页与跨页：单双页 / 中缝折痕作用于一章内的文字分栏；跨页模式 / 方向作用于整页插图章节的配对，
// 两者互相独立，所以放在一起、各自说明。
SettingsSection _readingPagesSection() => SettingsSection(
  id: 'reading.section.pages',
  presentation: SettingsSectionPresentation.collapsed,
  title: t.settings_reading_section_pages,
  summaryBuilder: (SettingsContext c) =>
      settingsSectionModifiedSummary(_readingPagesSection(), c),
  items: <SettingsItem>[
    // 「单双页」：同一章内的文字排成一栏还是两栏，仅翻页模式生效（_isPaginated
    // 门控）。id / 持久化 key（page_columns）/ ReaderPlacement 沿用旧「每页列数」。
    SettingsSegmentedItem<ReaderPageSpread>(
      id: 'reading_display.page_columns',
      title: t.reader_page_spread,
      subtitle: t.reader_page_spread_subtitle,
      icon: FushiIcons.viewColumn,
      visible: _isPaginated,
      controlBelow: true,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 8),
      defaultValue: ReaderPageSpread.auto,
      options: <SettingsSegmentOption<ReaderPageSpread>>[
        SettingsSegmentOption<ReaderPageSpread>(
          value: ReaderPageSpread.auto,
          label: t.reader_page_spread_auto,
        ),
        SettingsSegmentOption<ReaderPageSpread>(
          value: ReaderPageSpread.single,
          label: t.reader_page_spread_single,
        ),
        SettingsSegmentOption<ReaderPageSpread>(
          value: ReaderPageSpread.double,
          label: t.reader_page_spread_double,
        ),
      ],
      selected: (SettingsContext c) => c.readerSource.readerPageSpread,
      onChanged: (SettingsContext c, ReaderPageSpread v) async {
        await c.readerSource.setReaderPageSpread(v);
        notifyReaderLayoutChanged(c);
      },
    ),
    // 中缝折痕：一屏两页（单双页 = 双页，或「自动」解析成双页）时在两页
    // 之间画书脊阴影。纯 CSS，热下发不重排。只在真能生效时露出（_pageCreaseApplies）。
    SettingsSwitchItem(
      id: 'reading_display.page_crease',
      title: t.reader_page_crease,
      subtitle: t.reader_page_crease_subtitle,
      icon: FushiIcons.books,
      defaultValue: false,
      visible: _pageCreaseApplies,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 9),
      value: (SettingsContext c) => c.readerSource.readerPageCrease,
      onChanged: (SettingsContext c, bool v) async {
        await c.readerSource.setReaderPageCrease(v);
        notifyReaderSettingsChanged(c);
      },
    ),
    SettingsSegmentedItem<String>(
      id: 'reading_display.spread_mode',
      title: t.spread_mode,
      subtitle: t.settings_reading_spread_mode_hint,
      icon: FushiIcons.books,
      controlBelow: true,
      defaultValue: 'off',
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 6),
      options: <SettingsSegmentOption<String>>[
        SettingsSegmentOption<String>(
          value: 'off',
          label: t.spread_off,
          tooltip: t.spread_off,
        ),
        SettingsSegmentOption<String>(
          value: 'on',
          label: t.spread_on,
          tooltip: t.spread_on,
        ),
        SettingsSegmentOption<String>(
          value: 'auto',
          label: t.spread_auto,
          tooltip: t.spread_auto,
        ),
      ],
      selected: (SettingsContext c) => c.readerSource.readerSpreadMode,
      onChanged: (SettingsContext c, String v) async {
        await c.readerSource.setReaderSpreadMode(v);
        notifyReaderLayoutChanged(c);
      },
    ),
    SettingsSegmentedItem<String>(
      id: 'reading_display.spread_direction',
      title: t.spread_direction,
      icon: FushiIcons.swap,
      controlBelow: true,
      defaultValue: 'rtl',
      visibleParentId: 'reading_display.spread_mode',
      visible: (SettingsContext c) => c.readerSource.readerSpreadMode != 'off',
      enabled: (SettingsContext c) =>
          !c.readerSource.readerSpreadDirectionFromBook,
      subtitleBuilder: (SettingsContext c) =>
          c.readerSource.readerSpreadDirectionFromBook
          ? t.reader_book_layout_from_book
          : null,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 7),
      // label 用本地化全称（从右到左/从左到右），不再用只有排版从业者
      // 认识的 RTL/LTR 缩写；分段条过宽时设置行按
      // [settingsSegmentedPlacement] 自己换形态（独占一行，再放不下收成
      // 菜单）。
      options: <SettingsSegmentOption<String>>[
        SettingsSegmentOption<String>(
          value: 'rtl',
          label: t.spread_direction_rtl,
          tooltip: t.spread_direction_rtl,
        ),
        SettingsSegmentOption<String>(
          value: 'ltr',
          label: t.spread_direction_ltr,
          tooltip: t.spread_direction_ltr,
        ),
      ],
      selected: (SettingsContext c) => c.readerSource.readerSpreadDirection,
      onChanged: (SettingsContext c, String v) async {
        await c.readerSource.setReaderSpreadDirection(v);
        notifyReaderLayoutChanged(c);
      },
    ),
  ],
);

// 页边距单独成组：四个值都是百分比（左右 = vw / 上下 = vh），与字体排版是两类调整。
SettingsSection _readingMarginsSection() => SettingsSection(
  id: 'reading.section.margins',
  presentation: SettingsSectionPresentation.collapsed,
  title: t.settings_reading_section_margins,
  summaryBuilder: (SettingsContext c) =>
      settingsSectionModifiedSummary(_readingMarginsSection(), c),
  items: <SettingsItem>[
    // TODO-362（PR#3 响应式页边距）：四个边距都是百分比（左右 = vw / 上下 = vh），
    // 默认左右各 2%、上下 0%。范围 0~50%，禁止负值（负值与百分比语义冲突，且
    // CSS padding 不接受负值）。格式带 `%` 提示用户这是百分比。
    SettingsStepperItem(
      id: 'reading_display.margin_top',
      title: t.margin_top,
      icon: FushiIcons.borderTop,
      min: 0,
      max: 50,
      step: 1,
      defaultValue: ReaderSettings.defaultMarginTopPercent,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 10),
      value: (SettingsContext c) => c.readerSource.readerMarginTop,
      format: (double v) => '${v.round()}%',
      onChanged: (SettingsContext c, double v) {
        c.readerSource.setReaderMarginTop(v);
        notifyReaderSettingsChanged(c);
      },
    ),
    SettingsStepperItem(
      id: 'reading_display.margin_bottom',
      title: t.margin_bottom,
      icon: FushiIcons.borderBottom,
      min: 0,
      max: 50,
      step: 1,
      defaultValue: ReaderSettings.defaultMarginBottomPercent,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 11),
      value: (SettingsContext c) => c.readerSource.readerMarginBottom,
      format: (double v) => '${v.round()}%',
      onChanged: (SettingsContext c, double v) {
        c.readerSource.setReaderMarginBottom(v);
        notifyReaderSettingsChanged(c);
      },
    ),
    SettingsStepperItem(
      id: 'reading_display.margin_left',
      title: t.margin_left,
      icon: FushiIcons.borderLeft,
      min: 0,
      max: 50,
      step: 1,
      defaultValue: ReaderSettings.defaultMarginLeftPercent,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 12),
      value: (SettingsContext c) => c.readerSource.readerMarginLeft,
      format: (double v) => '${v.round()}%',
      onChanged: (SettingsContext c, double v) {
        c.readerSource.setReaderMarginLeft(v);
        notifyReaderSettingsChanged(c);
      },
    ),
    SettingsStepperItem(
      id: 'reading_display.margin_right',
      title: t.margin_right,
      icon: FushiIcons.borderRight,
      min: 0,
      max: 50,
      step: 1,
      defaultValue: ReaderSettings.defaultMarginRightPercent,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 13),
      value: (SettingsContext c) => c.readerSource.readerMarginRight,
      format: (double v) => '${v.round()}%',
      onChanged: (SettingsContext c, double v) {
        c.readerSource.setReaderMarginRight(v);
        notifyReaderSettingsChanged(c);
      },
    ),
  ],
);

/// 阅读器工具栏样式（悬浮 / 贴边）。
String _readerToolbarStyle(SettingsContext c) =>
    c.ref.read(preferencesRepositoryProvider).readerToolbarStyle;

/// 控制栏浮在正文上（[readerBarsFloatOverText]）时才起作用的行的显隐判据。
bool _readerBarsFloatOverText(SettingsContext c) => readerBarsFloatOverText(
  toolbarStyle: _readerToolbarStyle(c),
  floatOverText: c.readerSource.tapEmptyToHideChrome,
);

// 工具栏：样式、显隐行为与按钮布局；「恢复默认」动作行紧跟布局编辑器。
SettingsSection _readingToolbarSection() => SettingsSection(
  id: 'reading.section.toolbar',
  presentation: SettingsSectionPresentation.collapsed,
  title: t.settings_reading_section_toolbar,
  summaryBuilder: (SettingsContext c) =>
      settingsSectionModifiedSummary(_readingToolbarSection(), c),
  items: <SettingsItem>[
    // 工具栏样式（2026-10，M3 Expressive toolbars）：悬浮（默认，胶囊浮在正文
    // 上、随点击显隐、正文满屏）/ 贴边（整宽实体条，给依赖旧形态的用户）。
    // 两种样式的预留高不同 → 走重锚通道。
    SettingsSegmentedItem<String>(
      id: 'reading_controls.toolbar_style',
      title: t.reader_toolbar_style_title,
      subtitle: t.reader_toolbar_style_hint,
      icon: FushiIcons.viewAgenda,
      defaultValue: 'floating',
      reader: const ReaderPlacement(group: ReaderGroup.behavior, order: 11),
      options: <SettingsSegmentOption<String>>[
        SettingsSegmentOption<String>(
          value: 'floating',
          label: t.reader_toolbar_style_floating,
          icon: FushiIcons.pictureInPicture,
        ),
        SettingsSegmentOption<String>(
          value: 'docked',
          label: t.reader_toolbar_style_docked,
          icon: FushiIcons.webAsset,
        ),
      ],
      selected: _readerToolbarStyle,
      onChanged: (SettingsContext c, String value) async {
        await c.appModel.prefsRepo.setReaderToolbarStyle(value);
        notifyReaderChromeReanchored(c);
      },
    ),
    // TODO-975 决策#2：顶部进度悬浮开关（点击唤出 + 自动收起 + 不占正文位置）。
    // 仅当进度本身开启时显示。切换改变预留高 → 走重锚通道。
    // TODO-1029：「悬浮控制栏」开关（原「点击空白处隐藏控制栏」）紧挨「悬浮阅读
    // 进度」分到一起——两个悬浮类开关相邻。持久化 key（tap_empty_hide_chrome）、
    // 运行时行为（TODO-975 决策#3：同时把底栏切到悬浮模式）不变，仅改显示名 +
    // 面板/设置页位置（order 11→18，紧随 top_progress_floating=17）。
    SettingsSwitchItem(
      id: 'reading_controls.tap_empty_hide_chrome',
      title: t.tap_empty_hide_chrome,
      subtitle: t.settings_reading_floating_chrome_hint,
      icon: FushiIcons.fullscreen,
      defaultValue: true,
      // 贴边栏恒占位置（[readerBarsFloatOverText]），这一行只对悬浮样式有意义。
      visibleParentId: 'reading_controls.toolbar_style',
      visible: (SettingsContext c) =>
          readerToolbarsFloating(_readerToolbarStyle(c)),
      reader: const ReaderPlacement(group: ReaderGroup.behavior, order: 18),
      value: (SettingsContext settingsContext) =>
          settingsContext.readerSource.tapEmptyToHideChrome,
      onChanged: (SettingsContext settingsContext, bool value) {
        settingsContext.readerSource.toggleTapEmptyToHideChrome();
        // TODO-975 决策#3：此开关现同时把底栏切到悬浮模式，改变底栏预留高 →
        // 走重锚通道（连续模式滚动保位）。
        notifyReaderChromeReanchored(settingsContext);
      },
    ),
    // TODO-975 决策#1：悬浮 chrome 唤出后自动收起的时长（秒，顶部/底栏共用）。
    // 仅当存在任一悬浮 chrome（顶部进度悬浮 或 点空白隐藏=底栏悬浮）时显示。
    // 纯时长不改预留高 → 走 settings 刷新即可，无需重锚。
    SettingsSliderItem(
      id: 'reading_controls.auto_hide_chrome_duration',
      titleReadout: true,
      title: t.reader_auto_hide_chrome_duration,
      icon: FushiIcons.timer,
      min: 1,
      max: 10,
      divisions: 9,
      defaultValue: kDefaultAutoHideChromeMillis / 1000.0,
      visibleParentId: 'reading_controls.tap_empty_hide_chrome',
      visible: _readerBarsFloatOverText,
      // 拖动只跟手预览、松手提交一次：逐 tick 写穿会每帧写库 + 推正文
      // WebView 重注样式 / 重建阅读器页，Android 上压着平台视图拖动掉帧。
      commitOnRelease: true,
      reader: const ReaderPlacement(group: ReaderGroup.behavior, order: 19),
      value: (SettingsContext settingsContext) =>
          settingsContext.readerSource.autoHideChromeMillis / 1000.0,
      label: (double value) => '${value.round()}s',
      onChanged: (SettingsContext settingsContext, double value) {
        settingsContext.readerSource.setAutoHideChromeMillis(
          (value * 1000).round(),
        );
        notifyReaderChromeChanged(settingsContext);
      },
    ),
    SettingsSwitchItem(
      id: 'reading_controls.status_footer_persistent',
      title: t.reader_status_persistent,
      subtitle: t.reader_status_persistent_subtitle,
      icon: FushiIcons.pin,
      defaultValue: true,
      visibleParentId: 'reading_controls.tap_empty_hide_chrome',
      visible: _readerBarsFloatOverText,
      reader: const ReaderPlacement(group: ReaderGroup.behavior, order: 29),
      value: (SettingsContext c) => c.readerSource.statusFooterPersistent,
      onChanged: (SettingsContext c, bool value) {
        c.readerSource.toggleStatusFooterPersistent();
        notifyReaderChromeReanchored(c);
      },
    ),
    // 关掉顶栏和底栏，由应用内悬浮球接管（返回 / 设置 / 开回栏固定在球上）。
    // 偏好只在应用内悬浮球开着时生效（readerToolbarsHidden），所以拨开时球若
    // 关着就一并打开（setHideReaderToolbars）；球后来被关掉则栏自动回来，
    // 副标题说明原因。改变栏的占位 → 走重锚通道。
    SettingsSwitchItem(
      id: 'reading_controls.hide_toolbars',
      title: t.reader_toolbars_hide,
      icon: FushiIcons.webAssetOff,
      defaultValue: false,
      subtitleBuilder: (SettingsContext c) =>
          c.readerSource.hideToolbars && !c.appModel.prefsRepo.floatingBallInApp
          ? t.reader_toolbars_hide_ball_off
          : t.reader_toolbars_hide_subtitle,
      reader: const ReaderPlacement(group: ReaderGroup.behavior, order: 21),
      value: (SettingsContext c) => c.readerSource.hideToolbars,
      onChanged: (SettingsContext c, bool value) async {
        await setHideReaderToolbars(c.appModel, value);
        notifyReaderChromeReanchored(c);
      },
    ),
    // 纯位置镜像（左右手布局偏好，与翻页方向无关），跟工具栏放一起。
    SettingsSwitchItem(
      id: 'reading_display.reverse_reader_bottom_bar',
      title: t.reverse_reader_bottom_bar,
      subtitle: t.settings_reading_reverse_bottom_bar_hint,
      icon: FushiIcons.swap,
      defaultValue: false,
      reader: const ReaderPlacement(
        group: ReaderGroup.behavior,
        // order 13：behavior 组内已用 0-9/11/12（10 在 listening），取末位
        // 空号，避免与 volume_page_turning_speed(6)/keep_screen_awake(7) 撞号。
        order: 13,
      ),
      value: (SettingsContext c) => c.appModel.prefsRepo.reverseReaderBottomBar,
      onChanged: (SettingsContext c, bool value) {
        c.appModel.prefsRepo.toggleReverseReaderBottomBar();
        notifyReaderChromeChanged(c);
      },
    ),
    // 工具栏按钮布局编辑器已收进独立子页（反馈 JONk4qmF8V：自定义布局集中管理，
    // 「设置 › 外观 › 自定义布局」链到同一子页）。编辑器 item 本身保留
    // ReaderPlacement，阅读器快捷面板照旧直接出现编辑器。
    SettingsNavigationItem(
      id: 'reading_controls.open_toolbar_layout',
      title: t.reader_control_editor_title,
      subtitle: t.settings_custom_layouts_reader_toolbar_hint,
      icon: FushiIcons.dashboardCustomize,
      child: buildReaderToolbarLayoutDestination,
    ),
  ],
);

// 读数与屏幕：阅读时屏幕上显示哪些读数、是否常亮。
SettingsSection _readingChromeSection() => SettingsSection(
  id: 'reading.section.chrome',
  presentation: SettingsSectionPresentation.collapsed,
  title: t.settings_reading_section_display,
  summaryBuilder: (SettingsContext c) =>
      settingsSectionModifiedSummary(_readingChromeSection(), c),
  items: <SettingsItem>[
    SettingsSwitchItem(
      id: 'reading_controls.show_top_progress_bar',
      title: t.show_top_progress_bar,
      icon: FushiIcons.dataUsage,
      defaultValue: true,
      reader: const ReaderPlacement(group: ReaderGroup.behavior, order: 12),
      value: (SettingsContext settingsContext) =>
          settingsContext.readerSource.showTopProgressBar,
      onChanged: (SettingsContext settingsContext, bool value) {
        settingsContext.readerSource.toggleShowTopProgressBar();
        // TODO-975 需求 A：开/关顶部进度改变了喂 WebView 的预留高（关进度回收
        // 18px），走重锚通道保住连续模式滚动位置。
        notifyReaderChromeReanchored(settingsContext);
      },
    ),
    // 常驻页眉 / 页脚（反馈 JONk4qmF8V）：左中右槽位拖放，内容默认全空。
    SettingsNavigationItem(
      id: 'reading_controls.open_status_bar',
      title: t.reader_status_bar_title,
      subtitle: t.reader_status_bar_subtitle,
      icon: FushiIcons.viewAgenda,
      child: buildReaderStatusBarDestination,
    ),
    // 读数胶囊（底部右下角）的各段开关 + 常驻开关。开关段数会改变读数是否整条
    // 不画（四段都关时回收预留），常驻会改变悬浮态预留 → 都走重锚通道。
    SettingsSwitchItem(
      id: 'reading_controls.show_reading_timer',
      title: t.reader_timer_show,
      icon: FushiIcons.timer,
      defaultValue: true,
      reader: const ReaderPlacement(group: ReaderGroup.behavior, order: 26),
      value: (SettingsContext c) => c.readerSource.showReadingTimer,
      onChanged: (SettingsContext c, bool value) {
        c.readerSource.toggleShowReadingTimer();
        notifyReaderChromeReanchored(c);
      },
    ),
    SettingsSwitchItem(
      id: 'reading_controls.show_session_chars',
      title: t.reader_status_show_session_chars,
      icon: FushiIcons.textFields,
      defaultValue: false,
      reader: const ReaderPlacement(group: ReaderGroup.behavior, order: 27),
      value: (SettingsContext c) => c.readerSource.showSessionChars,
      onChanged: (SettingsContext c, bool value) {
        c.readerSource.toggleShowSessionChars();
        notifyReaderChromeReanchored(c);
      },
    ),
    SettingsSwitchItem(
      id: 'reading_controls.show_chars_per_hour',
      title: t.reader_status_show_chars_per_hour,
      icon: FushiIcons.speed,
      defaultValue: false,
      reader: const ReaderPlacement(group: ReaderGroup.behavior, order: 28),
      value: (SettingsContext c) => c.readerSource.showCharsPerHour,
      onChanged: (SettingsContext c, bool value) {
        c.readerSource.toggleShowCharsPerHour();
        notifyReaderChromeReanchored(c);
      },
    ),
    SettingsSwitchItem(
      id: 'reading_controls.keep_screen_awake',
      title: t.keep_screen_awake,
      icon: FushiIcons.lightbulb,
      defaultValue: true,
      reader: const ReaderPlacement(group: ReaderGroup.behavior, order: 7),
      value: (SettingsContext settingsContext) =>
          settingsContext.readerSource.keepScreenAwake,
      onChanged: setKeepScreenAwake,
    ),
  ],
);

// 低频的排版微调与图片处理，默认折叠。
SettingsSection _readingAdvancedTypographySection() => SettingsSection(
  id: 'reading.section.advanced_typography',
  presentation: SettingsSectionPresentation.collapsed,
  title: t.settings_reading_section_advanced,
  summaryBuilder: (SettingsContext c) =>
      settingsSectionModifiedSummary(_readingAdvancedTypographySection(), c),
  items: <SettingsItem>[
    SettingsSwitchItem(
      id: 'reading_display.prioritize_reader_styles',
      title: t.reader_reader_styles,
      subtitle: t.settings_reading_prioritize_book_styles_hint,
      icon: FushiIcons.ankiCard,
      defaultValue: true,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 19),
      value: (SettingsContext c) => c.readerSource.readerPrioritizeReaderStyles,
      onChanged: (SettingsContext c, bool value) async {
        await c.readerSource.setReaderPrioritizeReaderStyles(value);
        notifyReaderLayoutChanged(c);
      },
    ),
    SettingsSwitchItem(
      id: 'reading_display.vert_corner_quotes',
      title: t.reader_vert_corner_quotes,
      subtitle: t.settings_reading_vert_corner_quotes_hint,
      icon: FushiIcons.textVertical,
      defaultValue: true,
      visible: _cornerQuotesApply,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 35),
      value: (SettingsContext c) => c.readerSource.readerVerticalCornerQuotes,
      onChanged: (SettingsContext c, bool value) {
        c.readerSource.setReaderVerticalCornerQuotes(value);
        notifyReaderSettingsChanged(c);
      },
    ),
    SettingsSwitchItem(
      id: 'reading_display.vert_kerning',
      title: t.reader_vert_kerning,
      subtitle: t.settings_reading_vert_kerning_hint,
      icon: FushiIcons.spaceBar,
      defaultValue: false,
      visible: _isVertical,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 17),
      value: (SettingsContext c) =>
          c.readerSource.readerEnableVerticalFontKerning,
      onChanged: (SettingsContext c, bool value) {
        c.readerSource.setReaderEnableVerticalFontKerning(value);
        notifyReaderSettingsChanged(c);
      },
    ),
    SettingsSwitchItem(
      id: 'reading_display.font_vpal',
      title: t.reader_font_vpal,
      subtitle: t.settings_reading_vpal_hint,
      icon: FushiIcons.formatShapes,
      defaultValue: false,
      visible: _vpalApplies,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 18),
      value: (SettingsContext c) => c.readerSource.readerEnableFontVPAL,
      onChanged: (SettingsContext c, bool value) {
        c.readerSource.setReaderEnableFontVPAL(value);
        notifyReaderSettingsChanged(c);
      },
    ),
    // TODO-861④（移植 Hoshi `f286108`）：图片防剧透模糊。加 `blurred` 类需重跑
    // 分页脚本（非纯 CSS），故走结构 reload（notifyReaderLayoutChanged）。
    SettingsSwitchItem(
      id: 'reading_display.blur_images',
      title: t.reader_blur_images,
      subtitle: t.settings_reading_blur_images_hint,
      icon: FushiIcons.blur,
      defaultValue: false,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 21),
      value: (SettingsContext c) => c.readerSource.readerBlurImages,
      onChanged: (SettingsContext c, bool value) async {
        await c.readerSource.setReaderBlurImages(value);
        notifyReaderLayoutChanged(c);
      },
    ),
    // TODO-1128（受限方案 A）：把 0 字符单图 spine 章并入相邻正文章连续显示，
    // 不再各占一页/一条目录。结构性布局键（改虚拟页映射 + 注入章 DOM），故走
    // notifyReaderLayoutChanged（重建 spread map + 重排）。**默认开**
    // （ReaderSettings.mergeImagePages 的 `_get` 真值就是 true）——旧注释写
    // 「默认关」已过期。
    SettingsSwitchItem(
      id: 'reading_display.merge_image_pages',
      title: t.reader_merge_image_pages,
      subtitle: t.reader_merge_image_pages_subtitle,
      icon: FushiIcons.collection,
      defaultValue: true,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 22),
      value: (SettingsContext c) => c.readerSource.readerMergeImagePages,
      onChanged: (SettingsContext c, bool value) async {
        await c.readerSource.setReaderMergeImagePages(value);
        notifyReaderLayoutChanged(c);
      },
    ),
    SettingsSegmentedItem<String>(
      id: 'reading_display.render_engine',
      title: t.reader_render_engine,
      subtitle: t.reader_render_engine_hint,
      icon: FushiIcons.formatShapes,
      defaultValue: 'webview',
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 30),
      options: <SettingsSegmentOption<String>>[
        SettingsSegmentOption<String>(
          value: 'fushi_layout',
          label: t.reader_render_engine_fushi_layout,
        ),
        SettingsSegmentOption<String>(
          value: 'webview',
          label: t.reader_render_engine_webview,
        ),
      ],
      selected: (SettingsContext c) => c.readerSource.readerRenderEngine,
      onChanged: (SettingsContext c, String value) async {
        await c.readerSource.setReaderRenderEngine(value);
        notifyReaderLayoutChanged(c);
      },
    ),
    SettingsSegmentedItem<String>(
      id: 'reading_display.popup_render_engine',
      title: t.reader_popup_render_engine,
      subtitle: t.reader_popup_render_engine_hint,
      icon: FushiIcons.ankiCard,
      defaultValue: 'webview',
      options: <SettingsSegmentOption<String>>[
        SettingsSegmentOption<String>(
          value: 'fushi_layout',
          label: t.reader_render_engine_fushi_layout,
        ),
        SettingsSegmentOption<String>(
          value: 'webview',
          label: t.reader_render_engine_webview,
        ),
      ],
      selected: (SettingsContext c) => c.readerSource.popupRenderEngine,
      onChanged: (SettingsContext c, String value) async {
        await c.readerSource.setPopupRenderEngine(value);
        notifyReaderSettingsChanged(c);
      },
    ),
    SettingsSwitchItem(
      id: 'reading_display.typography_kihon_hanmen',
      title: t.reader_typography_kihon_hanmen,
      subtitle: t.reader_typography_kihon_hanmen_hint,
      icon: FushiIcons.spaceBar,
      defaultValue: true,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 31),
      value: (SettingsContext c) => c.readerSource.readerTypographyKihonHanmen,
      onChanged: (SettingsContext c, bool value) async {
        await c.readerSource.setReaderTypographyKihonHanmen(value);
        notifyReaderLayoutChanged(c);
      },
    ),
    SettingsSwitchItem(
      id: 'reading_display.typography_hanging_punctuation',
      title: t.reader_typography_hanging_punctuation,
      subtitle: t.reader_typography_hanging_punctuation_hint,
      icon: FushiIcons.formatShapes,
      defaultValue: true,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 32),
      value: (SettingsContext c) =>
          c.readerSource.readerTypographyHangingPunctuation,
      onChanged: (SettingsContext c, bool value) async {
        await c.readerSource.setReaderTypographyHangingPunctuation(value);
        notifyReaderLayoutChanged(c);
      },
    ),
    SettingsSwitchItem(
      id: 'reading_display.typography_harmonize_fonts',
      title: t.reader_typography_harmonize_fonts,
      subtitle: t.reader_typography_harmonize_fonts_hint,
      icon: FushiIcons.formatShapes,
      defaultValue: true,
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 33),
      value: (SettingsContext c) =>
          c.readerSource.readerTypographyHarmonizeFonts,
      onChanged: (SettingsContext c, bool value) async {
        await c.readerSource.setReaderTypographyHarmonizeFonts(value);
        notifyReaderLayoutChanged(c);
      },
    ),
    SettingsSegmentedItem<String>(
      id: 'reading_display.typography_punctuation_style',
      title: t.reader_typography_punctuation_style,
      subtitle: t.reader_typography_punctuation_style_hint,
      icon: FushiIcons.spaceBar,
      defaultValue: 'normal',
      reader: const ReaderPlacement(group: ReaderGroup.layout, order: 34),
      options: <SettingsSegmentOption<String>>[
        SettingsSegmentOption<String>(
          value: 'normal',
          label: t.reader_typography_punctuation_normal,
        ),
        SettingsSegmentOption<String>(
          value: 'kaiming',
          label: t.reader_typography_punctuation_kaiming,
        ),
        SettingsSegmentOption<String>(
          value: 'fullwidth',
          label: t.reader_typography_punctuation_fullwidth,
        ),
      ],
      selected: (SettingsContext c) =>
          c.readerSource.readerTypographyPunctuationStyle,
      onChanged: (SettingsContext c, String value) async {
        await c.readerSource.setReaderTypographyPunctuationStyle(value);
        notifyReaderLayoutChanged(c);
      },
    ),
  ],
);

/// 「反转底栏前进后退按钮」：作用于有声书底栏，所以放在「听书 › 播放」。
///
/// 项留在本文件，是因为它按阅读器的 [ReaderPlacement] 出现在阅读器快捷面板、读的是
/// `readerSource` 上的 per-reader 偏好；听书分类通过本函数引用，不复制定义。
SettingsItem buildInvertAudiobookSkipDirectionItem() {
  return SettingsSwitchItem(
    id: 'reading_controls.invert_audiobook_skip_direction',
    title: t.invert_audiobook_skip_direction,
    subtitle: t.settings_listening_invert_skip_hint,
    icon: FushiIcons.swapCircle,
    defaultValue: false,
    reader: const ReaderPlacement(group: ReaderGroup.behavior, order: 5),
    value: (SettingsContext settingsContext) =>
        settingsContext.readerSource.invertAudiobookSkipDirection,
    onChanged: (SettingsContext settingsContext, bool value) {
      settingsContext.readerSource.toggleInvertAudiobookSkipDirection();
      notifyReaderSettingsChanged(settingsContext);
    },
  );
}

/// 学习计时的两项（空闲判定时长、计时开始方式）：小说 / PDF / 漫画 / 视频共用的统计
/// 口径，不只属于阅读，由「通用」分类放进自己的分区。「今日」重置时刻（整点）是三域
/// 共用的统计日界，入口在统计中心页头，不在这里。
///
/// 项留在本文件，是因为 [ReaderStudyClockStartMode] 与阅读器的计时接线在这里。
List<SettingsItem> buildStudyClockItems() {
  return <SettingsItem>[
    SettingsStepperItem(
      id: 'reading.stats_idle_timeout_minutes',
      title: t.reading_stats_idle_timeout,
      subtitle: t.reading_stats_idle_timeout_hint,
      icon: FushiIcons.timerOff,
      min: PreferencesRepository.readingIdleTimeoutMinutesMin.toDouble(),
      max: PreferencesRepository.readingIdleTimeoutMinutesMax.toDouble(),
      step: 1,
      defaultValue: kDefaultReadingIdleTimeout.inMinutes.toDouble(),
      value: (SettingsContext c) =>
          c.appModel.prefsRepo.readingIdleTimeoutMinutes.toDouble(),
      format: (double value) => '${value.round()} min',
      onChanged: (SettingsContext c, double value) async {
        await c.appModel.prefsRepo.setReadingIdleTimeoutMinutes(value.round());
        c.refresh();
      },
    ),
    // 阅读计时开始方式（2026-10-05）：手动 / 打开即开始（默认）/ 翻页后开始。
    // 下次打开书生效；判据见 reader_study_clock_start_mode.dart。
    SettingsSegmentedItem<ReaderStudyClockStartMode>(
      id: 'reading.stats_clock_start_mode',
      title: t.reading_stats_clock_start_mode,
      subtitle: t.reading_stats_clock_start_mode_hint,
      icon: FushiIcons.playCircle,
      controlBelow: true,
      defaultValue: kDefaultReaderStudyClockStartMode,
      options: <SettingsSegmentOption<ReaderStudyClockStartMode>>[
        SettingsSegmentOption<ReaderStudyClockStartMode>(
          value: ReaderStudyClockStartMode.manual,
          label: t.reading_stats_clock_start_manual,
          tooltip: t.reading_stats_clock_start_manual,
        ),
        SettingsSegmentOption<ReaderStudyClockStartMode>(
          value: ReaderStudyClockStartMode.onOpen,
          label: t.reading_stats_clock_start_on_open,
          tooltip: t.reading_stats_clock_start_on_open,
        ),
        SettingsSegmentOption<ReaderStudyClockStartMode>(
          value: ReaderStudyClockStartMode.onPageTurn,
          label: t.reading_stats_clock_start_on_page_turn,
          tooltip: t.reading_stats_clock_start_on_page_turn,
        ),
      ],
      selected: (SettingsContext c) =>
          c.appModel.prefsRepo.readerStudyClockStartMode,
      onChanged: (SettingsContext c, ReaderStudyClockStartMode mode) async {
        await c.appModel.prefsRepo.setReaderStudyClockStartMode(mode);
        c.refresh();
      },
    ),
  ];
}

/// 阅读器按钮布局编辑器（设置页 / 书内设置抽屉共用）：读 appModel 当前布局，改动
/// 立刻写穿偏好；桌面按鼠标手感、其余按触屏。
/// 阅读器顶栏 / 底栏布局恢复出厂（宽窗 + 窄窗两份），并重锚 chrome。设置页
/// 重置按钮与控制通道共用。
/// 「阅读器按钮布局」子页：顶栏 / 底栏 / ⋯ 菜单拖放编辑器 + 重置。从「阅读」页与
/// 「外观 › 自定义布局」两处链入（反馈 JONk4qmF8V 拍板集中管理）。子页共用父分类 id。
SettingsDestination buildReaderToolbarLayoutDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.reading,
    title: t.reader_control_editor_title,
    summary: t.settings_custom_layouts_reader_toolbar_hint,
    icon: FushiIcons.dashboardCustomize,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'reading.section.toolbar_layout',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        items: <SettingsItem>[
          // 阅读器顶栏 / 底栏按钮拖拽编辑器（与视频页 video.player.controls_editor
          // 同一套泛型编辑器，用户 2026-09-13 要求「和视频一样支持可视化调整」）。
          // 写 appModel.setReaderControlLayout → prefsRepo 通知 → 阅读器页重建，
          // 开着的书立即换布局。底栏「空 ↔ 非空」会翻转挤压态的底栏预留高
          // （_bottomChromeReserve），所以走重锚通道重下 chrome insets。
          SettingsCustomItem(
            id: 'reading_controls.controls_editor',
            searchTitle: t.reader_control_editor_title,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 14,
            ),
            cliValue: readerControlLayoutCli,
            builder: buildReaderControlLayoutEditor,
          ),
          SettingsActionItem(
            id: 'reading_controls.reset_control_layout',
            title: t.reader_control_reset_layout,
            icon: FushiIcons.restart,
            reader: const ReaderPlacement(
              group: ReaderGroup.behavior,
              order: 15,
            ),
            // 2026-10 体验优化：重置会丢掉用户自定义的控件排列，先确认
            // （destructive），完成后给一条提示，否则点了看不出有没有生效。
            // CLI：确认改由 --yes 给出。
            cli: SettingsCliAction(
              confirm: true,
              run: (SettingsContext c, Map<String, String> args) async {
                await resetReaderControlLayouts(c);
                return null;
              },
            ),
            onTap: (SettingsContext c) async {
              final bool confirmed = await showSettingsConfirmationDialog(
                c,
                title: t.reader_control_reset_layout,
                body: t.reader_control_layout_reset_confirm,
                destructive: true,
              );
              if (!confirmed) return;
              await resetReaderControlLayouts(c);
              FushiToast.show(msg: t.reader_control_layout_reset_done);
            },
          ),
        ],
      ),
    ],
  );
}

/// 「页眉与页脚」子页（反馈 JONk4qmF8V）：常驻状态栏的左 / 中 / 右槽位拖放编辑器
/// + 清空。默认两条都空；改动立即生效（走重锚通道重下 chrome insets——页眉空 ↔
/// 非空会改变顶部预留，页脚同理）。
SettingsDestination buildReaderStatusBarDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.reading,
    title: t.reader_status_bar_title,
    summary: t.reader_status_bar_subtitle,
    icon: FushiIcons.viewAgenda,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'reading.section.status_bar',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'reading_controls.status_bar_editor',
            searchTitle: t.reader_status_bar_title,
            cliValue: readerStatusBarLayoutCli,
            builder: buildReaderStatusBarLayoutEditor,
          ),
          SettingsActionItem(
            id: 'reading_controls.reset_status_bar',
            title: t.reader_status_bar_reset,
            icon: FushiIcons.restart,
            cli: SettingsCliAction(
              confirm: true,
              run: (SettingsContext c, Map<String, String> args) async {
                await resetReaderStatusBarLayout(c);
                return null;
              },
            ),
            onTap: (SettingsContext c) async {
              final bool confirmed = await showSettingsConfirmationDialog(
                c,
                title: t.reader_status_bar_reset,
                body: t.reader_status_bar_reset_confirm,
                destructive: true,
              );
              if (!confirmed) return;
              await resetReaderStatusBarLayout(c);
              FushiToast.show(msg: t.reader_status_bar_reset_done);
            },
          ),
        ],
      ),
      // 分区手势（拍板「都加上」）：六个分区 × 点按 / 长按，各一行下拉。动作表与
      // 键盘 / 手柄 / 鼠标绑定同一张（[readerStatusBarBindableActions]），默认全空。
      SettingsSection(
        id: 'reading.section.status_bar_actions',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.reader_status_bar_actions_title,
        footer: t.reader_status_bar_actions_hint,
        items: <SettingsItem>[
          for (final ReaderStatusBarSlot zone in ReaderStatusBarActions.zones)
            for (final ReaderStatusBarGesture gesture
                in ReaderStatusBarGesture.values)
              _readerStatusBarActionItem(zone, gesture),
        ],
      ),
    ],
  );
}

/// 一个分区一种手势的动作下拉。值是 [ShortcutAction.key]，空串 = 默认（没绑）。
SettingsSegmentedItem<String> _readerStatusBarActionItem(
  ReaderStatusBarSlot zone,
  ReaderStatusBarGesture gesture,
) {
  return SettingsSegmentedItem<String>(
    id:
        'reading_controls.status_bar_action.'
        '${zone.storageValue}.${gesture.storageValue}',
    title: t.reader_status_bar_zone_gesture(
      zone: readerStatusBarSlotLabel(zone),
      gesture: switch (gesture) {
        ReaderStatusBarGesture.tap => t.reader_status_bar_gesture_tap,
        ReaderStatusBarGesture.longPress =>
          t.reader_status_bar_gesture_long_press,
      },
    ),
    dropdown: true,
    controlBelow: false,
    defaultValue: '',
    options: <SettingsSegmentOption<String>>[
      SettingsSegmentOption<String>(
        value: '',
        label: t.reader_status_bar_action_none,
      ),
      for (final ShortcutAction action in readerStatusBarBindableActions())
        SettingsSegmentOption<String>(value: action.key, label: action.label),
    ],
    selected: (SettingsContext c) =>
        c.readerSource.statusBarActions.actionFor(zone, gesture)?.key ?? '',
    onChanged: (SettingsContext c, String value) async {
      await c.readerSource.setStatusBarActions(
        c.readerSource.statusBarActions.withAction(
          zone,
          gesture,
          value.isEmpty ? null : ShortcutAction.fromKey(value),
        ),
      );
      notifyReaderChromeChanged(c);
    },
  );
}

Future<void> resetReaderStatusBarLayout(SettingsContext c) async {
  await c.readerSource.setStatusBarLayout(ReaderStatusBarLayout.defaults);
  notifyReaderChromeReanchored(c);
  c.refresh();
}

/// 页眉页脚布局在控制通道上的读写：值就是 [ReaderStatusBarLayout.encode] 的 JSON。
final SettingsCliValue readerStatusBarLayoutCli = SettingsCliValue(
  read: (SettingsContext c) => c.readerSource.statusBarLayout.encode(),
  write: (SettingsContext c, String raw) async {
    // 先校验是 JSON（坏载荷 → FormatException → 400），再按宽松解码落盘。
    jsonDecode(raw);
    await c.readerSource.setStatusBarLayout(ReaderStatusBarLayout.decode(raw));
    notifyReaderChromeReanchored(c);
  },
);

Widget buildReaderStatusBarLayoutEditor(SettingsContext context) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          t.reader_status_bar_editor_hint,
          style: controlLayoutEditorHintStyle(context.context),
        ),
      ),
      ReaderStatusBarLayoutEditor(
        layout: context.readerSource.statusBarLayout,
        onLayoutChanged: (ReaderStatusBarLayout layout) async {
          await context.readerSource.setStatusBarLayout(layout);
          notifyReaderChromeReanchored(context);
        },
      ),
    ],
  );
}

Future<void> resetReaderControlLayouts(SettingsContext c) async {
  await c.appModel.prefsRepo.setReaderControlLayout(
    ReaderControlLayout.defaults,
  );
  await c.appModel.prefsRepo.setReaderCompactControlLayout(
    ReaderControlLayout.compactDefaults,
  );
  notifyReaderChromeReanchored(c);
}

/// 阅读器控件布局在控制通道上的读写：`{"wide": <布局 JSON>, "compact": <布局
/// JSON>}`（任一段可省略，省略的不改）。每份布局严格解码（坏输入报错，不会静默
/// 写成出厂布局）。写入与编辑器同一组 setter + 重锚。
final SettingsCliValue readerControlLayoutCli = SettingsCliValue(
  help:
      '{"wide": <布局 JSON，含 slots>, "compact": <布局 JSON>}'
      '（config get 的输出可改后原样写回）',
  read: (SettingsContext c) => jsonEncode(<String, Object?>{
    'wide': jsonDecode(
      c.appModel.readerControlLayoutFor(compact: false).encode(),
    ),
    'compact': jsonDecode(
      c.appModel.readerControlLayoutFor(compact: true).encode(),
    ),
  }),
  write: (SettingsContext c, String raw) async {
    final ({ReaderControlLayout? wide, ReaderControlLayout? compact}) parsed =
        parseReaderControlLayoutCli(raw);
    final ReaderControlLayout? wide = parsed.wide;
    final ReaderControlLayout? compact = parsed.compact;
    if (wide != null) await c.appModel.prefsRepo.setReaderControlLayout(wide);
    if (compact != null) {
      await c.appModel.prefsRepo.setReaderCompactControlLayout(compact);
    }
    notifyReaderChromeReanchored(c);
  },
);

/// [readerControlLayoutCli] 的写法解析（纯函数，便于单测）；无效抛 [FormatException]。
({ReaderControlLayout? wide, ReaderControlLayout? compact})
parseReaderControlLayoutCli(String raw) =>
    parseWideCompactControlLayoutCli<ReaderControlLayout>(
      raw,
      (Object? layout, bool compact) => ReaderControlLayout.decodeStrict(
        layout,
        fallback: compact
            ? ReaderControlLayout.compactDefaults
            : ReaderControlLayout.defaults,
      ),
    );

Widget buildReaderControlLayoutEditor(SettingsContext context) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          t.reader_control_editor_hint,
          style: controlLayoutEditorHintStyle(context.context),
        ),
      ),
      ReaderControlLayoutTargetEditor(
        read: (bool compact) =>
            context.appModel.readerControlLayoutFor(compact: compact),
        write: (bool compact, ReaderControlLayout layout) async {
          if (compact) {
            await context.appModel.prefsRepo.setReaderCompactControlLayout(
              layout,
            );
          } else {
            await context.appModel.prefsRepo.setReaderControlLayout(layout);
          }
          notifyReaderChromeReanchored(context);
        },
        floating: readerToolbarsFloating(_readerToolbarStyle(context)),
        isTouchControls: !isDesktopPlatform,
      ),
    ],
  );
}

/// 「正文字体」行的副标题：正文字体链里各字体的显示名（按回退顺序，「 › 」连接）；
/// 空链 = 书籍自带 / 系统字体。
String readerBodyFontSummary(List<Map<String, dynamic>> fonts) {
  final List<String> names = <String>[
    for (final Map<String, dynamic> font in fonts)
      if (font['name'] case final String name when name.trim().isNotEmpty)
        name.trim(),
  ];
  return names.isEmpty ? t.reader_body_font_default : names.join(' › ');
}
