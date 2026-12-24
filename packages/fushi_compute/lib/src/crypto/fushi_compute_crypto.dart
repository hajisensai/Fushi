import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_compute/src/fushi_compute_library.dart';
import 'package:fushi_compute/src/native_scratch.dart';
import 'package:fushi_failures/fushi_failures.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

typedef _CbcEncryptC =
    Int32 Function(Pointer<Uint8>, Size, Pointer<Uint8>, Pointer<Uint8>, Size);
typedef _CbcEncryptDart =
    int Function(Pointer<Uint8>, int, Pointer<Uint8>, Pointer<Uint8>, int);
typedef _SyncFileC = Int32 Function(Pointer<Uint8>, Size, Pointer<Uint8>, Size);
typedef _SyncFileDart = int Function(Pointer<Uint8>, int, Pointer<Uint8>, int);
typedef _P256PublicKeyC = Int32 Function(Pointer<Uint8>, Pointer<Uint8>);
typedef _P256PublicKeyDart = int Function(Pointer<Uint8>, Pointer<Uint8>);
typedef _P256SignC =
    Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Size, Pointer<Uint8>);
typedef _P256SignDart =
    int Function(Pointer<Uint8>, Pointer<Uint8>, int, Pointer<Uint8>);

typedef _EcbC = Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Size);
typedef _EcbDart = int Function(Pointer<Uint8>, Pointer<Uint8>, int);
typedef _CbcPkcs7C =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Pointer<Uint8>,
      Size,
      Pointer<Size>,
    );
typedef _CbcPkcs7Dart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      Pointer<Uint8>,
      int,
      Pointer<Size>,
    );

/// fushi_compute 的加密域（AES / 云同步混淆 / P-256 ECDSA；AACS 在 `package:fushi_compute/aacs.dart`）。
///
/// 原生库是硬依赖：库或本域符号缺失时 [instance] 抛 [NativeLibraryUnavailableError]，
/// 没有 Dart 回退。
/// 数据经本 isolate 一块复用的原生暂存区进出（拷入 → 原地解 → 拷出，一次 memcpy 往返，
/// 实测相对 AES 可忽略）：`TypedData.address` 零拷贝只对 `@Native` 静态绑定可用，而本包
/// 按路径动态加载。单次调用处理一个 HLS 分片。
///
/// 暂存区与固定槽都由 [NativeScratch] 持有：短命 isolate 退出时由 finalizer 释放，不留下外部分配（HBK-AUDIT-004）。
final class FushiComputeCrypto implements Finalizable {
  FushiComputeCrypto._(FushiCompute lib)
    : _calls = lib.calls,
      _ecbDecrypt = NativeFn(
        'ffc_crypto_aes128_ecb_decrypt',
        (String s) =>
            lib.library.lookupFunction<_EcbC, _EcbDart>(s, isLeaf: true),
      ),
      _ecbEncrypt = NativeFn(
        'ffc_crypto_aes128_ecb_encrypt',
        (String s) =>
            lib.library.lookupFunction<_EcbC, _EcbDart>(s, isLeaf: true),
      ),
      _cbcPkcs7 = NativeFn(
        'ffc_crypto_aes_cbc_pkcs7_decrypt',
        (String s) => lib.library.lookupFunction<_CbcPkcs7C, _CbcPkcs7Dart>(
          s,
          isLeaf: true,
        ),
      ),
      _cbcEncrypt = NativeFn(
        'ffc_crypto_aes_cbc_encrypt',
        (String s) => lib.library.lookupFunction<_CbcEncryptC, _CbcEncryptDart>(
          s,
          isLeaf: true,
        ),
      ),
      _syncObfuscateFile = NativeFn(
        'ffc_crypto_sync_obfuscate_file',
        (String s) => lib.library.lookupFunction<_SyncFileC, _SyncFileDart>(s),
      ),
      _syncDeobfuscateFile = NativeFn(
        'ffc_crypto_sync_deobfuscate_file',
        (String s) => lib.library.lookupFunction<_SyncFileC, _SyncFileDart>(s),
      ),
      _p256PublicKey = NativeFn(
        'ffc_crypto_p256_public_key',
        (String s) =>
            lib.library.lookupFunction<_P256PublicKeyC, _P256PublicKeyDart>(
              s,
              isLeaf: true,
            ),
      ),
      _p256Sign = NativeFn(
        'ffc_crypto_p256_sign_sha256',
        (String s) => lib.library.lookupFunction<_P256SignC, _P256SignDart>(
          s,
          isLeaf: true,
        ),
      ),
      _p256Verify = NativeFn(
        'ffc_crypto_p256_verify_sha256',
        (String s) => lib.library.lookupFunction<_P256SignC, _P256SignDart>(
          s,
          isLeaf: true,
        ),
      );

  /// `ffc_last_error` 与状态码检查（失败抛带原因的 [NativeCallException]）。
  final NativeCalls _calls;

  final NativeFn<_EcbDart> _ecbDecrypt;
  final NativeFn<_EcbDart> _ecbEncrypt;
  final NativeFn<_CbcPkcs7Dart> _cbcPkcs7;
  final NativeFn<_CbcEncryptDart> _cbcEncrypt;
  final NativeFn<_SyncFileDart> _syncObfuscateFile;
  final NativeFn<_SyncFileDart> _syncDeobfuscateFile;
  final NativeFn<_P256PublicKeyDart> _p256PublicKey;
  final NativeFn<_P256SignDart> _p256Sign;
  final NativeFn<_P256SignDart> _p256Verify;

  // 本 isolate 的原生暂存区（随 isolate 存活；调用全是同步的，不会并发复用）。
  final NativeScratch _scratch = NativeScratch();

  // 固定槽，一块定长内存按偏移切：outLen 8 / key 32 / IV 16 / P-256 私钥 32 / 公钥点 65 /
  // 签名 64 字节。
  final NativeScratch _slots = NativeScratch.fixed(_sigAt + 64);
  static const int _keyAt = 8;
  static const int _ivAt = _keyAt + 32;
  static const int _scalarAt = _ivAt + 16;
  static const int _pointAt = _scalarAt + 32;
  static const int _sigAt = _pointAt + 65;

  Pointer<Size> get _outLen => _slots.pointer.cast<Size>();
  Pointer<Uint8> get _keyBuf => _slots.pointer + _keyAt;
  Pointer<Uint8> get _ivBuf => _slots.pointer + _ivAt;
  Pointer<Uint8> get _scalarBuf => _slots.pointer + _scalarAt;
  Pointer<Uint8> get _pointBuf => _slots.pointer + _pointAt;
  Pointer<Uint8> get _sigBuf => _slots.pointer + _sigAt;

  Pointer<Uint8> _scratchFor(int length) => _scratch.reserve(length);

  static FushiComputeCrypto? _instance;

  /// 本 isolate 的加密域绑定（首次访问时 lookup）。
  static FushiComputeCrypto get instance => _instance ??= _load();

  static FushiComputeCrypto _load() {
    final FushiCompute lib = FushiCompute.require();
    try {
      return FushiComputeCrypto._(lib);
    } on ArgumentError catch (e) {
      throw lib.missingSymbols('crypto', e.message ?? e);
    }
  }

  /// AES-128 ECB 原地加 [data]（长度须为 16 的倍数，填充由调用方做）。
  void aes128EcbEncryptInPlace(Uint8List key, Uint8List data) =>
      _ecbInPlace(_ecbEncrypt, key, data);

  /// AES-128 ECB 原地解 [data]（长度须为 16 的倍数）。
  void aes128EcbDecryptInPlace(Uint8List key, Uint8List data) =>
      _ecbInPlace(_ecbDecrypt, key, data);

  void _ecbInPlace(NativeFn<_EcbDart> op, Uint8List key, Uint8List data) {
    if (key.length != 16) {
      throw ArgumentError.value(key.length, 'key', 'AES-128 needs 16 bytes');
    }
    if (data.length % 16 != 0) {
      throw ArgumentError.value(data.length, 'data', 'not a multiple of 16');
    }
    if (data.isEmpty) return;
    _keyBuf.asTypedListOutOfLine(16).setAll(0, key);
    final Pointer<Uint8> buf = _scratchFor(data.length);
    final Uint8List view = buf.asTypedListOutOfLine(data.length)
      ..setAll(0, data);
    try {
      _calls.check(op, (f) => f(_keyBuf, buf, data.length));
    } finally {
      _keyBuf.asTypedListOutOfLine(32).fillRange(0, 32, 0);
    }
    data.setAll(0, view);
  }

  /// AES-CBC + PKCS7 解密 [data]（key 16 / 24 / 32 字节，[iv] 16 字节）。
  ///
  /// 密文、key、IV 都来自源站（HLS 分片与它的 key URI、漫画源的密文），是运行期数据：
  /// 长度不是块长整数倍、key / IV 长度非法、填充非法都抛 [FormatException]（消息与原
  /// pointycastle `PaddedBlockCipherImpl` 的一致），由下载 / 源的错误边界按「这一片解不了」
  /// 处理。
  Uint8List aesCbcPkcs7Decrypt(Uint8List data, Uint8List key, Uint8List iv) {
    if (key.length != 16 && key.length != 24 && key.length != 32) {
      throw const FormatException('Key length not 128/192/256 bits.');
    }
    if (iv.length != 16) {
      throw const FormatException(
        'Initialization vector must be the same length as block size',
      );
    }
    // 空输入：pointycastle 在这里抛的是 RangeError（它自己的越界 bug），这里与长度不整的
    // 情形一样；两者对调用方都是「这个分片解不了」。
    if (data.isEmpty || data.length % 16 != 0) {
      throw const FormatException(
        "Input data length must be a multiple of cipher's block size",
      );
    }
    _keyBuf.asTypedListOutOfLine(key.length).setAll(0, key);
    _ivBuf.asTypedListOutOfLine(16).setAll(0, iv);
    final Pointer<Uint8> buf = _scratchFor(data.length);
    final Uint8List view = buf.asTypedListOutOfLine(data.length)
      ..setAll(0, data);
    final NativeCallException? failed;
    try {
      failed = _calls.failure(
        _cbcPkcs7,
        (f) => f(_keyBuf, key.length, _ivBuf, buf, data.length, _outLen),
      );
    } finally {
      _keyBuf.asTypedListOutOfLine(32).fillRange(0, 32, 0);
    }
    if (failed != null) {
      if (failed is NativeInputRejected) {
        // 消息与 pointycastle 逐字一致（crypto_vectors.json 钉住），不拼原生原因。
        throw const FormatException('Invalid or corrupted pad block');
      }
      throw failed;
    }
    return Uint8List.fromList(Uint8List.sublistView(view, 0, _outLen.value));
  }

  /// AES-CBC 加密（不填充；[data] 长度须为 16 的倍数，key 16 / 24 / 32 字节）。
  /// 生产路径只解密，这个给测试造密文。
  Uint8List aesCbcEncryptNoPadding(
    Uint8List data,
    Uint8List key,
    Uint8List iv,
  ) {
    if (key.length != 16 && key.length != 24 && key.length != 32) {
      throw ArgumentError('Key length not 128/192/256 bits.');
    }
    if (iv.length != 16 || data.length % 16 != 0) {
      throw ArgumentError('IV must be 16 bytes and data whole blocks');
    }
    if (data.isEmpty) return Uint8List(0);
    _keyBuf.asTypedListOutOfLine(key.length).setAll(0, key);
    _ivBuf.asTypedListOutOfLine(16).setAll(0, iv);
    final Pointer<Uint8> buf = _scratchFor(data.length);
    final Uint8List view = buf.asTypedListOutOfLine(data.length)
      ..setAll(0, data);
    try {
      _calls.check(
        _cbcEncrypt,
        (f) => f(_keyBuf, key.length, _ivBuf, buf, data.length),
      );
    } finally {
      _keyBuf.asTypedListOutOfLine(32).fillRange(0, 32, 0);
    }
    return Uint8List.fromList(view);
  }

  /// 云同步「防扫盘」混淆整个文件：[destination] 写成 `魔数 + XOR(source)`（创建或截断，
  /// 同 `File.openWrite()`），读、XOR、写全在 Rust 里流式完成，Dart 只传路径。
  /// keystream = SHA-256("hibiki")，魔数 `HBKOBF 01 00`，都**永远不能改**。
  ///
  /// 同步阻塞调用：在后台 isolate 里跑（`Isolate.run`）。读写失败抛 [FileSystemException]。
  void syncObfuscateFile(String source, String destination) =>
      _syncFile(_syncObfuscateFile, 'obfuscate', source, destination);

  /// 还原 [syncObfuscateFile] 的产物：[source] 带魔数则去头 XOR 写到 [destination]，
  /// 不带魔数（旧明文 / 短于魔数）原样复制。其余同 [syncObfuscateFile]。
  void syncDeobfuscateFile(String source, String destination) =>
      _syncFile(_syncDeobfuscateFile, 'deobfuscate', source, destination);

  void _syncFile(
    NativeFn<_SyncFileDart> fn,
    String op,
    String source,
    String destination,
  ) {
    final List<int> src = utf8.encode(source);
    final List<int> dst = utf8.encode(destination);
    if (src.isEmpty || dst.isEmpty) {
      throw ArgumentError('empty path');
    }
    final Pointer<Uint8> buf = malloc<Uint8>(src.length + dst.length);
    try {
      buf.asTypedListOutOfLine(src.length + dst.length)
        ..setAll(0, src)
        ..setAll(src.length, dst);
      // 读写失败是 [NativeIoFailure]（`FileSystemException`，带两端路径与原生原因）。
      _calls.check(
        fn,
        (f) => f(buf, src.length, buf + src.length, dst.length),
        path: '$source -> $destination',
      );
    } finally {
      malloc.free(buf);
    }
  }

  /// P-256 公钥：32 字节大端私钥标量 → 65 字节未压缩点 `04‖x‖y`。
  /// 长度不对或标量不在 [1, n-1] 是调用方违约（私钥字节由 LeaderboardIdentity 先验过），
  /// 抛 [ContractError]。
  Uint8List p256PublicKey(Uint8List privateKey) {
    _loadScalar(privateKey);
    try {
      // invalidArgument = 标量不在 [1, n-1]：调用方违约，[NativeCalls.check] 抛 ContractError。
      _calls.check(_p256PublicKey, (f) => f(_scalarBuf, _pointBuf));
    } finally {
      _scalarBuf.asTypedListOutOfLine(32).fillRange(0, 32, 0);
    }
    return Uint8List.fromList(_pointBuf.asTypedListOutOfLine(65));
  }

  /// ECDSA/SHA-256 签 [message]（RFC 6979 确定性 k，不做 low-s 归一），返回 P1363
  /// `r‖s` 64 字节。
  Uint8List p256SignSha256(Uint8List privateKey, List<int> message) {
    _loadScalar(privateKey);
    final Pointer<Uint8> msg = _scratchFor(message.length);
    if (message.isNotEmpty)
      msg.asTypedListOutOfLine(message.length).setAll(0, message);
    try {
      // invalidArgument = 标量不在 [1, n-1]：调用方违约，[NativeCalls.check] 抛 ContractError。
      _calls.check(
        _p256Sign,
        (f) => f(_scalarBuf, msg, message.length, _sigBuf),
      );
    } finally {
      _scalarBuf.asTypedListOutOfLine(32).fillRange(0, 32, 0);
    }
    return Uint8List.fromList(_sigBuf.asTypedListOutOfLine(64));
  }

  /// 用 65 字节未压缩点 [publicPoint] 验 [message] 的 P1363 签名 [signature]（64 字节）。
  /// 签名不对 / 点不在曲线上 / 长度不对都返回 false，不抛。
  bool p256VerifySha256(
    Uint8List publicPoint,
    List<int> message,
    Uint8List signature,
  ) {
    if (publicPoint.length != 65 || signature.length != 64) return false;
    _pointBuf.asTypedListOutOfLine(65).setAll(0, publicPoint);
    _sigBuf.asTypedListOutOfLine(64).setAll(0, signature);
    final Pointer<Uint8> msg = _scratchFor(message.length);
    if (message.isNotEmpty)
      msg.asTypedListOutOfLine(message.length).setAll(0, message);
    final NativeCallException? failed = _calls.failure(
      _p256Verify,
      (f) => f(_pointBuf, msg, message.length, _sigBuf),
    );
    if (failed == null) return true;
    if (failed.status == FfiStatus.computeP256SignatureInvalid ||
        failed.status == FfiStatus.badInput) {
      return false;
    }
    throw failed;
  }

  void _loadScalar(Uint8List privateKey) {
    if (privateKey.length != 32) {
      throw ContractError.value(
        privateKey.length,
        'privateKey',
        'must be 32 bytes',
      );
    }
    _scalarBuf.asTypedListOutOfLine(32).setAll(0, privateKey);
  }
}
