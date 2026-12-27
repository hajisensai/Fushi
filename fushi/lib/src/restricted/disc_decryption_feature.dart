import 'dart:typed_data';

import 'package:fushi/src/restricted/restricted_slot.dart';
import 'package:fushi_engine/media/video/bluray/bluray_stream_decryption.dart';

/// How an opened disc menu will satisfy libbluray's AACS requirement.
enum BlurayMenuAacsState {
  /// No `AACS/Unit_Key_RO.inf`: libbluray never loads libaacs.
  notProtected,

  /// The module holds this disc's VUK; menus and titles decrypt natively and
  /// the same KEYDB entry lets the shared FFmpeg backend extract titles.
  keyed,

  /// AACS metadata remains but every stream is already clear.
  clear,

  /// No bundled module on this platform; the system's libaacs (if any)
  /// decides, and a failure surfaces as a native open error.
  unmanaged,
}

/// 蓝光 AACS 解密：码流会话与原盘菜单两处用。
abstract interface class DiscDecryptionFeature {
  /// 装进引擎的码流解密。
  BlurayStreamDecryption createStreamDecryption();

  /// 打开本地原盘菜单之前，把这张盘的密钥登记给随包模块。
  Future<BlurayMenuAacsState> prepareMenu(String discRoot);

  /// 远端原盘（盘目录共享）的同一件事。
  Future<BlurayMenuAacsState> prepareRemoteMenu({
    required bool sharedAacs,
    required Future<Uint8List?> Function() readUnitKeyFile,
  });
}

final RestrictedSlot<DiscDecryptionFeature> discDecryptionFeature =
    RestrictedSlot<DiscDecryptionFeature>('Blu-ray decryption');
