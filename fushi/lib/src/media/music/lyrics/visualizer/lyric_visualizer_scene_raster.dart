/// 一帧场景的光栅纹理：同一帧要画好几遍的场景（清晰一遍 + 若干层模糊）只光栅化一次。
///
/// 场景录满了几何，每次 `drawPicture` 都要整张重新光栅化；同一帧在多个模糊层里重放就重复付这笔钱。
/// 光栅化成与屏幕像素对齐的纹理后再画回，画出来与直接重放逐像素相同，模糊仍由调用方原来的
/// `saveLayer` + `ImageFilter.blur` 做。纯渲染工具，与设计系统无关。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

class LyricVisualizerSceneRaster {
  LyricVisualizerSceneRaster._(this._image, this._dst);

  /// 把 [scene] 平移 [shift] 后按 [devicePixelRatio] 光栅化，铺满 [size]（逻辑像素）。
  factory LyricVisualizerSceneRaster.of(
    ui.Picture scene,
    Size size, {
    Offset shift = Offset.zero,
    required double devicePixelRatio,
  }) {
    final int w = math.max(1, (size.width * devicePixelRatio).round());
    final int h = math.max(1, (size.height * devicePixelRatio).round());
    final ui.PictureRecorder rec = ui.PictureRecorder();
    Canvas(rec)
      ..scale(devicePixelRatio)
      ..translate(shift.dx, shift.dy)
      ..drawPicture(scene);
    final ui.Picture shifted = rec.endRecording();
    final ui.Image image = shifted.toImageSync(w, h);
    shifted.dispose();
    return LyricVisualizerSceneRaster._(
      image,
      Rect.fromLTWH(0, 0, w / devicePixelRatio, h / devicePixelRatio),
    );
  }

  final ui.Image _image;
  final Rect _dst;

  /// 原尺寸画回（与屏幕像素一一对应）。
  void paint(Canvas canvas) => canvas.drawImageRect(
    _image,
    Rect.fromLTWH(0, 0, _image.width.toDouble(), _image.height.toDouble()),
    _dst,
    Paint(),
  );

  /// 图已录进画布（显示列表持有引用），这里只放掉 Dart 侧句柄。
  void dispose() => _image.dispose();
}
