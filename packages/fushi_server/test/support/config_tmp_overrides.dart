import 'dart:convert';
import 'dart:io';

/// 临时文件在哪一步失败。
enum ConfigTmpFailure { create, write, rename }

/// 让 `*.tmp-<pid>` 在指定的一步失败，并记下写内容那一刻的权限位。
base class ConfigTmpOverrides extends IOOverrides {
  ConfigTmpOverrides([this.fail]);

  final ConfigTmpFailure? fail;
  final List<int> modesWhenWriting = <int>[];

  @override
  File createFile(String path) => path.endsWith('.tmp-$pid')
      ? _Tmp(super.createFile(path), this)
      : super.createFile(path);
}

class _Tmp implements File {
  _Tmp(this._real, this._o);

  final File _real;
  final ConfigTmpOverrides _o;

  void _at(ConfigTmpFailure step) {
    if (_o.fail == step) throw FileSystemException('injected', path);
  }

  @override
  String get path => _real.path;

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    _at(ConfigTmpFailure.create);
    await _real.create(recursive: recursive, exclusive: exclusive);
    return this;
  }

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    _o.modesWhenWriting.add(_real.statSync().mode & 0x1ff);
    _at(ConfigTmpFailure.write);
    await _real.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
    return this;
  }

  @override
  Future<File> rename(String newPath) async {
    _at(ConfigTmpFailure.rename);
    return _real.rename(newPath);
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _real.delete(recursive: recursive);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
