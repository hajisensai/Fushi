/// 区域卡片式按钮布局编辑器的共享骨架（阅读器 / 漫画 / 歌词模式共用）。
///
/// 三套编辑器都采用「顶部所见即所得预览 + 下方若干区卡片（[ControlLayoutZoneCard]）+
/// 胶囊 chip 拖放 / 键盘菜单」的交互模型，外观完全遵循现有 [ReaderPanelCard]、
/// [FushiRoleColors] 与 [FushiMotion]（Apple / Material 双外观均由底层组件自然承载）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/controls/drag_auto_scroll_region.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart'
    show FushiRoleColors;
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 按钮移动菜单里的一行（图标 + 文案）。
class ControlLayoutMenuRow extends StatelessWidget {
  const ControlLayoutMenuRow({
    super.key,
    required this.icon,
    required this.label,
  });

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      FushiIcon(icon, size: 20),
      const SizedBox(width: 12),
      Flexible(child: Text(label)),
    ],
  );
}

/// 弹出胶囊 chip 的「前移 / 后移 / 移到…」菜单，并将用户选择回调给 [onMove]。
Future<void> showControlLayoutMoveMenu<S>({
  required BuildContext chipContext,
  required S current,
  required S hiddenSlot,
  required int itemIndex,
  required int siblingCount,
  required Iterable<S> editableSlots,
  required Iterable<S> allSlots,
  required bool Function(S slot) canMoveToSlot,
  required String Function(S slot) slotStorageValue,
  required IconData Function(S slot) zoneIcon,
  required String Function(S slot) zoneLabel,
  required void Function(S target, {int? index}) onMove,
}) async {
  final String? choice = await showFushiMenu<String>(
    context: chipContext,
    positionBuilder: fushiMenuAnchorPosition(chipContext),
    items: <PopupMenuEntry<String>>[
      if (current != hiddenSlot && itemIndex > 0)
        PopupMenuItem<String>(
          value: 'earlier',
          child: ControlLayoutMenuRow(
            icon: FushiIcons.arrowUp,
            label: t.reader_control_move_earlier,
          ),
        ),
      if (current != hiddenSlot &&
          itemIndex >= 0 &&
          itemIndex < siblingCount - 1)
        PopupMenuItem<String>(
          value: 'later',
          child: ControlLayoutMenuRow(
            icon: FushiIcons.arrowDown,
            label: t.reader_control_move_later,
          ),
        ),
      const PopupMenuDivider(),
      for (final S slot in editableSlots)
        if (slot != current)
          PopupMenuItem<String>(
            value: slotStorageValue(slot),
            enabled: canMoveToSlot(slot),
            child: ControlLayoutMenuRow(
              icon: zoneIcon(slot),
              label: '${t.reader_control_move_to} · ${zoneLabel(slot)}',
            ),
          ),
    ],
  );
  if (choice == null || !chipContext.mounted) return;
  if (choice == 'earlier') {
    onMove(current, index: itemIndex - 1);
  } else if (choice == 'later') {
    onMove(current, index: itemIndex + 1);
  } else {
    for (final S s in allSlots) {
      if (slotStorageValue(s) == choice) onMove(s);
    }
  }
}

/// 区域卡片式编辑器的外层容器：自动边缘滚动 + 统一文字色 + 错峰入场列布局。
class ControlLayoutZoneEditorScaffold extends StatelessWidget {
  const ControlLayoutZoneEditorScaffold({super.key, required this.sections});

  final List<Widget> sections;

  @override
  Widget build(BuildContext context) {
    // Wn1SZdlyhl：拖拽时外层设置列表收不到滚动手势，拖到视口边缘自动滚。
    return DragAutoScrollRegion(
      child: DefaultTextStyle.merge(
        style: TextStyle(color: FushiRoleColors.of(context).label),
        child: FushiEntranceScope(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (int i = 0; i < sections.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(height: 12),
                readerPanelStagger(i, sections[i]),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 一个区（标题 + 说明 + 若干放置行）。M3E 常驻区是 primaryContainer 饱和色块。
class ControlLayoutZoneCard extends StatelessWidget {
  const ControlLayoutZoneCard({
    super.key,
    required this.title,
    required this.hint,
    required this.tone,
    required this.children,
  });

  final String title;
  final String hint;
  final ReaderPanelCardTone tone;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color fg = ReaderPanelCard.foregroundFor(context, tone);
    return ReaderPanelCard(
      tone: tone,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              color: fg,
              fontWeight: FontWeight.w800,
            ),
          ),
          Text(
            hint,
            style: theme.textTheme.bodySmall?.copyWith(
              color: fg.withValues(alpha: 0.72),
            ),
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }
}

/// 一个槽位的放置面：可选子槽位标题 + 胶囊 chip 流。
/// 落在 chip 上 = 插到它前面；落在空白 = 追加到末尾。拖动悬停时区底高亮（动画）。
class ControlLayoutZoneRow<S, I extends Object> extends StatelessWidget {
  const ControlLayoutZoneRow({
    super.key,
    required this.slot,
    required this.items,
    required this.touch,
    required this.chipKeyPrefix,
    required this.canMoveToSlot,
    required this.itemStorageValue,
    required this.itemIcon,
    required this.itemLabel,
    required this.isRequired,
    required this.onDrop,
    required this.onChipActivate,
    this.label = '',
    this.icon,
    this.margin = EdgeInsets.zero,
  });

  final S slot;
  final List<I> items;
  final bool touch;
  final String chipKeyPrefix;
  final bool Function(I item, S slot) canMoveToSlot;
  final String Function(I item) itemStorageValue;
  final IconData Function(I item) itemIcon;
  final String Function(I item) itemLabel;

  /// 必需按钮（返回 / 设置……，不能移除）：胶囊画强调描边。
  final bool Function(I item) isRequired;
  final void Function(I item, int? index) onDrop;
  final Future<void> Function(BuildContext chipContext, I item) onChipActivate;
  final String label;
  final IconData? icon;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color accent = FushiRoleColors.of(context).accent;
    return DragTarget<I>(
      onWillAcceptWithDetails: (DragTargetDetails<I> d) =>
          canMoveToSlot(d.data, slot),
      onAcceptWithDetails: (DragTargetDetails<I> d) => onDrop(d.data, null),
      builder:
          (BuildContext context, List<I?> candidates, List<dynamic> rejected) {
            final bool hovering = candidates.isNotEmpty;
            final Widget chipArea = FushiAnimatedSize(
              duration: fushiMotionDuration(context, FushiMotion.short),
              curve: FushiMotion.standard,
              alignment: Alignment.topLeft,
              child: items.isEmpty
                  ? SizedBox(
                      height: 40,
                      child: Center(
                        child: FushiIcon(
                          FushiIcons.add,
                          color: accent.withValues(alpha: 0.5),
                        ),
                      ),
                    )
                  : Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: <Widget>[
                        for (int i = 0; i < items.length; i++)
                          DragTarget<I>(
                            onWillAcceptWithDetails: (DragTargetDetails<I> d) =>
                                d.data != items[i] &&
                                canMoveToSlot(d.data, slot),
                            onAcceptWithDetails: (DragTargetDetails<I> d) =>
                                onDrop(d.data, i),
                            builder:
                                (
                                  BuildContext context,
                                  List<I?> c,
                                  List<dynamic> r,
                                ) => ControlLayoutDraggableChip<I>(
                                  key: ValueKey<String>(
                                    '$chipKeyPrefix${itemStorageValue(items[i])}',
                                  ),
                                  item: items[i],
                                  icon: itemIcon(items[i]),
                                  label: itemLabel(items[i]),
                                  isRequired: isRequired(items[i]),
                                  touch: touch,
                                  insertMarker: c.isNotEmpty,
                                  onActivate: onChipActivate,
                                ),
                          ),
                      ],
                    ),
            );
            return AnimatedContainer(
              duration: fushiMotionDuration(context, FushiMotion.short),
              curve: FushiMotion.standard,
              margin: margin,
              padding: const EdgeInsets.all(6),
              decoration: ShapeDecoration(
                color: hovering
                    ? accent.withValues(alpha: 0.14)
                    : accent.withValues(alpha: 0),
                shape: RoundedRectangleBorder(
                  borderRadius: const BorderRadius.all(Radius.circular(16)),
                  side: BorderSide(
                    color: rejected.isNotEmpty
                        ? theme.colorScheme.error
                        : hovering
                        ? accent
                        : accent.withValues(alpha: 0),
                    width: 1.5,
                  ),
                ),
              ),
              child: label.isEmpty
                  ? chipArea
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.only(left: 2, bottom: 4),
                          child: Row(
                            children: <Widget>[
                              if (icon != null) ...<Widget>[
                                FushiIcon(icon!, size: 16),
                                const SizedBox(width: 6),
                              ],
                              Text(
                                label,
                                style: theme.textTheme.labelMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        chipArea,
                      ],
                    ),
            );
          },
    );
  }
}

/// 一颗可拖动、可聚焦（Enter / 点击弹菜单）的按钮胶囊。
class ControlLayoutDraggableChip<I extends Object> extends StatelessWidget {
  const ControlLayoutDraggableChip({
    super.key,
    required this.item,
    required this.icon,
    required this.label,
    required this.isRequired,
    required this.touch,
    required this.insertMarker,
    required this.onActivate,
  });

  final I item;
  final IconData icon;
  final String label;
  final bool isRequired;
  final bool touch;
  final bool insertMarker;
  final Future<void> Function(BuildContext chipContext, I item) onActivate;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double maxWidth = constraints.maxWidth;
        final Widget chip = ControlLayoutChipFace(
          icon: icon,
          label: label,
          isRequired: isRequired,
          insertMarker: insertMarker,
        );
        // 拖动反馈画在 Overlay 里，拿到的是无界宽度；胶囊内的文字可收缩（Flexible），
        // 无界时会断言——给反馈层套上源胶囊同样的最大宽度。
        final Widget feedback = Material(
          type: MaterialType.transparency,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: maxWidth.isFinite ? maxWidth : 320,
            ),
            child: Transform.scale(
              scale: 1.06,
              child: ControlLayoutChipFace(
                icon: icon,
                label: label,
                isRequired: isRequired,
                lifted: true,
              ),
            ),
          ),
        );
        final Widget ghost = Opacity(opacity: 0.35, child: chip);
        final DragAutoScrollRegionState? autoScroll =
            DragAutoScrollRegion.maybeOf(context);
        final Widget draggable = touch
            ? LongPressDraggable<I>(
                data: item,
                feedback: feedback,
                childWhenDragging: ghost,
                onDragUpdate: (DragUpdateDetails d) =>
                    autoScroll?.updateDrag(d.globalPosition),
                onDragEnd: (DraggableDetails _) => autoScroll?.endDrag(),
                onDraggableCanceled: (Velocity _, Offset __) =>
                    autoScroll?.endDrag(),
                child: chip,
              )
            : Draggable<I>(
                data: item,
                feedback: feedback,
                childWhenDragging: ghost,
                onDragUpdate: (DragUpdateDetails d) =>
                    autoScroll?.updateDrag(d.globalPosition),
                onDragEnd: (DraggableDetails _) => autoScroll?.endDrag(),
                onDraggableCanceled: (Velocity _, Offset __) =>
                    autoScroll?.endDrag(),
                child: chip,
              );
        return Builder(
          builder: (BuildContext chipContext) => FushiPressScale(
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: () => unawaited(onActivate(chipContext, item)),
                child: Semantics(button: true, label: label, child: draggable),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 胶囊本体：chip 底色 + 与它配对的前景 + 图标 + 短标签；必需按钮多一圈强调描边。
class ControlLayoutChipFace extends StatelessWidget {
  const ControlLayoutChipFace({
    super.key,
    required this.icon,
    required this.label,
    required this.isRequired,
    this.insertMarker = false,
    this.lifted = false,
  });

  final IconData icon;
  final String label;
  final bool isRequired;
  final bool insertMarker;
  final bool lifted;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final Color bg = roles.chipSurface;
    final Color fg = roles.onChipSurface;
    final Color marker = roles.accent;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        AnimatedContainer(
          duration: fushiMotionDuration(context, FushiMotion.short),
          width: insertMarker ? 3 : 0,
          height: 28,
          margin: EdgeInsets.only(right: insertMarker ? 4 : 0),
          decoration: ShapeDecoration(
            color: marker,
            shape: const StadiumBorder(),
          ),
        ),
        // 长文案（窄槽 / 长译文）在槽宽内收缩、单行省略，而不是撑破 Row。
        Flexible(
          child: Container(
            constraints: const BoxConstraints(minHeight: 36),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: ShapeDecoration(
              color: bg,
              shape: StadiumBorder(
                side: isRequired
                    ? BorderSide(color: marker.withValues(alpha: 0.6))
                    : BorderSide.none,
              ),
              shadows: lifted
                  ? <BoxShadow>[
                      BoxShadow(
                        color: theme.colorScheme.shadow.withValues(alpha: 0.25),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : const <BoxShadow>[],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                FushiIcon(icon, size: 18, color: fg),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(color: fg),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 手机 / 平板桌面两套目标切换壳：顶部 [ReaderPanelTabs] + [AnimatedSwitcher]。
class ControlLayoutTargetSwitcher extends StatefulWidget {
  const ControlLayoutTargetSwitcher({
    super.key,
    required this.initialCompact,
    required this.keyPrefix,
    required this.builder,
  });

  final bool Function(Size viewportSize) initialCompact;
  final String keyPrefix;
  final Widget Function(
    BuildContext context,
    bool compact,
    VoidCallback refresh,
  )
  builder;

  @override
  State<ControlLayoutTargetSwitcher> createState() =>
      _ControlLayoutTargetSwitcherState();
}

class _ControlLayoutTargetSwitcherState
    extends State<ControlLayoutTargetSwitcher> {
  bool? _compact;

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final bool compact = _compact ??= widget.initialCompact(
      MediaQuery.sizeOf(context),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ReaderPanelTabs<bool>(
          padding: const EdgeInsets.only(bottom: 12),
          tabs: <ReaderPanelTab<bool>>[
            ReaderPanelTab<bool>(
              value: true,
              label: t.reader_control_layout_target_compact,
              icon: FushiIcons.phone,
              key: ValueKey<String>('${widget.keyPrefix}-compact'),
            ),
            ReaderPanelTab<bool>(
              value: false,
              label: t.reader_control_layout_target_wide,
              icon: FushiIcons.laptop,
              key: ValueKey<String>('${widget.keyPrefix}-wide'),
            ),
          ],
          selected: compact,
          onChanged: (bool v) => setState(() => _compact = v),
        ),
        AnimatedSwitcher(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          switchInCurve: FushiMotion.enter,
          switchOutCurve: FushiMotion.exit,
          child: widget.builder(context, compact, _refresh),
        ),
      ],
    );
  }
}
