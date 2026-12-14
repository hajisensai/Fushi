import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';
import 'package:fushi_ffi_view/native_library.dart';

import 'ffi/fushi_web_core_bindings.dart';

export 'package:fushi_ffi_view/native_library.dart'
    show NativeLibraryUnavailableError;

/// 环境变量：显式指定原生库绝对路径（测试 / harness / 手工部署）。
const String kFushiWebCoreLibEnv = 'FUSHI_WEB_CORE_LIB';

/// Dart 绑定期望的 C ABI 版本，与 native/fushi_web_core/src/ffi_util.rs 的 `ABI_VERSION` 一致。
const int kFushiWebCoreAbiVersion = 1;

/// fushi_web_core 原生库的 spec（登记表 `native/crates.json`；加载规则见 [NativeLibraryLoader]）。
///
/// 它是**硬依赖**：发布包里缺库是构建 / 打包错误，不是一种能力降级，加载失败抛
/// [NativeLibraryUnavailableError]，上层拿到就该如实报错。
const NativeLibrarySpec kFushiWebCoreSpec = NativeLibrarySpec.rust(
  name: 'fushi_web_core',
  envVar: kFushiWebCoreLibEnv,
  abiSymbol: 'fwc_abi_version',
  abiVersion: kFushiWebCoreAbiVersion,
  check: _checkBindings,
);

/// 符号表能整份构造（缺符号抛 [ArgumentError]，加载器记成这个候选的失败原因）。
String? _checkBindings(ffi.DynamicLibrary lib) {
  FushiWebCoreBindings(lib);
  return null;
}

/// 已加载的 fushi_web_core 原生库（网页内容计算核心：广告拦截 + 漫画章末广告页识别）。
class FushiWebCoreLibrary {
  FushiWebCoreLibrary._(LoadedNativeLibrary loaded)
    : bindings = FushiWebCoreBindings(loaded.library),
      libraryPath = loaded.path;

  final FushiWebCoreBindings bindings;

  /// 实际加载的路径；iOS 进程内静态链接时为 null，系统搜索路径时为裸名。后台 isolate 把它交给
  /// [load] 取回同一份库。
  final String? libraryPath;

  static FushiWebCoreLibrary? _default;

  /// 按默认规则加载一次并缓存；失败抛 [NativeLibraryUnavailableError]（之后每次访问都抛同一个）。
  static FushiWebCoreLibrary get instance => _default ??= FushiWebCoreLibrary._(
    NativeLibraryLoader.instance(kFushiWebCoreSpec),
  );

  /// 加载原生库：[libraryPath] 为 null 时同 [instance]；显式给了就只试这一个（后台 isolate 取回主
  /// isolate 那一份）。失败抛 [NativeLibraryUnavailableError]。
  static FushiWebCoreLibrary load({String? libraryPath}) => libraryPath == null
      ? instance
      : FushiWebCoreLibrary._(
          NativeLibraryLoader.load(kFushiWebCoreSpec, libraryPath: libraryPath),
        );

  /// 原生库版本串（= native/fushi_web_core 的 crate 版本）。
  String version() => bindings.fwc_version.fn().cast<Utf8>().toDartString();

  /// 本线程最近一次失败的原因（取完即释放）。
  String? lastError() {
    final ffi.Pointer<ffi.Char> p = bindings.fwc_last_error.fn();
    if (p == ffi.nullptr) return null;
    try {
      return p.cast<Utf8>().toDartString();
    } finally {
      bindings.fwc_string_free.fn(p);
    }
  }

  /// 调一个「`(…, out_len) -> ptr`」形态的原生函数，把结果**拷一次**进 Dart 堆并立即释放
  /// 原生缓冲。长度 0 / NULL 返回 null。
  Uint8List? takeBytes(
    ffi.Pointer<ffi.Uint8> Function(ffi.Pointer<ffi.Size> outLen) call,
  ) {
    final ffi.Pointer<ffi.Size> outLen = calloc<ffi.Size>();
    try {
      final ffi.Pointer<ffi.Uint8> ptr = call(outLen);
      final int len = outLen.value;
      if (ptr == ffi.nullptr || len == 0) return null;
      try {
        return Uint8List.fromList(ptr.asTypedListOutOfLine(len));
      } finally {
        bindings.fwc_bytes_free.fn(ptr, len);
      }
    } finally {
      calloc.free(outLen);
    }
  }

  /// [takeBytes] 后按 JSON 解码；NULL 时抛 [StateError]（带 `fwc_last_error` 原因）。
  Object? takeJson(
    ffi.Pointer<ffi.Uint8> Function(ffi.Pointer<ffi.Size> outLen) call,
  ) {
    final Uint8List? bytes = takeBytes(call);
    if (bytes == null) {
      throw StateError(lastError() ?? 'fushi_web_core returned no data');
    }
    return const Utf8Decoder().fuse(const JsonDecoder()).convert(bytes);
  }
}
