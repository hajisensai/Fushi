import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:fushi_core/platform/posix_libc.dart';
import 'package:fushi_engine/utils/net/app_proxy.dart';

/// 把继承来的 `NO_PROXY` / `no_proxy` 从**进程环境**里移走，进程内的 native 网络库
/// （libmpv 里的 libcurl 与 FFmpeg）从此看不到它；没有这两个变量就什么都不做。
///
/// 为什么：这些库拿到 `http-proxy`（应用内中继）之后还会再按环境里的绕过规则筛一遍主机，
/// 没有选项能关。用户环境的 NO_PROXY 命中目标时它们绕开中继直连：自签互联主机的地址已经
/// 降成明文 http，直连就是对着 https 端口说明文，打不开；应用内的代理设置也跟着失效
/// （BUG-7037）。子进程没有这个问题，它们各自拿清过的环境（`appNativeProxyEnvironment`、
/// `ffmpegChildEnvironment`）。
///
/// 用户的绕过规则不丢：值改存到 [kInheritedNoProxyVariable]，由中继按
/// [appProxyEnvironment] 对每个目标执行。本 isolate 的 [Platform.environment] 是首次
/// 读取时的快照，先读一次再改，之后起的子进程仍拿到原来的变量。
void moveInheritedProxyBypassOutOfNativeReach() {
  final Map<String, String> snapshot = Platform.environment;
  final String bypass = inheritedNoProxy(snapshot) ?? '';
  if (bypass.isEmpty) return;
  _setNativeEnvironment(kInheritedNoProxyVariable, bypass);
  for (final String name in const <String>['NO_PROXY', 'no_proxy']) {
    _setNativeEnvironment(name, null);
  }
}

/// 写本进程的 native 环境；[value] 为 null 是删除。
void _setNativeEnvironment(String name, String? value) => using((Arena arena) {
  if (Platform.isWindows) {
    // libcurl 读 Win32 环境块，FFmpeg 读它那份 CRT 的副本：两处都要改。
    // `_wputenv` 改的是所属 CRT 的副本和环境块，随包的 DLL 两种 CRT 都有。
    final Pointer<Utf16> assignment = '$name=${value ?? ''}'.toNativeUtf16(
      allocator: arena,
    );
    for (final DynamicLibrary crt in <DynamicLibrary>[
      DynamicLibrary.open('ucrtbase.dll'),
      DynamicLibrary.open('msvcrt.dll'),
    ]) {
      crt.lookupFunction<
        Int32 Function(Pointer<Utf16>),
        int Function(Pointer<Utf16>)
      >('_wputenv')(assignment);
    }
    return;
  }
  final DynamicLibrary libc = posixLibc;
  final Pointer<Utf8> key = name.toNativeUtf8(allocator: arena);
  if (value == null) {
    libc.lookupFunction<
      Int32 Function(Pointer<Utf8>),
      int Function(Pointer<Utf8>)
    >('unsetenv')(key);
    return;
  }
  libc.lookupFunction<
    Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Int32),
    int Function(Pointer<Utf8>, Pointer<Utf8>, int)
  >('setenv')(key, value.toNativeUtf8(allocator: arena), 1);
});
