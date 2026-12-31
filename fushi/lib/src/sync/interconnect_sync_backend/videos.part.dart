part of '../interconnect_sync_backend.dart';

/// 远端视频端点：清单、取流与画质档、字幕、下载、原盘共享、播放位置。
///
/// 这里只有端点代码：建请求、读应答、解析。会话（选哪台 host）、凭据、钉扎、超时与
/// 换地址都在 [_InterconnectSession] 的请求漏斗里，经 `InterconnectHostChannel` 出去。
mixin _VideoEndpoints on _InterconnectSession
    implements
        RemoteVideoClient,
        RemoteVideoPlaybackRelease,
        RemoteVideoQualityLimit,
        RemoteVideoFingerprintSource,
        RemoteVideoSidecarSubtitleFetch,
        RemoteVideoGraphicSubtitleTrackFetch,
        RemoteDiscShareSource {
  // ── Remote videos (interconnect-only, read-only) ─────────────────────────
  // 视频只远程观看/可选下载，不参与双向同步。Host 的 /stream 端点使用短时
  // token URL，media_kit 可直接播放，不依赖自定义 HTTP header。

  /// 列出对端 host 当前视频清单（直打 `/api/library/videos`）。老 host 无该端点返回
  /// 404 时优雅降级返回空表（与 [getRemoteAggregateBody] / [getLiveManifests]
  /// 的 404 降级同纪律——绝不因老 server 缺端点抛异常让整页占位卡消失/转圈）。请求
  /// 用 [requestTimeout] 封顶，防止 host 接受连接后卡住响应导致视频页无限等待。
  /// 拉取 host 最近活动事件（新首页 Activity 面板互联数据源；display-only）。
  /// 老 host 无此端点（404）降级空列表；坏条目逐条跳过不拖垮整表。
  Future<List<RemoteActivityEvent>> listRemoteActivity({
    int limit = 100,
  }) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'GET',
      '$_apiBase/api/library/activity?limit=$limit',
    );
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return const <RemoteActivityEvent>[]; // 老 host 无活动端点：降级空表。
    }
    _checkStatus(res.statusCode, 'GET /api/library/activity');
    return res.decodeList(_activityEventsFrom);
  }

  /// 活动流应答体（JSON 数组）→ 事件；只在 [_HostReply.decodeList] 的回调里调。
  static List<RemoteActivityEvent> _activityEventsFrom(List<Object?> arr) {
    final List<RemoteActivityEvent> events = <RemoteActivityEvent>[];
    for (final Object? e in arr) {
      if (e is! Map) continue;
      final RemoteActivityEvent event = RemoteActivityEvent.fromJson(
        e.cast<String, Object?>(),
      );
      // 坏条目（缺核心字段）跳过：混排展示要求类型/标题/时刻齐全。
      if (event.eventType.isEmpty ||
          event.title.isEmpty ||
          event.timestampMs <= 0) {
        continue;
      }
      events.add(event);
    }
    return events;
  }

  @override
  /// 老 host 无视频端点 → 404 降级空表（不崩不转圈）；清单可能很慢，故超时封顶。
  Future<List<RemoteVideoInfo>> listRemoteVideos() => _listRemote(
    '/api/library/videos',
    RemoteVideoInfo.fromJson,
    degradeOn404: true,
  );

  /// 把本地视频 [file] 上传到对端 host，注册成 bookUid 为 [id] 的视频（client→host，
  /// syncVideoFiles 开关驱动的 live push）。[title] 与原始文件名经 URL-encode 走 header
  /// （HTTP header 只收 ASCII，日文标题/文件名必须编码）。流式发送、不整块读进内存
  /// （视频 GB 级），进度经 [onProgress] 上报。[presentSinceAt] 同 [putRemoteBook]
  /// （删除墓碑闸门，反馈 Et3pmRzo0k）。
  Future<void> putRemoteVideo(
    String id,
    File file, {
    required String title,
    int? presentSinceAt,
    SyncTransferProgress? onProgress,
  }) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}',
    );
    final int length = await file.length();
    final String baseName = file.path.split(RegExp(r'[/\\]')).last;
    req.setHeader('Content-Type', 'application/octet-stream');
    req.setHeader('Content-Length', '$length');
    _setPresentSinceHeader(req, presentSinceAt);
    setInterconnectHeaderIn(
      req.headers,
      kVideoTitleHeader,
      Uri.encodeComponent(title),
    );
    setInterconnectHeaderIn(
      req.headers,
      kVideoFilenameHeader,
      Uri.encodeComponent(baseName),
    );
    int sent = 0;
    req.addStream(
      file.openRead().map((List<int> chunk) {
        sent += chunk.length;
        onProgress?.call(length > 0 ? sent / length : 0, sent);
        return chunk;
      }),
    );
    final _HostReply res = await _sendUnbounded(req);
    _checkReply(res, 'PUT /api/library/videos/$id');
  }

  /// host 是否声明能收流媒体书注册（`liveLibrary.streamVideos`，拍板台 Z2OhxAjKVv）。
  ///
  /// 推之前必须先问：老 host 没有 `.../streamentry` 路由，带后缀的 PUT 会落进它的
  /// 「裸 id 上传视频」分支，把 JSON 请求体当视频文件入库。同一 host 基址只探一次。
  Future<bool> hostAcceptsStreamVideos() async =>
      (await hostCapabilities()).has(HostCapability.streamVideos);

  /// 在对端 host 视频库注册一本流媒体书（只有标题 + URL + 重开规格，不传字节）。
  ///
  /// [presentSinceAt] 是本机开始拥有这一行的时刻，host 的删除墓碑闸门据此判断这份
  /// 是删除之前就有的（409 → [StreamVideoPushResult.vetoed]），还是删后重新加入的。
  /// 其余非 2xx 照常抛。调用方须先确认 [hostAcceptsStreamVideos]。
  Future<StreamVideoPushResult> putRemoteStreamVideo(
    String id,
    StreamVideoRegistration entry, {
    int? presentSinceAt,
  }) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}/'
          '$kStreamVideoEntryPathSuffix',
    );
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    _setPresentSinceHeader(req, presentSinceAt);
    req.add(utf8.encode(jsonEncode(entry.toJson())));
    final _HostReply res = await _send(req);
    if (res.statusCode == 409) {
      return StreamVideoPushResult.vetoed;
    }
    _checkStatus(
      res.statusCode,
      'PUT /api/library/videos/$id/$kStreamVideoEntryPathSuffix',
    );
    return res.decode(
      (Object? decoded) => decoded is Map && decoded['created'] == true
          ? StreamVideoPushResult.created
          : StreamVideoPushResult.existed,
    );
  }

  /// 通知对端 host 删除 bookUid 为 [id] 的视频（远端视频卡长按删除 / 「从所有设备
  /// 删除」的墓碑推送）。
  ///
  /// 返回 true = host 已删除；false = 该 host 不支持视频删除（旧版本 app 无此端点，
  /// 或 host 库服务未实现 `VideoDeletionHost`，两者都表现为 404/405）。调用方据此
  /// 区分「删成了」与「对端不支持」——后者不该报错给用户、也不该标记墓碑已发布，
  /// 留待 host 升级后下次同步重试。其余失败照常抛（[WebDavOps.checkStatus]），
  /// 与 [putRemoteVideoSubtitle] 的旧 host 降级同款。
  Future<bool> deleteRemoteVideo(String id) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'DELETE',
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}',
    );
    final _HostReply res = await _send(req);
    if (res.statusCode == 404 || res.statusCode == 405) return false;
    _checkStatus(res.statusCode, 'DELETE /api/library/videos/$id');
    remoteLibraryMutationRevision.value++;
    return true;
  }

  /// 把视频 [id] 的一个外挂字幕 sidecar [file] 推给 host（BUG-964，随
  /// [putRemoteVideo] 的 live push 一起走）。[suffix] 是相对视频 stem 的字幕后缀
  /// （`.srt` / `.ja.srt` …，host 端按自己的视频文件名 stem + suffix 落盘）。
  ///
  /// 返回 true = host 已接收；false = 老 host 无此端点（404/405），调用方据此
  /// 停止本轮后续字幕推送并提示升级 host（与合集端点缺失同纪律）。其余失败
  /// 照常抛（[WebDavOps.checkStatus]）。
  ///
  /// 这条是 live push 的镜像语义：host 按 [suffix] 落盘，**同名旧文件直接被覆盖**。
  /// 用户在远端播放时导入 / 重定时的字幕要走 [putRemoteVideoSubtitleAsDefault]。
  Future<bool> putRemoteVideoSubtitle(
    String id,
    File file, {
    required String suffix,
  }) async {
    final _HostReply res = await _sendVideoSubtitle(
      id,
      file,
      suffix: suffix,
      asDefault: false,
    );
    if (res.statusCode == 404 || res.statusCode == 405) return false;
    _checkReply(res, 'PUT /api/library/videos/$id/subtitle');
    return true;
  }

  /// 把用户在远端播放时导入 / 重定时的字幕 [file] 推给 host，设为视频 [id] 这一集的
  /// 默认字幕：host 按**自己的**学习语言定后缀，压过它的旧 sidecar 改名 `.fushi-bak`
  /// 让位（见 `VideoSubtitleDefaultHost`）。[suffix] 只用来告诉 host 字幕格式。
  ///
  /// BUG-2728：先看 host 的能力位 `liveLibrary.videoSubtitleDefault`
  /// （[hostSupportsVideoSubtitleDefault]），不支持就**不发请求**、返回
  /// [RemoteSubtitleDefaultUpload.hostUnsupported]。老 host 不认
  /// [kSubtitleDefaultHeader]，会走 live push 旧路径按 [suffix] 落盘，
  /// `rename` 直接覆盖 host 上同名的旧字幕、不留备份——宁可只留本机。
  ///
  /// 只有 host 回了实际落盘后缀（响应头 [kSubtitleSuffixHeader]，新语义才有；
  /// 改名前的 host 只回旧名，按 [interconnectHeaderNameCandidates] 回退）才算
  /// [RemoteSubtitleDefaultUpload.applied]。网络 / 其余 HTTP 失败照常抛。
  ///
  /// [episodeIndex] > 0（host 播放列表第 N 集）带 `?episode=N`，host 落到那一集文件
  /// 旁。要 host 声明 `liveLibrary.videoSubtitleDefaultEpisode`：老 host 不认 `episode`，
  /// 会落到第 0 集旁、压掉第 0 集的默认字幕，所以不支持时同样不发请求。
  Future<RemoteSubtitleDefaultUpload> putRemoteVideoSubtitleAsDefault(
    String id,
    File file, {
    required String suffix,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async {
    final HostCapabilities capabilities = await hostCapabilities();
    if (!capabilities.has(HostCapability.videoSubtitleDefault) ||
        (episodeIndex.isPlaylistEpisode &&
            !capabilities.has(HostCapability.videoSubtitleDefaultEpisode))) {
      return RemoteSubtitleDefaultUpload.hostUnsupported;
    }
    final _HostReply res = await _sendVideoSubtitle(
      id,
      file,
      suffix: suffix,
      asDefault: true,
      episodeIndex: episodeIndex,
    );
    String? placed;
    for (final String name in interconnectHeaderNameCandidates(
      kSubtitleSuffixHeader,
    )) {
      placed = res.header(name);
      if (placed != null && placed.isNotEmpty) break;
    }
    // 404/405：没有上传端点；409：新 host 的库服务不支持默认字幕（server 侧第二道门，
    // 已拒绝、未落盘）。
    if (res.statusCode == 404 ||
        res.statusCode == 405 ||
        res.statusCode == 409) {
      return RemoteSubtitleDefaultUpload.hostUnsupported;
    }
    _checkReply(res, 'PUT /api/library/videos/$id/subtitle');
    return placed == null || placed.isEmpty
        ? RemoteSubtitleDefaultUpload.hostUnsupported
        : RemoteSubtitleDefaultUpload.applied;
  }

  Future<_HostReply> _sendVideoSubtitle(
    String id,
    File file, {
    required String suffix,
    required bool asDefault,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}/subtitle'
          '${episodeIndex.isPlaylistEpisode ? '?episode=${episodeIndex.value}' : ''}',
    );
    final int length = await file.length();
    req.setHeader('Content-Type', 'application/octet-stream');
    req.setHeader('Content-Length', '$length');
    setInterconnectHeaderIn(
      req.headers,
      kSubtitleSuffixHeader,
      Uri.encodeComponent(suffix),
    );
    if (asDefault) {
      setInterconnectHeaderIn(req.headers, kSubtitleDefaultHeader, '1');
    }
    // 识别生成的字幕把来源一起报给主机：主机按内容登记，之后谁取它制卡都认得。
    if (await isSpeechSubtitleFile(file.path)) {
      setInterconnectHeaderIn(
        req.headers,
        kSubtitleSpeechRecognizedHeader,
        '1',
      );
    }
    req.addStream(file.openRead());
    // 流式上传：不设整段期限（BUG-1567 白名单，见 interconnect_request_timeout_test）。
    return _sendUnbounded(req);
  }

  /// host 是否声明 `liveLibrary.videoSubtitleDefault`。老 host 没有该字段（或整个端点
  /// 404）→ false。
  Future<bool> hostSupportsVideoSubtitleDefault() async =>
      (await hostCapabilities()).has(HostCapability.videoSubtitleDefault);

  // ── 画质档（弱网可用）────────────────────────────────────────────────────
  //
  // host 侧按档把视频转码成 HLS（不转码时仍是原文件 Range 直传，逐字节不变）。
  // 档位表与「自动」档判据在 `interconnect_video_quality.dart`。

  /// host 自报的「本机能不能转码」，由上一次 `/streamurl` 的响应带回。
  ///
  /// 老 host 没有这个字段 → 恒 false → 画质档不出现，行为与从前一致。移动端当 host
  /// 时它也是 false（那边没法 exec ffmpeg 子进程）。
  bool _hostTranscodeAvailable = false;

  /// host 是否自报支持转码（由上一次取流带回）。档位菜单据此显示/隐藏。
  bool get hostTranscodeAvailable => _hostTranscodeAvailable;

  @visibleForTesting
  set hostTranscodeAvailableForTesting(bool value) =>
      _hostTranscodeAvailable = value;

  /// 上一次 `/streamurl` 带回的源文件平均码率（bps）；老 host / 转不了码 / 蓝光
  /// 标题 / 探不出时长时为 null。「自动」档拿它和实测链路带宽比。
  int? _sourceBitrate;

  /// 当前这集源文件的平均码率（bps），菜单「原画」行的副标题用；未知为 null。
  int? get sourceBitrate => _sourceBitrate;

  int _qualityPresetIndex = kRemoteVideoQualityAuto;

  /// 「自动」档下当前实际在用的那一档（null = 还没定，按起点判据走；-1 = 原画直传）。
  ///
  /// 与 [_qualityPresetIndex] 分开：用户选的是「自动」这个**策略**，自适应换的是
  /// 策略下的**当前取值**。混成一个字段的话，自动降档会把用户的设置改成一个具体
  /// 档位——设置看起来自己会动，而且再也回不到自动。
  /// 仅在用户选「自动」（[kRemoteVideoQualityAuto]）时有意义。
  int? adaptiveQualityIndex;

  /// [adaptiveQualityIndex] 是对哪条链路上的哪一个源定下的
  /// （`<host 基址>#<视频 id>#<集>`，见 [_adaptiveScopeFor]）。
  ///
  /// 这个后端是**进程级单例**，而自适应档是「这条链路对这个源能跑多少」的观测结果，
  /// 不是用户设置：在外面降到 360p 后回家连局域网、或从 5 Mbps 的番剧换到 40 Mbps
  /// 的原盘，都必须按新的链路 / 新的源重新起步（[remoteVideoStreamUrls] 里的
  /// [_startAutoQuality]），否则会沿用一个与眼前无关的旧档。同一集里的自适应换档
  /// 不改 scope，换档重取流时沿用自适应定下的档。
  String? adaptiveQualityScope;

  /// 最近一次链路探测（按 host 基址），[kLinkSampleTtl] 内复用，省得每集起播都测。
  ({String base, int bitsPerSecond, DateTime at})? _linkSample;

  /// 判「这条连接在局域网里、不用测」的谓词。测试里换掉它，才能让回环上的真
  /// host 走带宽探测这条路。
  @visibleForTesting
  bool Function(String? hostUrl) privateNetworkHostJudge = isPrivateNetworkHost;

  /// 起点之后的兜底：[remoteVideoStreamUrls] 在「自动」档起播时已按链路定好起点；
  /// 还没定（host 转不了码，没有可选的）时退回字面量局域网判据，让自适应有个起点。
  void ensureAdaptiveQualityStart() {
    adaptiveQualityIndex ??= resolveAutoStartIndex();
  }

  @override
  List<MediaServerQualityPreset> get qualityPresets => _hostTranscodeAvailable
      ? kInterconnectQualityPresets
      : const <MediaServerQualityPreset>[];

  /// 互联的「自动」在外网会转码，所以单列「原画」：用户明确要原片就永不转码。
  @override
  bool get offersOriginalQuality => true;

  @override
  int get qualityPresetIndex => _qualityPresetIndex;

  @override
  set qualityPresetIndex(int index) => _qualityPresetIndex = index;

  /// 用户选的是不是「自动」（越界的旧偏好值也按自动处理）。
  bool get _isAutoQuality =>
      _qualityPresetIndex != kRemoteVideoQualityOriginal &&
      (_qualityPresetIndex < 0 ||
          _qualityPresetIndex >= kInterconnectQualityPresets.length);

  /// 当次取流要向 host 报的档。
  ///
  /// 四级：用户选「原画」> 用户显式选的档 > 自适应定下的档 > 起点判据
  /// （[resolveInterconnectAutoPreset]：局域网原画、走公网先压到中档）。
  @visibleForTesting
  MediaServerQualityPreset? effectiveQualityPreset({String? hostUrl}) {
    if (_qualityPresetIndex == kRemoteVideoQualityOriginal) return null;
    if (_qualityPresetIndex >= 0 &&
        _qualityPresetIndex < kInterconnectQualityPresets.length) {
      return kInterconnectQualityPresets[_qualityPresetIndex];
    }
    final int? adaptive = adaptiveQualityIndex;
    if (adaptive != null) {
      if (adaptive < 0) return null; // 自适应判定原画直传。
      if (adaptive < kInterconnectQualityPresets.length) {
        return kInterconnectQualityPresets[adaptive];
      }
    }
    return resolveInterconnectAutoPreset(hostUrl);
  }

  /// 「自动」档的字面量起点下标（-1 = 原画）：只看地址是不是局域网，不测带宽。
  int resolveAutoStartIndex({String? hostUrl}) {
    final MediaServerQualityPreset? preset = resolveInterconnectAutoPreset(
      hostUrl ?? _apiBaseOrNull,
    );
    if (preset == null) return -1;
    return kInterconnectQualityPresets.indexOf(preset);
  }

  /// 已解析的 host 基址（未连上时为 null，起点判据据此退回「当成公网」）。
  String? get _apiBaseOrNull => _baseUrl;

  String _adaptiveScopeFor(String id, HostEpisodeIndex episodeIndex) =>
      '${_apiBaseOrNull ?? ''}#$id#${episodeIndex.value}';

  /// 向 host 换取可直接播放的视频 stream URL。
  ///
  /// 返回的 [RemoteVideoStreamUrls.streamUrl] 已携带短时 token；播放器不需要
  /// Authorization 头。字幕 URL（若存在）仍是普通受 Basic 鉴权的 API URL，UI
  /// 可先用 [getRemoteVideoSubtitle] 下载到本地后交给现有字幕加载逻辑。
  ///
  /// 画质档以 `maxWidth` / `maxBitrate` 两个 query 参数上报；host 不认（老版本）
  /// 或不肯转（用户关了开关 / 跑不了 ffmpeg）时会照旧回直传 URL，client 无需分支。
  ///
  /// 「自动」档对一个新的源起播时先按链路定起点（[_startAutoQuality]）。
  ///
  /// 每次调用开一个**播放会话**（BUG-4461）：本次签的流票记在会话名下，页面丢掉
  /// 这次播放的流时（[releaseRemoteVideoPlayback]）一并释放。会话在入口**同步**登记，
  /// 不等任何 await——页面在换集 / 换档 / 退出边界上先同步发起释放、再起新的播放，
  /// 两者顺序与调用顺序一致。同一 [id] 的新会话顶替旧会话的登记但不释放旧票：旧会话若是另一个
  /// 仍在播的页面（例如在播放页之上打开同一视频的卡片回看），释放会掐断它的流；没人
  /// 停的旧票按 host 的 TTL 过期，与此前相同。
  @override
  Future<RemoteVideoStreamUrls> remoteVideoStreamUrls(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async {
    final _PlaybackTicketSession session = _PlaybackTicketSession();
    _playbackSessions[id] = session;
    await _ensureResolved();
    if (_isAutoQuality) {
      final String scope = _adaptiveScopeFor(id, episodeIndex);
      if (adaptiveQualityIndex == null || adaptiveQualityScope != scope) {
        return _startAutoQuality(
          id,
          episodeIndex: episodeIndex,
          scope: scope,
          session: session,
        );
      }
    }
    return _fetchPlaybackStreamUrls(
      session,
      id,
      episodeIndex: episodeIndex,
      preset: effectiveQualityPreset(hostUrl: _apiBase),
    );
  }

  /// 各视频 id 当前的播放会话（BUG-4461）。只在进程内存，不持久化。
  final Map<String, _PlaybackTicketSession> _playbackSessions =
      <String, _PlaybackTicketSession>{};

  /// 页面丢掉这次播放的流（退出 / 换集 / 换档前）：释放这次播放签的流票，host 立刻
  /// 停掉它们排队与在跑的转码（BUG-4461）。老 host 不回 ticket，这里没有可释放的，
  /// 什么也不发。自然播完不走这里（页面仍可回拖 / 重看），见 [RemoteVideoPlaybackRelease]。
  ///
  /// 会话同步摘下并标记为已释放（之后才签回来的票由 [_fetchPlaybackStreamUrls] 收到
  /// 即释放）；各票的 `/streamrelease` 并发发出，不串行排队——调用方本就不等它。
  @override
  Future<void> releaseRemoteVideoPlayback(String id) {
    final _PlaybackTicketSession? session = _playbackSessions.remove(id);
    if (session == null) return Future<void>.value();
    session.released = true;
    final List<({String base, String ticket})> tickets =
        List<({String base, String ticket})>.of(session.tickets);
    session.tickets.clear();
    return Future.wait<void>(<Future<void>>[
      for (final ({String base, String ticket}) t in tickets)
        _releaseVideoTicket(id, t),
    ]);
  }

  /// 向签发 [t] 的那个 host 基址发 `/streamrelease`。尽力清理：失败只记日志，
  /// host 的 TTL 兜底，不影响离开 / 换集。
  Future<void> _releaseVideoTicket(
    String id,
    ({String base, String ticket}) t,
  ) async {
    if (_channel == null) return;
    try {
      final _HostRequest req = _request(
        'POST',
        '${t.base}/api/library/videos/${LibraryItemAddress.videoPath(id)}/streamrelease'
            '?ticket=${Uri.encodeQueryComponent(t.ticket)}',
      );
      final _HostReply res = await _send(req);
      if (res.statusCode >= 300) {
        debugPrint('[InterconnectVideo] stream release HTTP ${res.statusCode}');
      }
    } on Object catch (e) {
      debugPrint('[InterconnectVideo] stream release failed: $e');
    }
  }

  /// 为播放会话 [session] 取流并记下流票。会话已在途中被停掉时，这张票收到即释放
  /// （调用方的这次载入已作废），URL 照常返回。
  Future<RemoteVideoStreamUrls> _fetchPlaybackStreamUrls(
    _PlaybackTicketSession session,
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    required MediaServerQualityPreset? preset,
  }) async {
    final String base = _apiBase;
    final ({RemoteVideoStreamUrls urls, String? ticket}) result =
        await _fetchVideoStreamTicket(
          id,
          episodeIndex: episodeIndex,
          preset: preset,
        );
    final String? ticket = result.ticket;
    if (ticket != null) {
      final ({String base, String ticket}) entry = (base: base, ticket: ticket);
      if (session.released) {
        await _releaseVideoTicket(id, entry);
      } else {
        session.tickets.add(entry);
      }
    }
    return result.urls;
  }

  /// 「自动」档对 [scope] 这个源的起点（反馈 uaBRMzK_WM：内网应能看 BD 满码率）。
  ///
  /// 旧判据只看地址字面量：经 DDNS 域名、公网 IPv6、端口映射连回家里的 host，
  /// 字面上都不是私网地址，一律被当成公网压到 720p 2 Mbps，自适应上限又只到
  /// 8 Mbps——在家也永远看不到原片。现在：
  /// 1. 字面量局域网 → 原画，不测；
  /// 2. 否则先签一张**原画直传**的票（host 顺带报源码率），用它测一次链路吞吐
  ///    （[_linkBitsPerSecondFor]）；
  /// 3. [resolveInterconnectAutoStartIndex] 按「带宽对源码率」定起点：撑得住原片就
  ///    直接返回这张原画票（不多一次往返），撑不住才按选中的档再签一张转码票。
  ///
  /// host 转不了码时没有可选的：原画票原样返回、不定档（菜单不出现，自适应不跑）。
  Future<RemoteVideoStreamUrls> _startAutoQuality(
    String id, {
    required HostEpisodeIndex episodeIndex,
    required String scope,
    required _PlaybackTicketSession session,
  }) async {
    final String base = _apiBase;
    if (privateNetworkHostJudge(base)) {
      adaptiveQualityIndex = -1;
      adaptiveQualityScope = scope;
      return _fetchPlaybackStreamUrls(
        session,
        id,
        episodeIndex: episodeIndex,
        preset: null,
      );
    }
    // 测链路用的原画票也记进会话：撑得住原片时它就是播放流本身。
    final RemoteVideoStreamUrls original = await _fetchPlaybackStreamUrls(
      session,
      id,
      episodeIndex: episodeIndex,
      preset: null,
    );
    if (!_hostTranscodeAvailable) {
      adaptiveQualityIndex = null;
      adaptiveQualityScope = null;
      return original;
    }
    final int? sourceBitrate = _sourceBitrate;
    // 蓝光标题直传是一张 EDL 段表，没有单一的可测 URL；按未测处理。
    final int? link = original.discTitle != null
        ? null
        : await _linkBitsPerSecondFor(base, original.streamUrl);
    final int start = resolveInterconnectAutoStartIndex(
      privateNetworkHost: false,
      linkBitsPerSecond: link,
      sourceBitrate: sourceBitrate,
    );
    debugPrint(
      '[InterconnectQuality] auto start=$start link=$link '
      'source=$sourceBitrate scope=$scope',
    );
    adaptiveQualityIndex = start;
    adaptiveQualityScope = scope;
    if (start < 0) return original;
    return _fetchPlaybackStreamUrls(
      session,
      id,
      episodeIndex: episodeIndex,
      preset: kInterconnectQualityPresets[start],
    );
  }

  /// [base] 这条链路的吞吐（bps）：[kLinkSampleTtl] 内的样本直接用，否则对
  /// [streamUrl] 测一次。测不成返回 null（调用方退回保守起点）。
  Future<int?> _linkBitsPerSecondFor(String base, String streamUrl) async {
    final ({String base, int bitsPerSecond, DateTime at})? cached = _linkSample;
    if (cached != null &&
        cached.base == base &&
        DateTime.now().difference(cached.at) <
            InterconnectSyncBackend.kLinkSampleTtl) {
      return cached.bitsPerSecond;
    }
    final int? measured = await _probeLinkBitsPerSecond(streamUrl);
    if (measured != null) {
      _linkSample = (base: base, bitsPerSecond: measured, at: DateTime.now());
    }
    return measured;
  }

  /// 对原画直传地址发一个有界 Range 请求，从首字节起计时读到
  /// [kInterconnectLinkProbeMaxBytes] 或 [kInterconnectLinkProbeWindow] 为止，按
  /// [interconnectLinkBitsPerSecond] 折算吞吐。
  ///
  /// 首个数据块只用来起表、不计入字节：它的传输时间落在计时之外，算进去会把小样本
  /// 的吞吐算高。测量失败（超时 / 非 2xx / 连接断开）是「不知道」而不是错误：记一行
  /// 日志、返回 null，起点退回保守档，播放照常。
  Future<int?> _probeLinkBitsPerSecond(String streamUrl) async {
    final Uri? uri = Uri.tryParse(streamUrl);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return null;
    }
    try {
      final ResumableDownloadResponse res = await _openStreamGet(
        uri,
        <String, String>{
          HttpHeaders.rangeHeader:
              'bytes=0-${kInterconnectLinkProbeMaxBytes - 1}',
        },
        firstByteTimeout: requestTimeout,
      );
      if (res.statusCode != HttpStatus.ok &&
          res.statusCode != HttpStatus.partialContent) {
        res.stream.listen(null).cancel().ignore();
        debugPrint('[InterconnectQuality] link probe HTTP ${res.statusCode}');
        return null;
      }
      final Stopwatch watch = Stopwatch();
      int bytes = 0;
      int total = 0;
      bool reachedEnd = true;
      await for (final List<int> chunk in res.stream.timeout(
        kInterconnectLinkProbeWindow * 2,
      )) {
        total += chunk.length;
        if (!watch.isRunning) {
          watch.start();
        } else {
          bytes += chunk.length;
        }
        if (total >= kInterconnectLinkProbeMaxBytes ||
            watch.elapsed >= kInterconnectLinkProbeWindow) {
          reachedEnd = false;
          break;
        }
      }
      return interconnectLinkBitsPerSecond(
        bytes: bytes,
        elapsed: watch.elapsed,
        reachedEnd: reachedEnd,
      );
    } on Object catch (e) {
      debugPrint('[InterconnectQuality] link probe failed: $e');
      return null;
    }
  }

  /// 向 host 签发 stream URL；[preset] 为 null = 不报画质档，host 回原文件直传。
  /// 下载入库恒走 null（画质档是**播放**的弱网策略，下载要的是原片，见
  /// [downloadRemoteVideo]）。
  ///
  /// 不记流票（BUG-4461）：下载不是播放会话，播放停止不该作废下载正在用的票。
  Future<RemoteVideoStreamUrls> _fetchVideoStreamUrls(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    required MediaServerQualityPreset? preset,
  }) async => (await _fetchVideoStreamTicket(
    id,
    episodeIndex: episodeIndex,
    preset: preset,
  )).urls;

  /// [_fetchVideoStreamUrls] 连同 host 回的流票（`ticket`，老 host 不回 → null）。
  Future<({RemoteVideoStreamUrls urls, String? ticket})>
  _fetchVideoStreamTicket(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    required MediaServerQualityPreset? preset,
  }) async {
    await _ensureResolved();
    final String encodedId = LibraryItemAddress.videoPath(id);
    final Map<String, String> params = <String, String>{
      if (episodeIndex.isPlaylistEpisode) 'episode': '${episodeIndex.value}',
      if (preset != null) ...<String, String>{
        'maxWidth': '${preset.maxWidth}',
        'maxBitrate': '${preset.maxBitrate}',
      },
    };
    final String query = params.isEmpty
        ? ''
        : '?${params.entries.map((MapEntry<String, String> e) => '${e.key}=${e.value}').join('&')}';
    final _HostRequest req = _request(
      'GET',
      '$_apiBase/api/library/videos/$encodedId/streamurl$query',
    );
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'GET /api/library/videos/$id/streamurl');
    return res.decodeObject((Map<String, dynamic> json) {
      _hostTranscodeAvailable = json['transcodeAvailable'] == true;
      final Object? bitrate = json['sourceBitrate'];
      _sourceBitrate = bitrate is int && bitrate > 0 ? bitrate : null;
      final Object? ticket = json['ticket'];
      return (
        urls: RemoteVideoStreamUrls.fromJson(json),
        ticket: ticket is String && ticket.isNotEmpty ? ticket : null,
      );
    });
  }

  /// host 对整份原文件算 SHA-256：几 GB 的片子要几秒到几十秒（host 侧按文件状态缓存，
  /// 同一文件只算一次），等响应头不能套普通端点的 [requestTimeout]。
  static const Duration _videoFingerprintTimeout = Duration(minutes: 5);

  /// GET `/api/library/videos/<id>/fingerprint`（拍板台 IFCPPprIpT）。404（老 host
  /// 无此端点）→ null；`wait: false` 时 host 回 [kVideoFingerprintPendingStatus]
  /// （还没算好、已在后台开算，拍板台 left3657）→ null；老 host 不认 `wait=0`，照旧
  /// 算完再答。新 host 担保不了字节（[kVideoFingerprintUnavailableStatus]）或
  /// 回的不是 64 位小写 hex → 抛 [RemoteVideoFingerprintUnavailable]，不把不可担保的
  /// 值写进卡片、也不让回跳当老 host 放行（BUG-4782）。
  @override
  Future<String?> fetchRemoteVideoFingerprint(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    bool wait = true,
  }) async {
    await _ensureResolved();
    final List<String> params = <String>[
      if (episodeIndex.isPlaylistEpisode) 'episode=${episodeIndex.value}',
      if (!wait) '$kVideoFingerprintWaitQueryParam=0',
    ];
    final String query = params.isEmpty ? '' : '?${params.join('&')}';
    final _HostRequest req = _request(
      'GET',
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}/fingerprint$query',
    );
    final _HostReply res = await _send(req, timeout: _videoFingerprintTimeout);
    if (res.statusCode == 404 ||
        (!wait && res.statusCode == kVideoFingerprintPendingStatus)) {
      return null;
    }
    if (res.statusCode == kVideoFingerprintUnavailableStatus) {
      throw RemoteVideoFingerprintUnavailable(
        id,
        res.tryDecode(
              (Object? body) => body is Map && body['reason'] is String
                  ? body['reason'] as String
                  : null,
            ) ??
            'unknown',
      );
    }
    _checkStatus(res.statusCode, 'GET /api/library/videos/$id/fingerprint');
    // 不是 JSON / 形状不对 = 担保不了。
    final String? value = res.tryDecode(
      (Object? body) => body is Map && body['fingerprint'] is String
          ? body['fingerprint'] as String
          : null,
    );
    if (value != null && isSha256Hex(value)) {
      return value;
    }
    throw RemoteVideoFingerprintUnavailable(id, 'malformed');
  }

  /// media_kit 兼容接口：当前协议走 token URL，因此无需额外 HTTP headers。
  Map<String, String> remoteVideoAuthHeaders() => const <String, String>{};

  /// 下载对端视频外挂字幕到 [dest]。
  @override
  Future<void> getRemoteVideoSubtitle(
    String id,
    File dest, {
    int? embeddedStreamIndex,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    void Function(double progress)? onProgress,
  }) async {
    await _ensureResolved();
    final Map<String, String> query = <String, String>{
      if (embeddedStreamIndex != null)
        'embeddedStreamIndex': '$embeddedStreamIndex',
      if (episodeIndex.isPlaylistEpisode) 'episode': '${episodeIndex.value}',
    };
    final Uri uri = Uri.parse(
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}/subtitle',
    ).replace(queryParameters: query.isEmpty ? null : query);
    await downloadContentFile(
      fileId: uri.toString(),
      destination: dest,
      onProgress: syncTransferFractionOnly(onProgress),
    );
  }

  /// 下载 host 上这一集名为 [fileName] 的外挂字幕（`GET .../subtitle?sidecar=`，
  /// 反馈 -CaVsioFhG）。[fileName] 来自 `/streamurl` 的 `sidecarSubtitles`——只有
  /// 下发了这份列表的 host 认得这个参数（老 host 会忽略它回默认字幕，所以调用方
  /// 只对列表里的条目调用）。
  @override
  Future<void> getRemoteVideoSidecarSubtitle(
    String id,
    File dest, {
    required String fileName,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    void Function(double progress)? onProgress,
  }) async {
    await _ensureResolved();
    final Uri uri =
        Uri.parse(
          '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}/subtitle',
        ).replace(
          queryParameters: <String, String>{
            kVideoSidecarSubtitleQueryParam: fileName,
            if (episodeIndex.isPlaylistEpisode)
              'episode': '${episodeIndex.value}',
          },
        );
    await downloadContentFile(
      fileId: uri.toString(),
      destination: dest,
      onProgress: syncTransferFractionOnly(onProgress),
    );
  }

  /// 下载 host 抽好的图形字幕整轨（`GET .../graphicsubtitle`）到 [dest]。
  ///
  /// host 要先在本机整片读一遍抽轨（之后命中它的缓存），首字节可能要等几十秒——走
  /// [downloadContentFile] 的打包型首字节余量（[packageFirstByteTimeout]）。老 host 无
  /// 该端点 → 404、没接入抽取 → 404 `not_available`（更早的 host 回 501）、编码不支持 → 415，一律抛错由调用方退回边播边记。
  @override
  Future<void> getRemoteVideoGraphicSubtitleTrack(
    String id,
    File dest, {
    required int embeddedStreamIndex,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) => _downloadGraphicSubtitlePart(
    id,
    dest,
    embeddedStreamIndex: embeddedStreamIndex,
    episodeIndex: episodeIndex,
    header: false,
  );

  /// 同一条轨的轨头（`?part=header`，VobSub 调色板 / DVB 页号等 extradata）。
  @override
  Future<void> getRemoteVideoGraphicSubtitleTrackHeader(
    String id,
    File dest, {
    required int embeddedStreamIndex,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) => _downloadGraphicSubtitlePart(
    id,
    dest,
    embeddedStreamIndex: embeddedStreamIndex,
    episodeIndex: episodeIndex,
    header: true,
  );

  Future<void> _downloadGraphicSubtitlePart(
    String id,
    File dest, {
    required int embeddedStreamIndex,
    required HostEpisodeIndex episodeIndex,
    required bool header,
  }) async {
    await _ensureResolved();
    final Uri uri =
        Uri.parse(
          '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}/graphicsubtitle',
        ).replace(
          queryParameters: <String, String>{
            'embeddedStreamIndex': '$embeddedStreamIndex',
            if (episodeIndex.isPlaylistEpisode)
              'episode': '${episodeIndex.value}',
            if (header) 'part': 'header',
          },
        );
    await downloadContentFile(fileId: uri.toString(), destination: dest);
  }

  /// BUG-1004：请求 host 在其**本地**裁出视频 [id] 的 `[startMs,endMs)` 段音频（mining 句子
  /// 音频），经已鉴权/钉扎的 [downloadContentFile] 通道落到 [dest]。host 用本地文件裁、不经
  /// 网络/TLS，从根上绕开「移动端 client ffmpeg 打不开 host 自签 https / token 流」的整类失败
  /// （BUG-891 残余缺口）。[audioChannels]/[audioBitrate] 对齐制卡压缩档，使 host 裁出的片段与
  /// 本地路径同规格；[audioStreamIndex]/[audioStreamCount] 选多音轨视频里用户当前听的轨。
  ///
  /// 老 host 无 `clipaudio` 端点 → 该子路径 GET 落 host 兜底 → 404 → [downloadContentFile]
  /// 抛可重试 `SyncBackendError`；调用方 catch 后回退直连 ffmpeg 抽取（Never break userspace）。
  ///
  /// [discTitle]（远端原盘会话）：[id] 那一行所在蓝光盘上的另一条 title（相对盘根，
  /// `BDMV/PLAYLIST/<名>.mpls`），不与 [episodeIndex] 同给。要 host 声明
  /// `liveLibrary.videoClipAudioDiscTitle`：老 host 不认 `discTitle`，会照 [id] 那一行裁出
  /// 另一条 title 的音频，所以不支持时抛 [RemoteDiscTitleAudioUnsupported]、不发请求。
  /// [discTitle] 是多角度 title 的角度成员路径（`00001.a2.mpls`）时还要 host 声明
  /// `liveLibrary.videoClipAudioDiscTitleAngle`，否则同样抛、不发请求；DVD title
  /// （`VIDEO_TS/TITLE_nn.dvdtitle`）要 `liveLibrary.videoClipAudioDiscTitleDvd`，它的角度
  /// 成员路径（`TITLE_nn.aK.dvdtitle`）再要 `liveLibrary.videoClipAudioDiscTitleDvdAngle`。
  Future<void> getRemoteVideoAudioClip(
    String id,
    File dest, {
    required int startMs,
    required int endMs,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    String? discTitle,
    int? audioStreamIndex,
    int? audioStreamCount,
    int audioChannels = 1,
    String audioBitrate = '64k',
    void Function(double progress)? onProgress,
  }) async {
    await _ensureResolved();
    if (discTitle != null) {
      if (episodeIndex.isPlaylistEpisode) {
        throw ArgumentError('episodeIndex and discTitle are exclusive');
      }
      if (!await hostSupportsDiscTitleAudio() ||
          (parseBlurayAnglePath(discTitle) != null &&
              !await hostSupportsDiscTitleAngleAudio()) ||
          (isDvdTitlePath(discTitle) &&
              !await hostSupportsDiscTitleDvdAudio()) ||
          (parseDvdTitleAnglePath(discTitle) != null &&
              !await hostSupportsDiscTitleDvdAngleAudio())) {
        throw const RemoteDiscTitleAudioUnsupported();
      }
    }
    final Map<String, String> query = <String, String>{
      'startMs': '$startMs',
      'endMs': '$endMs',
      if (episodeIndex.isPlaylistEpisode) 'episode': '${episodeIndex.value}',
      'discTitle': ?discTitle,
      if (audioStreamIndex != null) 'audioStreamIndex': '$audioStreamIndex',
      if (audioStreamCount != null) 'audioStreamCount': '$audioStreamCount',
      'ac': '$audioChannels',
      'bitrate': audioBitrate,
    };
    final Uri uri = Uri.parse(
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}/clipaudio',
    ).replace(queryParameters: query);
    await downloadContentFile(
      fileId: uri.toString(),
      destination: dest,
      onProgress: syncTransferFractionOnly(onProgress),
    );
  }

  /// host 是否声明 `liveLibrary.videoClipAudioDiscTitle`（`clipaudio?discTitle=`，远端原盘
  /// 会话按盘 + title 裁音频）。与默认字幕上传共用同一份按 host 缓存的能力表。
  Future<bool> hostSupportsDiscTitleAudio() async =>
      (await hostCapabilities()).has(HostCapability.videoClipAudioDiscTitle);

  /// host 是否声明 `liveLibrary.videoClipAudioDiscTitleDvd`（`clipaudio?discTitle=` 认
  /// DVD title `VIDEO_TS/TITLE_nn.dvdtitle`，经 `dvdvideo` demuxer 按 title 裁）。
  Future<bool> hostSupportsDiscTitleDvdAudio() async =>
      (await hostCapabilities()).has(HostCapability.videoClipAudioDiscTitleDvd);

  /// host 是否声明 `liveLibrary.videoClipAudioDiscTitleAngle`（`clipaudio?discTitle=` 认
  /// 多角度 title 的角度成员路径，按会话里正在播的角度裁）。
  Future<bool> hostSupportsDiscTitleAngleAudio() async =>
      (await hostCapabilities()).has(
        HostCapability.videoClipAudioDiscTitleAngle,
      );

  /// host 是否声明 `liveLibrary.videoClipAudioDiscTitleDvdAngle`（`clipaudio?discTitle=`
  /// 认 DVD 多角度 title 的角度成员路径 `TITLE_nn.aK.dvdtitle`，按会话里正在播的角度裁）。
  Future<bool> hostSupportsDiscTitleDvdAngleAudio() async =>
      (await hostCapabilities()).has(
        HostCapability.videoClipAudioDiscTitleDvdAngle,
      );

  /// host 的 `/api/capabilities` 是否声明 `liveLibrary.videoClipExport`（反馈
  /// 6nBmSBj_2W）。探测失败（网络）抛错。
  Future<bool> hostSupportsVideoClipExport() async =>
      (await hostCapabilities()).has(HostCapability.videoClipExport);

  /// 反馈 6nBmSBj_2W：请 host 在其**本地**把视频 [id] 的 `[startMs,endMs)` 逐帧精确
  /// 裁成无字幕 mp4，经已鉴权 / 钉扎的 [downloadContentFile] 通道落到 [dest]。字幕由
  /// 调用方拿屏幕上那份 cue 在本机烧录（见 `VideoClipExportHost`）。
  ///
  /// 先看能力位：老 host 没有 `clipvideo` 端点 → 抛 [RemoteVideoClipUnsupported]，
  /// 调用方据此提示「对端版本过低」；不先探就请求的话，老 host 的 404 与「这一集在
  /// host 上没有本地文件」的 404 分不开。
  Future<void> getRemoteVideoClip(
    String id,
    File dest, {
    required int startMs,
    required int endMs,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    int? audioStreamIndex,
    int? audioStreamCount,
    void Function(double progress)? onProgress,
  }) async {
    if (!await hostSupportsVideoClipExport()) {
      throw const RemoteVideoClipUnsupported();
    }
    final Map<String, String> query = <String, String>{
      'startMs': '$startMs',
      'endMs': '$endMs',
      if (episodeIndex.isPlaylistEpisode) 'episode': '${episodeIndex.value}',
      if (audioStreamIndex != null) 'audioStreamIndex': '$audioStreamIndex',
      if (audioStreamCount != null) 'audioStreamCount': '$audioStreamCount',
    };
    final Uri uri = Uri.parse(
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}/clipvideo',
    ).replace(queryParameters: query);
    await downloadContentFile(
      fileId: uri.toString(),
      destination: dest,
      onProgress: syncTransferFractionOnly(onProgress),
    );
  }

  /// 整段下载对端视频到 [dest]（用于 UI 的「下载到本机」）。
  ///
  /// 下载走 host 签发的 token stream URL，避免依赖播放器/header 兼容性。
  ///
  /// * **恒取原片**：不带播放用的画质档（公网默认会压到中档，host 于是回 HLS
  ///   playlist，旧实现把那张 `.m3u8` 当 `.mp4` 存下来）。host 仍回了非原始容器的
  ///   流（`streamIsOriginalContainer == false`）就直接报错，绝不落盘。
  /// * **安全续传**：`.part` + `.part.etag` 侧车，续传带 `If-Range`；host 上文件被
  ///   替换（ETag 变了）时 host 回 200，旧 part 丢弃从 0 重写，不会拼坏
  ///   （[downloadWithResumeSidecar]）。没有验证器的旧 `.part` 不续。
  /// * **取消**：[cancelSignal] 完成即强关本次专用的 HttpClient 打断传输，抛
  ///   [RemoteDownloadCancelled]；`.part` 与侧车保留，下次同一 [dest] 从断点续上。
  @override
  Future<void> downloadRemoteVideo(
    String id,
    File dest, {
    void Function(double progress)? onProgress,
    void Function(int received, int? total)? onBytes,
    Future<void>? cancelSignal,
  }) async {
    bool cancelled = false;
    // 内部取消信号：外部信号完成（不论成败）即触发。
    final Completer<void> cancel = Completer<void>();
    if (cancelSignal != null) {
      unawaited(
        cancelSignal.then((_) {}, onError: (Object _) {}).then((_) {
          cancelled = true;
          if (!cancel.isCompleted) cancel.complete();
        }),
      );
    }
    final RemoteVideoStreamUrls urls = await _fetchVideoStreamUrls(
      id,
      preset: null,
    );
    if (!urls.streamIsOriginalContainer) {
      throw SyncBackendError(
        'host returned a transcoded stream for download of $id; '
        'refusing to save it as the original video',
      );
    }
    // 蓝光标题是多段 m2ts 拼起来的播放列表，没有「一个原文件」可存；[streamUrl]
    // 是 `edl://` 段表。只能远端播放，不能整段下载。
    if (urls.discTitle != null) {
      throw SyncBackendError(
        'remote video $id is a Blu-ray title; it can be streamed but not '
        'downloaded as a single file',
      );
    }
    if (cancelled) throw const RemoteDownloadCancelled();
    // stream token URL 自带鉴权；地址、钉扎由通道选（与 API 请求同一份）。取消时
    // 中止在途的建连 / 等响应头，响应体由 [_cancellableBody] 断开。
    try {
      // 根因修复（TODO-819）：Range + 同目录 .part + 中断保留 part 可续传。LAN 单源
      // 不分片（单连接 Range 已足够，避免共享出口限流）。
      await downloadWithResumeSidecar(
        url: urls.streamUrl,
        destination: dest,
        open: (Uri uri, Map<String, String> headers) async {
          final ResumableDownloadResponse res = await _openStreamGet(
            uri,
            headers,
            abort: cancelSignal == null ? null : cancel.future,
          );
          if (cancelSignal == null) return res;
          return ResumableDownloadResponse(
            statusCode: res.statusCode,
            headers: res.headers,
            stream: _cancellableBody(res.stream, cancel.future),
          );
        },
        // 稳定视频文件首字节快（videoFirstByteTimeout）。
        firstByteTimeout: InterconnectSyncBackend.videoFirstByteTimeout,
        stallTimeout: InterconnectSyncBackend.downloadStallTimeout,
        requireValidatorToResume: true,
        // 取消之后不在调用内接续：视频下载的接续交给下载管理器的下一次尝试
        // （同一 dest 的 .part 照样续上）。
        resumeInCall: false,
        onProgress: (int received, int? total) {
          if (cancelled) return;
          onBytes?.call(received, total);
          if (total != null && total > 0) {
            onProgress?.call(received / total);
          }
        },
      );
    } catch (_) {
      // 取消的打断点抛出的是通道 / 连接层异常；统一翻成取消语义。
      if (cancelled) throw const RemoteDownloadCancelled();
      rethrow;
    }
  }

  /// 给响应体套一层取消闸：[cancel] 完成时停止转发并以 [RemoteDownloadCancelled]
  /// 出错收尾。不依赖「强关 HttpClient 后响应流是报错还是静默 done」这一实现细节——
  /// 静默 done 会让 [ResumableDownloader] 把截断的 part 当完整文件提升。
  static Stream<List<int>> _cancellableBody(
    Stream<List<int>> body,
    Future<void> cancel,
  ) {
    StreamSubscription<List<int>>? sub;
    late final StreamController<List<int>> controller;
    controller = StreamController<List<int>>(
      onListen: () {
        sub = body.listen(
          controller.add,
          onError: controller.addError,
          onDone: controller.close,
        );
        unawaited(
          cancel.then((_) {
            if (controller.isClosed) return;
            unawaited(sub?.cancel());
            controller.addError(const RemoteDownloadCancelled());
            unawaited(controller.close());
          }),
        );
      },
      onPause: () => sub?.pause(),
      onResume: () => sub?.resume(),
      onCancel: () => sub?.cancel(),
    );
    return controller.stream;
  }

  // ── 远端原盘（第二期）：只读盘目录共享 ──────────────────────────────────

  /// host 的 `/api/capabilities` 是否声明 `liveLibrary.discShareV1`。探测失败（网络）
  /// 抛错。
  @override
  Future<bool> hostSupportsDiscShare() async =>
      (await hostCapabilities()).has(HostCapability.discShare);

  /// 签发盘目录共享会话（`GET /api/library/videos/<id>/disc`）。老 host 404 →
  /// [RemoteDiscShareUnsupported]（先看能力位，免得把「不是原盘」误判成老 host）。
  @override
  Future<RemoteDiscShare> openRemoteDiscShare(String videoId) async {
    if (!await hostSupportsDiscShare()) {
      throw const RemoteDiscShareUnsupported();
    }
    final _HostRequest req = _request(
      'GET',
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(videoId)}/disc',
    );
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'GET /api/library/videos/$videoId/disc');
    final RemoteDiscShare? share = res.decode(
      (dynamic json) => RemoteDiscShare.fromJson(json),
    );
    if (share == null) {
      throw SyncBackendError(
        'host returned an invalid disc share for $videoId',
      );
    }
    // https 会话根（自签证书）要让本地中继按配对指纹升回 https：与 API 通道同一
    // 处登记（native 播放器只看到经 [nativePlaybackUri] 降级的 loopback 明文）。
    final String? fp = _activeFingerprint;
    if (share.baseUrl.isScheme('https') && fp != null && fp.isNotEmpty) {
      registerPinnedNativeOrigin(
        host: share.baseUrl.host,
        port: share.baseUrl.port,
        fingerprintSha256: fp,
      );
    }
    return share;
  }

  @override
  Future<Uint8List?> readRemoteDiscFile(
    RemoteDiscShare share,
    String relativePath,
    int maxBytes,
  ) async {
    final DiscShareFile? file = share.manifest.fileAt(relativePath);
    if (file == null || file.size > maxBytes) return null;
    final ResumableDownloadResponse res = await _openStreamGet(
      share.fileUrl(relativePath),
      const <String, String>{},
      firstByteTimeout: requestTimeout,
    );
    if (res.statusCode != HttpStatus.ok) {
      res.stream.listen(null).cancel().ignore();
      return null;
    }
    final BytesBuilder bytes = BytesBuilder(copy: false);
    await for (final List<int> chunk in res.stream.timeout(requestTimeout)) {
      bytes.add(chunk);
      if (bytes.length > maxBytes) return null;
    }
    return bytes.takeBytes();
  }

  /// 整盘下载的单文件原语：与 [downloadRemoteVideo] 同一套续传（`.part` + 验证器
  /// 侧车、host 换了文件就从头下）、同一套钉扎与取消。
  @override
  Future<void> downloadRemoteDiscFile(
    RemoteDiscShare share,
    DiscShareFile file,
    File dest, {
    void Function(int received, int? total)? onBytes,
    Future<void>? cancelSignal,
  }) async {
    bool cancelled = false;
    final Completer<void> cancel = Completer<void>();
    if (cancelSignal != null) {
      unawaited(
        cancelSignal.then((_) {}, onError: (Object _) {}).then((_) {
          cancelled = true;
          if (!cancel.isCompleted) cancel.complete();
        }),
      );
    }
    if (cancelled) throw const RemoteDownloadCancelled();
    try {
      await downloadWithResumeSidecar(
        url: share.fileUrl(file.path).toString(),
        destination: dest,
        open: (Uri uri, Map<String, String> headers) async {
          final ResumableDownloadResponse res = await _openStreamGet(
            uri,
            headers,
            abort: cancelSignal == null ? null : cancel.future,
          );
          if (cancelSignal == null) return res;
          return ResumableDownloadResponse(
            statusCode: res.statusCode,
            headers: res.headers,
            stream: _cancellableBody(res.stream, cancel.future),
          );
        },
        firstByteTimeout: InterconnectSyncBackend.videoFirstByteTimeout,
        stallTimeout: InterconnectSyncBackend.downloadStallTimeout,
        requireValidatorToResume: true,
        // 取消之后不在调用内接续：视频下载的接续交给下载管理器的下一次尝试
        // （同一 dest 的 .part 照样续上）。
        resumeInCall: false,
        onProgress: (int received, int? total) {
          if (!cancelled) onBytes?.call(received, total);
        },
      );
    } catch (_) {
      if (cancelled) throw const RemoteDownloadCancelled();
      rethrow;
    }
  }

  /// 读 host 端视频 [id] 的播放断点（TODO-653）。host 返回 404（视频不存在）或网络
  /// 异常时返回 (0, 0)，让调用方退回本地 prefs（离线/旧 host 不致崩溃）。
  @override
  Future<({int positionMs, int updatedAtMs})> remoteVideoPosition(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async {
    await _resolvedForLive();
    final String query = episodeIndex.isPlaylistEpisode
        ? '?episode=${episodeIndex.value}'
        : '';
    final _HostRequest req = _request(
      'GET',
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}/position$query',
    );
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return (positionMs: 0, updatedAtMs: 0);
    }
    _checkStatus(res.statusCode, 'GET /api/library/videos/$id/position');
    _noteLiveWriteSupport(res);
    return res.decodeObject(
      (Map<String, dynamic> json) => (
        positionMs: (json['positionMs'] as num?)?.toInt() ?? 0,
        updatedAtMs: (json['positionUpdatedAtMs'] as num?)?.toInt() ?? 0,
      ),
    );
  }

  /// 向 host 上报视频 [id] 的本端播放断点（TODO-653）。host 端取较新时间戳决定覆盖。
  @override
  Future<void> putRemoteVideoPosition(
    String id,
    int positionMs,
    int updatedAtMs, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async {
    await _resolvedForLive();
    final String query = episodeIndex.isPlaylistEpisode
        ? '?episode=${episodeIndex.value}'
        : '';
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}/position$query',
    );
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'positionMs': positionMs,
          'positionUpdatedAtMs': updatedAtMs,
        }),
      ),
    );
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'PUT /api/library/videos/$id/position');
  }
}
