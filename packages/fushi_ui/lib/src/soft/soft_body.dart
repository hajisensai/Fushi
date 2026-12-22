import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// 身体的一块。相邻的块会融在一起，离远了就拉丝、断开。
@immutable
class SoftBlob {
  const SoftBlob({
    required this.center,
    required this.halfWidth,
    required this.halfHeight,
    required this.color,
    this.radius = 999,
    this.rotation = 0,
  });

  SoftBlob.rect(Rect rect, {required this.color, this.radius = 999})
    : center = rect.center,
      halfWidth = rect.width / 2,
      halfHeight = rect.height / 2,
      rotation = 0;

  final Offset center;
  final double halfWidth;
  final double halfHeight;
  final Color color;

  /// 圆角，超过短边一半就是胶囊。
  final double radius;
  final double rotation;

  bool get isEmpty => halfWidth <= 0 || halfHeight <= 0;

  Rect get bounds {
    final double c = math.cos(rotation).abs();
    final double s = math.sin(rotation).abs();
    return Rect.fromCenter(
      center: center,
      width: 2 * (halfWidth * c + halfHeight * s),
      height: 2 * (halfWidth * s + halfHeight * c),
    );
  }
}

/// 嵌在身体里的一团：选中的地方、开关的珠子。[lobes] 大于 0 时是花瓣形，
/// 每个模块一个瓣数，靠形状就能认出来。
@immutable
class SoftCore {
  const SoftCore({
    required this.rect,
    required this.color,
    this.radius = 999,
    this.lobes = 0,
    this.lobeDepth = 0,
    this.phase = 0,
    this.opacity = 1,
  });

  final Rect rect;
  final Color color;
  final double radius;
  final int lobes;
  final double lobeDepth;
  final double phase;
  final double opacity;

  Path toPath() {
    if (lobes == 0 || lobeDepth <= 0.05) {
      final double r = math.min(radius, rect.shortestSide / 2);
      return Path()..addRSuperellipse(RSuperellipse.fromRectXY(rect, r, r));
    }
    const int steps = 96;
    final Path path = Path();
    for (int i = 0; i < steps; i++) {
      final double a = i / steps * 2 * math.pi;
      final double k = lobeDepth * math.cos(lobes * a + phase);
      final Offset p =
          rect.center +
          Offset(
            (rect.width / 2 + k) * math.cos(a),
            (rect.height / 2 + k) * math.sin(a),
          );
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    return path..close();
  }
}

/// 身上的斑点：进度、句子位置、剩余数量都用它。
@immutable
class SoftSpot {
  const SoftSpot(this.center, this.radius, this.color);

  final Offset center;
  final double radius;
  final Color color;
}

/// 某一帧里一个完整的身体。只是数据，由控件按当前弹簧的值现算。
@immutable
class SoftBody {
  const SoftBody({
    required this.blobs,
    this.cores = const <SoftCore>[],
    this.spots = const <SoftSpot>[],
    this.goo = 16,
    this.dentAt = Offset.zero,
    this.dentDepth = 0,
    this.dentRadius = 24,
    this.ripple = 0,
    this.ripplePhase = 0,
    this.lift = 5,
    this.opacity = 1,
    this.focus = 0,
    this.focusRect,
  });

  /// 着色器一次能融的块数。
  static const int maxBlobs = 12;

  final List<SoftBlob> blobs;
  final List<SoftCore> cores;
  final List<SoftSpot> spots;

  /// 融合半径：越大越黏。
  final double goo;

  final Offset dentAt;

  /// 正数是按下去的坑，负数是迎着指针鼓起来。
  final double dentDepth;
  final double dentRadius;

  final double ripple;
  final double ripplePhase;

  /// 离纸面多高，决定影子。
  final double lift;
  final double opacity;

  /// 键盘 / 手柄焦点环，0 到 1，画在 [focusRect] 外面。
  final double focus;
  final Rect? focusRect;

  Rect get bounds {
    Rect? r;
    for (final SoftBlob b in blobs) {
      if (b.isEmpty) continue;
      r = r?.expandToInclude(b.bounds) ?? b.bounds;
    }
    return r ?? Rect.zero;
  }
}
