import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:fushi_ui/src/foundation/fushi_ui_theme.dart';
import 'package:fushi_ui/src/motion/fushi_spring.dart';
import 'package:fushi_ui/src/motion/spring_driver.dart';
import 'package:fushi_ui/src/soft/soft_touch.dart';

/// 所有软体控件共用的底子：一个驱动器、一份触感、一个焦点环，
/// 以及指针 / 键盘 / 手柄 / 读屏的接线。
mixin SoftControlState<T extends StatefulWidget>
    on State<T>, SingleTickerProviderStateMixin<T> {
  late final SpringDriver driver = SpringDriver(this);
  late final SoftTouch touch = SoftTouch(driver);
  late final SpringValue focusRing = driver.create(
    0,
    FushiSprings.lead,
    tolerance: 0.004,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    driver.quiet = FushiUiTheme.stillOf(context);
  }

  @override
  void dispose() {
    driver.dispose();
    super.dispose();
  }

  bool get isRtl => Directionality.of(context) == TextDirection.rtl;

  /// 等宿主处理完这次操作再对齐到它给的值。宿主接受了就是空操作，
  /// 没接受就让控件自己回去。
  void settleAfterHost(VoidCallback settle) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) settle();
      })
      ..ensureVisualUpdate();
  }

  /// 接上焦点、快捷键与指针。[onActivate] 给回车 / 空格 / 手柄确认；
  /// [onStep] 给方向键（+1 / −1），不处理就留空，让焦点正常移走。
  Widget interactive({
    required Widget child,
    required bool enabled,
    VoidCallback? onActivate,
    void Function(int direction)? onStep,
    FocusNode? focusNode,
    bool autofocus = false,
  }) {
    return FocusableActionDetector(
      enabled: enabled,
      focusNode: focusNode,
      autofocus: autofocus,
      mouseCursor: enabled
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onShowFocusHighlight: (bool on) => focusRing.animateTo(on ? 1 : 0),
      shortcuts: onStep == null
          ? null
          : <ShortcutActivator, Intent>{
              const SingleActivator(LogicalKeyboardKey.arrowRight):
                  const _StepIntent(1),
              const SingleActivator(LogicalKeyboardKey.arrowLeft):
                  const _StepIntent(-1),
            },
      actions: <Type, Action<Intent>>{
        if (onActivate != null)
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              final Size? size = context.size;
              if (size != null) touch.pulse(size.center(Offset.zero));
              onActivate();
              return null;
            },
          ),
        if (onStep != null)
          _StepIntent: CallbackAction<_StepIntent>(
            onInvoke: (_StepIntent i) {
              onStep(i.direction);
              return null;
            },
          ),
      },
      child: MouseRegion(
        onHover: enabled ? _hover : null,
        onExit: enabled ? (_) => touch.hover(null) : null,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: enabled ? _down : null,
          onPointerMove: enabled ? _move : null,
          // 按着的时候被停用，松手也要能弹回来。
          onPointerUp: (_) => touch.release(),
          onPointerCancel: (_) => touch.release(),
          child: child,
        ),
      ),
    );
  }

  void _hover(PointerHoverEvent e) => touch.hover(e.localPosition);

  void _down(PointerDownEvent e) {
    if (e.buttons == kPrimaryButton) touch.press(e.localPosition);
  }

  void _move(PointerMoveEvent e) => touch.move(e.localPosition);
}

class _StepIntent extends Intent {
  const _StepIntent(this.direction);

  final int direction;
}
