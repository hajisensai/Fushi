import 'package:flutter/widgets.dart';

import 'package:fushi_ui/src/motion/fushi_spring.dart';
import 'package:fushi_ui/src/motion/spring_driver.dart';

/// 拉过头时的阻力：越拉越沉，最多拉出 [limit]。
double rubberBand(double distance, double limit) {
  final double d = distance.abs();
  return distance.sign * limit * (1 - 1 / (d / limit * 0.55 + 1));
}

/// 手指和表面之间的事：靠近时鼓起来迎，按下去是个坑，扯着走会拉长。
class SoftTouch {
  SoftTouch(SpringDriver driver)
    : depth = driver.create(0, FushiSprings.release),
      pullX = driver.create(0, FushiSprings.release),
      pullY = driver.create(0, FushiSprings.release),
      _driver = driver;

  final SpringDriver _driver;
  final SpringValue depth;
  final SpringValue pullX;
  final SpringValue pullY;

  Offset at = Offset.zero;
  Offset _origin = Offset.zero;
  bool _pressed = false;

  bool get pressed => _pressed;
  Offset get pull => Offset(pullX.value, pullY.value);

  void hover(Offset? position) {
    if (_pressed) return;
    if (position != null) at = position;
    depth.animateTo(position == null ? 0 : -1.8);
    _driver.wake();
  }

  void press(Offset position) {
    _pressed = true;
    _origin = position;
    at = position;
    depth
      ..spring = FushiSprings.follow
      ..animateTo(6);
  }

  void move(Offset position, {double limit = 18}) {
    if (!_pressed) return;
    at = position;
    for (final SpringValue v in <SpringValue>[pullX, pullY]) {
      v.spring = FushiSprings.follow;
    }
    pullX.animateTo(rubberBand(position.dx - _origin.dx, limit));
    pullY.animateTo(rubberBand(position.dy - _origin.dy, limit));
  }

  void release() {
    if (!_pressed) return;
    _pressed = false;
    for (final SpringValue v in <SpringValue>[depth, pullX, pullY]) {
      v
        ..spring = FushiSprings.release
        ..animateTo(0);
    }
  }

  /// 键盘 / 手柄按下：没有手指位置，从正中间弹一下。
  void pulse(Offset center) {
    at = center;
    depth
      ..spring = FushiSprings.release
      ..kick(150);
  }
}
