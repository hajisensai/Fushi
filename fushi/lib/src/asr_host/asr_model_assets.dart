/// 语音识别模型在 [ModelAssetManager] 上的 provider：就绪判据与安装都包上游
/// `fushi_asr_core` 的 pack / store / 服务——本仓不另写一份文件清单（清单、sha、
/// 下载器、变体选择 [planAsrEncoderVariant] 都在上游）。
///
/// - [AsrPackAsset]：一个识别模型包的一个编码器变体。两种取法：按服务（转录弹层 /
///   自动转录 / 视频字幕：服务按语言 + 素材选包）或按包目录（设置页 / CLI：一行
///   一个包，可能不是该语言当前选中的那个）。Windows 上模型真的下了东西时，随行
///   装这台显卡对应的 GPU 运行时（[GpuRuntimeAsset]）。
/// - [AsrSongAsset]：音乐库歌词的 `song` 档 = 混音那个包的识别文件 + 人声分离模型。
///   识别文件只由混音那份写（硬依赖），本份只按混音包**在盘的**变体补分离模型
///   （BUG-5292：不能按歌曲档此刻的推荐变体重下整套识别权重）。
library;

import 'dart:async';

import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:fushi_engine/utils/net/download_failure.dart';

import 'package:fushi/src/asr_host/asr_host.dart'
    show createAsrTranscriptionService, openAsrModelStoreForPack;
import 'package:fushi/src/asr_host/gpu_acceleration.dart'
    show GpuRuntimeAsset, gpuRuntimeToDownloadForUi;
import 'package:fushi/src/asr_host/gpu_runtime_pack.dart' show GpuRuntimeStore;
import 'package:meta/meta.dart' show visibleForOverriding;

/// 识别模型包的单飞键：一个包一份目录（同包不同变体共享 `vocab` 等文件，也不能
/// 并发写）。
String asrPackAssetId(String packId) => 'asr:$packId';

/// 歌曲档那份的单飞键：与混音同一个包 id，另加后缀——挂到混音那份上会在缺分离
/// 模型时就宣告「装完」。设置页按包取消时据此一并停掉。
String asrSongAssetId(String packId) => '${asrPackAssetId(packId)}+vocals';

/// 某语言某素材当前选中的那个包的资产 id（与服务落盘的目录一致）。
String asrAssetIdFor(AsrLanguage language, AsrAudioProfile profile) {
  final String packId = asrModelPackFor(language, profile: profile).id;
  return profile.separatesVocals
      ? asrSongAssetId(packId)
      : asrPackAssetId(packId);
}

/// 不随行装 GPU 运行时（[AsrPackAsset.forService] 的缺省）。
Future<GpuRuntimeStore?> _noGpuRuntime() async => null;

ModelAssetItemProgress _item(ModelDownloadEvent e) =>
    ModelAssetItemProgress(item: e.fileName, receivedBytes: e.receivedBytes);

ModelAssetReadiness _readiness(AsrModelStatus status) => ModelAssetReadiness(
  ready: status.ready,
  // 上游下载器对已在盘的文件也报一次满额，所以总量取整套文件。
  totalBytes: status.totalBytes,
  obtainedBytes: status.obtainedBytes,
);

/// 一个识别模型包（一个变体）。见文件头。
class AsrPackAsset extends ModelAsset {
  /// 按服务：[service] 按语言 + 它的素材选包。[variant] 给定时装这个变体（调用方
  /// 按自己的加速偏好 plan 出来的）；null 时每次按 [preference] 现 plan。
  ///
  /// [gpuRuntime] 缺省**不**随行装 GPU 运行时：只有用户在转录弹层里点的下载
  /// 传 `gpuRuntimeToDownloadForUi`（收编前就只有它这样做）；视频字幕 / 音乐歌词 /
  /// 有声书自动转录只装识别模型，不在后台顺带下几百 MB 的 GPU 运行时。
  AsrPackAsset.forService(
    AsrTranscriptionService service, {
    required AsrLanguage language,
    AsrEncoderVariant? variant,
    AsrAccelerationPreference preference = AsrAccelerationPreference.auto,
    Future<GpuRuntimeStore?> Function() gpuRuntime = _noGpuRuntime,
  }) : this._(
         packId: asrModelPackFor(language, profile: service.audioProfile).id,
         status: () async {
           // 就绪判据就是转录会用的那份 plan：plan 在已在盘的可用变体里挑，
           // 「已就绪」因此不随显存预算翻转（BUG-4128）。
           final AsrTranscribePlan plan = await service.plan(
             language: language,
             preference: preference,
           );
           return plan.modelStatus;
         },
         download: () async* {
           final AsrEncoderVariant v =
               variant ??
               (await service.plan(
                 language: language,
                 preference: preference,
               )).variant;
           yield* service.downloadModel(language: language, variant: v);
         },
         files: () async =>
             asrModelPackFor(language, profile: service.audioProfile).filesFor(
               variant ??
                   (await service.plan(
                     language: language,
                     preference: preference,
                   )).variant,
             ),
         gpuRuntime: gpuRuntime,
       );

  /// 按包目录：设置页 / CLI 一行一个包（[variant] 由 `AsrModelDownloads.planFor`
  /// 在这个目录里挑出）。
  AsrPackAsset.forStore(
    AsrModelPack pack, {
    required AsrEncoderVariant variant,
    Future<AsrModelStore> Function(AsrModelPack pack) openStore =
        openAsrModelStoreForPack,
    Future<GpuRuntimeStore?> Function() gpuRuntime = gpuRuntimeToDownloadForUi,
  }) : this._(
         packId: pack.id,
         status: () async => (await openStore(pack)).status(variant),
         download: () async* {
           yield* (await openStore(pack)).download(variant);
         },
         files: () async => pack.filesFor(variant),
         gpuRuntime: gpuRuntime,
       );

  AsrPackAsset._({
    required this.packId,
    required Future<AsrModelStatus> Function() status,
    required Stream<ModelDownloadEvent> Function() download,
    required Future<List<AsrModelFile>> Function() files,
    required Future<GpuRuntimeStore?> Function() gpuRuntime,
  }) : _status = status,
       _download = download,
       _files = files,
       _gpuRuntime = gpuRuntime;

  final String packId;
  final Future<AsrModelStatus> Function() _status;
  final Stream<ModelDownloadEvent> Function() _download;

  /// 这一轮要下的整套文件（按下载顺序）：失败时据此认出是哪个文件、哪些候选主机。
  final Future<List<AsrModelFile>> Function() _files;
  final Future<GpuRuntimeStore?> Function() _gpuRuntime;

  @override
  String get id => asrPackAssetId(packId);

  @override
  Future<ModelAssetReadiness> readiness() async => _readiness(await _status());

  @override
  @visibleForOverriding
  Stream<ModelAssetItemProgress> install() {
    // 上游下载器对每个文件（含已在盘的）完成时报一次满额事件，所以「第一个还没报
    // 过满额的文件」就是失败时正在取的那个。
    //
    // 不能写成 async* + await for：async* 的取消只在下一个 yield 处生效，上游卡在
    // 连接 / 握手里不出事件时，取消订阅会一直挂住（下载取消必须立刻生效）。这里手接
    // 控制器，取消直接转给上游订阅。
    final Set<String> completed = <String>{};
    late final StreamSubscription<ModelDownloadEvent> sub;
    // 上游已经结束时不再取消它：控制器关闭时也会走 onCancel，而结束事件要等 onCancel
    // 返回的 future 完成才发给监听方；对已结束的 async* 订阅取消会让结束事件迟到。
    bool upstreamDone = false;
    final StreamController<ModelAssetItemProgress> out =
        StreamController<ModelAssetItemProgress>(
          onPause: () => sub.pause(),
          onResume: () => sub.resume(),
          onCancel: () => upstreamDone ? null : sub.cancel(),
        );
    out.onListen = () {
      sub = _download().listen(
        (ModelDownloadEvent e) {
          if (e.done) return;
          if (e.totalBytes > 0 && e.receivedBytes >= e.totalBytes) {
            completed.add(e.fileName);
          }
          out.add(_item(e));
        },
        onError: (Object error, StackTrace stackTrace) async {
          // BUG-5995：握手 / 连接异常的文本不含地址；一个包的文件来自不同主机
          // （huggingface.co / github.com / 镜像），要在这里写明是哪个文件、试过哪些源。
          // 标注是异步的：先挂起上游，错误带着标注发完再放行结束事件。
          sub.pause();
          await _tagFailingFile(error, completed);
          if (!out.isClosed) out.addError(error, stackTrace);
          sub.resume();
        },
        onDone: () {
          upstreamDone = true;
          out.close();
        },
      );
    };
    return out.stream;
  }

  Future<void> _tagFailingFile(Object error, Set<String> completed) async {
    try {
      for (final AsrModelFile file in await _files()) {
        if (completed.contains(file.fileName)) continue;
        tagDownloadFailure(
          error,
          DownloadFailureOrigin.fromUrls(
            asrModelUrlCandidates(file),
            fileName: file.fileName,
          ),
        );
        return;
      }
    } on Object {
      // 标注是诊断增强：取不到文件清单时保持原异常，不盖住真正的失败原因。
    }
  }

  /// 模型下完顺带装这台机器显卡对应的 GPU 运行时（Windows；已装 / 显卡不行 /
  /// 偏好关时没有）。它失败不算模型失败——模型照样能按 CPU 转录。
  @override
  Future<List<ModelAsset>> companions() async {
    final GpuRuntimeStore? gpu = await _gpuRuntime();
    return gpu == null
        ? const <ModelAsset>[]
        : <ModelAsset>[GpuRuntimeAsset(gpu)];
  }
}

/// 歌曲档：混音包识别文件（硬依赖 [mixed]）+ 人声分离模型。见文件头。
class AsrSongAsset extends ModelAsset {
  AsrSongAsset({
    required this.service,
    required this.mixedService,
    required this.language,
    required this.mixed,
  });

  /// 歌曲档（`song` 素材）的服务。
  final AsrTranscriptionService service;

  /// 混音（`mixedAudio`）的服务：决定识别文件用哪个变体。
  final AsrTranscriptionService mixedService;
  final AsrLanguage language;
  final ModelAsset mixed;

  static const AsrAccelerationPreference _auto = AsrAccelerationPreference.auto;

  @override
  String get id => asrSongAssetId(
    asrModelPackFor(language, profile: service.audioProfile).id,
  );

  @override
  List<ModelAsset> get requires => <ModelAsset>[mixed];

  @override
  Future<ModelAssetReadiness> readiness() async {
    final AsrTranscribePlan song = await service.plan(
      language: language,
      preference: _auto,
    );
    final AsrTranscribePlan mix = await mixedService.plan(
      language: language,
      preference: _auto,
    );
    // 本份只写分离模型：总量 / 已收只算歌曲档比混音多出来的那部分（识别文件的
    // 字节归混音那份报）。
    int extra(int a, int b) => a - b < 0 ? 0 : a - b;
    return ModelAssetReadiness(
      ready: song.modelReady,
      totalBytes: extra(song.totalModelBytes, mix.totalModelBytes),
      obtainedBytes: extra(song.obtainedModelBytes, mix.obtainedModelBytes),
    );
  }

  @override
  @visibleForOverriding
  Stream<ModelAssetItemProgress> install() async* {
    final AsrTranscribePlan mix = await mixedService.plan(
      language: language,
      preference: _auto,
    );
    if (!mix.modelReady) {
      throw StateError(
        'mixed-audio ASR model for ${language.tag} is not ready',
      );
    }
    // 按混音包在盘的识别变体下：那时下载器只剩分离模型要写。
    yield* service
        .downloadModel(language: language, variant: mix.variant)
        .where((ModelDownloadEvent e) => !e.done)
        .map(_item);
  }
}

/// [language] 在 [profile] 素材下要装的那份资产（歌曲档是 [AsrSongAsset]，其余是
/// 按服务取的 [AsrPackAsset]）。[serviceFor] 按素材建服务（缺省生产装配）。
///
/// 视频字幕 / 音乐歌词的入口：**只装识别模型，不随行装 GPU 运行时**（与收编前
/// 这两条入口的行为一致；GPU 运行时由转录弹层 / 设置页负责）。
ModelAsset asrModelAssetFor({
  required AsrLanguage language,
  required AsrAudioProfile profile,
  AsrTranscriptionService Function(AsrAudioProfile profile)? serviceFor,
}) {
  final AsrTranscriptionService Function(AsrAudioProfile profile) make =
      serviceFor ??
      ((AsrAudioProfile p) => createAsrTranscriptionService(audioProfile: p));
  if (!profile.separatesVocals) {
    return AsrPackAsset.forService(make(profile), language: language);
  }
  final AsrTranscriptionService mixedService = make(AsrAudioProfile.mixedAudio);
  return AsrSongAsset(
    service: make(profile),
    mixedService: mixedService,
    language: language,
    mixed: AsrPackAsset.forService(mixedService, language: language),
  );
}
