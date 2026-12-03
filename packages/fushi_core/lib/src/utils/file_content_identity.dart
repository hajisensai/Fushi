/// 「两个本地文件是不是同一份」的唯一判法：逐字节比内容。
///
/// 只比长度不够：SQLite 库与 `-wal` / `-shm` 按页对齐，两份内容不同的同名文件长度相等并不
/// 罕见；拿长度相等当「同一份」去删其中一份，删掉的可能是唯一的那份。搬文件 / 并目录时判
/// 「两处都有、能不能删掉一处」一律经这里。
library;

import 'dart:io';
import 'dart:typed_data';

/// [a] 与 [b] 内容逐字节相同（先比长度，再按 [chunkSize] 分块比；文件可能有几个 GB，不整份
/// 读进内存）。任一方读不了时抛 [FileSystemException]，由调用方当「不确定」处理。
Future<bool> filesHaveSameContent(
  File a,
  File b, {
  int chunkSize = 1 << 20,
}) async {
  if (chunkSize <= 0) {
    throw ArgumentError.value(chunkSize, 'chunkSize', 'must be positive');
  }
  if (await a.length() != await b.length()) return false;
  final RandomAccessFile ra = await a.open();
  try {
    final RandomAccessFile rb = await b.open();
    try {
      final Uint8List ba = Uint8List(chunkSize);
      final Uint8List bb = Uint8List(chunkSize);
      while (true) {
        final int na = await _readFully(ra, ba);
        final int nb = await _readFully(rb, bb);
        if (na != nb) return false;
        if (na == 0) return true;
        for (int i = 0; i < na; i++) {
          if (ba[i] != bb[i]) return false;
        }
      }
    } finally {
      await rb.close();
    }
  } finally {
    await ra.close();
  }
}

/// 读满 [buffer] 或读到文件尾（单次 `readInto` 可能少于请求的字节数），返回读到的字节数。
Future<int> _readFully(RandomAccessFile file, Uint8List buffer) async {
  int filled = 0;
  while (filled < buffer.length) {
    final int n = await file.readInto(buffer, filled);
    if (n == 0) break;
    filled += n;
  }
  return filled;
}
