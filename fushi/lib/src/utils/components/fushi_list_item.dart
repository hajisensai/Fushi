import 'dart:math' as math;

import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassListTile;
import 'package:material_ui/material_ui.dart';

enum FushiListDensity { standard, compact }

/// 选中态高亮形状：fill = 满宽方角（平铺列表），pill = 内缩圆角（导航列表），
/// tonalPill = 形状同 pill、底色一律用柔和的 secondaryContainer（紧挨着正文长时间
/// 停留的列表：强调色实底太抢眼），对话框里也铺：选中的是「现在到了哪一行」，不是
/// 菜单式单选，不改成行尾对勾。
///
/// 选中底随形状 / 设计系统变，前景由行组件配好、经 IconTheme / DefaultTextStyle 给
/// 子件：调用点在选中态不要自己写颜色（主色实底上写 onSecondaryContainer 看不清，
/// BUG-7047）；行里有单选框、状态色这类自带颜色的件就用 tonalPill。
enum FushiListItemSelectedShape { fill, pill, tonalPill }

/// 行所在的「分段卡」（每行自成一张圆角卡，见 `AdaptiveSettingsSection` 的 MD3
/// 分段排法）的圆角。[FushiListItem] 在这张卡里时状态层 / 选中底贴满整张卡、
/// 取卡的圆角：内缩是给平铺列表 / 对话框选择列表设计的（一块容器里多行，高亮
/// 不顶到容器边），放在独立分段卡里就成了「悬浮高亮比卡小一圈、圆角也对不上」
/// （用户 10-16）。
class FushiSegmentTileScope extends InheritedWidget {
  const FushiSegmentTileScope({
    required this.borderRadius,
    required super.child,
    super.key,
  });

  final BorderRadius borderRadius;

  static BorderRadius? radiusOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<FushiSegmentTileScope>()
      ?.borderRadius;

  @override
  bool updateShouldNotify(FushiSegmentTileScope oldWidget) =>
      borderRadius != oldWidget.borderRadius;
}

class FushiListItem extends StatefulWidget {
  const FushiListItem({
    required this.title,
    super.key,
    this.subtitle,
    this.leading,
    this.trailing,
    this.selected = false,
    this.selectedShape = FushiListItemSelectedShape.fill,
    this.onTap,
    this.minHeight,
    this.density = FushiListDensity.standard,
    this.padding,
    this.titleMaxLines = 1,
    this.subtitleMaxLines = 2,
    this.focusId,
    this.autofocus = false,
    this.isThreeLine = false,
  });

  /// 三行列表项（M3 three-line list item）：最小高 88，行首 / 行尾与标题顶对齐，
  /// 副标题默认放宽到两行。与单行（56）/ 双行（72，带副标题）构成三档高度。
  final bool isThreeLine;

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final bool selected;
  final FushiListItemSelectedShape selectedShape;
  final VoidCallback? onTap;
  final double? minHeight;
  final FushiListDensity density;
  final EdgeInsetsGeometry? padding;

  /// 标题最多几行，默认 1。
  ///
  /// BUG-1184 调查记录：曾把默认值改成 2（因为列表项承载的正是书名、视频名、词典名
  /// 这类长文本，单行 ellipsis 在窄屏上只看得到开头几个字）。**该改动已回退**：
  /// 本组件自身行高虽只有 minHeight 下限，但相当多调用点把它放在固定高度的容器里
  /// （golden `list_tile_narrow` 即在 150×80 的盒子里复现出 overflow 红条），窄容器
  /// 里标题一换行就会撑破父容器。所以放宽必须逐调用点显式进行——只在父容器高度自由
  /// 的地方传 `titleMaxLines: 2`，而不是改默认值连带影响每一个既有调用点。
  ///
  /// null = 不限行数：只给父容器高度自由、且截断会丢掉**唯一区分信息**的调用点
  /// （发现页同系列书名只在末尾差一个卷号，两行 ellipsis 恰好把卷号切掉）。
  final int? titleMaxLines;
  final int subtitleMaxLines;
  final FushiFocusId? focusId;

  /// 本行开屏即拿到键盘焦点（等价于框架 `ListTile.autofocus`）。
  ///
  /// BUG-1425：把裸 `ListTile` 收口到本组件时，唯一没有对应物的就是 `autofocus`。
  /// 焦点驱动纪律下它不是装饰——「打开对话框即落在正确的那一行，回车直接确认」
  /// （texthooker 窗口选择器的 BUG-1049 行为）全靠它。只在 [onTap] 非空、真正建出
  /// [InkWell] 焦点节点时有意义。
  final bool autofocus;

  @override
  State<FushiListItem> createState() => _FushiListItemState();
}

class _FushiListItemState extends State<FushiListItem> {
  late final FushiFocusId _fallbackFocusId = FushiFocusId(
    'fushi-list-item-${identityHashCode(this)}',
  );

  /// 按下中：M3E 列表行按下 / 选中时高亮块形变到 corner-large（16）。
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value || !mounted) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    // MD3 列表行（2026-10-04 卡片 / 列表统一）：选中 = secondaryContainer 底 +
    // onSecondaryContainer 前景，字重不变（选中信号是底色块，不是粗体彩字）。
    // 墨水屏 secondaryContainer 塌缩成背景色，保留原来的 primary 前景 + 加粗 +
    // 实描边（见下）三重信号，可读性不倒退。
    final Color color = widget.selected
        ? tokens.surfaces.selected
        : Colors.transparent;
    final Color selectedForeground = eink
        ? tokens.surfaces.primary
        : scheme.onSecondaryContainer;
    final bool boldSelected = widget.selected && eink;
    final Color primaryForeground = widget.selected
        ? selectedForeground
        : tokens.surfaces.onSurface;
    final Color secondaryForeground = widget.selected
        ? selectedForeground
        : tokens.surfaces.onVariant;
    final TextStyle titleStyle = tokens.type.listTitle.copyWith(
      color: primaryForeground,
      fontWeight: boldSelected
          ? FontWeight.w700
          : tokens.type.listTitle.fontWeight,
    );
    // 副标题 bodyMedium（MD3 列表规格；原来的 bodySmall 在两行列表里偏小）。
    final TextStyle subtitleStyle =
        (Theme.of(context).textTheme.bodyMedium ?? tokens.type.listSubtitle)
            .copyWith(
              color: secondaryForeground,
              fontWeight: boldSelected ? FontWeight.w600 : null,
            );
    final TextStyle metadataStyle = tokens.type.metadata.copyWith(
      color: secondaryForeground,
      fontWeight: boldSelected
          ? FontWeight.w700
          : tokens.type.metadata.fontWeight,
    );
    // 最小高 56，带副标题的两行行 72（MD3 one-line / two-line list item）。
    final double resolvedMinHeight =
        widget.minHeight ??
        switch (widget.density) {
          FushiListDensity.standard =>
            widget.isThreeLine
                ? 88
                : widget.subtitle != null
                ? 72
                : tokens.density.listMinHeight,
          FushiListDensity.compact => tokens.density.compactListMinHeight,
        };

    // 对话框面板里的行一律按圆角高亮排（MD3 规范的对话框选择列表），选中
    // 不再是顶到两边的整行色块。
    final bool pill =
        widget.selectedShape != FushiListItemSelectedShape.fill ||
        FushiDialogScope.of(context);
    // 状态层 / 选中底一律是内缩的 12 圆角块（不顶到容器边）：pill（导航 /
    // 对话框）内缩 8，平铺列表内缩 4——平铺行默认内边距同步减 4，文字起点仍在
    // 容器边 16 处，与分隔线、分组标题对齐。
    final BorderRadius? tileRadius = FushiSegmentTileScope.radiusOf(context);
    final double inset = tileRadius != null
        ? 0
        : pill
        ? tokens.spacing.gap
        : kFushiMd3RowInset;
    // M3E 列表行形变：静止 / 悬停 12（corner-medium），按下 / 选中 16
    // （corner-large）；墨水屏不形变。
    final BorderRadius highlightRadius =
        tileRadius ??
        BorderRadius.all(
          Radius.circular(
            (widget.selected || _pressed) && !eink
                ? FushiM3eShape.listActive
                : kFushiMd3RowRadius,
          ),
        );
    final double horizontalPadding = pill || tileRadius != null
        ? tokens.spacing.rowHorizontal
        : tokens.spacing.rowHorizontal - inset;
    final Widget content = ConstrainedBox(
      constraints: BoxConstraints(minHeight: resolvedMinHeight),
      child: Padding(
        padding:
            widget.padding ??
            EdgeInsets.symmetric(
              horizontal: horizontalPadding,
              vertical: tokens.spacing.rowVertical,
            ),
        child: Row(
          crossAxisAlignment: widget.isThreeLine
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: <Widget>[
            if (widget.leading != null) ...<Widget>[
              // 行首图标 24、单色、无底（MD3 list leading icon）；要 M3E 形状底的
              // 调用点传 [FushiListLeadingIcon]。
              IconTheme.merge(
                data: IconThemeData(color: secondaryForeground, size: 24),
                child: widget.leading!,
              ),
              SizedBox(width: tokens.spacing.gap * 2),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  DefaultTextStyle.merge(
                    style: titleStyle,
                    maxLines: widget.titleMaxLines,
                    // 不限行时不能带 ellipsis：TextPainter 在 maxLines 为 null
                    // 时把省略号作用于**第一行**，「不限行」反而退化成单行。
                    overflow: widget.titleMaxLines == null
                        ? null
                        : TextOverflow.ellipsis,
                    child: widget.title,
                  ),
                  if (widget.subtitle != null)
                    Padding(
                      padding: EdgeInsets.only(top: tokens.spacing.gap / 4),
                      child: DefaultTextStyle.merge(
                        style: subtitleStyle,
                        maxLines: widget.isThreeLine
                            ? math.max(2, widget.subtitleMaxLines)
                            : widget.subtitleMaxLines,
                        overflow: TextOverflow.ellipsis,
                        child: widget.subtitle!,
                      ),
                    ),
                ],
              ),
            ),
            if (widget.trailing != null) ...<Widget>[
              SizedBox(width: tokens.spacing.gap + 4),
              DefaultTextStyle.merge(
                style: metadataStyle,
                child: IconTheme.merge(
                  data: IconThemeData(color: secondaryForeground),
                  child: widget.trailing!,
                ),
              ),
            ],
          ],
        ),
      ),
    );

    // 内容层（[usesAppleContentLayer]）：Apple 设计系统与 Fushi 设计都是 iOS 实色行，
    // 只有墨水屏走下面的 MD3 行（2026-12-15 用户：列表都用 Apple 实现）。
    if (usesAppleContentLayer(context)) {
      return _wrapFocus(context, _buildGlassTile(context, pill));
    }
    // **两态都画边框**，未选中时透明：BoxDecoration 的 border 会把子节点向内挤
    // 1px，只在选中时给边框会让同一行选中后比未选中高 2px（功能选择卡片在列表里
    // 逐行错位）。几何恒定，颜色才是唯一的选中信号。
    //
    // 非 eink 下选中边也保持透明：secondaryContainer 填充已经把选中态说清楚了，
    // 再叠一圈细边只是填充之上的第二条线。eink 下选中填充塌缩成背景色，边是唯一
    // 信号，那里保留并换成实描边色。
    final BoxBorder border = Border.all(
      color: widget.selected && eink
          ? tokens.surfaces.outline
          : Colors.transparent,
    );
    final Widget material = AnimatedContainer(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      margin: EdgeInsets.symmetric(horizontal: inset),
      decoration: BoxDecoration(
        color: color,
        borderRadius: highlightRadius,
        border: border,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: widget.onTap == null
            ? content
            : InkWell(
                onTap: widget.onTap,
                autofocus: widget.autofocus,
                onHighlightChanged: _setPressed,
                borderRadius: highlightRadius,
                // 柔和状态层（悬停 8% / 按下 10% onSurface）；墨水屏交回默认。
                overlayColor: eink ? null : fushiMd3ContentStateLayer(scheme),
                child: content,
              ),
      ),
    );
    return _wrapFocus(context, material);
  }

  /// 焦点包装：MD3 与玻璃两条分支共用同一套（Actions 在 FushiFocusTarget 之上，
  /// Enter / 手柄 A → [ActivateIntent] → onTap），focusId 与 key 不随设计系统变。
  Widget _wrapFocus(BuildContext context, Widget material) {
    if (widget.onTap == null) return material;

    final FushiFocusId effectiveFocusId = widget.focusId ?? _fallbackFocusId;
    final Widget target = Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap?.call();
            return null;
          },
        ),
      },
      child: FushiFocusTarget(
        id: effectiveFocusId,
        // MD3 下 autofocus 落在 InkWell 上；玻璃行没有 InkWell，由焦点目标
        // 自己开屏取焦（Enter 同样经上面的 Actions 激活）。
        autofocus: widget.autofocus && usesAppleContentLayer(context),
        child: material,
      ),
    );
    if (FushiFocusRoot.maybeControllerOf(context) == null) return material;
    return target;
  }

  /// Apple：库的 [GlassListTile] 排版（行首件 / 标题 / 副标题 / 行尾件），外面是
  /// [FushiAppleRow] 的交互面（悬停 = tertiaryFill、按下 = systemFill）。最小高、
  /// 内边距、字号取 [FushiAppleMetrics]，行首图标强调色、行尾附件
  /// secondaryLabel。选中按列表性质分两种（与设置侧栏 / 菜单同一口径）：
  /// - 导航型（[FushiListItemSelectedShape.pill]，不在对话框里）= 强调色实底 +
  ///   onAccent 图标 / 文字，圆角桌面 8 / 移动 12；
  ///   [FushiListItemSelectedShape.tonalPill] 同形，底 / 字换成 secondaryContainer 一对，
  ///   在对话框里也是这一种；
  /// - 选择型（平铺列表、对话框里的单选）= 不铺底、不加粗，行尾强调色对勾
  ///   （调用点没给 trailing 时自动补 [FushiAppleCheckmark]，给了就把它染成
  ///   强调色）。
  /// 标题行数、minHeight、padding 等调用点契约与 MD3 同。
  ///
  /// 焦点：有 FushiFocusRoot 时由 [_wrapFocus] 的焦点目标负责 Tab / Enter，行
  /// 自身不再是停靠点（一行一个停靠点）；没有焦点根时行自己可 Tab、Enter 激活。
  Widget _buildGlassTile(BuildContext context, bool pill) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    final bool compact = widget.density == FushiListDensity.compact;
    final bool inDialog = FushiDialogScope.of(context);
    final bool tonal =
        widget.selectedShape == FushiListItemSelectedShape.tonalPill;
    final bool navSelected = widget.selected && (tonal || (pill && !inDialog));
    final bool checkSelected = widget.selected && !navSelected;
    // 导航型选中行上的前景一律 onAccent（强调色实底上的反色）。
    final Color? navForeground = !navSelected
        ? null
        : tonal
        ? Theme.of(context).colorScheme.onSecondaryContainer
        : apple.onAccent;
    final TextStyle titleStyle = metrics
        .titleStyle(context)
        .copyWith(
          fontSize: compact ? metrics.titleSize - 2 : null,
          color: navForeground,
        );
    final TextStyle subtitleStyle = metrics
        .subtitleStyle(context)
        .copyWith(
          fontSize: compact ? metrics.subtitleSize - 2 : null,
          color: navForeground?.withValues(alpha: 0.8),
        );
    final Widget? trailing =
        widget.trailing ?? (checkSelected ? const FushiAppleCheckmark() : null);
    final double minHeight =
        widget.minHeight ??
        (widget.isThreeLine
            ? metrics.rowMinHeight + 20
            : compact
            ? metrics.rowMinHeight - 4
            : metrics.rowMinHeight);
    final Widget content = ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: GlassListTile(
        contentPadding:
            widget.padding ??
            EdgeInsets.symmetric(
              horizontal: metrics.rowHorizontal,
              vertical: compact ? metrics.rowVertical - 2 : metrics.rowVertical,
            ),
        titleStyle: titleStyle,
        subtitleStyle: subtitleStyle,
        leading: widget.leading == null
            ? null
            : fushiGlassTileLeading(
                color: navForeground ?? apple.accent,
                iconSize: metrics.leadingIconSize,
                child: widget.leading!,
              ),
        // 库在标题外套的 DefaultTextStyle 会清掉行数限制，限制放在它里面。
        title: DefaultTextStyle.merge(
          maxLines: widget.titleMaxLines,
          // 不限行时不能带 ellipsis（同 MD3 分支的说明）。
          overflow: widget.titleMaxLines == null ? null : TextOverflow.ellipsis,
          child: widget.title,
        ),
        subtitle: widget.subtitle == null
            ? null
            : DefaultTextStyle.merge(
                maxLines: widget.subtitleMaxLines,
                overflow: TextOverflow.ellipsis,
                child: widget.subtitle!,
              ),
        trailing: trailing == null
            ? null
            : DefaultTextStyle.merge(
                style: subtitleStyle,
                child: IconTheme.merge(
                  data: IconThemeData(
                    color:
                        navForeground ??
                        (checkSelected ? apple.accent : apple.secondaryLabel),
                  ),
                  child: trailing,
                ),
              ),
      ),
    );
    final BorderRadius radius = pill || inDialog
        ? BorderRadius.circular(metrics.desktop ? 8 * metrics.scale : 12)
        : BorderRadius.zero;
    return Padding(
      padding: pill
          ? EdgeInsets.symmetric(horizontal: tokens.spacing.gap)
          : EdgeInsets.zero,
      child: FushiAppleRow(
        onTap: widget.onTap,
        selected: widget.selected,
        // 选择型选中不铺底（透明），悬停 / 按下照常反馈；导航型铺强调色实底。
        selectedBackground: !navSelected
            ? Colors.transparent
            : tonal
            ? tokens.surfaces.selected
            : apple.accent,
        focusable: FushiFocusRoot.maybeControllerOf(context) == null,
        autofocus: widget.autofocus,
        borderRadius: radius,
        child: content,
      ),
    );
  }
}
