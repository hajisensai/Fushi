/// 官方 CUDA **插件** EP（`onnxruntime_providers_cuda.dll`，与随包 CPU core 同一
/// ORT revision 构建）的进程级注册、会话挂载与空闲回收。
///
/// ## 为什么走插件 EP 而不是 `SessionOptionsAppendExecutionProvider_CUDA_V2`
///
/// 后者要求 onnxruntime.dll 本身是 GPU 构建（`Microsoft.ML.OnnxRuntime.Gpu`），
/// 那是一个 300 MB 起步、只能随包或整包替换的 core；DirectML 又只在另一个 core
/// 里，一个进程只能映射一份。插件 EP 让随包的 CPU core 不换，在运行时把下载来的
/// CUDA 插件库注册进 `OrtEnv`（ORT ≥ 1.22 的 `RegisterExecutionProviderLibrary` →
/// `GetEpDevices` → `SessionOptionsAppendExecutionProvider_V2`）。
///
/// ## 进程级
///
/// `OrtEnv` 是 ORT 内部的进程单例，注册对每个 isolate 都生效；「注册过没有 / 插件
/// 此刻装没装 / 全进程还开着几个 CUDA 会话」放在 `ort_process_state.dart` 的进程
/// 状态里，任何 isolate 读到的都是同一份。`OrtEpDevice` 指针**不缓存**：每次挂载
/// 都在锁里现取——别的 isolate 的空闲回收卸掉插件之后，旧指针就是悬空的。
///
/// ## 空闲回收
///
/// 最后一个 CUDA 会话关闭后，过 `ASR_ORT_CUDA_IDLE_MS`（默认 60 s，0 = 永不）没有
/// 新 CUDA 会话，就卸掉插件库并重置每张卡的 CUDA 主上下文——cudart 持有主上下文
/// 直到进程结束，只卸库一点显存都不还（实测 RTX 4070 Ti：约 180 MiB 显存 + 850 MiB
/// 提交内存）。计时由一个**守望 isolate** 承担（进程里至多一个）：关掉最后一个会话
/// 的往往是转录 / OCR 的任务 isolate，它跑完就退出，挂在它身上的计时器会跟着消失。
/// 注册信息（目录、`cudaRegistered`）保留，下次建 CUDA 会话时自动重新装载，对调用
/// 方透明。
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_asr_onnx_ffi/src/cuda_driver.dart';
import 'package:fushi_asr_onnx_ffi/src/ffi/onnxruntime_bindings.dart';
import 'package:fushi_asr_onnx_ffi/src/ort_process_state.dart';
import 'package:fushi_asr_onnx_ffi/src/ort_runtime.dart';
import 'package:fushi_asr_onnx_ffi/src/win32.dart';

/// 插件 EP 的注册名，也是它在 `GetEpDevices` 里报的 EP 名。
const String kCudaPluginEpName = 'CUDAExecutionProvider';

/// 插件库文件名（在注册目录里）。
const String kCudaPluginLibraryFileName = 'onnxruntime_providers_cuda.dll';

/// 空闲回收延迟的环境变量（毫秒；0 = 永不回收）。
const String kCudaIdleReleaseEnv = 'ASR_ORT_CUDA_IDLE_MS';

/// 默认空闲回收延迟。
const Duration kCudaIdleReleaseDefault = Duration(seconds: 60);

/// [CudaPluginEp.register] 的结果。
class CudaRegistration {
  const CudaRegistration({
    required this.ok,
    required this.deviceCount,
    this.error,
  });

  /// 平台没有插件 EP 这条路（非 Windows）时的结果。
  const CudaRegistration.unsupported()
      : ok = false,
        deviceCount = 0,
        error = 'CUDA plugin execution provider is not supported on this '
            'platform';

  final bool ok;

  /// ORT 认到的 CUDA 设备数（`GetEpDevices` 里 [kCudaPluginEpName] 的条目数）。
  final int deviceCount;
  final String? error;

  @override
  String toString() =>
      'CudaRegistration(ok=$ok, devices=$deviceCount, error=$error)';
}

/// [CudaPluginEp.release] 的结果。
class CudaRelease {
  const CudaRelease({
    this.released = false,
    this.contextReset = false,
    this.openSessions = 0,
    this.error,
  });

  /// 这次卸掉了插件库。
  final bool released;

  /// 主上下文重置成功。
  final bool contextReset;

  /// 拒绝时还开着的 CUDA 会话数（> 0 即被拒）。
  final int openSessions;
  final String? error;

  bool get refused => openSessions > 0;

  @override
  String toString() => 'CudaRelease(released=$released, '
      'contextReset=$contextReset, open=$openSessions, error=$error)';
}

/// 一个 CUDA 插件会话在进程计数里占的位：会话关闭（或没建成）时必须 [close]。
class CudaSessionLease {
  CudaSessionLease._();

  bool _closed = false;

  /// 幂等。最后一个位释放时按空闲延迟安排回收。
  void close() {
    if (_closed) return;
    _closed = true;
    CudaPluginEp._sessionClosed();
  }
}

/// 进程级 CUDA 插件 EP。
abstract final class CudaPluginEp {
  /// 本进程是否注册成功过（插件此刻可能已被空闲回收卸掉，下次用时自动重装）。
  static bool get isRegistered =>
      Platform.isWindows &&
      OrtProcessState.locked((OrtSharedState s) => s.cudaRegistered);

  /// 把 [dir] 下的插件库（及同目录的 cuBLAS / cuDNN）注册进本进程。
  ///
  /// 同一目录重复调直接回成功（被回收过就先重装）；失败不留半注册状态，可以重试
  /// （比如下载补齐后）；已从别的目录注册成功时拒绝换目录（要重启进程）。
  ///
  /// 注意：cuDNN 缺失 / 版本不对在建会话时**不报错**，第一次 Run 走到 Conv 才失败
  /// ——调用方要拿首个 Run 当健康检查。
  static CudaRegistration register(String dir, {String? libraryPathOverride}) {
    if (!Platform.isWindows) return const CudaRegistration.unsupported();
    final String trimmed = _trimSeparators(dir.trim());
    if (trimmed.isEmpty) {
      return const CudaRegistration(
          ok: false, deviceCount: 0, error: 'CUDA runtime directory is empty');
    }
    final OrtRuntime runtime =
        OrtRuntime.instance(libraryPathOverride: libraryPathOverride);
    return OrtProcessState.locked((OrtSharedState s) {
      if (s.cudaRegistered) {
        if (!OrtRuntime.samePath(s.cudaDir, trimmed)) {
          return CudaRegistration(
            ok: false,
            deviceCount: s.cudaDeviceCount,
            error: 'CUDA execution provider is already registered from '
                '${s.cudaDir}; a different runtime directory needs an app '
                'restart',
          );
        }
        if (_cudaDevices(runtime).isEmpty) {
          final String? error = _loadLocked(runtime, s, s.cudaDir);
          if (error != null) {
            return CudaRegistration(
                ok: false, deviceCount: s.cudaDeviceCount, error: error);
          }
        }
        return CudaRegistration(ok: true, deviceCount: s.cudaDeviceCount);
      }
      final String? error = _loadLocked(runtime, s, trimmed);
      if (error != null) {
        return CudaRegistration(ok: false, deviceCount: 0, error: error);
      }
      s.cudaRegistered = true;
      s.cudaDir = trimmed;
      return CudaRegistration(ok: true, deviceCount: s.cudaDeviceCount);
    });
  }

  // [Fushi patch] 取自上游 hajisensai/fushi-subtitles#39（未合）的租约部分：`fushi_compute`
  // 的 Rust 会话直接挂共享 `OrtEnv` 里的 CUDA 设备，不经 [appendToSessionOptions]、不进
  // `openCudaSessions`，空闲回收会在它们还活着时卸掉插件并重置主上下文。上游带上这个
  // 入口、本仓升级 sha 之后，删掉本补丁文件即可。
  /// 给不经 [appendToSessionOptions] 建 CUDA 会话的同进程消费方（共享 `OrtEnv` 的原生库）
  /// 占一个位：同一把锁里确认插件已装载（被空闲回收卸掉了就按原目录重装）再计数，持有期间
  /// 不会被回收。用完 [CudaSessionLease.close]。
  ///
  /// 非 Windows / 没注册过返回 null；重装失败抛 [OrtException]。
  static CudaSessionLease? acquireLease({String? libraryPathOverride}) {
    if (!isRegistered) return null;
    final OrtRuntime runtime =
        OrtRuntime.instance(libraryPathOverride: libraryPathOverride);
    return OrtProcessState.locked((OrtSharedState s) {
      if (_cudaDevices(runtime).isEmpty) {
        final String? error = _loadLocked(runtime, s, s.cudaDir);
        if (error != null) {
          throw OrtException(
              1, 'CUDA execution provider could not be reloaded: $error');
        }
      }
      s.openCudaSessions = s.openCudaSessions + 1;
      s.cudaGeneration = s.cudaGeneration + 1;
      return CudaSessionLease._();
    });
  }

  /// 把第 [deviceIndex] 张 CUDA 设备挂到 [options] 上，并在进程计数里占一个位。
  /// 没注册抛 [OrtException]（由建会话那层按 EP 失败回落 CPU，可观测）。
  static CudaSessionLease appendToSessionOptions(
    OrtRuntime runtime,
    Pointer<OrtSessionOptions> options,
    int deviceIndex,
  ) =>
      OrtProcessState.locked((OrtSharedState s) {
        if (!s.cudaRegistered) {
          throw OrtException(
              1,
              'CUDA execution provider is not registered '
              '(CudaPluginEp.register has not succeeded)');
        }
        List<Pointer<OrtEpDevice>> devices = _cudaDevices(runtime);
        if (devices.isEmpty) {
          // 被空闲回收卸掉了（或 OrtEnv 被全部 isolate 释放后重建）：按原目录重装。
          final String? error = _loadLocked(runtime, s, s.cudaDir);
          if (error != null) {
            throw OrtException(
                1, 'CUDA execution provider could not be reloaded: $error');
          }
          devices = _cudaDevices(runtime);
        }
        if (deviceIndex < 0 || deviceIndex >= devices.length) {
          throw OrtException(
              2,
              'CUDA device index $deviceIndex out of range '
              '(${devices.length} CUDA device(s))');
        }
        final Pointer<OrtApi> api = runtime.api;
        using((Arena arena) {
          final Pointer<Pointer<OrtEpDevice>> one =
              arena<Pointer<OrtEpDevice>>();
          one.value = devices[deviceIndex];
          checkOrtStatus(
            api,
            api.ref.SessionOptionsAppendExecutionProvider_V2.asFunction<
                Pointer<OrtStatus> Function(
                    Pointer<OrtSessionOptions>,
                    Pointer<OrtEnv>,
                    Pointer<Pointer<OrtEpDevice>>,
                    int,
                    Pointer<Pointer<Char>>,
                    Pointer<Pointer<Char>>,
                    int)>()(options, runtime.env, one, 1, nullptr, nullptr, 0),
          );
        });
        s.openCudaSessions = s.openCudaSessions + 1;
        s.cudaGeneration = s.cudaGeneration + 1;
        return CudaSessionLease._();
      });

  /// 立即卸掉插件库；[resetContext] 时再重置每张卡的主上下文。还有 CUDA 会话开着
  /// 时拒绝（[CudaRelease.refused]）。注册信息保留，下次建会话自动重装。
  static CudaRelease release({bool resetContext = true}) {
    if (!Platform.isWindows) return const CudaRelease();
    final OrtRuntime? runtime =
        OrtRuntime.isLoaded || OrtRuntime.runtimeInfo().loaded
            ? OrtRuntime.instance()
            : null;
    return OrtProcessState.locked(
        (OrtSharedState s) => _releaseLocked(runtime, s, resetContext));
  }

  /// 进程状态快照（诊断用）。
  static OrtStateSnapshot debugState() => OrtProcessState.snapshot();

  /// 空闲回收延迟（[kCudaIdleReleaseEnv]；null = 永不）。
  static Duration? idleReleaseDelay([Map<String, String>? environment]) {
    final String? raw =
        (environment ?? Platform.environment)[kCudaIdleReleaseEnv];
    if (raw == null || raw.trim().isEmpty) return kCudaIdleReleaseDefault;
    final int? ms = int.tryParse(raw.trim());
    if (ms == null || ms < 0) return kCudaIdleReleaseDefault;
    return ms == 0 ? null : Duration(milliseconds: ms);
  }

  /// 回收判定（纯函数）：返回 null = 现在就该回收；正数 = 还要再等这么多毫秒；
  /// -1 = 不该回收（插件没装 / 还有会话 / 永不回收）。
  static int idleReleaseWaitMs({
    required bool loaded,
    required int openSessions,
    required int lastCloseMs,
    required int nowMs,
    required Duration? idle,
  }) {
    if (!loaded || openSessions > 0 || idle == null) return -1;
    final int remaining = lastCloseMs + idle.inMilliseconds - nowMs;
    return remaining > 0 ? remaining : 0;
  }

  // ---- 内部 ----------------------------------------------------------------

  static void _sessionClosed() {
    if (!Platform.isWindows) return;
    final Duration? idle = idleReleaseDelay();
    final bool spawnWatcher = OrtProcessState.locked((OrtSharedState s) {
      s.openCudaSessions = s.openCudaSessions > 0 ? s.openCudaSessions - 1 : 0;
      s.lastCudaCloseMs = DateTime.now().millisecondsSinceEpoch;
      if (s.openCudaSessions > 0 || !s.cudaLoaded || idle == null) return false;
      if (s.idleWatcherRunning) return false;
      s.idleWatcherRunning = true;
      return true;
    });
    if (!spawnWatcher) return;
    Isolate.spawn<int>(_idleWatcherMain, idle!.inMilliseconds,
            debugName: 'asr-onnx-cuda-idle-release')
        .then<void>((Isolate _) {}, onError: (Object _) {
      OrtProcessState.locked(
          (OrtSharedState s) => s.idleWatcherRunning = false);
    });
  }

  static List<Pointer<OrtEpDevice>> _cudaDevices(OrtRuntime runtime) {
    final Pointer<OrtApi> api = runtime.api;
    return using((Arena arena) {
      final Pointer<Pointer<Pointer<OrtEpDevice>>> listOut =
          arena<Pointer<Pointer<OrtEpDevice>>>();
      final Pointer<Size> countOut = arena<Size>();
      checkOrtStatus(
        api,
        api.ref.GetEpDevices.asFunction<
            Pointer<OrtStatus> Function(
                Pointer<OrtEnv>,
                Pointer<Pointer<Pointer<OrtEpDevice>>>,
                Pointer<Size>)>()(runtime.env, listOut, countOut),
      );
      final Pointer<Char> Function(Pointer<OrtEpDevice>) epName =
          api.ref.EpDevice_EpName.asFunction();
      final List<Pointer<OrtEpDevice>> out = <Pointer<OrtEpDevice>>[];
      for (int i = 0; i < countOut.value; i++) {
        final Pointer<OrtEpDevice> device = listOut.value[i];
        final Pointer<Char> name = epName(device);
        if (name != nullptr && readNativeCString(name) == kCudaPluginEpName) {
          out.add(device);
        }
      }
      return out;
    });
  }

  /// 装载插件库（锁内）。成功返回 null 并置 `cudaLoaded`；失败不留半注册状态。
  static String? _loadLocked(OrtRuntime runtime, OrtSharedState s, String dir) {
    final String library = p.windows.join(dir, kCudaPluginLibraryFileName);
    if (!File(library).existsSync()) {
      return '$kCudaPluginLibraryFileName not found in $dir';
    }
    // 插件自己的导入（cublas*、cudnn64_9）走 AddDllDirectory 也能解析，但 cuDNN
    // 运行时按**裸名**经旧式搜索顺序装它的子库（cudnn_graph64_9.dll、
    // cudnn_engines_*.dll……）——AddDllDirectory 管不到，只预装 cudnn64_9.dll
    // 也不够（两条都实测过：Conv 报 CUDNN_BACKEND_API_FAILED）。能用的是把目录
    // 加到本进程 PATH 前面。失败时还原；被回收后重装时目录已经在 PATH 上。
    final Kernel32 k = Kernel32.instance;
    final String? oldPath = k.getEnvironment('PATH');
    bool pathChanged = false;
    if (!_pathContains(oldPath ?? '', dir)) {
      pathChanged = k.setEnvironment(
          'PATH', oldPath == null || oldPath.isEmpty ? dir : '$dir;$oldPath');
    }
    void restorePath() {
      if (pathChanged) k.setEnvironment('PATH', oldPath);
    }

    final Pointer<OrtApi> api = runtime.api;
    final String? registerError = using((Arena arena) => _takeStatus(
          api,
          api.ref.RegisterExecutionProviderLibrary.asFunction<
              Pointer<OrtStatus> Function(
                  Pointer<OrtEnv>, Pointer<Char>, Pointer<WChar>)>()(
            runtime.env,
            kCudaPluginEpName.toNativeUtf8(allocator: arena).cast<Char>(),
            library.toNativeUtf16(allocator: arena).cast<WChar>(),
          ),
        ));
    if (registerError != null) {
      restorePath();
      return 'RegisterExecutionProviderLibrary failed: $registerError';
    }
    List<Pointer<OrtEpDevice>> devices;
    String? devicesError;
    try {
      devices = _cudaDevices(runtime);
    } on OrtException catch (error) {
      devices = const <Pointer<OrtEpDevice>>[];
      devicesError = error.message;
    }
    if (devices.isEmpty) {
      // 不留半注册状态：库再卸掉。
      _unregister(runtime);
      restorePath();
      return devicesError == null
          ? 'CUDA execution provider registered but reported no device'
          : 'GetEpDevices failed: $devicesError';
    }
    s.cudaLoaded = true;
    s.cudaDeviceCount = devices.length;
    return null;
  }

  static CudaRelease _releaseLocked(
      OrtRuntime? runtime, OrtSharedState s, bool resetContext) {
    if (!s.cudaRegistered) return const CudaRelease();
    if (s.openCudaSessions > 0) {
      return CudaRelease(openSessions: s.openCudaSessions);
    }
    bool released = false;
    if (s.cudaLoaded && runtime != null) {
      _unregister(runtime);
      released = true;
    }
    s.cudaLoaded = false;
    // 库已经卸过也要重置：主上下文比库活得久。
    String? error;
    bool reset = false;
    if (resetContext) {
      error = CudaDriver.resetPrimaryContexts();
      reset = error == null;
    }
    return CudaRelease(released: released, contextReset: reset, error: error);
  }

  static void _unregister(OrtRuntime runtime) {
    final Pointer<OrtApi> api = runtime.api;
    using((Arena arena) => _takeStatus(
          api,
          api.ref.UnregisterExecutionProviderLibrary.asFunction<
              Pointer<OrtStatus> Function(Pointer<OrtEnv>, Pointer<Char>)>()(
            runtime.env,
            kCudaPluginEpName.toNativeUtf8(allocator: arena).cast<Char>(),
          ),
        ));
  }

  static String? _takeStatus(Pointer<OrtApi> api, Pointer<OrtStatus> status) {
    try {
      checkOrtStatus(api, status);
      return null;
    } on OrtException catch (error) {
      return error.message.isEmpty
          ? 'unknown ONNX Runtime error'
          : error.message;
    }
  }

  static String _trimSeparators(String dir) {
    String out = dir;
    while (out.length > 3 && (out.endsWith(r'\') || out.endsWith('/'))) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }

  static bool _pathContains(String path, String dir) {
    final String needle = _trimSeparators(dir).toLowerCase();
    for (final String entry in path.split(';')) {
      if (_trimSeparators(entry.trim()).toLowerCase() == needle) return true;
    }
    return false;
  }

  /// 测试入口：[_pathContains] 的判定。
  static bool debugPathContains(String path, String dir) =>
      _pathContains(path, dir);
}

/// 空闲回收守望 isolate（进程里至多一个，由关掉最后一个 CUDA 会话的 isolate 拉起）。
Future<void> _idleWatcherMain(int idleMs) async {
  final Duration idle = Duration(milliseconds: idleMs);
  // 守望 isolate 只做回收：它绑的是进程已绑定的那份 core（进程状态），与建会话的
  // isolate 共享同一个 OrtEnv。
  OrtRuntime? runtime;
  while (true) {
    runtime ??= OrtRuntime.runtimeInfo().loaded ? OrtRuntime.instance() : null;
    final OrtRuntime? rt = runtime;
    final int wait = OrtProcessState.locked((OrtSharedState s) {
      final int w = CudaPluginEp.idleReleaseWaitMs(
        loaded: s.cudaLoaded,
        openSessions: s.openCudaSessions,
        lastCloseMs: s.lastCudaCloseMs,
        nowMs: DateTime.now().millisecondsSinceEpoch,
        idle: idle,
      );
      if (w > 0) return w;
      if (w == 0) CudaPluginEp._releaseLocked(rt, s, true);
      s.idleWatcherRunning = false;
      return -1;
    });
    if (wait < 0) return;
    await Future<void>.delayed(Duration(milliseconds: wait));
  }
}
