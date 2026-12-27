/// 媒体导出包（有声漫画 / 有声书）共用的包内路径判据与文件摘要（纯逻辑）。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;

/// 一组文件的整体摘要：按包内路径排序后逐个 `path\0sha256\n` 拼起来再取 sha256。
String mediaPackageFilesDigest(Map<String, String> sha256ByPath) {
  final List<String> paths = sha256ByPath.keys.toList()..sort();
  final StringBuffer canon = StringBuffer();
  for (final String path in paths) {
    canon
      ..write(path)
      ..write('\u0000')
      ..write(sha256ByPath[path])
      ..write('\n');
  }
  return sha256.convert(utf8.encode(canon.toString())).toString();
}

/// 一组文件的数量、字节与整体摘要（[mediaPackageFilesDigest]）。
class MediaPackageFiles {
  const MediaPackageFiles({
    required this.count,
    required this.bytes,
    required this.sha256,
  });

  static const MediaPackageFiles empty = MediaPackageFiles(
    count: 0,
    bytes: 0,
    sha256: '',
  );

  final int count;
  final int bytes;
  final String sha256;

  Map<String, Object?> toJson() => <String, Object?>{
    'count': count,
    'bytes': bytes,
    'sha256': sha256,
  };

  static MediaPackageFiles? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? count = raw['count'];
    final Object? bytes = raw['bytes'];
    final Object? digest = raw['sha256'];
    if (count is! int || bytes is! int || digest is! String) return null;
    return MediaPackageFiles(count: count, bytes: bytes, sha256: digest);
  }
}

/// 包内路径是否安全：正斜杠相对路径、没有 `..` / 空段 / 盘符 / 反斜杠。
bool isSafeMediaPackagePath(String path) {
  if (path.isEmpty || path.startsWith('/') || path.contains('\\')) {
    return false;
  }
  if (path.contains(':')) return false;
  for (final String segment in path.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') return false;
  }
  return true;
}
