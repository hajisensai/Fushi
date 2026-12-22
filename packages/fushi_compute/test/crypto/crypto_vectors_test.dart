// 加密域与原 pointycastle Dart 实现逐字节一致（固定向量 crypto_vectors.json）。
//
// 原生库是硬依赖：找不到库（FUSHI_COMPUTE_LIB 或默认候选路径）这里直接失败，不 skip。
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:fushi_compute/aacs.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:test/test.dart';

import 'crypto_vector_inputs.dart';

String _sha(List<int> bytes) => hash.sha256.convert(bytes).toString();

Map<String, Object?> _vectors() {
  final String sep = Platform.pathSeparator;
  final File file = File('test${sep}crypto${sep}crypto_vectors.json');
  return jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
}

void main() {
  final Map<String, Object?> vectors = _vectors();

  test('native library and crypto symbols are loadable', () {
    expect(() => FushiComputeCrypto.instance, returnsNormally);
  });

  test('AACS mixed stream: per-unit outcome, key rotation and bytes match', () {
    final Map<String, Object?> expected =
        vectors['aacs_mixed']! as Map<String, Object?>;
    final List<String> units = (expected['units']! as List<Object?>)
        .cast<String>();
    final Uint8List stream = aacsMixedStream();
    expect(_sha(stream), expected['ciphertext_sha256'], reason: 'ciphertext');
    final AacsNativeDecoder decoder = FushiComputeAacs.instance.open(
      aacsKeys().sublist(0, 3),
    );
    final List<String> outcomes = <String>[];
    final List<AacsUnitOutcome> statuses = <AacsUnitOutcome>[];
    // 整段一次调用；失败处记下形态，从下一单元接着解（等价于旧实现逐单元调用）。
    int unit = 0;
    final int total = stream.length ~/ kAacsUnit;
    while (unit < total) {
      final AacsUnitsResult result = decoder.decryptUnits(
        Uint8List.sublistView(stream, unit * kAacsUnit),
      );
      outcomes.addAll(List<String>.filled(result.unitsDone, 'ok'));
      unit += result.unitsDone;
      if (result.ok) break;
      statuses.add(result.outcome);
      // 向量冻结的是旧实现的两类文案；新增的「数据损坏」码在旧实现里属于 key 不符那一类。
      outcomes.add(switch (result.outcome) {
        AacsUnitOutcome.noMatchingKey || AacsUnitOutcome.unitCorrupt =>
          'FormatException: AACS content decryption failed: disc key mismatch or unsupported protection',
        AacsUnitOutcome.clearUnitInvalid =>
          'FormatException: Invalid unencrypted Blu-ray transport unit',
        _ => 'outcome ${result.outcome}',
      });
      unit++;
    }
    expect(outcomes, units);
    expect(_sha(stream), expected['sha256']);
    // 新分类：首单元就用 k1 解开了，之后哪个 key 都解不开的单元一律判数据损坏，
    // 坏同步字节的明文单元判未加密单元无效；没有一处报「key 不符」。
    expect(statuses, <AacsUnitOutcome>[
      for (final String outcome in units.where((String u) => u != 'ok'))
        outcome.contains('unencrypted')
            ? AacsUnitOutcome.clearUnitInvalid
            : AacsUnitOutcome.unitCorrupt,
    ]);
  });

  group('AACS failure classes', () {
    test('all-zero unit (read error fill) is an invalid clear unit', () {
      final AacsUnitsResult result = FushiComputeAacs.instance
          .open(aacsKeys().sublist(0, 1))
          .decryptUnits(Uint8List(2 * kAacsUnit));
      expect(result.outcome, AacsUnitOutcome.clearUnitInvalid);
      expect(result.unitsDone, 0);
    });

    test('undecodable unit after a decrypted one is corrupt, not a key '
        'mismatch', () {
      final List<Uint8List> keys = aacsKeys();
      final Uint8List bad = encryptAacsUnit(keys[0], plainAacsUnit(9));
      bad[192 + 4 - 16] ^= 0x01;
      final Uint8List batch = Uint8List(2 * kAacsUnit)
        ..setAll(0, encryptAacsUnit(keys[0], plainAacsUnit(8)))
        ..setAll(kAacsUnit, bad);
      final AacsUnitsResult result = FushiComputeAacs.instance
          .open(<Uint8List>[keys[0]])
          .decryptUnits(batch);
      expect(result.outcome, AacsUnitOutcome.unitCorrupt);
      expect(result.unitsDone, 1);
    });

    test('state carries across calls: a later batch failing is corrupt', () {
      final List<Uint8List> keys = aacsKeys();
      final AacsNativeDecoder decoder = FushiComputeAacs.instance.open(
        <Uint8List>[keys[0]],
      );
      expect(
        decoder.decryptUnits(encryptAacsUnit(keys[0], plainAacsUnit(1))).ok,
        isTrue,
      );
      final AacsUnitsResult later = decoder.decryptUnits(
        encryptAacsUnit(keys[3], plainAacsUnit(2)),
      );
      expect(later.outcome, AacsUnitOutcome.unitCorrupt);
    });

    test('first encrypted unit with the wrong key stays a key mismatch', () {
      final List<Uint8List> keys = aacsKeys();
      final AacsNativeDecoder decoder = FushiComputeAacs.instance.open(
        <Uint8List>[keys[0]],
      );
      // 明文单元成功不证明 key 对。
      expect(
        decoder.decryptUnits(plainAacsUnit(3, encryptedFlag: false)).ok,
        isTrue,
      );
      final AacsUnitsResult result = decoder.decryptUnits(
        encryptAacsUnit(keys[3], plainAacsUnit(4)),
      );
      expect(result.outcome, AacsUnitOutcome.noMatchingKey);
    });

    test('encrypted unit with a zero-filled sector is corrupt from the '
        'start', () {
      final List<Uint8List> keys = aacsKeys();
      final Uint8List unit = encryptAacsUnit(keys[0], plainAacsUnit(5))
        ..fillRange(2048, 4096, 0);
      final AacsUnitsResult result = FushiComputeAacs.instance
          .open(<Uint8List>[keys[0]])
          .decryptUnits(unit);
      expect(result.outcome, AacsUnitOutcome.unitCorrupt);
    });
  });

  test('AACS failed unit and everything after it stay untouched', () {
    final List<Uint8List> keys = aacsKeys();
    final Uint8List batch = Uint8List(3 * kAacsUnit)
      ..setAll(0, encryptAacsUnit(keys[0], plainAacsUnit(1)))
      ..setAll(kAacsUnit, encryptAacsUnit(keys[3], plainAacsUnit(2)))
      ..setAll(2 * kAacsUnit, encryptAacsUnit(keys[0], plainAacsUnit(3)));
    final Uint8List original = Uint8List.fromList(batch);
    final AacsUnitsResult result = FushiComputeAacs.instance
        .open(<Uint8List>[keys[0]])
        .decryptUnits(batch);
    // 第 0 单元已用这把 key 解开：第 1 单元解不开判数据损坏。
    expect(result.outcome, AacsUnitOutcome.unitCorrupt);
    expect(result.unitsDone, 1);
    final Uint8List plain = plainAacsUnit(1);
    for (int offset = 0; offset < kAacsUnit; offset += 192) {
      plain[offset] &= 0x3f;
    }
    expect(Uint8List.sublistView(batch, 0, kAacsUnit), plain);
    expect(
      Uint8List.sublistView(batch, kAacsUnit),
      Uint8List.sublistView(original, kAacsUnit),
    );
  });

  test('AACS rejects partial units and empty key sets', () {
    final FushiComputeCrypto crypto = FushiComputeCrypto.instance;
    final AacsNativeDecoder decoder = FushiComputeAacs.instance.open(
      <Uint8List>[key16(1)],
    );
    expect(() => decoder.decryptUnits(Uint8List(6143)), throwsArgumentError);
    expect(() => decoder.decryptUnits(Uint8List(0)), throwsArgumentError);
    expect(
      () => FushiComputeAacs.instance.open(<Uint8List>[]),
      throwsArgumentError,
    );
    expect(
      () => FushiComputeAacs.instance.open(<Uint8List>[Uint8List(15)]),
      throwsArgumentError,
    );
  });

  test('AES-128 ECB block decryption matches', () {
    final Uint8List data = pseudoRandomBytes(96, 78);
    FushiComputeCrypto.instance.aes128EcbDecryptInPlace(key16(77), data);
    expect(
      _sha(data),
      (vectors['aes128_ecb']! as Map<String, Object?>)['sha256'],
    );
  });

  group('HLS AES-CBC + PKCS7', () {
    final Map<String, Object?> expected =
        vectors['hls']! as Map<String, Object?>;
    for (final HlsVectorInput input in hlsVectorInputs()) {
      test(input.name, () {
        final Map<String, Object?> want = Map<String, Object?>.of(
          expected[input.name]! as Map<String, Object?>,
        );
        expect(_sha(input.data), want.remove('input_sha256'), reason: 'input');
        Object? got;
        try {
          final Uint8List out = FushiComputeCrypto.instance.aesCbcPkcs7Decrypt(
            input.data,
            input.key,
            input.iv,
          );
          got = <String, Object?>{'length': out.length, 'sha256': _sha(out)};
        } on FormatException catch (e) {
          // 参照实现（pointycastle）抛 ArgumentError；这里的输入是源站数据，原生绑定按运行期
          // 失败抛 FormatException，消息逐字一致（BUG-5711）。
          got = <String, Object?>{'error': 'ArgumentError: ${e.message}'};
        }
        if (input.name == 'empty_input') {
          // pointycastle 对空输入抛 RangeError（越界 bug），原生绑定与长度不整同一种失败：
          // 两边都是「分片解不了」。
          expect(want['error'], startsWith('RangeError'));
          expect(got, <String, Object?>{
            'error':
                "ArgumentError: Input data length must be a multiple of cipher's block size",
          });
          return;
        }
        expect(got, want);
      });
    }
  });
}
