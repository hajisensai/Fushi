import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// 一根弹簧的手感：[response] 是无阻尼时走完一个周期的秒数（越小越快），
/// [damping] 是阻尼比（1 = 不回弹，越小越弹）。
@immutable
class FushiSpring {
  const FushiSpring(this.response, this.damping)
    : assert(response > 0),
      assert(damping > 0);

  final double response;
  final double damping;

  double get angularFrequency => 2 * math.pi / response;

  @override
  bool operator ==(Object other) =>
      other is FushiSpring &&
      other.response == response &&
      other.damping == damping;

  @override
  int get hashCode => Object.hash(response, damping);

  @override
  String toString() => 'FushiSpring($response, $damping)';
}

/// 全库只用这几组弹簧，不另立时长常量。
abstract final class FushiSprings {
  /// 跟手：拖着东西走的时候。
  static const FushiSpring follow = FushiSpring(0.10, 0.80);

  /// 前沿：选中团先到的那一边。
  static const FushiSpring lead = FushiSpring(0.20, 0.84);

  /// 后沿：选中团追上来的那一边。
  static const FushiSpring trail = FushiSpring(0.38, 0.68);

  /// 变形：身体换形状、面板长出来。
  static const FushiSpring morph = FushiSpring(0.34, 0.74);

  /// 松手回弹。
  static const FushiSpring release = FushiSpring(0.30, 0.42);

  /// 翻书：打开、合上一整页。
  static const FushiSpring page = FushiSpring(0.52, 0.84);

  /// 安静模式：墨水屏与「减弱动态效果」下，所有弹簧都换成这一根。
  static const FushiSpring quiet = FushiSpring(0.12, 1);
}

/// 一个被弹簧拉着走的数。随时可以换目标，速度会保留下来。
///
/// 每一步用阻尼振子的解析解推进，所以结果只取决于过去了多久，
/// 与刷新率、掉帧无关，也不会因为一步太长而发散。
class SpringValue {
  SpringValue(double value, this.spring, {this.tolerance = 0.01})
    : _value = value,
      _target = value;

  FushiSpring spring;

  /// 离目标多近算停下（速度按每秒这个量的 10 倍判）。
  final double tolerance;

  double _value;
  double _velocity = 0;
  double _target;
  VoidCallback? _onWake;

  double get value => _value;
  double get velocity => _velocity;
  double get target => _target;

  bool get isResting =>
      _velocity.abs() < tolerance * 10 && (_value - _target).abs() < tolerance;

  /// 由持有它的驱动器挂上：值被改动时叫醒驱动器。
  // ignore: use_setters_to_change_properties
  void attach(VoidCallback onWake) => _onWake = onWake;

  /// 换目标。不给 [velocity] 就沿用当前速度。
  void animateTo(double target, {double? velocity}) {
    _target = target;
    if (velocity != null) _velocity = velocity;
    if (!isResting) _onWake?.call();
  }

  /// 直接落在 [value]，不走动画。
  void jumpTo(double value) {
    if (_value == value && _target == value && _velocity == 0) return;
    _value = value;
    _target = value;
    _velocity = 0;
    _onWake?.call();
  }

  /// 推它一把，目标不变。
  void kick(double impulse) {
    _velocity += impulse;
    if (!isResting) _onWake?.call();
  }

  /// 走 [dt] 秒，返回是否还在动。[override] 不为空时按它的手感走。
  bool advance(double dt, {FushiSpring? override}) {
    if (dt <= 0) return !isResting;
    final FushiSpring s = override ?? spring;
    final double w = s.angularFrequency;
    final double z = s.damping;
    final double x0 = _value - _target;
    final double v0 = _velocity;
    final double x;
    final double v;
    if (z < 1) {
      final double wd = w * math.sqrt(1 - z * z);
      final double e = math.exp(-z * w * dt);
      final double c = math.cos(wd * dt);
      final double n = math.sin(wd * dt);
      final double b = (v0 + z * w * x0) / wd;
      x = e * (x0 * c + b * n);
      v = e * (v0 * c - (z * w * b + wd * x0) * n);
    } else if (z == 1) {
      final double e = math.exp(-w * dt);
      final double b = v0 + w * x0;
      x = e * (x0 + b * dt);
      v = e * (v0 - w * b * dt);
    } else {
      final double q = w * math.sqrt(z * z - 1);
      final double r1 = -z * w + q;
      final double r2 = -z * w - q;
      final double c2 = (v0 - r1 * x0) / (r2 - r1);
      final double c1 = x0 - c2;
      final double e1 = math.exp(r1 * dt);
      final double e2 = math.exp(r2 * dt);
      x = c1 * e1 + c2 * e2;
      v = c1 * r1 * e1 + c2 * r2 * e2;
    }
    _value = _target + x;
    _velocity = v;
    if (isResting) {
      _value = _target;
      _velocity = 0;
      return false;
    }
    return true;
  }
}
