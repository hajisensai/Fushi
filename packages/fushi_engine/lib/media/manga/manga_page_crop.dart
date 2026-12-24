/// 漫画制卡卡图裁切：从**原页图**（不是屏幕渲染）裁出一块并按制卡图片质量档缩放编码。
///
/// 坐标系与分镜检测 `PanelRect` / 制卡覆盖项 `MiningImageCrop` 相同：相对
/// `bakeOrientation` 之后原页图的 0..1 归一化矩形。所以「所在分镜」与用户框选都能
/// 原样落进来，不必关心屏幕上的旋转 / 拆页 / 裁边。
///
/// 解码 + 裁切 + 缩放 + 编码是纯 Dart 的同步大循环（一张 2000×3000 的页数百毫秒），
/// 宿主一律经 [cropMangaPageAsync] / [mangaPageOrientedSizeAsync] 送进后台 isolate。
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_anki/fushi_anki_core.dart' show MiningMosaicRegion;
import 'package:fushi_compute/fushi_compute.dart'
    show FfcDecodedImage, FfcImageFormat, FfcInterpolation, FushiComputeImage;
import 'package:fushi_engine/media/image_kernels.dart';
import 'package:fushi_engine/media/image_mosaic.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// 裁出的卡图编码。
enum MangaCropEncoding {
  /// 有损，吃质量档的 JPEG 质量。
  jpeg,

  /// 无损：源页本就是 PNG 时保持 PNG（网点 / 线稿经 JPEG 再压一次会糊）。
  png,
}

/// 一次裁切的产物。
class MangaPageCropResult {
  const MangaPageCropResult({
    required this.bytes,
    required this.encoding,
    required this.width,
    required this.height,
  });

  final Uint8List bytes;
  final MangaCropEncoding encoding;
  final int width;
  final int height;

  /// 落盘扩展名（不带点）。两个 Anki 后端都按扩展名推导媒体类型，必须与真实编码一致。
  String get extension => encoding == MangaCropEncoding.png ? 'png' : 'jpg';
}

/// 原页图在 `bakeOrientation` 之后的像素尺寸；认不出 / 解码失败返回 null。
///
/// JPEG 走快路径：只读头部尺寸 + EXIF 方向（5..8 是转了 90°，宽高互换），不解整图。
/// 其它格式整图解码再 bake，保证与 [cropMangaPage] 用的是同一个坐标系。
({int width, int height})? mangaPageOrientedSize(Uint8List bytes) {
  if (bytes.isEmpty) return null;
  try {
    // 原生只读头：宽高 + EXIF 方向（5..8 宽高互换），各格式都不解整图。
    final ({int width, int height, FfcImageFormat format})? info =
        probeImageNative(bytes);
    if (info == null) return null;
    return (width: info.width, height: info.height);
  } on Exception {
    // 原生调用失败与解码失败同一处理；原生库加载失败（硬依赖，是 Error）原样上抛（BUG-5813）。
    return null;
  }
}

/// [mangaPageOrientedSize] 的后台 isolate 变体。
Future<({int width, int height})?> mangaPageOrientedSizeAsync(
  Uint8List bytes,
) => runIsolateWithRoots<({int width, int height})?>(
  () => mangaPageOrientedSize(bytes),
);

/// 把归一化矩形换成像素矩形：向外取整（宁可多一像素也不切掉边上的字），夹进页面，
/// 并保证至少 1×1。纯函数，便于单测。
({int x, int y, int width, int height}) mangaCropPixelRect({
  required int pageWidth,
  required int pageHeight,
  required double left,
  required double top,
  required double right,
  required double bottom,
}) {
  double unit(double v) => v.isNaN ? 0 : (v < 0 ? 0 : (v > 1 ? 1 : v));
  final double l = math.min(unit(left), unit(right));
  final double r = math.max(unit(left), unit(right));
  final double t = math.min(unit(top), unit(bottom));
  final double b = math.max(unit(top), unit(bottom));
  final int x0 = (l * pageWidth).floor().clamp(0, pageWidth - 1);
  final int y0 = (t * pageHeight).floor().clamp(0, pageHeight - 1);
  final int x1 = (r * pageWidth).ceil().clamp(x0 + 1, pageWidth);
  final int y1 = (b * pageHeight).ceil().clamp(y0 + 1, pageHeight);
  return (x: x0, y: y0, width: x1 - x0, height: y1 - y0);
}

/// 从原页图 [bytes] 裁出归一化矩形 [left]..[bottom]，长边超过 [maxLongEdge] 时等比缩小
/// （只缩不放；0 = 不缩，对应质量档「最高」），再编码。
///
/// [mosaic]：打码区域（相对**未裁切**原页图，与 [left]..[bottom] 同一坐标系），在裁切
/// 之前打到整页上——块大小按整页算，与对话框里整页预览上看到的一致。
///
/// 编码：源是 PNG → PNG；其余 → JPEG（[quality]）。
/// 解码失败（原生解码器不认识的格式、损坏字节）返回 null——调用方退回
/// 整页原图，绝不让裁切把一张能用的卡图变成没有图。
MangaPageCropResult? cropMangaPage(
  Uint8List bytes, {
  required double left,
  required double top,
  required double right,
  required double bottom,
  required int maxLongEdge,
  required int quality,
  List<MiningMosaicRegion> mosaic = const <MiningMosaicRegion>[],
}) {
  if (bytes.isEmpty) return null;
  try {
    final FushiComputeImage kernel = FushiComputeImage.instance;
    // 原生解码（已转正）：分镜检测与 OCR 都在转正后的图上给坐标，这里必须同一坐标系。
    final FfcDecodedImage? decoded = kernel.decode(bytes);
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      return null;
    }
    Uint8List pagePixels = decoded.pixels;
    int channels = decoded.channels;
    if (mosaic.isNotEmpty) {
      pagePixels = channels == 4
          ? Uint8List.fromList(pagePixels)
          : kernel.toRgba8(pagePixels, channels, decoded.width, decoded.height);
      channels = 4;
      applyMosaicRgba(pagePixels, decoded.width, decoded.height, mosaic);
    }
    final ({int x, int y, int width, int height}) rect = mangaCropPixelRect(
      pageWidth: decoded.width,
      pageHeight: decoded.height,
      left: left,
      top: top,
      right: right,
      bottom: bottom,
    );
    final int longEdge = math.max(rect.width, rect.height);
    final int outWidth;
    final int outHeight;
    final Uint8List outPixels;
    if (maxLongEdge > 0 && longEdge > maxLongEdge) {
      final double scale = maxLongEdge / longEdge;
      outWidth = math.max(1, (rect.width * scale).round());
      outHeight = math.max(1, (rect.height * scale).round());
      // 裁切 + 缩放一次过原生内核；缩小用 average 避免漫画网点摩尔纹。
      outPixels = kernel.resize(
        pagePixels,
        stride: decoded.width * channels,
        channels: channels,
        cropX: rect.x,
        cropY: rect.y,
        cropWidth: rect.width,
        cropHeight: rect.height,
        dstWidth: outWidth,
        dstHeight: outHeight,
        interpolation: FfcInterpolation.average,
      );
    } else {
      outWidth = rect.width;
      outHeight = rect.height;
      outPixels = _cropTightPixels(
        pagePixels,
        srcWidth: decoded.width,
        channels: channels,
        x: rect.x,
        y: rect.y,
        width: rect.width,
        height: rect.height,
      );
    }
    final MangaCropEncoding encoding = decoded.format == FfcImageFormat.png
        ? MangaCropEncoding.png
        : MangaCropEncoding.jpeg;
    final Uint8List? encoded = switch (encoding) {
      MangaCropEncoding.png => kernel.rawToPng(
        outPixels,
        width: outWidth,
        height: outHeight,
        channels: channels,
      ),
      MangaCropEncoding.jpeg => kernel.rgbaFitJpeg(
        channels == 4
            ? outPixels
            : kernel.toRgba8(outPixels, channels, outWidth, outHeight),
        width: outWidth,
        height: outHeight,
        dstWidth: outWidth,
        dstHeight: outHeight,
        quality: quality.clamp(1, 100),
      ),
    };
    if (encoded == null) return null;
    return MangaPageCropResult(
      bytes: encoded,
      encoding: encoding,
      width: outWidth,
      height: outHeight,
    );
  } on Exception {
    return null;
  }
}

Uint8List _cropTightPixels(
  Uint8List src, {
  required int srcWidth,
  required int channels,
  required int x,
  required int y,
  required int width,
  required int height,
}) {
  final int srcStride = srcWidth * channels;
  final int dstStride = width * channels;
  if (x == 0 && width == srcWidth) {
    return Uint8List.sublistView(src, y * srcStride, (y + height) * srcStride);
  }
  final Uint8List out = Uint8List(height * dstStride);
  for (int row = 0; row < height; row++) {
    final int srcOff = (y + row) * srcStride + x * channels;
    out.setRange(row * dstStride, (row + 1) * dstStride, src, srcOff);
  }
  return out;
}

/// [cropMangaPage] 的后台 isolate 变体。顶层函数：闭包只捕获参数，不会把宿主的
/// 不可发送对象（State 等）带过 isolate 边界。
Future<MangaPageCropResult?> cropMangaPageAsync(
  Uint8List bytes, {
  required double left,
  required double top,
  required double right,
  required double bottom,
  required int maxLongEdge,
  required int quality,
  List<MiningMosaicRegion> mosaic = const <MiningMosaicRegion>[],
}) {
  final List<MiningMosaicRegion> frozen = List<MiningMosaicRegion>.of(mosaic);
  return runIsolateWithRoots<MangaPageCropResult?>(
    () => cropMangaPage(
      bytes,
      left: left,
      top: top,
      right: right,
      bottom: bottom,
      maxLongEdge: maxLongEdge,
      quality: quality,
      mosaic: frozen,
    ),
  );
}
