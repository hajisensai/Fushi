/// 受管区域里**写入事务自己的残留**的删除口（第 3 批 D3，BUG-5825）。
///
/// 受管文件账本覆盖的区域（书的解压目录、有声书持久目录、视频封面 / 字幕副本、游戏封面）
/// 只有一个删除者——回收器 `ManagedFileKeeper`：属主行指着的由账本置待删，没登记的经
/// `discardIntoManagedReclaim` 以待删交给它。唯一的例外是**写入事务还没提交时自己写下的
/// 东西**：解包 / 解析暂存、落位时挪开的无主旧目录（`.bak`）、带未完成标记的复制半成品、
/// 本次新建但写库之前就失败的目录、换音频事务的暂存与回收批次。它们从没被任何属主行引用
/// 过（或引用它们的库改动已经成立、它们只是被替换下来的旧内容），账本里没有、也不该有它们；
/// 按事务回滚 / 收尾的语义由写下它们的那一方当场删。
///
/// 这里是这类删除的唯一入口：调用点必须写明删的是哪一种残留（[WriteResidueKind]），守卫
/// `fushi/test/storage/managed_area_single_deleter_guard_test.dart` 对受管区域的写入方只放行
/// 这个入口，其余递归删要么交给回收器，要么在守卫白名单里写明它删的不是账本覆盖的东西。
/// 新增一种残留就在 [WriteResidueKind] 里加值并写清它为什么不归账本。
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// 写入事务残留的种类（删除失败时进错误信息，调用方按它记日志）。
enum WriteResidueKind {
  /// 写入事务的暂存：导入的解包 / 解析暂存目录、落位用复制兜底时的复制源、换音频的
  /// `incoming` 暂存。还没落位，没有任何行引用过。
  staging,

  /// 被替换下来的旧内容：落位时挪开的无主旧目录（`.bak`，新内容已落位）、换音频事务里
  /// 已提交（库已指向新文件）的回收批次。
  replacedBackup,

  /// 带未完成标记的复制半成品（复制落位中途失败 / 进程被杀）。
  incompleteCopy,

  /// 本次写入自己新建、在写库**之前**就失败的目录（解析失败 / 容器损坏 / 插行失败的
  /// 回滚）。已经写进库的不算这一种：删掉那一行，账本把它交给回收器。
  uncommitted,
}

/// 删一份写入事务残留 [dir]（整棵树；不在就什么都不做）。删不掉抛 [FileSystemException]，
/// 信息里带 [kind]。
Future<void> deleteWriteResidue(Directory dir, WriteResidueKind kind) async {
  try {
    if (await dir.exists()) await dir.delete(recursive: true);
  } on FileSystemException catch (e) {
    throw FileSystemException(
      '${kind.name} residue: ${e.message}',
      e.path ?? dir.path,
      e.osError,
    );
  }
}

/// [deleteWriteResidue] 的同步版（落位原语在同步代码里回滚）。
void deleteWriteResidueSync(Directory dir, WriteResidueKind kind) {
  try {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  } on FileSystemException catch (e) {
    throw FileSystemException(
      '${kind.name} residue: ${e.message}',
      e.path ?? dir.path,
      e.osError,
    );
  }
}

/// 删带未完成标记 [markerName] 的复制半成品 [dir]（[WriteResidueKind.incompleteCopy]），
/// **标记最后删**：递归删除的顺序由平台定，标记要是先没了而删除半路失败（Windows 上文件
/// 被占用），剩下的半本目录看起来就是「完整的」，下一次清扫会把旁边完整的备份当多余的删掉。
Future<void> deleteIncompleteCopy(
  Directory dir, {
  required String markerName,
}) async {
  try {
    await for (final FileSystemEntity entity in dir.list(followLinks: false)) {
      if (p.basename(entity.path) == markerName) continue;
      await entity.delete(recursive: true);
    }
    await dir.delete(recursive: true);
  } on FileSystemException catch (e) {
    throw FileSystemException(
      '${WriteResidueKind.incompleteCopy.name} residue: ${e.message}',
      e.path ?? dir.path,
      e.osError,
    );
  }
}
