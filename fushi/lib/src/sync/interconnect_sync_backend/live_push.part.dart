part of '../interconnect_sync_backend.dart';

/// live 写入（三方同步的带回执写）与播放偏好端点。
///
/// 这里只有端点代码：建请求、读应答、解析。会话（选哪台 host）、凭据、钉扎、超时与
/// 换地址都在 [_InterconnectSession] 的请求漏斗里，经 `InterconnectHostChannel` 出去。
mixin _LivePushEndpoints
    on
        _InterconnectSession,
        _BookEndpoints,
        _VideoMetadataEndpoints,
        _AudioEndpoints,
        _VideoEndpoints
    implements
        RemoteVideoPlaybackSync,
        RemoteVideoDanmakuKeyFetch,
        RemoteVideoWorkMetadataFetch {
  // ── 钉住 host 的 live 读（三方同步专用）──────────────────────────────────────

  /// 钉住 [pin] 读 host 书进度（内容同 [remoteBookProgress]）。
  Future<RemoteBookProgress> getLiveBookProgress(
    String bookKey, {
    InterconnectHostPin? pin,
  }) => _pinned(pin, () => remoteBookProgress(bookKey));

  /// 钉住 [pin] 一次取齐 host 书进度（内容同 [remoteBookProgressSnapshot]）。
  Future<Map<String, RemoteBookProgress>?> getLiveBookProgressSnapshot({
    InterconnectHostPin? pin,
  }) => _pinned(pin, remoteBookProgressSnapshot);

  /// 钉住 [pin] 读 host 上漫画 [bookKey] 的全部章状态（`GET` [kMangaChapterProgressPath]，拍板
  /// design-ic-manga-chapter-progress）。老 host 没有这条路由、或 host 上没有这本漫画 → 404 → null
  /// （调用方静默跳过）。网络 / 鉴权 / 5xx 照常抛。
  Future<Map<String, RemoteMangaChapterState>?> getLiveMangaChapterProgress(
    String bookKey, {
    InterconnectHostPin? pin,
  }) => _pinned(
    pin,
    () async => (await _mangaChapterProgressRequest('GET', bookKey))?.states,
  );

  /// 钉住 [pin] 把本端较新的章 [states] 推给 host（`PUT` [kMangaChapterProgressPath]），host 按章
  /// LWW 合并后回合并后的全部章状态。404 → null（同 [getLiveMangaChapterProgress]）。只在同一本书的
  /// GET 成功之后调，或 host 报了 `liveLibrary.progressOnlyMangaChapters` 之后：老 host 会把这条路径
  /// 上的 PUT 当 WebDAV 写文件。
  ///
  /// [createProgressOnly] / [title]：host 书库里没有这部作品时请它建 progress-only 章记录（设计稿
  /// 2026-11-28 §7），只对合格的在线源书架行发（`progressOnlyEligibleMangaChapters`）。host 记录数
  /// 已满时回包带 [kLiveProgressOnlyLimitReachedKey]（[MangaChapterProgressPut.progressOnlyLimitReached]）。
  Future<MangaChapterProgressPut?> putLiveMangaChapterProgress(
    String bookKey,
    Map<String, RemoteMangaChapterState> states, {
    InterconnectHostPin? pin,
    bool createProgressOnly = false,
    String title = '',
  }) => _pinned(
    pin,
    () => _mangaChapterProgressRequest(
      'PUT',
      bookKey,
      body: <String, Object?>{
        ...encodeMangaChapterStates(states),
        if (createProgressOnly) kLiveCreateProgressOnlyKey: true,
        if (createProgressOnly && title.isNotEmpty)
          kMangaChapterProgressTitleKey: title,
      },
    ),
  );

  /// 章状态端点的一次请求：404 / 405 → null，其余错误照抛；成功回 host 的章状态与「记录已满」标记。
  Future<MangaChapterProgressPut?> _mangaChapterProgressRequest(
    String method,
    String bookKey, {
    Map<String, Object?>? body,
  }) async {
    await _resolvedForLive();
    final _HostRequest req = _request(
      method,
      '$_apiBase$kMangaChapterProgressPath/${LibraryItemAddress.plainSegment(bookKey)}',
    );
    if (body != null) {
      req.setHeader('Content-Type', 'application/json; charset=utf-8');
      req.add(utf8.encode(jsonEncode(body)));
    }
    final _HostReply res = await _send(req);
    if (res.statusCode == 404 || res.statusCode == 405) {
      return null;
    }
    if (res.statusCode >= 400) {
      _checkStatus(
        res.statusCode,
        '$method $kMangaChapterProgressPath',
        serverReason: res.errorBody,
      );
    }
    return res.decode(
      (dynamic json) => (
        states: decodeMangaChapterStates(json),
        progressOnlyLimitReached:
            json is Map && json[kLiveProgressOnlyLimitReachedKey] == true,
      ),
    );
  }

  /// 钉住 [pin] 读 host 视频播放位置（内容同 [remoteVideoPosition]）。
  Future<LivePosition> getLiveVideoPosition(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    InterconnectHostPin? pin,
  }) => _pinned(pin, () => remoteVideoPosition(id, episodeIndex: episodeIndex));

  /// 钉住 [pin] 读 host 有声书播放位置（内容同 [remoteAudiobookPosition]）。
  Future<LivePosition> getLiveAudiobookPosition(
    String identity, {
    InterconnectHostPin? pin,
  }) => _pinned(pin, () => remoteAudiobookPosition(identity));

  /// 钉住 [pin] 一次取齐 host 替配对设备记着的 [kind] 位置 progress-only 记录（`GET`
  /// [kProgressOnlyPositionsPath]，设计稿 2026-11-28 progress-only §3.2）：键 → 位置。只在
  /// host 宣告 `liveLibrary.progressOnly` 后调；失败（404 / 网络 / 鉴权 / 5xx / 回包形状不对）
  /// 照常抛，不降级成「全都没进度」。
  Future<Map<String, LivePosition>> getProgressOnlyPositions(
    ProgressOnlyPositionKind kind, {
    InterconnectHostPin? pin,
  }) => _pinned(pin, () async {
    await _resolvedForLive();
    final String route = '$kProgressOnlyPositionsPath?kind=${kind.wireValue}';
    return (await _getConditional<Map<String, LivePosition>>(
      route,
      (_HostReply res) => res.decodeObject((Map<String, dynamic> json) {
        final Object? positions = json[kProgressOnlyPositionsKey];
        if (positions is! Map) {
          throw FormatException(
            'GET $route: expected {"$kProgressOnlyPositionsKey": {...}}',
          );
        }
        return Map<String, LivePosition>.unmodifiable(<String, LivePosition>{
          for (final MapEntry<Object?, Object?> e in positions.entries)
            if (e.value case final Map<Object?, Object?> v)
              e.key.toString(): (
                positionMs: (v['positionMs'] as num?)?.toInt() ?? 0,
                updatedAtMs: (v['positionUpdatedAtMs'] as num?)?.toInt() ?? 0,
              ),
        });
      }),
      // 同其它 live 读口：带 [kLiveWriteHeader] 的成功响应记下 host 支持带回执的写入。host
      // 库里没有的条目单条 GET 会 404（不带头），不在这里记的话随后的 PUT 会退回旧契约，
      // 带不上 `createProgressOnly`。
      onReply: _noteLiveWriteSupport,
    ))!;
  });

  // ── live 写入（三方同步专用，BUG-4431）──────────────────────────────────────

  /// 三方同步向 host 写视频 [id] 的播放位置：带前置条件 [expectedPositionsMs]
  /// （判定时读到的 host 位置），只在 host 确认停在上报位置时返回
  /// [LivePushStatus.confirmed]——调用方据此决定记不记基线。流程见 [_putLive]。
  ///
  /// 旧的 [putRemoteVideoPosition] 一字不改，其它调用方（如 host-playlist 非首集
  /// 上报）照旧只发一次 PUT。
  Future<LivePositionPush> putLiveVideoPosition(
    String id,
    int positionMs,
    int updatedAtMs, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    required List<int> expectedPositionsMs,
    bool createProgressOnly = false,
    InterconnectHostPin? pin,
  }) {
    final String query = episodeIndex.isPlaylistEpisode
        ? '?episode=${episodeIndex.value}'
        : '';
    return _pinned(
      pin,
      () => _putLive<LivePosition>(
        read: () => remoteVideoPosition(id, episodeIndex: episodeIndex),
        expectedHit: (LivePosition now) =>
            expectedPositionsMs.contains(now.positionMs),
        landed: (LivePosition now) => now.positionMs == positionMs,
        legacyPut: (LivePosition pre) => putRemoteVideoPosition(
          id,
          positionMs,
          _legacyLiveStamp(updatedAtMs, storedAtMs: pre.updatedAtMs),
          episodeIndex: episodeIndex,
        ),
        path: () =>
            '/api/library/videos/${LibraryItemAddress.videoPath(id)}/position$query',
        body: <String, Object?>{
          'positionMs': positionMs,
          'positionUpdatedAtMs': updatedAtMs,
          kLiveExpectedPositionsKey: expectedPositionsMs,
          if (createProgressOnly) kLiveCreateProgressOnlyKey: true,
        },
        label: 'PUT /api/library/videos/$id/position',
        parseReceipt: _parsePositionReceipt,
      ),
    );
  }

  /// 有声书版 [putLiveVideoPosition]；[identity] 见 [RemoteAudiobookInfo.identity]。
  Future<LivePositionPush> putLiveAudiobookPosition(
    String identity,
    int positionMs,
    int updatedAtMs, {
    required List<int> expectedPositionsMs,
    bool createProgressOnly = false,
    InterconnectHostPin? pin,
  }) => _pinned(
    pin,
    () => _putLive<LivePosition>(
      read: () => remoteAudiobookPosition(identity),
      expectedHit: (LivePosition now) =>
          expectedPositionsMs.contains(now.positionMs),
      landed: (LivePosition now) => now.positionMs == positionMs,
      legacyPut: (LivePosition pre) => putRemoteAudiobookPosition(
        identity,
        positionMs,
        _legacyLiveStamp(updatedAtMs, storedAtMs: pre.updatedAtMs),
      ),
      path: () =>
          '/api/library/audiobooks/${LibraryItemAddress.plainSegment(identity)}/position',
      body: <String, Object?>{
        'positionMs': positionMs,
        'positionUpdatedAtMs': updatedAtMs,
        kLiveExpectedPositionsKey: expectedPositionsMs,
        if (createProgressOnly) kLiveCreateProgressOnlyKey: true,
      },
      label: 'PUT /api/library/audiobooks/$identity/position',
      parseReceipt: _parsePositionReceipt,
    ),
  );

  /// 书进度版 [putLiveVideoPosition]：前置条件是 host 进度落在 [expected] 某个
  /// 位置上（[BookProgressBaseline.matches]），「停在上报位置」按 [sameBookPosition]。
  ///
  /// [createProgressOnly]：host 库里没有这本书时请它建一条 progress-only 记录（只对
  /// `progressOnlyEligibleBook` 的书传 true；旧 host 忽略这个字段，照旧回 missing）。
  /// 视频 / 有声书版同名参数同义。
  Future<LiveBookProgressPush> putLiveBookProgress(
    String bookKey,
    RemoteBookProgress progress, {
    required List<BookProgressBaseline> expected,
    bool createProgressOnly = false,
    InterconnectHostPin? pin,
  }) => _pinned(
    pin,
    () => _putLive<RemoteBookProgress>(
      read: () => remoteBookProgress(bookKey),
      expectedHit: (RemoteBookProgress now) =>
          expected.any((BookProgressBaseline b) => b.matches(now)),
      landed: (RemoteBookProgress now) => sameBookPosition(now, progress),
      legacyPut: (RemoteBookProgress pre) => putRemoteBookProgress(
        bookKey,
        RemoteBookProgress(
          sectionIndex: progress.sectionIndex,
          normCharOffset: progress.normCharOffset,
          charOffset: progress.charOffset,
          updatedAtMs: _legacyLiveStamp(
            progress.updatedAtMs,
            storedAtMs: pre.updatedAtMs,
          ),
        ),
      ),
      path: () =>
          '/api/library/books/${LibraryItemAddress.plainSegment(bookKey)}/progress',
      body: <String, Object?>{
        ...progress.toJson(),
        kLiveExpectedBookProgressKey: <Map<String, Object?>>[
          for (final BookProgressBaseline b in expected)
            <String, Object?>{
              'sectionIndex': b.sectionIndex,
              'normCharOffset': b.normCharOffset,
            },
        ],
        if (createProgressOnly) kLiveCreateProgressOnlyKey: true,
      },
      label: 'PUT /api/library/books/$bookKey/progress',
      parseReceipt: (Object? json) {
        final LiveBookProgressWriteOutcome? o =
            LiveBookProgressWriteOutcome.tryParse(json);
        return o == null
            ? null
            : (
                result: o.result,
                now: o.current,
                limitReached: o.progressOnlyLimitReached,
              );
      },
    ),
  );

  static ({LiveWriteResult result, LivePosition now, bool limitReached})?
  _parsePositionReceipt(Object? json) {
    final LivePositionWriteOutcome? o = LivePositionWriteOutcome.tryParse(json);
    return o == null
        ? null
        : (
            result: o.result,
            now: (positionMs: o.positionMs, updatedAtMs: o.updatedAtMs),
            limitReached: o.progressOnlyLimitReached,
          );
  }

  /// 兼容层发给旧 host 的上报戳：模拟新 host「前置条件命中就不按戳拒收」的口径
  /// （[resolveRegisterWrite]）——前置 GET 已核对 host 停在期望位置上，上报戳
  /// 不新于 host 已存可信戳（[trustedStoredSyncStamp]）时抬到「已存戳 + 1」，再截到
  /// [capFutureSyncStamp]。不抬的话旧 host 按 LWW 拒收时钟偏慢设备的每一次上报，
  /// 实时上报整场 held（BUG-4431 评审 correctness-1）。
  static int _legacyLiveStamp(int reportedAtMs, {required int storedAtMs}) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final int stored = trustedStoredSyncStamp(storedAtMs, nowMs: now);
    return capFutureSyncStamp(
      reportedAtMs > stored ? reportedAtMs : stored + 1,
      nowMs: now,
    );
  }

  /// live 写入的唯一流程（BUG-4431）。[read] / [legacyPut] 是既有的 GET / PUT
  /// 方法，[path] / [body] 是带前置条件的新式 PUT。
  ///
  /// - host 未宣告新契约（未知或已知不支持）：先 [read] 一次（同时从响应头学到能力）。
  ///   host 此刻的值不在期望集合里 → [LivePushStatus.superseded]，不发 PUT。
  /// - 学到 host 支持：发带前置条件的 PUT，按回执——`applied` → confirmed；
  ///   `unchanged` → host 停在上报位置才 confirmed，否则 rejected；`stale` →
  ///   rejected；`missing` → hostMissing（回执带 progressOnlyLimitReached →
  ///   hostLimitReached）；`preconditionFailed`（409）→ superseded；回执解析不了 →
  ///   rejected 并记诊断。200 空体 = host 已降级：清掉能力缓存，按兼容层再 [read]
  ///   一次确认。
  /// - 兼容层（旧 host）：[legacyPut]（收到前置 GET 读到的值，据此抬戳，见
  ///   [_legacyLiveStamp]）后再 [read]，host 停在上报位置才 confirmed。
  ///   外部限制：旧 host 只有按时间戳的 LWW，前置 GET 与 PUT 之间仍有被第三台设备
  ///   写入覆盖的窗口；清理条件：最低支持的 host 版本都发 [kLiveWriteHeader] 后删掉
  ///   兼容层分支。
  /// - 网络错误 / 超时 / 非 2xx（409 除外）照常抛：调用方保留「待确认」行（BUG-3528）。
  Future<({LivePushStatus status, T? hostNow})> _putLive<T extends Object>({
    required Future<T> Function() read,
    required bool Function(T now) expectedHit,
    required bool Function(T now) landed,
    required Future<void> Function(T precheck) legacyPut,
    required String Function() path,
    required Map<String, Object?> body,
    required String label,
    required ({LiveWriteResult result, T now, bool limitReached})? Function(
      Object? json,
    )
    parseReceipt,
  }) async {
    Future<({LivePushStatus status, T? hostNow})> confirmByRead() async {
      final T now = await read();
      return (
        status: landed(now)
            ? LivePushStatus.confirmed
            : LivePushStatus.rejected,
        hostNow: now,
      );
    }

    if (!_liveWriteKnownSupported) {
      final T now = await read();
      if (!expectedHit(now)) {
        return (status: LivePushStatus.superseded, hostNow: now);
      }
      if (!_liveWriteKnownSupported) {
        await legacyPut(now);
        return confirmByRead();
      }
    }
    await _resolvedForLive();
    final _HostRequest req = _request('PUT', '$_apiBase${path()}');
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(jsonEncode(body)));
    final _HostReply res = await _send(req);
    if (res.statusCode != 409) {
      _checkStatus(res.statusCode, label);
    }
    final String text = res.text;
    if (res.statusCode != 409 && text.trim().isEmpty) {
      // host 已降级成旧契约：这一次写已被旧 host 按 LWW 处理，前置条件没生效；
      // 清掉能力缓存，下一次写回到兼容层。
      final String? host = _activeHostIdentity;
      if (host != null) _liveWriteSupport[host] = false;
      return confirmByRead();
    }
    final ({LiveWriteResult result, T now, bool limitReached})? receipt = res
        .tryDecode(parseReceipt);
    if (receipt == null) {
      debugPrint('[sync] $label: unrecognised live write receipt: $text');
      return (status: LivePushStatus.rejected, hostNow: null);
    }
    final LivePushStatus status = switch (receipt.result) {
      LiveWriteResult.applied => LivePushStatus.confirmed,
      LiveWriteResult.unchanged =>
        landed(receipt.now)
            ? LivePushStatus.confirmed
            : LivePushStatus.rejected,
      LiveWriteResult.stale => LivePushStatus.rejected,
      LiveWriteResult.missing =>
        receipt.limitReached
            ? LivePushStatus.hostLimitReached
            : LivePushStatus.hostMissing,
      LiveWriteResult.preconditionFailed => LivePushStatus.superseded,
    };
    return (status: status, hostNow: receipt.now);
  }

  /// 读 host 端视频 [id] 的播放偏好带戳状态（[RemoteVideoPlaybackSync]）。host
  /// 返回 404（旧 host 无端点 / 视频不存在）时返回全默认状态，与
  /// [remoteVideoPosition] 同款降级。
  @override
  Future<VideoPlaybackSyncState> remoteVideoPlayback(String id) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'GET',
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}/playback',
    );
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return const VideoPlaybackSyncState();
    }
    _checkStatus(res.statusCode, 'GET /api/library/videos/$id/playback');
    return res.decodeObject(
      (Map<String, dynamic> json) =>
          VideoPlaybackSyncState.fromJson(json.cast<String, Object?>()),
    );
  }

  /// 远端视频 [id] 第 [episodeIndex] 集的弹弹play 指纹（[RemoteVideoDanmakuKeyFetch]，
  /// BUG-3614）。旧 host 无端点 / 视频没有本地文件 → 404 → null。
  @override
  Future<DandanplayFileKey?> remoteVideoDanmakuKey(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'GET',
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}/danmakukey'
          '${episodeIndex.isPlaylistEpisode ? '?episode=${episodeIndex.value}' : ''}',
    );
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return null;
    }
    _checkStatus(res.statusCode, 'GET /api/library/videos/$id/danmakukey');
    return res.decode((dynamic json) => DandanplayFileKey.fromJson(json));
  }

  /// 远端视频 [id] 自己拥有的作品资料（[RemoteVideoWorkMetadataFetch]，
  /// BUG-3613）。新 host 按 `bookUid` 只回这一部；旧 host 不认该参数、回全量，
  /// 这里按键再筛一遍，结果一致。host 无刮削端点（404）→ null。
  @override
  Future<VideoMetadataWork?> remoteVideoWorkMetadata(String id) async {
    final List<VideoMetadataWorkEntry>? entries = await getRemoteVideoMetadata(
      bookUid: id,
    );
    if (entries == null) return null;
    for (final VideoMetadataWorkEntry entry in entries) {
      if (!entry.key.isCollection && entry.key.bookUid == id) {
        return entry.work;
      }
    }
    return null;
  }

  /// 向 host 上报视频 [id] 的播放偏好带戳字段（[RemoteVideoPlaybackSync]）。host
  /// 端逐字段「严格较新时间戳者胜」合并；旧 host 无端点 → 404 经 checkStatus 抛，
  /// 调用方 best-effort 捕获（本地 prefs 已持久化）。
  @override
  Future<void> putRemoteVideoPlayback(
    String id,
    VideoPlaybackSyncState state,
  ) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase/api/library/videos/${LibraryItemAddress.videoPath(id)}/playback',
    );
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(jsonEncode(state.toJson())));
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'PUT /api/library/videos/$id/playback');
  }
}
