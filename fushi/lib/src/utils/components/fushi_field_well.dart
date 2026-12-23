/// 笔记编辑器的「纸面」底框与它的配套观感（拍板 Z58zEM6kX_ 的设计图）：文字、源码、
/// 注音、释义、图片、音频的内容一律放进同一种底框，正在编辑的那个字段底框与字段名
/// 一起换成强调色。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/apple/apple_radii.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';

/// 底框的最小高度（单行内容）；内容更矮时由调用方竖直居中。
const double kFushiFieldWellMinHeight = 48;

/// 编辑态的强调色：M3E（含墨水屏）取 primary，Apple 取系统强调色。
Color fushiFieldAccentOf(BuildContext context) => isGlassDesign(context)
    ? appleColorsOf(context).accent
    : Theme.of(context).colorScheme.primary;

/// 字段名：正文色加粗（与下面的常规字重内容拉开），[editing] 时换强调色。
TextStyle fushiFieldTitleStyle(BuildContext context, {bool editing = false}) =>
    context.fushiType.labelLarge.copyWith(
      color: editing
          ? fushiFieldAccentOf(context)
          : Theme.of(context).colorScheme.onSurface,
      fontWeight: FontWeight.w600,
    );

/// 底框里文字内容（输入框、注音、排版）共用的留白。
EdgeInsets fushiFieldContentPadding(BuildContext context) =>
    EdgeInsets.symmetric(
      horizontal: isGlassDesign(context) ? 12 : 14,
      vertical: 11,
    );

/// 底框里输入框的正文样式：常规字重，与加粗的字段名分出主次，正文里加粗的字也
/// 看得出来。Apple 用输入框自己的系统字号（null）。
TextStyle? fushiFieldInputStyle(BuildContext context) => isGlassDesign(context)
    ? null
    : context.fushiType.bodyLarge.copyWith(
        color: Theme.of(context).colorScheme.onSurface,
      );

/// 一组字段的卡底色。M3E 比普通卡片再高一两级（浅 surfaceContainer / 深
/// surfaceContainerHigh），纸面才立得起来；Apple 与墨水屏用卡片默认底（null）。
Color? fushiFieldGroupCardColor(BuildContext context) {
  if (isGlassDesign(context) || isEinkTheme(context)) return null;
  final ColorScheme scheme = Theme.of(context).colorScheme;
  return scheme.brightness == Brightness.dark
      ? scheme.surfaceContainerHigh
      : scheme.surfaceContainer;
}

/// 字段工具栏里没选中的键的键面色。M3E 分组卡底最高到 surfaceContainerHigh，再高一级才看
/// 得见键面。
Color fushiFieldKeyColor(BuildContext context) {
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  return isGlassDesign(context)
      ? tokens.surfaces.search
      : tokens.surfaces.overlay;
}

/// 字段内容的底框。
///
/// @design dual
/// - M3E：surfaceContainerLowest、圆角 12、1px outlineVariant；编辑中 2px primary。
/// - Apple：浅色白 / 深色 tertiarySystemGroupedBackground 实色（内容层不用玻璃）、
///   圆角 10、0.5px separator；编辑中 1px 强调色 + 外圈 3px 聚焦环。
/// - 墨水屏：M3E 的形状，页面底色 + 描边方框，不靠灰阶。
///
/// 描边画在内容之上、不占布局：进出编辑态内容不位移，卡片渲染的预览也盖不住边。
class FushiFieldWell extends StatelessWidget {
  const FushiFieldWell({
    super.key,
    required this.child,
    this.editing = false,
    this.padding,
    this.height,
  });

  final Widget child;

  /// 这个字段正在编辑（输入框有焦点）。
  final bool editing;

  /// 内边距；null = 文字内容的默认留白。自带留白的内容（输入框、卡片渲染）传
  /// [EdgeInsets.zero]。
  final EdgeInsetsGeometry? padding;

  /// 定高（结构化预览按内容高度给）；null = 随内容。
  final double? height;

  @override
  Widget build(BuildContext context) {
    final bool apple = isGlassDesign(context);
    final bool eink = isEinkTheme(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color accent = fushiFieldAccentOf(context);
    final Color fill;
    final BorderRadius radius;
    final BorderSide side;
    if (apple) {
      final FushiAppleColors colors = appleColorsOf(context);
      fill = scheme.brightness == Brightness.dark
          ? colors.tertiaryGroupedBackground
          : Colors.white;
      radius = FushiAppleRadii.of(context).tileRadius;
      side = editing
          ? BorderSide(color: accent)
          : BorderSide(color: colors.separator, width: 0.5);
    } else {
      fill = eink ? scheme.surface : scheme.surfaceContainerLowest;
      radius = FushiDesignTokens.of(context).radii.controlRadius;
      side = editing
          ? BorderSide(color: accent, width: 2)
          : BorderSide(color: eink ? scheme.outline : scheme.outlineVariant);
    }
    return AnimatedContainer(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      width: double.infinity,
      height: height,
      // 单行也有稳定的高度：聚焦时才出现的尾部钮不把底框撑高一截。
      constraints: const BoxConstraints(minHeight: kFushiFieldWellMinHeight),
      clipBehavior: Clip.antiAlias,
      padding: padding ?? fushiFieldContentPadding(context),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: radius,
        boxShadow: apple
            ? <BoxShadow>[
                BoxShadow(
                  color: accent.withValues(alpha: editing ? 0.32 : 0),
                  spreadRadius: editing ? 3 : 0,
                ),
              ]
            : null,
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: radius,
        border: Border.fromBorderSide(side),
      ),
      child: child,
    );
  }
}
