/// 更新清单的离线签名：验签与重放下限（BUG-6456）。
///
/// 清单会从第三方 GitHub 镜像取回，TLS 只证明「这是那个镜像」。CI 用离线生成的私钥签名，
/// 客户端用内置公钥验，走哪个镜像都一样。签名端是 `tool/sign_update_manifest.py`，启用
/// 步骤见 `docs/agent/release.md`「更新清单签名」。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/updates/release_model.dart';

/// 受信公钥：P-256 未压缩点（65 字节）的 base64，由 `sign_update_manifest.py public-key`
/// 打印。空 = 不启用签名，客户端读未签名的清单。换钥匙时新旧两把并存一个过渡期。
const List<String> kUpdateManifestPublicKeys = <String>[
  // 主用：私钥是仓库 secret UPDATE_MANIFEST_SIGNING_KEY。
  'BGmzCF9bbgUqJeXK9QdrFjWqeXNY4sbpGSlmOQ3ANkan/Ssn1iAtaubY/m9rImkBPtEwITlr41M+QGpFQDJaP4k=',
  // 备用：主用丢失或泄露时换上。
  'BF1lDVyMimUzhTc1su0kpNS1JQT3nnXDUTS7P5xAWFy3xfMzTEqht6nsYszmxAQ9x2tJS9nxLXH3v70cNJk0BbQ=',
];

/// 未签名清单 URL → 签名清单 URL。清单与签名装在同一个文件里，镜像 / CDN 的缓存不会让
/// 两者对不上版本。
String signedManifestUrl(String manifestUrl) =>
    manifestUrl.replaceFirst(RegExp(r'\.json$'), '.signed.json');

/// 被签名的字节：用途 + 签名时刻 + 清单原始字节。与签名端逐字节一致。
Uint8List updateManifestSigningInput(int signedAtMs, List<int> manifest) =>
    Uint8List.fromList(<int>[
      ...utf8.encode('fushi-update-manifest-v1\n$signedAtMs\n'),
      ...manifest,
    ]);

/// 拆开签名清单并验签，返回清单原文与签名时刻（毫秒 epoch）。
///
/// 结构不对或没有一把 [publicKeys] 验得过都抛 [FormatException]。
({String body, int signedAtMs}) openSignedUpdateManifest(
  String envelope, {
  required List<String> publicKeys,
}) {
  final Object? decoded = jsonDecode(envelope);
  if (decoded case {
    'payload': final String payload,
    'signedAt': final int signedAtMs,
    'signature': final String signature,
  }) {
    final Uint8List manifest = base64Decode(payload);
    final Uint8List message = updateManifestSigningInput(signedAtMs, manifest);
    final Uint8List sig = base64Decode(signature);
    for (final String key in publicKeys) {
      if (FushiComputeCrypto.instance.p256VerifySha256(
        base64Decode(key),
        message,
        sig,
      )) {
        return (body: utf8.decode(manifest), signedAtMs: signedAtMs);
      }
    }
    throw const FormatException('update manifest signature mismatch');
  }
  throw const FormatException('malformed signed update manifest');
}

/// 本机在 [channel] 上接受过的最新签名时刻；[stored] 是持久化的 JSON（无 / 损坏 → 0）。
///
/// 旧清单的签名永远有效，镜像可以一直重放它，所以签名时刻不许倒退。比的是签名时刻而不是
/// 发布序号：维护者撤回坏版本时会把清单改回旧版重签，那要能生效。
int signedManifestFloor(String stored, UpdateChannel channel) {
  final Object? at = _decodeFloors(stored)[channel.name];
  return at is int ? at : 0;
}

/// 把 [channel] 的下限抬到 [signedAtMs]（只升不降），返回新的持久化值。
String raiseSignedManifestFloor(
  String stored,
  UpdateChannel channel,
  int signedAtMs,
) {
  if (signedAtMs <= signedManifestFloor(stored, channel)) return stored;
  return jsonEncode(<String, Object?>{
    ..._decodeFloors(stored),
    channel.name: signedAtMs,
  });
}

Map<String, Object?> _decodeFloors(String stored) {
  try {
    final Object? decoded = jsonDecode(stored);
    if (decoded is Map<String, Object?>) return decoded;
  } on FormatException {
    // 空串 / 损坏：当作没有记录。
  }
  return const <String, Object?>{};
}
