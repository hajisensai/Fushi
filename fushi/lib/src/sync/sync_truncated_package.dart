import 'dart:typed_data';

import 'package:fushi/src/sync/obfuscating_sync_backend.dart';
import 'package:fushi/src/sync/sync_asset_range_reader.dart';
import 'package:fushi/src/sync/sync_backend.dart' show SyncBackendError;
import 'package:fushi/src/sync/sync_obfuscator.dart';
import 'package:fushi/src/sync/sync_staged_upload.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';

// 旧版本往 SFTP / FTP 传包中途断线，会在最终名下留半个文件（BUG-6811）。「传过没有」是
// 按名字判的，不在这里认出来的话，那份残缺包永远不会被重传，别的设备每次都导入失败。

/// 目录结尾记录（EOCD）的签名 `PK\x05\x06`。
const List<int> _eocdSignature = <int>[0x50, 0x4b, 0x05, 0x06];

/// 每个后端实例里已经读过包尾、确认完整的 `资产 id|大小`：新版本的上传不会留下半个
/// 文件，一份包确认过一次就够，不必每轮同步都去读。
final Expando<Set<String>> _verifiedComplete = Expando<Set<String>>();

/// 后端单例切换账号或服务器时，旧的路径和大小不再能标识同一份包。
void clearVerifiedRemotePackages(SyncAssetTailReader reader) {
  _verifiedComplete[reader] = null;
}

/// [store] 上的 zip 包 [assetId]（[remoteBytes] 字节）是不是旧版本传到一半留下的。
///
/// 只查写入会落在最终名上的协议（[StagedUploadStore]），其余后端的上传是整份提交的。
/// [storedBytes] 是本机会**原样**存进这个包的文件总和（不压缩的包才给得出）：远端不小于
/// 它就算完整，一个请求都不发。能按偏移读的后端以包尾有没有目录结尾为准；服务器明确
/// 不支持偏移时才退回原来的大小比较。压缩包没有可比下限，此时不覆盖、不记为已验证。
Future<bool> isTruncatedRemotePackage(
  SyncAssetStore store, {
  required String assetId,
  required int? remoteBytes,
  int? storedBytes,
}) async {
  final Object raw = store is ObfuscatingSyncBackend ? store.inner : store;
  if (raw is! StagedUploadStore || remoteBytes == null) return false;
  if (storedBytes != null && remoteBytes >= storedBytes) return false;
  bool tooSmall() =>
      storedBytes != null &&
      remoteBytes > 0 &&
      remoteBytes < storedBytes * 9 ~/ 10;
  if (raw is! SyncAssetTailReader) return tooSmall();
  final SyncAssetTailReader reader = raw as SyncAssetTailReader;
  final Set<String> verified = _verifiedComplete[reader] ??= <String>{};
  final String key = '$assetId|$remoteBytes';
  if (verified.contains(key)) return false;
  try {
    if (!await _endsWithZipDirectory(reader, assetId, remoteBytes)) return true;
  } on SyncAssetRangeUnsupported {
    return tooSmall();
  } on SyncAssetRangeNotSatisfiable catch (e) {
    // 部分 FTP 目录列举把未知大小也报成零。只有 SIZE / stat 证实为空才能覆盖。
    if (remoteBytes == 0 && e.totalBytes == 0) return true;
    rethrow;
  }
  verified.add(key);
  return false;
}

Future<bool> _endsWithZipDirectory(
  SyncAssetTailReader raw,
  String assetId,
  int size,
) async {
  // 本仓打的包不带 zip 注释，目录结尾一定落在最后这段里。
  final int start = size > kSyncAssetTailProbeBytes
      ? size - kSyncAssetTailProbeBytes
      : 0;
  final SyncAssetRange range = await raw.openAssetRange(assetId, start: start);
  if (range.start != start ||
      range.end != size - 1 ||
      range.totalBytes != size) {
    await range.bytes.listen(null).cancel();
    throw SyncBackendError(
      'Remote package size changed during tail check',
      isRetryable: true,
    );
  }
  final BytesBuilder tail = BytesBuilder(copy: false);
  await for (final List<int> chunk in range.bytes) {
    if (chunk.length > range.length - tail.length) {
      throw SyncBackendError(
        'Remote package tail longer than requested',
        isRetryable: true,
      );
    }
    tail.add(chunk);
  }
  if (tail.length != range.length) {
    throw SyncBackendError('Short remote package tail', isRetryable: true);
  }
  final Uint8List bytes = tail.takeBytes();
  if (_containsEocd(bytes)) return true;
  // 经混淆层传的包：正文从魔数之后算偏移。明文与混淆两种都直接认，省掉读包头判型。
  if (start == 0) return _containsEocd(SyncObfuscator.deobfuscateBytes(bytes));
  final int body = start - SyncObfuscator.magicHeaderLength;
  // 尾段可能从魔数中间开始，此时跳过剩下的魔数字节，正文偏移仍为零。
  if (body < 0 && bytes.length <= -body) return false;
  return _containsEocd(
    body >= 0
        ? SyncObfuscator.deobfuscateBodyAt(bytes, body)
        : SyncObfuscator.deobfuscateBodyAt(
            Uint8List.sublistView(bytes, -body),
            0,
          ),
  );
}

bool _containsEocd(Uint8List bytes) {
  // 只写完签名、连固定字段都没写完就断线的包，也需要修复。
  const int recordBytes = 22;
  for (int i = bytes.length - recordBytes; i >= 0; i--) {
    int j = 0;
    while (j < _eocdSignature.length && bytes[i + j] == _eocdSignature[j]) {
      j++;
    }
    if (j == _eocdSignature.length) {
      final int commentBytes = bytes[i + 20] | (bytes[i + 21] << 8);
      if (i + recordBytes + commentBytes == bytes.length) return true;
    }
  }
  return false;
}
