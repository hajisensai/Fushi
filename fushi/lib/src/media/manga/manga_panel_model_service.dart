import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show ValueNotifier, immutable, visibleForTesting;
import 'package:fushi/src/asr_host/gpu_acceleration.dart'
    show
        GpuAccelerationStatus,
        GpuAwareOnnxSessionFactory,
        GpuFallbackReason,
        classifyWindowsCpuFallback,
        gpuAccelerationStatus,
        isGpuRuntimeSupported;
import 'package:fushi/src/asr_host/gpu_runtime_pack.dart' show GpuRuntimeKind;
import 'package:fushi/src/media/manga/manga_panel_detector.dart';
import 'package:fushi/src/model_assets/app_model_assets.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/manga/panel_detection.dart';
import 'package:fushi_engine/media/manga/panel_model_manifest.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:fushi_engine/ocr/ocr_host_bindings.dart';
import 'package:fushi_engine/ocr/ocr_inference.dart';
import 'package:fushi_engine/ocr/text_detector.dart' show kDetInputSize;
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:meta/meta.dart' show visibleForOverriding;

class MangaPanelModelStatus {
  const MangaPanelModelStatus({
    required this.available,
    required this.bytes,
    this.error,
  });

  final bool available;
  final int bytes;
  final String? error;
}

/// 模型文件修订号：每次下载并校验通过后 +1。阅读页缓存「模型不可用」时记下当时的
/// 修订号，号变了就重试建检测器——这样无论从设置页还是制卡对话框下载，开着的书都能
/// 立刻用上，又不必每次检测都对整份模型重算 sha256。
int mangaPanelModelRevision = 0;

Future<Directory> mangaPanelModelDirectory() async {
  final Directory root = await enginePaths.supportRootDirectory();
  return Directory(EngineStorageArea.mangaPanelDetector.pathUnder(root.path));
}

Future<File> mangaPanelModelFile() async {
  final Directory dir = await mangaPanelModelDirectory();
  return File(
    '${dir.path}${Platform.pathSeparator}${kMangaPanelModelManifest.fileName}',
  );
}

Future<MangaPanelModelStatus> mangaPanelModelStatus() async {
  if (!kMangaPanelModelManifest.isVerified) {
    return const MangaPanelModelStatus(
      available: false,
      bytes: 0,
      error: 'panel model release asset is not verified',
    );
  }
  final File file = await mangaPanelModelFile();
  if (!await file.exists()) {
    return const MangaPanelModelStatus(available: false, bytes: 0);
  }
  final int bytes = await file.length();
  if (bytes != kMangaPanelModelManifest.bytes) {
    return MangaPanelModelStatus(
      available: false,
      bytes: bytes,
      error: 'model size mismatch',
    );
  }
  final String digest = await _sha256(file);
  return MangaPanelModelStatus(
    available: digest == kMangaPanelModelManifest.sha256,
    bytes: bytes,
    error: digest == kMangaPanelModelManifest.sha256
        ? null
        : 'model checksum mismatch',
  );
}

/// 模型下载时等响应头、以及两个数据块之间允许的最长停顿（整体不设限）。
const Duration kMangaPanelModelStallTimeout = Duration(seconds: 30);

/// 分镜模型在 `ModelAssetManager` 上的单飞键（一份目录一个）。
const String kMangaPanelModelAssetId = 'manga-panel';

/// 下载分镜模型（经全应用 `modelAssets` 单飞），逐块产出已收字节数。
///
/// 设置页、阅读页的高级制卡、制卡对话框三个入口都调这里，写的是同一个
/// `<模型>.part`：已在下时只挂上去（先补一条当前进度），不另起写者——单飞、
/// 「取消后等旧写者收尾再放出单飞键」都归 [ModelAssetManager]（以前这里自带一套
/// 进程级单飞表与次序信号）。**监听方取消订阅（离开页面）不停下载**；要停用
/// [cancelMangaPanelModelDownload]。[clientFactory] / [stallTimeout] 只对发起那一次生效。
Stream<int> downloadMangaPanelModel({
  HttpClient Function()? clientFactory,
  Duration stallTimeout = kMangaPanelModelStallTimeout,
  ModelAssetManager? assets,
}) => (assets ?? modelAssets)
    .ensure(
      MangaPanelModelAsset(
        clientFactory: clientFactory,
        stallTimeout: stallTimeout,
      ),
    )
    .where((ModelAssetProgress p) => p.currentItem != null)
    .map((ModelAssetProgress p) => p.receivedBytes);

/// 接回进行中的分镜模型下载（页面初始化时用，不发起下载）；没在下时为 null。
Stream<int>? attachMangaPanelModelDownload({ModelAssetManager? assets}) =>
    (assets ?? modelAssets)
        .attach(kMangaPanelModelAssetId)
        ?.where((ModelAssetProgress p) => p.currentItem != null)
        .map((ModelAssetProgress p) => p.receivedBytes);

/// 停掉分镜模型下载：强关连接、等下载体删完 `.part` 才返回。
Future<void> cancelMangaPanelModelDownload({ModelAssetManager? assets}) =>
    (assets ?? modelAssets).cancel(kMangaPanelModelAssetId);

/// 分镜模型在 `ModelAssetManager` 上的 provider：就绪判据是 [mangaPanelModelStatus]
/// （字节数 + sha256），安装是一次 HTTP 下载。
class MangaPanelModelAsset extends ModelAsset {
  MangaPanelModelAsset({
    HttpClient Function()? clientFactory,
    this.stallTimeout = kMangaPanelModelStallTimeout,
  }) : _clientFactory = clientFactory ?? createAppHttpClient;

  final HttpClient Function() _clientFactory;
  final Duration stallTimeout;

  @override
  String get id => kMangaPanelModelAssetId;

  @override
  Future<ModelAssetReadiness> readiness() async {
    final MangaPanelModelStatus status = await mangaPanelModelStatus();
    return ModelAssetReadiness(
      ready: status.available,
      totalBytes: kMangaPanelModelManifest.bytes,
    );
  }

  /// 取消立刻停（拍板台 design-nmv-fyi-tail ⑤）：取消订阅时先强关这次下载的连接，
  /// 卡在等响应头 / 等数据的下载体当场以连接错误醒来、走 finally 删 `.part`；
  /// 取消的 Future 等下载体真正退出才完成（管理器据此放出单飞键，新那次不会被旧
  /// 那次的清理删掉暂存文件）。async* 的取消只在下一次 yield 时生效，单靠
  /// cancel 要等到下一块数据或停顿超时。
  @override
  @visibleForOverriding
  Stream<ModelAssetItemProgress> install() {
    late final StreamController<ModelAssetItemProgress> out;
    HttpClient? client;
    StreamSubscription<int>? body;
    out = StreamController<ModelAssetItemProgress>(
      onListen: () {
        final HttpClient opened = client = _clientFactory();
        body =
            _downloadMangaPanelModelOnce(
              client: opened,
              stallTimeout: stallTimeout,
            ).listen(
              (int received) => out.add(
                ModelAssetItemProgress(
                  item: kMangaPanelModelManifest.fileName,
                  receivedBytes: received,
                ),
              ),
              onError: out.addError,
              onDone: () => unawaited(out.close()),
            );
      },
      onCancel: () async {
        client?.close(force: true);
        try {
          await body?.cancel();
        } on IOException {
          // 强关连接后，卡在读响应的下载体以连接错误醒来、跑完 finally（删
          // `.part`）退出：这个错误就是取消本身，不是下载失败。
        }
      },
    );
    return out.stream;
  }
}

Stream<int> _downloadMangaPanelModelOnce({
  required HttpClient client,
  Duration stallTimeout = kMangaPanelModelStallTimeout,
}) async* {
  // 连接从头到尾归这一次下载体所有：任何一步抛出都在最外层 finally 里关掉。
  // 任何失败都删掉 `.part`；连接卡住（[stallTimeout] 内一个字节都没来）以
  // [TimeoutException] 结束，不让设置页永远停在「下载中」。
  try {
    if (!kMangaPanelModelManifest.isVerified) {
      throw StateError('panel model manifest has no verified release digest');
    }
    final Directory dir = await mangaPanelModelDirectory();
    await dir.create(recursive: true);
    final File target = File(
      '${dir.path}${Platform.pathSeparator}${kMangaPanelModelManifest.fileName}',
    );
    final File part = File('${target.path}.part');
    final HttpClientRequest request = await client.getUrl(
      Uri.parse(kMangaPanelModelManifest.assetUrl),
    );
    request.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
    final HttpClientResponse response = await request.close().timeout(
      stallTimeout,
    );
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('model download HTTP ${response.statusCode}');
    }
    IOSink? sink = part.openWrite();
    bool verified = false;
    try {
      int received = 0;
      await for (final List<int> chunk in response.timeout(stallTimeout)) {
        received += chunk.length;
        if (received > kMangaPanelModelManifest.bytes!) {
          throw StateError('model exceeds manifest size');
        }
        sink.add(chunk);
        yield received;
      }
      await sink.close();
      sink = null;
      if (received != kMangaPanelModelManifest.bytes ||
          await _sha256(part) != kMangaPanelModelManifest.sha256) {
        throw StateError('downloaded panel model failed manifest validation');
      }
      verified = true;
    } finally {
      await sink?.close();
      if (!verified && await part.exists()) await part.delete();
    }
    // A retry may be replacing a corrupt file. Windows rename does not replace
    // an existing target, so remove only this verified-path target immediately
    // before the atomic move.
    if (await target.exists()) await target.delete();
    await part.rename(target.path);
    mangaPanelModelRevision++;
  } finally {
    client.close(force: true);
  }
}

/// 分镜检测模型的后端状态（供设置页与诊断直接展示实际执行后端与退回 CPU 原因）。
@immutable
class MangaPanelBackendStatus {
  const MangaPanelBackendStatus({
    required this.effective,
    this.fallbackReason,
    this.detail,
    this.missingRuntime,
  });

  final OcrExecutionProvider effective;
  final GpuFallbackReason? fallbackReason;
  final String? detail;
  final GpuRuntimeKind? missingRuntime;
}

/// 最近一次探测或建会话得出的分镜模型后端状态。
final ValueNotifier<MangaPanelBackendStatus?> mangaPanelBackendStatus =
    ValueNotifier<MangaPanelBackendStatus?>(null);

/// 纯函数：为 fp32 YOLO26n 分镜检测器挑选 ONNX EP（实测见 #5547）：
/// - CUDA（Windows 插件 EP，或 Linux 运行时内建）：load 233 ms / infer 9 ms，与 CPU 误差 0.00；
/// - Windows DirectML 有意不用，留 CPU 并标明原因：独显 infer 8 ms 比 CPU 的 22 ms 快，但建
///   会话要 2.1 s（CPU 105 ms），而桌面 FFI 后端是在调用方（UI）isolate 上同步建会话的，每次
///   开书界面都会卡住；低显存核显（Intel UHD 128 MiB）更是 load 33 s / infer 36 ms；
/// - 其余平台（macOS / iOS / Android）待真机验证，留 CPU。
({List<OcrExecutionProvider> providers, GpuFallbackReason? cpuReason})
selectMangaPanelProviders({
  required bool isWindows,
  required bool isLinux,
  required Set<OcrExecutionProvider> available,
}) {
  if (isWindows) {
    if (available.contains(OcrExecutionProvider.cuda)) {
      return (
        providers: const <OcrExecutionProvider>[
          OcrExecutionProvider.cuda,
          OcrExecutionProvider.cpu,
        ],
        cpuReason: null,
      );
    }
    return (
      providers: const <OcrExecutionProvider>[OcrExecutionProvider.cpu],
      cpuReason: available.contains(OcrExecutionProvider.directml)
          ? GpuFallbackReason.directMlNotUsed
          : null,
    );
  }
  if (isLinux && available.contains(OcrExecutionProvider.cuda)) {
    return (
      providers: const <OcrExecutionProvider>[
        OcrExecutionProvider.cuda,
        OcrExecutionProvider.cpu,
      ],
      cpuReason: null,
    );
  }
  return (
    providers: const <OcrExecutionProvider>[OcrExecutionProvider.cpu],
    cpuReason: GpuFallbackReason.platformCpuOnly,
  );
}

Future<
  ({
    List<OcrExecutionProvider> providers,
    GpuFallbackReason? cpuReason,
    String? detail,
    GpuRuntimeKind? missingRuntime,
  })
>
_resolvePanelProviders(OcrSessionFactory factory) async {
  Set<OcrExecutionProvider> available = const <OcrExecutionProvider>{};
  String? probeError;
  if (Platform.isWindows || Platform.isLinux) {
    try {
      available = await factory.availableAcceleratedProviders();
    } on Object catch (error) {
      probeError = '$error';
    }
  }
  final ({List<OcrExecutionProvider> providers, GpuFallbackReason? cpuReason})
  picked = selectMangaPanelProviders(
    isWindows: Platform.isWindows,
    isLinux: Platform.isLinux,
    available: available,
  );
  if (picked.providers.first != OcrExecutionProvider.cpu) {
    return (
      providers: picked.providers,
      cpuReason: null,
      detail: null,
      missingRuntime: null,
    );
  }
  if (picked.cpuReason == GpuFallbackReason.directMlNotUsed) {
    return (
      providers: picked.providers,
      cpuReason: picked.cpuReason,
      detail: null,
      missingRuntime: null,
    );
  }
  if (probeError != null) {
    return (
      providers: picked.providers,
      cpuReason: GpuFallbackReason.runtimeError,
      detail: probeError,
      missingRuntime: null,
    );
  }
  if (Platform.isWindows) {
    final GpuAccelerationStatus gpuStatus = await gpuAccelerationStatus();
    final (
      :GpuFallbackReason reason,
      :String? detail,
      :GpuRuntimeKind? missingRuntime,
    ) = classifyWindowsCpuFallback(
      gpuStatus,
    );
    return (
      providers: picked.providers,
      cpuReason: reason,
      detail: detail,
      missingRuntime: missingRuntime,
    );
  }
  return (
    providers: picked.providers,
    cpuReason: picked.cpuReason ?? GpuFallbackReason.platformCpuOnly,
    detail: null,
    missingRuntime: null,
  );
}

/// 探测分镜检测模型在本机将使用的后端（设置页在未打开漫画时也能展示实际后端与退回原因）。
Future<MangaPanelBackendStatus> probeMangaPanelBackendStatus() async {
  final OcrSessionFactory Function()? builder = ocrSessionFactoryBuilder;
  if (builder == null) {
    const MangaPanelBackendStatus status = MangaPanelBackendStatus(
      effective: OcrExecutionProvider.cpu,
      fallbackReason: GpuFallbackReason.platformCpuOnly,
    );
    mangaPanelBackendStatus.value = status;
    return status;
  }
  final OcrSessionFactory raw = builder();
  final OcrSessionFactory factory = isGpuRuntimeSupported
      ? GpuAwareOnnxSessionFactory(raw)
      : raw;
  final (
    :List<OcrExecutionProvider> providers,
    :GpuFallbackReason? cpuReason,
    :String? detail,
    :GpuRuntimeKind? missingRuntime,
  ) = await _resolvePanelProviders(
    factory,
  );
  final MangaPanelBackendStatus status = MangaPanelBackendStatus(
    effective: providers.first,
    fallbackReason: providers.first == OcrExecutionProvider.cpu
        ? cpuReason
        : null,
    detail: detail,
    missingRuntime: missingRuntime,
  );
  mangaPanelBackendStatus.value = status;
  return status;
}

Future<PanelDetector?> createMangaPanelDetector() async {
  final MangaPanelModelStatus status = await mangaPanelModelStatus();
  if (!status.available) return null;
  final OcrSessionFactory Function()? builder = ocrSessionFactoryBuilder;
  if (builder == null) return null;
  final OcrSessionFactory raw = builder();
  final OcrSessionFactory factory = isGpuRuntimeSupported
      ? GpuAwareOnnxSessionFactory(raw)
      : raw;
  final (
    :List<OcrExecutionProvider> providers,
    :GpuFallbackReason? cpuReason,
    :String? detail,
    :GpuRuntimeKind? missingRuntime,
  ) = await _resolvePanelProviders(
    factory,
  );
  final OcrSession session = await openMangaPanelSession(
    factory,
    (await mangaPanelModelFile()).path,
    providers: providers,
    cpuReason: cpuReason,
    detail: detail,
    missingRuntime: missingRuntime,
  );
  return OnnxPanelDetector(
    session,
    modelRevision: kMangaPanelModelManifest.revision,
  );
}

/// 建分镜会话并把实际后端写进 [mangaPanelBackendStatus]。
///
/// 落在 GPU 上的会话包一层 [_CpuFallbackSession]，并先拿一张空白输入跑一次：cuDNN 缺失 / 版本
/// 不对、显存不够这类错建会话时都不报，第一次 Run 才失败。
@visibleForTesting
Future<OcrSession> openMangaPanelSession(
  OcrSessionFactory factory,
  String modelPath, {
  required List<OcrExecutionProvider> providers,
  GpuFallbackReason? cpuReason,
  String? detail,
  GpuRuntimeKind? missingRuntime,
}) async {
  OcrProviderResolution? resolved;
  final OcrSession session = await factory.createSession(
    modelPath,
    providers: providers,
    onProviderResolved: (OcrProviderResolution r) => resolved = r,
  );
  final OcrExecutionProvider effective = resolved?.effective ?? providers.first;
  final String? failure = resolved?.fallbackReason;
  if (effective == OcrExecutionProvider.cpu) {
    mangaPanelBackendStatus.value = MangaPanelBackendStatus(
      effective: effective,
      fallbackReason: failure != null
          ? GpuFallbackReason.runtimeError
          : cpuReason,
      detail: failure ?? detail,
      missingRuntime: missingRuntime,
    );
    return session;
  }
  mangaPanelBackendStatus.value = MangaPanelBackendStatus(effective: effective);
  final _CpuFallbackSession guarded = _CpuFallbackSession(
    session,
    openCpu: () => factory.createSession(
      modelPath,
      providers: const <OcrExecutionProvider>[OcrExecutionProvider.cpu],
    ),
    onFallback: (Object error) {
      mangaPanelBackendStatus.value = MangaPanelBackendStatus(
        effective: OcrExecutionProvider.cpu,
        fallbackReason: GpuFallbackReason.runtimeError,
        detail: '$error',
      );
    },
  );
  try {
    await guarded.run(<String, OcrTensor>{
      kPanelModelInputName: OcrTensor.float32(
        Float32List(3 * kDetInputSize * kDetInputSize),
        const <int>[1, 3, kDetInputSize, kDetInputSize],
      ),
    });
  } on Object {
    await guarded.close();
    rethrow;
  }
  return guarded;
}

/// GPU 会话跑失败时换成 CPU 会话、把这次重跑一遍；之后一直用 CPU。
///
/// 调用方（[OnnxPanelDetector]）自己串行化 [run]，这里不另排队；[close] 可能与 [run] 交错
/// （翻走关书），关掉之后不再建新会话。
class _CpuFallbackSession implements OcrSession {
  _CpuFallbackSession(
    this._session, {
    required Future<OcrSession> Function() openCpu,
    required void Function(Object error) onFallback,
  }) : _openCpu = openCpu,
       _onFallback = onFallback;

  OcrSession _session;
  final Future<OcrSession> Function() _openCpu;
  final void Function(Object error) _onFallback;
  bool _onCpu = false;
  bool _closed = false;

  @override
  Future<Map<String, OcrTensor>> run(Map<String, OcrTensor> inputs) async {
    try {
      return await _session.run(inputs);
    } on Exception catch (error, stack) {
      if (_onCpu || _closed) rethrow;
      // CPU 会话也可能建不成，所以 GPU 的原因先落日志。
      ErrorLogService.instance.log('MangaPanel.gpuRun', error, stack);
      final OcrSession cpu = await _openCpu();
      if (_closed) {
        await cpu.close();
        rethrow;
      }
      final OcrSession gpu = _session;
      _session = cpu;
      _onCpu = true;
      _onFallback(error);
      await gpu.close();
      return cpu.run(inputs);
    }
  }

  @override
  Future<void> close() {
    _closed = true;
    return _session.close();
  }
}

Future<String> _sha256(File file) => ffcSha256File(file.path);

void installMangaPanelDetectorFactory() {
  mangaPanelDetectorFactory = createMangaPanelDetector;
}
