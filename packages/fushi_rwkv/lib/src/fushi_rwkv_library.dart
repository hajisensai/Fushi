import 'dart:ffi';
import 'package:fushi_ffi_view/native_call.dart' show NativeFn;

import 'package:fushi_ffi_view/native_library.dart';

export 'package:fushi_ffi_view/native_library.dart'
    show NativeLibraryUnavailableError;

/// 环境变量：显式指定原生库绝对路径（测试 / harness / 手工部署）。
const String kFushiRwkvLibEnv = 'FUSHI_RWKV_LIB';

/// Dart 绑定期望的 C ABI 版本，与 native/fushi_rwkv/src/lib.rs 的 `ABI_VERSION` 一致。
const int kFushiRwkvAbiVersion = 8;

/// `sizeof(FrwkvReview)`，与 lib.rs 一致（启动时核对）。
const int kFrwkvReviewSize = 80;

/// fushi_rwkv 原生库的 spec（登记表 `native/crates.json`；加载规则见 [NativeLibraryLoader]）。
///
/// fushi_rwkv 是**硬依赖**：没有 Dart 回退实现；加载失败抛 [NativeLibraryUnavailableError]。
const NativeLibrarySpec kFushiRwkvSpec = NativeLibrarySpec.rust(
  name: 'fushi_rwkv',
  envVar: kFushiRwkvLibEnv,
  abiSymbol: 'frwkv_abi_version',
  abiVersion: kFushiRwkvAbiVersion,
  check: _checkReviewSize,
);

/// 已加载的 fushi_rwkv 原生库（加载经 [NativeLibraryLoader]，失败抛 [NativeLibraryUnavailableError]）。
class FushiRwkv {
  FushiRwkv._(this._loaded);

  final LoadedNativeLibrary _loaded;

  /// 底层动态库（绑定用它 lookup 自己的符号）。
  DynamicLibrary get library => _loaded.library;

  /// 实际加载的路径；按系统搜索路径裸名加载时为裸名，iOS 进程内静态链接时为 null。后台 isolate
  /// 把它交给 [load] 取回同一份库。
  String? get libraryPath => _loaded.path;

  /// 某组绑定 lookup 失败时抛的统一错误。
  NativeLibraryUnavailableError missingSymbols(String domain, Object error) =>
      _loaded.missingSymbols(domain, error);

  static FushiRwkv? _default;

  /// 按默认规则加载一次并缓存；失败抛 [NativeLibraryUnavailableError]（之后每次访问都抛同一个）。
  static FushiRwkv get instance =>
      _default ??= FushiRwkv._(NativeLibraryLoader.instance(kFushiRwkvSpec));

  /// 加载原生库（[libraryPath] 显式给了就只试这一个）；失败抛 [NativeLibraryUnavailableError]。
  static FushiRwkv load({String? libraryPath}) => FushiRwkv._(
    NativeLibraryLoader.load(kFushiRwkvSpec, libraryPath: libraryPath),
  );
}

/// `sizeof(FrwkvReview)` 与绑定一致才可用（结构体布局是 ABI 的一部分）。
String? _checkReviewSize(DynamicLibrary lib) {
  final int size = NativeFn(
    'frwkv_review_struct_size',
    (String s) => lib.lookupFunction<Int32 Function(), int Function()>(s),
  ).fn();
  return size == kFrwkvReviewSize
      ? null
      : 'FrwkvReview is $size bytes, bindings expect $kFrwkvReviewSize';
}
