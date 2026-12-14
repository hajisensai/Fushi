/// 把任意 [ImageProvider] 解析成图后缩成小图、取非预乘 RGBA 像素：封面取色
/// （`extractImageProviderSeedArgb`）与背景图主体定位（`backdropSubjectCache`）
/// 共用的唯一一份「加载 → 缩图 → 读像素」实现。与设计系统无关（纯数据层）。
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// 缩小后的非预乘 RGBA8888 像素（行优先，每像素 4 字节）。
@immutable
class ImageRgba {
  const ImageRgba({
    required this.pixels,
    required this.width,
    required this.height,
  });

  final Uint8List pixels;
  final int width;
  final int height;
}

/// 图本身加载不出来：解码失败、文件不存在、网络错误（[cause] 是图片管线报的原
/// 错误），或等了 [sampleImageProviderRgba] 的 `loadTimeout` 还没好（[cause] 是
/// [TimeoutException]）。与「分析实现出错」分开的一种结局：坏图 / 断网是常态，
/// 调用方（`ImageAnalysisCache`）记成「没有结果」而不当成 bug 上报。
final class ImageLoadFailure implements Exception {
  const ImageLoadFailure(this.cause, [this.stackTrace]);

  final Object cause;
  final StackTrace? stackTrace;

  @override
  String toString() => 'ImageLoadFailure: $cause';
}

/// 解析 [provider]，按比例缩到长边不超过 [maxSide]（小图不放大）后读出像素。
/// 图本身是 0 尺寸或读不出像素时返回 null；加载失败 / 超时抛 [ImageLoadFailure]。
///
/// [loadTimeout] 为 null 时不设超时：加载不完的请求一直挂着，不起定时器（组件
/// 测试跑在 FakeAsync 里，真实图永远加载不完）。
Future<ImageRgba?> sampleImageProviderRgba(
  ImageProvider provider, {
  required int maxSide,
  Duration? loadTimeout = const Duration(seconds: 10),
}) async {
  final ImageStream stream = provider.resolve(ImageConfiguration.empty);
  final Completer<ImageInfo> loaded = Completer<ImageInfo>();
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (ImageInfo info, bool _) {
      stream.removeListener(listener);
      if (!loaded.isCompleted) loaded.complete(info);
    },
    onError: (Object error, StackTrace? stack) {
      stream.removeListener(listener);
      if (!loaded.isCompleted) {
        loaded.completeError(ImageLoadFailure(error, stack));
      }
    },
  );
  stream.addListener(listener);
  final ImageInfo info;
  try {
    info = loadTimeout == null
        ? await loaded.future
        : await loaded.future.timeout(loadTimeout);
  } on TimeoutException catch (timeout, stack) {
    stream.removeListener(listener);
    throw ImageLoadFailure(timeout, stack);
  }
  final ui.Image scaled;
  final int w;
  final int h;
  try {
    final ui.Image source = info.image;
    final int longest = source.width > source.height
        ? source.width
        : source.height;
    if (longest <= 0) return null;
    final double scale = longest > maxSide ? maxSide / longest : 1;
    w = (source.width * scale).round().clamp(1, maxSide);
    h = (source.height * scale).round().clamp(1, maxSide);
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    paintImage(
      canvas: ui.Canvas(recorder),
      rect: ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      image: source,
      filterQuality: ui.FilterQuality.low,
    );
    final ui.Picture picture = recorder.endRecording();
    try {
      scaled = await picture.toImage(w, h);
    } finally {
      picture.dispose();
    }
  } finally {
    info.dispose();
  }
  try {
    final ByteData? raw = await scaled.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    if (raw == null) return null;
    return ImageRgba(
      pixels: raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
      width: w,
      height: h,
    );
  } finally {
    scaled.dispose();
  }
}
