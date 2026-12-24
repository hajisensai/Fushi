import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_expressive_progress.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show fushiAppleCompact;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show fushiAppleMacScale;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

// 反馈族（进度条 / 转圈 / tooltip）的「设计系统分派」包装：构造参数与
// Material 原控件逐个同名同型，调用点只改类名。
//
// MD3 设计系统：Material 3 Expressive（2025）的波浪进度——线性
// [FushiWavyLinearProgress]、圆形 [FushiWavyCircularProgress]（见
// fushi_expressive_progress.dart；Flutter 3.44 内核没有 Expressive 组件，
// 自绘）。墨水屏、显式 `year2023: true`、外部 `controller` 驱动时退回
// Material 原控件（墨水屏的处理在主题里），`.adaptive` 在 iOS / macOS 平台
// 仍是原控件的 Cupertino 菊花。
//
// Apple 设计系统：
// - 线性进度 = [FushiAppleLinearProgress]，库的 `GlassProgressIndicator.linear`；
// - 圆形进度：不定态 = iOS / macOS 菊花（[fushiAppleActivityIndicator]，
//   cupertino_ui 的 [CupertinoActivityIndicator]），确定态 =
//   [FushiAppleProgressRing]，库的 `GlassProgressIndicator.circular`；
// - tooltip 保留 [Tooltip] 的触发 / 定位 / 无障碍行为（库与 cupertino_ui 都没有
//   悬停提示），气泡是库的 [GlassContainer]。

/// Apple 控件尺寸档：桌面（macOS / Windows / Linux）用 macOS 尺寸。
bool _appleDesktop(BuildContext context) {
  return switch (Theme.of(context).platform) {
    TargetPlatform.macOS ||
    TargetPlatform.windows ||
    TargetPlatform.linux => true,
    _ => false,
  };
}

/// MD3 下是否退回 Material 原控件：墨水屏（波浪 / 动画在墨水屏上是持续局部
/// 刷新）、调用方显式要 2023 版、外部 controller 驱动动画（自绘控件不吃它）、
/// 主题关了 Material 3。
bool _useNativeMaterial(
  BuildContext context,
  bool? year2023,
  AnimationController? controller,
) {
  return isEinkTheme(context) ||
      year2023 == true ||
      controller != null ||
      !Theme.of(context).useMaterial3;
}

/// Apple 下进度色：调用方显式给的照用，否则强调色。**不读**主题的
/// progressIndicatorTheme——那是 MD3 的配色（secondaryContainer 轨道等），
/// 在 Apple 下会把 systemFill 轨道染成别的灰。
Color _appleIndicatorColor(
  BuildContext context,
  Color? color,
  Animation<Color?>? valueColor,
) {
  return valueColor?.value ?? color ?? appleColorsOf(context).accent;
}

/// MD3 下进度色：显式参数 → 主题 → primary（与 Material 原控件同优先级）。
Color _md3IndicatorColor(
  BuildContext context,
  Color? color,
  Animation<Color?>? valueColor,
) {
  final ThemeData theme = Theme.of(context);
  return valueColor?.value ??
      color ??
      theme.progressIndicatorTheme.color ??
      theme.colorScheme.primary;
}

/// 有 [valueColor] 动画时随动画重建（Material 原控件同样跟随它）。
Widget _followValueColor(Animation<Color?>? valueColor, WidgetBuilder builder) {
  if (valueColor == null) return Builder(builder: builder);
  return AnimatedBuilder(
    animation: valueColor,
    builder: (BuildContext context, _) => builder(context),
  );
}

/// [LinearProgressIndicator] 的设计系统分派版。
class FushiLinearProgressIndicator extends StatelessWidget {
  const FushiLinearProgressIndicator({
    super.key,
    this.value,
    this.backgroundColor,
    this.color,
    this.valueColor,
    this.minHeight,
    this.semanticsLabel,
    this.semanticsValue,
    this.borderRadius,
    this.stopIndicatorColor,
    this.stopIndicatorRadius,
    this.trackGap,
    this.year2023,
    this.controller,
    this.wavy = true,
  });

  final double? value;
  final Color? backgroundColor;
  final Color? color;
  final Animation<Color?>? valueColor;
  final double? minHeight;
  final String? semanticsLabel;
  final String? semanticsValue;
  final BorderRadiusGeometry? borderRadius;
  final Color? stopIndicatorColor;
  final double? stopIndicatorRadius;
  final double? trackGap;
  final bool? year2023;
  final AnimationController? controller;

  /// MD3 确定态的 M3E 形态：true = 波浪（大面积进度）；false = 平直静止（封面 /
  /// 卡片上的小进度条），仍保留 M3E 的轨道间隙与末端停止点、不跑动画，高度恰为
  /// [minHeight]。
  final bool wavy;

  @override
  Widget build(BuildContext context) {
    if (!isGlassDesign(context)) {
      if (_useNativeMaterial(context, year2023, controller)) {
        return LinearProgressIndicator(
          value: value,
          backgroundColor: backgroundColor,
          color: color,
          valueColor: valueColor,
          minHeight: minHeight,
          semanticsLabel: semanticsLabel,
          semanticsValue: semanticsValue,
          borderRadius: borderRadius,
          stopIndicatorColor: stopIndicatorColor,
          stopIndicatorRadius: stopIndicatorRadius,
          trackGap: trackGap,
          year2023: year2023,
          controller: controller,
        );
      }
      return _followValueColor(valueColor, (BuildContext context) {
        final ThemeData theme = Theme.of(context);
        final ProgressIndicatorThemeData it = theme.progressIndicatorTheme;
        final double stroke = minHeight ?? it.linearMinHeight ?? 4;
        final Widget bar = FushiWavyLinearProgress(
          value: value,
          color: _md3IndicatorColor(context, color, valueColor),
          trackColor:
              backgroundColor ??
              it.linearTrackColor ??
              theme.colorScheme.secondaryContainer,
          strokeWidth: stroke,
          trackGap: trackGap ?? it.trackGap ?? 4,
          stopIndicatorColor: stopIndicatorColor ?? it.stopIndicatorColor,
          stopIndicatorRadius: stopIndicatorRadius ?? it.stopIndicatorRadius,
          semanticsLabel: semanticsLabel,
          semanticsValue: semanticsValue,
          waving: wavy,
        );
        // 平直形态：高度钉成线宽，画家按实际高度把振幅收成 0（不留波浪的上下余量）。
        return wavy || value == null
            ? bar
            : SizedBox(height: stroke, child: bar);
      });
    }
    return _followValueColor(valueColor, (BuildContext context) {
      return FushiAppleLinearProgress(
        value: value,
        height: minHeight,
        color: _appleIndicatorColor(context, color, valueColor),
        trackColor: backgroundColor ?? appleColorsOf(context).fill,
        semanticsLabel: semanticsLabel,
        semanticsValue: semanticsValue,
      );
    });
  }
}

/// Apple 线性进度条：库的 `GlassProgressIndicator.linear`，撑满父级宽度（与
/// Material 线性进度条一致）。高度 [height] 给了就用，否则触屏 4、桌面 3。
///
/// 库不做、在这里补的：确定态值变化的 200ms 过渡（iOS UIProgressView 的
/// setProgress(animated:)）；系统「减少动态效果」时不定态改成静止的半透明满条；
/// 调用方给的语义（库的默认标签是英文 Progress）。
class FushiAppleLinearProgress extends StatelessWidget {
  const FushiAppleLinearProgress({
    super.key,
    this.value,
    this.height,
    this.color,
    this.trackColor,
    this.semanticsLabel,
    this.semanticsValue,
  });

  final double? value;
  final double? height;
  final Color? color;
  final Color? trackColor;
  final String? semanticsLabel;
  final String? semanticsValue;

  @override
  Widget build(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final double height = this.height ?? (_appleDesktop(context) ? 3.0 : 4.0);
    final Color color = this.color ?? apple.accent;
    final double? value = this.value?.clamp(0.0, 1.0);

    Widget bar(double? v, Color fill) => GlassProgressIndicator.linear(
      value: v,
      height: height,
      minWidth: double.infinity,
      color: fill,
      backgroundColor: trackColor ?? apple.fill,
    );

    final Widget indicator;
    if (value != null) {
      indicator = _animatedProgress(
        context,
        value,
        (double v) => bar(v, color),
      );
    } else if (fushiMotionEnabled(context)) {
      // 库的不定态短条从轨道外（-30%）滑到轨道外（130%），自己不裁。
      indicator = ClipRRect(
        borderRadius: BorderRadius.circular(height / 2),
        child: bar(null, color),
      );
    } else {
      indicator = bar(1, color.withValues(alpha: color.a * 0.5));
    }
    return _progressSemantics(
      label: semanticsLabel,
      value: semanticsValue,
      progress: value,
      child: RepaintBoundary(child: indicator),
    );
  }
}

/// Apple 确定进度圆环：库的 `GlassProgressIndicator.circular`，从 12 点顺时针
/// （RTL 逆时针），值变化平滑过渡。默认 [size] 36、[strokeWidth] 3。
class FushiAppleProgressRing extends StatelessWidget {
  const FushiAppleProgressRing({
    super.key,
    required this.value,
    required this.color,
    required this.trackColor,
    this.strokeWidth = 3,
    this.size = 36,
    this.semanticsLabel,
    this.semanticsValue,
  });

  final double value;
  final Color color;
  final Color trackColor;
  final double strokeWidth;
  final double size;
  final String? semanticsLabel;
  final String? semanticsValue;

  @override
  Widget build(BuildContext context) {
    final double v = value.clamp(0.0, 1.0);
    return _progressSemantics(
      label: semanticsLabel,
      value: semanticsValue,
      progress: v,
      child: Transform.flip(
        // 库的圆环恒为顺时针。
        flipX: Directionality.of(context) == TextDirection.rtl,
        child: _animatedProgress(
          context,
          v,
          (double animated) => GlassProgressIndicator.circular(
            value: animated,
            size: size,
            strokeWidth: strokeWidth,
            color: color,
            backgroundColor: trackColor,
          ),
        ),
      ),
    );
  }
}

/// 确定态进度的值过渡（库直接跳到新值）。
Widget _animatedProgress(
  BuildContext context,
  double value,
  Widget Function(double value) builder,
) {
  return TweenAnimationBuilder<double>(
    tween: Tween<double>(end: value),
    duration: fushiMotionDuration(context, Durations.short4),
    curve: Curves.easeOut,
    builder: (BuildContext _, double v, Widget? _) => builder(v),
  );
}

/// 用调用方的标签 / 百分比代替库自带的语义：库没给标签时读英文 Progress，且每次
/// 变化都当 live region 播报。
Widget _progressSemantics({
  required String? label,
  required String? value,
  required double? progress,
  required Widget child,
}) {
  return Semantics(
    label: label,
    value: value ?? (progress == null ? null : '${(progress * 100).round()}%'),
    child: ExcludeSemantics(child: child),
  );
}

/// Apple 不定态菊花：系统灰（secondaryLabel），半径取 iOS 的两档——常规 10
/// （外框 ≥ 28）、小号 8；外框比菊花还小（调用点常塞进 14~20 的紧 SizedBox）
/// 时整体等比缩小而不是被裁。
Widget fushiAppleActivityIndicator(
  BuildContext context, {
  double size = 36,
  Color? color,
  double? radius,
}) {
  return SizedBox.square(
    dimension: size,
    child: Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: CupertinoActivityIndicator(
          radius: radius ?? (size >= 28 ? 10 : 8),
          color: color ?? appleColorsOf(context).secondaryLabel,
        ),
      ),
    ),
  );
}

enum _CircularVariant { material, adaptive }

/// [CircularProgressIndicator] 的设计系统分派版（含 `.adaptive`）。
class FushiCircularProgressIndicator extends StatelessWidget {
  const FushiCircularProgressIndicator({
    super.key,
    this.value,
    this.backgroundColor,
    this.color,
    this.valueColor,
    this.strokeWidth,
    this.strokeAlign,
    this.semanticsLabel,
    this.semanticsValue,
    this.strokeCap,
    this.constraints,
    this.trackGap,
    this.year2023,
    this.padding,
    this.controller,
  }) : _variant = _CircularVariant.material;

  const FushiCircularProgressIndicator.adaptive({
    super.key,
    this.value,
    this.backgroundColor,
    this.valueColor,
    this.strokeWidth,
    this.semanticsLabel,
    this.semanticsValue,
    this.strokeCap,
    this.strokeAlign,
    this.constraints,
    this.trackGap,
    this.year2023,
    this.padding,
    this.controller,
  }) : color = null,
       _variant = _CircularVariant.adaptive;

  final double? value;
  final Color? backgroundColor;
  final Color? color;
  final Animation<Color?>? valueColor;
  final double? strokeWidth;
  final double? strokeAlign;
  final String? semanticsLabel;
  final String? semanticsValue;
  final StrokeCap? strokeCap;
  final BoxConstraints? constraints;
  final double? trackGap;
  final bool? year2023;
  final EdgeInsetsGeometry? padding;
  final AnimationController? controller;
  final _CircularVariant _variant;

  /// Apple 下的默认外框（Material 2023 版的 `_kMinCircularProgressIndicatorSize`）。
  static const double _kAppleDefaultSize = 36;

  /// MD3 2024 / Expressive 的默认外框 40、内边距 4（与原控件布局尺寸一致）。
  static const double _kMd3DefaultSize = 40;

  Widget _buildNative() {
    switch (_variant) {
      case _CircularVariant.material:
        return CircularProgressIndicator(
          value: value,
          backgroundColor: backgroundColor,
          color: color,
          valueColor: valueColor,
          strokeWidth: strokeWidth,
          strokeAlign: strokeAlign,
          semanticsLabel: semanticsLabel,
          semanticsValue: semanticsValue,
          strokeCap: strokeCap,
          constraints: constraints,
          trackGap: trackGap,
          year2023: year2023,
          padding: padding,
          controller: controller,
        );
      case _CircularVariant.adaptive:
        return CircularProgressIndicator.adaptive(
          value: value,
          backgroundColor: backgroundColor,
          valueColor: valueColor,
          strokeWidth: strokeWidth,
          semanticsLabel: semanticsLabel,
          semanticsValue: semanticsValue,
          strokeCap: strokeCap,
          strokeAlign: strokeAlign,
          constraints: constraints,
          trackGap: trackGap,
          year2023: year2023,
          padding: padding,
          controller: controller,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!isGlassDesign(context)) {
      // MD3 下 `.adaptive` 与默认构造器同样画 M3E 波浪环（BUG-3309）；只有走原生
      // Material 控件的情形（墨水屏 / year2023 / 外部 controller / 非 M3）才落到
      // [_buildNative]，那里 `.adaptive` 仍交给 SDK 的平台分派。
      if (_useNativeMaterial(context, year2023, controller)) {
        return _buildNative();
      }
      return _followValueColor(valueColor, (BuildContext context) {
        final ThemeData theme = Theme.of(context);
        final ProgressIndicatorThemeData it = theme.progressIndicatorTheme;
        final BoxConstraints? box = constraints ?? it.constraints;
        return FushiWavyCircularProgress(
          value: value,
          size: box != null && box.minWidth > 0
              ? box.minWidth
              : _kMd3DefaultSize,
          padding:
              padding ?? it.circularTrackPadding ?? const EdgeInsets.all(4),
          strokeWidth: strokeWidth ?? it.strokeWidth ?? 4,
          trackGap: trackGap ?? it.trackGap ?? 4,
          color: _md3IndicatorColor(context, color, valueColor),
          trackColor:
              backgroundColor ??
              it.circularTrackColor ??
              theme.colorScheme.secondaryContainer,
          semanticsLabel: semanticsLabel,
          semanticsValue: semanticsValue,
        );
      });
    }
    return _followValueColor(valueColor, (BuildContext context) {
      final BoxConstraints? box = constraints;
      final double size = box != null && box.minWidth > 0
          ? box.minWidth
          : _kAppleDefaultSize;
      final double? v = value;
      Widget indicator;
      if (v == null) {
        // iOS / macOS 的不定态进度是菊花（UIActivityIndicatorView /
        // NSProgressIndicator spinning），不是转圈弧线。颜色：调用方显式给的
        // 照用，否则系统灰。
        indicator = fushiAppleActivityIndicator(
          context,
          size: size,
          color: valueColor?.value ?? color,
        );
        if (semanticsLabel != null) {
          indicator = Semantics(label: semanticsLabel, child: indicator);
        }
      } else {
        indicator = FushiAppleProgressRing(
          value: v,
          size: size,
          strokeWidth: strokeWidth ?? (size <= 24 ? 2 : 3),
          color: _appleIndicatorColor(context, color, valueColor),
          trackColor: backgroundColor ?? appleColorsOf(context).fill,
          semanticsLabel: semanticsLabel,
          semanticsValue: semanticsValue,
        );
      }
      final EdgeInsetsGeometry? p = padding;
      if (p != null) indicator = Padding(padding: p, child: indicator);
      return indicator;
    });
  }
}

/// [Tooltip] 的设计系统分派版。
///
/// 玻璃形态仍是 [Tooltip]（悬停 / 长按 / 键盘触发、定位、自动消失、无障碍提示
/// 全部照旧）——库的 `GlassTip` 是控制器驱动的引导卡、cupertino_ui 没有提示控件；
/// 气泡本体是库的 [GlassContainer]：Tooltip 的 decoration 只能是
/// [Decoration]（画不了着色器玻璃），所以把它置空透明，再把消息包进
/// `WidgetSpan(GlassContainer(...))` 作为 richMessage。语义改由外层
/// `Semantics(tooltip:)` 提供（WidgetSpan 的纯文本是占位符，不能直接读）。
class FushiTooltip extends StatelessWidget {
  const FushiTooltip({
    super.key,
    this.message,
    this.richMessage,
    this.height,
    this.constraints,
    this.padding,
    this.margin,
    this.verticalOffset,
    this.preferBelow,
    this.excludeFromSemantics,
    this.decoration,
    this.textStyle,
    this.textAlign,
    this.waitDuration,
    this.showDuration,
    this.exitDuration,
    this.enableTapToDismiss = true,
    this.triggerMode,
    this.enableFeedback,
    this.onTriggered,
    this.mouseCursor,
    this.ignorePointer,
    this.positionDelegate,
    this.child,
  });

  final String? message;
  final InlineSpan? richMessage;
  final double? height;
  final BoxConstraints? constraints;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double? verticalOffset;
  final bool? preferBelow;
  final bool? excludeFromSemantics;
  final Decoration? decoration;
  final TextStyle? textStyle;
  final TextAlign? textAlign;
  final Duration? waitDuration;
  final Duration? showDuration;
  final Duration? exitDuration;
  final bool enableTapToDismiss;
  final TooltipTriggerMode? triggerMode;
  final bool? enableFeedback;
  final TooltipTriggeredCallback? onTriggered;
  final MouseCursor? mouseCursor;
  final bool? ignorePointer;
  final TooltipPositionDelegate? positionDelegate;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    if (!isGlassDesign(context)) {
      return Tooltip(
        message: message,
        richMessage: richMessage,
        height: height,
        constraints: constraints,
        padding: padding,
        margin: margin,
        verticalOffset: verticalOffset,
        preferBelow: preferBelow,
        excludeFromSemantics: excludeFromSemantics,
        decoration: decoration,
        textStyle: textStyle,
        textAlign: textAlign,
        waitDuration: waitDuration,
        showDuration: showDuration,
        exitDuration: exitDuration,
        enableTapToDismiss: enableTapToDismiss,
        triggerMode: triggerMode,
        enableFeedback: enableFeedback,
        onTriggered: onTriggered,
        mouseCursor: mouseCursor,
        ignorePointer: ignorePointer,
        positionDelegate: positionDelegate,
        child: child,
      );
    }

    // 先保留 Tooltip 的空消息语义，再把内容包进 WidgetSpan：占位符的
    // toPlainText 非空，否则没有提示文案的标题也会弹出空玻璃气泡。
    final String plain = message ?? richMessage?.toPlainText() ?? '';
    if (plain.isEmpty) return child ?? const SizedBox.shrink();

    final ThemeData theme = Theme.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    final TooltipThemeData tooltipTheme = TooltipTheme.of(context);
    // macOS 档（宽窗 / 桌面）是 NSToolTip 式小圆角矩形；iOS 档是圆角 15 的
    // 胶囊（单行时 = 半高，正好全胶囊）。
    final bool compact = fushiAppleCompact(context);
    final double macScale = compact ? fushiAppleMacScale(context) : 1;
    final TextStyle bubbleStyle =
        (theme.textTheme.labelMedium ?? const TextStyle())
            .copyWith(
              color: apple.label,
              fontSize: compact ? 12 * macScale : 13,
              fontWeight: compact ? FontWeight.w400 : FontWeight.w500,
              height: 1.25,
            )
            .merge(textStyle);
    final TextAlign align =
        textAlign ?? tooltipTheme.textAlign ?? TextAlign.start;
    final InlineSpan content = richMessage ?? TextSpan(text: message ?? '');
    final double radius = compact ? 6 * macScale : 15;

    // 气泡是承载文字的浮层：厚材质（[fushiThickMaterialSettings]，自带一层），
    // 不是控件级薄玻璃——tooltip 常压在视频画面 / 封面 / 正文上，薄玻璃的 53% /
    // 12% 填充在亮暗交错的画面上等于没有底板，只剩裸字。
    final Widget bubble = GlassContainer(
      useOwnLayer: true,
      shape: LiquidRoundedSuperellipse(borderRadius: radius),
      quality: fushiGlassQuality(context),
      settings: fushiThickMaterialSettings(context),
      platformViewBackdrop: fushiGlassOverPlatformView(context),
      padding:
          padding ??
          tooltipTheme.padding ??
          (compact
              ? EdgeInsets.symmetric(
                  horizontal: 8 * macScale,
                  vertical: 4 * macScale,
                )
              : const EdgeInsets.symmetric(horizontal: 12, vertical: 6)),
      child: Text.rich(content, style: bubbleStyle, textAlign: align),
    );

    Widget result = Tooltip(
      richMessage: WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: bubble,
      ),
      height: height,
      constraints: constraints,
      padding: EdgeInsets.zero,
      margin: margin,
      verticalOffset: verticalOffset,
      preferBelow: preferBelow,
      excludeFromSemantics: true,
      decoration: const BoxDecoration(),
      textAlign: align,
      waitDuration: waitDuration,
      showDuration: showDuration,
      exitDuration: exitDuration,
      enableTapToDismiss: enableTapToDismiss,
      triggerMode: triggerMode,
      enableFeedback: enableFeedback,
      onTriggered: onTriggered,
      mouseCursor: mouseCursor,
      ignorePointer: ignorePointer,
      // 默认按目标的上 / 下沿留 [kFushiTooltipGap] 定位（Tooltip 自带的
      // verticalOffset 量的是到目标**中心**的距离，高按钮上气泡贴着下沿）。
      positionDelegate:
          positionDelegate ??
          (verticalOffset == null && tooltipTheme.verticalOffset == null
              ? fushiTooltipEdgePosition
              : null),
      child: child,
    );
    final bool exclude =
        excludeFromSemantics ?? tooltipTheme.excludeFromSemantics ?? false;
    if (!exclude && plain.isNotEmpty) {
      result = Semantics(tooltip: plain, child: result);
    }
    return result;
  }
}

/// Apple tooltip 气泡与目标上 / 下沿的间距。
const double kFushiTooltipGap = 6;

/// Apple tooltip 的默认定位：按目标**边沿**（而非中心）留 [kFushiTooltipGap]，
/// 优先在下方、放不下翻到上方，水平居中并离屏幕边至少 8。
Offset fushiTooltipEdgePosition(TooltipPositionContext context) {
  return positionDependentBox(
    size: context.overlaySize,
    childSize: context.tooltipSize,
    target: context.target,
    verticalOffset: context.targetSize.height / 2 + kFushiTooltipGap,
    preferBelow: context.preferBelow,
    margin: 8,
  );
}
