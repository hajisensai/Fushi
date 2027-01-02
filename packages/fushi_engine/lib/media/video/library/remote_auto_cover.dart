/// 从远端图片地址给视频补一张自动封面：**联网在封面门外，发布在门内**。
///
/// [VideoCoverMutationGate] 是进程级的，手选封面、清封面、刮削都排它。下载要多久由网络
/// 决定，放在门里就是让一次慢请求挡住同期所有封面操作。所以先下载到目的地旁边的暂存
/// 文件，拿到完整图片后才进门重读当前行、过来源准入、改名发布、写指针、提交来源。
///
/// 共用方：YouTube 元数据补取（`YoutubeMetadataBackfill`）、网页视频站的集
/// （`refreshWebVideoEpisodeBook`）；导入对话框的行由入库原语创建，只用
/// [stageRemoteVideoCover]。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/cover_file_writer.dart';
import 'package:fushi_engine/media/video/library/auto_frame_cover_write.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart'
    show downloadVideoCoverToPath, videoCoverFileName;
import 'package:path/path.dart' as p;

/// 下载封面到目标路径（生产 [downloadVideoCoverToPath]）；失败返回 null。
typedef VideoCoverDownloader =
    Future<String?> Function({
      required String coverUrl,
      required String outputPath,
    });

/// [downloadAndCommitAutoVideoCover] 的结果。
enum RemoteAutoCoverResult {
  /// 封面已落盘并写回。
  written,

  /// 行已不在、已不是要补的那条，或者已经有可用封面：不用补。
  notNeeded,

  /// 来源受保护（手选 / 刮削），或来源记录读不了。
  protectedOrigin,

  /// 刮削资料清理正占着维护门。
  maintenanceActive,

  /// 下载失败，或下载到的不是完整图片。
  failed,
}

/// [cover] 指向的封面文件是否真的在本机。
Future<bool> hasUsableVideoCover(StoredPath? cover) async {
  final String? path = rootRegistry.tryResolveNullable(cover);
  return path != null && path.isNotEmpty && await File(path).exists();
}

/// 依次试 [coverUrls]，把第一张下载成功的图存成 [outputPath] 旁边的暂存文件；全部失败
/// 返回 null。不碰 [outputPath]。调用方在封面门内经 [publishStagedCoverFile] 发布，不发布
/// 就经 [discardStagedVideoCover] 删掉。
Future<File?> stageRemoteVideoCover({
  required List<String> coverUrls,
  required String outputPath,
  VideoCoverDownloader download = downloadVideoCoverToPath,
}) async {
  for (final String coverUrl in coverUrls) {
    final String? staged = await download(
      coverUrl: coverUrl,
      outputPath: stagedCoverPath(outputPath),
    );
    if (staged != null) return File(staged);
  }
  return null;
}

/// 删掉没发布的暂存封面（已发布的早已改名走，这里什么都不做）。只是清理：删不掉
/// （Windows 上杀毒、索引正占着它）只记日志，不改变调用方已经得到的结果。
Future<void> discardStagedVideoCover(File? staged) async {
  if (staged == null) return;
  try {
    if (await staged.exists()) await staged.delete();
  } on FileSystemException catch (error) {
    engineLog.logDiagnostic('RemoteAutoCover.discard', '$error');
  }
}

/// 给 [bookUid] 补一张远端封面。[stillWanted] 看当前行是否还是要补的那条（例如地址没变）。
///
/// 准入判两次：下载前判一次省掉没用的请求，进门后按当时的行和来源再判一次——下载期间
/// 用户手选的封面不会被盖掉。
Future<RemoteAutoCoverResult> downloadAndCommitAutoVideoCover(
  FushiDatabase db, {
  required String bookUid,
  required List<String> coverUrls,
  required Directory coversDir,
  required bool Function(VideoBookRow current) stillWanted,
  VideoCoverDownloader download = downloadVideoCoverToPath,
}) async {
  final VideoScrapeOperationLease? lease =
      VideoScrapeOperationGate.tryEnterOperation();
  if (lease == null) return RemoteAutoCoverResult.maintenanceActive;
  final CoverMetaStore store = CoverMetaStore(coversDir);

  /// 不该写时返回原因，可以写返回 null。
  Future<RemoteAutoCoverResult?> refusal() async {
    final VideoBookRow? current = await db.getVideoBookByBookUid(bookUid);
    if (current == null ||
        !stillWanted(current) ||
        await hasUsableVideoCover(current.coverPath)) {
      return RemoteAutoCoverResult.notNeeded;
    }
    return await allowsAutoCoverWrite(store, bookUid)
        ? null
        : RemoteAutoCoverResult.protectedOrigin;
  }

  File? staged;
  try {
    final RemoteAutoCoverResult? beforeDownload = await refusal();
    if (beforeDownload != null) return beforeDownload;
    final String outputPath = p.join(
      coversDir.path,
      videoCoverFileName(bookUid),
    );
    staged = await stageRemoteVideoCover(
      coverUrls: coverUrls,
      outputPath: outputPath,
      download: download,
    );
    final File? ready = staged;
    if (ready == null) return RemoteAutoCoverResult.failed;
    return await VideoCoverMutationGate.runExclusive<
      RemoteAutoCoverResult
    >(() async {
      final RemoteAutoCoverResult? beforePublish = await refusal();
      if (beforePublish != null) return beforePublish;
      try {
        await publishStagedCoverFile(staged: ready, destPath: outputPath);
      } on CoverImageInvalidException catch (error) {
        engineLog.logDiagnostic('RemoteAutoCover.publish', '$bookUid: $error');
        return RemoteAutoCoverResult.failed;
      } on FileSystemException catch (error) {
        engineLog.logDiagnostic('RemoteAutoCover.publish', '$bookUid: $error');
        return RemoteAutoCoverResult.failed;
      }
      await db.updateVideoBookCover(bookUid, rootRegistry.toStored(outputPath));
      await commitAutoFrameCoverWrite(store, bookUid);
      return RemoteAutoCoverResult.written;
    });
  } finally {
    try {
      await discardStagedVideoCover(staged);
    } finally {
      lease.release();
    }
  }
}
