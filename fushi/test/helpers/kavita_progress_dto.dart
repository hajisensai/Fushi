/// 假 Kavita 对 `GET /api/Reader/get-progress` 的答复，按上游 `ProgressDto` 的真实形状。
///
/// 上游在没有记录时**不缺字段**：回一个新建的 `ProgressDto`，第 0 页，不可空的
/// `LastModifiedUtc` 序列化成 .NET 默认时刻。假服务器一律经这里发，不各写各的
/// （BUG-6856：省掉字段的假服务器测不出「新书第一次翻页就弹冲突」）。
library;

/// [modifiedAt] 为 null = 没有这一章的进度记录，[pageNum] 随之是 0。
Map<String, Object?> kavitaProgressDto({
  required int chapterId,
  required int pageNum,
  required DateTime? modifiedAt,
}) {
  String utc(DateTime at) => at.toUtc().toIso8601String().replaceAll('Z', '');
  return <String, Object?>{
    'volumeId': modifiedAt == null ? 0 : 1,
    'chapterId': chapterId,
    'pageNum': modifiedAt == null ? 0 : pageNum,
    'seriesId': modifiedAt == null ? 0 : 1,
    'libraryId': modifiedAt == null ? 0 : 1,
    'bookScrollId': null,
    'lastModifiedUtc': modifiedAt == null
        ? '0001-01-01T00:00:00'
        : utc(modifiedAt),
  };
}
