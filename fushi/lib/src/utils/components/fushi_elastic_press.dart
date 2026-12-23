// Fushi 设计（非墨水屏）按钮的按压反馈：整体鼓起、跟着手指轻微拉伸，松手弹回；
// 一条胶囊里的几颗按钮共用一枚会滑动的悬停底。
//
// 弹簧参数与形变公式移植自 chen08209/prism_ui（GPL-3.0，
// https://github.com/chen08209/prism_ui）的 navigation_dock.dart（ElasticPress）与
// button.dart（TonalButtonGroup 的 hover mark）。
//
// 只属于 Fushi 设计：Apple 的按钮反馈由 `liquid_glass_widgets` / Cupertino 控件自带，
// 墨水屏与「减少动画」下不动。
library;

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:material_ui/material_ui.dart';

/// 按下 / 松手（prism_ui `_pressSpring`）：阻尼比 0.593，松手会轻轻过冲。
final SpringDescription kFushiElasticPressSpring =
    SpringDescription.withDampingRatio(mass: 1, stiffness: 311, ratio: 0.593);

/// [_trackSpring] 的感知时长（prism_ui 原值）。
const Duration _kTrackSpringDuration = Duration(milliseconds: 120);

/// 悬停底色淡入淡出弹簧的感知时长。
const Duration _kHoverFadeSpringDuration = Duration(milliseconds: 380);

/// 跟手拉伸（prism_ui `_trackSpring`）。
final SpringDescription _trackSpring = SpringDescription.withDurationAndBounce(
  duration: _kTrackSpringDuration,
);

void _springTo(
  AnimationController controller,
  double target,
  SpringDescription spring,
) => controller.animateWith(
  SpringSimulation(
    spring,
    controller.value,
    target,
    controller.velocity,
    tolerance: const Tolerance(distance: 1e-3, velocity: 1e-2),
    snapToEnd: true,
  ),
);

/// 按下时把 [child] 整体鼓起、随手指轻微拉伸，松手弹回。
///
/// - 只改绘制：布局、命中、菜单 / 提示的锚点都按静止位置算。
/// - 只旁观指针事件，不进手势竞技场，不影响按钮自己的点按 / 长按。
/// - [group] = 整块容器（一条工具胶囊）一起鼓：里面各颗按钮自己的这一层让位。
/// - 接管了按压的指针登记在 [claims]，外层的 `FushiPressScale` 据此不再缩小，
///   否则一缩一鼓互相抵消。
/// - 手指带着列表滚起来时立即放回，不跟着滚动拉长。
class FushiElasticPress extends StatefulWidget {
  const FushiElasticPress({
    super.key,
    this.enabled = true,
    this.group = false,
    required this.child,
  });

  final bool enabled;
  final bool group;
  final Widget child;

  static final Set<int> _claimed = <int>{};

  /// 这根指针的按压反馈是否已由某层 [FushiElasticPress] 负责。
  static bool claims(int pointer) => _claimed.contains(pointer);

  /// 最长边为 [side] 的面按满时放大多少（1/4 封顶、至多长 16）。
  static double growthOf(double side) =>
      side <= 0 ? 0 : math.min(0.25, 16 / side);

  @override
  State<FushiElasticPress> createState() => FushiElasticPressState();
}

class _ElasticGroupScope extends InheritedWidget {
  const _ElasticGroupScope({required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ElasticGroupScope>() != null;

  @override
  bool updateShouldNotify(_ElasticGroupScope oldWidget) => false;
}

class FushiElasticPressState extends State<FushiElasticPress>
    with TickerProviderStateMixin {
  /// 松手时还没鼓到这个程度就先鼓完再放回：轻点也看得见反馈。
  static const double _snap = 0.975;

  /// 拉伸上限 = 短边的 7/32。
  static const double _pullLimit = 7 / 32;

  // initState 里建好：懒建若首访落在 dispose，会在停用元素上查 TickerMode 而断言。
  late final AnimationController _lift;
  late final AnimationController _pullX;
  late final AnimationController _pullY;
  int? _pointer;
  int? _claim;
  Offset _origin = Offset.zero;
  bool _releasing = false;
  bool _active = false;

  /// 当前鼓起的程度（0 = 静止），供测试量动效。
  @visibleForTesting
  double get debugLift => _lift.value;

  @override
  void initState() {
    super.initState();
    _lift = AnimationController.unbounded(vsync: this, value: 0)
      ..addListener(_settle);
    _pullX = AnimationController.unbounded(vsync: this, value: 0);
    _pullY = AnimationController.unbounded(vsync: this, value: 0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncActive();
  }

  @override
  void didUpdateWidget(FushiElasticPress oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncActive();
  }

  void _syncActive() {
    _active =
        widget.enabled &&
        fushiMotionEnabled(context) &&
        !isGlassDesign(context) &&
        !_ElasticGroupScope.of(context);
    // 按着的时候被禁用（点一下就变 busy 的按钮）：放回，不停在鼓起的样子。
    if (!_active && _pointer != null) _release();
  }

  @override
  void dispose() {
    _lift.dispose();
    _pullX.dispose();
    _pullY.dispose();
    super.dispose();
  }

  void _onDown(PointerDownEvent event) {
    if (!_active ||
        _pointer != null ||
        event.buttons & kPrimaryButton == 0 ||
        FushiElasticPress.claims(event.pointer)) {
      return;
    }
    _pointer = event.pointer;
    _claim = event.pointer;
    FushiElasticPress._claimed.add(event.pointer);
    _origin = event.localPosition;
    _releasing = false;
    _springTo(_lift, 1, kFushiElasticPressSpring);
  }

  void _onMove(PointerMoveEvent event) {
    if (!mounted || event.pointer != _pointer) return;
    if (context
            .findAncestorStateOfType<ScrollableState>()
            ?.position
            .isScrollingNotifier
            .value ??
        false) {
      _release();
      return;
    }
    final Size size = context.size ?? Size.zero;
    final double limit = size.shortestSide * _pullLimit;
    if (limit <= 0) return;
    final Offset pull = event.localPosition - _origin;
    _springTo(_pullX, _rubberBand(pull.dx, limit), _trackSpring);
    _springTo(_pullY, _rubberBand(pull.dy, limit), _trackSpring);
  }

  // 指针事件沿按下时记下的命中路径派发，按钮中途被拆掉后仍会收到这里：先销登记，
  // 再看还在不在树上。
  void _onEnd(PointerEvent event) {
    if (event.pointer == _claim) {
      _claim = null;
      FushiElasticPress._claimed.remove(event.pointer);
    }
    if (mounted && event.pointer == _pointer) _release();
  }

  void _release() {
    _pointer = null;
    _springTo(_pullX, 0, kFushiElasticPressSpring);
    _springTo(_pullY, 0, kFushiElasticPressSpring);
    _releasing = true;
    _settle();
  }

  void _settle() {
    if (!_releasing || _lift.value < _snap) return;
    _releasing = false;
    _springTo(_lift, 0, kFushiElasticPressSpring);
  }

  static double _rubberBand(double overshoot, double limit) =>
      limit * (1 - 1 / (overshoot.abs() * 0.55 / limit + 1)) * overshoot.sign;

  @override
  Widget build(BuildContext context) => _ElasticTransform(
    lift: _lift,
    pullX: _pullX,
    pullY: _pullY,
    child: Listener(
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: _onEnd,
      onPointerCancel: _onEnd,
      child: widget.group
          ? _ElasticGroupScope(child: widget.child)
          : widget.child,
    ),
  );
}

class _ElasticTransform extends SingleChildRenderObjectWidget {
  const _ElasticTransform({
    required this.lift,
    required this.pullX,
    required this.pullY,
    required super.child,
  });

  final Animation<double> lift;
  final Animation<double> pullX;
  final Animation<double> pullY;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderElasticTransform(lift, pullX, pullY);
}

/// 只在绘制时放大。命中与 [getTransformTo] 故意不跟：锚在按钮上的菜单、提示要按
/// 静止位置定位。三个动画随 State 终身不变，不需要更新。
class _RenderElasticTransform extends RenderProxyBox {
  _RenderElasticTransform(this._lift, this._pullX, this._pullY);

  final Animation<double> _lift;
  final Animation<double> _pullX;
  final Animation<double> _pullY;
  late final Listenable _motion = Listenable.merge(<Listenable>[
    _lift,
    _pullX,
    _pullY,
  ]);

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _motion.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _motion.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final double dx = _pullX.value;
    final double dy = _pullY.value;
    if (child == null ||
        size.isEmpty ||
        (_lift.value == 0 && dx == 0 && dy == 0)) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    final double swell =
        1 + _lift.value * FushiElasticPress.growthOf(size.longestSide);
    final double sx = swell * (1 + dx.abs() / size.width * 0.5);
    final double sy = swell * (1 + dy.abs() / size.height * 0.5);
    final Matrix4 transform = Matrix4.diagonal3Values(sx, sy, 1)
      ..setTranslationRaw(
        size.width / 2 * (1 - sx) + dx,
        size.height / 2 * (1 - sy) + dy,
        0,
      );
    layer = context.pushTransform(
      needsCompositing,
      offset,
      transform,
      super.paint,
      oldLayer: layer is TransformLayer ? layer as TransformLayer? : null,
    );
  }
}

// ---------------------------------------------------------------------------
// 滑动的悬停底
// ---------------------------------------------------------------------------

/// 一组按钮共用一枚悬停底：鼠标从一颗移到下一颗时底滑过去，不是各亮各的。
/// 每颗按钮用 [FushiHoverMarkSlot] 包住。
class FushiHoverMarkGroup extends StatefulWidget {
  const FushiHoverMarkGroup({super.key, required this.child});

  final Widget child;

  /// [context] 所在的组是否在画悬停底（在画时按钮自己的悬停层要关掉）。
  static bool activeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_HoverMarkScope>()?.group !=
      null;

  @override
  State<FushiHoverMarkGroup> createState() => FushiHoverMarkGroupState();
}

class _HoverMarkScope extends InheritedWidget {
  const _HoverMarkScope({required this.group, required super.child});

  final FushiHoverMarkGroupState? group;

  @override
  bool updateShouldNotify(_HoverMarkScope oldWidget) =>
      group != oldWidget.group;
}

class FushiHoverMarkGroupState extends State<FushiHoverMarkGroup>
    with TickerProviderStateMixin {
  static final SpringDescription _slide = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 2350,
    ratio: 0.95,
  );
  static final SpringDescription _fade =
      SpringDescription.withDurationAndBounce(
        duration: _kHoverFadeSpringDuration,
      );

  final GlobalKey _area = GlobalKey();
  late final AnimationController _travel;
  late final AnimationController _shown;
  Object? _slot;
  RenderBox? _box;
  Rect? _from;
  Rect? _painted;

  /// 上一帧画出的悬停底（组内坐标），没画时 null。
  @visibleForTesting
  Rect? get debugMark => _painted;

  @override
  void initState() {
    super.initState();
    _travel = AnimationController.unbounded(vsync: this, value: 1);
    _shown = AnimationController.unbounded(vsync: this, value: 0);
  }

  @override
  void dispose() {
    _travel.dispose();
    _shown.dispose();
    super.dispose();
  }

  void _enter(Object slot, RenderBox box) {
    _slot = slot;
    _box = box;
    _from = _shown.value < 0.01 ? null : _painted;
    if (_from == null) {
      _travel.value = 1;
    } else {
      _travel.value = 0;
      _springTo(_travel, 1, _slide);
    }
    _springTo(_shown, 1, _fade);
  }

  void _leave(Object slot) {
    if (_slot != slot || !mounted) return;
    _slot = null;
    _box = null;
    _from = _painted;
    _springTo(_shown, 0, _fade);
  }

  Rect? _rect() {
    if (_shown.value < 0.01) return _painted = null;
    final RenderBox? box = _box;
    final RenderObject? area = _area.currentContext?.findRenderObject();
    Rect? slot;
    if (box != null && box.attached && area is RenderBox) {
      slot = MatrixUtils.transformRect(
        box.getTransformTo(area),
        Offset.zero & box.size,
      );
      // 触控留白（48）不算进底里：短边收到 40，四周同量。
      slot = slot.deflate(math.max(0, (slot.shortestSide - 40) / 2));
    }
    final Rect? from = _from;
    return _painted = slot == null
        ? from
        : from == null
        ? slot
        : Rect.lerp(from, slot, _travel.value);
  }

  @override
  Widget build(BuildContext context) {
    final bool active = fushiMotionEnabled(context) && !isGlassDesign(context);
    return _HoverMarkScope(
      group: active ? this : null,
      child: CustomPaint(
        key: _area,
        painter: active
            ? _HoverMarkPainter(
                this,
                Theme.of(context).colorScheme.onSurface,
                Listenable.merge(<Listenable>[_travel, _shown]),
              )
            : null,
        child: widget.child,
      ),
    );
  }
}

class _HoverMarkPainter extends CustomPainter {
  _HoverMarkPainter(this.group, this.color, Listenable motion)
    : super(repaint: motion);

  final FushiHoverMarkGroupState group;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect? rect = group._rect();
    if (rect == null || rect.isEmpty) return;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(rect.shortestSide / 2)),
      Paint()
        ..color = color.withValues(
          alpha: 0.08 * group._shown.value.clamp(0.0, 1.0),
        ),
    );
  }

  @override
  bool shouldRepaint(_HoverMarkPainter old) =>
      old.group != group || old.color != color;
}

/// [FushiHoverMarkGroup] 里的一颗按钮；不在组里时原样返回 [child]。
class FushiHoverMarkSlot extends StatefulWidget {
  const FushiHoverMarkSlot({
    super.key,
    required this.enabled,
    required this.child,
  });

  final bool enabled;
  final Widget child;

  @override
  State<FushiHoverMarkSlot> createState() => _FushiHoverMarkSlotState();
}

class _FushiHoverMarkSlotState extends State<FushiHoverMarkSlot> {
  FushiHoverMarkGroupState? _group;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final FushiHoverMarkGroupState? next = context
        .dependOnInheritedWidgetOfExactType<_HoverMarkScope>()
        ?.group;
    if (!identical(next, _group)) {
      _group?._leave(this);
      _group = next;
    }
  }

  @override
  void didUpdateWidget(FushiHoverMarkSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _group?._leave(this);
  }

  @override
  void deactivate() {
    _group?._leave(this);
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    if (!FushiHoverMarkGroup.activeOf(context)) return widget.child;
    final ButtonStyle? inherited = IconButtonTheme.of(context).style;
    // 悬停由组里那一枚底表达，按钮自己的悬停层关掉；按下 / 焦点照旧。
    final ButtonStyle quiet = ButtonStyle(
      overlayColor: WidgetStateProperty.resolveWith<Color?>(
        (Set<WidgetState> states) =>
            states.contains(WidgetState.hovered) &&
                !states.contains(WidgetState.pressed) &&
                !states.contains(WidgetState.focused)
            ? Colors.transparent
            : inherited?.overlayColor?.resolve(states),
      ),
    );
    return MouseRegion(
      opaque: false,
      onEnter: (PointerEnterEvent event) {
        final RenderObject? box = context.findRenderObject();
        if (widget.enabled &&
            event.kind != PointerDeviceKind.touch &&
            box is RenderBox) {
          _group?._enter(this, box);
        }
      },
      onExit: (_) => _group?._leave(this),
      child: IconButtonTheme(
        data: IconButtonThemeData(style: quiet.merge(inherited)),
        child: widget.child,
      ),
    );
  }
}
