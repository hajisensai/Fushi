import 'dart:io';

import 'package:path/path.dart' as p;

/// [candidate] 与 [target] 是不是磁盘上同一个文件；[candidate] 是断掉的链接时不是（它指向的文件
/// 不在，写 [target] 动不到它）。给「拿一批登记着的路径逐个比」用：一条坏路径不该让整批判不下去。
Future<bool> isSameExistingEntity(String candidate, String target) async {
  try {
    return await isSameStorageEntity(candidate, target);
  } on FileSystemException {
    return false;
  }
}

/// [a] 与 [b] 是不是同一个文件 / 目录。[orNested]：一个在另一个里面也算——删掉一个会带走
/// 另一个。
///
/// 按真实路径比：路径上任何一级、包括最后一级是符号链接 / junction 都解开。路径解不开
/// （某些虚拟盘驱动不支持）时退回按文件身份比；最后一级是链接而又解不开时抛
/// [FileSystemException]，调用方据此什么都不动。
Future<bool> isSameStorageEntity(
  String a,
  String b, {
  bool orNested = false,
}) async {
  Future<String?> real(String path) async {
    try {
      return await File(path).resolveSymbolicLinks();
    } on FileSystemException {
      if (await FileSystemEntity.isLink(path)) rethrow;
      return null;
    }
  }

  final String realA = await real(a) ?? p.absolute(a);
  final String realB = await real(b) ?? p.absolute(b);
  if (p.equals(realA, realB)) return true;
  if (orNested && (p.isWithin(realA, realB) || p.isWithin(realB, realA))) {
    return true;
  }
  return FileSystemEntity.identical(realA, realB);
}
