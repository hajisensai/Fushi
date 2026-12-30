part of '../video_download_pipeline_service.dart';

/// v78 之前的 JSON 计划导入的任务（[LegacyVideoOrganization]）：原地核对文件、
/// 只装导入时带来的暂存字幕、原地入库（裸标题合集），不改名、不搬存储、不刮削。
final class _LegacyVideoStages extends _VideoDownloadFormStages {
  _LegacyVideoStages(super._pipeline);

  @override
  Future<void> organize(VideoDownloadJobRow job) =>
      _reconcileLegacyDownload(job);

  @override
  Future<void> installSubtitles(VideoDownloadJobRow job) =>
      _installLegacyStagedSubtitles(job);

  @override
  Future<void> importMedia(VideoDownloadJobRow job) => _pipeline._importer
      .importOrganizedVideos(job, const _OrganizedVideoImportScope.legacy());

  /// 旧计划入库即完成（入库阶段不进刮削）。
  @override
  Future<void> scrape(VideoDownloadJobRow job) =>
      unreachableStage(job, VideoDownloadJobStage.scrape);

  /// Reconciles a pre-v78 plan against its original backend location. Legacy
  /// plans deliberately never rename files or move torrent storage: the old
  /// JSON workflow imported in-place and could be seeding from arbitrary
  /// paths outside a managed source.
  Future<void> _reconcileLegacyDownload(VideoDownloadJobRow job) async {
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
        'The legacy torrent has no visible files',
      );
    }
    await _pipeline._recordBackendFileRows(job, backendFiles, downloaded: true);
    final Map<int, TorrentFileEntry> byIndex = <int, TorrentFileEntry>{
      for (final TorrentFileEntry file in backendFiles) file.index: file,
    };
    final List<VideoDownloadJobFileRow> rows = await _pipeline.database
        .getVideoDownloadJobFiles(job.jobId);
    int videoCount = 0;
    final int now = _pipeline._now().millisecondsSinceEpoch;
    await _pipeline._writeVerifiedFileRows((
      Map<int, VideoDownloadJobFilesCompanion> verified,
    ) async {
      for (final VideoDownloadJobFileRow row in rows) {
        _pipeline._ensureLeaseHeld();
        final TorrentFileEntry? backendFile = row.backendFileIndex == null
            ? null
            : byIndex[row.backendFileIndex!];
        if (backendFile == null) continue;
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
            'Legacy backend file is outside the observed save path: '
            '${backendFile.name}',
          );
        }
        final File localFile = File(absolutePath);
        if (!await localFile.exists()) {
          throw VideoDownloadPipelineActionRequired(
            'Legacy backend file is not accessible on this device: '
            '${backendFile.name}',
          );
        }
        if (backendFile.size > 0 &&
            await localFile.length() != backendFile.size) {
          throw VideoDownloadPipelineActionRequired(
            'Legacy backend file size does not match: ${backendFile.name}',
          );
        }
        final bool isVideo = VideoDownloadPipelineService._isVideoFile(
          backendFile.name,
        );
        final VideoNameInfo parsed = parseVideoFilename(
          p.basename(backendFile.name),
        );
        verified[row.id] = VideoDownloadJobFilesCompanion(
          currentRelativePath: Value<String>(backendFile.name),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(absolutePath),
          ),
          kind: Value<String>(isVideo ? 'video' : 'other'),
          season: Value<int?>(parsed.presumedSeason),
          episode: Value<int?>(parsed.episode),
          sizeBytes: Value<int?>(backendFile.size),
          status: Value<String>(
            isVideo
                ? VideoDownloadJobFileStatus.organized
                : VideoDownloadJobFileStatus.skipped,
          ),
          error: const Value<String?>(null),
          updatedAt: Value<int>(now),
        );
        if (isVideo) videoCount++;
      }
    });
    if (videoCount == 0) {
      throw const VideoDownloadPipelineActionRequired(
        'The legacy torrent has no supported video files',
      );
    }
    // 发布载荷形态（materialize）：旧计划原地核对，没有整理计划，按视频个数认。
    await _pipeline.database.updateVideoDownloadJob(
      job.jobId,
      VideoDownloadJobsCompanion(
        releasePayload: Value<String?>(
          ReleasePayload.ofLegacyVideoCount(
            movie: job.mediaKind == VideoMetadataMediaKind.movie.name,
            videoCount: videoCount,
          ).stored,
        ),
        updatedAt: Value<int>(now),
      ),
    );
    _pipeline._ensureLeaseHeld();
    await _pipeline._advance(job, VideoDownloadJobStage.subtitle);
  }

  /// Copies old JSON-plan subtitle staging files without consuming them.
  /// This mirrors the pre-v78 workflow: a video that already has any sidecar
  /// is left untouched, because that sidecar may have been placed or edited by
  /// the user outside Fushi.
  ///
  /// 暂存件是字幕原稿：旧版在视频真正下完那一轮才对轴（计划的
  /// `subtitleAlignPending`），所以这里与管线自己下的字幕同一条规则——装了对齐器
  /// 就按视频对轴再落盘（[VideoDownloadPipelineService._sidecarBytes]）。
  Future<void> _installLegacyStagedSubtitles(VideoDownloadJobRow job) async {
    final VideoDownloadSubtitlePolicy policy =
        VideoDownloadSubtitlePolicy.values.asNameMap()[job.subtitlePolicy] ??
        VideoDownloadSubtitlePolicy.bestEffort;
    if (policy == VideoDownloadSubtitlePolicy.none) {
      await _pipeline._advance(job, VideoDownloadJobStage.import);
      return;
    }
    final List<VideoDownloadJobFileRow> videos =
        (await _pipeline.database.getVideoDownloadJobFiles(job.jobId))
            .where(
              (VideoDownloadJobFileRow row) =>
                  row.kind == 'video' && row.finalAbsolutePath != null,
            )
            .toList()
          ..sort(VideoDownloadPipelineService._compareJobFiles);
    final List<VideoDownloadJobSubtitleRow> subtitles = await _pipeline.database
        .getVideoDownloadJobSubtitles(job.jobId);
    bool installed = false;
    for (final VideoDownloadJobSubtitleRow subtitle in subtitles) {
      _pipeline._ensureLeaseHeld();
      if (subtitle.status == VideoDownloadJobSubtitleStatus.placed &&
          subtitle.finalPath != null &&
          await File(
            rootRegistry.localPathOrEmpty(subtitle.finalPath!),
          ).exists()) {
        installed = true;
        continue;
      }
      if (subtitle.status == VideoDownloadJobSubtitleStatus.skipped) continue;
      final VideoDownloadJobFileRow? video = _matchLegacySubtitleVideo(
        subtitle,
        videos,
      );
      final String? stagedPath = rootRegistry.tryResolveNullable(
        subtitle.stagedPath,
      );
      if (video == null || stagedPath == null || stagedPath.trim().isEmpty) {
        await _markLegacySubtitleUnavailable(
          subtitle,
          video,
          'Legacy subtitle could not be paired to a video file',
        );
        if (policy == VideoDownloadSubtitlePolicy.required) {
          throw const VideoDownloadPipelineActionRequired(
            'A required legacy subtitle could not be paired to a video file',
          );
        }
        continue;
      }
      final File staged = File(stagedPath);
      if (!await staged.exists()) {
        await _markLegacySubtitleUnavailable(
          subtitle,
          video,
          'Legacy subtitle staging file is no longer accessible',
        );
        if (policy == VideoDownloadSubtitlePolicy.required) {
          throw const VideoDownloadPipelineActionRequired(
            'A required legacy subtitle staging file is unavailable',
          );
        }
        continue;
      }
      final String videoPath = rootRegistry.localPathOrEmpty(
        video.finalAbsolutePath!,
      );
      final String? existingSidecar = await _firstSidecarPath(videoPath);
      if (existingSidecar != null) {
        final bool sameContent = await _isSidecarOfStaged(
          staged,
          File(existingSidecar),
        );
        await _pipeline.database.updateVideoDownloadJobSubtitle(
          subtitle.subtitleId,
          VideoDownloadJobSubtitlesCompanion(
            jobFileId: Value<int?>(video.id),
            finalPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(
                sameContent ? existingSidecar : null,
              ),
            ),
            status: Value<String>(
              sameContent
                  ? VideoDownloadJobSubtitleStatus.placed
                  : VideoDownloadJobSubtitleStatus.skipped,
            ),
            error: Value<String?>(
              sameContent
                  ? null
                  : 'A sidecar already exists; the legacy staging file was kept',
            ),
            updatedAt: Value<int>(_pipeline._now().millisecondsSinceEpoch),
          ),
        );
        if (sameContent) installed = true;
        continue;
      }
      final String extension =
          VideoDownloadPipelineService._safeSubtitleExtension(
            subtitle.originalFileName ?? stagedPath,
          );
      final String language = subtitle.language?.trim() ?? '';
      final String languageSegment = language.isEmpty ? '' : '.$language';
      final String targetPath = p.join(
        p.dirname(videoPath),
        '${p.basenameWithoutExtension(videoPath)}$languageSegment$extension',
      );
      final File target = File(targetPath);
      if (await target.exists()) {
        await _pipeline.database.updateVideoDownloadJobSubtitle(
          subtitle.subtitleId,
          VideoDownloadJobSubtitlesCompanion(
            jobFileId: Value<int?>(video.id),
            status: const Value<String>(VideoDownloadJobSubtitleStatus.skipped),
            error: const Value<String?>(
              'The subtitle target already exists; nothing was overwritten',
            ),
            updatedAt: Value<int>(_pipeline._now().millisecondsSinceEpoch),
          ),
        );
        continue;
      }
      final String tempPath = '$targetPath.${job.jobId}.legacy-copy.tmp';
      final File temp = File(tempPath);
      if (await temp.exists()) await temp.delete();
      await target.parent.create(recursive: true);
      await temp.writeAsBytes(
        await _pipeline._sidecarBytes(
          await staged.readAsBytes(),
          videoPath: videoPath,
          initialTarget: targetPath,
        ),
        flush: true,
      );
      _pipeline._ensureLeaseHeld();
      if (await target.exists()) {
        await temp.delete();
        await _pipeline.database.updateVideoDownloadJobSubtitle(
          subtitle.subtitleId,
          VideoDownloadJobSubtitlesCompanion(
            jobFileId: Value<int?>(video.id),
            status: const Value<String>(VideoDownloadJobSubtitleStatus.skipped),
            error: const Value<String?>(
              'The subtitle target changed while copying; nothing was overwritten',
            ),
            updatedAt: Value<int>(_pipeline._now().millisecondsSinceEpoch),
          ),
        );
        continue;
      }
      await temp.rename(target.path);
      await _pipeline.database.updateVideoDownloadJobSubtitle(
        subtitle.subtitleId,
        VideoDownloadJobSubtitlesCompanion(
          jobFileId: Value<int?>(video.id),
          finalPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(target.path),
          ),
          status: const Value<String>(VideoDownloadJobSubtitleStatus.placed),
          error: const Value<String?>(null),
          updatedAt: Value<int>(_pipeline._now().millisecondsSinceEpoch),
        ),
      );
      installed = true;
    }
    if (policy == VideoDownloadSubtitlePolicy.required && !installed) {
      throw const VideoDownloadPipelineActionRequired(
        'Required legacy subtitles could not be installed',
      );
    }
    await _pipeline._advance(job, VideoDownloadJobStage.import);
  }

  Future<void> _markLegacySubtitleUnavailable(
    VideoDownloadJobSubtitleRow subtitle,
    VideoDownloadJobFileRow? video,
    String error,
  ) => _pipeline.database.updateVideoDownloadJobSubtitle(
    subtitle.subtitleId,
    VideoDownloadJobSubtitlesCompanion(
      jobFileId: Value<int?>(video?.id),
      status: const Value<String>(VideoDownloadJobSubtitleStatus.unavailable),
      error: Value<String?>(error),
      updatedAt: Value<int>(_pipeline._now().millisecondsSinceEpoch),
    ),
  );

  static VideoDownloadJobFileRow? _matchLegacySubtitleVideo(
    VideoDownloadJobSubtitleRow subtitle,
    List<VideoDownloadJobFileRow> videos,
  ) {
    if (subtitle.jobFileId != null) {
      for (final VideoDownloadJobFileRow video in videos) {
        if (video.id == subtitle.jobFileId) return video;
      }
    }
    if (subtitle.episode != null) {
      for (final VideoDownloadJobFileRow video in videos) {
        if (video.episode == subtitle.episode &&
            (subtitle.season == null || video.season == subtitle.season)) {
          return video;
        }
      }
    }
    if (videos.length == 1 &&
        (subtitle.episode == null || videos.single.episode == null)) {
      return videos.single;
    }
    return null;
  }

  static Future<String?> _firstSidecarPath(String videoPath) async {
    final Directory directory = Directory(p.dirname(videoPath));
    if (!await directory.exists()) return null;
    final List<String> names = <String>[];
    await for (final FileSystemEntity entity in directory.list(
      followLinks: false,
    )) {
      if (entity is File) names.add(p.basename(entity.path));
    }
    final List<String> sidecars = listSidecarSubtitles(
      p.basenameWithoutExtension(videoPath),
      names,
    );
    return sidecars.isEmpty ? null : p.join(directory.path, sidecars.first);
  }

  /// [existing] 是不是由暂存件 [staged] 落成的 sidecar：内容相同，或它是对过轴的
  /// 那份（经对齐备份能反查到的原稿就是 [staged]）。续跑时上一轮已落盘的产物据此
  /// 认领，不被当成用户自己放的字幕。与 [VideoDownloadPipelineService._sidecarBytes] 同一判据：没装对齐器就只认
  /// 内容相同。
  Future<bool> _isSidecarOfStaged(File staged, File existing) async {
    if (await _filesHaveSameContent(staged, existing)) return true;
    if (_pipeline.subtitleAligner == null) return false;
    if (!await staged.exists() || !await existing.exists()) return false;
    final Uint8List? original = await findSubtitleAlignmentOriginal(
      await existing.readAsBytes(),
    );
    return original != null &&
        sha256.convert(original) == sha256.convert(await staged.readAsBytes());
  }

  static Future<bool> _filesHaveSameContent(File left, File right) async {
    if (!await left.exists() || !await right.exists()) return false;
    if (await left.length() != await right.length()) return false;
    return sha256.convert(await left.readAsBytes()) ==
        sha256.convert(await right.readAsBytes());
  }
}
