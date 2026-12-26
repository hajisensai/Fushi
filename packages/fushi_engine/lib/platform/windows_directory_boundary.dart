/// Windows 虚拟盘上的真实目录边界（BUG-6876）。
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// 部分驱动未向 Mount Manager 注册盘符，无法把最终路径转回 DOS 路径。
/// 对根和父目录都跟随重解析点取 NT 设备路径，保留卷身份，不能用去掉卷名的
/// 相对路径，也不能把 NT 路径交给会补上当前盘符的 path.absolute。
Future<bool> windowsDirectoryWithinRoot(String root, String directory) =>
    runIsolateWithRoots(() {
      final String base = _finalDirectoryPath(root);
      final String child = directory == root
          ? base
          : _finalDirectoryPath(directory);
      return child == base || child.startsWith('$base\\');
    });

const int _shareReadWriteDelete = 0x1 | 0x2 | 0x4;
const int _openExisting = 3;
const int _fileFlagBackupSemantics = 0x02000000;
const int _volumeNameNt = 0x2;
const int _maxPathUnits = 32768;

String _finalDirectoryPath(String path) => using((Arena arena) {
  final int handle = _createFile(
    path.toNativeUtf16(allocator: arena),
    0,
    _shareReadWriteDelete,
    nullptr,
    _openExisting,
    _fileFlagBackupSemantics, // 打开目录，不传 FILE_FLAG_OPEN_REPARSE_POINT。
    0,
  );
  if (handle == -1) {
    throw FileSystemException('Windows 1005 后 CreateFileW 打开目录失败', path);
  }
  try {
    final Pointer<Utf16> buffer = arena<Uint16>(_maxPathUnits).cast<Utf16>();
    final int length = _getFinalPathNameByHandle(
      handle,
      buffer,
      _maxPathUnits,
      _volumeNameNt, // FILE_NAME_NORMALIZED = 0，取最终路径而非打开时的名字。
    );
    if (length == 0 || length >= _maxPathUnits) {
      throw FileSystemException(
        'Windows 1005 后 GetFinalPathNameByHandleW 失败',
        path,
      );
    }
    final String name = buffer.toDartString(length: length);
    if (!name.startsWith(r'\Device\') || name.length <= r'\Device\'.length) {
      throw FileSystemException('Windows 最终路径缺少设备名', path);
    }
    return name.endsWith(r'\') ? name.substring(0, name.length - 1) : name;
  } finally {
    _closeHandle(handle);
  }
});

final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');
typedef _CreateFile =
    int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int);
final _CreateFile _createFile = _kernel32
    .lookupFunction<
      IntPtr Function(
        Pointer<Utf16>,
        Uint32,
        Uint32,
        Pointer<Void>,
        Uint32,
        Uint32,
        IntPtr,
      ),
      _CreateFile
    >('CreateFileW');
typedef _GetFinalPathNameByHandle = int Function(int, Pointer<Utf16>, int, int);
final _GetFinalPathNameByHandle _getFinalPathNameByHandle = _kernel32
    .lookupFunction<
      Uint32 Function(IntPtr, Pointer<Utf16>, Uint32, Uint32),
      _GetFinalPathNameByHandle
    >('GetFinalPathNameByHandleW');
final int Function(int) _closeHandle = _kernel32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
