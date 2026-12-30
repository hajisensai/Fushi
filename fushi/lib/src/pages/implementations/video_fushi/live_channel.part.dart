part of '../video_fushi_page.dart';

/// 直播频道的重连判据：重连之后没连续播出这么多拍（每秒约一拍）又断，就是接不上了。
const int _kLiveReconnectMinTicks = 5;

/// 直播频道（IPTV 频道列表导入的频道，[isLiveIptvBook]）的播放域。
///
/// 与点播分集共用同一份选集数据 / 面板 / 换页路径（每集一本流媒体书，见
/// [_VideoFushiPageState._streamBookEpisodes]），但语义是「选台」不是「追剧」：
/// - 列表是**全部**频道、按分组切 chip，不只是打开它的那个合集；
/// - 上一台 / 下一台在当前分组里首尾相接，没有「最后一集」；
/// - 断流不是「播完」：重连一次，接不上停在失败态，绝不自动跳到下一台；
/// - 不续播、不记断点、不判看完，只记「最近看过」；
/// - 打不开的台记一笔（[IptvUnavailableChannels]），加载中 / 失败页上直接能换台。
extension _VideoLiveChannel on _VideoFushiPageState {
  IptvUnavailableChannels get _unavailableChannels =>
      IptvUnavailableChannels(ref.read(preferencesRepositoryProvider));

  /// 频道阵列 → 选集列表（[_VideoEpisode._loadStreamBookEpisodes] 的频道分支）。只有这
  /// 一个台、或它不在可见频道里时不建列表。
  Future<void> _loadChannelLineup() async {
    final FushiDatabase db = appModel.database;
    final MediaVisibility visibility = await MediaVisibility.load(db);
    final IptvChannelLineup lineup = await loadIptvChannelLineup(
      db,
      hidesVideo: visibility.hidesVideo,
      hidesCollection: visibility.hidesCollection,
    );
    if (!mounted) return;
    final IptvLineupPosition? at = lineup.positionOf(
      _activeBookUid,
      collectionId: widget.playlistCollectionId,
    );
    if (at == null) return;
    final Set<String> unavailable = _unavailableChannels.read();
    final Map<String, String> labels = <String, String>{};
    final List<_PlaylistEpisodeRef> refs = <_PlaylistEpisodeRef>[];
    int current = 0;
    for (int g = 0; g < lineup.groups.length; g++) {
      final IptvChannelLineupGroup group = lineup.groups[g];
      // 分栏键按字典序排，补零才保住分组顺序。
      final String key = 'iptv:${g.toString().padLeft(5, '0')}';
      labels[key] = group.collection?.name ?? t.video_iptv_group_other;
      for (int c = 0; c < group.channels.length; c++) {
        if (g == at.group && c == at.channel) current = refs.length;
        final VideoBookRow row = group.channels[c];
        refs.add(
          _PlaylistEpisodeRef(
            bookUid: row.bookUid,
            title: row.title,
            path: rootRegistry.localPathOrEmpty(row.videoPath),
            coverPath: rootRegistry.tryResolveNullable(row.coverPath),
            sectionKey: key,
            // 台号 = 分组里的位置：频道名里的数字（CCTV-5、1080p）不是集号。
            episodeNumber: c + 1,
            collectionId: group.collectionId,
            unavailable: unavailable.contains(row.bookUid),
          ),
        );
      }
    }
    if (refs.length < 2) return;
    _channelGroupLabels = labels;
    _streamBookSeriesTitle = labels[refs[current].sectionKey];
    _applyStreamBookEpisodes(refs, current);
  }

  /// 上一集 / 下一集（上一台 / 下一台）按钮的目标；null = 没有可换的。
  ///
  /// 点播在列表两端停住；频道在当前分组里首尾相接，分组里只有这一个台时在全部频道里走。
  int? _episodeStepTarget(int delta) {
    if (!_isPlaylist) return null;
    if (!_liveChannel) {
      final int target = _currentEpisode + delta;
      return target < 0 || target >= _episodes.length ? null : target;
    }
    final String? key = _episodes[_currentEpisode].sectionKey;
    int start = _currentEpisode;
    while (start > 0 && _episodes[start - 1].sectionKey == key) {
      start--;
    }
    int end = _currentEpisode + 1;
    while (end < _episodes.length && _episodes[end].sectionKey == key) {
      end++;
    }
    final int? inGroup = steppedIptvChannelIndex(
      length: end - start,
      current: _currentEpisode - start,
      delta: delta,
    );
    if (inGroup != null) return start + inGroup;
    return steppedIptvChannelIndex(
      length: _episodes.length,
      current: _currentEpisode,
      delta: delta,
    );
  }

  /// 换到上一集 / 下一集（上一台 / 下一台）；控制条按钮、频道快捷键与加载 / 失败页的按钮
  /// 共用。
  void _stepEpisode(int delta) {
    final int? target = _episodeStepTarget(delta);
    if (target == null) return;
    unawaited(
      _switchEpisode(
        target,
        intent: delta < 0
            ? EpisodeStartIntent.manualPrevious
            : EpisodeStartIntent.manualNext,
      ),
    );
  }

  String get _episodeListTitle =>
      _liveChannel ? t.video_iptv_channel_list : t.video_episode_list;

  String get _episodeListEmptyHint =>
      _liveChannel ? t.video_iptv_list_empty : t.video_episode_list_empty;

  /// 播放位置往前走了一拍（控制器每秒至多一次）：这个台真的在播。第一拍记「最近看过」
  /// 并摘掉失效记号；断流重连之后稳定播出一段才算接上（[_kLiveReconnectMinTicks]）。
  void _noteLiveChannelPlaying(int positionMs) {
    if (!_liveChannel || _sourceReviewActive || positionMs <= 0) return;
    final int? ticks = _liveReconnectTicks;
    if (ticks != null) {
      _liveReconnectTicks = ticks + 1 >= _kLiveReconnectMinTicks
          ? null
          : ticks + 1;
    }
    if (_livePlayRecorded) return;
    _livePlayRecorded = true;
    final String uid = _activeBookUid;
    persistInBackground(
      persist: () async {
        await VideoProgressStore.of(
          appModel.database,
        ).recordLivePlay(VideoProgressKey(uid));
        await _unavailableChannels.clear(uid);
      },
      onPersistError: (Object error, StackTrace stack) => ErrorLogService
          .instance
          .log('VideoFushiPage.recordLivePlay', error, stack),
    );
  }

  /// 这个台没打开：记成失效频道。本次已经播出来过的不算（那是断流，不是打不开）。
  void _markLiveChannelUnavailable() {
    if (!_liveChannel || _livePlayRecorded || _sourceReviewActive) return;
    final String uid = _activeBookUid;
    persistInBackground(
      persist: () => _unavailableChannels.mark(uid),
      onPersistError: (Object error, StackTrace stack) => ErrorLogService
          .instance
          .log('VideoFushiPage.markChannelUnavailable', error, stack),
    );
  }

  /// 播放器已经明说流打不开（404 / 拒连 / 解析不了）且媒体确实没打开：死台不必等满
  /// 网络宽限（四十多秒）才给失败页。只对直播频道这么做——选台时逐个试是常态；其它网络
  /// 流照旧等宽限。之后若真打开了照样自愈（[_failureHealsOnOpen]）。
  void _failFastIfLiveChannelRefused() {
    if (!_liveChannel) return;
    final VideoPlayerController? controller = _controller;
    final String? error = _lastPlaybackErrorMessage;
    if (controller == null || error == null) return;
    final String url = rootRegistry.localPathOrEmpty(_bookRow?.videoPath);
    if (!isMediaOpenRefusal(error, url)) return;
    _networkOpenDiagnoseTimer?.cancel();
    _networkOpenDiagnoseTimer = null;
    _failNetworkStreamNeverOpened(controller);
  }

  /// 直播报 EOF = 断流（服务器收掉连接 / 换段 / 停播）：重新取流一次；重连后没稳定播出就
  /// 又断，停在失败态让用户重试或换台。
  Future<void> _recoverLiveChannel(VideoEpisodeSession session) async {
    if (_liveReconnectTicks == null && session.remotePlayback != null) {
      _liveReconnectTicks = 0;
      if (await _reloadRemoteEpisode(session, positionMs: 0)) {
        _showOsd(t.video_iptv_channel_reconnected, icon: FushiIcons.swap);
      }
      return;
    }
    if (!mounted || !session.isCurrent) return;
    // 重连之后没稳定播出就又断：锁着的那一档续不上，重试时跳过它（[VideoQualityHealth]）。
    final VideoQualityRung? quality = session.state.loadedQuality;
    if (quality != null) session.state.qualityHealth.noteStuck(quality);
    _markLiveChannelUnavailable();
    _rebuild(() {
      _failed = true;
      _failureHealsOnOpen = false;
      _failReason = t.video_iptv_channel_interrupted;
      _failTorrentVideo = null;
    });
  }

  /// 加载中 / 失败页上的换台按钮：死台不用等超时，也不用退出播放页再选。
  List<Widget> _liveChannelStepButtons() {
    if (!_liveChannel || !_isPlaylist) return const <Widget>[];
    return <Widget>[
      FushiTextButton.icon(
        key: const ValueKey<String>('video-live-channel-previous'),
        onPressed: () => _stepEpisode(-1),
        icon: const FushiIcon(FushiIcons.skipPrevious),
        label: Text(t.video_iptv_channel_previous),
      ),
      FushiTextButton.icon(
        key: const ValueKey<String>('video-live-channel-next'),
        onPressed: () => _stepEpisode(1),
        icon: const FushiIcon(FushiIcons.skipNext),
        label: Text(t.video_iptv_channel_next),
      ),
    ];
  }
}
