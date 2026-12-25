/// 漫画阅读器工具栏按钮布局的拖拽编辑器（设置 → 漫画 → 显示与缩放，以及阅读器
/// 「阅读设置」面板里的「工具栏布局」入口）。与小说阅读器的编辑器同一套手感：
/// 上方所见即所得预览，下方「顶栏 / 底部工具栏 / 更多菜单 / 隐藏」四区，每颗按钮是
/// 一枚胶囊 chip——触屏长按拖、桌面直接拖；键盘在 chip 上按 Enter 弹「移到…」菜单。
/// 写操作全部经 [ControlLayout.moveItem]（模型不变式在那里）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/controls/control_layout.dart';
import 'package:fushi/src/controls/control_layout_editor.dart';
import 'package:fushi/src/controls/control_layout_zone_editor_kit.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show ReaderSideSheet, ReaderSideSheetSide, showReaderSideSheet;
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart'
    show FushiRoleColors;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

/// 漫画按钮的代表图标（编辑器 chip / 预览用，语义图标层 [FushiIcons]）。阅读器里的
/// 按钮按运行态换字形（阅读模式、翻页方向、全屏……），这里只取代表形。
IconData mangaControlItemIcon(MangaControlItem item) => switch (item) {
  MangaControlItem.chapters => FushiIcons.toc,
  MangaControlItem.pageGrid => FushiIcons.gridView,
  MangaControlItem.readingMode => FushiIcons.readingMode,
  MangaControlItem.spreadPreference => FushiIcons.viewColumn,
  MangaControlItem.direction => FushiIcons.swap,
  MangaControlItem.quickSettings => FushiIcons.filter,
  MangaControlItem.readAloud => FushiIcons.voice,
  MangaControlItem.ocrBoxes => FushiIcons.visibility,
  MangaControlItem.ocrCancel => FushiIcons.stop,
  MangaControlItem.fullscreen => FushiIcons.fullscreen,
  MangaControlItem.bookmarks => FushiIcons.bookmark,
  MangaControlItem.settings => FushiIcons.settings,
  MangaControlItem.ocrVolume => FushiIcons.ocr,
  MangaControlItem.backToStart => FushiIcons.firstPage,
  MangaControlItem.ocrRerun => FushiIcons.refresh,
  MangaControlItem.hideChrome => FushiIcons.visibilityOff,
  MangaControlItem.statistics => FushiIcons.statistics,
  MangaControlItem.studyTimer => FushiIcons.timer,
  MangaControlItem.textStrip => FushiIcons.subtitles,
};

/// 漫画按钮的名称（编辑器 chip / 菜单 / 无障碍语义）。
String mangaControlItemLabel(MangaControlItem item) => switch (item) {
  MangaControlItem.chapters => t.manga_series_chapters_action,
  MangaControlItem.pageGrid => t.manga_reader_page_grid,
  MangaControlItem.readingMode => t.manga_mode_toggle,
  MangaControlItem.spreadPreference => t.manga_reader_control_item_spread,
  MangaControlItem.direction => t.manga_reading_direction,
  MangaControlItem.quickSettings => t.manga_reader_quick_settings,
  MangaControlItem.readAloud => t.manga_read_aloud_start,
  MangaControlItem.ocrBoxes => t.manga_ocr_boxes_toggle,
  MangaControlItem.ocrCancel => t.manga_reader_control_item_ocr_cancel,
  MangaControlItem.fullscreen => t.shortcut_action_global_toggle_fullscreen,
  MangaControlItem.bookmarks => t.manga_reader_bookmarks,
  MangaControlItem.settings => t.manga_reader_settings,
  MangaControlItem.ocrVolume => t.manga_reader_ocr_volume,
  MangaControlItem.backToStart => t.manga_reader_back_to_start,
  MangaControlItem.ocrRerun => t.manga_reader_ocr_rerun,
  MangaControlItem.hideChrome => t.manga_interface_hide,
  MangaControlItem.statistics => t.reading_statistics,
  MangaControlItem.studyTimer => t.shortcut_action_reader_toggle_study_clock,
  MangaControlItem.textStrip => t.manga_reader_bubble_text_strip,
};

String _zoneLabel(MangaControlSlot slot) => switch (slot) {
  MangaControlSlot.top => t.manga_reader_control_zone_top,
  MangaControlSlot.toolbar => t.reader_control_zone_bottom_toolbar,
  MangaControlSlot.overflow => t.reader_control_slot_overflow,
  MangaControlSlot.hidden => t.reader_control_zone_hidden,
};

String _zoneHint(MangaControlSlot slot) => switch (slot) {
  MangaControlSlot.top => t.manga_reader_control_zone_top_hint,
  MangaControlSlot.toolbar => t.manga_reader_control_zone_toolbar_hint,
  MangaControlSlot.overflow => t.reader_control_zone_overflow_hint,
  MangaControlSlot.hidden => t.reader_control_zone_hidden_hint,
};

IconData _zoneIcon(MangaControlSlot slot) => switch (slot) {
  MangaControlSlot.top => FushiIcons.alignTop,
  MangaControlSlot.toolbar => FushiIcons.alignBottom,
  MangaControlSlot.overflow => FushiIcons.moreHoriz,
  MangaControlSlot.hidden => FushiIcons.visibilityOff,
};

/// 驳回提示（null = 允许）。纯函数，编辑器与测试共用。
String? mangaControlRejectionMessage(
  MangaControlItem item,
  MangaControlSlot target,
) {
  if (item.pinnedRequired && target == MangaControlSlot.hidden) {
    return t.reader_control_reject_required;
  }
  if (!item.canMoveToSlot(target)) return t.video_control_reject_unavailable;
  return null;
}

/// 漫画按钮布局编辑器（单个目标：宽窗或窄窗）。
class MangaControlLayoutEditor extends StatelessWidget {
  const MangaControlLayoutEditor({
    super.key,
    required this.layout,
    required this.onLayoutChanged,
    required this.isTouchControls,
    this.compact = false,
    this.defaults,
  });

  final MangaControlLayout layout;
  final Future<void> Function(MangaControlLayout layout)? onLayoutChanged;
  final bool isTouchControls;

  /// 预览按手机（窄窗）还是平板 / 桌面画。
  final bool compact;

  /// 「恢复默认」写回的布局；null 不显示该按钮。
  final MangaControlLayout? defaults;

  void _move(MangaControlItem item, MangaControlSlot target, {int? index}) {
    final Future<void> Function(MangaControlLayout)? changed = onLayoutChanged;
    if (changed == null) return;
    final String? reject = mangaControlRejectionMessage(item, target);
    if (reject != null) {
      FushiToast.show(msg: reject, severity: ToastSeverity.warning);
      return;
    }
    final ControlLayout<MangaControlSlot, MangaControlItem> next = layout.core
        .moveItem(item, target, index: index);
    if (next == layout.core) return;
    unawaited(changed(MangaControlLayout.fromCore(next)));
  }

  List<MangaControlItem> _itemsIn(MangaControlSlot slot) =>
      slot == MangaControlSlot.hidden
      ? List<MangaControlItem>.of(layout.core.removedItems)
      : layout.itemsIn(slot);

  Future<void> _showMoveMenu(
    BuildContext chipContext,
    MangaControlItem item,
  ) async {
    final MangaControlSlot current = layout.core.slotOf(item);
    final List<MangaControlItem> siblings = _itemsIn(current);
    final int at = siblings.indexOf(item);
    await showControlLayoutMoveMenu<MangaControlSlot>(
      chipContext: chipContext,
      current: current,
      hiddenSlot: MangaControlSlot.hidden,
      itemIndex: at,
      siblingCount: siblings.length,
      editableSlots: MangaControlSlot.editableSlots,
      allSlots: MangaControlSlot.values,
      canMoveToSlot: item.canMoveToSlot,
      slotStorageValue: (MangaControlSlot s) => s.storageValue,
      zoneIcon: _zoneIcon,
      zoneLabel: _zoneLabel,
      onMove: (MangaControlSlot target, {int? index}) =>
          _move(item, target, index: index),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget zone(MangaControlSlot slot, ReaderPanelCardTone tone) =>
        ControlLayoutZoneCard(
          title: _zoneLabel(slot),
          hint: _zoneHint(slot),
          tone: tone,
          children: <Widget>[
            ControlLayoutZoneRow<MangaControlSlot, MangaControlItem>(
              key: ValueKey<String>(
                'manga-control-edit-slot-${slot.storageValue}',
              ),
              slot: slot,
              items: _itemsIn(slot),
              touch: isTouchControls,
              chipKeyPrefix: 'manga-control-chip-',
              canMoveToSlot: (MangaControlItem item, MangaControlSlot s) =>
                  item.canMoveToSlot(s),
              itemStorageValue: (MangaControlItem item) => item.storageValue,
              itemIcon: mangaControlItemIcon,
              itemLabel: mangaControlItemLabel,
              isRequired: (MangaControlItem item) => item.pinnedRequired,
              onDrop: (MangaControlItem item, int? index) =>
                  _move(item, slot, index: index),
              onChipActivate: _showMoveMenu,
            ),
          ],
        );
    final List<Widget> sections = <Widget>[
      _MangaToolbarPreview(
        key: const ValueKey<String>('manga-control-editor-preview'),
        layout: layout,
        compact: compact,
      ),
      Text(
        t.reader_control_editor_drag_hint,
        style: controlLayoutEditorHintStyle(context),
      ),
      zone(MangaControlSlot.top, ReaderPanelCardTone.emphasis),
      zone(MangaControlSlot.toolbar, ReaderPanelCardTone.emphasis),
      zone(MangaControlSlot.overflow, ReaderPanelCardTone.neutral),
      zone(MangaControlSlot.hidden, ReaderPanelCardTone.neutral),
      if (defaults != null && onLayoutChanged != null)
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: FushiTextButton.icon(
            key: const ValueKey<String>('manga-control-restore-defaults'),
            onPressed: () => unawaited(onLayoutChanged!(defaults!)),
            icon: const FushiIcon(FushiIcons.restart),
            label: Text(t.reader_control_restore_defaults),
          ),
        ),
    ];
    return ControlLayoutZoneEditorScaffold(sections: sections);
  }
}

/// 所见即所得预览：一张缩略页，顶部「← 标题 … 顶栏动作 ⋯」，底部纯图标悬浮工具栏
/// （按钮只读）。槽位预览：「更多」里的按钮恒在 ⋯ 里，与运行时按宽度自适应无关。
class _MangaToolbarPreview extends StatelessWidget {
  const _MangaToolbarPreview({
    super.key,
    required this.layout,
    required this.compact,
  });

  final MangaControlLayout layout;
  final bool compact;

  List<FushiToolbarItem> _items(MangaControlSlot slot) => <FushiToolbarItem>[
    for (final MangaControlItem i in layout.itemsIn(slot))
      FushiToolbarItem(
        icon: mangaControlItemIcon(i),
        label: mangaControlItemLabel(i),
        onPressed: null,
      ),
  ];

  @override
  Widget build(BuildContext context) {
    final List<FushiToolbarItem> bottom = _items(MangaControlSlot.toolbar);
    final Color paper = FushiRoleColors.of(context).groupedSurface;
    final Widget page = ClipRRect(
      borderRadius: const BorderRadius.all(Radius.circular(20)),
      child: ColoredBox(
        color: paper,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              FushiFloatingTopBar(
                leading: <FushiToolbarItem>[
                  fushiBackToolbarItem(context, label: t.back, inert: true),
                ],
                title: t.manga_reader_control_zone_top,
                titleBacking: true,
                actions: <List<FushiToolbarItem>>[_items(MangaControlSlot.top)],
                overflow: _items(MangaControlSlot.overflow),
                adaptiveOverflow: false,
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 18, vertical: 18),
                child: ControlStageTextLines(),
              ),
              if (bottom.isNotEmpty)
                Center(
                  child: FushiFloatingToolbar(
                    groups: <List<FushiToolbarItem>>[bottom],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    // 预览按真实尺寸排版（手机 420 / 平板桌面 760），放不下时整体等比缩小。
    final double design = compact ? 420 : 760;
    return IgnorePointer(
      child: ExcludeFocus(
        child: FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.standard,
          alignment: Alignment.topCenter,
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(
                width: design,
                child: AnimatedSwitcher(
                  duration: fushiMotionDuration(context, FushiMotion.short),
                  child: KeyedSubtree(
                    key: ValueKey<int>(layout.hashCode),
                    child: page,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 完整编辑器：顶部「手机 / 平板与桌面」目标切换（默认按当前窗口），分别读写两份
/// 布局；下面是 [MangaControlLayoutEditor]。
class MangaControlLayoutTargetEditor extends StatelessWidget {
  const MangaControlLayoutTargetEditor({
    super.key,
    required this.read,
    required this.write,
    required this.isTouchControls,
  });

  /// 读某个目标（compact = 手机）当前的布局。
  final MangaControlLayout Function(bool compact) read;

  /// 写某个目标的布局（宿主写偏好 + 通知开着的阅读器）。
  final Future<void> Function(bool compact, MangaControlLayout layout) write;
  final bool isTouchControls;

  @override
  Widget build(BuildContext context) {
    return ControlLayoutTargetSwitcher(
      initialCompact: (Size size) => size.width < kMangaControlCompactWidth,
      keyPrefix: 'manga-control-target',
      builder: (BuildContext context, bool compact, VoidCallback refresh) =>
          MangaControlLayoutEditor(
            key: ValueKey<bool>(compact),
            layout: read(compact),
            compact: compact,
            isTouchControls: isTouchControls,
            defaults: compact
                ? MangaControlLayout.compactDefaults
                : MangaControlLayout.defaults,
            onLayoutChanged: (MangaControlLayout next) async {
              await write(compact, next);
              refresh();
            },
          ),
    );
  }
}

/// 阅读器内打开工具栏布局编辑器（右侧侧板 / 窄窗底部 sheet，与阅读设置同一外壳）。
/// [write] 写偏好后由调用方重建 chrome，改动实时生效。
Future<void> showMangaControlLayoutEditorSheet({
  required BuildContext context,
  required MangaControlLayout Function(bool compact) read,
  required Future<void> Function(bool compact, MangaControlLayout layout) write,
}) => showReaderSideSheet<void>(
  context: context,
  side: ReaderSideSheetSide.right,
  bottomSheetWhenCompact: true,
  builder: (BuildContext sheetContext) => ReaderSideSheet(
    title: t.manga_reader_control_layout,
    icon: FushiIcons.dashboardCustomize,
    onClose: () => Navigator.of(sheetContext).maybePop(),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            t.manga_reader_control_layout_hint,
            style: controlLayoutEditorHintStyle(sheetContext),
          ),
        ),
        MangaControlLayoutTargetEditor(
          read: read,
          write: write,
          isTouchControls: !isDesktopPlatform,
        ),
      ],
    ),
  ),
);
