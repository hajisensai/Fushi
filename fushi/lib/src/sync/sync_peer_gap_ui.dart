import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/sync/sync_peer_gap.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show kProgressOnlyRecordLimit;

/// 「对端缺能力」那一行在同步任务面板里的本地化文案。
///
/// [SyncPeerGap.message] 是写进同步报告 / 错误日志的英文原句（日志要一字不变、便于
/// 检索），任务面板拿到的也只是这串文字。面板展示时经 [localizedSyncTaskError] 还原
/// 回 [SyncPeerGap]，再按维度给出用户语言的说明；还原只做**精确等值**比对（候选集
/// 就是全部「维度 × 过旧 / 不支持」生成的原句），不做模糊匹配，别的错误行原样显示。
String syncPeerGapLine(SyncPeerGap gap) {
  final String what = syncPeerGapDimensionLabel(gap.dimension);
  if (!gap.outdated) return t.sync_peer_gap_unsupported(what: what);
  return gap.dimension.degraded
      ? t.sync_peer_gap_outdated_degraded(what: what)
      : t.sync_peer_gap_outdated(what: what);
}

/// 维度的用户可读名（[syncPeerGapLine] 的主语）。
String syncPeerGapDimensionLabel(
  SyncPeerGapDimension dimension,
) => switch (dimension) {
  SyncPeerGapDimension.collections => t.sync_peer_gap_dim_collections,
  SyncPeerGapDimension.tags => t.sync_peer_gap_dim_tags,
  SyncPeerGapDimension.mediaLinks => t.sync_peer_gap_dim_media_links,
  SyncPeerGapDimension.bookFinishMarks => t.sync_peer_gap_dim_book_finish_marks,
  SyncPeerGapDimension.noticeStates => t.sync_peer_gap_dim_notice_states,
  SyncPeerGapDimension.videoArchiveMarks =>
    t.sync_peer_gap_dim_video_archive_marks,
  SyncPeerGapDimension.onlineLibrary => t.sync_peer_gap_dim_online_library,
  SyncPeerGapDimension.videoMetadata => t.sync_peer_gap_dim_video_metadata,
  SyncPeerGapDimension.aggregate => t.sync_peer_gap_dim_aggregate,
  SyncPeerGapDimension.serviceConfig => t.sync_peer_gap_dim_service_config,
  SyncPeerGapDimension.deletionTombstones =>
    t.sync_peer_gap_dim_deletion_tombstones,
  SyncPeerGapDimension.videoDeletion => t.sync_peer_gap_dim_video_deletion,
  SyncPeerGapDimension.deletionReceipts =>
    t.sync_peer_gap_dim_deletion_receipts,
  SyncPeerGapDimension.videoSubtitles => t.sync_peer_gap_dim_video_subtitles,
  SyncPeerGapDimension.pdfBooks => t.sync_peer_gap_dim_pdf_books,
  SyncPeerGapDimension.localAudioIdentity => t.sync_peer_gap_dim_local_audio,
  SyncPeerGapDimension.dictionaryEditions =>
    t.sync_peer_gap_dim_dictionary_updates,
  SyncPeerGapDimension.progressOnly => t.sync_peer_gap_dim_progress_only,
  SyncPeerGapDimension.progressOnlyMangaChapters =>
    t.sync_peer_gap_dim_progress_only_manga_chapters,
};

/// 「host 的 progress-only 记录已满」的本地化说明（任务面板行与手动同步摘要共用）。
String syncProgressOnlyLimitReachedLine() =>
    t.sync_progress_only_limit_reached(count: kProgressOnlyRecordLimit);

/// 任务面板的一条错误行：是「对端缺能力」/「progress-only 记录已满」原句就换成本地化
/// 说明，否则原样返回。
String localizedSyncTaskError(String message) {
  if (message == kSyncProgressOnlyLimitReachedMessage) {
    return syncProgressOnlyLimitReachedLine();
  }
  final SyncPeerGap? gap = SyncPeerGap.fromMessage(message);
  return gap == null ? message : syncPeerGapLine(gap);
}
