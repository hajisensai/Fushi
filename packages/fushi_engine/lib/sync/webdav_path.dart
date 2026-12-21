import 'package:fushi_engine/utils/misc/safe_file_name.dart';
import 'package:path/path.dart' as p;

/// WebDAV 文件树中的一个目标。只接受路由已经解码一次的路径，禁止再次解码。
/// 文件系统与权限判断共享原始大小写。入口只处理词法路径，根目录由宿主管理。
final class WebDavPath {
  const WebDavPath._(this.segments, this.fsPath);

  final List<String> segments;
  final String fsPath;

  /// 不能通过替换字符来修复不合法的名字，否则会把两个目标指向同一个文件。
  static WebDavPath? resolve(String root, String path, {p.Context? context}) {
    final p.Context paths = context ?? p.context;
    if (!path.startsWith('/') || path.startsWith('//')) return null;
    final List<String> parts = <String>[];
    for (final String part in path.split('/')) {
      if (part.isEmpty) continue;
      if (part == '.' || part == '..' || part.contains('\x00')) return null;
      if (paths.style == p.Style.windows &&
          (part.endsWith('.') ||
              part.endsWith(' ') ||
              windowsUnsafeFileNameChars.hasMatch(part) ||
              isWindowsReservedFileName(part))) {
        return null;
      }
      parts.add(part);
    }
    final String base = paths.normalize(root);
    final String file = paths.joinAll(<String>[base, ...parts]);
    if (!paths.equals(base, file) && !paths.isWithin(base, file)) return null;
    return WebDavPath._(List<String>.unmodifiable(parts), file);
  }
}
