import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';

/// 来源（或来源里 [relPath] 那一个文件 / 文件夹）给人看的位置：来源列表的副标题与书 /
/// 漫画详情页的「位置」都用这一份。
///
/// 本地 = 完整路径；网络 = `SFTP · user@host  /path`。[showAccount] = false 时不写用户名
/// （详情页常被截图分享）；地址里自带的账号密码（`https://user:pass@host/…`）一律不显示。
String sourceLibraryLocation(
  SourceLibraryRow row, {
  String relPath = kSourceEntryRootRel,
  bool showAccount = true,
}) {
  final String root = _withoutUserInfo(row.rootPath);
  final String path = relPath == kSourceEntryRootRel || relPath.isEmpty
      ? root
      : root.endsWith('/')
      ? '$root$relPath'
      : '$root/$relPath';
  if (isLocalSourceTransport(row.transport)) return path;
  final SourceConfig config = decodeSourceConfig(row.configJson);
  final String host = config.string('host') ?? '';
  final String user = showAccount ? config.string('username') ?? '' : '';
  final String authority = user.isEmpty
      ? host
      : (host.isEmpty ? user : '$user@$host');
  return '${row.transport.toUpperCase()} · $authority  $path';
}

/// 去掉 URL 里的 `user:pass@`；不是带 scheme 的地址时原样返回。
String _withoutUserInfo(String root) => root.replaceFirstMapped(
  RegExp(r'^([A-Za-z][A-Za-z0-9+.\-]*://)[^/?#]*@'),
  (Match m) => m[1]!,
);
