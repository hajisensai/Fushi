import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 让名字以 [prefix] 开头的文件在 macOS / Linux 上也守 Windows 的规矩：还有没关的句柄时
/// 不许改名（Dart 在 Windows 上打开文件不带 `FILE_SHARE_DELETE`）。
///
/// 传 `isWindows: true` 的用例在别的系统上跑的仍是 POSIX 文件系统，开着的文件照样改得了名，
/// 只在 Windows 上才红的写法在这里是绿的。在 `main` / `group` 里调一次；Windows 上不装，
/// 用真的文件系统。
void useWindowsOpenFileSemantics({required String prefix}) {
  if (Platform.isWindows) return;
  setUp(() => IOOverrides.global = _WindowsOpenFiles(prefix));
  tearDown(() => IOOverrides.global = null);
}

final class _WindowsOpenFiles extends IOOverrides {
  _WindowsOpenFiles(this.prefix);

  final String prefix;
  final Map<String, List<RandomAccessFile>> _handles =
      <String, List<RandomAccessFile>>{};

  @override
  File createFile(String path) {
    final File real = super.createFile(path);
    return real.uri.pathSegments.last.startsWith(prefix)
        ? _WindowsFile(real, this)
        : real;
  }

  RandomAccessFile _track(String path, RandomAccessFile handle) {
    (_handles[path] ??= <RandomAccessFile>[]).add(handle);
    return handle;
  }

  bool _isOpen(String path) =>
      _handles[path]?.any((RandomAccessFile handle) {
        try {
          handle.positionSync();
          return true;
        } on FileSystemException {
          return false; // 已关闭的句柄一用就抛。
        }
      }) ??
      false;
}

/// 只接了会话标记用到的操作；用到别的会抛 [NoSuchMethodError]，照样转发补上即可。
class _WindowsFile implements File {
  _WindowsFile(this._real, this._files);

  final File _real;
  final _WindowsOpenFiles _files;

  @override
  String get path => _real.path;

  @override
  bool existsSync() => _real.existsSync();

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) =>
      _files._track(path, _real.openSync(mode: mode));

  @override
  String readAsStringSync({Encoding encoding = utf8}) =>
      _real.readAsStringSync(encoding: encoding);

  @override
  File renameSync(String newPath) {
    if (_files._isOpen(path)) {
      throw FileSystemException(
        "Cannot rename file to '$newPath'",
        path,
        const OSError(
          'The process cannot access the file because it is being used by '
          'another process.',
          32, // ERROR_SHARING_VIOLATION
        ),
      );
    }
    return _real.renameSync(newPath);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
