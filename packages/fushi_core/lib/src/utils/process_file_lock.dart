/// 由**本进程**（不是某个 isolate）持有的独占文件锁：专属临时根的进程会话靠它判活
/// （`scratch_root.dart`）。
///
/// 为什么不用 `dart:io` 的 `RandomAccessFile.lock`：
///
/// - 它的句柄属于打开它的那个 isolate：isolate 退出、或句柄对象被回收，锁就跟着没了。
///   后台 isolate（解包 / 转码的 `Isolate.run`）认领的会话会在它退出后变成「没人持锁」，
///   而同一个进程的别的 isolate 还在往会话目录里写——别的 Fushi 进程照锁判它已死、整个
///   删掉。
/// - POSIX 上它是 `fcntl` 记录锁，按**进程**记：同一个进程再锁总是成功（自己判不出自己
///   持没持着），关掉同一个文件的**任何**句柄都会把锁放掉。
///
/// 这里的锁是原生句柄（POSIX 的 fd、Windows 的 HANDLE），不挂任何 Dart 对象的终结器：
/// 不随 isolate 退出、不随 GC 关掉，进程活多久就持多久；进程一死（正常退出、闪退、被杀）
/// 内核放锁。锁的种类按「打开的文件对象」记——POSIX 用 BSD `flock`，Windows 用
/// `LockFileEx`——所以同一个进程里另开一个句柄试锁会撞上它，持着的人是谁都判得出来。
/// 句柄不被子进程继承（`O_CLOEXEC` / 不可继承的 HANDLE）：Fushi 起的外部程序（ffmpeg、
/// 原生助手）活得比 Fushi 久，也不会替它把会话撑成「还活着」。
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// 一把持着的进程级文件锁（[tryLockProcessFile] 的结果）。
final class ProcessFileLock {
  ProcessFileLock._(this.path, this._handle);

  /// 锁住的文件被改了名（同一个文件对象、锁照旧）：句柄转到新名字下，[from] 不再持有。
  factory ProcessFileLock.renamed(ProcessFileLock from, String path) {
    final ProcessFileLock moved = ProcessFileLock._(path, from._handle);
    from._handle = null;
    return moved;
  }

  /// 锁住的文件。
  final String path;

  int? _handle;

  /// 还持着（没 [release] 过）。
  bool get held => _handle != null;

  /// 放锁并关掉句柄。生产路径上进程锁一直持到进程退出，只有两处调：回收方判完死活
  /// （它试锁拿到的那把）、测试收尾。
  void release() {
    final int? handle = _handle;
    _handle = null;
    if (handle == null) return;
    if (Platform.isWindows) {
      _windows.closeHandle(handle);
    } else {
      _posix.close(handle);
    }
  }
}

/// 试着在 [path] 上拿进程级独占锁：拿到返回锁（调用方持着，句柄活到 [ProcessFileLock.release]
/// 或进程退出）；有人持着、打不开都返回 null。
///
/// [create] 为 true 时文件不在就建；为 false 时文件不在返回 null。不等待：拿不到立刻
/// 返回。
ProcessFileLock? tryLockProcessFile(String path, {required bool create}) {
  if (!create && !File(path).existsSync()) return null;
  return Platform.isWindows
      ? _windows.tryLock(path, create: create)
      : _posix.tryLock(path, create: create);
}

// ── POSIX：open(O_CLOEXEC) + flock(LOCK_EX | LOCK_NB) ─────────────────────────

typedef _OpenNative = Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Int32,)>);
typedef _Open = int Function(Pointer<Utf8>, int, int);
typedef _FlockNative = Int32 Function(Int32, Int32);
typedef _Flock = int Function(int, int);
typedef _CloseNative = Int32 Function(Int32);
typedef _Close = int Function(int);

final _Posix _posix = _Posix();

final class _Posix {
  _Posix() {
    final DynamicLibrary libc = Platform.isAndroid
        ? DynamicLibrary.open('libc.so')
        : DynamicLibrary.process();
    _open = libc.lookupFunction<_OpenNative, _Open>('open');
    _flock = libc.lookupFunction<_FlockNative, _Flock>('flock');
    close = libc.lookupFunction<_CloseNative, _Close>('close');
  }

  late final _Open _open;
  late final _Flock _flock;
  late final _Close close;

  static const int _oRdwr = 2;
  static const int _lockEx = 2;
  static const int _lockNb = 4;

  /// `O_CREAT` / `O_CLOEXEC` 的取值按平台不同（Darwin 与 Linux 的头文件）。
  static int get _oCreat => Platform.isMacOS || Platform.isIOS ? 0x200 : 0x40;
  static int get _oCloexec =>
      Platform.isMacOS || Platform.isIOS ? 0x1000000 : 0x80000;

  ProcessFileLock? tryLock(String path, {required bool create}) {
    final Pointer<Utf8> native = path.toNativeUtf8();
    final int fd;
    try {
      fd = _open(native, _oRdwr | _oCloexec | (create ? _oCreat : 0), 384);
    } finally {
      malloc.free(native);
    }
    if (fd < 0) return null;
    if (_flock(fd, _lockEx | _lockNb) != 0) {
      close(fd);
      return null;
    }
    return ProcessFileLock._(path, fd);
  }
}

// ── Windows：CreateFileW（不可继承、可共享删除）+ LockFileEx ───────────────────

typedef _CreateFileNative =
    IntPtr Function(
      Pointer<Utf16> name,
      Uint32 access,
      Uint32 share,
      Pointer<Void> security,
      Uint32 disposition,
      Uint32 flags,
      IntPtr template,
    );
typedef _CreateFile =
    int Function(
      Pointer<Utf16> name,
      int access,
      int share,
      Pointer<Void> security,
      int disposition,
      int flags,
      int template,
    );
typedef _LockFileExNative =
    Int32 Function(
      IntPtr file,
      Uint32 flags,
      Uint32 reserved,
      Uint32 lengthLow,
      Uint32 lengthHigh,
      Pointer<Uint8> overlapped,
    );
typedef _LockFileEx =
    int Function(
      int file,
      int flags,
      int reserved,
      int lengthLow,
      int lengthHigh,
      Pointer<Uint8> overlapped,
    );
typedef _CloseHandleNative = Int32 Function(IntPtr);
typedef _CloseHandle = int Function(int);

final _Windows _windows = _Windows();

final class _Windows {
  _Windows() {
    final DynamicLibrary kernel32 = DynamicLibrary.open('kernel32.dll');
    _createFile = kernel32.lookupFunction<_CreateFileNative, _CreateFile>(
      'CreateFileW',
    );
    _lockFileEx = kernel32.lookupFunction<_LockFileExNative, _LockFileEx>(
      'LockFileEx',
    );
    closeHandle = kernel32.lookupFunction<_CloseHandleNative, _CloseHandle>(
      'CloseHandle',
    );
  }

  late final _CreateFile _createFile;
  late final _LockFileEx _lockFileEx;
  late final _CloseHandle closeHandle;

  static const int _genericRead = 0x80000000;
  static const int _genericWrite = 0x40000000;

  /// 共享读 / 写 / 删除：回收方要能在持着锁时删掉它（删除挂起到句柄关掉），认领方
  /// 要能把持着锁的临时文件改名到位。
  static const int _shareAll = 0x1 | 0x2 | 0x4;
  static const int _openAlways = 4;
  static const int _openExisting = 3;
  static const int _attributeNormal = 0x80;
  static const int _lockExclusive = 0x2;
  static const int _failImmediately = 0x1;
  static const int _invalidHandle = -1;

  ProcessFileLock? tryLock(String path, {required bool create}) {
    final Pointer<Utf16> native = path.toNativeUtf16();
    final int handle;
    try {
      // lpSecurityAttributes 传空：句柄不可继承。
      handle = _createFile(
        native,
        _genericRead | _genericWrite,
        _shareAll,
        nullptr,
        create ? _openAlways : _openExisting,
        _attributeNormal,
        0,
      );
    } finally {
      malloc.free(native);
    }
    if (handle == _invalidHandle || handle == 0) return null;
    // OVERLAPPED：Internal、InternalHigh（ULONG_PTR）、Offset、OffsetHigh（DWORD）、
    // hEvent（HANDLE）。全 0 = 从偏移 0 起锁 1 个字节（文件末尾之外也可以锁）。
    final Pointer<Uint8> overlapped = calloc<Uint8>(
      3 * sizeOf<IntPtr>() + 2 * sizeOf<Uint32>(),
    );
    try {
      if (_lockFileEx(
            handle,
            _lockExclusive | _failImmediately,
            0,
            1,
            0,
            overlapped,
          ) ==
          0) {
        closeHandle(handle);
        return null;
      }
    } finally {
      calloc.free(overlapped);
    }
    return ProcessFileLock._(path, handle);
  }
}
