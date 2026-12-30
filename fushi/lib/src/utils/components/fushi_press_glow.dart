// 点按光效：光从手指按下的地方散开、跟着手指走，松手淡出。
//
// 数值移植自 mochi-compose（Apache-2.0，https://github.com/feice11/mochi-compose）的
// effect/glow/MochiGlow.kt。只用于 Fushi 设计（非墨水屏），由 `FushiElasticPress` 与
// `fushi_solid_controls.dart` 的滑块使用。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:fushi/src/utils/components/fushi_spring_value.dart';

/// 一次按压的光：位置、半径、强度各一根弹簧，由宿主的 Ticker 推进。
class FushiPressGlow {
  final FushiSpringValue _x = FushiSpringValue();
  final FushiSpringValue _y = FushiSpringValue();
  final FushiSpringValue _radius = FushiSpringValue();
  final FushiSpringValue _strength = FushiSpringValue();
  Offset _finger = Offset.zero;
  double _reach = 40;
  bool _held = false;

  static const int _stops = 12;
  static const double _stopStep = 0.16;

  /// 整体权重与光心浓度。
  static const double _weight = 0.28 * 0.85;

  /// 光强，0..1。
  double get strength => _strength.value.clamp(0.0, 1.0);
  bool get visible => strength > 0.002;

  /// 光能铺到的半径：小按钮至少 40，大面至多 160。
  static double reachOf(Size size) =>
      (size.shortestSide * 1.2 + size.longestSide * 0.15).clamp(40.0, 160.0);

  void press(Offset at, Size size) {
    _reach = reachOf(size);
    if (!visible) {
      _x.jump(at.dx);
      _y.jump(at.dy);
    }
    _radius.jump(_reach * 0.35);
    _finger = at;
    _held = true;
  }

  void move(Offset at) => _finger = at;

  void release() => _held = false;

  void clear() {
    _held = false;
    _strength.jump(0);
  }

  /// 推进 [dt] 秒；返回是否还要继续跑（按住不动、停稳了就不用）。
  bool tick(double dt) {
    _strength.step(_held ? 1 : 0, dt, response: _held ? 0.2 : 0.5, damping: 1);
    _radius.step(_reach, dt, response: 0.6, damping: 1);
    _x.step(_finger.dx, dt, response: 0.32, damping: 0.78);
    _y.step(_finger.dy, dt, response: 0.32, damping: 0.78);
    if (!_held) return visible;
    final bool a = _strength.settle(1);
    final bool b = _radius.settle(_reach, 0.05);
    final bool c = _x.settle(_finger.dx, 0.05);
    final bool d = _y.settle(_finger.dy, 0.05);
    return !(a && b && c && d);
  }

  /// 以控件左上角为原点的光；用 [BlendMode.srcATop] 叠在控件上，光只落在控件画过的
  /// 像素里，不需要知道控件的形状。
  ui.Shader shader(Brightness brightness) {
    final double peak =
        (brightness == Brightness.dark ? 0.22 : 0.3) * _weight * strength;
    return ui.Gradient.radial(
      Offset(_x.value, _y.value),
      math.max(1, _radius.value * _stopStep * (_stops - 1)),
      <Color>[
        for (int i = 0; i < _stops; i++)
          Color.fromRGBO(
            255,
            255,
            255,
            i == _stops - 1
                ? 0
                : peak * math.exp(-math.pow(i * _stopStep, 3) * 1.6),
          ),
      ],
      <double>[for (int i = 0; i < _stops; i++) i / (_stops - 1)],
    );
  }
}
