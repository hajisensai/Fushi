// 冻结「图片取种子色」的测试向量：packages/fushi_compute/test/fixtures/seed_color_vectors.json。
//
// 取色（Celebi 量化 = Wu + WSMeans，再过 Score）原先是 Dart 实现
// （fushi/lib/src/utils/misc/icon_seed_color.dart 调第三方包 material_color_utilities 0.13.0），
// 拍板台 pr5177b-ask1 定为搬进 Rust（native/fushi_compute/src/image/seed_color.rs，
// `ffc_image_seed_colors`）。搬之前用本脚本把 Dart 实现在一批输入上的输出冻结下来，Rust 侧
// 单测（seed_color::tests）与 Dart 绑定测试（packages/fushi_compute/test/image_seed_colors_test.dart）
// 都对着这份向量断言。
//
// 用法（仓库根）：
//   dart native/fushi_compute/tool/gen_seed_color_vectors.dart          重新生成
//   dart native/fushi_compute/tool/gen_seed_color_vectors.dart --check  只比对，不一致退出 1
//
// 本脚本是「参照实现」那一侧：它直接调 material_color_utilities（该包因 Hct / 调色板仍是 app 的
// 依赖），运行时取色只有 Rust 一份。`--check` 就是两边的对拍：Rust 单测绿 + 本脚本 `--check`
// 绿 = Rust 与参照实现在这批输入上逐位一致。升级 material_color_utilities 后 `--check` 红，说明
// 上游改了量化 / 评分口径，要不要跟由人定（跟就同步改 Rust 再重生成）。
//
// 输入图不落盘：每张图由 (kind, w, h, seed, p0, p1) 经下面的整数算法现生成，Rust 测试里有
// 逐行对应的同一份生成器（seed_color::tests::gen_image），两边都只用 32 位整数运算。
//
// 超越函数（pow / atan2 / cos）Dart VM 走宿主 C 库，末位可能随平台不同；向量在 Windows x64
// 上生成。Rust 侧用纯 Rust 的 libm，五端结果一致。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_color_utilities/material_color_utilities.dart';

const String _outPath =
    'packages/fushi_compute/test/fixtures/seed_color_vectors.json';

/// 与原 Dart 实现（icon_seed_color.dart）相同的三个常量。
const int _quantizeColors = 128;
const int _minAlpha = 128;
const int _noneSentinel = 0x00000000;

/// xorshift32：两种语言都能逐位复现的输入发生器（与取色算法无关）。
class _Rng {
  _Rng(int seed) : _x = seed == 0 ? 0x9E3779B9 : seed & 0xFFFFFFFF;

  int _x;

  int next() {
    int x = _x;
    x ^= (x << 13) & 0xFFFFFFFF;
    x ^= x >> 17;
    x ^= (x << 5) & 0xFFFFFFFF;
    _x = x & 0xFFFFFFFF;
    return _x;
  }

  int below(int n) => next() % n;
}

int _clamp255(int v) => v < 0 ? 0 : (v > 255 ? 255 : v);

int _jitter(_Rng rng, int v, int amount) {
  if (amount == 0) return v;
  return _clamp255(v + rng.below(2 * amount + 1) - amount);
}

/// 生成 [w]×[h] 的非预乘 RGBA8888。[kind]：
/// 0 纯色；1 全随机噪声；2 调色板（p0 种颜色，逐通道抖动 ±p1）；3 渐变（蓝通道 p0 + 抖动 p1）；
/// 4 色块（底色 + p0 个矩形，抖动 ±p1）；5 灰阶（p0 档灰，抖动 ±p1）；
/// 6 透明底图标（透明区填随机 RGB，圆形主体 + 圆环，抖动 ±p1，p0 = 边缘半透明带宽度）；
/// 7 调色板 + 逐像素随机 alpha（p0 种颜色，抖动 ±p1）。
Uint8List genImage(int kind, int w, int h, int seed, int p0, int p1) {
  final _Rng rng = _Rng(seed);
  final Uint8List out = Uint8List(w * h * 4);
  void put(int i, int r, int g, int b, int a) {
    out[i * 4] = r;
    out[i * 4 + 1] = g;
    out[i * 4 + 2] = b;
    out[i * 4 + 3] = a;
  }

  switch (kind) {
    case 0:
      final int c = rng.next();
      for (int i = 0; i < w * h; i++) {
        put(i, (c >> 16) & 255, (c >> 8) & 255, c & 255, 255);
      }
    case 1:
      for (int i = 0; i < w * h; i++) {
        final int c = rng.next();
        put(i, (c >> 16) & 255, (c >> 8) & 255, c & 255, 255);
      }
    case 2:
    case 7:
      final List<int> palette = <int>[
        for (int k = 0; k < p0; k++) rng.next() & 0xFFFFFF,
      ];
      for (int i = 0; i < w * h; i++) {
        final int c = palette[rng.below(p0)];
        final int r = _jitter(rng, (c >> 16) & 255, p1);
        final int g = _jitter(rng, (c >> 8) & 255, p1);
        final int b = _jitter(rng, c & 255, p1);
        final int a = kind == 7 ? rng.below(256) : 255;
        put(i, r, g, b, a);
      }
    case 3:
      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          final int r = w > 1 ? x * 255 ~/ (w - 1) : 0;
          final int g = h > 1 ? y * 255 ~/ (h - 1) : 0;
          final int b = _jitter(rng, p0, p1);
          put(y * w + x, r, g, b, 255);
        }
      }
    case 4:
      final int bg = rng.next() & 0xFFFFFF;
      final Uint32List canvas = Uint32List(w * h)
        ..fillRange(0, w * h, bg);
      for (int k = 0; k < p0; k++) {
        final int c = rng.next() & 0xFFFFFF;
        final int x0 = rng.below(w);
        final int y0 = rng.below(h);
        final int x1 = x0 + 1 + rng.below(w - x0);
        final int y1 = y0 + 1 + rng.below(h - y0);
        for (int y = y0; y < y1; y++) {
          for (int x = x0; x < x1; x++) {
            canvas[y * w + x] = c;
          }
        }
      }
      for (int i = 0; i < w * h; i++) {
        final int c = canvas[i];
        final int r = _jitter(rng, (c >> 16) & 255, p1);
        final int g = _jitter(rng, (c >> 8) & 255, p1);
        final int b = _jitter(rng, c & 255, p1);
        put(i, r, g, b, 255);
      }
    case 5:
      final List<int> levels = <int>[
        for (int k = 0; k < p0; k++) rng.below(256),
      ];
      for (int i = 0; i < w * h; i++) {
        final int v = _jitter(rng, levels[rng.below(p0)], p1);
        put(i, v, v, v, 255);
      }
    case 6:
      final int body = rng.next() & 0xFFFFFF;
      final int ring = rng.next() & 0xFFFFFF;
      final int cx2 = w; // 圆心 ×2，避免半像素
      final int cy2 = h;
      final int rad2 = (w < h ? w : h); // 直径
      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          final int dx = 2 * x + 1 - cx2;
          final int dy = 2 * y + 1 - cy2;
          final int d2 = dx * dx + dy * dy; // (2·距离)²
          final int outer = rad2 * rad2;
          final int inner = (rad2 * 3 ~/ 4) * (rad2 * 3 ~/ 4);
          final int edge = (rad2 + 2 * p0) * (rad2 + 2 * p0);
          final int i = y * w + x;
          if (d2 <= inner) {
            put(
              i,
              _jitter(rng, (body >> 16) & 255, p1),
              _jitter(rng, (body >> 8) & 255, p1),
              _jitter(rng, body & 255, p1),
              255,
            );
          } else if (d2 <= outer) {
            put(
              i,
              _jitter(rng, (ring >> 16) & 255, p1),
              _jitter(rng, (ring >> 8) & 255, p1),
              _jitter(rng, ring & 255, p1),
              255,
            );
          } else if (d2 <= edge) {
            put(
              i,
              (ring >> 16) & 255,
              (ring >> 8) & 255,
              ring & 255,
              rng.below(256),
            );
          } else {
            final int c = rng.next();
            put(i, (c >> 16) & 255, (c >> 8) & 255, c & 255, 0);
          }
        }
      }
    default:
      throw ArgumentError('unknown kind $kind');
  }
  return out;
}

List<int> _opaquePixels(Uint8List rgba) {
  final List<int> pixels = <int>[];
  for (int i = 0; i + 3 < rgba.length; i += 4) {
    if (rgba[i + 3] < _minAlpha) continue;
    pixels.add(0xFF000000 | (rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2]);
  }
  return pixels;
}

/// 原 `iconSeedFromRgba` 的量化之后部分（逐行照搬）。
int? _seedOf(Map<int, int> colorToCount) {
  final List<int> scored = Score.score(
    colorToCount,
    desired: 1,
    fallbackColorARGB: _noneSentinel,
  );
  if (scored.isNotEmpty && scored.first != _noneSentinel) return scored.first;
  final List<int> unfiltered = Score.score(
    colorToCount,
    desired: 1,
    fallbackColorARGB: _noneSentinel,
    filter: false,
  );
  if (unfiltered.isNotEmpty && unfiltered.first != _noneSentinel) {
    return unfiltered.first;
  }
  int? best;
  int bestCount = -1;
  colorToCount.forEach((int argb, int count) {
    if (count > bestCount) {
      best = argb;
      bestCount = count;
    }
  });
  return best;
}

/// 原 `seedCandidatesFromRgba` 的量化之后部分（逐行照搬）。
List<int> _candidatesOf(Map<int, int> colorToCount, int desired) {
  final List<int> scored = Score.score(
    colorToCount,
    desired: desired,
    fallbackColorARGB: _noneSentinel,
  ).where((int argb) => argb != _noneSentinel).toList();
  if (scored.isNotEmpty) return scored;
  final int? gray = _seedOf(colorToCount);
  return gray == null ? const <int>[] : <int>[gray];
}

/// (kind, w, h, seed, p0, p1)。覆盖：1×1 到 112×200；颜色数少于 / 多于 128；Wu 给不满簇数
/// （走 Dart `Random(0x42688)` 补簇）；灰阶；全透明 / 半透明；近似色抖动。
const List<List<int>> _specs = <List<int>>[
  <int>[0, 1, 1, 1, 0, 0],
  <int>[0, 16, 16, 2, 0, 0],
  <int>[0, 112, 112, 3, 0, 0],
  <int>[1, 2, 2, 4, 0, 0],
  <int>[1, 3, 5, 5, 0, 0],
  <int>[1, 16, 16, 6, 0, 0],
  <int>[1, 64, 48, 7, 0, 0],
  <int>[1, 112, 112, 8, 0, 0],
  <int>[2, 16, 16, 9, 2, 0],
  <int>[2, 32, 32, 10, 3, 0],
  <int>[2, 32, 32, 11, 5, 2],
  <int>[2, 64, 64, 12, 8, 3],
  <int>[2, 112, 112, 13, 4, 6],
  <int>[2, 112, 112, 14, 12, 4],
  <int>[2, 112, 112, 15, 40, 1],
  <int>[2, 112, 112, 16, 100, 0],
  <int>[2, 112, 112, 17, 127, 0],
  <int>[2, 112, 112, 18, 128, 0],
  <int>[2, 112, 112, 19, 129, 0],
  <int>[2, 112, 112, 20, 200, 0],
  <int>[2, 112, 112, 21, 300, 1],
  <int>[2, 112, 63, 22, 6, 10],
  <int>[2, 75, 112, 23, 3, 20],
  <int>[2, 112, 200, 24, 16, 5],
  <int>[3, 112, 112, 25, 128, 0],
  <int>[3, 112, 112, 26, 40, 8],
  <int>[3, 112, 63, 27, 220, 3],
  <int>[3, 20, 112, 28, 0, 30],
  <int>[4, 112, 112, 29, 3, 0],
  <int>[4, 112, 112, 30, 6, 2],
  <int>[4, 112, 112, 31, 12, 5],
  <int>[4, 112, 112, 32, 25, 8],
  <int>[4, 112, 63, 33, 8, 12],
  <int>[4, 75, 112, 34, 5, 3],
  <int>[4, 112, 158, 35, 10, 4],
  <int>[4, 48, 48, 36, 4, 1],
  <int>[5, 32, 32, 37, 2, 0],
  <int>[5, 112, 112, 38, 4, 3],
  <int>[5, 112, 112, 39, 30, 0],
  <int>[5, 112, 112, 40, 200, 2],
  <int>[6, 32, 32, 41, 1, 0],
  <int>[6, 112, 112, 42, 2, 3],
  <int>[6, 112, 112, 43, 3, 10],
  <int>[6, 96, 112, 44, 1, 1],
  <int>[7, 16, 16, 45, 3, 0],
  <int>[7, 112, 112, 46, 10, 4],
  <int>[7, 112, 112, 47, 150, 0],
  <int>[7, 64, 64, 48, 1, 30],
];

/// 全透明图：所有像素 alpha 都低于门槛（没有可用像素）。
Uint8List _allTransparent(int w, int h) {
  final Uint8List out = Uint8List(w * h * 4);
  for (int i = 0; i < w * h; i++) {
    out[i * 4] = 255;
    out[i * 4 + 3] = i % _minAlpha;
  }
  return out;
}

Future<Map<String, Object?>> _vector(
  String name,
  Uint8List rgba, {
  List<int>? spec,
}) async {
  final List<int> pixels = _opaquePixels(rgba);
  final Map<String, Object?> out = <String, Object?>{
    'name': name,
    if (spec != null) 'spec': spec,
    'opaque': pixels.length,
  };
  if (pixels.isEmpty) {
    out['wu'] = <int>[];
    out['quantized'] = <int>[];
    out['seed'] = null;
    out['candidates'] = <String, List<int>>{
      '1': <int>[],
      '4': <int>[],
      '8': <int>[],
    };
    return out;
  }
  final QuantizerResult wu = await QuantizerWu().quantize(
    pixels,
    _quantizeColors,
  );
  final QuantizerResult quantized = await QuantizerCelebi().quantize(
    pixels,
    _quantizeColors,
  );
  out['wu'] = wu.colorToCount.keys.toList();
  // 展平成 [argb, count, argb, count, …]，顺序 = 量化结果的插入顺序。
  out['quantized'] = <int>[
    for (final MapEntry<int, int> e in quantized.colorToCount.entries) ...<int>[
      e.key,
      e.value,
    ],
  ];
  out['seed'] = _seedOf(quantized.colorToCount);
  out['candidates'] = <String, List<int>>{
    for (final int desired in <int>[1, 4, 8])
      '$desired': _candidatesOf(quantized.colorToCount, desired),
  };
  return out;
}

Future<String> _build() async {
  final List<Map<String, Object?>> images = <Map<String, Object?>>[];
  for (final List<int> s in _specs) {
    images.add(
      await _vector(
        'k${s[0]}_${s[1]}x${s[2]}_s${s[3]}_${s[4]}_${s[5]}',
        genImage(s[0], s[1], s[2], s[3], s[4], s[5]),
        spec: s,
      ),
    );
  }
  images.add(await _vector('all_transparent_8x8', _allTransparent(8, 8)));

  // Dart VM `Random(0x42688)`（WSMeans 补簇用的随机数）在几个上界下的前 48 个值。
  final List<Map<String, Object?>> rng = <Map<String, Object?>>[
    for (final int max in <int>[1, 2, 3, 7, 128, 129, 1000, 12544, 1 << 20])
      <String, Object?>{
        'max': max,
        'values': () {
          final math.Random r = math.Random(0x42688);
          return <int>[for (int i = 0; i < 48; i++) r.nextInt(max)];
        }(),
      },
  ];

  // CAM16 色相 / 彩度与 Lab 的逐色参照值（允许末位误差，Rust 侧按 1e-9 比）。
  final _Rng colorRng = _Rng(0xC0FFEE);
  final List<int> colors = <int>[
    0xFF000000,
    0xFFFFFFFF,
    0xFFFF0000,
    0xFF00FF00,
    0xFF0000FF,
    0xFF808080,
    0xFF4285F4,
    0xFF2E7D32,
    0xFFC62828,
    0xFF010101,
    0xFFFEFEFE,
    for (int i = 0; i < 53; i++) 0xFF000000 | (colorRng.next() & 0xFFFFFF),
  ];
  final List<Map<String, Object?>> hct = <Map<String, Object?>>[
    for (final int argb in colors)
      <String, Object?>{
        'argb': argb,
        'hue': Hct.fromInt(argb).hue,
        'chroma': Hct.fromInt(argb).chroma,
        'lab': ColorUtils.labFromArgb(argb),
      },
  ];

  final StringBuffer sb = StringBuffer()
    ..writeln('{')
    ..writeln(
      '  "_comment": "Generated by native/fushi_compute/tool/'
      'gen_seed_color_vectors.dart from material_color_utilities 0.13.0 '
      '(QuantizerCelebi 128 + Score). Do not edit by hand.",',
    )
    ..writeln('  "rng": [');
  for (int i = 0; i < rng.length; i++) {
    sb.writeln('    ${jsonEncode(rng[i])}${i + 1 < rng.length ? ',' : ''}');
  }
  sb
    ..writeln('  ],')
    ..writeln('  "hct": [');
  for (int i = 0; i < hct.length; i++) {
    sb.writeln('    ${jsonEncode(hct[i])}${i + 1 < hct.length ? ',' : ''}');
  }
  sb
    ..writeln('  ],')
    ..writeln('  "images": [');
  for (int i = 0; i < images.length; i++) {
    sb.writeln(
      '    ${jsonEncode(images[i])}${i + 1 < images.length ? ',' : ''}',
    );
  }
  sb
    ..writeln('  ]')
    ..writeln('}');
  return sb.toString();
}

Future<void> main(List<String> args) async {
  final String content = await _build();
  final File file = File(_outPath);
  if (args.contains('--check')) {
    final String existing = file.existsSync()
        ? file.readAsStringSync().replaceAll('\r\n', '\n')
        : '';
    if (existing != content) {
      stderr.writeln(
        '$_outPath is out of date with the reference implementation; '
        'see the header of this script before regenerating.',
      );
      exitCode = 1;
      return;
    }
    stdout.writeln('$_outPath is up to date.');
    return;
  }
  file.writeAsStringSync(content);
  stdout.writeln('wrote $_outPath (${content.length} bytes)');
}
