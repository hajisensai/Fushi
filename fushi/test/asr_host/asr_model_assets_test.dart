// PR #4731 复审：视频字幕 / 音乐歌词 / 有声书自动转录装识别模型，收编进
// ModelAssetManager 后不能顺带装 GPU 运行时（收编前这几条入口只下识别模型；
// CUDA 档的运行时可达上 GB）。只有转录弹层显式传 gpuRuntimeToDownloadForUi。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi/src/asr_host/asr_model_assets.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:fushi_engine/utils/net/download_failure.dart';

OnnxSessionFactory _unusedOnnxFactory() =>
    throw StateError('ONNX factory must not be built in this test');

AsrTranscriptionService _service(AsrAudioProfile profile) =>
    AsrTranscriptionService(
      audioProfile: profile,
      backend: const AsrIsolateBackend(buildFactory: _unusedOnnxFactory),
    );

/// 第一个文件下完、第二个文件握手失败的假仓库（握手异常文本不含地址）。
class _HandshakeFailStore extends AsrModelStore {
  _HandshakeFailStore(AsrModelPack pack) : super(Directory.systemTemp, pack);

  @override
  Stream<ModelDownloadEvent> download(
    AsrEncoderVariant variant, {
    ModelFileDownloader? downloader,
  }) async* {
    final AsrModelFile first = pack.filesFor(variant).first;
    yield ModelDownloadEvent(
      fileName: first.fileName,
      receivedBytes: 10,
      totalBytes: 10,
    );
    throw const HandshakeException('Handshake error in client');
  }
}

void main() {
  test('BUG-5995：下载失败时异常标注「正在取的那个文件」的候选主机', () async {
    final AsrModelPack pack = asrModelPackFor(AsrLanguage.japanese);
    const AsrEncoderVariant variant = AsrEncoderVariant.fp32;
    final List<AsrModelFile> files = pack.filesFor(variant);
    expect(files.length, greaterThan(1));
    final ModelAsset asset = AsrPackAsset.forStore(
      pack,
      variant: variant,
      openStore: (AsrModelPack p) async => _HandshakeFailStore(p),
      gpuRuntime: () async => null,
    );
    // 经管理器装（install 只由管理器调用，@visibleForOverriding）：失败以原错误结束。
    final ModelAssetManager manager = ModelAssetManager();
    addTearDown(manager.dispose);
    Object? caught;
    try {
      await manager.ensure(asset).drain<void>();
    } on Object catch (e) {
      caught = e;
    }
    expect(caught, isA<HandshakeException>());
    final DownloadFailureOrigin? origin = downloadFailureOriginOf(caught!);
    expect(origin, isNotNull);
    expect(origin!.fileName, files[1].fileName);
    expect(origin.hosts, contains(Uri.parse(files[1].url).host));
    expect(describeDownloadFailure(caught), contains(files[1].fileName));
  });

  test('按服务取的识别模型资产缺省不随行装 GPU 运行时（自动转录走这条）', () async {
    final ModelAsset asset = AsrPackAsset.forService(
      _service(AsrAudioProfile.cleanSpeech),
      language: AsrLanguage.japanese,
    );
    expect(await asset.companions(), isEmpty);
  });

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
