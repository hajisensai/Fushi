// 雾笺 / 町景的降成本实现与原画法逐像素对照：窗外光点（贴图 vs 椭圆 + MaskFilter）；一帧光栅化一次的场景
// 纹理（清晰一遍与模糊层里）vs 直接重放场景 Picture。观感必须不变，差异只允许在抗锯齿 / 重采样量级。
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_scene_raster.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/nebbia/nebbia_window.dart';

const int _w = 320;
const int _h = 200;

Future<Uint8List> _pixels(void Function(Canvas canvas) paint) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final Canvas canvas = Canvas(rec);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, _w * 1.0, _h * 1.0),
    Paint()..color = const Color(0xFF000000),
  );
  paint(canvas);
  final ui.Picture pic = rec.endRecording();
  final ui.Image image = await pic.toImage(_w, _h);
  pic.dispose();
  final ByteData data = (await image.toByteData())!;
  image.dispose();
  return data.buffer.asUint8List();
}

/// 两张图逐通道的（最大差, 平均差），0..255。
(int, double) _diff(Uint8List a, Uint8List b) {
  int max = 0;
  int sum = 0;
  for (int i = 0; i < a.length; i++) {
    final int d = (a[i] - b[i]).abs();
    sum += d;
    if (d > max) max = d;
  }
  return (max, sum / a.length);
}

/// 原画法：椭圆 + 与半径成正比的高斯 MaskFilter，加色混合。
void _referenceGlow(
  Canvas canvas,
  Offset c,
  double r,
  Color color,
  double k, {
  double streak = 0,
  double stretchY = 1,
}) {
  canvas.drawOval(
    Rect.fromCenter(
      center: c,
      width: 2 * (r + streak),
      height: 2 * r * stretchY,
    ),
    Paint()
      ..blendMode = BlendMode.plus
      ..color = color.withValues(alpha: math.min(1, k * 0.85))
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.7),
  );
  if (k > 1.2) {
    canvas.drawOval(
      Rect.fromCenter(center: c, width: r + 2 * streak, height: r * stretchY),
      Paint()
        ..blendMode = BlendMode.plus
        ..color = Color.lerp(
          color,
          const Color(0xFFFFFFFF),
          0.5,
        )!.withValues(alpha: math.min(1, (k - 1.2) * 0.5))
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.35),
    );
  }
}

void main() {
  group('窗外光点贴图与椭圆 + MaskFilter 一致', () {
    final List<(String, double, double, double, double)> cases =
        <(String, double, double, double, double)>[
          // (说明, 半径, 拖影, 纵向拉伸, 强度)
          ('小圆点', 6, 0, 1, 0.8),
          ('大光晕', 40, 0, 1, 0.4),
          ('带亮核', 14, 0, 1, 2.0),
          ('横向拖影', 8, 18, 1, 1.6),
          ('路面倒影', 7, 0, 4.5, 0.6),
          ('拖影 + 倒影 + 亮核', 9, 10, 2.2, 1.8),
        ];
    for (final (String name, double r, double streak, double sy, double k)
        in cases) {
      testWidgets(name, (WidgetTester tester) async {
        const Offset c = Offset(_w / 2, _h / 2);
        const Color color = Color(0xFFFFB060);
        final (Uint8List, Uint8List)? out = await tester.runAsync(
          () async => (
            await _pixels(
              (Canvas canvas) => _referenceGlow(
                canvas,
                c,
                r,
                color,
                k,
                streak: streak,
                stretchY: sy,
              ),
            ),
            await _pixels(
              (Canvas canvas) => nebbiaGlow(
                canvas,
                c,
                r,
                color,
                k,
                streak: streak,
                stretchY: sy,
              ),
            ),
          ),
        );
        final (int max, double mean) = _diff(out!.$1, out.$2);
        expect(
          max,
          lessThanOrEqualTo(12),
          reason: '$name：最大通道差 $max（平均 ${mean.toStringAsFixed(2)}）',
        );
        expect(mean, lessThan(1.0), reason: '$name：平均通道差 $mean');
      });
    }
  });

  testWidgets('场景纹理与直接重放场景一致（清晰 + 雾层 / 景深的模糊层）', (WidgetTester tester) async {
    const Size size = Size(_w * 1.0, _h * 1.0);
    // 一张有高频细节的「窗外」：天空 + 亮窗格网格 + 几个光点 + 一道斜光。
    final ui.PictureRecorder rec = ui.PictureRecorder();
    final Canvas sc = Canvas(rec)
      // 真窗外第一笔就是整屏天空：模糊层的内容边界是全屏（clamp 按内容边界延伸边缘）。
      ..drawRect(
        Offset.zero & size,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset.zero,
            const Offset(0, _h * 1.0),
            <Color>[const Color(0xFF0B1020), const Color(0xFF2A3350)],
          ),
      );
    for (int y = 20; y < 140; y += 7) {
      for (int x = 10; x < 300; x += 6) {
        if ((x * 7 + y * 3) % 5 < 2) {
          sc.drawRect(
            Rect.fromLTWH(x.toDouble(), y.toDouble(), 3, 4),
            Paint()..color = const Color(0xFFFFC780),
          );
        }
      }
    }
    sc
      ..drawCircle(
        const Offset(80, 160),
        18,
        Paint()..color = const Color(0xFF66AAFF),
      )
      ..drawLine(
        const Offset(200, 0),
        const Offset(300, 200),
        Paint()
          ..strokeWidth = 4
          ..color = const Color(0xFFFFFFFF),
      );
    final ui.Picture scene = rec.endRecording();
    const double h = _h * 1.0;
    for (final (double sigma, BlendMode mode, double alpha)
        in <(double, BlendMode, double)>[
          (0.018 * h * 4, BlendMode.srcOver, 1),
          (0.05 * h * 4, BlendMode.plus, 0.8),
        ]) {
      void layer(Canvas canvas, void Function(Canvas canvas) content) {
        canvas.saveLayer(
          Offset.zero & size,
          Paint()
            ..blendMode = mode
            ..color = Color.fromRGBO(0, 0, 0, alpha)
            ..imageFilter = ui.ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: TileMode.clamp,
            ),
        );
        content(canvas);
        canvas.restore();
      }

      final (Uint8List, Uint8List)? out = await tester.runAsync(
        () async => (
          await _pixels(
            (Canvas canvas) =>
                layer(canvas, (Canvas c) => c.drawPicture(scene)),
          ),
          await _pixels((Canvas canvas) {
            final LyricVisualizerSceneRaster window =
                LyricVisualizerSceneRaster.of(
                  scene,
                  size,
                  shift: Offset.zero,
                  devicePixelRatio: 1,
                );
            layer(canvas, window.paint);
            window.dispose();
          }),
        ),
      );
      final (int max, double mean) = _diff(out!.$1, out.$2);
      expect(
        max,
        lessThanOrEqualTo(10),
        reason: 'sigma $sigma：最大通道差 $max（平均 ${mean.toStringAsFixed(2)}）',
      );
      expect(mean, lessThan(1.5), reason: 'sigma $sigma：平均通道差 $mean');
    }
    final (Uint8List, Uint8List)? sharp = await tester.runAsync(
      () async => (
        await _pixels((Canvas canvas) => canvas.drawPicture(scene)),
        await _pixels((Canvas canvas) {
          final LyricVisualizerSceneRaster window =
              LyricVisualizerSceneRaster.of(
                scene,
                size,
                shift: Offset.zero,
                devicePixelRatio: 1,
              );
          window.paint(canvas);
          window.dispose();
        }),
      ),
    );
    final (int sMax, double sMean) = _diff(sharp!.$1, sharp.$2);
    expect(sMax, lessThanOrEqualTo(2), reason: '清晰窗外：最大通道差 $sMax（平均 $sMean）');
    scene.dispose();
  });
}
