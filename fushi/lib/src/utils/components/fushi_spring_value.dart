import 'dart:math' as math;

/// 逐帧推进的弹簧：值 + 速度，目标和弹簧随时可换，换了从当前速度接着走。
///
/// 每一步都用阻尼振子的精确解，帧间隔多长都不会发散（掉帧、后台回来、测试里一次
/// pump 一秒）。给一个控件同时跑几根弹簧、共用一只 Ticker 的场合用；单根弹簧直接用
/// `AnimationController` + `FushiSpringSpec`。纯数值，与设计系统无关。
class FushiSpringValue {
  FushiSpringValue([this.value = 0]);

  double value;
  double velocity = 0;

  /// 朝 [target] 走 [dt] 秒。[response] = 无阻尼周期（秒），[damping] = 阻尼比
  /// （1 = 不回弹，大于 1 按 1 算）。
  double step(
    double target,
    double dt, {
    required double response,
    required double damping,
  }) => stepOmega(target, dt, omega: 2 * math.pi / response, damping: damping);

  /// 同 [step]，直接给角频率（= √刚度，质量 1）。
  double stepOmega(
    double target,
    double dt, {
    required double omega,
    required double damping,
  }) {
    final double x = value - target;
    final double z = damping.clamp(0.0, 1.0);
    final double decay = math.exp(-z * omega * dt);
    if (z < 0.9999) {
      final double wd = omega * math.sqrt(1 - z * z);
      final double b = (velocity + z * omega * x) / wd;
      final double c = math.cos(wd * dt);
      final double s = math.sin(wd * dt);
      value = target + decay * (x * c + b * s);
      velocity =
          decay * ((b * wd - z * omega * x) * c - (x * wd + z * omega * b) * s);
    } else {
      final double b = velocity + omega * x;
      value = target + decay * (x + b * dt);
      velocity = decay * (b - omega * (x + b * dt));
    }
    return value;
  }

  void jump(double to) {
    value = to;
    velocity = 0;
  }

  /// 停稳了就落到 [target] 上并返回 true。
  bool settle(double target, [double tolerance = 1e-3]) {
    if ((value - target).abs() > tolerance || velocity.abs() > tolerance * 20) {
      return false;
    }
    jump(target);
    return true;
  }
}
