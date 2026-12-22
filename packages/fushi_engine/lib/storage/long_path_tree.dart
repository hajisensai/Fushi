import 'dart:io';

/// 列出 [root]（绝对路径）下的整棵树，不跟链接；Windows 上路径超过 260 字符也列得全。
///
/// dart:io 的文件读写会自己给超长路径加 `\\?\`，`Directory.list` / `listSync` 却不会：
/// 递归走进一个超长目录就抛 [PathNotFoundException]，整次遍历失败。这里从带前缀的根列起，
/// 交出去的实体去掉前缀，调用方拿到的仍是平常路径。
Iterable<FileSystemEntity> listTreeSync(String root) sync* {
  final (String listed, String prefix, String plain) = _listable(root);
  for (final FileSystemEntity entity in Directory(
    listed,
  ).listSync(recursive: true, followLinks: false)) {
    if (prefix.isEmpty) {
      yield entity;
      continue;
    }
    final String path = '$plain${entity.path.substring(prefix.length)}';
    yield switch (entity) {
      Directory() => Directory(path),
      Link() => Link(path),
      _ => File(path),
    };
  }
}

/// (拿去列的路径, 实体路径里要去掉的前缀, 换回去的前缀)。
(String, String, String) _listable(String root) {
  const String device = r'\\?\';
  if (!Platform.isWindows || root.startsWith(device)) return (root, '', '');
  // `\\?\` 之后不再做任何规范化：正斜杠要先换掉。
  final String native = root.replaceAll('/', r'\');
  if (native.startsWith(r'\\')) {
    const String unc = r'\\?\UNC\';
    return ('$unc${native.substring(2)}', unc, r'\\');
  }
  return ('$device$native', device, '');
}
