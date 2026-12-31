/// 互联库条目的地址：`/api/library/<集合>/<地址段>` 里那一段怎么写、怎么读——**唯一实现**。
///
/// 书名、音频库显示名是用户数据，什么字符都可能有。直接拿它当路径段，`【12/12 发售】` 里的
/// 斜杠就会和路径分隔符混在一起：host 路由前整条解码，分不清哪个斜杠是谁的，只能拒收（反馈
/// 39Tv_85pG7）；中途的反向代理也可能先把 `%2F` 还原。所以名字与地址分开：
///
/// - 名字能原样当**一个**路径段的（绝大多数），地址就是它的 percent 编码，与旧版本逐字节相同；
/// - 不能的，地址是不透明标识 [encodeOpaque]（`~id1.` + UTF-8 的 base64url）：只含 URL 安全
///   字符，任何代理都不会改写它，host 用 [idOf] 还原出名字去查库。
///
/// 发不透明标识前必须确认 host 认识它（`HostCapability.opaqueItemAddress`）：老 host 会把它
/// 当成书名照收。老 client 只会发 `%2F`，host 在 [canonicalize] 里把那一段换成不透明标识，
/// 之后的判门、路由、handler 只见到一种写法。
///
/// 还原出的名字只用于查库与导入，**不拼磁盘路径**。
library;

import 'dart:convert';

import 'package:fushi_engine/storage/path_containment.dart';

abstract final class LibraryItemAddress {
  /// 不透明标识的前缀。`~` 是 URL 非保留字符，不会被编码改写。
  static const String _opaquePrefix = '~id1.';

  /// 按用户起的名字寻址、名字可能含分隔符的集合。其余集合的键在各端都是单层安全名
  /// （`sanitizeTtuFilename` 的 bookKey、原生导入器清洗过的词典名），不需要改写。
  static const List<String> _titleAddressedCollections = <String>[
    '/api/library/books/',
    '/api/library/localaudio/',
  ];

  static final RegExp _encodedSlash = RegExp('%2f', caseSensitive: false);

  /// [id] 能不能原样当一个路径段：不含分隔符、不是 `.` / `..`、也不会被误认成不透明标识。
  static bool isPlain(String id) =>
      id.isNotEmpty &&
      !id.contains('/') &&
      !id.contains(r'\') &&
      id != '.' &&
      !hasParentSegment(id) &&
      !id.startsWith(_opaquePrefix);

  /// 单层安全键（bookKey / 词典名 / 内容身份）的地址段；也是对老 host 的唯一写法。
  static String plainSegment(String id) => Uri.encodeComponent(id);

  /// 视频 id（`video/xxx`）的地址：`/` 本来就是它的层级，逐段编码。
  static String videoPath(String id) =>
      id.split('/').map(Uri.encodeComponent).join('/');

  /// [id] 的不透明标识（已是 URL 安全字符，不必再编码）。
  static String encodeOpaque(String id) =>
      '$_opaquePrefix${base64Url.encode(utf8.encode(id)).replaceAll('=', '')}';

  /// 认识不透明标识的 host 上，[id] 的地址段（未做 percent 编码）。
  static String segmentText(String id) => isPlain(id) ? id : encodeOpaque(id);

  /// 规范化路径里的地址段 [segment] 指的是哪一项。不是合法的不透明标识就是名字本身：
  /// 老 client 推来的书名恰好以前缀开头时仍按书名处理。
  static String idOf(String segment) => _decodeOpaque(segment) ?? segment;

  static bool isOpaque(String segment) => _decodeOpaque(segment) != null;

  static String? _decodeOpaque(String segment) {
    if (!segment.startsWith(_opaquePrefix)) return null;
    final String body = segment.substring(_opaquePrefix.length);
    try {
      final String id = utf8.decode(
        base64Url.decode(base64Url.normalize(body)),
      );
      return id.isNotEmpty && encodeOpaque(id) == segment ? id : null;
    } on FormatException {
      return null;
    }
  }

  /// 把还没解码的请求路径 [rawPath]（带前导 `/`）里、按名字寻址的那一段的 `%2F` 换成不透明
  /// 标识。必须在整条路径解码**之前**做：解码之后就分不清斜杠属于名字还是路径了。
  ///
  /// 含 `..` 段或反斜杠的不换，照旧以字面形式走到穿越闸门被拒。非法转义抛 [FormatException]
  /// / [ArgumentError]，由调用方按解不出的路径处理。
  static String canonicalize(String rawPath) {
    for (final String collection in _titleAddressedCollections) {
      if (!rawPath.startsWith(collection)) continue;
      final int slash = rawPath.indexOf('/', collection.length);
      final int end = slash < 0 ? rawPath.length : slash;
      final String segment = rawPath.substring(collection.length, end);
      if (!segment.contains(_encodedSlash)) return rawPath;
      final String id = Uri.decodeComponent(segment);
      if (id.contains(r'\') || hasParentSegment(id)) return rawPath;
      return '$collection${encodeOpaque(id)}${rawPath.substring(end)}';
    }
    return rawPath;
  }
}
