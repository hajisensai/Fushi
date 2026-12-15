// 冻结「图片取种子色」的参照数据：packages/fushi_compute/test/fixtures/seed_color_vectors.json。
//
// 取色（Celebi 量化 = Wu + WSMeans，再过 Score）原先是 Dart 实现
// （fushi/lib/src/utils/misc/icon_seed_color.dart 调第三方包 material_color_utilities 0.13.0），
// 拍板台 pr5177b-ask1 定为搬进 Rust（native/fushi_compute/src/image/seed_color.rs，
// `ffc_image_seed_colors`），不要求与原实现逐位一致、颜色接近即可。本脚本把原 Dart 实现在一批
// 输入上的种子色 / 候选，以及 CAM16 / Lab 参照值冻结下来，Rust 单测（seed_color::tests）按
// 「与参照接近」断言（种子色同一色相族、灰图仍是灰）。
//
// 用法（仓库根）：
//   dart native/fushi_compute/tool/gen_seed_color_vectors.dart          重新生成
//   dart native/fushi_compute/tool/gen_seed_color_vectors.dart --check  只比对，不一致退出 1
//
// 本脚本是「参照实现」那一侧：它直接调 material_color_utilities（该包因 Hct / 调色板仍是 app 的
// 依赖），运行时取色只有 Rust 一份。
//
// 输入图不落盘：每张图由 (kind, w, h, seed, p0, p1) 经整数算法现生成
// （packages/fushi_compute/test/support/seed_color_images.dart），Rust 测试里有逐行对应的同一份
// 生成器（seed_color::tests::gen_image），两边都只用 32 位整数运算。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_color_utilities/material_color_utilities.dart';

import '../../../packages/fushi_compute/test/support/seed_color_images.dart';

const String _outPath =
    'packages/fushi_compute/test/fixtures/seed_color_vectors.json';

/// 与原 Dart 实现（icon_seed_color.dart）相同的三个常量。
const int _quantizeColors = 128;
const int _minAlpha = 128;
const int _noneSentinel = 0x00000000;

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
/// （WSMeans 要另外补簇）；灰阶；全透明 / 半透明；近似色抖动。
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
    out['seed'] = null;
    out['candidates'] = <String, List<int>>{
      '1': <int>[],
      '4': <int>[],
      '8': <int>[],
    };
    return out;
  }
  final QuantizerResult quantized = await QuantizerCelebi().quantize(
    pixels,
    _quantizeColors,
  );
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
        genSeedColorImage(s[0], s[1], s[2], s[3], s[4], s[5]),
        spec: s,
      ),
    );
  }
  images.add(await _vector('all_transparent_8x8', allTransparentImage(8, 8)));

  // CAM16 色相 / 彩度与 Lab 的逐色参照值（允许末位误差，Rust 侧按 1e-9 比）。
  final SeedColorImageRng colorRng = SeedColorImageRng(0xC0FFEE);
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
