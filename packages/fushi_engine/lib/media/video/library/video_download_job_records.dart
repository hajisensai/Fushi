/// 视频下载任务**已落库的那一半**：任务行 / 文件行与视频库、本机文件之间的对账与删除。
///
/// 只读写数据库和本机文件，不认识下载引擎——没有下载中心的构建里，旧库带来的任务记录照样
/// 能随视频一起删干净、对上账。要动引擎里的种子时经 [VideoDownloadJobController]（下载管线
/// 实现它；没有管线时为 null）。
library;

import 'dart:io';

import 'package:fushi_engine/media/video/metadata/download_confirmed_identity.dart';
import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/video/disc/disc_format.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/library/video_download_path_mapping.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:path/path.dart' as p;

/// 发布里随附的纯音频（CD / OST）交给音乐库。
typedef DownloadReleaseAudioHandOff =
    Future<void> Function(MediaSourceRow source, List<String> audioPaths);

/// 存量补搬把外挂件搬走后，按搬走前的路径重扫所在音乐来源。
typedef DownloadReleaseCompanionsRelocated =
    Future<void> Function(List<String> movedFromPaths);

/// 单轮 `_drain` 收尾的等待上界。`_disposed` 只让 `_drain` 的循环条件提前结束，
/// **当前那一个 `await _process(job)` 仍要跑完**——它做网络 + 文件 + Drift 工作，
/// 时长不可控。此前这里是裸 `while (_running)` 无界忙等，而 `dispose()` 挂在
/// `AppModel.closeDatabase()` → 退出路径上，等于让一个在飞的下载决定 app 什么时候
/// 能关掉（BUG-192 遗留的最后一个无界点）。放行不丢数据：job 状态机是租约式的，
/// 未完成的 claim 到期后由下次启动重新领取。
const Duration kVideoDownloadStopDrainTimeout = Duration(milliseconds: 1500);

/// 在跑的下载管线里，视频库侧删除 / 来源移除要用到的那几个动作。
abstract interface class VideoDownloadJobController {
  /// 把 [job] 在下载后端里的第 [fileIndex] 个文件标成不下载。
  Future<bool> skipBackendFile(VideoDownloadJobRow job, int fileIndex);

  /// 删任务；[deleteBackendPayload] 为 false 时只摘种子、不让引擎删数据。
  Future<void> deleteJob(
    String jobId, {
    required bool deleteFiles,
    bool deleteBackendPayload = true,
  });

  /// 摘掉已完成、但来源已被删除的种子。返回摘掉的条数。
  Future<int> releaseOrphanedCompletedSeeds();
}

/// 手动添加任务的 `resourceProvider` 值：这类任务没有发现身份，payload 来自
/// 用户粘贴的磁力（`magnetUri` 列）或落盘的 .torrent 元数据文件。
const String kManualVideoDownloadResourceProvider = 'manual';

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
String videoDownloadJobTorrentId(VideoDownloadJobRow job) {
  final String? handle =
      job.backendTaskId ??
      (job.stage == VideoDownloadJobStage.enqueue ? null : job.torrentHash);
  return handle?.trim().toLowerCase() ?? '';
}

/// 「下载时跳过特典」自动取消选择的文件行：`selected: false` + `kind: 'extra'`。
///
/// 整理阶段写 `kind: 'extra'` 的行都是选中的（只排布选中文件），手动选卷写的
/// 行是 `kind: 'other'`，所以这两个条件合起来唯一标出自动跳过的特典。
bool isAutoSkippedVideoDownloadExtraRow(VideoDownloadJobFileRow row) =>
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
bool hasUserVideoDownloadFileSelection(
  Iterable<VideoDownloadJobFileRow> rows,
) => rows.any(
  (VideoDownloadJobFileRow row) =>
      !row.selected && !isAutoSkippedVideoDownloadExtraRow(row),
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
    final bool selective = hasUserVideoDownloadFileSelection(files);
    final List<VideoDownloadJobSubtitleRow> subtitles = await database
        .getVideoDownloadJobSubtitles(job.jobId);
    final Set<String> managedPaths = <String>{
      for (final VideoDownloadJobFileRow file in files)
        if ((!selective || file.selected) && isVideoFilePlacedByJob(job, file))
          if (rootRegistry
                  .tryResolveNullable(file.finalAbsolutePath)
                  ?.trim()
                  .isNotEmpty ==
              true)
            p.normalize(
              rootRegistry.localPathOrEmpty(file.finalAbsolutePath!).trim(),
            ),
      for (final VideoDownloadJobSubtitleRow subtitle in subtitles)
        if (isVideoSubtitlePlacedByJob(subtitle, files) &&
            rootRegistry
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
    // 已在库里删掉的集不再删第二次（那个位置上可能已是别的文件），但它留下的空目录
    // 照样回收。
    final Set<String> prunablePaths = <String>{};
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
        (isVideoFileRemovedFromLibrary(file) ? prunablePaths : managedPaths)
            .add(resolved);
      }
    }
    final Set<String> othersPaths = await videoPathKeysPlacedByOtherJobs(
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
        paths: <String>{...managedPaths, ...prunablePaths},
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
  final String torrentId = videoDownloadJobTorrentId(job);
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
///
/// 已在库里连文件删掉的行（[isVideoFileRemovedFromLibrary]）不再拥有那个位置。
bool isVideoFilePlacedByJob(
  VideoDownloadJobRow job,
  VideoDownloadJobFileRow file,
) =>
    file.finalAbsolutePath != null &&
    !isVideoFileRemovedFromLibrary(file) &&
    (file.targetRelativePath == null ||
        file.status == VideoDownloadJobFileStatus.organized ||
        file.status == VideoDownloadJobFileStatus.imported ||
        (job.importedEarlyAt != null &&
            file.status != VideoDownloadJobFileStatus.skipped));

/// [file] 是不是用户已在视频库里连文件一起删掉的那一集：任务要过它（`selected`）、
/// 认得它是视频（有整理目标，或旧计划原地核对出的 `video` 行），却是 `skipped`——只有
/// [reconcileVideoDownloadJobsAfterLocalDelete] 会写出这种行。自动跳过的特典与没选的
/// 文件是 `selected: false`，旧计划的附件是 `other` 且没有目标。
///
/// 从那一刻起任务不再拥有这个位置：之后出现在那里的文件是别的任务下的，或用户自己放的
/// （BUG-6441）。
bool isVideoFileRemovedFromLibrary(VideoDownloadJobFileRow file) =>
    file.selected &&
    file.status == VideoDownloadJobFileStatus.skipped &&
    (file.targetRelativePath != null || file.kind == 'video');

/// [subtitle] 的 `finalPath` 是不是它所属任务自己装上的文件（BUG-6441）。[files] 是同一
/// 任务的文件行。
///
/// 下载之前 `finalPath` 就作为意图写下，没装成时那个位置上可能是用户原有的同名字幕；
/// 所属的那一集已在库里删掉的，字幕也随它一起删过了。
bool isVideoSubtitlePlacedByJob(
  VideoDownloadJobSubtitleRow subtitle,
  Iterable<VideoDownloadJobFileRow> files,
) =>
    subtitle.finalPath != null &&
    subtitle.status == VideoDownloadJobSubtitleStatus.placed &&
    !files.any(
      (VideoDownloadJobFileRow file) =>
          file.id == subtitle.jobFileId && isVideoFileRemovedFromLibrary(file),
    );

/// [jobId] 之外的任务已落位的视频与装上的字幕（[platformPathKey]）。同一位置可以先后
/// 归两条任务：整季包里删掉一集后单独重下，新文件落回原位，旧任务的行仍记着它；同一集的
/// 两种封装（`.mkv` / `.mp4`）还会共用一份内容相同的字幕。
Future<Set<String>> videoPathKeysPlacedByOtherJobs(
  FushiDatabase database,
  String jobId,
) async {
  final Map<String, List<VideoDownloadJobFileRow>> others =
      await database.getAllVideoDownloadJobFilesByJob()
        ..remove(jobId);
  final Map<String, List<VideoDownloadJobSubtitleRow>> subtitles =
      <String, List<VideoDownloadJobSubtitleRow>>{};
  for (final VideoDownloadJobSubtitleRow subtitle
      in await database.getPlacedVideoDownloadJobSubtitles()) {
    (subtitles[subtitle.jobId] ??= <VideoDownloadJobSubtitleRow>[]).add(
      subtitle,
    );
  }
  return <String>{
    for (final VideoDownloadJobRow job
        in await database.getVideoDownloadJobsByIds(others.keys)) ...<String>{
      for (final VideoDownloadJobFileRow file in others[job.jobId]!)
        if (isVideoFilePlacedByJob(job, file))
          platformPathKey(
            rootRegistry.localPathOrEmpty(file.finalAbsolutePath!).trim(),
          ),
      for (final VideoDownloadJobSubtitleRow subtitle
          in subtitles[job.jobId] ?? const <VideoDownloadJobSubtitleRow>[])
        if (isVideoSubtitlePlacedByJob(subtitle, others[job.jobId]!))
          platformPathKey(
            rootRegistry.localPathOrEmpty(subtitle.finalPath!).trim(),
          ),
    },
  };
}

/// 任务与库行之间没有 id 级外键，唯一纽带是
/// `VideoDownloadJobFiles.finalAbsolutePath`。归一走 [platformPathKey]（绝对化 +
/// Windows 折大小写），**不用** `normalizeVideoPath`——后者不折大小写，Windows 上
/// `D:\x\a.mkv` 与 `d:\x\a.mkv` 会漏命中。
List<VideoDownloadJobFileRow> videoDownloadJobFilesMatching(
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
///
/// 只算任务落位过的文件（现在还归它，或它的那一集早先已被删）：撞名失败的旧版本任务行上
/// 记的是别人的文件（[isVideoFilePlacedByJob]），那份文件没了与它无关（BUG-6441）。
Future<List<(VideoDownloadJobRow, List<VideoDownloadJobFileRow>)>>
_jobsWithFilesMatching(FushiDatabase database, Set<String> keys) async {
  final Map<String, List<VideoDownloadJobFileRow>> hitsByJob =
      <String, List<VideoDownloadJobFileRow>>{};
  for (final MapEntry<String, List<VideoDownloadJobFileRow>> entry
      in (await database.getAllVideoDownloadJobFilesByJob()).entries) {
    final List<VideoDownloadJobFileRow> hit = videoDownloadJobFilesMatching(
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
      if (<VideoDownloadJobFileRow>[
            for (final VideoDownloadJobFileRow file in hitsByJob[job.jobId]!)
              if (isVideoFilePlacedByJob(job, file) ||
                  isVideoFileRemovedFromLibrary(file))
                file,
          ]
          case final List<VideoDownloadJobFileRow> hit when hit.isNotEmpty)
        (job, hit),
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
  VideoDownloadJobController? pipeline,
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
  VideoDownloadJobController? pipeline,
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
