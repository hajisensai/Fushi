part of '../video_download_pipeline_service.dart';

/// 下载管线的阶段处理器：任务行 `stage` 列的每个取值一个。
///
/// 管线本体只管租约、调度与共享基础设施；[VideoDownloadPipelineService._processWithLease]
/// 按 `stage` 列查登记表（[_VideoDownloadStage.registry]）分派，不再自己 `switch`。
/// 与内容形态无关的阶段（入队、观察下载）整段写在处理器里；与形态有关的阶段
/// （materialize / 字幕 / 入库 / 刮削）由处理器再交给形态策略
/// （[_VideoDownloadFormStages]，按 [VideoDownloadOrganization] 分派）。
///
/// 阶段走到终点不在各处自己写 completed：一律经 [_CleanupStage.complete]。
sealed class _VideoDownloadStage {
  const _VideoDownloadStage(this._pipeline);

  final VideoDownloadPipelineService _pipeline;

  /// 本处理器负责的 `stage` 列取值（[VideoDownloadJobStage]）。
  String get stage;

  /// 在持有租约的前提下推进 [job] 一步：推进到下一阶段、释放领取等下一轮、完成，或
  /// 抛出（由管线按可重试 / 需处理分流）。
  Future<void> run(VideoDownloadJobRow job);

  /// 登记表：`stage` 列取值 → 处理器。必须恰好覆盖 [VideoDownloadJobStage.values]
  /// （漏登记或重复登记是编程错误，构造服务时就抛）。
  static Map<String, _VideoDownloadStage> registry(
    VideoDownloadPipelineService pipeline,
  ) {
    final List<_VideoDownloadStage> stages = <_VideoDownloadStage>[
      _EnqueueStage(pipeline),
      _DownloadStage(pipeline),
      _MaterializeStage(pipeline),
      _SubtitleStage(pipeline),
      _ImportStage(pipeline),
      _ScrapeStage(pipeline),
    ];
    final Map<String, _VideoDownloadStage> byStage =
        <String, _VideoDownloadStage>{
          for (final _VideoDownloadStage stage in stages) stage.stage: stage,
        };
    final Set<String> expected = VideoDownloadJobStage.values.toSet();
    if (byStage.length != stages.length ||
        !byStage.keys.toSet().containsAll(expected) ||
        !expected.containsAll(byStage.keys)) {
      throw StateError(
        'download stage registry ${byStage.keys.toList()} does not match '
        '${VideoDownloadJobStage.values}',
      );
    }
    return Map<String, _VideoDownloadStage>.unmodifiable(byStage);
  }
}

/// `organize` 阶段（materialize）：形态策略把后端报告的文件落到最终位置，受管视频与
/// 旧计划同时认定并落库发布载荷形态（[ReleasePayload]），推进到 `subtitle`。
final class _MaterializeStage extends _VideoDownloadStage {
  const _MaterializeStage(super._pipeline);

  @override
  String get stage => VideoDownloadJobStage.organize;

  @override
  Future<void> run(VideoDownloadJobRow job) {
    _pipeline._ensureLeaseHeld();
    return _pipeline._stagesFor(job).organize(job);
  }
}

/// `subtitle` 阶段：形态策略配字幕，推进到 `import`。
final class _SubtitleStage extends _VideoDownloadStage {
  const _SubtitleStage(super._pipeline);

  @override
  String get stage => VideoDownloadJobStage.subtitle;

  @override
  Future<void> run(VideoDownloadJobRow job) {
    _pipeline._ensureLeaseHeld();
    return _pipeline._stagesFor(job).installSubtitles(job);
  }
}

/// `import` 阶段：形态策略入库，推进到 `scrape` 或完成。
final class _ImportStage extends _VideoDownloadStage {
  const _ImportStage(super._pipeline);

  @override
  String get stage => VideoDownloadJobStage.import;

  @override
  Future<void> run(VideoDownloadJobRow job) {
    _pipeline._ensureLeaseHeld();
    return _pipeline._stagesFor(job).importMedia(job);
  }
}

/// `scrape` 阶段：形态策略按确认身份刮削，完成。
final class _ScrapeStage extends _VideoDownloadStage {
  const _ScrapeStage(super._pipeline);

  @override
  String get stage => VideoDownloadJobStage.scrape;

  @override
  Future<void> run(VideoDownloadJobRow job) {
    _pipeline._ensureLeaseHeld();
    return _pipeline._stagesFor(job).scrape(job);
  }
}

/// 收尾：任务走到终点的唯一出口。释放租约并写 completed，再交形态策略做完成后的事
/// （[_VideoDownloadFormStages.afterCompleted]，如只下载任务通知宿主）。不是落库阶段：
/// 完成态由 `lifecycle` 表达，`stage` 停在走到终点的那一阶段。
final class _CleanupStage {
  const _CleanupStage(this._pipeline);

  final VideoDownloadPipelineService _pipeline;

  Future<void> complete(VideoDownloadJobRow job, {int? completedAt}) async {
    await _pipeline._releaseLeaseWith(
      () => _pipeline.database.completeVideoDownloadJob(
        jobId: job.jobId,
        workerId: _pipeline.workerId,
        completedAt: completedAt ?? _pipeline._now().millisecondsSinceEpoch,
      ),
    );
    await _pipeline._stagesFor(job).afterCompleted(job);
  }
}
