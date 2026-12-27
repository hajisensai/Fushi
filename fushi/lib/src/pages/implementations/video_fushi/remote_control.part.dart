part of '../video_fushi_page.dart';

extension _VideoRemoteControl on _VideoFushiPageState {
  /// 手机的句子列表（与字幕面板同一套代表行）；只有轨 / 调轴变了才重建。
  List<VideoRemoteCue> _videoRemoteRows(VideoPlayerController controller) =>
      _videoRemoteCueCache.read(
        primary: controller.cues,
        secondary: controller.secondaryCues,
        primaryDelayMs: controller.delayMs,
        secondaryDelayMs: controller.effectiveSecondaryDelayMs,
        key: '$_currentSubtitleSource|$_currentSecondarySubtitleSource',
      );

  void _unregisterVideoRemote() {
    final VideoRemotePlaybackBinding? binding = _videoRemoteBinding;
    if (binding != null) appModel.syncHost.videoRemoteHost.unregister(binding);
    _videoRemoteBinding = null;
  }

  /// 遥控会话身份：作品 / 集 / 视频路径 / 制卡来源任一变了就是新会话。网页档的视频
  /// 路径恒空、站内换片不一定换书（站点入口还没落书时 bookUid 不动），身份另加站点
  /// 视频 key（[_webTrackSel.videoKey]）。
  String _videoRemoteIdentity(VideoPlayerController controller) =>
      '$_activeBookUid|$_currentEpisode|$_currentVideoPath|'
      '${controller.miningSource}|'
      '${_driver.remoteIdentitySuffix}';

  /// 本地 / 远端 / 网页档三种片源共用这一个绑定：按片源分流的只有字幕轨、在线字幕下载
  /// 与制卡（网页档没有本地媒体，字幕按「站点视频 → 轨」管，见 [_VideoWebSource]），其余
  /// 都走 controller 与页面原有入口。
  void _registerVideoRemote(VideoPlayerController controller) {
    final VideoRemotePlaybackBinding binding = VideoRemotePlaybackBinding(
      // 手机遥控查词与页内查词 / 光标 / 进后台 / 对话框同一份记账。
      playbackHolds: _playbackHolds,
      playbackHoldsSettled: () => _playbackHoldTarget.settled,
      identity: () => _videoRemoteIdentity(controller),
      title: () => _videoMiningDocumentTitle() ?? '',
      bookUid: () => _activeBookUid,
      sectionIndex: () => _favoriteSectionIndex ?? 0,
      cues: () => _videoRemoteRows(controller),
      state: () => <String, Object?>{
        'positionMs': controller.positionMs ?? 0,
        'durationMs': controller.durationMs ?? 0,
        'playing': controller.isPlaying,
        'speed': controller.speed,
        'controlRevision': controller.remoteControlRevision,
        'primaryTrack': _driver.remotePrimaryTrack(controller),
        'secondaryTrack': controller.secondaryCues.isNotEmpty
            ? 'secondary'
            : null,
        'primaryDelayMs': controller.delayMs,
        'secondaryDelayMs': controller.effectiveSecondaryDelayMs,
        // 音量 / 选集的显示值（手机音量条、选集按钮可用与否）。
        'volume': _volumeDisplay.value.round(),
        'episodeIndex': _currentEpisode,
        'episodeCount': _episodes.length,
        // 选词光标在哪（手机触控板据此切换手势）。
        'caret': _remoteCaretSurface,
        // 手机短 / 长步进键的秒数（`seekStep` 由本页按同一份配置执行）。
        'seekSeconds': _asbConfig.seekSeconds,
        'longSeekSeconds': _asbConfig.longSeekSeconds,
      },
      command: (String action, Map<String, dynamic> body) async {
        switch (action) {
          case 'play':
            await controller.play();
          case 'pause':
            await controller.pause();
          case 'seek':
          case 'seekCue':
            final int position = (body['positionMs'] as num).toInt();
            final int target = position.clamp(
              0,
              controller.durationMs ?? position,
            );
            _recordVideoJumpDeparture(target, source: JumpSource.remote);
            await controller.seekMs(target);
            if (action == 'seekCue') await controller.play();
          default:
            throw const VideoRemoteException(400, 'invalid_action');
        }
      },
      mine: _driver.mineRemoteCue,
      // 手机试听放的是电脑会写进卡片的那段（与 [_mineRemoteVideoCue] 同一个
      // [_remoteVideoMiningWindow]，含首尾留白与调轴），不是按 cue 边界放（BUG-3350）。
      previewAudio: (VideoRemoteCue anchor, int startMs, int endMs) async {
        final ({int clipStartMs, int clipEndMs}) window =
            _remoteVideoMiningWindow(controller, anchor, startMs, endMs);
        if (window.clipEndMs <= window.clipStartMs) return false;
        await controller.playRangeMs(window.clipStartMs, window.clipEndMs);
        return true;
      },
      stopAudio: controller.stopPlayRange,
      openFavorite: _openRemoteVideoFavorite,
      // 音量不经 controller 通知（见 [_volumeDisplay]），电脑上调音量也要推给手机。
      addListener: (VoidCallback listener) {
        controller.addListener(listener);
        _volumeDisplay.addListener(listener);
      },
      removeListener: (VoidCallback listener) {
        controller.removeListener(listener);
        _volumeDisplay.removeListener(listener);
      },
      favoritesChanged: _refreshFavoritedCueCache,
      libraryAnchor: _libraryAnchorAt,
      originSourceId: () => _favoriteOriginSourceId,
      originLocator: _favoriteOriginLocatorFor,
      favoriteSubtitleTracks: _remoteFavoriteSubtitleTracksFor,
      // 以下三组与桌面控制通道（[_playbackRemote]）/ 剧集列表同一批执行体。
      setVolume: (int volume) => _applyUserVideoVolume(volume.toDouble()),
      episodes: _remoteEpisodes,
      switchEpisode: _switchRemoteControlledEpisode,
      subtitleTracks: _driver.remoteSubtitleOptions,
      selectSubtitleTrack: _driver.selectRemoteSubtitleOption,
      // 在线搜字幕：与字幕工作台「本集」同一组默认值与检索请求，下载后走同一个
      // [_applyDownloadedSubtitles]（网页档登记成站点视频的一条轨）。
      searchSubtitles: _searchRemoteOnlineSubtitles,
      downloadSubtitle: (String id) =>
          _driver.downloadRemoteOnlineSubtitle(controller, id),
      // 手机触控板驱动的是本页的字幕选词光标（与键盘 / 手柄同一套），查词卡弹在
      // 电脑屏幕上。
      caret: (String step) => _runRemoteCaretStep(controller, step),
      // 手机选集的封面与本页剧集面板同一份图源。
      episodeCover: _remoteEpisodeCover,
      // 手机「关闭视频」：与点播换片同一条媒体切换队列、同一个退出流程（落进度）。
      close: _closeForRemote,
      // 手机短 / 长步进：与键盘 ←/→、Shift+←/→ 同一份 asbplayer 配置（主机是步长的
      // 唯一真相源），走 controller.seekRelative（同遥控 seekByMs）。
      seekStep: ({required bool forward, required bool long}) async {
        final int ms = long ? _asbLongSeekMs : _asbSeekMs;
        await controller.seekRelative(forward ? ms : -ms);
      },
    );
    // 先登记新的再撤旧的：先撤会让宿主回落到压在下面的播放器（浏览页等），手机闪一下。
    final VideoRemotePlaybackBinding? previous = _videoRemoteBinding;
    _videoRemoteBinding = binding;
    appModel.syncHost.videoRemoteHost.register(binding);
    if (previous != null) {
      appModel.syncHost.videoRemoteHost.unregister(previous);
    }
  }

  /// 手机选集列表：与剧集轨道同一份 [_episodes]（单视频为空）。
  List<VideoRemoteEpisode> _remoteEpisodes() => <VideoRemoteEpisode>[
    for (int i = 0; i < _episodes.length; i++)
      VideoRemoteEpisode(
        index: i,
        title: _episodes[i].displayTitle ?? _episodes[i].title,
        current: i == _currentEpisode,
        hasCover: _remoteEpisodeHasCover(_episodes[i]),
      ),
  ];

  /// 这一集有没有可给手机预览的封面（与剧集面板同一份图源）。
  bool _remoteEpisodeHasCover(_PlaylistEpisodeRef episode) =>
      (episode.coverPath?.isNotEmpty ?? false) ||
      ((episode.coverUrl?.isNotEmpty ?? false) && _episodeCoverFetcher != null);

  /// 手机选集的封面字节：本地集读 `coverPath`，远端集经剧集面板同一个取图器拉
  /// `coverUrl`。入库的远端集两样都有时先要服务器给这一集的图（`coverPath` 是整部作品
  /// 共用的海报），用户手动选的封面除外；都没有返回 null（电脑回 `cover_missing`，手机画占位）。远端取图
  /// 失败记诊断日志并回 `502 cover_unavailable`（与「没有封面」分开），手机同样画
  /// 占位、下次进入视野再问。
  Future<Uint8List?> _remoteEpisodeCover(int index) async {
    if (index < 0 || index >= _episodes.length) return null;
    final _PlaylistEpisodeRef episode = _episodes[index];
    Future<Uint8List?> localCover() async {
      final String? path = episode.coverPath;
      if (path == null || path.isEmpty) return null;
      final File file = File(path);
      return await file.exists() ? file.readAsBytes() : null;
    }

    final String? url = episode.coverUrl;
    final RemoteCoverFetcher? fetcher = _episodeCoverFetcher;
    if (url == null || url.isEmpty || fetcher == null) return localCover();
    final bool userChosen =
        _playlistCoverMeta?[episode.libraryUid]?.origin.isUserChosen ?? false;
    if (userChosen) {
      final Uint8List? chosen = await localCover();
      if (chosen != null) return chosen;
    }
    try {
      return await fetcher.fetchRemoteCover(url);
    } on Object catch (error) {
      final Uint8List? fallback = await localCover();
      if (fallback != null) return fallback;
      ErrorLogService.instance.logDiagnostic(
        'VideoFushiPage.remoteEpisodeCover',
        error,
      );
      throw const VideoRemoteException(502, 'cover_unavailable');
    }
  }

  /// 手机「关闭视频」：只关被遥控的这一页。别的媒体页压在它上面（当前登记的不是
  /// 本页）或本页退出被拦下（落进度失败、压着对话框）都回 `host_busy`，不硬拆。
  Future<void> _closeForRemote() =>
      ExternalMediaNavigation.instance.navigate(() async {
        if (!mounted || !ExternalMediaNavigation.instance.isActive(this)) {
          throw const VideoRemoteException(409, 'host_busy');
        }
        if (!await ExternalMediaNavigation.instance.closeActive()) {
          throw const VideoRemoteException(409, 'host_busy');
        }
      });

  /// 手机选集：与剧集列表点选同一入口（[_switchEpisode]，listSelect）。不等它
  /// 完成——本地换集是 pushReplacement 到新页，其 Future 要等新页退出才 settle，
  /// 等它会把遥控宿主的串行队列一直卡住；新集的会话经新页登记推给手机。
  Future<void> _switchRemoteControlledEpisode(int index) async {
    if (!mounted) throw const VideoRemoteException(409, 'no_video');
    unawaited(
      _switchEpisode(index, intent: EpisodeStartIntent.listSelect).catchError((
        Object error,
        StackTrace stack,
      ) {
        ErrorLogService.instance.log(
          'VideoFushiPage.remoteSwitchEpisode',
          error,
          stack,
        );
      }),
    );
  }

  /// 手机字幕轨列表：与桌面控制通道 `video subs` 同一份轨表（本机视频首次会枚举
  /// 内封轨，与打开设置面板「字幕」分类同一条枚举）。轨的 source 可能是本机文件
  /// 路径，只把它的摘要交给手机。
  Future<List<VideoRemoteSubtitleOption>> _remoteSubtitleOptions() async {
    final VideoRemoteSubtitleState state;
    try {
      state = await _playbackRemote.subtitleState();
    } on VideoRemoteFailure catch (failure) {
      throw _remoteSubtitleException(failure);
    }
    return <VideoRemoteSubtitleOption>[
      for (final VideoRemoteSubtitleTrack track in state.tracks)
        VideoRemoteSubtitleOption(
          id: videoRemoteSubtitleOptionId(track.source),
          label: track.label,
          kind: track.kind.name,
          selected: track.primary,
          selectable: track.selectable,
        ),
    ];
  }

  /// 手机选主字幕（null = 关闭）：与字幕面板主字幕行 / 「关闭」行同一入口。
  Future<void> _selectRemoteSubtitleOption(String? id) async {
    try {
      if (id == null) {
        await _playbackRemote.subtitleOff(secondary: false);
        return;
      }
      final VideoRemoteSubtitleState state = await _playbackRemote
          .subtitleState();
      final VideoRemoteSubtitleTrack? track = state.tracks.firstWhereOrNull(
        (VideoRemoteSubtitleTrack t) =>
            videoRemoteSubtitleOptionId(t.source) == id,
      );
      if (track == null) {
        throw const VideoRemoteException(404, 'subtitle_track_missing');
      }
      if (!track.selectable) {
        throw const VideoRemoteException(409, 'subtitle_track_unavailable');
      }
      if (track.primary) return;
      await _playbackRemote.selectSubtitle(track.source, secondary: false);
    } on VideoRemoteFailure catch (failure) {
      throw _remoteSubtitleException(failure);
    }
  }

  /// 选词光标所在的表面，按遥控协议的取值（`none` / `video` / `popup`）。
  String get _remoteCaretSurface => switch (_videoCaret.surface) {
    CaretSurface.video => 'video',
    CaretSurface.popup => 'popup',
    CaretSurface.none || CaretSurface.reader || CaretSurface.lyrics => 'none',
  };

  /// 手机触控板的一步（`videoRemoteCaretActions`）→ 字幕选词光标动作。与手柄
  /// 同一个执行体（[_enterSubtitleCaret] / [_runVideoCaretAction]）：主面上左右
  /// 按阅读顺序逐字挪、确认即查词（查词卡弹出后光标转进卡里），卡里确认按下
  /// 光标所在的按钮（＋ = 制卡），后退逐层关卡、最后退出光标并恢复它暂停的播放。
  /// 光标没开时只认 `enter`，其余步是空操作（手机据回报的 `none` 退回空闲手势）。
  Future<String> _runRemoteCaretStep(
    VideoPlayerController controller,
    String step,
  ) async {
    if (!mounted) throw const VideoRemoteException(409, 'no_video');
    if (step == 'enter') {
      // 等光标真正落到字上再回报；没有可选字幕时回 `none`。
      if (!_videoCaretActive) await _enterSubtitleCaret(controller);
      return _remoteCaretSurface;
    }
    if (!_videoCaretActive) return _remoteCaretSurface;
    await _runVideoCaretAction(switch (step) {
      'left' => CaretAction.stepBackward,
      'right' => CaretAction.stepForward,
      'up' => CaretAction.moveUp,
      'down' => CaretAction.moveDown,
      'activate' => CaretAction.activate,
      'longPress' => CaretAction.longPress,
      _ => CaretAction.dismissOrExit,
    });
    return _remoteCaretSurface;
  }

  /// 手机「在线搜索字幕」：默认值取本页的番名 / 身份种子 / 集号 / 季号（与
  /// [_openSubtitleWorkbench] 同源）。算不出番名时回空结果，手机自己填词再搜。
  Future<VideoRemoteOnlineSubtitleSearch> _searchRemoteOnlineSubtitles(
    String? query,
    int? episode,
  ) async {
    final String series = _jimakuQuery() ?? '';
    final VideoSubtitleTerms? terms = await _driver.subtitleRoute.searchTerms();
    final SubtitleSearchSeed seed = series.isEmpty
        ? const SubtitleSearchSeed()
        : await _buildJimakuSeed(terms?.series ?? series);
    if (!mounted) throw const VideoRemoteException(409, 'no_video');
    return _remoteOnlineSubtitles.search(
      RemoteOnlineSubtitleContext(
        seriesQuery: series,
        seed: seed,
        episode: _jimakuEpisodeNumber(),
        season: terms?.season,
        videoPath: _driver.onlineSubtitleVideoPath,
      ),
      query: query,
      episode: episode,
    );
  }

  /// 手机选中一条在线字幕：电脑下载落盘（本机视频按内嵌轨对齐），返回「应用」
  /// 一步，由遥控宿主核过会话后在命令队列里执行，与字幕工作台下载完成同一入口
  /// 登记并应用。
  ///
  /// 下载期间手机可能已经换集（新集可能就在本页换 controller，也可能
  /// pushReplacement 到新页、本页还没 dispose）：应用前核对本页仍登记着发起时
  /// 那份绑定、controller 与会话身份都没变，否则回 409 `session_changed`，
  /// 绝不把上一集的字幕套到新集 / 已释放的 controller 上。
  Future<VideoRemoteSubtitleApply> _downloadRemoteOnlineSubtitle(
    VideoPlayerController controller,
    String id,
  ) async {
    final VideoRemotePlaybackBinding? binding = _videoRemoteBinding;
    final String identity = _videoRemoteIdentity(controller);
    final String path = await _remoteOnlineSubtitles.download(
      id,
      videoPath: _driver.onlineSubtitleVideoPath,
    );
    return () async {
      if (!mounted) throw const VideoRemoteException(409, 'no_video');
      if (binding == null ||
          !identical(_videoRemoteBinding, binding) ||
          !identical(_controller, controller) ||
          _videoRemoteIdentity(controller) != identity) {
        throw const VideoRemoteException(409, 'session_changed');
      }
      await _applyDownloadedSubtitles(controller, <String>[path]);
    };
  }

  /// 遥控制卡 / 试听共用的音频与画面窗：字幕时基区间 `[startMs, endMs]`（[anchor] 所在
  /// 那条字幕流）按本页规则加首尾留白，再按 [anchor] 的调轴换到播放器轴。试听与写卡
  /// 只算这一处（BUG-2196 ②）。
  ({int clipStartMs, int clipEndMs}) _remoteVideoMiningWindow(
    VideoPlayerController controller,
    VideoRemoteCue anchor,
    int startMs,
    int endMs,
  ) {
    final ({int startMs, int endMs}) padded = videoRemotePaddedMiningRange(
      startMs: startMs,
      endMs: endMs,
      cues: anchor.track == 'secondary'
          ? controller.secondaryCues
          : controller.cues,
      headPadMs: appModel.prefsRepo.miningAudioHeadPadMs,
      tailPadMs: appModel.prefsRepo.miningAudioTailPadMs,
    );
    return (
      clipStartMs: miningClipTimeMs(padded.startMs, anchor.delayMs),
      clipEndMs: miningClipTimeMs(padded.endMs, anchor.delayMs),
    );
  }

  /// 遥控制卡：手机经 `lookupContext` 调好的上下文由宿主冻结成 [selection]
  /// （与本页 [_resolveVideoMiningRange] 同一套草稿合成），这里只按本页规则加
  /// 首尾留白、换到播放器轴再出卡。
  Future<Map<String, Object?>> _mineRemoteVideoCue(
    VideoRemoteCue cue,
    Map<String, dynamic> request,
    VideoRemoteMineSelection selection,
  ) async {
    final VideoPlayerController? controller = _controller;
    if (controller == null || !mounted) {
      throw const VideoRemoteException(409, 'no_video');
    }
    if (controller.isBlurayNavigationSession &&
        (!controller.discMiningAvailable || _discLearningBlocked)) {
      throw const VideoRemoteException(409, 'video_extraction_unavailable');
    }
    // 手机经 rawFields 原样带来的「高级制卡」覆盖项（遥控页只给句子分区，通常为空；
    // 卡组由落卡层按同一个键读）。与本机制卡同在首个 await 之前读。
    final VideoRemoteMineRequest parsed = parseVideoRemoteMineRequest(request);
    final Map<String, String> fields = parsed.fields;
    final MiningRequestOverrides? overrides = parsed.overrides;
    final ({int clipStartMs, int clipEndMs}) window = _remoteVideoMiningWindow(
      controller,
      cue,
      selection.startMs,
      selection.endMs,
    );
    final VideoMiningRange range = applyVideoMiningOverrides((
      clipStartMs: window.clipStartMs,
      clipEndMs: window.clipEndMs,
      // 与本页制卡同：封面锚在合并区间**未 pad** 的起点。
      stillFrameAtMs: miningClipTimeMs(selection.startMs, cue.delayMs),
      sentence: '',
      cueSentence: null,
      // 主 / 副字幕原文取手机冻结的合并区间（未 pad，换到播放器轴），与本机制卡同一取法。
      subtitleTracks: controller.subtitleTrackTextsInWindow(
        windowStartMs: miningClipTimeMs(selection.startMs, cue.delayMs),
        windowEndMs: miningClipTimeMs(selection.endMs, cue.delayMs),
      ),
    ), overrides);
    final String sentence = videoRemoteMineSentence(selection, parsed.sentence);
    // 回跳锚点按句子所属那一行的时间轴记（原盘「全部播放」= 那一集，BUG-5356）。
    final ({String bookUid, int ms}) historyAnchor = _libraryAnchorAt(
      cue.startMs,
    );
    // 制卡历史的页面状态（标题 / 集号）与制卡时刻在冻结前同步取下；统计日要读库里的
    // 历法偏好（async），放到 [_mineVideoCard] 冻结之后按这一刻解析。
    final String historyTitle = _title ?? _activeBookUid;
    final int? historySectionIndex = _favoriteSectionIndex;
    final DateTime minedAt = DateTime.now();
    final FushiDatabase historyDb = appModel.database;
    // 已在 [parseVideoRemoteMineRequest] 里清洗（只留词典资源根内的路径）。
    final String dictionaryMedia = fields['dictionaryMedia'] ?? '';
    String? error;
    // 宿主校验完查词上下文后同步调到这里：从那一刻到 [_mineVideoCard] 冻结播放器输入
    // 之间不得有任何 await，否则这段时间里换集（手机 openFavorite / 电脑本地换集）
    // 会让卡片用旧集字幕的时间去裁新集的音频和画面。
    final MinePopupResult result = await _mineVideoCard(
      fields: fields,
      clipStartMs: range.clipStartMs,
      clipEndMs: range.clipEndMs,
      stillFrameAtMs: range.stillFrameAtMs,
      sentence: sentence,
      cueSentence: selection.cueSentence,
      subtitleTracks: range.subtitleTracks,
      overrides: overrides,
      silent: true,
      forceForeground: true,
      forceSubtitleStart: true,
      localOnly: true,
      onFailure: (String code) => error = code,
      // 手机弹框里的词典是本机这几部（手机端查的就是本机词典）：外字等词典媒体落进
      // 本机 Anki 媒体缓存，与本机弹框制卡同一步骤（手机那边没有这些字节）。
      writeFieldsMedia: () => writeDictionaryMediaCache(dictionaryMedia),
    );
    if (result.ankiConnect) {
      final VideoMiningHistorySnapshot history =
          VideoMiningHistorySnapshot.capture(
            fields: fields,
            sentence: sentence,
            documentTitle: historyTitle,
            bookKey: historyAnchor.bookUid,
            sectionIndex: historySectionIndex,
            cueStartMs: historyAnchor.ms,
            cueEndMs: historyAnchor.ms + (cue.endMs - cue.startMs),
            dateKey: await historyDb.resolveActiveStatDateKey(minedAt),
          );
      await _recordMinedSentenceForVideo(history, result.note, db: historyDb);
    }
    return <String, Object?>{
      ...result.toJson(),
      'success': result.ankiConnect,
      if (error != null) 'error': error,
    };
  }

  /// 远端流在本页开收藏所在的那一集（[_VideoPlaybackDriver.openFavoriteEpisodeInPage]），
  /// 起播后再按收藏跳到锚点。
  Future<void> _openRemoteFavoriteEpisode(
    RemoteVideoPlaybackBackend remote,
    FavoriteSentence favorite,
  ) async {
    final int episode = favorite.sectionIndex ?? 0;
    if (episode < 0 || episode >= _episodes.length) {
      // 收藏落在本视频已经没有的那一集上（剧集列表变短了）。
      throw favoriteSourceUnavailableException(
        FavoriteVideoOriginFailure.episodeMissing,
      );
    }
    await _controller?.pause();
    if (!mounted) throw const VideoRemoteException(409, 'no_video');
    await _openRemoteEpisode(
      remote,
      episode,
      startIntent: EpisodeStartIntent.explicitCue,
      exit: _remoteEpisodeExit(remote),
      initialPositionMsOverride: favorite.normCharOffset,
    );
    if (_controller == null || _failed) {
      throw favoriteSourceUnavailableException(
        FavoriteVideoOriginFailure.playbackFailed,
      );
    }
    await _openRemoteVideoFavorite(favorite);
  }

  Future<void> _openRemoteVideoFavorite(FavoriteSentence favorite) async {
    final String? uid = favorite.bookKey;
    if (uid == null || uid.isEmpty) {
      throw favoriteSourceUnavailableException(
        FavoriteVideoOriginFailure.noLink,
      );
    }
    // 收藏落在本条目的另一集上：远端单条目多集在本页开那一集再跳
    // （[_openRemoteFavoriteEpisode]）。
    if (uid == _activeBookUid &&
        (favorite.sectionIndex ?? 0) != (_favoriteSectionIndex ?? 0) &&
        await _driver.openFavoriteEpisodeInPage(favorite)) {
      return;
    }
    // 原盘「全部播放」：收藏落在这条播放列表的某一集上（锚点是那一集的时间轴），平移
    // 回播放器时间轴后页内跳过去，不另开那一集（BUG-5356）。
    final int? favoriteOffset = favorite.normCharOffset;
    final int? discTitleMs = _discMenuEpisodes == null || favoriteOffset == null
        ? null
        : _playerMsOfAnchor(uid, favoriteOffset);
    if (discTitleMs != null ||
        (uid == _activeBookUid &&
            (favorite.sectionIndex ?? 0) == (_favoriteSectionIndex ?? 0))) {
      final VideoPlayerController? controller = _controller;
      if (controller == null) {
        throw const VideoRemoteException(409, 'no_video');
      }
      final VideoRemoteCue cue = matchVideoRemoteFavoriteCue(
        _videoRemoteRows(controller),
        favorite,
        playerStartMs: discTitleMs,
      );
      final int favoriteMs = miningClipTimeMs(cue.startMs, cue.delayMs);
      _recordVideoJumpDeparture(favoriteMs, source: JumpSource.favorite);
      await controller.seekMs(favoriteMs);
      await controller.play();
      return;
    }
    final VideoBookRow? row = await widget.repo.getByBookUid(uid);
    final Widget Function(bool initialFullscreen) buildPage;
    // 换上的新页接管的现建客户端（媒体服务器 / 在线源条目有）：推页之前任一步放弃都要
    // 关掉。
    RemoteVideoClient? handedOverClient;
    if (row != null) {
      if (await isLocalVideoResourceMissing(
        rootRegistry.tryResolveNullable(row.videoPath),
      )) {
        throw favoriteSourceUnavailableException(
          FavoriteVideoOriginFailure.localFileMissing,
        );
      }
      final Map<String, int> collections = await appModel.database
          .getPrimaryCollectionIdByEntry();
      buildPage = (bool initialFullscreen) => VideoFushiPage.neutralized(
        bookUid: uid,
        repo: widget.repo,
        playlistCollectionId: collections[MediaKind.video.compositeKey(uid)],
        initialRemoteFavorite: favorite,
        initialEpisodeIndex: favorite.sectionIndex,
        initialSubtitleListVisible: false,
        initialFullscreen: initialFullscreen,
      );
    } else {
      // 没有本机库行：在远端条目上收藏的，按收藏时记下的来源回去。
      final RemoteFavoriteVideoPage page = await resolveRemoteFavoriteVideoPage(
        appModel: appModel,
        ref: ref,
        repo: widget.repo,
        favorite: favorite,
      );
      handedOverClient = page.ownedClient;
      buildPage = page.build;
    }
    if (!context.mounted || !_episodeRouteIsCurrent) {
      if (handedOverClient != null) {
        closeOwnedRemoteVideoClient(handedOverClient);
      }
      throw const VideoRemoteException(409, 'no_video');
    }
    await _controller?.pause();
    if (!context.mounted || !_episodeRouteIsCurrent) {
      if (handedOverClient != null) {
        closeOwnedRemoteVideoClient(handedOverClient);
      }
      throw const VideoRemoteException(409, 'no_video');
    }
    final PageRoute<void>? oldFullscreenRoute = _videoFullscreenRoute;
    final NavigatorState navigator = Navigator.of(context);
    final NavigatorState rootNavigator = Navigator.of(
      context,
      rootNavigator: true,
    );
    final Route<Object?>? currentRoute = ModalRoute.of(context);
    final EpisodeSwitchPlan plan = resolveEpisodeSwitchPlan(
      fullscreenRouteActive: oldFullscreenRoute?.isActive ?? false,
      ownsHandedOverNativeFullscreen: _ownsHandedOverNativeFullscreen,
      hasCurrentRoute: currentRoute != null,
    );
    final Route<void> route = adaptivePageRoute<void>(
      context: context,
      builder: (_) => buildPage(plan.handOverNativeFullscreen),
    );
    _unregisterVideoRemote();
    if (plan.mode == EpisodeSwitchMode.replace) {
      unawaited(navigator.pushReplacement<void, void>(route));
      return;
    }
    _ownsHandedOverNativeFullscreen = false;
    _initialFullscreen.settle();
    unawaited(navigator.push<void>(route));
    if (oldFullscreenRoute != null && oldFullscreenRoute.isActive) {
      rootNavigator.removeRoute<void>(oldFullscreenRoute);
    }
    navigator.removeRoute<Object?>(currentRoute!);
  }
}

/// 桌面控制通道的字幕失败 → 遥控协议错误码（手机按码本地化）。
VideoRemoteException _remoteSubtitleException(VideoRemoteFailure failure) =>
    switch (failure.code) {
      'no_video' => const VideoRemoteException(409, 'no_video'),
      'busy' => const VideoRemoteException(409, 'subtitle_busy'),
      'not_found' => const VideoRemoteException(404, 'subtitle_track_missing'),
      _ => const VideoRemoteException(409, 'subtitle_track_unavailable'),
    };

/// 手机跳收藏打不开来源：错误码不变（旧版手机只认它），[failure] 作 `reason` 细分。
VideoRemoteException favoriteSourceUnavailableException(
  FavoriteVideoOriginFailure failure,
) => VideoRemoteException(
  404,
  videoRemoteFavoriteSourceUnavailable,
  reason: failure.wireReason,
);

/// [resolveRemoteFavoriteVideoPage] 的产物：[build] 按「是否接管原生全屏」建远端播放页；
/// [ownedClient] 非 null = 页面将接管的现建客户端，推页之前放弃要
/// `closeOwnedRemoteVideoClient`。
typedef RemoteFavoriteVideoPage = ({
  Widget Function(bool initialFullscreen) build,
  RemoteVideoClient? ownedClient,
});

/// 手机跳收藏、收藏的视频**没有本机库行**（在远端条目上收藏的：媒体服务器直接串流 /
/// 互联对端 / 云盘 / 在线源，bookKey = 该来源内的条目 id）：按收藏时记下的来源回去
/// （与收藏夹同一个解析口 [resolveFavoriteVideoOrigin]），建好起播后对到那一句的远端
/// 播放页。原生播放页与网页播放页的遥控共用。
///
/// 回不去抛 [favoriteSourceUnavailableException]：原因随 `favorite_source_unavailable`
/// 的 `reason` 报给手机，旧版手机只认错误码本身，照旧显示笼统文案。
Future<RemoteFavoriteVideoPage> resolveRemoteFavoriteVideoPage({
  required AppModel appModel,
  required WidgetRef ref,
  required VideoBookRepository repo,
  required FavoriteSentence favorite,
}) async {
  final FavoriteVideoOriginResult result = await resolveFavoriteVideoOrigin(
    itemId: favorite.bookKey ?? '',
    originSourceId: favorite.originSourceId,
    originLocator: favorite.originLocator,
    expectedTitle: favorite.bookTitle,
    sources: appModel.onlineSourcesHost.favoriteVideoOriginSources(
      cache: ref.read(remoteLibraryCacheProvider),
    ),
  );
  final FavoriteVideoOriginLaunch? launch = result.launch;
  if (launch == null) throw favoriteSourceUnavailableException(result.failure!);
  return (
    build: (bool initialFullscreen) => VideoFushiPage.neutralizedRemote(
      info: launch.info,
      repo: repo,
      client: launch.client,
      ownsRemoteClient: launch.ownsClient,
      initialRemoteFavorite: favorite,
      initialFullscreen: initialFullscreen,
    ),
    ownedClient: launch.ownsClient ? launch.client : null,
  );
}
