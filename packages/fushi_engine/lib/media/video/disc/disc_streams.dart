/// 一张原盘「装着媒体字节的那些文件」：文件夹形态是码流（蓝光 `BDMV/STREAM/*.m2ts` 与
/// `STREAM/SSIF/*.ssif`，DVD `VIDEO_TS/*.VOB`，判据 [isDiscStreamFilePath]），镜像形态是
/// 那个 `.iso` 本身——整张盘就是这一个文件，拆不出「只删码流」。
///
/// 归档（`video_archive.dart`）按它删，入库按它判「盘回来了没有」。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show PathIdentityKind, ResolvedPathIdentity, platformPathKey;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/video/disc/disc_format.dart';
import 'package:fushi_engine/media/video/dvd/dvd_title_path.dart'
    show isDiscImagePath, isDvdTitlePath, kDvdVideoDirectory;
import 'package:fushi_engine/storage/real_path_resolver.dart';

/// 一张盘。BD 与 DVD 可以同在一个盘根下（混合发布），是两张互不相干的盘。
typedef DiscUnit = ({String rootPath, bool isDvd});

/// 盘的比较键（按本机路径同一性）。
String discUnitKey(DiscUnit unit) =>
    '${unit.isDvd ? 'dvd' : 'bd'}|${platformPathKey(unit.rootPath)}';

/// 盘的真实物理位置比较键（展开符号链接 / 目录链接 / 映射盘，BUG-6384）。
/// 解析不了时返回 [PathIdentityKind.unresolvable]，删除护栏据此保守不删。
Future<ResolvedPathIdentity> resolveDiscUnitRealKey(
  DiscUnit unit,
  RealPathResolver resolver,
) async {
  final ResolvedPathIdentity id = await resolver.resolve(unit.rootPath);
  if (id.kind != PathIdentityKind.resolved || id.key == null) return id;
  return (
    kind: PathIdentityKind.resolved,
    key: '${unit.isDvd ? 'dvd' : 'bd'}|${id.key}',
  );
}

/// 盘的名字键：盘根目录名 + 类型。盘的真实位置解析不了时，靠它判断「有没有可能就是要删的
/// 那张」。盘直接躺在盘符 / 共享根下的没有名字，只与同样没有名字的盘相等。
String discUnitNameKey(DiscUnit unit) =>
    '${unit.isDvd ? 'dvd' : 'bd'}|${pathLeafName(unit.rootPath)}';

/// 文件的名字键，用途同 [discUnitNameKey]：普通文件是末级名；盘的码流每张盘都叫
/// `00001.m2ts` 之类，要连盘的名字一起比。
String mediaFileNameKey(String path) {
  final DiscUnit? disc = discUnitForStreamFilePath(path);
  return disc == null
      ? pathLeafName(path)
      : '${discUnitNameKey(disc)}|${pathLeafName(path)}';
}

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
