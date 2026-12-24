import 'dart:io';

/// 把 [path] 已写进系统缓存的内容刷到盘上（`fsync` / `FlushFileBuffers`）。
///
/// 刷盘按文件算、与句柄无关：别的句柄（包括 sqlite 自己的）先前写进这个文件的内容也一起
/// 落盘。不要拿它刷**正被 sqlite 打开的主库文件**：POSIX 的记录锁按进程归属，关掉这里的
/// 句柄会把同进程 sqlite 在主库上的锁一起放掉（`-wal` 上没有锁，可以刷）。
void flushFileToDiskSync(String path) {
  final RandomAccessFile file = File(path).openSync(mode: FileMode.append);
  try {
    file.flushSync();
  } finally {
    file.closeSync();
  }
}

/// [flushFileToDiskSync] 的异步版：等盘的时间不占调用方 isolate。
Future<void> flushFileToDisk(String path) async {
  final RandomAccessFile file = await File(path).open(mode: FileMode.append);
  try {
    await file.flush();
  } finally {
    await file.close();
  }
}
