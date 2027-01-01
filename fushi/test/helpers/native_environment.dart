import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// 像登录环境那样把变量放进本进程的 native 环境（Windows：环境块 + 两份 CRT 副本）。
void exportNative(String name, String value) => using((Arena arena) {
  if (!Platform.isWindows) {
    DynamicLibrary.process().lookupFunction<
      Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Int32),
      int Function(Pointer<Utf8>, Pointer<Utf8>, int)
    >('setenv')(
      name.toNativeUtf8(allocator: arena),
      value.toNativeUtf8(allocator: arena),
      1,
    );
    return;
  }
  for (final String crt in const <String>['ucrtbase.dll', 'msvcrt.dll']) {
    DynamicLibrary.open(crt).lookupFunction<
      Int32 Function(Pointer<Utf16>),
      int Function(Pointer<Utf16>)
    >('_wputenv')('$name=$value'.toNativeUtf16(allocator: arena));
  }
});
