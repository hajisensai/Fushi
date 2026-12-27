/// 由**本进程**（不是某个 isolate）持有、绑在**目录本身**上的独占锁：「这个目录还有活
/// 进程在用」的唯一判据。专属临时根的进程会话（`scratch_root.dart`）、Mihon sidecar 的
/// JVM 临时目录、同步混淆的进程槽位都用它判活。
///
/// 不变式：**一个目录在用 ⇔ 有活进程持着绑在这个目录（inode / 文件对象）上的锁。**
/// 判据里不出现任何「旁边的锁文件名在不在盘上」：
///
/// - 以前的做法是目录旁（或目录里）放一个锁文件、锁那个文件。锁文件的名字可以被第三方
///   单独删掉——Windows 上持有句柄带 `FILE_SHARE_DELETE` 时谁都删得掉，POSIX 的 `unlink`
///   从来不受锁阻拦，系统清理（Storage Sense、macOS 的 `$TMPDIR` 定期清理、Android 清除
///   缓存）都会删。名字一没，清扫方只看见目录、看不见锁，就把活进程的目录整个删掉。
/// - 现在锁就是目录自己：POSIX 上 `flock` 目录的 fd（锁跟着 inode 走，改名不丢，目录的
///   名字被删就等于目录被删）；Windows 上用不共享删除、带 `DELETE` 访问的目录句柄独占它
///   ——持着时别的进程删不掉、改不了名，也打不开同样的句柄（这就是试锁）。
///
/// 句柄是原生的（POSIX 的 fd、Windows 的 HANDLE），不挂 Dart 终结器：不随 isolate 退出、
/// 不随 GC 关掉，进程活多久就持多久；进程一死（正常退出、闪退、被杀）内核放锁。锁按
/// 「打开的文件对象」记，所以同一个进程里另开句柄试锁也会撞上它（`dart:io` 的
/// `RandomAccessFile.lock` 在 POSIX 上是按进程记的 `fcntl` 锁，同进程再锁总是成功、关掉
/// 任何一个句柄都会把锁放掉，判不出自己持没持着）。句柄不被子进程继承（`O_CLOEXEC` /
/// 不可继承的 HANDLE）：Fushi 起的外部程序（ffmpeg、JVM）活得比 Fushi 久，也不会替它把
/// 目录撑成「还在用」。
///
/// 新目录只以「已经持着锁」的状态出现在最终名字下（[claimProcessDirectory]）：先建随机
/// 临时名 `<名字>.<随机>.claim`、锁住、再改名到位。清扫方看见没人持着的 `.claim` 才删；
/// 认领方的临时名被删掉时改名失败，换一个名字重来。
///
/// **锁住的目录只是一层壳，在途文件一律放在它的工作子目录里**（[kProcessDirectoryWorkName]，
/// [ProcessDirectoryLock.workDirectory] / [ensureProcessDirectoryWork]）。Windows 的共享
/// 检查是双向的：锁句柄带 `DELETE` 访问、不共享删除，于是此后**任何**不带
/// `FILE_SHARE_DELETE` 又要读写数据的打开（列目录、`FILE_ADD_FILE`、作为工作目录）都撞上
/// 它报 ERROR_SHARING_VIOLATION（errno 32）。改名 / 移入一个文件时系统要按
/// `FILE_ADD_FILE`、只共享读写去打开**目标的父目录**（`IopOpenLinkOrRenameTarget`），
/// `CopyFile` 落盘的最后一步、`dart:io` 的 `File.copy`（先拷成同目录下的临时名再
/// `MoveFileW`）、`File.rename` 都要经过这一步（哪些系统版本 / 过滤驱动这样开因版本而异：
/// 本机 Windows 11 26200 上改名不撞，用户的 Windows 10 19045 上恒撞；按 `FILE_ADD_FILE`、
/// 只共享读写开锁住的目录在任何版本上都撞，`scratch_root_test` 钉着）。在途文件直接放在
/// 锁住的目录里，互联主机读 `v4/meta.json`（拷进会话目录）、截帧封面发布（会话目录里改名）
/// 就恒报 errno 32（BUG-6007）。工作子目录没人锁着，开它不受限制；锁住
/// 的目录里除了它之外持有方不放任何东西，也就没有谁需要打开它。
///
/// 边界：第三方把**整个目录**删掉（POSIX 的 `rm -rf`、Android 清除缓存）删的是目录里的
/// 在途文件本身，不归锁管；持有方下次取目录时发现它没了，按认领协议重新认领。工作子目录
/// 没被锁着，第三方能单独删掉它（与它里面的在途文件一样不归锁管），持有方再取时重建。
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:fushi_failures/fushi_failures.dart';
import 'package:path/path.dart' as p;

/// 认领中的临时名的后缀：`<名字>.<随机>.claim`。
const String kProcessDirectoryClaimSuffix = '.claim';

/// 锁住的目录里给持有方放在途文件的工作子目录名（冻结名，见库注释）。
const String kProcessDirectoryWorkName = 'work';

/// [lockedPath] 这个锁住的目录的工作子目录，保证存在；锁住的目录本身已经不在（第三方
/// 整个删掉了）返回 null，持有方按认领协议重新认领。不会把锁住的目录重新建出来：那样
/// 建出来的是一个没人锁着的目录。
Directory? ensureProcessDirectoryWork(String lockedPath) {
  final Directory work = Directory(
    p.join(lockedPath, kProcessDirectoryWorkName),
  );
  try {
    // 非递归：父目录（锁住的那个）不在时失败，而不是替它建一个没锁的出来。已经在时
    // 什么也不做。
    work.createSync();
  } on FileSystemException {
    if (!Directory(lockedPath).existsSync()) return null;
    // 锁住的目录还在却建不出：名字被别的东西占着（不是 Fushi 建的形状）。
    rethrow;
  }
  return work;
}

/// 一把持着的目录锁（[tryLockProcessDirectory] / [claimProcessDirectory] 的结果）。
final class ProcessDirectoryLock {
  ProcessDirectoryLock._(this._path, this._handle);

  String _path;
  int? _handle;

  /// 锁住的目录现在的路径（认领后是最终名字）。它只是锁的身份：**不要往里直接放在途
  /// 文件**，用 [workDirectory]（见库注释：Windows 上直接放在这里的文件改名 / 拷贝会
  /// 撞上锁句柄报 errno 32）。
  String get lockedPath => _path;

  /// 持有方放在途文件的工作子目录（[ensureProcessDirectoryWork]），保证存在；锁住的
  /// 目录已经被第三方整个删掉时返回 null。
  Directory? workDirectory() => ensureProcessDirectoryWork(_path);

  /// 还持着（没放过）。
  bool get held => _handle != null;

  /// 放锁并关掉句柄，目录留在盘上。
  void release() {
    final int? handle = _handle;
    _handle = null;
    if (handle == null) return;
    if (Platform.isWindows) {
      _windows.closeHandle(handle);
    } else {
      // BUG-5634：flock 随 open file description，close 只减引用。别的线程
      // fork 的子进程到 exec 前仍握着同一份描述（O_CLOEXEC 在 exec 才生效），
      // 此时只 close 会让紧接着的开库误报占用。与换库锁共用显式 LOCK_UN。
      advisoryFileLocks.unlockAndClose(handle);
    }
  }

  /// 持着锁删掉整个目录（内容与目录本身），再放锁。目录已经不在算删掉了；删不掉的
  /// （文件被别的程序占着）照常抛 [FileSystemException]，锁照样放掉。
  void deleteAndRelease() {
    final int? handle = _handle;
    if (handle == null) {
      // 放过的锁再删是持有方的生命周期误用（本进程的代码写错了），不是运行期状态。
      throw InvariantError('lock on $_path is not held');
    }
    try {
      if (Platform.isWindows) {
        // 自己的句柄不共享删除：按路径删目录本身会撞上它，先清内容、再用句柄标删除，
        // 关句柄时目录才真正消失。
        _deleteChildren(_path);
        if (Directory(_path).existsSync()) {
          _windows.markDeleted(handle, _path);
        }
      } else {
        try {
          Directory(_path).deleteSync(recursive: true);
        } on PathNotFoundException {
          // 已经不在了。
        }
      }
    } finally {
      release();
    }
  }

  /// 把锁住的目录改名到 [target]（同一个目录、锁照旧）。[target] 已经在了、或目录已经
  /// 被删掉时返回 false。
  bool _renameTo(String target) {
    final int handle = _handle!;
    if (Platform.isWindows) {
      if (!_windows.renameByHandle(handle, target)) return false;
    } else {
      try {
        Directory(_path).renameSync(target);
      } on FileSystemException {
        return false;
      }
    }
    _path = target;
    return true;
  }
}

void _deleteChildren(String directory) {
  final List<FileSystemEntity> children;
  try {
    children = Directory(directory).listSync(followLinks: false);
  } on PathNotFoundException {
    return;
  }
  for (final FileSystemEntity child in children) {
    try {
      child.deleteSync(recursive: true);
    } on PathNotFoundException {
      // 别人先删了。
    }
  }
}

/// 试着锁 [path] 这个**已经存在**的目录：拿到返回锁（调用方持着，句柄活到放锁或进程
/// 退出）；目录不在、不是目录、或有人持着（本进程别的句柄也算）返回 null。不等待。
///
/// 区分「不在」与「有人持着」：返回 null 后目录还在，就是有人持着。
ProcessDirectoryLock? tryLockProcessDirectory(String path) {
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.directory) {
    return null;
  }
  final int? handle = Platform.isWindows
      ? _windows.tryLock(path)
      : _posix.tryLock(path);
  return handle == null ? null : ProcessDirectoryLock._(path, handle);
}

/// 只给 POSIX：同 [tryLockProcessDirectory]，但返回 null 只表示「有人持着」。别的原因（文件
/// 系统不支持锁、没权限打开、目录不在）抛 [FileSystemException]，带系统错误码——报成「被占」
/// 会让人去找一个不存在的进程。
ProcessDirectoryLock? tryLockPosixDirectory(String path) {
  final ({int? fd, int errno}) attempt = _posix.attemptLock(path);
  final int? fd = attempt.fd;
  if (fd != null) return ProcessDirectoryLock._(path, fd);
  if (attempt.errno == _Posix.wouldBlock) return null;
  throw FileSystemException(
    'cannot lock directory',
    path,
    OSError(_posix.describe(attempt.errno), attempt.errno),
  );
}

/// 在 [parent] 下认领一个叫 [name] 的新目录：它只以「本进程已经持着锁」的状态出现在
/// 最终名字下（见库注释的认领协议）。[name] 已经被占（盘上已有同名的东西）返回 null。
///
/// 同名只可能被同一个持有者自己并发认领（会话名只属于一个进程，别的名字带随机后缀）：
/// POSIX 的 `rename` 会替换一个空的同名目录，两个 isolate 同时认领同一个会话时后到的
/// 那个可能替换掉先到的空目录——最终名字下仍是本进程持着锁的目录，锁的语义不受影响。
ProcessDirectoryLock? claimProcessDirectory(String parent, String name) {
  final String target = p.join(parent, name);
  while (true) {
    if (FileSystemEntity.typeSync(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      return null;
    }
    Directory(parent).createSync(recursive: true);
    final String claimPath = p.join(
      parent,
      '$name.${_randomToken()}$kProcessDirectoryClaimSuffix',
    );
    Directory(claimPath).createSync();
    // 工作子目录随临时名一起建好：目录在最终名字下一出现就是完整的形状。
    // 临时名在建工作子目录之前就被清扫方删掉（没人持着的 `.claim`）：换个名字。
    if (ensureProcessDirectoryWork(claimPath) == null) continue;
    final ProcessDirectoryLock? lock = tryLockProcessDirectory(claimPath);
    if (lock == null) {
      // 清扫方此刻持着这个刚建的临时名（判它没人持、要删），或者已经删了：换个名字。
      continue;
    }
    if (lock._renameTo(target)) return lock;
    // 最终名字被占了，或临时名在拿锁前已被清扫方删掉（锁拿在一个没有名字的目录上）。
    try {
      lock.deleteAndRelease();
    } on FileSystemException {
      // 删不掉的临时名没人持着，清扫方会收。
    }
  }
}

final Random _random = Random.secure();

String _randomToken() =>
    _random.nextInt(1 << 32).toRadixString(36).padLeft(7, '0');

// ── POSIX：open(O_RDONLY | O_CLOEXEC) 目录 + flock(LOCK_EX | LOCK_NB) ──────────

typedef _OpenNative = Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Int32,)>);
typedef _Open = int Function(Pointer<Utf8>, int, int);
typedef _FlockNative = Int32 Function(Int32, Int32);
typedef _Flock = int Function(int, int);
typedef _CloseNative = Int32 Function(Int32);
typedef _Close = int Function(int);
typedef _ErrnoLocation = Pointer<Int32> Function();
typedef _StrerrorNative = Pointer<Utf8> Function(Int32);
typedef _Strerror = Pointer<Utf8> Function(int);

final _Posix _posix = _Posix();

final class _Posix {
  _Posix() {
    final DynamicLibrary libc = Platform.isAndroid
        ? DynamicLibrary.open('libc.so')
        : DynamicLibrary.process();
    // leaf：返回后不经过安全点，紧接着读到的 errno 就是这次调用留下的。两个调用都不等锁。
    _open = libc.lookupFunction<_OpenNative, _Open>('open', isLeaf: true);
    _flock = libc.lookupFunction<_FlockNative, _Flock>('flock', isLeaf: true);
    close = libc.lookupFunction<_CloseNative, _Close>('close');
    _errno = libc.lookupFunction<_ErrnoLocation, _ErrnoLocation>(
      Platform.isAndroid
          ? '__errno'
          : Platform.isMacOS || Platform.isIOS
          ? '__error'
          : '__errno_location',
      isLeaf: true,
    );
    _strerror = libc.lookupFunction<_StrerrorNative, _Strerror>('strerror');
  }

  late final _Open _open;
  late final _Flock _flock;
  late final _Close close;
  late final _ErrnoLocation _errno;
  late final _Strerror _strerror;

  static const int _oRdonly = 0;
  static const int _lockEx = 2;
  static const int _lockNb = 4;

  /// `O_CLOEXEC` 的取值按平台不同（Darwin 与 Linux 的头文件；Linux 各架构相同）。
  static int get _oCloexec =>
      Platform.isMacOS || Platform.isIOS ? 0x1000000 : 0x80000;

  /// `EWOULDBLOCK`：锁被别人持着。
  static int get wouldBlock => Platform.isMacOS || Platform.isIOS ? 35 : 11;

  String describe(int errno) => _strerror(errno).toDartString();

  int? tryLock(String path) => attemptLock(path).fd;

  /// 拿不到锁时 `fd` 为 null，`errno` 是 open / flock 失败的原因。
  ({int? fd, int errno}) attemptLock(String path) {
    final Pointer<Utf8> native = path.toNativeUtf8();
    try {
      final int fd = _open(native, _oRdonly | _oCloexec, 0);
      if (fd < 0) return (fd: null, errno: _errno().value);
      if (_flock(fd, _lockEx | _lockNb) != 0) {
        final int errno = _errno().value;
        close(fd);
        return (fd: null, errno: errno);
      }
      return (fd: fd, errno: 0);
    } finally {
      malloc.free(native);
    }
  }
}

// ── Windows：CreateFileW（目录、DELETE 访问、不共享删除、不可继承） ─────────────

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
typedef _SetFileInformationByHandleNative =
    Int32 Function(
      IntPtr file,
      Int32 infoClass,
      Pointer<Uint8> info,
      Uint32 size,
    );
typedef _SetFileInformationByHandle =
    int Function(int file, int infoClass, Pointer<Uint8> info, int size);
typedef _CloseHandleNative = Int32 Function(IntPtr);
typedef _CloseHandle = int Function(int);

final _Windows _windows = _Windows();

final class _Windows {
  _Windows() {
    final DynamicLibrary kernel32 = DynamicLibrary.open('kernel32.dll');
    _createFile = kernel32.lookupFunction<_CreateFileNative, _CreateFile>(
      'CreateFileW',
    );
    _setInfo = kernel32
        .lookupFunction<
          _SetFileInformationByHandleNative,
          _SetFileInformationByHandle
        >('SetFileInformationByHandle');
    closeHandle = kernel32.lookupFunction<_CloseHandleNative, _CloseHandle>(
      'CloseHandle',
    );
  }

  late final _CreateFile _createFile;
  late final _SetFileInformationByHandle _setInfo;
  late final _CloseHandle closeHandle;

  /// `DELETE`：改名 / 删除要用自己的句柄做（不共享删除时按路径做会撞上自己）。
  static const int _delete = 0x00010000;

  /// 只共享读 / 写，**不共享删除**：持着时别的进程删不掉、改不了名，要 `DELETE` 访问的
  /// 句柄也打不开（试锁撞上的就是这个）。
  static const int _shareReadWrite = 0x1 | 0x2;
  static const int _openExisting = 3;

  /// 打开目录必须带它。
  static const int _backupSemantics = 0x02000000;
  static const int _invalidHandle = -1;
  static const int _fileRenameInfo = 3;
  static const int _fileDispositionInfo = 4;

  int? tryLock(String path) {
    final Pointer<Utf16> native = path.toNativeUtf16();
    final int handle;
    try {
      // lpSecurityAttributes 传空：句柄不可继承。
      handle = _createFile(
        native,
        _delete,
        _shareReadWrite,
        nullptr,
        _openExisting,
        _backupSemantics,
        0,
      );
    } finally {
      malloc.free(native);
    }
    if (handle == _invalidHandle || handle == 0) return null;
    return handle;
  }

  /// `FILE_RENAME_INFO`：`{ BOOLEAN ReplaceIfExists（与 DWORD Flags 共用，按指针对齐）;
  /// HANDLE RootDirectory; DWORD FileNameLength; WCHAR FileName[]; }`。不替换已有的。
  bool renameByHandle(int handle, String target) {
    final int ptr = sizeOf<IntPtr>();
    final int nameOffset = 2 * ptr + 4;
    final int nameBytes = target.length * 2;
    final int size = nameOffset + nameBytes + 2;
    final Pointer<Uint8> info = calloc<Uint8>(size);
    try {
      info.cast<Uint32>().value = 0; // ReplaceIfExists = FALSE
      (info + ptr).cast<IntPtr>().value = 0; // RootDirectory = NULL
      (info + 2 * ptr).cast<Uint32>().value = nameBytes;
      final Pointer<Uint16> name = (info + nameOffset).cast<Uint16>();
      for (int i = 0; i < target.length; i++) {
        name[i] = target.codeUnitAt(i);
      }
      return _setInfo(handle, _fileRenameInfo, info, size) != 0;
    } finally {
      calloc.free(info);
    }
  }

  /// `FILE_DISPOSITION_INFO { BOOLEAN DeleteFile; }`：关句柄时删掉（目录须已清空）。
  void markDeleted(int handle, String path) {
    final Pointer<Uint8> info = calloc<Uint8>(1)..value = 1;
    try {
      if (_setInfo(handle, _fileDispositionInfo, info, 1) == 0) {
        throw FileSystemException('cannot delete locked directory', path);
      }
    } finally {
      calloc.free(info);
    }
  }
}

// ── 文件锁原语（database_swap.dart 用）──────────────────────────────────────────

/// 数据库开库 / 换库锁用的文件锁原语：POSIX `flock`（按打开的文件对象记）、Windows
/// `LockFileEx`。判据与取舍见 `database_swap.dart`；系统调用的符号查找集中在本文件。
abstract interface class AdvisoryFileLocks {
  /// 打开（没有就建）锁文件，返回原生句柄；打不开抛 [FileSystemException]。
  int open(String path);

  /// 非阻塞加锁；别人持着冲突的锁时返回 false。
  bool tryLock(int handle, {required bool exclusive});

  /// 放锁并关句柄。
  void unlockAndClose(int handle);

  /// 只关句柄（没加上锁时）。
  void close(int handle);
}

final AdvisoryFileLocks advisoryFileLocks = Platform.isWindows
    ? _WindowsFileLocks()
    : _PosixFileLocks();

// POSIX：open(O_RDWR | O_CREAT | O_CLOEXEC, 0644) + flock(LOCK_SH / LOCK_EX | LOCK_NB)。
// flock 的锁跟着打开的文件对象走（不是按进程），同进程另一个 fd 也会撞上。

final class _PosixFileLocks implements AdvisoryFileLocks {
  _PosixFileLocks() {
    final DynamicLibrary libc = Platform.isAndroid
        ? DynamicLibrary.open('libc.so')
        : DynamicLibrary.process();
    _open = libc.lookupFunction<_OpenNative, _Open>('open');
    _flock = libc.lookupFunction<_FlockNative, _Flock>('flock');
    _close = libc.lookupFunction<_CloseNative, _Close>('close');
  }

  late final _Open _open;
  late final _Flock _flock;
  late final _Close _close;

  static const int _oRdwr = 2;
  static const int _lockSh = 1;
  static const int _lockEx = 2;
  static const int _lockNb = 4;
  static const int _lockUn = 8;
  static const int _mode0644 = 420;

  static bool get _darwin => Platform.isMacOS || Platform.isIOS;

  /// `O_CREAT` / `O_CLOEXEC` 的取值按平台不同（Darwin 与 Linux 的头文件；Linux 各架构相同）。
  static int get _oCreat => _darwin ? 0x200 : 0x40;
  static int get _oCloexec => _darwin ? 0x1000000 : 0x80000;

  @override
  int open(String path) {
    final Pointer<Utf8> native = path.toNativeUtf8();
    final int fd;
    try {
      fd = _open(native, _oRdwr | _oCreat | _oCloexec, _mode0644);
    } finally {
      malloc.free(native);
    }
    if (fd < 0) throw FileSystemException('cannot open database lock', path);
    return fd;
  }

  @override
  bool tryLock(int handle, {required bool exclusive}) =>
      _flock(handle, (exclusive ? _lockEx : _lockSh) | _lockNb) == 0;

  @override
  void unlockAndClose(int handle) {
    _flock(handle, _lockUn);
    _close(handle);
  }

  @override
  void close(int handle) => _close(handle);
}

// Windows：CreateFileW（读写、共享读写删、不可继承）+ LockFileEx。锁的是文件末尾远处的
// 一个字节（偏移 2^62），文件正文（持锁者的名字）照常能读写。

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
typedef _UnlockFileExNative =
    Int32 Function(
      IntPtr file,
      Uint32 reserved,
      Uint32 lengthLow,
      Uint32 lengthHigh,
      Pointer<Uint8> overlapped,
    );
typedef _UnlockFileEx =
    int Function(
      int file,
      int reserved,
      int lengthLow,
      int lengthHigh,
      Pointer<Uint8> overlapped,
    );

final class _WindowsFileLocks implements AdvisoryFileLocks {
  _WindowsFileLocks() {
    final DynamicLibrary kernel32 = DynamicLibrary.open('kernel32.dll');
    _createFile = kernel32.lookupFunction<_CreateFileNative, _CreateFile>(
      'CreateFileW',
    );
    _lockFileEx = kernel32.lookupFunction<_LockFileExNative, _LockFileEx>(
      'LockFileEx',
    );
    _unlockFileEx = kernel32.lookupFunction<_UnlockFileExNative, _UnlockFileEx>(
      'UnlockFileEx',
    );
    _closeHandle = kernel32.lookupFunction<_CloseHandleNative, _CloseHandle>(
      'CloseHandle',
    );
  }

  late final _CreateFile _createFile;
  late final _LockFileEx _lockFileEx;
  late final _UnlockFileEx _unlockFileEx;
  late final _CloseHandle _closeHandle;

  static const int _genericReadWrite = 0x80000000 | 0x40000000;
  static const int _shareAll = 0x1 | 0x2 | 0x4;
  static const int _openAlways = 4;
  static const int _attributeNormal = 0x80;
  static const int _invalidHandle = -1;
  static const int _lockExclusive = 0x2;
  static const int _failImmediately = 0x1;

  /// 锁区间起点的高 32 位：偏移 2^62。
  static const int _rangeOffsetHigh = 0x40000000;

  /// `OVERLAPPED { ULONG_PTR Internal; ULONG_PTR InternalHigh; DWORD Offset;
  /// DWORD OffsetHigh; HANDLE hEvent; }`，按区间起点填好。
  Pointer<Uint8> _overlapped() {
    final int ptr = sizeOf<IntPtr>();
    final Pointer<Uint8> o = calloc<Uint8>(3 * ptr + 8);
    (o + 2 * ptr + 4).cast<Uint32>().value = _rangeOffsetHigh;
    return o;
  }

  @override
  int open(String path) {
    final Pointer<Utf16> native = path.toNativeUtf16();
    final int handle;
    try {
      // lpSecurityAttributes 传空：句柄不可继承。
      handle = _createFile(
        native,
        _genericReadWrite,
        _shareAll,
        nullptr,
        _openAlways,
        _attributeNormal,
        0,
      );
    } finally {
      malloc.free(native);
    }
    if (handle == _invalidHandle || handle == 0) {
      throw FileSystemException('cannot open database lock', path);
    }
    return handle;
  }

  @override
  bool tryLock(int handle, {required bool exclusive}) {
    final Pointer<Uint8> o = _overlapped();
    try {
      return _lockFileEx(
            handle,
            (exclusive ? _lockExclusive : 0) | _failImmediately,
            0,
            1,
            0,
            o,
          ) !=
          0;
    } finally {
      calloc.free(o);
    }
  }

  @override
  void unlockAndClose(int handle) {
    final Pointer<Uint8> o = _overlapped();
    try {
      _unlockFileEx(handle, 0, 1, 0, o);
    } finally {
      calloc.free(o);
      _closeHandle(handle);
    }
  }

  @override
  void close(int handle) => _closeHandle(handle);
}
