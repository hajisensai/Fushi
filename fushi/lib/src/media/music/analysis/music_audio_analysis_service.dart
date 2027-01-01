/// 整首离线音频分析的编排（全屏歌词动画的音频信号；设计见 docs/specs/2026-11-22-music-lyric-visualizer.md
/// 「补齐」轨道 A2）。
///
/// 分工（「Rust 胖核心、Flutter 薄 UI」）：
/// - **解码**走统一 FFmpeg 后端（[resolveFfmpegBackend]），把音轨解成 s16le 临时 raw 文件（跑分离时 44.1 kHz 立体声，
///   否则 22.05 kHz 单声道）；
/// - **分析**在 native/fushi_compute 的 `ffc_mana_*` 引擎（Rust 工作线程）：DSP 总跑，Beat This! / htdemucs
///   模型下载了才跑，每一步写一次完整的 `.fma` 结果并发事件；
/// - **这里**只排队（正在播的那首插队、队列预取在后）、管缓存文件名、把事件折成每首一个
///   [ValueListenable]（[MusicAudioAnalysisSnapshot]），结果整份读成 [MusicAudioAnalysis]（TypedData 视图）。
///
/// 一次只有一首在引擎里（解码出的临时 PCM 不堆积）；加急请求会把正在跑的预取任务取消、排回队尾
/// （引擎已写出的阶段性结果留着，下次只补缺的那一步）。
///
/// 使用者有两个：全屏歌词动画（要全部）与智能衔接（只要节拍与响度，[MusicAnalysisDepth.rhythm]）。
///
/// 不接宿主 / 页面：调用方（歌词动画宿主）拿 [analyze] 的 listenable，把 `snapshot.audio` 交给
/// `LyricVisualizerContext.audio`。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:fushi/src/asr_host/gpu_acceleration.dart'
    show
        ComputeOnnxRuntime,
        GpuFallbackReason,
        claimForNativeEngine,
        resolveComputeOnnxRuntime;
import 'package:fushi/src/asr_host/gpu_runtime_pack.dart' show GpuRuntimeKind;
import 'package:fushi/src/media/music/analysis/music_audio_analysis.dart';
import 'package:fushi/src/media/music/analysis/music_audio_analysis_models.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_asr_core/asr_core.dart' show ModelDownloadEvent;
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/foundation/engine_paths.dart'
    show appScratchDirectory;
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/model_assets/app_model_assets.dart';

/// 要分析的一首。
@immutable
class MusicAudioAnalysisTarget {
  const MusicAudioAnalysisTarget({
    required this.trackUid,
    required this.path,
    this.cueStartMs,
    this.durationMs,
  });

  /// 曲目 uid（曲库内容派生）。
  final String trackUid;

  /// 本地音频文件路径（网络来源的曲目不分析：调用方别交过来，交了判 unsupported）。
  final String path;

  /// CUE 虚拟曲目在整轨里的起点。
  final int? cueStartMs;

  /// CUE 虚拟曲目的长度。
  final int? durationMs;

  /// 同一首的身份（不含文件指纹：指纹要读盘，异步算进缓存文件名）。
  String get identity =>
      '$trackUid|$path|${cueStartMs ?? ''}|${durationMs ?? ''}';

  @override
  bool operator ==(Object other) =>
      other is MusicAudioAnalysisTarget && other.identity == identity;

  @override
  int get hashCode => identity.hashCode;
}

/// 一个使用者要分析到哪一步。
enum MusicAnalysisDepth {
  /// 响度、频段、节拍（Beat This! 装了就用它）；**不**为它跑 htdemucs 分离。歌曲衔接选点用。
  rhythm,

  /// 本机能做的全部（含鼓 / 人声分离）。全屏歌词动画用。
  full,
}

/// 一首的分析状态。
enum MusicAudioAnalysisPhase {
  /// 没请求过 / 被取消了。
  idle,

  /// 排队中。
  queued,

  /// 解码或分析中（[MusicAudioAnalysisSnapshot.audio] 可能已经有前几步的结果）。
  running,

  /// 本机能做的都做完了。
  ready,

  /// 失败（解码失败、文件不在、引擎出错）；[MusicAudioAnalysisSnapshot.audio] 保留已有的结果。
  failed,

  /// 不分析（不是本地文件 / 原生库不可用）。
  unsupported,
}

/// 一首的分析快照。
@immutable
class MusicAudioAnalysisSnapshot {
  const MusicAudioAnalysisSnapshot({
    required this.phase,
    this.audio,
    this.stage,
    this.progress = 0,
    this.error,
  });

  static const MusicAudioAnalysisSnapshot idle = MusicAudioAnalysisSnapshot(
    phase: MusicAudioAnalysisPhase.idle,
  );

  final MusicAudioAnalysisPhase phase;

  /// 目前为止的结果（DSP 那一步做完就有；之后每一步换一个更好的）。
  final MusicAudioAnalysis? audio;

  /// 正在跑的步骤。
  final FfcManaStage? stage;

  /// 这一步的进度（0–1）。
  final double progress;

  final String? error;

  MusicAudioAnalysisSnapshot copyWith({
    MusicAudioAnalysisPhase? phase,
    MusicAudioAnalysis? audio,
    FfcManaStage? stage,
    bool clearStage = false,
    double? progress,
    String? error,
  }) => MusicAudioAnalysisSnapshot(
    phase: phase ?? this.phase,
    audio: audio ?? this.audio,
    stage: clearStage ? null : (stage ?? this.stage),
    progress: progress ?? this.progress,
    error: error,
  );

  @override
  String toString() =>
      'MusicAudioAnalysisSnapshot($phase, stage: $stage, '
      'progress: ${progress.toStringAsFixed(2)}, audio: $audio, error: $error)';
}

/// 模型下载与推理后端状态。
@immutable
class MusicAnalysisModelState {
  const MusicAnalysisModelState({
    required this.installed,
    required this.downloading,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.error,
    this.backend,
    this.backendFallbackReason,
    this.backendDetail,
    this.missingRuntime,
    this.modelWarning,
  });

  /// 本平台要的模型都在。
  final bool installed;
  final bool downloading;
  final int receivedBytes;
  final int totalBytes;
  final String? error;

  /// 模型推理当前使用的后端（CUDA / DirectML / CoreML / CPU）；未探测为 null。
  final FfcUpscaleBackend? backend;

  /// 退回 CPU 时的原因；实际运行在 GPU 上时为 null。
  final GpuFallbackReason? backendFallbackReason;

  /// 补充诊断（驱动版本、GPU 回退异常等）。
  final String? backendDetail;

  /// 缺失或待重启生效的 GPU 运行时种类。
  final GpuRuntimeKind? missingRuntime;

  /// 运行期某个模型步骤失败（GPU 与 CPU 都没跑成）的提示。
  final String? modelWarning;

  MusicAnalysisModelState copyWith({
    bool? installed,
    bool? downloading,
    int? receivedBytes,
    int? totalBytes,
    String? error,
    bool clearError = false,
    FfcUpscaleBackend? backend,
    GpuFallbackReason? backendFallbackReason,
    bool clearBackendFallback = false,
    String? backendDetail,
    GpuRuntimeKind? missingRuntime,
    String? modelWarning,
    bool clearModelWarning = false,
  }) => MusicAnalysisModelState(
    installed: installed ?? this.installed,
    downloading: downloading ?? this.downloading,
    receivedBytes: receivedBytes ?? this.receivedBytes,
    totalBytes: totalBytes ?? this.totalBytes,
    error: clearError ? null : (error ?? this.error),
    backend: backend ?? this.backend,
    backendFallbackReason: clearBackendFallback
        ? null
        : (backendFallbackReason ?? this.backendFallbackReason),
    backendDetail: clearBackendFallback
        ? null
        : (backendDetail ?? this.backendDetail),
    missingRuntime: clearBackendFallback
        ? null
        : (missingRuntime ?? this.missingRuntime),
    modelWarning: clearModelWarning
        ? null
        : (modelWarning ?? this.modelWarning),
  );
}

/// 引擎接口（native 绑定 [FushiComputeMusicAnalysis] 的那几个调用；测试注入假引擎）。返回
/// [NativeCallException] 的调用：null = 成功，否则是带原生原因的失败。
abstract interface class MusicAudioAnalysisEngine {
  Stream<FfcManaEvent> get events;
  int get pipelineVersion;
  NativeCallException? start();
  NativeCallException? configure({
    required String? ortPath,
    required String? beatThisModel,
    required String? htdemucsModel,
    required int threads,
    int backend,
  });
  NativeCallException? submit({
    required int token,
    required String pcmPath,
    required String outPath,
    int flags,
  });
  int cancel(int token);
  String? takeLastError();
}

class _NativeEngine implements MusicAudioAnalysisEngine {
  _NativeEngine(this._b);

  final FushiComputeMusicAnalysis _b;

  @override
  Stream<FfcManaEvent> get events => _b.events;
  @override
  int get pipelineVersion => _b.pipelineVersion;
  @override
  NativeCallException? start() => _b.start();
  @override
  NativeCallException? configure({
    required String? ortPath,
    required String? beatThisModel,
    required String? htdemucsModel,
    required int threads,
    int backend = 0,
  }) => _b.configure(
    ortPath: ortPath,
    beatThisModel: beatThisModel,
    htdemucsModel: htdemucsModel,
    threads: threads,
    backend: backend,
  );
  @override
  NativeCallException? submit({
    required int token,
    required String pcmPath,
    required String outPath,
    int flags = 0,
  }) =>
      _b.submit(token: token, pcmPath: pcmPath, outPath: outPath, flags: flags);
  @override
  int cancel(int token) => _b.cancel(token);
  @override
  String? takeLastError() => _b.takeLastError();
}

/// 把一首解成 44.1 kHz 立体声 s16le raw 文件；`mono22k` = 22.05 kHz 单声道（不跑分离时用，临时文件与内存
/// 都只有四分之一）。失败抛 [MusicAnalysisDecodeException]。
abstract interface class MusicAnalysisPcmDecoder {
  Future<void> decode({
    required String input,
    required String output,
    required bool mono22k,
    int? startMs,
    int? durationMs,
  });
}

/// 解码失败。
final class MusicAnalysisDecodeException implements Exception {
  const MusicAnalysisDecodeException(this.input, this.detail);

  final String input;
  final String detail;

  @override
  String toString() => 'MusicAnalysisDecodeException($input): $detail';
}

/// 分析最长这么多（与 native `pcm::MAX_SECONDS` 一致；更长的只解前面这段）。
const Duration kMusicAnalysisMaxLength = Duration(minutes: 20);

/// 统一 FFmpeg 后端实现。
class FfmpegMusicAnalysisPcmDecoder implements MusicAnalysisPcmDecoder {
  const FfmpegMusicAnalysisPcmDecoder({
    this.timeout = const Duration(minutes: 5),
  });

  final Duration timeout;

  /// 解码参数（纯函数，测试钉死）。
  static List<String> argsFor({
    required String input,
    required String output,
    required bool mono22k,
    int? startMs,
    int? durationMs,
  }) {
    final int maxMs = kMusicAnalysisMaxLength.inMilliseconds;
    final int lengthMs = durationMs != null && durationMs > 0
        ? math.min(durationMs, maxMs)
        : maxMs;
    return <String>[
      '-y',
      '-v',
      'error',
      if (startMs != null && startMs > 0) ...<String>[
        '-ss',
        (startMs / 1000).toStringAsFixed(3),
      ],
      '-i',
      input,
      '-t',
      (lengthMs / 1000).toStringAsFixed(3),
      '-map',
      '0:a:0',
      '-vn',
      '-sn',
      '-dn',
      '-ac',
      mono22k ? '1' : '2',
      '-ar',
      mono22k ? '22050' : '44100',
      '-f',
      's16le',
      output,
    ];
  }

  @override
  Future<void> decode({
    required String input,
    required String output,
    required bool mono22k,
    int? startMs,
    int? durationMs,
  }) async {
    final FfmpegRunResult r = await resolveFfmpegBackend().run(
      argsFor(
        input: input,
        output: output,
        mono22k: mono22k,
        startMs: startMs,
        durationMs: durationMs,
      ),
      timeout,
    );
    if (r.returnCode != 0) {
      throw MusicAnalysisDecodeException(input, r.output.trim());
    }
    if (!File(output).existsSync() || File(output).lengthSync() == 0) {
      throw MusicAnalysisDecodeException(input, 'no audio decoded');
    }
  }
}

/// 缓存里最多留这么多首的结果（一首约 120–150 KB）；超出按修改时间删最旧的。
const int kMusicAnalysisCacheMaxFiles = 600;

/// 纯函数：缓存文件名（目标身份 + 文件指纹 → sha1）。文件改了（大小 / 修改时间变）就是新键。
///
/// 不含算法版本：升了版本的旧结果照样找得到、先拿来用（引擎读得懂旧布局），再由
/// [musicAudioAnalysisComplete] 判不完整、补算——旧缓存不会白扔、也不会堆出多份。
String musicAudioAnalysisCacheName({
  required MusicAudioAnalysisTarget target,
  required int fileSize,
  required int fileModifiedMs,
}) {
  final String key = '${target.identity}|$fileSize|$fileModifiedMs';
  return '${crypto.sha1.convert(utf8.encode(key))}.fma';
}

/// 纯函数：本机做完了没有：[wanted] 是本机可用模型对应的 flags，分离不是半截，且由当前算法版本
/// [pipelineVersion] 写出（旧版本写的照样能用，只是要补算）。
bool musicAudioAnalysisComplete(
  MusicAudioAnalysis a,
  int wanted, {
  required int pipelineVersion,
}) =>
    a.flags & wanted == wanted &&
    !a.stemsPartial &&
    a.pipelineVersion == pipelineVersion;

class _Request {
  _Request(this.target, this.notifier, {required this.urgent});

  final MusicAudioAnalysisTarget target;
  final ValueNotifier<MusicAudioAnalysisSnapshot> notifier;
  bool urgent;
  int? token;
  String? outPath;
  String? pcmPath;
  bool cancelRequested = false;

  /// 这一趟按哪个深度跑（开跑时定）、会不会跑分离。
  MusicAnalysisDepth depth = MusicAnalysisDepth.rhythm;
  bool separates = false;
}

/// 配给引擎的两个模型文件（没装为 null）与跑它们的运行时。
typedef _EngineModels = ({
  String? beatThis,
  String? htdemucs,
  ComputeOnnxRuntime runtime,
});

/// 整首离线音频分析服务（进程级单例 [instance]；测试用构造函数注入）。
class MusicAudioAnalysisService {
  MusicAudioAnalysisService({
    required Future<Directory> Function() cacheDir,
    required Future<Directory> Function() modelsDir,
    required Future<Directory> Function() tempDir,
    required MusicAudioAnalysisEngine Function() engine,
    MusicAnalysisPcmDecoder decoder = const FfmpegMusicAnalysisPcmDecoder(),
    Future<String?> Function()? ortPath,
    Future<int> Function()? backend,
    ComputeOnnxRuntime Function(ComputeOnnxRuntime runtime) claim =
        claimForNativeEngine,
    bool? desktop,
    int? threads,
    Stream<ModelDownloadEvent> Function(
      Directory dir,
      List<MusicAnalysisModelFile> files,
    )?
    download,
    ModelAssetManager? assets,
  }) : _cacheDir = cacheDir,
       _assets = assets ?? modelAssets,
       _modelsDir = modelsDir,
       _tempDir = tempDir,
       _engineFactory = engine,
       _decoder = decoder,
       _ortPath = ortPath ?? _defaultOrtPath,
       // 注入了 ORT 路径（测试 / 无头）而没给后端：不猜 GPU，用 CPU。
       _backend = backend ?? (ortPath == null ? _defaultBackend : _cpuBackend),
       _usesDefaultRuntime = ortPath == null && backend == null,
       _claim = claim,
       _desktop = desktop ?? musicAnalysisIsDesktop,
       _threads = threads ?? math.max(1, Platform.numberOfProcessors ~/ 2),
       _download = download ?? downloadMusicAnalysisModels;

  static MusicAudioAnalysisService? _instance;

  /// 应用里的单例：缓存在 app 缓存根 `music_analysis/`，模型在支持根 `music_analysis_models/<版本>/`。
  static MusicAudioAnalysisService get instance =>
      _instance ??= MusicAudioAnalysisService(
        cacheDir: () async => Directory(
          AppStorageArea.musicAnalysisCache.pathUnder(
            (await AppPaths.appCacheRootDirectory()).path,
          ),
        ),
        modelsDir: () async => Directory(
          p.join(
            AppStorageArea.musicAnalysisModels.pathUnder(
              (await AppPaths.supportRootDirectory()).path,
            ),
            kMusicAnalysisModelsVersion,
          ),
        ),
        tempDir: () async =>
            appScratchDirectory(AppStorageArea.musicAnalysisTemp),
        engine: () => _NativeEngine(FushiComputeMusicAnalysis.instance),
      );

  static Future<String?> _defaultOrtPath() async =>
      (await resolveComputeOnnxRuntime())?.ortPath;

  static Future<int> _cpuBackend() async => 0;

  /// 与漫画超分同一套后端选择（Windows CUDA 插件 / DirectML core、Apple CoreML，其余 CPU）。
  static Future<int> _defaultBackend() async =>
      (await resolveComputeOnnxRuntime())?.gpuBackend?.code ?? 0;

  final Future<Directory> Function() _cacheDir;
  final Future<Directory> Function() _modelsDir;
  final Future<Directory> Function() _tempDir;
  final MusicAudioAnalysisEngine Function() _engineFactory;
  final MusicAnalysisPcmDecoder _decoder;
  final Future<String?> Function() _ortPath;
  final Future<int> Function() _backend;
  final bool _usesDefaultRuntime;
  final ComputeOnnxRuntime Function(ComputeOnnxRuntime runtime) _claim;
  final bool _desktop;
  final int _threads;
  final Stream<ModelDownloadEvent> Function(
    Directory,
    List<MusicAnalysisModelFile>,
  )
  _download;

  /// 模型安装调度（缺省全应用的 `modelAssets`）。
  final ModelAssetManager _assets;

  MusicAudioAnalysisEngine? _engine;
  Future<bool>? _started;
  StreamSubscription<FfcManaEvent>? _sub;

  /// 引擎当前配的模型与运行时（没配模型 / 配置失败为 null）。
  _EngineModels? _configured;

  /// 引擎报过在哪个后端上退回了 CPU、为什么（每进程每模型每执行器只报一次，之后不再试）。
  ({FfcUpscaleBackend backend, String? detail})? _runtimeFallback;

  /// 本机可用模型对应的结果 flags（配置成功后才非 0）。
  int _wantedFlags = 0;

  /// 这份结果按 [depth] 在本机算完了吗（引擎没起来时只看 flags）。
  bool _complete(MusicAudioAnalysis a, MusicAnalysisDepth depth) =>
      musicAudioAnalysisComplete(a, switch (depth) {
        MusicAnalysisDepth.rhythm =>
          _wantedFlags & MusicAudioAnalysisFlags.beatsModel,
        MusicAnalysisDepth.full => _wantedFlags,
      }, pipelineVersion: _engine?.pipelineVersion ?? a.pipelineVersion);

  final Map<String, ValueNotifier<MusicAudioAnalysisSnapshot>> _notifiers =
      <String, ValueNotifier<MusicAudioAnalysisSnapshot>>{};
  final ListQueue<_Request> _pending = ListQueue<_Request>();
  _Request? _active;
  int _nextToken = 1;

  /// 临时 PCM 文件名里的本实例标记。分析引擎是进程级的、活得比 isolate 久：Android 上引擎被销毁、
  /// 进程留着，下次打开的新 isolate 令牌又从 1 数，而旧 isolate 那首还在收尾、做完会删掉它的输入
  /// （`deleteInput`）。只用令牌命名时两边撞成同一个 `mana_1.s16le`，新 isolate 刚解码好的输入会被
  /// 旧任务删掉（BUG-5413）。
  final String _tempTag = DateTime.now().microsecondsSinceEpoch.toRadixString(
    36,
  );
  bool _cacheTrimmed = false;

  final ValueNotifier<MusicAnalysisModelState> _models =
      ValueNotifier<MusicAnalysisModelState>(
        const MusicAnalysisModelState(installed: false, downloading: false),
      );

  /// 模型下载状态（设置页用）。调一次 [refreshModels] 后才准。
  ValueListenable<MusicAnalysisModelState> get models => _models;

  /// 本平台要的模型清单。
  List<MusicAnalysisModelFile> get requiredModels =>
      musicAnalysisModelsFor(desktop: _desktop);

  /// 要的模型一共多大（字节；下载确认框用）。
  int get requiredModelBytes => requiredModels.fold<int>(
    0,
    (int sum, MusicAnalysisModelFile f) => sum + f.expectedBytes,
  );

  // ---------------------------------------------------------------------------
  // 分析
  // ---------------------------------------------------------------------------

  /// 每个使用者（页面 / 播放器等，按对象身份认）此刻还要哪几首（[MusicAudioAnalysisTarget
  /// .identity]）、各要到哪一步。引擎与队列是全应用一份，取消只能按「没有任何使用者还要」判，不能按其中
  /// 一个使用者的名单判（BUG-7030）。
  final Map<Object, Map<String, MusicAnalysisDepth>> _wants =
      Map<Object, Map<String, MusicAnalysisDepth>>.identity();

  /// 所有使用者里要得最深的；没人要为 null。
  MusicAnalysisDepth? _wantedDepth(MusicAudioAnalysisTarget target) {
    MusicAnalysisDepth? deepest;
    for (final Map<String, MusicAnalysisDepth> w in _wants.values) {
      final MusicAnalysisDepth? d = w[target.identity];
      if (d != null && (deepest == null || d.index > deepest.index)) {
        deepest = d;
      }
    }
    return deepest;
  }

  bool _isWanted(MusicAudioAnalysisTarget target) =>
      _wantedDepth(target) != null;

  /// [owner] 要这首的分析：已有完整结果直接 ready；否则排队（[urgent] 插队，正在跑的预取让路）。
  /// 返回这首的快照 listenable（同一首多次调用返回同一个）。不再要时用 [retainOnly]。
  ValueListenable<MusicAudioAnalysisSnapshot> analyze(
    MusicAudioAnalysisTarget target, {
    required Object owner,
    bool urgent = true,
    MusicAnalysisDepth depth = MusicAnalysisDepth.full,
  }) {
    (_wants[owner] ??= <String, MusicAnalysisDepth>{})[target.identity] = depth;
    final ValueNotifier<MusicAudioAnalysisSnapshot> n = _notifierFor(target);
    unawaited(_request(target, n, urgent: urgent, depth: depth));
    return n;
  }

  /// 预取（队列里接下来的几首）：不插队。
  void prefetch(
    Iterable<MusicAudioAnalysisTarget> targets, {
    required Object owner,
  }) {
    for (final MusicAudioAnalysisTarget t in targets) {
      analyze(t, owner: owner, urgent: false);
    }
  }

  /// [owner] 从此只要 [keep] 里的（空 = 什么都不要了，离开时必须调一次）。没有任何使用者还要的
  /// 排队任务拿掉、正在跑的取消；别的使用者还要的不受影响。
  void retainOnly(Object owner, Set<MusicAudioAnalysisTarget> keep) {
    if (keep.isEmpty) {
      _wants.remove(owner);
    } else {
      final Map<String, MusicAnalysisDepth>? had = _wants[owner];
      _wants[owner] = <String, MusicAnalysisDepth>{
        for (final MusicAudioAnalysisTarget t in keep)
          t.identity: had?[t.identity] ?? MusicAnalysisDepth.full,
      };
    }
    _pending.removeWhere((_Request r) {
      if (_isWanted(r.target)) return false;
      _setIdleUnlessDone(r);
      return true;
    });
    final _Request? a = _active;
    if (a == null) return;
    final MusicAnalysisDepth? depth = _wantedDepth(a.target);
    // 没人要了；或者只剩要节拍的、却正在跑分离（几分钟的计算）：停下，后者随即按浅的重排。
    if (depth == null || (a.separates && depth == MusicAnalysisDepth.rhythm)) {
      _cancelActive(a);
    }
  }

  /// [target] 的结果文件路径；文件不在 / 不是普通文件为 null。
  Future<String?> resultPath(MusicAudioAnalysisTarget target) =>
      _outPathFor(target);

  /// 磁盘上已有按 [depth] 算完的结果（不触发分析）。
  Future<bool> hasResult(
    MusicAudioAnalysisTarget target,
    MusicAnalysisDepth depth,
  ) async {
    if (!await _ensureStarted()) return false;
    final String? path = await _outPathFor(target);
    if (path == null) return false;
    final MusicAudioAnalysis? a = await _readResult(path);
    return a != null && _complete(a, depth);
  }

  /// 当前快照（没请求过为 idle）。
  MusicAudioAnalysisSnapshot snapshotOf(MusicAudioAnalysisTarget target) =>
      _notifiers[target.identity]?.value ?? MusicAudioAnalysisSnapshot.idle;

  ValueNotifier<MusicAudioAnalysisSnapshot> _notifierFor(
    MusicAudioAnalysisTarget target,
  ) {
    final ValueNotifier<MusicAudioAnalysisSnapshot>? existing = _notifiers
        .remove(target.identity);
    // 重新插入：Map 的插入序当 LRU 用。
    final ValueNotifier<MusicAudioAnalysisSnapshot> n =
        existing ??
        ValueNotifier<MusicAudioAnalysisSnapshot>(
          MusicAudioAnalysisSnapshot.idle,
        );
    _notifiers[target.identity] = n;
    while (_notifiers.length > 64) {
      final String oldest = _notifiers.keys.first;
      if (_active?.target.identity == oldest ||
          _pending.any((r) => r.target.identity == oldest)) {
        break;
      }
      _notifiers.remove(oldest);
    }
    return n;
  }

  void _setIdleUnlessDone(_Request r) {
    final MusicAudioAnalysisSnapshot s = r.notifier.value;
    if (s.phase == MusicAudioAnalysisPhase.queued ||
        s.phase == MusicAudioAnalysisPhase.running) {
      r.notifier.value = s.copyWith(
        phase: MusicAudioAnalysisPhase.idle,
        clearStage: true,
        progress: 0,
      );
    }
  }

  Future<void> _request(
    MusicAudioAnalysisTarget target,
    ValueNotifier<MusicAudioAnalysisSnapshot> n, {
    required bool urgent,
    required MusicAnalysisDepth depth,
  }) async {
    // 已在排队 / 在跑：只升级优先级（要得更深的由 [_pump] 开跑时看、或这一趟做完后接着补）。
    final _Request? active = _active;
    if (active != null && active.target == target) {
      active.urgent = active.urgent || urgent;
      return;
    }
    for (final _Request r in _pending) {
      if (r.target == target) {
        if (urgent && !r.urgent) {
          r.urgent = true;
          _pending
            ..remove(r)
            ..addFirst(r);
          _preemptForUrgent();
        }
        return;
      }
    }
    if (n.value.phase == MusicAudioAnalysisPhase.unsupported) return;
    if (!await _ensureStarted()) {
      n.value = n.value.copyWith(phase: MusicAudioAnalysisPhase.unsupported);
      return;
    }
    final MusicAudioAnalysis? have = n.value.audio;
    if (n.value.phase == MusicAudioAnalysisPhase.ready &&
        have != null &&
        _complete(have, depth)) {
      return;
    }
    final String? out = await _outPathFor(target);
    if (out == null) {
      n.value = n.value.copyWith(phase: MusicAudioAnalysisPhase.unsupported);
      return;
    }
    final MusicAudioAnalysis? cached = await _readResult(out);
    if (cached != null) {
      final bool complete = _complete(cached, depth);
      n.value = n.value.copyWith(
        phase: complete ? MusicAudioAnalysisPhase.ready : n.value.phase,
        audio: cached,
      );
      if (complete) return;
    }
    // 起引擎 / 读盘期间要它的人都走了：不再排。
    if (!_isWanted(target)) return;
    // 读盘期间可能已被别的调用排上。
    if (_active?.target == target || _pending.any((r) => r.target == target)) {
      return;
    }
    final _Request req = _Request(target, n, urgent: urgent)..outPath = out;
    n.value = n.value.copyWith(phase: MusicAudioAnalysisPhase.queued);
    if (urgent) {
      _pending.addFirst(req);
      _preemptForUrgent();
    } else {
      _pending.addLast(req);
    }
    unawaited(_pump());
  }

  /// 有加急的在排队、而正在跑的不是加急：让正在跑的停下，排回队尾。
  void _preemptForUrgent() {
    final _Request? a = _active;
    if (a == null || a.urgent || _pending.isEmpty || !_pending.first.urgent) {
      return;
    }
    _cancelActive(a);
  }

  void _cancelActive(_Request a) {
    a.cancelRequested = true;
    final int? token = a.token;
    if (token != null) _engine?.cancel(token);
    // 还在解码（没 token）：解码完看到 cancelRequested 自己收尾。
  }

  Future<String?> _outPathFor(MusicAudioAnalysisTarget target) async {
    final File f = File(target.path);
    final FileStat st;
    try {
      st = await f.stat();
    } on FileSystemException {
      return null;
    }
    if (st.type != FileSystemEntityType.file) return null;
    final Directory dir = await _cacheDir();
    final String name = musicAudioAnalysisCacheName(
      target: target,
      fileSize: st.size,
      fileModifiedMs: st.modified.millisecondsSinceEpoch,
    );
    return p.join(dir.path, name);
  }

  Future<MusicAudioAnalysis?> _readResult(String path) async {
    try {
      final Uint8List bytes = await File(path).readAsBytes();
      return MusicAudioAnalysis.tryParse(bytes);
    } on FileSystemException {
      return null;
    }
  }

  Future<bool> _ensureStarted() => _started ??= () async {
    // fushi_compute 是硬依赖：库加载不了 / 缺 music_analysis 符号是部署缺陷，
    // `NativeLibraryUnavailableError` 原样抛，不并进「引擎没起来 → false」。
    final MusicAudioAnalysisEngine engine = _engineFactory();
    final NativeCallException? failed = engine.start();
    if (failed != null) {
      _log('start', failed);
      return false;
    }
    _engine = engine;
    _sub = engine.events.listen(_onEvent);
    await _configureModels();
    final Directory cache = await _cacheDir();
    if (!cache.existsSync()) await cache.create(recursive: true);
    return true;
  }();

  /// 把本机已有的模型交给引擎（下载完 / 删掉后再调一次）。
  Future<void> _configureModels() async {
    final MusicAudioAnalysisEngine? engine = _engine;
    if (engine == null) return;
    final Directory dir = await _modelsDir();
    final bool beat = musicAnalysisModelReady(dir, kMusicBeatThisModel);
    final bool stems =
        _desktop && musicAnalysisModelReady(dir, kMusicHtdemucsModel);
    final bool allInstalled = requiredModels.every(
      (MusicAnalysisModelFile f) => musicAnalysisModelReady(dir, f),
    );
    if (!beat && !stems) {
      engine.configure(
        ortPath: null,
        beatThisModel: null,
        htdemucsModel: null,
        threads: _threads,
      );
      _configured = null;
      _wantedFlags = 0;
      _models.value = _models.value.copyWith(installed: allInstalled);
      return;
    }
    ComputeOnnxRuntime runtime;
    if (_usesDefaultRuntime) {
      runtime =
          await resolveComputeOnnxRuntime() ??
          const ComputeOnnxRuntime(ortPath: null, gpuBackend: null);
    } else {
      final FfcUpscaleBackend? backend = FfcUpscaleBackend.fromCode(
        await _backend(),
      );
      runtime = ComputeOnnxRuntime(
        ortPath: await _ortPath(),
        gpuBackend: backend == FfcUpscaleBackend.cpu ? null : backend,
      );
    }
    // 已经有一首交进引擎了：它可能正好用上这份新配置，现在就占。平常只在 [_pump] 提交前占，
    // 打开模型弹窗、装完模型都不占。
    if (_active?.token != null) runtime = _claimed(runtime);
    _models.value = _models.value.copyWith(installed: allInstalled);
    _applyModels((
      beatThis: beat ? p.join(dir.path, kMusicBeatThisModel.fileName) : null,
      htdemucs: stems ? p.join(dir.path, kMusicHtdemucsModel.fileName) : null,
      runtime: runtime,
    ));
  }

  /// 把 [models] 配给引擎，并让 [MusicAudioAnalysisService.models] 报实际用的后端。
  void _applyModels(_EngineModels models) {
    final MusicAudioAnalysisEngine engine = _engine!;
    final ComputeOnnxRuntime runtime = models.runtime;
    final FfcUpscaleBackend backend =
        runtime.gpuBackend ?? FfcUpscaleBackend.cpu;
    final NativeCallException? failed = engine.configure(
      ortPath: runtime.ortPath,
      beatThisModel: models.beatThis,
      htdemucsModel: models.htdemucs,
      threads: _threads,
      backend: backend.code,
    );
    if (failed != null) {
      final String detail =
          '$failed (ort ${runtime.ortPath}): ${engine.takeLastError()}';
      _log('configure', detail);
      _configured = null;
      _wantedFlags = 0;
      _publishBackend(
        FfcUpscaleBackend.cpu,
        reason: GpuFallbackReason.runtimeError,
        detail: detail,
      );
      return;
    }
    _configured = models;
    _wantedFlags =
        (models.beatThis != null ? MusicAudioAnalysisFlags.beatsModel : 0) |
        (models.htdemucs != null
            ? MusicAudioAnalysisFlags.drumsModel |
                  MusicAudioAnalysisFlags.vocalModel
            : 0);
    if (backend == FfcUpscaleBackend.cpu) {
      _publishRuntime(runtime);
      return;
    }
    // 引擎在这个后端上已经失败过（它本进程不再试），重配一次不会好起来，状态照旧报 CPU。
    final ({FfcUpscaleBackend backend, String? detail})? fallback =
        _runtimeFallback;
    if (fallback != null && fallback.backend == backend) {
      _publishBackend(
        FfcUpscaleBackend.cpu,
        reason: GpuFallbackReason.runtimeError,
        detail: fallback.detail,
      );
    } else {
      _publishBackend(backend);
    }
  }

  /// [claimForNativeEngine] 过一道；占不到 CUDA 时记日志。
  ComputeOnnxRuntime _claimed(ComputeOnnxRuntime runtime) {
    final ComputeOnnxRuntime claimed = _claim(runtime);
    if (!identical(claimed, runtime)) {
      _log('claim', 'using CPU: ${claimed.detail}');
    }
    return claimed;
  }

  /// 提交一首之前调：这份配置要用 CUDA 就先占住插件，占不到改配 CPU。
  void _claimBeforeSubmit() {
    final _EngineModels? models = _configured;
    if (models == null) return;
    final ComputeOnnxRuntime claimed = _claimed(models.runtime);
    if (identical(claimed, models.runtime)) return;
    _applyModels((
      beatThis: models.beatThis,
      htdemucs: models.htdemucs,
      runtime: claimed,
    ));
  }

  void _publishRuntime(ComputeOnnxRuntime? runtime) {
    final FfcUpscaleBackend? gpu = runtime?.gpuBackend;
    _publishBackend(
      gpu ?? FfcUpscaleBackend.cpu,
      reason: gpu == null ? runtime?.cpuReason : null,
      detail: gpu == null ? runtime?.detail : null,
      missingRuntime: gpu == null ? runtime?.missingRuntime : null,
    );
  }

  /// 后端状态整组替换：旧的退回原因不留到新后端上。
  void _publishBackend(
    FfcUpscaleBackend backend, {
    GpuFallbackReason? reason,
    String? detail,
    GpuRuntimeKind? missingRuntime,
  }) {
    _models.value = _models.value
        .copyWith(clearBackendFallback: true)
        .copyWith(
          backend: backend,
          backendFallbackReason: reason,
          backendDetail: detail,
          missingRuntime: missingRuntime,
        );
  }

  Future<void> _pump() async {
    if (_active != null || _pending.isEmpty) return;
    final _Request req = _pending.removeFirst();
    _active = req;
    req.notifier.value = req.notifier.value.copyWith(
      phase: MusicAudioAnalysisPhase.running,
      clearStage: true,
      progress: 0,
    );
    try {
      await _trimCacheOnce();
      final Directory tmp = await _tempDir();
      if (!tmp.existsSync()) await tmp.create(recursive: true);
      final int token = _nextToken++;
      final String pcm = p.join(tmp.path, 'mana_${_tempTag}_$token.s16le');
      req.pcmPath = pcm;
      req.depth = _wantedDepth(req.target) ?? MusicAnalysisDepth.rhythm;
      req.separates =
          req.depth == MusicAnalysisDepth.full && _configured?.htdemucs != null;
      final bool mono22k = !req.separates;
      await _decoder.decode(
        input: req.target.path,
        output: pcm,
        mono22k: mono22k,
        startMs: req.target.cueStartMs,
        durationMs: req.target.durationMs,
      );
      if (req.cancelRequested) {
        _deleteQuietly(pcm);
        _finishActive(req, cancelled: true);
        return;
      }
      _claimBeforeSubmit();
      req.token = token;
      final NativeCallException? failed = _engine!.submit(
        token: token,
        pcmPath: pcm,
        outPath: req.outPath!,
        flags:
            FfcManaSubmitFlags.deleteInput |
            (mono22k ? FfcManaSubmitFlags.mono22k : 0) |
            (req.urgent ? FfcManaSubmitFlags.urgent : 0),
      );
      if (failed != null) {
        _deleteQuietly(pcm);
        _fail(req, failed.toString());
      }
      // 之后由事件推进（_onEvent）。
    } on MusicAnalysisDecodeException catch (e) {
      _deleteQuietly(req.pcmPath);
      _fail(req, e.detail);
    } on Object catch (e, st) {
      _deleteQuietly(req.pcmPath);
      _log('pump', e, st);
      _fail(req, e.toString());
    }
  }

  void _fail(_Request req, String error) {
    req.notifier.value = req.notifier.value.copyWith(
      phase: MusicAudioAnalysisPhase.failed,
      clearStage: true,
      error: error,
    );
    _finishActive(req, cancelled: false);
  }

  void _finishActive(_Request req, {required bool cancelled}) {
    if (_active == req) _active = null;
    if (cancelled) {
      // 到取消真正落地这一刻还有人要（给加急的让路，或取消途中又有人要了）：排回去再跑。
      if (_isWanted(req.target)) {
        _requeueActive(req);
        return;
      }
      _setIdleUnlessDone(req);
    }
    unawaited(_pump());
  }

  /// 正在跑的那首排回去再跑一趟。
  void _requeueActive(_Request req) {
    if (_active == req) _active = null;
    req
      ..token = null
      ..cancelRequested = false;
    req.notifier.value = req.notifier.value.copyWith(
      phase: MusicAudioAnalysisPhase.queued,
      clearStage: true,
      progress: 0,
    );
    if (req.urgent) {
      _pending.addFirst(req);
    } else {
      _pending.addLast(req);
    }
    unawaited(_pump());
  }

  void _onEvent(FfcManaEvent e) {
    final _Request? req = _active;
    if (req == null || req.token != e.token) return;
    switch (e.kind) {
      case FfcManaEventKind.started:
        break;
      case FfcManaEventKind.progress:
        req.notifier.value = req.notifier.value.copyWith(
          stage: e.stage,
          progress: e.permille / 1000,
        );
      case FfcManaEventKind.updated:
        unawaited(_reload(req));
      case FfcManaEventKind.modelFailed:
        final String? err = _engine?.takeLastError();
        _log('model', 'ffc_mana model step failed: $err');
        if (err != null && err.isNotEmpty) {
          _models.value = _models.value.copyWith(modelWarning: err);
        }
      case FfcManaEventKind.backendFallback:
        // 引擎每进程每模型每执行器只发一次，这里照记不去重，并同步到模型状态供 UI 展示。
        final String? err = _engine?.takeLastError();
        _log('backend', 'ffc_mana backend ${e.value} -> CPU: $err');
        final String detail = err ?? 'backend ${e.value} failed';
        final FfcUpscaleBackend? failed = FfcUpscaleBackend.fromCode(e.value);
        if (failed != null) {
          _runtimeFallback = (backend: failed, detail: detail);
        }
        _publishBackend(
          FfcUpscaleBackend.cpu,
          reason: GpuFallbackReason.runtimeError,
          detail: detail,
        );
      case FfcManaEventKind.done:
        unawaited(() async {
          await _reload(req);
          final MusicAnalysisDepth? wanted = _wantedDepth(req.target);
          if (wanted != null && wanted.index > req.depth.index) {
            // 跑的时候又有人要得更深：接着补那一步。
            _requeueActive(req);
            return;
          }
          req.notifier.value = req.notifier.value.copyWith(
            phase: MusicAudioAnalysisPhase.ready,
            clearStage: true,
            progress: 1,
          );
          _finishActive(req, cancelled: false);
        }());
      case FfcManaEventKind.failed:
        _fail(req, _engine?.takeLastError() ?? 'failed');
      case FfcManaEventKind.cancelled:
        _finishActive(req, cancelled: true);
    }
  }

  Future<void> _reload(_Request req) async {
    final String? out = req.outPath;
    if (out == null) return;
    final MusicAudioAnalysis? a = await _readResult(out);
    if (a != null) {
      req.notifier.value = req.notifier.value.copyWith(audio: a);
    }
  }

  Future<void> _trimCacheOnce() async {
    if (_cacheTrimmed) return;
    _cacheTrimmed = true;
    try {
      final Directory dir = await _cacheDir();
      if (!dir.existsSync()) return;
      final List<File> files = dir
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('.fma'))
          .toList();
      if (files.length <= kMusicAnalysisCacheMaxFiles) return;
      final List<(File, DateTime)> dated = <(File, DateTime)>[
        for (final File f in files) (f, f.statSync().modified),
      ]..sort((a, b) => a.$2.compareTo(b.$2));
      for (final (File f, DateTime _) in dated.take(
        files.length - kMusicAnalysisCacheMaxFiles,
      )) {
        _deleteQuietly(f.path);
      }
    } on FileSystemException catch (e, st) {
      _log('trim', e, st);
    }
  }

  // ---------------------------------------------------------------------------
  // 模型
  // ---------------------------------------------------------------------------

  /// 重新看一遍模型目录与可用后端（设置页打开时调）。
  Future<void> refreshModels() async {
    if (_engine != null) {
      await _configureModels();
      return;
    }
    final Directory dir = await _modelsDir();
    final bool installed = requiredModels.every(
      (MusicAnalysisModelFile f) => musicAnalysisModelReady(dir, f),
    );
    // 装没装只看文件，先发布：显卡探测要起外部进程、装插件，慢或失败都不该让
    // 「已删除 / 已安装」停在旧状态。
    _models.value = _models.value.copyWith(installed: installed);
    if (!_usesDefaultRuntime) return;
    final ComputeOnnxRuntime? resolved;
    try {
      resolved = await resolveComputeOnnxRuntime();
    } on NativeLibraryUnavailableError {
      rethrow;
    } on Object catch (e, st) {
      _log('probeRuntime', e, st);
      return;
    }
    _publishRuntime(resolved);
  }

  /// 下载本平台要的模型（opt-in：只在用户点了才调）。完成后交给引擎；之后再请求的歌会补模型那几步。
  ///
  /// 单飞、装完复核、进度归并、失败记录都归全应用 `modelAssets`（I4）：重复点 /
  /// 别处同时在下只挂到同一份上，本服务只把它的快照映射成 [models]。
  Future<void> downloadModels() => _installModels(null);

  Future<void> importModels(List<String> paths) => _installModels(paths);

  Future<void> _installModels(List<String>? paths) async {
    final Directory dir = await _modelsDir();
    final List<MusicAnalysisModelFile> files = requiredModels;
    _models.value = MusicAnalysisModelState(
      installed: false,
      downloading: true,
      totalBytes: requiredModelBytes,
    );
    try {
      await for (final ModelAssetProgress p in _assets.ensure(
        MusicAnalysisModelsAsset(
          dir: dir,
          files: files,
          download: paths == null
              ? _download
              : (Directory target, List<MusicAnalysisModelFile> models) =>
                    importMusicAnalysisModels(target, models, paths),
        ),
      )) {
        _models.value = MusicAnalysisModelState(
          installed: false,
          downloading: true,
          receivedBytes: p.receivedBytes,
          totalBytes: p.totalBytes ?? requiredModelBytes,
        );
      }
      _models.value = const MusicAnalysisModelState(
        installed: true,
        downloading: false,
      );
    } on NativeLibraryUnavailableError {
      // 引擎缺库必须向上报告，不能把它呈现为可重试的网络下载错误。
      _models.value = const MusicAnalysisModelState(
        installed: false,
        downloading: false,
      );
      rethrow;
    } on Object catch (e) {
      // 原因已由管理器记进错误日志（engineLog → ErrorLogService）。
      _models.value = MusicAnalysisModelState(
        installed: false,
        downloading: false,
        error: e.toString(),
      );
    }
    await refreshModels();
  }

  /// 删掉模型（引擎退回只跑 DSP；已有结果里模型算的部分留着）。
  Future<void> deleteModels() async {
    final Directory dir = await _modelsDir();
    for (final MusicAnalysisModelFile f in <MusicAnalysisModelFile>[
      kMusicBeatThisModel,
      kMusicHtdemucsModel,
    ]) {
      _deleteQuietly(p.join(dir.path, f.fileName));
    }
    await refreshModels();
  }

  // ---------------------------------------------------------------------------

  static void _deleteQuietly(String? path) {
    if (path == null) return;
    try {
      final File f = File(path);
      if (f.existsSync()) f.deleteSync();
    } on FileSystemException {
      // 被占用留给系统临时目录清理。
    }
  }

  static void _log(String where, Object error, [StackTrace? st]) {
    ErrorLogService.instance.log(
      'MusicAudioAnalysisService.$where',
      error,
      st ?? StackTrace.current,
    );
  }

  /// 测试用：释放事件订阅。
  @visibleForTesting
  Future<void> dispose() async {
    await _sub?.cancel();
  }
}

/// 整首音频分析模型（本平台要的那几份）在 `ModelAssetManager` 上的 provider：就绪
/// 判据是每份文件都在且字节数对（[musicAnalysisModelReady]），安装是
/// [downloadMusicAnalysisModels]（测试注入替身）。
class MusicAnalysisModelsAsset extends ModelAsset {
  MusicAnalysisModelsAsset({
    required this.dir,
    required this.files,
    required this.download,
  });

  final Directory dir;
  final List<MusicAnalysisModelFile> files;
  final Stream<ModelDownloadEvent> Function(
    Directory dir,
    List<MusicAnalysisModelFile> files,
  )
  download;

  /// 单飞键：一个模型版本一个目录。
  @override
  String get id => 'music-analysis:$kMusicAnalysisModelsVersion';

  @override
  Future<ModelAssetReadiness> readiness() async => ModelAssetReadiness(
    ready: files.every(
      (MusicAnalysisModelFile f) => musicAnalysisModelReady(dir, f),
    ),
    totalBytes: files.fold<int>(
      0,
      (int sum, MusicAnalysisModelFile f) => sum + f.expectedBytes,
    ),
  );

  /// 取消订阅即取消下载：[downloadMusicAnalysisModels] 的取消要等下载体关掉连接
  /// 才返回，管理器据此等旧写者退出后再放出单飞键。
  @override
  @visibleForOverriding
  Stream<ModelAssetItemProgress> install() => download(dir, files)
      .where((ModelDownloadEvent e) => !e.done)
      .map(
        (ModelDownloadEvent e) => ModelAssetItemProgress(
          item: e.fileName,
          receivedBytes: e.receivedBytes,
        ),
      );
}
