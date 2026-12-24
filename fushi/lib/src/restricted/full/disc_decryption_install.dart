import 'dart:typed_data';

import 'package:fushi/src/media/video/bluray_aacs_module.dart';
import 'package:fushi/src/restricted/disc_decryption_feature.dart';
import 'package:fushi_engine/media/video/bluray/aacs_stream_decryption.dart';
import 'package:fushi_engine/media/video/bluray/bluray_stream_decryption.dart';

/// 装上蓝光 AACS 解密的实现。
void installDiscDecryptionFeature() =>
    discDecryptionFeature.install(const _DiscDecryptionFeature());

final class _DiscDecryptionFeature implements DiscDecryptionFeature {
  const _DiscDecryptionFeature();

  @override
  BlurayStreamDecryption createStreamDecryption() =>
      createAacsStreamDecryption();

  @override
  Future<BlurayMenuAacsState> prepareMenu(String discRoot) =>
      prepareBlurayMenuAacs(discRoot);

  @override
  Future<BlurayMenuAacsState> prepareRemoteMenu({
    required bool sharedAacs,
    required Future<Uint8List?> Function() readUnitKeyFile,
  }) => prepareRemoteBlurayMenuAacs(
    sharedAacs: sharedAacs,
    readUnitKeyFile: readUnitKeyFile,
  );
}
