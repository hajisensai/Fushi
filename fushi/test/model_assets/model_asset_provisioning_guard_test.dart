// 架构重构 I4（审计 model-provisioning-duplicated）对齐守卫：本机模型下载只经
// `ModelAssetManager`。以前「单飞 + 进度 + 失败原因 + 取消」写了好几份，PR #4731
// 复审时又在漫画分镜 / 超分模型里各找到一份没收编的单飞表——靠人盘点会漏，这里
// 让新漏的一处直接红。
//
// 规则：fushi/lib 与 packages/*/lib 下出现模型下载原语的文件，必须是下列之一：
// - 自己就是 `ModelAsset` provider（同文件 `extends ModelAsset`）；
// - 登记为「下载原语」：只定义下载流，由登记的那个 provider 文件包成 `ModelAsset`
//   （守卫核对 provider 文件确实 `extends ModelAsset` 且 import 了它）；
// - 登记为待收编：写明 BUG 号（BUG 文件须存在）。登记只减不增，收编一处删一条。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 模型下载原语：上游通用下载器、OCR 模型下载器、ASR 服务的模型下载。
final RegExp _primitive = RegExp(
  r'ModelFileDownloader\(|MangaOcrModelDownloader\(|\.downloadModel\(',
);

/// 只定义下载流、由 provider 包成 `ModelAsset` 的文件 → (包它的 provider 文件,
/// provider 经哪个库拿到它)。
const Map<String, (String, String)> _wrappedPrimitives =
    <String, (String, String)>{
      'lib/src/media/music/analysis/music_audio_analysis_models.dart': (
        'lib/src/media/music/analysis/music_audio_analysis_service.dart',
        'music_audio_analysis_models.dart',
      ),
      // OCR 模型下载经引擎的 `MangaOcrService.downloadModels`（实现里用下载器）。
      '../packages/fushi_engine/lib/ocr/manga_ocr_model_downloader.dart': (
        'lib/src/media/manga/ocr/manga_ocr_model_downloads.dart',
        'package:fushi_engine/ocr/manga_ocr_service.dart',
      ),
      '../packages/fushi_engine/lib/ocr/manga_ocr_service_impl.dart': (
        'lib/src/media/manga/ocr/manga_ocr_model_downloads.dart',
        'package:fushi_engine/ocr/manga_ocr_service.dart',
      ),
    };

/// 还没收编、已登记 BUG 的（只减不增）。
const Map<String, String> _pending = <String, String>{
  'lib/src/mining/gal_loopback_voice_detector.dart': 'BUG-5696',
  'lib/src/ocr/gal_lookup_calibration_ocr.dart': 'BUG-5696',
  '../packages/fushi_engine/lib/srs/srs_rwkv_models.dart': 'BUG-5696',
  '../packages/fushi_server/lib/src/admin/admin_api.dart': 'BUG-5683',
  '../packages/fushi_server/lib/src/cli.dart': 'BUG-5683',
  '../packages/fushi_server/lib/src/commands/ocr_commands.dart': 'BUG-5683',
};

List<String> _libRoots() => <String>[
  'lib',
  for (final FileSystemEntity package in Directory('../packages').listSync())
    if (package is Directory && Directory('${package.path}/lib').existsSync())
      '${package.path.replaceAll(r'\', '/')}/lib',
];

Iterable<String> _dartFiles(String root) sync* {
  for (final FileSystemEntity entity in Directory(
    root,
  ).listSync(recursive: true)) {
    if (entity is! File) continue;
    final String path = entity.path.replaceAll(r'\', '/');
    if (!path.endsWith('.dart') || path.endsWith('.g.dart')) continue;
    yield path;
  }
}

bool _isProvider(String source) =>
    RegExp(r'extends\s+ModelAsset\b').hasMatch(source);

void main() {
  test('模型下载原语只出现在 ModelAsset provider 或登记过的文件里', () {
    expect(Directory('lib/src/model_assets').existsSync(), isTrue);
    final List<String> offenders = <String>[];
    final Set<String> seen = <String>{};
    for (final String root in _libRoots()) {
      for (final String path in _dartFiles(root)) {
        final String source = File(path).readAsStringSync();
        if (!_primitive.hasMatch(source)) continue;
        seen.add(path);
        if (_isProvider(source)) continue;
        if (_wrappedPrimitives.containsKey(path)) continue;
        if (_pending.containsKey(path)) continue;
        offenders.add(path);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '这些文件自己下模型却不是 ModelAsset provider：写一个 provider 交给 '
          '`modelAssets.ensure`（单飞 / 进度 / 取消归管理器），或者把下载流登记进 '
          '_wrappedPrimitives 并由 provider 包起来',
    );
    final List<String> stale = <String>[
      for (final String path in <String>[
        ..._wrappedPrimitives.keys,
        ..._pending.keys,
      ])
        if (!seen.contains(path)) path,
    ];
    expect(stale, isEmpty, reason: '登记过期（已收编或已删）：从清单里删掉');
  });

  test('登记的下载原语确实由 provider 包着', () {
    _wrappedPrimitives.forEach((String primitive, (String, String) entry) {
      final (String provider, String via) = entry;
      final String source = File(provider).readAsStringSync();
      expect(_isProvider(source), isTrue, reason: provider);
      expect(source, contains(via), reason: '$provider 应当经 $via 用 $primitive');
    });
  });

  test('待收编登记的 BUG 文件存在', () {
    final List<String> bugs = Directory('../docs/bugs')
        .listSync()
        .map((FileSystemEntity e) => e.path.replaceAll(r'\', '/'))
        .toList();
    for (final String bug in _pending.values.toSet()) {
      expect(
        bugs.any((String path) => path.contains('/$bug-')),
        isTrue,
        reason: bug,
      );
    }
  });
}
