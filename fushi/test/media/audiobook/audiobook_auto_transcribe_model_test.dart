// 自动转录的「装模型」一步（PR #4731 复审）：同一个包正被别处（设置页按 auto
// 偏好）以另一个变体在装时，自动转录挂上去等它写完；装完要按盘上此刻的状态
// 重新 plan，start 用新 plan 的变体，不沿用下载前那份 plan 的变体。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi/src/asr_host/asr_model_assets.dart' show asrPackAssetId;
import 'package:fushi/src/media/audiobook/audiobook_auto_transcribe.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';

OnnxSessionFactory _unusedOnnxFactory() =>
    throw StateError('ONNX factory must not be built in this test');

/// [installed] 之前计划是「int8 未就绪」；之后是「fp32 已就绪」（设置页装的那份）。
class _Service extends AsrTranscriptionService {
  _Service()
    : super(
        audioProfile: AsrAudioProfile.cleanSpeech,
        backend: const AsrIsolateBackend(buildFactory: _unusedOnnxFactory),
      );

  bool installed = false;
  int downloads = 0;
  AsrEncoderVariant? startedWith;

  @override
  Future<String?> finishedSrtPath(
    List<String> audioPaths,
    AsrLanguage language, {
    List<AsrSegmentSpan>? segments,
  }) async => null;

  @override
  Future<AsrTranscribePlan> plan({
    required AsrLanguage language,
    required AsrAccelerationPreference preference,
  }) async => AsrTranscribePlan(
    language: language,
    variant: installed ? AsrEncoderVariant.fp32 : AsrEncoderVariant.int8,
    expectedProvider: OnnxExecutionProvider.cpu,
    modelStatus: AsrModelStatus(
      ready: installed,
      diskBytes: installed ? 100 : 0,
      totalBytes: 100,
      obtainedBytes: installed ? 100 : 0,
    ),
  );

  @override
  Stream<ModelDownloadEvent> downloadModel({
    required AsrLanguage language,
    required AsrEncoderVariant variant,
  }) {
    downloads++;
    return const Stream<ModelDownloadEvent>.empty();
  }

  @override
  Future<AsrRunningTranscription> start({
    required List<String> audioPaths,
    required AsrLanguage language,
    required AsrEncoderVariant variant,
    required AsrAccelerationPreference preference,
    List<AsrSegmentSpan>? segments,
  }) async {
    startedWith = variant;
    throw const _Stop();
  }
}

class _Stop implements Exception {
  const _Stop();
}

/// 设置页那一份：同一个单飞键，另一个资产对象，安装由测试放行。
class _SettingsInstall extends ModelAsset {
  _SettingsInstall(this.id, this.service);

  @override
  final String id;
  final _Service service;
  final StreamController<ModelAssetItemProgress> source =
      StreamController<ModelAssetItemProgress>();

  @override
  Future<ModelAssetReadiness> readiness() async =>
      ModelAssetReadiness(ready: service.installed, totalBytes: 100);

  @override
  Stream<ModelAssetItemProgress> install() => source.stream;

  Future<void> finish() async {
    service.installed = true;
    await source.close();
  }
}

void main() {
  test('挂到设置页正在装的另一个变体上：装完重新 plan，按新变体开跑、不另下', () async {
    final ModelAssetManager assets = ModelAssetManager();
    final _Service service = _Service();
    final String id = asrPackAssetId(
      asrModelPackFor(
        AsrLanguage.japanese,
        profile: AsrAudioProfile.cleanSpeech,
      ).id,
    );
    final _SettingsInstall settings = _SettingsInstall(id, service);
    unawaited(assets.ensure(settings).drain<void>());
    await pumpEventQueue();

    final AppAudiobookTranscriber transcriber = AppAudiobookTranscriber(
      serviceFactory: () => service,
      preferredLanguageTag: () => 'ja',
      assets: assets,
    );
    final Future<String> run = transcriber.transcribe(
      AudiobookTranscribeJob(
        id: 'job',
        title: 'book',
        audioPaths: const <String>['/nonexistent/book.m4b'],
        createdAt: 0,
        updatedAt: 0,
      ),
      onProgress: (AudiobookTranscribeJobPhase _, double? _) {},
      cancel: AudiobookTranscribeCancelToken(),
    );
    await pumpEventQueue();
    expect(service.startedWith, isNull, reason: '还在等设置页那份写完');
    await settings.finish();

    await expectLater(run, throwsA(isA<_Stop>()));
    expect(service.startedWith, AsrEncoderVariant.fp32);
    expect(service.downloads, 0, reason: '盘上已有可用变体，不另起写者');
  });
}
