/// AACS 蓝光内容解密的绑定（`ffc_crypto_aacs_*`，native/fushi_compute 的 cargo 特性 `aacs`）。
///
/// 单独成库、不从 `fushi_compute.dart` 导出：iOS 伞形库不编这组符号（native/crates.json
/// `platforms.ios.without`），每个域的绑定在首次使用时整组 lookup，混在别的域里会让那个域在 iOS 上
/// 一起不可用。只有装进 `EngineHostBindings.blurayStreamDecryption` 的实现会走到这里，iOS 不带。
library;

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_compute/src/fushi_compute_library.dart';
import 'package:fushi_compute/src/native_scratch.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

typedef _OpenC = Int32 Function(Pointer<Uint8>, Size, Pointer<Pointer<Void>>);
typedef _OpenDart = int Function(Pointer<Uint8>, int, Pointer<Pointer<Void>>);
typedef _CloseC = Void Function(Pointer<Void>);
typedef _DecryptC =
    Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Pointer<Size>);
typedef _DecryptDart =
    int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Size>);

/// `ffc_crypto_aacs_*` 的绑定；数据经本 isolate 一块复用的原生暂存区进出（同
/// `FushiComputeCrypto`）。relay 每次起一个短命 isolate，退出时由 finalizer 释放
/// （HBK-AUDIT-004）。
final class FushiComputeAacs implements Finalizable {
  FushiComputeAacs._(FushiCompute lib)
    : _calls = lib.calls,
      _open = NativeFn(
        'ffc_crypto_aacs_open',
        (String s) => lib.library.lookupFunction<_OpenC, _OpenDart>(s),
      ),
      _close = NativeFinalizer(
        NativeFn(
          'ffc_crypto_aacs_close',
          (String s) => lib.library.lookup<NativeFunction<_CloseC>>(s),
        ).fn.cast(),
      ),
      _decrypt = NativeFn(
        'ffc_crypto_aacs_decrypt_units',
        (String s) => lib.library.lookupFunction<_DecryptC, _DecryptDart>(
          s,
          isLeaf: true,
        ),
      );

  final NativeCalls _calls;
  final NativeFn<_OpenDart> _open;
  final NativeFinalizer _close;
  final NativeFn<_DecryptDart> _decrypt;

  final NativeScratch _scratch = NativeScratch();

  static FushiComputeAacs? _instance;

  /// 本 isolate 的绑定（首次访问时 lookup）。
  static FushiComputeAacs get instance => _instance ??= _load();

  static FushiComputeAacs _load() {
    final FushiCompute lib = FushiCompute.require();
    try {
      return FushiComputeAacs._(lib);
    } on ArgumentError catch (e) {
      throw lib.missingSymbols('aacs', e.message ?? e);
    }
  }

  /// 建一个 AACS 内容解码器（每个 unit key 16 字节，至少一个）。
  AacsNativeDecoder open(List<Uint8List> unitKeys) {
    if (unitKeys.isEmpty) {
      throw ArgumentError.value(unitKeys, 'unitKeys', 'empty');
    }
    final Uint8List packed = Uint8List(unitKeys.length * 16);
    for (int i = 0; i < unitKeys.length; i++) {
      if (unitKeys[i].length != 16) {
        throw ArgumentError.value(unitKeys[i].length, 'unitKeys[$i]');
      }
      packed.setAll(i * 16, unitKeys[i]);
    }
    final Pointer<Uint8> keys = malloc<Uint8>(packed.length);
    final Pointer<Pointer<Void>> handle = calloc<Pointer<Void>>();
    try {
      keys.asTypedListOutOfLine(packed.length).setAll(0, packed);

      _calls.check(_open, (f) => f(keys, unitKeys.length, handle));
      return AacsNativeDecoder._(this, handle.value);
    } finally {
      keys.asTypedListOutOfLine(packed.length).fillRange(0, packed.length, 0);
      packed.fillRange(0, packed.length, 0);
      malloc.free(keys);
      calloc.free(handle);
    }
  }
}

/// 一批 AACS 单元解到哪儿停下（[AacsNativeDecoder.decryptUnits] 的结局）。域码只在本库里认，
/// 调用方按这个枚举分支，不碰原生返回码。
enum AacsUnitOutcome {
  /// 全部解完。
  ok,

  /// 未加密单元的 TS 同步字节不对（`FfiStatus.computeAacsClearUnitInvalid`）：数据损坏或不是
  /// M2TS，与密钥无关。
  clearUnitInvalid,

  /// 密钥不符、不支持的保护，或首个加密单元就坏了（`FfiStatus.computeAacsNoMatchingKey`）。
  noMatchingKey,

  /// 数据损坏、不是密钥问题（`FfiStatus.computeAacsUnitCorrupt`）。
  unitCorrupt;

  /// 「这个单元没解开」的域失败 → 结局；不是这三种域失败时为 null（调用方原样抛）。
  static AacsUnitOutcome? ofFailure(NativeCallException failed) =>
      switch (failed.status) {
        FfiStatus.computeAacsClearUnitInvalid => clearUnitInvalid,
        FfiStatus.computeAacsNoMatchingKey => noMatchingKey,
        FfiStatus.computeAacsUnitCorrupt => unitCorrupt,
        _ => null,
      };
}

/// [AacsNativeDecoder.decryptUnits] 的结果。
final class AacsUnitsResult {
  const AacsUnitsResult(this.outcome, this.unitsDone, [this.failure]);

  final AacsUnitOutcome outcome;

  /// 成功解完的单元数；失败时等于失败单元的下标（该单元及其后保持原样）。
  final int unitsDone;

  /// 某个单元没解开时的原生失败（带 `ffc_last_error` 的原因，日志 / 诊断用）；全部解完时为 null。
  final NativeCallException? failure;

  bool get ok => outcome == AacsUnitOutcome.ok;
}

/// 原生侧持有 unit key 与「上次命中的 key」的 AACS 解码器。随 Dart 对象回收释放。
final class AacsNativeDecoder implements Finalizable {
  AacsNativeDecoder._(this._aacs, this._handle) {
    _aacs._close.attach(this, _handle, detach: this);
  }

  final FushiComputeAacs _aacs;
  final Pointer<Void> _handle;

  /// 「解完单元数」输出槽。
  final NativeScratch _done = NativeScratch.fixed(8);

  /// 单元长度。
  static const int unitLength = 6144;

  /// 原地解 [units]（长度须为 6144 的正整数倍），一次 FFI 调用处理全部单元。
  AacsUnitsResult decryptUnits(Uint8List units) {
    if (units.isEmpty || units.length % unitLength != 0) {
      throw ArgumentError.value(units.length, 'units', 'not whole AACS units');
    }
    final Pointer<Uint8> buf = _aacs._scratch.reserve(units.length);
    final Uint8List view = buf.asTypedListOutOfLine(units.length)
      ..setAll(0, units);
    final Pointer<Size> doneOut = _done.pointer.cast<Size>();
    final NativeCallException? failed = _aacs._calls.failure(
      _aacs._decrypt,
      (f) => f(_handle, buf, units.length, doneOut),
    );
    // 「这个单元没解开」的三种域失败经 [AacsUnitsResult] 交回；其余失败直接抛。
    final AacsUnitOutcome outcome = failed == null
        ? AacsUnitOutcome.ok
        : AacsUnitOutcome.ofFailure(failed) ?? (throw failed);
    final int done = doneOut.value;
    // 只拷回成功的单元：失败单元及其后保持调用方原样。
    if (done > 0) units.setRange(0, done * unitLength, view);
    return AacsUnitsResult(outcome, done, failed);
  }
}
