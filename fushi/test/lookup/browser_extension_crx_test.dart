// 扩展的 .crx 导出（反馈 Y--0lfv6YP）：CRX3 结构、签名、扩展 ID 稳定。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/browser_extension_crx.dart';
import 'package:fushi_compute/fushi_compute.dart';

/// protobuf length-delimited 字段：字段号 → 内容（crx 头只有这一种 wire type）。
Map<int, Uint8List> _parseProto(Uint8List bytes) {
  final Map<int, Uint8List> out = <int, Uint8List>{};
  int pos = 0;
  int varint() {
    int value = 0;
    int shift = 0;
    while (true) {
      final int b = bytes[pos++];
      value |= (b & 0x7f) << shift;
      if (b < 0x80) return value;
      shift += 7;
    }
  }

  while (pos < bytes.length) {
    final int tag = varint();
    expect(tag & 7, 2);
    final int length = varint();
    out[tag >> 3] = bytes.sublist(pos, pos + length);
    pos += length;
  }
  return out;
}

/// DER `SEQUENCE { INTEGER r, INTEGER s }` → P1363。
Uint8List _derToP1363(Uint8List der) {
  expect(der[0], 0x30);
  expect(der[1], der.length - 2);
  final Uint8List out = Uint8List(64);
  int pos = 2;
  for (int i = 0; i < 2; i++) {
    expect(der[pos], 0x02);
    final int length = der[pos + 1];
    Uint8List value = der.sublist(pos + 2, pos + 2 + length);
    expect(value[0] < 0x80, isTrue, reason: 'DER 整数不能是负数');
    if (value.length == 33) value = value.sublist(1);
    out.setRange(32 * (i + 1) - value.length, 32 * (i + 1), value);
    pos += 2 + length;
  }
  expect(pos, der.length);
  return out;
}

({Uint8List crxId, Uint8List spki, Uint8List zip}) _verifyCrx(Uint8List crx) {
  final ByteData view = ByteData.sublistView(crx);
  expect(ascii.decode(crx.sublist(0, 4)), 'Cr24');
  expect(view.getUint32(4, Endian.little), 3);
  final int headerLength = view.getUint32(8, Endian.little);
  final Uint8List zip = crx.sublist(12 + headerLength);
  final Map<int, Uint8List> header = _parseProto(
    crx.sublist(12, 12 + headerLength),
  );
  final Map<int, Uint8List> proof = _parseProto(header[3]!);
  final Uint8List signedHeader = header[10000]!;
  final Uint8List crxId = _parseProto(signedHeader)[1]!;
  final Uint8List spki = proof[1]!;
  final Uint8List length = Uint8List(4);
  ByteData.sublistView(length).setUint32(0, signedHeader.length, Endian.little);
  expect(
    FushiComputeCrypto.instance.p256VerifySha256(
      spki.sublist(spki.length - 65),
      <int>[
        ...ascii.encode('CRX3 SignedData\x00'),
        ...length,
        ...signedHeader,
        ...zip,
      ],
      _derToP1363(proof[2]!),
    ),
    isTrue,
    reason: '签名要覆盖签名头与整个 zip',
  );
  expect(crxId, sha256.convert(spki).bytes.sublist(0, 16));
  return (crxId: crxId, spki: spki, zip: zip);
}

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('fushi_crx_'));
  tearDown(() => root.deleteSync(recursive: true));

  test('打出的 .crx 头、签名、ID、内容都对得上；重打后 ID 不变', () async {
    final Directory dir = Directory('${root.path}/ext')..createSync();
    File('${dir.path}/manifest.json').writeAsStringSync('{"name":"x"}');
    Directory('${dir.path}/vendor').createSync();
    File('${dir.path}/vendor/a.js').writeAsStringSync('// a\n' * 200);
    final File key = File('${root.path}/private/crx.key');

    debugBuildCrx3CallsInCurrentIsolate = 0;
    final File out = await writeBrowserExtensionCrx(
      extensionDirectory: dir,
      keyFile: key,
      mayCreateKey: true,
    );
    expect(
      debugBuildCrx3CallsInCurrentIsolate,
      0,
      reason: 'CRX3 打包与整包 SHA-256/P-256 签名应在后台 isolate 完成，不阻塞主线程',
    );
    expect(out.path, browserExtensionCrxPath(dir.path));
    final first = _verifyCrx(out.readAsBytesSync());
    final Archive archive = ZipDecoder().decodeBytes(first.zip, verify: true);
    expect(archive.files.map((ArchiveFile f) => f.name), <String>[
      'manifest.json',
      'vendor/a.js',
    ]);
    expect(
      utf8.decode(archive.findFile('vendor/a.js')!.content as List<int>),
      '// a\n' * 200,
    );

    File('${dir.path}/manifest.json').writeAsStringSync('{"name":"y"}');
    await writeBrowserExtensionCrx(
      extensionDirectory: dir,
      keyFile: key,
      mayCreateKey: false,
    );
    final second = _verifyCrx(out.readAsBytesSync());
    expect(second.crxId, first.crxId, reason: '升级要装到原来那份扩展上');
    expect(second.zip, isNot(first.zip));
  });

  test('钥匙文件写坏时重新生成，不让准备步骤一直失败', () async {
    final Directory dir = Directory('${root.path}/ext')..createSync();
    File('${dir.path}/manifest.json').writeAsStringSync('{}');
    final File key = File('${root.path}/crx.key')..writeAsBytesSync(<int>[1]);
    final File out = await writeBrowserExtensionCrx(
      extensionDirectory: dir,
      keyFile: key,
      mayCreateKey: true,
    );
    _verifyCrx(out.readAsBytesSync());
    expect(key.lengthSync(), 32);
  });

  test('不许新生成时：没有可用钥匙就抛，不写任何东西', () async {
    final Directory dir = Directory('${root.path}/ext')..createSync();
    File('${dir.path}/manifest.json').writeAsStringSync('{}');
    final File key = File('${root.path}/crx.key');
    await expectLater(
      writeBrowserExtensionCrx(
        extensionDirectory: dir,
        keyFile: key,
        mayCreateKey: false,
      ),
      throwsA(isA<BrowserExtensionSigningKeyPending>()),
    );
    expect(key.existsSync(), isFalse);
    expect(File(browserExtensionCrxPath(dir.path)).existsSync(), isFalse);
  });

  test('DER 编码：高位为 1 补零，前导零去掉', () {
    final Uint8List signature = Uint8List(64)
      ..[0] = 0x80
      ..[63] = 0x05;
    final Uint8List der = ecdsaP1363ToDer(signature);
    expect(der.sublist(0, 6), <int>[0x30, 38, 0x02, 33, 0x00, 0x80]);
    expect(der.sublist(37), <int>[0x02, 1, 0x05]);
  });
}
