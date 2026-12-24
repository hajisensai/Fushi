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
/// 例外是**按文件 ID**（`FILE_OPEN_BY_FILE_ID` / `OpenFileById`）打开的句柄：它即使
/// 共享了一切，NTFS 也不让改名顶掉这个文件的**最后一个**名字，回
/// `STATUS_ACCESS_DENIED`（BUG-6407）。杀软的内核驱动扫刚关闭的文件时就留着这样
/// 的句柄，几十到几百毫秒；同一个目标接连写两次，第二次的目标正是刚写完、正在被
/// 扫的那个文件。文件还有别的名字时不受此限，所以这时先给旧文件加一个临时硬链接
/// 再替换，见 [_replaceTargetOpenedById]。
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
typedef _NtQueryInformationFileNative =
    Int32 Function(
      IntPtr,
      Pointer<_IoStatusBlock>,
      Pointer<Void>,
      Uint32,
      Int32,
    );
typedef _NtQueryInformationFileDart =
    int Function(int, Pointer<_IoStatusBlock>, Pointer<Void>, int, int);
typedef _NtCloseNative = Int32 Function(IntPtr);
typedef _NtCloseDart = int Function(int);
typedef _RtlNtStatusToDosErrorNative = Uint32 Function(Int32);
typedef _RtlNtStatusToDosErrorDart = int Function(int);

const int _kDelete = 0x00010000;
const int _kSynchronize = 0x00100000;
const int _kFileReadAttributes = 0x80;
const int _kShareAll = 0x1 | 0x2 | 0x4;
const int _kFileOpen = 1;
const int _kFileSynchronousIoNonalert = 0x20;
const int _kFileNonDirectoryFile = 0x40;
const int _kFileOpenReparsePoint = 0x00200000;
const int _kObjCaseInsensitive = 0x40;
const int _kUnicodeStringMaxBytes = 0xfffe;
const int _kFileBasicInformation = 4;
const int _kFileStandardInformation = 5;
const int _kFileProcessIdsUsingFileInformation = 47;
const int _kFileAttributeReadonly = 0x1;
const int _kFileLinkInformation = 11;
const int _kFileDispositionInformationEx = 64;
const int _kFileRenameInformationEx = 65;
const int _kFileRenameReplaceIfExists = 0x1;
const int _kFileRenamePosixSemantics = 0x2;
const int _kFileDispositionDelete = 0x1;
const int _kFileDispositionPosixSemantics = 0x2;

/// `STATUS_ACCESS_DENIED`（按 `Int32` 读回来的值）。
const int _kStatusAccessDenied = 0xc0000022 - 0x100000000;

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
      queryInformationFile = ntdll
          .lookupFunction<
            _NtQueryInformationFileNative,
            _NtQueryInformationFileDart
          >('NtQueryInformationFile'),
      close = ntdll.lookupFunction<_NtCloseNative, _NtCloseDart>('NtClose'),
      statusToDosError = ntdll
          .lookupFunction<
            _RtlNtStatusToDosErrorNative,
            _RtlNtStatusToDosErrorDart
          >('RtlNtStatusToDosError', isLeaf: true);

  final _NtCreateFileDart createFile;
  final _NtSetInformationFileDart setInformationFile;
  final _NtQueryInformationFileDart queryInformationFile;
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
      int status = _replace(nt, ioStatus, handle, target);
      if (status == _kStatusAccessDenied) {
        status = _replaceTargetOpenedById(nt, ioStatus, handle, source, target);
      }
      if (status >= 0) return true;
      final int error = nt.statusToDosError(status);
      if (error == _kErrorInvalidParameter ||
          error == _kErrorNotSupported ||
          error == _kErrorInvalidFunction) {
        return false;
      }
      throw _renameError(nt, source, target, status, 'NtSetInformationFile');
    } finally {
      nt.close(handle);
    }
  } finally {
    calloc.free(ioStatus);
  }
}

/// 把 [handle] 指的文件用 POSIX 语义改名到 [target]，返回 `NTSTATUS`。
int _replace(
  _Ntdll nt,
  Pointer<_IoStatusBlock> ioStatus,
  int handle,
  String target,
) => _setName(
  nt,
  ioStatus,
  handle,
  _kFileRenameInformationEx,
  _kFileRenameReplaceIfExists | _kFileRenamePosixSemantics,
  target,
);

/// [target] 的替换得到 `STATUS_ACCESS_DENIED` 之后走的路：目标正被人按文件 ID 开着
/// （见库注释）时，给旧文件加一个临时硬链接、再替换、再删掉这个硬链接。
///
/// 不等对方放手，也不先删 / 先挪走目标：[target] 这个名字自始至终指着完整的旧文件
/// 或完整的新文件，进程崩在中间最多在旁边留下一个 `.tmp`。返回替换的 `NTSTATUS`；
/// 前提不成立（目标只读、打不开、文件系统没有硬链接）时原样返回
/// `STATUS_ACCESS_DENIED`、什么也不动。
int _replaceTargetOpenedById(
  _Ntdll nt,
  Pointer<_IoStatusBlock> ioStatus,
  int sourceHandle,
  String source,
  String target,
) {
  // 先拿到旧文件的 DELETE 权限再加名字：拿得到，说明没有谁不许删它，加上去的名字
  // 就一定删得掉；拿不到就不加。
  final (status: int openStatus, handle: int old) = _openExisting(
    nt,
    ioStatus,
    target,
    _kDelete | _kFileReadAttributes,
  );
  if (openStatus < 0) return _kStatusAccessDenied;
  try {
    // 只读的目标本来就不许替换，也删不掉加上去的名字。
    if (_isReadOnly(nt, ioStatus, old)) return _kStatusAccessDenied;
    // [source] 是这次写入独有的名字，加后缀也不会与别人的重名。
    final String aside = '$source.old.tmp';
    if (_setName(nt, ioStatus, old, _kFileLinkInformation, 0, aside) < 0) {
      return _kStatusAccessDenied;
    }
    final (status: int asideStatus, handle: int asideHandle) = _openExisting(
      nt,
      ioStatus,
      aside,
      _kDelete,
    );
    final int replaced = _replace(nt, ioStatus, sourceHandle, target);
    if (asideStatus >= 0) {
      // 删不掉只有一种情形：旧文件正作为可执行映像映射着。替换已经成立，旧内容以
      // `.tmp` 留在旁边，不影响结局。
      _deletePosix(nt, ioStatus, asideHandle);
      nt.close(asideHandle);
    }
    return replaced;
  } finally {
    nt.close(old);
  }
}

/// 立刻摘掉打开 [handle] 用的那个名字；别人还开着这个文件也照样摘掉。
void _deletePosix(_Ntdll nt, Pointer<_IoStatusBlock> ioStatus, int handle) {
  final Pointer<Uint32> flags = calloc<Uint32>();
  try {
    flags.value = _kFileDispositionDelete | _kFileDispositionPosixSemantics;
    nt.setInformationFile(
      handle,
      ioStatus,
      flags.cast<Void>(),
      sizeOf<Uint32>(),
      _kFileDispositionInformationEx,
    );
  } finally {
    calloc.free(flags);
  }
}

/// FILE_BASIC_INFORMATION（40 字节）的 FileAttributes（偏移 32）带不带只读。
bool _isReadOnly(_Ntdll nt, Pointer<_IoStatusBlock> ioStatus, int handle) {
  const int size = 40;
  final Pointer<Uint8> info = calloc<Uint8>(size);
  try {
    final int status = nt.queryInformationFile(
      handle,
      ioStatus,
      info.cast<Void>(),
      size,
      _kFileBasicInformation,
    );
    return status >= 0 && info[32] & _kFileAttributeReadonly != 0;
  } finally {
    calloc.free(info);
  }
}

/// 对 [handle] 设一个带路径的信息类（改名 / 加硬链接），返回 `NTSTATUS`。
int _setName(
  _Ntdll nt,
  Pointer<_IoStatusBlock> ioStatus,
  int handle,
  int infoClass,
  int flags,
  String path,
) {
  final List<int> name = _ntPath(path).codeUnits;
  // FILE_RENAME_INFORMATION / FILE_LINK_INFORMATION 同一布局：
  // { union { BOOLEAN ReplaceIfExists; ULONG Flags; }; HANDLE RootDirectory;
  // ULONG FileNameLength; WCHAR FileName[1]; }。
  // Flags 之后按指针宽度对齐放 RootDirectory，FileName 紧跟 FileNameLength。
  final int lengthOffset = sizeOf<IntPtr>() * 2;
  final int nameOffset = lengthOffset + 4;
  final int nameBytes = name.length * 2;
  final int size = nameOffset + nameBytes + 2;
  final Pointer<Uint8> info = calloc<Uint8>(size);
  try {
    info.cast<Uint32>().value = flags;
    Pointer<Uint32>.fromAddress(info.address + lengthOffset).value = nameBytes;
    final Pointer<Uint16> nameUnits = Pointer<Uint16>.fromAddress(
      info.address + nameOffset,
    );
    for (int i = 0; i < name.length; i++) {
      nameUnits[i] = name[i];
    }
    return nt.setInformationFile(
      handle,
      ioStatus,
      info.cast<Void>(),
      size,
      infoClass,
    );
  } finally {
    calloc.free(info);
  }
}

/// 以 `DELETE` 权限打开 [source]（改名要的权限），返回句柄；打不开抛
/// [FileSystemException]。改名改的是这个名字本身：它是符号链接 / junction 时改
/// 链接，不跟随到目标（与 MoveFileEx 一致）。
int _openForRename(
  _Ntdll nt,
  Pointer<_IoStatusBlock> ioStatus,
  String source,
  String target,
) {
  // UNICODE_STRING 的长度是 16 位字节数：超过就不是一个能交给内核的路径，
  // 不能截断成别的名字。
  if (_ntPath(source).length * 2 > _kUnicodeStringMaxBytes) {
    throw FileSystemException(
      "Cannot rename file to '$target': path is too long",
      source,
    );
  }
  final (:int status, :int handle) = _openExisting(
    nt,
    ioStatus,
    source,
    _kDelete,
  );
  if (status < 0) {
    throw _renameError(nt, source, target, status, 'NtCreateFile');
  }
  return handle;
}

/// 打开已存在的文件 [path] 本身（不跟随链接），与别人的任何打开方式都相容。
/// `status < 0` 时没有句柄。
({int status, int handle}) _openExisting(
  _Ntdll nt,
  Pointer<_IoStatusBlock> ioStatus,
  String path,
  int access,
) {
  final List<int> units = _ntPath(path).codeUnits;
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
      access | _kSynchronize,
      attributes,
      ioStatus,
      nullptr,
      0,
      _kShareAll,
      _kFileOpen,
      _kFileNonDirectoryFile |
          _kFileSynchronousIoNonalert |
          _kFileOpenReparsePoint,
      nullptr,
      0,
    );
    return (status: status, handle: handle.value);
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

/// 改名失败的异常。Win32 错误码把好几种原因折叠成「拒绝访问」，光凭它定不了是
/// 谁挡的（BUG-6407），所以消息里带上哪一步失败、原始 `NTSTATUS`，以及源 / 目标
/// 当时的状况（见 [_describeFile]）。
FileSystemException _renameError(
  _Ntdll nt,
  String source,
  String target,
  int status,
  String step,
) {
  final int code = nt.statusToDosError(status);
  final String message = 'Cannot rename file to \'$target\'';
  final OSError osError = OSError(
    'Windows error $code: $step returned ${_hexStatus(status)}; '
    'source ${_describeFile(nt, source)}; '
    'target ${_describeFile(nt, target)}',
    code,
  );
  return switch (code) {
    _kErrorFileNotFound ||
    _kErrorPathNotFound => PathNotFoundException(source, osError, message),
    _kErrorAccessDenied ||
    _kErrorSharingViolation => PathAccessException(source, osError, message),
    _ => FileSystemException(message, source, osError),
  };
}

String _hexStatus(int status) =>
    '0x${(status & 0xffffffff).toRadixString(16).padLeft(8, '0')}';

/// [path] 此刻的状况，只给失败消息用：打不打得开、是否正在被删、是否只读、哪些
/// 进程开着它（含本进程自己的句柄）。只读查询，不改变任何东西。
String _describeFile(_Ntdll nt, String path) {
  if (_ntPath(path).length * 2 > _kUnicodeStringMaxBytes) return 'too long';
  final Pointer<_IoStatusBlock> ioStatus = calloc<_IoStatusBlock>();
  // FILE_PROCESS_IDS_USING_FILE_INFORMATION：{ ULONG Count; ULONG_PTR Ids[]; }，
  // 数组按指针宽度对齐。装不下时查询失败，消息里写出状态码。
  const int infoBytes = 1024;
  final Pointer<Uint8> info = calloc<Uint8>(infoBytes);
  try {
    final (:int status, :int handle) = _openExisting(
      nt,
      ioStatus,
      path,
      _kFileReadAttributes,
    );
    if (status < 0) return 'cannot be opened (${_hexStatus(status)})';
    int query(int infoClass, int size) => nt.queryInformationFile(
      handle,
      ioStatus,
      info.cast<Void>(),
      size,
      infoClass,
    );
    try {
      final List<String> facts = <String>[];
      // FILE_STANDARD_INFORMATION（24 字节）：DeletePending 在偏移 20。
      if (query(_kFileStandardInformation, 24) >= 0 && info[20] != 0) {
        facts.add('delete pending');
      }
      if (_isReadOnly(nt, ioStatus, handle)) facts.add('read-only');
      final int idsStatus = query(
        _kFileProcessIdsUsingFileInformation,
        infoBytes,
      );
      if (idsStatus < 0) {
        facts.add('open by unknown processes (${_hexStatus(idsStatus)})');
      } else {
        final Pointer<UintPtr> ids = Pointer<UintPtr>.fromAddress(
          info.address + sizeOf<UintPtr>(),
        );
        facts.add(
          'open by pids ${<int>[for (int i = 0; i < info.cast<Uint32>().value; i++) ids[i]]}',
        );
      }
      return facts.join(', ');
    } finally {
      nt.close(handle);
    }
  } finally {
    calloc
      ..free(info)
      ..free(ioStatus);
  }
}
