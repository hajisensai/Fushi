import 'dart:async';
import 'dart:typed_data';

import 'package:fushi/src/sync/sync_asset_range_reader.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi_engine/utils/archive/zip_range_archive.dart';

/// 按字节区间打开云端的 zip 资产 [asset]，不下载整包。
///
/// 第一次区间读直接从文件尾附近开始（列举给了大小时），一次拿到总长和尾巴；没给大小才先读
/// 1 字节拿总长。区间读的异常（服务器不支持、网络、鉴权）原样上抛。
Future<ZipRangeArchive> openRemoteZip(
  SyncAssetRangeReader reader,
  AssetEntry asset, {
  int tailBytes = 16 * 1024,
}) async {
  final int? rawSize = asset.sizeBytes;
  final int tailStart = rawSize == null || rawSize <= tailBytes
      ? 0
      : rawSize - tailBytes;
  SyncAssetRange first;
  try {
    first = await reader.openAssetRange(
      asset.id,
      start: tailStart,
      end: rawSize == null ? 0 : null,
    );
  } on SyncAssetRangeNotSatisfiable {
    // 列举报的大小比实际大（列举后内容被换过）：不按它下结论，退回先读 1 字节拿
    // 真实总长。从 0 起仍越界才是真的空文件。
    if (tailStart == 0) rethrow;
    first = await reader.openAssetRange(asset.id, start: 0, end: 0);
  }
  final int length = first.totalBytes;
  final int prefetchedStart = first.start;
  final Uint8List prefetched = await _collect(first, first.length);

  Future<Uint8List> read(int offset, int count) async {
    if (offset >= prefetchedStart &&
        offset + count <= prefetchedStart + prefetched.length) {
      return Uint8List.sublistView(
        prefetched,
        offset - prefetchedStart,
        offset - prefetchedStart + count,
      );
    }
    final SyncAssetRange range = await reader.openAssetRange(
      asset.id,
      start: offset,
      end: offset + count - 1,
    );
    if (range.start != offset) {
      unawaited(range.bytes.listen(null).cancel());
      throw StateError('range read started at ${range.start}, not $offset');
    }
    return _collect(range, count);
  }

  return ZipRangeArchive.open(
    length: length,
    read: read,
    // 第一次读已经到文件尾时，尾巴就是它；只读了 1 字节拿总长时按默认尾长再读。
    initialTailBytes: prefetchedStart + prefetched.length == length
        ? length - prefetchedStart
        : tailBytes,
  );
}

/// 收齐 [range] 的 [expected] 字节；少了抛错（不把截断的字节当目录解析）。
Future<Uint8List> _collect(SyncAssetRange range, int expected) async {
  final BytesBuilder builder = BytesBuilder(copy: false);
  await for (final List<int> chunk in range.bytes) {
    builder.add(chunk);
  }
  if (builder.length != expected) {
    throw StateError('range read returned ${builder.length} / $expected bytes');
  }
  return builder.takeBytes();
}
