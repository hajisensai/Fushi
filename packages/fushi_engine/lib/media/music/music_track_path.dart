/// 音乐曲目路径位置判据（纯 Dart，零 Flutter 依赖）。
///
/// 供引擎侧音乐刮削、MV 自动匹配与 app 侧远程取流 / 本地 MV 判定共用，避免两处各写一套。
library;

import 'package:path/path.dart' as p;

final RegExp _urlSchemePrefix = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.\-]*://');

/// 曲库曲目属于网络音乐来源（有 [sourceId]、[path] 是 `sftp://` / http(s) 条目地址）：
/// 本机没有这个文件——响度测量、同目录 sidecar、标签回写与声纹解码跳过它。
/// 服务器曲库曲目（http 但没有 sourceId）不算。
bool isMusicRemoteSourceTrack({required int? sourceId, required String path}) {
  if (sourceId == null) return false;
  final String lower = path.toLowerCase();
  return lower.startsWith('sftp://') ||
      lower.startsWith('https://') ||
      lower.startsWith('http://');
}

/// [path] 是不是本机文件系统的绝对路径（不带 `scheme://` 前缀）。
bool isMusicLocalFilePath(String path) {
  final String trimmed = path.trim();
  if (trimmed.isEmpty || _urlSchemePrefix.hasMatch(trimmed)) return false;
  return p.isAbsolute(trimmed);
}
