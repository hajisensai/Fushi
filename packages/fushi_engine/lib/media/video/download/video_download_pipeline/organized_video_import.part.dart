part of '../video_download_pipeline_service.dart';

/// 已通过校验的候选 + 它那一次下载的字节（避免落盘前再下一遍）。
/// 任务原盘入库的结果（BUG-4245）。
class _DiscImportOutcome {
  const _DiscImportOutcome({
    this.anyImported = false,
    this.failed = const <String>[],
    this.unreadable = const <String>[],
  });

  /// 至少一张盘进了库（新建或对齐既有盘合集）。
  final bool anyImported;

  /// IFO 损坏读不出的 DVD。
  final List<String> failed;

  /// 不入库的盘根（BD 镜像、数据镜像、选不出标题的半张盘）。
  final List<String> unreadable;
}

/// 落进视频库的两种形态在入库这一步上的差别，由各自的形态处理器给出
/// （[_LibraryVideoStages.importMedia] / [_LegacyVideoStages.importMedia]）。
final class _OrganizedVideoImportScope {
  /// 受管视频：条目归 [source]，原盘按盘入库，合集名带年份，有确认身份就进刮削。
  const _OrganizedVideoImportScope.managed(MediaSourceRow this.source)
    : bareCollectionName = false,
      importsDiscs = true,
      continuesToScrape = true;

  /// 旧 JSON 计划：原地入库、不归任何来源，合集名是裸标题（历史命名，见
  /// [videoDownloadCollectionName]），入库即完成。旧计划从不整盘落位原盘。
  const _OrganizedVideoImportScope.legacy()
    : source = null,
      bareCollectionName = true,
      importsDiscs = false,
      continuesToScrape = false;

  /// 条目归属的受管来源；null = 不归任何来源。
  final MediaSourceRow? source;

  /// 任务合集用裸标题（不带年份）命名。
  final bool bareCollectionName;

  /// 整盘落位的原盘按盘入库（BUG-4245）。
  final bool importsDiscs;

  /// 有确认身份时入库后进刮削阶段；否则入库即完成。
  final bool continuesToScrape;
}

/// 已整理好的视频文件入库（散装剧集 → 任务合集、并列作品 → 按目录合集、电影 →
/// 单本、原盘 → 盘合集），以及入库后的订阅新集提醒与发布音频交接。
final class _OrganizedVideoImport {
  _OrganizedVideoImport(this._pipeline);

  final VideoDownloadPipelineService _pipeline;

  Future<void> importOrganizedVideos(
    VideoDownloadJobRow job,
    _OrganizedVideoImportScope scope,
  ) async {
    final MediaSourceRow? source = scope.source;
    final List<VideoDownloadJobFileRow> allRows = await _pipeline.database
        .getVideoDownloadJobFiles(job.jobId);
    // 发布载荷形态由整理阶段认定（[ReleasePayload]），这里只按它分流。
    final ReleasePayload payload = _pipeline._releasePayloadOf(job);
    // 整盘落位的原盘（BUG-4245）：按盘入库，不当散装视频逐文件建条目。
    final List<VideoDownloadJobDisc> discs = scope.importsDiscs
        ? videoDownloadJobDiscs(allRows)
        : const <VideoDownloadJobDisc>[];
    final ({
      List<VideoDownloadJobFileRow> files,
      int? collectionId,
      Set<String> bookUids,
    })
    loose = await _admitLooseVideos(
      job,
      scope,
      allRows,
      payload,
      hasDiscs: discs.isNotEmpty,
    );
    final List<VideoDownloadJobFileRow> files = loose.files;
    final int? collectionId = loose.collectionId;
    if (job.importedEarlyAt != null) {
      await _recheckEarlyImportedFingerprints(job, loose.bookUids);
    }
    final _DiscImportOutcome discOutcome = await _importDiscs(discs, source);
    _pipeline._ensureLeaseHeld();
    final int now = _pipeline._now().millisecondsSinceEpoch;
    await _pipeline.database.writeVideoDownloadJobFiles(
      updates: <int, VideoDownloadJobFilesCompanion>{
        for (final int fileId in <int>{
          for (final VideoDownloadJobFileRow file in files) file.id,
          for (final VideoDownloadJobDisc disc in discs) ...disc.fileIds,
        })
          fileId: VideoDownloadJobFilesCompanion(
            status: const Value<String>(VideoDownloadJobFileStatus.imported),
            updatedAt: Value<int>(now),
          ),
      },
    );
    if (discOutcome.failed.isNotEmpty) {
      // IFO 两份都坏的 DVD：盘已原样落位，但读不出标题、进不了库。显式报出来，
      // 不当成完成（其余盘与散装视频已入库，重放时幂等）。
      throw VideoDownloadPipelineActionRequired(
        'Downloaded DVD could not be read: ${discOutcome.failed.join('; ')}',
      );
    }
    if (collectionId != null) {
      await _pipeline.database.updateVideoDownloadJob(
        job.jobId,
        VideoDownloadJobsCompanion(
          collectionId: Value<int?>(collectionId),
          updatedAt: Value<int>(now),
        ),
      );
    }
    _pipeline.database.notifyVideoLibraryChanged();
    if (source != null) await _handOffReleaseAudio(source, allRows, job.jobId);
    // 已确认的 MAL/TMDB 身份直接刮削；无身份作品留给媒体库自动识别或人工确认。
    // 什么都没进库（只有 BD 镜像 / 读不出标题的半张盘：文件原样落位、不入库，
    // BUG-4245）时也没有可刮的作品，任务按「已落位、未入库」完成。
    if (!scope.continuesToScrape ||
        videoDownloadJobConfirmedLookup(job) == null ||
        (!payload.hasLooseVideos && !discOutcome.anyImported)) {
      if (!payload.hasLooseVideos && !discOutcome.anyImported) {
        engineLog.log(
          'VideoDownloadPipeline',
          'Job ${job.jobId}: disc payload placed but not imported '
              '(${discOutcome.unreadable.join(', ')})',
        );
      }
      await _pipeline._cleanup.complete(job, completedAt: now);
      return;
    }
    await _pipeline._advance(job, VideoDownloadJobStage.scrape, nowAt: now);
  }

  /// 边下边播（[_LibraryVideoStages.importWhileDownloading]）：下载途中把已落位的散装
  /// 视频提前入库（散装剧集 → 任务合集、并列作品 → 按目录合集、电影 → 单本）。没下到
  /// 的集在库里显示缺失、下完自然可播。
  ///
  /// 与下完后的 [importOrganizedVideos] 共用入库主体（[_admitLooseVideos]，同路径复用，
  /// 下完那次幂等），但这里只建条目：原盘没下完读不出标题（只有原盘的载荷在整理落位
  /// 之前就被拒绝，见 [_LibraryVideoStages._materialize]；混在散装里的盘留到下完再入）、
  /// 发布音频不交接、文件行不写 imported、不推进阶段。
  Future<void> admitWhileDownloading(
    VideoDownloadJobRow job,
    _OrganizedVideoImportScope scope,
  ) async {
    final ReleasePayload payload = _pipeline._releasePayloadOf(job);
    final ({
      List<VideoDownloadJobFileRow> files,
      int? collectionId,
      Set<String> bookUids,
    })
    loose = await _admitLooseVideos(
      job,
      scope,
      await _pipeline.database.getVideoDownloadJobFiles(job.jobId),
      payload,
      hasDiscs: false,
    );
    _pipeline._ensureLeaseHeld();
    final int? collectionId = loose.collectionId;
    if (collectionId != null) {
      await _pipeline.database.updateVideoDownloadJob(
        job.jobId,
        VideoDownloadJobsCompanion(
          collectionId: Value<int?>(collectionId),
          updatedAt: Value<int>(_pipeline._now().millisecondsSinceEpoch),
        ),
      );
    }
    _pipeline.database.notifyVideoLibraryChanged();
  }

  /// 入库主体：已落位的散装视频（`kind: 'video'` 且有最终路径）建 / 复用条目与合集，
  /// 再把已装好的字幕挂上。返回参与入库的文件行、任务合集 id 与落成的条目 uid（含同包
  /// 并列作品）。没有可入的（载荷说有散装却一个都没落位，或只有原盘而 [hasDiscs] 为
  /// false）时报需处理。
  Future<
    ({
      List<VideoDownloadJobFileRow> files,
      int? collectionId,
      Set<String> bookUids,
    })
  >
  _admitLooseVideos(
    VideoDownloadJobRow job,
    _OrganizedVideoImportScope scope,
    List<VideoDownloadJobFileRow> allRows,
    ReleasePayload payload, {
    required bool hasDiscs,
  }) async {
    final MediaSourceRow? source = scope.source;
    final List<VideoDownloadJobFileRow> files =
        allRows
            .where(
              (VideoDownloadJobFileRow row) =>
                  row.kind == 'video' && row.finalAbsolutePath != null,
            )
            .toList()
          ..sort(VideoDownloadPipelineService._compareJobFiles);
    if (payload.hasLooseVideos ? files.isEmpty : !hasDiscs) {
      throw const VideoDownloadPipelineActionRequired(
        'No organized video files are available for import',
      );
    }
    final Map<int, String> bookUidByFileId = <int, String>{};
    List<String> siblingUids = const <String>[];
    int? collectionId;
    if (!payload.hasLooseVideos) {
      // 只有原盘：没有散装视频要建条目、也没有任务合集。
    } else if (job.mediaKind == VideoMetadataMediaKind.tv.name) {
      // 同包并列作品（kg41f2PGdC）不进任务合集，见 [_importSiblingWorks]。
      final List<VideoDownloadJobFileRow> episodes = <VideoDownloadJobFileRow>[
        for (final VideoDownloadJobFileRow file in files)
          if (!payload.isSiblingWork(file)) file,
      ];
      final List<PlaylistEntry> entries = episodes
          .map(
            (VideoDownloadJobFileRow file) => PlaylistEntry(
              title: _episodeTitle(job.title, file),
              path: rootRegistry.localPathOrEmpty(file.finalAbsolutePath!),
            ),
          )
          .toList();
      final SplitPlaylistImportResult result =
          await VideoLibraryIntake(_pipeline.database).admitSplitPlaylist(
            collectionName: videoDownloadCollectionName(
              title: job.title,
              year: job.year,
              legacy: scope.bareCollectionName,
            ),
            entries: entries,
            sourceId: source?.id,
            reuseExistingPaths: true,
          );
      _pipeline._ensureLeaseHeld();
      collectionId = result.collectionId;
      await _pipeline._videoRepository.reorderDownloadedCollectionEpisodes(
        collectionId,
      );
      _pipeline._ensureLeaseHeld();
      for (int index = 0; index < episodes.length; index++) {
        bookUidByFileId[episodes[index].id] = result.episodeUids[index];
      }
      if (result.createdEpisodeUids.isNotEmpty) {
        await _pipeline._videoRepository.recordVideoImportActivity(
          bookUid: result.createdEpisodeUids.first,
          title: job.title,
        );
        await _publishSubscriptionEpisodeUpdates(
          job: job,
          collectionId: collectionId,
          files: episodes,
          result: result,
        );
      }
      siblingUids = await _importSiblingWorks(<VideoDownloadJobFileRow>[
        for (final VideoDownloadJobFileRow file in files)
          if (payload.isSiblingWork(file)) file,
      ], source);
    } else {
      // 多部电影一个种子（BUG-2007）：organize 已把够体量的并列正片保成
      // `kind: 'video'`，这里逐部入库。主片（与组织器抬正片同判据，见
      // [mainMovieDownloadFile]）沿用 job.title；并列正片的标题见
      // [_standaloneMovieTitles]。
      final VideoDownloadJobFileRow? movieMain = mainMovieDownloadFile(
        files,
        title: job.title,
      );
      final Map<int, String> siblingTitles = _standaloneMovieTitles(
        files,
        mainFileId: movieMain?.id,
        mainTitle: job.title,
      );
      // 身份（同路径复用 / 搬家 / 新建）由入库单一入口定；旧版（legacy，不归任何
      // 来源）任务不认领已在库的无归属行。
      final List<VideoDownloadJobFileRow> admittedFiles = files.toList();
      final List<VideoAdmissionOutcome> outcomes =
          await VideoLibraryIntake(_pipeline.database).admitLocalFiles(
            <LocalVideoFileAdmission>[
              for (final VideoDownloadJobFileRow file in admittedFiles)
                LocalVideoFileAdmission(
                  path: rootRegistry.localPathOrEmpty(file.finalAbsolutePath!),
                  prepare: videoRowDraft(
                    VideoRowDraft(
                      title: file.id == movieMain?.id
                          ? job.title
                          : siblingTitles[file.id] ?? job.title,
                      fields: const VideoBooksCompanion(
                        embeddedSubtitleTrack: Value<int?>(0),
                      ),
                    ),
                  ),
                ),
            ],
            sourceId: source?.id,
            claim: source == null
                ? VideoSourceClaim.newRowsOnly
                : VideoSourceClaim.unownedRows,
            atomicity: VideoAdmissionAtomicity.allOrNothing,
          );
      _pipeline._ensureLeaseHeld();
      String? firstCreatedUid;
      for (int i = 0; i < admittedFiles.length; i++) {
        final VideoAdmitted admitted = outcomes[i].admittedOrThrow;
        if (admitted.isNew) firstCreatedUid ??= admitted.bookUid;
        bookUidByFileId[admittedFiles[i].id] = admitted.bookUid;
      }
      if (firstCreatedUid != null) {
        await _pipeline._videoRepository.recordVideoImportActivity(
          bookUid: firstCreatedUid,
          title: job.title,
        );
      }
    }
    final List<VideoDownloadJobSubtitleRow> subtitles = await _pipeline.database
        .getVideoDownloadJobSubtitles(job.jobId);
    for (final VideoDownloadJobSubtitleRow subtitle in subtitles) {
      final String? uid = subtitle.jobFileId == null
          ? null
          : bookUidByFileId[subtitle.jobFileId!];
      if (uid != null &&
          subtitle.status == VideoDownloadJobSubtitleStatus.placed &&
          subtitle.finalPath != null) {
        await _pipeline._videoRepository.updateSubtitleSource(
          uid,
          StoredSubtitleSource.file(subtitle.finalPath!),
        );
      }
    }
    return (
      files: files,
      collectionId: collectionId,
      bookUids: <String>{...bookUidByFileId.values, ...siblingUids},
    );
  }

  /// 提前入库（边下边播）过的任务下完入库后，按完整文件改正这些条目的内容指纹
  /// （[recheckVideoContentFingerprints]）：提前入库新建条目时文件还没下完，记下的是半截
  /// 内容与当时的大小 / 修改时刻，下完这次同路径复用、入库本身不重算。指纹只是搬家
  /// 证据，失败只记日志、不让任务卡住。
  Future<void> _recheckEarlyImportedFingerprints(
    VideoDownloadJobRow job,
    Set<String> bookUids,
  ) async {
    if (bookUids.isEmpty) return;
    try {
      await recheckVideoContentFingerprints(_pipeline.database, bookUids);
    } on DatabaseWorkCancelledException {
      rethrow;
    } on Object catch (error, stack) {
      engineLog.log(
        'VideoDownloadPipeline',
        'Job ${job.jobId}: content fingerprint recheck after early import '
            'failed: $error',
        stack,
      );
    }
    _pipeline._ensureLeaseHeld();
  }

  /// 任务落位的原盘入库（BUG-4245）：与来源扫描器同一个 [DiscLibraryImporter]，
  /// 一张盘一个盘合集、一条入选标题一行（蓝光成员是 `.mpls`，DVD 是虚拟 title）。
  /// 下载就是入库的明确意图，用户删过同名合集也重建（`restoreDissolvedGroups`）。
  /// BD 镜像 / 读不出标题的盘不入库，记进 [_DiscImportOutcome.unreadable]。
  Future<_DiscImportOutcome> _importDiscs(
    List<VideoDownloadJobDisc> discs,
    MediaSourceRow? source,
  ) async {
    if (discs.isEmpty) return const _DiscImportOutcome();
    final DiscLibraryImporter importer = DiscLibraryImporter(
      _pipeline.database,
    );
    final DiscLibraryImportReport bluray = await importer.importBlurayDiscs(
      <String>[
        for (final VideoDownloadJobDisc disc in discs)
          if (disc.isFolderBluray) disc.rootPath,
      ],
      sourceId: source?.id,
      restoreDissolvedGroups: true,
      onCollectionReady: _pipeline.hooks.discArtwork.valueOrNull,
    );
    _pipeline._ensureLeaseHeld();
    final DiscLibraryImportReport dvd = await importer.importDvdDiscs(
      <String>[
        for (final VideoDownloadJobDisc disc in discs)
          if (!disc.isFolderBluray) disc.rootPath,
      ],
      sourceId: source?.id,
      restoreDissolvedGroups: true,
    );
    _pipeline._ensureLeaseHeld();
    return _DiscImportOutcome(
      anyImported: bluray.discs.isNotEmpty || dvd.discs.isNotEmpty,
      failed: <String>[...bluray.failed, ...dvd.failed],
      unreadable: <String>[...bluray.unreadable, ...dvd.unreadable],
    );
  }

  /// 合集包里的并列作品（[ReleasePayload.isSiblingWork]，kg41f2PGdC）入库：
  /// 每个源目录单独建一个合集（合集名 = 目录名，与 BUG-2007 并列正片「不做有损
  /// 重命名」同口径），**不进**任务作品的合集，也不挂任务身份——它们的规范身份
  /// 留给媒体库的自动识别 / 人工确认，任务的刮削只认任务合集。行状态由调用方
  /// 与本作分集一起标 imported。
  Future<List<String>> _importSiblingWorks(
    List<VideoDownloadJobFileRow> siblings,
    MediaSourceRow? source,
  ) async {
    if (siblings.isEmpty) return const <String>[];
    final List<String> uids = <String>[];
    final Map<String, List<VideoDownloadJobFileRow>> byDirectory =
        <String, List<VideoDownloadJobFileRow>>{};
    for (final VideoDownloadJobFileRow row in siblings) {
      (byDirectory[p.dirname(
                rootRegistry.localPathOrEmpty(row.finalAbsolutePath!),
              )] ??=
              <VideoDownloadJobFileRow>[])
          .add(row);
    }
    for (final MapEntry<String, List<VideoDownloadJobFileRow>> group
        in byDirectory.entries) {
      _pipeline._ensureLeaseHeld();
      final List<VideoDownloadJobFileRow> rows = group.value.toList()
        ..sort(
          (VideoDownloadJobFileRow a, VideoDownloadJobFileRow b) => p
              .basename(rootRegistry.localPathOrEmpty(a.finalAbsolutePath!))
              .compareTo(
                p.basename(storedPathNamingText(b.finalAbsolutePath!)),
              ),
        );
      final SplitPlaylistImportResult result =
          await VideoLibraryIntake(_pipeline.database).admitSplitPlaylist(
            collectionName: p.basename(group.key),
            entries: <PlaylistEntry>[
              for (final VideoDownloadJobFileRow row in rows)
                PlaylistEntry(
                  title: p.basenameWithoutExtension(
                    storedPathNamingText(row.finalAbsolutePath!),
                  ),
                  path: rootRegistry.localPathOrEmpty(row.finalAbsolutePath!),
                ),
            ],
            sourceId: source?.id,
            reuseExistingPaths: true,
          );
      uids.addAll(result.episodeUids);
    }
    return uids;
  }

  /// 把一条任务随发布的纯音频交给音乐库（[VideoDownloadPipelineHooks.releaseAudio]）。没有钩子 / 没有
  /// 纯音频时什么也不做；钩子抛错只记日志。
  Future<void> _handOffReleaseAudio(
    MediaSourceRow source,
    List<VideoDownloadJobFileRow> rows,
    String jobId,
  ) async {
    final Future<void> Function(MediaSourceRow, List<String>)? hook =
        _pipeline.hooks.releaseAudio.valueOrNull;
    if (hook == null) return;
    final List<String> audio = videoDownloadJobReleaseAudioPaths(
      sourceRoot: source.rootPath,
      files: rows,
    );
    if (audio.isEmpty) return;
    try {
      await hook(source, audio);
    } catch (error, stack) {
      engineLog.log(
        'VideoDownloadPipelineService.onReleaseAudioImported($jobId)',
        error,
        stack,
      );
    }
  }

  /// 并列正片的入库标题（BUG-2007）：优先文件名解析出的标题（剥字幕组/分辨率
  /// 噪音）；解析为空、与主片标题相同或与其他并列正片撞名时退回整理后文件名。
  /// 有损解析（前編/後編 会归约成同名）只用来选展示标题，绝不承担唯一性——
  /// 唯一性由 bookUid 与磁盘路径保证。
  static Map<int, String> _standaloneMovieTitles(
    List<VideoDownloadJobFileRow> files, {
    required int? mainFileId,
    required String mainTitle,
  }) {
    final Map<int, String> raw = <int, String>{};
    final Map<int, String> parsed = <int, String>{};
    final Map<String, int> hits = <String, int>{};
    for (final VideoDownloadJobFileRow file in files) {
      if (file.id == mainFileId || file.finalAbsolutePath == null) continue;
      final String stem = p.basenameWithoutExtension(
        storedPathNamingText(file.finalAbsolutePath!),
      );
      final String series = parseVideoFilename(stem).series.trim();
      raw[file.id] = stem;
      parsed[file.id] = series;
      hits[series] = (hits[series] ?? 0) + 1;
    }
    return <int, String>{
      for (final int id in raw.keys)
        id:
            parsed[id]!.isEmpty ||
                parsed[id] == mainTitle ||
                hits[parsed[id]]! > 1
            ? raw[id]!
            : parsed[id]!,
    };
  }

  /// 订阅下载入库后投递「番剧更新」提醒（v101）。
  ///
  /// 三个刻意的判据：
  /// * 挂在 **`createdEpisodeUids`** 上而不是「下载完成」——那份判据由
  ///   `admitSplitPlaylist` 在事务内按归一路径算出，调用方自己重扫会把崩溃重放
  ///   误判成新增（BUG-1417 的形状）；
  /// * 只提醒**订阅**拉起来的任务，手动下载不提醒（用户自己刚点的）；
  /// * 挂在**入库之后**，所以提醒出现时那一集已经能点开就播。
  ///
  /// 提醒带三样东西：该集抽帧（[_episodeNotificationImage]，顺手就是这集的书架
  /// 封面）、资源发布时刻（订阅条目 `publishedAt`）、发布信息（字幕组 / 分辨率，
  /// 从资源标题里认）。通知按作品分组（`notificationGroup`）：一部番一格。
  Future<void> _publishSubscriptionEpisodeUpdates({
    required VideoDownloadJobRow job,
    required int collectionId,
    required List<VideoDownloadJobFileRow> files,
    required SplitPlaylistImportResult result,
  }) async {
    final UpdateFeedPublisher? feed = _pipeline.hooks.updateFeed.valueOrNull;
    if (feed == null) return;
    final VideoDownloadSubscriptionItemRow? item = await _pipeline.database
        .videoDownloadSubscriptionItemForJob(job.jobId);
    if (item == null) return;
    final String? release =
        VideoDownloadPipelineService.subscriptionReleaseLabel(
          job.resourceTitle,
        );
    final List<UpdateFeedDraft> drafts = <UpdateFeedDraft>[];
    for (final String uid in result.createdEpisodeUids) {
      final int index = result.episodeUids.indexOf(uid);
      final VideoDownloadJobFileRow? file = index >= 0 && index < files.length
          ? files[index]
          : null;
      final String? imagePath = await _episodeNotificationImage(
        bookUid: uid,
        videoPath: rootRegistry.tryResolveNullable(file?.finalAbsolutePath),
        collectionId: collectionId,
      );
      final String subtitle = <String>[
        if (file != null) _episodeLabel(file),
        if (release != null) release,
      ].join(' · ');
      drafts.add(
        UpdateFeedDraft(
          kind: UpdateFeedKind.videoEpisode,
          targetKey: videoEpisodeTargetKey(
            collectionId: collectionId,
            episodeKey: uid,
          ),
          title: job.title,
          subtitle: subtitle.isEmpty ? null : subtitle,
          detailJson: jsonEncode(<String, Object?>{
            'collectionId': collectionId,
            'bookUid': uid,
            if (imagePath != null) 'imagePath': imagePath,
            if (item.publishedAt != null) 'publishedAt': item.publishedAt,
            // 跨设备认「同一集」用：别的设备下的可能是另一个发布组的文件。
            kNoticeDetailWorkKey: ?noticeEpisodeWork(
              provider: job.metadataProvider,
              externalId: job.externalId,
              season: file?.season,
              episode: file?.episode,
            ),
          }),
          imagePath: imagePath,
          publishedAt: item.publishedAt,
          notificationGroup: 'collection:$collectionId',
        ),
      );
    }
    await feed.publishBatch(UpdateFeedKind.videoEpisode, drafts);
  }

  /// 新集提醒的配图：该集抽帧，并把它落成这集的书架封面（来源账本记
  /// autoFrame，与库内导入 / 书架回填同一套准入）；抽不到（无 ffmpeg、空洞文件）
  /// 退作品封面；都没有就纯文字。**best-effort**：任何失败只记日志，不能让
  /// 「已入库、已能播」的事实因为一张图发不出提醒。
  Future<String?> _episodeNotificationImage({
    required String bookUid,
    required String? videoPath,
    required int collectionId,
  }) async {
    String? frame;
    // 与库内导入 / host 回填同一套门：维护动作（刮削清理）持锁期间不写封面，
    // 这轮就退作品海报。
    final VideoScrapeOperationLease? lease = videoPath == null
        ? null
        : VideoScrapeOperationGate.tryEnterOperation();
    if (lease != null) {
      try {
        frame = await VideoCoverMutationGate.runExclusive(() async {
          final CoverMetaStore store = CoverMetaStore(
            _pipeline.videoCoversDirectory ?? await VideoStorage.coversDir(),
          );
          if (!await store.allowsAutoFrameWrite(bookUid)) {
            return rootRegistry.tryResolveNullable(
              (await _pipeline.database.getVideoBookByBookUid(
                bookUid,
              ))?.coverPath,
            );
          }
          final String? cover = await _pipeline._coverExtractor(
            videoPath: videoPath!,
            bookUid: bookUid,
          );
          if (cover == null || cover.isEmpty) return null;
          await _pipeline.database.updateVideoBookCover(
            bookUid,
            rootRegistry.toStored(cover),
          );
          if (!await store.markAutoFrameAfterWrite(bookUid)) {
            engineLog.log(
              'videoDownload.episodeCover.provenanceConflict',
              StateError('封面来源在自动抽帧期间发生变化: $bookUid'),
              StackTrace.current,
            );
          }
          return cover;
        });
      } catch (error, stack) {
        engineLog.log('videoDownload.episodeCover', error, stack);
      } finally {
        lease.release();
      }
    }
    if (frame != null && frame.isNotEmpty) return frame;
    final MediaCollectionRow? collection = await _pipeline.database
        .getMediaCollectionById(collectionId);
    final String? poster = rootRegistry.tryResolveNullable(
      collection?.coverPath,
    );
    return poster == null || poster.isEmpty ? null : poster;
  }

  static String _episodeTitle(String title, VideoDownloadJobFileRow file) =>
      '$title - ${_episodeLabel(file)}';

  /// 不带作品名的集标签（`S01E03`）。更新提醒的副标题用它——那里作品名已经在
  /// 主标题上了，再拼一遍只会把通知栏的一行挤没。
  static String _episodeLabel(VideoDownloadJobFileRow file) =>
      videoEpisodeToken(file.season ?? 1, file.episode ?? 0);
}
