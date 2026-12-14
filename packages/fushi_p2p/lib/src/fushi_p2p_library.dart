import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/native_library.dart';

import 'ffi/fushi_p2p_bindings.dart';

export 'package:fushi_ffi_view/native_library.dart'
    show NativeLibraryUnavailableError;

/// 环境变量：显式指定原生库绝对路径（测试 / harness / 手工部署）。
const String kFushiP2pLibEnv = 'FUSHI_P2P_LIB';

/// Dart 绑定期望的 C ABI 版本，与 native/fushi_p2p/src/lib.rs 的 `ABI_VERSION` 一致。
const int kFushiP2pAbiVersion = 1;

/// fushi_p2p 原生库的 spec（登记表 `native/crates.json`；加载规则见 [NativeLibraryLoader]）。
///
/// fushi_p2p 是**硬依赖**（每个平台 `required: always`），五个平台 app 与无头服务端都随包；加载失败抛
/// [NativeLibraryUnavailableError]，而不是把 P2P 判成「不可用」让功能悄悄消失。
const NativeLibrarySpec kFushiP2pSpec = NativeLibrarySpec.rust(
  name: 'fushi_p2p',
  envVar: kFushiP2pLibEnv,
  abiSymbol: 'fp2p_abi_version',
  abiVersion: kFushiP2pAbiVersion,
  check: _checkBindings,
);

/// 符号表能整份构造（缺符号抛 [ArgumentError]，加载器记成这个候选的失败原因）。
String? _checkBindings(DynamicLibrary lib) {
  FushiP2pBindings(lib);
  return null;
}

/// 已加载的 fushi_p2p 原生库。加载经 [NativeLibraryLoader]。
class FushiP2p {
  FushiP2p._(LoadedNativeLibrary loaded)
    : bindings = FushiP2pBindings(loaded.library),
      libraryPath = loaded.path;

  /// 底层 FFI 绑定（高级封装之外的逃生口）。
  final FushiP2pBindings bindings;

  /// 实际加载的路径；按系统搜索路径裸名加载时为裸名，iOS 进程内静态链接时为 null。
  final String? libraryPath;

  static FushiP2p? _default;

  /// 按默认规则加载一次并缓存；失败抛 [NativeLibraryUnavailableError]（之后每次访问都抛同一个）。
  static FushiP2p get instance =>
      _default ??= FushiP2p._(NativeLibraryLoader.instance(kFushiP2pSpec));

  /// 加载原生库（[libraryPath] 显式给了就只试这一个）；失败抛 [NativeLibraryUnavailableError]。
  static FushiP2p load({String? libraryPath}) => FushiP2p._(
    NativeLibraryLoader.load(kFushiP2pSpec, libraryPath: libraryPath),
  );

  /// 原生库版本串。
  String version() => bindings.fp2p_version.fn().cast<Utf8>().toDartString();
}
