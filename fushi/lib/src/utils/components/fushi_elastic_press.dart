// Fushi 设计（非墨水屏）按钮的按压反馈：整体鼓起、朝手指偏一点，光从手指按下的地方
// 散开，松手弹回；一条胶囊里的几颗按钮共用一枚会滑动的悬停底。
//
// 按压的数值移植自 mochi-compose（Apache-2.0，
// https://github.com/feice11/mochi-compose）的 basic/ButtonCore.kt；悬停底移植自
// chen08209/prism_ui（GPL-3.0，https://github.com/chen08209/prism_ui）的 button.dart
// （TonalButtonGroup 的 hover mark）。
//
// 只属于 Fushi 设计：Apple 的按钮反馈由 `liquid_glass_widgets` / Cupertino 控件自带，
// 墨水屏与「减少动画」下不动。
library;

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_glow.dart';
import 'package:fushi/src/utils/components/fushi_spring_value.dart';
import 'package:material_ui/material_ui.dart';

/// 悬停底色淡入淡出弹簧的感知时长。
const Duration _kHoverFadeSpringDuration = Duration(milliseconds: 380);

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

/// 按下时把 [child] 整体鼓起、朝手指偏一点并亮起一片光，松手弹回。
///
/// - 只改绘制：布局、命中、菜单 / 提示的锚点都按静止位置算。
/// - 只旁观指针事件，不进手势竞技场，不影响按钮自己的点按 / 长按。
/// - [group] = 整块容器（一条工具胶囊）一起鼓：里面各颗按钮自己的这一层让位。
/// - 接管了按压的指针登记在 [claims]，外层的 `FushiPressScale` 据此不再缩小，
///   否则一缩一鼓互相抵消。
/// - 手指带着列表滚起来、或移出按钮 48 以外时立即放回。
class FushiElasticPress extends StatefulWidget {
  const FushiElasticPress({
    super.key,
    this.enabled = true,
    this.group = false,
    this.maxGrow = 6,
    required this.child,
  });

  final bool enabled;
  final bool group;

  /// 按满时每一侧最多长多少（整体至多放大 8%）。
  final double maxGrow;
  final Widget child;

  static final Set<int> _claimed = <int>{};

  /// 这根指针的按压反馈是否已由某层 [FushiElasticPress] 负责。
  static bool claims(int pointer) => _claimed.contains(pointer);

  /// 最长边为 [side] 的面按满时放大多少。
  static double growthOf(double side, {double maxGrow = 6}) =>
      side <= 0 ? 0 : math.min(0.08, 2 * maxGrow / side);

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

/// 一颗按钮的按压状态：鼓起、偏移、光。
class _PressMotion extends ChangeNotifier {
  final FushiSpringValue lift = FushiSpringValue();
  final FushiSpringValue dx = FushiSpringValue();
  final FushiSpringValue dy = FushiSpringValue();
  final FushiPressGlow glow = FushiPressGlow();
  Offset lean = Offset.zero;
  bool held = false;

  /// 推进 [dt] 秒；返回是否还要继续跑（按住不动、停稳了就不用）。
  bool tick(double dt) {
    final double up = held ? 1 : 0;
    final Offset to = held ? lean : Offset.zero;
    lift.step(up, dt, response: 0.26, damping: 0.6);
    dx.step(to.dx, dt, response: 0.3, damping: 0.7);
    dy.step(to.dy, dt, response: 0.3, damping: 0.7);
    final bool glowing = glow.tick(dt);
    final bool a = lift.settle(up);
    final bool b = dx.settle(to.dx, 0.02);
    final bool c = dy.settle(to.dy, 0.02);
    notifyListeners();
    return glowing || !(a && b && c);
  }

  void reset() {
    held = false;
    lift.jump(0);
    dx.jump(0);
    dy.jump(0);
    glow.clear();
    notifyListeners();
  }
}

class FushiElasticPressState extends State<FushiElasticPress>
    with SingleTickerProviderStateMixin {
  /// 松手时还没鼓到这个程度就先鼓完再放回：轻点也看得见反馈。
  static const double _snap = 0.975;

  /// 朝手指最多偏多少。
  static const double _follow = 4;

  /// 手指移出按钮这么远就算放弃。
  static const double _slack = 48;

  final _PressMotion _motion = _PressMotion();
  // 大多数按钮从没被按过：第一次按下才建。
  Ticker? _ticker;
  Duration _elapsed = Duration.zero;
  int? _pointer;
  int? _claim;
  bool _releasing = false;
  bool _active = false;

  /// 当前鼓起的程度（0 = 静止），供测试量动效。
  @visibleForTesting
  double get debugLift => _motion.lift.value;

  /// 当前光强（0 = 没有），供测试量动效。
  @visibleForTesting
  double get debugGlow => _motion.glow.strength;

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
    _ticker?.dispose();
    _motion.dispose();
    super.dispose();
  }

  void _run() {
    final Ticker ticker = _ticker ??= createTicker(_tick);
    if (ticker.isActive) return;
    _elapsed = Duration.zero;
    ticker.start();
  }

  void _tick(Duration elapsed) {
    final double dt = (elapsed - _elapsed).inMicroseconds / 1e6;
    _elapsed = elapsed;
    if (dt <= 0) return;
    final bool moving = _motion.tick(dt);
    _settle();
    // [_settle] 可能刚把按住改成松手：那时还得接着跑。
    if (!moving && _motion.lift.value == (_motion.held ? 1 : 0)) {
      _ticker?.stop();
    }
  }

  void _onDown(PointerDownEvent event) {
    if (!_active ||
        _pointer != null ||
        event.buttons & kPrimaryButton == 0 ||
        FushiElasticPress.claims(event.pointer)) {
      return;
    }
    final Size size = context.size ?? Size.zero;
    if (size.isEmpty) return;
    _pointer = event.pointer;
    _claim = event.pointer;
    FushiElasticPress._claimed.add(event.pointer);
    _releasing = false;
    _motion
      ..held = true
      ..lean = _leanTo(event.localPosition, size)
      ..glow.press(event.localPosition, size);
    _run();
  }

  static double _tanh(double x) => 1 - 2 / (math.exp(2 * x) + 1);

  static Offset _leanTo(Offset finger, Size size) => Offset(
    _follow * _tanh(finger.dx / (size.width / 2) - 1),
    _follow * _tanh(finger.dy / (size.height / 2) - 1),
  );

  void _onMove(PointerMoveEvent event) {
    if (!mounted || event.pointer != _pointer) return;
    final Size size = context.size ?? Size.zero;
    final bool scrolling =
        context
            .findAncestorStateOfType<ScrollableState>()
            ?.position
            .isScrollingNotifier
            .value ??
        false;
    if (size.isEmpty ||
        scrolling ||
        !(Offset.zero & size).inflate(_slack).contains(event.localPosition)) {
      _release();
      return;
    }
    _motion
      ..lean = _leanTo(event.localPosition, size)
      ..glow.move(event.localPosition);
    _run();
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
    _releasing = true;
    if (!fushiMotionEnabled(context)) {
      _releasing = false;
      _ticker?.stop();
      _motion.reset();
      return;
    }
    _settle();
  }

  void _settle() {
    if (!_releasing || _motion.lift.value < _snap) return;
    _releasing = false;
    _motion
      ..held = false
      ..glow.release();
    _run();
  }

  @override
  Widget build(BuildContext context) => _ElasticTransform(
    motion: _motion,
    maxGrow: widget.maxGrow,
    brightness: Theme.of(context).brightness,
    child: Listener(
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: _onEnd,
      onPointerCancel: _onEnd,
      child: _QuietInk(
        quiet: _active,
        child: widget.group
            ? _ElasticGroupScope(child: widget.child)
            : widget.child,
      ),
    ),
  );
}

/// 点按特效只留一份：光由 [FushiPressGlow] 给，里面 Material 按钮自带的水波与按下
/// 遮罩关掉（两份叠在一起，实色按钮按下会发灰）。悬停、焦点的状态层照旧。
///
/// [quiet] = false（禁用、墨水屏、减少动画、在一整块里）时原样透传主题，树形不变。
class _QuietInk extends StatelessWidget {
  const _QuietInk({required this.quiet, required this.child});

  final bool quiet;
  final Widget child;

  // 同一份主题只推导一次：按钮成百上千，主题对象只有几份。
  static final Expando<ThemeData> _derived = Expando<ThemeData>();

  static ButtonStyle _still(ButtonStyle? base) =>
      (base ?? const ButtonStyle()).copyWith(
        splashFactory: NoSplash.splashFactory,
        overlayColor: WidgetStateProperty.resolveWith<Color?>(
          (Set<WidgetState> states) => states.contains(WidgetState.pressed)
              ? Colors.transparent
              : base?.overlayColor?.resolve(states),
        ),
      );

  static ThemeData _quietOf(ThemeData theme) =>
      _derived[theme] ??= theme.copyWith(
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        filledButtonTheme: FilledButtonThemeData(
          style: _still(theme.filledButtonTheme.style),
          variant: theme.filledButtonTheme.variant,
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: _still(theme.elevatedButtonTheme.style),
          variant: theme.elevatedButtonTheme.variant,
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: _still(theme.outlinedButtonTheme.style),
          variant: theme.outlinedButtonTheme.variant,
        ),
        textButtonTheme: TextButtonThemeData(
          style: _still(theme.textButtonTheme.style),
          variant: theme.textButtonTheme.variant,
        ),
        iconButtonTheme: IconButtonThemeData(
          style: _still(theme.iconButtonTheme.style),
          variant: theme.iconButtonTheme.variant,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    // [Theme] 会把图标色重置成主题默认：外层给的图标色原样接回来。
    return Theme(
      data: quiet ? _quietOf(theme) : theme,
      child: IconTheme(data: IconTheme.of(context), child: child),
    );
  }
}

class _ElasticTransform extends SingleChildRenderObjectWidget {
  const _ElasticTransform({
    required this.motion,
    required this.maxGrow,
    required this.brightness,
    required super.child,
  });

  final _PressMotion motion;
  final double maxGrow;
  final Brightness brightness;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderElasticTransform(motion, maxGrow, brightness);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderElasticTransform renderObject,
  ) => renderObject.update(maxGrow, brightness);
}

/// 只在绘制时放大。命中与 [getTransformTo] 故意不跟：锚在按钮上的菜单、提示要按
/// 静止位置定位。
class _RenderElasticTransform extends RenderProxyBox {
  _RenderElasticTransform(this._motion, this._maxGrow, this._brightness);

  final _PressMotion _motion;
  double _maxGrow;
  Brightness _brightness;
  bool _glowing = false;
  final LayerHandle<ShaderMaskLayer> _glowLayer =
      LayerHandle<ShaderMaskLayer>();

  void update(double maxGrow, Brightness brightness) {
    if (maxGrow == _maxGrow && brightness == _brightness) return;
    _maxGrow = maxGrow;
    _brightness = brightness;
    markNeedsPaint();
  }

  /// 光是单独的图层，只在亮着的那一小段里需要合成。
  @override
  bool get alwaysNeedsCompositing => _glowing;

  void _onMotion() {
    final bool glowing = _motion.glow.visible;
    if (glowing != _glowing) {
      _glowing = glowing;
      markNeedsCompositingBitsUpdate();
    }
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _motion.addListener(_onMotion);
  }

  @override
  void detach() {
    _motion.removeListener(_onMotion);
    super.detach();
  }

  @override
  void dispose() {
    _glowLayer.layer = null;
    super.dispose();
  }

  void _paintLit(PaintingContext context, Offset offset) {
    if (!_glowing) {
      _glowLayer.layer = null;
      super.paint(context, offset);
      return;
    }
    final ShaderMaskLayer mask = _glowLayer.layer ??= ShaderMaskLayer();
    mask
      ..shader = _motion.glow.shader(_brightness)
      ..maskRect = offset & size
      ..blendMode = BlendMode.srcATop;
    context.pushLayer(mask, super.paint, offset);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final double lift = _motion.lift.value;
    final double dx = _motion.dx.value;
    final double dy = _motion.dy.value;
    if (child == null || size.isEmpty || (lift == 0 && dx == 0 && dy == 0)) {
      layer = null;
      _paintLit(context, offset);
      return;
    }
    final double swell =
        1 +
        lift * FushiElasticPress.growthOf(size.longestSide, maxGrow: _maxGrow);
    final Matrix4 transform = Matrix4.diagonal3Values(swell, swell, 1)
      ..setTranslationRaw(
        size.width / 2 * (1 - swell) + dx,
        size.height / 2 * (1 - swell) + dy,
        0,
      );
    layer = context.pushTransform(
      needsCompositing,
      offset,
      transform,
      _paintLit,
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
