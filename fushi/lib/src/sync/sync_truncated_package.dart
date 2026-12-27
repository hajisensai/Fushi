import 'dart:typed_data';

import 'package:fushi/src/sync/obfuscating_sync_backend.dart';
import 'package:fushi/src/sync/sync_asset_range_reader.dart';
import 'package:fushi/src/sync/sync_obfuscator.dart';
import 'package:fushi/src/sync/sync_staged_upload.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';

// 旧版本往 SFTP / FTP 传包中途断线，会在最终名下留半个文件（BUG-6811）。「传过没有」是
// 按名字判的，不在这里认出来的话，那份残缺包永远不会被重传，别的设备每次都导入失败。

/// zip 末尾这么多字节里一定有目录结尾记录（本仓打的包不带 zip 注释）。
const int _tailBytes = 1024;

/// 目录结尾记录（EOCD）的签名 `PK\x05\x06`。
const List<int> _eocdSignature = <int>[0x50, 0x4b, 0x05, 0x06];

/// 每个后端实例里已经读过包尾、确认完整的 `资产 id|大小`：新版本的上传不会留下半个
/// 文件，一份包确认过一次就够，不必每轮同步都去读。
final Expando<Set<String>> _verifiedComplete = Expando<Set<String>>();

/// [store] 上的 zip 包 [assetId]（[remoteBytes] 字节）是不是旧版本传到一半留下的。
///
/// 只查写入会落在最终名上的协议（[StagedUploadStore]），其余后端的上传是整份提交的。
/// [storedBytes] 是本机会**原样**存进这个包的文件总和（不压缩的包才给得出）：远端不小于
/// 它就算完整，一个请求都不发。能按偏移读的后端以包尾有没有目录结尾为准；不能的（FTP）
/// 只剩大小可比，留一成余量，给不出 [storedBytes] 的就认不出来——宁可漏判，不无谓重传。
Future<bool> isTruncatedRemotePackage(
  SyncAssetStore store, {
  required String assetId,
  required int? remoteBytes,
  int? storedBytes,
}) async {
  final Object raw = store is ObfuscatingSyncBackend ? store.inner : store;
  if (raw is! StagedUploadStore || remoteBytes == null) return false;
  if (storedBytes != null && remoteBytes >= storedBytes) return false;
  final SyncAssetRangeReader? reader = raw is SyncAssetRangeReader
      ? raw as SyncAssetRangeReader
      : null;
  if (reader == null) {
    return storedBytes != null && remoteBytes < storedBytes * 9 ~/ 10;
  }
  final Set<String> verified = _verifiedComplete[reader] ??= <String>{};
  final String key = '$assetId|$remoteBytes';
  if (verified.contains(key)) return false;
  if (!await _endsWithZipDirectory(reader, assetId, remoteBytes)) return true;
  verified.add(key);
  return false;
}

Future<bool> _endsWithZipDirectory(
  SyncAssetRangeReader raw,
  String assetId,
  int size,
) async {
  if (size == 0) return false;
  final int start = size > _tailBytes ? size - _tailBytes : 0;
  final BytesBuilder tail = BytesBuilder(copy: false);
  await for (final List<int> chunk in (await raw.openAssetRange(
    assetId,
    start: start,
  )).bytes) {
    tail.add(chunk);
  }
  final Uint8List bytes = tail.takeBytes();
  if (_containsEocd(bytes)) return true;
  // 经混淆层传的包：正文从魔数之后算偏移。明文与混淆两种都直接认，省掉读包头判型。
  final int body = start - SyncObfuscator.magicHeaderLength;
  return _containsEocd(
    body >= 0
        ? SyncObfuscator.deobfuscateBodyAt(bytes, body)
        : SyncObfuscator.deobfuscateBytes(bytes),
  );
}

bool _containsEocd(Uint8List bytes) {
  for (int i = bytes.length - _eocdSignature.length; i >= 0; i--) {
    int j = 0;
    while (j < _eocdSignature.length && bytes[i + j] == _eocdSignature[j]) {
      j++;
    }
    if (j == _eocdSignature.length) return true;
  }
  return false;
}
