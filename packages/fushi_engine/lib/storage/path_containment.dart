import 'package:path/path.dart' as p;

/// 路径包含 / 越界判定的**唯一实现**。
///
/// 「某个路径在不在某个根下」「一段不可信的相对路径会不会越出去」曾在书 / 漫画模块、
/// 备份恢复、同步资产包、数据根迁移里各写一份：`p.isWithin` 套不套 `canonicalize`、
/// 按 `'$root/'` 做字符串前缀、`relative` 后查前导 `..`、`split` 后找 `..` 段……每份的
/// 边界（含不含根本身、大小写、分隔符、`..` 段要不要 trim）都略有出入。架构守卫
/// `fushi/test/reader/epub_path_resolution_guard_test.dart` 在它的范围里（书 / 漫画模块
/// 与摸到书解压树的文件）禁止自己写这些原语，一律调这里；书内 href 的解析另有
/// `EpubExtractRoot`（它的边界判断也经 [PathContainment]）。
///
/// 两种根：
/// - [PathContainment.local]：本机盘上路径。两侧 `canonicalize` 后判（大小写不敏感平台
///   整体小写化、相对路径按当前目录解析），`..` / 大小写差异绕不过去。
/// - [PathContainment.lexical]：别的平台风格 / 不在本机盘上的路径（扫描计划拿到的文件
///   清单），只按给定的 [p.Context] `normalize` 后判，不碰本机文件系统。
///
/// 必须逐字节对齐的正斜杠前缀（归档条目、远端列目录、数据根改写）走 [slashPathUnder]。
final class PathContainment {
  /// 本机盘上的根 [root]。
  PathContainment.local(String root)
    : _context = p.context,
      _local = true,
      _root = p.canonicalize(root),
      _rootNormalized = p.normalize(root);

  /// 按 [context] 的路径风格字面判的根 [root]（不碰本机文件系统，`normalize` 后判）。
  PathContainment.lexical(String root, {required p.Context context})
    : _context = context,
      _local = false,
      _root = context.normalize(root),
      _rootNormalized = context.normalize(root);

  final p.Context _context;
  final bool _local;

  /// 判包含用的根（本机：canonicalize；字面：normalize）。
  final String _root;

  /// 取相对段用的根（normalize，保留大小写）。
  final String _rootNormalized;

  String _key(String path) =>
      _local ? p.canonicalize(path) : _context.normalize(path);

  /// [path] 严格落在根之内（不含根本身）。
  bool contains(String path) => _context.isWithin(_root, _key(path));

  /// [path] 是根本身或落在根之内。
  bool containsOrIs(String path) {
    final String key = _key(path);
    return key == _root || _context.isWithin(_root, key);
  }

  /// [path] 相对根的路径段（保留大小写，不含 `.` / 空段）；[path] 是根本身为空表，
  /// 落在根之外为 null。
  List<String>? segmentsOf(String path) {
    if (!containsOrIs(path)) return null;
    final String relative = _context.relative(
      _context.normalize(path),
      from: _rootNormalized,
    );
    if (relative == '.') return const <String>[];
    return _context.split(relative);
  }

  /// 不可信的相对路径 [relative]（归档条目名、对端 manifest 的路径）落到根下的目标路径
  /// （`normalize` 形式，保留大小写）：空、带根、规范化后越出（`..` 起头）、拼完不在根
  /// 之内（根本身算在内）的一律为 null。备份恢复、同步资产包解包（zip-slip）都经这里；
  /// 逐条目判时在循环外建一次 [PathContainment]，根只 canonicalize 一次。
  String? untrustedTarget(String relative) {
    if (relative.isEmpty || p.posix.isAbsolute(relative)) return null;
    final String folded = p.posix.normalize(relative);
    if (folded == _parent || hasParentSegment(folded)) return null;
    final String target = _context.normalize(
      _context.join(_rootNormalized, folded),
    );
    return containsOrIs(target) ? target : null;
  }
}

/// 不可信相对路径 [relative]（归档条目名、对端 manifest 的路径、页图 url、书内 key）
/// 有没有 `..` 段：按 `/` 与 `\` 切段（连续分隔符算一个），任一段去掉首尾空白后是 `..`。
bool hasParentSegment(String relative) => relative
    .split(_separators)
    .any((String segment) => segment.trim() == _parent);

/// [path] 是否带根：以 `/` 或 `\` 起头，或以盘符（`C:`）起头。不可信的相对路径带根时
/// 一拼接就整段替换掉目标根。
bool isRootedPath(String path) =>
    path.startsWith('/') || path.startsWith(r'\') || _drive.hasMatch(path);

/// 正斜杠路径 [path] 按分隔符边界落在 [dir] 之下时返回 `dir/` 之后的部分（可能为
/// 空串），否则 null（[path] 是 [dir] 本身也是 null）。**逐字节**比较：不 normalize、
/// 不折叠大小写、不认 `\`（调用方先把 `\` 换成 `/`）；[dir] 带不带尾 `/` 一样。
///
/// 用在「同一份字符串两端必须逐字节对得上」的地方：归档条目按包内目录分派（备份 /
/// 同步包）、远端来源的列目录结果按目录取子树、数据根改写（`rebasePath` 与
/// `DocumentsPathRebaser.isInScope` 同一判据，`/a/books_extra` 不算在 `/a/books` 下）。
String? slashPathUnder(String dir, String path) {
  final String head = dir.endsWith('/') ? dir : '$dir/';
  return path.startsWith(head) ? path.substring(head.length) : null;
}

const String _parent = '..';
final RegExp _separators = RegExp(r'[\\/]+');
final RegExp _drive = RegExp(r'^[A-Za-z]:');
