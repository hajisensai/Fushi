part of '../video_download_pipeline_service.dart';

/// `enqueue` 阶段：解析种子载荷、判同包重复 / 孤儿接管、投递给下载后端，推进到 `download`。
final class _EnqueueStage extends _VideoDownloadStage {
  const _EnqueueStage(super._pipeline);

  @override
  String get stage => VideoDownloadJobStage.enqueue;

  @override
  Future<void> run(VideoDownloadJobRow job) async {
    _pipeline._ensureLeaseHeld();
    final VideoDownloadBackendBinding binding = await _pipeline._binding(job);
    // 回执已持久化但检查点没完成（失败 / 重启）：重做检查点即可。
    // 不拿候选 hash 认领，未完成过交接的选择性任务仍走下方拒绝接管路径。
    final String? accepted = job.backendTaskId?.trim();
    final DownloadEmbeddedCheckpoint? checkpoint =
        _pipeline.hooks.embeddedCheckpoint.valueOrNull;
    if (checkpoint != null && accepted != null && accepted.isNotEmpty) {
      final TorrentSnapshot? held = await findTorrentByHash(
        binding.backend,
        accepted,
      );
      _pipeline._ensureLeaseHeld();
      if (held != null) {
        await _finishHandoff(job, accepted, checkpoint);
        return;
      }
      await _updateHandle(job, null);
    }
    final String category = job.category ?? '';
    if (category.isEmpty || !await binding.backend.prepareCategory(category)) {
      throw const VideoDownloadBackendRejected(
        'download category is unavailable',
      );
    }
    _pipeline._ensureLeaseHeld();
    final TorrentAddPayload payload = await _resolvePayload(job);
    _pipeline._ensureLeaseHeld();
    final String? hash = (payload.torrentId ?? job.torrentHash)?.toLowerCase();
    if (hash == null || hash.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The selected torrent has no verifiable info hash',
      );
    }
    final VideoDownloadJobRow? duplicate = await _pipeline.database
        .findVideoDownloadJobByFingerprintAndTorrentHash(job.fingerprint, hash);
    // 先判孤儿接管（BUG-2755）：持有者停在 failed / needsAttention 且目标来源已
    // 失效时永远不会让出槽位，同包排队等它只会卡死。
    if (duplicate != null &&
        duplicate.jobId != job.jobId &&
        !await _supersedeOrphanedDuplicate(duplicate, job)) {
      if (VideoDownloadPipelineService._releasesPackSlot(job) &&
          VideoDownloadPipelineService._releasesPackSlot(duplicate)) {
        // 同包的上一卷还没下完：排队等它完成让出 torrent，不算失败、不耗重试
        // 预算。持有者被暂停/出错时也继续等——用户恢复、重试或删掉它之后这里
        // 自动接手。
        final int now = _pipeline._now().millisecondsSinceEpoch;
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
      throw VideoDownloadPipelineActionRequired(
        'This torrent is already managed by job ${duplicate.jobId}',
      );
    }
    _pipeline._ensureLeaseHeld();
    // BUG-2755：受管任务直接下载进目标来源的暂存目录，不再先落全局下载根。
    final String? savePath = await _incomingSavePath(job, binding, category);
    _pipeline._ensureLeaseHeld();
    // Persist the exact hash before the enqueue side effect.
    await _pipeline.database.updateVideoDownloadJob(
      job.jobId,
      VideoDownloadJobsCompanion(torrentHash: Value<String?>(hash)),
    );
    _pipeline._ensureLeaseHeld();
    final List<VideoDownloadJobFileRow> persistedFiles = await _pipeline
        .database
        .getVideoDownloadJobFiles(job.jobId);
    _pipeline._ensureLeaseHeld();
    if (hasUserVideoDownloadFileSelection(persistedFiles)) {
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
      _pipeline._ensureLeaseHeld();
      if (!added) {
        final TorrentSnapshot? present = await findTorrentByHash(
          binding.backend,
          hash,
        );
        _pipeline._ensureLeaseHeld();
        if (present == null) {
          throw const VideoDownloadBackendRejected(
            'download backend rejected the torrent',
          );
        }
      }
      // 整颗重新投递会让后端丢掉此前写的特典 skip 优先级：下一轮观察重新写。
      _pipeline._stagesFor(job).afterTorrentReadded(job.jobId);
    }
    // 先把后端接受回执与任务绑定起来。即使检查点失败，用户也能暂停或移除
    // 已经在下载的种子。没有检查点时由下面的阶段 CAS 一次完成两项写入。
    if (checkpoint != null) await _updateHandle(job, hash);
    await _finishHandoff(job, hash, checkpoint);
  }

  Future<void> _updateHandle(VideoDownloadJobRow job, String? hash) async {
    await _pipeline.database.transaction(() async {
      final VideoDownloadJobRow? current = await _pipeline.database
          .getVideoDownloadJob(job.jobId);
      _pipeline._ensureLeaseHeld();
      if (current == null ||
          current.lifecycle != VideoDownloadJobLifecycle.active ||
          current.stage != VideoDownloadJobStage.enqueue ||
          current.claimedBy != _pipeline.workerId) {
        throw const VideoDownloadLeaseLost();
      }
      await _pipeline.database.updateVideoDownloadJob(
        job.jobId,
        VideoDownloadJobsCompanion(backendTaskId: Value<String?>(hash)),
      );
    });
    _pipeline._ensureLeaseHeld();
  }

  Future<void> _finishHandoff(
    VideoDownloadJobRow job,
    String hash,
    DownloadEmbeddedCheckpoint? checkpoint,
  ) async {
    if (checkpoint != null) {
      await checkpoint(job);
      _pipeline._ensureLeaseHeld();
    }
    await _pipeline._advance(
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
    if (!await _pipeline._isOrphanedFromSource(duplicate)) return false;

    _pipeline._ensureLeaseHeld();
    final bool superseded = await _pipeline.database.supersedeVideoDownloadJob(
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
    if (!job.organization.usesManagedSource) return null;
    final int? sourceId = job.targetSourceId;
    if (sourceId == null) return null;
    final MediaSourceRow? source = await _pipeline.database.getMediaSourceById(
      sourceId,
    );
    if (!isUsableManagedVideoSource(source)) return null;
    final String local = p.normalize(
      p.absolute(sourceIncomingCategoryPath(source!.rootPath, category)),
    );
    if (binding.pathMappings.isEmpty) return local;
    return VideoDownloadPipelineService._mappingForLocalPath(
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
    _pipeline._ensureLeaseHeld();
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

    _pipeline._ensureLeaseHeld();
    if (!added) {
      throw const VideoDownloadBackendRejected(
        'download backend rejected the paused torrent',
      );
    }
    try {
      await _pipeline._applyPersistedFileSelection(
        job: job,
        backend: backend,
        torrentId: torrentId,
      );
    } on Object {
      if (backend.capabilities.has(TorrentEngineFeature.removal)) {
        await backend.removeTorrent(torrentId, deleteFiles: false);
        _pipeline._ensureLeaseHeld();
      }
      rethrow;
    }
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
    final TorrentAddPayload payload = await _pipeline.resourceRegistry
        .resolveSelection(
          selection: VideoResourceSelection(
            providerId: job.resourceProvider,
            remoteId: job.selectedResourceId,
            title: job.resourceTitle ?? job.title,
          ),
          request: VideoResourceSearchRequest(
            media: _pipeline._mediaReference(job),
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
    await _pipeline.database.updateVideoDownloadJob(
      job.jobId,
      VideoDownloadJobsCompanion(magnetUri: Value<String?>(magnetUri)),
    );
  }

  /// 读取 `<manualTorrentDirectory>/<jobId>.torrent` 并复核 info hash。
  Future<TorrentAddPayload> _resolveManualMetainfoPayload(
    VideoDownloadJobRow job,
  ) async {
    final Directory? directory = _pipeline.manualTorrentDirectory;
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
}
