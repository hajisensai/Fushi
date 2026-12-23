/// 群唱里的书中插画（有声书）：按需解码的图片池 + 图片消息的尺寸与画法。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_cover.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/cappella/cappella_assets.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/cappella/cappella_layout.dart';

/// 图片消息的最大边长（逻辑像素）、占视口高的比例与最小高度上限。
const double kCappellaIllustrationMaxSide = 420;
const double kCappellaIllustrationHeightRatio = 0.45;
const double kCappellaIllustrationMinMaxHeight = 120;

/// 提前多久解码下一张插画。
const int kCappellaIllustrationPreloadMs = 10000;

/// 解码尺寸上限（像素）与同时留在内存里的张数（多于聊天流最多可见的条数）。
const int _kDecodeSide = 1200;
const int _kKeepDecoded = 24;

/// 图片消息的显示尺寸：按原比例放进「气泡最大文字宽 × 视口高的一部分」。
Size cappellaIllustrationSize(double aspect, CappellaViewport vp) {
  final double maxW = math.min(vp.maxTextWidth, kCappellaIllustrationMaxSide);
  final double maxH = (vp.size.height * kCappellaIllustrationHeightRatio).clamp(
    kCappellaIllustrationMinMaxHeight,
    kCappellaIllustrationMaxSide,
  );
  final double a = aspect.isFinite && aspect > 0 ? aspect : 1;
  final double w = math.min(maxW, maxH * a);
  return Size(w.roundToDouble(), (w / a).roundToDouble());
}

/// 当前这一章的插画图片池：第一次要用时才解码，久不用的先释放。
class CappellaIllustrationPool extends ChangeNotifier {
  List<LyricVisualizerIllustration> _items =
      const <LyricVisualizerIllustration>[];
  final LinkedHashMap<int, LyricVisualizerImageLoader> _loaders =
      LinkedHashMap<int, LyricVisualizerImageLoader>();
  final Set<int> _requested = <int>{};
  bool _disposed = false;

  /// 换一批插画（同一个列表什么都不做）。
  void update(List<LyricVisualizerIllustration> items) {
    if (identical(items, _items)) return;
    _items = items;
    _clear();
  }

  /// 第 [id] 张的解码图；还没好为 null。会顺带请求解码，可以在绘制中调用。
  ui.Image? imageOf(int id) {
    final LyricVisualizerImageLoader? hit = _loaders.remove(id);
    if (hit != null) {
      _loaders[id] = hit;
      return hit.image;
    }
    // 命中缓存的图会同步回调，不能在绘制中直接开始加载。
    if (_requested.add(id)) scheduleMicrotask(() => _start(id));
    return null;
  }

  void _start(int id) {
    if (_disposed || !_requested.remove(id)) return;
    for (final LyricVisualizerIllustration item in _items) {
      if (item.id != id) continue;
      final LyricVisualizerImageLoader loader = LyricVisualizerImageLoader()
        ..addListener(_changed);
      _loaders[id] = loader;
      loader.loadProvider(
        ResizeImage(
          item.image,
          width: _kDecodeSide,
          height: _kDecodeSide,
          policy: ResizeImagePolicy.fit,
        ),
      );
      while (_loaders.length > _kKeepDecoded) {
        _release(_loaders.remove(_loaders.keys.first)!);
      }
      return;
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void _release(LyricVisualizerImageLoader loader) => loader
    ..removeListener(_changed)
    ..dispose();

  void _clear() {
    _requested.clear();
    _loaders.values.toList().forEach(_release);
    _loaders.clear();
  }

  @override
  void dispose() {
    _disposed = true;
    _clear();
    super.dispose();
  }
}

/// 画一张图片消息：[rr] 是气泡形状，[image] 未解码时先画 [placeholder] 底色；[locked]
/// （防剧透打码中）只画模糊后的样子。
void paintCappellaIllustration(
  Canvas canvas,
  RRect rr, {
  required ui.Image? image,
  required bool locked,
  required Color placeholder,
  required Color border,
}) {
  canvas.drawRRect(
    rr.shift(const Offset(0, 6)),
    Paint()
      ..color = Colors.black.withValues(alpha: 0.12)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
  );
  canvas.drawRRect(rr, Paint()..color = placeholder);
  if (image != null) {
    canvas.save();
    canvas.clipRRect(rr);
    if (locked) {
      canvas.saveLayer(
        rr.outerRect,
        Paint()
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: 28,
            sigmaY: 28,
            tileMode: TileMode.clamp,
          ),
      );
    }
    paintCappellaPoolImage(canvas, rr.outerRect, image, 1, cover: true);
    if (locked) canvas.restore();
    canvas.restore();
  }
  canvas.drawRRect(
    rr.deflate(0.5),
    Paint()
      ..style = PaintingStyle.stroke
      ..color = border,
  );
}
