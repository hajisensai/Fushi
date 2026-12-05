/// 编码 / JSON 路径列的类型化模型（第 3 批 D2，设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §3.1；BUG-5812 备注的根本解）。
///
/// 这些列的值里不止一条路径（路径清单、播放列表）或路径与别的状态共用一列（字幕来源四态、
/// 打开历史快照）。它们的 Dart 类型直接是元素为 [StoredPathElement] 的模型：库里的逻辑路径原样
/// 读进模型、原样写回，**不在读出时换成本机路径**。把元素变成本机文件路径的仍只有根注册表
/// （`rootRegistry.resolve` / `tryResolve` / `localPathOrEmpty`），解析不了就是解析不了——
/// 没有「解析不了的元素保留逻辑路径文本」的回退，读者拿 null / 空串走「文件不在」分支；经
/// 模型改别的字段写回时元素仍是库里原来的 [StoredPath]，本机解析不了的值不会被抹掉。
///
/// 每个转换器带清单里的形态（[PathValueColumnConverter.shape]）：库内文本与按形态换算出的
/// 文本是同一份格式（v183 `d2/*` 段、裸 SQL 写口 `storeRawPathColumns`、换根改写都按形态
/// 直接改库内文本），结构守卫 `stored_path_inventory_guard_test.dart` 断言两者一致。
///
/// 坏一条不坏整值（与 `stored_path_shape.dart` 的 [JsonPathNode] 同口径）：值里**一个元素**
/// 读不出合法的库内形态（空串、不是字符串、缺 `path` 的条目、字幕文件文本坏……）时，只这一个
/// 元素读成 [UnreadablePathElement] 并计数（[PathValueReadDiagnostics]），下标不变，写回时原文原样写回；
/// 只有**整值**解不开（坏 JSON、顶层不是数组 / 对象）才读成「没有」（null / 空模型）并计数。
/// [UnreadablePathElement] 不是 [StoredPath]：从元素取路径去开文件、比身份、写单值列都要先
/// 解包（模式匹配或 [StoredPathElement.readable]），坏元素在类型上进不了那些 API。
///
/// 纯 Dart，app 与无头服务端共用。
library;

import 'dart:convert';

import 'package:drift/drift.dart' show TypeConverter;
import 'package:fushi_subtitle_ref/fushi_subtitle_ref.dart';
import 'package:meta/meta.dart' show immutable, visibleForTesting;

import '../utils/fushi_debug_print.dart';
import 'stored_path.dart';
import 'stored_path_shape.dart';

/// 编码 / JSON 路径列的转换器：带列值里路径元素的位置（清单形态）。
abstract interface class PathValueColumnConverter {
  /// 值里路径的位置（与 `stored_path_inventory.dart` 里本列的形态相同）。
  PathValueShape get shape;
}

/// 读取边界上容忍的坏值的计数（只增不减，诊断用）。
///
/// 读出方向遇到库里解不开的路径值（v183 `d2/*` 段已把它们计进 `detail_json` 原样保留）时
/// 整值读成「没有」、单个元素读成 [UnreadablePathElement]，但**不静默**：每次计一笔、打一行诊断。
abstract final class PathValueReadDiagnostics {
  static int _undecodable = 0;

  /// 读出方向遇到的解不开的值的次数。
  static int get undecodable => _undecodable;

  /// 记一笔：[what] 是值的种类（列模型 / 形态名），[cause] 是解不开的原因。
  static void record(String what, Object cause) {
    _undecodable++;
    fushiDebugPrint(
      'PathValueReadDiagnostics: undecodable $what '
      '($cause); total $_undecodable',
    );
  }

  /// 归零（测试用）。
  @visibleForTesting
  static void reset() => _undecodable = 0;
}

/// 路径值里一个路径元素：合法的库内形态读成对应的 [StoredPath]，否则读成保留原文的
/// [UnreadablePathElement] 并计数（[what] 是值的种类）。
StoredPathElement _elementOf(Object? value, String what) {
  if (value is String) {
    try {
      return StoredPath.parse(value);
    } on FormatException catch (e) {
      PathValueReadDiagnostics.record('$what element', e.message);
      return UnreadablePathElement(value);
    }
  }
  PathValueReadDiagnostics.record(
    '$what element',
    'expected a stored path string, got ${value.runtimeType}',
  );
  return UnreadablePathElement(value);
}

// ── 路径清单 ─────────────────────────────────────────────────────────

/// 路径清单列（`audiobooks.audio_paths_json`、`srt_books` 的三列音频路径清单）：JSON 数组，
/// 每个元素是一条 [StoredPath] 的文本形态（读不出的是 [UnreadablePathElement]）。NULL / 空串
/// 读成 null（没有清单）。
final class StoredPathListConverter
    extends TypeConverter<List<StoredPathElement>?, String?>
    implements PathValueColumnConverter {
  /// 唯一形态。
  const StoredPathListConverter();

  @override
  PathValueShape get shape => kPathListJsonShape;

  /// 解码库内文本；整值解不开（坏 JSON、顶层不是数组）时抛 [FormatException]，单个元素
  /// 读不出时该元素是 [UnreadablePathElement]。
  static List<StoredPathElement> decode(String stored) {
    final Object? decoded = jsonDecode(stored);
    if (decoded is! List) {
      throw FormatException('expected a JSON array', stored);
    }
    return fromJsonValues(decoded);
  }

  /// 库内文本（[decode] 的逆）。
  static String encode(List<StoredPathElement> paths) =>
      jsonEncode(toJsonValues(paths));

  /// 已解开的 JSON 数组 → 清单（[decode] 去掉 JSON 文本那一层；操作记录等把清单嵌进
  /// 别的 JSON 时用）。读不出的元素是 [UnreadablePathElement]。
  static List<StoredPathElement> fromJsonValues(List<Object?> values) =>
      List<StoredPathElement>.unmodifiable(<StoredPathElement>[
        for (final Object? element in values) _elementOf(element, 'path list'),
      ]);

  /// [fromJsonValues] 的逆：每个元素的 JSON 值（[UnreadablePathElement] 是库里的原值）。
  static List<Object?> toJsonValues(List<StoredPathElement> paths) => <Object?>[
    for (final StoredPathElement p in paths) p.jsonValue,
  ];

  @override
  List<StoredPathElement>? fromSql(String? fromDb) {
    if (fromDb == null || fromDb.isEmpty) return null;
    try {
      return decode(fromDb);
    } on FormatException catch (e) {
      PathValueReadDiagnostics.record('path list', e.message);
      return null;
    }
  }

  @override
  String? toSql(List<StoredPathElement>? value) =>
      value == null ? null : encode(value);
}

// ── 字幕来源 ─────────────────────────────────────────────────────────

/// 字幕来源（`video_books.subtitle_source`、`video_playback_settings.secondary_subtitle`）的
/// 库内模型，由运行时身份 [SubtitleTrackRef]（`package:fushi_subtitle_ref`）派生，只有两态：
///
/// - [StoredSubtitleFile]：本地字幕文件，路径是逻辑路径元素（本机解析不了 / 文本坏时是保留原文
///   的 [UnreadablePathElement]，有来源、本机给不出文件；原文原样写回）。
/// - [StoredSubtitleNonPath]：其余一切（关闭、内嵌轨、互联 host 外挂、历史畸形值），原样持有
///   那个 [SubtitleTrackRef]——它们不是路径，换根 / 判根不碰。
///
/// 列为 NULL 表示「从未选过 / 无偏好」（与关闭是两态），**只**表示这个。
///
/// 文本编码只由 [SubtitleTrackRefCodec] 解释（BUG-5840 / BUG-5861）：本类型与 wire 类型的
/// 换算点只有 [StoredSubtitleSource.parse] / [StoredSubtitleSource.fromTrackRef] /
/// [StoredSubtitleSource.toTrackRef] 三处，新增一种字幕来源只在 codec 里加一个分支。
@immutable
sealed class StoredSubtitleSource {
  const StoredSubtitleSource._();

  /// 用户显式关闭字幕。
  static const StoredSubtitleSource off = StoredSubtitleNonPath(
    SubtitleTrackOff(),
  );

  /// 内嵌轨（`-map 0:s:<streamIndex>`）。
  factory StoredSubtitleSource.embedded(int streamIndex) =>
      StoredSubtitleNonPath(SubtitleTrackEmbedded(streamIndex));

  /// 本地字幕文件。
  factory StoredSubtitleSource.file(StoredPath path) = StoredSubtitleFile;

  /// 解析库内文本（不抛）：本地文件那一态不是合法的 [StoredPath] 文本时，路径是保留原文的
  /// [UnreadablePathElement]（计一笔诊断）。纯空白（codec 判「无偏好」，转换器只把 NULL /
  /// 空串读成 null）读成原样保留的 [SubtitleTrackUnrecognized]。
  static StoredSubtitleSource parse(String stored) =>
      switch (SubtitleTrackRef.parse(stored)) {
        null => StoredSubtitleNonPath(SubtitleTrackUnrecognized(stored)),
        SubtitleTrackFile(:final String path) => StoredSubtitleFile(
          _elementOf(path, 'subtitle source'),
        ),
        final SubtitleTrackRef ref => StoredSubtitleNonPath(ref),
      };

  /// 运行时身份 → 库内模型：文件那一态经 [toStored] 判根（引擎写入边界
  /// `rootRegistry.toStored`），别的态原样。
  static StoredSubtitleSource fromTrackRef(
    SubtitleTrackRef ref,
    StoredPath Function(String localPath) toStored,
  ) => switch (ref) {
    SubtitleTrackFile(:final String path) => StoredSubtitleFile(toStored(path)),
    _ => StoredSubtitleNonPath(ref),
  };

  /// 库内模型 → 运行时身份：文件那一态经 [resolve] 解析成本机路径（`rootRegistry
  /// .tryResolveElement`），解析不了时 null（调用方按「文件不在」处理）。
  SubtitleTrackRef? toTrackRef(
    String? Function(StoredPathElement path) resolve,
  ) => switch (this) {
    StoredSubtitleNonPath(:final SubtitleTrackRef ref) => ref,
    StoredSubtitleFile(:final StoredPathElement path) => switch (resolve(
      path,
    )) {
      final String local => SubtitleTrackFile(local),
      null => null,
    },
  };

  /// 库内文本（[parse] 的逆）。
  String encode();

  /// 本地字幕文件那一态的路径元素；别的态 null。
  StoredPathElement? get filePath => switch (this) {
    StoredSubtitleFile(:final StoredPathElement path) => path,
    StoredSubtitleNonPath() => null,
  };

  @override
  String toString() => 'StoredSubtitleSource(${encode()})';
}

/// 不是路径的字幕来源：关闭、内嵌轨、互联 host 外挂、历史畸形值（[ref] 不会是
/// [SubtitleTrackFile]）。
final class StoredSubtitleNonPath extends StoredSubtitleSource {
  /// 见 [ref]。
  const StoredSubtitleNonPath(this.ref)
    : assert(ref is! SubtitleTrackFile, 'a subtitle file is a StoredPath'),
      super._();

  /// 运行时身份。
  final SubtitleTrackRef ref;

  @override
  String encode() => ref.persisted;

  @override
  bool operator ==(Object other) =>
      other is StoredSubtitleNonPath && other.ref == ref;

  @override
  int get hashCode => Object.hash(StoredSubtitleNonPath, ref);
}

/// 本地字幕文件。
final class StoredSubtitleFile extends StoredSubtitleSource {
  /// 见 [path]。
  const StoredSubtitleFile(this.path) : super._();

  /// 字幕文件的逻辑路径；库里的文本读不出合法形态时是保留原文的 [UnreadablePathElement]
  /// （有来源、本机给不出文件）。
  final StoredPathElement path;

  /// 库内文本：可读路径是它的文本形态，不可读元素是库里的原文（字幕来源列的元素恒为字符串）。
  @override
  String encode() => switch (path) {
    final StoredPath p => p.encode(),
    final UnreadablePathElement bad => bad.rawText,
  };

  @override
  bool operator ==(Object other) =>
      other is StoredSubtitleFile && other.path == path;

  @override
  int get hashCode => Object.hash(StoredSubtitleFile, path);
}

/// 字幕来源列的转换器。NULL / 空串读成 null（无偏好）；非空文本一律读成某一态（本地文件读不出
/// 路径时是带 [UnreadablePathElement] 的 [StoredSubtitleFile]），坏值不读成「无偏好」。
final class StoredSubtitleSourceConverter
    extends TypeConverter<StoredSubtitleSource?, String?>
    implements PathValueColumnConverter {
  /// 唯一形态。
  const StoredSubtitleSourceConverter();

  @override
  PathValueShape get shape => kSubtitleSourceShape;

  @override
  StoredSubtitleSource? fromSql(String? fromDb) =>
      fromDb == null || fromDb.isEmpty
      ? null
      : StoredSubtitleSource.parse(fromDb);

  @override
  String? toSql(StoredSubtitleSource? value) => value?.encode();
}

// ── 播放列表 ─────────────────────────────────────────────────────────

/// `video_books.playlist_json` 的一集：标题与视频的逻辑路径。
///
/// 从库里读出的条目带着库里的 JSON 原值（[StoredPlaylistEntry.fromJson]），写回时原样写回：
/// 条目里别的字段（v182 遗留、恒为 0 的 `positionMs` 等）、键序都不变；读不出路径的条目
/// （不是对象、缺 `path`、`path` 不是合法的库内形态）[path] 是 [UnreadablePathElement]，同样原样
/// 写回。代码新建的条目（[StoredPlaylistEntry.new]）只有 `title` 与 `path`——逐集播放进度在
/// `video_progress` 表（v183 H1），不在这一列。
@immutable
final class StoredPlaylistEntry {
  /// 新条目。
  const StoredPlaylistEntry({
    required this.title,
    required StoredPath this.path,
  }) : _read = false,
       _stored = null;

  const StoredPlaylistEntry._read({
    required this.title,
    required this.path,
    required Object? stored,
  }) : _read = true,
       _stored = stored;

  /// 读一个库里的 JSON 元素；读不出路径时 [path] 是 [UnreadablePathElement]（不抛）。
  factory StoredPlaylistEntry.fromJson(Object? json) {
    if (json is! Map) {
      PathValueReadDiagnostics.record(
        'playlist entry',
        'expected a JSON object, got ${json.runtimeType}',
      );
      return StoredPlaylistEntry._read(
        title: '',
        path: UnreadablePathElement(json),
        stored: json,
      );
    }
    final Object? title = json['title'];
    return StoredPlaylistEntry._read(
      title: title is String ? title : '',
      path: _elementOf(json['path'], 'playlist entry'),
      stored: json,
    );
  }

  /// 标题。
  final String title;

  /// 视频的逻辑路径；读不出时 [UnreadablePathElement]（取路径前先解包）。
  final StoredPathElement path;

  /// 是不是从库里读出的条目（[_stored] 有效）。
  final bool _read;

  /// 从库里读出时库里的 JSON 原值。
  final Object? _stored;

  /// 只换路径的副本（搬文件 / 改名后跟着改库）。读出的条目里别的字段与键序原样保留，只把
  /// `path` 换成 [next]；库里那一集不是 JSON 对象时（读不出的坏值）副本是新条目。
  StoredPlaylistEntry withPath(StoredPath next) => switch (_stored) {
    final Map<Object?, Object?> stored when _read => StoredPlaylistEntry._read(
      title: title,
      path: next,
      stored: <Object?, Object?>{...stored, 'path': next.encode()},
    ),
    _ => StoredPlaylistEntry(title: title, path: next),
  };

  /// 写回的 JSON 值：读出的条目是库里的原值，新条目是 `{title, path}`。
  Object? toJson() => _read
      ? _stored
      : <String, Object?>{'title': title, 'path': path.jsonValue};

  @override
  bool operator ==(Object other) =>
      other is StoredPlaylistEntry &&
      other.title == title &&
      other.path == path &&
      jsonEncode(other.toJson()) == jsonEncode(toJson());

  @override
  int get hashCode => Object.hash(title, path, jsonEncode(toJson()));

  @override
  String toString() => 'StoredPlaylistEntry($title, $path)';
}

/// 播放列表列的转换器。NULL / 空串读成 null（单视频）。
final class StoredPlaylistConverter
    extends TypeConverter<List<StoredPlaylistEntry>?, String?>
    implements PathValueColumnConverter {
  /// 唯一形态。
  const StoredPlaylistConverter();

  @override
  PathValueShape get shape => kPlaylistJsonShape;

  /// 解码库内文本；整值解不开（坏 JSON、顶层不是数组）时抛 [FormatException]，单集读不出
  /// 路径时该集的 [StoredPlaylistEntry.path] 是 [UnreadablePathElement]（下标不变：集号按它排）。
  static List<StoredPlaylistEntry> decode(String stored) {
    final Object? decoded = jsonDecode(stored);
    if (decoded is! List) {
      throw FormatException('expected a JSON array', stored);
    }
    return List<StoredPlaylistEntry>.unmodifiable(<StoredPlaylistEntry>[
      for (final Object? element in decoded)
        StoredPlaylistEntry.fromJson(element),
    ]);
  }

  /// 库内文本（[decode] 的逆）。
  static String encode(List<StoredPlaylistEntry> entries) => jsonEncode(
    <Object?>[for (final StoredPlaylistEntry e in entries) e.toJson()],
  );

  @override
  List<StoredPlaylistEntry>? fromSql(String? fromDb) {
    if (fromDb == null || fromDb.isEmpty) return null;
    try {
      return decode(fromDb);
    } on FormatException catch (e) {
      PathValueReadDiagnostics.record('playlist', e.message);
      return null;
    }
  }

  @override
  String? toSql(List<StoredPlaylistEntry>? value) =>
      value == null ? null : encode(value);
}

// ── 打开历史快照 ─────────────────────────────────────────────────────

/// `media_open_history.snapshot_json`：`MediaItem` 快照里列化字段以外的展示 / 重开载荷。
/// 封面 `imageUrl`（http(s) 地址或本地封面）单独成 [image]：本地封面是逻辑路径，远端地址是
/// [UriPath]；其余字段 [fields] 原样（不含 `imageUrl`）。
@immutable
final class MediaOpenSnapshot {
  /// 见字段。[fields] 里的 `imageUrl` 键被忽略（封面只经 [image]）。
  MediaOpenSnapshot({required Map<String, Object?> fields, this.image})
    : fields = Map<String, Object?>.unmodifiable(
        <String, Object?>{...fields}..remove(imageUrlKey),
      );

  /// 空快照。
  static final MediaOpenSnapshot empty = MediaOpenSnapshot(
    fields: const <String, Object?>{},
  );

  /// 封面字段名（冻结的持久化格式）。
  static const String imageUrlKey = 'imageUrl';

  /// 解码库内文本；解不开时抛 [FormatException]。
  factory MediaOpenSnapshot.decode(String stored) {
    final Object? decoded = jsonDecode(stored);
    if (decoded is! Map) {
      throw FormatException('expected a JSON object', stored);
    }
    final Map<String, Object?> fields = decoded.cast<String, Object?>();
    return MediaOpenSnapshot(fields: fields, image: _imageOf(fields));
  }

  /// 没有封面（缺键）null；封面读不出合法形态（空串、不是字符串、坏文本）是保留原文的
  /// [UnreadablePathElement]（计一笔，写回原样），不连累整条快照的其余字段。
  ///
  /// 空串是「空」不是坏值：读成不计数的 [UnreadablePathElement]（照样不指向文件），写回仍是
  /// 空串。
  static StoredPathElement? _imageOf(Map<String, Object?> fields) =>
      switch (fields[imageUrlKey]) {
        null when !fields.containsKey(imageUrlKey) => null,
        '' => const UnreadablePathElement(''),
        final Object? image => _elementOf(image, 'media snapshot image'),
      };

  /// 其余字段（不含 `imageUrl`）。
  final Map<String, Object?> fields;

  /// 封面：本地封面的逻辑路径或远端地址（[UriPath]）；读不出时 [UnreadablePathElement]；没有
  /// 封面 null。
  final StoredPathElement? image;

  /// 库内文本（[MediaOpenSnapshot.decode] 的逆）。
  String encode() => jsonEncode(<String, Object?>{
    ...fields,
    if (image case final StoredPathElement image) imageUrlKey: image.jsonValue,
  });

  @override
  bool operator ==(Object other) =>
      other is MediaOpenSnapshot && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;
}

/// 打开历史快照列的转换器。空串读成空快照。
///
/// 库里的空串与 `{}` 等价（都是空快照）：空快照写回一律是 `{}`——列的默认值就是 `{}`
/// （`tables.dart` 的 `snapshotJson`），没有写口写空串，读到空串（手工改库等）按空快照对待。
/// 所以空串读改写后变成 `{}` 不是数据变化；读改写对 `{}` 与非空快照逐字一致。
final class MediaOpenSnapshotConverter
    extends TypeConverter<MediaOpenSnapshot, String>
    implements PathValueColumnConverter {
  /// 唯一形态。
  const MediaOpenSnapshotConverter();

  @override
  PathValueShape get shape => kMediaSnapshotJsonShape;

  @override
  MediaOpenSnapshot fromSql(String fromDb) {
    if (fromDb.isEmpty) return MediaOpenSnapshot.empty;
    try {
      return MediaOpenSnapshot.decode(fromDb);
    } on FormatException catch (e) {
      PathValueReadDiagnostics.record('media snapshot', e.message);
      return MediaOpenSnapshot.empty;
    }
  }

  @override
  String toSql(MediaOpenSnapshot value) => value.encode();
}
