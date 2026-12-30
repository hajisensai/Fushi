/// `img.Image` 与 native/fushi_compute 图像内核（`FushiComputeImage`）之间的适配。
///
/// 缩放与「缩放 + 转模型输入张量」只有原生这一份实现；这里负责把 `package:image` 的
/// 语义边角对齐到内核能吃的形态，结果与 `img.copyResize`（+ `img.copyCrop`）逐位相同：
/// - EXIF 方向不是 1 时先 `bakeOrientation`（`copyResize` 自己也这么做）；
/// - 调色板图先展开成 uint8 并强制最近邻（`copyResize` 对调色板图同样强制最近邻）；
/// - uint8 以外的格式（16 位 / 浮点 / 1～4 位）先 `convert` 成 uint8。旧的纯 Dart 路径对
///   这些格式按 0..255 取值，结果本来就是错的，这里是有意的行为变化；
/// - 多帧图逐帧缩放，元数据（EXIF / ICC / 帧信息）随 `Image.fromResized` 带过去。
///
/// 原生库缺失时 [FushiComputeImage.instance] 抛 [NativeLibraryUnavailableError]，不退回。
library;

import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:image/image.dart' as img;

import 'package:fushi_engine/ocr/ocr_types.dart' show OcrRgbaImage;
import 'package:fushi_core/fushi_core.dart' show ContractError;

/// 内核能直接吃的 uint8 帧（已转正、无调色板）；[interpolation] 已按调色板规则修正。
({img.Image image, img.Interpolation interpolation}) _kernelReady(
  img.Image src,
  img.Interpolation interpolation, {
  bool bake = true,
}) {
  img.Image image = src;
  img.Interpolation interp = interpolation;
  if (image.hasPalette) {
    interp = img.Interpolation.nearest;
  }
  if (bake &&
      image.exif.imageIfd.hasOrientation &&
      image.exif.imageIfd.orientation != 1) {
    image = img.bakeOrientation(image);
  }
  if (image.hasPalette || image.format != img.Format.uint8) {
    image = image.convert(
      format: img.Format.uint8,
      numChannels: image.numChannels,
    );
  }
  return (image: image, interpolation: interp);
}

/// [image] 的像素不用转正、展开调色板或转格式就能直接交给内核。
bool _isKernelReady(img.Image image) =>
    !image.hasPalette &&
    image.format == img.Format.uint8 &&
    !(image.exif.imageIfd.hasOrientation &&
        image.exif.imageIfd.orientation != 1);

FfcInterpolation _ffc(img.Interpolation interpolation) =>
    switch (interpolation) {
      img.Interpolation.nearest => FfcInterpolation.nearest,
      img.Interpolation.linear => FfcInterpolation.linear,
      img.Interpolation.average => FfcInterpolation.average,
      img.Interpolation.cubic => throw ArgumentError.value(
        interpolation,
        'interpolation',
        'cubic is not supported by the native image kernels',
      ),
    };

/// `img.copyResize(crop == null ? src : img.copyCrop(src, crop), width:, height:,
/// interpolation:)` 的原生实现（不保持比例）。
img.Image resizeImageExact(
  img.Image src, {
  ({int x, int y, int width, int height})? crop,
  required int width,
  required int height,
  img.Interpolation interpolation = img.Interpolation.nearest,
}) {
  if (width <= 0 || height <= 0) {
    throw ContractError('invalid size ${width}x$height');
  }
  img.Image source = src;
  ({int x, int y, int width, int height})? rect = crop;
  if (rect != null &&
      source.exif.imageIfd.hasOrientation &&
      source.exif.imageIfd.orientation != 1) {
    // 旧语义是「先按存储方向裁，再由 copyResize 转正」：裁切只是搬像素，直接用 copyCrop。
    source = img.copyCrop(
      source,
      x: rect.x,
      y: rect.y,
      width: rect.width,
      height: rect.height,
    );
    rect = null;
  }
  final ({img.Image image, img.Interpolation interpolation}) ready =
      _kernelReady(source, interpolation);
  final img.Image base = ready.image;
  final FushiComputeImage ops = FushiComputeImage.instance;
  img.Image? first;
  for (final img.Image frame in base.frames) {
    final Uint8List pixels = ops.resize(
      frame.toUint8List(),
      stride: frame.rowStride,
      channels: frame.numChannels,
      cropX: rect?.x ?? 0,
      cropY: rect?.y ?? 0,
      cropWidth: rect?.width ?? frame.width,
      cropHeight: rect?.height ?? frame.height,
      dstWidth: width,
      dstHeight: height,
      interpolation: _ffc(ready.interpolation),
    );
    final img.Image dst = img.Image.fromResized(
      frame,
      width: width,
      height: height,
      noAnimation: true,
    );
    dst.toUint8List().setAll(0, pixels);
    if (first == null) {
      first = dst;
    } else {
      first.addFrame(dst);
    }
  }
  return first!;
}

/// 从行紧排的 uint8 像素 [src]（每行 [srcWidth] × [channels] 字节）裁出 [width] × [height]，结果
/// 同样行紧排。整行宽的裁切返回 [src] 的视图、不拷贝；调用方保证矩形落在图内。
Uint8List cropTightPixels(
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

/// 把 [src]（可选先裁 [crop]）缩放到 [width] × [height] 后转成 CHW float32：
/// `out[c][y][x] = (v / 255 - mean[c]) / std[c]`，[bgr] 时输出通道 0 = B。
///
/// [rotateCcw90] 时裁出来的区域先逆时针转 90° 再缩放（OCR 竖排逐列识别）。带 [crop] /
/// [rotateCcw90] 的结果与先 `img.copyCrop`、再 `img.copyRotate(angle: -90)`、最后不带这两个
/// 参数调用逐位相同，但只搬裁剪区的像素，不产生中间图。
///
/// [canvasWidth] × [canvasHeight] 与缩放尺寸不同时把缩放结果按 ([padX], [padY])
/// 合成到 114 灰画布上（`rtdetrPreprocess` 的 letterbox）；[planeWidth] 大于画布宽时
/// 每行右侧填 0（`ppRecPreprocess`）。[bake] 为 false 时不转正 EXIF 方向（调用方在
/// 尺寸已对上时直接读源图像素的旧语义）。
Float32List imageToChw(
  img.Image src, {
  ({int x, int y, int width, int height})? crop,
  required int width,
  required int height,
  img.Interpolation interpolation = img.Interpolation.linear,
  int? canvasWidth,
  int? canvasHeight,
  int padX = 0,
  int padY = 0,
  int? planeWidth,
  required bool bgr,
  List<double> mean = const <double>[0, 0, 0],
  List<double> std = const <double>[1, 1, 1],
  bool bake = true,
  bool rotateCcw90 = false,
}) {
  img.Image source = src;
  ({int x, int y, int width, int height})? rect = crop;
  bool rotate = rotateCcw90;
  if ((rect != null || rotate) && !_isKernelReady(src)) {
    // 要转正 / 转格式的图：裁切与旋转都按存储方向做，而且只转换裁出来的那一块，不为一行字
    // 转换整页。解码内核出来的页面（uint8、已转正）不走这里。
    if (rect != null) {
      source = img.copyCrop(
        source,
        x: rect.x,
        y: rect.y,
        width: rect.width,
        height: rect.height,
      );
      rect = null;
    }
    if (rotate) {
      source = img.copyRotate(source, angle: -90);
      rotate = false;
    }
  }
  final ({img.Image image, img.Interpolation interpolation}) ready =
      _kernelReady(source, interpolation, bake: bake);
  final img.Image image = ready.image;
  return FushiComputeImage.instance.resizeToChw(
    image.toUint8List(),
    stride: image.rowStride,
    channels: image.numChannels,
    cropX: rect?.x ?? 0,
    cropY: rect?.y ?? 0,
    cropWidth: rect?.width ?? image.width,
    cropHeight: rect?.height ?? image.height,
    rotateCcw90: rotate,
    dstWidth: width,
    dstHeight: height,
    interpolation: _ffc(ready.interpolation),
    canvasWidth: canvasWidth,
    canvasHeight: canvasHeight,
    padX: padX,
    padY: padY,
    planeWidth: planeWidth,
    bgr: bgr,
    mean: mean,
    std: std,
  );
}

/// [image] 首帧的 uint8 像素（已展开调色板 / 转成 uint8，不转正方向）。
({Uint8List pixels, int stride, int channels, int width, int height})
uint8Pixels(img.Image image) {
  final img.Image ready = image.hasPalette || image.format != img.Format.uint8
      ? image.convert(format: img.Format.uint8, numChannels: image.numChannels)
      : image;
  return (
    pixels: ready.toUint8List(),
    stride: ready.rowStride,
    channels: ready.numChannels,
    width: ready.width,
    height: ready.height,
  );
}

/// 编码图片字节 → JPEG 字节（4:4:4，[quality] 1..100，忽略 alpha），解码与编码都在原生
/// 内核。JPEG 编码器是 `jpeg-encoder`：字节与 `img.encodeJpg` 不同，同质量下 PSNR 相同
/// （2026-10-18 实测 1080×1920 文本帧 q98：49.04 vs 49.05 dB，体积 +0.5%）。坏字节返回 null。
Uint8List? encodeImageAsJpeg(Uint8List bytes, {required int quality}) =>
    FushiComputeImage.instance.toJpeg(bytes, quality: quality);

/// 编码图片字节 → PNG 字节（无损，按 EXIF / TIFF 方向转正；灰度源出 8 位灰度 PNG，16 位
/// 截成 8 位，多页 TIFF 只取首页），解码与编码都在原生内核。坏字节返回 null。同步、整页
/// 几十到几百毫秒，调用方放后台 isolate。
Uint8List? encodeImageAsPng(Uint8List bytes) =>
    FushiComputeImage.instance.toPng(bytes);

/// [fitImageLongEdgeAsJpeg] 的结果：JPEG 字节、它的尺寸，与源图转正后的尺寸。
typedef FittedJpeg = ({
  Uint8List bytes,
  int width,
  int height,
  int sourceWidth,
  int sourceHeight,
});

/// 图片字节 → 按 EXIF 转正、长边不超过 [maxLongEdge]（只缩不放，等比，面积平均）的 JPEG。
/// 「任意图片缩成 JPEG」只有这一份实现；认不出或解不开返回 null。
///
/// 认得的格式都收，**带 alpha 的源忽略 alpha**（PNG / WebP 截图、GIF 常见）。
/// [FushiComputeImage.fitJpeg] 拒收这类源（返回 null），是给「缩不了就用原图」的漫画页用的，
/// 要 JPEG 的调用方不要直接用它。
///
/// [qualities] 从高到低（1..100）：给了 [maxBytes] 就取第一个不超过它的，都超过取最后一个；
/// 不给只用第一个。解码与缩放只做一次。只编一档的 JPEG 源走内核的一步式缩放，保留 ICC
/// 配置；其余情况的输出不带 ICC。
FittedJpeg? fitImageLongEdgeAsJpeg(
  Uint8List bytes, {
  required int maxLongEdge,
  required List<int> qualities,
  int? maxBytes,
}) {
  if (qualities.isEmpty) throw ContractError('qualities must not be empty');
  if (bytes.isEmpty || maxLongEdge <= 0) return null;
  final FushiComputeImage kernel = FushiComputeImage.instance;
  final ({int width, int height, FfcImageFormat format})? info = kernel.probe(
    bytes,
    orient: true,
  );
  if (info == null || info.width <= 0 || info.height <= 0) return null;
  final bool singlePass = maxBytes == null || qualities.length == 1;
  if (singlePass && info.format == FfcImageFormat.jpeg) {
    final ({int width, int height}) size = _fitLongEdge(
      info.width,
      info.height,
      maxLongEdge,
    );
    final Uint8List? jpeg = kernel.fitJpeg(
      bytes,
      width: size.width,
      height: size.height,
      quality: qualities.first,
    );
    if (jpeg == null) return null;
    return (
      bytes: jpeg,
      width: size.width,
      height: size.height,
      sourceWidth: info.width,
      sourceHeight: info.height,
    );
  }

  final FfcDecodedImage? source = kernel.decode(bytes);
  if (source == null) return null;
  final ({int width, int height}) size = _fitLongEdge(
    source.width,
    source.height,
    maxLongEdge,
  );
  final Uint8List fitted =
      size.width == source.width && size.height == source.height
      ? source.pixels
      : kernel.resize(
          source.pixels,
          stride: source.width * source.channels,
          channels: source.channels,
          cropWidth: source.width,
          cropHeight: source.height,
          dstWidth: size.width,
          dstHeight: size.height,
          interpolation: FfcInterpolation.average,
        );
  final Uint8List rgba = source.channels == 4
      ? fitted
      : kernel.toRgba8(fitted, source.channels, size.width, size.height);
  late Uint8List jpeg;
  for (final int quality in qualities) {
    jpeg = kernel.rgbaFitJpeg(
      rgba,
      width: size.width,
      height: size.height,
      dstWidth: size.width,
      dstHeight: size.height,
      quality: quality,
    );
    if (maxBytes == null || jpeg.length <= maxBytes) break;
  }
  return (
    bytes: jpeg,
    width: size.width,
    height: size.height,
    sourceWidth: source.width,
    sourceHeight: source.height,
  );
}

/// 长边不超过 [maxLongEdge] 的等比尺寸（只缩不放，每边至少 1）。
({int width, int height}) _fitLongEdge(int width, int height, int maxLongEdge) {
  final int longest = width >= height ? width : height;
  if (longest <= maxLongEdge) return (width: width, height: height);
  final double scale = maxLongEdge / longest;
  return (
    width: (width * scale).round().clamp(1, width),
    height: (height * scale).round().clamp(1, height),
  );
}

/// 原生解码图片字节 → 行紧排 RGBA8888 像素（3 通道补 alpha=255，4 通道原样保留）。
/// 认不出或解不开返回 null。
({Uint8List pixels, int width, int height})? decodeImageToRgba8(
  Uint8List bytes, {
  bool orient = true,
}) {
  final FfcDecodedImage? d = FushiComputeImage.instance.decode(
    bytes,
    orient: orient,
  );
  if (d == null) return null;
  final Uint8List rgba = d.channels == 4
      ? d.pixels
      : FushiComputeImage.instance.toRgba8(
          d.pixels,
          d.channels,
          d.width,
          d.height,
        );
  return (pixels: rgba, width: d.width, height: d.height);
}

/// 原生 PNG 解码，像素布局同 `img.decodePng`（灰度 1 通道 / 灰度 + alpha 2 通道 / RGB / RGBA，
/// 调色板展开，不转方向）；不是 PNG 或解不开返回 null。16 位与 1/2/4 位灰度一律给 8 位。
img.Image? decodePngNative(Uint8List bytes) {
  final ({Uint8List pixels, int width, int height, int channels})? d =
      FushiComputeImage.instance.decodePng(bytes);
  if (d == null) return null;
  return img.Image.fromBytes(
    width: d.width,
    height: d.height,
    bytes: d.pixels.buffer,
    bytesOffset: d.pixels.offsetInBytes,
    numChannels: d.channels,
  );
}

/// 原生解码（见 [decodeImageNative]）连同识别出的格式。
({img.Image image, FfcImageFormat format})? decodeImageWithFormat(
  Uint8List bytes, {
  bool orient = true,
}) {
  final FfcDecodedImage? d = FushiComputeImage.instance.decode(
    bytes,
    orient: orient,
  );
  if (d == null) return null;
  return (
    image: img.Image.fromBytes(
      width: d.width,
      height: d.height,
      bytes: d.pixels.buffer,
      bytesOffset: d.pixels.offsetInBytes,
      numChannels: d.channels,
    ),
    format: d.format,
  );
}

/// 图片字节 → uint8 RGB / RGBA 的 `img.Image`（原生内核；`img.decodeImage` 在本仓图像管线里
/// 的唯一替代）。
///
/// - [orient]（默认）时按 EXIF 方向转正，结果不再带方向标记（等价于旧的
///   `bakeOrientation(decodeImage(...))`）。
/// - 灰度展开成 RGB、16 位截成 8 位、调色板展开，多帧格式只取首帧。
/// - JPEG 的像素与旧的 `package:image` 解码有 ±1 的差（3.5～4.8% 的通道值），下游影响见
///   PR #2330；PNG 等无损格式逐字节相同。
/// - 认得 JPEG / PNG / GIF / WebP / BMP / TIFF / TGA / ICO / PNM / AVIF / JPEG XL；认不出或坏字节返回 null。
///   AVIF（含 grid 拼图、alpha）的 clap / irot / imir 是 HEIF 的必选显示变换，与 [orient] 无关、
///   总是应用——与 WebView 里显示的页面同一坐标系。
img.Image? decodeImageNative(Uint8List bytes, {bool orient = true}) =>
    decodeImageWithFormat(bytes, orient: orient)?.image;

/// 编码图（PNG / JPEG…）→ 交给 OCR 引擎的 RGBA 像素（[decodeImageNative]，按 EXIF 转正；
/// 没有 alpha 的源补满 alpha，有 alpha 的保留）。给只拿得到编码截图的调用方（网页播放后端
/// 的暂停帧、浏览器扩展抓图）用：解一次，之后与播放器截帧走同一条像素路径。认不出返回
/// null。同步、几十毫秒，调用方放后台 isolate。
OcrRgbaImage? decodeOcrRgbaImageNative(Uint8List bytes) {
  final img.Image? decoded = decodeImageNative(bytes);
  if (decoded == null) return null;
  final img.Image rgba = decoded.numChannels == 4
      ? decoded
      : decoded.convert(numChannels: 4, alpha: 255);
  return OcrRgbaImage(
    rgba: rgba.getBytes(order: img.ChannelOrder.rgba),
    width: rgba.width,
    height: rgba.height,
  );
}

/// 只读文件头的宽高（[orient] 时按 EXIF 方向换算）与格式；认不出返回 null。
({int width, int height, FfcImageFormat format})? probeImageNative(
  Uint8List bytes, {
  bool orient = true,
}) => FushiComputeImage.instance.probe(bytes, orient: orient);

/// 两张图（编码字节）左图右缘与右图左缘的相似度（0..1，`EpubEdgeMatcher` 用）；任一张解不开
/// 返回 null。解码、按高 [sampleHeight] 最近邻缩放与逐像素比较都在原生内核。
double? edgeSimilarityNative(
  Uint8List left,
  Uint8List right, {
  required int stripWidth,
  required int sampleHeight,
}) => FushiComputeImage.instance.edgeSimilarity(
  left,
  right,
  stripWidth: stripWidth,
  sampleHeight: sampleHeight,
);
