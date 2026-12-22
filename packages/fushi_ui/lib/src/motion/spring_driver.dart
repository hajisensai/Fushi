import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'package:fushi_ui/src/motion/fushi_spring.dart';

/// 一组弹簧的驱动器：有一根在动就每帧推进并通知重绘，全部停下就把 ticker 关掉，
/// 之后一帧都不画。每个控件自己持有一个，随控件销毁。
class SpringDriver extends ChangeNotifier {
  SpringDriver(TickerProvider vsync) {
    _ticker = vsync.createTicker(_tick);
  }

  late final Ticker _ticker;
  final List<SpringValue> _values = <SpringValue>[];
  Duration _last = Duration.zero;
  bool _disposed = false;
  bool _woken = false;

  /// 安静模式：忽略各自的手感，统一用 [FushiSprings.quiet]。
  bool quiet = false;

  /// 弹簧都停了也继续走帧，给「按住就一直在数」这类手势用；松手必须关掉。
  bool get held => _held;
  bool _held = false;
  set held(bool value) {
    _held = value;
    if (value) wake();
  }

  /// 这一帧过去了多少秒。
  double get frameTime => _frameTime;
  double _frameTime = 0;

  bool get isAnimating => _ticker.isActive;

  SpringValue create(
    double value,
    FushiSpring spring, {
    double tolerance = 0.01,
  }) {
    final SpringValue v = SpringValue(value, spring, tolerance: tolerance)
      ..attach(wake);
    _values.add(v);
    return v;
  }

  /// 不再用的弹簧要还回来，否则会一直被推进。
  void remove(SpringValue value) => _values.remove(value);

  /// 有东西变了（弹簧之外的输入也可以叫它），至少再画一帧。
  void wake() {
    if (_disposed) return;
    _woken = true;
    if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final double dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    _frameTime = dt;
    _woken = false;
    bool moving = false;
    for (final SpringValue v in _values) {
      if (v.advance(dt, override: quiet ? FushiSprings.quiet : null)) {
        moving = true;
      }
    }
    notifyListeners();
    // 监听者可能刚在这一帧里又拨动了弹簧，那就不能停。
    if (!moving && !_held && !_woken && _ticker.isActive) _ticker.stop();
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker.dispose();
    super.dispose();
  }
}
