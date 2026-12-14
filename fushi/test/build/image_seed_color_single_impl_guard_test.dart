// tests-for-changes: fushi/lib/**, packages/*/lib/**

import 'package:flutter_test/flutter_test.dart';

import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';

/// 图片取主题种子色（Celebi 量化 + Score）只有 Rust 一份（拍板台 pr5177b-ask1）：
/// `FushiComputeImage.seedColors` → native/fushi_compute/src/image/seed_color.rs。
/// 原先 Dart 侧直接调 material_color_utilities 的量化器与 Score，搬走后不留回退；
/// 这里守住它不被写回来。
void main() {
  final List<SourceFile> files = <SourceFile>[
    ...dartSourcesUnder('lib'),
    ...dartSourcesUnder(
      '../packages',
    ).where((SourceFile f) => f.path.contains('/lib/')),
  ];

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
  // 上同步跑，透明 / 灰阶图落到谷歌蓝。存量四处的口径（要不要并到 Rust 取色、灰阶封面
  // 从蓝变灰）待拍板，这里只许减不许增：新代码取封面色用 `extractImageProviderSeedArgb`
  // / `coverColorSchemeCache`。
  test('ColorScheme.fromImageProvider call sites only shrink', () {
    final RegExp fromImageProvider = RegExp(
      r'(?<![A-Za-z0-9_])ColorScheme\s*\.\s*fromImageProvider\(',
    );
    expect(
      fromImageProvider.hasMatch(
        'ColorScheme.fromImageProvider(provider: cover)',
      ),
      isTrue,
    );
    final Set<String> users = <String>{
      for (final SourceFile file in files)
        if (fromImageProvider.hasMatch(file.masked)) file.path,
    };
    expect(users, <String>{
      'lib/src/media/audiobook/lyrics_player/lyrics_player_overlay.dart',
      'lib/src/pages/implementations/discovery/discovery_source_block.dart',
      'lib/src/pages/implementations/music/music_lyrics_page.dart',
      'lib/src/pages/implementations/video_remote/video_remote_scaffold.dart',
    }, reason: '新增的改用 extractImageProviderSeedArgb；删掉一处就同步删这里的一行');
  });
}
