import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart'
    show FfcImageFormat, FushiComputeImage;

/// 只读文件头取页图的（已按 EXIF 方向摆正的）宽高，**不解码像素**。
///
/// 漫画导入对每一页只需要宽高写进 `manga.json`，以前却 `img.decodeImage` +
/// `bakeOrientation` 整张解出来（纯 Dart 解一张 2000×3000 的 JPEG 要几十毫秒、
/// 二十几 MB 堆），200 页就是好几秒的 UI 卡顿。这里对 JPEG / PNG / WebP / BMP 直接按规范
/// 读段头（不解像素），其余格式走原生内核 `FushiComputeImage.probe`（同样只读头）。
///
/// 不认识的格式 / 损坏文件 / GIF 返回 null，调用方回退整张解码（行为与从前一致）。
({int width, int height})? probeOrientedImageSize(Uint8List bytes) {
  if (bytes.isEmpty) return null;
  final ({int width, int height})? jpeg = _jpegOrientedSize(bytes);
  if (jpeg != null) return jpeg;
  final ({int width, int height})? png = _pngSize(bytes);
  if (png != null) return png;
  final ({int width, int height})? webp = _webpOrientedSize(bytes);
  if (webp != null) return webp;
  final ({int width, int height})? bmp = _bmpSize(bytes);
  if (bmp != null) return bmp;
  final ({int width, int height, FfcImageFormat format})? info =
      FushiComputeImage.instance.probe(bytes, orient: true);
  if (info == null || info.width <= 0 || info.height <= 0) return null;
  // GIF：逻辑屏幕描述符尺寸可能大于实际帧尺寸，交回调用方走整帧解码分支。
  if (info.format == FfcImageFormat.gif) return null;
  return (width: info.width, height: info.height);
}

/// BMP 只读文件头与 DIB 头取宽高（兼容 BITMAPCOREHEADER 与 BITMAPINFOHEADER..V5；
/// 顶向下 BMP 高度为负取绝对值）。
({int width, int height})? _bmpSize(Uint8List bytes) {
  if (bytes.length < 26 || bytes[0] != 0x42 || bytes[1] != 0x4D) return null;
  final ByteData data = ByteData.sublistView(bytes);
  final int dibSize = data.getUint32(14, Endian.little);
  if (dibSize == 12) {
    if (data.getUint16(22, Endian.little) != 1) return null;
    final int width = data.getUint16(18, Endian.little);
    final int height = data.getUint16(20, Endian.little);
    if (width <= 0 || height <= 0) return null;
    return (width: width, height: height);
  }
  const Set<int> knownInfoHeaders = <int>{40, 52, 56, 64, 108, 124};
  if (!knownInfoHeaders.contains(dibSize) || bytes.length < 14 + dibSize) {
    return null;
  }
  if (data.getUint16(26, Endian.little) != 1) return null;
  final int width = data.getInt32(18, Endian.little);
  final int rawHeight = data.getInt32(22, Endian.little);
  if (width <= 0 || rawHeight == 0) return null;
  return (width: width, height: rawHeight.abs());
}

/// WebP（RIFF 容器）只读头取宽高并按 EXIF 方向换轴：支持 VP8X / VP8L / VP8 。
({int width, int height})? _webpOrientedSize(Uint8List bytes) {
  if (bytes.length < 20) return null;
  if (bytes[0] != 0x52 ||
      bytes[1] != 0x49 ||
      bytes[2] != 0x46 ||
      bytes[3] != 0x46 ||
      bytes[8] != 0x57 ||
      bytes[9] != 0x45 ||
      bytes[10] != 0x42 ||
      bytes[11] != 0x50) {
    return null;
  }
  final ByteData data = ByteData.sublistView(bytes);
  final int c0 = bytes[12], c1 = bytes[13], c2 = bytes[14], c3 = bytes[15];
  int width = 0;
  int height = 0;
  // 'VP8X'
  if (c0 == 0x56 && c1 == 0x50 && c2 == 0x38 && c3 == 0x58) {
    if (bytes.length < 30) return null;
    width = 1 + (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16));
    height = 1 + (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16));
  } else if (c0 == 0x56 && c1 == 0x50 && c2 == 0x38 && c3 == 0x4C) {
    // 'VP8L'
    if (bytes.length < 25 || bytes[20] != 0x2F) return null;
    final int bits = data.getUint32(21, Endian.little);
    width = (bits & 0x3FFF) + 1;
    height = ((bits >> 14) & 0x3FFF) + 1;
  } else if (c0 == 0x56 && c1 == 0x50 && c2 == 0x38 && c3 == 0x20) {
    // 'VP8 '
    if (bytes.length < 30) return null;
    if (bytes[23] != 0x9D || bytes[24] != 0x01 || bytes[25] != 0x2A) {
      return null;
    }
    width = data.getUint16(26, Endian.little) & 0x3FFF;
    height = data.getUint16(28, Endian.little) & 0x3FFF;
  } else {
    return null;
  }
  if (width <= 0 || height <= 0) return null;
  final int orientation = webpExifOrientation(bytes);
  if (orientation >= 5 && orientation <= 8) {
    final int swap = width;
    width = height;
    height = swap;
  }
  return (width: width, height: height);
}

/// 只凭文件**前缀** [prefix] 就能下定论时返回宽高（与对整个文件调
/// [probeOrientedImageSize] 的结果逐值相同），下不了定论返回 null，调用方再读全量。
///
/// 只收两种格式（manga-29c，导入时逐页探尺寸不必把每页整张读进内存）：
/// - PNG：IHDR 在固定偏移，前缀够 24 字节就是定论；
/// - JPEG：要求 marker 链在前缀内走到 SOS——SOF 与所有可能带 EXIF 方向的 APP 段
///   都在 SOS 之前，走到了就与整文件探测同一结论；没走到（超大 ICC / 缩略图把头部
///   撑过前缀）返回 null。
///
/// 其它格式一律 null：WebP 的 EXIF chunk 可以在像素数据之后，前缀读不到方向会把
/// 宽高静默读反；交给 image 解码器的格式在截断输入上的行为也不作保证。
({int width, int height})? probeImageSizeFromPrefix(Uint8List prefix) {
  final ({int width, int height})? png = _pngSize(prefix);
  if (png != null) return png;
  if (!_jpegHeadersWithin(prefix)) return null;
  return _jpegOrientedSize(prefix);
}

/// [bytes] 是 JPEG，且 marker 链在 [bytes] 之内完整走到了 SOS（像素段开始）。
bool _jpegHeadersWithin(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) return false;
  int i = 2;
  while (i + 3 < bytes.length) {
    if (bytes[i] != 0xFF) return false;
    final int marker = bytes[i + 1];
    if (marker == 0xFF) {
      i += 1;
      continue;
    }
    if (marker == 0xD8 ||
        marker == 0x01 ||
        (marker >= 0xD0 && marker <= 0xD7)) {
      i += 2;
      continue;
    }
    if (marker == 0xDA) return true;
    if (marker == 0xD9) return false;
    final int segmentLength = (bytes[i + 2] << 8) | bytes[i + 3];
    if (segmentLength < 2) return false;
    i = i + 2 + segmentLength;
  }
  return false;
}

/// WebP `EXIF` chunk（RIFF 容器）里 IFD0 的 Orientation。缺失 / 不是 WebP /
/// 解析不出一律返回 1（未旋转）。只扫 chunk 头，不碰像素。
int webpExifOrientation(Uint8List bytes) {
  // RIFF<u32 size>WEBP，其后是一串 <fourcc><u32 size><payload>（payload 补齐到偶数）。
  if (bytes.length < 12) return 1;
  if (bytes[0] != 0x52 ||
      bytes[1] != 0x49 ||
      bytes[2] != 0x46 ||
      bytes[3] != 0x46) {
    return 1; // 'RIFF'
  }
  if (bytes[8] != 0x57 ||
      bytes[9] != 0x45 ||
      bytes[10] != 0x42 ||
      bytes[11] != 0x50) {
    return 1; // 'WEBP'
  }
  final ByteData data = ByteData.sublistView(bytes);
  int at = 12;
  while (at + 8 <= bytes.length) {
    final bool isExif =
        bytes[at] == 0x45 && // E
        bytes[at + 1] == 0x58 && // X
        bytes[at + 2] == 0x49 && // I
        bytes[at + 3] == 0x46; // F
    final int size = data.getUint32(at + 4, Endian.little);
    final int payload = at + 8;
    if (size < 0 || payload + size > bytes.length) return 1;
    if (isExif) {
      // 规范说这里直接是 TIFF 头，但确有编码器把 JPEG APP1 的 `Exif\0\0` 前缀也带上，
      // 两种都收。
      final int tiff = _isExifHeader(bytes, payload) ? payload + 6 : payload;
      return _orientationFromTiff(bytes, tiff, payload + size);
    }
    // chunk payload 补齐到偶数字节。
    at = payload + size + (size.isOdd ? 1 : 0);
  }
  return 1;
}

/// JPEG APP1 Exif 段 IFD0 里的 Orientation（tag 0x0112，1~8）。缺失 / 不是
/// JPEG / 解析不出一律返回 1（未旋转）。只顺着 marker 链走到 SOS 之前，不碰像素。
int jpegExifOrientation(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) return 1;
  int i = 2;
  while (i + 3 < bytes.length) {
    if (bytes[i] != 0xFF) return 1;
    final int marker = bytes[i + 1];
    // 无长度的独立 marker（SOI / TEM / RSTn）与填充 0xFF。
    if (marker == 0xFF) {
      i += 1;
      continue;
    }
    if (marker == 0xD8 ||
        marker == 0x01 ||
        (marker >= 0xD0 && marker <= 0xD7)) {
      i += 2;
      continue;
    }
    // SOS / EOI：像素段开始，EXIF 不可能在后面。
    if (marker == 0xDA || marker == 0xD9) return 1;
    final int segmentLength = (bytes[i + 2] << 8) | bytes[i + 3];
    if (segmentLength < 2) return 1;
    final int segmentStart = i + 4;
    final int segmentEnd = i + 2 + segmentLength;
    if (segmentEnd > bytes.length) return 1;
    if (marker == 0xE1 &&
        segmentLength >= 8 &&
        _isExifHeader(bytes, segmentStart)) {
      return _orientationFromTiff(bytes, segmentStart + 6, segmentEnd);
    }
    i = segmentEnd;
  }
  return 1;
}

bool _isExifHeader(Uint8List bytes, int at) =>
    at + 6 <= bytes.length &&
    bytes[at] == 0x45 && // E
    bytes[at + 1] == 0x78 && // x
    bytes[at + 2] == 0x69 && // i
    bytes[at + 3] == 0x66 && // f
    bytes[at + 4] == 0x00 &&
    bytes[at + 5] == 0x00;

int _orientationFromTiff(Uint8List bytes, int tiff, int end) {
  if (tiff + 8 > end) return 1;
  final Endian endian;
  if (bytes[tiff] == 0x49 && bytes[tiff + 1] == 0x49) {
    endian = Endian.little;
  } else if (bytes[tiff] == 0x4D && bytes[tiff + 1] == 0x4D) {
    endian = Endian.big;
  } else {
    return 1;
  }
  final ByteData data = ByteData.sublistView(bytes, tiff, end);
  if (data.getUint16(2, endian) != 0x002A) return 1;
  final int ifd = data.getUint32(4, endian);
  if (ifd + 2 > data.lengthInBytes) return 1;
  final int entries = data.getUint16(ifd, endian);
  for (int n = 0; n < entries; n++) {
    final int entry = ifd + 2 + n * 12;
    if (entry + 12 > data.lengthInBytes) return 1;
    if (data.getUint16(entry, endian) != 0x0112) continue;
    // type SHORT(3) count 1：值就地存在 offset 字段前两个字节。
    if (data.getUint16(entry + 2, endian) != 3) return 1;
    final int value = data.getUint16(entry + 8, endian);
    return (value >= 1 && value <= 8) ? value : 1;
  }
  return 1;
}

/// JPEG：顺着 marker 链走到第一个 SOFn（跳过 DHT/JPG/DAC 这些占用 C4/C8/CC
/// 的非帧头），读帧高宽，再按 [jpegExifOrientation] 换轴——与 `decodeImage` +
/// `bakeOrientation` 同口径。不是 JPEG / 在 SOS 前没找到 SOF / 截断 → null，
/// 交回通用路径。只看段头，不碰扫描数据。
({int width, int height})? _jpegOrientedSize(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) return null;
  int i = 2;
  while (i + 3 < bytes.length) {
    if (bytes[i] != 0xFF) return null;
    final int marker = bytes[i + 1];
    if (marker == 0xFF) {
      i += 1;
      continue;
    }
    if (marker == 0xD8 ||
        marker == 0x01 ||
        (marker >= 0xD0 && marker <= 0xD7)) {
      i += 2;
      continue;
    }
    if (marker == 0xDA || marker == 0xD9) return null;
    final int segmentLength = (bytes[i + 2] << 8) | bytes[i + 3];
    if (segmentLength < 2) return null;
    final bool isFrameHeader =
        marker >= 0xC0 &&
        marker <= 0xCF &&
        marker != 0xC4 &&
        marker != 0xC8 &&
        marker != 0xCC;
    if (isFrameHeader) {
      // SOFn 段：长度(2) 精度(1) 高(2) 宽(2)。
      if (segmentLength < 7 || i + 9 > bytes.length) return null;
      int height = (bytes[i + 5] << 8) | bytes[i + 6];
      int width = (bytes[i + 7] << 8) | bytes[i + 8];
      if (width <= 0 || height <= 0) return null;
      final int orientation = jpegExifOrientation(bytes);
      if (orientation >= 5 && orientation <= 8) {
        final int swap = width;
        width = height;
        height = swap;
      }
      return (width: width, height: height);
    }
    i = i + 2 + segmentLength;
  }
  return null;
}

/// PNG：签名后第一个 chunk 必须是 IHDR，宽高是其头两个大端 u32。PNG 的 EXIF
/// 方向 image 4.x 本就不应用（见 [probeOrientedImageSize] 注释），无需换轴。
({int width, int height})? _pngSize(Uint8List bytes) {
  const List<int> signature = <int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  ];
  if (bytes.length < 24) return null;
  for (int k = 0; k < signature.length; k++) {
    if (bytes[k] != signature[k]) return null;
  }
  // IHDR
  if (bytes[12] != 0x49 ||
      bytes[13] != 0x48 ||
      bytes[14] != 0x44 ||
      bytes[15] != 0x52) {
    return null;
  }
  final ByteData data = ByteData.sublistView(bytes, 16, 24);
  final int width = data.getUint32(0);
  final int height = data.getUint32(4);
  if (width <= 0 || height <= 0) return null;
  return (width: width, height: height);
}
