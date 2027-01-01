import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoButton;
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassColorWell;
import 'package:material_ui/material_ui.dart';

enum FushiColorSwatchShape { block, dot }

class FushiColorSwatch extends StatelessWidget {
  const FushiColorSwatch({
    required this.color,
    super.key,
    this.size = 20,
    this.width,
    this.height,
    this.shape = FushiColorSwatchShape.block,
    this.selected = false,
    this.onTap,
    this.label,
    this.textColor,
    this.borderColor,
    this.overlay,
  });

  final Color color;
  final double size;
  final double? width;
  final double? height;
  final FushiColorSwatchShape shape;
  final bool selected;
  final VoidCallback? onTap;
  final String? label;
  final Color? textColor;
  final Color? borderColor;
  final Widget? overlay;

  /// 宽 [width]、带文字标签 [label] 的色卡实际占的宽：标签单行排，比色块宽时按标签
  /// 撑开。行容器据此声明尾部占宽，才知道放不放得下。
  static double widthWithLabel(
    BuildContext context, {
    required double width,
    required String label,
  }) {
    final TextPainter painter = TextPainter(
      text: TextSpan(
        text: label,
        style: DefaultTextStyle.of(
          context,
        ).style.merge(FushiDesignTokens.of(context).type.metadata),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final double labelWidth = painter.width.ceilToDouble();
    painter.dispose();
    return math.max(width, labelWidth);
  }

  @override
  Widget build(BuildContext context) {
    if (isGlassDesign(context)) return _buildApple(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool isDot = shape == FushiColorSwatchShape.dot;
    final double resolvedWidth = width ?? size;
    final double resolvedHeight = height ?? size;
    final BorderRadius inkRadius = isDot
        ? BorderRadius.circular(resolvedHeight / 2)
        : tokens.radii.chipRadius;
    final BorderSide borderSide = BorderSide(
      color: selected ? colors.primary : borderColor ?? colors.outlineVariant,
      width: selected ? 3 : 1,
    );
    final Color foreground = _swatchForegroundFor(color);
    final Widget? swatchOverlay = selected
        ? FushiIcon(FushiIcons.check, color: foreground, size: 20)
        : overlay;
    final Widget swatch = SizedBox(
      width: resolvedWidth,
      height: resolvedHeight,
      child: AnimatedContainer(
        duration: fushiMotionDuration(context, fushiMd3StateDuration),
        curve: fushiMd3StateCurve,
        decoration: BoxDecoration(
          color: color,
          shape: isDot ? BoxShape.circle : BoxShape.rectangle,
          borderRadius: isDot ? null : tokens.radii.chipRadius,
          border: Border.fromBorderSide(borderSide),
        ),
        child: swatchOverlay == null
            ? null
            : Center(
                child: IconTheme.merge(
                  data: IconThemeData(color: foreground, size: 20),
                  child: swatchOverlay,
                ),
              ),
      ),
    );
    return _buildSwatchInteractive(
      context,
      visual: swatch,
      inkRadius: inkRadius,
      selected: selected,
      onTap: onTap,
      label: label,
      textColor: textColor,
    );
  }
}

/// 设置行行尾的「当前颜色」指示（点整行打开取色对话框）。
///
/// - MD3：[FushiColorSwatch]（[shape] / [size] / [borderColor] 原样转交）。
/// - Apple：`liquid_glass_widgets` 1.30 的 [GlassColorWell]（iOS 27 UIColorWell：
///   彩虹色环 + 内圈色块，不带玻璃底座；用户 2026-12-16「液态玻璃新组件都用」）。
///   只做指示：点按与读屏都交给所在的行（行的 onTap 打开取色器、行标题即读屏
///   名），色环本身不进焦点链、不单独朗读、不接指针——库的色环即使没给
///   onPressed 也挂着一个不透明的点按识别器（onTapCancel 恒非空），会在手势竞技场
///   里吃掉行的点按，所以整个包进 [IgnorePointer]。
class FushiColorWell extends StatelessWidget {
  const FushiColorWell({
    required this.color,
    super.key,
    this.size = 24,
    this.shape = FushiColorSwatchShape.dot,
    this.borderColor,
  });

  final Color color;

  /// MD3 色样边长；Apple 色环是库的 iOS 27 定值（28pt）。
  final double size;

  /// MD3 色样形状（Apple 恒为圆形色环）。
  final FushiColorSwatchShape shape;

  /// MD3 色样描边色。
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    if (!isGlassDesign(context)) {
      return FushiColorSwatch(
        color: color,
        size: size,
        shape: shape,
        borderColor: borderColor,
      );
    }
    return IgnorePointer(
      child: ExcludeSemantics(
        child: ExcludeFocus(
          child: GlassColorWell(
            color: color,
            showGlassPlatter: false,
            enableHaptics: false,
          ),
        ),
      ),
    );
  }
}

/// Apple 选中环的线宽与环内间隙（iOS 颜色选择器 / UIColorWell 的选中态）。
const double _kAppleSwatchRingWidth = 2;
const double _kAppleSwatchRingGap = 2;

extension on FushiColorSwatch {
  /// Apple（iOS 26 颜色选择器）：色点本体 + 0.5pt 发丝描边（白 / 浅色色点在
  /// 浅底上也看得见轮廓）；选中时外圈一道 2pt 强调色环、环与色块之间 2pt
  /// 间隙——色块向内收、外框尺寸不变，不画对勾。dot = 圆、block = 圆角块。
  /// 按下反馈是整块变淡（见 [_buildSwatchInteractive] 的 Apple 分支）。
  Widget _buildApple(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final bool isDot = shape == FushiColorSwatchShape.dot;
    final double resolvedWidth = width ?? size;
    final double resolvedHeight = height ?? size;
    final double outerRadius = isDot ? resolvedHeight / 2 : 10;
    const double inset = _kAppleSwatchRingWidth + _kAppleSwatchRingGap;
    final double innerRadius = isDot
        ? resolvedHeight / 2
        : math.max(0, outerRadius - inset);
    final Duration duration = fushiMotionDuration(context, FushiMotion.short);
    final Widget swatch = SizedBox(
      width: resolvedWidth,
      height: resolvedHeight,
      child: AnimatedContainer(
        duration: duration,
        curve: FushiMotion.standard,
        padding: EdgeInsets.all(selected ? inset : 0),
        decoration: BoxDecoration(
          shape: isDot ? BoxShape.circle : BoxShape.rectangle,
          borderRadius: isDot ? null : BorderRadius.circular(outerRadius),
          border: Border.all(
            color: selected ? apple.accent : Colors.transparent,
            width: _kAppleSwatchRingWidth,
          ),
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: color,
            shape: isDot ? BoxShape.circle : BoxShape.rectangle,
            borderRadius: isDot ? null : BorderRadius.circular(innerRadius),
            border: Border.all(
              color: borderColor ?? apple.separator,
              width: 0.5,
            ),
          ),
          child: overlay == null
              ? null
              : Center(
                  child: IconTheme.merge(
                    data: IconThemeData(
                      color: _swatchForegroundFor(color),
                      size: 20,
                    ),
                    child: overlay!,
                  ),
                ),
        ),
      ),
    );
    return _buildSwatchInteractive(
      context,
      visual: swatch,
      inkRadius: BorderRadius.circular(outerRadius),
      selected: selected,
      onTap: onTap,
      label: label,
      textColor: textColor,
    );
  }
}

/// Shared interactive wrapper for swatch widgets: InkWell ripple + a single
/// gamepad/keyboard focus stop + selection semantics + optional caption label.
///
/// [visual] is the bare painted swatch (it owns its own size/shape/border).
/// [inkRadius] clips the ripple. Factored out of [FushiColorSwatch] so
/// [FushiSchemeSwatch] inherits the EXACT focus-stop behaviour: under a
/// [FushiFocusRoot] the directional controller navigates ONLY between
/// registered FushiFocusTargets — a bare InkWell makes its own (unregistered)
/// Focus node, so gamepad/keyboard navigation skips the whole swatch row (the
/// theme picker was unreachable: "到不了主题的位置"). We register each swatch as a
/// single focus stop (A/Enter activates onTap), keeping the InkWell for
/// mouse/touch ripple but barring it from grabbing a competing focus node.
/// Off-root (mobile touch) the InkWell is unchanged.
Widget _buildSwatchInteractive(
  BuildContext context, {
  required Widget visual,
  required BorderRadius inkRadius,
  required bool selected,
  required VoidCallback? onTap,
  VoidCallback? onLongPress,
  String? label,
  Color? textColor,
}) {
  final Widget interactiveSwatch;
  if (onTap == null) {
    interactiveSwatch = visual;
  } else {
    final bool underFocusRoot =
        FushiFocusRoot.maybeControllerOf(context) != null;
    // Apple：[CupertinoButton] 按下整块变淡，无 InkWell 水波。它总带一个焦点节点，
    // 有焦点根时排除掉（停靠点是外层的 FushiActivatableFocusTarget）。
    final Widget inkSwatch = isGlassDesign(context)
        ? ExcludeFocus(
            excluding: underFocusRoot,
            child: CupertinoButton(
              padding: EdgeInsets.zero,
              minimumSize: Size.zero,
              borderRadius: inkRadius,
              focusColor: appleColorsOf(context).accent,
              mouseCursor: SystemMouseCursors.click,
              onPressed: onTap,
              onLongPress: onLongPress,
              child: visual,
            ),
          )
        : Material(
            color: Colors.transparent,
            borderRadius: inkRadius,
            child: InkWell(
              borderRadius: inkRadius,
              onTap: onTap,
              // TODO-928: 长按是鼠标/触摸语义；手柄/焦点路径走下面的
              // FushiActivatableFocusTarget（只有 onTap），长按在那里不生效，符合现状无障碍。
              onLongPress: onLongPress,
              canRequestFocus: !underFocusRoot,
              child: visual,
            ),
          );
    interactiveSwatch = underFocusRoot
        ? FushiActivatableFocusTarget(
            focusIdPrefix: 'color-swatch',
            onTap: onTap,
            child: inkSwatch,
          )
        : inkSwatch;
  }
  final Widget semanticSwatch = Semantics(
    button: onTap != null,
    selected: selected,
    child: interactiveSwatch,
  );
  if (label == null) return semanticSwatch;
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  return Column(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      semanticSwatch,
      SizedBox(height: tokens.spacing.gap / 2),
      Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: tokens.type.metadata.copyWith(
          color: textColor ?? tokens.surfaces.onSurface,
        ),
      ),
    ],
  );
}

/// Registers [child] as a single gamepad/keyboard focus stop whose A/Enter
/// ([ActivateIntent]) fires [onTap]. The [Actions] sits ABOVE the
/// [FushiFocusTarget] on purpose: the gamepad A path dispatches the intent at
/// the focused node's context (gamepad_service `_dispatchButton`), which finds
/// an Actions handler only by walking UP — so a handler placed *inside*
/// FushiFocusTarget (as [FushiFocusable] does) would never fire. Use this for
/// a discrete tap target whose own visual (e.g. an InkWell with
/// `canRequestFocus: false`) must stay mouse/touch-tappable without grabbing a
/// competing, unregistered focus node. Only meaningful under a [FushiFocusRoot].
class FushiActivatableFocusTarget extends StatefulWidget {
  const FushiActivatableFocusTarget({
    required this.onTap,
    required this.child,
    super.key,
    this.focusIdPrefix = 'tap-stop',
  });

  final VoidCallback onTap;
  final Widget child;
  final String focusIdPrefix;

  @override
  State<FushiActivatableFocusTarget> createState() =>
      _FushiActivatableFocusTargetState();
}

class _FushiActivatableFocusTargetState
    extends State<FushiActivatableFocusTarget> {
  late final FushiFocusId _focusId = FushiFocusId(
    '${widget.focusIdPrefix}-${identityHashCode(this)}',
  );

  @override
  Widget build(BuildContext context) {
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: FushiFocusTarget(id: _focusId, child: widget.child),
    );
  }
}

Color _swatchForegroundFor(Color background) {
  return ThemeData.estimateBrightnessForColor(background) == Brightness.dark
      ? Colors.white
      : Colors.black;
}

/// The four colours a [FushiSchemeSwatch] previews for a generated
/// [ColorScheme], in the order the swatch paints them:
/// `[text, background, button, menu]` =
/// `[onSurface, surface, primary, surfaceContainerHigh]`.
///
/// This answers "what does this theme actually look like?" the way a user
/// reads a UI: the **text colour** sitting on the **page background** (top-left
/// triangle, shown as a 「文」glyph) and the **button/accent colour** dropped on
/// a **popup-menu surface** (bottom-right triangle, shown as a dot). Surface vs
/// surfaceContainerHigh also keeps light/dark presets that share one seed
/// distinct (their backgrounds differ), and makes the three dark presets
/// readable apart at a glance instead of three near-identical dark circles.
List<Color> fushiSchemeSwatchColors(ColorScheme scheme) => <Color>[
  scheme.onSurface,
  scheme.surface,
  scheme.primary,
  scheme.surfaceContainerHigh,
];

/// A rounded-square swatch split on the diagonal to preview the four real
/// generated scheme colours instead of a single seed colour. The top-left
/// triangle paints the **page background** with the **text colour** as a 「文」
/// glyph (text-on-background contrast); the bottom-right triangle paints the
/// **popup-menu surface** with the **button/accent colour** as a dot
/// (button-on-menu). Used by the theme picker so each swatch accurately
/// predicts the applied theme; a single-colour seed swatch could not (e.g.
/// light/dark presets share one seed, the three dark presets look identical).
/// Single-colour swatches (tag colour, custom-colour preview) keep using
/// [FushiColorSwatch].
class FushiSchemeSwatch extends StatelessWidget {
  const FushiSchemeSwatch({
    required this.colors,
    super.key,
    this.size = 48,
    this.selected = false,
    this.onTap,
    this.onLongPress,
    this.overlay,
    this.borderColor,
  }) : assert(colors.length == 4, 'scheme swatch needs exactly 4 colours');

  /// `[text, background, button, menu]` — see [fushiSchemeSwatchColors].
  final List<Color> colors;
  final double size;
  final bool selected;
  final VoidCallback? onTap;

  /// TODO-928: 长按动作（鼠标/触摸语义）。自定义 swatch 用它「长按进编辑页」，
  /// 而单击统一为「切换主题」。手柄/焦点路径无长按（见 [_buildSwatchInteractive]），
  /// 故焦点用户的编辑入口另由可达的「编辑」图标按钮提供，不靠此回调。
  final VoidCallback? onLongPress;

  /// Centred badge icon for non-preset swatches (system = auto, custom = palette).
  final Widget? overlay;
  // TODO-1320: 主题卡片一律不带 caption 文字（无 label/textColor）——系统/预设/自定义
  // 所有 swatch 统一只显示完整对角预览、无底部多余文字。带文字标签的单色 swatch 仍走
  // FushiColorSwatch（它保留 label/textColor）。
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Color textRole = colors[0];
    final Color backgroundRole = colors[1];
    final Color buttonRole = colors[2];
    final Color menuRole = colors[3];
    // 选中强调色：Apple 设计系统走 Apple 强调色，MD3 走 primary。
    final Color accent = isGlassDesign(context)
        ? appleColorsOf(context).accent
        : cs.primary;
    final Color onAccent = appleOnAccent(accent);
    final double radius = size * 0.24;
    // 微缩界面预览（用户 2026-10-04：主题图标重新设计）：页面底 + 顶栏（菜单面）
    // + 两条文字线（文字色）+ 强调色胶囊按钮，一眼看出「这套主题长什么样」，
    // 取代旧的对角分色 + 「文」字。色板之外隔 2px 留缝再套选中环（macOS 外观
    // 缩略图式），选中徽标在右上角；系统 / 自定义的提示图标在右下角。
    final Widget preview = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.square(size),
          painter: SchemeMiniUiPainter(
            textColor: textRole,
            backgroundColor: backgroundRole,
            buttonColor: buttonRole,
            barColor: menuRole,
          ),
        ),
      ),
    );
    Widget cornerBadge(Widget icon, Color bg, Color fg, double d) => Container(
      width: d,
      height: d,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        shape: BoxShape.circle,
        border: Border.all(color: backgroundRole, width: 1.5),
      ),
      child: IconTheme.merge(
        data: IconThemeData(color: fg, size: d * 0.62),
        child: icon,
      ),
    );
    const double ring = 2;
    const double gap = 2;
    final Widget visual = SizedBox(
      width: size + 2 * (ring + gap),
      height: size + 2 * (ring + gap),
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          Positioned.fill(
            child: AnimatedContainer(
              duration: fushiMotionDuration(context, fushiMd3StateDuration),
              curve: fushiMd3StateCurve,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius + ring + gap),
                border: Border.all(
                  color: selected ? accent : Colors.transparent,
                  width: ring,
                ),
              ),
            ),
          ),
          Positioned(
            left: ring + gap,
            top: ring + gap,
            width: size,
            height: size,
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                border: Border.all(
                  color:
                      borderColor ?? cs.outlineVariant.withValues(alpha: 0.6),
                  width: 0.5,
                ),
              ),
              child: preview,
            ),
          ),
          if (overlay != null)
            Positioned(
              right: ring + gap + size * 0.06,
              bottom: ring + gap + size * 0.06,
              child: cornerBadge(
                overlay!,
                menuRole,
                _swatchForegroundFor(menuRole),
                size * 0.34,
              ),
            ),
          if (selected)
            Positioned(
              right: 0,
              top: 0,
              child: cornerBadge(
                const FushiIcon(FushiIcons.check),
                accent,
                onAccent,
                size * 0.36,
              ),
            ),
        ],
      ),
    );
    return _buildSwatchInteractive(
      context,
      visual: visual,
      inkRadius: BorderRadius.circular(radius + ring + gap),
      selected: selected,
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}

/// Paints the diagonal scheme preview: the canvas is split corner-to-corner
/// (top-right -> bottom-left) into a top-left triangle filled with
/// [backgroundColor] (carrying a [textColor] 「文」 glyph) and a bottom-right
/// triangle filled with [menuColor] (carrying a [buttonColor] dot). This mirrors
/// how a user reads a theme: text on the page vs a button on a popup menu.
@visibleForTesting
class SchemeDiagonalPainter extends CustomPainter {
  const SchemeDiagonalPainter({
    required this.textColor,
    required this.backgroundColor,
    required this.buttonColor,
    required this.menuColor,
    required this.showGlyph,
    required this.textDirection,
  });

  final Color textColor;
  final Color backgroundColor;
  final Color buttonColor;
  final Color menuColor;
  final bool showGlyph;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()..style = PaintingStyle.fill;
    // Top-left triangle = page background (the card decoration already fills it,
    // but paint it explicitly so the painter is self-contained / testable).
    paint.color = backgroundColor;
    final Path topLeft = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(topLeft, paint);
    // Bottom-right triangle = popup-menu surface.
    paint.color = menuColor;
    final Path bottomRight = Path()
      ..moveTo(size.width, 0)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(bottomRight, paint);

    // Button/accent dot in the bottom-right triangle's centroid.
    final double dotRadius = size.shortestSide * 0.13;
    final Offset dotCenter = Offset(size.width * 0.68, size.height * 0.68);
    paint.color = buttonColor;
    canvas.drawCircle(dotCenter, dotRadius, paint);

    if (!showGlyph) return;
    // 「文」 glyph in the top-left triangle, in the text role, to show the real
    // text-on-background contrast of this theme.
    final TextPainter tp = TextPainter(
      text: TextSpan(
        text: '文',
        style: TextStyle(
          color: textColor,
          fontSize: size.shortestSide * 0.34,
          height: 1,
        ),
      ),
      textDirection: textDirection,
    )..layout();
    tp.paint(
      canvas,
      Offset(
        size.width * 0.30 - tp.width / 2,
        size.height * 0.30 - tp.height / 2,
      ),
    );
  }

  @override
  bool shouldRepaint(SchemeDiagonalPainter oldDelegate) =>
      oldDelegate.textColor != textColor ||
      oldDelegate.backgroundColor != backgroundColor ||
      oldDelegate.buttonColor != buttonColor ||
      oldDelegate.menuColor != menuColor ||
      oldDelegate.showGlyph != showGlyph ||
      oldDelegate.textDirection != textDirection;
}

class FushiPreviewSwitch extends StatelessWidget {
  const FushiPreviewSwitch({
    required this.trackColor,
    required this.thumbColor,
    super.key,
  });

  final Color trackColor;
  final Color thumbColor;

  @override
  Widget build(BuildContext context) {
    if (isGlassDesign(context)) {
      // 纯预览：与设置页 Apple 开关同一枚 [FushiAppleSwitch]，恒为开；
      // onChanged 为 null = 纯展示（不吃手势、不进焦点遍历）。
      return FushiAppleSwitch(
        value: true,
        onChanged: null,
        activeTrackColor: trackColor,
        activeThumbColor: thumbColor,
      );
    }
    return Switch(
      value: true,
      onChanged: null,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      thumbColor: WidgetStatePropertyAll<Color>(thumbColor),
      trackColor: WidgetStatePropertyAll<Color>(trackColor),
    );
  }
}

/// [FushiSchemeSwatch] 的微缩界面：页面底色上一条顶栏、两条文字线与一枚
/// 强调色胶囊按钮，比例随色板尺寸缩放。
@visibleForTesting
class SchemeMiniUiPainter extends CustomPainter {
  const SchemeMiniUiPainter({
    required this.textColor,
    required this.backgroundColor,
    required this.buttonColor,
    required this.barColor,
  });

  final Color textColor;
  final Color backgroundColor;
  final Color buttonColor;
  final Color barColor;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final Paint paint = Paint()..isAntiAlias = true;
    canvas.drawRect(Offset.zero & size, paint..color = backgroundColor);
    // 顶栏：菜单 / 卡片面色，带一枚强调色小圆点（导航选中的暗示）。
    canvas.drawRect(Rect.fromLTWH(0, 0, w, h * 0.24), paint..color = barColor);
    canvas.drawCircle(
      Offset(w * 0.16, h * 0.12),
      h * 0.045,
      paint..color = buttonColor,
    );
    RRect line(double top, double width, double height) =>
        RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.12, top, w * width, height),
          Radius.circular(height / 2),
        );
    canvas.drawRRect(
      line(h * 0.36, 0.62, h * 0.075),
      paint..color = textColor.withValues(alpha: 0.9),
    );
    canvas.drawRRect(
      line(h * 0.50, 0.44, h * 0.06),
      paint..color = textColor.withValues(alpha: 0.42),
    );
    // 强调色胶囊按钮。
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.12, h * 0.68, w * 0.42, h * 0.16),
        Radius.circular(h * 0.08),
      ),
      paint..color = buttonColor,
    );
  }

  @override
  bool shouldRepaint(SchemeMiniUiPainter old) =>
      old.textColor != textColor ||
      old.backgroundColor != backgroundColor ||
      old.buttonColor != buttonColor ||
      old.barColor != barColor;
}
