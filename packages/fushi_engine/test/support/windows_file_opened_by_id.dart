import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

typedef _CreateFileNative =
    IntPtr Function(
      Pointer<Utf16>,
      Uint32,
      Uint32,
      Pointer<Void>,
      Uint32,
      Uint32,
      IntPtr,
    );
typedef _CreateFileDart =
    int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int);
typedef _FileInformationNative = Int32 Function(IntPtr, Pointer<Uint8>);
typedef _FileInformationDart = int Function(int, Pointer<Uint8>);
typedef _OpenByIdNative =
    IntPtr Function(
      IntPtr,
      Pointer<Uint8>,
      Uint32,
      Uint32,
      Pointer<Void>,
      Uint32,
    );
typedef _OpenByIdDart =
    int Function(int, Pointer<Uint8>, int, int, Pointer<Void>, int);
typedef _ReadFileNative =
    Int32 Function(
      IntPtr,
      Pointer<Uint8>,
      Uint32,
      Pointer<Uint32>,
      Pointer<Void>,
    );
typedef _ReadFileDart =
    int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>);

const int _kGenericRead = 0x80000000;
const int _kShareAll = 0x7;
const int _kOpenExisting = 3;

final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');
final int Function(int) _closeHandle = _kernel32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');

/// 只在 Windows 上用：以**文件 ID**（`OpenFileById`）打开一个文件读，共享读 / 写 /
/// 删除。杀软的内核驱动扫描刚写完的文件时留着的就是这种句柄（BUG-6407）。
final class FileOpenedById {
  FileOpenedById(String path) : _handle = _open(path);

  final int _handle;

  /// 从当前位置读出至多 4096 字节，按 UTF-8 解码。
  String readAsString() => using((Arena arena) {
    const int capacity = 4096;
    final Pointer<Uint8> buffer = arena<Uint8>(capacity);
    final Pointer<Uint32> read = arena<Uint32>();
    final int ok = _kernel32.lookupFunction<_ReadFileNative, _ReadFileDart>(
      'ReadFile',
    )(_handle, buffer, capacity, read, nullptr);
    if (ok == 0) throw const FileSystemException('ReadFile failed');
    return utf8.decode(buffer.asTypedListOutOfLine(read.value));
  });

  void close() => _closeHandle(_handle);

  static int _open(String path) => using((Arena arena) {
    final int byName =
        _kernel32.lookupFunction<_CreateFileNative, _CreateFileDart>(
          'CreateFileW',
        )(
          path.toNativeUtf16(allocator: arena),
          _kGenericRead,
          _kShareAll,
          nullptr,
          _kOpenExisting,
          0,
          0,
        );
    if (byName == -1) throw FileSystemException('CreateFileW failed', path);
    try {
      // BY_HANDLE_FILE_INFORMATION（52 字节）：nFileIndexHigh / Low 在偏移 44 / 48。
      final Pointer<Uint8> info = arena<Uint8>(52);
      if (_kernel32
              .lookupFunction<_FileInformationNative, _FileInformationDart>(
                'GetFileInformationByHandle',
              )(byName, info) ==
          0) {
        throw FileSystemException('GetFileInformationByHandle failed', path);
      }
      final Pointer<Uint32> words = info.cast<Uint32>();
      // FILE_ID_DESCRIPTOR（24 字节）：{ DWORD dwSize; FILE_ID_TYPE Type = 0;
      // LARGE_INTEGER FileId; ... }。
      final Pointer<Uint8> descriptor = arena<Uint8>(24);
      descriptor.cast<Uint32>().value = 24;
      descriptor.cast<Uint32>()[2] = words[12];
      descriptor.cast<Uint32>()[3] = words[11];
      final int byId = _kernel32.lookupFunction<_OpenByIdNative, _OpenByIdDart>(
        'OpenFileById',
      )(byName, descriptor, _kGenericRead, _kShareAll, nullptr, 0);
      if (byId == -1) throw FileSystemException('OpenFileById failed', path);
      return byId;
    } finally {
      _closeHandle(byName);
    }
  });
}
