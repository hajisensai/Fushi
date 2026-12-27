import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/media/video/bluray/aacs_configuration.dart';
import 'package:fushi_engine/media/video/bluray/aacs_stream_relay.dart';
import 'package:fushi_engine/media/video/bluray/bluray_disc.dart';
import 'package:fushi_engine/media/video/bluray/bluray_stream_decryption.dart';
import 'package:path/path.dart' as p;

/// AACS 1 的 [BlurayStreamDecryption]：按盘 ID 查 KEYDB，经回环服务给出明文。
final class AacsStreamDecryption implements BlurayStreamDecryption {
  AacsStreamDecryption();

  final Map<
    String,
    Future<({Uint8List unitKeyFile, Uint8List volumeUniqueKey})>
  >
  _configurations = {};

  @override
  Future<DecryptedBlurayStream> open(
    String path, {
    required void Function() ensureOpen,
  }) async {
    final String? root = blurayDiscRootForFile(path);
    if (root == null || await Directory(p.join(root, 'BDSVM')).exists()) {
      throw const AacsConfigurationException(
        AacsConfigurationError.unsupportedDisc,
      );
    }
    final ({Uint8List unitKeyFile, Uint8List volumeUniqueKey}) configuration =
        await _configurations.putIfAbsent(
          root,
          () => loadAacsConfiguration(root),
        );
    ensureOpen();
    return AacsStreamRelay.open(
      streamPath: path,
      unitKeyFile: configuration.unitKeyFile,
      volumeUniqueKey: configuration.volumeUniqueKey,
    );
  }
}

/// 宿主装进 `EngineHostBindings.blurayStreamDecryption` 的工厂。
BlurayStreamDecryption createAacsStreamDecryption() => AacsStreamDecryption();
