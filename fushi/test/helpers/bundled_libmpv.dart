// 「真 libmpv」用例的唯一入口：默认就用随包发给用户的那份 libmpv 与统一 FFmpeg，不需要环境
// 变量，也不需要先编 Windows Debug。
//
// 用例的平台门写成
// `skip: Platform.isWindows ? null : '随包 libmpv 只有 Windows 版能在测试进程里直接加载'`，
// 派发层据此把文件排到 Windows 节点（每个节点准备工作树时都会取回这份二进制）。Windows 上
// 拿不到 libmpv 一律是失败，不是跳过：2026-12-25 以前是跳过，六十来条用例在哪台机器上都没跑过。
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

import 'bundled_media_runtime.dart';

/// 测试用的 libmpv-2.dll：`FUSHI_TEST_LIBMPV`（验证还没入库的新构建时用）> 随包的那份。
String bundledLibmpvPath() =>
    _overrideOf('FUSHI_TEST_LIBMPV') ?? p.join(_runtime().path, 'libmpv-2.dll');

/// 生成素材用的 ffmpeg：`FUSHI_TEST_FFMPEG` > 随包的那份。
String bundledFfmpegPath() =>
    _overrideOf('FUSHI_TEST_FFMPEG') ?? p.join(_runtime().path, 'ffmpeg.exe');

/// 把 [bundledLibmpvPath] 装进 media_kit，并让产品代码的 FFmpeg 后端用 [bundledFfmpegPath]
/// （已经有显式覆盖时不动它）。
void ensureBundledLibmpv() {
  final String libmpv = bundledLibmpvPath();
  _preload(libmpv);
  MediaKit.ensureInitialized(libmpv: libmpv);
  if (ffmpegExplicitOverride() == null) {
    ffmpegPathOverride = bundledFfmpegPath();
  }
}

String? _overrideOf(String name) {
  final String? path = Platform.environment[name];
  if (path == null || path.isEmpty) return null;
  if (!File(path).existsSync()) throw StateError('$name=$path does not exist');
  return File(path).absolute.path;
}

Directory _runtime() =>
    bundledMediaRuntimeDirectory() ??
    (throw StateError(
      'the bundled libmpv is not here: python tool/vendored_binaries.py fetch',
    ));

// LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS.
const int _kSearchBesideLibrary = 0x00000100 | 0x00001000;

/// 先按「依赖在它自己的目录里找」把 libmpv 载入进程，之后按路径打开的都复用这一份。app 里依赖
/// DLL 在程序旁边，测试进程的程序目录是 Flutter SDK，默认搜索顺序找不到它们。
void _preload(String libmpv) {
  final DynamicLibrary kernel32 = DynamicLibrary.open('kernel32.dll');
  final int Function(Pointer<Utf16>, Pointer<Void>, int) loadLibraryEx =
      kernel32.lookupFunction<
        IntPtr Function(Pointer<Utf16>, Pointer<Void>, Uint32),
        int Function(Pointer<Utf16>, Pointer<Void>, int)
      >('LoadLibraryExW');
  // 只认反斜杠写法的绝对路径，否则推不出 DLL 自己的目录。
  final Pointer<Utf16> path = p.windows.normalize(libmpv).toNativeUtf16();
  try {
    if (loadLibraryEx(path, nullptr, _kSearchBesideLibrary) == 0) {
      throw StateError('LoadLibraryExW($libmpv) failed');
    }
  } finally {
    calloc.free(path);
  }
}
