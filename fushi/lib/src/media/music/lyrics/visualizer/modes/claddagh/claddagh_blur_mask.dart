/// 回环里「本就模糊」的几何图形（副歌轴的光晕）的遮罩缓存：在局部坐标里画成白色遮罩图、跨帧
/// 复用，画的时候用 `ColorFilter.mode(颜色, srcIn)` 着色、照原变换贴上去。同一套做法町景
/// （`machi_blur_mask.dart`）、浮名各有一份（样式目录互不依赖）。
///
/// 为什么：Impeller 每画一次带 MaskFilter 的描边 / 渐变块都要开一张离屏、跑两趟高斯（解析快路
/// `AttemptDrawBlur` 只管纯色填充的矩形 / 圆角矩形 / 椭圆，描边与带着色器的都走整套高斯）。这里
/// 的键只含局部几何与量化后的屏幕缩放，与颜色、透明度、平移、转角无关；贴图带混色滤镜在 Impeller
/// 上是单次绘制（`AttemptColorFilterOptimization`）。
///
/// 观感不变的依据（在 Windows Impeller 上逐像素比过，见各样式测试）：着色结果 = 颜色 × 模糊后的
/// 覆盖度，与原来「用该颜色画再模糊」同式（Impeller 对非纯色的蒙版模糊本来就是先模糊白色几何
/// 覆盖度、再 srcIn 着色）。剩下的差异只来自遮罩的采样网格：Impeller 的高斯按设备 sigma 降采样
/// （`GaussianBlurFilterContents::CalculateScale`），遮罩分辨率一低，降采样的格子就和原画法对不上
/// （实测「遮罩里 sigma 固定 4 / 8 像素」最大差 13～42 级），所以遮罩按设备分辨率画。
///
/// 只用于几何图形，不用于字：字形按设备子像素相位栅格化，缓存的字遮罩在 Impeller 上随相位与原
/// 画法差 2～33 级（同一 sigma 下忽好忽坏），做不到等价。纯工具，与设计系统无关。
library;

import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// 当前画布变换下局部 x / y 方向 1 个单位合多少物理像素（变换两列基向量的长度 × 设备像素比）。
({double x, double y}) claddaghBasisOf(Canvas canvas, double devicePixelRatio) {
  final Float64List m = canvas.getTransform();
  return (
    x: math.sqrt(m[0] * m[0] + m[1] * m[1]) * devicePixelRatio,
    y: math.sqrt(m[4] * m[4] + m[5] * m[5]) * devicePixelRatio,
  );
}

/// 当前画布变换下 1 个局部单位合多少物理像素（取两轴里大的那个）。
double claddaghScreenScaleOf(Canvas canvas, double devicePixelRatio) {
  final ({double x, double y}) b = claddaghBasisOf(canvas, devicePixelRatio);
  return math.max(b.x, b.y);
}

/// 按相对步长 [step]（对数刻度）量化正数：遮罩缓存键用，误差不超过半步。
double claddaghLogStep(double v, double step) {
  final double k = math.log(1 + step);
  return math.exp((math.log(v) / k).roundToDouble() * k);
}

/// 屏幕缩放的量化档（1% 相对步长）：遮罩按它的分辨率画，贴回时缩放偏差不到 0.5%。
double claddaghScreenStep(double screenScale) => claddaghLogStep(
  screenScale.isFinite && screenScale > 1e-3 ? screenScale : 1,
  0.01,
);

class _CladdaghMask {
  _CladdaghMask(this.image, this.res);

  final ui.Image image;
  final double res;
}

/// 遮罩缓存：按条数与总像素两道上限做最近最少使用淘汰，淘汰与清空时释放图。
class CladdaghBlurMaskCache {
  CladdaghBlurMaskCache({
    this.limit = 256,
    this.maxSide = 4096,
    this.maxPixels = 8 << 20,
  });

  final int limit;
  final int maxSide;
  final int maxPixels;
  final LinkedHashMap<String, _CladdaghMask> _masks =
      LinkedHashMap<String, _CladdaghMask>();
  int _pixels = 0;

  int get length => _masks.length;

  /// 缓存里所有遮罩的总像素。
  int get pixels => _pixels;

  /// 在 [bounds]（局部坐标，已含模糊外扩 3.5 sigma）里画 [paintMask]（白色、不透明），按 [color]
  /// 着色贴上。[screenScale] 是当前 1 局部单位合多少物理像素（遮罩按它的 1% 档画），[key] 要能
  /// 唯一确定 [paintMask] 画出的东西。
  void draw(
    Canvas canvas, {
    required String key,
    required Rect bounds,
    required double screenScale,
    required void Function(Canvas canvas) paintMask,
    required Color color,
    BlendMode blendMode = BlendMode.srcOver,
  }) {
    if (color.a <= 0 || bounds.isEmpty || !bounds.isFinite) return;
    double res = claddaghScreenStep(screenScale);
    final double longest = bounds.longestSide * res;
    if (longest > maxSide) res *= maxSide / longest;
    final String k = '$key|${res.toStringAsPrecision(6)}';
    _CladdaghMask? m = _masks.remove(k);
    if (m == null) {
      final int w = math.max(1, (bounds.width * res).ceil());
      final int h = math.max(1, (bounds.height * res).ceil());
      final ui.PictureRecorder rec = ui.PictureRecorder();
      final Canvas c = Canvas(rec)
        ..scale(res)
        ..translate(-bounds.left, -bounds.top);
      paintMask(c);
      final ui.Picture picture = rec.endRecording();
      m = _CladdaghMask(picture.toImageSync(w, h), res);
      picture.dispose();
      while (_masks.isNotEmpty &&
          (_masks.length >= limit || _pixels + w * h > maxPixels)) {
        _evict(_masks.remove(_masks.keys.first)!);
      }
      _pixels += w * h;
    }
    _masks[k] = m;
    final ui.Image img = m.image;
    canvas.drawImageRect(
      img,
      Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      Rect.fromLTWH(
        bounds.left,
        bounds.top,
        img.width / m.res,
        img.height / m.res,
      ),
      Paint()
        ..filterQuality = FilterQuality.low
        ..blendMode = blendMode
        ..colorFilter = ColorFilter.mode(color, BlendMode.srcIn),
    );
  }

  void _evict(_CladdaghMask m) {
    _pixels -= m.image.width * m.image.height;
    m.image.dispose();
  }

  void clear() {
    for (final _CladdaghMask m in _masks.values) {
      m.image.dispose();
    }
    _masks.clear();
    _pixels = 0;
  }

  void dispose() => clear();
}
