// OCR 前处理的「页面 + 裁剪矩形」入口必须与先 `img.copyCrop`（竖排再
// `img.copyRotate(angle: -90)`）、后对整张小图做前处理逐位相同。后一条就是改动前的写法；
// 对整张小图的前处理另由 image_kernel_vectors.dart 钉住（改用原生实现之前的纯 Dart 输出）。
@TestOn('vm')
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show ContractError;
import 'package:fushi_engine/media/image_kernels.dart';
import 'package:fushi_engine/ocr/charspot_ocr_recognizer.dart';
import 'package:fushi_engine/ocr/nar_ocr_recognizer.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';
import 'package:fushi_engine/ocr/ppocr_line_detector.dart';
import 'package:fushi_engine/ocr/ppocr_line_recognizer.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

import 'synthetic_images.dart';

img.Image _cut(img.Image page, OcrCropBounds c, {bool rotate = false}) {
  final img.Image crop = img.copyCrop(
    page,
    x: c.x,
    y: c.y,
    width: c.width,
    height: c.height,
  );
  return rotate ? img.copyRotate(crop, angle: -90) : crop;
}

Uint8List _bits(Float32List v) =>
    v.buffer.asUint8List(v.offsetInBytes, v.lengthInBytes);

/// 整页、左上角、贴右下边、单像素、极细的列 / 行、普通行。
List<OcrCropBounds> _crops(int w, int h) => <OcrCropBounds>[
  (x: 0, y: 0, width: w, height: h),
  (x: 0, y: 0, width: 33, height: 91),
  (x: w - 40, y: h - 25, width: 40, height: 25),
  (x: w - 1, y: h - 1, width: 1, height: 1),
  (x: 17, y: 5, width: 1, height: 120),
  (x: 9, y: 71, width: 150, height: 2),
  (x: 0, y: 40, width: w, height: 48),
  (x: 61, y: 13, width: 48, height: 130),
  (x: 64, y: 32, width: 64, height: 64),
];

void main() {
  const int w = 211;
  const int h = 173;
  final Map<String, img.Image> pages = <String, img.Image>{
    '灰度': synthImage(w, h, 1, 5),
    '灰度带透明': synthImage(w, h, 2, 6),
    'RGB': synthImage(w, h, 3, 7),
    '带透明': synthImage(w, h, 4, 8),
    '16 位': synthImage(w, h, 3, 9).convert(format: img.Format.uint16),
    '调色板': img.quantize(synthImage(w, h, 3, 10), numberOfColors: 16),
    for (final int o in <int>[2, 6, 7])
      '方向 $o': synthImage(w, h, 3, 11 + o)..exif.imageIfd.orientation = o,
  };

  pages.forEach((String name, img.Image page) {
    test('$name：行识别与行检测的输入', () {
      for (final OcrCropBounds c in _crops(w, h)) {
        for (final bool rotate in <bool>[false, true]) {
          final ({Float32List data, int width}) got = ppRecPreprocess(
            page,
            crop: c,
            rotateCcw90: rotate,
          );
          final ({Float32List data, int width}) want = ppRecPreprocess(
            _cut(page, c, rotate: rotate),
          );
          expect(got.width, want.width, reason: 'rec $c rotate=$rotate');
          expect(
            _bits(got.data),
            _bits(want.data),
            reason: 'rec $c rotate=$rotate',
          );
        }
        final ({Float32List data, int width, int height}) got =
            ppDetPrepareInput(page, crop: c);
        final ({Float32List data, int width, int height}) want =
            ppDetPrepareInput(_cut(page, c));
        expect((got.width, got.height), (want.width, want.height));
        expect(_bits(got.data), _bits(want.data), reason: 'det $c');
      }
    });
  });

  for (final String name in <String>['RGB', '带透明', '方向 6']) {
    final img.Image page = pages[name]!;
    test('$name：整块识别器的输入（缩放、边缘中位色、切格）', () {
      for (final OcrCropBounds c in _crops(w, h)) {
        final CharspotInput got = charspotPreprocess(
          page,
          crop: c,
          budget: kCharspotSmallCellBudget,
        );
        final CharspotInput want = charspotPreprocess(
          _cut(page, c),
          budget: kCharspotSmallCellBudget,
        );
        expect(got.fillColor, want.fillColor, reason: '$c');
        expect(
          (got.width, got.height, got.resizedWidth, got.resizedHeight),
          (want.width, want.height, want.resizedWidth, want.resizedHeight),
        );
        expect(_bits(got.data), _bits(want.data), reason: 'charspot $c');
        expect(
          _bits(narPreprocess(page, crop: c).patches),
          _bits(narPreprocess(_cut(page, c)).patches),
          reason: 'nar $c',
        );
      }
    });

    test('$name：方向存疑时的横向拉伸', () {
      for (final OcrCropBounds c in _crops(w, h)) {
        final int width = math.max(1, (c.width * 1.6).round());
        expect(
          resizeImageExact(
            page,
            crop: c,
            width: width,
            height: c.height,
            interpolation: img.Interpolation.linear,
          ).toUint8List(),
          img
              .copyResize(
                _cut(page, c),
                width: width,
                height: c.height,
                interpolation: img.Interpolation.linear,
              )
              .toUint8List(),
          reason: '$c',
        );
      }
    });
  }

  test('大图上的一列', () {
    final img.Image page = synthImage(2800, 2000, 3, 3);
    const OcrCropBounds c = (x: 2741, y: 13, width: 59, height: 1987);
    expect(
      _bits(ppRecPreprocess(page, crop: c, rotateCcw90: true).data),
      _bits(ppRecPreprocess(_cut(page, c, rotate: true)).data),
    );
  });

  test('越界矩形报错，不读到别处的像素', () {
    final img.Image page = pages['RGB']!;
    for (final OcrCropBounds c in <OcrCropBounds>[
      (x: w - 4, y: 0, width: 5, height: 5),
      (x: 0, y: h - 4, width: 5, height: 5),
      (x: -1, y: 0, width: 5, height: 5),
    ]) {
      for (final bool rotate in <bool>[false, true]) {
        expect(
          () => ppRecPreprocess(page, crop: c, rotateCcw90: rotate),
          throwsA(isA<ContractError>()),
          reason: '$c rotate=$rotate',
        );
      }
    }
  });

  test('文字块夹进页面：越界部分截掉、极小框至少 1 像素、页外的框为空', () {
    final img.Image page = pages['RGB']!;
    OcrCropBounds? at(double l, double t, double r, double b) => cropOcrBlock(
      page,
      OcrRect(left: l, top: t, right: r, bottom: b),
    )?.bounds;
    expect(at(-9, -9, 1000, 1000), (x: 0, y: 0, width: w, height: h));
    expect(at(10.7, 20.2, 30.1, 40.9), (x: 10, y: 20, width: 20, height: 21));
    expect(at(10.2, 20.2, 10.3, 20.3), (x: 10, y: 20, width: 1, height: 1));
    expect(at(w + 5, 0, w + 50, 50), isNull);
  });
}
