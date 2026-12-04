import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:fushi_audio/fushi_audio_core.dart' show decodeTextBytes;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/discovery/discovery_download_queue.dart'
    show DiscoveryImportOutcome;
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart'
    show DiscoveryImportBlockedException;
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/media_extensions.dart'
    show isAudioOnlyMediaPath;
import 'package:fushi_engine/media/metadata/credential_redaction.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/download_relocate_service.dart';
import 'package:fushi_engine/media/torrent/download_save_root.dart'
    show sourceIncomingCategoryPath;
import 'package:fushi_engine/media/torrent/magnet_utils.dart';
import 'package:fushi_engine/media/torrent/nyaa_client.dart' show kNyaaTrackers;
import 'package:fushi_engine/media/torrent/public_trackers.dart'
    show kPublicTrackers;
import 'package:fushi_engine/media/torrent/public_video_index_provider.dart'
    show kApibayResourceProviderId, kKnabenResourceProviderId;
import 'package:fushi_engine/media/torrent/routed_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_add_coordinator.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_metainfo.dart';
import 'package:fushi_engine/media/torrent/torrent_observation_hub.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show discMemberBackingFilePath, discRootForMemberPath;
import 'package:fushi_engine/media/video/disc/disc_library_import.dart';
import 'package:fushi_engine/media/video/download/download_confirmed_identity.dart';
import 'package:fushi_engine/media/video/download/video_download_disc_payload.dart'
    show expandDownloadSelectionToWholeDiscs;
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/download/video_download_organizer.dart';
import 'package:fushi_engine/media/video/download/video_media_reference_codec.dart';
import 'package:fushi_engine/media/video/download/video_download_path_mapping.dart';
import 'package:fushi_engine/media/video/download/video_download_subtitle_language.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/download/video_subtitle_registry.dart';
import 'package:fushi_engine/media/video/download/video_subtitle_registry_source.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/m3u8_playlist.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/video/subtitle/embedded_reference_subtitle_sync.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_alignment_backup.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_timing_check.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart';
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_engine/media/video/video_library_naming.dart'
    show videoEpisodeToken;
import 'package:fushi_engine/media/video/video_sidecar.dart'
    show listSidecarSubtitles;
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:fushi_engine/updates/update_feed_port.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/host_slot.dart';

enum VideoDownloadSubtitlePolicy { none, bestEffort, required }

/// 自动选字幕时最多真下几条候选来做时长校验（BUG-1697）。
///
/// 候选可能有几十条（多语言 × 多压制组），全下一遍既慢又是对来源站的滥用。
/// 试完前 N 条还没有通过的，说明这个片子的自动匹配本来就不该硬猜，交给用户手选。
const int kSubtitleVerifyMaxCandidates = 4;

/// 已通过校验的候选 + 它那一次下载的字节（避免落盘前再下一遍）。
/// 任务原盘入库的结果（BUG-4245）。
class _DiscImportOutcome {
  const _DiscImportOutcome({
    this.anyImported = false,
    this.failed = const <String>[],
    this.unreadable = const <String>[],
  });

  /// 至少一张盘进了库（新建或对齐既有盘合集）。
  final bool anyImported;

  /// IFO 损坏读不出的 DVD。
  final List<String> failed;

  /// 不入库的盘根（BD 镜像、数据镜像、选不出标题的半张盘）。
  final List<String> unreadable;
}

class _VerifiedSubtitleBytes {
  const _VerifiedSubtitleBytes({
    required this.candidate,
    required this.download,
  });

  final VideoSubtitleCandidate candidate;
  final VideoSubtitleDownload download;
}

const String videoDownloadMissingBackendTaskError =
    'torrent is not visible in the original backend';

class VideoDownloadEnqueueRequest {
  const VideoDownloadEnqueueRequest({
    required this.media,
    required this.resource,
    required this.backendTarget,
    required this.targetSourceId,
    this.subtitlePolicy = VideoDownloadSubtitlePolicy.bestEffort,
    this.priority = 0,
    this.maxAttempts = 6,
    this.coverUrl,
  });

  final VideoMediaReference media;
  final VideoResourceCandidate resource;

  /// 落点：后端实例 + 创建这一刻的投放分类（分类会被快照进任务行）。
  final VideoDownloadBackendTarget backendTarget;
  final int targetSourceId;
  final VideoDownloadSubtitlePolicy subtitlePolicy;
  final int priority;
  final int maxAttempts;
  final String? coverUrl;
}

/// 手动添加任务的 `resourceProvider` 值：这类任务没有发现身份，payload 来自
/// 用户粘贴的磁力（`magnetUri` 列）或落盘的 .torrent 元数据文件。
const String kManualVideoDownloadResourceProvider = 'manual';

/// 手动「按域入库」任务的 organizationPolicy 前缀。完整值形如
/// `discovery-novel`：organize 阶段只把文件解析成本机绝对路径（不重命名、不
/// 进受管视频来源），import 阶段整包交给发现导入执行器按域入库。
const String kManualDiscoveryPolicyPrefix = 'discovery-';

/// 只下载、不自动入库的非视频任务策略。CoreAudio 单卷 m4b 没有正文/字幕，
/// 下载完成后保留文件并正常结束任务，不能送进“正文 + 字幕 + 音频”的对齐导入器。
const String kManualDownloadOnlyPolicyPrefix = 'download-only-';

/// [kind] 域的手动任务 organizationPolicy 值。
String manualDiscoveryOrganizationPolicy(DiscoveryMediaKind kind) =>
    '$kManualDiscoveryPolicyPrefix${kind.name}';

/// 从 organizationPolicy 还原发现域；非 `discovery-*` 策略返回 null。
DiscoveryMediaKind? discoveryKindOfOrganizationPolicy(String policy) {
  if (!policy.startsWith(kManualDiscoveryPolicyPrefix)) return null;
  return DiscoveryMediaKind.values.asNameMap()[policy.substring(
    kManualDiscoveryPolicyPrefix.length,
  )];
}

String manualDownloadOnlyOrganizationPolicy(DiscoveryMediaKind kind) =>
    '$kManualDownloadOnlyPolicyPrefix${kind.name}';

DiscoveryMediaKind? downloadOnlyKindOfOrganizationPolicy(String policy) {
  if (!policy.startsWith(kManualDownloadOnlyPolicyPrefix)) return null;
  return DiscoveryMediaKind.values.asNameMap()[policy.substring(
    kManualDownloadOnlyPolicyPrefix.length,
  )];
}

/// 任务是否走「整理进受管视频来源」的流程（legacy 与按域入库/仅下载都不走）。
bool videoDownloadJobUsesManagedSource(VideoDownloadJobRow job) =>
    job.organizationPolicy != 'legacy' &&
    discoveryKindOfOrganizationPolicy(job.organizationPolicy) == null &&
    downloadOnlyKindOfOrganizationPolicy(job.organizationPolicy) == null;

/// 目标来源失效时这条任务还能不能改绑到别的来源（BUG-2755）：受管任务、未完成、
/// 文件还没最终落进来源（[kVideoDownloadSourceRebindableStages]）。
bool videoDownloadJobTargetSourceRebindable(VideoDownloadJobRow job) =>
    videoDownloadJobUsesManagedSource(job) &&
    job.lifecycle != VideoDownloadJobLifecycle.completed &&
    kVideoDownloadSourceRebindableStages.contains(job.stage);

/// 这条任务下好的内容能不能在 app 里改名 / 移动（TODO-1961-c+d，经下载引擎改，
/// 做种不断；库路径同步迁移，见 [VideoDownloadPipelineService.relocateJob]）：
/// - 已完成：管线不再动它的文件（整理阶段自己会改名 / 搬进来源，中途插手会和它
///   抢同一批文件）；
/// - 有后端任务 id：改名 / 移动是引擎侧操作；
/// - 落进视频库的任务（受管来源 / 旧计划导入）：库侧迁移只认视频表的路径列
///   （[VideoBookRepository.applyMediaFileMoves]）。按域入库 / 仅下载的任务
///   （书、漫画、有声书、游戏）原地入库，各自的库表不在那份清单里，搬了就断。
bool videoDownloadJobCanRelocate(VideoDownloadJobRow job) =>
    job.lifecycle == VideoDownloadJobLifecycle.completed &&
    (job.backendTaskId ?? job.torrentHash ?? '').trim().isNotEmpty &&
    discoveryKindOfOrganizationPolicy(job.organizationPolicy) == null &&
    downloadOnlyKindOfOrganizationPolicy(job.organizationPolicy) == null;

/// [VideoDownloadPipelineService.relocateJob] 的一次请求。
sealed class VideoDownloadJobRelocation {
  const VideoDownloadJobRelocation();
}

/// 把整个任务的内容移到本机目录 [newLocalSaveRoot]（本机坐标）。
final class VideoDownloadJobMove extends VideoDownloadJobRelocation {
  const VideoDownloadJobMove(this.newLocalSaveRoot);

  final String newLocalSaveRoot;
}

/// 把种子内下标 [fileIndex] 的文件改名为 [newRelativePath]（种子内相对路径，`/`
/// 分隔）。当前的种子内路径由 [VideoDownloadPipelineService.relocateJob] 向后端
/// 现取，调用方不传（传了也可能已过时）。
final class VideoDownloadJobRename extends VideoDownloadJobRelocation {
  const VideoDownloadJobRename({
    required this.fileIndex,
    required this.newRelativePath,
  });

  final int fileIndex;
  final String newRelativePath;
}

/// 受管视频来源此刻是否可用：存在、视频、本地、根目录可访问。与整理阶段的
/// 校验同一判据，只是不抛异常。
bool isUsableManagedVideoSource(MediaSourceRow? source) =>
    source != null &&
    source.mediaKind == SourceLibraryKind.video.dbValue &&
    source.transport == 'local' &&
    Directory(source.rootPath).existsSync();

/// 手动添加任务（磁力链接 / .torrent 文件）。[magnetUri] 与 [metainfo] 恰好
/// 传一个。[discoveryKind] 为 null 表示视频任务（走完整 organize/subtitle/
/// import 视频流程，需要 [targetSourceId]）；非 null 表示按该域入库（书/漫画/
/// 有声书/游戏，文件留在下载目录原地入库）。
class VideoDownloadManualEnqueueRequest {
  const VideoDownloadManualEnqueueRequest({
    required this.title,
    required this.backendTarget,
    this.magnetUri,
    this.metainfo,
    this.selectedFileIndexes,
    this.resourceTitle,
    this.coverUrl,
    this.metadataProvider,
    this.externalId,
    this.year,
    this.discoveryKind,
    this.importAfterDownload = true,
    this.mediaKind = VideoMetadataMediaKind.movie,
    this.targetSourceId,
    this.subtitlePolicy = VideoDownloadSubtitlePolicy.none,
    this.priority = 0,
    this.maxAttempts = 6,
  });

  final String title;

  /// 落点：后端实例 + 创建这一刻的投放分类（分类会被快照进任务行）。
  final VideoDownloadBackendTarget backendTarget;
  final String? magnetUri;
  final InspectedTorrentMetainfo? metainfo;

  /// null = 普通整颗 torrent；非空 = 只下载这些 metainfo file index。
  /// 选择清单会在 add 之前写入 VideoDownloadJobFiles，作为崩溃恢复真相。
  final Set<int>? selectedFileIndexes;
  final String? resourceTitle;
  final String? coverUrl;
  final String? metadataProvider;
  final String? externalId;

  /// 作品年份（电影版本区分 / 合集命名 / 字幕搜索都用它）；null = 不知道。
  final int? year;
  final DiscoveryMediaKind? discoveryKind;

  /// 非视频任务下载后是否交给发现导入器。false 时只完成下载任务。
  final bool importAfterDownload;

  /// 视频任务的组织形态：movie = 单文件；tv = 按季/集组织。
  final VideoMetadataMediaKind mediaKind;
  final int? targetSourceId;
  final VideoDownloadSubtitlePolicy subtitlePolicy;
  final int priority;
  final int maxAttempts;
}

class VideoDownloadBackendBinding {
  VideoDownloadBackendBinding({
    required this.backend,
    required this.identity,
    VideoDownloadPathMapping? pathMapping,
    Iterable<VideoDownloadPathMapping> pathMappings =
        const <VideoDownloadPathMapping>[],
  }) : pathMappings = List<VideoDownloadPathMapping>.unmodifiable(
         <VideoDownloadPathMapping>[
           if (pathMapping != null) pathMapping,
           ...pathMappings,
         ],
       );

  final TorrentBackend backend;
  final VideoDownloadBackendIdentity identity;

  /// Kept for source compatibility with callers that configure one mapping.
  VideoDownloadPathMapping? get pathMapping => pathMappings.firstOrNull;
  final List<VideoDownloadPathMapping> pathMappings;
}

/// 详情对话框拿不到**实时**数据时，究竟是为什么。
///
/// 这一层存在的理由：UI 侧原来只有 `backendOnline && backend == null` 一个
/// 布尔量，于是把三种完全不同的状态折叠成同一句「该 torrent 已不在引擎中」。
/// 其中最常见的一种根本不是异常——任务还排在队里等前面的下载让出槽位，
/// 压根**还没被交给下载器**，却被报成「引擎里丢了」（用户报障：「明明只是
/// 因为其他东西在下载」）。
///
/// 判据只有服务层拿得到（它持有 job 行，知道 stage 和有没有 backendTaskId），
/// 所以由这里定性、UI 只负责渲染，杜绝 UI 二次猜测。
enum VideoDownloadLiveDataAbsence {
  /// 有实时数据，不缺。
  none,

  /// 还没交给下载器：任务仍在 `enqueue` 阶段（排队等槽位），或还没有拿到
  /// 后端任务 id。**这是正常状态，不是故障**。
  notHandedOff,

  /// 交给过下载器，但现在引擎里找不到这个 hash——真丢了。
  missingFromBackend,

  /// 记录在案的那个后端此刻连不上（换机 / profile 变更 / 装包不全）。
  backendOffline,
}

/// Details that remain useful even when the backend recorded by a durable job
/// is no longer reachable. [backend] is only populated when that exact backend
/// identity can be resolved; [snapshot] and [files] always have persisted
/// fallbacks so opening the details dialog never depends on live infrastructure.
class VideoDownloadJobDetails {
  const VideoDownloadJobDetails({
    required this.snapshot,
    required this.files,
    this.backend,
    this.backendOnline = false,
    this.liveDataAbsence = VideoDownloadLiveDataAbsence.none,
  });

  final TorrentBackend? backend;
  final bool backendOnline;
  final TorrentSnapshot snapshot;
  final List<TorrentFileEntry> files;

  /// 没有实时数据的原因；[VideoDownloadLiveDataAbsence.none] 表示有。
  final VideoDownloadLiveDataAbsence liveDataAbsence;
}

/// 定性「为什么没有实时数据」。纯函数，便于直接单测三条分支。
///
/// 顺序是**有意**的：先问「该不该在引擎里」，再问「引擎答没答」。反过来问就
/// 会把排队中的任务判成丢失——那正是本函数要消灭的误诊。
VideoDownloadLiveDataAbsence resolveLiveDataAbsence({
  required VideoDownloadJobRow job,
  required String torrentId,
  required bool hasLiveSnapshot,
  required bool backendOnline,
}) {
  if (hasLiveSnapshot) return VideoDownloadLiveDataAbsence.none;
  // 还没有后端任务 id，或仍停在入队阶段 = 还没轮到它进下载器。前面的任务占着
  // 并发槽时这条最常见，它是正常排队，不是任何形式的故障。
  if (torrentId.isEmpty || job.stage == VideoDownloadJobStage.enqueue) {
    return VideoDownloadLiveDataAbsence.notHandedOff;
  }
  return backendOnline
      ? VideoDownloadLiveDataAbsence.missingFromBackend
      : VideoDownloadLiveDataAbsence.backendOffline;
}

/// Builds the durable half of task details without requiring a running
/// pipeline service. This keeps completed/history rows inspectable even when
/// startup deliberately disables downloads because their engine is missing.
VideoDownloadJobDetails buildPersistedVideoDownloadJobDetails(
  VideoDownloadJobRow job,
  List<VideoDownloadJobFileRow> rows,
) {
  final String torrentId = (job.backendTaskId ?? job.torrentHash ?? '').trim();
  final double progress =
      (job.lifecycle == VideoDownloadJobLifecycle.completed
              ? 1.0
              : job.stageProgress)
          .clamp(0.0, 1.0)
          .toDouble();
  final List<TorrentFileEntry> files = <TorrentFileEntry>[
    for (int index = 0; index < rows.length; index++)
      TorrentFileEntry(
        name: rows[index].currentRelativePath.trim().isNotEmpty
            ? rows[index].currentRelativePath
            : rows[index].originalRelativePath,
        size: rows[index].sizeBytes ?? 0,
        progress: _persistedFileIsComplete(rows[index].status) ? 1.0 : progress,
        index: rows[index].backendFileIndex ?? index,
      ),
  ];
  final int totalBytes = rows.fold<int>(
    0,
    (int total, VideoDownloadJobFileRow row) => total + (row.sizeBytes ?? 0),
  );
  final String savePath =
      rootRegistry.tryResolveNullable(job.observedSavePath)?.trim() ?? '';
  String contentPath = '';
  for (final VideoDownloadJobFileRow row in rows) {
    final String finalPath =
        rootRegistry.tryResolveNullable(row.finalAbsolutePath)?.trim() ?? '';
    if (finalPath.isNotEmpty) {
      contentPath = finalPath;
      break;
    }
  }
  if (contentPath.isEmpty && savePath.isNotEmpty && rows.isNotEmpty) {
    contentPath = p.join(savePath, rows.first.currentRelativePath);
  }
  return VideoDownloadJobDetails(
    snapshot: TorrentSnapshot(
      hash: torrentId,
      name: job.resourceTitle?.trim().isNotEmpty == true
          ? job.resourceTitle!.trim()
          : job.title,
      progress: progress,
      phase: _persistedTorrentPhase(job),
      savePath: savePath,
      contentPath: contentPath,
      amountLeft: totalBytes > 0 ? (totalBytes * (1 - progress)).round() : -1,
      totalSizeBytes: totalBytes > 0 ? totalBytes : -1,
      downloadedBytes: totalBytes > 0 ? (totalBytes * progress).round() : 0,
    ),
    files: files,
  );
}

bool _persistedFileIsComplete(String status) =>
    status == VideoDownloadJobFileStatus.downloaded ||
    status == VideoDownloadJobFileStatus.organized ||
    status == VideoDownloadJobFileStatus.imported;

/// 没有实时快照时由持久化的 lifecycle / stage 推出任务阶段（下载阶段之后的
/// 整理 / 字幕 / 入库 / 刮削都意味着数据已下完）。
TorrentPhase _persistedTorrentPhase(VideoDownloadJobRow job) {
  switch (job.lifecycle) {
    case VideoDownloadJobLifecycle.completed:
      return TorrentPhase.finished;
    case VideoDownloadJobLifecycle.cancelled:
      return TorrentPhase.paused;
    case VideoDownloadJobLifecycle.failed:
    case VideoDownloadJobLifecycle.needsAttention:
      return TorrentPhase.error;
  }
  return switch (job.stage) {
    VideoDownloadJobStage.enqueue => TorrentPhase.queued,
    VideoDownloadJobStage.download => TorrentPhase.downloading,
    VideoDownloadJobStage.organize ||
    VideoDownloadJobStage.subtitle ||
    VideoDownloadJobStage.import ||
    VideoDownloadJobStage.scrape => TorrentPhase.finished,
    _ => TorrentPhase.unknown,
  };
}

/// Splits a backend-reported relative path into trusted path segments.
///
/// `TorrentFileEntry.name` is persisted verbatim, so this string is fully
/// backend controlled. It must never reach [p.join] unchecked: join discards
/// its root when the second argument is absolute (`/etc/passwd`, `C:\...`),
/// and `..` segments walk out of the managed root. Either one would let a
/// hostile or broken backend aim file deletion at arbitrary device paths.
/// Returns null when the relative path cannot be trusted.
List<String>? safeManagedRelativeSegments(String relativePath) {
  final String portable = relativePath.replaceAll(r'\', '/').trim();
  if (portable.isEmpty ||
      portable.startsWith('/') ||
      RegExp(r'^[A-Za-z]:').hasMatch(portable)) {
    return null;
  }
  final List<String> segments = portable.split('/');
  if (segments.any((String segment) => segment.isEmpty || segment == '..')) {
    return null;
  }
  return segments;
}

/// Resolves [relativePath] under [root] and proves the result stays inside it.
/// Returns null when the relative path is untrusted or escapes the root.
String? resolveManagedPathWithinRoot({
  required String root,
  required String relativePath,
}) {
  final List<String>? segments = safeManagedRelativeSegments(relativePath);
  if (segments == null) return null;
  final String normalizedRoot = p.normalize(p.absolute(root));
  final String resolved = p.normalize(
    p.absolute(p.joinAll(<String>[normalizedRoot, ...segments])),
  );
  if (!p.isWithin(normalizedRoot, resolved)) return null;
  return resolved;
}

/// 一条已整理任务里随发布的纯音频（BD 附带的 CD / OST / 特典 CD）在本机的绝对路径。
///
/// 整理只搬视频和原盘（种子 moveStorage 到受管来源根 [sourceRoot]），其余文件的
/// `currentRelativePath` 是来源根下的相对路径。取选中、没被跳过、扩展名是纯音频
/// （[isAudioOnlyMediaPath]）的文件行；视频 / 盘内文件不算。路径越出来源根的丢弃。
/// 纯函数，不碰文件系统（存在性由调用方查）。
List<String> videoDownloadJobReleaseAudioPaths({
  required String sourceRoot,
  required Iterable<VideoDownloadJobFileRow> files,
}) => <String>[
  for (final VideoDownloadJobFileRow row in files)
    if (row.selected &&
        row.kind == 'other' &&
        row.status != VideoDownloadJobFileStatus.skipped &&
        row.status != VideoDownloadJobFileStatus.failed &&
        isAudioOnlyMediaPath(row.currentRelativePath))
      ?resolveManagedPathWithinRoot(
        root: sourceRoot,
        relativePath: row.currentRelativePath,
      ),
];

/// Thrown when a delete request removed the durable job but could not remove
/// every managed file: on Windows an open player or the download engine still
/// holds a handle. The job row and the library rows of the files that really
/// went away are already committed when this is thrown, so the surface never
/// gets stuck in a half-deleted state; the caller only reports the remainder.
class VideoDownloadJobFilesNotDeleted implements Exception {
  const VideoDownloadJobFilesNotDeleted(this.paths);

  final List<String> paths;

  @override
  String toString() =>
      '${paths.length} downloaded file(s) could not be '
      'deleted: ${paths.map(p.basename).join(', ')}';
}

/// 剧集任务里的**同包并列作品**行（kg41f2PGdC，见
/// [VideoOrganizationFilePlan.siblingWork]）：合集包里另一部作品的正片。
///
/// 编码是「剧集任务（非 legacy）的 `kind: 'video'` 行、没有集号」——不另立 kind：
/// `video_download_job_files.kind` 有 CHECK 约束，而受管剧集任务里整理器只给认出
/// 集号的正片写 `video`（认不出的一律进 Extras 成 `extra`），所以「剧集 + video +
/// 无集号」此前不可能出现，语义唯一。它仍是 `video`，删除对账「任务的视频是否全
/// 没了」照旧把它算进去：只删本作不会把同种子里还在库的并列作品连坐删掉。
///
/// 下游据此分流：导入阶段按目录单独建合集、不进任务合集；字幕阶段不拿任务身份
/// 给它配字幕；刮削只认任务合集。
bool isVideoDownloadSiblingWorkRow(
  VideoDownloadJobRow job,
  VideoDownloadJobFileRow row,
) =>
    job.mediaKind == VideoMetadataMediaKind.tv.name &&
    job.organizationPolicy != 'legacy' &&
    row.kind == 'video' &&
    row.episode == null;

/// 「下载时跳过特典」自动取消选择的文件行：`selected: false` + `kind: 'extra'`。
///
/// 整理阶段写 `kind: 'extra'` 的行都是选中的（只排布选中文件），手动选卷写的
/// 行是 `kind: 'other'`，所以这两个条件合起来唯一标出自动跳过的特典。
bool _isAutoSkippedExtraRow(VideoDownloadJobFileRow row) =>
    !row.selected && row.kind == 'extra';

/// 用户是否**亲手**选过文件（手动选卷 / 选单文件）。
///
/// 这决定任务是否共享一颗「用户只要其中一部分」的合集 torrent：重新投递要走
/// 暂停添加 + 写优先级（只有 .torrent 元数据能做到），删除只能删选中的文件、
/// 不能让后端连合集一起删。自动跳过的特典不算——那条任务仍是整颗 torrent 的
/// 唯一主人：磁力照常重加、删除照常整颗连文件删，否则磁力任务一掉进重新投递
/// 就永远卡在「需要 .torrent 元数据」，删除还会把特典残片留在盘上。
///
/// 「有没有被跳过的行」（整理排除、完成时的行状态）仍用 `!row.selected`，
/// 那里两种来源的语义相同。
bool _hasUserFileSelection(Iterable<VideoDownloadJobFileRow> rows) => rows.any(
  (VideoDownloadJobFileRow row) =>
      !row.selected && !_isAutoSkippedExtraRow(row),
);

/// Deletes the durable half of a job independently of the active pipeline.
/// Only exact file/link paths recorded by this job are removed; directories
/// are deliberately never deleted recursively (only directories those files
/// leave empty are pruned, see [pruneEmptyVideoDownloadDirectories]), and a
/// backend-reported relative
/// path is only used when it provably resolves inside the observed save path.
///
/// Files are removed before their library rows, and a library row only goes
/// away once its file is really gone: a file kept alive by an open handle
/// stays playable instead of leaving an untracked orphan on disk. The durable
/// job row is always removed, so a partial failure is reportable
/// ([VideoDownloadJobFilesNotDeleted]) instead of leaving behind a job that
/// repeats half of the deletion on every retry.
///
/// [pathMappings] 是该任务所属后端配置档（`job.backendProfileId`）的显式路径
/// 映射（见 [videoDownloadPathMappingsForProfile]）；空 = 只在下载器与本机同视角
/// 时解释 `observedSavePath`。
Future<void> deletePersistedVideoDownloadJob({
  required FushiDatabase database,
  required VideoDownloadJobRow job,
  required bool deleteFiles,
  required Iterable<VideoDownloadPathMapping> pathMappings,
}) async {
  final List<String> undeleted = <String>[];
  if (deleteFiles) {
    final List<VideoDownloadJobFileRow> files = await database
        .getVideoDownloadJobFiles(job.jobId);
    final bool selective = _hasUserFileSelection(files);
    final List<VideoDownloadJobSubtitleRow> subtitles = await database
        .getVideoDownloadJobSubtitles(job.jobId);
    final Set<String> managedPaths = <String>{
      for (final VideoDownloadJobFileRow file in files)
        if (!selective || file.selected)
          if (rootRegistry
                  .tryResolveNullable(file.finalAbsolutePath)
                  ?.trim()
                  .isNotEmpty ==
              true)
            p.normalize(
              rootRegistry.localPathOrEmpty(file.finalAbsolutePath!).trim(),
            ),
      for (final VideoDownloadJobSubtitleRow subtitle in subtitles)
        if (rootRegistry
                .tryResolveNullable(subtitle.finalPath)
                ?.trim()
                .isNotEmpty ==
            true)
          p.normalize(
            rootRegistry.localPathOrEmpty(subtitle.finalPath!).trim(),
          ),
      for (final VideoDownloadJobSubtitleRow subtitle in subtitles)
        if (rootRegistry
                .tryResolveNullable(subtitle.stagedPath)
                ?.trim()
                .isNotEmpty ==
            true)
          p.normalize(
            rootRegistry.localPathOrEmpty(subtitle.stagedPath!).trim(),
          ),
    };
    // `observedSavePath` 是**后端坐标**（外接远端 qBittorrent 报告的是它那台
    // 机器上的路径），必须经路径映射换成本机路径才能拼出要删的文件；映射不到
    // （远端且没配映射）就不走这条兜底，绝不把远端路径当本机路径删（BUG-3539）。
    final String observedSavePath =
        rootRegistry.tryResolveNullable(job.observedSavePath)?.trim() ?? '';
    final String? localSaveRoot = observedSavePath.isEmpty
        ? null
        : videoDownloadRemoteToLocal(
            effectiveVideoDownloadPathMappings(
              pathMappings,
              sameMachineAnchors: <String?>[observedSavePath],
            ),
            observedSavePath,
          );
    if (localSaveRoot != null) {
      for (final VideoDownloadJobFileRow file in files) {
        if (selective && !file.selected) continue;
        if (file.currentRelativePath.trim().isEmpty) continue;
        final String? resolved = resolveManagedPathWithinRoot(
          root: localSaveRoot,
          relativePath: file.currentRelativePath,
        );
        if (resolved == null) {
          engineLog.log(
            'VideoDownloadJobDelete',
            'Refused to delete a backend-reported path that escapes the '
                'observed save path: ${file.currentRelativePath}',
          );
          continue;
        }
        managedPaths.add(resolved);
      }
    }
    final Set<String> removedPaths = <String>{};
    for (final String path in managedPaths) {
      try {
        final FileSystemEntityType type = await FileSystemEntity.type(
          path,
          followLinks: false,
        );
        if (type == FileSystemEntityType.directory) continue;
        if (type == FileSystemEntityType.file) {
          await File(path).delete();
        } else if (type == FileSystemEntityType.link) {
          await Link(path).delete();
        }
        removedPaths.add(path);
      } on Object catch (error, stack) {
        undeleted.add(path);
        engineLog.log(
          'VideoDownloadJobDelete',
          'Failed to delete $path: $error',
          stack,
        );
      }
    }
    if (localSaveRoot != null) {
      await pruneEmptyVideoDownloadDirectories(
        paths: managedPaths,
        root: localSaveRoot,
      );
    }
    final Set<String> removedNormalized = removedPaths
        .map(normalizeVideoPath)
        .toSet();
    final VideoBookRepository repository = VideoBookRepository(database);
    // 原盘标题（BUG-4245）按它背后的真实文件判：蓝光就是 `.mpls` 本身，DVD 是盘的
    // `VIDEO_TS.IFO`（镜像是 `.iso`）——DVD title 路径是虚拟的，从不在删除清单里。
    final List<String> deletedBookUids = <String>[
      for (final VideoBookRow book in await repository.listAll())
        if (removedNormalized.contains(
              normalizeVideoPath(rootRegistry.localPathOrEmpty(book.videoPath)),
            ) ||
            removedNormalized.contains(
              normalizeVideoPath(
                discMemberBackingFilePath(
                  rootRegistry.localPathOrEmpty(book.videoPath),
                ),
              ),
            ))
          book.bookUid,
    ];
    // 整个任务的入库行一次批量删（BUG-2949）：逐行调单条入口时，每集都要
    // 各读一遍 media_images / video_books 全表、各开一个事务、各排一次封面互斥
    // 锁——一季 24 集的种子就是 48 次全表扫描，删除按「集数 × 库大小」变慢。
    if (deletedBookUids.isNotEmpty) {
      await repository.deleteVideoBooksAndReclaimAssets(deletedBookUids);
    }
    database.notifyVideoLibraryChanged();
  }
  await database.deleteVideoDownloadJob(job.jobId);
  if (undeleted.isNotEmpty) {
    throw VideoDownloadJobFilesNotDeleted(List<String>.unmodifiable(undeleted));
  }
}

/// 删完一条任务的文件后，自下而上回收这些文件所在、**已经变空**的目录
/// （fuQcFmZZxb / BUG-3817：整理器建的 `<作品>/Season 01/`、`<作品>/Extras/…`、
/// 种子原目录在文件删光后整棵空壳留在来源里）。
///
/// 只删空目录：`Directory.delete()` 不带 recursive，目录里还有任何东西（用户自己
/// 放的文件、别的任务的文件）就抛错、就此停手，这一支不再往上走。只在 [root]
/// **之内**动，[root] 本身（受管来源根 / 下载保存根）永远保留。best-effort：回收
/// 失败只少删空目录，不影响任务删除。
Future<void> pruneEmptyVideoDownloadDirectories({
  required Iterable<String> paths,
  required String root,
}) async {
  final String normalizedRoot = p.normalize(p.absolute(root));
  // 已删掉（或本来就不存在）的目录：别的路径再走到这里时直接往上，不必重试。
  // 非空目录**不**记：它可能只是因为兄弟空目录还没轮到才非空，后面的路径删完
  // 兄弟后会再试一次。
  final Set<String> gone = <String>{};
  for (final String path in paths) {
    String directory = p.dirname(p.normalize(p.absolute(path)));
    while (p.isWithin(normalizedRoot, directory)) {
      final String key = platformPathKey(directory);
      if (!gone.contains(key)) {
        try {
          final Directory entry = Directory(directory);
          if (await entry.exists()) await entry.delete();
        } on FileSystemException {
          break;
        }
        gone.add(key);
      }
      directory = p.dirname(directory);
    }
  }
}

/// 任务与库行之间没有 id 级外键，唯一纽带是
/// `VideoDownloadJobFiles.finalAbsolutePath`。归一走 [platformPathKey]（绝对化 +
/// Windows 折大小写），**不用** `normalizeVideoPath`——后者不折大小写，Windows 上
/// `D:\x\a.mkv` 与 `d:\x\a.mkv` 会漏命中。
List<VideoDownloadJobFileRow> _jobFilesMatching(
  List<VideoDownloadJobFileRow> files,
  Set<String> pathKeys,
) => <VideoDownloadJobFileRow>[
  for (final VideoDownloadJobFileRow file in files)
    if ((rootRegistry
                .tryResolveNullable(file.finalAbsolutePath)
                ?.trim()
                .isNotEmpty ??
            false) &&
        pathKeys.contains(
          platformPathKey(
            rootRegistry.localPathOrEmpty(file.finalAbsolutePath!).trim(),
          ),
        ))
      file,
];

/// 库侧「同时删除本地文件」**删磁盘之前**必须先跑这一步：把即将消失的
/// [candidatePaths] 在下载后端标成不下载（[TorrentFilePriority.skip]）。
///
/// 顺序不能反。种子还在后端做种时，文件先消失、后端还按 normal 优先级期待它，
/// 下一次校验就把整个种子停掉，同一种子里别的集跟着断。先 skip 再删，中间那一
/// 瞬间后端本来就已经不再期待这个文件。
///
/// best-effort：后端离线 / 不支持文件优先级 / 种子已不在，都只记日志不阻塞删除
/// ——但**不再静默**：以前 `on Object { return false; }` 把所有失败吃掉，用户和
/// 日志两头都看不到「skip 没设上，一会儿种子要停」。
Future<void> prepareVideoDownloadJobsForLocalDelete({
  required FushiDatabase database,
  required Iterable<String> candidatePaths,
  VideoDownloadPipelineService? pipeline,
}) async {
  if (pipeline == null) return;
  final Set<String> keys = <String>{
    for (final String path in candidatePaths) platformPathKey(path),
  };
  if (keys.isEmpty) return;
  // 文件表一次读完按任务分组，不逐任务查（BUG-4748）。
  final Map<String, List<VideoDownloadJobFileRow>> filesByJob = await database
      .getAllVideoDownloadJobFilesByJob();
  for (final VideoDownloadJobRow job in await database.getVideoDownloadJobs()) {
    final List<VideoDownloadJobFileRow> hit = _jobFilesMatching(
      filesByJob[job.jobId] ?? const <VideoDownloadJobFileRow>[],
      keys,
    );
    for (final VideoDownloadJobFileRow file in hit) {
      if (file.backendFileIndex == null) continue;
      await pipeline.skipBackendFile(job, file.backendFileIndex!);
    }
  }
}

/// 库侧删视频且用户勾了「同时删除本地文件」后，把已从磁盘消失的 [deletedPaths]
/// 对账回下载任务——这是 [deletePersistedVideoDownloadJob]（任务侧删 → 联动删库行）
/// 的反方向。
///
/// 命中的任务分两档，判据是**归属**而不是存在性检查：
/// - **这个任务记录过的视频产物（kind=video 文件 + 已落位原盘）被本次删除全部覆盖**
///   （且任务已终态）→ 任务
///   已经没有任何视频产物，删任务行 + 删本任务显式记录过的其余文件（字幕/附件），
///   并**只摘种子、不让下载引擎删数据**（`deleteBackendPayload: false`）：引擎删的
///   是它自己记账的整个 save_path，范围远超本任务记录过的文件。
/// - 否则（只删了部分集 / 有 video 行没记路径 / 任务还在跑）→ 任务保留，只把命中
///   的文件行标 `skipped`，任务页不再把它当已入库文件展示。
///
/// 以前这里拿「其它集的 DB 路径 `File.exists()`」当判据：用户改名、移动、换盘符、
/// qB 改保存路径，判据就翻成「别的视频都没了」，删一集连带整个种子在磁盘上还好好
/// 的其它集一起被删；`finalAbsolutePath` 为空的行被 `continue` 当成「不存在」，是
/// 同方向的第二个洞。归属判据只看这个任务自己记过什么，不问磁盘。
///
/// 全程 best-effort：任务对账失败只记 ErrorLog，视频与文件早已删掉，不回滚。
Future<void> reconcileVideoDownloadJobsAfterLocalDelete({
  required FushiDatabase database,
  required Set<String> deletedPaths,
  VideoDownloadPipelineService? pipeline,
}) async {
  if (deletedPaths.isEmpty) return;
  final Set<String> deletedKeys = <String>{
    for (final String path in deletedPaths) platformPathKey(path),
  };
  // 文件表一次读完按任务分组，不逐任务查（BUG-4748）。快照在循环前取足够：
  // 每个任务的整删 / 标 skipped 只动它自己的文件行，不影响别的任务的判定。
  final Map<String, List<VideoDownloadJobFileRow>> filesByJob = await database
      .getAllVideoDownloadJobFilesByJob();
  for (final VideoDownloadJobRow job in await database.getVideoDownloadJobs()) {
    final List<VideoDownloadJobFileRow> files =
        filesByJob[job.jobId] ?? const <VideoDownloadJobFileRow>[];
    final List<VideoDownloadJobFileRow> hit = _jobFilesMatching(
      files,
      deletedKeys,
    );
    if (hit.isEmpty) continue;
    // 「不在跑」的任务才可能整删。needsAttention 与 failed 同属停泊态（没有 worker
    // 持有它，等人处理）：最常见的是文件已入库、刮削待确认 / 失败停在这里。用户把
    // 它的视频全删了，本身就是对「这条任务怎么处理」的回答——此前只认终态，这类
    // 任务只被标 skipped，非视频资源（扫图 / CD / 字体）与目录永远留在盘上
    // （fuQcFmZZxb / BUG-3817）。active 仍绝不整删：worker 可能正在落文件。
    final bool terminal =
        job.lifecycle == VideoDownloadJobLifecycle.completed ||
        job.lifecycle == VideoDownloadJobLifecycle.cancelled ||
        job.lifecycle == VideoDownloadJobLifecycle.failed ||
        job.lifecycle == VideoDownloadJobLifecycle.needsAttention;
    final Set<int> hitIds = <int>{for (final f in hit) f.id};
    // 任务的视频产物 = 每条 kind=video 行各算一件，加上每张已落位的原盘各算一件
    // （盘内文件行是 kind=other，靠 [videoDownloadJobDiscs] 从路径认回盘，
    // BUG-4245）。只数 video 行的话，纯原盘任务的产物清单永远是空的，库里把它的
    // 内容全删了任务也不会整删（gfaUPNp-EI）。
    final List<Set<int>> products = <Set<int>>[
      for (final VideoDownloadJobFileRow file in files)
        if (file.kind == 'video') <int>{file.id},
      for (final VideoDownloadJobDisc disc in videoDownloadJobDiscs(files))
        disc.fileIds,
    ];
    // 「这个任务的视频产物全没了」= 至少有一件产物，且每件都被本次删除覆盖：
    // video 行要在命中里，原盘要整张盘的文件行都在命中里。没记路径的 video 行
    // 不算被覆盖——判不出它指向哪，就不能拿它当整删的依据。
    final bool allVideoProductsDeleted =
        products.isNotEmpty &&
        products.every((Set<int> ids) => hitIds.containsAll(ids));
    try {
      if (terminal && allVideoProductsDeleted) {
        if (pipeline != null) {
          await pipeline.deleteJob(
            job.jobId,
            deleteFiles: true,
            deleteBackendPayload: false,
          );
        } else {
          // 没有流水线 = 拿不到核对过身份的后端绑定：只按同机视角解释任务的
          // 后端保存位置，远端坐标不解释、不删（已整理文件仍按
          // finalAbsolutePath 精确删除）。
          await deletePersistedVideoDownloadJob(
            database: database,
            job: job,
            deleteFiles: true,
            pathMappings: const <VideoDownloadPathMapping>[],
          );
        }
      } else {
        final int now = DateTime.now().millisecondsSinceEpoch;
        for (final VideoDownloadJobFileRow file in hit) {
          await database.updateVideoDownloadJobFile(
            file.id,
            VideoDownloadJobFilesCompanion(
              status: const Value<String>(VideoDownloadJobFileStatus.skipped),
              updatedAt: Value<int>(now),
            ),
          );
        }
      }
    } on Object catch (error, stack) {
      engineLog.log(
        'VideoDownloadJobReconcile',
        'Failed to reconcile job ${job.jobId} after local delete: $error',
        stack,
      );
    }
  }
}

typedef VideoDownloadBackendResolver =
    Future<VideoDownloadBackendBinding?> Function(VideoDownloadJobRow job);

/// 手动「按域入库」任务完成下载后的整包导入端口（AppModel 接线
/// `DiscoveryImportExecutor.importPaths`；null = 本设备不支持该类任务）。
typedef VideoDownloadDiscoveryImporter =
    Future<DiscoveryImportOutcome> Function(
      DiscoveryMediaKind kind,
      List<String> absolutePaths,
    );

/// 已完成的受管任务，但目标来源已不存在（删来源后 FK 置空 / 指向已删行，
/// BUG-2776）。它的种子存储仍在旧来源根下做种，不再归任何来源所有：文件被删
/// 后引擎续传会在旧位置重建目录并重新下载。这类种子必须从引擎摘掉。
bool videoDownloadJobIsOrphanedCompletedSeed(
  VideoDownloadJobRow job, {
  required Set<int> liveSourceIds,
}) {
  if (job.lifecycle != VideoDownloadJobLifecycle.completed ||
      !videoDownloadJobUsesManagedSource(job)) {
    return false;
  }
  final int? sourceId = job.targetSourceId;
  return sourceId == null || !liveSourceIds.contains(sourceId);
}

/// Resume ids that remain owned by the v78 pipeline after legacy JSON files
/// have been archived. New library jobs keep completed torrents alive so upload
/// policy, seeding and task metrics continue across restarts. Legacy imports
/// retain their historical terminal-state cleanup contract.
///
/// [liveSourceIds]：当前存在的来源 id。完成后来源已被删的受管任务不再保留
/// （[videoDownloadJobIsOrphanedCompletedSeed]，BUG-2776）。
Set<String> legacyEmbeddedTorrentResumeIds(
  Iterable<VideoDownloadJobRow> jobs, {
  required Set<int> liveSourceIds,
}) {
  final Set<String> ids = <String>{};
  for (final VideoDownloadJobRow job in jobs) {
    if (job.backendKind != 'embedded' ||
        job.lifecycle == VideoDownloadJobLifecycle.cancelled ||
        (job.organizationPolicy == 'legacy' &&
            job.lifecycle == VideoDownloadJobLifecycle.completed) ||
        videoDownloadJobIsOrphanedCompletedSeed(
          job,
          liveSourceIds: liveSourceIds,
        )) {
      continue;
    }
    for (final String? candidate in <String?>[
      job.backendTaskId,
      job.torrentHash,
    ]) {
      final String normalized = candidate?.trim().toLowerCase() ?? '';
      if (normalized.isNotEmpty) ids.add(normalized);
    }
  }
  return ids;
}

/// 从 Drift 真相源重建内置引擎的 resume keepIds（任务行 + 当前来源）。
Future<Set<String>> loadEmbeddedTorrentResumeIds(FushiDatabase database) async {
  final Set<int> liveSourceIds = <int>{
    for (final MediaSourceRow source in await database.getAllMediaSources())
      source.id,
  };
  return legacyEmbeddedTorrentResumeIds(
    await database.getVideoDownloadJobs(),
    liveSourceIds: liveSourceIds,
  );
}

/// 下载后端此刻的状态不让这一步往下走（分类建不出来、拒收种子、任务不见了、种子里没有可见文件）：
/// 运行期状态，不是编程错误。阶段的失败处理照常记进 `lastError`、按退避重试 / 落 failed。
class VideoDownloadBackendRejected implements Exception {
  const VideoDownloadBackendRejected(this.message);

  final String message;

  @override
  String toString() => message;
}

/// [loadEmbeddedTorrentResumeIds] 的变更流：任务表或来源表变了就按同一判据
/// （[legacyEmbeddedTorrentResumeIds]）从观察交来的行重算，**集合真变了才发**。
///
/// 下载中的任务每轮都写行（进度、观察到的落盘路径、租约认领 / 续期），但这些写入
/// 不改变哪些行持有哪颗种子；保留登记只关心集合本身，所以这里按集合相等去重，进度
/// 写入不会一路传到宿主（BUG-5692）。订阅一开始两张表各交一次快照后发首个集合。
Stream<Set<String>> watchEmbeddedTorrentResumeIds(FushiDatabase database) {
  late final StreamController<Set<String>> controller;
  StreamSubscription<List<VideoDownloadJobRow>>? jobsWatch;
  StreamSubscription<Set<int>>? sourcesWatch;
  List<VideoDownloadJobRow>? jobs;
  Set<int>? liveSourceIds;
  Set<String>? published;
  void derive() {
    final List<VideoDownloadJobRow>? currentJobs = jobs;
    final Set<int>? currentSources = liveSourceIds;
    if (currentJobs == null || currentSources == null) return;
    final Set<String> ids = legacyEmbeddedTorrentResumeIds(
      currentJobs,
      liveSourceIds: currentSources,
    );
    final Set<String>? previous = published;
    if (previous != null &&
        previous.length == ids.length &&
        previous.containsAll(ids)) {
      return;
    }
    published = ids;
    controller.add(Set<String>.unmodifiable(ids));
  }

  controller = StreamController<Set<String>>(
    onListen: () {
      jobsWatch = database.watchVideoDownloadJobs().listen((
        List<VideoDownloadJobRow> rows,
      ) {
        jobs = rows;
        derive();
      }, onError: controller.addError);
      sourcesWatch = database.watchMediaSourceIds().listen((Set<int> ids) {
        liveSourceIds = ids;
        derive();
      }, onError: controller.addError);
    },
    onCancel: () async {
      await jobsWatch?.cancel();
      await sourcesWatch?.cancel();
    },
  );
  return controller.stream;
}

class VideoDownloadPipelineActionRequired implements Exception {
  const VideoDownloadPipelineActionRequired(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 刮削失败只因为资料源暂时不可用（网络 / 5xx / 限流）：刮削阶段唯一按退避
/// 重试的失败，次数用完落 failed。
class VideoDownloadScrapeProviderUnavailable implements Exception {
  const VideoDownloadScrapeProviderUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 要下载的内容已经有任务管着：同一后端 fingerprint 下同一颗 torrent 已有任务
/// （[VideoDownloadPipelineService.enqueue]），或同一卷的文件已被另一个未完成
/// 手动任务选中。与别的「需要处理」区分开，调用方据此提示「已在队列」、按已入队
/// 计数，而不是当成失败（BUG-4270）。[existingJobId] / [existingLifecycle] 指向
/// 管着它的那条任务，调用方可据此挂接（订阅）或提示去下载页处理。
class VideoDownloadAlreadyQueued extends VideoDownloadPipelineActionRequired {
  const VideoDownloadAlreadyQueued(
    super.message, {
    this.existingJobId,
    this.existingLifecycle,
  });

  final String? existingJobId;
  final String? existingLifecycle;
}

class VideoDownloadLeaseLost implements Exception {
  const VideoDownloadLeaseLost();

  @override
  String toString() => 'video download worker lease was lost';
}

typedef VideoDownloadLeaseRenew = Future<bool> Function();

/// Keeps a claimed database row alive while one external stage is running.
///
/// A renewal failure is deliberately treated as ownership loss, even when it
/// was caused by a transient database error. Continuing an external side
/// effect without a provable claim is less safe than letting the next worker
/// reconcile the persisted stage.
class VideoDownloadLeaseGuard {
  VideoDownloadLeaseGuard({
    required Duration leaseDuration,
    required VideoDownloadLeaseRenew renew,
  }) : _renew = renew,
       _heartbeatInterval = Duration(
         microseconds: leaseDuration.inMicroseconds ~/ 3 > 0
             ? leaseDuration.inMicroseconds ~/ 3
             : 1,
       );

  final VideoDownloadLeaseRenew _renew;
  final Duration _heartbeatInterval;

  Timer? _timer;
  Future<void>? _activeRenewal;
  bool _lost = false;
  bool _released = false;
  bool _stopped = false;

  void start() {
    if (_timer != null || _stopped || _released || _lost) return;
    _timer = Timer.periodic(_heartbeatInterval, (_) => _scheduleRenewal());
  }

  void ensureHeld() {
    if (_lost || _released) throw const VideoDownloadLeaseLost();
  }

  void markLost() {
    if (_released || _stopped) return;
    _lost = true;
    _timer?.cancel();
    _timer = null;
  }

  /// Called only after a successful CAS that intentionally releases the row.
  void markReleased() {
    _released = true;
    _timer?.cancel();
    _timer = null;
  }

  Future<void> stop() async {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
    await _activeRenewal;
  }

  void _scheduleRenewal() {
    if (_stopped || _released || _lost || _activeRenewal != null) return;
    late final Future<void> run;
    run = _renewOnce().whenComplete(() {
      if (identical(_activeRenewal, run)) _activeRenewal = null;
    });
    _activeRenewal = run;
    unawaited(run);
  }

  Future<void> _renewOnce() async {
    bool renewed = false;
    try {
      renewed = await _renew();
    } on Object catch (error, stack) {
      // 语义不变：续期异常照旧按「租约丢失」处理。但必须记账——BUG-2119 里一条
      // 续期 UPDATE 拿到 SQLITE_BUSY 后就是在这里被静默吞掉的，那条挂起的写语句
      // 随后毒化了整条数据库连接（每次 COMMIT 都抛「SQL statements in progress」），
      // 错误日志里却看不到第一现场。
      engineLog.log('VideoDownloadLeaseGuard.renew', error, stack);
      renewed = false;
    }
    if (!renewed && !_released && !_stopped) markLost();
  }
}

/// v78 持久任务执行器。每轮只推进一个阶段，阶段意图和文件级检查点先落 Drift，
/// 再执行后端/网络/文件副作用；进程退出后下一次 claim 从持久 stage 继续。
/// 任务页 / 小组件读实时种子快照的入口：订阅 + 立刻补拉。由管线的快照总线
/// （[TorrentObservationHub]）实现，观测方不自建 Timer 去拉后端。
abstract interface class VideoDownloadTaskSnapshotSource {
  /// 订阅 [jobs] 的实时快照（以持久任务 id 为键）。有订阅者时每个后端绑定一个
  /// 轮询循环，多处订阅同一后端共用它。
  Stream<Map<String, TorrentSnapshot>> watchTaskSnapshots(
    Iterable<VideoDownloadJobRow> jobs,
  );

  /// 用户动作后立刻补拉一轮（不等下一个轮询节拍）。
  void refreshTaskSnapshots();
}

/// 内置引擎接到一个新任务之后的 resume checkpoint（保留集合按库刷新 + 强制落盘）。
typedef DownloadEmbeddedCheckpoint =
    Future<void> Function(VideoDownloadJobRow job);

/// 「只下载」任务完成后的后续（有声书：排进转录后入库队列）。
typedef DownloadOnlyCompletedHandler =
    Future<void> Function(DiscoveryMediaKind kind, List<String> paths);

/// 发布里随附的纯音频（CD / OST）交给音乐库。
typedef DownloadReleaseAudioHandOff =
    Future<void> Function(MediaSourceRow source, List<String> audioPaths);

/// 存量补搬把外挂件搬走后，按搬走前的路径重扫所在音乐来源。
typedef DownloadReleaseCompanionsRelocated =
    Future<void> Function(List<String> movedFromPaths);

/// 管线向宿主要的能力（架构重构 N4，审计 app-server-download-runtime-fork）。
///
/// 以前这些是管线构造器上的可空钩子：管线加一个钩子，宿主不接也编得过，服务端于是静默缺
/// 功能。现在它们是这一个 `@hostAssembly` 类的 required [HostSlot]：管线新增一项能力 = 这里
/// 加一个槽位，下载运行时的两处宿主装配（app / fushi_server）和所有测试一起编不过，必须
/// 明说「接了 / 不适用 / 未接」。没接的那些由 [slots] 列出，`server-parity-gaps.md` 的
/// 下载运行时钩子表由它生成。
@hostAssembly
final class VideoDownloadPipelineHooks {
  const VideoDownloadPipelineHooks({
    required this.embeddedCheckpoint,
    required this.downloadOnlyCompleted,
    required this.updateFeed,
    required this.discArtwork,
    required this.releaseAudio,
    required this.releaseCompanionsRelocated,
  });

  /// 内置引擎接到新任务后的 resume checkpoint：流水线等它跑完才把 `stage=download`
  /// 写进库（进程在下一次周期保存前被杀，刚投递的任务也能续传）。
  final HostSlot<DownloadEmbeddedCheckpoint> embeddedCheckpoint;

  /// 「只下载」任务（`download-only-<域>` 策略，如 CoreAudio/TMW 合集单卷）完成之后调一次：
  /// 参数是该任务落盘的已选文件绝对路径。这类任务不能改走 importAfterDownload（同包多卷的
  /// 种子槽位接力挂在「只下载」上），宿主要在下完后做的事（有声书：排进转录后入库队列）从
  /// 这里接。此刻任务已经完成并落库，端口抛的异常只记日志、不回滚任务。
  final HostSlot<DownloadOnlyCompletedHandler> downloadOnlyCompleted;

  /// 订阅新集等更新提醒的投递口（app：UpdateFeedService）。
  final HostSlot<UpdateFeedPublisher> updateFeed;

  /// 下载的原盘入库后、盘合集就绪时调用（BUG-4245）：补盘面图（与扫描导入同一份）。没接 =
  /// 合集照常入库，回落刮削图。
  final HostSlot<DiscCollectionReadyHook> discArtwork;

  /// 任务入库后，种子里随发布的纯音频（BD 附带的 CD / OST / 特典 CD）交给音乐库：参数是任务的
  /// 受管视频来源和这些音频在本机的绝对路径（[videoDownloadJobReleaseAudioPaths]）。下载入库
  /// 不走来源扫描，不交接的话新下载发布里的 CD 永远进不了音乐库。端口抛的异常只记日志，不回滚
  /// 入库（[VideoDownloadPipelineService.replayReleaseAudioHandOff] 还会再交一次）。
  final HostSlot<DownloadReleaseAudioHandOff> releaseAudio;

  /// 存量补搬（[VideoDownloadPipelineService.relocateStrandedReleaseCompanions]）把外挂件从原
  /// 发布目录搬走后调用，参数是它们**搬走前**的本机绝对路径：宿主据此重扫那些曲目所在的音乐
  /// 来源，把已不在的曲目对账掉。抛错只记日志。
  final HostSlot<DownloadReleaseCompanionsRelocated> releaseCompanionsRelocated;

  /// 全部槽位（钩子表由其中没接的那些生成）。
  List<HostSlotEntry> get slots => <HostSlotEntry>[
    HostSlotEntry('embeddedCheckpoint', embeddedCheckpoint),
    HostSlotEntry('downloadOnlyCompleted', downloadOnlyCompleted),
    HostSlotEntry('updateFeed', updateFeed),
    HostSlotEntry('discArtwork', discArtwork),
    HostSlotEntry('releaseAudio', releaseAudio),
    HostSlotEntry('releaseCompanionsRelocated', releaseCompanionsRelocated),
  ];
}

class VideoDownloadPipelineService implements VideoDownloadTaskSnapshotSource {
  VideoDownloadPipelineService({
    required this.database,
    required this.resourceRegistry,
    required this.backendResolver,
    required this.scrapeCoordinator,
    required this.hooks,
    VideoSubtitleRegistry? subtitleRegistry,
    VideoSubtitleRegistrySource? subtitleRegistrySource,
    this.subtitleAligner,
    String? defaultContentLanguage,
    VideoDownloadSubtitleLanguagesReader? subtitleLanguages,
    this.subtitleLanguageResolver,
    this.discoveryImporter,
    this.manualTorrentDirectory,
    Iterable<String>? preferredSubtitleLanguages,
    String? workerId,
    this.pollInterval = const Duration(seconds: 5),
    this.leaseDuration = const Duration(minutes: 2),
    VideoCoverExtractor? coverExtractor,
    this.videoCoversDirectory,
    this.skipDownloadExtras,
    this.defaultTargetSourceId,
    DateTime Function()? now,
  }) : assert(
         subtitleRegistry == null || subtitleRegistrySource == null,
         'pass either subtitleRegistry or subtitleRegistrySource, not both',
       ),
       subtitleRegistrySource =
           subtitleRegistrySource ??
           (subtitleRegistry == null
               ? null
               : FixedVideoSubtitleRegistrySource(subtitleRegistry)),
       assert(
         subtitleLanguages == null ||
             (preferredSubtitleLanguages == null &&
                 defaultContentLanguage == null),
         'pass either fixed subtitle languages or a subtitleLanguages reader',
       ),
       _subtitleLanguages =
           subtitleLanguages ??
           _fixedSubtitleLanguages(
             VideoDownloadSubtitleLanguages(
               preferred: preferredSubtitleLanguages ?? const <String>[],
               defaultContentLanguage: defaultContentLanguage,
             ),
           ),
       workerId = workerId ?? 'video-${generateVideoDownloadInstallationId()}',
       _coverExtractor = coverExtractor ?? extractVideoCover,
       _videoRepository = VideoBookRepository(database),
       _now = now ?? DateTime.now {
    _snapshotHub = TorrentObservationHub(now: _now);
  }

  final FushiDatabase database;
  final VideoResourceRegistry resourceRegistry;

  /// 字幕阶段的来源入口：每进一次字幕阶段借一份、阶段结束归还（见
  /// video_subtitle_registry_source.dart）。构造时传 `subtitleRegistry` 等于固定一份
  /// （[FixedVideoSubtitleRegistrySource]）；null = 本机没配字幕。
  final VideoSubtitleRegistrySource? subtitleRegistrySource;

  /// 装 sidecar 前按视频内嵌字幕轨对时间轴（见 embedded_reference_subtitle_sync.dart）；
  /// null = 不对齐。算法是确定性的，所以续跑时按内容认领已落盘文件照样成立。
  final AutomaticSubtitleAligner? subtitleAligner;

  /// 全局字幕语言设置（显式字幕语言 `jimakuDefaultLanguage` + 默认内容语言），每轮
  /// 字幕阶段开头读一次、整轮共用：构造时传固定值（app：设置改了整套重建管线），
  /// 或传 `subtitleLanguages` 读取器（服务端：WebUI 改了下一轮即生效，在飞的那一轮
  /// 不受影响）。见 [VideoDownloadSubtitleLanguages]。
  final VideoDownloadSubtitleLanguagesReader _subtitleLanguages;

  static VideoDownloadSubtitleLanguagesReader _fixedSubtitleLanguages(
    VideoDownloadSubtitleLanguages value,
  ) =>
      () => value;

  /// 按作品的字幕语言（见 video_download_subtitle_language.dart）。字幕阶段先问它：
  /// 拿到语言码就当作用户对**这部作品**的显式选择（硬过滤 + 排序首选），压过
  /// 全局的显式字幕语言；null = 不表态，走原来的全局链。解析器抛异常
  /// 与本阶段其它异常同等处理（任务按可重试 / needsAttention 落库），**不吞**：
  /// 它读的是本进程内的偏好，抛了就是偏好层坏了，不能伪装成「没记过语言」。
  final VideoDownloadSubtitleLanguageResolver? subtitleLanguageResolver;
  final VideoDownloadBackendResolver backendResolver;
  final VideoSourceScrapeCoordinator scrapeCoordinator;

  /// 宿主能力钩子（[VideoDownloadPipelineHooks]：全部 required，没有的写明原因）。
  final VideoDownloadPipelineHooks hooks;

  /// 见 [VideoDownloadDiscoveryImporter]。
  final VideoDownloadDiscoveryImporter? discoveryImporter;

  /// 手动任务 .torrent 元数据的落盘目录（`<jobId>.torrent`）。null 时手动
  /// 任务只接受磁力链接。
  final Directory? manualTorrentDirectory;

  /// 订阅新集提醒的配图抽取（默认 [extractVideoCover]，ffmpeg 抽帧）；测试注入。
  final VideoCoverExtractor _coverExtractor;

  /// 封面来源账本（`cover_meta.json`）所在目录；null = `VideoStorage.coversDir()`。
  final Directory? videoCoversDirectory;
  final String workerId;
  final Duration pollInterval;
  final Duration leaseDuration;

  /// 全局偏好「下载时跳过特典」（PV / CM / 预告 / NCOP / NCED / 菜单 / 特典…）。
  ///
  /// 每轮观察下载时现读（用户中途改开关，对还没做过决定的任务立即生效）；
  /// null = 永不跳过——服务端与既有测试不装配它，行为与加这个开关之前一致。
  /// 只作用于 `library` 策略任务，且每条任务只决定一次（见
  /// [_skipExtrasIfRequested]）。
  final bool Function()? skipDownloadExtras;

  /// 已判定「没有可跳的特典」的任务（无特典 / 全是特典）。种子文件列表拿到后
  /// 就不会再变，判一次就够：不记下来的话开关打开期间每轮轮询都要再列一次
  /// 文件（外接 qBittorrent 上是每 5 秒一次 HTTP）。刻意只放内存、不落全选的
  /// 文件行——落行会把普通任务变成「有文件行」的形态，改变既有非选择性路径；
  /// 进程重启后各任务重判一次，代价可以忽略。
  final Set<String> _extrasDecidedJobIds = <String>{};

  /// 本进程里已经把自动跳过的特典优先级写进后端的任务。后端任务是整颗重加的
  /// （重新投递、进程重启后的首次观察），skip 优先级不会跟着回来，所以
  /// 不在这个集合里的、带自动跳过特典行的任务，观察时要重写一次。
  final Set<String> _extrasSkipAppliedJobIds = <String>{};

  /// 当前默认的受管视频来源（app = 用户选的下载来源，没选取第一个可用的；服务端
  /// = 它自己的下载来源）。任务目标来源被删后重试时用来重绑（BUG-2755）；null =
  /// 装配方不提供，重试只能改绑到订阅的当前来源。
  final Future<int?> Function()? defaultTargetSourceId;

  final VideoBookRepository _videoRepository;
  final VideoDownloadOrganizer _organizer = const VideoDownloadOrganizer();

  /// 所有落库时刻（claim / 续期 / CAS 推进 / updatedAt）的唯一时钟，与
  /// [VideoDownloadSubscriptionService] 同形。租约到期是这个时钟上的算术，
  /// 测试注入手动时钟后租约边界就与调度延迟无关。
  final DateTime Function() _now;

  /// 种子快照总线：管线观察、任务面板、小组件读同一个后端绑定时共用一次拉取。
  late final TorrentObservationHub _snapshotHub;

  /// 本轮 drain 的起点：观察阶段只复用不早于它的快照，于是一轮里同一后端只列
  /// 一次、结果分给本轮各任务。
  DateTime? _drainRoundStartedAt;

  /// 一次性读取（[loadTaskSnapshots]）复用快照的窗口：任务页、小组件、打开目录
  /// 前后脚读同一后端时共用一次拉取。
  static const Duration _snapshotReuseWindow = Duration(seconds: 1);

  Timer? _timer;
  bool _running = false;
  bool _disposed = false;
  VideoDownloadLeaseGuard? _activeLease;
  String? _activeJobId;

  Future<String> enqueue(VideoDownloadEnqueueRequest request) async {
    final MediaSourceRow? source = await database.getMediaSourceById(
      request.targetSourceId,
    );
    _validateManagedSource(source);
    if (request.maxAttempts <= 0) {
      throw ContractError.value(
        request.maxAttempts,
        'maxAttempts',
        'must be positive',
      );
    }
    final String? rawHash = request.resource.infoHash?.trim().toLowerCase();
    final String? hash = rawHash == null || rawHash.isEmpty ? null : rawHash;
    final String fingerprint = request.backendTarget.fingerprint;
    // 查重与插入同一事务：`(fingerprint, torrent_hash)` 部分唯一索引只当最后一道
    // 一致性护栏，重复入队在这里变成领域结果（BUG-4270），并发提交也不会在查完
    // 与插入之间撞索引冒出原始 SqliteException / DriftRemoteException。
    final ({String jobId, bool revived}) claim = await database.transaction(
      () async {
        if (hash != null) {
          final VideoDownloadJobRow? existing = await database
              .findVideoDownloadJobByFingerprintAndTorrentHash(
                fingerprint,
                hash,
              );
          if (existing != null) {
            if (await _isOrphanedFromSource(existing)) {
              // BUG-2755：旧任务停在 failed / needsAttention、目标来源又已失效
              // —— 改绑到本次请求的来源，事务提交后按用户重试恢复。
              await database.updateVideoDownloadJob(
                existing.jobId,
                VideoDownloadJobsCompanion(
                  targetSourceId: Value<int?>(request.targetSourceId),
                  updatedAt: Value<int>(_now().millisecondsSinceEpoch),
                ),
              );
              return (jobId: existing.jobId, revived: true);
            }
            // 还在跑 / 已完成 / 失败但来源可用：已有任务管着这颗种子。不偷偷
            // 复活失败任务（用户应在下载页知情地重试），交给调用方按「已在队列」处理。
            throw VideoDownloadAlreadyQueued(
              'This torrent is already queued by job ${existing.jobId} '
              '(${existing.lifecycle})',
              existingJobId: existing.jobId,
              existingLifecycle: existing.lifecycle,
            );
          }
        }
        final int now = _now().millisecondsSinceEpoch;
        final String jobId = generateVideoDownloadInstallationId();
        await database.upsertVideoDownloadJob(
          VideoDownloadJobsCompanion(
            jobId: Value<String>(jobId),
            resourceProvider: Value<String>(
              persistedVideoResourceProviderId(request.resource),
            ),
            selectedResourceId: Value<String>(request.resource.remoteId),
            resourceTitle: Value<String?>(request.resource.title),
            torrentHash: Value<String?>(hash),
            // 候选自带的持久磁链随任务落库（BUG-1784）：重启/重试直接用它物化
            // payload，不再依赖回索引器重搜发布名——搜不回条目会把还活着的资源
            // 误报成 notFound。
            magnetUri: Value<String?>(_persistableMagnetOf(request.resource)),
            metadataProvider: Value<String?>(request.media.providerId),
            externalId: Value<String?>(request.media.mediaId),
            mediaKind: Value<String>(request.media.mediaKind.name),
            discoveryCategory: Value<String?>(
              request.media.discoveryCategory.name,
            ),
            // v94（BUG-2003）：发现页完整身份随任务落库。原名/别名/全部外部 id 是
            // subtitle 阶段与 scrape 阶段的输入，不能在入队这一刻降维成显示名。
            identityJson: Value<String?>(
              encodeVideoMediaReference(request.media),
            ),
            title: Value<String>(request.media.title),
            year: Value<int?>(request.media.year),
            season: Value<int?>(request.media.season),
            coverUrl: Value<String?>(request.coverUrl),
            backendKind: Value<String>(request.backendTarget.kind),
            backendProfileId: Value<String?>(request.backendTarget.profileId),
            fingerprint: Value<String>(request.backendTarget.fingerprint),
            category: Value<String?>(request.backendTarget.category),
            targetSourceId: Value<int?>(request.targetSourceId),
            organizationPolicy: const Value<String>('library'),
            subtitlePolicy: Value<String>(request.subtitlePolicy.name),
            lifecycle: const Value<String>(VideoDownloadJobLifecycle.active),
            stage: const Value<String>(VideoDownloadJobStage.enqueue),
            priority: Value<int>(request.priority),
            maxAttempts: Value<int>(request.maxAttempts),
            createdAt: Value<int>(now),
            updatedAt: Value<int>(now),
          ),
        );
        return (jobId: jobId, revived: false);
      },
    );
    if (claim.revived) {
      await retryJob(claim.jobId);
    } else {
      wake();
    }
    return claim.jobId;
  }

  /// 任务停在 failed / needsAttention、文件还没落进来源、而目标来源已失效。
  Future<bool> _isOrphanedFromSource(VideoDownloadJobRow job) async =>
      videoDownloadJobTargetSourceRebindable(job) &&
      (job.lifecycle == VideoDownloadJobLifecycle.failed ||
          job.lifecycle == VideoDownloadJobLifecycle.needsAttention) &&
      await _usableSourceId(job.targetSourceId) == null;

  /// 手动添加任务：与搜索出的资源同走本管线（同任务列表、同优先级/重试/删除
  /// 操作）。视频任务走完整 organize/subtitle/import 流程；[DiscoveryMediaKind]
  /// 任务下载后整包交给 [discoveryImporter] 按域入库。没有发现身份，故完成后
  /// 不进 scrape 阶段。
  Future<String> enqueueManual(
    VideoDownloadManualEnqueueRequest request,
  ) async {
    final String? magnet = request.magnetUri?.trim();
    final InspectedTorrentMetainfo? metainfo = request.metainfo;
    if ((magnet == null || magnet.isEmpty) == (metainfo == null)) {
      throw ContractError(
        'exactly one of magnetUri and metainfo must be provided',
      );
    }
    final String? hash =
        metainfo?.torrentId ?? parseMagnetInfoHash(magnet ?? '');
    if (hash == null || hash.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The magnet link has no verifiable info hash',
      );
    }
    final String title = request.title.trim();
    if (title.isEmpty) {
      throw ContractError.value(request.title, 'title', 'must not be blank');
    }
    if (request.maxAttempts <= 0) {
      throw ContractError.value(
        request.maxAttempts,
        'maxAttempts',
        'must be positive',
      );
    }
    Set<int>? selectedFileIndexes = request.selectedFileIndexes;
    if (selectedFileIndexes != null) {
      if (metainfo == null || selectedFileIndexes.isEmpty) {
        throw ContractError(
          'selectedFileIndexes requires non-empty .torrent metainfo selection',
        );
      }
      final Set<int> available = <int>{
        for (final InspectedTorrentFile file in metainfo.files) file.index,
      };
      if (available.isEmpty || !available.containsAll(selectedFileIndexes)) {
        throw ContractError.value(
          selectedFileIndexes,
          'selectedFileIndexes',
          'selection contains an index absent from metainfo',
        );
      }
      // 原盘只能整张下（BUG-4245）：选了盘里任何一个文件就补齐整张盘，半张盘既
      // 播不了也入不了库。
      selectedFileIndexes = expandDownloadSelectionToWholeDiscs(
        selectedFileIndexes,
        <int, String>{
          for (final InspectedTorrentFile file in metainfo.files)
            file.index: file.path,
        },
      );
      // 选中了全部文件 = 整颗 torrent：按普通任务建。否则落库的「选择」没有
      // 一个跳过项，add 阶段 [_applyPersistedFileSelection] 会判它不完整而卡死。
      if (selectedFileIndexes.containsAll(available)) {
        selectedFileIndexes = null;
      }
    }
    final DiscoveryMediaKind? discoveryKind = request.discoveryKind;
    final bool video = discoveryKind == null;
    if (video && !request.importAfterDownload) {
      throw ContractError('video tasks cannot use download-only policy');
    }
    if (video) {
      final MediaSourceRow? source = request.targetSourceId == null
          ? null
          : await database.getMediaSourceById(request.targetSourceId!);
      _validateManagedSource(source);
    } else if (request.importAfterDownload && discoveryImporter == null) {
      throw const VideoDownloadPipelineActionRequired(
        'Importing this content kind is not supported on this device',
      );
    }
    final VideoDownloadJobRow? duplicate = await database
        .findVideoDownloadJobByFingerprintAndTorrentHash(
          request.backendTarget.fingerprint,
          hash.toLowerCase(),
        );
    // 同包多卷（CoreAudio/TMW：一颗合集 torrent、每卷一个只下载任务）：后一卷
    // 不再被拒，而是建成独立任务、先不占 torrentHash 槽位，在 enqueue 阶段等
    // 持有者完成时摘掉 torrent 再接手（见 [_enqueueTorrent]）。一颗 torrent 同时
    // 仍只归一个任务管，后端里不会出现两个任务争同一个种子的优先级/删除权。
    final bool waitsForPackHolder =
        duplicate != null &&
        !video &&
        !request.importAfterDownload &&
        _releasesPackSlot(duplicate);
    if (duplicate != null && !waitsForPackHolder) {
      throw VideoDownloadAlreadyQueued(
        'This torrent is already managed by job ${duplicate.jobId}; '
        'remove that task before selecting another volume from the same pack',
        existingJobId: duplicate.jobId,
        existingLifecycle: duplicate.lifecycle,
      );
    }
    await _rejectOverlappingPackSelection(
      fingerprint: request.backendTarget.fingerprint,
      torrentHash: hash.toLowerCase(),
      selectedFileIndexes: selectedFileIndexes,
    );
    final String jobId = generateVideoDownloadInstallationId();
    if (metainfo != null) {
      final Directory? directory = manualTorrentDirectory;
      if (directory == null) {
        throw const VideoDownloadPipelineActionRequired(
          'Torrent file storage is not configured on this device',
        );
      }
      // 元数据字节先落盘再建任务行：任务在任何后续阶段重启后都能从
      // `<jobId>.torrent` 重新物化 payload（对齐 magnet 走 magnetUri 列）。
      await directory.create(recursive: true);
      await File(
        p.join(directory.path, '$jobId.torrent'),
      ).writeAsBytes(metainfo.bytes, flush: true);
    }
    final int now = _now().millisecondsSinceEpoch;
    await database.transaction(() async {
      await database.upsertVideoDownloadJob(
        VideoDownloadJobsCompanion(
          jobId: Value<String>(jobId),
          resourceProvider: const Value<String>(
            kManualVideoDownloadResourceProvider,
          ),
          selectedResourceId: Value<String>(hash),
          resourceTitle: Value<String?>(
            request.resourceTitle?.trim().isNotEmpty == true
                ? request.resourceTitle!.trim()
                : title,
          ),
          // 排在同包持有者后面的任务先不占槽位（唯一索引只约束非空值）；
          // hash 仍在 selectedResourceId 里，轮到它时由 enqueue 阶段写入。
          torrentHash: Value<String?>(
            waitsForPackHolder ? null : hash.toLowerCase(),
          ),
          magnetUri: Value<String?>(magnet),
          metadataProvider: Value<String?>(request.metadataProvider),
          externalId: Value<String?>(request.externalId),
          // mediaKind 的值域按 organizationPolicy 分治：视频任务放
          // VideoMetadataMediaKind.name（organize/import 消费），discovery 任务放
          // DiscoveryMediaKind.name（仅展示与 import 阶段消费，二者不交叉读）。
          mediaKind: Value<String>(
            video ? request.mediaKind.name : discoveryKind.name,
          ),
          discoveryCategory: const Value<String?>(null),
          title: Value<String>(title),
          year: Value<int?>(request.year),
          coverUrl: Value<String?>(request.coverUrl),
          backendKind: Value<String>(request.backendTarget.kind),
          backendProfileId: Value<String?>(request.backendTarget.profileId),
          fingerprint: Value<String>(request.backendTarget.fingerprint),
          category: Value<String?>(request.backendTarget.category),
          targetSourceId: Value<int?>(video ? request.targetSourceId : null),
          organizationPolicy: Value<String>(
            video
                ? 'library'
                : request.importAfterDownload
                ? manualDiscoveryOrganizationPolicy(discoveryKind)
                : manualDownloadOnlyOrganizationPolicy(discoveryKind),
          ),
          subtitlePolicy: Value<String>(
            // 非视频内容没有字幕概念；强制 none 免得 subtitle 阶段空转。
            (video ? request.subtitlePolicy : VideoDownloadSubtitlePolicy.none)
                .name,
          ),
          lifecycle: const Value<String>(VideoDownloadJobLifecycle.active),
          stage: const Value<String>(VideoDownloadJobStage.enqueue),
          priority: Value<int>(request.priority),
          maxAttempts: Value<int>(request.maxAttempts),
          createdAt: Value<int>(now),
          updatedAt: Value<int>(now),
        ),
      );
      if (selectedFileIndexes != null) {
        for (final InspectedTorrentFile file in metainfo!.files) {
          final bool selected = selectedFileIndexes.contains(file.index);
          await database.upsertVideoDownloadJobFile(
            VideoDownloadJobFilesCompanion(
              jobId: Value<String>(jobId),
              backendFileIndex: Value<int?>(file.index),
              originalRelativePath: Value<String>(file.path),
              currentRelativePath: Value<String>(file.path),
              kind: const Value<String>('other'),
              sizeBytes: Value<int?>(file.length),
              selected: Value<bool>(selected),
              status: Value<String>(
                selected
                    ? VideoDownloadJobFileStatus.pending
                    : VideoDownloadJobFileStatus.skipped,
              ),
              createdAt: Value<int>(now),
              updatedAt: Value<int>(now),
            ),
          );
        }
      }
    });
    wake();
    return jobId;
  }

  /// [holder] 会不会在完成时自己让出 torrent 槽位：只下载型手动任务完成时把
  /// torrent 从后端摘掉并清空 `torrentHash`（见 [_resolveDiscoveryDownloadPaths]），
  /// 同包后面排队的任务才等得到。已完成还占着槽位的任务永远不会让出。
  static bool _releasesPackSlot(VideoDownloadJobRow holder) =>
      holder.resourceProvider == kManualVideoDownloadResourceProvider &&
      downloadOnlyKindOfOrganizationPolicy(holder.organizationPolicy) != null &&
      holder.lifecycle != VideoDownloadJobLifecycle.completed;

  /// 同一颗 torrent 的未完成手动任务里已经选过这些文件时拒绝再建：同一卷点两次
  /// 只会排出两个重复下载同一文件的任务。整包任务（没有文件选择）与任何选择都
  /// 重叠。
  Future<void> _rejectOverlappingPackSelection({
    required String fingerprint,
    required String torrentHash,
    required Set<int>? selectedFileIndexes,
  }) async {
    for (final VideoDownloadJobRow sibling
        in await database.getVideoDownloadJobs()) {
      if (sibling.fingerprint != fingerprint ||
          sibling.resourceProvider != kManualVideoDownloadResourceProvider ||
          sibling.lifecycle == VideoDownloadJobLifecycle.completed ||
          (sibling.torrentHash ?? sibling.selectedResourceId).toLowerCase() !=
              torrentHash) {
        continue;
      }
      final List<VideoDownloadJobFileRow> rows = await database
          .getVideoDownloadJobFiles(sibling.jobId);
      final bool siblingSelective = _hasUserFileSelection(rows);
      final bool overlaps =
          selectedFileIndexes == null ||
          !siblingSelective ||
          rows.any(
            (VideoDownloadJobFileRow row) =>
                row.selected &&
                row.backendFileIndex != null &&
                selectedFileIndexes.contains(row.backendFileIndex),
          );
      if (overlaps) {
        throw VideoDownloadAlreadyQueued(
          'The selected files are already queued by job ${sibling.jobId}',
          existingJobId: sibling.jobId,
          existingLifecycle: sibling.lifecycle,
        );
      }
    }
  }

  /// 把用户在独立字幕搜索中选中的候选附加到仍在执行的任务。这里只持久化来源
  /// 身份，不保存 OpenSubtitles 临时 URL；真正到 subtitle 阶段会重新搜索同一
  /// provider/remote id，再下载并原子安装。
  Future<String> attachSubtitleSelection({
    required String jobId,
    required VideoSubtitleCandidate candidate,
    int? season,
    int? episode,
  }) async {
    final VideoDownloadJobRow? job = await database.getVideoDownloadJob(jobId);
    if (job == null) {
      throw const VideoDownloadPipelineActionRequired(
        'The selected download job no longer exists',
      );
    }
    if (!const <String>{
          VideoDownloadJobStage.enqueue,
          VideoDownloadJobStage.download,
          VideoDownloadJobStage.organize,
          VideoDownloadJobStage.subtitle,
        }.contains(job.stage) ||
        job.lifecycle == VideoDownloadJobLifecycle.completed ||
        job.lifecycle == VideoDownloadJobLifecycle.cancelled ||
        job.lifecycle == VideoDownloadJobLifecycle.failed) {
      throw const VideoDownloadPipelineActionRequired(
        'Subtitles can only be attached before media import begins',
      );
    }
    final int now = _now().millisecondsSinceEpoch;
    final String selectionKey = sha256.convert(<int>[
      ...candidate.providerId.codeUnits,
      0,
      ...candidate.remoteId.codeUnits,
      0,
      ...'${season ?? ''}:${episode ?? ''}'.codeUnits,
    ]).toString();
    final String subtitleId = '$jobId:manual:$selectionKey';
    await database.upsertVideoDownloadJobSubtitle(
      VideoDownloadJobSubtitlesCompanion(
        subtitleId: Value<String>(subtitleId),
        jobId: Value<String>(jobId),
        provider: Value<String>(candidate.providerId),
        selectedSubtitleId: Value<String?>(candidate.remoteId),
        language: Value<String?>(candidate.language),
        season: Value<int?>(season ?? candidate.season),
        episode: Value<int?>(episode ?? candidate.episode),
        originalFileName: Value<String?>(candidate.fileName),
        status: const Value<String>(VideoDownloadJobSubtitleStatus.pending),
        error: const Value<String?>(null),
        createdAt: Value<int>(now),
        updatedAt: Value<int>(now),
      ),
    );
    if (job.lifecycle == VideoDownloadJobLifecycle.needsAttention) {
      await database.updateVideoDownloadJob(
        jobId,
        VideoDownloadJobsCompanion(
          lifecycle: const Value<String>(VideoDownloadJobLifecycle.active),
          claimedBy: const Value<String?>(null),
          claimExpiresAt: const Value<int?>(null),
          nextAttemptAt: Value<int?>(now),
          lastError: const Value<String?>(null),
          updatedAt: Value<int>(now),
        ),
      );
    }
    wake();
    return subtitleId;
  }

  /// 用户显式调整排队优先级。数值越大越先被取走（DAO 侧 `priority DESC`）。
  ///
  /// 写完立刻 [wake]：优先级只在「下一次取任务」时才起作用，不唤醒的话用户会看到
  /// 调了没反应，直到下一个轮询周期——那和没生效在观感上没区别。
  Future<void> setJobPriority(String jobId, int priority) async {
    await database.setVideoDownloadJobPriority(
      jobId: jobId,
      priority: priority,
      nowAt: _now().millisecondsSinceEpoch,
    );
    wake();
  }

  Future<void> retryJob(String jobId) async {
    final VideoDownloadJobRow? job = await database.getVideoDownloadJob(jobId);
    if (job == null) {
      throw const VideoDownloadPipelineActionRequired(
        'The selected download job no longer exists',
      );
    }
    // 用户显式重试：种子从原后端消失（任何后端）就回 enqueue 在同一后端重建，
    // 语义同 [resumeJob]；enqueue 的 _binding 会校验后端身份。
    final bool rewindToEnqueue =
        job.stage == VideoDownloadJobStage.download &&
        (job.lastError ?? '').contains(videoDownloadMissingBackendTaskError);
    if (job.lifecycle == VideoDownloadJobLifecycle.failed ||
        job.lifecycle == VideoDownloadJobLifecycle.needsAttention) {
      await _rebindUnusableTargetSource(job);
    }
    final bool changed = await database.retryVideoDownloadJobByUser(
      jobId: jobId,
      nowAt: _now().millisecondsSinceEpoch,
      rewindToEnqueue: rewindToEnqueue,
    );
    if (!changed) {
      throw const VideoDownloadPipelineActionRequired(
        'Only failed or actionable download jobs can be retried',
      );
    }
    wake();
  }

  /// 目标来源已被删 / 不可用的任务改绑到订阅的当前来源，没有订阅（或订阅的来源
  /// 也不可用）时改绑到默认来源（BUG-2755）。否则重试只会在整理阶段再撞一次
  /// 「managed video source no longer exists」。来源仍可用、或文件已落进来源的
  /// 任务不动。
  Future<void> _rebindUnusableTargetSource(VideoDownloadJobRow job) async {
    if (!videoDownloadJobTargetSourceRebindable(job)) return;
    if (await _usableSourceId(job.targetSourceId) != null) return;
    final VideoDownloadSubscriptionRow? subscription = await database
        .getVideoDownloadSubscriptionForJob(job.jobId);
    int? replacement = await _usableSourceId(subscription?.targetSourceId);
    final Future<int?> Function()? fallback = defaultTargetSourceId;
    if (replacement == null && fallback != null) {
      replacement = await _usableSourceId(await fallback());
    }
    if (replacement == null) return;
    await database.updateVideoDownloadJob(
      job.jobId,
      VideoDownloadJobsCompanion(
        targetSourceId: Value<int?>(replacement),
        updatedAt: Value<int>(_now().millisecondsSinceEpoch),
      ),
    );
  }

  Future<int?> _usableSourceId(int? sourceId) async {
    if (sourceId == null) return null;
    final MediaSourceRow? source = await database.getMediaSourceById(sourceId);
    return isUsableManagedVideoSource(source) ? sourceId : null;
  }

  /// Resumes a user-paused durable job and its exact backend task.
  ///
  /// A download-stage task missing from its backend (embedded fast-resume
  /// loss, a paused task never migrated to a `fushi_host`, a torrent removed
  /// in qBittorrent) is rewound to the enqueue stage so the original selected
  /// resource is recreated on the **same** validated backend instance; the
  /// backend identity check still refuses to act on a different downloader.
  Future<void> resumeJob(String jobId) async {
    await _resumeJob(jobId, _BackendTorrentLookup(_snapshotHub));
    wake();
  }

  /// 批量版 [resumeJob]：整批共用一次后端枚举（HBK-AUDIT-025——逐条调
  /// [resumeJob] 时每条都要把整个后端的种子列一遍，N 条 × M 颗）。单条失败不
  /// 中断整批；返回失败的 jobId → 错误（成功的不在表里）。整批结束才唤醒一次
  /// 调度（逐条唤醒会让 drain 与批内后续恢复交错，各自再列一遍后端）。
  Future<Map<String, Object>> resumeJobs(Iterable<String> jobIds) async {
    final List<String> ids = jobIds.toList(growable: false);
    final Map<String, Object> failures = await _runJobBatch(ids, _resumeJob);
    if (failures.length < ids.length) wake();
    return failures;
  }

  Future<void> _resumeJob(String jobId, _BackendTorrentLookup lookup) async {
    final VideoDownloadJobRow? job = await database.getVideoDownloadJob(jobId);
    if (job == null) {
      throw const VideoDownloadPipelineActionRequired(
        'The selected download job no longer exists',
      );
    }
    if (job.lifecycle != VideoDownloadJobLifecycle.cancelled) {
      throw const VideoDownloadPipelineActionRequired(
        'Only paused download jobs can be resumed',
      );
    }

    bool rewindToEnqueue = false;
    final String torrentId = (job.backendTaskId ?? job.torrentHash ?? '')
        .trim();
    if (torrentId.isNotEmpty) {
      final VideoDownloadBackendBinding? binding = await _resolveBackend(job);
      _validateBackendBinding(job, binding);
      final TorrentBackend backend = binding!.backend;
      final bool backendTaskExists = await lookup.contains(
        _snapshotBindingKey(job),
        backend,
        torrentId,
      );
      if (backendTaskExists) {
        if (backend.capabilities.has(TorrentEngineFeature.pause)) {
          final bool resumed = await backend.resumeTorrent(torrentId);
          if (!resumed) {
            throw const VideoDownloadPipelineActionRequired(
              'The original download backend could not resume this task',
            );
          }
        }
      } else if (job.stage == VideoDownloadJobStage.download) {
        // 用户显式「继续」，原后端上却没有这颗种子（内置引擎 fast-resume 丢失、
        // 迁到 fushi_host 前就暂停而没移植、外接 qB 里被删）：回到 enqueue 在
        // **同一个**后端上按任务原选的资源重建。上面的 _validateBackendBinding
        // 与 enqueue 的 _binding 都按 kind/profile/fingerprint 校验，不会换到
        // 另一台下载器；自动观察路径（_observeDownload）仍只对内置引擎重建。
        rewindToEnqueue = true;
      }
    } else if (job.stage == VideoDownloadJobStage.download) {
      rewindToEnqueue = true;
    }

    final bool changed = await database.resumeCancelledVideoDownloadJobByUser(
      jobId: jobId,
      nowAt: _now().millisecondsSinceEpoch,
      rewindToEnqueue: rewindToEnqueue,
    );
    if (!changed) {
      final VideoDownloadJobRow? current = await database.getVideoDownloadJob(
        jobId,
      );
      if (current?.lifecycle == VideoDownloadJobLifecycle.active) return;
      throw const VideoDownloadPipelineActionRequired(
        'The download job changed while it was being resumed',
      );
    }
  }

  /// Cancels Fushi's durable workflow without deleting downloaded data.
  /// When the original backend supports user pause, its exact task is paused
  /// before the lifecycle CAS so cancellation never leaves an actively
  /// downloading task behind merely because the UI stopped tracking it.
  Future<void> cancelJob(String jobId) async {
    final VideoDownloadJobRow? job = await database.getVideoDownloadJob(jobId);
    if (job == null) {
      throw const VideoDownloadPipelineActionRequired(
        'The selected download job no longer exists',
      );
    }
    if (job.lifecycle == VideoDownloadJobLifecycle.cancelled) return;
    if (job.lifecycle == VideoDownloadJobLifecycle.completed) {
      throw const VideoDownloadPipelineActionRequired(
        'A completed download job cannot be cancelled',
      );
    }
    final String? backendTaskId = job.backendTaskId?.trim();
    if (backendTaskId?.isNotEmpty == true) {
      final VideoDownloadBackendBinding? binding = await _resolveBackend(job);
      _validateBackendBinding(job, binding);
      final TorrentBackend backend = binding!.backend;
      if (backend.capabilities.has(TorrentEngineFeature.pause)) {
        final bool paused = await backend.pauseTorrent(backendTaskId!);
        if (!paused) {
          throw const VideoDownloadPipelineActionRequired(
            'The original download backend could not pause this task',
          );
        }
      }
    }
    final bool changed = await database.cancelVideoDownloadJobByUser(
      jobId: jobId,
      nowAt: _now().millisecondsSinceEpoch,
    );
    if (!changed) {
      final VideoDownloadJobRow? current = await database.getVideoDownloadJob(
        jobId,
      );
      if (current?.lifecycle == VideoDownloadJobLifecycle.cancelled) return;
      throw const VideoDownloadPipelineActionRequired(
        'The download job changed while it was being cancelled',
      );
    }
  }

  /// 停止一个**已完成**任务的做种（BUG-5072）：在它自己绑定的后端上把那颗
  /// 种子按用户显式暂停（内置引擎 = `pauseTorrentByUser`，记进跨会话持久的
  /// user_paused 集，上传策略下一轮不会把它恢复；外接 qb 是 stop；`fushi_host`
  /// 由对端引擎执行同一原语）。
  ///
  /// 任务生命周期保持 `completed` 不动：做种与否只是后端种子的状态，真相在
  /// 后端（快照的 paused 态），持久任务行不存镜像。后端按任务行的
  /// kind/profile/fingerprint 校验（[_validateBackendBinding]），设置已切到别的
  /// 后端时拒绝，不会去另一台下载器上暂停同 hash 的种子。
  Future<void> pauseSeedingJob(String jobId) => _setCompletedJobSeedingPaused(
    jobId,
    _BackendTorrentLookup(_snapshotHub),
    paused: true,
  );

  /// 恢复 [pauseSeedingJob] 停掉的做种（用户显式恢复，清掉 user_paused 记录；
  /// 做种超限的种子仍会被上传策略按策略语义再停）。
  Future<void> resumeSeedingJob(String jobId) => _setCompletedJobSeedingPaused(
    jobId,
    _BackendTorrentLookup(_snapshotHub),
    paused: false,
  );

  /// 批量版 [pauseSeedingJob]：整批共用一次后端枚举（HBK-AUDIT-025）。单条
  /// 失败不中断整批；返回失败的 jobId → 错误（成功的不在表里）。
  Future<Map<String, Object>> pauseSeedingJobs(Iterable<String> jobIds) =>
      _runJobBatch(
        jobIds,
        (String jobId, _BackendTorrentLookup lookup) =>
            _setCompletedJobSeedingPaused(jobId, lookup, paused: true),
      );

  /// 批量版 [resumeSeedingJob]，语义同 [pauseSeedingJobs]。
  Future<Map<String, Object>> resumeSeedingJobs(Iterable<String> jobIds) =>
      _runJobBatch(
        jobIds,
        (String jobId, _BackendTorrentLookup lookup) =>
            _setCompletedJobSeedingPaused(jobId, lookup, paused: false),
      );

  /// 串行跑一批单条动作，共用同一个 [_BackendTorrentLookup]：同一后端整批只
  /// 枚举一次。串行是有意的——这些动作落到同一后端与同一张表的 CAS 上。
  Future<Map<String, Object>> _runJobBatch(
    Iterable<String> jobIds,
    Future<void> Function(String jobId, _BackendTorrentLookup lookup) action,
  ) async {
    final _BackendTorrentLookup lookup = _BackendTorrentLookup(_snapshotHub);
    final Map<String, Object> failures = <String, Object>{};
    for (final String jobId in jobIds) {
      try {
        await action(jobId, lookup);
      } on Object catch (error) {
        failures[jobId] = error;
      }
    }
    return failures;
  }

  Future<void> _setCompletedJobSeedingPaused(
    String jobId,
    _BackendTorrentLookup lookup, {
    required bool paused,
  }) async {
    final VideoDownloadJobRow? job = await database.getVideoDownloadJob(jobId);
    if (job == null) {
      throw const VideoDownloadPipelineActionRequired(
        'The selected download job no longer exists',
      );
    }
    if (job.lifecycle != VideoDownloadJobLifecycle.completed) {
      throw const VideoDownloadPipelineActionRequired(
        'Only completed download jobs can pause or resume seeding',
      );
    }
    final String torrentId = (job.backendTaskId ?? job.torrentHash ?? '')
        .trim()
        .toLowerCase();
    if (torrentId.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'This download job has no torrent in the download backend',
      );
    }
    final VideoDownloadBackendBinding? binding = await _resolveBackend(job);
    _validateBackendBinding(job, binding);
    final TorrentBackend backend = binding!.backend;
    if (!backend.capabilities.has(TorrentEngineFeature.pause)) {
      throw const VideoDownloadPipelineActionRequired(
        'The original download backend cannot pause or resume seeding',
      );
    }
    if (!await lookup.contains(_snapshotBindingKey(job), backend, torrentId)) {
      throw const VideoDownloadPipelineActionRequired(
        'The torrent is no longer available in the original backend',
      );
    }
    final bool ok = paused
        ? await backend.pauseTorrent(torrentId)
        : await backend.resumeTorrent(torrentId);
    if (!ok) {
      throw VideoDownloadPipelineActionRequired(
        paused
            ? 'The original download backend could not pause seeding'
            : 'The original download backend could not resume seeding',
      );
    }
  }

  /// Returns the most useful existing path for Explorer/Finder integration.
  /// Final organized files win; an in-progress task falls back to the backend
  /// content path and then its observed save directory.
  Future<String?> resolveJobLocation(String jobId) async {
    final VideoDownloadJobRow? job = await database.getVideoDownloadJob(jobId);
    if (job == null) return null;
    final files = await database.getVideoDownloadJobFiles(jobId);
    final subtitles = await database.getVideoDownloadJobSubtitles(jobId);
    final List<String?> candidates = <String?>[
      for (final file in files)
        rootRegistry.tryResolveNullable(file.finalAbsolutePath),
      for (final subtitle in subtitles)
        rootRegistry.tryResolveNullable(subtitle.finalPath),
      for (final subtitle in subtitles)
        rootRegistry.tryResolveNullable(subtitle.stagedPath),
    ];

    // 快照里的 content/save path 与任务记的 observedSavePath 都是**后端坐标**：
    // 外接远端 qBittorrent 报告的是它那台机器上的路径，必须经该任务配置档的
    // 路径映射换成本机路径；映射不到的不进候选（不拿远端路径去本机盘上找，
    // BUG-3539）。
    List<VideoDownloadPathMapping> configured =
        const <VideoDownloadPathMapping>[];
    try {
      final VideoDownloadBackendBinding? binding = await _resolveBackend(job);
      _validateBackendBinding(job, binding);
      configured = binding!.pathMappings;
    } on Object {
      // 后端离线 / 换了配置档：只按同机视角解释。
    }
    final String observed =
        rootRegistry.tryResolveNullable(job.observedSavePath)?.trim() ?? '';
    String? toLocal(String? remotePath) {
      final String value = remotePath?.trim() ?? '';
      if (value.isEmpty) return null;
      return videoDownloadRemoteToLocal(
        effectiveVideoDownloadPathMappings(
          configured,
          sameMachineAnchors: <String?>[value, observed],
        ),
        value,
      );
    }

    try {
      final TorrentSnapshot? snapshot = (await loadTaskSnapshots(
        <VideoDownloadJobRow>[job],
      ))[jobId];
      candidates
        ..add(toLocal(snapshot?.contentPath))
        ..add(toLocal(snapshot?.savePath));
    } on Object {
      // The durable paths below still make the shortcut useful while the
      // configured torrent backend is offline.
    }

    final String? savePath = toLocal(observed);
    if (savePath != null) {
      candidates.addAll(<String?>[
        for (final file in files)
          if (file.currentRelativePath.trim().isNotEmpty)
            resolveManagedPathWithinRoot(
              root: savePath,
              relativePath: file.currentRelativePath,
            ),
        savePath,
      ]);
    }
    for (final String? candidate in candidates) {
      final String path = candidate?.trim() ?? '';
      if (path.isEmpty) continue;
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return p.normalize(path);
      }
    }
    return null;
  }

  /// 改名 / 移动这条任务下好的内容（TODO-1961-c+d）：引擎侧改（做种不断），成了
  /// 再把库与任务表的路径一并迁过去（[VideoBookRepository.applyDownloadRelocation]，
  /// 一个事务）。引擎失败则库不动；两步的成对纪律见 [DownloadRelocateService]。
  ///
  /// 只认任务**自己绑定的**后端（[backendResolver] + 身份校验），不拿当前全局后端
  /// 顶替——那可能是另一台下载器。可用性判据 [videoDownloadJobCanRelocate]，不满足
  /// 抛 [VideoDownloadPipelineActionRequired]。
  Future<RelocateOutcome> relocateJob(
    String jobId,
    VideoDownloadJobRelocation request,
  ) async {
    final VideoDownloadJobRow? job = await database.getVideoDownloadJob(jobId);
    if (job == null) {
      throw const VideoDownloadPipelineActionRequired(
        'The selected download job no longer exists',
      );
    }
    if (!videoDownloadJobCanRelocate(job)) {
      throw const VideoDownloadPipelineActionRequired(
        'Only completed video download jobs can be renamed or moved',
      );
    }
    final String torrentId = (job.backendTaskId ?? job.torrentHash ?? '')
        .trim();
    final VideoDownloadBackendBinding? binding = await backendResolver(job);
    _validateBackendBinding(job, binding);
    final TorrentBackend backend = binding!.backend;
    final TorrentSnapshot? snapshot = await _findBackendTorrent(
      backend,
      torrentId,
    );
    final String savePath = snapshot?.savePath.trim() ?? '';
    if (snapshot == null || savePath.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The torrent is no longer in its download backend',
      );
    }
    final DownloadRelocateService service = DownloadRelocateService(
      // 任务绑定的就是种子所在的那一台：单台视图，路径映射取这份绑定的。
      backendFactory: () =>
          RoutedTorrentBackend.single(binding.identity.kind, backend),
      // 绑定的后端由解析方持有（带缓存），这里只借用，不关。
      releaseBackend: (TorrentBackend _) {},
      pathMappings: (String _) async => binding.pathMappings,
      applyRelocation: VideoBookRepository(database).applyDownloadRelocation,
    );
    switch (request) {
      case VideoDownloadJobMove(:final String newLocalSaveRoot):
        return service.moveTorrent(
          infoHash: torrentId,
          backendSaveRoot: savePath,
          newLocalSaveRoot: newLocalSaveRoot,
        );
      case VideoDownloadJobRename(
        :final int fileIndex,
        :final String newRelativePath,
      ):
        // 改名要的是文件此刻在种子里的路径：只认后端现报的，不用任务表里的记录
        // （用户可能刚在别处改过，或任务表还没跟上）。
        TorrentFileEntry? current;
        for (final TorrentFileEntry file in await backend.listFiles(
          torrentId,
        )) {
          if (file.index == fileIndex) current = file;
        }
        if (current == null) {
          throw VideoDownloadPipelineActionRequired(
            'The torrent has no file #$fileIndex',
          );
        }
        return service.renameFile(
          infoHash: torrentId,
          fileIndex: fileIndex,
          currentRelativePath: current.name,
          newRelativePath: newRelativePath,
          backendSaveRoot: savePath,
        );
    }
  }

  /// Loads details for a durable job. Live data is preferred when the exact
  /// recorded backend is available; otherwise the database snapshot remains
  /// viewable instead of blocking the entire dialog on backend startup.
  Future<VideoDownloadJobDetails> loadJobDetails(String jobId) async {
    final VideoDownloadJobRow? job = await database.getVideoDownloadJob(jobId);
    if (job == null) {
      throw const VideoDownloadPipelineActionRequired(
        'The selected download job no longer exists',
      );
    }
    final List<VideoDownloadJobFileRow> rows = await database
        .getVideoDownloadJobFiles(jobId);
    final VideoDownloadJobDetails persistedDetails =
        buildPersistedVideoDownloadJobDetails(job, rows);
    final String torrentId = (job.backendTaskId ?? job.torrentHash ?? '')
        .trim();

    TorrentBackend? backend;
    bool backendOnline = false;
    TorrentSnapshot? liveSnapshot;
    List<TorrentFileEntry>? liveFiles;
    if (torrentId.isNotEmpty) {
      try {
        final VideoDownloadBackendBinding? binding = await _resolveBackend(job);
        _validateBackendBinding(job, binding);
        backend = binding!.backend;
        backendOnline = true;
        liveSnapshot = await findTorrentByHash(backend, torrentId);
        final List<TorrentFileEntry> backendFiles = await backend.listFiles(
          torrentId,
        );
        if (backendFiles.isNotEmpty) liveFiles = backendFiles;
      } on Object {
        // The exact original backend may be unavailable after an app upgrade,
        // profile change or incomplete package install. Do not substitute the
        // current global backend: it could be a different qBittorrent server.
        backend = null;
        backendOnline = false;
      }
    }

    return VideoDownloadJobDetails(
      backend: liveSnapshot == null ? null : backend,
      backendOnline: backendOnline,
      snapshot: liveSnapshot ?? persistedDetails.snapshot,
      files: liveFiles ?? persistedDetails.files,
      liveDataAbsence: resolveLiveDataAbsence(
        job: job,
        torrentId: torrentId,
        hasLiveSnapshot: liveSnapshot != null,
        backendOnline: backendOnline,
      ),
    );
  }

  /// 把 [job] 在后端的第 [fileIndex] 个文件标为不下载（[TorrentFilePriority.skip]）。
  /// 库侧删这一集的本地文件**之前**调用（见
  /// [prepareVideoDownloadJobsForLocalDelete]）：种子仍在后端时，缺失的文件若还是
  /// normal 优先级，下一次校验就会让整个种子报错停掉。
  ///
  /// best-effort：后端离线 / 不支持文件优先级 / 种子已不在都返回 false，但**失败
  /// 会记 ErrorLog**——静默返回 false 意味着「skip 没设上、一会儿种子要停」这件事
  /// 在日志里也查不到。
  Future<bool> skipBackendFile(VideoDownloadJobRow job, int fileIndex) async {
    final String torrentId = (job.backendTaskId ?? job.torrentHash ?? '')
        .trim();
    if (torrentId.isEmpty) return false;
    try {
      final VideoDownloadBackendBinding? binding = await _resolveBackend(job);
      _validateBackendBinding(job, binding);
      final TorrentBackend backend = binding!.backend;
      if (!backend.capabilities.has(TorrentEngineFeature.detail)) {
        return false;
      }
      return await backend.setFilePriority(
        torrentId,
        fileIndex,
        TorrentFilePriority.skip,
      );
    } on Object catch (error, stack) {
      engineLog.log(
        'VideoDownloadSkipBackendFile',
        'Failed to skip file $fileIndex of job ${job.jobId}: $error',
        stack,
      );
      return false;
    }
  }

  /// 把已完成任务的种子从下载后端摘掉（只摘任务、**不删数据**），并清掉任务行上
  /// 的种子身份（BUG-2776）。任务行与已整理的文件都保留。
  ///
  /// 已完成的受管任务整理后被 moveStorage 到来源根下继续做种；来源一换，这颗种子
  /// 就钉在旧位置——用户删掉旧目录后，引擎续传会在原处重建并重新下载。
  ///
  /// 本方法摘所有来源已不存在的已完成受管任务
  /// （[videoDownloadJobIsOrphanedCompletedSeed]）：删来源后、流水线启动时调用。
  /// 后端离线 / 摘除失败的保持原样，下次再摘；内置引擎重启时 resume keepIds 按
  /// 同一判据兜底。返回摘掉的任务数。
  Future<int> releaseOrphanedCompletedSeeds() async {
    final Set<int> liveSourceIds = <int>{
      for (final MediaSourceRow source in await database.getAllMediaSources())
        source.id,
    };
    return _releaseCompletedSeeds(
      await database.getVideoDownloadJobs(),
      (VideoDownloadJobRow job) => videoDownloadJobIsOrphanedCompletedSeed(
        job,
        liveSourceIds: liveSourceIds,
      ),
    );
  }

  /// 改订阅来源后，摘掉该订阅名下仍留在别的来源里的已完成集的种子（BUG-2776）。
  /// 与 [releaseOrphanedCompletedSeeds] 同一摘除语义；订阅不存在或没有目标来源时
  /// 什么都不做。
  Future<int> releaseSubscriptionSeedsOutsideTarget(
    String subscriptionId,
  ) async {
    final VideoDownloadSubscriptionRow? subscription = await database
        .getVideoDownloadSubscription(subscriptionId);
    final int? target = subscription?.targetSourceId;
    if (target == null) return 0;
    final List<VideoDownloadJobRow> jobs = <VideoDownloadJobRow>[];
    for (final String jobId
        in await database.getVideoDownloadSubscriptionJobIds(subscriptionId)) {
      final VideoDownloadJobRow? job = await database.getVideoDownloadJob(
        jobId,
      );
      if (job != null) jobs.add(job);
    }
    return _releaseCompletedSeeds(
      jobs,
      (VideoDownloadJobRow job) =>
          job.lifecycle == VideoDownloadJobLifecycle.completed &&
          videoDownloadJobUsesManagedSource(job) &&
          job.targetSourceId != target,
    );
  }

  Future<int> _releaseCompletedSeeds(
    Iterable<VideoDownloadJobRow> jobs,
    bool Function(VideoDownloadJobRow job) eligible,
  ) async {
    int released = 0;
    for (final VideoDownloadJobRow job in jobs) {
      if (!eligible(job)) continue;
      final String torrentId = (job.backendTaskId ?? job.torrentHash ?? '')
          .trim();
      if (torrentId.isEmpty) continue;
      try {
        final VideoDownloadBackendBinding? binding = await _resolveBackend(job);
        _validateBackendBinding(job, binding);
        final TorrentBackend backend = binding!.backend;
        if (!backend.capabilities.has(TorrentEngineFeature.removal)) continue;
        if (!await backend.removeTorrent(torrentId, deleteFiles: false)) {
          // 摘除返回 false 可能只是种子早已不在后端（被剪枝 / 用户在 qB 里删过）；
          // 确认不在了同样算摘掉，否则保持原样下次再试。
          if (await findTorrentByHash(backend, torrentId) != null) continue;
        }
      } on Object catch (error, stack) {
        engineLog.log(
          'VideoDownloadReleaseSeed',
          'Failed to release completed seed of job ${job.jobId}: $error',
          stack,
        );
        continue;
      }
      await database.updateVideoDownloadJob(
        job.jobId,
        VideoDownloadJobsCompanion(
          backendTaskId: const Value<String?>(null),
          torrentHash: const Value<String?>(null),
          updatedAt: Value<int>(_now().millisecondsSinceEpoch),
        ),
      );
      released++;
    }
    return released;
  }

  /// Removes a durable task and, when requested, only the files that this task
  /// explicitly recorded. Directories are never recursively removed here.
  ///
  /// [deleteFiles]：删本任务 DB 里显式记录过的文件（视频 / 字幕 / 附件）。
  /// [deleteBackendPayload]：是否**同时**让下载引擎删掉它自己记账的整个种子数据
  /// （`removeTorrent(deleteFiles: true)`）。两者分开的原因是范围不同：引擎删的是
  /// 整个 save_path 下的全部内容，远超本任务记录过的文件。任务面板「删除任务 + 同
  /// 时删除已下载文件」要的就是整份数据（默认 true）；库侧「我删了这一集的本地
  /// 文件」对账过来时必须传 false，否则删一集会把磁盘上还好好的其它集一起带走。
  /// [deleteFiles] 为 false 时本参数无意义（种子只摘不删数据）。
  Future<void> deleteJob(
    String jobId, {
    required bool deleteFiles,
    bool deleteBackendPayload = true,
  }) async {
    VideoDownloadJobRow? job = await database.getVideoDownloadJob(jobId);
    if (job == null) return;
    if (job.lifecycle != VideoDownloadJobLifecycle.completed &&
        job.lifecycle != VideoDownloadJobLifecycle.cancelled) {
      // Deletion is terminal: stop the durable workflow first, then remove the
      // backend task below. Reusing cancelJob here would require a successful
      // backend pause and make stale/missing torrents impossible to delete.
      final bool stopped = await database.cancelVideoDownloadJobByUser(
        jobId: jobId,
        nowAt: _now().millisecondsSinceEpoch,
      );
      final VideoDownloadJobRow? current = await database.getVideoDownloadJob(
        jobId,
      );
      if (current == null) return;
      if (!stopped &&
          current.lifecycle != VideoDownloadJobLifecycle.completed &&
          current.lifecycle != VideoDownloadJobLifecycle.cancelled) {
        throw const VideoDownloadPipelineActionRequired(
          'The download job changed while it was being deleted',
        );
      }
      job = current;
    }
    while (_activeJobId == jobId) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    final String torrentId = (job.backendTaskId ?? job.torrentHash ?? '')
        .trim();
    final List<VideoDownloadJobFileRow> persistedFiles = await database
        .getVideoDownloadJobFiles(job.jobId);
    final bool selective = _hasUserFileSelection(persistedFiles);
    // 只有核对过身份（同一配置档）的绑定，它的路径映射才能拿来解释本任务的
    // 后端坐标；后端离线时退回「仅同机视角」，远端路径不解释、不删。
    List<VideoDownloadPathMapping> pathMappings =
        const <VideoDownloadPathMapping>[];
    if (torrentId.isNotEmpty) {
      try {
        final VideoDownloadBackendBinding? binding = await _resolveBackend(job);
        _validateBackendBinding(job, binding);
        pathMappings = binding!.pathMappings;
        final TorrentBackend backend = binding.backend;
        if (backend.capabilities.has(TorrentEngineFeature.removal)) {
          // 选择下载任务共用整颗合集 torrent。后端 deleteFiles 会删除合集下
          // 全部文件；这里只移除后端任务，选中卷由下面的精确路径删除负责。
          await backend.removeTorrent(
            torrentId,
            deleteFiles: deleteFiles && deleteBackendPayload && !selective,
          );
        }
      } on Object {
        // A stale/offline backend must not make a durable UI row impossible to
        // remove. Exact known files are still handled below when requested.
      }
    }

    // 手动 .torrent 任务的元数据文件随任务一起清（best-effort；文件极小，
    // 删失败不阻塞任务行删除）。
    final Directory? manualDirectory = manualTorrentDirectory;
    if (manualDirectory != null &&
        job.resourceProvider == kManualVideoDownloadResourceProvider) {
      try {
        final File metainfoFile = File(
          p.join(manualDirectory.path, '${job.jobId}.torrent'),
        );
        if (await metainfoFile.exists()) await metainfoFile.delete();
      } on Object {
        // 忽略：孤儿 .torrent 文件无害。
      }
    }

    try {
      await deletePersistedVideoDownloadJob(
        database: database,
        job: job,
        deleteFiles: deleteFiles,
        pathMappings: pathMappings,
      );
    } finally {
      // The durable row is gone either way, including when files survived, so
      // the scheduler must be kicked before the partial-failure report leaves.
      wake();
    }
  }

  // 认领口径：总线列的是后端里**全部**种子，供按任务行记的 info hash 精确认领。
  //
  // 任务行的身份是「后端身份（_validateBackendBinding 已核对）+ info hash」，
  // 同一后端里一个 hash 只可能对应一颗种子，分类过滤对认领没有任何信息量，
  // 只会制造漏认：内置引擎的分类是「下载根/分类」目录（目录即真相），而整理
  // 阶段会把完成的受管种子 moveStorage 到来源根继续做种——挪走后它不在任何
  // 分类目录下，按分类列就整批「missingFromBackend」，任务页上传恒 0、「做种中」
  // 恒空（BUG-3700）。外接 qBittorrent 的分类是标签、setLocation 不改它，但用户
  // 在 qB 里改分类同样会让任务失联；按 hash 认领对两种后端一致。
  //
  // 分类只在**投递**新种子时决定落点（TorrentBackend.addTorrent），不参与认领。

  /// 任务行认领种子用的 info hash（小写；没有 = 空串）。
  static String _jobTorrentId(VideoDownloadJobRow job) =>
      (job.backendTaskId ?? job.torrentHash ?? '').trim().toLowerCase();

  /// 快照总线的绑定键：同一 kind / profile / fingerprint 就是同一个后端。
  static String _snapshotBindingKey(VideoDownloadJobRow job) => <String?>[
    job.backendKind,
    job.backendProfileId,
    job.fingerprint,
  ].map((String? value) => value ?? '').join('\u0000');

  /// 按后端绑定分组（没有 info hash 的任务不观察）。
  static Map<String, List<VideoDownloadJobRow>> _groupJobsByBinding(
    Iterable<VideoDownloadJobRow> jobs,
  ) {
    final Map<String, List<VideoDownloadJobRow>> groups =
        <String, List<VideoDownloadJobRow>>{};
    for (final VideoDownloadJobRow job in jobs) {
      if (_jobTorrentId(job).isEmpty) continue;
      groups
          .putIfAbsent(_snapshotBindingKey(job), () => <VideoDownloadJobRow>[])
          .add(job);
    }
    return groups;
  }

  /// 某个绑定的后端解析（快照总线拿它列全量）：解析出任务行记的那个后端并
  /// 核对身份，按 hash 认领、不按分类过滤（见上方认领口径）。
  TorrentBindingResolver _bindingResolver(VideoDownloadJobRow representative) =>
      () async {
        final VideoDownloadBackendBinding? binding = await _resolveBackend(
          representative,
        );
        _validateBackendBinding(representative, binding);
        return binding!.backend;
      };

  /// 把各绑定最近一次观测投影成「任务 id → 快照」。
  Map<String, TorrentSnapshot> _projectSnapshots(
    Map<String, List<VideoDownloadJobRow>> groups,
    Map<String, TorrentObservation> observations,
  ) {
    final Map<String, TorrentSnapshot> result = <String, TorrentSnapshot>{};
    groups.forEach((String key, List<VideoDownloadJobRow> group) {
      final TorrentObservation? observation = observations[key];
      if (observation == null) return;
      for (final VideoDownloadJobRow job in group) {
        final TorrentSnapshot? snapshot = observation[_jobTorrentId(job)];
        if (snapshot != null) result[job.jobId] = snapshot;
      }
    });
    return Map<String, TorrentSnapshot>.unmodifiable(result);
  }

  /// 读取任务页所需的真实后端快照（一次性）。
  ///
  /// 经快照总线按后端绑定分组，每组只列一次 torrent，且与 [_snapshotReuseWindow]
  /// 内其它读取方（管线观察、面板订阅、小组件）共用同一次拉取；返回值以持久任务
  /// id 为键。已完成但仍在做种的任务也会被观察，所以任务页能继续显示上传速度、
  /// 节点与分享率。配置已切换或后端不可用的组安全降级为空，由 UI 显示未知值。
  ///
  /// 按任务行记的 info hash 认领（[TorrentObservationHub]），不按分类过滤：
  /// 整理后挪到来源根继续做种的种子不在任何「下载根/分类」目录下（BUG-3700）。
  Future<Map<String, TorrentSnapshot>> loadTaskSnapshots(
    Iterable<VideoDownloadJobRow> jobs,
  ) async {
    final Map<String, List<VideoDownloadJobRow>> groups = _groupJobsByBinding(
      jobs,
    );
    final DateTime notBefore = _now().subtract(_snapshotReuseWindow);
    final Map<String, TorrentObservation> observations =
        <String, TorrentObservation>{};
    for (final MapEntry<String, List<VideoDownloadJobRow>> group
        in groups.entries) {
      try {
        observations[group.key] = await _snapshotHub.read(
          group.key,
          _bindingResolver(group.value.first),
          notBefore: notBefore,
        );
      } on Object {
        // 指标是增强信息；后端暂不可读不能让持久任务列表一起消失。
      }
    }
    return _projectSnapshots(groups, observations);
  }

  @override
  Stream<Map<String, TorrentSnapshot>> watchTaskSnapshots(
    Iterable<VideoDownloadJobRow> jobs,
  ) {
    final Map<String, List<VideoDownloadJobRow>> groups = _groupJobsByBinding(
      jobs,
    );
    final List<StreamSubscription<TorrentObservation>> subscriptions =
        <StreamSubscription<TorrentObservation>>[];
    late final StreamController<Map<String, TorrentSnapshot>> controller;
    void emit() {
      if (controller.isClosed) return;
      controller.add(
        _projectSnapshots(groups, <String, TorrentObservation>{
          for (final String key in groups.keys)
            if (_snapshotHub.latest(key) case final TorrentObservation o)
              key: o,
        }),
      );
    }

    controller = StreamController<Map<String, TorrentSnapshot>>(
      onListen: () {
        // 先把总线上已有的观测交出去（另一个观测方刚拉过就不必等一个节拍）。
        emit();
        for (final MapEntry<String, List<VideoDownloadJobRow>> group
            in groups.entries) {
          subscriptions.add(
            _snapshotHub
                .watch(group.key, _bindingResolver(group.value.first))
                .listen((_) => emit()),
          );
        }
      },
      onCancel: () async {
        for (final StreamSubscription<TorrentObservation> s in subscriptions) {
          await s.cancel();
        }
        subscriptions.clear();
      },
    );
    return controller.stream;
  }

  @override
  void refreshTaskSnapshots() => _snapshotHub.invalidateAll();

  void start() {
    if (_disposed || _timer != null) return;
    wake();
    _timer = Timer.periodic(pollInterval, (_) => wake());
    if (!_companionRepairStarted) {
      _companionRepairStarted = true;
      // 存量修复（外挂件早先不跟视频走）：每个进程启动跑一次，失败只记日志。
      unawaited(
        relocateStrandedReleaseCompanions().then(
          (_) {},
          onError: (Object error, StackTrace stack) => engineLog.log(
            'VideoDownloadCompanions',
            'Stranded release companion repair failed: $error',
            stack,
          ),
        ),
      );
    }
  }

  bool _companionRepairStarted = false;

  void wake() {
    if (_disposed || _running) return;
    _running = true;
    unawaited(_drain().whenComplete(() => _running = false));
  }

  /// 单轮 `_drain` 收尾的等待上界。`_disposed` 只让 `_drain` 的循环条件提前结束，
  /// **当前那一个 `await _process(job)` 仍要跑完**——它做网络 + 文件 + Drift 工作，
  /// 时长不可控。此前这里是裸 `while (_running)` 无界忙等，而 `dispose()` 挂在
  /// `AppModel.closeDatabase()` → 退出路径上，等于让一个在飞的下载决定 app 什么时候
  /// 能关掉（BUG-192 遗留的最后一个无界点）。放行不丢数据：job 状态机是租约式的，
  /// 未完成的 claim 到期后由下次启动重新领取。
  static const Duration stopDrainTimeout = Duration(milliseconds: 1500);

  /// [drainTimeout] 为 null = **等到它自己收尾**（默认，也是历史行为）。
  ///
  /// 这个上界只能由**退出路径**传进来，绝不能变成 `stop()` 的全局语义。
  /// `dispose()` 挂在 `AppModel.closeDatabase()` 上，而那条链的调用方不止退出：
  /// 迁移导入（`migration_import_page.dart`）、备份导入与数据根整目录迁移都会
  /// 先关库、紧接着在**文件层**合并/替换整个 DB 目录，`reloadVideoDownloadPipeline
  /// Runtime` 还会关掉再立刻重启。
  ///
  /// 那些路径上放行意味着：`_disposeVideoDownloadPipelineRuntime` 会紧接着
  /// `_videoDownloadBackend?.close()`，销毁一个在飞 `_process` 仍在引用的后端句柄；
  /// `_database.close()` 之后租约续期定时器和 stage 写入继续打已关闭的 drift 连接
  /// —— 正是 BUG-1505 的那 8 条「connection was closed」，而在迁移路径上那是**数据
  /// 安全问题，不是噪声问题**。退出路径不同：进程马上就没了，放行只损失一次
  /// checkpoint（租约式状态机下次启动重新领取）。
  Future<void> stop({Duration? drainTimeout}) async {
    _timer?.cancel();
    _timer = null;
    final Stopwatch waited = Stopwatch()..start();
    while (_running) {
      if (drainTimeout != null && waited.elapsed >= drainTimeout) {
        fushiDebugPrint(
          '[Fushi] video download pipeline stop timed out after '
          '${waited.elapsedMilliseconds}ms; releasing',
        );
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Future<void> dispose({Duration? drainTimeout}) async {
    _disposed = true;
    await stop(drainTimeout: drainTimeout);
    _snapshotHub.dispose();
  }

  Future<void> _drain() async {
    _drainRoundStartedAt = _now();
    for (int processed = 0; processed < 8 && !_disposed; processed++) {
      final int now = _now().millisecondsSinceEpoch;
      final VideoDownloadJobRow? job = await database.claimNextVideoDownloadJob(
        workerId: workerId,
        nowAt: now,
        leaseDurationMs: leaseDuration.inMilliseconds,
      );
      if (job == null) return;
      await _process(job);
    }
  }

  Future<void> _process(VideoDownloadJobRow job) async {
    final VideoDownloadLeaseGuard lease = VideoDownloadLeaseGuard(
      leaseDuration: leaseDuration,
      renew: () => database.renewVideoDownloadJobClaim(
        jobId: job.jobId,
        workerId: workerId,
        nowAt: _now().millisecondsSinceEpoch,
        leaseDurationMs: leaseDuration.inMilliseconds,
      ),
    );
    _activeJobId = job.jobId;
    _activeLease = lease;
    lease.start();
    try {
      await _processWithLease(job);
    } on VideoDownloadLeaseLost {
      // Another worker (or a user lifecycle action) owns the row now. The
      // persisted stage is the only safe place from which to continue.
    } finally {
      if (identical(_activeLease, lease)) _activeLease = null;
      if (_activeJobId == job.jobId) _activeJobId = null;
      await lease.stop();
    }
  }

  Future<void> _processWithLease(VideoDownloadJobRow job) async {
    try {
      switch (job.stage) {
        case VideoDownloadJobStage.enqueue:
          await _enqueueTorrent(job);
        case VideoDownloadJobStage.download:
          await _observeDownload(job);
        case VideoDownloadJobStage.organize:
          await _organizeDownload(job);
        case VideoDownloadJobStage.subtitle:
          await _installSubtitles(job);
        case VideoDownloadJobStage.import:
          await _importMedia(job);
        case VideoDownloadJobStage.scrape:
          await _scrapeMedia(job);
        default:
          throw VideoDownloadPipelineActionRequired(
            'Unknown download stage: ${job.stage}',
          );
      }
    } on VideoDownloadPipelineActionRequired catch (error) {
      await _markNeedsAttention(job, _safeError(error.message));
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (error) {
      _ensureLeaseHeld();
      final bool retryable =
          error is! ExternalProviderFailure || error.retryable;
      final int now = _now().millisecondsSinceEpoch;
      // 刮削阶段只有「资料源暂时不可用」可重试；其余（映射不回来源、待确认…）
      // 重试也不会变，交给人处理。
      final bool scrapeNeedsHuman =
          job.stage == VideoDownloadJobStage.scrape &&
          error is! VideoDownloadScrapeProviderUnavailable;
      if (scrapeNeedsHuman || !retryable) {
        await _markNeedsAttention(
          job,
          _safeError(error.toString()),
          nowAt: now,
        );
        return;
      }
      if (error is VideoDownloadScrapeProviderUnavailable &&
          job.attemptCount + 1 >= job.maxAttempts) {
        // 资料源长时间不可用：文件早已入库，下载这件事做完了。刮削交给库内补刮
        // ——它在作品没有规范身份时会用本任务确认过的身份去刮
        // （`downloadConfirmedLookupsForWorks`），资料源恢复后自然补上。判成
        // failed 只会留下一个误导的「出错」和一条永远不会自己好的任务。
        fushiDebugPrint(
          '[download-scrape] ${job.jobId}: metadata provider still '
          'unavailable after ${job.maxAttempts} attempts; completing the '
          'download and leaving the scrape to the library backfill: $error',
        );
        await _releaseLeaseWith(
          () => database.completeVideoDownloadJob(
            jobId: job.jobId,
            workerId: workerId,
            completedAt: now,
          ),
        );
        return;
      }
      final int exponent = job.attemptCount.clamp(0, 6);
      final int delaySeconds = 5 * (1 << exponent);
      await _releaseLeaseWith(
        () => database.retryVideoDownloadJob(
          jobId: job.jobId,
          workerId: workerId,
          error: _safeError(error.toString()),
          nowAt: now,
          nextAttemptAt: now + Duration(seconds: delaySeconds).inMilliseconds,
        ),
      );
    }
  }

  /// 管线解析任务后端的唯一入口：返回的后端句柄经快照总线包过一层
  /// （[TorrentObservationHub.trackMutations]），对它做的投递 / 删除 / 暂停 /
  /// 恢复 / 挪位置都会作废该绑定的观测，同一轮 drain 里刚投递的种子不会被投递前
  /// 的旧快照判成「后端里没有」。
  Future<VideoDownloadBackendBinding?> _resolveBackend(
    VideoDownloadJobRow job,
  ) async {
    final VideoDownloadBackendBinding? binding = await backendResolver.call(
      job,
    );
    if (binding == null) return null;
    return VideoDownloadBackendBinding(
      backend: _snapshotHub.trackMutations(
        _snapshotBindingKey(job),
        binding.backend,
      ),
      identity: binding.identity,
      pathMappings: binding.pathMappings,
    );
  }

  Future<VideoDownloadBackendBinding> _binding(VideoDownloadJobRow job) async {
    _ensureLeaseHeld();
    final VideoDownloadBackendBinding? binding = await _resolveBackend(job);
    _ensureLeaseHeld();
    _validateBackendBinding(job, binding);
    return binding!;
  }

  static void _validateBackendBinding(
    VideoDownloadJobRow job,
    VideoDownloadBackendBinding? binding,
  ) {
    if (binding == null) {
      throw const VideoDownloadPipelineActionRequired(
        'The original download backend is not configured on this device',
      );
    }
    final VideoDownloadBackendIdentity current = binding.identity;
    // 只比后端**实例身份**。分类不参与：它是任务自己的投放位置（列
    // `VideoDownloadJobs.category`），用户改设置里的分类、或升级后默认分类
    // 漂移，都不代表换了一台下载器；下游全部用 `job.category` 去后端定位这个
    // 任务自己的种子，旧种子本来也还在旧分类下（BUG-1879）。
    if (current.kind != job.backendKind ||
        current.profileId != job.backendProfileId ||
        current.fingerprint != job.fingerprint) {
      throw const VideoDownloadPipelineActionRequired(
        'The backend instance or profile no longer matches this job',
      );
    }
  }

  Future<void> _enqueueTorrent(VideoDownloadJobRow job) async {
    _ensureLeaseHeld();
    final VideoDownloadBackendBinding binding = await _binding(job);
    final String category = job.category ?? '';
    if (category.isEmpty || !await binding.backend.prepareCategory(category)) {
      throw const VideoDownloadBackendRejected(
        'download category is unavailable',
      );
    }
    _ensureLeaseHeld();
    final TorrentAddPayload payload = await _resolvePayload(job);
    _ensureLeaseHeld();
    final String? hash = (payload.torrentId ?? job.torrentHash)?.toLowerCase();
    if (hash == null || hash.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The selected torrent has no verifiable info hash',
      );
    }
    final VideoDownloadJobRow? duplicate = await database
        .findVideoDownloadJobByFingerprintAndTorrentHash(job.fingerprint, hash);
    // 先判孤儿接管（BUG-2755）：持有者停在 failed / needsAttention 且目标来源已
    // 失效时永远不会让出槽位，同包排队等它只会卡死。
    if (duplicate != null &&
        duplicate.jobId != job.jobId &&
        !await _supersedeOrphanedDuplicate(duplicate, job)) {
      if (_releasesPackSlot(job) && _releasesPackSlot(duplicate)) {
        // 同包的上一卷还没下完：排队等它完成让出 torrent，不算失败、不耗重试
        // 预算。持有者被暂停/出错时也继续等——用户恢复、重试或删掉它之后这里
        // 自动接手。
        final int now = _now().millisecondsSinceEpoch;
        await _releaseLeaseWith(
          () => database.releaseVideoDownloadJobClaim(
            jobId: job.jobId,
            workerId: workerId,
            nowAt: now,
            nextAttemptAt: now + pollInterval.inMilliseconds,
          ),
        );
        return;
      }
      throw VideoDownloadPipelineActionRequired(
        'This torrent is already managed by job ${duplicate.jobId}',
      );
    }
    _ensureLeaseHeld();
    // BUG-2755：受管任务直接下载进目标来源的暂存目录，不再先落全局下载根。
    final String? savePath = await _incomingSavePath(job, binding, category);
    _ensureLeaseHeld();
    // Persist the exact hash before the enqueue side effect.
    await database.updateVideoDownloadJob(
      job.jobId,
      VideoDownloadJobsCompanion(torrentHash: Value<String?>(hash)),
    );
    _ensureLeaseHeld();
    final List<VideoDownloadJobFileRow> persistedFiles = await database
        .getVideoDownloadJobFiles(job.jobId);
    _ensureLeaseHeld();
    if (_hasUserFileSelection(persistedFiles)) {
      await _addSelectedTorrentPaused(
        job: job,
        backend: binding.backend,
        payload: payload,
        category: category,
        savePath: savePath,
        torrentId: hash,
      );
    } else {
      final bool added = await TorrentAddCoordinator(
        binding.backend,
      ).add(payload, category: category, savePath: savePath);
      _ensureLeaseHeld();
      if (!added) {
        final TorrentSnapshot? present = await findTorrentByHash(
          binding.backend,
          hash,
        );
        _ensureLeaseHeld();
        if (present == null) {
          throw const VideoDownloadBackendRejected(
            'download backend rejected the torrent',
          );
        }
      }
      // 整颗重新投递会让后端丢掉此前写的特典 skip 优先级：下一轮观察重新写。
      _extrasSkipAppliedJobIds.remove(job.jobId);
    }
    final Future<void> Function(VideoDownloadJobRow job)? checkpoint =
        hooks.embeddedCheckpoint.valueOrNull;
    if (checkpoint != null) {
      await checkpoint(job);
      _ensureLeaseHeld();
    }
    await _advance(
      job,
      VideoDownloadJobStage.download,
      backendTaskId: hash,
      torrentHash: hash,
      // Re-entering the download stage is regained ground, not progress: a job
      // that keeps losing its backend task would otherwise refund its retry
      // budget on every lap of enqueue -> download -> rewind and never fail.
      // The budget is still reset by the next real advance (download ->
      // organize) and by an explicit user retry.
      resetAttempts: false,
    );
  }

  /// 同 hash 的旧任务停在 failed / needsAttention、目标来源又已失效时，让 [job]
  /// 接管它（BUG-2755）。否则同一集改了来源重新入队会被它永远拦成「already
  /// managed」。旧任务的来源还在、还在跑、或文件已落进来源时不接管。
  Future<bool> _supersedeOrphanedDuplicate(
    VideoDownloadJobRow duplicate,
    VideoDownloadJobRow job,
  ) async {
    if (!await _isOrphanedFromSource(duplicate)) return false;

    _ensureLeaseHeld();
    final bool superseded = await database.supersedeVideoDownloadJob(
      supersededJobId: duplicate.jobId,
      byJobId: job.jobId,
    );
    if (superseded) {
      engineLog.logDiagnostic(
        'VideoDownloadPipeline',
        'job ${job.jobId} took over torrent of job ${duplicate.jobId} '
            'whose target source no longer exists',
      );
    }
    return superseded;
  }

  /// 受管任务在下载器里的落点：`<来源根>/.fushi-incoming/<category>`，经路径映射
  /// 换成后端视角（BUG-2755）。非受管任务、没有来源、来源不可用、或来源不在任何
  /// 映射里时返回 null，后端回退到自己的分类默认目录（全局下载根）。
  ///
  /// 没配映射 = 下载器与本机同盘同视角（与整理阶段 [_effectivePathMappings] 的
  /// identity 假设一致），直接用本机路径。
  Future<String?> _incomingSavePath(
    VideoDownloadJobRow job,
    VideoDownloadBackendBinding binding,
    String category,
  ) async {
    if (!videoDownloadJobUsesManagedSource(job)) return null;
    final int? sourceId = job.targetSourceId;
    if (sourceId == null) return null;
    final MediaSourceRow? source = await database.getMediaSourceById(sourceId);
    if (!isUsableManagedVideoSource(source)) return null;
    final String local = p.normalize(
      p.absolute(sourceIncomingCategoryPath(source!.rootPath, category)),
    );
    if (binding.pathMappings.isEmpty) return local;
    return _mappingForLocalPath(
      binding.pathMappings,
      local,
    )?.localToRemote(local);
  }

  /// 选择下载必须在产生任何网络副作用前确认能力，并拒绝接管后端中已有的同
  /// hash 任务。后端以暂停态添加后才写优先级；失败时任务最多残留为暂停态，
  /// 不会静默开始整包下载。
  Future<void> _addSelectedTorrentPaused({
    required VideoDownloadJobRow job,
    required TorrentBackend backend,
    required TorrentAddPayload payload,
    required String category,
    required String? savePath,
    required String torrentId,
  }) async {
    if (payload is! TorrentMetainfoPayload ||
        !backend.capabilities.hasAll(const <TorrentEngineFeature>[
          TorrentEngineFeature.pausedMetainfo,
          TorrentEngineFeature.detail,
          TorrentEngineFeature.pause,
        ])) {
      throw const VideoDownloadPipelineActionRequired(
        'The download backend cannot safely apply a single-file selection',
      );
    }
    final TorrentSnapshot? existing = await findTorrentByHash(
      backend,
      torrentId,
    );
    _ensureLeaseHeld();
    if (existing != null) {
      throw const VideoDownloadPipelineActionRequired(
        'This torrent already exists in the download backend; '
        'it will not be taken over or have its file priorities changed',
      );
    }
    final bool added = await backend.addTorrentMetainfoPaused(
      payload,
      category: category,
      savePath: savePath,
    );

    _ensureLeaseHeld();
    if (!added) {
      throw const VideoDownloadBackendRejected(
        'download backend rejected the paused torrent',
      );
    }
    try {
      await _applyPersistedFileSelection(
        job: job,
        backend: backend,
        torrentId: torrentId,
      );
    } on Object {
      if (backend.capabilities.has(TorrentEngineFeature.removal)) {
        await backend.removeTorrent(torrentId, deleteFiles: false);
        _ensureLeaseHeld();
      }
      rethrow;
    }
  }

  Future<void> _applyPersistedFileSelection({
    required VideoDownloadJobRow job,
    required TorrentBackend backend,
    required String torrentId,
  }) async {
    final List<VideoDownloadJobFileRow> rows = await database
        .getVideoDownloadJobFiles(job.jobId);
    _ensureLeaseHeld();
    final List<int> skipped = <int>[
      for (final VideoDownloadJobFileRow row in rows)
        if (!row.selected && row.backendFileIndex != null)
          row.backendFileIndex!,
    ];
    final List<int> selected = <int>[
      for (final VideoDownloadJobFileRow row in rows)
        if (row.selected && row.backendFileIndex != null) row.backendFileIndex!,
    ];
    if (selected.isEmpty || skipped.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The persisted torrent file selection is incomplete',
      );
    }
    if (!await _setFilePriorities(
      backend,
      torrentId,
      skipped,
      TorrentFilePriority.skip,
    )) {
      throw const VideoDownloadPipelineActionRequired(
        'The backend rejected skipped torrent files',
      );
    }
    _ensureLeaseHeld();
    if (!await _setFilePriorities(
      backend,
      torrentId,
      selected,
      TorrentFilePriority.normal,
    )) {
      throw const VideoDownloadPipelineActionRequired(
        'The backend rejected selected torrent files',
      );
    }
    _ensureLeaseHeld();
    final List<TorrentFilePriority>? priorities = await backend.filePriorities(
      torrentId,
    );
    _ensureLeaseHeld();
    if (priorities == null ||
        skipped.any(
          (int index) =>
              index >= priorities.length ||
              priorities[index] != TorrentFilePriority.skip,
        ) ||
        selected.any(
          (int index) =>
              index >= priorities.length ||
              priorities[index] == TorrentFilePriority.skip,
        )) {
      throw const VideoDownloadPipelineActionRequired(
        'The backend did not confirm the requested torrent file selection',
      );
    }
    if (!await backend.resumeTorrent(torrentId)) {
      throw const VideoDownloadPipelineActionRequired(
        'The selected torrent could not be resumed',
      );
    }
  }

  Future<bool> _setFilePriorities(
    TorrentBackend backend,
    String torrentId,
    List<int> indexes,
    TorrentFilePriority priority,
  ) async {
    if (indexes.isEmpty) return true;
    if (backend.capabilities.has(TorrentEngineFeature.bulkPriority)) {
      return backend.setFilePriorities(torrentId, indexes, priority);
    }
    for (final int index in indexes) {
      if (!await backend.setFilePriority(torrentId, index, priority)) {
        return false;
      }
    }
    return true;
  }

  Future<TorrentAddPayload> _resolvePayload(VideoDownloadJobRow job) async {
    final String? magnet = job.magnetUri;
    if (magnet != null && magnet.isNotEmpty) {
      return TorrentMagnetPayload(
        magnetUri: magnet,
        torrentId: parseMagnetInfoHash(magnet) ?? job.torrentHash,
      );
    }
    // 手动 .torrent 任务：payload 从入队时落盘的元数据文件重新物化（带
    // 期望 hash 复核，文件被换掉会显式失败而不是下错种子）。
    if (job.resourceProvider == kManualVideoDownloadResourceProvider) {
      return _resolveManualMetainfoPayload(job);
    }
    // 公共索引器（nyaa/apibay/knaben）的 payload 就是「info hash + 该索引器的
    // 固定 tracker 集」拼出来的磁链——那是任务行里**已有数据的纯函数**，压根
    // 不需要网络（BUG-1866）。此前它只是重搜失败后的兜底，正常路径先拿完整
    // 发布名回索引器全文搜：nyaa 对
    // `[Airota&VCB-Studio] Gekijouban … BDRip [MOVIE]` 这种串必然搜不中，于是
    // 每次重启/重试都要先把一个还活着的资源误报成 notFound、再被兜底捞回来。
    // 把纯函数摆到联网之前，这条误报就没有产生的余地了。
    //
    // 与联网重搜的差别只在 tracker 与 `dn` 编码，info hash 一定相同：nyaa 与
    // apibay 联网走的也是同一份常量 tracker（`NyaaTorrent.magnet` /
    // `buildPublicVideoIndexMagnet`），完全等价；**Knaben 例外**——它的 API 直接
    // 给 `magnetUrl`，联网时原样透传，离线路径统一换成
    // `kPublicTrackers`，可能丢掉 knaben 自带的少量 tracker。公共
    // tracker + DHT 足以补齐，用一条必然发生的 notFound 误报换它不划算。
    // 真正必须重搜的只剩私有 Torznab：它的 .torrent 走临时凭据 URL，不落库。
    final TorrentMagnetPayload? offline = _publicIndexerMagnetPayload(job);
    if (offline != null) {
      await _persistResolvedMagnet(job, offline.magnetUri);
      return offline;
    }
    final TorrentAddPayload payload = await resourceRegistry.resolveSelection(
      selection: VideoResourceSelection(
        providerId: job.resourceProvider,
        remoteId: job.selectedResourceId,
        title: job.resourceTitle ?? job.title,
      ),
      request: VideoResourceSearchRequest(
        media: _mediaReference(job),
        query: job.resourceTitle ?? job.title,
        season: job.season,
      ),
    );
    // 重搜成功解析出的磁链写回任务行：下次重启/重试不再吃索引器可用性。
    if (payload is TorrentMagnetPayload) {
      await _persistResolvedMagnet(job, payload.magnetUri);
    }
    return payload;
  }

  /// 公共索引器任务的离线磁链：`magnet:?xt=urn:btih:<hash>` + 该索引器的固定
  /// tracker 集。私有 Torznab（DHT 关闭、需 .torrent 凭据）返回 null，由调用方
  /// 回索引器重搜，保持原失败语义。
  ///
  /// 只认 40 位 v1 hash：BT v2 的 64 位 hash 要走 `urn:btmh:`，拿它拼 `btih`
  /// 只会得到一个谁也认不出的磁链，宁可退回重搜。
  TorrentMagnetPayload? _publicIndexerMagnetPayload(VideoDownloadJobRow job) {
    final String provider = job.resourceProvider;
    bool isProvider(String id) => provider == id || provider.startsWith('$id:');
    final List<String>? trackers = isProvider('nyaa')
        ? kNyaaTrackers
        : isProvider(kApibayResourceProviderId) ||
              isProvider(kKnabenResourceProviderId)
        ? kPublicTrackers
        : null;
    if (trackers == null) return null;
    final String hash = (job.torrentHash ?? job.selectedResourceId)
        .toLowerCase();
    if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(hash)) return null;
    final StringBuffer magnet = StringBuffer('magnet:?xt=urn:btih:$hash');
    final String name = (job.resourceTitle ?? job.title).trim();
    if (name.isNotEmpty) {
      magnet.write('&dn=${Uri.encodeQueryComponent(name)}');
    }
    for (final String tracker in trackers) {
      magnet.write('&tr=${Uri.encodeQueryComponent(tracker)}');
    }
    return TorrentMagnetPayload(magnetUri: magnet.toString(), torrentId: hash);
  }

  Future<void> _persistResolvedMagnet(
    VideoDownloadJobRow job,
    String magnetUri,
  ) async {
    if (!magnetUri.startsWith('magnet:')) return;
    await database.updateVideoDownloadJob(
      job.jobId,
      VideoDownloadJobsCompanion(magnetUri: Value<String?>(magnetUri)),
    );
  }

  /// 入队时可落库的候选磁链（DB CHECK 约束要求 `magnet:` 前缀）。
  static String? _persistableMagnetOf(VideoResourceCandidate resource) {
    final String? magnet = resource.magnetUri?.trim();
    if (magnet == null || !magnet.startsWith('magnet:')) return null;
    return magnet;
  }

  /// 读取 `<manualTorrentDirectory>/<jobId>.torrent` 并复核 info hash。
  Future<TorrentAddPayload> _resolveManualMetainfoPayload(
    VideoDownloadJobRow job,
  ) async {
    final Directory? directory = manualTorrentDirectory;
    if (directory == null) {
      throw const VideoDownloadPipelineActionRequired(
        'Torrent file storage is not configured on this device',
      );
    }
    final File file = File(p.join(directory.path, '${job.jobId}.torrent'));
    if (!await file.exists()) {
      throw const VideoDownloadPipelineActionRequired(
        'The torrent file recorded for this task is no longer available',
      );
    }
    try {
      return inspectTorrentMetainfo(
        await file.readAsBytes(),
        // 排队等同包持有者的任务还没写 torrentHash，身份在 selectedResourceId。
        expectedInfoHash: job.torrentHash ?? job.selectedResourceId,
      ).toPayload(fileName: p.basename(file.path));
    } on TorrentMetainfoException catch (error) {
      throw VideoDownloadPipelineActionRequired(error.message);
    }
  }

  Future<void> _observeDownload(VideoDownloadJobRow job) async {
    _ensureLeaseHeld();
    final VideoDownloadBackendBinding binding = await _binding(job);
    final String hash = job.backendTaskId ?? job.torrentHash ?? '';
    if (hash.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The backend torrent id is missing',
      );
    }
    // 经快照总线读：本轮里同一后端只列一次，结果分给本轮各任务（面板订阅刚拉过
    // 的也直接复用）。
    final TorrentObservation observation = await _snapshotHub.read(
      _snapshotBindingKey(job),
      () async => binding.backend,
      notBefore: _drainRoundStartedAt,
    );
    final TorrentSnapshot? snapshot = observation[hash];
    _ensureLeaseHeld();
    if (snapshot == null) {
      if (job.backendKind == QbConnectionConfig.backendEmbedded) {
        // The embedded engine can legitimately lose a task whose fast-resume
        // snapshot did not survive an unclean exit, so re-adding it is worth a
        // try. It consumes retry budget: a task that can never be held (full
        // disk, invalid torrent, a snapshot that never persists) must reach a
        // terminal state instead of re-enqueueing itself forever while the UI
        // shows an eternally "active" job.
        final int now = _now().millisecondsSinceEpoch;
        await _releaseLeaseWith(
          () => database.rewindVideoDownloadJobToEnqueue(
            jobId: job.jobId,
            workerId: workerId,
            error: videoDownloadMissingBackendTaskError,
            nowAt: now,
            nextAttemptAt: now + pollInterval.inMilliseconds,
          ),
        );
        return;
      }
      throw const VideoDownloadBackendRejected(
        videoDownloadMissingBackendTaskError,
      );
    }
    if (snapshot.isFailure) {
      throw VideoDownloadPipelineActionRequired(
        'The download backend reported ${snapshot.rawState}',
      );
    }
    if (!snapshot.isComplete) {
      final int now = _now().millisecondsSinceEpoch;
      _ensureLeaseHeld();
      await database.updateVideoDownloadJob(
        job.jobId,
        VideoDownloadJobsCompanion(
          stageProgress: Value<double>(snapshot.progress.clamp(0, 1)),
          observedSavePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(snapshot.savePath),
          ),
          updatedAt: Value<int>(now),
        ),
      );
      await _skipExtrasIfRequested(job, binding.backend, hash);
      _ensureLeaseHeld();
      await _releaseLeaseWith(
        () => database.releaseVideoDownloadJobClaim(
          jobId: job.jobId,
          workerId: workerId,
          nowAt: now,
          nextAttemptAt: now + pollInterval.inMilliseconds,
        ),
      );
      return;
    }
    final List<TorrentFileEntry> files = await binding.backend.listFiles(hash);
    _ensureLeaseHeld();
    if (files.isEmpty) {
      throw const VideoDownloadBackendRejected('download has no visible files');
    }
    await _ensureDownloadedFileRows(job, files);
    await _advance(
      job,
      VideoDownloadJobStage.organize,
      observedSavePath: snapshot.savePath,
    );
  }

  /// 「下载时跳过特典」：下载途中把特典文件的优先级设成 skip，并把整份文件
  /// 选择落成文件行（特典 `selected: false` + `kind: 'extra'`）。完成判定、
  /// [_ensureDownloadedFileRows]、整理排除都按「有被跳过的行」处理它；重新
  /// 投递与删除则仍当整颗 torrent（见 [_hasUserFileSelection]）。
  ///
  /// 只决定一次：任务一旦有文件行（手动选择、或上一轮已决定）就不再重判，
  /// 用户中途关掉开关也不会把已跳过的特典再拉回来——已决定跳过的，后端任务
  /// 被整颗重加后还会重写 skip 优先级（[_reapplyExtrasSkip]）。磁力还没拿到
  /// 元数据（文件列表为空）时本轮什么都不做，下一轮再判。
  ///
  /// 判据用整理器同一份（[isVideoDownloadExtraFile]）：特典目录里的非视频文件
  /// （扫图、CD 音轨）同样跳过，整理器反正也只会把它们当附件。永远留至少
  /// 一个正片视频——整个种子都是特典时（用户就是来下 SP 盘的）原样全下。
  Future<void> _skipExtrasIfRequested(
    VideoDownloadJobRow job,
    TorrentBackend backend,
    String hash,
  ) async {
    // 没装配开关（服务端 / 既有测试）= 这个进程从不产生自动跳过的特典行。
    final bool Function()? toggle = skipDownloadExtras;
    if (toggle == null) return;
    if (job.organizationPolicy != 'library') return;
    if (_extrasDecidedJobIds.contains(job.jobId) ||
        _extrasSkipAppliedJobIds.contains(job.jobId)) {
      return;
    }
    if (!backend.capabilities.has(TorrentEngineFeature.detail)) return;
    _ensureLeaseHeld();
    final List<VideoDownloadJobFileRow> existing = await database
        .getVideoDownloadJobFiles(job.jobId);
    _ensureLeaseHeld();
    if (existing.isNotEmpty) {
      await _reapplyExtrasSkip(job, backend, hash, existing);
      return;
    }
    if (!toggle()) return;
    final List<TorrentFileEntry> files = await backend.listFiles(hash);
    _ensureLeaseHeld();
    if (files.isEmpty) return;
    // 原盘按整盘判、永远留一份正片（BUG-4245，见
    // [videoDownloadSkippableExtraIndexes]）。
    final Set<int> extras = videoDownloadSkippableExtraIndexes(files);
    if (extras.isEmpty) {
      // 文件列表非空 = 元数据已知，这个结论不会再变。
      _extrasDecidedJobIds.add(job.jobId);
      return;
    }
    if (!await _setFilePriorities(
      backend,
      hash,
      extras.toList()..sort(),
      TorrentFilePriority.skip,
    )) {
      // 不落文件行：下一轮仍是「未决定」，会再试一次；任务本身照常下载。
      engineLog.log(
        'VideoDownloadPipeline',
        'Backend rejected skipping ${extras.length} extras files '
            'of job ${job.jobId}; will retry on the next poll',
      );
      return;
    }
    _ensureLeaseHeld();
    final int now = _now().millisecondsSinceEpoch;
    await database.transaction(() async {
      for (final TorrentFileEntry file in files) {
        final bool selected = !extras.contains(file.index);
        await database.upsertVideoDownloadJobFile(
          VideoDownloadJobFilesCompanion(
            jobId: Value<String>(job.jobId),
            backendFileIndex: Value<int?>(file.index),
            originalRelativePath: Value<String>(file.name),
            currentRelativePath: Value<String>(file.name),
            // 'extra' 把「自动跳过的特典」与用户亲手取消选择的文件区分开，
            // 见 [_isAutoSkippedExtraRow]。
            kind: Value<String>(selected ? 'other' : 'extra'),
            sizeBytes: Value<int?>(file.size),
            selected: Value<bool>(selected),
            status: Value<String>(
              selected
                  ? VideoDownloadJobFileStatus.downloading
                  : VideoDownloadJobFileStatus.skipped,
            ),
            createdAt: Value<int>(now),
            updatedAt: Value<int>(now),
          ),
        );
      }
    });
    _extrasSkipAppliedJobIds.add(job.jobId);
  }

  /// 已决定跳过特典的任务，在本进程里还没把 skip 优先级写进**当前**后端任务
  /// 时补写一次（重新投递 / 进程重启后后端任务是整颗重加的）。没有自动跳过行
  /// 的任务（用户手动选择的任务）不归这里管，判一次就记为已决定。
  Future<void> _reapplyExtrasSkip(
    VideoDownloadJobRow job,
    TorrentBackend backend,
    String hash,
    List<VideoDownloadJobFileRow> rows,
  ) async {
    final List<int> skipped = <int>[
      for (final VideoDownloadJobFileRow row in rows)
        if (_isAutoSkippedExtraRow(row) && row.backendFileIndex != null)
          row.backendFileIndex!,
    ]..sort();
    if (skipped.isEmpty) {
      _extrasDecidedJobIds.add(job.jobId);
      return;
    }
    // 磁力重加后要等元数据到了才有文件可设优先级。
    final List<TorrentFileEntry> files = await backend.listFiles(hash);
    _ensureLeaseHeld();
    if (files.isEmpty) return;
    if (!await _setFilePriorities(
      backend,
      hash,
      skipped,
      TorrentFilePriority.skip,
    )) {
      engineLog.log(
        'VideoDownloadPipeline',
        'Backend rejected re-applying skip to ${skipped.length} extras files '
            'of job ${job.jobId}; will retry on the next poll',
      );
      return;
    }
    _ensureLeaseHeld();
    _extrasSkipAppliedJobIds.add(job.jobId);
  }

  Future<void> _ensureDownloadedFileRows(
    VideoDownloadJobRow job,
    List<TorrentFileEntry> files,
  ) async {
    _ensureLeaseHeld();
    final List<VideoDownloadJobFileRow> existing = await database
        .getVideoDownloadJobFiles(job.jobId);
    final Map<int, VideoDownloadJobFileRow> byIndex =
        <int, VideoDownloadJobFileRow>{
          for (final VideoDownloadJobFileRow row in existing)
            if (row.backendFileIndex != null) row.backendFileIndex!: row,
        };
    final bool selective = existing.any(
      (VideoDownloadJobFileRow row) => !row.selected,
    );
    final int now = _now().millisecondsSinceEpoch;
    for (final TorrentFileEntry file in files) {
      _ensureLeaseHeld();
      final VideoDownloadJobFileRow? row = byIndex[file.index];
      if (row != null) {
        await database.updateVideoDownloadJobFile(
          row.id,
          VideoDownloadJobFilesCompanion(
            currentRelativePath: Value<String>(file.name),
            sizeBytes: Value<int?>(file.size),
            status: Value<String>(
              row.selected
                  ? VideoDownloadJobFileStatus.downloaded
                  : VideoDownloadJobFileStatus.skipped,
            ),
            updatedAt: Value<int>(now),
          ),
        );
        continue;
      }
      await database.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion(
          jobId: Value<String>(job.jobId),
          backendFileIndex: Value<int?>(file.index),
          originalRelativePath: Value<String>(file.name),
          currentRelativePath: Value<String>(file.name),
          kind: const Value<String>('other'),
          sizeBytes: Value<int?>(file.size),
          selected: Value<bool>(!selective),
          status: Value<String>(
            selective
                ? VideoDownloadJobFileStatus.skipped
                : VideoDownloadJobFileStatus.downloaded,
          ),
          createdAt: Value<int>(now),
          updatedAt: Value<int>(now),
        ),
      );
    }
  }

  Future<void> _organizeDownload(VideoDownloadJobRow job) async {
    _ensureLeaseHeld();
    if (job.organizationPolicy == 'legacy') {
      await _reconcileLegacyDownload(job);
      return;
    }
    if (discoveryKindOfOrganizationPolicy(job.organizationPolicy) != null) {
      await _resolveDiscoveryDownloadPaths(job);
      return;
    }
    if (downloadOnlyKindOfOrganizationPolicy(job.organizationPolicy) != null) {
      await _resolveDiscoveryDownloadPaths(job);
      return;
    }
    final MediaSourceRow source = await _managedSource(job);
    final VideoDownloadBackendBinding binding = await _binding(job);
    final String hash = job.backendTaskId ?? job.torrentHash ?? '';
    if (hash.isEmpty) {
      throw const VideoDownloadPipelineActionRequired('Torrent id is missing');
    }
    List<VideoDownloadJobFileRow> rows = await database
        .getVideoDownloadJobFiles(job.jobId);
    if (await _organizedFilesExist(rows)) {
      // 崩溃重放：上一轮整理已经落位（moveStorage 已成），但可能没来得及记下
      // 新的后端保存位置。来源根在本机坐标里是确定的，经映射换回后端坐标补记。
      final String? remoteSourceRoot = videoDownloadLocalToRemote(
        _effectivePathMappings(binding, sourceRoot: source.rootPath),
        source.rootPath,
      );
      if (remoteSourceRoot != null) {
        await _recordObservedSavePath(job, remoteSourceRoot);
      }
      await _markFilesOrganized(rows);
      // 崩溃落在「视频已改名、外挂件还没改」之间时，重算的计划已配不上外挂件
      // （两者不在同一目录了），按整理前的位置补搬。
      await _relocateCompanionsDuringOrganize(job, binding.backend, hash);
      rows = await database.getVideoDownloadJobFiles(job.jobId);
      await _advanceToSubtitle(job, rows);
      return;
    }
    final List<VideoDownloadPathMapping> mappings = _effectivePathMappings(
      binding,
      observedSavePath: rootRegistry.tryResolveNullable(job.observedSavePath),
      sourceRoot: source.rootPath,
    );
    await _validateObservedSavePath(job, mappings);
    final VideoDownloadPathMapping mapping =
        _mappingForLocalPath(mappings, source.rootPath) ??
        (throw const VideoDownloadPipelineActionRequired(
          'The managed video source is outside every backend path mapping',
        ));
    final VideoOrganizationRequest request = VideoOrganizationRequest(
      torrentId: hash,
      title: job.title,
      year: job.year,
      kind: job.mediaKind == VideoMetadataMediaKind.movie.name
          ? VideoOrganizationKind.movie
          : VideoOrganizationKind.episodic,
      defaultSeasonNumber: job.season ?? 1,
      sourceRoot: source.rootPath,
      pathMapping: mapping,
      legacyUnderscoreNames: await _keepsLegacyOrganizationNames(
        job,
        rows,
        source.rootPath,
      ),
    );
    // 选择性任务（手动选文件 / 跳过特典）里没选的文件没下完或根本没下：
    // 不排布、不改名、不入库，否则半截文件会被当成已整理的正片或特典。
    final Set<int> skippedIndexes = <int>{
      for (final VideoDownloadJobFileRow row in rows)
        if (!row.selected && row.backendFileIndex != null)
          row.backendFileIndex!,
    };
    final List<TorrentFileEntry> backendFiles =
        (await binding.backend.listFiles(hash))
            .where(
              (TorrentFileEntry file) => !skippedIndexes.contains(file.index),
            )
            .toList(growable: false);
    _ensureLeaseHeld();
    final VideoOrganizationPlan planned;
    try {
      planned = _organizer.plan(request, backendFiles);
    } on FormatException catch (error) {
      throw VideoDownloadPipelineActionRequired(error.message.toString());
    }
    // 整理器把「电影身份 + 多集合集包」改判成了剧集（BUG-2760）：任务本身也
    // 必须跟着变成剧集，否则导入仍按电影逐文件建条目、字幕只配主片。先落任务
    // 形态、再落文件计划——崩溃重放时两者不会一新一旧。
    if (planned.kind == VideoOrganizationKind.episodic &&
        request.kind == VideoOrganizationKind.movie) {
      job = await _reclassifyMovieJobAsEpisodic(job);
    }
    // 反方向（9Fpg5zXriP）：剧集身份下到了单部无集号正片（单文件剧场版）。
    // 同样先落任务形态（含按文件取的作品名），再落文件计划。
    final String? featureTitle = planned.standaloneFeatureTitle;
    if (planned.kind == VideoOrganizationKind.movie &&
        request.kind == VideoOrganizationKind.episodic &&
        featureTitle != null) {
      job = await _reclassifySeriesJobAsStandaloneFeature(job, featureTitle);
    }
    await _persistOrganizationIntent(job, planned, backendFiles);
    _ensureLeaseHeld();
    final VideoOrganizationResult result = await _organizer.organize(
      backend: binding.backend,
      request: request,
      excludedFileIndexes: skippedIndexes,
      onFileCommitted: (VideoOrganizationFilePlan file) async {
        _ensureLeaseHeld();
        final VideoDownloadJobFileRow? row = await _jobFileByIndex(
          job.jobId,
          file.backendFileIndex,
        );
        if (row == null) return;
        await database.updateVideoDownloadJobFile(
          row.id,
          VideoDownloadJobFilesCompanion(
            currentRelativePath: Value<String>(file.targetRelativePath),
            targetRelativePath: Value<String?>(file.targetRelativePath),
            finalAbsolutePath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(file.finalLocalPath),
            ),
            season: Value<int?>(file.seasonNumber),
            episode: Value<int?>(file.episodeNumber),
            updatedAt: Value<int>(_now().millisecondsSinceEpoch),
          ),
        );
      },
    );
    _ensureLeaseHeld();
    if (!result.ok) {
      throw VideoDownloadPipelineActionRequired(
        result.error ?? 'Backend organization failed',
      );
    }
    // 整理把种子 moveStorage 到了来源根：任务记的后端保存位置必须跟着换，否则
    // `currentRelativePath`（已是来源根下的新相对路径）拼回旧下载目录，任务删除 /
    // 打开位置都会指向一个不存在的地方（BUG-3540）。
    await _recordObservedSavePath(job, planned.remoteSourceRoot);
    await _relocateCompanionsDuringOrganize(job, binding.backend, hash);
    rows = await database.getVideoDownloadJobFiles(job.jobId);
    await _markFilesOrganized(rows);
    await _advanceToSubtitle(job, rows);
  }

  /// 整理阶段（持租约）里的外挂件补搬：失败只记日志，不让附属文件卡住任务。
  Future<void> _relocateCompanionsDuringOrganize(
    VideoDownloadJobRow job,
    TorrentBackend backend,
    String torrentId,
  ) async {
    try {
      await _relocateStrandedCompanions(
        job,
        backend: backend,
        torrentId: torrentId,
        checkpoint: _ensureLeaseHeld,
      );
    } on VideoDownloadLeaseLost {
      rethrow;
    } on Object catch (error, stack) {
      engineLog.log(
        'VideoDownloadCompanions',
        'Failed to relocate release companions of job ${job.jobId}: $error',
        stack,
      );
    }
  }

  /// 存量修复：已整理过的任务里，随视频发布、却还留在原发布目录的外挂字幕 / 外挂
  /// 音轨（整理器早先只排视频，外挂件原地不动），按与整理同一套配对与落位规则
  /// （[planVideoReleaseCompanions]）补搬到视频旁边。流水线 [start] 时跑一次；
  /// 幂等，可重复跑。返回本次搬动的文件数。
  ///
  /// 只看「整理已完成、没有 worker 会再改文件」的任务：已完成，或停在整理之后的
  /// 阶段（字幕 / 入库 / 刮削，那些阶段不改名）。没有后端会话（种子已摘）、后端
  /// 绑定对不上、视频已不在磁盘上的，跳过并记日志，不硬搬。
  Future<int> relocateStrandedReleaseCompanions() async {
    int moved = 0;
    final List<String> movedFrom = <String>[];
    for (final VideoDownloadJobRow job
        in await database.getVideoDownloadJobs()) {
      if (_disposed) break;
      if (!videoDownloadJobUsesManagedSource(job)) continue;
      if (job.lifecycle == VideoDownloadJobLifecycle.cancelled) continue;
      if (job.lifecycle != VideoDownloadJobLifecycle.completed &&
          !const <String>{
            VideoDownloadJobStage.subtitle,
            VideoDownloadJobStage.import,
            VideoDownloadJobStage.scrape,
          }.contains(job.stage)) {
        continue;
      }
      try {
        // 先只看行：没有可配对的滞留外挂件就不碰后端（绝大多数任务）。
        final List<VideoDownloadJobFileRow> rows = await database
            .getVideoDownloadJobFiles(job.jobId);
        if (_strandedCompanionMoves(job, rows).isEmpty) continue;
        final String torrentId = (job.backendTaskId ?? job.torrentHash ?? '')
            .trim();
        if (torrentId.isEmpty) {
          engineLog.log(
            'VideoDownloadCompanions',
            'Skip job ${job.jobId}: stranded release companions but the '
                'torrent is no longer attached to a backend',
          );
          continue;
        }
        final VideoDownloadBackendBinding? binding = await _resolveBackend(job);
        _validateBackendBinding(job, binding);
        moved += await _relocateStrandedCompanions(
          job,
          backend: binding!.backend,
          torrentId: torrentId,
          movedFrom: movedFrom,
        );
      } on Object catch (error, stack) {
        engineLog.log(
          'VideoDownloadCompanions',
          'Skip job ${job.jobId}: failed to relocate release companions: '
              '$error',
          stack,
        );
      }
    }
    final Future<void> Function(List<String>)? hook =
        hooks.releaseCompanionsRelocated.valueOrNull;
    if (hook != null && movedFrom.isNotEmpty) {
      try {
        await hook(movedFrom);
      } catch (error, stack) {
        engineLog.log(
          'VideoDownloadPipelineService.onReleaseCompanionsRelocated',
          error,
          stack,
        );
      }
    }
    return moved;
  }

  /// 把 [job] 滞留在原位的外挂件经后端改名搬到视频旁（[_strandedCompanionMoves]），
  /// 与整理同一条 `backend.renameFile` 路径（种子继续做种）。返回搬动数。
  ///
  /// 幂等：后端里的文件已经叫目标名（上一轮改名成功、没来得及写库）就只补写文件行；
  /// 文件既不在原名也不在目标名、视频已不在磁盘上、目标已被别的文件占用的，跳过并记
  /// 日志。[checkpoint] 在持租约的调用方里每步核一次租约。
  Future<int> _relocateStrandedCompanions(
    VideoDownloadJobRow job, {
    required TorrentBackend backend,
    required String torrentId,
    void Function()? checkpoint,
    List<String>? movedFrom,
  }) async {
    final List<VideoDownloadJobFileRow> rows = await database
        .getVideoDownloadJobFiles(job.jobId);
    final List<VideoCompanionMove> moves = _strandedCompanionMoves(job, rows);
    if (moves.isEmpty) return 0;
    final Map<int, VideoDownloadJobFileRow> byIndex =
        <int, VideoDownloadJobFileRow>{
          for (final VideoDownloadJobFileRow row in rows)
            if (row.backendFileIndex != null) row.backendFileIndex!: row,
        };
    final Map<int, String> backendNames = <int, String>{
      for (final TorrentFileEntry file in await backend.listFiles(torrentId))
        file.index: _portableRelative(file.name),
    };
    checkpoint?.call();
    int moved = 0;
    for (final VideoCompanionMove move in moves) {
      checkpoint?.call();
      final VideoDownloadJobFileRow? owner =
          byIndex[move.ownerBackendFileIndex];
      final VideoDownloadJobFileRow? row = byIndex[move.backendFileIndex];
      if (owner == null || row == null) continue;
      final String ownerPath = rootRegistry.localPathOrEmpty(
        owner.finalAbsolutePath!,
      );
      if (!await File(ownerPath).exists()) {
        engineLog.log(
          'VideoDownloadCompanions',
          'Skip ${move.originalRelativePath} of job ${job.jobId}: its video '
              'is no longer on disk ($ownerPath)',
        );
        continue;
      }
      // 来源根 = 视频落位路径去掉它的目标相对路径（整理后种子的保存位置）。
      final String root = _stripRelative(
        ownerPath,
        _portableRelative(owner.targetRelativePath!),
      );
      final String finalPath = p.normalize(
        p.joinAll(<String>[root, ...move.targetRelativePath.split('/')]),
      );
      final String? backendName = backendNames[move.backendFileIndex];
      final bool alreadyRenamed = backendName == move.targetRelativePath;
      if (!alreadyRenamed) {
        if (backendName != _portableRelative(move.originalRelativePath)) {
          engineLog.log(
            'VideoDownloadCompanions',
            'Skip ${move.originalRelativePath} of job ${job.jobId}: the '
                'backend reports it as ${backendName ?? '<missing>'}',
          );
          continue;
        }
        if (await File(finalPath).exists()) {
          engineLog.log(
            'VideoDownloadCompanions',
            'Skip ${move.originalRelativePath} of job ${job.jobId}: target '
                'already exists ($finalPath)',
          );
          continue;
        }
        final TorrentStorageResult renamed = await backend.renameFile(
          torrentId,
          move.backendFileIndex,
          move.targetRelativePath,
        );
        checkpoint?.call();
        if (!renamed.ok) {
          engineLog.log(
            'VideoDownloadCompanions',
            'Failed to move ${move.originalRelativePath} of job ${job.jobId}: '
                '${renamed.error ?? 'backend file rename failed'}',
          );
          continue;
        }
      }
      await database.updateVideoDownloadJobFile(
        row.id,
        VideoDownloadJobFilesCompanion(
          currentRelativePath: Value<String>(move.targetRelativePath),
          targetRelativePath: Value<String?>(move.targetRelativePath),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(finalPath),
          ),
          kind: const Value<String>(videoDownloadCompanionFileKind),
          status: const Value<String>(VideoDownloadJobFileStatus.organized),
          updatedAt: Value<int>(_now().millisecondsSinceEpoch),
        ),
      );
      // 上一轮已改名、没来得及写库的也报：那一轮的通知同样没发出去。
      movedFrom?.add(
        p.normalize(
          p.joinAll(<String>[
            root,
            ..._portableRelative(move.originalRelativePath).split('/'),
          ]),
        ),
      );
      moved++;
    }
    return moved;
  }

  /// 种子内相对路径统一成 `/` 分隔、去掉开头的分隔符。
  static String _portableRelative(String value) =>
      value.replaceAll(r'\', '/').replaceFirst(RegExp(r'^/+'), '');

  /// [absolute] 去掉结尾的相对路径 [relative]（`/` 分隔）后的目录。
  static String _stripRelative(String absolute, String relative) {
    String dir = p.normalize(absolute);
    final int depth = relative
        .split('/')
        .where((String s) => s.isNotEmpty)
        .length;
    for (int i = 0; i < depth; i++) {
      dir = p.dirname(dir);
    }
    return dir;
  }

  /// [rows] 里还留在原位、能配上一个已落位视频的外挂件（纯计算，不碰磁盘 / 后端）。
  ///
  /// 视频行取 `video` / `extra`（特典视频的外挂字幕同样跟走）且已落位（当前路径 =
  /// 目标路径）；配对按它们**整理前**的位置（`originalRelativePath`）。候选是选中的、
  /// 当前路径仍是原路径的行，且二者之一：没有整理目标（整理器早先不排外挂件的存量
  /// 任务），或是已落过外挂件意图（[videoDownloadCompanionFileKind]、目标 ≠ 当前）却
  /// 没改成名的行——整理在「视频已改名、外挂件还没改」之间崩溃后，重算的计划配不上
  /// 外挂件，旧意图留在行上，不认它就永远滞留。这类行自己的旧目标不算占用。
  static List<VideoCompanionMove> _strandedCompanionMoves(
    VideoDownloadJobRow job,
    List<VideoDownloadJobFileRow> rows,
  ) {
    const String Function(String) norm = _portableRelative;
    final List<VideoCompanionAnchor> videos = <VideoCompanionAnchor>[
      for (final VideoDownloadJobFileRow row in rows)
        if ((row.kind == 'video' || row.kind == 'extra') &&
            row.selected &&
            row.backendFileIndex != null &&
            row.targetRelativePath != null &&
            (rootRegistry
                    .tryResolveNullable(row.finalAbsolutePath)
                    ?.trim()
                    .isNotEmpty ??
                false) &&
            norm(row.currentRelativePath) == norm(row.targetRelativePath!))
          VideoCompanionAnchor(
            backendFileIndex: row.backendFileIndex!,
            sourceRelativePath: row.originalRelativePath,
            targetRelativePath: norm(row.targetRelativePath!),
          ),
    ];
    if (videos.isEmpty) return const <VideoCompanionMove>[];
    bool unmovedIntent(VideoDownloadJobFileRow row) =>
        row.kind == videoDownloadCompanionFileKind &&
        row.targetRelativePath != null &&
        norm(row.targetRelativePath!) != norm(row.currentRelativePath);
    final List<VideoDownloadJobFileRow> candidateRows =
        <VideoDownloadJobFileRow>[
          for (final VideoDownloadJobFileRow row in rows)
            if (row.kind != 'video' &&
                row.kind != 'extra' &&
                row.selected &&
                row.backendFileIndex != null &&
                (row.targetRelativePath == null || unmovedIntent(row)) &&
                norm(row.currentRelativePath) ==
                    norm(row.originalRelativePath) &&
                videoReleaseCompanionKindOf(row.originalRelativePath) != null)
              row,
        ];
    if (candidateRows.isEmpty) return const <VideoCompanionMove>[];
    final Set<int> candidateIds = <int>{
      for (final VideoDownloadJobFileRow row in candidateRows) row.id,
    };
    final List<VideoCompanionCandidate> candidates = <VideoCompanionCandidate>[
      for (final VideoDownloadJobFileRow row in candidateRows)
        VideoCompanionCandidate(
          backendFileIndex: row.backendFileIndex!,
          relativePath: row.originalRelativePath,
        ),
    ];
    final List<String?> persistedTargets = <String?>[
      for (final VideoDownloadJobFileRow row in rows) row.targetRelativePath,
    ];
    return planVideoReleaseCompanions(
      videos: videos,
      candidates: candidates,
      reservedTargets: <String>[
        for (final VideoDownloadJobFileRow row in rows) ...<String>[
          norm(row.currentRelativePath),
          if (row.targetRelativePath case final String target
              when !candidateIds.contains(row.id))
            norm(target),
        ],
      ],
      // 非法字符替身沿用这条任务落过的意图（与视频同一套，见
      // [videoOrganizationKeepsLegacyNames]，意图已落过，不看磁盘）。
      legacyUnderscoreNames: videoOrganizationKeepsLegacyNames(
        title: job.title,
        year: job.year,
        persistedTargets: persistedTargets,
        legacyRootExists: false,
        currentRootExists: false,
      ),
    );
  }

  /// 手动「按域入库」任务的 organize：不重命名、不搬进受管视频来源，只把后端
  /// 报告的文件解析成本机绝对路径并核对存在性/体积，随后直接跳到 import 阶段
  /// （这类内容没有字幕概念，subtitle 阶段整段不进）。
  Future<void> _resolveDiscoveryDownloadPaths(VideoDownloadJobRow job) async {
    final VideoDownloadBackendBinding binding = await _binding(job);
    final String hash = job.backendTaskId ?? job.torrentHash ?? '';
    if (hash.isEmpty) {
      throw const VideoDownloadPipelineActionRequired('Torrent id is missing');
    }
    final List<VideoDownloadPathMapping> mappings = _effectivePathMappings(
      binding,
      observedSavePath: rootRegistry.tryResolveNullable(job.observedSavePath),
    );
    final ({VideoDownloadPathMapping mapping, String localPath}) saveRoot =
        await _validateObservedSavePath(job, mappings);
    final List<TorrentFileEntry> backendFiles = await binding.backend.listFiles(
      hash,
    );
    _ensureLeaseHeld();
    if (backendFiles.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The download has no visible files',
      );
    }
    await _ensureDownloadedFileRows(job, backendFiles);
    final Map<int, TorrentFileEntry> byIndex = <int, TorrentFileEntry>{
      for (final TorrentFileEntry file in backendFiles) file.index: file,
    };
    final List<VideoDownloadJobFileRow> selectedRows =
        (await database.getVideoDownloadJobFiles(job.jobId))
            .where((VideoDownloadJobFileRow row) => row.selected)
            .toList(growable: false);
    if (selectedRows.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The download task has no selected files',
      );
    }
    final int now = _now().millisecondsSinceEpoch;
    for (final VideoDownloadJobFileRow row in selectedRows) {
      _ensureLeaseHeld();
      final TorrentFileEntry? backendFile = row.backendFileIndex == null
          ? null
          : byIndex[row.backendFileIndex!];
      if (backendFile == null) {
        throw VideoDownloadPipelineActionRequired(
          'A selected torrent file is missing from the backend: '
          '${row.currentRelativePath}',
        );
      }
      final String? absolutePath = _resolveBackendFileLocalPath(
        remoteSavePath: rootRegistry.localPathOrEmpty(job.observedSavePath!),
        relativePath: backendFile.name,
        mapping: saveRoot.mapping,
        localSaveRoot: saveRoot.localPath,
      );
      if (absolutePath == null) {
        throw VideoDownloadPipelineActionRequired(
          'A downloaded file is outside the observed save path: '
          '${backendFile.name}',
        );
      }
      final File localFile = File(absolutePath);
      if (!await localFile.exists()) {
        throw VideoDownloadPipelineActionRequired(
          'A downloaded file is not accessible on this device: '
          '${backendFile.name}',
        );
      }
      if (backendFile.size > 0 &&
          await localFile.length() != backendFile.size) {
        throw VideoDownloadPipelineActionRequired(
          'A downloaded file size does not match: ${backendFile.name}',
        );
      }
      await database.updateVideoDownloadJobFile(
        row.id,
        VideoDownloadJobFilesCompanion(
          currentRelativePath: Value<String>(backendFile.name),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(absolutePath),
          ),
          sizeBytes: Value<int?>(backendFile.size),
          status: const Value<String>(VideoDownloadJobFileStatus.organized),
          error: const Value<String?>(null),
          updatedAt: Value<int>(now),
        ),
      );
    }
    if (downloadOnlyKindOfOrganizationPolicy(job.organizationPolicy) != null) {
      final TorrentBackend backend = binding.backend;
      if (!backend.capabilities.has(TorrentEngineFeature.removal) ||
          !await backend.removeTorrent(hash, deleteFiles: false)) {
        throw const VideoDownloadPipelineActionRequired(
          'The completed pack could not be detached from the download backend',
        );
      }
      _ensureLeaseHeld();
      // 释放物理 torrent 所有权与唯一索引槽位；下载文件和历史任务仍保留，
      // 用户随后可以从同一 TMW Part 再挑另一本。
      await database.updateVideoDownloadJob(
        job.jobId,
        const VideoDownloadJobsCompanion(
          backendTaskId: Value<String?>(null),
          torrentHash: Value<String?>(null),
        ),
      );
      _ensureLeaseHeld();
      await _releaseLeaseWith(
        () => database.completeVideoDownloadJob(
          jobId: job.jobId,
          workerId: workerId,
          completedAt: _now().millisecondsSinceEpoch,
        ),
      );
      await _notifyDownloadOnlyCompleted(job);
      return;
    }
    await _advance(job, VideoDownloadJobStage.import);
  }

  /// Reconciles a pre-v78 plan against its original backend location. Legacy
  /// plans deliberately never rename files or move torrent storage: the old
  /// JSON workflow imported in-place and could be seeding from arbitrary
  /// paths outside a managed source.
  Future<void> _reconcileLegacyDownload(VideoDownloadJobRow job) async {
    final VideoDownloadBackendBinding binding = await _binding(job);
    final String hash = job.backendTaskId ?? job.torrentHash ?? '';
    if (hash.isEmpty) {
      throw const VideoDownloadPipelineActionRequired('Torrent id is missing');
    }
    final List<VideoDownloadPathMapping> mappings = _effectivePathMappings(
      binding,
      observedSavePath: rootRegistry.tryResolveNullable(job.observedSavePath),
    );
    final ({VideoDownloadPathMapping mapping, String localPath}) saveRoot =
        await _validateObservedSavePath(job, mappings);
    final List<TorrentFileEntry> backendFiles = await binding.backend.listFiles(
      hash,
    );
    _ensureLeaseHeld();
    if (backendFiles.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The legacy torrent has no visible files',
      );
    }
    await _ensureDownloadedFileRows(job, backendFiles);
    final Map<int, TorrentFileEntry> byIndex = <int, TorrentFileEntry>{
      for (final TorrentFileEntry file in backendFiles) file.index: file,
    };
    final List<VideoDownloadJobFileRow> rows = await database
        .getVideoDownloadJobFiles(job.jobId);
    int videoCount = 0;
    final int now = _now().millisecondsSinceEpoch;
    for (final VideoDownloadJobFileRow row in rows) {
      _ensureLeaseHeld();
      final TorrentFileEntry? backendFile = row.backendFileIndex == null
          ? null
          : byIndex[row.backendFileIndex!];
      if (backendFile == null) continue;
      final String? absolutePath = _resolveBackendFileLocalPath(
        remoteSavePath: rootRegistry.localPathOrEmpty(job.observedSavePath!),
        relativePath: backendFile.name,
        mapping: saveRoot.mapping,
        localSaveRoot: saveRoot.localPath,
      );
      if (absolutePath == null) {
        throw VideoDownloadPipelineActionRequired(
          'Legacy backend file is outside the observed save path: '
          '${backendFile.name}',
        );
      }
      final File localFile = File(absolutePath);
      if (!await localFile.exists()) {
        throw VideoDownloadPipelineActionRequired(
          'Legacy backend file is not accessible on this device: '
          '${backendFile.name}',
        );
      }
      if (backendFile.size > 0 &&
          await localFile.length() != backendFile.size) {
        throw VideoDownloadPipelineActionRequired(
          'Legacy backend file size does not match: ${backendFile.name}',
        );
      }
      final bool isVideo = _isVideoFile(backendFile.name);
      final VideoNameInfo parsed = parseVideoFilename(
        p.basename(backendFile.name),
      );
      await database.updateVideoDownloadJobFile(
        row.id,
        VideoDownloadJobFilesCompanion(
          currentRelativePath: Value<String>(backendFile.name),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(absolutePath),
          ),
          kind: Value<String>(isVideo ? 'video' : 'other'),
          season: Value<int?>(parsed.season),
          episode: Value<int?>(parsed.episode),
          sizeBytes: Value<int?>(backendFile.size),
          status: Value<String>(
            isVideo
                ? VideoDownloadJobFileStatus.organized
                : VideoDownloadJobFileStatus.skipped,
          ),
          error: const Value<String?>(null),
          updatedAt: Value<int>(now),
        ),
      );
      if (isVideo) videoCount++;
    }
    if (videoCount == 0) {
      throw const VideoDownloadPipelineActionRequired(
        'The legacy torrent has no supported video files',
      );
    }
    await _advance(job, VideoDownloadJobStage.subtitle);
  }

  /// 把电影任务改成剧集任务（BUG-2760，整理器判定种子是多集合集包）。
  ///
  /// 身份快照里的 TMDB / IMDb id 属于**电影**命名空间，不能拿去当剧集身份；
  /// 这里不改写快照，而是由 [_mediaReference] 在「快照 kind ≠ 任务 kind」时丢弃
  /// 这些 id（刮削改走媒体库自动识别）。旧行没有快照时先按改判前的形态补写一份，
  /// 让这条判据对它同样成立。
  Future<VideoDownloadJobRow> _reclassifyMovieJobAsEpisodic(
    VideoDownloadJobRow job,
  ) async {
    _ensureLeaseHeld();
    fushiDebugPrint(
      '[download-organize] ${job.jobId}: movie job holds a multi-episode '
      'pack, reclassifying as tv',
    );
    await database.updateVideoDownloadJob(
      job.jobId,
      VideoDownloadJobsCompanion(
        mediaKind: Value<String>(VideoMetadataMediaKind.tv.name),
        discoveryCategory:
            job.discoveryCategory == VideoDiscoveryCategory.movie.name
            ? Value<String?>(VideoDiscoveryCategory.tv.name)
            : const Value<String?>.absent(),
        identityJson: job.identityJson == null
            ? Value<String?>(encodeVideoMediaReference(_mediaReference(job)))
            : const Value<String?>.absent(),
        updatedAt: Value<int>(_now().millisecondsSinceEpoch),
      ),
    );
    _ensureLeaseHeld();
    return await database.getVideoDownloadJob(job.jobId) ?? job;
  }

  /// 把剧集任务改成单部正片的电影任务（9Fpg5zXriP，整理器判定种子里只有一部
  /// 无集号正片，见 [VideoOrganizationPlan.standaloneFeatureTitle]）。
  ///
  /// 剧集身份描述的是**另一部作品**（TV 版）：它的 TMDB / IMDb / MAL / AniDB id、
  /// 原名与别名，不论哪家资料源都不属于这部正片（剧场版在 AniDB / MAL / TMDB 都是
  /// 独立条目）。与 BUG-2760 只丢 TMDB / IMDb 不同，这里**整份清掉**身份快照与
  /// `metadata_provider` / `external_id`：保留任何一个 id，scrape 阶段与库内补刮
  /// （[videoDownloadJobConfirmedLookups]）都会把剧场版绑回 TV 版。清掉后刮削改走
  /// 媒体库自动识别（AniDB ED2K 哈希按文件认得出剧场版自己的条目）。
  ///
  /// 任务标题 / 年份 / 季号同步改成按文件取的名字、无年份、无季——它们是整理
  /// 目标路径的输入，崩溃重放以电影请求重算必须得到同一条路径。
  Future<VideoDownloadJobRow> _reclassifySeriesJobAsStandaloneFeature(
    VideoDownloadJobRow job,
    String featureTitle,
  ) async {
    _ensureLeaseHeld();
    fushiDebugPrint(
      '[download-organize] ${job.jobId}: tv job holds a single standalone '
      'feature, reclassifying as movie "$featureTitle"',
    );
    await database.updateVideoDownloadJob(
      job.jobId,
      VideoDownloadJobsCompanion(
        mediaKind: Value<String>(VideoMetadataMediaKind.movie.name),
        discoveryCategory:
            job.discoveryCategory == VideoDiscoveryCategory.tv.name
            ? Value<String?>(VideoDiscoveryCategory.movie.name)
            : const Value<String?>.absent(),
        identityJson: const Value<String?>(null),
        metadataProvider: const Value<String?>(null),
        externalId: const Value<String?>(null),
        title: Value<String>(featureTitle),
        year: const Value<int?>(null),
        season: const Value<int?>(null),
        updatedAt: Value<int>(_now().millisecondsSinceEpoch),
      ),
    );
    _ensureLeaseHeld();
    return await database.getVideoDownloadJob(job.jobId) ?? job;
  }

  /// 这条任务的整理是否沿用旧的 `_` 替身（判据见
  /// [videoOrganizationKeepsLegacyNames]）：已落过的整理意图（崩溃重放）优先，
  /// 其次看来源库根下哪种规则的作品目录已经存在。
  Future<bool> _keepsLegacyOrganizationNames(
    VideoDownloadJobRow job,
    List<VideoDownloadJobFileRow> rows,
    String sourceRoot,
  ) async {
    Future<bool> rootExists({required bool legacy}) async {
      try {
        return await Directory(
          p.join(
            sourceRoot,
            videoOrganizationDisplayRoot(job.title, job.year, legacy: legacy),
          ),
        ).exists();
      } on FormatException {
        return false;
      }
    }

    return videoOrganizationKeepsLegacyNames(
      title: job.title,
      year: job.year,
      persistedTargets: <String?>[
        for (final VideoDownloadJobFileRow row in rows) row.targetRelativePath,
      ],
      legacyRootExists: await rootExists(legacy: true),
      currentRootExists: await rootExists(legacy: false),
    );
  }

  Future<void> _persistOrganizationIntent(
    VideoDownloadJobRow job,
    VideoOrganizationPlan plan,
    List<TorrentFileEntry> backendFiles,
  ) async {
    _ensureLeaseHeld();
    final Map<int, TorrentFileEntry> files = <int, TorrentFileEntry>{
      for (final TorrentFileEntry file in backendFiles) file.index: file,
    };
    final int now = _now().millisecondsSinceEpoch;
    for (final VideoOrganizationFilePlan file in plan.files) {
      _ensureLeaseHeld();
      final VideoDownloadJobFileRow? row = await _jobFileByIndex(
        job.jobId,
        file.backendFileIndex,
      );
      if (row == null) continue;
      await database.updateVideoDownloadJobFile(
        row.id,
        VideoDownloadJobFilesCompanion(
          targetRelativePath: Value<String?>(file.targetRelativePath),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(file.finalLocalPath),
          ),
          // 同包并列作品也是 `video`，靠「无集号」区分（见
          // [isVideoDownloadSiblingWorkRow]）。
          // 原盘里的文件（BUG-4245）不是散装视频：`other`，入库按整盘走
          // （[videoDownloadJobDiscs] 从路径认回盘）。
          // 随视频发布的外挂字幕 / 外挂音轨：[videoDownloadCompanionFileKind]，
          // 不当视频入库、不配字幕、不刮削。
          kind: Value<String>(
            file.companion != null
                ? videoDownloadCompanionFileKind
                : file.disc != null
                ? 'other'
                : file.targetRelativePath.contains('/Extras/') &&
                      !file.siblingWork
                ? 'extra'
                : 'video',
          ),
          season: Value<int?>(file.seasonNumber),
          episode: Value<int?>(file.episodeNumber),
          sizeBytes: Value<int?>(files[file.backendFileIndex]?.size),
          updatedAt: Value<int>(now),
        ),
      );
    }
  }

  Future<void> _advanceToSubtitle(
    VideoDownloadJobRow job,
    List<VideoDownloadJobFileRow> rows,
  ) async {
    String? root;
    for (final VideoDownloadJobFileRow row in rows) {
      final String? relative = row.targetRelativePath;
      if (relative != null && relative.contains('/')) {
        root = relative.substring(0, relative.indexOf('/'));
        break;
      }
    }
    await _advance(
      job,
      VideoDownloadJobStage.subtitle,
      targetRelativeRoot: root,
    );
  }

  Future<bool> _organizedFilesExist(List<VideoDownloadJobFileRow> rows) async {
    final List<VideoDownloadJobFileRow> planned = rows
        .where(
          (VideoDownloadJobFileRow row) =>
              row.finalAbsolutePath != null && row.targetRelativePath != null,
        )
        .toList();
    if (planned.isEmpty) return false;
    for (final VideoDownloadJobFileRow row in planned) {
      final File file = File(
        rootRegistry.localPathOrEmpty(row.finalAbsolutePath!),
      );
      if (!await file.exists()) return false;
      if (row.sizeBytes != null && await file.length() != row.sizeBytes) {
        return false;
      }
    }
    return true;
  }

  Future<void> _markFilesOrganized(List<VideoDownloadJobFileRow> rows) async {
    final int now = _now().millisecondsSinceEpoch;
    for (final VideoDownloadJobFileRow row in rows) {
      _ensureLeaseHeld();
      if (row.finalAbsolutePath == null) continue;
      await database.updateVideoDownloadJobFile(
        row.id,
        VideoDownloadJobFilesCompanion(
          status: const Value<String>(VideoDownloadJobFileStatus.organized),
          updatedAt: Value<int>(now),
        ),
      );
    }
  }

  Future<void> _installSubtitles(VideoDownloadJobRow job) async {
    _ensureLeaseHeld();
    if (job.organizationPolicy == 'legacy') {
      await _installLegacyStagedSubtitles(job);
      return;
    }
    final VideoDownloadSubtitlePolicy policy =
        VideoDownloadSubtitlePolicy.values.asNameMap()[job.subtitlePolicy] ??
        VideoDownloadSubtitlePolicy.bestEffort;
    if (policy == VideoDownloadSubtitlePolicy.none) {
      await _advance(job, VideoDownloadJobStage.import);
      return;
    }
    // 来源集合按「这一轮」借：宿主运行期间改了 key / 开关，下一轮字幕阶段就用新的；
    // 这一轮借到的用到本阶段结束，期间配置再变也不会被拔掉。
    final VideoSubtitleRegistryLease? lease = subtitleRegistrySource?.acquire();
    if (lease == null) {
      if (policy == VideoDownloadSubtitlePolicy.required) {
        throw const VideoDownloadPipelineActionRequired(
          'Required subtitles are not configured on this device',
        );
      }
      await _advance(job, VideoDownloadJobStage.import);
      return;
    }
    engineLog.logDiagnostic(
      'VideoDownloadPipeline',
      'subtitle stage ${job.jobId}: sources '
          '${lease.registry.providers.map((VideoSubtitleProvider p) => p.id).join('+')}',
    );
    try {
      await _installSubtitlesWith(
        job,
        policy,
        lease.registry,
        _subtitleLanguages(),
      );
    } finally {
      lease.release();
    }
  }

  Future<void> _installSubtitlesWith(
    VideoDownloadJobRow job,
    VideoDownloadSubtitlePolicy policy,
    VideoSubtitleRegistry subtitleRegistry,
    VideoDownloadSubtitleLanguages languages,
  ) async {
    final List<String> preferredSubtitleLanguages = languages.preferred;
    // 只有原盘、没有散装视频（BUG-4245）：外挂字幕没有挂靠对象——盘的字幕是盘上
    // 自带的 PGS 轨，库里的成员是 `.mpls` / DVD title。不搜、不按 required 判失败。
    // 判据是显式的「有原盘且没有 video 行」：没有原盘、video 行又恰好没落盘路径
    // 的任务不在此列，仍走下面的 required 语义，不静默推进。
    final List<VideoDownloadJobFileRow> stageRows = await database
        .getVideoDownloadJobFiles(job.jobId);
    if (!stageRows.any((VideoDownloadJobFileRow row) => row.kind == 'video') &&
        videoDownloadJobDiscs(stageRows).isNotEmpty) {
      await _advance(job, VideoDownloadJobStage.import);
      return;
    }
    // 按作品的字幕语言一次性解析：整条任务的所有分集共用同一个答案。
    final String? perWorkLanguage = await _resolvePerWorkSubtitleLanguage(job);
    _ensureLeaseHeld();
    // 按作品的语言只提名次、不收窄搜索面：它来自字幕工作台的筛选记忆
    // （`jimaku_pref_langs`，选择即写），那是「列出来给我看」的 UI 筛选器，不是
    // 「这部番只下这个语言」的下载策略。塞进 `languages:`（provider 侧是服务端硬
    // 过滤参数）会让该语言没字幕的任务一条都下不到、policy=required 时直接变
    // needsAttention，而用户从没表达过这个意思，也没有任何入口能撤销（选「全部」
    // 刻意不写、偏好层没有 remove）。排序首选由下面的 `explicitLanguage` 负责。
    final List<String> searchLanguages;
    if (preferredSubtitleLanguages.isEmpty) {
      // 全局「不限」：保持不限。
      searchLanguages = const <String>[];
    } else if (perWorkLanguage == null) {
      searchLanguages = preferredSubtitleLanguages;
    } else {
      searchLanguages = <String>[
        perWorkLanguage,
        ...preferredSubtitleLanguages.where(
          (String language) => language != perWorkLanguage,
        ),
      ];
    }
    final List<VideoDownloadJobFileRow> files =
        (await database.getVideoDownloadJobFiles(job.jobId))
            .where(
              (VideoDownloadJobFileRow row) =>
                  row.kind == 'video' && row.finalAbsolutePath != null,
            )
            .toList();
    // 多部电影一个种子（BUG-2007）：job 携带的身份只描述用户确认的那一部
    // （= 主片，与组织器抬正片同判据，见 [mainMovieDownloadFile]）。并列正片拿 job 标题去搜
    // 只会装上主片的字幕，这里直接跳过——等它们刮出各自规范身份后由刮削后
    // 字幕补齐链路（VideoSubtitleBackfillService）接手。
    final VideoDownloadJobFileRow? movieMain =
        job.mediaKind == VideoMetadataMediaKind.movie.name
        ? mainMovieDownloadFile(files, title: job.title)
        : null;
    bool anyInstalled = false;
    for (final VideoDownloadJobFileRow file in files) {
      if (movieMain != null && file.id != movieMain.id) continue;
      // 同包并列作品（kg41f2PGdC）同理：任务身份不是它的身份，按任务身份搜到的
      // 只会是本作的字幕。
      if (isVideoDownloadSiblingWorkRow(job, file)) continue;
      final List<VideoDownloadJobSubtitleRow> existing = await database
          .getVideoDownloadJobSubtitles(job.jobId);
      final VideoDownloadJobSubtitleRow? prior = existing
          .where(
            (VideoDownloadJobSubtitleRow row) =>
                row.jobFileId == file.id &&
                row.status == VideoDownloadJobSubtitleStatus.placed,
          )
          .firstOrNull;
      if (prior?.status == VideoDownloadJobSubtitleStatus.placed &&
          prior?.finalPath != null &&
          await File(
            rootRegistry.localPathOrEmpty(prior!.finalPath!),
          ).exists()) {
        anyInstalled = true;
        continue;
      }
      final VideoDownloadJobSubtitleRow? resolving = existing
          .where(
            (VideoDownloadJobSubtitleRow row) =>
                row.jobFileId == file.id &&
                row.selectedSubtitleId != null &&
                row.status == VideoDownloadJobSubtitleStatus.resolving,
          )
          .firstOrNull;
      final VideoDownloadJobSubtitleRow? manual = existing
          .where(
            (VideoDownloadJobSubtitleRow row) =>
                row.jobFileId == null &&
                row.selectedSubtitleId != null &&
                row.status == VideoDownloadJobSubtitleStatus.pending &&
                (row.season == null || row.season == file.season) &&
                (row.episode == null || row.episode == file.episode),
          )
          .firstOrNull;
      // A resolving row is the durable choice made before the previous
      // download/write side effect. Re-resolve that exact provider item after
      // a restart instead of choosing a possibly different first result.
      final VideoDownloadJobSubtitleRow? persistedSelection =
          manual ?? resolving;
      final String subtitleId =
          persistedSelection?.subtitleId ?? '${job.jobId}:${file.id}';
      try {
        final File video = File(
          rootRegistry.localPathOrEmpty(file.finalAbsolutePath!),
        );
        final ProviderBatchResult<VideoSubtitleCandidate> result =
            await subtitleRegistry.search(
              VideoSubtitleSearchRequest(
                media: _mediaReference(
                  job,
                ).copyWithEpisode(season: file.season, episode: file.episode),
                season: file.season,
                episode: file.episode,
                languages: searchLanguages,
                fingerprint: LocalVideoFingerprint(
                  fileSize: await video.length(),
                  fileName: p.basename(video.path),
                  openSubtitlesMovieHash: await computeOpenSubtitlesMovieHash(
                    video.path,
                  ),
                ),
              ),
            );
        _ensureLeaseHeld();
        if (result.items.isEmpty) {
          final String message = subtitleRegistry.describeEmptySearch(result);
          await _recordUnavailableSubtitle(job, file, subtitleId, message);
          if (policy == VideoDownloadSubtitlePolicy.required) {
            throw VideoDownloadPipelineActionRequired(message);
          }
          continue;
        }
        VideoSubtitleCandidate? candidate;
        if (persistedSelection != null) {
          for (final VideoSubtitleCandidate value in result.items) {
            if (value.providerId == persistedSelection.provider &&
                value.remoteId == persistedSelection.selectedSubtitleId) {
              candidate = value;
              break;
            }
          }
          if (candidate == null) {
            final String message = result.failures.isEmpty
                ? 'The selected subtitle is no longer available'
                : result.failures.first.message;
            await _recordUnavailableSubtitle(
              job,
              file,
              subtitleId,
              message,
              existingSelection: persistedSelection,
            );
            throw VideoDownloadPipelineActionRequired(message);
          }
        }
        // 自动选片时**先验证再采用**：下载候选字节，用时长/内容判据核一遍，不过
        // 就换下一个候选（BUG-1697）。旧实现直接 `result.items.first`，排序只按
        // provider 优先级与下载量，从不看内容——把整季合并文件装到某一集上是无声
        // 通过的。手动选中的候选（persistedSelection）不参与筛选：用户的显式选择
        // 优先于任何启发式。
        _VerifiedSubtitleBytes? verified;
        if (candidate == null) {
          final ({_VerifiedSubtitleBytes? picked, String? reason}) selection =
              await _selectVerifiedSubtitle(
                subtitleRegistry: subtitleRegistry,
                languages: languages,
                candidates: result.items,
                videoPath: video.path,
                explicitLanguage: perWorkLanguage,
              );
          verified = selection.picked;
          if (verified == null) {
            // 原因要说清是「都没通过校验」还是「一条都没下下来」——两者对用户是
            // 不同的动作（改条目 vs 查网络）。
            final String message =
                selection.reason ??
                'No subtitle candidate could be verified against this video';
            await _recordUnavailableSubtitle(job, file, subtitleId, message);
            if (policy == VideoDownloadSubtitlePolicy.required) {
              throw VideoDownloadPipelineActionRequired(message);
            }
            continue;
          }
          candidate = verified.candidate;
        }
        final String extension = _safeSubtitleExtension(candidate.fileName);
        final String language = candidate.language.trim().isEmpty
            ? 'und'
            : candidate.language.trim().toLowerCase();
        final String initialTarget = p.join(
          p.dirname(video.path),
          '${p.basenameWithoutExtension(video.path)}.$language$extension',
        );
        final int now = _now().millisecondsSinceEpoch;
        final String initialTempPath = '$initialTarget.${job.jobId}.fushi.tmp';
        // Persist the selected remote identity before downloading its temporary
        // payload. OpenSubtitles/Jimaku URLs themselves are never persisted.
        await database.upsertVideoDownloadJobSubtitle(
          VideoDownloadJobSubtitlesCompanion(
            subtitleId: Value<String>(subtitleId),
            jobId: Value<String>(job.jobId),
            jobFileId: Value<int?>(file.id),
            provider: Value<String>(candidate.providerId),
            selectedSubtitleId: Value<String?>(candidate.remoteId),
            language: Value<String?>(language),
            season: Value<int?>(file.season),
            episode: Value<int?>(file.episode),
            originalFileName: Value<String?>(candidate.fileName),
            stagedPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(initialTempPath),
            ),
            finalPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(initialTarget),
            ),
            status: const Value<String>(
              VideoDownloadJobSubtitleStatus.resolving,
            ),
            createdAt: Value<int>(persistedSelection?.createdAt ?? now),
            updatedAt: Value<int>(now),
          ),
        );
        // 自动路径已经在校验时下过一次字节，直接复用——校验不该让每条字幕多下
        // 一遍。手动/续跑路径没验过，这里才真去下。
        final VideoSubtitleDownload download =
            verified?.download ?? await subtitleRegistry.download(candidate);
        _ensureLeaseHeld();
        // 打包源（SubDL 的 zip）的候选名只是下载前的猜测 `<release>.srt`，真实扩展名
        // 要解包后才知道：sidecar 扩展名以 `download.fileName` 为准（空才回退候选名），
        // 否则 ASS/VTT 会被装成 `.srt`——时轴校验按内容解析、拦不住这个。
        final String resolvedFileName = download.fileName.trim().isEmpty
            ? candidate.fileName
            : download.fileName;
        final String resolvedExtension = _safeSubtitleExtension(
          resolvedFileName,
        );
        final String resolvedInitialTarget = resolvedExtension == extension
            ? initialTarget
            : p.join(
                p.dirname(video.path),
                '${p.basenameWithoutExtension(video.path)}'
                '.$language$resolvedExtension',
              );
        final Uint8List subtitleBytes = await _sidecarBytes(
          download.bytes,
          videoPath: video.path,
          initialTarget: resolvedInitialTarget,
        );
        _ensureLeaseHeld();
        final String selectedTarget = await _selectSidecarTarget(
          bytes: subtitleBytes,
          initialTarget: resolvedInitialTarget,
        );
        final String tempPath = '$selectedTarget.${job.jobId}.fushi.tmp';
        // The exact conflict-free destination is another durable intent. If
        // the process exits after rename but before `placed`, the next run
        // downloads the same selected item, verifies content at this path and
        // adopts it without creating a second sidecar.
        await database.updateVideoDownloadJobSubtitle(
          subtitleId,
          VideoDownloadJobSubtitlesCompanion(
            originalFileName: Value<String?>(resolvedFileName),
            stagedPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(tempPath),
            ),
            finalPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(selectedTarget),
            ),
            updatedAt: Value<int>(_now().millisecondsSinceEpoch),
          ),
        );
        _ensureLeaseHeld();
        final String installed = await _installSidecarAtTargetAtomically(
          bytes: subtitleBytes,
          target: selectedTarget,
          tempPath: tempPath,
        );
        _ensureLeaseHeld();
        await database.updateVideoDownloadJobSubtitle(
          subtitleId,
          VideoDownloadJobSubtitlesCompanion(
            stagedPath: const Value<StoredPath?>(null),
            finalPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(installed),
            ),
            status: const Value<String>(VideoDownloadJobSubtitleStatus.placed),
            error: const Value<String?>(null),
            updatedAt: Value<int>(_now().millisecondsSinceEpoch),
          ),
        );
        anyInstalled = true;
      } on VideoDownloadPipelineActionRequired {
        rethrow;
      } on NativeLibraryUnavailableError {
        rethrow;
      } catch (error) {
        await _recordUnavailableSubtitle(
          job,
          file,
          subtitleId,
          _safeError(error.toString()),
          existingSelection: persistedSelection,
        );
        if (policy == VideoDownloadSubtitlePolicy.required) rethrow;
      }
    }
    if (policy == VideoDownloadSubtitlePolicy.required && !anyInstalled) {
      throw const VideoDownloadPipelineActionRequired(
        'Required subtitles could not be installed',
      );
    }
    await _advance(job, VideoDownloadJobStage.import);
  }

  /// 问 [subtitleLanguageResolver] 这部作品要什么字幕语言。null = 没接解析器 /
  /// 它不表态。异常原样冒泡，由阶段执行器统一按可重试 / needsAttention 处理。
  Future<String?> _resolvePerWorkSubtitleLanguage(
    VideoDownloadJobRow job,
  ) async {
    final VideoDownloadSubtitleLanguageResolver? resolver =
        subtitleLanguageResolver;
    if (resolver == null) return null;
    final String? code = await resolver(
      VideoDownloadSubtitleLanguageQuery(
        jobId: job.jobId,
        title: job.title,
        year: job.year,
        metadataProvider: job.metadataProvider,
        externalId: job.externalId,
      ),
    );
    final String normalized = code?.trim() ?? '';
    return normalized.isEmpty ? null : normalized;
  }

  /// 依次下载 [candidates] 并做时长/内容校验，返回**第一个通过**的候选及其字节。
  ///
  /// 为什么要真下下来才能判：判据看的是字幕内容本身（最后一句结束在哪），搜索
  /// 结果里只有文件名和体积。体积判不了——同样 40KB 的 ass 可能是一集也可能是
  /// 整季。
  ///
  /// [kSubtitleVerifyMaxCandidates] 是硬上界：候选可能有几十条（多语言 × 多压制
  /// 组），全下一遍既慢又是对来源站的滥用。试完前 N 条还没通过就放弃，让用户
  /// 手动选——那时候自动匹配本来也不该硬猜。
  ///
  /// 探不到视频时长（缺 ffprobe / 超时）时判据退化成只做内容自检，**绝不因为
  /// 探测失败就拒收**。
  Future<({_VerifiedSubtitleBytes? picked, String? reason})>
  _selectVerifiedSubtitle({
    required VideoSubtitleRegistry subtitleRegistry,
    required VideoDownloadSubtitleLanguages languages,
    required List<VideoSubtitleCandidate> candidates,
    required String videoPath,
    String? explicitLanguage,
  }) async {
    if (candidates.isEmpty) {
      return (picked: null, reason: 'No subtitle candidate was returned');
    }
    // 一次 ffprobe 拿两件事实：时长（校验用）+ 音轨语言（选语言用）。
    final VideoProbeFacts facts = await probeVideoFacts(videoPath);
    _ensureLeaseHeld();
    final KnownVideoDuration? known = facts.durationMs == null
        ? null
        : KnownVideoDuration.probed(facts.durationMs!);
    // 默认取**视频自己的语言**：按作品的解析器 / 设置里显式选过就用那个，否则用
    // 音轨自报的语言。这里是**排序**不是过滤——只有英文字幕的日语番仍然配得上，
    // 只是排在后面。
    final String? preferredLanguage = resolveSubtitleDownloadLanguage(
      explicitSubtitlePreference:
          explicitLanguage ?? languages.preferred.firstOrNull,
      contentMetadataLanguage: facts.primaryAudioLanguage,
      globalDefaultContentLanguage: languages.defaultContentLanguage,
    );
    final List<VideoSubtitleCandidate> ordered = rankByPreferredLanguage(
      candidates,
      preferredLanguage,
      (VideoSubtitleCandidate c) => c.language,
    );
    String? lastRejection;
    String? lastDownloadError;
    final int limit = ordered.length < kSubtitleVerifyMaxCandidates
        ? ordered.length
        : kSubtitleVerifyMaxCandidates;
    for (int i = 0; i < limit; i++) {
      final VideoSubtitleCandidate candidate = ordered[i];
      final VideoSubtitleDownload download;
      try {
        download = await subtitleRegistry.download(candidate);
      } on Object catch (error) {
        // 单条下载失败不该中断整轮筛选——下一条可能好好的。
        lastDownloadError = _safeError(error.toString());
        fushiDebugPrint(
          '[subtitle] candidate download failed '
          '(${candidate.providerId}:${candidate.remoteId}): $error',
        );
        continue;
      }
      _ensureLeaseHeld();
      final SubtitleTimingCheck check = checkSubtitleTiming(
        summarizeSubtitleTiming(await decodeTextBytes(download.bytes)),
        video: known,
      );
      if (!check.rejected) {
        return (
          picked: _VerifiedSubtitleBytes(
            candidate: candidate,
            download: download,
          ),
          reason: null,
        );
      }
      lastRejection = check.detail;
      fushiDebugPrint(
        '[subtitle] rejected candidate '
        '"${candidate.fileName}": ${check.detail}',
      );
    }
    // 一条都没通过就不退而求其次：硬装一个只会让用户以为自动匹配好了，而错字幕
    // 比没字幕更难发现。原因分两类回给调用方——「都没通过校验」要改条目，
    // 「一条都没下下来」要查网络。
    if (lastRejection != null) {
      return (
        picked: null,
        reason: 'No subtitle candidate matched this video ($lastRejection)',
      );
    }
    return (
      picked: null,
      reason: lastDownloadError == null
          ? 'No subtitle candidate could be downloaded'
          : 'Subtitle download failed: $lastDownloadError',
    );
  }

  /// Copies old JSON-plan subtitle staging files without consuming them.
  /// This mirrors the pre-v78 workflow: a video that already has any sidecar
  /// is left untouched, because that sidecar may have been placed or edited by
  /// the user outside Fushi.
  ///
  /// 暂存件是字幕原稿：旧版在视频真正下完那一轮才对轴（计划的
  /// `subtitleAlignPending`），所以这里与管线自己下的字幕同一条规则——装了对齐器
  /// 就按视频对轴再落盘（[_sidecarBytes]）。
  Future<void> _installLegacyStagedSubtitles(VideoDownloadJobRow job) async {
    final VideoDownloadSubtitlePolicy policy =
        VideoDownloadSubtitlePolicy.values.asNameMap()[job.subtitlePolicy] ??
        VideoDownloadSubtitlePolicy.bestEffort;
    if (policy == VideoDownloadSubtitlePolicy.none) {
      await _advance(job, VideoDownloadJobStage.import);
      return;
    }
    final List<VideoDownloadJobFileRow> videos =
        (await database.getVideoDownloadJobFiles(job.jobId))
            .where(
              (VideoDownloadJobFileRow row) =>
                  row.kind == 'video' && row.finalAbsolutePath != null,
            )
            .toList()
          ..sort(_compareJobFiles);
    final List<VideoDownloadJobSubtitleRow> subtitles = await database
        .getVideoDownloadJobSubtitles(job.jobId);
    bool installed = false;
    for (final VideoDownloadJobSubtitleRow subtitle in subtitles) {
      _ensureLeaseHeld();
      if (subtitle.status == VideoDownloadJobSubtitleStatus.placed &&
          subtitle.finalPath != null &&
          await File(
            rootRegistry.localPathOrEmpty(subtitle.finalPath!),
          ).exists()) {
        installed = true;
        continue;
      }
      if (subtitle.status == VideoDownloadJobSubtitleStatus.skipped) continue;
      final VideoDownloadJobFileRow? video = _matchLegacySubtitleVideo(
        subtitle,
        videos,
      );
      final String? stagedPath = rootRegistry.tryResolveNullable(
        subtitle.stagedPath,
      );
      if (video == null || stagedPath == null || stagedPath.trim().isEmpty) {
        await _markLegacySubtitleUnavailable(
          subtitle,
          video,
          'Legacy subtitle could not be paired to a video file',
        );
        if (policy == VideoDownloadSubtitlePolicy.required) {
          throw const VideoDownloadPipelineActionRequired(
            'A required legacy subtitle could not be paired to a video file',
          );
        }
        continue;
      }
      final File staged = File(stagedPath);
      if (!await staged.exists()) {
        await _markLegacySubtitleUnavailable(
          subtitle,
          video,
          'Legacy subtitle staging file is no longer accessible',
        );
        if (policy == VideoDownloadSubtitlePolicy.required) {
          throw const VideoDownloadPipelineActionRequired(
            'A required legacy subtitle staging file is unavailable',
          );
        }
        continue;
      }
      final String videoPath = rootRegistry.localPathOrEmpty(
        video.finalAbsolutePath!,
      );
      final String? existingSidecar = await _firstSidecarPath(videoPath);
      if (existingSidecar != null) {
        final bool sameContent = await _isSidecarOfStaged(
          staged,
          File(existingSidecar),
        );
        await database.updateVideoDownloadJobSubtitle(
          subtitle.subtitleId,
          VideoDownloadJobSubtitlesCompanion(
            jobFileId: Value<int?>(video.id),
            finalPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(
                sameContent ? existingSidecar : null,
              ),
            ),
            status: Value<String>(
              sameContent
                  ? VideoDownloadJobSubtitleStatus.placed
                  : VideoDownloadJobSubtitleStatus.skipped,
            ),
            error: Value<String?>(
              sameContent
                  ? null
                  : 'A sidecar already exists; the legacy staging file was kept',
            ),
            updatedAt: Value<int>(_now().millisecondsSinceEpoch),
          ),
        );
        if (sameContent) installed = true;
        continue;
      }
      final String extension = _safeSubtitleExtension(
        subtitle.originalFileName ?? stagedPath,
      );
      final String language = subtitle.language?.trim() ?? '';
      final String languageSegment = language.isEmpty ? '' : '.$language';
      final String targetPath = p.join(
        p.dirname(videoPath),
        '${p.basenameWithoutExtension(videoPath)}$languageSegment$extension',
      );
      final File target = File(targetPath);
      if (await target.exists()) {
        await database.updateVideoDownloadJobSubtitle(
          subtitle.subtitleId,
          VideoDownloadJobSubtitlesCompanion(
            jobFileId: Value<int?>(video.id),
            status: const Value<String>(VideoDownloadJobSubtitleStatus.skipped),
            error: const Value<String?>(
              'The subtitle target already exists; nothing was overwritten',
            ),
            updatedAt: Value<int>(_now().millisecondsSinceEpoch),
          ),
        );
        continue;
      }
      final String tempPath = '$targetPath.${job.jobId}.legacy-copy.tmp';
      final File temp = File(tempPath);
      if (await temp.exists()) await temp.delete();
      await target.parent.create(recursive: true);
      await temp.writeAsBytes(
        await _sidecarBytes(
          await staged.readAsBytes(),
          videoPath: videoPath,
          initialTarget: targetPath,
        ),
        flush: true,
      );
      _ensureLeaseHeld();
      if (await target.exists()) {
        await temp.delete();
        await database.updateVideoDownloadJobSubtitle(
          subtitle.subtitleId,
          VideoDownloadJobSubtitlesCompanion(
            jobFileId: Value<int?>(video.id),
            status: const Value<String>(VideoDownloadJobSubtitleStatus.skipped),
            error: const Value<String?>(
              'The subtitle target changed while copying; nothing was overwritten',
            ),
            updatedAt: Value<int>(_now().millisecondsSinceEpoch),
          ),
        );
        continue;
      }
      await temp.rename(target.path);
      await database.updateVideoDownloadJobSubtitle(
        subtitle.subtitleId,
        VideoDownloadJobSubtitlesCompanion(
          jobFileId: Value<int?>(video.id),
          finalPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(target.path),
          ),
          status: const Value<String>(VideoDownloadJobSubtitleStatus.placed),
          error: const Value<String?>(null),
          updatedAt: Value<int>(_now().millisecondsSinceEpoch),
        ),
      );
      installed = true;
    }
    if (policy == VideoDownloadSubtitlePolicy.required && !installed) {
      throw const VideoDownloadPipelineActionRequired(
        'Required legacy subtitles could not be installed',
      );
    }
    await _advance(job, VideoDownloadJobStage.import);
  }

  Future<void> _markLegacySubtitleUnavailable(
    VideoDownloadJobSubtitleRow subtitle,
    VideoDownloadJobFileRow? video,
    String error,
  ) => database.updateVideoDownloadJobSubtitle(
    subtitle.subtitleId,
    VideoDownloadJobSubtitlesCompanion(
      jobFileId: Value<int?>(video?.id),
      status: const Value<String>(VideoDownloadJobSubtitleStatus.unavailable),
      error: Value<String?>(error),
      updatedAt: Value<int>(_now().millisecondsSinceEpoch),
    ),
  );

  static VideoDownloadJobFileRow? _matchLegacySubtitleVideo(
    VideoDownloadJobSubtitleRow subtitle,
    List<VideoDownloadJobFileRow> videos,
  ) {
    if (subtitle.jobFileId != null) {
      for (final VideoDownloadJobFileRow video in videos) {
        if (video.id == subtitle.jobFileId) return video;
      }
    }
    if (subtitle.episode != null) {
      for (final VideoDownloadJobFileRow video in videos) {
        if (video.episode == subtitle.episode &&
            (subtitle.season == null || video.season == subtitle.season)) {
          return video;
        }
      }
    }
    if (videos.length == 1 &&
        (subtitle.episode == null || videos.single.episode == null)) {
      return videos.single;
    }
    return null;
  }

  static Future<String?> _firstSidecarPath(String videoPath) async {
    final Directory directory = Directory(p.dirname(videoPath));
    if (!await directory.exists()) return null;
    final List<String> names = <String>[];
    await for (final FileSystemEntity entity in directory.list(
      followLinks: false,
    )) {
      if (entity is File) names.add(p.basename(entity.path));
    }
    final List<String> sidecars = listSidecarSubtitles(
      p.basenameWithoutExtension(videoPath),
      names,
    );
    return sidecars.isEmpty ? null : p.join(directory.path, sidecars.first);
  }

  /// [existing] 是不是由暂存件 [staged] 落成的 sidecar：内容相同，或它是对过轴的
  /// 那份（经对齐备份能反查到的原稿就是 [staged]）。续跑时上一轮已落盘的产物据此
  /// 认领，不被当成用户自己放的字幕。与 [_sidecarBytes] 同一判据：没装对齐器就只认
  /// 内容相同。
  Future<bool> _isSidecarOfStaged(File staged, File existing) async {
    if (await _filesHaveSameContent(staged, existing)) return true;
    if (subtitleAligner == null) return false;
    if (!await staged.exists() || !await existing.exists()) return false;
    final Uint8List? original = await findSubtitleAlignmentOriginal(
      await existing.readAsBytes(),
    );
    return original != null &&
        sha256.convert(original) == sha256.convert(await staged.readAsBytes());
  }

  static Future<bool> _filesHaveSameContent(File left, File right) async {
    if (!await left.exists() || !await right.exists()) return false;
    if (await left.length() != await right.length()) return false;
    return sha256.convert(await left.readAsBytes()) ==
        sha256.convert(await right.readAsBytes());
  }

  Future<void> _recordUnavailableSubtitle(
    VideoDownloadJobRow job,
    VideoDownloadJobFileRow file,
    String subtitleId,
    String error, {
    VideoDownloadJobSubtitleRow? existingSelection,
  }) async {
    final int now = _now().millisecondsSinceEpoch;
    if (existingSelection != null) {
      await database.updateVideoDownloadJobSubtitle(
        subtitleId,
        VideoDownloadJobSubtitlesCompanion(
          jobFileId: Value<int?>(file.id),
          status: const Value<String>(
            VideoDownloadJobSubtitleStatus.unavailable,
          ),
          error: Value<String?>(_safeError(error)),
          updatedAt: Value<int>(now),
        ),
      );
      return;
    }
    await database.upsertVideoDownloadJobSubtitle(
      VideoDownloadJobSubtitlesCompanion(
        subtitleId: Value<String>(subtitleId),
        jobId: Value<String>(job.jobId),
        jobFileId: Value<int?>(file.id),
        provider: const Value<String>('auto'),
        season: Value<int?>(file.season),
        episode: Value<int?>(file.episode),
        status: const Value<String>(VideoDownloadJobSubtitleStatus.unavailable),
        error: Value<String?>(_safeError(error)),
        createdAt: Value<int>(now),
        updatedAt: Value<int>(now),
      ),
    );
  }

  /// sidecar 的候选落点：原名，再 `<stem>.fushiN<ext>`（N = 1..99）。
  Iterable<String> _sidecarTargetCandidates(String initialTarget) sync* {
    yield initialTarget;
    final String extension = p.extension(initialTarget);
    final String stem = p.basenameWithoutExtension(initialTarget);
    for (int suffix = 1; suffix < 100; suffix++) {
      yield p.join(p.dirname(initialTarget), '$stem.fushi$suffix$extension');
    }
  }

  Future<String> _selectSidecarTarget({
    required List<int> bytes,
    required String initialTarget,
  }) async {
    final Digest incoming = sha256.convert(bytes);
    for (final String target in _sidecarTargetCandidates(initialTarget)) {
      final File existing = File(target);
      if (!await existing.exists()) return target;
      if (sha256.convert(await existing.readAsBytes()) == incoming) {
        return target;
      }
    }
    throw const VideoDownloadPipelineActionRequired(
      'No conflict-free subtitle target is available',
    );
  }

  /// 要装的 sidecar 字节。没装对齐器 = 下载原样。装了则先认领上一轮写下的那份：
  /// 内容等于原稿，或能经对齐备份反查到原稿——续跑的产物只取决于首跑落盘，而对齐
  /// 本身还取决于开关与这一轮抽轨成败；重新对齐一旦结果不同，按内容认领的哈希就
  /// 对不上，会在视频旁多写一份 `.fushiN`。
  Future<Uint8List> _sidecarBytes(
    Uint8List raw, {
    required String videoPath,
    required String initialTarget,
  }) async {
    final AutomaticSubtitleAligner? aligner = subtitleAligner;
    if (aligner == null) return raw;
    final Digest rawDigest = sha256.convert(raw);
    for (final String target in _sidecarTargetCandidates(initialTarget)) {
      final File existing = File(target);
      if (!await existing.exists()) break;
      final Uint8List content = await existing.readAsBytes();
      if (sha256.convert(content) == rawDigest) return raw;
      final Uint8List? original = await findSubtitleAlignmentOriginal(content);
      if (original != null && sha256.convert(original) == rawDigest) {
        return content;
      }
    }
    return aligner(raw, videoPath);
  }

  Future<String> _installSidecarAtTargetAtomically({
    required List<int> bytes,
    required String target,
    required String tempPath,
  }) async {
    final File existing = File(target);
    if (await existing.exists()) {
      if (sha256.convert(await existing.readAsBytes()) ==
          sha256.convert(bytes)) {
        return target;
      }
      throw const VideoDownloadPipelineActionRequired(
        'Subtitle target changed while installing; nothing was overwritten',
      );
    }
    final File temp = File(tempPath);
    if (await temp.exists()) await temp.delete();
    await temp.writeAsBytes(bytes, flush: true);
    if (await File(target).exists()) {
      await temp.delete();
      throw const VideoDownloadPipelineActionRequired(
        'Subtitle target changed while installing; nothing was overwritten',
      );
    }
    await temp.rename(target);
    return target;
  }

  Future<void> _importMedia(VideoDownloadJobRow job) async {
    _ensureLeaseHeld();
    final DiscoveryMediaKind? discoveryKind = discoveryKindOfOrganizationPolicy(
      job.organizationPolicy,
    );
    if (discoveryKind != null) {
      await _importDiscoveryMedia(job, discoveryKind);
      return;
    }
    final bool legacy = job.organizationPolicy == 'legacy';
    final MediaSourceRow? source = legacy ? null : await _managedSource(job);
    final List<VideoDownloadJobFileRow> allRows = await database
        .getVideoDownloadJobFiles(job.jobId);
    final List<VideoDownloadJobFileRow> files =
        allRows
            .where(
              (VideoDownloadJobFileRow row) =>
                  row.kind == 'video' && row.finalAbsolutePath != null,
            )
            .toList()
          ..sort(_compareJobFiles);
    // 整盘落位的原盘（BUG-4245）：按盘入库，不当散装视频逐文件建条目。
    final List<VideoDownloadJobDisc> discs = legacy
        ? const <VideoDownloadJobDisc>[]
        : videoDownloadJobDiscs(allRows);
    if (files.isEmpty && discs.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'No organized video files are available for import',
      );
    }
    final Map<int, String> bookUidByFileId = <int, String>{};
    int? collectionId;
    if (files.isEmpty) {
      // 只有原盘：没有散装视频要建条目、也没有任务合集。
    } else if (job.mediaKind == VideoMetadataMediaKind.tv.name) {
      // 同包并列作品（kg41f2PGdC）不进任务合集，见 [_importSiblingWorks]。
      final List<VideoDownloadJobFileRow> episodes = <VideoDownloadJobFileRow>[
        for (final VideoDownloadJobFileRow file in files)
          if (!isVideoDownloadSiblingWorkRow(job, file)) file,
      ];
      final List<PlaylistEntry> entries = episodes
          .map(
            (VideoDownloadJobFileRow file) => PlaylistEntry(
              title: _episodeTitle(job.title, file),
              path: rootRegistry.localPathOrEmpty(file.finalAbsolutePath!),
            ),
          )
          .toList();
      final SplitPlaylistImportResult result =
          await VideoLibraryIntake(database).admitSplitPlaylist(
            collectionName: videoDownloadCollectionName(
              title: job.title,
              year: job.year,
              legacy: legacy,
            ),
            entries: entries,
            sourceId: source?.id,
            reuseExistingPaths: true,
          );
      _ensureLeaseHeld();
      collectionId = result.collectionId;
      await _videoRepository.reorderDownloadedCollectionEpisodes(collectionId);
      _ensureLeaseHeld();
      for (int index = 0; index < episodes.length; index++) {
        bookUidByFileId[episodes[index].id] = result.episodeUids[index];
      }
      if (result.createdEpisodeUids.isNotEmpty) {
        await _videoRepository.recordVideoImportActivity(
          bookUid: result.createdEpisodeUids.first,
          title: job.title,
        );
        await _publishSubscriptionEpisodeUpdates(
          job: job,
          collectionId: collectionId,
          files: episodes,
          result: result,
        );
      }
      await _importSiblingWorks(<VideoDownloadJobFileRow>[
        for (final VideoDownloadJobFileRow file in files)
          if (isVideoDownloadSiblingWorkRow(job, file)) file,
      ], source);
    } else {
      // 多部电影一个种子（BUG-2007）：organize 已把够体量的并列正片保成
      // `kind: 'video'`，这里逐部入库。主片（与组织器抬正片同判据，见
      // [mainMovieDownloadFile]）沿用 job.title；并列正片的标题见
      // [_standaloneMovieTitles]。
      final VideoDownloadJobFileRow? movieMain = mainMovieDownloadFile(
        files,
        title: job.title,
      );
      final Map<int, String> siblingTitles = _standaloneMovieTitles(
        files,
        mainFileId: movieMain?.id,
        mainTitle: job.title,
      );
      // 身份（同路径复用 / 搬家 / 新建）由入库单一入口定；旧版（legacy）任务不认领
      // 已在库的无归属行。
      final List<VideoDownloadJobFileRow> admittedFiles = files.toList();
      final List<VideoAdmissionOutcome> outcomes =
          await VideoLibraryIntake(database).admitLocalFiles(
            <LocalVideoFileAdmission>[
              for (final VideoDownloadJobFileRow file in admittedFiles)
                LocalVideoFileAdmission(
                  path: rootRegistry.localPathOrEmpty(file.finalAbsolutePath!),
                  prepare: videoRowDraft(
                    VideoRowDraft(
                      title: file.id == movieMain?.id
                          ? job.title
                          : siblingTitles[file.id] ?? job.title,
                      fields: const VideoBooksCompanion(
                        embeddedSubtitleTrack: Value<int?>(0),
                      ),
                    ),
                  ),
                ),
            ],
            sourceId: source?.id,
            claim: legacy
                ? VideoSourceClaim.newRowsOnly
                : VideoSourceClaim.unownedRows,
            atomicity: VideoAdmissionAtomicity.allOrNothing,
          );
      _ensureLeaseHeld();
      String? firstCreatedUid;
      for (int i = 0; i < admittedFiles.length; i++) {
        final VideoAdmitted admitted = outcomes[i].admittedOrThrow;
        if (admitted.isNew) firstCreatedUid ??= admitted.bookUid;
        bookUidByFileId[admittedFiles[i].id] = admitted.bookUid;
      }
      if (firstCreatedUid != null) {
        await _videoRepository.recordVideoImportActivity(
          bookUid: firstCreatedUid,
          title: job.title,
        );
      }
    }
    final List<VideoDownloadJobSubtitleRow> subtitles = await database
        .getVideoDownloadJobSubtitles(job.jobId);
    for (final VideoDownloadJobSubtitleRow subtitle in subtitles) {
      final String? uid = subtitle.jobFileId == null
          ? null
          : bookUidByFileId[subtitle.jobFileId!];
      if (uid != null &&
          subtitle.status == VideoDownloadJobSubtitleStatus.placed &&
          subtitle.finalPath != null) {
        await _videoRepository.updateSubtitleSource(
          uid,
          StoredSubtitleSource.file(subtitle.finalPath!),
        );
      }
    }
    final _DiscImportOutcome discOutcome = await _importDiscs(discs, source);
    _ensureLeaseHeld();
    final int now = _now().millisecondsSinceEpoch;
    for (final int fileId in <int>{
      for (final VideoDownloadJobFileRow file in files) file.id,
      for (final VideoDownloadJobDisc disc in discs) ...disc.fileIds,
    }) {
      await database.updateVideoDownloadJobFile(
        fileId,
        VideoDownloadJobFilesCompanion(
          status: const Value<String>(VideoDownloadJobFileStatus.imported),
          updatedAt: Value<int>(now),
        ),
      );
    }
    if (discOutcome.failed.isNotEmpty) {
      // IFO 两份都坏的 DVD：盘已原样落位，但读不出标题、进不了库。显式报出来，
      // 不当成完成（其余盘与散装视频已入库，重放时幂等）。
      throw VideoDownloadPipelineActionRequired(
        'Downloaded DVD could not be read: ${discOutcome.failed.join('; ')}',
      );
    }
    if (collectionId != null) {
      await database.updateVideoDownloadJob(
        job.jobId,
        VideoDownloadJobsCompanion(
          collectionId: Value<int?>(collectionId),
          updatedAt: Value<int>(now),
        ),
      );
    }
    database.notifyVideoLibraryChanged();
    if (source != null) await _handOffReleaseAudio(source, allRows, job.jobId);
    // 已确认的 MAL/TMDB 身份直接刮削；无身份作品留给媒体库自动识别或人工确认。
    // 什么都没进库（只有 BD 镜像 / 读不出标题的半张盘：文件原样落位、不入库，
    // BUG-4245）时也没有可刮的作品，任务按「已落位、未入库」完成。
    if (legacy ||
        _confirmedMetadataLookup(job) == null ||
        (files.isEmpty && !discOutcome.anyImported)) {
      if (files.isEmpty && !discOutcome.anyImported) {
        engineLog.log(
          'VideoDownloadPipeline',
          'Job ${job.jobId}: disc payload placed but not imported '
              '(${discOutcome.unreadable.join(', ')})',
        );
      }
      await _releaseLeaseWith(
        () => database.completeVideoDownloadJob(
          jobId: job.jobId,
          workerId: workerId,
          completedAt: now,
        ),
      );
      return;
    }
    await _advance(job, VideoDownloadJobStage.scrape, nowAt: now);
  }

  /// 任务落位的原盘入库（BUG-4245）：与来源扫描器同一个 [DiscLibraryImporter]，
  /// 一张盘一个盘合集、一条入选标题一行（蓝光成员是 `.mpls`，DVD 是虚拟 title）。
  /// 下载就是入库的明确意图，用户删过同名合集也重建（`restoreDissolvedGroups`）。
  /// BD 镜像 / 读不出标题的盘不入库，记进 [_DiscImportOutcome.unreadable]。
  Future<_DiscImportOutcome> _importDiscs(
    List<VideoDownloadJobDisc> discs,
    MediaSourceRow? source,
  ) async {
    if (discs.isEmpty) return const _DiscImportOutcome();
    final DiscLibraryImporter importer = DiscLibraryImporter(database);
    final DiscLibraryImportReport bluray = await importer.importBlurayDiscs(
      <String>[
        for (final VideoDownloadJobDisc disc in discs)
          if (disc.isFolderBluray) disc.rootPath,
      ],
      sourceId: source?.id,
      restoreDissolvedGroups: true,
      onCollectionReady: hooks.discArtwork.valueOrNull,
    );
    _ensureLeaseHeld();
    final DiscLibraryImportReport dvd = await importer.importDvdDiscs(
      <String>[
        for (final VideoDownloadJobDisc disc in discs)
          if (!disc.isFolderBluray) disc.rootPath,
      ],
      sourceId: source?.id,
      restoreDissolvedGroups: true,
    );
    _ensureLeaseHeld();
    return _DiscImportOutcome(
      anyImported: bluray.discs.isNotEmpty || dvd.discs.isNotEmpty,
      failed: <String>[...bluray.failed, ...dvd.failed],
      unreadable: <String>[...bluray.unreadable, ...dvd.unreadable],
    );
  }

  /// 合集包里的并列作品（[isVideoDownloadSiblingWorkRow]，kg41f2PGdC）入库：
  /// 每个源目录单独建一个合集（合集名 = 目录名，与 BUG-2007 并列正片「不做有损
  /// 重命名」同口径），**不进**任务作品的合集，也不挂任务身份——它们的规范身份
  /// 留给媒体库的自动识别 / 人工确认，任务的刮削只认任务合集。行状态由调用方
  /// 与本作分集一起标 imported。
  Future<void> _importSiblingWorks(
    List<VideoDownloadJobFileRow> siblings,
    MediaSourceRow? source,
  ) async {
    if (siblings.isEmpty) return;
    final Map<String, List<VideoDownloadJobFileRow>> byDirectory =
        <String, List<VideoDownloadJobFileRow>>{};
    for (final VideoDownloadJobFileRow row in siblings) {
      (byDirectory[p.dirname(
                rootRegistry.localPathOrEmpty(row.finalAbsolutePath!),
              )] ??=
              <VideoDownloadJobFileRow>[])
          .add(row);
    }
    for (final MapEntry<String, List<VideoDownloadJobFileRow>> group
        in byDirectory.entries) {
      _ensureLeaseHeld();
      final List<VideoDownloadJobFileRow> rows = group.value.toList()
        ..sort(
          (VideoDownloadJobFileRow a, VideoDownloadJobFileRow b) => p
              .basename(rootRegistry.localPathOrEmpty(a.finalAbsolutePath!))
              .compareTo(
                p.basename(storedPathNamingText(b.finalAbsolutePath!)),
              ),
        );
      await VideoLibraryIntake(database).admitSplitPlaylist(
        collectionName: p.basename(group.key),
        entries: <PlaylistEntry>[
          for (final VideoDownloadJobFileRow row in rows)
            PlaylistEntry(
              title: p.basenameWithoutExtension(
                storedPathNamingText(row.finalAbsolutePath!),
              ),
              path: rootRegistry.localPathOrEmpty(row.finalAbsolutePath!),
            ),
        ],
        sourceId: source?.id,
        reuseExistingPaths: true,
      );
    }
  }

  /// 从持久化发现身份恢复 MAL/TMDB lookup（手动任务另认显式 AniDB），保留旧行
  /// 读取兼容。与库内补刮同一判据 [videoDownloadJobConfirmedLookup]。
  VideoMetadataLookup? _confirmedMetadataLookup(VideoDownloadJobRow job) =>
      videoDownloadJobConfirmedLookup(job);

  /// 把一条任务随发布的纯音频交给音乐库（[VideoDownloadPipelineHooks.releaseAudio]）。没有钩子 / 没有
  /// 纯音频时什么也不做；钩子抛错只记日志。
  Future<void> _handOffReleaseAudio(
    MediaSourceRow source,
    List<VideoDownloadJobFileRow> rows,
    String jobId,
  ) async {
    final Future<void> Function(MediaSourceRow, List<String>)? hook =
        hooks.releaseAudio.valueOrNull;
    if (hook == null) return;
    final List<String> audio = videoDownloadJobReleaseAudioPaths(
      sourceRoot: source.rootPath,
      files: rows,
    );
    if (audio.isEmpty) return;
    try {
      await hook(source, audio);
    } catch (error, stack) {
      engineLog.log(
        'VideoDownloadPipelineService.onReleaseAudioImported($jobId)',
        error,
        stack,
      );
    }
  }

  /// 已入库任务的发布音频补交一遍（启动时调一次）：钩子是后加的，之前入库的任务里的
  /// CD 从没交过；交接本身幂等（已被音乐来源覆盖的目录不再登记），重复调用无副作用。
  /// 只看非 legacy、受管来源还在、至少有一个文件已入库的任务。返回交出音频的任务数。
  Future<int> replayReleaseAudioHandOff() async {
    if (hooks.releaseAudio.valueOrNull == null) return 0;
    int handed = 0;
    for (final VideoDownloadJobRow job
        in await database.getVideoDownloadJobs()) {
      if (job.organizationPolicy == 'legacy') continue;
      if (discoveryKindOfOrganizationPolicy(job.organizationPolicy) != null ||
          downloadOnlyKindOfOrganizationPolicy(job.organizationPolicy) !=
              null) {
        continue;
      }
      final int? sourceId = job.targetSourceId;
      if (sourceId == null) continue;
      final MediaSourceRow? source = await database.getMediaSourceById(
        sourceId,
      );
      if (source == null ||
          source.mediaKind != SourceLibraryKind.video.dbValue) {
        continue;
      }
      final List<VideoDownloadJobFileRow> rows = await database
          .getVideoDownloadJobFiles(job.jobId);
      if (!rows.any(
        (VideoDownloadJobFileRow r) =>
            r.status == VideoDownloadJobFileStatus.imported,
      )) {
        continue;
      }
      if (videoDownloadJobReleaseAudioPaths(
        sourceRoot: source.rootPath,
        files: rows,
      ).isEmpty) {
        continue;
      }
      await _handOffReleaseAudio(source, rows, job.jobId);
      handed++;
    }
    return handed;
  }

  Future<void> _notifyDownloadOnlyCompleted(VideoDownloadJobRow job) async {
    final Future<void> Function(DiscoveryMediaKind, List<String>)? hook =
        hooks.downloadOnlyCompleted.valueOrNull;
    final DiscoveryMediaKind? kind = downloadOnlyKindOfOrganizationPolicy(
      job.organizationPolicy,
    );
    if (hook == null || kind == null) return;
    final List<VideoDownloadJobFileRow> rows = await database
        .getVideoDownloadJobFiles(job.jobId);
    final List<String> paths = <String>[
      for (final VideoDownloadJobFileRow row in rows)
        if (row.selected &&
            (rootRegistry
                    .tryResolveNullable(row.finalAbsolutePath)
                    ?.trim()
                    .isNotEmpty ??
                false))
          rootRegistry.localPathOrEmpty(row.finalAbsolutePath!),
    ];
    if (paths.isEmpty) return;
    try {
      await hook(kind, paths);
    } catch (error, stack) {
      engineLog.log(
        'VideoDownloadPipelineService.onDownloadOnlyCompleted(${job.jobId})',
        error,
        stack,
      );
    }
  }

  /// 手动「按域入库」任务的 import：整包绝对路径交给 [discoveryImporter]
  /// （分类 → 需要时解压 → 各域既有导入原语），成功即完成任务。
  Future<void> _importDiscoveryMedia(
    VideoDownloadJobRow job,
    DiscoveryMediaKind kind,
  ) async {
    final VideoDownloadDiscoveryImporter? importer = discoveryImporter;
    if (importer == null) {
      throw const VideoDownloadPipelineActionRequired(
        'Importing this content kind is not supported on this device',
      );
    }
    final List<VideoDownloadJobFileRow> rows = await database
        .getVideoDownloadJobFiles(job.jobId);
    final List<String> paths = <String>[
      for (final VideoDownloadJobFileRow row in rows)
        if (row.selected &&
            (rootRegistry
                    .tryResolveNullable(row.finalAbsolutePath)
                    ?.trim()
                    .isNotEmpty ??
                false))
          rootRegistry.localPathOrEmpty(row.finalAbsolutePath!),
    ];
    if (paths.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'No downloaded files are available for import',
      );
    }
    _ensureLeaseHeld();
    final DiscoveryImportOutcome outcome;
    try {
      outcome = await importer(kind, paths);
    } on DiscoveryImportBlockedException catch (error) {
      // 分类不出/解压失败是内容问题，不是可重试的环境问题。
      throw VideoDownloadPipelineActionRequired(error.toString());
    }
    _ensureLeaseHeld();
    fushiDebugPrint(
      '[manual-download] imported ${outcome.importedCount} item(s) '
      'as ${kind.name}${outcome.summary == null ? '' : ': ${outcome.summary}'}',
    );
    final int now = _now().millisecondsSinceEpoch;
    // importedCount == 0（库里已有同一本）也算完成：文件就位、库里可见，用户
    // 无事可做。真正的失败在上面以异常表达。
    for (final VideoDownloadJobFileRow row in rows) {
      if (!row.selected || row.finalAbsolutePath == null) continue;
      await database.updateVideoDownloadJobFile(
        row.id,
        VideoDownloadJobFilesCompanion(
          status: const Value<String>(VideoDownloadJobFileStatus.imported),
          updatedAt: Value<int>(now),
        ),
      );
    }
    await _releaseLeaseWith(
      () => database.completeVideoDownloadJob(
        jobId: job.jobId,
        workerId: workerId,
        completedAt: now,
      ),
    );
  }

  Future<void> _scrapeMedia(VideoDownloadJobRow job) async {
    _ensureLeaseHeld();
    final MediaSourceRow source = await _managedSource(job);
    final VideoMetadataLookup? lookup = _confirmedMetadataLookup(job);
    final VideoMetadataMediaKind? mediaKind = VideoMetadataMediaKind.values
        .asNameMap()[job.mediaKind];
    if (lookup == null || mediaKind == null) {
      // 防御分支：import 阶段的闸已保证只有带 MAL/TMDB 身份的任务进到这里。
      // 万一（旧行重试/竞态）没有身份，按同一判据正常完成而不是卡死。
      await _releaseLeaseWith(
        () => database.completeVideoDownloadJob(
          jobId: job.jobId,
          workerId: workerId,
          completedAt: _now().millisecondsSinceEpoch,
        ),
      );
      return;
    }
    // 「按文件夹」来源只整理不刮削（来源设置里就是这么说的，计划器对它恒空）：
    // 文件已就位、库里可见，任务按完成收口，而不是报一条看不懂的映射失败。
    if (source.videoGroupingMode == 'folder') {
      fushiDebugPrint(
        '[download-scrape] ${job.jobId}: managed source ${source.id} groups '
        'by folder, skipping metadata scrape',
      );
      await _releaseLeaseWith(
        () => database.completeVideoDownloadJob(
          jobId: job.jobId,
          workerId: workerId,
          completedAt: _now().millisecondsSinceEpoch,
        ),
      );
      return;
    }
    final List<VideoDownloadJobFileRow> rows = await database
        .getVideoDownloadJobFiles(job.jobId);
    final Set<String> importedPaths = rows
        .where((VideoDownloadJobFileRow row) => row.kind == 'video')
        .map((VideoDownloadJobFileRow row) => row.finalAbsolutePath)
        .whereType<StoredPath>()
        .map(rootRegistry.tryResolve)
        .whereType<String>()
        .map(normalizeVideoPath)
        .toSet();
    // 导入的文件物理上就在托管来源根目录里，库里的行必须归这个来源——扫描器
    // 抢先按别的（重叠的）来源建了行、或旧行挂在已删来源上时，计划器按
    // `source_id` 过滤会看不到它们，整条任务就落成「映射不回来源」。
    final List<String> unindexed = <String>[];
    // 整表只读一次建查表，不逐个文件 findByVideoPath（每次都整表读 + 逐行归一）。
    // 循环里只改 source_id，不增删行，查表全程有效。
    final VideoPathIndex pathIndex = await _videoRepository.videoPathIndex();
    for (final String importedPath in importedPaths) {
      final VideoBookRow? book = pathIndex.find(importedPath);
      if (book == null) {
        unindexed.add(importedPath);
        continue;
      }
      if (book.sourceId != source.id) {
        fushiDebugPrint(
          '[download-scrape] ${job.jobId}: ${book.bookUid} was indexed under '
          'source ${book.sourceId}, reassigning to managed source '
          '${source.id}',
        );
        await database.assignVideoBookSource(book.bookUid, source.id);
      }
    }
    // 原盘（BUG-4245）的库行是盘上的标题（`.mpls` / DVD title），按盘根认回，
    // 同样必须归托管来源。
    final List<VideoDownloadJobDisc> discs = videoDownloadJobDiscs(rows);
    if (discs.isNotEmpty) {
      final Set<String> discRoots = <String>{
        for (final VideoDownloadJobDisc disc in discs)
          normalizeVideoPath(disc.rootPath),
      };
      for (final VideoBookRow book in await database.allVideoBooks()) {
        final String? root = discRootForMemberPath(
          rootRegistry.localPathOrEmpty(book.videoPath),
        );
        if (root == null || !discRoots.contains(normalizeVideoPath(root))) {
          continue;
        }
        if (book.sourceId != source.id) {
          await database.assignVideoBookSource(book.bookUid, source.id);
        }
      }
    }
    _ensureLeaseHeld();
    if (unindexed.isNotEmpty) {
      throw VideoDownloadPipelineActionRequired(
        'Imported media is missing from the video library: '
        '${unindexed.join(', ')}',
      );
    }
    final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
      database,
    ).plan(source);
    _ensureLeaseHeld();
    final List<VideoSourceScrapeWork> pathMatches = downloadJobPathMatches(
      rows,
      works,
    );
    // 与库内补刮 / 整源刮削同一个「任务 → 作品」判据（download_confirmed_identity）：
    // 散装视频的那一部 + 每张非特典原盘的盘作品（BUG-4245，多卷盘每卷一部）。
    final List<VideoSourceScrapeWork> targets = downloadJobWorks(
      job,
      rows,
      works,
    );
    final bool looseUnmapped =
        importedPaths.isNotEmpty && downloadJobWork(job, rows, works) == null;
    if (targets.isEmpty || looseUnmapped) {
      // 把「为什么」说出来：是计划器压根没看到这些文件（附件分类 / 归属），还是
      // 看到了却分在多个作品里且没有一个是本任务的合集。
      final String detail = pathMatches.isEmpty
          ? 'none of ${importedPaths.length} imported file(s) belong to a '
                'scrapable work of source ${source.id} '
                '(${works.length} work(s) planned)'
          : '${importedPaths.length} imported file(s) spread over '
                '${pathMatches.length} works '
                '(${pathMatches.map((VideoSourceScrapeWork value) => value.stableKey).join(', ')}), '
                'none is collection ${job.collectionId}';
      throw VideoDownloadPipelineActionRequired(
        'Imported media could not be mapped exactly back to its managed '
        'source: ${discs.isNotEmpty && importedPaths.isEmpty ? 'none of ${discs.length} downloaded disc(s) became a scrapable work of source ${source.id} (${works.length} work(s) planned)' : detail}',
      );
    }
    for (final VideoSourceScrapeWork work in targets) {
      final report = await scrapeCoordinator.scrapeImportedWork(
        work,
        lookup: lookup,
      );
      _ensureLeaseHeld();
      database.notifyVideoLibraryChanged();
      if (report.failedOnlyBecauseProviderUnavailable) {
        // 资料源临时连不上（Jikan 504 之类）：文件已在库，身份已确认，过一会儿原样
        // 再刮就行——走任务的退避重试，不停在「需要处理」。
        throw VideoDownloadScrapeProviderUnavailable(
          report.errors.first.message,
        );
      }
      if (report.cancelled ||
          report.failedWorks > 0 ||
          report.pendingConfirmations > 0 ||
          report.succeededWorks == 0) {
        final String message = report.errors.isNotEmpty
            ? report.errors.first.message
            : report.warnings.isNotEmpty
            ? report.warnings.first.message
            : 'Exact metadata scrape did not complete';
        throw VideoDownloadPipelineActionRequired(message);
      }
    }
    await _releaseLeaseWith(
      () => database.completeVideoDownloadJob(
        jobId: job.jobId,
        workerId: workerId,
        completedAt: _now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<void> _advance(
    VideoDownloadJobRow job,
    String stage, {
    int? nowAt,
    String? backendTaskId,
    String? torrentHash,
    String? observedSavePath,
    String? targetRelativeRoot,
    bool resetAttempts = true,
  }) => _releaseLeaseWith(
    () => database.advanceVideoDownloadJobStage(
      jobId: job.jobId,
      workerId: workerId,
      stage: stage,
      nowAt: nowAt ?? _now().millisecondsSinceEpoch,
      progress: 0,
      backendTaskId: backendTaskId,
      torrentHash: torrentHash,
      observedSavePath: rootRegistry.toStoredNullable(observedSavePath),
      targetRelativeRoot: targetRelativeRoot,
      resetAttempts: resetAttempts,
    ),
  );

  Future<void> _markNeedsAttention(
    VideoDownloadJobRow job,
    String error, {
    int? nowAt,
  }) => _releaseLeaseWith(
    () => database.markVideoDownloadJobNeedsAttention(
      jobId: job.jobId,
      workerId: workerId,
      error: error,
      nowAt: nowAt ?? _now().millisecondsSinceEpoch,
    ),
  );

  Future<void> _releaseLeaseWith(Future<bool> Function() transition) async {
    final VideoDownloadLeaseGuard? lease = _activeLease;
    if (lease == null) throw const VideoDownloadLeaseLost();
    lease.ensureHeld();
    final bool changed = await transition();
    if (!changed) {
      lease.markLost();
      throw const VideoDownloadLeaseLost();
    }
    lease.markReleased();
  }

  void _ensureLeaseHeld() {
    final VideoDownloadLeaseGuard? lease = _activeLease;
    if (lease == null) throw const VideoDownloadLeaseLost();
    lease.ensureHeld();
  }

  Future<MediaSourceRow> _managedSource(VideoDownloadJobRow job) async {
    final int? sourceId = job.targetSourceId;
    if (sourceId == null) {
      throw const VideoDownloadPipelineActionRequired(
        'The managed video source no longer exists',
      );
    }
    final MediaSourceRow? source = await database.getMediaSourceById(sourceId);
    _validateManagedSource(source);
    return source!;
  }

  List<VideoDownloadPathMapping> _effectivePathMappings(
    VideoDownloadBackendBinding binding, {
    String? observedSavePath,
    String? sourceRoot,
  }) =>
      // No explicit map means "same machine" only. Using the filesystem anchor
      // (drive root or `/`) lets a local backend move from a download directory
      // into a sibling managed source; anchoring at the source itself would
      // incorrectly reject the observed download path.
      effectiveVideoDownloadPathMappings(
        binding.pathMappings,
        sameMachineAnchors: <String?>[observedSavePath, sourceRoot],
      );

  Future<({VideoDownloadPathMapping mapping, String localPath})>
  _validateObservedSavePath(
    VideoDownloadJobRow job,
    List<VideoDownloadPathMapping> mappings,
  ) async {
    final String? observed = rootRegistry
        .tryResolveNullable(job.observedSavePath)
        ?.trim();
    if (observed == null || observed.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The download backend did not report its save path',
      );
    }
    final VideoDownloadPathMapping? mapping = _mappingForRemotePath(
      mappings,
      observed,
    );
    if (mapping == null) {
      throw const VideoDownloadPipelineActionRequired(
        'The backend save path cannot be mapped to this device',
      );
    }
    final String? localPath = mapping.remoteToLocal(observed);
    if (localPath == null || !await Directory(localPath).exists()) {
      throw const VideoDownloadPipelineActionRequired(
        'The mapped backend save path is not accessible on this device',
      );
    }
    return (mapping: mapping, localPath: p.normalize(p.absolute(localPath)));
  }

  /// 记下任务在后端坐标里的当前保存位置（[remoteSavePath]）。
  Future<void> _recordObservedSavePath(
    VideoDownloadJobRow job,
    String remoteSavePath,
  ) async {
    if (remoteSavePath.trim().isEmpty ||
        rootRegistry.tryResolveNullable(job.observedSavePath)?.trim() ==
            remoteSavePath.trim()) {
      return;
    }
    _ensureLeaseHeld();
    await database.updateVideoDownloadJob(
      job.jobId,
      VideoDownloadJobsCompanion(
        observedSavePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(remoteSavePath),
        ),
        updatedAt: Value<int>(_now().millisecondsSinceEpoch),
      ),
    );
  }

  static VideoDownloadPathMapping? _mappingForRemotePath(
    Iterable<VideoDownloadPathMapping> mappings,
    String remotePath,
  ) => videoDownloadMappingForRemotePath(mappings, remotePath);

  static VideoDownloadPathMapping? _mappingForLocalPath(
    Iterable<VideoDownloadPathMapping> mappings,
    String localPath,
  ) => videoDownloadMappingForLocalPath(mappings, localPath);

  static String? _resolveBackendFileLocalPath({
    required String remoteSavePath,
    required String relativePath,
    required VideoDownloadPathMapping mapping,
    required String localSaveRoot,
  }) {
    final List<String>? segments = safeManagedRelativeSegments(relativePath);
    if (segments == null) return null;
    final String remote = <String>[
      remoteSavePath.replaceAll('\\', '/').replaceFirst(RegExp(r'/+$'), ''),
      ...segments,
    ].join('/');
    final String? local = mapping.remoteToLocal(remote);
    if (local == null) return null;
    final String normalizedRoot = p.normalize(p.absolute(localSaveRoot));
    final String normalizedLocal = p.normalize(p.absolute(local));
    if (normalizedLocal != normalizedRoot &&
        !p.isWithin(normalizedRoot, normalizedLocal)) {
      return null;
    }
    return normalizedLocal;
  }

  static bool _isVideoFile(String path) =>
      kVideoExtensions.contains(p.extension(path).toLowerCase());

  static void _validateManagedSource(MediaSourceRow? source) {
    if (source == null ||
        source.mediaKind != SourceLibraryKind.video.dbValue ||
        source.transport != 'local') {
      throw const VideoDownloadPipelineActionRequired(
        'A local managed video source is required',
      );
    }
    final Directory root = Directory(source.rootPath);
    if (!root.existsSync()) {
      throw const VideoDownloadPipelineActionRequired(
        'The managed video source path is not accessible on this device',
      );
    }
  }

  VideoMediaReference _mediaReference(VideoDownloadJobRow job) =>
      videoDownloadJobMediaReference(job);

  Future<VideoDownloadJobFileRow?> _jobFileByIndex(
    String jobId,
    int index,
  ) async {
    for (final VideoDownloadJobFileRow row
        in await database.getVideoDownloadJobFiles(jobId)) {
      if (row.backendFileIndex == index) return row;
    }
    return null;
  }

  /// 并列正片的入库标题（BUG-2007）：优先文件名解析出的标题（剥字幕组/分辨率
  /// 噪音）；解析为空、与主片标题相同或与其他并列正片撞名时退回整理后文件名。
  /// 有损解析（前編/後編 会归约成同名）只用来选展示标题，绝不承担唯一性——
  /// 唯一性由 bookUid 与磁盘路径保证。
  static Map<int, String> _standaloneMovieTitles(
    List<VideoDownloadJobFileRow> files, {
    required int? mainFileId,
    required String mainTitle,
  }) {
    final Map<int, String> raw = <int, String>{};
    final Map<int, String> parsed = <int, String>{};
    final Map<String, int> hits = <String, int>{};
    for (final VideoDownloadJobFileRow file in files) {
      if (file.id == mainFileId || file.finalAbsolutePath == null) continue;
      final String stem = p.basenameWithoutExtension(
        storedPathNamingText(file.finalAbsolutePath!),
      );
      final String series = parseVideoFilename(stem).series.trim();
      raw[file.id] = stem;
      parsed[file.id] = series;
      hits[series] = (hits[series] ?? 0) + 1;
    }
    return <int, String>{
      for (final int id in raw.keys)
        id:
            parsed[id]!.isEmpty ||
                parsed[id] == mainTitle ||
                hits[parsed[id]]! > 1
            ? raw[id]!
            : parsed[id]!,
    };
  }

  static int _compareJobFiles(
    VideoDownloadJobFileRow a,
    VideoDownloadJobFileRow b,
  ) {
    final int bySeason = (a.season ?? 0).compareTo(b.season ?? 0);
    if (bySeason != 0) return bySeason;
    final int byEpisode = (a.episode ?? 0).compareTo(b.episode ?? 0);
    if (byEpisode != 0) return byEpisode;
    return a.id.compareTo(b.id);
  }

  /// 订阅下载入库后投递「番剧更新」提醒（v101）。
  ///
  /// 三个刻意的判据：
  /// * 挂在 **`createdEpisodeUids`** 上而不是「下载完成」——那份判据由
  ///   `admitSplitPlaylist` 在事务内按归一路径算出，调用方自己重扫会把崩溃重放
  ///   误判成新增（BUG-1417 的形状）；
  /// * 只提醒**订阅**拉起来的任务，手动下载不提醒（用户自己刚点的）；
  /// * 挂在**入库之后**，所以提醒出现时那一集已经能点开就播。
  ///
  /// 提醒带三样东西：该集抽帧（[_episodeNotificationImage]，顺手就是这集的书架
  /// 封面）、资源发布时刻（订阅条目 `publishedAt`）、发布信息（字幕组 / 分辨率，
  /// 从资源标题里认）。通知按作品分组（`notificationGroup`）：一部番一格。
  Future<void> _publishSubscriptionEpisodeUpdates({
    required VideoDownloadJobRow job,
    required int collectionId,
    required List<VideoDownloadJobFileRow> files,
    required SplitPlaylistImportResult result,
  }) async {
    final UpdateFeedPublisher? feed = hooks.updateFeed.valueOrNull;
    if (feed == null) return;
    final VideoDownloadSubscriptionItemRow? item = await database
        .videoDownloadSubscriptionItemForJob(job.jobId);
    if (item == null) return;
    final String? release = subscriptionReleaseLabel(job.resourceTitle);
    final List<UpdateFeedDraft> drafts = <UpdateFeedDraft>[];
    for (final String uid in result.createdEpisodeUids) {
      final int index = result.episodeUids.indexOf(uid);
      final VideoDownloadJobFileRow? file = index >= 0 && index < files.length
          ? files[index]
          : null;
      final String? imagePath = await _episodeNotificationImage(
        bookUid: uid,
        videoPath: rootRegistry.tryResolveNullable(file?.finalAbsolutePath),
        collectionId: collectionId,
      );
      final String subtitle = <String>[
        if (file != null) _episodeLabel(file),
        if (release != null) release,
      ].join(' · ');
      drafts.add(
        UpdateFeedDraft(
          kind: UpdateFeedKind.videoEpisode,
          targetKey: videoEpisodeTargetKey(
            collectionId: collectionId,
            episodeKey: uid,
          ),
          title: job.title,
          subtitle: subtitle.isEmpty ? null : subtitle,
          detailJson: jsonEncode(<String, Object?>{
            'collectionId': collectionId,
            'bookUid': uid,
            if (imagePath != null) 'imagePath': imagePath,
            if (item.publishedAt != null) 'publishedAt': item.publishedAt,
          }),
          imagePath: imagePath,
          publishedAt: item.publishedAt,
          notificationGroup: 'collection:$collectionId',
        ),
      );
    }
    await feed.publishBatch(UpdateFeedKind.videoEpisode, drafts);
  }

  /// 新集提醒的配图：该集抽帧，并把它落成这集的书架封面（来源账本记
  /// autoFrame，与库内导入 / 书架回填同一套准入）；抽不到（无 ffmpeg、空洞文件）
  /// 退作品封面；都没有就纯文字。**best-effort**：任何失败只记日志，不能让
  /// 「已入库、已能播」的事实因为一张图发不出提醒。
  Future<String?> _episodeNotificationImage({
    required String bookUid,
    required String? videoPath,
    required int collectionId,
  }) async {
    String? frame;
    // 与库内导入 / host 回填同一套门：维护动作（刮削清理）持锁期间不写封面，
    // 这轮就退作品海报。
    final VideoScrapeOperationLease? lease = videoPath == null
        ? null
        : VideoScrapeOperationGate.tryEnterOperation();
    if (lease != null) {
      try {
        frame = await VideoCoverMutationGate.runExclusive(() async {
          final CoverMetaStore store = CoverMetaStore(
            videoCoversDirectory ?? await VideoStorage.coversDir(),
          );
          if (!await store.allowsAutoFrameWrite(bookUid)) {
            return rootRegistry.tryResolveNullable(
              (await database.getVideoBookByBookUid(bookUid))?.coverPath,
            );
          }
          final String? cover = await _coverExtractor(
            videoPath: videoPath!,
            bookUid: bookUid,
          );
          if (cover == null || cover.isEmpty) return null;
          await database.updateVideoBookCover(
            bookUid,
            rootRegistry.toStored(cover),
          );
          if (!await store.markAutoFrameAfterWrite(bookUid)) {
            engineLog.log(
              'videoDownload.episodeCover.provenanceConflict',
              StateError('封面来源在自动抽帧期间发生变化: $bookUid'),
              StackTrace.current,
            );
          }
          return cover;
        });
      } catch (error, stack) {
        engineLog.log('videoDownload.episodeCover', error, stack);
      } finally {
        lease.release();
      }
    }
    if (frame != null && frame.isNotEmpty) return frame;
    final MediaCollectionRow? collection = await database
        .getMediaCollectionById(collectionId);
    final String? poster = rootRegistry.tryResolveNullable(
      collection?.coverPath,
    );
    return poster == null || poster.isEmpty ? null : poster;
  }

  /// 从资源标题里认发布信息：`[SubsPlease] Show - 02 (1080p) [ABCD].mkv` →
  /// `1080p · SubsPlease`。认不出任何一样返回 null——不硬凑。分辨率取第一个
  /// `NNNNp` / `4K`；字幕组取开头第一个方括号（惯例位置），纯 hash 串不算。
  static String? subscriptionReleaseLabel(String? resourceTitle) {
    if (resourceTitle == null) return null;
    final RegExpMatch? resolution = RegExp(
      r'\b(\d{3,4}p|4K)\b',
      caseSensitive: false,
    ).firstMatch(resourceTitle);
    final RegExpMatch? group = RegExp(
      r'^\s*\[([^\]]{1,40})\]',
    ).firstMatch(resourceTitle);
    final String? groupName = group?.group(1)?.trim();
    final String? resolutionLabel = resolution?.group(1);
    // 首方括号是 hash 串（`[A1B2C3D4]`）或就是分辨率本身（`[1080p][Group]`）都
    // 不算字幕组——后者会把「1080p · 1080p」写进副标题。
    final bool groupIsNoise =
        groupName == null ||
        groupName.isEmpty ||
        RegExp(r'^[0-9A-Fa-f]{6,}$').hasMatch(groupName) ||
        groupName.toLowerCase() == resolutionLabel?.toLowerCase();
    final List<String> parts = <String>[
      if (resolutionLabel != null) resolutionLabel,
      if (!groupIsNoise) groupName,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  static String _episodeTitle(String title, VideoDownloadJobFileRow file) =>
      '$title - ${_episodeLabel(file)}';

  /// 不带作品名的集标签（`S01E03`）。更新提醒的副标题用它——那里作品名已经在
  /// 主标题上了，再拼一遍只会把通知栏的一行挤没。
  static String _episodeLabel(VideoDownloadJobFileRow file) =>
      videoEpisodeToken(file.season ?? 1, file.episode ?? 0);

  static String _safeSubtitleExtension(String fileName) {
    final String extension = p.extension(fileName).toLowerCase();
    return const <String>{
          '.srt',
          '.ass',
          '.ssa',
          '.vtt',
          '.sub',
        }.contains(extension)
        ? extension
        : '.srt';
  }

  static String _safeError(String value) {
    final String redacted = redactCredentialsInText(
      value,
    ).replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    if (redacted.length <= 600) return redacted;
    return '${redacted.substring(0, 600)}…';
  }
}

extension on VideoMediaReference {
  VideoMediaReference copyWithEpisode({int? season, int? episode}) =>
      VideoMediaReference(
        providerId: providerId,
        mediaId: mediaId,
        mediaKind: mediaKind,
        discoveryCategory: discoveryCategory,
        title: title,
        originalTitle: originalTitle,
        aliases: aliases,
        year: year,
        season: season ?? this.season,
        episode: episode ?? this.episode,
        anidbId: anidbId,
        tmdbId: tmdbId,
        imdbId: imdbId,
        tvdbId: tvdbId,
        anilistId: anilistId,
        bangumiId: bangumiId,
        externalIds: externalIds,
      );
}

/// 一批动作内「这颗种子还在不在这个后端」的查询表（HBK-AUDIT-025）。
///
/// 每个后端绑定在一批里只经快照总线列一次，之后按 info hash 查集合；不跨
/// 批复用——批外的状态随时在变，缓存只活一次批量调用。只答「在不在」：批内
/// 的暂停 / 恢复不增删种子，所以集合在整批里一直成立。枚举失败时这一后端的
/// 每条都以同一个错误失败（与 [VideoDownloadPipelineService.loadTaskSnapshots]
/// 按后端分组降级同口径），不会对同一个坏后端重试 N 次。
final class _BackendTorrentLookup {
  _BackendTorrentLookup(this._hub);

  final TorrentObservationHub _hub;

  /// 绑定键 → 该绑定在本批里的 hash 集合（经快照总线列一次）。
  final Map<String, Future<Set<String>>> _hashes =
      <String, Future<Set<String>>>{};

  Future<bool> contains(
    String bindingKey,
    TorrentBackend backend,
    String torrentId,
  ) async {
    final String id = torrentId.trim().toLowerCase();
    if (id.isEmpty) return false;
    final Set<String> hashes = await _hashes.putIfAbsent(
      bindingKey,
      () async => (await _hub.read(
        bindingKey,
        () async => backend,
      )).byHash.keys.toSet(),
    );
    return hashes.contains(id);
  }
}
