import 'dart:async';
import 'dart:io';

/// 仅模拟 dart:io 解析卷名失败，句柄解析、文件类型和读写仍走真实文件系统。
class _UnresolvableDirectory implements Directory {
  _UnresolvableDirectory(this.path, this.code);

  @override
  final String path;
  final int code;

  @override
  Future<bool> exists() async => true;

  @override
  Future<String> resolveSymbolicLinks() async => throw FileSystemException(
    'Cannot resolve symbolic links',
    path,
    OSError('test', code),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 在 [body] 里让 [directory] 的 `resolveSymbolicLinks()` 报系统错误 [code]
/// （BUG-6951：部分 WinFsp 卷报 1005），其他目录不受影响。
Future<T> withDirectoryResolutionError<T>(
  String directory,
  int code,
  Future<T> Function() body,
) {
  final Zone outer = Zone.current;
  return IOOverrides.runZoned(
    body,
    createDirectory: (String path) => path == directory
        ? _UnresolvableDirectory(path, code)
        : outer.run(() => Directory(path)),
  );
}
