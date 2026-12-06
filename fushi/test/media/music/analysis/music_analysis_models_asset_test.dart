// PR #4731 复审：整首音频分析模型的安装原先是回调式下载器桥成的流，取消订阅
// 只摘监听、下载照写；管理器放出单飞键后下一次 ensure 会和旧写者同写一个目录
// （BUG-3693 那类）。现在安装就是下载器的流，取消要等下载体收尾才返回。
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/analysis/music_audio_analysis_models.dart';
import 'package:fushi/src/media/music/analysis/music_audio_analysis_service.dart';
import 'package:fushi_asr_core/asr_core.dart' show ModelDownloadEvent;
import 'package:fushi_engine/model_assets/model_asset_manager.dart';

void main() {
  test('取消安装：等下载体收尾（关连接 / 文件句柄）后才放出单飞键', () async {
    final Directory dir = Directory.systemTemp.createTempSync('music_models_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final Completer<void> nextChunk = Completer<void>();
    bool writerExited = false;
    Stream<ModelDownloadEvent> download(
      Directory _,
      List<MusicAnalysisModelFile> _,
    ) async* {
      try {
        yield const ModelDownloadEvent(
          fileName: 'beat_this.onnx',
          receivedBytes: 1,
          totalBytes: 2,
        );
        await nextChunk.future;
        yield const ModelDownloadEvent(
          fileName: 'beat_this.onnx',
          receivedBytes: 2,
          totalBytes: 2,
        );
      } finally {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        writerExited = true;
      }
    }

    final ModelAssetManager assets = ModelAssetManager();
    final MusicAnalysisModelsAsset asset = MusicAnalysisModelsAsset(
      dir: dir,
      files: const <MusicAnalysisModelFile>[
        MusicAnalysisModelFile(
          fileName: 'beat_this.onnx',
          expectedBytes: 2,
          sha256: '',
        ),
      ],
      download: download,
    );
    final Future<Object?> watched = assets
        .ensure(asset)
        .drain<void>()
        .then<Object?>((_) => null, onError: (Object e) => e);
    await pumpEventQueue();
    expect(assets.progressOf(asset.id)?.receivedBytes, 1);

    final Future<void> cancelled = assets.cancel(asset.id);
    await pumpEventQueue();
    expect(assets.isInstalling(asset.id), isTrue, reason: '写者还没退出');
    nextChunk.complete();
    await cancelled.timeout(const Duration(seconds: 5));
    expect(writerExited, isTrue);
    expect(assets.isInstalling(asset.id), isFalse);
    expect(await watched, isA<ModelAssetCancelled>());
  });
}
