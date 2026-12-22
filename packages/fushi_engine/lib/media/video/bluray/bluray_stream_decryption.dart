/// 加密蓝光码流的解密口：接口与失败类型。
///
/// 实现（密钥查找、AES、回环服务）在 `aacs_*.dart`，是商店受限能力：由宿主经
/// `EngineHostBindings.blurayStreamDecryption` 装进来，iOS 构建不带。公共代码只认这里的接口，
/// 读得懂的失败也只有这里的类型。
library;

import 'package:fushi_compute/fushi_compute.dart'
    show NativeCallException, NativeError;
import 'package:fushi_engine/media/video/bluray/bluray_encryption.dart'
    show kBlurayAlignedUnitBytes;

/// 一段正在对外提供明文的码流；[url] 是只在本机可达的短命地址。
abstract interface class DecryptedBlurayStream {
  String get url;

  Future<void> close();
}

/// 一个媒体会话的解密：同一张盘的播放配置在会话内只取一次。
abstract interface class BlurayStreamDecryption {
  /// 打开 [path]（已判定为密文）。取到配置之后、开流之前调一次 [ensureOpen]：会话此时已关
  /// 就由它抛，不再起流。
  Future<DecryptedBlurayStream> open(
    String path, {
    required void Function() ensureOpen,
  });
}

/// 给一个新会话建解密；null = 本构建 / 本平台不带解密，密文如实报「仍是加密码流」。
typedef BlurayStreamDecryptionFactory = BlurayStreamDecryption? Function();

enum AacsConfigurationError {
  missingConfiguration,
  networkFailure,
  unsupportedDisc,
  discNotMatched,
  invalidConfiguration,
}

class AacsConfigurationException implements Exception {
  const AacsConfigurationException(this.code);
  final AacsConfigurationError code;

  @override
  String toString() => 'AacsConfigurationException(${code.name})';
}

/// Why an aligned unit could not be decrypted.
enum AacsUnitFailure {
  /// The unit's bytes are damaged; the disc key is not at fault. Either the
  /// unit is marked unencrypted but is not a valid MPEG-TS unit (a zero-filled
  /// read error lands here), it contains a zero-filled 2048-byte sector, or no
  /// disc key decrypts it although this stream already decrypted units with
  /// the same keys.
  corruptData,

  /// No disc key decrypts the unit and nothing yet proves the keys right:
  /// a KEYDB entry that does not match the disc, unsupported protection, or a
  /// damaged first encrypted unit. The data alone cannot tell these apart.
  keyMismatchOrCorrupt,
}

/// A unit failed to decrypt. [unitOffset] is the unit's byte offset in the
/// stream file named [streamName] (a bare file name, never a full path).
///
/// Still a [FormatException], so existing `on FormatException` handlers keep
/// working; decoding stops at this unit either way.
final class AacsUnitDecryptException extends FormatException {
  AacsUnitDecryptException({
    required this.failure,
    required this.unitOffset,
    this.streamName,
    this.markedUnencrypted = false,
    this.zeroFilled = false,
    this.zeroSector = false,
    this.nativeFailure,
  }) : super(
         _describe(
           failure,
           unitOffset,
           streamName,
           markedUnencrypted,
           zeroFilled,
           zeroSector,
           nativeFailure,
         ),
       );

  final AacsUnitFailure failure;
  final int unitOffset;
  final String? streamName;

  /// The unit's header says it is not encrypted, yet it is not a valid
  /// transport unit (no key is involved in reading it).
  final bool markedUnencrypted;

  /// The whole 6144-byte unit is zero (typical read-error fill).
  final bool zeroFilled;

  /// At least one 2048-byte sector of the unit is zero.
  final bool zeroSector;

  /// The native decoder's failure (its status and the `ffc_last_error`
  /// reason); the message ends with that reason so it is never dropped.
  final NativeCallException? nativeFailure;

  static String _describe(
    AacsUnitFailure failure,
    int unitOffset,
    String? streamName,
    bool markedUnencrypted,
    bool zeroFilled,
    bool zeroSector,
    NativeCallException? nativeFailure,
  ) {
    final NativeError? reason = nativeFailure?.error;
    final String native = reason == null ? '' : ' (native: $reason)';
    final String where =
        '${streamName ?? 'the stream'} at byte $unitOffset '
        '(aligned unit ${unitOffset ~/ kBlurayAlignedUnitBytes})';
    final String summary = switch (failure) {
      AacsUnitFailure.corruptData when zeroFilled =>
        'Corrupt Blu-ray stream data in $where: the unit is all zero, typically '
            'a disc read error filled with zeros; not a disc key problem',
      AacsUnitFailure.corruptData when zeroSector =>
        'Corrupt Blu-ray stream data in $where: the unit contains a '
            'zero-filled 2048-byte sector (disc read error); not a disc key '
            'problem',
      AacsUnitFailure.corruptData when markedUnencrypted =>
        'Corrupt Blu-ray stream data in $where: the unit is marked unencrypted '
            'but is not a valid MPEG-TS unit; not a disc key problem',
      AacsUnitFailure.corruptData =>
        'Corrupt Blu-ray stream data in $where: earlier units of this stream '
            'decrypted with the disc key but this one does not decode; the '
            'disc or its copy is damaged',
      AacsUnitFailure.keyMismatchOrCorrupt =>
        'AACS decryption failed in $where: the disc key does not match '
            '(check KEYDB.cfg), the protection is unsupported, or the data is '
            'damaged',
    };
    return '$summary$native';
  }
}
