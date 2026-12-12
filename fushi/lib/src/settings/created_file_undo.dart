import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

/// 先排除不匹配的文件，再把待删目录项原子移入同目录下的私有临时目录，
/// 复核内容后才删除。原路径上并发创建的新文件始终保留。
Future<bool> removeCreatedFileIfCurrent(File file, String digest) async {
  if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file ||
      (await sha256.bind(file.openRead()).first).toString() != digest) {
    return false;
  }
  final Directory holding = await file.parent.createTemp('.fushi-undo-');
  try {
    final File moved = await file.rename('${holding.path}/export');
    if ((await sha256.bind(moved.openRead()).first).toString() != digest) {
      try {
        await file.create(exclusive: true);
      } on PathExistsException {
        throw FileSystemException('文件已变化，保留冲突文件', moved.path);
      }
      await moved.rename(file.path);
      return false;
    }
    await moved.delete();
    return true;
  } finally {
    if (await holding.list().isEmpty) await holding.delete();
  }
}
