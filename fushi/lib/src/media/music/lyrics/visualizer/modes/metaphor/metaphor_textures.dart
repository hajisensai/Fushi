/// 隐喻的固定贴图：融球 / 圆环的轮廓精灵、半调网点的一格、阈值噪点、砂纸颗粒和杂点。
/// folia 在显影着色器里逐像素算这些；这里一次画成小图（PictureRecorder → toImageSync），每帧只
/// 平铺 / 实例化，画面在 GPU 上合成。噪点和散列与 folia 着色器同一套式子（周期化以便平铺）。
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// 不带 sin 的散列（folia `hash`）：0..1。
double metaphorHash(double x, double y) {
  double qx = (x * 0.1031) % 1;
  double qy = (y * 0.1031) % 1;
  double qz = (x * 0.1031) % 1;
  final double d = qx * (qy + 33.33) + qy * (qz + 33.33) + qz * (qx + 33.33);
  qx += d;
  qy += d;
  qz += d;
  return ((qx + qy) * qz) % 1;
}

/// 值噪声（folia `vnoise`）；[period] 大于 0 时格点按它折回，贴图平铺无缝。
double metaphorValueNoise(double x, double y, [int period = 0]) {
  final double ix = x.floorToDouble();
  final double iy = y.floorToDouble();
  double fx = x - ix;
  double fy = y - iy;
  fx = fx * fx * (3 - 2 * fx);
  fy = fy * fy * (3 - 2 * fy);
  double ax = ix;
  double ay = iy;
  double bx = ix + 1;
  double by = iy + 1;
  if (period > 0) {
    ax = ax % period;
    ay = ay % period;
    bx = bx % period;
    by = by % period;
  }
  final double a = metaphorHash(ax, ay);
  final double b = metaphorHash(bx, ay);
  final double c = metaphorHash(ax, by);
  final double d = metaphorHash(bx, by);
  return _lerpNoise(a, b, c, d, fx, fy);
}

/// 值噪声四角的双线性插值（与 folia `vnoise` 同一式子、同一运算次序）。
double _lerpNoise(
  double a,
  double b,
  double c,
  double d,
  double fx,
  double fy,
) => (a + (b - a) * fx) + ((c + (d - c) * fx) - (a + (b - a) * fx)) * fy;

/// 世界共用的手抖位移场（folia 图形着色器里的 shake，未乘幅度）。
(double, double) metaphorShake(double x, double y, double t) {
  double sx =
      (math.sin(y * 1.7 + t * 0.35) + math.sin(x * 0.9 - t * 0.2)) * 0.5;
  double sy =
      (math.sin(x * 1.3 - t * 0.3) + math.sin(y * 1.1 + t * 0.25)) * 0.5;
  sx += 0.32 * math.sin(y * 7.1 + x * 2.3 + t * 0.6);
  sy += 0.32 * math.sin(x * 6.3 - y * 1.9 - t * 0.5);
  sx += 0.12 * (math.sin(y * 37.0 + x * 17.0) + math.sin(x * 53.0));
  sy += 0.12 * (math.sin(x * 41.0 - y * 13.0) + math.sin(y * 59.0));
  return (sx, sy);
}

/// 精灵的半径（像素）。
const double metaphorSpriteRadius = 128;
const double metaphorRingSpriteRadius = 256;

/// 半调一格的边长（像素）。
const double metaphorDotCell = 32;

double _smoothstep(double e0, double e1, double x) {
  final double t = ((x - e0) / (e1 - e0)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

/// 一张图集里所有的固定贴图。
class MetaphorTextures {
  MetaphorTextures._(
    this.blobCore,
    this.blobHalo,
    this.ringCore,
    this.ringHalo,
    this.dotCell,
    this.rough,
    this.grain,
    this.speck,
  );

  factory MetaphorTextures.create() => MetaphorTextures._(
    _radialSprite(metaphorSpriteRadius, (double r) {
      final double k = math.max(0, 1 - r * r);
      return math.min(1, k * k * k * 1.45);
    }, _evenStops(48)),
    _radialSprite(metaphorSpriteRadius, (double r) {
      final double k = math.max(0, 1 - r * r);
      return k * k;
    }, _evenStops(48)),
    _radialSprite(
      metaphorRingSpriteRadius,
      (double r) => 1 - _smoothstep(0.012, 0.03, (r - 0.88).abs()),
      _ringStops(),
    ),
    _radialSprite(
      metaphorRingSpriteRadius,
      (double r) => 1 - _smoothstep(0.02, 0.12, (r - 0.88).abs()),
      _ringStops(),
    ),
    _dotCellImage(),
    _grayTile(240, _roughValues(240)),
    _grayTile(250, _grainValues(250)),
    _speckTile(),
  );

  /// 融球：k³ × 1.45（封顶 1）和 k²，k = 1 − r²。
  final ui.Image blobCore;
  final ui.Image blobHalo;

  /// 圆环：0.88 处的细环带和它两边的一圈。
  final ui.Image ringCore;
  final ui.Image ringHalo;

  /// 半调的一格：α = 1 − (d / 0.58)²（只在圆点半径以内）。
  final ui.Image dotCell;

  /// 阈值噪点（灰度 0..1）。
  final ui.Image rough;

  /// 砂纸颗粒（叠加混合用的灰）。
  final ui.Image grain;

  /// 杂点（白点，透明底）。
  final ui.Image speck;

  void dispose() {
    for (final ui.Image i in <ui.Image>[
      blobCore,
      blobHalo,
      ringCore,
      ringHalo,
      dotCell,
      rough,
      grain,
      speck,
    ]) {
      i.dispose();
    }
  }
}

List<double> _evenStops(int n) => <double>[
  for (int i = 0; i < n; i++) i / (n - 1),
];

List<double> _ringStops() => <double>[
  0,
  0.2,
  0.4,
  0.6,
  0.7,
  for (int i = 0; i <= 60; i++) 0.72 + i * 0.0047,
  1,
];

ui.Image _radialSprite(
  double radius,
  double Function(double r) alpha,
  List<double> stops,
) {
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final Canvas canvas = Canvas(recorder);
  final Offset c = Offset(radius, radius);
  canvas.drawCircle(
    c,
    radius,
    Paint()
      ..shader = ui.Gradient.radial(c, radius, <Color>[
        for (final double s in stops)
          Color.from(
            alpha: alpha(s).clamp(0.0, 1.0),
            red: 1,
            green: 1,
            blue: 1,
          ),
      ], stops),
  );
  final ui.Picture picture = recorder.endRecording();
  final int side = (radius * 2).ceil();
  final ui.Image image = picture.toImageSync(side, side);
  picture.dispose();
  return image;
}

ui.Image _dotCellImage() {
  const double r0 = metaphorDotCell * 0.58;
  final List<double> stops = _evenStops(24);
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final Canvas canvas = Canvas(recorder);
  const Offset c = Offset(metaphorDotCell / 2, metaphorDotCell / 2);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, metaphorDotCell, metaphorDotCell),
    Paint()
      ..shader = ui.Gradient.radial(c, r0, <Color>[
        for (final double s in stops)
          Color.from(alpha: 1 - s * s, red: 1, green: 1, blue: 1),
      ], stops),
  );
  final ui.Picture picture = recorder.endRecording();
  final ui.Image image = picture.toImageSync(
    metaphorDotCell.toInt(),
    metaphorDotCell.toInt(),
  );
  picture.dispose();
  return image;
}

/// 周期 [period] 的值噪声格点散列表：`[j * period + i] = hash(i, j)`。贴图每个像素要四角散列，
/// 格点却只有 period² 个，先算好查表，结果与逐像素调 [metaphorValueNoise] 逐位相同。
Float64List _latticeHashes(int period) {
  final Float64List out = Float64List(period * period);
  for (int j = 0; j < period; j++) {
    for (int i = 0; i < period; i++) {
      out[j * period + i] = metaphorHash(i.toDouble(), j.toDouble());
    }
  }
  return out;
}

/// 按轴预算的值噪声坐标：格点下标（已按周期折回）与平滑后的小数部分。
class _NoiseAxis {
  _NoiseAxis(int side, double scale, int period)
    : lo = Int32List(side),
      hi = Int32List(side),
      f = Float64List(side) {
    for (int p = 0; p < side; p++) {
      final double v = p * scale;
      final double iv = v.floorToDouble();
      final double t = v - iv;
      f[p] = t * t * (3 - 2 * t);
      lo[p] = (iv % period).toInt();
      hi[p] = ((iv + 1) % period).toInt();
    }
  }

  final Int32List lo;
  final Int32List hi;
  final Float64List f;
}

/// 平铺的值噪声：`vnoise(x * scale, y * scale, period)`，逐像素与 [metaphorValueNoise] 相同。
Float64List _valueNoiseTile(int side, double scale, int period) {
  final Float64List lattice = _latticeHashes(period);
  final _NoiseAxis axis = _NoiseAxis(side, scale, period);
  final Float64List out = Float64List(side * side);
  for (int y = 0; y < side; y++) {
    final int row0 = axis.lo[y] * period;
    final int row1 = axis.hi[y] * period;
    final double fy = axis.f[y];
    for (int x = 0; x < side; x++) {
      final int x0 = axis.lo[x];
      final int x1 = axis.hi[x];
      out[y * side + x] = _lerpNoise(
        lattice[row0 + x0],
        lattice[row0 + x1],
        lattice[row1 + x0],
        lattice[row1 + x1],
        axis.f[x],
        fy,
      );
    }
  }
  return out;
}

/// 阈值噪点：folia 的 (vnoise(frag * 0.45) - 0.5) * 0.16 + (hash(floor(frag * 0.9)) - 0.5) * 0.08，
/// 归一到 0..1（调用方按 0.24 × 颗粒加上去，再把阈值抬高一半）。
Float64List _roughValues(int side) {
  final Float64List v = _valueNoiseTile(side, 0.45, 108);
  final Float64List cell = Float64List(side);
  for (int p = 0; p < side; p++) {
    cell[p] = ((p * 0.9).floor() % 216).toDouble();
  }
  for (int y = 0; y < side; y++) {
    for (int x = 0; x < side; x++) {
      final int i = y * side + x;
      final double h = metaphorHash(cell[x], cell[y]);
      v[i] = (v[i] * 0.16 + h * 0.08) / 0.24;
    }
  }
  return v;
}

/// 砂纸：细颗粒 + 纸的斑驳，围绕 0.5 的灰（叠加混合时 0.5 不改颜色），按颗粒 2 倍的幅度烤进去。
Float64List _grainValues(int side) {
  final Float64List mottle = _valueNoiseTile(side, 0.12, 30);
  final Float64List cell = Float64List(side);
  for (int p = 0; p < side; p++) {
    cell[p] = (p / 1.4).floorToDouble();
  }
  for (int y = 0; y < side; y++) {
    for (int x = 0; x < side; x++) {
      final int i = y * side + x;
      final double fine = metaphorHash(cell[x], cell[y]);
      final double d = ((fine - 0.5) * 0.22 + (mottle[i] - 0.5) * 0.1) * 2;
      mottle[i] = (0.5 + d / 2).clamp(0.0, 1.0);
    }
  }
  return mottle;
}

/// 灰度小图：按 32 级量化，每级一次 drawRawPoints（[values] 行优先，side × side）。
ui.Image _grayTile(int side, Float64List values) {
  const int levels = 32;
  final Uint8List level = Uint8List(side * side);
  final Int32List counts = Int32List(levels);
  for (int i = 0; i < level.length; i++) {
    final int l = (values[i].clamp(0.0, 1.0) * (levels - 1)).round();
    level[i] = l;
    counts[l]++;
  }
  final List<Float32List> buckets = <Float32List>[
    for (int l = 0; l < levels; l++) Float32List(counts[l] * 2),
  ];
  final Int32List fill = Int32List(levels);
  for (int y = 0; y < side; y++) {
    for (int x = 0; x < side; x++) {
      final int l = level[y * side + x];
      final Float32List b = buckets[l];
      final int k = fill[l];
      b[k] = x + 0.5;
      b[k + 1] = y + 0.5;
      fill[l] = k + 2;
    }
  }
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final Canvas canvas = Canvas(recorder);
  for (int l = 0; l < levels; l++) {
    if (counts[l] == 0) continue;
    final double g = l / (levels - 1);
    canvas.drawRawPoints(
      ui.PointMode.points,
      buckets[l],
      Paint()
        ..color = Color.from(alpha: 1, red: g, green: g, blue: g)
        ..strokeWidth = 1
        ..strokeCap = StrokeCap.square,
    );
  }
  final ui.Picture picture = recorder.endRecording();
  final ui.Image image = picture.toImageSync(side, side);
  picture.dispose();
  return image;
}

/// 杂点：2.2 像素一格，千分之十二的格子有一个点。
ui.Image _speckTile() {
  const int cells = 100;
  const double cell = 2.2;
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final Canvas canvas = Canvas(recorder);
  final Paint paint = Paint()..color = Colors.white;
  for (int y = 0; y < cells; y++) {
    for (int x = 0; x < cells; x++) {
      if (metaphorHash(x.toDouble(), y + 0.5) < 0.988) continue;
      canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell, cell), paint);
    }
  }
  final ui.Picture picture = recorder.endRecording();
  final int side = (cells * cell).round();
  final ui.Image image = picture.toImageSync(side, side);
  picture.dispose();
  return image;
}

/// 阈值噪点贴图的逐像素灰度（行优先），测试拿它对照逐像素公式。
@visibleForTesting
Float64List debugMetaphorRoughValues(int side) => _roughValues(side);

/// 砂纸贴图的逐像素灰度（行优先），测试拿它对照逐像素公式。
@visibleForTesting
Float64List debugMetaphorGrainValues(int side) => _grainValues(side);
