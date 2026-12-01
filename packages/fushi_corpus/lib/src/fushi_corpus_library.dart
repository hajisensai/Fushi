import 'dart:ffi';

import 'package:fushi_ffi_view/native_library.dart';
import 'package:fushi_ffi_view/native_call.dart' show NativeCalls;

export 'package:fushi_ffi_view/native_library.dart'
    show NativeLibraryUnavailableError;

/// 全库同一套返回码与报错约定（packages/fushi_ffi_view）。
export 'package:fushi_ffi_view/native_call.dart'
    show FfiStatus, NativeCallException, NativeCalls, NativeError;

/// 环境变量：显式指定原生库绝对路径（测试 / harness / 手工部署）。
const String kFushiCorpusLibEnv = 'FUSHI_CORPUS_LIB';

/// Dart 绑定期望的 C ABI 版本，与 native/fushi_corpus/src/lib.rs 的 `ABI_VERSION` 一致。
const int kFushiCorpusAbiVersion = 2;

/// fushi_corpus 原生库的 spec（登记表 `native/crates.json`；加载规则见 [NativeLibraryLoader]）。
///
/// fushi_corpus 是**硬依赖**：没有 Dart 回退实现；加载失败抛 [NativeLibraryUnavailableError]。
const NativeLibrarySpec kFushiCorpusSpec = NativeLibrarySpec.rust(
  name: 'fushi_corpus',
  envVar: kFushiCorpusLibEnv,
  abiSymbol: 'fcorp_abi_version',
  abiVersion: kFushiCorpusAbiVersion,
  commonSymbols: <String>['fcorp_free_bytes'],
);

/// 已加载的 fushi_corpus 原生库（加载经 [NativeLibraryLoader]，失败抛 [NativeLibraryUnavailableError]）。
class FushiCorpus {
  FushiCorpus._(this._loaded) : calls = NativeCalls(_loaded.library, 'fcorp');

  final LoadedNativeLibrary _loaded;

  /// 公共导出（`fcorp_free_bytes` / `fcorp_last_error`）与「交出字节」调用（[NativeCalls.callBytes]）。
  final NativeCalls calls;

  /// 底层动态库（绑定用它 lookup 自己的符号）。
  DynamicLibrary get library => _loaded.library;

  /// 实际加载的路径；按系统搜索路径裸名加载时为裸名，iOS 进程内静态链接时为 null。后台 isolate
  /// 把它交给 [load] 取回同一份库。
  String? get libraryPath => _loaded.path;

  /// 释放原生库分配并交给调用方的缓冲区（`fcorp_free_bytes`）。
  void freeBytes(Pointer<Uint8> ptr, int len) => calls.freeBytes(ptr, len);

  /// 某组绑定 lookup 失败时抛的统一错误。
  NativeLibraryUnavailableError missingSymbols(String domain, Object error) =>
      _loaded.missingSymbols(domain, error);

  static FushiCorpus? _default;

  /// 按默认规则加载一次并缓存；失败抛 [NativeLibraryUnavailableError]（之后每次访问都抛同一个）。
  static FushiCorpus get instance => _default ??= FushiCorpus._(
    NativeLibraryLoader.instance(kFushiCorpusSpec),
  );

  /// 加载原生库（[libraryPath] 显式给了就只试这一个）；失败抛 [NativeLibraryUnavailableError]。
  static FushiCorpus load({String? libraryPath}) => FushiCorpus._(
    NativeLibraryLoader.load(kFushiCorpusSpec, libraryPath: libraryPath),
  );
}
