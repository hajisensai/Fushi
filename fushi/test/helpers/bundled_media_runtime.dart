// 随包播放器运行时（libmpv、统一 FFmpeg 与它们共用的 DLL）解包到本地：发给用户的就是这一份。
// 二进制不入库，登记在 tool/vendored_binaries.json，`tool/bootstrap.ps1` / 分布式节点的
// worker_prepare.sh / CI 都会取回到原路径。
import 'dart:io';

import 'package:crypto/crypto.dart' show md5;
import 'package:path/path.dart' as p;

const String _kCompleteMarker = '.complete';

Directory? _extracted;

/// 解好的运行时目录：Windows 是 vendored libmpv 7z（libmpv-2.dll、ffmpeg.exe、ffprobe.exe、
/// `fbd*.dll` 同在一层），macOS 是 ffmpeg-unified-macos.tar.gz（`Frameworks` + `MacOS`）。
///
/// 没有随包产物的平台、或包还没取回时返回 null；包在却解不开时抛错——那是坏环境，不能当成
/// 「没有」让用例静默跳过。
///
/// 按内容哈希缓存在 `.dart_tool/bundled-media-runtime/<hash>/`，只解一次。并发的测试进程在
/// 文件锁上排队；解完才写标记，所以看到标记就是完整的一份（不靠「解到临时目录再改名」：
/// Windows 上杀软正开着刚解出来的文件时，目录改不了名）。
Directory? bundledMediaRuntimeDirectory() => _extracted ??= _extract();

Directory? _extract() {
  final ({String path, String hash})? archive = _archive();
  if (archive == null) return null;
  final Directory dir = Directory(
    p.absolute('.dart_tool', 'bundled-media-runtime', archive.hash),
  );
  final File complete = File(p.join(dir.path, _kCompleteMarker));
  if (complete.existsSync()) return dir;
  dir.parent.createSync(recursive: true);
  final RandomAccessFile lock = File(
    '${dir.path}.lock',
  ).openSync(mode: FileMode.append);
  try {
    lock.lockSync(FileLock.blockingExclusive);
    if (complete.existsSync()) return dir;
    dir.createSync();
    final ProcessResult r = Process.runSync(_tar(), <String>[
      '-xf',
      archive.path,
      '-C',
      dir.path,
    ]);
    if (r.exitCode != 0) {
      throw StateError('cannot extract ${archive.path}: ${r.stderr}');
    }
    complete.writeAsStringSync('');
    return dir;
  } finally {
    lock.closeSync();
  }
}

/// Windows 要用系统自带的 bsdtar（能读 7z）：Git Bash 里 PATH 上先找到的是 GNU tar，读不了。
String _tar() => Platform.isWindows
    ? p.join(Platform.environment['SystemRoot']!, 'System32', 'tar.exe')
    : 'tar';

({String path, String hash})? _archive() {
  // fushi/ 是测试 CWD。
  final String libs = p.normalize(p.absolute('..', 'third_party'));
  if (Platform.isWindows) {
    // 用哪一份、它的哈希，都以打包用的 CMakeLists 为准。
    final String cmake = File(
      p.join(libs, 'media_kit_libs_windows_video', 'windows', 'CMakeLists.txt'),
    ).readAsStringSync();
    String pinned(String name) =>
        RegExp('set\\($name "([^"]+)"\\)').firstMatch(cmake)!.group(1)!;
    final String path = p.join(
      libs,
      'media_kit_libs_windows_video',
      'vendored',
      pinned('LIBMPV'),
    );
    return File(path).existsSync()
        ? (path: path, hash: pinned('LIBMPV_MD5'))
        : null;
  }
  if (Platform.isMacOS) {
    final File file = File(
      p.join(
        libs,
        'media_kit_libs_macos_video',
        'native',
        'ffmpeg-unified-macos.tar.gz',
      ),
    );
    return file.existsSync()
        ? (
            path: file.path,
            hash: md5.convert(file.readAsBytesSync()).toString(),
          )
        : null;
  }
  return null;
}
