/// Windows 上「改名并覆盖已存在目标」的 POSIX 语义版本。
///
/// `dart:io` 的 `File.rename` 在 Windows 上走 `MoveFileExW(MOVEFILE_REPLACE_EXISTING)`，
/// 也就是经典语义的替换：**目标只要还有任何一个打开着的句柄**，替换就以
/// `ERROR_ACCESS_DENIED` 失败——哪怕那个句柄带着 `FILE_SHARE_DELETE`。打开目标的
/// 不只是读内容的人：`File.existsSync` / `stat` / `length`（`GetFileAttributesExW`）
/// 在内核里也会短暂打开文件，杀软 / 索引器 / 资源管理器扫刚落盘的文件同样如此。
/// 它们跟写者撞上的那一瞬，经典替换就「拒绝访问」（BUG-5651，实测并发
/// `existsSync` 下约 5% 的替换失败）。
///
/// POSIX 语义（`FileRenameInformationEx` 带 `FILE_RENAME_REPLACE_IF_EXISTS |
/// FILE_RENAME_POSIX_SEMANTICS`，Windows 10 1607+ 的 NTFS）下，目标上带
/// `FILE_SHARE_DELETE` 的句柄不再挡替换：旧文件从目录里摘掉、已打开的句柄继续读
/// 旧内容，新文件立刻占住这个名字——与 POSIX `rename(2)` 一致。不带
/// `FILE_SHARE_DELETE` 打开目标的读者（`dart:io` 的 `readAsString` 等）仍会让替换
/// 失败（共享冲突），那一类由 `atomic_text_file.dart` 的读写锁负责。
///
/// 直接调 ntdll（`NtCreateFile` / `NtSetInformationFile`），不走 kernel32 +
/// `GetLastError`：错误码随返回值（`NTSTATUS`）一起回来。`GetLastError` 经
/// `dart:ffi` 读不可靠——实测一次失败的 `CreateFileW` 之后读回来是 0（VM 在两次
/// 调用之间会做别的系统调用）。
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

final class _UnicodeString extends Struct {
  @Uint16()
  external int length;
  @Uint16()
  external int maximumLength;
  external Pointer<Uint16> buffer;
}

final class _ObjectAttributes extends Struct {
  @Uint32()
  external int length;
  external Pointer<Void> rootDirectory;
  external Pointer<_UnicodeString> objectName;
  @Uint32()
  external int attributes;
  external Pointer<Void> securityDescriptor;
  external Pointer<Void> securityQualityOfService;
}

final class _IoStatusBlock extends Struct {
  external Pointer<Void> status;
  @UintPtr()
  external int information;
}

typedef _NtCreateFileNative =
    Int32 Function(
      Pointer<IntPtr>,
      Uint32,
      Pointer<_ObjectAttributes>,
      Pointer<_IoStatusBlock>,
      Pointer<Int64>,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Pointer<Void>,
      Uint32,
    );
typedef _NtCreateFileDart =
    int Function(
      Pointer<IntPtr>,
      int,
      Pointer<_ObjectAttributes>,
      Pointer<_IoStatusBlock>,
      Pointer<Int64>,
      int,
      int,
      int,
      int,
      Pointer<Void>,
      int,
    );
typedef _NtSetInformationFileNative =
    Int32 Function(
      IntPtr,
      Pointer<_IoStatusBlock>,
      Pointer<Void>,
      Uint32,
      Int32,
    );
typedef _NtSetInformationFileDart =
    int Function(int, Pointer<_IoStatusBlock>, Pointer<Void>, int, int);
typedef _NtCloseNative = Int32 Function(IntPtr);
typedef _NtCloseDart = int Function(int);
typedef _RtlNtStatusToDosErrorNative = Uint32 Function(Int32);
typedef _RtlNtStatusToDosErrorDart = int Function(int);

const int _kDelete = 0x00010000;
const int _kSynchronize = 0x00100000;
const int _kShareAll = 0x1 | 0x2 | 0x4;
const int _kFileOpen = 1;
const int _kFileSynchronousIoNonalert = 0x20;
const int _kFileNonDirectoryFile = 0x40;
const int _kFileOpenReparsePoint = 0x00200000;
const int _kObjCaseInsensitive = 0x40;
const int _kUnicodeStringMaxBytes = 0xfffe;
const int _kFileRenameInformationEx = 65;
const int _kFileRenameReplaceIfExists = 0x1;
const int _kFileRenamePosixSemantics = 0x2;

const int _kErrorInvalidFunction = 1;
const int _kErrorFileNotFound = 2;
const int _kErrorPathNotFound = 3;
const int _kErrorAccessDenied = 5;
const int _kErrorSharingViolation = 32;
const int _kErrorNotSupported = 50;
const int _kErrorInvalidParameter = 87;

final class _Ntdll {
  _Ntdll(DynamicLibrary ntdll)
    : createFile = ntdll.lookupFunction<_NtCreateFileNative, _NtCreateFileDart>(
        'NtCreateFile',
      ),
      setInformationFile = ntdll
          .lookupFunction<
            _NtSetInformationFileNative,
            _NtSetInformationFileDart
          >('NtSetInformationFile'),
      close = ntdll.lookupFunction<_NtCloseNative, _NtCloseDart>('NtClose'),
      statusToDosError = ntdll
          .lookupFunction<
            _RtlNtStatusToDosErrorNative,
            _RtlNtStatusToDosErrorDart
          >('RtlNtStatusToDosError', isLeaf: true);

  final _NtCreateFileDart createFile;
  final _NtSetInformationFileDart setInformationFile;
  final _NtCloseDart close;
  final _RtlNtStatusToDosErrorDart statusToDosError;
}

final _Ntdll _ntdll = _Ntdll(DynamicLibrary.open('ntdll.dll'));

/// 用 POSIX 语义把 [source] 改名到 [target]，[target] 已存在就原子地替换掉它。
/// 只在 Windows 上调用。
///
/// 成功返回 true。文件系统不支持这种改名（FAT / exFAT、部分网络盘、1607 之前的
/// Windows：映射成 `ERROR_INVALID_PARAMETER` / `ERROR_NOT_SUPPORTED` /
/// `ERROR_INVALID_FUNCTION`）时什么也不动、返回 false，由调用方改走经典替换
/// （`File.rename`）——那是文件系统能力的边界，不是失败。其它错误抛
/// [FileSystemException]（子类型与 `dart:io` 的映射一致），[source] 原样留着。
///
/// 同步调用，会阻塞所在 isolate 直到文件系统答复（网络盘上可能很久）：别在
/// 有事件循环要跑的 isolate 里直接调，`atomic_text_file.dart` 放在一次性的后台
/// isolate 里调。
bool renameReplacingWithPosixSemantics(String source, String target) {
  assert(Platform.isWindows);
  final _Ntdll nt = _ntdll;
  final Pointer<_IoStatusBlock> ioStatus = calloc<_IoStatusBlock>();
  try {
    final int handle = _openForRename(nt, ioStatus, source, target);
    try {
      final List<int> name = _ntPath(target).codeUnits;
      // FILE_RENAME_INFORMATION：{ union { BOOLEAN ReplaceIfExists; ULONG Flags; };
      // HANDLE RootDirectory; ULONG FileNameLength; WCHAR FileName[1]; }。
      // Flags 之后按指针宽度对齐放 RootDirectory，FileName 紧跟 FileNameLength。
      final int pointerSize = sizeOf<IntPtr>();
      final int lengthOffset = pointerSize * 2;
      final int nameOffset = lengthOffset + 4;
      final int nameBytes = name.length * 2;
      final int size = nameOffset + nameBytes + 2;
      final Pointer<Uint8> info = calloc<Uint8>(size);
      try {
        info.cast<Uint32>().value =
            _kFileRenameReplaceIfExists | _kFileRenamePosixSemantics;
        Pointer<Uint32>.fromAddress(info.address + lengthOffset).value =
            nameBytes;
        final Pointer<Uint16> nameUnits = Pointer<Uint16>.fromAddress(
          info.address + nameOffset,
        );
        for (int i = 0; i < name.length; i++) {
          nameUnits[i] = name[i];
        }
        final int status = nt.setInformationFile(
          handle,
          ioStatus,
          info.cast<Void>(),
          size,
          _kFileRenameInformationEx,
        );
        if (status >= 0) return true;
        final int error = nt.statusToDosError(status);
        if (error == _kErrorInvalidParameter ||
            error == _kErrorNotSupported ||
            error == _kErrorInvalidFunction) {
          return false;
        }
        throw _renameError(source, target, error);
      } finally {
        calloc.free(info);
      }
    } finally {
      nt.close(handle);
    }
  } finally {
    calloc.free(ioStatus);
  }
}

/// 以 `DELETE` 权限打开 [source]（改名要的权限），返回句柄；打不开抛
/// [FileSystemException]。
int _openForRename(
  _Ntdll nt,
  Pointer<_IoStatusBlock> ioStatus,
  String source,
  String target,
) {
  final List<int> units = _ntPath(source).codeUnits;
  // UNICODE_STRING 的长度是 16 位字节数：超过就不是一个能交给内核的路径，
  // 不能截断成别的名字。
  if (units.length * 2 > _kUnicodeStringMaxBytes) {
    throw FileSystemException(
      "Cannot rename file to '$target': path is too long",
      source,
    );
  }
  final Pointer<Uint16> buffer = calloc<Uint16>(units.length + 1);
  final Pointer<_UnicodeString> name = calloc<_UnicodeString>();
  final Pointer<_ObjectAttributes> attributes = calloc<_ObjectAttributes>();
  final Pointer<IntPtr> handle = calloc<IntPtr>();
  try {
    for (int i = 0; i < units.length; i++) {
      buffer[i] = units[i];
    }
    name.ref
      ..length = units.length * 2
      ..maximumLength = units.length * 2
      ..buffer = buffer;
    attributes.ref
      ..length = sizeOf<_ObjectAttributes>()
      ..objectName = name
      ..attributes = _kObjCaseInsensitive;
    final int status = nt.createFile(
      handle,
      _kDelete | _kSynchronize,
      attributes,
      ioStatus,
      nullptr,
      0,
      _kShareAll,
      _kFileOpen,
      // 改名改的是这个名字本身：它是符号链接 / junction 时改链接，不跟随到目标
      // （与 MoveFileEx 一致）。
      _kFileNonDirectoryFile |
          _kFileSynchronousIoNonalert |
          _kFileOpenReparsePoint,
      nullptr,
      0,
    );
    if (status < 0) {
      throw _renameError(source, target, nt.statusToDosError(status));
    }
    return handle.value;
  } finally {
    calloc
      ..free(handle)
      ..free(attributes)
      ..free(name)
      ..free(buffer);
  }
}

/// [path] 的 NT 路径（`\??\C:\...`、`\??\UNC\server\share\...`）：绝对、规范化，
/// 不受 MAX_PATH 限制。
String _ntPath(String path) {
  if (path.startsWith(r'\\?\')) return '\\??\\${path.substring(4)}';
  final String absolute = p.windows.normalize(p.absolute(path));
  if (absolute.startsWith(r'\\')) {
    return '\\??\\UNC\\${absolute.substring(2)}';
  }
  return '\\??\\$absolute';
}

FileSystemException _renameError(String source, String target, int code) {
  final String message = 'Cannot rename file to \'$target\'';
  final OSError osError = OSError('Windows error $code', code);
  return switch (code) {
    _kErrorFileNotFound ||
    _kErrorPathNotFound => PathNotFoundException(source, osError, message),
    _kErrorAccessDenied ||
    _kErrorSharingViolation => PathAccessException(source, osError, message),
    _ => FileSystemException(message, source, osError),
  };
}
