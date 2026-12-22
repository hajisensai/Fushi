import 'dart:io';

import 'package:collection/collection.dart' show ListEquality;
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show replaceFileAtomically;
import 'package:path/path.dart' as p;

/// 副本目录里的更新暂存子目录：`new/` 放写好待换上的文件，`old/` 放被换下的旧文件。
///
/// 放在副本目录**里面**：与目标同卷（rename 才是原子的），也不在用户目录里多出一个
/// 兄弟目录。它同时是「上一次更新没做完」的标记（[browserExtensionCopyInterrupted]）。
/// 名字不能以 `_` 开头：Chromium 把下划线开头的名字留给自己，会拒载整个扩展。
const String kBrowserExtensionStagingDirName = '.fushi-update';

/// [dest] 上一次更新中途断了（进程被杀，或失败后没能回滚）：目录里新旧文件混着，
/// 它自报的指纹不可信，必须重装。
bool browserExtensionCopyInterrupted(Directory dest) =>
    Directory(p.join(dest.path, kBrowserExtensionStagingDirName)).existsSync();

/// 换到一半失败、旧文件又没能放回去。[cause] 是换文件失败的原因。
class BrowserExtensionCopyRollbackException implements Exception {
  const BrowserExtensionCopyRollbackException(this.cause, this.rollbackError);

  final Object cause;
  final Object rollbackError;

  @override
  String toString() =>
      'BrowserExtensionCopyRollbackException: $cause; rollback: $rollbackError';
}

/// 把 [dest] 更新成恰好等于 [files]（`/` 分隔的相对路径 → 字节），要么全部换成新的，
/// 要么保持原样。
///
/// 浏览器按绝对路径记住「加载已解压的扩展程序」的目录，而且随时可能开着里面的文件，
/// 所以既不能换路径，也不能整目录改名（Windows 上目录里有打开的句柄时改名会失败）。做法：
/// 1. 有变化的文件全部先写进暂存子目录，被换下的旧文件也先备份进去——磁盘满、权限
///    不足之类的失败都发生在这一步，正式文件一个没动；
/// 2. 逐个原子替换，再删掉 [files] 里没有的旧文件；
/// 3. **最后**才换 [commitFile]（带内容指纹的 `fushi-defaults.js`）：磁盘上能读到新指纹，
///    就说明其它文件都已就位。
///
/// 第 2、3 步任何一次失败都用备份还原后抛出原错误。还原也失败时抛
/// [BrowserExtensionCopyRollbackException] 并留下暂存子目录作标记。
Future<void> replaceBrowserExtensionCopy(
  Directory dest,
  Map<String, List<int>> files, {
  required String commitFile,
}) async {
  assert(files.containsKey(commitFile));
  final bool fresh = !dest.existsSync();
  final bool wasInterrupted = browserExtensionCopyInterrupted(dest);
  final Directory staging = Directory(
    p.join(dest.path, kBrowserExtensionStagingDirName),
  );
  final List<String> applied = <String>[];

  File at(String base, String rel) =>
      File(p.join(base, p.joinAll(p.posix.split(rel))));
  File target(String rel) => at(dest.path, rel);
  File staged(String rel) => at(p.join(staging.path, 'new'), rel);
  File backup(String rel) => at(p.join(staging.path, 'old'), rel);

  Future<void> swapIn(String rel) async {
    await target(rel).parent.create(recursive: true);
    await replaceFileAtomically(staged(rel), target(rel));
    applied.add(rel);
  }

  Future<void> rollBack() async {
    for (final String rel in applied.reversed) {
      if (backup(rel).existsSync()) {
        await target(rel).parent.create(recursive: true);
        await replaceFileAtomically(backup(rel), target(rel));
      } else {
        await target(rel).delete();
      }
    }
  }

  try {
    await staging.create(recursive: true);
    // 只清内容、不删目录本身：上次留下的「没做完」标记在这次做完之前不能消失。
    await for (final FileSystemEntity leftover in staging.list()) {
      await leftover.delete(recursive: true);
    }

    const ListEquality<int> sameBytes = ListEquality<int>();
    final List<String> changed = <String>[];
    for (final MapEntry<String, List<int>> entry in files.entries) {
      final File current = target(entry.key);
      final bool exists = current.existsSync();
      if (exists &&
          sameBytes.equals(await current.readAsBytes(), entry.value)) {
        continue;
      }
      final File next = staged(entry.key);
      await next.parent.create(recursive: true);
      await next.writeAsBytes(entry.value, flush: true);
      if (exists) await _copyTo(current, backup(entry.key));
      changed.add(entry.key);
    }
    final List<String> obsolete = await _obsoleteFiles(dest, files.keys);
    for (final String rel in obsolete) {
      await _copyTo(target(rel), backup(rel));
    }

    for (final String rel in changed) {
      if (rel != commitFile) await swapIn(rel);
    }
    for (final String rel in obsolete) {
      await target(rel).delete();
      applied.add(rel);
    }
    await _deleteEmptyDirectories(dest);
    if (changed.contains(commitFile)) await swapIn(commitFile);
  } on Object catch (error, stack) {
    try {
      await rollBack();
      if (fresh) {
        if (dest.existsSync()) await dest.delete(recursive: true);
      } else if (!wasInterrupted && staging.existsSync()) {
        await staging.delete(recursive: true);
      }
    } on Object catch (rollbackError) {
      Error.throwWithStackTrace(
        BrowserExtensionCopyRollbackException(error, rollbackError),
        stack,
      );
    }
    rethrow;
  }
  await staging.delete(recursive: true);
}

Future<void> _copyTo(File source, File destination) async {
  await destination.parent.create(recursive: true);
  await source.copy(destination.path);
}

/// [dest] 里不属于 [wanted] 的文件（不含暂存子目录）。Windows / macOS 默认不分大小写，
/// 只差大小写的两个名字是同一个文件，不能当成多余的删掉。
Future<List<String>> _obsoleteFiles(
  Directory dest,
  Iterable<String> wanted,
) async {
  String key(String rel) =>
      Platform.isWindows || Platform.isMacOS ? rel.toLowerCase() : rel;
  final Set<String> keep = wanted.map(key).toSet();
  final List<String> obsolete = <String>[];
  await for (final FileSystemEntity entity in dest.list(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is Directory) continue;
    final List<String> parts = p.split(
      p.relative(entity.path, from: dest.path),
    );
    if (parts.first == kBrowserExtensionStagingDirName) continue;
    final String rel = p.posix.joinAll(parts);
    if (!keep.contains(key(rel))) obsolete.add(rel);
  }
  return obsolete;
}

/// 删掉 [dest] 下的空目录（由深到浅；不含暂存子目录与 [dest] 自己）。
Future<void> _deleteEmptyDirectories(Directory dest) async {
  final List<Directory> directories = <Directory>[
    await for (final FileSystemEntity entity in dest.list(
      recursive: true,
      followLinks: false,
    ))
      if (entity is Directory &&
          p.split(p.relative(entity.path, from: dest.path)).first !=
              kBrowserExtensionStagingDirName)
        entity,
  ]..sort((Directory a, Directory b) => b.path.length - a.path.length);
  for (final Directory directory in directories) {
    if (await directory.list().isEmpty) await directory.delete();
  }
}
