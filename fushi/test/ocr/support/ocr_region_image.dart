import 'package:fushi_engine/ocr/ocr_types.dart' show OcrCropBounds;
import 'package:image/image.dart' as img;

/// 检测 / 识别假件看到的那块图：按 [crop] 裁出来、[rotateCcw90] 时逆时针转 90°。
///
/// 真实实现把「页面 + 矩形」直接交给原生内核、不产生中间图；假件要断言尺寸和像素，
/// 就用 `package:image` 把同一块图做出来。
img.Image materializeOcrRegion(
  img.Image image, {
  OcrCropBounds? crop,
  bool rotateCcw90 = false,
}) {
  final img.Image region = crop == null
      ? image
      : img.copyCrop(
          image,
          x: crop.x,
          y: crop.y,
          width: crop.width,
          height: crop.height,
        );
  // copyRotate 的正角是顺时针，-90 即逆时针 90°。
  return rotateCcw90 ? img.copyRotate(region, angle: -90) : region;
}
