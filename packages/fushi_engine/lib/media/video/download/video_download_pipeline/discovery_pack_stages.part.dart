part of '../video_download_pipeline_service.dart';

/// 按域的整包任务（书 / 有声书 / 游戏 / 漫画）：[DiscoveryImportOrganization] 与
/// [DownloadOnlyOrganization] 共用的整理——不重命名、不搬进受管视频来源，只把后端
/// 报告的文件解析成本机绝对路径并核对存在性 / 体积。这类内容没有字幕、不刮削。
abstract final class _DiscoveryPackStages extends _VideoDownloadFormStages {
  const _DiscoveryPackStages(super._pipeline, this.kind);

  /// 内容所属的发现域。
  final DiscoveryMediaKind kind;

  /// 整理落定之后的去向（进入库阶段 / 就地完成）。
  Future<void> _afterPackResolved(
    VideoDownloadJobRow job,
    VideoDownloadBackendBinding binding,
    String hash,
  );

  @override
  Future<void> organize(VideoDownloadJobRow job) async {
    final VideoDownloadBackendBinding binding = await _pipeline._binding(job);
    final String hash = job.backendTaskId ?? job.torrentHash ?? '';
    if (hash.isEmpty) {
      throw const VideoDownloadPipelineActionRequired('Torrent id is missing');
    }
    final List<VideoDownloadPathMapping> mappings = _pipeline
        ._effectivePathMappings(
          binding,
          observedSavePath: rootRegistry.tryResolveNullable(
            job.observedSavePath,
          ),
        );
    final ({VideoDownloadPathMapping mapping, String localPath}) saveRoot =
        await _pipeline._validateObservedSavePath(job, mappings);
    final List<TorrentFileEntry> backendFiles = await binding.backend.listFiles(
      hash,
    );
    _pipeline._ensureLeaseHeld();
    if (backendFiles.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The download has no visible files',
      );
    }
    await _pipeline._recordBackendFileRows(job, backendFiles, downloaded: true);
    final Map<int, TorrentFileEntry> byIndex = <int, TorrentFileEntry>{
      for (final TorrentFileEntry file in backendFiles) file.index: file,
    };
    final List<VideoDownloadJobFileRow> selectedRows =
        (await _pipeline.database.getVideoDownloadJobFiles(job.jobId))
            .where((VideoDownloadJobFileRow row) => row.selected)
            .toList(growable: false);
    if (selectedRows.isEmpty) {
      throw const VideoDownloadPipelineActionRequired(
        'The download task has no selected files',
      );
    }
    final int now = _pipeline._now().millisecondsSinceEpoch;
    await _pipeline._writeVerifiedFileRows((
      Map<int, VideoDownloadJobFilesCompanion> verified,
    ) async {
      for (final VideoDownloadJobFileRow row in selectedRows) {
        _pipeline._ensureLeaseHeld();
        final TorrentFileEntry? backendFile = row.backendFileIndex == null
            ? null
            : byIndex[row.backendFileIndex!];
        if (backendFile == null) {
          throw VideoDownloadPipelineActionRequired(
            'A selected torrent file is missing from the backend: '
            '${row.currentRelativePath}',
          );
        }
        final String? absolutePath =
            VideoDownloadPipelineService._resolveBackendFileLocalPath(
              remoteSavePath: rootRegistry.localPathOrEmpty(
                job.observedSavePath!,
              ),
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
        verified[row.id] = VideoDownloadJobFilesCompanion(
          currentRelativePath: Value<String>(backendFile.name),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(absolutePath),
          ),
          sizeBytes: Value<int?>(backendFile.size),
          status: const Value<String>(VideoDownloadJobFileStatus.organized),
          error: const Value<String?>(null),
          updatedAt: Value<int>(now),
        );
      }
    });
    await _afterPackResolved(job, binding, hash);
  }

  /// 没有字幕概念：直接进入库阶段（字幕策略在建任务时就强制为 none）。
  @override
  Future<void> installSubtitles(VideoDownloadJobRow job) =>
      _pipeline._advance(job, VideoDownloadJobStage.import);

  @override
  Future<void> scrape(VideoDownloadJobRow job) =>
      unreachableStage(job, VideoDownloadJobStage.scrape);
}

/// 只下载（[DownloadOnlyOrganization]）：整理落定后把种子从后端摘掉、让出同包的
/// torrent 槽位，正常完成任务，再通知宿主（例如孤立音频的有声书补救入口）。
final class _DownloadOnlyStages extends _DiscoveryPackStages {
  const _DownloadOnlyStages(super._pipeline, super.kind);

  @override
  Future<void> _afterPackResolved(
    VideoDownloadJobRow job,
    VideoDownloadBackendBinding binding,
    String hash,
  ) async {
    final TorrentBackend backend = binding.backend;
    if (!backend.capabilities.has(TorrentEngineFeature.removal) ||
        !await backend.removeTorrent(hash, deleteFiles: false)) {
      throw const VideoDownloadPipelineActionRequired(
        'The completed pack could not be detached from the download backend',
      );
    }
    _pipeline._ensureLeaseHeld();
    // 释放物理 torrent 所有权与唯一索引槽位；下载文件和历史任务仍保留，
    // 用户随后可以从同一 TMW Part 再挑另一本。
    await _pipeline.database.updateVideoDownloadJob(
      job.jobId,
      const VideoDownloadJobsCompanion(
        backendTaskId: Value<String?>(null),
        torrentHash: Value<String?>(null),
      ),
    );
    _pipeline._ensureLeaseHeld();
    await _pipeline._cleanup.complete(job);
  }

  /// 只下载任务完成后通知宿主（[_CleanupStage.complete] 在写完 completed 后调）。
  @override
  Future<void> afterCompleted(VideoDownloadJobRow job) =>
      _notifyDownloadOnlyCompleted(job);

  /// 整理阶段就完成了，不进入库阶段。
  @override
  Future<void> importMedia(VideoDownloadJobRow job) =>
      unreachableStage(job, VideoDownloadJobStage.import);

  Future<void> _notifyDownloadOnlyCompleted(VideoDownloadJobRow job) async {
    final Future<void> Function(DiscoveryMediaKind, List<String>)? hook =
        _pipeline.hooks.downloadOnlyCompleted.valueOrNull;
    if (hook == null) return;
    final List<VideoDownloadJobFileRow> rows = await _pipeline.database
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
}

/// 按域入库（[DiscoveryImportOrganization]）：整包绝对路径交给 [discoveryImporter]
/// （分类 → 需要时解压 → 各域既有导入原语），成功即完成任务。
final class _DiscoveryImportStages extends _DiscoveryPackStages {
  const _DiscoveryImportStages(super._pipeline, super.kind);

  @override
  Future<void> _afterPackResolved(
    VideoDownloadJobRow job,
    VideoDownloadBackendBinding binding,
    String hash,
  ) => _pipeline._advance(job, VideoDownloadJobStage.import);

  @override
  Future<void> importMedia(VideoDownloadJobRow job) async {
    final VideoDownloadDiscoveryImporter? importer =
        _pipeline.discoveryImporter;
    if (importer == null) {
      throw const VideoDownloadPipelineActionRequired(
        'Importing this content kind is not supported on this device',
      );
    }
    final List<VideoDownloadJobFileRow> rows = await _pipeline.database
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
    _pipeline._ensureLeaseHeld();
    final DiscoveryImportOutcome outcome;
    try {
      outcome = await importer(kind, paths);
    } on DiscoveryImportBlockedException catch (error) {
      // 分类不出/解压失败是内容问题，不是可重试的环境问题。
      throw VideoDownloadPipelineActionRequired(error.toString());
    }
    _pipeline._ensureLeaseHeld();
    fushiDebugPrint(
      '[manual-download] imported ${outcome.importedCount} item(s) '
      'as ${kind.name}${outcome.summary == null ? '' : ': ${outcome.summary}'}',
    );
    final int now = _pipeline._now().millisecondsSinceEpoch;
    // 非视频任务导入落库后把新建的作品键回写进 identityJson（#6293），
    // 让隐私锁在后续下载列表查询里能按归属而非标题认出它。
    if (outcome.importedKeys.isNotEmpty) {
      final String? updatedIdentity = withDownloadWorkOwnership(
        job.identityJson,
        outcome.importedKeys,
      );
      if (updatedIdentity != job.identityJson) {
        await _pipeline.database.updateVideoDownloadJob(
          job.jobId,
          VideoDownloadJobsCompanion(
            identityJson: Value<String?>(updatedIdentity),
            updatedAt: Value<int>(now),
          ),
        );
      }
    }
    // importedCount == 0（库里已有同一本）也算完成：文件就位、库里可见，用户
    // 无事可做。真正的失败在上面以异常表达。
    await _pipeline.database.writeVideoDownloadJobFiles(
      updates: <int, VideoDownloadJobFilesCompanion>{
        for (final VideoDownloadJobFileRow row in rows)
          if (row.selected && row.finalAbsolutePath != null)
            row.id: VideoDownloadJobFilesCompanion(
              status: const Value<String>(VideoDownloadJobFileStatus.imported),
              updatedAt: Value<int>(now),
            ),
      },
    );
    await _pipeline._cleanup.complete(job, completedAt: now);
  }
}
