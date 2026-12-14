// TODO-1158：HLS 画质（多码率 variant）选择域方法，part-of 抽出、共享私有作用域。
part of '../video_fushi_page.dart';

/// HLS 画质选择域（TODO-1158）：当前视频若是 HLS **master** playlist（m3u8 直链，含
/// 多档码率 variant），给播放器一个「画质」入口，列出各档（1080p/720p/… 按
/// RESOLUTION+BANDWIDTH 标注）并切换。
///
/// 切换机制走 **换 variant URL 重载**（`player.open` 换流，保持当前播放位置 + 现有字幕
/// cue）：master 的 ABR 靠 libmpv 自适应挑档，用户想锁某一档时直接播那档的子 playlist
/// URL。不依赖 libmpv 是否把 HLS variant 暴露成可切换 video track（各后端不一致），也不
/// 依赖 YouTube itag（那条画质路阻塞在 TODO-1159）——只覆盖标准 HLS master m3u8 直链。
///
/// 探测（[_detectHlsVariantsForLoad]）在常规载入后异步 fetch master 内容判定；仅网络
/// `.m3u8`/`.m3u` 直链才 fetch（避开 YouTube/googlevideo 单次 token URL），best-effort：
/// 失败/超时/非 master 都降级为「无画质菜单」，绝不影响播放；失败只落 error_log，不提示。
extension _VideoQuality on _VideoFushiPageState {
  /// 载入后探测当前流是否为 HLS master（多档画质），填充画质菜单状态。
  ///
  /// 先复位画质态（新片默认无菜单），再仅对网络 `.m3u8`/`.m3u` 直链 fetch 内容：是
  /// master 就解析 variant（高到低排序）填入；否则保持空态。用 [VideoEpisodeTaskKind.hlsDetect] 去重，
  /// 探测期间换片则丢弃迟到结果。
  Future<void> _detectHlsVariantsForLoad(String? mediaUri) async {
    final VideoEpisodeTask seq = _episodeSlot.beginTask(
      VideoEpisodeTaskKind.hlsDetect,
    );
    final VideoEpisodeState episode = seq.session.state;
    if (mounted) {
      _rebuild(() {
        episode.hlsMasterUri = null;
        episode.hlsVariants = const <HlsVariant>[];
        episode.selectedHlsVariantIndex = -1;
      });
    }
    if (mediaUri == null || !_looksLikeM3u8Url(mediaUri)) return;
    final Uri? uri = Uri.tryParse(mediaUri);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) return;
    final List<HlsVariant> variants;
    try {
      // 走应用代理出口（BUG-4805）：与播放内核同一条出站路径。
      variants = await fetchHlsMasterVariants(
        uri,
        headers: _streamHttpHeaderFields,
      );
    } on Object catch (error) {
      // best-effort：网络失败 / 超时 / 非 200 → 无画质菜单，不影响播放、不提示用户；
      // 但要留痕，否则「画质菜单没出来」无从排查。只记 host 与异常类型——URL 的
      // query 里常带播放 token，异常正文（ClientException）会把整条 URL 带出来。
      ErrorLogService.instance.log(
        'VideoFushi.hlsQualityProbe',
        'HLS quality probe failed for ${uri.host}: '
            '${error is HlsMasterProbeStatusException ? error : error.runtimeType}',
      );
      return;
    }
    if (variants.isEmpty) return;
    if (!seq.isCurrent || !mounted) return; // 探测期间换片：丢弃。
    _rebuild(() {
      episode.hlsMasterUri = mediaUri;
      episode.hlsVariants = variants;
      episode.selectedHlsVariantIndex = -1; // 默认自动（master ABR）。
    });
  }

  /// URI 路径是否以 `.m3u8` / `.m3u` 结尾（忽略 query）。只对这类直链探测 HLS，避开
  /// YouTube/googlevideo 等非 m3u8 的单次 token 流（那条画质路走 TODO-1159）。
  bool _looksLikeM3u8Url(String uri) {
    final Uri? parsed = Uri.tryParse(uri);
    if (parsed == null) return false;
    final String path = parsed.path.toLowerCase();
    return path.endsWith('.m3u8') || path.endsWith('.m3u');
  }

  /// 当前是否为 YouTube 流（据 [UrlStreamVideoClient.youtubeCaptionsUrl] 存的 watch URL）。
  /// 非空即可懒解析画质档。
  String? get _currentYoutubeWatchUrl {
    final String? captions = _backend
        .capability<UrlStreamVideoClient>()
        ?.youtubeCaptionsUrl;
    return captions != null && isYoutubeUrl(captions) ? captions : null;
  }

  bool get _isYoutubeStream => _currentYoutubeWatchUrl != null;

  /// 服务端转码画质档能力：媒体服务器（Jellyfin / Emby 按 DeviceProfile + 码率上限
  /// 决定直播放还是转码）与互联 host（按档切段转码成 HLS）共用这一条。不支持的来源
  /// 为 null。
  RemoteVideoQualityLimit? get _mediaServerQuality {
    final RemoteVideoQualityLimit? client = _backend
        .capability<RemoteVideoQualityLimit>();
    if (client == null) return null;
    // 实现了接口不等于此刻有档可选：互联 client 恒实现它，但对端跑不了 ffmpeg
    // （移动端 host）或用户关了转码开关时档位表是空的。空表还显菜单，用户点进去
    // 只会看到一屏空白。
    return client.qualityPresets.isEmpty ? null : client;
  }

  /// 视频源扩展的「线路」能力：同一集多条候选（hoster × 画质），起播由 client 按
  /// 扩展的 `preferred` / 排序默认选，用户在画质菜单里换。非扩展来源为 null。
  RemoteVideoStreamVariants? get _streamVariantsClient {
    return _backend.capability<RemoteVideoStreamVariants>();
  }

  /// 当前集的线路候选；只有一条时没有可换的，菜单不显。
  List<RemoteVideoStreamVariant> get _streamVariants {
    final List<RemoteVideoStreamVariant> variants =
        _streamVariantsClient?.streamVariants ??
        const <RemoteVideoStreamVariant>[];
    return variants.length > 1 ? variants : const <RemoteVideoStreamVariant>[];
  }

  /// 画质入口是否可见：HLS master（多档码率）、YouTube 流（懒解析多档）、媒体服务器
  /// （服务器侧转码档）或视频源扩展的多条线路。
  bool get _hasQualityMenu =>
      _episode.hlsVariants.isNotEmpty ||
      _isYoutubeStream ||
      _mediaServerQuality != null ||
      _streamVariants.isNotEmpty;

  /// 画质档数量（媒体服务器 > 扩展线路 > YouTube > HLS）。控件槽据此判是否显数字/入口。
  int get _qualityOptionCount {
    final RemoteVideoQualityLimit? server = _mediaServerQuality;
    if (server != null) return server.qualityPresets.length;
    if (_streamVariants.isNotEmpty) return _streamVariants.length;
    return _episode.youtubeVariants.isNotEmpty
        ? _episode.youtubeVariants.length
        : _episode.hlsVariants.length;
  }

  /// 当前画质档标签（控件槽副标题）：媒体服务器 > 扩展线路 > YouTube > HLS；YouTube
  /// 尚未解析显「自动」占位。
  String? get _qualityCurrentLabel {
    final RemoteVideoQualityLimit? server = _mediaServerQuality;
    if (server != null) {
      return _mediaServerQualityLabel(server, server.qualityPresetIndex);
    }
    final List<RemoteVideoStreamVariant> variants = _streamVariants;
    if (variants.isNotEmpty) {
      final int index = _streamVariantsClient!.streamVariantIndex;
      return index < 0 || index >= variants.length
          ? null
          : variants[index].label;
    }
    if (_episode.youtubeVariants.isNotEmpty) {
      return (_episode.selectedYoutubeVariantIndex < 0 ||
              _episode.selectedYoutubeVariantIndex >=
                  _episode.youtubeVariants.length)
          ? t.video_quality_auto
          : _episode
                .youtubeVariants[_episode.selectedYoutubeVariantIndex]
                .label;
    }
    if (_episode.hlsVariants.isNotEmpty) {
      return (_episode.selectedHlsVariantIndex < 0 ||
              _episode.selectedHlsVariantIndex >= _episode.hlsVariants.length)
          ? t.video_quality_auto
          : _episode.hlsVariants[_episode.selectedHlsVariantIndex].qualityLabel;
    }
    return _isYoutubeStream ? t.video_quality_auto : null;
  }

  /// 画质菜单的各档（控制通道 `config run video.player.quality_entry`）：与
  /// [_buildQualitySidePanelBody] 同一份数据、同一顺序、同一选中判据。YouTube 流还没
  /// 解析过档位时先懒解析（同点开侧栏）。
  Future<VideoQualityMenu> _qualityMenu() async {
    if (_isYoutubeStream &&
        !_episode.youtubeVariantsResolved &&
        !_episode.youtubeVariantsLoading) {
      await _ensureYoutubeVariantsLoaded();
    }
    final List<VideoQualityChoice> out = <VideoQualityChoice>[];
    void streamChoices(List<RemoteVideoStreamVariant> variants) {
      final int current = _streamVariantsClient?.streamVariantIndex ?? -1;
      for (int i = 0; i < variants.length; i++) {
        out.add(
          VideoQualityChoice(
            id: 'stream:$i',
            label: variants[i].label,
            selected: current == i,
          ),
        );
      }
    }

    void hlsChoices(List<HlsVariant> variants) {
      final int current = _episode.selectedHlsVariantIndex;
      out.add(
        VideoQualityChoice(
          id: 'hls:auto',
          label: t.video_quality_auto,
          selected: current == -1,
        ),
      );
      for (int i = 0; i < variants.length; i++) {
        out.add(
          VideoQualityChoice(
            id: 'hls:$i',
            label: variants[i].qualityLabel,
            selected: current == i,
          ),
        );
      }
    }

    final RemoteVideoQualityLimit? server = _mediaServerQuality;
    if (server != null) {
      streamChoices(_streamVariants);
      out.add(
        VideoQualityChoice(
          id: 'server:auto',
          label: t.video_quality_auto,
          selected: server.qualityPresetIndex == kRemoteVideoQualityAuto,
        ),
      );
      if (server.offersOriginalQuality) {
        out.add(
          VideoQualityChoice(
            id: 'server:original',
            label: t.video_quality_original,
            selected: server.qualityPresetIndex == kRemoteVideoQualityOriginal,
          ),
        );
      }
      final List<MediaServerQualityPreset> presets = server.qualityPresets;
      for (int i = 0; i < presets.length; i++) {
        out.add(
          VideoQualityChoice(
            id: 'server:$i',
            label: presets[i].label,
            selected: server.qualityPresetIndex == i,
          ),
        );
      }
      return VideoQualityMenu(choices: out);
    }
    final List<RemoteVideoStreamVariant> streamVariants = _streamVariants;
    if (streamVariants.isNotEmpty) {
      streamChoices(streamVariants);
      if (_episode.hlsVariants.isNotEmpty) hlsChoices(_episode.hlsVariants);
      return VideoQualityMenu(choices: out);
    }
    if (_isYoutubeStream) {
      final bool refused = _separatedAudio.separatedAudioRefused;
      final int count = _episode.youtubeVariants.length;
      if (count > 0) {
        final int current = _episode.selectedYoutubeVariantIndex;
        out.add(
          VideoQualityChoice(
            id: 'youtube:auto',
            label: t.video_quality_auto,
            selected: current == -1,
            enabled: !refused,
          ),
        );
        for (int i = 0; i < count; i++) {
          out.add(
            VideoQualityChoice(
              id: 'youtube:$i',
              label: _episode.youtubeVariants[i].label,
              selected: current == i,
              enabled: !refused,
            ),
          );
        }
      }
      return VideoQualityMenu(
        choices: out,
        loading: _episode.youtubeVariantsLoading,
      );
    }
    if (_episode.hlsVariants.isNotEmpty) hlsChoices(_episode.hlsVariants);
    return VideoQualityMenu(choices: out);
  }

  /// 切到画质菜单里的 [id] 那一档（控制通道）：分派到侧栏点选同一组切档函数。
  Future<void> _selectQualityChoice(String id) async {
    final List<VideoQualityChoice> choices = (await _qualityMenu()).choices;
    final VideoQualityChoice? choice = choices
        .where((VideoQualityChoice c) => c.id == id)
        .firstOrNull;
    if (choice == null) {
      throw ArgumentError(
        '当前画质菜单里没有「$id」；可选：'
        '${choices.map((VideoQualityChoice c) => c.id).join(' / ')}',
      );
    }
    if (!choice.enabled) {
      throw StateError(t.video_quality_separated_audio_refused);
    }
    final int sep = id.indexOf(':');
    final String group = id.substring(0, sep);
    final String rest = id.substring(sep + 1);
    final int index = switch (rest) {
      'auto' => -1,
      'original' => kRemoteVideoQualityOriginal,
      _ => int.parse(rest),
    };
    switch (group) {
      case 'server':
        await _switchMediaServerQuality(index);
      case 'stream':
        await _switchStreamVariant(index);
      case 'youtube':
        await _switchYoutubeVariant(index);
      case 'hls':
        await _switchHlsVariant(index);
    }
  }

  /// 打开画质侧栏（右键菜单 / 设置面板共用入口）。YouTube 流的各档优先用起播时同一份
  /// manifest 算好的（挂在客户端上）；没有才首次点开时**懒解析**（一次 getManifest；
  /// 侧栏解析中显 spinner），不为画质菜单额外预解析拖慢起播。
  void _showQualityMenu({VideoControlSlot? sourceSlot}) {
    if (_isYoutubeStream &&
        !_episode.youtubeVariantsResolved &&
        !_episode.youtubeVariantsLoading) {
      unawaited(_ensureYoutubeVariantsLoaded());
    }
    _showVideoSidePanel(_VideoSidePanelKind.quality, sourceSlot: sourceSlot);
  }

  /// 懒解析当前 YouTube 视频的各档 video-only 流（用户点开画质菜单时调）。填
  /// [_episode.youtubeVariants] / [_episode.youtubeVariantsAudioUrl] / [_episode.youtubeVariantsDefaultIndex]。
  /// best-effort：失败 / 无分离流（仅 muxed）弹一次 OSD，画质侧栏留占位（不影响播放）。
  ///
  /// getManifest 有数秒网络往返：解析期间用户可能换集（playlist），换集会复位画质态并
  /// bump [_episodeSlot]。故 await 后除 `mounted` 外**必须重校验 seq**——否则 A 集迟到
  /// 的解析结果会覆盖 B 集状态，B 的画质菜单显 A 的档、切档播 A 的流（换集状态泄漏）。
  Future<void> _ensureYoutubeVariantsLoaded() async {
    final VideoEpisodeSession seq = _episodeSlot.current;
    final UrlStreamVideoClient? client = _backend
        .capability<UrlStreamVideoClient>();
    if (client == null || _currentYoutubeWatchUrl == null) {
      return;
    }
    if (seq.state.youtubeVariantsResolved || seq.state.youtubeVariantsLoading) {
      return;
    }
    _rebuild(() => seq.state.youtubeVariantsLoading = true);
    try {
      // 起播那次 getManifest 已算好的各档挂在客户端上：直接用，不再重取 manifest
      // （gap-remote-10）；没有（持久缓存命中起播的）才现取一次。
      final YoutubeVariantSet set = await client.youtubeQualityVariants(
        playbackTargetHeight: appModel.youtubeQualityTargetHeightOrNull,
      );
      // 换集：丢弃迟到结果（新集已复位状态、bump seq），绝不覆盖新集画质态。
      if (!mounted || !seq.isCurrent) return;
      _rebuild(() {
        seq.state.youtubeVariants = set.variants;
        seq.state.youtubeVariantsAudioUrl = set.audioStreamUrl;
        seq.state.youtubeVariantsDefaultIndex = set.defaultIndex;
        seq.state.selectedYoutubeVariantIndex = -1; // 默认自动。
        seq.state.youtubeVariantsLoading = false;
        seq.state.youtubeVariantsResolved = true; // 已解析（含空档）——不再重复 getManifest。
      });
      if (set.variants.isEmpty) {
        _showOsd(t.video_quality_load_failed, severity: ToastSeverity.error);
      }
    } on Exception catch (_) {
      if (!mounted || !seq.isCurrent) return;
      _rebuild(() => seq.state.youtubeVariantsLoading = false);
      _showOsd(t.video_quality_load_failed, severity: ToastSeverity.error);
    }
  }

  /// 切到第 [index] 档 YouTube 画质（-1=自动=解析器默认最佳）：换 video-only URL + 同
  /// audio-only 音轨重载，保持当前播放位置与现有字幕 cue。同档早退；重载后弹 OSD。
  ///
  /// 本集分离音轨已被拒（[SeparatedAudioLoadGuard.separatedAudioRefused]）时不再切：
  /// 各档都要挂同一条被拒的 audio-only 流，切过去只会再无声一次、再回退一次。画质菜单
  /// 此时已禁用这些档并说明原因，这里兜住快捷键等其它入口。
  Future<void> _switchYoutubeVariant(int index) async {
    if (index >= _episode.youtubeVariants.length) return;
    if (index == _episode.selectedYoutubeVariantIndex) {
      _hideVideoSidePanel();
      return;
    }
    if (_separatedAudio.separatedAudioRefused) {
      _hideVideoSidePanel();
      _showOsd(
        t.video_quality_separated_audio_refused,
        icon: FushiIcons.volumeOff,
        severity: ToastSeverity.warning,
      );
      return;
    }
    // 自动 → 解析器默认最佳档（[_episode.youtubeVariantsDefaultIndex]）的 URL。
    final int effectiveIndex = index < 0
        ? _episode.youtubeVariantsDefaultIndex
        : index;
    if (effectiveIndex < 0 ||
        effectiveIndex >= _episode.youtubeVariants.length) {
      _hideVideoSidePanel();
      return;
    }
    // 中继地址要 await：期间换集（集序号前进）或分离音轨被拒，这次切档作废。
    final VideoEpisodeSession seq = _episodeSlot.current;
    // BUG-2507：googlevideo 直链只接受有界 Range，交给内核前换成本地分块中继地址
    // （与 [UrlStreamVideoClient.remoteVideoStreamUrls] 同一口径）。
    final Map<String, String> headers = _streamHttpHeaderFields;
    final String videoUrl = await relayYoutubeStreamUrl(
      seq.state.youtubeVariants[effectiveIndex].videoUrl,
      headers,
    );
    final String? audioRaw = seq.state.youtubeVariantsAudioUrl;
    final String? audioUrl = audioRaw == null
        ? null
        : await relayYoutubeStreamUrl(audioRaw, headers);
    if (!_separatedAudio.isCurrent(seq) ||
        _separatedAudio.separatedAudioRefused) {
      return;
    }
    final VideoPlayerController? controller = _controller;
    final int posMs = controller?.resumePositionMs?.sinkMs ?? 0;
    final List<AudioCue> cues = controller != null
        ? List<AudioCue>.of(controller.cues)
        : const <AudioCue>[];
    _hideVideoSidePanel();
    // 乐观更新选中档（-1 保留为「自动」显示）。
    _rebuild(() => seq.state.selectedYoutubeVariantIndex = index);
    // detectHls=false：googlevideo URL 非 m3u8，且不碰 YouTube 档列表。音轨保持同一
    // audio-only 流（切档只换画面清晰度）。字幕经现有 cue + 当前 source 保留。
    await _separatedAudio.runLoad<void>(
      () => _applyLoad(
        // 同一集内换一条流：仍是用户切档那一刻的这一程（上面已确认它还是当前）。
        session: seq,
        videoPath: null,
        mediaUri: videoUrl,
        cues: cues,
        title: _title ?? '',
        initialPositionMs: posMs,
        startIntent: EpisodeStartIntent.explicitCue,
        externalSubtitlePath: _currentSubtitleSource,
        externalAudioTrackUrl: audioUrl,
        detectHls: false,
      ),
    );
    // 重载期间换集 / 页面销毁：新集已接管，旧档的 OSD 与收尾一律作废。
    if (!_separatedAudio.isCurrent(seq)) return;
    final String label = index < 0
        ? t.video_quality_auto
        : seq.state.youtubeVariants[index].label;
    _showOsd(t.video_quality_switched(label: label), icon: Icons.high_quality);
    // 切档后分离音轨同样可能被拒（同一条 audio-only 流）：收尾处理。
    unawaited(_recoverFromExternalAudioFailure());
  }

  /// 控制器报「本次 load 的外挂分离音轨打不开」（反馈 s3sOy3sD1J）。有载入在途时只等它
  /// 收尾（在途的那程会在结束后调 [_recoverFromExternalAudioFailure]），否则立即处理。
  void _handleExternalAudioTrackFailed() {
    if (_separatedAudio.loadInFlight) return;
    unawaited(_recoverFromExternalAudioFailure());
  }

  /// 分离音轨被拒后的处理：403 本身在 YouTube 侧、不可控，这里不重试同一条流，而是
  ///
  /// - 本集有自带音轨的 muxed 流（[_episode.separatedAudioFallbackUrl]）：原位换到它重载（保持
  ///   播放位置与字幕 cue），OSD 说明已换成低画质兼容流；
  /// - 没有：OSD 明确告诉用户音频流打不开、当前没有声音，而不是静默放无声画面。
  ///
  /// 只在控制器确实记了本次 load 的音轨失败时动作，并记下本集分离音轨已被拒（画质菜单
  /// 据此禁用分离档）；换成 muxed 后那程 load 不挂外挂音轨，失败标记随之复位，不会循环
  /// 回退。回退重载期间换集 / 页面销毁则静默作废（[SeparatedAudioLoadGuard.recover]）。
  Future<void> _recoverFromExternalAudioFailure() async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    // 回退重载属于发现音轨失败这一刻的这一程；期间换了集，recover 自己会作废。
    final VideoEpisodeSession session = _episodeSlot.current;
    await _separatedAudio.recover(
      externalAudioFailed: () => controller.externalAudioTrackFailed,
      fallbackUrl: _episode.separatedAudioFallbackUrl,
      onNoFallback: () {
        // 画质菜单若开着，分离档随即变为禁用态。
        _rebuild(() {});
        _showOsd(
          t.video_audio_track_load_failed,
          icon: FushiIcons.volumeOff,
          prominent: true,
          severity: ToastSeverity.error,
        );
      },
      reloadWithFallback: (String fallback) {
        final int posMs = controller.resumePositionMs?.sinkMs ?? 0;
        final List<AudioCue> cues = List<AudioCue>.of(controller.cues);
        _rebuild(() => _episode.selectedYoutubeVariantIndex = -1);
        return _applyLoad(
          // 同一集内换一条流：仍是发现失败时的那一程。
          session: session,
          videoPath: null,
          mediaUri: fallback,
          cues: cues,
          title: _title ?? '',
          initialPositionMs: posMs,
          startIntent: EpisodeStartIntent.explicitCue,
          externalSubtitlePath: _currentSubtitleSource,
          detectHls: false,
        );
      },
      onFellBack: () => _showOsd(
        t.video_audio_track_fallback_muxed,
        icon: FushiIcons.volumeUp,
        prominent: true,
        severity: ToastSeverity.warning,
      ),
    );
  }

  /// 切到媒体服务器第 [index] 档（-1 = 自动）：偏好落库、写进 client，先关掉当前
  /// 会话（服务器上的转码任务随之停），再按新档重新协商起播、回到当前位置。
  // ── 互联「自动」档的自适应 ──────────────────────────────────────────────

  /// 当前远端 client 是不是支持自适应的互联 host（有档可选才谈得上自适应）。
  InterconnectSyncBackend? get _adaptiveQualityClient {
    final InterconnectSyncBackend? client = _backend
        .capability<InterconnectSyncBackend>();
    if (client == null) return null;
    return client.qualityPresets.isEmpty ? null : client;
  }

  /// 起播 / 换集后重新开始观察。
  ///
  /// 只在用户选「自动」时跑：显式选了某一档就是选定了，自动改掉它会让设置看起来
  /// 自己会动。
  void _restartAdaptiveQuality() {
    _stopAdaptiveQuality();
    final InterconnectSyncBackend? client = _adaptiveQualityClient;
    if (client == null) return;
    if (client.qualityPresetIndex != kRemoteVideoQualityAuto) return;
    // 按 host 链路重算（换 peer / 从公网回到局域网都要重新起步），不是无脑 ??=。
    client.ensureAdaptiveQualityStart();
    _adaptiveQuality.reset();
    // 起播之前就在途的 seek（恢复进度）不算这条流上用户的 seek；之后每次 seek 都按身份
    // 记一次代价：采样时在途的（[_tickAdaptiveQuality]），以及两拍之间发出又收场的
    // （收场事件，每次 seek 恰好一项）。
    final VideoPlayerController? controller = _controller;
    _adaptiveNotedSeek = controller?.seekRequestInFlight;
    _adaptiveSeekSettledSub = controller?.seekSettled.listen(
      (SeekSettlement s) => _noteAdaptiveSeek(s.request),
    );
    _adaptiveQualityTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _tickAdaptiveQuality(),
    );
  }

  /// 这次 seek 还没记过代价就记一次（同一次 seek 在途时被采到、收场时又报一次，只记一次）。
  void _noteAdaptiveSeek(SeekRequest request) {
    if (identical(request, _adaptiveNotedSeek)) return;
    _adaptiveNotedSeek = request;
    _adaptiveQuality.noteSeek();
  }

  /// 一拍采样：把播放器的缓冲状态喂给决策器，它说换就换。
  void _tickAdaptiveQuality() {
    if (!mounted || _adaptiveQualitySwitching) return;
    final InterconnectSyncBackend? client = _adaptiveQualityClient;
    final VideoPlayerController? controller = _controller;
    if (client == null || controller == null) {
      _stopAdaptiveQuality();
      return;
    }
    // 用户在播放途中显式选了档（含「原画」）→ 自动接管结束。
    if (client.qualityPresetIndex != kRemoteVideoQualityAuto) {
      _stopAdaptiveQuality();
      return;
    }
    // seek 在途期间的缓冲不是网况（BUG-2731）；在途与否由后端的 seek 落地事件说了算
    // （[VideoPlayerController.seekRequestInFlight]）。放在「暂停不评估」之前：暂停时
    // 发出的 seek 也要记在窗口里。
    final SeekRequest? seekInFlight = controller.seekRequestInFlight;
    if (seekInFlight != null) _noteAdaptiveSeek(seekInFlight);
    // 暂停时不评估：暂停时缓冲深度与卡顿都不反映「播放时跟不跟得上」；跨暂停的
    // 两拍不构成相邻读数（BUG-4459 T4 的深度走向判据）。
    if (!controller.isPlaying) {
      _adaptiveQuality.notePlaybackPaused();
      return;
    }

    final double? cacheSeconds = controller.networkCacheSeconds.value;
    final AdaptiveQualityDecision? decision = _adaptiveQuality.tick(
      currentIndex: client.adaptiveQualityIndex ?? -1,
      buffering: controller.isBuffering,
      cacheSeconds: cacheSeconds,
      cacheReachesEnd: adaptiveCacheReachesEnd(
        positionMs: controller.positionMs,
        durationMs: controller.durationMs,
        cacheSeconds: cacheSeconds,
      ),
      seekInFlight: seekInFlight != null,
    );
    if (decision == null) return;
    unawaited(_applyAdaptiveQuality(client, decision));
  }

  /// 执行自适应换档：换的是「自动」策略下的当前取值，**不动用户偏好**。
  ///
  /// 重取流的流程与用户手动换档同一条（停旧会话 → 重新协商 → 回到原位置），差别只在
  /// 不写偏好、OSD 文案说明是自动调整的。
  Future<void> _applyAdaptiveQuality(
    InterconnectSyncBackend client,
    AdaptiveQualityDecision decision,
  ) async {
    _adaptiveQualitySwitching = true;
    try {
      final int posMs = _controller?.resumePositionMs?.sinkMs ?? 0;
      // 采样时的那一程：重载整程绑定它（HBK-AUDIT-005）。
      final VideoEpisodeSession session = _episodeSlot.current;
      // 写入 → 重载 → 失败回滚（BUG-4460）：取流 / 起播没立起来时，共享的
      // `adaptiveQualityIndex` 回到原档，页面重试与下一次同 scope 起播不会沿用
      // 一个没起来的档。只覆盖取流 / 起播阶段；起播之后播放器异步暴露的失败
      // （转码分段出错）走页面既有的播放失败路径。
      final AdaptiveQualitySwitchOutcome outcome =
          await runAdaptiveQualitySwitch(
            read: () => client.adaptiveQualityIndex,
            write: (int? index) => client.adaptiveQualityIndex = index,
            targetIndex: decision.targetIndex,
            reload: () async {
              // 重载 = 丢掉旧档的流（同步释放，BUG-4461）→ 停止上报 → 回到原位置
              // 重新取流；整程绑定采样时的播放会话（HBK-AUDIT-005）。页面还在而
              // 重载没收尾 = 被换集 / 重试接管：共享档归接管的那一程，不回滚。
              final bool reloaded = await _reloadRemoteEpisode(
                session,
                positionMs: posMs,
              );
              if (!reloaded) {
                return mounted
                    ? AdaptiveQualitySwitchOutcome.superseded
                    : AdaptiveQualitySwitchOutcome.failed;
              }
              // `_loadRemoteEpisode` 的失败只落在 `_failed`（自适应只在播放中采样，
              // 进来时它是 false）。
              return _failed
                  ? AdaptiveQualitySwitchOutcome.failed
                  : AdaptiveQualitySwitchOutcome.applied;
            },
          );
      if (!mounted) return;
      if (outcome != AdaptiveQualitySwitchOutcome.applied) {
        // 没换成：不报「已自动调整」，观察窗从头来，别拿失败前的拍再判一次。
        _adaptiveQuality.reset();
        return;
      }
      // `qualityPresets` 在 host 不支持转码时是空表，而 `_hostTranscodeAvailable`
      // 正由上一行 `_loadRemoteEpisode` 内部的 /streamurl 响应重新赋值——换档期间
      // host 用户关掉「为对端转码视频」就足以让表变空。调用点是 unawaited，越界会
      // 变成未捕获的 zone error。
      // 自适应的 -1 是「原画直传」，不是「自动」（自动是策略，这里报的是取值）。
      final String label = _mediaServerQualityLabel(
        client,
        decision.targetIndex < 0
            ? kRemoteVideoQualityOriginal
            : decision.targetIndex,
      );
      _showOsd(
        decision.reason == AdaptiveQualityReason.stall
            ? t.video_quality_auto_lowered(label: label)
            : t.video_quality_auto_raised(label: label),
        icon: Icons.network_check,
      );
    } finally {
      _adaptiveQualitySwitching = false;
    }
  }

  /// 画质档偏好的落点按来源分流。
  ///
  /// 互联与媒体服务器（Jellyfin/Emby）的档位阶梯**不同**（互联整体更低，它要解决的
  /// 是人在外面用手机网络），共用一个下标会让同一个数字在两边指向不同画质——用户在
  /// Emby 上选的 `2` 跑到互联上就成了另一档。
  int _readQualityPresetIndex(Object client) =>
      interconnectHostOf(client) != null
      ? appModel.prefsRepo.interconnectQualityPresetIndex
      : appModel.prefsRepo.mediaServerQualityPresetIndex;

  Future<void> _writeQualityPresetIndex(Object client, int index) =>
      interconnectHostOf(client) != null
      ? appModel.prefsRepo.setInterconnectQualityPresetIndex(index)
      : appModel.prefsRepo.setMediaServerQualityPresetIndex(index);

  Future<void> _switchMediaServerQuality(int index) async {
    final RemoteVideoQualityLimit? server = _mediaServerQuality;
    if (server == null || index >= server.qualityPresets.length) return;
    final int target =
        index == kRemoteVideoQualityOriginal && server.offersOriginalQuality
        ? kRemoteVideoQualityOriginal
        : (index < 0 ? kRemoteVideoQualityAuto : index);
    if (target == server.qualityPresetIndex) {
      _hideVideoSidePanel();
      return;
    }
    final int posMs = _controller?.resumePositionMs?.sinkMs ?? 0;
    // 选档时的那一程：写偏好期间换了集就不再拿本集位置重载（HBK-AUDIT-005）。
    final VideoEpisodeSession session = _episodeSlot.current;
    _hideVideoSidePanel();
    await _writeQualityPresetIndex(server, target);
    if (!mounted) return;
    _rebuild(() => server.qualityPresetIndex = target);
    // 用户显式选档 = 自动接管结束；选回「自动」则把自适应的当前取值清掉，让它从
    // 起点判据重新开始，而不是接着上次自动降到的那一档跑。
    final InterconnectSyncBackend? host = interconnectHostOf(server);
    if (host != null) {
      if (target != kRemoteVideoQualityAuto) {
        _stopAdaptiveQuality();
      } else {
        host.adaptiveQualityIndex = null;
      }
    }
    // 写偏好期间换了集：偏好已落，新集起播自己读它；不再拿本集位置重载（HBK-AUDIT-005）。
    if (!await _reloadRemoteEpisode(session, positionMs: posMs)) {
      return;
    }
    _showOsd(
      t.video_quality_switched(label: _mediaServerQualityLabel(server, target)),
      icon: Icons.high_quality,
    );
  }

  /// 服务端画质档 [index] 的显示名：自动 / 原画 / 档位文案（越界按自动）。
  String _mediaServerQualityLabel(RemoteVideoQualityLimit server, int index) {
    if (index == kRemoteVideoQualityOriginal && server.offersOriginalQuality) {
      return t.video_quality_original;
    }
    final List<MediaServerQualityPreset> presets = server.qualityPresets;
    return index < 0 || index >= presets.length
        ? t.video_quality_auto
        : presets[index].label;
  }

  /// 「原画」行的副标题：源文件码率（知道时）。
  String? get _originalQualitySubtitle {
    final InterconnectSyncBackend? client = _backend
        .capability<InterconnectSyncBackend>();
    if (client == null) return null;
    return formatBitrate(client.sourceBitrate);
  }

  /// 切到视频源扩展的第 [index] 条线路：选择记进 client（钉到当前集），再按当前集
  /// 重新取流起播、回到当前位置——与媒体服务器换档同一条路（[_loadRemoteEpisode]
  /// 会重新读 client 的防盗链头，这条线路的头随之下发）。同条早退；重载后弹 OSD。
  Future<void> _switchStreamVariant(int index) async {
    final RemoteVideoStreamVariants? client = _streamVariantsClient;
    if (client == null) return;
    final List<RemoteVideoStreamVariant> variants = client.streamVariants;
    if (index < 0 || index >= variants.length) return;
    if (index == client.streamVariantIndex) {
      _hideVideoSidePanel();
      return;
    }
    final int posMs = _controller?.resumePositionMs?.sinkMs ?? 0;
    final VideoEpisodeSession session = _episodeSlot.current;
    final String label = variants[index].label;
    _hideVideoSidePanel();
    client.streamVariantIndex = index;
    // 媒体服务器换版本 = 换一个文件：先报停旧会话（与换档同口径，服务器据此结束
    // 旧版本的转码）；扩展线路没有会话能力，这一步是空操作。
    if (!await _reloadRemoteEpisode(session, positionMs: posMs)) {
      return;
    }
    _showOsd(t.video_quality_switched(label: label), icon: Icons.high_quality);
  }

  /// 切到第 [index] 档画质（-1=自动/master ABR）：换 variant URL 重载，保持当前播放位置
  /// 与现有字幕 cue。同档早退；重载后弹 OSD。
  Future<void> _switchHlsVariant(int index) async {
    final String? master = _episode.hlsMasterUri;
    if (master == null) return;
    if (index >= _episode.hlsVariants.length) return;
    if (index == _episode.selectedHlsVariantIndex) {
      _hideVideoSidePanel();
      return;
    }
    final String target = index < 0 ? master : _episode.hlsVariants[index].url;
    final VideoPlayerController? controller = _controller;
    final int posMs = controller?.resumePositionMs?.sinkMs ?? 0;
    final List<AudioCue> cues = controller != null
        ? List<AudioCue>.of(controller.cues)
        : const <AudioCue>[];
    _hideVideoSidePanel();
    // 乐观更新选中档（菜单高亮即时反映）。
    _rebuild(() => _episode.selectedHlsVariantIndex = index);
    final VideoEpisodeSession seq = _episodeSlot.current;
    // explicitCue：不做近尾重置，精确 seek 回当前位置。detectHls=false：不拿
    // variant（media playlist）URL 重探测把档位列表清空。字幕经现有 cue + 当前 source
    // 保留（externalSubtitlePath 非空即让 controller 跳过内嵌自动抽取，避免重复）。
    // 同一条流的外挂音轨（DASH 风格分离音频 / 替代配音）原样带上：控制器每次 load
    // 都清空上一片的外挂轨，不带就是切档后无声 / 配音从音轨菜单消失。
    await _separatedAudio.runLoad<void>(
      () => _applyLoad(
        // 同一集内换一条流：仍是用户切档那一刻的这一程。
        session: seq,
        videoPath: null,
        mediaUri: target,
        cues: cues,
        title: _title ?? '',
        initialPositionMs: posMs,
        startIntent: EpisodeStartIntent.explicitCue,
        externalSubtitlePath: _currentSubtitleSource,
        externalAudioTracks: seq.state.streamExternalAudioTracks,
        detectHls: false,
      ),
    );
    if (!mounted || !_separatedAudio.isCurrent(seq)) return;
    final String label = index < 0
        ? t.video_quality_auto
        : seq.state.hlsVariants[index].qualityLabel;
    _showOsd(t.video_quality_switched(label: label), icon: Icons.high_quality);
    // 外挂音轨在切档那程里一条都没挂上（且流无自带音轨）：载入在途时只记了账，收尾处理。
    unawaited(_recoverFromExternalAudioFailure());
  }

  /// 多条可播候选（扩展线路 / 媒体服务器版本）各一行，正在播的打勾；点了按
  /// [_switchStreamVariant] 换候选并回到当前位置重新起播。
  List<Widget> _buildStreamVariantTiles(
    Color? selectedFg,
    List<RemoteVideoStreamVariant> variants,
  ) {
    final int current = _streamVariantsClient?.streamVariantIndex ?? -1;
    return <Widget>[
      for (int i = 0; i < variants.length; i++)
        FushiListTileControl(
          key: ValueKey<String>('video-quality-stream-variant-$i'),
          dense: true,
          leading: const FushiIcon(Icons.alt_route),
          title: Text(variants[i].label),
          selected: current == i,
          selectedColor: selectedFg,
          trailing: current == i
              ? FushiIcon(Icons.check, color: selectedFg)
              : null,
          onTap: () => unawaited(_switchStreamVariant(i)),
        ),
    ];
  }

  /// 画质侧栏面板：「自动」+ 各档 variant（高到低），当前档打勾。YouTube 流优先显其懒解析
  /// 的各档（解析中显 spinner）；否则显 HLS 档；空态显示标题占位。
  Widget _buildQualitySidePanel(VideoPlayerController controller) {
    // 配色读侧栏表面**内部**的主题（M3E = 面板中性深色主题；Apple / 墨水屏 =
    // 页面主题，与以前一致），而不是页面 context 的主题。
    return Builder(
      builder: (BuildContext panelContext) =>
          _buildQualitySidePanelBody(panelContext, controller),
    );
  }

  Widget _buildQualitySidePanelBody(
    BuildContext panelContext,
    VideoPlayerController controller,
  ) {
    final ColorScheme cs = Theme.of(panelContext).colorScheme;
    // 选中行前景：M3E 交给面板列表主题（secondaryContainer 色块），Apple 强调色。
    final Color? selectedFg = videoPanelSelectedForeground(panelContext);
    final EdgeInsets listPadding = videoPanelListPadding(panelContext);
    // 媒体服务器分支：固定阶梯（自动 + 各档），当前档打勾。条目在服务器上有
    // 多个版本（同一集 1080p / 4K 两个文件）时版本列在最上面：换版本与换档互不
    // 覆盖（版本决定哪个文件，档位决定要不要转码）。
    final RemoteVideoQualityLimit? server = _mediaServerQuality;
    if (server != null) {
      final List<MediaServerQualityPreset> presets = server.qualityPresets;
      final List<RemoteVideoStreamVariant> versions = _streamVariants;
      return ListView(
        padding: listPadding,
        children: <Widget>[
          if (versions.isNotEmpty) ...<Widget>[
            Padding(
              key: const ValueKey<String>('video-quality-versions-header'),
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Text(
                t.media_server_versions,
                style: Theme.of(
                  panelContext,
                ).textTheme.labelMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
            ..._buildStreamVariantTiles(selectedFg, versions),
            const FushiDividerControl(),
          ],
          _buildMediaServerQualityTile(
            selectedFg,
            icon: Icons.auto_awesome,
            label: t.video_quality_auto,
            index: -1,
            selected: server.qualityPresetIndex == kRemoteVideoQualityAuto,
          ),
          if (server.offersOriginalQuality)
            _buildMediaServerQualityTile(
              selectedFg,
              icon: FushiIcons.originalQuality,
              label: t.video_quality_original,
              subtitle: _originalQualitySubtitle,
              index: kRemoteVideoQualityOriginal,
              selected:
                  server.qualityPresetIndex == kRemoteVideoQualityOriginal,
            ),
          for (int i = 0; i < presets.length; i++)
            _buildMediaServerQualityTile(
              selectedFg,
              icon: Icons.high_quality,
              label: presets[i].label,
              index: i,
              selected: server.qualityPresetIndex == i,
            ),
        ],
      );
    }
    // 视频源扩展分支：当前集的各条线路（扩展排好的顺序），正在播的打勾；线路本身
    // 是 HLS master 时把它的码率档接在下面（换线路与换档互不覆盖）。
    final List<RemoteVideoStreamVariant> streamVariants = _streamVariants;
    if (streamVariants.isNotEmpty) {
      final List<HlsVariant> hls = _episode.hlsVariants;
      return ListView(
        padding: listPadding,
        children: <Widget>[
          ..._buildStreamVariantTiles(selectedFg, streamVariants),
          if (hls.isNotEmpty) ...<Widget>[
            const FushiDividerControl(),
            _buildQualityTile(
              selectedFg,
              icon: Icons.auto_awesome,
              label: t.video_quality_auto,
              index: -1,
            ),
            for (int i = 0; i < hls.length; i++)
              _buildQualityTile(
                selectedFg,
                icon: Icons.high_quality,
                label: hls[i].qualityLabel,
                index: i,
              ),
          ],
        ],
      );
    }
    // YouTube 分支：懒解析。解析中显 spinner；已解析显各档；解析失败/无分离流留占位。
    if (_isYoutubeStream) {
      if (_episode.youtubeVariants.isEmpty && _episode.youtubeVariantsLoading) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const FushiCircularProgressIndicator(),
                const SizedBox(height: 16),
                Text(
                  t.video_quality_loading,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
        );
      }
      if (_episode.youtubeVariants.isNotEmpty) {
        // 本集分离音轨已被拒：各档都得挂同一条被拒的音频流，禁用并说明（而不是让用户
        // 点了再无声一次、再回退一次）。
        final bool separatedRefused = _separatedAudio.separatedAudioRefused;
        return ListView(
          padding: listPadding,
          children: <Widget>[
            if (separatedRefused)
              Padding(
                key: const ValueKey<String>(
                  'video-quality-youtube-separated-audio-refused',
                ),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Text(
                  t.video_quality_separated_audio_refused,
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
              ),
            _buildYoutubeQualityTile(
              selectedFg,
              icon: Icons.auto_awesome,
              label: t.video_quality_auto,
              index: -1,
              enabled: !separatedRefused,
            ),
            for (int i = 0; i < _episode.youtubeVariants.length; i++)
              _buildYoutubeQualityTile(
                selectedFg,
                icon: Icons.high_quality,
                label: _episode.youtubeVariants[i].label,
                index: i,
                enabled: !separatedRefused,
              ),
          ],
        );
      }
      // UI 巡检 PR-4：空态用专属说明文案（此前复用面板标题「画质」当空态，
      // 看起来像面板坏了没加载出来）。
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            t.video_quality_empty,
            textAlign: TextAlign.center,
            style: TextStyle(color: cs.onSurfaceVariant),
          ),
        ),
      );
    }
    final List<HlsVariant> variants = _episode.hlsVariants;
    if (variants.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            t.video_quality_empty,
            textAlign: TextAlign.center,
            style: TextStyle(color: cs.onSurfaceVariant),
          ),
        ),
      );
    }
    return ListView(
      padding: listPadding,
      children: <Widget>[
        _buildQualityTile(
          selectedFg,
          icon: Icons.auto_awesome,
          label: t.video_quality_auto,
          index: -1,
        ),
        for (int i = 0; i < variants.length; i++)
          _buildQualityTile(
            selectedFg,
            icon: Icons.high_quality,
            label: variants[i].qualityLabel,
            index: i,
          ),
      ],
    );
  }

  Widget _buildQualityTile(
    Color? selectedFg, {
    required IconData icon,
    required String label,
    required int index,
  }) {
    final bool selected = _episode.selectedHlsVariantIndex == index;
    return FushiListTileControl(
      dense: true,
      leading: FushiIcon(icon),
      title: Text(label),
      selected: selected,
      selectedColor: selectedFg,
      trailing: selected ? FushiIcon(Icons.check, color: selectedFg) : null,
      onTap: () => unawaited(_switchHlsVariant(index)),
    );
  }

  Widget _buildMediaServerQualityTile(
    Color? selectedFg, {
    required IconData icon,
    required String label,
    required int index,
    required bool selected,
    String? subtitle,
  }) {
    return FushiListTileControl(
      key: ValueKey<String>('video-quality-media-server-$index'),
      dense: true,
      leading: FushiIcon(icon),
      title: Text(label),
      subtitle: subtitle == null ? null : Text(subtitle),
      selected: selected,
      selectedColor: selectedFg,
      trailing: selected ? FushiIcon(Icons.check, color: selectedFg) : null,
      onTap: () => unawaited(_switchMediaServerQuality(index)),
    );
  }

  Widget _buildYoutubeQualityTile(
    Color? selectedFg, {
    required IconData icon,
    required String label,
    required int index,
    required bool enabled,
  }) {
    final bool selected = _episode.selectedYoutubeVariantIndex == index;
    return FushiListTileControl(
      key: ValueKey<String>('video-quality-youtube-$index'),
      dense: true,
      enabled: enabled,
      leading: FushiIcon(icon),
      title: Text(label),
      selected: selected,
      selectedColor: selectedFg,
      trailing: selected ? FushiIcon(Icons.check, color: selectedFg) : null,
      onTap: enabled ? () => unawaited(_switchYoutubeVariant(index)) : null,
    );
  }
}
