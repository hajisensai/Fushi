import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show ValueListenable, immutable, visibleForTesting;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_cover.dart'
    show lyricVisualizerCoverProvider;
import 'package:fushi/src/pages/implementations/music/music_cover.dart'
    show MusicEmbeddedCoverImage;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

// 歌词页流体背景（参照 QPlayer / Apple Music-like Lyrics 的三种背景思路，实现是
// 本仓自写的 Canvas 版，不含上游代码）：
//
// - pixi：四层封面贴图——铺满对角线的大层居中慢转、0.8 倍层偏左上反转、0.5 倍
//   层沿对角线来回、0.25 倍小层居中——整组超大模糊后提饱和度与对比度；
// - meshGradient：封面缩到 32px 后先把颜色「拉开」（压对比 → 饱和度 ×3 → 加对比
//   → 压亮）再糊一遍，当贴图铺到一张随机扭曲的双三次 Hermite 曲面网格上
//   （drawVertices + ImageShader 贴图坐标），贴图坐标随时间绕偏心点慢转，于是
//   封面颜色被拉成一道道流动的色带；再叠一圈暗角；
// - classic：静态大模糊封面；
// - image：用户自选的一张图片，画法与 classic 相同（静态铺满 + 模糊）。没选过图时铺封面。
//
// classic / image 是「静态铺图」（[MusicLyricsBackdropStyle.isStill]）：模糊强度可调
// （偏好 `music_lyrics_backdrop_blur`），越清晰离屏图越大（见 [musicStillBackdropRenderSize]）。
//
// 没有封面时 pixi / mesh 都退回主题色的 Catmull-Rom 顶点色网格。
//
// 性能纪律（歌词页每帧都在动，背景不能每帧整屏跑重活）：三种样式都只在一张
// 低分辨率离屏图（长边 ≤ [_kMaxRenderSide] 像素）里画，模糊也在这张小图上做，
// 最后整屏只贴一张图（ColorFilter 矩阵同时做饱和度与压暗 / 提亮，零额外 pass）。
// 动态模式按 ≈30fps 档位要帧（不用 Ticker，原因同 FushiMeshBackdrop 的
// `_ThrottledFrameDriver`）；静态模式 / classic / 减弱动态效果 / 墨水屏下只渲染
// 一次，之后每帧只是贴同一张缓存图。

/// 歌词页流体背景算法（偏好 `music_lyrics_backdrop_style`）。
enum MusicLyricsBackdropStyle {
  pixi('pixi'),
  meshGradient('mesh'),
  classic('classic'),
  image('image');

  const MusicLyricsBackdropStyle(this.prefValue);

  /// 持久化值（冻结）。
  final String prefValue;

  /// 静态铺图（封面 / 自选图片 + 可调模糊），不是流动的流体背景。
  bool get isStill => this == classic || this == image;

  /// 真正的流体样式（设置页「流体样式」下拉只列这些；封面 / 图片只从「背景」分段进）。
  static List<MusicLyricsBackdropStyle> get fluidStyles =>
      <MusicLyricsBackdropStyle>[
        for (final MusicLyricsBackdropStyle s in values)
          if (!s.isStill) s,
      ];

  /// 出厂默认（反馈 l1ERGmWxjF：默认用 Pixi 渲染器）。
  static const MusicLyricsBackdropStyle defaultStyle = pixi;

  /// 未知 / 缺省值回落到默认 [defaultStyle]。
  static MusicLyricsBackdropStyle fromPref(String? value) {
    for (final MusicLyricsBackdropStyle s in values) {
      if (s.prefValue == value) return s;
    }
    return defaultStyle;
  }
}

/// 歌词页背景「放什么」的四选一（设置 › 音乐 › 歌词「背景」与歌词页快捷面板）。不是一个
/// 新偏好：由存量两键派生——MV = `music_lyrics_mv_backdrop` 开；流体 = MV 关 + 流体样式
/// 不是静态铺图；封面 = MV 关 + 样式经典（经典样式就是铺满的模糊封面）；图片 = MV 关 +
/// 样式 image（铺用户自选的图片）。选 MV 时没有 MV 的曲目照旧用流体样式那一键的背景。
enum MusicLyricsBackdropKind {
  mv,
  fluid,
  cover,
  image;

  /// 从两键的当前值读出。
  static MusicLyricsBackdropKind of({
    required bool mvBackdrop,
    required MusicLyricsBackdropStyle style,
  }) => mvBackdrop
      ? mv
      : switch (style) {
          MusicLyricsBackdropStyle.classic => cover,
          MusicLyricsBackdropStyle.image => image,
          MusicLyricsBackdropStyle.pixi ||
          MusicLyricsBackdropStyle.meshGradient => fluid,
        };
}

/// 背景饱和度下限 / 上限 / 默认（倍数；设置页按 % 显示）。
const double kMusicLyricsBackdropSaturationMin = 0.5;
const double kMusicLyricsBackdropSaturationMax = 2.0;
const double kMusicLyricsBackdropSaturationDefault = 1.0;

/// 静态铺图背景的模糊强度下限 / 上限 / 默认（倍数；设置页按 % 显示）。1 = 原来经典样式
/// 的模糊（σ = 长边的 [_kStillBlurSigmaFraction]），0 = 不模糊。
const double kMusicLyricsBackdropBlurMin = 0.0;
const double kMusicLyricsBackdropBlurMax = 2.0;
const double kMusicLyricsBackdropBlurDefault = 1.0;

/// 模糊强度 1 时的高斯 σ 占画布长边的比例。
const double _kStillBlurSigmaFraction = 0.06;

/// 静态铺图离屏图的长边上限（像素）：模糊调低时离屏图要跟着变大才看得清，封顶在这里
/// （只渲染一次，不是每帧）。
const int _kStillMaxRenderSide = 2048;

/// 封面只当流体背景的颜色来源、或模糊不低于默认时的解码宽度：糊到看不出细节，省解码、
/// 内存与贴图带宽。
const int _kBlurredDecodeWidth = 160;

/// 深色主题下背景的亮度保留比例（其余压向黑）：歌词是浅色字，背景压暗保证可读。
const double kMusicBackdropDarkScrimKeep = 0.62;

/// 浅色主题下背景的颜色保留比例（其余提向白）：歌词是深色字，背景提亮保证可读。
const double kMusicBackdropLightScrimKeep = 0.55;

/// 离屏图长边上限（像素）。内容是重度模糊的低频图，放大后看不出差别。
const int _kMaxRenderSide = 240;

/// 离屏图长边下限（像素）。
const int _kMinRenderSide = 64;

/// pixi 四层先画进的极小图的长边像素（见 `_paintPixi`）。
const int _kPixiTinySide = 40;

/// pixi 着色器取样的封面贴图边长：32px 双线性取样，色块之间留清楚的边界（对齐
/// QPlayer 观感；更小 / 再加 B 样条会糊成一团）。
const int _kPixiTextureSide = 32;

/// 重画间隔（≈30fps）。
const int _kFrameMicros = 33000;

/// 无封面回退网格流动一周的秒数。
const double _kFallbackMeshPeriodSeconds = 40;

/// 流动时钟（秒）绕回的上限：远超一次播放时长，绕回时的跳变看不出来。
const double _kClockWrapSeconds = 100000;

/// mesh 贴图坐标的旋转角速度（弧度 / 秒，约 31 秒一圈）。
const double _kMeshSpinPerSecond = 0.2;

/// mesh 贴图边长：封面缩到这么小再处理，曲面上看到的是被拉开的色带而不是细节。
const int kMusicMeshTextureSide = 32;

/// Hermite 曲面控制点网格边长（5×5）与每段细分数。
const int kMusicHermiteControlSide = 5;
const int kMusicHermiteSubdivisions = 10;

/// mesh 控制点网格边长（4×4）。
const int kMusicMeshGridSize = 4;

/// 每个网格单元细分段数（顶点网格 = (n-1)·s+1 见方）。
const int kMusicMeshSubdivisions = 8;

/// 封面采样边长：取色在这么大的缩略图上做。
const int _kPaletteSampleSide = kMusicMeshTextureSide;

// ---------------------------------------------------------------------------
// 纯函数：颜色矩阵 / 取色 / mesh 几何
// ---------------------------------------------------------------------------

/// 背景最终贴图用的 4×5 颜色矩阵：先按 Rec.709 亮度调饱和度，再按主题压暗
/// （深色）或提亮（浅色）。偏移列按 0–255 量纲（与 [ColorFilter.matrix] 一致）。
List<double> musicBackdropColorMatrix({
  required double saturation,
  required Brightness brightness,
  double? darkKeep,
}) {
  final double s = saturation.clamp(0.0, 3.0);
  const double lr = 0.2126;
  const double lg = 0.7152;
  const double lb = 0.0722;
  final double inv = 1 - s;
  final bool dark = brightness == Brightness.dark;
  final double k = dark
      ? (darkKeep ?? kMusicBackdropDarkScrimKeep)
      : kMusicBackdropLightScrimKeep;
  final double offset = dark ? 0 : 255 * (1 - k);
  return <double>[
    k * (lr * inv + s), k * (lg * inv), k * (lb * inv), 0, offset, //
    k * (lr * inv), k * (lg * inv + s), k * (lb * inv), 0, offset, //
    k * (lr * inv), k * (lg * inv), k * (lb * inv + s), 0, offset, //
    0, 0, 0, 1, 0,
  ];
}

/// 把 [musicBackdropColorMatrix] 作用到一个颜色上（与 GPU 端同一公式，测试用）。
Color applyMusicBackdropColorMatrix(List<double> m, Color c) {
  final double r = c.r * 255;
  final double g = c.g * 255;
  final double b = c.b * 255;
  final double a = c.a * 255;
  int ch(int row) {
    final int i = row * 5;
    final double v =
        m[i] * r + m[i + 1] * g + m[i + 2] * b + m[i + 3] * a + m[i + 4];
    return v.round().clamp(0, 255);
  }

  return Color.fromARGB(ch(3), ch(0), ch(1), ch(2));
}

/// 封面取色结果（ARGB int，跨 isolate 传递）。
@immutable
class MusicBackdropPalette {
  const MusicBackdropPalette({
    required this.dominant,
    required this.grid,
    required this.gridSize,
  });

  static const MusicBackdropPalette empty = MusicBackdropPalette(
    dominant: <int>[],
    grid: <int>[],
    gridSize: 0,
  );

  /// 主色（按「面积 × 鲜艳度」降序、彼此可区分），最多 maxColors 个。
  final List<int> dominant;

  /// gridSize × gridSize 的分区平均色（行优先）：mesh 控制点颜色。
  final List<int> grid;
  final int gridSize;

  bool get isEmpty => dominant.isEmpty;
}

/// 从 RGBA 像素（[width]×[height]，alpha < 128 的像素忽略）取主色与分区平均色。
///
/// 主色：RGB 各量化到 4 bit 建直方图，按「像素数 × (0.3 + 饱和度)」打分，贪心挑
/// 与已选色 RGB 距离 ≥ 40 的桶（不够再放宽到 16），桶内取像素均值。
MusicBackdropPalette extractMusicBackdropPalette(
  Uint8List rgba,
  int width,
  int height, {
  int maxColors = 4,
  int gridSize = kMusicMeshGridSize,
}) {
  if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
    return MusicBackdropPalette.empty;
  }
  final Int32List count = Int32List(4096);
  final Float64List sumR = Float64List(4096);
  final Float64List sumG = Float64List(4096);
  final Float64List sumB = Float64List(4096);
  final int cells = gridSize * gridSize;
  final Float64List cellR = Float64List(cells);
  final Float64List cellG = Float64List(cells);
  final Float64List cellB = Float64List(cells);
  final Int32List cellN = Int32List(cells);
  double totR = 0, totG = 0, totB = 0;
  int total = 0;
  for (int y = 0; y < height; y++) {
    final int gy = math.min(gridSize - 1, y * gridSize ~/ height);
    for (int x = 0; x < width; x++) {
      final int i = (y * width + x) * 4;
      if (rgba[i + 3] < 128) continue;
      final int r = rgba[i];
      final int g = rgba[i + 1];
      final int b = rgba[i + 2];
      final int bin = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
      count[bin]++;
      sumR[bin] += r;
      sumG[bin] += g;
      sumB[bin] += b;
      final int gx = math.min(gridSize - 1, x * gridSize ~/ width);
      final int cell = gy * gridSize + gx;
      cellR[cell] += r;
      cellG[cell] += g;
      cellB[cell] += b;
      cellN[cell]++;
      totR += r;
      totG += g;
      totB += b;
      total++;
    }
  }
  if (total == 0) return MusicBackdropPalette.empty;

  final List<({int r, int g, int b, double score})> bins =
      <({int r, int g, int b, double score})>[];
  for (int bin = 0; bin < 4096; bin++) {
    final int n = count[bin];
    if (n == 0) continue;
    final int r = (sumR[bin] / n).round();
    final int g = (sumG[bin] / n).round();
    final int b = (sumB[bin] / n).round();
    final int hi = math.max(r, math.max(g, b));
    final int lo = math.min(r, math.min(g, b));
    final double sat = hi == 0 ? 0 : (hi - lo) / hi;
    bins.add((r: r, g: g, b: b, score: n * (0.3 + sat)));
  }
  bins.sort((a, b) => b.score.compareTo(a.score));

  final List<({int r, int g, int b})> picked = <({int r, int g, int b})>[];
  for (final double minDistance in <double>[40, 16]) {
    for (final ({int r, int g, int b, double score}) c in bins) {
      if (picked.length >= maxColors) break;
      final bool distinct = picked.every((({int r, int g, int b}) p) {
        final int dr = p.r - c.r;
        final int dg = p.g - c.g;
        final int db = p.b - c.b;
        return math.sqrt(dr * dr + dg * dg + db * db) >= minDistance;
      });
      if (distinct) picked.add((r: c.r, g: c.g, b: c.b));
    }
  }

  int argb(int r, int g, int b) => 0xFF000000 | (r << 16) | (g << 8) | b;
  final int mean = argb(
    (totR / total).round(),
    (totG / total).round(),
    (totB / total).round(),
  );
  return MusicBackdropPalette(
    dominant: <int>[for (final p in picked) argb(p.r, p.g, p.b)],
    grid: <int>[
      for (int c = 0; c < cells; c++)
        cellN[c] == 0
            ? mean
            : argb(
                (cellR[c] / cellN[c]).round(),
                (cellG[c] / cellN[c]).round(),
                (cellB[c] / cellN[c]).round(),
              ),
    ],
    gridSize: gridSize,
  );
}

/// 没有封面时的 mesh 网格颜色：把 [colors] 按对角错开铺成 n×n（行优先 ARGB）。
List<int> musicMeshGridFromColors(List<Color> colors, int n) {
  if (colors.isEmpty) return List<int>.filled(n * n, 0xFF000000);
  return <int>[
    for (int r = 0; r < n; r++)
      for (int c = 0; c < n; c++)
        colors[(r * 2 + c * 3 + (r * c)) % colors.length].toARGB32(),
  ];
}

/// mesh 控制点（单位正方形坐标，行优先 n×n）在相位 [phase]（0–1）的位置：
/// 四角固定；边上的点只沿边滑动（网格始终铺满画布）；内部点二维扰动。扰动
/// 幅度 ≤ 0.35 格，相邻点不会交叉；频率取整数，一周后无缝回到原位。
List<Offset> musicMeshControlPoints(int n, double phase) {
  final double step = 1 / (n - 1);
  final double t = phase * 2 * math.pi;
  return <Offset>[
    for (int r = 0; r < n; r++)
      for (int c = 0; c < n; c++) _controlPoint(n, r, c, step, t),
  ];
}

Offset _controlPoint(int n, int r, int c, double step, double t) {
  final double bx = c * step;
  final double by = r * step;
  final bool edgeRow = r == 0 || r == n - 1;
  final bool edgeCol = c == 0 || c == n - 1;
  final int f = 1 + (r + c) % 2;
  final double seed = r * 1.7 + c * 2.3;
  if (edgeRow && edgeCol) return Offset(bx, by);
  if (edgeRow) return Offset(bx + 0.28 * step * math.sin(f * t + seed), by);
  if (edgeCol) return Offset(bx, by + 0.28 * step * math.sin(f * t + seed));
  final int f2 = 1 + (r * 3 + c) % 2;
  return Offset(
    bx + 0.35 * step * math.sin(f * t + seed),
    by + 0.35 * step * math.cos(f2 * t + seed * 1.3),
  );
}

/// mesh 控制点颜色随相位缓慢与对角邻格混色（最多混 30%），画面不只是形变。
List<int> musicMeshAnimatedColors(List<int> grid, int n, double phase) {
  final double t = phase * 2 * math.pi;
  return <int>[
    for (int r = 0; r < n; r++)
      for (int c = 0; c < n; c++)
        _lerpArgb(
          grid[r * n + c],
          grid[((r + 1) % n) * n + (c + 2) % n],
          0.15 * (1 + math.sin(t + r * 1.1 + c * 0.7)),
        ),
  ];
}

int _lerpArgb(int a, int b, double t) {
  int ch(int shift) {
    final int x = (a >> shift) & 0xFF;
    final int y = (b >> shift) & 0xFF;
    return (x + (y - x) * t).round().clamp(0, 255);
  }

  return 0xFF000000 | (ch(16) << 16) | (ch(8) << 8) | ch(0);
}

/// mesh 顶点网格（单位坐标）：三角形顶点 / 逐顶点颜色 / 索引。
@immutable
class MusicMeshSurface {
  const MusicMeshSurface({
    required this.side,
    required this.positions,
    required this.colors,
    required this.indices,
  });

  /// 顶点网格边长（side × side 个顶点）。
  final int side;

  /// x0,y0,x1,y1,…（单位坐标）。
  final Float32List positions;

  /// 逐顶点 ARGB。
  final Int32List colors;
  final Uint16List indices;
}

/// 把 n×n 控制点（位置 [points] + 颜色 [colors]，行优先）按 Catmull-Rom 双三次
/// 插值细分成 ((n-1)·[subdivisions]+1)² 个顶点（端点钳制，曲面经过每个控制点）。
MusicMeshSurface buildMusicMeshSurface({
  required List<Offset> points,
  required List<int> colors,
  required int n,
  int subdivisions = kMusicMeshSubdivisions,
}) {
  assert(points.length == n * n && colors.length == n * n);
  final int side = (n - 1) * subdivisions + 1;
  final Float32List pos = Float32List(side * side * 2);
  final Int32List col = Int32List(side * side);
  final Float64List px = Float64List(n * n);
  final Float64List py = Float64List(n * n);
  final Float64List cr = Float64List(n * n);
  final Float64List cg = Float64List(n * n);
  final Float64List cb = Float64List(n * n);
  for (int i = 0; i < n * n; i++) {
    px[i] = points[i].dx;
    py[i] = points[i].dy;
    cr[i] = ((colors[i] >> 16) & 0xFF).toDouble();
    cg[i] = ((colors[i] >> 8) & 0xFF).toDouble();
    cb[i] = (colors[i] & 0xFF).toDouble();
  }
  int clampIdx(int i) => i < 0 ? 0 : (i > n - 1 ? n - 1 : i);
  double surface(Float64List f, int cx, double tx, int cy, double ty) {
    final Float64List rows = Float64List(4);
    for (int j = 0; j < 4; j++) {
      final int row = clampIdx(cy - 1 + j) * n;
      rows[j] = _catmullRom(
        f[row + clampIdx(cx - 1)],
        f[row + cx],
        f[row + clampIdx(cx + 1)],
        f[row + clampIdx(cx + 2)],
        tx,
      );
    }
    return _catmullRom(rows[0], rows[1], rows[2], rows[3], ty);
  }

  for (int gy = 0; gy < side; gy++) {
    final double v = gy / subdivisions;
    final int cy = math.min(v.floor(), n - 2);
    final double ty = v - cy;
    for (int gx = 0; gx < side; gx++) {
      final double u = gx / subdivisions;
      final int cx = math.min(u.floor(), n - 2);
      final double tx = u - cx;
      final int k = gy * side + gx;
      pos[k * 2] = surface(px, cx, tx, cy, ty);
      pos[k * 2 + 1] = surface(py, cx, tx, cy, ty);
      final int r = surface(cr, cx, tx, cy, ty).round().clamp(0, 255);
      final int g = surface(cg, cx, tx, cy, ty).round().clamp(0, 255);
      final int b = surface(cb, cx, tx, cy, ty).round().clamp(0, 255);
      col[k] = (0xFF000000 | (r << 16) | (g << 8) | b).toSigned(32);
    }
  }
  final Uint16List idx = Uint16List((side - 1) * (side - 1) * 6);
  int w = 0;
  for (int y = 0; y < side - 1; y++) {
    for (int x = 0; x < side - 1; x++) {
      final int a = y * side + x;
      final int b = a + 1;
      final int c = a + side;
      final int d = c + 1;
      idx[w++] = a;
      idx[w++] = b;
      idx[w++] = c;
      idx[w++] = b;
      idx[w++] = d;
      idx[w++] = c;
    }
  }
  return MusicMeshSurface(
    side: side,
    positions: pos,
    colors: col,
    indices: idx,
  );
}

double _catmullRom(double p0, double p1, double p2, double p3, double t) {
  final double t2 = t * t;
  final double t3 = t2 * t;
  return 0.5 *
      (2 * p1 +
          (-p0 + p2) * t +
          (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 +
          (-p0 + 3 * p1 - 3 * p2 + p3) * t3);
}

/// mesh 贴图预处理（就地改 [rgba]，[side]×[side]）：先压对比（0.4）把颜色往
/// 中灰收，再把饱和度拉到 3 倍、对比加到 1.7、整体压到 0.75，最后 4 遍半径 2
/// 的盒式模糊。效果是封面里的几种主色被「拉开」成鲜明的大色块，铺到扭曲网格上
/// 才有成片的色带而不是脏灰。
Uint8List musicMeshTextureFromCover(Uint8List rgba, int side) {
  final int n = side * side;
  assert(rgba.length >= n * 4);
  for (int i = 0; i < n * 4; i += 4) {
    double r = (rgba[i] - 128) * 0.4 + 128;
    double g = (rgba[i + 1] - 128) * 0.4 + 128;
    double b = (rgba[i + 2] - 128) * 0.4 + 128;
    final double gray = r * 0.3 + g * 0.59 + b * 0.11;
    r = gray * -2 + r * 3;
    g = gray * -2 + g * 3;
    b = gray * -2 + b * 3;
    r = ((r - 128) * 1.7 + 128) * 0.75;
    g = ((g - 128) * 1.7 + 128) * 0.75;
    b = ((b - 128) * 1.7 + 128) * 0.75;
    rgba[i] = r.round().clamp(0, 255);
    rgba[i + 1] = g.round().clamp(0, 255);
    rgba[i + 2] = b.round().clamp(0, 255);
    rgba[i + 3] = 255;
  }
  final Uint8List tmp = Uint8List(n * 4);
  const int radius = 2;
  // 横、竖各一遍算一轮，共 4 轮；边缘按钳制取样。
  void pass(Uint8List src, Uint8List dst, bool horizontal) {
    for (int y = 0; y < side; y++) {
      for (int x = 0; x < side; x++) {
        int sr = 0, sg = 0, sb = 0;
        for (int k = -radius; k <= radius; k++) {
          final int xx = horizontal ? (x + k).clamp(0, side - 1) : x;
          final int yy = horizontal ? y : (y + k).clamp(0, side - 1);
          final int j = (yy * side + xx) * 4;
          sr += src[j];
          sg += src[j + 1];
          sb += src[j + 2];
        }
        final int o = (y * side + x) * 4;
        dst[o] = sr ~/ (radius * 2 + 1);
        dst[o + 1] = sg ~/ (radius * 2 + 1);
        dst[o + 2] = sb ~/ (radius * 2 + 1);
        dst[o + 3] = 255;
      }
    }
  }

  for (int q = 0; q < 4; q++) {
    pass(rgba, tmp, true);
    pass(tmp, rgba, false);
  }
  return rgba;
}

/// mesh 的扭曲曲面：顶点位置（`[-1, 1]²`，y 朝上）、贴图坐标（`[0, 1]²`）与
/// 三角形索引。位置与贴图坐标都不随时间变；每帧只把贴图坐标绕偏心点转一下。
@immutable
class MusicHermiteMesh {
  const MusicHermiteMesh({
    required this.side,
    required this.positions,
    required this.uvs,
    required this.indices,
  });

  /// 顶点网格边长（side × side 个顶点）。
  final int side;
  final Float32List positions;
  final Float32List uvs;
  final Uint16List indices;
}

/// 生成一张随机扭曲的双三次 Hermite 曲面（[seed] 决定形状，同一首歌稳定）。
///
/// [controlSide]×[controlSide] 个控制点：边框上的点钉在画布边缘、切线不转，
/// 保证曲面铺满；内部点在格内抖动 ±0.45 格，u / v 切线各自旋转 ±60°、长度
/// 0.6–1.3 倍——切线一扭，贴图就沿曲面被拧成弧形色带。每片按 [subdivisions]
/// 细分，相邻片共用边上的顶点。
MusicHermiteMesh buildMusicHermiteMesh({
  required int seed,
  int controlSide = kMusicHermiteControlSide,
  int subdivisions = kMusicHermiteSubdivisions,
}) {
  final math.Random rnd = math.Random(seed);
  double range(double lo, double hi) => lo + (hi - lo) * rnd.nextDouble();
  final int c = controlSide;
  final double cell = 2 / (c - 1);
  final Float64List lx = Float64List(c * c);
  final Float64List ly = Float64List(c * c);
  final Float64List ux = Float64List(c * c);
  final Float64List uy = Float64List(c * c);
  final Float64List vx = Float64List(c * c);
  final Float64List vy = Float64List(c * c);
  for (int j = 0; j < c; j++) {
    for (int i = 0; i < c; i++) {
      final int k = j * c + i;
      final bool border = i == 0 || j == 0 || i == c - 1 || j == c - 1;
      lx[k] = i * cell - 1 + (border ? 0 : range(-0.45, 0.45) * cell);
      ly[k] = j * cell - 1 + (border ? 0 : range(-0.45, 0.45) * cell);
      final double ur = border ? 0 : range(-60, 60) * math.pi / 180;
      final double vr = border ? 0 : range(-60, 60) * math.pi / 180;
      final double us = cell * (border ? 1 : range(0.6, 1.3));
      final double vs = cell * (border ? 1 : range(0.6, 1.3));
      ux[k] = math.cos(ur) * us;
      uy[k] = math.sin(ur) * us;
      vx[k] = -math.sin(vr) * vs;
      vy[k] = math.cos(vr) * vs;
    }
  }
  // Hermite 基函数：位置两项 + 切线两项。
  double h0(double t) => 2 * t * t * t - 3 * t * t + 1;
  double h1(double t) => -2 * t * t * t + 3 * t * t;
  double g0(double t) => t * t * t - 2 * t * t + t;
  double g1(double t) => t * t * t - t * t;

  final int side = (c - 1) * subdivisions + 1;
  final Float32List pos = Float32List(side * side * 2);
  final Float32List uv = Float32List(side * side * 2);
  for (int gy = 0; gy < side; gy++) {
    final int pj = math.min(gy ~/ subdivisions, c - 2);
    final double t = gy / subdivisions - pj;
    for (int gx = 0; gx < side; gx++) {
      final int pi = math.min(gx ~/ subdivisions, c - 2);
      final double s = gx / subdivisions - pi;
      final int a = pj * c + pi; // (i, j)
      final int b = a + 1; // (i+1, j)
      final int d = a + c; // (i, j+1)
      final int e = d + 1; // (i+1, j+1)
      final double w00 = h0(s) * h0(t);
      final double w10 = h1(s) * h0(t);
      final double w01 = h0(s) * h1(t);
      final double w11 = h1(s) * h1(t);
      final double su00 = g0(s) * h0(t);
      final double su10 = g1(s) * h0(t);
      final double su01 = g0(s) * h1(t);
      final double su11 = g1(s) * h1(t);
      final double sv00 = h0(s) * g0(t);
      final double sv10 = h1(s) * g0(t);
      final double sv01 = h0(s) * g1(t);
      final double sv11 = h1(s) * g1(t);
      double eval(Float64List l, Float64List u, Float64List v) =>
          w00 * l[a] +
          w10 * l[b] +
          w01 * l[d] +
          w11 * l[e] +
          su00 * u[a] +
          su10 * u[b] +
          su01 * u[d] +
          su11 * u[e] +
          sv00 * v[a] +
          sv10 * v[b] +
          sv01 * v[d] +
          sv11 * v[e];
      final int o = (gy * side + gx) * 2;
      pos[o] = eval(lx, ux, vx);
      pos[o + 1] = eval(ly, uy, vy);
      uv[o] = gx / (side - 1);
      uv[o + 1] = 1 - gy / (side - 1);
    }
  }
  final Uint16List idx = Uint16List((side - 1) * (side - 1) * 6);
  int w = 0;
  for (int y = 0; y < side - 1; y++) {
    for (int x = 0; x < side - 1; x++) {
      final int q = y * side + x;
      idx[w++] = q;
      idx[w++] = q + 1;
      idx[w++] = q + side;
      idx[w++] = q + 1;
      idx[w++] = q + side + 1;
      idx[w++] = q + side;
    }
  }
  return MusicHermiteMesh(side: side, positions: pos, uvs: uv, indices: idx);
}

/// 离屏图尺寸：长边落在 [_kMinRenderSide, _kMaxRenderSide]（约逻辑尺寸的 1/6），
/// 保持画布宽高比。
Size musicBackdropRenderSize(Size logical) {
  if (logical.isEmpty || !logical.isFinite) return Size.zero;
  final double longest = logical.longestSide;
  final double target = (longest / 6).clamp(
    _kMinRenderSide.toDouble(),
    _kMaxRenderSide.toDouble(),
  );
  final double scale = target / longest;
  return Size(
    math.max(1, (logical.width * scale).ceil()).toDouble(),
    math.max(1, (logical.height * scale).ceil()).toDouble(),
  );
}

/// 静态铺图（[MusicLyricsBackdropStyle.isStill]）的离屏图尺寸：模糊强度 [blur] ≥ 1 时与
/// [musicBackdropRenderSize] 相同；调低时按 1/blur 放大——离屏图上的 σ（像素）保持不变，
/// 清晰度随模糊变弱而上去——封顶在画布的物理像素与 [_kStillMaxRenderSide]。
Size musicStillBackdropRenderSize(
  Size logical, {
  required double blur,
  required double devicePixelRatio,
}) {
  final Size base = musicBackdropRenderSize(logical);
  if (base.isEmpty) return base;
  final double b = blur.clamp(
    kMusicLyricsBackdropBlurMin,
    kMusicLyricsBackdropBlurMax,
  );
  if (b >= 1) return base;
  final double cap = math.max(
    base.longestSide,
    math.min(
      logical.longestSide * devicePixelRatio,
      _kStillMaxRenderSide.toDouble(),
    ),
  );
  final double target = b <= base.longestSide / cap
      ? cap
      : base.longestSide / b;
  final double scale = target / logical.longestSide;
  return Size(
    math.max(1, (logical.width * scale).ceil()).toDouble(),
    math.max(1, (logical.height * scale).ceil()).toDouble(),
  );
}

/// 背景素材的解码宽度：流体样式与模糊不低于默认的静态铺图只要 [_kBlurredDecodeWidth]；
/// 模糊调低的静态铺图按离屏图长边取 2 的幂档（拖模糊滑条时不至于每一格都重新解码）。
int musicBackdropDecodeWidth({
  required MusicLyricsBackdropStyle style,
  required double blur,
  required Size logical,
  required double devicePixelRatio,
}) {
  if (!style.isStill || blur >= 1) return _kBlurredDecodeWidth;
  final double side = musicStillBackdropRenderSize(
    logical,
    blur: blur,
    devicePixelRatio: devicePixelRatio,
  ).longestSide;
  int width = _kBlurredDecodeWidth;
  while (width < side && width < _kStillMaxRenderSide) {
    width *= 2;
  }
  return math.min(width, _kStillMaxRenderSide);
}

/// 画一张 [imageSize] 的图铺满 [canvas]（保持宽高比、居中、多出的裁掉）时的目标矩形，
/// 再按 [zoom] 放大。
Rect musicBackdropCoverRect(Size canvas, Size imageSize, {double zoom = 1}) {
  final double scale =
      math.max(
        canvas.width / imageSize.width,
        canvas.height / imageSize.height,
      ) *
      zoom;
  return Rect.fromCenter(
    center: canvas.center(Offset.zero),
    width: imageSize.width * scale,
    height: imageSize.height * scale,
  );
}

/// 封面地址 → ImageProvider（委托歌词动画框架的共享封面工具 [lyricVisualizerCoverProvider]）：
/// `http(s)://` 走全应用代理，本地文件存在才用 [FileImage]；没有封面文件时用
/// [embeddedFromPath] 的内嵌封面（[MusicEmbeddedCoverImage]），都没有为 null（背景改用主题色 mesh）。
ImageProvider? musicLyricsBackdropCoverProvider(
  String? coverPath, {
  String? embeddedFromPath,
}) {
  final ImageProvider? file = lyricVisualizerCoverProvider(coverPath);
  if (file != null) return file;
  final String? embedded = embeddedFromPath;
  return embedded == null || embedded.isEmpty
      ? null
      : MusicEmbeddedCoverImage(embedded);
}

// ---------------------------------------------------------------------------
// 组件
// ---------------------------------------------------------------------------

/// 歌词页流体背景：按 [style] 渲染封面派生的流动背景，叠主题相关的压暗 / 提亮
/// 保证歌词可读；换歌时新旧背景交叉淡化。[animate] = false（静态）只渲染一次。
///
/// 与设计系统无关：纯内容层（Canvas 画的背景），MD3 与 Apple 两套皮肤共用。
class MusicLyricsBackdrop extends StatefulWidget {
  const MusicLyricsBackdrop({
    super.key,
    required this.coverPath,
    this.embeddedFromPath,
    this.imagePath,
    this.style = MusicLyricsBackdropStyle.defaultStyle,
    this.animate = true,
    this.saturation = kMusicLyricsBackdropSaturationDefault,
    this.blur = kMusicLyricsBackdropBlurDefault,
  });

  /// 封面：本地文件路径或 `http(s)://` 地址；null = 用主题色。
  final String? coverPath;

  /// 没有 [coverPath] 时从这个音频文件读内嵌封面；null = 没有。
  final String? embeddedFromPath;

  /// 用户自选的背景图（本地文件路径）；[style] 是 [MusicLyricsBackdropStyle.image] 时
  /// 铺它，null = 没选过（照旧铺封面）。
  final String? imagePath;
  final MusicLyricsBackdropStyle style;

  /// false = 静态（只渲染一次）。
  final bool animate;

  /// 静态铺图的模糊强度倍数（[kMusicLyricsBackdropBlurMin]–[kMusicLyricsBackdropBlurMax]）；
  /// 流体样式不读。
  final double blur;

  /// 饱和度倍数（[kMusicLyricsBackdropSaturationMin]–[kMusicLyricsBackdropSaturationMax]）。
  final double saturation;

  /// 测试钩子：每渲染一张离屏图回调一次（参数为样式）。
  @visibleForTesting
  static ValueChanged<MusicLyricsBackdropStyle>? debugOnFrameRendered;

  @override
  State<MusicLyricsBackdrop> createState() => _MusicLyricsBackdropState();
}

/// 一首歌的背景素材：缩略封面 + 取色。引用计数——交叉淡化期间新旧两个场景、
/// 以及持有「当前素材」的外层 State 各持一份引用，最后一个释放时回收图片。
class _BackdropSource {
  _BackdropSource({
    required this.id,
    this.image,
    this.meshTexture,
    required this.palette,
  });

  final int id;
  ui.Image? image;

  /// mesh 样式的 32px 预处理贴图（[musicMeshTextureFromCover]）。
  ui.Image? meshTexture;
  final MusicBackdropPalette palette;

  /// 这首歌的扭曲曲面（按 [id] 定形，换歌才换）。
  late final MusicHermiteMesh mesh = buildMusicHermiteMesh(seed: id);

  ui.Image? _pixiTexture;

  /// pixi 四层的初始角度与弯曲方向（按 [id] 定，换歌才换）。
  late final ({List<double> angles, double bend}) pixiPose = musicPixiPose(id);

  /// pixi 着色器取样的极小封面（边长 [_kPixiTextureSide]，首次用到时生成）。
  ui.Image? get pixiTexture {
    final ui.Image? cover = image;
    if (cover == null) return null;
    return _pixiTexture ??= _shrinkCover(cover, _kPixiTextureSide);
  }

  int _refs = 1;

  void retain() => _refs++;

  void release() {
    if (--_refs > 0) return;
    image?.dispose();
    image = null;
    meshTexture?.dispose();
    meshTexture = null;
    _pixiTexture?.dispose();
    _pixiTexture = null;
  }
}

/// 按歌的 [seed] 定 pixi 四层初始角度（0–2π）与弯曲方向（±1）：同一首歌每次进
/// 页面形态一致，换歌换形态。
({List<double> angles, double bend}) musicPixiPose(int seed) {
  final math.Random r = math.Random(seed);
  final List<double> angles = <double>[
    for (int i = 0; i < 4; i++) r.nextDouble() * math.pi * 2,
  ];
  return (angles: angles, bend: r.nextBool() ? 1.0 : -1.0);
}

/// 封面整张缩进 side×side（带 mipmap 的缩小 = 区域平均）。
ui.Image _shrinkCover(ui.Image cover, int side) {
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  Canvas(recorder).drawImageRect(
    cover,
    Rect.fromLTWH(0, 0, cover.width.toDouble(), cover.height.toDouble()),
    Rect.fromLTWH(0, 0, side.toDouble(), side.toDouble()),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final ui.Picture picture = recorder.endRecording();
  final ui.Image out = picture.toImageSync(side, side);
  picture.dispose();
  return out;
}

Future<ui.FragmentProgram?>? _pixiProgramLoad;

/// 已加载好的 pixi 着色器程序：之后新建的场景同步取用，第一帧就走着色器，不先画一帧
/// 离屏回退。
ui.FragmentProgram? _pixiProgramReady;

/// pixi 着色器（`shaders/music_backdrop_pixi.frag`）。加载失败（如 widget 测试
/// 没打包着色器）记日志并返回 null，pixi 退回离屏图画法。
Future<ui.FragmentProgram?> _pixiProgram() => _pixiProgramLoad ??=
    ui.FragmentProgram.fromAsset(
      'shaders/music_backdrop_pixi.frag',
    ).then<ui.FragmentProgram?>(
      (ui.FragmentProgram p) => _pixiProgramReady = p,
      onError: (Object e) {
        debugPrint('[music-backdrop] pixi shader unavailable: $e');
        return null;
      },
    );

class _MusicLyricsBackdropState extends State<MusicLyricsBackdrop>
    with StateResourceScope<MusicLyricsBackdrop> {
  _BackdropSource? _source;
  int _loadToken = 0;
  ImageStreamListener? _pendingListener;

  /// 当前素材是按什么载入的（图片来源 + 解码宽度）；变了才重新载入。
  ({String? image, String? cover, String? embedded, int width})? _loadedKey;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 首次载入，以及画布 / 像素密度变了导致解码档位变化时重新载入。
    _syncSource(rebuild: false);
  }

  @override
  void didUpdateWidget(covariant MusicLyricsBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncSource(rebuild: true);
  }

  /// 按当前 widget 算出素材来源：样式是自选图片且有图时只看那张图（换歌不重新载入），
  /// 否则看封面。
  void _syncSource({required bool rebuild}) {
    final String? image = widget.style == MusicLyricsBackdropStyle.image
        ? widget.imagePath
        : null;
    final ({String? image, String? cover, String? embedded, int width}) key = (
      image: image,
      cover: image == null ? widget.coverPath : null,
      embedded: image == null ? widget.embeddedFromPath : null,
      width: musicBackdropDecodeWidth(
        style: widget.style,
        blur: widget.blur,
        logical: MediaQuery.sizeOf(context),
        devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      ),
    );
    if (key == _loadedKey) return;
    _loadedKey = key;
    _load(
      image != null
          ? FileImage(File(image))
          : musicLyricsBackdropCoverProvider(
              key.cover,
              embeddedFromPath: key.embedded,
            ),
      key.width,
      rebuild: rebuild,
    );
  }

  @override
  void dispose() {
    _cancelPending();
    _source?.release();
    _source = null;
    super.dispose();
  }

  void _cancelPending() {
    // 只经槽位摘：清单收尾还会再摘，流已销毁时重复 removeListener 会抛。
    releaseSlot(#coverStream);
    _pendingListener = null;
  }

  void _replaceSource(_BackdropSource next, {required bool rebuild}) {
    void swap() {
      _source?.release();
      _source = next;
    }

    rebuild ? setState(swap) : swap();
  }

  void _load(
    ImageProvider? provider,
    int decodeWidth, {
    required bool rebuild,
  }) {
    _cancelPending();
    final int token = ++_loadToken;
    if (provider == null) {
      _replaceSource(
        _BackdropSource(id: token, palette: MusicBackdropPalette.empty),
        rebuild: rebuild,
      );
      return;
    }
    // 只解码到用得上的宽度（见 [musicBackdropDecodeWidth]）。
    final ImageStream stream = ResizeImage.resizeIfNeeded(
      decodeWidth,
      null,
      provider,
    ).resolve(createLocalImageConfiguration(context));
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (ImageInfo info, bool synchronousCall) {
        releaseSlot(#coverStream);
        if (identical(_pendingListener, listener)) {
          _pendingListener = null;
        }
        final ui.Image image = info.image.clone();
        info.dispose();
        unawaited(_finishLoad(token, image));
      },
      onError: (Object error, StackTrace? stackTrace) {
        releaseSlot(#coverStream);
        if (!mounted || token != _loadToken) return;
        _pendingListener = null;
        // 封面 / 自选图解码失败：退回主题色 mesh（与封面缺失同一路径）。
        _replaceSource(
          _BackdropSource(id: token, palette: MusicBackdropPalette.empty),
          rebuild: true,
        );
      },
    );
    _pendingListener = listener;
    // 先登记再挂：缓存命中时 addListener 里就同步回调，回调经槽位摘掉自己。
    onTeardown(() => stream.removeListener(listener), slot: #coverStream);
    stream.addListener(listener);
  }

  Future<void> _finishLoad(int token, ui.Image image) async {
    final (MusicBackdropPalette palette, ui.Image? texture) = await _analyse(
      image,
    );
    if (!mounted || resourcesReleased || token != _loadToken) {
      image.dispose();
      texture?.dispose();
      return;
    }
    _replaceSource(
      _BackdropSource(
        id: token,
        image: image,
        meshTexture: texture,
        palette: palette,
      ),
      rebuild: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final _BackdropSource? source = _source;
    final bool dark = cs.brightness == Brightness.dark;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // 交叉淡化中途两层都半透明，垫一层底色不透出页面后面的东西。
        ColoredBox(color: dark ? Colors.black : cs.surface),
        // 换歌 / 换样式的交叉淡化在场景内部做（同一个场景、同一个驱动；pixi 两首都走
        // 着色器时一次全屏 pass 内混合），不再叠两个各自全屏渲染的场景。
        if (source != null)
          _BackdropScene(
            source: source,
            style: widget.style,
            animate: widget.animate,
            saturation: widget.saturation,
            blur: widget.blur,
          ),
      ],
    );
  }
}

/// 缩略封面 → 32px 采样 → 后台 isolate 取色 + 做 mesh 贴图。
Future<(MusicBackdropPalette, ui.Image?)> _analyse(ui.Image image) async {
  const int side = _kPaletteSampleSide;
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  Canvas(recorder).drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    const Rect.fromLTWH(0, 0, side * 1.0, side * 1.0),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final ui.Picture picture = recorder.endRecording();
  final ui.Image sample = picture.toImageSync(side, side);
  picture.dispose();
  final ByteData? bytes = await sample.toByteData(
    format: ui.ImageByteFormat.rawStraightRgba,
  );
  sample.dispose();
  if (bytes == null) return (MusicBackdropPalette.empty, null);
  final Uint8List rgba = Uint8List.fromList(
    bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
  );
  final (
    MusicBackdropPalette palette,
    Uint8List texel,
  ) = await runIsolateWithRoots(
    () => (
      extractMusicBackdropPalette(rgba, side, side),
      musicMeshTextureFromCover(Uint8List.fromList(rgba), side),
    ),
  );
  final Completer<ui.Image> done = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    texel,
    side,
    side,
    ui.PixelFormat.rgba8888,
    done.complete,
  );
  return (palette, await done.future);
}

class _BackdropScene extends StatefulWidget {
  const _BackdropScene({
    required this.source,
    required this.style,
    required this.animate,
    required this.saturation,
    required this.blur,
  });

  final _BackdropSource source;
  final MusicLyricsBackdropStyle style;
  final bool animate;
  final double saturation;
  final double blur;

  @override
  State<_BackdropScene> createState() => _BackdropSceneState();
}

/// 歌词背景的唯一场景：一个流动时钟、一个 ≈30fps 驱动、一层 [RepaintBoundary]。换歌 /
/// 换样式时新旧两层（[_BackdropLayer]）在同一个画家里交叉淡化，淡完释放旧层。
///
/// 以前每首歌一个场景、靠 `AnimatedSwitcher` 叠两层淡化：淡化期间两个全屏着色器各跑
/// 各的驱动，外加两层不透明度合成；新场景还要异步等着色器实例，第一帧先走离屏回退。
class _BackdropSceneState extends State<_BackdropScene>
    with SingleTickerProviderStateMixin {
  late final _BackdropFrameDriver _driver = _BackdropFrameDriver(
    onFrame: _onFrame,
  );
  final ValueNotifier<double> _phase = ValueNotifier<double>(0);
  late final AnimationController _fade = AnimationController(
    vsync: this,
    value: 1,
  )..addStatusListener(_onFadeStatus);
  late final CurvedAnimation _fadeCurve = CurvedAnimation(
    parent: _fade,
    curve: FushiMotion.standard,
  );
  late _BackdropLayer _to = _BackdropLayer(widget.source, widget.style);

  /// 正在淡出的上一层（淡化中才有）。
  _BackdropLayer? _from;
  int? _lastFrameMicros;
  ui.FragmentShader? _pixiShader;

  @override
  void initState() {
    super.initState();
    final ui.FragmentProgram? ready = _pixiProgramReady;
    if (ready != null) {
      _pixiShader = ready.fragmentShader();
    } else {
      _pixiProgram().then((ui.FragmentProgram? program) {
        if (program == null || !mounted || _pixiShader != null) return;
        setState(() => _pixiShader = program.fragmentShader());
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncDriver();
  }

  @override
  void didUpdateWidget(covariant _BackdropScene oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source) ||
        oldWidget.style != widget.style) {
      _crossfadeTo(_BackdropLayer(widget.source, widget.style));
    }
    _syncDriver();
  }

  /// 换成 [next]：当前层转为淡出层，新层从 0 淡入。淡化途中又换（连切）时丢掉更早的
  /// 那层，只在最近两层之间淡；动效关闭时直接换。
  void _crossfadeTo(_BackdropLayer next) {
    _from?.dispose();
    _from = null;
    final Duration duration = fushiMotionDuration(context, FushiMotion.long);
    if (duration == Duration.zero) {
      _to.dispose();
      _to = next;
      _fade.value = 1;
      return;
    }
    _from = _to;
    _to = next;
    _fade
      ..duration = duration
      ..forward(from: 0);
  }

  void _onFadeStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || _from == null || !mounted) {
      return;
    }
    setState(() {
      _from?.dispose();
      _from = null;
    });
  }

  @override
  void dispose() {
    _driver.stop();
    _phase.dispose();
    _fadeCurve.dispose();
    _fade.dispose();
    _from?.dispose();
    _to.dispose();
    _pixiShader?.dispose();
    super.dispose();
  }

  /// 只有动态样式（pixi / mesh）+ 动态模式 + 动效开 + 未被别的路由盖住才要帧。
  void _syncDriver() {
    final bool motion =
        widget.animate &&
        !widget.style.isStill &&
        fushiMotionEnabled(context) &&
        TickerMode.valuesOf(context).enabled;
    if (motion && !_driver.isActive) {
      _lastFrameMicros = null;
      _driver.start();
    } else if (!motion && _driver.isActive) {
      // 停在当前相位（静态 = 定格，不跳回起点）。
      _driver.stop();
    }
  }

  void _onFrame(int frameMicros) {
    final int? last = _lastFrameMicros;
    _lastFrameMicros = frameMicros;
    if (last == null) return;
    // 累加真实流逝时间（秒；单帧封顶 100ms：后台恢复后不跳一大截）。
    final int dt = (frameMicros - last).clamp(0, 100000);
    _phase.value = (_phase.value + dt / 1e6) % _kClockWrapSeconds;
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    _to.updateTheme(cs);
    _from?.updateTheme(cs);
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.infinite,
        isComplex: true,
        painter: _BackdropPainter(
          phase: _phase,
          fade: _fadeCurve,
          to: _to,
          from: _from,
          pixiShader: _pixiShader,
          saturation: widget.saturation,
          blur: widget.blur,
          devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
          scheme: cs,
        ),
      ),
    );
  }
}

/// 一层背景（一首歌 × 一种样式）：素材引用 + 自己的低分辨率离屏图缓存 + 回退画法。
class _BackdropLayer {
  _BackdropLayer(this.source, this.style) {
    source.retain();
  }

  final _BackdropSource source;
  final MusicLyricsBackdropStyle style;
  final _LowResCache cache = _LowResCache();

  /// 无封面回退网格的控制点颜色与底色（随主题算，见 [updateTheme]）。
  List<int> grid = const <int>[];
  Color base = const Color(0xFF000000);
  ColorScheme? _scheme;

  ui.Image? get image => source.image;
  ui.Image? get meshTexture => source.meshTexture;
  MusicHermiteMesh get mesh => source.mesh;
  ({List<double> angles, double bend}) get pixiPose => source.pixiPose;

  /// pixi 着色器取样的极小封面；不是 pixi 样式或没有封面时 null（走离屏回退）。
  ui.Image? get pixiTexture =>
      style == MusicLyricsBackdropStyle.pixi ? source.pixiTexture : null;

  /// 主题变了才重算回退网格 / 底色，并作废离屏图（离屏图内容取决于它们）。
  void updateTheme(ColorScheme cs) {
    if (_scheme == cs) return;
    _scheme = cs;
    final MusicBackdropPalette palette = source.palette;
    grid = palette.isEmpty
        ? musicMeshGridFromColors(<Color>[
            cs.primaryContainer,
            cs.tertiaryContainer,
            cs.secondaryContainer,
            cs.surfaceContainer,
          ], kMusicMeshGridSize)
        : palette.grid;
    base = palette.isEmpty ? cs.surface : Color(palette.dominant.first);
    cache.invalidate();
  }

  void dispose() {
    cache.dispose();
    source.release();
  }

  void _paintScene(Canvas canvas, Size size, double p, double blur) {
    final Rect bounds = Offset.zero & size;
    canvas.drawRect(bounds, Paint()..color = base);
    final ui.Image? cover = image;
    // 没有封面时 pixi / classic 也退回 mesh（主题色网格）。
    final MusicLyricsBackdropStyle effective = cover == null
        ? MusicLyricsBackdropStyle.meshGradient
        : style;
    switch (effective) {
      case MusicLyricsBackdropStyle.pixi:
        _paintPixi(canvas, size, cover!, p);
      case MusicLyricsBackdropStyle.meshGradient:
        final ui.Image? texture = meshTexture;
        texture == null
            ? _paintMesh(canvas, size, p)
            : _paintCoverMesh(canvas, size, texture, p);
      case MusicLyricsBackdropStyle.classic:
      case MusicLyricsBackdropStyle.image:
        _paintStill(canvas, size, cover!, blur);
    }
  }

  // 四层封面：① 边长取长边 ×√2、居中慢转（任意角度都铺满）；② 0.8 倍、在
  // (w/2.5, h/2.5) 反向转得快一倍；③ 0.5 倍、沿对角线来回（≈140 s 一个来回）；
  // ④ 0.25 倍、居中略偏反转。整组一次超大模糊 + 提饱和度 / 对比度。
  void _paintPixi(Canvas canvas, Size size, ui.Image cover, double sec) {
    final Rect bounds = Offset.zero & size;
    final double w = size.width;
    final double h = size.height;
    final double maxSide = size.longestSide;
    final Rect src = Rect.fromLTWH(
      0,
      0,
      cover.width.toDouble(),
      cover.height.toDouble(),
    );
    final double orbit = math.cos(sec * 0.045);
    final List<({Offset c, double side, double rot})> layers =
        <({Offset c, double side, double rot})>[
          (
            c: Offset(w / 2, h / 2),
            side: maxSide * math.sqrt2,
            rot: 0.06 * sec,
          ),
          (c: Offset(w / 2.5, h / 2.5), side: maxSide * 0.8, rot: -0.12 * sec),
          (
            c: Offset(w / 2 + w / 4 * orbit, h / 2 + w / 4 * orbit),
            side: maxSide * 0.5,
            rot: 0.06 * sec,
          ),
          (
            c: Offset(w / 2 + w / 40, h / 2 + w / 40),
            side: maxSide * 0.25,
            rot: -0.08 * sec,
          ),
        ];
    // 先把四层画进一张极小的图（长边 [_kPixiTinySide] 像素）：封面在这里被双线性
    // 缩到只剩大色块，本身就是一次超大模糊。再用三次插值放大回离屏图并补一次小
    // 模糊。不在离屏图上直接做超大 sigma 的模糊——Impeller 会先降采样再双线性放
    // 大，两次放大叠起来就是看得见的方格。
    final double tinyScale = _kPixiTinySide / maxSide;
    final int tw = math.max(1, (w * tinyScale).ceil());
    final int th = math.max(1, (h * tinyScale).ceil());
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas tiny = Canvas(recorder)..scale(tinyScale);
    for (final ({Offset c, double side, double rot}) l in layers) {
      tiny
        ..save()
        ..translate(l.c.dx, l.c.dy)
        ..rotate(l.rot);
      tiny.drawImageRect(
        cover,
        src,
        Rect.fromCenter(center: Offset.zero, width: l.side, height: l.side),
        Paint()..filterQuality = FilterQuality.medium,
      );
      tiny.restore();
    }
    final ui.Picture picture = recorder.endRecording();
    final ui.Image small = picture.toImageSync(tw, th);
    picture.dispose();
    final double sigma = maxSide * 0.025;
    canvas.saveLayer(
      bounds,
      Paint()
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: TileMode.mirror,
        )
        ..colorFilter = const ColorFilter.matrix(_pixiGrade),
    );
    canvas.drawImageRect(
      small,
      Rect.fromLTWH(0, 0, tw.toDouble(), th.toDouble()),
      bounds,
      Paint()..filterQuality = FilterQuality.high,
    );
    canvas.restore();
    small.dispose();
  }

  /// pixi 的调色：饱和度 ×1.5、对比度 ×1.2（围绕中灰）。压暗交给最终的主题矩阵。
  static const List<double> _pixiGrade = <double>[
    1.6724, -0.4291, -0.0433, 0, -25.6, //
    -0.1276, 1.3709, -0.0433, 0, -25.6, //
    -0.1276, -0.4291, 1.7567, 0, -25.6, //
    0, 0, 0, 1, 0,
  ];

  // 封面 mesh：曲面铺在以画布中心为心、边长 = 长边的正方形上（短边方向裁掉），
  // 贴图坐标每帧绕 (0.2, 0.2) 转 [_kMeshSpinPerSecond]·t 弧度后平移到中心，镜像
  // 平铺取样；最后乘一圈暗角（中心 1 → 边缘 0.6）。
  void _paintCoverMesh(Canvas canvas, Size size, ui.Image texture, double sec) {
    final MusicHermiteMesh m = mesh;
    final double half = size.longestSide / 2;
    final Offset c = size.center(Offset.zero);
    final double angle = sec * _kMeshSpinPerSecond;
    final double cs = math.cos(angle);
    final double sn = math.sin(angle);
    final double tw = texture.width.toDouble();
    final double th = texture.height.toDouble();
    final int n = m.side * m.side;
    final Float32List pos = Float32List(n * 2);
    final Float32List tex = Float32List(n * 2);
    for (int i = 0; i < n * 2; i += 2) {
      pos[i] = c.dx + m.positions[i] * half;
      pos[i + 1] = c.dy - m.positions[i + 1] * half;
      final double u = m.uvs[i] - 0.2;
      final double v = m.uvs[i + 1] - 0.2;
      tex[i] = (cs * u - sn * v + 0.5) * tw;
      tex[i + 1] = (sn * u + cs * v + 0.5) * th;
    }
    final ui.Vertices vertices = ui.Vertices.raw(
      VertexMode.triangles,
      pos,
      textureCoordinates: tex,
      indices: m.indices,
    );
    canvas.drawVertices(
      vertices,
      BlendMode.srcOver,
      Paint()
        ..filterQuality = FilterQuality.medium
        ..shader = ImageShader(
          texture,
          TileMode.mirror,
          TileMode.mirror,
          Matrix4.identity().storage,
          filterQuality: FilterQuality.medium,
        ),
    );
    vertices.dispose();
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..blendMode = BlendMode.modulate
        ..shader = ui.Gradient.radial(
          c,
          half * 1.6,
          const <Color>[Colors.white, Colors.white, Color(0xFF999999)],
          const <double>[0, 0.375, 1],
        ),
    );
  }

  void _paintMesh(Canvas canvas, Size size, double sec) {
    const int n = kMusicMeshGridSize;
    final double p = (sec / _kFallbackMeshPeriodSeconds) % 1.0;
    final MusicMeshSurface surface = buildMusicMeshSurface(
      points: musicMeshControlPoints(n, p),
      colors: musicMeshAnimatedColors(grid, n, p),
      n: n,
    );
    final Float32List pos = surface.positions;
    final Float32List scaled = Float32List(pos.length);
    for (int i = 0; i < pos.length; i += 2) {
      scaled[i] = pos[i] * size.width;
      scaled[i + 1] = pos[i + 1] * size.height;
    }
    final ui.Vertices vertices = ui.Vertices.raw(
      VertexMode.triangles,
      scaled,
      colors: surface.colors,
      indices: surface.indices,
    );
    // 顶点 Gouraud 着色在三角形边上会有极淡的折痕，低分辨率上轻模糊一次抹平。
    final double sigma = size.longestSide * 0.02;
    canvas.saveLayer(
      Offset.zero & size,
      Paint()
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: TileMode.mirror,
        ),
    );
    // BlendMode.dst：只用顶点颜色（Paint 没有 shader）。
    canvas.drawVertices(vertices, BlendMode.dst, Paint());
    canvas.restore();
    vertices.dispose();
  }

  /// 静态铺图（经典封面 / 自选图片）：图片保持宽高比铺满，按 [blur] 模糊。模糊越强
  /// 放得越大（最多 1.2 倍，模糊边缘不露底）；[blur] = 0 时原样铺满、不开模糊层。
  void _paintStill(Canvas canvas, Size size, ui.Image picture, double blur) {
    final Rect bounds = Offset.zero & size;
    final double b = blur.clamp(
      kMusicLyricsBackdropBlurMin,
      kMusicLyricsBackdropBlurMax,
    );
    final Rect dst = musicBackdropCoverRect(
      size,
      Size(picture.width.toDouble(), picture.height.toDouble()),
      zoom: 1 + 0.2 * math.min(1.0, b),
    );
    final double sigma = size.longestSide * _kStillBlurSigmaFraction * b;
    final bool blurred = sigma > 0;
    if (blurred) {
      canvas.saveLayer(
        bounds,
        Paint()
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: sigma,
            sigmaY: sigma,
            tileMode: TileMode.mirror,
          ),
      );
    }
    canvas.drawImageRect(
      picture,
      Rect.fromLTWH(0, 0, picture.width.toDouble(), picture.height.toDouble()),
      dst,
      Paint()
        ..filterQuality = blurred ? FilterQuality.low : FilterQuality.medium,
    );
    if (blurred) canvas.restore();
  }
}

/// 背景画家：pixi 层且着色器 + 小贴图就绪时整屏跑着色器（调色矩阵也在着色器里做，不再
/// 另叠一遍 [ColorFilter]）；其余样式贴低分辨率离屏图。交叉淡化：两层都走着色器时在
/// 一次 pass 内按 [fade] 混合；否则先画旧层、再按 [fade] 的不透明度叠新层。
class _BackdropPainter extends CustomPainter {
  _BackdropPainter({
    required this.phase,
    required this.fade,
    required this.to,
    required this.from,
    required this.pixiShader,
    required this.saturation,
    required this.blur,
    required this.devicePixelRatio,
    required this.scheme,
  }) : super(repaint: Listenable.merge(<Listenable>[phase, fade]));

  /// 流动时钟（秒）。
  final ValueListenable<double> phase;

  /// 新层 [to] 的权重（0 → 1）。
  final Animation<double> fade;
  final _BackdropLayer to;

  /// 正在淡出的旧层（没有淡化时 null）。
  final _BackdropLayer? from;
  final ui.FragmentShader? pixiShader;
  final double saturation;

  /// 静态铺图的模糊强度倍数。
  final double blur;
  final double devicePixelRatio;
  final ColorScheme scheme;

  bool _shaderReady(_BackdropLayer l) =>
      pixiShader != null && l.pixiTexture != null;

  List<double> _matrixFor(_BackdropLayer l, {required bool shader}) =>
      musicBackdropColorMatrix(
        saturation: saturation,
        brightness: scheme.brightness,
        // 封面 mesh 的贴图已压过亮度、还有暗角，再按默认比例压会发闷；pixi
        // 着色器的调色里已经压暗并封顶亮度，不再叠主题压暗。
        darkKeep: shader
            ? 1.0
            : l.style == MusicLyricsBackdropStyle.meshGradient &&
                  l.meshTexture != null
            ? 0.85
            : null,
      );

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final _BackdropLayer? under = from;
    final double t = under == null ? 1 : fade.value.clamp(0.0, 1.0);
    if (under == null || t >= 1) {
      _drawLayer(canvas, size, to, alpha: 1);
      return;
    }
    if (_shaderReady(under) && _shaderReady(to)) {
      _drawShader(canvas, size, a: under, b: to, mix: t, alpha: 1);
      return;
    }
    _drawLayer(canvas, size, under, alpha: 1);
    if (t > 0) _drawLayer(canvas, size, to, alpha: t);
  }

  void _drawLayer(
    Canvas canvas,
    Size size,
    _BackdropLayer l, {
    required double alpha,
  }) {
    if (_shaderReady(l)) {
      _drawShader(canvas, size, a: l, b: l, mix: 0, alpha: alpha);
      return;
    }
    // 有图的静态铺图按模糊强度定离屏图大小；流体样式（含没有图时的主题色回退）用小图。
    final bool still = l.style.isStill && l.image != null;
    final Size low = still
        ? musicStillBackdropRenderSize(
            size,
            blur: blur,
            devicePixelRatio: devicePixelRatio,
          )
        : musicBackdropRenderSize(size);
    if (low.isEmpty) return;
    final double p = phase.value;
    final ui.Image frame = l.cache.resolve(
      low,
      p,
      variant: still ? blur : null,
      (Canvas c, Size s) {
        l._paintScene(c, s, p, blur);
        MusicLyricsBackdrop.debugOnFrameRendered?.call(l.style);
      },
    );
    canvas.drawImageRect(
      frame,
      Rect.fromLTWH(0, 0, frame.width.toDouble(), frame.height.toDouble()),
      Offset.zero & size,
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, alpha)
        ..filterQuality = FilterQuality.high
        ..colorFilter = ColorFilter.matrix(_matrixFor(l, shader: false)),
    );
  }

  /// 整屏一次着色器：[a] 与 [b] 两层按 [mix] 混合（只画一层时 a == b、mix = 0），调色
  /// 矩阵与不透明度 [alpha] 都在着色器里做。uniform 布局见 `music_backdrop_pixi.frag`。
  void _drawShader(
    Canvas canvas,
    Size size, {
    required _BackdropLayer a,
    required _BackdropLayer b,
    required double mix,
    required double alpha,
  }) {
    final ui.FragmentShader shader = pixiShader!;
    final ui.Image ta = a.pixiTexture!;
    final ui.Image tb = b.pixiTexture!;
    final List<double> m = _matrixFor(b, shader: true);
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, phase.value)
      ..setFloat(3, ta.width.toDouble())
      ..setFloat(4, ta.height.toDouble())
      ..setFloat(5, a.pixiPose.angles[0])
      ..setFloat(6, a.pixiPose.angles[1])
      ..setFloat(7, a.pixiPose.angles[2])
      ..setFloat(8, a.pixiPose.angles[3])
      ..setFloat(9, a.pixiPose.bend)
      ..setFloat(10, b.pixiPose.angles[0])
      ..setFloat(11, b.pixiPose.angles[1])
      ..setFloat(12, b.pixiPose.angles[2])
      ..setFloat(13, b.pixiPose.angles[3])
      ..setFloat(14, b.pixiPose.bend)
      ..setFloat(15, mix)
      ..setFloat(16, alpha);
    // 调色矩阵前三行：系数 r, g, b + 偏移（0–255 量纲换成 0–1）；alpha 行恒等。
    int i = 17;
    for (int row = 0; row < 3; row++) {
      shader
        ..setFloat(i++, m[row * 5])
        ..setFloat(i++, m[row * 5 + 1])
        ..setFloat(i++, m[row * 5 + 2])
        ..setFloat(i++, m[row * 5 + 4] / 255);
    }
    shader
      ..setImageSampler(0, ta, filterQuality: FilterQuality.low)
      ..setImageSampler(1, tb, filterQuality: FilterQuality.low);
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
    MusicLyricsBackdrop.debugOnFrameRendered?.call(
      MusicLyricsBackdropStyle.pixi,
    );
  }

  @override
  bool shouldRepaint(covariant _BackdropPainter old) =>
      !identical(old.to, to) ||
      !identical(old.from, from) ||
      !identical(old.pixiShader, pixiShader) ||
      old.saturation != saturation ||
      old.blur != blur ||
      old.devicePixelRatio != devicePixelRatio ||
      old.scheme != scheme ||
      old.phase != phase ||
      old.fade != fade;
}

/// 低分辨率离屏图缓存：尺寸、相位与画法参数 [variant]（静态铺图的模糊强度）都没变时
/// 复用上一张（静态模式就此只渲染一次）。
class _LowResCache {
  ui.Image? _image;
  Size? _size;
  double? _phase;
  double? _variant;

  void invalidate() => _phase = null;

  ui.Image resolve(
    Size size,
    double phase,
    void Function(Canvas canvas, Size size) paint, {
    double? variant,
  }) {
    final ui.Image? cached = _image;
    if (cached != null &&
        _size == size &&
        _phase == phase &&
        _variant == variant) {
      return cached;
    }
    final int w = size.width.round();
    final int h = size.height.round();
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    paint(Canvas(recorder), Size(w.toDouble(), h.toDouble()));
    final ui.Picture picture = recorder.endRecording();
    final ui.Image image = picture.toImageSync(w, h);
    picture.dispose();
    _image?.dispose();
    _image = image;
    _size = size;
    _phase = phase;
    _variant = variant;
    return image;
  }

  void dispose() {
    _image?.dispose();
    _image = null;
  }
}

/// 按 [_kFrameMicros] 档位要帧的驱动（同 FushiMeshBackdrop 的做法：Ticker 一开
/// 就逐 vsync 出整帧，这里只在需要时 `scheduleFrameCallback`；后台 / 熄屏时引擎
/// 不出帧，链条自然停住）。
class _BackdropFrameDriver {
  _BackdropFrameDriver({required this.onFrame});

  final void Function(int frameMicros) onFrame;

  Timer? _timer;
  int? _callbackId;
  bool _active = false;

  bool get isActive => _active;

  void start() {
    if (_active) return;
    _active = true;
    _callbackId = SchedulerBinding.instance.scheduleFrameCallback(_handle);
  }

  void stop() {
    _active = false;
    _timer?.cancel();
    _timer = null;
    final int? id = _callbackId;
    if (id != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(id);
      _callbackId = null;
    }
  }

  void _handle(Duration _) {
    _callbackId = null;
    if (!_active) return;
    final int now =
        SchedulerBinding.instance.currentSystemFrameTimeStamp.inMicroseconds;
    onFrame(now);
    if (!_active) return;
    final int wait = _kFrameMicros - now % _kFrameMicros;
    _timer = Timer(Duration(microseconds: wait), () {
      _timer = null;
      if (_active) {
        _callbackId = SchedulerBinding.instance.scheduleFrameCallback(_handle);
      }
    });
  }
}
