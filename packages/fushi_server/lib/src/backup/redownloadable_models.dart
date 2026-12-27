/// 整机备份不带的模型：本程序的下载器写下来、能原样重新下载的那些（`models pull` 与首次用到时的
/// 自动下载），以及由它们在本机转换出来的派生图。
///
/// 按**文件**认，不按目录认：同一个目录里用户自己放的模型（清单里没有的文件名，或同名但大小对不上）
/// 照常进包——那些没有第二个地方能找回来。
library;

import 'dart:io';

import 'package:fushi_asr_core/asr_core.dart' as asr;
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/media/manga/panel_model_manifest.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart';
import 'package:fushi_engine/ocr/manga_ocr_model_manifest.dart';
import 'package:fushi_engine/srs/srs_rwkv_attach.dart' show srsRwkvModelsDir;
import 'package:fushi_engine/srs/srs_rwkv_models.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:path/path.dart' as p;

/// 一个数据目录（活的或解出来的）里的可重新下载模型。
class RedownloadableModels {
  RedownloadableModels(ServerPaths paths) {
    final String asrRoot = paths.area(EngineStorageArea.asrModels).path;
    for (final asr.AsrModelPack pack in <asr.AsrModelPack>[
      ...asr.kAsrModelPacks,
      ...asr.kAsrOptionalModelPacks,
    ]) {
      final String dir = p.join(asrRoot, pack.id);
      _asrPackDirs.add(dir);
      // 人声分离模型与语言包同目录，只在歌曲素材上才下。
      for (final asr.AsrModelFile f in pack.withVocalSeparation().files) {
        _weights[p.join(dir, f.fileName)] = f.expectedBytes;
      }
    }
    final asr.MossModelStore moss = asr.MossModelStore(
      Directory(p.join(asrRoot, 'moss')),
    );
    _weights[moss.modelFile.path] = moss.file.expectedBytes;
    for (final asr.AudioCppRuntimePack pack in asr.kAudioCppRuntimePacks) {
      final asr.AudioCppRuntimeStore store = asr.AudioCppRuntimeStore(
        Directory(
          p.join(
            paths.area(EngineStorageArea.asrRuntimes).path,
            pack.directoryName,
          ),
        ),
        pack,
      );
      _runtimes.add(store);
    }
    final String ocrRoot = paths.area(EngineStorageArea.ocrModels).path;
    for (final MangaOcrLocalModel model in MangaOcrLocalModel.values) {
      for (final MangaOcrModelFile f in <MangaOcrModelFile>[
        ...model.manifest,
        ...?model.supersededGeneration?.manifest,
      ]) {
        _weights[p.join(ocrRoot, model.modelsDirectoryName, f.fileName)] =
            f.expectedBytes;
      }
    }
    for (final SrsRwkvModelSize size in SrsRwkvModelSize.values) {
      final SrsRwkvModels rwkv = SrsRwkvModels(
        dir: srsRwkvModelsDir(paths.support),
        size: size,
      );
      _weights[rwkv.weightsFile.path] = rwkv.model.expectedBytes;
    }
    if (kMangaPanelModelBytes case final int bytes) {
      _weights[p.join(
            paths.area(EngineStorageArea.mangaPanelDetector).path,
            kMangaPanelModelFileName,
          )] =
          bytes;
    }
  }

  /// 清单里的权重文件：路径 → 清单写的字节数。
  final Map<String, int> _weights = <String, int>{};

  /// 语言包目录（派生图只在这里面）。
  final Set<String> _asrPackDirs = <String>{};

  /// 解压出来的运行库目录。
  final List<asr.AudioCppRuntimeStore> _runtimes = <asr.AudioCppRuntimeStore>[];

  /// [path] 是下载器装好的运行库目录（带它写的完成标记）：整个不带。
  bool isRuntimeDirectory(String path) => _runtimes.any(
    (asr.AudioCppRuntimeStore r) => r.dir.path == path && r.isReady,
  );

  /// [path] 是清单里的权重：大小与清单一致才算。
  bool isWeights(String path) {
    final int? expected = _weights[path];
    return expected != null && _length(path) == expected;
  }

  /// [path] 是没下完的权重，或由权重转换出来的图（旁边有转换时写的 `.meta.json`）：缺了照常
  /// 重下 / 重转，不值得单独报告。
  bool isByproduct(String path) {
    if (path.endsWith('.part')) {
      return _weights.containsKey(path.substring(0, path.length - 5));
    }
    final String name = p.basename(path);
    return _asrPackDirs.contains(p.dirname(path)) &&
        (name.endsWith('.fp16.onnx') ||
            (name.startsWith('greedy-') && name.endsWith('.onnx'))) &&
        File('$path.meta.json').existsSync();
  }

  /// 磁盘上现有的权重与运行库目录（还原时原地留着用）。
  List<String> existing() => <String>[
    for (final String path in _weights.keys)
      if (isWeights(path)) path,
    for (final asr.AudioCppRuntimeStore r in _runtimes)
      if (r.isReady) r.dir.path,
  ];

  static int? _length(String path) {
    final FileStat stat = FileStat.statSync(path);
    return stat.type == FileSystemEntityType.file ? stat.size : null;
  }
}
