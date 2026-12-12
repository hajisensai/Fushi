/// 逻辑路径值类型 [StoredPath]（架构重构第 3 批 D2，设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §3.1）。
///
/// 库与偏好里「指向一个文件 / 目录」的值不再存绝对路径，而存四种形态之一：
///
/// | 形态 | 文本 | 含义 |
/// |---|---|---|
/// | [RootedPath] | `fushi-root://<根 id>/<rel>` | 受管根（[StorageRootId]）下的相对路径 |
/// | [SourcePath] | `fushi-src://<media_sources.id>/<rel>` | 用户来源根下的相对路径 |
/// | [ExternalPath] | `fushi-ext:<绝对路径规范形>` | 落不进任何根的外部路径（[canonicalExternalPath]） |
/// | [UriPath] | `content://…`、`http(s)://…`、`smb://…` 原样 | 不是本机文件系统路径 |
///
/// 编码 / JSON 路径值（路径清单、播放列表、打开历史快照、字幕来源）的**元素**是
/// [StoredPathElement]：要么是一条上面四种形态之一的 [StoredPath]，要么是库里读不出合法形态的
/// [UnreadablePathElement]（空串、不是字符串……，原文原样保留、原样写回，不指向任何文件）。
/// [UnreadablePathElement] **不是** [StoredPath]：单值路径列、按值比较（`equalsValue` /
/// `isInValues`）、以 [StoredPath] 为键的缓存在类型上就收不到它，从元素取路径必须显式解包
/// （`switch` / [StoredPathElement.readable]）。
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
import 'package:fushi_failures/fushi_failures.dart' show ContractError;
import 'package:path/path.dart' as p;

import 'storage_root_id.dart';

/// 编码 / JSON 路径值里的一个路径元素：可读的 [StoredPath]，或读不出合法形态的
/// [UnreadablePathElement]。
///
/// 只在路径值模型（`stored_path_values.dart`）里出现。拿它开文件 / 比身份 / 写单值列前必须先
/// 解包成 [StoredPath]（模式匹配或 [readable]）；不可读元素在类型上进不了这些 API。
sealed class StoredPathElement {
  const StoredPathElement._();

  /// 可读时是这条 [StoredPath]，不可读时 null。
  StoredPath? get readable => switch (this) {
    final StoredPath path => path,
    UnreadablePathElement() => null,
  };

  /// 写回 JSON 时的值：[StoredPath] 是库内文本，[UnreadablePathElement] 是库里的原值。
  Object? get jsonValue;
}

/// 逻辑路径。构造只能经下面四个工厂或 [StoredPath.parse]，每种形态在构造期校验。
sealed class StoredPath extends StoredPathElement {
  const StoredPath._() : super._();

  /// 受管根 [root] 下的 [rel]。
  factory StoredPath.inRoot(StorageRootId root, String rel) = RootedPath;

  /// 用户来源（`media_sources.id` = [sourceId]）根下的 [rel]。
  factory StoredPath.inSource(int sourceId, String rel) = SourcePath;

  /// 落不进任何根的外部路径 [absolute]（收成规范形，[canonicalExternalPath]）。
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
  /// 违规抛 [ContractError]（那是调用方的编程错误；值来自外部时先经 [isValidRel] 判）。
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

  @override
  Object? get jsonValue => encode();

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

  /// [rel] 能不能作 [RootedPath] / [SourcePath] 的相对路径（见 [_relProblem]）。由外部值
  /// 拼出 `rel` 的调用方构造前先判，构造器的违规是编程错误。
  static bool isValidRel(String rel) => _relProblem(rel) == null;

  /// 构造用：不合规抛 [ContractError]（调用方违约）。
  static String _checkedRel(String rel) {
    final String? problem = _relProblem(rel);
    if (problem != null) throw ContractError.value(rel, 'rel', problem);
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
      throw ContractError.value(sourceId, 'sourceId', 'must be positive');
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

/// 外部路径：`fushi-ext:<规范形>`。同一台设备照常能打开，换根后不自动跟随。
///
/// 路径文本在构造时一律收成**规范形**（[canonicalExternalPath]，v187，BUG-5878）：同一个
/// 文件不论写入方给的是反斜杠 / 正斜杠 / 带 `.` 段哪种写法，都只有一个 [ExternalPath]、
/// 一种库内文本——按路径认身份的等值查（`video_books(video_path)` 索引）只查一种写法。
/// 从库里读回的旧写法（v187 之前、或旧版对端发来的）在 [StoredPath.parse] 时同样收成规范形；
/// v187 把库里存量的值整体改写过一次。
final class ExternalPath extends StoredPath {
  /// 见 [StoredPath.external]。
  ExternalPath(String absolute)
    : absolute = canonicalExternalPath(absolute),
      super._() {
    if (absolute.isEmpty) {
      throw ContractError.value(absolute, 'absolute', 'must not be empty');
    }
  }

  /// 规范形的路径文本（[canonicalExternalPath]）。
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
      throw ContractError.value(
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
/// 它不是 [StoredPath]，不指向任何文件：读者拿不到路径，走「文件不在」分支；起名字的文本是
/// 空串。只由路径值的元素解码（`stored_path_values.dart`）构造。
final class UnreadablePathElement extends StoredPathElement {
  /// 见 [raw]。
  const UnreadablePathElement(this.raw) : super._();

  /// 库里这个元素的 JSON 原值（字符串、数字、null、对象……）。
  final Object? raw;

  @override
  Object? get jsonValue => raw;

  /// 诊断 / 比较用的文本：字符串原值原样，其余是原值的 JSON 文本（不是合法的库内形态）。
  String get rawText => switch (raw) {
    final String text => text,
    _ => jsonEncode(raw),
  };

  @override
  bool operator ==(Object other) =>
      other is UnreadablePathElement &&
      (other.raw is String) == (raw is String) &&
      other.rawText == rawText;

  @override
  int get hashCode =>
      Object.hash(UnreadablePathElement, raw is String, rawText);

  @override
  String toString() => 'UnreadablePathElement($rawText)';
}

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
  String toSql(StoredPath value) => value.encode();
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
  String toSql(StoredPath? value) => value == null ? '' : value.encode();
}

final RegExp _windowsDriveAbsolute = RegExp(r'^[A-Za-z]:[\\/]');

/// 根外路径 [raw] 的规范形（[ExternalPath] 的库内文本，持久化格式，v187 冻结）。
///
/// 只做**不改变指向**的字符串归一，按路径自己的形态判、不看本机平台（备份 / 同步带来的
/// 可能是别的平台的路径），幂等：
///
/// - Windows 形（盘符 `X:\` / `X:/`，或 UNC `\\server\share`、`//server/share`）：
///   [p.windows.normalize]——分隔符统一成反斜杠（Windows 的原生写法，选择器 / 目录枚举 /
///   `p.join` 在 Windows 上给的就是它，`resolve(classify(x)) == x` 对原生写法成立）、去
///   `.` / `..` 段与重复分隔符、去尾分隔符。**不折大小写**：与 `normalizeVideoPath` /
///   `externalVideoBookUid` 的身份口径一致（大小写不同的两种写法历来算两个文件）。
///   扩展长度前缀（`\\?\`、`\\.\`）原样：那是 Win32 的字面路径，归一会改变含义。
/// - POSIX 绝对路径（`/` 开头）：[p.posix.normalize]，再把 iOS / macOS 的
///   `/private/var/…` 收成 `/var/…`（`/var` 是指向 `/private/var` 的链接，与
///   `StoredPathMapper` 判根同一归一）。
/// - 其余（相对路径、裸文件名）：原样——不是绝对路径，没有可归一的形态。
///
/// `//server/share` 按 UNC 处理而不按 POSIX：POSIX 归一会把开头的 `//` 并成 `/`，把一个
/// Windows 网络路径改成本机根下的另一条路径。
String canonicalExternalPath(String raw) {
  if (raw.startsWith(r'\\?\') || raw.startsWith(r'\\.\')) return raw;
  final bool unc =
      raw.startsWith(r'\\') ||
      (raw.length > 2 && raw.startsWith('//') && raw[2] != '/');
  if (unc || _windowsDriveAbsolute.hasMatch(raw)) {
    // 先统一成反斜杠：[p.windows] 只把 `\\` 开头认成 UNC 根，`//server` 会被当成当前盘根下
    // 的 `\server`。
    return p.windows.normalize(raw.replaceAll('/', r'\'));
  }
  if (!raw.startsWith('/')) return raw;
  final String text = p.posix.normalize(raw);
  return text.startsWith('/private/var/')
      ? text.substring('/private'.length)
      : text;
}
