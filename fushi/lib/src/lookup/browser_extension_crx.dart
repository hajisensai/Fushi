import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fushi_compute/fushi_compute.dart' show FushiComputeCrypto;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/leaderboard/leaderboard_identity.dart';
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart'
    show nativeDeflatedArchiveFile;
import 'package:path/path.dart' as p;

/// 把扩展目录打成可安装的 `.crx`（反馈 Y--0lfv6YP）。
///
/// 安卓版 Edge（Canary）没有「加载已解压的扩展程序」，只有开发者选项里的「从 .crx 安装」。
/// 格式是 CRX3（Chromium `components/crx_file/crx3.proto` / `crx_verifier.cc`）：
/// `"Cr24"` + u32LE 版本 3 + u32LE 头长 + CrxFileHeader（protobuf）+ zip。签名用 ECDSA P-256，
/// 覆盖 `"CRX3 SignedData\0"` + u32LE(len(signed_header_data)) + signed_header_data + zip。
///
/// 扩展 ID 由公钥算出，所以签名钥匙每台设备一把、存下来复用：换了钥匙浏览器会当成另一个扩展，
/// 更新装不到原来那份上，用户在扩展里改过的设置也就跟丢了。

const String _kCrxMagic = 'Cr24';
const String _kSignatureContext = 'CRX3 SignedData\x00';

/// CrxFileHeader / AsymmetricKeyProof / SignedData 的字段号。
const int _kFieldEcdsaProof = 3;
const int _kFieldSignedHeaderData = 10000;
const int _kFieldProofPublicKey = 1;
const int _kFieldProofSignature = 2;
const int _kFieldCrxId = 1;
const int _kCrxIdBytes = 16;

/// 扩展目录旁边的 `.crx` 路径（`<目录>.crx`）。
String browserExtensionCrxPath(String extensionDirectory) =>
    '$extensionDirectory.crx';

/// 这台设备原来那把签名钥匙还没找回来（`extensionSigningKeyPending`），不能换一把新的去签。
class BrowserExtensionSigningKeyPending implements Exception {
  const BrowserExtensionSigningKeyPending();

  @override
  String toString() =>
      'BrowserExtensionSigningKeyPending: the existing extension signing key '
      'has not been moved back yet; restart Fushi and try again';
}

/// 把 [extensionDirectory] 的当前内容打包成 [browserExtensionCrxPath]，签名钥匙取自
/// [keyFile]（没有就生成并存下）。返回写出的文件。[mayCreateKey] 为 false 时不许新生成，没有
/// 可用的就抛 [BrowserExtensionSigningKeyPending]。
Future<File> writeBrowserExtensionCrx({
  required Directory extensionDirectory,
  required File keyFile,
  required bool mayCreateKey,
}) async {
  final LeaderboardIdentity identity = await _loadOrCreateKey(
    keyFile,
    mayCreate: mayCreateKey,
  );
  final String directory = extensionDirectory.path;
  final Uint8List crx = await _packCrx3InBackground(directory, identity);
  final File out = File(browserExtensionCrxPath(directory));
  await out.writeAsBytes(crx, flush: true);
  return out;
}

/// 32 字节大端私钥标量。文件被截断 / 写坏时重新生成一把：旧钥匙已经读不出来，唯一后果是
/// 扩展 ID 变了、要在浏览器里删掉旧的重装。
Future<LeaderboardIdentity> _loadOrCreateKey(
  File keyFile, {
  required bool mayCreate,
}) async {
  if (keyFile.existsSync()) {
    try {
      return LeaderboardIdentity.fromPrivateKey(await keyFile.readAsBytes());
    } on FormatException {
      // 见上：落到下面重新生成。
    }
  }
  if (!mayCreate) throw const BrowserExtensionSigningKeyPending();
  final LeaderboardIdentity created = LeaderboardIdentity.generate();
  await keyFile.parent.create(recursive: true);
  await keyFile.writeAsBytes(created.privateKey, flush: true);
  return created;
}

Uint8List _zipDirectory(String directory) {
  final List<File> files = listTreeSync(directory).whereType<File>().toList()
    ..sort((File a, File b) => a.path.compareTo(b.path));
  final Archive archive = Archive();
  for (final File file in files) {
    // zip 里的路径一律正斜杠。
    final String name = p.posix.joinAll(
      p.split(p.relative(file.path, from: directory)),
    );
    archive.addFile(nativeDeflatedArchiveFile(name, file.readAsBytesSync()));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

/// 仅测试用：记录当前 isolate 上执行 [buildCrx3] 的次数。
@visibleForTesting
int debugBuildCrx3CallsInCurrentIsolate = 0;

Future<Uint8List> _packCrx3InBackground(
  String directory,
  LeaderboardIdentity identity,
) => runIsolateWithRoots<Uint8List>(
  () => _packCrx3Sync(directory, identity),
  debugName: 'browser-extension-crx',
);

Uint8List _packCrx3Sync(String directory, LeaderboardIdentity identity) =>
    buildCrx3(zip: _zipDirectory(directory), identity: identity);

/// 纯函数：给 [zip] 加上 CRX3 头。
Uint8List buildCrx3({
  required Uint8List zip,
  required LeaderboardIdentity identity,
}) {
  assert(() {
    debugBuildCrx3CallsInCurrentIsolate++;
    return true;
  }());
  final Uint8List crxId = Uint8List.fromList(
    sha256.convert(identity.spki).bytes.sublist(0, _kCrxIdBytes),
  );
  final Uint8List signedHeader = _protoBytes(_kFieldCrxId, crxId);
  final Uint8List signedMessage =
      (BytesBuilder(copy: false)
            ..add(ascii.encode(_kSignatureContext))
            ..add(_u32le(signedHeader.length))
            ..add(signedHeader)
            ..add(zip))
          .takeBytes();
  final Uint8List signature = ecdsaP1363ToDer(
    FushiComputeCrypto.instance.p256SignSha256(
      identity.privateKey,
      signedMessage,
    ),
  );
  final Uint8List proof =
      (BytesBuilder(copy: false)
            ..add(_protoBytes(_kFieldProofPublicKey, identity.spki))
            ..add(_protoBytes(_kFieldProofSignature, signature)))
          .takeBytes();
  final Uint8List header =
      (BytesBuilder(copy: false)
            ..add(_protoBytes(_kFieldEcdsaProof, proof))
            ..add(_protoBytes(_kFieldSignedHeaderData, signedHeader)))
          .takeBytes();
  return (BytesBuilder(copy: false)
        ..add(ascii.encode(_kCrxMagic))
        ..add(_u32le(3))
        ..add(_u32le(header.length))
        ..add(header)
        ..add(zip))
      .takeBytes();
}

/// P1363 `r‖s`（各 32 字节大端）→ DER `SEQUENCE { INTEGER r, INTEGER s }`（浏览器验签认的格式）。
Uint8List ecdsaP1363ToDer(Uint8List signature) {
  List<int> integer(Uint8List bytes) {
    int start = 0;
    while (start < bytes.length - 1 && bytes[start] == 0) {
      start++;
    }
    final List<int> value = <int>[
      // 最高位为 1 时补 0，否则会被读成负数。
      if (bytes[start] & 0x80 != 0) 0,
      ...bytes.sublist(start),
    ];
    return <int>[0x02, value.length, ...value];
  }

  final List<int> body = <int>[
    ...integer(signature.sublist(0, 32)),
    ...integer(signature.sublist(32)),
  ];
  // P-256 的两个整数最多 70 字节，长度恒为短格式。
  return Uint8List.fromList(<int>[0x30, body.length, ...body]);
}

/// protobuf 的 length-delimited 字段（wire type 2）。
Uint8List _protoBytes(int field, Uint8List value) =>
    (BytesBuilder(copy: false)
          ..add(_varint(field << 3 | 2))
          ..add(_varint(value.length))
          ..add(value))
        .takeBytes();

List<int> _varint(int value) {
  final List<int> out = <int>[];
  int rest = value;
  while (rest >= 0x80) {
    out.add(rest & 0x7f | 0x80);
    rest >>= 7;
  }
  return out..add(rest);
}

Uint8List _u32le(int value) =>
    (ByteData(4)..setUint32(0, value, Endian.little)).buffer.asUint8List();
