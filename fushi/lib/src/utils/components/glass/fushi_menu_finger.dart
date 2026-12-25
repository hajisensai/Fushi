import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_haptics.dart';
import 'package:material_ui/material_ui.dart';

// 按住触发器打开菜单、手指不抬滑到某项松开即选（iOS 菜单按钮的手感）。与设计系统
// 无关：这里只管手指归谁，菜单怎么画由 [showFushiMenu] / [FushiGlassMenu] 定。
//
// - 触发器用 [FushiMenuPressHold] 包住，按住即开；
// - 打开的浮层向 [FushiHeldFinger] 接手这根手指：流体菜单自己有逐行滑选；自由内容的
//   面板与底部弹层套 [FushiHeldFingerSurface]，滑到哪个控件松开就等于点它。

/// 按多久算「按住」。要短于 [Tooltip] 的 500 ms：同一枚按钮上先到点的赢，长按不再弹
/// 名称。这是等待时长，不是运动，所以不在 `FushiMotion` 里。
const Duration kFushiMenuPressHoldDelay = Duration(milliseconds: 300);

/// 此刻唯一按着屏幕的手指（触摸 / 触控笔），不受控件树的手势归属影响。
///
/// 浮层一接手（[follow]），这根手指对其余控件就按取消处理：原来的按钮、底栏、滚动视图
/// 都收手，不会一边滑选一边拖着底栏切标签。之后的移动与抬起只交给浮层。
///
/// 由 [FushiHeldFingerBinding] 供数；没有装它的 binding（integration_test）里 [pointer]
/// 恒为 null，菜单仍能按住打开，只是滑不了。
class FushiHeldFinger {
  FushiHeldFinger._();

  static final FushiHeldFinger instance = FushiHeldFinger._();

  final Set<int> _down = <int>{};
  int? _pointer;
  Offset _origin = Offset.zero;
  Offset _position = Offset.zero;
  bool _onButton = false;
  PointerRoute? _follower;

  /// 能交给浮层的手指；没有、不止一根时为 null。没按在「按住即开」的按钮上时，挪开
  /// 之后也不算（那是在滚动或拖动）。
  int? get pointer => _down.length == 1 ? _pointer : null;

  /// 它正按着一枚已经触发的 [FushiMenuPressHold]。
  bool get onButton => pointer != null && _onButton;

  /// 它按下的位置（全局逻辑坐标）。
  Offset get origin => _origin;

  /// 它现在的位置（全局逻辑坐标）。
  Offset get position => _position;

  /// 把手指之后的移动与抬起交给 [onEvent]，抬起后自动结束；没有手指可接时返回 false。
  bool follow(PointerRoute onEvent) {
    final int? pointer = this.pointer;
    if (pointer == null) return false;
    _follower = onEvent;
    GestureBinding.instance.cancelPointer(pointer);
    return true;
  }

  /// 浮层提前关闭：不再跟。
  void unfollow(PointerRoute onEvent) {
    if (_follower == onEvent) _follower = null;
  }

  void _observe(PointerEvent event) {
    switch (event) {
      case PointerDownEvent():
        if (!_isFinger(event.kind)) return;
        _down.add(event.pointer);
        // 跟着的手指还没抬起，后来的手指不抢。
        if (_follower != null) return;
        _pointer = event.pointer;
        _origin = event.position;
        _position = event.position;
        _onButton = false;
      case PointerMoveEvent():
        if (event.pointer != _pointer) return;
        _position = event.position;
        if (_follower != null) {
          _follower!(event);
        } else if (!_onButton &&
            (event.position - _origin).distance > kTouchSlop) {
          _pointer = null;
        }
      case PointerUpEvent() || PointerCancelEvent():
        _down.remove(event.pointer);
        if (event.pointer != _pointer) return;
        final PointerRoute? follower = _follower;
        _pointer = null;
        _onButton = false;
        _follower = null;
        follower?.call(event);
      default:
        break;
    }
  }

  static bool _isFinger(PointerDeviceKind kind) =>
      kind == PointerDeviceKind.touch ||
      kind == PointerDeviceKind.stylus ||
      kind == PointerDeviceKind.invertedStylus;

  @visibleForTesting
  void reset() {
    _down.clear();
    _pointer = null;
    _onButton = false;
    _follower = null;
  }
}

/// 给 [FushiHeldFinger] 供数。在命中测试与手势分发之前听原始事件：[Navigator] 在 push
/// 里会取消所有按着的指针，框架自己发的这种取消不代表手指离开了屏幕。
mixin FushiHeldFingerBinding on GestureBinding {
  /// 还没派发的框架取消；同一根手指可能连着取消两次（路由一次、[FushiHeldFinger.follow]
  /// 一次），所以逐次记。
  final List<int> _cancelledByFramework = <int>[];

  @override
  void cancelPointer(int pointer) {
    _cancelledByFramework.add(pointer);
    super.cancelPointer(pointer);
  }

  @override
  void handlePointerEvent(PointerEvent event) {
    final bool framework =
        event is PointerCancelEvent &&
        _cancelledByFramework.remove(event.pointer);
    // 先记再分发：抬手触发的点击在分发里就会打开菜单，那时手指已经不在了。
    if (!framework) FushiHeldFinger.instance._observe(event);
    super.handlePointerEvent(event);
  }
}

/// 打开菜单的按钮：触摸按住 [kFushiMenuPressHoldDelay] 就打开，不等抬手，也不弹名称
/// 提示。[onOpen] 与点按打开同一个动作；为 null（按钮禁用）时不响应。
///
/// 鼠标不受影响。读屏的长按不登记：点按已经能打开同一份菜单。
class FushiMenuPressHold extends StatelessWidget {
  const FushiMenuPressHold({
    required this.onOpen,
    required this.child,
    this.behavior,
    super.key,
  });

  final VoidCallback? onOpen;
  final Widget child;

  /// 默认只认落在 [child] 上的手指；叠在别的控件上面当触摸区时传
  /// [HitTestBehavior.translucent]，整行里的空白也算时传 [HitTestBehavior.opaque]。
  final HitTestBehavior? behavior;

  @override
  Widget build(BuildContext context) {
    final VoidCallback? open = onOpen;
    return RawGestureDetector(
      behavior: behavior,
      excludeFromSemantics: true,
      gestures: <Type, GestureRecognizerFactory>{
        if (open != null)
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(
                  debugOwner: this,
                  duration: kFushiMenuPressHoldDelay,
                  supportedDevices: const <PointerDeviceKind>{
                    PointerDeviceKind.touch,
                    PointerDeviceKind.stylus,
                    PointerDeviceKind.invertedStylus,
                  },
                ),
                (LongPressGestureRecognizer recognizer) {
                  recognizer.onLongPress = () {
                    FushiHeldFinger.instance._onButton = true;
                    fushiMenuOpenHaptic(context);
                    open();
                  };
                },
              ),
      },
      child: child,
    );
  }
}

/// 手指在一块面板上滑动时指着的控件：滑到能点的控件上高亮它，抬手等于点它；抬在空白处
/// 什么也不做，面板留着。控件按读屏的点按动作认，所以按钮、芯片、开关、列表行、分段
/// 控件不用逐个接，禁用的自然滑不中。
///
/// 面板由 [FushiFingerGlideArea] 标出来；同一块面板在展开动画里可能同时挂着好几份，
/// 都归同一个 [FushiFingerGlide]。
class FushiFingerGlide extends ChangeNotifier {
  FushiFingerGlide({required this.onTargetChanged});

  /// 指到了另一个控件（发选择触感）。
  final VoidCallback onTargetChanged;

  int? _viewId;
  bool _moved = false;
  RenderBox? _box;
  VoidCallback? _tap;

  /// 手指此刻指着的控件。
  RenderBox? get target => _box;

  /// 面板打开时调：手指还按在打开它的按钮上，就接手。
  void start(BuildContext context) {
    if (!FushiHeldFinger.instance.onButton) return;
    _viewId = View.of(context).viewId;
    _moved = false;
    FushiHeldFinger.instance.follow(_onEvent);
  }

  /// 面板关闭时调。
  void stop() {
    FushiHeldFinger.instance.unfollow(_onEvent);
    _point(null);
  }

  void _onEvent(PointerEvent event) {
    switch (event) {
      case PointerMoveEvent():
        final Offset origin = FushiHeldFinger.instance.origin;
        if (!_moved && (event.position - origin).distance <= kTouchSlop) return;
        _moved = true;
        _point(event.position);
      case PointerUpEvent():
        // 面板可能还在展开：按抬手那一刻的位置再认一次。
        if (_moved) _point(event.position);
        final VoidCallback? tap = _tap;
        _point(null);
        tap?.call();
      default:
        _point(null);
    }
  }

  void _point(Offset? position) {
    final (RenderBox, VoidCallback)? hit = position == null
        ? null
        : _hit(position);
    _tap = hit?.$2;
    if (identical(hit?.$1, _box)) return;
    _box = hit?.$1;
    if (_box != null) onTargetChanged();
    notifyListeners();
  }

  (RenderBox, VoidCallback)? _hit(Offset position) {
    final HitTestResult result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, position, _viewId!);
    (RenderBox, VoidCallback)? found;
    // 从最里层往外走到面板为止；没走到面板说明手指不在它上面，或被别的层盖着。
    for (final HitTestEntry entry in result.path) {
      final HitTestTarget target = entry.target;
      if (target is _RenderFingerGlideArea && target.glide == this) {
        return found;
      }
      if (found == null && target is RenderBox) {
        final VoidCallback? tap = switch (target) {
          RenderSemanticsGestureHandler() => target.onTap,
          RenderSemanticsAnnotations() => target.properties.onTap,
          _ => null,
        };
        if (tap != null) found = (target, tap);
      }
    }
    return null;
  }

  @override
  void dispose() {
    FushiHeldFinger.instance.unfollow(_onEvent);
    super.dispose();
  }
}

/// [FushiFingerGlide] 的面板范围，并把手指指着的控件画成高亮：流体外观是淡底（与菜单行
/// 一致），墨水屏是描边（淡底在灰阶上看不清）。
class FushiFingerGlideArea extends SingleChildRenderObjectWidget {
  const FushiFingerGlideArea({
    required this.glide,
    required super.child,
    super.key,
  });

  final FushiFingerGlide glide;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFingerGlideArea(
        glide: glide,
        color: Theme.of(context).colorScheme.onSurface,
        outline: isEinkTheme(context),
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) {
    (renderObject as _RenderFingerGlideArea)
      ..glide = glide
      ..color = Theme.of(context).colorScheme.onSurface
      ..outline = isEinkTheme(context);
  }
}

class _RenderFingerGlideArea extends RenderProxyBox {
  _RenderFingerGlideArea({
    required FushiFingerGlide glide,
    required Color color,
    required bool outline,
  }) : _glide = glide,
       _color = color,
       _outline = outline;

  FushiFingerGlide get glide => _glide;
  FushiFingerGlide _glide;
  set glide(FushiFingerGlide value) {
    if (identical(value, _glide)) return;
    if (attached) {
      _glide.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _glide = value;
    markNeedsPaint();
  }

  Color _color;
  set color(Color value) {
    if (value == _color) return;
    _color = value;
    markNeedsPaint();
  }

  bool _outline;
  set outline(bool value) {
    if (value == _outline) return;
    _outline = value;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _glide.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _glide.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    final RenderBox? target = _glide.target;
    if (target == null || !_contains(target)) return;
    final Rect rect = MatrixUtils.transformRect(
      target.getTransformTo(this),
      Offset.zero & target.size,
    ).shift(offset);
    final RRect shape = RRect.fromRectAndRadius(
      rect,
      Radius.circular(math.min(12, rect.shortestSide / 2)),
    );
    context.canvas.drawRRect(
      _outline ? shape.deflate(1) : shape,
      _outline
          ? (Paint()
              ..color = _color
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2)
          : (Paint()..color = _color.withValues(alpha: 0.1)),
    );
  }

  bool _contains(RenderBox box) {
    if (!box.attached || !box.hasSize) return false;
    RenderObject? node = box;
    while (node != null && !identical(node, this)) {
      node = node.parent;
    }
    return node != null;
  }
}

/// 按住按钮打开的一整块面板（底部弹层、墨水屏菜单）：第一帧就接手按着的手指。
class FushiHeldFingerSurface extends StatefulWidget {
  const FushiHeldFingerSurface({required this.child, super.key});

  final Widget child;

  @override
  State<FushiHeldFingerSurface> createState() => _FushiHeldFingerSurfaceState();
}

class _FushiHeldFingerSurfaceState extends State<FushiHeldFingerSurface> {
  late final FushiFingerGlide _glide = FushiFingerGlide(
    onTargetChanged: () => fushiSelectionHaptic(context),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _glide.start(context);
  }

  @override
  void dispose() {
    _glide.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FushiFingerGlideArea(glide: _glide, child: widget.child);
}
