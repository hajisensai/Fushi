import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_failures/fushi_failures.dart';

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

  /// fushi_compute Discord 动态：客户端没启动（`ffc_presence_set` 在 start 之前 / stop 之后）。
  static const int computePresenceNotStarted = -440;

  /// fushi_compute Kindle 电子书：有加密（DRM），不解密。
  static const int computeKindleEncrypted = -450;

  /// fushi_compute Kindle 电子书：KFX / Topaz / 印刷复刻版，或不是 Kindle 书。
  static const int computeKindleUnsupported = -451;

  /// fushi_compute Kindle 电子书：展开后超过上限。
  static const int computeKindleTooLarge = -452;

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
    computePresenceNotStarted => 'presence client not started',
    computeKindleEncrypted => 'encrypted Kindle book',
    computeKindleUnsupported => 'unsupported Kindle book',
    computeKindleTooLarge => 'Kindle book too large',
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
/// 返回码的成败与失败定性只在这里判断：绑定把要调的 [NativeFn] 和「怎么调它」的闭包交给 [check]（失败就抛）
/// 或 [failure]（要按失败码分支 / 抛领域异常时），返回句柄的调用交给 [handle]；绑定里不自己拿返回码和
/// `FfiStatus.ok` / `0` 比较、不按原始返回码分流后抛（守卫 `ffi_guard_first_guard_test.dart`），所以每个
/// 失败都带着 `<p>_last_error` 的原因，同一个返回码在任何库、任何绑定里都是同一种失败类型（[classify]）。
/// 这些入口只收 [NativeFn]、由它们自己调用 [NativeFn.fn]：失败报告里的调用名就是被调函数的符号名，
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

  /// 原生返回码的失败定性——**唯一**的映射，所有第一方库共用（BUG-5657：边界收窄成 `on Exception`
  /// 后，运行期失败必须是 [Exception]、编程错误必须穿过边界，`StateError` 说不清是哪一种）：
  ///
  /// * 非负：成功，返回 null；
  /// * [FfiStatus.badInput]，或 [inputStatuses] 里的码（这个调用的内核按**输入数据**拒收，例如
  ///   galcal 的搜索框落到图外、标签写入的数字字段非法都返回 [FfiStatus.invalidArgument]，而这些值
  ///   来自文件 / 用户）→ [NativeInputRejected]（同时是 [FormatException]），运行期失败；
  /// * [FfiStatus.ioError] → [NativeIoFailure]（同时是 [FileSystemException]，带 [path]），运行期失败；
  /// * [FfiStatus.cancelled] → [NativeCallCancelled]，运行期——取消只有这一个类型；
  /// * crate 专属号段（`<= -200`，见 `fushi_ffi_core::ranges`）→ [NativeCallException]：域失败，绑定按
  ///   `failed.status` 翻成本域的领域异常（文案用 `failed.explain(...)`），不认识的原样抛；
  /// * [FfiStatus.nullArgument] / [FfiStatus.invalidArgument]（不在 [inputStatuses] 里时）/
  ///   [FfiStatus.bufferTooSmall]：调用方交了不合法的参数，违反调用契约 → **直接抛** [ContractError]；
  /// * [FfiStatus.panic] 与公共段里没定义的码：Dart 绑定与内核之间的契约被破坏 → **直接抛**
  ///   [InvariantError]。两种编程错误都带原生原因、穿过 `on Exception` 边界进未处理异常报告；没有绑定
  ///   需要按它们分支，所以不作为返回值交出去。
  static NativeCallException? classify(
    String operation,
    int status,
    NativeError? error, {
    Set<int> inputStatuses = const <int>{},
    String? path,
  }) {
    if (status >= FfiStatus.ok) return null;
    if (status == FfiStatus.badInput || inputStatuses.contains(status)) {
      return NativeInputRejected(operation, status, error);
    }
    if (status <= _crateRangeTop) {
      return NativeCallException(operation, status, error);
    }
    final String reason = error == null ? '' : ': $error';
    switch (status) {
      case FfiStatus.ioError:
        return NativeIoFailure(operation, status, error, path);
      case FfiStatus.cancelled:
        return NativeCallCancelled(operation, status, error);
      case FfiStatus.nullArgument:
      case FfiStatus.invalidArgument:
      case FfiStatus.bufferTooSmall:
        throw ContractError('$operation: ${FfiStatus.describe(status)}$reason');
      default:
        throw InvariantError(
          '$operation: ${FfiStatus.describe(status)}$reason',
        );
    }
  }

  /// crate 专属号段的上界（`fushi_ffi_core::ranges`：music `-200..=-299` 起，往下都是专属段）。
  static const int _crateRangeTop = -200;

  /// 只返回状态码的调用：[invoke] 用 [fn] 的函数调一次。状态码为负（失败）时抛 [classify] 定性后的失败（带本次
  /// [lastError]，调用名 = [NativeFn.symbol]）；否则原样返回（非负返回值可能是计数等，调用方按它的含义命名）。
  int check<F extends Object>(
    NativeFn<F> fn,
    int Function(F f) invoke, {
    Set<int> inputStatuses = const <int>{},
    String? path,
  }) {
    final int status = invoke(fn.fn);
    final NativeCallException? failed = _failed(
      fn,
      status,
      inputStatuses: inputStatuses,
      path: path,
    );
    if (failed != null) throw failed;
    return status;
  }

  /// 同 [check]，但运行期失败时返回 [classify] 定性后的失败（带本次 [lastError]）而不是抛，成功时 null；编程
  /// 错误（契约 / 不变式）在这里直接抛。给要按失败码分支（`failed.status == FfiStatus.ioError`）或抛
  /// 领域异常（文案用 `failed.explain(...)` 带上原因）的调用点用；不认识的失败码原样 `throw failed`。
  NativeCallException? failure<F extends Object>(
    NativeFn<F> fn,
    int Function(F f) invoke, {
    Set<int> inputStatuses = const <int>{},
    String? path,
  }) => _failed(fn, invoke(fn.fn), inputStatuses: inputStatuses, path: path);

  /// 「先问长度」协议的调用（出参写所需长度、容量不够返回 [FfiStatus.bufferTooSmall]）：容量不够是协议里的
  /// 正常应答，返回 false 让调用方按出参里的长度重调；成功返回 true；其余失败同 [check] 定性后抛。
  ///
  /// [FfiStatus.bufferTooSmall] 交给 [classify] 是调用契约被破坏（[ContractError]）——那是不走这条协议的
  /// 调用把缓冲区给小了。走协议的调用只经这里，不在绑定里拿原始返回码和 `bufferTooSmall` 比较。
  bool checkFits<F extends Object>(
    NativeFn<F> fn,
    int Function(F f) invoke, {
    Set<int> inputStatuses = const <int>{},
    String? path,
  }) {
    final int status = invoke(fn.fn);
    if (status == FfiStatus.bufferTooSmall) {
      // 导出在 guard 里照样记了原因：读走它，别让下一次失败读到这条陈旧的。
      lastError();
      return false;
    }
    final NativeCallException? failed = _failed(
      fn,
      status,
      inputStatuses: inputStatuses,
      path: path,
    );
    if (failed != null) throw failed;
    return true;
  }

  NativeCallException? _failed(
    NativeFn<Object> fn,
    int status, {
    required Set<int> inputStatuses,
    required String? path,
  }) => status < FfiStatus.ok
      ? classify(
          fn.symbol,
          status,
          lastError(),
          inputStatuses: inputStatuses,
          path: path,
        )
      : null;

  /// 返回句柄的调用（`fushi_ffi_core::guard_ptr` 导出）：[invoke] 用 [fn] 的函数调一次，非空原样返回；空指针时
  /// 读本次 [lastError]（带失败码）抛 [classify] 定性后的失败。
  Pointer<T> handle<F extends Object, T extends NativeType>(
    NativeFn<F> fn,
    Pointer<T> Function(F f) invoke, {
    Set<int> inputStatuses = const <int>{},
    String? path,
  }) {
    final Pointer<T> ptr = invoke(fn.fn);
    if (ptr != nullptr) return ptr;
    final NativeError? error = lastError();
    final int? status = error?.status;
    if (status == null || status >= FfiStatus.ok) {
      throw InvariantError(
        '${fn.symbol} returned a null handle without recording the last error '
        '(the export is not wrapped in fushi_ffi_core::guard_ptr)',
      );
    }
    throw classify(
      fn.symbol,
      status,
      error,
      inputStatuses: inputStatuses,
      path: path,
    )!;
  }

  /// 跑一次「交出字节」调用：[call] 收到 [fn] 的函数和两个出参指针，返回状态码。成功返回拷贝到 Dart 堆的
  /// 字节（原生缓冲区已释放）；失败抛 [classify] 定性后的失败（带状态码与 [lastError]）。
  Uint8List callBytes<F extends Object>(
    NativeFn<F> fn,
    int Function(F f, Pointer<Pointer<Uint8>> outPtr, Pointer<Size> outLen)
    call, {
    Set<int> inputStatuses = const <int>{},
    String? path,
  }) {
    final Pointer<Pointer<Uint8>> outPtr = calloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = calloc<Size>();
    try {
      final int status = call(fn.fn, outPtr, outLen);
      final Pointer<Uint8> ptr = outPtr.value;
      final int len = outLen.value;
      if (status < FfiStatus.ok) {
        if (ptr != nullptr) _freeBytes(ptr, len);
        throw _failed(fn, status, inputStatuses: inputStatuses, path: path)!;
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
    call, {
    Set<int> inputStatuses = const <int>{},
    String? path,
  }) {
    final Uint8List bytes = callBytes(
      fn,
      call,
      inputStatuses: inputStatuses,
      path: path,
    );
    return jsonDecode(utf8.decode(bytes));
  }
}

/// 原生调用的运行期失败（返回负数状态码，或返回句柄的调用给了空指针），定性见 [NativeCalls.classify]。
/// 本类型本身是 crate 专属号段里的**域失败**；通用码的运行期失败是它的子类型：
/// [NativeInputRejected]（`badInput`）、[NativeIoFailure]（`ioError`）、[NativeCallCancelled]
/// （`cancelled`）。编程错误（契约 / 不变式）不是它，是 [ContractError] / [InvariantError]。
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

/// 内核按输入数据拒收（[FfiStatus.badInput]，或这个调用声明为「按输入拒收」的码）：文件 / 源站 / 用户
/// 内容坏了。同时是 [FormatException]，不可信数据的边界照常按「这份数据坏了」接住。
final class NativeInputRejected extends NativeCallException
    implements FormatException {
  const NativeInputRejected(super.operation, super.status, [super.error]);

  @override
  String get message => explain('$operation rejected its input');

  @override
  Object? get source => null;

  @override
  int? get offset => null;
}

/// 原生侧读写文件 / 设备失败（[FfiStatus.ioError]）。同时是 [FileSystemException]。
final class NativeIoFailure extends NativeCallException
    implements FileSystemException {
  const NativeIoFailure(
    super.operation,
    super.status, [
    super.error,
    this.path,
  ]);

  /// 失败的调用正在处理的文件（绑定给了的话）。
  @override
  final String? path;

  @override
  String get message => explain('$operation failed with an I/O error');

  @override
  OSError? get osError => null;
}

/// 原生调用被调用方取消（[FfiStatus.cancelled]，例如整文件哈希的取消标志被置位：原生侧已停下、已关
/// 文件）。取消只有这一个类型。
final class NativeCallCancelled extends NativeCallException {
  const NativeCallCancelled(super.operation, super.status, [super.error]);
}
