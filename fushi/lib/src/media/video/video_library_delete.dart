/// 视频库删除的 UI 侧统一入口：把删除确认框的 [DeleteDecision] 落到仓库层，并在用户
/// 勾了「同时删除本地文件」时按正确顺序联动下载任务。
///
/// 为什么不塞进 [VideoBookRepository]：仓库层不认识下载管线（管线依赖仓库，反过来
/// 会成环）。挂钩靠仓库暴露的删除前/后两个钩子在这一层接线。视频页单删 / 批删共用，
/// 保证两条路径的语义一字不差。
///
/// 顺序是这条链路的正确性本身——**先让引用方放手，再销毁实体**：
/// 1. 删磁盘前 `MediaHandleRegistry.releaseHolding`——正握着这些文件的播放器先真放
///    句柄（Windows 上不放，`File.delete()` 直接 errno 32，用户看到「删除成功」而盘
///    上一个文件没少）；
/// 2. 删磁盘前 [prepareVideoDownloadJobsForLocalDelete]——把要消失的文件在下载后端
///    标 skip，种子才不会因为「文件缺失」被整个停掉；
/// 3. 删磁盘；
/// 4. 删磁盘后 [reconcileVideoDownloadJobsAfterLocalDelete]——按归属判据决定
///    「整个任务作废」还是「只把这几行标 skipped」。
///
/// [DeleteDecision.deleteStatistics] 也在这一层落地，且必须排在删行**之前**：
/// `deleteVideoStatisticsForIdentity` 要按 `title` 立墓碑，还要回查 `video_books`
/// 做同名歧义复核——行一删，这两个判据就都没了。
library;

import 'package:fushi_engine/media/video/library/video_download_job_records.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        FushiDatabase,
        LocalFileDeleteReport,
        VideoBookRow,
        VideoStatisticsIdentity;
import 'package:fushi_engine/media/video/bluray/bluray_library_title.dart'
    show
        BlurayExtraDeletionTombstone,
        planBlurayExtraDeletionTombstones,
        writeBlurayExtraDeletionTombstones;
import 'package:fushi_engine/media/video/video_archive.dart'
    show VideoArchiveResult, archiveVideoBooks;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show LocalVideoFileDeleteHooks, isDownloadedPeerVideoCopy;
import 'package:fushi_engine/media/video/video_work_companions.dart'
    show
        VideoWorkDeletionPlan,
        videoWorkCompanionBookUids,
        videoWorkDeletionPlan;
import 'package:fushi/src/media/video/metadata/video_local_index_rebuild.dart';
import 'package:fushi/src/startup/media_handle_registry.dart';
import 'package:fushi/src/sync/local_file_delete_feedback.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';

/// [deleteVideoBooksWithDecision] 的结果：删了几行 + 没删掉的行（BUG-2754：某条
/// 失败不拖累其余条，失败条目留在库里，由 UI 如实提示）+ 本机原件的逐条删除结果。
typedef VideoLibraryDeleteResult = ({
  int deleted,
  List<VideoBookDeleteFailure> failed,
  LocalFileDeleteReport localFiles,
});

/// 一次视频库删除走到哪一步（35YfcYO-zR：上万条删除要有可见进度）。
enum VideoLibraryDeleteStage {
  /// 删统计、删行（几个批量事务，不可细分，显示不定态）。
  removingEntries,

  /// 行已删，逐本回收 app 副本 / 缓存，勾了删本地文件时还有原件删除
  /// （[VideoLibraryDeleteProgress.done] / [VideoLibraryDeleteProgress.total]
  /// 有意义，最后一个文件删完才到满）。
  cleaningUp,

  /// 整库压缩（可能整库 VACUUM）：与删除条数无关、不可细分，显示不定态。
  compacting,
}

/// [deleteVideoBooksWithDecision] 的进度快照。
typedef VideoLibraryDeleteProgress = ({
  VideoLibraryDeleteStage stage,
  int done,
  int total,
});

/// 删掉 [bookUids] 对应的视频行 + app 副本；[decision].deleteLocalFiles 为真时再删
/// 原始视频文件（含跟着它走的 sidecar 字幕）并联动下载任务；
/// [onProgress] 按阶段报进度（批量删除的进度对话框用）；
/// 只删条目、留着文件时，来源扫描记住这次移除、不再加回来；
/// [decision].deleteStatistics 为真时先把这些视频攒下的统计一并删掉。
///
/// [removeFromCollections] 见 [VideoBookRepository.deleteVideoBooks]：只有「删掉从
/// 配对设备下载来的本机副本」传 false（那一集仍在对端，合集成员留着退回远端集）。
Future<VideoLibraryDeleteResult> deleteVideoBooksWithDecision({
  required VideoBookRepository repo,
  required FushiDatabase database,
  required VideoDownloadJobController? pipeline,
  required Iterable<String> bookUids,
  required DeleteDecision decision,
  bool compactDatabase = true,
  bool removeFromCollections = true,
  Future<void> Function()? afterDeleteBeforeReclaim,
  void Function(VideoLibraryDeleteProgress progress)? onProgress,
}) async {
  onProgress?.call((
    stage: VideoLibraryDeleteStage.removingEntries,
    done: 0,
    total: 0,
  ));
  // 删的是一整部作品时，它名下不在合集里的附属行（本地特典 / 下载整理出的附件）
  // 跟着一起删，否则正片没了、特典行和特典文件原样留下（fuQcFmZZxb / BUG-3817）。
  // 「只删本机副本、成员行保留」（removeFromCollections: false）的作品仍在，不扩。
  final List<String> requested = bookUids.toList(growable: false);
  final VideoWorkDeletionPlan? plan = removeFromCollections
      ? await videoWorkDeletionPlan(database, requested)
      : null;
  final List<String> targetUids = <String>[...requested, ...?plan?.companions];
  LocalFileDeleteReport report = const LocalFileDeleteReport();
  if (decision.deleteStatistics) {
    await _deleteStatisticsForVideos(
      repo: repo,
      database: database,
      bookUids: targetUids,
    );
  }
  // 蓝光盘特典不在盘合集里，删掉它不留任何成员墓碑，下一次重扫会原样建回来
  // （PR #2058 审查）。删前认出特典（删后合集成员关系就没了），删成后在盘合集
  // 自然键下记墓碑，扫描器据此跳过。best-effort：墓碑记不上不拦删除。
  List<BlurayExtraDeletionTombstone> extraTombstones =
      const <BlurayExtraDeletionTombstone>[];
  try {
    extraTombstones = await planBlurayExtraDeletionTombstones(
      database,
      targetUids,
    );
  } catch (e, stack) {
    ErrorLogService.instance.log(
      'VideoLibraryDelete.planBlurayExtraTombstones',
      e,
      stack,
    );
  }
  int deleted;
  List<VideoBookDeleteFailure> failed = const <VideoBookDeleteFailure>[];
  try {
    deleted = await repo.deleteVideoBooksAndReclaimAssets(
      targetUids,
      scope: decision.scope,
      compactDatabase: compactDatabase,
      deleteLocalFiles: decision.deleteLocalFiles,
      // 文件留在来源文件夹的，扫描不再把它加回来（反馈 XuYRmdvJOi）。连文件一起删的不记：
      // 同一位置以后再出现的文件是用户重新放进来 / 重新下载的，该照常入库。
      dismissFromSources: !decision.deleteLocalFiles,
      removeFromCollections: removeFromCollections,
      localFileHooks: decision.deleteLocalFiles
          ? _localFileDeleteHooks(
              database: database,
              pipeline: pipeline,
              onReport: (LocalFileDeleteReport result) => report = result,
            )
          : null,
      afterDeleteBeforeReclaim: afterDeleteBeforeReclaim,
      onReclaimProgress: onProgress == null
          ? null
          : (VideoReclaimPhase phase, int done, int total) => onProgress((
              stage: switch (phase) {
                VideoReclaimPhase.reclaiming =>
                  VideoLibraryDeleteStage.cleaningUp,
                VideoReclaimPhase.compacting =>
                  VideoLibraryDeleteStage.compacting,
              },
              done: done,
              total: total,
            )),
    );
  } on VideoBooksDeleteException catch (e) {
    // 部分失败：成功的那些已删完、回收完（仓库层把尾活跑完才抛）；失败的逐条留痕。
    deleted = e.deletedCount;
    failed = e.failures;
    for (final VideoBookDeleteFailure failure in e.failures) {
      ErrorLogService.instance.log(
        'VideoLibraryDelete.deleteRow',
        failure.error,
        failure.stackTrace,
      );
    }
  }
  if (extraTombstones.isNotEmpty) {
    final Set<String> failedUids = <String>{
      for (final VideoBookDeleteFailure f in failed) f.bookUid,
    };
    try {
      await writeBlurayExtraDeletionTombstones(
        database,
        extraTombstones,
        deletedUids: <String>{
          for (final String uid in targetUids)
            if (!failedUids.contains(uid)) uid,
        },
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'VideoLibraryDelete.writeBlurayExtraTombstones',
        e,
        stack,
      );
    }
  }
  // 与同目录其余作品共用的特典留下了，但原来挂着的作品行已随删除级联掉：立刻重新索引，
  // 挂给留下的作品，不让它们在系列墙上各自成卡直到下次启动。
  if (plan != null && plan.keptSharedExtras.isNotEmpty) {
    await reindexLocalVideoSources(
      database,
      logSource: 'VideoLibraryDelete.rebindSharedExtras',
    );
  }
  return (deleted: deleted, failed: failed, localFiles: report);
}

/// 要删的这一集不是从配对设备下载的副本（[deleteDownloadedPeerVideoCopy] 拒删）。手里的行
/// 过时就会走到，是要告诉用户的结果，不是程序错误。
final class VideoNotDownloadedCopyException implements Exception {
  const VideoNotDownloadedCopyException(this.bookUid);

  final String bookUid;

  @override
  String toString() => '$bookUid is not a downloaded copy; its file was kept';
}

/// 「删除本机副本」：删掉 [bookUid] 这一集**从配对设备下载到本机的副本**（行 + 下载下来的
/// 文件与字幕），对端的原片不碰；合集成员行留着（`removeFromCollections: false`），这一集
/// 退回远端集。
///
/// 删之前按库里当前这一行重新核对它确实是下载副本（[isDownloadedPeerVideoCopy]），不是就
/// 抛 [VideoNotDownloadedCopyException]、一个字节都不动：调用方手里的行可能已经过时，而删错的是用户的原片
/// （BUG-6294）。这一集已不在库里时删 0 行。
Future<VideoLibraryDeleteResult> deleteDownloadedPeerVideoCopy({
  required VideoBookRepository repo,
  required FushiDatabase database,
  required VideoDownloadJobController? pipeline,
  required String bookUid,
  bool compactDatabase = true,
}) async {
  final VideoBookRow? current = await repo.getByBookUid(bookUid);
  if (current != null && !isDownloadedPeerVideoCopy(current)) {
    throw VideoNotDownloadedCopyException(bookUid);
  }
  return deleteVideoBooksWithDecision(
    repo: repo,
    database: database,
    pipeline: pipeline,
    bookUids: <String>[bookUid],
    decision: const DeleteDecision(
      scope: DeleteScope.keepLocalOnly,
      deleteLocalFiles: true,
    ),
    compactDatabase: compactDatabase,
    removeFromCollections: false,
  );
}

/// 删本机原件的前后挂钩（「删除条目 + 同时删除本地文件」与「删除文件，保留记录」共用
/// 同一对，顺序见库文档 ①②③④）：删前放句柄、把做种文件在下载后端标 skip，删后按归属
/// 对账下载任务。[onReport] 收逐条删除结果；[keepOtherFiles] 见
/// [reconcileVideoDownloadJobsAfterLocalDelete]。
LocalVideoFileDeleteHooks _localFileDeleteHooks({
  required FushiDatabase database,
  required VideoDownloadJobController? pipeline,
  required void Function(LocalFileDeleteReport report) onReport,
  bool keepOtherFiles = false,
}) => LocalVideoFileDeleteHooks(
  beforeDelete: (List<String> candidates) async {
    // ① 正握着这些文件的播放器先放句柄（Windows 上不放就是 errno 32）。
    await MediaHandleRegistry.instance.releaseHolding(candidates);
    // ② 还在做种的文件先在后端标 skip，种子才不会因缺文件被停掉。
    await prepareVideoDownloadJobsForLocalDelete(
      database: database,
      candidatePaths: candidates,
      pipeline: pipeline,
    );
  },
  afterDelete: (LocalFileDeleteReport result) async {
    onReport(result);
    if (result.removed.isEmpty) return;
    await reconcileVideoDownloadJobsAfterLocalDelete(
      database: database,
      deletedPaths: result.removedSet,
      pipeline: pipeline,
      keepOtherFiles: keepOtherFiles,
    );
    database.notifyVideoLibraryChanged();
  },
);

/// 「删除文件，保留记录与封面」（归档，用户 2026-12-17）的 UI / 控制通道统一入口：删掉
/// [bookUids] 的本机原件（含 sidecar 字幕），条目、封面、刮削资料、观看记录、统计与合集
/// 成员关系都留着，标成「已归档」。删的是一整部作品时，它名下的附属行（本地特典 / 下载
/// 整理出的附件）一起归档，与删除条目同一扩展口径（[videoWorkCompanionBookUids]）。
///
/// 删原件与「删除条目 + 同时删除本地文件」同一套判据、护栏与挂钩（[archiveVideoBooks]、
/// [_localFileDeleteHooks]）：先放句柄、做种文件先标 skip，删完对账下载任务——做种中的
/// 任务按同一条归属判据摘掉这些文件或整个作废。与删除条目不同的一点：任务整个作废时也只
/// 删任务，不删它带来的其余文件（CD、扫图、字幕……），归档只删视频。
///
/// 原盘以整张盘为单位（见 [archiveVideoBooks]）：[bookUids] 只含盘上一部分标题时不动这张
/// 盘、报 [VideoArchiveResult.inUse]。界面先用 `planVideoArchive` 把同盘的条目补齐、
/// 向用户说明后再调这里。
///
/// [syncMark] = 用户选了把「已归档」标记同步到其他设备（默认只在本机）：只同步标记，其他
/// 设备上的文件不删，仍有原件的设备照常显示和播放（`video_archive_sync.dart`）。
Future<VideoArchiveResult> archiveVideoBooksKeepingRecord({
  required FushiDatabase database,
  required VideoDownloadJobController? pipeline,
  required Iterable<String> bookUids,
  bool syncMark = false,
}) async {
  final List<String> requested = bookUids.toList(growable: false);
  final VideoArchiveResult result = await archiveVideoBooks(
    database: database,
    bookUids: <String>[
      ...requested,
      ...await videoWorkCompanionBookUids(database, requested),
    ],
    localFileHooks: _localFileDeleteHooks(
      database: database,
      pipeline: pipeline,
      onReport: (_) {},
      keepOtherFiles: true,
    ),
    shareMark: syncMark,
  );
  if (result.archived.isNotEmpty) database.notifyVideoLibraryChanged();
  return result;
}

/// 取消归档（手动）：只清标记，不碰文件——文件已经不在的条目随之回到「文件缺失」，
/// 点开照常提示重新导入 / 重选文件。返回清掉标记的条数。[syncMark] = 其他设备上同步来的
/// 「已归档」标记也一起取消（默认只清本机）。
Future<int> unarchiveVideoBooks({
  required FushiDatabase database,
  required Iterable<String> bookUids,
  bool syncMark = false,
}) async {
  final int changed = await database.clearVideoBooksArchived(
    bookUids,
    share: syncMark,
  );
  if (changed > 0) database.notifyVideoLibraryChanged();
  return changed;
}

/// 把一次归档的结果告诉用户：成功几部；没删干净而没归档的、还被同盘的条目 / 音乐库用着的、
/// 本机原件删除失败的如实提示。
void reportVideoArchiveResult(
  VideoArchiveResult result, {
  required String source,
}) {
  if (result.archived.isNotEmpty) {
    FushiToast.show(
      msg: t.video_archive_done(n: result.archived.length),
      severity: ToastSeverity.success,
    );
  }
  if (result.filesRemain.isNotEmpty) {
    FushiToast.show(
      msg: t.video_archive_files_remain(n: result.filesRemain.length),
      severity: ToastSeverity.warning,
    );
  }
  if (result.inUse.isNotEmpty) {
    FushiToast.show(
      msg: t.video_archive_in_use(n: result.inUse.length),
      severity: ToastSeverity.warning,
    );
  }
  reportLocalFileDeleteFailures(result.localFiles, source: source);
}

/// 把一次视频库删除的失败告诉用户（BUG-2754）：有行没删掉就弹 warning toast
/// 说清几条留在库里（逐条原因已在 [deleteVideoBooksWithDecision] 记进错误日志），
/// 再交给 [reportLocalFileDeleteFailures] 报本机原件的删除失败。全部成功时什么都
/// 不做——成功提示由调用方按自己的语境给。
void reportVideoLibraryDeleteFailures(
  VideoLibraryDeleteResult result, {
  required String source,
}) {
  if (result.failed.isNotEmpty) {
    FushiToast.show(
      msg: t.video_library_delete_rows_failed(n: result.failed.length),
      severity: ToastSeverity.warning,
    );
  }
  reportLocalFileDeleteFailures(result.localFiles, source: source);
}

/// 删这些视频攒下的统计（「同时删除统计数据」勾选的落地）。
///
/// 走 [FushiDatabase.deleteVideoStatisticsForIdentities]：**一个事务**里删
/// `study_segments`（唯一事实表）+「已看过区间」偏好 + legacy 的观看时长/字数行 +
/// 这些视频的查词/制卡计数，并按媒体身份与 title 两级立碑——不立碑的话下一轮聚合
/// 同步会把对端还留着的段整批灌回来（BUG-2215）。title 一次批量取（BUG-4748：原来
/// 逐条 getByBookUid + 逐条一个事务，上万条视频就是十几万次查询）。
///
/// `includeUnattributed: false`：只删挂在这些 `bookUid` 名下的行。同名视频的**无
/// 身份**遗留行留给统计页自己处置，删视频不该按标题连坐别人的历史。
///
/// best-effort：统计删失败不该拦住视频的删除（行还没删，用户重试即可），失败只记
/// 日志。整批一个事务 = 全有或全无，不会留下删了一半的统计。
Future<void> _deleteStatisticsForVideos({
  required VideoBookRepository repo,
  required FushiDatabase database,
  required Iterable<String> bookUids,
}) async {
  try {
    // title 必须在行还活着时取：墓碑与同名歧义复核都以它为判据。
    final List<VideoBookRow> rows = await repo.getByBookUids(bookUids);
    if (rows.isEmpty) return;
    await database.deleteVideoStatisticsForIdentities(<VideoStatisticsIdentity>[
      for (final VideoBookRow row in rows)
        (title: row.title, bookUid: row.bookUid),
    ]);
  } catch (e, stack) {
    ErrorLogService.instance.log(
      'VideoLibraryDelete.deleteStatistics',
      e,
      stack,
    );
  }
}
