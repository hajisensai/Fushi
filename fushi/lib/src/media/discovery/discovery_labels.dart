import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart'
    show DiscoveryImportBlocker;
import 'package:fushi/i18n/strings.g.dart';

export 'package:fushi_engine/media/discovery/discovery_format.dart'
    show formatDiscoveryBytes;

/// 发现域的用户可见名。
///
/// 原先只作为发现页里的一个私有 `_kindLabel` 存在；设置页「发现来源」要列每个源
/// 覆盖哪些域，需要同一份映射。抄一份就等于两份真相源——加一个域时必然漏改一处。
String discoveryMediaKindLabel(DiscoveryMediaKind kind) => switch (kind) {
  DiscoveryMediaKind.novel => t.discovery_kind_novel,
  DiscoveryMediaKind.audiobook => t.discovery_kind_audiobook,
  DiscoveryMediaKind.game => t.game_library,
  DiscoveryMediaKind.manga => t.discovery_kind_manga,
};

/// 自动入库被挡下的原因码 → 用户文案（整句，不再加「下载失败」前缀：文件已经下完了）。
String discoveryImportBlockerLabel(DiscoveryImportBlocker blocker) =>
    switch (blocker) {
      DiscoveryImportBlocker.unknownFileType =>
        t.download_task_import_blocked_unknown_type,
      DiscoveryImportBlocker.audiobookMissingText =>
        t.download_task_import_blocked_audiobook_no_text,
      DiscoveryImportBlocker.audiobookMissingSubtitle =>
        t.download_task_import_blocked_audiobook_no_subtitle,
      DiscoveryImportBlocker.audiobookMissingAudio =>
        t.download_task_import_blocked_audiobook_no_audio,
      DiscoveryImportBlocker.audiobookBookAlreadyInLibrary =>
        t.download_task_import_blocked_audiobook_book_exists,
      DiscoveryImportBlocker.gameNoExecutable =>
        t.download_task_import_blocked_game_no_executable,
      DiscoveryImportBlocker.archiveToolMissing ||
      DiscoveryImportBlocker.archiveToolOutdated ||
      DiscoveryImportBlocker.archiveExtractionFailed =>
        t.download_task_import_blocked_archive_failed,
      DiscoveryImportBlocker.unsupportedOnThisHost =>
        t.download_task_import_blocked_unsupported_here,
      DiscoveryImportBlocker.archivePasswordRequired =>
        t.download_task_import_blocked_archive_password,
      DiscoveryImportBlocker.archiveVolumesMissing =>
        t.download_task_import_blocked_archive_volumes,
      DiscoveryImportBlocker.documentUnreadable =>
        t.download_task_import_blocked_unreadable,
      DiscoveryImportBlocker.notManga =>
        t.download_task_import_blocked_not_manga,
    };

/// 发现条目日期原文的展示形态。
///
/// OPDS Atom 的 `<updated>` 是完整 RFC 3339 时间戳（`2026-09-25T04:55:58.997Z`），
/// 原样塞进副标题既长又是 UTC，同系列几卷只差几秒、对挑书毫无信息量。
/// 只有带 `T` 的完整 ISO 8601 时间戳才换成**本地日期** `yyyy-MM-dd`；
/// 其余源的原文（nyaa `2026-09-25 04:55` 等，时区语义各源不一）原样返回——
/// 解析它们只会把时区猜错。这里只管显示，排序仍按源返回顺序
/// （见 `DiscoveryResourceItem.dateText`）。
String formatDiscoveryDate(String raw) {
  final String text = raw.trim();
  if (!_isoTimestamp.hasMatch(text)) return raw;
  final DateTime? parsed = DateTime.tryParse(text);
  if (parsed == null) return raw;
  final DateTime local = parsed.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${local.year.toString().padLeft(4, '0')}-${two(local.month)}-'
      '${two(local.day)}';
}

final RegExp _isoTimestamp = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}');
