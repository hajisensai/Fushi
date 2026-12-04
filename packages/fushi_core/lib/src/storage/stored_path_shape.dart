/// 持久化值里**哪里**是路径（第 3 批 D2，设计 §3.1「清单」、§2.6 的 10 种
/// `PathValueShape`）：列与偏好值共用的一份形态描述。
///
/// 一个形态只回答「路径在值的哪个位置」，不管路径怎么换算：调用方给一个
/// [PathElementMapper]，形态把它套到值里的每个路径元素上。同一个形态因此三处共用：
///
/// - v183 `d2/*` 段：绝对路径 → `StoredPath` 文本（`StoredPathMapper.classify`）。
/// - 运行期写入边界：本机绝对路径 → `StoredPath` 文本（引擎 `rootRegistry.toStored`）。
/// - 偏好值的读取边界：`StoredPath` 文本 → 本机绝对路径（`rootRegistry.resolve`）。
///
/// 编码 / JSON 路径**列**运行期不再走这里的读取方向：它们的 Dart 侧是元素为
/// `StoredPath` 的类型化模型（`stored_path_values.dart`），解析在消费处逐元素做，
/// 本机解析不了的元素以 `StoredPath` 原样留在模型里、读改写不丢（BUG-5812）。
///
/// 纯 Dart，app 与无头服务端共用。
library;

import 'dart:convert';

import 'stored_path.dart';

/// 一个值里路径元素的位置（见库文档）。
sealed class PathValueShape {
  const PathValueShape();

  /// 把 [map] 套到 [value] 里的每个路径元素上，返回新值。空串原样（「没有」）。值本该是
  /// JSON 却解不开时抛 [FormatException]。
  String rewrite(String value, PathElementMapper map);
}

/// 整个值是一条路径。
final class BarePathShape extends PathValueShape {
  /// 唯一形态。
  const BarePathShape();

  @override
  String rewrite(String value, PathElementMapper map) =>
      value.isEmpty ? value : map.path(value);
}

/// 值是一个**根的定义**（下载根偏好 `download_save_root` 与它的历史），路径位置由 [inner]
/// 给出。根定义不能相对自己表达：换算时用不含 `downloads` 根的换算器（fushi_core
/// `rootDefinitionMapper`），否则「下载根 = fushi-root://downloads/」成了自指。
final class RootDefinitionShape extends PathValueShape {
  /// 见字段。
  const RootDefinitionShape(this.inner);

  /// 路径在值里的位置。
  final PathValueShape inner;

  @override
  String rewrite(String value, PathElementMapper map) =>
      inner.rewrite(value, map);
}

/// 字幕来源四态编码：`off:`、`embedded:<n>` 两个哨兵原样，其余是一条路径。
final class SubtitleSourceShape extends PathValueShape {
  /// 唯一形态。
  const SubtitleSourceShape();

  /// `off:` 哨兵（与 fushi_engine `SubtitleSource` 同值，冻结的持久化格式）。
  static const String offSentinel = 'off:';

  /// `embedded:<n>` 前缀（同上）。
  static const String embeddedPrefix = 'embedded:';

  @override
  String rewrite(String value, PathElementMapper map) {
    if (value.isEmpty ||
        value == offSentinel ||
        value.startsWith(embeddedPrefix)) {
      return value;
    }
    return map.path(value);
  }
}

/// 值是 JSON，路径元素的位置由 [node] 描述。
final class JsonPathShape extends PathValueShape {
  /// 见字段。
  const JsonPathShape(this.node);

  /// JSON 里路径的位置。
  final JsonPathNode node;

  @override
  String rewrite(String value, PathElementMapper map) {
    if (value.isEmpty) return value;
    final Object? decoded = jsonDecode(value);
    return jsonEncode(node.apply(decoded, map));
  }
}

/// JSON 值里路径的位置（[JsonPathShape] 的节点）。形状不符的子值原样保留（坏一条不坏整值）。
sealed class JsonPathNode {
  const JsonPathNode();

  /// 对 [value] 套用 [map]。
  Object? apply(Object? value, PathElementMapper map);
}

/// 这个 JSON 值本身是一条路径（字符串；空串原样）。
final class JsonPathString extends JsonPathNode {
  /// 唯一形态。
  const JsonPathString();

  @override
  Object? apply(Object? value, PathElementMapper map) =>
      value is String && value.isNotEmpty ? map.path(value) : value;
}

/// 这个 JSON 值是一条字幕来源四态编码（见 [SubtitleSourceShape]）。
final class JsonSubtitleSource extends JsonPathNode {
  /// 唯一形态。
  const JsonSubtitleSource();

  @override
  Object? apply(Object? value, PathElementMapper map) =>
      value is String ? const SubtitleSourceShape().rewrite(value, map) : value;
}

/// 这个 JSON 值是一个 `file://` URI（本地文件）或别的 URL（见 [PathElementMapper.fileUri]）。
final class JsonFileUri extends JsonPathNode {
  /// 唯一形态。
  const JsonFileUri();

  @override
  Object? apply(Object? value, PathElementMapper map) =>
      value is String && value.isNotEmpty ? map.fileUri(value) : value;
}

/// JSON 数组：每个元素按 [element] 处理。
final class JsonListOf extends JsonPathNode {
  /// 见字段。
  const JsonListOf(this.element);

  /// 元素的形态。
  final JsonPathNode element;

  @override
  Object? apply(Object? value, PathElementMapper map) {
    if (value is! List) {
      throw FormatException('expected a JSON array', '$value');
    }
    return <Object?>[for (final Object? e in value) element.apply(e, map)];
  }
}

/// JSON 对象：每个值按 [value] 处理（键不是路径）。
final class JsonMapValues extends JsonPathNode {
  /// 见字段。
  const JsonMapValues(this.value);

  /// 值的形态。
  final JsonPathNode value;

  @override
  Object? apply(Object? json, PathElementMapper map) {
    if (json is! Map) {
      throw FormatException('expected a JSON object', '$json');
    }
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> e in json.entries)
        '${e.key}': value.apply(e.value, map),
    };
  }
}

/// 同一个 JSON 值上依次套用 [nodes]（一个对象里有几个路径字段时：
/// `JsonAllOf([JsonField('a', …), JsonField('b', …)])`）。
final class JsonAllOf extends JsonPathNode {
  /// 见字段。
  const JsonAllOf(this.nodes);

  /// 依次套用的节点。
  final List<JsonPathNode> nodes;

  @override
  Object? apply(Object? value, PathElementMapper map) {
    Object? out = value;
    for (final JsonPathNode node in nodes) {
      out = node.apply(out, map);
    }
    return out;
  }
}

/// JSON 对象里的字段 [key] 按 [node] 处理；[whereKey] 给出时只在 `obj[whereKey] ==
/// whereValue` 的对象上处理。不是对象的值原样（数组里混了别的元素时不坏整值）。
final class JsonField extends JsonPathNode {
  /// 见字段。
  const JsonField(this.key, this.node, {this.whereKey, this.whereValue});

  /// 字段名。
  final String key;

  /// 字段值的形态。
  final JsonPathNode node;

  /// 条件字段名（null = 无条件）。
  final String? whereKey;

  /// 条件字段要等于的值。
  final Object? whereValue;

  @override
  Object? apply(Object? value, PathElementMapper map) {
    if (value is! Map || !value.containsKey(key)) return value;
    final String? where = whereKey;
    if (where != null && value[where] != whereValue) return value;
    return <String, Object?>{
      ...value.cast<String, Object?>(),
      key: node.apply(value[key], map),
    };
  }
}

/// 路径字符串的 JSON 数组（`audiobooks.audio_paths_json`、`srt_books` 的三列音频路径清单）。
const PathValueShape kPathListJsonShape = JsonPathShape(
  JsonListOf(JsonPathString()),
);

/// 字幕来源四态编码（`video_books.subtitle_source` 等）：只有「本地文件」那一态是路径。
const PathValueShape kSubtitleSourceShape = SubtitleSourceShape();

/// `video_books.playlist_json`：对象数组，每项的 `path` 是一条路径。
const PathValueShape kPlaylistJsonShape = JsonPathShape(
  JsonListOf(JsonField('path', JsonPathString())),
);

/// `media_open_history.snapshot_json`：`MediaItem` 快照，`imageUrl` 是 http(s) 地址或本地
/// 封面的 `file://` URI。
const PathValueShape kMediaSnapshotJsonShape = JsonPathShape(
  JsonField('imageUrl', JsonFileUri()),
);

/// 偏好值（`preferences.value` / `profile_settings.value`）上套用形态：值带
/// `PrefCodec` 类型标签（`s:` 字符串、`j:` 列表；低层直写的值没有标签），只改标签后面的
/// 正文，标签原样贴回。别的标签（`z:` / `b:` / `i:` / `d:`）不是路径，原样。
String rewritePrefPathValue(
  String raw,
  PathValueShape shape,
  PathElementMapper map,
) {
  if (raw.isEmpty) return raw;
  if (raw.length >= 2 && raw[1] == ':') {
    final String tag = raw[0];
    final String body = raw.substring(2);
    switch (tag) {
      case 's' || 'j':
        return body.isEmpty ? raw : '$tag:${shape.rewrite(body, map)}';
      case 'z' || 'b' || 'i':
        return raw;
      // `d:` 是浮点标签，也可能是没带标签的小写盘符路径（`d:\x`）：按能不能解成数判。
      case 'd' when double.tryParse(body) != null:
        return raw;
    }
  }
  return shape.rewrite(raw, map);
}

/// 路径元素怎么换算（见库文档）：[StoringPathElements]（写入 / 迁移）或
/// [ResolvingPathElements]（读取）。
abstract interface class PathElementMapper {
  /// 一个路径元素。
  String path(String value);

  /// 一个「`file://` URI 或别的 URL」元素：写入方向把 `file://` 里的路径换成逻辑路径
  /// 文本，读取方向把逻辑路径文本还原成 `file://` URI；http(s) 等原样。
  String fileUri(String value);
}

/// 写入 / 迁移方向：本机绝对路径（或 URI、或已是逻辑路径的文本）→ `StoredPath` 文本。
final class StoringPathElements implements PathElementMapper {
  /// [classify]：绝对路径 → [StoredPath]（`StoredPathMapper.classify` /
  /// `rootRegistry.toStored`）。
  const StoringPathElements(this.classify);

  /// 换算函数。
  final StoredPath Function(String value) classify;

  @override
  String path(String value) => classify(value).encode();

  @override
  String fileUri(String value) =>
      classify(FileUriPathCodec.filePathOf(value) ?? value).encode();
}

/// 读取方向：`StoredPath` 文本 → 本机绝对路径（[fileUri] 还原成 `file://` URI）。不是
/// Fushi 自有形态的值（URI）原样；解析不了（来源已删、宿主没有该根）的原样留着，调用方
/// 按「文件不在」处理。
final class ResolvingPathElements implements PathElementMapper {
  /// [resolve]：[StoredPath] → 本机路径，解析不了时 null（`rootRegistry.tryResolve`）。
  const ResolvingPathElements(this.resolve);

  /// 解析函数。
  final String? Function(StoredPath path) resolve;

  String? _resolved(String value) {
    if (!StoredPath.isFushiForm(value)) return null;
    final StoredPath stored;
    try {
      stored = StoredPath.parse(value);
    } on FormatException {
      return null;
    }
    return resolve(stored);
  }

  @override
  String path(String value) => _resolved(value) ?? value;

  @override
  String fileUri(String value) {
    final String? resolved = _resolved(value);
    return resolved == null ? value : FileUriPathCodec.fileUriOf(resolved);
  }
}

/// 库内形态之间的换算：值里每个 Fushi 自有形态的元素（`fushi-root://` / `fushi-src://` /
/// `fushi-ext:`）解析成 [StoredPath]、经 [map] 换成另一个 [StoredPath] 再编码回去；URI 等
/// 不是 Fushi 形态的元素、解不开的元素原样。全程不经根注册表，与此刻登记的根无关——给「换根
/// 但库里的值要按新根表重新表达」的改写用（数据根迁移、换下载根、散书合并）。
final class MappingStoredPathElements implements PathElementMapper {
  /// 见 [map]。
  const MappingStoredPathElements(this.map);

  /// 单个元素的换算。
  final StoredPath Function(StoredPath path) map;

  String _mapped(String value) {
    if (!StoredPath.isFushiForm(value)) return value;
    final StoredPath stored;
    try {
      stored = StoredPath.parse(value);
    } on FormatException {
      return value;
    }
    return map(stored).encode();
  }

  @override
  String path(String value) => _mapped(value);

  @override
  String fileUri(String value) => _mapped(value);
}

/// `file://` URI 与路径之间的换算：库 / 偏好里把本地封面存成 `file://<绝对路径>` 的值
/// （`media_open_history.snapshot_json` 的 `imageUrl`），逻辑路径化后存 `StoredPath`
/// 文本，读出时再还原成 `file://` URI。
abstract final class FileUriPathCodec {
  static final RegExp _windowsUriPath = RegExp(r'^/[A-Za-z]:/');
  static final RegExp _windowsPath = RegExp(r'^[A-Za-z]:[\\/]');

  /// `file://` URI 里的本机路径；不是 `file://` 或解不开时 null。
  static String? filePathOf(String value) {
    if (!value.startsWith('file://')) return null;
    final Uri? uri = Uri.tryParse(value);
    if (uri == null || uri.scheme != 'file') return null;
    try {
      return uri.toFilePath(windows: _windowsUriPath.hasMatch(uri.path));
    } on UnsupportedError {
      return null;
    }
  }

  /// 本机路径 [path] 的 `file://` URI（Windows 形路径按 Windows 规则编码）。
  static String fileUriOf(String path) => Uri.file(
    path,
    windows: _windowsPath.hasMatch(path) || path.startsWith(r'\\'),
  ).toString();
}
