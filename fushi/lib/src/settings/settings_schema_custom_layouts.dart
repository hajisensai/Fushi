import 'dart:async';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_layout.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_layout_editor.dart'
    show AdvancedMiningLayoutEditor, showAdvancedMiningLayoutEditor;
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_control_layout_editor.dart'
    show LyricsControlLayoutEditor;
import 'package:fushi/src/media/manga/reader/manga_control_layout_editor.dart'
    show MangaControlLayoutEditor;
import 'package:fushi/src/media/video/video_control_layout_editor.dart'
    show VideoControlLayoutEditor, VideoImmersiveControlLayoutEditor;
import 'package:fushi/src/models/module_registry.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/video_remote/video_remote_control_editor.dart'
    show VideoRemoteControlEditor;
import 'package:fushi/src/reader/reader_control_layout_editor.dart'
    show ReaderControlLayoutEditor;
import 'package:fushi/src/reader/reader_status_bar_layout_editor.dart'
    show ReaderStatusBarLayoutEditor;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_schema_listening.dart'
    show buildLyricsControlLayoutSettingsDestination;
import 'package:fushi/src/settings/settings_schema_manga.dart'
    show buildMangaToolbarLayoutDestination;
import 'package:fushi/src/settings/settings_schema_reading.dart'
    show buildReaderStatusBarDestination, buildReaderToolbarLayoutDestination;
import 'package:fushi/src/settings/settings_schema_video.dart'
    show
        buildVideoControlLayoutSettingsDestination,
        buildVideoImmersiveLayoutSettingsDestination,
        buildVideoRemoteLayoutSettingsDestination;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart' show IconData, immutable;

/// 「自定义布局」集中目录里的一项：一个拖放布局编辑器 + 它所在的设置子页。
///
/// 这是全应用布局编辑器的**唯一登记源**（反馈 JONk4qmF8V，维护者 2026-11-25
/// 「这些自定义的 ui 拆出来放到某个地方统一管理」）。「外观 › 自定义布局」页从
/// [customLayoutEntries] 派生，守卫 `custom_layouts_registry_guard_test.dart` 扫
/// `lib/` 里所有布局编辑器 widget，没登记到这里就红——新加一个编辑器而忘了接进
/// 集中入口写不出来。
@immutable
class CustomLayoutEntry {
  const CustomLayoutEntry({
    required this.id,
    required this.module,
    required this.editor,
    required this.title,
    required this.subtitle,
    this.destination,
    this.open,
    this.icon = FushiIcons.dashboardCustomize,
  }) : assert((destination == null) != (open == null), '子页与对话框二选一');

  /// 集中页里那一行的 settings item id（`appearance.custom_layouts.<名>`）。
  final String id;

  /// 所属模块分类：决定落在哪个小节，模块关掉时这一项随小节一起藏起来。
  final SettingsDestinationId module;

  /// 子页里真正渲染的编辑器 widget 类型（守卫按它对账）。
  final Type editor;
  final String title;
  final String subtitle;
  final IconData icon;

  /// 子页：与各模块设置页里的入口是**同一个** destination（同一份 item、同一份
  /// 偏好），集中页只是目录，不存第二份状态。
  final SettingsDestination Function()? destination;

  /// 编辑器本身是对话框的（高级制卡布局），点行直接开同一个对话框、读写同一份
  /// 偏好。与 [destination] 二选一。
  final SettingsItemAction? open;
}

/// 小节顺序与小节标题（模块 → 标题）。
List<(SettingsDestinationId, String)> _customLayoutSections() =>
    <(SettingsDestinationId, String)>[
      (SettingsDestinationId.reading, t.settings_custom_layouts_section_novel),
      (
        SettingsDestinationId.listening,
        t.settings_custom_layouts_section_listening,
      ),
      (SettingsDestinationId.manga, t.settings_custom_layouts_section_manga),
      (SettingsDestinationId.video, t.settings_custom_layouts_section_video),
      (
        SettingsDestinationId.cardCreation,
        t.settings_custom_layouts_section_mining,
      ),
    ];

/// 全部布局编辑器的登记表（构造期只读 i18n 常量，与 schema 树同一条缓存纪律）。
List<CustomLayoutEntry> customLayoutEntries() => <CustomLayoutEntry>[
  CustomLayoutEntry(
    id: 'appearance.custom_layouts.reader_toolbar',
    module: SettingsDestinationId.reading,
    editor: ReaderControlLayoutEditor,
    title: t.reader_control_editor_title,
    subtitle: t.settings_custom_layouts_reader_toolbar_hint,
    destination: buildReaderToolbarLayoutDestination,
  ),
  CustomLayoutEntry(
    id: 'appearance.custom_layouts.reader_status_bar',
    module: SettingsDestinationId.reading,
    editor: ReaderStatusBarLayoutEditor,
    title: t.reader_status_bar_title,
    subtitle: t.reader_status_bar_subtitle,
    icon: FushiIcons.viewAgenda,
    destination: buildReaderStatusBarDestination,
  ),
  CustomLayoutEntry(
    id: 'appearance.custom_layouts.lyrics_controls',
    module: SettingsDestinationId.listening,
    editor: LyricsControlLayoutEditor,
    title: t.settings_custom_layouts_lyrics_controls,
    subtitle: t.settings_custom_layouts_lyrics_controls_hint,
    destination: buildLyricsControlLayoutSettingsDestination,
  ),
  CustomLayoutEntry(
    id: 'appearance.custom_layouts.manga_toolbar',
    module: SettingsDestinationId.manga,
    editor: MangaControlLayoutEditor,
    title: t.manga_reader_control_layout,
    subtitle: t.settings_custom_layouts_manga_toolbar_hint,
    destination: buildMangaToolbarLayoutDestination,
  ),
  CustomLayoutEntry(
    id: 'appearance.custom_layouts.video_controls',
    module: SettingsDestinationId.video,
    editor: VideoControlLayoutEditor,
    title: t.settings_custom_layouts_video_controls,
    subtitle: t.settings_custom_layouts_video_controls_hint,
    destination: buildVideoControlLayoutSettingsDestination,
  ),
  CustomLayoutEntry(
    id: 'appearance.custom_layouts.video_immersive_controls',
    module: SettingsDestinationId.video,
    editor: VideoImmersiveControlLayoutEditor,
    title: t.video_control_immersive_layout_title,
    subtitle: t.settings_custom_layouts_video_immersive_hint,
    destination: buildVideoImmersiveLayoutSettingsDestination,
  ),
  CustomLayoutEntry(
    id: 'appearance.custom_layouts.video_remote_controls',
    module: SettingsDestinationId.video,
    editor: VideoRemoteControlEditor,
    title: t.settings_custom_layouts_video_remote,
    subtitle: t.settings_custom_layouts_video_remote_hint,
    destination: buildVideoRemoteLayoutSettingsDestination,
  ),
  CustomLayoutEntry(
    id: 'appearance.custom_layouts.advanced_mining',
    module: SettingsDestinationId.cardCreation,
    editor: AdvancedMiningLayoutEditor,
    title: t.popup_advanced_mining_layout_title,
    subtitle: t.settings_custom_layouts_advanced_mining_hint,
    open: _openAdvancedMiningLayout,
  ),
];

/// 设置页里打开「高级制卡 › 自定义布局」：与对话框里那颗键同一个编辑器、同一份
/// 偏好 `advanced_mining_layout`。不在某个具体页面里，所以列出全部分区、给栏位
/// 选择（窄屏 / 漫画下对话框自己退回单栏，栏位设置照存不误）。
Future<void> _openAdvancedMiningLayout(SettingsContext c) {
  final PreferencesRepository prefs = c.appModel.prefsRepo;
  return showAdvancedMiningLayoutEditor(
    context: c.context,
    initial: prefs.advancedMiningLayout,
    present: AdvancedMiningPanelId.values.toSet(),
    onChanged: (AdvancedMiningLayout next) =>
        unawaited(prefs.setAdvancedMiningLayout(next)),
  );
}

/// 某一级分类的模块此刻是否开着（模块关掉时它的布局入口一起藏起来）。
SettingsVisibility _moduleVisible(SettingsDestinationId id) =>
    (SettingsContext c) =>
        isSettingsDestinationVisible(id, c.appModel.moduleVisibility);

/// 「外观 › 自定义布局」：各模块拖放布局编辑器的集中入口，从 [customLayoutEntries]
/// 派生。编辑器本身全部建在泛型 `ControlLayoutEditor` 上（拖放 / 键盘手柄搬运 /
/// 两套设计系统）。
SettingsDestination buildCustomLayoutsDestination() {
  final List<CustomLayoutEntry> entries = customLayoutEntries();
  return SettingsDestination(
    id: SettingsDestinationId.appearance,
    title: t.settings_custom_layouts_title,
    summary: t.settings_custom_layouts_hint,
    icon: FushiIcons.dashboardCustomize,
    sections: <SettingsSection>[
      for (final (SettingsDestinationId module, String title)
          in _customLayoutSections())
        SettingsSection(
          id: 'appearance.custom_layouts.section.${module.name}',
          presentation: SettingsSectionPresentation.alwaysExpanded,
          title: title,
          visible: _moduleVisible(module),
          items: <SettingsItem>[
            for (final CustomLayoutEntry entry in entries)
              if (entry.module == module)
                SettingsNavigationItem(
                  id: entry.id,
                  title: entry.title,
                  subtitle: entry.subtitle,
                  icon: entry.icon,
                  child: entry.destination,
                  onTap: entry.open,
                ),
          ],
        ),
    ],
  );
}
