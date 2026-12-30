import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fushi_core/fushi_core.dart'
    show flushFileToDisk, syncDirectoriesToDisk;
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:path/path.dart' as p;

/// 复制中的临时文件后缀：先写它再原子改名成正式名，中断留下的半截文件不会冒充
/// 成品（下次合并时被同名覆盖）。
const String kDirectoryCopyPartSuffix = '.fushi-part';

/// 把 [source] 整棵树**合并**进 [destination]（不删源）。
///
/// - 目标里已有的同名文件被覆盖（上一次中断留下的可能是半截）；
/// - 每个文件先写 `<名>.fushi-part`、按批落盘后再改名，任何时刻（含断电之后）目标里的
///   正式名都是完整文件；
/// - 目标里多出来的文件原样保留（合并语义：中断后重来不丢已搬好的部分）。
///
/// 返回之后内容都已在盘上，调用方可以删源。失败直接抛 [FileSystemException]（调用方报原因
/// 给用户，不静默）。
Future<void> copyTreeMerging(
  Directory source,
  Directory destination, {
  @visibleForTesting
  Future<void> Function(String path) flushFile = flushFileToDisk,
}) async {
  final _StagedFiles staged = _StagedFiles(flushFile);
  final Set<String> directories = <String>{destination.parent.path};
  try {
    await _stageTree(source, destination, staged, directories);
    await staged.land();
  } on Object {
    await staged.discard();
    rethrow;
  }
  await syncDirectoriesToDisk(directories);
}

Future<void> _stageTree(
  Directory source,
  Directory destination,
  _StagedFiles staged,
  Set<String> directories,
) async {
  await destination.create(recursive: true);
  directories.add(destination.path);
  await for (final FileSystemEntity entity in source.list(followLinks: false)) {
    final String name = p.basename(entity.path);
    final String targetPath = p.join(destination.path, name);
    if (entity is Directory) {
      await _stageTree(entity, Directory(targetPath), staged, directories);
    } else if (entity is File) {
      if (name.endsWith(kDirectoryCopyPartSuffix)) continue;
      await staged.copy(entity, targetPath);
    }
  }
}

/// 已复制成 `.fushi-part`、还没改名就位的文件：攒一批一起落盘，再逐个改名。
class _StagedFiles {
  _StagedFiles(this._flush);

  static const int _maxFiles = 64;
  static const int _maxBytes = 256 * 1024 * 1024;

  final Future<void> Function(String path) _flush;
  final List<String> _targets = <String>[];
  int _bytes = 0;

  Future<void> copy(File source, String target) async {
    final File part = File('$target$kDirectoryCopyPartSuffix');
    _targets.add(target);
    await source.copy(part.path);
    _bytes += await part.length();
    if (_targets.length >= _maxFiles || _bytes >= _maxBytes) await land();
  }

  Future<void> land() async {
    await Future.wait<void>(<Future<void>>[
      for (final String path in _targets)
        _flush('$path$kDirectoryCopyPartSuffix'),
    ]);
    for (final String path in _targets) {
      final File target = File(path);
      if (await target.exists()) await target.delete();
      await File('$path$kDirectoryCopyPartSuffix').rename(path);
    }
    _targets.clear();
    _bytes = 0;
  }

  /// 失败后清掉还没就位的暂存件；清不掉的下次合并会被覆盖。
  Future<void> discard() async {
    for (final String path in _targets) {
      final File part = File('$path$kDirectoryCopyPartSuffix');
      try {
        if (await part.exists()) await part.delete();
      } on FileSystemException {
        // 见上。
      }
    }
  }
}

/// 目录搬家：目标不存在时先试 `rename`（同卷 O(1)），跨卷（`rename` 抛
/// [FileSystemException]）或目标已有内容（半次搬家中断过）时退回
/// [copyTreeMerging] + 删源。
Future<void> moveDirectoryMerging(
  Directory source,
  Directory destination, {
  @visibleForTesting
  Future<void> Function(String path) flushFile = flushFileToDisk,
}) async {
  await destination.parent.create(recursive: true);
  if (!await destination.exists()) {
    try {
      await source.rename(destination.path);
      return;
    } on FileSystemException {
      // 跨卷：走复制。
    }
  }
  await copyTreeMerging(source, destination, flushFile: flushFile);
  await source.delete(recursive: true);
}

/// [directory] 是否存在且至少含一个文件（空目录树不算「有内容」）。
Future<bool> directoryHasFiles(Directory directory) async {
  if (!await directory.exists()) return false;
  await for (final FileSystemEntity entity in listTree(directory.path)) {
    if (entity is File) return true;
  }
  return false;
}
