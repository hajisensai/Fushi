/// 有声漫画导出包的包清单读写；zip 流式读写、取消、摘要在通用底层
/// `media/package/media_package_io.dart`。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_engine/tts/manga_audio/manga_audio_package.dart';
import 'package:fushi_engine/utils/archive/media_package.dart';

import 'package:fushi/src/media/package/media_package_io.dart';

/// 写包时按各卷实际写入的字节补齐 [template] 的 `files`，编成 `package.json`（BUG-6322）。
class MangaAudioPackageManifestWriter implements MediaPackageManifestWriter {
  const MangaAudioPackageManifestWriter(this.template);

  final MangaAudioPackageManifest template;

  @override
  String get name => kMangaAudioPackageManifestName;

  @override
  Uint8List encode(Map<String, MediaPackageFiles> groups) => utf8.encode(
    MangaAudioPackageManifest(
      version: template.version,
      createdAt: template.createdAt,
      app: template.app,
      series: template.series,
      volumes: <MangaAudioPackageVolume>[
        for (final MangaAudioPackageVolume v in template.volumes)
          v.withFiles(groups[v.id] ?? MediaPackageFiles.empty),
      ],
    ).encode(),
  );
}

/// 只读包里的 `package.json` 并解析（不解包）。不是 zip / 没有包清单 / 清单坏都抛
/// [MangaAudioPackageFormatException]。
Future<MangaAudioPackageManifest> readMangaAudioPackageManifest(
  String zipPath,
) async {
  final String? text = await readMediaPackageText(
    zipPath,
    kMangaAudioPackageManifestName,
  );
  if (text == null) {
    throw const MangaAudioPackageFormatException(
      'not_package',
      'not a zip with package.json',
    );
  }
  return MangaAudioPackageManifest.parse(text);
}
