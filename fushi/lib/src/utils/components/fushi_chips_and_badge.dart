import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_touch_target_padding.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

class FushiSelectableChip extends StatelessWidget {
  const FushiSelectableChip({
    required this.label,
    required this.selected,
    required this.onSelected,
    super.key,
    this.avatar,
    this.leadingIcon,
    this.tooltip,
    this.focusId,
    this.allowLabelOverflow = false,
    this.iconOnly = false,
  });

  final String label;
  final bool selected;
  final ValueChanged<bool>? onSelected;
  final Widget? avatar;
  final IconData? leadingIcon;
  final String? tooltip;
  final FushiFocusId? focusId;

  /// 仅图标模式（TODO-640）：置 true 时 chip 只渲染 [leadingIcon]、不显示文字标签，
  /// 把横排「图标 + 文字」压成紧凑「纯图标」（解决顶栏挤不下 / 显示不全）。文字说明
  /// 通过 hover / 长按 [Tooltip] 呈现：未显式传 [tooltip] 时回退用 [label] 作 tooltip，
  /// 保证图标语义可读。需要 [leadingIcon] 非空（否则退化为普通文字 chip）。

  /// 默认 false：标签单行 + 省略号（标签筛选条等密集横排，宽度受限时优先省略）。
  /// 置 true：标签不省略、按固有宽度完整渲染（横滑分类条等空间充裕、标签必须可读的
  /// 场景，如视频设置顶部分类条 TODO-556）。Material [ChoiceChip] 给 label 的约束
  /// 上界由 chip 自身布局推导（即便在横向无界滚动里也是有限值），故单纯靠无界宽度无法
  /// 避免省略；改 [Text.overflow] 为 visible + softWrap:false 才能让 chip 随固有宽度撑开。
  final bool allowLabelOverflow;

  /// 见构造器：仅图标模式（TODO-640），需 [leadingIcon] 非空才生效。
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    // E-ink：容器色双双塌缩到页面底色/前景，于是选中态既没有填充差异、边框还
    // 变成了底色——选中的 chip 比未选中的更没有边，是个负信号。反色填充是墨水
    // 屏上唯一稳定可辨的选中通道（与 segmentedButtonTheme / chipTheme 的处理
    // 同源）。
    // MD3（2026-10-04 chip 统一）：全胶囊、未选中 surfaceContainerHigh 柔和填充
    // 无描边，选中 secondaryContainer + 对勾（MD3 filter chip），与全胶囊按钮、
    // 填充输入框同一语言。
    final Color selectedFill = eink
        ? colors.onSurface
        : colors.secondaryContainer;
    final Color foreground = selected
        ? (eink ? colors.surface : colors.onSecondaryContainer)
        : tokens.surfaces.onSurface;
    // 仅图标模式（TODO-640）：图标当作 chip 的 label（不再放进 avatar + 文字），
    // chip 收成正方裸图标；需 leadingIcon 非空才生效，否则退化为普通文字 chip。
    final bool effectiveIconOnly = iconOnly && leadingIcon != null;
    final Widget? baseAvatar = effectiveIconOnly
        ? null
        : (avatar ??
              (leadingIcon == null
                  ? null
                  : FushiIcon(leadingIcon, size: 18, color: foreground)));
    // 有前导图标时选中 = 图标原位换成对勾（M3 filter chip），不走 RawChip 自带
    // 对勾：后者会在 avatar 上叠深色圆形 scrim（见 fushiChipLeadingCheckSwap）。
    // 槽宽不变，选中前后文字不位移。
    final Widget? effectiveAvatar = baseAvatar == null
        ? null
        : fushiChipLeadingCheckSwap(
            context,
            avatar: baseAvatar,
            selected: selected,
            checkColor: foreground,
          );
    final Widget labelWidget = effectiveIconOnly
        ? FushiIcon(leadingIcon, size: 18, color: foreground)
        : Text(
            label,
            maxLines: 1,
            softWrap: !allowLabelOverflow,
            overflow: allowLabelOverflow
                ? TextOverflow.visible
                : TextOverflow.ellipsis,
          );
    if (isGlassDesign(context)) {
      // Apple 设计系统：chip 是液态玻璃胶囊——未选中透明玻璃 + label 字，选中
      // 强调色着色玻璃 + 反色字（降低透明度时回落实色），与 FushiChoiceChip
      // 同一枚（fushiAppleChip）。外层已由 FushiFocusTarget 接管焦点时 chip 不再自带
      // 焦点节点。tooltip 规则与 MD3 分支相同。
      final bool wrapped =
          focusId != null && FushiFocusRoot.maybeControllerOf(context) != null;
      final Widget appleChip = fushiAppleChip(
        context,
        label: effectiveIconOnly
            ? FushiIcon(leadingIcon, size: 16)
            : Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        avatar: effectiveIconOnly
            ? null
            : (avatar ?? (leadingIcon == null ? null : FushiIcon(leadingIcon))),
        selected: selected,
        onTap: onSelected == null ? null : () => onSelected!(!selected),
        tooltip: tooltip ?? (effectiveIconOnly ? label : null),
        focusable: !wrapped,
      );
      return _wrapChipFocus(
        context,
        Semantics(selected: selected, child: appleChip),
      );
    }
    final ChoiceChip chip = ChoiceChip(
      avatar: effectiveAvatar,
      label: labelWidget,
      // 仅图标模式下 label 是 Icon，去掉 ChoiceChip 默认 label padding 让图标居中收紧。
      labelPadding: effectiveIconOnly ? EdgeInsets.zero : null,
      selected: selected,
      // MD3 filter chip 的选中信号是对勾；仅图标模式没有位置放它，有前导图标时
      // 对勾由前导槽原位替换（effectiveAvatar），只有纯文字 chip 用 RawChip 对勾。
      showCheckmark: !effectiveIconOnly && effectiveAvatar == null,
      checkmarkColor: foreground,
      selectedColor: selectedFill,
      backgroundColor: eink ? Colors.transparent : colors.surfaceContainerHigh,
      labelStyle: tokens.type.controlLabel.copyWith(color: foreground),
      side: eink
          ? BorderSide(color: selected ? colors.outline : colors.outlineVariant)
          : BorderSide.none,
      shape: const StadiumBorder(),
      visualDensity: VisualDensity.compact,
      // 视觉保持紧凑；触控命中与语义区由外层 FushiTouchTargetPadding 补到 48
      // （HBK-AUDIT-038）。不能改成 padded：RawChip 的 padded 命中区会被
      // VisualDensity.compact 的 -8 吃掉，只剩 40。
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onSelected: onSelected,
    );
    // 仅图标模式默认用 label 作 tooltip（图标语义靠 hover / 长按文字说明），
    // 显式 tooltip 优先。普通模式仍按传入 tooltip（null 则不包 Tooltip）。
    final String? effectiveTooltip =
        tooltip ?? (effectiveIconOnly ? label : null);
    // 触控平台（主题 padded）把命中 / 语义区补到 48 高，桌面精确指针原样。
    // MergeSemantics 把 chip 自带的点按 / 选中语义并进这枚 48 高的节点，否则
    // 无障碍点按目标仍是 chip 自身的 32 高节点。
    final Widget touchChip = MergeSemantics(
      child: FushiTouchTargetPadding(child: chip),
    );
    final Widget withTooltip = effectiveTooltip == null
        ? touchChip
        : Tooltip(message: effectiveTooltip, child: touchChip);
    return _wrapChipFocus(context, withTooltip);
  }

  Widget _wrapChipFocus(BuildContext context, Widget withTooltip) {
    if (focusId == null) return withTooltip;
    if (FushiFocusRoot.maybeControllerOf(context) == null) return withTooltip;
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onSelected?.call(!selected);
            return null;
          },
        ),
      },
      child: FushiFocusTarget(
        id: focusId!,
        enabled: onSelected != null,
        child: withTooltip,
      ),
    );
  }
}

class FushiActionChip extends StatelessWidget {
  const FushiActionChip({
    required this.label,
    required this.icon,
    required this.onPressed,
    super.key,
    this.focusId,
  });

  final String label;
  final IconData icon;
  final VoidCallback onPressed;
  final FushiFocusId? focusId;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    if (isGlassDesign(context)) {
      // Apple：与 FushiSelectableChip 同一枚玻璃胶囊（fushiAppleChip），图标单色
      // 强调色——动作 chip 的「可点」信号落在图标上，不靠彩色底。
      final bool wrapped =
          focusId != null && FushiFocusRoot.maybeControllerOf(context) != null;
      return _wrapFocus(
        context,
        fushiAppleChip(
          context,
          label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          avatar: FushiIcon(icon),
          iconTheme: IconThemeData(color: appleColorsOf(context).accent),
          onTap: onPressed,
          focusable: !wrapped,
        ),
      );
    }
    final bool eink = isEinkTheme(context);
    // MD3（2026-10-04 chip 统一）：tonal 胶囊——surfaceContainerHigh 填充、无
    // 描边、高 32，与 FushiSelectableChip 未选中态同一观感；墨水屏填充是抖动
    // 灰，保留描边。
    final OutlinedButton button = OutlinedButton.icon(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.primary,
        backgroundColor: eink ? null : colors.surfaceContainerHigh,
        side: eink ? BorderSide(color: colors.outlineVariant) : BorderSide.none,
        shape: const StadiumBorder(),
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: FushiIcon(icon, size: 18),
      label: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: tokens.type.controlLabel,
      ),
    );
    return _wrapFocus(context, button);
  }

  Widget _wrapFocus(BuildContext context, Widget button) {
    if (focusId == null) return button;
    if (FushiFocusRoot.maybeControllerOf(context) == null) return button;
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onPressed();
            return null;
          },
        ),
      },
      child: FushiFocusTarget(id: focusId!, child: button),
    );
  }
}

enum FushiTagChipTone { filled, surface }

class FushiTagChip extends StatefulWidget {
  const FushiTagChip({
    required this.label,
    super.key,
    this.color,
    this.selected = false,
    this.dimmed = false,
    this.tone = FushiTagChipTone.filled,
    this.onTap,
    this.onDeleted,
    this.focusId,
    this.status,
  });

  final String label;
  final Color? color;
  final bool selected;
  final bool dimmed;
  final FushiTagChipTone tone;

  /// 语义状态（成功 / 警告 / 错误）：色相取 [fushiStatusColor]（MD3 harmonize
  /// 绿 / 橙 + error、Apple 系统色、墨水屏 onSurface）。设了就覆盖 [color] /
  /// [tone] 的配色：MD3 状态色 14% 淡底 + 状态色字，Apple 纯展示标签同样淡底 +
  /// 状态色字、可交互标签只在前置圆点上体现，墨水屏页面底 + 描边。
  final FushiStatusTone? status;
  final VoidCallback? onTap;
  final VoidCallback? onDeleted;
  final FushiFocusId? focusId;

  @override
  State<FushiTagChip> createState() => _FushiTagChipState();
}

class _FushiTagChipState extends State<FushiTagChip> {
  /// Stable derived id so a tappable chip is a gamepad/keyboard focus target by
  /// default — Stateful (not Stateless) so identityHashCode is stable across
  /// rebuilds. Mirrors FushiCard / FushiListItem.
  late final FushiFocusId _fallbackFocusId = FushiFocusId(
    'fushi-tag-chip-${identityHashCode(this)}',
  );

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    // eink：这里的每一档 alpha（0.44 / 0.88 / 0.2 / 0.12 / 0.4）在墨水屏上都是
    // 抖动灰，而 overlay 底又塌成页面底色——未选中的 surface chip 整个消失。
    // 一律实心：selected 反色（chipTheme 同款），未选中页面底色 + 描边，dimmed
    // 只保留文字不加透明。
    final bool eink = isEinkTheme(context);
    final Color tagColor = widget.color ?? colors.primary;
    if (isGlassDesign(context)) {
      return _wrapFocus(context, _buildGlass(context));
    }
    final Color baseColor =
        widget.color ??
        (widget.selected ? colors.primaryContainer : tokens.surfaces.overlay);
    final Color? statusColor = widget.status == null
        ? null
        : fushiStatusColor(context, widget.status!);
    final Color toneBackground = switch (widget.tone) {
      FushiTagChipTone.filled =>
        eink
            ? baseColor
            : widget.dimmed
            ? baseColor.withValues(alpha: 0.44)
            : baseColor.withValues(alpha: widget.color == null ? 1 : 0.88),
      FushiTagChipTone.surface =>
        eink
            ? (widget.selected ? colors.onSurface : colors.surface)
            : widget.selected
            ? tagColor.withValues(alpha: widget.dimmed ? 0.12 : 0.2)
            : tokens.surfaces.search.withValues(
                alpha: widget.dimmed ? 0.44 : 1,
              ),
    };
    final Color background = statusColor == null
        ? toneBackground
        : eink
        ? colors.surface
        : statusColor.withValues(alpha: widget.dimmed ? 0.08 : 0.14);
    final Color toneForeground = switch (widget.tone) {
      FushiTagChipTone.filled => _foregroundFor(toneBackground),
      FushiTagChipTone.surface =>
        eink
            ? (widget.selected ? colors.surface : colors.onSurface)
            : widget.dimmed
            ? colors.onSurface.withValues(alpha: 0.4)
            : colors.onSurface,
    };
    final Color foreground = statusColor == null
        ? toneForeground
        : widget.dimmed && !eink
        ? statusColor.withValues(alpha: 0.6)
        : statusColor;
    final BoxBorder? border = statusColor != null
        ? (widget.selected || eink
              ? Border.all(color: eink ? colors.outline : statusColor)
              : null)
        : widget.selected
        ? Border.all(
            color: widget.tone == FushiTagChipTone.surface
                ? tagColor
                : colors.primary,
          )
        : eink && widget.tone == FushiTagChipTone.surface
        ? Border.all(color: colors.outline)
        : null;
    final Text labelText = Text(
      widget.label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: tokens.type.metadata.copyWith(
        color: foreground,
        fontWeight: FontWeight.w500,
      ),
    );
    // 可交互（点选 / 删除）的标签是全胶囊 chip；纯展示标签是圆角 6 的小标签
    // （MD3 小组件圆角），两者一眼分得开（2026-10-04 chip / 标签统一）。
    final BorderRadius radius = widget.onTap != null || widget.onDeleted != null
        ? _pillRadius
        : tokens.radii.chipRadius;
    final List<Widget> contentChildren = <Widget>[
      if (statusColor == null &&
          widget.tone == FushiTagChipTone.surface &&
          widget.color != null) ...<Widget>[
        DecoratedBox(
          decoration: BoxDecoration(
            color: widget.color,
            shape: BoxShape.circle,
          ),
          child: const SizedBox(width: 10, height: 10),
        ),
        SizedBox(width: tokens.spacing.gap * 0.625),
      ],
      Flexible(child: labelText),
      if (widget.onDeleted != null) ...<Widget>[
        SizedBox(width: tokens.spacing.gap * 0.375),
        InkWell(
          customBorder: const CircleBorder(),
          onTap: widget.onDeleted,
          child: FushiIcon(FushiIcons.close, size: 14, color: foreground),
        ),
      ],
    ];
    final Widget content = Row(
      mainAxisSize: MainAxisSize.min,
      children: contentChildren,
    );
    final Widget chip = AnimatedContainer(
      duration: fushiMotionDuration(context, fushiMd3StateDuration),
      curve: fushiMd3StateCurve,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacing.gap,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: radius,
        border: border,
      ),
      child: content,
    );
    final Widget surface = widget.onTap == null
        ? chip
        : Material(
            type: MaterialType.transparency,
            borderRadius: radius,
            child: InkWell(
              borderRadius: radius,
              onTap: widget.onTap,
              child: chip,
            ),
          );
    return _wrapFocus(context, surface);
  }

  /// MD3 可交互标签的全胶囊（2026-10-04 chip 统一，与胶囊按钮 / 筛选 chip 同一
  /// 语言）。
  static const BorderRadius _pillRadius = BorderRadius.all(
    Radius.circular(999),
  );

  /// Apple 设计系统：可交互标签与 FushiChoiceChip 同一枚液态玻璃胶囊
  /// （fushiAppleChip）：未选中透明玻璃，选中强调色着色玻璃；纯展示标签是
  /// 矮一号的实色灰胶囊。标签色
  /// 只体现在前面那颗圆点上，不再整块着色。纯展示标签不进焦点链；外层已由
  /// FushiFocusTarget 接管焦点时 chip 不再自带焦点节点。
  Widget _buildGlass(BuildContext context) {
    final bool interactive = widget.onTap != null || widget.onDeleted != null;
    final bool wrapped =
        interactive && FushiFocusRoot.maybeControllerOf(context) != null;
    final Color? statusColor = widget.status == null
        ? null
        : fushiStatusColor(context, widget.status!);
    final Color? dotColor = statusColor ?? widget.color;
    final Widget? dot = dotColor == null
        ? null
        : DecoratedBox(
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
            child: const SizedBox(width: 8, height: 8),
          );
    if (!interactive) {
      // 纯展示标签：矮一号的胶囊（高约 22、左右 8、12 号 w500
      // secondaryLabel 字），与可交互 chip 区分开。不铺 systemFill 灰底
      // （用户 2026-10-04「很多地方有底色」：元信息胶囊不是内容卡），只留一圈
      // 发丝分隔线描边；选中换 label 色描边。语义状态标签换成状态色 15% 淡底
      // + 状态色字（iOS 状态徽标），不再加圆点。
      final FushiAppleColors apple = appleColorsOf(context);
      final Widget tag = Container(
        constraints: const BoxConstraints(minHeight: 22),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: statusColor?.withValues(alpha: 0.15),
          border: statusColor != null
              ? null
              : Border.all(
                  color: widget.selected
                      ? apple.secondaryLabel
                      : apple.separator,
                  width: 0.8,
                ),
          borderRadius: _pillRadius,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (dot != null && statusColor == null) ...<Widget>[
              SizedBox.square(dimension: 6, child: dot),
              const SizedBox(width: 5),
            ],
            Flexible(
              child: Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    (Theme.of(context).textTheme.labelMedium ??
                            const TextStyle())
                        .copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color:
                              statusColor ??
                              (widget.selected
                                  ? apple.label
                                  : apple.secondaryLabel),
                        ),
              ),
            ),
          ],
        ),
      );
      return widget.dimmed ? Opacity(opacity: 0.45, child: tag) : tag;
    }
    final Widget chip = fushiAppleChip(
      context,
      label: Text(widget.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      avatar: dot,
      selected: widget.selected,
      onTap: widget.onTap,
      onDeleted: widget.onDeleted,
      focusable: !wrapped,
    );
    // dimmed 是「这条标签当前不参与筛选」：整枚减淡，形状与颜色不变。
    return widget.dimmed ? Opacity(opacity: 0.45, child: chip) : chip;
  }

  Widget _wrapFocus(BuildContext context, Widget surface) {
    if (widget.onTap == null && widget.onDeleted == null) return surface;
    // Outside a FushiFocusRoot stay a bare tappable chip (zero overhead).
    if (FushiFocusRoot.maybeControllerOf(context) == null) return surface;
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap?.call();
            return null;
          },
        ),
        GamepadButtonIntent: CallbackAction<GamepadButtonIntent>(
          onInvoke: (GamepadButtonIntent intent) {
            if (intent.button != GamepadButton.x || widget.onDeleted == null) {
              return false;
            }
            widget.onDeleted!();
            return true;
          },
        ),
      },
      child: FushiFocusTarget(
        id: widget.focusId ?? _fallbackFocusId,
        child: surface,
      ),
    );
  }

  static Color _foregroundFor(Color background) {
    return ThemeData.estimateBrightnessForColor(background) == Brightness.dark
        ? Colors.white
        : Colors.black;
  }
}

class FushiBadge extends StatelessWidget {
  const FushiBadge({
    required this.icon,
    super.key,
    this.background,
    this.foreground,
    this.size = 14,
    this.padding,
  });

  final IconData icon;
  final Color? background;
  final Color? foreground;
  final double size;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    if (isGlassDesign(context)) {
      // Apple：内容层的实色小徽章（tertiaryFill 灰底、同尺寸同圆角），图标单色
      // secondaryLabel——不是着色玻璃，也不是彩色底块。调用方显式给的底色 /
      // 前景色照用。
      final FushiAppleColors apple = appleColorsOf(context);
      return Container(
        padding: padding ?? EdgeInsets.all(tokens.spacing.gap / 2),
        decoration: BoxDecoration(
          // Apple 默认不垫 systemFill 底（SF Symbol 单色直接上屏）。
          color: background ?? Colors.transparent,
          borderRadius: tokens.radii.chipRadius,
        ),
        child: FushiIcon(
          icon,
          size: size,
          color: foreground ?? apple.secondaryLabel,
        ),
      );
    }
    return Container(
      padding: padding ?? EdgeInsets.all(tokens.spacing.gap / 2),
      decoration: BoxDecoration(
        color: background ?? colors.primaryContainer,
        borderRadius: tokens.radii.chipRadius,
      ),
      child: FushiIcon(
        icon,
        size: size,
        color: foreground ?? colors.onPrimaryContainer,
      ),
    );
  }
}
