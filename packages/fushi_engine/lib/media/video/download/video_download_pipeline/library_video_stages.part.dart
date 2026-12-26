part of '../video_download_pipeline_service.dart';

/// 受管视频（[LibraryVideoOrganization]）：整理进受管视频来源（改名、搬存储、季集
/// 布局、原盘整盘落位、并列作品镜像）、按身份配字幕、入库后按确认身份刮削；下载
/// 途中按偏好自动跳过特典；启动时补搬滞留外挂件、补交发布音频。
final class _LibraryVideoStages extends _VideoDownloadFormStages {
  _LibraryVideoStages(super._pipeline);

  /// 已判定「没有可跳的特典」的任务（无特典 / 全是特典）。种子文件列表拿到后
  /// 就不会再变，判一次就够：不记下来的话开关打开期间每轮轮询都要再列一次
  /// 文件（外接 qBittorrent 上是每 5 秒一次 HTTP）。刻意只放内存、不落全选的
  /// 文件行——落行会把普通任务变成「有文件行」的形态，改变既有非选择性路径；
  /// 进程重启后各任务重判一次，代价可以忽略。
  final Set<String> _extrasDecidedJobIds = <String>{};

  /// 本进程里已经把自动跳过的特典优先级写进后端的任务。后端任务是整颗重加的
  /// （重新投递、进程重启后的首次观察），skip 优先级不会跟着回来，所以
  /// 不在这个集合里的、带自动跳过特典行的任务，观察时要重写一次。
  final Set<String> _extrasSkipAppliedJobIds = <String>{};

  /// 「下载时跳过特典」：下载途中把特典文件的优先级设成 skip，并把整份文件
  /// 选择落成文件行（特典 `selected: false` + `kind: 'extra'`）。完成判定、
  /// [VideoDownloadPipelineService._recordBackendFileRows]、整理排除都按「有被跳过的行」处理它；重新
  /// 投递与删除则仍当整颗 torrent（见 [hasUserVideoDownloadFileSelection]）。
  ///
  /// 只决定一次：任务一旦有文件行（手动选择、或上一轮已决定）就不再重判，
  /// 用户中途关掉开关也不会把已跳过的特典再拉回来——已决定跳过的，后端任务
  /// 被整颗重加后还会重写 skip 优先级（[_reapplyExtrasSkip]）。磁力还没拿到
  /// 元数据（文件列表为空）时本轮什么都不做，下一轮再判。
  ///
  /// 判据用整理器同一份（[isVideoDownloadExtraFile]）：特典目录里的非视频文件
  /// （扫图、CD 音轨）同样跳过，整理器反正也只会把它们当附件。永远留至少
  /// 一个正片视频——整个种子都是特典时（用户就是来下 SP 盘的）原样全下。
  @override
  Future<void> afterDownloadProgress(
    VideoDownloadJobRow job,
    TorrentBackend backend,
    String hash,
  ) async {
    // 没装配开关（服务端 / 既有测试）= 这个进程从不产生自动跳过的特典行。
    final bool Function()? toggle = _pipeline.skipDownloadExtras;
    if (toggle == null) return;
    if (_extrasDecidedJobIds.contains(job.jobId) ||
        _extrasSkipAppliedJobIds.contains(job.jobId)) {
      return;
    }
    if (!backend.capabilities.has(TorrentEngineFeature.detail)) return;
    _pipeline._ensureLeaseHeld();
    final List<VideoDownloadJobFileRow> existing = await _pipeline.database
        .getVideoDownloadJobFiles(job.jobId);
    _pipeline._ensureLeaseHeld();
    if (existing.isNotEmpty) {
      await _reapplyExtrasSkip(job, backend, hash, existing);
      return;
    }
    if (!toggle()) return;
    final List<TorrentFileEntry> files = await backend.listFiles(hash);
    _pipeline._ensureLeaseHeld();
    if (files.isEmpty) return;
    // 原盘按整盘判、永远留一份正片（BUG-4245，见
    // [videoDownloadSkippableExtraIndexes]）。
    final Set<int> extras = videoDownloadSkippableExtraIndexes(files);
    if (extras.isEmpty) {
      // 文件列表非空 = 元数据已知，这个结论不会再变。
      _extrasDecidedJobIds.add(job.jobId);
      return;
    }
    if (!await _pipeline._setFilePriorities(
      backend,
      hash,
      extras.toList()..sort(),
      TorrentFilePriority.skip,
    )) {
      // 不落文件行：下一轮仍是「未决定」，会再试一次；任务本身照常下载。
      engineLog.log(
        'VideoDownloadPipeline',
        'Backend rejected skipping ${extras.length} extras files '
            'of job ${job.jobId}; will retry on the next poll',
      );
      return;
    }
    _pipeline._ensureLeaseHeld();
    final int now = _pipeline._now().millisecondsSinceEpoch;
    await _pipeline.database.writeVideoDownloadJobFiles(
      upserts: <VideoDownloadJobFilesCompanion>[
        for (final TorrentFileEntry file in files)
          VideoDownloadJobFilesCompanion(
            jobId: Value<String>(job.jobId),
            backendFileIndex: Value<int?>(file.index),
            originalRelativePath: Value<String>(file.name),
            currentRelativePath: Value<String>(file.name),
            // 'extra' 把「自动跳过的特典」与用户亲手取消选择的文件区分开，
            // 见 [isAutoSkippedVideoDownloadExtraRow]。
            kind: Value<String>(
              !extras.contains(file.index) ? 'other' : 'extra',
            ),
            sizeBytes: Value<int?>(file.size),
            selected: Value<bool>(!extras.contains(file.index)),
            status: Value<String>(
              !extras.contains(file.index)
                  ? VideoDownloadJobFileStatus.downloading
                  : VideoDownloadJobFileStatus.skipped,
            ),
            createdAt: Value<int>(now),
            updatedAt: Value<int>(now),
          ),
      ],
    );
    _extrasSkipAppliedJobIds.add(job.jobId);
  }

  /// 已决定跳过特典的任务，在本进程里还没把 skip 优先级写进**当前**后端任务
  /// 时补写一次（重新投递 / 进程重启后后端任务是整颗重加的）。没有自动跳过行
  /// 的任务（用户手动选择的任务）不归这里管，判一次就记为已决定。
  Future<void> _reapplyExtrasSkip(
    VideoDownloadJobRow job,
    TorrentBackend backend,
    String hash,
    List<VideoDownloadJobFileRow> rows,
  ) async {
    final List<int> skipped = <int>[
      for (final VideoDownloadJobFileRow row in rows)
        if (isAutoSkippedVideoDownloadExtraRow(row) &&
            row.backendFileIndex != null)
          row.backendFileIndex!,
    ]..sort();
    if (skipped.isEmpty) {
      _extrasDecidedJobIds.add(job.jobId);
      return;
    }
    // 磁力重加后要等元数据到了才有文件可设优先级。
    final List<TorrentFileEntry> files = await backend.listFiles(hash);
    _pipeline._ensureLeaseHeld();
    if (files.isEmpty) return;
    if (!await _pipeline._setFilePriorities(
      backend,
      hash,
      skipped,
      TorrentFilePriority.skip,
    )) {
      engineLog.log(
        'VideoDownloadPipeline',
        'Backend rejected re-applying skip to ${skipped.length} extras files '
            'of job ${job.jobId}; will retry on the next poll',
      );
      return;
    }
    _pipeline._ensureLeaseHeld();
    _extrasSkipAppliedJobIds.add(job.jobId);
  }

  /// 整颗重新投递会让后端丢掉此前写的特典 skip 优先级：下一轮观察重新写。
  @override
  void afterTorrentReadded(String jobId) {
    _extrasSkipAppliedJobIds.remove(jobId);
  }

  @override
  Future<void> organize(VideoDownloadJobRow job) async {
    final List<VideoDownloadJobFileRow> rows = await _materialize(
      job,
      downloadFinished: true,
    );
    await _markFilesOrganized(rows);
    await _advanceToSubtitle(job, rows);
  }

  /// 边下边播：下载途中把已解析出的文件提前整理进受管来源（同 [organize] 的落位，
  /// 但文件行状态不改 organized——文件还没下完）并入库（[_OrganizedVideoImport.
  /// admitWhileDownloading]）。不配字幕、不刮削、不推进阶段：任务留在 `download`
  /// 阶段继续被观察，下完后 [organize] 认领已落位的文件、照常往下走。
  ///
  /// 提前入库标记（`imported_early_at`）由 [_materialize] 在种子挪进来源的那一步之后
  /// 立刻写下，不等入库：入库失败只回给请求方，文件已在来源里这件事照样记着，下完由
  /// [organize] 认领、走同一条入库路径。
  @override
  Future<void> importWhileDownloading(
    VideoDownloadJobRow job,
    VideoDownloadBackendBinding binding,
    String hash,
    List<TorrentFileEntry> files,
  ) async {
    await _pipeline._recordBackendFileRows(job, files, downloaded: false);
    await _materialize(job, downloadFinished: false);
    _pipeline._ensureLeaseHeld();
    // 整理可能改判了任务形态（电影 ↔ 剧集）、记下了发布载荷：入库按最新的行走。
    final VideoDownloadJobRow placed =
        await _pipeline.database.getVideoDownloadJob(job.jobId) ??
        (throw const VideoDownloadLeaseLost());
    final MediaSourceRow source = await _pipeline._managedSource(placed);
    await _pipeline._importer.admitWhileDownloading(
      placed,
      _OrganizedVideoImportScope.managed(source),
    );
  }

  /// 把后端报告的文件落到受管来源里的最终位置（计划 → 落库意图 → 后端改名 +
  /// moveStorage → 记新保存位置与落位路径 → 外挂件补搬），返回落位后的文件行。
  ///
  /// [downloadFinished] = 整理阶段（种子已下完）；false = 边下边播在下载途中调用。
  /// 已经落过位的不重算计划、直接认领：
  /// - 整理阶段：计划里的文件都在最终位置且大小齐全（崩溃重放，或边下边播提前
  ///   落过位、现在下完了）。提前入库过的任务认领不上（文件被删 / 不全）就报需处理，
  ///   不重算计划去撞自己留下的「目标已存在」；
  /// - 下载途中：后端里的文件名已是计划的目标名（上一次提前整理改名成功、挪位置或
  ///   写标记前中断）。
  ///
  /// 下载途中（[downloadFinished] 为 false）多两条约束，让「`imported_early_at` 为空 ⇔
  /// 文件还没进受管来源」始终成立：
  /// - 下载途中入不了库的载荷（只有原盘，没下完读不出标题）在计划出来后、动后端之前
  ///   拒绝，不先挪进来源再报错；
  /// - 种子一挪进来源（[VideoDownloadOrganizer.organize] 的 moveStorage 成功、或认领
  ///   分支补挪成功）就写提前入库标记，与之后的入库成败无关。
  Future<List<VideoDownloadJobFileRow>> _materialize(
    VideoDownloadJobRow job, {
    required bool downloadFinished,
  }) async {
    final MediaSourceRow source = await _pipeline._managedSource(job);
    final VideoDownloadBackendBinding binding = await _pipeline._binding(job);
    final String hash = job.backendTaskId ?? job.torrentHash ?? '';
    if (hash.isEmpty) {
      throw const VideoDownloadPipelineActionRequired('Torrent id is missing');
    }
    List<VideoDownloadJobFileRow> rows = await _pipeline.database
        .getVideoDownloadJobFiles(job.jobId);
    final bool placed = downloadFinished
        ? await _organizedFilesExist(job, rows, source, binding, hash)
        : _placedInBackend(rows, await binding.backend.listFiles(hash));
    _pipeline._ensureLeaseHeld();
    if (placed) {
      // 上一轮整理已经落位，但可能没来得及记下新的后端保存位置（下载途中还可能
      // 没来得及 moveStorage）。来源根在本机坐标里是确定的，经映射换回后端坐标补记。
      final String? remoteSourceRoot = videoDownloadLocalToRemote(
        _pipeline._effectivePathMappings(binding, sourceRoot: source.rootPath),
        source.rootPath,
      );
      if (remoteSourceRoot == null && !downloadFinished) {
        throw const VideoDownloadPipelineActionRequired(
          'The managed video source is outside every backend path mapping',
        );
      }
      if (remoteSourceRoot != null) {
        if (!downloadFinished) {
          // 挪到原处是空操作；改名成功、挪位置前中断的，这里补挪。
          final TorrentStorageResult moved = await binding.backend.moveStorage(
            hash,
            remoteSourceRoot,
          );
          _pipeline._ensureLeaseHeld();
          if (!moved.ok) {
            throw VideoDownloadPipelineActionRequired(
              moved.error ?? 'Backend storage move failed',
            );
          }
          await _markPlacedWhileDownloading(job);
        }
        await _pipeline._recordObservedSavePath(job, remoteSourceRoot);
      }
      // 上一轮挪完、没来得及记落位路径的，这里补记。
      await _recordPlacedFiles(<VideoDownloadJobFileRow>[
        for (final VideoDownloadJobFileRow row in rows)
          if (row.targetRelativePath != null && row.finalAbsolutePath == null)
            row,
      ], source.rootPath);
      // 崩溃落在「视频已改名、外挂件还没改」之间时，重算的计划已配不上外挂件
      // （两者不在同一目录了），按整理前的位置补搬。
      await _relocateCompanionsDuringOrganize(job, binding.backend, hash);
      return _pipeline.database.getVideoDownloadJobFiles(job.jobId);
    }
    if (downloadFinished && job.importedEarlyAt != null) {
      throw const VideoDownloadPipelineActionRequired(
        'Files placed when this task was imported early are missing or '
        'incomplete in the video source',
      );
    }
    final List<VideoDownloadPathMapping> mappings = _pipeline
        ._effectivePathMappings(
          binding,
          observedSavePath: rootRegistry.tryResolveNullable(
            job.observedSavePath,
          ),
          sourceRoot: source.rootPath,
        );
    await _pipeline._validateObservedSavePath(job, mappings);
    final VideoDownloadPathMapping mapping =
        VideoDownloadPipelineService._mappingForLocalPath(
          mappings,
          source.rootPath,
        ) ??
        (throw const VideoDownloadPipelineActionRequired(
          'The managed video source is outside every backend path mapping',
        ));
    final VideoOrganizationRequest request = VideoOrganizationRequest(
      torrentId: hash,
      title: job.title,
      year: job.year,
      kind: job.mediaKind == VideoMetadataMediaKind.movie.name
          ? VideoOrganizationKind.movie
          : VideoOrganizationKind.episodic,
      defaultSeasonNumber: job.season,
      sourceRoot: source.rootPath,
      pathMapping: mapping,
      legacyUnderscoreNames: await _keepsLegacyOrganizationNames(
        job,
        rows,
        source.rootPath,
      ),
      releaseSeasons: await _releaseSeasonsOf(job, rows),
    );
    // 选择性任务（手动选文件 / 跳过特典）里没选的文件没下完或根本没下：
    // 不排布、不改名、不入库，否则半截文件会被当成已整理的正片或特典。
    final Set<int> skippedIndexes = <int>{
      for (final VideoDownloadJobFileRow row in rows)
        if (!row.selected && row.backendFileIndex != null)
          row.backendFileIndex!,
    };
    final List<TorrentFileEntry> backendFiles =
        (await binding.backend.listFiles(hash))
            .where(
              (TorrentFileEntry file) => !skippedIndexes.contains(file.index),
            )
            .toList(growable: false);
    _pipeline._ensureLeaseHeld();
    final VideoOrganizationPlan planned;
    try {
      planned = _pipeline._organizer.plan(request, backendFiles);
    } on FormatException catch (error) {
      throw VideoDownloadPipelineActionRequired(error.message.toString());
    }
    // 下载途中只有散装视频能先入库（原盘没下完读不出标题）：在落任何意图、动后端
    // 之前拒绝，否则种子已挪进来源、标记却没写，任务还会被当成「可改绑」。
    if (!downloadFinished && !ReleasePayload.ofPlan(planned).hasLooseVideos) {
      throw const VideoDownloadPipelineActionRequired(
        'Disc releases can only be added to the library after they finish '
        'downloading',
      );
    }
    // 整理器把「电影身份 + 多集合集包」改判成了剧集（BUG-2760）：任务本身也
    // 必须跟着变成剧集，否则导入仍按电影逐文件建条目、字幕只配主片。先落任务
    // 形态、再落文件计划——崩溃重放时两者不会一新一旧。
    if (planned.kind == VideoOrganizationKind.episodic &&
        request.kind == VideoOrganizationKind.movie) {
      job = await _reclassifyMovieJobAsEpisodic(job);
    }
    // 反方向（9Fpg5zXriP）：剧集身份下到了单部无集号正片（单文件剧场版）。
    // 同样先落任务形态（含按文件取的作品名），再落文件计划。
    final String? featureTitle = planned.standaloneFeatureTitle;
    if (planned.kind == VideoOrganizationKind.movie &&
        request.kind == VideoOrganizationKind.episodic &&
        featureTitle != null) {
      job = await _reclassifySeriesJobAsStandaloneFeature(job, featureTitle);
    }
    await _persistOrganizationIntent(job, planned, backendFiles);
    _pipeline._ensureLeaseHeld();
    final VideoOrganizationResult result = await _pipeline._organizer.organize(
      backend: binding.backend,
      request: request,
      excludedFileIndexes: skippedIndexes,
      onFileCommitted: (VideoOrganizationFilePlan file) async {
        _pipeline._ensureLeaseHeld();
        final VideoDownloadJobFileRow? row = await _pipeline._jobFileByIndex(
          job.jobId,
          file.backendFileIndex,
        );
        if (row == null) return;
        await _pipeline.database.updateVideoDownloadJobFile(
          row.id,
          VideoDownloadJobFilesCompanion(
            currentRelativePath: Value<String>(file.targetRelativePath),
            targetRelativePath: Value<String?>(file.targetRelativePath),
            season: Value<int?>(file.seasonNumber),
            episode: Value<int?>(file.episodeNumber),
            updatedAt: Value<int>(_pipeline._now().millisecondsSinceEpoch),
          ),
        );
      },
    );
    _pipeline._ensureLeaseHeld();
    if (!result.ok) {
      throw VideoDownloadPipelineActionRequired(
        result.error ?? 'Backend organization failed',
      );
    }
    // 种子已挪进来源根：下载途中立刻记下（之后哪一步失败都不能让标记缺席）。
    if (!downloadFinished) await _markPlacedWhileDownloading(job);
    // 整理把种子 moveStorage 到了来源根：任务记的后端保存位置必须跟着换，否则
    // `currentRelativePath`（已是来源根下的新相对路径）拼回旧下载目录，任务删除 /
    // 打开位置都会指向一个不存在的地方（BUG-3540）。
    await _pipeline._recordObservedSavePath(job, planned.remoteSourceRoot);
    final Set<int> placedIndexes = <int>{
      for (final VideoOrganizationFilePlan file in result.files)
        file.backendFileIndex,
    };
    await _recordPlacedFiles(<VideoDownloadJobFileRow>[
      for (final VideoDownloadJobFileRow row
          in await _pipeline.database.getVideoDownloadJobFiles(job.jobId))
        if (placedIndexes.contains(row.backendFileIndex)) row,
    ], source.rootPath);
    await _relocateCompanionsDuringOrganize(job, binding.backend, hash);
    return _pipeline.database.getVideoDownloadJobFiles(job.jobId);
  }

  /// 种子已挪进来源根 [sourceRoot]：给 [rows] 记下落位路径。`finalAbsolutePath` 只在
  /// 这里写——删除任务按它删文件，挪动成功之前那个位置上可能是别人的文件（BUG-6799）。
  Future<void> _recordPlacedFiles(
    List<VideoDownloadJobFileRow> rows,
    String sourceRoot,
  ) async {
    if (rows.isEmpty) return;
    _pipeline._ensureLeaseHeld();
    final int now = _pipeline._now().millisecondsSinceEpoch;
    await _pipeline.database.writeVideoDownloadJobFiles(
      updates: <int, VideoDownloadJobFilesCompanion>{
        for (final VideoDownloadJobFileRow row in rows)
          if (row.targetRelativePath case final String target)
            row.id: VideoDownloadJobFilesCompanion(
              currentRelativePath: Value<String>(target),
              finalAbsolutePath: Value<StoredPath?>(
                rootRegistry.toStoredNullable(
                  _targetLocalPath(sourceRoot, target),
                ),
              ),
              updatedAt: Value<int>(now),
            ),
      },
    );
  }

  static String _targetLocalPath(String sourceRoot, String target) =>
      p.normalize(p.joinAll(<String>[sourceRoot, ...target.split('/')]));

  /// 下载途中种子已挪进受管来源：写提前入库标记（`imported_early_at`，只在还没记过时
  /// 写，见 [FushiDatabase.markVideoDownloadJobImportedEarly]）。
  Future<void> _markPlacedWhileDownloading(VideoDownloadJobRow job) async {
    await _pipeline.database.markVideoDownloadJobImportedEarly(
      jobId: job.jobId,
      at: _pipeline._now().millisecondsSinceEpoch,
    );
    _pipeline._ensureLeaseHeld();
  }

  /// 下载途中的「已落位」判据：有落过计划的文件行，且每一行在后端里的种子内路径
  /// 已是计划的目标名。
  static bool _placedInBackend(
    List<VideoDownloadJobFileRow> rows,
    List<TorrentFileEntry> backendFiles,
  ) {
    final Map<int, String> nameByIndex = <int, String>{
      for (final TorrentFileEntry file in backendFiles)
        file.index: file.name.replaceAll(r'\', '/'),
    };
    bool any = false;
    for (final VideoDownloadJobFileRow row in rows) {
      final String? target = row.targetRelativePath;
      final int? index = row.backendFileIndex;
      if (target == null || index == null) continue;
      any = true;
      if (nameByIndex[index] != target.replaceAll(r'\', '/')) return false;
    }
    return any;
  }

  /// 整理阶段（持租约）里的外挂件补搬：失败只记日志，不让附属文件卡住任务。
  Future<void> _relocateCompanionsDuringOrganize(
    VideoDownloadJobRow job,
    TorrentBackend backend,
    String torrentId,
  ) async {
    try {
      await _relocateStrandedCompanions(
        job,
        backend: backend,
        torrentId: torrentId,
        checkpoint: _pipeline._ensureLeaseHeld,
      );
    } on VideoDownloadLeaseLost {
      rethrow;
    } on Object catch (error, stack) {
      engineLog.log(
        'VideoDownloadCompanions',
        'Failed to relocate release companions of job ${job.jobId}: $error',
        stack,
      );
    }
  }

  /// 把 [job] 滞留在原位的外挂件搬到视频旁（[_strandedCompanionMoves]）。返回搬动数。
  ///
  /// 怎么搬由种子此刻在不在后端决定，调用方先判好再交进来：
  /// - [backend] 非 null：种子还在后端里（继续做种），与整理同一条 `backend.renameFile`
  ///   路径，引擎自己改名。后端列不出文件表时 `listFiles` 按契约抛
  ///   [TorrentBackendUnreachable]，整条任务这一轮不动（调用方记一条），不把「答不上来」
  ///   当成每个文件都 `<missing>`。
  /// - [backend] 为 null：种子已经不在后端里（做种已摘 / 后端确认没有这颗），没有引擎
  ///   在读这些文件，直接在磁盘上改名。
  ///
  /// 幂等：文件已经在目标名上（上一轮改名成功、没来得及写库）就只补写文件行；文件既
  /// 不在原名也不在目标名、视频已不在磁盘上、目标已被别的文件占用的，跳过并记日志。
  /// [checkpoint] 在持租约的调用方里每步核一次租约。
  Future<int> _relocateStrandedCompanions(
    VideoDownloadJobRow job, {
    required TorrentBackend? backend,
    required String torrentId,
    void Function()? checkpoint,
    List<String>? movedFrom,
  }) async {
    final List<VideoDownloadJobFileRow> rows = await _pipeline.database
        .getVideoDownloadJobFiles(job.jobId);
    final List<VideoCompanionMove> moves = _strandedCompanionMoves(job, rows);
    if (moves.isEmpty) return 0;
    final Map<int, VideoDownloadJobFileRow> byIndex =
        <int, VideoDownloadJobFileRow>{
          for (final VideoDownloadJobFileRow row in rows)
            if (row.backendFileIndex != null) row.backendFileIndex!: row,
        };
    final Map<int, String> backendNames = <int, String>{
      if (backend != null)
        for (final TorrentFileEntry file in await backend.listFiles(torrentId))
          file.index: _portableRelative(file.name),
    };
    checkpoint?.call();
    int moved = 0;
    for (final VideoCompanionMove move in moves) {
      checkpoint?.call();
      final VideoDownloadJobFileRow? owner =
          byIndex[move.ownerBackendFileIndex];
      final VideoDownloadJobFileRow? row = byIndex[move.backendFileIndex];
      if (owner == null || row == null) continue;
      final String ownerPath = rootRegistry.localPathOrEmpty(
        owner.finalAbsolutePath!,
      );
      if (!await File(ownerPath).exists()) {
        engineLog.log(
          'VideoDownloadCompanions',
          'Skip ${move.originalRelativePath} of job ${job.jobId}: its video '
              'is no longer on disk ($ownerPath)',
        );
        continue;
      }
      // 来源根 = 视频落位路径去掉它的目标相对路径（整理后种子的保存位置）。
      final String root = _stripRelative(
        ownerPath,
        _portableRelative(owner.targetRelativePath!),
      );
      final String finalPath = p.normalize(
        p.joinAll(<String>[root, ...move.targetRelativePath.split('/')]),
      );
      final String originalPath = p.normalize(
        p.joinAll(<String>[
          root,
          ..._portableRelative(move.originalRelativePath).split('/'),
        ]),
      );
      if (backend == null) {
        if (!await _moveCompanionOnDisk(
          job,
          move,
          from: originalPath,
          to: finalPath,
        )) {
          continue;
        }
      } else if (backendNames[move.backendFileIndex] !=
          move.targetRelativePath) {
        final String? backendName = backendNames[move.backendFileIndex];
        if (backendName != _portableRelative(move.originalRelativePath)) {
          engineLog.log(
            'VideoDownloadCompanions',
            'Skip ${move.originalRelativePath} of job ${job.jobId}: the '
                'backend reports it as ${backendName ?? '<missing>'}',
          );
          continue;
        }
        if (await File(finalPath).exists()) {
          engineLog.log(
            'VideoDownloadCompanions',
            'Skip ${move.originalRelativePath} of job ${job.jobId}: target '
                'already exists ($finalPath)',
          );
          continue;
        }
        final TorrentStorageResult renamed = await backend.renameFile(
          torrentId,
          move.backendFileIndex,
          move.targetRelativePath,
        );
        checkpoint?.call();
        if (!renamed.ok) {
          engineLog.log(
            'VideoDownloadCompanions',
            'Failed to move ${move.originalRelativePath} of job ${job.jobId}: '
                '${renamed.error ?? 'backend file rename failed'}',
          );
          continue;
        }
      }
      await _pipeline.database.updateVideoDownloadJobFile(
        row.id,
        VideoDownloadJobFilesCompanion(
          currentRelativePath: Value<String>(move.targetRelativePath),
          targetRelativePath: Value<String?>(move.targetRelativePath),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(finalPath),
          ),
          kind: const Value<String>(videoDownloadCompanionFileKind),
          status: const Value<String>(VideoDownloadJobFileStatus.organized),
          updatedAt: Value<int>(_pipeline._now().millisecondsSinceEpoch),
        ),
      );
      // 上一轮已改名、没来得及写库的也报：那一轮的通知同样没发出去。
      movedFrom?.add(originalPath);
      moved++;
    }
    return moved;
  }

  /// 种子已不在后端时的搬法：在磁盘上把外挂件从 [from] 改名到 [to]（同一来源根下，
  /// 不跨盘）。返回文件此刻是否已在 [to]（true = 调用方补写文件行）。
  ///
  /// [to] 已在、[from] 不在 = 上一轮已搬、没来得及写库，直接算成功；两处都在（目标被
  /// 别的文件占着）、两处都不在、改名失败的，记日志返回 false。
  Future<bool> _moveCompanionOnDisk(
    VideoDownloadJobRow job,
    VideoCompanionMove move, {
    required String from,
    required String to,
  }) async {
    final bool sourceExists = await File(from).exists();
    final bool targetExists = await File(to).exists();
    if (!sourceExists) {
      if (targetExists) return true;
      engineLog.log(
        'VideoDownloadCompanions',
        'Skip ${move.originalRelativePath} of job ${job.jobId}: it is no '
            'longer on disk ($from)',
      );
      return false;
    }
    if (targetExists) {
      engineLog.log(
        'VideoDownloadCompanions',
        'Skip ${move.originalRelativePath} of job ${job.jobId}: target '
            'already exists ($to)',
      );
      return false;
    }
    try {
      await Directory(p.dirname(to)).create(recursive: true);
      await File(from).rename(to);
    } on FileSystemException catch (error, stack) {
      engineLog.log(
        'VideoDownloadCompanions',
        'Failed to move ${move.originalRelativePath} of job ${job.jobId} on '
            'disk: $error',
        stack,
      );
      return false;
    }
    return true;
  }

  /// 种子内相对路径统一成 `/` 分隔、去掉开头的分隔符。
  static String _portableRelative(String value) =>
      value.replaceAll(r'\', '/').replaceFirst(RegExp(r'^/+'), '');

  /// [absolute] 去掉结尾的相对路径 [relative]（`/` 分隔）后的目录。
  static String _stripRelative(String absolute, String relative) {
    String dir = p.normalize(absolute);
    final int depth = relative
        .split('/')
        .where((String s) => s.isNotEmpty)
        .length;
    for (int i = 0; i < depth; i++) {
      dir = p.dirname(dir);
    }
    return dir;
  }

  /// [rows] 里还留在原位、能配上一个已落位视频的外挂件（纯计算，不碰磁盘 / 后端）。
  ///
  /// 视频行取 `video` / `extra`（特典视频的外挂字幕同样跟走）且已落位（当前路径 =
  /// 目标路径）；配对按它们**整理前**的位置（`originalRelativePath`）。候选是选中的、
  /// 当前路径仍是原路径的行，且二者之一：没有整理目标（整理器早先不排外挂件的存量
  /// 任务），或是已落过外挂件意图（[videoDownloadCompanionFileKind]、目标 ≠ 当前）却
  /// 没改成名的行——整理在「视频已改名、外挂件还没改」之间崩溃后，重算的计划配不上
  /// 外挂件，旧意图留在行上，不认它就永远滞留。这类行自己的旧目标不算占用。
  static List<VideoCompanionMove> _strandedCompanionMoves(
    VideoDownloadJobRow job,
    List<VideoDownloadJobFileRow> rows,
  ) {
    const String Function(String) norm = _portableRelative;
    final List<VideoCompanionAnchor> videos = <VideoCompanionAnchor>[
      for (final VideoDownloadJobFileRow row in rows)
        if ((row.kind == 'video' || row.kind == 'extra') &&
            row.selected &&
            row.backendFileIndex != null &&
            row.targetRelativePath != null &&
            (rootRegistry
                    .tryResolveNullable(row.finalAbsolutePath)
                    ?.trim()
                    .isNotEmpty ??
                false) &&
            norm(row.currentRelativePath) == norm(row.targetRelativePath!))
          VideoCompanionAnchor(
            backendFileIndex: row.backendFileIndex!,
            sourceRelativePath: row.originalRelativePath,
            targetRelativePath: norm(row.targetRelativePath!),
          ),
    ];
    if (videos.isEmpty) return const <VideoCompanionMove>[];
    bool unmovedIntent(VideoDownloadJobFileRow row) =>
        row.kind == videoDownloadCompanionFileKind &&
        row.targetRelativePath != null &&
        norm(row.targetRelativePath!) != norm(row.currentRelativePath);
    final List<VideoDownloadJobFileRow> candidateRows =
        <VideoDownloadJobFileRow>[
          for (final VideoDownloadJobFileRow row in rows)
            if (row.kind != 'video' &&
                row.kind != 'extra' &&
                row.selected &&
                row.backendFileIndex != null &&
                (row.targetRelativePath == null || unmovedIntent(row)) &&
                norm(row.currentRelativePath) ==
                    norm(row.originalRelativePath) &&
                videoReleaseCompanionKindOf(row.originalRelativePath) != null)
              row,
        ];
    if (candidateRows.isEmpty) return const <VideoCompanionMove>[];
    final Set<int> candidateIds = <int>{
      for (final VideoDownloadJobFileRow row in candidateRows) row.id,
    };
    final List<VideoCompanionCandidate> candidates = <VideoCompanionCandidate>[
      for (final VideoDownloadJobFileRow row in candidateRows)
        VideoCompanionCandidate(
          backendFileIndex: row.backendFileIndex!,
          relativePath: row.originalRelativePath,
        ),
    ];
    final List<String?> persistedTargets = <String?>[
      for (final VideoDownloadJobFileRow row in rows) row.targetRelativePath,
    ];
    return planVideoReleaseCompanions(
      videos: videos,
      candidates: candidates,
      reservedTargets: <String>[
        for (final VideoDownloadJobFileRow row in rows) ...<String>[
          norm(row.currentRelativePath),
          if (row.targetRelativePath case final String target
              when !candidateIds.contains(row.id))
            norm(target),
        ],
      ],
      // 非法字符替身沿用这条任务落过的意图（与视频同一套，见
      // [videoOrganizationKeepsLegacyNames]，意图已落过，不看磁盘）。
      legacyUnderscoreNames: videoOrganizationKeepsLegacyNames(
        title: job.title,
        year: job.year,
        persistedTargets: persistedTargets,
        legacyRootExists: false,
        currentRootExists: false,
      ),
    );
  }

  /// 把电影任务改成剧集任务（BUG-2760，整理器判定种子是多集合集包）。
  ///
  /// 身份快照里的 TMDB / IMDb id 属于**电影**命名空间，不能拿去当剧集身份；
  /// 这里不改写快照，而是由 [VideoDownloadPipelineService._mediaReference] 在「快照 kind ≠ 任务 kind」时丢弃
  /// 这些 id（刮削改走媒体库自动识别）。旧行没有快照时先按改判前的形态补写一份，
  /// 让这条判据对它同样成立。
  Future<VideoDownloadJobRow> _reclassifyMovieJobAsEpisodic(
    VideoDownloadJobRow job,
  ) async {
    _pipeline._ensureLeaseHeld();
    fushiDebugPrint(
      '[download-organize] ${job.jobId}: movie job holds a multi-episode '
      'pack, reclassifying as tv',
    );
    await _pipeline.database.updateVideoDownloadJob(
      job.jobId,
      VideoDownloadJobsCompanion(
        mediaKind: Value<String>(VideoMetadataMediaKind.tv.name),
        discoveryCategory:
            job.discoveryCategory == VideoDiscoveryCategory.movie.name
            ? Value<String?>(VideoDiscoveryCategory.tv.name)
            : const Value<String?>.absent(),
        identityJson: job.identityJson == null
            ? Value<String?>(
                encodeVideoMediaReference(_pipeline._mediaReference(job)),
              )
            : const Value<String?>.absent(),
        updatedAt: Value<int>(_pipeline._now().millisecondsSinceEpoch),
      ),
    );
    _pipeline._ensureLeaseHeld();
    return await _pipeline.database.getVideoDownloadJob(job.jobId) ?? job;
  }

  /// 把剧集任务改成单部正片的电影任务（9Fpg5zXriP，整理器判定种子里只有一部
  /// 无集号正片，见 [VideoOrganizationPlan.standaloneFeatureTitle]）。
  ///
  /// 剧集身份描述的是**另一部作品**（TV 版）：它的 TMDB / IMDb / MAL / AniDB id、
  /// 原名与别名，不论哪家资料源都不属于这部正片（剧场版在 AniDB / MAL / TMDB 都是
  /// 独立条目）。与 BUG-2760 只丢 TMDB / IMDb 不同，这里**整份清掉**身份快照与
  /// `metadata_provider` / `external_id`：保留任何一个 id，scrape 阶段与库内补刮
  /// （[videoDownloadJobConfirmedLookups]）都会把剧场版绑回 TV 版。清掉后刮削改走
  /// 媒体库自动识别（AniDB ED2K 哈希按文件认得出剧场版自己的条目）。
  ///
  /// 任务标题 / 年份 / 季号同步改成按文件取的名字、无年份、无季——它们是整理
  /// 目标路径的输入，崩溃重放以电影请求重算必须得到同一条路径。
  Future<VideoDownloadJobRow> _reclassifySeriesJobAsStandaloneFeature(
    VideoDownloadJobRow job,
    String featureTitle,
  ) async {
    _pipeline._ensureLeaseHeld();
    fushiDebugPrint(
      '[download-organize] ${job.jobId}: tv job holds a single standalone '
      'feature, reclassifying as movie "$featureTitle"',
    );
    await _pipeline.database.updateVideoDownloadJob(
      job.jobId,
      VideoDownloadJobsCompanion(
        mediaKind: Value<String>(VideoMetadataMediaKind.movie.name),
        discoveryCategory:
            job.discoveryCategory == VideoDiscoveryCategory.tv.name
            ? Value<String?>(VideoDiscoveryCategory.movie.name)
            : const Value<String?>.absent(),
        identityJson: const Value<String?>(null),
        metadataProvider: const Value<String?>(null),
        externalId: const Value<String?>(null),
        title: Value<String>(featureTitle),
        year: const Value<int?>(null),
        season: const Value<int?>(null),
        updatedAt: Value<int>(_pipeline._now().millisecondsSinceEpoch),
      ),
    );
    _pipeline._ensureLeaseHeld();
    return await _pipeline.database.getVideoDownloadJob(job.jobId) ?? job;
  }

  /// 这条任务的整理是否沿用旧的 `_` 替身（判据见
  /// [videoOrganizationKeepsLegacyNames]）：已落过的整理意图（崩溃重放）优先，
  /// 其次看来源库根下哪种规则的作品目录已经存在。
  Future<bool> _keepsLegacyOrganizationNames(
    VideoDownloadJobRow job,
    List<VideoDownloadJobFileRow> rows,
    String sourceRoot,
  ) async {
    Future<bool> rootExists({required bool legacy}) async {
      try {
        return await Directory(
          p.join(
            sourceRoot,
            videoOrganizationDisplayRoot(job.title, job.year, legacy: legacy),
          ),
        ).exists();
      } on FormatException {
        return false;
      }
    }

    return videoOrganizationKeepsLegacyNames(
      title: job.title,
      year: job.year,
      persistedTargets: <String?>[
        for (final VideoDownloadJobFileRow row in rows) row.targetRelativePath,
      ],
      legacyRootExists: await rootExists(legacy: true),
      currentRootExists: await rootExists(legacy: false),
    );
  }

  /// 这条任务的文件名末尾的裸数字算不算季号：与订阅、去重同一份名字判据，只有这条任务落过的
  /// 整理意图盖过它（崩溃重放必须算出同一组目标）。
  Future<VideoReleaseSeasons> _releaseSeasonsOf(
    VideoDownloadJobRow job,
    List<VideoDownloadJobFileRow> rows,
  ) async {
    final Map<(String, int), bool> settled = <(String, int), bool>{};
    for (final VideoDownloadJobFileRow row in rows) {
      final int? season = row.season;
      if (row.targetRelativePath == null || season == null) continue;
      final List<String> segments = row.originalRelativePath.split(
        RegExp(r'[\\/]'),
      );
      final TrailingSeason? directory = segments.length < 2
          ? null
          : FilenameParser.takeTrailingNumericSeason(
              FilenameParser.parse(segments[segments.length - 2]).title,
            );
      for (final (String, int) clue in <(String, int)>[
        ?VideoReleaseSeasons.clueOf(parseVideoFilename(segments.last)),
        if (directory != null)
          VideoReleaseSeasons.clueKey(directory.title, directory.season),
      ]) {
        settled[clue] = (settled[clue] ?? false) || season == clue.$2;
      }
    }
    final VideoMediaReference media = _pipeline._mediaReference(job);
    final VideoLibraryPresence presence = await resolveVideoLibraryPresence(
      _pipeline.database,
      metadataProvider: job.metadataProvider ?? '',
      externalId: job.externalId ?? '',
      sameWorkIdentities: videoDiscoverySameScopeIdentities(media),
      mediaKind: media.mediaKind,
      mainTitles: <String>[job.title, ...media.mainTitles],
    );
    _pipeline._ensureLeaseHeld();
    return presence.releaseSeasons.withSettled(settled);
  }

  Future<void> _persistOrganizationIntent(
    VideoDownloadJobRow job,
    VideoOrganizationPlan plan,
    List<TorrentFileEntry> backendFiles,
  ) async {
    _pipeline._ensureLeaseHeld();
    final Map<int, TorrentFileEntry> files = <int, TorrentFileEntry>{
      for (final TorrentFileEntry file in backendFiles) file.index: file,
    };
    final int now = _pipeline._now().millisecondsSinceEpoch;
    // 发布载荷形态先于文件行落库（materialize）：崩溃重放时整理意图已在、不再重算计划
    // （[_organizedFilesExist]），之后的阶段只读这一列。
    await _pipeline.database.updateVideoDownloadJob(
      job.jobId,
      VideoDownloadJobsCompanion(
        releasePayload: Value<String?>(ReleasePayload.ofPlan(plan).stored),
        updatedAt: Value<int>(now),
      ),
    );
    _pipeline._ensureLeaseHeld();
    // 同一个后端下标有几行时认第一行，与 [_jobFileByIndex] 同一口径。
    final Map<int, VideoDownloadJobFileRow> rowsByIndex =
        <int, VideoDownloadJobFileRow>{};
    for (final VideoDownloadJobFileRow row
        in await _pipeline.database.getVideoDownloadJobFiles(job.jobId)) {
      if (row.backendFileIndex case final int index) {
        rowsByIndex.putIfAbsent(index, () => row);
      }
    }
    _pipeline._ensureLeaseHeld();
    await _pipeline.database.writeVideoDownloadJobFiles(
      updates: <int, VideoDownloadJobFilesCompanion>{
        for (final VideoOrganizationFilePlan file in plan.files)
          if (rowsByIndex[file.backendFileIndex]
              case final VideoDownloadJobFileRow row)
            row.id: VideoDownloadJobFilesCompanion(
              targetRelativePath: Value<String?>(file.targetRelativePath),
              // 意图还不是落位（见 [_recordPlacedFiles]）；旧版本在这里就写了落位
              // 路径，没有落位凭据的重排时清掉。
              finalAbsolutePath: isVideoFilePlacedByJob(job, row)
                  ? const Value<StoredPath?>.absent()
                  : const Value<StoredPath?>(null),
              // 同包并列作品也是 `video`，靠「无集号」区分（见
              // [ReleasePayload.isSiblingWork]）；原盘里的文件（BUG-4245）是 `other`，入库
              // 按整盘走（[videoDownloadJobDiscs] 从路径认回盘）；外挂件不当视频入库。
              kind: Value<String>(file.jobFileKind),
              season: Value<int?>(file.seasonNumber),
              episode: Value<int?>(file.episodeNumber),
              sizeBytes: Value<int?>(files[file.backendFileIndex]?.size),
              updatedAt: Value<int>(now),
            ),
      },
    );
  }

  Future<void> _advanceToSubtitle(
    VideoDownloadJobRow job,
    List<VideoDownloadJobFileRow> rows,
  ) async {
    String? root;
    for (final VideoDownloadJobFileRow row in rows) {
      final String? relative = row.targetRelativePath;
      if (relative != null && relative.contains('/')) {
        root = relative.substring(0, relative.indexOf('/'));
        break;
      }
    }
    await _pipeline._advance(
      job,
      VideoDownloadJobStage.subtitle,
      targetRelativeRoot: root,
    );
  }

  /// 计划里的文件是否都已由本任务落位且大小齐全。只看「目标位置有同样大小的文件」不够：
  /// 那可能是库里原有的一份，所以没有落位凭据的行还要后端证明种子就在来源根下。
  Future<bool> _organizedFilesExist(
    VideoDownloadJobRow job,
    List<VideoDownloadJobFileRow> rows,
    MediaSourceRow source,
    VideoDownloadBackendBinding binding,
    String hash,
  ) async {
    final List<VideoDownloadJobFileRow> planned = rows
        .where((VideoDownloadJobFileRow row) => row.targetRelativePath != null)
        .toList();
    if (planned.isEmpty) return false;
    for (final VideoDownloadJobFileRow row in planned) {
      final File file = File(
        rootRegistry.tryResolveNullable(row.finalAbsolutePath) ??
            _targetLocalPath(source.rootPath, row.targetRelativePath!),
      );
      if (!await file.exists()) return false;
      if (row.sizeBytes != null && await file.length() != row.sizeBytes) {
        return false;
      }
    }
    if (planned.every(
      (VideoDownloadJobFileRow row) => isVideoFilePlacedByJob(job, row),
    )) {
      return true;
    }
    if (!_placedInBackend(planned, await binding.backend.listFiles(hash))) {
      return false;
    }
    final TorrentSnapshot? torrent = await findTorrentByHash(
      binding.backend,
      hash,
    );
    final String? localSavePath = torrent == null
        ? null
        : videoDownloadRemoteToLocal(
            _pipeline._effectivePathMappings(
              binding,
              observedSavePath: torrent.savePath,
              sourceRoot: source.rootPath,
            ),
            torrent.savePath,
          );
    return localSavePath != null &&
        platformPathKey(localSavePath) == platformPathKey(source.rootPath);
  }

  Future<void> _markFilesOrganized(List<VideoDownloadJobFileRow> rows) async {
    final int now = _pipeline._now().millisecondsSinceEpoch;
    _pipeline._ensureLeaseHeld();
    await _pipeline.database.writeVideoDownloadJobFiles(
      updates: <int, VideoDownloadJobFilesCompanion>{
        for (final VideoDownloadJobFileRow row in rows)
          if (row.finalAbsolutePath != null)
            row.id: VideoDownloadJobFilesCompanion(
              status: const Value<String>(VideoDownloadJobFileStatus.organized),
              updatedAt: Value<int>(now),
            ),
      },
    );
  }

  @override
  Future<void> installSubtitles(VideoDownloadJobRow job) async {
    final VideoDownloadSubtitlePolicy policy =
        VideoDownloadSubtitlePolicy.values.asNameMap()[job.subtitlePolicy] ??
        VideoDownloadSubtitlePolicy.bestEffort;
    if (policy == VideoDownloadSubtitlePolicy.none) {
      await _pipeline._advance(job, VideoDownloadJobStage.import);
      return;
    }
    // 来源集合按「这一轮」借：宿主运行期间改了 key / 开关，下一轮字幕阶段就用新的；
    // 这一轮借到的用到本阶段结束，期间配置再变也不会被拔掉。
    final VideoSubtitleRegistryLease? lease = _pipeline.subtitleRegistrySource
        ?.acquire();
    if (lease == null) {
      if (policy == VideoDownloadSubtitlePolicy.required) {
        throw const VideoDownloadPipelineActionRequired(
          'Required subtitles are not configured on this device',
        );
      }
      await _pipeline._advance(job, VideoDownloadJobStage.import);
      return;
    }
    engineLog.logDiagnostic(
      'VideoDownloadPipeline',
      'subtitle stage ${job.jobId}: sources '
          '${lease.registry.providers.map((VideoSubtitleProvider p) => p.id).join('+')}',
    );
    try {
      await _installSubtitlesWith(
        job,
        policy,
        lease.registry,
        _pipeline._subtitleLanguages(),
      );
    } finally {
      lease.release();
    }
  }

  Future<void> _installSubtitlesWith(
    VideoDownloadJobRow job,
    VideoDownloadSubtitlePolicy policy,
    VideoSubtitleRegistry subtitleRegistry,
    VideoDownloadSubtitleLanguages languages,
  ) async {
    final List<String> preferredSubtitleLanguages = languages.preferred;
    // 只有原盘、没有散装视频（BUG-4245）：外挂字幕没有挂靠对象——盘的字幕是盘上
    // 自带的 PGS 轨，库里的成员是 `.mpls` / DVD title。不搜、不按 required 判失败。
    // 判据是显式的「有原盘且没有 video 行」：没有原盘、video 行又恰好没落盘路径
    // 的任务不在此列，仍走下面的 required 语义，不静默推进。
    final ReleasePayload payload = _pipeline._releasePayloadOf(job);
    if (!payload.hasLooseVideos) {
      await _pipeline._advance(job, VideoDownloadJobStage.import);
      return;
    }
    // 用户在选种对话框里手选的条目钉选（v185，拍板台 design-b3-n1-jimaku-pin）：只在
    // 这个条目里按包内真实文件名对位（请求带 `pinnedEntry`，registry 只问被钉的来源、
    // 来源按条目 id 直取）。钉选与任务上的手动选片不冲突：`attachSubtitleSelection`
    // 选了条目之外的字幕会清掉钉选，所以钉选还在时，持久化的选择都出自这个条目。
    final VideoDownloadSubtitlePin? pin = job.subtitlePin;
    final VideoSubtitlePinnedEntry? pinnedEntry = pin == null
        ? null
        : VideoSubtitlePinnedEntry.of(pin);
    // 按作品的字幕语言一次性解析：整条任务的所有分集共用同一个答案。
    final String? perWorkLanguage = await _resolvePerWorkSubtitleLanguage(job);
    _pipeline._ensureLeaseHeld();
    // 按作品的语言只提名次、不收窄搜索面：它来自字幕工作台的筛选记忆
    // （`jimaku_pref_langs`，选择即写），那是「列出来给我看」的 UI 筛选器，不是
    // 「这部番只下这个语言」的下载策略。塞进 `languages:`（provider 侧是服务端硬
    // 过滤参数）会让该语言没字幕的任务一条都下不到、policy=required 时直接变
    // needsAttention，而用户从没表达过这个意思，也没有任何入口能撤销（选「全部」
    // 刻意不写、偏好层没有 remove）。排序首选由下面的 `explicitLanguage` 负责。
    final List<String> searchLanguages;
    if (preferredSubtitleLanguages.isEmpty) {
      // 全局「不限」：保持不限。
      searchLanguages = const <String>[];
    } else if (perWorkLanguage == null) {
      searchLanguages = preferredSubtitleLanguages;
    } else {
      searchLanguages = <String>[
        perWorkLanguage,
        ...preferredSubtitleLanguages.where(
          (String language) => language != perWorkLanguage,
        ),
      ];
    }
    // 自动选片时钉了语言就只要这个语言，并作排序首选——那是用户在对话框里明说的下载
    // 意图，不是工作台的筛选记忆。没钉语言照全局 / 按作品语言走。续跑 / 手动选中的
    // 那一条（persistedSelection）是找回一条已经确定的远端条目，语言面由这条选择自己
    // 推出（见 [_exactRefindLanguages]），不套用任何一套策略语言。
    final String? pinnedLanguage = pin?.language;
    final List<String> autoSearchLanguages = pinnedLanguage == null
        ? searchLanguages
        : <String>[pinnedLanguage];
    final String? autoExplicitLanguage = pinnedLanguage ?? perWorkLanguage;
    final List<VideoDownloadJobFileRow> files =
        (await _pipeline.database.getVideoDownloadJobFiles(job.jobId))
            .where(
              (VideoDownloadJobFileRow row) =>
                  row.kind == 'video' && row.finalAbsolutePath != null,
            )
            .toList();
    // 多部电影一个种子（BUG-2007）：job 携带的身份只描述用户确认的那一部
    // （= 主片，与组织器抬正片同判据，见 [mainMovieDownloadFile]）。并列正片拿 job 标题去搜
    // 只会装上主片的字幕，这里直接跳过——等它们刮出各自规范身份后由刮削后
    // 字幕补齐链路（VideoSubtitleBackfillService）接手。
    final VideoDownloadJobFileRow? movieMain =
        job.mediaKind == VideoMetadataMediaKind.movie.name
        ? mainMovieDownloadFile(files, title: job.title)
        : null;
    bool anyInstalled = false;
    for (final VideoDownloadJobFileRow file in files) {
      if (movieMain != null && file.id != movieMain.id) continue;
      // 同包并列作品（kg41f2PGdC）同理：任务身份不是它的身份，按任务身份搜到的
      // 只会是本作的字幕。
      if (payload.isSiblingWork(file)) continue;
      final List<VideoDownloadJobSubtitleRow> existing = await _pipeline
          .database
          .getVideoDownloadJobSubtitles(job.jobId);
      final VideoDownloadJobSubtitleRow? prior = existing
          .where(
            (VideoDownloadJobSubtitleRow row) =>
                row.jobFileId == file.id &&
                row.status == VideoDownloadJobSubtitleStatus.placed,
          )
          .firstOrNull;
      if (prior?.status == VideoDownloadJobSubtitleStatus.placed &&
          prior?.finalPath != null &&
          await File(
            rootRegistry.localPathOrEmpty(prior!.finalPath!),
          ).exists()) {
        anyInstalled = true;
        continue;
      }
      final VideoDownloadJobSubtitleRow? resolving = existing
          .where(
            (VideoDownloadJobSubtitleRow row) =>
                row.jobFileId == file.id &&
                row.selectedSubtitleId != null &&
                row.status == VideoDownloadJobSubtitleStatus.resolving,
          )
          .firstOrNull;
      final VideoDownloadJobSubtitleRow? manual = existing
          .where(
            (VideoDownloadJobSubtitleRow row) =>
                row.jobFileId == null &&
                row.selectedSubtitleId != null &&
                row.status == VideoDownloadJobSubtitleStatus.pending &&
                (row.season == null || row.season == file.season) &&
                (row.episode == null || row.episode == file.episode),
          )
          .firstOrNull;
      // A resolving row is the durable choice made before the previous
      // download/write side effect. Re-resolve that exact provider item after
      // a restart instead of choosing a possibly different first result.
      final VideoDownloadJobSubtitleRow? persistedSelection =
          manual ?? resolving;
      final String subtitleId =
          persistedSelection?.subtitleId ?? '${job.jobId}:${file.id}';
      try {
        final File video = File(
          rootRegistry.localPathOrEmpty(file.finalAbsolutePath!),
        );
        final VideoSubtitleSearchRequest request = VideoSubtitleSearchRequest(
          media: _pipeline
              ._mediaReference(job)
              .copyWithEpisode(season: file.season, episode: file.episode),
          season: file.season,
          episode: file.episode,
          languages: persistedSelection == null
              ? autoSearchLanguages
              : _exactRefindLanguages(
                  selectionLanguage: persistedSelection.language,
                  searchLanguages: searchLanguages,
                ),
          pinnedEntry: pinnedEntry,
          fingerprint: LocalVideoFingerprint(
            fileSize: await video.length(),
            fileName: p.basename(video.path),
            openSubtitlesMovieHash: await computeOpenSubtitlesMovieHash(
              video.path,
            ),
          ),
        );
        final ProviderBatchResult<VideoSubtitleCandidate> result =
            await subtitleRegistry.search(request);
        _pipeline._ensureLeaseHeld();
        if (result.items.isEmpty) {
          final String message = subtitleRegistry.describeEmptySearch(
            result,
            request: request,
          );
          await _recordUnavailableSubtitle(job, file, subtitleId, message);
          if (policy == VideoDownloadSubtitlePolicy.required) {
            throw VideoDownloadPipelineActionRequired(message);
          }
          continue;
        }
        VideoSubtitleCandidate? candidate;
        if (persistedSelection != null) {
          for (final VideoSubtitleCandidate value in result.items) {
            if (value.providerId == persistedSelection.provider &&
                value.remoteId == persistedSelection.selectedSubtitleId) {
              candidate = value;
              break;
            }
          }
          if (candidate == null) {
            final String message = result.failures.isEmpty
                ? 'The selected subtitle is no longer available'
                : result.failures.first.message;
            await _recordUnavailableSubtitle(
              job,
              file,
              subtitleId,
              message,
              existingSelection: persistedSelection,
            );
            throw VideoDownloadPipelineActionRequired(message);
          }
        }
        // 自动选片时**先验证再采用**：下载候选字节，用时长/内容判据核一遍，不过
        // 就换下一个候选（BUG-1697）。旧实现直接 `result.items.first`，排序只按
        // provider 优先级与下载量，从不看内容——把整季合并文件装到某一集上是无声
        // 通过的。手动选中的候选（persistedSelection）不参与筛选：用户的显式选择
        // 优先于任何启发式。
        _VerifiedSubtitleBytes? verified;
        if (candidate == null) {
          final ({_VerifiedSubtitleBytes? picked, String? reason}) selection =
              await _selectVerifiedSubtitle(
                subtitleRegistry: subtitleRegistry,
                languages: languages,
                candidates: result.items,
                videoPath: video.path,
                explicitLanguage: autoExplicitLanguage,
              );
          verified = selection.picked;
          if (verified == null) {
            // 原因要说清是「都没通过校验」还是「一条都没下下来」——两者对用户是
            // 不同的动作（改条目 vs 查网络）。
            final String message =
                selection.reason ??
                'No subtitle candidate could be verified against this video';
            await _recordUnavailableSubtitle(job, file, subtitleId, message);
            if (policy == VideoDownloadSubtitlePolicy.required) {
              throw VideoDownloadPipelineActionRequired(message);
            }
            continue;
          }
          candidate = verified.candidate;
        }
        final String extension =
            VideoDownloadPipelineService._safeSubtitleExtension(
              candidate.fileName,
            );
        final String language = candidate.language.trim().isEmpty
            ? 'und'
            : candidate.language.trim().toLowerCase();
        final String initialTarget = p.join(
          p.dirname(video.path),
          '${p.basenameWithoutExtension(video.path)}.$language$extension',
        );
        final int now = _pipeline._now().millisecondsSinceEpoch;
        final String initialTempPath = '$initialTarget.${job.jobId}.fushi.tmp';
        // Persist the selected remote identity before downloading its temporary
        // payload. OpenSubtitles/Jimaku URLs themselves are never persisted.
        await _pipeline.database.upsertVideoDownloadJobSubtitle(
          VideoDownloadJobSubtitlesCompanion(
            subtitleId: Value<String>(subtitleId),
            jobId: Value<String>(job.jobId),
            jobFileId: Value<int?>(file.id),
            provider: Value<String>(candidate.providerId),
            selectedSubtitleId: Value<String?>(candidate.remoteId),
            language: Value<String?>(language),
            season: Value<int?>(file.season),
            episode: Value<int?>(file.episode),
            originalFileName: Value<String?>(candidate.fileName),
            stagedPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(initialTempPath),
            ),
            finalPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(initialTarget),
            ),
            status: const Value<String>(
              VideoDownloadJobSubtitleStatus.resolving,
            ),
            createdAt: Value<int>(persistedSelection?.createdAt ?? now),
            updatedAt: Value<int>(now),
          ),
        );
        // 自动路径已经在校验时下过一次字节，直接复用——校验不该让每条字幕多下
        // 一遍。手动/续跑路径没验过，这里才真去下。
        final VideoSubtitleDownload download =
            verified?.download ?? await subtitleRegistry.download(candidate);
        _pipeline._ensureLeaseHeld();
        // 打包源（SubDL 的 zip）的候选名只是下载前的猜测 `<release>.srt`，真实扩展名
        // 要解包后才知道：sidecar 扩展名以 `download.fileName` 为准（空才回退候选名），
        // 否则 ASS/VTT 会被装成 `.srt`——时轴校验按内容解析、拦不住这个。
        final String resolvedFileName = download.fileName.trim().isEmpty
            ? candidate.fileName
            : download.fileName;
        final String resolvedExtension =
            VideoDownloadPipelineService._safeSubtitleExtension(
              resolvedFileName,
            );
        final String resolvedInitialTarget = resolvedExtension == extension
            ? initialTarget
            : p.join(
                p.dirname(video.path),
                '${p.basenameWithoutExtension(video.path)}'
                '.$language$resolvedExtension',
              );
        final Uint8List subtitleBytes = await _pipeline._sidecarBytes(
          download.bytes,
          videoPath: video.path,
          initialTarget: resolvedInitialTarget,
        );
        _pipeline._ensureLeaseHeld();
        final String selectedTarget = await _selectSidecarTarget(
          bytes: subtitleBytes,
          initialTarget: resolvedInitialTarget,
        );
        final String tempPath = '$selectedTarget.${job.jobId}.fushi.tmp';
        // The exact conflict-free destination is another durable intent. If
        // the process exits after rename but before `placed`, the next run
        // downloads the same selected item, verifies content at this path and
        // adopts it without creating a second sidecar.
        await _pipeline.database.updateVideoDownloadJobSubtitle(
          subtitleId,
          VideoDownloadJobSubtitlesCompanion(
            originalFileName: Value<String?>(resolvedFileName),
            stagedPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(tempPath),
            ),
            finalPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(selectedTarget),
            ),
            updatedAt: Value<int>(_pipeline._now().millisecondsSinceEpoch),
          ),
        );
        _pipeline._ensureLeaseHeld();
        final String installed = await _installSidecarAtTargetAtomically(
          bytes: subtitleBytes,
          target: selectedTarget,
          tempPath: tempPath,
        );
        _pipeline._ensureLeaseHeld();
        await _pipeline.database.updateVideoDownloadJobSubtitle(
          subtitleId,
          VideoDownloadJobSubtitlesCompanion(
            stagedPath: const Value<StoredPath?>(null),
            finalPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(installed),
            ),
            status: const Value<String>(VideoDownloadJobSubtitleStatus.placed),
            error: const Value<String?>(null),
            updatedAt: Value<int>(_pipeline._now().millisecondsSinceEpoch),
          ),
        );
        anyInstalled = true;
      } on VideoDownloadPipelineActionRequired {
        rethrow;
      } on NativeLibraryUnavailableError {
        rethrow;
      } catch (error) {
        await _recordUnavailableSubtitle(
          job,
          file,
          subtitleId,
          VideoDownloadPipelineService._safeError(error.toString()),
          existingSelection: persistedSelection,
        );
        if (policy == VideoDownloadSubtitlePolicy.required) rethrow;
      }
    }
    if (policy == VideoDownloadSubtitlePolicy.required && !anyInstalled) {
      throw const VideoDownloadPipelineActionRequired(
        'Required subtitles could not be installed',
      );
    }
    await _pipeline._advance(job, VideoDownloadJobStage.import);
  }

  /// 问 [subtitleLanguageResolver] 这部作品要什么字幕语言。null = 没接解析器 /
  /// 它不表态。异常原样冒泡，由阶段执行器统一按可重试 / needsAttention 处理。
  Future<String?> _resolvePerWorkSubtitleLanguage(
    VideoDownloadJobRow job,
  ) async {
    final VideoDownloadSubtitleLanguageResolver? resolver =
        _pipeline.subtitleLanguageResolver;
    if (resolver == null) return null;
    final String? code = await resolver(
      VideoDownloadSubtitleLanguageQuery(
        jobId: job.jobId,
        title: job.title,
        year: job.year,
        metadataProvider: job.metadataProvider,
        externalId: job.externalId,
      ),
    );
    final String normalized = code?.trim() ?? '';
    return normalized.isEmpty ? null : normalized;
  }

  /// 依次下载 [candidates] 并做时长/内容校验，返回**第一个通过**的候选及其字节。
  ///
  /// 为什么要真下下来才能判：判据看的是字幕内容本身（最后一句结束在哪），搜索
  /// 结果里只有文件名和体积。体积判不了——同样 40KB 的 ass 可能是一集也可能是
  /// 整季。
  ///
  /// [kSubtitleVerifyMaxCandidates] 是硬上界：候选可能有几十条（多语言 × 多压制
  /// 组），全下一遍既慢又是对来源站的滥用。试完前 N 条还没通过就放弃，让用户
  /// 手动选——那时候自动匹配本来也不该硬猜。
  ///
  /// 探不到视频时长（缺 ffprobe / 超时）时判据退化成只做内容自检，**绝不因为
  /// 探测失败就拒收**。
  Future<({_VerifiedSubtitleBytes? picked, String? reason})>
  _selectVerifiedSubtitle({
    required VideoSubtitleRegistry subtitleRegistry,
    required VideoDownloadSubtitleLanguages languages,
    required List<VideoSubtitleCandidate> candidates,
    required String videoPath,
    String? explicitLanguage,
  }) async {
    if (candidates.isEmpty) {
      return (picked: null, reason: 'No subtitle candidate was returned');
    }
    // 一次 ffprobe 拿两件事实：时长（校验用）+ 音轨语言（选语言用）。
    final VideoProbeFacts facts = await probeVideoFacts(videoPath);
    _pipeline._ensureLeaseHeld();
    final KnownVideoDuration? known = facts.durationMs == null
        ? null
        : KnownVideoDuration.probed(facts.durationMs!);
    // 默认取**视频自己的语言**：按作品的解析器 / 设置里显式选过就用那个，否则用
    // 音轨自报的语言。这里是**排序**不是过滤——只有英文字幕的日语番仍然配得上，
    // 只是排在后面。
    final String? preferredLanguage = resolveSubtitleDownloadLanguage(
      explicitSubtitlePreference:
          explicitLanguage ?? languages.preferred.firstOrNull,
      contentMetadataLanguage: facts.primaryAudioLanguage,
      globalDefaultContentLanguage: languages.defaultContentLanguage,
    );
    final List<VideoSubtitleCandidate> ordered = rankByPreferredLanguage(
      candidates,
      preferredLanguage,
      (VideoSubtitleCandidate c) => c.language,
    );
    String? lastRejection;
    String? lastDownloadError;
    final int limit = ordered.length < kSubtitleVerifyMaxCandidates
        ? ordered.length
        : kSubtitleVerifyMaxCandidates;
    for (int i = 0; i < limit; i++) {
      final VideoSubtitleCandidate candidate = ordered[i];
      final VideoSubtitleDownload download;
      try {
        download = await subtitleRegistry.download(candidate);
      } on Object catch (error) {
        // 单条下载失败不该中断整轮筛选——下一条可能好好的。
        lastDownloadError = VideoDownloadPipelineService._safeError(
          error.toString(),
        );
        fushiDebugPrint(
          '[subtitle] candidate download failed '
          '(${candidate.providerId}:${candidate.remoteId}): $error',
        );
        continue;
      }
      _pipeline._ensureLeaseHeld();
      final SubtitleTimingCheck check = checkSubtitleTiming(
        summarizeSubtitleTiming(await decodeTextBytes(download.bytes)),
        video: known,
      );
      if (!check.rejected) {
        return (
          picked: _VerifiedSubtitleBytes(
            candidate: candidate,
            download: download,
          ),
          reason: null,
        );
      }
      lastRejection = check.detail;
      fushiDebugPrint(
        '[subtitle] rejected candidate '
        '"${candidate.fileName}": ${check.detail}',
      );
    }
    // 一条都没通过就不退而求其次：硬装一个只会让用户以为自动匹配好了，而错字幕
    // 比没字幕更难发现。原因分两类回给调用方——「都没通过校验」要改条目，
    // 「一条都没下下来」要查网络。
    if (lastRejection != null) {
      return (
        picked: null,
        reason: 'No subtitle candidate matched this video ($lastRejection)',
      );
    }
    return (
      picked: null,
      reason: lastDownloadError == null
          ? 'No subtitle candidate could be downloaded'
          : 'Subtitle download failed: $lastDownloadError',
    );
  }

  Future<void> _recordUnavailableSubtitle(
    VideoDownloadJobRow job,
    VideoDownloadJobFileRow file,
    String subtitleId,
    String error, {
    VideoDownloadJobSubtitleRow? existingSelection,
  }) async {
    final int now = _pipeline._now().millisecondsSinceEpoch;
    if (existingSelection != null) {
      await _pipeline.database.updateVideoDownloadJobSubtitle(
        subtitleId,
        VideoDownloadJobSubtitlesCompanion(
          jobFileId: Value<int?>(file.id),
          status: const Value<String>(
            VideoDownloadJobSubtitleStatus.unavailable,
          ),
          error: Value<String?>(VideoDownloadPipelineService._safeError(error)),
          updatedAt: Value<int>(now),
        ),
      );
      return;
    }
    await _pipeline.database.upsertVideoDownloadJobSubtitle(
      VideoDownloadJobSubtitlesCompanion(
        subtitleId: Value<String>(subtitleId),
        jobId: Value<String>(job.jobId),
        jobFileId: Value<int?>(file.id),
        provider: const Value<String>('auto'),
        season: Value<int?>(file.season),
        episode: Value<int?>(file.episode),
        status: const Value<String>(VideoDownloadJobSubtitleStatus.unavailable),
        error: Value<String?>(VideoDownloadPipelineService._safeError(error)),
        createdAt: Value<int>(now),
        updatedAt: Value<int>(now),
      ),
    );
  }

  Future<String> _selectSidecarTarget({
    required List<int> bytes,
    required String initialTarget,
  }) async {
    final Digest incoming = sha256.convert(bytes);
    for (final String target in _pipeline._sidecarTargetCandidates(
      initialTarget,
    )) {
      final File existing = File(target);
      if (!await existing.exists()) return target;
      if (sha256.convert(await existing.readAsBytes()) == incoming) {
        return target;
      }
    }
    throw const VideoDownloadPipelineActionRequired(
      'No conflict-free subtitle target is available',
    );
  }

  Future<String> _installSidecarAtTargetAtomically({
    required List<int> bytes,
    required String target,
    required String tempPath,
  }) async {
    final File existing = File(target);
    if (await existing.exists()) {
      if (sha256.convert(await existing.readAsBytes()) ==
          sha256.convert(bytes)) {
        return target;
      }
      throw const VideoDownloadPipelineActionRequired(
        'Subtitle target changed while installing; nothing was overwritten',
      );
    }
    final File temp = File(tempPath);
    if (await temp.exists()) await temp.delete();
    await temp.writeAsBytes(bytes, flush: true);
    if (await File(target).exists()) {
      await temp.delete();
      throw const VideoDownloadPipelineActionRequired(
        'Subtitle target changed while installing; nothing was overwritten',
      );
    }
    await temp.rename(target);
    return target;
  }

  @override
  Future<void> importMedia(VideoDownloadJobRow job) async {
    final MediaSourceRow source = await _pipeline._managedSource(job);
    await _pipeline._importer.importOrganizedVideos(
      job,
      _OrganizedVideoImportScope.managed(source),
    );
  }

  @override
  Future<void> scrape(VideoDownloadJobRow job) async {
    final MediaSourceRow source = await _pipeline._managedSource(job);
    final VideoMetadataLookup? lookup = videoDownloadJobConfirmedLookup(job);
    final VideoMetadataMediaKind? mediaKind = VideoMetadataMediaKind.values
        .asNameMap()[job.mediaKind];
    if (lookup == null || mediaKind == null) {
      // 防御分支：import 阶段的闸已保证只有带 MAL/TMDB 身份的任务进到这里。
      // 万一（旧行重试/竞态）没有身份，按同一判据正常完成而不是卡死。
      await _pipeline._cleanup.complete(job);
      return;
    }
    // 「按文件夹」来源只整理不刮削（来源设置里就是这么说的，计划器对它恒空）：
    // 文件已就位、库里可见，任务按完成收口，而不是报一条看不懂的映射失败。
    if (source.videoGroupingMode == 'folder') {
      fushiDebugPrint(
        '[download-scrape] ${job.jobId}: managed source ${source.id} groups '
        'by folder, skipping metadata scrape',
      );
      await _pipeline._cleanup.complete(job);
      return;
    }
    final List<VideoDownloadJobFileRow> rows = await _pipeline.database
        .getVideoDownloadJobFiles(job.jobId);
    final Set<String> importedPaths = rows
        .where((VideoDownloadJobFileRow row) => row.kind == 'video')
        .map((VideoDownloadJobFileRow row) => row.finalAbsolutePath)
        .whereType<StoredPath>()
        .map(rootRegistry.tryResolve)
        .whereType<String>()
        .map(normalizeVideoPath)
        .toSet();
    // 导入的文件物理上就在托管来源根目录里，库里的行必须归这个来源——扫描器
    // 抢先按别的（重叠的）来源建了行、或旧行挂在已删来源上时，计划器按
    // `source_id` 过滤会看不到它们，整条任务就落成「映射不回来源」。
    final List<String> unindexed = <String>[];
    final Set<String> strays = <String>{};
    // 逐个按 `video_books(video_path)` 索引查（BUG-5878），不整表读。
    for (final String importedPath in importedPaths) {
      final VideoBookRow? book = await _pipeline._videoRepository
          .findByVideoPath(importedPath);
      if (book == null) {
        unindexed.add(importedPath);
        continue;
      }
      if (book.sourceId != source.id) {
        fushiDebugPrint(
          '[download-scrape] ${job.jobId}: ${book.bookUid} was indexed under '
          'source ${book.sourceId}, reassigning to managed source '
          '${source.id}',
        );
        strays.add(book.bookUid);
      }
    }
    // 原盘（BUG-4245）的库行是盘上的标题（`.mpls` / DVD title），按盘根认回，
    // 同样必须归托管来源。
    final List<VideoDownloadJobDisc> discs = videoDownloadJobDiscs(rows);
    if (discs.isNotEmpty) {
      final Set<String> discRoots = <String>{
        for (final VideoDownloadJobDisc disc in discs)
          normalizeVideoPath(disc.rootPath),
      };
      for (final VideoBookRow book
          in await _pipeline.database.allVideoBooks()) {
        final String? root = discRootForMemberPath(
          rootRegistry.localPathOrEmpty(book.videoPath),
        );
        if (root == null || !discRoots.contains(normalizeVideoPath(root))) {
          continue;
        }
        if (book.sourceId != source.id) {
          strays.add(book.bookUid);
        }
      }
    }
    if (strays.isNotEmpty) {
      await _pipeline.database.assignVideoBooksSource(strays, source.id);
    }
    _pipeline._ensureLeaseHeld();
    if (unindexed.isNotEmpty) {
      throw VideoDownloadPipelineActionRequired(
        'Imported media is missing from the video library: '
        '${unindexed.join(', ')}',
      );
    }
    final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
      _pipeline.database,
    ).plan(source);
    _pipeline._ensureLeaseHeld();
    final List<VideoSourceScrapeWork> pathMatches = downloadJobPathMatches(
      rows,
      works,
    );
    // 与库内补刮 / 整源刮削同一个「任务 → 作品」判据（download_confirmed_identity）：
    // 散装视频的那一部 + 每张非特典原盘的盘作品（BUG-4245，多卷盘每卷一部）。
    final List<VideoSourceScrapeWork> targets = downloadJobWorks(
      job,
      rows,
      works,
    );
    final bool looseUnmapped =
        importedPaths.isNotEmpty && downloadJobWork(job, rows, works) == null;
    if (targets.isEmpty || looseUnmapped) {
      // 把「为什么」说出来：是计划器压根没看到这些文件（附件分类 / 归属），还是
      // 看到了却分在多个作品里且没有一个是本任务的合集。
      final String detail = pathMatches.isEmpty
          ? 'none of ${importedPaths.length} imported file(s) belong to a '
                'scrapable work of source ${source.id} '
                '(${works.length} work(s) planned)'
          : '${importedPaths.length} imported file(s) spread over '
                '${pathMatches.length} works '
                '(${pathMatches.map((VideoSourceScrapeWork value) => value.stableKey).join(', ')}), '
                'none is collection ${job.collectionId}';
      throw VideoDownloadPipelineActionRequired(
        'Imported media could not be mapped exactly back to its managed '
        'source: ${discs.isNotEmpty && importedPaths.isEmpty ? 'none of ${discs.length} downloaded disc(s) became a scrapable work of source ${source.id} (${works.length} work(s) planned)' : detail}',
      );
    }
    for (final VideoSourceScrapeWork work in targets) {
      final report = await _pipeline.scrapeCoordinator.scrapeImportedWork(
        work,
        lookup: lookup,
      );
      _pipeline._ensureLeaseHeld();
      _pipeline.database.notifyVideoLibraryChanged();
      if (report.failedOnlyBecauseProviderUnavailable) {
        // 资料源临时连不上（Jikan 504 之类）：文件已在库，身份已确认，过一会儿原样
        // 再刮就行——走任务的退避重试，不停在「需要处理」。
        throw VideoDownloadScrapeProviderUnavailable(
          report.errors.first.message,
        );
      }
      if (report.cancelled ||
          report.failedWorks > 0 ||
          report.pendingConfirmations > 0 ||
          report.succeededWorks == 0) {
        final String message = report.errors.isNotEmpty
            ? report.errors.first.message
            : report.warnings.isNotEmpty
            ? report.warnings.first.message
            : 'Exact metadata scrape did not complete';
        throw VideoDownloadPipelineActionRequired(message);
      }
    }
    await _pipeline._cleanup.complete(job);
  }

  @override
  Future<int> repairStrandedCompanions(
    VideoDownloadJobRow job,
    List<String> movedFrom,
  ) async {
    if (job.lifecycle == VideoDownloadJobLifecycle.cancelled) return 0;
    if (job.lifecycle != VideoDownloadJobLifecycle.completed &&
        !const <String>{
          VideoDownloadJobStage.subtitle,
          VideoDownloadJobStage.import,
          VideoDownloadJobStage.scrape,
        }.contains(job.stage)) {
      return 0;
    }
    try {
      // 先只看行：没有可配对的滞留外挂件就不碰后端（绝大多数任务）。
      final List<VideoDownloadJobFileRow> rows = await _pipeline.database
          .getVideoDownloadJobFiles(job.jobId);
      if (_strandedCompanionMoves(job, rows).isEmpty) return 0;
      final String torrentId = (job.backendTaskId ?? job.torrentHash ?? '')
          .trim();
      return await _relocateStrandedCompanions(
        job,
        backend: await _seedingBackendOf(job, torrentId),
        torrentId: torrentId,
        movedFrom: movedFrom,
      );
    } on Object catch (error, stack) {
      engineLog.log(
        'VideoDownloadCompanions',
        'Skip job ${job.jobId}: failed to relocate release companions: '
            '$error',
        stack,
      );
      return 0;
    }
  }

  /// [job] 的种子此刻所在的后端；种子已经不在任何后端里（没有引擎在读它的文件）→ null。
  ///
  /// 「不在」只有两种确证：任务行上的种子身份已清（做种已摘，
  /// [VideoDownloadPipelineService._releaseCompletedSeeds]），或任务自己绑定的那台后端
  /// 连上了、确证没有这颗（[TorrentPresence.confirmedAbsent]，与摘种子同一判据）。后端
  /// 没配置 / 身份对不上 / 连不上照常抛（`_validateBackendBinding` /
  /// [TorrentBackendUnreachable]）；引擎里有、但不归本机（[TorrentPresence.heldElsewhere]），
  /// 或后端的「没有」不能当确证（[TorrentPresence.unconfirmed]，旧 host）同样抛——调用方
  /// 整条任务跳过：种子可能还在做种，不能绕过引擎在磁盘上动它的文件。
  Future<TorrentBackend?> _seedingBackendOf(
    VideoDownloadJobRow job,
    String torrentId,
  ) async {
    if (torrentId.isEmpty) return null;
    final VideoDownloadBackendBinding? binding = await _pipeline
        ._resolveBackend(job);
    VideoDownloadPipelineService._validateBackendBinding(job, binding);
    final TorrentBackend backend = binding!.backend;
    final TorrentPresence presence = await backend.torrentPresence(torrentId);
    if (presence == TorrentPresence.present) return backend;
    if (presence.confirmedAbsent) return null;
    throw StateError(
      'the backend cannot confirm that torrent $torrentId is gone '
      '(${presence.name}); its files may still be seeded',
    );
  }

  @override
  Future<bool> replayReleaseAudioHandOff(VideoDownloadJobRow job) async {
    final int? sourceId = job.targetSourceId;
    if (sourceId == null) return false;
    final MediaSourceRow? source = await _pipeline.database.getMediaSourceById(
      sourceId,
    );
    if (source == null || source.mediaKind != SourceLibraryKind.video.dbValue) {
      return false;
    }
    final List<VideoDownloadJobFileRow> rows = await _pipeline.database
        .getVideoDownloadJobFiles(job.jobId);
    if (!rows.any(
      (VideoDownloadJobFileRow r) =>
          r.status == VideoDownloadJobFileStatus.imported,
    )) {
      return false;
    }
    if (videoDownloadJobReleaseAudioPaths(
      sourceRoot: source.rootPath,
      files: rows,
    ).isEmpty) {
      return false;
    }
    await _pipeline._importer._handOffReleaseAudio(source, rows, job.jobId);
    return true;
  }

  /// 精确重找（续跑的 resolving 行 / 用户点名的 manual 行）用的语言面。
  ///
  /// 要找的是一条已经确定的远端条目，它自己的语言必须在搜索面里：resolving 行可能是
  /// 按钉选语言选出来的（钉 zh、全局只有 ja），manual 行可能是用户在别的语言里点的；
  /// 只套全局 / 按作品语言重搜，provider 侧的语言过滤（Jimaku 本地按
  /// `request.languages` 滤文件、其他来源是服务端硬过滤）就会把这条滤掉，续跑报
  /// 「已不可用」卡进需处理。[searchLanguages] 为空表示不限，保持不限。
  static List<String> _exactRefindLanguages({
    required String? selectionLanguage,
    required List<String> searchLanguages,
  }) {
    final String? language = selectionLanguage?.trim();
    if (searchLanguages.isEmpty || language == null || language.isEmpty) {
      return searchLanguages;
    }
    return <String>[
      language,
      ...searchLanguages.where((String value) => value != language),
    ];
  }
}
