/// Windows GPU 推理环境的装配：自动检测显卡、偏好、启动时选 core、按需注册
/// CUDA。环境文件本身见 `gpu_runtime_pack.dart`。
///
/// 随包的只有最新 ORT CPU core。两条 GPU 路，**一个进程只能走一条**：
/// - CUDA：随包 core 不换，运行时注册官方 CUDA plugin EP（[activateGpuRuntime]，
///   懒触发——不用转录的人不加载约 1 GB 的 CUDA 库）；
/// - DirectML：换 core。必须在本进程任何 ORT 调用之前选中下载的 DirectML 版
///   onnxruntime.dll（[selectGpuRuntimeAtStartup]，`main()` 里调一次）。
///
/// 选哪条：偏好 [GpuRuntimePreference]（设备本地，`<数据根>/gpu_runtime/
/// preference.json`，**不进备份 / 同步**——它描述的是这台机器的显卡）。`auto`
/// 按 [detectGpuRuntime]：N 卡且驱动 / 计算能力达标走 CUDA，其它有硬件 D3D12
/// 适配器的走 DirectML，都不行留 CPU。环境在**下模型阶段**按
/// [gpuRuntimeToDownload] 一起下。
///
/// 进程里 ORT 已绑定随包 core 之后才装好 DirectML、或在 CUDA / DirectML 之间换
/// 偏好，都要重启 app 才生效（[GpuAccelerationStatus.restartRequired]）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi_asr_core/asr_core.dart' as asr;
import 'package:fushi_asr_onnx_ffi/asr_onnx_ffi.dart'
    show
        CudaDevice,
        CudaDriver,
        CudaPluginEp,
        CudaProbe,
        CudaRegistration,
        GpuAdapterInfo,
        GpuDeviceMemory,
        OrtCoreSelection,
        OrtRuntime,
        OrtRuntimeInfo,
        enumerateGpuAdapters,
        queryGpuDeviceMemory;
import 'package:fushi_compute/fushi_compute.dart' show FfcUpscaleBackend;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/asr_host/gpu_runtime_pack.dart';
import 'package:fushi/src/model_assets/app_model_assets.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 这条路只在 Windows 上有：随包 core 的替换 / CUDA 插件都是 Windows 机制。其它
/// 平台没有「GPU 环境」概念：macOS 走 CoreML / CPU，Android / iOS / Linux 走各自
/// 随包的 ORT，都不下载任何东西。（环境清单只有 win-x64 的 DLL——Windows 只发
/// x64；将来出 ARM64 原生包时要补 win-arm64 清单。）
bool get isGpuRuntimeSupported => Platform.isWindows;

/// CUDA 13 要求的最低驱动（`cuDriverGetVersion`，13000 = 13.0，R580 起）。
const int kCudaMinDriverVersion = 13000;

/// CUDA 13 支持的最低计算能力（Turing，sm_75）。
const int kCudaMinSmVersion = 75;

/// 判别独立显卡与低显存核显（例如 Intel UHD 128 MiB）的专用显存阈值。
///
/// 真机实测（Intel UHD Graphics 128 MiB）：DirectML 加载 YOLO26n 耗时 33 s、推理 36 ms
/// （CPU 仅 105 ms / 22 ms）；ArtCNN / Beat This! / Swin 均慢于 CPU。
const int kDiscreteGpuMinDedicatedBytes = 512 * 1024 * 1024;

/// 为什么本机某项 GPU 加速不可用（供设置页与各功能 UI 精确说明原因与修法）。
enum GpuIneligibleReason {
  /// 满足条件（或用户主动关闭）。
  none,

  /// 检测到 NVIDIA 显卡，但驱动支持的 CUDA 版本低于 13.0（需 R580+ 驱动）。
  nvidiaDriverTooOld,

  /// 检测到 NVIDIA 显卡且驱动够新，但显卡架构低于 Turing（sm_75 / RTX 20 系）。
  nvidiaGpuTooOld,

  /// 用户显式选择 CUDA，但未检测到 NVIDIA 显卡。
  noNvidiaGpu,

  /// 驱动探测本身出错（例如 nvcuda.dll 加载或 cuInit 异常）。
  cudaProbeFailed,

  /// 没有可用的硬件 D3D12 显卡（仅有软件渲染器 WARP）。
  noHardwareAdapter,
}

/// GPU 不可用的结构化诊断（纯值类型）。
@immutable
class GpuIneligibilityDiagnosis {
  const GpuIneligibilityDiagnosis({
    required this.reason,
    this.deviceName,
    this.driverCudaVersion,
    this.maxSmVersion,
    this.probeError,
  });

  static const GpuIneligibilityDiagnosis eligible = GpuIneligibilityDiagnosis(
    reason: GpuIneligibleReason.none,
  );

  final GpuIneligibleReason reason;
  final String? deviceName;

  /// `cuDriverGetVersion` 原始值（例如 12080 表示 CUDA 12.8）。
  final int? driverCudaVersion;

  /// 检测到的最高计算能力 ×10（例如 61 表示 6.1）。
  final int? maxSmVersion;
  final String? probeError;

  /// 将 [driverCudaVersion] 格式化为 `12.8`；未知为 null。
  String? get driverCudaVersionLabel {
    final int? v = driverCudaVersion;
    if (v == null || v <= 0) return null;
    return '${v ~/ 1000}.${(v % 1000) ~/ 10}';
  }

  /// 将 [maxSmVersion] 格式化为 `6.1`；未知为 null。
  String? get maxSmLabel {
    final int? sm = maxSmVersion;
    if (sm == null || sm <= 0) return null;
    return '${sm ~/ 10}.${sm % 10}';
  }
}

/// 这台机器的显卡 / 驱动能不能跑 CUDA 13。
bool isCudaEligible(CudaProbe probe) {
  final int? driver = probe.driverVersion;
  if (driver == null || driver < kCudaMinDriverVersion) return false;
  return probe.devices.any((CudaDevice d) => d.smVersion >= kCudaMinSmVersion);
}

/// 诊断这台机器为什么跑不了 CUDA 13（即使自动档退回了 DirectML 也能给用户指明升级驱动可提速）。
GpuIneligibilityDiagnosis diagnoseCudaIneligibility(GpuDetection detection) {
  if (detection.cudaEligible) return GpuIneligibilityDiagnosis.eligible;
  final CudaProbe probe = detection.cuda;
  if (probe.devices.isNotEmpty) {
    final CudaDevice best = probe.devices.reduce(
      (CudaDevice a, CudaDevice b) => a.smVersion >= b.smVersion ? a : b,
    );
    final int? driver = probe.driverVersion;
    if (driver == null || driver < kCudaMinDriverVersion) {
      return GpuIneligibilityDiagnosis(
        reason: GpuIneligibleReason.nvidiaDriverTooOld,
        deviceName: best.name,
        driverCudaVersion: driver,
        maxSmVersion: best.smVersion,
      );
    }
    return GpuIneligibilityDiagnosis(
      reason: GpuIneligibleReason.nvidiaGpuTooOld,
      deviceName: best.name,
      driverCudaVersion: driver,
      maxSmVersion: best.smVersion,
    );
  }
  final int? driver = probe.driverVersion;
  if (driver != null && driver < kCudaMinDriverVersion) {
    return GpuIneligibilityDiagnosis(
      reason: GpuIneligibleReason.nvidiaDriverTooOld,
      driverCudaVersion: driver,
    );
  }
  if (probe.error != null && probe.error!.isNotEmpty) {
    // 没装 NVIDIA 驱动时 nvcuda.dll 打不开是正常现象（A 卡 / 核显机），不算驱动报错。
    final String lower = probe.error!.toLowerCase();
    final bool missingDll =
        lower.contains('nvcuda') &&
        (lower.contains('not found') ||
            lower.contains('cannot open') ||
            lower.contains('找不到') ||
            lower.contains('126'));
    if (!missingDll) {
      return GpuIneligibilityDiagnosis(
        reason: GpuIneligibleReason.cudaProbeFailed,
        probeError: probe.error,
      );
    }
  }
  return const GpuIneligibilityDiagnosis(
    reason: GpuIneligibleReason.noNvidiaGpu,
  );
}

/// 诊断「为什么在当前 [preference] 下没有可用 GPU 环境」。
GpuIneligibilityDiagnosis diagnoseGpuIneligibility(
  GpuRuntimePreference preference,
  GpuDetection detection,
) {
  if (preference == GpuRuntimePreference.off) {
    return GpuIneligibilityDiagnosis.eligible;
  }
  if (resolveGpuRuntime(preference, detection) != null) {
    return GpuIneligibilityDiagnosis.eligible;
  }
  return switch (preference) {
    GpuRuntimePreference.cuda => diagnoseCudaIneligibility(detection),
    GpuRuntimePreference.directml => const GpuIneligibilityDiagnosis(
      reason: GpuIneligibleReason.noHardwareAdapter,
    ),
    GpuRuntimePreference.auto =>
      detection.cuda.devices.isNotEmpty
          ? diagnoseCudaIneligibility(detection)
          : const GpuIneligibilityDiagnosis(
              reason: GpuIneligibleReason.noHardwareAdapter,
            ),
    GpuRuntimePreference.off => GpuIneligibilityDiagnosis.eligible,
  };
}

/// 跨功能统一的「为什么退回 CPU（未用上 GPU）」原因分类。
enum GpuFallbackReason {
  /// 用户在设置里把 GPU 加速关了。
  preferenceOff,

  /// 对应的 GPU 加速运行时（CUDA / DirectML）还没下载。
  runtimeNotInstalled,

  /// GPU 运行时已装好或切换了偏好，但本进程已绑定旧 ORT core，重启 app 后生效。
  restartRequired,

  /// NVIDIA 驱动太旧（需 580+ / CUDA 13.0+）。
  nvidiaDriverTooOld,

  /// NVIDIA 显卡架构太旧（需 Turing / RTX 20 系及以上）。
  nvidiaGpuTooOld,

  /// 显式选了 CUDA 但没有 NVIDIA 显卡。
  noNvidiaGpu,

  /// 系统没有可用的硬件显卡（仅有软件渲染器 WARP）。
  noHardwareAdapter,

  /// 装了 DirectML，但这项功能有意不用它（漫画分镜：DirectML 建一次会话要两秒，而会话是在
  /// UI isolate 上同步建的）。
  directMlNotUsed,

  /// GPU 运行时注册 / 选 core / 建会话失败，自动退回 CPU（详情见 detail）。
  runtimeError,

  /// 当前平台随包只有 CPU ORT，或该平台 GPU EP 尚未通过真机验证。
  platformCpuOnly,
}

/// 本进程给原生计算库（`fushi_compute`：漫画超分、音乐分析）解析出的 ORT 与后端。
@immutable
class ComputeOnnxRuntime {
  const ComputeOnnxRuntime({
    required this.ortPath,
    required this.gpuBackend,
    this.cpuReason,
    this.detail,
    this.missingRuntime,
  });

  /// onnxruntime 动态库路径；null = 从本进程符号找（Apple 静态链接）。
  final String? ortPath;

  /// 首选加速后端（引擎启动后再核它是否可用）；null = 走 CPU。
  final FfcUpscaleBackend? gpuBackend;

  /// [gpuBackend] 为 null 时为什么走 CPU（供 UI 直接提示，不静默）。
  final GpuFallbackReason? cpuReason;

  /// 补充诊断（驱动版本、显卡名、注册错误等）。
  final String? detail;

  /// [cpuReason] 为 [GpuFallbackReason.runtimeNotInstalled] 或
  /// [GpuFallbackReason.restartRequired] 时对应的环境种类。
  final GpuRuntimeKind? missingRuntime;
}

/// 用户对 GPU 环境的选择。
enum GpuRuntimePreference {
  /// 按显卡自动挑（默认）。
  auto,
  cuda,
  directml,

  /// 不下也不用任何 GPU 环境。
  off,
}

/// 显卡检测结果（只问驱动 / DXGI，不绑定 ORT）。
class GpuDetection {
  const GpuDetection({
    required this.cuda,
    required this.hasHardwareAdapter,
    this.adapterName,
    this.adapterDedicatedBytes,
  });

  final CudaProbe cuda;

  /// DXGI 存在硬件适配器（不是 WARP / Basic Render）。
  final bool hasHardwareAdapter;

  /// 首选硬件 DXGI 适配器名（用于诊断展示；未知为 null）。
  final String? adapterName;

  /// 首选硬件 DXGI 适配器的专用显存字节数（核显通常 ≤ 128 MiB，独显 ≥ 2 GiB）。
  final int? adapterDedicatedBytes;

  bool get cudaEligible => isCudaEligible(cuda);

  /// 首选 DirectML 适配器是不是低显存核显（< 512 MiB 专用显存）。
  bool get isLowVramIntegratedDirectMlAdapter =>
      adapterDedicatedBytes != null &&
      adapterDedicatedBytes! < kDiscreteGpuMinDedicatedBytes;
}

/// 自动档挑哪种环境；null = 留 CPU。
GpuRuntimeKind? detectGpuRuntime(GpuDetection detection) {
  if (detection.cudaEligible) return GpuRuntimeKind.cuda;
  if (detection.hasHardwareAdapter) return GpuRuntimeKind.directml;
  return null;
}

/// 偏好 + 检测 → 该用（该下）哪种环境；null = 不用。显式选了 CUDA 但显卡不达标
/// 时也是 null（不下一个跑不起来的 1 GB 包）。
GpuRuntimeKind? resolveGpuRuntime(
  GpuRuntimePreference preference,
  GpuDetection detection,
) => switch (preference) {
  GpuRuntimePreference.auto => detectGpuRuntime(detection),
  GpuRuntimePreference.cuda =>
    detection.cudaEligible ? GpuRuntimeKind.cuda : null,
  GpuRuntimePreference.directml =>
    detection.hasHardwareAdapter ? GpuRuntimeKind.directml : null,
  GpuRuntimePreference.off => null,
};

/// 本进程启动时实际该用的环境（只在已装好的里挑）；null = CPU。
///
/// 目标环境（[resolveGpuRuntime]）装好了就用它。自动档下目标没装、但 DirectML
/// 装了，先用 DirectML：N 卡老用户自动补的是 15 MB 的 DirectML（见
/// [backfillGpuRuntimeForExistingModels]），约 0.9 GB 的 CUDA 要用户自己点。
GpuRuntimeKind? effectiveGpuRuntime(
  GpuRuntimePreference preference,
  GpuDetection detection,
  Set<GpuRuntimeKind> installed,
) {
  final GpuRuntimeKind? target = resolveGpuRuntime(preference, detection);
  if (target != null && installed.contains(target)) return target;
  if (preference == GpuRuntimePreference.auto &&
      detection.hasHardwareAdapter &&
      installed.contains(GpuRuntimeKind.directml)) {
    return GpuRuntimeKind.directml;
  }
  return null;
}

/// 已装好的环境。
Future<Set<GpuRuntimeKind>> installedGpuRuntimes() async => <GpuRuntimeKind>{
  for (final GpuRuntimeKind k in GpuRuntimeKind.values)
    if ((await gpuRuntimeStore(k)).isReady) k,
};

Future<GpuRuntimeKind?> _effective() async => effectiveGpuRuntime(
  await readGpuRuntimePreference(),
  await detectGpu(),
  await installedGpuRuntimes(),
);

/// `<数据根>/gpu_runtime`。
Future<Directory> _gpuRuntimeDirectory() async {
  final Directory support = await AppPaths.supportRootDirectory();
  return Directory(AppStorageArea.gpuRuntime.pathUnder(support.path));
}

/// 某种环境的磁盘安装。
Future<GpuRuntimeStore> gpuRuntimeStore(GpuRuntimeKind kind) async =>
    GpuRuntimeStore(
      await _gpuRuntimeDirectory(),
      gpuRuntimeEnvironmentOf(kind),
    );

/// 读偏好；文件缺失 / 损坏按 [GpuRuntimePreference.auto]。
Future<GpuRuntimePreference> readGpuRuntimePreference() async {
  try {
    final File f = File(
      p.join((await _gpuRuntimeDirectory()).path, _kPrefFile),
    );
    if (!await f.exists()) return GpuRuntimePreference.auto;
    final Object? json = jsonDecode(await f.readAsString());
    final Object? name = json is Map ? json['preference'] : null;
    return GpuRuntimePreference.values.firstWhere(
      (GpuRuntimePreference v) => v.name == name,
      orElse: () => GpuRuntimePreference.auto,
    );
  } on Object catch (error) {
    debugPrint('[Fushi] GPU runtime preference unreadable: $error');
    return GpuRuntimePreference.auto;
  }
}

/// 写偏好（下次启动生效；CUDA 若本进程还没注册，下次用到时就按新偏好走）。
Future<void> writeGpuRuntimePreference(GpuRuntimePreference preference) async {
  final Directory root = await _gpuRuntimeDirectory();
  await root.create(recursive: true);
  await File(
    p.join(root.path, _kPrefFile),
  ).writeAsString(jsonEncode(<String, String>{'preference': preference.name}));
}

const String _kPrefFile = 'preference.json';

GpuDetection? _detection;

/// 检测显卡（每进程一次；驱动 / DXGI 查询失败按「没有」处理并记日志）。
///
/// 两项查询都是同步 FFI（`nvcuda.dll` 的 `cuInit` 首次可达百毫秒级、DXGI 枚举
/// 适配器），放后台 isolate 跑，不卡 UI。两者都不绑定 ORT core，所以在
/// [selectGpuRuntimeAtStartup] 之前调也不会占住随包 core。
Future<GpuDetection> detectGpu() async {
  final GpuDetection? cached = _detection;
  if (cached != null) return cached;
  CudaProbe cuda;
  try {
    cuda = await runIsolateWithRoots<CudaProbe>(CudaDriver.probe);
  } on Object catch (error) {
    cuda = CudaProbe(
      driverVersion: null,
      devices: const <CudaDevice>[],
      error: '$error',
    );
  }
  bool hardware = false;
  String? adapterName;
  int? adapterDedicatedBytes;
  try {
    final ({bool hardware, String? name, int? dedicatedBytes}) dxgi =
        await runIsolateWithRoots<
          ({bool hardware, String? name, int? dedicatedBytes})
        >(() {
          final List<GpuAdapterInfo> adapters = enumerateGpuAdapters();
          for (final GpuAdapterInfo a in adapters) {
            if (!a.isSoftware) {
              return (
                hardware: true,
                name: a.description,
                dedicatedBytes: a.dedicatedVideoMemory,
              );
            }
          }
          final GpuDeviceMemory? info = queryGpuDeviceMemory();
          if (info != null && !info.isSoftware) {
            return (
              hardware: true,
              name: info.adapter.description,
              dedicatedBytes: info.adapter.dedicatedVideoMemory,
            );
          }
          return (hardware: false, name: null, dedicatedBytes: null);
        });
    hardware = dxgi.hardware;
    adapterName = dxgi.name;
    adapterDedicatedBytes = dxgi.dedicatedBytes;
  } on Object catch (error) {
    debugPrint('[Fushi] DXGI adapter query failed: $error');
  }
  final GpuDetection detection = GpuDetection(
    cuda: cuda,
    hasHardwareAdapter: hardware,
    adapterName: adapterName,
    adapterDedicatedBytes: adapterDedicatedBytes,
  );
  debugPrint(
    '[Fushi] GPU detection: cuda=$cuda hardwareAdapter=$hardware '
    'adapter=$adapterName dedicated=${adapterDedicatedBytes == null ? null : '${adapterDedicatedBytes ~/ (1024 * 1024)}MiB'} '
    '-> ${detectGpuRuntime(detection)?.name ?? 'cpu'}',
  );
  return _detection = detection;
}

/// 下模型阶段该一起下的环境；null = 不需要（非 Windows / 偏好关 / 显卡不行 /
/// 已装好）。别处正在装同一种时照样给出——经 `modelAssets` 装会挂到那份上。
Future<GpuRuntimeStore?> gpuRuntimeToDownload() async {
  if (!isGpuRuntimeSupported) return null;
  final GpuRuntimeKind? kind = resolveGpuRuntime(
    await readGpuRuntimePreference(),
    await detectGpu(),
  );
  if (kind == null) return null;
  final GpuRuntimeStore store = await gpuRuntimeStore(kind);
  return store.isReady ? null : store;
}

/// UI 用的 [gpuRuntimeToDownload]：按 `defaultTargetPlatform` 门控（widget 测试
/// 跑在 Windows 宿主上也不会去碰驱动 / 数据根），查询失败按「不需要」——GPU
/// 环境只是加速，不能拦住模型下载。
Future<GpuRuntimeStore?> gpuRuntimeToDownloadForUi() async {
  if (defaultTargetPlatform != TargetPlatform.windows ||
      !isGpuRuntimeSupported) {
    return null;
  }
  try {
    return await gpuRuntimeToDownload();
  } on Object catch (error) {
    debugPrint('[Fushi] GPU runtime download check failed: $error');
    return null;
  }
}

/// 转录弹层用：模型已就绪、但这台机器该用的 GPU 环境还没装时给的提示。
class GpuRuntimeOffer {
  const GpuRuntimeOffer({required this.store, required this.effective});

  /// 建议下载的环境。
  final GpuRuntimeStore store;

  /// 不下载的话本进程会用的环境；null = CPU。
  final GpuRuntimeKind? effective;
}

/// 有没有该补的 GPU 环境（[gpuRuntimeToDownload]），连同不补时的现状。
Future<GpuRuntimeOffer?> gpuRuntimeOffer() async {
  final GpuRuntimeStore? store = await gpuRuntimeToDownload();
  if (store == null) return null;
  return GpuRuntimeOffer(store: store, effective: await _effective());
}

/// 一种 GPU 运行时环境在 `ModelAssetManager` 上的 provider：就绪判据是环境自己的
/// marker + 逐成员字节数（[GpuRuntimeStore.isReady]），安装是逐成员 Range 取压缩
/// 数据、解压核 sha256（[GpuRuntimeStore.install]），装好后调
/// [onGpuRuntimeInstalled] 激活。
///
/// 单飞归管理器（老用户的后台补下、转录弹层、设置页可能同时触发，两个写者会写坏
/// 同一个 `.deflate.part`）——以前这里另有一个 `_installing` 集合，同种已在装时
/// 直接抛错，现在第二个调用方挂到同一份安装上看进度。
class GpuRuntimeAsset extends ModelAsset {
  GpuRuntimeAsset(this.store);

  final GpuRuntimeStore store;

  /// 单飞键：一种环境一个目录。
  static String idOf(GpuRuntimeKind kind) => 'gpu-runtime:${kind.name}';

  @override
  String get id => idOf(store.environment.kind);

  @override
  Future<ModelAssetReadiness> readiness() async => ModelAssetReadiness(
    ready: store.isReady,
    // 安装只报还没落位的成员（已落位的跳过），总量与它同口径。
    totalBytes: store.pendingDownloadBytes,
  );

  /// 安装失败只以错误结束，**不**调 [onGpuRuntimeInstalled]：`yield*` 把内层错误
  /// 当事件转发、生成器照常往下走，不记下失败的话一次失败的安装也会去激活环境。
  @override
  @visibleForOverriding
  Stream<ModelAssetItemProgress> install() async* {
    bool failed = false;
    yield* store
        .install()
        .where(
          (GpuRuntimeInstallProgress p) =>
              p.phase != GpuRuntimeInstallPhase.done,
        )
        .map(
          (GpuRuntimeInstallProgress p) => ModelAssetItemProgress(
            item: p.fileName ?? '',
            receivedBytes: p.memberReceived,
          ),
        )
        .handleError((Object error, StackTrace stack) {
          failed = true;
          debugPrint('[Fushi] GPU runtime install failed: $error');
          Error.throwWithStackTrace(error, stack);
        });
    if (failed) return;
    await onGpuRuntimeInstalled(store.environment.kind);
  }
}

/// 纯函数：老用户该不该后台补下 DirectML（15 MB，不打扰用户）。
///
/// 语音模型：以前靠随包的 DirectML 跑 GPU，不补就会悄悄掉到 CPU，所以只要有硬件显卡
/// 就补。[hasOtherGpuModel]（漫画超分）没有这段历史，而低显存核显上 DirectML 比 CPU
/// 还慢（[kDiscreteGpuMinDedicatedBytes] 的实测）：只有它、又是这种核显时不补。
///
/// 显式选了 CUDA 的不补：约 0.9 GB 的下载要用户在转录弹层 / 设置里自己点。
bool shouldBackfillDirectMl({
  required GpuRuntimePreference preference,
  required GpuDetection detection,
  required bool hasSpeechModel,
  required bool hasOtherGpuModel,
}) {
  if (preference == GpuRuntimePreference.off ||
      preference == GpuRuntimePreference.cuda) {
    return false;
  }
  if (!detection.hasHardwareAdapter) return false;
  if (hasSpeechModel) return true;
  return hasOtherGpuModel && !detection.isLowVramIntegratedDirectMlAdapter;
}

/// 老用户补齐：已经下过模型的人不会再经过「下模型阶段」。本机还没有任何能用的 GPU
/// 环境、且 [shouldBackfillDirectMl] 答真时，后台补下 DirectML。
///
/// 下完时本进程若还没碰过 ORT 就当场换 core；否则下次启动生效。失败只记日志
/// （设置页可重试）。
Future<void> backfillGpuRuntimeForExistingModels({
  required Future<bool> Function() hasSpeechModel,
  required Future<bool> Function() hasOtherGpuModel,
}) async {
  if (!isGpuRuntimeSupported) return;
  try {
    final bool speech = await hasSpeechModel();
    final bool other = await hasOtherGpuModel();
    if (!speech && !other) return;
    if (!shouldBackfillDirectMl(
      preference: await readGpuRuntimePreference(),
      detection: await detectGpu(),
      hasSpeechModel: speech,
      hasOtherGpuModel: other,
    )) {
      return;
    }
    if (await _effective() != null) return;
    final GpuRuntimeStore store = await gpuRuntimeStore(
      GpuRuntimeKind.directml,
    );
    if (store.isReady) return;
    debugPrint('[Fushi] backfilling DirectML runtime for an existing model');
    await modelAssets.ensure(GpuRuntimeAsset(store)).drain<void>();
  } on Object catch (error) {
    debugPrint('[Fushi] DirectML runtime backfill failed: $error');
  }
}

/// `main()` 里、任何 ORT 调用之前调一次：该用 DirectML（[effectiveGpuRuntime]）
/// 时让本进程用下载的 DirectML core。失败（文件被删、加载不了）安静地留在随包
/// core，原因进日志与 [GpuAccelerationStatus]。
Future<void> selectGpuRuntimeAtStartup() async {
  if (!isGpuRuntimeSupported) return;
  try {
    if (await _effective() != GpuRuntimeKind.directml) return;
    await _selectDirectMl();
  } on Object catch (error) {
    debugPrint('[Fushi] DirectML core selection failed: $error');
    _selectError = '$error';
  }
}

String? _selectError;

/// 选中已装好的 DirectML core。ORT 尚未绑定时立即生效（刚下完也一样）；已绑定
/// 随包 core 则返回失败，需重启。
Future<OrtCoreSelection?> _selectDirectMl() async {
  final GpuRuntimeStore store = await gpuRuntimeStore(GpuRuntimeKind.directml);
  if (!store.isReady) return null;
  final OrtCoreSelection selection = OrtRuntime.selectCore(store.ortCorePath);
  debugPrint('[Fushi] DirectML core selection: $selection');
  _selectError = selection.ok ? null : selection.error;
  return selection;
}

/// 环境刚装好时调：该用 DirectML 且能立即生效就选上（本进程还没碰过 ORT）；
/// CUDA 清掉「没装」的缓存结论，下次用到时注册。
Future<void> onGpuRuntimeInstalled(GpuRuntimeKind kind) async {
  _activation = null;
  if (kind == GpuRuntimeKind.directml &&
      await _effective() == GpuRuntimeKind.directml) {
    final OrtRuntimeInfo info = OrtRuntime.runtimeInfo();
    if (!info.loaded) await _selectDirectMl();
  }
}

Future<CudaRegistration?>? _activation;

/// 在探测 EP / 建会话之前调（每进程一次）：偏好落在 CUDA、环境就绪、本进程用的
/// 是随包 core 时，注册 CUDA 插件 EP。返回 null = 没走到注册。CUDA 环境没装时
/// 不缓存结论：下载完成后再调就会注册。注册成功 ≠ 能跑：cuDNN 不对时第一次 Run
/// 才失败，那道兜底在引擎装载的健康检查里（`AsrEngineLoader.load`）。
Future<CudaRegistration?> activateGpuRuntime() => _activation ??= _activate();

/// 原生引擎（`fushi_compute`）对 CUDA 插件的占位，进程级、拿到就持有到进程结束。
///
/// `CudaPluginEp` 在最后一个**记过账**的 CUDA 会话关闭 60 秒后卸掉插件库并重置显卡主
/// 上下文。Rust 的会话直接挂共享 `OrtEnv` 里的设备、不进那本账，且超分引擎跨书留着会话：
/// 不占位的话，别处（转录、分镜）的会话一关，插件就会在它脚下被卸掉。Rust 何时丢会话
/// Dart 看不见，所以不归还——代价是用过一次之后本进程不再空闲回收显存。
class NativeCudaLease {
  /// [acquire] 占一个位：true = 占到；false = 没注册过；抛错 = 插件装不回来。
  NativeCudaLease(this._acquire);

  final bool Function() _acquire;
  bool _held = false;

  /// 占位（已占着就什么也不做）。返回 null = 占着；否则是拿不到的原因。
  String? ensureHeld() {
    if (_held) return null;
    try {
      _held = _acquire();
      return _held ? null : 'CUDA execution provider is not registered';
    } on Exception catch (error) {
      return '$error';
    }
  }
}

final NativeCudaLease _nativeCudaLease = NativeCudaLease(
  () => CudaPluginEp.acquireLease() != null,
);

/// 把 [runtime] 真正交给原生引擎之前调：后端是 CUDA 就先占住插件（被空闲回收卸掉了会
/// 重装），占不到改成走 CPU 并带上原因。其余后端原样返回。
///
/// **只在要跑模型时调**，查状态（[resolveComputeOnnxRuntime]）不调：占位会把插件和显存
/// 留到进程结束。非 Windows 的 CUDA 是 ORT 内建 EP，没有插件、也不会被回收。
ComputeOnnxRuntime claimForNativeEngine(
  ComputeOnnxRuntime runtime, {
  NativeCudaLease? lease,
}) {
  if (runtime.gpuBackend != FfcUpscaleBackend.cuda) return runtime;
  if (lease == null && !isGpuRuntimeSupported) return runtime;
  final String? refused = (lease ?? _nativeCudaLease).ensureHeld();
  if (refused == null) return runtime;
  debugPrint('[Fushi] CUDA lease for native engine refused: $refused');
  return ComputeOnnxRuntime(
    ortPath: runtime.ortPath,
    gpuBackend: null,
    cpuReason: GpuFallbackReason.runtimeError,
    detail: refused,
  );
}

/// 纯函数：根据 Windows GPU 状态算出退回 CPU 的精确原因（供超分 / 音频分析 / 分镜 / 设置页共用）。
({GpuFallbackReason reason, String? detail, GpuRuntimeKind? missingRuntime})
classifyWindowsCpuFallback(GpuAccelerationStatus status) {
  if (status.preference == GpuRuntimePreference.off) {
    return (
      reason: GpuFallbackReason.preferenceOff,
      detail: null,
      missingRuntime: null,
    );
  }
  if (status.error != null) {
    return (
      reason: GpuFallbackReason.runtimeError,
      detail: status.error,
      missingRuntime: status.effective ?? status.target,
    );
  }
  if (status.restartRequired) {
    return (
      reason: GpuFallbackReason.restartRequired,
      detail: null,
      missingRuntime: status.effective,
    );
  }
  if (status.target != null && !status.targetInstalled) {
    return (
      reason: GpuFallbackReason.runtimeNotInstalled,
      detail: null,
      missingRuntime: status.target,
    );
  }
  final GpuDetection? detection = status.detection;
  if (detection != null) {
    final GpuIneligibilityDiagnosis diag = diagnoseGpuIneligibility(
      status.preference,
      detection,
    );
    return switch (diag.reason) {
      GpuIneligibleReason.nvidiaDriverTooOld => (
        reason: GpuFallbackReason.nvidiaDriverTooOld,
        detail: diag.driverCudaVersionLabel,
        missingRuntime: null,
      ),
      GpuIneligibleReason.nvidiaGpuTooOld => (
        reason: GpuFallbackReason.nvidiaGpuTooOld,
        detail: diag.maxSmLabel,
        missingRuntime: null,
      ),
      GpuIneligibleReason.noNvidiaGpu => (
        reason: GpuFallbackReason.noNvidiaGpu,
        detail: null,
        missingRuntime: null,
      ),
      GpuIneligibleReason.cudaProbeFailed => (
        reason: GpuFallbackReason.runtimeError,
        detail: diag.probeError,
        missingRuntime: null,
      ),
      GpuIneligibleReason.noHardwareAdapter || GpuIneligibleReason.none => (
        reason: GpuFallbackReason.noHardwareAdapter,
        detail: null,
        missingRuntime: null,
      ),
    };
  }
  return (
    reason: GpuFallbackReason.noHardwareAdapter,
    detail: null,
    missingRuntime: null,
  );
}

/// 纯函数：解析 Linux 上本进程应该交给 `fushi_compute` dlopen 的 ORT 路径。
///
/// `fushi/linux/onnxruntime.cmake` 把随包库装在 `<exe>/lib/libonnxruntime.so.1`
/// （不是裸名 `libonnxruntime.so`）。复用与 `OrtRuntime.resolveLibraryCandidates`
/// 相同的候选顺序：已绑定 > `ASR_ONNXRUNTIME_LIB` > `<exe>/libonnxruntime.so` >
/// `<exe>/lib/libonnxruntime.so.1` > 裸名 `libonnxruntime.so.1`。
String resolveLinuxOrtLibraryPath({
  String? boundPath,
  Map<String, String>? environment,
  String? executablePath,
  bool Function(String path)? fileExists,
}) {
  if (boundPath != null && boundPath.isNotEmpty) return boundPath;
  final bool Function(String) exists =
      fileExists ?? (String path) => File(path).existsSync();
  final List<String> candidates = OrtRuntime.resolveLibraryCandidates(
    environment: environment,
    executablePath: executablePath,
    hostOs: 'linux',
  );
  for (final String candidate in candidates) {
    if (candidate.contains('/') && exists(candidate)) return candidate;
  }
  return 'libonnxruntime.so.1';
}

/// 统一解析本平台的 ORT 动态库与原生计算库（漫画超分、音乐分析）的首选加速后端。
///
/// 只查不占：要拿结果去跑模型的调用方再过一道 [claimForNativeEngine]。
///
/// - **Windows**：若启动时选中了 DirectML core 走 DirectML，若 CUDA 插件注册过走 CUDA（此刻
///   可能已被空闲回收，占位时重装），否则走 CPU 并附精确原因（未下载 / 需重启 / 驱动太旧 / 无独显等）。
/// - **Linux**：按 `resolveLinuxOrtLibraryPath` 找 `<exe>/lib/libonnxruntime.so.1`（或
///   `ASR_ONNXRUNTIME_LIB`）；若该 ORT 内建了 CUDA EP 则用 CUDA，否则标注随包仅 CPU。
/// - **macOS / iOS**：`ortPath = null`（本进程静态链接符号）+ CoreML。
/// - **Android**：`libonnxruntime.so` + CPU（XNNPACK/NNAPI 未真机验证，标注 platformCpuOnly）。
Future<ComputeOnnxRuntime?> resolveComputeOnnxRuntime() async {
  if (Platform.isWindows) {
    final GpuAccelerationStatus status = await gpuAccelerationStatus();
    final OrtRuntimeInfo info = OrtRuntime.runtimeInfo();
    final String bundledPath = p.join(
      File(Platform.resolvedExecutable).parent.path,
      'onnxruntime.dll',
    );
    if (info.selectedPath.isNotEmpty) {
      return ComputeOnnxRuntime(
        ortPath: info.selectedPath,
        gpuBackend: FfcUpscaleBackend.directMl,
      );
    }
    final String ortPath = info.boundPath.isNotEmpty
        ? info.boundPath
        : bundledPath;
    if (status.active == GpuRuntimeKind.cuda) {
      return ComputeOnnxRuntime(
        ortPath: ortPath,
        gpuBackend: FfcUpscaleBackend.cuda,
      );
    }
    final (
      :GpuFallbackReason reason,
      :String? detail,
      :GpuRuntimeKind? missingRuntime,
    ) = classifyWindowsCpuFallback(
      status,
    );
    return ComputeOnnxRuntime(
      ortPath: ortPath,
      gpuBackend: null,
      cpuReason: reason,
      detail: detail,
      missingRuntime: missingRuntime,
    );
  }
  if (Platform.isMacOS || Platform.isIOS) {
    return const ComputeOnnxRuntime(
      ortPath: null,
      gpuBackend: FfcUpscaleBackend.coreMl,
    );
  }
  if (Platform.isAndroid) {
    return const ComputeOnnxRuntime(
      ortPath: 'libonnxruntime.so',
      gpuBackend: null,
      cpuReason: GpuFallbackReason.platformCpuOnly,
    );
  }
  if (Platform.isLinux) {
    final String ortPath = resolveLinuxOrtLibraryPath(
      boundPath: OrtRuntime.runtimeInfo().boundPath,
    );
    final bool hasCustomOrt =
        (Platform.environment['ASR_ONNXRUNTIME_LIB'] ?? '').trim().isNotEmpty;
    return ComputeOnnxRuntime(
      ortPath: ortPath,
      // 随包 Linux ORT 只有 CPU；用户经 ASR_ONNXRUNTIME_LIB 注入了 GPU 版 ORT 时尝试 CUDA。
      gpuBackend: hasCustomOrt ? FfcUpscaleBackend.cuda : null,
      cpuReason: hasCustomOrt ? null : GpuFallbackReason.platformCpuOnly,
    );
  }
  return null;
}

Future<CudaRegistration?> _activate() async {
  if (!isGpuRuntimeSupported) return null;
  try {
    if (await _effective() != GpuRuntimeKind.cuda) {
      // 没装 CUDA 时不缓存结论：下载完成后再调就会注册。
      _activation = null;
      return null;
    }
    final GpuRuntimeStore store = await gpuRuntimeStore(GpuRuntimeKind.cuda);
    final OrtRuntimeInfo info = OrtRuntime.runtimeInfo();
    if (info.selectedPath.isNotEmpty) {
      // 本进程用的是 DirectML core：CUDA 插件要与随包 core 同一 revision。
      return null;
    }
    final CudaRegistration registration = CudaPluginEp.register(store.dir.path);
    debugPrint('[Fushi] CUDA runtime registration: $registration');
    return registration;
  } on Object catch (error) {
    // 注册失败不能拦住转录——留在 CPU。原因进日志，设置页从
    // [gpuAccelerationStatus] 读到的是「未生效」。
    debugPrint('[Fushi] CUDA runtime registration failed: $error');
    _activation = null;
    return CudaRegistration(ok: false, deviceCount: 0, error: '$error');
  }
}

/// 本进程 GPU 环境的当前状态（设置页展示用）。
class GpuAccelerationStatus {
  const GpuAccelerationStatus({
    required this.supportedPlatform,
    required this.preference,
    this.detection,
    this.target,
    this.effective,
    this.installed = const <GpuRuntimeKind>{},
    this.active,
    this.error,
  });

  /// 只有 Windows 有这条路。
  final bool supportedPlatform;
  final GpuRuntimePreference preference;
  final GpuDetection? detection;

  /// 偏好 + 检测落到的环境；null = 留 CPU。
  final GpuRuntimeKind? target;

  /// 已装好的环境里本该生效的那个（[effectiveGpuRuntime]）。
  final GpuRuntimeKind? effective;

  /// 已装好的环境。
  final Set<GpuRuntimeKind> installed;

  /// 本进程实际生效的环境；null = CPU。
  final GpuRuntimeKind? active;

  /// 最近一次选 core / 注册失败的原因。
  final String? error;

  bool get targetInstalled => target != null && installed.contains(target);

  /// 该生效的环境已装好却没生效（ORT 已绑定了别的 core）——重启 app 才会切过去。
  bool get restartRequired =>
      effective != null && active != effective && error == null;
}

/// 设置页用：问一遍状态（会顺手触发 CUDA 的第一次注册；之后被空闲回收卸掉的插件不为
/// 查状态重装）。
Future<GpuAccelerationStatus> gpuAccelerationStatus() async {
  final GpuRuntimePreference preference = await readGpuRuntimePreference();
  if (!isGpuRuntimeSupported) {
    return GpuAccelerationStatus(
      supportedPlatform: false,
      preference: preference,
    );
  }
  final GpuDetection detection = await detectGpu();
  final GpuRuntimeKind? target = resolveGpuRuntime(preference, detection);
  final Set<GpuRuntimeKind> installed = await installedGpuRuntimes();
  final CudaRegistration? registration = await activateGpuRuntime();
  final OrtRuntimeInfo info = OrtRuntime.runtimeInfo();
  final GpuRuntimeKind? active = info.selectedPath.isNotEmpty
      ? GpuRuntimeKind.directml
      : (registration?.ok ?? false)
      ? GpuRuntimeKind.cuda
      : null;
  return GpuAccelerationStatus(
    supportedPlatform: true,
    preference: preference,
    detection: detection,
    target: target,
    effective: effectiveGpuRuntime(preference, detection, installed),
    installed: installed,
    active: active,
    error: registration?.ok == false ? registration?.error : _selectError,
  );
}

/// Windows 上查当前 GPU 的本进程显存预算（字节）；非 Windows 或查不到为 null。
Future<int?> queryWindowsGpuMemoryBudgetBytes() async {
  if (!isGpuRuntimeSupported) return null;
  try {
    return await runIsolateWithRoots<int?>(
      () => queryGpuDeviceMemory()?.budget,
    );
  } on Object {
    return null;
  }
}

/// 在探测 EP / 建会话之前确保 GPU 环境已激活的工厂装饰。只给根 isolate 用：
/// 注册是进程级的（ORT 的 OrtEnv 是进程单例，插件 EP 注册对所有 isolate 可见，
/// 注册状态记在 `fushi_asr_onnx_ffi` 的进程级共享块里），后台 isolate 建会话时
/// 直接看得到。
class GpuAwareOnnxSessionFactory implements asr.OnnxSessionFactory {
  GpuAwareOnnxSessionFactory(this._inner);

  final asr.OnnxSessionFactory _inner;

  @override
  Future<Set<asr.OnnxExecutionProvider>> availableAcceleratedProviders() async {
    await activateGpuRuntime();
    return _inner.availableAcceleratedProviders();
  }

  @override
  Future<asr.OnnxSession> createSession(
    String modelPath, {
    required List<asr.OnnxExecutionProvider> providers,
    void Function(asr.OnnxProviderResolution resolution)? onProviderResolved,
    int? intraOpNumThreads,
    Map<String, int>? freeDimensionOverrides,
  }) async {
    if (providers.contains(asr.OnnxExecutionProvider.cuda)) {
      await activateGpuRuntime();
    }
    return _inner.createSession(
      modelPath,
      providers: providers,
      onProviderResolved: onProviderResolved,
      intraOpNumThreads: intraOpNumThreads,
      freeDimensionOverrides: freeDimensionOverrides,
    );
  }

  @override
  Future<int?> deviceMemoryBudgetBytes() => _inner.deviceMemoryBudgetBytes();
}
