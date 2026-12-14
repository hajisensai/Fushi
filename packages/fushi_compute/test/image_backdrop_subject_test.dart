@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_failures/fushi_failures.dart' show ContractError;
import 'package:test/test.dart';

const int _w = 160;
const int _h = 54;
const int _pink = 0xFFC0CB;
const int _blue = 0x0000FF;
const int _ink = 0x281E3C;

/// 纯色不透明底 [bg] 上依次画实心矩形（列 [x0, x1)、行 [y0, y1)），行紧排非预乘 RGBA。
Uint8List _canvas(
  int bg, [
  List<(int x0, int y0, int x1, int y1, int rgb)> rects =
      const <(int, int, int, int, int)>[],
]) {
  final Uint8List out = Uint8List(_w * _h * 4);
  void put(int x, int y, int rgb) {
    final int i = (y * _w + x) * 4;
    out[i] = (rgb >> 16) & 0xFF;
    out[i + 1] = (rgb >> 8) & 0xFF;
    out[i + 2] = rgb & 0xFF;
    out[i + 3] = 255;
  }

  for (int y = 0; y < _h; y++) {
    for (int x = 0; x < _w; x++) {
      put(x, y, bg);
    }
  }
  for (final (int x0, int y0, int x1, int y1, int rgb) in rects) {
    for (int y = y0; y < y1; y++) {
      for (int x = x0; x < x1; x++) {
        put(x, y, rgb);
      }
    }
  }
  return out;
}

/// `ffc_image_backdrop_subject` 的绑定：判据的细分用例在
/// native/fushi_compute/src/image/backdrop.rs，这里验跨 FFI 的结果形态与入参校验。
void main() {
  final FushiComputeImage kernel = FushiComputeImage.instance;

  test('纯色横幅正中的人物：重心与左右缘落在人物上', () {
    // 3:1 横幅缩图，人物占 58～92 列、上沿到底（MangaBaka 横幅的形状）。
    final ({double center, double start, double end})? s = kernel
        .backdropSubject(
          _canvas(_pink, <(int, int, int, int, int)>[(58, 4, 92, _h, _ink)]),
          _w,
          _h,
        );
    expect(s, isNotNull);
    expect(s!.center, closeTo(75 / _w, 0.01));
    expect(s.start, inInclusiveRange(58 / _w - 0.01, 60 / _w));
    expect(s.end, inInclusiveRange(90 / _w, 92 / _w + 0.01));
    expect(s.start <= s.center && s.center <= s.end, isTrue);
  });

  test('多色边缘按整像素比一致率（外部 PR #5177 的 Dart 版把 70% 算成 40%）', () {
    // 底边左段 127 像素是蓝的，其余 297 个边缘像素是粉的：70% 与底色一致，够 0.6。
    final ({double center, double start, double end})? s = kernel
        .backdropSubject(
          _canvas(_pink, <(int, int, int, int, int)>[
            (60, 8, 100, 50, _ink),
            (0, _h - 1, 127, _h, _blue),
          ]),
          _w,
          _h,
        );
    expect(s, isNotNull);
    expect(s!.center, closeTo(0.5, 0.01));
  });

  test('没有清楚的主体返回 null：空图、边缘一半一半、前景铺满、图太小', () {
    expect(kernel.backdropSubject(_canvas(_pink), _w, _h), isNull);
    expect(
      kernel.backdropSubject(
        _canvas(_pink, <(int, int, int, int, int)>[
          (0, 0, _w, _h ~/ 2, _blue),
          (60, 8, 100, 50, _ink),
        ]),
        _w,
        _h,
      ),
      isNull,
    );
    expect(
      kernel.backdropSubject(
        _canvas(_pink, <(int, int, int, int, int)>[(2, 2, 158, 52, _ink)]),
        _w,
        _h,
      ),
      isNull,
    );
    expect(kernel.backdropSubject(Uint8List(4 * 4 * 4), 4, 4), isNull);
  });

  test('两次调用互不串结果（输出槽复用）', () {
    final Uint8List subject = _canvas(_pink, <(int, int, int, int, int)>[
      (20, 6, 50, 52, _ink),
    ]);
    final ({double center, double start, double end})? first = kernel
        .backdropSubject(subject, _w, _h);
    expect(kernel.backdropSubject(_canvas(_pink), _w, _h), isNull);
    expect(kernel.backdropSubject(subject, _w, _h), first);
    expect(first!.center, closeTo(35 / _w, 0.01));
  });

  test('尺寸非正 / 像素不够：ContractError', () {
    expect(
      () => kernel.backdropSubject(Uint8List(16), _w, _h),
      throwsA(isA<ContractError>()),
    );
    expect(
      () => kernel.backdropSubject(Uint8List(16), 0, 4),
      throwsA(isA<ContractError>()),
    );
  });
}
