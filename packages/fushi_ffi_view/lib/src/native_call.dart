import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../fushi_ffi_view.dart';

/// 第一方 Rust 原生库的返回码：全库同一套（`native/fushi_ffi_core/src/lib.rs` 的 `status` 模块，
/// crate 专属码只能落在 `ranges` 给它分的号段里）。逐项由守卫
/// `fushi/test/build/ffi_status_parity_guard_test.dart` 对着 Rust 源码核对，不各包再抄一份。
abstract final class FfiStatus {
  /// 成功。
  static const int ok = 0;

  /// 必需的指针为空。
  static const int nullArgument = -1;

  /// 参数取值非法（长度、尺寸、取值范围、路径不是 UTF-8、句柄已关闭）。
  static const int invalidArgument = -2;

  /// 输入数据无法解析（坏图、截断的流、线格式不对）。
  static const int badInput = -3;

  /// 调用方给的输出缓冲区不够大。
  static const int bufferTooSmall = -4;

  /// 读写文件 / 设备失败。
  static const int ioError = -5;

  /// 调用方经取消标志取消。
  static const int cancelled = -6;

  /// Rust 侧 panic（已接住）。
  static const int panic = -100;

  /// fushi_music：扫描根不存在或不是目录（号段 `-200..=-299`）。
  static const int musicNotFound = -200;

  /// fushi_music：写文件失败（只读 / 被占用 / 格式不支持写标签）。
  static const int musicWriteFailed = -201;

  /// fushi_music：本平台不支持（移动端读物理光驱）。
  static const int musicUnsupported = -202;

  /// fushi_rwkv：快照 / 权重字节损坏或不匹配（号段 `-300..=-399`）。
  static const int rwkvData = -300;

  /// fushi_rwkv：runtime 在之前的 panic 后不可用，只接受 reset / restore / free。
  static const int rwkvPoisoned = -301;

  /// fushi_rwkv：这个模型不支持该操作。
  static const int rwkvUnsupported = -302;

  /// fushi_compute 归档：包加密了、调用方没给口令（号段 `-400..=-499`）。
  static const int computeArchivePasswordRequired = -400;

  /// fushi_compute 归档：口令不对（或加密数据损坏）。
  static const int computeArchiveWrongPassword = -401;

  /// fushi_compute 归档：条目路径不安全（zip-slip 等），整包拒绝。
  static const int computeArchiveUnsafeEntry = -402;

  /// fushi_compute 归档：解出的总字节数或文件数超过上限。
  static const int computeArchiveTooLarge = -403;

  /// fushi_compute 归档：格式或压缩方法不支持（含 RAR）。
  static const int computeArchiveUnsupported = -404;

  /// fushi_compute 归档：分卷包拼不全（不是第一卷，或缺卷）。
  static const int computeArchiveMissingVolume = -405;

  /// fushi_compute AACS：未加密单元的 TS 同步字节不对（数据损坏或不是 M2TS），与密钥无关。
  static const int computeAacsClearUnitInvalid = -410;

  /// fushi_compute AACS：所有 unit key 都解不出合法 TS，且还没有证据表明 key 是对的：密钥不符、
  /// 不支持的保护，或首个加密单元就坏了。
  static const int computeAacsNoMatchingKey = -411;

  /// fushi_compute AACS：所有 unit key 都解不出合法 TS，但此前已用这批 key 解开过加密单元，或单元里
  /// 有整扇区全零：数据损坏，不是密钥问题。
  static const int computeAacsUnitCorrupt = -412;

  /// fushi_compute：ECDSA P-256 验签不通过。
  static const int computeP256SignatureInvalid = -413;

  /// fushi_compute 音乐分析：ORT 接不上（模型被禁用，只剩 DSP）。
  static const int computeManaRuntimeUnavailable = -420;

  /// fushi_compute 音乐分析：引擎没启动。
  static const int computeManaNotStarted = -421;

  /// fushi_compute 超分：ORT 运行时接不上（库不在 / 版本太旧）。
  static const int computeUpscaleRuntimeUnavailable = -430;

  /// fushi_compute 超分：引擎还没启动 / 没配置档位。
  static const int computeUpscaleNotReady = -431;

  /// fushi_compute 超分：缓存里没有。
  static const int computeUpscaleNotCached = -432;

  /// fushi_compute 超分：这个后端跑不了这一档。
  static const int computeUpscaleUnsupported = -433;

  /// 公共段码的名字（日志 / 异常消息用）；专属码与未知码原样给数字。
  static String describe(int status) => switch (status) {
    ok => 'ok',
    nullArgument => 'null argument',
    invalidArgument => 'invalid argument',
    badInput => 'bad input',
    bufferTooSmall => 'buffer too small',
    ioError => 'I/O error',
    cancelled => 'cancelled',
    panic => 'native panic',
    musicNotFound => 'not found',
    musicWriteFailed => 'write failed',
    musicUnsupported => 'unsupported on this platform',
    rwkvData => 'corrupt or mismatched data',
    rwkvPoisoned => 'runtime poisoned',
    rwkvUnsupported => 'unsupported by this model',
    computeArchivePasswordRequired => 'archive password required',
    computeArchiveWrongPassword => 'wrong archive password',
    computeArchiveUnsafeEntry => 'unsafe archive entry',
    computeArchiveTooLarge => 'archive too large',
    computeArchiveUnsupported => 'unsupported archive',
    computeArchiveMissingVolume => 'missing archive volume',
    computeAacsClearUnitInvalid => 'invalid clear AACS unit',
    computeAacsNoMatchingKey => 'no matching AACS key',
    computeAacsUnitCorrupt => 'corrupt AACS unit',
    computeP256SignatureInvalid => 'invalid P-256 signature',
    computeManaRuntimeUnavailable => 'music analysis runtime unavailable',
    computeManaNotStarted => 'music analysis not started',
    computeUpscaleRuntimeUnavailable => 'upscale runtime unavailable',
    computeUpscaleNotReady => 'upscale not ready',
    computeUpscaleNotCached => 'upscale result not cached',
    computeUpscaleUnsupported => 'upscale tier unsupported',
    _ => 'status $status',
  };
}

/// 原生库报告的一次失败：`<p>_last_error` 的 `{"kind": ..., "message": ..., "status": <码>}`，或 JSON
/// 命令型接口错误信封 `{"error": "<message>", "kind": "<kind>"}`（`fushi_ffi_core::error_envelope`）。
final class NativeError {
  const NativeError({required this.kind, required this.message, this.status});

  /// 稳定的机器可读类别（`snake_case`）；老库没给 kind 时为 null。调用方按它分支，不匹配 [message]。
  final String? kind;

  /// 给人看的原因。
  final String message;

  /// 失败的返回码（[FfiStatus]）；错误信封不带时为 null。
  final int? status;

  /// 解析 `<p>_last_error` 的 JSON；不是该形状时返回 null。
  static NativeError? fromLastErrorJson(String json) {
    final Object? decoded;
    try {
      decoded = jsonDecode(json);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, Object?>) return null;
    final Object? message = decoded['message'];
    if (message is! String) return null;
    final Object? kind = decoded['kind'];
    final Object? status = decoded['status'];
    return NativeError(
      kind: kind is String ? kind : null,
      message: message,
      status: status is int ? status : null,
    );
  }

  /// 从 JSON 命令型接口的回复里取错误信封；回复不是错误时返回 null。`error` 恒为字符串。
  static NativeError? fromEnvelope(Map<String, Object?> reply) {
    final Object? error = reply['error'];
    if (error is! String) return null;
    final Object? kind = reply['kind'];
    return NativeError(kind: kind is String ? kind : null, message: error);
  }

  @override
  String toString() => kind == null ? message : '$kind: $message';
}

typedef _LastErrorDart = Pointer<Utf8> Function();
typedef _LastErrorC = Pointer<Utf8> Function();
typedef _FreeStringDart = void Function(Pointer<Utf8>);
typedef _FreeStringC = Void Function(Pointer<Utf8>);
typedef _FreeBytesDart = void Function(Pointer<Uint8>, int);
typedef _FreeBytesC = Void Function(Pointer<Uint8>, Size);

/// 一个原生导出：符号名和按它查到的函数（或函数指针）绑在一起，名字只写一次。
///
/// 第一方原生库的绑定包查符号一律经它（`lib.lookupFunction` / `lib.lookup` 只出现在 [NativeFn.new] /
/// [NativeFn.optional] 的 `lookup` 闭包里，闭包收到的就是 [symbol]），所以：
/// * 报错标签只能来自它：[NativeCalls] 只收 [NativeFn]，由它调用 [fn] 并把 [symbol] 写进
///   [NativeCallException.operation]，标签不会和实际调用的函数错配（BUG-5776）；
/// * 产物必须导出的符号集只从这些声明派生：`tool/native_crates.py` 读 `NativeFn('<符号>', …)` /
///   `NativeFn.optional('<符号>', …)` 的第一个参数（必须是字符串字面量），`check`（源码对账）与各
///   crate 的 `verify_abi.sh`（产物对账）用的是同一份派生。
///
/// `lookupFunction` 的类型实参必须是编译期常量，泛型帮助函数替不了它，所以由调用方写闭包：
/// `NativeFn('ffc_hash_crc32', (String s) => lib.lookupFunction<_C, _D>(s))`。
final class NativeFn<F extends Object> {
  /// 按 [symbol] 查（[lookup] 抛 [ArgumentError] = 库里没有这个符号，原样抛给调用方转成
  /// [NativeLibraryUnavailableError]）。
  NativeFn(this.symbol, F Function(String symbol) lookup) : fn = lookup(symbol);

  /// 后加的、旧原生库可以没有的导出：[library] 没导出 [symbol] 时为 null（不是失败）。
  ///
  /// [lookup] 必须在同一个 [library] 上查（`(String s) => library.lookupFunction<C, D>(s)`）：探测和查找问的
  /// 是同一个库。`lookupFunction` 的类型实参必须是编译期常量，这里没法替调用方构造闭包，所以由
  /// `tool/native_crates.py check` 核对闭包里的接收者就是第二个实参。
  static NativeFn<F>? optional<F extends Object>(
    String symbol,
    DynamicLibrary library,
    F Function(String symbol) lookup,
  ) => library.providesSymbol(symbol) ? NativeFn<F>(symbol, lookup) : null;

  /// C 符号名（报错标签、ABI 期望集都取它）。
  final String symbol;

  /// 查到的 Dart 函数（`lookupFunction`）或原生函数指针（`lookup<NativeFunction<…>>`，交给 finalizer / C 回调）。
  final F fn;

  @override
  String toString() => 'NativeFn($symbol)';
}

/// 一个 Rust 原生库的公共导出（`fushi_ffi_core::ffi_exports!` 生成的 `<p>_free_bytes` /
/// `<p>_free_string` / `<p>_last_error`）与「交出字节」调用约定的唯一 Dart 实现。
///
/// 三个公共导出都是必需的：经 [LoadedNativeLibrary.nativeCalls] 构造，加载器在加载期已按
/// [NativeLibrarySpec.exportsPrefix] 查齐（缺了就是 [NativeLibraryUnavailableError]），这里没有「缺符号就当
/// 没有原因」的分支。
///
/// 返回码的成败只在这里判断：绑定把要调的 [NativeFn] 和「怎么调它」的闭包交给 [check]（失败就抛）或
/// [failure]（要按失败码分支 / 抛领域异常时），返回句柄的调用交给 [handle]；绑定里不自己拿返回码和
/// `FfiStatus.ok` / `0` 比较（守卫 `ffi_guard_first_guard_test.dart`），所以每个失败都带着 `<p>_last_error`
/// 的原因。这些入口只收 [NativeFn]、由它们自己调用 [NativeFn.fn]：失败报告里的调用名就是被调函数的符号名，
/// 没有另写一份字符串标签的写法（BUG-5776）。闭包的第一个参数就是 [NativeFn.fn]，闭包必须调用（或转交）它，
/// 不能写成 `_` 再去调另一个函数：`tool/native_crates.py check` 判红闭包字面量里没用到的第一个参数。
///
/// 「交出字节」：函数签名以 `(…, *mut *mut u8 out_ptr, *mut usize out_len) -> i32` 结尾，成功时 Rust
/// 分配缓冲区、调用方读完用 `<p>_free_bytes` 还回去。各绑定不再自己 `calloc` 出参、读、释放、再
/// `free` 出参：交给 [callBytes] / [callJson]。
///
/// 只适合小 / 中等输出（一次调用一次分配）；热路径上的大输入 / 大输出继续用各包自己的 `NativeScratch`
/// 复用缓冲（按需选用，不是默认）。
final class NativeCalls {
  /// [library] 必须导出 `<prefix>_free_bytes` / `_free_string` / `_last_error`（缺了 lookup 抛
  /// [ArgumentError]）；正常路径经 [LoadedNativeLibrary.nativeCalls]，加载期就查齐了。
  NativeCalls(DynamicLibrary library, String prefix)
    : _freeBytes = library.lookupFunction<_FreeBytesC, _FreeBytesDart>(
        '${prefix}_free_bytes',
      ),
      _freeString = library.lookupFunction<_FreeStringC, _FreeStringDart>(
        '${prefix}_free_string',
      ),
      _lastError = library.lookupFunction<_LastErrorC, _LastErrorDart>(
        '${prefix}_last_error',
      );

  /// 直接给出三个公共导出（不经 `DynamicLibrary` 的宿主：本包的单元测试）。
  NativeCalls.withExports({
    required void Function(Pointer<Uint8> ptr, int len) freeBytes,
    required void Function(Pointer<Utf8> raw) freeString,
    required Pointer<Utf8> Function() lastError,
  }) : _freeBytes = freeBytes,
       _freeString = freeString,
       _lastError = lastError;

  /// `<p>_free_bytes` / `<p>_free_string` / `<p>_last_error`：加载器按它们查齐公共符号。
  static List<String> commonSymbolsOf(String prefix) => <String>[
    '${prefix}_free_bytes',
    '${prefix}_free_string',
    '${prefix}_last_error',
  ];

  final _FreeBytesDart _freeBytes;
  final _FreeStringDart _freeString;
  final _LastErrorDart _lastError;

  /// 释放原生库交出的缓冲区。
  void freeBytes(Pointer<Uint8> ptr, int len) => _freeBytes(ptr, len);

  /// 本线程最近一次失败（`<p>_last_error`，读一次就取走）；没有时为 null。
  NativeError? lastError() {
    final Pointer<Utf8> raw = _lastError();
    if (raw == nullptr) return null;
    try {
      return NativeError.fromLastErrorJson(raw.toDartString());
    } finally {
      _freeString(raw);
    }
  }

  /// 只返回状态码的调用：[invoke] 用 [fn] 的函数调一次。状态码为负（失败）时抛带本次 [lastError] 的
  /// [NativeCallException]（调用名 = [NativeFn.symbol]）；否则原样返回（非负返回值可能是计数等，调用方按它的
  /// 含义命名）。
  int check<F extends Object>(NativeFn<F> fn, int Function(F f) invoke) {
    final int status = invoke(fn.fn);
    final NativeCallException? failed = _failed(fn, status);
    if (failed != null) throw failed;
    return status;
  }

  /// 同 [check]，但失败时返回带本次 [lastError] 的 [NativeCallException] 而不是抛，成功时 null。给要按失败码
  /// 分支（`failed.status == FfiStatus.ioError`）或抛领域异常（文案用 `failed.explain(...)` 带上原因）的
  /// 调用点用；不认识的失败码原样 `throw failed`。
  NativeCallException? failure<F extends Object>(
    NativeFn<F> fn,
    int Function(F f) invoke,
  ) => _failed(fn, invoke(fn.fn));

  NativeCallException? _failed(NativeFn<Object> fn, int status) =>
      status < FfiStatus.ok
      ? NativeCallException(fn.symbol, status, lastError())
      : null;

  /// 返回句柄的调用（`fushi_ffi_core::guard_ptr` 导出）：[invoke] 用 [fn] 的函数调一次，非空原样返回；空指针时
  /// 读本次 [lastError]（带失败码）抛 [NativeCallException]。
  Pointer<T> handle<F extends Object, T extends NativeType>(
    NativeFn<F> fn,
    Pointer<T> Function(F f) invoke,
  ) {
    final Pointer<T> ptr = invoke(fn.fn);
    if (ptr != nullptr) return ptr;
    final NativeError? error = lastError();
    final int? status = error?.status;
    if (status == null) {
      throw StateError(
        '${fn.symbol} returned a null handle without recording the last error '
        '(the export is not wrapped in fushi_ffi_core::guard_ptr)',
      );
    }
    throw NativeCallException(fn.symbol, status, error);
  }

  /// 跑一次「交出字节」调用：[call] 收到 [fn] 的函数和两个出参指针，返回状态码。成功返回拷贝到 Dart 堆的
  /// 字节（原生缓冲区已释放）；失败抛 [NativeCallException]（带状态码与 [lastError]）。
  Uint8List callBytes<F extends Object>(
    NativeFn<F> fn,
    int Function(F f, Pointer<Pointer<Uint8>> outPtr, Pointer<Size> outLen)
    call,
  ) {
    final Pointer<Pointer<Uint8>> outPtr = calloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = calloc<Size>();
    try {
      final int status = call(fn.fn, outPtr, outLen);
      final Pointer<Uint8> ptr = outPtr.value;
      final int len = outLen.value;
      final NativeCallException? failed = _failed(fn, status);
      if (failed != null) {
        if (ptr != nullptr) _freeBytes(ptr, len);
        throw failed;
      }
      if (ptr == nullptr || len == 0) {
        if (ptr != nullptr) _freeBytes(ptr, len);
        return Uint8List(0);
      }
      try {
        return Uint8List.fromList(ptr.asTypedListOutOfLine(len));
      } finally {
        _freeBytes(ptr, len);
      }
    } finally {
      calloc
        ..free(outPtr)
        ..free(outLen);
    }
  }

  /// 同 [callBytes]，输出按 UTF-8 JSON 解码。
  Object? callJson<F extends Object>(
    NativeFn<F> fn,
    int Function(F f, Pointer<Pointer<Uint8>> outPtr, Pointer<Size> outLen)
    call,
  ) {
    final Uint8List bytes = callBytes(fn, call);
    return jsonDecode(utf8.decode(bytes));
  }
}

/// 原生调用失败（返回负数状态码，或返回句柄的调用给了空指针）。
final class NativeCallException implements Exception {
  const NativeCallException(this.operation, this.status, [this.error]);

  /// 哪个调用（日志用）。
  final String operation;

  /// 原生返回码（[FfiStatus]）。
  final int status;

  /// 原生库记下的原因（`<p>_last_error`）；库没记时为 null。
  final NativeError? error;

  /// 按失败码转成领域异常时的文案：[summary] 后接原生原因（有的话），原因不会在转换里丢掉。
  String explain(String summary) =>
      error == null ? summary : '$summary: $error';

  @override
  String toString() {
    final String reason = error == null ? '' : ': $error';
    return 'NativeCallException($operation): ${FfiStatus.describe(status)}$reason';
  }
}
