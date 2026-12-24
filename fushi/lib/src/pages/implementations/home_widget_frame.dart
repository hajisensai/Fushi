/// 首页小组件的外框与共用排版件（spec 2026-11-15「首页小组件网格」）。
///
/// 网格给每块一个固定尺寸的格子；[HomeWidgetFrame] 画外框，三种形态（设计稿
/// 2026-12-22，库页布局是拼贴还是封面网格都一样）：
/// - 统一卡面（默认）：Fushi 与 Apple 设计都是 iOS 小组件卡（连续曲率、分组底色），
///   墨水屏是带 1px 描边的 M3E 卡；
/// - [HomeWidgetFrame.tinted]：主题色铺底（只有「复习」用，维护者 2026-12-24 拍板保留）；
/// - [HomeWidgetFrame.bare]：不画框，内容直接摆在页面上（「最近添加」的封面架）。
///
/// 除「复习」外卡面一律中性：主题色只给图标、按钮、进度这些小处，不整块铺底（用户
/// 2026-12-23「首页还有色块」）。
///
/// 框里是「小标题行 + 内容」，内容拿到剩余的全部空间（紧约束），按格子大小自己
/// 排版。内容里的文字配色经 [HomeWidgetStyle] 取，各形态共用同一份内容代码。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/apple/apple_text_style.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart' show shellShape;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart'
    show FushiButtonSize;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';

/// 小组件内容的配色与密度（由 [HomeWidgetFrame] 提供）。
class HomeWidgetStyle extends InheritedWidget {
  const HomeWidgetStyle({
    super.key,
    required this.foreground,
    required this.muted,
    required this.accent,
    required this.dense,
    required super.child,
  });

  /// 正文 / 大字颜色。
  final Color foreground;

  /// 次要文字颜色。
  final Color muted;

  /// 强调色（进度、主数字、图标）。
  final Color accent;

  /// 格子很矮（窄网格一行高）：内容只放最核心的一个数 / 图形。
  final bool dense;

  static HomeWidgetStyle of(BuildContext context) {
    final HomeWidgetStyle? style = context
        .dependOnInheritedWidgetOfExactType<HomeWidgetStyle>();
    assert(style != null, 'HomeWidgetStyle.of() outside a HomeWidgetFrame');
    return style!;
  }

  /// 框外（测试直接 pump 内容）时按分区卡外观兜底。
  static HomeWidgetStyle? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HomeWidgetStyle>();

  @override
  bool updateShouldNotify(HomeWidgetStyle oldWidget) =>
      foreground != oldWidget.foreground ||
      muted != oldWidget.muted ||
      accent != oldWidget.accent ||
      dense != oldWidget.dense;
}

/// 格子高度低于它算「矮格」（窄网格一行高 76…96）：内容只放最核心的一个数 /
/// 图形，外框内边距收紧。宽网格最矮一行夹到 104，不算矮格。
const double kHomeWidgetDenseHeight = 100;

/// 格子宽度达到它算「宽格」（约 2 列起）：横向能并排挂计数 / 按钮 / 目标环。
const double kHomeWidgetWideWidth = 240;

/// [height] 高的格子是不是矮格（见 [kHomeWidgetDenseHeight]）。
bool homeWidgetIsDense(double height) => height < kHomeWidgetDenseHeight;

/// [width] 宽的格子是不是宽格（见 [kHomeWidgetWideWidth]）。
bool homeWidgetIsWide(double width) => width >= kHomeWidgetWideWidth;

/// [height] 高的区域里，行高 [lineHeight] 的文字最多放几行（至少 1 行，最多
/// [max] 行）：格子越高、文字放得越多，又不会溢出。
int homeWidgetLinesFor(double height, double lineHeight, {int max = 8}) {
  if (!height.isFinite) return max;
  return (height / lineHeight).floor().clamp(1, max);
}

/// [style] 的一行在当前文字缩放下占多高（字号 × 行高倍数），给
/// [homeWidgetLinesFor] 用：行数和渲染取自同一个排版角色，不另写一份字号。
double homeWidgetLineHeight(BuildContext context, TextStyle style) {
  final TextStyle resolved = DefaultTextStyle.of(context).style.merge(style);
  return MediaQuery.textScalerOf(
        context,
      ).scale(resolved.fontSize ?? kDefaultFontSize) *
      (resolved.height ?? 1.0);
}

/// 小组件格子的内边距：窄网格一行高的格子收紧到 12，其余 16。
double homeWidgetFramePadding({required bool dense}) => dense ? 12 : 16;

/// 小标题行（图标 + 标题）高度。
const double kHomeWidgetHeaderHeight = 18;

/// 小标题行与内容之间的间距。
const double kHomeWidgetHeaderGap = 6;

/// 首页小组件卡的圆角：iOS 小组件口径的大圆角、连续曲率，两套设计系统与各种尺寸同值。
const BorderRadius kHomeWidgetCardRadius = BorderRadius.all(
  Radius.circular(24),
);

/// [HomeWidgetFrame.bare] 的小标题行高（分区标题字号比卡内小标题大一档）。
const double kHomeWidgetBareHeaderHeight = 26;

/// Apple 分区卡小标题行与内容之间的间距（Health 摘要卡标题与大数字之间的留白）。
const double kHomeWidgetAppleHeaderGap = 10;

/// 一块小组件的外框：小标题行 + 撑满剩余空间的内容。
///
/// [onTap] 非空时整块是一个点按目标（也是一个焦点停靠点）；内容里另有按钮时它们
/// 各自是停靠点。[tapKey] 落在点按目标上（沿用旧分区的测试 key）。
class HomeWidgetFrame extends StatelessWidget {
  const HomeWidgetFrame({
    super.key,
    required this.title,
    required this.icon,
    required this.dense,
    required this.child,
    this.onTap,
    this.tapKey,
    this.showHeader = true,
    this.attention = false,
    this.semanticLabel,
    this.tinted = false,
    this.bare = false,
    this.titleInset = 0,
  });

  final String title;
  final IconData icon;

  final bool dense;
  final Widget child;
  final VoidCallback? onTap;
  final Key? tapKey;

  /// false = 不画小标题行（内容自己就标明了是什么，例如 1×1「今日」环）。
  final bool showHeader;

  /// 小标题行画成错误色（追踪有要处理的事）。
  final bool attention;

  /// 整块点按目标的读屏标签；null = 由内容文字合成。
  final String? semanticLabel;

  /// true = 主题色（primaryContainer）铺底；墨水屏忽略。
  final bool tinted;

  /// true = 不画外框，只留分区标题 + 内容直接摆在页面底上、四周不留内边距。内容
  /// 本身就是一排封面时用（「最近添加」）：封面自己就是卡，外面不再套一层底。
  final bool bare;

  /// 小标题起始侧再让开多少：[bare] 时标题顶着格子角，编辑首页时要给角标让位。
  final double titleInset;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final double pad = homeWidgetFramePadding(dense: dense);
    final _FrameSkin skin = _FrameSkin.of(context);
    final bool fillTint = tinted && !bare && !isEinkTheme(context);
    final ({Color foreground, Color muted, Color accent}) palette = fillTint
        ? (
            foreground: scheme.onPrimaryContainer,
            muted: scheme.onPrimaryContainer.withValues(alpha: 0.76),
            accent: scheme.primary,
          )
        : skin.palette(context, tokens);
    final Color headerColor = bare
        ? palette.foreground
        : fillTint
        ? palette.muted
        : skin.headerColor(context, attention: attention);
    final TextStyle headerStyle = bare
        ? skin.sectionStyle(context, headerColor)
        : skin.headerStyle(context, headerColor);
    final double headerHeight = math.max(
      bare ? kHomeWidgetBareHeaderHeight : kHomeWidgetHeaderHeight,
      homeWidgetLineExtent(context, headerStyle).ceilToDouble(),
    );
    final Widget body = HomeWidgetStyle(
      foreground: palette.foreground,
      muted: palette.muted,
      accent: palette.accent,
      dense: dense,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (showHeader) ...<Widget>[
            SizedBox(
              height: headerHeight,
              child: Row(
                children: <Widget>[
                  AnimatedContainer(
                    duration: fushiMotionDuration(context, FushiMotion.short),
                    curve: FushiMotion.standard,
                    width: titleInset,
                  ),
                  // 封面架的分区标题不带图标（与封面左缘对齐）。
                  if (!bare) ...<Widget>[
                    FushiIcon(
                      icon,
                      size: skin.headerIconSize(headerStyle),
                      color: headerColor,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: headerStyle,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: skin.headerGap),
          ],
          Expanded(child: child),
        ],
      ),
    );

    if (bare) return body;

    final VoidCallback? tap = onTap;
    // 分区卡：两套设计系统的卡面（[_FrameSkin.sectionCard]），悬停 / 轻压同一套。
    final Widget card = skin.sectionCard(
      context,
      fill: fillTint ? scheme.primaryContainer : null,
      tapKey: tapKey,
      onTap: tap,
      semanticLabel: semanticLabel,
      padding: EdgeInsets.all(pad),
      child: body,
    );
    if (tap == null) return card;
    return FushiHoverLift(
      scale: 1.01,
      builder: (BuildContext context, bool hovering) =>
          FushiPressScale(child: card),
    );
  }
}

/// 格子里放不下自然高度的内容时（字号放大、长标题换行）：按自然高度排版、超出的
/// 部分裁掉，不抛溢出错误。只给按自然高度排版的复合内容（「继续」主角卡、封面行）
/// 用；自己按格子算好尺寸的内容不需要它。
class HomeWidgetOverflowClip extends StatelessWidget {
  const HomeWidgetOverflowClip({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: OverflowBox(
      alignment: AlignmentDirectional.topStart,
      minHeight: 0,
      maxHeight: double.infinity,
      child: child,
    ),
  );
}

/// 小组件里的「大数字 + 单位」（复习剩余张数、今日字数）：放不下时整体等比缩小，
/// 不折行、不省略号截断数字。
class HomeWidgetFigure extends StatelessWidget {
  const HomeWidgetFigure({
    super.key,
    required this.value,
    this.unit,
    this.large = false,
  });

  final String value;
  final String? unit;

  /// true = 大号（2 行以上的格子）。
  final bool large;

  @override
  Widget build(BuildContext context) {
    final HomeWidgetStyle? style = HomeWidgetStyle.maybeOf(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Color fg = style?.foreground ?? tokens.surfaces.onSurface;
    final Color muted = style?.muted ?? tokens.surfaces.onVariant;
    final String? u = unit;
    final Widget? figure = _FrameSkin.of(context).systemFigure(
      context,
      value: value,
      unit: u,
      large: large,
      foreground: style?.foreground,
      muted: style?.muted,
    );
    if (figure != null) return figure;
    final FushiTypography type = context.fushiType;
    final TextStyle role = large ? type.displaySmall : type.headlineMedium;
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Text.rich(
        TextSpan(
          children: <InlineSpan>[
            TextSpan(
              text: value,
              style: role.copyWith(
                fontWeight: FontWeight.w800,
                height: 1.05,
                color: fg,
              ),
            ),
            if (u != null)
              TextSpan(
                text: ' $u',
                style: type.labelLarge.copyWith(
                  fontWeight: FontWeight.w600,
                  color: muted,
                ),
              ),
          ],
        ),
        maxLines: 1,
        softWrap: false,
      ),
    );
  }
}

/// Apple 分区卡的外壳：secondarySystemGroupedBackground 实色（或 [fill]）、连续曲率
/// 圆角（[kHomeWidgetCardRadius]），无描边无投影。[onTap] 非空时整块
/// 是一个焦点停靠点：按下叠一层 tertiaryFill 高亮（UIKit 单元格按下的灰），键盘
/// 焦点是 2pt 强调色描边——不画 Material 墨水 / 悬停状态层。[tapKey] 落在点按
/// 目标上（沿用旧分区的测试 key）。
class HomeAppleWidgetCard extends StatefulWidget {
  const HomeAppleWidgetCard({
    super.key,
    required this.padding,
    required this.child,
    this.onTap,
    this.tapKey,
    this.semanticLabel,
    this.inset = false,
    this.fill,
  });

  /// 卡面底色；null = secondarySystemGroupedBackground。
  final Color? fill;

  /// true = 卡里的一块点按区（「继续」卡里的主条目）：静止时没有自己的底、不裁内容，
  /// 只在按下 / 键盘聚焦时画高亮与描边。
  final bool inset;
  final EdgeInsetsGeometry padding;
  final Widget child;
  final VoidCallback? onTap;
  final Key? tapKey;
  final String? semanticLabel;

  @override
  State<HomeAppleWidgetCard> createState() => _HomeAppleWidgetCardState();
}

class _HomeAppleWidgetCardState extends State<HomeAppleWidgetCard> {
  bool _pressed = false;
  bool _focused = false;

  void _setPressed(bool value) {
    if (_pressed == value || !mounted) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final FushiAppleColors a = appleColorsOf(context);
    final BorderRadius radius = widget.inset
        ? FushiBorderRadius.card
        : kHomeWidgetCardRadius;
    final VoidCallback? tap = widget.onTap;
    final Color base = widget.inset
        ? a.tertiaryFill.withValues(alpha: 0)
        : widget.fill ?? a.secondaryGroupedBackground;
    final Color fill = _pressed ? Color.alphaBlend(a.tertiaryFill, base) : base;
    // 透明 Material：内容里的 Material 系控件（按钮等）有墨水宿主，不画到页面底上。
    final Widget content = Material(
      type: MaterialType.transparency,
      child: Padding(padding: widget.padding, child: widget.child),
    );
    final Widget surface = AnimatedContainer(
      duration: _pressed
          ? Duration.zero
          : fushiMotionDuration(context, FushiMotion.short),
      decoration: ShapeDecoration(
        color: fill,
        shape: RoundedSuperellipseBorder(
          borderRadius: radius,
          side: _focused
              ? BorderSide(color: a.accent, width: 2)
              : BorderSide.none,
        ),
      ),
      child: widget.inset
          ? content
          : ClipRSuperellipse(borderRadius: radius, child: content),
    );
    if (tap == null) return surface;
    return FocusableActionDetector(
      key: widget.tapKey,
      mouseCursor: SystemMouseCursors.click,
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (ActivateIntent intent) {
            tap();
            return null;
          },
        ),
      },
      onShowFocusHighlight: (bool value) {
        if (_focused != value) setState(() => _focused = value);
      },
      child: Semantics(
        label: widget.semanticLabel,
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => _setPressed(true),
          onTapUp: (_) => _setPressed(false),
          onTapCancel: () => _setPressed(false),
          onTap: tap,
          child: surface,
        ),
      ),
    );
  }
}

/// 大字（[HomeWidgetFigure]）下面挂一行副行（今日时长 / 目标进度）时的排法：按自己
/// **实际拿到的高度**排，不靠裁剪（TinO49VcdQ：此前按整格高度判断矮不矮、放不下就
/// 竖向居中裁掉，窄窗口里副行被切掉下半截）。
///
/// - 副行按自然高度完整画出，大字收进剩下的高度（[HomeWidgetFigure] 自带等比缩小）；
/// - 剩下的高度连 [minFigureHeight] 都不够时只画大字（大字是格子的核心，副行让位）；
/// - 整组按 [alignment] 摆（默认高度方向居中、起始侧对齐；Apple 分区卡传
///   [AlignmentDirectional.topStart]，大字贴着卡头排，各卡「标题 → 数字」间距一致）。
class HomeWidgetFigureWithLine extends StatelessWidget {
  const HomeWidgetFigureWithLine({
    super.key,
    required this.figure,
    required this.line,
    required this.lineStyle,
    this.gap = 4,
    this.minFigureHeight = 24,
    this.alignment = AlignmentDirectional.centerStart,
  });

  final Widget figure;

  /// 副行；null = 只有大字。
  final Widget? line;

  /// 副行文字的样式，用来估副行占多高（见 [homeWidgetLineExtent]）。
  final TextStyle lineStyle;

  /// 大字与副行之间的间距。
  final double gap;

  /// 挂副行时大字至少留这么高，不够就不挂副行。
  final double minFigureHeight;

  /// 内容区比整组高时整组摆在哪。
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final Widget? l = line;
        final bool showLine =
            l != null &&
            (!box.maxHeight.isFinite ||
                box.maxHeight >=
                    minFigureHeight +
                        gap +
                        homeWidgetLineExtent(context, lineStyle));
        final Widget column = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (box.maxHeight.isFinite) Flexible(child: figure) else figure,
            if (showLine) ...<Widget>[SizedBox(height: gap), l],
          ],
        );
        if (!box.maxHeight.isFinite) return column;
        return Align(alignment: alignment, child: column);
      },
    );
  }
}

/// 一行 [style] 文字在当前文字缩放下最多占多高：给了行高倍数按它算，没给时按 1.5 倍
/// 字号保守估（CJK 回退字体的自然行高约 1.3～1.45 倍），宁可多留也不让副行放不下。
/// 排版引擎把每行的上伸 / 下伸各自取整，实际行高是整数、最多比小数值多不到 1px，
/// 这里取到那个上限。
double homeWidgetLineExtent(BuildContext context, TextStyle style) {
  final TextStyle resolved = DefaultTextStyle.of(context).style.merge(style);
  final double exact =
      MediaQuery.textScalerOf(
        context,
      ).scale(resolved.fontSize ?? kDefaultFontSize) *
      math.max(resolved.height ?? 1.5, 1.0);
  return exact.floorToDouble() + 1;
}

/// 首页小组件分区卡（非海报色块）的配色、小标题与卡面（页面级皮肤契约）。按内容层选
/// （[fushiStyleByContentSkin]）：Apple 设计系统与 Fushi 设计（非墨水屏）都是 iOS
/// 小组件卡（[HomeAppleWidgetCard]，强调色取主题色），墨水屏是 M3E 卡（2026-12-15
/// 用户：Fushi 的首页直接用 Apple 实现）。
sealed class _FrameSkin implements FushiSkinStyle {
  const _FrameSkin();

  static _FrameSkin of(BuildContext context) =>
      fushiStyleByContentSkin<_FrameSkin>(
        context,
        material: () => const _FrameMaterialSkin(),
        apple: () => const _FrameAppleSkin(),
      );

  /// 正文 / 次要 / 强调色。
  ({Color foreground, Color muted, Color accent}) palette(
    BuildContext context,
    FushiDesignTokens tokens,
  );

  /// 小标题色。
  Color headerColor(BuildContext context, {required bool attention});

  /// 封面架（[HomeWidgetFrame.bare]）的分区标题字样。
  TextStyle sectionStyle(BuildContext context, Color color);

  /// 小标题字样。
  TextStyle headerStyle(BuildContext context, Color color);

  /// 小标题图标尺寸。
  double headerIconSize(TextStyle headerStyle);

  /// 小标题与正文的间距。
  double get headerGap;

  /// 非海报大数字按系统字号排好的整块（Apple Health 摘要卡：label 粗体 +
  /// secondaryLabel 单位）；null = 走调用方的 display / headline 字阶（M3E）。
  Widget? systemFigure(
    BuildContext context, {
    required String value,
    required String? unit,
    required bool large,
    required Color? foreground,
    required Color? muted,
  });

  /// 卡面（[onTap] 为 null 时不可点）。
  Widget sectionCard(
    BuildContext context, {
    required Key? tapKey,
    required VoidCallback? onTap,
    required String? semanticLabel,
    required EdgeInsets padding,
    required Color? fill,
    required Widget child,
  });
}

final class _FrameMaterialSkin extends _FrameSkin {
  const _FrameMaterialSkin();

  @override
  ({Color foreground, Color muted, Color accent}) palette(
    BuildContext context,
    FushiDesignTokens tokens,
  ) => (
    foreground: tokens.surfaces.onSurface,
    muted: tokens.type.metadata.color ?? tokens.surfaces.onVariant,
    accent: tokens.surfaces.primary,
  );

  @override
  Color headerColor(BuildContext context, {required bool attention}) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return attention
        ? Theme.of(context).colorScheme.error
        : tokens.type.sectionLabel.color ?? tokens.surfaces.onVariant;
  }

  @override
  TextStyle sectionStyle(BuildContext context, Color color) => context
      .fushiType
      .titleMedium
      .copyWith(color: color, height: 1.2, fontWeight: FontWeight.w700);

  @override
  TextStyle headerStyle(BuildContext context, Color color) => context
      .fushiType
      .labelMedium
      .copyWith(color: color, height: 1.2, fontWeight: FontWeight.w600);

  @override
  double headerIconSize(TextStyle headerStyle) => 14;

  @override
  double get headerGap => kHomeWidgetHeaderGap;

  /// M3E 大数字走 display / headline 字阶（由调用方排）。
  @override
  Widget? systemFigure(
    BuildContext context, {
    required String value,
    required String? unit,
    required bool large,
    required Color? foreground,
    required Color? muted,
  }) => null;

  /// 与原 `_sectionCard` 同口径（墨水屏描边）。
  @override
  Widget sectionCard(
    BuildContext context, {
    required Key? tapKey,
    required VoidCallback? onTap,
    required String? semanticLabel,
    required EdgeInsets padding,
    required Color? fill,
    required Widget child,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool eink = isEinkTheme(context);
    return Material(
      color: tokens.surfaces.group,
      // 2026-12-15 用户：首页小组件学 iOS 小组件——更圆、连续曲率（超椭圆）。
      shape: shellShape(
        context,
        kHomeWidgetCardRadius,
        side: eink
            ? BorderSide(color: tokens.surfaces.outline)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: onTap == null
          ? Padding(padding: padding, child: child)
          : Semantics(
              label: semanticLabel,
              button: true,
              child: InkWell(
                key: tapKey,
                onTap: onTap,
                child: Padding(padding: padding, child: child),
              ),
            ),
    );
  }
}

/// Apple 分区卡（iOS Health / Fitness「摘要」卡与 iOS 小组件口径）：文字与配色一律取
/// [FushiAppleColors]——正文 label、次要 secondaryLabel、强调 accent；小标题（图标 +
/// 文字）一律 footnote semibold 的 secondaryLabel——各卡同色，不按类别着色、「追踪」
/// 要处理时也不变红（状态由正文表达）；颜色只留给封面与主题色（设计稿 2026-12-22）。
final class _FrameAppleSkin extends _FrameSkin {
  const _FrameAppleSkin();

  @override
  ({Color foreground, Color muted, Color accent}) palette(
    BuildContext context,
    FushiDesignTokens tokens,
  ) {
    final FushiAppleColors apple = appleColorsOf(context);
    return (
      foreground: apple.label,
      muted: apple.secondaryLabel,
      accent: apple.accent,
    );
  }

  @override
  Color headerColor(BuildContext context, {required bool attention}) =>
      appleColorsOf(context).secondaryLabel;

  /// title3 semibold 口径的分区标题。
  @override
  TextStyle sectionStyle(BuildContext context, Color color) => appleTextStyle(
    context,
    size: 17 * FushiAppleMetrics.of(context).scale,
    weight: FontWeight.w700,
    height: 1.2,
    color: color,
  );

  /// footnote semibold（iOS 13，macOS 档按 [FushiAppleMetrics.scale] 放大）。
  @override
  TextStyle headerStyle(BuildContext context, Color color) =>
      FushiAppleMetrics.of(context)
          .footnoteStyle(context)
          .copyWith(color: color, height: 1.2, fontWeight: FontWeight.w600);

  @override
  double headerIconSize(TextStyle headerStyle) => headerStyle.fontSize ?? 13;

  @override
  double get headerGap => kHomeWidgetAppleHeaderGap;

  /// Apple（Health 摘要卡）：大数字 label 粗体、单位 secondaryLabel semibold。
  @override
  Widget? systemFigure(
    BuildContext context, {
    required String value,
    required String? unit,
    required bool large,
    required Color? foreground,
    required Color? muted,
  }) {
    final String? u = unit;
    final FushiAppleColors a = appleColorsOf(context);
    final FushiAppleMetrics m = FushiAppleMetrics.of(context);
    final double bodyLineHeight =
        Theme.of(context).textTheme.bodyLarge?.height ?? 1.25;
    final double valueSize =
        (m.desktop ? (large ? 28 : 22) : (large ? 34 : 28)) * m.scale;
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Text.rich(
        TextSpan(
          children: <InlineSpan>[
            TextSpan(
              text: value,
              style: appleTextStyle(
                context,
                size: valueSize,
                weight: FontWeight.w700,
                height: 1.1,
                color: foreground ?? a.label,
              ),
            ),
            if (u != null)
              TextSpan(
                text: ' $u',
                // 单位沿用 bodyLarge 的行高（与数字同一行盒）。
                style: appleTextStyle(
                  context,
                  size: m.subtitleSize,
                  weight: FontWeight.w600,
                  height: bodyLineHeight,
                  color: muted ?? a.secondaryLabel,
                ),
              ),
          ],
        ),
        maxLines: 1,
        softWrap: false,
      ),
    );
  }

  /// secondarySystemGroupedBackground 实色、连续曲率圆角，按压是系统高亮（不画
  /// 墨水）。
  @override
  Widget sectionCard(
    BuildContext context, {
    required Key? tapKey,
    required VoidCallback? onTap,
    required String? semanticLabel,
    required EdgeInsets padding,
    required Color? fill,
    required Widget child,
  }) => HomeAppleWidgetCard(
    tapKey: tapKey,
    onTap: onTap,
    semanticLabel: semanticLabel,
    padding: padding,
    fill: fill,
    child: child,
  );
}

/// 小组件里的实色胶囊主按钮（「开始复习」「去处理」）：Fushi 与 Apple 设计同一份 Cupertino
/// 实色胶囊（强调色底，按下变淡），墨水屏是 M3E 实心按钮。
class HomeCapsuleButton extends StatelessWidget {
  const HomeCapsuleButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.prominent = true,
  });

  /// false = 次要动作（浅灰底 + 强调色字）。
  final bool prominent;

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    // 最窄的格子放不下时等比缩小，不出省略号（首页大字 / 计数同一规则）。
    final Widget text = FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(label, maxLines: 1, softWrap: false),
    );
    return FushiContentSkinSwitch(
      apple: (BuildContext context) => fushiAppleBorderedButton(
        context,
        prominent: prominent,
        onPressed: onPressed,
        label: text,
        size: FushiButtonSize.xs,
      ),
      material: (_) => prominent
          ? FushiFilledButton(
              size: FushiButtonSize.xs,
              onPressed: onPressed,
              child: text,
            )
          : FushiFilledButton.tonal(
              size: FushiButtonSize.xs,
              onPressed: onPressed,
              child: text,
            ),
    );
  }
}
