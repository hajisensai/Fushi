import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_shader_downloader.dart';
import 'package:path/path.dart' as p;

/// 存储页 Anime4K 预设的认名与删除原语：清单并集、只认清单内文件名、删除不碰用户文件。
void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('anime4k_storage_test');
  });

  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：留给系统临时目录清理。
    }
  });

  String writeFile(String name, int bytes) {
    final File f = File(p.join(dir.path, name))
      ..writeAsBytesSync(List<int>.filled(bytes, 0x61));
    return f.path;
  }

  test('清单是全预设文件名的去重并集且非空', () {
    final List<String> manifest = anime4kManifestFileNames();
    expect(manifest, isNotEmpty);
    expect(manifest.toSet().length, manifest.length);
    for (final Anime4kPreset preset in kAnime4kPresets) {
      for (final String name in preset.fileNames) {
        expect(manifest, contains(name));
      }
    }
  });

  test('只认清单内文件名', () {
    expect(
      isAnime4kPresetFile(p.join(dir.path, anime4kManifestFileNames().first)),
      isTrue,
    );
    expect(isAnime4kPresetFile(p.join(dir.path, 'My_Custom.glsl')), isFalse);
  });

  test('删除清单内文件；已经不在的算成功', () async {
    final List<String> manifest = anime4kManifestFileNames();
    final String a = writeFile(manifest[0], 10);
    final String gone = p.join(dir.path, manifest[1]);
    final String own = writeFile('My_Custom_Shader.glsl', 30);

    expect(await deleteAnime4kPresetFiles(<String>[a, gone]), isNull);

    expect(File(a).existsSync(), isFalse);
    expect(File(own).existsSync(), isTrue);
  });

  test('非清单路径直接拒绝，一个文件也不删', () async {
    final String a = writeFile(anime4kManifestFileNames().first, 10);
    final String own = writeFile('My_Custom_Shader.glsl', 30);

    await expectLater(
      deleteAnime4kPresetFiles(<String>[a, own]),
      throwsArgumentError,
    );
    expect(File(a).existsSync(), isTrue);
    expect(File(own).existsSync(), isTrue, reason: '用户自导入的着色器绝不能被删');
  });
}
