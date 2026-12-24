/// 漫画阅读器「低清页 AI 超分」的 Dart 接线（设计文档 `docs/specs/2026-11-20-manga-upscale-design.md` §4）。
///
/// 计算与状态全在 Rust（`native/fushi_compute/src/upscale.rs`：ORT 运行时、模型会话、按当前页排序的
/// 任务队列与往后预取、磁盘 LRU、工作线程）。这里只做三件事：
///
/// 1. [MangaUpscaleService]（进程级）：挑 onnxruntime 与推理后端、按需下载并校验模型、启动 / 配置引擎；
/// 2. [MangaUpscaleController]（每个阅读器页面一份）：决定哪页值得超分（显示宽度比原图大
///    [kMangaUpscaleMinRatio] 以上才做——原图已经够清晰的页跳过）、提交、换当前页、把完成事件转成
///    「这页可以换图了」；
/// 3. 缓存键 / URL 标签的纯函数（[mangaUpscaleTag] / [mangaUpscaleKey]）。
///
/// 页图换成超分结果靠页面脚本把 `<img data-src>` 换成带 `sr=<标签>` 的 URL（`__mangaSrReady`），整页
/// 与气泡放大层（克隆页、读 `data-src`）都从这个 URL 取图；OCR 坐标仍在原图坐标系（页 div 的
/// `data-pw` / `data-ph` 不变，图按 `object-fit: contain` 铺满），查词命中不受影响。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/asr_host/gpu_acceleration.dart'
    show
        ComputeOnnxRuntime,
        GpuFallbackReason,
        claimForNativeEngine,
        resolveComputeOnnxRuntime;
import 'package:fushi/src/asr_host/gpu_runtime_pack.dart' show GpuRuntimeKind;
import 'package:fushi/src/media/manga/reader/manga_page_fit.dart'
    show mangaTextBoxSignature;
import 'package:fushi/src/model_assets/app_model_assets.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_asr_core/asr_core.dart'
    show DownloadableModelFile, ModelDownloadEvent, ModelFileDownloader;
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 用户选的超分档（偏好 `aiUpscale`）。
enum MangaUpscaleTier {
  off,
  light,
  high;

  static MangaUpscaleTier fromPreference(String value) => switch (value) {
    'light' => MangaUpscaleTier.light,
    'high' => MangaUpscaleTier.high,
    _ => MangaUpscaleTier.off,
  };

  FfcUpscaleTier? get engineTier => switch (this) {
    MangaUpscaleTier.off => null,
    MangaUpscaleTier.light => FfcUpscaleTier.light,
    MangaUpscaleTier.high => FfcUpscaleTier.high,
  };
}

/// 显示宽度至少是原图宽的这么多倍才超分（低于它说明原图像素已经够屏幕用，超分没有收益）。
const double kMangaUpscaleMinRatio = 1.1;

/// 往后预取几页（高质量档一页数秒，预取少些）。
int mangaUpscalePrefetchWindow(FfcUpscaleTier tier) =>
    tier == FfcUpscaleTier.high ? 2 : 3;

/// 磁盘缓存上限。
const int kMangaUpscaleCacheBytes = 1 << 30;

/// 模型版本：换模型文件时改它，旧缓存键自然失效。
const String kMangaUpscaleModelsVersion = 'v1';

/// URL 上的超分标签参数名。
const String kMangaUpscaleQueryParam = 'sr';

/// 一个按需下载的模型文件（sha256 钉死）。
@immutable
class MangaUpscaleModelFile implements DownloadableModelFile {
  const MangaUpscaleModelFile({
    required this.fileName,
    required this.expectedBytes,
    required this.sha256,
  });

  @override
  final String fileName;

  @override
  final int expectedBytes;

  /// 小写十六进制。
  final String sha256;

  /// 本仓 `upscale-models-v1` 预发行（swin 两个已离线改写掉 DirectML 上会全零的负 Pad，
  /// ArtCNN 与 Artoriuz/ArtCNN v1.6.2 逐字节相同；均 MIT，见发行说明）。
  @override
  String get url =>
      'https://github.com/hajisensai/Fushi/releases/download/'
      'upscale-models-$kMangaUpscaleModelsVersion/$fileName';
}

const MangaUpscaleModelFile kMangaUpscaleArtCnn = MangaUpscaleModelFile(
  fileName: 'ArtCNN_C4F32.onnx',
  expectedBytes: 193085,
  sha256: 'b1a1130469a0538d4484fc3d6ca39854ef3906a3a01df8799997b6ed0408f6ea',
);

const MangaUpscaleModelFile kMangaUpscaleSwinScale2x = MangaUpscaleModelFile(
  fileName: 'swin_unet_art_scale2x.onnx',
  expectedBytes: 16734898,
  sha256: '490be4998c29052663e3859e6cfdb3d3f80f4a244f88e9c759e22c8d23faa30a',
);

const MangaUpscaleModelFile kMangaUpscaleSwinNoise1 = MangaUpscaleModelFile(
  fileName: 'swin_unet_art_noise1_scale2x.onnx',
  expectedBytes: 16734898,
  sha256: '750be49b76e68e09444b7e2a70f2e1e069fb0550e54abf271f1aee8ded811d2c',
);

/// 一档要的模型：`(框内, 框外)`。
(MangaUpscaleModelFile?, MangaUpscaleModelFile) mangaUpscaleModelsFor(
  FfcUpscaleTier tier,
) => switch (tier) {
  FfcUpscaleTier.light => (null, kMangaUpscaleArtCnn),
  FfcUpscaleTier.high => (kMangaUpscaleSwinScale2x, kMangaUpscaleSwinNoise1),
};

/// 纯函数：超分标签（档 + 文字框签名）。文字框变了（后台 OCR 补完）标签就变，换图时取新结果。
String mangaUpscaleTag(FfcUpscaleTier tier, Float32List boxes) =>
    '${tier == FfcUpscaleTier.high ? 'h' : 'l'}${mangaTextBoxSignature(boxes)}';

/// 纯函数：磁盘缓存键（模型版本 + 页身份 + 标签）。
String mangaUpscaleKey(String pageIdentity, String tag) =>
    '$kMangaUpscaleModelsVersion|$tag|$pageIdentity';

/// 纯函数：这页值得超分吗（显示宽度比原图宽 [kMangaUpscaleMinRatio] 倍以上）。
bool mangaUpscaleWanted({required int fitWidth, required double sourceWidth}) =>
    sourceWidth > 0 && fitWidth >= sourceWidth * kMangaUpscaleMinRatio;

/// 本机是否已下好任一漫画超分模型（老用户后台补 GPU 运行时的判据之一）。
Future<bool> hasDownloadedMangaUpscaleModel() async {
  final Directory dir = Directory(
    p.join(
      AppStorageArea.mangaUpscaleModels.pathUnder(
        (await AppPaths.supportRootDirectory()).path,
      ),
      kMangaUpscaleModelsVersion,
    ),
  );
  if (!dir.existsSync()) return false;
  for (final MangaUpscaleModelFile model in const <MangaUpscaleModelFile>[
    kMangaUpscaleArtCnn,
    kMangaUpscaleSwinScale2x,
    kMangaUpscaleSwinNoise1,
  ]) {
    if (_mangaUpscaleModelSized(
      File(p.join(dir.path, model.fileName)),
      model,
    )) {
      return true;
    }
  }
  return false;
}

/// 引擎实际启用的档位与后端（含退回 CPU 时的结构化原因）。
@immutable
class MangaUpscaleActivation {
  const MangaUpscaleActivation({
    required this.tier,
    required this.backend,
    required this.downgraded,
    required this.generation,
    this.fallbackReason,
    this.fallbackDetail,
    this.missingRuntime,
  });

  final FfcUpscaleTier tier;
  final FfcUpscaleBackend backend;

  /// 引擎为这次启用交出的配置代际：[FfcUpscaleEventKind.modelsFailed] 只有带的是这一代才属于本次启用。
  final int generation;

  /// 选了高质量但这个后端跑不了（引擎 `tierSupported`：只有 DirectML / CUDA 行），按轻量档做。
  final bool downgraded;

  /// 落回 CPU 时的原因；实际运行在 GPU 上时为 null。
  final GpuFallbackReason? fallbackReason;

  /// 补充诊断（驱动版本、会话报错等）。
  final String? fallbackDetail;

  /// 缺失或待重启生效的 GPU 运行时种类。
  final GpuRuntimeKind? missingRuntime;

  /// 同一次启用，引擎运行期从 GPU 退回了 CPU。
  MangaUpscaleActivation withRuntimeFallback(String? detail) =>
      MangaUpscaleActivation(
        tier: tier,
        backend: FfcUpscaleBackend.cpu,
        downgraded: downgraded,
        generation: generation,
        fallbackReason: GpuFallbackReason.runtimeError,
        fallbackDetail: detail,
      );
}

/// 进程级：运行时、模型、引擎配置。模型下载经全应用 `modelAssets`
/// （[MangaUpscaleModelAsset]，一个文件一个单飞键）：本类不另记单飞表。
class MangaUpscaleService {
  MangaUpscaleService._()
    : _downloadModels = null,
      _assets = modelAssets,
      _modelsDir = _defaultModelsDir,
      _cacheDir = _defaultCacheDir,
      _resolveRuntime = resolveComputeOnnxRuntime,
      _claim = claimForNativeEngine,
      _testEngine = null;

  /// 测试用：注入下载实现、管理器、目录、运行时解析与引擎。
  @visibleForTesting
  MangaUpscaleService.forTesting({
    required MangaUpscaleModelDownload download,
    ModelAssetManager? assets,
    Future<Directory> Function() modelsDir = _defaultModelsDir,
    Future<Directory> Function() cacheDir = _defaultCacheDir,
    Future<ComputeOnnxRuntime?> Function() resolveRuntime =
        resolveComputeOnnxRuntime,
    ComputeOnnxRuntime Function(ComputeOnnxRuntime runtime) claim =
        claimForNativeEngine,
    FushiComputeUpscale? engine,
  }) : _downloadModels = download,
       _assets = assets ?? modelAssets,
       _modelsDir = modelsDir,
       _cacheDir = cacheDir,
       _resolveRuntime = resolveRuntime,
       _claim = claim,
       _testEngine = engine;

  /// null = 用 provider 自带的下载（[MangaUpscaleModelAsset.install]）。
  final MangaUpscaleModelDownload? _downloadModels;
  final ModelAssetManager _assets;
  final Future<Directory> Function() _modelsDir;
  final Future<Directory> Function() _cacheDir;
  final Future<ComputeOnnxRuntime?> Function() _resolveRuntime;
  final ComputeOnnxRuntime Function(ComputeOnnxRuntime runtime) _claim;
  final FushiComputeUpscale? _testEngine;

  FushiComputeUpscale get _engine =>
      _testEngine ?? FushiComputeUpscale.instance;

  static final MangaUpscaleService instance = MangaUpscaleService._();

  Future<bool>? _started;

  /// 最近一次启用后的实时后端状态（设置面板 / 阅读器 UI 可直接监听展示）。
  final ValueNotifier<MangaUpscaleActivation?> status =
      ValueNotifier<MangaUpscaleActivation?>(null);

  /// 上一次 [activate] 结束的信号（只正常结束，见 [activate]）。
  Future<void> _tail = Future<void>.value();

  Stream<FfcUpscaleEvent> get events => _engine.events;

  /// 引擎在哪一代配置里已经自己退回了 CPU、为什么。同配置重新启用不换代，引擎接着用那份
  /// CPU 会话，这一代的状态就一直是 CPU。
  ({int generation, String? detail})? _runtimeFallback;

  /// 记录运行期从 GPU 自动退回 CPU（工作线程 `EVENT_BACKEND_FALLBACK`），返回原因。
  ///
  /// 引擎每代只发一次；本服务与还开着的阅读器都会收到同一个事件，谁先到谁取走原因并记日志。
  /// 服务自己也听，是因为退回可能发生在阅读器关掉之后。
  String? recordRuntimeFallback(int generation) {
    ({int generation, String? detail})? fallback = _runtimeFallback;
    if (fallback == null || fallback.generation != generation) {
      final String? detail = _engine.takeLastError();
      ErrorLogService.instance.log(
        'MangaUpscale.${FfcUpscaleEventKind.backendFallback.name}',
        detail ?? 'GPU backend failed',
        StackTrace.current,
      );
      _runtimeFallback = fallback = (generation: generation, detail: detail);
    }
    final MangaUpscaleActivation? cur = status.value;
    if (cur != null && cur.generation == generation) {
      status.value = cur.withRuntimeFallback(fallback.detail);
    }
    return fallback.detail;
  }

  Future<bool> _ensureEngineStarted(ComputeOnnxRuntime runtime) =>
      _started ??= () async {
        final Directory cache = await _cacheDir();
        final NativeCallException? failed = _engine.start(
          ortPath: runtime.ortPath,
          cacheDir: cache.path,
          cacheBytes: kMangaUpscaleCacheBytes,
        );
        if (failed != null) {
          ErrorLogService.instance.log(
            'MangaUpscaleService.start',
            '$failed (ort ${runtime.ortPath}): '
                '${_engine.takeLastError()}',
            StackTrace.current,
          );
          _started = null;
          return false;
        }
        // 进程级、不取消：与引擎同寿。
        _engine.events.listen((FfcUpscaleEvent event) {
          if (event.kind == FfcUpscaleEventKind.backendFallback) {
            recordRuntimeFallback(event.token);
          }
        });
        return true;
      }();

  static Future<Directory> _defaultCacheDir() async => Directory(
    AppStorageArea.mangaUpscaleCache.pathUnder(
      (await AppPaths.appCacheRootDirectory()).path,
    ),
  );

  static Future<Directory> _defaultModelsDir() async => Directory(
    p.join(
      AppStorageArea.mangaUpscaleModels.pathUnder(
        (await AppPaths.supportRootDirectory()).path,
      ),
      kMangaUpscaleModelsVersion,
    ),
  );

  /// 启用 [requested] 档（串行：同一时刻只有一次配置在进行）。不可用返回 null。要下载模型时先调
  /// [onDownload]。
  ///
  /// 串行靠一条只表示「上一次配置结束了」的链（[_tail] 由 Completer 正常结束，从不带错误）：上一次
  /// 的失败已经交给了它自己的调用方，这里不必、也不该再把它接住换成「接着跑」。
  Future<MangaUpscaleActivation?> activate(
    FfcUpscaleTier requested, {
    void Function()? onDownload,
  }) async {
    final Future<void> previous = _tail;
    final Completer<void> settled = Completer<void>();
    _tail = settled.future;
    try {
      await previous;
      return await _activate(requested, onDownload);
    } finally {
      settled.complete();
    }
  }

  Future<MangaUpscaleActivation?> _activate(
    FfcUpscaleTier requested,
    void Function()? onDownload,
  ) async {
    try {
      // 每次启用都重查运行时：用户刚装好 CUDA 运行时就能立刻用上，不被进程首次启动时的缓存
      // 钉死在 CPU。
      final ComputeOnnxRuntime? resolved = await _resolveRuntime();
      if (resolved == null) return null;
      if (!await _ensureEngineStarted(resolved)) return null;
      final FushiComputeUpscale engine = _engine;
      // 先占住 CUDA 插件再问引擎：插件可能正被空闲回收卸着，占位会装回来。
      final ComputeOnnxRuntime runtime = _claim(resolved);
      final FfcUpscaleBackend? gpu = runtime.gpuBackend;
      final bool gpuAvailable = gpu != null && engine.backendAvailable(gpu);
      final FfcUpscaleBackend backend = gpuAvailable
          ? gpu
          : FfcUpscaleBackend.cpu;
      final GpuFallbackReason? fallbackReason = gpuAvailable
          ? null
          : (runtime.cpuReason ?? GpuFallbackReason.runtimeError);
      final String? fallbackDetail = gpuAvailable
          ? null
          : (runtime.detail ??
                (gpu != null
                    ? '${gpu.name} is unavailable in current ONNX Runtime'
                    : null));
      final FfcUpscaleTier tier = engine.tierSupported(requested, backend)
          ? requested
          : FfcUpscaleTier.light;
      final (MangaUpscaleModelFile? inside, MangaUpscaleModelFile outside) =
          mangaUpscaleModelsFor(tier);
      final Directory dir = await _modelsDir();
      await _ensureModels(dir, <MangaUpscaleModelFile>[
        ?inside,
        outside,
      ], onDownload);
      final (:NativeCallException? failure, :int generation) = engine.configure(
        tier: tier,
        backend: backend,
        insideModel: inside == null ? null : p.join(dir.path, inside.fileName),
        outsideModel: p.join(dir.path, outside.fileName),
      );
      if (failure != null) {
        ErrorLogService.instance.log(
          'MangaUpscaleService.configure',
          '$failure ($tier / $backend)',
          StackTrace.current,
        );
        return null;
      }
      final MangaUpscaleActivation configured = MangaUpscaleActivation(
        tier: tier,
        backend: backend,
        downgraded: tier != requested,
        generation: generation,
        fallbackReason: fallbackReason,
        fallbackDetail: fallbackDetail,
        missingRuntime: gpuAvailable ? null : runtime.missingRuntime,
      );
      final ({int generation, String? detail})? fallback = _runtimeFallback;
      final MangaUpscaleActivation activation =
          fallback != null && fallback.generation == generation
          ? configured.withRuntimeFallback(fallback.detail)
          : configured;
      status.value = activation;
      return activation;
    } on NativeLibraryUnavailableError {
      // fushi_compute 是硬依赖：加载不了是部署缺陷，不并进「这一档起不来 → null」。
      rethrow;
    } on Object catch (error, stackTrace) {
      ErrorLogService.instance.log(
        'MangaUpscaleService.activate',
        error,
        stackTrace,
      );
      return null;
    }
  }

  /// 测试入口：同 [_ensureModels]。
  @visibleForTesting
  Future<void> ensureModels(
    Directory dir,
    List<MangaUpscaleModelFile> files, {
    void Function()? onDownload,
  }) => _ensureModels(dir, files, onDownload);

  Future<void> _ensureModels(
    Directory dir,
    List<MangaUpscaleModelFile> files,
    void Function()? onDownload,
  ) async {
    final List<MangaUpscaleModelFile> missing = files
        .where(
          (MangaUpscaleModelFile f) =>
              !_mangaUpscaleModelSized(File(p.join(dir.path, f.fileName)), f),
        )
        .toList();
    if (missing.isEmpty) return;
    onDownload?.call();
    // 一个文件一个单飞键：轻量档与高质量档共用的那个文件只会有一个写者（旧的
    // 「按缺失集合拼槽位」在两档缺的集合不同时会各起一个写者写同一个文件）。
    await Future.wait(<Future<void>>[
      for (final MangaUpscaleModelFile file in missing)
        _assets
            .ensure(
              MangaUpscaleModelAsset(
                dir: dir,
                file: file,
                download: _downloadModels,
              ),
            )
            .drain<void>(),
    ]);
  }
}

/// 超分模型下载实现的替身类型（测试注入；生产走 [MangaUpscaleModelAsset] 自带的下载）。
typedef MangaUpscaleModelDownload =
    Stream<ModelDownloadEvent> Function(
      Directory dir,
      List<MangaUpscaleModelFile> files,
    );

bool _mangaUpscaleModelSized(File file, MangaUpscaleModelFile model) =>
    file.existsSync() && file.lengthSync() == model.expectedBytes;

/// 一个超分模型文件在 `ModelAssetManager` 上的 provider：就绪判据是文件在且字节数对
/// （sha256 在下载完成时校验过一次），安装是只下这一个文件并校验。下载实现只从这里
/// 拿得到（不另开公开入口绕过管理器的单飞）。
class MangaUpscaleModelAsset extends ModelAsset {
  /// [download] 整个替换下载实现（测试替身）；[urlCandidates] / [createClient] 只给
  /// 测试把真下载指到本地服务器。
  MangaUpscaleModelAsset({
    required this.dir,
    required this.file,
    MangaUpscaleModelDownload? download,
    List<String> Function(DownloadableModelFile file)? urlCandidates,
    HttpClient Function()? createClient,
  }) : _download =
           download ??
           ((Directory dir, List<MangaUpscaleModelFile> files) =>
               _downloadMangaUpscaleModels(
                 dir,
                 files,
                 urlCandidates: urlCandidates,
                 createClient: createClient,
               ));

  final Directory dir;
  final MangaUpscaleModelFile file;
  final MangaUpscaleModelDownload _download;

  @override
  String get id => 'manga-upscale:$kMangaUpscaleModelsVersion/${file.fileName}';

  @override
  Future<ModelAssetReadiness> readiness() async => ModelAssetReadiness(
    ready: _mangaUpscaleModelSized(File(p.join(dir.path, file.fileName)), file),
    totalBytes: file.expectedBytes,
  );

  /// 取消订阅即取消：下载器是 `async*`，取消在下一块数据处生效并在 `finally` 里
  /// 关连接，订阅的 `cancel()` 等它跑完才返回。
  @override
  @visibleForOverriding
  Stream<ModelAssetItemProgress> install() =>
      _download(dir, <MangaUpscaleModelFile>[file])
          .where((ModelDownloadEvent e) => !e.done)
          .map(
            (ModelDownloadEvent e) => ModelAssetItemProgress(
              item: e.fileName,
              receivedBytes: e.receivedBytes,
            ),
          );
}

/// 下载 [files] 到 [dir] 并逐个校验字节数与 SHA-256；不符的文件删掉并抛 [StateError]（下次重下）。
/// 流里是下载器的进度事件；[urlCandidates] / [createClient] 只给测试注入本地服务器。
Stream<ModelDownloadEvent> _downloadMangaUpscaleModels(
  Directory dir,
  List<MangaUpscaleModelFile> files, {
  List<String> Function(DownloadableModelFile file)? urlCandidates,
  HttpClient Function()? createClient,
}) async* {
  final ModelFileDownloader downloader = ModelFileDownloader(
    urlCandidates:
        urlCandidates ?? (DownloadableModelFile f) => <String>[f.url],
    createClient: createClient,
  );
  yield* downloader.downloadAll(
    files: files,
    targetDir: dir,
    isReady: (File f) => files.any(
      (MangaUpscaleModelFile m) =>
          p.basename(f.path) == m.fileName && _mangaUpscaleModelSized(f, m),
    ),
  );
  for (final MangaUpscaleModelFile file in files) {
    final String path = p.join(dir.path, file.fileName);
    // 原生 SHA-256，1 MiB 一块异步读（UI isolate 上不长时间阻塞）。
    final String actual = await ffcSha256File(path);
    if (actual != file.sha256) {
      await File(path).delete();
      throw StateError('${file.fileName}: sha256 $actual != ${file.sha256}');
    }
  }
}

/// 每个阅读器页面一份：决定哪页超分、提交、换当前页、把完成事件转成「这页可以换图了」。
class MangaUpscaleController {
  MangaUpscaleController({
    required this.requested,
    required this.onReady,
    required this.onNotice,
    MangaUpscaleService? service,
  }) : _service = service ?? MangaUpscaleService.instance,
       _generation = ++_generations;

  /// 用户选的档。
  final FfcUpscaleTier requested;

  /// 某页的超分结果进了缓存（页面据此调 `__mangaSrReady`）。
  final void Function(int page) onReady;

  /// 给用户的一次性提示（降档 / 不可用）。
  final void Function(MangaUpscaleNotice notice) onNotice;

  final MangaUpscaleService _service;
  final int _generation;
  static int _generations = 0;

  Future<MangaUpscaleActivation?>? _activation;
  int _focusPage = 0;
  MangaUpscaleActivation? _active;
  StreamSubscription<FfcUpscaleEvent>? _events;
  bool _disposed = false;

  /// 最近一次请求的「显示宽 / 原图宽」，预取邻页时沿用。
  double lastRatio = 0;

  /// 已启用的档（还没启用 / 不可用为 null）。
  FfcUpscaleTier? get tier => _active?.tier;

  /// 已启用的完整状态（含实际后端与退回 CPU 的原因）。
  MangaUpscaleActivation? get active => _active;

  static const int _pageBits = 20;

  int _token(int page) => (_generation << _pageBits) | page;

  /// 启用（只做一次）。
  Future<MangaUpscaleActivation?> ensureActive() => _activation ??= () async {
    final MangaUpscaleActivation? active = await _service.activate(
      requested,
      onDownload: () {
        if (!_disposed) onNotice(MangaUpscaleNotice.downloading);
      },
    );
    if (_disposed) return null;
    if (active == null) {
      onNotice(MangaUpscaleNotice.unavailable);
      return null;
    }
    _active = active;
    if (active.downgraded) {
      onNotice(MangaUpscaleNotice.lightOnly);
    } else if (active.backend == FfcUpscaleBackend.cpu &&
        active.fallbackReason != null &&
        active.fallbackReason != GpuFallbackReason.preferenceOff &&
        active.fallbackReason != GpuFallbackReason.platformCpuOnly) {
      onNotice(MangaUpscaleNotice.cpuFallback);
    }
    _events = _service.events.listen(handleEvent);
    // 引擎的队列按当前页取舍任务：先告诉它读者在哪，再收提交。
    FushiComputeUpscale.instance.focus(
      _focusPage,
      mangaUpscalePrefetchWindow(active.tier),
    );
    return active;
  }();

  /// 测试用：跳过服务直接按 [active] 启用（不下载、不配置引擎）。
  @visibleForTesting
  void debugActivate(MangaUpscaleActivation active) {
    _activation = Future<MangaUpscaleActivation?>.value(active);
    _active = active;
  }

  /// 引擎事件（广播，进程里所有阅读器共用）：只认属于本次启用的。
  @visibleForTesting
  void handleEvent(FfcUpscaleEvent event) {
    if (_disposed) return;
    if (event.kind == FfcUpscaleEventKind.failed ||
        event.kind == FfcUpscaleEventKind.modelsFailed) {
      final String? reason = FushiComputeUpscale.instance.takeLastError();
      if (reason != null) {
        ErrorLogService.instance.log(
          'MangaUpscale.${event.kind.name}',
          reason,
          StackTrace.current,
        );
      }
    }
    if (event.kind == FfcUpscaleEventKind.backendFallback) {
      final MangaUpscaleActivation? active = _active;
      if (active == null || event.token != active.generation) return;
      _active = active.withRuntimeFallback(
        _service.recordRuntimeFallback(event.token),
      );
      onNotice(MangaUpscaleNotice.cpuFallback);
      return;
    }
    if (event.kind == FfcUpscaleEventKind.modelsFailed) {
      // 失败归属发起加载的那一代配置：换档后旧代迟到的失败不能关掉本次启用的新档。
      final MangaUpscaleActivation? active = _active;
      if (active == null || event.token != active.generation) return;
      _active = null;
      onNotice(MangaUpscaleNotice.unavailable);
      return;
    }
    if (event.token >> _pageBits != _generation) return;
    if (event.kind == FfcUpscaleEventKind.done) {
      onReady(event.token & ((1 << _pageBits) - 1));
    }
  }

  /// 本页当前该用的标签（未启用为 null）。
  String? tagFor(Float32List boxes) {
    final FfcUpscaleTier? t = tier;
    return t == null ? null : mangaUpscaleTag(t, boxes);
  }

  /// [tag] 对应的结果在不在缓存里（不刷新最近使用）。
  bool isCached(String pageIdentity, String tag) =>
      FushiComputeUpscale.instance.query(mangaUpscaleKey(pageIdentity, tag)) ==
      FfcUpscaleKeyState.cached;

  /// [tag] 对应的缓存结果路径。
  String? cachedPath(String pageIdentity, String tag) => FushiComputeUpscale
      .instance
      .cachedPath(mangaUpscaleKey(pageIdentity, tag));

  /// 请求一页超分：已在缓存里就立即 [onReady]；在算 / 判过不做 / 失败过就不动；引擎不认识才读原图
  /// 提交（完成后 [onReady]）。
  Future<void> request({
    required int page,
    required String pageIdentity,
    required Float32List boxes,
    required Future<Uint8List> Function() loadSource,
  }) async {
    if (_disposed || page < 0 || page >= (1 << _pageBits)) return;
    final MangaUpscaleActivation? active = await ensureActive();
    if (active == null || _disposed) return;
    final String key = mangaUpscaleKey(
      pageIdentity,
      mangaUpscaleTag(active.tier, boxes),
    );
    final FushiComputeUpscale engine = FushiComputeUpscale.instance;
    switch (engine.query(key)) {
      case FfcUpscaleKeyState.cached:
        onReady(page);
        return;
      case FfcUpscaleKeyState.unknown:
        break;
      case FfcUpscaleKeyState.notReady:
      case FfcUpscaleKeyState.pending:
      case FfcUpscaleKeyState.skipped:
      case FfcUpscaleKeyState.failed:
        return;
    }
    final Uint8List data = await loadSource();
    if (_disposed) return;
    final FfcUpscaleSubmit result = engine.submit(
      token: _token(page),
      key: key,
      page: page,
      data: data,
      boxes: boxes,
    );
    if (result == FfcUpscaleSubmit.alreadyCached) onReady(page);
  }

  /// 当前页变了：引擎按它排优先级、丢掉翻走的任务。
  void focus(int page) {
    _focusPage = page;
    final MangaUpscaleActivation? active = _active;
    if (_disposed || active == null) return;
    FushiComputeUpscale.instance.focus(
      page,
      mangaUpscalePrefetchWindow(active.tier),
    );
  }

  /// 往后预取的页数（未启用为 0）。
  int get prefetchWindow {
    final MangaUpscaleActivation? active = _active;
    return active == null ? 0 : mangaUpscalePrefetchWindow(active.tier);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_events?.cancel());
    if (_active != null) FushiComputeUpscale.instance.clear();
  }
}

/// 给用户的提示。
enum MangaUpscaleNotice {
  /// 首次使用这档，正在下载模型。
  downloading,

  /// 没有 GPU 加速（或所选后端不支持高质量档），已改用轻量档（具体原因见 [MangaUpscaleActivation]）。
  lightOnly,

  /// GPU 加速未生效或加载失败，已退回 CPU 运行（具体原因见 [MangaUpscaleActivation]）。
  cpuFallback,

  /// 本机用不了（运行时 / 模型 / 下载失败），退回画质缩放。
  unavailable,
}
