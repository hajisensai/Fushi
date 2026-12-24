import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/gestures.dart';
import 'package:fushi/src/utils/components/fushi_haptics.dart';
import 'package:material_ui/material_ui.dart';

// 按住触发器打开菜单、手指不抬滑到某项松开即选（iOS 菜单按钮的手感）。与设计系统
// 无关：这里只管手指归谁，菜单怎么画由 [showFushiMenu] / [FushiGlassMenu] 定。
//
// 分两半：
// - 触发器用 [FushiMenuPressHold] 包住，按住即开；
// - 菜单打开时向 [FushiHeldFinger] 认领此刻按着的手指，之后由它滑选。行上长按弹出的
//   菜单（右键菜单一类）不用包，打开时一样认领得到。

/// 按多久算「按住」。要短于 [Tooltip] 的 500 ms：同一枚按钮上先到点的赢，长按不再弹
/// 名称。这是等待时长，不是运动，所以不在 `FushiMotion` 里。
const Duration kFushiMenuPressHoldDelay = Duration(milliseconds: 300);

/// 此刻唯一按着屏幕、按下后还没挪开的手指（触摸 / 触控笔）。
///
/// 菜单是路由时，[Navigator] 在 push 里会把按着的指针全部取消，手指后面的移动与抬起
/// 就再也收不到。[keepDuring] 让这一根在 push 期间不被取消；取消由
/// [FushiHeldFingerBinding] 拦下，没有装它的 binding（integration_test）照常取消，
/// 菜单仍能按住打开，只是滑不了。
class FushiHeldFinger {
  FushiHeldFinger._();

  static final FushiHeldFinger instance = FushiHeldFinger._();

  final Set<int> _down = <int>{};
  int? _pointer;
  Offset _origin = Offset.zero;
  int? _kept;

  /// 按着的手指；没有、不止一根、或已经挪开时为 null。
  int? get pointer => _down.length == 1 ? _pointer : null;

  /// 它按下的位置（全局逻辑坐标）。
  Offset get origin => _origin;

  /// 执行 [push]，期间 [pointer] 不被取消。
  T keepDuring<T>(T Function() push) {
    _kept = pointer;
    try {
      return push();
    } finally {
      _kept = null;
    }
  }

  void _observe(PointerEvent event) {
    switch (event) {
      case PointerDownEvent():
        if (!_isFinger(event.kind)) return;
        _down.add(event.pointer);
        _pointer = event.pointer;
        _origin = event.position;
      case PointerMoveEvent():
        if (event.pointer == _pointer &&
            (event.position - _origin).distance > kTouchSlop) {
          _pointer = null;
        }
      case PointerUpEvent() || PointerCancelEvent():
        _down.remove(event.pointer);
        if (event.pointer == _pointer) _pointer = null;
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
    _kept = null;
  }
}

/// 给 [FushiHeldFinger] 供数，并在 [FushiHeldFinger.keepDuring] 期间拦下取消。
mixin FushiHeldFingerBinding on GestureBinding {
  @override
  void dispatchEvent(PointerEvent event, HitTestResult? hitTestResult) {
    // 先记再分发：抬手触发的点击在分发里就会打开菜单，那时手指已经不在了。
    FushiHeldFinger.instance._observe(event);
    super.dispatchEvent(event, hitTestResult);
  }

  @override
  void cancelPointer(int pointer) {
    if (pointer == FushiHeldFinger.instance._kept) return;
    super.cancelPointer(pointer);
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
    super.key,
  });

  final VoidCallback? onOpen;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final VoidCallback? open = onOpen;
    return RawGestureDetector(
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
