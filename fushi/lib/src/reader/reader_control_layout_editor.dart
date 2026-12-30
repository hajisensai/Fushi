/// 阅读器按钮布局的拖拽编辑器（设置 → 阅读 → 阅读界面）。泛型骨架
/// `ControlLayoutEditor` 管拖放状态机；这里只给阅读器的舞台几何（顶栏一行 /
/// 底栏一行，各左中右）、图标 / 文案与驳回提示。与视频页编辑器同一套手感。
library;

import 'dart:async';

import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/controls/control_layout.dart';
import 'package:fushi/src/controls/control_layout_editor.dart';
import 'package:fushi/src/controls/control_layout_zone_editor_kit.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/reader/reader_control_layout.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart'
    show FushiRoleColors;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

export 'package:fushi/src/controls/control_layout_editor.dart'
    show controlLayoutEditorHintStyle;

/// 阅读器按钮图标：与顶栏渲染同一张表（`chrome.part.dart` 的 `_readerControlIcon`
/// 只是在这张表上按运行态换全屏 / 歌词两颗的图标）。
IconData readerControlItemIcon(ReaderControlItem item) {
  switch (item) {
    case ReaderControlItem.back:
      return FushiIcons.back;
    case ReaderControlItem.modeToggle:
      return FushiIcons.lyrics;
    case ReaderControlItem.navigation:
      return FushiIcons.bulletList;
    case ReaderControlItem.bookmarks:
      return FushiIcons.bookmark;
    case ReaderControlItem.jumpHistory:
      return FushiIcons.history;
    case ReaderControlItem.gallery:
      return FushiIcons.collections;
    case ReaderControlItem.statistics:
      return FushiIcons.statistics;
    case ReaderControlItem.studyTimer:
      return FushiIcons.timer;
    case ReaderControlItem.title:
      return FushiIcons.title;
    case ReaderControlItem.audiobook:
      return FushiIcons.audiobook;
    case ReaderControlItem.fullscreen:
      return FushiIcons.fullscreen;
    case ReaderControlItem.toolbars:
      return FushiIcons.webAssetOff;
    case ReaderControlItem.settings:
      return FushiIcons.settings;
    case ReaderControlItem.audiobookPrev:
      return FushiIcons.skipPrevious;
    case ReaderControlItem.audiobookPlayPause:
      return FushiIcons.play;
    case ReaderControlItem.audiobookNext:
      return FushiIcons.skipNext;
    case ReaderControlItem.audiobookSeekBack:
      return FushiIcons.replay10;
    case ReaderControlItem.audiobookSeekForward:
      return FushiIcons.forward10;
    case ReaderControlItem.audiobookFollow:
      return FushiIcons.link;
    case ReaderControlItem.floatingLyric:
      return FushiIcons.subtitles;
  }
}

String readerControlItemLabel(ReaderControlItem item) {
  switch (item) {
    case ReaderControlItem.back:
      return t.back;
    case ReaderControlItem.modeToggle:
      return t.lyrics_mode;
    case ReaderControlItem.navigation:
      return t.section_navigation;
    case ReaderControlItem.bookmarks:
      return t.reader_control_bookmarks;
    case ReaderControlItem.jumpHistory:
      return t.media_jump_history_title;
    case ReaderControlItem.gallery:
      return t.reader_gallery_tooltip;
    case ReaderControlItem.statistics:
      return t.reading_statistics;
    case ReaderControlItem.studyTimer:
      return t.shortcut_action_reader_toggle_study_clock;
    case ReaderControlItem.title:
      return t.reader_control_title;
    case ReaderControlItem.audiobook:
      return t.section_audiobook;
    case ReaderControlItem.fullscreen:
      return t.shortcut_action_global_toggle_fullscreen;
    case ReaderControlItem.toolbars:
      return t.reader_toolbars_hide;
    case ReaderControlItem.settings:
      return t.reader_settings_section;
    case ReaderControlItem.audiobookPrev:
      return t.prev_sentence;
    case ReaderControlItem.audiobookPlayPause:
      return t.reader_control_item_play_pause;
    case ReaderControlItem.audiobookNext:
      return t.next_sentence;
    case ReaderControlItem.audiobookSeekBack:
      return t.reader_control_item_seek_back;
    case ReaderControlItem.audiobookSeekForward:
      return t.reader_control_item_seek_forward;
    case ReaderControlItem.audiobookFollow:
      return t.audiobook_follow_audio;
    case ReaderControlItem.floatingLyric:
      return t.floating_lyric_toggle_action;
  }
}

String readerControlSlotLabel(ReaderControlSlot slot) {
  switch (slot) {
    case ReaderControlSlot.topLeft:
      return t.video_control_slot_top_left;
    case ReaderControlSlot.topCenter:
      return t.video_control_slot_top_center;
    case ReaderControlSlot.topRight:
      return t.video_control_slot_top_right;
    case ReaderControlSlot.bottomLeft:
      return t.video_control_slot_bottom_left;
    case ReaderControlSlot.bottomCenter:
      return t.video_control_slot_bottom_center;
    case ReaderControlSlot.bottomRight:
      return t.video_control_slot_bottom_right;
    case ReaderControlSlot.overflow:
      return t.reader_control_slot_overflow;
    case ReaderControlSlot.hidden:
      return t.reader_control_slot_hidden;
  }
}

/// 按钮布局编辑器（2026-10 重做，用户：「按钮排布也优化一下」）：上方是所见即所得
/// 的工具栏预览（按当前工具栏样式画悬浮胶囊或贴边整宽条，随编辑实时变化），下方
/// 是三区编辑——「常驻」（顶部左 / 书名 / 顶部右 / 底部工具栏左中右）、「更多菜单」
/// （⋯）、「隐藏」。每颗按钮是一枚胶囊 chip：
///  * 触屏长按拖、桌面直接拖，落到某区的某颗 chip 上 = 插到它前面，落在区的空白处
///    = 追加到末尾；
///  * 键盘：chip 可聚焦，Enter / 点击弹「移到…」菜单（各区 + 前移 / 后移）。
/// 必需项（返回 / 设置）进隐藏、返回进「更多」、书名进别处一律驳回并提示。
///
/// 写操作全部经 [ControlLayout.moveItem]（模型不变式在那里），改完立即回调
/// [onLayoutChanged]（宿主写偏好并通知开着的书重锚 chrome）。
class ReaderControlLayoutEditor extends StatelessWidget {
  const ReaderControlLayoutEditor({
    super.key,
    required this.layout,
    required this.onLayoutChanged,
    required this.isTouchControls,
    this.floating = true,
    this.compact = false,
    this.defaults,
  });

  final ReaderControlLayout layout;
  final Future<void> Function(ReaderControlLayout layout)? onLayoutChanged;
  final bool isTouchControls;

  /// 预览按悬浮工具栏（默认）还是贴边整宽条画。
  final bool floating;

  /// 预览按手机（窄窗）还是平板 / 桌面画。
  final bool compact;

  /// 「恢复默认」写回的布局；null 不显示该按钮。
  final ReaderControlLayout? defaults;

  static const List<ReaderControlSlot> _bottomSlots = <ReaderControlSlot>[
    ReaderControlSlot.bottomLeft,
    ReaderControlSlot.bottomCenter,
    ReaderControlSlot.bottomRight,
  ];

  void _move(
    BuildContext context,
    ReaderControlItem item,
    ReaderControlSlot target, {
    int? index,
  }) {
    final Future<void> Function(ReaderControlLayout)? changed = onLayoutChanged;
    if (changed == null) return;
    final String? reject = readerControlRejectionMessage(item, target);
    if (reject != null) {
      FushiToast.show(msg: reject, severity: ToastSeverity.warning);
      return;
    }
    final ControlLayout<ReaderControlSlot, ReaderControlItem> next = layout.core
        .moveItem(item, target, index: index);
    if (next == layout.core) return;
    unawaited(changed(ReaderControlLayout.fromCore(next)));
  }

  /// 按钮当前所在区（hidden = 已移除）。
  ReaderControlSlot _slotOf(ReaderControlItem item) => layout.core.slotOf(item);

  List<ReaderControlItem> _itemsIn(ReaderControlSlot slot) {
    if (slot == ReaderControlSlot.hidden) {
      return <ReaderControlItem>[
        for (final ReaderControlItem i in layout.core.removedItems)
          if (i != ReaderControlItem.title) i,
      ];
    }
    return layout
        .itemsIn(slot)
        .where((ReaderControlItem i) => i != ReaderControlItem.title)
        .toList();
  }

  Future<void> _showMoveMenu(
    BuildContext chipContext,
    ReaderControlItem item,
  ) async {
    final ReaderControlSlot current = _slotOf(item);
    final List<ReaderControlItem> siblings = _itemsIn(current);
    final int at = siblings.indexOf(item);
    await showControlLayoutMoveMenu<ReaderControlSlot>(
      chipContext: chipContext,
      current: current,
      hiddenSlot: ReaderControlSlot.hidden,
      itemIndex: at,
      siblingCount: siblings.length,
      editableSlots: <ReaderControlSlot>[
        ReaderControlSlot.topLeft,
        ReaderControlSlot.topRight,
        ..._bottomSlots,
        ReaderControlSlot.overflow,
        ReaderControlSlot.hidden,
      ],
      allSlots: ReaderControlSlot.values,
      canMoveToSlot: item.canMoveToSlot,
      slotStorageValue: (ReaderControlSlot s) => s.storageValue,
      zoneIcon: _zoneIcon,
      zoneLabel: _zoneLabel,
      onMove: (ReaderControlSlot target, {int? index}) =>
          _move(chipContext, item, target, index: index),
    );
  }

  static String _zoneLabel(ReaderControlSlot slot) => switch (slot) {
    ReaderControlSlot.overflow => t.reader_control_slot_overflow,
    ReaderControlSlot.hidden => t.reader_control_zone_hidden,
    _ => readerControlSlotLabel(slot),
  };

  static IconData _zoneIcon(ReaderControlSlot slot) => switch (slot) {
    ReaderControlSlot.topLeft ||
    ReaderControlSlot.topCenter ||
    ReaderControlSlot.topRight => FushiIcons.alignTop,
    ReaderControlSlot.overflow => FushiIcons.moreHoriz,
    ReaderControlSlot.hidden => FushiIcons.visibilityOff,
    _ => FushiIcons.alignBottom,
  };

  @override
  Widget build(BuildContext context) {
    final bool showsTitle = layout.showsTitle;
    Widget zone(ReaderControlSlot slot, {String? label}) =>
        ControlLayoutZoneRow<ReaderControlSlot, ReaderControlItem>(
          key: ValueKey<String>('reader-control-edit-slot-${slot.name}'),
          slot: slot,
          label: label ?? _zoneLabel(slot),
          icon: _zoneIcon(slot),
          margin: const EdgeInsets.symmetric(vertical: 3),
          items: _itemsIn(slot),
          touch: isTouchControls,
          chipKeyPrefix: 'reader-control-chip-',
          canMoveToSlot: (ReaderControlItem item, ReaderControlSlot s) =>
              item.canMoveToSlot(s),
          itemStorageValue: (ReaderControlItem item) => item.storageValue,
          itemIcon: readerControlItemIcon,
          itemLabel: readerControlItemLabel,
          isRequired: (ReaderControlItem item) => item.pinnedRequired,
          onDrop: (ReaderControlItem item, int? index) =>
              _move(context, item, slot, index: index),
          onChipActivate: _showMoveMenu,
        );
    final List<Widget> sections = <Widget>[
      _ReaderToolbarPreview(
        key: const ValueKey<String>('reader-control-editor-preview'),
        layout: layout,
        floating: floating,
        compact: compact,
      ),
      Text(
        t.reader_control_editor_drag_hint,
        style: controlLayoutEditorHintStyle(context),
      ),
      ControlLayoutZoneCard(
        title: t.reader_control_zone_pinned,
        hint: t.reader_control_zone_pinned_hint,
        tone: ReaderPanelCardTone.emphasis,
        children: <Widget>[
          zone(ReaderControlSlot.topLeft),
          _TitleSwitchRow(
            key: const ValueKey<String>('reader-control-edit-slot-topCenter'),
            value: showsTitle,
            onChanged: onLayoutChanged == null
                ? null
                : (bool v) => _move(
                    context,
                    ReaderControlItem.title,
                    v ? ReaderControlSlot.topCenter : ReaderControlSlot.hidden,
                  ),
          ),
          zone(ReaderControlSlot.topRight),
          ReaderPanelSectionLabel(
            t.reader_control_zone_bottom_toolbar,
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
          ),
          for (final ReaderControlSlot slot in _bottomSlots) zone(slot),
        ],
      ),
      ControlLayoutZoneCard(
        title: t.reader_control_slot_overflow,
        hint: t.reader_control_zone_overflow_hint,
        tone: ReaderPanelCardTone.neutral,
        children: <Widget>[zone(ReaderControlSlot.overflow, label: '')],
      ),
      ControlLayoutZoneCard(
        title: t.reader_control_zone_hidden,
        hint: t.reader_control_zone_hidden_hint,
        tone: ReaderPanelCardTone.neutral,
        children: <Widget>[zone(ReaderControlSlot.hidden, label: '')],
      ),
      if (defaults != null && onLayoutChanged != null)
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: FushiTextButton.icon(
            key: const ValueKey<String>('reader-control-restore-defaults'),
            onPressed: () => unawaited(onLayoutChanged!(defaults!)),
            icon: const FushiIcon(FushiIcons.restart),
            label: Text(t.reader_control_restore_defaults),
          ),
        ),
    ];
    return ControlLayoutZoneEditorScaffold(sections: sections);
  }
}

/// 驳回提示（null = 允许）。纯函数，编辑器与测试共用。
String? readerControlRejectionMessage(
  ReaderControlItem item,
  ReaderControlSlot target,
) {
  if (item.pinnedRequired && target == ReaderControlSlot.hidden) {
    return t.reader_control_reject_required;
  }
  if (item == ReaderControlItem.title ||
      target == ReaderControlSlot.topCenter) {
    if (!item.canMoveToSlot(target)) return t.reader_control_reject_title;
  }
  if (!item.canMoveToSlot(target)) return t.video_control_reject_unavailable;
  return null;
}

/// 书名开关（顶栏中间只放书名，书名只能开 / 关）。
class _TitleSwitchRow extends StatelessWidget {
  const _TitleSwitchRow({super.key, required this.value, this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: <Widget>[
          const FushiIcon(FushiIcons.title, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(t.reader_control_show_title)),
          FushiSwitch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

/// 所见即所得预览：一张缩略书页，按工具栏样式画顶部 / 底部 chrome（按钮只读）。
class _ReaderToolbarPreview extends StatelessWidget {
  const _ReaderToolbarPreview({
    super.key,
    required this.layout,
    required this.floating,
    required this.compact,
  });

  final ReaderControlLayout layout;
  final bool floating;
  final bool compact;

  FushiToolbarItem _item(ReaderControlItem i) => FushiToolbarItem(
    icon: readerControlItemIcon(i),
    label: readerControlItemLabel(i),
    onPressed: null,
  );

  List<FushiToolbarItem> _items(ReaderControlSlot slot) => <FushiToolbarItem>[
    for (final ReaderControlItem i in layout.itemsIn(slot))
      if (i != ReaderControlItem.title) _item(i),
  ];

  @override
  Widget build(BuildContext context) {
    final List<FushiToolbarItem> overflow = _items(ReaderControlSlot.overflow);
    final List<List<FushiToolbarItem>> bottom = <List<FushiToolbarItem>>[
      _items(ReaderControlSlot.bottomLeft),
      _items(ReaderControlSlot.bottomCenter),
      _items(ReaderControlSlot.bottomRight),
    ];
    final bool hasBottom = bottom.any(
      (List<FushiToolbarItem> g) => g.isNotEmpty,
    );
    final String title = layout.showsTitle ? t.reader_control_title : '';
    final Widget top = floating
        ? FushiFloatingTopBar(
            leading: _items(ReaderControlSlot.topLeft),
            title: title,
            titleBacking: true,
            actions: <List<FushiToolbarItem>>[
              _items(ReaderControlSlot.topRight),
            ],
            overflow: overflow,
            // 槽位预览：「更多」槽里的按钮恒画在 ⋯ 里，与实际阅读器的按宽度
            // 自适应无关（编辑的是槽位归属，不是此刻放不放得下）。
            adaptiveOverflow: false,
          )
        : _DockedPreviewBar(
            leading: _items(ReaderControlSlot.topLeft),
            title: title,
            trailing: <FushiToolbarItem>[
              ..._items(ReaderControlSlot.topRight),
              if (overflow.isNotEmpty)
                FushiToolbarItem(
                  icon: FushiIcons.more,
                  label: t.reader_control_slot_overflow,
                  onPressed: null,
                ),
            ],
          );
    final Widget? bottomBar = !hasBottom
        ? null
        : floating
        // 与阅读器真底栏同形：纯图标、一组排开不画组间分隔。
        ? FushiFloatingToolbar(
            groups: <List<FushiToolbarItem>>[
              <FushiToolbarItem>[
                for (final List<FushiToolbarItem> g in bottom) ...g,
              ],
            ],
          )
        : _DockedPreviewBar(
            leading: bottom[0],
            center: bottom[1],
            trailing: bottom[2],
          );
    final Color paper = FushiRoleColors.of(context).groupedSurface;
    final Widget page = ClipRRect(
      borderRadius: const BorderRadius.all(Radius.circular(20)),
      child: ColoredBox(
        color: paper,
        child: Padding(
          padding: EdgeInsets.all(floating ? 8 : 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              top,
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 18, vertical: 18),
                child: ControlStageTextLines(),
              ),
              if (bottomBar != null)
                floating ? Center(child: bottomBar) : bottomBar,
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

/// 贴边样式预览条：整宽实体条，左 / 中 / 右三组图标。
class _DockedPreviewBar extends StatelessWidget {
  const _DockedPreviewBar({
    this.leading = const <FushiToolbarItem>[],
    this.center = const <FushiToolbarItem>[],
    this.trailing = const <FushiToolbarItem>[],
    this.title = '',
  });

  final List<FushiToolbarItem> leading;
  final List<FushiToolbarItem> center;
  final List<FushiToolbarItem> trailing;
  final String title;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color fg = ControlEditorStyle.of(context).icon;
    Widget icons(List<FushiToolbarItem> items) => Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final FushiToolbarItem i in items)
          Padding(
            padding: const EdgeInsets.all(10),
            child: FushiIcon(i.icon, color: fg, size: 22),
          ),
      ],
    );
    return ColoredBox(
      color: theme.colorScheme.surfaceContainer,
      child: SizedBox(
        height: 48,
        child: Row(
          children: <Widget>[
            icons(leading),
            Expanded(
              child: center.isNotEmpty
                  ? Center(child: icons(center))
                  : Text(
                      title,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(color: fg),
                    ),
            ),
            icons(trailing),
          ],
        ),
      ),
    );
  }
}

/// 设置页里的完整编辑器：顶部「手机 / 平板与桌面」目标切换（默认按当前窗口），
/// 分别读写两份布局；下面是 [ReaderControlLayoutEditor]。
class ReaderControlLayoutTargetEditor extends StatelessWidget {
  const ReaderControlLayoutTargetEditor({
    super.key,
    required this.read,
    required this.write,
    required this.floating,
    required this.isTouchControls,
  });

  /// 读某个目标（compact = 手机）当前的布局。
  final ReaderControlLayout Function(bool compact) read;

  /// 写某个目标的布局（宿主写偏好 + 通知开着的书）。
  final Future<void> Function(bool compact, ReaderControlLayout layout) write;
  final bool floating;
  final bool isTouchControls;

  @override
  Widget build(BuildContext context) {
    return ControlLayoutTargetSwitcher(
      initialCompact: (Size size) => size.width < kReaderControlCompactWidth,
      keyPrefix: 'reader-control-target',
      builder: (BuildContext context, bool compact, VoidCallback refresh) =>
          ReaderControlLayoutEditor(
            key: ValueKey<bool>(compact),
            layout: read(compact),
            compact: compact,
            floating: floating,
            isTouchControls: isTouchControls,
            defaults: compact
                ? ReaderControlLayout.compactDefaults
                : ReaderControlLayout.defaults,
            onLayoutChanged: (ReaderControlLayout next) async {
              await write(compact, next);
              refresh();
            },
          ),
    );
  }
}
