part of '../interconnect_sync_backend.dart';

/// 视频刮削元数据端点与删除墓碑。
///
/// 这里只有端点代码：建请求、读应答、解析。会话（选哪台 host）、凭据、钉扎、超时与
/// 换地址都在 [_InterconnectSession] 的请求漏斗里，经 `InterconnectHostChannel` 出去。
mixin _VideoMetadataEndpoints on _InterconnectSession {
  // ── Live video metadata (interconnect-only, #7) ────────────────────────
  // `docs/specs/2026-09-12-interconnect-scrape-metadata.md`。

  /// 7c：GET host 全部作品刮削元数据（[since] 非 null 只取 updatedAt 更新的）。
  /// 老 host 无端点 404 → null（调用方跳过元数据同步，不崩）。
  Future<List<VideoMetadataWorkEntry>?> getRemoteVideoMetadata({
    int? since,
    String? bookUid,
  }) async {
    final _HostReply? res = await _getVideoMetadata(
      since: since,
      bookUid: bookUid,
    );
    return res?.decode(decodeVideoMetadataWorks);
  }

  /// [getRemoteVideoMetadata] 的原始响应体：整轮同步不在本 isolate 解码（首轮可达十几
  /// MB），交给 [RemoteVideoMetadataLanding]。
  Future<Uint8List?> getRemoteVideoMetadataBody({int? since}) async =>
      (await _getVideoMetadata(since: since))?.bodyBytes;

  Future<_HostReply?> _getVideoMetadata({int? since, String? bookUid}) async {
    await _ensureResolved();
    final String query = Uri(
      queryParameters: <String, String>{
        if (since != null) 'since': '$since',
        if (bookUid != null) 'bookUid': bookUid,
      },
    ).query;
    final _HostRequest req = _request(
      'GET',
      '$_apiBase$_videoMetadataPath${query.isEmpty ? '' : '?$query'}',
    );
    final _HostReply res = await _send(req, timeout: metadataRequestTimeout);
    if (res.statusCode == 404) {
      return null;
    }
    _checkStatus(res.statusCode, 'GET $_videoMetadataPath');
    return res;
  }

  /// 7c：只取 [keys] 这几部作品（host 没有的键不在结果里）的原始响应体，形状同
  /// [getRemoteVideoMetadataBody]。调用方先看能力位 [HostCapability.videoMetadataByKeys]。
  Future<Uint8List> getRemoteVideoMetadataBodyByKeys(
    List<VideoMetadataWorkKey> keys,
  ) async => (await _postMetadata(
    '$_videoMetadataPath/works',
    <String, Object?>{
      'keys': <Object?>[for (final VideoMetadataWorkKey k in keys) k.toJson()],
    },
  )).bodyBytes;

  /// 7a：让 host 按 [query] 搜候选（host 自己的 provider / 主源 / 资料语言配置）。
  Future<List<VideoMetadataCandidateEntry>>
  searchRemoteVideoMetadataCandidates({
    required VideoMetadataWorkKey key,
    required String query,
  }) async {
    return _postMetadataJson(
      '$_videoMetadataPath/candidates',
      <String, Object?>{'key': key.toJson(), 'query': query},
      (Object? decoded) => <VideoMetadataCandidateEntry>[
        if (decoded is Map && decoded['candidates'] is List)
          for (final Object? raw in decoded['candidates'] as List<Object?>)
            VideoMetadataCandidateEntry.fromJson(raw),
      ],
    );
  }

  /// 7a：让 host 用 [lookup] 重刮 [key]。200 / 409 都解成 [VideoMetadataWriteResult]。
  Future<VideoMetadataWriteResult> requestRemoteVideoMetadataScrape({
    required VideoMetadataWorkKey key,
    required VideoMetadataLookup lookup,
  }) async {
    return _postMetadataJson('$_videoMetadataPath/scrape', <String, Object?>{
      'key': key.toJson(),
      'lookup': encodeVideoMetadataLookup(lookup),
    }, VideoMetadataWriteResult.fromJson);
  }

  /// TMDB 备选排序：host 上 [key] 那部剧的全部 episode groups + 当前选定。
  /// host 报合集对应多个作品（409 ambiguousWork）时返回 null 并把 [VideoMetadataWriteResult]
  /// 交给调用方（走 [requestRemoteVideoMetadataScrape] 同款选作品流程）。
  Future<
    ({
      VideoMetadataEpisodeGroupListing? listing,
      VideoMetadataWriteResult? conflict,
    })
  >
  listRemoteVideoMetadataEpisodeGroups({
    required VideoMetadataWorkKey key,
  }) async {
    return _postMetadataJson(
      '$_videoMetadataPath/episode-groups',
      <String, Object?>{'key': key.toJson()},
      (Object? decoded) => decoded is Map && decoded.containsKey('ok')
          ? (
              listing: null,
              conflict: VideoMetadataWriteResult.fromJson(decoded),
            )
          : (
              listing: VideoMetadataEpisodeGroupListing.fromJson(decoded),
              conflict: null,
            ),
    );
  }

  /// TMDB 备选排序：让 host 选定 [groupId]（null = 默认排序）并按它重刮。
  Future<VideoMetadataWriteResult> setRemoteVideoMetadataEpisodeGroup({
    required VideoMetadataWorkKey key,
    required String? groupId,
  }) async {
    return _postMetadataJson(
      '$_videoMetadataPath/episode-group',
      <String, Object?>{'key': key.toJson(), 'groupId': groupId},
      VideoMetadataWriteResult.fromJson,
    );
  }

  /// 7b：把本机刮好的 [work] 写回 host。409 identity 冲突也解成结果对象由 UI 决定。
  Future<VideoMetadataWriteResult> putRemoteVideoMetadata({
    required VideoMetadataWorkKey key,
    required VideoMetadataLookup lookup,
    required VideoMetadataWork work,
    bool replaceIdentity = false,
  }) async {
    return _postMetadataJson(
      _videoMetadataPath,
      <String, Object?>{
        'key': key.toJson(),
        'lookup': encodeVideoMetadataLookup(lookup),
        'work': encodeVideoMetadataWork(work),
        'replaceIdentity': replaceIdentity,
      },
      VideoMetadataWriteResult.fromJson,
      method: 'PUT',
    );
  }

  /// 元数据端点共用的 JSON 往返：409 是协议内的可解释拒绝，与 200 一样把 body 交给
  /// [parse]；其余非 2xx 走 [checkStatus] 抛错。
  Future<T> _postMetadataJson<T>(
    String path,
    Map<String, Object?> body,
    T Function(Object? json) parse, {
    String method = 'POST',
  }) async => (await _postMetadata(path, body, method: method)).decode(parse);

  Future<_HostReply> _postMetadata(
    String path,
    Map<String, Object?> body, {
    String method = 'POST',
  }) async {
    await _ensureResolved();
    final _HostRequest req = _request(method, '$_apiBase$path');
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(jsonEncode(body)));
    final _HostReply res = await _send(req, timeout: metadataRequestTimeout);
    // 老 host 没有元数据端点：归一成一种可识别异常，UI 提示「对端不支持」而不是
    // 一句通用错误（审查 #8：客户端不消费能力位，按 404 现场判定同样零破坏）。
    if (res.statusCode == 404) {
      throw const RemoteVideoMetadataUnsupported();
    }
    if (res.statusCode != 409) {
      _checkStatus(res.statusCode, '$method $path');
    }
    return res;
  }

  /// 只在有待推送的删除时探测一次。老服务端忽略 query，按没有回执处理。
  Future<int?> deletionReceiptClock(InterconnectHostPin pin) async {
    await verifyHostPin(pin);
    final _HostReply response = await _send(
      _request('GET', '$_apiBase$_tombstonesPath?receiptClock=1'),
    );
    if (response.statusCode == 404 || response.statusCode == 405) return null;
    _checkStatus(response.statusCode, 'GET $_tombstonesPath');
    final int? clock = int.tryParse(
      response.header(PeerDeleteOperation.clockHeader) ?? '',
    );
    return clock != null && clock > 1 ? clock : null;
  }

  /// 删到查询回执能力时的同一台主机，HTTP 发送前再核对一次。
  Future<bool> dispatchPeerDeletion(
    InterconnectHostPin pin,
    PeerDeleteOperation? operation,
    Future<bool> Function() delete,
  ) =>
      _pinned(pin, () => operation == null ? delete() : operation.bind(delete));

  /// GET 对端 host 当前删除墓碑清单（显式确认式删除传播，host→client 消费方向）。
  /// 老 host 无 `/api/tombstones` 端点返回 404 时优雅降级返回 null（调用方跳过删除墓碑
  /// 消费，绝不因老 server 缺端点崩溃，与 [getLiveManifests] 同纪律）。
  /// 返回体是 JSON 数组，逐条 [parseDeletionTombstoneJson] 解码；非法条目安全跳过。
  Future<List<({String mediaType, String itemKey, int deletedAt})>?>
  getRemoteDeletionTombstones() async {
    await _ensureResolved();
    // 404 = 老 host 无删除墓碑端点：降级跳过，不崩。
    return _getConditional<
      List<({String mediaType, String itemKey, int deletedAt})>
    >(
      _tombstonesPath,
      (_HostReply res) => res.decode(
        (Object? decoded) =>
            List<
              ({String mediaType, String itemKey, int deletedAt})
            >.unmodifiable(<
              ({String mediaType, String itemKey, int deletedAt})
            >[
              if (decoded is List)
                for (final Object? e in decoded) ?parseDeletionTombstoneJson(e),
            ]),
      ),
      absentOn: const <int>{404},
    );
  }
}
