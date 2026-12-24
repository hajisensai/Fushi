import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/entity_write_gate.dart';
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
    show discMemberBackingFilePath, discRootForMemberPath, isDiscStreamFilePath;
import 'package:fushi_engine/media/video/disc/disc_library_import.dart';
import 'package:fushi_engine/media/video/download/download_confirmed_identity.dart';
import 'package:fushi_engine/media/video/download/video_download_disc_payload.dart'
    show expandDownloadSelectionToWholeDiscs;
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/download/video_download_organization.dart';
import 'package:fushi_engine/media/video/download/video_download_organizer.dart';
import 'package:fushi_engine/media/video/download/video_media_reference_codec.dart';
import 'package:fushi_engine/media/video/download/video_download_path_mapping.dart';
import 'package:fushi_engine/media/video/download/video_download_subtitle_language.dart';
import 'package:fushi_engine/media/video/download/release_payload.dart';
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
import 'package:fushi_engine/media/video/video_content_fingerprint.dart'
    show recheckVideoContentFingerprints;
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart';
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_engine/media/video/video_library_naming.dart'
    show videoEpisodeToken;
import 'package:fushi_engine/media/video/video_sidecar.dart'
    show listSidecarSubtitles;
import 'package:fushi_engine/updates/notice_sync_identity.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:fushi_engine/updates/update_feed_port.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/host_slot.dart';

part 'video_download_pipeline/stages.part.dart';
part 'video_download_pipeline/stage_enqueue.part.dart';
part 'video_download_pipeline/stage_download.part.dart';
part 'video_download_pipeline/form_stages.part.dart';
part 'video_download_pipeline/library_video_stages.part.dart';
part 'video_download_pipeline/legacy_video_stages.part.dart';
part 'video_download_pipeline/discovery_pack_stages.part.dart';
part 'video_download_pipeline/organized_video_import.part.dart';

enum VideoDownloadSubtitlePolicy { none, bestEffort, required }

/// 自动选字幕时最多真下几条候选来做时长校验（BUG-1697）。
///
/// 候选可能有几十条（多语言 × 多压制组），全下一遍既慢又是对来源站的滥用。
/// 试完前 N 条还没有通过的，说明这个片子的自动匹配本来就不该硬猜，交给用户手选。
const int kSubtitleVerifyMaxCandidates = 4;

class _VerifiedSubtitleBytes {
  const _VerifiedSubtitleBytes({
    required this.candidate,
    required this.download,
  });

  final VideoSubtitleCandidate candidate;
  final VideoSubtitleDownload download;
}

/// 后端确证没有这颗种子（[TorrentPresence.absent]）：任务回 enqueue，在同一个已校验
/// 身份的后端上按 info hash 重新投递（耗重试预算）。
const String videoDownloadMissingBackendTaskError =
    'torrent is not visible in the original backend';

/// 下载后端此刻答不上来（[TorrentBackendUnreachable]：重启中、断连、对端报错）。任务
/// 原地等后端回来再按 info hash 对账，不计重试次数、不进终态——「答不上来」不是任务
/// 的失败（BUG-6359）。
const String videoDownloadBackendUnreachableError =
    'The download backend is unreachable; waiting for it to come back';

/// 后端列表里没有这颗、又不能确证它不在（[TorrentPresence.unconfirmed]：旧 host 只露出
/// 它认得的租约）：同样原地等，不重投、不计重试次数。
const String videoDownloadTorrentUnconfirmedError =
    'The download backend does not list this torrent but cannot confirm it is '
    'gone; waiting for it to reappear';

/// 引擎里有这颗，但它属于别的已配对设备的租约或 host 自己（[TorrentPresence.heldElsewhere]）：
/// 本机不能经后端操作它，交给人处理。
const String videoDownloadTorrentHeldElsewhereError =
    'The torrent is held by another device or by the download host itself';

/// 边下边播提前入库过的任务，后端种子没了：不自动 / 不随重试、继续重新投递。重投会
/// 落回暂存目录、用种子原文件名，和已改名进来源、已入库的那份拆开，下完也认领不上。
const String videoDownloadEarlyImportedTorrentLostError =
    'The torrent left its download backend after the task was imported early; '
    'its files are already in the library, so it is not re-added. Delete the '
    'task (keeping its files) and download it again to finish it';

class VideoDownloadEnqueueRequest {
  const VideoDownloadEnqueueRequest({
    required this.media,
    required this.resource,
    required this.backendTarget,
    required this.targetSourceId,
    this.subtitlePolicy = VideoDownloadSubtitlePolicy.bestEffort,
    this.subtitlePin,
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

  /// 用户手选的字幕条目钉选（v185 `subtitle_pin_json`）：字幕阶段只在这个条目里按包内
  /// 真实文件名对位。null = 全局字幕语言 + 作品身份自动匹配。[subtitlePolicy] 为
  /// none 时不起作用。
  final VideoDownloadSubtitlePin? subtitlePin;
  final int priority;
  final int maxAttempts;
  final String? coverUrl;
}

/// 手动添加任务的 `resourceProvider` 值：这类任务没有发现身份，payload 来自
/// 用户粘贴的磁力（`magnetUri` 列）或落盘的 .torrent 元数据文件。
const String kManualVideoDownloadResourceProvider = 'manual';

/// 目标来源失效时这条任务还能不能改绑到别的来源（BUG-2755）：受管任务、未完成、
/// 文件还没最终落进来源（[VideoDownloadJobPlacement.targetSourceRebindable]，
/// 边下边播提前入库过的不算）。
bool videoDownloadJobTargetSourceRebindable(VideoDownloadJobRow job) =>
    job.organization.usesManagedSource &&
    job.lifecycle != VideoDownloadJobLifecycle.completed &&
    job.targetSourceRebindable;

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
    job.organization.landsInVideoLibrary;

/// 边下边播在一条任务行上的状态（[videoDownloadJobEarlyImport] 的结论）。
enum VideoDownloadEarlyImportStatus {
  /// 没有这条路，或已过了下载途中（旧计划 / 按域入库 / 已完成 / 已进整理之后）。
  none,

  /// 文件还没挪进受管来源：可以发起边下边播。
  available,

  /// 文件已挪进受管来源（`imported_early_at` 已写），但库里没有这个任务的条目
  /// （入库失败，或落位后入库前进程退出）：只能说「已放进视频来源」，不能说已入库。
  placedNotAdmitted,

  /// 文件已在来源里，库里也有这个任务的条目：已入库，可边下边播。
  admitted,
}

/// 边下边播在一条任务行上的显示与可用性——**唯一判据**，下载页的状态行、入口按钮与
/// 管线的请求校验都只问这一处（拍板台 `design-b3-n1-play-while-dl`，见
/// [VideoDownloadPipelineService.importWhileDownloading]）。
///
/// `imported_early_at` 只表示「文件已挪进受管视频来源」，不表示入过库，所以「已入库」
/// 要看库里是否真有条目：[admitted] 由 [videoDownloadJobHasLibraryEntries] 给出，
/// 只在标记已写时才被参考。
///
/// 可发起（`canRequest`）：
/// - 受管视频：提前整理要改名进受管来源、按季集入库；旧计划 / 按域入库 / 仅下载的
///   任务没有这条路；
/// - 正在下载（active + `download` 阶段）、有后端任务 id：整理是引擎侧改名 + 挪位置；
/// - 库里还没条目：没落位的走完整提前整理；已落位没入库的走认领分支重放入库（同路径
///   复用，幂等），让「入库失败」不必等下完。
({VideoDownloadEarlyImportStatus status, bool canRequest})
videoDownloadJobEarlyImport(VideoDownloadJobRow job, {required bool admitted}) {
  final bool requestable =
      job.organization is LibraryVideoOrganization &&
      job.lifecycle == VideoDownloadJobLifecycle.active &&
      job.stage == VideoDownloadJobStage.download &&
      (job.backendTaskId ?? job.torrentHash ?? '').trim().isNotEmpty;
  if (job.importedEarlyAt == null) {
    return (
      status: requestable
          ? VideoDownloadEarlyImportStatus.available
          : VideoDownloadEarlyImportStatus.none,
      canRequest: requestable,
    );
  }
  if (job.lifecycle == VideoDownloadJobLifecycle.completed ||
      job.stage != VideoDownloadJobStage.download) {
    return (status: VideoDownloadEarlyImportStatus.none, canRequest: false);
  }
  return admitted
      ? (status: VideoDownloadEarlyImportStatus.admitted, canRequest: false)
      : (
          status: VideoDownloadEarlyImportStatus.placedNotAdmitted,
          canRequest: requestable,
        );
}

/// 库里是不是真有 [job] 这条任务入过的条目：任务里已落位的视频文件（`kind: 'video'`
/// 且有最终路径）至少有一个，在视频表里有同一路径的行。散装剧集的每一集、电影都是
/// `video_books` 里的一行，所以不依赖任务合集 id。
///
/// 与入库判重同一口径：落位路径按本机路径换成库内形态（`rootRegistry.toStored`，根下的
/// 路径与根外路径都只有一种写法，BUG-5878），走 `video_books(video_path)` 索引等值查。
Future<bool> videoDownloadJobHasLibraryEntries(
  FushiDatabase database,
  VideoDownloadJobRow job,
) async {
  final Set<StoredPath> stored = <StoredPath>{};
  for (final VideoDownloadJobFileRow row
      in await database.getVideoDownloadJobFiles(job.jobId)) {
    if (row.kind != 'video' || row.finalAbsolutePath == null) continue;
    final String path = rootRegistry.localPathOrEmpty(row.finalAbsolutePath!);
    if (path.isEmpty) continue;
    stored.add(rootRegistry.toStored(path));
  }
  if (stored.isEmpty) return false;
  return (await database.videoBooksAtStoredPaths(stored)).isNotEmpty;
}

/// [videoDownloadJobEarlyImport] 加上读库：标记没写时不查库。下载页、管线与操作目录
/// 取一条任务的状态都走这个。
Future<({VideoDownloadEarlyImportStatus status, bool canRequest})>
videoDownloadJobEarlyImportOf(
  FushiDatabase database,
  VideoDownloadJobRow job,
) async => videoDownloadJobEarlyImport(
  job,
  admitted:
      job.importedEarlyAt != null &&
      await videoDownloadJobHasLibraryEntries(database, job),
);

/// [VideoDownloadPipelineService.importWhileDownloading] 的结局。
enum VideoDownloadEarlyImport {
  /// 已提前整理并入库：库里能看到条目，没下到的集显示缺失，下完自然可播。
  imported,

  /// 请求轮到之前种子已经下完：不再提前入库，正常的整理 → 字幕 → 入库接手。
  downloadFinished,
}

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

/// 删任务时下载后端里那颗种子的去向（[deletePersistedVideoDownloadJob] 的必填参数）。
///
/// 每个删除入口都必须说清它对后端做了什么：摘掉了（或确证已不在）是 [removed]；
/// 没摘掉——后端离线 / 原后端已不是这台 / 不支持摘除 / 摘除被拒、又不能确证它已
/// 不在 / 根本没有管线可问——是 [retained]。任务行照删（离线后端不能让任务删不掉），
/// 但 retained 会随 [VideoDownloadJobDeleteIncomplete] 报给调用方：任务行一旦删了，
/// 留在后端的种子就再没有任何记录指向它，静默成功等于制造一个永远做种、永远占盘的
/// 孤儿（BUG-6360：fushi_host 删 7 个已完成任务，种子全留在 host 引擎里）。
final class VideoDownloadBackendTorrentFate {
  /// 后端里已没有这颗种子（本次摘掉，或确证本来就不在）。
  const VideoDownloadBackendTorrentFate.removed() : retainedReason = null;

  /// 种子可能还在后端：[reason] 说明为什么没摘掉（给人看）。任务行没记种子身份时
  /// 不算留下（[deletePersistedVideoDownloadJob] 按任务行判）。
  const VideoDownloadBackendTorrentFate.retained(String reason)
    : retainedReason = reason;

  /// null = [removed]。
  final String? retainedReason;
}

/// 删任务时没能摘掉、可能仍留在原下载后端里的种子（[VideoDownloadJobDeleteIncomplete]）。
final class VideoDownloadRetainedBackendTorrent {
  const VideoDownloadRetainedBackendTorrent({
    required this.torrentId,
    required this.reason,
  });

  /// info hash（小写）。
  final String torrentId;

  /// 没摘掉的原因（给人看）。
  final String reason;
}

/// Thrown when a delete request removed the durable job but left something
/// behind: downloaded files that could not be removed (on Windows an open
/// player or the download engine still holds a handle), and/or the torrent
/// that may still be in the original download backend
/// ([VideoDownloadBackendTorrentFate.retained]). The job row and the library
/// rows of the files that really went away are already committed when this is
/// thrown, so the surface never gets stuck in a half-deleted state; the caller
/// only reports the remainder.
class VideoDownloadJobDeleteIncomplete implements Exception {
  const VideoDownloadJobDeleteIncomplete({
    required this.deleteFiles,
    this.paths = const <String>[],
    this.retainedTorrent,
  });

  /// 这次删除是否要求连已下载文件一起删。
  final bool deleteFiles;

  /// 没删掉的已下载文件。
  final List<String> paths;

  /// 可能仍在原下载后端里的种子；null = 后端那边没有遗留。
  final VideoDownloadRetainedBackendTorrent? retainedTorrent;

  @override
  String toString() => <String>[
    if (paths.isNotEmpty)
      '${paths.length} downloaded file(s) could not be '
          'deleted: ${paths.map(p.basename).join(', ')}',
    if (retainedTorrent case final VideoDownloadRetainedBackendTorrent t)
      'the torrent ${t.torrentId} may still be in the download backend '
          '(${t.reason}); remove it there',
  ].join('; ');
}

/// 没有下载管线（下载后端没配好 / 还没起来）的删除入口：后端没问过，任务行记着的
/// 种子按「可能还在」报。
const VideoDownloadBackendTorrentFate kVideoDownloadNoPipelineTorrentFate =
    VideoDownloadBackendTorrentFate.retained(
      'the download backend is not running on this device, so it was not '
      'asked to remove the torrent',
    );

/// 任务行记的后端种子身份（小写；没有 = 空串）。
/// 投递前的 torrentHash 只为去重占位，不能据此操作同名的外部种子或误报「种子仍留在后端」。
/// 已经越过投递阶段的历史行允许只存 hash。
String _videoDownloadJobTorrentId(VideoDownloadJobRow job) {
  final String? handle =
      job.backendTaskId ??
      (job.stage == VideoDownloadJobStage.enqueue ? null : job.torrentHash);
  return handle?.trim().toLowerCase() ?? '';
}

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
/// ([VideoDownloadJobDeleteIncomplete]) instead of leaving behind a job that
/// repeats half of the deletion on every retry.
///
/// [pathMappings] 是该任务所属后端配置档（`job.backendProfileId`）的显式路径
/// 映射（见 [videoDownloadPathMappingsForProfile]）；空 = 只在下载器与本机同视角
/// 时解释 `observedSavePath`。
///
/// [backendTorrent] 是调用方对后端种子做了什么（见 [VideoDownloadBackendTorrentFate]）：
/// 没有管线可问后端的入口传 retained。任务行记着种子、种子又没摘掉时，任务行删完后
/// 随 [VideoDownloadJobDeleteIncomplete] 报出来。
Future<void> deletePersistedVideoDownloadJob({
  required FushiDatabase database,
  required VideoDownloadJobRow job,
  required bool deleteFiles,
  required Iterable<VideoDownloadPathMapping> pathMappings,
  required VideoDownloadBackendTorrentFate backendTorrent,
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
        if ((!selective || file.selected) && _isPlacedByJob(job, file))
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
    final Set<String> othersPaths = await _pathKeysPlacedByOtherJobs(
      database,
      job.jobId,
    );
    final Set<String> removedPaths = <String>{};
    for (final String path in managedPaths) {
      if (othersPaths.contains(platformPathKey(path))) continue;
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
  final String torrentId = _videoDownloadJobTorrentId(job);
  final String? retainedReason = torrentId.isEmpty
      ? null
      : backendTorrent.retainedReason;
  if (retainedReason != null) {
    engineLog.log(
      'VideoDownloadJobDelete',
      'Deleted job ${job.jobId} but its torrent $torrentId may still be in '
          'the download backend (${job.backendKind}): $retainedReason',
    );
  }
  if (undeleted.isNotEmpty || retainedReason != null) {
    throw VideoDownloadJobDeleteIncomplete(
      deleteFiles: deleteFiles,
      paths: List<String>.unmodifiable(undeleted),
      retainedTorrent: retainedReason == null
          ? null
          : VideoDownloadRetainedBackendTorrent(
              torrentId: torrentId,
              reason: retainedReason,
            ),
    );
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

/// [file] 的 `finalAbsolutePath` 是不是 [job] 自己落位的文件（BUG-6441）。
///
/// 没有整理目标的行（按域入库 / 旧计划）是原地核对过的本任务文件。有整理目标的，旧版本
/// 在挪动之前就写了落位路径，撞名失败的任务行上记的是别人的文件，所以还要落位凭据：
/// 行已整理 / 已入库，或任务在下载途中已挪进来源（那时行状态仍是下载中）。
bool _isPlacedByJob(VideoDownloadJobRow job, VideoDownloadJobFileRow file) =>
    file.finalAbsolutePath != null &&
    (file.targetRelativePath == null ||
        file.status == VideoDownloadJobFileStatus.organized ||
        file.status == VideoDownloadJobFileStatus.imported ||
        (job.importedEarlyAt != null &&
            file.status != VideoDownloadJobFileStatus.skipped));

/// [jobId] 之外的任务已落位的文件（[platformPathKey]）。同一位置可以先后归两条任务：
/// 整季包里删掉一集后单独重下，新文件落回原位，旧任务的行仍记着它。
Future<Set<String>> _pathKeysPlacedByOtherJobs(
  FushiDatabase database,
  String jobId,
) async {
  final Map<String, List<VideoDownloadJobFileRow>> others =
      await database.getAllVideoDownloadJobFilesByJob()
        ..remove(jobId);
  return <String>{
    for (final VideoDownloadJobRow job
        in await database.getVideoDownloadJobsByIds(others.keys))
      for (final VideoDownloadJobFileRow file in others[job.jobId]!)
        if (_isPlacedByJob(job, file))
          platformPathKey(
            rootRegistry.localPathOrEmpty(file.finalAbsolutePath!).trim(),
          ),
  };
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

/// 记过 [keys]（[platformPathKey]）里任一路径的任务，连同命中的文件行。文件表一次读完
/// 按任务分组（不逐任务查，BUG-4748），只按命中的任务 id 取任务行，不扫全部任务。
Future<List<(VideoDownloadJobRow, List<VideoDownloadJobFileRow>)>>
_jobsWithFilesMatching(FushiDatabase database, Set<String> keys) async {
  final Map<String, List<VideoDownloadJobFileRow>> hitsByJob =
      <String, List<VideoDownloadJobFileRow>>{};
  for (final MapEntry<String, List<VideoDownloadJobFileRow>> entry
      in (await database.getAllVideoDownloadJobFilesByJob()).entries) {
    final List<VideoDownloadJobFileRow> hit = _jobFilesMatching(
      entry.value,
      keys,
    );
    if (hit.isNotEmpty) hitsByJob[entry.key] = hit;
  }
  if (hitsByJob.isEmpty) {
    return const <(VideoDownloadJobRow, List<VideoDownloadJobFileRow>)>[];
  }
  return <(VideoDownloadJobRow, List<VideoDownloadJobFileRow>)>[
    for (final VideoDownloadJobRow job
        in await database.getVideoDownloadJobsByIds(hitsByJob.keys))
      (job, hitsByJob[job.jobId]!),
  ];
}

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
  for (final (VideoDownloadJobRow job, List<VideoDownloadJobFileRow> hit)
      in await _jobsWithFilesMatching(database, keys)) {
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
/// [keepOtherFiles]（归档「只删视频文件，保留记录」）：用户只要删视频，同一任务带来的
/// CD 音频、扫图、字体、字幕一个都不删——产物全没了仍摘种子、删任务行，但不删任务记录
/// 过的其余文件。此时一张原盘只要码流都删了就算没了：归档本来就留着盘的结构文件。
///
/// 全程 best-effort：任务对账失败只记 ErrorLog，视频与文件早已删掉，不回滚。
Future<void> reconcileVideoDownloadJobsAfterLocalDelete({
  required FushiDatabase database,
  required Set<String> deletedPaths,
  VideoDownloadPipelineService? pipeline,
  bool keepOtherFiles = false,
}) async {
  if (deletedPaths.isEmpty) return;
  final Set<String> deletedKeys = <String>{
    for (final String path in deletedPaths) platformPathKey(path),
  };
  // 文件表一次读完按任务分组，不逐任务查（BUG-4748）。快照在循环前取足够：
  // 每个任务的整删 / 标 skipped 只动它自己的文件行，不影响别的任务的判定。
  final Map<String, List<VideoDownloadJobFileRow>> filesByJob = await database
      .getAllVideoDownloadJobFilesByJob();
  for (final (VideoDownloadJobRow job, List<VideoDownloadJobFileRow> hit)
      in await _jobsWithFilesMatching(database, deletedKeys)) {
    final List<VideoDownloadJobFileRow> files =
        filesByJob[job.jobId] ?? const <VideoDownloadJobFileRow>[];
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
        keepOtherFiles ? _discStreamFileIds(files, disc) : disc.fileIds,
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
            deleteFiles: !keepOtherFiles,
            deleteBackendPayload: false,
          );
        } else {
          // 没有流水线 = 拿不到核对过身份的后端绑定：只按同机视角解释任务的
          // 后端保存位置，远端坐标不解释、不删（已整理文件仍按
          // finalAbsolutePath 精确删除）。
          await deletePersistedVideoDownloadJob(
            database: database,
            job: job,
            deleteFiles: !keepOtherFiles,
            pathMappings: const <VideoDownloadPathMapping>[],
            backendTorrent: kVideoDownloadNoPipelineTorrentFate,
          );
        }
      } else {
        final int now = DateTime.now().millisecondsSinceEpoch;
        await database.writeVideoDownloadJobFiles(
          updates: <int, VideoDownloadJobFilesCompanion>{
            for (final VideoDownloadJobFileRow file in hit)
              file.id: VideoDownloadJobFilesCompanion(
                status: const Value<String>(VideoDownloadJobFileStatus.skipped),
                updatedAt: Value<int>(now),
              ),
          },
        );
      }
    } on VideoDownloadJobDeleteIncomplete {
      // 任务已删、遗留（被占用的文件 / 没摘掉的种子）已由
      // [deletePersistedVideoDownloadJob] 逐条记进 ErrorLog；库侧删除不回滚。
    } on Object catch (error, stack) {
      engineLog.log(
        'VideoDownloadJobReconcile',
        'Failed to reconcile job ${job.jobId} after local delete: $error',
        stack,
      );
    }
  }
}

/// [disc] 的文件行里装着媒体字节的那些（码流 / `.iso` 镜像本身）；一条都没有时退回整张盘
/// 的文件行。
Set<int> _discStreamFileIds(
  List<VideoDownloadJobFileRow> files,
  VideoDownloadJobDisc disc,
) {
  if (disc.isImage) return disc.fileIds;
  final Set<int> streams = <int>{
    for (final VideoDownloadJobFileRow file in files)
      if (disc.fileIds.contains(file.id) &&
          isDiscStreamFilePath(
            rootRegistry.tryResolveNullable(file.finalAbsolutePath) ?? '',
          ))
        file.id,
  };
  return streams.isEmpty ? disc.fileIds : streams;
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
      !job.organization.usesManagedSource) {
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
        (!job.organization.keepsTorrentAfterCompletion &&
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

/// 用户操作和撤销共享任务写队列。后台工作仍由原有数据库租约和生命周期 CAS 仲裁。
final EntityWriteGate<String> downloadJobWrites = EntityWriteGate<String>();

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
  /// [_LibraryVideoStages.afterDownloadProgress]）。
  final bool Function()? skipDownloadExtras;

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

  // 投递横跨下载器与 Drift，暂停 / 继续 / 删除需等同一任务的交接完成再读库。
  // 队尾只通知执行结束，异常由各自的调用方处理，不传给下一位。
  final Map<String, Future<void>> _handoffTails = <String, Future<void>>{};

  Future<void> _withJobHandoff(
    String jobId,
    Future<void> Function() action,
  ) async {
    final Future<void>? previous = _handoffTails[jobId];
    final Completer<void> done = Completer<void>();
    _handoffTails[jobId] = done.future;
    try {
      if (previous != null) await previous;
      await action();
    } finally {
      if (identical(_handoffTails[jobId], done.future)) {
        _handoffTails.remove(jobId);
      }
      done.complete();
    }
  }

  /// 挂着的边下边播请求（jobId → 等结局的请求方）。只在进程内：请求要有人等结果，
  /// 进程没了也就没人等；持久的只有结果（`imported_early_at`）。由下载阶段在自己的
  /// 租约里取走处理（[_takeEarlyImportRequest]），任务离开下载 / 被暂停 / 删除 / 管线
  /// 停下时一律报错结算（[_failEarlyImportRequest]），不留悬空的 future。
  final Map<String, Completer<VideoDownloadEarlyImport>> _earlyImportRequests =
      <String, Completer<VideoDownloadEarlyImport>>{};

  /// 按内容形态分派的处理器（整理 / 字幕 / 入库 / 刮削与形态专属的补救）。
  /// 受管视频的处理器带本进程的特典跳过记忆，整个服务只建一份。
  late final _LibraryVideoStages _libraryStages = _LibraryVideoStages(this);
  late final _LegacyVideoStages _legacyStages = _LegacyVideoStages(this);

  /// 受管视频与旧计划共用的入库实现。
  late final _OrganizedVideoImport _importer = _OrganizedVideoImport(this);

  /// 阶段处理器登记表（`stage` 列取值 → 处理器），见 [_VideoDownloadStage]。
  late final Map<String, _VideoDownloadStage> _stageRegistry =
      _VideoDownloadStage.registry(this);

  /// 任务走到终点的唯一出口。
  late final _CleanupStage _cleanup = _CleanupStage(this);

  _VideoDownloadFormStages _stagesFor(VideoDownloadJobRow job) =>
      switch (job.organization) {
        LibraryVideoOrganization() => _libraryStages,
        LegacyVideoOrganization() => _legacyStages,
        DiscoveryImportOrganization(:final DiscoveryMediaKind kind) =>
          _DiscoveryImportStages(this, kind),
        DownloadOnlyOrganization(:final DiscoveryMediaKind kind) =>
          _DownloadOnlyStages(this, kind),
      };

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
            organizationPolicy: Value<String>(
              const LibraryVideoOrganization().stored,
            ),
            subtitlePolicy: Value<String>(request.subtitlePolicy.name),
            subtitlePin: Value<VideoDownloadSubtitlePin?>(request.subtitlePin),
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
            (video
                    ? const LibraryVideoOrganization()
                    : request.importAfterDownload
                    ? DiscoveryImportOrganization(discoveryKind)
                    : DownloadOnlyOrganization(discoveryKind))
                .stored,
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
        await database.writeVideoDownloadJobFiles(
          upserts: <VideoDownloadJobFilesCompanion>[
            for (final InspectedTorrentFile file in metainfo!.files)
              VideoDownloadJobFilesCompanion(
                jobId: Value<String>(jobId),
                backendFileIndex: Value<int?>(file.index),
                originalRelativePath: Value<String>(file.path),
                currentRelativePath: Value<String>(file.path),
                kind: const Value<String>('other'),
                sizeBytes: Value<int?>(file.length),
                selected: Value<bool>(selectedFileIndexes.contains(file.index)),
                status: Value<String>(
                  selectedFileIndexes.contains(file.index)
                      ? VideoDownloadJobFileStatus.pending
                      : VideoDownloadJobFileStatus.skipped,
                ),
                createdAt: Value<int>(now),
                updatedAt: Value<int>(now),
              ),
          ],
        );
      }
    });
    wake();
    return jobId;
  }

  /// [holder] 会不会在完成时自己让出 torrent 槽位：只下载型手动任务完成时把
  /// torrent 从后端摘掉并清空 `torrentHash`（见 [_DownloadOnlyStages]），
  /// 同包后面排队的任务才等得到。已完成还占着槽位的任务永远不会让出。
  static bool _releasesPackSlot(VideoDownloadJobRow holder) =>
      holder.resourceProvider == kManualVideoDownloadResourceProvider &&
      holder.organization.detachesTorrentOnCompletion &&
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
        in await database.getVideoDownloadJobsByFingerprint(fingerprint)) {
      if (sibling.resourceProvider != kManualVideoDownloadResourceProvider ||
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
    // 用户点名的字幕不在任务钉选的条目里（别的来源 / 别的条目）：这次点名比当初的条目
    // 钉选更具体，钉选让位、清掉——否则字幕阶段只在钉选条目里重搜，永远找不回这一条。
    final VideoDownloadSubtitlePin? pin = job.subtitlePin;
    if (pin != null &&
        (candidate.providerId != pin.provider.stored ||
            candidate.collectionId != pin.entryId)) {
      await database.setVideoDownloadJobSubtitlePin(
        jobId: jobId,
        pin: null,
        nowAt: now,
      );
    }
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
  Future<void> setJobPriority(String jobId, int priority) =>
      downloadJobWrites.runReentrant(jobId, () async {
        await database.setVideoDownloadJobPriority(
          jobId: jobId,
          priority: priority,
          nowAt: _now().millisecondsSinceEpoch,
        );
        wake();
      });

  Future<void> retryJob(
    String jobId,
  ) => downloadJobWrites.runReentrant(jobId, () async {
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
    if (job.stage == VideoDownloadJobStage.download &&
        (job.lastError ?? '').contains(
          videoDownloadEarlyImportedTorrentLostError,
        )) {
      throw const VideoDownloadPipelineActionRequired(
        videoDownloadEarlyImportedTorrentLostError,
      );
    }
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
  });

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

  Future<void> _resumeJob(String jobId, _BackendTorrentLookup lookup) =>
      downloadJobWrites.runReentrant(
        jobId,
        () => _withJobHandoff(jobId, () => _resumeAfterHandoff(jobId, lookup)),
      );

  Future<void> _resumeAfterHandoff(
    String jobId,
    _BackendTorrentLookup lookup,
  ) async {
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
    final String torrentId = _jobTorrentId(job);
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
        if (job.importedEarlyAt != null) {
          throw const VideoDownloadPipelineActionRequired(
            videoDownloadEarlyImportedTorrentLostError,
          );
        }
        // 用户显式「继续」，原后端上却没有这颗种子（内置引擎 fast-resume 丢失、
        // 迁到 fushi_host 前就暂停而没移植、外接 qB 里被删）：回到 enqueue 在
        // **同一个**后端上按任务原选的资源重建。上面的 _validateBackendBinding
        // 与 enqueue 的 _binding 都按 kind/profile/fingerprint 校验，不会换到
        // 另一台下载器；自动观察路径（_observeDownload）仍只对内置引擎重建。
        rewindToEnqueue = true;
      }
    } else if (job.stage == VideoDownloadJobStage.download) {
      if (job.importedEarlyAt != null) {
        throw const VideoDownloadPipelineActionRequired(
          videoDownloadEarlyImportedTorrentLostError,
        );
      }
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
  Future<void> cancelJob(String jobId) => downloadJobWrites.runReentrant(
    jobId,
    () => _withJobHandoff(jobId, () => _cancelAfterHandoff(jobId)),
  );

  Future<void> _cancelAfterHandoff(String jobId) async {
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
    final String backendTaskId = _jobTorrentId(job);
    if (backendTaskId.isNotEmpty) {
      final VideoDownloadBackendBinding? binding = await _resolveBackend(job);
      _validateBackendBinding(job, binding);
      final TorrentBackend backend = binding!.backend;
      if (backend.capabilities.has(TorrentEngineFeature.pause)) {
        final bool paused = await backend.pauseTorrent(backendTaskId);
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
      if (current?.lifecycle != VideoDownloadJobLifecycle.cancelled) {
        throw const VideoDownloadPipelineActionRequired(
          'The download job changed while it was being cancelled',
        );
      }
    }
    _failEarlyImportRequest(
      jobId,
      'The download job was paused before it could be imported',
    );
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

  /// 边下边播（拍板台 `design-b3-n1-play-while-dl`）：不等种子下完，提前把已解析出的
  /// 文件整理进受管来源并入库，没下到的集在库里显示缺失、下完自然可播。
  ///
  /// 不另开租约：登记请求后把任务改成立即到期并唤醒管线，由下载阶段在它自己持有的
  /// 租约里处理（与观察 / 整理不会并发）。任务继续停在 `download` 阶段被跟踪进度，
  /// 下完后整理阶段认领已落位的文件、照常补字幕与刮削。同一任务并发的请求合并成一个。
  ///
  /// 可用判据 [videoDownloadJobEarlyImport]，不满足、元数据还没解析出
  /// 文件、或整理 / 入库失败时抛（[VideoDownloadPipelineActionRequired] 等）；失败不
  /// 影响任务本身继续下载。
  Future<VideoDownloadEarlyImport> importWhileDownloading(String jobId) async {
    if (_disposed) {
      throw const VideoDownloadPipelineActionRequired(
        'The download pipeline has stopped',
      );
    }
    final Completer<VideoDownloadEarlyImport>? pending =
        _earlyImportRequests[jobId];
    if (pending != null) return pending.future;
    await _requireCanImportWhileDownloading(
      await database.getVideoDownloadJob(jobId),
    );
    final Completer<VideoDownloadEarlyImport> request =
        _earlyImportRequests[jobId] ??= Completer<VideoDownloadEarlyImport>();
    await database.updateVideoDownloadJob(
      jobId,
      VideoDownloadJobsCompanion(
        nextAttemptAt: const Value<int?>(null),
        updatedAt: Value<int>(_now().millisecondsSinceEpoch),
      ),
    );
    // 登记之后再核一次：读与登记之间任务若被暂停 / 删除，那边的结算可能早于登记。
    try {
      await _requireCanImportWhileDownloading(
        await database.getVideoDownloadJob(jobId),
      );
    } on VideoDownloadPipelineActionRequired catch (error) {
      _failEarlyImportRequest(jobId, error.message);
    }
    wake();
    return request.future;
  }

  Future<void> _requireCanImportWhileDownloading(
    VideoDownloadJobRow? job,
  ) async {
    if (job == null) {
      throw const VideoDownloadPipelineActionRequired(
        'The selected download job no longer exists',
      );
    }
    if (!(await videoDownloadJobEarlyImportOf(database, job)).canRequest) {
      throw const VideoDownloadPipelineActionRequired(
        'Only video library tasks that are still downloading and are not '
        'in the library yet can be played while downloading',
      );
    }
  }

  /// 下载阶段在租约里取走 [jobId] 挂着的边下边播请求（没有为 null）。
  Completer<VideoDownloadEarlyImport>? _takeEarlyImportRequest(String jobId) =>
      _earlyImportRequests.remove(jobId);

  /// 以 [reason] 报错结算 [jobId] 挂着的边下边播请求（没有就什么都不做）。
  void _failEarlyImportRequest(String jobId, String reason) {
    final Completer<VideoDownloadEarlyImport>? request = _earlyImportRequests
        .remove(jobId);
    if (request != null && !request.isCompleted) {
      request.completeError(VideoDownloadPipelineActionRequired(reason));
    }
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
    final String torrentId = _jobTorrentId(job);
    final VideoDownloadBackendBinding? binding = await backendResolver(job);
    _validateBackendBinding(job, binding);
    final TorrentBackend backend = binding!.backend;
    final TorrentSnapshot? snapshot = await findTorrentByHash(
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
    final String torrentId = _jobTorrentId(job);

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
    final String torrentId = _jobTorrentId(job);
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
      await database.getCompletedVideoDownloadJobsOutsideSources(liveSourceIds),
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
          job.organization.usesManagedSource &&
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
      final String torrentId = _jobTorrentId(job);
      if (torrentId.isEmpty) continue;
      try {
        final VideoDownloadBackendBinding? binding = await _resolveBackend(job);
        _validateBackendBinding(job, binding);
        final TorrentBackend backend = binding!.backend;
        if (!backend.capabilities.has(TorrentEngineFeature.removal)) continue;
        if (!await backend.removeTorrent(torrentId, deleteFiles: false)) {
          // 摘除返回 false 可能只是种子早已不在后端（被剪枝 / 用户在 qB 里删过）；
          // 确证不在了同样算摘掉（与外挂件补搬「绕过引擎动磁盘」同一判据）。在、
          // 有但不归本机、旧 host 的「没有」不能当确证的，保持原样下次再试。
          if (!(await backend.torrentPresence(torrentId)).confirmedAbsent) {
            continue;
          }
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
  ///
  /// 后端种子没摘掉（原后端离线 / 摘除被拒 / 不支持摘除，见 [_removeBackendTorrent]）
  /// 时任务行照删，但删完抛 [VideoDownloadJobDeleteIncomplete]（带
  /// [VideoDownloadJobDeleteIncomplete.retainedTorrent]），不报成功。
  Future<void> deleteJob(
    String jobId, {
    required bool deleteFiles,
    bool deleteBackendPayload = true,
  }) => downloadJobWrites.runReentrant(
    jobId,
    () => _withJobHandoff(
      jobId,
      () => _deleteAfterHandoff(
        jobId,
        deleteFiles: deleteFiles,
        deleteBackendPayload: deleteBackendPayload,
      ),
    ),
  );

  Future<void> _deleteAfterHandoff(
    String jobId, {
    required bool deleteFiles,
    required bool deleteBackendPayload,
  }) async {
    _failEarlyImportRequest(
      jobId,
      'The download job was deleted before it could be imported',
    );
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

    final String torrentId = _jobTorrentId(job);
    final List<VideoDownloadJobFileRow> persistedFiles = await database
        .getVideoDownloadJobFiles(job.jobId);
    final bool selective = _hasUserFileSelection(persistedFiles);
    // 只有核对过身份（同一配置档）的绑定，它的路径映射才能拿来解释本任务的
    // 后端坐标；后端离线时退回「仅同机视角」，远端路径不解释、不删。
    List<VideoDownloadPathMapping> pathMappings =
        const <VideoDownloadPathMapping>[];
    VideoDownloadBackendTorrentFate backendTorrent =
        const VideoDownloadBackendTorrentFate.removed();
    if (torrentId.isNotEmpty) {
      // 后端删数据按种子自己的文件表删，分不出哪一份已归别的任务；有重叠就只摘种子，
      // 文件交给下面的精确路径删除。
      final bool sharesFiles =
          deleteFiles &&
          _jobFilesMatching(
            persistedFiles,
            await _pathKeysPlacedByOtherJobs(database, job.jobId),
          ).isNotEmpty;
      VideoDownloadBackendBinding? binding;
      try {
        binding = await _resolveBackend(job);
        _validateBackendBinding(job, binding);
        pathMappings = binding!.pathMappings;
      } on Object catch (error) {
        // 原后端离线 / 没配置 / 已换成别的后端：任务行照删（不能因后端不可用
        // 让任务删不掉），已知的精确文件下面照删；种子没摘，如实报出去。
        binding = null;
        backendTorrent = VideoDownloadBackendTorrentFate.retained(
          'the original download backend is unavailable: $error',
        );
      }
      if (binding != null) {
        backendTorrent = await _removeBackendTorrent(
          binding.backend,
          torrentId,
          // 选择下载任务共用整颗合集 torrent。后端 deleteFiles 会删除合集下
          // 全部文件；这里只移除后端任务，选中卷由下面的精确路径删除负责。
          deleteFiles:
              deleteFiles && deleteBackendPayload && !selective && !sharesFiles,
        );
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
        backendTorrent: backendTorrent,
      );
    } finally {
      // The durable row is gone either way, including when files survived, so
      // the scheduler must be kicked before the partial-failure report leaves.
      wake();
    }
  }

  /// 在任务自己的（已核对身份的）后端上摘掉 [torrentId]，交出摘除结果。
  ///
  /// 「摘掉」只认两种证据：后端答应了（`removeTorrent` 回 true），或摘除被拒后
  /// 点名问它、确证这颗已不在（[TorrentPresence.confirmedAbsent]，与
  /// [_releaseCompletedSeeds] 同一判据）。其余——不支持摘除、摘除被拒且在 / 有但不归
  /// 本机 / 说不清、问的过程抛错——一律 retained：`fushi_host` 旧 host 对租约不归
  /// 本机的种子回 404、`removeTorrent` 折成 false，以前这里不看返回值、整段吞异常，
  /// 任务行删了、种子留在 host 引擎里永远做种，调用方拿到的是成功。
  Future<VideoDownloadBackendTorrentFate> _removeBackendTorrent(
    TorrentBackend backend,
    String torrentId, {
    required bool deleteFiles,
  }) async {
    if (!backend.capabilities.has(TorrentEngineFeature.removal)) {
      return const VideoDownloadBackendTorrentFate.retained(
        'the download backend does not support removing torrents',
      );
    }
    try {
      if (await backend.removeTorrent(torrentId, deleteFiles: deleteFiles)) {
        return const VideoDownloadBackendTorrentFate.removed();
      }
      final TorrentPresence presence = await backend.torrentPresence(torrentId);
      if (presence.confirmedAbsent) {
        return const VideoDownloadBackendTorrentFate.removed();
      }
      return VideoDownloadBackendTorrentFate.retained(
        'the download backend refused to remove it '
        '(torrent presence: ${presence.name})',
      );
    } on Object catch (error) {
      return VideoDownloadBackendTorrentFate.retained(
        'removing it from the download backend failed: $error',
      );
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

  /// 与 [_videoDownloadJobTorrentId] 同一份口径（投递前 hash 仅去重占位）。
  static String _jobTorrentId(VideoDownloadJobRow job) =>
      _videoDownloadJobTorrentId(job);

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
    for (final String jobId in _earlyImportRequests.keys.toList()) {
      _failEarlyImportRequest(jobId, 'The download pipeline has stopped');
    }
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
      if (job.stage == VideoDownloadJobStage.enqueue) {
        await _withJobHandoff(job.jobId, () async {
          // claim 可能在用户动作读库之后才返回，不能拿已暂停 / 已删除的旧行投递。
          final VideoDownloadJobRow? current = await database
              .getVideoDownloadJob(job.jobId);
          if (current == null ||
              current.claimedBy != workerId ||
              current.lifecycle != VideoDownloadJobLifecycle.active ||
              current.stage != VideoDownloadJobStage.enqueue) {
            return;
          }
          await _process(current);
        });
      } else {
        await _process(job);
      }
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
    if (job.stage != VideoDownloadJobStage.download) {
      // 边下边播只在下载阶段处理；任务已经往前（或退回入队）了，请求没有对象了。
      _failEarlyImportRequest(
        job.jobId,
        'The download job is no longer downloading (stage ${job.stage})',
      );
    }
    try {
      final _VideoDownloadStage stage =
          _stageRegistry[job.stage] ??
          (throw VideoDownloadPipelineActionRequired(
            'Unknown download stage: ${job.stage}',
          ));
      await stage.run(job);
    } on VideoDownloadPipelineActionRequired catch (error) {
      await _markNeedsAttention(job, _safeError(error.message));
    } on TorrentBackendUnreachable catch (error) {
      // 后端答不上来不是任务失败：任何阶段都原地等它回来（BUG-6359）。此前走下面的
      // 通用重试，6 次指数退避约 5 分钟就进终态 failed，服务端重启一次就把任务判死。
      await _waitForBackend(
        job,
        _safeError('$videoDownloadBackendUnreachableError (${error.reason})'),
      );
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
        await _cleanup.complete(job, completedAt: now);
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

  /// 入队时可落库的候选磁链（DB CHECK 约束要求 `magnet:` 前缀）。
  static String? _persistableMagnetOf(VideoResourceCandidate resource) {
    final String? magnet = resource.magnetUri?.trim();
    if (magnet == null || !magnet.startsWith('magnet:')) return null;
    return magnet;
  }

  /// 按后端文件表落 / 刷新任务的文件行（下标、种子内路径、大小）。[downloaded] = 种子
  /// 已下完（选中的文件记 `downloaded`）；边下边播在下载途中落行时为 false，选中的
  /// 文件记 `downloading`——文件行状态只说真话，下完那一轮再刷成 `downloaded`。
  Future<void> _recordBackendFileRows(
    VideoDownloadJobRow job,
    List<TorrentFileEntry> files, {
    required bool downloaded,
  }) async {
    final String selectedStatus = downloaded
        ? VideoDownloadJobFileStatus.downloaded
        : VideoDownloadJobFileStatus.downloading;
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
    final Map<int, VideoDownloadJobFilesCompanion> updates =
        <int, VideoDownloadJobFilesCompanion>{};
    final List<VideoDownloadJobFilesCompanion> added =
        <VideoDownloadJobFilesCompanion>[];
    for (final TorrentFileEntry file in files) {
      final VideoDownloadJobFileRow? row = byIndex[file.index];
      if (row != null) {
        updates[row.id] = VideoDownloadJobFilesCompanion(
          currentRelativePath: Value<String>(file.name),
          sizeBytes: Value<int?>(file.size),
          status: Value<String>(
            row.selected ? selectedStatus : VideoDownloadJobFileStatus.skipped,
          ),
          updatedAt: Value<int>(now),
        );
        continue;
      }
      added.add(
        VideoDownloadJobFilesCompanion(
          jobId: Value<String>(job.jobId),
          backendFileIndex: Value<int?>(file.index),
          originalRelativePath: Value<String>(file.name),
          currentRelativePath: Value<String>(file.name),
          kind: const Value<String>('other'),
          sizeBytes: Value<int?>(file.size),
          selected: Value<bool>(!selective),
          status: Value<String>(
            selective ? VideoDownloadJobFileStatus.skipped : selectedStatus,
          ),
          createdAt: Value<int>(now),
          updatedAt: Value<int>(now),
        ),
      );
    }
    _ensureLeaseHeld();
    await database.writeVideoDownloadJobFiles(updates: updates, upserts: added);
  }

  /// 逐个核对任务文件、核对通过才算数的阶段：[verify] 每核对完一个就往 `verified` 里记一笔，
  /// 全部核对完一次写齐。中途抛出（要用户处理、或读盘出错）时已核对过的照样落库——删任务
  /// 连文件时按 `finalAbsolutePath` 认文件，不能丢；租约已失的不写，由接手方重新核对。
  Future<void> _writeVerifiedFileRows(
    Future<void> Function(Map<int, VideoDownloadJobFilesCompanion> verified)
    verify,
  ) async {
    final Map<int, VideoDownloadJobFilesCompanion> verified =
        <int, VideoDownloadJobFilesCompanion>{};
    try {
      await verify(verified);
    } catch (_) {
      _ensureLeaseHeld();
      await database.writeVideoDownloadJobFiles(updates: verified);
      rethrow;
    }
    _ensureLeaseHeld();
    await database.writeVideoDownloadJobFiles(updates: verified);
  }

  /// 存量修复：已整理过的任务里，随视频发布、却还留在原发布目录的外挂字幕 / 外挂
  /// 音轨（整理器早先只排视频，外挂件原地不动），按与整理同一套配对与落位规则
  /// （[planVideoReleaseCompanions]）补搬到视频旁边。流水线 [start] 时跑一次；
  /// 幂等，可重复跑。返回本次搬动的文件数。
  ///
  /// 只看「整理已完成、没有 worker 会再改文件」的任务：已完成，或停在整理之后的
  /// 阶段（字幕 / 入库 / 刮削，那些阶段不改名）。种子还在后端里的经引擎改名（做种
  /// 不断）；种子已经不在后端里的（做种已摘 / 后端确认没有这颗）没有引擎在读文件，
  /// 直接在磁盘上搬。后端绑定对不上、后端此刻答不上来（连不上 / 列不出文件表）的整条
  /// 任务跳过并记一条日志，下次启动再来；视频已不在磁盘上的逐个跳过。
  Future<int> relocateStrandedReleaseCompanions() async {
    int moved = 0;
    final List<String> movedFrom = <String>[];
    for (final VideoDownloadJobRow job
        in await database.getVideoDownloadJobs()) {
      if (_disposed) break;
      moved += await _stagesFor(job).repairStrandedCompanions(job, movedFrom);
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

  /// sidecar 的候选落点：原名，再 `<stem>.fushiN<ext>`（N = 1..99）。
  Iterable<String> _sidecarTargetCandidates(String initialTarget) sync* {
    yield initialTarget;
    final String extension = p.extension(initialTarget);
    final String stem = p.basenameWithoutExtension(initialTarget);
    for (int suffix = 1; suffix < 100; suffix++) {
      yield p.join(p.dirname(initialTarget), '$stem.fushi$suffix$extension');
    }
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

  /// 已入库任务的发布音频补交一遍（启动时调一次）：钩子是后加的，之前入库的任务里的
  /// CD 从没交过；交接本身幂等（已被音乐来源覆盖的目录不再登记），重复调用无副作用。
  /// 只看非 legacy、受管来源还在、至少有一个文件已入库的任务。返回交出音频的任务数。
  Future<int> replayReleaseAudioHandOff() async {
    if (hooks.releaseAudio.valueOrNull == null) return 0;
    int handed = 0;
    for (final VideoDownloadJobRow job
        in await database.getVideoDownloadJobs()) {
      if (await _stagesFor(job).replayReleaseAudioHandOff(job)) handed++;
    }
    return handed;
  }

  /// 整理阶段落库的发布载荷（[ReleasePayload]）。整理之后的阶段一定有它；没有（或值
  /// 认不出）= 任务行被改坏或来自不认识的版本，交给用户处理，不现场从文件行反推。
  ReleasePayload _releasePayloadOf(VideoDownloadJobRow job) =>
      job.releasePayloadOrNull ??
      (throw VideoDownloadPipelineActionRequired(
        'Download task ${job.jobId} has no release payload '
        '(stage ${job.stage}, stored ${job.releasePayload})',
      ));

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

  /// 让出租约、按轮询节奏再来看后端，[reason] 记进 `lastError`：不计重试次数、不进
  /// 终态，阶段与后端绑定原样保留，后端回来后同一阶段按 info hash 接着对账。
  Future<void> _waitForBackend(VideoDownloadJobRow job, String reason) {
    final int now = _now().millisecondsSinceEpoch;
    return _releaseLeaseWith(
      () => database.releaseVideoDownloadJobClaim(
        jobId: job.jobId,
        workerId: workerId,
        nowAt: now,
        nextAttemptAt: now + pollInterval.inMilliseconds,
        lastError: Value<String?>(reason),
      ),
    );
  }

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
