// TODO-1158：HLS 画质（多码率 variant）选择域方法，part-of 抽出、共享私有作用域。
part of '../video_fushi_page.dart';

/// 打开新流前为锁定的画质档取档位表的上限。它挡在恢复播放前面，所以比打开后的探测
/// （[kHlsMasterProbeTimeout]）短：到点就按自动放。
const Duration _kLockedQualityLookupTimeout = Duration(seconds: 3);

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
///
/// 用户锁定的档是本集的意图（[VideoEpisodeState.qualityLock]），与「此刻在放哪一档」
/// （`selected*VariantIndex`）分开存：同一集重新取流时在打开之前按意图选好档
/// （[_bindLockedQuality]），两者只在新流确实没有那一档 / 那一档本集里续不上
/// （[VideoEpisodeState.qualityHealth]）/ 探不到档位表时才不同。
extension _VideoQuality on _VideoFushiPageState {
  /// 新流**打开之前**按本集锁定的画质档（[VideoEpisodeState.qualityLock]）选好地址
  /// （BUG-6968）。断流恢复 / 换版本 / 重试都经 [_loadRemoteStream] 走到这里，
  /// 直接打开锁定的那一档，不先放自动再切一次（那要重载两回、卡两回）。
  ///
  /// 没有锁定就不多花一次往返。取档位表有 [_kLockedQualityLookupTimeout] 上限：超时 / 失败
  /// 时，master 地址没变就按上一次探到的档位表选（子地址可能带临期签名，所以只作失败时的
  /// 回退），否则按自动放；都不挡恢复，锁定的意图留着，下次重新取流再试。
  ///
  /// 本集里续不上的档（[VideoEpisodeState.qualityHealth]）跳过，改开更低的一档或自动：
  /// 锁定的那一档自己坏了时，重试 / 自动重连不会永远回到它。等待期间用户改了档就按新的重选，
  /// 返回时的结果恒对应那一刻的 [VideoEpisodeState.qualityLock]。
  Future<StreamQualityBinding> _bindLockedQuality(
    VideoEpisodeSession session,
    RemoteVideoStreamUrls urls,
    RemoteVideoClient client,
  ) async {
    // 远端蓝光标题按段表（EDL）播放，不是可换档的单条流。
    if (urls.discTitle != null) return StreamQualityBinding.auto;
    final VideoEpisodeState episode = session.state;
    // 各取一次：等待期间用户改档只重选，不重取档位表。
    List<HlsVariant>? hlsVariants;
    bool lookedUp = false;
    while (true) {
      final VideoQualityLock? lock = episode.qualityLock;
      if (lock == null) return StreamQualityBinding.auto;
      if (!lookedUp) {
        lookedUp = true;
        await _loadYoutubeVariantsForLock(session, client);
        if (episode.youtubeVariants.isEmpty) {
          hlsVariants = await _probeHlsVariants(
            urls.streamUrl,
            timeout: _kLockedQualityLookupTimeout,
          );
        }
      }
      if (!session.isCurrent || !mounted) return StreamQualityBinding.auto;
      if (!identical(lock, episode.qualityLock)) continue;
      if (episode.youtubeVariants.isNotEmpty) {
        final int index = episode.lockedIndexIn(
          lock,
          VideoQualityLock.tableOfYoutube(episode.youtubeVariants),
        );
        if (index < 0) return StreamQualityBinding.auto;
        final ({String video, String? audio}) relayed =
            await _relayYoutubeVariant(
              episode,
              index,
              client is RemoteVideoStreamHeaders
                  ? (client as RemoteVideoStreamHeaders).httpHeaderFields
                  : const <String, String>{},
            );
        if (!identical(lock, episode.qualityLock)) continue;
        return StreamQualityBinding(
          mediaUri: relayed.video,
          audioTrackUrl: relayed.audio,
          youtubeIndex: index,
        );
      }
      final List<HlsVariant>? variants =
          hlsVariants ??
          (urls.streamUrl == episode.hlsMasterUri ? episode.hlsVariants : null);
      if (variants == null) return StreamQualityBinding.auto;
      final int index = episode.lockedIndexIn(
        lock,
        VideoQualityLock.tableOfHls(variants),
      );
      return StreamQualityBinding(
        mediaUri: index < 0 ? null : variants[index].url,
        // 用的是旧表而放的是 master 本身：打开后照常再探一次，换成新表。
        hlsProbed: hlsVariants != null || index >= 0,
        hlsMasterUri: variants.isEmpty ? null : urls.streamUrl,
        hlsVariants: variants,
        hlsIndex: index,
      );
    }
  }

  /// 锁了档而本集还没有 YouTube 档位表（失败后重试是新的一程）时取一份；不是 YouTube 流
  /// 就什么都不做。取不到 / 超时留空，由调用方按自动放。
  Future<void> _loadYoutubeVariantsForLock(
    VideoEpisodeSession session,
    RemoteVideoClient client,
  ) async {
    if (session.state.youtubeVariants.isNotEmpty ||
        client is! UrlStreamVideoClient ||
        !isYoutubeUrl(client.youtubeCaptionsUrl ?? '')) {
      return;
    }
    // 偏好在 try 外读：没装载好是装配错误，不能当成「取不到档位表」按自动放。
    final int? targetHeight = appModel.youtubeQualityTargetHeightOrNull;
    try {
      final YoutubeVariantSet set = await client
          .youtubeQualityVariants(playbackTargetHeight: targetHeight)
          .timeout(_kLockedQualityLookupTimeout);
      _storeYoutubeVariants(session.state, set);
    } on Object catch (error) {
      ErrorLogService.instance.log(
        'VideoFushi.lockedQualityLookup',
        'YouTube quality lookup failed: ${error.runtimeType}',
      );
    }
  }

  void _storeYoutubeVariants(VideoEpisodeState episode, YoutubeVariantSet set) {
    episode
      ..youtubeVariants = set.variants
      ..youtubeVariantsAudioUrl = set.audioStreamUrl
      ..youtubeVariantsDefaultIndex = set.defaultIndex
      ..youtubeVariantsResolved = true; // 已解析（含空档）——不再重复 getManifest。
  }

  /// 第 [index] 档 YouTube 画面与共用音轨的播放地址。BUG-2507：googlevideo 直链只接受有界
  /// Range，交给内核前换成本地分块中继地址（与 [UrlStreamVideoClient.remoteVideoStreamUrls]
  /// 同一口径）。
  Future<({String video, String? audio})> _relayYoutubeVariant(
    VideoEpisodeState episode,
    int index,
    Map<String, String> headers,
  ) async {
    final String? audio = episode.youtubeVariantsAudioUrl;
    return (
      video: await relayYoutubeStreamUrl(
        episode.youtubeVariants[index].videoUrl,
        headers,
      ),
      audio: audio == null ? null : await relayYoutubeStreamUrl(audio, headers),
    );
  }

  /// 载入后探测当前流是否为 HLS master（多档画质），填充画质菜单状态。
  ///
  /// 画质态已由 [VideoEpisodeState.bindStream] 随新流换过，这里只在探到档位时补上。用
  /// [VideoEpisodeTaskKind.hlsDetect] 去重，探测期间换片则丢弃迟到结果。此刻在放的是
  /// master 本身，所以选中档恒为自动；锁了档却走到这里，是打开前那次限时探测没成
  /// （[_bindLockedQuality]），不为它再重载一次。
  Future<void> _detectHlsVariantsForLoad(String? mediaUri) async {
    final VideoEpisodeTask seq = _episodeSlot.beginTask(
      VideoEpisodeTaskKind.hlsDetect,
    );
    final VideoEpisodeState episode = seq.session.state;
    if (mediaUri == null) return;
    final List<HlsVariant>? variants = await _probeHlsVariants(mediaUri);
    if (variants == null || variants.isEmpty) return;
    if (!seq.isCurrent || !mounted) return; // 探测期间换片：丢弃。
    // 探测期间用户已按旧档位表（master 地址没变时留着的那份）选了一档：在放的不再是
    // master，这份结果会把高亮打回自动，同样丢弃。
    if (episode.selectedHlsVariantIndex >= 0) return;
    _rebuild(() {
      episode.hlsMasterUri = mediaUri;
      episode.hlsVariants = variants;
      episode.selectedHlsVariantIndex = -1; // 默认自动（master ABR）。
    });
  }

  /// 取 [mediaUri] 的 HLS 档位（高到低）；是单码率播放列表时返回空表，不是可探测的 m3u8
  /// 直链 / 网络失败 / 超时返回 null。
  Future<List<HlsVariant>?> _probeHlsVariants(
    String mediaUri, {
    Duration timeout = kHlsMasterProbeTimeout,
  }) async {
    if (!_looksLikeM3u8Url(mediaUri)) return null;
    final Uri? uri = Uri.tryParse(mediaUri);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return null;
    }
    try {
      // 走应用代理出口（BUG-4805）：与播放内核同一条出站路径。
      return await fetchHlsMasterVariants(
        uri,
        headers: _streamHttpHeaderFields,
        timeout: timeout,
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
      return null;
    }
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

  /// 画质菜单此刻的样子（[buildVideoQualityMenu] 的唯一入口）：画质侧栏渲染它，控制
  /// 通道列它、按 id 查它。
  VideoQualityMenu _qualityMenuSnapshot(VideoEpisodeState episode) {
    final RemoteVideoQualityLimit? server = _mediaServerQuality;
    return buildVideoQualityMenu(
      VideoQualityMenuInput(
        server: server == null
            ? null
            : VideoQualityServerInput(
                presetLabels: <String>[
                  for (final MediaServerQualityPreset p
                      in server.qualityPresets)
                    p.label,
                ],
                selectedIndex: server.qualityPresetIndex,
                offersOriginal: server.offersOriginalQuality,
                originalSubtitle: _originalQualitySubtitle,
              ),
        streamLabels: <String>[
          for (final RemoteVideoStreamVariant v in _streamVariants) v.label,
        ],
        streamIndex: _streamVariantsClient?.streamVariantIndex ?? -1,
        isYoutube: _isYoutubeStream,
        youtubeLabels: <String>[
          for (final YoutubeVideoVariant v in episode.youtubeVariants) v.label,
        ],
        youtubeIndex: episode.selectedYoutubeVariantIndex,
        youtubeLoading: episode.youtubeVariantsLoading,
        separatedAudioRefused: _separatedAudio.separatedAudioRefused,
        hlsLabels: <String>[
          for (final HlsVariant v in episode.hlsVariants) v.qualityLabel,
        ],
        hlsIndex: episode.selectedHlsVariantIndex,
      ),
    );
  }

  /// 控制通道 `config run video.player.quality_entry` 列出的画质菜单。YouTube 流还没
  /// 解析过档位时先懒解析（同点开侧栏）。
  ///
  /// 本集在入口处捕获：懒解析的那段 await 期间若换了集，菜单仍按发起时那一集的状态答
  /// （[_ensureYoutubeVariantsLoaded] 对换走的那集丢弃迟到结果），不读换集后的当前一程。
  Future<VideoQualityMenu> _qualityMenu() async {
    final VideoEpisodeSession session = _episodeSlot.current;
    if (_isYoutubeStream &&
        !session.state.youtubeVariantsResolved &&
        !session.state.youtubeVariantsLoading) {
      await _ensureYoutubeVariantsLoaded();
    }
    return _qualityMenuSnapshot(session.state);
  }

  /// 控制通道切到画质菜单里 [id] 那一档：与侧栏点选同一个 [_applyQualityChoice]。
  Future<void> _selectQualityChoice(String id) async {
    final VideoQualityMenu menu = await _qualityMenu();
    final VideoQualityChoice? choice = menu.choiceById(id);
    if (choice == null) {
      throw ArgumentError(
        '当前画质菜单里没有「$id」；可选：'
        '${menu.choices.map((VideoQualityChoice c) => c.id).join(' / ')}',
      );
    }
    if (!choice.enabled) {
      throw StateError(menu.notice ?? '「$id」此刻不可选');
    }
    await _applyQualityChoice(choice);
  }

  /// 画质菜单一档的点选（侧栏与控制通道共用）：按 [VideoQualityChoice.kind] 分派到
  /// 对应的切档函数。
  Future<void> _applyQualityChoice(VideoQualityChoice choice) =>
      switch (choice.kind) {
        VideoQualityChoiceKind.server => _switchMediaServerQuality(
          choice.index,
        ),
        VideoQualityChoiceKind.stream => _switchStreamVariant(choice.index),
        VideoQualityChoiceKind.youtube => _switchYoutubeVariant(choice.index),
        VideoQualityChoiceKind.hls => _switchHlsVariant(choice.index),
      };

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
  /// bump [_episodeSlot]。故 await 后只写**发起时那一集**的状态（`seq.state`），提示再
  /// 校验 seq——A 集迟到的结果绝不落到 B 集上（否则 B 的画质菜单显 A 的档、切档播 A 的流）。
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
      if (!mounted) return;
      // 只写发起时那一集的状态：换了集它就是没人看的旧对象，不会盖到新集上；同一集断流
      // 重载则续用同一份状态，档位表属于片子、仍然有效，加载态也要在这里收掉（否则菜单
      // 永远转圈）。选中档不归这里管：断流恢复可能已按锁定的档打开了新流。
      _rebuild(() {
        _storeYoutubeVariants(seq.state, set);
        seq.state.youtubeVariantsLoading = false;
      });
      if (set.variants.isEmpty && seq.isCurrent) {
        _showOsd(t.video_quality_load_failed, severity: ToastSeverity.error);
      }
    } on Exception catch (_) {
      if (!mounted) return;
      _rebuild(() => seq.state.youtubeVariantsLoading = false);
      if (!seq.isCurrent) return;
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
    final VideoEpisodeSession seq = _episodeSlot.current;
    final VideoEpisodeState episode = seq.state;
    if (index >= episode.youtubeVariants.length) return;
    if (_separatedAudio.separatedAudioRefused) {
      _hideVideoSidePanel();
      _showOsd(
        t.video_quality_separated_audio_refused,
        icon: FushiIcons.volumeOff,
        severity: ToastSeverity.warning,
      );
      return;
    }
    // 先记意图再看要不要重载：新流缺档退到自动 / 相邻档时，用户点的可能正是此刻在放的
    // 那一档，流不用换，锁定却要改。
    final VideoQualityLock? lock = index < 0
        ? null
        : VideoQualityLock.ofYoutube(episode.youtubeVariants[index]);
    if (!_lockQuality(
      episode,
      lock,
      table: VideoQualityLock.tableOfYoutube(episode.youtubeVariants),
      index: index,
      alreadyPlaying: index == episode.selectedYoutubeVariantIndex,
      onAwaitingStream: () => episode.selectedYoutubeVariantIndex = index,
    )) {
      return;
    }
    // 自动 → 解析器默认最佳档（[_episode.youtubeVariantsDefaultIndex]）的 URL。
    final int effectiveIndex = index < 0
        ? episode.youtubeVariantsDefaultIndex
        : index;
    if (effectiveIndex < 0 ||
        effectiveIndex >= episode.youtubeVariants.length) {
      _hideVideoSidePanel();
      return;
    }
    // 中继地址要 await：期间换集（集序号前进）、分离音轨被拒、又选了别的档或流断了要重新
    // 取流，这次切档作废（后两种由更晚的那次按 [VideoEpisodeState.qualityLock] 打开）。
    final ({String video, String? audio}) relayed = await _relayYoutubeVariant(
      episode,
      effectiveIndex,
      _streamHttpHeaderFields,
    );
    if (!_separatedAudio.isCurrent(seq) ||
        _separatedAudio.separatedAudioRefused ||
        episode.awaitingStream ||
        !identical(lock, episode.qualityLock)) {
      return;
    }
    final int posMs = _controller?.resumePositionMs?.sinkMs ?? 0;
    _hideVideoSidePanel();
    // 乐观更新选中档（-1 保留为「自动」显示）。
    _rebuild(() => seq.state.selectedYoutubeVariantIndex = index);
    // detectHls=false：googlevideo URL 非 m3u8，且不碰 YouTube 档列表。音轨保持同一
    // audio-only 流（切档只换画面清晰度）。字幕留在控制器里不动。
    await _separatedAudio.runLoad<void>(
      () => _applyLoad(
        // 同一集内换一条流：仍是用户切档那一刻的这一程（上面已确认它还是当前）。
        session: seq,
        videoPath: null,
        mediaUri: relayed.video,
        cues: const <AudioCue>[],
        title: _title ?? '',
        initialPositionMs: posMs,
        startIntent: EpisodeStartIntent.explicitCue,
        restores: null,
        preserveSubtitles: true,
        externalAudioTrackUrl: relayed.audio,
        detectHls: false,
      ),
    );
    // 重载期间换集 / 页面销毁：新集已接管，旧档的 OSD 与收尾一律作废。
    if (!_separatedAudio.isCurrent(seq)) return;
    // 期间又选了别的档：已切到哪一档由后一次报。
    if (identical(lock, episode.qualityLock)) {
      final String label = index < 0
          ? t.video_quality_auto
          : episode.youtubeVariants[index].label;
      _showOsd(
        t.video_quality_switched(label: label),
        icon: Icons.high_quality,
      );
    }
    // 切档后分离音轨同样可能被拒（同一条 audio-only 流）：收尾处理。
    unawaited(_recoverFromExternalAudioFailure());
  }

  /// 用户选了 [table] 里的第 [index] 档（-1 = 自动）：记成本集锁定的档（[lock]，自动为
  /// null），返回是否要为它换流重载。手动选它就是要再试一次，先前续不上的记录不再算数。
  ///
  /// 两种情况只记不换：选的就是此刻在放的那一档（[alreadyPlaying]）；旧流已释放、新流还没
  /// 打开（断流恢复途中）——档位表里的地址都是旧流的，正在重新取流的那一程会按刚记下的
  /// 档打开，这里只让菜单高亮跟上（[onAwaitingStream]）。
  bool _lockQuality(
    VideoEpisodeState episode,
    VideoQualityLock? lock, {
    required List<VideoQualityLock> table,
    required int index,
    required bool alreadyPlaying,
    required VoidCallback onAwaitingStream,
  }) {
    episode.qualityLock = lock;
    if (lock != null) {
      episode.qualityHealth.allow(VideoQualityRung(table, index));
    }
    if (episode.awaitingStream) {
      _rebuild(onAwaitingStream);
    } else if (!alreadyPlaying) {
      return true;
    }
    _hideVideoSidePanel();
    return false;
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
        _rebuild(() => _episode.selectedYoutubeVariantIndex = -1);
        return _applyLoad(
          // 同一集内换一条流：仍是发现失败时的那一程。
          session: session,
          videoPath: null,
          mediaUri: fallback,
          cues: const <AudioCue>[],
          title: _title ?? '',
          initialPositionMs: posMs,
          startIntent: EpisodeStartIntent.explicitCue,
          restores: null,
          preserveSubtitles: true,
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
    // 用户点的是这条线路本身：旧线路里锁的码率档不能再把它压回去，否则实际打开的与下面
    // 提示的「已切换到…」不是一回事。断流恢复自动换线路不经这里，锁定照旧保留。
    session.state.releaseQualityLock();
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
    final VideoEpisodeSession seq = _episodeSlot.current;
    final VideoEpisodeState episode = seq.state;
    final String? master = episode.hlsMasterUri;
    if (master == null) return;
    if (index >= episode.hlsVariants.length) return;
    final VideoQualityLock? lock = index < 0
        ? null
        : VideoQualityLock.ofHls(episode.hlsVariants[index]);
    if (!_lockQuality(
      episode,
      lock,
      table: VideoQualityLock.tableOfHls(episode.hlsVariants),
      index: index,
      alreadyPlaying: index == episode.selectedHlsVariantIndex,
      onAwaitingStream: () => episode.selectedHlsVariantIndex = index,
    )) {
      return;
    }
    final String target = index < 0 ? master : episode.hlsVariants[index].url;
    final String label = index < 0
        ? t.video_quality_auto
        : episode.hlsVariants[index].qualityLabel;
    final int posMs = _controller?.resumePositionMs?.sinkMs ?? 0;
    _hideVideoSidePanel();
    // 乐观更新选中档（菜单高亮即时反映）。
    _rebuild(() => episode.selectedHlsVariantIndex = index);
    // explicitCue：不做近尾重置，精确 seek 回当前位置。detectHls=false：不拿
    // variant（media playlist）URL 重探测把档位列表清空。字幕留在控制器里不动，载入途中
    // 用户换 / 关字幕以他的为准。
    // 同一条流的外挂音轨（DASH 风格分离音频 / 替代配音）原样带上：控制器每次 load
    // 都清空上一片的外挂轨，不带就是切档后无声 / 配音从音轨菜单消失。
    await _separatedAudio.runLoad<void>(
      () => _applyLoad(
        // 同一集内换一条流：仍是用户切档那一刻的这一程。
        session: seq,
        videoPath: null,
        mediaUri: target,
        cues: const <AudioCue>[],
        title: _title ?? '',
        initialPositionMs: posMs,
        startIntent: EpisodeStartIntent.explicitCue,
        restores: null,
        preserveSubtitles: true,
        externalAudioTracks: seq.state.streamExternalAudioTracks,
        detectHls: false,
      ),
    );
    if (!mounted || !_separatedAudio.isCurrent(seq)) return;
    if (identical(lock, episode.qualityLock)) {
      // 载入期间流可能又断过、换了新流的档位表：标签取选档那一刻的。
      _showOsd(
        t.video_quality_switched(label: label),
        icon: Icons.high_quality,
      );
    }
    // 外挂音轨在切档那程里一条都没挂上（且流无自带音轨）：载入在途时只记了账，收尾处理。
    unawaited(_recoverFromExternalAudioFailure());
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
    final VideoQualityMenu menu = _qualityMenuSnapshot(_episode);
    if (menu.sections.isEmpty) {
      // YouTube 懒解析中显 spinner；解析失败 / 无分离流 / 没有档位留占位。UI 巡检
      // PR-4：空态用专属说明文案（此前复用面板标题「画质」当空态，看起来像面板坏了）。
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: menu.loading
              ? Column(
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
                )
              : Text(
                  t.video_quality_empty,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
        ),
      );
    }
    final String? notice = menu.notice;
    return ListView(
      padding: videoPanelListPadding(panelContext),
      children: <Widget>[
        // 本集分离音轨已被拒：各档都得挂同一条被拒的音频流，菜单已整组禁用，这里
        // 说明原因（而不是让用户点了再无声一次、再回退一次）。
        if (notice != null)
          Padding(
            key: const ValueKey<String>(
              'video-quality-youtube-separated-audio-refused',
            ),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text(notice, style: TextStyle(color: cs.onSurfaceVariant)),
          ),
        for (int s = 0; s < menu.sections.length; s++) ...<Widget>[
          if (s > 0) const FushiDividerControl(),
          if (menu.sections[s].header case final String header)
            Padding(
              key: const ValueKey<String>('video-quality-versions-header'),
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Text(
                header,
                style: Theme.of(
                  panelContext,
                ).textTheme.labelMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
          for (final VideoQualityChoice choice in menu.sections[s].choices)
            _buildQualityChoiceTile(selectedFg, choice),
        ],
      ],
    );
  }

  /// 画质菜单的一行：图标按 [VideoQualityChoice.role]，点选走 [_applyQualityChoice]。
  Widget _buildQualityChoiceTile(Color? selectedFg, VideoQualityChoice choice) {
    final String? subtitle = choice.subtitle;
    return FushiListTileControl(
      key: ValueKey<String>(_qualityChoiceTileKey(choice)),
      dense: true,
      enabled: choice.enabled,
      leading: FushiIcon(switch (choice.role) {
        VideoQualityChoiceRole.route => Icons.alt_route,
        VideoQualityChoiceRole.auto => Icons.auto_awesome,
        VideoQualityChoiceRole.original => FushiIcons.originalQuality,
        VideoQualityChoiceRole.preset => Icons.high_quality,
      }),
      title: Text(choice.label),
      subtitle: subtitle == null ? null : Text(subtitle),
      selected: choice.selected,
      selectedColor: selectedFg,
      trailing: choice.selected
          ? FushiIcon(FushiIcons.check, color: selectedFg)
          : null,
      onTap: choice.enabled
          ? () => unawaited(_applyQualityChoice(choice))
          : null,
    );
  }

  /// 侧栏行的 widget key（集成测试 / 巡检按它找行；沿用拆分前的写法）。
  String _qualityChoiceTileKey(VideoQualityChoice choice) =>
      switch (choice.kind) {
        VideoQualityChoiceKind.stream =>
          'video-quality-stream-variant-${choice.index}',
        VideoQualityChoiceKind.server =>
          'video-quality-media-server-${choice.index}',
        VideoQualityChoiceKind.youtube =>
          'video-quality-youtube-${choice.index}',
        VideoQualityChoiceKind.hls => 'video-quality-hls-${choice.index}',
      };
}
