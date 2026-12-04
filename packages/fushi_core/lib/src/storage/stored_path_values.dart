/// 编码 / JSON 路径列的类型化模型（第 3 批 D2，设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §3.1；BUG-5812 备注的根本解）。
///
/// 这些列的值里不止一条路径（路径清单、播放列表）或路径与别的状态共用一列（字幕来源四态、
/// 打开历史快照）。它们的 Dart 类型直接是元素为 [StoredPath] 的模型：库里的逻辑路径原样
/// 读进模型、原样写回，**不在读出时换成本机路径**。把元素变成本机文件路径的仍只有根注册表
/// （`rootRegistry.resolve` / `tryResolve` / `localPathOrEmpty`），解析不了就是解析不了——
/// 没有「解析不了的元素保留逻辑路径文本」的回退，读者拿 null / 空串走「文件不在」分支；经
/// 模型改别的字段写回时元素仍是库里原来的 [StoredPath]，本机解析不了的值不会被抹掉。
///
/// 每个转换器带清单里的形态（[PathValueColumnConverter.shape]）：库内文本与按形态换算出的
/// 文本是同一份格式（v183 `d2/*` 段、裸 SQL 写口 `storeRawPathColumns`、换根改写都按形态
/// 直接改库内文本），结构守卫 `stored_path_inventory_guard_test.dart` 断言两者一致。
///
/// 读出方向遇到整值解不开（坏 JSON、元素不是合法的库内形态）时读成「没有」（null / 空模型）
/// 并计数（[PathValueReadDiagnostics]）：v183 已把这类值原样保留，它们在改写前后一样读不出来。
///
/// 纯 Dart，app 与无头服务端共用。
library;

import 'dart:convert';

import 'package:drift/drift.dart' show TypeConverter;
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
/// 读成「没有」，但**不静默**：每次计一笔、打一行诊断。
abstract final class PathValueReadDiagnostics {
  static int _undecodable = 0;

  /// 读出方向遇到的解不开的值的次数。
  static int get undecodable => _undecodable;

  /// 记一笔：[what] 是值的种类（列模型 / 形态名），[cause] 是解不开的原因。
  static void record(String what, Object cause) {
    _undecodable++;
    fushiDebugPrint(
      'PathValueReadDiagnostics: undecodable $what value read as absent '
      '($cause); total $_undecodable',
    );
  }

  /// 归零（测试用）。
  @visibleForTesting
  static void reset() => _undecodable = 0;
}

StoredPath _parseElement(Object? value) {
  if (value is! String) {
    throw FormatException('expected a stored path string', '$value');
  }
  return StoredPath.parse(value);
}

// ── 路径清单 ─────────────────────────────────────────────────────────

/// 路径清单列（`audiobooks.audio_paths_json`、`srt_books` 的三列音频路径清单）：JSON 数组，
/// 每个元素是一条 [StoredPath] 的文本形态。NULL / 空串读成 null（没有清单）。
final class StoredPathListConverter
    extends TypeConverter<List<StoredPath>?, String?>
    implements PathValueColumnConverter {
  /// 唯一形态。
  const StoredPathListConverter();

  @override
  PathValueShape get shape => kPathListJsonShape;

  /// 解码库内文本；解不开时抛 [FormatException]。
  static List<StoredPath> decode(String stored) {
    final Object? decoded = jsonDecode(stored);
    if (decoded is! List) {
      throw FormatException('expected a JSON array', stored);
    }
    return List<StoredPath>.unmodifiable(decoded.map(_parseElement));
  }

  /// 库内文本（[decode] 的逆）。
  static String encode(List<StoredPath> paths) =>
      jsonEncode(<String>[for (final StoredPath p in paths) p.encode()]);

  @override
  List<StoredPath>? fromSql(String? fromDb) {
    if (fromDb == null || fromDb.isEmpty) return null;
    try {
      return decode(fromDb);
    } on FormatException catch (e) {
      PathValueReadDiagnostics.record('path list', e.message);
      return null;
    }
  }

  @override
  String? toSql(List<StoredPath>? value) =>
      value == null ? null : encode(value);
}

// ── 字幕来源四态 ─────────────────────────────────────────────────────

/// 字幕来源（`video_books.subtitle_source`、`video_playback_settings.secondary_subtitle`）：
/// 用户显式关闭 [StoredSubtitleOff]、内嵌轨 [StoredSubtitleEmbedded]、本地字幕文件
/// [StoredSubtitleFile]。列为 NULL 表示「从未选过 / 无偏好」（与关闭是两态）。
///
/// 文本形态冻结：`off:`、`embedded:<n>`、其余是 [StoredPath] 文本（只有本地文件那一态是路径，
/// 与 [SubtitleSourceShape] 同口径）。
@immutable
sealed class StoredSubtitleSource {
  const StoredSubtitleSource._();

  /// 用户显式关闭字幕。
  static const StoredSubtitleSource off = StoredSubtitleOff._();

  /// 内嵌轨（`-map 0:s:<streamIndex>`）。
  factory StoredSubtitleSource.embedded(int streamIndex) =>
      StoredSubtitleEmbedded('$streamIndex');

  /// 本地字幕文件。
  factory StoredSubtitleSource.file(StoredPath path) = StoredSubtitleFile;

  /// 解析库内文本；本地文件那一态不是合法的 [StoredPath] 文本时抛 [FormatException]。
  static StoredSubtitleSource parse(String stored) {
    if (stored == SubtitleSourceShape.offSentinel) return off;
    if (stored.startsWith(SubtitleSourceShape.embeddedPrefix)) {
      return StoredSubtitleEmbedded(
        stored.substring(SubtitleSourceShape.embeddedPrefix.length),
      );
    }
    return StoredSubtitleFile(StoredPath.parse(stored));
  }

  /// 库内文本（[parse] 的逆）。
  String encode();

  /// 本地字幕文件那一态的路径；别的态 null。
  StoredPath? get filePath => switch (this) {
    StoredSubtitleFile(:final StoredPath path) => path,
    _ => null,
  };

  @override
  String toString() => 'StoredSubtitleSource(${encode()})';
}

/// 用户显式关闭字幕（`off:`）。
final class StoredSubtitleOff extends StoredSubtitleSource {
  const StoredSubtitleOff._() : super._();

  @override
  String encode() => SubtitleSourceShape.offSentinel;

  @override
  bool operator ==(Object other) => other is StoredSubtitleOff;

  @override
  int get hashCode => (StoredSubtitleOff).hashCode;
}

/// 内嵌轨（`embedded:<n>`）。[indexText] 是 `embedded:` 后面的原文：旧数据里可能不是整数
/// （坏值原样保留、原样写回），按轨号用 [streamIndex]。
final class StoredSubtitleEmbedded extends StoredSubtitleSource {
  /// 见 [indexText]。
  const StoredSubtitleEmbedded(this.indexText) : super._();

  /// `embedded:` 后面的原文。
  final String indexText;

  /// 内嵌轨相对序号；原文不是非负整数时 null（坏值）。
  int? get streamIndex {
    final int? n = int.tryParse(indexText);
    return n != null && n >= 0 ? n : null;
  }

  @override
  String encode() => '${SubtitleSourceShape.embeddedPrefix}$indexText';

  @override
  bool operator ==(Object other) =>
      other is StoredSubtitleEmbedded && other.indexText == indexText;

  @override
  int get hashCode => Object.hash(StoredSubtitleEmbedded, indexText);
}

/// 本地字幕文件。
final class StoredSubtitleFile extends StoredSubtitleSource {
  /// 见 [path]。
  const StoredSubtitleFile(this.path) : super._();

  /// 字幕文件的逻辑路径。
  final StoredPath path;

  @override
  String encode() => path.encode();

  @override
  bool operator ==(Object other) =>
      other is StoredSubtitleFile && other.path == path;

  @override
  int get hashCode => Object.hash(StoredSubtitleFile, path);
}

/// 字幕来源列的转换器。NULL / 空串读成 null（无偏好）。
final class StoredSubtitleSourceConverter
    extends TypeConverter<StoredSubtitleSource?, String?>
    implements PathValueColumnConverter {
  /// 唯一形态。
  const StoredSubtitleSourceConverter();

  @override
  PathValueShape get shape => kSubtitleSourceShape;

  @override
  StoredSubtitleSource? fromSql(String? fromDb) {
    if (fromDb == null || fromDb.isEmpty) return null;
    try {
      return StoredSubtitleSource.parse(fromDb);
    } on FormatException catch (e) {
      PathValueReadDiagnostics.record('subtitle source', e.message);
      return null;
    }
  }

  @override
  String? toSql(StoredSubtitleSource? value) => value?.encode();
}

// ── 播放列表 ─────────────────────────────────────────────────────────

/// `video_books.playlist_json` 的一集：标题、视频的逻辑路径、本集自己的播放进度（毫秒）。
@immutable
final class StoredPlaylistEntry {
  /// 见字段。
  const StoredPlaylistEntry({
    required this.title,
    required this.path,
    this.positionMs = 0,
  });

  /// 解码一个 JSON 对象；`path` 不是合法的 [StoredPath] 文本时抛 [FormatException]。
  factory StoredPlaylistEntry.fromJson(Object? json) {
    if (json is! Map) {
      throw FormatException('expected a playlist entry object', '$json');
    }
    final Object? title = json['title'];
    final Object? position = json['positionMs'];
    return StoredPlaylistEntry(
      title: title is String ? title : '',
      path: _parseElement(json['path']),
      // 旧 playlistJson 没有 positionMs 字段：缺省 0。
      positionMs: position is int ? position : 0,
    );
  }

  /// 标题。
  final String title;

  /// 视频的逻辑路径。
  final StoredPath path;

  /// 本集自己的播放进度（毫秒）。
  final int positionMs;

  /// 只改 [positionMs] 的副本。
  StoredPlaylistEntry copyWith({int? positionMs}) => StoredPlaylistEntry(
    title: title,
    path: path,
    positionMs: positionMs ?? this.positionMs,
  );

  /// JSON 对象（库内形态：`path` 是 [StoredPath] 文本）。
  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    'path': path.encode(),
    'positionMs': positionMs,
  };

  @override
  bool operator ==(Object other) =>
      other is StoredPlaylistEntry &&
      other.title == title &&
      other.path == path &&
      other.positionMs == positionMs;

  @override
  int get hashCode => Object.hash(title, path, positionMs);

  @override
  String toString() =>
      'StoredPlaylistEntry($title, ${path.encode()}, $positionMs)';
}

/// 播放列表列的转换器。NULL / 空串读成 null（单视频）。
final class StoredPlaylistConverter
    extends TypeConverter<List<StoredPlaylistEntry>?, String?>
    implements PathValueColumnConverter {
  /// 唯一形态。
  const StoredPlaylistConverter();

  @override
  PathValueShape get shape => kPlaylistJsonShape;

  /// 解码库内文本；解不开时抛 [FormatException]。
  static List<StoredPlaylistEntry> decode(String stored) {
    final Object? decoded = jsonDecode(stored);
    if (decoded is! List) {
      throw FormatException('expected a JSON array', stored);
    }
    return List<StoredPlaylistEntry>.unmodifiable(
      decoded.map(StoredPlaylistEntry.fromJson),
    );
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

  /// 封面坏掉（不是合法的库内形态）只丢封面、计一笔，不连累整条快照的其余字段。
  static StoredPath? _imageOf(Map<String, Object?> fields) {
    final Object? image = fields[imageUrlKey];
    if (image is! String || image.isEmpty) return null;
    try {
      return StoredPath.parse(image);
    } on FormatException catch (e) {
      PathValueReadDiagnostics.record('media snapshot image', e.message);
      return null;
    }
  }

  /// 其余字段（不含 `imageUrl`）。
  final Map<String, Object?> fields;

  /// 封面：本地封面的逻辑路径或远端地址（[UriPath]）；没有封面 null。
  final StoredPath? image;

  /// 库内文本（[MediaOpenSnapshot.decode] 的逆）。
  String encode() => jsonEncode(<String, Object?>{
    ...fields,
    if (image case final StoredPath image) imageUrlKey: image.encode(),
  });

  @override
  bool operator ==(Object other) =>
      other is MediaOpenSnapshot && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;
}

/// 打开历史快照列的转换器。空串读成空快照。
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
