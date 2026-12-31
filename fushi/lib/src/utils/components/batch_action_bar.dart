import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_counter_text.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_intrinsic_size.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_placement.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// 一个批量动作的定义：底部批量操作栏（[BatchActionBar]）与多选态右键的
/// 批量菜单（`showBatchItemActions`，#4b）共用这一份，不各写一套可用态判据。
@immutable
class BatchAction {
  const BatchAction({
    required this.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.enabled = true,
    this.disabledReason,
    this.destructive = false,
  });

  /// 操作栏按钮的 widget key（测试与焦点定位靠它）。
  final String key;
  final String label;
  final IconData icon;
  final VoidCallback onPressed;

  /// 当前选中集能不能做这件事；批量菜单只列可用的项。
  final bool enabled;

  /// 不可用而用户看不出为什么时的一句说明：操作栏里跟在悬停 / 长按提示后面，收进「⋯」时是
  /// 菜单项的第二行。
  final String? disabledReason;

  /// 不可用时的说明；可用时为 null。
  String? get unavailableNote => enabled ? null : disabledReason;

  /// 删除类：操作栏按钮用错误色，批量菜单排进危险段。
  final bool destructive;
}

/// 操作栏图标字号与四周留白：合起来是 48 的命中区（底部浮动工具栏命中区 ≥48dp 的
/// 硬规则）。
const double _kIconSize = 20;
const double _kIconPadding = 14;
const double _kSlot = _kIconSize + 2 * _kIconPadding;

/// 文字按钮的左右留白：390 宽的手机上「全选」「反选」还能用文字。
const double _kTextPadding = 10;

/// 批量操作栏：多选态下浮在页面底部的那条「退出 · 全选 | 反选 · 已选 N · 若干动作」。
///
/// 所有多选表面共用这一份（书架、视频库、下载任务、词典、字体、字幕候选…）。动作只收
/// 数据（[BatchAction]），摆放由本组件定：放得下就全平铺，放不下从后往前收进「⋯」；
/// 「全选」「反选」始终在外面，地方不够时先从文字换成图标。
///
/// 外观：
/// - Fushi：四颗实色胶囊（退出 / 全选反选 / 数量 / 动作），从底部弹入；
/// - Apple：一条玻璃胶囊（Mail / Photos 选择模式底栏）；
/// - 墨水屏：贴底整条 + 上边框（阴影与半透明在灰阶下都会糊成脏边）。
class BatchActionBar extends StatelessWidget {
  const BatchActionBar({
    required this.selectedCount,
    required this.onSelectAll,
    required this.onInvertSelection,
    required this.actions,
    this.onExit,
    super.key,
  });

  /// 当前选中总数，渲染为 `t.batch_selected_count`。
  final int selectedCount;

  /// 「全选」：各表面按自己的可见集合语义实现（只选可见项，不含被筛选隐藏的）。
  final VoidCallback onSelectAll;

  /// 「反选」：同样以可见集合为域。
  final VoidCallback onInvertSelection;

  /// 动作，按重要程度从前往后（危险的放最后）。
  final List<BatchAction> actions;

  /// 退出多选；null = 这个表面没有单独的多选态（取消勾选就退出）。
  final VoidCallback? onExit;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double gap = tokens.spacing.gap;
    if (isEinkTheme(context)) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceContainer,
          border: Border(top: BorderSide(color: scheme.outlineVariant)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: gap),
            child: _BarLayout(bar: this, group: _bare),
          ),
        ),
      );
    }
    // 浮动条与屏幕边缘 / 内容之间留 12 的空隙（Apple 底栏与 MD3 浮动工具条同口径）。
    const EdgeInsets outer = EdgeInsets.fromLTRB(12, 4, 12, 12);
    if (isGlassDesign(context)) {
      final Color label = appleColorsOf(context).label;
      return SafeArea(
        top: false,
        child: Padding(
          padding: outer,
          child: FushiMenuClearance(
            child: GlassContainer(
              useOwnLayer: true,
              quality: fushiGlassQuality(context, prominent: true),
              settings: fushiClearGlassSettings(context, bar: true),
              shape: const LiquidRoundedSuperellipse(
                borderRadius: (_kSlot + 4) / 2,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: _kSlot + 4),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: gap / 2),
                  child: DefaultTextStyle.merge(
                    style: TextStyle(color: label),
                    child: _BarLayout(bar: this, group: _bare),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: fushiMotionDuration(context, FushiMotion.long),
      // 位移走 spatial 弹簧形状（带回弹），透明度走 effects 形状（不过冲）
      // ——透明度不跟位移共用 spatial 轨迹（HBK-AUDIT-023）。
      builder: (BuildContext context, double t, Widget? child) => Opacity(
        opacity: FushiMotion.enter.transform(t).clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(0, (1 - FushiMotion.release.transform(t)) * 24),
          child: child,
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: outer,
          child: FushiMenuClearance(
            child: _BarLayout(
              bar: this,
              // 数量也要有底：栏浮在封面上，没有底读不清。
              group: (Widget child) => DecoratedBox(
                decoration: fushiFloatingPillDecoration(
                  context,
                  color: scheme.surfaceContainerHigh,
                ),
                child: Material(type: MaterialType.transparency, child: child),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static Widget _bare(Widget child) => child;
}

/// 栏里的四组按可用宽摆放；[group] 给每组套底。
class _BarLayout extends StatelessWidget {
  const _BarLayout({required this.bar, required this.group});

  final BatchActionBar bar;
  final Widget Function(Widget child) group;

  static double _textWidth(BuildContext context, String text, TextStyle style) {
    final TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final double width = painter.width.ceilToDouble();
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme type = Theme.of(context).textTheme;
    final double gap = FushiDesignTokens.of(context).spacing.gap;
    final TextStyle labelStyle = type.labelLarge ?? const TextStyle();
    final TextStyle countStyle = (type.labelLarge ?? const TextStyle())
        .copyWith(fontWeight: FontWeight.w600);
    final String count = t.batch_selected_count(n: bar.selectedCount);
    final double countWidth =
        _textWidth(context, count, countStyle) + 2 * 12 + 2;
    final double textButtons =
        math.max(
          _kSlot,
          _textWidth(context, t.batch_select_all, labelStyle) +
              2 * _kTextPadding,
        ) +
        math.max(
          _kSlot,
          _textWidth(context, t.batch_invert_selection, labelStyle) +
              2 * _kTextPadding,
        ) +
        2;
    final double exit = bar.onExit == null ? 0 : _kSlot + gap;
    // 宽度够不够要到布局时才知道；固有尺寸由外层回答，放进对话框才不崩。
    return FushiIntrinsicSize(
      width:
          exit +
          textButtons +
          2 * gap +
          countWidth +
          bar.actions.length * _kSlot,
      minWidth: exit + 2 * _kSlot + math.min(2, bar.actions.length) * _kSlot,
      height: _kSlot,
      fillsBoundedWidth: true,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double width = constraints.maxWidth;
          double room(double select) =>
              width - exit - select - gap - countWidth - gap;
          // 文字放不下「一个动作 + ⋯」就换图标。
          final int wanted = math.min(2, bar.actions.length);
          final bool text =
              !isGlassDesign(context) && room(textButtons) >= wanted * _kSlot;
          final double select = text ? textButtons : 2 * _kSlot;
          // 前两个动作总在外面；再窄就让数量缩小，不把动作全藏进「⋯」。
          final int slots = math.max(wanted, (room(select) / _kSlot).floor());
          final bool overflow = bar.actions.length > slots;
          final int shown = overflow ? slots - 1 : bar.actions.length;
          final double trailing = (shown + (overflow ? 1 : 0)) * _kSlot;
          // 两侧都不超过一半时数量严格居中，否则夹在两侧剩下的空当中间。
          final bool centered =
              math.max(exit + select, trailing) * 2 + 2 * gap + countWidth <=
              width;
          final Widget leading = Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (bar.onExit case final VoidCallback onExit) ...<Widget>[
                group(
                  _icon(
                    key: 'batch_exit',
                    icon: FushiIcons.close,
                    label: MaterialLocalizations.of(context).closeButtonTooltip,
                    onTap: onExit,
                  ),
                ),
                SizedBox(width: gap),
              ],
              group(_select(text, labelStyle)),
            ],
          );
          final Widget middle = group(
            SizedBox(
              height: _kSlot,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Center(
                  widthFactor: 1,
                  child: FushiCounterText(count, style: countStyle),
                ),
              ),
            ),
          );
          final Widget? end = bar.actions.isEmpty
              ? null
              : group(_actions(context, shown));
          return Row(
            children: centered
                ? <Widget>[
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        heightFactor: 1,
                        child: leading,
                      ),
                    ),
                    middle,
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        heightFactor: 1,
                        child: end,
                      ),
                    ),
                  ]
                : <Widget>[
                    leading,
                    Expanded(
                      child: Center(
                        heightFactor: 1,
                        child: FittedBox(fit: BoxFit.scaleDown, child: middle),
                      ),
                    ),
                    ?end,
                  ],
          );
        },
      ),
    );
  }

  Widget _select(bool text, TextStyle labelStyle) => Row(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      if (text) ...<Widget>[
        _text(
          'batch_select_all',
          t.batch_select_all,
          labelStyle,
          bar.onSelectAll,
        ),
        _text(
          'batch_invert_selection',
          t.batch_invert_selection,
          labelStyle,
          bar.onInvertSelection,
        ),
      ] else ...<Widget>[
        _icon(
          key: 'batch_select_all',
          icon: FushiIcons.selectAll,
          label: t.batch_select_all,
          onTap: bar.onSelectAll,
        ),
        _icon(
          key: 'batch_invert_selection',
          icon: FushiIcons.swapVert,
          label: t.batch_invert_selection,
          onTap: bar.onInvertSelection,
        ),
      ],
    ],
  );

  Widget _actions(BuildContext context, int shown) {
    final Color error = Theme.of(context).colorScheme.error;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final BatchAction action in bar.actions.take(shown))
          _icon(
            key: action.key,
            icon: action.icon,
            label: switch (action.unavailableNote) {
              final String note => '${action.label}\n$note',
              null => action.label,
            },
            onTap: action.onPressed,
            enabled: action.enabled,
            color: action.destructive ? error : null,
          ),
        if (shown < bar.actions.length)
          FushiOverflowMenu<BatchAction>(
            key: const ValueKey<String>('batch_more'),
            tooltip: MaterialLocalizations.of(context).showMenuTooltip,
            iconSize: _kIconSize,
            padding: const EdgeInsets.all(_kIconPadding),
            onSelected: (BatchAction action) => action.onPressed(),
            items: <PopupMenuEntry<BatchAction>>[
              for (final BatchAction action in bar.actions.skip(shown))
                FushiPopupMenuItem<BatchAction>(
                  key: ValueKey<String>(action.key),
                  value: action,
                  enabled: action.enabled,
                  icon: action.icon,
                  label: action.label,
                  detail: action.unavailableNote,
                  color: action.destructive ? error : null,
                ),
            ],
          ),
      ],
    );
  }

  static Widget _text(
    String key,
    String label,
    TextStyle style,
    VoidCallback onPressed,
  ) => FushiTextButton(
    key: ValueKey<String>(key),
    style: TextButton.styleFrom(
      minimumSize: const Size(_kSlot, _kSlot),
      padding: const EdgeInsets.symmetric(horizontal: _kTextPadding),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: style,
    ),
    onPressed: onPressed,
    child: Text(label, maxLines: 1, softWrap: false),
  );

  static Widget _icon({
    required String key,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool enabled = true,
    Color? color,
  }) => FushiIconButton(
    key: ValueKey<String>(key),
    icon: icon,
    tooltip: label,
    enabled: enabled,
    enabledColor: color,
    size: _kIconSize,
    padding: const EdgeInsets.all(_kIconPadding),
    onTap: onTap,
  );
}
