/// 落盘原语：「删掉 / 覆盖原件之前，副本的内容必须真的在盘上」只在这里实现一次。
///
/// 复制完成只表示内容进了系统缓存；此刻删掉原件再断电，两边都可能不完整。跨卷搬移、
/// 覆盖前的备份都先经这里落盘，失败按复制失败处理、不动原件。
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import '../../platform/posix_libc.dart';
import '../storage/root_registry.dart' show runIsolateWithRoots;
import 'local_file_deletion.dart';

/// 把 [path] 已写进系统缓存的内容刷到盘上（`fsync` / `FlushFileBuffers`）。
///
/// 刷盘按文件算、与句柄无关：别的句柄（包括 sqlite 自己的）先前写进这个文件的内容也一起
/// 落盘。不要拿它刷**正被 sqlite 打开的主库文件**：POSIX 的记录锁按进程归属，关掉这里的
/// 句柄会把同进程 sqlite 在主库上的锁一起放掉（`-wal` 上没有锁，可以刷）。
///
/// 只读文件也能刷：`File.copy` 会把权限位 / 只读属性带过去。POSIX 用只读句柄；Windows 的
/// `FlushFileBuffers` 要求写句柄，暂时去掉只读属性、刷完放回去。
void flushFileToDiskSync(String path) {
  void Function()? restoreReadOnly;
  RandomAccessFile open() => File(path).openSync(mode: _flushMode);
  RandomAccessFile file;
  try {
    file = open();
  } on FileSystemException {
    restoreReadOnly = clearWindowsReadOnly(path);
    if (restoreReadOnly == null) rethrow;
    try {
      file = open();
    } on FileSystemException {
      restoreReadOnly();
      rethrow;
    }
  }
  try {
    file.flushSync();
  } finally {
    file.closeSync();
    restoreReadOnly?.call();
  }
}

/// [flushFileToDiskSync] 的异步版：等盘的时间不占调用方 isolate。
Future<void> flushFileToDisk(String path) async {
  void Function()? restoreReadOnly;
  Future<RandomAccessFile> open() => File(path).open(mode: _flushMode);
  RandomAccessFile file;
  try {
    file = await open();
  } on FileSystemException {
    restoreReadOnly = clearWindowsReadOnly(path);
    if (restoreReadOnly == null) rethrow;
    try {
      file = await open();
    } on FileSystemException {
      restoreReadOnly();
      rethrow;
    }
  }
  try {
    await file.flush();
  } finally {
    await file.close();
    restoreReadOnly?.call();
  }
}

final FileMode _flushMode = Platform.isWindows
    ? FileMode.append
    : FileMode.read;

/// 把 [source] 复制到 [destination] 并落盘；返回之后才可以删掉或覆盖 [source]。落盘失败时
/// 抛 [FileSystemException]，[source] 原样还在。
///
/// 一次等一次盘：成批的小文件用 [FileFlushBatch]。
Future<File> copyFileToDisk(File source, String destination) async {
  final File copied = await source.copy(destination);
  await flushFileToDisk(copied.path);
  return copied;
}

/// 成批落盘：几万个小文件逐个等盘太慢，攒够一批同时刷，文件系统能把它们并进同一次日志提交。
///
/// 攒够 [maxFiles] 个或 [maxBytes] 字节就刷一次，所以等盘的时间摊在复制过程里，不会全堆到
/// 最后。任一文件失败时 [add] / [drain] 等这一批全部结束（句柄都关了）再抛第一个错误。
///
/// `onFlushed` 在一批全部落盘之后拿到这一批（按 [add] 的顺序），给「落盘之后才能改名就位」的
/// 调用方用；这一批有失败就不调。
final class FileFlushBatch {
  FileFlushBatch({
    Future<void> Function(String path) flush = flushFileToDisk,
    Future<void> Function(List<String> paths)? onFlushed,
    this.maxFiles = 64,
    this.maxBytes = 256 * 1024 * 1024,
  }) : _flush = flush,
       _onFlushed = onFlushed;

  final Future<void> Function(String path) _flush;
  final Future<void> Function(List<String> paths)? _onFlushed;
  final int maxFiles;
  final int maxBytes;
  final List<String> _pending = <String>[];
  int _pendingBytes = 0;

  /// 记下刚写完的 [path]（[bytes] 字节），够一批就刷。
  Future<void> add(String path, int bytes) async {
    _pending.add(path);
    _pendingBytes += bytes;
    if (_pending.length >= maxFiles || _pendingBytes >= maxBytes) await drain();
  }

  /// 刷掉还没刷的。返回之后，此前 [add] 过的每个文件都已落盘。
  Future<void> drain() async {
    final List<String> batch = List<String>.of(_pending);
    _pending.clear();
    _pendingBytes = 0;
    await Future.wait<void>(batch.map(_flush));
    if (batch.isNotEmpty) await _onFlushed?.call(batch);
  }
}

/// 尽力把 [directories] 的目录项（新建 / 改名进去的名字）落盘；从不抛错。
///
/// 文件内容的落盘由 [flushFileToDisk] 保证并且失败必报；目录这一步只是补 POSIX 的严格语义
/// （文件 fsync 不承诺它的名字也落盘），而网络盘、FUSE、exFAT 常常不支持对目录 fsync——与
/// sqlite 同一取舍：做，但不因它失败。macOS / iOS 上用 `F_FULLFSYNC`，连磁盘自己的写缓存
/// 一起刷。Windows 没有对应操作（目录项走 NTFS 日志），什么也不做。
Future<void> syncDirectoriesToDisk(Iterable<String> directories) async {
  final List<String> paths = directories.toSet().toList(growable: false);
  if (Platform.isWindows || paths.isEmpty) return;
  try {
    // fsync 是会等盘的同步调用，不能占调用方 isolate。
    await runIsolateWithRoots(() => _syncDirectories(paths));
  } on Object {
    // 起不了 isolate / 查不到 libc 符号：见上，这一步做不成不算失败。
  }
}

/// [syncDirectoriesToDisk] 的同步版：会阻塞所在 isolate。同样从不抛错。
void syncDirectoriesToDiskSync(Iterable<String> directories) {
  final List<String> paths = directories.toSet().toList(growable: false);
  if (Platform.isWindows || paths.isEmpty) return;
  try {
    _syncDirectories(paths);
  } on Object {
    // 同 [syncDirectoriesToDisk]。
  }
}

typedef _OpenNative = Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Int32,)>);
typedef _Open = int Function(Pointer<Utf8>, int, int);
typedef _FdNative = Int32 Function(Int32);
typedef _Fd = int Function(int);
typedef _FcntlNative = Int32 Function(Int32, Int32);
typedef _Fcntl = int Function(int, int);

void _syncDirectories(List<String> paths) {
  final bool apple = Platform.isMacOS || Platform.isIOS;
  final DynamicLibrary libc = posixLibc;
  final _Open open = libc.lookupFunction<_OpenNative, _Open>('open');
  final _Fd fsync = libc.lookupFunction<_FdNative, _Fd>('fsync');
  final _Fd close = libc.lookupFunction<_FdNative, _Fd>('close');
  final _Fcntl? fcntl = apple
      ? libc.lookupFunction<_FcntlNative, _Fcntl>('fcntl')
      : null;
  // O_RDONLY | O_CLOEXEC；O_CLOEXEC 的取值按平台不同。
  final int flags = apple ? 0x1000000 : 0x80000;
  const int fullFsync = 51; // F_FULLFSYNC
  for (final String path in paths) {
    final Pointer<Utf8> native = path.toNativeUtf8();
    try {
      final int fd = open(native, flags, 0);
      if (fd < 0) continue;
      if (fcntl == null || fcntl(fd, fullFsync) != 0) fsync(fd);
      close(fd);
    } finally {
      malloc.free(native);
    }
  }
}
