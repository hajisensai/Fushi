import 'dart:convert';

import 'package:fushi_engine/sync/remote_json.dart';
import 'package:meta/meta.dart';

/// ッツ Ebook Reader / Hoshi Reader 兼容的同步数据模型。
///
/// **本文件只含ッツ外部 wire 契约**（[TtuProgress] / [TtuStatistics] /
/// [TtuAudioBook]）：JSON 字段名与 ッツ/Hoshi 格式一致，保证三方互通。
/// 这里的任何改名/字段增删都是跨 app 协议变更，需与ッツ/Hoshi 三方协商，
/// 不得在本仓单方面进行。**与ッツ无关的内部类型禁止住在本文件**——通用远端
/// 文件句柄与内部枚举已迁至 `sync_file_ref.dart`（命名统一轮 §1-H）。

class TtuProgress {
  TtuProgress({
    required this.dataId,
    required this.exploredCharCount,
    required this.progress,
    required this.lastBookmarkModified,
  });

  final int dataId;
  final int exploredCharCount;
  final double progress;
  final int lastBookmarkModified;

  // Integer fields use tolerant coercion: this format is shared three-way with
  // ッツ/Hoshi, so an int may arrive as a JSON float/null/string. A bare
  // `as int` would throw TypeError and abort the whole decode (HBK-AUDIT-030).
  @remoteJsonParser
  factory TtuProgress.fromJson(Map<String, dynamic> json) => TtuProgress(
    dataId: (json['dataId'] as num?)?.toInt() ?? 0,
    exploredCharCount: (json['exploredCharCount'] as num?)?.toInt() ?? 0,
    progress: (json['progress'] as num?)?.toDouble() ?? 0,
    lastBookmarkModified: (json['lastBookmarkModified'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'dataId': dataId,
    'exploredCharCount': exploredCharCount,
    'progress': progress,
    'lastBookmarkModified': lastBookmarkModified,
  };

  static TtuProgress decode(String source) =>
      TtuProgress.fromJson(jsonDecode(source) as Map<String, dynamic>);

  String encode() => jsonEncode(toJson());
}

/// ッツ 在「读完」那天的统计记录上附带的全书汇总（`completedData`）。
///
/// 显式建模每个已知 wire 字段，避免经 `@remoteJsonParser` 流出原始未收窄的
/// `Map<String, dynamic>`（fushi_lints `raw_result` 约束）。
@immutable
class TtuCompletedData {
  const TtuCompletedData({
    this.title,
    this.dateKey,
    this.charactersRead,
    this.readingTimeSec,
    this.minReadingSpeed,
    this.altMinReadingSpeed,
    this.lastReadingSpeed,
    this.maxReadingSpeed,
    this.lastStatisticModified,
    this.completedBook,
    this.finishDate,
  });

  final String? title;
  final String? dateKey;
  final int? charactersRead;
  final double? readingTimeSec;
  final int? minReadingSpeed;
  final int? altMinReadingSpeed;
  final int? lastReadingSpeed;
  final int? maxReadingSpeed;
  final int? lastStatisticModified;
  final int? completedBook;
  final String? finishDate;

  @remoteJsonParser
  factory TtuCompletedData.fromJson(Map<String, dynamic> json) =>
      TtuCompletedData(
        title: json['title'] as String?,
        dateKey: json['dateKey'] as String?,
        charactersRead: (json['charactersRead'] as num?)?.toInt(),
        readingTimeSec: (json['readingTime'] as num?)?.toDouble(),
        minReadingSpeed: (json['minReadingSpeed'] as num?)?.toInt(),
        altMinReadingSpeed: (json['altMinReadingSpeed'] as num?)?.toInt(),
        lastReadingSpeed: (json['lastReadingSpeed'] as num?)?.toInt(),
        maxReadingSpeed: (json['maxReadingSpeed'] as num?)?.toInt(),
        lastStatisticModified: (json['lastStatisticModified'] as num?)?.toInt(),
        completedBook: (json['completedBook'] as num?)?.toInt(),
        finishDate: json['finishDate'] as String?,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (title != null) 'title': title,
    if (dateKey != null) 'dateKey': dateKey,
    if (charactersRead != null) 'charactersRead': charactersRead,
    if (readingTimeSec != null) 'readingTime': readingTimeSec,
    if (minReadingSpeed != null) 'minReadingSpeed': minReadingSpeed,
    if (altMinReadingSpeed != null) 'altMinReadingSpeed': altMinReadingSpeed,
    if (lastReadingSpeed != null) 'lastReadingSpeed': lastReadingSpeed,
    if (maxReadingSpeed != null) 'maxReadingSpeed': maxReadingSpeed,
    if (lastStatisticModified != null)
      'lastStatisticModified': lastStatisticModified,
    if (completedBook != null) 'completedBook': completedBook,
    if (finishDate != null) 'finishDate': finishDate,
  };

  @override
  bool operator ==(Object other) =>
      other is TtuCompletedData &&
      other.title == title &&
      other.dateKey == dateKey &&
      other.charactersRead == charactersRead &&
      other.readingTimeSec == readingTimeSec &&
      other.minReadingSpeed == minReadingSpeed &&
      other.altMinReadingSpeed == altMinReadingSpeed &&
      other.lastReadingSpeed == lastReadingSpeed &&
      other.maxReadingSpeed == maxReadingSpeed &&
      other.lastStatisticModified == lastStatisticModified &&
      other.completedBook == completedBook &&
      other.finishDate == finishDate;

  @override
  int get hashCode => Object.hash(
    title,
    dateKey,
    charactersRead,
    readingTimeSec,
    minReadingSpeed,
    altMinReadingSpeed,
    lastReadingSpeed,
    maxReadingSpeed,
    lastStatisticModified,
    completedBook,
    finishDate,
  );
}

class TtuStatistics {
  TtuStatistics({
    required this.title,
    required this.dateKey,
    required this.charactersRead,
    required this.readingTimeSec,
    required this.minReadingSpeed,
    required this.altMinReadingSpeed,
    required this.lastReadingSpeed,
    required this.maxReadingSpeed,
    required this.lastStatisticModified,
    this.completedBook,
    this.completedData,
  });

  final String title;
  final String dateKey;
  final int charactersRead;
  final double readingTimeSec;
  final int minReadingSpeed;
  final int altMinReadingSpeed;
  final int lastReadingSpeed;
  final int maxReadingSpeed;
  final int lastStatisticModified;

  /// ッツ 在「读完」那天的记录上打 `completedBook: 1`，并在 [completedData] 里存
  /// 全书汇总（`charactersRead` / `readingTime` / 各种速度 / `finishDate`…）。两项
  /// 原样读进、原样写回：本类是三方 wire 契约，丢掉它们等于替 ッツ 抹掉「读完」。
  final int? completedBook;
  final TtuCompletedData? completedData;

  /// 这条记录标记了全书读完。
  bool get marksBookCompleted => (completedBook ?? 0) > 0;

  // HBK-AUDIT-142: required string fields use `as String?` with an empty
  // fallback. This format is shared three-way with ッツ/Hoshi cloud APIs; a
  // malformed/partial payload that omits a field (or a 200-but-error body)
  // would make a bare `as String` throw a CastError that bypasses the
  // SyncBackendError contract. Coercing to '' keeps the decode total.
  @remoteJsonParser
  factory TtuStatistics.fromJson(Map<String, dynamic> json) => TtuStatistics(
    title: json['title'] as String? ?? '',
    dateKey: json['dateKey'] as String? ?? '',
    charactersRead: (json['charactersRead'] as num?)?.toInt() ?? 0,
    readingTimeSec: (json['readingTime'] as num?)?.toDouble() ?? 0,
    minReadingSpeed: (json['minReadingSpeed'] as num?)?.toInt() ?? 0,
    altMinReadingSpeed: (json['altMinReadingSpeed'] as num?)?.toInt() ?? 0,
    lastReadingSpeed: (json['lastReadingSpeed'] as num?)?.toInt() ?? 0,
    maxReadingSpeed: (json['maxReadingSpeed'] as num?)?.toInt() ?? 0,
    lastStatisticModified:
        (json['lastStatisticModified'] as num?)?.toInt() ?? 0,
    completedBook: (json['completedBook'] as num?)?.toInt(),
    completedData: switch (json['completedData']) {
      final Map<Object?, Object?> raw => TtuCompletedData.fromJson(
        Map<String, dynamic>.from(raw),
      ),
      _ => null,
    },
  );

  Map<String, dynamic> toJson() => {
    'title': title,
    'dateKey': dateKey,
    'charactersRead': charactersRead,
    'readingTime': readingTimeSec,
    'minReadingSpeed': minReadingSpeed,
    'altMinReadingSpeed': altMinReadingSpeed,
    'lastReadingSpeed': lastReadingSpeed,
    'maxReadingSpeed': maxReadingSpeed,
    'lastStatisticModified': lastStatisticModified,
    if (completedBook != null) 'completedBook': completedBook,
    if (completedData != null) 'completedData': completedData!.toJson(),
  };

  static List<TtuStatistics> decodeList(String source) =>
      (jsonDecode(source) as List)
          .cast<Map<String, dynamic>>()
          .map(TtuStatistics.fromJson)
          .toList();

  static String encodeList(List<TtuStatistics> stats) =>
      jsonEncode(stats.map((s) => s.toJson()).toList());
}

class TtuAudioBook {
  TtuAudioBook({
    required this.title,
    required this.playbackPositionSec,
    required this.lastAudioBookModified,
  });

  final String title;
  final double playbackPositionSec;
  final int lastAudioBookModified;

  // HBK-AUDIT-142: tolerant `as String?` fallback (see TtuStatistics.fromJson).
  @remoteJsonParser
  factory TtuAudioBook.fromJson(Map<String, dynamic> json) => TtuAudioBook(
    title: json['title'] as String? ?? '',
    playbackPositionSec: (json['playbackPosition'] as num?)?.toDouble() ?? 0,
    lastAudioBookModified:
        (json['lastAudioBookModified'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'title': title,
    'playbackPosition': playbackPositionSec,
    'lastAudioBookModified': lastAudioBookModified,
  };

  static TtuAudioBook decode(String source) =>
      TtuAudioBook.fromJson(jsonDecode(source) as Map<String, dynamic>);

  String encode() => jsonEncode(toJson());
}
