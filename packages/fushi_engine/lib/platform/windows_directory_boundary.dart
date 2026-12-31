/// 展开链接后的真实目录边界，含 Windows 虚拟盘（BUG-6951）。
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:path/path.dart' as p;

/// Windows `ERROR_UNRECOGNIZED_VOLUME`。
const int _errorUnrecognizedVolume = 1005;

/// [directory] 展开链接后是否仍是 [root] 或在它之内。两者都必须存在。
///
/// 写入与清理来源目录的唯一边界判据：两边各写一份，就会出现写得进去却清不掉的盘。
/// 解析不了时抛 [FileSystemException]，调用方不得放行。
Future<bool> isRealDirectoryWithinRoot(
  Directory root,
  Directory directory,
) async {
  try {
    final String realRoot = await root.resolveSymbolicLinks();
    final String realDirectory = directory.path == root.path
        ? realRoot
        : await directory.resolveSymbolicLinks();
    return p.equals(realRoot, realDirectory) ||
        p.isWithin(realRoot, realDirectory);
  } on FileSystemException catch (error) {
    // 部分 WinFsp 卷没有 Dart 要求的 DOS 卷名。任一端遇到时，两端都改用含设备名的
    // 最终路径。
    if (!Platform.isWindows ||
        error.osError?.errorCode != _errorUnrecognizedVolume) {
      rethrow;
    }
    return _windowsDirectoryWithinRoot(root.path, directory.path);
  }
}

/// [a] 与 [b] 展开链接后是否同一个目录（互相包含），口径同 [isRealDirectoryWithinRoot]。
Future<bool> isSameRealDirectory(Directory a, Directory b) async =>
    await isRealDirectoryWithinRoot(a, b) &&
    await isRealDirectoryWithinRoot(b, a);

/// 部分驱动未向 Mount Manager 注册盘符，无法把最终路径转回 DOS 路径。
/// 对根和父目录都跟随重解析点取 NT 设备路径，保留卷身份，不能用去掉卷名的
/// 相对路径，也不能把 NT 路径交给会补上当前盘符的 path.absolute。
Future<bool> _windowsDirectoryWithinRoot(String root, String directory) =>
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
