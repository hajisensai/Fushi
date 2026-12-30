/// 整棵目录树的复制与搬移：「复制完就删唯一原件」的内容先落盘，只在这里实现一次。
///
/// 自己写递归 `File.copy` 再删源（或由调用方整目录删）会在断电时两边都残缺（BUG-6404），
/// 守卫 `copy_flush_before_delete_guard_test.dart` 不许再出现。选哪个：
///
/// - [moveDirectoryMerging]：搬目录。同卷一次改名，不逐文件等盘；改不了名才复制。
/// - [copyTreeToDisk]：目标是这次新建的，拷完之前没人会把它当成品（自己带未完成标记，
///   或在暂存目录里）。
/// - [copyTreeMerging]：目标里已有内容、或随时可能有人读，正式名任何时刻都得是完整文件。
library;

import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import '../src/utils/flush_file.dart';
import 'long_path_tree.dart';

/// 复制中的临时文件后缀：先写它再原子改名成正式名，中断留下的半截文件不会冒充
/// 成品（下次合并时被同名覆盖）。
const String kDirectoryCopyPartSuffix = '.fushi-part';

/// 整树复制时遇到符号链接怎么办。
enum TreeLinks {
  /// 不带过去。
  skip,

  /// 当成它指着的文件 / 目录复制。
  follow,

  /// 照原样建一个指向同一处的链接。
  copy,
}

/// 把 [source] 整棵树复制到 [destination]（不删源）。返回之后每个文件的内容都已在盘上，
/// 调用方可以删源；任何一步失败都抛 [FileSystemException]，源没有动过。
///
/// 直接写正式名：没走完的 [destination] 不是成品，由调用方认出并清掉。[skip] 为真的文件
/// 不带（参数是源路径）；[keepModified] 把修改时间也带过去。
/// [flushFile] 只给测试换掉落盘。
Future<void> copyTreeToDisk(
  Directory source,
  Directory destination, {
  TreeLinks links = TreeLinks.skip,
  bool Function(String path)? skip,
  bool keepModified = false,
  Future<void> Function(String path) flushFile = flushFileToDisk,
}) async {
  final FileFlushBatch flushes = FileFlushBatch(flush: flushFile);
  final _CaseTwins twins = _CaseTwins();
  final Set<String> directories = await _walk(
    source,
    destination,
    links: links,
    onFile: (File file, String target) async {
      if (skip != null && skip(file.path)) return;
      twins.check(target);
      final File copied = await file.copy(target);
      if (keepModified) await copied.setLastModified(await file.lastModified());
      await flushes.add(target, await copied.length());
    },
  );
  await flushes.drain();
  await syncDirectoriesToDisk(directories);
}

/// [copyTreeToDisk] 的同步版，只给不能让出的启动期搬迁用：逐个等盘，会阻塞 isolate。
/// 符号链接不带。
void copyTreeToDiskSync(Directory source, Directory destination) {
  final _CaseTwins twins = _CaseTwins();
  final Set<String> directories = <String>{
    destination.parent.path,
    destination.path,
  };
  destination.createSync(recursive: true);
  for (final FileSystemEntity entity in listTreeSync(source.path)) {
    final String target = p.join(
      destination.path,
      p.relative(entity.path, from: source.path),
    );
    if (entity is Directory) {
      directories.add(target);
      Directory(target).createSync(recursive: true);
    } else if (entity is File) {
      if (directories.add(p.dirname(target))) {
        Directory(p.dirname(target)).createSync(recursive: true);
      }
      twins.check(target);
      entity.copySync(target);
      flushFileToDiskSync(target);
    }
  }
  syncDirectoriesToDiskSync(directories);
}

/// 把 [source] 整棵树**合并**进 [destination]（不删源，符号链接不带）。
///
/// - 目标里已有的同名文件被覆盖（上一次中断留下的可能是半截）；
/// - 每个文件先写 `<名>.fushi-part`、按批落盘后再改名，任何时刻（含断电之后）目标里的
///   正式名都是完整文件；
/// - 目标里多出来的文件原样保留（合并语义：中断后重来不丢已搬好的部分）；
/// - [skip] 为真的文件不带（参数是源文件与它的目标路径）：按内容寻址的目录据它跳过已有的。
///
/// 返回之后内容都已在盘上，调用方可以删源。失败直接抛 [FileSystemException]（调用方报原因
/// 给用户，不静默）。
Future<void> copyTreeMerging(
  Directory source,
  Directory destination, {
  bool Function(File file, String target)? skip,
  @visibleForTesting
  Future<void> Function(String path) flushFile = flushFileToDisk,
}) async {
  /// 已写出、还没改名就位的暂存件（正式名）。
  final Set<String> staged = <String>{};
  final FileFlushBatch flushes = FileFlushBatch(
    flush: flushFile,
    onFlushed: (List<String> parts) async {
      for (final String part in parts) {
        final String target = part.substring(
          0,
          part.length - kDirectoryCopyPartSuffix.length,
        );
        if (await File(target).exists()) await File(target).delete();
        await File(part).rename(target);
        staged.remove(target);
      }
    },
  );
  final _CaseTwins twins = _CaseTwins();
  final Set<String> directories;
  try {
    directories = await _walk(
      source,
      destination,
      links: TreeLinks.skip,
      onFile: (File file, String target) async {
        if (target.endsWith(kDirectoryCopyPartSuffix)) return;
        // 只差大小写的前一个先就位：两个暂存件在不分大小写的盘上是同一个文件，前一个就位
        // 之后才分得清目标盘放不放得下两个。
        if (twins.has(target)) await flushes.drain();
        if (skip != null && skip(file, target)) return;
        twins.check(target);
        staged.add(target);
        final File part = File('$target$kDirectoryCopyPartSuffix');
        await file.copy(part.path);
        await flushes.add(part.path, await part.length());
      },
    );
    await flushes.drain();
  } on Object {
    for (final String target in staged) {
      final File part = File('$target$kDirectoryCopyPartSuffix');
      try {
        if (await part.exists()) await part.delete();
      } on FileSystemException {
        // 清不掉的暂存件下次合并会被覆盖。
      }
    }
    rethrow;
  }
  await syncDirectoriesToDisk(directories);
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

/// 走一遍 [source]：目录在 [destination] 下建好，文件交给 [onFile]。返回目录项有变化、
/// 需要落盘的目录。
Future<Set<String>> _walk(
  Directory source,
  Directory destination, {
  required TreeLinks links,
  required Future<void> Function(File file, String target) onFile,
}) async {
  final Set<String> directories = <String>{
    destination.parent.path,
    destination.path,
  };
  await destination.create(recursive: true);
  await for (final FileSystemEntity entity in listTree(
    source.path,
    followLinks: links == TreeLinks.follow,
  )) {
    final String target = p.join(
      destination.path,
      p.relative(entity.path, from: source.path),
    );
    if (entity is Directory) {
      directories.add(target);
      await Directory(target).create(recursive: true);
      continue;
    }
    if (directories.add(p.dirname(target))) {
      await Directory(p.dirname(target)).create(recursive: true);
    }
    if (entity is File) {
      await onFile(entity, target);
    } else if (entity is Link && links == TreeLinks.copy) {
      await Link(target).create(await entity.target());
    }
  }
  return directories;
}

/// 源盘区分大小写、目标盘不区分时，`A.png` 与 `a.png` 在目标上是同一个文件：后一个会盖掉
/// 前一个，随后删源就丢了一份。认出来并抛错，不静默少一份。
class _CaseTwins {
  final Map<String, String> _written = <String, String>{};

  bool has(String target) => _written.containsKey(target.toLowerCase());

  /// 写 [target] 之前调；此前只差大小写的那个必须已经以正式名在盘上。
  void check(String target) {
    final String key = target.toLowerCase();
    final String? twin = _written[key];
    _written[key] = target;
    if (twin == null || !File(target).existsSync()) return;
    if (FileSystemEntity.identicalSync(twin, target)) {
      throw FileSystemException(
        'Two source files differ only in letter case and the destination '
        'cannot hold both',
        target,
      );
    }
  }
}
