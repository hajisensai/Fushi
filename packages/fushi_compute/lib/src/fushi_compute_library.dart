import 'dart:ffi';

import 'package:fushi_ffi_view/native_call.dart' show NativeCalls;
import 'package:fushi_ffi_view/native_library.dart';

export 'package:fushi_ffi_view/native_library.dart'
    show NativeLibraryUnavailableError;

/// 全库同一套返回码与报错约定（packages/fushi_ffi_view）。
export 'package:fushi_ffi_view/native_call.dart'
    show
        FfiStatus,
        NativeCallCancelled,
        NativeCallException,
        NativeCalls,
        NativeError,
        NativeFn,
        NativeInputRejected,
        NativeIoFailure;

/// 环境变量：显式指定原生库绝对路径（测试 / harness / 手工部署）。
const String kFushiComputeLibEnv = 'FUSHI_COMPUTE_LIB';

/// Dart 绑定期望的 C ABI 版本，与 native/fushi_compute/src/lib.rs 的 `ABI_VERSION` 一致。
const int kFushiComputeAbiVersion = 10;

/// fushi_compute 原生库的 spec（登记表 `native/crates.json`；加载规则见 [NativeLibraryLoader]）。
///
/// fushi_compute 是**硬依赖**：五个平台 app 与无头服务端都随包，没有 Dart 回退实现；加载失败抛
/// [NativeLibraryUnavailableError]。
const NativeLibrarySpec kFushiComputeSpec = NativeLibrarySpec.rust(
  name: 'fushi_compute',
  envVar: kFushiComputeLibEnv,
  abiSymbol: 'ffc_abi_version',
  abiVersion: kFushiComputeAbiVersion,
  exportsPrefix: 'ffc',
);

/// 已加载的 fushi_compute 原生库。
///
/// 加载时核对 ABI 版本与公共符号；各域的符号由该域的绑定在首次使用时 lookup，缺符号同样抛
/// [NativeLibraryUnavailableError]（见 [missingSymbols]）。
class FushiCompute {
  FushiCompute._(this._loaded) : calls = _loaded.nativeCalls();

  final LoadedNativeLibrary _loaded;

  /// 公共导出（`ffc_free_bytes` / `ffc_last_error`）：只返回状态码的调用经 [NativeCalls.check] 抛带原因的
  /// 异常，「交出字节」调用经 [NativeCalls.callBytes]。
  final NativeCalls calls;

  /// 底层动态库（各域绑定用它 lookup 自己的符号）。
  DynamicLibrary get library => _loaded.library;

  /// 实际加载的路径；按系统搜索路径裸名加载时为裸名，iOS 进程内静态链接时为 null。
  String? get libraryPath => _loaded.path;

  /// 释放原生库分配并交给调用方的缓冲区（`ffc_free_bytes`）。
  void freeBytes(Pointer<Uint8> ptr, int len) => calls.freeBytes(ptr, len);

  /// 库里是否导出了 [symbol]。
  bool providesSymbol(String symbol) => _loaded.providesSymbol(symbol);

  /// 某个域的绑定 lookup 失败时抛的统一错误。
  NativeLibraryUnavailableError missingSymbols(String domain, Object error) =>
      _loaded.missingSymbols(domain, error);

  /// 返回已加载的默认库（同 [instance]）；不可用时抛 [NativeLibraryUnavailableError]。
  /// 各域绑定一律经它取库。
  static FushiCompute require() => instance;

  static FushiCompute? _default;

  /// 按默认规则加载一次并缓存；失败抛 [NativeLibraryUnavailableError]（之后每次访问都抛同一个）。
  static FushiCompute get instance => _default ??= FushiCompute._(
    NativeLibraryLoader.instance(kFushiComputeSpec),
  );

  /// 加载原生库（[libraryPath] 显式给了就只试这一个）；失败抛 [NativeLibraryUnavailableError]。
  static FushiCompute load({String? libraryPath}) => FushiCompute._(
    NativeLibraryLoader.load(kFushiComputeSpec, libraryPath: libraryPath),
  );
}
