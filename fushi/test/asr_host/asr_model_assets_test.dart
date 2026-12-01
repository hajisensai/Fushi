// PR #4731 复审：视频字幕 / 音乐歌词经 asrModelAssetFor 装识别模型，收编进
// ModelAssetManager 后不能顺带装 GPU 运行时（收编前这两条入口只下识别模型；
// CUDA 档的运行时可达上 GB）。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi/src/asr_host/asr_model_assets.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';

OnnxSessionFactory _unusedOnnxFactory() =>
    throw StateError('ONNX factory must not be built in this test');

AsrTranscriptionService _service(AsrAudioProfile profile) =>
    AsrTranscriptionService(
      audioProfile: profile,
      backend: const AsrIsolateBackend(buildFactory: _unusedOnnxFactory),
    );

void main() {
  test('视频字幕 / 音乐歌词的识别模型资产不随行装 GPU 运行时', () async {
    final ModelAsset mixed = asrModelAssetFor(
      language: AsrLanguage.japanese,
      profile: AsrAudioProfile.mixedAudio,
      serviceFor: _service,
    );
    expect(await mixed.companions(), isEmpty);

    final ModelAsset song = asrModelAssetFor(
      language: AsrLanguage.japanese,
      profile: AsrAudioProfile.song,
      serviceFor: _service,
    );
    expect(song, isA<AsrSongAsset>());
    expect(await song.companions(), isEmpty);
    for (final ModelAsset dependency in song.requires) {
      expect(await dependency.companions(), isEmpty);
    }
  });
}
