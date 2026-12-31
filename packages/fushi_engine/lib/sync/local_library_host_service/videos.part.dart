part of '../local_library_host_service.dart';

/// 视频域（B4 按域拆出）：清单与 DTO 组装、封面 / 文件 / 字幕解析、剪音频、播放位置与偏好、删除、上传落地。
/// 持有自己的装配期依赖（见构造器）。封面守卫登记（media_cover_write_guard_test）指向本文件：
/// importVideo 派生 VideoStorage.coversDir，裸写只在 _moveFileInto 搬视频本体与字幕。
@hostAssembly
final class LocalVideoLibraryHost extends _LibraryHostModule
    with _LocalLibraryHostShared
    implements
        VideoLibraryHost,
        VideoDeletionHost,
        VideoPlaybackSyncHost,
        VideoDanmakuKeyHost,
        VideoLocalFilesHost,
        VideoDiscShareHost,
        VideoClipExportHost,
        VideoDiscTitleAudioHost,
        VideoSubtitleDefaultHost,
        VideoSubtitleClearHost,
        VideoSidecarSubtitleListHost,
        VideoSidecarAudioListHost,
        StreamVideoSyncHost {
  LocalVideoLibraryHost({
    required LibraryHostContext context,
    required Directory uploadedVideoRoot,
    required LibraryVideoCoversDirectory videoCoversDirectory,
    required LibraryVideoCoverExtractor videoCoverExtractor,
    required String Function() videoSubtitleExplicitLanguage,
    required String Function() videoDefaultContentLanguage,
    required LocalProgressOnlyHost progressOnly,
  }) : _uploadedVideoRoot = uploadedVideoRoot,
       _progressOnly = progressOnly,
       _videoCoversDirectory = videoCoversDirectory,
       _extractVideoCover = videoCoverExtractor,
       _videoSubtitleExplicitLanguage = videoSubtitleExplicitLanguage,
       _videoDefaultContentLanguage = videoDefaultContentLanguage,
       super(context);

  /// 全局显式字幕语言（现读，空串 = 没设）。每个视频挑 sidecar 的目标语言按
  /// `resolveVideoSubtitleLanguageTarget` 逐个解析（合集系列字幕语言 > 本项 > 本视频
  /// 语言 > 刮削原语言 > [_videoDefaultContentLanguage]），不再是一个全库固定的码。
  final String Function() _videoSubtitleExplicitLanguage;

  /// 全局默认内容语言（现读，空串 = 没设）。
  final String Function() _videoDefaultContentLanguage;

  /// 视频不在库时整条（第 0 集）的断点记录（progress-only，与书 / 有声书模块共用一个）。
  final LocalProgressOnlyHost _progressOnly;

  /// client→host 上传视频的落盘根目录。生产传 `<documents>/remote_videos`
  /// （[AppPaths.remoteVideosDirectory] 同目录，与 client 下载远端视频落点一致）。
  final Directory _uploadedVideoRoot;

  /// 视频封面目录（生产传 `VideoStorage.coversDir`）。
  final LibraryVideoCoversDirectory _videoCoversDirectory;

  /// 上传视频后的封面抽取（best-effort）。生产传 `extractVideoCover`（桌面 ffmpeg 抽帧；
  /// 没有 ffmpeg 的平台返 null、留空占位）。
  final LibraryVideoCoverExtractor _extractVideoCover;

  /// videoBookUid → 标签名列表 的一趟映射（TODO-1165）。
  Future<Map<String, List<String>>> _tagNamesByVideoUid() async =>
      (await _db.allVideoTagAddedAtByName()).map(
        (String key, Map<String, int> byName) =>
            MapEntry(key, byName.keys.toList()),
      );

  // ── 视频（P4-1，只读）────────────────────────────────────────────────────────

  /// host 当前视频清单（从 VideoBooks 表读，按 importedAt DESC 排序）。
  ///
  /// [sizeBytes] 取 videoPath 对应文件的大小（stat），文件不存在时为 null。
  /// [durationMs] 目前恒为 null（DB 无 duration 列，后续由 ffprobe/libmpv 填充）。
  /// [hasSubtitle] 当前视频文件旁能找到外挂字幕时为 true。
  @override
  Future<List<RemoteVideoInfo>> listVideos() async {
    // 在线视频源入库集只在装了那个扩展的本机可播（起播时向扩展取流），媒体服务器
    // 入库条目只在登录了那台服务器的本机可播（令牌在本机设置里）：对端拿到也放
    // 不了，都不下发。
    //
    // 网络流书（网页视频站 Netflix / YouTube 页、直链、rtsp）与 `.strm` 流指针
    // **照常下发**：这份清单也是同步编排眼里「host 有哪些视频」的集合（进度 /
    // 播放偏好 sweep、合集收养都按它取交集），从清单里删掉会让两端都有的同一条
    // 静默停止同步（BUG-3875 首版修法的回归）。host 没有它们的媒体字节
    // （[resolveVideoFile] 恒 null，对端点开只会撞 `/streamurl` 404，反馈
    // _xEjClqXTQ），所以标 [RemoteVideoInfo.peerPlayable] = false，由对端展示层
    // 不出远端占位卡。光盘标题走盘共享，可播。
    final List<VideoBookRow> rows = (await VideoLibraryProjection.of(
      _db,
    ).rows()).where(_isListedForPeers).toList();
    // 按 importedAt 降序（null 排最后）
    rows.sort((VideoBookRow a, VideoBookRow b) {
      final int? ta = a.importedAt;
      final int? tb = b.importedAt;
      if (ta == null && tb == null) return 0;
      if (ta == null) return 1;
      if (tb == null) return -1;
      return tb.compareTo(ta);
    });

    final Map<String, List<String>> tagsByVideoUid =
        await _tagNamesByVideoUid();
    final ({
      Map<String, RemoteCollectionMembership> membership,
      Map<String, MediaCollectionRow> collectionByEntry,
    })
    collections = await _primaryCollectionData();
    final Map<String, RemoteCollectionMembership> membership =
        collections.membership;
    // 批量预取：进度 / 播放设置 / 标签 LWW 时钟 / 移除墓碑各一趟查询，sidecar 同目录只扫
    // 一次。旧实现逐行 2~3 次 prefs 读 + 1 次行重查 + 2 次标签查询 + 1 次全目录
    // listSync——500 行清单一次 ≈ 2500 次 DB 往返 + 500 次目录扫描，且封面端点每张
    // 封面重跑整份清单时按 N² 放大（见 [videoCoverPath]）。
    final Map<VideoProgressKey, VideoProgress> progressByKey =
        await VideoProgressStore.of(
          _db,
        ).readMany(<String>[for (final VideoBookRow row in rows) row.bookUid]);
    final Map<String, VideoPlaybackSettingsRow> playbackRows =
        await VideoPlaybackSettingsStore(
          _db,
        ).rows(<String>[for (final VideoBookRow row in rows) row.bookUid]);
    final Map<String, Map<String, int>> tagAddedAtByUid = await _db
        .allVideoTagAddedAtByName();
    final Map<String, Map<String, int>> tagTombByUid = await _db
        .allTagTombstonesByName(MediaKind.video);
    // 生效分栏（BUG-5084）：与本机合集详情页 / 剧集面板同一入口
    // （[loadCollectionSections]：手动分栏 → 手动季集指定 → 文件名派生），派生键用
    // host 的完整路径（季号可能只写在父目录上，client 只拿得到 basename）。两次批量
    // 查询，与清单行数无关。
    // 整批派生（[collectionGroupKeysForPaths]）：切了集的原盘上，分集进第 1 季、
    // 整条标题进 PV·特典（BUG-5391）。
    final List<String> derivedSections = collectionGroupKeysForPaths(<String>[
      for (final VideoBookRow row in rows)
        rootRegistry.localPathOrEmpty(row.videoPath),
    ]);
    final Map<String, CollectionSectionResolution> sections =
        await loadCollectionSections(_db, <String, String>{
          for (int i = 0; i < rows.length; i++)
            rows[i].bookUid: derivedSections[i],
        });
    // 文件系统事实（体积 / sidecar 字幕 / 封面存在性）一律走 async IO 预取：host 跑在
    // app 主 isolate 上，同步 stat 一个在网络盘（rclone / SMB / WinFsp 挂载）上的视频，
    // 挂载端目录缓存过期时要逐级 PROPFIND 重列目录，单次数秒——整条主 isolate（全部
    // 互联端点含 /api/ping、以及 UI）随之冻结。实测 99 个视频、64 个在 rclone 挂载上，
    // 冷目录时整份清单 4–16.7 s 期间 ping 同步卡死（BUG-3756）。async stat 在 IO
    // 线程池里等，主 isolate 照常服务别的请求；同目录只列一次（缓存的是 Future，
    // 并发的同目录行共用一次列举）。
    final Map<String, Future<List<String>?>> sidecarDirCache =
        <String, Future<List<String>?>>{};
    // 每个视频挑 sidecar 的目标语言：证据整库读一次（逐行查合集成员表会退化成
    // 每行一次全表扫）。
    final VideoSubtitleLanguageEvidence languageEvidence =
        await VideoSubtitleLanguageEvidence.load(_db);
    final List<_VideoFileFacts> fileFacts = await _mapWithConcurrency(
      rows,
      _kListVideosFsConcurrency,
      (VideoBookRow row) => _videoFileFacts(
        row,
        sidecarDirCache,
        _videoSubtitleLanguageTagFrom(languageEvidence, row),
      ),
    );
    final List<RemoteVideoInfo> videos = <RemoteVideoInfo>[];
    for (int i = 0; i < rows.length; i++) {
      final VideoBookRow row = rows[i];
      videos.add(
        _videoInfoFromRow(
          row,
          fileFacts: fileFacts[i],
          tags: tagsByVideoUid[row.bookUid] ?? const <String>[],
          // 合集成员键：video 条目 mediaType='video'、entryKey=bookUid（§2.3 任务5.1）。
          collection: membership[MediaKind.video.compositeKey(row.bookUid)],
          collectionRow: collections
              .collectionByEntry[MediaKind.video.compositeKey(row.bookUid)],
          progress: VideoProgressStore.pick(
            progressByKey,
            VideoProgressKey(row.bookUid),
          ),
          playbackRow: playbackRows[row.bookUid],
          tagsAddedAt: tagAddedAtByUid[row.bookUid] ?? const <String, int>{},
          tagTombstones: tagTombByUid[row.bookUid] ?? const <String, int>{},
          sectionKey: sections[row.bookUid]?.groupKey,
        ),
      );
    }
    // 上锁的视频（含在上锁合集里的）标 locked：对端未解锁时不出占位卡。
    final MediaLockSnapshot locks = await MediaLockSnapshot.load(_db);
    if (locks.isEmpty) return videos;
    return <RemoteVideoInfo>[
      for (final RemoteVideoInfo v in videos)
        locks.isVideoLocked(v.id) ? v.copyWith(locked: true) : v,
    ];
  }

  /// 预取 [row] 的文件系统事实（全部 async IO，不阻塞调用方 isolate；见 [listVideos]）。
  Future<_VideoFileFacts> _videoFileFacts(
    VideoBookRow row,
    Map<String, Future<List<String>?>> sidecarDirCache,
    String subtitleLanguageTag,
  ) async {
    final String videoPath = rootRegistry.localPathOrEmpty(row.videoPath);
    int? sizeBytes;
    bool hasSubtitle = false;
    String? subtitleFileName;
    String? fileName;

    // 网络流（http(s) / rtsp …）与 `.strm` 流指针在本机没有媒体字节
    // （[lacksLocalMediaFile]）：`.strm` 的 stat 只会拿到一行地址的文本大小冒充
    // 视频体积，host 也下发不了它（[resolveVideoFile] 恒 null），sidecar 字幕同样
    // 无从服务——整段不碰文件系统，sizeBytes 留 null、hasSubtitle 为 false。
    if (videoPath.isNotEmpty && !lacksLocalMediaFile(videoPath)) {
      // 一次 stat 同时拿存在性与体积（旧实现 existsSync + lengthSync 两次同步调用）。
      // 原盘分集是虚拟路径，按它背后的 `.mpls` 判（与整卷标题同一口径）。
      final FileStat? stat = await _statRegularFile(
        videoMemberPresencePath(videoPath),
      );
      if (stat != null) {
        sizeBytes = stat.size;
        // 只下发文件名（basename），目录结构留在 host（BUG-3613，见
        // [RemoteVideoInfo.fileName]）。
        fileName = p.basename(videoPath);
        // host 用户为这一集选定 / 下载过的外挂字幕优先（BUG-3615，与
        // [resolveVideoSubtitle] 同一判据）；没有才找同目录 sidecar（目录 listing
        // 每目录只扫一次 + 纯字符串匹配）。
        final String? persisted = await _persistedExternalSubtitlePath(row);
        if (persisted != null) {
          hasSubtitle = true;
          subtitleFileName = p.basename(persisted);
        } else {
          final String dir = p.dirname(videoPath);
          final List<String>? dirFiles = await sidecarDirCache.putIfAbsent(
            dir,
            () => _listDirFileNamesAsync(dir),
          );
          final String? picked = dirFiles == null
              ? null
              : pickSidecar(
                  p.basenameWithoutExtension(videoPath),
                  dirFiles,
                  langCode: subtitleLanguageTag,
                );
          if (picked != null) {
            hasSubtitle = true;
            subtitleFileName = picked;
          }
        }
        // BUG-814：列表端点**不做**内嵌字幕轨 ffmpeg 探测。旧实现在此逐视频串行
        // spawn `ffmpeg -i`（每项超时基线 60s、大文件到 1200s、无缓存、每次 GET 全量
        // 重跑），大库（如 511 个视频）轻易超过 client 的 15s listTimeout → 远端视频
        // 判空 → 手机整页空。内嵌轨是**播放时**才需要的信息，已由 `/streamurl` 端点
        // (`fushi_sync_server.dart` `_embeddedSubtitleTracksForRequest`) 在拉流时按需
        // 探测并下发（client 唯一消费者 video_fushi_page 读的是 streamurl 响应，列表
        // 的 embeddedSubtitleTracks 零消费）。故此处保持 embeddedSubtitleTracks 为空、
        // hasSubtitle 只反映廉价的外挂 sidecar。
      }
    }
    return (
      sizeBytes: sizeBytes,
      fileName: fileName,
      hasSubtitle: hasSubtitle,
      subtitleFileName: subtitleFileName,
      coverPath: await _existingFilePathAsync(
        rootRegistry.tryResolveNullable(row.coverPath),
      ),
    );
  }

  /// 按 [id] 单查视频封面磁盘路径（封面端点专用，一次 DB 单行查询 + stat；绝不
  /// materialize 整份 [listVideos]——旧封面路径每张封面重跑全量清单是 O(N²) 主犯）。
  @override
  Future<String?> videoCoverPath(String id) async {
    final VideoBookRow? row = await _db.getVideoBookByBookUid(id);
    if (row == null) return null;
    return _existingFilePathAsync(
      rootRegistry.tryResolveNullable(row.coverPath),
    );
  }

  /// 构建单条 [RemoteVideoInfo]（内部辅助，纯同步、零 IO：DB 数据与文件系统事实
  /// 均由 [listVideos] 批量 / 异步预取后经参数注入）。
  RemoteVideoInfo _videoInfoFromRow(
    VideoBookRow row, {
    required _VideoFileFacts fileFacts,
    required VideoProgress progress,
    required VideoPlaybackSettingsRow? playbackRow,
    required Map<String, int> tagsAddedAt,
    required Map<String, int> tagTombstones,
    List<String> tags = const <String>[],
    RemoteCollectionMembership? collection,
    MediaCollectionRow? collectionRow,
    String? sectionKey,
  }) {
    final int? sizeBytes = fileFacts.sizeBytes;
    final bool hasSubtitle = fileFacts.hasSubtitle;
    final String? subtitleFileName = fileFacts.subtitleFileName;
    final String? fileName = fileFacts.fileName;
    final String? coverPath = fileFacts.coverPath;
    // TODO-653: 把 host 端记录的播放断点带进清单条目，供 client 跨设备恢复。
    // 与 [getVideoPosition] `(id, episodeIndex: 0)` 同一行（`video_progress` 的
    // `(id, 0)`），只是整批预取、不逐行发查询（BUG-4430：清单、GET 与 PUT 判定对同一
    // 断点给出同一对 (位置, 戳)）。
    // 播放设置：与本机播放、[getVideoPlayback] 同一决议
    // （[VideoPlaybackSettingsStore.resolve]）；设置行已批量预取，不逐行发查询。
    final VideoPlaybackSyncState playback = VideoPlaybackSettingsStore.resolve(
      playbackRow,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      series: collectionRow,
      baseCompletedAt: progress.completedAt,
      completedAt: progress.completedAt,
      completedMarkedAt: progress.completedStampAt,
    );
    // TODO-885: 解析 playlistJson → 远端剧集（只 index+title，绝不带 host path）。
    final List<RemoteVideoEpisode> episodes = _episodesFromRow(row);
    final int currentEpisode = episodes.length > 1
        ? row.currentEpisode.clamp(0, episodes.length - 1)
        : 0;
    return RemoteVideoInfo(
      id: row.bookUid,
      title: row.title,
      sizeBytes: sizeBytes,
      hasSubtitle: hasSubtitle,
      subtitleFileName: subtitleFileName,
      embeddedSubtitleTracks: const <RemoteVideoEmbeddedSubtitleTrack>[],
      // durationMs: 暂为 null，DB 无此列（后续接线任务填充）
      hasCover: coverPath != null,
      coverPath: coverPath,
      positionMs: progress.positionMs,
      positionUpdatedAtMs: progress.positionAt,
      // 播放偏好随清单下发（BUG-996 调轴起步，播放偏好同步泛化批扩展为全字段）：
      // client 起播据带戳字段做逐字段 LWW 决议，sweep 免逐视频 GET。
      delayMs: playback.delayMs,
      delayUpdatedAtMs: playback.delayAt,
      audioTrackId: playback.audioTrackId,
      audioTrackUpdatedAtMs: playback.audioTrackAt,
      secondarySubtitleSource: playback.secondarySubtitleSource,
      secondarySubtitleUpdatedAtMs: playback.secondarySubtitleAt,
      secondaryDelayMs: playback.secondaryDelayMs,
      secondaryDelayUpdatedAtMs: playback.secondaryDelayAt,
      // 看完标记下发（client 剧集面板角标；此前远端集无口径恒无标记）+ 它的 LWW
      // 戳（client sweep 据此与本地手动标记收敛）。
      completedAt: playback.completedAt,
      completedMarkedAtMs: playback.completedMarkedAt,
      episodes: episodes,
      currentEpisode: HostEpisodeIndex(currentEpisode),
      tags: tags,
      // tags 稳健档：带上标签 LWW 时钟 + 移除墓碑，供 client mergeRemoteVideoTags 传播
      // host 侧删除/改名、防复活（旧 client 忽略、按 tags 名单只增）。
      tagsAddedAt: tagsAddedAt,
      tagTombstones: tagTombstones,
      collection: collection,
      // 入库时刻下发：client 的「最近添加」行与合集组间序都按它排；不下发就只能
      // 给远端占位造假 importedAt，远端条目结构上进不了「最近添加」。
      importedAt: row.importedAt,
      fileName: fileName,
      sectionKey: sectionKey,
      // 已归档（host 删了原件、留了记录）：清单照发（进度 / 合集同步按它取交集），但
      // host 已经没有字节可给，对端不出远端占位卡。
      peerPlayable:
          row.archivedAt == null &&
          _hostServesVideoBytes(rootRegistry.localPathOrEmpty(row.videoPath)),
      // 流媒体书带上重开信息，对端据此落同 uid 的行（拍板台 Z2OhxAjKVv）。
      stream:
          isSyncableStreamVideo(
            bookUid: row.bookUid,
            videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
          )
          ? RemoteStreamVideoEntry(
              url: rootRegistry.localPathOrEmpty(row.videoPath).trim(),
              streamSpecJson: row.streamSpecJson,
              addedAt: row.localAddedAt ?? row.importedAt,
            )
          : null,
    );
  }

  /// host 能否给对端这条视频的媒体字节（流式播放 / 下载）：网络流与 `.strm` 流指针
  /// 在 host 本机也只是一个地址，[resolveVideoFile] 对它们恒 null（BUG-3875）。
  bool _hostServesVideoBytes(String videoPath) =>
      !isNetworkOnlyVideoPath(videoPath) && !isStrmPath(videoPath);

  /// host 本机为 [row] 持久化的外挂字幕文件（`VideoBooks.subtitleSource`）；不是
  /// 外挂字幕文件 / 文件已不在 / 行是多集播放列表 → null。
  ///
  /// 应用内「下载字幕」与手动导入的字幕拷在 `<appDocs>/video_subtitles/`，**不在**
  /// 视频旁（[SubtitleTrackFile.hasParseableExtension]），host 本机播放按这个持久化路径直接
  /// 加载；只扫同目录 sidecar 的远端下发因此看不到它，client 只能再下一遍
  /// （BUG-3615）。这里让远端与 host 本机播放读同一份选择。
  ///
  /// 多集播放列表行（`playlistJson` ≥2 条）的 `subtitleSource` 只属于当前集、换集
  /// 时另有沿用规则，按集下标下发会把它错配到别的集上——这类行维持原来只看 sidecar。
  /// 值来自 host 自己的 DB（不接受外部路径），扩展名再过一道字幕白名单。
  Future<String?> _persistedExternalSubtitlePath(VideoBookRow row) async {
    // 库内值是本机字幕文件（[localSubtitleFileOf]：host 侧外挂等非路径态不是）、且是可解析
    // 扩展名的字幕档才下发。
    final String? persisted = localSubtitleFileOf(row.subtitleSource);
    if (persisted == null ||
        !SubtitleTrackFile(persisted).hasParseableExtension) {
      return null;
    }
    if (playlistEpisodeCount(row.playlistJson) > 1) return null;
    if (isNetworkOnlyVideoPath(persisted)) return null;
    return _existingFilePathAsync(persisted);
  }

  /// 把 [row] 的 `playlistJson` 解析成远端剧集列表（TODO-885）。坏 JSON / 单视频
  /// （≤1 集）返回空列表 = 单视频语义（向后兼容）。**只取 index+title**，host 端
  /// 文件 path 留在 host（client 用 episodeIndex 反查），绝不进 [RemoteVideoEpisode]。
  List<RemoteVideoEpisode> _episodesFromRow(VideoBookRow row) {
    final List<StoredPlaylistEntry> entries =
        row.playlistJson ?? const <StoredPlaylistEntry>[];
    if (entries.length <= 1) return const <RemoteVideoEpisode>[];
    return <RemoteVideoEpisode>[
      for (int i = 0; i < entries.length; i++)
        RemoteVideoEpisode(index: HostEpisodeIndex(i), title: entries[i].title),
    ];
  }

  /// 按 (bookUid=[id], [episodeIndex]) 从 host DB 反查该集真实视频文件路径（TODO-885）。
  ///
  /// **DB-only 安全契约**：path 永远来自 host 自己 `playlistJson` 解析，绝不接受外部
  /// 传入。[episodeIndex]<=0 或非播放列表时回退 `videoPath`（当前选中集 / 单视频）。
  /// 越界 [episodeIndex] 返回 null（安全拒绝）。判据是 [videoBookEpisodePath]，与
  /// host 字幕任务按集取文件同一份。
  Future<String?> _resolveEpisodeVideoPath(String id, int episodeIndex) async {
    if (episodeIndex < 0) return null; // 非法下标安全拒绝。
    final VideoBookRow? row = await _db.getVideoBookByBookUid(id);
    return row == null ? null : _episodeVideoPath(row, episodeIndex);
  }

  static String? _episodeVideoPath(VideoBookRow row, int episodeIndex) =>
      videoBookEpisodePath(
        videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
        playlistJson: row.playlistJson,
        episodeIndex: episodeIndex,
      );

  /// 按 [id]（即 `VideoBooks.bookUid`）反查真实视频文件。
  ///
  /// **只查 DB**，不接受外部文件路径。文件不存在或 id 未知时返回 null。
  /// 网络流（rtsp 频道等）与 `.strm` 流指针（[lacksLocalMediaFile]）没有可下发的
  /// 媒体字节，同样返回 null——本地 `.strm` 虽然磁盘上存在，下发出去的只是一行
  /// 地址文本，对端会当视频去播。
  @override
  Future<File?> resolveVideoFile(String id, {int episodeIndex = 0}) async =>
      _existingEpisodeFile(await _resolveEpisodeVideoPath(id, episodeIndex));

  /// 清单里有没有这一行：在线视频源与媒体服务器入库的条目不下发（见 [listVideos]）。
  static bool _isListedForPeers(VideoBookRow row) {
    final String? path = rootRegistry.tryResolveNullable(row.videoPath);
    return !isAnimeSourceVideoPath(path) && !isMediaServerVideoPath(path);
  }

  /// 指纹预热（[VideoLocalFilesHost]）：行取自库行投影，不逐条查库。
  @override
  Future<List<String>> localVideoFilePaths() async {
    final List<String> paths = <String>[];
    for (final VideoBookRow row in await VideoLibraryProjection.of(
      _db,
    ).rows()) {
      if (!_isListedForPeers(row)) continue;
      final int listed = row.playlistJson?.length ?? 0;
      for (int episode = 0; episode < (listed > 1 ? listed : 1); episode++) {
        final File? file = await _existingEpisodeFile(
          _episodeVideoPath(row, episode),
        );
        if (file != null) paths.add(file.path);
      }
    }
    return paths;
  }

  Future<File?> _existingEpisodeFile(String? path) async {
    if (path == null || path.isEmpty) return null;
    if (lacksLocalMediaFile(path)) return null;
    // async stat：视频常在网络盘上，同步 existsSync 会冻结 host 所在 isolate（BUG-3756）。
    // 蓝光分集（`00001.p03.mpls`）是虚拟路径：按背后的 `.mpls` 判在不在，返回的仍是成员
    // 路径——段表、ffmpeg 与指纹都按它认出是哪一集。
    final String? existing = await _existingFilePathAsync(
      videoMemberPresencePath(path),
    );
    return existing == null ? null : File(path);
  }

  /// 远端原盘（[VideoDiscShareHost]）：视频行的成员路径是原盘标题时反推盘根。只认
  /// `videoPath`（当前集）——一张盘的每条标题各是一行，不经播放列表下标。已归档的盘只剩
  /// 结构文件，没有可播的东西，不给。
  @override
  Future<String?> resolveVideoDiscRoot(String id) async {
    final VideoBookRow? row = await _db.getVideoBookByBookUid(id);
    if (row == null ||
        row.archivedAt != null ||
        rootRegistry.localPathOrEmpty(row.videoPath).isEmpty) {
      return null;
    }
    final String? root = discRootForMemberPath(
      rootRegistry.localPathOrEmpty(row.videoPath),
    );
    if (root == null) return null;
    // 异步 stat：盘根可能在网络盘上，host 端点不在 isolate 上同步卡 IO（BUG-3756）。
    final FileSystemEntityType type = await FileSystemEntity.type(root);
    return type == FileSystemEntityType.notFound ? null : root;
  }

  @override
  Future<List<({String id, String path})>> videoTitlesOnDisc(
    String discRoot,
  ) async {
    final String target = p.normalize(discRoot);
    return <({String id, String path})>[
      for (final VideoBookRow row in await VideoLibraryProjection.of(
        _db,
      ).rows())
        if (discRootForMemberPath(rootRegistry.localPathOrEmpty(row.videoPath))
            case final String root when p.equals(p.normalize(root), target))
          (
            id: row.bookUid,
            path: p
                .relative(
                  rootRegistry.localPathOrEmpty(row.videoPath),
                  from: target,
                )
                .split(p.separator)
                .join('/'),
          ),
    ];
  }

  /// 弹弹play 指纹（[VideoDanmakuKeyHost]，BUG-3614）：对 [resolveVideoFile] 反查到
  /// 的真实文件现算——只读前 16 MiB，路径只来自 host 自己的 DB。
  @override
  Future<DandanplayFileKey?> videoDanmakuKey(
    String id, {
    int episodeIndex = 0,
  }) async {
    final File? file = await resolveVideoFile(id, episodeIndex: episodeIndex);
    // 按字节读：原盘标题没有这样一个文件（`.mpls` 只是索引），与本机播放同一判据。
    if (file == null || !await hasLocalSingleMediaFile(file.path)) return null;
    return dandanplayFileKeyOf(file);
  }

  /// 按 [id] 查找对应视频的外挂字幕文件（sidecar）。
  ///
  /// 用 [langCode] 优先匹配带语言标记的字幕（如 `.ja.srt`）；内封字幕不在此列。
  /// 找不到外挂字幕或视频未知时返回 null。
  @override
  Future<File?> resolveVideoSubtitle(
    String id, {
    String langCode = '',
    int episodeIndex = 0,
  }) async {
    final String? videoPath = await _resolveEpisodeVideoPath(id, episodeIndex);
    if (videoPath == null || videoPath.isEmpty) return null;
    // host 用户为这一集选定 / 下载过的外挂字幕优先（BUG-3615）：与 host 本机播放
    // 读同一份 `subtitleSource`。只对单视频行生效（[_persistedExternalSubtitlePath]）。
    if (episodeIndex == 0 && langCode.isEmpty) {
      final VideoBookRow? row = await _db.getVideoBookByBookUid(id);
      final String? persisted = row == null
          ? null
          : await _persistedExternalSubtitlePath(row);
      if (persisted != null) return File(persisted);
    }
    // 只碰同目录 sidecar：网络流地址（[isNetworkOnlyVideoPath]）没有本地目录可扫；
    // 本地 `.strm` 的同目录字幕是真实文件，照常可找。
    if (isNetworkOnlyVideoPath(videoPath)) return null;
    final VideoBookRow? languageRow = langCode.isEmpty
        ? await _db.getVideoBookByBookUid(id)
        : null;
    final String effectiveLangCode = languageRow == null
        ? langCode
        : await _videoSubtitleLanguageTagFor(languageRow);
    final String? subPath = await findSidecarSubtitle(
      videoPath,
      langCode: effectiveLangCode,
    );
    if (subPath == null) return null;
    final String? existing = await _existingFilePathAsync(subPath);
    return existing == null ? null : File(existing);
  }

  /// 这一集视频旁的全部 sidecar 字幕（[VideoSidecarSubtitleListHost]，反馈
  /// -CaVsioFhG）：与 [resolveVideoSubtitle] 同一份「这一集是哪个文件」，判据是
  /// [listSidecarSubtitles]，只留真实存在的普通文件，按文件名（不区分大小写）排序。
  @override
  Future<List<File>> listVideoSidecarSubtitles(
    String id, {
    int episodeIndex = 0,
  }) async {
    final String? videoPath = await _resolveEpisodeVideoPath(id, episodeIndex);
    if (videoPath == null ||
        videoPath.isEmpty ||
        isNetworkOnlyVideoPath(videoPath)) {
      return const <File>[];
    }
    final String dir = p.dirname(videoPath);
    final List<String>? dirFiles = await _listDirFileNamesAsync(dir);
    if (dirFiles == null) return const <File>[];
    final List<String> names = listSidecarSubtitles(
      p.basenameWithoutExtension(videoPath),
      dirFiles,
    )..sort((String a, String b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final List<File> files = <File>[];
    for (final String name in names) {
      final String? existing = await _existingFilePathAsync(
        p.normalize(p.join(dir, name)),
      );
      if (existing != null) files.add(File(existing));
    }
    return files;
  }

  /// 这一集视频旁的全部外挂音轨（[VideoSidecarAudioListHost]，M9OEh1PeYH）：与
  /// [resolveVideoFile] 同一份「这一集是哪个文件」，判据与本机播放器同一份
  /// [discoverSidecarAudioTrackFiles]。网络流 / `.strm` / 光盘标题（成员路径是
  /// `.mpls` / `VIDEO_TS` 里的东西，旁边没有发布组外挂音轨）不列。
  @override
  Future<List<SidecarAudioTrackFile>> listVideoSidecarAudioTracks(
    String id, {
    int episodeIndex = 0,
  }) async {
    final String? videoPath = await _resolveEpisodeVideoPath(id, episodeIndex);
    if (videoPath == null ||
        videoPath.isEmpty ||
        lacksLocalMediaFile(videoPath) ||
        discRootForMemberPath(videoPath) != null) {
      return const <SidecarAudioTrackFile>[];
    }
    return discoverSidecarAudioTrackFiles(videoPath);
  }

  /// BUG-1004：host 端本地裁 mining 句子音频（见抽象声明）。用 [resolveVideoFile] 反查真实
  /// 本地文件后调 [extractAudioSegmentViaFfmpeg]（本地路径、不经网络/TLS——绕开 client
  /// ffmpeg 抓 host 自签 https/token 流的整类失败）。裁到独立临时目录，产物返回给调用方，
  /// 调用方读完删该目录；失败清理临时目录并返回 null。
  @override
  Future<File?> clipVideoAudio(
    String id, {
    required int startMs,
    required int endMs,
    int episodeIndex = 0,
    int? audioStreamIndex,
    int? audioStreamCount,
    int audioChannels = 1,
    String audioBitrate = '64k',
  }) async {
    if (endMs <= startMs) return null;
    final File? file = await resolveVideoFile(id, episodeIndex: episodeIndex);
    if (file == null) return null;
    return _clipAudioFrom(
      file.path,
      startMs: startMs,
      endMs: endMs,
      audioStreamIndex: audioStreamIndex,
      audioStreamCount: audioStreamCount,
      audioChannels: audioChannels,
      audioBitrate: audioBitrate,
    );
  }

  /// 远端原盘会话：按（盘, title）裁音频（见 [VideoDiscTitleAudioHost]）。title 的成员
  /// 路径只由 [id] 那一行自己的盘根拼出（[videoBookDiscTitlePath]），ffmpeg 经蓝光后端
  /// 按播放列表读盘上的 m2ts，与 [clipVideoAudio] 对蓝光行同一条路。
  @override
  Future<File?> clipVideoDiscTitleAudio(
    String id, {
    required String discTitle,
    required int startMs,
    required int endMs,
    int? audioStreamIndex,
    int? audioStreamCount,
    int audioChannels = 1,
    String audioBitrate = '64k',
  }) async {
    if (endMs <= startMs) return null;
    final VideoBookRow? row = await _db.getVideoBookByBookUid(id);
    if (row == null) return null;
    final String? path = videoBookDiscTitlePath(
      videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
      discTitle: discTitle,
    );
    if (path == null || !await hasLocalMediaFile(path)) return null;
    return _clipAudioFrom(
      path,
      startMs: startMs,
      endMs: endMs,
      audioStreamIndex: audioStreamIndex,
      audioStreamCount: audioStreamCount,
      audioChannels: audioChannels,
      audioBitrate: audioBitrate,
    );
  }

  /// 把本机媒体 [inputPath] 的 `[startMs, endMs)` 裁进独立临时目录（调用方读完删该
  /// 目录）；失败清掉临时目录并返回 null。
  Future<File?> _clipAudioFrom(
    String inputPath, {
    required int startMs,
    required int endMs,
    int? audioStreamIndex,
    int? audioStreamCount,
    required int audioChannels,
    required String audioBitrate,
  }) async {
    final Directory tmp = await createScratchTemp('fushi_clip_audio');
    final String out = p.join(tmp.path, 'clip.aac');
    final String? result = await extractAudioSegmentViaFfmpeg(
      inputPath: inputPath,
      startMs: startMs,
      endMs: endMs,
      outputPath: out,
      audioStreamIndex: audioStreamIndex,
      audioStreamCount: audioStreamCount,
      audioChannels: audioChannels,
      audioBitrate: audioBitrate,
      timeout: clipVideoAudioTimeout(endMs - startMs),
    );
    if (result == null) {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {
        // best-effort：临时目录清理失败不影响返回 null（裁切已失败）。
      }
      return null;
    }
    return File(result);
  }

  /// 反馈 6nBmSBj_2W：host 端替 client 裁片段原料（见 [VideoClipExportHost]）。用
  /// [resolveVideoFile] 反查本地文件后逐帧精确重编码裁出无字幕 mp4（本地路径、不经
  /// 网络 / TLS）。裁到独立临时目录，调用方传完删该目录；失败清理并返回 null。
  @override
  Future<File?> clipVideoSegment(
    String id, {
    required int startMs,
    required int endMs,
    int episodeIndex = 0,
    int? audioStreamIndex,
    int? audioStreamCount,
  }) async {
    if (startMs < 0 || endMs <= startMs) return null;
    final File? file = await resolveVideoFile(id, episodeIndex: episodeIndex);
    if (file == null) return null;
    final Directory tmp = await createScratchTemp('fushi_clip_video');
    final String? result = await exportVideoClipSourceSegmentViaFfmpeg(
      inputPath: file.path,
      startMs: startMs,
      endMs: endMs,
      outputPath: p.join(tmp.path, 'clip.mp4'),
      audioStreamIndex: audioStreamIndex,
      audioStreamCount: audioStreamCount,
    );
    if (result == null) {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {
        // best-effort：裁切已失败，临时目录清理失败不影响返回 null。
      }
      return null;
    }
    return File(result);
  }

  /// 读 host 端 [id] 视频的播放断点（TODO-653 / TODO-816 断点②）。
  ///
  /// 真相源是 `video_progress` 的 `(id, episodeIndex)`（[VideoProgressStore]）：host
  /// 本机播放、client 上报与远端回灌都落这一行。整条（第 0 集）在库时读前先收养同 uid 的
  /// progress-only 记录（[ProgressOnlyHost]）；不在库的记录由端点经 [ProgressOnlyHost] 读。
  @override
  Future<({int positionMs, int updatedAtMs})> getVideoPosition(
    String id, {
    int episodeIndex = 0,
  }) async {
    if (episodeIndex > 0) return _videoPositionOf(id, episodeIndex);
    await _progressOnly._ensureAdopted();
    return _syncStateLocked(
      () => _db.transaction(() async {
        if (await _db.getVideoBookByBookUid(id) != null) {
          await _progressOnly._adoptVideo(id);
        }
        return _videoPositionOf(id, 0);
      }),
    );
  }

  Future<({int positionMs, int updatedAtMs})> _videoPositionOf(
    String id,
    int episodeIndex,
  ) async => (await VideoProgressStore.of(
    _db,
  ).read(VideoProgressKey(id, episodeIndex: episodeIndex))).position;

  /// 把 client 上报的 [id] 视频断点写入 host（TODO-653）。旧口径（无前置条件、
  /// 丢弃回执），等价于 [putVideoPositionChecked]`(expectedPositionsMs: null)`。
  @override
  Future<void> putVideoPosition(
    String id,
    int positionMs,
    int updatedAtMs, {
    int episodeIndex = 0,
  }) async {
    await putVideoPositionChecked(
      id,
      positionMs,
      updatedAtMs,
      episodeIndex: episodeIndex,
    );
  }

  /// 带回执与可选前置条件的视频断点写入（BUG-4431，[LivePositionWriteHost]）。判定
  /// 口径只在 [resolveRegisterWrite] 一处；host 当前值取 [getVideoPosition] 同一份读
  /// （与清单同一派生函数，BUG-4430）。分集的存在性闸门在端点（404），这里不重复。
  ///
  /// 整条（第 0 集）：视频在库 → 先收养同 uid 的 progress-only 记录再写；不在库 → 写这个 uid
  /// 的记录（已有就照常更新；没有且 [createProgressOnly] → 新建，受上限约束；否则 missing，
  /// 规则见 [ProgressOnlyHost]）。
  Future<LivePositionWriteOutcome> putVideoPositionChecked(
    String id,
    int positionMs,
    int updatedAtMs, {
    int episodeIndex = 0,
    List<int>? expectedPositionsMs,
    bool createProgressOnly = false,
  }) async {
    if (episodeIndex <= 0) await _progressOnly._ensureAdopted();
    // 读-比较-写在同步状态窄锁内（与 [putBookProgress] 同纪律）：两个对端并发上报
    // 不会互相用旧值盖掉对方；不用 _runExclusive，免得排在本机整轮同步后面超时。
    // 同时放进一个 DB 事务（BUG-3537）：本机出站同步落地在事务里比较后写入，这里
    // 的读-比较-写也须原子，否则出站落地插在「读 current」与「写 winner」之间会被
    // 按旧 current 算出的 winner 盖掉。前置条件也在同一事务里比较。
    late LivePositionWriteOutcome outcome;
    await _runSyncStateExclusive(
      () => _db.transaction(() async {
        if (episodeIndex <= 0) {
          if (await _db.getVideoBookByBookUid(id) == null) {
            outcome = await _progressOnly._putPosition(
              ProgressOnlyPositionKind.video,
              id,
              positionMs: positionMs,
              updatedAtMs: updatedAtMs,
              expectedPositionsMs: expectedPositionsMs,
              createProgressOnly: createProgressOnly,
            );
            return;
          }
          await _progressOnly._adoptVideo(id);
        }
        final ({int positionMs, int updatedAtMs}) current =
            await _videoPositionOf(id, episodeIndex);
        // BUG-3367：上报戳截到 host 当前时刻 + 余量；已存的超限毒戳按 0 比较以便自愈。
        final ({
          LiveWriteResult result,
          ({int positionMs, int updatedAtMs}) next,
        })
        decision = resolveRegisterWrite(
          kPlaybackPositionRegister,
          current: current,
          incoming: (positionMs: positionMs, updatedAtMs: updatedAtMs),
          expected: expectedPositionsMs,
          nowMs: DateTime.now().millisecondsSinceEpoch,
        );
        if (decision.result == LiveWriteResult.applied) {
          await _writeVideoPositionWinner(id, episodeIndex, decision.next);
        }
        outcome = LivePositionWriteOutcome(
          result: decision.result,
          positionMs: decision.next.positionMs,
          updatedAtMs: decision.next.updatedAtMs,
        );
      }),
    );
    return outcome;
  }

  /// 胜者落 `(id, episodeIndex)`。戳是**对端的** updatedAtMs（绝不是 now）：传 now
  /// 会把对方三天前看的冒充成本机刚看的，钉死合集续播锚点（BUG-1542）。host 自己的
  /// UI（继续观看 / 下一集 / 合集续播锚点）读同一行，对端进度不再需要另行镜像
  /// （BUG-1731）。
  Future<void> _writeVideoPositionWinner(
    String id,
    int episodeIndex,
    ({int positionMs, int updatedAtMs}) winner,
  ) => VideoProgressStore.of(_db).putPosition(
    VideoProgressKey(id, episodeIndex: episodeIndex),
    positionMs: winner.positionMs,
    at: winner.updatedAtMs,
  );

  /// [id] 视频的主归属合集行（无归属 / 未知 id 返回 null）。系列级播放偏好
  /// （`subtitleDelayMs`）解析用，与清单侧 [_primaryCollectionData] 同折叠语义
  /// （最小 collectionId 主归属）。两次轻查询（主归属映射 + 单行取合集）。
  Future<MediaCollectionRow?> _primaryVideoCollectionRow(String id) async {
    final Map<String, int> primaryByEntry = await _db
        .getPrimaryCollectionIdByEntry();
    final int? cid = primaryByEntry[MediaKind.video.compositeKey(id)];
    if (cid == null) return null;
    return _db.getMediaCollectionById(cid);
  }

  /// 读 host 端视频 [id] 的播放偏好带戳状态（[VideoPlaybackSyncHost]）。
  ///
  /// 与本机播放同一决议：[VideoPlaybackSettingsStore.resolve]（系列级 ?? 逐条值作无戳
  /// 基底，与带戳字段逐字段「严格较新者胜」）。
  @override
  Future<VideoPlaybackSyncState> getVideoPlayback(String id) async {
    final VideoBookRow? row = await _db.getVideoBookByBookUid(id);
    final MediaCollectionRow? col = row == null
        ? null
        : await _primaryVideoCollectionRow(id);
    final VideoProgress progress = await VideoProgressStore.of(
      _db,
    ).read(VideoProgressKey(id));
    return VideoPlaybackSettingsStore.resolve(
      await VideoPlaybackSettingsStore(_db).row(id),
      nowMs: DateTime.now().millisecondsSinceEpoch,
      series: col,
      baseCompletedAt: progress.completedAt,
      completedAt: progress.completedAt,
      completedMarkedAt: progress.completedStampAt,
    );
  }

  /// 把 client 上报的播放偏好合并进 host（[VideoPlaybackSyncHost]）。
  ///
  /// 存在性闸门：host 无该 id 的 VideoBooks 行 → no-op（防任意 id 写脏 prefs，与
  /// [putVideoPosition] 同语义）。调轴类字段越界 clamp
  /// ±[kVideoSubtitleDelayLimitMs]；各字段时间戳截到 host 当前时刻 + 5 分钟时钟
  /// 偏差余量——未来戳会永久锁死后续所有端的正常覆盖。胜出字段写进逐条
  /// 播放设置（本机播放读的同一张表），合集成员再写穿系列级列（不写会被非 null 系列级
  /// 值遮蔽）。
  @override
  Future<void> putVideoPlayback(
    String id,
    VideoPlaybackSyncState incoming,
  ) async {
    if (incoming.isEmpty) return;
    if (await _db.getVideoBookByBookUid(id) == null) return;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    int capAt(int at) => capFutureSyncStamp(at, nowMs: nowMs);
    final VideoPlaybackSyncState capped = VideoPlaybackSyncState(
      delayMs: incoming.delayMs.clamp(
        -kVideoSubtitleDelayLimitMs,
        kVideoSubtitleDelayLimitMs,
      ),
      delayAt: capAt(incoming.delayAt),
      audioTrackId: incoming.audioTrackId,
      audioTrackAt: capAt(incoming.audioTrackAt),
      secondarySubtitleSource: incoming.secondarySubtitleSource,
      secondarySubtitleAt: capAt(incoming.secondarySubtitleAt),
      secondaryDelayMs: incoming.secondaryDelayMs?.clamp(
        -kVideoSubtitleDelayLimitMs,
        kVideoSubtitleDelayLimitMs,
      ),
      secondaryDelayAt: capAt(incoming.secondaryDelayAt),
      completedAt: incoming.completedAt,
      completedMarkedAt: capAt(incoming.completedMarkedAt),
    );
    final VideoPlaybackSyncState held = await getVideoPlayback(id);
    final VideoPlaybackSyncState merged = VideoPlaybackSyncState.merge(
      held,
      capped,
      nowMs: nowMs,
    );
    if (merged == held) return; // host 已存更新或相等，no-op。
    final MediaCollectionRow? col = await _primaryVideoCollectionRow(id);
    final VideoPlaybackSettingsStore playback = VideoPlaybackSettingsStore(_db);

    if (merged.delayAt > 0 && merged.delayAt != held.delayAt) {
      await playback.stampDelay(id, merged.delayMs, atMs: merged.delayAt);
      if (col != null) {
        await _db.updateMediaCollectionSubtitleDelayMs(col.id, merged.delayMs);
      }
    }
    if (merged.audioTrackAt > 0 && merged.audioTrackAt != held.audioTrackAt) {
      await playback.stampAudioTrack(
        id,
        merged.audioTrackId,
        atMs: merged.audioTrackAt,
      );
      if (col != null) {
        await _db.updateMediaCollectionAudioTrackId(
          col.id,
          merged.audioTrackId,
        );
      }
    }
    if (merged.secondarySubtitleAt > 0 &&
        merged.secondarySubtitleAt != held.secondarySubtitleAt) {
      await playback.stampSecondarySubtitle(
        id,
        switch (merged.secondarySubtitleSource) {
          final String source when source.isNotEmpty => storedSubtitleSourceOf(
            source,
          ),
          _ => null,
        },
        atMs: merged.secondarySubtitleAt,
      );
    }
    if (merged.secondaryDelayAt > 0 &&
        merged.secondaryDelayAt != held.secondaryDelayAt) {
      await playback.stampSecondaryDelay(
        id,
        merged.secondaryDelayMs,
        atMs: merged.secondaryDelayAt,
      );
      if (col != null) {
        await _db.updateMediaCollectionSecondarySubtitleDelayMs(
          col.id,
          merged.secondaryDelayMs,
        );
      }
    }
    // 看完标记：对端手动标记 / 取消已看（严格较新）→ 落进度表，host 本机库页与之后
    // 下发给其它 client 的清单都跟着变。
    if (merged.completedMarkedAt > 0 &&
        merged.completedMarkedAt != held.completedMarkedAt) {
      await VideoProgressStore.of(_db).mergeCompleted(
        id,
        completedAt: merged.completedAt,
        stampAt: merged.completedMarkedAt,
      );
    }
  }

  /// 廉价判断 host 库是否已存在 bookUid 为 [id] 的视频（一次 DB 查询）。
  @override
  Future<bool> videoExists(String id, {int episodeIndex = 0}) async {
    _assertSafeVideoId(id);
    if (episodeIndex == 0) return (await _db.getVideoBookByBookUid(id)) != null;
    // 按集：与 [resolveVideoFile] 同一 DB-only 反查（越界 / 负下标 → null），但不
    // 判本机有没有媒体文件。
    return (await _resolveEpisodeVideoPath(id, episodeIndex)) != null;
  }

  /// 从 host 视频库删除 bookUid 为 [id] 的视频（[VideoDeletionHost]）。
  ///
  /// 与 host 用户在自己视频库长按删除同语义：repository 的完整删除 operation 负责
  /// DB 行 + 字幕 cue + 合集引用 + 删除墓碑及 app-owned 配图/字幕回收；host 再回收
  /// 自己接收上传时创建的视频副本。用户自己导入的原始视频文件绝不删除。
  ///
  /// [dismissFromSources] 与 [LocalBookLibraryHost.deleteBook] 同口径。
  @override
  Future<void> deleteVideo(String id, {bool dismissFromSources = true}) async {
    _assertSafeVideoId(id);
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) throw VideoScrapeMaintenanceActiveError();
    try {
      VideoBookRow? removed;
      Future<void> Function()? reclaim;
      Future<void> remove() => _runDeletion(
        (PeerDeleteOperation? operation) async {
          final VideoBookRow? row = await _db.getVideoBookByBookUid(id);
          if (row == null) return;
          if (operation != null && (row.localAddedAt ?? 0) > operation.cutoff) {
            return;
          }
          // 事务里只删行与写回执；派生缓存的磁盘回收排到提交之后（回执落库失败回滚时，
          // 行还在、缓存也还在）。
          final bool deleted = await VideoBookRepository(_db)
              .deleteVideoBookAndReclaimAssets(
                id,
                scope: DeleteScope.syncEverywhere,
                compactDatabase: false,
                dismissFromSources: dismissFromSources,
                deferReclaim: (Future<void> Function() run) => reclaim = run,
              );
          if (deleted) removed = row;
        },
        guard: (Future<void> Function() action) =>
            VideoCoverMutationGate.runExclusive(action),
        afterCommit: () async {
          await reclaim?.call();
          if (removed case final VideoBookRow row) {
            await _deleteUploadedVideoCopy(row);
          }
        },
      );
      if (!dismissFromSources) {
        await remove();
        return;
      }
      // 删行与回执同一个事务：来源里原件的指纹要在开事务之前取好。
      await _db.withSourceDismissalFingerprints(
        mediaTypes: <String>{SourceLibraryKind.video.dbValue},
        uids: <String>[id],
        action: remove,
      );
    } finally {
      lease.release();
    }
  }

  /// [row] 的上传副本所在目录：`videoPath` 落在本 host 给这个 id 用的目录里才有，否则
  /// null。host 用户自己导入的原片不在这些目录下，所以这条 [p.isWithin] 判据就是
  /// 「这些字节是 app 自己搬进来的」的证明。旧版本建的目录（[_legacyUploadedVideoDirName]）
  /// 继续认。
  Directory? _uploadedCopyDirOf(VideoBookRow row) {
    final String videoPath = rootRegistry.localPathOrEmpty(row.videoPath);
    for (final String name in <String>[
      _uploadedVideoDirName(row.bookUid),
      _legacyUploadedVideoDirName(row.bookUid),
    ]) {
      final String dir = p.join(_uploadedVideoRoot.path, name);
      if (p.isWithin(dir, videoPath)) return Directory(dir);
    }
    return null;
  }

  /// 库里除 [exceptUid] 外的行还指着的本机文件（[platformPathKey]）。
  Future<Set<String>> _localPathsReferencedByOthers(String exceptUid) async {
    final VideoLibraryFileReferences all = await VideoBookRepository(
      _db,
    ).readFileReferences();
    return VideoLibraryFileReferences(<VideoBookRow>[
      for (final VideoBookRow row in all.library)
        if (row.bookUid != exceptUid) row,
    ], all.settings).protectedLocalPaths();
  }

  /// [referenced]（[platformPathKey]）里有没有文件在 [dir] 之内。
  bool _anyWithin(Directory dir, Set<String> referenced) {
    final String key = platformPathKey(dir.path);
    return referenced.any((String path) => p.isWithin(key, path));
  }

  /// 把视频放到 [path] 会不会与同目录里别的行的文件（[referenced]）撞名：同名就是覆盖它，
  /// 只差扩展名则两部视频抢同一批 sidecar 字幕（按主干匹配，忽略大小写）。
  bool _clashesWithOthers(String path, Set<String> referenced) {
    final String dir = platformPathKey(p.dirname(path));
    final String stem = p.basenameWithoutExtension(path).toLowerCase();
    return referenced.any(
      (String other) =>
          p.equals(p.dirname(other), dir) &&
          p.basenameWithoutExtension(other).toLowerCase() == stem,
    );
  }

  /// 删除 [row] 的 client 上传副本；不是上传副本的一个字节都不动。
  ///
  /// 目录归它独占时整个删掉（连字幕、备份一起）。旧目录名会撞名，目录里还有别的视频时
  /// 只删它自己那份视频与字幕。
  Future<void> _deleteUploadedVideoCopy(VideoBookRow row) async {
    final Directory? owned = _uploadedCopyDirOf(row);
    if (owned == null || !await owned.exists()) return;
    try {
      final Set<String> referenced = await _localPathsReferencedByOthers(
        row.bookUid,
      );
      await _db.flushCommitsToDisk();
      if (!_anyWithin(owned, referenced)) {
        await owned.delete(recursive: true);
        return;
      }
      final String videoPath = rootRegistry.localPathOrEmpty(row.videoPath);
      // 两行撞到同一个文件（同名上传互相覆盖过）：文件还归另一行。
      if (referenced.contains(platformPathKey(videoPath))) return;
      await deleteLocalVideoFiles(
        candidates: <String>[
          videoPath,
          ...await localVideoSidecarSubtitleCandidates(<String>[videoPath]),
        ],
        stillReferenced: referenced,
      );
    } catch (_) {
      // best-effort：目录被占用等失败不影响 DB 已删。
    }
  }

  /// 接收 client 上传的单文件视频并注册进 host 视频库（client→host live push）。
  ///
  /// 落盘目录按 [id] 确定（[_uploadedVideoDirName]），已有副本则沿用它的目录——字幕就在
  /// 旁边，不能换地方；只有新文件会与同目录里别的视频撞名（[_clashesWithOthers]）才
  /// 放去新目录。换了位置就收掉旧视频文件，故重复上传同一视频不留孤儿；
  /// `upsertVideoBook` 幂等按 bookUid 覆盖同一行。封面 best-effort 抽取，与建行解耦
  /// （绝不挡上传落库）。
  @override
  Future<void> importVideo(
    File videoFile, {
    required String id,
    required String title,
    String? originalFileName,
  }) async {
    _assertSafeVideoId(id);
    await _runExclusive(() async {
      final VideoBookRow? previous = await _db.getVideoBookByBookUid(id);
      final Directory? previousDir = previous == null
          ? null
          : _uploadedCopyDirOf(previous);
      final Set<String> referenced = previousDir == null
          ? const <String>{}
          : await _localPathsReferencedByOthers(id);
      final String fileName = _uploadedVideoFileName(originalFileName, id);
      final Directory destDir =
          previousDir != null &&
              !_clashesWithOthers(
                p.join(previousDir.path, fileName),
                referenced,
              )
          ? previousDir
          : Directory(
              p.join(_uploadedVideoRoot.path, _uploadedVideoDirName(id)),
            );
      await destDir.create(recursive: true);
      final File dest = File(p.join(destDir.path, fileName));
      await _moveFileInto(videoFile, dest);
      // client 的视频 id 就是身份：同 id 重传覆盖同一行（入库单一入口的本地落点语义）。
      (await VideoLibraryIntake(_db).admitLocalFiles(<LocalVideoFileAdmission>[
        LocalVideoFileAdmission(
          path: dest.path,
          identity: VideoUidIdentity(id),
          prepare: videoRowDraft(
            VideoRowDraft(
              title: title,
              fields: VideoBooksCompanion(
                // 无外挂字幕上传：回退内嵌默认轨（与 client 下载无字幕分支一致）。
                embeddedSubtitleTrack: const Value<int?>(0),
                importedAt: Value(DateTime.now().millisecondsSinceEpoch),
              ),
            ),
          ),
        ),
      ])).single.admittedOrThrow;
      if (previous == null || previousDir == null) return;
      // 换了位置：只收旧视频文件。旧字幕可能还是这一行的当前字幕（主机上补的、远端播放时
      // 设的默认字幕，client 手里没有），留着。
      final String oldPath = rootRegistry.localPathOrEmpty(previous.videoPath);
      if (platformPathKey(oldPath) != platformPathKey(dest.path)) {
        await _db.flushCommitsToDisk();
        await deleteLocalVideoFiles(
          candidates: <String>[oldPath],
          stillReferenced: referenced,
        );
      }
    });
    // 封面 best-effort，与建行解耦：抽帧走 ffmpeg 慢，失败留空占位（移动端无 ffmpeg
    // 返 null），绝不让封面失败使整个上传报错。
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease != null) {
      try {
        await VideoCoverMutationGate.runExclusive(() async {
          final VideoBookRow? row = await _db.getVideoBookByBookUid(id);
          if (row == null) return;
          final CoverMetaStore store = CoverMetaStore(
            await _videoCoversDirectory(),
          );
          if (!await store.allowsAutoFrameWrite(id)) return;
          final String? coverPath = await _extractVideoCover(
            videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
            bookUid: id,
          );
          if (coverPath != null && coverPath.isNotEmpty) {
            await _db.updateVideoBookCover(
              id,
              rootRegistry.toStored(coverPath),
            );
            final bool committed = await store.markAutoFrameAfterWrite(id);
            if (!committed) {
              engineLog.log(
                'sync.videoCover.provenanceConflict',
                StateError('封面来源在自动抽帧期间发生变化: $id'),
                StackTrace.current,
              );
            }
          }
        });
      } catch (error, stack) {
        // best-effort：封面失败不影响上传成功。
        engineLog.log('sync.videoCover.backfill', error, stack);
      } finally {
        lease.release();
      }
    }
  }

  /// 收下对端注册的流媒体书（[StreamVideoSyncHost]，拍板台 Z2OhxAjKVv）。
  ///
  /// 只建行、不碰任何视频字节：URL + 重开规格 + 标题。host 已有同 uid 的行一律不动
  /// （host 的标题 / 封面 / 进度是它自己的真相）。删除墓碑闸门在端点（409），这里
  /// 不重复；新建的行经 `upsertVideoBook` 清掉同 uid 的旧墓碑——端点已确认这是删除
  /// 之后的重新加入。YouTube 行随后尽力补一张缩略图封面，失败只是没封面。
  @override
  Future<bool> registerStreamVideo(
    String id,
    StreamVideoRegistration entry,
  ) async {
    if (!isSyncableStreamVideo(bookUid: id, videoPath: entry.url)) {
      throw ArgumentError.value(id, 'id', 'not a syncable stream video');
    }
    bool created = false;
    await _runExclusive(() async {
      final VideoAdmitted admitted =
          (await VideoLibraryIntake(_db).admitRemoteReferences(
            <RemoteVideoReferenceAdmission>[
              streamVideoAdmission(
                bookUid: id,
                title: entry.title,
                url: entry.url,
                streamSpecJson: entry.streamSpecJson,
                importedAt: entry.importedAt,
                nowMs: DateTime.now().millisecondsSinceEpoch,
              ),
            ],
          )).single.admittedOrThrow;
      created = admitted.isNew;
    });
    if (created) {
      try {
        await backfillStreamVideoThumbnailCover(
          _db,
          bookUid: id,
          url: entry.url,
          coversDir: await _videoCoversDirectory(),
        );
      } catch (error, stack) {
        // best-effort：封面失败不影响注册成功。
        engineLog.log('sync.streamVideo.cover', error, stack);
      }
    }
    return created;
  }

  /// 接收 client 上传的视频外挂字幕并落到视频同目录（BUG-964，client→host live push）。
  ///
  /// 落盘名 = `<host 视频文件 stem><suffix>`，与 [resolveVideoSubtitle] 的同 stem
  /// 匹配规则天然一致；[suffix] 经 [isSidecarSubtitleSuffix] 白名单校验（拒路径
  /// 分隔符/穿越）。落位后按这一视频的目标语言重解析首选 sidecar（多字幕推送顺序无关、
  /// 结果收敛），镜像 client 下载路径（home_video_page `_registerDownloadedVideo`）
  /// 的行语义：`subtitleSource`/`subtitleFormat` 指向首选 sidecar、
  /// `embeddedSubtitleTrack=null`（播放走外挂）、解析 cue 落库（坏字幕 best-effort
  /// 跳过，不挡文件落位——host 仍能把字节原样转发给其它 client）。
  @override
  Future<void> importVideoSubtitle(
    File subtitleFile, {
    required String id,
    required String suffix,
  }) async {
    _assertSafeVideoId(id);
    if (!isSidecarSubtitleSuffix(suffix)) {
      throw ArgumentError.value(suffix, 'suffix', 'unsafe subtitle suffix');
    }
    await _runExclusive(() async {
      final VideoBookRow row = await _videoRowWithLocalFile(id);
      await _placeVideoSubtitleSidecar(
        subtitleFile,
        row: row,
        suffix: await _ownedSidecarSuffixFor(
          rootRegistry.localPathOrEmpty(row.videoPath),
          suffix,
        ),
      );
    });
  }

  /// 远端播放时用户导入 / 重定时的字幕设为默认（见 [VideoSubtitleDefaultHost]）。
  @override
  Future<String> importDefaultVideoSubtitle(
    File subtitleFile, {
    required String id,
    required String format,
    int episodeIndex = 0,
  }) async {
    _assertSafeVideoId(id);
    if (episodeIndex < 0) {
      throw ArgumentError.value(episodeIndex, 'episodeIndex', 'negative');
    }
    if (defaultSidecarSubtitleSuffix(format, langCode: '') == null) {
      throw ArgumentError.value(format, 'format', 'not a subtitle format');
    }
    // 实际落盘后缀：名字会被同目录 stem 更长的视频认领时省掉语言标记
    // （[_ownedSidecarSuffixFor]），回给 client 的是这个。
    String placed = '';
    await _runExclusive(() async {
      final VideoBookRow row = await _videoRowWithLocalFile(id);
      // 这一视频的目标语言标记版后缀（`.ja.srt` / `.zh-Hant.ass`）：上传的默认字幕
      // 要成为这一视频自动挑中的那份。
      final String languageTag = await _videoSubtitleLanguageTagFor(row);
      final String suffix = defaultSidecarSubtitleSuffix(
        format,
        langCode: languageTag,
      )!;
      if (episodeIndex == 0) {
        placed = await _ownedSidecarSuffixFor(
          rootRegistry.localPathOrEmpty(row.videoPath),
          suffix,
        );
        await _displaceSidecarsFor(
          rootRegistry.localPathOrEmpty(row.videoPath),
          placed,
          languageTag,
        );
        await _placeVideoSubtitleSidecar(
          subtitleFile,
          row: row,
          suffix: placed,
        );
        return;
      }
      // 播放列表第 N 集：落到那一集文件旁。行上的 `subtitleSource` / cue 属于第 0 集
      // （[resolveVideoSubtitle] 只对第 0 集读它），这里不碰；第 N 集的默认字幕由
      // sidecar 优先级决定，让位规则与第 0 集相同。
      final String? episodePath = videoBookEpisodePath(
        videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
        playlistJson: row.playlistJson,
        episodeIndex: episodeIndex,
      );
      if (episodePath == null ||
          lacksLocalMediaFile(episodePath) ||
          await _existingFilePathAsync(episodePath) == null) {
        throw StateError('video $id has no local episode $episodeIndex');
      }
      placed = await _ownedSidecarSuffixFor(episodePath, suffix);
      await _displaceSidecarsFor(episodePath, placed, languageTag);
      await _moveFileInto(
        subtitleFile,
        File(
          p.join(
            p.dirname(episodePath),
            '${p.basenameWithoutExtension(episodePath)}$placed',
          ),
        ),
      );
    });
    return placed;
  }

  /// [videoPath] 旁落一份后缀 [suffix] 的 sidecar 实际该用的后缀：与播放器选字幕
  /// 同一条「最长主干认领」（[ownedSidecarSuffix]）——`<stem><suffix>` 会被同目录
  /// stem 更长的视频认领时省掉语言标记，不把字幕落成别的视频的。目录读不了按原样。
  Future<String> _ownedSidecarSuffixFor(String videoPath, String suffix) async {
    final List<String>? names = await _listDirFileNamesAsync(
      p.dirname(videoPath),
    );
    if (names == null) return suffix;
    return ownedSidecarSuffix(
      p.basenameWithoutExtension(videoPath),
      suffix,
      names,
    );
  }

  /// 清掉视频字幕（[VideoSubtitleClearHost]）。
  @override
  Future<VideoSubtitleClearResult> clearVideoSubtitle(
    String id, {
    VideoSubtitleClearScope which = VideoSubtitleClearScope.primary,
    bool allSidecars = false,
  }) async {
    _assertSafeVideoId(id);
    late VideoSubtitleClearResult result;
    await _runExclusive(() async {
      final VideoBookRow? row = await _db.getVideoBookByBookUid(id);
      if (row == null) throw StateError('unknown video: $id');
      final Map<String, String?> cleared = <String, String?>{};
      final List<String> clearedUnresolvable = <String>[];
      final Set<String> toBackUp = <String>{};
      if (which.clearsPrimary) {
        _recordClearedSource(
          'primary',
          row.subtitleSource,
          cleared: cleared,
          unresolvable: clearedUnresolvable,
        );
        final String? own = _ownSidecarPath(
          rootRegistry.localPathOrEmpty(row.videoPath),
          localSubtitleFileOf(row.subtitleSource),
        );
        if (own != null) toBackUp.add(own);
      }
      final VideoPlaybackSettingsStore playback = VideoPlaybackSettingsStore(
        _db,
      );
      if (which.clearsSecondary) {
        final StoredSubtitleSource? secondary = (await playback.row(
          id,
        ))?.secondarySubtitle;
        _recordClearedSource(
          'secondary',
          secondary,
          cleared: cleared,
          unresolvable: clearedUnresolvable,
        );
        final String? own = _ownSidecarPath(
          rootRegistry.localPathOrEmpty(row.videoPath),
          localSubtitleFileOf(secondary),
        );
        if (own != null) toBackUp.add(own);
      }
      final String dir = p.dirname(
        rootRegistry.localPathOrEmpty(row.videoPath),
      );
      final String stem = p.basenameWithoutExtension(
        storedPathNamingText(row.videoPath),
      );
      if (allSidecars &&
          !isNetworkOnlyVideoPath(
            rootRegistry.tryResolveNullable(row.videoPath),
          )) {
        for (final String name in listSidecarSubtitles(
          stem,
          await _listDirFileNamesAsync(dir) ?? const <String>[],
        )) {
          toBackUp.add(p.join(dir, name));
        }
      }
      // 先挪文件、全部成功后再写 DB：文件被占用（Windows 上播放器 / 编辑器开着）
      // 时 rename 会失败，先清 DB 就会留下「DB 说没字幕、文件还在」的半成品——
      // 播放页照样从 sidecar 发现它，用户以为清了其实没清。挪到一半失败把已挪的
      // 改回去，DB 写失败同样回滚，两侧要么都变、要么都不变。
      final Map<String, String> backedUp = await _backUpSidecars(toBackUp);
      try {
        await _db.transaction(() async {
          if (which.clearsPrimary) {
            await _db.updateVideoBookPrimarySubtitle(
              id,
              subtitleSource: null,
              subtitleFormat: null,
            );
            // 主字幕解析出的 cue 与它同生同灭：留着会让查词 / 句子列表继续显示旧字幕。
            await _db.replaceCuesForBook(id, const <AudioCuesCompanion>[]);
          }
          if (which.clearsSecondary) {
            // 清副字幕是一次真实选择：带戳写，互联对端同样收敛（只清值不盖戳会被
            // 先前更晚的带戳值盖回去）。
            await playback.stampSecondarySubtitle(id, null);
          }
        });
      } on Object {
        await _restoreSidecars(backedUp);
        rethrow;
      }
      result = VideoSubtitleClearResult(
        clearedSources: cleared,
        clearedUnresolvableSources: clearedUnresolvable,
        backedUpFiles: backedUp,
        remainingSidecars:
            isNetworkOnlyVideoPath(
              rootRegistry.tryResolveNullable(row.videoPath),
            )
            ? const <String>[]
            : listSidecarSubtitles(
                stem,
                await _listDirFileNamesAsync(dir) ?? const <String>[],
              ),
      );
    });
    _db.notifyVideoLibraryChanged();
    return result;
  }

  /// 把 [paths] 里仍存在的文件逐个改名成不覆盖旧备份的 `<原名>.fushi-bak`，返回
  /// 原路径 → 备份路径。任何一个改名失败：已改名的全部改回，抛
  /// [VideoSubtitleSidecarBusy]（端点映射 409 + 错误码），文件侧原样不变。
  ///
  /// 全程 async IO：字幕与视频同目录、常在网络盘上（BUG-3756）。
  Future<Map<String, String>> _backUpSidecars(Set<String> paths) async {
    final Map<String, String> backedUp = <String, String>{};
    for (final String path in paths) {
      final File file = File(path);
      if (!await file.exists()) continue;
      final String backup = await _freeBackupPath(path);
      try {
        await file.rename(backup);
      } on FileSystemException catch (error) {
        final List<String> notRestored = await _restoreSidecars(backedUp);
        throw VideoSubtitleSidecarBusy(
          path: path,
          reason: error.osError?.message ?? error.message,
          notRestored: notRestored,
        );
      }
      backedUp[path] = backup;
    }
    return backedUp;
  }

  /// 把 [_backUpSidecars] 挪走的文件改回原名（回滚），返回没能改回的原路径。
  Future<List<String>> _restoreSidecars(Map<String, String> backedUp) async {
    final List<String> failed = <String>[];
    for (final MapEntry<String, String> entry in backedUp.entries) {
      try {
        await File(entry.value).rename(entry.key);
      } on FileSystemException {
        failed.add(entry.key);
      }
    }
    return failed;
  }

  /// [id] 对应、且视频是 host 本地文件的库行；否则抛 [StateError]（端点映射 404）。
  /// 网络流（http(s) / rtsp …）与 `.strm` 流指针（[lacksLocalMediaFile]）都不算：
  /// 它们在 host 上没有可下发的视频本体（[resolveVideoFile] 恒 null），对端推来的
  /// 字幕落过去也没有播放端会读。
  Future<VideoBookRow> _videoRowWithLocalFile(String id) async {
    final VideoBookRow? row = await _db.getVideoBookByBookUid(id);
    if (row == null) throw StateError('unknown video: $id');
    final String videoPath = rootRegistry.localPathOrEmpty(row.videoPath);
    if (videoPath.isEmpty || lacksLocalMediaFile(videoPath)) {
      throw StateError('video has no local file: $id');
    }
    return row;
  }

  /// 把会压过（或同名覆盖）[suffix] 的旧 sidecar 改名成 `<原名>.fushi-bak`。只动
  /// 归这个视频的（[listSidecarSubtitles]，「最长主干认领」）：同目录 stem 更长的
  /// 视频认领的同名字幕是人家的，不碰。
  /// 备份名已被占用说明原始文件早就备份过，眼前这份是之前某次上传的产物，直接删。
  /// 全程 async IO：视频目录常在网络盘上（BUG-3756）。
  ///
  /// 谁「压过」它按这一视频的目标语言 [languageTag] 排（[sidecarNamesDisplacedBy]，与
  /// 播放器 / [resolveVideoSubtitle] 挑字幕同一条排序）。
  Future<void> _displaceSidecarsFor(
    String videoPath,
    String suffix,
    String languageTag,
  ) async {
    final String dir = p.dirname(videoPath);
    final String stem = p.basenameWithoutExtension(videoPath);
    final List<File> siblings = <File>[];
    try {
      await for (final FileSystemEntity e in Directory(
        dir,
      ).list(followLinks: false)) {
        if (e is File) siblings.add(e);
      }
    } on FileSystemException {
      return;
    }
    final List<String> ownedNames = listSidecarSubtitles(stem, <String>[
      for (final File f in siblings) p.basename(f.path),
    ]);
    final Set<String> owned = ownedNames
        .map((String n) => n.toLowerCase())
        .toSet();
    final Set<String> displaced = sidecarNamesDisplacedBy(
      stem,
      suffix,
      ownedNames,
      langCode: languageTag,
    );
    for (final File f in siblings) {
      final String nameLower = p.basename(f.path).toLowerCase();
      if (!displaced.contains(nameLower) || !owned.contains(nameLower)) {
        continue;
      }
      final File backup = File('${f.path}$kDisplacedSidecarBackupSuffix');
      if (await backup.exists()) {
        await f.delete();
      } else {
        await f.rename(backup.path);
      }
    }
  }

  /// 这一视频挑 sidecar 用的目标语言标签（空串 = 未知），只读它自己的证据。
  Future<String> _videoSubtitleLanguageTagFor(VideoBookRow row) async =>
      _videoSubtitleLanguageTagFrom(
        await VideoSubtitleLanguageEvidence.load(_db, bookUid: row.bookUid),
        row,
      );

  String _videoSubtitleLanguageTagFrom(
    VideoSubtitleLanguageEvidence evidence,
    VideoBookRow row,
  ) =>
      evidence
          .targetFor(
            row,
            explicitSubtitlePreference: _videoSubtitleExplicitLanguage(),
            globalDefaultContentLanguage: _videoDefaultContentLanguage(),
          )
          ?.tag ??
      '';

  /// 把上传的 [subtitleFile] 落到 `<视频 stem><suffix>`，再按这一视频的目标语言重解析
  /// 首选 sidecar 落库（[importVideoSubtitle] / [importDefaultVideoSubtitle] 共用）。
  Future<void> _placeVideoSubtitleSidecar(
    File subtitleFile, {
    required VideoBookRow row,
    required String suffix,
  }) async {
    final String id = row.bookUid;
    final String videoPath = rootRegistry.localPathOrEmpty(row.videoPath);
    final File dest = File(
      p.join(
        p.dirname(videoPath),
        '${p.basenameWithoutExtension(videoPath)}$suffix',
      ),
    );
    await _moveFileInto(subtitleFile, dest);
    final String? preferred = await findSidecarSubtitle(
      videoPath,
      langCode: await _videoSubtitleLanguageTagFor(row),
    );
    if (preferred == null) return; // 防御：刚落位的 dest 本身就是候选。
    final String ext = p
        .extension(preferred)
        .replaceFirst('.', '')
        .toLowerCase();
    List<AudioCue> cues = const <AudioCue>[];
    try {
      cues = await parseSubtitleCues(
        content: await readTextWithEncoding(File(preferred)),
        format: ext,
        bookUid: id,
      );
    } on Exception {
      // best-effort：解析失败不挡字幕文件落位。
    }
    await _db.updateVideoBookPrimarySubtitle(
      id,
      subtitleSource: StoredSubtitleSource.file(
        rootRegistry.toStored(preferred),
      ),
      subtitleFormat: ext,
      embeddedSubtitleTrack: const Value<int?>(null),
    );
    if (cues.isNotEmpty) {
      await _db.replaceCuesForBook(id, cues.map(AudioCue.toCompanion).toList());
    }
  }
}

/// [clipVideoAudio] 的 ffmpeg 超时：句子片段沿用 120s；整集音轨（client 远端对轴 /
/// 重定时拉整条音轨）按「至少 10 倍速转码」放大，两小时电影给到 12 分钟。
Duration clipVideoAudioTimeout(int spanMs) {
  final int scaled = (spanMs ~/ 10) ~/ 1000;
  return Duration(seconds: scaled > 120 ? scaled : 120);
}

/// 「设为默认字幕」让位的旧 sidecar 改名时追加的后缀；不是字幕扩展名，
/// [pickSidecar] / [listSidecarSubtitles] 都不会再把它当候选。
const String kDisplacedSidecarBackupSuffix = '.fushi-bak';

// ── 本域私有的顶层 helper（原 LocalLibraryHostService 的 private static；mixin 体内看不到
//    宿主类的 static，故提到库顶层）。

/// [LocalLibraryHostService.listVideos] 一行视频的文件系统事实（async 预取，见
/// `_videoFileFacts`）。
typedef _VideoFileFacts = ({
  int? sizeBytes,
  String? fileName,
  bool hasSubtitle,
  String? subtitleFileName,
  String? coverPath,
});

/// listVideos 文件系统预取的并发上限：网络盘冷目录时多个目录可以并行重列，又不至于
/// 把 dart:io 的 IO 线程池占满、拖慢 app 里其它 async 文件读写。
const int _kListVideosFsConcurrency = 8;

/// 按 [concurrency] 路并发对 [items] 逐个跑 [body]，结果与输入**同序**返回。
Future<List<R>> _mapWithConcurrency<T, R>(
  List<T> items,
  int concurrency,
  Future<R> Function(T item) body,
) async {
  final List<R?> out = List<R?>.filled(items.length, null);
  int next = 0;
  Future<void> worker() async {
    while (next < items.length) {
      final int i = next++;
      out[i] = await body(items[i]);
    }
  }

  await Future.wait(<Future<void>>[
    for (int w = 0; w < concurrency && w < items.length; w++) worker(),
  ]);
  return out.cast<R>();
}

/// [path] 是普通文件（跟随链接）则返回其 [FileStat]，否则 / stat 失败返回 null。
/// async：在 IO 线程池里等，网络盘冷目录的秒级 stat 不阻塞调用方 isolate。
Future<FileStat?> _statRegularFile(String path) async {
  try {
    final FileStat stat = await File(path).stat();
    return stat.type == FileSystemEntityType.file ? stat : null;
  } on FileSystemException {
    return null;
  }
}

/// 列出 [dir] 下的文件名（仅文件，不含子目录）；目录不存在/读取失败返回 null。
/// async（理由同 [_statRegularFile]）：listVideos 与清字幕路径共用，host 路径上不留同步版。
Future<List<String>?> _listDirFileNamesAsync(String dir) async {
  try {
    final List<String> names = <String>[];
    await for (final FileSystemEntity e in Directory(
      dir,
    ).list(followLinks: false)) {
      if (e is File) names.add(p.basename(e.path));
    }
    return names;
  } on FileSystemException {
    return null;
  }
}

/// 把清掉的字幕来源 [source] 记进清字幕结果：本机文本形态进 [cleared]（null = 本来就空）；
/// 本机解析不了的字幕文件只把 [key] 记进 [unresolvable]——它确实被清掉了，不能报成
/// 「本来就空」，也不把库内的逻辑路径文本当本机路径发出去。
void _recordClearedSource(
  String key,
  StoredSubtitleSource? source, {
  required Map<String, String?> cleared,
  required List<String> unresolvable,
}) {
  final String? local = localSubtitleSourceText(source);
  if (source != null && local == null) {
    unresolvable.add(key);
  } else {
    cleared[key] = local;
  }
}

/// [source] 是不是 [videoPath] **自己的** sidecar 字幕文件：与视频同目录、文件名是
/// `<视频 stem><字幕后缀>`。是则返回规范化路径，否则（别处的文件、`embedded:<n>`、
/// `off:`、网络路径、空）返回 null——清字幕时只有这一种文件可以动。
String? _ownSidecarPath(String videoPath, String? source) {
  if (source == null || source.trim().isEmpty) return null;
  if (isNetworkOnlyVideoPath(videoPath) || !p.isAbsolute(source)) return null;
  final String normalized = p.normalize(source);
  if (!p.equals(p.dirname(normalized), p.dirname(p.normalize(videoPath)))) {
    return null;
  }
  final List<String> match = listSidecarSubtitles(
    p.basenameWithoutExtension(videoPath),
    <String>[p.basename(normalized)],
  );
  return match.isEmpty ? null : normalized;
}

/// `<path>.fushi-bak`；已被占用（更早的备份）时 `<path>.<n>.fushi-bak`，
/// 绝不覆盖已有备份。
Future<String> _freeBackupPath(String path) async {
  String candidate = '$path$kDisplacedSidecarBackupSuffix';
  for (int n = 2; await File(candidate).exists(); n++) {
    candidate = '$path.$n$kDisplacedSidecarBackupSuffix';
  }
  return candidate;
}

/// 校验视频 id 不含路径穿越（`..` 段 / `\`；名字里连着的点不算）。id 允许 `/`（bookUid 形如
/// `video/xxx`），落盘前经 [_uploadedVideoDirName] 压平。
void _assertSafeVideoId(String id) {
  if (id.isEmpty || id.contains('\\') || hasParentSegment(id)) {
    throw ArgumentError.value(id, 'id', 'unsafe video id');
  }
}

/// 把视频 id 压成单层安全文件名段（`/` → `_`，其余非白名单字符 → `_`）。不同 id 会压成
/// 同名（日文标题只剩下划线个数），单独用不能当身份。
String _sanitizeVideoIdForPath(String id) =>
    id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

/// 上传视频的目录名：可读前缀（截到 60 字符）+ id 全串的哈希，不同 id 不共用目录。
String _uploadedVideoDirName(String id) {
  final String safe = _sanitizeVideoIdForPath(id);
  return '${safe.length > 60 ? safe.substring(0, 60) : safe}'
      '_${fnv1a32Hex(utf8.encode(id))}';
}

/// 旧版本的目录名（没有哈希，会撞名）：只用来认出已落盘的副本，不再新建。
String _legacyUploadedVideoDirName(String id) => _sanitizeVideoIdForPath(id);

/// 上传视频落盘文件名：优先保留上传方原始 basename 的扩展名（media_kit 依赖扩展名
/// 判容器）；basename 缺失/不安全时回退 `<safeUid>.mp4`。
String _uploadedVideoFileName(String? originalFileName, String id) {
  if (originalFileName != null && originalFileName.isNotEmpty) {
    final String base = p.basename(originalFileName);
    final String safe = base.replaceAll(RegExp(r'[/\\]'), '_');
    if (safe.isNotEmpty &&
        !hasParentSegment(safe) &&
        p.extension(safe).isNotEmpty) {
      return safe;
    }
  }
  return '${_sanitizeVideoIdForPath(id)}.mp4';
}

/// 把 [src] 搬进 [dest]（同卷 rename 最快；跨卷 rename 失败回退 copy + delete）。
Future<void> _moveFileInto(File src, File dest) async {
  try {
    await src.rename(dest.path);
  } on FileSystemException {
    await copyFileAtomically(src, dest);
    try {
      await src.delete();
    } catch (_) {
      // best-effort：源临时文件删除失败不影响落库（上层临时目录整体清理）。
    }
  }
}
