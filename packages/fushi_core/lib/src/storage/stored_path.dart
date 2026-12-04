/// 逻辑路径值类型 [StoredPath]（架构重构第 3 批 D2，设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §3.1）。
///
/// 库与偏好里「指向一个文件 / 目录」的值不再存绝对路径，而存四种形态之一：
///
/// | 形态 | 文本 | 含义 |
/// |---|---|---|
/// | [RootedPath] | `fushi-root://<根 id>/<rel>` | 受管根（[StorageRootId]）下的相对路径 |
/// | [SourcePath] | `fushi-src://<media_sources.id>/<rel>` | 用户来源根下的相对路径 |
/// | [ExternalPath] | `fushi-ext:<绝对路径原样>` | 落不进任何根的外部路径（无损保留） |
/// | [UriPath] | `content://…`、`http(s)://…`、`smb://…` 原样 | 不是本机文件系统路径 |
///
/// 此外还有一种只在编码 / JSON 路径值（路径清单、播放列表、打开历史快照）的**元素**上出现的
/// [UnreadablePath]：库里这一个元素读不出上面四种形态（空串、不是字符串……），原文原样保留、
/// 原样写回，不指向任何文件。它不由 [StoredPath.parse] 产生，单值路径列的转换器拒绝写它。
///
/// 文本形态是**持久化格式**：前缀、根 id（`StorageRootId.name`）、`rel` 的规范都冻结。
/// `rel` 用 `/` 分隔、不以 `/` 开头、不含空段 / `.` / `..` / 反斜杠，不做 URI 编码
/// （按前缀切，不走 `Uri.parse`）；空 `rel` 表示根本身。
///
/// 本文件只定义值类型与 drift 转换器，不接任何列、不做解析到绝对路径——运行期解析
/// 由引擎的根注册表负责（D2-core）。纯 Dart：app 与无头服务端共用。
library;

import 'dart:convert' show jsonEncode;

import 'package:drift/drift.dart';

import 'storage_root_id.dart';

/// 逻辑路径。构造只能经下面四个工厂或 [StoredPath.parse]，每种形态在构造期校验（路径值元素
/// 的 [UnreadablePath] 除外，见该类）。
sealed class StoredPath {
  const StoredPath._();

  /// 受管根 [root] 下的 [rel]。
  factory StoredPath.inRoot(StorageRootId root, String rel) = RootedPath;

  /// 用户来源（`media_sources.id` = [sourceId]）根下的 [rel]。
  factory StoredPath.inSource(int sourceId, String rel) = SourcePath;

  /// 落不进任何根的外部路径 [absolute]（原样保留）。
  factory StoredPath.external(String absolute) = ExternalPath;

  /// 不是本机文件系统路径的 URI [uri]（`content://`、`http(s)://` 等，原样）。
  factory StoredPath.uri(String uri) = UriPath;

  /// `fushi-root://`。
  static const String rootPrefix = 'fushi-root://';

  /// `fushi-src://`。
  static const String sourcePrefix = 'fushi-src://';

  /// `fushi-ext:`。
  static const String externalPrefix = 'fushi-ext:';

  /// 三种 Fushi 自有形态的前缀（[rootPrefix] / [sourcePrefix] / [externalPrefix]）；v183
  /// 改写段按它们识别「已改写」的值（重入）。
  ///
  /// 只认这三个**完整**前缀，不按 `fushi-` 泛认：app 自己还有 `fushi-cue://`（CUE 虚拟
  /// 曲目）、`fushi-interconnect://`、`fushi-music-plugin://` 等 URI，它们是 [UriPath]，
  /// 原样保留。
  static const List<String> fushiPrefixes = <String>[
    rootPrefix,
    sourcePrefix,
    externalPrefix,
  ];

  /// URI 的协议名不分大小写（RFC 3986 §3.1）：`RTMP://`、`ANIME-SOURCE://` 与小写写法同属
  /// [UriPath]，原样保存。只认小写时大写协议的地址被当成路径（落 `fushi-ext:`），按协议
  /// 判「网络流」的 SQL（`LIKE '<scheme>://%'`）就认不出它。
  static final RegExp _uriShape = RegExp(
    r'^[a-z][a-z0-9+.-]*://',
    caseSensitive: false,
  );

  /// [stored] 是不是 Fushi 自有形态（以 [fushiPrefixes] 之一开头）。
  static bool isFushiForm(String stored) =>
      stored.startsWith(rootPrefix) ||
      stored.startsWith(sourcePrefix) ||
      stored.startsWith(externalPrefix);

  /// [value] 是不是 [UriPath] 的形状（`<scheme>://` 且不是 Fushi 自有形态）。
  static bool looksLikeUri(String value) =>
      !isFushiForm(value) && _uriShape.hasMatch(value);

  /// 解析文本形态。不认识的形态（例如裸绝对路径）与认得前缀但内容不合规的值（`rel` 含
  /// `..` / 空段 / 反斜杠、来源 id 不是正整数、外部路径为空）一律抛 [FormatException]，
  /// 不猜：列转换器读到坏值时，调用方按 `on FormatException` 接得住。直接构造时同样的
  /// 违规仍抛 [ArgumentError]（那是调用方的编程错误）。
  static StoredPath parse(String stored) {
    if (stored.startsWith(rootPrefix)) {
      final String body = stored.substring(rootPrefix.length);
      final int slash = body.indexOf('/');
      if (slash < 0) {
        throw FormatException('StoredPath: missing "/" after root id', stored);
      }
      final String rootName = body.substring(0, slash);
      final StorageRootId? root = _rootNamed(rootName);
      if (root == null) {
        throw FormatException('StoredPath: unknown root "$rootName"', stored);
      }
      return RootedPath(root, _parsedRel(body.substring(slash + 1), stored));
    }
    if (stored.startsWith(sourcePrefix)) {
      final String body = stored.substring(sourcePrefix.length);
      final int slash = body.indexOf('/');
      if (slash < 0) {
        throw FormatException(
          'StoredPath: missing "/" after source id',
          stored,
        );
      }
      final String idText = body.substring(0, slash);
      final int? id = int.tryParse(idText);
      if (id == null || idText != '$id' || id <= 0) {
        throw FormatException('StoredPath: bad source id "$idText"', stored);
      }
      return SourcePath(id, _parsedRel(body.substring(slash + 1), stored));
    }
    if (stored.startsWith(externalPrefix)) {
      final String absolute = stored.substring(externalPrefix.length);
      if (absolute.isEmpty) {
        throw FormatException('StoredPath: empty external path', stored);
      }
      return ExternalPath(absolute);
    }
    if (looksLikeUri(stored)) return UriPath(stored);
    throw FormatException('StoredPath: unrecognised stored form', stored);
  }

  /// 文本形态（[parse] 的逆）。
  String encode();

  static StorageRootId? _rootNamed(String name) {
    for (final StorageRootId root in StorageRootId.values) {
      if (root.name == name) return root;
    }
    return null;
  }

  /// `rel` 哪里不合规（`/` 分隔、不以 `/` 开头、无空段 / `.` / `..` / 反斜杠；空串 =
  /// 根本身）；合规时 null。构造（[_checkedRel]）与解析（[_parsedRel]）共用这一份判定，
  /// 只是抛的类型不同。
  static String? _relProblem(String rel) {
    if (rel.isEmpty) return null;
    if (rel.contains(r'\')) return 'must use "/" separators';
    for (final String segment in rel.split('/')) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        return 'must be a normalized relative path (no leading "/", empty, '
            '"." or ".." segments)';
      }
    }
    return null;
  }

  /// 构造用：不合规抛 [ArgumentError]。
  static String _checkedRel(String rel) {
    final String? problem = _relProblem(rel);
    if (problem != null) throw ArgumentError.value(rel, 'rel', problem);
    return rel;
  }

  /// 解析用：不合规抛 [FormatException]。
  static String _parsedRel(String rel, String stored) {
    final String? problem = _relProblem(rel);
    if (problem != null) {
      throw FormatException('StoredPath: rel $problem', stored);
    }
    return rel;
  }

  @override
  String toString() => 'StoredPath(${encode()})';
}

/// 受管根下的路径：`fushi-root://<root.name>/<rel>`。
final class RootedPath extends StoredPath {
  /// 见 [StoredPath.inRoot]。
  RootedPath(this.root, String rel)
    : rel = StoredPath._checkedRel(rel),
      super._();

  /// 根。
  final StorageRootId root;

  /// 根下的相对路径（`/` 分隔；空串 = 根本身）。
  final String rel;

  @override
  String encode() => '${StoredPath.rootPrefix}${root.name}/$rel';

  @override
  bool operator ==(Object other) =>
      other is RootedPath && other.root == root && other.rel == rel;

  @override
  int get hashCode => Object.hash(RootedPath, root, rel);
}

/// 用户来源根下的路径：`fushi-src://<sourceId>/<rel>`。
final class SourcePath extends StoredPath {
  /// 见 [StoredPath.inSource]。
  SourcePath(this.sourceId, String rel)
    : rel = StoredPath._checkedRel(rel),
      super._() {
    if (sourceId <= 0) {
      throw ArgumentError.value(sourceId, 'sourceId', 'must be positive');
    }
  }

  /// `media_sources.id`。
  final int sourceId;

  /// 来源根下的相对路径（`/` 分隔；空串 = 来源根本身）。
  final String rel;

  @override
  String encode() => '${StoredPath.sourcePrefix}$sourceId/$rel';

  @override
  bool operator ==(Object other) =>
      other is SourcePath && other.sourceId == sourceId && other.rel == rel;

  @override
  int get hashCode => Object.hash(SourcePath, sourceId, rel);
}

/// 外部路径：`fushi-ext:<原样>`。同一台设备照常能打开，换根后不自动跟随。
final class ExternalPath extends StoredPath {
  /// 见 [StoredPath.external]。
  ExternalPath(this.absolute) : super._() {
    if (absolute.isEmpty) {
      throw ArgumentError.value(absolute, 'absolute', 'must not be empty');
    }
  }

  /// 原样保留的路径文本。
  final String absolute;

  @override
  String encode() => '${StoredPath.externalPrefix}$absolute';

  @override
  bool operator ==(Object other) =>
      other is ExternalPath && other.absolute == absolute;

  @override
  int get hashCode => Object.hash(ExternalPath, absolute);
}

/// 非文件系统 URI（`content://`、`http(s)://`、`smb://`…），原样。
final class UriPath extends StoredPath {
  /// 见 [StoredPath.uri]。
  UriPath(this.uri) : super._() {
    if (!StoredPath.looksLikeUri(uri)) {
      throw ArgumentError.value(
        uri,
        'uri',
        'not a non-Fushi "<scheme>://" URI',
      );
    }
  }

  /// 原样的 URI 文本。
  final String uri;

  @override
  String encode() => uri;

  @override
  bool operator ==(Object other) => other is UriPath && other.uri == uri;

  @override
  int get hashCode => Object.hash(UriPath, uri);
}

/// 编码 / JSON 路径值里读不出合法形态的**一个元素**（设计 §3.1「坏一条不坏整值」）：空串、
/// 不是字符串的 JSON 值、认得前缀但内容不合规的文本……[raw] 是库里这个元素的 JSON 原值，
/// 经模型读出、改别的元素 / 字段再写回时原样写回（[jsonValue]），不被抹掉也不被改写。
///
/// 它不指向任何文件：根注册表解析它恒抛 / 返回 null，读者走「文件不在」分支；起名字的文本是
/// 空串。只由路径值列的元素解码（`stored_path_values.dart`）构造；单值路径列
/// （[StoredPathConverter] / [OptionalStoredPathConverter]）拒绝写它——那些列的值整列合法
/// （v183 保证），把清单里读不出的元素抄进单值列是调用方的错。
final class UnreadablePath extends StoredPath {
  /// 见 [raw]。
  const UnreadablePath(this.raw) : super._();

  /// 库里这个元素的 JSON 原值（字符串、数字、null、对象……）。
  final Object? raw;

  /// 写回 JSON 时用的原值（即 [raw]）。
  Object? get jsonValue => raw;

  /// 字符串原值原样；其余是原值的 JSON 文本（诊断 / 比较用，不是合法的库内形态）。
  @override
  String encode() => switch (raw) {
    final String text => text,
    _ => jsonEncode(raw),
  };

  @override
  bool operator ==(Object other) =>
      other is UnreadablePath &&
      (other.raw is String) == (raw is String) &&
      other.encode() == encode();

  @override
  int get hashCode => Object.hash(UnreadablePath, raw is String, encode());
}

/// 单值路径列写入前的检查：[UnreadablePath] 只属于编码 / JSON 路径值的元素。
String _encodeForColumn(StoredPath value) => switch (value) {
  UnreadablePath() => throw ArgumentError.value(
    value.encode(),
    'value',
    'an unreadable path-value element cannot be stored in a single-path column',
  ),
  _ => value.encode(),
};

/// drift 列转换器：列里存 [StoredPath.encode] 的文本，读出时 [StoredPath.parse]。
///
/// 路径列改成 `text().map(const StoredPathConverter())()` 后，仓库写入只能传
/// [StoredPath]，绝对路径字符串在类型上写不进去（D2-core 接列）。
final class StoredPathConverter extends TypeConverter<StoredPath, String> {
  /// 唯一实例形态。
  const StoredPathConverter();

  @override
  StoredPath fromSql(String fromDb) => StoredPath.parse(fromDb);

  @override
  String toSql(StoredPath value) => _encodeForColumn(value);
}

/// NOT NULL 路径列上「空串 = 没有」的转换器（清单形态 `StoredPathShape.bareOrEmpty`）：
/// 列里空串读出为 null、null 写成空串，其余同 [StoredPathConverter]。
///
/// 只给沿用空串哨兵的 NOT NULL 列（`audiobooks.alignment_path` 对齐写入前的占位、
/// `galgames.workdir` 用 exe 所在目录……）：改成可空列要重建表，而空串在这些列上本来
/// 就是「没有」的既有约定。
final class OptionalStoredPathConverter
    extends TypeConverter<StoredPath?, String> {
  /// 唯一实例形态。
  const OptionalStoredPathConverter();

  @override
  StoredPath? fromSql(String fromDb) =>
      fromDb.isEmpty ? null : StoredPath.parse(fromDb);

  @override
  String toSql(StoredPath? value) =>
      value == null ? '' : _encodeForColumn(value);
}
