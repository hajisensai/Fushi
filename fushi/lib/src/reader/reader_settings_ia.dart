/// 小说阅读器「阅读设置」面板的信息架构：面板里每一行放在哪一页、哪一小节，只在
/// [kReaderSettingsSections] 这一张表里写一次。
///
/// 表里登记两类项，渲染走同一条路（拼成 `SettingsDestination` 交给设计系统的设置
/// 渲染器）：
///
/// * 带 [ReaderPlacement] 的 schema 项（与全局设置页同一份声明，只认 id）；
/// * 面板自己的行（[ReaderPanelItemIds]）：要驱动阅读页副作用（歌词样式实时换肤、
///   悬浮字幕开关、音画同步……），写不成纯偏好的 schema 项。
///
/// 几个同类项可以并成一行（[ReaderSettingsStepperGrid] / [ReaderSettingsMultiChoice]），
/// 成套的项可以收进面板内的子页（[ReaderSettingsSubPage]）；都只改展示，偏好键与写
/// 路径仍是原项自己的。
///
/// **新加的项必须登记**：`reader_settings_ia_test.dart` 对 [unregisteredReaderSettings]
/// 非空判红。漏登记的项在运行时落进所属组默认页的末尾，不会消失，但也没有小节标题。
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/reader/page_turn_animation.dart';
import 'package:fushi/src/reader/reader_settings_composites.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';

/// 面板自绘行的 id。带 [ReaderPlacement] 的 schema 项不在这里。
abstract final class ReaderPanelItemIds {
  static const String brightness = 'panel.brightness';
  static const String paper = 'panel.paper';
  static const String themeColor = 'panel.theme_color';
  static const String bookCss = 'panel.book_css';
  static const String importAudiobook = 'panel.import_audiobook';
  static const String avSync = 'panel.av_sync';
  static const String skipAction = 'panel.skip_action';
  static const String highlightBackground = 'panel.highlight_background';
  static const String highlightTextColor = 'panel.highlight_text_color';
  static const String highlightSweep = 'panel.highlight_sweep';
  static const String lyricsToggle = 'panel.lyrics_toggle';
  static const String lyricsFontSize = 'panel.lyrics_font_size';
  static const String lyricsTextColor = 'panel.lyrics_text_color';
  static const String lyricsHighlightColor = 'panel.lyrics_highlight_color';
  static const String lyricsSkippedText = 'panel.lyrics_skipped_text';
  static const String lyricsVertical = 'panel.lyrics_vertical';
  static const String lyricsMargins = 'panel.lyrics_margins';
  static const String lyricsBlur = 'panel.lyrics_blur';
  static const String lyricsIllustrationCue = 'panel.lyrics_illustration_cue';
  static const String lyricsControlsStyle = 'panel.lyrics_controls_style';
  static const String lyricsControlLayout = 'panel.lyrics_control_layout';
  static const String mediaNotification = 'panel.media_notification';
  static const String floatingLyric = 'panel.floating_lyric';
  static const String floatingLyricFontSize = 'panel.floating_lyric_font_size';
  static const String floatingLyricClickLookup =
      'panel.floating_lyric_click_lookup';
}

/// 设置面板的标签页。[id] 是页面会话记忆（`ReaderChromeController.lastSettingsTab`）
/// 与测试使用的稳定标识；沿用旧三组的 id（layout / behavior / lookup），让记住的旧
/// 标签仍能对上。
enum ReaderSettingsTab {
  appearance('appearance'),
  layout('layout'),
  controls('behavior'),
  listening('listening'),
  lookup('lookup');

  const ReaderSettingsTab(this.id);

  final String id;

  String get label => switch (this) {
    ReaderSettingsTab.appearance => t.settings_destination_appearance,
    ReaderSettingsTab.layout => t.reader_panel_tab_layout,
    ReaderSettingsTab.controls => t.reader_panel_tab_controls,
    ReaderSettingsTab.listening => t.settings_destination_listening,
    ReaderSettingsTab.lookup => t.settings_destination_lookup,
  };

  /// 按 id 找标签页；未知 id（旧版本记忆、已隐藏的页）返回 null。
  static ReaderSettingsTab? byId(String id) {
    for (final ReaderSettingsTab tab in ReaderSettingsTab.values) {
      if (tab.id == id) return tab;
    }
    return null;
  }
}

/// 标签页里点开的子页（面板内切换，不开新路由）。[id] 与标签页共用一个会话记忆
/// 命名空间：`lyrics` 是旧「歌词模式」标签页的 id，记着它的会话、以及歌词页 Aa 面板
/// 的「更多」定向入口都直接落进这个子页。
enum ReaderSettingsSubPage {
  lyrics('lyrics', ReaderSettingsTab.listening),
  controlLayout('control_layout', ReaderSettingsTab.controls);

  const ReaderSettingsSubPage(this.id, this.tab);

  final String id;

  /// 子页入口所在的标签页（「听书」页不出现时随小节一起回落，见
  /// [readerSettingsHomeTab]）。
  final ReaderSettingsTab tab;

  String get title => switch (this) {
    ReaderSettingsSubPage.lyrics => t.reader_panel_lyrics_style,
    ReaderSettingsSubPage.controlLayout => t.reader_panel_section_button_layout,
  };

  static ReaderSettingsSubPage? byId(String id) {
    for (final ReaderSettingsSubPage page in ReaderSettingsSubPage.values) {
      if (page.id == id) return page;
    }
    return null;
  }
}

/// 面板里的一个落点：某标签页，或它的某个子页。
typedef ReaderSettingsLanding = ({
  ReaderSettingsTab tab,
  ReaderSettingsSubPage? subPage,
});

/// 某次打开时实际出现的标签页（顺序即标签栏顺序）。
///
/// * 歌词模式下「排版」页没有对象（歌词页是独立文档，不读正文排版项），隐藏；
/// * 「听书」模块关掉时「听书」页隐藏，它的小节回落到「操作」页
///   （[readerSettingsHomeTab]）。
List<ReaderSettingsTab> readerSettingsTabs({
  required bool lyricsMode,
  required bool listeningEnabled,
}) {
  return <ReaderSettingsTab>[
    ReaderSettingsTab.appearance,
    if (!lyricsMode) ReaderSettingsTab.layout,
    ReaderSettingsTab.controls,
    if (listeningEnabled) ReaderSettingsTab.listening,
    ReaderSettingsTab.lookup,
  ];
}

/// 声明在 [declared] 页的内容实际出现在哪一页：「听书」页不在时回落到「操作」页。
ReaderSettingsTab readerSettingsHomeTab(
  ReaderSettingsTab declared, {
  required bool listeningTab,
}) => !listeningTab && declared == ReaderSettingsTab.listening
    ? ReaderSettingsTab.controls
    : declared;

/// 小节里的一格。
sealed class ReaderSettingsEntry {
  const ReaderSettingsEntry();

  /// 显式登记的项 id（前缀族没有）。
  List<String> get itemIds;

  bool claims(String itemId) => itemIds.contains(itemId);
}

/// 原样渲染的一项。
class ReaderSettingsItem extends ReaderSettingsEntry {
  const ReaderSettingsItem(this.id, {this.onlyWhen});

  final String id;

  /// 面板里额外的显示条件，与该项自己的 `visible` 取与。用在「全局设置页置灰并写明
  /// 原因，面板里直接不显示」的项上。
  final SettingsVisibility? onlyWhen;

  @override
  List<String> get itemIds => <String>[id];
}

/// 按前缀收编的一族项（如按模块展开的 `lookup.popup_bottom_docked.<module>`），
/// 族内保持 schema 顺序。
class ReaderSettingsItemFamily extends ReaderSettingsEntry {
  const ReaderSettingsItemFamily(this.prefix);

  final String prefix;

  @override
  List<String> get itemIds => const <String>[];

  @override
  bool claims(String itemId) => itemId.startsWith(prefix);
}

/// 几个同类项并成一行；[members] 是 id 与行内短标签，顺序即排列顺序。
sealed class ReaderSettingsCluster extends ReaderSettingsEntry {
  const ReaderSettingsCluster({required this.id, required this.members});

  final String id;
  final List<(String, String Function())> members;

  @override
  List<String> get itemIds => <String>[
    for (final (String id, _) in members) id,
  ];
}

/// 几个步进项并成一块两列的步进网格。
class ReaderSettingsStepperGrid extends ReaderSettingsCluster {
  const ReaderSettingsStepperGrid({required super.id, required super.members});
}

/// 几个开关并成一行多选。
class ReaderSettingsMultiChoice extends ReaderSettingsCluster {
  const ReaderSettingsMultiChoice({
    required super.id,
    required this.title,
    required super.members,
  });

  final String Function() title;
}

/// 进入子页的一行；子页独有的项一项可见的都没有时不出现。
class ReaderSettingsSubPageLink extends ReaderSettingsEntry {
  const ReaderSettingsSubPageLink(this.page);

  final ReaderSettingsSubPage page;

  @override
  List<String> get itemIds => const <String>[];
}

/// 一个小节：落在哪个标签页（或它的哪个子页）、标题、是否默认折叠、按顺序列出的格子。
class ReaderSettingsSectionSpec {
  const ReaderSettingsSectionSpec({
    required this.id,
    required this.tab,
    required this.entries,
    this.subPage,
    this.title,
    this.collapsed = false,
  });

  /// 稳定 id（折叠状态按它记忆，`reader_panel.<id>`）。
  final String id;
  final ReaderSettingsTab tab;

  /// 非 null = 这一节在 [tab] 的子页里。
  final ReaderSettingsSubPage? subPage;

  /// null = 不画标题（只有一组内容的子页）。
  final String Function()? title;
  final List<ReaderSettingsEntry> entries;
  final bool collapsed;

  List<String> get itemIds => <String>[
    for (final ReaderSettingsEntry entry in entries) ...entry.itemIds,
  ];

  bool claims(String itemId) =>
      entries.any((ReaderSettingsEntry entry) => entry.claims(itemId));
}

bool _paginated(SettingsContext c) =>
    c.readerSource.readerViewMode == ReaderViewMode.paginated;

bool _pageTurnAnimated(SettingsContext c) =>
    _paginated(c) && c.readerSource.pageTurnAnimation != PageTurnAnimation.none;

bool _pageTurnDraggable(SettingsContext c) =>
    _paginated(c) && c.readerSource.pageTurnAnimation.isDirectional;

List<ReaderSettingsEntry> _items(List<String> ids) => <ReaderSettingsEntry>[
  for (final String id in ids) ReaderSettingsItem(id),
];

/// 信息架构表。顺序 = 页内小节顺序。
final List<ReaderSettingsSectionSpec>
kReaderSettingsSections = <ReaderSettingsSectionSpec>[
  // ── 外观 ──
  ReaderSettingsSectionSpec(
    id: 'appearance_text',
    tab: ReaderSettingsTab.appearance,
    title: () => t.reader_panel_section_text,
    entries: _items(const <String>[
      'reading_display.body_font',
      'reading_display.font_size',
      'reading_display.font_weight',
      'reading_display.line_height',
      'reading_display.furigana_mode',
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'appearance_color',
    tab: ReaderSettingsTab.appearance,
    title: () => t.reader_panel_section_color,
    entries: _items(const <String>[
      ReaderPanelItemIds.brightness,
      ReaderPanelItemIds.paper,
      ReaderPanelItemIds.themeColor,
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'appearance_book_style',
    tab: ReaderSettingsTab.appearance,
    title: () => t.reader_panel_section_book_style,
    entries: _items(const <String>[
      'reading_display.highlight_style',
      'reading_display.prioritize_reader_styles',
      ReaderPanelItemIds.bookCss,
    ]),
  ),
  // ── 排版 ──
  ReaderSettingsSectionSpec(
    id: 'layout_format',
    tab: ReaderSettingsTab.layout,
    title: () => t.reader_panel_section_page_format,
    entries: _items(const <String>[
      'reading_display.view_mode',
      'reading_display.follow_book_layout',
      'reading_display.writing_mode',
      'reading_display.page_columns',
      'reading_display.page_crease',
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'layout_vn',
    tab: ReaderSettingsTab.layout,
    title: () => t.settings_reading_section_visual_novel,
    entries: _items(const <String>[
      'reading_vn.screen_mode',
      'reading_vn.sentences_per_screen',
      'reading_vn.reveal_speed',
      'reading_vn.preserve_dialogue',
      'reading_vn.click_advance',
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'layout_margins',
    tab: ReaderSettingsTab.layout,
    title: () => t.settings_reading_section_margins,
    entries: <ReaderSettingsEntry>[
      ReaderSettingsStepperGrid(
        id: 'panel.margins',
        members: <(String, String Function())>[
          ('reading_display.margin_top', () => t.reader_panel_margin_top),
          ('reading_display.margin_bottom', () => t.reader_panel_margin_bottom),
          ('reading_display.margin_left', () => t.reader_panel_margin_left),
          ('reading_display.margin_right', () => t.reader_panel_margin_right),
        ],
      ),
    ],
  ),
  ReaderSettingsSectionSpec(
    id: 'layout_paragraph',
    tab: ReaderSettingsTab.layout,
    title: () => t.reader_panel_section_paragraph,
    entries: _items(const <String>[
      'reading_display.text_indentation',
      'reading_display.paragraph_spacing',
      'reading_display.text_justify',
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'layout_illustrations',
    tab: ReaderSettingsTab.layout,
    title: () => t.reader_panel_section_illustrations,
    entries: _items(const <String>[
      'reading_display.blur_images',
      'reading_display.merge_image_pages',
      'reading_display.spread_mode',
      'reading_display.spread_direction',
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'layout_punctuation',
    tab: ReaderSettingsTab.layout,
    title: () => t.reader_panel_section_punctuation,
    collapsed: true,
    entries: _items(const <String>[
      'reading_display.vert_text_orient',
      'reading_display.vert_kerning',
      'reading_display.font_vpal',
      'reading_display.vert_corner_quotes',
      'reading_display.typography_punctuation_style',
      'reading_display.typography_hanging_punctuation',
      'reading_display.typography_kihon_hanmen',
      'reading_display.typography_harmonize_fonts',
      'reading_display.render_engine',
    ]),
  ),
  // ── 操作 ──
  ReaderSettingsSectionSpec(
    id: 'controls_page_turn',
    tab: ReaderSettingsTab.controls,
    title: () => t.reader_panel_section_page_turn,
    entries: <ReaderSettingsEntry>[
      ..._items(const <String>[
        'reading_controls.tap_zone_layout',
        'reading_controls.wheel_page_turn_interval',
        'reading_controls.swipe_page_turn_sensitivity',
        'reading_controls.volume_page_turning',
      ]),
      const ReaderSettingsItem(
        'reading_controls.page_turn_animation',
        onlyWhen: _paginated,
      ),
      const ReaderSettingsItem(
        'reading_controls.page_turn_animation_speed',
        onlyWhen: _pageTurnAnimated,
      ),
      const ReaderSettingsItem(
        'reading_controls.page_turn_follow_drag',
        onlyWhen: _pageTurnDraggable,
      ),
      ..._items(const <String>[
        'reading_controls.continuous_chapter_turn_resistance',
        'reading_controls.continuous_seamless_chapters',
      ]),
      ReaderSettingsMultiChoice(
        id: 'panel.invert_direction',
        title: () => t.reader_panel_invert_direction,
        members: <(String, String Function())>[
          (
            'reading_controls.invert_swipe_direction',
            () => t.reader_panel_invert_swipe,
          ),
          (
            'reading_controls.reverse_arrow_page_turn',
            () => t.reader_panel_invert_arrow_keys,
          ),
          (
            'reading_controls.invert_volume_buttons',
            () => t.reader_panel_invert_volume_keys,
          ),
        ],
      ),
    ],
  ),
  ReaderSettingsSectionSpec(
    id: 'controls_tap',
    tab: ReaderSettingsTab.controls,
    title: () => t.reader_panel_section_tap,
    entries: _items(const <String>['reading_controls.highlight_on_tap']),
  ),
  ReaderSettingsSectionSpec(
    id: 'controls_toolbar',
    tab: ReaderSettingsTab.controls,
    title: () => t.settings_reading_section_toolbar,
    entries: <ReaderSettingsEntry>[
      ..._items(const <String>[
        'reading_controls.toolbar_style',
        'reading_controls.tap_empty_hide_chrome',
        'reading_controls.auto_hide_chrome_duration',
        'reading_controls.status_footer_persistent',
        'reading_controls.show_top_progress_bar',
      ]),
      ReaderSettingsMultiChoice(
        id: 'panel.readouts',
        title: () => t.reader_panel_readouts,
        members: <(String, String Function())>[
          (
            'reading_controls.show_reading_timer',
            () => t.reader_panel_readout_timer,
          ),
          (
            'reading_controls.show_session_chars',
            () => t.reader_panel_readout_session_chars,
          ),
          (
            'reading_controls.show_chars_per_hour',
            () => t.reader_panel_readout_chars_per_hour,
          ),
        ],
      ),
      const ReaderSettingsSubPageLink(ReaderSettingsSubPage.controlLayout),
      ..._items(const <String>[
        'reading_display.reverse_reader_bottom_bar',
        'reading_controls.hide_toolbars',
      ]),
    ],
  ),
  ReaderSettingsSectionSpec(
    id: 'controls_screen',
    tab: ReaderSettingsTab.controls,
    title: () => t.reader_panel_section_screen,
    entries: _items(const <String>['reading_controls.keep_screen_awake']),
  ),
  ReaderSettingsSectionSpec(
    id: 'control_layout',
    tab: ReaderSettingsTab.controls,
    subPage: ReaderSettingsSubPage.controlLayout,
    entries: _items(const <String>[
      'reading_controls.controls_editor',
      'reading_controls.reset_control_layout',
    ]),
  ),
  // ── 听书 ──
  ReaderSettingsSectionSpec(
    id: 'listening_playback',
    tab: ReaderSettingsTab.listening,
    title: () => t.settings_listening_section_playback,
    entries: _items(const <String>[
      ReaderPanelItemIds.importAudiobook,
      ReaderPanelItemIds.avSync,
      ReaderPanelItemIds.skipAction,
      'listening.image_pause',
      'reading_controls.invert_audiobook_skip_direction',
      'listening.volume_key_sentence_nav',
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'listening_follow',
    tab: ReaderSettingsTab.listening,
    title: () => t.audiobook_follow_audio,
    entries: _items(const <String>[
      'listening.page_split_follow',
      'listening.scroll_follow',
      'listening.page_end_audio',
      'reading_vn.merge_spoken_sentence',
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'listening_highlight',
    tab: ReaderSettingsTab.listening,
    title: () => t.audiobook_highlight_section,
    entries: _items(const <String>[
      ReaderPanelItemIds.highlightBackground,
      ReaderPanelItemIds.highlightTextColor,
      ReaderPanelItemIds.highlightSweep,
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'listening_lyrics',
    tab: ReaderSettingsTab.listening,
    title: () => t.lyrics_mode,
    entries: <ReaderSettingsEntry>[
      ..._items(const <String>[ReaderPanelItemIds.lyricsToggle]),
      const ReaderSettingsSubPageLink(ReaderSettingsSubPage.lyrics),
    ],
  ),
  ReaderSettingsSectionSpec(
    id: 'listening_outside',
    tab: ReaderSettingsTab.listening,
    title: () => t.reader_panel_section_outside_app,
    entries: _items(const <String>[
      ReaderPanelItemIds.mediaNotification,
      ReaderPanelItemIds.floatingLyric,
      ReaderPanelItemIds.floatingLyricFontSize,
      ReaderPanelItemIds.floatingLyricClickLookup,
    ]),
  ),
  // 子页「歌词外观与按钮」。逐字扫过、图片暂停与「听书」页是同一项，两处都列。
  ReaderSettingsSectionSpec(
    id: 'lyrics_text',
    tab: ReaderSettingsTab.listening,
    subPage: ReaderSettingsSubPage.lyrics,
    title: () => t.reader_panel_lyrics_section_text,
    entries: _items(const <String>[
      ReaderPanelItemIds.lyricsFontSize,
      ReaderPanelItemIds.lyricsTextColor,
      ReaderPanelItemIds.lyricsHighlightColor,
      ReaderPanelItemIds.highlightSweep,
      ReaderPanelItemIds.lyricsSkippedText,
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'lyrics_layout',
    tab: ReaderSettingsTab.listening,
    subPage: ReaderSettingsSubPage.lyrics,
    title: () => t.reader_panel_lyrics_section_layout,
    collapsed: true,
    entries: _items(const <String>[
      ReaderPanelItemIds.lyricsVertical,
      ReaderPanelItemIds.lyricsMargins,
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'lyrics_listening',
    tab: ReaderSettingsTab.listening,
    subPage: ReaderSettingsSubPage.lyrics,
    title: () => t.reader_panel_lyrics_section_listening,
    entries: _items(const <String>[
      ReaderPanelItemIds.lyricsBlur,
      ReaderPanelItemIds.lyricsIllustrationCue,
      'listening.image_pause',
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'lyrics_controls',
    tab: ReaderSettingsTab.listening,
    subPage: ReaderSettingsSubPage.lyrics,
    title: () => t.reader_panel_section_button_layout,
    entries: _items(const <String>[
      ReaderPanelItemIds.lyricsControlsStyle,
      ReaderPanelItemIds.lyricsControlLayout,
    ]),
  ),
  // ── 查词 ──
  ReaderSettingsSectionSpec(
    id: 'lookup_popup',
    tab: ReaderSettingsTab.lookup,
    title: () => t.settings_section_lookup_popup_window,
    entries: <ReaderSettingsEntry>[
      ..._items(const <String>[
        'lookup.popup_size_preview',
        'lookup.popup_max_width',
        'lookup.popup_max_height',
        'lookup.dictionary_font_size',
        'lookup.popup_dictionary_columns',
        'lookup.popup_nav_buttons',
        'lookup.popup_nav_left',
        'lookup.popup_nav_size',
        'lookup.popup_ui_scale',
      ]),
      const ReaderSettingsItemFamily('lookup.popup_bottom_docked.'),
    ],
  ),
  ReaderSettingsSectionSpec(
    id: 'lookup_trigger',
    tab: ReaderSettingsTab.lookup,
    title: () => t.settings_section_lookup_trigger,
    entries: _items(const <String>[
      'lookup.hover_auto_lookup',
      'lookup.hover_lookup_modifier',
      'lookup.scan_non_japanese',
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'lookup_audio',
    tab: ReaderSettingsTab.lookup,
    title: () => t.settings_section_lookup_audio,
    entries: _items(const <String>[
      'lookup.auto_read_on_lookup',
      'lookup.audio_volume',
      'lookup.pause_on_lookup',
      'lookup.restart_sentence_after_lookup',
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'lookup_dismiss',
    tab: ReaderSettingsTab.lookup,
    title: () => t.reader_panel_section_popup_dismiss,
    entries: _items(const <String>[
      'reading_controls.enable_swipe_to_close',
      'reading_controls.dismiss_swipe_sensitivity',
      'reading_controls.dismiss_popup_on_scroll',
      'lookup.after_mining_popup.books',
    ]),
  ),
  ReaderSettingsSectionSpec(
    id: 'lookup_advanced',
    tab: ReaderSettingsTab.lookup,
    title: () => t.section_advanced_typography,
    collapsed: true,
    entries: _items(const <String>[
      'lookup.popup_instant_scroll',
      'lookup.popup_instant_scroll_wheel_step',
      'lookup.popup_instant_scroll_touch_step',
      'lookup.collapse_dictionaries',
      'lookup.popup_auto_expand_dictionaries',
      'lookup.compact_glossaries',
    ]),
  ),
];

/// 未登记项的落点：所属 [ReaderGroup] 的默认标签页。
ReaderSettingsTab readerSettingsTabForGroup(ReaderGroup group) =>
    switch (group) {
      ReaderGroup.layout => ReaderSettingsTab.layout,
      ReaderGroup.behavior => ReaderSettingsTab.controls,
      ReaderGroup.lookup => ReaderSettingsTab.lookup,
      ReaderGroup.audiobook => ReaderSettingsTab.listening,
    };

/// [items] 里没有在 [kReaderSettingsSections] 登记的项。守卫要求恒为空。
List<SettingsItem> unregisteredReaderSettings(Iterable<SettingsItem> items) =>
    <SettingsItem>[
      for (final SettingsItem item in items)
        if (!kReaderSettingsSections.any(
          (ReaderSettingsSectionSpec spec) => spec.claims(item.id),
        ))
          item,
    ];

/// 打开设置面板时落在哪里。依次认：定向入口（[requested]，只影响本次、不覆盖会话
/// 记忆）、会话记忆（[remembered]，旧版本的 id 照样认）；歌词模式下两者都落不住时进
/// 歌词子页（歌词模式里最常调的就是它）；其余落第一页。纯函数，供测试。
ReaderSettingsLanding readerSettingsInitialLanding(
  List<ReaderSettingsTab> tabs, {
  required String remembered,
  required bool lyricsMode,
  required bool lyricsAvailable,
  String? requested,
}) {
  ReaderSettingsLanding? resolve(String? id) {
    if (id == null) return null;
    final ReaderSettingsSubPage? page = ReaderSettingsSubPage.byId(id);
    if (page == ReaderSettingsSubPage.lyrics && !lyricsAvailable) return null;
    final ReaderSettingsTab? tab = page == null
        ? ReaderSettingsTab.byId(id)
        : readerSettingsHomeTab(
            page.tab,
            listeningTab: tabs.contains(ReaderSettingsTab.listening),
          );
    if (tab == null || !tabs.contains(tab)) return null;
    return (tab: tab, subPage: page);
  }

  return resolve(requested) ??
      resolve(remembered) ??
      (lyricsMode ? resolve(ReaderSettingsSubPage.lyrics.id) : null) ??
      (tab: tabs.first, subPage: null);
}

/// 把 [items]（schema 项 + 面板自绘行）投影成 [tab] 页（或它的子页 [subPage]）的小节
/// 列表。
///
/// * [listeningTab] 为 false（「听书」页不出现）时，该页的小节改挂到「操作」页末尾、
///   默认折叠——按键映射这类全局偏好仍可达；
/// * 条目的可见性留给渲染器每帧求值，这里不过滤；
/// * 未登记的项落在所属组默认页末尾一个无题小节里（守卫会判红）。
List<SettingsSection> buildReaderSettingsSections(
  List<SettingsItem> items,
  ReaderSettingsTab tab, {
  ReaderSettingsSubPage? subPage,
  bool listeningTab = true,
  required void Function(ReaderSettingsSubPage page) onOpenSubPage,
}) {
  ReaderSettingsTab homeOf(ReaderSettingsTab declared) =>
      readerSettingsHomeTab(declared, listeningTab: listeningTab);

  List<SettingsItem> claimedBy(bool Function(String id) claims) =>
      <SettingsItem>[
        for (final SettingsItem item in items)
          if (claims(item.id)) item,
      ];

  List<SettingsItem> project(ReaderSettingsEntry entry) {
    switch (entry) {
      case ReaderSettingsItem(:final SettingsVisibility? onlyWhen):
        return <SettingsItem>[
          for (final SettingsItem item in claimedBy(entry.claims))
            onlyWhen == null
                ? item
                : readerSettingsNarrowed(item, onlyWhen: onlyWhen),
        ];
      case ReaderSettingsItemFamily():
        return claimedBy(entry.claims);
      case ReaderSettingsCluster():
        // 成员缺席（所在分类的模块关掉了）就少一格，不留空位。
        final List<(SettingsItem, String)> present = <(SettingsItem, String)>[
          for (final (String id, String Function() label) in entry.members)
            for (final SettingsItem item in items)
              if (item.id == id) (item, label()),
        ];
        if (present.isEmpty) return const <SettingsItem>[];
        return <SettingsItem>[
          switch (entry) {
            ReaderSettingsStepperGrid() => readerSettingsStepperGrid(
              id: entry.id,
              members: <(SettingsStepperItem, String)>[
                for (final (SettingsItem item, String label) in present)
                  (item as SettingsStepperItem, label),
              ],
            ),
            ReaderSettingsMultiChoice() => readerSettingsMultiChoice(
              id: entry.id,
              title: entry.title(),
              members: <(SettingsSwitchItem, String)>[
                for (final (SettingsItem item, String label) in present)
                  (item as SettingsSwitchItem, label),
              ],
            ),
          },
        ];
      case ReaderSettingsSubPageLink(:final ReaderSettingsSubPage page):
        // 只认子页独有的项：标签页上也列着的那几项不足以撑起一个入口。
        bool listedOn(ReaderSettingsSubPage? where, String id) =>
            kReaderSettingsSections.any(
              (ReaderSettingsSectionSpec spec) =>
                  spec.subPage == where && spec.claims(id),
            );
        final List<SettingsItem> inside = claimedBy(
          (String id) => listedOn(page, id) && !listedOn(null, id),
        );
        return <SettingsItem>[
          SettingsNavigationItem(
            id: 'panel.sub_page.${page.id}',
            title: page.title,
            visible: (SettingsContext c) =>
                inside.any((SettingsItem item) => item.isVisible(c)),
            onTap: (SettingsContext _) => onOpenSubPage(page),
          ),
        ];
    }
  }

  final List<SettingsSection> sections = <SettingsSection>[];
  for (final ReaderSettingsSectionSpec spec in kReaderSettingsSections) {
    if (homeOf(spec.tab) != tab || spec.subPage != subPage) continue;
    final List<SettingsItem> rows = <SettingsItem>[
      for (final ReaderSettingsEntry entry in spec.entries) ...project(entry),
    ];
    if (rows.isEmpty) continue;
    final bool demoted = spec.subPage == null && spec.tab != homeOf(spec.tab);
    sections.add(
      SettingsSection(
        id: 'reader_panel.${spec.id}',
        title: spec.title?.call(),
        presentation: spec.collapsed || demoted
            ? SettingsSectionPresentation.collapsed
            : SettingsSectionPresentation.alwaysExpanded,
        items: rows,
      ),
    );
  }

  if (subPage == null) {
    final List<SettingsItem> orphans = <SettingsItem>[
      for (final SettingsItem item in unregisteredReaderSettings(items))
        if (item.reader case final ReaderPlacement placement
            when homeOf(readerSettingsTabForGroup(placement.group)) == tab)
          item,
    ];
    if (orphans.isNotEmpty) {
      sections.add(
        SettingsSection(id: 'reader_panel.${tab.id}_more', items: orphans),
      );
    }
  }
  return sections;
}
