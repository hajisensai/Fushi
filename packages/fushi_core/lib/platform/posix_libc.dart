/// POSIX 系统的 libc：各处直接调系统函数都从这里取，不各自挑库。
library;

import 'dart:ffi';
import 'dart:io';

/// Android 上进程符号表里不保证有 libc，按名字开；其它平台 libc 已在进程里。
/// Windows 上不要用。
final DynamicLibrary posixLibc = Platform.isAndroid
    ? DynamicLibrary.open('libc.so')
    : DynamicLibrary.process();
