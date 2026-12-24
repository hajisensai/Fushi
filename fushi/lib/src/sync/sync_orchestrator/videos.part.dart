part of '../sync_orchestrator.dart';

/// 文件阶段取的 host 视频清单最多带到进度阶段多久。
///
/// 进度阶段拿 host 断点与本机断点、基线做三方判定，host 那一侧必须是「刚取的」：
/// 文件阶段要读墓碑、逐个视频查文件 / 列目录，盘在休眠（NAS / 移动硬盘）时会拖
/// 上数秒到数十秒，这期间 host 上的断点可能已经变了。超过这个年龄就重取。
const Duration kHostVideoListReuseMaxAge = Duration(seconds: 2);

/// [SyncOrchestrator._syncVideosLive] 交给进度阶段的 host 视频清单，带着它的年龄
/// （从发出清单请求那一刻起算）。
class _HostVideoListSnapshot {
  _HostVideoListSnapshot(this.videos, this._age, this.pin);

  final List<RemoteVideoInfo> videos;

  /// 取清单之前会话所连的 host。
  final InterconnectHostPin pin;
  final Stopwatch _age;

  Duration get age => _age.elapsed;
}

/// 视频域互联 live 进度 / 上传 / 字幕同步的私有实现（B2 按域拆出）。
/// 公开入口 [SyncOrchestrator.syncVideoAssets] 留在本体；方法逐字搬自 SyncOrchestrator。
extension _SyncOrchestratorVideos on SyncOrchestrator {
  /// 一条 `VideoBooks` 行是否是可作为单文件上传的**本地**视频（[syncVideoAssets] 用）。
  ///
  /// 排除：流媒体（`streamSpecJson` 非空 / `videoPath` 为网络流地址——http(s) 与
  /// IPTV 频道的 rtsp / rtmp / udp …）——无本地字节可传；`.strm` 流指针——本地那份
  /// 只是一行地址，传给对端会被当视频下发、播不了；原盘成员（蓝光整卷 / 分集
  /// `.mpls`、DVD title）——路径本身不装媒体字节，整卷 `.mpls` 只是几百字节的索引，
  /// 分集与 DVD title 是虚拟路径（三者合起来就是 [videoPathLacksSingleMediaFile]）；
  /// 多集播放列表（`playlistJson` 非空）——单文件资产模型装不下多集（多集上传是
  /// 后续批的接缝，见 §2.6 seam）。
  bool _isUploadableLocalVideo(VideoBookRow v) {
    if (v.streamSpecJson != null) return false;
    if (v.playlistJson != null) return false;
    if (videoPathLacksSingleMediaFile(
      rootRegistry.localPathOrEmpty(v.videoPath),
    )) {
      return false;
    }
    return true;
  }

  /// 互联视频播放进度 live 双向同步（TODO-767 + TODO-816）。
  ///
  /// 同步基底 = 本机 `video_progress` 里有整条视频（集号 0）进度的 uid ∪ 本机视频行
  /// 的 uid（client 流式看的远端视频在本机没有行，进度同样落在 `video_progress`），
  /// 只对 host 也有的 uid 同步。本机进度的读写都经 [VideoProgressStore]（书架视频与
  /// 流式视频同一行），落地不建视频行（流式视频不污染书架）。
  ///
  /// 三方判定（BUG-3367）、冲突上报与逐条错误处理见共享模板 [_syncPositionsLive]。
  ///
  /// [hostVideos]：同一轮里 [_syncVideosLive] 刚取过、且之后没向 host 推过任何东西
  /// 的那份 host 清单；给了、且还没超过 [SyncOrchestrator.hostVideoListReuseMaxAge]
  /// 就不再取第二遍，超了照常重取（三方判定要的是 host 当下的断点）。本轮推过
  /// 视频时调用方传 null——进度排在上传之后，就是为了让刚推上去的那一项这一轮能
  /// 对上，那需要上传之后的清单。
  Future<void> _syncVideoProgressLive(
    SyncRunReport report,
    InterconnectSyncBackend backend, {
    _HostVideoListSnapshot? hostVideos,
  }) async {
    // 视频进度是 host-truth 模型：进度端点只对 host DB 里真实存在的视频可用。先取
    // host 视频清单（条目已带 positionMs / positionUpdatedAtMs，省去逐视频 GET），
    // 只对两端都有的视频同步；本地独有视频（host 无）无 host 真相可同步，跳过。
    //
    // 流媒体书（粘贴 URL / 网页视频站）没有字节可传、不走文件阶段，先在这里把行
    // 对齐（本机独有的注册给 host、host 新有的落到本机，拍板台 Z2OhxAjKVv），下面
    // 的本地基底与 host 清单就都包含它们，进度 / 播放偏好照常同步。推过东西时
    // 返回的是推之后重取的清单。
    //
    // 本机行表与整表偏好在这里各读一次，流媒体对齐与下面的进度 / 播放偏好共用（稳态
    // 一轮 SQL 条数与视频数无关，interconnect_progress_sweep_db_ops_test 钉着）；只有
    // 对齐真落了新行才重读行表。
    //
    // 先等 host 清单、再读本机快照（HBK-AUDIT-213）：清单 GET 可能要等好几秒，先读
    // 本机的话，这期间用户删掉的本机独有流媒体书仍在快照里，会被当成「本机有、host
    // 没有」注册给 host。推之前 [_pushStreamVideosLive] 还会逐条再确认一次。
    final _HostVideoListSnapshot? reused =
        hostVideos != null && hostVideos.age <= hostVideoListReuseMaxAge
        ? hostVideos
        : null;
    final InterconnectHostPin listedPin =
        reused?.pin ?? (await backend.liveHostScope()).pin;
    final List<RemoteVideoInfo> hostSnapshot =
        reused?.videos ?? await backend.listRemoteVideos();
    List<VideoBookRow> localRows = await _db.allVideoBooks();
    final Map<String, String> allPrefs = await _db.getAllPrefs();
    final VideoProgressStore progressStore = VideoProgressStore.of(_db);
    final Map<String, VideoProgress> progressByUid = <String, VideoProgress>{
      for (final VideoProgress p in await progressStore.readAll())
        if (p.key.episodeIndex == 0) p.key.videoUid: p,
    };
    final ({List<RemoteVideoInfo> hostList, bool pulled}) aligned =
        await _reconcileStreamVideosLive(
          report,
          backend,
          hostSnapshot,
          localRows: localRows,
          prefs: allPrefs,
        );
    final List<RemoteVideoInfo> hostList = aligned.hostList;
    if (aligned.pulled) localRows = await _db.allVideoBooks();

    // 基底：本机视频行 ∪ 有进度的 uid（含没有行的流式视频）。
    final Set<String> rowUids = <String>{
      for (final VideoBookRow video in localRows) video.bookUid,
    };
    final Set<String> localUids = <String>{...rowUids, ...progressByUid.keys};
    if (localUids.isEmpty) return;

    final Map<String, RemoteVideoInfo> hostById = <String, RemoteVideoInfo>{};
    for (final RemoteVideoInfo info in hostList) {
      hostById[info.id] = info;
    }
    // host 没有、但可以请 host 记 progress-only 记录的本地单文件视频（只记整条）：host
    // 支持就把它们并进本轮，从批量读出的记录取 host 侧（设计稿 2026-11-28 §6.2）。
    final List<VideoBookRow> progressOnlyCandidates = <VideoBookRow>[
      for (final VideoBookRow video in localRows)
        if (progressOnlyEligibleVideo(video) &&
            !hostById.containsKey(video.bookUid))
          video,
    ];
    final Map<String, PlaybackPosition>? progressOnly =
        await _progressOnlyPositionsForSweep(
          report,
          backend,
          kind: ProgressOnlyPositionKind.video,
          candidates: <String>{
            for (final VideoBookRow video in progressOnlyCandidates)
              video.bookUid,
          },
          localProgress: <String>{
            for (final VideoBookRow video in progressOnlyCandidates)
              if (_hasPlaybackProgress(
                progressByUid[video.bookUid]?.position ??
                    (positionMs: 0, updatedAtMs: 0),
              ))
                video.bookUid,
          },
        );
    if (hostById.isEmpty && progressOnly == null) return;

    final InterconnectPlaybackPositionSync sync =
        InterconnectPlaybackPositionSync(
          db: _db,
          backend: backend,
          kind: PlaybackPositionKind.video,
          progressOnlyKeys: progressOnly?.keys.toSet() ?? const <String>{},
        );
    await _syncPositionsLive(
      report,
      sync: sync,
      listedPin: listedPin,
      errorLabel: 'live video progress',
      localKeys: localUids,
      hostKeys: <String>{...hostById.keys, ...?progressOnly?.keys},
      titleOf: (String uid) {
        final String? title = hostById[uid]?.title;
        return title == null || title.isEmpty ? uid : title;
      },
      // 与 [InterconnectPlaybackPositionSync.localPosition] 同口径，读的是上面已
      // 取来的进度快照，零查询。
      localFromSnapshot: (String uid) =>
          progressByUid[uid]?.position ?? (positionMs: 0, updatedAtMs: 0),
      // host 清单条目已带 positionMs / positionUpdatedAtMs，无需逐视频 GET；
      // progress-only 记录取上面那次批量读。
      readHost: (String uid) async {
        final PlaybackPosition? record = progressOnly?[uid];
        if (record != null) return record;
        final RemoteVideoInfo info = hostById[uid]!;
        return (
          positionMs: info.positionMs,
          updatedAtMs: info.positionUpdatedAtMs,
        );
      },
    );

    // 播放偏好双向收敛（BUG-1620 调轴起步，播放偏好同步泛化批扩展为全字段：
    // 调轴/音轨/副字幕源/副字幕调轴）。与进度共用同一 uid 基底 + host 清单带戳
    // 字段（零额外网络读）；逐字段「严格较新时间戳者胜」。本地较新字段聚合成一次
    // putRemoteVideoPlayback（旧 host 无端点 404 → 静默吞，不刷 report 噪音）；
    // host 较新字段写回本地逐条播放设置（时间戳用对端的，同进度写回纪律）；本机播放
    // 读的就是这张表，立即跟随。
    //
    // 本地字段先从 sweep 开头的偏好快照取（零查询）：两端每个字段的戳都相等（既
    // 不推也不写回）就跳过；否则照旧逐字段重读本地再判定、落地——快照只用来
    // 跳过，从不用来写（此前每个视频每轮固定 8 次偏好查询）。
    final VideoPlaybackSettingsStore playbackStore = VideoPlaybackSettingsStore(
      _db,
    );
    final Map<String, VideoPlaybackSettingsRow> playbackRows =
        await playbackStore.rows(localUids);
    for (final String uid in localUids) {
      final RemoteVideoInfo? info = hostById[uid];
      if (info == null) continue;
      try {
        final VideoPlaybackSyncState host = info.playback;
        if (!_videoPlaybackNeedsSync(
          _readVideoPlaybackState(playbackRows[uid], progressByUid[uid]),
          host,
          nowMs: DateTime.now().millisecondsSinceEpoch,
        )) {
          continue;
        }
        final VideoPlaybackSyncState local = _readVideoPlaybackState(
          await playbackStore.row(uid),
          await progressStore.read(VideoProgressKey(uid)),
        );

        // 本地→host：只带本地严格较新的字段（at 置 0 的字段 host 端 merge 忽略）。
        final VideoPlaybackSyncState push = _videoPlaybackPush(
          local,
          host,
          nowMs: DateTime.now().millisecondsSinceEpoch,
        );
        if (!push.isEmpty) {
          try {
            await backend.putRemoteVideoPlayback(uid, push);
          } catch (e) {
            _rethrowIfAbortsRound(e);
            debugPrint(
              '[SyncOrchestrator] video playback push "$uid" failed: $e',
            );
          }
        }

        // host→本地：逐字段写回严格较新者。
        final VideoPlaybackSyncState merged = VideoPlaybackSyncState.merge(
          local,
          host,
          nowMs: DateTime.now().millisecondsSinceEpoch,
        );
        if (merged.delayAt != local.delayAt) {
          await playbackStore.stampDelay(
            uid,
            merged.delayMs,
            atMs: merged.delayAt,
          );
        }
        if (merged.audioTrackAt != local.audioTrackAt) {
          await playbackStore.stampAudioTrack(
            uid,
            merged.audioTrackId,
            atMs: merged.audioTrackAt,
          );
        }
        if (merged.secondarySubtitleAt != local.secondarySubtitleAt) {
          await playbackStore.stampSecondarySubtitle(
            uid,
            switch (merged.secondarySubtitleSource) {
              final String source when source.isNotEmpty =>
                storedSubtitleSourceOf(source),
              _ => null,
            },
            atMs: merged.secondarySubtitleAt,
          );
        }
        if (merged.secondaryDelayAt != local.secondaryDelayAt) {
          await playbackStore.stampSecondaryDelay(
            uid,
            merged.secondaryDelayMs,
            atMs: merged.secondaryDelayAt,
          );
        }
        // 看完标记（手动标记已看 / 未看，见 VideoBookRepository.setWatched）：
        // 对端严格较新 → 用对端的戳落进进度表（没有视频行的流式视频同样落）。
        if (merged.completedMarkedAt != local.completedMarkedAt) {
          await progressStore.mergeCompleted(
            uid,
            completedAt: merged.completedAt,
            stampAt: merged.completedMarkedAt,
          );
        }
      } catch (e) {
        _noteDimensionError(report, 'live video playback "$uid"', e);
      }
    }
  }

  /// 本端某视频的播放偏好（调轴 / 音轨 / 副字幕源 / 副字幕调轴 + 各自戳，取自 [row]）
  /// 与看完标记（取自 [progress]：`video_progress` 的 `(uid, 0)`；没有记录 = null）。
  VideoPlaybackSyncState _readVideoPlaybackState(
    VideoPlaybackSettingsRow? row,
    VideoProgress? progress,
  ) => VideoPlaybackSettingsStore.stampedOf(
    row,
    completedAt: progress?.completedAt,
    completedMarkedAt: progress?.completedStampAt ?? 0,
  );

  /// 本地→host 要推的字段：只带本地严格较新的（at 置 0 的字段 host 端 merge 忽略）。
  ///
  /// 「严格较新」与 host 端 [VideoPlaybackSyncState.merge] 同一判据（[compareSyncStamps]
  /// 的全序：两侧毒戳按 0，BUG-3367）——host 存着毒戳、本机是真实的较新值时照样推，让
  /// host 自愈；推出去的戳截到 [capFutureSyncStamp]，本机的毒戳不外传。
  VideoPlaybackSyncState _videoPlaybackPush(
    VideoPlaybackSyncState local,
    VideoPlaybackSyncState host, {
    required int nowMs,
  }) {
    int pushed(int localAt, int hostAt) =>
        compareSyncStamps(localAt, hostAt, nowMs: nowMs) > 0
        ? capFutureSyncStamp(localAt, nowMs: nowMs)
        : 0;
    return VideoPlaybackSyncState(
      delayMs: local.delayMs,
      delayAt: pushed(local.delayAt, host.delayAt),
      audioTrackId: local.audioTrackId,
      audioTrackAt: pushed(local.audioTrackAt, host.audioTrackAt),
      secondarySubtitleSource: local.secondarySubtitleSource,
      secondarySubtitleAt: pushed(
        local.secondarySubtitleAt,
        host.secondarySubtitleAt,
      ),
      secondaryDelayMs: local.secondaryDelayMs,
      secondaryDelayAt: pushed(local.secondaryDelayAt, host.secondaryDelayAt),
      completedAt: local.completedAt,
      completedMarkedAt: pushed(
        local.completedMarkedAt,
        host.completedMarkedAt,
      ),
    );
  }

  /// 这一视频的播放偏好这一轮是否有事可做：有本地较新字段要推，或有 host 较新
  /// 字段要写回（与下方落地分支的判据逐条对应）。
  bool _videoPlaybackNeedsSync(
    VideoPlaybackSyncState local,
    VideoPlaybackSyncState host, {
    required int nowMs,
  }) {
    if (!_videoPlaybackPush(local, host, nowMs: nowMs).isEmpty) return true;
    final VideoPlaybackSyncState merged = VideoPlaybackSyncState.merge(
      local,
      host,
      nowMs: nowMs,
    );
    return merged.delayAt != local.delayAt ||
        merged.audioTrackAt != local.audioTrackAt ||
        merged.secondarySubtitleAt != local.secondarySubtitleAt ||
        merged.secondaryDelayAt != local.secondaryDelayAt ||
        merged.completedMarkedAt != local.completedMarkedAt;
  }

  /// 互联视频文件 live push（client→host，TODO §2.6「后续批」接线）。
  ///
  /// 直打对端 host 上传端点：枚举本地可上传单文件视频（[_isUploadableLocalVideo]，
  /// 排除流媒体 / 多集播放列表），对 host 尚无（按 bookUid）或尺寸不同的推上去。视频
  /// 身份键是 `VideoBooks.bookUid`（= host 端 [RemoteVideoInfo.id]，两端同源派生），故
  /// 直接按 uid union，重复上传同一视频 host 端 upsert 覆盖同一行、不产生重复。
  ///
  /// **upload-only**：host→client 方向仍是按需流式播放 / 手动下载（视频 GB 级不进
  /// 自动 pull），与云后端 [syncVideoAssets] 同律。互联 host 上传字节未混淆（与
  /// [putRemoteAudiobook] 同为裸 octet-stream），故 host 清单 [RemoteVideoInfo.sizeBytes]
  /// == 本地明文尺寸，可直接按尺寸判幂等（不必像云后端那样绕物理尺寸走清单）。
  ///
  /// 由 [SyncStageId.videoFilesLive] 阶段调用：只有互联通道的计划里有它，且受
  /// [SyncToggle.videoFiles] 开关放行（见种类登记表）。进度走
  /// [SyncPhase.videos]，逐项错误进 report.errors 不中断，[report.videosExported] 计上传数。
  ///
  /// 返回本轮取到的 host 清单（带年龄），**仅当这一轮没有任何东西要推**（视频、
  /// 字幕都没有）；否则返回 null。随后的 [_syncVideoProgressLive] 据此决定复用还是
  /// 重取：推过之后 host 清单已经变了，不能拿上传前那份去对进度；没推过但本阶段
  /// 拖得久（盘在唤醒）的，也由年龄上限挡掉。
  Future<_HostVideoListSnapshot?> _syncVideosLive(
    SyncRunReport report,
    InterconnectSyncBackend backend,
  ) async {
    // host 既有视频（uid → 清单条目；sizeBytes null=host 无法 stat）。
    final InterconnectHostPin listedPin = (await backend.liveHostScope()).pin;
    final Stopwatch hostVideosAge = Stopwatch()..start();
    final List<RemoteVideoInfo> hostVideos = await backend.listRemoteVideos();
    final Map<String, RemoteVideoInfo> hostByUid = <String, RemoteVideoInfo>{
      for (final RemoteVideoInfo info in hostVideos) info.id: info,
    };

    // 稳定顺序（uid 升序）遍历本地可上传视频，先算出真正要传的（host 无 / 尺寸不同），
    // 让进度分母只计实际上传数。字幕（BUG-964）：视频本轮上传 ⇒ 其全部 sidecar 一并
    // 推；host 已有视频但清单报无外挂字幕 ⇒ 只补推字幕（不重传视频）。
    final List<VideoBookRow> localVideos = <VideoBookRow>[
      for (final VideoBookRow v in await _db.allVideoBooks())
        if (_isUploadableLocalVideo(v)) v,
    ]..sort((VideoBookRow a, VideoBookRow b) => a.bookUid.compareTo(b.bookUid));

    // 删除意图先于推送（反馈 Et3pmRzo0k，同 [_syncBooksContentLive]）：host 上被「从
    // 所有设备删除」、本机删除前就有的视频不推（host 无此行，推了就是复活并清掉
    // host 墓碑）。读墓碑失败 → 本轮不推。
    final DeletionTombstoneEntries? hostTombstones =
        await _loadHostPushVetoTombstones(report, backend, 'live push videos');
    if (hostTombstones == null) return null;

    final Map<String, List<String>?> sidecarDirCache =
        <String, List<String>?>{};
    final List<({VideoBookRow row, File file, bool pushVideo})> toPush =
        <({VideoBookRow row, File file, bool pushVideo})>[];
    for (final VideoBookRow v in localVideos) {
      if (!hostByUid.containsKey(v.bookUid) &&
          _hostVetoesPush(
            hostTombstones,
            kinds: const <SyncTombstoneKind>[SyncTombstoneKind.video],
            itemKeys: <String>[v.bookUid],
            presentSinceAt: v.localAddedAt,
          )) {
        continue;
      }
      final RemoteVideoInfo? host = hostByUid[v.bookUid];
      // 下面要按字节读：只认「路径本身就是装着全部媒体字节的单文件」。
      if (!await hasLocalSingleMediaFile(
        rootRegistry.localPathOrEmpty(v.videoPath),
      )) {
        // 文件不在（移动硬盘 / NAS 没挂）：host 已有这一项时既比不了大小也没东西
        // 可传，本轮对它无事可做，不是错误；host 没有才是真的传不上去。
        if (host == null) {
          report.errors.add(
            'live push video "${v.title}": local file missing: '
            '${rootRegistry.tryResolveNullable(v.videoPath)}',
          );
        }
        continue;
      }
      final File file = File(rootRegistry.localPathOrEmpty(v.videoPath));
      final int? hostSize = host?.sizeBytes;
      final int localSize = await file.length();
      // host 已有：尺寸可比且相等 ⇒ 跳过（幂等）；host 尺寸不可知（null）也跳过（无从
      // 判差异，避免每轮全量重传大视频，下轮 host stat 成功即自愈）。host 无 ⇒ 上传。
      final bool pushVideo =
          !(host != null && (hostSize == null || hostSize == localSize));
      // 字幕补推判据与视频同粒度：host 已有任一 sidecar 即跳过（改字幕内容/后加语言
      // 不重推，与视频同尺寸跳过一致）。
      // pushVideo==false 蕴含 host!=null（流程分析已提升，无需判空）。
      final bool pushSubtitles =
          (pushVideo || !host.hasSubtitle) &&
          (await _localSidecarSubtitles(
            rootRegistry.localPathOrEmpty(v.videoPath),
            sidecarDirCache,
          )).isNotEmpty;
      if (!pushVideo && !pushSubtitles) continue;
      toPush.add((row: v, file: file, pushVideo: pushVideo));
    }

    final int total = toPush.length;
    int index = 0;
    // 老 host 无字幕端点（首个 404/405）后停止本轮后续字幕推送，只记一条「对端版本
    // 过旧」（统一提示，与合集端点缺失同一形态），不把每条视频都刷成一条错误。
    bool subtitleEndpointMissing = false;
    for (final ({VideoBookRow row, File file, bool pushVideo}) item in toPush) {
      final VideoBookRow v = item.row;
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      _emit(
        SyncPhase.videos,
        itemIndex: index,
        itemTotal: total,
        title: v.title,
      );
      bool videoOk = !item.pushVideo;
      if (item.pushVideo) {
        try {
          await backend.putRemoteVideo(
            v.bookUid,
            item.file,
            title: v.title,
            presentSinceAt: v.localAddedAt,
            onProgress: (double f, [int? b]) => _emit(
              SyncPhase.videos,
              itemIndex: index,
              itemTotal: total,
              title: v.title,
              fileFraction: f,
              fileBytes: b,
            ),
          );
          report.videosExported++;
          videoOk = true;
        } catch (e) {
          _noteDimensionError(report, 'live push video "${v.title}"', e);
        }
      }
      // 字幕跟着视频走：视频本轮失败就不推字幕（host 侧无行可挂）。
      if (videoOk && !subtitleEndpointMissing) {
        subtitleEndpointMissing = !await _pushVideoSubtitlesLive(
          report: report,
          backend: backend,
          row: v,
          sidecarDirCache: sidecarDirCache,
        );
        if (subtitleEndpointMissing) {
          report.notePeerGap(
            SyncPeerGapDimension.videoSubtitles,
            outdated: true,
          );
        }
      }
      index++;
    }
    return toPush.isEmpty
        ? _HostVideoListSnapshot(hostVideos, hostVideosAge, listedPin)
        : null;
  }

  /// 把 [row] 视频的全部本地 sidecar 字幕推给 host（BUG-964）。
  ///
  /// 返回 false 表示 host 无字幕端点（老版本，404/405），调用方停止本轮后续字幕
  /// 推送；单条字幕的其它失败进 [report.errors] 不中断。
  Future<bool> _pushVideoSubtitlesLive({
    required SyncRunReport report,
    required InterconnectSyncBackend backend,
    required VideoBookRow row,
    required Map<String, List<String>?> sidecarDirCache,
  }) async {
    final String stem = p.basenameWithoutExtension(
      storedPathNamingText(row.videoPath),
    );
    for (final File sub in await _localSidecarSubtitles(
      rootRegistry.localPathOrEmpty(row.videoPath),
      sidecarDirCache,
    )) {
      final String suffix = p.basename(sub.path).substring(stem.length);
      try {
        final bool supported = await backend.putRemoteVideoSubtitle(
          row.bookUid,
          sub,
          suffix: suffix,
        );
        if (!supported) return false;
      } catch (e) {
        _noteDimensionError(
          report,
          'live push subtitle "${p.basename(sub.path)}"',
          e,
        );
      }
    }
    return true;
  }

  /// 列出 [videoPath] 同目录属于它的全部 sidecar 字幕文件（[listSidecarSubtitles]
  /// 匹配规则）。[sidecarDirCache] 按目录缓存一次目录列举（同目录多视频的 sweep
  /// 不重复扫盘）；目录不可读缓存 null → 返回空。列举走异步 `list()`：视频常在
  /// 网络盘 / 移动硬盘上，同步列举会把主 isolate 卡在盘的唤醒上。
  Future<List<File>> _localSidecarSubtitles(
    String videoPath,
    Map<String, List<String>?> sidecarDirCache,
  ) async {
    final String dir = p.dirname(videoPath);
    if (!sidecarDirCache.containsKey(dir)) {
      List<String>? listed;
      try {
        listed = <String>[
          await for (final FileSystemEntity entity in Directory(
            dir,
          ).list(followLinks: false))
            if (entity is File) p.basename(entity.path),
        ];
      } on FileSystemException {
        listed = null;
      }
      sidecarDirCache[dir] = listed;
    }
    final List<String>? names = sidecarDirCache[dir];
    if (names == null) return const <File>[];
    return <File>[
      for (final String name in listSidecarSubtitles(
        p.basenameWithoutExtension(videoPath),
        names,
      ))
        File(p.join(dir, name)),
    ];
  }
}
