import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/gestures.dart'
    show kMaxFlingVelocity, kMinFlingVelocity;

/// 触控板两指手势（Flutter 的 PointerPanZoom 序列）转给 WebView2 的方式。
enum TrackpadGestureKind { scroll, pinch }

/// 一次 PanZoomUpdate 应转发的内容。
class TrackpadGestureOutput {
  const TrackpadGestureOutput.scroll(Offset delta)
    : kind = TrackpadGestureKind.scroll,
      scrollDelta = delta,
      pinchWheelDelta = 0;

  const TrackpadGestureOutput.pinch(double wheelDelta)
    : kind = TrackpadGestureKind.pinch,
      scrollDelta = Offset.zero,
      pinchWheelDelta = wheelDelta;

  final TrackpadGestureKind kind;

  /// [TrackpadGestureKind.scroll]：逻辑像素滚动量。
  final Offset scrollDelta;

  /// [TrackpadGestureKind.pinch]：Ctrl+滚轮的 deltaY，Chromium 口径
  /// `-100·ln(本次缩放比)`，页面按 `exp(-deltaY/100)` 还原比例。
  final double pinchWheelDelta;
}

/// 一次触控板手势只归一种语义：滚动或捏合。
///
/// BUG-2758：精密触控板的两指手势在 Flutter 里是同时带 `panDelta` 与 `scale`
/// 的 PointerPanZoomUpdate。此前只把 `panDelta` 当普通滚轮转给 WebView2、
/// `scale` 整个丢掉——两指捏合时指尖中点的抖动被当成上下滚动，缩放却永远到
/// 不了页面（条漫里「捏合变成上下滑」，跨页模式下还会被滚轮翻页）。
///
/// 真浏览器（Chromium + DirectManipulation）的做法：捏合合成为带 Ctrl 的滚轮，
/// 且捏合期间不再滚动。这里同口径：缩放偏离 1 超过 [pinchScaleThreshold]
/// 即判为捏合，此后到手势结束只发缩放、不发平移。
///
/// 反馈 SUsLYAlCJF（查词弹窗用触控板几乎滑不动、慢滑完全不动）：引擎报的 `scale`
/// 是**自手势开始的累计值**，两指慢慢滑一段长距离时两指间距会缓慢漂移，累计 3%
/// 只要零点几毫米。旧判据在手势的**任何时刻**越过阈值都改判捏合，于是一次本来
/// 明明是滚动的慢滑中途被锁成捏合——此后平移全部丢弃（只剩 Ctrl+滚轮，弹窗
/// popup.js 对它直接 return），表现就是「滑不动」。分类必须在手势开头一次定死：
/// 平移先走过 [scrollLockPanDistance] 而缩放仍在阈值内 = 本次手势是滚动，之后
/// 缩放怎么漂都不再改判；缩放先越过阈值 = 捏合（BUG-2758 的起手照旧不丢）。
class TrackpadGestureRouter {
  /// 两指滚动时 DirectManipulation 报的 scale 恒在 1 附近，捏合一开始就
  /// 明显偏离；3% 足以滤掉滚动抖动，又不至于吃掉捏合的起手。
  static const double pinchScaleThreshold = 0.03;

  /// 尚未分类时，平移累计走过这么多逻辑像素（缩放仍在阈值内）就锁定为滚动。
  /// 捏合时指尖中点基本不动，起手阶段平移远到不了这个量，缩放早已越过阈值。
  static const double scrollLockPanDistance = 8.0;

  /// 滚动主轴导轨（Scroll Rail）锁定阈值：平移累计满此距离后按轴比锁定主轴，
  /// 滤除双指自然斜推时的副轴抖动（对齐 Windows DirectManipulation RAILS_X/Y 与
  /// Chromium 触控板滚动导轨，同时避免 WebView2 合成模式下同帧连发 HORIZONTAL_WHEEL
  /// 与 WHEEL 时把纵向滚轮合并吞成横向 deltaX 的底层缺陷）。
  static const double railLockDistance = 4.0;

  /// 主轴与副轴位移比达到此倍率（约 ±33.7° 锥角内）即锁定为纯纵向或纯横向导轨；
  /// 介于中间的刻意 ~45° 斜向拖拽进入自由二维平移。
  static const double railAxisRatio = 1.5;

  /// 已锁主轴后，若用户不抬手直接大幅转向副轴（副轴帧增量 > 2×主轴且累计满此距离），
  /// 解除单轴导轨切入自由二维平移，兼顾放大网页 / 宽表格的二维漫游。
  static const double railBreakoutDistance = 24.0;

  _TrackpadGesturePhase _phase = _TrackpadGesturePhase.undecided;
  _TrackpadScrollRail _rail = _TrackpadScrollRail.undecided;
  bool _allowPinch = true;
  Offset _undecidedPan = Offset.zero;
  Offset _railSamplePan = Offset.zero;
  double _railBreakoutAccum = 0.0;
  double _pinchBaseScale = 1.0;

  bool get isPinching => _phase == _TrackpadGesturePhase.pinch;

  /// PointerPanZoomStart：新手势开始。[allowPinch] 为 false（如查词弹窗
  /// `supportZoom: false`）时直接锁定为滚动，绝不把双指滑动误锁成捏合。
  void start({bool allowPinch = true}) {
    _allowPinch = allowPinch;
    _phase = allowPinch
        ? _TrackpadGesturePhase.undecided
        : _TrackpadGesturePhase.scroll;
    _rail = _TrackpadScrollRail.undecided;
    _undecidedPan = Offset.zero;
    _railSamplePan = Offset.zero;
    _railBreakoutAccum = 0.0;
    _pinchBaseScale = 1.0;
  }

  /// PointerPanZoomUpdate。[scale] 是自手势开始的累计缩放。
  TrackpadGestureOutput update({
    required Offset panDelta,
    required double scale,
  }) {
    if (_phase == _TrackpadGesturePhase.undecided) _classify(panDelta, scale);
    if (_phase != _TrackpadGesturePhase.pinch) {
      return TrackpadGestureOutput.scroll(_applyScrollRail(panDelta));
    }
    // 基准在判定前恒为 1，越过阈值那一下把已攒的缩放一次交出去，起手不丢。
    final double ratio = scale / _pinchBaseScale;
    _pinchBaseScale = scale;
    if (!(ratio > 0) || !ratio.isFinite) {
      return const TrackpadGestureOutput.pinch(0);
    }
    return TrackpadGestureOutput.pinch(-100.0 * math.log(ratio));
  }

  Offset _applyScrollRail(Offset panDelta) {
    if (panDelta == Offset.zero) return Offset.zero;
    if (_rail == _TrackpadScrollRail.undecided) {
      _railSamplePan += panDelta;
      if (_railSamplePan.distance >= railLockDistance) {
        final double ax = _railSamplePan.dx.abs();
        final double ay = _railSamplePan.dy.abs();
        if (ay >= ax * railAxisRatio) {
          _rail = _TrackpadScrollRail.vertical;
        } else if (ax >= ay * railAxisRatio) {
          _rail = _TrackpadScrollRail.horizontal;
        } else {
          _rail = _TrackpadScrollRail.free;
        }
      } else {
        // 起手尚未满 4px 时按当帧主轴单轴投递，既不丢起手首帧位移，又避免首拍混发双轴。
        return panDelta.dy.abs() >= panDelta.dx.abs()
            ? Offset(0.0, panDelta.dy)
            : Offset(panDelta.dx, 0.0);
      }
    }

    switch (_rail) {
      case _TrackpadScrollRail.vertical:
        final double ax = panDelta.dx.abs();
        final double ay = panDelta.dy.abs();
        if (ax > ay * 2.0) {
          _railBreakoutAccum += ax;
          if (_railBreakoutAccum >= railBreakoutDistance) {
            _rail = _TrackpadScrollRail.free;
            return panDelta;
          }
        } else {
          _railBreakoutAccum = math.max(0.0, _railBreakoutAccum - ay);
        }
        return Offset(0.0, panDelta.dy);
      case _TrackpadScrollRail.horizontal:
        final double ax = panDelta.dx.abs();
        final double ay = panDelta.dy.abs();
        if (ay > ax * 2.0) {
          _railBreakoutAccum += ay;
          if (_railBreakoutAccum >= railBreakoutDistance) {
            _rail = _TrackpadScrollRail.free;
            return panDelta;
          }
        } else {
          _railBreakoutAccum = math.max(0.0, _railBreakoutAccum - ax);
        }
        return Offset(panDelta.dx, 0.0);
      case _TrackpadScrollRail.free:
      case _TrackpadScrollRail.undecided:
        return panDelta;
    }
  }

  void _classify(Offset panDelta, double scale) {
    if (!_allowPinch) {
      _phase = _TrackpadGesturePhase.scroll;
      return;
    }
    if ((scale - 1.0).abs() >= pinchScaleThreshold) {
      _phase = _TrackpadGesturePhase.pinch;
      return;
    }
    _undecidedPan += panDelta;
    if (_undecidedPan.distance >= scrollLockPanDistance) {
      _phase = _TrackpadGesturePhase.scroll;
    }
  }
}

enum _TrackpadGesturePhase { undecided, scroll, pinch }

enum _TrackpadScrollRail { undecided, vertical, horizontal, free }

/// 纯基于事件时间戳的触控板平移速度采样器。
///
/// 不用 Flutter [VelocityTracker] 的原因：`VelocityTracker.getVelocityEstimate` 内部
/// 用真实挂钟 `Stopwatch`（`_sinceLastSample`）写死了 40ms 停手断崖——只要最后一次
/// `PanZoomUpdate` 到 `PanZoomEnd` 之间经历一次 >40ms 的 UI/栅格帧，或 Windows
/// `DirectManipulation` 从 `RUNNING` 切 `INERTIA` 判抬手耗时 45–85ms，速度就被无条件
/// 归零，导致真机双指快划抬手时大量丢失惯性（「划不动 / 甩不动」）。
///
/// 这里完全以事件自身的 [Duration] 时间戳为准，在最近 [sampleHorizon] 窗口内按指数近因
/// 权重（[recencyDecaySeconds]）求加权速度 `Σ(w·Δp) / Σ(w·Δt)`：
///   * 匀速滑动下即便 HID 采样间隔抖动也严格还原真实速度，不放大短间隔噪声；
///   * 抬手前加速轻拂紧跟末段指尖速度，抬手前减速停稳则自然压低到门限以下；
///   * 停手超时完全按 `endTime - latest.time > TrackpadFling.stationaryStopThreshold`
///     判定，不受宿主帧耗时干扰。
class TrackpadVelocityTracker {
  /// 参与速度估算的最近采样窗口。
  static const Duration sampleHorizon = Duration(milliseconds: 90);

  /// 近期样本的指数衰减时间常数（秒）。
  static const double recencyDecaySeconds = 0.035;

  static const int _maxSamples = 24;
  static const double _minWindowSeconds = 0.008;

  final List<({Duration time, Offset position})> _samples =
      <({Duration time, Offset position})>[];

  void reset(Duration time, [Offset position = Offset.zero]) {
    _samples
      ..clear()
      ..add((time: time, position: position));
  }

  void addPosition(Duration time, Offset position) {
    if (_samples.isNotEmpty) {
      final ({Duration time, Offset position}) last = _samples.last;
      if (time < last.time) {
        reset(time, position);
        return;
      }
      if (time == last.time) {
        _samples[_samples.length - 1] = (time: time, position: position);
        return;
      }
    }
    _samples.add((time: time, position: position));
    if (_samples.length > _maxSamples) {
      _samples.removeRange(0, _samples.length - _maxSamples);
    }
  }

  Offset velocityAt(Duration endTime) {
    if (_samples.length < 2) return Offset.zero;
    final ({Duration time, Offset position}) latest = _samples.last;
    if (endTime > latest.time &&
        endTime - latest.time > TrackpadFling.stationaryStopThreshold) {
      return Offset.zero;
    }
    final Duration cutoff = latest.time > sampleHorizon
        ? latest.time - sampleHorizon
        : Duration.zero;

    Offset weightedDelta = Offset.zero;
    double weightedDt = 0.0;
    double rawWindowDt = 0.0;
    for (int i = _samples.length - 1; i >= 1; i--) {
      final ({Duration time, Offset position}) curr = _samples[i];
      final ({Duration time, Offset position}) prev = _samples[i - 1];
      if (curr.time <= cutoff && rawWindowDt > 0.0) break;
      final double dt =
          (curr.time - prev.time).inMicroseconds /
          Duration.microsecondsPerSecond;
      if (dt <= 0.0) continue;
      final double age =
          (latest.time - prev.time).inMicroseconds /
              (2.0 * Duration.microsecondsPerSecond) +
          (latest.time - curr.time).inMicroseconds /
              (2.0 * Duration.microsecondsPerSecond);
      final double weight = math.exp(-age / recencyDecaySeconds);
      weightedDelta += (curr.position - prev.position) * weight;
      weightedDt += dt * weight;
      rawWindowDt += dt;
      if (prev.time <= cutoff) break;
    }
    if (weightedDt <= 1e-6) return Offset.zero;
    // 单次极短间隔（< 8ms）按最小窗口折算，防止突发双包时间戳贴近把速度异常放大。
    final double scale = rawWindowDt < _minWindowSeconds
        ? (rawWindowDt / _minWindowSeconds)
        : 1.0;
    return (weightedDelta / weightedDt) * scale;
  }
}

/// 触控板两指滚动松手后的惯性（反馈 2026-10-19：笔记本触控板在查词弹窗里滚动
/// 「卡卡的」，浏览器扩展里的同一份弹窗就不卡）。
///
/// Windows 引擎的 DirectManipulation 在惯性阶段（`during_inertia_`）**不再发**
/// PointerPanZoomUpdate，WebView 的 Listener 此前只转发手指实际走过的平移，一松手就
/// 急停；改用精密触控板标准指数衰减曲线 `v(t) = v0 · exp(-t / τ)`（对齐 Windows
/// DirectManipulation / Chromium 浏览器触控板惯性手感，而非手机触屏的高摩擦急停曲线），
/// 增量照旧走滚轮通道交给页面。
class TrackpadFling {
  TrackpadFling._(Offset velocity, Duration lead)
    : _velocity = velocity,
      _speed = velocity.distance,
      _lead = lead;

  /// 精密触控板指数衰减时间常数（秒）：与桌面浏览器 / DirectManipulation 惯性滑行尾段对齐。
  static const double timeConstantSeconds = 0.325;

  /// 瞬时速度低于此值（逻辑 px/s，144Hz 下每帧不足 0.09px）时收尾停下，不拖泥带水。
  static const double minStopSpeed = 12.0;

  /// 松手前最后一次平移更新距 `PointerPanZoomEnd` 超过此时长，视为手指已在触控板上
  /// 停稳再抬起，不起惯性。取 120ms：既容纳 Windows DirectManipulation 正常抬手状态切换
  /// 的 35–90ms 固件延迟（避免正常快划被误判停手），又在用户停指阅读 ≥120ms 后抬手时干净
  /// 抑制幽灵惯性。
  static const Duration stationaryStopThreshold = Duration(milliseconds: 120);

  /// Ticker 首拍的 `elapsed` 恒为 0；惯性启动时前移一帧避免抬手首帧原地不动。
  static const Duration defaultFrameLead = Duration(milliseconds: 16);

  /// [velocity] 低于 [kMinFlingVelocity] 视为「停下来再抬手」，不起惯性（返回
  /// null）；高于 [kMaxFlingVelocity] 截断，与 Flutter 拖拽手势同口径。
  static TrackpadFling? fromVelocity(
    Offset velocity, {
    Duration lead = Duration.zero,
  }) {
    final double speed = velocity.distance;
    if (!speed.isFinite || speed < kMinFlingVelocity) return null;
    if (speed > kMaxFlingVelocity) {
      velocity = velocity * (kMaxFlingVelocity / speed);
    }
    return TrackpadFling._(velocity, lead);
  }

  final Offset _velocity;
  final double _speed;
  final Duration _lead;
  Offset _emitted = Offset.zero;

  /// 惯性开始后 [elapsed] 时刻应补发的平移增量（与 PanZoomUpdate.panDelta 同号
  /// 同单位）；惯性已结束返回 null。
  Offset? step(Duration elapsed) {
    final double t =
        (elapsed + _lead).inMicroseconds / Duration.microsecondsPerSecond;
    final double decay = math.exp(-t / timeConstantSeconds);
    if (_speed * decay < minStopSpeed) return null;
    final Offset position = _velocity * (timeConstantSeconds * (1.0 - decay));
    final Offset delta = position - _emitted;
    _emitted = position;
    return delta;
  }
}
