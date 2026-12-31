import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show kProgressOnlyRecordLimit;
import 'package:fushi_engine/sync/kinds/host_capability.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart';

/// 互联同步里因为**对端（host）版本 / 能力不够**而没同步、或降级同步的维度（拍板
/// other-sync-peer-version-errors）。
///
/// 新旧版本混用时，host 缺某个端点或能力位，client 只能跳过这一维度或换一种更弱的
/// 做法。此前多数维度是静默的，用户以为同步成功了；现在每个维度在同步报告里统一记
/// 一句（[SyncPeerGap.message]），说清哪一项没同步 / 降级成了什么、该升级哪台设备，
/// 每轮每维度最多一条。
enum SyncPeerGapDimension {
  collections(
    label: 'collections live sync',
    consequence: 'collections were not synced',
  ),
  tags(
    label: 'tags live sync',
    consequence: 'tags were not synced',
    capability: HostCapability.tags,
  ),
  mediaLinks(
    label: 'media links live sync',
    consequence: 'work links (the media graph) were not synced',
    capability: HostCapability.mediaLinks,
  ),
  bookFinishMarks(
    label: 'book finish marks live sync',
    consequence: 'books marked as finished (or unmarked) were not synced',
    capability: HostCapability.bookFinishMarks,
  ),
  noticeStates(
    label: 'notice states live sync',
    consequence: 'read and cleared notifications were not synced',
    capability: HostCapability.noticeStates,
  ),
  videoArchiveMarks(
    label: 'video archive marks live sync',
    consequence:
        'archived marks on videos chosen to sync to other devices were not '
        'synced',
    capability: HostCapability.videoArchiveMarks,
  ),
  onlineLibrary(
    label: 'online library live sync',
    consequence:
        'library entries added from online sources (manga, novels, videos, '
        'music) were not synced',
    capability: HostCapability.onlineItems,
  ),
  videoMetadata(
    label: 'video metadata live sync',
    consequence: 'scraped video metadata was not synced',
    capability: HostCapability.videoMetadata,
  ),
  aggregate(
    label: 'aggregate live sync',
    consequence: 'statistics and favorites were not synced',
  ),
  serviceConfig(
    label: 'service config live sync',
    consequence: "the host's shared service settings were not synced",
    capability: HostCapability.serviceConfig,
  ),
  deletionTombstones(
    label: 'deletion tombstones live sync',
    consequence:
        'items deleted on the host were not offered for deletion on this '
        'device',
    capability: HostCapability.deletionTombstones,
  ),
  videoDeletion(
    label: 'deletion push video',
    consequence:
        'videos deleted here "from all devices" were not deleted on the host',
    capability: HostCapability.videoDeletion,
    reportWhenDeclaredOff: true,
  ),

  /// 向不发删除回执的老 host 发出、没拿到回包的「从所有设备删除」：删没删成无从
  /// 确认，也不能安全重发（`DeletionPushUnacknowledged`）。没有能力位——回执能力
  /// 由 host 时钟头现场判定，判不到即版本过旧。
  deletionReceipts(
    label: 'deletion push receipts',
    consequence:
        'deletions sent "from all devices" whose delivery could not be '
        'confirmed were not sent again (they are re-checked automatically '
        'once the host is updated)',
  ),
  videoSubtitles(
    label: 'live push subtitles',
    consequence: 'video subtitles were not pushed to the host',
  ),
  pdfBooks(
    label: 'live push books',
    consequence: 'PDF books were not pushed and stay on this device only',
    capability: HostCapability.pdfBooks,
    reportWhenDeclaredOff: true,
  ),

  /// host 没有的本地条目（书 / 有声书 / 视频）的进度：新 host 替配对设备记
  /// progress-only 记录（设计稿 2026-11-28 progress-only），老 host 不记。
  progressOnly(
    label: 'live progress-only',
    consequence:
        'progress of items the host does not have (kept only on this device) '
        'was not synced',
    capability: HostCapability.progressOnly,
    reportWhenDeclaredOff: true,
  ),

  /// host 没有的在线源章节式漫画（Mihon / 网页）的每章进度：新 host 替配对设备记 progress-only
  /// 章记录（同一设计稿 §7），老 host 不记。
  progressOnlyMangaChapters(
    label: 'live progress-only manga chapters',
    consequence:
        'chapter progress of online-source manga the host does not have '
        '(kept only on this device) was not synced',
    capability: HostCapability.progressOnlyMangaChapters,
    reportWhenDeclaredOff: true,
  ),
  localAudioIdentity(
    label: 'local audio',
    consequence:
        'local audio libraries were matched by display name only (a renamed '
        'copy of the same library may transfer again)',
    capability: HostCapability.localAudioContentId,
    degraded: true,
  ),

  /// host 不会整本换掉同名旧版词典（老 host 把新文件摊在旧文件上），更新不推过去。
  dictionaryEditions(
    label: 'dictionary updates',
    consequence:
        'newer versions of dictionaries the host already has were not sent',
    capability: HostCapability.dictionaryEditions,
  );

  const SyncPeerGapDimension({
    required this.label,
    required this.consequence,
    this.capability,
    this.reportWhenDeclaredOff = false,
    this.degraded = false,
  });

  /// 缺这项能力时这一维度**照样同步了、只是降级**（本地音频退回按显示名匹配），而
  /// 不是没同步。手动同步摘要据此把它算进「N 项只能降级同步」，不说成「没同步」。
  final bool degraded;

  /// 报告行前缀，与该维度其它错误行（`'$label: $error'`）同前缀。
  final String label;

  /// 这一维度没同步 / 降级成了什么。
  final String consequence;

  /// host 在 `/api/capabilities` 的 `liveLibrary` 里声明这项能力的那一位；null = 没有
  /// 对应能力位（只能靠端点 404 判断，404 即版本过旧）。
  final HostCapability? capability;

  /// host 认识这一位但声明不支持（`declaredOff`）时是否也记一条。默认不记：那是
  /// host 实现主动不提供、用户升级也解决不了的；只有「用户的操作因此落空」的维度
  /// （PDF 留在本机、视频删除没传过去）要说出来。
  final bool reportWhenDeclaredOff;
}

/// 一条「对端缺能力」记录。[outdated] = true：对端 Fushi 版本过旧（升级对端即可）；
/// false：对端版本认识这项能力但不支持（例如无头服务端收不了 PDF）。
class SyncPeerGap {
  const SyncPeerGap({required this.dimension, required this.outdated});

  final SyncPeerGapDimension dimension;
  final bool outdated;

  /// [message] 的逆：报告行恰好是某个「维度 × 过旧 / 不支持」生成的原句时还原，否则
  /// null。只做精确等值比对——同步任务面板只拿得到错误行文字，据此换成本地化说明
  /// （`sync_peer_gap_ui.dart`），日志里的原句不变。
  static SyncPeerGap? fromMessage(String message) {
    for (final SyncPeerGapDimension d in SyncPeerGapDimension.values) {
      for (final bool outdated in const <bool>[true, false]) {
        final SyncPeerGap gap = SyncPeerGap(dimension: d, outdated: outdated);
        if (gap.message == message) return gap;
      }
    }
    return null;
  }

  /// 写进 [SyncRunReport.errors] 的那一行（同步任务面板逐行展示、错误日志留痕）。
  String get message => outdated
      ? '${dimension.label}: the peer runs an older Fushi version, so '
            '${dimension.consequence}. Update Fushi on the peer device (the '
            'interconnect host).'
      : '${dimension.label}: the peer does not support this, so '
            '${dimension.consequence}.';
}

/// 清单类种类在互联上走不通（老 host 没有端点）时记的维度。对 sealed 的 [ManifestKind]
/// 穷举：新增一个清单类种类不在这里写上就编不过。
extension ManifestKindPeerGap on ManifestKind<CanonicalJsonManifest> {
  SyncPeerGapDimension get peerGap => switch (this) {
    CollectionsManifestKind() => SyncPeerGapDimension.collections,
    TagsManifestKind() => SyncPeerGapDimension.tags,
    MediaLinksManifestKind() => SyncPeerGapDimension.mediaLinks,
    BookFinishMarksManifestKind() => SyncPeerGapDimension.bookFinishMarks,
    NoticeStatesManifestKind() => SyncPeerGapDimension.noticeStates,
    VideoArchiveMarksManifestKind() => SyncPeerGapDimension.videoArchiveMarks,
    OnlineLibraryManifestKind() => SyncPeerGapDimension.onlineLibrary,
  };
}

/// 「host 的 progress-only 记录已满」写进同步报告 / 日志的原句
/// （`SyncRunReport.noteProgressOnlyLimitReached`）；任务面板按精确等值换成本地化说明。
const String kSyncProgressOnlyLimitReachedMessage =
    'live progress-only: the host already keeps progress for '
    '$kProgressOnlyRecordLimit items it does not have; new ones were not '
    'saved (remove old entries on the host)';
