/// 一张原盘「装着媒体字节的那些文件」：文件夹形态是码流（蓝光 `BDMV/STREAM/*.m2ts` 与
/// `STREAM/SSIF/*.ssif`，DVD `VIDEO_TS/*.VOB`，判据 [isDiscStreamFilePath]），镜像形态是
/// 那个 `.iso` 本身——整张盘就是这一个文件，拆不出「只删码流」。
///
/// 归档（`video_archive.dart`）按它删，入库按它判「盘回来了没有」。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show platformPathKey;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/video/disc/disc_format.dart';
import 'package:fushi_engine/media/video/dvd/dvd_title_path.dart'
    show isDiscImagePath, isDvdTitlePath, kDvdVideoDirectory;

/// 一张盘。BD 与 DVD 可以同在一个盘根下（混合发布），是两张互不相干的盘。
typedef DiscUnit = ({String rootPath, bool isDvd});

/// 盘的比较键（按本机路径同一性）。
String discUnitKey(DiscUnit unit) =>
    '${unit.isDvd ? 'dvd' : 'bd'}|${platformPathKey(unit.rootPath)}';

/// 原盘标题成员路径 [memberPath] 所在的盘；不是原盘标题返回 null。
DiscUnit? discUnitForMemberPath(String memberPath) {
  final String? root = discRootForMemberPath(memberPath);
  return root == null
      ? null
      : (rootPath: root, isDvd: isDvdTitlePath(memberPath));
}

/// [path] 本身就是盘的媒体文件（码流或 `.iso` 镜像）时它所在的盘，否则 null。
/// BUG-4245 修复前逐个入库的码流文件行、直接指着镜像文件的行靠它认回所在的盘。
DiscUnit? discUnitForStreamFilePath(String path) {
  if (isDiscImagePath(path)) return (rootPath: path, isDvd: true);
  final String? root = discRootForStreamFilePath(path);
  return root == null
      ? null
      : (rootPath: root, isDvd: p.extension(path).toLowerCase() == '.vob');
}

/// [unit] 此刻在盘上的媒体文件。目录不存在算没有；目录在却列不出（权限、网络盘抖动）
/// 返回 null——说不清还有没有，调用方不能当成「都没了」。
Future<List<String>?> listDiscStreamFiles(DiscUnit unit) async {
  try {
    return await readDiscStreamFiles(unit);
  } on FileSystemException {
    return null;
  }
}

/// 同 [listDiscStreamFiles]，列不出时抛 [FileSystemException]。
Future<List<String>> readDiscStreamFiles(DiscUnit unit) async {
  final String root = unit.rootPath;
  if (isDiscImagePath(root) && !await Directory(root).exists()) {
    return <String>[if (await File(root).exists()) root];
  }
  final List<String> directories = unit.isDvd
      ? <String>[p.join(root, kDvdVideoDirectory)]
      : <String>[
          p.join(root, 'BDMV', 'STREAM'),
          p.join(root, 'BDMV', 'STREAM', 'SSIF'),
        ];
  final List<String> out = <String>[];
  for (final String path in directories) {
    final Directory directory = Directory(path);
    if (!await directory.exists()) continue;
    await for (final FileSystemEntity entity in directory.list(
      followLinks: false,
    )) {
      if (entity is! Directory && isDiscStreamFilePath(entity.path)) {
        out.add(entity.path);
      }
    }
  }
  return out..sort();
}
