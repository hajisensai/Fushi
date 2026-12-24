/// 视频字幕生成读画面硬字幕的宿主 OCR（引擎端口 [SubtitleFrameTextReader]，拍板台
/// `d-fO4eGxKx`）：用设置里选的本机 OCR 模型（离线、不上传），走截屏识字同一个入口
/// [LocalScreenOcr]（PP 行检测 + 逐行识别，会话常驻复用、空闲自动释放）。
///
/// 只把画面下方的字幕带（[kSubtitleBurnedInBandTop] 以下）交给 OCR：字少、图小，一帧
/// 快得多；行坐标再换回整帧的归一化坐标交给引擎挑台词行。
///
/// 模型没下载 / 平台不支持本机 OCR（移动端）时 [identity] 返回 null，管线不读硬字幕。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fushi/src/media/manga/manga_ocr_service_factory.dart'
    show createMangaOcrService;
import 'package:fushi/src/ocr/local_screen_ocr.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart';
import 'package:fushi_compute/fushi_compute.dart'
    show FfcDecodedImage, FushiComputeImage;
import 'package:fushi_core/fushi_core.dart'
    show NativeLibraryUnavailableError, runIsolateWithRoots;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_burned_in_evidence.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart';

/// 生产实现：[modelKey] 现读设置里的本机 OCR 模型（换了模型下一次调用就跟着换）。
class AppBurnedInSubtitleOcr implements SubtitleFrameTextReader {
  AppBurnedInSubtitleOcr({
    required String Function() modelKey,
    LocalScreenOcr Function(String modelKey)? ocrFor,
  }) : _modelKey = modelKey,
       _ocrFor = ocrFor ?? _defaultOcr;

  final String Function() _modelKey;
  final LocalScreenOcr Function(String modelKey) _ocrFor;

  String? _key;
  LocalScreenOcr? _ocr;

  static LocalScreenOcr _defaultOcr(String modelKey) => LocalScreenOcr(
    createMangaOcrService(localModel: MangaOcrLocalModel.forPlatform(modelKey)),
  );

  LocalScreenOcr _current() {
    final String key = _modelKey();
    final LocalScreenOcr? ocr = _ocr;
    if (ocr != null && key == _key) return ocr;
    if (ocr != null) unawaited(ocr.dispose());
    _key = key;
    return _ocr = _ocrFor(key);
  }

  @override
  Future<String?> identity() async {
    final LocalScreenOcr ocr = _current();
    return await ocr.isAvailable() ? 'local-ocr:$_key' : null;
  }

  @override
  Future<List<SubtitleFrameTextLine>> read(Uint8List frame) async {
    final SubtitleBandCrop? band = await runIsolateWithRoots(
      () => cropSubtitleBand(frame),
    );
    if (band == null) {
      throw const FormatException('video frame could not be decoded');
    }
    final SystemOcrPageResult page = await _current().recognize(
      band.bytes,
      language: 'ja',
    );
    return subtitleFrameLinesFromBand(page, band);
  }
}

/// 字幕带裁剪结果：[bytes] 是裁出的 BMP，[top] 是裁剪上沿（整帧像素），[frameWidth]
/// / [frameHeight] 是整帧尺寸。
class SubtitleBandCrop {
  const SubtitleBandCrop({
    required this.bytes,
    required this.top,
    required this.frameWidth,
    required this.frameHeight,
  });

  final Uint8List bytes;
  final int top;
  final int frameWidth;
  final int frameHeight;
}

/// 解码一帧、裁出 [kSubtitleBurnedInBandTop] 以下的字幕带并编成无压缩 24bpp BMP；
/// 解不了返回 null。
SubtitleBandCrop? cropSubtitleBand(Uint8List frame) {
  if (frame.isEmpty) return null;
  final FfcDecodedImage? decoded;
  try {
    decoded = FushiComputeImage.instance.decode(frame);
  } on NativeLibraryUnavailableError {
    rethrow;
  } on Object {
    return null;
  }
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) return null;
  final int top = (decoded.height * kSubtitleBurnedInBandTop).floor();
  final int bandHeight = decoded.height - top;
  if (bandHeight <= 0) return null;
  return SubtitleBandCrop(
    bytes: _encodeBandBmp24(
      decoded.pixels,
      width: decoded.width,
      channels: decoded.channels,
      top: top,
      bandHeight: bandHeight,
    ),
    top: top,
    frameWidth: decoded.width,
    frameHeight: decoded.height,
  );
}

/// 把 `[top, top + bandHeight)` 的 RGB/RGBA 行写为标准 24bpp `BITMAPINFOHEADER` BMP
/// （自底向上行序，每行 4 字节对齐）。
Uint8List _encodeBandBmp24(
  Uint8List pixels, {
  required int width,
  required int channels,
  required int top,
  required int bandHeight,
}) {
  final int rowBytes = ((width * 3 + 3) ~/ 4) * 4;
  final int pixelSize = rowBytes * bandHeight;
  const int headerSize = 54;
  final Uint8List out = Uint8List(headerSize + pixelSize);
  final ByteData head = ByteData.sublistView(out);
  out[0] = 0x42; // 'B'
  out[1] = 0x4D; // 'M'
  head.setUint32(2, out.length, Endian.little);
  head.setUint32(10, headerSize, Endian.little);
  head.setUint32(14, 40, Endian.little); // BITMAPINFOHEADER
  head.setInt32(18, width, Endian.little);
  head.setInt32(22, bandHeight, Endian.little);
  head.setUint16(26, 1, Endian.little); // planes
  head.setUint16(28, 24, Endian.little); // bpp
  head.setUint32(34, pixelSize, Endian.little);
  final int srcStride = width * channels;
  for (int y = 0; y < bandHeight; y++) {
    int si = (top + (bandHeight - 1 - y)) * srcStride;
    int di = headerSize + y * rowBytes;
    for (int x = 0; x < width; x++) {
      out[di] = pixels[si + 2]; // B
      out[di + 1] = pixels[si + 1]; // G
      out[di + 2] = pixels[si]; // R
      si += channels;
      di += 3;
    }
  }
  return out;
}

/// 字幕带上的 OCR 行（带内像素）→ 整帧归一化坐标的行。
List<SubtitleFrameTextLine> subtitleFrameLinesFromBand(
  SystemOcrPageResult page,
  SubtitleBandCrop band,
) {
  final double w = band.frameWidth.toDouble();
  final double h = band.frameHeight.toDouble();
  return <SubtitleFrameTextLine>[
    for (final SystemOcrTextLine line in page.lines)
      if (!line.isVertical)
        SubtitleFrameTextLine(
          text: line.text,
          left: line.rect.left / w,
          right: line.rect.right / w,
          top: (band.top + line.rect.top) / h,
          bottom: (band.top + line.rect.bottom) / h,
        ),
  ];
}
