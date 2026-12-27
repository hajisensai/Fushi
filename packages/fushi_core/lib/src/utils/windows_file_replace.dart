import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:fushi_core/src/utils/local_file_deletion.dart';

typedef _ReplaceFileNative =
    Int32 Function(
      Pointer<Utf16> replaced,
      Pointer<Utf16> replacement,
      Pointer<Utf16> backup,
      Uint32 flags,
      Pointer<Void> exclude,
      Pointer<Void> reserved,
    );
typedef _ReplaceFile =
    int Function(
      Pointer<Utf16>,
      Pointer<Utf16>,
      Pointer<Utf16>,
      int,
      Pointer<Void>,
      Pointer<Void>,
    );

final _ReplaceFile _replaceFile = DynamicLibrary.open(
  'kernel32.dll',
).lookupFunction<_ReplaceFileNative, _ReplaceFile>('ReplaceFileW');

/// 只在 Windows 上调用：用 [replacement] 原子替换已存在的 [target]，保留 [target] 的 ACL 与属性
/// （改名覆盖会换成目录继承来的 ACL）。没换成返回 false，两个文件都还在原处。
bool replaceWindowsFile(String target, String replacement) => using(
  (Arena arena) =>
      _replaceFile(
        windowsLiteralPath(target).toNativeUtf16(allocator: arena),
        windowsLiteralPath(replacement).toNativeUtf16(allocator: arena),
        nullptr,
        0,
        nullptr,
        nullptr,
      ) !=
      0,
);
