import 'package:flutter_test/flutter_test.dart';

import '../helpers/product_source_roots.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';

/// 图片取主题种子色（Celebi 量化 + Score）只有 Rust 一份（拍板台 pr5177b-ask1）：
/// `FushiComputeImage.seedColors` → native/fushi_compute/src/image/seed_color.rs。
/// 原先 Dart 侧直接调 material_color_utilities 的量化器与 Score，搬走后不留回退；
/// 这里守住它不被写回来。
void main() {
  // app 的 lib 与各包的 lib（扫描面声明在 product_source_roots.dart）。
  final List<SourceFile> files = productDartSources();

  test('no Dart-side quantizer / Score in app or package code', () {
    expectScanScale(
      files.length,
      what: 'fushi/lib 与 packages/*/lib 下的 .dart',
      atLeast: 3000,
      measured: files.length,
    );
    // material_color_utilities 的量化与评分入口。该包的 Hct / 调色板仍在用，不在此列。
    final RegExp dartQuantize = RegExp(
      r'(?<![A-Za-z0-9_])(?:Quantizer(?:Celebi|Wu|Wsmeans|Map)\b|Score\.score\()',
    );
    for (final String sample in <String>[
      'await QuantizerCelebi().quantize(pixels, 128)',
      'QuantizerWsmeans.quantize(pixels, 128)',
      'Score.score(quantized.colorToCount, desired: 1)',
    ]) {
      expect(dartQuantize.hasMatch(sample), isTrue, reason: sample);
    }
    expect(dartQuantize.hasMatch('final double chromaScore.score()'), isFalse);
    final List<String> offenders = <String>[
      for (final SourceFile file in files)
        if (dartQuantize.hasMatch(file.masked)) file.path,
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '取种子色走 FushiComputeImage.seedColors（icon_seed_color.dart 的 '
          'extract* 已包好缩图与后台 isolate），不要在 Dart 里再跑一遍量化 / 评分',
    );
  });

  // `ColorScheme.fromImageProvider` 是 Flutter 框架自带的同一套量化 + Score，在 UI isolate
  // 上同步跑，透明 / 灰阶图落到谷歌蓝。存量四处已并到 Rust 取色（拍板台
  // pr5177b-ask1-ask1），这里守住不再出现：取封面配色用 `coverColorSchemeCache`，
  // 只要种子色用 `extractImageProviderSeedArgb`。
  test('no ColorScheme.fromImageProvider in app or package code', () {
    final RegExp fromImageProvider = RegExp(
      r'(?<![A-Za-z0-9_])ColorScheme\s*\.\s*fromImageProvider\(',
    );
    expect(
      fromImageProvider.hasMatch(
        'ColorScheme.fromImageProvider(provider: cover)',
      ),
      isTrue,
    );
    final List<String> users = <String>[
      for (final SourceFile file in files)
        if (fromImageProvider.hasMatch(file.masked)) file.path,
    ];
    expect(
      users,
      isEmpty,
      reason:
          '封面配色走 coverColorSchemeCache（后台 isolate 跑 Rust 取色，透明像素不参与、'
          '灰阶封面得灰配色），种子色走 extractImageProviderSeedArgb',
    );
  });
}
