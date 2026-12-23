import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:fushi/src/utils/components/fushi_elastic_press.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_segment_widths.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

// Material 3 Expressive（Google 2025-05，Android 16）的按钮动效：Flutter 3.44
// 核心库还没有 Expressive 组件，这里自己实现三样共享件——
//
// - [FushiButtonMorph]：选中形变 + 按压回弹。保留 Material 按钮本体（行为 / 焦点 /
//   语义不变），`style.shape` 随选中弹簧在胶囊与方圆角之间插值；按下不收圆角，整体
//   鼓起再弹回（[FushiElasticPress]，用户 2026-12-23：参考 prism_ui）。
// - [FushiConnectedButtonGroup]：连接式按钮组（MD3 的 SegmentedButton）。段间
//   2px 缝、外端全圆角、内侧小圆角，选中段弹成全胶囊，按下的段变宽、邻段让出。
// - [FushiButtonGroup]：标准按钮组。一排按钮，放不下时按固有宽等比收窄。
//
// 弹簧取 M3 Expressive 的 motion scheme（官方 [Springs] 的 expressive 一族，
// material_ui 1.11 起）：按压用 spatial fast（刚度 800、阻尼比 0.6），选中
// 形变用 spatial default（刚度 380、阻尼比 0.8）。2026-10-05 前这里写的是
// 0.9 / 1400 与 0.9 / 700——那是 M3 **standard** motion scheme 的数值，不是
// Expressive。墨水屏与系统「减少动画」下不做任何形变（保持原有胶囊），见
// [fushiMotionEnabled]。

/// M3 Expressive「fast spatial」弹簧：按压形变 / 宽度挤压（官方 token）。
const SpringDescription fushiExpressiveFastSpatial =
    Springs.expressiveFastSpatial;

/// M3 Expressive「default spatial」弹簧：选中态形变（比按压慢半拍，官方 token）。
const SpringDescription fushiExpressiveDefaultSpatial =
    Springs.expressiveDefaultSpatial;

/// 一个由弹簧驱动的标量（0 = 静止，1 = 目标态）。重定向时带着当前速度续上，
/// 快速连点不会「跳帧回零」——这是弹簧比定时曲线更顺的原因。
class FushiSpring {
  FushiSpring({
    required TickerProvider vsync,
    double initial = 0,
    SpringDescription? spring,
  }) : _controller = AnimationController.unbounded(
         vsync: vsync,
         value: initial,
       ),
       _target = initial,
       _spring = spring ?? fushiExpressiveFastSpatial;

  final AnimationController _controller;
  final SpringDescription _spring;
  double _target;

  Animation<double> get animation => _controller;
  double get value => _controller.value;
  double get target => _target;

  void animateTo(double target, {required bool animate}) {
    if (target == _target && (animate || _controller.value == target)) return;
    _target = target;
    if (!animate) {
      _controller.value = target;
      return;
    }
    // snapToEnd：模拟按容差（1e-3）判定结束时把值吸到目标上。不吸附的话控制器
    // 停在离目标约千分之一处，位移 / 尺寸永久带亚像素残差（浮动工具条收起后
    // 底边仍探进叠放区、展开后不贴顶，BUG-3056）。与
    // `FushiSpringSpec.simulation` 同口径。
    _controller.animateWith(
      SpringSimulation(
        _spring,
        _controller.value,
        target,
        _controller.velocity,
        snapToEnd: true,
      ),
    );
  }

  void dispose() => _controller.dispose();
}

/// M3E 图标按钮各尺寸档的方形圆角（与官方 M3E [IconButton] 默认样式同表）。
double fushiExpressiveIconButtonRadius(ButtonSizeVariant size) =>
    switch (size) {
      ButtonSizeVariant.xSmall || ButtonSizeVariant.small => 12,
      ButtonSizeVariant.medium => 16,
      ButtonSizeVariant.large || ButtonSizeVariant.xLarge => 28,
    };

/// 标准图标按钮选中态的浅色底（用户 2026-10-23 拍板保留）：官方 M3E 标准
/// toggle 选中只把图标染 primary、不加容器，选中与否不好认；这里在官方按钮上
/// 只给**选中态**叠 secondaryContainer 底 + onSecondaryContainer 图标与 state
/// layer，其余状态解析为 null、交回官方默认。[foreground] 为 false 时（调用方
/// 显式给了图标色）不覆盖前景。
ButtonStyle fushiSelectedTonalIconButtonStyle(
  ColorScheme cs, {
  bool foreground = true,
}) {
  bool on(Set<WidgetState> states) =>
      states.contains(WidgetState.selected) &&
      !states.contains(WidgetState.disabled);
  return ButtonStyle(
    backgroundColor: WidgetStateProperty.resolveWith<Color?>(
      (Set<WidgetState> states) => on(states) ? cs.secondaryContainer : null,
    ),
    foregroundColor: foreground
        ? WidgetStateProperty.resolveWith<Color?>(
            (Set<WidgetState> states) =>
                on(states) ? cs.onSecondaryContainer : null,
          )
        : null,
    overlayColor: WidgetStateProperty.resolveWith<Color?>((
      Set<WidgetState> states,
    ) {
      if (!on(states)) return null;
      if (states.contains(WidgetState.pressed) ||
          states.contains(WidgetState.focused)) {
        return cs.onSecondaryContainer.withValues(alpha: 0.10);
      }
      if (states.contains(WidgetState.hovered)) {
        return cs.onSecondaryContainer.withValues(alpha: 0.08);
      }
      return null;
    }),
  );
}

/// 在官方 M3E [IconButton] 上补齐选中形变的弹簧。
///
/// 官方 M3E IconButton 只给出各状态的目标形状（round：静止胶囊、选中方圆角；
/// square 反之），状态之间是 200 ms 定时补间，没有 M3E 的 spatial 弹簧。这里用
/// [FushiSpring] 在**官方同一组目标形状**之间插值，结果作为固定 shape 交回官方按钮
/// （animationDuration 归零，盖掉官方补间）。官方自带弹簧后删掉这层。按下不收圆角：
/// 按压反馈是按钮整体鼓起（[FushiElasticPress]，由按钮组件自己包）。
///
/// 减少动画 / 墨水屏下 [builder] 收到的 springStyle 为 null：直接用官方状态形状。
class FushiIconButtonSpring extends StatefulWidget {
  const FushiIconButtonSpring({
    super.key,
    required this.size,
    required this.shapeVariant,
    required this.selected,
    required this.builder,
  });

  final ButtonSizeVariant size;
  final ButtonShapeVariant shapeVariant;
  final bool selected;
  final Widget Function(BuildContext context, ButtonStyle? springStyle) builder;

  @override
  State<FushiIconButtonSpring> createState() => _FushiIconButtonSpringState();
}

class _FushiIconButtonSpringState extends State<FushiIconButtonSpring>
    with TickerProviderStateMixin {
  /// 0 = 未选，1 = 选中（default spatial 弹簧）。
  late final FushiSpring _select = FushiSpring(
    vsync: this,
    initial: widget.selected ? 1 : 0,
    spring: fushiExpressiveDefaultSpatial,
  );

  @override
  void initState() {
    super.initState();
    // 懒建若首访落在 dispose，会在停用元素上 createTicker 而断言。
    _select;
  }

  @override
  void didUpdateWidget(FushiIconButtonSpring oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
      _select.animateTo(
        widget.selected ? 1 : 0,
        animate: fushiMotionEnabled(context),
      );
    }
  }

  @override
  void dispose() {
    _select.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!fushiMotionEnabled(context)) return widget.builder(context, null);
    final double radius = fushiExpressiveIconButtonRadius(widget.size);
    final bool round = widget.shapeVariant == ButtonShapeVariant.round;
    return AnimatedBuilder(
      animation: _select.animation,
      builder: (BuildContext context, Widget? _) {
        final double select = _select.value.clamp(0.0, 1.0);
        // 胶囊度：round 未选 = 胶囊、选中 = 方圆角；square 反之。
        final double pill = round ? 1 - select : select;
        return widget.builder(
          context,
          ButtonStyle(
            shape: WidgetStatePropertyAll<OutlinedBorder>(
              FushiMorphBorder(radius: radius, startPill: pill, endPill: pill),
            ),
            animationDuration: Duration.zero,
          ),
        );
      },
    );
  }
}

/// 可在「固定圆角」与「全胶囊」之间连续插值的按钮外形。[startPill] /
/// [endPill] 分别控制起始侧 / 末尾侧两个角（横排 = 左 / 右，按文字方向翻转；
/// 竖排 = 上 / 下）：0 = [radius]，1 = 短边的一半（胶囊）。按实际尺寸解析，
/// 所以不需要预先知道按钮高度。
class FushiMorphBorder extends OutlinedBorder {
  const FushiMorphBorder({
    super.side,
    required this.radius,
    this.startPill = 1,
    this.endPill = 1,
    this.axis = Axis.horizontal,
  });

  final double radius;
  final double startPill;
  final double endPill;
  final Axis axis;

  RoundedRectangleBorder _resolve(Rect rect, TextDirection? textDirection) {
    final double half = rect.shortestSide / 2;
    Radius cornerFor(double pill) {
      final double t = pill.clamp(0.0, 1.0);
      final double r = (radius + (half - radius) * t).clamp(0.0, half);
      return Radius.circular(r);
    }

    final Radius start = cornerFor(startPill);
    final Radius end = cornerFor(endPill);
    final BorderRadius borderRadius;
    if (axis == Axis.vertical) {
      borderRadius = BorderRadius.vertical(top: start, bottom: end);
    } else {
      final bool rtl = textDirection == TextDirection.rtl;
      borderRadius = BorderRadius.horizontal(
        left: rtl ? end : start,
        right: rtl ? start : end,
      );
    }
    return RoundedRectangleBorder(side: side, borderRadius: borderRadius);
  }

  @override
  EdgeInsetsGeometry get dimensions =>
      RoundedRectangleBorder(side: side).dimensions;

  @override
  ShapeBorder scale(double t) => FushiMorphBorder(
    side: side.scale(t),
    radius: radius * t,
    startPill: startPill,
    endPill: endPill,
    axis: axis,
  );

  @override
  FushiMorphBorder copyWith({BorderSide? side}) => FushiMorphBorder(
    side: side ?? this.side,
    radius: radius,
    startPill: startPill,
    endPill: endPill,
    axis: axis,
  );

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) {
    if (a is FushiMorphBorder && a.axis == axis) {
      return FushiMorphBorder(
        side: BorderSide.lerp(a.side, side, t),
        radius: lerpDouble(a.radius, radius, t)!,
        startPill: lerpDouble(a.startPill, startPill, t)!,
        endPill: lerpDouble(a.endPill, endPill, t)!,
        axis: axis,
      );
    }
    return super.lerpFrom(a, t);
  }

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) {
    if (b is FushiMorphBorder && b.axis == axis) {
      return FushiMorphBorder(
        side: BorderSide.lerp(side, b.side, t),
        radius: lerpDouble(radius, b.radius, t)!,
        startPill: lerpDouble(startPill, b.startPill, t)!,
        endPill: lerpDouble(endPill, b.endPill, t)!,
        axis: axis,
      );
    }
    return super.lerpTo(b, t);
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => _resolve(
    rect,
    textDirection,
  ).getInnerPath(rect, textDirection: textDirection);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => _resolve(
    rect,
    textDirection,
  ).getOuterPath(rect, textDirection: textDirection);

  @override
  void paintInterior(
    Canvas canvas,
    Rect rect,
    Paint paint, {
    TextDirection? textDirection,
  }) {
    _resolve(
      rect,
      textDirection,
    ).paintInterior(canvas, rect, paint, textDirection: textDirection);
  }

  @override
  bool get preferPaintInterior => true;

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    _resolve(
      rect,
      textDirection,
    ).paint(canvas, rect, textDirection: textDirection);
  }

  @override
  bool operator ==(Object other) =>
      other is FushiMorphBorder &&
      other.side == side &&
      other.radius == radius &&
      other.startPill == startPill &&
      other.endPill == endPill &&
      other.axis == axis;

  @override
  int get hashCode => Object.hash(side, radius, startPill, endPill, axis);
}

/// [FushiButtonMorph.builder] 的签名：拿到（可能已替换 shape 的）style，构造原
/// Material 按钮。
typedef FushiButtonMorphBuilder =
    Widget Function(BuildContext context, ButtonStyle? style);

/// 按钮的形变外壳：静止全胶囊、[selected]（方形档 / toggle 选中）弹成
/// [selectedRadius] 的方圆角；按下整体鼓起再弹回（[FushiElasticPress]）。
///
/// 调用方 style 显式给了 shape 的不变形（尊重调用方），按压照样鼓起；墨水屏 /
/// 减少动画下原样构造。Material 的 shape 隐式动画被置零，避免与弹簧叠加出拖影。
class FushiButtonMorph extends StatefulWidget {
  const FushiButtonMorph({
    super.key,
    required this.enabled,
    required this.style,
    required this.builder,
    this.selected = false,
    this.selectedRadius = 14,
  });

  final bool enabled;
  final ButtonStyle? style;
  final bool selected;
  final double selectedRadius;
  final FushiButtonMorphBuilder builder;

  @override
  State<FushiButtonMorph> createState() => _FushiButtonMorphState();
}

class _FushiButtonMorphState extends State<FushiButtonMorph>
    with TickerProviderStateMixin {
  late final FushiSpring _select = FushiSpring(
    vsync: this,
    initial: widget.selected ? 1 : 0,
    spring: fushiExpressiveDefaultSpatial,
  );

  @override
  void initState() {
    super.initState();
    // 即刻建好：懒初始化首访若落在 dispose（从没切过选中），会在已停用的元素上
    // createTicker，查 TickerMode 祖先直接断言（切设计系统时的连环红屏）。
    _select;
  }

  @override
  void didUpdateWidget(FushiButtonMorph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
      _select.animateTo(
        widget.selected ? 1 : 0,
        animate: fushiMotionEnabled(context),
      );
    }
  }

  @override
  void dispose() {
    _select.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool morph =
        fushiMotionEnabled(context) && widget.style?.shape == null;
    return FushiElasticPress(
      enabled: widget.enabled,
      child: !morph
          ? widget.builder(context, widget.style)
          : AnimatedBuilder(
              animation: _select.animation,
              builder: (BuildContext context, Widget? _) {
                final double pill = 1 - _select.value.clamp(0.0, 1.0);
                return widget.builder(
                  context,
                  (widget.style ?? const ButtonStyle()).copyWith(
                    shape: WidgetStatePropertyAll<OutlinedBorder>(
                      FushiMorphBorder(
                        radius: widget.selectedRadius,
                        startPill: pill,
                        endPill: pill,
                      ),
                    ),
                    animationDuration: Duration.zero,
                  ),
                );
              },
            ),
    );
  }
}

// ---------------------------------------------------------------------------
// 按钮排布：放得下按固有宽，放不下 / 撑满时按固有宽等比缩放。只给标准按钮组用；
// 分段（连接式按钮组）的段宽走 [FushiSegmentRow] / [fushiSegmentWidths]，不在这里
// 另写一份等宽逻辑（BUG-4205）。
// ---------------------------------------------------------------------------

class _FushiButtonRowParentData extends ContainerBoxParentData<RenderBox> {}

class _FushiButtonRow extends MultiChildRenderObjectWidget {
  const _FushiButtonRow({
    required this.gap,
    required this.expand,
    required super.children,
  });

  final double gap;
  final bool expand;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFushiButtonRow(
        gap: gap,
        expand: expand,
        textDirection: Directionality.of(context),
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFushiButtonRow renderObject,
  ) {
    renderObject
      ..gap = gap
      ..expand = expand
      ..textDirection = Directionality.of(context);
  }
}

class _RenderFushiButtonRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FushiButtonRowParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FushiButtonRowParentData> {
  _RenderFushiButtonRow({
    required double gap,
    required bool expand,
    required TextDirection textDirection,
  }) : _gap = gap,
       _expand = expand,
       _textDirection = textDirection;

  double _gap;
  set gap(double value) {
    if (_gap == value) return;
    _gap = value;
    markNeedsLayout();
  }

  bool _expand;
  set expand(bool value) {
    if (_expand == value) return;
    _expand = value;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FushiButtonRowParentData) {
      child.parentData = _FushiButtonRowParentData();
    }
  }

  List<RenderBox> get _children {
    final List<RenderBox> result = <RenderBox>[];
    RenderBox? child = firstChild;
    while (child != null) {
      result.add(child);
      child = childAfter(child);
    }
    return result;
  }

  double _gaps(int n) => n > 1 ? _gap * (n - 1) : 0;

  double _intrinsicMain(double height, double Function(RenderBox) measure) {
    final List<RenderBox> children = _children;
    if (children.isEmpty) return 0;
    final double content = children
        .map(measure)
        .fold<double>(0, (double a, double b) => a + b);
    return content + _gaps(children.length);
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _intrinsicMain(height, (RenderBox c) => c.getMinIntrinsicWidth(height));

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _intrinsicMain(height, (RenderBox c) => c.getMaxIntrinsicWidth(height));

  double _intrinsicCross(double width, double Function(RenderBox, double) m) {
    final List<RenderBox> children = _children;
    if (children.isEmpty) return 0;
    final double each = width.isFinite
        ? math.max(0, (width - _gaps(children.length)) / children.length)
        : double.infinity;
    return children
        .map((RenderBox c) => m(c, each))
        .fold<double>(0, (double a, double b) => math.max(a, b));
  }

  @override
  double computeMinIntrinsicHeight(double width) => _intrinsicCross(
    width,
    (RenderBox c, double w) => c.getMinIntrinsicHeight(w),
  );

  @override
  double computeMaxIntrinsicHeight(double width) => _intrinsicCross(
    width,
    (RenderBox c, double w) => c.getMaxIntrinsicHeight(w),
  );

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToHighestActualBaseline(baseline);

  /// 各子项的最终宽度：基准宽（各自的最大固有宽，受约束时按比例缩放 /
  /// 撑满）。按下不改宽：按压反馈是按钮自己鼓起，邻居纹丝不动。
  List<double> _widths(BoxConstraints constraints, List<RenderBox> children) {
    final int n = children.length;
    final double gaps = _gaps(n);
    final List<double> natural = children
        .map((RenderBox c) => c.getMaxIntrinsicWidth(double.infinity))
        .toList();
    List<double> base = List<double>.of(natural);
    final double content = base.fold<double>(0, (double a, double b) => a + b);
    double? targetContent;
    if (constraints.hasBoundedWidth &&
        (_expand || content + gaps > constraints.maxWidth)) {
      targetContent = math.max(0, constraints.maxWidth - gaps);
    } else if (content + gaps < constraints.minWidth) {
      targetContent = constraints.minWidth - gaps;
    }
    if (targetContent != null) {
      final double target = targetContent;
      base = content > 0
          ? base.map((double w) => w * target / content).toList()
          : List<double>.filled(n, target / n);
    }
    return base.map((double w) => math.max(0.0, w)).toList();
  }

  Size _layout(BoxConstraints constraints, {required bool dry}) {
    final List<RenderBox> children = _children;
    if (children.isEmpty) return constraints.smallest;
    final List<double> widths = _widths(constraints, children);
    final List<Size> sizes = <Size>[];
    for (int i = 0; i < children.length; i++) {
      final BoxConstraints cc = BoxConstraints(
        minWidth: widths[i],
        maxWidth: widths[i],
        maxHeight: constraints.maxHeight,
      );
      sizes.add(
        dry ? children[i].getDryLayout(cc) : _layoutChild(children[i], cc),
      );
    }
    double height = sizes.fold<double>(
      0,
      (double a, Size s) => math.max(a, s.height),
    );
    height = math.max(height, constraints.minHeight);
    final double width =
        widths.fold<double>(0, (double a, double b) => a + b) +
        _gaps(children.length);
    final Size size = constraints.constrain(Size(width, height));
    if (!dry) {
      double x = 0;
      final bool rtl = _textDirection == TextDirection.rtl;
      for (int i = 0; i < children.length; i++) {
        final _FushiButtonRowParentData data =
            children[i].parentData! as _FushiButtonRowParentData;
        final double dx = rtl ? size.width - x - sizes[i].width : x;
        data.offset = Offset(dx, (size.height - sizes[i].height) / 2);
        x += sizes[i].width + _gap;
      }
    }
    return size;
  }

  Size _layoutChild(RenderBox child, BoxConstraints constraints) {
    child.layout(constraints, parentUsesSize: true);
    return child.size;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _layout(constraints, dry: true);

  @override
  void performLayout() {
    size = _layout(constraints, dry: false);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}

// ---------------------------------------------------------------------------
// 连接式按钮组（MD3 的 SegmentedButton）
// ---------------------------------------------------------------------------

/// 内侧相邻角的圆角（M3 Expressive 连接式按钮组 40dp 档：8）。
const double _kConnectedInnerRadius = 8;

/// 段与段之间的缝。
const double _kConnectedGap = 2;

/// 前置图标 / 对勾与文字的间距。
const double _kConnectedIconGap = 8;

/// 带对勾时段左右的水平内边距（两侧各再预留一个对勾槽，见
/// [_ConnectedSegmentContent]）。
const double _kConnectedCheckPadding = 4;

/// M3 Expressive 连接式按钮组：[SegmentedButton] 的同参替身（多选 /
/// emptySelectionAllowed / 键盘焦点 / 语义 / tooltip 语义一致），每段是一个
/// 真 [TextButton]。
///
/// 形态：段间 2px 缝；组外侧两端全圆角，内侧相邻角 8；**选中段弹成全胶囊**
/// （default spatial 弹簧）并填 primary + onPrimary + 对勾（M3 Expressive
/// 连接式组用的是 filled toggle：选中 primary；secondaryContainer 与未选的
/// 底同为浅色，两段读成两颗互不相干的淡色胶囊），未选
/// surfaceContainerHighest + onSurface；高 40（紧凑密度 32）。段宽由
/// [FushiSegmentRow]（[fushiSegmentWidths]）分配：放得下时各段等宽，宽度按
/// 「最宽标签 + 两侧对勾槽」预留，对勾在文字左侧的槽里淡入，**文字在按压与
/// 选中切换前后都原地不动**（用户 2026-10-06：字体库「日文 / 中文 / 西文」点完
/// 文字左右跳）；放不下时按内容分宽 → 收对勾槽 → 只压最宽段折行，不再整体等比
/// 缩窄把最长段先截断（反馈 GaI5uPQEbF / BUG-4205）。连接式组不做标准按钮组那种
/// 按下变宽：文字居中，按下的段一变宽，它和邻段的文字中心都跟着挪；按压反馈只靠
/// 状态层。调用方 style 的颜色 / 字体 / 内边距 / 密度照用，shape 与 side 由组决定
/// （与 SegmentedButton 一样不下发到段；墨水屏下组给每段补 outline 描边）。
/// 墨水屏也走本组（主题 segmentedButtonTheme 的反色填充照用），不再退回原生
/// [SegmentedButton] 的等宽段。
class FushiConnectedButtonGroup<T> extends StatefulWidget {
  const FushiConnectedButtonGroup({
    super.key,
    required this.segments,
    required this.selected,
    this.onSelectionChanged,
    this.multiSelectionEnabled = false,
    this.emptySelectionAllowed = false,
    this.expandedInsets,
    this.style,
    this.showSelectedIcon = true,
    this.selectedIcon,
    this.direction = Axis.horizontal,
    this.notifyReselect = false,
  });

  final List<ButtonSegment<T>> segments;
  final Set<T> selected;
  final void Function(Set<T>)? onSelectionChanged;
  final bool multiSelectionEnabled;
  final bool emptySelectionAllowed;

  /// true = 单选下点已选中的那一段也照常回调 [onSelectionChanged]（集合不变，
  /// 仍是那一段）：宿主的选中值只是视觉锚点、不是当前所在视图时用（库页壳停在
  /// 导入页时高亮「我的」组，BUG-4706）。默认 false，与 [SegmentedButton] 同语义：
  /// 点已选段不回调。多选 / 允许空选下不生效（点已选段有自己的切换语义）。
  final bool notifyReselect;
  final EdgeInsets? expandedInsets;
  final ButtonStyle? style;
  final bool showSelectedIcon;
  final Widget? selectedIcon;
  final Axis direction;

  @override
  State<FushiConnectedButtonGroup<T>> createState() =>
      _FushiConnectedButtonGroupState<T>();
}

class _FushiConnectedButtonGroupState<T>
    extends State<FushiConnectedButtonGroup<T>>
    with TickerProviderStateMixin {
  final List<FushiSpring> _select = <FushiSpring>[];
  final List<WidgetStatesController> _controllers = <WidgetStatesController>[];

  @override
  void initState() {
    super.initState();
    _syncSegments();
  }

  @override
  void didUpdateWidget(FushiConnectedButtonGroup<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncSegments();
    final bool motion = fushiMotionEnabled(context);
    for (int i = 0; i < widget.segments.length; i++) {
      final bool selected = widget.selected.contains(widget.segments[i].value);
      _select[i].animateTo(selected ? 1 : 0, animate: motion);
    }
  }

  /// 每段一组弹簧 / 状态控制器，按下标对齐（段数变化时增删尾部）。
  void _syncSegments() {
    final int n = widget.segments.length;
    while (_select.length < n) {
      final int i = _select.length;
      final bool selected = widget.selected.contains(widget.segments[i].value);
      _select.add(
        FushiSpring(
          vsync: this,
          initial: selected ? 1 : 0,
          spring: fushiExpressiveDefaultSpatial,
        ),
      );
      _controllers.add(WidgetStatesController());
    }
    while (_select.length > n) {
      _select.removeLast().dispose();
      _controllers.removeLast().dispose();
    }
  }

  @override
  void dispose() {
    for (final FushiSpring s in _select) {
      s.dispose();
    }
    for (final WidgetStatesController c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  /// 与 [SegmentedButtonState] 的按下逻辑同语义。
  void _handlePressed(T segmentValue) {
    final void Function(Set<T>)? notify = widget.onSelectionChanged;
    if (notify == null) return;
    final Set<T> current = widget.selected;
    final bool onlySelectedSegment =
        current.length == 1 && current.contains(segmentValue);
    if (widget.notifyReselect &&
        onlySelectedSegment &&
        !widget.multiSelectionEnabled &&
        !widget.emptySelectionAllowed) {
      notify(<T>{segmentValue});
      return;
    }
    final bool validChange =
        widget.emptySelectionAllowed || !onlySelectedSegment;
    if (!validChange) return;
    final bool toggle =
        widget.multiSelectionEnabled ||
        (widget.emptySelectionAllowed && onlySelectedSegment);
    final Set<T> pressed = <T>{segmentValue};
    final Set<T> updated = toggle
        ? (current.contains(segmentValue)
              ? current.difference(pressed)
              : current.union(pressed))
        : pressed;
    if (setEquals(updated, current)) return;
    notify(updated);
  }

  /// SegmentedButton 同款：只把段级字段下发到每段（shape / side 由组决定）。
  static ButtonStyle _segmentStyleFor(ButtonStyle? style) => ButtonStyle(
    textStyle: style?.textStyle,
    backgroundColor: style?.backgroundColor,
    foregroundColor: style?.foregroundColor,
    overlayColor: style?.overlayColor,
    surfaceTintColor: style?.surfaceTintColor,
    elevation: style?.elevation,
    padding: style?.padding,
    iconColor: style?.iconColor,
    iconSize: style?.iconSize,
    mouseCursor: style?.mouseCursor,
    visualDensity: style?.visualDensity,
    tapTargetSize: style?.tapTargetSize,
    animationDuration: style?.animationDuration,
    enableFeedback: style?.enableFeedback,
    alignment: style?.alignment,
    splashFactory: style?.splashFactory,
  );

  /// Expressive 段默认值：未选 onSurface、选中 onPrimary，
  /// 状态层取同色 8% / 10%。背景色由选中进度插值，见 build。
  static ButtonStyle _defaults(ThemeData theme) {
    final ColorScheme cs = theme.colorScheme;
    Color fg(Set<WidgetState> states) {
      if (states.contains(WidgetState.disabled)) {
        return cs.onSurface.withValues(alpha: 0.38);
      }
      return states.contains(WidgetState.selected)
          ? cs.onPrimary
          : cs.onSurface;
    }

    return ButtonStyle(
      textStyle: WidgetStatePropertyAll<TextStyle?>(theme.textTheme.labelLarge),
      foregroundColor: WidgetStateProperty.resolveWith<Color?>(fg),
      iconColor: WidgetStateProperty.resolveWith<Color?>(fg),
      overlayColor: WidgetStateProperty.resolveWith<Color?>((
        Set<WidgetState> states,
      ) {
        final Color base = fg(states);
        if (states.contains(WidgetState.pressed)) {
          return base.withValues(alpha: 0.1);
        }
        if (states.contains(WidgetState.hovered)) {
          return base.withValues(alpha: 0.08);
        }
        if (states.contains(WidgetState.focused)) {
          return base.withValues(alpha: 0.1);
        }
        return null;
      }),
      surfaceTintColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
      elevation: const WidgetStatePropertyAll<double>(0),
      iconSize: const WidgetStatePropertyAll<double?>(18),
      padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
        EdgeInsets.symmetric(horizontal: 16),
      ),
      minimumSize: const WidgetStatePropertyAll<Size?>(Size(40, 40)),
      side: const WidgetStatePropertyAll<BorderSide?>(BorderSide.none),
      alignment: Alignment.center,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Apple 设计系统：直接画 iOS 26 液态玻璃分段控件（[FushiSegmentedButton]
    // 的玻璃分支 = GlassSegmentedControl），不出现 MD3 连接式按钮组。
    if (isGlassDesign(context)) {
      return FushiSegmentedButton<T>(
        segments: widget.segments,
        selected: widget.selected,
        onSelectionChanged: widget.onSelectionChanged,
        multiSelectionEnabled: widget.multiSelectionEnabled,
        emptySelectionAllowed: widget.emptySelectionAllowed,
        expandedInsets: widget.expandedInsets,
        style: widget.style,
        showSelectedIcon: widget.showSelectedIcon,
        selectedIcon: widget.selectedIcon,
        direction: widget.direction,
      );
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final SegmentedButtonThemeData segTheme = SegmentedButtonTheme.of(context);
    final ButtonStyle callerStyle = _segmentStyleFor(widget.style);
    final ButtonStyle themeStyle = _segmentStyleFor(
      segTheme.style,
    ).merge(_defaults(theme));
    final bool customBackground =
        callerStyle.backgroundColor != null ||
        segTheme.style?.backgroundColor != null;
    final bool customPadding =
        callerStyle.padding != null || segTheme.style?.padding != null;
    // 墨水屏：未选段的底色就是页面底色，段的边界只能靠描边（原生
    // SegmentedButton 的 outline 同理）。
    final BorderSide? einkSide =
        isEinkTheme(context) &&
            callerStyle.side == null &&
            segTheme.style?.side == null
        ? BorderSide(color: cs.outline)
        : null;
    final Widget? selectedIcon = widget.showSelectedIcon
        ? widget.selectedIcon ??
              segTheme.selectedIcon ??
              const Icon(FushiIcons.check)
        : null;
    // 对勾槽的宽：按钮实际图标尺寸（调用方 / 主题 style 的 iconSize，缺省 18）。
    final double iconExtent =
        callerStyle.iconSize?.resolve(const <WidgetState>{}) ??
        themeStyle.iconSize?.resolve(const <WidgetState>{}) ??
        18;
    final bool enabled = widget.onSelectionChanged != null;
    final int n = widget.segments.length;
    final bool horizontal = widget.direction == Axis.horizontal;

    Widget segmentFor(int i) {
      final ButtonSegment<T> segment = widget.segments[i];
      final bool isSelected = widget.selected.contains(segment.value);
      final WidgetStatesController controller = _controllers[i];
      controller.update(WidgetState.selected, isSelected);
      final Widget label =
          segment.label ?? segment.icon ?? const SizedBox.shrink();
      // 段自带的前置图标（有文字时才作前置；纯图标段的图标就是 label）。
      final Widget? leadingIcon = segment.label != null ? segment.icon : null;
      final bool segmentEnabled = enabled && segment.enabled;
      final Widget button = AnimatedBuilder(
        animation: _select[i].animation,
        builder: (BuildContext context, Widget? _) {
          final double s = _select[i].value;
          final Widget content = selectedIcon == null
              ? (leadingIcon == null
                    ? label
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: _kConnectedIconGap,
                        children: <Widget>[
                          leadingIcon,
                          Flexible(child: label),
                        ],
                      ))
              : _ConnectedSegmentContent(
                  progress: s,
                  iconExtent: iconExtent,
                  selectedIcon: selectedIcon,
                  leadingIcon: leadingIcon,
                  label: label,
                );
          ButtonStyle style = callerStyle.copyWith(
            shape: WidgetStatePropertyAll<OutlinedBorder>(
              FushiMorphBorder(
                radius: _kConnectedInnerRadius,
                startPill: i == 0 ? 1 : s,
                endPill: i == n - 1 ? 1 : s,
                axis: widget.direction,
              ),
            ),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            // 形状 / 底色都由弹簧逐帧给出，Material 的隐式补间会叠出拖影。
            animationDuration: Duration.zero,
          );
          if (einkSide != null) {
            style = style.copyWith(
              side: WidgetStatePropertyAll<BorderSide?>(einkSide),
            );
          }
          if (!customBackground) {
            style = style.copyWith(
              backgroundColor: WidgetStatePropertyAll<Color?>(
                segmentEnabled
                    ? Color.lerp(
                        cs.surfaceContainerHighest,
                        cs.primary,
                        s.clamp(0.0, 1.0),
                      )
                    : cs.onSurface.withValues(alpha: 0.12),
              ),
            );
          }
          if (!customPadding && leadingIcon != null) {
            // 前置图标段左右各 12（M3 带图标按钮是 12 / 16）。
            style = style.copyWith(
              padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
                EdgeInsets.symmetric(horizontal: 12),
              ),
            );
          } else if (!customPadding && selectedIcon != null) {
            // 对勾段两侧各已预留一个对勾槽（18 + 8），内边距收到 4，
            // 段宽与旧的「12 + 半槽」口径只差几像素。
            style = style.copyWith(
              padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
                EdgeInsets.symmetric(horizontal: _kConnectedCheckPadding),
              ),
            );
          }
          return TextButton(
            style: style,
            statesController: controller,
            onPressed: segmentEnabled
                ? () => _handlePressed(segment.value)
                : null,
            child: content,
          );
        },
      );
      final Widget withTooltip = segment.tooltip != null
          ? Tooltip(message: segment.tooltip, child: button)
          : button;
      return MergeSemantics(
        child: Semantics(
          selected: isSelected,
          inMutuallyExclusiveGroup: widget.multiSelectionEnabled ? null : true,
          child: withTooltip,
        ),
      );
    }

    final List<Widget> segments = <Widget>[
      for (int i = 0; i < n; i++) segmentFor(i),
    ];

    // 对勾段两侧各一个对勾槽，放不下时先收它（[_CheckSlotRow]），再压文字。
    final double checkSlots = 2 * (iconExtent + _kConnectedIconGap);
    Widget group;
    if (horizontal) {
      // 不挤压：段里文字居中，按下变宽会让文字跟着挪。
      group = FushiSegmentRow(
        extras: <double>[
          for (final ButtonSegment<T> s in widget.segments)
            // 与 segmentFor 同一判据：有对勾、且没有段自带的前置图标。
            selectedIcon != null && (s.label == null || s.icon == null)
                ? checkSlots
                : 0,
        ],
        extrasInIntrinsic: true,
        gap: _kConnectedGap,
        fill: widget.expandedInsets != null,
        children: segments,
      );
    } else {
      group = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: _kConnectedGap,
        children: segments,
      );
      if (widget.expandedInsets == null) group = IntrinsicWidth(child: group);
    }

    // 与 SegmentedButton 同口径的触控目标补白：padded 时把 40 高的组上下补到 48。
    final VisualDensity density =
        callerStyle.visualDensity ??
        segTheme.style?.visualDensity ??
        theme.visualDensity;
    final MaterialTapTargetSize tapTargetSize =
        callerStyle.tapTargetSize ??
        segTheme.style?.tapTargetSize ??
        theme.materialTapTargetSize;
    final double dy = density.baseSizeAdjustment.dy;
    final double tapPadding = switch (tapTargetSize) {
      MaterialTapTargetSize.shrinkWrap => 0.0,
      MaterialTapTargetSize.padded => math.max(
        0.0,
        kMinInteractiveDimension + dy - (40 + dy),
      ),
    };

    return TextButtonTheme(
      data: TextButtonThemeData(style: themeStyle),
      child: Padding(
        padding: widget.expandedInsets ?? EdgeInsets.zero,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: tapPadding / 2),
          child: group,
        ),
      ),
    );
  }
}

/// 连接式按钮组单段的内容：对勾槽 + 文字。
///
/// 宽度恒定不随选中变化——这是「切换选中时整组不跳宽」的关键：各段等宽取
/// 最宽段的固有宽，若对勾只出现在选中段，最宽者就随选中段而变（实测 2 段
/// 「已解锁 / 全部」选中前者 194.6、后者 166.4）。这里每段都按「对勾槽 +
/// 文字 + 对称空槽」占位：对勾只在左槽里随 [progress]（选中弹簧）淡入放大，
/// 文字恒在段正中，选中切换前后**一像素都不挪**（旧实现选中时槽展开、文字
/// 右移半个槽，用户看到的就是「点完文字左右跳」）。
///
/// 段自带前置图标（[leadingIcon]）时槽恒定满宽，对勾与该图标交叉淡入。
class _ConnectedSegmentContent extends StatelessWidget {
  const _ConnectedSegmentContent({
    required this.progress,
    required this.iconExtent,
    required this.selectedIcon,
    required this.leadingIcon,
    required this.label,
  });

  final double progress;
  final double iconExtent;
  final Widget selectedIcon;
  final Widget? leadingIcon;
  final Widget label;

  @override
  Widget build(BuildContext context) {
    final double p = progress.clamp(0.0, 1.0);
    final double slot = iconExtent + _kConnectedIconGap;
    Widget sized(Widget icon) => SizedBox(
      width: iconExtent,
      height: iconExtent,
      child: Center(child: icon),
    );
    final Widget? leading = leadingIcon;
    if (leading != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        spacing: _kConnectedIconGap,
        children: <Widget>[
          SizedBox(
            width: iconExtent,
            height: iconExtent,
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                // 透明的那枚不建（别让未选段树里多出一个对勾图标）。
                if (p < 1) Opacity(opacity: 1 - p, child: sized(leading)),
                if (p > 0) Opacity(opacity: p, child: sized(selectedIcon)),
              ],
            ),
          ),
          Flexible(child: label),
        ],
      );
    }
    return _CheckSlotRow(
      slot: slot,
      children: <Widget>[
        // 左槽：对勾贴文字一侧；未选时不建对勾（树里只有选中段带对勾图标）。
        SizedBox(
          width: slot,
          height: iconExtent,
          child: p <= 0
              ? null
              : Padding(
                  padding: const EdgeInsetsDirectional.only(
                    end: _kConnectedIconGap,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Opacity(
                      opacity: p,
                      child: Transform.scale(
                        scale: 0.6 + 0.4 * p,
                        child: sized(selectedIcon),
                      ),
                    ),
                  ),
                ),
        ),
        label,
        // 右侧对称空槽：让文字恒在段正中。
        SizedBox(width: slot, height: iconExtent),
      ],
    );
  }
}

/// 「对勾槽 + 文字 + 对称空槽」三段排布（[_ConnectedSegmentContent]）：宽度
/// 够时两槽满宽、文字居中；段被 [FushiSegmentRow] 压窄时**先对称收两槽**，
/// 文字保持单行自然宽，两槽收到 0 后才压文字（折行）。槽被收窄时左槽内容
/// （对勾）裁在槽内，不压到文字上。
///
/// 固有宽：最大 = 文字最大固有宽 + 2 × [slot]（放得下时与旧 Row 一致）；最小 =
/// 文字最小固有宽（槽可收掉）。
class _CheckSlotRow extends MultiChildRenderObjectWidget {
  const _CheckSlotRow({required this.slot, required super.children})
    : assert(children.length == 3);

  final double slot;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderCheckSlotRow(
    slot: slot,
    textDirection: Directionality.of(context),
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderCheckSlotRow renderObject,
  ) {
    renderObject
      ..slot = slot
      ..textDirection = Directionality.of(context);
  }
}

class _CheckSlotParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderCheckSlotRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _CheckSlotParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _CheckSlotParentData> {
  _RenderCheckSlotRow({
    required double slot,
    required TextDirection textDirection,
  }) : _slot = slot,
       _textDirection = textDirection;

  double _slot;
  set slot(double value) {
    if (value == _slot) return;
    _slot = value;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  final LayerHandle<ClipRectLayer> _clip = LayerHandle<ClipRectLayer>();

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _CheckSlotParentData) {
      child.parentData = _CheckSlotParentData();
    }
  }

  RenderBox get _lead => firstChild!;
  RenderBox get _label => childAfter(firstChild!)!;
  RenderBox get _trail => lastChild!;

  /// 给定可用宽时每个槽的宽：文字单行自然宽之外的富余对称分给两槽，至多 [_slot]。
  double _slotFor(double maxWidth) {
    if (!maxWidth.isFinite) return _slot;
    final double label = _label.getMaxIntrinsicWidth(double.infinity);
    return ((maxWidth - label) / 2).clamp(0.0, _slot);
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _label.getMinIntrinsicWidth(height);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _label.getMaxIntrinsicWidth(height) + 2 * _slot;

  double _intrinsicHeight(double width, double Function(RenderBox, double) m) {
    final double s = _slotFor(width);
    final double labelWidth = width.isFinite
        ? math.max(0.0, width - 2 * s)
        : double.infinity;
    return <double>[
      m(_lead, s),
      m(_label, labelWidth),
      m(_trail, s),
    ].reduce(math.max);
  }

  @override
  double computeMinIntrinsicHeight(double width) => _intrinsicHeight(
    width,
    (RenderBox c, double w) => c.getMinIntrinsicHeight(w),
  );

  @override
  double computeMaxIntrinsicHeight(double width) => _intrinsicHeight(
    width,
    (RenderBox c, double w) => c.getMaxIntrinsicHeight(w),
  );

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToHighestActualBaseline(baseline);

  Size _layout(BoxConstraints constraints, {required bool dry}) {
    final double s = _slotFor(constraints.maxWidth);
    final BoxConstraints slotConstraints = BoxConstraints(
      minWidth: s,
      maxWidth: s,
      maxHeight: constraints.maxHeight,
    );
    final BoxConstraints labelConstraints = BoxConstraints(
      maxWidth: constraints.hasBoundedWidth
          ? math.max(0.0, constraints.maxWidth - 2 * s)
          : double.infinity,
      maxHeight: constraints.maxHeight,
    );
    Size measure(RenderBox c, BoxConstraints cc) {
      if (dry) return c.getDryLayout(cc);
      c.layout(cc, parentUsesSize: true);
      return c.size;
    }

    final Size lead = measure(_lead, slotConstraints);
    final Size label = measure(_label, labelConstraints);
    final Size trail = measure(_trail, slotConstraints);
    final Size size = constraints.constrain(
      Size(
        lead.width + label.width + trail.width,
        math.max(label.height, math.max(lead.height, trail.height)),
      ),
    );
    if (!dry) {
      final bool rtl = _textDirection == TextDirection.rtl;
      final double content = lead.width + label.width + trail.width;
      double x = (size.width - content) / 2;
      for (final (RenderBox c, Size sz) in <(RenderBox, Size)>[
        (_lead, lead),
        (_label, label),
        (_trail, trail),
      ]) {
        final double dx = rtl ? size.width - x - sz.width : x;
        (c.parentData! as _CheckSlotParentData).offset = Offset(
          dx,
          (size.height - sz.height) / 2,
        );
        x += sz.width;
      }
    }
    return size;
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      _layout(constraints, dry: true);

  @override
  void performLayout() {
    size = _layout(constraints, dry: false);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final RenderBox lead = _lead;
    final Offset leadOffset =
        offset + (lead.parentData! as _CheckSlotParentData).offset;
    if (lead.size.width < _slot) {
      // 槽被收窄：对勾裁在槽内，不压到文字上。
      _clip.layer = context.pushClipRect(
        needsCompositing,
        leadOffset,
        Offset.zero & lead.size,
        (PaintingContext context, Offset o) => context.paintChild(lead, o),
        oldLayer: _clip.layer,
      );
    } else {
      _clip.layer = null;
      context.paintChild(lead, leadOffset);
    }
    for (final RenderBox c in <RenderBox>[_label, _trail]) {
      context.paintChild(
        c,
        offset + (c.parentData! as _CheckSlotParentData).offset,
      );
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void dispose() {
    _clip.layer = null;
    super.dispose();
  }
}

// ---------------------------------------------------------------------------
// 标准按钮组
// ---------------------------------------------------------------------------

/// 一排并列按钮，间距 [spacing]；放不下时按固有宽等比收窄，不溢出。按压反馈由
/// 各颗按钮自己给（Fushi 整体鼓起，Apple 随系统控件），按下不挤邻居。
///
/// [expanded] = 在有界宽度里撑满整行（对话框动作行）：Apple 等宽，Fushi 按各自
/// 固有宽的比例。
class FushiButtonGroup extends StatelessWidget {
  const FushiButtonGroup({
    super.key,
    required this.children,
    this.spacing = 8,
    this.expanded = false,
  });

  final List<Widget> children;
  final double spacing;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    if (expanded && isGlassDesign(context)) {
      return Row(
        spacing: spacing,
        children: <Widget>[
          for (final Widget child in children) Expanded(child: child),
        ],
      );
    }
    return _FushiButtonRow(gap: spacing, expand: expanded, children: children);
  }
}
