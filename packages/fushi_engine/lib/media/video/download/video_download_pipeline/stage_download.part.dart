part of '../video_download_pipeline_service.dart';

/// `download` 阶段：经快照总线观察后端进度，下完把文件行落库，推进到 `organize`。
///
/// 边下边播（[VideoDownloadPipelineService.importWhileDownloading]）的请求也在这里、
/// 在本阶段持有的租约里处理：本轮开头取走挂着的请求，没下完就交形态策略提前整理 +
/// 入库（[_VideoDownloadFormStages.importWhileDownloading]），任务仍留在本阶段继续
/// 观察；请求被处理前已经下完的，回 [VideoDownloadEarlyImport.downloadFinished]，正常
/// 整理入库接手。被取走的请求无论本轮怎么结束都在这里结算。
final class _DownloadStage extends _VideoDownloadStage {
  const _DownloadStage(super._pipeline);

  @override
  String get stage => VideoDownloadJobStage.download;

  @override
  Future<void> run(VideoDownloadJobRow job) async {
    final Completer<VideoDownloadEarlyImport>? request = _pipeline
        ._takeEarlyImportRequest(job.jobId);
    try {
      await _observe(job, request);
    } catch (error) {
      if (request != null && !request.isCompleted) {
        request.completeError(error);
      }
      rethrow;
    } finally {
      if (request != null && !request.isCompleted) {
        request.completeError(
          const VideoDownloadPipelineActionRequired(
            'The torrent is not visible in its download backend right now; '
            'try again once it is downloading',
          ),
        );
      }
    }
  }

  Future<void> _observe(
    VideoDownloadJobRow job,
    Completer<VideoDownloadEarlyImport>? request,
  ) async {
    _pipeline._ensureLeaseHeld();
    final VideoDownloadBackendBinding binding = await _pipeline._binding(job);
    final String hash = job.backendTaskId ?? job.torrentHash ?? '';
    if (hash.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The backend torrent id is missing',
      );
    }
    // 经快照总线读：同一后端列一次，结果分给本轮各任务（面板订阅刚拉过的也直接
    // 复用），直到它旧过一个轮询间隔。
    final TorrentObservation observation = await _pipeline._snapshotHub.read(
      VideoDownloadPipelineService._snapshotBindingKey(job),
      () async => binding.backend,
      notBefore: _pipeline._reusableObservationSince,
    );
    final TorrentSnapshot? snapshot = observation[hash];
    _pipeline._ensureLeaseHeld();
    if (snapshot == null) {
      if (job.importedEarlyAt != null) {
        // 提前入库过的任务文件已改名进来源：重新投递会落回暂存目录、用原文件名，
        // 和库里那份拆开（见 [videoDownloadEarlyImportedTorrentLostError]）。
        throw const VideoDownloadPipelineActionRequired(
          videoDownloadEarlyImportedTorrentLostError,
        );
      }
      await _onMissing(job, binding.backend, hash);
      return;
    }
    // 看得见这颗种子：此前为找它记下的等待 / 重投（重试计数、lastError）一笔勾销。
    // 预算只该挡「连续丢失」，否则一个长时间下载里后端重启几次就会被累计判死。
    final bool recovered = job.attemptCount != 0 || job.lastError != null;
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
          attemptCount: recovered
              ? const Value<int>(0)
              : const Value<int>.absent(),
          lastError: recovered
              ? const Value<String?>(null)
              : const Value<String?>.absent(),
          updatedAt: Value<int>(now),
        ),
      );
      await _pipeline
          ._stagesFor(job)
          .afterDownloadProgress(job, binding.backend, hash);
      _pipeline._ensureLeaseHeld();
      if (request != null) {
        // 进度先落、再提前整理：整理会把种子挪进来源并记下新的保存位置，不能被
        // 上面那份挪动前的快照覆盖回去。
        await _importEarly(job, binding, hash, request);
      }
      await _pipeline._releaseLeaseWith(
        () => _pipeline.database.releaseVideoDownloadJobClaim(
          jobId: job.jobId,
          workerId: _pipeline.workerId,
          nowAt: _pipeline._now().millisecondsSinceEpoch,
          nextAttemptAt: now + _pipeline.pollInterval.inMilliseconds,
        ),
      );
      return;
    }
    // 请求还没轮到就下完了：不必再提前入库，正常整理入库接手。
    request?.complete(VideoDownloadEarlyImport.downloadFinished);
    final List<TorrentFileEntry> files = await binding.backend.listFiles(hash);
    _pipeline._ensureLeaseHeld();
    if (files.isEmpty) {
      throw const VideoDownloadBackendRejected('download has no visible files');
    }
    await _pipeline._recordBackendFileRows(job, files, downloaded: true);
    await _pipeline._advance(
      job,
      VideoDownloadJobStage.organize,
      observedSavePath: snapshot.savePath,
    );
  }

  /// 本轮列表里没有这颗种子：按后端对「在不在」的唯一判据
  /// （[TorrentBackend.torrentPresence]）分流，所有后端（内置引擎、`fushi_host`、外接
  /// qB）同一条规则，不按后端种类开特例（BUG-6278）。
  ///
  /// - 确证不在（[TorrentPresence.absent]）：回 enqueue，在同一个已校验身份的后端上
  ///   按 info hash 重新投递——数据还在原保存位置，引擎校验后接着下 / 直接判完成，
  ///   随后照常整理入库；后端其实还有它时投递按同 hash 认领。重投耗重试预算：引擎
  ///   永远留不住的任务（磁盘满、坏种子）要能落到终态，不能永远「进行中」。
  /// - 说不准（[TorrentPresence.unconfirmed]）：原地等，不重投、不计次数。
  /// - 刚出现（[TorrentPresence.present]，列表与点名之间加回来了）：下一轮照常观察。
  /// - 引擎里有、但不归本机（[TorrentPresence.heldElsewhere]）：交给人处理。
  ///
  /// 后端答不上来（[TorrentBackendUnreachable]）由管线统一按「等后端回来」处理。
  Future<void> _onMissing(
    VideoDownloadJobRow job,
    TorrentBackend backend,
    String hash,
  ) async {
    final TorrentPresence presence = await backend.torrentPresence(hash);
    _pipeline._ensureLeaseHeld();
    final int now = _pipeline._now().millisecondsSinceEpoch;
    switch (presence) {
      case TorrentPresence.absent:
        await _pipeline._releaseLeaseWith(
          () => _pipeline.database.rewindVideoDownloadJobToEnqueue(
            jobId: job.jobId,
            workerId: _pipeline.workerId,
            error: videoDownloadMissingBackendTaskError,
            nowAt: now,
            nextAttemptAt: now + _pipeline.pollInterval.inMilliseconds,
          ),
        );
      case TorrentPresence.unconfirmed:
        await _pipeline._waitForBackend(
          job,
          videoDownloadTorrentUnconfirmedError,
        );
      case TorrentPresence.present:
        await _pipeline._releaseLeaseWith(
          () => _pipeline.database.releaseVideoDownloadJobClaim(
            jobId: job.jobId,
            workerId: _pipeline.workerId,
            nowAt: now,
            nextAttemptAt: now + _pipeline.pollInterval.inMilliseconds,
          ),
        );
      case TorrentPresence.heldElsewhere:
        throw const VideoDownloadPipelineActionRequired(
          videoDownloadTorrentHeldElsewhereError,
        );
    }
  }

  /// 处理一次边下边播请求。失败只回给请求方，不让仍在正常下载的任务失败（任务照常
  /// 继续观察，用户可稍后再试）；租约丢失与原生库缺失照常往上抛。
  Future<void> _importEarly(
    VideoDownloadJobRow job,
    VideoDownloadBackendBinding binding,
    String hash,
    Completer<VideoDownloadEarlyImport> request,
  ) async {
    try {
      final List<TorrentFileEntry> files = await binding.backend.listFiles(
        hash,
      );
      _pipeline._ensureLeaseHeld();
      if (files.isEmpty) {
        // 磁力刚加、元数据还没解析出文件：什么都不动，等元数据就绪再试。
        throw const VideoDownloadPipelineActionRequired(
          'The torrent metadata is not ready yet; try again once its files '
          'are listed',
        );
      }
      // 本轮刚落的观察（保存位置、进度）要带进整理：重读一次行。
      final VideoDownloadJobRow current =
          await _pipeline.database.getVideoDownloadJob(job.jobId) ??
          (throw const VideoDownloadLeaseLost());
      // 提前入库标记由整理那一步在种子挪进来源时写下（入库失败也已记着）。
      await _pipeline
          ._stagesFor(current)
          .importWhileDownloading(current, binding, hash, files);
      _pipeline._ensureLeaseHeld();
      request.complete(VideoDownloadEarlyImport.imported);
    } on VideoDownloadLeaseLost {
      rethrow;
    } on NativeLibraryUnavailableError {
      rethrow;
    } on Object catch (error, stack) {
      engineLog.log(
        'VideoDownloadPipeline',
        'Job ${job.jobId}: import while downloading failed: $error',
        stack,
      );
      request.completeError(error, stack);
    }
  }
}
