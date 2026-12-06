import 'package:fushi_asr_core/asr_core.dart';
import 'package:flutter/foundation.dart' show Listenable, VoidCallback;
import 'package:fushi_engine/model_assets/model_asset_manager.dart';

import 'package:fushi/src/asr_host/asr_host.dart'
    show createAsrTranscriptionService, openAsrModelStoreForPack;
import 'package:fushi/src/asr_host/asr_model_assets.dart';
import 'package:fushi/src/asr_host/gpu_acceleration.dart'
    show gpuRuntimeToDownloadForUi;
import 'package:fushi/src/asr_host/gpu_runtime_pack.dart' show GpuRuntimeStore;
import 'package:fushi/src/model_assets/app_model_assets.dart';

/// 「设置 › 模型」与 `fushi_cli models … asr` 看语音转录模型的**按包视图**：状态、
/// 进度、失败原因、取消都读写全应用唯一的 [ModelAssetManager]（[modelAssets]），
/// 本类不持有任何槽位 / 进度 / 失败记录——转录弹层、视频字幕弹层、自动转录发起的
/// 同一个包的下载在这里同样可见、可取消。
///
/// 本类只补两件按包才有的事：
/// - **按包**：状态 / 下载 / 删除只认这一个包的目录（[openPackStore]）。同一语言
///   可能有好几行（默认包、视频专用的 Parakeet、可选的 Kitsune、自带包），按语言
///   走服务拿到的永远是那种素材当前选中的那个包——别的行会照抄它的状态，下载 /
///   删除也落到它身上。
/// - **按素材问推荐**：只服务某一种素材的包（日语视频的 Parakeet）的变体 / EP
///   推荐问服务它那种素材的服务（[serviceForProfile]），拿有声书那份去问会得到
///   同语言通用包（ReazonSpeech）的推荐——Parakeet 的 fp32 显存门槛不同。
class AsrModelDownloads implements Listenable {
  AsrModelDownloads({
    this.onFinished,
    this.onGpuRuntimeError,
    this.openPackStore = openAsrModelStoreForPack,
    this.gpuRuntimeToDownload = gpuRuntimeToDownloadForUi,
    AsrTranscriptionService Function(AsrAudioProfile profile)?
    serviceForProfile,
    ModelAssetManager? assets,
  }) : assets = assets ?? modelAssets,
       serviceForProfile =
           serviceForProfile ??
           ((AsrAudioProfile profile) =>
               createAsrTranscriptionService(audioProfile: profile));

  /// 本视图发起的下载结束时回调（`error` 非空 = 模型下载失败；取消不回调）。
  final void Function(AsrModelPack pack, {Object? error})? onFinished;

  /// 本视图发起的下载里，模型已下好、随行的 GPU 环境装失败时回调（模型下载照常
  /// 算成功）。
  final void Function(AsrModelPack pack, Object error)? onGpuRuntimeError;

  /// 按包开模型目录（手动接入的本地包认用户自己的文件夹）。
  final Future<AsrModelStore> Function(AsrModelPack pack) openPackStore;

  /// 模型下完该随行装的 GPU 环境；null = 不需要 / 本平台没有。
  final Future<GpuRuntimeStore?> Function() gpuRuntimeToDownload;

  /// 调用方给的服务不服务某个包的素材时，按那种素材现建的服务（按素材缓存）。
  /// 模型目录本身不经服务，走 [openPackStore]。
  final AsrTranscriptionService Function(AsrAudioProfile profile)
  serviceForProfile;

  /// 唯一的安装调度（单飞、进度、失败原因、取消）。
  final ModelAssetManager assets;

  final Map<AsrAudioProfile, AsrTranscriptionService> _profileServices =
      <AsrAudioProfile, AsrTranscriptionService>{};

  @override
  void addListener(VoidCallback listener) => assets.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => assets.removeListener(listener);

  /// 该包的目录是否正在被写（混音那份或歌曲档那份；含取消收尾中）。
  bool isActive(String packId) =>
      assets.isInstalling(asrPackAssetId(packId)) ||
      assets.isInstalling(asrSongAssetId(packId));

  /// 当前进度；未在下载时为 null。
  ModelAssetProgress? progressOf(String packId) =>
      assets.progressOf(asrPackAssetId(packId)) ??
      assets.progressOf(asrSongAssetId(packId));

  /// 最近一次下载失败的原因；没失败过 / 之后重新下载过为 null。
  String? lastErrorOf(String packId) =>
      assets.lastErrorOf(asrPackAssetId(packId));

  /// 最近一次随行装 GPU 环境失败的原因；没失败过 / 重新下载后为 null。
  String? lastGpuRuntimeErrorOf(String packId) =>
      assets.lastCompanionErrorOf(asrPackAssetId(packId));

  /// [pack] 的变体 / EP 推荐该问哪份服务：[service] 服务这个包的素材就用它，否则
  /// 用 [serviceForProfile] 按包的素材建的那份。
  AsrTranscriptionService serviceFor(
    AsrTranscriptionService service,
    AsrModelPack pack,
  ) {
    if (pack.servesProfile(service.audioProfile)) return service;
    final AsrAudioProfile profile = pack.audioProfiles.first;
    return _profileServices.putIfAbsent(
      profile,
      () => serviceForProfile(profile),
    );
  }

  /// [pack] 的下载计划：变体**推荐**与 EP 探测按「语言 + 这个包服务的素材」取
  /// （与转录弹层同一个 `plan(auto)`），实际变体与模型状态换成**这个包自己目录**
  /// 的：在这个目录里按上游同一条 [planAsrEncoderVariant] 挑已在盘的可用变体，
  /// 没有时才是推荐的那个（= 要下载的）。「已下载」因此看任一可用变体，不随显存
  /// 预算翻转（BUG-4128）。设置页每一行与 CLI 都走这里。
  Future<AsrTranscribePlan> planFor(
    AsrTranscriptionService service,
    AsrModelPack pack,
  ) async {
    const AsrAccelerationPreference preference = AsrAccelerationPreference.auto;
    final AsrTranscribePlan byLanguage = await serviceFor(
      service,
      pack,
    ).plan(language: pack.language, preference: preference);
    final AsrModelStore store = await openPackStore(pack);
    final AsrEncoderVariant variant = planAsrEncoderVariant(
      recommended: byLanguage.recommendedVariant,
      preference: preference,
      isReady: store.isReady,
    );
    return AsrTranscribePlan(
      language: byLanguage.language,
      variant: variant,
      recommendedVariant: byLanguage.recommendedVariant,
      expectedProvider: variant == byLanguage.variant
          ? byLanguage.expectedProvider
          : selectAsrEncoderProviders(
              platform: currentAsrPlatform(),
              available: byLanguage.availableProviders,
              preference: preference,
              variant: variant,
            ).first,
      modelStatus: await store.status(variant),
      probeError: byLanguage.probeError,
      availableProviders: byLanguage.availableProviders,
    );
  }

  /// 在后台装 [plan]（[planFor] 的结果）选中的变体到 [pack] 自己的目录，模型真的
  /// 下了东西时随行装 GPU 环境。
  ///
  /// 同一个包已在下载时返回 false，不另起第二个写者。
  bool start(AsrModelPack pack, {required AsrTranscribePlan plan}) =>
      assets.start(
        AsrPackAsset.forStore(
          pack,
          variant: plan.variant,
          openStore: openPackStore,
          gpuRuntime: gpuRuntimeToDownload,
        ),
        onFinished: (ModelAssetOutcome outcome) {
          final Object? gpuError = outcome.companionError;
          if (gpuError != null) onGpuRuntimeError?.call(pack, gpuError);
          onFinished?.call(pack, error: outcome.error);
        },
      );

  /// 取消该包目录上的下载（同包的歌曲档那份——识别文件 + 人声分离模型，同一个
  /// 包目录——一并停）。已落盘的 `.part` 留着，下次「下载」由下载器 Range 续上。
  Future<void> cancel(String packId) async {
    await assets.cancel(asrSongAssetId(packId));
    await assets.cancel(asrPackAssetId(packId));
  }
}
