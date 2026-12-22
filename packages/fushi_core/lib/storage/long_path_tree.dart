/// 递归列目录的唯一入口。dart:io 的文件读写会自己给超过 260 字符的 Windows 路径加
/// `\\?\`，`Directory.list` / `listSync` 却不会：递归走进一个超长目录就抛
/// [PathNotFoundException]，整次遍历失败（BUG-6340）。
///
/// 这里从带前缀的根列起，交出去的实体再换回调用方给的根，拿到的仍是平常路径；其余语义
/// （顺序、报错、相对根给相对路径）与 dart:io 一致。产品代码不直接写
/// `list(recursive: true)`，守卫 `recursive_listing_guard_test.dart` 会查。
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// 一次列出 [root] 下的整棵树。
List<FileSystemEntity> listTreeSync(String root, {bool followLinks = false}) {
  final _Listing listing = _Listing(root);
  return <FileSystemEntity>[
    for (final FileSystemEntity entity in Directory(
      listing.listed,
    ).listSync(recursive: true, followLinks: followLinks))
      listing.restore(entity),
  ];
}

/// [listTreeSync] 的异步版：边走边交出去。
Stream<FileSystemEntity> listTree(String root, {bool followLinks = false}) {
  final _Listing listing = _Listing(root);
  return Directory(
    listing.listed,
  ).list(recursive: true, followLinks: followLinks).map(listing.restore);
}

/// 列 [root] 时实际交给 dart:io 的路径，以及把列出来的实体换回平常路径。
class _Listing {
  _Listing(this.root) : listed = _extended(root);

  final String root;
  final String listed;

  static const String _device = r'\\?\';

  static String _extended(String root) {
    if (!Platform.isWindows || root.startsWith(_device)) return root;
    // `\\?\` 之后不再做任何规范化：相对路径、`..`、正斜杠都要先处理掉。
    final String native = p.normalize(p.absolute(root));
    return native.startsWith(r'\\')
        ? '${_device}UNC\\${native.substring(2)}'
        : '$_device$native';
  }

  FileSystemEntity restore(FileSystemEntity entity) {
    if (listed == root) return entity;
    String rest = entity.path.substring(listed.length);
    if (rest.startsWith(r'\')) rest = rest.substring(1);
    final String separator = root.endsWith(r'\') || root.endsWith('/')
        ? ''
        : r'\';
    final String path = '$root$separator$rest';
    return switch (entity) {
      Directory() => Directory(path),
      Link() => Link(path),
      _ => File(path),
    };
  }
}
