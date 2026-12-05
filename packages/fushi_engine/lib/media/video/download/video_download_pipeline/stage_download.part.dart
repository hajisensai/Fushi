part of '../video_download_pipeline_service.dart';

/// `download` 阶段：经快照总线观察后端进度，下完把文件行落库，推进到 `organize`。
final class _DownloadStage extends _VideoDownloadStage {
  const _DownloadStage(super._pipeline);

  @override
  String get stage => VideoDownloadJobStage.download;

  @override
  Future<void> run(VideoDownloadJobRow job) async {
    _pipeline._ensureLeaseHeld();
    final VideoDownloadBackendBinding binding = await _pipeline._binding(job);
    final String hash = job.backendTaskId ?? job.torrentHash ?? '';
    if (hash.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The backend torrent id is missing',
      );
    }
    // 经快照总线读：本轮里同一后端只列一次，结果分给本轮各任务（面板订阅刚拉过
    // 的也直接复用）。
    final TorrentObservation observation = await _pipeline._snapshotHub.read(
      VideoDownloadPipelineService._snapshotBindingKey(job),
      () async => binding.backend,
      notBefore: _pipeline._drainRoundStartedAt,
    );
    final TorrentSnapshot? snapshot = observation[hash];
    _pipeline._ensureLeaseHeld();
    if (snapshot == null) {
      if (job.backendKind == QbConnectionConfig.backendEmbedded) {
        // The embedded engine can legitimately lose a task whose fast-resume
        // snapshot did not survive an unclean exit, so re-adding it is worth a
        // try. It consumes retry budget: a task that can never be held (full
        // disk, invalid torrent, a snapshot that never persists) must reach a
        // terminal state instead of re-enqueueing itself forever while the UI
        // shows an eternally "active" job.
        final int now = _pipeline._now().millisecondsSinceEpoch;
        await _pipeline._releaseLeaseWith(
          () => _pipeline.database.rewindVideoDownloadJobToEnqueue(
            jobId: job.jobId,
            workerId: _pipeline.workerId,
            error: videoDownloadMissingBackendTaskError,
            nowAt: now,
            nextAttemptAt: now + _pipeline.pollInterval.inMilliseconds,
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
      final int now = _pipeline._now().millisecondsSinceEpoch;
      _pipeline._ensureLeaseHeld();
      await _pipeline.database.updateVideoDownloadJob(
        job.jobId,
        VideoDownloadJobsCompanion(
          stageProgress: Value<double>(snapshot.progress.clamp(0, 1)),
          observedSavePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(snapshot.savePath),
          ),
          updatedAt: Value<int>(now),
        ),
      );
      await _pipeline
          ._stagesFor(job)
          .afterDownloadProgress(job, binding.backend, hash);
      _pipeline._ensureLeaseHeld();
      await _pipeline._releaseLeaseWith(
        () => _pipeline.database.releaseVideoDownloadJobClaim(
          jobId: job.jobId,
          workerId: _pipeline.workerId,
          nowAt: now,
          nextAttemptAt: now + _pipeline.pollInterval.inMilliseconds,
        ),
      );
      return;
    }
    final List<TorrentFileEntry> files = await binding.backend.listFiles(hash);
    _pipeline._ensureLeaseHeld();
    if (files.isEmpty) {
      throw const VideoDownloadBackendRejected('download has no visible files');
    }
    await _pipeline._ensureDownloadedFileRows(job, files);
    await _pipeline._advance(
      job,
      VideoDownloadJobStage.organize,
      observedSavePath: snapshot.savePath,
    );
  }
}
