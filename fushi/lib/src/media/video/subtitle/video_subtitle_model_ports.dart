/// 生成字幕要用的两类本机模型在 app 层的接缝：
///
/// - [VideoSubtitleAsrModelPort]：视频用的识别模型（`mixedAudio` 包；日语 Parakeet、
///   普通话 X-ASR zipformer，按 [VideoSubtitleLanguage] 选）；音乐库歌词用 `song`
///   （同一个包 + 人声分离模型）；
/// - [VideoSubtitleMossPort]：MOSS（audio.cpp 运行库 + MOSS-Transcribe-Diarize 权重）。
///
/// 视频页面板、设置页与桌面 CLI 都经它们读状态 / 触发下载；安装一律交给全应用唯一的
/// `modelAssets`（单飞、依赖顺序、复核、进度归并都在那边），资产的就绪判据与安装
/// 转调 `asr_host.dart` 的装配（[createAsrTranscriptionService] / [appMossProvisionStatus] /
/// [appEnsureMossProvisioned]）——下载器、缓存目录、固定版本与哈希都在那边，本文件
/// 不重复任何一项。测试注入 fake。
library;

import 'package:fushi_asr_core/asr_core.dart'
    show
        AsrAccelerationPreference,
        AsrAudioProfile,
        AsrTranscribePlan,
        AsrTranscriptionService,
        ModelDownloadEvent;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart'
    show MossBackendPreference;
import 'package:fushi_engine/model_assets/model_asset_manager.dart';

import 'package:fushi/src/asr_host/asr_host.dart'
    show
        createAsrTranscriptionService,
        MossProvisionStatus,
        MossUnavailableCode,
        appDeleteMossProvisioned,
        appEnsureMossProvisioned,
        appMossProvisionedDiskBytes,
        appMossProvisionStatus;
import 'package:fushi/src/asr_host/asr_model_assets.dart'
    show asrAssetIdFor, asrModelAssetFor;
import 'package:fushi/src/model_assets/app_model_assets.dart';
import 'package:meta/meta.dart' show visibleForOverriding;

/// 生成字幕用的识别模型（按 [VideoSubtitleLanguage] 与素材）：是否已下载 + 下载。
///
/// `audioProfile` 只收 `mixedAudio`（视频）与 `song`（音乐库歌词：混音那个包 + 人声
/// 分离模型）。
abstract interface class VideoSubtitleAsrModelPort {
  Future<bool> isReady({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  });

  /// 下载缺失的模型文件；流结束 = 已就绪（装完已复核）。失败以异常结束流，被别处
  /// 取消以 [ModelAssetCancelled] 结束。
  ///
  /// 下载归全应用 `modelAssets`，不归调用页面：取消订阅（关弹层）不停下载；已在
  /// 下载时再调只是挂上去看进度，不另起第二个写者。
  Stream<ModelAssetProgress> download({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  });

  /// 接回进行中的下载（别处 / 之前那次弹层发起的）；没在下载时为 null。
  Stream<ModelAssetProgress>? resumeDownload({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  });
}

/// 生产实现：与视频页「语音转写」同一套转录服务装配。
class AppVideoSubtitleAsrModelPort implements VideoSubtitleAsrModelPort {
  const AppVideoSubtitleAsrModelPort({this.assets});

  /// 安装调度；null = 全应用的 `modelAssets`。
  final ModelAssetManager? assets;

  ModelAssetManager get _assets => assets ?? modelAssets;

  @override
  Future<bool> isReady({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  }) async {
    final AsrTranscriptionService service = createAsrTranscriptionService(
      audioProfile: audioProfile,
    );
    final AsrTranscribePlan plan = await service.plan(
      language: language.asrLanguage,
      preference: AsrAccelerationPreference.auto,
    );
    return plan.modelReady;
  }

  @override
  Stream<ModelAssetProgress> download({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  }) => _assets.ensure(
    asrModelAssetFor(language: language.asrLanguage, profile: audioProfile),
  );

  /// 歌曲档在下时接回它（它的进度含它等着的混音那份）；否则接回混音那份。
  @override
  Stream<ModelAssetProgress>? resumeDownload({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  }) =>
      (audioProfile.separatesVocals
          ? _assets.attach(asrAssetIdFor(language.asrLanguage, audioProfile))
          : null) ??
      _assets.attach(
        asrAssetIdFor(language.asrLanguage, AsrAudioProfile.mixedAudio),
      );
}

/// MOSS 用不上的原因：分类（UI 出文案）+ 排查原文。
class VideoSubtitleMossProblem {
  const VideoSubtitleMossProblem({this.code, required this.reason});

  final MossUnavailableCode? code;
  final String reason;
}

/// MOSS 在本机的就绪状态（UI 用的最小形状）。
class VideoSubtitleMossState {
  const VideoSubtitleMossState({
    required this.ready,
    this.totalBytes = 0,
    this.obtainedBytes = 0,
    this.unavailableReason,
    this.unavailableCode,
  });

  /// 运行库与权重都已就位。
  final bool ready;

  /// 全部要下载的字节数（0 = 未知）。
  final int totalBytes;

  /// 已经在盘上的字节数。
  final int obtainedBytes;

  /// 本机根本用不了 MOSS 时的原因（平台 / 后端没有可用构建）；null = 可以下载。
  final String? unavailableReason;
  final MossUnavailableCode? unavailableCode;

  int get remainingBytes {
    final int left = totalBytes - obtainedBytes;
    return left < 0 ? 0 : left;
  }
}

/// MOSS 状态与下载的接缝。
abstract interface class VideoSubtitleMossPort {
  Future<VideoSubtitleMossState> status(MossBackendPreference backend);

  /// 下载缺失的运行库与权重；流结束 = 已就绪。失败以异常结束流。
  ///
  /// 与 [VideoSubtitleAsrModelPort.download] 同一套单飞语义：取消订阅不停下载，
  /// 已在下载时只是挂上去。
  Stream<ModelAssetProgress> ensure(MossBackendPreference backend);

  /// 接回进行中的 MOSS 下载；没在下载时为 null。
  Stream<ModelAssetProgress>? resumeEnsure();

  /// 在后台起一次下载（订阅归全应用登记表，不归调用方；控制通道用）。已在下载时
  /// 返回 false，不另起。
  bool start(MossBackendPreference backend);

  /// 进行中那次下载的进度快照；没在下载时为 null。
  ModelAssetProgress? progress();

  /// 最近一次下载失败的原因；没失败过为 null。
  String? lastError();

  /// 本机已落盘的全部 MOSS 文件（所有后端的运行库 + 权重）占的字节。
  Future<int> diskBytes();

  /// 删除本机全部 MOSS 运行库与权重，返回释放的字节数。
  Future<int> delete();
}

/// MOSS（[backend] 偏好的运行库 + 权重）在 [ModelAssetManager] 上的 provider：
/// 就绪判据是 [appMossProvisionStatus]，安装是 [appEnsureMossProvisioned]（它以流
/// 结束为准：字节下完后还有 sha256 校验、解压、写就绪标记）。各后端共用同一份
/// 权重，所以单飞键不分后端。
class MossModelAsset extends ModelAsset {
  MossModelAsset(this.backend);

  final MossBackendPreference backend;

  /// 单飞键。
  static const String assetId = 'moss';

  @override
  String get id => assetId;

  @override
  Future<ModelAssetReadiness> readiness() async {
    final MossProvisionStatus s = await appMossProvisionStatus(backend);
    // 安装对已就绪的部分一个事件都不发：总量只算还缺的。
    final int left = s.totalBytes - s.obtainedBytes;
    return ModelAssetReadiness(ready: s.ready, totalBytes: left < 0 ? 0 : left);
  }

  @override
  @visibleForOverriding
  Stream<ModelAssetItemProgress> install() => appEnsureMossProvisioned(backend)
      .where((ModelDownloadEvent e) => !e.done)
      .map(
        (ModelDownloadEvent e) => ModelAssetItemProgress(
          item: e.fileName,
          receivedBytes: e.receivedBytes,
        ),
      );
}

/// 生产实现：转调 `asr_host.dart` 的 MOSS 装配。
class AppVideoSubtitleMossPort implements VideoSubtitleMossPort {
  const AppVideoSubtitleMossPort({this.assets});

  /// 安装调度；null = 全应用的 `modelAssets`。
  final ModelAssetManager? assets;

  ModelAssetManager get _assets => assets ?? modelAssets;

  @override
  Future<VideoSubtitleMossState> status(MossBackendPreference backend) async {
    final MossProvisionStatus s = await appMossProvisionStatus(backend);
    return VideoSubtitleMossState(
      ready: s.ready,
      totalBytes: s.totalBytes,
      obtainedBytes: s.obtainedBytes,
      // 判定本机用不了（平台 / 显卡 / 该后端没有构建）时没有可下载的东西；缺运行库 /
      // 缺权重不算「用不了」，给下载。
      unavailableReason: s.supported
          ? null
          : (s.decision.reason ?? s.decision.code?.name ?? 'unsupported'),
      unavailableCode: s.supported ? null : s.decision.code,
    );
  }

  @override
  Stream<ModelAssetProgress> ensure(MossBackendPreference backend) =>
      _assets.ensure(MossModelAsset(backend));

  @override
  Stream<ModelAssetProgress>? resumeEnsure() =>
      _assets.attach(MossModelAsset.assetId);

  @override
  bool start(MossBackendPreference backend) =>
      _assets.start(MossModelAsset(backend));

  @override
  ModelAssetProgress? progress() => _assets.progressOf(MossModelAsset.assetId);

  @override
  String? lastError() => _assets.lastErrorOf(MossModelAsset.assetId);

  @override
  Future<int> diskBytes() => appMossProvisionedDiskBytes();

  @override
  Future<int> delete() => appDeleteMossProvisioned();
}
