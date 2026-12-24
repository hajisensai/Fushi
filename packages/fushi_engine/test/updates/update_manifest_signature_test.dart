import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/updates/release_model.dart';
import 'package:fushi_engine/updates/update_manifest_signature.dart';
import 'package:test/test.dart';

Uint8List _privateKey(int seed) => Uint8List(32)..[31] = seed;

String _publicKey(int seed) =>
    base64Encode(FushiComputeCrypto.instance.p256PublicKey(_privateKey(seed)));

Map<String, Object?> _sign(String manifest, {int seed = 7, int at = 1000}) {
  final List<int> bytes = utf8.encode(manifest);
  return <String, Object?>{
    'payload': base64Encode(bytes),
    'signedAt': at,
    'signature': base64Encode(
      FushiComputeCrypto.instance.p256SignSha256(
        _privateKey(seed),
        updateManifestSigningInput(at, bytes),
      ),
    ),
  };
}

void main() {
  final List<String> trusted = <String>[_publicKey(7)];

  ({String body, int signedAtMs}) open(
    Object? envelope, [
    List<String>? keys,
  ]) => openSignedUpdateManifest(
    jsonEncode(envelope),
    publicKeys: keys ?? trusted,
  );

  test('内置公钥都是合法的 P-256 点', () {
    for (final String key in kUpdateManifestPublicKeys) {
      expect(base64Decode(key), hasLength(65), reason: key);
      expect(base64Decode(key).first, 4, reason: key);
    }
  });

  test('验签通过还原清单原文；换钥匙期间任一把验得过即可', () {
    const String manifest = '{ "notes": "更新说明" }\n';
    expect(open(_sign(manifest)), (body: manifest, signedAtMs: 1000));
    expect(
      open(_sign(manifest), <String>[_publicKey(9), ...trusted]).body,
      manifest,
    );
  });

  test('清单、签名时刻、签名任一被改，或钥匙不对，都拒绝', () {
    final Map<String, Object?> good = _sign('{"tag":"v1"}');
    final List<Object?> bad = <Object?>[
      <String, Object?>{
        ...good,
        'payload': base64Encode(utf8.encode('{"tag":"v2"}')),
      },
      // 签名时刻也在签名里，旧清单不能改个新时刻再发。
      <String, Object?>{...good, 'signedAt': 1001},
      <String, Object?>{...good, 'signature': base64Encode(Uint8List(64))},
      <String, Object?>{...good, 'signature': ''},
      _sign('{"tag":"v1"}', seed: 9),
      <String, Object?>{'payload': good['payload']},
      <Object?>[],
    ];
    for (final Object? envelope in bad) {
      expect(() => open(envelope), throwsFormatException, reason: '$envelope');
    }
    expect(() => open(good, <String>[]), throwsFormatException);
    expect(
      () => openSignedUpdateManifest('<html>', publicKeys: trusted),
      throwsFormatException,
    );
  });

  test('重放下限按通道分开、只升不降，损坏的记录当作没有', () {
    String stored = raiseSignedManifestFloor('', UpdateChannel.debug, 50);
    stored = raiseSignedManifestFloor(stored, UpdateChannel.stable, 20);
    stored = raiseSignedManifestFloor(stored, UpdateChannel.debug, 40);
    expect(signedManifestFloor(stored, UpdateChannel.debug), 50);
    expect(signedManifestFloor(stored, UpdateChannel.stable), 20);
    expect(signedManifestFloor(stored, UpdateChannel.beta), 0);
    expect(signedManifestFloor('{oops', UpdateChannel.debug), 0);
    expect(signedManifestFloor('[]', UpdateChannel.debug), 0);
  });
}
