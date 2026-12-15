@TestOn('vm')
library;

import 'dart:isolate';
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_failures/fushi_failures.dart' show ContractError;
import 'package:test/test.dart';

/// [pixels] 个同色像素的非预乘 RGBA（[argb] 的 alpha 就是像素 alpha）。
Uint8List _solid(int argb, int pixels) {
  final Uint8List out = Uint8List(pixels * 4);
  for (int i = 0; i < pixels; i++) {
    out[i * 4] = (argb >> 16) & 0xFF;
    out[i * 4 + 1] = (argb >> 8) & 0xFF;
    out[i * 4 + 2] = argb & 0xFF;
    out[i * 4 + 3] = (argb >> 24) & 0xFF;
  }
  return out;
}

Uint8List _concat(List<Uint8List> parts) {
  final BytesBuilder b = BytesBuilder(copy: false);
  parts.forEach(b.add);
  return b.takeBytes();
}

/// 顶层函数：闭包只捕获像素与个数（测试体里的 `kernel` 不能跨 isolate）。
Future<List<int>> _seedColorsInIsolate(Uint8List rgba, int desired) =>
    Isolate.run(() => FushiComputeImage.instance.seedColors(rgba, desired));

/// `ffc_image_seed_colors` 的绑定：算法与「和原 Dart 实现接近」的用例在
/// native/fushi_compute/src/image/seed_color.rs，这里验跨 FFI 的口径、入参校验与后台 isolate 调用。
void main() {
  final FushiComputeImage kernel = FushiComputeImage.instance;

  test('transparent pixels do not take part', () {
    final Uint8List rgba = _concat(<Uint8List>[
      _solid(0x001565C0, 900),
      _solid(0xFFC62828, 100),
    ]);
    expect(kernel.seedColors(rgba, 1), <int>[0xFFC62828]);
  });

  test('no usable pixels yields an empty list', () {
    expect(kernel.seedColors(_solid(0x00FF0000, 64), 4), isEmpty);
    expect(kernel.seedColors(Uint8List(0), 4), isEmpty);
  });

  test('grayscale image yields exactly one gray candidate', () {
    final Uint8List rgba = _concat(<Uint8List>[
      _solid(0xFF404040, 256),
      _solid(0xFFE0E0E0, 768),
    ]);
    final List<int> seeds = kernel.seedColors(rgba, 4);
    expect(seeds, hasLength(1));
    final int c = seeds.single;
    expect((c >> 16) & 0xFF, (c >> 8) & 0xFF);
    expect((c >> 8) & 0xFF, c & 0xFF);
    expect(c >>> 24, 0xFF);
  });

  test('desired outside 1..seedColorsMaxDesired is a contract error', () {
    final Uint8List rgba = _solid(0xFFC62828, 4);
    expect(() => kernel.seedColors(rgba, 0), throwsA(isA<ContractError>()));
    expect(
      () => kernel.seedColors(rgba, FushiComputeImage.seedColorsMaxDesired + 1),
      throwsA(isA<ContractError>()),
    );
    expect(
      kernel.seedColors(rgba, FushiComputeImage.seedColorsMaxDesired),
      <int>[0xFFC62828],
    );
  });

  test(
    'same result from a background isolate (how the app calls it)',
    () async {
      final Uint8List rgba = _concat(<Uint8List>[
        _solid(0xFFC62828, 400),
        _solid(0xFF2E7D32, 300),
        _solid(0xFF1565C0, 200),
      ]);
      final List<int> here = kernel.seedColors(rgba, 4);
      final List<int> there = await _seedColorsInIsolate(rgba, 4);
      expect(there, here);
      expect(here, hasLength(3));
    },
  );
}
