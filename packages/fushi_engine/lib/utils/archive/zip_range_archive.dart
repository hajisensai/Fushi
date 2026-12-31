import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/utils/archive/zip_central_directory.dart';

/// 一份只能按字节区间读的 zip（云端资产、大文件）：目录已经读好，按需取其中的小条目。
class ZipRangeArchive {
  ZipRangeArchive._(this.entries, this._length, this._read);

  /// 读中央目录（见 [readZipCentralDirectory]；坏 zip 抛 [ZipCentralDirectoryException]）。
  static Future<ZipRangeArchive> open({
    required int length,
    required ZipRangeRead read,
    int initialTailBytes = 16 * 1024,
  }) async => ZipRangeArchive._(
    await readZipCentralDirectory(
      length: length,
      read: read,
      initialTailBytes: initialTailBytes,
    ),
    length,
    read,
  );

  static const int _localHeaderSignature = 0x04034b50;
  static const int _localHeaderLength = 30;

  final List<ZipCentralDirectoryEntry> entries;
  final int _length;
  final ZipRangeRead _read;

  /// 条目 [name] 的内容；没有为 null。解压前后任一超过 [maxBytes]、压缩方法不认识、数据
  /// 损坏抛 [ZipCentralDirectoryException]。
  Future<Uint8List?> readEntry(String name, {int maxBytes = 4 << 20}) async {
    ZipCentralDirectoryEntry? found;
    for (final ZipCentralDirectoryEntry e in entries) {
      if (e.name == name) found = e;
    }
    if (found == null) return null;
    final ZipCentralDirectoryEntry entry = found;
    if (entry.size > maxBytes || entry.compressedSize > maxBytes) {
      throw ZipCentralDirectoryException('entry too large: $name');
    }
    // 本地头的名字与扩展字段长度可以和目录里的不同，先读定长头再定数据起点。
    final int at = entry.localHeaderOffset;
    if (at < 0 || at + _localHeaderLength > _length) {
      throw ZipCentralDirectoryException('entry out of range: $name');
    }
    final ByteData header = ByteData.sublistView(
      await _read(at, _localHeaderLength),
    );
    if (header.getUint32(0, Endian.little) != _localHeaderSignature) {
      throw ZipCentralDirectoryException('local header corrupt: $name');
    }
    final int start =
        at +
        _localHeaderLength +
        header.getUint16(26, Endian.little) +
        header.getUint16(28, Endian.little);
    if (start + entry.compressedSize > _length) {
      throw ZipCentralDirectoryException('entry out of range: $name');
    }
    final Uint8List data = entry.compressedSize == 0
        ? Uint8List(0)
        : await _read(start, entry.compressedSize);
    switch (entry.method) {
      case 0:
        return data;
      case 8:
        try {
          return Uint8List.fromList(ZLibDecoder(raw: true).convert(data));
        } on FormatException {
          throw ZipCentralDirectoryException('entry corrupt: $name');
        }
      default:
        throw ZipCentralDirectoryException(
          'unsupported method ${entry.method}: $name',
        );
    }
  }
}

/// 在本机文件 [path] 上开 [ZipRangeArchive] 跑 [body]，跑完关文件。
Future<T> withZipFile<T>(
  String path,
  Future<T> Function(ZipRangeArchive archive) body,
) async {
  final RandomAccessFile file = await File(path).open();
  try {
    return await body(
      await ZipRangeArchive.open(
        length: await file.length(),
        read: (int offset, int length) async {
          await file.setPosition(offset);
          return file.read(length);
        },
      ),
    );
  } finally {
    await file.close();
  }
}
