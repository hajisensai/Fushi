part of '../video_download_pipeline_service.dart';

/// 下载管线里按内容形态（[VideoDownloadOrganization]）分派的那几段处理。
///
/// 管线本体（[VideoDownloadPipelineService]）只管租约、调度、入队 / 观察下载这些与
/// 形态无关的阶段；整理、字幕、入库、刮削，以及下载中途 / 启动补救里只对某种形态
/// 有意义的动作，全部经 [VideoDownloadPipelineService._stagesFor] 交给这里的子类。
/// 新增一种形态 = 加一个子类，再在 [VideoDownloadOrganization] 里加一个变体；
/// `_stagesFor` 的穷尽 `switch` 会指出漏接的地方。
///
/// 形态到达不了的阶段（例如只下载任务在整理阶段就结束、永远不进入库阶段）由
/// [unreachableStage] 报成需要处理，而不是静默套用别的形态的逻辑。
sealed class _VideoDownloadFormStages {
  const _VideoDownloadFormStages(this._pipeline);

  final VideoDownloadPipelineService _pipeline;

  /// `organize` 阶段：把后端报告的文件落到这种形态的最终位置。
  Future<void> organize(VideoDownloadJobRow job);

  /// `subtitle` 阶段。
  Future<void> installSubtitles(VideoDownloadJobRow job);

  /// `import` 阶段。
  Future<void> importMedia(VideoDownloadJobRow job);

  /// `scrape` 阶段。
  Future<void> scrape(VideoDownloadJobRow job);

  /// 下载阶段每轮观察到进度后调用（受管视频按偏好自动跳过特典）。
  Future<void> afterDownloadProgress(
    VideoDownloadJobRow job,
    TorrentBackend backend,
    String hash,
  ) async {}

  /// 边下边播（[VideoDownloadPipelineService.importWhileDownloading]）：下载途中、在
  /// 下载阶段的租约里，把后端已解析出的 [files] 提前整理进最终位置并入库。不推进
  /// 阶段、不配字幕、不刮削。只有受管视频有这条路（判据
  /// [videoDownloadJobCanImportWhileDownloading]），其余形态报需处理。
  Future<void> importWhileDownloading(
    VideoDownloadJobRow job,
    VideoDownloadBackendBinding binding,
    String hash,
    List<TorrentFileEntry> files,
  ) async => throw VideoDownloadPipelineActionRequired(
    'Play while downloading does not apply to '
    '${job.organization.stored} tasks',
  );

  /// 任务经 [_CleanupStage.complete] 写成 completed 之后调用（只下载任务通知宿主）。
  Future<void> afterCompleted(VideoDownloadJobRow job) async {}

  /// 整颗种子被重新投递给后端之后调用（后端会丢掉此前写的文件优先级）。
  void afterTorrentReadded(String jobId) {}

  /// 启动补救：把滞留在原位的随发布外挂件搬到视频旁，返回搬动的个数。
  Future<int> repairStrandedCompanions(
    VideoDownloadJobRow job,
    List<String> movedFrom,
  ) async => 0;

  /// 启动补救：把已入库任务随发布的纯音频补交给音乐库，返回是否交出了。
  Future<bool> replayReleaseAudioHandOff(VideoDownloadJobRow job) async =>
      false;

  /// 这种形态走不到 [stage]：任务行被改坏或来自不认识的版本，交给用户处理。
  Never unreachableStage(VideoDownloadJobRow job, String stage) =>
      throw VideoDownloadPipelineActionRequired(
        'Download stage $stage does not apply to '
        '${job.organization.stored} tasks',
      );
}
