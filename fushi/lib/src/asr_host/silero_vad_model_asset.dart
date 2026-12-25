/// Silero VAD 模型（`silero_vad.onnx`，有声书转写同一份，fushi_asr_core 的
/// [asr.kAsrVadFile]）在 [ModelAssetManager] 上的 provider。
///
/// 为什么单独一份：语音识别包自带这份文件，但不装识别包也要用 VAD 的地方（Galgame
/// 回环切片人声检测、无字幕时间时的句子音频人声检测）以前各自 `ModelFileDownloader`
/// 直下到 `asr_models/silero_vad/`——没有单飞，同一目录可能两个写者同时写，进度 /
/// 失败原因 / 取消在别处看不到（BUG-5696）。现在都经这个资产（单飞键
/// [kSileroVadModelAssetId]），取文件 / 建会话统一走 `silero_vad_session.dart`。
///
/// 就绪判据：任一识别包目录或专用目录 [kSileroVadModelDirName] 里有字节数对的
/// `silero_vad.onnx`（[findSileroVadModel]）——已下过识别包时直接借用，不重复下。
library;

import 'dart:io';

import 'package:fushi_asr_core/asr_core.dart' as asr;
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:meta/meta.dart' show visibleForOverriding;
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 单飞键：专用目录一份。
const String kSileroVadModelAssetId = 'asr:silero_vad';

/// 专用存放目录 `<support>/asr_models/<本目录>/`（没装识别包时下到这里）。
const String kSileroVadModelDirName = 'silero_vad';

bool _vadFileReady(File file) =>
    file.existsSync() && file.lengthSync() == asr.kAsrVadFile.expectedBytes;

Future<Directory> _asrModelsRoot() async {
  final Directory support = await AppPaths.supportRootDirectory();
  return Directory(EngineStorageArea.asrModels.pathUnder(support.path));
}

/// 盘上可直接用的那份 `silero_vad.onnx`（任一识别包目录或专用目录）；没有为 null。
Future<File?> findSileroVadModel() async {
  final Directory models = await _asrModelsRoot();
  if (!await models.exists()) return null;
  await for (final FileSystemEntity entity in models.list()) {
    if (entity is! Directory) continue;
    final File candidate = File(p.join(entity.path, asr.kAsrVadFile.fileName));
    if (_vadFileReady(candidate)) return candidate;
  }
  return null;
}

/// Silero VAD 模型资产。见文件头。
class SileroVadModelAsset extends ModelAsset {
  const SileroVadModelAsset();

  @override
  String get id => kSileroVadModelAssetId;

  @override
  Future<ModelAssetReadiness> readiness() async {
    final bool ready = await findSileroVadModel() != null;
    return ModelAssetReadiness(
      ready: ready,
      totalBytes: asr.kAsrVadFile.expectedBytes,
      obtainedBytes: ready ? asr.kAsrVadFile.expectedBytes : 0,
    );
  }

  @override
  @visibleForOverriding
  Stream<ModelAssetItemProgress> install() async* {
    final Directory target = Directory(
      p.join((await _asrModelsRoot()).path, kSileroVadModelDirName),
    );
    await for (final asr.ModelDownloadEvent event
        in asr.ModelFileDownloader().downloadAll(
          files: const <asr.DownloadableModelFile>[asr.kAsrVadFile],
          targetDir: target,
          isReady: _vadFileReady,
        )) {
      if (event.done) continue;
      yield ModelAssetItemProgress(
        item: event.fileName,
        receivedBytes: event.receivedBytes,
      );
    }
  }
}
