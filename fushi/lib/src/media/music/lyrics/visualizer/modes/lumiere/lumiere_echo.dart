/// 绘光的背景歌词（folia `text/lyricEcho.ts`）：不是整句，而是「采集」来的分词。每个词被唱到时，
/// 就在主光源附近出现一个巨大的空心字碎片，随后沿主光束的方向缓慢漂下去，约 7 秒淡出；碎片的大小、
/// 倾斜、拉伸按种子。漂的过程中词会被拆开：字彼此散开、转动、斜切。
///
/// 按需栅格化：随机量构建时一次抽完；一行的空心字只在这一行第一个碎片出现前 [_prepareAhead] 秒才画
/// （一帧最多提前画一行），最后一个碎片消失后就释放。画面由场景按帧画（见 `LumiereScene._paintEcho`）。
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_runtime.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_glyph_atlas.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_math.dart';

/// 一个碎片存在多久（秒）。
const double kLumiereEchoLife = 7;

/// 沿光束漂多快（高度单位 / 秒）。
const double kLumiereEchoSpeed = 0.075;

/// 从离光源多远的地方出现（高度单位）。
const double kLumiereEchoBirthDistance = 0.08;

/// 碎片出现前多久把这一行的空心字画好（秒）。
const double _prepareAhead = 3;

/// 空心字的描边宽度（占字号）。
const double _outline = 0.012;

/// 字距（占字号）。
const double _letterSpacing = 0.04;

/// 画布边长上限（物理像素）：超大的背景字按它降分辨率。
const double _maxCanvasPx = 4096;

final RegExp _wordLike = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// 一个词的碎片。
class LumiereEchoFragment {
  LumiereEchoFragment._({
    required this.birth,
    required this.line,
    required this.start,
    required this.end,
    required this.across,
    required this.speed,
    required this.scale,
    required this.rotation,
    required this.stretch,
    required this.shear,
    required this.spin,
    required this.glyphDx,
    required this.glyphDy,
    required this.glyphSpeed,
    required this.glyphSpin,
  });

  /// 词被唱到的时刻（秒）。
  final double birth;

  /// 所在行（[LumiereEcho.lines] 的下标）与词在行里的字范围 [start, end)。
  final int line;
  final int start;
  final int end;

  /// 横向位置（占光束半宽的倍数，−1.4..1.4）与漂移速度倍率。
  final double across;
  final double speed;

  /// 字号倍率、倾斜、横向拉伸、斜切增长、自转速度。
  final double scale;
  final double rotation;
  final double stretch;
  final double shear;
  final double spin;

  /// 拆开时每个字的方向（单位向量）、速度与转动。
  final Float64List glyphDx;
  final Float64List glyphDy;
  final Float64List glyphSpeed;
  final Float64List glyphSpin;

  /// 碎片在 ([x], [y]) 、出现 [age] 秒时的局部变换（Pixi 容器：位置、转动、横向拉伸的缩放、斜切）。
  Float64List matrixAt(double x, double y, double age) {
    final double rot = rotation + spin * age;
    final double kx = shear * age;
    final double sx = scale * stretch;
    final double sy = scale;
    return Float64List(16)
      ..[0] = math.cos(rot) * sx
      ..[1] = math.sin(rot) * sx
      ..[4] = -math.sin(rot - kx) * sy
      ..[5] = math.cos(rot - kx) * sy
      ..[10] = 1
      ..[12] = x
      ..[13] = y
      ..[15] = 1;
  }
}

/// 一行空心字的光栅：每个字一格，排成一行。
class LumiereEchoRaster {
  LumiereEchoRaster._(
    this.image,
    this.cells,
    this.left,
    this.right,
    this.pixelRatio,
    this.fontPx,
    this.style,
  );

  final ui.Image image;

  /// 每个字在图里的格子（物理像素；空白为 [Rect.zero]）。
  final List<Rect> cells;

  /// 每个字在行里的左右边（逻辑像素，按 [fontPx] 排）。
  final Float64List left;
  final Float64List right;
  final double pixelRatio;
  final double fontPx;
  final LumiereGlyphStyle style;

  void dispose() => image.dispose();
}

/// 一行：它的碎片范围与出现时段，以及（画好时的）空心字。
class LumiereEchoLine {
  LumiereEchoLine._(this.line, this.from, this.to);

  final LyricVisualizerLine line;

  /// 第一个与最后一个碎片出现的时刻。
  final double from;
  final double to;
  LumiereEchoRaster? raster;
}

/// 一个单元的背景歌词。
class LumiereEcho {
  LumiereEcho(
    List<LyricVisualizerLine> lines,
    String seed, {
    required this.size,
  }) {
    final LumiereRng rng = lumiereRng('$seed:echo');
    for (final LyricVisualizerLine l in lines) {
      final int first = fragments.length;
      final int lineIndex = this.lines.length;
      for (final LyricVisualizerWord w in l.words) {
        if (!_wordLike.hasMatch(w.text)) continue;
        final int start = w.firstGlyph;
        final int end = math.min(w.firstGlyph + w.glyphCount, l.glyphs.length);
        if (end <= start) continue;
        final double across = (rng() - 0.5) * 2.8;
        final double speed = 0.7 + rng() * 0.7;
        final double scale = 0.4 + rng() * 0.6;
        final double rotation = (rng() - 0.5) * 0.9;
        final double stretch = 0.75 + rng() * 0.7;
        final double shear = (rng() - 0.5) * 0.12;
        final double spin = (rng() - 0.5) * 0.08;
        final int n = end - start;
        final Float64List dx = Float64List(n);
        final Float64List dy = Float64List(n);
        final Float64List sp = Float64List(n);
        final Float64List sn = Float64List(n);
        for (int k = 0; k < n; k++) {
          final double angle = rng() * math.pi * 2;
          dx[k] = math.cos(angle);
          dy[k] = math.sin(angle);
          sp[k] = 0.3 + rng() * 0.9;
          sn[k] = (rng() - 0.5) * 0.5;
        }
        fragments.add(
          LumiereEchoFragment._(
            birth: l.glyphs[start].startMs / 1000,
            line: lineIndex,
            start: start,
            end: end,
            across: across,
            speed: speed,
            scale: scale,
            rotation: rotation,
            stretch: stretch,
            shear: shear,
            spin: spin,
            glyphDx: dx,
            glyphDy: dy,
            glyphSpeed: sp,
            glyphSpin: sn,
          ),
        );
      }
      if (fragments.length == first) continue;
      double from = double.infinity;
      double to = double.negativeInfinity;
      for (int i = first; i < fragments.length; i++) {
        from = math.min(from, fragments[i].birth);
        to = math.max(to, fragments[i].birth);
      }
      this.lines.add(LumiereEchoLine._(l, from, to));
    }
  }

  /// 碎片最大的字号（占画面高度）。
  final double size;
  final List<LumiereEchoFragment> fragments = <LumiereEchoFragment>[];
  final List<LumiereEchoLine> lines = <LumiereEchoLine>[];

  /// 正画着空心字的行数（测试用）。
  @visibleForTesting
  int get debugRasterizedLines =>
      lines.where((LumiereEchoLine l) => l.raster != null).length;

  /// 按时间画 / 释放：碎片已经出现的行立刻画；快出现的行一帧最多提前画一行；碎片全部消失、
  /// 或时间退回到出现之前的行释放。字号 / 分辨率 / 字体变了的行重画。
  void prepare(
    double time, {
    required double fontPx,
    required double pixelRatio,
    required LumiereGlyphStyle style,
  }) {
    int budget = 1;
    for (final LumiereEchoLine l in lines) {
      final LumiereEchoRaster? r = l.raster;
      if (time < l.from - _prepareAhead || time > l.to + kLumiereEchoLife) {
        if (r != null) {
          r.dispose();
          l.raster = null;
        }
        continue;
      }
      final bool stale =
          r != null &&
          ((r.fontPx - fontPx).abs() > 0.5 ||
              r.pixelRatio != _ratioFor(l.line, fontPx, pixelRatio, style) ||
              r.style != style);
      if (r != null && !stale) continue;
      if (time >= l.from || budget-- > 0) {
        r?.dispose();
        l.raster = _rasterize(l.line, fontPx, pixelRatio, style);
      }
    }
  }

  void dispose() {
    for (final LumiereEchoLine l in lines) {
      l.raster?.dispose();
      l.raster = null;
    }
  }

  static TextStyle _style(LumiereGlyphStyle s, double fontPx, Paint paint) =>
      TextStyle(
        fontSize: fontPx,
        height: 1,
        fontWeight: s.fontWeight,
        fontFamily: s.fontFamily,
        fontFamilyFallback: s.fontFamilyFallback,
        foreground: paint,
      );

  /// 这一行按 [pixelRatio] 光栅化时画布超没超上限，超了就降。
  static double _ratioFor(
    LyricVisualizerLine line,
    double fontPx,
    double pixelRatio,
    LumiereGlyphStyle style,
  ) {
    final double pad = fontPx * 0.12;
    final double width =
        line.glyphs.length * (fontPx * 1.1 + pad * 2) * pixelRatio;
    return width > _maxCanvasPx
        ? pixelRatio * _maxCanvasPx / width
        : pixelRatio;
  }

  static LumiereEchoRaster _rasterize(
    LyricVisualizerLine line,
    double fontPx,
    double pixelRatio,
    LumiereGlyphStyle style,
  ) {
    final double ratio = _ratioFor(line, fontPx, pixelRatio, style);
    final double pad = fontPx * 0.12;
    final double cellH = fontPx * 1.25 + pad * 2;
    final int n = line.glyphs.length;
    final List<TextPainter?> fills = List<TextPainter?>.filled(n, null);
    final List<TextPainter?> strokes = List<TextPainter?>.filled(n, null);
    final Float64List left = Float64List(n);
    final Float64List right = Float64List(n);
    final List<double> cellX = List<double>.filled(n, 0);
    final List<double> cellW = List<double>.filled(n, 0);
    final Paint fill = Paint()
      ..color = const Color.fromRGBO(255, 255, 255, 0.14);
    final Paint stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = fontPx * _outline
      ..color = const Color(0xFFFFFFFF);
    double x = 0;
    double cursor = 0;
    for (int i = 0; i < n; i++) {
      final LyricVisualizerGlyph g = line.glyphs[i];
      final TextPainter f = TextPainter(
        text: TextSpan(text: g.text, style: _style(style, fontPx, fill)),
        textDirection: TextDirection.ltr,
      )..layout();
      final double width = f.width;
      left[i] = x;
      right[i] = x + width;
      x += width + fontPx * _letterSpacing;
      if (g.isSpace || g.text.trim().isEmpty) {
        f.dispose();
        continue;
      }
      fills[i] = f;
      strokes[i] = TextPainter(
        text: TextSpan(text: g.text, style: _style(style, fontPx, stroke)),
        textDirection: TextDirection.ltr,
      )..layout();
      cellX[i] = cursor;
      cellW[i] = width + pad * 2;
      cursor += cellW[i];
    }
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(recorder)..scale(ratio);
    final List<Rect> cells = List<Rect>.filled(n, Rect.zero);
    for (int i = 0; i < n; i++) {
      final TextPainter? f = fills[i];
      final TextPainter? s = strokes[i];
      if (f == null || s == null) continue;
      final Offset at = Offset(cellX[i] + pad, (cellH - f.height) / 2);
      f.paint(canvas, at);
      s.paint(canvas, at);
      cells[i] = Rect.fromLTWH(
        cellX[i] * ratio,
        0,
        cellW[i] * ratio,
        cellH * ratio,
      );
      f.dispose();
      s.dispose();
    }
    final ui.Picture picture = recorder.endRecording();
    final ui.Image image = picture.toImageSync(
      math.max(1, (cursor * ratio).ceil()),
      math.max(1, (cellH * ratio).ceil()),
    );
    picture.dispose();
    return LumiereEchoRaster._(image, cells, left, right, ratio, fontPx, style);
  }
}
