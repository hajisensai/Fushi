import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 记下 [root] 下每次写文件之前它在盘上的权限位（不在 = null）。
base class PreWriteModeSpy extends IOOverrides {
  PreWriteModeSpy(this.root);

  final Directory root;
  final List<int?> modesBeforeWrite = <int?>[];

  @override
  File createFile(String path) => p.isWithin(root.path, path)
      ? _SpyFile(super.createFile(path), this)
      : super.createFile(path);
}

class _SpyFile implements File {
  _SpyFile(this._real, this._spy);

  final File _real;
  final PreWriteModeSpy _spy;

  @override
  String get path => _real.path;

  @override
  Directory get parent => _real.parent;

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) =>
      _real.create(recursive: recursive, exclusive: exclusive);

  @override
  Future<File> rename(String newPath) => _real.rename(newPath);

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) {
    final FileStat st = _real.statSync();
    _spy.modesBeforeWrite.add(
      st.type == FileSystemEntityType.notFound ? null : st.mode & 0x1ff,
    );
    return _real.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
