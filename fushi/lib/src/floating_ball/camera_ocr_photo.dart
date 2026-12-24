/// 拍照查词的照片规整：把相机照片变成「像素方向即显示方向」的送检图。
///
/// 为什么非做不可：相机 JPEG 的方向多半只写在 EXIF 里（竖着拿手机拍，像素仍是
/// 横的），而 Android 系统 OCR 通道用 `BitmapFactory.decodeByteArray` 解码，不看
/// EXIF——不烘焙的话识别器看到的是躺倒的字，行框坐标也和选取页上（Flutter 按
/// EXIF 转正后）画出来的图对不上。烘焙后送检图与选取页显示的是同一组像素。
///
/// 顺带把长边压到 [kCameraOcrMaxSide]：一千多万像素的原图对行级 OCR 没有好处，
/// 只会拖慢识别与解码。
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart' show FfcImageFormat;
import 'package:fushi_core/fushi_core.dart' show NativeLibraryUnavailableError;
import 'package:fushi_engine/media/image_kernels.dart'
    show fitImageLongEdgeAsJpeg, probeImageNative;
import 'package:fushi_engine/media/manga/import/image_size_probe.dart'
    show jpegExifOrientation, webpExifOrientation;

/// 送检照片的最长边（像素）。
const int kCameraOcrMaxSide = 2560;

/// 相机照片 → 送检图（JPEG，无 EXIF 方向）。已经是正向且不超尺寸的原样返回；
/// 解不出来返回 null。纯函数，可放进 `compute` 跑。
Uint8List? normalizeCameraOcrPhoto(Uint8List bytes) {
  if (bytes.isEmpty) return null;
  final ({int width, int height, FfcImageFormat format})? info;
  try {
    info = probeImageNative(bytes, orient: true);
  } on NativeLibraryUnavailableError {
    rethrow;
  } on Object {
    return null;
  }
  if (info == null || info.width <= 0 || info.height <= 0) return null;
  final int orientation = switch (info.format) {
    FfcImageFormat.jpeg => jpegExifOrientation(bytes),
    FfcImageFormat.webp => webpExifOrientation(bytes),
    _ => 1,
  };
  final bool rotated = orientation != 1;
  final bool oversized = math.max(info.width, info.height) > kCameraOcrMaxSide;
  if (!rotated && !oversized) return bytes;
  // fitImageLongEdgeAsJpeg 走 Rust 解码（按 EXIF 转正，输出不带 EXIF 方向）→
  // 等比缩小（只缩不放）→ JPEG q90。
  try {
    return fitImageLongEdgeAsJpeg(
      bytes,
      maxLongEdge: kCameraOcrMaxSide,
      qualities: const <int>[90],
    )?.bytes;
  } on NativeLibraryUnavailableError {
    rethrow;
  } on Object {
    return null;
  }
}
